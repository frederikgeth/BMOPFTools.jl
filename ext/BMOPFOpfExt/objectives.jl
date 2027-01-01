# Objective building blocks.
#
# Composable, individually registered objective terms so a caller can express
# "minimize losses", "minimize unbalance at these buses", "minimize the worst
# bus" — alone or in a weighted combination — without hand-writing the
# expressions or having to know the engine's variable layout.
#
# ── Which norm? ────────────────────────────────────────────────────────────────
# Every term that penalizes a COMPLEX quantity (a sequence voltage, a neutral
# current, a setpoint deviation) has to reduce a phasor to a scalar. Three
# reductions are offered, and the choice is a modeling decision with real
# consequences, not an implementation detail:
#
#   :squared    Σ (xᵢ² + yᵢ²)          L2. Smooth, exact, cheapest, most
#                                      reliable. Spreads the penalty across all
#                                      targets. THE DEFAULT.
#   :magnitude  Σ ‖(xᵢ, yᵢ)‖₂          L1 over per-element 2-norms — the
#                                      group-lasso norm. Drives individual
#                                      targets to (near) zero rather than
#                                      shrinking all of them: use it when you
#                                      want "fix these few" rather than "improve
#                                      everything a little". Smoothed; see below.
#   :max        maxᵢ (xᵢ² + yᵢ²)       L∞ / minimax. Exact via an epigraph over
#                                      SQUARED magnitudes — `max` is monotone
#                                      under squaring, so no root is needed. The
#                                      epigraph variable enters linearly but each
#                                      constraint is a convex quadratic, and it is
#                                      exact only while MINIMIZED (see valid_sense).
#
# Never reduce a complex quantity componentwise (|x| + |y|): that is not
# rotation-invariant, so the answer would depend on the phase reference. It is a
# bug, not a modeling choice. `:magnitude` sums per-element 2-norms precisely to
# avoid this.
#
# ── Why :magnitude is smoothed rather than an exact cone ───────────────────────
# The textbook exact form of a minimized norm is the epigraph
# `min t s.t. x² + y² ≤ t²`, tight because nothing rewards inflating `t`. It is
# NOT used here. Measured over 40 configurations (5 load unbalances × 4
# compensator ratings × both unit modes) on an unbalanced 4-wire LV feeder — see
# `bench/sequence_objective_norms.jl`:
#
#   formulation          converged   median iters   max iters
#   :squared                 40/40             21          28
#   :magnitude (ε=1e-3)      40/40             19          59
#   epigraph                 37/40             40         304
#   :magnitude (ε=1e-9)      27/40            116        3000
#
# The epigraph reports `LOCALLY_INFEASIBLE` on 3/40, all high-compensator-
# authority cases. The shifted norm at a sensibly-sized ε never failed. This
# project ranks convergence reliability above wall clock, so `:magnitude` is the
# smoothed form.
#
# SCOPE: one case family, one solver (Ipopt), default tolerance. Enough to
# choose between the alternatives tried and to justify the defaults; NOT a
# general claim about arbitrary networks or solvers. The benchmark prints its
# own environment and re-runs in seconds.
#
# ── ε is a conditioning knob, and its safe range depends on the use ────────────
# `smooth_norm` approximates ‖·‖₂ by √(x² + y² + ε²) − ε, a uniform ε-accurate
# UNDERestimator: 0 ≤ ‖·‖₂ − smooth_norm ≤ ε, with equality at the origin. It is
# C^∞ everywhere including the origin, where the exact norm's AD gradient is
# 0/0 and the epigraph's constraint gradient vanishes.
#
# There are two regimes, and guidance that is correct in one is wrong in the
# other:
#
#   The norm IS the objective (this file's `:magnitude` terms). The solver's
#   endgame happens inside the smoothed region of width ε, so ε controls
#   conditioning directly. Measured: ε_rel 1e-2…1e-4 converges in ~20 iterations;
#   1e-6 costs ~4×; 1e-9 fails outright on a third of cases. Use a LARGE ε.
#   The accuracy price is irrelevant — ε_rel = 1e-2 still resolves |V₂| to
#   ~1e-7 V against an EN 50160 VUF limit of ~4.6 V on a 230 V base.
#
#   The norm is a COEFFICIENT in a term whose optimum is not at zero (e.g. a
#   current-linear conduction loss a·|I|, PowerOptLab's use). The solver never
#   enters the smoothed region, ε is invisible to conditioning, and it can be
#   made as small as the accuracy target wants. Upstream measurements there
#   report iteration counts identical from ε_rel 1e-2 down to 1e-18.
#
# Do not copy an ε policy across that boundary in either direction.
#
# ε must be strictly positive: at an exactly-zero argument the exact norm's AD
# gradient is 0/0 and Ipopt rejects the model (INVALID_MODEL) before the barrier
# reformulation can introduce any slack.
#
# ── Warning: ε in a weighted combination ───────────────────────────────────────
# For a pure norm objective ε does not move the minimizer — √(x²+ε²) − ε is
# still minimized at x = 0 — it only flattens the gradient near zero, which
# stops the solver a little earlier and looser. In a WEIGHTED combination such
# as `generation_cost + λ · unbalance`, that flattened gradient competes against
# the other term, so ε does shift the trade-off point. Treat ε as part of the
# model there, and report it alongside λ.
#
# ── Traps, kept so they are not reintroduced ──────────────────────────────────
# Each of these was a live bug or a wrong assumption during this file's
# development. The user-facing versions are in docs/src/objectives.md under
# "Pitfalls"; these are the implementation-level notes.
#
#  1. eps must be sized from the quantity's CHARACTERISTIC MAGNITUDE
#     (`_quantity_scale`), never from the working->physical CONVERSION FACTOR
#     (`opf_physical_scale`). They coincide numerically in per-unit and differ by
#     ~230x in SI, so confusing them makes one specification give two answers.
#     The two helpers are deliberately separate and documented against each other.
#
#  2. A smoothed norm must NOT appear inside a ratio. `smooth_norm` subtracts eps,
#     so a ratio of two of them is (|V2|-eps)/(|V1|-eps). At an eps sized for
#     conditioning that is a >40% error on VUF. `opf_vuf_term` is the squared
#     ratio for exactly this reason -- if anyone "improves" it to use
#     `smooth_norm`, this is why they should not.
#
#  3. One eps_rel is not a global constant: see the two-regime note above.
#     PowerOptLab's policy (anchor a decade under solver tol) fails 13/40 here.
#
#  4. `smooth_norm` can return a tiny NEGATIVE value (~-1e-19*scale) at an
#     exactly-zero argument, because sqrt(eps^2) need not round-trip to eps.
#     Do not assert strict non-negativity on it.
#
#  5. The <= eps accuracy bound is exact in real arithmetic and holds only to
#     ROUNDING in Float64: the resolution is the ulp of the result, not of eps.
#     At (1e6,1e6) with eps=1e-6 one ulp is ~2.3e-10.
#
#  6. Loss, |V2| and VUF are all small differences of large numbers, so the
#     engine's ~1e-8 per-unit/SI agreement on voltages shows up as ~1e-4..1e-6 in
#     them. Tests comparing unit modes on these quantities must not use tight
#     tolerances; that is the quantity, not a defect.
#
#  7. Callers of `build_opf_model` must call `enforce_kcl!` before solving. Its
#     omission is silent and yields a disconnected network in which any voltage
#     objective is trivially zero. See issue #371.
#
# Background.
#   Nesterov, "Smooth minimization of non-smooth functions", Math. Program. 103,
#     127–152 (2005) — the O(μ) accuracy versus O(1/μ) gradient-Lipschitz
#     trade-off that the two regimes above are two ends of.
#   Chen & Mangasarian, "A class of smoothing functions for nonlinear and mixed
#     complementarity problems", Comput. Optim. Appl. 5, 97–138 (1996).

# Default relative smoothing for a MINIMIZED norm. Chosen from the measurements
# above, not from solver tolerance: see the two-regime note.
const _SMOOTH_NORM_EPS_REL = 1e-3

"""
    smooth_norm_value(x, y, eps) -> Float64

Plain-number evaluation of the shifted smooth norm `√(x² + y² + ε²) − ε`, for
tests and post-solve reporting. Mirrors the JuMP expression built by
[`smooth_norm`](@ref) exactly.
"""
smooth_norm_value(x::Real, y::Real, eps::Real) =
    sqrt(Float64(x)^2 + Float64(y)^2 + Float64(eps)^2) - Float64(eps)

"""
    BMOPFTools.smooth_norm(ctx, x, y; scale, eps_rel=1e-3, annotate=true, name="")

Smooth 2-norm `√(x² + y² + ε²) − ε` of the complex quantity `(x, y)`, as a JuMP
**expression** on `ctx`'s model. `x`/`y` may be variables, affine expressions, or
numbers in the model's working units.

Returns an expression, not a lifted variable with an auxiliary equality. Both
compute the same function, but the lifted form puts a possibly-tiny magnitude
inside a squared equality whose residual tolerance is absolute, and the
expression form adds no variable and no constraint.

# Sizing ε
`ε = eps_rel · scale`, where `scale` is the quantity's characteristic magnitude
**in the model's working units** — a conductor rating for a current, a nominal
voltage for a voltage. Declaring ε relative to the quantity's own scale makes
the relative smoothing identical across a heterogeneous fleet (an absolute ε
penalizes small devices) and identical in SI and per-unit, provided `scale` is
expressed in the same units as `x`/`y`. In per-unit that usually means
`scale = 1.0`; in SI, the physical rating. `ctx.bases` carries the conversion.

`eps_rel` defaults to `$(_SMOOTH_NORM_EPS_REL)`, which is right when this norm is
being **minimized**. When the norm is instead a coefficient in a term whose
optimum is away from zero, a far smaller `eps_rel` is free. The file-level
comment in `ext/BMOPFOpfExt/objectives.jl` gives the measurements behind both.

# Accuracy
Uniform one-sided error: `0 ≤ ‖(x,y)‖₂ − smooth_norm(x,y) ≤ ε`, with equality at
the origin. The approximation always UNDERestimates, so a penalty built on it is
biased low by at most `ε` per term — a closed-form budget, not a tuning knob.

# Differentiability
`annotate=true` records a differentiability annotation on `ctx` naming this
smoothing, so `opf_differentiability_annotations` and `opf_research_hashes`
report it rather than leaving a silent approximation in the model.
"""
function BMOPFTools.smooth_norm(ctx::OpfContext, x, y;
                                scale::Real,
                                eps_rel::Real = _SMOOTH_NORM_EPS_REL,
                                annotate::Bool = true,
                                name::AbstractString = "")
    scale > 0 || throw(ArgumentError(
        "smooth_norm: `scale` must be strictly positive, got $scale. It is the " *
        "quantity's characteristic magnitude in the model's working units and " *
        "sets ε = eps_rel · scale."))
    eps_rel > 0 || throw(ArgumentError(
        "smooth_norm: `eps_rel` must be strictly positive, got $eps_rel. At an " *
        "exactly-zero argument the unsmoothed norm's AD gradient is 0/0 and " *
        "Ipopt rejects the model outright."))
    eps = Float64(eps_rel) * Float64(scale)
    if annotate
        label = isempty(name) ? "smooth_norm" : "smooth_norm[$name]"
        # `:nonsmooth_operator` marks the SITE: an exact 2-norm here would be
        # nonsmooth at the origin. The surrogate stamped in its place is
        # C^infinity, hence `blocking=false` — this is a reproducibility record
        # of an approximation and its epsilon, not an AD hazard.
        BMOPFTools.register_opf_differentiability_annotation!(
            ctx, Symbol("$(label)@eps=$(eps)");
            kind = :nonsmooth_operator,
            description = "2-norm replaced by the shifted smooth norm " *
                          "sqrt(x^2 + y^2 + eps^2) - eps (eps = $(eps), " *
                          "eps_rel = $(eps_rel), scale = $(scale)); " *
                          "underestimates the exact norm by at most eps. The " *
                          "surrogate is differentiable everywhere; eps is baked " *
                          "in as a constant and must not be made a parameter.",
            owner = :BMOPFTools,
            blocking = false,
            metadata = Dict("eps" => eps, "eps_rel" => Float64(eps_rel),
                            "scale" => Float64(scale), "form" => "shifted_2norm"),
            replace = true)
    end
    return JuMP.@expression(ctx.model, sqrt(x^2 + y^2 + eps^2) - eps)
end

"""
    BMOPFTools.smooth_norm(ctx, components; scale, eps_rel=1e-3, annotate=true,
                           name="")

Smooth 2-norm of a VECTOR of components, `sqrt(Σ cᵢ² + ε²) − ε`.

The two-argument method is the complex-scalar case; this one groups an arbitrary
set of components under a single norm. That distinction is what makes
group-level sparsity possible: penalizing `‖(Δp₁, Δq₁, Δp₂, Δq₂, Δp₃, Δq₃)‖₂`
for one device drives the WHOLE DEVICE to zero or not at all, whereas summing
per-phase norms would let a device move on one phase and idle on the others.

Same accuracy contract: underestimates the exact norm by at most `ε`, with
equality at the origin.
"""
function BMOPFTools.smooth_norm(ctx::OpfContext, components::AbstractVector;
                                scale::Real,
                                eps_rel::Real = _SMOOTH_NORM_EPS_REL,
                                annotate::Bool = true,
                                name::AbstractString = "")
    isempty(components) && throw(ArgumentError(
        "smooth_norm: no components to take a norm of."))
    scale > 0 || throw(ArgumentError(
        "smooth_norm: `scale` must be strictly positive, got $scale."))
    eps_rel > 0 || throw(ArgumentError(
        "smooth_norm: `eps_rel` must be strictly positive, got $eps_rel."))
    eps = Float64(eps_rel) * Float64(scale)
    if annotate
        label = isempty(name) ? "smooth_norm_group" : "smooth_norm_group[$name]"
        BMOPFTools.register_opf_differentiability_annotation!(
            ctx, Symbol("$(label)@eps=$(eps)");
            kind = :nonsmooth_operator,
            description = "grouped 2-norm over $(length(components)) components " *
                          "replaced by sqrt(sum(c^2) + eps^2) - eps (eps = $(eps)); " *
                          "underestimates the exact norm by at most eps.",
            owner = :BMOPFTools, blocking = false,
            metadata = Dict("eps" => eps, "eps_rel" => Float64(eps_rel),
                            "scale" => Float64(scale),
                            "n_components" => length(components),
                            "form" => "shifted_group_2norm"),
            replace = true)
    end
    return JuMP.@expression(ctx.model,
        sqrt(sum(c^2 for c in components) + eps^2) - eps)
end

# ── Symmetrical components ────────────────────────────────────────────────────
# One definition of V₀/V₁/V₂, shared by the bus sequence BOUNDS
# (`vpos_min`/`vpos_max`/`vneg_max`/`vzero_max`, see `bus.jl`) and by the
# sequence objective terms below. Two independent copies of the Fortescue
# transform would be free to drift apart, and a bound that disagreed with the
# objective penalizing the same quantity is the kind of inconsistency nothing
# would catch.
#
# α = exp(j2π/3): Re(α) = −0.5, Im(α) = √3/2
#   V₀ = (Va + Vb + Vc)/3          zero sequence
#   V₁ = (Va + α·Vb + α²·Vc)/3     positive sequence
#   V₂ = (Va + α²·Vb + α·Vc)/3     negative sequence
#
# The transform is LINEAR in the rectangular voltage variables, so every
# component comes back as an affine expression: `:squared` penalties on them are
# plain quadratics, and only `:magnitude` needs `smooth_norm`.

const _SEQUENCE_COMPONENTS = (:zero, :positive, :negative)

"""
    _sequence_voltage_terms(model, vr, vi, bid, phase_all, neutral, grounded)

Return `(zero=(re,im), positive=(re,im), negative=(re,im))` for a three-phase
bus, as affine JuMP expressions.

The transform's input is the phase-to-NEUTRAL voltage when the bus has a
floating neutral, and the phase-to-ground voltage otherwise (grounded neutral,
or no neutral at all). Using phase-to-ground on a bus whose neutral floats would
fold the neutral displacement into the zero-sequence component and report
unbalance that the phase conductors do not actually see.

`phase_all` must be all three phase terminals in the order of `_phase_order`; the
symmetrical-component transform is defined over the full set, so a
grounded/source-fixed phase is still included (it is a legitimate zero).
"""
function _sequence_voltage_terms(model, vr, vi, bid, phase_all, neutral, grounded)
    length(phase_all) == 3 || throw(ArgumentError(
        "symmetrical components need exactly 3 phase terminals at bus '$bid', " *
        "got $(length(phase_all)): $(phase_all)"))
    s3 = sqrt(3.0) / 2.0
    neutral_floating = neutral !== nothing && !((bid, neutral) in grounded)
    dv(t) = neutral_floating ?
        (JuMP.@expression(model, vr[(bid,t)] - vr[(bid,neutral)]),
         JuMP.@expression(model, vi[(bid,t)] - vi[(bid,neutral)])) :
        (vr[(bid,t)], vi[(bid,t)])
    (dvr1, dvi1) = dv(phase_all[1])
    (dvr2, dvi2) = dv(phase_all[2])
    (dvr3, dvi3) = dv(phase_all[3])
    return (
        zero = (JuMP.@expression(model, (dvr1 + dvr2 + dvr3) / 3),
                JuMP.@expression(model, (dvi1 + dvi2 + dvi3) / 3)),
        positive = (
            JuMP.@expression(model, (dvr1 - 0.5*dvr2 - s3*dvi2 - 0.5*dvr3 + s3*dvi3) / 3),
            JuMP.@expression(model, (dvi1 + s3*dvr2 - 0.5*dvi2 - s3*dvr3 - 0.5*dvi3) / 3)),
        negative = (
            JuMP.@expression(model, (dvr1 - 0.5*dvr2 + s3*dvi2 - 0.5*dvr3 - s3*dvi3) / 3),
            JuMP.@expression(model, (dvi1 - s3*dvr2 - 0.5*dvi2 + s3*dvr3 - 0.5*dvi3) / 3)),
    )
end

"""
    BMOPFTools.opf_sequence_voltage(ctx, bus; component=:negative) -> (re, im)

Symmetrical-component voltage at `bus` as a pair of affine JuMP expressions in
the model's working units. `component` is `:zero`, `:positive`, or `:negative`.

The same expressions the bus sequence bounds (`vneg_max`, `vzero_max`,
`vpos_min`/`vpos_max`) are built from, so a penalty and a limit on the same
quantity cannot disagree.

Reference: phase-to-neutral where the bus neutral floats, phase-to-ground
otherwise. Requires a three-phase bus — symmetrical components are not defined
over a partial phase set, and this throws rather than silently reporting the
unbalance of an imagined three-phase bus.

The phases are in the order a, b, c of the voltage source, traced to the bus
(`BMOPFTools._SequenceOrder`), whatever the order of `terminal_names`.

The transform is linear, so `re`/`im` are affine: `re^2 + im^2` is an exact
smooth quadratic and needs no smoothing. Only a MAGNITUDE penalty (`|V₂|`
rather than `|V₂|²`) needs [`smooth_norm`](@ref).
"""
function BMOPFTools.opf_sequence_voltage(ctx::OpfContext, bus::AbstractString;
                                         component::Symbol = :negative)
    component in _SEQUENCE_COMPONENTS || throw(ArgumentError(
        "unknown sequence component '$component'; expected one of " *
        join(_SEQUENCE_COMPONENTS, ", ")))
    bus_dict = get(get(ctx.net, "bus", Dict{String,Any}()), bus, nothing)
    bus_dict isa AbstractDict || throw(ArgumentError(
        "bus '$bus' is not in the network"))
    terminals = get(ctx.bus_terminals, bus, String[])
    neutral   = BMOPFTools._neutral_terminal(bus_dict)
    earth     = BMOPFTools._earth_labels(ctx.net)
    phase_all = [t for t in terminals if t != neutral && !(t in earth)]
    terms = _sequence_voltage_terms(ctx.model, ctx.vars[:vr], ctx.vars[:vi],
                                    bus, _phase_order(ctx, bus, phase_all),
                                    neutral, ctx.grounded)
    return getfield(terms, component)
end

# Three phase terminals of `bus` in the order the sequence components take them. The
# tracing is done once per context. Any other number of phases is returned as it is, for
# the caller to refuse.
function _phase_order(ctx::OpfContext, bus, phases)
    length(phases) == 3 || return phases
    order = get!(() -> BMOPFTools._SequenceOrder(ctx.net), ctx.extension_state,
                 :BMOPFToolsSequenceOrder)
    first(order(String(bus), phases))
end

# ── Network losses ────────────────────────────────────────────────────────────
# Active loss in a two-port element, from the same per-device terminal-injection
# ledger `results.jl` uses post-solve, so the element loss in the objective and
# the loss the result reports are the same quantity by construction (shunts are
# not in that ledger; see `_shunt_loss_expr`):
#
#     S_loss = Σ_terminals V · conj(I_into_element),   I_into_element = −I_into_bus
#     P_loss = Σ_terminals −(vr·cr + vi·ci)
#
# BILINEAR in (V, I), hence an exact smooth quadratic. A loss objective needs no
# smoothing and no magnitude: `smooth_norm` has no business here. (Semiconductor
# CONDUCTION loss is different — it is linear in |I| and does need the norm, but
# that is a device model, not a network loss.)
#
# Grounded terminals contribute V = 0 and are dropped, matching `_branch_loss`.
# In per-unit each term carries the per-bus power base over the system base, so
# a network with heterogeneous bus bases totals correctly.

# Two-port blocks: exactly those `results.jl` totals into `result["losses"]`.
# Switches are not among them: `branch.jl` calls `_kcl_add!` for a switch WITHOUT
# a ledger `entry`, so `ctx.branch_inj["switch"]` is always empty and offering
# "switch" here would be a silent no-op that always contributes exactly zero.
#
# DC branches ARE a loss block. Their I²R is real network loss, and leaving it
# out made a "minimum loss" objective blind to DC conductors: it would push
# current through a resistive DC tie for free and report a lower loss while the
# source supplied more power. They carry no AC ledger entry, so their loss is
# written directly as Σ_k (v_from,k − v_to,k)·i_k (see `_dc_branch_loss_expr`).
#
# BMOPF models a switch as an ideal closure -- a voltage equality with no series
# impedance -- so its loss is identically zero by construction and there is
# nothing to report. Asking for it is rejected rather than answered with a zero
# that looks like a measurement.
const _BRANCH_LOSS_BLOCKS = ("line", "transformer", "dc_branch")

# Standalone shunts dissipate real power as well: an earth electrode or a
# neutral-grounding resistor is a `shunt`. Leaving them out made the current
# through an electrode free, so a loss objective moved return current from the
# neutral into the earth (#895). `result["losses"]` covers the branches only; the
# shunt part is `p_shunt` in the solution summary, which leaves out the same
# transformer-core shunts as `_standalone_shunts`.
const _LOSS_BLOCKS = (_BRANCH_LOSS_BLOCKS..., "shunt")

const _SWITCH_LOSS_NOTE = "BMOPF models a switch as an ideal closure with no " *
    "series impedance, so it has no loss to report."

# Shunts whose dissipation is their own. A shunt that stands for a transformer
# core is recorded in that transformer's ledger entry and counted there.
function _standalone_shunts(net)
    core = BMOPFTools._core_shunt_owners(net)
    return [string(id) => sh for (id, sh) in _ordered(get(net, "shunt", Dict()))
            if sh isa AbstractDict && !haskey(core, string(id))]
end

"""
    _shunt_admittance(ctx, shunt) -> (terminals, Y, entry_size, n_entries)

Admittance matrix `Y = G + jB` of a shunt between the terminals that can
dissipate, in the working units of its bus. Terminals that the bus does not
declare, and perfectly grounded ones (V = 0), are left out.

A terminal listed twice in `terminal_map` adds its entries. `entry_size` holds,
for G and B separately, the sum of the magnitudes added (as a complex matrix),
and `n_entries` how many were added, so that the rounding of a sum can be
bounded.
"""
function _shunt_admittance(ctx::OpfContext, shunt)
    bus = String(get(shunt, "bus", ""))
    tm = string.(get(shunt, "terminal_map", String[]))
    G = _pkm(shunt, "G_"); B = _pkm(shunt, "B_")
    at(M, k, j) = M !== nothing && k <= size(M, 1) && j <= size(M, 2) ? M[k, j] : 0.0
    live = unique(t for t in tm
                  if haskey(ctx.vars[:vr], (bus, t)) && !((bus, t) in ctx.grounded))
    position = Dict(t => i for (i, t) in enumerate(live))
    Y = zeros(ComplexF64, length(live), length(live))
    entry_size = zero(Y)
    n_entries = zeros(Int, size(Y))
    for (k, tk) in enumerate(tm), (j, tj) in enumerate(tm)
        haskey(position, tk) && haskey(position, tj) || continue
        row, col = position[tk], position[tj]
        g, b = at(G, k, j), at(B, k, j)
        Y[row, col] += complex(g, b)
        entry_size[row, col] += complex(abs(g), abs(b))
        n_entries[row, col] += 1
    end
    return live, Y, entry_size, n_entries
end

# Matrix H of the active power Re(Vᴴ Y V) = Vᴴ H V: the symmetric part of G plus
# j times the antisymmetric part of B, so a shunt with G = 0 and a symmetric B
# gives exactly zero.
_dissipation_matrix(Y) = (Y + Y') / 2

"""
    _shunt_loss_expr(ctx, shunt) -> JuMP.QuadExpr

Active power dissipated in one shunt, `Re(Vᴴ Y V)` over its whole admittance
matrix, in the model's working units on the SYSTEM power base. Quadratic in the
existing voltage variables; no variable is added.
"""
function _shunt_loss_expr(ctx::OpfContext, shunt)
    bus = String(get(shunt, "bus", ""))
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    terminals, Y, _, _ = _shunt_admittance(ctx, shunt)
    H = _dissipation_matrix(Y)
    w = ctx.bases === nothing ? 1.0 :
        _ac_power_base(ctx.bases, bus) / ctx.bases.s_base
    expr = JuMP.QuadExpr()
    for j in eachindex(terminals), k in 1:j
        vrk = vr[(bus, terminals[k])]; vik = vi[(bus, terminals[k])]
        vrj = vr[(bus, terminals[j])]; vij = vi[(bus, terminals[j])]
        g = w * real(H[k, j]) * (k == j ? 1 : 2)
        if !iszero(g)
            JuMP.add_to_expression!(expr, g, vrk, vrj)
            JuMP.add_to_expression!(expr, g, vik, vij)
        end
        # 2 Re(conj(V_k)·(j·b)·V_j) with b = Im(H_kj)
        b = k == j ? 0.0 : 2 * w * imag(H[k, j])
        if !iszero(b)
            JuMP.add_to_expression!(expr, b, vik, vrj)
            JuMP.add_to_expression!(expr, -b, vrk, vij)
        end
    end
    return expr
end

# A shunt whose dissipation can be negative supplies power, and a loss objective
# would be paid for raising the voltage across it. It has no loss to minimize, so
# the total refuses it.
#
# A resistor between two terminals has a singular conductance matrix, and entries
# written with d significant digits move its zero eigenvalue to either side. Each
# entry is then off by at most 5·10^-d of itself. The value here is d = 3.
const _SHUNT_ENTRY_ROUNDING = 5e-3
# Entries computed in floating point, by a matrix inversion for example, are off
# by a multiple of the machine precision of the LARGEST entry.
const _SHUNT_ARITHMETIC_ROUNDING = 1e-12

"""
    _shunt_passivity_defect(Y, entry_size, n_entries) -> Union{Nothing,String}

Why a shunt with the admittance `Y` of [`_shunt_admittance`](@ref) can supply
active power, or `nothing` when some passive matrix rounds to it.

Two tests, each local to a terminal so that a large entry elsewhere in the matrix
cannot hide a small active one:

1. A negative diagonal entry of `H = (Y + Yᴴ)/2` supplies power with a voltage at
   that terminal alone. Rounding cannot change the sign of one entry, only that of
   a sum of several.
2. `H` is scaled to a unit diagonal, and the sum of the possible rounding errors
   along each row is added to that row's diagonal. If `|E_kj| ≤ R_kj`, then
   `E + diag(Σ_j R_kj)` is diagonally dominant and so positive semidefinite. A
   passive matrix plus its rounding `E` therefore passes, and a negative
   eigenvalue that remains is not rounding.

An antisymmetric part of `B` that is entirely within the rounding of `B` is taken
as zero, and the size of `B` then allows nothing.
"""
function _shunt_passivity_defect(Y, entry_size, n_entries)
    isempty(Y) && return nothing
    n = size(Y, 1)
    H = _dissipation_matrix(Y)
    g_error = _SHUNT_ENTRY_ROUNDING * (real(entry_size) + real(entry_size)') / 2
    b_error = _SHUNT_ENTRY_ROUNDING * (imag(entry_size) + imag(entry_size)') / 2
    arithmetic = _SHUNT_ARITHMETIC_ROUNDING * maximum(abs, entry_size)
    iszero(arithmetic) && return nothing
    if all(k == j || abs(imag(H[k, j])) <= b_error[k, j] + arithmetic
           for k in 1:n, j in 1:n)
        H = complex(real(H))
        R = g_error
    else
        R = [k == j ? g_error[k, j] : g_error[k, j] + b_error[k, j]
             for k in 1:n, j in 1:n]
    end
    for k in 1:n
        allowed = arithmetic + (n_entries[k, k] > 1 ? g_error[k, k] : 0.0)
        real(H[k, k]) < -allowed &&
            return "the conductance at one of its terminals is negative"
    end
    # Positive: the first test bounds the diagonal of H from below.
    d = [real(H[k, k]) + g_error[k, k] + 2 * arithmetic for k in 1:n]
    scaled = [H[k, j] / sqrt(d[k] * d[j]) for k in 1:n, j in 1:n]
    for k in 1:n
        scaled[k, k] += sum(R[k, j] / sqrt(d[k] * d[j]) for j in 1:n) +
            n * arithmetic / d[k]
    end
    lowest = minimum(LinearAlgebra.eigvals(LinearAlgebra.Hermitian(scaled)))
    lowest < -_SHUNT_ARITHMETIC_ROUNDING || return nothing
    return "the Hermitian part of its admittance matrix (symmetric part of G, " *
        "antisymmetric part of B) has a negative eigenvalue"
end

function _refuse_nonpassive_shunt(ctx::OpfContext, id, shunt)
    _, Y, entry_size, n_entries = _shunt_admittance(ctx, shunt)
    defect = _shunt_passivity_defect(Y, entry_size, n_entries)
    defect === nothing && return
    throw(ArgumentError(
        "shunt '$id' is not passive: $defect beyond the rounding of entries " *
        "written with three significant digits, so it can supply active power " *
        "and a loss objective would reward that. Correct the shunt, model it as " *
        "a generator, or leave shunts out with blocks=$(_BRANCH_LOSS_BLOCKS)."))
end

"""
    _dc_branch_loss_expr(ctx, id) -> JuMP expression or `nothing`

Ohmic loss of one DC branch, Σ_k (v_from,k − v_to,k)·i_k over its conductors,
in the model's working units on the SYSTEM power base (the DC power base is
converted, so the term adds directly to the AC element losses). `nothing` when
the branch is not in the model.
"""
function _dc_branch_loss_expr(ctx::OpfContext, id)
    br = get(get(ctx.net, "dc_branch", Dict()), id, nothing)
    (br isa AbstractDict && haskey(ctx.vars, :v_dc) && haskey(ctx.vars, :idc_br)) ||
        return nothing
    v_dc = ctx.vars[:v_dc]; idc = ctx.vars[:idc_br]
    bf = String(get(br, "dc_bus_from", "")); bt = String(get(br, "dc_bus_to", ""))
    tmf = string.(get(br, "terminal_map_from", String[]))
    tmt = string.(get(br, "terminal_map_to", String[]))
    w = ctx.bases === nothing ? 1.0 : _dc_power_base(ctx.bases) / ctx.bases.s_base
    terms = Any[]
    for k in 1:min(length(tmf), length(tmt))
        kf = (bf, tmf[k]); kt = (bt, tmt[k])
        (haskey(v_dc, kf) && haskey(v_dc, kt) && haskey(idc, (id, k))) || continue
        push!(terms, JuMP.@expression(ctx.model,
            w * (v_dc[kf] - v_dc[kt]) * idc[(id, k)]))
    end
    isempty(terms) && return JuMP.@expression(ctx.model, 0.0)
    return JuMP.@expression(ctx.model, sum(terms))
end

"""
    _element_loss_expr(ctx, records) -> JuMP expression

Active-power loss of one two-port element from its terminal-injection records,
in the model's working units.
"""
function _element_loss_expr(ctx::OpfContext, records)
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    terms = Any[]
    for (bus, t, cr_e, ci_e) in records
        (bus, t) in ctx.grounded && continue      # V ≡ 0 there
        w = ctx.bases === nothing ? 1.0 :
            _ac_power_base(ctx.bases, bus) / ctx.bases.s_base
        push!(terms, JuMP.@expression(ctx.model,
            -w * (vr[(bus,t)] * cr_e + vi[(bus,t)] * ci_e)))
    end
    isempty(terms) && return JuMP.@expression(ctx.model, 0.0)
    return JuMP.@expression(ctx.model, sum(terms))
end

# Docstrings of `opf_element_loss` and `opf_total_loss` are in src/BMOPFTools.jl.
function BMOPFTools.opf_element_loss(ctx::OpfContext, block::AbstractString,
                                     id::AbstractString)
    block in _LOSS_BLOCKS || throw(ArgumentError(
        "unknown loss block '$block'; expected one of " *
        join(_LOSS_BLOCKS, ", ") * ". " * _SWITCH_LOSS_NOTE))
    if block == "dc_branch"
        loss = _dc_branch_loss_expr(ctx, id)
        loss === nothing && throw(ArgumentError(
            "no DC branch '$id' in the model."))
        return loss
    elseif block == "shunt"
        owner = get(BMOPFTools._core_shunt_owners(ctx.net), id, nothing)
        owner === nothing || throw(ArgumentError(
            "shunt '$id' is the core of transformer '$owner'; its loss is part of " *
            "opf_element_loss(ctx, \"transformer\", \"$owner\")."))
        shunt = get(get(ctx.net, "shunt", Dict()), id, nothing)
        shunt isa AbstractDict || throw(ArgumentError(
            "no shunt '$id' in the model."))
        return _shunt_loss_expr(ctx, shunt)
    end
    recs = get(get(ctx.branch_inj, block, Dict{String,Any}()), id, nothing)
    recs === nothing && throw(ArgumentError(
        "no terminal-injection records for $block '$id'. Either the id is not " *
        "in the network, or device constraints have not been built yet — the " *
        "ledger is populated during `build_opf_model`."))
    return _element_loss_expr(ctx, recs)
end

function BMOPFTools.opf_total_loss(ctx::OpfContext; blocks = _LOSS_BLOCKS)
    for b in blocks
        b in _LOSS_BLOCKS || throw(ArgumentError(
            "unknown loss block '$b'; expected a subset of " *
            join(_LOSS_BLOCKS, ", ") * ". " * _SWITCH_LOSS_NOTE))
    end
    terms = Any[]
    for b in blocks
        if b == "dc_branch"
            for (id, _) in _ordered(get(ctx.net, "dc_branch", Dict()))
                loss = _dc_branch_loss_expr(ctx, id)
                loss === nothing || push!(terms, loss)
            end
            continue
        elseif b == "shunt"
            for (id, shunt) in _standalone_shunts(ctx.net)
                _refuse_nonpassive_shunt(ctx, id, shunt)
                loss = _shunt_loss_expr(ctx, shunt)
                iszero(loss) || push!(terms, loss)
            end
            continue
        end
        for (_, recs) in _ordered(get(ctx.branch_inj, b, Dict{String,Any}()))
            push!(terms, _element_loss_expr(ctx, recs))
        end
    end
    isempty(terms) && return JuMP.@expression(ctx.model, 0.0)
    return JuMP.@expression(ctx.model, sum(terms))
end

# ── Physical scales ───────────────────────────────────────────────────────────
# Objective terms must mean the SAME THING in `per_unit=true` and `per_unit=false`,
# and must keep meaning it under a future nondimensionalization strategy. The
# engine already sets this precedent for generation cost: `_pu_scale_generators!`
# multiplies every cost coefficient by `s_base` in the per-unit working net, so
# the `s_base` factors cancel and the objective comes out in the same
# currency/hour either way (see per_unit.jl).
#
# Every term here follows the same rule, made explicit:
#
#   * a quantity EXPRESSION is in the model's working units;
#   * a term declares the PHYSICAL unit it is measured in;
#   * a weight is declared in [objective-unit per physical-unit];
#   * the engine multiplies the expression by the physical value of one working
#     unit before applying the weight.
#
# So the composed objective is a physical quantity, identical in both unit modes,
# and a weight tuned once stays correct. Nothing is left for the caller to
# reconcile by hand.

"""
    BMOPFTools.opf_physical_scale(ctx, unit; bus=nothing) -> Float64

Physical value of one working unit of `unit` — the factor that converts an
expression in the model's working units into SI. Returns `1.0` throughout when
the model was built in SI (`per_unit=false`), so a term written against this is
correct in both modes without a branch.

`unit` is one of `:W`, `:var`, `:VA` (scaled by the bus/system power base),
`:V`, `:V2` (bus voltage base, squared for `:V2`), `:A`, `:A2`, or
`:dimensionless`. Voltage and current bases are PER BUS, so `bus` is required
for those.
"""
function BMOPFTools.opf_physical_scale(ctx::OpfContext, unit::Symbol;
                                       bus::Union{AbstractString,Nothing}=nothing)
    ctx.bases === nothing && return 1.0          # already SI
    needs_bus(u) = u in (:V, :V2, :A, :A2)
    if needs_bus(unit)
        bus === nothing && throw(ArgumentError(
            "opf_physical_scale: unit '$unit' has a PER-BUS base, so `bus` is " *
            "required. Passing a system-wide scale would be wrong on any " *
            "network with more than one voltage level."))
    end
    if unit === :dimensionless
        return 1.0
    elseif unit in (:W, :var, :VA)
        return bus === nothing ? Float64(ctx.bases.s_base) :
                                 _ac_power_base(ctx.bases, bus)
    elseif unit === :V
        return Float64(get(ctx.bases.v_base, String(bus), 1.0))
    elseif unit === :V2
        return Float64(get(ctx.bases.v_base, String(bus), 1.0))^2
    elseif unit === :A
        return Float64(get(ctx.bases.i_base, String(bus), 1.0))
    elseif unit === :A2
        return Float64(get(ctx.bases.i_base, String(bus), 1.0))^2
    end
    throw(ArgumentError(
        "opf_physical_scale: unknown unit '$unit'; expected :W, :var, :VA, " *
        ":V, :V2, :A, :A2, or :dimensionless"))
end

"""
    _quantity_scale(ctx, unit; bus) -> Float64

Characteristic PHYSICAL magnitude of `unit` at `bus` — volts for `:V`, amps for
`:A`, VA for `:W`/`:var`/`:VA` — returning the same number in `per_unit=true`
and `per_unit=false`.

Distinct from [`opf_physical_scale`](@ref), which is the working→physical
CONVERSION FACTOR. `smooth_norm`'s eps needs the quantity's characteristic
MAGNITUDE. Conflating the two makes eps differ between unit modes, which
silently changes the smoothing and therefore the answer — a bug this file's own
per-unit/SI equivalence test caught.

ONE rule for every unit, so voltage and current smoothing stay commensurate:

  * voltage — the bus's own declared bound in the WORKING net, converted with
    the same factor, so both modes reach the same volts (`v_max_pu * v_base` in
    per-unit, `v_max_V * 1.0` in SI). A bus with no bound falls back to its
    voltage base: `1.0 * v_base` in per-unit, and the classic per-unit base
    computed from the SI network in SI mode;
  * current — `s_base / v_scale`, mirroring the engine's own
    `i_base = s_base / v_base` (per_unit.jl). `ctx.manifest.s_base` is populated
    in both modes, so this is mode-independent too;
  * power — `s_base`.

The consequence that matters: the RELATIVE smoothing `eps / scale` is then the
same number for a voltage penalty and a current penalty, at the same `eps_rel`,
in either unit mode. A single `eps_rel` therefore means one thing everywhere.
"""
# Classic per-unit voltage base of `bus` for an SI-coordinate model, computed once
# per context from its (SI) working network and cached.
function _si_fallback_voltage_base(ctx::OpfContext, bus::String)
    v_base = get!(ctx.extension_state, :BMOPFToolsObjectiveSIVoltageBases) do
        _compute_classic_bases(ctx.net, Float64(ctx.manifest.s_base)).v_base
    end
    return get(v_base, bus, 1.0)
end

function _quantity_scale(ctx::OpfContext, unit::Symbol;
                         bus::Union{AbstractString,Nothing}=nothing)
    s_base = Float64(ctx.manifest.s_base)
    unit in (:W, :var, :VA) && return s_base
    unit === :dimensionless && return 1.0
    bus === nothing && throw(ArgumentError(
        "_quantity_scale: unit '$unit' is per-bus; `bus` is required"))
    factor = BMOPFTools.opf_physical_scale(ctx, :V; bus=bus)
    b = get(get(ctx.net, "bus", Dict{String,Any}()), String(bus), nothing)
    working = 1.0
    found = false
    if b isa AbstractDict
        for field in ("v_max", "v_min")
            v = get(b, field, nothing)
            v isa AbstractVector && !isempty(v) || continue
            cand = maximum(abs(Float64(x)) for x in v if x isa Real && isfinite(x); init=0.0)
            if cand > 0
                working = cand
                found = true
                break
            end
        end
    end
    v_scale = working * factor
    if !found && ctx.bases === nothing
        # No declared bound and an SI model: `factor` is 1.0, so `working * factor`
        # would be 1 V. Use the bus's classic voltage base instead, which is what
        # the same bus gets in a classic per-unit model (`1.0 * v_base`).
        v_scale = _si_fallback_voltage_base(ctx, String(bus))
    end
    unit in (:V, :V2) && return unit === :V2 ? v_scale^2 : v_scale
    unit in (:A, :A2) && begin
        i_scale = v_scale > 0 ? s_base / v_scale : 1.0
        return unit === :A2 ? i_scale^2 : i_scale
    end
    throw(ArgumentError(
        "_quantity_scale: unknown unit '$unit'; expected :W, :var, :VA, :V, " *
        ":V2, :A, :A2, or :dimensionless"))
end

# ── Norm reduction ────────────────────────────────────────────────────────────

const _NORM_MODES = (:squared, :magnitude, :max)

# Physical unit produced by each norm mode, given the unit of the quantity.
_norm_result_unit(norm::Symbol, quantity_unit::Symbol) =
    norm === :magnitude ? quantity_unit :
        quantity_unit === :V ? :V2 : quantity_unit === :A ? :A2 : quantity_unit

"""
    BMOPFTools.opf_reduce_norm(ctx, pairs; norm=:squared, scale=1.0,
                               eps_rel=1e-3, name="") -> expr

Reduce a collection of complex quantities `pairs` — a vector of `(re, im)`
expression pairs — to one scalar JuMP expression, using `norm`:

| `norm`       | expression            | exact? | notes |
|--------------|-----------------------|--------|-------|
| `:squared`   | `Σ (reᵢ² + imᵢ²)`     | yes    | L2. Cheapest, most reliable. Spreads the penalty over all targets. Default. |
| `:magnitude` | `Σ ‖(reᵢ, imᵢ)‖₂`     | to ε   | Group-lasso. Drives individual targets to zero rather than shrinking all. Uses [`smooth_norm`](@ref). |
| `:max`       | `maxᵢ (reᵢ² + imᵢ²)`  | yes    | L∞ via an epigraph over squared magnitudes; no root needed. Convex quadratic constraints, exact only when MINIMIZED. |

Choosing between them is a modeling decision, not an implementation detail:
`:squared` improves everything a little, `:magnitude` fixes a few targets
completely, `:max` protects the worst one. They give different answers.

`pairs` must already be in the units you want the result in — see
[`opf_physical_scale`](@ref). `:squared` and `:max` return the SQUARE of that
unit; `:magnitude` returns the unit itself.

`:max` adds one variable and `length(pairs)` quadratic constraints; the others add
neither. `scale`/`eps_rel` are used only by `:magnitude`.
"""
function BMOPFTools.opf_reduce_norm(ctx::OpfContext, pairs;
                                    norm::Symbol = :squared,
                                    scale = 1.0,
                                    eps_rel::Real = _SMOOTH_NORM_EPS_REL,
                                    name::AbstractString = "")
    norm in _NORM_MODES || throw(ArgumentError(
        "unknown norm '$norm'; expected one of " * join(_NORM_MODES, ", ")))
    isempty(pairs) && throw(ArgumentError(
        "opf_reduce_norm: nothing to reduce. An empty penalty is almost always " *
        "a mis-specified target list rather than an intentional zero."))
    # `scale` may be ONE value or one PER PAIR. Per-pair is the correct form for
    # a heterogeneous target set: a single scale drawn from the largest target
    # gives every smaller one an eps far too big for it, which is exactly the
    # relative-smoothing promise this file makes. On a 33 kV / 230 V network a
    # shared scale is two orders out at the LV end.
    scales = scale isa Real ? fill(Float64(scale), length(pairs)) :
                              Float64.(collect(scale))
    length(scales) == length(pairs) || throw(ArgumentError(
        "opf_reduce_norm: got $(length(scales)) scale(s) for $(length(pairs)) " *
        "target(s). Pass one scale, or exactly one per target."))
    all(>(0), scales) || throw(ArgumentError(
        "opf_reduce_norm: every scale must be strictly positive; got $(scales)"))
    m = ctx.model
    if norm === :squared
        return JuMP.@expression(m, sum(re^2 + im^2 for (re, im) in pairs))
    elseif norm === :magnitude
        parts = [BMOPFTools.smooth_norm(ctx, re, im; scale=scales[k],
                                        eps_rel=eps_rel,
                                        name = isempty(name) ? "" : "$(name)[$k]")
                 for (k, (re, im)) in enumerate(pairs)]
        return JuMP.@expression(m, sum(parts))
    else # :max — epigraph over squared magnitudes
        # `t` enters linearly but each constraint is a CONVEX QUADRATIC
        # (rotated second-order cone). Exact only while `t` is pushed DOWN, i.e.
        # minimized with a non-negative weight: the constraints bound it from
        # below only, so maximizing it is unbounded. `set_opf_objective!`
        # enforces that via the term's `valid_sense`.
        t = JuMP.@variable(m, lower_bound = 0.0,
                           base_name = isempty(name) ? "objmax" : "objmax_$(name)")
        for (re, im) in pairs
            JuMP.@constraint(m, re^2 + im^2 <= t)
        end
        JuMP.set_start_value(t, max(1e-9, (maximum(scales) * 1e-2)^2))
        return JuMP.@expression(m, t)
    end
end

# ── Objective terms ───────────────────────────────────────────────────────────

"""
    BMOPFTools.opf_sequence_term(ctx, buses; component=:negative, norm=:squared,
                                 weight=1.0, eps_rel=1e-3, name=nothing)

An [`OpfObjectiveTerm`](@ref) penalizing a symmetrical-component voltage over
`buses`. `buses` may be one bus id or a collection; every bus must be
three-phase.

The per-bus voltage expressions are converted to **volts** before reduction, so
a network spanning several voltage levels is weighted consistently and the term
means the same thing in `per_unit=true` and `per_unit=false`. `weight` is
therefore in objective-units per V² (`norm=:squared` or `:max`) or per V
(`:magnitude`).

`component=:negative` is the usual unbalance objective.

!!! note "`:zero` here is not neutral displacement, and not neutral heating"
    On a floating-neutral bus the transform's input is already phase-to-NEUTRAL,
    so this `V₀` has the common neutral displacement subtracted out — it is the
    residual zero-sequence content of the phase-to-neutral voltages, not the
    neutral's own offset.

    * Neutral **displacement** is `Vₙ` itself, relative to ground. Bound it with
      the bus field `vn_max`.
    * Neutral **heating** is `|Iₙ|²R`, a current quantity. Penalize it with
      [`opf_current_term`](@ref) using `quantity=:neutral`.

    `:zero` voltage is still a meaningful unbalance measure; it is simply not
    either of those two things.
"""
function BMOPFTools.opf_sequence_term(ctx::OpfContext, buses;
                                      component::Symbol = :negative,
                                      norm::Symbol = :squared,
                                      weight::Real = 1.0,
                                      eps_rel::Real = _SMOOTH_NORM_EPS_REL,
                                      name::Union{Symbol,Nothing} = nothing)
    ids = buses isa AbstractString ? [String(buses)] : [String(b) for b in buses]
    isempty(ids) && throw(ArgumentError(
        "opf_sequence_term: `buses` is empty; nothing would be penalized."))
    pairs = Any[]; scales = Float64[]
    for b in ids
        (re, ie) = BMOPFTools.opf_sequence_voltage(ctx, b; component=component)
        vb = BMOPFTools.opf_physical_scale(ctx, :V; bus=b)
        # eps must be sized from the quantity's characteristic MAGNITUDE in
        # volts, not from the conversion factor — see `_quantity_scale`.
        push!(scales, _quantity_scale(ctx, :V; bus=b))
        # Convert to VOLTS here, so buses at different voltage levels are
        # compared on one physical footing and the weight is mode-independent.
        push!(pairs, (JuMP.@expression(ctx.model, vb * re),
                      JuMP.@expression(ctx.model, vb * ie)))
    end
    tname = name === nothing ? Symbol("v", component, "_", norm) : name
    expr = BMOPFTools.opf_reduce_norm(ctx, pairs; norm=norm,
                                      scale=scales, eps_rel=eps_rel,
                                      name=String(tname))
    return BMOPFTools.OpfObjectiveTerm(tname, expr;
        weight = weight,
        units  = _norm_result_unit(norm, :V),
        valid_sense = norm === :max ? :min : :any,
        purpose = "$(component)-sequence voltage penalty over " *
                  "$(length(ids)) bus(es), $(norm) norm")
end

"""
    BMOPFTools.opf_loss_term(ctx; blocks=("line","transformer","dc_branch","shunt"),
                             weight=1.0, name=:losses)

An [`OpfObjectiveTerm`](@ref) for total active-power loss, in **watts**, so the
term and its weight mean the same thing in both unit modes. `weight` is in
objective-units per W. `blocks` and the elements they cover are those of
[`opf_total_loss`](@ref).
"""
function BMOPFTools.opf_loss_term(ctx::OpfContext;
                                  blocks = _LOSS_BLOCKS,
                                  weight::Real = 1.0,
                                  name::Symbol = :losses)
    working = BMOPFTools.opf_total_loss(ctx; blocks=blocks)
    s = BMOPFTools.opf_physical_scale(ctx, :W)      # system power base, or 1.0 in SI
    return BMOPFTools.OpfObjectiveTerm(name,
        JuMP.@expression(ctx.model, s * working);
        weight = weight, units = :W,
        purpose = "total active-power loss over " * join(blocks, "/"))
end

"""
    BMOPFTools.opf_generation_cost_term(ctx; weight=1.0, name=:generation_cost)

An [`OpfObjectiveTerm`](@ref) wrapping [`generation_cost`](@ref), in
currency/hour. Already mode-independent: the per-unit working net pre-scales
every cost coefficient by `s_base`, so the `s_base` factors cancel.
"""
BMOPFTools.opf_generation_cost_term(ctx::OpfContext; weight::Real = 1.0,
                                    name::Symbol = :generation_cost) =
    BMOPFTools.OpfObjectiveTerm(name, BMOPFTools.generation_cost(ctx);
        weight = weight, units = :currency_per_hour,
        purpose = "total active-power generation cost rate")

# ── Composition ───────────────────────────────────────────────────────────────

"""
    BMOPFTools.set_opf_objective!(ctx, terms; sense=:min)

Set a weighted sum of [`OpfObjectiveTerm`](@ref)s, `Σ tᵢ.weight * tᵢ.expr`,
instead of the bare generation cost. Pair with
`build_opf_model(...; add_objective=false)`.

Every term's expression is in the PHYSICAL unit the term declares, so the
composed objective is a physical quantity: the same specification produces the
same objective value and the same dispatch in `per_unit=true` and
`per_unit=false`, and a weight tuned once stays correct. This is the same
convention the engine already uses for generation cost.

Each term is registered under a semantic key and declared as a regularization
carrying its weight, units and purpose, so the composition reaches
[`opf_research_hashes`](@ref) — a weighted objective whose weights are not
recorded is not a reproducible experiment.

!!! note "Weights still carry meaning you must supply"
    Unit-consistency is handled; COMMENSURABILITY is not, and cannot be. Summing
    currency/hour with V² is only meaningful once the weight states the exchange
    rate you intend, and no check can infer that for you. Note also that
    `:squared`/`:max` penalties are in the square of the quantity's unit while
    `:magnitude` is in the unit itself, so switching `norm` changes what a given
    weight means — the declared `units` on each term make that visible after the
    fact.
"""
function BMOPFTools.set_opf_objective!(ctx::OpfContext,
                                       terms::AbstractVector;
                                       sense::Symbol = :min)
    sense in (:min, :max) || throw(ArgumentError(
        "objective sense must be :min or :max; got $sense"))
    isempty(terms) && throw(ArgumentError(
        "set_opf_objective!: no terms. An empty objective makes every feasible " *
        "point optimal; use `solve_feasibility_opf` if that is what you want."))
    names = [t.name for t in terms]
    if length(unique(names)) != length(names)
        dups = unique([n for n in names if count(==(n), names) > 1])
        throw(ArgumentError(
            "duplicate objective term names: " * join(sort(string.(dups)), ", ") *
            ". Each term is registered under its name, so names must be unique."))
    end
    for t in terms
        getfield(t, :valid_sense) === :min || continue
        sense === :min || throw(ArgumentError(
            "objective term '$(t.name)' is only exact when MINIMIZED: it uses " *
            "an epigraph whose variable is bounded from below by its targets " *
            "and from above by nothing. Maximizing it is unbounded, not merely " *
            "inaccurate. Use sense=:min, or a norm other than :max."))
        t.weight >= 0 || throw(ArgumentError(
            "objective term '$(t.name)' has weight $(t.weight): an epigraph " *
            "term needs a NON-NEGATIVE weight to be pushed down. A negative " *
            "weight turns the minimization into an unbounded maximization of " *
            "the epigraph variable."))
    end
    return _run_opf_stage!(ctx, :objective, () -> begin
        for t in terms
            key = BMOPFTools.OpfModelKey(:objective, :composed, String(t.name))
            BMOPFTools.register_opf_objective_term!(ctx, key, t.expr; replace=true)
            BMOPFTools.register_opf_regularization!(
                ctx, Symbol("objective_term_", t.name);
                method   = :weighted_objective_term,
                weight   = t.weight,
                term_key = key,
                purpose  = t.purpose,
                units    = t.units,
                owner    = :BMOPFTools,
                replace  = true)
        end
        total = JuMP.@expression(ctx.model,
            sum(Float64(t.weight) * t.expr for t in terms))
        sense === :min ? JuMP.@objective(ctx.model, Min, total) :
                         JuMP.@objective(ctx.model, Max, total)
    end; required = (:device_physics,))
end

# ── Branch currents ───────────────────────────────────────────────────────────
# The injection ledger records BOTH ends of a two-port, interleaved, each as the
# current injected INTO a bus terminal. A conductor current is the negative of
# that (current into the ELEMENT), which is the sign a neutral-conductor or
# sequence-current penalty is about.

"""Resolve `(block, id, side)` to the bus that end connects to."""
function _element_bus(ctx::OpfContext, block::AbstractString, id::AbstractString,
                      side::Symbol)
    side in (:from, :to) || throw(ArgumentError(
        "side must be :from or :to; got $side"))
    field = side === :from ? "bus_from" : "bus_to"
    coll = get(ctx.net, block, nothing)
    coll isa AbstractDict || throw(ArgumentError("no '$block' table in the network"))
    if block == "transformer"
        # Transformers are nested by subtype.
        for (_, by_id) in coll
            by_id isa AbstractDict || continue
            rec = get(by_id, id, nothing)
            rec isa AbstractDict && return String(get(rec, field, ""))
        end
        throw(ArgumentError("transformer '$id' is not in the network"))
    end
    rec = get(coll, id, nothing)
    rec isa AbstractDict || throw(ArgumentError("$block '$id' is not in the network"))
    return String(get(rec, field, ""))
end

"""
    _phases_in_bus_order(ctx, bus, entries, what) -> Vector{Tuple{Any,Any}}

Reorder `(terminal, re, im)` entries into the phase order of the bus
(`_phase_order`), dropping neutrals.

The symmetrical-component transform assumes its three inputs are phases A, B, C
IN THAT ROTATIONAL ORDER. Every sequence quantity in this file takes it from
`_phase_order`, so voltages and currents on the same bus are directly comparable.

Element terminal maps are free to list phases in any order, so anything read
from the injection ledger MUST be reordered through here. Feeding a permuted
set to the transform swaps positive and negative sequence without any error.
"""
function _phases_in_bus_order(ctx::OpfContext, bus::AbstractString, entries, what)
    nlabels = BMOPFTools._neutral_labels(ctx.net)
    bus_dict = get(get(ctx.net, "bus", Dict{String,Any}()), String(bus), nothing)
    bus_dict isa AbstractDict || throw(ArgumentError("bus '$bus' is not in the network"))
    neutral = BMOPFTools._neutral_terminal(bus_dict)
    earth = BMOPFTools._earth_labels(ctx.net)
    order = [t for t in get(ctx.bus_terminals, String(bus), String[])
             if t != neutral && !(t in nlabels) && !(t in earth)]
    order = _phase_order(ctx, bus, order)
    by_terminal = Dict(String(t) => (re, ie) for (t, re, ie) in entries)
    picked = Tuple{Any,Any}[]
    for t in order
        haskey(by_terminal, String(t)) || continue
        push!(picked, by_terminal[String(t)])
    end
    length(picked) == 3 || throw(ArgumentError(
        "symmetrical components need exactly 3 phase terminals for $what, " *
        "resolved against bus '$bus' phase order $(order); found " *
        "$(length(picked))"))
    return picked
end

"""
    BMOPFTools.opf_branch_currents(ctx, block, id; side=:from)
        -> Vector{Tuple{String,Any,Any}}

Per-terminal conductor currents at one end of a two-port element, as
`(terminal, re, im)` in the model's working units, in the order the injection
ledger recorded them.

Sign convention: the current flowing **into the element** (out of the bus),
which is the negative of the ledger's "into bus" convention. This is the
conductor current a neutral-heating or sequence-current penalty is about.
"""
function BMOPFTools.opf_branch_currents(ctx::OpfContext, block::AbstractString,
                                        id::AbstractString; side::Symbol = :from)
    recs = get(get(ctx.branch_inj, block, Dict{String,Any}()), id, nothing)
    recs === nothing && throw(ArgumentError(
        "no terminal-injection records for $block '$id'"))
    bus = _element_bus(ctx, block, id, side)
    out = Tuple{String,Any,Any}[]
    for (b, t, cr, ci) in recs
        b == bus || continue
        push!(out, (String(t), JuMP.@expression(ctx.model, -cr),
                                JuMP.@expression(ctx.model, -ci)))
    end
    isempty(out) && throw(ArgumentError(
        "no records at the $side end (bus '$bus') of $block '$id'"))
    return out
end

"""
    BMOPFTools.opf_neutral_current(ctx, block, id; side=:from) -> (re, im)

Conductor current in the NEUTRAL terminal at one end of a two-port element.

This is the quantity that physically heats a neutral conductor, and the one a
4-wire unbalance study usually wants to reduce. For a 4-wire element with no
parallel earth path it is `−(Ia + Ib + Ic) = −3·I₀`, so penalizing it and
penalizing zero-sequence current are the same objective up to a factor of three
— but this one is in amps of actual conductor current.

Throws when the element has no neutral terminal at that end: a three-wire
element has no neutral current to reduce, and returning zero would quietly make
the penalty vanish.
"""
function BMOPFTools.opf_neutral_current(ctx::OpfContext, block::AbstractString,
                                        id::AbstractString; side::Symbol = :from)
    nlabels = BMOPFTools._neutral_labels(ctx.net)
    for (t, re, ie) in BMOPFTools.opf_branch_currents(ctx, block, id; side=side)
        t in nlabels && return (re, ie)
    end
    throw(ArgumentError(
        "$block '$id' has no neutral terminal at its $side end, so it has no " *
        "neutral current. A three-wire element cannot carry one; penalizing " *
        "zero here would silently contribute nothing."))
end

"""
    BMOPFTools.opf_sequence_current(ctx, block, id; side=:from, component=:zero)
        -> (re, im)

Symmetrical-component conductor current at one end of a two-port element, using
the same Fortescue convention as [`opf_sequence_voltage`](@ref).

Requires exactly three phase terminals at that end. `:zero` is the usual target
in a 4-wire study (it is the neutral return divided by three); `:negative`
targets the unbalance a rotating machine sees.
"""
function BMOPFTools.opf_sequence_current(ctx::OpfContext, block::AbstractString,
                                         id::AbstractString;
                                         side::Symbol = :from,
                                         component::Symbol = :zero)
    component in _SEQUENCE_COMPONENTS || throw(ArgumentError(
        "unknown sequence component '$component'; expected one of " *
        join(_SEQUENCE_COMPONENTS, ", ")))
    # Order by the phase order of the BUS (`_phase_order`), not by the order the ledger
    # happened to record. Ledger order follows the ELEMENT's terminal map, and a
    # perfectly valid map like ["b","a","c"] would otherwise feed the Fortescue
    # transform a permuted phase set — silently swapping positive and negative
    # sequence. `opf_sequence_voltage` uses the same order, so voltage
    # and current sequence components stay comparable by construction.
    bus = _element_bus(ctx, block, id, side)
    phases = _phases_in_bus_order(ctx, bus,
        BMOPFTools.opf_branch_currents(ctx, block, id; side=side),
        "$block '$id' at its $side end")
    s3 = sqrt(3.0) / 2.0
    (a_r, a_i) = phases[1]; (b_r, b_i) = phases[2]; (c_r, c_i) = phases[3]
    m = ctx.model
    if component === :zero
        return (JuMP.@expression(m, (a_r + b_r + c_r) / 3),
                JuMP.@expression(m, (a_i + b_i + c_i) / 3))
    elseif component === :positive
        return (JuMP.@expression(m, (a_r - 0.5*b_r - s3*b_i - 0.5*c_r + s3*c_i) / 3),
                JuMP.@expression(m, (a_i + s3*b_r - 0.5*b_i - s3*c_r - 0.5*c_i) / 3))
    else
        return (JuMP.@expression(m, (a_r - 0.5*b_r + s3*b_i - 0.5*c_r - s3*c_i) / 3),
                JuMP.@expression(m, (a_i - s3*b_r - 0.5*b_i + s3*c_r - 0.5*c_i) / 3))
    end
end

"""
    BMOPFTools.opf_current_term(ctx, elements; quantity=:neutral, component=:zero,
                                norm=:squared, weight=1.0, eps_rel=1e-3, name=nothing)

An [`OpfObjectiveTerm`](@ref) penalizing a branch current over `elements`, each
given as `(block, id)` or `(block, id, side)` with `side` defaulting to `:from`.

`quantity` is `:neutral` (the neutral conductor current — what actually heats a
neutral) or `:sequence` (then `component` selects `:zero`/`:negative`/`:positive`).

Currents are converted to **amps** before reduction, so elements at different
voltage levels are weighted on one physical footing and the term means the same
thing in both unit modes. `weight` is per A² (`norm=:squared`/`:max`) or per A
(`:magnitude`).
"""
function BMOPFTools.opf_current_term(ctx::OpfContext, elements;
                                     quantity::Symbol = :neutral,
                                     component::Symbol = :zero,
                                     norm::Symbol = :squared,
                                     weight::Real = 1.0,
                                     eps_rel::Real = _SMOOTH_NORM_EPS_REL,
                                     name::Union{Symbol,Nothing} = nothing)
    quantity in (:neutral, :sequence) || throw(ArgumentError(
        "quantity must be :neutral or :sequence; got $quantity"))
    specs = [e isa Tuple && length(e) == 3 ?
             (String(e[1]), String(e[2]), Symbol(e[3])) :
             (String(e[1]), String(e[2]), :from) for e in elements]
    isempty(specs) && throw(ArgumentError(
        "opf_current_term: `elements` is empty; nothing would be penalized."))
    pairs = Any[]; scales = Float64[]
    for (blk, id, side) in specs
        (re, ie) = quantity === :neutral ?
            BMOPFTools.opf_neutral_current(ctx, blk, id; side=side) :
            BMOPFTools.opf_sequence_current(ctx, blk, id; side=side,
                                            component=component)
        bus = _element_bus(ctx, blk, id, side)
        ib = BMOPFTools.opf_physical_scale(ctx, :A; bus=bus)
        push!(scales, _quantity_scale(ctx, :A; bus=bus))
        push!(pairs, (JuMP.@expression(ctx.model, ib * re),
                      JuMP.@expression(ctx.model, ib * ie)))
    end
    tname = name === nothing ?
        Symbol(quantity === :neutral ? "i_neutral_" : "i$(component)_", norm) : name
    expr = BMOPFTools.opf_reduce_norm(ctx, pairs; norm=norm,
                                      scale=scales, eps_rel=eps_rel,
                                      name=String(tname))
    return BMOPFTools.OpfObjectiveTerm(tname, expr;
        weight = weight, units = _norm_result_unit(norm, :A),
        valid_sense = norm === :max ? :min : :any,
        purpose = (quantity === :neutral ? "neutral conductor current" :
                   "$(component)-sequence current") *
                  " penalty over $(length(specs)) element(s), $(norm) norm")
end

# ── Control effort ────────────────────────────────────────────────────────────

const _CONTROL_FAMILIES = Dict{String,Tuple{Symbol,Symbol}}(
    "ibr" => (:cri, :cii), "generator" => (:crg, :cig))

"""
    BMOPFTools.opf_control_effort_term(ctx, devices; reference=nothing,
                                       norm=:magnitude, weight=1.0,
                                       eps_rel=1e-3, name=:control_effort)

An [`OpfObjectiveTerm`](@ref) penalizing how far dispatchable devices move from a
reference operating point, measured as injected-current deviation in **amps**.

`devices` is a collection of `(block, id)` with `block` one of `"ibr"` or
`"generator"`. `reference` maps `(block, id) => Vector{Complex}` of per-phase
reference currents in amps; omitted or missing entries default to zero, i.e.
"penalize moving at all".

Current rather than P/Q deliberately: the injected current is LINEAR in the
decision variables, so the penalty is a norm of affine expressions — the
well-conditioned case. A P/Q deviation would be bilinear in (V, I) for the same
modeling intent, and at a roughly fixed terminal voltage the two are
proportional anyway.

`norm=:magnitude` is the interesting choice here, and the default. Each device
contributes ONE grouped norm over all its phases, so the penalty is a
group-lasso over devices: it drives whole devices to their reference rather than
nudging every device a little. That is the difference between "re-dispatch these
two units" and "re-dispatch all forty by 3% each" — an operationally real
distinction that `:squared` cannot express.
"""
function BMOPFTools.opf_control_effort_term(ctx::OpfContext, devices;
                                            reference = nothing,
                                            norm::Symbol = :magnitude,
                                            weight::Real = 1.0,
                                            eps_rel::Real = _SMOOTH_NORM_EPS_REL,
                                            name::Symbol = :control_effort)
    norm in (:squared, :magnitude, :max) || throw(ArgumentError(
        "unknown norm '$norm'; expected :squared, :magnitude or :max"))
    specs = [(String(d[1]), String(d[2])) for d in devices]
    isempty(specs) && throw(ArgumentError(
        "opf_control_effort_term: `devices` is empty; nothing would be penalized."))
    refs = reference === nothing ? Dict{Any,Any}() : reference
    per_device = Any[]; scales = Float64[]
    for (blk, id) in specs
        fam = get(_CONTROL_FAMILIES, blk, nothing)
        fam === nothing && throw(ArgumentError(
            "control effort is defined for " *
            join(sort(collect(keys(_CONTROL_FAMILIES))), "/") *
            " devices; got block '$blk'"))
        crv = ctx.vars[fam[1]]; civ = ctx.vars[fam[2]]
        idx = sort([k for k in keys(crv) if String(k[1]) == id], by = k -> k[2])
        isempty(idx) && throw(ArgumentError(
            "no dispatch variables for $blk '$id'; is it in the network?"))
        coll = get(ctx.net, blk, Dict{String,Any}())
        dev = get(coll, id, Dict{String,Any}())
        bus = String(get(dev, "bus", ""))
        ib = BMOPFTools.opf_physical_scale(ctx, :A; bus=bus)
        push!(scales, _quantity_scale(ctx, :A; bus=bus))
        want = get(refs, (blk, id), get(refs, id, nothing))
        comps = Any[]
        for (n, k) in enumerate(idx)
            z = want === nothing || n > length(want) ? 0.0 + 0.0im : ComplexF64(want[n])
            push!(comps, JuMP.@expression(ctx.model, ib * crv[k] - real(z)))
            push!(comps, JuMP.@expression(ctx.model, ib * civ[k] - imag(z)))
        end
        push!(per_device, comps)
    end
    m = ctx.model
    expr = if norm === :squared
        JuMP.@expression(m, sum(sum(c^2 for c in comps) for comps in per_device))
    elseif norm === :magnitude
        # ONE grouped norm per device — this is what makes it a group-lasso.
        # Per-device scale: a shared one would give a small device an eps sized
        # for the largest in the fleet.
        parts = [BMOPFTools.smooth_norm(ctx, comps; scale=scales[k],
                                        eps_rel=eps_rel, name="$(name)[$k]")
                 for (k, comps) in enumerate(per_device)]
        JuMP.@expression(m, sum(parts))
    else
        t = JuMP.@variable(m, lower_bound = 0.0, base_name = "objmax_$(name)")
        for comps in per_device
            JuMP.@constraint(m, sum(c^2 for c in comps) <= t)
        end
        JuMP.set_start_value(t, max(1e-9, (maximum(scales) * 1e-2)^2))
        JuMP.@expression(m, t)
    end
    return BMOPFTools.OpfObjectiveTerm(name, expr;
        weight = weight, units = _norm_result_unit(norm, :A),
        valid_sense = norm === :max ? :min : :any,
        purpose = "control effort (injected-current deviation from reference) " *
                  "over $(length(specs)) device(s), $(norm) norm")
end

# ── Voltage unbalance factor ──────────────────────────────────────────────────
# VUF = |V2|/|V1| is a ratio of magnitudes, which looks like the one place a
# square root is unavoidable. It is not — and reaching for `smooth_norm` here is
# actively wrong.
#
# The shifted norm subtracts eps from BOTH numerator and denominator. Sized for
# a norm heading to zero (eps_rel = 1e-3 of a 260 V scale, so eps = 0.26 V) it
# is comparable to the numerator itself: a true |V2| of 0.6 V and |V1| of 230 V
# gives (0.6 - 0.26)/(230 - 0.26) instead of 0.6/230, an error of 43%. The eps
# that CONDITIONS a vanishing norm is the eps that DESTROYS a ratio built on it.
#
# So VUF is stamped as the ratio of SQUARED magnitudes:
#
#     VUF^2 = (|V2| / |V1|)^2 = (V2r^2 + V2i^2) / (V1r^2 + V1i^2)
#
# Exact, smooth, no eps, and trivially identical in per-unit and SI because the
# voltage base cancels in the ratio. VUF^2 is strictly monotone in VUF, so
# minimizing one minimizes the other and the ordering of solutions is unchanged;
# recover the percentage post-solve with `sqrt`.

"""
    BMOPFTools.opf_vuf_term(ctx, buses; weight=1.0, percent=true, name=:vuf_squared)

An [`OpfObjectiveTerm`](@ref) penalizing the **squared** voltage unbalance
factor, `Σ (|V₂|/|V₁|)²`, over `buses` — in percent-squared when `percent=true`
(EN 50160 and IEC 61000-2-2 state their 2% limit as a percentage, so `2.0`
there corresponds to `4.0` here).

Squared deliberately, and this is the interesting part. `VUF` is a ratio of
magnitudes, which looks like the one objective that must have a square root in
it. Building it from [`smooth_norm`](@ref) is actively wrong: the shift subtracts
`ε` from numerator and denominator alike, and an `ε` sized to condition a norm
heading toward zero is comparable to the numerator itself — a true `|V₂|` of
0.6 V against `ε = 0.26 V` mis-states the ratio by more than 40%. The squared
ratio needs no `ε` at all and is exact and smooth.

!!! warning "This is a squared-VUF PENALTY, not a drop-in for VUF"
    `x ↦ x²` is monotone, so for **one bus as the sole objective** minimizing
    this and minimizing VUF pick the same solution. That equivalence does NOT
    survive either generalization, and both are implemented here:

    * **Summed over several buses**, `Σ VUFᵢ²` and `Σ VUFᵢ` rank differently.
      VUFs of `(0, 2)` give sum `2` and sum-of-squares `4`; `(1.1, 1.1)` give
      `2.2` and `2.42`. Unsquared prefers the first, squared prefers the second.
      Squaring is an implicit preference for evenness. Use `norm=:max` if what
      you mean is the worst bus, which IS order-equivalent to worst-bus VUF.
    * **Combined with another term**, squaring changes the scalarization, so the
      trade-off point against cost or losses moves.

    Take `sqrt` post-solve to report a percentage — see
    [`opf_report_vuf`](@ref).

The voltage base cancels in the ratio, so this term is identical in
`per_unit=true` and `per_unit=false` by construction.

!!! warning "Requires `vpos_min` on every listed bus"
    A ratio is well posed only while its denominator is bounded away from zero,
    and `|V₁|` is decision-dependent. Every listed bus must declare `vpos_min`,
    which `bus.jl` then enforces as an actual constraint; this throws otherwise
    rather than handing the solver a term it can drive to `0/0`.

    Prefer [`opf_sequence_term`](@ref) unless you specifically need the ratio:
    with `|V₁|` near nominal the two order solutions almost identically, and
    `|V₂|²` has no denominator to guard.

!!! note "A LIMIT is better expressed as `vuf_max`"
    If the intent is a standard's unbalance limit rather than a penalty, declare
    the bus field `vuf_max` instead. It is enforced exactly as
    `|V₂|² ≤ u² |V₁|²` — no square roots, no nominal-voltage assumption, and
    dimensionless so it needs no per-unit conversion. `vneg_max` bounds `|V₂|`
    ABSOLUTELY and is only equivalent to a ratio limit if `|V₁|` is treated as
    fixed at nominal.

    Note also that a standard's limit is a TEMPORAL compliance criterion
    (EN 50160:2010 requires 95 % of a week's 10-minute means to comply); a snapshot OPF
    constrains one instant and does not by itself demonstrate compliance.
"""
function BMOPFTools.opf_vuf_term(ctx::OpfContext, buses;
                                 weight::Real = 1.0,
                                 percent::Bool = true,
                                 name::Symbol = :vuf_squared)
    ids = buses isa AbstractString ? [String(buses)] : [String(b) for b in buses]
    isempty(ids) && throw(ArgumentError(
        "opf_vuf_term: `buses` is empty; nothing would be penalized."))
    parts = Any[]
    for b in ids
        bus = get(get(ctx.net, "bus", Dict{String,Any}()), b, nothing)
        bus isa AbstractDict || throw(ArgumentError("bus '$b' is not in the network"))
        vpos_min = get(bus, "vpos_min", nothing)
        (vpos_min isa Real && Float64(vpos_min) > 0) || throw(ArgumentError(
            "opf_vuf_term: bus '$b' has no positive `vpos_min`. VUF is a ratio, " *
            "and its denominator |V1| is decision-dependent, so the objective " *
            "is only well posed while a positive-sequence lower bound is " *
            "ENFORCED on the model. Declare `vpos_min` on the bus, or use " *
            "`opf_sequence_term` (|V2| alone), which needs no denominator."))
        (n_r, n_i) = BMOPFTools.opf_sequence_voltage(ctx, b; component=:negative)
        (d_r, d_i) = BMOPFTools.opf_sequence_voltage(ctx, b; component=:positive)
        # No base conversion: the ratio is dimensionless, so the voltage base
        # cancels and the term is mode-independent without any scaling.
        push!(parts, JuMP.@expression(ctx.model,
            (n_r^2 + n_i^2) / (d_r^2 + d_i^2)))
    end
    factor = percent ? 100.0^2 : 1.0
    return BMOPFTools.OpfObjectiveTerm(name,
        JuMP.@expression(ctx.model, factor * sum(parts));
        weight = weight,
        units = percent ? :percent_squared : :dimensionless,
        purpose = "squared voltage unbalance factor (|V2|/|V1|)^2 over " *
                  "$(length(ids)) bus(es)" * (percent ? ", in percent^2" : ""))
end

# ── Post-solve reporting ──────────────────────────────────────────────────────
# Every term above is an expression in the model. After a solve a caller wants
# the PHYSICAL quantity back — volts, amps, percent — without reconstructing the
# Fortescue transform or remembering that the VUF term is squared. Telling users
# to do that by hand is how the squared/unsquared confusion gets reintroduced.

"""
    BMOPFTools.opf_report_sequence_voltage(ctx, bus; component=:negative) -> Float64

Solved symmetrical-component voltage magnitude at `bus`, **in volts**, in either
unit mode. Call after `JuMP.optimize!`.
"""
function BMOPFTools.opf_report_sequence_voltage(ctx::OpfContext,
                                                bus::AbstractString;
                                                component::Symbol = :negative)
    (re, ie) = BMOPFTools.opf_sequence_voltage(ctx, bus; component=component)
    return hypot(JuMP.value(re), JuMP.value(ie)) *
           BMOPFTools.opf_physical_scale(ctx, :V; bus=String(bus))
end

"""
    BMOPFTools.opf_report_vuf(ctx, bus; percent=true) -> Float64

Solved voltage unbalance factor `|V₂|/|V₁|` at `bus`, as a percentage by default.

The counterpart to [`opf_vuf_term`](@ref), which minimizes the SQUARED ratio:
this returns the unsquared, directly comparable number. Reporting the objective
value as if it were a VUF is a mistake this exists to prevent. Dimensionless, so
it is identical in both unit modes.
"""
function BMOPFTools.opf_report_vuf(ctx::OpfContext, bus::AbstractString;
                                   percent::Bool = true)
    v2 = hypot(JuMP.value.(BMOPFTools.opf_sequence_voltage(ctx, bus;
                                                           component=:negative))...)
    v1 = hypot(JuMP.value.(BMOPFTools.opf_sequence_voltage(ctx, bus;
                                                           component=:positive))...)
    v1 > 0 || throw(ErrorException(
        "bus '$bus' solved with |V1| = 0, so VUF is undefined there. A bus " *
        "carrying a VUF penalty or a vuf_max bound should declare vpos_min."))
    return (percent ? 100.0 : 1.0) * v2 / v1
end

# Solved unbalance rate max_k |m_k − m̄| / m̄ at `bus`, from the solved phasors.
# `kind` :lvur uses the line-to-line magnitudes (pairs ab, bc, ca in
# declaration order), :pvur the phase magnitudes with the sequence terms'
# reference (phase-to-neutral where the neutral floats). The same selection as
# the `lvur_max`/`pvur_max` rows in bus.jl and the post-solve verifier.
function _report_unbalance_rate(ctx::OpfContext, bus::AbstractString, kind::Symbol,
                                percent::Bool)
    name = kind === :lvur ? "LVUR" : "PVUR"
    b = get(get(ctx.net, "bus", Dict()), String(bus), nothing)
    b === nothing && throw(ArgumentError("opf_report_$(lowercase(name)): unknown bus '$bus'"))
    roles = BMOPFTools._terminal_roles(ctx.net)
    phases = BMOPFTools._sequence_phase_terminals(roles, b)
    length(phases) == 3 || throw(ArgumentError(
        "opf_report_$(lowercase(name)): $name is defined over three phase terminals; " *
        "bus '$bus' has $(length(phases))"))
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    U(t) = complex(JuMP.value(vr[(String(bus), t)]), JuMP.value(vi[(String(bus), t)]))
    neutral = BMOPFTools._declared_bus_neutral(roles, b)
    ref = neutral === nothing ? 0.0im : U(neutral)
    ms = kind === :lvur ?
        [abs(U(phases[k]) - U(phases[mod1(k + 1, 3)])) for k in 1:3] :
        [abs(U(t) - ref) for t in phases]
    m̄ = sum(ms) / 3
    m̄ > 0 || throw(ErrorException(
        "bus '$bus' solved with a zero mean voltage magnitude, so $name is undefined there."))
    return (percent ? 100.0 : 1.0) * maximum(abs(m - m̄) for m in ms) / m̄
end

"""
    BMOPFTools.opf_report_lvur(ctx, bus; percent=true) -> Float64
    BMOPFTools.opf_report_pvur(ctx, bus; percent=true) -> Float64

Return the solved line or phase voltage unbalance rate at `bus`, as a
percentage by default (`percent=false` gives the ratio).

The rate is the largest deviation of the three line-to-line (LVUR) or phase
(PVUR) voltage magnitudes from their mean, divided by the mean. PVUR uses
phase-to-neutral voltages where the bus neutral floats and phase-to-ground
voltages otherwise, as the sequence terms do. The value is computed from the
solved phasors, so the bus need not carry `lvur_max`/`pvur_max`, and it is the
same in both unit modes.

Domain: a bus with exactly three phase terminals; any other bus throws an
`ArgumentError`. A zero mean magnitude throws an `ErrorException`. See
[Choosing an objective](@ref objectives) for how LVUR, PVUR and VUF differ.
"""
BMOPFTools.opf_report_lvur(ctx::OpfContext, bus::AbstractString; percent::Bool = true) =
    _report_unbalance_rate(ctx, bus, :lvur, percent)

"""
    BMOPFTools.opf_report_pvur(ctx, bus; percent=true) -> Float64

Return the solved phase voltage unbalance rate at `bus`; see
[`opf_report_lvur`](@ref).
"""
BMOPFTools.opf_report_pvur(ctx::OpfContext, bus::AbstractString; percent::Bool = true) =
    _report_unbalance_rate(ctx, bus, :pvur, percent)

"""
    BMOPFTools.opf_report_current(ctx, block, id; side=:from, quantity=:neutral,
                                  component=:zero) -> Float64

Solved branch current magnitude, **in amps**, in either unit mode. `quantity` is
`:neutral` or `:sequence`.
"""
function BMOPFTools.opf_report_current(ctx::OpfContext, block::AbstractString,
                                       id::AbstractString;
                                       side::Symbol = :from,
                                       quantity::Symbol = :neutral,
                                       component::Symbol = :zero)
    quantity in (:neutral, :sequence) || throw(ArgumentError(
        "quantity must be :neutral or :sequence; got $quantity"))
    (re, ie) = quantity === :neutral ?
        BMOPFTools.opf_neutral_current(ctx, block, id; side=side) :
        BMOPFTools.opf_sequence_current(ctx, block, id; side=side,
                                        component=component)
    bus = _element_bus(ctx, block, id, side)
    return hypot(JuMP.value(re), JuMP.value(ie)) *
           BMOPFTools.opf_physical_scale(ctx, :A; bus=bus)
end
