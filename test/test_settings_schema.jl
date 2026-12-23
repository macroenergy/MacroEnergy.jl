module TestSettingsSchema

using Test
import MacroEnergy:
    InputValidationError,
    InputField,
    InputMap,
    InputBlock,
    input_keys,
    input_name,
    input_defaults,
    merge_defaults,
    validate_inputs,
    validate_value,
    resolve_inputs,
    map_entry,
    input_spec,
    configure_settings,
    default_settings,
    default_benders_settings,
    default_myopic_settings,
    settings_spec,
    benders_settings_spec,
    myopic_settings_spec,
    output_settings_spec,
    DEPRECATED_SETTINGS,
    Benders,
    Monolithic,
    Myopic,
    PerfectForesight

# Message of the error thrown by `f`, or `nothing` if it does not throw
function error_message(f)
    try
        f()
    catch e
        return sprint(showerror, e)
    end
    return nothing
end

function test_input_spec_engine()
    inner = InputBlock(:Inner, [
        InputField(:flag, Bool, false),
        InputField(:count, Int, 1; minimum=1),
    ])
    block = InputBlock(:root, [
        InputField(:rate, Real, 0.0; minimum=0),
        InputField(:lengths, AbstractVector, [1]; eltype=Real, exclusive_minimum=0),
        InputField(:year, Union{Missing,Integer}, missing),
        InputField(:digits, Union{Nothing,Integer}, nothing; minimum=1),
        InputField(:mode, String, "a"; enum=("a", "b")),
        InputMap(:format, (:x, :y), String, "csv"; entry_default="csv", enum=("csv", "parquet"), allow_scalar=true),
        InputMap(:write, (:x, :y), Bool, (;); entry_default=true),
        inner,
    ]; check=v -> v[:rate] > 0.5 && v[:mode] == "a" ? "rate > 0.5 needs mode b" : nothing)

    @testset "Defaults and keys" begin
        @test input_keys(block) == (:rate, :lengths, :year, :digits, :mode, :format, :write, :Inner)
        d = input_defaults(block)
        @test collect(keys(d)) == collect(input_keys(block))
        @test d[:Inner] == Dict(:flag => false, :count => 1)
        @test ismissing(d[:year])
        # Each call returns fresh copies
        push!(d[:lengths], 2)
        @test input_defaults(block)[:lengths] == [1]
    end

    @testset "Merging" begin
        merged = merge_defaults(block, Dict{Symbol,Any}(:Inner => Dict{Symbol,Any}(:flag => true), :format => (x="parquet",)))
        @test merged[:Inner] == Dict(:flag => true, :count => 1)  # nested blocks are filled in
        @test merged[:format] == (x="parquet",)                 # maps are kept as given
        @test merged[:rate] == 0.0
        @test resolve_inputs(block, (rate=0.2,))[:rate] == 0.2  # NamedTuple input
    end

    @testset "Valid values" begin
        valid(values) = isnothing(validate_inputs(block, merge_defaults(block, values)))
        @test valid(Dict(:lengths => Any[5, 10.5]))
        @test valid(Dict(:year    => 2030))
        @test valid(Dict(:digits  => 3))
        @test valid(Dict(:format  => "parquet"))
        @test valid(Dict(:format  => Dict(:y => "parquet")))
        @test valid(Dict(:write   => (x=false,)))
        @test valid(Dict(:rate    => 0.7, :mode => "b"))
    end

    @testset "Invalid values name the key path" begin
        invalid(values) = error_message(() -> resolve_inputs(block, values))
        @test occursin("root.rate: expected a number ≥ 0, got -1", invalid((rate=-1,)))
        @test occursin("root.lengths: expected a list of numbers > 0", invalid((lengths=[1, 0],)))
        @test occursin("root.lengths", invalid((lengths=5,)))
        @test occursin("root.year: expected an integer", invalid((year="2030",)))
        @test occursin("root.digits: expected null or an integer ≥ 1, got 2.5", invalid((digits=2.5,)))
        @test occursin("root.mode: expected one of \"a\", \"b\"", invalid((mode="c",)))
        @test occursin("root.format.x: expected one of", invalid((format=(x="xlsx",),)))
        @test occursin("root.format: unknown key(s) z", invalid((format=(z="csv",),)))
        @test occursin("root.write: expected an object", invalid((write=true,)))
        @test occursin("root.Inner.count: expected an integer ≥ 1, got 0", invalid((Inner=(count=0,),)))
        @test occursin("root: unknown key(s) typo", invalid((typo=1,)))
        @test occursin("root: rate > 0.5 needs mode b", invalid((rate=0.7,)))
        @test_throws InputValidationError resolve_inputs(block, (rate=-1,))
        # One invalid input is reported on one line
        @test invalid((rate=-1,)) == "InputValidationError: root.rate: expected a number ≥ 0, got -1"
    end

    @testset "Every invalid input is reported at once" begin
        msg = error_message(() -> resolve_inputs(block, (typo=1, rate=-1, format=(x="xlsx", z="csv"), Inner=(count=0,))))
        @test startswith(msg, "InputValidationError: 5 invalid inputs:\n")
        lines = split(msg, "\n")[2:end]
        @test length(lines) == 5
        @test startswith(lines[1], "  root: unknown key(s) typo")
        @test lines[2] == "  root.rate: expected a number ≥ 0, got -1"
        @test startswith(lines[3], "  root.format: unknown key(s) z")
        @test startswith(lines[4], "  root.format.x: expected one of")
        @test lines[5] == "  root.Inner.count: expected an integer ≥ 1, got 0"
        # The rule that relates rate and mode is checked only once both are valid
        @test !occursin("needs mode b", error_message(() -> resolve_inputs(block, (rate=0.7, mode="c"))))
        @test occursin("needs mode b", error_message(() -> resolve_inputs(block, (rate=0.7, typo=1))))
    end

    @testset "NaN is out of bounds" begin
        @test_throws InputValidationError resolve_inputs(block, (rate=NaN,))
        @test_throws InputValidationError resolve_inputs(block, (lengths=[NaN],))
        # A value with no bounds is not affected
        @test isnothing(validate_inputs(InputBlock(:b, [InputField(:x, Real, 0.0)]), (x=NaN,)))
    end

    @testset "Bool is not accepted as a number" begin
        @test_throws InputValidationError resolve_inputs(block, (digits=true,))
        @test_throws InputValidationError resolve_inputs(block, (rate=true,))
        @test_throws InputValidationError resolve_inputs(block, (lengths=[true],))
        @test isnothing(validate_inputs(InputBlock(:b, [InputField(:x, Union{Nothing,Bool}, nothing)]), (x=true,)))
    end

    @testset "Unknown keys can be allowed" begin
        open_block = InputBlock(:open, [InputField(:a, Bool, false)]; additional_properties=true)
        resolved = resolve_inputs(open_block, (b=1,))
        @test resolved[:b] == 1
        @test_throws InputValidationError resolve_inputs(open_block, (a=1,))
    end

    @testset "Reading map entries" begin
        switches = InputMap(:write, (:x, :y), Bool, (;); entry_default=true, key_defaults=(y=false,))
        @test map_entry(switches, (;), :x) === true              # entry_default
        @test map_entry(switches, (;), :y) === false             # key_defaults
        @test map_entry(switches, (y=true,), :y) === true        # the user's entry
        @test map_entry(switches, Dict(:x => false), :x) === false
        formats = InputMap(:format, (:x, :y), String, "csv"; entry_default="csv", allow_scalar=true)
        @test map_entry(formats, "parquet", :x) == "parquet"     # a single value applies to every key
        @test map_entry(formats, (y="parquet",), :x) == "csv"
        @test_throws ArgumentError InputMap(:write, (:x,), Bool, (;); entry_default=true, key_defaults=(z=false,))
    end
end

function test_settings_defaults()
    # Pinned values, so that changing a default is a deliberate decision
    @testset "Settings defaults" begin
        @test isequal(default_settings(), (
            PeriodLengths=[1],
            DiscountRate=0.0,
            StartYear=missing,
            ParameterScaling=false,
            ParameterScalingFactor=1e3,
            SolutionAlgorithm="Monolithic",
            ExpansionHorizon="PerfectForesight",
            BendersSettings=nothing,
            MyopicSettings=nothing,
            ConstraintScaling=false,
            EnableJuMPDirectModel=false,
            EnableJuMPStringNames=false,
            AllowImplicitTopLevelCommodities=true,
            WriteSubcommodities=true,
            AutoCreateNodes=false,
            AutoCreateLocations=true,
            Retrofitting=false,
            OutputSettings=(
                Dir="results",
                Overwrite=false,
                Format="csv",
                Layout="long",
                Write=(;),
                SignificantDigits=nothing,
                AssetTags=true,
            ),
        ))
        @test default_benders_settings() == Dict(
            :MaxIter => 50, :MaxCpuTime => 7200, :ConvTol => 1e-3, :StabParam => 0.0, :StabDynamic => false,
            :IntegerInvestment => false, :Distributed => false, :ExpectFeasibleSubproblems => false,
            :IncludeSubproblemSlacksAutomatically => false, :OperatingCostLowerBounds => nothing)
        myopic = default_myopic_settings()
        @test myopic isa Dict{Symbol,Any}
        @test myopic == Dict(
            :ReturnModels => false, :WriteModelLP => false, :StopAfterPeriod => Inf,
            :Restart => Dict(:enabled => false, :folder => "results_001", :from_period => 1))
    end
end

function test_settings_validation()
    @testset "General settings" begin
        # The defaults, with the algorithm names turned into types
        @test isequal(configure_settings(NamedTuple()),
            merge(default_settings(), (SolutionAlgorithm=Monolithic(), ExpansionHorizon=PerfectForesight())))
        @test configure_settings((OutputSettings=(Layout=(Flow="wide",),),)).OutputSettings.Layout == (Flow="wide",)
        msg = error_message(() -> configure_settings((ConstraintScalling=true,)))
        @test occursin("case_settings: unknown key(s) ConstraintScalling", msg)
        @test occursin("case_settings.OutputSettings.Layout.Flow",
            error_message(() -> configure_settings((OutputSettings=(Layout=(Flow="tall",),),))))
        @test occursin("case_settings.OutputSettings: unknown key(s) Dirr",
            error_message(() -> configure_settings((OutputSettings=(Dirr="out",),))))
        # Duals is not a layout key
        @test_throws InputValidationError configure_settings((OutputSettings=(Layout=(Duals="wide",),),))
        @test_throws InputValidationError configure_settings((Retrofitting="yes",))
    end

    @testset "Unknown keys and algorithm names" begin
        @test occursin("case_settings.DiscountRate", error_message(() -> configure_settings(Dict{Symbol,Any}(:DiscountRate => -1))))
        @test occursin("case_settings.PeriodLengths", error_message(() -> configure_settings(Dict{Symbol,Any}(:PeriodLengths => [5, 0]))))
        @test occursin("case_settings.PeriodLengths: expected a list of integers > 0",
            error_message(() -> configure_settings(Dict{Symbol,Any}(:PeriodLengths => [2.5]))))
        @test occursin("case_settings.DiscountRate", error_message(() -> configure_settings(Dict{Symbol,Any}(:DiscountRate => NaN))))
        # The model needs exact numeric types, however the numbers are written in the file
        settings = configure_settings(Dict{Symbol,Any}(:DiscountRate => 0, :PeriodLengths => Any[5, 5]))
        @test settings.DiscountRate === 0.0
        @test settings.PeriodLengths isa Vector{Int}
        benders = configure_settings(Dict{Symbol,Any}(:SolutionAlgorithm => "Benders",
            :BendersSettings => Dict{Symbol,Any}(:ConvTol => 1, :StabParam => 0)))
        @test benders.BendersSettings[:ConvTol] === 1.0
        @test benders.BendersSettings[:StabParam] === 0.0
        @test occursin("case_settings: unknown key(s) SomethingElse", error_message(() -> configure_settings(Dict{Symbol,Any}(:SomethingElse => 1))))
        # Without an algorithm or horizon, the defaults apply
        settings = configure_settings(Dict{Symbol,Any}())
        @test settings.SolutionAlgorithm isa Monolithic
        @test settings.ExpansionHorizon isa PerfectForesight
        # A typo is an error, rather than silently running with the default
        @test occursin("case_settings.SolutionAlgorithm: expected one of",
            error_message(() -> configure_settings(Dict{Symbol,Any}(:SolutionAlgorithm => "Bender"))))
        @test occursin("case_settings.ExpansionHorizon: expected one of",
            error_message(() -> configure_settings(Dict{Symbol,Any}(:ExpansionHorizon => "Myopc"))))
        # The deprecated value is still translated, with a warning
        settings = @test_logs (:warn, r"deprecated") match_mode = :any configure_settings(Dict{Symbol,Any}(:SolutionAlgorithm => "Myopic"))
        @test settings.SolutionAlgorithm isa Monolithic
        @test settings.ExpansionHorizon isa Myopic
    end

    @testset "Benders and Myopic settings" begin
        benders = configure_settings(Dict{Symbol,Any}(:SolutionAlgorithm => "Benders",
            :BendersSettings => Dict{Symbol,Any}(:MaxIter => 10)))
        @test benders.SolutionAlgorithm isa Benders
        @test benders.BendersSettings[:MaxIter] == 10
        @test benders.BendersSettings[:ConvTol] == 1e-3
        @test occursin("case_settings.BendersSettings.MaxIter", error_message(() -> configure_settings(Dict{Symbol,Any}(
            :SolutionAlgorithm => "Benders", :BendersSettings => Dict{Symbol,Any}(:MaxIter => 2.5)))))
        @test occursin("case_settings.BendersSettings: unknown key(s) MaxIters", error_message(() -> configure_settings(Dict{Symbol,Any}(
            :SolutionAlgorithm => "Benders", :BendersSettings => Dict{Symbol,Any}(:MaxIters => 10)))))
        # BendersSettings is not validated when Benders is not used
        @test configure_settings(Dict{Symbol,Any}(:BendersSettings => Dict{Symbol,Any}(:MaxIter => 0))).BendersSettings[:MaxIter] == 0

        # A partial Restart block is completed from the defaults
        myopic = configure_settings(Dict{Symbol,Any}(:ExpansionHorizon => "Myopic",
            :MyopicSettings => Dict{Symbol,Any}(:Restart => Dict{Symbol,Any}(:enabled => true))))
        @test myopic.MyopicSettings[:Restart] == (enabled=true, folder="results_001", from_period=1)
        msg = error_message(() -> configure_settings(Dict{Symbol,Any}(:ExpansionHorizon => "Myopic",
            :MyopicSettings => Dict{Symbol,Any}(:StopAfterPeriod => 2,
                :Restart => Dict{Symbol,Any}(:enabled => true, :from_period => 3)))))
        @test occursin("case_settings.MyopicSettings: Restart.from_period (3) must not be after StopAfterPeriod (2)", msg)
        @test occursin("case_settings.MyopicSettings.StopAfterPeriod", error_message(() -> configure_settings(Dict{Symbol,Any}(
            :ExpansionHorizon => "Myopic", :MyopicSettings => Dict{Symbol,Any}(:StopAfterPeriod => 0)))))
        @test occursin("case_settings.MyopicSettings.Restart: unknown key(s) from", error_message(() -> configure_settings(Dict{Symbol,Any}(
            :ExpansionHorizon => "Myopic", :MyopicSettings => Dict{Symbol,Any}(:Restart => Dict{Symbol,Any}(:from => 2))))))
    end

    @testset "Every invalid setting is reported at once" begin
        msg = error_message(() -> configure_settings((
            PeriodLengths=[10, 0],
            DiscountRate=-0.05,
            ConstraintScalling=true,
            OutputSettings=(Format="xlsx", Layout=(Flow="tall",)),
            SolutionAlgorithm="Benders",
            BendersSettings=(MaxIter=0,),
        )))
        @test startswith(msg, "InputValidationError: 6 invalid inputs:\n")
        lines = split(msg, "\n")[2:end]
        @test length(lines) == 6
        @test startswith(lines[1], "  case_settings: unknown key(s) ConstraintScalling")
        @test lines[2] == "  case_settings.PeriodLengths: expected a list of integers > 0, got [10, 0]"
        @test lines[3] == "  case_settings.DiscountRate: expected a number ≥ 0, got -0.05"
        @test startswith(lines[4], "  case_settings.OutputSettings.Format: expected one of")
        @test startswith(lines[5], "  case_settings.OutputSettings.Layout.Flow: expected one of")
        @test lines[6] == "  case_settings.BendersSettings.MaxIter: expected an integer > 0, got 0"
        # With a typo in the algorithm, it is not known whether the Benders settings are used
        @test error_message(() -> configure_settings((SolutionAlgorithm="Bender", BendersSettings=(MaxIter=0,)))) ==
            "InputValidationError: case_settings.SolutionAlgorithm: expected one of \"Monolithic\", \"Benders\", \"Myopic\", got \"Bender\""
        # The restart rule is checked only once the restart settings are valid
        msg = error_message(() -> configure_settings((ExpansionHorizon="Myopic",
            MyopicSettings=(StopAfterPeriod=1, Restart=(enabled=true, from_period="2")))))
        @test msg == "InputValidationError: case_settings.MyopicSettings.Restart.from_period: expected an integer ≥ 1, got \"2\""
    end

    @testset "One period length per period" begin
        @test configure_settings((PeriodLengths=[5, 5],); num_periods=2).PeriodLengths == [5, 5]
        @test configure_settings(NamedTuple(); num_periods=1).PeriodLengths == [1]
        @test error_message(() -> configure_settings((PeriodLengths=[5, 5],); num_periods=3)) ==
            "InputValidationError: case_settings.PeriodLengths: has 2 lengths, but the case has 3 periods. Give one length per period."
        @test error_message(() -> configure_settings((PeriodLengths=[5],); num_periods=2)) ==
            "InputValidationError: case_settings.PeriodLengths: has 1 length, but the case has 2 periods. Give one length per period."
        @test error_message(() -> configure_settings(NamedTuple(); num_periods=2)) ==
            "InputValidationError: case_settings.PeriodLengths: is not set, so the case would have one 1-year period, " *
            "but it has 2 periods. Give one length per period."
        # Reported with the other invalid settings
        msg = error_message(() -> configure_settings((PeriodLengths=[5, 0], DiscountRate=-1); num_periods=3))
        @test startswith(msg, "InputValidationError: 3 invalid inputs:\n")
        @test occursin("\n  case_settings.PeriodLengths: has 2 lengths, but the case has 3 periods", msg)
        # A value that is not a list is reported once, as such
        @test error_message(() -> configure_settings(Dict{Symbol,Any}(:PeriodLengths => nothing); num_periods=2)) ==
            "InputValidationError: case_settings.PeriodLengths: expected a list of integers > 0, got nothing"
        # Without a number of periods, the lengths are not counted
        @test configure_settings((PeriodLengths=[5, 5],)).PeriodLengths == [5, 5]
    end
end

# Every block of `block`, including nested ones (e.g. MyopicSettings.Restart)
nested_blocks(block::InputBlock) =
    InputBlock[block; [b for f in block.fields for b in (f isa InputBlock ? nested_blocks(f) : InputBlock[])]]

# Generic checks that apply to every key of every settings spec, so a new setting is covered
# as soon as it is declared. They do not check that a key's rules are the right ones.
function test_every_setting()
    specs = [settings_spec(), benders_settings_spec(), myopic_settings_spec()]
    @testset "Every setting in every spec" begin
        for spec in specs, block in nested_blocks(spec)
            @testset "$(block.name)" begin
                # Defaults satisfy their own rules
                @test isnothing(validate_inputs(block, input_defaults(block)))
                for map in filter(f -> f isa InputMap, block.fields)
                    @test isnothing(validate_value(map.entry, map.entry.default, "$(block.name).$(map.name)"))
                    for value in values(map.key_defaults)
                        @test isnothing(validate_value(map.entry, value, "$(block.name).$(map.name)"))
                    end
                end
                # Every key is documented
                @test isempty([input_name(f) for f in block.fields if isempty(f.description)])
                # Every key rejects a value no rule accepts, and the error names the key's path
                for key in input_keys(block)
                    msg = error_message(() -> resolve_inputs(block, Dict{Symbol,Any}(key => :not_a_valid_value)))
                    @test occursin("$(block.name).$key: expected", something(msg, ""))
                end
            end
        end
    end
end

# Whether a key path leads to a key declared in `spec`
declares(spec::InputBlock, path) = (sub = input_spec(spec, first(path));
    !isnothing(sub) && (length(path) == 1 || declares(sub, path[2:end])))
declares(spec::InputMap, path) = length(path) == 1 && first(path) in spec.keys
declares(::InputField, path) = false

function test_deprecated_settings_table()
    @testset "Deprecated settings" begin
        spec = settings_spec()
        for (old, path) in pairs(DEPRECATED_SETTINGS)
            @test declares(spec, path)
            # A key cannot be both deprecated and current
            @test !(old in input_keys(spec))
        end
    end
end

# The dotted path of every setting in `block`, e.g. "Restart.folder". A nested block has no path
# of its own: the paths of its settings cover it.
setting_paths(block::InputBlock, prefix::String="") = String[path for f in block.fields
    for path in (f isa InputBlock ? setting_paths(f, "$prefix$(input_name(f)).") : ["$prefix$(input_name(f))"])]

# The settings of the earlier versions, by the file that held them, before they were all moved
# into case_settings.json
const OLD_SETTINGS = Dict(
    "case_settings.json" => (:PeriodLengths, :DiscountRate, :StartYear, :WriteFullTimeseries, :ParameterScaling,
        :ParameterScalingFactor, :SolutionAlgorithm, :ExpansionHorizon, :BendersSettings, :MyopicSettings),
    "macro_settings.json" => (:ConstraintScaling, :EnableJuMPDirectModel, :EnableJuMPStringNames,
        :AllowImplicitTopLevelCommodities, :WriteSubcommodities, :OverwriteResults, :OutputDir, :OutputLayout,
        :OutputFormat, :WriteOutputs, :OutputSignificantDigits, :OutputAssetTags, :AutoCreateNodes,
        :AutoCreateLocations, :Retrofitting, :DualExportsEnabled),
)

# Whether `text` has a table cell holding exactly `cell`, in any column and with any spacing
has_cell(text::AbstractString, cell::AbstractString) = occursin(Regex("\\|[ \\t]*\\Q$cell\\E[ \\t]*\\|"), text)

# The docs tables are written by hand, so a new setting must be added to them too
function test_docs_list_every_setting()
    guide(file) = read(joinpath(@__DIR__, "..", "docs", "src", "Guides", "User Guide", file), String)
    @testset "The docs list every setting" begin
        # Each key has its own row in the tables of the input data guide
        input_data = guide("2_input_data.md")
        keys_in_tables = (input_keys(settings_spec())..., input_keys(output_settings_spec())...)
        @test isempty([key for key in keys_in_tables if !has_cell(input_data, String(key))])
        # Each Benders and Myopic setting has its own row, nested ones under their dotted path
        for (file, spec) in (("user_run_model.md", benders_settings_spec()), ("user_solution_modes.md", myopic_settings_spec()))
            text = guide(file)
            @test isempty([path for path in setting_paths(spec) if !has_cell(text, "`$path`")])
        end
        # Each deprecated name is in the migration table
        settings_guide = guide("user_settings.md")
        @test isempty([old for old in keys(DEPRECATED_SETTINGS) if !has_cell(settings_guide, "`$old`")])
        # The migration table has a row for every setting of the earlier versions, with the file that
        # held it and the setting that replaces it: the same name, unless it was renamed
        # Any spacing in the cells, and Windows line endings (`\s` matches the `\r`)
        rows = [(Symbol(row[1]), String(row[2]), Tuple(Symbol.(split(row[3], "."))))
            for row in eachmatch(r"^\|\s*`(\w+)`\s*\|\s*`(\w+\.json)`\s*\|\s*`([\w.]+)`\s*\|\s*$"m, settings_guide)]
        @test allunique(first.(rows))
        @test Set(first.(rows)) == Set(old for names in values(OLD_SETTINGS) for old in names)
        for (old, file, new) in rows
            @test old in OLD_SETTINGS[file]
            @test declares(settings_spec(), new)
            @test new == get(DEPRECATED_SETTINGS, old, (old,))
        end
    end
end

test_input_spec_engine()
test_settings_defaults()
test_settings_validation()
test_every_setting()
test_deprecated_settings_table()
test_docs_list_every_setting()

end # module TestSettingsSchema
