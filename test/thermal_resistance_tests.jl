# Thermal pass: conductor resistance recovered from the series-resistance matrix
# (#902). The expected size is the section the line is built from: its
# resistance is ρ/A, and the line-constants engine adds the earth return.

using Test
using BMOPFTools
using JSON3: JSON3
using LinearAlgebra: I

const _TR_RHO_CU = 1.7241e-8   # annealed copper at 20 °C, IEC 60028 [Ω·m]
const _TR_RHO_AL = 2.8264e-8   # aluminum at 20 °C, IEC 60889 [Ω·m]
const _TR_LAY = 1.02           # length of a stranded wire per length of conductor
const _TR_MILE = 1609.344

_tr_resistance(rho, mm2) = _TR_LAY * rho / (mm2 * 1e-6)

# A four-wire line of equal conductors at 9.2 to 10 m; `r_n` changes the neutral.
function _tr_line(r; f, model="modified_carson", n=4, mm2=100.0, r_n=r,
                  temperature=nothing, alpha=0.0)
    radius = 1.15 * sqrt(mm2 * 1e-6 / pi)
    wire(x) = Dict{String,Any}("kind" => "overhead", "r_ac" => x, "gmr" => 0.76radius,
                               "radius" => radius, "alpha_20" => alpha)
    at = [(-0.6, 10.0, "1", "p"), (0.0, 10.0, "2", "p"), (0.75, 10.0, "3", "p"),
          (0.2, 9.2, "n", "n")]
    geo = Dict{String,Any}("frequency" => f, "earth_model" => model,
        "conductors" => Any[Dict{String,Any}("wire_data" => w, "x" => x, "y" => y,
                                             "terminal" => t) for (x, y, t, w) in at[1:n]])
    temperature === nothing || (geo["temperature"] = temperature)
    net = parse_bmopf("""
    {"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "b1":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
         "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
     "line":{},"load":{}}"""; from_string=true)
    net["wire_data"] = Dict{String,Any}("p" => wire(r), "n" => wire(r_n))
    net["line_geometry"] = Dict{String,Any}("lc" => geo)
    compile_linecode(net, "lc")
    terminals = ["1", "2", "3", "n"][1:n]
    net["line"]["l1"] = Dict{String,Any}("bus_from" => "src", "bus_to" => "b1",
        "terminal_map_from" => terminals, "terminal_map_to" => terminals,
        "linecode" => "lc", "length" => 100.0)
    net
end

# The same matrices with no record of where they came from.
function _tr_strip!(net; frequency=nothing)
    for k in ("source", "derivation", "line_geometry")
        delete!(net["linecode"]["lc"], k)
    end
    delete!(net, "line_geometry"); delete!(net, "wire_data")
    frequency === nothing ||
        (get!(net, "meta", Dict{String,Any}())["frequency"] = frequency)
    net
end

function _tr_net(R, X=zero(R) + 1e-4I)
    net = _tr_line(1e-4; f=50.0, n=size(R, 1))
    lc = net["linecode"]["lc"] = Dict{String,Any}()
    for i in axes(R, 1), j in axes(R, 2)
        lc["R_series_$(i)_$(j)"] = R[i, j]; lc["X_series_$(i)_$(j)"] = X[i, j]
    end
    delete!(net, "line_geometry"); delete!(net, "wire_data")
    net
end

_tr_matrix(lc, n) = [complex(lc["R_series_$(i)_$(j)"], lc["X_series_$(i)_$(j)"])
                     for i in 1:n, j in 1:n]
_tr_recipe(min=:medium; kw...) =
    AugmentationRecipe(; apply_thermal=true, thermal_min_confidence=min, kw...)
_tr_recover(net) = BMOPFTools._thermal_conductor_resistance(net, net["linecode"]["lc"])
_tr_estimate(net) = net["meta"]["provenance"]["thermal_estimates"]["lc"]
_tr_unresolved(m) = filter(f -> f.code == "I.PROV.CONDUCTOR_RESISTANCE_UNRESOLVED",
                           m.edit_findings)
_tr_reason(m) = only(_tr_unresolved(m)).detail["by_linecode"]["lc"]["reason"]

@testset "Thermal pass: conductor resistance recovery" begin
    @testset "known section at $f Hz, $model" for f in (50.0, 60.0),
            model in ("modified_carson", "full_carson", "deri")
        for (rho, key) in ((_TR_RHO_CU, "copper_section_mm2"),
                           (_TR_RHO_AL, "aluminum_section_mm2")), mm2 in (50, 95, 150, 240)
            r = _tr_resistance(rho, mm2)
            # The neutral differs, so the classification is "distinct".
            r_n = 1.3r
            net = _tr_line(r; f, model, mm2, r_n)
            # What the same conductor gets from a matrix with no common return.
            bare, _ = augment_case(_tr_net([r 0 0 0; 0 r 0 0; 0 0 r 0; 0 0 0 r_n]);
                                   recipe=_tr_recipe(:low))
            for (case, basis) in ((net, "recorded_earth_return"),
                                  (_tr_strip!(deepcopy(net); frequency=f), "earth_return"),
                                  (_tr_strip!(deepcopy(net)), "earth_return"))
                out, m = augment_case(case; recipe=_tr_recipe())
                est = _tr_estimate(out)
                @test est["resistance_basis"] == basis
                @test est[key] == mm2
                @test out["linecode"]["lc"]["i_max"] == bare["linecode"]["lc"]["i_max"]
                @test allequal(out["linecode"]["lc"]["i_max"][1:3])
                @test isempty(_tr_unresolved(m))
            end
        end
    end

    @testset "reduced neutral section, $f Hz, $model" for f in (50.0, 60.0),
            model in ("modified_carson", "full_carson", "deri")
        # Sections as built; ampacities of their rows, 240, 50 and 185 mm².
        r = _tr_resistance(_TR_RHO_CU, 240)
        r_n = _tr_resistance(_TR_RHO_CU, 50)
        net = _tr_line(r; f, model, mm2=240.0, r_n)
        for case in (net, _tr_strip!(deepcopy(net); frequency=f), _tr_strip!(deepcopy(net)))
            out, m = augment_case(case; recipe=_tr_recipe())
            est = _tr_estimate(out)
            @test out["linecode"]["lc"]["i_max"] == [541.0, 541.0, 541.0, 170.0]
            @test est["copper_sections_mm2"] == [240, 240, 240, 50]
            @test isempty(est["conductors_limited_to_first_rating"])
            @test !est["equal_conductor_ratings_assumed"]
            @test est["conductor_rating_confidence"] == "heuristic"
            entry = only(filter(x -> x.component_id == "lc" && x.field == "i_max", m.entries))
            @test occursin("conductor 4:", entry.note) && occursin("50 mm² copper", entry.note)
        end
        over, _ = augment_case(net; recipe=_tr_recipe(; conductor_type=:overhead))
        @test over["linecode"]["lc"]["i_max"] == [600.0, 600.0, 600.0, 200.0]
        hint, _ = augment_case(net; recipe=_tr_recipe(; thermal_mode=:scale_only))
        @test !haskey(hint["linecode"]["lc"], "i_max")
        @test _tr_estimate(hint)["i_scale_A"] == [541.0, 541.0, 541.0, 170.0]
    end

    @testset "no conductor is rated above the first" begin
        # The small conductor listed first: its rating for all, as before #956.
        # The record gives the section each conductor is built with.
        small, big = _tr_resistance.(_TR_RHO_CU, (50, 240))
        out, m = augment_case(_tr_net([small 0 0; 0 big 0; 0 0 small]); recipe=_tr_recipe(:low))
        @test out["linecode"]["lc"]["i_max"] == fill(170.0, 3)
        est = _tr_estimate(out)
        @test est["copper_sections_mm2"] == [50, 240, 50]
        @test est["conductors_limited_to_first_rating"] == [2]
        note = only(filter(x -> x.component_id == "lc" && x.field == "i_max", m.entries)).note
        @test occursin("240 mm² copper", note)
        @test occursin("limited to the rating of conductor 1", note)
    end

    @testset "which conductors count as the same one" begin
        # The limit is 10 % of the mutual resistance, here the 50 Hz earth term
        # of 0.0493 mΩ/m. Without a mutual resistance any difference counts.
        r, e = _tr_resistance(_TR_RHO_CU, 240), pi^2 * 50 * 1e-7
        for (m, basis, difference, same) in (
                (e, "earth_return", 0.09e, true), (e, "earth_return", 0.11e, false),
                (0.0, "no_mutual_resistance", 0.09e, false))
            out, _ = augment_case(_tr_net([r+m m; m r+difference+m]); recipe=_tr_recipe(:low))
            est = _tr_estimate(out)
            @test est["resistance_basis"] == basis
            @test allequal(est["matched_resistances_20C_ohm_per_m"]) == same
        end
    end

    @testset "a neutral between or below the rows takes the smaller section" begin
        r = _tr_resistance(_TR_RHO_CU, 240)
        # 0.32 mΩ/m is 17 % below the 50 mm² row and 19 % above the 70 mm² row;
        # 6 mΩ/m lies above the 4 mm² row.
        for (r_n, underground, overhead) in ((0.32e-3, 170.0, 200.0), (6e-3, 34.0, 70.0))
            net = _tr_net([r 0; 0 r_n])
            for (type, amps, first) in ((:underground, underground, 541.0),
                                        (:overhead, overhead, 600.0))
                out, _ = augment_case(net; recipe=_tr_recipe(:low; conductor_type=type))
                @test out["linecode"]["lc"]["i_max"] == [first, amps]
            end
        end
    end

    @testset "conductors the matrix does not separate" begin
        # Four equal rows of a sequence-derived matrix, whatever the neutral is.
        r1, r0 = 0.30e-3, 0.95e-3
        s, m0 = (r0 + 2r1) / 3, (r0 - r1) / 3
        out, m = augment_case(_tr_net([i == j ? s : m0 for i in 1:4, j in 1:4]);
                              recipe=_tr_recipe(:low))
        est = _tr_estimate(out)
        @test allequal(out["linecode"]["lc"]["i_max"])
        @test est["equal_conductor_ratings_assumed"]
        @test est["conductor_rating_confidence"] == "low"
        @test any(x -> occursin("low confidence for conductors 2 to 4", x.note), m.entries)
    end

    @testset "recovered resistance is the conductor's" begin
        r = _tr_resistance(_TR_RHO_AL, 240)
        for f in (50.0, 60.0), n in 1:4
            q = _tr_recover(_tr_line(r; f, n))
            @test q.r ≈ r rtol=RTOL_IDENTITY
            @test q.common ≈ pi^2 * f * 1e-7 rtol=RTOL_IDENTITY   # ωμ₀/8, μ₀ = 4π×10⁻⁷
        end
    end

    @testset "no mutual resistance: self resistance unchanged" begin
        q = _tr_recover(_tr_net([0.396e-3 0 0; 0 0.396e-3 0; 0 0 0.396e-3]))
        @test (q.r, q.basis) == (0.396e-3, "no_mutual_resistance")
    end

    @testset "sequence-derived matrix: positive-sequence resistance" begin
        r1, r0 = 0.30e-3, 0.95e-3
        s, m = (r0 + 2r1) / 3, (r0 - r1) / 3
        net = _tr_net([s m m; m s m; m m s])
        q = _tr_recover(net)
        @test q.r ≈ r1 rtol=RTOL_IDENTITY
        @test (q.basis, q.cap) == ("uniform_mutual", :low)
        out, _ = augment_case(net; recipe=_tr_recipe(:low))
        @test _tr_estimate(out)["aluminum_section_mm2"] == 95   # table: 0.320 mΩ/m
    end

    @testset "stated frequency decides whether the mutual term is the earth's" begin
        net = _tr_strip!(_tr_line(_tr_resistance(_TR_RHO_CU, 95); f=50.0); frequency=60.0)
        q = _tr_recover(net)
        @test (q.basis, q.cap) == ("uniform_mutual", :low)
    end

    @testset "reduced neutral, $f Hz" for f in (50.0, 60.0)
        # An upper bound; at this overhead spacing the excess is below 3 %.
        excess_max = 0.03
        for mm2 in (50, 95, 240)
            r = _tr_resistance(_TR_RHO_CU, mm2)
            full = _tr_line(r; f, mm2)
            Z = BMOPFTools._kron_reduce(_tr_matrix(full["linecode"]["lc"], 4), [1, 2, 3])
            net = _tr_net(real.(Z), imag.(Z))
            q = _tr_recover(net)
            @test q.basis in ("uniform_mutual", "nonuniform_mutual")
            @test (q.cap, q.upper_bound) == (:low, true)
            @test r <= q.r <= (1 + excess_max) * r
            # Not rated by default, and reported; rated when asked for.
            out, m = augment_case(net; recipe=_tr_recipe())
            @test !haskey(out["linecode"]["lc"], "i_max")
            @test _tr_reason(m) == "unidentified_common_return"
            low, m_low = augment_case(net; recipe=_tr_recipe(:low))
            @test _tr_estimate(low)["copper_section_mm2"] == mm2
            @test _tr_estimate(low)["conductor_resistance_is_upper_bound"]
            @test isempty(_tr_unresolved(m_low))
            # A recorded neutral reduction is known, so it is rated by default.
            BMOPFTools._nk_mark_linecode!(net["linecode"]["lc"])
            rec, _ = augment_case(net; recipe=_tr_recipe())
            @test _tr_estimate(rec)["resistance_basis"] == "recorded_neutral_reduction"
            @test _tr_estimate(rec)["copper_section_mm2"] == mm2
        end
    end

    @testset "IEEE 13-node configurations 601 and 606 (published)" begin
        # Phase resistance matrices and conductor resistances [Ω/mile] of the
        # IEEE 13 Node Test Feeder, 60 Hz. 601 is overhead with a reduced
        # neutral (556.5 kcmil 26/7 ACSR, 0.1859); 606 is concentric-neutral
        # cable with reduced neutrals (250 kcmil, 0.410).
        R601 = [0.3465 0.1560 0.1580; 0.1560 0.3375 0.1535; 0.1580 0.1535 0.3414] ./ _TR_MILE
        R606 = [0.7982 0.3192 0.2849; 0.3192 0.7891 0.3192; 0.2849 0.3192 0.7982] ./ _TR_MILE
        printed = 1e-3    # the matrices are printed to 1e-4 Ω/mile
        q = _tr_recover(_tr_net(R601))
        @test q.basis == "nonuniform_mutual"
        @test q.r ≈ 0.1859 / _TR_MILE rtol=printed
        # The neutrals' losses count as the conductor's: the bound is loose.
        q = _tr_recover(_tr_net(R606))
        @test q.cap === :low && q.upper_bound
        @test 1.1 * 0.410 < q.r * _TR_MILE < 1.3 * 0.410
    end

    @testset "declined" begin
        e = pi^2 * 50 * 1e-7
        r = 0.32e-3
        one = _tr_net(fill(r, 1, 1))
        sign = _tr_net([r e -e; e r e; -e e r])
        unequal = _tr_net([r 3e 2e; 3e 1.5r 3e; 2e 3e r])
        negative = _tr_net([r 1.1r; 1.1r r])
        for (net, reason) in ((one, "one_conductor"), (sign, "mutual_sign"),
                              (unequal, "unequal_conductors"),
                              (negative, "nonpositive_difference"))
            out, m = augment_case(net; recipe=_tr_recipe(:low))
            @test !haskey(out["linecode"]["lc"], "i_max")
            @test _tr_reason(m) == reason
            f = only(_tr_unresolved(m))
            @test f.severity == BMOPFTools.INFO && f.detail["linecodes"] == ["lc"]
            @test any(x -> x.component_id == "lc" && x.new_value === nothing &&
                           occursin(reason, x.note), m.entries)
        end
    end

    @testset "recorded screen reduction stays an upper bound" begin
        net = _tr_line(_tr_resistance(_TR_RHO_CU, 95); f=50.0, n=3)
        net["linecode"]["lc"]["derivation"]["shields_reduced"] = ["cn:1", "cn:2", "cn:3"]
        q = _tr_recover(net)
        @test (q.basis, q.cap, q.upper_bound) == ("recorded_screen_reduction", :low, true)
    end

    @testset "temperature: corrected when recorded" begin
        r = _tr_resistance(_TR_RHO_CU, 185)
        net = _tr_line(r; f=50.0, mm2=185, r_n=1.3r, temperature=90.0, alpha=0.00393)
        hot, _ = augment_case(net; recipe=_tr_recipe())
        est = _tr_estimate(hot)
        @test est["temperature_corrected"] && est["temperature_C"] == 90.0
        @test est["matched_resistance_20C_ohm_per_m"] ≈ r rtol=RTOL_IDENTITY
        @test est["copper_section_mm2"] == 185
        # Unrecorded, the 90 °C resistance is matched as it is: one size smaller.
        cold, _ = augment_case(_tr_strip!(deepcopy(net)); recipe=_tr_recipe())
        @test !_tr_estimate(cold)["temperature_corrected"]
        @test _tr_estimate(cold)["copper_section_mm2"] == 150
        @test cold["linecode"]["lc"]["i_max"][1] < hot["linecode"]["lc"]["i_max"][1]
    end

    @testset "provenance and Finding survive serialization" begin
        r = _tr_resistance(_TR_RHO_AL, 240)
        out, m = augment_case(_tr_line(r; f=50.0, r_n=1.3r); recipe=_tr_recipe())
        est = _tr_estimate(out)
        @test est["frequency_Hz"] == 50.0
        @test occursin("standard not read", est["resistance_table"])
        @test occursin("conditions not stated", est["ampacity_table"])
        entry = only(filter(x -> x.component_id == "lc" && x.field == "i_max", m.entries))
        @test entry.confidence === :heuristic
        @test occursin("150 mm² copper", entry.note) && occursin("240 mm² aluminum", entry.note)
        # Deviation of the 240 mm² aluminum resistance from the 0.124 mΩ/m row.
        dev = round(100 * abs(1e3r - 0.124) / 0.124; digits=1)
        @test occursin("Δ=$(dev)%", entry.note)
        mktempdir() do dir
            path = joinpath(dir, "case.json")
            write_bmopf(out, path)
            @test _tr_estimate(parse_bmopf(path)) == est
        end
        _, m = augment_case(_tr_net(fill(3e-4, 1, 1)); recipe=_tr_recipe(:low))
        d = JSON3.read(JSON3.write(BMOPFTools.manifest_to_dict(m)))
        @test "I.PROV.CONDUCTOR_RESISTANCE_UNRESOLVED" in [f.code for f in d.edit_findings]
    end

    @testset "resistance table against resistivity" begin
        # A maximum resistance lies above ρ/A, by a margin that the standard
        # sets for lay, tolerance and compaction: at most 14 % here.
        margin_max = 0.14
        for (cu, al, mm2, _, _) in BMOPFTools._THERMAL_SIZE_TABLE
            @test 1 < cu * 1e-3 / (_TR_RHO_CU / (mm2 * 1e-6)) < 1 + margin_max
            al === nothing ||
                @test 1 < al * 1e-3 / (_TR_RHO_AL / (mm2 * 1e-6)) < 1 + margin_max
        end
    end
end
