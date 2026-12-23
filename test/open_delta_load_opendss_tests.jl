# Two-phase delta (open-delta) loads through from_dss, solve_pf and to_dss, with
# OpenDSS as the oracle (issue #896). Requires opendss_oracle_helpers.jl
# and dss_load_models_opendss_tests.jl (spellings, power tolerance, node names),
# included by runtests.jl before this file.
include(joinpath(@__DIR__, "roundtrip_helpers.jl"))   # semantic_diff

_open_delta_power_W(res, id) = sum(_bmopf_load_power_W(res, k) for k in (id, id * "__coil2"))
_exported_power_W(id) = sum(_ods_load_power_W(k) for k in (id, id * "__coil2"))

function _write_exported(dir, net)
    text, _ = to_dss(net; allow_unverified_ratings=true)
    path = joinpath(dir, "exported.dss")
    write(path, text)
    return path
end

function _cmp_open_delta_powers(actual, expected)
    for (id, power) in expected
        @test real(actual(id)) ≈ real(power) rtol=LOAD_MODEL_POWER_RTOL
        @test imag(actual(id)) ≈ imag(power) rtol=LOAD_MODEL_POWER_RTOL
    end
end

@testset "Open-delta loads against OpenDSS through from_dss and to_dss" begin
    deck = joinpath(@__DIR__, "data", "opendss_load_models", "open_delta.dss")
    for (number, spelling) in _LOAD_MODEL_SPELLINGS, source_pu in (0.97, 1.07)
        @testset "load $spelling, source at $source_pu pu" begin
            mktempdir() do dir
                path = joinpath(dir, "case.dss")
                write(path, replace(read(deck, String),
                    "model=1 " => spelling * " ", "pu=0.97" => "pu=$source_pu"))
                volts = _ods_volts(path)
                powers = Dict(id => _ods_load_power_W(id) for id in ("abc", "cab", "ab0"))
                net = from_dss(path)
                res = solve_pf(net; optimizer=Ipopt.Optimizer)
                _cmp_volts(volts, _imported_node_volts(res); label="open delta, model $number: ")
                _cmp_open_delta_powers(id -> _open_delta_power_W(res, id), powers)

                exported = _write_exported(dir, net)
                _cmp_volts(volts, _ods_volts(exported); label="exported open delta: ")
                _cmp_open_delta_powers(_exported_power_W, powers)
                # Same loads after a full round trip, field by field.
                @test isempty(filter(d -> d.component_type === :load,
                    semantic_diff(net, from_dss(exported))))
            end
        end
    end
end

# An OpenDSS open-delta load has equal coil powers. With unequal ones, set on
# the imported case, exchanged or merged coils change the solution. The
# reference deck states the two coils as separate single-phase loads.
@testset "Open-delta coils with unequal powers through to_dss" begin
    deck = joinpath(@__DIR__, "data", "opendss_load_models", "open_delta.dss")
    mktempdir() do dir
        reference = joinpath(dir, "reference.dss")
        write(reference, replace(read(deck, String),
            r"New Load\.abc .*" => """
            New Load.first bus1=lb.1.2 phases=1 kv=0.4 kw=11 kvar=2 model=1 Vminpu=0.1 Vmaxpu=2
            New Load.second bus1=lb.2.3 phases=1 kv=0.4 kw=3 kvar=5 model=1 Vminpu=0.1 Vmaxpu=2"""))
        volts = _ods_volts(reference)
        net = from_dss(deck)
        function unequal(first_coil, second_coil)
            out = deepcopy(net)
            for (id, (p, q)) in ("abc" => first_coil, "abc__coil2" => second_coil)
                out["load"][id]["p_nom"] = [p]; out["load"][id]["q_nom"] = [q]
            end
            return out
        end
        compare(case) = begin
            res = solve_pf(case; optimizer=Ipopt.Optimizer)
            _cmp_volts(volts, _imported_node_volts(res); label="unequal coils: ")
            _cmp_volts(volts, _ods_volts(_write_exported(dir, case)); label="exported unequal coils: ")
        end
        case = unequal((11e3, 2e3), (3e3, 5e3))
        compare(case)
        @test isempty(filter(d -> d.component_type === :load,
            semantic_diff(case, from_dss(_write_exported(dir, case)))))

        @testset "exchanged and merged coils are rejected" begin
            exchanged = unequal((3e3, 5e3), (11e3, 2e3))
            merged = unequal((7e3, 3.5e3), (7e3, 3.5e3))
            for wrong in (exchanged, merged)
                res = solve_pf(wrong; optimizer=Ipopt.Optimizer)
                @test _oracle_rejects(() -> _cmp_volts(volts, _imported_node_volts(res)))
                @test _oracle_rejects(() -> _cmp_volts(volts, _ods_volts(_write_exported(dir, wrong))))
            end
        end
    end
end

# The reading that a three-terminal DELTA record invites: a third coil from the
# last terminal back to the first.
@testset "a third coil is rejected for an open-delta load" begin
    deck = joinpath(@__DIR__, "data", "opendss_load_models", "open_delta.dss")
    volts = _ods_volts(deck)
    closed = from_dss(deck)
    load = closed["load"]["abc"]
    delete!(closed["load"], "abc__coil2")
    load["configuration"] = "DELTA"; load["terminal_map"] = ["a", "b", "c"]
    for (field, total) in ("p_nom" => 14e3, "q_nom" => 6e3)
        load[field] = fill(total / 3, 3)
    end
    load["v_nom"] = fill(400.0, 3)
    res = solve_pf(closed; optimizer=Ipopt.Optimizer)
    @test _oracle_rejects(() -> _cmp_volts(volts, _imported_node_volts(res)))
end

# OpenDSS keeps a load on the law of its model only between Vminpu and Vmaxpu
# (0.95 and 1.05 by default). A coil to ground or neutral sees 1/√3 of the
# phase-to-phase kV and is outside that band; the import reports it. Where it
# reports nothing, the case agrees with OpenDSS; where it reports a coil, the
# case does not.
@testset "Coils outside the voltage band are reported" begin
    deck = joinpath(@__DIR__, "data", "opendss_load_models", "open_delta.dss")
    outside(ids...) = collect(ids)
    default = "Vminpu=0.1 Vmaxpu=2" => ""
    for (bus, spelling, band, reported) in (
            ("lb.1.2.3", "model=1", default, outside()),
            ("lb.1.2", "model=1", default, outside("abc__coil2")),
            ("lb.1.2.4", "model=1", default, outside("abc__coil2")),
            ("lb.2.0.3", "model=1", default, outside("abc", "abc__coil2")),
            ("lb.1.2", "model=5", default, outside("abc__coil2")),
            ("lb.1.2", "model=2", default, outside()),
            ("lb.1.2", "model=1", "Vminpu=0.1" => "Vminpu=0.6", outside("abc__coil2")),
            ("lb.1.2", "model=1", "Vminpu=0.1" => "Vminpu=0.5", outside()),
            ("lb.1.2", "model=1", "Vminpu=0.1" => "Vminpu=0.1 Vlowpu=0.6", outside("abc__coil2")))
        @testset "$bus $spelling, $(band.second)" begin
            mktempdir() do dir
                path = joinpath(dir, "case.dss")
                text = replace(read(deck, String), "pu=0.97" => "pu=1.0",
                    r"New Load\.(cab|ab0) .*" => "")
                @assert occursin(band.first, text)
                write(path, replace(text, "lb.1.2.3 phases=2" => "$bus phases=2",
                    "model=1 " => "$spelling ", band))
                volts = _ods_volts(path)
                findings = BMOPFTools.Finding[]
                net = from_dss(path; findings)
                res = solve_pf(net; optimizer=Ipopt.Optimizer)
                found = filter(f -> f.code == "W.PROV.DSS_COIL_OUTSIDE_VOLTAGE_BAND", findings)
                if isempty(reported)
                    @test isempty(found)
                    _cmp_volts(volts, _imported_node_volts(res); label="inside the band: ")
                else
                    detail = only(found).detail
                    @test [c["load"] for c in detail["outside_voltage_band"]] == reported
                    @test all(c -> isapprox(c["ratio"], 1 / sqrt(3); rtol=RTOL_IDENTITY),
                              detail["outside_voltage_band"])
                    @test isempty(detail["unassessed_voltage_band"])
                    @test _oracle_rejects(() -> _cmp_volts(volts, _imported_node_volts(res)))
                end
            end
        end
    end
end
