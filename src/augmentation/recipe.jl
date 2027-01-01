# Manifest rule of voltage bounds that no standard states.
const _PLANNING_PRACTICE_RULE = "planning_practice"

"""
    AugmentationRecipe

Parameters controlling which augmentation passes run and what default values
they inject.  Defaults are study policies and approximations; select them for the supported
network and record the assumptions. Synthetic thermal estimation is opt-in.

Construct with keyword arguments:

    recipe = AugmentationRecipe(vpn_lv_pu = (0.85, 1.15))

or use [`default_recipe`](@ref) to get the unmodified defaults.

## Declared supply voltage fallbacks

Voltage bounds are expressed as percentages of a *declared supply voltage*,
not the transformer rated voltage.  The authoritative source is the optional
`v_declared` field on the bus (V).  When absent, the recipe fallbacks below
are used; when those are `nothing`, the bus's `v_nom` from voltage-level
analysis is used as a last resort.

The declared voltage is expressed **per conductor** (phase-to-ground ≈
phase-to-neutral), the same basis as `v_nom`.  Each bound entry uses the multiple
of it that its own conductor or pair has in the supply connection: 1 to the
neutral (√3 on a verified high leg), √3 or 2 between two phases, or the rating
of a winding across them. Where the case does not determine it, no bound is
written, and the manifest and `W.PROV.VOLTAGE_BOUND_UNDETERMINED` say why.  Set the fallbacks to the per-conductor declared voltage for
the deployment region, e.g. `v_declared_lv = 230.0` for Europe/Australia
(230 V L-N → 400 V L-L); for an 11 kV (L-L) MV system use
`v_declared_mv = 11000 / √3 ≈ 6350.0`.

Full precedence for the declared voltage, highest first:

1. `bus["v_declared"]` — explicit, set at import time
2. the optional **voltage-snap** pass (`[augment.voltage_snap]` in the TOML
   `config`) — snaps `v_nom` to a standard IEC/ANSI level and writes
   `v_declared`; never overrides an explicit `v_declared`
3. these recipe fallbacks (`v_declared_lv/mv/hv`); with `v_declared_lv_tol`
   set, `v_declared_lv` applies only to buses whose `v_nom` is within that
   fraction of it, so a 277 V bus is not declared at 120 V
4. `v_nom` from voltage-level analysis

Snapping (off by default) is the recommended way to pull imported 240/250 V
transformers onto the standard 230 V without per-bus editing.
"""
Base.@kwdef struct AugmentationRecipe
    # ── Declared supply voltage fallbacks (V) ────────────────────────────────
    # Used when bus["v_declared"] is absent. `nothing` → fall back to v_nom.
    v_declared_lv :: Union{Float64,Nothing} = nothing   # e.g. 230.0 for EU/AU (L-N)
    v_declared_lv_tol :: Union{Float64,Nothing} = nothing   # `nothing` → every LV bus
    v_declared_mv :: Union{Float64,Nothing} = nothing   # e.g. 6350.0 (= 11 kV L-L /√3)
    v_declared_hv :: Union{Float64,Nothing} = nothing

    # ── Phase-to-neutral bounds (four-wire buses with neutral) ────────────────
    # Applied as fractions of the declared phase-to-neutral voltage.
    # LV: EN 50160:2010, 4.2.2 (±10 %, 95-%-of-week criterion).
    # MV: planning practice, not a standard's limit. Planners often hold ±6 % to
    # budget for the voltage drop to LV customers; EN 50160 itself allows ±10 %
    # at MV (`voltage_limit_recipe("EN50160")` applies that). HV buses with a
    # neutral take the MV band.
    vpn_lv_pu :: Tuple{Float64,Float64} = (0.90, 1.10)   # EN 50160 LV
    vpn_mv_pu :: Tuple{Float64,Float64} = (0.94, 1.06)   # DSO planning MV ±6 %

    # ── Phase-to-phase bounds ─────────────────────────────────────────────────
    # Fractions of the nominal voltage between the two phases (`conductor_nominals.jl`).
    # For three-wire buses this is the only phase-voltage constraint available.
    # HV (three-wire only in practice): ±5 % transmission planning band, likewise
    # planning practice and not an EN 50160 value.
    vpp_lv_pu :: Tuple{Float64,Float64} = (0.90, 1.10)   # EN 50160 LV ±10 %
    vpp_mv_pu :: Tuple{Float64,Float64} = (0.94, 1.06)   # DSO planning MV ±6 %
    vpp_hv_pu :: Tuple{Float64,Float64} = (0.95, 1.05)   # transmission ±5 %

    # ── Instantaneous negative/positive sequence ratio study limit ─────────
    # "Under normal operating conditions … the negative-sequence component
    # shall not exceed 2 % of the positive-sequence component."
    # Legacy keyword: controls the dimensionless vuf_max ratio written to 3-phase buses.
    vneg_max_pu :: Float64 = 0.02

    # ── Rule named in the manifest for the vpn/vpp bounds, per level ─────────
    # `voltage_limit_recipe` sets it to the preset the bounds come from.
    # The LV clause number is the one EN 50160:2010/A1:2015, Annex ZA, refers to.
    # `mv_limit_rule` names the source of `vpn_mv_pu` and `vpp_mv_pu`, and
    # `hv_limit_rule` that of `vpp_hv_pu`. Bounds whose rule is "planning_practice"
    # are recorded with confidence `:heuristic`, all others with `:standard`.
    lv_limit_rule :: String = "EN50160:2010§4.2.2"
    mv_limit_rule :: String = _PLANNING_PRACTICE_RULE
    hv_limit_rule :: String = _PLANNING_PRACTICE_RULE

    # ── Intra-bus angle-difference window ─────────────────────────────────────
    # Symmetric window (radians) injected as va_diff_min = −window, va_diff_max =
    # +window around the nominal phase offset (va_nom). ±30° pins the
    # rotation of the supply while staying well inside the tangent-valid (−π/2, π/2)
    # regime. Applied to 3-phase (va_nom = [0,∓2π/3,±2π/3], by the sequence in which
    # the supply shows that the bus lists its phases) and split-phase
    # (va_nom = [0,π]) buses only. Off by default (stricter, init-sensitive).
    va_diff_window_rad :: Float64 = 0.5236   # ≈ 30°

    # ── Solver regularization: phase-to-ground envelope ──────────────────────
    # This is a hyperparameter, not a power-quality guarantee.  It widens the
    # feasible set so the solver has room to find a feasible point even at the
    # edge of the power-quality window.  Applied to ALL buses that lack v_min/
    # v_max, regardless of voltage level or wire configuration.  Set to
    # `nothing` to disable (no v_min/v_max injection).
    v_min_pu :: Union{Float64,Nothing} = 0.85
    v_max_pu :: Union{Float64,Nothing} = 1.15

    # ── Thermal limits ───────────────────────────────────────────────────────
    conductor_type :: Symbol = :underground   # :underground | :overhead

    # Minimum provenance confidence required before inferring i_max from a resistance.
    # :high   — only distinct matrices (an impedance-structure gate, not ampacity confidence)
    # :medium — distinct OR near-balanced (default)
    # :low    — any linecode including sequence-derived
    thermal_min_confidence :: Symbol = :medium

    # What the thermal pass does with an inferred rating.
    # :enforce    — write it as the linecode's i_max, an enforced thermal limit
    # :scale_only — record it as a current-scale hint in
    #               meta.provenance.current_scale_hints for
    #               OpfScaling(:zonal_ampacity); no limit is added
    thermal_mode :: Symbol = :enforce

    # ── Reactive capability ──────────────────────────────────────────────────
    # EN 50549-1:2019 requires cos φ ≥ 0.90 for LV-connected DERs.
    # Q_max = P_max × tan(arccos(0.90)) ≈ 0.484 × P_max (symmetric, P-based).
    # 0.95 gives Q_max ≈ 0.329 × P_max; it does not reproduce IEEE 1547-2018,
    # which sets reactive capability as a fraction of nameplate kVA (Category B:
    # 44 % injecting and absorbing; Category A: 44 % injecting, 25 % absorbing).
    q_capability_pf :: Float64 = 0.90

    # ── Slack generator ──────────────────────────────────────────────────────
    slack_cost :: Float64 = 1.0

    # ── IBR dispatch defaults ────────────────────────────────────────────
    # Default reactive-capability power factor for IBRs that have no
    # power_factor or volt_var control profile.  EN 50549-1:2019: cos φ ≥ 0.90 for LV DERs.
    ibr_default_pf :: Float64 = 0.90

    # ── DC network defaults ──────────────────────────────────────────────────
    # Fractional band around the nominal line-to-ground DC voltage used to fill
    # missing dc_bus v_dc_min/v_dc_max (e.g. 0.10 → ±10 %). The nominal magnitude
    # is taken from any present |v_dc_min|/|v_dc_max| midpoint, else left absent.
    dc_v_band_frac :: Float64 = 0.10

    # ── Pass enable flags ────────────────────────────────────────────────────
    apply_v_bounds        :: Bool = true
    apply_vpn_bounds      :: Bool = true
    apply_vpp_bounds      :: Bool = true
    apply_vneg_bounds     :: Bool = true
    apply_va_diff_bounds  :: Bool = false   # opt-in: angle constraints are init-sensitive
    apply_thermal         :: Bool = false
    # Convert per-conductor apparent-power limits (s_max) on lines/switches that
    # lack a current limit into an equivalent i_max = s_max / v_ref. Opt-in: the
    # conversion is only exact at the reference voltage, and current is the
    # preferred thermal representation for lines/switches. Transformers are never
    # converted — they keep the apparent-power nameplate as canonical.
    apply_power_to_current :: Bool = false
    apply_q_bounds        :: Bool = true
    apply_slack_generator :: Bool = true
    apply_ibr        :: Bool = true
    apply_dc         :: Bool = true
end

"""
    default_recipe() -> AugmentationRecipe

Return an [`AugmentationRecipe`](@ref) with all defaults as specified in the
package documentation.
"""
default_recipe() = AugmentationRecipe()
