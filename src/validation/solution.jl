# validation/solution.jl
#
# Post-solve result profiler: given a BMOPF network dict and a result dict
# (from any solver), flag bound violations, near-active bounds, poor
# constraint residuals, and other solution-quality issues.
#
# Entry point: solution_check(net, result, findings) -> Dict{String,Any}
#
# Finding codes (SOL family):
#   E.SOL.INFEASIBLE         — solver did not find a feasible point
#   E.SOL.NAN_IN_RESULT      — non-finite value in a claimed-feasible result
#   E.SOL.VOLT_VIOLATION     — vm / vpn / vpp / vpos / vneg / vzero outside bounds
#   E.SOL.THERMAL_VIOLATION  — line/switch current or |S| exceeds i_max / s_max,
#                              or a transformer winding current exceeds i_max_from/to
#   E.SOL.GEN_VIOLATION      — generator pg/qg outside [p_min, p_max] / [q_min, q_max],
#                              or |S| > s_max, or |I| > i_max
#   I.SOL.VOLT_ACTIVE        — voltage bound within the active threshold
#   I.SOL.THERMAL_ACTIVE     — thermal limit within the active threshold
#   I.SOL.GEN_ACTIVE         — generator bound within the active threshold
#   E.SOL.LOAD_RESIDUAL      — |pd - p_nom| or |qd - q_nom| above tolerance (constant-power only)
#   E.SOL.LOAD_MODEL_RESIDUAL — realized pd/qd inconsistent with load model at solved voltage
#   I.SOL.LOAD_VD_SUMMARY    — aggregate realized vs nominal P/Q for voltage-dependent loads
#   E.SOL.POWER_BALANCE      — network-wide active OR reactive power doesn't balance
#                              (uses exact element losses, result["losses"])
#   I.SOL.BINDING_SUMMARY    — aggregate count of active / violated bounds
#   I.SOL.LOSS_FRACTION      — total losses (lines, transformers, DC branches) as fraction of total load
#   E.SOL.NEG_LOSS           — a line/transformer dissipates negative active power
#                              (non-physical for a passive branch; throughput-scaled)
#   I.SOL.NEUTRAL_SHIFT      — maximum neutral terminal voltage across non-source buses
#   W.SOL.EARTH_VOLTAGE_RISE — voltage across a finite earth tie above a fraction of nominal
#   W.SOL.INIT_LEVEL_MISMATCH — init/solved voltage ratio beyond init_ratio_max (wrong voltage level)
#   W.SOL.INIT_LARGE_ERROR   — init voltage error above init_rel_error_max of the solved value on a phase terminal
#   I.SOL.INIT_NEUTRAL_NONZERO — neutral terminal initialized non-zero
#   W.SOL.VOLTAGE_FLOOR_ACTIVE — a floored magnitude sits on the optional study
#                              voltage floor (result["voltage_floor"])
#   E.SOL.VOLTAGE_FLOOR_VIOLATION — a floored magnitude is materially below it
#   W.SOL.COMPLEMENTARITY_WEAK — exact droop encoding: the solver certified the
#                              point only weakly stationary
#   W.SOL.COMPLEMENTARITY_UNCERTIFIED — exact droop encoding: no certificate,
#                              or one that is not stationary or not decided
#   I.SOL.COMPLEMENTARITY_BIACTIVE — exact droop encoding: a hinge pair sits on
#                              its knot, so duals and prices are refused

# Resolve a per-conductor rating at conductor `k` from a field that may be a
# per-conductor vector OR a scalar (applied to every conductor). Returns nothing
# when the field is absent or the vector is too short.
function _rating_at(v, k::Int)::Union{Float64,Nothing}
    v isa AbstractVector && return k <= length(v) ? Float64(v[k]) : nothing
    v isa Number && return Float64(v)
    nothing
end

# The bus voltage limits a case declares, one entry per limited quantity:
# `flavour` "v" (phase terminal `a` to earth, `v_min`/`v_max`), "vpn" (phase
# `a` to the bus neutral `b`, `vpn_min`/`vpn_max`) or "vpp" (phase pair
# `a`-`b`, `vpp_min`/`vpp_max`). Per-phase arrays follow the phase terminals
# of the bus (`_bus_phase_terminals`); pair arrays follow
# the upper triangle (i < j) of that order, so a pair index never shifts. A
# scalar applies to every entry. `held` marks a voltage that the grounding holds at
# 0 V (`_held_by_grounding`): the OPF build has no row for its limits, so no reader
# judges them. Ordered v, then vpn, then vpp.
function _bus_voltage_limits(net, roles=_roles_or_none(net), grounded=_grounded_terminals(net))
    E = @NamedTuple{bus::String, flavour::String, a::String, b::Union{String,Nothing},
                    label::String, lb::Any, ub::Any, held::Bool}
    out = E[]
    # An entry that means "no limit" reads as an absent one (`io/unlimited_ratings.jl`).
    function at(v, k, field)
        x = v isa AbstractVector ? get(v, k, nothing) : v
        _is_unlimited_entry(field, x) ? nothing : x
    end
    buses = get(_without_return_entries(net), "bus", Dict())
    phases_of(bus, nt) = _bus_phase_terminals(roles, bus, nt)
    for (kmin, kmax, flavour) in (("v_min", "v_max", "v"), ("vpn_min", "vpn_max", "vpn"))
        for (bid, bus) in buses
            bus isa Dict || continue
            lo = get(bus, kmin, nothing); hi = get(bus, kmax, nothing)
            lo === nothing && hi === nothing && continue
            nt = _neutral_terminal(bus)
            flavour == "vpn" && nt === nothing && continue
            for (k, t) in enumerate(phases_of(bus, nt))
                b = flavour == "v" ? nothing : nt
                push!(out, (bus=string(bid), flavour=flavour, a=t, b=b, label=t,
                            lb=at(lo, k, kmin), ub=at(hi, k, kmax),
                            held=_held_by_grounding(grounded, string(bid), t, b)))
            end
        end
    end
    for (bid, bus) in buses
        bus isa Dict || continue
        lo = get(bus, "vpp_min", nothing); hi = get(bus, "vpp_max", nothing)
        lo === nothing && hi === nothing && continue
        ph = phases_of(bus, _neutral_terminal(bus))
        idx = 0
        for i in eachindex(ph), j in (i + 1):length(ph)
            idx += 1
            push!(out, (bus=string(bid), flavour="vpp", a=ph[i], b=ph[j],
                        label="$(ph[i])-$(ph[j])", lb=at(lo, idx, "vpp_min"), ub=at(hi, idx, "vpp_max"),
                        held=_held_by_grounding(grounded, string(bid), ph[i], ph[j])))
        end
    end
    out
end

# The current rating of conductor `k` of a line: the line's `i_max` over its
# linecode's. `nothing` when neither declares one.
function _line_conductor_i_max(line, linecodes, k::Int)
    lcid = get(line, "linecode", nothing)
    lc = lcid isa String ? get(linecodes, lcid, Dict()) : Dict()
    lim = _rating_at(get(line, "i_max", nothing), k)
    lim === nothing ? _rating_at(get(lc, "i_max", nothing), k) : lim
end

# Recursively collect the dotted paths of every non-finite Number anywhere in a
# result tree, regardless of nesting depth (bus/line terminals, transformer
# per-winding dicts, capacitor "terminals" + scalar "q", loss sub-dicts, …).
function _collect_nonfinite!(locs::Vector{String}, node, path::String)
    if node isa Number
        (node isa Bool || isfinite(node)) || push!(locs, path)
    elseif node isa AbstractDict
        for (k, v) in node
            _collect_nonfinite!(locs, v, isempty(path) ? string(k) : "$path.$k")
        end
    elseif node isa AbstractVector
        for (i, v) in enumerate(node)
            _collect_nonfinite!(locs, v, "$path[$i]")
        end
    end
    return locs
end

# Canonical bus phasors for all downstream checks. Never mutate supplied evidence.
# Keep the same 0.2% engineering tolerance as the existing bound checks; this is
# a consistency test, not a demand for bitwise-identical serialization.
function _canonical_solution_voltages(net, result, findings; tol=_solution_tolerances())
    canonical = Dict{String,Any}(result)
    # Callers may construct nested Dict{String,Dict{String,Float64}} containers.
    # Normalize the bus containers before replacing rows: otherwise assignment
    # converts/copies a row back to its old type and later edits miss that copy.
    bus_results = Dict{String,Any}()
    raw_buses = get(canonical, "bus", nothing)
    if raw_buses isa AbstractDict
        for (bid, rows) in raw_buses
            bus_results[string(bid)] = rows isa AbstractDict ?
                Dict{String,Any}(string(t)=>v for (t,v) in rows) : rows
        end
    end
    canonical["bus"] = bus_results
    missing = String[]
    for (bid, bus) in get(net, "bus", Dict())
        bus isa AbstractDict || continue
        for t in string.(get(bus, "terminal_names", String[]))
            vals = get(get(get(canonical, "bus", Dict()), bid, Dict()), t, nothing)
            if vals isa AbstractDict
                vals = Dict{String,Any}(string(k)=>v for (k,v) in vals)
                canonical["bus"][bid][t] = vals
            end
            # The magnitude is derived from the rectangular parts below, so
            # only the rectangular voltage is required evidence.
            for key in ("vr", "vi")
                value = vals isa AbstractDict ? get(vals, key, nothing) : nothing
                (value isa Real && !(value isa Bool)) || push!(missing, "bus.$bid.$t.$key")
            end
            vals isa AbstractDict || continue
            vr = get(vals, "vr", nothing); vi = get(vals, "vi", nothing)
            (vr isa Real && vi isa Real && isfinite(vr) && isfinite(vi)) || continue
            vm = hypot(vr, vi)
            reported = get(vals, "vm", nothing)
            if reported isa Real && isfinite(reported) &&
                    abs(reported - vm) > max(tol["bound_violation_rtol"] * vm, tol["bound_violation_abs"])
                push!(findings, Finding(ERROR, "E.SOL.PHASOR_INCONSISTENT", :solution, :bus, bid,
                    "Bus '$bid' terminal '$t': reported magnitude disagrees with the rectangular voltage.",
                    Dict{String,Any}("terminal"=>t, "reported_vm"=>reported,
                                     "computed_vm"=>vm, "tolerance_V"=>max(tol["bound_violation_rtol"] * vm, tol["bound_violation_abs"]))))
            end
            # An angle error θ displaces the phasor by |V|·|1 − e^{jθ}|, which the
            # magnitude tolerance bounds.
            angle = _evidence(get(vals, "va", nothing))
            if isfinite(angle) && abs(vm * cis(angle) - complex(vr, vi)) >
                    max(tol["bound_violation_rtol"] * vm, tol["bound_violation_abs"])
                push!(findings, Finding(ERROR, "E.SOL.PHASOR_INCONSISTENT", :solution, :bus, bid,
                    "Bus '$bid' terminal '$t': reported angle disagrees with the rectangular voltage.",
                    Dict{String,Any}("terminal"=>t, "reported_va"=>angle, "computed_va"=>atan(vi, vr),
                                     "tolerance_V"=>max(tol["bound_violation_rtol"] * vm, tol["bound_violation_abs"]))))
            end
            vals["vm"] = vm
            vals["va"] = atan(vi, vr)
        end
    end
    _canonical_current_magnitudes!(canonical, findings, tol)
    derived = _derive_device_powers!(net, canonical)
    # Missing components cannot be interpreted as zero injections or losses.
    for family in ("line", "switch", "load", "generator", "ibr", "voltage_source",
                   "dc_bus", "dc_branch")
        block = _record(result, family)        # a null block reads as empty
        for id in keys(get(net, family, Dict()))
            get(block, id, nothing) isa AbstractDict || push!(missing, "$family.$id")
        end
    end
    # Capacitor records and loss totals are derived quantities: a capacitor's
    # current follows from its admittance and the bus voltages, and the nodal
    # balance reads it from the case, not from the result. Without them only
    # the aggregate power balance, which compares them with the flows, is not
    # assessed; their absence is not missing evidence of the operating point.
    not_supplied = String[]
    for id in keys(get(net, "capacitor", Dict()))
        get(_record(result, "capacitor"), id, nothing) isa AbstractDict ||
            push!(not_supplied, "capacitor.$id")
    end
    # The DC limit and loss checks read one voltage per DC terminal and one
    # current per DC branch conductor. A record that is present but lacks those
    # scalars supports no check at all, so it is reported as missing evidence
    # rather than passed over in silence.
    for (b, dcbus) in get(net, "dc_bus", Dict())
        dcbus isa AbstractDict || continue
        for t in string.(get(dcbus, "terminal_names", String[]))
            value = get(_record(_record(_record(result, "dc_bus"), b), t), "v_dc", nothing)
            isnan(_evidence(value)) && push!(missing, "dc_bus.$b.$t.v_dc")
        end
    end
    for (id, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        n = min(length(get(br, "terminal_map_from", String[])),
                length(get(br, "terminal_map_to", String[])))
        for k in 1:n
            value = get(_record(_record(_record(result, "dc_branch"), id), string(k)),
                        "i_dc", nothing)
            isnan(_evidence(value)) && push!(missing, "dc_branch.$id.$k.i_dc")
        end
    end
    coil_labels = _neutral_labels(net)
    for (family, fields) in (("load", ("pd", "qd")), ("generator", ("pg", "qg")),
                             ("ibr", ("pg", "qg")), ("voltage_source", ("ps", "qs")))
        for (id, device) in get(net, family, Dict())
            # One power record per COIL, keyed as the engine keys it — not one
            # per non-neutral terminal: a line-to-line unit spans two phase
            # terminals and has a single record.
            for t in _result_coil_terminals(family, device, coil_labels)
                vals = get(get(get(canonical, family, Dict()), id, Dict()), t, Dict())
                for field in fields
                    get(vals, field, nothing) isa Real || push!(missing, "$family.$id.$t.$field")
                end
            end
        end
    end
    for family in ("line", "switch")
        for (id, device) in get(net, family, Dict())
            lc = get(get(net, "linecode", Dict()), get(device, "linecode", ""), Dict())
            any(key -> haskey(device, key) || haskey(lc, key), ("i_max", "s_max")) || continue
            for t in string.(get(device, "terminal_map_from", String[]))
                # Read after canonicalization: a magnitude derived from the
                # rectangular current counts as present.
                vals = get(get(get(canonical, family, Dict()), id, Dict()), t, Dict())
                for field in (family == "line" ? ("cm_fr", "cm_to") : ("cm",))
                    get(vals, field, nothing) isa Real || push!(missing, "$family.$id.$t.$field")
                end
            end
        end
    end
    for (_, devices) in get(net, "transformer", Dict()), id in keys(devices)
        get(get(result, "transformer", Dict()), id, nothing) isa AbstractDict ||
            push!(missing, "transformer.$id")
    end
    if !isempty(get(net, "line", Dict())) || !isempty(get(net, "transformer", Dict()))
        for field in ("p_loss", "q_loss")
            get(get(result, "losses", Dict()), field, nothing) isa Real ||
                push!(not_supplied, "losses.$field")
        end
    end
    canonical["_derived_from_primal"] = derived
    canonical["_derived_not_supplied"] = sort!(not_supplied)
    if !isempty(missing)
        sort!(unique!(missing))
        push!(findings, Finding(WARNING, "W.SOL.INCOMPLETE_RESULT", :solution, :network, nothing,
            "Required result data are missing; skipped checks are not evidence of feasibility.",
            Dict{String,Any}("missing_fields"=>missing)))
    end
    canonical, missing
end

# Device coil powers are derived quantities: P + jQ = ΔV · conj(I) of the
# coil's reported voltage and current, with the sign convention of each
# family (`_RESID_DEVICE_FIELDS`). A result that supplies the current but not
# the power, such as an exchange file with only its primal block
# (`read_solution`), gets the power computed here, so the setpoint, limit and
# objective checks read a function of the primal point. The paths derived are
# returned; the device-power check counts those rows as not assessed, since
# comparing a derived power with V·conj(I) would check nothing.
function _derive_device_powers!(net, canonical)
    derived = String[]
    bus_res = _record(canonical, "bus")
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    for (family, key, rkey, ikey, _) in _RESID_DEVICE_FIELDS
        pkey, qkey = _RESID_POWER_FIELDS[key]
        block = get(canonical, key, nothing)
        block isa AbstractDict || continue
        block = Dict{String,Any}(string(k) => v for (k, v) in block)
        canonical[key] = block
        for (id, dev) in get(net, key, Dict())
            dev isa AbstractDict || continue
            rec = get(block, string(id), nothing)
            rec isa AbstractDict || continue
            coils = _resid_coils(family, dev, net, labels, roles)
            coils === nothing && continue
            rec = Dict{String,Any}(string(k) => v for (k, v) in rec)
            block[string(id)] = rec
            bus = string(get(dev, "bus", ""))
            for (coil_key, t_pos, t_neg) in coils
                coil = get(rec, coil_key, nothing)
                coil isa AbstractDict || continue
                (get(coil, pkey, nothing) === nothing && get(coil, qkey, nothing) === nothing) || continue
                current = _resid_complex(coil, rkey, ikey)
                dv = _resid_voltage(bus_res, (bus, t_pos)) -
                     (t_neg === nothing ? 0.0 : _resid_voltage(bus_res, (bus, t_neg)))
                (isfinite(current) && isfinite(dv)) || continue
                s = dv * conj(current)
                coil = Dict{String,Any}(string(k) => v for (k, v) in coil)
                coil[pkey] = real(s); coil[qkey] = imag(s)
                rec[coil_key] = coil
                push!(derived, "$key.$id.$coil_key.$pkey", "$key.$id.$coil_key.$qkey")
            end
        end
    end
    return sort!(derived)
end

# Current magnitudes are redundant with the rectangular currents beside them.
# The limit checks read the magnitude and the equation checks read the
# rectangular parts, so the two must describe one current: wherever both
# parts are supplied, the magnitude is derived from them, and a supplied
# magnitude that disagrees is an error (as for bus voltages). A magnitude
# supplied without its rectangular parts is kept as it is.
const _CURRENT_MAGNITUDE_TRIPLES = (("cr_fr", "ci_fr", "cm_fr"), ("cr_to", "ci_to", "cm_to"),
    ("cr", "ci", "cm"), ("cg_r", "cg_i", "cgm"), ("cs_r", "cs_i", "cs_mag"))
const _CURRENT_MAGNITUDE_FAMILIES = ("line", "switch", "transformer", "voltage_source", "ground",
    "capacitor", "slack_injections")

function _canonical_current_magnitudes!(canonical, findings, tol)
    for family in _CURRENT_MAGNITUDE_FAMILIES
        block = get(canonical, family, nothing)
        block isa AbstractDict || continue
        block = Dict{String,Any}(string(k) => v for (k, v) in block)
        canonical[family] = block
        for id in collect(keys(block))
            mismatches = Dict{String,Any}[]
            block[id] = _canonical_magnitudes_in(block[id], "$family.$id", mismatches, tol, 0)
            isempty(mismatches) && continue
            push!(findings, Finding(ERROR, "E.SOL.CURRENT_MAGNITUDE_INCONSISTENT", :solution,
                Symbol(family), id,
                "$(length(mismatches)) reported current magnitude(s) of $family '$id' disagree " *
                "with the rectangular current beside them; the limit checks use the " *
                "magnitude of the rectangular current. First: $(mismatches[1]["path"]) " *
                "reported $(_fmt_a(mismatches[1]["reported_A"])), computed " *
                "$(_fmt_a(mismatches[1]["computed_A"])).",
                Dict{String,Any}("mismatches" => mismatches)))
        end
    end
    return canonical
end

function _canonical_magnitudes_in(node, path, mismatches, tol, depth)
    (node isa AbstractDict && depth <= 3) || return node
    out = Dict{String,Any}(string(k) => v for (k, v) in node)
    for (rkey, ikey, mkey) in _CURRENT_MAGNITUDE_TRIPLES
        re = get(out, rkey, nothing); im = get(out, ikey, nothing)
        (re isa Real && im isa Real && !(re isa Bool) && !(im isa Bool) &&
         isfinite(re) && isfinite(im)) || continue
        magnitude = hypot(re, im)
        reported = get(out, mkey, nothing)
        limit = max(tol["bound_violation_rtol"] * magnitude, tol["bound_violation_abs"])
        if reported isa Real && !(reported isa Bool) && isfinite(reported) &&
                abs(reported - magnitude) > limit
            push!(mismatches, Dict{String,Any}("path" => "$path.$mkey",
                "reported_A" => Float64(reported), "computed_A" => magnitude,
                "tolerance_A" => limit))
        end
        out[mkey] = magnitude
    end
    for (k, v) in out
        v isa AbstractDict && (out[k] = _canonical_magnitudes_in(v, "$path.$k", mismatches, tol, depth + 1))
    end
    return out
end

# Native ideal-source references and explicit perfect grounds, in SI volts.
# This deliberately does not stand in for branch/device equation or KCL checks.
"""
    _result_coil_terminals(family, device, neutral_labels) -> Vector{String}

The terminals under which the engine reports one power record per coil of a
device, following its connection and the case's terminal roles:

- a two-terminal `SINGLE_PHASE`, `DELTA` or `THREE_LEG` unit is one coil keyed
  by the first terminal, even when both terminals are phases;
- a three-terminal `DELTA` / `THREE_LEG` unit has one coil per terminal;
- a `WYE` / `FOUR_LEG` unit (and a voltage source) has one coil per **phase**
  terminal, the neutral being identified by the case's declared labels rather
  than by a naming guess.
"""
function _result_coil_terminals(family, device, neutral_labels)
    tm = string.(get(device, "terminal_map", String[]))
    isempty(tm) && return String[]
    kind = uppercase(string(get(device, family == "ibr" ? "topology" : "configuration",
                                family == "ibr" ? "FOUR_LEG" : "WYE")))
    phases() = [tm[p] for p in _phase_positions(tm, neutral_labels)]
    family == "voltage_source" && return phases()
    kind == "SINGLE_PHASE" && (family == "ibr" || length(tm) == 2) && return [tm[1]]
    kind in ("DELTA", "THREE_LEG") && return length(tm) == 2 ? [tm[1]] : tm
    return phases()
end

# Optional study voltage floor (issue #562), recorded by solve_pf or
# solve_feasibility_opf in result["voltage_floor"] when the caller passed
# v_floor_pu. A floored magnitude is ACTIVE (on the floor) within
# floor·(1 − _V_FLOOR_VIOLATION_RTOL) ≤ vm ≤ floor·(1 + _V_FLOOR_ACTIVE_RTOL).
# Interior-point solutions at an active bound land within the solver tolerance
# (≈1e-8 relative) of it; 1e-3 is far above that and far below the 2 % between
# the two-bus case's least-residual voltage and a 0.5 pu floor. The solver uses
# the same constant for its own at-floor list.
const _V_FLOOR_ACTIVE_RTOL = 1e-3
# Below floor·(1 − this) the result VIOLATES the floor it claims to satisfy.
# The same relative acceptance as for declared bounds in solution_check
# (`viol_frac`), so a floor and a declared v_min are judged alike.
const _V_FLOOR_VIOLATION_RTOL = 2e-3

# Solved magnitude of one floored quantity of the floor record: |v_t| for
# "phase_to_earth", |v_t1 − v_t2| otherwise. `nothing` if data are missing.
function _voltage_floor_magnitude(result, entry)
    bus = get(get(result, "bus", Dict()), get(entry, "bus", ""), Dict())
    z = ComplexF64[]
    for t in get(entry, "terminals", String[])
        vals = get(bus, t, Dict())
        vr = get(vals, "vr", NaN); vi = get(vals, "vi", NaN)
        (vr isa Real && vi isa Real && isfinite(vr) && isfinite(vi)) || return nothing
        push!(z, complex(vr, vi))
    end
    length(z) == 1 && return abs(z[1])
    length(z) == 2 && return abs(z[1] - z[2])
    return nothing
end

# Check every floored magnitude of a recorded study floor against the result's
# rectangular voltages (recomputed here, not read from the solver's own list):
#   E.SOL.VOLTAGE_FLOOR_VIOLATION — materially below the floor (fails the check);
#   W.SOL.VOLTAGE_FLOOR_ACTIVE    — on the floor (the floor shapes the answer).
# One Finding per bus and code. Returns (n_active_buses, n_violation_buses).
function _check_voltage_floor(result, findings; skip=Returns(nothing))
    record = get(result, "voltage_floor", nothing)
    record isa AbstractDict || return (0, 0)
    floor_pu = get(record, "v_floor_pu", nothing)
    feasibility = get(result, "is_feasibility_opf", false) === true
    active = Dict{String,Vector{Dict{String,Any}}}()
    violated = Dict{String,Vector{Dict{String,Any}}}()
    for (k, entry) in enumerate(_case_list(record, "floors"))
        fl = entry isa AbstractDict ? _evidence(get(entry, "floor_V", nothing)) : NaN
        vm = isnan(fl) ? nothing : _voltage_floor_magnitude(result, entry)
        if vm === nothing
            skip("declared_bounds_and_ratings", "voltage_floor_unreadable", "voltage_floor entry $k"); continue
        end
        hit = Dict{String,Any}("kind" => get(entry, "kind", ""),
            "terminals" => get(entry, "terminals", String[]),
            "vm_V" => vm, "floor_V" => fl, "shortfall_V" => max(fl - vm, 0.0))
        if vm < fl * (1 - _V_FLOOR_VIOLATION_RTOL)
            push!(get!(violated, String(entry["bus"]), Dict{String,Any}[]), hit)
        elseif vm <= fl * (1 + _V_FLOOR_ACTIVE_RTOL)
            push!(get!(active, String(entry["bus"]), Dict{String,Any}[]), hit)
        end
    end
    problem = feasibility ? "feasibility_opf" :
        (get(result, "is_power_flow", false) === true ? "power_flow" : "unknown")
    common = Dict{String,Any}(
        "v_floor_pu" => floor_pu,
        "definition" => get(record, "definition", nothing),
        # Phase-to-phase floors on a three-phase wye bus are weaker than the
        # per-unit value suggests: v_floor_pu / √3 of the line-to-line nominal.
        "three_phase_wye_effective_floor_pu_of_line_to_line" =>
            floor_pu isa Real ? floor_pu / sqrt(3) : nothing,
        "active_rtol" => _V_FLOOR_ACTIVE_RTOL,
        "violation_rtol" => _V_FLOOR_VIOLATION_RTOL,
        "problem" => problem)
    for (bid, hits) in sort!(collect(violated); by=first)
        push!(findings, Finding(ERROR, "E.SOL.VOLTAGE_FLOOR_VIOLATION",
            :solution, :bus, bid,
            "Bus '$bid' is below the study voltage floor ($(floor_pu) pu) recorded " *
            "with the result in $(length(hits)) floored magnitude(s); the result " *
            "does not satisfy the problem it claims to solve.",
            merge(common, Dict{String,Any}("violations" => hits))))
    end
    meaning = feasibility ?
        "The reported residual current measures infeasibility within the " *
        "window the study floor imposes, not the distance to the nearest " *
        "power flow." :
        "The reported state is a power flow only within the window the " *
        "study floor imposes."
    for (bid, hits) in sort!(collect(active); by=first)
        push!(findings, Finding(WARNING, "W.SOL.VOLTAGE_FLOOR_ACTIVE",
            :solution, :bus, bid,
            "Bus '$bid' sits on the study voltage floor ($(floor_pu) pu) in " *
            "$(length(hits)) floored magnitude(s). " * meaning,
            merge(common, Dict{String,Any}(
                "at_floor" => hits,
                "measures" => feasibility ?
                    "infeasibility_within_floored_window" : "power_flow_within_floored_window",
                "not_measured" => "distance_to_nearest_power_flow",
                "remedy" => "the floor is a study assumption: solve without " *
                    "v_floor_pu, or with a lower value, or declare the intended " *
                    "lower voltage bound (v_min) on the bus"))))
    end
    return (length(active), length(violated))
end

function _check_solution_references(net, result, findings; cfg=_solution_tolerances(),
                                    skip=Returns(nothing))
    buses = get(net, "bus", Dict())
    function check_reference(bid, t, target, owner)
        vals = get(get(get(result, "bus", Dict()), bid, Dict()), t, Dict())
        vr = get(vals, "vr", NaN); vi = get(vals, "vi", NaN)
        (vr isa Real && vi isa Real && isfinite(vr) && isfinite(vi)) || return skip(
            "source_and_ground_references", "missing_voltage", "bus '$bid' terminal '$t'")
        residual = abs(complex(vr, vi) - target)
        tol = max(cfg["bound_violation_rtol"] * abs(target), cfg["bound_violation_abs"])
        residual <= tol && return
        push!(findings, Finding(ERROR, "E.SOL.REFERENCE_VIOLATION", :solution, :bus, bid,
            "Bus '$bid' terminal '$t' violates its $owner voltage reference.",
            Dict{String,Any}("terminal"=>t, "reference"=>owner,
                             "residual_V"=>residual, "tolerance_V"=>tol)))
    end
    for (bid, bus) in buses
        for t in string.(get(bus, "perfectly_grounded_terminals", String[]))
            check_reference(bid, t, 0.0 + 0im, "perfect_ground")
        end
    end
    for (sid, source) in get(net, "voltage_source", Dict())
        magnitudes = _case_numbers(source, "v_magnitude")
        angles = _case_numbers(source, "v_angle")
        # A source that declares no magnitude states no setpoint.
        isempty(magnitudes) && continue
        if !(get(source, "configuration", "WYE") in ("WYE", "SINGLE_PHASE"))
            skip("source_and_ground_references", "unsupported_source_configuration", "voltage_source '$sid'")
            continue
        end
        bid = get(source, "bus", "")
        tm = string.(get(source, "terminal_map", String[]))
        for p in _phase_positions(tm, _neutral_labels(net))
            isfinite(get(magnitudes, p, NaN) * cis(get(angles, p, NaN))) || skip("source_and_ground_references",
                "incomplete_source_setpoint", "voltage_source '$sid' terminal '$(tm[p])'")
        end
        for k in 1:min(length(tm), length(magnitudes), length(angles))
            isfinite(magnitudes[k] * cis(angles[k])) || continue
            check_reference(bid, tm[k], magnitudes[k] * cis(angles[k]), "voltage_source.$sid")
        end
    end
end

# Complex power (P [W], Q [var]) flowing FROM the network INTO a shunt-admittance
# element, evaluated at the solved SI bus voltages. Used to account standalone
# shunts in the network power balance (the branch-loss ledger covers only lines
# and transformers). S = Σ_i V_i · conj(I_i), I = Y·V, Y = G + jB.
#
# Returns (P, Q, terminals without a voltage). The power is NaN when that list is
# not empty: an unknown voltage is not zero. A terminal that the admittance does
# not reach needs no voltage, and a terminal in `grounded` is at earth potential
# when the result does not say otherwise.
function _shunt_power_into(shunt, bus_res, grounded=String[])::Tuple{Float64,Float64,Vector{String}}
    unknown = String[]
    tm = string.(get(shunt, "terminal_map", String[]))
    isempty(tm) && return (0.0, 0.0, unknown)
    G = _pattern_keys_to_matrix(shunt, "G_")
    B = _pattern_keys_to_matrix(shunt, "B_")
    (G isa AbstractMatrix || B isa AbstractMatrix) || return (0.0, 0.0, unknown)
    n = length(tm)
    _at(M, i, j) = (M isa AbstractMatrix && i <= size(M,1) && j <= size(M,2)) ? M[i,j] : 0.0
    reached(k) = any(j -> any(!iszero, (_at(G,k,j), _at(G,j,k), _at(B,k,j), _at(B,j,k))), 1:n)
    vr = zeros(n); vi = zeros(n)
    for (k, t) in enumerate(tm)
        reached(k) || continue
        v = _resid_complex(_record(bus_res, t), "vr", "vi")
        if isfinite(v)
            vr[k], vi[k] = real(v), imag(v)
        elseif !(t in grounded)
            push!(unknown, t)
        end
    end
    isempty(unknown) || return (NaN, NaN, unknown)
    P = 0.0; Q = 0.0
    for i in 1:n
        ir = 0.0; ii = 0.0
        for j in 1:n
            g = _at(G,i,j); b = _at(B,i,j)
            ir += g*vr[j] - b*vi[j]
            ii += g*vi[j] + b*vr[j]
        end
        P += vr[i]*ir + vi[i]*ii            # Re(V_i · conj(I_i))
        Q += vi[i]*ir - vr[i]*ii            # Im(V_i · conj(I_i))
    end
    (P, Q, unknown)
end

# Predict model power for sub-load `idx` given solved squared-voltage W and Vnom.
# component is "p" (active) or "q" (reactive). Returns nothing if model unknown.
function _load_model_power(load, component::String, idx::Int,
                           p0::Float64, W::Float64, Vnom::Float64)
    model = get(load, "model", "constant_power")
    if model == "constant_impedance"
        return p0 * W / Vnom^2
    elseif model == "constant_current"
        return p0 * sqrt(W) / Vnom
    elseif model == "zip"
        zkey = component == "p" ? "alpha_z" : "beta_z"
        ikey = component == "p" ? "alpha_i" : "beta_i"
        pkey = component == "p" ? "alpha_p" : "beta_p"
        function coeff(key)
            c = get(load, key, nothing)
            c === nothing && return 0.0
            c isa AbstractVector ? _evidence(length(c) == 1 ? c[1] : get(c, idx, nothing)) : _evidence(c)
        end
        cz = coeff(zkey); ci = coeff(ikey); cp = coeff(pkey)
        # If all three absent, default to constant-power (sum = 1 via cp=1)
        if get(load, zkey, nothing) === nothing &&
           get(load, ikey, nothing) === nothing &&
           get(load, pkey, nothing) === nothing
            cp = 1.0
        end
        return p0 * (cz * W / Vnom^2 + ci * sqrt(W) / Vnom + cp)
    elseif model == "exponential"
        gkey = component == "p" ? "gamma_p" : "gamma_q"
        g = get(load, gkey, nothing)
        γ = if g === nothing
            0.0
        elseif g isa AbstractVector
            _evidence(length(g) == 1 ? g[1] : get(g, idx, nothing))
        else
            _evidence(g)
        end
        return p0 * (W / Vnom^2)^(γ / 2)
    end
    nothing
end

# Magnitude of the neutral return current of a star-connected device, −Σ of its
# phase-coil currents, from the per-terminal result entries. `nothing` when any
# phase current is missing or non-finite (the check is then indeterminate).
function _neutral_return_current(ph_res, phase_terms, cr_key::String, ci_key::String)
    cr = 0.0; ci = 0.0
    for t in phase_terms
        vals = get(ph_res, t, nothing)
        vals isa AbstractDict || return nothing
        a = get(vals, cr_key, NaN); b = get(vals, ci_key, NaN)
        (a isa Real && b isa Real && isfinite(a) && isfinite(b)) || return nothing
        cr += a; ci += b
    end
    hypot(cr, ci)
end

# ── Volt-watt active-power cap (validator mirror of the OPF) ──────────────────
#
# When an IBR references a control_profile with a `volt_watt` sub-object, the OPF
# replaces the static P upper bound with the voltage-dependent curtailment cap
# P ≤ p_base · f^VW(|U|)  (see ext/BMOPFOpfExt/ibr.jl). The validator must apply
# the *same* upper bound, otherwise it falsely flags the (often placeholder)
# p_max box bound. These helpers re-derive that cap at the solved voltage in SI
# (result voltages are always SI), matching the OPF gating exactly:
#   - skipped for THREE_LEG (droop not applied there),
#   - skipped for unsupported units/arity (OPF falls back to the p_max box).

# Solved monitored-voltage magnitude (SI volts) for IBR phase terminal `t_ph`,
# per the volt_watt `voltage_reference` quantity. `t_res` is result["bus"][bus].
function _ibr_monitor_vmag(t_res, t_ph, t_n, t_pp, quantity::Symbol)
    _vm(t)  = get(get(t_res, t, Dict()), "vm", NaN)
    _vr(t)  = get(get(t_res, t, Dict()), "vr", NaN)
    _vi(t)  = get(get(t_res, t, Dict()), "vi", NaN)
    if quantity == :PG || (quantity == :PN && t_n === nothing) ||
       (quantity == :PP && t_pp === nothing)
        return _vm(t_ph)
    elseif quantity == :PN
        return sqrt((_vr(t_ph) - _vr(t_n))^2 + (_vi(t_ph) - _vi(t_n))^2)
    else # :PP
        return sqrt((_vr(t_ph) - _vr(t_pp))^2 + (_vi(t_ph) - _vi(t_pp))^2)
    end
end

# Evaluate the ideal piecewise-linear volt-watt fraction f^VW(U) from two
# breakpoints [V5, V6] (ascending) with p_limits [p_low, p_high]: f = p_high at
# V5, p_low at V6, clamped flat outside, linear between.
function _volt_watt_fraction(U::Float64, bps::Vector{Float64}, p_low::Float64, p_high::Float64)
    v5, v6 = bps[1], bps[2]
    U <= v5 && return p_high
    U >= v6 && return p_low
    v6 == v5 && return p_high
    p_high + (p_low - p_high) * (U - v5) / (v6 - v5)
end

# Solved magnitude (SI volts) that a droop law with `voltage_reference` `vref`
# monitors for coil `idx` (phase terminal `t_ph`), mirroring the engine's
# `_monitor_U`: the quantity (PG/PN/PP) and the per-phase or averaged
# aggregation come from `vref`, the IBR-level `voltage_aggregation` overrides
# the aggregation, and a SINGLE_PHASE unit reads its coil voltage (or the first
# terminal to earth for PG). `nothing` when a needed voltage is missing.
# The coils of an IBR as (coil index, terminal its result is keyed by): one
# coil for SINGLE_PHASE, one per phase terminal for FOUR_LEG, one per cyclic
# terminal pair for THREE_LEG (keyed by its first terminal).
function _ibr_coil_keys(inv, labels)
    tm = Vector{String}(get(inv, "terminal_map", String[]))
    topo = get(inv, "topology", "FOUR_LEG")
    if topo == "SINGLE_PHASE"
        length(tm) >= 1 ? [(1, tm[1])] : Tuple{Int,String}[]
    elseif topo == "FOUR_LEG"
        [(idx, tm[ph]) for (idx, ph) in enumerate(_phase_positions(tm, labels))]
    else
        [(k, tm[a]) for (k, (a, _)) in enumerate(_three_leg_coil_pairs(length(tm)))]
    end
end

function _ibr_droop_monitor_voltage(inv, vref, topo::String, idx::Int, t_ph, t_res,
                                    neutral_labels)
    spec = _ibr_droop_monitor_terminals(inv, vref, topo, idx, t_ph, neutral_labels)
    spec === nothing && return nothing
    mags = [_ibr_monitor_vmag(t_res, a, b, nothing, b === nothing ? :PG : :PN)
            for (a, b) in spec.pairs]
    all(isfinite, mags) || return nothing
    return sum(mags) / length(mags)
end

# The terminal pairs whose voltage magnitudes a droop law monitors for coil
# `idx` (phase terminal `t_ph`), mirroring the engine's `_monitor_U`: one pair
# per phase, averaged, under an averaged reference; one pair otherwise. The
# second terminal is `nothing` for a magnitude to earth. A missing neutral
# (PN) or partner phase (PP) falls back to the magnitude to earth, as the
# engine does. `nothing` for an empty terminal map.
function _ibr_droop_monitor_terminals(inv, vref, topo::String, idx::Int, t_ph,
                                      neutral_labels)
    ref = uppercase(String(vref))
    quantity = startswith(ref, "PG") ? :PG : startswith(ref, "PP") ? :PP : :PN
    averaged = endswith(ref, "AVERAGED")
    agg = get(inv, "voltage_aggregation", nothing)
    agg isa AbstractString && (averaged = uppercase(String(agg)) == "AVERAGE")
    tm   = Vector{String}(get(inv, "terminal_map", String[]))
    isempty(tm) && return nothing
    np   = neutral_labels === nothing ? _neutral_pos(tm) : _neutral_pos(tm, neutral_labels)
    t_n  = np !== nothing ? tm[np] : nothing
    phase_terms = [tm[p] for p in (neutral_labels === nothing ? _phase_positions(tm) :
                                   _phase_positions(tm, neutral_labels))]
    partner(k) = length(phase_terms) >= 2 ? phase_terms[mod1(k + 1, length(phase_terms))] : nothing
    function pair(tp, tpp)
        (quantity == :PG || (quantity == :PN && t_n === nothing) ||
         (quantity == :PP && tpp === nothing)) && return (tp, nothing)
        return quantity == :PN ? (tp, t_n) : (tp, tpp)
    end
    P = Tuple{String,Union{String,Nothing}}
    if topo == "SINGLE_PHASE"
        # One coil across tm[1] → tm[2] (mirrors the engine): PG reads the first
        # terminal to earth; PN and PP both read the coil voltage, whether the
        # second terminal is a neutral or another phase. Aggregation is moot.
        # This must precede the generic missing-neutral fallback below, which
        # would read a phase-to-phase unit at its phase-to-earth magnitude.
        p = quantity == :PG || length(tm) < 2 ? (tm[1], nothing) : (tm[1], tm[2])
        return (pairs=P[p], averaged=false)
    elseif averaged && !isempty(phase_terms)
        return (pairs=P[pair(tp, partner(k)) for (k, tp) in enumerate(phase_terms)], averaged=true)
    else
        return (pairs=P[pair(String(t_ph), partner(idx))], averaged=false)
    end
end

# Reactive power priority at a solution (`out["reactive_priority"]`). At the
# solved monitored voltage U and reactive power Q, the active power a device
# under reactive priority can deliver is the top of the interval its rows
# allow (`_volt_var_active_interval`): min(p_max, Volt-watt cap, the room the
# apparent-power and current circles leave beside Q). The record compares it
# with the solved P:
#   p_autonomous_W   with the exact Volt-watt cap (the declared law);
#   p_autonomous_modeled_W with the cap the model was given (the
#                      `modeled_volt_watt` record, smoothed or exact);
#   p_given_up_W     = min(p_max, cap) - p_autonomous: active power the
#                      circles took to make room for Q (reactive priority);
#   dispatch_gap_W   = p_autonomous_modeled - P: positive when the solution
#                      produces less than its own model allowed (the OPF writes
#                      P ≤ min(...), a dispatch relaxation of the autonomous
#                      P = min(...)); negative when it produces more, as a
#                      power flow can, since it omits the rating;
#   smoothing_gap_W  = p_autonomous - p_autonomous_modeled: what the
#                      encoding of the Volt-watt corner moved.
# Under the convex-hull encoding (`relaxed`) the record's status is
# "relaxation" and no dispatch Finding is raised.
# The current circle uses the solved coil voltage, whatever the law monitors.
function _reactive_priority_evidence!(out, findings, inv, inv_id, idx, t_ph, topo,
                                      t_res, pg, qg, vv_rules, vw, modeled_cap, labels, floor;
                                      relaxed::Bool=false)
    rules = vv_rules.rules
    k = idx
    k <= rules.n_coils || return nothing
    U = _ibr_droop_monitor_voltage(inv, rules.volt_var.voltage_reference, topo, k, t_ph,
                                   t_res, labels)
    U === nothing && return nothing
    tm = Vector{String}(get(inv, "terminal_map", String[]))
    np = _neutral_pos(tm, labels)
    U_coil = topo == "SINGLE_PHASE" && length(tm) >= 2 ?
        _ibr_monitor_vmag(t_res, tm[1], tm[2], nothing, :PN) :
        _ibr_monitor_vmag(t_res, t_ph, np === nothing ? nothing : tm[np], nothing, :PN)
    at(v, default) = k <= length(v) ? v[k] : default
    imax = isempty(rules.i_max) ? Inf :
           topo == "SINGLE_PHASE" ? minimum(rules.i_max) : at(rules.i_max, Inf)
    # The interval function applies the current circle at its voltage
    # argument; scale the limit so that it reads U_coil·i_max.
    i_eff = isfinite(imax) && isfinite(U_coil) && U > 0 ? imax * U_coil / U : Inf
    t = rules.min_pf === nothing ? Inf :
        sqrt((1 - rules.min_pf) * (1 + rules.min_pf)) / rules.min_pf
    # The autonomous value is the top of the interval; a device under reactive
    # priority lowers P whatever the dispatch floor, so p_min does not bound
    # it from below (a power flow pins p_min = p_max at the setpoint).
    p_hi = last(vv_rules.ranges[k].p)
    cap = vw === nothing ? Inf : vw.cap
    interval(c) = _volt_var_active_interval(qg, U, (-Inf, p_hi), (-Inf, Inf),
                                            at(rules.s_max, Inf), i_eff, t, c)
    F = interval(cap)
    Fm = modeled_cap isa Real ? interval(modeled_cap) : F
    detail = Dict{String,Any}("ibr" => String(inv_id), "coil" => k, "terminal" => t_ph,
        "monitored_voltage_V" => U, "q_var" => qg, "p_W" => pg)
    if F.excess !== nothing
        merge!(detail, Dict{String,Any}("p_autonomous_W" => nothing, "binding" => String(F.limit),
            "status" => "no_feasible_active_power", "shortfall" => F.excess,
            "shortfall_unit" => F.unit))
    else
        dispatch_cap = min(p_hi, cap)
        pm = Fm.excess === nothing ? Fm.hi : nothing
        merge!(detail, Dict{String,Any}("p_autonomous_W" => F.hi, "binding" => String(F.hi_kind),
            "status" => relaxed ? "relaxation" : "assessed", "p_autonomous_modeled_W" => pm,
            "p_given_up_W" => isfinite(dispatch_cap) ? max(0.0, dispatch_cap - F.hi) : nothing,
            "dispatch_gap_W" => pm === nothing ? nothing : pm - pg,
            "smoothing_gap_W" => pm === nothing ? nothing : F.hi - pm))
    end
    push!(out["reactive_priority"], detail)
    given = get(detail, "p_given_up_W", nothing)
    # A relaxed law (convex hull) does not hold P to the curve: the gap is the
    # relaxation's, reported in `droop_relaxation`, so no dispatch Finding.
    gap = relaxed ? nothing : get(detail, "dispatch_gap_W", nothing)
    if given isa Real && given > floor
        push!(findings, Finding(INFO, "I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT", :solution, :ibr, inv_id,
            "IBR '$inv_id' coil $k gives up $(round(given; sigdigits=4)) W of active power " *
            "to deliver its Volt-var reactive power ($(detail["binding"]) binds; " *
            "reactive power priority).", detail))
    end
    if gap isa Real && gap > floor
        push!(findings, Finding(INFO, "I.SOL.IBR_BELOW_AUTONOMOUS", :solution, :ibr, inv_id,
            "IBR '$inv_id' coil $k produces $(round(gap; sigdigits=4)) W less than its " *
            "modeled law allows at this voltage: the dispatch curtails it further. The OPF " *
            "writes P ≤ min(available, Volt-watt cap, rating room), so this is a dispatch " *
            "decision, not the autonomous law.", detail))
    elseif gap isa Real && gap < -floor
        push!(findings, Finding(WARNING, "W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED", :solution, :ibr,
            inv_id,
            "IBR '$inv_id' coil $k produces $(round(-gap; sigdigits=4)) W more than a device " *
            "under reactive power priority could at this voltage and reactive power; it would " *
            "reduce active power to $(round(detail["p_autonomous_modeled_W"]; sigdigits=6)) W. A power " *
            "flow omits the rating, so its result can show this.", detail))
    end
    return nothing
end

# Effective volt-watt P upper bound (SI W) for IBR phase `idx`/terminal `t_ph` at
# the solution, or `nothing` when no volt_watt curve governs this IBR (in which
# case the caller keeps the static p_max box bound). `cp` is the resolved
# control_profile dict. The cap holds beside a constant power factor too.
function _volt_watt_cap(inv, cp, topo::String,
                        idx::Int, t_ph, t_res, smax_arr, p_max_arr, n_phase::Int;
                        evidence::Bool=false, neutral_labels=nothing)
    (cp isa Dict && topo != "THREE_LEG") || return nothing
    vw = get(cp, "volt_watt", nothing)
    vw isa Dict || return nothing
    bps = _case_numbers(vw, "breakpoints")
    pl  = _case_numbers(vw, "p_limits")
    (length(bps) == 2 && length(pl) == 2) || return nothing
    get(vw, "p_unit", "VA_FRACTION") == "VA_FRACTION" || return nothing
    ref = get(vw, "p_ref", "S_MAX")
    ref in ("S_MAX", "P_MAX", "P_AVAILABLE") || return nothing

    # Same base rule as the engine, including its split of p_avail over the
    # coils and its zero base for a selected input the device does not declare
    # (the cap is then P ≤ 0; integrity reports E.INT.VOLT_WATT_BASE_MISSING).
    base = _ibr_droop_base(Symbol(ref), idx, smax_arr, p_max_arr,
                           _ibr_p_avail_per_coil(inv, n_phase))

    U = _ibr_droop_monitor_voltage(inv, get(vw, "voltage_reference", "PN_PER_PHASE"),
                                   topo, idx, t_ph, t_res, neutral_labels)
    U === nothing && return nothing
    isfinite(U) || return nothing
    any(isnan, bps) && return nothing
    cap = base * _volt_watt_fraction(U, bps, pl[1], pl[2])
    isnan(cap) && return nothing
    evidence ? (cap=cap, voltage=U) : cap
end

# Reconstruct a supplied modeled curve independently in SI. This is declared
# model evidence, not authentication of a solver's constraint stamping.
function _modeled_volt_watt_cap(row, voltage)
    law = _modeled_law(row, "baseline_W", "slope_W_per_V")
    law === nothing && return nothing
    cap = first(_law_value(law, voltage))
    isfinite(cap) ? cap : nothing
end

# How far the reactive power `qg` of coil `idx` is from its declared Volt-var
# law at the solved monitored voltage, as a row of `out["volt_var_compliance"]`,
# or `nothing` when the voltage or the law cannot be read. The result is held to the curve its
# `modeled_volt_var` record describes, smoothing included, because the smoothing
# is a stated approximation of the law. Without a readable record it is held to
# the declared curve. Under `droop_encoding = :convex_hull` the law is relaxed on
# purpose and `droop_relaxation` reports the distance, so the row is not a check.
function _volt_var_compliance(result, inv, inv_id, spec, base, topo, idx, t_ph, t_res,
                              qg, labels, tol)
    U = _ibr_droop_monitor_voltage(inv, spec.voltage_reference, topo, idx, t_ph, t_res, labels)
    x, (q_absorb, q_inject) = spec.breakpoints, spec.q_limits
    readable = U !== nothing && all(isfinite, (base, U, q_absorb, q_inject)) &&
        all(isfinite, x) && all(>(0), diff(x))
    readable || return nothing
    row(block) = get(get(get(result, block, Dict()), inv_id, Dict()), string(idx), nothing)
    exact = base * piecewise_linear_value(U, x, [q_inject, 0.0, 0.0, q_absorb])
    law = _modeled_law(row("modeled_volt_var"), "baseline_var", "slope_var_per_V")
    modeled = law === nothing ? nothing : first(_law_value(law, U))
    deviation = qg - something(modeled, exact)
    relaxed = row("droop_relaxation") !== nothing
    Dict{String,Any}("ibr" => String(inv_id), "coil" => idx, "terminal" => t_ph,
        "monitored_voltage_V" => U, "q_var" => qg, "exact_q_var" => exact,
        "modeled_q_var" => modeled, "deviation_var" => deviation, "tolerance_var" => tol,
        "law" => modeled === nothing ? "declared" : "modeled",
        "status" => relaxed ? "relaxation" : abs(deviation) > tol ? "failed" : "passed")
end

# The single definition of "this Finding makes the verification fail": a
# failed assessed check is an error (rule 1 of the Severity section of
# docs/src/findings.md), so a near-active bound or a quality diagnostic never
# fails the verdict.
_fails_verification(f::Finding) = f.severity == ERROR

# What the solution checks cover. `residuals` is the output of
# `_solution_equation_residuals`, or `nothing` before a candidate is read.
"""
    solution_check(net, result, findings) -> Dict{String,Any}

Profile an OPF result dict against the network that produced it.
Appends `Finding` objects to `findings` and returns a summary dict.

`net` must be a snapshot (non-time-series) BMOPF network dict.
`result` is the dict returned by `solve_opf` (or any compatible solver).
A value of either that cannot be read (a string for a number, a record that is
not a dictionary, a NaN limit) leaves its checks unassessed; it does not throw.
"""
function solution_check(net::Dict{String,Any},
                        result::Dict{String,Any},
                        findings::Vector{Finding};
                        config::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Any}
    _solution_check(_solution_inputs(net, result), findings; config)
end

# The case and the result as the checks read them (`solution_inputs.jl`), with
# the rows that reading them left unassessed.
function _solution_inputs(net::AbstractDict, result::AbstractDict)
    case, unassessed, incomplete_case = _readable_case(net)
    readable, malformed = _readable_result(result)
    append!(unassessed, ("result_consistency", "malformed_result_value", path) for path in malformed)
    return (; net=_null_to_no_limit(_with_materialized_roles(case)), result=readable, unassessed, incomplete_case)
end

function _solution_check(inputs, findings::Vector{Finding};
                         config::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Any}
    tolerances = _solution_tolerances(config)
    sol_cfg = _config_check_numbers(_config_section(config, "solution"), "solution";
        nonnegative=("loss_fraction_max", "init_rel_error_max", "earth_voltage_rise_max_v", "earth_voltage_rise_max_fraction"), at_least_one=("init_ratio_max",))
    out = Dict{String,Any}("controller_compliance"=>Dict{String,Any}[],
                           "volt_var_compliance"=>Dict{String,Any}[],
                           "reactive_priority"=>Dict{String,Any}[],
                           "inapplicable_limits"=>Dict{String,Any}[])
    # Applicable rows of the checks that could not be assessed. Each one keeps
    # the verdict from passing.
    skipped = copy(inputs.unassessed)
    claim = _solver_claim(inputs.result)
    try
        _solution_checks!(out, skipped, findings, inputs, claim; config, tolerances, sol_cfg)
    catch err
        err isa InterruptException && rethrow()
        # What was found so far stands; nothing is known about the rest.
        message = first(sprint(showerror, err), 200)
        for (id, _, _) in _SOL_FINDING_CHECKS
            push!(skipped, (id, "evaluation_error", "every row of this check ($message)"))
        end
    end
    _unassessed_rows!(out, skipped, findings)
    # Without any reported status there is no claim to contradict the checks.
    _finalize_solution_checks!(out, findings, claim.acceptable || claim.unstated;
                               candidate=claim.has_candidate, net=inputs.net)
    return out
end

# The body of `solution_check`: fills `out`, `skipped` and `findings`.
function _solution_checks!(out, skipped, findings, inputs, claim; config, tolerances, sol_cfg)
    (; net, result) = inputs
    skip(check, reason, location) = (push!(skipped, (check, reason, location)); nothing)
    # The case's declared neutral labels, resolved once: device checks below
    # identify phase and neutral terminals exactly as the engine does, never by
    # a naming guess.
    device_labels = _neutral_labels(net)
    sequence_roles = _terminal_roles(net)
    sequence_order = nothing        # traced once, when a bus has a limit that needs it

    # ── Termination ──────────────────────────────────────────────────────────
    (; status, has_candidate) = claim
    out["termination_status"] = status
    out["solver_claimed_feasible"] = claim.acceptable
    out["primal_status"] = claim.primal
    out["feasible"] = claim.acceptable
    out["verification_status"] = "indeterminate"
    out["tolerances"] = tolerances

    out["minimum_power_factor"] = _minimum_pf_solution_check(net,result,findings;
        has_candidate=has_candidate && get(result,"result_count",1)!=0)

    if !has_candidate
        proven_infeasible = status == "INFEASIBLE"
        push!(findings, Finding(proven_infeasible ? ERROR : WARNING,
            proven_infeasible ? "E.SOL.INFEASIBLE" : "W.SOL.NO_CANDIDATE", :solution, :network, nothing,
            "Solver terminated with status '$status'; no primal candidate is available for profiling.",
            Dict{String,Any}("termination_status" => status)))
        out["n_volt_violations"]    = 0
        out["n_thermal_violations"] = 0
        out["n_gen_violations"]     = 0
        return
    end
    # The checks below judge the reported values whatever the status says. A
    # result that disclaims its own point still cannot be a checked solution.
    if claim.disclaimer !== nothing
        push!(findings, Finding(WARNING, "W.SOL.STATUS_NOT_A_SOLUTION", :solution, :network, nothing,
            "The result says of itself that it is not a solution ($(claim.disclaimer)), so the " *
            "verdict cannot be better than indeterminate, whatever the recomputed checks find.",
            Dict{String,Any}("termination_status" => status, "primal_status" => claim.primal,
                "status_class" => string(claim.class), "statement" => claim.disclaimer)))
    end

    # ── NaN / Inf detection ──────────────────────────────────────────────────
    # Walk the whole result tree recursively: a fixed bus[id][terminal].field
    # descent misses deeper values — transformer[tid][side][winding].field,
    # capacitor[id].terminals[t].field and its scalar capacitor[id].q, loss
    # sub-dicts — so a numerically-failed transformer/capacitor solve could pass.
    nan_locs = String[]
    _collect_nonfinite!(nan_locs, result, "")
    if !isempty(nan_locs)
        push!(findings, Finding(ERROR, "E.SOL.NAN_IN_RESULT", :solution, :network, nothing,
            "$(length(nan_locs)) non-finite value(s) in a claimed-feasible result " *
            "(first: $(nan_locs[1])). This indicates numerical failure inside the solver.",
            Dict{String,Any}("locations" => nan_locs)))
    end
    out["n_nan_fields"] = length(nan_locs)
    result, missing = _canonical_solution_voltages(net, result, findings; tol=tolerances)
    out["missing_result_fields"] = missing
    for err in out["minimum_power_factor"]["configuration_errors"]
        skip("declared_bounds_and_ratings", "invalid_minimum_power_factor",
             err["ibr"] === nothing ? "minimum power-factor policy" : "ibr '$(err["ibr"])'")
    end
    _check_solution_references(net, result, findings; cfg=tolerances, skip)
    out["n_voltage_floor_active"], out["n_voltage_floor_violations"] =
        _check_voltage_floor(result, findings; skip)

    xfmr_units = _transformer_winding_states(net, result)
    _check_records_in_case!(findings, net, inputs.result, xfmr_units)

    # ── Circuit equations recomputed from the case ───────────────────────────
    out["equation_residuals"] = _solution_switch(config, "equation_residuals") ?
        _solution_equation_residuals(net, result, findings; tolerances, xfmr_units, inputs.incomplete_case) :
        Dict{String,Any}(key => Dict{String,Any}("status" => "disabled",
                "reason" => "disabled by configuration (solution.equation_residuals)")
            for (_, key, _) in _SOL_EQUATION_CHECKS)

    # ── Helpers ───────────────────────────────────────────────────────────────
    # Threshold for "active" (near-binding): within this fraction of the bound value.
    active_frac = tolerances["active_fraction"]

    # Tolerance below which an excursion past a bound is treated as the optimizer
    # sitting *at* the bound (active), not violating it. A solved interior-point
    # optimum routinely lands a few parts in 10⁻⁶ outside an active bound, and the
    # per-unit ⇄ SI round-trip (solve scaled by s_base, then unscale) inflates that
    # relative slack. On small toy cases (currents ≈ few A against a 1 MVA base) the
    # per-unit current variables are O(10⁻³), so the solver's absolute slack
    # becomes ≈1×10⁻³ relative once a binding i_max circle is unscaled back to A
    # (worst observed ≈8.5×10⁻⁴ on the STATCOM toy case); without this the checker
    # would flag every saturated generator/IBR as a violation. 2×10⁻³ relative
    # covers that observed convergence slack. Excursions smaller than this
    # declared acceptance tolerance are not classified as violations.
    viol_frac = tolerances["bound_violation_rtol"]
    bound_abs = tolerances["bound_violation_abs"]
    viol_tol(bound; abs_floor::Float64=bound_abs) = max(viol_frac * abs(bound), abs_floor)

    # Absolute violation floor for power (W/var) bounds. A pinned-zero bound
    # (p_min=p_max=0, e.g. a STATCOM) gets no relative slack, yet the per-unit ⇄ SI
    # round-trip against the 1 MVA default s_base leaves ≈0.01 W of spurious active
    # power; a 1e-6 W floor would false-flag it. 1 W is negligible against any real
    # device rating (kW–MW) while absorbing that round-trip noise.
    power_floor = tolerances["power_bound_abs"]
    # Apparent-power circles retain their existing 1e-6 relative tolerance,
    # with a 1 micro-VA floor so zero-rated phases tolerate round-off.
    apparent_tol(bound) = max(tolerances["apparent_power_rtol"] * abs(bound),
                              tolerances["apparent_power_abs"])

    # Returns (violated, active) given value v, lower lb, upper ub (either may be nothing).
    # A value is active within `active_frac` × |bound| of a bound, and never less than
    # `_ACTIVE_ABS_FLOOR`, which governs for bounds near zero. `abs_floor`
    # sets the absolute violation slack for quantities whose bound can be exactly
    # zero (powers), where a relative tolerance vanishes.
    function _bound_status(v::Real, lb, ub; abs_floor::Float64=bound_abs)
        violated = false
        active   = false
        if lb !== nothing
            lb_f = Float64(lb)
            tol  = max(active_frac * abs(lb_f), _ACTIVE_ABS_FLOOR)
            v < lb_f - viol_tol(lb_f; abs_floor) && (violated = true)
            !violated && v < lb_f + tol && (active = true)
        end
        if ub !== nothing
            ub_f = Float64(ub)
            tol  = max(active_frac * abs(ub_f), _ACTIVE_ABS_FLOOR)
            v > ub_f + viol_tol(ub_f; abs_floor) && (violated = true)
            !violated && v > ub_f - tol && (active = true)
        end
        violated, active
    end
    margin(v, lb, ub, unit) = _fmt_active_margin(v, lb, ub, active_frac, unit)

    buses   = get(net, "bus", Dict())
    bus_res = get(result, "bus", Dict())
    # Per-phase arrays and phase pairs are indexed over the phase conductors
    # (`_bus_phase_terminals`).
    roles   = _roles_or_none(net)

    source_buses = Set(get(vs, "bus", "") for (_, vs) in get(net, "voltage_source", Dict())
                       if vs isa Dict)

    n_volt_viol   = 0
    n_volt_active = 0

    # A limit on a voltage that the grounding fixes has no row in the OPF. It is
    # listed as not applicable here: neither passed nor left unassessed, so it
    # does not enter the verdict.
    grounded = _grounded_terminals(net)
    inapplicable!(bid, where, fields, reason) = push!(out["inapplicable_limits"],
        Dict{String,Any}("bus"=>string(bid), where, "fields"=>fields, "reason"=>reason))

    # ── Voltage magnitude bounds: v (phase to earth), vpn, vpp ─────────────────
    # The limits come from `_bus_voltage_limits`, the definition the operability
    # limit margins share. v reads the reported magnitude `vm`; vpn and vpp the
    # rectangular parts.
    for e in _bus_voltage_limits(net, roles, grounded)
        if e.held
            fields = String[e.flavour * s for (s, x) in (("_min", e.lb), ("_max", e.ub)) if x !== nothing]
            isempty(fields) || inapplicable!(e.bus, (e.flavour == "vpp" ? "pair" : "terminal") => e.label,
                                             fields, "voltage_held_at_zero")
            continue
        end
        t_res = get(bus_res, e.bus, nothing)
        t_res isa Dict || continue
        haskey(t_res, e.a) || continue
        va = t_res[e.a]; va isa Dict || continue
        bid = e.bus; lb = e.lb; ub = e.ub
        if e.flavour == "v"
            value = get(va, "vm", NaN)
        else
            vb = get(t_res, e.b, nothing); vb isa Dict || continue
            dvr = get(va, "vr", NaN) - get(vb, "vr", NaN)
            dvi = get(va, "vi", NaN) - get(vb, "vi", NaN)
            value = sqrt(dvr^2 + dvi^2)
        end
        isfinite(value) || continue
        viol, act = _bound_status(value, lb, ub)
        (viol || act) || continue
        viol ? (n_volt_viol += 1) : (n_volt_active += 1)
        code = viol ? "E.SOL.VOLT_VIOLATION" : "I.SOL.VOLT_ACTIVE"
        sev = viol ? ERROR : INFO
        if e.flavour == "v"
            msg = viol ? "Bus '$bid' terminal '$(e.a)': vm=$(_fmt_v(value)) violates " *
                    "[$(lb === nothing ? "−∞" : _fmt_v(Float64(lb))), " *
                    "$(ub === nothing ? "+∞" : _fmt_v(Float64(ub)))]." :
                  "Bus '$bid' terminal '$(e.a)': vm=$(_fmt_v(value)) is within $(margin(value, lb, ub, "V")) of a " *
                    "voltage bound (active constraint)."
            detail = Dict{String,Any}("bus"=>bid,"terminal"=>e.a,"vm"=>value,
                                      "v_min"=>lb,"v_max"=>ub,"flavour"=>"vm")
        elseif e.flavour == "vpn"
            msg = "Bus '$bid' terminal '$(e.a)': |Vpn|=$(_fmt_v(value)) " *
                  (viol ? "violates vpn bounds." : "is near a vpn bound.")
            detail = Dict{String,Any}("bus"=>bid,"terminal"=>e.a,"vpn"=>value,
                                      "vpn_min"=>lb,"vpn_max"=>ub,"flavour"=>"vpn")
        else
            msg = "Bus '$bid' phase pair $(e.label): |Vpp|=$(_fmt_v(value)) " *
                  (viol ? "violates vpp bounds." : "is near a vpp bound.")
            detail = Dict{String,Any}("bus"=>bid,"pair"=>e.label,"vpp"=>value,
                                      "vpp_min"=>lb,"vpp_max"=>ub,"flavour"=>"vpp")
        end
        viol || (detail["active_fraction"] = active_frac)
        push!(findings, Finding(sev, code, :solution, :bus, bid, msg, detail))
    end

    # ── Neutral-to-earth voltage bound ───────────────────────────────────────
    for (bid, bus) in buses
        limits = _case_limits(bus, "vn_max"); nt = _neutral_terminal(bus)
        (isempty(limits) || nt === nothing) && continue
        vn_max = limits[1]
        if _held_by_grounding(grounded, bid, nt)
            isfinite(vn_max) && inapplicable!(bid, "terminal"=>nt, ["vn_max"], "voltage_held_at_zero")
            continue
        end
        value = _evidence(get(_record(_record(bus_res, bid), nt), "vm", nothing))
        isfinite(value) || continue
        viol, act = _bound_status(value, nothing, vn_max)
        (viol || act) || continue
        viol ? (n_volt_viol += 1) : (n_volt_active += 1)
        detail = Dict{String,Any}("bus"=>bid, "terminal"=>nt, "vm"=>value, "bound_max"=>vn_max, "flavour"=>"vn")
        viol || (detail["active_fraction"] = active_frac)
        push!(findings, Finding(viol ? ERROR : INFO, viol ? "E.SOL.VOLT_VIOLATION" : "I.SOL.VOLT_ACTIVE",
            :solution, :bus, bid, "Bus '$bid' neutral '$nt': vm=$(_fmt_v(value)) " *
            (viol ? "exceeds" : "is near") * " vn_max=$(_fmt_v(vn_max)).", detail))
    end

    # ── Sequence voltage bounds (vpos / vneg / vzero) ────────────────────────
    # Uses the same Fortescue decomposition as the OPF: α = exp(j2π/3).
    # Phase-to-neutral voltages when neutral is present; phase-to-ground otherwise.
    s3 = sqrt(3.0) / 2.0
    for (bid, bus) in buses
        bus isa Dict || continue
        vpos_min  = get(bus, "vpos_min",  nothing)
        vpos_max  = get(bus, "vpos_max",  nothing)
        vneg_max  = get(bus, "vneg_max",  nothing)
        vzero_max = get(bus, "vzero_max", nothing)
        vuf_max = get(bus, "vuf_max", nothing)
        lvur_max = get(bus, "lvur_max", nothing)
        pvur_max = get(bus, "pvur_max", nothing)
        (vpos_min === nothing && vpos_max === nothing &&
         vneg_max === nothing && vzero_max === nothing && vuf_max === nothing &&
         lvur_max === nothing && pvur_max === nothing) && continue

        t_res = get(bus_res, bid, nothing)
        t_res isa Dict || continue
        # The same phase selection as the builder and preflight.
        nt = _declared_bus_neutral(sequence_roles, bus)
        phase_ts = _sequence_phase_terminals(sequence_roles, bus)
        if length(phase_ts) != 3
            push!(findings, Finding(WARNING, "W.SOL.LIMIT_UNASSESSED", :solution, :bus, bid,
                "Sequence and unbalance-rate limits require a complete three-phase bus.",
                Dict{String,Any}("dimension"=>"sequence_limits", "phase_count"=>length(phase_ts))))
            continue
        end

        # The order of the phases comes from the supply, as in the builder. The
        # unbalance rates and the zero sequence do not depend on it.
        if any(!isnothing, (vpos_min, vpos_max, vneg_max, vuf_max))
            sequence_order === nothing && (sequence_order = _SequenceOrder(net))
            phase_ts, _ = sequence_order(bid, phase_ts)
        end

        vr_n = nt !== nothing ? get(get(t_res, nt, Dict()), "vr", 0.0) : 0.0
        vi_n = nt !== nothing ? get(get(t_res, nt, Dict()), "vi", 0.0) : 0.0

        dvr = Float64[]; dvi = Float64[]
        ok = true
        for t in phase_ts
            tvals = get(t_res, t, nothing)
            tvals isa Dict || (ok = false; break)
            vr_t = get(tvals, "vr", NaN); vi_t = get(tvals, "vi", NaN)
            isfinite(vr_t) && isfinite(vi_t) || (ok = false; break)
            push!(dvr, vr_t - vr_n)
            push!(dvi, vi_t - vi_n)
        end
        ok || continue

        # V1 (positive sequence)
        V1r = (dvr[1] - 0.5*dvr[2] - s3*dvi[2] - 0.5*dvr[3] + s3*dvi[3]) / 3
        V1i = (dvi[1] + s3*dvr[2] - 0.5*dvi[2] - s3*dvr[3] - 0.5*dvi[3]) / 3
        V1  = sqrt(V1r^2 + V1i^2)

        # V2 (negative sequence)
        V2r = (dvr[1] - 0.5*dvr[2] + s3*dvi[2] - 0.5*dvr[3] - s3*dvi[3]) / 3
        V2i = (dvi[1] - s3*dvr[2] - 0.5*dvi[2] + s3*dvr[3] - 0.5*dvi[3]) / 3
        V2  = sqrt(V2r^2 + V2i^2)

        # V0 (zero sequence)
        V0r = (dvr[1] + dvr[2] + dvr[3]) / 3
        V0i = (dvi[1] + dvi[2] + dvi[3]) / 3
        V0  = sqrt(V0r^2 + V0i^2)

        if vuf_max !== nothing
            if V1 <= 1e-6
                push!(findings, Finding(WARNING, "W.SOL.VUF_UNDEFINED", :solution, :bus, bid,
                    "Voltage-unbalance ratio is undefined at a vanishing positive-sequence voltage.",
                    Dict{String,Any}("vpos_V"=>V1, "vneg_V"=>V2, "voltage_floor_V"=>1e-6)))
            else
                ratio = V2 / V1
                viol, act = _bound_status(ratio, nothing, vuf_max)
                if viol || act
                    detail = Dict{String,Any}("flavour"=>"vuf", "value"=>ratio,
                        "bound_max"=>vuf_max, "vpos_V"=>V1, "vneg_V"=>V2)
                    viol || (detail["active_fraction"] = active_frac)
                    push!(findings, Finding(viol ? ERROR : INFO,
                        viol ? "E.SOL.VOLT_VIOLATION" : "I.SOL.VOLT_ACTIVE",
                        :solution, :bus, bid, "Bus '$bid': voltage-unbalance ratio checked against vuf_max.",
                        detail))
                    viol ? (n_volt_viol += 1) : (n_volt_active += 1)
                end
            end
        end

        # LVUR / PVUR: max_k |m_k − m̄| / m̄ over the line-to-line magnitudes
        # (pairs ab, bc, ca) or the phase magnitudes, with the same reference
        # as above (phase-to-neutral where the neutral floats), as the OPF
        # rows in ext/BMOPFOpfExt/bus.jl §f.
        for (label, field, lim) in (("lvur", "lvur_max", lvur_max),
                                    ("pvur", "pvur_max", pvur_max))
            lim === nothing && continue
            ms = label == "lvur" ?
                [hypot(dvr[k] - dvr[mod1(k + 1, 3)], dvi[k] - dvi[mod1(k + 1, 3)]) for k in 1:3] :
                [hypot(dvr[k], dvi[k]) for k in 1:3]
            avg = sum(ms) / 3
            if avg <= 1e-6
                push!(findings, Finding(WARNING, "W.SOL.LIMIT_UNASSESSED", :solution, :bus, bid,
                    "Bus '$bid': $field cannot be assessed at a vanishing mean voltage magnitude.",
                    Dict{String,Any}("dimension"=>label, "reason"=>"vanishing_mean_magnitude",
                                     "mean_magnitude_V"=>avg, "voltage_floor_V"=>1e-6)))
                continue
            end
            ratio = maximum(abs(m - avg) for m in ms) / avg
            viol, act = _bound_status(ratio, nothing, lim)
            if viol || act
                detail = Dict{String,Any}("flavour"=>label, "value"=>ratio, "bound_max"=>lim,
                                          "magnitudes_V"=>ms, "mean_magnitude_V"=>avg)
                viol || (detail["active_fraction"] = active_frac)
                push!(findings, Finding(viol ? ERROR : INFO,
                    viol ? "E.SOL.VOLT_VIOLATION" : "I.SOL.VOLT_ACTIVE",
                    :solution, :bus, bid, "Bus '$bid': $(uppercase(label)) checked against $field.",
                    detail))
                viol ? (n_volt_viol += 1) : (n_volt_active += 1)
            end
        end

        for (label, val, lb, ub) in (
                ("vpos", V1, vpos_min, vpos_max),
                ("vneg", V2, nothing,  vneg_max),
                ("vzero", V0, nothing, vzero_max))
            lb === nothing && ub === nothing && continue
            viol, act = _bound_status(val, lb, ub)
            if viol
                n_volt_viol += 1
                push!(findings, Finding(ERROR, "E.SOL.VOLT_VIOLATION", :solution, :bus, bid,
                    "Bus '$bid': $label=$(_fmt_v(val)) violates $label bound(s).",
                    Dict{String,Any}("bus"=>bid,"sequence"=>label,"value"=>val,
                                     "bound_min"=>lb,"bound_max"=>ub,"flavour"=>label)))
            elseif act
                n_volt_active += 1
                push!(findings, Finding(INFO, "I.SOL.VOLT_ACTIVE", :solution, :bus, bid,
                    "Bus '$bid': $label=$(_fmt_v(val)) is near its bound (active).",
                    Dict{String,Any}("active_fraction"=>active_frac,"bus"=>bid,"sequence"=>label,"value"=>val,
                                     "bound_min"=>lb,"bound_max"=>ub,"flavour"=>label)))
            end
        end
    end

    # ── Intra-bus angle-difference bounds (va_diff_min / va_diff_max) ────────
    # Mirrors the OPF constraint (ext/BMOPFOpfExt/bus.jl §d): for each phase pair
    # (k,j) in declaration order, bound the CENTERED difference
    # θ_j − θ_k − (va_nom[j] − va_nom[k]), wrapped to (−π, π], within
    # [va_diff_min, va_diff_max]. Pair enumeration matches vpp (i<j over the full
    # phase list); a terminal absent from the result is skipped.
    for (bid, bus) in buses
        bus isa Dict || continue
        va_diff_min = get(bus, "va_diff_min", nothing)
        va_diff_max = get(bus, "va_diff_max", nothing)
        va_diff_min === nothing && va_diff_max === nothing && continue
        t_res = get(bus_res, bid, nothing)
        t_res isa Dict || continue
        nt = _neutral_terminal(bus)
        phase_ts_ordered = _bus_phase_terminals(roles, bus, nt)
        length(phase_ts_ordered) < 2 && continue
        va_nom = get(bus, "va_nom", nothing)
        nom(idx) = (va_nom isa AbstractVector && idx <= length(va_nom)) ?
                   _evidence(va_nom[idx]) : 0.0

        for i in eachindex(phase_ts_ordered), j in (i+1):length(phase_ts_ordered)
            ta = phase_ts_ordered[i]; tb = phase_ts_ordered[j]
            # A voltage held at 0 V has no angle; the OPF has no row for the pair.
            if (bid, ta) in grounded || (bid, tb) in grounded
                inapplicable!(bid, "pair"=>"$ta-$tb", String[f for (f, x) in (("va_diff_min", va_diff_min),
                    ("va_diff_max", va_diff_max)) if x !== nothing], "angle_of_zero_voltage")
                continue
            end
            (haskey(t_res, ta) && haskey(t_res, tb)) || continue
            va = t_res[ta]; vb = t_res[tb]
            vra = get(va,"vr",NaN); via = get(va,"vi",NaN)
            vrb = get(vb,"vr",NaN); vib = get(vb,"vi",NaN)
            (isfinite(vra) && isfinite(via) && isfinite(vrb) && isfinite(vib)) || continue
            # θ_b − θ_a, centered on the nominal offset, wrapped to (−π, π].
            dθ = _wrap_pi(atan(vib, vrb) - atan(via, vra) - (nom(j) - nom(i)))
            viol, act = _bound_status(dθ, va_diff_min, va_diff_max)
            pair = "$ta-$tb"
            isnan(dθ) && skip("declared_bounds_and_ratings", "undefined_nominal_angle", "bus '$bid' phase pair $pair")
            if viol
                n_volt_viol += 1
                push!(findings, Finding(ERROR, "E.SOL.ANGLE_VIOLATION", :solution, :bus, bid,
                    "Bus '$bid' phase pair $pair: centered angle diff " *
                    "$(round(dθ, digits=4)) rad violates va_diff bounds.",
                    Dict{String,Any}("bus"=>bid,"pair"=>pair,"va_diff"=>dθ,
                                     "va_diff_min"=>va_diff_min,"va_diff_max"=>va_diff_max,
                                     "flavour"=>"va_diff")))
            elseif act
                n_volt_active += 1
                push!(findings, Finding(INFO, "I.SOL.ANGLE_ACTIVE", :solution, :bus, bid,
                    "Bus '$bid' phase pair $pair: centered angle diff " *
                    "$(round(dθ, digits=4)) rad is near a va_diff bound.",
                    Dict{String,Any}("active_fraction"=>active_frac,"bus"=>bid,"pair"=>pair,"va_diff"=>dθ,
                                     "va_diff_min"=>va_diff_min,"va_diff_max"=>va_diff_max,
                                     "flavour"=>"va_diff")))
            end
        end
    end

    # Branch angles use theta_from - theta_to (PSK-000013), without the
    # bus-angle nominal centering or the engine's tangent inequalities.
    #
    # The engine bounds PHASE conductors only. A neutral voltage is a small
    # residual with no operating angle, and a protective-earth conductor sits at
    # (or near) zero volts, where an angle is undefined. Terminal roles are
    # resolved ONCE here: resolving them per line scans every bus each time.
    angle_is_phase = _line_angle_phase_test(net)
    for (lid, line) in get(net, "line", Dict())
        lo = get(line, "va_diff_min", nothing); hi = get(line, "va_diff_max", nothing)
        lo === nothing && hi === nothing && continue
        fr = string.(get(line, "terminal_map_from", String[]))
        to = string.(get(line, "terminal_map_to", String[]))
        supported = lo isa Real && hi isa Real && isfinite(lo) && isfinite(hi) &&
            -pi/2 < lo <= hi < pi/2 && !isempty(fr) && length(fr) == length(to)
        if !supported
            push!(findings, Finding(WARNING, "W.SOL.LIMIT_UNASSESSED", :solution, :line, lid,
                "Line angle bounds require paired finite endpoints in (-pi/2, pi/2) and complete terminal maps.",
                Dict{String,Any}("reason"=>"unsupported_branch_angle_domain")))
            continue
        end
        for k in eachindex(fr)
            (angle_is_phase(line["bus_from"], fr[k]) &&
             angle_is_phase(line["bus_to"], to[k])) || continue
            vf = get(get(bus_res, line["bus_from"], Dict()), fr[k], Dict())
            vt = get(get(bus_res, line["bus_to"], Dict()), to[k], Dict())
            coords = (get(vf,"vr",NaN), get(vf,"vi",NaN), get(vt,"vr",NaN), get(vt,"vi",NaN))
            detail = Dict{String,Any}("terminal_from"=>fr[k], "terminal_to"=>to[k],
                "conductor"=>k, "va_diff_min"=>lo, "va_diff_max"=>hi)
            if !all(x -> x isa Real && isfinite(x), coords) ||
                    iszero(hypot(coords[1],coords[2])) || iszero(hypot(coords[3],coords[4]))
                detail["reason"] = "undefined_branch_angle"
                push!(findings, Finding(WARNING, "W.SOL.LIMIT_UNASSESSED", :solution, :line, lid,
                    "Line angle is undefined at a zero or unavailable endpoint voltage.", detail))
                continue
            end
            delta = _wrap_pi(atan(coords[2],coords[1]) - atan(coords[4],coords[3]))
            detail["va_diff"] = delta
            viol, act = _bound_status(Float64(delta), lo, hi)
            if viol || act
                n_volt_viol += viol; n_volt_active += !viol
                viol || (detail["active_fraction"] = active_frac)
                push!(findings, Finding(viol ? ERROR : INFO,
                    viol ? "E.SOL.ANGLE_VIOLATION" : "I.SOL.ANGLE_ACTIVE", :solution, :line, lid,
                    "Line '$lid' conductor $k: signed angle difference is $(viol ? "outside" : "near") its bounds.", detail))
            end
        end
    end

    out["n_volt_violations"] = n_volt_viol
    out["n_volt_active"]     = n_volt_active
    sort!(out["inapplicable_limits"]; by=r -> (r["bus"], r["fields"], r[haskey(r, "pair") ? "pair" : "terminal"]))

    # ── Thermal limits — lines ────────────────────────────────────────────────
    linecodes = get(net, "linecode", Dict())
    n_therm_viol   = 0
    n_therm_active = 0

    for (lid, line) in get(net, "line", Dict())
        line isa Dict || continue
        lcid  = get(line, "linecode", nothing)
        lc    = lcid isa String ? get(linecodes, lcid, Dict()) : Dict()
        i_max_lc = get(lc,   "i_max", nothing)
        i_max_ln = get(line, "i_max", nothing)
        s_max_ln = get(line, "s_max", nothing)
        s_max_lc = get(lc,   "s_max", nothing)
        i_max_lc === nothing && i_max_ln === nothing &&
            s_max_ln === nothing && s_max_lc === nothing && continue

        cond_res = get(get(result, "line", Dict()), lid, nothing)
        cond_res isa Dict || continue
        tm_fr = string.(get(line, "terminal_map_from", String[]))
        tm_to = string.(get(line, "terminal_map_to", String[]))
        for (k, t_fr) in enumerate(tm_fr), side in ("fr", "to")
            if side == "to" && k > length(tm_to)
                push!(findings, Finding(WARNING, "W.SOL.LIMIT_UNASSESSED", :solution, :line, lid,
                    "Receiving terminal mapping is missing; the line limit cannot be checked.",
                    Dict{String,Any}("conductor"=>k, "endpoint"=>side, "reason"=>"missing_terminal_map")))
                continue
            end
            t = side == "fr" ? t_fr : tm_to[k]
            bid = get(line, side == "fr" ? "bus_from" : "bus_to", "")
            ln_bus_res = get(get(result, "bus", Dict()), bid, Dict())
            # Both endpoint current records are keyed by the FROM terminal.
            # These are total currents including pi-shunts, not series currents.
            cvals = get(cond_res, t_fr, nothing)
            cvals isa Dict || continue
            cm = get(cvals, "cm_$side", NaN)
            isfinite(cm) || continue

            # i_max: line field takes precedence over linecode field. A scalar
            # rating applies to every conductor (a vector, per conductor).
            i_lim = _line_conductor_i_max(line, linecodes, k)

            if i_lim !== nothing
                viol, act = _bound_status(Float64(cm), nothing, i_lim)
                if viol
                    n_therm_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.THERMAL_VIOLATION",
                        :solution, :line, lid,
                        "Line '$lid' conductor '$t': cm_$side=$(_fmt_a(cm)) exceeds " *
                        "i_max=$(_fmt_a(i_lim)).",
                        Dict{String,Any}("line"=>lid,"terminal"=>t,
                                         "endpoint"=>side,"conductor"=>k,"bus"=>bid,"cm_$side"=>cm,"i_max"=>i_lim)))
                elseif act
                    n_therm_active += 1
                    push!(findings, Finding(INFO, "I.SOL.THERMAL_ACTIVE",
                        :solution, :line, lid,
                        "Line '$lid' conductor '$t': cm_$side=$(_fmt_a(cm)) is within " *
                        "$(margin(cm, nothing, i_lim, "A")) of i_max=$(_fmt_a(i_lim)).",
                        Dict{String,Any}("active_fraction"=>active_frac,"line"=>lid,"terminal"=>t,
                                         "endpoint"=>side,"conductor"=>k,"bus"=>bid,"cm_$side"=>cm,"i_max"=>i_lim)))
                end
            end

            # s_max: ground-referenced per-conductor apparent power |S| = vm·cm_fr.
            # Line field takes precedence over the linecode field.
            s_lim = _rating_at(s_max_ln, k)
            s_lim === nothing && (s_lim = _rating_at(s_max_lc, k))
            if s_lim !== nothing
                vm = get(get(ln_bus_res, t, Dict()), "vm", NaN)
                if isfinite(vm)
                    smag = Float64(vm * cm)
                    viol, act = _bound_status(smag, nothing, s_lim)
                    if viol
                        n_therm_viol += 1
                        push!(findings, Finding(ERROR, "E.SOL.THERMAL_VIOLATION",
                            :solution, :line, lid,
                            "Line '$lid' conductor '$t': |S|=$(_fmt_va(smag)) exceeds " *
                            "s_max=$(_fmt_va(s_lim)).",
                            Dict{String,Any}("line"=>lid,"terminal"=>t,
                                             "endpoint"=>side,"conductor"=>k,"bus"=>bid,"s"=>smag,"s_max"=>s_lim)))
                    elseif act
                        n_therm_active += 1
                        push!(findings, Finding(INFO, "I.SOL.THERMAL_ACTIVE",
                            :solution, :line, lid,
                            "Line '$lid' conductor '$t': |S|=$(_fmt_va(smag)) is within " *
                            "$(margin(smag, nothing, s_lim, "VA")) of s_max=$(_fmt_va(s_lim)).",
                            Dict{String,Any}("active_fraction"=>active_frac,"line"=>lid,"terminal"=>t,
                                             "endpoint"=>side,"conductor"=>k,"bus"=>bid,"s"=>smag,"s_max"=>s_lim)))
                    end
                end
            end
        end
    end

    # ── Thermal limits — switches ─────────────────────────────────────────────
    for (sid, sw) in get(net, "switch", Dict())
        sw isa Dict || continue
        i_max_sw = get(sw, "i_max", nothing)
        s_max_sw = get(sw, "s_max", nothing)
        i_max_sw === nothing && s_max_sw === nothing && continue
        cond_res = get(get(result, "switch", Dict()), sid, nothing)
        cond_res isa Dict || continue
        tm_fr = string.(get(sw, "terminal_map_from", String[]))
        b_fr  = get(sw, "bus_from", "")
        sw_bus_res = get(get(result, "bus", Dict()), b_fr, Dict())

        for (k, t) in enumerate(tm_fr)
            cvals = get(cond_res, t, nothing)
            cvals isa Dict || continue
            cm = get(cvals, "cm", NaN)
            isfinite(cm) || continue
            i_lim = _rating_at(i_max_sw, k)
            if i_lim !== nothing
                viol, act = _bound_status(cm, nothing, i_lim)
                if viol
                    n_therm_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.THERMAL_VIOLATION",
                        :solution, :switch, sid,
                        "Switch '$sid' conductor '$t': cm=$(_fmt_a(cm)) exceeds " *
                        "i_max=$(_fmt_a(i_lim)).",
                        Dict{String,Any}("switch"=>sid,"terminal"=>t,"cm"=>cm,"i_max"=>i_lim)))
                elseif act
                    n_therm_active += 1
                    push!(findings, Finding(INFO, "I.SOL.THERMAL_ACTIVE",
                        :solution, :switch, sid,
                        "Switch '$sid' conductor '$t': cm=$(_fmt_a(cm)) is within $(margin(cm, nothing, i_lim, "A")) of " *
                        "i_max=$(_fmt_a(i_lim)).",
                        Dict{String,Any}("active_fraction"=>active_frac,"switch"=>sid,"terminal"=>t,"cm"=>cm,"i_max"=>i_lim)))
                end
            end
            # s_max: ground-referenced |S| = vm·cm.
            s_lim = _rating_at(s_max_sw, k)
            if s_lim !== nothing
                vm = get(get(sw_bus_res, t, Dict()), "vm", NaN)
                if isfinite(vm)
                    smag = vm * cm
                    viol, act = _bound_status(smag, nothing, s_lim)
                    if viol
                        n_therm_viol += 1
                        push!(findings, Finding(ERROR, "E.SOL.THERMAL_VIOLATION",
                            :solution, :switch, sid,
                            "Switch '$sid' conductor '$t': |S|=$(_fmt_va(smag)) exceeds " *
                            "s_max=$(_fmt_va(s_lim)).",
                            Dict{String,Any}("switch"=>sid,"terminal"=>t,"s"=>smag,"s_max"=>s_lim)))
                    elseif act
                        n_therm_active += 1
                        push!(findings, Finding(INFO, "I.SOL.THERMAL_ACTIVE",
                            :solution, :switch, sid,
                            "Switch '$sid' conductor '$t': |S|=$(_fmt_va(smag)) is within " *
                            "$(margin(smag, nothing, s_lim, "VA")) of s_max=$(_fmt_va(s_lim)).",
                            Dict{String,Any}("active_fraction"=>active_frac,"switch"=>sid,"terminal"=>t,"s"=>smag,"s_max"=>s_lim)))
                    end
                end
            end
        end
    end

    # ── Thermal limits — transformer windings ────────────────────────────────
    # The ratings come from the case and the loading from the winding equations
    # at the reported voltages; the result's own `s`, `s_max` and `cm` are
    # annotations, compared with them in the equation checks.
    unresolved = Dict{String,Vector{NamedTuple}}()
    for check in _transformer_rating_checks(xfmr_units, tolerances, _bound_status)
        tid = check.unit.id
        check.status === :within && continue
        if check.status === :unassessed
            push!(get!(unresolved, tid, NamedTuple[]), check); continue
        end
        w = check.cap.winding; limit = check.cap.limit; field = check.cap.field
        viol = check.status === :violated
        viol ? (n_therm_viol += 1) : (n_therm_active += 1)
        relation = viol ? "exceeds" : "is within $(margin(check.value, nothing, limit, check.cap.quantity === :current ? "A" : "VA")) of"
        source = check.basis == "reported" ? " (from the reported winding current)" : ""
        detail = Dict{String,Any}("transformer"=>tid, "side"=>w.side, "basis"=>check.basis, "field"=>field)
        viol || (detail["active_fraction"] = active_frac)
        if check.cap.quantity === :current
            merge!(detail, Dict{String,Any}("winding"=>w.k, "cm"=>check.value, "i_max"=>limit))
            text = "|I|=$(_fmt_a(check.value)) $relation $field=$(_fmt_a(limit))$source."
        else
            merge!(detail, Dict{String,Any}("winding"=>string(w.k), "s"=>check.value, "s_max"=>limit))
            text = "coil |S|=$(_fmt_va(check.value)) $relation its share $(_fmt_va(limit)) of $field$source."
        end
        push!(findings, Finding(viol ? ERROR : INFO,
            viol ? "E.SOL.THERMAL_VIOLATION" : "I.SOL.THERMAL_ACTIVE", :solution, :transformer, tid,
            "Transformer '$tid' winding $(w.side)/$(w.k): $text", detail))
    end
    for (tid, checks) in sort!(collect(unresolved); by=first)
        reasons = sort!(unique(c.reason for c in checks))
        limits = [Dict{String,Any}("side"=>c.cap.winding.side, "winding"=>string(c.cap.winding.k),
                      "field"=>c.cap.field, "limit"=>c.cap.limit, "reason"=>c.reason)
                  for c in checks if c.cap !== nothing]
        invalid = _xfmr_invalid_ratings(first(checks).unit.x, first(checks).unit.subtype)
        push!(findings, Finding(WARNING, "W.SOL.LIMIT_UNASSESSED", :solution, :transformer, tid,
            "Transformer '$tid': $(isempty(limits) ? "a" : length(limits)) winding rating(s) cannot be checked because " *
            join((_XFMR_UNASSESSED_TEXT[r] for r in reasons), "; and ") *
            ". The result is not shown to respect them.",
            Dict{String,Any}("transformer"=>tid, "reason"=>first(reasons), "reasons"=>reasons,
                             "limits"=>limits, "invalid_fields"=>invalid)))
    end

    out["n_thermal_violations"] = n_therm_viol
    out["n_thermal_active"]     = n_therm_active

    # ── Generator dispatch bounds ─────────────────────────────────────────────
    n_gen_viol   = 0
    n_gen_active = 0

    for (gid, gen) in get(net, "generator", Dict())
        gen isa Dict || continue
        p_min, p_max, q_min, q_max, smax_arr, imax_arr =
            (_case_limits(gen, f) for f in ("p_min", "p_max", "q_min", "q_max", "s_max", "i_max"))
        (isempty(p_min) && isempty(p_max) && isempty(q_min) && isempty(q_max) &&
         isempty(smax_arr) && isempty(imax_arr)) && continue

        ph_res = get(get(result, "generator", Dict()), gid, nothing)
        ph_res isa Dict || continue
        tm = Vector{String}(get(gen, "terminal_map", String[]))
        cfg = get(gen, "configuration", "WYE")
        # Coils as the engine builds them: a two-terminal DELTA unit is ONE
        # coil whose current flows through both conductors, so the tighter of
        # its per-conductor ratings governs.
        one_coil_delta = cfg == "DELTA" && length(tm) == 2
        ph_pos = cfg == "SINGLE_PHASE" && length(tm) == 2 ? [1] :
                 cfg != "DELTA" ? _phase_positions(tm, device_labels) :
                 one_coil_delta ? [1] : collect(eachindex(tm))
        gen_star  = cfg != "DELTA"
        gen_np    = gen_star ? _neutral_pos(tm, device_labels) : nothing
        # Trailing neutral entry of a star unit with ≥2 phases (engine rule).
        gen_neutral_ilim = gen_star && gen_np !== nothing && length(ph_pos) >= 2 &&
                           length(imax_arr) == length(ph_pos) + 1 ? imax_arr[end] : nothing
        # One coil (two-terminal delta, or a star unit with a single phase): its
        # current flows through both conductors, so the tighter entry governs.
        (one_coil_delta || (gen_star && length(ph_pos) == 1)) && !isempty(imax_arr) &&
            (imax_arr = [minimum(imax_arr)])

        for (idx, ph) in enumerate(ph_pos)
            t_ph = tm[ph]
            gvals = get(ph_res, t_ph, nothing)
            gvals isa Dict || continue

            pg = get(gvals, "pg", NaN); qg = get(gvals, "qg", NaN)
            for (field, v, lo_arr, hi_arr) in (
                    ("pg", pg, p_min, p_max),
                    ("qg", qg, q_min, q_max))
                isfinite(v) || continue
                fmt = field == "qg" ? _fmt_var : _fmt_mw
                lo = idx <= length(lo_arr) ? lo_arr[idx] : nothing
                hi = idx <= length(hi_arr) ? hi_arr[idx] : nothing
                lo === nothing && hi === nothing && continue
                viol, act = _bound_status(v, lo, hi; abs_floor=power_floor)
                if viol
                    n_gen_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.GEN_VIOLATION",
                        :solution, :generator, gid,
                        "Generator '$gid' phase '$t_ph': $field=$(fmt(v)) violates " *
                        "[$(lo === nothing ? "−∞" : fmt(lo)), " *
                        "$(hi === nothing ? "+∞" : fmt(hi))].",
                        Dict{String,Any}("generator"=>gid,"terminal"=>t_ph,
                                         "field"=>field,"value"=>v,"lo"=>lo,"hi"=>hi)))
                elseif act
                    n_gen_active += 1
                    push!(findings, Finding(INFO, "I.SOL.GEN_ACTIVE",
                        :solution, :generator, gid,
                        "Generator '$gid' phase '$t_ph': $field=$(fmt(v)) is within " *
                        "$(margin(v, lo, hi, field == "qg" ? "var" : "W")) of its bound (active).",
                        Dict{String,Any}("active_fraction"=>active_frac,"generator"=>gid,"terminal"=>t_ph,
                                         "field"=>field,"value"=>v,"lo"=>lo,"hi"=>hi)))
                end
            end

            # Apparent-power circle (optional): √(pg²+qg²) ≤ s_max[k].
            if idx <= length(smax_arr) && isfinite(pg) && isfinite(qg)
                sm = smax_arr[idx]
                apparent = hypot(pg, qg)
                if apparent > sm + apparent_tol(sm)
                    n_gen_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.GEN_VIOLATION",
                        :solution, :generator, gid,
                        "Generator '$gid' phase '$t_ph': |S|=$(_fmt_va(apparent)) " *
                        "exceeds s_max=$(_fmt_va(sm)) (apparent-power circle violated).",
                        Dict{String,Any}("generator"=>gid,"terminal"=>t_ph,
                                         "pg"=>pg,"qg"=>qg,"s"=>apparent,"s_max"=>sm,
                                         "tolerance_VA"=>apparent_tol(sm), "excess_VA"=>apparent-sm)))
                end
            end

            # Current-magnitude limit (optional): |I| = √(crg²+cig²) ≤ i_max[k].
            if idx <= length(imax_arr)
                crg = get(gvals, "crg", NaN); cig = get(gvals, "cig", NaN)
                isfinite(crg) && isfinite(cig) || !isfinite(imax_arr[idx]) || skip(
                    "declared_bounds_and_ratings", "missing_device_current", "generator '$gid' coil '$t_ph' i_max")
                if isfinite(crg) && isfinite(cig)
                    im   = imax_arr[idx]
                    imag = sqrt(crg^2 + cig^2)
                    # Same per-unit convergence-slack tolerance as the box bounds
                    # (viol_tol): a binding i_max circle unscaled from p.u. lands
                    # ~6×10⁻⁴ over the limit on toy cases; a 1e-6 floor false-flags it.
                    if imag > im + viol_tol(im)
                        n_gen_viol += 1
                        push!(findings, Finding(ERROR, "E.SOL.GEN_VIOLATION",
                            :solution, :generator, gid,
                            "Generator '$gid' phase '$t_ph': |I|=$(_fmt_a(imag)) " *
                            "exceeds i_max=$(_fmt_a(im)) (current limit violated).",
                            Dict{String,Any}("generator"=>gid,"terminal"=>t_ph,
                                             "crg"=>crg,"cig"=>cig,"i_mag"=>imag,"i_max"=>im)))
                    end
                end
            end
        end

        if gen_neutral_ilim !== nothing
            imag = _neutral_return_current(ph_res, [tm[ph] for ph in ph_pos], "crg", "cig")
            if imag !== nothing && imag > gen_neutral_ilim + viol_tol(gen_neutral_ilim)
                n_gen_viol += 1
                push!(findings, Finding(ERROR, "E.SOL.GEN_VIOLATION",
                    :solution, :generator, gid,
                    "Generator '$gid' neutral '$(tm[gen_np])': |I|=$(_fmt_a(imag)) " *
                    "exceeds i_max=$(_fmt_a(gen_neutral_ilim)) (neutral current limit violated).",
                    Dict{String,Any}("generator"=>gid,"terminal"=>tm[gen_np],
                                     "field"=>"neutral_current","i_mag"=>imag,"i_max"=>gen_neutral_ilim)))
            end
        end
    end

    out["n_gen_violations"] = n_gen_viol
    out["n_gen_active"]     = n_gen_active

    # ── IBR dispatch bounds and constant-PF residual ────────────────────
    n_inv_viol   = count(r -> r["status"]=="failed", out["minimum_power_factor"]["coils"])
    n_inv_active = 0
    pf_resid_tol = tolerances["pf_residual_rtol"]   # relative tolerance on |sign(pf)·Q + tan_phi·P| / s_max

    profiles_net = get(net, "control_profile", Dict())
    # Minimum-power-factor policies, for the reactive-priority evidence (its
    # own Findings are emitted by `_minimum_pf_solution_check` above).
    minimum_pf_policies = try
        first(_power_factor_config_check!(net, Finding[]))
    catch e
        e isa ArgumentError || rethrow()
        Dict{String,Any}()
    end

    for (inv_id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        p_min_arr, p_max_arr, q_min_arr, q_max_arr, smax_arr, imax_arr =
            (_case_limits(inv, f) for f in ("p_min", "p_max", "q_min", "q_max", "s_max", "i_max"))

        # Resolve PF for residual check
        pf_val = nothing
        cp     = nothing
        cp_id  = get(inv, "control_profile", nothing)
        if cp_id isa String
            cp = get(profiles_net, cp_id, nothing)
            if cp isa Dict
                pf_val = try
                    _constant_pf_value(cp)
                catch e
                    e isa ArgumentError || rethrow()
                    # The configuration Finding was already emitted; the
                    # setpoint it describes was not checked.
                    skip("load_setpoints_and_models", "invalid_power_factor", "ibr '$inv_id'")
                end
            else
                skip("load_setpoints_and_models", "unresolved_control_profile", "ibr '$inv_id'")
            end
        end
        pf_sine = pf_val === nothing ? nothing : sqrt((1-abs(pf_val))*(1+abs(pf_val)))
        pf_sign = pf_val !== nothing ? sign(pf_val) : 0.0

        ph_res = get(get(result, "ibr", Dict()), inv_id, nothing)
        ph_res isa Dict || continue

        tm   = Vector{String}(get(inv, "terminal_map", String[]))
        topo = get(inv, "topology", "FOUR_LEG")
        # Number of COILS sharing the available power (mirrors the engine): a
        # two-terminal SINGLE_PHASE unit is one coil even when both terminals
        # are phases.
        n_phase = topo == "SINGLE_PHASE" ? 1 :
                  max(length(_phase_positions(tm, device_labels)), 1)
        t_res   = get(bus_res, get(inv, "bus", ""), Dict())

        phase_keys = _ibr_coil_keys(inv, device_labels)

        # Reactive-priority evidence needs the device's resolved rules and its
        # voltage-independent power ranges, read once per device.
        vv_rules = try
            r = _ibr_control_rules(inv, profiles_net, device_labels,
                                   get(minimum_pf_policies, inv_id, nothing))
            r.volt_var === nothing ? nothing : (rules=r, ranges=_ibr_power_ranges(r))
        catch e
            e isa Union{ArgumentError,MethodError,InexactError,KeyError,BoundsError} || rethrow()
            nothing
        end

        # A declared law the solvers refuse (validation names it) leaves its row
        # unassessed, so a supplied result does not pass unread.
        declares_volt_var = cp isa Dict && get(cp, "volt_var", nothing) !== nothing
        cp isa Dict && !isempty(_unmodeled_control_laws(cp)) && skip(
            "load_setpoints_and_models", "control_law_not_modeled", "ibr '$inv_id'")

        # The net active power of coils that share an isolated DC link.
        if _ibr_dc_kind(inv) === :isolated
            powers = [_evidence(get(_record(ph_res, t), "pg", nothing)) for (_, t) in phase_keys]
            lo, hi = try
                link = _ibr_dc_mode(inv)
                link.p_min, link.p_max
            catch err
                err isa MethodError || rethrow()
                NaN, NaN
            end
            if isempty(powers) || any(isnan, powers) || isnan(lo) || isnan(hi)
                skip("declared_bounds_and_ratings", any(isnan, (lo, hi)) ? "unusable_limit" :
                     "missing_device_current_or_power", "ibr '$inv_id' DC link")
            else
                # One absolute floor per coil: the bound is on their sum.
                net_power = sum(powers)
                if first(_bound_status(net_power, lo, hi; abs_floor=length(powers) * power_floor))
                    n_inv_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.IBR_VIOLATION", :solution, :ibr, inv_id,
                        "IBR '$inv_id': the net active power of its coils, $(_fmt_mw(net_power)), " *
                        "violates its DC-link range [$(_fmt_mw(lo)), $(_fmt_mw(hi))].",
                        Dict{String,Any}("ibr"=>inv_id, "field"=>"p_dc", "value"=>net_power,
                                         "lo"=>lo, "hi"=>hi)))
                end
            end
        end

        for (idx, t_ph) in phase_keys
            tvals = get(ph_res, t_ph, nothing)
            tvals isa Dict || continue
            pg = get(tvals, "pg", NaN); qg = get(tvals, "qg", NaN)
            isfinite(pg) && isfinite(qg) || continue

            # P bounds. Lower bound is always the box `p_min`. The upper bound is
            # the available-power box `p_max`, tightened by the volt_watt
            # curtailment cap `p_base·f^VW(|U|)` when a volt_watt profile governs
            # this IBR — i.e. hi = min(p_max, cap), mirroring the OPF.
            lo = idx <= length(p_min_arr) ? p_min_arr[idx] : nothing
            hi = idx <= length(p_max_arr) ? p_max_arr[idx] : nothing
            vw = _volt_watt_cap(inv, cp, topo,
                                    idx, t_ph, t_res, smax_arr, p_max_arr, n_phase;
                                    evidence=true, neutral_labels=device_labels)
            # A declared Volt-watt law whose cap cannot be evaluated: its limit
            # on the output was not checked.
            vw === nothing && cp isa Dict && get(cp, "volt_watt", nothing) !== nothing &&
                skip("declared_bounds_and_ratings", "volt_watt_cap_unavailable", "ibr '$inv_id' coil '$t_ph'")
            if vw !== nothing
                hi = hi === nothing ? vw.cap : min(hi, vw.cap)
                row = get(get(get(result,"modeled_volt_watt",Dict()),inv_id,Dict()),string(idx),nothing)
                cap = _modeled_volt_watt_cap(row, vw.voltage)
                exact_viol, _ = _bound_status(Float64(pg), nothing, vw.cap; abs_floor=power_floor)
                modeled_viol = cap === nothing ? nothing :
                    first(_bound_status(Float64(pg),nothing,cap;abs_floor=power_floor))
                detail = Dict{String,Any}("ibr"=>inv_id,"terminal"=>t_ph,
                    "voltage_V"=>vw.voltage,"output_W"=>pg,"exact_cap_W"=>vw.cap,
                    "exact_excess_W"=>max(0.,pg-vw.cap), "exact_profile_compliance"=>exact_viol ? "failed" : "passed",
                    "modeled_cap_W"=>cap, "modeled_excess_W"=>cap===nothing ? nothing : max(0.,pg-cap),
                    "modeled_cap_feasibility"=>cap===nothing ? "indeterminate" : modeled_viol ? "failed" : "passed",
                    "approximation_error_W"=>cap===nothing ? nothing : cap-vw.cap,
                    "epsilon_V"=>row isa AbstractDict ? get(row,"epsilon_V",nothing) : nothing,
                    "mode"=>row isa AbstractDict ? get(row,"mode",nothing) : nothing)
                push!(out["controller_compliance"],detail)
                push!(findings,Finding(INFO,"I.SOL.CONTROLLER_COMPLIANCE",:solution,:ibr,inv_id,
                    "Exact Volt-watt profile compliance and declared modeled-cap feasibility are assessed separately.",detail))
                if modeled_viol === true
                    n_inv_viol += 1
                    push!(findings,Finding(ERROR,"E.SOL.IBR_VIOLATION",:solution,:ibr,inv_id,
                        "IBR output exceeds its declared modeled Volt-watt cap.",
                        merge(detail,Dict("field"=>"modeled_volt_watt_cap"))))
                end
            end
            if vv_rules !== nothing && vv_rules.ranges !== nothing
                modeled_cap = vw === nothing ? nothing : _modeled_volt_watt_cap(
                    get(get(get(result, "modeled_volt_watt", Dict()), inv_id, Dict()),
                        string(idx), nothing), vw.voltage)
                # Under the convex-hull encoding the laws are relaxed: the
                # solution reports them in `droop_relaxation`, and a gap to the
                # autonomous value measures the relaxation, not the dispatch.
                relaxed = haskey(get(get(result, "droop_relaxation", Dict()), inv_id, Dict()),
                                 string(idx))
                _reactive_priority_evidence!(out, findings, inv, inv_id, idx, t_ph, topo,
                    t_res, Float64(pg), Float64(qg), vv_rules, vw, modeled_cap,
                    device_labels, power_floor; relaxed=relaxed)
            end
            if lo !== nothing || hi !== nothing
                viol, act = _bound_status(pg, lo, hi; abs_floor=power_floor)
                if viol
                    n_inv_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.IBR_VIOLATION", :solution, :ibr, inv_id,
                        "IBR '$inv_id' phase '$t_ph': pg=$(_fmt_mw(pg)) violates " *
                        "[$(lo === nothing ? "−∞" : _fmt_mw(lo)), " *
                        "$(hi === nothing ? "+∞" : _fmt_mw(hi))].",
                        Dict{String,Any}("ibr"=>inv_id,"terminal"=>t_ph,
                                         "field"=>"pg","value"=>pg,"lo"=>lo,"hi"=>hi)))
                elseif act
                    n_inv_active += 1
                    push!(findings, Finding(INFO, "I.SOL.IBR_ACTIVE", :solution, :ibr, inv_id,
                        "IBR '$inv_id' phase '$t_ph': pg=$(_fmt_mw(pg)) is within $(margin(pg, lo, hi, "W")) of its P bound.",
                        Dict{String,Any}("active_fraction"=>active_frac,"ibr"=>inv_id,"terminal"=>t_ph,"pg"=>pg,"lo"=>lo,"hi"=>hi)))
                end
            end

            # Declared Q capability applies independently of the control law.
            # Separate codes retain the documented P-only near-active code.
            qlo = idx <= length(q_min_arr) ? q_min_arr[idx] : nothing
            qhi = idx <= length(q_max_arr) ? q_max_arr[idx] : nothing
            if qlo !== nothing || qhi !== nothing
                viol, act = _bound_status(qg, qlo, qhi; abs_floor=power_floor)
                detail = Dict{String,Any}("ibr"=>inv_id, "terminal"=>t_ph,
                    "index"=>idx, "topology"=>topo, "field"=>"qg", "units"=>"var",
                    "value"=>qg, "lo"=>qlo, "hi"=>qhi)
                if viol
                    n_inv_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.IBR_Q_VIOLATION",
                        :solution, :ibr, inv_id,
                        "IBR '$inv_id' output '$t_ph' violates its declared reactive-power bounds.",
                        detail))
                elseif act
                    n_inv_active += 1
                    detail["active_fraction"] = active_frac
                    push!(findings, Finding(INFO, "I.SOL.IBR_Q_ACTIVE",
                        :solution, :ibr, inv_id,
                        "IBR '$inv_id' output '$t_ph' is near a declared reactive-power bound.",
                        detail))
                end
            end

            # s_max circle
            if idx <= length(smax_arr)
                sm = smax_arr[idx]
                apparent = hypot(pg, qg)
                if apparent > sm + apparent_tol(sm)
                    n_inv_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.IBR_VIOLATION", :solution, :ibr, inv_id,
                        "IBR '$inv_id' phase '$t_ph': |S|=$(_fmt_va(apparent)) " *
                        "exceeds s_max=$(_fmt_va(sm)) (apparent-power circle violated).",
                        Dict{String,Any}("ibr"=>inv_id,"terminal"=>t_ph,
                                         "pg"=>pg,"qg"=>qg,"sm"=>apparent,"s_max"=>sm,
                                         "tolerance_VA"=>apparent_tol(sm), "excess_VA"=>apparent-sm)))
                end
            end

            # Current-magnitude limit (optional): |I| = √(cri²+cii²) ≤ i_max[k].
            # A SINGLE_PHASE unit has one current through both conductors, so
            # the tighter of its (≤2) entries governs, as in the engine.
            im_lim = topo == "SINGLE_PHASE" ?
                     (isempty(imax_arr) ? nothing : minimum(imax_arr)) :
                     (idx <= length(imax_arr) ? imax_arr[idx] : nothing)
            if im_lim !== nothing
                cri = get(tvals, "cri", NaN); cii = get(tvals, "cii", NaN)
                isfinite(cri) && isfinite(cii) || !isfinite(im_lim) || skip(
                    "declared_bounds_and_ratings", "missing_device_current", "ibr '$inv_id' coil '$t_ph' i_max")
                if isfinite(cri) && isfinite(cii)
                    im   = im_lim
                    imag = sqrt(cri^2 + cii^2)
                    # Same per-unit convergence-slack tolerance as the box bounds
                    # (viol_tol); see the generator i_max check above.
                    if imag > im + viol_tol(im)
                        n_inv_viol += 1
                        push!(findings, Finding(ERROR, "E.SOL.IBR_VIOLATION", :solution, :ibr, inv_id,
                            "IBR '$inv_id' phase '$t_ph': |I|=$(round(imag; digits=3)) A " *
                            "exceeds i_max=$(round(im; digits=3)) A (current limit violated).",
                            Dict{String,Any}("ibr"=>inv_id,"terminal"=>t_ph,
                                             "cri"=>cri,"cii"=>cii,"i_mag"=>imag,"i_max"=>im)))
                    end
                end
            end

            # The Volt-var law, an equality like the constant power factor.
            if declares_volt_var
                row = vv_rules === nothing ? nothing :
                    let spec = vv_rules.rules.volt_var, base = _ibr_droop_base(:VAR_MAX, idx,
                            smax_arr, p_max_arr, vv_rules.rules.p_avail_per)
                        _volt_var_compliance(result, inv, inv_id, spec, base, topo, idx, t_ph,
                            t_res, Float64(qg), device_labels,
                            max(pf_resid_tol * abs(base), power_floor))
                    end
                if row === nothing
                    skip("load_setpoints_and_models", "volt_var_law_unavailable",
                         "ibr '$inv_id' coil '$t_ph'")
                else
                    push!(out["volt_var_compliance"], row)
                    row["status"] == "failed" && push!(findings, Finding(ERROR,
                        "E.SOL.IBR_VOLT_VAR_DEVIATION", :solution, :ibr, inv_id,
                        "IBR '$inv_id' phase '$t_ph': qg = $(round(qg; digits=2)) var is " *
                        "$(round(abs(row["deviation_var"]); digits=2)) var off its " *
                        "$(row["law"]) Volt-var curve at " *
                        "$(round(row["monitored_voltage_V"]; digits=2)) V.", row))
                end
            end

            # Bounded constant-PF residual; scale the tolerance as well to
            # preserve the existing Q-equivalent relative acceptance threshold.
            if pf_sine !== nothing
                s_ref = idx <= length(smax_arr) ? smax_arr[idx] : max(abs(pg), abs(qg), 1.0)
                resid = abs(pf_val * qg + pf_sine * pg) / max(s_ref, 1e-6)
                if resid > pf_resid_tol * abs(pf_val)
                    push!(findings, Finding(ERROR, "E.SOL.IBR_PF_DEVIATION", :solution, :ibr, inv_id,
                        "IBR '$inv_id' phase '$t_ph': constant-PF residual " *
                        "$(round(resid*100; digits=3)) % of s_max — solver may not have " *
                        "enforced the PF coupling tightly (pf=$(round(pf_val; digits=4))).",
                        Dict{String,Any}("ibr"=>inv_id,"terminal"=>t_ph,
                                         "pg"=>pg,"qg"=>qg,"pf"=>pf_val,"residual"=>resid,
                                         "residual_definition"=>"abs(pf*Q + sqrt(1-pf^2)*P)/max(s_ref,1e-6)",
                                         "residual_tolerance"=>pf_resid_tol*abs(pf_val))))
                end
            end
        end

        # Neutral-conductor limit of a FOUR_LEG unit: when i_max carries one
        # entry beyond the phases, it bounds the return current |Σ_k J_k|
        # (mirrors the engine's neutral limit).
        if topo == "FOUR_LEG"
            np_inv = _neutral_pos(tm, device_labels)
            n_ph   = length(phase_keys)
            if np_inv !== nothing && n_ph >= 1 && length(imax_arr) == n_ph + 1
                im   = imax_arr[n_ph + 1]
                imag = _neutral_return_current(ph_res, last.(phase_keys), "cri", "cii")
                if imag !== nothing && imag > im + viol_tol(im)
                    n_inv_viol += 1
                    push!(findings, Finding(ERROR, "E.SOL.IBR_VIOLATION", :solution, :ibr, inv_id,
                        "IBR '$inv_id' neutral '$(tm[np_inv])': |I|=$(round(imag; digits=3)) A " *
                        "exceeds i_max=$(round(im; digits=3)) A (neutral current limit violated).",
                        Dict{String,Any}("ibr"=>inv_id,"terminal"=>tm[np_inv],
                                         "field"=>"neutral_current","i_mag"=>imag,"i_max"=>im)))
                end
            end
        end
    end
    out["n_inv_violations"] = n_inv_viol
    out["n_inv_active"]     = n_inv_active

    # ── Load constraint residuals ─────────────────────────────────────────────
    # Active and reactive residuals share the limits of `_power_limits` per coil,
    # scaled by the apparent power the residual is measured from. An infinite
    # reference would make them infinite too, so a residual that is not finite
    # always exceeds them.
    load_limits(p, q) = _power_limits(tolerances, tolerances["load_residual_rtol"], hypot(p, q))
    exceeds(err, tol) = !isfinite(err) || err > tol
    tol_text(tol) = isfinite(tol) ? "above the tolerance of $(round(tol; sigdigits=3)) W / var" :
                                    "which no result can meet because the required power is not finite"
    n_load_resid       = 0
    n_load_model_resid = 0
    vd_p_nom_total = 0.0;  vd_p_real_total = 0.0
    vd_q_nom_total = 0.0;  vd_q_real_total = 0.0
    n_vd_subloads  = 0

    for (lid, load) in get(net, "load", Dict())
        load isa Dict || continue
        model = get(load, "model", "constant_power")
        p_nom = _load_setpoints(load, "p_nom")
        q_nom = _load_setpoints(load, "q_nom")
        ph_res = get(get(result, "load", Dict()), lid, nothing)
        unassessed_load(reason, coil="") = skip("load_setpoints_and_models", reason,
            "load '$lid'" * (isempty(coil) ? "" : " coil '$coil'"))
        bus = get(load, "bus", "")
        tm  = Vector{String}(get(load, "terminal_map", String[]))
        cfg = get(load, "configuration", "WYE")
        # Coils as the engine builds them (`_delta_load_coils`): a two-terminal
        # DELTA or SINGLE_PHASE load is one coil across its two terminals; a
        # three-terminal DELTA load has coil k from terminal k to terminal k+1,
        # cyclically. Results are keyed by each coil's first terminal.
        two_terminal = length(tm) == 2 && cfg in ("DELTA", "SINGLE_PHASE")
        ph_pos    = two_terminal ? [1] : cfg == "DELTA" ? collect(eachindex(tm)) :
                    _phase_positions(tm, device_labels)
        n_pos_idx = two_terminal ? (cfg == "SINGLE_PHASE" ? 2 : nothing) :
                    cfg == "DELTA" ? nothing : _neutral_pos(tm, device_labels)
        t_n       = n_pos_idx !== nothing ? tm[n_pos_idx] : nothing
        # Setpoint entries no coil of the load reads.
        max(length(p_nom), length(q_nom)) > length(ph_pos) && unassessed_load("unmatched_load_setpoint")
        ph_res isa Dict || (unassessed_load("missing_device_current_or_power"); continue)

        for (idx, ph) in enumerate(ph_pos)
            t_ph = tm[ph]
            # Second terminal of this coil: the next terminal (line to line)
            # for DELTA, the neutral (or ground when absent) otherwise.
            t_ref = cfg == "DELTA" ? tm[mod1(ph + 1, length(tm))] : t_n
            lvals = get(ph_res, t_ph, nothing)
            # The engine builds no coil beyond the setpoint entries, so a coil
            # without either is not a row.
            lvals === nothing && idx > max(length(p_nom), length(q_nom)) && continue
            pd = _evidence(get(_record(ph_res, t_ph), "pd", nothing))
            qd = _evidence(get(_record(ph_res, t_ph), "qd", nothing))
            isfinite(pd) && isfinite(qd) ||
                (unassessed_load("missing_device_current_or_power", t_ph); continue)
            p_ref = idx <= length(p_nom) ? p_nom[idx] : 0.0
            q_ref = idx <= length(q_nom) ? q_nom[idx] : 0.0

            if model == "constant_power"
                # Residual from nominal: should be near-zero for a tight solve.
                p_err = abs(pd - p_ref); q_err = abs(qd - q_ref)
                if isnan(p_err) || isnan(q_err)        # the setpoint is not a number
                    unassessed_load("load_model_not_evaluated", t_ph); continue
                end
                pass_tol, resid_tol = load_limits(p_ref, q_ref)
                if exceeds(p_err, resid_tol) || exceeds(q_err, resid_tol)
                    n_load_resid += 1
                    push!(findings, Finding(ERROR, "E.SOL.LOAD_RESIDUAL",
                        :solution, :load, lid,
                        "Load '$lid' phase '$t_ph': constant-power residual " *
                        "|Δp|=$(round(p_err; digits=2)) W, " *
                        "|Δq|=$(round(q_err; digits=2)) var, $(tol_text(resid_tol)) — " *
                        "solver may not have converged tightly.",
                        Dict{String,Any}("load"=>lid,"terminal"=>t_ph,
                                         "p_err"=>p_err,"q_err"=>q_err,"tolerance"=>resid_tol,
                                         "p_nom"=>p_ref,"q_nom"=>q_ref)))
                elseif max(p_err, q_err) > pass_tol
                    unassessed_load("power_not_resolved", t_ph)
                end
            else
                # Voltage-dependent load: pd ≠ p_nom is expected.
                # Check model self-consistency: pd should equal p_nom·f(W/Vnom²).
                # Reconstruct W from solved bus voltages.
                b_res = _record(bus_res, bus)
                # Read both coil endpoints as evidence: a missing, null or
                # non-numeric value makes this coil indeterminate (skipped; the
                # incomplete-result check reports it), never an error. A
                # neutral absent from the result reads as ground, as before;
                # a delta endpoint has no such default.
                rec_ph = _record(b_res, t_ph)
                vr_ph = _evidence(get(rec_ph, "vr", nothing))
                vi_ph = _evidence(get(rec_ph, "vi", nothing))
                rec_n = t_ref !== nothing ? _record(b_res, t_ref) : Dict{String,Any}()
                ref_default = cfg == "DELTA" ? nothing : 0.0
                vr_n  = t_ref !== nothing ? _evidence(get(rec_n, "vr", ref_default)) : 0.0
                vi_n  = t_ref !== nothing ? _evidence(get(rec_n, "vi", ref_default)) : 0.0
                isfinite(vr_ph) && isfinite(vi_ph) && isfinite(vr_n) && isfinite(vi_n) ||
                    (unassessed_load("missing_voltage", t_ph); continue)
                dvr = vr_ph - vr_n; dvi = vi_ph - vi_n
                # JSON may restore exact phasors as integers. Work in physical
                # floating-point coordinates before squaring (also avoids
                # integer overflow), as _load_model_power expects.
                W = Float64(dvr)^2 + Float64(dvi)^2

                Vnom = let vv = get(load, "v_nom", nothing)
                    vv === nothing ? nothing :
                    (vv isa AbstractVector ?
                        _evidence(isempty(vv) ? nothing : vv[min(idx, length(vv))]) :
                        _evidence(vv))
                end
                Vnom === nothing && (unassessed_load("missing_load_nominal_voltage", t_ph); continue)

                pd_model = _load_model_power(load, "p", idx, p_ref, W, Vnom)
                qd_model = _load_model_power(load, "q", idx, q_ref, W, Vnom)
                if pd_model === nothing || qd_model === nothing || isnan(pd_model) || isnan(qd_model)
                    unassessed_load("load_model_not_evaluated", t_ph); continue
                end

                p_err = abs(pd - pd_model); q_err = abs(qd - qd_model)
                pass_tol, resid_tol = load_limits(pd_model, qd_model)
                if exceeds(p_err, resid_tol) || exceeds(q_err, resid_tol)
                    n_load_model_resid += 1
                    push!(findings, Finding(ERROR, "E.SOL.LOAD_MODEL_RESIDUAL",
                        :solution, :load, lid,
                        "Load '$lid' phase '$t_ph' (model=$model): realized power " *
                        "$(round(pd; digits=2)) W, $(round(qd; digits=2)) var deviates from the model's " *
                        "$(round(pd_model; digits=2)) W, $(round(qd_model; digits=2)) var at the solved voltage " *
                        "(|ΔV|=$(round(sqrt(W); digits=2)) V, Vnom=$(round(Vnom; digits=1)) V) by " *
                        "|Δp|=$(round(p_err; digits=2)) W, |Δq|=$(round(q_err; digits=2)) var, " *
                        "$(tol_text(resid_tol)). " *
                        "The load model constraint may not be satisfied.",
                        Dict{String,Any}("load"=>lid,"terminal"=>t_ph,
                                         "pd"=>pd,"qd"=>qd,
                                         "pd_model"=>pd_model,"qd_model"=>qd_model,
                                         "tolerance"=>resid_tol,
                                         "p_nom"=>p_ref,"q_nom"=>q_ref,
                                         "W"=>W,"v_nom"=>Vnom)))
                elseif max(p_err, q_err) > pass_tol
                    unassessed_load("power_not_resolved", t_ph)
                end

                # Accumulate for VD summary.
                vd_p_nom_total  += p_ref;  vd_p_real_total += pd
                vd_q_nom_total  += q_ref;  vd_q_real_total += qd
                n_vd_subloads   += 1
            end
        end
    end
    out["n_load_residuals"]       = n_load_resid
    out["n_load_model_residuals"] = n_load_model_resid

    # ── Voltage-dependent load summary ────────────────────────────────────────
    if n_vd_subloads > 0
        p_shift = vd_p_real_total - vd_p_nom_total
        q_shift = vd_q_real_total - vd_q_nom_total
        out["vd_p_nom_total"]  = vd_p_nom_total
        out["vd_p_real_total"] = vd_p_real_total
        out["vd_q_nom_total"]  = vd_q_nom_total
        out["vd_q_real_total"] = vd_q_real_total
        push!(findings, Finding(INFO, "I.SOL.LOAD_VD_SUMMARY", :solution, :network, nothing,
            "Voltage-dependent loads ($n_vd_subloads sub-load(s)): " *
            "realized P=$(round(vd_p_real_total/1e3; digits=3)) kW vs nominal " *
            "$(round(vd_p_nom_total/1e3; digits=3)) kW " *
            "($(round(p_shift/1e3; digits=3)) kW shift); " *
            "Q=$(round(vd_q_real_total/1e3; digits=3)) kvar vs nominal " *
            "$(round(vd_q_nom_total/1e3; digits=3)) kvar.",
            Dict{String,Any}(
                "n_vd_subloads"    => n_vd_subloads,
                "p_nom_total_W"    => vd_p_nom_total,
                "p_real_total_W"   => vd_p_real_total,
                "q_nom_total_var"  => vd_q_nom_total,
                "q_real_total_var" => vd_q_real_total)))
    end

    # ── Network-wide power balance ─────────────────────────────────────────────
    # Σ inj (generators + IBRs + voltage source) − Σ load − Σ element loss ≈ 0,
    # checked for BOTH active and reactive power. All injection sources must be
    # counted: omitting IBRs or the slack makes the balance spuriously fail
    # whenever DERs dispatch or the slack imports/exports.
    #
    # Element losses come from the exact terminal-power identity computed by the
    # solver (result["losses"] = Σ over lines+transformers of S_from + S_to). This
    # replaces the former R·|I|² approximation, which ignored transformers, mutual
    # resistance, shunt-G loss, and all reactive losses, and double-counted the
    # π-shunt current inside cm_fr.
    _sum_injection(block, field) = sum(get(vals, field, 0.0)
                 for (_, ph_dict) in get(result, block, Dict())
                 for (_, vals)    in ph_dict
                 if vals isa Dict; init=0.0)

    # Custom injections from a `solution_hook!` device (e.g. a battery/EV added
    # via `model_hook!`). The hook, which alone knows its device's net terminal
    # power, opts into the balance by writing SI totals to `result["custom_injection"]`
    # = Dict("p"=>…, "q"=>…) (generator sign: positive = into the network). Absent
    # this key the balance is unchanged; present, the hook device is counted so a
    # correct solve no longer trips a spurious E.SOL.POWER_BALANCE.
    custom_inj = get(result, "custom_injection", nothing)
    p_custom = custom_inj isa Dict ? Float64(get(custom_inj, "p", 0.0)) : 0.0
    q_custom = custom_inj isa Dict ? Float64(get(custom_inj, "q", 0.0)) : 0.0

    p_gen = _sum_injection("generator", "pg") +
            _sum_injection("ibr",  "pg") +
            _sum_injection("voltage_source", "ps") +
            p_custom
    q_gen = _sum_injection("generator", "qg") +
            _sum_injection("ibr",  "qg") +
            _sum_injection("voltage_source", "qs") +
            q_custom
    p_load = sum(get(lvals, "pd", 0.0)
                 for (_, ph_dict) in get(result, "load", Dict())
                 for (_, lvals)   in ph_dict
                 if lvals isa Dict; init=0.0)
    q_load = sum(get(lvals, "qd", 0.0)
                 for (_, ph_dict) in get(result, "load", Dict())
                 for (_, lvals)   in ph_dict
                 if lvals isa Dict; init=0.0)

    losses = get(result, "losses", Dict())
    p_loss = losses isa Dict ? Float64(get(losses, "p_loss", 0.0)) : 0.0
    q_loss = losses isa Dict ? Float64(get(losses, "q_loss", 0.0)) : 0.0
    # `losses.p_loss` is the loss of the WHOLE network, DC conductors included.
    # The balance below is the AC-network balance: every term in it is an
    # AC-side quantity, and a converter enters through its AC injection, which
    # already nets out whatever its DC side dissipates. The DC-branch share
    # must therefore be taken back out, or it would be counted twice and every
    # network with a lossy DC branch would report a spurious imbalance.
    #
    # The share is DERIVED, not read from the result: for each DC branch in the
    # case, Σ_k (v_from,k − v_to,k)·i_k from the solved DC voltages and
    # currents. A reported `losses.p_loss_dc` is only cross-checked against it,
    # so a result cannot adjust its own balance by declaring a DC loss, least
    # of all on a case with no DC branch.
    p_loss_dc, dc_residuals, dc_unusable = _derived_dc_branch_loss(net, result)
    foreach(where -> skip("dc_network", "unusable_dc_resistance", where), dc_unusable)
    for (id, k, drop, expected) in dc_residuals
        push!(findings, Finding(ERROR, "E.SOL.DC_OHM_RESIDUAL", :solution, :dc_branch, id,
            "dc_branch '$id' conductor $k: reported voltage drop " *
            "$(round(drop; digits=3)) V does not match r·i = " *
            "$(round(expected; digits=3)) V for the case resistance and the reported current.",
            Dict{String,Any}("conductor"=>k,
                             "reported_drop_V"=>drop, "expected_drop_V"=>expected)))
    end
    reported_dc = losses isa Dict ? get(losses, "p_loss_dc", nothing) : nothing
    # Without complete DC evidence the DC share is unknown, and with it the AC
    # balance: an omitted branch current is not a zero contribution. The
    # missing fields already make the verification indeterminate; the checks
    # that depend on the share are then not assessed rather than failed on a
    # guess.
    dc_evidence_complete = !any(startswith(m, "dc_bus.") || startswith(m, "dc_branch.")
                                for m in missing) && isempty(dc_unusable)
    if dc_evidence_complete && reported_dc isa Real &&
            abs(Float64(reported_dc) - p_loss_dc) > max(0.01 * abs(p_loss_dc), 1.0)
        push!(findings, Finding(ERROR, "E.SOL.DC_LOSS_SHARE_MISMATCH", :solution, :network, nothing,
            "Reported DC-branch loss share losses.p_loss_dc = " *
            "$(round(Float64(reported_dc); digits=2)) W does not match the " *
            "$(round(p_loss_dc; digits=2)) W recomputed from the DC branches of the case.",
            Dict{String,Any}("reported_p_loss_dc"=>Float64(reported_dc),
                             "derived_p_loss_dc"=>p_loss_dc)))
    end
    p_loss_ac = p_loss - p_loss_dc

    # Standalone shunt and capacitor elements are neither injections nor branch
    # losses, so they must be counted explicitly: a shunt absorbs (P,Q) from its
    # bus (computed from its admittance and the solved voltages), and a capacitor
    # delivers reactive power (result "q", SI var). Omitting them makes the
    # balance spuriously fail on any network with material shunt/capacitor power.
    bus_res_all = get(result, "bus", Dict())
    p_shunt = 0.0; q_shunt = 0.0
    core_owners = _core_shunt_owners(net)
    for (id, sh) in get(net, "shunt", Dict())
        sh isa Dict || continue
        haskey(core_owners, string(id)) && continue
        bid = string(get(sh, "bus", ""))
        bus = _record(buses, bid)
        P, Q, unknown = _shunt_power_into(sh, _record(bus_res_all, bid),
            string.(get(bus, "perfectly_grounded_terminals", String[])))
        p_shunt += P; q_shunt += Q
        declared = string.(get(bus, "terminal_names", String[]))
        for t in unknown
            skip("aggregate_power_balance", t in declared ? "missing_voltage" : "undeclared_terminal",
                 "shunt '$id' terminal '$t'")
        end
    end
    # NaN when the voltage at some shunt is unknown: neither balance is assessed.
    shunts_known = !isnan(p_shunt) && !isnan(q_shunt)
    q_cap = sum(Float64(get(cvals, "q", 0.0))
                for (_, cvals) in get(result, "capacitor", Dict())
                if cvals isa Dict; init=0.0)
    out["p_shunt"] = p_shunt
    out["q_shunt"] = q_shunt
    out["q_capacitor"] = q_cap

    balance_err   = abs(p_gen - p_load - p_shunt - p_loss_ac)
    q_balance_err = abs(q_gen + q_cap - q_load - q_shunt - q_loss)
    bal_rtol = tolerances["power_balance_rtol"]; bal_abs = tolerances["power_balance_abs"]
    balance_tol   = max(bal_rtol * abs(p_load), bal_abs)
    # Reactive flows can be near zero while loads are unity-PF; floor on |q_load|
    # plus a small share of |q_gen| keeps the relative test meaningful.
    q_balance_tol = max(bal_rtol * abs(q_load), bal_rtol * abs(q_gen), bal_abs)
    out["p_gen"]             = p_gen
    out["q_gen"]             = q_gen
    out["p_custom_injection"] = p_custom
    out["q_custom_injection"] = q_custom
    out["p_load"]            = p_load
    out["q_load"]            = q_load
    out["p_loss"]            = p_loss
    out["p_loss_dc"]         = p_loss_dc
    out["q_loss"]            = q_loss
    # Not assessed means not reported: with DC evidence missing the residual
    # would be the omitted DC loss, not an imbalance.
    # Likewise a missing injection, load or loss total would be read as zero
    # and reported as an imbalance; the balance is then not assessed.
    terms_complete = !any(m -> any(startswith(m, f * ".") for f in
        ("load", "generator", "ibr", "voltage_source", "capacitor", "losses")), missing)
    not_supplied = get(result, "_derived_not_supplied", String[])
    terms_complete = terms_complete && isempty(not_supplied) && shunts_known
    balance_assessed = dc_evidence_complete && terms_complete
    out["power_balance_err"]  = balance_assessed ? balance_err : NaN
    out["power_balance_tolerance"] = balance_tol
    out["q_power_balance_tolerance"] = q_balance_tol
    out["q_power_balance_err"] = terms_complete ? q_balance_err : NaN

    out["power_balance_assessed"] = balance_assessed
    out["derived_not_supplied"] = collect(String, not_supplied)
    out["derived_from_primal"] = collect(String, get(result, "_derived_from_primal", String[]))
    if (balance_assessed && isnan(balance_err)) || (terms_complete && isnan(q_balance_err))
        skip("aggregate_power_balance", "undefined_power_balance", "network")
    end
    if balance_assessed && balance_err > balance_tol
        push!(findings, Finding(ERROR, "E.SOL.POWER_BALANCE", :solution, :network, nothing,
            "Network active-power balance error: |pg − pd − p_shunt − p_loss| = " *
            "$(_fmt_mw(balance_err)), above the tolerance of $(_fmt_mw(balance_tol)). " *
            "pg=$(round(p_gen/1e3;digits=2)) kW, pd=$(round(p_load/1e3;digits=2)) kW, " *
            "p_shunt=$(round(p_shunt/1e3;digits=2)) kW, p_loss=$(round(p_loss/1e3;digits=2)) kW.",
            Dict{String,Any}("p_gen"=>p_gen,"p_load"=>p_load,"p_shunt"=>p_shunt,
                             "p_loss"=>p_loss,"balance_err"=>balance_err,
                             "tolerance_W"=>balance_tol)))
    end
    if terms_complete && q_balance_err > q_balance_tol
        push!(findings, Finding(ERROR, "E.SOL.POWER_BALANCE", :solution, :network, nothing,
            "Network reactive-power balance error: |qg + q_cap − qd − q_shunt − q_loss| = " *
            "$(_fmt_var(q_balance_err)), above the tolerance of $(_fmt_var(q_balance_tol)). " *
            "qg=$(round(q_gen/1e3;digits=2)) kvar, q_cap=$(round(q_cap/1e3;digits=2)) kvar, " *
            "qd=$(round(q_load/1e3;digits=2)) kvar, q_shunt=$(round(q_shunt/1e3;digits=2)) kvar, " *
            "q_loss=$(round(q_loss/1e3;digits=2)) kvar.",
            Dict{String,Any}("q_gen"=>q_gen,"q_cap"=>q_cap,"q_load"=>q_load,"q_shunt"=>q_shunt,
                             "q_loss"=>q_loss,"balance_err"=>q_balance_err,"flavour"=>"reactive",
                             "tolerance_var"=>q_balance_tol)))
    end

    # ── Initialization quality ────────────────────────────────────────────────
    # Only meaningful when the solver found a feasible point and the result
    # contains an "initialisation" block (written by solve_opf).
    init_res = get(result, "initialisation", nothing)
    if init_res isa Dict
        n_level_mismatch = 0
        n_large_error    = 0
        n_neutral_nonzero = 0
        level_mismatch_locs  = String[]
        large_error_locs     = String[]
        neutral_nonzero_locs = String[]

        for (bid, bus) in buses
            bus isa Dict || continue
            nt     = _neutral_terminal(bus)
            t_init = get(init_res, bid, nothing)
            t_init isa Dict || continue
            t_sol  = get(bus_res,  bid, nothing)
            t_sol  isa Dict || continue

            for (t, ivals) in t_init
                ivals isa Dict || continue
                vm_init = get(ivals, "vm_init", NaN)
                isfinite(vm_init) || continue

                # Non-zero neutral init — should always start at 0
                if t == nt && vm_init > 1e-6
                    n_neutral_nonzero += 1
                    push!(neutral_nonzero_locs, "$bid.$t (vm_init=$(_fmt_v(vm_init)))")
                    continue
                end
                t == nt && continue   # zero neutral — nothing further to check

                svals   = get(t_sol, t, nothing)
                svals isa Dict || continue
                vm_sol  = get(svals, "vm", NaN)
                isfinite(vm_sol) && vm_sol > 0 || continue

                ratio = vm_init / vm_sol
                if ratio > sol_cfg["init_ratio_max"] || ratio < 1 / sol_cfg["init_ratio_max"]
                    n_level_mismatch += 1
                    push!(level_mismatch_locs,
                          "$bid.$t (vm_init=$(_fmt_v(vm_init)), vm_sol=$(_fmt_v(vm_sol)))")
                elseif abs(vm_init - vm_sol) / vm_sol > sol_cfg["init_rel_error_max"]
                    n_large_error += 1
                    push!(large_error_locs,
                          "$bid.$t (vm_init=$(_fmt_v(vm_init)), vm_sol=$(_fmt_v(vm_sol)))")
                end
            end
        end

        out["n_init_level_mismatches"]  = n_level_mismatch
        out["n_init_large_errors"]      = n_large_error
        out["n_init_neutral_nonzero"]   = n_neutral_nonzero

        if n_level_mismatch > 0
            push!(findings, Finding(WARNING, "W.SOL.INIT_LEVEL_MISMATCH", :solution,
                :network, nothing,
                "$n_level_mismatch terminal(s) were initialized at a voltage more than " *
                "$(_fmt_num(sol_cfg["init_ratio_max"]))× away from the solved value — the initialization used the wrong " *
                "voltage level (source voltage applied to LV buses). Convergence to the " *
                "physical solution is not guaranteed; consider using per-unit mode or " *
                "level-aware initialization.",
                Dict{String,Any}("terminals" => level_mismatch_locs,
                                 "init_ratio_max" => sol_cfg["init_ratio_max"])))
        end
        if n_large_error > 0
            push!(findings, Finding(WARNING, "W.SOL.INIT_LARGE_ERROR", :solution,
                :network, nothing,
                "$n_large_error phase terminal(s) have an initialization error > $(_fmt_fraction(sol_cfg["init_rel_error_max"])) " *
                "of the solved voltage magnitude — the starting point was a poor " *
                "approximation, which may slow convergence or indicate a local minimum.",
                Dict{String,Any}("terminals" => large_error_locs,
                                 "init_rel_error_max" => sol_cfg["init_rel_error_max"])))
        end
        if n_neutral_nonzero > 0
            push!(findings, Finding(INFO, "I.SOL.INIT_NEUTRAL_NONZERO", :solution,
                :network, nothing,
                "$n_neutral_nonzero neutral terminal(s) were initialized with non-zero " *
                "voltage — neutral start values should be zero.",
                Dict{String,Any}("terminals" => neutral_nonzero_locs)))
        end
    end

    # ── Informational: binding summary ────────────────────────────────────────
    # IBR capability violations/active bounds were counted (n_inv_*) but left out
    # of the headline totals, under-reporting the true count.
    n_violations = n_volt_viol + n_therm_viol + n_gen_viol + n_inv_viol
    n_active     = n_volt_active + n_therm_active + n_gen_active + n_inv_active
    push!(findings, Finding(INFO, "I.SOL.BINDING_SUMMARY", :solution, :network, nothing,
        "Solution bound summary: $n_violations violation(s), $n_active active constraint(s). " *
        "Voltage: $(n_volt_viol)V / $(n_volt_active)A. " *
        "Thermal: $(n_therm_viol)V / $(n_therm_active)A. " *
        "Generator: $(n_gen_viol)V / $(n_gen_active)A. " *
        "IBR: $(n_inv_viol)V / $(n_inv_active)A.",
        Dict{String,Any}("n_volt_violations"=>n_volt_viol,"n_volt_active"=>n_volt_active,
                         "n_thermal_violations"=>n_therm_viol,"n_thermal_active"=>n_therm_active,
                         "n_gen_violations"=>n_gen_viol,"n_gen_active"=>n_gen_active,
                         "n_inv_violations"=>n_inv_viol,"n_inv_active"=>n_inv_active)))

    # ── Informational: loss fraction ──────────────────────────────────────────
    if p_load > 0
        loss_frac = p_loss / p_load
        out["loss_fraction"] = loss_frac
        if loss_frac > sol_cfg["loss_fraction_max"]
            push!(findings, Finding(INFO, "I.SOL.LOSS_FRACTION", :solution, :network, nothing,
                "Total losses are $(round(loss_frac*100; digits=1)) % of total load — " *
                "unusually high; verify impedance scaling and operating point.",
                Dict{String,Any}("loss_fraction"=>loss_frac,"p_loss"=>p_loss,"p_load"=>p_load)))
        end
    end

    # ── Negative active loss on passive branches ──────────────────────────────
    _check_negative_losses(net, result, findings, out)

    # ── Informational: neutral shift ──────────────────────────────────────────
    max_neutral_vm = 0.0
    max_neutral_bus = ""
    for (bid, bus) in buses
        bus isa Dict || continue
        bid in source_buses && continue
        nt = _neutral_terminal(bus)
        nt === nothing && continue
        t_res = get(bus_res, bid, nothing)
        t_res isa Dict || continue
        vm_n = get(get(t_res, nt, Dict()), "vm", 0.0)
        isfinite(vm_n) && vm_n > max_neutral_vm && (max_neutral_vm = vm_n; max_neutral_bus = bid)
    end
    out["max_neutral_shift_v"] = max_neutral_vm
    out["max_neutral_shift_bus"] = max_neutral_bus
    if max_neutral_vm > 0.0
        push!(findings, Finding(INFO, "I.SOL.NEUTRAL_SHIFT", :solution, :network, nothing,
            "Maximum neutral terminal voltage: $(_fmt_v(max_neutral_vm)) at bus " *
            "'$max_neutral_bus' — reflects the neutral shift under unbalanced loading.",
            Dict{String,Any}("max_neutral_vm"=>max_neutral_vm,"bus"=>max_neutral_bus)))
    end

    # ── Finite earth ties: voltage across, current through ───────────────────
    out["earth_ties"] = _check_earth_tie_solution!(findings, net, bus_res;
                                                   rise_max_v=sol_cfg["earth_voltage_rise_max_v"],
                                                   rise_max_fraction=sol_cfg["earth_voltage_rise_max_fraction"])

    # ── Imported OpenDSS loads outside the band of their law ─────────────────
    _check_dss_load_band!(findings, net, bus_res)

    # ── DC network post-solve checks ──────────────────────────────────────────
    _check_dc_solution(net, result, findings; skip)

    # ── Exact droop encoding: the solver's complementarity certificate ───────
    _check_complementarity(result, findings, out)

    # ── Objective size as the solver saw it ──────────────────────────────────
    _check_objective_scaling(result, findings, out)

    # ── Reported objective against the reported dispatch ─────────────────────
    out["objective_check"] = _check_reported_objective(net, result, findings; tolerances, skip)
    return
end

# Post-solve DC checks: signed line-to-ground voltages within their bounds,
# voltage-pair bounds and voltage-master setpoints met, the lossless converter
# coupling, and DC branch conductor currents and branch power within their
# limits.
function _check_dc_solution(net, result, findings; skip=Returns(nothing))
    dc_bus_res = _record(result, "dc_bus")
    for (b, dcbus) in get(net, "dc_bus", Dict())
        dcbus isa Dict || continue
        terms = string.(get(dcbus, "terminal_names", String[]))
        vmin  = _case_limits(dcbus, "v_dc_min")
        vmax  = _case_limits(dcbus, "v_dc_max")
        tres  = _record(dc_bus_res, b)
        for (k, t) in enumerate(terms)
            r = get(tres, t, nothing); r isa AbstractDict || continue
            v = _evidence(get(r, "v_dc", nothing)); isnan(v) && continue
            if k <= length(vmin) && v < vmin[k] - 1e-6
                push!(findings, Finding(ERROR, "E.SOL.DC_VOLT_VIOLATION", :solution,
                    :dc_bus, b,
                    "dc_bus '$b' terminal '$t': v_dc = $(round(v;digits=2)) V < " *
                    "v_dc_min = $(vmin[k]) V.", Dict{String,Any}("v_dc"=>v)))
            elseif k <= length(vmax) && v > vmax[k] + 1e-6
                push!(findings, Finding(ERROR, "E.SOL.DC_VOLT_VIOLATION", :solution,
                    :dc_bus, b,
                    "dc_bus '$b' terminal '$t': v_dc = $(round(v;digits=2)) V > " *
                    "v_dc_max = $(vmax[k]) V.", Dict{String,Any}("v_dc"=>v)))
            end
        end
    end

    # Voltage-PAIR bounds and voltage-master setpoints. A terminal can sit
    # inside its own [v_dc_min, v_dc_max] band while the difference between two
    # terminals is wrong, so these are checked on the difference itself, with
    # the orientation the OPF uses (`_dc_exact_pair_references`). An exact
    # bound (min == max) is the band of zero width.
    solved(key) = _evidence(get(_record(_record(dc_bus_res, key[1]), key[2]), "v_dc", nothing))
    pair_tol(x) = max(1e-6, 1e-6 * abs(x))
    function check_pair!(b, family, from, to, orient, lo, hi)
        d = orient * (solved(from) - solved(to))
        isnan(d) && return nothing
        lo = lo isa Real ? Float64(lo) : -Inf
        hi = hi isa Real ? Float64(hi) : Inf
        (d < lo - pair_tol(lo) || d > hi + pair_tol(hi)) || return nothing
        push!(findings, Finding(ERROR, "E.SOL.DC_VOLT_VIOLATION", :solution, :dc_bus, b,
            "dc_bus '$b': $(family) between '$(from[2])' and '$(to[2])' is " *
            "$(round(d; digits=3)) V, outside [$(lo), $(hi)] V" *
            (lo == hi ? " (an exact bound: the difference is stated outright)." : "."),
            Dict{String,Any}("family"=>family, "terminal_from"=>from[2],
                "terminal_to"=>to[2], "v_dc_difference"=>d, "min"=>lo, "max"=>hi,
                "exact"=>lo == hi)))
        return nothing
    end
    for (b, dcbus) in get(net, "dc_bus", Dict())
        dcbus isa Dict || continue
        b = String(b)
        pole = get(dcbus, "pole", nothing)
        role(t) = pole isa AbstractDict ? get(pole, t, "") : ""
        terms = _terminal_list(get(dcbus, "terminal_names", String[]))
        ret = _dc_return_terminal(dcbus)
        lo = get(dcbus, "vdc_ln_min", nothing); hi = get(dcbus, "vdc_ln_max", nothing)
        if (lo !== nothing || hi !== nothing) && ret !== nothing
            for t in terms
                t == ret && continue
                orient = role(t) == "POSITIVE" ? 1.0 : role(t) == "NEGATIVE" ? -1.0 : 0.0
                orient == 0.0 || check_pair!(b, "vdc_ln", (b, t), (b, ret), orient, lo, hi)
            end
        end
        lo = get(dcbus, "vdc_ll_min", nothing); hi = get(dcbus, "vdc_ll_max", nothing)
        if lo !== nothing || hi !== nothing
            pos = [t for t in terms if role(t) == "POSITIVE"]
            neg = [t for t in terms if role(t) == "NEGATIVE"]
            (isempty(pos) || isempty(neg)) ||
                check_pair!(b, "vdc_ll", (b, pos[1]), (b, neg[1]), 1.0, lo, hi)
        end
    end
    for (id, inv) in get(net, "ibr", Dict())
        (inv isa Dict && haskey(inv, "dc_bus") &&
         get(inv, "dc_control", "P") == "V") || continue
        b = _bus_id(inv["dc_bus"]); tm = _terminal_list(get(inv, "dc_terminal_map", String[]))
        isempty(tm) && continue
        v_set = let x = get(inv, "dc_v_set", nothing)
            _is_absent(x) ? _dc_v_nom_port(net, b, tm) : _evidence(x)
        end
        (v_set === nothing || isnan(v_set)) && (skip("dc_network", "missing_dc_setpoint", "ibr '$id' DC port"); continue)
        v_port = solved((b, tm[1])) - (length(tm) >= 2 ? solved((b, tm[2])) : 0.0)
        isnan(v_port) && (skip("dc_network", "missing_voltage", "ibr '$id' DC setpoint"); continue)
        abs(v_port - v_set) > pair_tol(v_set) || continue
        push!(findings, Finding(ERROR, "E.SOL.DC_VSET_RESIDUAL", :solution, :ibr, String(id),
            "ibr '$id' is a DC voltage master (dc_control = \"V\") with setpoint " *
            "$(v_set) V, but the reported port voltage on dc_bus '$b' is " *
            "$(round(v_port; digits=3)) V.",
            Dict{String,Any}("dc_bus"=>b, "v_set"=>v_set, "v_port"=>v_port,
                "residual"=>v_port - v_set)))
    end

    # Lossless converter coupling: the power a converter draws at its DC port,
    # port voltage (from the solved terminal voltages) times port current,
    # equals the active power its coils inject on the AC side. The port voltage
    # is taken from `dc_bus`, not from the converter's own `dc_port.v_dc`, so a
    # result cannot satisfy the check by restating its own product.
    ibr_res = _record(result, "ibr")
    for (id, inv) in get(net, "ibr", Dict())
        (inv isa Dict && haskey(inv, "dc_bus")) || continue
        b = _bus_id(inv["dc_bus"]); tm = _terminal_list(get(inv, "dc_terminal_map", String[]))
        isempty(tm) && continue
        res = _record(ibr_res, String(id))
        i_dc = _evidence(get(_record(res, "dc_port"), "i_dc", nothing))
        v_port = solved((b, tm[1])) - (length(tm) >= 2 ? solved((b, tm[2])) : 0.0)
        v_stated = _evidence(get(_record(res, "dc_port"), "v_dc", nothing))
        abs(v_stated - v_port) > pair_tol(v_port) && push!(findings, Finding(ERROR,
            "E.SOL.DC_CONVERTER_BALANCE", :solution, :ibr, String(id),
            "ibr '$id' reports a DC port voltage of $(round(v_stated; digits=3)) V, but the " *
            "terminals of dc_bus '$b' it connects to are $(round(v_port; digits=3)) V apart.",
            Dict{String,Any}("dc_bus"=>b, "v_port"=>v_port, "reported_v_dc"=>v_stated,
                "residual"=>v_stated - v_port)))
        coils = [_evidence(get(v, "pg", nothing)) for (k, v) in res
                 if k != "dc_port" && v isa AbstractDict && haskey(v, "pg")]
        gap = isnan(v_port) ? "missing_voltage" : isnan(i_dc) ? "missing_dc_port_current" :
              isempty(coils) || any(isnan, coils) ? "missing_device_current_or_power" : nothing
        gap === nothing || (skip("dc_network", gap, "ibr '$id' converter balance"); continue)
        p_dc = v_port * i_dc; p_ac = sum(coils)
        residual = p_dc - p_ac
        abs(residual) > max(1.0, 1e-3 * max(abs(p_dc), abs(p_ac))) || continue
        push!(findings, Finding(ERROR, "E.SOL.DC_CONVERTER_BALANCE", :solution, :ibr, String(id),
            "ibr '$id': the power drawn at its DC port on dc_bus '$b', " *
            "$(round(p_dc; digits=2)) W, does not equal the active power of its " *
            "AC coils, $(round(p_ac; digits=2)) W (the converter is lossless).",
            Dict{String,Any}("dc_bus"=>b, "v_port"=>v_port, "i_dc"=>i_dc,
                "p_dc"=>p_dc, "p_ac"=>p_ac, "residual"=>residual)))
    end

    dc_br_res = _record(result, "dc_branch")
    for (id, br) in get(net, "dc_branch", Dict())
        br isa Dict || continue
        cres = _record(dc_br_res, id)
        # Branch power limit, as the OPF stamps it: the first conductor's
        # current times its from-end voltage to earth.
        pmax = get(br, "p_max", nothing)
        tmf  = _terminal_list(get(br, "terminal_map_from", String[]))
        if pmax isa Real && !(pmax isa Bool) && !isempty(tmf)
            i1 = _evidence(get(_record(cres, "1"), "i_dc", nothing))
            v1 = solved((_bus_id(get(br, "dc_bus_from", "")), tmf[1]))
            if !isnan(i1) && !isnan(v1) && abs(v1 * i1) > pmax + max(1e-3, 1e-6 * abs(pmax))
                push!(findings, Finding(ERROR, "E.SOL.DC_THERMAL_VIOLATION", :solution,
                    :dc_branch, id,
                    "dc_branch '$id': |v·i| of its first conductor at the from end = " *
                    "$(round(abs(v1 * i1); digits=2)) W > p_max = $(pmax) W.",
                    Dict{String,Any}("field"=>"p_max", "conductor"=>1, "v_dc"=>v1,
                        "i_dc"=>i1, "p"=>v1 * i1, "p_max"=>Float64(pmax))))
            end
        end
        imax = _case_limits(br, "i_max")
        isempty(imax) && continue
        for (k, im) in enumerate(imax)
            r = get(cres, string(k), nothing); r isa AbstractDict || continue
            i = _evidence(get(r, "i_dc", nothing)); isnan(i) && continue
            if abs(i) > im + 1e-6
                push!(findings, Finding(ERROR, "E.SOL.DC_THERMAL_VIOLATION", :solution,
                    :dc_branch, id,
                    "dc_branch '$id' conductor $k: |i_dc| = $(round(abs(i);digits=2)) A " *
                    "> i_max = $(im) A.", Dict{String,Any}("i_dc"=>i)))
            end
        end
    end
end

# A reported scalar as evidence: a finite real number, or NaN for anything else
# (absent, JSON null, a string, a Bool, a non-finite value). Checks read their
# inputs through this, so malformed evidence is "unavailable", never an error
# and never a zero.
_evidence(x) = (x isa Real && !(x isa Bool) && isfinite(x)) ? Float64(x) : NaN

# A nested result record, or an empty one when it is absent or not a record
# (a JSON null, for instance). Lets evidence be read without a chain of guards.
_record(d, key) = (r = d isa AbstractDict ? get(d, key, nothing) : nothing;
                   r isa AbstractDict ? r : Dict{String,Any}())

const _DC_OHM_RTOL = 1e-3   # of the larger pole voltage, the drop or 1 V

"""
    _derived_dc_branch_loss(net, result) -> (loss, residuals, unusable)

Ohmic loss of the DC branches OF THE CASE, as Σ r_k·i_k² over their resistive
conductors, from the case resistances and the solved conductor currents. Zero
when the case has none.

The loss is deliberately NOT taken as Σ (v_from − v_to)·i. That product is the
loss only if the reported voltage drop obeys Ohm's law, and a result is free to
claim otherwise: 50 V and 10 A across a zero-ohm conductor would read as 500 W
of "loss" that no resistance dissipates. So the resistance of the case decides
the loss, and each conductor's reported drop is checked against r·i separately.
`residuals` lists the conductors that fail that check as
`(branch, conductor, reported_drop, expected_drop)`; `unusable` lists the
conductors whose resistance is not a finite number.
"""
function _derived_dc_branch_loss(net, result)
    dc_bus_res = _record(result, "dc_bus")
    dc_br_res  = _record(result, "dc_branch")
    v(b, t) = _evidence(get(_record(_record(dc_bus_res, b), t), "v_dc", nothing))
    total = 0.0
    residuals = Tuple{String,Int,Float64,Float64}[]
    unusable = String[]
    for (id, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        bf = string(get(br, "dc_bus_from", "")); bt = string(get(br, "dc_bus_to", ""))
        tmf = string.(get(br, "terminal_map_from", String[]))
        tmt = string.(get(br, "terminal_map_to", String[]))
        rv = _case_numbers(br, "r")
        cres = _record(dc_br_res, id)
        for k in 1:min(length(tmf), length(tmt))
            i = _evidence(get(_record(cres, string(k)), "i_dc", nothing))
            r = k <= length(rv) ? rv[k] : 0.0
            isnan(r) && (push!(unusable, "dc_branch '$id' conductor $k"); continue)
            isnan(i) && continue
            total += r * i^2
            drop = v(bf, tmf[k]) - v(bt, tmt[k])
            isnan(drop) && continue
            expected = r * i
            scale = max(abs(v(bf, tmf[k])), abs(v(bt, tmt[k])), abs(expected), 1.0)
            abs(drop - expected) > _DC_OHM_RTOL * scale &&
                push!(residuals, (string(id), k, drop, expected))
        end
    end
    return total, residuals, unusable
end

# Active power dissipated by a passive branch is ≥ 0 by construction (series
# R ≥ 0, shunt G ≥ 0). A negative p_loss beyond numerical noise is non-physical —
# the branch would be a net source of active power — and signals a non-converged
# or ill-conditioned solution, or a sign error. A line whose own series R or
# shunt G is not positive semidefinite can generate power in a correct solution,
# so it is skipped; the data check reports it (W.PROV.NONPASSIVE,
# W.PROV.NEGATIVE_G).
# p_loss is a difference of large near-equal terminal powers, so its cancellation
# noise scales with the power flowing through the branch; the tolerance is
# therefore throughput-relative with a small absolute floor. Reactive loss is
# deliberately excluded: line charging and capacitive shunts make q_loss
# legitimately negative.
const _NEG_LOSS_ABS_W    = 1.0    # absolute floor [W] — ignore sub-watt noise
const _NEG_LOSS_REL_FRAC = 1e-4   # relative floor as a fraction of |s_through|

function _check_negative_losses(net, result::Dict{String,Any},
                                findings::Vector{Finding},
                                out::Dict{String,Any})
    n_neg = 0
    worst_p = 0.0; worst_id = ""
    for (block, csym, label) in (("line", :line, "Line"),
                                  ("transformer", :transformer, "Transformer"))
        for (id, eres) in get(result, block, Dict())
            eres isa Dict || continue
            loss = get(eres, "loss", nothing)
            loss isa Dict || continue
            pl = Float64(get(loss, "p_loss", 0.0))
            isfinite(pl) || continue
            s_through = abs(Float64(get(loss, "s_through", 0.0)))
            tol = max(_NEG_LOSS_ABS_W, _NEG_LOSS_REL_FRAC * s_through)
            pl < -tol || continue
            block == "line" &&
                _line_is_nonpassive(net, get(get(net, "line", Dict()), id, nothing)) &&
                continue
            n_neg += 1
            pl < worst_p && (worst_p = pl; worst_id = id)
            rel = s_through > 0 ? -pl / s_through : NaN
            push!(findings, Finding(ERROR, "E.SOL.NEG_LOSS", :solution, csym, id,
                "$label '$id' dissipates negative active power: p_loss = " *
                "$(_fmt_mw(pl))" *
                (isfinite(rel) ? " ($(round(rel*100; digits=2)) % of throughput)" : "") *
                " — a passive branch cannot generate active power. This points to a " *
                "non-converged or ill-conditioned solution, or a sign error. " *
                "(Reactive loss may legitimately be " *
                "negative; active cannot.)",
                Dict{String,Any}("p_loss"=>pl, "s_through"=>s_through, "rel"=>rel)))
        end
    end
    out["n_negative_losses"] = n_neg
    out["worst_negative_loss_w"] = worst_p
    n_neg > 0 && (out["worst_negative_loss_id"] = worst_id)
    out
end

"""
    voltage_zone_summary(net, result) -> Dict{String,Any}

Aggregate the solved bus voltages into a per-galvanic-zone band summary for
at-a-glance inspection. Galvanic zones (the connected components left after
cutting transformer windings) are the
natural grouping because every bus in a zone shares one voltage base, so the
per-unit magnitudes are directly comparable; volts across a transformer
boundary are not.

Each zone is reduced over its phase terminals (the neutral is excluded from the
magnitude band but tracked separately as a neutral shift):

- `v_base`        — phase-to-neutral voltage base (V). Taken from the zone's
  voltage source if it contains one, else the midpoint of the buses' `v_min`/
  `v_max`, else the median solved phase magnitude.
- `vm_min_pu` / `vm_max_pu` — min/max phase magnitude in the zone, per unit.
- `vm_min_bus` / `vm_max_bus` — the buses carrying those extremes.
- `max_imbalance_pct` — worst per-bus phase-magnitude spread (max−min)/v_base.
- `max_imbalance_bus` — bus carrying that worst imbalance.
- `max_neutral_shift_v` / `max_neutral_shift_bus` — worst neutral terminal
  voltage in the zone.
- `status` — `"ok"`, `"active"` (within `solution.active_fraction` of a bound, 1 % by default), or `"violation"`,
  derived from the buses' own `v_min`/`v_max` using the same threshold as the
  bound checks.
- `bus_rows` — per-bus drill-down records (`bus`, `vm_min_v`/`vm_max_v`,
  `vm_min_pu`/`vm_max_pu`, `imbalance_pct`, `neutral_shift_v`, `deviation_pu`,
  `status`), sorted worst-deviation-from-1.0-pu first. Rendered only in verbose
  output.

Zones whose buses carry only neutral- or earth-role terminals (for example, a
grounding-electrode bus reached through a neutral-only bond) have no phase
voltage to summarize and are left out.

Returns `Dict("zones" => Vector{Dict}, "n_zones" => Int)`, zones sorted by
label. Returns empty zones when there is no bus result.
"""
function voltage_zone_summary(net::Dict{String,Any}, result::Dict{String,Any};
                              config::AbstractDict=_DEFAULT_CONFIG)
    buses   = get(net, "bus", Dict())
    bus_res = get(result, "bus", Dict())
    out = Dict{String,Any}("zones" => Dict{String,Any}[], "n_zones" => 0)
    (isempty(buses) || !(bus_res isa Dict) || isempty(bus_res)) && return out

    active_frac = _solution_tolerances(config)["active_fraction"]   # as in the bound checks

    # Voltage-source bus → its nominal phase-to-neutral voltage (for the base).
    # The nominal is inferred from windings and loads too, whose records can be
    # malformed. The zones then use the bases below; the checks report the record.
    src_vbase = try
        _source_bus_nominals(_source_nominals(net))
    catch err
        err isa InterruptException && rethrow()
        Dict{String,Float64}()
    end

    roles = _index_roles(net)
    phase_roles = _roles_or_none(net)
    function return_only_bus(b)
        names = get(get(buses, b, Dict()), "terminal_names", nothing)
        names isa AbstractVector && !isempty(names) &&
            all(t -> _return_only_label(t, roles), names)
    end

    zone_dicts = Dict{String,Any}[]
    for zone in _galvanic_zones(net)
        zbuses = sort(collect(zone))
        # No phase terminal anywhere in the zone: nothing to summarize.
        roles isa TerminalRoles && all(return_only_bus, zbuses) && continue

        # ── Zone voltage base ────────────────────────────────────────────────
        # Priority:
        #   1. bus["v_declared"] — the standardized supply nominal (e.g. 230 V),
        #      so per-unit is reported against the declared voltage rather than
        #      the actual source magnitude (which may be 240 V). When buses in a
        #      zone disagree, use the median.
        #   2. the nominal voltage of the zone's voltage source
        #   3. midpoint of the buses' v_min/v_max declared bounds
        #   4. (later) the median solved phase magnitude
        vbase = 0.0
        declared = Float64[]
        for b in zbuses
            bus = get(buses, b, Dict())
            bus isa Dict || continue
            vd = get(bus, "v_declared", nothing)
            vd isa Real && push!(declared, Float64(vd))
        end
        if !isempty(declared)
            sort!(declared)
            n = length(declared)
            vbase = isodd(n) ? declared[(n+1)÷2] :
                    (declared[n÷2] + declared[n÷2+1]) / 2
        end
        if vbase == 0.0
            for b in zbuses
                haskey(src_vbase, b) && (vbase = max(vbase, src_vbase[b]))
            end
        end
        if vbase == 0.0   # no source in zone: midpoint of declared bounds
            # v_min/v_max are per-phase arrays — flatten every phase entry.
            _flat(x) = x === nothing ? Float64[] :
                       filter(isfinite, x isa AbstractVector ? _evidence.(x) : [_evidence(x)])
            los = Float64[]; his = Float64[]
            for b in zbuses
                bus = get(buses, b, Dict())
                append!(los, _flat(get(bus, "v_min", nothing)))
                append!(his, _flat(get(bus, "v_max", nothing)))
            end
            if !isempty(los) && !isempty(his)
                vbase = (sum(los)/length(los) + sum(his)/length(his)) / 2
            end
        end

        # ── Reduce over phase terminals ──────────────────────────────────────
        vm_min = Inf;  vm_min_bus = ""
        vm_max = -Inf; vm_max_bus = ""
        max_imb = 0.0; max_imb_bus = ""
        max_neutral = 0.0; max_neutral_bus = ""
        viol = false; active = false
        topu(v) = (vbase > 0.0 && isfinite(v)) ? v / vbase : NaN
        bus_rows = Dict{String,Any}[]
        for b in zbuses
            bus = get(buses, b, Dict())
            bus isa Dict || continue
            nt = _neutral_terminal(bus)
            v_min = get(bus, "v_min", nothing)
            v_max = get(bus, "v_max", nothing)
            t_res = get(bus_res, b, nothing)
            t_res isa Dict || continue

            # v_min/v_max are per-phase arrays; map each phase terminal to its
            # index so the bound for terminal t can be looked up.
            phase_ix = Dict{String,Int}()
            for (k, t) in enumerate(_bus_phase_terminals(phase_roles, bus, nt))
                phase_ix[t] = k
            end
            _vb(v, t) = v === nothing ? nothing :
                        (v isa AbstractVector ? get(v, get(phase_ix, string(t), 0), nothing) : v)

            bus_lo = Inf; bus_hi = -Inf; bus_neutral = 0.0; bus_viol = false; bus_active = false
            for (t, tvals) in t_res
                tvals isa Dict || continue
                vm = get(tvals, "vm", NaN)
                isfinite(vm) || continue
                if t == nt || lowercase(string(t)) == "n"
                    vm > bus_neutral && (bus_neutral = vm)
                    vm > max_neutral && (max_neutral = vm; max_neutral_bus = b)
                    continue
                end
                vm < vm_min && (vm_min = vm; vm_min_bus = b)
                vm > vm_max && (vm_max = vm; vm_max_bus = b)
                vm < bus_lo && (bus_lo = vm)
                vm > bus_hi && (bus_hi = vm)
                lb = _vb(v_min, t); ub = _vb(v_max, t)
                if lb !== nothing && vm < Float64(lb) - 1e-9
                    bus_viol = true
                elseif lb !== nothing &&
                       vm < Float64(lb) + max(active_frac*abs(Float64(lb)), _ACTIVE_ABS_FLOOR)
                    bus_active = true
                end
                if ub !== nothing && vm > Float64(ub) + 1e-9
                    bus_viol = true
                elseif ub !== nothing &&
                       vm > Float64(ub) - max(active_frac*abs(Float64(ub)), _ACTIVE_ABS_FLOOR)
                    bus_active = true
                end
            end
            bus_viol   && (viol = true)
            bus_active && (active = true)

            has_phase = isfinite(bus_lo) && isfinite(bus_hi)
            spread = has_phase ? bus_hi - bus_lo : NaN
            has_phase && spread > max_imb && (max_imb = spread; max_imb_bus = b)

            # Per-bus drill-down record (deviation drives the sort in the renderer).
            vm_lo_pu = topu(bus_lo); vm_hi_pu = topu(bus_hi)
            dev = (isfinite(vm_lo_pu) && isfinite(vm_hi_pu)) ?
                  max(abs(vm_hi_pu - 1.0), abs(vm_lo_pu - 1.0)) : NaN
            push!(bus_rows, Dict{String,Any}(
                "bus"             => b,
                "vm_min_v"        => has_phase ? bus_lo : NaN,
                "vm_max_v"        => has_phase ? bus_hi : NaN,
                "vm_min_pu"       => vm_lo_pu,
                "vm_max_pu"       => vm_hi_pu,
                "imbalance_pct"   => (vbase > 0.0 && has_phase) ? 100 * spread / vbase : NaN,
                "neutral_shift_v" => bus_neutral,
                "deviation_pu"    => dev,
                "status"          => bus_viol ? "violation" : bus_active ? "active" : "ok",
            ))
        end

        isfinite(vm_min) || (vm_min = NaN)
        isfinite(vm_max) || (vm_max = NaN)

        # Worst deviation first; NaN deviations sink to the bottom.
        sort!(bus_rows, by = r -> (isfinite(r["deviation_pu"]) ? -r["deviation_pu"] : Inf))

        push!(zone_dicts, Dict{String,Any}(
            "label"                 => first(zbuses),
            "buses"                 => zbuses,
            "n_buses"               => length(zbuses),
            "v_base"                => vbase,
            "vm_min_v"              => vm_min,
            "vm_max_v"              => vm_max,
            "vm_min_pu"             => topu(vm_min),
            "vm_max_pu"             => topu(vm_max),
            "vm_min_bus"            => vm_min_bus,
            "vm_max_bus"            => vm_max_bus,
            "max_imbalance_pct"     => vbase > 0.0 ? 100 * max_imb / vbase : NaN,
            "max_imbalance_bus"     => max_imb_bus,
            "max_neutral_shift_v"   => max_neutral,
            "max_neutral_shift_bus" => max_neutral_bus,
            "status"                => viol ? "violation" : active ? "active" : "ok",
            "bus_rows"              => bus_rows,
        ))
    end

    sort!(zone_dicts, by = z -> z["label"])
    out["zones"]   = zone_dicts
    out["n_zones"] = length(zone_dicts)
    out
end

"""
    _optimization_summary(result) -> Dict{String,Any}

Surface the optimization fingerprint attached to an OPF `result` by the solver
(`result["opt_profile"]`, from the BMOPFOpfExt profiler) and derive two flags:

- `has_active_inequalities` — at least one assessed inequality binds.
- `has_weakly_active_inequalities` — a binding inequality has a small multiplier.

Legacy `is_opf` and `degenerate` fields retain these same descriptive meanings.
They do not classify the task, establish non-uniqueness, or certify optimality.
`degrees_of_freedom` is a variable-minus-equality count, not a rank calculation.

Returns `{"available": false}` when no profile is present (e.g. a third-party
solver result), so downstream consumers can branch cleanly.
"""
function _optimization_summary(result::Dict{String,Any})::Dict{String,Any}
    p = get(result, "opt_profile", nothing)
    p isa AbstractDict || return Dict{String,Any}("available" => false)
    p = _string_keys(p)
    out = copy(p)
    out["available"] = true
    n_active = get(p, "n_active", nothing)
    unassessed = get(p, "n_unassessed_inequalities", 0)
    out["has_active_inequalities"] = !(n_active isa Number) ? nothing :
        n_active > 0 ? true : unassessed === 0 ? false : nothing
    out["is_opf"] = out["has_active_inequalities"]  # legacy alias
    out["dimension_method"] = "variable_minus_equality_count"
    sc = get(p, "strict_complementarity", nothing)
    out["has_weakly_active_inequalities"] =
        get(p, "has_duals", false) === true && sc isa Bool ? !sc : nothing
    out["degenerate"] = out["has_weakly_active_inequalities"]  # legacy alias
    out
end

# ── Formatting helpers (local to this file) ───────────────────────────────────
# A configured threshold as it is written in a message: 10.0 as "10", 0.01 as "1 %".
# Ten digits keep the setting as written and drop the round-off of 100 * 0.07.
function _fmt_num(x::Real)
    r = round(Float64(x); sigdigits=10)
    isinteger(r) && abs(r) < 1e15 ? string(Int(r)) : replace(string(r), ".0e" => "e")
end
_fmt_fraction(x::Real) = "$(_fmt_num(100x)) %"
# Smallest distance from a bound that counts as active, in the bound's own unit.
const _ACTIVE_ABS_FLOOR = 1e-6
# Distance within which `v` counts as active at the bound it is near: the
# configured fraction, or the floor where the fraction of the bound is smaller.
function _fmt_active_margin(v::Real, lb, ub, frac::Real, unit::AbstractString)
    tol(b) = max(frac * abs(Float64(b)), _ACTIVE_ABS_FLOOR)
    bound = lb !== nothing && (ub === nothing || v < Float64(lb) + tol(lb)) ? lb : ub
    frac * abs(Float64(bound)) < _ACTIVE_ABS_FLOOR ? "$(_fmt_num(_ACTIVE_ABS_FLOOR)) $unit" :
                                                    _fmt_fraction(frac)
end
_fmt_v(v::Float64)  = "$(round(v; digits=2)) V"
_fmt_a(v::Float64)  = "$(round(v; digits=2)) A"
_fmt_mw(v::Float64) = abs(v) >= 1e6 ? "$(round(v/1e6; digits=3)) MW" :
                       abs(v) >= 1e3 ? "$(round(v/1e3; digits=3)) kW" :
                                       "$(round(v; digits=2)) W"
_fmt_var(v::Real)    = abs(v) >= 1e6 ? "$(round(v/1e6; digits=3)) Mvar" :
                        abs(v) >= 1e3 ? "$(round(v/1e3; digits=3)) kvar" :
                                        "$(round(v; digits=2)) var"
_fmt_va(v::Float64) = abs(v) >= 1e6 ? "$(round(v/1e6; digits=3)) MVA" :
                       abs(v) >= 1e3 ? "$(round(v/1e3; digits=3)) kVA" :
                                       "$(round(v; digits=2)) VA"

"""
Smallest largest-entry of the objective's start gradient, as the solver saw
it, that `profile_solution` accepts without `W.SOL.OBJECTIVE_NEGLIGIBLE`. On
the 127 solvable reduced ENWL benchmark cases (BMOPFDraftData, December 2026)
every per-unit Ipopt solve was optimal at a start gradient of about 0.2, and
every one fell 0.5 % to 9 % short of the optimum at about 2e-4. The threshold
lies between the two; where in that range the failures begin was not measured.
"""
const _OBJECTIVE_GRADIENT_MIN = 1e-2

# The solver profile records the objective's largest start gradient entry
# (unscaled) and the scale it was divided by (`objective_scale` of the solve).
# Their ratio is what the solver saw. A zero gradient, or no record, is not
# assessed.
function _check_objective_scaling(result, findings, out)
    p = get(result, "opt_profile", nothing)
    p isa AbstractDict || return
    g = get(p, "objective_gradient_start", nothing)
    s = get(p, "objective_scale", nothing)
    (g isa Real && s isa Real && isfinite(g) && isfinite(s) && g > 0 && s > 0) || return
    seen = g / s
    out["objective_gradient_seen"] = seen
    seen < _OBJECTIVE_GRADIENT_MIN || return
    push!(findings, Finding(WARNING, "W.SOL.OBJECTIVE_NEGLIGIBLE", :solution,
        :network, nothing,
        "The objective's largest start gradient entry, as the solver saw it, is " *
        "$(round(seen; sigdigits=3)), below $(_OBJECTIVE_GRADIENT_MIN). An " *
        "interior-point solver can stop at a feasible point that is not optimal " *
        "and still report success. Solve with objective_scale=:auto (the " *
        "default) or a smaller fixed scale.",
        Dict{String,Any}("objective_gradient_start" => g, "objective_scale" => s,
            "objective_gradient_seen" => seen,
            "objective_scale_mode" => get(p, "objective_scale_mode", nothing),
            "threshold" => _OBJECTIVE_GRADIENT_MIN)))
    return
end

# The exact droop encoding (`droop_encoding = :complementarity`) reports
# `result["complementarity"]`: the number of hinge pairs, the pairs found
# biactive at the returned point, and the solver's certificate when it gives
# one. A weakly stationary point may have a descent direction that switches a
# pair's active side; a missing or undecided certificate leaves stationarity
# unassessed. Neither changes the assessed feasibility checks.
function _check_complementarity(result, findings, out)
    block = get(result, "complementarity", nothing)
    block isa AbstractDict && !isempty(block) || return
    get(result, "result_count", 1) >= 1 || return
    n_pairs = get(block, "n_pairs", 0)
    cert = get(block, "solver_certificate", nothing)
    class = cert isa AbstractDict ? get(cert, "certificate", nothing) : nothing
    detail = Dict{String,Any}("n_pairs" => n_pairs, "certificate" => class,
        "solver" => cert isa AbstractDict ? get(cert, "solver", nothing) : nothing,
        "accepted_by" => cert isa AbstractDict ? get(cert, "accepted_by", nothing) : nothing,
        "n_biactive" => get(block, "n_biactive", nothing))
    out["complementarity_certificate"] = class
    if class == "W"
        push!(findings, Finding(WARNING, "W.SOL.COMPLEMENTARITY_WEAK", :solution,
            :network, nothing,
            "The solver certified the exact droop laws' point only weakly " *
            "stationary: a change of which side of a hinge pair is zero may " *
            "still lower the objective.", detail))
    elseif class != "S"
        reason = class === nothing ? "the solver reported no complementarity certificate" :
            class == "none" ? "the point is not a stationary point of the model" :
            class == "not_searched" ? "the multiplier set was too large to search" :
            "the model could not be evaluated at the point"
        detail["reason"] = reason
        push!(findings, Finding(WARNING, "W.SOL.COMPLEMENTARITY_UNCERTIFIED",
            :solution, :network, nothing,
            "Stationarity of the exact droop laws' point is unassessed: $reason.",
            detail))
    end
    nb = get(block, "n_biactive", nothing)
    if nb isa Integer && nb > 0
        push!(findings, Finding(INFO, "I.SOL.COMPLEMENTARITY_BIACTIVE", :solution,
            :network, nothing,
            "$nb droop hinge pair(s) are biactive: a monitored voltage sits on " *
            "a curve knot, so the multipliers are not unique and duals and " *
            "marginal prices are refused.",
            merge(detail, Dict{String,Any}(
                "biactive_pairs" => get(block, "biactive_pairs", Any[]),
                "biactive_tolerance" => get(block, "biactive_tolerance", nothing)))))
    end
    return
end
