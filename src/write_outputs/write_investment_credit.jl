"""
Investment credit of a component in model units, `(pv, cf)` as in `compute_investment_cost`;
positive for credit payments. `credited_capacity`, from [`credited_capacity_values`](@ref), limits
the credit of a component under an investment credit budget to its credited new capacity.
"""
function compute_investment_credit(o::Union{AbstractEdge,AbstractStorage},
    credited_capacity::AbstractDict{Symbol,Float64}=Dict{Symbol,Float64}())::NTuple{2,Float64}
    rate = investment_credit_rate(o)
    iszero(rate) && return (0.0, 0.0)
    inv_pv, inv_cf = compute_investment_cost(o)
    haskey(credited_capacity, id(o)) || return (rate * inv_pv, rate * inv_cf)
    credited = credited_capacity[id(o)]
    return (rate * pv_period_investment_cost(o) * credited, rate * cf_period_investment_cost(o) * credited)
end

function empty_investment_credits()
    return DataFrame(period=Int[], resource_id=String[], component_id=String[],
        zone=String[], type=String[], tags=String[], commodity=String[],
        investment_credit_rate=Float64[], credited_capacity=Float64[],
        overnight_credit=Float64[], annual_payment=Float64[],
        undiscounted_payment=Float64[], discounted_payment=Float64[])
end

"""Extract investment credits in original units, one row per resource and credited component."""
function get_investment_credits(system::System, settings::NamedTuple, scaling::Float64)
    # cf_period_* attributes are needed for the undiscounted payment.
    undo_discount_fixed_costs!(system, settings)
    result = empty_investment_credits()
    period = period_index(system)
    discount_factor = present_value_factor(settings.DiscountRate, total_years(settings.PeriodLengths[1:period-1]))
    tags = Dict(id(a) => format_asset_tags(a) for a in system.assets)
    credited = credited_capacity_values(system)
    for (asset, o) in credited_components(system)
        rate = investment_credit_rate(o)
        credited_capacity = get(credited, id(o), Float64(value(new_capacity(o))))
        credit_pv, credit_cf = compute_investment_credit(o, credited)
        push!(result, (period, string(id(asset)), string(id(o)), get_zone_name(o),
            get_type(asset), get(tags, id(asset), ""), string(get_commodity_name(o)),
            rate, credited_capacity * scaling,
            rate * overnight_investment_cost(o, Float64(settings.DiscountRate)) * credited_capacity * scaling^2,
            rate * annualized_investment_cost(o) * credited_capacity * scaling^2,
            credit_cf * scaling^2, credit_pv * discount_factor * scaling^2))
    end
    return result
end

function write_investment_credits(path::AbstractString, credits::DataFrame)
    write_dataframe(path, credits)
    return credits
end

write_investment_credits(path::AbstractString, system::System, settings::NamedTuple, scaling::Float64) =
    write_investment_credits(path, get_investment_credits(system, settings, scaling))

"""
    get_investment_credit_budgets(system, settings, scaling; shadow_price=true)

One row per [`InvestmentCreditBudgetConstraint`](@ref) of the period, in original units: its `location`
(`all` for the system-wide budget), `budget`, the `overnight_credit` of the credited new capacity in its
scope, `budget_utilization` (`overnight_credit / budget`) and `shadow_price`, the reduction of the
discounted objective per unit of extra budget (`NaN` when `shadow_price` is false, no dual is available
or no component is in scope). A period without a budget gets one `all` row with an infinite `budget`,
the overnight credit of all new capacity, and zero `budget_utilization` and `shadow_price`.
"""
function get_investment_credit_budgets(system::System, settings::NamedTuple, scaling::Float64; shadow_price::Bool=true)
    result = DataFrame(period=Int[], location=String[], budget=Float64[], overnight_credit=Float64[],
        budget_utilization=Float64[], shadow_price=Float64[])
    credited = credited_capacity_values(system)
    discount_rate = Float64(settings.DiscountRate)
    function overnight_credit(scope)
        credit = 0.0
        for (_, y) in credited_components(system)
            in_budget_scope(scope, y) || continue
            capacity = get(credited, id(y), Float64(value(new_capacity(y))))
            credit += investment_credit_rate(y) * overnight_investment_cost(y, discount_rate) * capacity
        end
        return credit * scaling^2
    end
    budgets = investment_credit_budgets(system)
    if isempty(budgets)
        # No budget leaves the credit uncapped, so the shadow price is exactly zero, also under Benders.
        push!(result, (period_index(system), "all", Inf, overnight_credit(missing), 0.0, 0.0))
    end
    for (scope, ct) in budgets
        budget = ct.config.budget * scaling^2
        credit = overnight_credit(scope)
        price = (shadow_price && !ismissing(ct.constraint_ref)) ? -dual_or_nan(ct.constraint_ref) : NaN
        push!(result, (period_index(system), ismissing(scope) ? "all" : string(scope), budget, credit,
            budget > 0 ? credit / budget : NaN, price))
    end
    return result
end

"""
    write_investment_credit_budgets(path, system, settings, scaling; shadow_price=true)

Write [`get_investment_credit_budgets`](@ref) to `path`, also for a period without an
[`InvestmentCreditBudgetConstraint`](@ref).
"""
function write_investment_credit_budgets(path::AbstractString, system::System, settings::NamedTuple, scaling::Float64;
    shadow_price::Bool=true)
    budgets = get_investment_credit_budgets(system, settings, scaling; shadow_price)
    write_dataframe(path, budgets)
    return budgets
end
