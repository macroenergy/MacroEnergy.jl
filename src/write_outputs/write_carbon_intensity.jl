"""
Carbon intensity outputs: achieved intensity and shadow price of each `CarbonIntensityConstraint` group.
"""

const CARBON_INTENSITY_TOTALS = (:Emissions, :Import_Emissions, :Export_Emissions, :Production, :Imports, :Exports)

"""
    write_carbon_intensity(results_dir, system, scaling, var_cost_discount)
    write_carbon_intensity(results_dir, system, bm::BendersModel, scaling, var_cost_discount)

Write `carbon_intensity.csv` with one row per product group of the system's
[`CarbonIntensityConstraint`](@ref). No file is written without such a constraint.

# Output Format
- `Group`, `Target`
- `Emissions`: net emissions of the producing assets
- `Import_Emissions`, `Export_Emissions`: emissions attributed to imports, and deducted for exports
- `Production`, `Imports`, `Exports`
- `Carbon_Intensity`: net emissions over net supply
- `Shadow_Price`: cost of tightening the group's emissions budget by one tonne

Quantities are weighted totals over the period, in input units. A warning is given if a group does not meet its target.
"""
write_carbon_intensity(results_dir::AbstractString, system::System, scaling::Float64, var_cost_discount::Float64) =
    write_carbon_intensity(results_dir, system, carbon_intensity_totals(system), scaling, var_cost_discount)

function write_carbon_intensity(
    results_dir::AbstractString,
    system::System,
    bm::BendersModel,
    scaling::Float64,
    var_cost_discount::Float64,
)
    # The operational variables are only in the subproblems, which can be on other workers
    any(ct -> ct isa CarbonIntensityConstraint, system.constraints) || return nothing
    totals = collect_carbon_intensity_totals(bm.subproblems, period_index(system))
    return write_carbon_intensity(results_dir, system, totals, scaling, var_cost_discount)
end

function write_carbon_intensity(
    results_dir::AbstractString,
    system::System,
    totals::Dict{Symbol,Vector{Float64}},
    scaling::Float64,
    var_cost_discount::Float64,
)
    rows = NamedTuple[]
    for ct in system.constraints
        ct isa CarbonIntensityConstraint || continue
        for group in ct.config.groups
            total = NamedTuple{CARBON_INTENSITY_TOTALS}(scaling .* totals[group.name])
            net_emissions = total.Emissions + total.Import_Emissions - total.Export_Emissions
            net_supply = total.Production + total.Imports - total.Exports
            # E.g. if Benders stopped early or used the slack variables of its subproblems
            if net_emissions - group.target * net_supply > (1e-3 * abs(group.target) + 1e-6) * net_supply
                @warn "The results do not meet the carbon intensity standard of group `$(group.name)`: $(net_emissions / net_supply) instead of $(group.target)"
            end
            push!(rows, (;
                Group = group.name,
                Target = group.target,
                total...,
                Carbon_Intensity = net_emissions / net_supply,
                Shadow_Price = -scaling * dual_or_nan(ct.budget_constraints[group.name]) / var_cost_discount,
            ))
        end
    end
    isempty(rows) && return nothing
    @info "Writing carbon intensity results to $results_dir"
    write_dataframe(output_file(results_dir, "carbon_intensity", system, :Duals), DataFrame(rows))
    return nothing
end

"""
    carbon_intensity_totals(system::System)

Weighted totals over the time steps of a solved `system`, in model units, for each group of its
`CarbonIntensityConstraint`. The entries of each vector are named by `CARBON_INTENSITY_TOTALS`.
"""
function carbon_intensity_totals(system::System)
    totals = Dict{Symbol,Vector{Float64}}()
    for ct in system.constraints
        ct isa CarbonIntensityConstraint || continue
        for group in ct.config.groups
            components = carbon_intensity_components(group, system)
            emissions = sum(sign * weighted_total(e, t -> value(flow(e, t))) for (e, sign) in components.emissions; init=0.0)
            production = sum(weighted_total(e, t -> value(flow(e, t))) for e in components.production)
            imports = import_emissions = exports = 0.0
            for (e, inward, intensity) in components.links
                direction = inward ? 1.0 : -1.0
                inflow = weighted_total(e, t -> max(direction * value(flow(e, t)), 0.0))
                imports += inflow
                import_emissions += intensity * inflow
                exports += weighted_total(e, t -> max(-direction * value(flow(e, t)), 0.0))
            end
            for (n, intensity) in components.supply_nodes, s in supply_segments(n)
                inflow = weighted_total(n, t -> value(supply_flow(n, s, t)))
                imports += inflow
                import_emissions += intensity * inflow
            end
            totals[group.name] =
                [emissions, import_emissions, group.export_intensity * exports, production, imports, exports]
        end
    end
    return totals
end

weighted_total(y::Union{AbstractEdge,Node}, value_at::Function) =
    sum(subperiod_weight(y, current_subperiod(y, t)) * value_at(t) for t in time_interval(y))

"""
    collect_carbon_intensity_totals(subproblems, period::Int)

Add up [`carbon_intensity_totals`](@ref) over the Benders subproblems of one period, on all workers.
"""
function collect_carbon_intensity_totals(subproblems::Union{Vector{Dict{Any,Any}},DistributedArrays.DArray}, period::Int)
    p_id = workers()
    worker_totals = Vector{Dict{Symbol,Vector{Float64}}}(undef, length(p_id))
    @sync for i in eachindex(p_id)
        @async worker_totals[i] = @fetchfrom p_id[i] local_carbon_intensity_totals(DistributedArrays.localpart(subproblems), period)
    end
    return mergewith(+, worker_totals...)
end

function local_carbon_intensity_totals(subproblems_local::Vector{Dict{Any,Any}}, period::Int)
    totals = Dict{Symbol,Vector{Float64}}()
    for subproblem in subproblems_local
        system = subproblem[:system_local]
        period_index(system) == period && mergewith!(+, totals, carbon_intensity_totals(system))
    end
    return totals
end
