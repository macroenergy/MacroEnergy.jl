module TestCarbonIntensityCase

# Solves a small two-zone case with a CarbonIntensityConstraint from its input files, with each solution mode.

using Test
using CSV
using DataFrames
using HiGHS
using JSON3
using MacroEnergy

const COMMODITIES = ["Electricity", "NaturalGas", "CO2"]
const TARGET = 0.05

gas_plant(zone) = Dict(
    "id" => "gas_$zone", "timedata" => "Electricity", "fuel_commodity" => "NaturalGas", "co2_sink" => "co2",
    "existing_capacity" => 100.0, "can_expand" => false, "can_retire" => false,
    "fuel_consumption" => 2.0, "emission_rate" => 0.1, "fuel_start_vertex" => "fuel", "elec_end_vertex" => "elec_$zone",
)

function period_data(period)
    nodes(type, instances...) = Dict("type" => type, "global_data" => Dict("time_interval" => type), "instance_data" => collect(instances))
    power_node(zone, demand) = Dict(
        "id" => "elec_$zone", "location" => zone, "demand" => demand, "max_nsd" => [1.0], "price_nsd" => [1000.0], "constraints" => Dict("BalanceConstraint" => true),
    )
    asset(type, instances...) = Dict("type" => type, "global_data" => Dict(), "instance_data" => collect(instances))
    return Dict(
        "system_data" => Dict(
            "commodities" => COMMODITIES,
            "locations" => Dict("path" => "period_$period/locations.json"),
            "settings" => Dict("path" => "macro_settings.json"),
            "assets" => Dict("path" => "period_$period/assets"),
            "time_data" => Dict("path" => "period_$period/time_data.json"),
            "nodes" => Dict("path" => "period_$period/nodes.json"),
            "constraints" => Dict("CarbonIntensityConstraint" => Dict("power" => Dict(
                "target" => TARGET,
                "locations" => ["A"],
                "producers" => [
                    Dict("select" => Dict("asset_type" => "ThermalPower"), "edge" => "elec_edge"),
                    Dict("select" => Dict("asset_type" => "VRE"), "edge" => "edge"),
                ],
                "import_intensity" => 0.2,
            ))),
        ),
        "locations" => Dict("locations" => ["A", "B"]),
        "nodes" => Dict("nodes" => [
            nodes("Electricity", power_node("A", [10.0, 20.0, 30.0, 20.0, 30.0, 40.0]), power_node("B", fill(10.0, 6))),
            nodes("NaturalGas", Dict("id" => "fuel", "constraints" => Dict("BalanceConstraint" => true),
                "supply" => Dict("grid" => Dict("price" => [2.0])))),
            nodes("CO2", Dict("id" => "co2", "constraints" => Dict("BalanceConstraint" => false))),
        ]),
        # Two subperiods with different weights would hide errors in the weights if they were equal to 1
        "time_data" => Dict(
            "HoursPerTimeStep" => Dict(c => 1 for c in COMMODITIES),
            "HoursPerSubperiod" => Dict(c => 3 for c in COMMODITIES),
            "NumberOfSubperiods" => 2,
            "TotalHoursModeled" => 60,
        ),
        "assets/assets" => Dict(
            "gas" => asset("ThermalPower", gas_plant("A"), gas_plant("B")),
            "solar" => asset("VRE", Dict(
                "id" => "solar", "technology" => "Solar", "end_vertex" => "elec_A", "can_expand" => true, "can_retire" => false,
                "existing_capacity" => 0.0, "investment_cost" => 400.0, "variable_om_cost" => 1.0,
                "availability" => [0.5, 1.0, 0.7, 0.4, 0.9, 0.8])),
            "line" => asset("TransmissionLink", Dict(
                "id" => "line", "commodity" => "Electricity", "transmission_origin" => "elec_A", "transmission_dest" => "elec_B",
                "existing_capacity" => 15.0, "can_expand" => false, "can_retire" => false, "loss_fraction" => 0.02)),
        ),
    )
end

function write_case(dir, case_settings; periods=1)
    write_file(name, data) = (path = joinpath(dir, name * ".json"); mkpath(dirname(path)); open(io -> JSON3.write(io, data), path, "w"))
    data = [period_data(p) for p in 1:periods]
    write_file("system_data", Dict("case" => [d["system_data"] for d in data], "settings" => Dict("path" => "case_settings.json")))
    for (p, d) in enumerate(data), (name, content) in d
        name == "system_data" || write_file("period_$p/$name", content)
    end
    write_file("macro_settings", Dict{String,Any}())
    write_file("case_settings", case_settings)
    return dir
end

function solve(case_settings; periods=1, kwargs...)
    return mktempdir() do dir
        write_case(dir, case_settings; periods)
        run_case(dir; log_to_console=false, log_to_file=false, kwargs...)
        function read_all(name)
            files = String[]
            for (root, _, names) in walkdir(dir)
                name in names && push!(files, joinpath(root, name))
            end
            return [CSV.read(file, DataFrame) for file in sort(files)]
        end
        (standard = read_all("carbon_intensity.csv"), cost = [only(df.value[df.variable .== "DiscountedTotalCost"]) for df in read_all("costs.csv")])
    end
end

const QUIET = ("output_flag" => false,)

function same_result(a, b; rtol)
    @test a.cost ≈ b.cost rtol = rtol
    for (x, y) in zip(a.standard, b.standard), column in (:Emissions, :Import_Emissions, :Production, :Shadow_Price)
        @test only(x[!, column]) ≈ only(y[!, column]) rtol = rtol atol = 1e-3
    end
end

function test_carbon_intensity_case()
    @testset "CarbonIntensityConstraint solution modes" begin
        monolithic = solve(Dict("SolutionAlgorithm" => "Monolithic"); optimizer=HiGHS.Optimizer, optimizer_attributes=QUIET)
        row = only(only(monolithic.standard))
        @test row.Carbon_Intensity ≈ TARGET
        @test row.Shadow_Price > 0
        # Subperiod weights are 10: 150 MWh of demand in zone A
        @test row.Production + row.Imports - row.Exports >= 1500 - 1e-6

        scaled = solve(Dict("SolutionAlgorithm" => "Monolithic", "ParameterScaling" => true); optimizer=HiGHS.Optimizer, optimizer_attributes=QUIET)
        same_result(scaled, monolithic; rtol=1e-6)

        # HiGHS may return values for an infeasible subproblem, so keep the subproblems feasible with slack variables
        benders_settings = Dict("MaxIter" => 200, "ConvTol" => 1e-7, "IncludeSubproblemSlacksAutomatically" => true)
        benders = solve(Dict("SolutionAlgorithm" => "Benders", "BendersSettings" => benders_settings);
            planning_optimizer=HiGHS.Optimizer, subproblem_optimizer=HiGHS.Optimizer,
            planning_optimizer_attributes=QUIET, subproblem_optimizer_attributes=QUIET)
        same_result(benders, monolithic; rtol=1e-4)

        two_periods = Dict{String,Any}("SolutionAlgorithm" => "Monolithic", "PeriodLengths" => [1, 1], "DiscountRate" => 0.05)
        for horizon in ("PerfectForesight", "Myopic")
            result = solve(merge(two_periods, Dict("ExpansionHorizon" => horizon)); periods=2,
                optimizer=HiGHS.Optimizer, optimizer_attributes=QUIET)
            @test length(result.standard) == 2
            @test all(only(df.Carbon_Intensity) <= TARGET + 1e-6 for df in result.standard)
        end
    end
    return nothing
end

test_carbon_intensity_case()

end # module
