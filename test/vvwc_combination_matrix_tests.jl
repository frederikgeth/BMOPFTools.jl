# Combination matrix for inverter control laws in the OPF builder.
#
# Every supported combination of droop encoding, control law, topology,
# monitored voltage, Volt-watt base, pruning, live coefficients, priority, DC
# coupling and unit system must either build with the constraint families
# the documented rules call for, per coil, and none of the others, or raise
# the specific error the rules call for. The expected families are written
# here from the rules (docs/src/opf.md, docs/src/droop_window.md,
# docs/src/spec/control-profile.md); they are not read from the builder. A
# future mode or encoding that changes what a combination stamps fails here
# unless the oracle is updated with it.
#
# Builds use a model without an optimizer, so no solver is needed and no
# solver-specific refusal (swish without a native logistic, complementarity
# without native pairs) applies; the few problem-type cells at the end solve.

using JuMP

const CM_S = 5000.0                                  # VA per coil
const CM_VV = Dict{String,Any}("breakpoints" => [207.0, 220.0, 240.0, 258.0],
    "q_limits" => [-0.6, 0.44], "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX")
const CM_VW = Dict{String,Any}("breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
    "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX")
# Declared windows of the monitored magnitudes: phase to ground, to neutral,
# phase to phase. They are chosen so that the classes differ: on the
# phase-to-neutral window the Volt-watt cap is concave (its 260 V knot is
# outside), on the phase-to-ground window it is not, and the phase-to-phase
# window lies above every knot (both laws are affine there).
const CM_WINDOW = Dict(:PG => (200.0, 262.0), :PN => (216.2, 253.0), :PP => (370.0, 440.0))
const CM_ENCODINGS = (:softplus, :quadratic_spline, :cubic_spline, :swish, :convex_hull,
                      :complementarity)
const CM_VV_FAMS = (:ibr_q_volt_var, :ibr_q_volt_var_hull_upper, :ibr_q_volt_var_hull_lower,
                    :ibr_q_volt_var_hull_equality, :ibr_q_volt_var_hinge)
const CM_VW_FAMS = (:ibr_p_volt_watt, :ibr_p_volt_watt_hull, :ibr_p_volt_watt_window_row,
                    :ibr_p_volt_watt_hinge, :ibr_p_volt_watt_hinge_epigraph)
const CM_PF_FAMS = (:ibr_power_factor,)
const CM_MINPF_FAMS = (:ibr_minimum_pf_generation, :ibr_minimum_pf_upper, :ibr_minimum_pf_lower)
const CM_ALL_FAMS = (CM_VV_FAMS..., CM_VW_FAMS..., CM_PF_FAMS..., CM_MINPF_FAMS...)

Base.@kwdef struct CMCell
    encoding::Symbol = :softplus
    law::Symbol = :vv_vw            # :vv, :vw, :vv_vw, :pf_vv, :minpf_vv
    topology::String = "SINGLE_PHASE"
    vref::String = "PN_PER_PHASE"
    vw_base::String = "S_MAX"
    prune::Bool = false
    live::Bool = false              # volt-var breakpoints from a parameter provider
    priority::Union{Nothing,String} = nothing
    dc::Symbol = :none              # :none, :isolated
    per_unit::Bool = true
end

function cm_net(c::CMCell)
    phases = c.topology == "SINGLE_PHASE" ? ["a"] : ["a", "b", "c"]
    neutral = c.topology != "THREE_LEG"
    terms = neutral ? vcat(phases, ["n"]) : phases
    n = length(terms)
    lc = Dict{String,Any}()
    for i in 1:n, j in 1:n
        lc["R_series_$(i)_$(j)"] = i == j ? 2e-4 : 0.0
        lc["X_series_$(i)_$(j)"] = i == j ? 2e-4 : 5e-5
    end
    np = length(phases)
    b = Dict{String,Any}("terminal_names" => terms,
        "v_min" => fill(CM_WINDOW[:PG][1], np), "v_max" => fill(CM_WINDOW[:PG][2], np))
    if neutral
        b["vpn_min"] = fill(CM_WINDOW[:PN][1], np); b["vpn_max"] = fill(CM_WINDOW[:PN][2], np)
    end
    if np >= 2
        npairs = np * (np - 1) ÷ 2
        b["vpp_min"] = fill(CM_WINDOW[:PP][1], npairs); b["vpp_max"] = fill(CM_WINDOW[:PP][2], npairs)
    end
    src = Dict{String,Any}("terminal_names" => terms)
    neutral && (src["perfectly_grounded_terminals"] = ["n"])
    ncoil = c.topology == "SINGLE_PHASE" ? 1 : 3
    ibr = Dict{String,Any}("bus" => "b", "terminal_map" => c.topology == "SINGLE_PHASE" ?
            ["a", "n"] : terms, "topology" => c.topology, "prime_mover" => "PV",
        "s_max" => fill(CM_S, ncoil), "p_min" => fill(0.0, ncoil), "p_max" => fill(CM_S, ncoil),
        "p_avail" => ncoil * CM_S, "control_profile" => "cp")
    if c.dc === :isolated
        ibr["dc_link_coupled"] = true; ibr["p_dc_min"] = 0.0; ibr["p_dc_max"] = ncoil * CM_S
    end
    cp = Dict{String,Any}()
    if c.law in (:vv, :vv_vw, :pf_vv, :minpf_vv)
        cp["volt_var"] = merge(deepcopy(CM_VV), Dict{String,Any}("voltage_reference" => c.vref))
    end
    if c.law in (:vw, :vv_vw)
        cp["volt_watt"] = merge(deepcopy(CM_VW), Dict{String,Any}("voltage_reference" => c.vref,
                                                                   "p_ref" => c.vw_base))
    end
    c.law === :pf_vv && (cp["power_factor"] = Dict{String,Any}("pf" => 0.95))
    c.priority === nothing || (cp["priority"] = c.priority)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => src, "b" => b),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
            "terminal_map_from" => terms, "terminal_map_to" => terms, "linecode" => "lc",
            "length" => 50.0)),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "src",
            "terminal_map" => phases, "v_magnitude" => fill(230.0, np),
            "v_angle" => np == 1 ? [0.0] : [0.0, -2pi / 3, 2pi / 3], "cost" => fill(1.0, np))),
        "control_profile" => Dict{String,Any}("cp" => cp),
        "ibr" => Dict{String,Any}("pv" => ibr))
    if c.law === :minpf_vv
        net["extras"] = Dict{String,Any}("bmopftools" => Dict{String,Any}("minimum_power_factor" =>
            Dict{String,Any}("schema" => "bmopftools.minimum_power_factor/v1",
                "ibr" => Dict{String,Any}("pv" => Dict{String,Any}(
                    "pf_min" => 0.9, "direction" => "generation", "scope" => "per_coil")))))
    end
    net
end

cm_ncoil(c) = c.topology == "SINGLE_PHASE" ? 1 : 3
cm_quantity(c) = startswith(c.vref, "PG") ? :PG : startswith(c.vref, "PP") ? :PP : :PN
# The window a coil's law reads: a SINGLE_PHASE unit's PN and PP references
# both read its coil voltage, phase to neutral.
cm_window(c) = c.topology == "SINGLE_PHASE" && cm_quantity(c) === :PP ? CM_WINDOW[:PN] :
               CM_WINDOW[cm_quantity(c)]
cm_class(c, xs, ys, law) = droop_window_restriction(xs, ys, cm_window(c)...; law=law)

# The oracle: an exception type, or per coil the families that must be present
# (with an exact count where it is known) and the set that must be absent.
function cm_expected(c::CMCell)
    c.priority == "ACTIVE" && return ArgumentError            # only REACTIVE is modeled
    c.law === :minpf_vv && c.dc !== :none && return ArgumentError   # min-PF refuses DC coupling
    # A minimum-PF policy beside a declared droop on a delta device is an
    # unsupported combination (E.INT.MINIMUM_PF_INVALID).
    c.law === :minpf_vv && c.topology == "THREE_LEG" && return ArgumentError
    c.live && c.encoding === :convex_hull && return ArgumentError   # the hull needs numbers
    droop = c.topology != "THREE_LEG" && c.law !== :pf_vv           # PF wins; no droop on delta
    has_vv = droop && c.law in (:vv, :vv_vw, :minpf_vv)
    has_vw = droop && c.law in (:vw, :vv_vw)
    want = Dict{Symbol,Union{Int,Symbol}}()     # family => count, or :some
    c.law === :pf_vv && (want[:ibr_power_factor] = 1)
    if c.law === :minpf_vv
        want[:ibr_minimum_pf_generation] = 1; want[:ibr_minimum_pf_upper] = 1
        want[:ibr_minimum_pf_lower] = 1
    end
    prune = c.prune && !(c.encoding === :convex_hull)
    if has_vv
        xs, ys = CM_VV["breakpoints"], [0.44, 0.0, 0.0, -0.6]
        cls = cm_class(c, xs, ys, :equality)
        if c.encoding === :convex_hull
            # The hull's rows must contain the law for every rounding of the
            # coil base, so a law constant on the window gets a band of two
            # rows a few ulps apart; only a law that is exactly zero there
            # (a deadband window) collapses to one equality row.
            if cls.class === :affine && cls.pieces.upper == [(0.0, 0.0)]
                want[:ibr_q_volt_var_hull_equality] = 1
            else
                want[:ibr_q_volt_var_hull_upper] = :some; want[:ibr_q_volt_var_hull_lower] = :some
            end
        else
            want[:ibr_q_volt_var] = 1
            if c.encoding === :complementarity
                # One pair per knot: every knot, or (pruned, numeric) the knots
                # strictly inside the window.
                n = prune && !c.live ? length(cls.kept) : 4
                n > 0 && (want[:ibr_q_volt_var_hinge] = n)
            end
        end
    end
    if has_vw
        xs, ys = CM_VW["breakpoints"], CM_VW["p_limits"][[2, 1]]
        cls = cm_class(c, xs, ys, :cap)
        if c.encoding === :convex_hull
            want[:ibr_p_volt_watt_hull] = :some
        elseif prune && cls.class !== :nonconvex
            want[:ibr_p_volt_watt_window_row] = :some
        else
            want[:ibr_p_volt_watt] = 1
            if c.encoding === :complementarity
                knots = prune ? cls.kept : [(knot=253.0, kink=:concave), (knot=260.0, kink=:convex)]
                conv = count(k -> k.kink === :convex, knots)
                conc = count(k -> k.kink === :concave, knots)
                conv > 0 && (want[:ibr_p_volt_watt_hinge] = conv)
                conc > 0 && (want[:ibr_p_volt_watt_hinge_epigraph] = conc)
            end
        end
    end
    return want
end

# Under the builder's one-ulp widening a knot on the window's edge is kept:
# the 253 V Volt-watt knot on the 216.2–253 V window. It is concave, so it
# stays a linear row (no pair) and the class is unchanged; only a pair count
# could differ, and concave knots have none. The oracle above uses the exact
# window, which agrees on every family and count it asserts.

function cm_build(c::CMCell)
    spec = if c.live
        keys = [OpfCoefficientKey(:controller, :control_profile, "cp", :volt_var_breakpoints, i)
                for i in 1:4]
        OpfBuildSpec(coefficient_providers=Dict(key => OpfCoefficientProvider(:MatrixTest,
            (ctx, seen, default) -> JuMP.@variable(opf_model(ctx), set=JuMP.Parameter(default)))
            for key in keys))
    else
        OpfBuildSpec()
    end
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        build_opf_model(cm_net(c); model=JuMP.Model(), kcl_guard=false, add_objective=false,
                        droop_encoding=c.encoding, droop_pruning=c.prune, build_spec=spec,
                        per_unit=c.per_unit)
    end
end

# Families stamped per coil (index (id, coil, ...)), counted.
function cm_stamped(ctx, coil)
    counts = Dict{Symbol,Int}()
    for key in opf_object_keys(ctx; kind=:constraint)
        key.family in CM_ALL_FAMS || continue
        idx = key.index
        idx isa Tuple && length(idx) >= 2 && idx[1] == "pv" && idx[2] == coil || continue
        counts[key.family] = get(counts, key.family, 0) + 1
    end
    counts
end

function cm_check(c::CMCell)
    want = cm_expected(c)
    if want isa Type
        @test_throws want cm_build(c)
        return
    end
    ctx = cm_build(c)
    for coil in 1:cm_ncoil(c)
        got = cm_stamped(ctx, coil)
        ok = keys(got) == keys(want) &&
             all(f -> want[f] === :some ? got[f] >= 1 : got[f] == want[f], keys(want))
        ok || @info "combination mismatch" c coil want got
        @test ok
    end
end

@testset "Inverter control-law combination matrix" begin
    @testset "encoding × law × topology" begin
        for e in CM_ENCODINGS, law in (:vv, :vw, :vv_vw, :pf_vv, :minpf_vv),
            t in ("SINGLE_PHASE", "FOUR_LEG", "THREE_LEG")
            cm_check(CMCell(encoding=e, law=law, topology=t))
        end
    end
    @testset "monitored voltage × topology × encoding × pruning" begin
        for v in ("PN_PER_PHASE", "PG_PER_PHASE", "PP_PER_PHASE", "PN_AVERAGED",
                  "PG_AVERAGED", "PP_AVERAGED"),
            t in ("SINGLE_PHASE", "FOUR_LEG"), e in (:softplus, :convex_hull, :complementarity),
            p in (false, true)
            cm_check(CMCell(encoding=e, vref=v, topology=t, prune=p))
        end
    end
    @testset "volt-watt base × encoding × pruning" begin
        for base in ("S_MAX", "P_MAX", "P_AVAILABLE"), e in CM_ENCODINGS, p in (false, true)
            cm_check(CMCell(encoding=e, law=:vw, topology="FOUR_LEG", vw_base=base, prune=p))
        end
    end
    @testset "live coefficients × encoding × pruning" begin
        for e in CM_ENCODINGS, p in (false, true)
            cm_check(CMCell(encoding=e, live=true, prune=p))
        end
    end
    @testset "priority, DC coupling and unit system" begin
        for e in (:softplus, :complementarity), pr in ("REACTIVE", "ACTIVE")
            cm_check(CMCell(encoding=e, priority=pr))
        end
        for e in (:softplus, :convex_hull), law in (:vv_vw, :minpf_vv)
            cm_check(CMCell(encoding=e, law=law, topology="FOUR_LEG", dc=:isolated))
        end
        for e in CM_ENCODINGS, p in (false, true)
            cm_check(CMCell(encoding=e, per_unit=false, prune=p))
        end
    end
end

if isdefined(@__MODULE__, :Ipopt)
    @testset "Inverter control-law combinations by problem type" begin
        opts = ("tol" => 1e-8, "print_level" => 0)
        quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
        for t in ("SINGLE_PHASE", "FOUR_LEG")
            net = cm_net(CMCell(topology=t))
            # A power flow needs fixed setpoints and refuses the hull and ACTIVE.
            for inv in values(net["ibr"]); inv["p_min"] = copy(inv["p_max"]) .* 0.5
                inv["p_max"] = copy(inv["p_min"]); end
            for e in (:softplus, :quadratic_spline, :cubic_spline)
                @test quiet(() -> solve_pf(net; droop_encoding=e,
                    solver_options=opts))["termination_status"] in SOLVED_STATUSES
            end
            @test_throws ArgumentError quiet(() -> solve_pf(net; droop_encoding=:convex_hull))
            active = deepcopy(net); active["control_profile"]["cp"]["priority"] = "ACTIVE"
            @test_throws ArgumentError quiet(() -> solve_pf(active))
            # Feasibility OPF under a smooth encoding, the hull and pruning.
            onet = cm_net(CMCell(topology=t))
            for (e, p) in ((:softplus, false), (:convex_hull, false), (:cubic_spline, true))
                @test quiet(() -> solve_feasibility_opf(onet; droop_encoding=e, droop_pruning=p,
                    solver_options=opts))["termination_status"] in SOLVED_STATUSES
            end
        end
    end
end
