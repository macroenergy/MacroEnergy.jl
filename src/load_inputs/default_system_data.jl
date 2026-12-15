function default_system_data()
    return Dict{Symbol,Any}(
        :assets => Dict{Symbol,Any}(:path => "assets"),
        :locations => Dict{Symbol,Any}(:path => "system/locations.json"),
        :nodes => Dict{Symbol,Any}(:path => "system/nodes.json"),
        :commodities => Dict{Symbol,Any}(:path => "system/commodities.json"),
        :time_data => Dict{Symbol,Any}(:path => "system/time_data.json"),
        :settings => Dict{Symbol,Any}(:path => "settings/macro_settings.json"),
    )
end

"""
    load_default_system_data()::Dict{Symbol,Any}

Return the default locations for the system data files.
"""
function load_default_system_data()::Dict{Symbol,Any}
    return default_system_data()
end

"""
    add_default_system_data!(system_data::AbstractDict{Symbol,Any})::Nothing

Fill omitted paths in the in-memory system dictionary. Preserve explicit values.
"""
function add_default_system_data!(system_data::AbstractDict{Symbol,Any})::Nothing
    for (key, path) in load_default_system_data()
        get!(system_data, key, path)
    end
    return nothing
end

"""
    prep_system_data(file_path::AbstractString)::Dict{Symbol,Any}

Read the system document and fill omitted single-system paths in memory.
"""
function prep_system_data(file_path::AbstractString)::Dict{Symbol,Any}
    if !isfile(file_path)
        @warn("No system data file found at $file_path.\nUsing default system data")
        return load_default_system_data()
    end

    system_data = copy(read_json(file_path))
    haskey(system_data, :case) && return system_data
    return merge!(load_default_system_data(), system_data)
end
