# Running a Macro Model

```@index
Pages = ["ref_run_case.md"]
```

## `run_case`
```@docs
MacroEnergy.run_case
```

## Solve status

Checks applied to each solved model, and the exceptions they raise. See
[Run Status File](@ref "manual-outputs-run-status") for the file these outcomes are
recorded in.

```@docs
MacroEnergy.assert_solved
MacroEnergy.solution_outcome
MacroEnergy.unbounded_planning_diagnostic
MacroEnergy.InfeasibleModel
MacroEnergy.UnboundedModel
MacroEnergy.SolveFailed
MacroEnergy.PeriodOutcome
```

## Run status file

```@docs
MacroEnergy.run_status_running
MacroEnergy.run_status_success
MacroEnergy.run_status_failure
MacroEnergy.write_run_status
```
## Flow credit model accounting

Each edge calls `add_flow_credit_payment!` while adding its variable costs. The helper subtracts the weighted payment directly from `eVariableCost`, including when VOM is zero. Monolithic and Benders then apply their existing operating-cost discounting.

During operation-model construction, the flow credit uses the existing edge traversal and requires no separate JuMP payment expressions. The output helpers calculate separate payments from solved flows. See [Flow Credit Payments Output](@ref manual-outputs-flow_credit).

```@docs
MacroEnergy.add_flow_credit_payment!
MacroEnergy.set_operating_cost_lower_bounds!
MacroEnergy.default_operating_cost_lower_bounds
```

## Investment credit model accounting

Each edge and storage calls `add_investment_credit_payment!` while adding its investment cost. The helper subtracts the credit directly from `eInvestmentFixedCost`, using the same cost attribute as the investment cost, so the credit is discounted with the other fixed costs in Monolithic models and in the Benders planning problem.

The output helpers calculate the credit separately from the solved new capacity, or from the credited capacity under a budget. See [Investment Credits Output](@ref manual-outputs-investment_credit).

An [`InvestmentCreditBudgetConstraint`](@ref) moves the credit of the components in its scope from the new capacity to a credited capacity, created once per period by [`credited_capacity!`](@ref MacroEnergy.credited_capacity!). Output paths that rebuild `eInvestmentFixedCost` per component call [`add_credit_budget_correction!`](@ref MacroEnergy.add_credit_budget_correction!) so the budget is kept.

```@docs
MacroEnergy.add_investment_credit_payment!
```
