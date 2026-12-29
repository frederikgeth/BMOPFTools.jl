# `NetworkTables`: the typed tables, both conversions, and the tiled networks.
#
# What the round trip is checked against:
#   * `case_sha256`, the package's own content fingerprint, on every bundled case;
#   * `ybus_passive`, an electrical reading of the case that knows nothing of tables;
#   * hand-written table contents for a small network;
#   * the bundled schema, for the list of fields.

using JSON3
using LinearAlgebra: norm
using Random: MersenneTwister

include("network_tables_tiling.jl")
@isdefined(synthetic_feeder) || include("synthetic_feeder.jl")

_nt(net; kw...) = BMOPFTools.NetworkTables(net; kw...)

# Every bundled JSON file that holds a network.
function _bundled_cases()
    root = pkgdir(BMOPFTools)
    cases = Pair{String,Dict{String,Any}}[]
    for top in ("test", "examples", "docs", "recipes"), (dir, _, files) in walkdir(joinpath(root, top))
        occursin(joinpath("docs", "build"), dir) && continue
        for file in files
            endswith(file, ".json") || continue
            path = joinpath(dir, file)
            raw = JSON3.read(read(path, String))
            raw isa JSON3.Object && get(raw, :bus, nothing) isa JSON3.Object || continue
            # A result file has the same top-level keys as a case.
            haskey(raw, :termination_status) && continue
            net = try
                parse_bmopf(path)
            catch err
                err isa InterruptException && rethrow()
                continue        # refused before the tables are reached
            end
            push!(cases, relpath(path, root) => net)
        end
    end
    return cases
end

# Bundled files that the tables refuse, with a part of the message. They are
# not complete networks, or are wrong on purpose.
const _REFUSED_CASES = Dict{String,String}(
    joinpath("test", "data", "spatial_cartesian.json") => "`terminal_names`",
    joinpath("test", "data", "spatial_context.json") => "`terminal_names`",
    joinpath("test", "data", "spatial_split_lengths.json") => "`terminal_names`",
    joinpath("test", "data", "terminal_usage", "malformed_bus.json") => "`terminal_names`",
    joinpath("test", "fixtures", "negative", "transformer-winding-role-swap", "transformed.json") =>
        "names terminal \"n\"",
)

# The spelling that `to_dict` uses where a case may leave something out: no empty
# element collections, a list of grounded terminals on every bus, and full matrices, in
# which an omitted entry equals its mirror entry, or zero if that is omitted too.
function _spelled_out(net)
    net = deepcopy(net)
    haskey(net, "transformer") && filter!(p -> !isempty(p.second), net["transformer"])
    for kind in ("transformer", last.(BMOPFTools._TABLE_COLLECTIONS)...)
        kind != "bus" && isempty(get(net, kind, "absent")) && delete!(net, kind)
    end
    for kind in ("bus", "dc_bus"), record in values(get(net, kind, Dict()))
        get!(record, "perfectly_grounded_terminals", [])
    end
    for kind in ("linecode", "line", "shunt"), record in values(get(net, kind, Dict()))
        for name in ("R_series", "X_series", "G_from", "B_from", "G_to", "B_to", "G", "B")
            found = filter(!isnothing, [match(Regex("^$(name)_(\\d+)_(\\d+)\$"), k) for k in keys(record)])
            isempty(found) && continue
            given = Dict(Tuple(parse.(Int, m.captures)) => record[m.match] for m in found)
            n = maximum(maximum, keys(given))
            for r in 1:n, c in 1:n
                record["$(name)_$(r)_$(c)"] = get(given, (r, c), get(given, (c, r), 0.0))
            end
        end
    end
    return net
end

_ybus_or_error(net) = try
    BMOPFTools.ybus_passive(net)
catch err
    err isa InterruptException && rethrow()
    string(typeof(err))
end

# The order in which elements are summed follows the dictionaries, so the entries
# agree to rounding.
_same_ybus(a::String, b::String) = a == b
_same_ybus(a, b) = false
_same_ybus(a::BMOPFTools.YbusResult, b::BMOPFTools.YbusResult) =
    a.nodes == b.nodes && norm(a.Y - b.Y) <= RTOL_IDENTITY * norm(b.Y)

# A value of the type that a schema property asks for. The numbers are all
# different, so a value read from the wrong field shows.
const _SCHEMA = JSON3.read(read(joinpath(pkgdir(BMOPFTools), "src", "validation",
    "schemas", "draft_bmopf_schema.json"), String), Dict{String,Any})
_resolved(p) = haskey(p, "\$ref") ? _resolved(_SCHEMA["\$defs"][last(split(p["\$ref"], '/'))]) :
    haskey(p, "allOf") ? _resolved(first(p["allOf"])) : p
_element_schema(name) = _resolved(_SCHEMA["properties"][name]["additionalProperties"])
_subtype_schema(name) =
    _resolved(_resolved(_SCHEMA["properties"]["transformer"]["properties"][name])["additionalProperties"])

function _example(property, next)
    p = _resolved(property)
    haskey(p, "enum") && return first(p["enum"])
    haskey(p, "anyOf") && return _example(first(p["anyOf"]), next)
    haskey(p, "oneOf") && return _example(first(p["oneOf"]), next)
    type = p["type"] isa AbstractVector ? first(p["type"]) : p["type"]
    type in ("number", "integer") && return (next[] += 1.0)
    type == "boolean" && return true
    type == "string" && return "text"
    type == "array" && return Any[_example(p["items"], next) for _ in 1:3]
    return Dict{String,Any}(k => _example(v, next) for (k, v) in get(p, "properties", Dict()))
end

# Fields that `NetworkTables` keeps in its side table, with the reason.
const _SIDE_TABLE_FIELDS = Dict(
    # Provenance, which no equation reads.
    :impedance => ["derivation", "line_geometry", "source"],
    # A number for an autotransformer and a list for an open-delta regulator: the
    # column has the list, and the side table remembers the number.
    :transformer => ["tap_ratio", "tap_ratio_max", "tap_ratio_min"],
)

# One element of every kind with every schema field.
function _full_network()
    next = Ref(0.0)
    fixed = Dict("bus" => "b1", "bus_from" => "b1", "bus_to" => "b2", "dc_bus" => "d1",
        "dc_bus_from" => "d1", "dc_bus_to" => "d2", "linecode" => "c1", "control_profile" => "cp",
        "terminal" => "p", "pole" => Dict{String,Any}("p" => "POSITIVE", "m" => "NEGATIVE"),
        "delta_roll" => -1)
    function element(schema; dc=false, drop=())
        out = Dict{String,Any}()
        for (key, property) in schema["properties"]
            # Series are resolved and an explicit core branch becomes a shunt
            # before the tables are built.
            key in ("time_series", "no_load_shunt", drop...) && continue
            on_dc = dc || startswith(key, "dc_")
            out[key] = startswith(key, "terminal_map") || key == "dc_terminal_map" ||
                    key == "terminal_names" ? (on_dc ? Any["p", "m"] : Any["1", "2", "3", "n"]) :
                key == "perfectly_grounded_terminals" ? (on_dc ? Any["m"] : Any["n"]) :
                haskey(fixed, key) ? fixed[key] : _example(property, next)
        end
        for pattern in keys(get(schema, "patternProperties", Dict())), r in 1:2, c in 1:2
            out[replace(pattern, "^" => "", "\$" => "", r"_\\d\+_\\d\+" => "_$(r)_$(c)")] = (next[] += 1.0)
        end
        return out
    end
    net = Dict{String,Any}("name" => "every field")
    for name in BMOPFTools.COMPONENT_COLLECTIONS
        ids = name == "bus" ? ("b1", "b2") : name == "dc_bus" ? ("d1", "d2") :
              name == "control_profile" ? ("cp",) : ("$(name)_1",)
        net[name] = Dict{String,Any}(id => element(_element_schema(name); dc=startswith(name, "dc_")) for id in ids)
    end
    net["linecode"] = Dict{String,Any}("c1" => element(_element_schema("linecode")))
    net["transformer"] = Dict{String,Any}()
    for subtype in BMOPFTools.TRANSFORMER_SUBTYPES
        subtype == "n_winding" && continue
        # The combined and the split leakage of one unit exclude each other.
        for (id, drop) in ("split" => ("r_series", "x_series"),
                           "combined" => ("r_series_from", "x_series_from", "r_series_to", "x_series_to"))
            get!(() -> Dict{String,Any}(), net["transformer"], subtype)[id] = element(_subtype_schema(subtype); drop)
        end
    end
    winding = _resolved(_subtype_schema("n_winding")["properties"]["windings"]["items"])
    net["transformer"]["n_winding"] = Dict{String,Any}("n1" => merge(
        element(_subtype_schema("n_winding"); drop=("windings", "x_sc")),
        Dict{String,Any}("windings" => Any[element(winding) for _ in 1:3],
            "x_sc" => Dict{String,Any}("1_2" => 0.1, "1_3" => 0.0, "2_3" => 0.3))))
    return net
end

# Two buses, one line of each impedance kind, and a load.
function _small_network()
    Dict{String,Any}(
        "name" => "small",
        "terminal_conventions" => Dict{String,Any}(
            "phase" => ["a", "b"], "neutral" => ["w"], "earth" => ["g"]),
        "bus" => Dict{String,Any}(
            "z" => Dict{String,Any}("terminal_names" => ["a", "w", "b", "g"],
                "perfectly_grounded_terminals" => ["g"], "v_max" => [250.0, 260.0]),
            "a" => Dict{String,Any}("terminal_names" => ["b", "w"], "vn_max" => 0.0)),
        "linecode" => Dict{String,Any}("c" => Dict{String,Any}(
            "R_series_1_1" => 1.0, "R_series_1_2" => 2.0, "R_series_2_2" => 3.0, "X_series_1_1" => 4)),
        "line" => Dict{String,Any}(
            "l2" => Dict{String,Any}("bus_from" => "z", "bus_to" => "a", "linecode" => "c", "length" => 7,
                "terminal_map_from" => ["b", "w"], "terminal_map_to" => ["b", "w"]),
            "l1" => Dict{String,Any}("bus_from" => "a", "bus_to" => "z", "R_series_1_1" => 9.0,
                "terminal_map_from" => ["w"], "terminal_map_to" => ["w"])),
        "load" => Dict{String,Any}("d" => Dict{String,Any}("bus" => "a", "terminal_map" => ["b", "w"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [10.0], "q_nom" => [0.0])))
end

@testset "NetworkTables" begin
    @testset "table contents of a small network" begin
        t = _nt(_small_network())
        @test t.bus.id == ["a", "z"]                            # sorted, not dictionary order
        @test t.bus.node_ptr == [1, 3, 7]
        @test t.node.bus == [1, 1, 2, 2, 2, 2]
        @test collect(t.node.terminal) == ["b", "w", "a", "w", "b", "g"]
        @test t.node.role == [BMOPFTools.PHASE, BMOPFTools.NEUTRAL, BMOPFTools.PHASE,
                              BMOPFTools.NEUTRAL, BMOPFTools.PHASE, BMOPFTools.EARTH]
        @test t.node.grounded == [false, false, false, false, false, true]
        @test BMOPFTools.bus_nodes(t, 2) == 3:6
        @test collect(BMOPFTools.phase_nodes(t, 2)) == [3, 5]   # v_max[2] belongs to node 5
        @test t.bus.v_max[2] == [250.0, 260.0]
        @test t.line.id == ["l1", "l2"]
        @test t.line.bus_from == [1, 2]
        @test t.line.terminal_map_from[2] == [5, 4]             # in map order, not bus order
        @test t.line.terminal_map_to[2] == [1, 2]
        @test t.impedance.id == ["c", ""]
        @test t.line.linecode == [0, 1]
        @test t.line.inline == [2, 0]
        @test t.impedance.R_series[1] == [1.0 2.0; 2.0 3.0]     # the lower triangle is filled
        @test t.impedance.X_series[1] == fill(4.0, 1, 1)
        @test t.impedance.R_series[2] == fill(9.0, 1, 1)
        @test isempty(t.impedance.G_from[1])
        @test t.line.length[2] === 7.0
        @test t.load.bus == [1] && t.load.p_nom[1] == [10.0]
        @test isempty(t.extras)
        @test t.document["name"] == "small"
        # The phase order of per-phase limits is the one the rest of the package uses.
        net = _small_network()
        roles = BMOPFTools._terminal_roles(net)
        for (i, id) in enumerate(t.bus.id)
            @test [t.node.terminal[n] for n in BMOPFTools.phase_nodes(t, i)] ==
                  BMOPFTools._sequence_phase_terminals(roles, net["bus"][id])
        end
    end

    @testset "absent, zero and empty are different" begin
        t = _nt(_small_network())
        @test t.bus.vn_max[1] === 0.0 && BMOPFTools.isdeclared(t.bus.vn_max[1])
        @test !BMOPFTools.isdeclared(t.bus.vn_max[2])
        @test !BMOPFTools.isdeclared(t.line.length[1])
        net = _small_network()
        net["line"]["l1"]["s_max"] = [nothing]                  # no limit on this conductor
        net["line"]["l2"]["i_max"] = Float64[]
        net["load"]["d"]["v_nom"] = 230                         # one number, not a list
        t = _nt(net)
        @test t.line.s_max[1] == [Inf]
        @test isempty(t.line.i_max[2])
        @test t.extras[(:line, Int32(2))] == Dict("i_max" => [])
        @test t.load.v_nom[1] == [230.0]
        back = BMOPFTools.to_dict(t)
        @test back["load"]["d"]["v_nom"] === 230
        @test back["line"]["l1"]["s_max"] == [Inf] && !haskey(back["line"]["l1"], "i_max")
        @test back["line"]["l2"]["i_max"] == [] && !haskey(back["line"]["l2"], "s_max")
        # `delta_roll` is not read on a two-terminal winding, where 0 is accepted.
        net["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t" => Dict{String,Any}(
            "windings" => Any[Dict{String,Any}("bus" => "a", "delta_roll" => 0), Dict{String,Any}("bus" => "z")])))
        windings = BMOPFTools.to_dict(_nt(net))["transformer"]["n_winding"]["t"]["windings"]
        @test windings[1]["delta_roll"] === 0 && !haskey(windings[2], "delta_roll")
        @test back["bus"]["a"]["vn_max"] === 0.0 && !haskey(back["bus"]["z"], "vn_max")
    end

    @testset "every schema field has a column" begin
        net = _full_network()
        t = _nt(net)
        kept = Dict{Symbol,Vector{String}}()
        for ((kind, _), fields) in t.extras
            append!(get!(() -> String[], kept, kind), keys(fields))
        end
        # A field listed here needs a column, or an entry in _SIDE_TABLE_FIELDS.
        @test Dict(k => sort!(unique(v)) for (k, v) in kept) == _SIDE_TABLE_FIELDS
        back = BMOPFTools.to_dict(t)
        @test BMOPFTools.case_sha256(back) == BMOPFTools.case_sha256(net)
        @test BMOPFTools.same_tables(_nt(back), t)
        # Every collection that the package knows has a table.
        @test issubset(BMOPFTools.COMPONENT_COLLECTIONS, last.(BMOPFTools._TABLE_COLLECTIONS))
        @test back["transformer"]["n_winding"]["n1"]["windings"][1]["delta_roll"] === -1
    end

    @testset "fields that the package reads beyond the schema have columns" begin
        # The package's own lists of known fields, and the few that the engine or
        # the solution checks read and neither the lists nor the schema has.
        known = merge(BMOPFTools._KNOWN_FIELDS, BMOPFTools._KNOWN_TRANSFORMER_FIELDS)
        table_of = Dict(name => kind for (kind, name) in BMOPFTools._TABLE_COLLECTIONS)
        elsewhere = Dict(
            "bus" => ["terminal_names", "perfectly_grounded_terminals"],    # node table
            "linecode" => ["source", "line_geometry", "derivation"],        # side table
            "control_profile" => ["watt_var", "watt_pf", "power_sharing",   # laws no solve has
                                  "sequence_current_limits", "droop", "gfm_voltage"],
            "n_winding" => ["windings"])                                    # winding table
        for (name, fields) in known
            name in ("wire_data", "line_geometry") && continue              # kept as documents
            kind = name in BMOPFTools.TRANSFORMER_SUBTYPES ?
                (name == "n_winding" ? :n_winding : :transformer) : table_of[name]
            columns = String.(fieldnames(fieldtype(BMOPFTools.NetworkTables, kind)))
            # Normalization turns a `no_load_shunt` into a shunt.
            @test sort!(collect(setdiff(fields, columns, ["no_load_shunt"]))) == sort(get(elsewhere, name, String[]))
        end
        @test hasfield(BMOPFTools.BusTable, :lvur_max) && hasfield(BMOPFTools.BusTable, :pvur_max)
        @test hasfield(BMOPFTools.WindingTable, :r_neutral) && hasfield(BMOPFTools.WindingTable, :x_neutral)
    end

    @testset "unknown content is kept" begin
        net = _small_network()
        net["load"]["d"]["my_field"] = Dict{String,Any}("x" => [1, 2])
        net["load"]["d"]["id"] = "a field named id"
        net["line"]["l1"]["note"] = "inline"
        net["control_profile"] = Dict{String,Any}("p" => Dict{String,Any}(
            "volt_var" => Dict{String,Any}("breakpoints" => [1.0, 2.0], "extra" => 3)))
        net["my_block"] = Dict{String,Any}("y" => 1)
        t = _nt(net)
        back = BMOPFTools.to_dict(t)
        @test back["load"]["d"]["my_field"] == Dict("x" => [1, 2])
        @test back["load"]["d"]["id"] == "a field named id"
        @test back["line"]["l1"]["note"] == "inline"
        @test back["control_profile"]["p"] == net["control_profile"]["p"]
        @test back["my_block"] == Dict("y" => 1)
        # Neither direction shares data with its input.
        back["load"]["d"]["my_field"]["x"][1] = 99
        back["my_block"]["y"] = 99
        @test t.extras[(:load, Int32(1))]["my_field"]["x"] == [1, 2]
        @test t.document["my_block"]["y"] == 1
        @test net["load"]["d"]["my_field"]["x"] == [1, 2]
        @test !haskey(net, "_meta") && !haskey(net["bus"]["a"], "neutral_terminal")
    end

    @testset "narrower dictionary types are read" begin
        net = _small_network()
        narrow = copy(net)
        narrow["bus"] = Dict(id => Dict{String,Any}(b) for (id, b) in net["bus"])
        narrow["linecode"] = Dict("c" => Dict{String,Float64}(net["linecode"]["c"]))
        @test !(narrow["bus"] isa Dict{String,Any})
        @test BMOPFTools.same_tables(BMOPFTools._read_network(narrow), BMOPFTools._read_network(net))
        @test_throws ArgumentError BMOPFTools._read_network(Dict{String,Any}("bus" => Dict(:a => 1)))
    end

    @testset "input that has no place in the tables is refused" begin
        function refusal(change!)
            net = _small_network()
            change!(net)
            try
                _nt(net)
                return "accepted"
            catch err
                err isa ArgumentError || rethrow()
                return err.msg
            end
        end
        cases = [
            (n -> n["load"]["d"]["bus"] = "nowhere") => ["load \"d\"", "`bus`"],
            (n -> delete!(n["load"]["d"], "bus")) => ["load \"d\"", "`bus`"],
            (n -> n["load"]["d"]["terminal_map"] = ["a", "w"]) => ["load \"d\"", "\"a\""],
            (n -> n["load"]["d"]["p_nom"] = "10") => ["load \"d\"", "`p_nom`"],
            (n -> n["load"]["d"]["p_nom"] = [nothing]) => ["load \"d\"", "`p_nom`"],
            (n -> n["load"]["d"]["p_nom"] = [NaN]) => ["load \"d\"", "`p_nom`"],
            (n -> n["load"]["d"]["p_nom"] = [true]) => ["load \"d\"", "`p_nom`"],
            (n -> n["load"]["d"]["model"] = 3) => ["load \"d\"", "`model`"],
            (n -> n["line"]["l2"]["linecode"] = "none") => ["line \"l2\"", "`linecode`"],
            (n -> n["line"]["l2"]["length"] = nothing) => ["line \"l2\"", "`length`"],
            (n -> n["line"]["l1"]["R_series_1_1"] = "9") => ["of line l1", "R_series_1_1"],
            (n -> n["line"]["l1"]["R_series_01_1"] = 9) => ["of line l1", "R_series_01_1"],
            (n -> n["bus"]["a"]["terminal_names"] = ["b", "b"]) => ["bus \"a\"", "terminal_names"],
            (n -> n["bus"]["a"]["perfectly_grounded_terminals"] = ["g"]) => ["bus \"a\"", "grounded"],
            (n -> n["bus"]["a"]["neutral_terminal"] = "x") => ["bus \"a\"", "neutral_terminal"],
            (n -> n["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t" => Dict{String,Any}(
                "windings" => Any[Dict{String,Any}("bus" => "a"), Dict{String,Any}("bus" => "z")],
                "x_sc" => Dict{String,Any}("2_1" => 1.0))))) => ["n_winding \"t\"", "2_1"],
            (n -> n["transformer"] = Dict{String,Any}("magic" => Dict{String,Any}())) => ["magic"],
        ]
        for (change!, words) in cases
            message = refusal(change!)
            @test all(w -> occursin(w, message), words) || message
        end
        @test_throws ArgumentError BMOPFTools._row(Int(typemax(Int32)) + 1)
        @test BMOPFTools._row(typemax(Int32)) === typemax(Int32)
        # Converted cases may name every terminal differently, so 16 bits are too few.
        coder = BMOPFTools._Coder{String}()
        foreach(k -> push!(coder, string(k)), 1:70_000)
        @test coder.column[70_000] == "70000" && coder.column[1] == "1"
    end

    @testset "time series are resolved at t_index" begin
        net = _small_network()
        net["time_series"] = Dict{String,Any}("s" => Dict{String,Any}("values" => [1.0, 0.5]))
        net["load"]["d"]["time_series"] = Dict{String,Any}("p_nom" => "s")
        @test _nt(net).load.p_nom[1] == [10.0]
        @test _nt(net; t_index=2).load.p_nom[1] == [5.0]
        @test BMOPFTools.case_sha256(BMOPFTools.to_dict(_nt(net; t_index=2))) ==
              BMOPFTools.case_sha256(_spelled_out(BMOPFTools.get_snapshot(net, 2)))
        @test_throws BoundsError _nt(net; t_index=3)
    end

    @testset "tiled networks" begin
        base = _nt(synthetic_feeder(12))
        n_buses = length(base.bus.id)
        apart, joined = tile(base, 5; ties=0), tile(base, 5; ties=2)
        @test count_components(base) == 1
        @test count_components(apart) == 5
        @test count_components(joined) == 1
        @test length(joined.bus.id) == 5n_buses
        @test length(joined.line.id) == 5 * length(base.line.id) + 2 * 4
        @test issorted(joined.bus.id) && issorted(joined.line.id)
        # The tiler writes the tables that the dictionary of the tiled case gives.
        # `_meta` records only when each dictionary was read.
        reread = _nt(BMOPFTools.to_dict(joined))
        delete!(reread.document, "_meta")
        @test BMOPFTools.same_tables(reread, joined)

        # Equal voltages in all copies give each copy the currents of the original:
        # the property that makes a solution of the original one of the tiled case.
        y1, y5 = BMOPFTools.ybus_passive(BMOPFTools.to_dict(base)), BMOPFTools.ybus_passive(BMOPFTools.to_dict(joined))
        v_of = Dict(node => complex(200.0 + 7i, 3.0i) for (i, node) in enumerate(y1.nodes))
        original((bus, terminal)) = (split(bus, '~'; limit=2)[2], terminal)
        current = Dict(zip(y1.nodes, y1.Y * [v_of[n] for n in y1.nodes]))
        tiled = y5.Y * [v_of[original(n)] for n in y5.nodes]
        expected = [current[original(n)] for n in y5.nodes]
        # Tie-line terms of equal and opposite sign cancel, so the error is set by
        # the size of those terms, not of their sum.
        @test norm(tiled - expected) <= RTOL_IDENTITY * norm(abs.(y5.Y) * [abs(v_of[original(n)]) for n in y5.nodes])

        mixed = shuffled(joined, MersenneTwister(1))
        @test mixed.bus.id != joined.bus.id
        @test BMOPFTools.case_sha256(BMOPFTools.to_dict(mixed)) == BMOPFTools.case_sha256(BMOPFTools.to_dict(joined))
    end

    @testset "ybus_passive from tables" begin
        # Two lines share a line code of 1 + 2j Ω/m and 4j S/m at each end. With
        # y = 1/(1 + 2j) = 0.2 - 0.4j S·m and lengths of 2 m and 0.5 m, the series
        # admittances are y/2 and 2y, and the shunts 8j S and 2j S.
        bus() = Dict{String,Any}("terminal_names" => ["a"])
        line(from, to, len) = Dict{String,Any}("bus_from" => from, "bus_to" => to, "linecode" => "c",
            "length" => len, "terminal_map_from" => ["a"], "terminal_map_to" => ["a"])
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("1" => bus(), "2" => bus(), "3" => bus()),
            "linecode" => Dict{String,Any}("c" => Dict{String,Any}("R_series_1_1" => 1.0,
                "X_series_1_1" => 2.0, "B_from_1_1" => 4.0, "B_to_1_1" => 4.0)),
            "line" => Dict{String,Any}("l1" => line("1", "2", 2.0), "l2" => line("2", "3", 0.5)))
        ya, yb = 0.1 - 0.2im, 0.4 - 0.8im
        expected = [ya+8im -ya 0; -ya ya+yb+10im -yb; 0 -yb yb+2im]
        Y, rows = ybus_passive(_nt(net))
        @test rows.of_node == [1, 2, 3]
        @test norm(Y - expected) <= RTOL_IDENTITY * norm(expected)

        # A line of zero length joins its buses, also when the cutoff is zero, and
        # its shunt has zero length too.
        net["line"]["l2"]["length"] = 0.0
        for cutoffs in (YbusCutoffs(), YbusCutoffs(line_z_ohm=0.0))
            Y, rows = ybus_passive(_nt(net); cutoffs)
            @test rows.of_node == [1, 2, 2]
            expected = [ya+8im -ya; -ya ya+8im]
            @test norm(Y - expected) <= RTOL_IDENTITY * norm(expected)
        end

        # A terminal that the bus does not have is an error, not earth.
        net["line"]["l2"]["terminal_map_to"] = ["x"]
        @test_throws ArgumentError ybus_passive(net)
        # What the passive network does not contain is not read, nor is a limit.
        delete!(net["line"], "l2")
        net["bus"]["2"]["vn_max"] = [Inf]
        net["line"]["l1"]["i_max"] = "none"
        net["load"] = Dict{String,Any}("bad" => Dict{String,Any}("bus" => "nowhere"))
        @test size(ybus_passive(net).Y) == (3, 3)
        delete!(net["bus"]["2"], "vn_max"); delete!(net["line"]["l1"], "i_max")
        # Integer terminals keep their number as a name here; normalization turns 4
        # into "n".
        delete!(net, "load")
        net["bus"]["3"] = Dict{String,Any}("terminal_names" => Any[3, 4], "perfectly_grounded_terminals" => Any[3])
        net["shunt"] = Dict{String,Any}("s" => Dict{String,Any}("bus" => "3", "terminal_map" => Any[4], "G_1_1" => 5.0))
        r = ybus_passive(net)
        @test r.index[("3", "3")] == 0
        @test r.Y[r.index[("3", "4")], r.index[("3", "4")]] == 5.0
        @test haskey(ybus_passive(BMOPFTools.to_dict(_nt(net))).index, ("3", "n"))

        # Joined copies, and the same network with its rows in random order.
        joined = tile(_nt(synthetic_feeder(12)), 4; ties=2)
        mixed = shuffled(joined, MersenneTwister(1))
        named = ybus_passive(BMOPFTools.to_dict(joined))
        for t in (joined, mixed)
            Y, rows = ybus_passive(t)
            to = [named.index[BMOPFTools._node_name(t, n)] for n in rows.node]
            @test norm(Y - named.Y[to, to]) <= RTOL_IDENTITY * norm(named.Y)
        end
    end

    @testset "a fault that the matrix does not depend on is no reason to refuse it" begin
        fields(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
        end_(bus) = fields(bus_from="a", bus_to=bus, terminal_map_from=["p", "n"], terminal_map_to=["p", "n"])
        function net_()
            net = fields(bus=Dict{String,Any}(b => fields(terminal_names=["p", "n"]) for b in ("a", "b", "c")),
                linecode=fields(c=fields(R_series_1_1=0.1, X_series_1_1=0.2, R_series_2_2=0.1, X_series_2_2=0.2)),
                line=fields(coded=merge!(end_("b"), fields(linecode="c", length=2.0)),
                    inline=merge!(end_("b"), fields(R_series_1_1=1.0, R_series_2_2=1.0))),
                transformer=fields(single_phase=fields(t=merge!(end_("c"), fields(v_nom_from=230.0,
                    v_nom_to=115.0, s_rating=1e4, r_series_from=0.1, x_series_from=0.1)))))
            return net
        end
        changes = [
            n -> n["transformer"]["single_phase"]["t"]["s_rating"] = "x",
            n -> n["transformer"]["single_phase"]["t"]["tap_max"] = "x",
            n -> n["transformer"]["single_phase"]["t"]["connection"] = 3,
            n -> n["transformer"]["not_a_kind"] = Dict{String,Any}(),
            n -> n["linecode"]["unused"] = fields(R_series_1_1="x"),
            n -> n["bus"]["a"]["neutral_terminal"] = "w",
            n -> n["line"]["coded"]["va_diff_max"] = "x",
            # Its own matrices replace the line code and the length of a line.
            n -> merge!(n["line"]["inline"], fields(linecode="none", length="x")),
            # A partial matrix does not: a line has its own when it has entry 1_1.
            n -> n["line"]["coded"]["R_series_2_2"] = 9.0,
        ]
        for f in (net -> ybus_passive(net).Y, net -> ybus_linearized(net).Y, net -> ybus_augmented(net).K)
            expected = f(net_())
            for change! in changes
                net = net_(); change!(net)
                @test f(net) == expected
            end
        end
        # The partial matrix stays an unknown field, so the round trip adds no entry 1_1.
        net = net_(); changes[end](net)
        back = BMOPFTools.to_dict(_nt(net))["line"]["coded"]
        @test back["R_series_2_2"] == 9.0 && !haskey(back, "R_series_1_1")

        # A connection to nothing is an error for every element and every function.
        shunt(bus, t) = fields(s=fields(bus=bus, terminal_map=[t], G_1_1=1.0))
        capacitor(bus, t) = fields(k=fields(bus=bus, terminal_map=[t, "n"], q_rated=[1.0], v_nom=230.0,
                                            configuration="SINGLE_PHASE"))
        for change! in (n -> n["line"]["coded"]["bus_to"] = "none",
                        n -> n["line"]["coded"]["terminal_map_to"] = ["p", "w"],
                        n -> n["transformer"]["single_phase"]["t"]["bus_to"] = "none",
                        n -> n["transformer"]["single_phase"]["t"]["terminal_map_to"] = ["p", "w"],
                        n -> n["switch"] = fields(s=end_("none")),
                        n -> n["switch"] = fields(s=merge!(end_("b"), fields(terminal_map_to=["p", "w"]))),
                        n -> n["shunt"] = shunt("none", "p"), n -> n["shunt"] = shunt("a", "w"),
                        n -> n["capacitor"] = capacitor("none", "p"), n -> n["capacitor"] = capacitor("a", "w"),
                        n -> n["bus"]["a"]["perfectly_grounded_terminals"] = ["w"]),
            f in (ybus_passive, ybus_linearized, ybus_augmented)

            net = net_(); change!(net)
            @test_throws ArgumentError f(net)
        end
    end

    @testset "the matrix is the sum of its elements" begin
        # `line_yprim`, `transformer_yprim` and the shunt blocks read the records of the
        # case and nothing of the tables. The sum of their blocks is the matrix. A line with
        # an ideal conductor has no block of its own.
        n_checked = 0
        for (path, net) in _bundled_cases()
            Y = _ybus_or_error(net)
            Y isa BMOPFTools.YbusResult || continue
            codes = get(net, "linecode", Dict{String,Any}())
            lines = try
                [line_yprim(line, codes) for line in values(get(net, "line", Dict()))]
            catch err
                err isa ArgumentError || rethrow()
                continue
            end
            expected = zeros(ComplexF64, size(Y.Y))
            add!((nodes, block)) = for (a, i) in enumerate(nodes), (b, j) in enumerate(nodes)
                r, c = Y.index[i], Y.index[j]
                r == 0 || c == 0 || (expected[r, c] += block[a, b])
            end
            foreach(add!, lines)
            foreach(x -> add!(BMOPFTools._shunt_yprim(x)), values(get(net, "shunt", Dict())))
            labels = BMOPFTools._cap_neutral_labels(net)
            foreach(x -> add!(BMOPFTools._capacitor_yprim(x; neutral_labels=labels)), values(get(net, "capacitor", Dict())))
            labels = BMOPFTools._xfmr_neutral_labels(net)
            for (subtype, units) in get(net, "transformer", Dict()), x in values(units)
                add!(subtype == "n_winding" ? BMOPFTools.nwinding_yprim(x) :
                     BMOPFTools.transformer_yprim(x, subtype; neutral_labels=labels))
            end
            @testset "$path" begin
                @test norm(Y.Y - expected) <= RTOL_IDENTITY * norm(expected)
            end
            n_checked += 1
        end
        @test n_checked >= 50
    end

    @testset "memory and growth" begin
        # A 1000-byte budget per bus is 1 GB for a million buses.
        @test Base.summarysize(tile(_nt(synthetic_feeder(100)), 20)) <= 1000 * 20 * 501
        # Twice the network, about twice the allocations. The rest of the bound is for the
        # steps in which vectors and dictionaries grow, which differ between Julia versions.
        allocated(net) = (_nt(net); @allocated _nt(net))
        @test allocated(synthetic_feeder(400)) <= 2.5 * allocated(synthetic_feeder(200))
    end

    @testset "every bundled case survives the round trip" begin
        cases = _bundled_cases()
        @test length(cases) >= 50
        refused = Dict{String,String}()
        for (path, net) in cases
            tables = try
                _nt(net)
            catch err
                err isa ArgumentError || rethrow()
                refused[path] = err.msg
                continue
            end
            back = BMOPFTools.to_dict(tables)
            @testset "$path" begin
                @test BMOPFTools.case_sha256(back) == BMOPFTools.case_sha256(_spelled_out(net))
                @test BMOPFTools.same_tables(_nt(back), tables)
                @test _same_ybus(_ybus_or_error(back), _ybus_or_error(net))
            end
        end
        @test keys(refused) == keys(_REFUSED_CASES)
        for (path, message) in refused
            @test occursin(get(_REFUSED_CASES, path, "not listed"), message)
        end
    end
end
