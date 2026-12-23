module TestPolicyBudgets

using Test
using HiGHS
using JuMP
import MacroEnergy:
    AggregatedDemandConstraint,
    BalanceData,
    CO2,
    CO2CapConstraint,
    CO2Captured,
    CO2StorageConstraint,
    Node,
    TimeData,
    add_linking_variables!,
    add_model_constraint!,
    compute_slack_cost,
    create_optimizer,
    empty_system,
    generate_model,
    get_balance,
    get_nodes,
    get_policy_constraints_to_relax,
    id,
    load_case,
    operation_model!,
    planning_model!,
    policy_budget_lower_bound,
    scale!,
    solution_algorithm,
    subperiod_indices

include("utilities.jl")

const test_path = joinpath(@__DIR__, "test_small_case")

cap_nodes(case) = [n for n in get_nodes(case.systems[1]) if haskey(n.rhs_policy, CO2CapConstraint)]
budgets(n) = only(values(n.policy_budgeting_vars))

function solved_model(case)
    model = generate_model(case, create_optimizer(HiGHS.Optimizer), solution_algorithm(case))
    set_silent(model)
    optimize!(model)
    return model
end

function test_policy_budget_lower_bound()
    @testset "policy_budget_lower_bound" begin
        # Without the field, the budgets are free.
        case = load_case(test_path)
        @test all(n -> isempty(policy_budget_lower_bound(n)), get_nodes(case.systems[1]))
        free = solved_model(case)
        @test termination_status(free) == MOI.OPTIMAL
        @test !any(has_lower_bound, Iterators.flatten(budgets.(cap_nodes(case))))

        # The small case meets the documented conditions, so a bound of zero keeps the optimal cost.
        mktempdir_released() do dir
            path = joinpath(dir, "case")
            cp(test_path, path)
            nodes_file = joinpath(path, "system", "nodes.json")
            nodes = replace(read(nodes_file, String),
                "\"rhs_policy\"" => "\"policy_budget_lower_bound\": {\"CO2CapConstraint\": 0}, \"rhs_policy\""; count=1)
            write(nodes_file, nodes)

            case = load_case(path)
            bounded = solved_model(case)
            with_field = [n for n in cap_nodes(case) if !isempty(policy_budget_lower_bound(n))]
            @test id.(with_field) == [:co2_sink_1]
            @test policy_budget_lower_bound(only(with_field), CO2CapConstraint) === 0.0
            for n in cap_nodes(case)
                @test all(v -> has_lower_bound(v) == (n in with_field), budgets(n))
            end
            @test all(v -> lower_bound(v) == 0.0, budgets(only(with_field)))
            @test termination_status(bounded) == MOI.OPTIMAL
            @test objective_value(bounded) ≈ objective_value(free) rtol = 1e-6
        end
    end
end

function test_lower_bound_scales_with_the_right_hand_side()
    @testset "policy_budget_lower_bound scales with rhs_policy" begin
        case = load_case(test_path)
        n = first(cap_nodes(case))
        n.policy_budget_lower_bound[CO2CapConstraint] = n.rhs_policy[CO2CapConstraint]
        unscaled = n.rhs_policy[CO2CapConstraint]
        scale!(case.systems, 1e3)
        @test n.rhs_policy[CO2CapConstraint] != unscaled
        @test policy_budget_lower_bound(n, CO2CapConstraint) == n.rhs_policy[CO2CapConstraint]
    end
end

# Commodity, constraint, balance it reads and a `rhs_policy` that the inflow of 50 misses by 20.
const POLICIES = (
    (CO2, CO2CapConstraint, :emissions, 30.0),
    (CO2Captured, CO2StorageConstraint, :co2_storage, 30.0),
    (CO2, AggregatedDemandConstraint, :demand_flow, 70.0),
)

# A node with a fixed inflow of 5 per time step: 10 in each of two subperiods with weights 2 and 3.
function policy_node((commodity, ct_type, balance, rhs); price=nothing)
    timedata = TimeData{commodity}(; time_interval=1:1:4, subperiods=[1:1:2, 3:1:4], subperiod_indices=[1, 2],
        subperiod_weights=Dict(1 => 2.0, 2 => 3.0))
    node = Node{commodity}(; id=Symbol(balance, :_node), timedata, constraints=[ct_type()],
        balance_data=Dict(balance => BalanceData()), rhs_policy=Dict{DataType,Float64}(ct_type => rhs))
    isnothing(price) || (node.price_unmet_policy[ct_type] = price)

    model = Model(HiGHS.Optimizer)
    set_silent(model)
    @variable(model, vREF == 1)
    model[:eVariableCost] = AffExpr(0.0)
    add_linking_variables!(node, model)
    planning_model!(node, model)
    operation_model!(node, model)
    @variable(model, inflow[1:4] == 5.0)
    foreach(t -> add_to_expression!(get_balance(node, balance, t), inflow[t]), 1:4)
    add_model_constraint!(only(node.constraints), node, model)
    @objective(model, Min, model[:eVariableCost])
    return node, model
end

function test_priced_slack()
    @testset "price_unmet_policy relaxes $(policy[2])" for policy in POLICIES
        _, hard = policy_node(policy)
        optimize!(hard)
        @test termination_status(hard) == MOI.INFEASIBLE

        node, soft = policy_node(policy; price=7.0)
        optimize!(soft)
        @test termination_status(soft) == MOI.OPTIMAL
        @test objective_value(soft) ≈ 7.0 * 20.0
        @test compute_slack_cost(node) ≈ 7.0 * 20.0
    end
end

function test_constraints_relaxed_automatically()
    @testset "Automatic slacks relax the policies without their own price" begin
        nodes = [first(policy_node(policy)) for policy in POLICIES]
        system = empty_system(@__DIR__)
        append!(system.locations, nodes)
        rows(node) = [only(node.constraints).constraint_ref[w] for w in subperiod_indices(node)]
        cap, storage, demand = nodes

        less, greater = get_policy_constraints_to_relax(system)
        @test less == [rows(cap); rows(storage)]
        @test greater == rows(demand)

        # A price for another policy leaves the constraint without a slack, so it is still relaxed.
        storage.price_unmet_policy[CO2CapConstraint] = 7.0
        cap.price_unmet_policy[CO2CapConstraint] = 7.0
        less, greater = get_policy_constraints_to_relax(system)
        @test less == rows(storage)
        @test greater == rows(demand)
    end
end

test_policy_budget_lower_bound()
test_lower_bound_scales_with_the_right_hand_side()
test_priced_slack()
test_constraints_relaxed_automatically()

end # module TestPolicyBudgets
