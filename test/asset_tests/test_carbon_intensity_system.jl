module TestCarbonIntensitySystem

using Test
using CSV
using DataFrames
using JuMP
using MacroEnergy

include("asset_test_utilities.jl")
using .AssetTestUtilities

import MacroEnergy:
    BECCSElectricity,
    BalanceData,
    Battery,
    Biomass,
    CO2,
    CO2CapConstraint,
    CO2Captured,
    CarbonIntensityConstraint,
    Electricity,
    Hydrogen,
    NaturalGas,
    OneWayTransmissionLink,
    ThermalPower,
    ThermalPowerCCS,
    TransmissionLink,
    VRE,
    carbon_intensity_components,
    configure_constraint!,
    flow,
    make,
    write_carbon_intensity

const GAS = Dict(:select => Dict(:asset_type => "ThermalPower"), :edge => "elec_edge")
const SOLAR = Dict(:select => Dict(:asset_type => "VRE"), :edge => "edge")
const DEMAND = [10.0, 20.0, 30.0]
const NO_DEMAND = zeros(3)
const ZONE_A = (target=0.05, locations=["A"], producers=[GAS, SOLAR])

intensity_constraint(; name=:power, group...) =
    configured(Dict{Symbol,Any}(name => Dict{Symbol,Any}(group)))

function configured(raw)
    ct = CarbonIntensityConstraint()
    configure_constraint!(ct, raw)
    return ct
end

# Zone A has demand; zone B has a free electricity supply, or `demand_b` and no supply.
function base_system(demand_b=nothing)
    system = make_test_system([Electricity, NaturalGas, CO2, Biomass, CO2Captured])
    elec_a = make_demand_node(Electricity, :elec_a, system.time_data[:Electricity], DEMAND)
    elec_a.location = :A
    elec_b = isnothing(demand_b) ?
        make_supply_node(Electricity, :elec_b, system.time_data[:Electricity], [0.0, 0.0, 0.0]) :
        make_demand_node(Electricity, :elec_b, system.time_data[:Electricity], demand_b)
    elec_b.location = :B
    push_locations!(
        system,
        elec_a,
        elec_b,
        make_supply_node(NaturalGas, :fuel_source, system.time_data[:NaturalGas], [2.0, 2.0, 2.0]),
        make_supply_node(Biomass, :biomass_source, system.time_data[:Biomass], [100.0, 100.0, 100.0]),
        make_free_node(CO2, :co2_sink, system.time_data[:CO2]),
        make_free_node(CO2Captured, :co2_captured_sink, system.time_data[:CO2Captured]),
    )
    return system
end

add_asset!(system, type, data) = push!(system.assets, make(type, Dict{Symbol,Any}(data), system))

# 0.2 t/MWh at a fuel cost of 4 $/MWh
add_gas!(system; id=:gas, node=:elec_a) = add_asset!(system, ThermalPower, [
    :id => id, :timedata => "Electricity", :fuel_commodity => "NaturalGas", :co2_sink => :co2_sink,
    :can_expand => false, :can_retire => false, :existing_capacity => 100.0,
    :fuel_consumption => 2.0, :emission_rate => 0.1,
    :fuel_start_vertex => :fuel_source, :elec_end_vertex => node,
])

# Zero carbon, but more expensive than gas
add_solar!(system) = add_asset!(system, VRE, [
    :id => :solar, :technology => "Solar", :location => :A, :can_expand => false, :can_retire => false,
    :existing_capacity => 100.0, :variable_om_cost => 10.0, :availability => [1.0, 1.0, 1.0],
    :end_vertex => :elec_a,
])

# Net -0.8 t/MWh: draws 1.0 and emits 0.2 per MWh, and captures 0.6 that must not be counted
add_beccs!(system) = add_asset!(system, BECCSElectricity, [
    :id => :beccs, :timedata => "Biomass", :can_expand => false, :can_retire => false,
    :existing_capacity => 100.0, :electricity_production => 0.5, :co2_content => 0.5,
    :emission_rate => 0.1, :capture_rate => 0.3, :biomass_start_vertex => :biomass_source,
    :co2_sink => :co2_sink, :elec_end_vertex => :elec_a, :co2_captured_end_vertex => :co2_captured_sink,
])

add_link!(system, type, origin, dest; id=:link, commodity="Electricity") = add_asset!(system, type, [
    :id => id, :commodity => commodity, :transmission_origin => origin, :transmission_dest => dest,
    :can_expand => false, :can_retire => false, :existing_capacity => 100.0,
])

total(edge) = sum(value(flow(edge, t)) for t in 1:3)
asset(system, id) = only(filter(a -> a.id == id, system.assets))

function solve_with(ct, add_assets!...; demand_b=nothing)
    system = base_system(demand_b)
    foreach(add! -> add!(system), add_assets!)
    isnothing(ct) || push!(system.constraints, ct)
    model = build_test_model(system)
    return system, model
end

function results(system)
    return mktempdir() do dir
        write_carbon_intensity(dir, system, 1.0, 1.0)
        path = joinpath(dir, "carbon_intensity.csv")
        isfile(path) ? CSV.read(path, DataFrame) : nothing
    end
end

function test_carbon_intensity()
    @testset "CarbonIntensityConstraint" begin
        @testset "target limits emissions relative to production" begin
            system, _ = solve_with(nothing, add_gas!, add_solar!)
            @test total(asset(system, :gas).elec_edge) ≈ 60.0
            @test isnothing(results(system))

            # 0.05 t/MWh on 60 MWh allows 3 t, i.e. 15 MWh of gas
            ct = intensity_constraint(target=0.05, producers=[GAS, SOLAR])
            system, _ = solve_with(ct, add_gas!, add_solar!; demand_b=NO_DEMAND)
            @test total(asset(system, :gas).elec_edge) ≈ 15.0
            row = only(results(system))
            @test row.Emissions ≈ 3.0
            @test row.Production ≈ 60.0
            @test row.Carbon_Intensity ≈ 0.05
            # Replacing 1 MWh of gas (0.2 t) with solar costs 6 $
            @test row.Shadow_Price ≈ 30.0

            loose = intensity_constraint(target=0.5, producers=[GAS, SOLAR])
            system, _ = solve_with(loose, add_gas!, add_solar!; demand_b=NO_DEMAND)
            @test total(asset(system, :gas).elec_edge) ≈ 60.0
            @test only(results(system)).Shadow_Price ≈ 0.0 atol = 1e-8
        end

        @testset "removals of a producing asset offset its group's emissions" begin
            beccs = Dict(:select => Dict(:asset_type => "BECCSElectricity"), :edge => "elec_edge")
            ct = intensity_constraint(target=0.0, producers=[GAS, beccs])
            system, _ = solve_with(ct, add_gas!, add_beccs!; demand_b=NO_DEMAND)
            # 0.2 * gas = 0.8 * beccs, and gas + beccs = 60
            @test total(asset(system, :gas).elec_edge) ≈ 48.0
            @test total(asset(system, :beccs).elec_edge) ≈ 12.0
            @test only(results(system)).Emissions ≈ 0.0 atol = 1e-8
        end

        @testset "captured CO2 is not an emission" begin
            system = base_system(NO_DEMAND)
            add_asset!(system, ThermalPowerCCS, [
                :id => :ccs, :timedata => "Electricity", :fuel_commodity => "NaturalGas", :co2_sink => :co2_sink,
                :existing_capacity => 100.0, :fuel_start_vertex => :fuel_source, :elec_end_vertex => :elec_a,
                :co2_captured_end_vertex => :co2_captured_sink,
            ])
            ct = intensity_constraint(
                target=0.1, producers=[Dict(:select => Dict(:asset_type => "ThermalPowerCCS"), :edge => "elec_edge")],
            )
            components = carbon_intensity_components(only(ct.config.groups), system)
            @test components.emissions == [(only(system.assets).co2_edge, 1.0)]
        end

        @testset "imports" begin
            # Imports are free, but 0.1 * imports <= 0.05 * (solar + imports), which is 0.05 * 60
            for (origin, dest) in ((:elec_b, :elec_a), (:elec_a, :elec_b))
                ct = intensity_constraint(; ZONE_A..., producers=[SOLAR], import_intensity=0.1)
                system, _ = solve_with(ct, add_solar!, s -> add_link!(s, TransmissionLink, origin, dest))
                @test total(asset(system, :solar).edge) ≈ 30.0
                row = only(results(system))
                @test row.Import_Emissions ≈ 3.0
                @test row.Production ≈ 30.0
                @test row.Imports ≈ 30.0
                @test row.Exports ≈ 0.0 atol = 1e-8
                @test row.Carbon_Intensity ≈ 0.05
            end

            # The supply segment of a node inside the group is an import too
            ct = intensity_constraint(target=0.05, producers=[SOLAR], import_intensity_overrides=Dict(:elec_b => 0.1))
            system, _ = solve_with(ct, add_solar!, s -> add_link!(s, TransmissionLink, :elec_a, :elec_b))
            row = only(results(system))
            @test row.Imports ≈ 30.0
            @test row.Import_Emissions ≈ 3.0
            @test row.Production ≈ 30.0
        end

        @testset "exports" begin
            # Zone A serves 60 MWh of its own demand and exports 60 MWh
            for (type, origin, dest) in (
                (TransmissionLink, :elec_a, :elec_b), (TransmissionLink, :elec_b, :elec_a), (OneWayTransmissionLink, :elec_a, :elec_b),
            )
                add_line!(s) = add_link!(s, type, origin, dest)
                intensity = type == TransmissionLink ? (import_intensity=0.1,) : (;)
                # Default: 0.2 * gas <= 0.05 * (120 - 60)
                system, _ = solve_with(intensity_constraint(; ZONE_A..., intensity...),
                    add_gas!, add_solar!, add_line!; demand_b=fill(20.0, 3))
                @test total(asset(system, :gas).elec_edge) ≈ 15.0
                row = only(results(system))
                @test row.Exports ≈ 60.0
                @test row.Carbon_Intensity ≈ 0.05
                # Exports leaving at the target drop out: 0.2 * gas <= 0.05 * 120
                system, _ = solve_with(intensity_constraint(; ZONE_A..., intensity..., export_intensity=0.05),
                    add_gas!, add_solar!, add_line!; demand_b=fill(20.0, 3))
                @test total(asset(system, :gas).elec_edge) ≈ 30.0
                row = only(results(system))
                @test row.Export_Emissions ≈ 3.0
                @test row.Carbon_Intensity ≈ 0.05
            end

            # A clean link to a zone without supply or demand must not create credit by circulating flow
            system, _ = solve_with(intensity_constraint(; ZONE_A..., import_intensity=0.0),
                add_gas!, add_solar!, s -> add_link!(s, TransmissionLink, :elec_b, :elec_a); demand_b=NO_DEMAND)
            @test total(asset(system, :gas).elec_edge) ≈ 15.0
        end

        @testset "gas plant outside the group" begin
            # Unregulated zone B has its own demand (30 MWh) and an identical gas plant.
            zones = (add_gas!, add_solar!, s -> add_gas!(s; id=:gas_b, node=:elec_b), s -> add_link!(s, TransmissionLink, :elec_a, :elec_b))
            gas(system) = total(asset(system, :gas).elec_edge) + total(asset(system, :gas_b).elec_edge)

            # Imports at the plant's real intensity: zone A supplies 60 MWh with at most 3 t, wherever it is made
            ct = intensity_constraint(; ZONE_A..., import_intensity=0.2)
            system, _ = solve_with(ct, zones...; demand_b=fill(10.0, 3))
            row = only(results(system))
            @test row.Emissions + row.Import_Emissions ≈ 3.0
            @test row.Production + row.Imports - row.Exports ≈ 60.0
            @test gas(system) ≈ 30.0 + 15.0

            # Imports assumed clean: the constraint is met on paper and nothing changes
            ct = intensity_constraint(; ZONE_A..., import_intensity=0.0)
            system, _ = solve_with(ct, zones...; demand_b=fill(10.0, 3))
            @test gas(system) ≈ 90.0
            @test only(results(system)).Carbon_Intensity <= 0.05 + 1e-8
        end

        @testset "equivalent emissions cap" begin
            ct = intensity_constraint(target=0.05, producers=[GAS, SOLAR])
            system, model = solve_with(ct, add_gas!, add_solar!; demand_b=NO_DEMAND)
            row = only(results(system))

            capped = base_system(NO_DEMAND)
            sink = only(filter(n -> n.id == :co2_sink, capped.locations))
            sink.constraints = [CO2CapConstraint()]
            sink.balance_data = Dict(:emissions => BalanceData())
            sink.rhs_policy = Dict(CO2CapConstraint => row.Emissions)
            add_gas!(capped)
            add_solar!(capped)
            capped_model = build_test_model(capped)

            @test objective_value(capped_model) ≈ objective_value(model)
            @test total(asset(capped, :gas).elec_edge) ≈ total(asset(system, :gas).elec_edge)
            # Under the standard, each MWh supplied also earns the target times the CO2 price
            price(s) = abs(dual(only(s.locations[1].constraints).constraint_ref[:demand][3]))
            @test price(capped) - price(system) ≈ 0.05 * row.Shadow_Price
        end
        @testset "finding components" begin
            system = base_system()
            add_gas!(system)
            add_solar!(system)
            components(s; kw...) = carbon_intensity_components(only(intensity_constraint(; target=0.1, kw...).config.groups), s)

            # An asset matched twice counts once
            twice = components(system; producers=[GAS, GAS, SOLAR], import_intensity=0.1)
            @test length(twice.production) == 2
            @test length(twice.emissions) == 1

            in_a = components(system; producers=[GAS, SOLAR], locations=["A"])
            @test length(in_a.production) == 2
            @test isempty(in_a.links) && isempty(in_a.supply_nodes)
            @test_throws "matched no producing assets" components(system; producers=[GAS], locations=["B"])
            @test_throws "location(s) C" components(system; producers=[GAS], locations=["A", "C"])
            @test_throws "is not an output" components(system; producers=[merge(GAS, Dict(:edge => "fuel_edge"))])
            @test_throws "has no edge field" components(system; producers=[merge(GAS, Dict(:edge => "edge"))])
            @test_throws "supply of node `elec_b`" components(system; producers=[GAS])

            # Links are found by commodity and by the location of their nodes
            for (id, node_location) in ((:h2_a, :A), (:h2_b, :B))
                system.time_data[:Hydrogen] = make_test_timedata(Hydrogen, 3)
                node = make_free_node(Hydrogen, id, system.time_data[:Hydrogen])
                node.location = node_location
                push_locations!(system, node)
            end
            add_link!(system, TransmissionLink, :h2_b, :h2_a; id=:pipeline, commodity="Hydrogen")
            add_link!(system, OneWayTransmissionLink, :elec_a, :elec_b; id=:outward)
            only_out = components(system; producers=[GAS], locations=["A"])
            @test only(only_out.links)[1] === asset(system, :outward).transmission_edge
            @test only(only_out.links)[2] == false

            add_link!(system, OneWayTransmissionLink, :elec_b, :elec_a; id=:inward)
            @test_throws "link `inward`" components(system; producers=[GAS], locations=["A"])
            both = components(system; producers=[GAS], locations=["A"], import_intensity=0.3, import_intensity_overrides=Dict(:inward => 0.4))
            @test Dict(edge => (inward, intensity) for (edge, inward, intensity) in both.links) == Dict(
                asset(system, :inward).transmission_edge => (true, 0.4), asset(system, :outward).transmission_edge => (false, 0.0))
            @test isempty(components(system; producers=[GAS], locations=["A", "B"], import_intensity=0.3).links)
            @test_throws "match no link" components(system; producers=[GAS], locations=["A"], import_intensity=0.3,
                import_intensity_overrides=Dict(:pipeline => 0.4))

            system.locations[2].location = missing
            @test_throws "node `elec_b` has no `location`" components(system; producers=[GAS], locations=["A"], import_intensity=0.3)

            add_asset!(system, Battery, [:id => :battery, :location => :A, :storage_end_vertex => :elec_a,
                :charge_start_vertex => :elec_a, :discharge_end_vertex => :elec_a])
            battery = Dict(:select => Dict(:asset_type => "Battery"), :edge => "discharge_edge")
            @test_throws "is a storage asset" components(system; producers=[battery])

            beccs = Dict(:select => Dict(:asset_type => "BECCSElectricity"), :edge => "co2_emission_edge")
            add_beccs!(system)
            @test_throws "mixes commodities" components(system; producers=[GAS, beccs])
        end

        @testset "input validation" begin
            @test_throws ArgumentError intensity_constraint(producers=[GAS])
            @test_throws ArgumentError intensity_constraint(target=0.1, producers=[])
            @test_throws ArgumentError intensity_constraint(target="low", producers=[GAS])
            @test_throws ArgumentError intensity_constraint(target=0.1, producers=[GAS], locations="A")
            @test_throws "unknown key(s): price_unmet" intensity_constraint(target=0.1, producers=[GAS], price_unmet=5)
            @test_throws "must not be negative" intensity_constraint(target=0.1, producers=[GAS], import_intensity=-0.1)
            @test_throws "must not be negative" intensity_constraint(target=0.1, producers=[GAS], export_intensity=-0.1)
            @test_throws "lowest import" intensity_constraint(target=0.1, producers=[GAS], import_intensity=0.1, export_intensity=0.2)
            @test_throws "lowest import" intensity_constraint(target=0.1, producers=[GAS], import_intensity=0.3,
                import_intensity_overrides=Dict(:link => 0.1), export_intensity=0.2)
        end
        @testset "release" begin
            ct = intensity_constraint(target=0.05, producers=[GAS, SOLAR])
            system, _ = solve_with(ct, add_gas!, add_solar!; demand_b=NO_DEMAND)
            MacroEnergy.release_model_references!(system)
            @test ismissing(ct.constraint_ref) && isempty(ct.budget_vars) && isempty(ct.budget_constraints)
        end
    end
    return nothing
end

test_carbon_intensity()

end # module
