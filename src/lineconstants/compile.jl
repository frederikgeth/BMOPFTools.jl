# lineconstants/compile.jl
#
# Compile `line_geometry` assemblies into linecodes. This is the single
# bridge from construction data (wire_data + coordinates) to the linecode
# impedance representation the rest of the package consumes — lines never
# reference geometry directly, so the OPF/PF stack sees one impedance
# pathway regardless of whether a linecode came from geometry, FEM, a
# datasheet, or an import.

"""
    compile_linecode(net, geometry_id; id=geometry_id, force=false) -> String

Compute the per-meter series-impedance and shunt-susceptance matrices of
`net["line_geometry"][geometry_id]` and stamp them as
`net["linecode"][id]`, returning `id`.

The compiled linecode covers the **full primitive system** of the geometry's
circuit conductors, in the order they are listed — one matrix row per
conductor, matching a line's `terminal_map_*` of the geometry's `terminal`
labels. There is no Kron elimination of circuit conductors; grounding
belongs on bus `perfectly_grounded_terminals`. Cable (cn/ts) shield
subconductors — sub-terminal structure held at earth potential — are the
one exception: they are built internally and reduced into the cable's
equivalent conductors (Kersting treatment), recorded under
`derivation.shields_reduced`.

Earth model (`modified_carson` default | `full_carson` | `deri`), earth
resistivity [Ω·m], **frequency [Hz]** (required — no ambient default, no
rescaling; both 50 and 60 Hz are computed exactly from ω), and conductor
temperature [°C] are read from the geometry object. The temperature is applied
to the wires that have a nonzero `alpha_20`; the others keep the resistance they
state. The screen of a cable is never corrected: strand resistance is used as
given (taken as stated at `temperature_ref`), tape resistivity is that at 50 °C.
Either case warns (`W.DOM.GEOM_TEMPERATURE_NOT_APPLIED` in validation).
Note OpenDSS's default earth model is **deri** — set it on the geometry when
cross-validating against OpenDSS. Physically impossible inputs (GMR > radius, overlapping
conductor circles, non-nesting cable layers) error; inputs that strain the
analytical models' validity domain (Carson truncation parameter, buried
conductors under `full_carson`, frequency above a wire's critical skin
frequency, implausible earth resistivity) warn here and surface as
`W.DOM.*` findings in [`analyze`](@ref).

Shunt susceptance: overhead conductors get the Maxwell potential-coefficient
capacitance (perfect-earth images, electrostatic radius); cables their
coaxial phase-to-shield capacitance (diagonal). A cable that lacks
`d_insulation` or `t_insulation` gets zero capacitance, with a warning
(`W.DOM.WIRE_INSULATION_MISSING` in validation); so does one with `eps_r = 0`
(`W.DOM.WIRE_EPS_R_RANGE`). When the whole matrix is zero
no `B_*` keys are written, which readers take as zero. The geometry's
`capacitance_model` selects the overhead kernel: `"thin_wire"` (default,
OpenDSS parity; warned when ``(r_i + r_j)/d > 0.5`` for some pair, see
`W.DOM.GEOM_THIN_WIRE`) or `"charge_simulation"` (accurate for tightly bundled
conductors). See [`overhead_line_constants`](@ref). Bare conductors at or below
ground level contribute zero shunt (warned).

Provenance is stamped on the linecode: `source="geometry"`, a
`line_geometry` back-reference, and a `derivation` block (method, ρ, f,
applied cross-defaults, tool version). For a geometry with a `temperature` the
block also holds `resistance_temperatures`: per wire, the `temperature` its
resistance is at, the `temperature_ref` it was stated at, whether it was
`corrected`, and then the `alpha_20` used. For a cable this is the core;
`screen_temperature` is the temperature its screen resistance is at, and
`screen_corrected = false` says that it does not follow. The block's
`temperature` field is written only when every wire, and every cable screen, is
at the geometry's temperature; otherwise the request is kept as
`temperature_requested`. The provenance analyzer
re-derives and cross-checks linecodes that carry these fields.

An existing linecode `id` is only overwritten with `force=true`.
"""
function compile_linecode(net::Dict{String,Any}, geometry_id::String;
                          id::String=geometry_id, force::Bool=false)::String
    geos = get(net, "line_geometry", Dict{String,Any}())
    haskey(geos, geometry_id) ||
        error("compile_linecode: unknown line_geometry '$geometry_id'.")
    geo = geos[geometry_id]

    linecodes = get!(net, "linecode", Dict{String,Any}())
    if haskey(linecodes, id) && !force
        error("compile_linecode: linecode '$id' already exists; " *
              "pass force=true to overwrite.")
    end

    model = string(get(geo, "earth_model", "modified_carson"))
    model in _EARTH_MODELS ||
        error("line_geometry '$geometry_id': unknown earth_model '$model' " *
              "(expected one of $(_EARTH_MODELS)).")
    cmodel = string(get(geo, "capacitance_model", "thin_wire"))
    cmodel in _CAPACITANCE_MODELS ||
        error("line_geometry '$geometry_id': unknown capacitance_model " *
              "'$cmodel' (expected one of $(_CAPACITANCE_MODELS)).")
    rho  = Float64(get(geo, "earth_resistivity", 100.0))
    haskey(geo, "frequency") ||
        error("line_geometry '$geometry_id': `frequency` [Hz] is required — " *
              "there is no ambient default and no rescaling; state it " *
              "explicitly so the case is self-contained.")
    f = Float64(geo["frequency"])
    f > 0 || error("line_geometry '$geometry_id': `frequency` must be > 0 Hz.")
    temperature = haskey(geo, "temperature") ?
        _number(geo["temperature"], "line_geometry '$geometry_id': `temperature`") :
        nothing

    entries = get(geo, "conductors", nothing)
    entries isa AbstractVector && !isempty(entries) ||
        error("line_geometry '$geometry_id': `conductors` must be a " *
              "non-empty array.")

    wire_lib = get(net, "wire_data", Dict{String,Any}())
    defaults = String[]
    resolved_cache = Dict{String,_ResolvedWire}()

    n = length(entries)
    wires = Vector{_ResolvedWire}(undef, n)
    xs = zeros(n); ys = zeros(n)
    terminals = String[]
    for (i, e) in enumerate(entries)
        e isa Dict || error("line_geometry '$geometry_id': conductor $i is " *
                            "not an object.")
        wid = string(get(e, "wire_data", ""))
        haskey(wire_lib, wid) ||
            error("line_geometry '$geometry_id': conductor $i references " *
                  "unknown wire_data '$wid'.")
        wires[i] = get!(resolved_cache, wid) do
            _resolve_wire(wid, wire_lib[wid], temperature, defaults)
        end
        xs[i] = Float64(e["x"]); ys[i] = Float64(e["y"])
        t = get(e, "terminal", nothing)
        t isa AbstractString ||
            error("line_geometry '$geometry_id': conductor $i has no " *
                  "`terminal` — every conductor must map to a circuit " *
                  "terminal (there is no elimination pathway; grounding " *
                  "belongs on bus perfectly_grounded_terminals).")
        push!(terminals, string(t))
        if wires[i].kind == "overhead" && ys[i] <= 0
            @warn "line_geometry '$geometry_id': bare conductor $i is at or " *
                  "below ground level (y = $(ys[i])) — no overhead " *
                  "capacitance is computed for it."
        end
    end
    length(unique(terminals)) == n ||
        error("line_geometry '$geometry_id': duplicate terminal labels " *
              "$(terminals) — one conductor per terminal.")

    # physical realizability: constructions must not overlap. For a cable the
    # radius is that of the whole assembly, not of its core.
    outer = [_construction_radius(wire_lib[w.id], w.radius) for w in wires]
    for i in 1:n, j in i+1:n
        d = hypot(xs[i] - xs[j], ys[i] - ys[j])
        rsum = outer[i] + outer[j]
        d < rsum - 1e-12 &&
            error("line_geometry '$geometry_id': conductors $i and $j " *
                  "overlap — center distance $(round(d, sigdigits=4)) m < " *
                  "sum of radii $(round(rsum, sigdigits=4)) m.")
    end
    # ... and a bare conductor above ground must clear the earth surface: at
    # y ≤ radius it touches or cuts the plane its capacitance is taken against.
    for i in 1:n
        wires[i].kind == "overhead" && 0 < ys[i] <= wires[i].cap_radius &&
            error("line_geometry '$geometry_id': conductor $i at height " *
                  "$(ys[i]) m touches or intersects the earth surface (its " *
                  "capacitance radius is $(wires[i].cap_radius) m).")
    end

    _warn_geometry_assumptions(geometry_id, wires, xs, ys, model, f, rho;
                               capacitance_model = cmodel)
    _warn_missing_wire_data(geometry_id, wires, wire_lib, temperature, defaults)

    # -- primitive system: circuit conductors, then cable shields -----------
    prims = [_PrimitiveConductor(w.r_ac, w.gmr, xs[i], ys[i], nothing, 0.0)
             for (i, w) in enumerate(wires)]
    shields_reduced = String[]
    for (i, w) in enumerate(wires)
        w.r_shield === nothing && continue
        push!(prims, _PrimitiveConductor(w.r_shield, w.gmr_shield,
                                         xs[i], ys[i], i, w.rad_shield))
        push!(shields_reduced,
              "$(w.kind == "cn_cable" ? "cn" : "ts"):$i")
    end

    Zprim = _primitive_z(prims, model, f, rho)
    Z = length(prims) == n ? Zprim : _kron_reduce(Zprim, collect(1:n))

    # internal sanity — a compiled matrix must be physically plausible
    all(real(Z[i, i]) > 0 for i in 1:n) ||
        error("compile_linecode('$geometry_id'): non-positive self " *
              "resistance in the compiled matrix — check wire_data inputs.")
    all(imag(Z[i, i]) > 0 for i in 1:n) ||
        error("compile_linecode('$geometry_id'): non-positive self " *
              "reactance in the compiled matrix — check GMR values.")

    C = _shunt_c(wires, xs, ys; capacitance_model = cmodel)
    omega = 2pi * f
    (all(isfinite, Z) && all(isfinite, C)) ||
        error("compile_linecode('$geometry_id'): the compiled matrices are " *
              "not finite — check wire_data inputs.")

    # -- stamp the linecode ---------------------------------------------------
    lc = Dict{String,Any}()
    for i in 1:n, j in 1:n
        lc["R_series_$(i)_$(j)"] = real(Z[i, j])
        lc["X_series_$(i)_$(j)"] = imag(Z[i, j])
    end
    if any(!iszero, C)
        # π model: half of the total shunt admittance at each end
        for i in 1:n, j in 1:n
            b = omega * C[i, j] / 2
            lc["B_from_$(i)_$(j)"] = b
            lc["B_to_$(i)_$(j)"]   = b
        end
    end
    if all(w.i_max !== nothing for w in wires)
        lc["i_max"] = [w.i_max for w in wires]
    end

    lc["source"]        = "geometry"
    lc["line_geometry"] = geometry_id
    derivation = Dict{String,Any}(
        "method"            => model,
        "capacitance_model" => cmodel,
        "earth_resistivity" => rho,
        "frequency"         => f,
        "tool"              => "BMOPFTools.jl",
        "tool_version"      => _BMOPFTOOLS_VERSION,
    )
    if temperature !== nothing
        # `temperature` says what the conductors are at, so it is written only
        # when every one of them is, cable screens included.
        reached = all(w.t_r == temperature &&
                      (w.t_shield === nothing || w.t_shield == temperature)
                      for w in wires)
        derivation[reached ? "temperature" : "temperature_requested"] = temperature
        derivation["resistance_temperatures"] = Dict{String,Any}(
            w.id => _resistance_temperature_record(w) for w in wires)
    end
    isempty(shields_reduced) || (derivation["shields_reduced"] = shields_reduced)
    isempty(defaults) || (derivation["defaults_applied"] = sort(unique(defaults)))
    lc["derivation"] = derivation

    linecodes[id] = lc
    id
end

# What `derivation.resistance_temperatures` says about one wire.
function _resistance_temperature_record(w::_ResolvedWire)::Dict{String,Any}
    rec = Dict{String,Any}("temperature" => w.t_r, "temperature_ref" => w.t_ref,
                           "corrected" => w.t_r != w.t_ref)
    rec["corrected"] && (rec["alpha_20"] = w.alpha_20)
    if w.t_shield !== nothing
        rec["screen_temperature"] = w.t_shield
        rec["screen_corrected"] = false
    end
    rec
end

# Compile-time warnings for a quantity the wire data does not determine. The
# analysis pass reports the same conditions as the W.DOM findings named here
# (validation/wire_geometry.jl).
function _warn_missing_wire_data(geometry_id::String, wires::Vector{_ResolvedWire},
                                 wire_lib::AbstractDict,
                                 temperature::Union{Float64,Nothing},
                                 defaults::Vector{String})
    if temperature !== nothing
        kept = Dict{String,Float64}(w.id => w.t_r for w in wires if w.t_r != temperature)
        screens = Dict{String,Float64}(w.id => w.t_shield for w in wires
            if w.t_shield !== nothing && w.t_shield != temperature)
        isempty(kept) && isempty(screens) ||
            @warn _temperature_not_applied_message(geometry_id, temperature, kept,
                screens) code = "W.DOM.GEOM_TEMPERATURE_NOT_APPLIED"
    end
    zero_c = unique(w.id for w in wires if "c_insulation:$(w.id)" in defaults)
    bare   = filter(id -> !isempty(_missing_insulation_fields(wire_lib[id])), zero_c)
    if !isempty(bare)
        @warn "line_geometry '$geometry_id': capacitance set to zero for cable " *
              "wire_data " * join(("'$id'" for id in bare), ", ") *
              ", for want of d_insulation or t_insulation; the linecode has no " *
              "charging current there. Add both dimensions (and eps_r)." code = "W.DOM.WIRE_INSULATION_MISSING"
    end
    void = setdiff(zero_c, bare)
    if !isempty(void)
        @warn "line_geometry '$geometry_id': eps_r = 0 gives zero capacitance for " *
              "cable wire_data " * join(("'$id'" for id in void), ", ") *
              "; the linecode has no charging current there. A relative " *
              "permittivity is at least 1; omit eps_r to use 2.3." code = "W.DOM.WIRE_EPS_R_RANGE"
    end
end

# Text shared by the compile warning and the Finding for a `temperature` that
# some conductor (`kept`) or cable screen (`screens`) is not at. Both map a
# wire_data id to the temperature [°C] its resistance is at.
function _temperature_not_applied_message(geometry_id, temperature, kept, screens)::String
    list(d, what) = join(("$what '$id' (resistance kept at $(d[id]) °C)"
                          for id in sort!(collect(keys(d)))), ", ")
    msg = "line_geometry '$geometry_id': temperature = $temperature °C is not " *
          "applied to every resistance."
    isempty(kept) || (msg *= " No usable alpha_20: " * list(kept, "wire_data") *
        ". Add a nonzero alpha_20, or state r_ac at that temperature and set " *
        "temperature_ref.")
    isempty(screens) || (msg *= " Screens are never corrected: " *
        list(screens, "cable wire_data") * ".")
    msg
end

# Assumption-validity warnings at compile time — the same conditions the
# analysis pass reports as W.DOM findings (see validation/wire_geometry.jl,
# which also holds the thresholds and literature rationale).
function _warn_geometry_assumptions(geometry_id::String,
                                    wires::Vector{_ResolvedWire},
                                    xs::Vector{Float64}, ys::Vector{Float64},
                                    model::String, f::Float64, rho::Float64;
                                    capacitance_model::String = "thin_wire")
    n = length(wires)
    if capacitance_model == "thin_wire"
        oh = [i for i in 1:n if wires[i].kind == "overhead" && ys[i] > 0]
        ratio, (i, j) = _thin_wire_ratio([wires[k].cap_radius for k in oh],
                                         xs[oh], ys[oh])
        ratio > _THIN_WIRE_RATIO_MAX &&
            @warn "line_geometry '$geometry_id': conductors $(oh[i]) and " *
                  "$(oh[j]) are close for their size ((r_i + r_j)/d = " *
                  "$(round(ratio, sigdigits=3)) > $(_THIN_WIRE_RATIO_MAX)); the " *
                  "thin-wire capacitance is inaccurate there and can give a " *
                  "positive mutual. Consider capacitance_model = " *
                  "\"charge_simulation\"."
    end
    if !(_EARTH_RHO_RANGE[1] <= rho <= _EARTH_RHO_RANGE[2])
        @warn "line_geometry '$geometry_id': earth_resistivity = $rho Ω·m is " *
              "outside the practical soil range $(_EARTH_RHO_RANGE)."
    end
    if model in ("modified_carson", "full_carson")
        kmax = 0.0
        for i in 1:n
            kmax = max(kmax, _carson_k(max(2 * max(ys[i], 0.0), 1e-3), f, rho))
            for j in i+1:n
                S = hypot(xs[i] - xs[j], max(ys[i], 0.0) + max(ys[j], 0.0))
                kmax = max(kmax, _carson_k(max(S, 1e-3), f, rho))
            end
        end
        kmax > _CARSON_K_MAX &&
            @warn "line_geometry '$geometry_id': Carson series parameter k " *
                  "reaches $(round(kmax, sigdigits=3)) (> $(_CARSON_K_MAX)) — " *
                  "the $(model) truncation degrades (Carson 1926; Kersting & " *
                  "Green 2011); consider earth_model = \"deri\"."
    end
    if any(<(0.0), ys) && model == "full_carson"
        @warn "line_geometry '$geometry_id': buried conductor(s) with " *
              "full_carson are evaluated at the surface (Pollaczek regime " *
              "not implemented; negligible at power frequency)."
    end
    for w in wires
        rho_impl = w.r_ac * pi * w.radius^2
        fc = _f_critical(rho_impl, w.radius)
        if f > fc
            @warn "line_geometry '$geometry_id': frequency $(f) Hz exceeds " *
                  "the critical skin frequency $(round(fc, sigdigits=3)) Hz " *
                  "of wire '$(w.id)' — constant-r_ac/GMR assumptions degrade " *
                  "(Jensen et al. 2001)."
            break
        end
    end
end

"""
    compile_linecodes!(net; force=false) -> Vector{String}

Compile every `line_geometry` in `net` into a same-id linecode (see
[`compile_linecode`](@ref)). Geometries whose linecode already exists are
skipped with a warning unless `force=true`. Returns the compiled ids.
"""
function compile_linecodes!(net::Dict{String,Any}; force::Bool=false)::Vector{String}
    compiled = String[]
    for gid in sort(collect(keys(get(net, "line_geometry", Dict{String,Any}()))))
        if haskey(get(net, "linecode", Dict{String,Any}()), gid) && !force
            @warn "compile_linecodes!: linecode '$gid' already exists — " *
                  "skipped (pass force=true to recompile)."
            continue
        end
        push!(compiled, compile_linecode(net, gid; force=force))
    end
    compiled
end
