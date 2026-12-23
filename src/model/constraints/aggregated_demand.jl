Base.@kwdef mutable struct AggregatedDemandConstraint <: PolicyConstraint
    value::Union{Missing,Vector{Float64}} = missing
    constraint_dual::Union{Missing,Vector{Float64}} = missing
    constraint_ref::Union{Missing,JuMPConstraint} = missing
end

@doc raw"""
    add_model_constraint!(ct::AggregatedDemandConstraint, n::Node{T}, model::Model) where {T}

Constraint for the total commodity flow into `n` to be greater than or equal to the value of the `rhs_policy` for the `AggregatedDemand` constraint type.
If the `price_unmet_policy` is also specified, then a slack variable is added to the constraint to allow for the total flow to fall short of the value of the `rhs_policy`, incurring in a penalty cost.

The functional form of the constraint is:

```math
\begin{aligned}
    \sum_{t \in \text{time\_interval(n)}} \text{demand_flow(n, t)} + \text{slack(n)} \geq \text{rhs\_policy(n)}
\end{aligned}
```
"Demand Flow" in the above equation is the net balance commodity flow into the demand node `n`.
"""
function add_model_constraint!(ct::AggregatedDemandConstraint, n::Node{T}, model::Model) where {T}
    ct_type = typeof(ct)

    subperiod_balance = @expression(model, [w in subperiod_indices(n)], 0 * model[:vREF])

    for t in time_interval(n)
        w = current_subperiod(n,t)
        add_to_expression!(
            subperiod_balance[w],
            subperiod_weight(n, w),
            get_balance(n, :demand_flow, t),
        )
    end

    add_priced_policy_slack!(subperiod_balance, ct_type, n, model, 1)

    ct.constraint_ref = @constraint(
        model,
        [w in subperiod_indices(n)],
        subperiod_balance[w] >=
        n.policy_budgeting_vars[Symbol(string(ct_type) * "_Budget")][w]
    )


end

