# IBR augmentation pass.
#
# Derives missing P and Q bounds for IBR objects before the OPF is run.
#
# P bounds
# ────────
# If p_max is absent, it is derived per phase from p_avail (split by
# `_ibr_p_avail_per_coil`: in proportion to the per-phase s_max ratings when
# present, else equally) or from s_max. When
# p_min is absent, PV gets p_min = 0 (no active-power absorption) and BATTERY
# gets p_min = -p_max (charge limit assumed equal to discharge limit).
#
# Q bounds
# ────────
# If an IBR references a control_profile with a "power_factor" sub-object,
# missing q_min/q_max are left absent — the OPF engine enforces the exact PF coupling
# as a bilinear equality constraint (Q = f(P)).
#
# An IBR under a Volt-var law gets no box either: the law sets Q as a fraction of
# s_max, and the OPF bounds P and Q together by the s_max circle. A box from a
# power factor scales with p_max instead, so it would cut the curve whenever the
# available active power is low. The manifest records the choice.
#
# For all other ibrs that lack explicit q_min/q_max, symmetric bounds are
# derived from p_max using the recipe's ibr_default_pf (EN 50549-1 default
# cos φ = 0.90 for LV-connected DERs).
#
# STATCOM prime movers
# ────────────────────
# A STATCOM (or D-STATCOM in distribution parlance) is a shunt-connected VSC
# with no active-power source: it exchanges purely reactive power, bounded by
# the converter apparent-power rating. It is therefore an IBR with P clamped to
# zero (converter losses neglected at this fidelity) and the full per-phase
# s_max made available as symmetric reactive capability (q_max = s_max).

function _apply_ibr_augmentation!(net′::Dict{String,Any},
                                        entries::Vector{TransformEntry},
                                        r::AugmentationRecipe)
    ibrs = get(net′, "ibr", Dict())
    isempty(ibrs) && return
    profiles  = get(net′, "control_profile", Dict())

    pf      = r.ibr_default_pf
    # Keep the published EN 50549-1 label for pf = 0.90; any other pf is a
    # P-based study choice (see `_q_rule`).
    rule, q_conf = pf ≈ 0.90 ?
        ("EN50549-1:2019_cos_phi_$(round(pf, digits=3))_ibr_default", :standard) :
        ("cos_phi_$(round(pf, digits=3))_P_based_ibr_default", :heuristic)
    tan_phi = tan(acos(pf))

    for (inv_id, inv) in ibrs
        inv isa Dict || continue
        tm      = Vector{String}(get(inv, "terminal_map", String[]))
        # Phase-current count follows the topology: length(tm) - 1 assumes a
        # neutral and undercounts a THREE_LEG (delta) IBR by one, truncating the
        # per-phase p_max/q_max boxes it writes below.
        n_phase, _ = _ibr_phase_count(get(inv, "topology", "FOUR_LEG"), tm)
        n_phase >= 1 || continue

        smax_arr = let s = get(inv, "s_max", nothing)
            s isa AbstractVector ? Float64.(s) : Float64[]
        end
        # A coil without a limit gives no value to derive a P or Q limit from.
        unlimited = any(isinf, smax_arr)
        unlimited && (smax_arr = Float64[])

        prime_mover = get(inv, "prime_mover", nothing)
        is_statcom  = prime_mover in ("STATCOM", "DSTATCOM")
        dc_coupled  = get(inv, "dc_link_coupled", false) === true
        p_min_declared = haskey(inv, "p_min")

        # ── STATCOM: shunt converter with no active source ───────────────────
        # Reactive-only (default): each phase's active power is clamped to zero.
        # DC-link-coupled: the phases share one DC link, so per-phase active
        # power is free within the s_max circle but the *net* active power is
        # zero — the converter circulates active power between phases to balance
        # an unbalanced feeder (Heidari & Geth 2024; Deakin, Heidari & Deng 2025).
        if is_statcom
            if dc_coupled && length(smax_arr) >= n_phase
                smax = smax_arr[1:n_phase]
                if !haskey(inv, "p_max")
                    inv["p_max"] = copy(smax)
                    push!(entries, TransformEntry(
                        :ibr, inv_id, "p_max", nothing, copy(smax),
                        "STATCOM_dc_link_circulation", :standard,
                        "DC-link-coupled STATCOM: per-phase p_max = +s_max (circulation)"))
                end
                if !haskey(inv, "p_min")
                    inv["p_min"] = -smax
                    push!(entries, TransformEntry(
                        :ibr, inv_id, "p_min", nothing, -smax,
                        "STATCOM_dc_link_circulation", :standard,
                        "DC-link-coupled STATCOM: per-phase p_min = -s_max (circulation)"))
                end
            elseif !(dc_coupled && unlimited)   # unlimited: the circulation stays free
                zeros_p = fill(0.0, n_phase)
                if !haskey(inv, "p_max")
                    inv["p_max"] = copy(zeros_p)
                    push!(entries, TransformEntry(
                        :ibr, inv_id, "p_max", nothing, zeros_p,
                        "STATCOM_no_active_source", :standard,
                        "STATCOM exchanges no active power; p_max = 0 per phase"))
                end
                if !haskey(inv, "p_min")
                    inv["p_min"] = copy(zeros_p)
                    push!(entries, TransformEntry(
                        :ibr, inv_id, "p_min", nothing, zeros_p,
                        "STATCOM_no_active_source", :standard,
                        "STATCOM exchanges no active power; p_min = 0 per phase"))
                end
            end

            # Q bounds drawn from the converter rating, not from p_max.
            if !haskey(inv, "q_min") && !haskey(inv, "q_max") && length(smax_arr) >= n_phase
                q_max_vec = smax_arr[1:n_phase]
                q_min_vec = -q_max_vec
                inv["q_max"] = q_max_vec
                inv["q_min"] = q_min_vec
                push!(entries, TransformEntry(
                    :ibr, inv_id, "q_max", nothing, q_max_vec,
                    "STATCOM_full_reactive_rating", :standard,
                    "Q_max = s_max per phase (full converter reactive capability)"))
                push!(entries, TransformEntry(
                    :ibr, inv_id, "q_min", nothing, q_min_vec,
                    "STATCOM_full_reactive_rating", :standard,
                    "Q_min = -s_max per phase"))
            end

            _apply_dc_link_bounds!(inv, inv_id, entries, is_statcom, n_phase, p_min_declared)
            continue
        end

        # ── P bounds ─────────────────────────────────────────────────────────
        if !haskey(inv, "p_max")
            p_avail = get(inv, "p_avail", nothing)
            has_smax = length(smax_arr) >= n_phase &&
                all(x -> isfinite(x) && x >= 0, @view smax_arr[1:n_phase]) &&
                sum(@view smax_arr[1:n_phase]) > 0
            p_max_vec = if p_avail isa Number
                # The one rule for splitting p_avail over the coils, shared with
                # the Volt-Watt P_AVAILABLE base in the builder and in
                # solution_check: in proportion to each coil's s_max (so no
                # coil's p_max exceeds its own rating when s_max mirrors an
                # unbalanced load shape), else in equal shares.
                _ibr_p_avail_per_coil(inv, n_phase)
            elseif length(smax_arr) >= n_phase
                smax_arr[1:n_phase]
            else
                nothing
            end
            if p_max_vec !== nothing
                inv["p_max"] = p_max_vec
                src = p_avail !== nothing ?
                    (has_smax ? "p_avail split ∝ per-phase s_max" : "p_avail ÷ $(n_phase) phase(s)") :
                    "s_max per phase"
                push!(entries, TransformEntry(
                    :ibr, inv_id, "p_max", nothing, p_max_vec,
                    "ibr_p_bound", :standard,
                    "p_max derived from $src"))
            end
        end

        if !haskey(inv, "p_min") && get(inv, "prime_mover", nothing) == "PV"
            pmin = fill(0.0, n_phase)
            inv["p_min"] = pmin
            push!(entries, TransformEntry(
                :ibr, inv_id, "p_min", nothing, pmin,
                "PV_prime_mover_unidirectional", :standard,
                "PV cannot absorb active power; p_min = 0 per phase"))
        end

        # A battery charges as well as discharges: without a stated charge
        # rating, assume the charge limit equals the discharge limit. A study
        # with an asymmetric converter or a state-of-charge window sets p_min.
        if !haskey(inv, "p_min") && get(inv, "prime_mover", nothing) == "BATTERY" &&
           get(inv, "p_max", nothing) isa AbstractVector
            pmin = -Float64.(inv["p_max"])
            inv["p_min"] = pmin
            push!(entries, TransformEntry(
                :ibr, inv_id, "p_min", nothing, pmin,
                "BATTERY_symmetric_charge", :heuristic,
                "battery charge limit assumed equal to discharge limit; p_min = -p_max per phase"))
        end

        # ── DC-link net active-power bounds (shared-DC-link converters) ──────
        _apply_dc_link_bounds!(inv, inv_id, entries, is_statcom, n_phase, p_min_declared)

        # ── Q bounds (only when no control law sets Q) ───────────────────────
        has_pf_profile = let cp_id = get(inv, "control_profile", nothing)
            if cp_id isa String
                cp = get(profiles, cp_id, nothing)
                cp isa Dict && haskey(cp, "power_factor")
            else
                false
            end
        end

        if _ibr_active_laws(inv, profiles).volt_var !== nothing
            # A declared box is kept; where it cuts the curve, validation reports
            # W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY.
            (haskey(inv, "q_min") || haskey(inv, "q_max")) && continue
            for field in ("q_min", "q_max")
                push!(entries, TransformEntry(
                    :ibr, inv_id, field, nothing, nothing,
                    "ibr_volt_var_curve_on_s_max_no_q_box", :standard,
                    "no box added: the Volt-var curve sets Q as a fraction of s_max, " *
                    "and s_max limits P and Q together"))
            end
            continue
        end

        if !has_pf_profile && !haskey(inv, "q_min") && !haskey(inv, "q_max")
            p_max = get(inv, "p_max", nothing)
            p_max isa AbstractVector || continue
            isempty(p_max) && continue

            q_max_vec = Float64.(p_max) .* tan_phi
            q_min_vec = -q_max_vec

            inv["q_min"] = q_min_vec
            inv["q_max"] = q_max_vec

            push!(entries, TransformEntry(
                :ibr, inv_id, "q_min", nothing, q_min_vec,
                rule, q_conf,
                "Q_min = -P_max × tan(arccos($(pf)))"))
            push!(entries, TransformEntry(
                :ibr, inv_id, "q_max", nothing, q_max_vec,
                rule, q_conf,
                "Q_max = P_max × tan(arccos($(pf))) ≈ $(round(tan_phi, digits=3)) × P_max"))
        end
    end
end

# Derive the net DC-side active-power bounds for a shared-DC-link converter.
#
# When `dc_link_coupled` is set, the OPF couples the per-phase active powers by
#   p_dc_min ≤ Σ_k P_k ≤ p_dc_max,
# expressing the single DC link's power balance. The converter can then move
# active power between phases (to balance an unbalanced feeder) while the net
# stays inside [p_dc_min, p_dc_max]. Defaults (only filled when absent):
#   • STATCOM  → 0/0 (no active source; pure circulation)
#   • lower    → for a BATTERY, its net charge limit (`_battery_dc_link_lower`).
#                For every other device 0, even when p_min is negative: a coil
#                has to absorb just to pass power to another phase, so p_min < 0
#                does not say that the device can take net power.
#   • upper    → p_avail (curtailable source), else Σ p_max, else 0
# `p_min_declared` says whether the case stated `p_min` itself, as opposed to
# this pass having filled it.
function _apply_dc_link_bounds!(inv::Dict, inv_id, entries::Vector{TransformEntry},
                                is_statcom::Bool, n_phase::Int,
                                p_min_declared::Bool)
    get(inv, "dc_link_coupled", false) === true || return
    # When the converter attaches to a shared dc_bus, the active-power balance is
    # enforced on the DC node (DC KCL), not as a private per-IBR bound.
    haskey(inv, "dc_bus") && return

    is_battery = get(inv, "prime_mover", nothing) == "BATTERY"
    balance_rule = is_statcom ? "STATCOM_dc_link_balance" : "ibr_dc_link_balance"

    if !haskey(inv, "p_dc_min")            # respect explicit values
        lo, rule, confidence, basis = is_battery ?
            _battery_dc_link_lower(inv, n_phase, p_min_declared) :
            (0.0, balance_rule, :standard, "no net absorption")
        inv["p_dc_min"] = lo
        push!(entries, TransformEntry(
            :ibr, inv_id, "p_dc_min", nothing, lo, rule, confidence,
            "DC-link net active-power lower bound Σ P_k ≥ $(lo) W ($basis)"))
    end
    if !haskey(inv, "p_dc_max")
        p_avail = get(inv, "p_avail", nothing)
        from_avail = !is_statcom && p_avail isa Number
        hi = is_statcom ? 0.0 :
             from_avail ? Float64(p_avail) :
             _dc_link_net_limit(inv, "p_max", n_phase)
        # An unlimited rating gives no net limit either; zero would switch the unit off.
        ratings = get(inv, "s_max", nothing)
        hi === nothing && ratings isa AbstractVector &&
            any(x -> x isa Real && isinf(x), ratings) && return
        hi = something(hi, 0.0)
        inv["p_dc_max"] = hi
        # The data model defines p_avail for PV; on a battery its meaning is a guess.
        push!(entries, TransformEntry(
            :ibr, inv_id, "p_dc_max", nothing, hi, balance_rule,
            is_battery && from_avail ? :heuristic : :standard,
            "DC-link net active-power upper bound Σ P_k ≤ $(hi) W"))
    end
end

# Sum of a per-coil limit, or `nothing` when the field states none: absent,
# empty (the OPF reads both as no limit), not a number, or a scalar on a device
# with more than one coil. The OPF refuses a vector of the wrong length, so the
# whole vector counts here.
function _dc_link_net_limit(inv::Dict, field::String, n_phase::Int)
    v = get(inv, field, nothing)
    v isa Number && n_phase != 1 && return nothing
    limits = _ibr_boundvec(v)
    net = sum(limits; init = 0.0)
    return isempty(limits) || isnan(net) ? nothing : net
end

# The default `p_dc_min` of a coupled battery, as (value, rule, confidence,
# basis): the sum of its per-coil charge limits. A battery whose p_max is a
# scalar still has no p_min here; its charge limit is then assumed equal to its
# discharge limit, as the p_min default does for a vector.
function _battery_dc_link_lower(inv::Dict, n_phase::Int, p_min_declared::Bool)
    net = _dc_link_net_limit(inv, "p_min", n_phase)
    if net !== nothing
        confidence = p_min_declared ? :standard : :heuristic
        return net < 0 ?
            (net, "ibr_dc_link_sum_p_min", confidence, "sum of p_min") :
            (0.0, "ibr_dc_link_balance", confidence, "p_min allows no net absorption")
    end
    # An unusable p_min is not replaced by an assumption about the charge limit.
    p_min = get(inv, "p_min", nothing)
    p_min === nothing || p_min == [] ||
        return (0.0, "ibr_dc_link_balance", :heuristic, "p_min is not usable")
    p_max = something(_dc_link_net_limit(inv, "p_max", n_phase), 0.0)
    return p_max > 0 ?
        (-p_max, "BATTERY_symmetric_charge", :heuristic,
         "battery charge limit assumed equal to discharge limit") :
        (0.0, "ibr_dc_link_balance", :heuristic, "the case states no charge limit")
end

# DC-network augmentation.
#
# Fills missing operational defaults on the DC side so a converter-station case is
# OPF-ready without hand-specifying every bound:
#   • dc_bus    → signed line-to-ground v_dc_min/v_dc_max from v_dc_nom ± a band
#                 (recipe.dc_v_band_frac); only when both are absent and v_dc_nom
#                 is present. Sign-preserving so the ordering min ≤ max holds.
#   • dc_source → p_min = 0, p_max = p (curtailable) when bounds are absent.
# Existing values are never overwritten.
function _apply_dc_network_augmentation!(net′::Dict{String,Any},
                                               entries::Vector{TransformEntry},
                                               r::AugmentationRecipe)
    frac = r.dc_v_band_frac

    for (id, b) in get(net′, "dc_bus", Dict())
        b isa Dict || continue
        (haskey(b, "v_dc_min") || haskey(b, "v_dc_max")) && continue
        nom = get(b, "v_dc_nom", nothing)
        nom isa AbstractVector && !isempty(nom) || continue
        nomf = Float64.(nom)
        vmin = [v - frac * abs(v) for v in nomf]
        vmax = [v + frac * abs(v) for v in nomf]
        b["v_dc_min"] = vmin
        b["v_dc_max"] = vmax
        push!(entries, TransformEntry(
            :dc_bus, id, "v_dc_min", nothing, vmin,
            "dc_v_band_$(round(frac, digits=3))", :standard,
            "Signed line-to-ground v_dc_min = v_dc_nom − $(round(100frac))% |v_dc_nom|"))
        push!(entries, TransformEntry(
            :dc_bus, id, "v_dc_max", nothing, vmax,
            "dc_v_band_$(round(frac, digits=3))", :standard,
            "Signed line-to-ground v_dc_max = v_dc_nom + $(round(100frac))% |v_dc_nom|"))
    end

    for (id, s) in get(net′, "dc_source", Dict())
        s isa Dict || continue
        p = get(s, "p", nothing)
        p isa Number || continue
        if !haskey(s, "p_min")
            s["p_min"] = 0.0
            push!(entries, TransformEntry(
                :dc_source, id, "p_min", nothing, 0.0,
                "dc_source_curtailable", :standard,
                "DC source p_min = 0 (curtailable)"))
        end
        if !haskey(s, "p_max")
            s["p_max"] = Float64(p)
            push!(entries, TransformEntry(
                :dc_source, id, "p_max", nothing, Float64(p),
                "dc_source_curtailable", :standard,
                "DC source p_max = p (rated injection)"))
        end
    end
end

# Smart-IBR (Volt-var / Volt-watt) default-characteristic augmentation.
#
# Config-driven (mirrors the voltage-snap pass): when [augment.smart_ibr] is
# enabled, any volt_var/volt_watt sub-object that a control_profile declares but
# leaves blank is filled from the selected regional preset (e.g. AS/NZS 4777.2:2020
# "Aus_A" for Queensland). Fields already present are never overwritten, so a
# study can pin individual breakpoints and let the rest default.
#
# The breakpoints of a preset are volts on the nominal voltage of its region
# (`v_nominal`) and across the terminals its `voltage_reference` names. They are
# installed as they stand only where every unit under the profile reads that
# voltage, within `_PRESET_NOMINAL_RTOL`. Anywhere else the law is left as the
# case has it and a Finding says why: on another voltage the curve would hold the
# unit at one end. With `other_voltage = "scale"` a known voltage scales the
# breakpoints instead, recorded as a study assumption and reported with the voltage
# used, which holds the source set-point where no nominal is declared. A law that states its own
# breakpoints takes no voltage from the preset and is not checked.

# How far the nominal voltage a unit reads may be from the preset's. A 230 V
# network has 220 V and 240 V services and transformers rated 250 V (433 V phase to
# phase, 8.7 % above). The high leg of a 120/240 V delta (207.8 V, 9.6 % below) and
# 254 V (10.4 % above) are other systems.
const _PRESET_NOMINAL_RTOL = 0.09
# Rounding of a computed voltage (230 × 1.09 is 250.70000000000002) must not decide
# at the edge of that window. Far below any difference between two ratings.
const _PRESET_NOMINAL_SLACK = 1e-9
# One profile holds one curve, so scaling needs one voltage. Levels reached through
# different transformers of one rating differ by rounding of their ratios.
const _PRESET_COMMON_VOLTAGE_RTOL = 1e-3
const _PRESET_OTHER_VOLTAGE = ("refuse", "scale")

function _apply_smart_ibr_augmentation!(net′::Dict{String,Any},
                                              entries::Vector{TransformEntry},
                                              cfg::Dict, findings::Vector{Finding},
                                              bus_voltage_map)
    get(cfg, "enabled", false) === true || return
    other_voltage = get(cfg, "other_voltage", "refuse")
    other_voltage in _PRESET_OTHER_VOLTAGE || throw(ArgumentError(
        "augment.smart_ibr.other_voltage must be one of " *
        "$(join(_PRESET_OTHER_VOLTAGE, ", ")); got $(repr(other_voltage))"))
    region  = String(get(cfg, "region", "Aus_A"))
    regions = get(cfg, "regions", Dict())
    rdef    = get(regions, region, nothing)
    rdef isa Dict || (@warn "smart_ibr: region '$region' not found in config — skipping"; return)

    profiles = get(net′, "control_profile", Dict())
    profiles isa Dict || return

    voltages = nothing      # built once, for the first law that needs it
    for cp_id in sort!(collect(keys(profiles)))
        cp = profiles[cp_id]
        cp isa Dict || continue
        for law in ("volt_var", "volt_watt")
            sub = get(cp, law, nothing)
            sub isa Dict || continue            # only fill a declared sub-object
            rlaw = get(rdef, law, nothing)
            rlaw isa Dict || continue
            factor, confidence, suffix, basis = 1.0, :standard, "", ""
            if haskey(rlaw, "breakpoints") && !haskey(sub, "breakpoints")
                voltages === nothing && (voltages = _ConnectionVoltages(net′,
                    Dict{String,Float64}(bus_voltage_map)))
                fit = _preset_voltage_fit(voltages, cp_id, law, sub, rlaw,
                                          get(rdef, "v_nominal", nothing), other_voltage)
                if fit.code !== nothing
                    push!(findings, _preset_refusal(fit, cp_id, law, region))
                    continue
                end
                factor = fit.factor
                if fit.scaled
                    confidence, suffix = :heuristic, "_scaled"
                    push!(findings, _preset_scaled(fit, cp_id, law, region, rlaw["breakpoints"]))
                    basis = "; breakpoints scaled by $(round(factor; sigdigits=6)) from the " *
                            "preset's $(fit.detail["v_preset"]) V to the $(fit.voltage) V the units read"
                end
            end
            for (field, val) in rlaw
                haskey(sub, field) && continue  # respect explicit values
                new = field == "breakpoints" && !isone(factor) ? factor .* Float64.(val) : deepcopy(val)
                sub[field] = new
                push!(entries, TransformEntry(
                    :control_profile, cp_id, "$(law).$(field)", nothing, deepcopy(new),
                    "AS_NZS_4777.2:2020_$(region)_$(law)_default$(suffix)", confidence,
                    "$(law) $(field) defaulted from region $(region)$(basis)"))
            end
        end
    end
end

# Whether the breakpoints of a preset law fit the units under profile `cp_id`:
# `(code, scaled, factor, voltage, detail)`, `code` naming the Finding when they
# are not installed.
function _preset_voltage_fit(voltages, cp_id, law, sub, rlaw, v_preset, other_voltage)
    detail = Dict{String,Any}("law" => law, "v_preset" => v_preset, "units" => Dict{String,Any}())
    result(code; scaled=false, factor=1.0, voltage=nothing) =
        (; code, scaled, factor, voltage, detail)
    undecided(reason) = (detail["reason"] = reason; result("W.IBR.PRESET_VOLTAGE_UNKNOWN"))
    preset_reference = get(rlaw, "voltage_reference", "PN_PER_PHASE")
    reference = get(sub, "voltage_reference", preset_reference)
    detail["voltage_reference"] = reference
    v_preset isa Real && !(v_preset isa Bool) && isfinite(v_preset) && v_preset > 0 ||
        return undecided("no_preset_nominal")
    preset_between = startswith(uppercase(string(preset_reference)), "PP")
    detail["preset_between_phases"] = preset_between
    units = Dict(string(id) => inv for (id, inv) in _table(voltages.context.net, "ibr")
                 if inv isa AbstractDict && get(inv, "control_profile", nothing) == cp_id)
    isempty(units) && return undecided("no_unit")

    volts = Float64[]
    for id in sort!(collect(keys(units)))
        read = _ibr_monitored_nominals(voltages, units[id], reference)
        detail["units"][id] = read.volts === nothing ?
            Dict{String,Any}("reason" => read.reason) :
            Dict{String,Any}("v_nominal" => read.volts, "between_phases" => read.between_phases)
        read.volts === nothing && continue
        append!(volts, read.volts)
        # Why a unit does not fit: the voltage, the connection, or both.
        detail["units"][id]["mismatch"] = String[
            (all(v -> abs(v / v_preset - 1) <= _PRESET_NOMINAL_RTOL + _PRESET_NOMINAL_SLACK,
                 read.volts) ? () : ("voltage",))...,
            (read.between_phases == preset_between ? () : ("connection",))...]
    end
    unknown = [r["reason"] for r in values(detail["units"]) if haskey(r, "reason")]
    isempty(unknown) || return undecided(join(sort!(unique(unknown)), ", "))
    all(r -> isempty(r["mismatch"]), values(detail["units"])) && return result(nothing)
    lo, hi = extrema(volts)
    one_voltage = hi - lo <= _PRESET_COMMON_VOLTAGE_RTOL * hi
    detail["one_voltage"] = one_voltage
    other_voltage == "scale" && one_voltage || return result("W.IBR.PRESET_VOLTAGE_MISMATCH")
    voltage = (lo + hi) / 2
    result(nothing; scaled=true, factor=voltage / v_preset, voltage=round(voltage; digits=2))
end

# "'pv' (400.0 V between phases)", at most five of them.
function _preset_unit_list(units)
    shown = map(sort!(collect(units); by=first)) do (id, r)
        haskey(r, "reason") ? "'$id' ($(r["reason"]))" :
            "'$id' ($(join(unique(round.(r["v_nominal"]; digits=1)), "/")) V " *
            (r["between_phases"] ? "between phases" : "phase to return") *
            (get(r, "mismatch", nothing) == ["connection"] ?
                "; the voltage fits, the connection does not" : "") * ")"
    end
    length(shown) > 5 && (shown = [shown[1:5]; "$(length(shown) - 5) more"])
    join(shown, ", ")
end

function _preset_refusal(fit, cp_id, law, region)
    d = fit.detail
    head = "Control profile '$cp_id': the $law curve of region $region was not installed"
    message = if fit.code == "W.IBR.PRESET_VOLTAGE_UNKNOWN"
        unread = filter(u -> haskey(u.second, "reason"), d["units"])
        head * ", because " * (d["reason"] == "no_unit" ? "no IBR uses the profile" :
            d["reason"] == "no_preset_nominal" ? "the region states no v_nominal" :
            "the nominal voltage of a unit is not known") * "." *
            (isempty(unread) ? "" : " Units: $(_preset_unit_list(unread)).")
    else
        # Only the units that keep the curve out are named; the rest are counted.
        other = filter(u -> !isempty(u.second["mismatch"]), d["units"])
        n_fit = length(d["units"]) - length(other)
        head * ". Its breakpoints are volts on a $(d["v_preset"]) V nominal " *
            (d["preset_between_phases"] ? "between phases" : "phase to return") *
            ", and these units read another voltage: $(_preset_unit_list(other))." *
            (n_fit == 0 ? "" : " The curve fits the other $n_fit: give the units " *
                "named here a control profile of their own.")
    end
    Finding(WARNING, fit.code, :augmentation, :control_profile, cp_id, message, d)
end

# A scaled curve takes its volts from the case, so say which voltage that was.
function _preset_scaled(fit, cp_id, law, region, published)
    d = merge(fit.detail, Dict{String,Any}("v_scaled_to" => fit.voltage, "factor" => fit.factor,
        "breakpoints" => fit.factor .* Float64.(published)))
    Finding(INFO, "I.IBR.PRESET_SCALED", :augmentation, :control_profile, cp_id,
        "Control profile '$cp_id': the $law curve of region $region was scaled from " *
        "$(d["v_preset"]) V to $(fit.voltage) V, with breakpoints at " *
        "$(join(round.(d["breakpoints"]; digits=1), ", ")) V. That voltage is the one " *
        "the units read in this case; if it includes a source set-point above or below " *
        "nominal, declare the nominal voltage in the bus's v_declared.", d)
end
