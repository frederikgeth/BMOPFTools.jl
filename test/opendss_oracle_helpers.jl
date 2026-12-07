# Shared setup for the tests that compare against OpenDSS: the OpenDSS and
# BMOPFTools voltage readers, the node-by-node comparison, and the hand-built
# two-bus networks that mirror the decks under `data/pf_comparison/`.
#
# `runtests.jl` includes this file once, before the test files that use it
# (`powerflow_comparison_tests.jl`, `opf_review_opendss_tests.jl`). It holds no
# test sets, so the selective runner (`run_selected.jl`) treats it as setup
# and keeps it for any selection.

using OpenDSSDirect
using BMOPFTools
using Ipopt
using JSON3
import JuMP

include(joinpath(@__DIR__, "voltage_comparison.jl"))

const _PF_CMP_DIR = joinpath(@__DIR__, "data", "pf_comparison")

# ── Helpers ───────────────────────────────────────────────────────────────────

"""
    _ods_require_converged(context; controls=false)

Stop unless the OpenDSS solution just computed converged. A non-converged
iterate is not a reference solution, so every reader below calls this after it
loads or re-solves a circuit. With `controls=true` the control loop must also
have settled before its iteration limit: an InvControl that is still moving
when OpenDSS gives up leaves voltages and powers that satisfy no control law.
"""
function _ods_require_converged(context::AbstractString; controls::Bool=false)
    solution = OpenDSSDirect.Solution
    solution.Converged() || error(
        "OpenDSS did not converge on $context " *
        "($(solution.Iterations()) iterations); not a valid oracle")
    controls || return nothing
    solution.ControlIterations() < solution.MaxControlIterations() || error(
        "The OpenDSS control loop did not settle on $context " *
        "($(solution.ControlIterations()) control iterations, the limit); not a valid oracle")
    return nothing
end

"""
    _ods_node_voltages() -> Dict{String, ComplexF64}

The node voltages of the circuit OpenDSS has just solved, keyed by node name.
The two arrays OpenDSS returns are checked to have the same length.
"""
_ods_node_voltages() =
    node_voltages(OpenDSSDirect.Circuit.AllNodeNames(), OpenDSSDirect.Circuit.AllBusVolts())

"""
    _ods_volts(dss_path) -> Dict{String, ComplexF64}

Load and solve the DSS file with OpenDSS.  Returns a dict mapping every
non-earth node name (e.g. `"src.1"`, `"lb.4"`) to its complex voltage in V.
"""
function _ods_volts(dss_path::String)::Dict{String,ComplexF64}
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    _ods_require_converged(basename(dss_path))
    names = Circuit.AllNodeNames()
    volts = Circuit.AllBusVolts()
    return node_voltages(names, volts)
end

"""
    _ods_losses_W(dss_path) -> Float64

Load and solve the DSS file; return total circuit losses in watts.
"""
function _ods_losses_W(dss_path::String)::Float64
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    _ods_require_converged(basename(dss_path))
    return real(Circuit.Losses())
end

"""
    _ods_volts_loadmult(dss_path, mult) -> Dict{String, ComplexF64}

Like `_ods_volts` but re-solves with OpenDSS's global `LoadMult` scaling all
loads by `mult` (constant-P/Q is preserved by the case's `Vminpu=0 Vmaxpu=2`).
Used by the load-scaling sweep so the OpenDSS reference and the BMOPF net are
loaded identically.
"""
function _ods_volts_loadmult(dss_path::String, mult::Real)::Dict{String,ComplexF64}
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    OpenDSSDirect.dss("Set LoadMult=$mult")
    OpenDSSDirect.dss("Solve")
    _ods_require_converged("$(basename(dss_path)) at LoadMult=$mult")
    names = Circuit.AllNodeNames()
    volts = Circuit.AllBusVolts()
    return node_voltages(names, volts)
end

"""
    _ods_volts_angle(dss_path, deg) -> Dict{String, ComplexF64}

Like `_ods_volts` but re-solves with the slack `Vsource.source` rotated to base
angle `deg` (degrees). `New Circuit` creates `Vsource.source` whose `angle` is the
phase-1 base angle (the 3-phase source stays internally balanced), so this offsets
every source phase by `deg`. Used to validate the BMOPF (radians) ↔ OpenDSS
(degrees) source-angle convention.
"""
function _ods_volts_angle(dss_path::String, deg::Real)::Dict{String,ComplexF64}
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    OpenDSSDirect.dss("Edit Vsource.source angle=$deg")
    OpenDSSDirect.dss("Solve")
    _ods_require_converged("$(basename(dss_path)) at source angle $(deg)°")
    names = Circuit.AllNodeNames()
    volts = Circuit.AllBusVolts()
    return node_voltages(names, volts)
end

"""
    _reangle_source(net, dθ_rad) -> net

Deep-copy a BMOPF network and add `dθ_rad` (radians) to every `voltage_source`
terminal's `v_angle`, i.e. rotate the slack reference by `dθ_rad`. Neutral entries
carry `v_magnitude = 0`, so rotating their angle is harmless.
"""
function _reangle_source(net::Dict{String,Any}, dθ::Real)
    n = deepcopy(net)
    for (_, vs) in get(n, "voltage_source", Dict())
        haskey(vs, "v_angle") && (vs["v_angle"] = Float64.(vs["v_angle"]) .+ dθ)
    end
    return n
end

"""
    _scale_loads(net, mult) -> net

Deep-copy a BMOPF network and scale every load's `p_nom`/`q_nom` by `mult`,
mirroring OpenDSS `LoadMult` for the load-scaling sweep.
"""
function _scale_loads(net::Dict{String,Any}, mult::Real)
    n = deepcopy(net)
    for (_, ld) in get(n, "load", Dict())
        haskey(ld, "p_nom") && (ld["p_nom"] = Float64.(ld["p_nom"]) .* mult)
        haskey(ld, "q_nom") && (ld["q_nom"] = Float64.(ld["q_nom"]) .* mult)
    end
    return n
end

"""
    _result_node_volts(res) -> Dict{String, ComplexF64}

The bus voltages of a result as `"bus.node" => complex volts`, with the
neutral terminal `n` written as OpenDSS node 4. A bus that has both a terminal
`n` and a terminal `4` would give one name to two terminals, and is refused.
"""
_result_node_volts(res::AbstractDict) = collect_node_voltages(
    bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im * tv["vi"]
    for (bid, t_dict) in res["bus"] for (t, tv) in t_dict)

"""
    _bmopf_volts(net) -> (Dict{String, ComplexF64}, Float64)

Run the feasibility OPF on a BMOPF network dict and return `(volts, slack_A)`
where `volts` maps `"bus.node"` → complex voltage in V and `slack_A` is the
total elastic-slack magnitude in amperes.
"""
function _bmopf_volts(net::Dict{String,Any})
    res = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    slack_A = res["total_slack_magnitude_A"]
    volts = _result_node_volts(res)
    return volts, slack_A
end

"""
    _bmopf_volts_pf(net) -> Dict{String, ComplexF64}

Run the determined power flow (`solve_pf`) on a BMOPF network dict and return a
dict mapping `"bus.node"` → complex voltage in V. Same node-name mapping as
`_bmopf_volts`. `solve_pf` enforces KCL exactly (no elastic slack), so a valid
power-flow solution needs no slack check — the comparison against OpenDSS is the
correctness test.
"""
function _bmopf_volts_pf(net::Dict{String,Any})
    res = solve_pf(net; optimizer=Ipopt.Optimizer)
    volts = _result_node_volts(res)
    return volts
end

"""
    _bmopf_losses_W(res, net) -> Float64

Compute total transformer losses (W): the complex power flowing into every
winding terminal on both sides, P = Σ Re(V_t · conj(I_t)), plus the core loss
G·|V|² of the no-load branch across the winding-2 coils. The first part is
sign-convention-agnostic and avoids the generator current direction ambiguity.
"""
function _bmopf_losses_W(res::Dict, net::Dict)::Float64
    bus_v = res["bus"]
    xfmr_res = get(res, "transformer", Dict())
    p_loss = 0.0
    for (subtype, subtypedict) in get(net, "transformer", Dict())
        for (tid, xfmr) in subtypedict
            xr = get(xfmr_res, tid, nothing)
            xr === nothing && continue
            b_fr = xfmr["bus_from"]; b_to = xfmr["bus_to"]
            tmfr = Vector{String}(get(xfmr, "terminal_map_from", String[]))
            tmto = Vector{String}(get(xfmr, "terminal_map_to",   String[]))
            for (k, t) in enumerate(tmfr)
                cd = get(get(xr, "fr", Dict()), string(k), nothing)
                cd === nothing && continue
                tv = get(get(bus_v, b_fr, Dict()), t, nothing)
                tv === nothing && continue
                p_loss += tv["vr"] * cd["cr"] + tv["vi"] * cd["ci"]
            end
            for (k, t) in enumerate(tmto)
                cd = get(get(xr, "to", Dict()), string(k), nothing)
                cd === nothing && continue
                tv = get(get(bus_v, b_to, Dict()), t, nothing)
                tv === nothing && continue
                p_loss += tv["vr"] * cd["cr"] + tv["vi"] * cd["ci"]
            end

            # Core-loss (no-load) conductance. The winding-current sum above is
            # the copper loss only. The engine places the no-load branch across
            # the winding-2 (to-side) coils, as OpenDSS does: phase to neutral
            # for a wye or single-phase winding 2, phase to phase for a delta
            # winding 2 (wye_delta). `g_no_load` is the total, split equally.
            G_total = Float64(get(xfmr, "g_no_load", 0.0))
            if G_total != 0.0
                volt(t) = (tv = get(get(bus_v, b_to, Dict()), t, nothing);
                           tv === nothing ? nothing : complex(tv["vr"], tv["vi"]))
                phases = [t for t in tmto if t != "n"]
                coils = if subtype == "wye_delta"
                    [(phases[k], phases[mod1(k + 1, length(phases))]) for k in eachindex(phases)]
                else
                    [(t, "n") for t in phases]
                end
                Gc = G_total / length(coils)
                for (t1, t2) in coils
                    v1 = volt(t1)
                    v2 = t2 == "n" && !("n" in tmto) ? 0.0im : volt(t2)
                    (v1 === nothing || v2 === nothing) && continue
                    p_loss += Gc * abs2(v1 - v2)
                end
            end
        end
    end
    return p_loss
end

"""
    _ods_pv(dss_path) -> (volts::Dict{String,ComplexF64}, powers::Vector{ComplexF64})

Solve the DSS file and return node voltages plus the PVSystem element's complex
power per conductor (kVA, sign convention: power flowing *into* the element from
the bus). The injected power is therefore `-powers[k]`.
"""
function _ods_pv(dss_path::String)
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    _ods_require_converged(basename(dss_path))
    volts = _ods_node_voltages()
    OpenDSSDirect.Circuit.SetActiveElement("PVSystem.pv")
    powers = OpenDSSDirect.CktElement.Powers()
    return volts, powers
end

"""
    _bmopf_volts_opf(net) -> (volts::Dict{String,ComplexF64}, result::Dict)

Like `_bmopf_volts` but via `solve_opf` rather than `solve_feasibility_opf`,
because the IBR constraints are only built by `solve_opf`. Buses carry no
voltage bounds, so this is a pure power flow with the voltage source as slack.
"""
function _bmopf_volts_opf(net::Dict{String,Any}; per_unit=true)
    res = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit)
    volts = _result_node_volts(res)
    return volts, res
end

"""
    _cmp_volts(V_ods, V_bm; label="", atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL,
               absent=String[]) -> VoltageComparison

Assert that every OpenDSS node agrees with the BMOPF result within tolerance,
through `compare_node_voltages` (voltage_comparison.jl).

Every OpenDSS node must be present in `V_bm`, whatever its voltage: a neutral
that OpenDSS holds at zero volts is compared like any other node, in volts
against `atol`. Only the earth reference, node `0`, is excluded, by its name.
A node the result lacks is a failure, not a skip. Name in `absent` the nodes
the BMOPF network does not model on purpose, and say why at the call. A node
listed in `absent` that the result does contain is also a failure, so the list
cannot go stale. At least one node must be compared, and no value may be NaN
or infinite.

Default tolerances are the named OpenDSS power-flow tolerances of
test/tolerances.jl, where what sets them is recorded; see also the header of
powerflow_comparison_tests.jl.
"""
function _cmp_volts(V_ods::Dict, V_bm::Dict;
                    label::String="", atol::Float64=ORACLE_PF_ATOL_V,
                    rtol::Float64=ORACLE_PF_RTOL,
                    absent::AbstractVector{<:AbstractString}=String[])
    comparison = compare_node_voltages(V_ods, V_bm; atol, rtol, absent)
    voltage_comparison_ok(comparison) ||
        @warn "$(label)BMOPF against OpenDSS: $(describe(comparison))"
    @test isempty(comparison.over)
    @test isempty(comparison.missing_nodes)
    @test isempty(comparison.nonfinite)
    @test isempty(comparison.stale_exclusions)
    @test comparison.compared > 0
    return comparison
end

# A test set that keeps its outcome to itself: it notes whether an assertion
# failed or threw, and reports nothing to the enclosing test set.
mutable struct _OracleProbe <: Test.AbstractTestSet
    description::String
    rejected::Bool
end
_OracleProbe(description::AbstractString; kwargs...) = _OracleProbe(description, false)
Test.record(probe::_OracleProbe, result::Union{Test.Fail,Test.Error}) =
    (probe.rejected = true; result)
Test.record(::_OracleProbe, result) = result
Test.finish(probe::_OracleProbe) = probe

"""
    _oracle_rejects(f) -> Bool

Run `f` in a test set of its own and report whether any assertion in it failed
or threw. The outcome is not recorded in the enclosing test set, so a test can
assert that a comparison rejects a defective result.
"""
function _oracle_rejects(f)
    probe = Test.@testset _OracleProbe "oracle probe" begin
        Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    end
    return probe.rejected
end

# ── Network constructors ──────────────────────────────────────────────────────
# Each function returns a BMOPF network dict that mirrors its .dss fixture.
# TODO: replace these with `from_dss(path)` once PowerIO.jl is available.

function _net_1ph_line()
    # pf_1ph_line.dss: src ──[1-ph line, 0.5 km, r1=0.5 Ω/km, x1=0.2 Ω/km]── lb
    # Single conductor, earth return (no explicit neutral).
    # Total series impedance: R = 0.25 Ω, X = 0.10 Ω
    # Load: 10 kW + 3 kVAr phase-to-earth
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "terminal_names" => ["1"]),
            "lb"  => Dict{String,Any}(
                "terminal_names" => ["1"])),
        "voltage_source" => Dict{String,Any}(
            "source" => Dict{String,Any}(
                "bus"          => "src",
                "terminal_map" => ["1"],
                "v_magnitude"  => [240.0],
                "v_angle"      => [0.0])),
        "linecode" => Dict{String,Any}(
            "sp1w" => Dict{String,Any}(
                "R_series_1_1" => 0.500 / 1000.0,
                "X_series_1_1" => 0.200 / 1000.0)),
        "line" => Dict{String,Any}(
            "l1" => Dict{String,Any}(
                "bus_from"         => "src",
                "bus_to"           => "lb",
                "linecode"         => "sp1w",
                "length"           => 500.0,
                "terminal_map_from"=> ["1"],
                "terminal_map_to"  => ["1"])),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus"           => "lb",
                "terminal_map"  => ["1"],
                "configuration" => "WYE",
                "p_nom"         => [10_000.0],
                "q_nom"         => [3_000.0])))
end

function _net_3ph_line()
    # pf_3ph_line.dss: src ──[4-wire line, 0.5 km]── lb
    # linecode 4w: phase self 0.5/0.2 Ω/km, neutral self 0.5/0.2, mutual 0.02/0.05 Ω/km
    # source: 3-phase balanced 0.415 kV (line), i.e. 239.6 V / phase at 0°/−120°/+120°
    # grounding reactor at src.4: R=0.001 Ω → shunt G=1000 S
    # loads: unbalanced 15/10/20 kW + 5/3/7 kVAr phase-to-neutral
    v_ph = 415.0 / sqrt(3)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3", "n"],
                "neutral_terminal"=> "n"),
            "lb"  => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3", "n"],
                "neutral_terminal"=> "n")),
        "voltage_source" => Dict{String,Any}(
            "source" => Dict{String,Any}(
                "bus"          => "src",
                "terminal_map" => ["1", "2", "3"],
                "v_magnitude"  => [v_ph, v_ph, v_ph],
                "v_angle"      => [0.0, -2π/3, 2π/3])),
        "shunt" => Dict{String,Any}(
            "grnd" => Dict{String,Any}(
                "bus"          => "src",
                "terminal_map" => ["n"],
                "G_1_1"        => 1000.0,
                "B_1_1"        => 0.0)),
        "linecode" => Dict{String,Any}(
            "4w" => Dict{String,Any}(
                "R_series_1_1" => 0.500 / 1000.0,
                "R_series_1_2" => 0.020 / 1000.0,
                "R_series_1_3" => 0.020 / 1000.0,
                "R_series_1_4" => 0.020 / 1000.0,
                "R_series_2_1" => 0.020 / 1000.0,
                "R_series_2_2" => 0.500 / 1000.0,
                "R_series_2_3" => 0.020 / 1000.0,
                "R_series_2_4" => 0.020 / 1000.0,
                "R_series_3_1" => 0.020 / 1000.0,
                "R_series_3_2" => 0.020 / 1000.0,
                "R_series_3_3" => 0.500 / 1000.0,
                "R_series_3_4" => 0.020 / 1000.0,
                "R_series_4_1" => 0.020 / 1000.0,
                "R_series_4_2" => 0.020 / 1000.0,
                "R_series_4_3" => 0.020 / 1000.0,
                "R_series_4_4" => 0.500 / 1000.0,
                "X_series_1_1" => 0.200 / 1000.0,
                "X_series_1_2" => 0.050 / 1000.0,
                "X_series_1_3" => 0.050 / 1000.0,
                "X_series_1_4" => 0.050 / 1000.0,
                "X_series_2_1" => 0.050 / 1000.0,
                "X_series_2_2" => 0.200 / 1000.0,
                "X_series_2_3" => 0.050 / 1000.0,
                "X_series_2_4" => 0.050 / 1000.0,
                "X_series_3_1" => 0.050 / 1000.0,
                "X_series_3_2" => 0.050 / 1000.0,
                "X_series_3_3" => 0.200 / 1000.0,
                "X_series_3_4" => 0.050 / 1000.0,
                "X_series_4_1" => 0.050 / 1000.0,
                "X_series_4_2" => 0.050 / 1000.0,
                "X_series_4_3" => 0.050 / 1000.0,
                "X_series_4_4" => 0.200 / 1000.0)),
        "line" => Dict{String,Any}(
            "l1" => Dict{String,Any}(
                "bus_from"         => "src",
                "bus_to"           => "lb",
                "linecode"         => "4w",
                "length"           => 500.0,
                "terminal_map_from"=> ["1", "2", "3", "n"],
                "terminal_map_to"  => ["1", "2", "3", "n"])),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus"           => "lb",
                "terminal_map"  => ["1", "n"],
                "configuration" => "WYE",
                "p_nom"         => [15_000.0],
                "q_nom"         => [5_000.0]),
            "ld2" => Dict{String,Any}(
                "bus"           => "lb",
                "terminal_map"  => ["2", "n"],
                "configuration" => "WYE",
                "p_nom"         => [10_000.0],
                "q_nom"         => [3_000.0]),
            "ld3" => Dict{String,Any}(
                "bus"           => "lb",
                "terminal_map"  => ["3", "n"],
                "configuration" => "WYE",
                "p_nom"         => [20_000.0],
                "q_nom"         => [7_000.0])))
end

function _net_1ph_xfmr()
    # pf_1ph_xfmr.dss: hv ──[1-ph YY xfmr, 11 kV / 0.24 kV, 50 kVA]── lv
    # %r=1.0 per winding, xhl=4.0%, %noloadloss=0.3, %imag=1.5
    # load: 30 kW + 10 kVAr on lv
    #
    # Impedance conversion (single_phase subtype, WYE-WYE):
    #   v_nom_from = 11 000 V, v_nom_to = 240 V, s_rating = 50 000 VA
    #   z_base_from = 11000² / 50000 = 2420 Ω
    #   z_base_to   =   240² / 50000 = 1.152 Ω
    #   r_series_from = 0.01 × 2420 = 24.2 Ω
    #   r_series_to   = 0.01 × 1.152 = 0.01152 Ω
    #   x_series_from = 0.04 × 2420 = 96.8 Ω  (all xsc on winding 1)
    #   x_series_to   = 0.0
    #
    # No-load branch, as the deck declares it (%noloadloss=0.3, %imag=1.5):
    # OpenDSS places it across winding 2 and the engine reads `g/b_no_load` on
    # winding 2's coil base, so the base is s/vt². The magnetizing susceptance
    # is inductive, hence negative. (This fixture once used the HV base, which
    # made the branch about 2,100 times too small, and the 6.8e-4 relative
    # LV residual that set ORACLE_PF_RTOL was that missing current; #555.)
    s   = 50_000.0
    vf  = 11_000.0
    vt  =    240.0
    zbf = vf^2 / s
    zbt = vt^2 / s
    yb  = s / vt^2
    nl  = 0.003
    cm  = 0.015
    G_nl = nl * yb
    Y_nl = cm * yb
    B_nl = -sqrt(max(Y_nl^2 - G_nl^2, 0.0))

    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}(
                "terminal_names"  => ["1", "n"],
                "neutral_terminal"=> "n"),
            "lv" => Dict{String,Any}(
                "terminal_names"  => ["1", "n"],
                "neutral_terminal"=> "n")),
        "voltage_source" => Dict{String,Any}(
            "source" => Dict{String,Any}(
                "bus"          => "hv",
                "terminal_map" => ["1"],
                "v_magnitude"  => [11_000.0],
                "v_angle"      => [0.0])),
        "shunt" => Dict{String,Any}(
            "grnd_hv" => Dict{String,Any}(
                "bus"          => "hv",
                "terminal_map" => ["n"],
                "G_1_1"        => 1000.0,
                "B_1_1"        => 0.0),
            "grnd_lv" => Dict{String,Any}(
                "bus"          => "lv",
                "terminal_map" => ["n"],
                "G_1_1"        => 1000.0,
                "B_1_1"        => 0.0)),
        "transformer" => Dict{String,Any}(
            "single_phase" => Dict{String,Any}(
                "t1" => Dict{String,Any}(
                    "bus_from"         => "hv",
                    "bus_to"           => "lv",
                    "terminal_map_from"=> ["1", "n"],
                    "terminal_map_to"  => ["1", "n"],
                    "v_nom_from"       => vf,
                    "v_nom_to"         => vt,
                    "s_rating"         => s,
                    "r_series_from"    => 0.01 * zbf,
                    "r_series_to"      => 0.01 * zbt,
                    "x_series_from"    => 0.04 * zbf,
                    "x_series_to"      => 0.0,
                    "g_no_load"        => G_nl,
                    "b_no_load"        => B_nl))),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["1", "n"],
                "configuration" => "WYE",
                "p_nom"         => [30_000.0],
                "q_nom"         => [10_000.0])))
end

function _net_3wdg_nwinding()
    # pf_3wdg_nwinding.dss: hv ──[3-winding YYY xfmr]── mv, lv
    #   wdg1 hv 115 kV, wdg2 mv 24.9 kV, wdg3 lv 4.16 kV; 30 MVA; %r = 0.3/0.4/0.4
    #   XHL=8 XHT=8 XLT=6 (% on winding-1 base)
    #
    # Impedance conversion (all on a per-phase basis; v_nom is phase-to-neutral):
    #   z_base_k     = (kv_k·1000)² / s_rating          [per-phase Ω]
    #   r_winding[k] = %r_k/100 · z_base_k              [own base]
    #   x_sc["i_j"]  = X_ij%/100 · z_base_1             [referred to winding 1]
    s = 30.0e6
    zb(kv) = (kv * 1e3)^2 / s
    vpn(kv) = kv * 1e3 / sqrt(3)
    mkw(bus, kv, pr) = Dict{String,Any}(
        "bus"          => bus,
        "terminal_map" => ["a", "b", "c", "n"],
        "v_nom"        => vpn(kv),
        "configuration"   => "WYE",
        "r_winding"    => pr / 100 * zb(kv))
    grounded(_) = Dict{String,Any}(
        "terminal_names" => ["a", "b", "c", "n"],
        "neutral_terminal" => "n",
        "perfectly_grounded_terminals" => ["n"])
    wyeload(bus, p, q) = Dict{String,Any}(
        "bus" => bus, "terminal_map" => ["a", "b", "c", "n"],
        "configuration" => "WYE", "model" => "constant_power",
        "p_nom" => [p, p, p], "q_nom" => [q, q, q])
    Dict{String,Any}(
        "name" => "pf_3wdg_nwinding",
        "bus"  => Dict{String,Any}(
            "hv" => grounded("hv"), "mv" => grounded("mv"), "lv" => grounded("lv")),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}(
            "bus" => "hv", "terminal_map" => ["a", "b", "c", "n"],
            "v_magnitude" => [vpn(115), vpn(115), vpn(115), 0.0],
            "v_angle"     => [0.0, -2.0943951023931953, 2.0943951023931953, 0.0])),
        "load" => Dict{String,Any}(
            "ldmv" => wyeload("mv", 1.0e6, 2.0e5),
            "ldlv" => wyeload("lv", 5.0e5, 1.0e5)),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}(
            "t1" => Dict{String,Any}(
                "windings" => [mkw("hv", 115.0, 0.3),
                               mkw("mv", 24.9, 0.4),
                               mkw("lv", 4.16, 0.4)],
                "x_sc" => Dict{String,Any}(
                    "1_2" => 8 / 100 * zb(115.0),
                    "1_3" => 8 / 100 * zb(115.0),
                    "2_3" => 6 / 100 * zb(115.0)),
                "s_rating" => s))))
end

function _net_3wdg_nwinding_unbalanced()
    # pf_3wdg_nwinding_unbalanced.dss: same 3-winding unit, single-phase loads on
    # different phases (a,b on MV; c on LV) to exercise per-phase star independence.
    net = _net_3wdg_nwinding()
    net["name"] = "pf_3wdg_nwinding_unb"
    net["load"] = Dict{String,Any}(
        "m1" => Dict{String,Any}("bus"=>"mv","terminal_map"=>["a","n"],
            "configuration"=>"WYE","model"=>"constant_power","p_nom"=>[2.0e6],"q_nom"=>[4.0e5]),
        "m2" => Dict{String,Any}("bus"=>"mv","terminal_map"=>["b","n"],
            "configuration"=>"WYE","model"=>"constant_power","p_nom"=>[5.0e5],"q_nom"=>[5.0e4]),
        "l3" => Dict{String,Any}("bus"=>"lv","terminal_map"=>["c","n"],
            "configuration"=>"WYE","model"=>"constant_power","p_nom"=>[1.2e6],"q_nom"=>[3.0e5]))
    net
end

function _net_4wdg_nwinding()
    # pf_4wdg_nwinding.dss: 4-winding HV/MV/LV/TV (115/24.9/4.16/2.4 kV).
    # Xscarray=[8 8 8 6 6 4] → x_sc pairs (1_2,1_3,1_4,2_3,2_4,3_4). The ZB model
    # reproduces all six pairwise reactances exactly (no star approximation).
    s = 30.0e6
    zb(kv) = (kv * 1e3)^2 / s
    vpn(kv) = kv * 1e3 / sqrt(3)
    mkw(bus, kv, pr) = Dict{String,Any}(
        "bus" => bus, "terminal_map" => ["a","b","c","n"],
        "v_nom" => vpn(kv), "configuration" => "WYE", "r_winding" => pr / 100 * zb(kv))
    grounded(_) = Dict{String,Any}(
        "terminal_names" => ["a","b","c","n"], "neutral_terminal" => "n",
        "perfectly_grounded_terminals" => ["n"])
    wyeload(bus, p, q) = Dict{String,Any}(
        "bus" => bus, "terminal_map" => ["a","b","c","n"],
        "configuration" => "WYE", "model" => "constant_power",
        "p_nom" => [p/3, p/3, p/3], "q_nom" => [q/3, q/3, q/3])
    Dict{String,Any}(
        "name" => "pf_4wdg_nwinding",
        "bus" => Dict{String,Any}(
            "hv"=>grounded("hv"), "mv"=>grounded("mv"),
            "lv"=>grounded("lv"), "tv"=>grounded("tv")),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}(
            "bus" => "hv", "terminal_map" => ["a","b","c","n"],
            "v_magnitude" => [vpn(115), vpn(115), vpn(115), 0.0],
            "v_angle" => [0.0, -2.0943951023931953, 2.0943951023931953, 0.0])),
        "load" => Dict{String,Any}(
            "lm" => wyeload("mv", 2.0e6, 4.0e5),
            "ll" => wyeload("lv", 1.0e6, 2.0e5),
            "lt" => wyeload("tv", 8.0e5, 1.5e5)),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}(
            "t1" => Dict{String,Any}(
                "windings" => [mkw("hv",115.0,0.3), mkw("mv",24.9,0.4),
                               mkw("lv",4.16,0.4), mkw("tv",2.4,0.4)],
                "x_sc" => Dict{String,Any}(
                    "1_2" => 8/100*zb(115.0), "1_3" => 8/100*zb(115.0),
                    "1_4" => 8/100*zb(115.0), "2_3" => 6/100*zb(115.0),
                    "2_4" => 6/100*zb(115.0), "3_4" => 4/100*zb(115.0)),
                "s_rating" => s))))
end

# ── n-winding transformers WITH delta windings ──────────────────────────────────
# Shared builders for the delta-winding matrix. Every winding's r_winding and the
# x_sc entries are on the per-winding COIL base z_coil = n_ph·v_nom²/S — which is
# V_LL²/S for a WYE winding but n_ph·V_LL²/S for a DELTA winding (the √3/coil-base
# factor lives in v_nom). OpenDSS's standard delta is delta_roll = -1 (the 30°
# vector-group rotation). See src/io/nwinding.jl for the convention.
const _NWD_S   = 30.0e6
const _NWD_NPH = 3

_nwd_zcoil(kv, conn) = conn == "DELTA" ? _NWD_NPH * (kv*1e3)^2 / _NWD_S :
                                                    (kv*1e3)^2 / _NWD_S

function _nwd_winding(bus, kv, conn, pr; roll=-1)
    if conn == "DELTA"
        Dict{String,Any}("bus"=>bus, "terminal_map"=>["a","b","c"],
            "v_nom"=>kv*1e3, "configuration"=>"DELTA", "delta_roll"=>roll,
            "r_winding"=>pr/100 * _nwd_zcoil(kv, "DELTA"))
    else
        Dict{String,Any}("bus"=>bus, "terminal_map"=>["a","b","c","n"],
            "v_nom"=>kv*1e3/sqrt(3), "configuration"=>"WYE",
            "r_winding"=>pr/100 * _nwd_zcoil(kv, "WYE"))
    end
end

# x_sc (Ω) from %-values, referred to winding-1's coil base.
_nwd_xsc(kv1, conn1, xsc_pct) =
    Dict{String,Any}(k => v/100 * _nwd_zcoil(kv1, conn1) for (k, v) in xsc_pct)

_nwd_grounded() = Dict{String,Any}("terminal_names"=>["a","b","c","n"],
    "neutral_terminal"=>"n", "perfectly_grounded_terminals"=>["n"])
# Bus whose neutral is NOT solidly grounded (grounded through a shunt, or floats).
_nwd_softbus() = Dict{String,Any}("terminal_names"=>["a","b","c","n"],
    "neutral_terminal"=>"n")
function _nwd_src(kv)
    vpn = kv*1e3/sqrt(3)
    Dict{String,Any}("bus"=>"hv", "terminal_map"=>["a","b","c","n"],
        "v_magnitude"=>[vpn, vpn, vpn, 0.0],
        "v_angle"=>[0.0, -2.0943951023931953, 2.0943951023931953, 0.0])
end
_nwd_wyeload(bus, p, q) = Dict{String,Any}("bus"=>bus, "terminal_map"=>["a","b","c","n"],
    "configuration"=>"WYE", "model"=>"constant_power", "p_nom"=>[p,p,p], "q_nom"=>[q,q,q])
_nwd_1phload(bus, ph, p, q) = Dict{String,Any}("bus"=>bus, "terminal_map"=>[ph,"n"],
    "configuration"=>"WYE", "model"=>"constant_power", "p_nom"=>[p], "q_nom"=>[q])

# Node-voltage dict from a solve_pf result, keyed "bus.<1|2|3|4>" like _ods_volts.
function _nwd_bm_volts(res)
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
         for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
end

function _net_3wdg_dyn(; roll=-1)
    # pf_3wdg_dyn.dss: delta HV primary (source-grounded), grounded-wye MV/LV.
    Dict{String,Any}(
        "name" => "pf_3wdg_dyn",
        "bus"  => Dict{String,Any}(
            "hv"=>_nwd_grounded(), "mv"=>_nwd_grounded(), "lv"=>_nwd_grounded()),
        "voltage_source" => Dict{String,Any}("s" => _nwd_src(115.0)),
        "load" => Dict{String,Any}(
            "ldmv" => _nwd_wyeload("mv", 1.0e6, 2.0e5),
            "ldlv" => _nwd_wyeload("lv", 5.0e5, 1.0e5)),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}(
            "t1" => Dict{String,Any}(
                "windings" => [_nwd_winding("hv", 115.0, "DELTA", 0.3; roll=roll),
                               _nwd_winding("mv", 24.9,  "WYE",   0.4),
                               _nwd_winding("lv", 4.16,  "WYE",   0.4)],
                "x_sc" => _nwd_xsc(115.0, "DELTA",
                    Dict("1_2"=>8.0, "1_3"=>8.0, "2_3"=>6.0)),
                "s_rating" => _NWD_S))))
end

function _net_3wdg_dyn_unbalanced()
    # pf_3wdg_dyn_unbalanced.dss: same Dyn unit, single-phase loads on a/b (MV), c (LV).
    net = _net_3wdg_dyn(); net["name"] = "pf_3wdg_dyn_unb"
    net["load"] = Dict{String,Any}(
        "m1" => _nwd_1phload("mv", "a", 2.0e6, 4.0e5),
        "m2" => _nwd_1phload("mv", "b", 5.0e5, 5.0e4),
        "l3" => _nwd_1phload("lv", "c", 1.2e6, 3.0e5))
    net
end

function _net_4wdg_dyyn()
    # pf_4wdg_dyyn.dss: delta HV primary + three grounded-wye secondaries (n=4).
    Dict{String,Any}(
        "name" => "pf_4wdg_dyyn",
        "bus"  => Dict{String,Any}(
            "hv"=>_nwd_grounded(), "mv"=>_nwd_grounded(),
            "lv"=>_nwd_grounded(), "tv"=>_nwd_grounded()),
        "voltage_source" => Dict{String,Any}("s" => _nwd_src(115.0)),
        "load" => Dict{String,Any}(
            "lm" => _nwd_wyeload("mv", 2.0e6/3, 4.0e5/3),
            "ll" => _nwd_wyeload("lv", 1.0e6/3, 2.0e5/3),
            "lt" => _nwd_wyeload("tv", 8.0e5/3, 1.5e5/3)),
        "transformer" => Dict{String,Any}("n_winding" => Dict{String,Any}(
            "t1" => Dict{String,Any}(
                "windings" => [_nwd_winding("hv", 115.0, "DELTA", 0.3),
                               _nwd_winding("mv", 24.9,  "WYE",   0.4),
                               _nwd_winding("lv", 4.16,  "WYE",   0.4),
                               _nwd_winding("tv", 2.4,   "WYE",   0.4)],
                "x_sc" => _nwd_xsc(115.0, "DELTA",
                    Dict("1_2"=>8.0, "1_3"=>8.0, "1_4"=>8.0,
                         "2_3"=>6.0, "2_4"=>6.0, "3_4"=>4.0)),
                "s_rating" => _NWD_S))))
end

function _net_3wdg_dyn_zgnd()
    # pf_3wdg_dyn_zgnd.dss: Dyn with the MV neutral grounded through 0.5 Ω (shunt
    # G = 2 S on mv.n), unbalanced MV load → neutral current lifts mv.4 off earth.
    net = _net_3wdg_dyn(); net["name"] = "pf_3wdg_dyn_zgnd"
    net["bus"]["mv"] = _nwd_softbus()
    net["shunt"] = Dict{String,Any}("mvgrnd" => Dict{String,Any}(
        "bus"=>"mv", "terminal_map"=>["n"], "G_1_1"=>2.0, "B_1_1"=>0.0))
    net["load"] = Dict{String,Any}(
        "m1"   => _nwd_1phload("mv", "a", 2.5e6, 5.0e5),
        "m2"   => _nwd_1phload("mv", "b", 8.0e5, 1.5e5),
        "ldlv" => _nwd_wyeload("lv", 3.0e5, 6.0e4))
    net
end

function _net_yd_xfmr()
    # pf_yd_xfmr.dss: hv ──[Yd xfmr, 11 kV wye / 0.415 kV delta, 500 kVA]── lv
    # %r=1.0 per winding, xhl=4.0%, %noloadloss=0.3, %imag=1.5
    # HV neutral earthed via R=0.001 Ω reactor → shunt G=1000 S at hv.n
    # LV delta: near-solid ground (R=0.001 Ω, G≈1000 S) at lv.1 to anchor
    #   common mode deterministically — mirrors ODS Reactor.grnd_lv.
    # loads: unbalanced (3:1:2) delta loads to expose per-phase errors
    #
    # Impedance conversion (wye_delta subtype):
    #   v_nom_from = 11 000 V (wye, line voltage)
    #   v_nom_to   =    415 V (delta, line voltage)
    #   s_rating   = 500 000 VA
    #   zbf = 11000² / 500000 = 242 Ω
    #   zbt =   415² / 500000 = 0.34445 Ω
    #
    #   _add_yd_transformer! variables: Iw = wye line current, Id = delta arm current.
    #   Current constraint: n_eff·Id = Iw_k - Iw_{k-1}, so at rated load |Id|=|Iw|/√3.
    #   Power loss matching to OpenDSS (%r per winding on winding kVA base):
    #     Rw × |Iw|² = %r × (S/3)  →  Rw = %r × zbf       (no √3)
    #     Rd × |Id|² = %r × (S/3)  →  Rd = %r × zbt × 3   (|Id|=rated_LV_arm_current)
    #   Wait — for the delta winding (to-side here), |Id| at rated = (S/3)/vt (arm current).
    #   So Rd × ((S/3)/vt)² = %r × S/3  →  Rd = %r × vt²/S = %r × zbt.
    #   Result: r_series = %r × z_base, no √3 on either side.
    #   xhl split 50/50 between windings (a valid T-model choice summing to xhl):
    #   r_series_from = 0.01 × 242 = 2.42 Ω    (wye winding)
    #   r_series_to   = 0.01 × 0.34445 = 3.4445e-3 Ω  (delta winding)
    #   x_series_from = 0.04/2 × 242 = 4.84 Ω  (half xhl on wye side)
    #   x_series_to   = 0.04/2 × 0.34445 = 6.889e-3 Ω  (half xhl on delta side)
    s   = 500_000.0
    vf  = 11_000.0
    vt  =    415.0
    zbf = vf^2 / s
    zbt = vt^2 / s
    nl  = 0.003
    cm  = 0.015
    # No-load branch, as the deck declares it, across the winding-2 (LV delta)
    # coils on their coil base: each coil carries s/3 at the line voltage vt,
    # so the total over the three coils is on s/vt². Magnetizing susceptance is
    # inductive, hence negative. (Formerly on the HV phase base, about 700
    # times too small; #555.)
    yb_nl = s / vt^2
    G_nl = nl * yb_nl
    Y_nl = cm * yb_nl
    B_nl = -sqrt(max(Y_nl^2 - G_nl^2, 0.0))

    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3", "n"],
                "neutral_terminal"=> "n"),
            "lv" => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3"])),
        "voltage_source" => Dict{String,Any}(
            "source" => Dict{String,Any}(
                "bus"          => "hv",
                "terminal_map" => ["1", "2", "3"],
                "v_magnitude"  => [vf/sqrt(3), vf/sqrt(3), vf/sqrt(3)],
                "v_angle"      => [0.0, -2π/3, 2π/3])),
        "shunt" => Dict{String,Any}(
            "grnd_hv" => Dict{String,Any}(
                "bus"          => "hv",
                "terminal_map" => ["n"],
                "G_1_1"        => 1000.0,
                "B_1_1"        => 0.0),
            "grnd_lv" => Dict{String,Any}(
                "bus"          => "lv",
                "terminal_map" => ["1"],
                "G_1_1"        => 1000.0,
                "B_1_1"        => 0.0)),
        "transformer" => Dict{String,Any}(
            "wye_delta" => Dict{String,Any}(
                "t1" => Dict{String,Any}(
                    "bus_from"         => "hv",
                    "bus_to"           => "lv",
                    "terminal_map_from"=> ["1", "2", "3", "n"],
                    "terminal_map_to"  => ["1", "2", "3"],
                    "v_nom_from"       => vf,
                    "v_nom_to"         => vt,
                    "s_rating"         => s,
                    "r_series_from"    => 0.01 * zbf,
                    "r_series_to"      => 0.01 * zbt,
                    "x_series_from"    => 0.04 / 2 * zbf,
                    "x_series_to"      => 0.04 / 2 * zbt,
                    "g_no_load"        => G_nl,
                    "b_no_load"        => B_nl))),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["1", "2"],
                "configuration" => "DELTA",
                "p_nom"         => [180_000.0],
                "q_nom"         => [60_000.0]),
            "ld2" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["2", "3"],
                "configuration" => "DELTA",
                "p_nom"         => [60_000.0],
                "q_nom"         => [20_000.0]),
            "ld3" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["3", "1"],
                "configuration" => "DELTA",
                "p_nom"         => [120_000.0],
                "q_nom"         => [40_000.0])))
end

function _net_dy_xfmr()
    # pf_dy_xfmr.dss: hv ──[Dy xfmr, 11 kV delta / 0.415 kV wye, 500 kVA]── lv
    # %r=1.0 per winding, xhl=4.0%, %noloadloss=0.3, %imag=1.5
    # LV neutral earthed via R=0.3 Ω reactor → shunt G=1/0.3 S
    # loads: unbalanced wye-to-neutral 120 kW + 40 kVAr each phase (3:3:3 here, balanced)
    #
    # Impedance conversion (delta_wye subtype):
    #   v_nom_from = 11 000 V (delta, line voltage)
    #   v_nom_to   =    415 V (wye, line voltage)
    #   s_rating   = 500 000 VA
    #   zbf = 11000² / 500000 = 242 Ω
    #   zbt =   415² / 500000 = 0.34445 Ω
    #
    #   _add_yd_transformer! variables: Id = delta arm current (from-side), Iw = wye line current.
    #   Current constraint: n_eff·Id = Iw_k - Iw_{k+1}, so |Id| = |Iw|/√3 balanced.
    #   Power loss matching to OpenDSS (%r per winding on winding kVA base):
    #     Rd × |Id|² = %r × (S/3)  →  Rd = %r × zbf       (no √3: |Id|_rated = (S/3)/(vf/√3·√3))
    #     Rw × |Iw|² = %r × (S/3)  →  Rw = %r × zbt       (no √3)
    #   Result: r_series = %r × z_base, no √3 on either side.
    #   xhl split 50/50 between windings:
    #   r_series_from = 0.01 × 242 = 2.42 Ω         (delta winding, from-side)
    #   r_series_to   = 0.01 × 0.34445 = 3.4445e-3 Ω (wye winding, to-side)
    #   x_series_from = 0.04/2 × 242 = 4.84 Ω       (half xhl on delta side)
    #   x_series_to   = 0.04/2 × 0.34445 = 6.889e-3 Ω (half xhl on wye side)
    s   = 500_000.0
    vf  = 11_000.0
    vt  =    415.0
    zbf = vf^2 / s
    zbt = vt^2 / s
    nl  = 0.003
    cm  = 0.015
    # No-load branch, as the deck declares it, across the winding-2 (LV wye)
    # coils on their coil base: each coil carries s/3 at vt/√3, so the total
    # over the three coils is on s/(vt/√3)². Magnetizing susceptance is
    # inductive, hence negative. (Formerly on the HV base, about 2,100 times
    # too small; #555.)
    yb_nl = s / (vt / sqrt(3))^2   # = 3·s/vt²
    G_nl = nl * yb_nl
    Y_nl = cm * yb_nl
    B_nl = -sqrt(max(Y_nl^2 - G_nl^2, 0.0))

    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}(
                "terminal_names" => ["1", "2", "3"]),
            "lv" => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3", "n"],
                "neutral_terminal"=> "n")),
        "voltage_source" => Dict{String,Any}(
            "source" => Dict{String,Any}(
                "bus"          => "hv",
                "terminal_map" => ["1", "2", "3"],
                "v_magnitude"  => [vf/sqrt(3), vf/sqrt(3), vf/sqrt(3)],
                "v_angle"      => [0.0, -2π/3, 2π/3])),
        "shunt" => Dict{String,Any}(
            "grnd_lv" => Dict{String,Any}(
                "bus"          => "lv",
                "terminal_map" => ["n"],
                "G_1_1"        => 1.0 / 0.3,
                "B_1_1"        => 0.0)),
        "transformer" => Dict{String,Any}(
            "delta_wye" => Dict{String,Any}(
                "t1" => Dict{String,Any}(
                    "bus_from"         => "hv",
                    "bus_to"           => "lv",
                    "terminal_map_from"=> ["1", "2", "3"],
                    "terminal_map_to"  => ["1", "2", "3", "n"],
                    "v_nom_from"       => vf,
                    "v_nom_to"         => vt,
                    "s_rating"         => s,
                    "r_series_from"    => 0.01 * zbf,
                    "r_series_to"      => 0.01 * zbt,
                    "x_series_from"    => 0.04 / 2 * zbf,
                    "x_series_to"      => 0.04 / 2 * zbt,
                    "g_no_load"        => G_nl,
                    "b_no_load"        => B_nl))),
        "load" => Dict{String,Any}(
            "ld1" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["1", "n"],
                "configuration" => "WYE",
                "p_nom"         => [120_000.0],
                "q_nom"         => [40_000.0]),
            "ld2" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["2", "n"],
                "configuration" => "WYE",
                "p_nom"         => [120_000.0],
                "q_nom"         => [40_000.0]),
            "ld3" => Dict{String,Any}(
                "bus"           => "lv",
                "terminal_map"  => ["3", "n"],
                "configuration" => "WYE",
                "p_nom"         => [120_000.0],
                "q_nom"         => [40_000.0])))
end

function _net_autotransformer()
    # pf_autotransformer.dss: src ──[1-ph regulator, 2.4 kV, 500 kVA, tap 1.05]── reg
    # ANSI Type B at tap a=1.05 → n_eff = 1/a; lossless boost V_reg = a·V_src.
    # %r=0.5 per winding, xhl=1.0 (both kv equal → same z_base both sides).
    #   z_base = 2400² / 500000 = 11.52 Ω
    #   r_series_from = 0.005 × 11.52   (winding %r on own base)
    #   r_series_to   = 0.005 × (2400·1.05)² / 500000: OpenDSS sets a winding's
    #     voltage base to kv·tap, so the ohms of the tapped winding 2 scale with
    #     tap². Referred to the from side through n_eff = 1/a this is again
    #     0.005 × 11.52, whatever the tap. Taking winding 2's ohms at the
    #     nominal kv instead understates them by 9 % at tap 1.05, and the
    #     total series resistance by 4.6 % (the 3.8 % no-load-to-load and
    #     4.7 % loss differences of issue #559).
    #   x_series_from = 0.01 × 11.52  (all xhl on winding 1, Γ-model)
    s   = 500_000.0
    v   = 2400.0
    tap = 1.05
    zb  = v^2 / s
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "terminal_names"  => ["1", "n"],
                "neutral_terminal"=> "n"),
            "reg" => Dict{String,Any}(
                "terminal_names"  => ["1", "n"],
                "neutral_terminal"=> "n")),
        "voltage_source" => Dict{String,Any}(
            "vs" => Dict{String,Any}(
                "bus"          => "src",
                "terminal_map" => ["1"],
                "v_magnitude"  => [2400.0],
                "v_angle"      => [0.0])),
        "shunt" => Dict{String,Any}(
            "g_src" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["n"],
                "G_1_1" => 1000.0, "B_1_1" => 0.0),
            "g_reg" => Dict{String,Any}(
                "bus" => "reg", "terminal_map" => ["n"],
                "G_1_1" => 1000.0, "B_1_1" => 0.0)),
        "transformer" => Dict{String,Any}(
            "single_phase_autotransformer" => Dict{String,Any}(
                "reg" => Dict{String,Any}(
                    "bus_from"         => "src",
                    "bus_to"           => "reg",
                    "terminal_map_from"=> ["1", "n"],
                    "terminal_map_to"  => ["1", "n"],
                    "tap_ratio"        => tap,
                    "regulator_type"   => "B",
                    "s_rating"         => s,
                    "r_series_from"    => 0.005 * zb,
                    "r_series_to"      => 0.005 * (v * tap)^2 / s,
                    "x_series_from"    => 0.01  * zb))),
        "load" => Dict{String,Any}(
            "ld" => Dict{String,Any}(
                "bus"           => "reg",
                "terminal_map"  => ["1", "n"],
                "configuration" => "SINGLE_PHASE",
                "p_nom"         => [400_000.0],
                "q_nom"         => [100_000.0])))
end

function _net_open_delta_reg()
    # pf_open_delta_reg.dss: src ──[open-delta regulator, ABBC]── reg
    # Two single-phase line-to-line regulators (reg1 across A-B tap 1.05,
    # reg2 across B-C tap 1.025), 500 kVA each, 4.157 kV L-L, %r=0.5, xhl=1.0.
    # The monolithic BMOPF open_delta_regulator reproduces this with two cores.
    #   v_LL = 2400·√3 = 4156.9 V; z_base = v_LL² / S referred to the L-L coil.
    # Both windings' resistance is placed on the from side. OpenDSS scales the
    # ohms of each tapped winding 2 with its own tap² (see
    # `_net_autotransformer`), so referred to the from side the series
    # resistance is 2 × 0.005 × z_base for either regulator, whatever its tap.
    # The bank has one `r_series_to` for both regulators and they carry
    # different taps, so the to-side value cannot match both; with no no-load
    # branch, the from-side placement is exact for both.
    s    = 500_000.0
    vll  = 2400.0 * sqrt(3)
    zb   = vll^2 / s
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3", "n"],
                "neutral_terminal"=> "n"),
            "reg" => Dict{String,Any}(
                "terminal_names"  => ["1", "2", "3", "n"],
                "neutral_terminal"=> "n")),
        "voltage_source" => Dict{String,Any}(
            "vs" => Dict{String,Any}(
                "bus"          => "src",
                "terminal_map" => ["1", "2", "3"],
                "v_magnitude"  => [2400.0, 2400.0, 2400.0],
                "v_angle"      => [0.0, -2π/3, 2π/3])),
        "shunt" => Dict{String,Any}(
            "g_src" => Dict{String,Any}(
                "bus" => "src", "terminal_map" => ["n"],
                "G_1_1" => 1000.0, "B_1_1" => 0.0),
            "g_reg" => Dict{String,Any}(
                "bus" => "reg", "terminal_map" => ["n"],
                "G_1_1" => 1000.0, "B_1_1" => 0.0)),
        "transformer" => Dict{String,Any}(
            "open_delta_regulator" => Dict{String,Any}(
                "od" => Dict{String,Any}(
                    "bus_from"         => "src",
                    "bus_to"           => "reg",
                    "terminal_map_from"=> ["1", "2", "3", "n"],
                    "terminal_map_to"  => ["1", "2", "3", "n"],
                    "connection"       => "ABBC",
                    "tap_ratio"        => [1.05, 1.025],
                    "regulator_type"   => "B",
                    "s_rating"         => s,
                    "r_series_from"    => 2 * 0.005 * zb,
                    "x_series_from"    => 0.01  * zb))),
        "load" => Dict{String,Any}(
            "lda" => Dict{String,Any}(
                "bus" => "reg", "terminal_map" => ["1", "n"],
                "configuration" => "SINGLE_PHASE", "p_nom" => [20_000.0], "q_nom" => [0.0]),
            "ldb" => Dict{String,Any}(
                "bus" => "reg", "terminal_map" => ["2", "n"],
                "configuration" => "SINGLE_PHASE", "p_nom" => [20_000.0], "q_nom" => [0.0]),
            "ldc" => Dict{String,Any}(
                "bus" => "reg", "terminal_map" => ["3", "n"],
                "configuration" => "SINGLE_PHASE", "p_nom" => [20_000.0], "q_nom" => [0.0])))
end

function _net_delta_load()
    # pf_delta_load.dss: src ──[4-wire line, 0.5 km]── lb
    # Same source, grounding, and 4-wire linecode as _net_3ph_line, but the load
    # is a single UNBALANCED three-phase delta bank (line-to-line, no neutral):
    #   arm 1 (1-2) = 15 kW + 5 kVAr   ↔ ODS Load.d12
    #   arm 2 (2-3) = 10 kW + 3 kVAr   ↔ ODS Load.d23
    #   arm 3 (3-1) = 20 kW + 7 kVAr   ↔ ODS Load.d31
    # The BMOPF DELTA arm convention is tm[k] → tm[(k mod n)+1], i.e. 1-2, 2-3,
    # 3-1, matching the OpenDSS bus-pair ordering above.
    net = _net_3ph_line()
    net["load"] = Dict{String,Any}(
        "dl" => Dict{String,Any}(
            "bus"           => "lb",
            "terminal_map"  => ["1", "2", "3"],
            "configuration" => "DELTA",
            "p_nom"         => [15_000.0, 10_000.0, 20_000.0],
            "q_nom"         => [ 5_000.0,  3_000.0,  7_000.0]))
    return net
end

# ── Four-wire grounding study: single-phase load, three load-bus neutral cases ──
# These exercise the ground-injection current variable at perfectly grounded and
# source-pinned neutral terminals. A single-phase phase-to-neutral load forces the
# full return current through the neutral, so the load-bus neutral condition (free
# / impedance / perfect) directly shapes the neutral-point voltage rise.

function _net_1ph_freeneutral()
    # pf_1ph_freeneutral.dss: 15 kW + 5 kVAr single-phase load lb.1 → lb.4, with
    # the load-bus neutral FREE (grounded only via the line neutral back to src).
    net = _net_3ph_line()
    net["load"] = Dict{String,Any}(
        "ld1" => Dict{String,Any}(
            "bus"           => "lb",
            "terminal_map"  => ["1", "n"],
            "configuration" => "WYE",
            "p_nom"         => [15_000.0],
            "q_nom"         => [ 5_000.0]))
    return net
end

function _net_1ph_perfectneutral()
    # pf_1ph_perfectneutral.dss: same load, but lb.4 is perfectly grounded
    # (perfectly_grounded_terminals=["n"], exact vr=vi=0). ODS hard-ties lb.4→lb.0.
    net = _net_1ph_freeneutral()
    net["bus"]["lb"]["perfectly_grounded_terminals"] = ["n"]
    return net
end

function _net_1ph_impedanceneutral()
    # pf_1ph_impedanceneutral.dss: same load, lb.4 grounded through Z = 0.2 Ω,
    # modeled as a shunt G = 1/0.2 = 5 S on the lb neutral terminal. ODS uses a
    # 0.2 Ω grounding reactor lb.4 → lb.0.
    net = _net_1ph_freeneutral()
    net["shunt"]["lbgrnd"] = Dict{String,Any}(
        "bus" => "lb", "terminal_map" => ["n"], "G_1_1" => 5.0, "B_1_1" => 0.0)
    return net
end

function _net_zip_1ph()
    # pf_zip_1ph.dss: single-phase ZIP load, distinct P and Q coefficients.
    net = _net_1ph_line()
    net["load"] = Dict{String,Any}(
        "ld1" => Dict{String,Any}(
            "bus"           => "lb",
            "terminal_map"  => ["1"],
            "configuration" => "SINGLE_PHASE",
            "p_nom"         => [15_000.0],
            "q_nom"         => [ 5_000.0],
            "model"         => "zip",
            "v_nom"         => [240.0],
            "alpha_z" => [0.5], "alpha_i" => [0.2], "alpha_p" => [0.3],
            "beta_z"  => [0.4], "beta_i"  => [0.3], "beta_p"  => [0.3]))
    return net
end

function _net_exp_1ph()
    # pf_exp_1ph.dss: single-phase exponential load, gamma_p=1.4, gamma_q=2.0.
    net = _net_1ph_line()
    net["load"] = Dict{String,Any}(
        "ld1" => Dict{String,Any}(
            "bus"           => "lb",
            "terminal_map"  => ["1"],
            "configuration" => "SINGLE_PHASE",
            "p_nom"         => [15_000.0],
            "q_nom"         => [ 5_000.0],
            "model"         => "exponential",
            "v_nom"         => [240.0],
            "gamma_p"       => [1.4],
            "gamma_q"       => [2.0]))
    return net
end

function _net_zip_3ph()
    # pf_zip_3ph.dss: unbalanced wye ZIP loads on the 4-wire branch.
    net = _net_3ph_line()
    zf() = Dict{String,Any}(
        "model" => "zip", "v_nom" => [240.0],
        "alpha_z" => [0.45], "alpha_i" => [0.25], "alpha_p" => [0.30],
        "beta_z"  => [0.40], "beta_i"  => [0.30], "beta_p"  => [0.30])
    net["load"] = Dict{String,Any}(
        "ld1" => merge(Dict{String,Any}("bus"=>"lb","terminal_map"=>["1","n"],
            "configuration"=>"WYE","p_nom"=>[15_000.0],"q_nom"=>[5_000.0]), zf()),
        "ld2" => merge(Dict{String,Any}("bus"=>"lb","terminal_map"=>["2","n"],
            "configuration"=>"WYE","p_nom"=>[10_000.0],"q_nom"=>[3_000.0]), zf()),
        "ld3" => merge(Dict{String,Any}("bus"=>"lb","terminal_map"=>["3","n"],
            "configuration"=>"WYE","p_nom"=>[20_000.0],"q_nom"=>[7_000.0]), zf()))
    return net
end

function _net_zip_delta()
    # pf_zip_delta.dss: unbalanced delta ZIP bank (line-to-line, Vnom=415).
    net = _net_3ph_line()
    net["load"] = Dict{String,Any}(
        "dl" => Dict{String,Any}(
            "bus"           => "lb",
            "terminal_map"  => ["1", "2", "3"],
            "configuration" => "DELTA",
            "p_nom"         => [15_000.0, 10_000.0, 20_000.0],
            "q_nom"         => [ 5_000.0,  3_000.0,  7_000.0],
            "model"         => "zip",
            "v_nom"         => [415.0, 415.0, 415.0],
            "alpha_z" => [0.45, 0.45, 0.45], "alpha_i" => [0.25, 0.25, 0.25],
            "alpha_p" => [0.30, 0.30, 0.30], "beta_z"  => [0.40, 0.40, 0.40],
            "beta_i"  => [0.30, 0.30, 0.30], "beta_p"  => [0.30, 0.30, 0.30]))
    return net
end

function _net_pv_4leg(p_ph::Float64, q_ph, pf)
    # pf_pv_4leg.dss: 3φ wye PVSystem on the 4-wire branch, pinned to (p_ph,q_ph)
    # per phase, or P-pinned with a power_factor profile when `pf` is given.
    net = _net_3ph_line()
    delete!(net, "load")
    inv = Dict{String,Any}(
        "bus" => "lb", "terminal_map" => ["1", "2", "3", "n"],
        "topology" => "FOUR_LEG", "prime_mover" => "PV",
        "s_max" => fill(1.0e6, 3),
        "p_min" => fill(p_ph, 3), "p_max" => fill(p_ph, 3))
    if pf === nothing
        inv["q_min"] = fill(q_ph, 3); inv["q_max"] = fill(q_ph, 3)
    else
        inv["control_profile"] = "cpf"
        net["control_profile"] = Dict{String,Any}(
            "cpf" => Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => pf)))
    end
    net["ibr"] = Dict{String,Any}("pv" => inv)
    return net
end

function _net_pv_1ph(p::Float64, q, pf)
    # pf_pv_1ph.dss: single-phase earth-return PVSystem. The SINGLE_PHASE IBR
    # references a grounded neutral terminal at lb (= V=0 ground reference).
    net = _net_1ph_line()
    delete!(net, "load")
    net["bus"]["lb"]["terminal_names"] = ["1", "n"]
    net["bus"]["lb"]["perfectly_grounded_terminals"] = ["n"]
    inv = Dict{String,Any}(
        "bus" => "lb", "terminal_map" => ["1", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "PV",
        "s_max" => [1.0e6], "p_min" => [p], "p_max" => [p])
    if pf === nothing
        inv["q_min"] = [q]; inv["q_max"] = [q]
    else
        inv["control_profile"] = "cpf"
        net["control_profile"] = Dict{String,Any}(
            "cpf" => Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => pf)))
    end
    net["ibr"] = Dict{String,Any}("pv" => inv)
    return net
end

# ── Smart-IBR droop (Volt-var / Volt-watt) validation vs OpenDSS InvControl ─
#
# A single-phase, phase-to-perfectly-grounded-neutral PVSystem with a meaningful
# single-phase load on the same bus. OpenDSS drives the droop with an InvControl
# element (iterated to a fixed point); BMOPF's smooth-ReLU droop must reproduce
# the same converged operating point and node voltages, across all three regimes
# of each characteristic (deadband, slope, saturation).
#
# AS/NZS 4777.2:2020 "Australia A" curves on a 240 V (phase-to-neutral) base.
# Breakpoints below are SI volts (BMOPF) / pu-of-rated (OpenDSS XYcurve x-axis).
const _AUSA_VV_X = [207.0, 220.0, 240.0, 258.0]   # volt-var breakpoints [V]
const _AUSA_VV_Q = [-0.60, 0.44]                  # [absorb≤0, inject≥0] frac of s_max
const _AUSA_VW_X = [253.0, 260.0]                 # volt-watt breakpoints [V]
const _AUSA_VW_P = [0.20, 1.00]                   # [p_low, p_high] frac of Pmpp
const _PV_VRATED = 240.0

# Non-obvious OpenDSS settings (validated empirically — see commit message):
#   · Set DefaultBaseFreq=50 — lock the base frequency (BMOPF models at 50 Hz);
#     the OpenDSS default otherwise rescales every reactance.
#   · Set Tolerance=1e-8 / MaxIterations — drive OpenDSS convergence far below the
#     voltage-comparison tolerance so its iteration error is not a confound.
#   · Circuit source model=ideal (stiff slack)
#   · PVSystem & Load Vminpu=0.1 Vmaxpu=2.0 — keep constant-P/Q across the sweep;
#     the default Vmaxpu≈1.1 silently rescales power above ~1.1 pu.
#   · kvarMax=kvarMaxAbs=kVA with RefReactivePower=VARMAX → VV y-axis is a
#     fraction of kVA (matches BMOPF q_ref=VAR_MAX, q_base=s_max).
#   · voltwattyaxis=PMPPPU → VW y-axis is a fraction of Pmpp (matches p_ref=P_MAX).
#   · XYcurves carry flat guard points outside [x1,xn] so OpenDSS CLAMPS instead
#     of extrapolating the end slope (BMOPF's ReLU-sum clamps).
#   · WattPriority=No → var priority on the kVA circle (Q held, P curtailed).
#   · Earth return (PV/load wye point → ground node .0): this is OpenDSS's
#     phase-to-perfectly-grounded-neutral, matching the BMOPF grounded "n"
#     terminal. (An explicit, separately-grounded neutral node instead shorts the
#     return around the line, zeroing the line drop.)
function _ods_pv_droop(; vsrc, kVA, Pmpp, load_kw, load_kvar, mode::Symbol)
    vvx = join(vcat(0.5, _AUSA_VV_X ./ _PV_VRATED, 2.0), ",")
    vvy = "0.44,0.44,0,0,-0.60,-0.60"
    vwx = join(vcat(0.5, _AUSA_VW_X ./ _PV_VRATED, 2.0), ",")
    vwy = "1.0,1.0,0.2,0.2"
    cmds = String[
        "Clear",
        "Set DefaultBaseFreq=50",   # lock base frequency (BMOPF models at 50 Hz)
        "New Circuit.c basekv=0.240 pu=$(vsrc/_PV_VRATED) angle=0 phases=1 bus1=src.1 model=ideal",
        "New Line.l1 bus1=src.1 bus2=lb.1 phases=1 length=0.5 units=km r1=0.5 x1=0.2",
        "New Load.ld bus1=lb.1 phases=1 kv=0.240 kW=$load_kw kvar=$load_kvar model=1 Vminpu=0.1 Vmaxpu=2.0",
        "New PVSystem.pv phases=1 conn=wye bus1=lb.1 kv=0.240 kVA=$kVA Pmpp=$Pmpp irradiance=1.0 " *
            "pf=1 %cutin=0 %cutout=0 VarFollowInverter=yes WattPriority=No " *
            "kvarMax=$kVA kvarMaxAbs=$kVA Vminpu=0.1 Vmaxpu=2.0",
        "New XYcurve.vv npts=6 Xarray=[$vvx] Yarray=[$vvy]",
        "New XYcurve.vw npts=4 Xarray=[$vwx] Yarray=[$vwy]"]
    ic = mode === :vv ?
        "New InvControl.ic mode=VOLTVAR vvc_curve1=vv voltage_curvex_ref=rated " *
            "RefReactivePower=VARMAX VarChangeTolerance=0.0005 VoltageChangeTolerance=1e-5" :
        mode === :vw ?
        "New InvControl.ic mode=VOLTWATT voltwatt_curve=vw voltage_curvex_ref=rated " *
            "voltwattyaxis=PMPPPU ActivePChangeTolerance=0.0005 VoltageChangeTolerance=1e-5" :
        "New InvControl.ic combimode=VV_VW vvc_curve1=vv voltwatt_curve=vw voltage_curvex_ref=rated " *
            "RefReactivePower=VARMAX voltwattyaxis=PMPPPU VarChangeTolerance=0.0005 " *
            "ActivePChangeTolerance=0.0005 VoltageChangeTolerance=1e-5"
    push!(cmds, ic)
    append!(cmds, ["Set VoltageBases=[0.240]", "CalcVoltageBases",
                   "Set Tolerance=1e-8", "Set MaxIterations=100",
                   "Set ControlMode=Static", "Set MaxControlIter=100", "Solve"])
    OpenDSSDirect.dss("Clear")
    for c in cmds
        OpenDSSDirect.dss(c)
    end
    _ods_require_converged("the inline InvControl circuit (mode $mode)"; controls=true)
    volts = _ods_node_voltages()
    OpenDSSDirect.Circuit.SetActiveElement("PVSystem.pv")
    pw = OpenDSSDirect.CktElement.Powers()
    P = -real(pw[1]) * 1e3
    Q = -imag(pw[1]) * 1e3
    return volts, P, Q
end

# Matching BMOPF network: single-phase PV (phase "1" to perfectly-grounded "n")
# plus a single-phase load on bus lb, with the Aus A droop control_profile.
function _net_pv_1ph_droop(; vsrc, kVA, Pmpp, load_kw, load_kvar, mode::Symbol,
                             p_ref::String="P_MAX")
    net = _net_1ph_line()
    delete!(net, "load")
    net["voltage_source"]["source"]["v_magnitude"] = [vsrc]
    net["voltage_source"]["source"]["cost"] = [1.0]
    net["bus"]["lb"]["terminal_names"] = ["1", "n"]
    net["bus"]["lb"]["perfectly_grounded_terminals"] = ["n"]

    net["load"] = Dict{String,Any}(
        "ld" => Dict{String,Any}(
            "bus" => "lb", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [load_kw * 1e3], "q_nom" => [load_kvar * 1e3]))

    cp = Dict{String,Any}()
    if mode === :vv || mode === :vvvw
        cp["volt_var"] = Dict{String,Any}(
            "voltage_reference" => "PN_PER_PHASE", "breakpoints" => copy(_AUSA_VV_X),
            "q_limits" => copy(_AUSA_VV_Q), "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX")
    end
    if mode === :vw || mode === :vvvw
        cp["volt_watt"] = Dict{String,Any}(
            "voltage_reference" => "PN_PER_PHASE", "breakpoints" => copy(_AUSA_VW_X),
            "p_limits" => copy(_AUSA_VW_P), "p_unit" => "VA_FRACTION", "p_ref" => p_ref)
    end
    net["control_profile"] = Dict{String,Any}("cp" => cp)
    inv = Dict{String,Any}(
        "bus" => "lb", "terminal_map" => ["1", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "PV",
        "s_max" => [kVA * 1e3], "p_min" => [0.0], "p_max" => [Pmpp * 1e3],
        "control_profile" => "cp", "cost" => [0.1])
    # Volt-watt-only: no volt_var, so pin Q=0 to mirror OpenDSS pf=1 (otherwise the
    # box-bounded reactive power is unconstrained and the OPF picks an arbitrary Q).
    if mode === :vw
        inv["q_min"] = [0.0]
        inv["q_max"] = [0.0]
    end
    net["ibr"] = Dict{String,Any}("pv" => inv)
    return net
end

# ── Three-phase per-phase droop under unbalance ─────────────────────────────────
# A 4-wire unbalanced feeder with a perfectly-grounded load-bus neutral. BMOPF
# models one FOUR_LEG IBR (per-phase droop on |V_k − V_n|, with V_n = 0).
# OpenDSS models the per-phase control as THREE independent single-phase PVSystems
# (one per phase), each with its own InvControl monitoring its own phase voltage —
# a single 3φ PVSystem would instead average the phases and output balanced power,
# which is a different control law. The grounded neutral makes phase-to-ground
# (what InvControl monitors) equal phase-to-neutral (what FOUR_LEG monitors), so
# under genuine per-phase voltage spread the two models coincide.
const _LC4_DSS = "New Linecode.4w nphases=4 units=km " *
    "Rmatrix=[0.5|0.02 0.5|0.02 0.02 0.5|0.02 0.02 0.02 0.5] " *
    "Xmatrix=[0.2|0.05 0.2|0.05 0.05 0.2|0.05 0.05 0.05 0.2] " *
    "Cmatrix=[0|0 0|0 0 0|0 0 0 0]"

function _ods_pv_3ph_droop(; vsrc, kVA, Pmpp, loads, mode::Symbol)
    vvx = join(vcat(0.5, _AUSA_VV_X ./ _PV_VRATED, 2.0), ",")
    vwx = join(vcat(0.5, _AUSA_VW_X ./ _PV_VRATED, 2.0), ",")
    cmds = String[
        "Clear",
        "Set DefaultBaseFreq=50",   # lock base frequency (BMOPF models at 50 Hz)
        "New Circuit.c basekv=$(vsrc*sqrt(3)/1000) pu=1.0 angle=0 phases=3 bus1=src.1.2.3 model=ideal",
        # Both neutrals are earthed solidly, as the BMOPF network holds them
        # (the source-bus neutral by the voltage source, lb by
        # perfectly_grounded_terminals); 1e-7 ohm keeps OpenDSS well posed. A
        # 1 milliohm bond here carried the unbalanced return and put 0.04 V
        # between the two tools (#555, #569).
        "New Reactor.gs bus1=src.4 bus2=src.0 R=1e-7 X=0",
        _LC4_DSS,
        "New Line.l1 bus1=src.1.2.3.4 bus2=lb.1.2.3.4 linecode=4w length=0.5 units=km",
        "New Reactor.gl bus1=lb.4 bus2=lb.0 R=1e-7 X=0",
        "New XYcurve.vv npts=6 Xarray=[$vvx] Yarray=[0.44,0.44,0,0,-0.60,-0.60]",
        "New XYcurve.vw npts=4 Xarray=[$vwx] Yarray=[1.0,1.0,0.2,0.2]"]
    for k in 1:3
        push!(cmds, "New Load.ld$k bus1=lb.$k.4 phases=1 kv=0.240 kW=$(loads[k]) kvar=0 " *
                    "model=1 Vminpu=0.1 Vmaxpu=2.0")
        push!(cmds, "New PVSystem.pv$k phases=1 conn=wye bus1=lb.$k.4 kv=0.240 kVA=$kVA Pmpp=$Pmpp " *
                    "irradiance=1.0 pf=1 %cutin=0 %cutout=0 VarFollowInverter=yes WattPriority=No " *
                    "kvarMax=$kVA kvarMaxAbs=$kVA Vminpu=0.1 Vmaxpu=2.0")
    end
    common = "voltage_curvex_ref=rated VoltageChangeTolerance=1e-5 PVSystemList=[pv1,pv2,pv3]"
    ic = mode === :vv ?
        "New InvControl.ic mode=VOLTVAR vvc_curve1=vv RefReactivePower=VARMAX VarChangeTolerance=0.0005 $common" :
        mode === :vw ?
        "New InvControl.ic mode=VOLTWATT voltwatt_curve=vw voltwattyaxis=PMPPPU ActivePChangeTolerance=0.0005 $common" :
        "New InvControl.ic combimode=VV_VW vvc_curve1=vv voltwatt_curve=vw RefReactivePower=VARMAX " *
            "voltwattyaxis=PMPPPU VarChangeTolerance=0.0005 ActivePChangeTolerance=0.0005 $common"
    push!(cmds, ic)
    append!(cmds, ["Set VoltageBases=[0.415]", "CalcVoltageBases",
                   "Set Tolerance=1e-8", "Set MaxIterations=100",
                   "Set ControlMode=Static", "Set MaxControlIter=200", "Solve"])
    OpenDSSDirect.dss("Clear")
    for c in cmds
        OpenDSSDirect.dss(c)
    end
    _ods_require_converged("the inline InvControl circuit (mode $mode)"; controls=true)
    d = _ods_node_voltages()
    P = zeros(3); Q = zeros(3)
    for k in 1:3
        OpenDSSDirect.Circuit.SetActiveElement("PVSystem.pv$k")
        pw = OpenDSSDirect.CktElement.Powers()
        P[k] = -real(pw[1]) * 1e3
        Q[k] = -imag(pw[1]) * 1e3
    end
    return d, P, Q
end

function _net_pv_3ph_droop(; vsrc, kVA, Pmpp, loads, mode::Symbol, vref::String="PER_PHASE")
    net = _net_3ph_line()
    delete!(net, "load")
    for k in 1:3
        net["voltage_source"]["source"]["v_magnitude"][k] = vsrc
    end
    net["voltage_source"]["source"]["cost"] = [1.0, 1.0, 1.0]
    net["bus"]["lb"]["perfectly_grounded_terminals"] = ["n"]

    net["load"] = Dict{String,Any}(
        "ld$k" => Dict{String,Any}(
            "bus" => "lb", "terminal_map" => ["$k", "n"], "configuration" => "WYE",
            "p_nom" => [loads[k] * 1e3], "q_nom" => [0.0]) for k in 1:3)

    cp = Dict{String,Any}()
    if mode === :vv || mode === :vvvw
        cp["volt_var"] = Dict{String,Any}(
            "voltage_reference" => "PN_PER_PHASE", "breakpoints" => copy(_AUSA_VV_X),
            "q_limits" => copy(_AUSA_VV_Q), "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX")
    end
    if mode === :vw || mode === :vvvw
        cp["volt_watt"] = Dict{String,Any}(
            "voltage_reference" => "PN_PER_PHASE", "breakpoints" => copy(_AUSA_VW_X),
            "p_limits" => copy(_AUSA_VW_P), "p_unit" => "VA_FRACTION", "p_ref" => "P_MAX")
    end
    net["control_profile"] = Dict{String,Any}("cp" => cp)
    inv = Dict{String,Any}(
        "bus" => "lb", "terminal_map" => ["1", "2", "3", "n"],
        "topology" => "FOUR_LEG", "prime_mover" => "PV", "voltage_aggregation" => vref,
        "s_max" => fill(kVA * 1e3, 3), "p_min" => fill(0.0, 3), "p_max" => fill(Pmpp * 1e3, 3),
        "control_profile" => "cp", "cost" => fill(0.1, 3))
    if mode === :vw
        inv["q_min"] = fill(0.0, 3)
        inv["q_max"] = fill(0.0, 3)
    end
    net["ibr"] = Dict{String,Any}("pv" => inv)
    return net
end

# ── Three-phase AVERAGE-reference droop ─────────────────────────────────────────
# The averaging counterpart of the per-phase test above. Here OpenDSS models the
# control as ONE 3φ PVSystem with ONE InvControl whose MonVoltageCalc=AVG averages
# the monitored phase voltages and injects balanced power — exactly BMOPF's
# voltage_aggregation=AVERAGE (every phase sees the mean magnitude, equal s_max ⇒ balanced
# P/Q). The same unbalanced same-bus loads that spread the phases under PER_PHASE
# now leave the two models on a common operating point: identical balanced
# injection ⇒ identical node voltages despite the per-phase voltage spread.
function _ods_pv_3ph_avg_droop(; vsrc, kVA, Pmpp, loads, mode::Symbol)
    vvx = join(vcat(0.5, _AUSA_VV_X ./ _PV_VRATED, 2.0), ",")
    vwx = join(vcat(0.5, _AUSA_VW_X ./ _PV_VRATED, 2.0), ",")
    kVA3, Pmpp3 = 3kVA, 3Pmpp                  # 3φ ratings = 3 × per-phase
    kv_ll = _PV_VRATED * sqrt(3) / 1000        # rated per-phase = _PV_VRATED exactly
    cmds = String[
        "Clear",
        "Set DefaultBaseFreq=50",   # lock base frequency (BMOPF models at 50 Hz)
        "New Circuit.c basekv=$(vsrc*sqrt(3)/1000) pu=1.0 angle=0 phases=3 bus1=src.1.2.3 model=ideal",
        # Both neutrals are earthed solidly, as the BMOPF network holds them
        # (the source-bus neutral by the voltage source, lb by
        # perfectly_grounded_terminals); 1e-7 ohm keeps OpenDSS well posed. A
        # 1 milliohm bond here carried the unbalanced return and put 0.04 V
        # between the two tools (#555, #569).
        "New Reactor.gs bus1=src.4 bus2=src.0 R=1e-7 X=0",
        _LC4_DSS,
        "New Line.l1 bus1=src.1.2.3.4 bus2=lb.1.2.3.4 linecode=4w length=0.5 units=km",
        "New Reactor.gl bus1=lb.4 bus2=lb.0 R=1e-7 X=0",
        "New XYcurve.vv npts=6 Xarray=[$vvx] Yarray=[0.44,0.44,0,0,-0.60,-0.60]",
        "New XYcurve.vw npts=4 Xarray=[$vwx] Yarray=[1.0,1.0,0.2,0.2]"]
    for k in 1:3
        push!(cmds, "New Load.ld$k bus1=lb.$k.4 phases=1 kv=0.240 kW=$(loads[k]) kvar=0 " *
                    "model=1 Vminpu=0.1 Vmaxpu=2.0")
    end
    push!(cmds, "New PVSystem.pv phases=3 conn=wye bus1=lb.1.2.3.4 kv=$kv_ll kVA=$kVA3 Pmpp=$Pmpp3 " *
                "irradiance=1.0 pf=1 %cutin=0 %cutout=0 VarFollowInverter=yes WattPriority=No " *
                "kvarMax=$kVA3 kvarMaxAbs=$kVA3 Vminpu=0.1 Vmaxpu=2.0")
    common = "voltage_curvex_ref=rated MonVoltageCalc=AVG VoltageChangeTolerance=1e-5 PVSystemList=[pv]"
    ic = mode === :vv ?
        "New InvControl.ic mode=VOLTVAR vvc_curve1=vv RefReactivePower=VARMAX VarChangeTolerance=0.0005 $common" :
        mode === :vw ?
        "New InvControl.ic mode=VOLTWATT voltwatt_curve=vw voltwattyaxis=PMPPPU ActivePChangeTolerance=0.0005 $common" :
        "New InvControl.ic combimode=VV_VW vvc_curve1=vv voltwatt_curve=vw RefReactivePower=VARMAX " *
            "voltwattyaxis=PMPPPU VarChangeTolerance=0.0005 ActivePChangeTolerance=0.0005 $common"
    push!(cmds, ic)
    append!(cmds, ["Set VoltageBases=[0.415]", "CalcVoltageBases",
                   "Set Tolerance=1e-8", "Set MaxIterations=100",
                   "Set ControlMode=Static", "Set MaxControlIter=200", "Solve"])
    OpenDSSDirect.dss("Clear")
    for c in cmds
        OpenDSSDirect.dss(c)
    end
    _ods_require_converged("the inline InvControl circuit (mode $mode)"; controls=true)
    d = _ods_node_voltages()
    OpenDSSDirect.Circuit.SetActiveElement("PVSystem.pv")
    pw = OpenDSSDirect.CktElement.Powers()       # per-phase terminal powers, phases 1..3
    P = [-real(pw[k]) * 1e3 for k in 1:3]
    Q = [-imag(pw[k]) * 1e3 for k in 1:3]
    return d, P, Q
end

# Comparison for the 3φ AVERAGE droop: BMOPF injects balanced P/Q (the averaging
# signature) and its node voltages and injections match the single 3φ OpenDSS
# PVSystem + averaging InvControl.
function _check_pv_3ph_avg_droop(params, label; atolPQ=60.0)
    Vods, Pods, Qods = _ods_pv_3ph_avg_droop(; params...)
    res = solve_opf(_net_pv_3ph_droop(; params..., vref="AVERAGE"))
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    b = res["bus"]["lb"]
    @test sqrt(b["n"]["vr"]^2 + b["n"]["vi"]^2) < 1e-6
    Pbm = Float64[]; Qbm = Float64[]
    for k in 1:3
        iv = res["ibr"]["pv"]["$k"]
        push!(Pbm, iv["pg"]); push!(Qbm, iv["qg"])
        Vbm_k = abs((b["$k"]["vr"] - b["n"]["vr"]) + im * (b["$k"]["vi"] - b["n"]["vi"]))
        Vods_k = abs(Vods["lb.$k"] - Vods["lb.4"])
        isapprox(Vbm_k, Vods_k; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL) ||
            @warn "$(label)phase $k: V BMOPF=$(round(Vbm_k,digits=4)) ODS=$(round(Vods_k,digits=4))"
        @test isapprox(Vbm_k, Vods_k; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
        @test iv["pg"] ≈ Pods[k]   atol=atolPQ
        @test iv["qg"] ≈ Qods[k]   atol=atolPQ
    end
    # Averaging signature: equal s_max + shared reference ⇒ balanced injection.
    @test maximum(Pbm) - minimum(Pbm) < 1.0
    @test maximum(Qbm) - minimum(Qbm) < 1.0
    return Pbm, Qbm
end
