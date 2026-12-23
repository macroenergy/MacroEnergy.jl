module TestInvestmentCreditBudget

using Test
using JuMP
using HiGHS
using CSV
using DataFrames
using Logging
using MacroEnergy

include("asset_tests/asset_test_utilities.jl")
using .AssetTestUtilities

const ME = MacroEnergy
const WACC = 0.08
const CRP = 20
const RATE = 0.3
const CRF = ME.capital_recovery_factor(WACC, CRP)
const SETTINGS = AssetTestUtilities.case_settings()

budget_constraint(budget) = ME.InvestmentCreditBudgetConstraint(; config = ME.InvestmentCreditBudgetConstraintConfig(budget))

# `solarA` in location A (cost 100) and `windB` in location B (cost 110) serve a peak demand of 4.
# With one period and a zero discount rate, a unit of new capacity costs `investment_cost * CRF` in the objective.
function make_budget_system(; rate = RATE, budget = nothing, location_budgets = Dict{Symbol,Float64}(),
    costs = (100.0, 110.0), annualized_a = nothing, nsd = false)
    system = make_test_system([ME.Electricity])
    sink = make_demand_node(ME.Electricity, :sink, system.time_data[:Electricity], [2.0, 4.0, 1.0])
    if nsd
        # Costly non-served demand keeps Benders subproblems feasible at zero capacity; the optimum never uses it.
        sink.max_nsd = [1.0]
        sink.price_nsd = [1e4]
        push!(sink.constraints, ME.MaxNonServedDemandConstraint())
    end
    push_locations!(system, sink)
    for (asset_id, loc, cost) in ((:solarA, :A, costs[1]), (:windB, :B, costs[2]))
        data = Dict{Symbol,Any}(
            :id => asset_id, :location => loc, :can_expand => true, :can_retire => false,
            :existing_capacity => 0.0, :investment_cost => cost, :wacc => WACC,
            :capital_recovery_period => CRP, :availability => [1.0, 1.0, 1.0], :end_vertex => :sink,
            :investment_credit_rate => rate,
        )
        if asset_id == :solarA && !isnothing(annualized_a)
            data[:investment_cost] = 0.0
            data[:annualized_investment_cost] = annualized_a
        end
        push!(system.assets, ME.make(ME.VRE, data, system))
    end
    isnothing(budget) || push!(system.constraints, budget_constraint(budget))
    for (loc, value) in location_budgets
        push!(system.locations, ME.Location(; id = loc, system = system, constraints = [budget_constraint(value)]))
    end
    return system
end

edge_of(system, asset_id) = only(a for a in system.assets if ME.id(a) == asset_id).edge
built(system, asset_id) = value(ME.new_capacity(edge_of(system, asset_id)))
credited(system, asset_id) = get(ME.credited_capacity_values(system), ME.id(edge_of(system, asset_id)), NaN)
solved(system) = (model = build_test_model(system); (system, model))

function test_config()
    @testset "Configuration" begin
        ct = ME.InvestmentCreditBudgetConstraint()
        ME.configure_constraint!(ct, Dict{Symbol,Any}(:budget => 5))
        @test ct.config.budget === 5.0
        for bad in (Dict{Symbol,Any}(), Dict{Symbol,Any}(:budget => -1.0), Dict{Symbol,Any}(:budget => NaN),
                    Dict{Symbol,Any}(:budget => Inf), Dict{Symbol,Any}(:budget => true),
                    Dict{Symbol,Any}(:budget => "5"), Dict{Symbol,Any}(:budget => nothing),
                    Dict{Symbol,Any}(:budget => 1.0, :lending_share => 0.5))
            @test_throws ArgumentError ME.configure_constraint!(ME.InvestmentCreditBudgetConstraint(), bad)
        end
        @test ME.requires_constraint_config(ct)

        system = make_budget_system()
        @test_throws ErrorException ME.add_model_constraint!(budget_constraint(1.0), edge_of(system, :solarA), Model())
        system = make_budget_system(budget = 1.0)
        only(system.constraints).config = missing
        @test_throws ErrorException build_test_model(system)
    end
end

function test_small_model()
    @testset "A binding system budget caps the overnight credit" begin
        # 0.3 * 100 * s_A <= 60 credits 2 of the 4 units of solarA, the cheaper resource.
        system, model = solved(make_budget_system(budget = 60.0))
        @test built(system, :solarA) ≈ 4.0 atol = 1e-8
        @test credited(system, :solarA) ≈ 2.0 atol = 1e-8
        @test objective_value(model) ≈ (400.0 - 60.0) * CRF rtol = 1e-9
        # One euro of budget is worth CRF in the objective when wacc applies and CRP covers the horizon.
        @test -ME.dual_or_nan(only(system.constraints).constraint_ref) ≈ CRF rtol = 1e-6
    end

    @testset "Zero and non-binding budgets" begin
        no_credit = objective_value(build_test_model(make_budget_system(rate = 0.0)))
        full_credit = objective_value(build_test_model(make_budget_system()))
        @test objective_value(solved(make_budget_system(budget = 0.0))[2]) ≈ no_credit rtol = 1e-9
        system, model = solved(make_budget_system(budget = 1e6))
        @test objective_value(model) ≈ full_credit rtol = 1e-9
        @test credited(system, :solarA) ≈ built(system, :solarA) atol = 1e-8
        @test ME.dual_or_nan(only(system.constraints).constraint_ref) ≈ 0.0 atol = 1e-9
    end

    @testset "A location budget leaves other locations uncapped" begin
        # solarA's credit is capped at one unit; windB has no budget and keeps the credit on all its capacity.
        system, model = solved(make_budget_system(location_budgets = Dict(:A => 30.0)))
        @test built(system, :solarA) ≈ 1.0 atol = 1e-8
        @test built(system, :windB) ≈ 3.0 atol = 1e-8
        @test credited(system, :solarA) ≈ 1.0 atol = 1e-8
        @test isnan(credited(system, :windB))
        ct = only(system.locations[end].constraints)
        @test length(constraint_object(ct.constraint_ref).func.terms) == 1
        @test objective_value(model) ≈ (70.0 * 1 + 77.0 * 3) * CRF rtol = 1e-9
    end

    @testset "System and location budgets share the credited capacity" begin
        # The location row credits one unit of solarA; the rest of the system budget credits 30/33 of windB.
        system, model = solved(make_budget_system(budget = 60.0, location_budgets = Dict(:A => 30.0)))
        s_b = 30.0 / 33.0
        @test credited(system, :solarA) ≈ 1.0 atol = 1e-8
        @test credited(system, :windB) ≈ s_b atol = 1e-8
        @test built(system, :windB) ≈ s_b atol = 1e-8
        @test built(system, :solarA) ≈ 4.0 - s_b atol = 1e-8
        @test objective_value(model) ≈ (70.0 + 77.0 * s_b + 100.0 * (3.0 - s_b)) * CRF rtol = 1e-9
        # Every budget shares the same credited-capacity variables.
        system_ct = only(system.constraints)
        location_ct = only(system.locations[end].constraints)
        @test system_ct.credited_capacity === location_ct.credited_capacity
        @test length(system_ct.credited_capacity) == 2
        # Shadow prices: an extra system euro moves 1/33 unit of windB from uncredited solarA (saving 23 CRF per unit).
        @test -ME.dual_or_nan(system_ct.constraint_ref) ≈ 23.0 / 33.0 * CRF rtol = 1e-6
        @test -ME.dual_or_nan(location_ct.constraint_ref) ≈ 10.0 / 33.0 * CRF rtol = 1e-6
    end

    @testset "A location budget without credited components" begin
        system = make_budget_system(location_budgets = Dict(:C => 10.0))
        @test_logs (:warn, r"no component in location C has an investment credit") match_mode = :any build_test_model(system)
        @test ismissing(only(system.locations[end].constraints).constraint_ref)
    end

    @testset "Overnight cost from annualized_investment_cost" begin
        system, model = solved(make_budget_system(budget = 60.0, annualized_a = 100.0 * CRF))
        @test ME.overnight_investment_cost(edge_of(system, :solarA)) ≈ 100.0
        @test credited(system, :solarA) ≈ 2.0 atol = 1e-8
        @test objective_value(model) ≈ (400.0 - 60.0) * CRF rtol = 1e-9

        # An annualized-only cost keeps its missing wacc; only an explicit discount rate recovers an overnight cost.
        no_wacc = r"gives only `annualized_investment_cost` and no `wacc`"
        system = make_budget_system(annualized_a = 10.0)
        edge = edge_of(system, :solarA)
        edge.wacc = missing
        ME.compute_annualized_costs!(system, merge(SETTINGS, (DiscountRate = 0.05,)))
        @test ismissing(edge.wacc)
        @test ME.overnight_investment_cost(edge, 0.05) ≈ 10.0 / ME.capital_recovery_factor(0.05, CRP)
        @test_throws no_wacc ME.overnight_investment_cost(edge)

        # Such a component is an error in a budget's scope and keeps the full credit outside it.
        system = make_budget_system(budget = 60.0, annualized_a = 10.0)
        edge_of(system, :solarA).wacc = missing
        @test_throws no_wacc build_test_model(system)
        system = make_budget_system(location_budgets = Dict(:B => 30.0), annualized_a = 10.0)
        edge_of(system, :solarA).wacc = missing
        system, model = solved(system)
        @test termination_status(model) == OPTIMAL
        @test isnan(credited(system, :solarA))
    end

    @testset "Parameter scaling" begin
        reference = objective_value(build_test_model(make_budget_system(budget = 60.0)))
        S = 10.0
        system = make_budget_system(budget = 60.0, location_budgets = Dict(:A => 30.0))
        ME.scale!(system, S)
        @test only(system.constraints).config.budget ≈ 0.6
        @test only(system.locations[end].constraints).config.budget ≈ 0.3
        ME.unscale!(system, S)
        @test only(system.constraints).config.budget ≈ 60.0

        system = make_budget_system(budget = 60.0)
        ME.scale!(system, S)
        model = build_test_model(system)
        @test objective_value(model) * S^2 ≈ reference rtol = 1e-9
        @test credited(system, :solarA) * S ≈ 2.0 atol = 1e-8
    end
end

function test_outputs()
    @testset "Credit table, cost breakdown and budget summary" begin
        system, _ = solved(make_budget_system(budget = 60.0, location_budgets = Dict(:A => 30.0)))
        s_b = 30.0 / 33.0
        credits = ME.get_investment_credits(system, SETTINGS, 1.0)
        row_a = only(eachrow(credits[credits.resource_id .== "solarA", :]))
        row_b = only(eachrow(credits[credits.resource_id .== "windB", :]))
        @test row_a.credited_capacity ≈ 1.0 atol = 1e-8
        @test row_b.credited_capacity ≈ s_b atol = 1e-8
        @test row_a.overnight_credit ≈ 30.0 atol = 1e-6
        @test row_b.overnight_credit ≈ 30.0 atol = 1e-6
        @test row_a.annual_payment ≈ RATE * 100.0 * CRF atol = 1e-8
        @test row_a.discounted_payment ≈ RATE * 100.0 * CRF atol = 1e-8

        costs = ME.get_detailed_costs(system, SETTINGS, 1.0)
        credit_rows = costs.discounted[costs.discounted.category .== :InvestmentCredit, :]
        @test sum(credit_rows.value) ≈ -sum(credits.discounted_payment) rtol = 1e-9
        @test sum(credit_rows.value) ≈ -RATE * (100.0 + 110.0 * s_b) * CRF rtol = 1e-9

        budgets = ME.get_investment_credit_budgets(system, SETTINGS, 1.0)
        @test budgets.location == ["all", "A"]
        @test budgets.budget ≈ [60.0, 30.0]
        @test budgets.overnight_credit ≈ [60.0, 30.0] atol = 1e-6
        @test budgets.budget_utilization ≈ [1.0, 1.0] atol = 1e-8
        @test budgets.shadow_price ≈ [23.0, 10.0] ./ 33.0 .* CRF rtol = 1e-6
        @test all(isnan, ME.get_investment_credit_budgets(system, SETTINGS, 1.0; shadow_price = false).shadow_price)

        # Without a budget the credit table is unchanged and the summary has one uncapped `all` row.
        plain, _ = solved(make_budget_system())
        plain_credits = ME.get_investment_credits(plain, SETTINGS, 1.0)
        @test only(plain_credits.credited_capacity[plain_credits.resource_id .== "solarA"]) ≈ built(plain, :solarA)
        path = tempname() * ".csv"
        ME.write_investment_credit_budgets(path, plain, SETTINGS, 1.0; shadow_price = false)
        row = only(eachrow(CSV.read(path, DataFrame)))
        @test (row.period, row.location, row.budget) == (1, "all", Inf)
        @test row.overnight_credit ≈ sum(plain_credits.overnight_credit) rtol = 1e-12
        @test row.overnight_credit ≈ RATE * 100.0 * 4.0 rtol = 1e-8
        @test (row.budget_utilization, row.shadow_price) == (0.0, 0.0)

        # Without credits the row is zero.
        no_credit, _ = solved(make_budget_system(rate = 0.0))
        @test NamedTuple(only(eachrow(ME.get_investment_credit_budgets(no_credit, SETTINGS, 1.0)))) ==
            (period = 1, location = "all", budget = Inf, overnight_credit = 0.0, budget_utilization = 0.0, shadow_price = 0.0)
    end

    @testset "Myopic release keeps the credited capacity" begin
        system, _ = solved(make_budget_system(budget = 60.0))
        ct = only(system.constraints)
        ME.release_model_references!(system)
        @test ismissing(ct.constraint_ref)
        @test ct.credited_capacity[ME.id(edge_of(system, :solarA))] isa Float64
        @test credited(system, :solarA) ≈ 2.0 atol = 1e-8
    end
end

########################## Solve and write through the case workflow ##########################

function settings_for(; algorithm = "Monolithic", horizon = "PerfectForesight")
    return ME.configure_settings(Dict{Symbol,Any}(
        :SolutionAlgorithm => algorithm, :ExpansionHorizon => horizon,
        :PeriodLengths => [1], :DiscountRate => 0.0,
        :BendersSettings => Dict{Symbol,Any}(
            :Distributed => false, :MaxIter => 100, :ConvTol => 1e-8,
            :ExpectFeasibleSubproblems => true, :IncludeSubproblemSlacksAutomatically => false),
        :MyopicSettings => Dict{Symbol,Any}(:ReturnModels => true),
    ))
end

function optimizer_for(algorithm)
    options = ("output_flag" => false, "primal_feasibility_tolerance" => 1e-9, "dual_feasibility_tolerance" => 1e-9)
    # Benders planning and subproblems use HiGHS ipx, with HiGHS's default crossover.
    benders_options = (options..., "solver" => "ipx")
    return algorithm == "Benders" ?
        ME.create_optimizer_benders(HiGHS.Optimizer, HiGHS.Optimizer, benders_options, benders_options) :
        ME.create_optimizer(HiGHS.Optimizer, nothing, options)
end

function find_results(root)
    for (dir, _, files) in walkdir(root)
        "investment_credit_budgets.csv" in files && return dir
    end
    error("no investment_credit_budgets.csv under $root")
end

read_csv(dir, file) = CSV.read(joinpath(dir, file), DataFrame)
cost_value(df, variable) = only(df.value[df.variable .== variable])

function test_case_workflow()
    @testset "Outputs with $algorithm and $horizon" for (algorithm, horizon) in (
        ("Monolithic", "PerfectForesight"), ("Benders", "PerfectForesight"), ("Monolithic", "Myopic"))
        mktempdir() do root
            system = make_budget_system(budget = 60.0, location_budgets = Dict(:A => 30.0), nsd = true)
            system.data_dirpath = root
            settings = settings_for(; algorithm, horizon)
            ME.prepare_case!([system], settings)
            logger = Test.TestLogger(min_level = Logging.Warn)
            with_logger(logger) do
                case, model = ME.solve_case(ME.Case([system], settings), optimizer_for(algorithm))
                if horizon == "PerfectForesight"
                    ME.postprocess!(case, model)
                    ME.write_outputs(root, case, model)
                end
            end
            # A cost rebuild that dropped the budget would fail the objective validation of the cost breakdown.
            @test !any(r -> occursin("validation failed", string(r.message)), logger.logs)

            results = find_results(root)
            budgets = read_csv(results, "investment_credit_budgets.csv")
            @test budgets.location == ["all", "A"]
            @test budgets.overnight_credit ≈ [60.0, 30.0] rtol = 1e-6
            if algorithm == "Benders"
                @test all(isnan, budgets.shadow_price)
            else
                @test budgets.shadow_price ≈ [23.0, 10.0] ./ 33.0 .* CRF rtol = 1e-5
            end

            credits = read_csv(results, "investment_credits.csv")
            @test sum(credits.overnight_credit) ≈ 60.0 rtol = 1e-6
            by_type = read_csv(results, "costs_by_type.csv")
            credit_total = sum(by_type.value[(by_type.category .== "InvestmentCredit") .& (by_type.type .!= "Total")])
            @test credit_total ≈ -sum(credits.discounted_payment) rtol = 1e-6

            costs = read_csv(results, "costs.csv")
            undiscounted = read_csv(results, "undiscounted_costs.csv")
            if horizon == "PerfectForesight"
                s_b = 30.0 / 33.0
                expected = (70.0 + 77.0 * s_b + 100.0 * (3.0 - s_b)) * CRF
                @test cost_value(costs, "DiscountedTotalCost") ≈ expected rtol = 1e-6
                @test cost_value(undiscounted, "TotalCost") ≈ expected rtol = 1e-6
            end
        end
    end
end

@testset "Investment Credit Budgets" begin
    test_config()
    test_small_model()
    test_outputs()
    test_case_workflow()
end

end # module
