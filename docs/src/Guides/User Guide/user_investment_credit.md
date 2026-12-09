# [Investment Credits](@id user_investment_credit)

## Contents

[Overview](@ref investment_credit_overview) | [Configure a Credit](@ref investment_credit_input) | [Accounting](@ref investment_credit_accounting) | [Budget](@ref investment_credit_budget) | [Multiple Periods](@ref investment_credit_periods) | [Outputs](@ref investment_credit_outputs)

## [Overview](@id investment_credit_overview)

An investment credit reduces the investment cost of new capacity by a fixed share. Investment tax credits (ITCs) are one application. Users choose the purpose and the eligible components. Macro records the credit separately from the investment cost.

Enter a positive `investment_credit_rate` when a credit applies, or zero when it does not. The model subtracts the credit once from the investment cost. Keep `investment_cost` at its value before the credit. An optional [budget](@ref investment_credit_budget) caps the total credit of a period, for the whole system or for one location.

!!! warning "Avoid counting the credit twice"
    If an input previously included a credit as a lower `investment_cost`, restore the cost before setting `investment_credit_rate`.

## [Configure a Credit](@id investment_credit_input)

`investment_credit_rate` is a finite scalar between 0 and 1: the share of the investment cost of new capacity returned as a credit. Its default is `0.0`. Strings, Boolean values, arrays, values outside ``[0, 1]`` and non-finite values are rejected.

For a VRE asset, add the rate to `edges.edge`:

```json
{
    "edges": {
        "edge": {
            "investment_cost": 900000.0,
            "investment_credit_rate": 0.3
        }
    }
}
```

The rate can be set on any edge or storage with capacity (`has_capacity = true`); a positive rate on a component without capacity is an error. For a Battery, set it on `storage`, `discharge_edge` or both, as for `investment_cost`. There is no asset-type or commodity whitelist.

The credit applies only to new capacity. Existing capacity, and components that cannot expand, receive no credit. The rate is dimensionless, so parameter scaling leaves it unchanged.

### A lower cost of capital as a credit

A credit can also represent new capacity financed at a lower cost of capital ``w^{der}`` than the component's `wacc` ``w``, over the same `capital_recovery_period` ``N``. The credit is then the share of the annuity saved:

```math
r = 1 - \frac{\mathrm{CRF}(w^{der}, N)}{\mathrm{CRF}(w, N)}.
```

This gives the same objective as setting `wacc` to ``w^{der}``, while the outputs keep the investment cost at ``w`` and report the saving as a credit.

## [Accounting](@id investment_credit_accounting)

Let ``r_y`` be the rate of component ``y`` and ``K_y`` its new capacity. The credit uses the same investment cost attribute as the investment cost term, so it follows its annuity, discounting and Myopic adjustments:

```math
\text{eInvestmentFixedCost} \mathrel{+}= (1 - r_y)\, \text{pv\_period\_investment\_cost}(y)\, K_y.
```

Without a [budget](@ref investment_credit_budget), the credit adds no decision variables or constraints. Payment reports calculate the credit separately from the solved new capacity (the credited capacity under a budget) and the supplied rate. This separate reporting does not add the credit to the objective again.

The credit belongs to the planning problem. Operating costs are unchanged, so Benders models need no additional settings.

## [Budget](@id investment_credit_budget)

An `InvestmentCreditBudgetConstraint` caps the total credit given to the new capacity built in a period, either for the whole system or for one location. The `budget` is in currency and caps the overnight credit: the rate times the overnight investment cost of the credited capacity. This is the `overnight_credit` column of the [Investment Credits Output](@ref manual-outputs-investment_credit). The overnight investment cost is `investment_cost`. When only `annualized_investment_cost` is given, it is that cost divided by the capital recovery factor of `wacc`. A credited component in a budget's scope that gives only `annualized_investment_cost` also needs a `wacc`; otherwise building the model raises an error.

For a system-wide budget, add the constraint to the `constraints` block of `system_data.json`:

```json
{
    "constraints": {
        "InvestmentCreditBudgetConstraint": { "budget": 10000000000.0 }
    }
}
```

For a location budget, add it to that location in `locations.json`:

```json
{
    "locations": [
        {
            "id": "SE",
            "constraints": {
                "InvestmentCreditBudgetConstraint": { "budget": 2000000000.0 }
            }
        },
        "NE"
    ]
}
```

`budget` must be a finite, non-negative number. A Boolean `true` is not a valid configuration.

Each credited component ``y`` in the scope of a budget gets a credited new capacity ``s_y``, and its credit applies to ``s_y`` instead of its new capacity ``K_y``. With ``I_y`` the overnight investment cost:

```math
\begin{aligned}
    0 \leq s_y &\leq K_y \\
    \text{eInvestmentFixedCost} &\mathrel{+}= \text{pv\_period\_investment\_cost}(y)\, K_y - r_y\, \text{pv\_period\_investment\_cost}(y)\, s_y \\
    \sum_{y \in \text{scope}} r_y\, I_y\, s_y &\leq \text{budget}
\end{aligned}
```

The system-wide budget covers every credited component. A location budget covers the credited components in that location. An edge is located like in the [grouped capacity constraints](@ref "Per-location limits"): its own `location`, otherwise its end vertex's location, otherwise its start vertex's location. A storage uses its own `location`. All budgets of a period share ``s_y``, so a component in a location with its own budget counts against both budgets. Components outside every budget keep the credit on all their new capacity.

A unit of credited capacity uses ``r_y I_y`` of the budget and lowers the period's investment cost by ``r_y\, \text{pv\_period\_investment\_cost}(y)``. Each unit of budget therefore saves ``\text{pv\_period\_investment\_cost}(y) / I_y`` on component ``y``: the capital recovery factor of `wacc` times the present-value annuity factor of the payment years within the horizon. This saving is equal across components only when they share `wacc` and `capital_recovery_period`.

The budget is set per period, in that period's inputs. Parameter scaling scales it like other costs. Like the credit itself, the budget belongs to the planning problem, so it also applies in the Benders planning problem.

## [Multiple Periods](@id investment_credit_periods)

The rate in period ``p`` applies only to the new capacity built in period ``p``. Each vintage therefore keeps the rate of the period in which it was built, and capacity carried over from earlier periods is not credited again. Separate resource IDs per vintage are not needed. Set each period's rate in that period's inputs, and set it to zero when the credit no longer applies. Macro does not infer eligibility or expiry from resource names or tags.

## [Outputs](@id investment_credit_outputs)

The cost breakdown files include a negative `InvestmentCredit` category. The separate [Investment Credits Output](@ref manual-outputs-investment_credit) reports the credit by period, resource and component. With a budget, `credited_capacity` is the credited capacity ``s_y``, and [`investment_credit_budgets.csv`](@ref manual-outputs-investment_credit-budgets) reports each budget's use and shadow price. Without a budget, that file has one `all` row with an infinite budget and a zero shadow price.

The cost total already includes the credit. Do not subtract the credit output again. A lower net model cost includes the subsidy transfer and does not imply an equal reduction in resource cost.
