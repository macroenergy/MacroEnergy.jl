"""
    InvestmentCreditBudgetConstraintConfig(budget)

Typed payload of an [`InvestmentCreditBudgetConstraint`](@ref): `budget` caps the overnight investment
credit of the new capacity built in the period within the constraint's scope (currency, not annual).
"""
struct InvestmentCreditBudgetConstraintConfig <: AbstractConstraintConfig
    budget::Float64
end

"""
    InvestmentCreditBudgetConstraint

System-wide or location-level cap on the overnight [`investment_credit_rate`](@ref user_investment_credit)
credit of the new capacity built in the period. Configured with an
[`InvestmentCreditBudgetConstraintConfig`](@ref); see [`add_model_constraint!`](@ref) for its form.
"""
Base.@kwdef mutable struct InvestmentCreditBudgetConstraint <: PlanningConstraint
    value::Union{Missing,Vector{Float64}} = missing
    constraint_dual::Union{Missing,Vector{Float64}} = missing
    constraint_ref::Union{Missing,JuMPConstraint} = missing
    config::Union{Missing,InvestmentCreditBudgetConstraintConfig} = missing
    # Credited new capacity of each component in a budget's scope, keyed by component id and shared by all budgets
    # of the period: `vCREDITEDCAP` variables, or their values once a Benders solution or a release replaced them.
    credited_capacity::OrderedDict{Symbol,Union{VariableRef,Float64}} = OrderedDict{Symbol,Union{VariableRef,Float64}}()
end

requires_constraint_config(::InvestmentCreditBudgetConstraint) = true
required_constraint_config_type(::InvestmentCreditBudgetConstraint) = InvestmentCreditBudgetConstraintConfig
constraint_config_is_missing(ct::InvestmentCreditBudgetConstraint) = ismissing(ct.config)

function configure_constraint!(ct::InvestmentCreditBudgetConstraint, raw::AbstractDict)
    constraint_name = "InvestmentCreditBudgetConstraint"
    unknown_keys = setdiff(Set(Symbol(key) for key in keys(raw)), Set((:budget,)))
    isempty(unknown_keys) || throw(ArgumentError("$constraint_name has unknown key(s): $(collect(unknown_keys))."))
    budget = get(raw, :budget, nothing)
    (budget isa Real && !(budget isa Bool) && isfinite(budget) && budget >= 0) || throw(ArgumentError(
        "$constraint_name requires a finite, non-negative numeric `budget`.",
    ))
    ct.config = InvestmentCreditBudgetConstraintConfig(Float64(budget))
    return nothing
end

# The budget is a cost, so it carries 1/S^2 like the objective.
function _scale_constraint_config!(ct::InvestmentCreditBudgetConstraint, factor::Float64, visited::Set{UInt64})
    (ismissing(ct.config) || objectid(ct) in visited) && return nothing
    push!(visited, objectid(ct))
    ct.config = InvestmentCreditBudgetConstraintConfig(ct.config.budget * factor^2)
    return nothing
end

"""
    credited_components(system::System)

`(asset, component)` for every edge and storage of `system` that receives an investment credit on
its new capacity: a positive `investment_credit_rate`, capacity and the ability to expand.
"""
function credited_components(system::System)
    components = Tuple{AbstractAsset,Union{AbstractEdge,AbstractStorage}}[]
    edges, edge_asset_map = get_edges(system, return_ids_map=true)
    storages, storage_asset_map = get_storages(system, return_ids_map=true)
    for (objs, asset_map) in ((edges, edge_asset_map), (storages, storage_asset_map)), y in objs
        (iszero(investment_credit_rate(y)) || !has_capacity(y) || !can_expand(y)) && continue
        asset = asset_map[id(y)]
        push!(components, (asset isa Ref ? asset[] : asset, y))
    end
    return components
end

# An edge's budget location follows the grouped capacity constraints; a storage uses its own location.
credit_location(e::AbstractEdge) = capped_edge_location(e)
credit_location(g::AbstractStorage) = location(g)

"""
    investment_credit_budgets(system::System)

`(scope, constraint)` for every [`InvestmentCreditBudgetConstraint`](@ref) of `system`: `scope` is
`missing` for the system-wide budget and the location id for a location budget.
"""
function investment_credit_budgets(system::System)
    budgets = Tuple{Union{Missing,Symbol},InvestmentCreditBudgetConstraint}[]
    for ct in system.constraints
        ct isa InvestmentCreditBudgetConstraint && push!(budgets, (missing, ct))
    end
    for loc in system.locations
        loc isa Location || continue
        for ct in loc.constraints
            ct isa InvestmentCreditBudgetConstraint && push!(budgets, (id(loc), ct))
        end
    end
    return budgets
end

in_budget_scope(scope, y::Union{AbstractEdge,AbstractStorage}) = ismissing(scope) || isequal(credit_location(y), scope)

const CREDITED_CAPACITY_EXT_KEY = :macroenergy_credited_capacity

"""
    credited_capacity!(system::System, model::Model)

Once per period of `model`, add the credited new capacity ``s_y`` (`vCREDITEDCAP`) of every component
in the scope of a budget of `system`, move its investment credit from the new capacity to ``s_y`` and
share the variables with every budget of the period. Return them, keyed by component id.
"""
function credited_capacity!(system::System, model::Model)
    registry = get!(model.ext, CREDITED_CAPACITY_EXT_KEY, Dict{Int,OrderedDict{Symbol,Union{VariableRef,Float64}}}())
    haskey(registry, period_index(system)) && return registry[period_index(system)]
    budgets = investment_credit_budgets(system)
    credited = OrderedDict{Symbol,Union{VariableRef,Float64}}()
    eInvestmentFixedCost = model[:eInvestmentFixedCost]::AffExpr
    for (_, y) in credited_components(system)
        any(b -> in_budget_scope(b[1], y), budgets) || continue
        s = @variable(model, lower_bound = 0.0, base_name = "vCREDITEDCAP_$(id(y))_period$(period_index(y))")
        @constraint(model, s <= new_capacity(y))
        # `compute_investment_costs!` credits all new capacity; this keeps the credit on `s` only.
        credit = investment_credit_rate(y) * pv_period_investment_cost(y)
        add_to_expression!(eInvestmentFixedCost, credit, new_capacity(y))
        add_to_expression!(eInvestmentFixedCost, -credit, s)
        credited[id(y)] = s
    end
    for (_, ct) in budgets
        ct.credited_capacity = credited
    end
    registry[period_index(system)] = credited
    return credited
end

function add_investment_credit_budget!(ct::InvestmentCreditBudgetConstraint, scope, system::System, model::Model)
    ismissing(ct.config) && error("InvestmentCreditBudgetConstraint has no configuration; it must be enabled with a config object in the `constraints` block")
    credited = credited_capacity!(system, model)
    overnight_credit = AffExpr(0.0)
    for (_, y) in credited_components(system)
        in_budget_scope(scope, y) || continue
        # No DiscountRate fallback: an annualized-only cost gives an overnight cost only with its own `wacc`.
        add_to_expression!(overnight_credit, investment_credit_rate(y) * overnight_investment_cost(y), credited[id(y)])
    end
    if isempty(overnight_credit.terms)
        where = ismissing(scope) ? "the system" : "location $scope"
        @warn("InvestmentCreditBudgetConstraint: no component in $where has an investment credit in period $(period_index(system))")
        return nothing
    end
    ct.constraint_ref = @constraint(model, overnight_credit <= ct.config.budget)
    return nothing
end

@doc raw"""
    add_model_constraint!(ct::InvestmentCreditBudgetConstraint, system::System, model::Model)

Cap the overnight investment credit of the new capacity built in the period. Every component ``y``
with an investment credit rate ``r_y`` (see [`credited_components`](@ref)) in the scope of a budget
gets a credited new capacity ``s_y`` (`vCREDITEDCAP`), shared by all budgets of the period, and its
credit moves from the new capacity to ``s_y``:

```math
\begin{aligned}
    0 \leq s_y &\leq \text{new\_capacity}(y) \\
    \text{eInvestmentFixedCost} &\mathrel{+}= r_y\, \text{pv\_period\_investment\_cost}(y)\, (\text{new\_capacity}(y) - s_y) \\
    \sum_{y} r_y\, \text{overnight\_investment\_cost}(y)\, s_y &\leq \text{budget}
\end{aligned}
```

The system-wide budget sums over all credited components; components outside every budget's scope
keep the credit on all their new capacity.
"""
add_model_constraint!(ct::InvestmentCreditBudgetConstraint, system::System, model::Model) =
    add_investment_credit_budget!(ct, missing, system, model)

"""
    add_model_constraint!(ct::InvestmentCreditBudgetConstraint, location::Location, model::Model)

Per-location form of the investment credit budget: only credited components in `location` enter the
row. An edge's location is its own `location`, else its end vertex's, else its start vertex's; a
storage uses its `location`.
"""
add_model_constraint!(ct::InvestmentCreditBudgetConstraint, location::Location, model::Model) =
    add_investment_credit_budget!(ct, id(location), location.system, model)

add_model_constraint!(ct::InvestmentCreditBudgetConstraint, y::Union{AbstractEdge,AbstractVertex}, ::Model) = error(
    "InvestmentCreditBudgetConstraint is system- or location-scoped and cannot be attached to $(id(y))",
)

"""
    credited_capacity_values(system::System)

Value of the credited new capacity of each component under an investment credit budget of `system`,
keyed by component id; empty without a budget.
"""
function credited_capacity_values(system::System)
    budgets = investment_credit_budgets(system)
    isempty(budgets) && return Dict{Symbol,Float64}()
    return Dict{Symbol,Float64}(cid => Float64(solution_value(s)) for (cid, s) in budgets[1][2].credited_capacity)
end

_add_scaled!(expr::AffExpr, coef::Float64, x::Union{VariableRef,AffExpr}) = add_to_expression!(expr, coef, x)
_add_scaled!(expr::AffExpr, coef::Float64, x::Real) = add_to_expression!(expr, coef * x)

"""
    add_credit_budget_correction!(model::Model, system::System, cost_type::Function)

Keep the investment credit of each budgeted component of `system` on its credited capacity in
`model[:eInvestmentFixedCost]`, with the investment cost from `cost_type` (`pv_period_investment_cost`
or `cf_period_investment_cost`). Output paths that rebuild that expression per component call this so
the budget is not lost.
"""
function add_credit_budget_correction!(model::Model, system::System, cost_type::Function)
    budgets = investment_credit_budgets(system)
    isempty(budgets) && return nothing
    expr = model[:eInvestmentFixedCost]::AffExpr
    credited = budgets[1][2].credited_capacity
    for (_, y) in credited_components(system)
        haskey(credited, id(y)) || continue
        credit = investment_credit_rate(y) * cost_type(y)
        _add_scaled!(expr, credit, new_capacity(y))
        _add_scaled!(expr, -credit, credited[id(y)])
    end
    return nothing
end

# Replace each `vCREDITEDCAP` variable by its value in the Benders planning solution.
function update_with_planning_solution!(ct::InvestmentCreditBudgetConstraint, planning_variable_values::Dict)
    for (cid, s) in ct.credited_capacity
        s isa VariableRef && (ct.credited_capacity[cid] = planning_variable_values[name(s)])
    end
    return nothing
end

function release_model_references!(ct::InvestmentCreditBudgetConstraint)
    ct.constraint_ref = missing
    for (cid, s) in ct.credited_capacity
        ct.credited_capacity[cid] = solution_value(s)
    end
    return nothing
end
