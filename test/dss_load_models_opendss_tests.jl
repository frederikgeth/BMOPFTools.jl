# Voltage dependence of the OpenDSS load models that `from_dss` imports, with
# OpenDSS as the oracle. The deck puts every load well off its nominal voltage,
# where two load models that agree at nominal voltage draw different power.
# Requires opendss_oracle_helpers.jl (included by runtests.jl before this file).

# Each load model as the deck spells it. A ZIPV array of six has no cutoff.
const _LOAD_MODEL_SPELLINGS = [
    1 => "model=1", 2 => "model=2", 3 => "model=3",
    4 => "model=4 CVRwatts=0.8 CVRvars=3",
    5 => "model=5", 6 => "model=6", 7 => "model=7",
    8 => "model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3 0)",
    8 => "model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3)"]

"""
Relative tolerance on the active and reactive power of a load against OpenDSS.
A voltage error of ORACLE_PF_RTOL changes a power that follows |v|^3, the
steepest law in the deck, by three times as much.
"""
const LOAD_MODEL_POWER_RTOL = 3 * ORACLE_PF_RTOL

"""
A ZIPV load at 0.6 pu with a cutoff of 0.8 pu. OpenDSS switches such a load off
through a smooth step at the cutoff, so its power is small below the cutoff
rather than zero by construction: at most this fraction of its nominal power
counts as disconnected. The imported
load has no cutoff and draws at least the constant-power fraction of its ZIPV
array, which is 0.5.
"""
const ZIPV_DISCONNECTED_FRACTION = 0.01
const ZIPV_CONSTANT_POWER_FRACTION = 0.5

function _write_load_model_deck(dir, deck, spelling, source_pu)
    path = joinpath(dir, "case.dss")
    write(path, replace(read(deck, String),
        "model=7 " => spelling * " ", "pu=0.97" => "pu=$source_pu"))
    return path
end

_ods_load_power_W(id) = (OpenDSSDirect.Circuit.SetActiveElement("Load.$id");
    1000 * sum(OpenDSSDirect.CktElement.Powers()))

_bmopf_load_power_W(res, id) =
    sum(complex(t["pd"], t["qd"]) for t in values(res["load"][id]))

# `from_dss` names OpenDSS nodes 1, 2, 3 and 4 of a bus a, b, c and n.
const _LOAD_MODEL_NODE = Dict("a" => "1", "b" => "2", "c" => "3")
function _imported_node_volts(res)
    volts = _result_node_volts(res)
    return Dict(join((bus, get(_LOAD_MODEL_NODE, t, t)), ".") => v
        for ((bus, t), v) in (split(name, ".") => v for (name, v) in volts))
end

# Per-unit coil voltages of every load, from the OpenDSS node voltages.
function _load_coil_voltages_pu(net, volts)
    node(t) = get(volts, "lb." * string(findfirst(==(t), ["a", "b", "c", "n"])), 0.0im)
    out = Float64[]
    for load in values(net["load"])
        tm = load["terminal_map"]
        pairs = load["configuration"] == "DELTA" ? collect(zip(tm, circshift(tm, -1))) :
                [(t, tm[end]) for t in tm[1:end-1]]
        append!(out, [abs(node(a) - node(b)) / v for ((a, b), v) in zip(pairs, load["v_nom"])])
    end
    return out
end

function _compare_load_powers(net, res, powers)
    for id in keys(net["load"])
        actual = _bmopf_load_power_W(res, id)
        @test real(actual) ≈ real(powers[id]) rtol=LOAD_MODEL_POWER_RTOL
        @test imag(actual) ≈ imag(powers[id]) rtol=LOAD_MODEL_POWER_RTOL
    end
end

@testset "OpenDSS load models off nominal voltage through from_dss" begin
    deck = joinpath(@__DIR__, "data", "opendss_load_models", "load_models.dss")
    for (number, spelling) in _LOAD_MODEL_SPELLINGS, source_pu in (0.97, 1.07)
        @testset "load $spelling, source at $source_pu pu" begin
            mktempdir() do dir
                path = _write_load_model_deck(dir, deck, spelling, source_pu)
                volts = _ods_volts(path)
                net = from_dss(path)
                powers = Dict(id => _ods_load_power_W(id) for id in keys(net["load"]))
                @test isempty(intersect(["model", "zipv"],
                    net["_meta"]["powerio_source_mapping"]["unmapped_fields"]))
                @test Set(keys(powers)) == Set(["wye", "delta", "ln", "ll"])

                coils = _load_coil_voltages_pu(net, volts)
                @test length(coils) == 8
                @test source_pu < 1 ? all(<(0.97), coils) : all(>(1.03), coils)

                res = solve_pf(net; optimizer=Ipopt.Optimizer)
                _cmp_volts(volts, _imported_node_volts(res); label="load model $number: ")
                _compare_load_powers(net, res, powers)

                # The exported deck has the same solution in OpenDSS.
                text, _ = to_dss(net; allow_unverified_ratings=true)
                exported = joinpath(dir, "exported.dss")
                write(exported, text)
                exported_volts = _ods_volts(exported)
                @test all(isapprox(exported_volts[node], v; atol=ORACLE_PF_ATOL_V,
                    rtol=ORACLE_PF_RTOL) for (node, v) in volts)
                for (id, power) in powers
                    actual = _ods_load_power_W(id)
                    @test real(actual) ≈ real(power) rtol=LOAD_MODEL_POWER_RTOL
                    @test imag(actual) ≈ imag(power) rtol=LOAD_MODEL_POWER_RTOL
                end
            end
        end
    end

    # OpenDSS scales P with a load shape, and Q too except for models 6 and 7.
    # The shape's Q multipliers differ from its P multipliers in the second case.
    @testset "$spelling under a daily shape $shape" for
            spelling in ("model=1", "model=3", "model=6", "model=7"),
            shape in ("mult=(0.5 0.7)", "mult=(0.5 0.7) qmult=(0.25 0.3)")
        mktempdir() do dir
            path = _write_load_model_deck(dir, deck, spelling * " daily=s", 0.97)
            write(path, replace(read(path, String),
                "New Line.l " => "New LoadShape.s npts=2 interval=1 $shape\nNew Line.l "))
            net = from_dss(path)
            @test !("model" in net["_meta"]["powerio_source_mapping"]["unmapped_fields"])
            text, _ = to_dss(net; allow_unverified_ratings=true)
            exported = joinpath(dir, "exported.dss")
            write(exported, text)
            daily_powers(file) = begin
                _ods_volts(file)
                OpenDSSDirect.dss("Set mode=daily stepsize=1h number=1")
                map(1:2) do _
                    OpenDSSDirect.dss("Solve")
                    _ods_require_converged("a daily step of $(basename(file))")
                    Dict(id => _ods_load_power_W(id) for id in keys(net["load"]))
                end
            end
            source, returned = daily_powers(path), daily_powers(exported)
            if spelling in ("model=6", "model=7")
                # Control: the same comparison rejects a shape on Q.
                scaled = deepcopy(net)
                for load in values(scaled["load"])
                    load["time_series"]["q_nom"] = load["time_series"]["p_nom"]
                end
                scaled = get_snapshot(scaled, 1)
                res = solve_pf(scaled; optimizer=Ipopt.Optimizer)
                @test _oracle_rejects(() -> _compare_load_powers(scaled, res, source[1]))
            end
            for step in 1:2
                snapshot = get_snapshot(net, step)
                res = solve_pf(snapshot; optimizer=Ipopt.Optimizer)
                _compare_load_powers(snapshot, res, source[step])
                for (id, power) in source[step]
                    @test real(returned[step][id]) ≈ real(power) rtol=LOAD_MODEL_POWER_RTOL
                    @test imag(returned[step][id]) ≈ imag(power) rtol=LOAD_MODEL_POWER_RTOL
                end
            end
        end
    end

    @testset "constant power is rejected for load model 7" begin
        mktempdir() do dir
            path = _write_load_model_deck(dir, deck, "model=7", 0.97)
            _ods_volts(path)
            net = from_dss(path)
            powers = Dict(id => _ods_load_power_W(id) for id in keys(net["load"]))
            for load in values(net["load"])
                load["model"] = "constant_power"
            end
            res = solve_pf(net; optimizer=Ipopt.Optimizer)
            @test _oracle_rejects(() -> _compare_load_powers(net, res, powers))
        end
    end

    # The import has no counterpart for the ZIPV cutoff voltage, so the ledger
    # reports the load as unmapped.
    @testset "a ZIPV cutoff voltage drops the load in OpenDSS only" begin
        mktempdir() do dir
            path = _write_load_model_deck(dir, deck, "model=8 ZIPV=(0.2 0.3 0.5 0.6 0.1 0.3 0.8)", 0.6)
            _ods_volts(path)
            net = from_dss(path)
            res = solve_pf(net; optimizer=Ipopt.Optimizer)
            for (id, load) in net["load"]
                nominal = sum(load["p_nom"])
                @test abs(_ods_load_power_W(id)) < ZIPV_DISCONNECTED_FRACTION * nominal
                @test real(_bmopf_load_power_W(res, id)) > ZIPV_CONSTANT_POWER_FRACTION * nominal
            end
            mapping = net["_meta"]["powerio_source_mapping"]
            @test issubset(["model", "zipv"], mapping["blocking_unmapped_fields"])
        end
    end
end
