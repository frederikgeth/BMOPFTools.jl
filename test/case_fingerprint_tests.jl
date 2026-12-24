# The case fingerprint `BMOPFTools.case_sha256`: it is the same before and after
# `write_bmopf` → `parse_bmopf`, it separates cases that differ, and results
# made with an older fingerprint method are checked under that method.
#
# Expected equalities come from the JSON text a value is stored as (RFC 8259
# has one number type and no NaN, Infinity or sign-of-zero semantics) and from
# IEEE 754 (-0.0 == 0.0; a Float32 prints as the shortest decimal that
# identifies it among Float32 values). They are stated as hand-written JSON.

using JSON3
using JSONSchema
using SHA

function cf_reload(net)
    io = IOBuffer(); write_bmopf(net, io)
    return parse_bmopf(String(take!(io)); from_string=true)
end

# A one-load case with the JSON text `token` as an extra field of the load, or
# without the field.
cf_text(token) = """
{"bus":{"b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
 "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
   "p_nom":[1000.0],"q_nom":[0.0]$(token === nothing ? "" : ",\"probe\":" * token)}}}
"""
cf_parsed(token) = parse_bmopf(cf_text(token); from_string=true)
function cf_memory(value)
    net = cf_parsed(nothing)
    net["load"]["ld"]["probe"] = value
    return net
end

# Import warnings are not what these tests are about.
cf_from_dss(path) = Base.CoreLogging.with_logger(() -> from_dss(path),
                                                 Base.CoreLogging.NullLogger())

# A transformer `t` of `subtype` with the JSON fields `fields` and a core shunt
# of 0.25 - 0.5j across the coils of `winding`, and its hash text: `hashed` is
# the text of the fields, `incidence` the coil incidence matrix on `terminals`.
function core_shunt_case(subtype, fields, winding, hashed, terminals, incidence)
    str(s) = "s$(length(s)):$s"
    entries = join(str("$(m)_$(i)_$(j)") * "n$(iszero(y * incidence[i, j]) ? 0.0 : y * incidence[i, j]);"
        for (m, y) in (("B", -0.5), ("G", 0.25))
        for i in eachindex(terminals) for j in eachindex(terminals))
    json = "{\"transformer\":{\"$subtype\":{\"t\":{$fields," *
           "\"no_load_shunt\":{\"winding\":$winding,\"g\":0.25,\"b\":-0.5}}}}}"
    return json => "{s5:shunt{$(str("powerio_core_$(subtype)_t")){$entries" *
        "s3:buss1:ps12:terminal_map[$(join(str.(terminals)))]}}" *
        "s20:terminal_conventions{s5:earth[]s7:neutral[]s5:phase[]}" *
        "s11:transformer{$(str(subtype)){s1:t{$hashed}}}}"
end

function cf_has_negative_zero(x)
    x isa AbstractDict && return any(cf_has_negative_zero, values(x))
    x isa AbstractVector && return any(cf_has_negative_zero, x)
    return x isa AbstractFloat && iszero(x) && signbit(x)
end

@testset "case fingerprint" begin
    fp = BMOPFTools.case_sha256

    @testset "equal content: in memory, hand-written JSON, and round trip" begin
        for (value, token) in [
                # Sign of zero, as a scalar, in arrays, and in Float32.
                (-0.0, "0"), (-0.0, "-0.0"), (0.0, "-0.0"), (-0.0f0, "0"),
                ([-0.0, 1.0], "[0, 1]"), (Any[Any[-0.0]], "[[0]]"),
                # One number type: integer, fraction and exponent spellings.
                (1, "1.0"), (1.0, "1"), (1.0, "1e0"), (big(1), "1"), (0x01, "1"),
                ([1.0, 2.0], "[1, 2]"), ([1, 2], "[1.0, 2.0]"),
                # Range ends and shortest round-trip decimals of Float64.
                (0.1 + 0.2, "0.30000000000000004"), (1e22, "1e22"),
                (floatmax(Float64), "1.7976931348623157e308"), (5e-324, "5e-324"),
                (typemax(Int64), "9223372036854775807"),
                (typemax(UInt64), "18446744073709551615"),
                # Other real types are stored as decimals.
                (0.1f0, "0.1"), (Float16(0.1), "0.1"), (big"0.1", "0.1"), (1 // 4, "0.25"),
                # null, strings and literals.
                (nothing, "null"), (missing, "null"), (Any[nothing, missing], "[null, null]"),
                (:WYE, "\"WYE\""), ('a', "\"a\""), (SubString("abc", 1:2), "\"ab\""),
                ("é\"\\\n", "\"\\u00e9\\\"\\\\\\n\""), (true, "true"),
                # Containers: key types and order do not count; a matrix is
                # stored as its column-major elements.
                (Dict(:a => 1, :b => 2), "{\"b\": 2, \"a\": 1}"), (Dict(2 => 1), "{\"2\": 1}"),
                ((a=1, b=-0.0), "{\"a\": 1, \"b\": 0}"), ("a" => 1, "{\"a\": 1}"),
                ((1, 2.0), "[1, 2]"), (1:3, "[1, 2, 3]"), (Set([1.0]), "[1]"),
                ([1.0 2.0; 3.0 4.0], "[1, 3, 2, 4]"),
            ]
            net = cf_memory(value)
            @testset "$(repr(value)) as $token" begin
                @test fp(net) == fp(cf_parsed(token))
                @test fp(cf_reload(net)) == fp(net)
            end
        end
        # A set is stored in its iteration order, so only the round trip is
        # checked. Ten elements: a copied set often iterates in another order.
        for k in 1:20
            net = cf_memory(Set("element_$(k)_$i" for i in 1:10))
            @test fp(cf_reload(net)) == fp(net)
        end
        # BigFloat values outside the Float64 range round to 0 when stored, or
        # hash as Inf; neither may throw after a solve.
        @test fp(cf_memory(big"1e-400")) == fp(cf_parsed("0"))
        @test fp(cf_memory(big"1e400")) == fp(cf_memory(Inf))
        # Date-times: the stored text is the writer's choice, so only the
        # round trip is checked.
        for value in (Dates.Date(2026, 1, 2), Dates.DateTime(2026, 1, 2))
            @test fp(cf_reload(cf_memory(value))) == fp(cf_memory(value))
        end
    end

    @testset "different content" begin
        hashes = [fp(cf_parsed(token)) for token in (nothing, "null", "0", "false", "\"0\"",
            "\"\"", "[]", "{}", "[0]", "[[0]]", "1", "-1", "true", "\"1\"", "[1, 2]", "[2, 1]",
            "1.0000000000000002", "5e-324", "{\"a\": 1}", "{\"a\": 2}")]
        @test allunique(hashes)
        # Not legal in a stored case: the writer refuses them, and the
        # fingerprint does not confuse them with each other or with null.
        for value in (NaN, Inf, -Inf)
            @test_throws Exception write_bmopf(cf_memory(value), IOBuffer())
        end
        @test allunique([fp(cf_memory(v)) for v in (NaN, Inf, -Inf, nothing, 0.0)])
        # Two keys that are one JSON key: which value is stored is undefined.
        @test_throws "written as \"a\"" fp(cf_memory(Dict{Any,Any}(:a => 1, "a" => 2)))
    end

    @testset "legacy fields and terminal names" begin
        # `v_rated` is the legacy name of a capacitor's `v_nom`.
        legacy = cf_parsed(nothing)
        legacy["capacitor"] = Dict{String,Any}("c" => Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["1", "n"], "v_rated" => 230.0))
        current = deepcopy(legacy)
        current["capacitor"]["c"]["v_nom"] = pop!(current["capacitor"]["c"], "v_rated")
        before = deepcopy(legacy)
        @test fp(legacy) == fp(current) == fp(cf_reload(legacy))
        @test legacy == before      # the caller's dict is not normalized
        # A legacy field in a narrow float: `r_series` is moved to a winding
        # by the parser, which must read the stored decimal.
        lumped(x) = (net = cf_parsed(nothing); net["transformer"] = Dict{String,Any}(
            "wye_delta" => Dict{String,Any}("t" => Dict{String,Any}("r_series" => x))); net)
        @test fp(lumped(0.1f0)) == fp(lumped(0.1)) == fp(cf_reload(lumped(0.1f0)))
        # The parser turns `no_load_shunt` into a shunt matrix, b times a
        # coil incidence with zero entries; b < 0 gives them a negative sign.
        core = parse_bmopf("""{"bus":{"p":{"terminal_names":["1","2","3","n"]},
            "s":{"terminal_names":["1","2","3"]}},"transformer":{"wye_delta":{"t":{
            "bus_from":"p","bus_to":"s","terminal_map_from":["1","2","3","n"],
            "terminal_map_to":["1","2","3"]}}}}"""; from_string=true)
        core["transformer"]["wye_delta"]["t"]["no_load_shunt"] =
            Dict{String,Any}("winding" => 1, "g" => 1e-5, "b" => -1e-5)
        stored = cf_reload(core)
        @test haskey(stored, "shunt")
        @test fp(core) == fp(stored) == fp(cf_reload(stored))
        # Numeric terminals in a file mean 1, 2, 3 and neutral.
        numeric(names) = """{"bus":{"b":{"terminal_names":$names}}}"""
        parsed = parse_bmopf(numeric("[1,2,3,4]"); from_string=true)
        @test fp(parsed) == fp(parse_bmopf(numeric("""["1","2","3","n"]"""); from_string=true))
        @test fp(cf_reload(parsed)) == fp(parsed)
        # The documented exception: written without parsing, the dict loses its
        # neutral, so the stored case is another one and must not bind.
        raw = Dict{String,Any}("bus" => Dict{String,Any}(
            "b" => Dict{String,Any}("terminal_names" => Any[1, 2, 3, 4])))
        @test fp(raw) == fp(parsed)
        @test isempty(cf_reload(raw)["terminal_conventions"]["neutral"])
        @test fp(cf_reload(raw)) != fp(raw)
    end

    @testset "neutral_terminal counts only where it is not derived" begin
        # "n" is the neutral by name; "1" as neutral is another circuit.
        bus(net) = net["bus"]["b"]
        plain, derived, other, none = (cf_parsed(nothing) for _ in 1:4)
        bus(derived)["neutral_terminal"] = "n"
        bus(other)["neutral_terminal"] = "1"
        bus(none)["neutral_terminal"] = nothing     # declares no neutral
        @test fp(derived) == fp(plain)
        @test allunique(fp.((plain, other, none)))
        # With declared roles the parser stamps the field itself.
        declared = cf_reload(plain)
        @test bus(declared)["neutral_terminal"] == "n"
        @test fp(declared) == fp(plain)
    end

    @testset "the hashed text belongs to the method string" begin
        # The text of this case, written out by hand from the rules at the top
        # of `case_fingerprint.jl`. If it changes, the method string must too.
        text = "{s4:basen0.0;s4:names1:xs20:terminal_conventions" *
               "{s5:earth[]s7:neutral[]s5:phase[]}}"
        @test BMOPFTools._CASE_FINGERPRINT_METHOD == "BMOPFTools.case_sha256/3"
        @test fp(Dict{String,Any}("name" => "x", "base" => -0.0,
            "meta" => Dict{String,Any}("title" => "t"))) == bytes2hex(sha256(text))
        # The hash is taken after the parser's normalizations, so an edit to one
        # of them changes the fingerprints of stored results without an edit to
        # `case_fingerprint.jl`. If one of these fails, do not only update the
        # text: raise the number in `_CASE_FINGERPRINT_METHOD` (see "Case
        # fingerprint method" in docs/src/dev/versioning.md).
        roles = "s20:terminal_conventions{s5:earth[]s7:neutral[]s5:phase[]}"
        shunt = "{s5:B_1_1n-0.5;s5:B_1_2n0.5;s5:B_2_1n0.5;s5:B_2_2n-0.5;" *
                "s5:G_1_1n0.25;s5:G_1_2n-0.25;s5:G_2_1n-0.25;s5:G_2_2n0.25;" *
                "s3:buss1:ps12:terminal_map[s1:1s1:n]}"
        for (token, text) in [
                # Capacitor `v_rated` is renamed to `v_nom`.
                "{\"capacitor\":{\"c\":{\"v_rated\":230}}}" =>
                    "{s9:capacitor{s1:c{s5:v_nomn230.0;}}$roles}",
                # Lumped leakage goes to the wye winding: `to` for Dy, `from` for Yd.
                "{\"transformer\":{\"delta_wye\":{\"t\":{\"r_series\":0.5}}}}" =>
                    "{$(roles)s11:transformer{s9:delta_wye{s1:t{" *
                    "s13:r_series_fromn0.0;s11:r_series_ton0.5;}}}}",
                "{\"transformer\":{\"wye_delta\":{\"t\":{\"r_series\":0.5}}}}" =>
                    "{$(roles)s11:transformer{s9:wye_delta{s1:t{" *
                    "s13:r_series_fromn0.5;s11:r_series_ton0.0;}}}}",
                # g + jb across the coil from terminal 1 to n becomes a shunt.
                "{\"transformer\":{\"single_phase\":{\"t\":{\"bus_from\":\"p\"," *
                "\"terminal_map_from\":[\"1\",\"n\"]," *
                "\"no_load_shunt\":{\"winding\":1,\"g\":0.25,\"b\":-0.5}}}}}" =>
                    "{s5:shunt{s27:powerio_core_single_phase_t$shunt}$(roles)" *
                    "s11:transformer{s12:single_phase{s1:t{" *
                    "s8:bus_froms1:ps17:terminal_map_from[s1:1s1:n]}}}}",
                # Load models are written in lower case.
                "{\"load\":{\"l\":{\"model\":\"ZIP\"}}}" =>
                    "{s4:load{s1:l{s5:models3:zip}}$roles}",
                # An unlimited `s_max` entry is `null` in the file and `Inf` as read.
                "{\"generator\":{\"g\":{\"s_max\":[5,null]}}}" =>
                    "{s9:generator{s1:g{s5:s_max[n5.0;nInf;]}}$roles}",
                # IBR `voltage_ref`, transformer `v_ref_*`, and a winding's
                # `v_ref` and `connection` are renamed. A unit `tap_ratio` of
                # a winding is removed, another one is kept.
                "{\"ibr\":{\"i\":{\"voltage_ref\":\"x\"}}}" =>
                    "{s3:ibr{s1:i{s19:voltage_aggregations1:x}}$roles}",
                "{\"transformer\":{\"single_phase\":{\"t\":{\"v_ref_from\":2,\"v_ref_to\":1}}}}" =>
                    "{$(roles)s11:transformer{s12:single_phase{s1:t{" *
                    "s10:v_nom_fromn2.0;s8:v_nom_ton1.0;}}}}",
                "{\"transformer\":{\"n_winding\":{\"t\":{\"windings\":[" *
                "{\"v_ref\":2,\"connection\":\"WYE\",\"tap_ratio\":1},{\"tap_ratio\":1.5}]}}}}" =>
                    "{$(roles)s11:transformer{s9:n_winding{s1:t{s8:windings[" *
                    "{s13:configurations3:WYEs5:v_nomn2.0;}{s9:tap_ration1.5;}]}}}}",
                # Transformer data under `extras`: a complete record, and a field.
                "{\"extras\":{\"transformer\":{\"open_delta_regulator\":{\"t\":{\"v_nom_from\":1}}}}}" =>
                    "{s6:extras{}$(roles)s11:transformer{s20:open_delta_regulator{" *
                    "s1:t{s10:v_nom_fromn1.0;}}}}",
                "{\"transformer\":{\"single_phase\":{\"t\":{}}}," *
                "\"extras\":{\"transformer\":{\"single_phase\":{\"t\":{\"tap\":1.5}}}}}" =>
                    "{s6:extras{}$(roles)s11:transformer{s12:single_phase{s1:t{" *
                    "s3:tapn1.5;}}}}",
                # Tables under `extras` move to the top level; `dc_line` is `dc_branch`.
                "{\"extras\":{" * join(("\"$t\":{\"x\":{}}" for t in ("ibr", "control_profile",
                    "dc_bus", "dc_line", "dc_load", "dc_source", "time_series")), ",") * "}}" =>
                    "{s15:control_profile{s1:x{}}s9:dc_branch{s1:x{}}s6:dc_bus{s1:x{}}" *
                    "s7:dc_load{s1:x{}}s9:dc_source{s1:x{}}s6:extras{}s3:ibr{s1:x{}}" *
                    "$(roles)s11:time_series{s1:x{}}}",
                # Terminals 1 to 4 are 1, 2, 3 and n; with any other number, all
                # keep their digits.
                "{\"bus\":{\"b\":{\"terminal_names\":[1,2,3,4]}},\"load\":{\"l\":{\"terminal_map\":[1,4]}}}" =>
                    "{s3:bus{s1:b{s14:terminal_names[s1:1s1:2s1:3s1:n]}}" *
                    "s4:load{s1:l{s12:terminal_map[s1:1s1:n]}}" *
                    "s20:terminal_conventions{s5:earth[]s7:neutral[s1:n]s5:phase[s1:1s1:2s1:3]}}",
                "{\"bus\":{\"b\":{\"terminal_names\":[4,5]}}}" =>
                    "{s3:bus{s1:b{s14:terminal_names[s1:4s1:5]}}" *
                    "s20:terminal_conventions{s5:earth[]s7:neutral[]s5:phase[s1:4s1:5]}}",
                # Core shunts by winding: 0.25 - 0.5j times the coil incidence
                # matrix, written out here, with the neutral moved last.
                core_shunt_case("wye_delta", "\"bus_to\":\"p\",\"terminal_map_to\":[\"1\",\"2\",\"3\"]", 2,
                    "s6:bus_tos1:ps15:terminal_map_to[s1:1s1:2s1:3]",
                    ["1", "2", "3"], [2 -1 -1; -1 2 -1; -1 -1 2]),
                core_shunt_case("wye_delta", "\"bus_from\":\"p\",\"terminal_map_from\":[\"1\",\"2\",\"3\",\"n\"]", 1,
                    "s8:bus_froms1:ps17:terminal_map_from[s1:1s1:2s1:3s1:n]",
                    ["1", "2", "3", "n"], [1 0 0 -1; 0 1 0 -1; 0 0 1 -1; -1 -1 -1 3]),
                core_shunt_case("center_tap", "\"bus_to\":\"p\",\"terminal_map_to\":[\"1\",\"n\",\"2\"]", 3,
                    "s6:bus_tos1:ps15:terminal_map_to[s1:1s1:ns1:2]",
                    ["1", "2", "n"], [0 0 0; 0 1 -1; 0 -1 1]),
                core_shunt_case("open_delta_regulator", "\"connection\":\"ABBC\"," *
                    "\"bus_from\":\"p\",\"terminal_map_from\":[\"1\",\"2\",\"3\"]", 1,
                    "s8:bus_froms1:ps10:connections4:ABBC" *
                    "s17:terminal_map_from[s1:1s1:2s1:3]",
                    ["1", "2", "3"], [1 -1 0; -1 2 -1; 0 -1 1]),
                core_shunt_case("n_winding", "\"windings\":[{\"bus\":\"p\"," *
                    "\"terminal_map\":[\"a\",\"b\",\"n\"]}]", 1,
                    "s8:windings[{s3:buss1:ps12:terminal_map[s1:as1:bs1:n]}]",
                    ["a", "b", "n"], [1 0 -1; 0 1 -1; -1 -1 2]),
                core_shunt_case("n_winding", "\"windings\":[{\"bus\":\"p\"," *
                    "\"configuration\":\"DELTA\",\"terminal_map\":[\"a\",\"b\",\"c\"]}]", 1,
                    "s8:windings[{s3:buss1:ps13:configurations5:DELTA" *
                    "s12:terminal_map[s1:as1:bs1:c]}]",
                    ["a", "b", "c"], [2 -1 -1; -1 2 -1; -1 -1 2]),
            ]
            raw = JSON3.read(token, Dict{String,Any})
            @test fp(raw) == fp(parse_bmopf(token; from_string=true)) == bytes2hex(sha256(text))
        end
    end

    @testset "every single-field change of a case changes the fingerprint" begin
        path = joinpath(@__DIR__, "data", "case_development", "feeder.json")
        net = parse_bmopf(path)
        # Blocks and fields that are derived or not case content.
        skip = ("meta", "_meta", "terminal_conventions", "neutral_terminal")
        hashes = [fp(net)]
        probe!(container, key, value) = (saved = container[key]; container[key] = value;
                                         push!(hashes, fp(net)); container[key] = saved)
        changed(x::Bool) = !x
        changed(x::Integer) = x + 1
        changed(x::AbstractFloat) = nextfloat(x)
        changed(x::AbstractString) = x * "_"
        walk(x) = nothing
        function walk(x::Union{AbstractDict,AbstractVector})
            for key in (x isa AbstractDict ? sort!(collect(keys(x))) : collect(eachindex(x)))
                key in skip && continue
                value = x[key]
                value isa Union{Bool,Real,AbstractString} && probe!(x, key, changed(value))
                probe!(x, key, nothing)
                if x isa AbstractDict
                    delete!(x, key); push!(hashes, fp(net)); x[key] = value
                end
                walk(value)
            end
        end
        walk(net)
        @test fp(net) == first(hashes)          # every change was undone
        @test length(hashes) > 300
        @test allunique(hashes)
    end

    @testset "time-series snapshots" begin
        net = cf_parsed(nothing)
        net["time_series"] = Dict{String,Any}("profile" =>
            Dict{String,Any}("values" => [1.0, 0.7, -0.0]))
        net["load"]["ld"]["time_series"] = Dict{String,Any}("p_nom" => "profile")
        net["load"]["ld"]["p_nom"] = [1000.1]
        @test is_timeseries(net)
        stored = cf_reload(net)
        snapshots = [fp(get_snapshot(net, t)) for t in 1:3]
        @test snapshots == [fp(get_snapshot(stored, t)) for t in 1:3]
        @test allunique(snapshots)
        # A snapshot is a case of its own, with the series applied: at t = 1
        # the factor is 1, at t = 3 the load is zero.
        plain(p) = (n = cf_parsed(nothing); n["load"]["ld"]["p_nom"] = [p]; fp(n))
        @test snapshots[[1, 3]] == [plain(1000.1), plain(0)]
        @test fp(net) == fp(stored)
    end

    @testset "every pf_comparison deck" begin
        dir = joinpath(@__DIR__, "data", "pf_comparison")
        decks = filter(endswith(".dss"), readdir(dir))
        @test !isempty(decks)
        n_negative_zero = 0
        for deck in decks
            net = cf_from_dss(joinpath(dir, deck))
            n_negative_zero += cf_has_negative_zero(
                Dict(k => v for (k, v) in net if k != "_meta"))
            stored = cf_reload(net)
            @testset "$deck" begin
                @test fp(stored) == fp(net)
                @test fp(cf_reload(stored)) == fp(net)
            end
        end
        # The decks do contain what this property is about.
        @test n_negative_zero > 0
    end

    # `claimed-solved-method-2.sol.json` was written by the package version
    # that used method /2 (see the README beside it), not by the code here.
    old, new = BMOPFTools._CASE_FINGERPRINT_METHOD_2, BMOPFTools._CASE_FINGERPRINT_METHOD
    names_both(f) = try
        f(); false
    catch err
        err isa ArgumentError && occursin(old, err.msg) && occursin(new, err.msg)
    end
    binding(report) = report.results[:verdict]["case_binding"]

    @testset "a file of method /2 is checked under that method" begin
        path = joinpath(@__DIR__, "data", "solution_exchange", "claimed-solved-method-2.sol.json")
        case = parse_bmopf(joinpath(@__DIR__, "fixtures", "negative",
            "claimed-feasible-invalid-solution", "network.json"))
        result = read_solution(path; case)
        @test result["provenance"]["case_hash_method"] == old
        report = profile_solution(case, result)
        @test binding(report)["status"] == "matched"
        @test occursin(old, binding(report)["reason"])
        @test binding(report)["recorded_hash_method"] == old
        @test isdisjoint(("W.SOL.CASE_UNCONFIRMED", "W.SOL.CASE_MISMATCH"), sx_codes(report))
        # Rebinding writes the current method, for the bound of the solve too.
        recorded = result["provenance"]["case_sha256"]
        result["global_bound"] = Dict{String,Any}("status" => "bounded", "rigor" => "estimate",
            "lower_bound" => 0.0, "case_sha256" => recorded)
        gb_check(r) = profile_solution(case, r).results[:verdict]["optimality"][
            "global_bound"]["reader_checks"]["case_identity"]
        @test gb_check(result) == "passed"
        doc = solution_document(result; case)
        @test doc["case"]["hash_method"] == new
        @test doc["case"]["sha256"] == doc["evidence"]["global_bound"]["case_sha256"] == fp(case)
        @test result["global_bound"]["case_sha256"] == recorded     # input not changed
        # Without the case the record is kept as it is.
        @test solution_document(result)["case"]["hash_method"] == old

        # Another case: not confirmed, said by a Finding, and refused by the readers.
        other = deepcopy(case)
        other["bus"]["study_bus"]["v_max"] = other["bus"]["study_bus"]["v_max"] .* 1.0000001
        report = profile_solution(other, result)
        @test binding(report)["status"] == "unbound"
        @test occursin(old, binding(report)["reason"]) && occursin(new, binding(report)["reason"])
        @test "W.SOL.CASE_UNCONFIRMED" in sx_codes(report)
        @test !("W.SOL.CASE_MISMATCH" in sx_codes(report))
        @test report.results[:verdict]["optimality"]["global_bound"]["reader_checks"][
            "case_identity"] == "missing"
        @test names_both(() -> read_solution(path; case=other))
        @test names_both(() -> solution_document(result; case=other))
        # The JSON response carries the Finding and conforms to its schema.
        response = execute_solution_verification(other, path)
        @test "W.SOL.CASE_UNCONFIRMED" in [f["code"] for f in response["result"]["findings"]]
        schema = JSONSchema.Schema(JSON3.read(read(joinpath(pkgdir(BMOPFTools),
            "schemas", "execution-response.schema.json"), String)))
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(response))) === nothing
    end

    @testset "method /2 and negative zero" begin
        # The /2 text of this case by hand: the sign of zero is hashed.
        text = "{s4:basen-0.0;s20:terminal_conventions{s5:earth[]s7:neutral[]s5:phase[]}}"
        @test BMOPFTools._case_sha256_2(Dict{String,Any}("base" => -0.0)) ==
              bytes2hex(sha256(text))
        net = sx_net()
        net["linecode"]["lc"]["B_from_1_1"] = -0.0
        file = replace(sx_minimal_text(net), new => old, fp(net) => BMOPFTools._case_sha256_2(net))
        result = read_solution(file; from_string=true, case=net)
        @test binding(profile_solution(net, result))["status"] == "matched"
        # The same case after a round trip is the same case; /2 cannot tell.
        stored = cf_reload(net)
        report = profile_solution(stored, result)
        @test binding(report)["status"] == "unbound"
        @test "W.SOL.CASE_UNCONFIRMED" in sx_codes(report)
        @test !("W.SOL.CASE_MISMATCH" in sx_codes(report))
        # The documented gap: /2 does not see an overriding neutral.
        gap = deepcopy(net); gap["bus"]["load"]["neutral_terminal"] = "1"
        @test read_solution(file; from_string=true, case=gap) isa Dict
        @test fp(gap) != fp(net)
    end

    @testset "an unknown or missing method cannot be confirmed" begin
        net = sx_net()
        for method in ("BMOPFTools.case_sha256/99", nothing)
            result = read_solution(sx_minimal_text(net); from_string=true)
            # The hash is right, and still not compared.
            method === nothing ? delete!(result["provenance"], "case_hash_method") :
                (result["provenance"]["case_hash_method"] = method)
            result["global_bound"] = Dict{String,Any}("status" => "bounded",
                "lower_bound" => 0.0, "case_sha256" => fp(net))
            report = profile_solution(net, result)
            @test binding(report)["status"] == "unbound"
            @test "W.SOL.CASE_UNCONFIRMED" in sx_codes(report)
            # The binding and the bound's case identity agree.
            gb = report.results[:verdict]["optimality"]["global_bound"]
            @test gb["reader_checks"]["case_identity"] == "missing"
            @test gb["outcome"] == "rejected"
            @test_throws(method === nothing ? "no method is recorded" : method,
                         solution_document(result; case=net))
        end
    end

    if _HAS_JUMP_IPOPT
        @testset "a case that cannot be hashed is refused before the solve" begin
            net = sx_net()
            net["note"] = Dict{Any,Any}(:a => 1, "a" => 2)
            solves = Ref(0)
            hook = (_, _) -> (solves[] += 1)
            @test_throws "written as \"a\"" solve_opf(net; optimizer=Ipopt.Optimizer,
                                                     solution_hook! = hook)
            @test solves[] == 0
        end

        @testset "solve, store case and solution, reload, bind" begin
            path = joinpath(@__DIR__, "data", "pf_comparison", "pf_dy_xfmr.dss")
            net = cf_from_dss(path)
            @test cf_has_negative_zero(net["shunt"])
            result = solve_pf(net; optimizer=Ipopt.Optimizer,
                              solver_options=collect(SOLVER_TIGHT))
            @test result["termination_status"] in SOLVED_STATUSES
            mktempdir() do dir
                case_path = joinpath(dir, "case.json"); sol = joinpath(dir, "case.sol.json")
                write_bmopf(net, case_path); write_solution(result, sol)
                stored = parse_bmopf(case_path)
                @test read_solution(sol; case=stored) isa Dict
                for r in (result, read_solution(sol))
                    report = profile_solution(stored, r)
                    @test report.results[:verdict]["case_binding"]["status"] == "matched"
                    @test !("W.SOL.CASE_MISMATCH" in sx_codes(report))
                end
                # A case with another load is still refused.
                other = deepcopy(stored)
                load = first(values(other["load"]))
                load["p_nom"] = load["p_nom"] .+ 1
                @test_throws ArgumentError read_solution(sol; case=other)
            end
        end
    end
end
