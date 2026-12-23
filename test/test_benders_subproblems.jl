module TestBendersSubproblems

using Test
using HiGHS
using JuMP
import MacroEnergy:
    AbstractTypeConstraint,
    AggregatedDemandConstraint,
    BalanceData,
    CO2CapConstraint,
    System,
    create_optimizer,
    generate_decomposed_system,
    get_nodes,
    get_settings,
    id,
    initialize_subproblem,
    load_case,
    subperiod_indices

const test_path = joinpath(@__DIR__, "test_small_case")

function build_subproblem(; direct::Bool, names::Bool)
    case = load_case(test_path)
    s = first(generate_decomposed_system(case.systems))
    # A copy with other settings, rather than assigning `s.settings`, so the test does not depend
    # on whether a loaded System's settings can be reassigned.
    settings = merge(s.settings, (EnableJuMPDirectModel = direct, EnableJuMPStringNames = names))
    system = System(s.data_dirpath, settings, s.commodities, s.time_data, s.assets, s.locations, s.input_data, s.constraints)
    optimizer = create_optimizer(HiGHS.Optimizer, nothing, ())
    return initialize_subproblem(system, optimizer, get_settings(case), false)
end

function test_subproblem_settings()
    @testset "Benders subproblems follow EnableJuMPDirectModel and EnableJuMPStringNames" begin
        for direct in (false, true), names in (false, true)
            @testset "direct = $direct, names = $names" begin
                model, linking = build_subproblem(; direct, names)
                @test (mode(model) == DIRECT) == direct
                @test solver_name(model) == "HiGHS"

                # Linking variables are looked up by name in every configuration.
                @test !isempty(linking)
                linking_vars = [variable_by_name(model, n) for n in linking]
                @test all(!isnothing, linking_vars)

                operational = setdiff(all_variables(model), [linking_vars; model[:vREF]])
                @test !isempty(operational)
                if names
                    @test any(v -> !isempty(name(v)), operational)
                else
                    @test all(v -> isempty(name(v)), operational)
                end
            end
        end
    end
end

function test_automatic_slack_signs()
    @testset "Automatic slacks relax policy constraints of both senses" begin
        case = load_case(test_path)
        system = first(generate_decomposed_system(case.systems))
        nodes = Dict(id(n) => n for n in get_nodes(system))
        # Turn one CO2 cap into a minimum: `AggregatedDemandConstraint` is the only `>=` policy.
        at_least, at_most = nodes[:co2_sink_1], nodes[:co2_sink_2]
        at_least.constraints = AbstractTypeConstraint[AggregatedDemandConstraint()]
        at_least.balance_data = Dict(:demand_flow => BalanceData())
        at_least.rhs_policy = Dict{DataType,Float64}(AggregatedDemandConstraint => 1000.0)

        model, _ = initialize_subproblem(system, create_optimizer(HiGHS.Optimizer, nothing, ()), get_settings(case), true)
        slack = model[:myslack_max]
        policy_rows(n, T) = [only(c for c in n.constraints if c isa T).constraint_ref[w] for w in subperiod_indices(n)]
        @test all(c -> normalized_coefficient(c, slack) == 1.0, policy_rows(at_least, AggregatedDemandConstraint))
        @test all(c -> normalized_coefficient(c, slack) == -1.0, policy_rows(at_most, CO2CapConstraint))
    end
end

test_subproblem_settings()
test_automatic_slack_signs()

end # module TestBendersSubproblems
