# This file must load after constraints_utils.jl, which defines `AbstractConstraintConfig` and
# `GroupSelector`; the folder is included alphabetically.

"""
    CarbonIntensityProducer(selector, edge)

Assets that make the regulated product. `edge` is the field name of the product output edge on every
asset matched by `selector`.
"""
struct CarbonIntensityProducer
    selector::GroupSelector
    edge::Symbol
end

"""
    CarbonIntensityGroup(name, target, locations, producers, import_intensity, import_overrides, export_intensity)

One product group of a [`CarbonIntensityConstraint`](@ref).

- `locations`: locations whose nodes belong to the group; empty means the whole system.
- `import_intensity`: emissions attributed to each unit imported, or `nothing` if not given.
- `import_overrides`: import intensities of individual links (by asset ID) or supply nodes (by node ID).
- `export_intensity`: emissions deducted for each unit exported.
"""
struct CarbonIntensityGroup
    name::Symbol
    target::Float64
    locations::Vector{Symbol}
    producers::Vector{CarbonIntensityProducer}
    import_intensity::Union{Nothing,Float64}
    import_overrides::Dict{Symbol,Float64}
    export_intensity::Float64
end

"""
    CarbonIntensityConstraintConfig(groups)

Typed payload of a system-wide [`CarbonIntensityConstraint`](@ref).
"""
struct CarbonIntensityConstraintConfig <: AbstractConstraintConfig
    groups::Vector{CarbonIntensityGroup}
end

@doc raw"""
    CarbonIntensityConstraint

System-wide policy constraint: in each period, the emissions of each product group must not exceed a
target intensity times the group's supply of that product.

```math
\begin{aligned}
    \sum_{w} \left(E_{g,w} - \text{target}_g \, S_{g,w}\right) \leq 0
\end{aligned}
```

For Benders decomposition this is split with one budget variable per group and subperiod:

```math
\begin{aligned}
    E_{g,w} - \text{target}_g \, S_{g,w} &\leq B_{g,w} && \text{(operation, each subperiod)} \\
    \sum_w B_{g,w} &= 0 && \text{(planning, each period)}
\end{aligned}
```

- ``S``: production (weighted flow on the producers' output edges, i.e. gross output) plus imports
  minus exports.
- ``E``: weighted net CO2 of the producing assets, plus the import intensity times imports, minus
  `export_intensity` times exports. CO2 sent to a node counts as positive and CO2 drawn from a node
  (e.g. by BECCS) as negative. `CO2Captured` edges are not emissions.

It is configured in the `constraints` block of `system_data.json`, with one entry per product group:

```json
"CarbonIntensityConstraint": {
    "power": {
        "target": 0.2,
        "producers": [
            {"select": {"asset_type": "ThermalPower"}, "edge": "elec_edge"},
            {"select": {"asset_type": "VRE"}, "edge": "edge"}
        ],
        "locations": ["MA", "CT"],
        "import_intensity": 0.4,
        "import_intensity_overrides": {"MA_to_ME": 0.6},
        "export_intensity": 0.0
    }
}
```

Only `target` and `producers` are required. See the user guide for how imports and exports are found and
for the effect of `export_intensity`.
"""
Base.@kwdef mutable struct CarbonIntensityConstraint <: PolicyConstraint
    value::Union{Missing,Vector{Float64}} = missing
    constraint_dual::Union{Missing,Vector{Float64}} = missing
    # Subperiod constraints, keyed by group name and then subperiod
    constraint_ref::Union{Missing,Dict{Symbol,Any}} = missing
    config::Union{Missing,CarbonIntensityConstraintConfig} = missing
    # Planning-level budgets (linking variables) and their period constraint, keyed by group name
    budget_vars::Dict{Symbol,Any} = Dict{Symbol,Any}()
    budget_constraints::Dict{Symbol,Any} = Dict{Symbol,Any}()
end

requires_constraint_config(::CarbonIntensityConstraint) = true
required_constraint_config_type(::CarbonIntensityConstraint) = CarbonIntensityConstraintConfig
constraint_config_is_missing(ct::CarbonIntensityConstraint) = ismissing(ct.config)

######### Input parsing #########

function configure_constraint!(ct::CarbonIntensityConstraint, raw::AbstractDict)
    ct.config = CarbonIntensityConstraintConfig(
        [parse_carbon_intensity_group(Symbol(name), group) for (name, group) in raw],
    )
    return nothing
end

function check_intensity_keys(raw, context::String, required, optional=())
    raw isa AbstractDict || throw(ArgumentError("$context must be an object."))
    found = Set(Symbol(key) for key in keys(raw))
    missing_keys = setdiff(required, found)
    isempty(missing_keys) || throw(ArgumentError("$context requires key(s): $(join(missing_keys, ", "))."))
    unknown = setdiff(found, required, optional)
    isempty(unknown) || throw(ArgumentError("$context has unknown key(s): $(join(unknown, ", "))."))
    return nothing
end

function parse_intensity_number(raw, context::String; nonnegative::Bool=false)
    raw isa Real && !(raw isa Bool) && isfinite(raw) ||
        throw(ArgumentError("$context must be a finite number."))
    nonnegative && raw < 0 && throw(ArgumentError("$context must not be negative."))
    return Float64(raw)
end

function parse_carbon_intensity_group(name::Symbol, raw)
    cname = "CarbonIntensityConstraint"
    context = "$cname group `$name`"
    check_intensity_keys(
        raw, context, (:target, :producers),
        (:locations, :import_intensity, :import_intensity_overrides, :export_intensity),
    )

    target = parse_intensity_number(raw[:target], "$context `target`")

    locations = get(raw, :locations, Symbol[])
    locations isa AbstractVector && all(x -> x isa Union{Symbol,AbstractString}, locations) ||
        throw(ArgumentError("$context `locations` must be an array of strings."))

    raw[:producers] isa AbstractVector && !isempty(raw[:producers]) ||
        throw(ArgumentError("$context `producers` must be a non-empty array."))
    producers = map(raw[:producers]) do entry
        check_intensity_keys(entry, "$context producer", (:select, :edge))
        entry[:edge] isa Union{Symbol,AbstractString} ||
            throw(ArgumentError("$context producer `edge` must be a string."))
        CarbonIntensityProducer(parse_group_selector(entry[:select], cname, name), Symbol(entry[:edge]))
    end

    import_intensity = haskey(raw, :import_intensity) ?
        parse_intensity_number(raw[:import_intensity], "$context `import_intensity`"; nonnegative=true) : nothing
    raw_overrides = get(raw, :import_intensity_overrides, Dict{Symbol,Any}())
    raw_overrides isa AbstractDict ||
        throw(ArgumentError("$context `import_intensity_overrides` must be an object."))
    import_overrides = Dict{Symbol,Float64}(
        Symbol(key) => parse_intensity_number(value, "$context import intensity of `$key`"; nonnegative=true)
        for (key, value) in raw_overrides
    )

    export_intensity =
        parse_intensity_number(get(raw, :export_intensity, 0.0), "$context `export_intensity`"; nonnegative=true)
    import_intensities = collect(values(import_overrides))
    isnothing(import_intensity) || push!(import_intensities, import_intensity)
    # Otherwise importing and re-exporting (even at once on a two-way link) would earn credit
    all(>=(export_intensity), import_intensities) || throw(ArgumentError(
        "$context `export_intensity` must not exceed the lowest import intensity.",
    ))

    return CarbonIntensityGroup(
        name, target, Symbol.(locations), producers, import_intensity, import_overrides, export_intensity,
    )
end

######### Finding the components of a group #########

"""
    carbon_intensity_components(group::CarbonIntensityGroup, system::System)

Find the components that enter `group`'s constraint. A component is inside the group when the node it
connects to is in one of the group's `locations`. Returns a named tuple with

- `production`: product output edges that end inside the group;
- `emissions`: `(edge, sign)` pairs for the CO2 edges of the producing assets;
- `links`: `(edge, inward, import_intensity)` tuples for every edge of the product's commodity that joins
  a node inside the group to a node outside it. `inward` is `true` when the edge points into the group;
- `supply_nodes`: `(node, import_intensity)` pairs for nodes inside the group with supply segments of the
  product's commodity, which count as imports.
"""
function carbon_intensity_components(group::CarbonIntensityGroup, system::System)
    context = "CarbonIntensityConstraint group `$(group.name)`"

    production, emissions = carbon_intensity_production(group, system, context)
    families = unique(commodity_family(commodity_type(edge)) for edge in production)
    length(families) == 1 || error("$context mixes commodities: $(join(families, ", ")). Use one group per commodity.")
    is_product(x) = commodity_family(commodity_type(x)) === only(families)

    known_locations = Set(skipmissing(location(n) for n in get_nodes(system) if is_product(n)))
    unknown_locations = setdiff(group.locations, known_locations)
    isempty(unknown_locations) ||
        error("$context: no $(only(families)) node is in location(s) $(join(unknown_locations, ", "))")

    used_overrides = Set{Symbol}()
    function import_intensity(id::Symbol, description::String)
        if haskey(group.import_overrides, id)
            push!(used_overrides, id)
            return group.import_overrides[id]
        end
        isnothing(group.import_intensity) && error(
            "$context: $description can import into the group. Set `import_intensity`, or give `$id` an " *
            "entry in `import_intensity_overrides`.",
        )
        return group.import_intensity
    end

    links = Tuple{AbstractEdge,Bool,Float64}[]
    for asset in system.assets, field in fieldnames(typeof(asset))
        edge = getfield(asset, field)
        edge isa AbstractEdge && is_product(edge) || continue
        isa(start_vertex(edge), Node) && isa(end_vertex(edge), Node) || continue
        starts_inside = is_inside(start_vertex(edge), group, context)
        ends_inside = is_inside(end_vertex(edge), group, context)
        starts_inside == ends_inside && continue
        can_import = ends_inside || isa(edge, BidirectionalEdge)
        push!(links, (edge, ends_inside, can_import ? import_intensity(id(asset), "link `$(id(asset))`") : 0.0))
    end

    supply_nodes = Tuple{Node,Float64}[]
    for node in get_nodes(system)
        is_product(node) && !isempty(supply_segments(node)) && is_inside(node, group, context) || continue
        push!(supply_nodes, (node, import_intensity(id(node), "the supply of node `$(id(node))`")))
    end

    unused = setdiff(keys(group.import_overrides), used_overrides)
    isempty(unused) || error(
        "$context: `import_intensity_overrides` for $(join(unused, ", ")) match no link into the group or supply node inside it",
    )

    return (; production, emissions, links, supply_nodes)
end

function carbon_intensity_production(group::CarbonIntensityGroup, system::System, context::String)
    production = AbstractEdge[]
    emissions = Tuple{AbstractEdge,Float64}[]
    counted_assets = Set{AssetId}()

    for producer in group.producers
        assets = select_assets(system, producer.selector)
        isempty(assets) && @warn "$context: a producer entry with edge `$(producer.edge)` matched no assets"
        for asset in assets
            producer.edge in fieldnames(typeof(asset)) || error(
                "$context: selected asset $(id(asset)) (`$(get_type(asset))`) has no edge field `$(producer.edge)`",
            )
            edge = getfield(asset, producer.edge)
            isnothing(edge) && continue
            asset isa Union{Battery,GasStorage} &&
                error("$context: $(id(asset)) is a storage asset; its discharge is not production")
            edge isa AbstractEdge && !isa(start_vertex(edge), Node) && isa(end_vertex(edge), Node) ||
                error("$context: `$(producer.edge)` of $(id(asset)) is not an output edge of the asset")
            is_inside(end_vertex(edge), group, context) || continue
            any(e -> e === edge, production) && continue

            push!(production, edge)
            # An asset can have several product edges, but its emissions count once
            id(asset) in counted_assets && continue
            push!(counted_assets, id(asset))
            append!(emissions, co2_emission_edges(asset))
        end
    end
    isempty(production) && error(
        "$context matched no producing assets" *
        (isempty(group.locations) ? "" : " in location(s) $(join(group.locations, ", "))"),
    )
    return production, emissions
end

function is_inside(node::Node, group::CarbonIntensityGroup, context::String)
    isempty(group.locations) && return true
    ismissing(location(node)) && error(
        "$context has `locations`, but node `$(id(node))` has no `location`, so Macro cannot tell whether " *
        "it is inside the group",
    )
    return location(node) in group.locations
end

# The commodity directly below `Commodity`, e.g. `CO2` for `CO2Captured`; shared by all its subcommodities
function commodity_family(commodity::DataType)
    while supertype(commodity) !== Commodity
        commodity = supertype(commodity)
    end
    return commodity
end

# `CO2Captured` is a subtype of `CO2` but goes to storage or use, not to the atmosphere.
function co2_emission_edges(asset::AbstractAsset)
    edges = Tuple{AbstractEdge,Float64}[]
    for field in fieldnames(typeof(asset))
        edge = getfield(asset, field)
        edge isa AbstractEdge || continue
        commodity = commodity_type(edge)
        commodity <: CO2 && !(commodity <: CO2Captured) || continue
        push!(edges, (edge, isa(start_vertex(edge), Node) ? -1.0 : 1.0))
    end
    return edges
end

######### Model #########

# Budgets are created with the other linking variables, so that Benders passes them to the subproblems.
function add_linking_variables!(ct::CarbonIntensityConstraint, system::System, model::Model)
    empty!(ct.budget_vars)
    for group in ct.config.groups
        edge = first(carbon_intensity_components(group, system).production)
        ct.budget_vars[group.name] = @variable(
            model,
            [w in subperiod_indices(edge)],
            base_name = "vCarbonIntensityConstraint_Budget_$(group.name)_period$(period_index(edge))"
        )
    end
    return nothing
end

function planning_model!(ct::CarbonIntensityConstraint, ::System, model::Model)
    empty!(ct.budget_constraints)
    for group in ct.config.groups
        # The subperiod constraints are inequalities, so `== 0` is equivalent to `<= 0` here
        ct.budget_constraints[group.name] = @constraint(model, sum(ct.budget_vars[group.name]) == 0)
    end
    return nothing
end

"""
    add_model_constraint!(ct::CarbonIntensityConstraint, system::System, model::Model)

Add the subperiod constraints of each product group: emissions minus target times supply must not
exceed the subperiod's budget. See [`CarbonIntensityConstraint`](@ref).
"""
function add_model_constraint!(ct::CarbonIntensityConstraint, system::System, model::Model)
    ct.constraint_ref = Dict{Symbol,Any}()
    for group in ct.config.groups
        components = carbon_intensity_components(group, system)
        subperiods = subperiod_indices(first(components.production))
        net_emissions = Dict(w => AffExpr(0.0) for w in subperiods)

        for (edge, sign) in components.emissions
            add_weighted_flow!(net_emissions, edge, t -> flow(edge, t), sign)
        end
        for edge in components.production
            add_weighted_flow!(net_emissions, edge, t -> flow(edge, t), -group.target)
        end
        for (edge, inward, intensity) in components.links
            inflow, outflow = boundary_flows!(edge, inward, model)
            isnothing(inflow) || add_weighted_flow!(net_emissions, edge, inflow, intensity - group.target)
            isnothing(outflow) || add_weighted_flow!(net_emissions, edge, outflow, group.target - group.export_intensity)
        end
        for (node, intensity) in components.supply_nodes, s in supply_segments(node)
            add_weighted_flow!(net_emissions, node, t -> supply_flow(node, s, t), intensity - group.target)
        end

        budget = ct.budget_vars[group.name]
        ct.constraint_ref[group.name] = @constraint(model, [w in subperiods], net_emissions[w] <= budget[w])
    end
    return nothing
end

add_model_constraint!(::CarbonIntensityConstraint, location::Location, ::Model) = error(
    "CarbonIntensityConstraint is not supported at location `$(id(location))`. Set it in the " *
    "`constraints` block of system_data.json and use the group's `locations` field.",
)

function add_weighted_flow!(totals::AbstractDict, y::Union{AbstractEdge,Node}, flow_at::Function, coefficient::Float64)
    for t in time_interval(y)
        w = current_subperiod(y, t)
        add_to_expression!(totals[w], subperiod_weight(y, w) * coefficient, flow_at(t))
    end
    return nothing
end

# Flows of a link into and out of the group; `nothing` for a direction the link does not have
boundary_flows!(edge::AbstractEdge, inward::Bool, ::Model) =
    inward ? (t -> flow(edge, t), nothing) : (nothing, t -> flow(edge, t))
function boundary_flows!(edge::BidirectionalEdge, inward::Bool, model::Model)
    # Lossy edges, or edges with a variable cost, already have the split
    isempty(flow_pos(edge)) && define_flow_pos_neg!(edge, model)
    forward, backward = t -> flow_pos(edge, t), t -> flow_neg(edge, t)
    return inward ? (forward, backward) : (backward, forward)
end

function release_model_references!(ct::CarbonIntensityConstraint)
    ct.constraint_ref = missing
    empty!(ct.budget_vars)
    empty!(ct.budget_constraints)
    return nothing
end
