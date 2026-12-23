# [Investment Credits Output](@id manual-outputs-investment_credit)

The credit files, `investment_credits.csv` and [`investment_credit_budgets.csv`](@ref manual-outputs-investment_credit-budgets), follow the `Costs` output controls. Set `OutputSettings.Write.Costs` to `false` to omit them. `OutputSettings.Format.Costs`, or a global `OutputSettings.Format`, selects `.csv`, `.csv.gz`, or `.parquet`. CSV is the default. Values retain full precision.

## Contents

[Overview](@ref manual-outputs-investment_credit-overview) | [Columns](@ref manual-outputs-investment_credit-columns) | [Accounting](@ref manual-outputs-investment_credit-accounting) | [Budget Summary](@ref manual-outputs-investment_credit-budgets) | [Configuration](@ref manual-outputs-investment_credit-configuration) | [See Also](@ref manual-outputs-investment_credit-see-also)

## [Overview](@id manual-outputs-investment_credit-overview)

**File:** `investment_credits.csv`

Macro writes this file in each period's results directory. It reports investment credits, with one row per resource and credited component (edge or storage). Monolithic and Benders use the same columns.

The file uses a fixed long format, independent of `OutputSettings.Layout`. Zero-rate components and components that cannot expand are omitted. If all rates are zero, the file contains only the header. A component with a positive rate and no new capacity has a zero-credit row.

## [Columns](@id manual-outputs-investment_credit-columns)

| Column | Type | Description |
|---|---|---|
| `period` | Integer | Original investment-period index |
| `resource_id` | String | Asset ID, retaining vintage identity |
| `component_id` | String | Credited edge or storage ID |
| `zone` | String | Region of the component |
| `type` | String | Asset type |
| `tags` | String | Asset tags separated by `\|` |
| `commodity` | String | Commodity type of the component |
| `investment_credit_rate` | Float64 | Share of the investment cost credited |
| `credited_capacity` | Float64 | New capacity receiving the credit: all new capacity, or the credited capacity under an [investment credit budget](@ref investment_credit_budget) |
| `overnight_credit` | Float64 | Credit on the overnight investment cost of the credited capacity, in original monetary units; without a budget, `investment_credit_rate` times the `capex.csv` value |
| `annual_payment` | Float64 | Credit on the annualized investment cost |
| `undiscounted_payment` | Float64 | Undiscounted credit over the payment years within the horizon: `annual_payment` times ``\min(\mathrm{CRP}, M_p)``, as for the undiscounted `Investment` cost |
| `discounted_payment` | Float64 | Credit discounted to the case start |

All values are restored from parameter scaling.

## [Accounting](@id manual-outputs-investment_credit-accounting)

For a component with rate ``r``, overnight investment cost ``I`` and credited capacity ``K`` (when only `annualized_investment_cost` is given, ``I`` is recovered from it as in `capex.csv`):

```math
\begin{aligned}
P^{\mathrm{overnight}} &= r I K, \\
P^{\mathrm{annual}} &= r\, \text{annualized\_investment\_cost}\, K, \\
P^{\mathrm{undiscounted}} &= r\, \text{cf\_period\_investment\_cost}\, K, \\
P^{\mathrm{discounted}} &= \mathrm{DF}_p\, r\, \text{pv\_period\_investment\_cost}\, K.
\end{aligned}
```

The sum of `discounted_payment` equals the magnitude of the negative `InvestmentCredit` category in the discounted cost breakdown. The sum of `undiscounted_payment` equals the magnitude of the undiscounted `InvestmentCredit` category. Unlike `period_payment` in [`flow_credits.csv`](@ref manual-outputs-flow_credit), it is not limited to the years of period ``p``: like the investment cost, it covers ``\min(\mathrm{CRP}, M_p)`` years, where ``M_p`` is the number of years from the start of period ``p`` to the end of the horizon. The system cost total already includes this subtraction.

## [Budget Summary](@id manual-outputs-investment_credit-budgets)

**File:** `investment_credit_budgets.csv`

Macro writes this file in each period's results directory, with one row per [`InvestmentCreditBudgetConstraint`](@ref investment_credit_budget), system-wide first. A period without a budget gets one `all` row with an infinite `budget`, the overnight credit of all new capacity (zero without credits), and zero `budget_utilization` and `shadow_price`. The file follows the same `Costs` output controls as `investment_credits.csv`.

| Column | Type | Description |
|---|---|---|
| `period` | Integer | Original investment-period index |
| `location` | String | Location of the budget, or `all` for the system-wide budget |
| `budget` | Float64 | Budget on the overnight credit, in original monetary units |
| `overnight_credit` | Float64 | Overnight credit of the credited capacity in the budget's scope; the sum of `overnight_credit` in `investment_credits.csv` over those components |
| `budget_utilization` | Float64 | `overnight_credit / budget`; `NaN` for a zero budget |
| `shadow_price` | Float64 | Reduction of the discounted objective per unit of extra budget. `NaN` under Benders, where planning duals are not reported, and for a budget with no credited component in its scope |

## [Configuration](@id manual-outputs-investment_credit-configuration)

Set `investment_credit_rate` on an edge or storage with capacity, as described in [Investment Credits](@ref user_investment_credit). To cap the credit, add an [`InvestmentCreditBudgetConstraint`](@ref investment_credit_budget) to `system_data.json` or `locations.json`. Output is written through the ordinary results workflow; it requires no separate output switch.

## [See Also](@id manual-outputs-investment_credit-see-also)

- [Investment Credits](@ref user_investment_credit)
- [Costs Output](@ref manual-outputs-costs)
- [Edges](@ref)
- [Storage](@ref)
