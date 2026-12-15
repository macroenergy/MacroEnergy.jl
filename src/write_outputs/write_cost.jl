"""
Cost outputs - everything related to cost data extraction and output.
"""

## Write cost outputs ##
# This is the main function to write the cost outputs to a file.
"""
    write_costs(
        file_path::AbstractString, 
        system::System, 
        model::Union{Model,NamedTuple},
        scaling::Float64; 
        drop_cols::Vector{AbstractString}=String[]
    )

Write the optimal cost results for all assets/edges in a system to a file. 
The extension of the file determines the format of the file.

# Arguments
- `file_path::AbstractString`: The path to the file where the results will be written
- `system::System`: The system containing the assets/edges to analyze as well as the settings for the output
- `model::Union{Model,NamedTuple}`: The optimal model after the optimization
- `scaling::Float64`: The scaling factor for the results
- `drop_cols::Vector{AbstractString}`: Columns to drop from the DataFrame

# Returns
- `nothing`: The function returns nothing, but writes the results to the file
"""
function write_costs(
    file_path::AbstractString, 
    system::System,
    model::Union{Model,NamedTuple},
    scaling::Float64; 
    drop_cols::Vector{<:AbstractString}=String[]
)
    @info "Writing total discounted costs to $file_path"

    # Get costs and determine layout (wide or long)
    costs = get_optimal_discounted_costs(model, scaling)
    layout = get_output_layout(system, :Costs)

    if layout == "wide"
        default_drop_cols = ["case_name", "year", "commodity", "zone", "resource_id", "component_id", "type"]
        # Only use default_drop_cols if user didn't specify any
        drop_cols = isempty(drop_cols) ? default_drop_cols : drop_cols
        costs = reshape_wide(costs)
    end

    write_dataframe(file_path, costs, drop_cols)
    return nothing
end

"""
    write_undiscounted_costs(
        file_path::AbstractString,
        system::System,
        model::Union{Model,NamedTuple},
        scaling::Float64;
        drop_cols::Vector{AbstractString}=String[]
    )

Write the optimal undiscounted cost results (fixed, variable, total) to a file.
The extension of the file determines the format (CSV, Parquet, etc.).

# Arguments
- `file_path::AbstractString`: Path to the output file
- `system::System`: The system (for output layout settings)
- `model::Union{Model,NamedTuple}`: The optimized model
- `scaling::Float64`: Scaling factor for the results
- `drop_cols::Vector{AbstractString}`: Columns to drop from the DataFrame
"""
function write_undiscounted_costs(
    file_path::AbstractString, 
    system::System, 
    model::Union{Model,NamedTuple},
    scaling::Float64; 
    drop_cols::Vector{<:AbstractString}=String[]
)
    @info "Writing total undiscounted costs to $file_path"

    # Get costs and determine layout (wide or long)
    costs = get_optimal_undiscounted_costs(model, scaling)
    layout = get_output_layout(system, :Costs)

    if layout == "wide"
        default_drop_cols = ["case_name", "year", "commodity", "zone", "resource_id", "component_id", "type"]
        # Only use default_drop_cols if user didn't specify any
        drop_cols = isempty(drop_cols) ? default_drop_cols : drop_cols
        costs = reshape_wide(costs)
    end

    write_dataframe(file_path, costs, drop_cols)
    return nothing
end

## Cost extraction functions ##
"""
    get_optimal_discounted_costs(model::Union{Model,NamedTuple}, scaling::Float64)

Extract total discounted costs (fixed, variable, total) from the optimization results and return them as a DataFrame.
"""
function get_optimal_discounted_costs(model::Union{Model,NamedTuple}, scaling::Float64)
    @debug " -- Getting optimal discounted costs for the system."
    costs = prepare_discounted_costs(model, scaling)
    costs[!, (!isa).(eachcol(costs), Vector{Missing})] # remove missing columns
end

"""
    get_optimal_undiscounted_costs(model::Union{Model,NamedTuple}, scaling::Float64)

Extract total undiscounted costs (fixed, variable, total) from the optimization results and return them as a DataFrame.
"""
function get_optimal_undiscounted_costs(model::Union{Model,NamedTuple}, scaling::Float64)
    @debug " -- Getting optimal discounted costs for the system."
    costs = prepare_undiscounted_costs(model, scaling)
    costs[!, (!isa).(eachcol(costs), Vector{Missing})] # remove missing columns
end

# The following functions will return:
# - Variable cost
# - Fixed cost
# - Total cost
function prepare_undiscounted_costs(model::Union{Model,NamedTuple}, scaling::Float64)
    fixed_cost = value(model[:eFixedCost])
    variable_cost = value(model[:eVariableCost])
    total_cost = fixed_cost + variable_cost
    return DataFrame(
        case_name = fill(:missing, 3),
        commodity = fill(:all, 3),
        zone = fill(:all, 3),
        resource_id = fill(:all, 3),
        component_id = fill(:all, 3),
        type = fill(:Cost, 3),
        variable = [:FixedCost, :VariableCost, :TotalCost],
        year = fill(:missing, 3),
        value = [fixed_cost, variable_cost, total_cost] .* scaling^2
    )
end

function prepare_discounted_costs(model::Union{Model,NamedTuple}, scaling::Float64)
    fixed_cost = value(model[:eDiscountedFixedCost])
    variable_cost = value(model[:eDiscountedVariableCost])
    total_cost = fixed_cost + variable_cost
    return DataFrame(
        case_name = fill(:missing, 3),
        commodity = fill(:all, 3),
        zone = fill(:all, 3),
        resource_id = fill(:all, 3),
        component_id = fill(:all, 3),
        type = fill(:Cost, 3),
        variable = [:DiscountedFixedCost, :DiscountedVariableCost, :DiscountedTotalCost],
        year = fill(:missing, 3),
        value = [fixed_cost, variable_cost, total_cost] .* scaling^2
    )
end

function compute_fixed_costs!(system::System, model::Model, cost_type::Symbol=:PV)
    for a in system.assets
        compute_fixed_costs!(a, model, cost_type)
    end
end

function compute_fixed_costs!(a::AbstractAsset, model::Model, cost_type::Symbol=:PV)
    for t in fieldnames(typeof(a))
        compute_fixed_costs!(getfield(a, t), model, cost_type)
    end
end

function compute_fixed_costs!(a, model::Model, cost_type::Symbol=:PV)
    return nothing
end

function compute_fixed_costs!(g::Union{Node,Transformation},model::Model, cost_type::Symbol=:PV)
    return nothing
end

function compute_investment_costs!(system::System, model::Model, cost_type::Function=pv_period_investment_cost)
    for a in system.assets
        compute_investment_costs!(a, model, cost_type)
    end
end

function compute_investment_costs!(a::AbstractAsset, model::Model, cost_type::Function=pv_period_investment_cost)
    for t in fieldnames(typeof(a))
        compute_investment_costs!(getfield(a, t), model, cost_type)
    end
end

function compute_investment_costs!(g::Union{Node,Transformation}, model::Model, cost_type::Function=pv_period_investment_cost)
    return nothing
end

function compute_investment_costs!(g, model::Model, cost_type::Function=pv_period_investment_cost)
    return nothing
end

"""
    compute_investment_cost(o::T) where T <: Union{AbstractEdge, AbstractStorage}

Returns `(pv, cf)::NTuple{2,Float64}`: investment cost discounted to period start (PV) and 
undiscounted total cash flow (CF) for an edge or storage (computed as `cost * new_capacity`).
"""
function compute_investment_cost(o::T)::NTuple{2,Float64} where T <: Union{AbstractEdge, AbstractStorage}
    (has_capacity(o) && can_expand(o)) || return (0.0, 0.0)
    pv = pv_period_investment_cost(o)
    isnothing(pv) && error("pv_period_investment_cost is not set for $(id(o)); call discount_fixed_costs! before writing costs")
    cf = cf_period_investment_cost(o)
    isnothing(cf) && error("cf_period_investment_cost is not set for $(id(o)); call undo_discount_fixed_costs! before writing costs")
    cap = value(new_capacity(o))
    return (pv * cap, cf * cap)
end

"""
    compute_fixed_om_cost(o::T) where T <: Union{AbstractEdge, AbstractStorage}

Returns `(pv, cf)::NTuple{2,Float64}`: fixed O&M cost discounted to period start (PV) and undiscounted
total cash flow (CF) for an edge or storage (computed as `cost * capacity`).
"""
function compute_fixed_om_cost(o::T)::NTuple{2,Float64} where T <: Union{AbstractEdge, AbstractStorage}
    (has_capacity(o) && fixed_om_cost(o) > 0) || return (0.0, 0.0)
    pv = pv_period_fixed_om_cost(o)
    isnothing(pv) && error("pv_period_fixed_om_cost is not set for $(id(o)); call discount_fixed_costs! before writing costs")
    cf = cf_period_fixed_om_cost(o)
    isnothing(cf) && error("cf_period_fixed_om_cost is not set for $(id(o)); call undo_discount_fixed_costs! before writing costs")
    cap = value(capacity(o))
    return (pv * cap, cf * cap)
end

@doc raw"""
    compute_variable_om_cost(o::T) where T <: Union{AbstractEdge, AbstractStorage}

Compute variable O&M cost for an edge: sum over time of `subperiod_weight * variable_om_cost * flow`.
Returns a Float64 value.
"""
function compute_variable_om_cost(e::AbstractEdge)::Float64
    variable_om_cost(e) == 0 && return 0.0
    vom_cost = 0.0
    for t in time_interval(e)
        w = current_subperiod(e, t)
        vom_cost += subperiod_weight(e, w) * variable_om_cost(e) * value(flow(e, t))
    end
    return vom_cost
end

# Bidirectional edges are charged on |flow| = flow_pos + flow_neg, as in add_operation_model_varcosts!.
function compute_variable_om_cost(e::BidirectionalEdge)::Float64
    variable_om_cost(e) <= 0 && return 0.0
    vom_cost = 0.0
    for t in time_interval(e)
        w = current_subperiod(e, t)
        vom_cost += subperiod_weight(e, w) * variable_om_cost(e) * (value(flow_pos(e, t)) + value(flow_neg(e, t)))
    end
    return vom_cost
end

"""
    compute_startup_cost(e::EdgeWithUC)

Compute startup cost for an edge.
Only applicable to edges with unit commitment constraints (EdgeWithUC).
Returns a Float64 value.
"""
function compute_startup_cost(e::EdgeWithUC)::Float64
    startup_cost(e) <= 0 && return 0.0
    startup_cost_val = 0.0
    for t in time_interval(e)
        w = current_subperiod(e, t)
        startup_cost_val += subperiod_weight(e, w) * startup_cost(e) * capacity_size(e) * value(ustart(e, t))
    end
    return startup_cost_val
end
compute_startup_cost(e::AbstractEdge)::Float64 = 0.0

@doc raw"""
    compute_nsd_cost(n::Node)

Compute non-served demand (NSD) cost for a node: sum over time of `subperiod_weight * price_non_served_demand * non_served_demand`.
Only applicable to nodes with non-served demand constraints.
Returns a Float64 value.
"""
function compute_nsd_cost(n::Node)::Float64
    if isempty(non_served_demand(n))
        return 0.0
    end
    
    nsd_cost = 0.0
    for t in time_interval(n)
        w = current_subperiod(n, t)
        for s in segments_non_served_demand(n)
            nsd_cost += subperiod_weight(n, w) * price_non_served_demand(n, s) * value(non_served_demand(n, s, t))
        end
    end
    return nsd_cost
end

@doc raw"""
    compute_supply_cost(n::Node)

Compute supply cost for a node: sum over time of `subperiod_weight * price_supply * supply_flow`.
Only applicable to nodes with non-zero `max_supply`.
Returns a Float64 value.
"""
function compute_supply_cost(n::Node)::Float64
    if isempty(supply_segments(n))
        return 0.0
    end
    supply_cost = 0.0
    for t in time_interval(n)
        w = current_subperiod(n, t)
        for s in supply_segments(n)
            supply_cost += subperiod_weight(n, w) * price_supply(n, s, t) * value(supply_flow(n, s, t))
        end
    end
    return supply_cost
end

const DetailedCostRow = NamedTuple{(:zone, :type, :category, :value),Tuple{String,String,Symbol,Float64}}

function marginal_fuel_prices(node::Node, discount::Float64)
    balance = get_constraint_by_type(node, BalanceConstraint)
    isnothing(balance) && return Dict{Int,Float64}()
    if ismissing(constraint_dual(balance))
        ismissing(balance.constraint_ref) && return Dict{Int,Float64}()
        set_constraint_dual!(balance, node)
    end
    duals = get(constraint_dual(balance), :demand, Float64[])
    return Dict(t => dual / (discount * subperiod_weight(node, current_subperiod(node, t)))
                for (t, dual) in zip(time_interval(node), duals))
end

function fuel_payment(withdrawal, node::Node, times, prices::Dict{Int,Float64})
    payment = 0.0
    has_withdrawals = false
    for t in times
        quantity = withdrawal(t)
        weight = subperiod_weight(node, current_subperiod(node, t))
        (quantity <= 0 || weight == 0) && continue
        has_withdrawals = true
        unit_price = get(prices, t, NaN)
        isfinite(unit_price) || return nothing
        payment += weight * quantity * unit_price
    end
    return has_withdrawals ? payment : missing
end

function consumer_fuel_costs(nodes, edges, edge_asset_map, discount::Float64)
    rows = DetailedCostRow[]
    prices = Dict{Symbol,Dict{Int,Float64}}()
    prices_for_node(node) = get!(() -> marginal_fuel_prices(node, discount), prices, id(node))

    for node in nodes
        isempty(demand(node)) && continue
        payment = fuel_payment(node, time_interval(node), prices_for_node(node)) do t
            unserved = isempty(non_served_demand(node)) ? 0.0 :
                sum(s -> value(non_served_demand(node, s, t)), segments_non_served_demand(node); init=0.0)
            return demand(node, t) - unserved
        end
        isnothing(payment) && return nothing
        ismissing(payment) && continue
        push!(rows, (zone=get_zone_name(node), type=get_type(node), category=:Fuel, value=payment))
    end
    for edge in edges
        node = start_vertex(edge)
        haskey(node.balance_data, :demand) || continue
        payment = fuel_payment(node, time_interval(edge), prices_for_node(node)) do t
            quantity = balance_term_coefficient(balance_data(node, :demand), edge, node, t) * value(flow(edge, t))
            if edge isa EdgeWithUC && startup_fuel_balance_id(edge) == :demand && startup_fuel_consumption(edge) > 0
                quantity += startup_fuel_consumption(edge) * capacity_size(edge) * value(ustart(edge, t))
            end
            return quantity
        end
        isnothing(payment) && return nothing
        ismissing(payment) && continue
        push!(rows, (zone=get_zone_name(edge), type=get_type(edge_asset_map[id(edge)]), category=:Fuel, value=payment))
    end
    return rows
end

function fuel_suppliers_by_commodity(nodes)
    suppliers_by_commodity = Dict{DataType,Vector{Node}}()
    for node in nodes
        isempty(supply_segments(node)) && continue
        push!(get!(Vector{Node}, suppliers_by_commodity, commodity_type(node)), node)
    end
    return suppliers_by_commodity
end

"""
    supply_and_fuel_costs(system, edges, edge_asset_map, discount)

Return a vector of `DetailedCostRow` values (`zone`, `type`, `category`, and
`value`) for commodities with modeled supply. `edge_asset_map` maps edge IDs to
their owning assets for cost attribution.

With `discount=nothing`, return modeled purchases as `:Supply`. With a discount
factor, normalize the node balance duals by that factor and the subperiod weight
to obtain marginal prices. Value served node demand and withdrawals into
transformation assets at those prices as `:Fuel`. If there are no qualifying
withdrawals or a required price is unavailable, report `:Supply` for the commodity.

For each settled commodity, report any nonzero difference between modeled supply
spending and consumer payments as `:FuelSettlementAdjustment` under `System`.
The adjustment can be negative. The returned `:SupplyCoveredByFuelSettlement`
rows retain the original spending for objective validation and are filtered out
of the published cost breakdowns.
"""
function supply_and_fuel_costs(system::System, edges, edge_asset_map, discount::Union{Nothing,Float64})
    nodes = get_nodes(system)
    suppliers_by_commodity = fuel_suppliers_by_commodity(nodes)

    rows = DetailedCostRow[]
    for (commodity, suppliers) in suppliers_by_commodity
        supply_costs = compute_supply_cost.(suppliers)
        category = :Supply
        if !isnothing(discount)
            consumers = filter(n -> commodity_type(n) === commodity, nodes)
            consuming_edges = filter(edges) do edge
                source = start_vertex(edge)
                source isa Node && commodity_type(source) === commodity && end_vertex(edge) isa Transformation
            end
            fuel_rows = consumer_fuel_costs(consumers, consuming_edges, edge_asset_map, discount)
            if isnothing(fuel_rows)
                @warn "Marginal fuel prices unavailable for some withdrawals of $commodity. Reporting modeled supply costs for this commodity." maxlog=1
            elseif !isempty(fuel_rows)
                category = :SupplyCoveredByFuelSettlement
                append!(rows, fuel_rows)
                adjustment = sum(supply_costs) - sum(row -> row.value, fuel_rows)
                if adjustment != 0
                    push!(rows, (zone="System", type="System", category=:FuelSettlementAdjustment, value=adjustment))
                end
            end
        end
        for (node, cost) in zip(suppliers, supply_costs)
            cost == 0 && continue
            push!(rows, (zone=get_zone_name(node), type=get_type(node), category=category, value=cost))
        end
    end
    return rows
end

@doc raw"""
    compute_slack_cost(n::Node)

Compute unmet policy (slack) cost for a node: sum over time of `subperiod_weight * price_unmet_policy * policy_slack_vars`.
Only applicable to nodes with policy constraints.
Returns a Float64 value.
"""
function compute_slack_cost(n::Node)::Float64
    slack_cost = 0.0
    
    for (ct_type, penalty_price) in price_unmet_policy(n)
        slack_var_key = Symbol(string(ct_type) * "_Slack")
        if haskey(policy_slack_vars(n), slack_var_key)
            slack_vars = policy_slack_vars(n)[slack_var_key]
            for w in subperiod_indices(n)
                slack_cost += subperiod_weight(n, w) * penalty_price * value(slack_vars[w])
            end
        end
    end
    
    return slack_cost
end

function create_discounted_cost_expressions!(model::Model, system::System, settings::NamedTuple)
    
    system_period_index = period_index(system)
    discount_rate = settings.DiscountRate
    period_lengths = collect(settings.PeriodLengths)
    period_start_year = total_years(period_lengths[1:system_period_index-1])
    discount_factor = present_value_factor(discount_rate, period_start_year)
    
    unregister(model,:eDiscountedFixedCost)

    if isa(settings[:ExpansionHorizon], Myopic)
        # Both Myopic+Monolithic and Myopic+Benders: add back investment payments beyond
        # the myopic window (not seen by the solver) so reported costs are complete.
        unregister(model,:eDiscountedInvestmentFixedCost)
        add_costs_not_seen_by_myopic!(system, settings)
        unregister(model,:eInvestmentFixedCost)
        model[:eInvestmentFixedCost] = AffExpr(0.0)
        compute_investment_costs!(system, model, pv_period_investment_cost)
        
        model[:eDiscountedInvestmentFixedCost] = discount_factor * model[:eInvestmentFixedCost]
        
        model[:eDiscountedFixedCost] = model[:eDiscountedInvestmentFixedCost] + model[:eOMFixedCostByPeriod][system_period_index]

    else
        # Perfect foresight (Monolithic or Benders): full horizon costs already in model
        model[:eDiscountedFixedCost] = model[:eFixedCostByPeriod][system_period_index]
    end

    if !isa(settings[:SolutionAlgorithm], Benders)
        ### For Benders, variable costs are discounted within the subproblems
        unregister(model,:eDiscountedVariableCost)
        model[:eDiscountedVariableCost] = model[:eVariableCostByPeriod][system_period_index]
    end
end

function compute_undiscounted_costs!(model::Model, system::System, settings::NamedTuple)
    
    period_lengths = collect(settings.PeriodLengths)
    discount_rate = settings.DiscountRate
    system_period_index = period_index(system)

    undo_discount_fixed_costs!(system, settings)
    unregister(model,:eFixedCost)
    model[:eFixedCost] = AffExpr(0.0)
    model[:eOMFixedCost] = AffExpr(0.0)
    model[:eInvestmentFixedCost] = AffExpr(0.0)
    compute_fixed_costs!(system, model, :CF)
    model[:eFixedCost] = model[:eInvestmentFixedCost] + model[:eOMFixedCost] 

    if !isa(solution_algorithm(settings[:SolutionAlgorithm]), Benders) 
        period_start_year = total_years(period_lengths[1:system_period_index-1])
        discount_factor = present_value_factor(discount_rate, period_start_year)
        opexmult = present_value_annuity_factor(discount_rate, period_lengths[system_period_index])
        model[:eVariableCost] = period_lengths[system_period_index] * model[:eVariableCostByPeriod][system_period_index] / (discount_factor * opexmult)
    end
end

##############################
## Detailed Cost Breakdown  ##
##############################

# Cost category symbols for output
const COST_CATEGORIES = [:Investment, :FixedOM, :VariableOM, :Fuel, :FuelSettlementAdjustment, :Startup, :NonServedDemand, :Supply, :UnmetPolicyPenalty]

# Categories discounted with discount_factor
const FIXED_COST_CATEGORIES = Set([:Investment,:FixedOM])

# Categories only for variable operating costs (discounted with discount_factor * opexmult)
const VARIABLE_OPERATING_COST_CATEGORIES = Set([:VariableOM, :Fuel, :FuelSettlementAdjustment, :Startup, :NonServedDemand, :Supply, :SupplyCoveredByFuelSettlement, :UnmetPolicyPenalty])

@doc raw"""
    write_detailed_costs(
        results_dir::AbstractString,
        system::System,
        model::Model,
        settings::NamedTuple,
        scaling::Float64
    )

Write detailed cost breakdown files (both discounted and undiscounted):
- costs\_by\_type.csv / undiscounted\_costs\_by\_type.csv
- costs\_by\_zone.csv / undiscounted\_costs\_by\_zone.csv

Costs are computed once per discounting mode, then aggregated and written.

# Arguments
- `results_dir::AbstractString`: Directory to write output files
- `system::System`: The system containing assets
- `model::Model`: The optimized model (for objective value validation). It should contain four fields: :eDiscountedFixedCost, :eDiscountedVariableCost, :eFixedCost, :eVariableCost.
- `settings::NamedTuple`: Case settings containing DiscountRate and PeriodLengths
- `scaling::Float64`: Scaling factor
"""
function write_detailed_costs(
    results_dir::AbstractString,
    system::System,
    model::Model,
    settings::NamedTuple,
    scaling::Float64
)
    @debug "Writing detailed cost breakdown files"

    layout = get_output_layout(system, :Costs)
    format = get_output_format(system, :Costs)
    costs = get_detailed_costs(system, settings, scaling;
        fuel_price_discount=compute_variable_cost_discount_scaling(period_index(system), settings))

    # Write discounted costs by type and zone
    write_cost_breakdown_files!(
        results_dir, costs.discounted, layout;
        prefix="costs",
        validate_model=model,
        discounted=true,
        scaling,
        format
    )
    # Write undiscounted costs by type and zone
    write_cost_breakdown_files!(
        results_dir, costs.undiscounted, layout;
        prefix="undiscounted_costs",
        validate_model=model,
        discounted=false,
        scaling,
        format
    )

    return nothing
end

"""
    write_detailed_costs_benders(
        results_dir::AbstractString,
        system::System,
        planning_problem_costs::NamedTuple,
        operational_costs_df::Vector{DataFrame},
        settings::NamedTuple,
        scaling::Float64
    )

Write detailed cost breakdown files for Benders decomposition for a single period.
Combines fixed costs from the planning problem with operational costs from subproblems.

# Arguments
- `results_dir::AbstractString`: Directory to write output files
- `system::System`: The system (with capacity values from planning solution)
- `benders_costs::NamedTuple`: The benders costs (for objective value validation). It should contain four fields: :eDiscountedFixedCost, :eDiscountedVariableCost, :eFixedCost, :eVariableCost.
- `operational_costs_df::Vector{DataFrame}`: Operational costs from subproblems for the current period
- `settings::NamedTuple`: Case settings
- `scaling::Float64`: Scaling factor
"""
function write_detailed_costs_benders(
    results_dir::AbstractString,
    system::System,
    benders_costs::NamedTuple,
    operational_costs_df::Vector{DataFrame},
    settings::NamedTuple,
    scaling::Float64
)
    @debug "Writing detailed cost breakdown files (Benders)"

    # Aggregate operational costs from subproblems in the current period
    period_operational_costs = aggregate_operational_costs(operational_costs_df)

    layout = get_output_layout(system, :Costs)
    format = get_output_format(system, :Costs)
    costs = get_detailed_costs_benders(system, period_operational_costs, settings, scaling)

    # Write discounted costs by type and zone
    write_cost_breakdown_files!(results_dir, costs.discounted, layout;
        prefix="costs",
        validate_model=benders_costs,
        discounted=true,
        scaling,
        format)

    # Write undiscounted costs by type and zone
    write_cost_breakdown_files!(results_dir, costs.undiscounted, layout;
        prefix="undiscounted_costs",
        validate_model=benders_costs,
        discounted=false,
        scaling,
        format)

    return nothing
end

@doc raw"""
    write_cost_breakdown_files!(
        results_dir::AbstractString,
        detailed_costs::DataFrame,
        layout::String,
        suffix::String;
        validate_model::Union{Model,NamedTuple,Nothing}=nothing,
        discounted::Bool=false,
        scaling::Float64,
        format::String="csv"
    )

Helper function to write cost breakdown files (by type and by zone).
Used by both `write_detailed_costs` and `write_detailed_costs_benders`.

# Arguments
- `results_dir::AbstractString`: Directory to write output files
- `detailed_costs::DataFrame`: DataFrame with columns: zone, type, category, value
- `layout::String`: Output layout ("wide" or "long")
- `prefix::String`: Prefix for file names (e.g., "costs" or "undiscounted\_costs")
- `validate_model`: Optional model for objective value validation. It should contain four fields: :eDiscountedFixedCost, :eDiscountedVariableCost, :eFixedCost, :eVariableCost.
- `discounted::Bool`: Whether costs are discounted (for validation)
- `scaling::Float64`: Scaling factor (for validation)
- `format::String`: File format and extension ("csv", "csv.gz" or "parquet")
"""
function write_cost_breakdown_files!(
    results_dir::AbstractString,
    detailed_costs::DataFrame,
    layout::String;
    prefix::String="costs",
    validate_model::Union{Model,NamedTuple,Nothing}=nothing,
    discounted::Bool=false,
    scaling::Float64,
    format::String="csv"
)
    if !isnothing(validate_model)
        objective_rows = detailed_costs.category .∉ Ref((:Fuel, :FuelSettlementAdjustment))
        validate_total_cost(sum(detailed_costs.value[objective_rows]), validate_model, discounted, scaling)
    end
    detailed_costs = detailed_costs[detailed_costs.category .!= :SupplyCoveredByFuelSettlement, :]

    # Write costs by type
    costs_by_type = aggregate_costs_by_type(detailed_costs)
    add_total_row!(costs_by_type, :type)
    layout == "wide" && (costs_by_type = reshape_costs_wide(costs_by_type, :type))
    by_type_path = joinpath(results_dir, "$(prefix)_by_type.$(format)")
    @info "Writing detailed $(discounted ? "discounted" : "undiscounted") costs by type to $by_type_path"
    write_dataframe(by_type_path, costs_by_type, String[])

    # Write costs by zone
    costs_by_zone = aggregate_costs_by_zone(detailed_costs)
    add_total_row!(costs_by_zone, :zone)
    layout == "wide" && (costs_by_zone = reshape_costs_wide(costs_by_zone, :zone))
    by_zone_path = joinpath(results_dir, "$(prefix)_by_zone.$(format)")
    @info "Writing detailed $(discounted ? "discounted" : "undiscounted") costs by zone to $by_zone_path"
    write_dataframe(by_zone_path, costs_by_zone, String[])
    
    return nothing
end

"""
    get_detailed_costs(system::System, settings::NamedTuple, scaling::Float64)

Collect all detailed costs from the system, returning both discounted and undiscounted DataFrames.
Uses period cost attributes (for edges and storages) and economics.jl for discount factors.

Returns a NamedTuple `(discounted=df_discounted, undiscounted=df_undiscounted)` with the two 
DataFrames having columns: zone, type, category, value.
"""
function get_detailed_costs(system::System, settings::NamedTuple, scaling::Float64;
    fuel_price_discount::Union{Nothing,Float64}=nothing)
    # Ensure cf_period_* attributes are available for undiscounted cost calculations
    undo_discount_fixed_costs!(system, settings)

    zones = String[]
    types = String[]
    categories = Symbol[]
    values_discounted = Float64[]
    values_undiscounted = Float64[]

    edges, edge_asset_map = get_edges(system, return_ids_map=true)
    storages, storage_asset_map = get_storages(system, return_ids_map=true)

    # Collect edge costs (Investment/FixedOM are both discounted and undiscounted at period start; VariableOM/Startup are discounted later)
    for e in edges
        inv_pv, inv_cf = compute_investment_cost(e)
        fom_pv, fom_cf = compute_fixed_om_cost(e)
        vom = compute_variable_om_cost(e)
        startup = compute_startup_cost(e)
        (inv_pv == 0 && inv_cf == 0 && fom_pv == 0 && fom_cf == 0 && vom == 0 && startup == 0) && continue

        zone = get_zone_name(e)
        asset_type = get_type(edge_asset_map[id(e)])

        for (category, cost_pv, cost_cf) in [
            (:Investment, inv_pv, inv_cf),
            (:FixedOM, fom_pv, fom_cf),
            (:VariableOM, vom, vom), # first term is discounted later (vectorized)
            (:Startup, startup, startup), # first term is discounted later (vectorized)
        ]
            (cost_pv == 0 && cost_cf == 0) && continue
            push!(zones, zone)
            push!(types, asset_type)
            push!(categories, category)
            push!(values_discounted, cost_pv)
            push!(values_undiscounted, cost_cf)
        end
    end

    # Collect storage costs (Investment/FixedOM are both discounted and undiscounted at period start)
    for g in storages
        inv_pv, inv_cf = compute_investment_cost(g)
        fom_pv, fom_cf = compute_fixed_om_cost(g)

        (inv_pv == 0 && inv_cf == 0 && fom_pv == 0 && fom_cf == 0) && continue

        zone = get_zone_name(g)
        asset_type = get_type(storage_asset_map[id(g)])

        for (category, cost_pv, cost_cf) in [
            (:Investment, inv_pv, inv_cf),
            (:FixedOM, fom_pv, fom_cf),
        ]
            (cost_pv == 0 && cost_cf == 0) && continue
            push!(zones, zone)
            push!(types, asset_type)
            push!(categories, category)
            push!(values_discounted, cost_pv)
            push!(values_undiscounted, cost_cf)
        end
    end

    # Collect penalties separately from supply costs and fuel settlement.
    for loc in system.locations
        isa(loc, Node) || continue

        zone = get_zone_name(loc)
        asset_type = get_type(loc)

        nsd_cost = compute_nsd_cost(loc)
        if nsd_cost > 0
            push!(zones, zone)
            push!(types, asset_type)
            push!(categories, :NonServedDemand)
            push!(values_discounted, nsd_cost)
            push!(values_undiscounted, nsd_cost)
        end

        slack_cost = compute_slack_cost(loc)
        if slack_cost > 0
            push!(zones, zone)
            push!(types, asset_type)
            push!(categories, :UnmetPolicyPenalty)
            push!(values_discounted, slack_cost)
            push!(values_undiscounted, slack_cost)
        end
    end

    for row in supply_and_fuel_costs(system, edges, edge_asset_map, fuel_price_discount)
        push!(zones, row.zone)
        push!(types, row.type)
        push!(categories, row.category)
        push!(values_discounted, row.value)
        push!(values_undiscounted, row.value)
    end

    # Apply discounting
    system_period_index = period_index(system)
    discount_rate = settings.DiscountRate
    period_lengths = settings.PeriodLengths
    period_length = period_lengths[system_period_index]
    period_start_year = total_years(period_lengths[1:system_period_index-1])
    discount_factor = present_value_factor(discount_rate, period_start_year)
    opexmult = present_value_annuity_factor(discount_rate, period_lengths[system_period_index])

    is_fixed_cost = [category in FIXED_COST_CATEGORIES for category in categories]
    is_variable_cost = [category in VARIABLE_OPERATING_COST_CATEGORIES for category in categories]

    # Discounted: Investment/FixedOM values already hold pv_period_* * capacity (PV at period start),
    # so only discount_factor is needed to bring them to case start.
    # Variable costs are raw sums; they get the full opex multiplier.
    @views values_discounted[is_fixed_cost] .*= discount_factor
    @views values_discounted[is_variable_cost] .*= discount_factor * opexmult

    # Undiscounted: Variable * period_length (Investment/FixedOM already in CF terms via cf_period_*)
    @views values_undiscounted[is_variable_cost] .*= period_length

    # Scaling
    if scaling != 1.0
        values_discounted .*= scaling^2
        values_undiscounted .*= scaling^2
    end

    return (
        discounted = DataFrame(zone=zones, type=types, category=categories, value=values_discounted),
        undiscounted = DataFrame(zone=zones, type=types, category=categories, value=values_undiscounted)
    )
end

"""
    get_detailed_costs_benders(
        system::System,
        operational_costs::DataFrame,
        settings::NamedTuple,
        scaling::Float64
    )

Combine fixed costs from the planning problem with operational costs from subproblems.
Returns a NamedTuple `(discounted=df_discounted, undiscounted=df_undiscounted)` with the two 
DataFrames having columns: zone, type, category, value.
"""
function get_detailed_costs_benders(
    system::System,
    operational_costs::DataFrame,
    settings::NamedTuple,
    scaling::Float64
)
    # Get fixed costs (Investment, FixedOM) from system
    fixed_costs = get_fixed_costs_benders(system, settings, scaling)

    # Apply discounting to operational costs if needed
    system_period_index = period_index(system)
    discount_rate = settings.DiscountRate
    period_lengths = settings.PeriodLengths
    period_length = period_lengths[system_period_index]
    period_start_year = total_years(period_lengths[1:system_period_index-1])
    discount_factor = present_value_factor(discount_rate, period_start_year)
    opexmult = present_value_annuity_factor(discount_rate, period_lengths[system_period_index])

    if isempty(operational_costs)
        return (discounted=fixed_costs.discounted, undiscounted=fixed_costs.undiscounted)
    end

    # Apply discounting to operational costs
    op_discounted = operational_costs
    op_undiscounted = deepcopy(operational_costs)
    # Discounted: Variable costs are raw sums; they get the full opex multiplier
    op_discounted.value .*= discount_factor * opexmult
    # Undiscounted: Variable costs need to be multiplied by period length to get CF terms
    op_undiscounted.value .*= period_length

    # Combine fixed costs with operational costs and return the result
    return (
        discounted = vcat(fixed_costs.discounted, op_discounted),
        undiscounted = vcat(fixed_costs.undiscounted, op_undiscounted)
    )
end

"""
    get_fixed_costs_benders(system::System, settings::NamedTuple, scaling::Float64)

Compute fixed costs (Investment, FixedOM) from the planning problem.
Returns (discounted=df, undiscounted=df) for Benders decomposition.
"""
function get_fixed_costs_benders(system::System, settings::NamedTuple, scaling::Float64)
    # Ensure cf_period_* attributes are available for undiscounted cost calculations
    undo_discount_fixed_costs!(system, settings)

    zones = String[]
    types = String[]
    categories = Symbol[]
    values_discounted = Float64[]
    values_undiscounted = Float64[]

    edges, edge_asset_map = get_edges(system, return_ids_map=true)
    storages, storage_asset_map = get_storages(system, return_ids_map=true)

    # Collect fixed costs from edges (Investment/FixedOM are both discounted and undiscounted at period start)
    for e in edges
        inv_pv, inv_cf = compute_investment_cost(e)
        fom_pv, fom_cf = compute_fixed_om_cost(e)

        (inv_pv == 0 && inv_cf == 0 && fom_pv == 0 && fom_cf == 0) && continue

        zone = get_zone_name(e)
        asset_type = get_type(edge_asset_map[id(e)])

        for (category, cost_pv, cost_cf) in [(:Investment, inv_pv, inv_cf), (:FixedOM, fom_pv, fom_cf)]
            (cost_pv == 0 && cost_cf == 0) && continue
            push!(zones, zone)
            push!(types, asset_type)
            push!(categories, category)
            push!(values_discounted, cost_pv)
            push!(values_undiscounted, cost_cf)
        end
    end

    # Collect fixed costs from storages (Investment/FixedOM are both discounted and undiscounted at period start)
    for g in storages
        inv_pv, inv_cf = compute_investment_cost(g)
        fom_pv, fom_cf = compute_fixed_om_cost(g)

        (inv_pv == 0 && inv_cf == 0 && fom_pv == 0 && fom_cf == 0) && continue

        zone = get_zone_name(g)
        asset_type = get_type(storage_asset_map[id(g)])

        for (category, cost_pv, cost_cf) in [(:Investment, inv_pv, inv_cf), (:FixedOM, fom_pv, fom_cf)]
            (cost_pv == 0 && cost_cf == 0) && continue
            push!(zones, zone)
            push!(types, asset_type)
            push!(categories, category)
            push!(values_discounted, cost_pv)
            push!(values_undiscounted, cost_cf)
        end
    end

    # Apply discounting to fixed costs
    system_period_index = period_index(system)
    discount_rate = settings.DiscountRate
    period_lengths = settings.PeriodLengths
    period_start_year = total_years(period_lengths[1:system_period_index-1])
    discount_factor = present_value_factor(discount_rate, period_start_year)

    # Investment/FixedOM values hold pv_period_* * capacity (PV at period start)
    values_discounted .*= discount_factor

    if scaling != 1.0
        values_discounted .*= scaling^2
        values_undiscounted .*= scaling^2
    end

    return (
        discounted = DataFrame(zone=zones, type=types, category=categories, value=values_discounted),
        undiscounted = DataFrame(zone=zones, type=types, category=categories, value=values_undiscounted)
    )
end

# Utilities for aggregation and validation
"""
    aggregate_costs_by_type(costs_df::DataFrame)

Aggregate detailed costs by asset type.
Returns a DataFrame with one row per (type, category) combination.
"""
function aggregate_costs_by_type(costs_df::DataFrame)
    if isempty(costs_df)
        return DataFrame(type=String[], category=Symbol[], value=Float64[])
    end
    return combine(groupby(costs_df, [:type, :category]), :value => sum => :value)
end

"""
    aggregate_costs_by_zone(costs_df::DataFrame)

Aggregate detailed costs by zone.
Returns a DataFrame with one row per (zone, category) combination.
"""
function aggregate_costs_by_zone(costs_df::DataFrame)
    if isempty(costs_df)
        return DataFrame(zone=String[], category=Symbol[], value=Float64[])
    end
    return combine(groupby(costs_df, [:zone, :category]), :value => sum => :value)
end

"""
    aggregate_operational_costs(cost_dfs::Vector{DataFrame})

Aggregate operational costs from multiple subproblems into a single DataFrame.
Sums values across subproblems for each (zone, type, category) combination.

Used for Benders decomposition where operational costs is distributed across multiple subproblems.
"""
function aggregate_operational_costs(cost_dfs::Vector{DataFrame})
    if all(isempty, cost_dfs)
        return DataFrame(zone=String[], type=String[], category=Symbol[], value=Float64[])
    end
    
    combined = reduce(vcat, filter(!isempty, cost_dfs))
    return combine(groupby(combined, [:zone, :type, :category]), :value => sum => :value)
end

"""
    add_total_row!(df::DataFrame, group_col::Symbol)

Add `Total` row and `Total` column to the DataFrame.
"""
function add_total_row!(df::DataFrame, group_col::Symbol)
    if isempty(df)
        return df
    end
    
    # Total for each category
    total_by_category = combine(groupby(df, :category), :value => sum => :value)
    total_by_category[!, group_col] .= "Total"
    
    # Overall total
    grand_total = sum(total_by_category.value)
    total_row = DataFrame(group_col => ["Total"], :category => [:Total], :value => [grand_total])

    append!(df, total_by_category)
    append!(df, total_row)

    return df
end

function validate_total_cost(
    grand_total::Real,
    model::Union{Model,NamedTuple}, 
    discounted::Bool, 
    scaling::Float64; 
    validation_tolerance::Float64=1e-6
)::Bool
    # Validate the total cost against the objective value
    # Get objective value for validation (apply same discounting/scaling)
    if discounted
        objective_value = (value(model[:eDiscountedFixedCost]) + value(model[:eDiscountedVariableCost])) * scaling^2
    else
        objective_value = (value(model[:eFixedCost]) + value(model[:eVariableCost])) * scaling^2
    end
    validation_diff = abs(grand_total - objective_value)

    # Under parameter scaling, the objective is reconstructed by ×S^2 from a model solved
    # in scaled space; in the case of a Benders run, the solver's reported objective and 
    # a primal cost re-evaluation then diverge at the solver-tolerance level. 
    # Relax the relative threshold with `scaling` so this artifact is not flagged, while 
    # errors orders of magnitude larger (missing categories, wrong S power)
    # are still caught. At scaling == 1.0 the tolerance is unchanged (strict 1e-6).

    if isa(model, Model)
        is_valid = validation_diff < validation_tolerance * max(abs(objective_value), 1.0)
    elseif isa(model, NamedTuple)
        is_valid = validation_diff < validation_tolerance * max(abs(objective_value), 1.0) * sqrt(max(1.0, scaling))
    end
    
    !is_valid && @warn "Objective value validation failed. Validation difference: $validation_diff"
    return is_valid
end

"""
    reshape_costs_wide(df::DataFrame, group_col::Symbol)

Reshape cost DataFrame from long to wide format.
"""
function reshape_costs_wide(df::DataFrame, group_col::Symbol)
    if isempty(df)
        return df
    end
    
    wide_df = unstack(df, group_col, :category, :value, fill=0.0)
    
    cost_cols = [col for col in names(wide_df) if col != string(group_col) && Symbol(col) in COST_CATEGORIES]
    if !isempty(cost_cols)
        wide_df[!, :Total] = sum(wide_df[!, col] for col in cost_cols)
    end
    
    return wide_df
end
