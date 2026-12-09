# Closed-form fixture for the per-unit power-flow tolerance tests (issue #561),
# shared by test/pf_square_tolerance_tests.jl (Ipopt) and
# test/pounce_engine_tests.jl. See the former for the derivation.
#
# A 230 V source feeds a constant-power load through a purely resistive line of
# R = 0.05 Ω. The delivered power P = V_s I - R I² is at most V_s² / (4R) =
# 264.5 kW; above that no power-flow solution exists.

const PFSQ_R = 0.05                     # Ω, series resistance of the line
const PFSQ_VS = 230.0                   # V, source voltage
const PFSQ_PMAX = PFSQ_VS^2 / (4 * PFSQ_R)   # W, voltage-collapse limit
# Load in excess of the collapse limit: inside the 100 W that Ipopt's default
# `constr_viol_tol` (1e-4 pu at 1 MVA) accepts, far above the 0.01 W of the
# per-unit default 1e-8.
const PFSQ_EXCESS = 50.0                # W
# Load below the collapse limit, for a solvable case close to the nose where
# Newton's method converges slowly.
const PFSQ_MARGIN = 20.0                # W
# Bound on the recomputed power mismatch of a solved per-unit power flow at
# the default 1 MVA base: ten times the 0.01 W that `constr_viol_tol = 1e-8` admits on one row at a
# 1 MVA base, since the recomputation passes through the line and load rows;
# four orders of magnitude below the 100 W the previous default admitted.
const PFSQ_RESIDUAL_W = 0.1
# A power base far above the feeder's size. The per-unit tolerances are in
# model coordinates, so at this base 1e-8 pu is 10 W (issue #561 stays open
# for a base-independent check).
const PFSQ_LARGE_BASE = 1e9             # VA
# Load in excess of the collapse limit for the large-base case: above
# PFSQ_RESIDUAL_W, below the 10 W that 1e-8 pu is at PFSQ_LARGE_BASE.
const PFSQ_LARGE_BASE_EXCESS = 5.0      # W
# The shortfall a solved status may hide at a base is about tolerance × base
# per row; the recomputation passes through two rows (line and load).
const PFSQ_ROWS = 2
# The statuses that report no power-flow solution.
const PFSQ_REJECTED = ("LOCALLY_INFEASIBLE", "INFEASIBLE")
# The per-unit default `solve_pf` sets (issue #561), and Ipopt's documented
# default `constr_viol_tol`.
const PFSQ_DEFAULT_TOL = 1e-8
const PFSQ_IPOPT_DEFAULT_TOL = 1e-4

function pfsq_net(P)
    parse_bmopf("""
    {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$(PFSQ_VS)],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$(PFSQ_R)}},
     "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1"],
                  "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                   "p_nom":[$(P)],"q_nom":[0.0]}}}
    """; from_string=true)
end

pfsq_v(res, bus) = complex(res["bus"][bus]["1"]["vr"], res["bus"][bus]["1"]["vi"])
pfsq_delivered(res) = (vb = pfsq_v(res, "b");
                       real(vb * conj((pfsq_v(res, "src") - vb) / PFSQ_R)))

# The raw `constr_viol_tol` on the model as built, or `nothing` if unset.
function pfsq_constr_viol_tol(; kwargs...)
    seen = Ref{Any}(nothing)
    hook(ctx) = (seen[] = try
        JuMP.get_attribute(ctx.model, "constr_viol_tol")
    catch err
        err isa KeyError || err isa MOI.GetAttributeNotAllowed || rethrow()
        nothing
    end)
    solve_pf(pfsq_net(8000.0); model_hook! = hook, kwargs...)
    return seen[]
end
