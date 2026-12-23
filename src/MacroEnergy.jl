module MacroEnergy

using CSV, JSON3, GZip, Parquet2
using Dates
using SHA
using DuckDB
using DataFrames
using JSONTables
using OrderedCollections
using JuMP
using HiGHS
using InteractiveUtils
using Printf: @printf
using MacroEnergyScaling
using MacroEnergySolvers
using MacroEnergyTimeReduction
using Pkg
using DistributedArrays
using Distributed
using SlurmClusterManager
using GitHub
using Markdown
using Logging
using LoggingExtras

import MacroEnergyScaling: scale_constraints!
import JuMP: set_optimizer, set_optimizer_attributes, optimize!

import Base: /, push!, merge!

# Type parameter for Macro data structures

## Commodity types
abstract type Commodity end
abstract type Electricity <: Commodity end ## MWh
abstract type Hydrogen <: Commodity end ## MWh
abstract type NaturalGas <: Commodity end ## MWh
abstract type CO2 <: Commodity end ## tonnes
abstract type CO2Captured <: CO2 end ## tonnes
abstract type Coal <: Commodity end ## MWh
abstract type Biomass <: Commodity end ## tonnes
abstract type Uranium <: Commodity end ## MWh
abstract type LiquidFuels <: Commodity end ## MWh
abstract type Cement <: Commodity end ## tonnes
abstract type Aluminum <: Commodity end ## tonnes
abstract type AluminumScrap <: Commodity end ## tonnes
abstract type Alumina <: Commodity end ## tonnes
abstract type Graphite <: Commodity end ## tonnes
abstract type Bauxite <: Commodity end ## tonnes
abstract type IronOre <: Commodity end ## tonnes
abstract type SteelScrap <: Commodity end ## tonnes
abstract type CrudeSteel <: Commodity end ## tonnes
abstract type Ammonia <: Commodity end ## MWh
abstract type Methanol <: Commodity end ## MWh
abstract type Nitrogen <: Commodity end ## tonnes
abstract type Heat <: Commodity end ## MWh
abstract type Steam <: Commodity end ## MWh

## Time data types
abstract type AbstractTimeData{T<:Commodity} end

##
abstract type AbstractSystem end

## Structure types
abstract type MacroObject end
abstract type AbstractVertex <: MacroObject end
abstract type AbstractStorage{T<:Commodity} <: AbstractVertex end

## Network types
abstract type AbstractEdge{T<:Commodity} <: MacroObject end

## Assets types
abstract type AbstractAsset <: MacroObject end

## Constraints types
abstract type AbstractTypeConstraint end
abstract type OperationConstraint <: AbstractTypeConstraint end
abstract type PolicyConstraint <: OperationConstraint end
abstract type PlanningConstraint <: AbstractTypeConstraint end

## Solution algorithms

abstract type AbstractSolutionAlgorithm end
struct Benders <: AbstractSolutionAlgorithm end
struct Monolithic <: AbstractSolutionAlgorithm end
solution_algorithm(::AbstractSolutionAlgorithm) = Monolithic() # default to monolithic
solution_algorithm(::Benders) = Benders()
solution_algorithm(::Monolithic) = Monolithic()

## Expansion horizons

abstract type AbstractExpansionHorizon end
struct PerfectForesight <: AbstractExpansionHorizon end
struct Myopic <: AbstractExpansionHorizon end
expansion_horizon(::AbstractExpansionHorizon) = PerfectForesight() # default to perfect foresight
expansion_horizon(::PerfectForesight) = PerfectForesight()
expansion_horizon(::Myopic) = Myopic()

# global constants
const ME_DEPOT_PATH = joinpath(homedir(), ".macroenergy")
const H2_MWh = 33.33 # MWh per tonne of H2
const NG_MWh = 0.29307107 # MWh per MMBTU of NG 
const AssetId = Symbol
# JuMPConstraint / JuMPVariable moved to model/jump_containers.jl

# Load subcommodities from file when MacroEnergy is loaded

# Default optimizer environment
const OPT_ENV_REGISTRY = Dict{Symbol,Any}(
    :HiGHS => nothing
)

function opt_env(optimizer::Symbol)
    return get(OPT_ENV_REGISTRY, optimizer, nothing)
end

function opt_env(optimizer::Type{T}) where {T}
    try
        module_name = Symbol(parentmodule(optimizer))
        return get(OPT_ENV_REGISTRY, module_name, nothing)
    catch e
        return nothing
    end
end

function set_opt_env!(optimizer::Symbol, env::Any)
    OPT_ENV_REGISTRY[optimizer] = env
end

function has_opt_env(optimizer::Symbol)
    return haskey(OPT_ENV_REGISTRY, optimizer) && !isnothing(opt_env(optimizer))
end

function include_all_in_folder(folder::AbstractString, root_path::AbstractString=@__DIR__)
    base_path = joinpath(root_path, folder)
    for (root, dirs, files) in Base.Filesystem.walkdir(base_path)
        for file in files
            if endswith(file, ".jl")
                include(joinpath(root, file))
            end
        end
    end
    return nothing
end

include_all_in_folder("model/types/")

include("utilities/file_io/json.jl")
include("utilities/file_io/csv.jl")
include("utilities/file_io/duckdb.jl")
include("utilities/file_io/read_file.jl")
include("utilities/asset_diagrams.jl")
include("utilities/benchmarking.jl")
include("utilities/comparisons.jl")
include("utilities/default_data.jl")
include("utilities/download_examples.jl")
include("utilities/economics.jl")
include("utilities/logging.jl")
include("utilities/model_templates/template_case.jl")
include("utilities/model_templates/template_asset.jl")
include("utilities/model_templates/template_location.jl")
include("utilities/model_templates/template_node.jl")
include("utilities/model_templates/template_subcommodity.jl")
include("utilities/run_tools.jl")
include("utilities/user_additions.jl")
include("utilities/utilities.jl")
include("preprocess_inputs/preprocess_inputs.jl")
include_all_in_folder("utilities/model_converters")

include("model/units.jl")
include("model/jump_containers.jl")
include("model/time_management.jl")
include("model/networks/vertex.jl")
include("model/networks/node.jl")
include("model/networks/storage.jl")
include("model/networks/transformation.jl")
include("model/networks/location.jl")
include("model/networks/edge.jl")
include("model/networks/asset.jl")
include("model/system.jl")
include("model/case.jl")
include("model/networks/macroobject.jl")
include("model/optimizer.jl")
include("model/generate_model.jl")
include("model/retrofit.jl")
include("model/scaling.jl")
include("model/myopic.jl")
include_all_in_folder("model/constraints")
include_all_in_folder("model/benders")
include("model/release_model.jl")
include("model/solver.jl")

include("utilities/postprocessing.jl")

include("model/assets/battery.jl")
include("model/assets/electrolyzer.jl")
include("model/assets/fuelcell.jl")
include("model/assets/gasstorage.jl")
include("model/assets/thermalhydrogen.jl")
include("model/assets/thermalpower.jl")
include("model/assets/transmissionlink.jl")
include("model/assets/onewaytransmissionlink.jl")
include("model/assets/vre.jl")
include("model/assets/thermalammonia.jl")
include("model/assets/thermalammoniaccs.jl")
include("model/assets/thermalmethanol.jl")
include("model/assets/thermalmethanolccs.jl")
include("model/assets/thermalhydrogenccs.jl")
include("model/assets/thermalpowerccs.jl")
include("model/assets/natgasdac.jl")
include("model/assets/electricdac.jl")
include("model/assets/beccselectricity.jl")
include("model/assets/beccshydrogen.jl")
include("model/assets/beccsgasoline.jl")
include("model/assets/beccsliquidfuels.jl")
include("model/assets/beccsnaturalgas.jl")
include("model/assets/hydrores.jl")
include("model/assets/mustrun.jl")
include("model/assets/upstreamemissions.jl")
include("model/assets/downstreamemissions.jl")
include("model/assets/constrainedfossilliquidfuels.jl")
include("model/assets/syntheticnaturalgas.jl")
include("model/assets/syntheticliquidfuels.jl")
include("model/assets/syntheticammonia.jl")
include("model/assets/syntheticmethanol.jl")
include("model/assets/co2injection.jl")
include("model/assets/cementplant.jl")
include("model/assets/aluminumrefining.jl")
include("model/assets/aluminumsmelting.jl")
include("model/assets/aluminaplant.jl")
include("model/assets/integratedblastfurnacebasicoxygenfurnace.jl")
include("model/assets/integratedblastfurnacebasicoxygenfurnaceccs.jl")
include("model/assets/integrateddirectreductionelectricarcfurnace.jl")
include("model/assets/integrateddirectreductionelectricarcfurnaceccs.jl")
include("model/assets/standaloneelectricarcfurnace.jl")
include("model/assets/thermalheating.jl")
include("model/assets/electricheating.jl")
include("model/assets/thermalsteam.jl")
include("model/assets/electricsteam.jl")

include("config/settings_schema.jl")
include("config/configure_settings.jl")
include("config/load_settings.jl")
include("config/deprecated_settings.jl")
include("config/migrate_settings.jl")
include_all_in_folder("load_inputs")

include_all_in_folder("write_outputs/")

export AbstractAsset,
    AbstractConstraintConfig,
    AbstractGroupedConstraintConfig,
    AbstractTypeConstraint,
    AgeBasedRetirementConstraint,
    AggregatedDemandConstraint,
    Alumina,
    Aluminum,
    AluminumScrap,
    AluminumRefining,
    AluminumSmelting,
    AluminaPlant,
    assert_solved,
    Bauxite,
    BalanceConstraint,
    Battery,
    Biomass,
    Coal,
    Cement,
    CrudeSteel,
    BECCSElectricity,
    BECCSHydrogen,
    BECCSGasoline,
    BECCSLiquidFuels,
    BECCSNaturalGas,
    BlastFurnaceBasicOxygenFurnace,
    BlastFurnaceBasicOxygenFurnaceCCS,
    CO2,
    CO2CapConstraint,
    CO2Captured,
    CO2Injection,
    CO2StorageConstraint,
    CapacityConstraint,
    Commodity,
    update_node_supply_inputs,
    create_optimizer,
    DirectReductionElectricArcFurnace,
    DirectReductionElectricArcFurnaceCCS,
    Edge,
    UnidirectionalEdge,
    BidirectionalEdge,
    EdgeWithUC,
    EdgeWithoutUC,
    Electricity,
    Electrolyzer,
    ElectricDAC,
    ElectricArcFurnace,
    ElectricHeating,
    ElectricSteam,
    UpstreamEmissions,
    ConstrainedFossilLiquidFuels,
    FuelCell,
    DownstreamEmissions,
    ThermalHeating,
    ThermalSteam,
    GasStorage,
    get_asset_by_id,
    get_assets_sametype,
    get_optimal_capacity, 
    get_optimal_curtailment,
    get_optimal_discounted_costs,
    get_optimal_flow,
    get_optimal_losses,
    get_optimal_new_capacity,
    get_optimal_non_served_demand,
    get_optimal_retired_capacity,
    get_optimal_storage_level,
    Graphite,
    GroupConfig,
    GroupSelector,
    Heat,
    HydroRes,
    Hydrogen,
    InfeasibleModel,
    InvestmentCreditBudgetConstraint,
    InvestmentCreditBudgetConstraintConfig,
    IronOre,
    LongDurationStorage,
    LongDurationStorageImplicitMinMaxConstraint,
    LongDurationStorageChangeConstraint,
    LiquidFuels,
    load_case,
    load_subcommodities_from_file,
    location_ids,
    MaxCapacityConstraint,
    MaxCapacityConstraintConfig,
    MaxNewCapacityConstraint,
    MaxNewCapacityConstraintConfig,
    MaxNonServedDemandConstraint,
    MaxNonServedDemandPerSegmentConstraint,
    MaxStorageLevelConstraint,
    MaxInitStorageLevelConstraint,
    MinCapacityConstraint,
    MinCapacityConstraintConfig,
    MinDownTimeConstraint,
    MinFlowConstraint,
    MinStorageOutflowConstraint,
    MinStorageLevelConstraint,
    MinInitStorageLevelConstraint,
    MinUpTimeConstraint,
    MustRun,
    MustRunConstraint,
    NaturalGas,
    NaturalGasDAC,
    Node,
    OperationConstraint,
    PlanningConstraint,
    PolicyConstraint,
    postprocess!,
    preprocess_inputs,
    RampingLimitConstraint,
    run_case,
    time_domain_reduction,
    solve_case,
    SolveFailed,
    Steam,
    SteelScrap,
    Storage,
    StorageCapacityConstraint,
    StorageChargeDischargeRatioConstraint,
    StorageMaxDurationConstraint,
    StorageMinDurationConstraint,
    StorageSymmetricCapacityConstraint,
    StorageDischargeLimitConstraint,
    StorageChargeLimitConstraint,
    SyntheticNaturalGas,
    SyntheticLiquidFuels,
    ThermalHydrogen,
    ThermalPower,
    ThermalHydrogenCCS,
    ThermalPowerCCS,
    TransmissionLink,
    OneWayTransmissionLink,
    Transformation,
    UnboundedModel,
    Uranium,
    VRE,
    write_capacity,
    write_capacity_summary,
    write_capex,
    get_capex,
    write_costs,
    write_dataframe,
    write_detailed_costs,
    write_detailed_costs_benders,
    write_duals,
    write_flow,
    write_non_served_demand,
    write_outputs,
    write_storage_level,
    write_curtailment,
    write_losses,
    write_full_timeseries,
    write_time_weights,
    template_system,
    template_node,
    template_location,
    template_asset,
    template_subcommodity,
    asset_ids,
    asset_ids_from_dir,
    list_examples,
    download_example,
    download_examples,
    example_readme,
    example_contents,
    authenticate_github,
    mermaid_diagram,
    save_mermaid_diagram,
    write_to_json
    
end # module MacroEnergy
