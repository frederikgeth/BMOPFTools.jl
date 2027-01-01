# io/frozen_dispatch.jl
#
# The steady-state circuit equations of a solved operating point with every
# decision held at its solved value ("frozen dispatch"), as a residual in the
# free node voltages and its analytic Jacobian. This is the equilibrium that a
# post-OPF operability check examines: the OPF voltages are a candidate
# solution of it, and the regularity of its Jacobian there is local evidence
# about the operating point.
#
# Construction composes existing pieces and adds no new physics:
#
#   project_solution   pins generator and IBR dispatch and free taps;
#   dispatch_as_loads  turns each pinned generator and IBR into a negative
#                      constant-power load (one per coil);
#   ybus_linearized    the passive network plus the constant-impedance part
#                      of every load, in `Y`;
#   load_components    the voltage law of every remaining load coil.
#
# Voltage-source terminals, and the declared neutral of a voltage-source bus,
# are fixed at the source reference, as the OPF fixes them
# (ext/BMOPFOpfExt/source.jl). Every other non-earth node is free.
#
# Residual, in amperes, at the free nodes:
#
#   F(V) = (Y·V)_free + Σ_c Cᶜᵀ · conj(S_c(|u_c|)) / conj(u_c),  u_c = Cᶜ·V
#
# with S_c the power drawn by coil c without its constant-impedance part
# (that part is in `Y`). F is the current leaving each free node into the
# network and the devices; Kirchhoff's current law is F = 0.
#
# Jacobian. Because of the conjugates F is not holomorphic, so the Jacobian is
# real, with respect to the rectangular coordinates [Re V_free; Im V_free] and
# rows [Re F; Im F]. For one coil, with a = |u| and S̄ = P(a) − jQ(a), the
# Wirtinger derivatives of the drawn current I = S̄(a)/ū are
#
#   A = ∂I/∂u = S̄'(a)/(2a),   B = ∂I/∂ū = S̄'(a)·u/(2a·ū) − S̄(a)/ū²,
#
# and ∂I/∂Re u = A + B, ∂I/∂Im u = j(A − B). A complex admittance g + jb maps
# to the real block [g −b; b g].

const _FD_UNSUPPORTED_DC = ("dc_bus", "dc_branch", "dc_load", "dc_source", "dc_grounding")

"""
    FrozenDispatchEquilibrium

The steady-state circuit equations of a network with every generator, IBR and
free tap held at a fixed setpoint, built by
[`frozen_dispatch_equilibrium`](@ref). Evaluate them with
[`equilibrium_residual`](@ref) and [`equilibrium_jacobian`](@ref).

# Fields
- `Y`: `SparseMatrixCSC{ComplexF64,Int}`, the passive network plus the
  constant-impedance part of every load, as in [`ybus_linearized`](@ref).
- `nodes`: `Vector{Tuple{String,String}}`, the `(bus, terminal)` order of the
  rows and columns of `Y`.
- `index`: `Dict{Tuple{String,String},Int}` from `(bus, terminal)` to row;
  `0` is the earth reference, and aliased terminals share a row.
- `free`: rows whose voltage is unknown, in increasing order.
- `fixed`: rows held by a voltage source, in increasing order.
- `fixed_voltage`: the source voltage of each row in `fixed`, in volts.
- `components`: the [`LoadComponent`](@ref) of every load coil, including one
  negative constant-power load per coil of each dispatched generator and IBR
  (load ids `"inj_<id>"`).
- `provenance`: what the construction did: the closure (`"frozen_dispatch"`),
  the devices and taps pinned, the devices dropped because they sit on a
  voltage-source bus, and the voltage sources used.
"""
struct FrozenDispatchEquilibrium
    Y::SparseMatrixCSC{ComplexF64,Int}
    nodes::Vector{_Node}
    index::Dict{_Node,Int}
    free::Vector{Int}
    fixed::Vector{Int}
    fixed_voltage::Vector{ComplexF64}
    components::Vector{LoadComponent}
    provenance::Dict{String,Any}
    # Row of the positive and negative terminal of each component (0 = earth).
    _component_rows::Vector{Tuple{Int,Int}}
    # Position of each row among the free rows (0 = fixed or earth).
    _free_position::Vector{Int}
    # Droop law replacing a coil's frozen setpoint (`controllers = :droop`).
    _closures::Vector{Union{Nothing,_DroopClosure}}
end

Base.show(io::IO, eq::FrozenDispatchEquilibrium) =
    print(io, "FrozenDispatchEquilibrium($(length(eq.free)) free nodes, ",
          "$(length(eq.fixed)) fixed, $(length(eq.components)) load coils)")

_fd_reason(component, id, reason, message) = Dict{String,Any}(
    "component" => component, "id" => id, "reason" => reason, "message" => message)

"""
    frozen_dispatch_scope(net) -> Vector{Dict{String,Any}}
    frozen_dispatch_scope(net, result; t_index=1) -> Vector{Dict{String,Any}}

List why [`frozen_dispatch_equilibrium`](@ref) cannot build the circuit
equations of `net` (with the setpoints of `result`, if given). An empty list
means it can. Each entry has `component`, `id`, a stable `reason` and a
`message`:

- `dc_network_not_modeled`: the case has DC components.
- `custom_formulation`: the result records devices of a custom formulation.
- `infeasible_result`: the result is marked infeasible, so its setpoints
  cannot be pinned.
- `no_voltage_reference`: the case has no voltage source.
- `unsupported_voltage_source`: a source that is not `WYE` or `SINGLE_PHASE`,
  or whose references do not cover its phase terminals.
- `missing_dispatch`: a generator or IBR without a fixed setpoint.
- `transformer_needs_ideal_coupling`: a transformer without a finite
  admittance primitive (zero leakage); see [`ybus_augmented`](@ref).

An entry says only that this construction does not apply. It says nothing
about whether the network has a solution.
"""
frozen_dispatch_scope(net::Dict{String,Any}, result::AbstractDict; t_index::Int=1) =
    first(_fd_result_scope(net, result, t_index))

# Scope of `net` pinned to `result`, and the pinned snapshot (or `nothing`
# when the result cannot be projected).
function _fd_result_scope(net::Dict{String,Any}, result::AbstractDict, t_index::Int)
    working = is_timeseries(net) ? get_snapshot(net, t_index) : net
    reasons = Dict{String,Any}[]
    custom = get(result, "custom_injection", nothing)
    custom isa AbstractDict && !isempty(custom) && push!(reasons, _fd_reason(
        "result", "custom_injection", "custom_formulation",
        "the result records devices of a custom formulation; their equations are not known here"))
    if get(result, "feasible", true) === false
        push!(reasons, _fd_reason("result", "feasible", "infeasible_result",
            "the result is marked infeasible; its setpoints cannot be pinned"))
        append!(reasons, _fd_network_scope(working; require_pinned=false))
        return reasons, nothing
    end
    projected = project_solution(working, Dict{String,Any}(result))
    append!(reasons, _fd_network_scope(projected))
    reasons, projected
end

frozen_dispatch_scope(net::Dict{String,Any}) = _fd_network_scope(net)

function _fd_network_scope(net::Dict{String,Any}; require_pinned::Bool=true)
    reasons = Dict{String,Any}[]
    for key in _FD_UNSUPPORTED_DC
        isempty(get(net, key, Dict())) || push!(reasons, _fd_reason(key, "", "dc_network_not_modeled",
            "the case has `$key` components; the DC network is not part of these equations"))
    end
    sources = get(net, "voltage_source", Dict())
    isempty(sources) && push!(reasons, _fd_reason("voltage_source", "", "no_voltage_reference",
        "the case has no voltage source to fix the reference voltages"))
    for (sid, vs) in sources
        vs isa AbstractDict || continue
        msg = _fd_source_problem(vs)
        msg === nothing || push!(reasons, _fd_reason("voltage_source", string(sid),
            "unsupported_voltage_source", msg))
    end
    if require_pinned
        for comp in ("generator", "ibr"), (id, dev) in get(net, comp, Dict())
            dev isa AbstractDict || continue
            pmin = get(dev, "p_min", nothing); pmax = get(dev, "p_max", nothing)
            qmin = get(dev, "q_min", nothing); qmax = get(dev, "q_max", nothing)
            pinned = pmin isa AbstractVector && !isempty(pmin) && pmin == pmax &&
                     qmin isa AbstractVector && qmin == qmax
            pinned || push!(reasons, _fd_reason(comp, string(id), "missing_dispatch",
                "the $comp has no fixed setpoint (p_min == p_max and q_min == q_max)"))
        end
    end
    xlabels = _xfmr_neutral_labels(net)
    for (subtype, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (xid, x) in sub
            x isa AbstractDict || continue
            try
                subtype == "n_winding" ? nwinding_yprim(x) :
                    transformer_yprim(x, subtype; neutral_labels=xlabels)
            catch err
                err isa ArgumentError || rethrow()
                push!(reasons, _fd_reason("transformer", string(xid),
                    "transformer_needs_ideal_coupling", sprint(showerror, err)))
            end
        end
    end
    reasons
end

function _fd_source_problem(vs)
    cfg = get(vs, "configuration", "WYE")
    cfg in ("WYE", "SINGLE_PHASE") || return "configuration '$cfg' is not WYE or SINGLE_PHASE"
    tm = get(vs, "terminal_map", String[])
    v_mag = get(vs, "v_magnitude", Float64[]); v_ang = get(vs, "v_angle", Float64[])
    isempty(tm) && return "the source has no terminal map"
    length(v_mag) == length(v_ang) && !isempty(v_mag) && length(v_mag) <= length(tm) ||
        return "v_magnitude and v_angle must have equal, nonzero length, at most the terminal count"
    all(x -> x isa Real && isfinite(x), v_mag) && all(x -> x isa Real && isfinite(x), v_ang) ||
        return "the source references must be finite"
    return nothing
end

"""
    frozen_dispatch_equilibrium(net, result; t_index=1, cutoffs=YbusCutoffs(), config=nothing,
                                controllers=:frozen, binding_rtol=1e-4)
        -> FrozenDispatchEquilibrium
    frozen_dispatch_equilibrium(net; cutoffs=YbusCutoffs(), config=nothing)
        -> FrozenDispatchEquilibrium

Build the steady-state circuit equations of `net` with every decision held at
a fixed value. With `result` (from [`solve_opf`](@ref) or any compatible
solver), the generator and IBR dispatch and the free taps are pinned to their
solved values with [`project_solution`](@ref). Without it, every generator and
IBR of `net` must already have fixed bounds (`p_min == p_max`,
`q_min == q_max`), as a projected snapshot has.

Each generator and IBR becomes a constant-power injection on each of its coils
(see [`dispatch_as_loads`](@ref)); a device on a voltage-source bus is dropped,
since the source holds that bus. Loads keep their voltage laws. Voltage-source
terminals, and the declared neutral of a voltage-source bus, are fixed at the
source reference; all other non-earth nodes are free. A control law that
would change a setpoint with voltage (Volt-var, Volt-watt, power factor) is
frozen at the solved point; `provenance["control_profiles_frozen"]` lists the
IBRs concerned.

With `controllers = :droop`, an IBR coil whose Volt-var law monitors the
coil's own voltage draws the law the OPF modeled, as `result` records it
(`modeled_volt_var`), in place of its solved reactive power; a Volt-watt cap
(`modeled_volt_watt`) replaces the solved active power where it binds alone,
within `binding_rtol` of the larger of the cap and the setpoint. A cap that
binds together with `p_max` or the rating, or on a coil with a constant power
factor, is held. `provenance["droop_laws"]`
lists the laws closed (or `not_binding`), and
`provenance["droop_laws_frozen"]` those held, with a reason; see
[Droop laws](@ref operability-droop).

Throws an `ArgumentError` listing every entry of
[`frozen_dispatch_scope`](@ref) when the case is out of scope. `cutoffs` sets
the negligible-line and small-leakage cutoffs as in [`ybus_passive`](@ref).

The result does not depend on the voltages of `result`: use
[`equilibrium_voltages`](@ref) to read them as a candidate solution.
"""
function frozen_dispatch_equilibrium(net::Dict{String,Any}, result::AbstractDict;
                                     t_index::Int=1, cutoffs::YbusCutoffs=YbusCutoffs(),
                                     config=nothing, controllers::Symbol=:frozen,
                                     binding_rtol::Real=1e-4)
    controllers in (:frozen, :droop) || throw(ArgumentError(
        "frozen_dispatch_equilibrium: controllers must be :frozen or :droop, got :$controllers"))
    reasons, projected = _fd_result_scope(net, result, t_index)
    isempty(reasons) || _fd_throw(reasons)
    eq = _frozen_dispatch_equilibrium(projected; cutoffs, config)
    controllers === :droop || return eq
    working = is_timeseries(net) ? get_snapshot(net, t_index) : net
    _fd_close_droop(eq, working, result, Float64(binding_rtol))
end

# ── Droop closures ──────────────────────────────────────────────────────────
#
# Under `controllers = :droop` an IBR coil whose Volt-var law the result
# records (`modeled_volt_var`) draws Q(U) instead of its solved Q, and one
# whose Volt-watt cap binds at the solved point draws P(U) instead of its
# solved P. The law is the one the OPF wrote, smoothing included, so the
# solved voltages still satisfy the equations. Only a law that monitors the
# coil's own voltage is closed: then it is a voltage law of the coil, like a
# load's. Every other law stays frozen, with a reason:
#
#   no_modeled_law          the result has no record of the law (a result from
#                           before the record, or from another solver);
#   relaxed_encoding        droop_encoding = :convex_hull relaxes the law;
#   monitors_other_voltage  an averaged, phase-to-phase or phase-to-ground
#                           reference that is not the coil voltage;
#   coil_not_found          no injection coil with the law's terminals;
#   volt_watt_at_kink       the cap binds together with p_max: P is the
#                           minimum of the two, which has a kink there;
#   rating_binding          the apparent-power rating binds as well, which
#                           ties P to Q (reactive power priority);
#   power_factor_ties_q     the cap binds on a coil with a constant power
#                           factor, whose Q would have to follow P(U).
#
# A Volt-watt cap that does not bind leaves P at its setpoint, which is the
# law there: `not_binding`, listed with the closed laws as not changed.
function _fd_close_droop(eq::FrozenDispatchEquilibrium, net::Dict{String,Any},
                         result::AbstractDict, binding_rtol::Float64)
    closures = copy(eq._closures)
    closed = Dict{String,Any}[]; frozen = Dict{String,Any}[]
    labels = _neutral_labels(net)
    profiles = get(net, "control_profile", Dict())
    records = (q = get(result, "modeled_volt_var", Dict()), p = get(result, "modeled_volt_watt", Dict()))
    encoding = get(get(result, "provenance", Dict()), "droop_encoding", nothing)
    comp_at = Dict((c.load_id, c.positive, c.negative) => k for (k, c) in enumerate(eq.components))
    row_of(bus, t) = t === nothing ? 0 : get(eq.index, (bus, t), -1)
    dropped = Set(get(eq.provenance, "dropped_on_source_bus", String[]))
    V = equilibrium_voltages(eq, result)
    for id in sort!(collect(String, keys(get(net, "ibr", Dict()))))
        inv = net["ibr"][id]
        inv isa AbstractDict || continue
        id in dropped && continue
        laws = _ibr_active_laws(inv, profiles)
        (laws.volt_var === nothing && laws.volt_watt === nothing) && continue
        bus = String(get(inv, "bus", "")); topo = String(get(inv, "topology", "FOUR_LEG"))
        for (idx, (tp, tr)) in enumerate(_ibr_coil_terminals(inv, labels))
            k = get(comp_at, ("inj_$id", (bus, tp), tr === nothing ? nothing : (bus, tr)), 0)
            entry(law, reason) = Dict{String,Any}("ibr" => id, "coil" => idx, "law" => law,
                                                  "reason" => reason)
            p_law = nothing; q_law = nothing
            for (law_name, obj, key, bkey, skey) in
                    (("volt_var", laws.volt_var, :q, "baseline_var", "slope_var_per_V"),
                     ("volt_watt", laws.volt_watt, :p, "baseline_W", "slope_W_per_V"))
                obj === nothing && continue
                if k == 0
                    push!(frozen, entry(law_name, "coil_not_found")); continue
                end
                row = get(get(getfield(records, key), id, Dict()), string(idx), nothing)
                law = _modeled_law(row, bkey, skey)
                if law === nothing
                    push!(frozen, entry(law_name, encoding == "convex_hull" ?
                                                  "relaxed_encoding" : "no_modeled_law"))
                    continue
                end
                spec = obj isa AbstractDict ?
                    _ibr_droop_monitor_terminals(inv, get(obj, "voltage_reference", "PN_PER_PHASE"),
                                                 topo, idx, tp, labels) : nothing
                coil_rows = eq._component_rows[k]
                own = spec !== nothing && length(spec.pairs) == 1 &&
                    let (a, b) = only(spec.pairs), r = (row_of(bus, a), row_of(bus, b))
                        r == coil_rows || reverse(r) == coil_rows
                    end
                if !own
                    push!(frozen, entry(law_name, "monitors_other_voltage")); continue
                end
                if key === :q
                    q_law = law
                    push!(closed, entry(law_name, "closed"))
                    continue
                end
                # Volt-watt: closed only where the cap binds, alone.
                c = eq.components[k]
                P = -c.p_nominal
                (p_, q_) = coil_rows
                U = abs(_fd_coil_voltage(V, p_, q_))
                cap = first(_law_value(law, U))
                tol = binding_rtol * max(abs(cap), abs(law.baseline), 1.0)
                if !(isfinite(U) && isfinite(cap))
                    push!(frozen, entry(law_name, "no_modeled_law"))
                elseif cap - P > tol
                    push!(closed, entry(law_name, "not_binding"))
                else
                    pmax = _fd_coil_entry(inv, "p_max", idx)
                    smax = _fd_coil_entry(inv, "s_max", idx)
                    if laws.constant_pf !== nothing
                        push!(frozen, entry(law_name, "power_factor_ties_q"))
                    elseif pmax !== nothing && pmax - P <= tol
                        push!(frozen, entry(law_name, "volt_watt_at_kink"))
                    elseif smax !== nothing && smax - hypot(P, c.q_nominal) <= tol
                        push!(frozen, entry(law_name, "rating_binding"))
                    else
                        p_law = law
                        push!(closed, entry(law_name, "closed"))
                    end
                end
            end
            (p_law === nothing && q_law === nothing) || (closures[k] = _DroopClosure(id, idx, p_law, q_law))
        end
    end
    provenance = copy(eq.provenance)
    provenance["closure"] = "droop"
    provenance["droop_laws"] = closed
    provenance["droop_laws_frozen"] = frozen
    FrozenDispatchEquilibrium(eq.Y, eq.nodes, eq.index, eq.free, eq.fixed, eq.fixed_voltage,
        eq.components, provenance, eq._component_rows, eq._free_position, closures)
end

_fd_coil_entry(inv, key, idx) = (v = get(inv, key, nothing);
    v isa AbstractVector && idx <= length(v) && v[idx] isa Real && isfinite(v[idx]) ? Float64(v[idx]) : nothing)


function frozen_dispatch_equilibrium(net::Dict{String,Any}; cutoffs::YbusCutoffs=YbusCutoffs(),
                                     config=nothing)
    is_timeseries(net) && throw(ArgumentError(
        "frozen_dispatch_equilibrium: take a snapshot of a time-series case first (get_snapshot)"))
    reasons = frozen_dispatch_scope(net)
    isempty(reasons) || _fd_throw(reasons)
    _frozen_dispatch_equilibrium(net; cutoffs, config)
end

_fd_throw(reasons) = throw(ArgumentError(
    "frozen_dispatch_equilibrium: the case is outside the frozen-dispatch scope:\n" *
    join(("  - $(r["component"]) $(repr(r["id"])): $(r["reason"]): $(r["message"])"
          for r in reasons), "\n")))

function _frozen_dispatch_equilibrium(pinned::Dict{String,Any}; cutoffs, config)
    as_loads = dispatch_as_loads(pinned)
    lin = ybus_linearized(as_loads; cutoffs, config)
    n = length(lin.nodes)

    # Fixed rows: voltage-source references, then the declared bus neutral.
    fixed_value = Dict{Int,ComplexF64}()
    fixed_by = Dict{Int,String}()
    roles = _terminal_roles(as_loads)
    function fix!(node, value, sid)
        i = get(lin.index, node, 0)
        i == 0 && return
        old = get(fixed_value, i, nothing)
        if old !== nothing && !isapprox(old, value; rtol=1e-12, atol=1e-9)
            throw(ArgumentError("frozen_dispatch_equilibrium: node $(node) is fixed to " *
                "$(old) V by voltage source '$(fixed_by[i])' and to $(value) V by '$sid'"))
        end
        fixed_value[i] = value; fixed_by[i] = sid
    end
    source_ids = sort!(collect(String, keys(get(as_loads, "voltage_source", Dict()))))
    for sid in source_ids
        vs = as_loads["voltage_source"][sid]
        bus = string(get(vs, "bus", ""))
        tm = string.(get(vs, "terminal_map", String[]))
        v_mag = Float64.(vs["v_magnitude"]); v_ang = Float64.(vs["v_angle"])
        for (k, t) in enumerate(tm)
            # Terminals past the reference arrays are an already-grounded
            # trailing neutral (validated by the OPF builder): zero volts.
            value = k <= length(v_mag) ? v_mag[k] * cis(v_ang[k]) : 0.0im
            fix!((bus, t), value, sid)
        end
        tn = _declared_bus_neutral(roles, get(get(as_loads, "bus", Dict()), bus, nothing))
        tn === nothing || fix!((bus, string(tn)), 0.0im, sid)
    end
    fixed = sort!(collect(keys(fixed_value)))
    free = setdiff(1:n, fixed)
    free_position = zeros(Int, n)
    for (k, i) in enumerate(free); free_position[i] = k; end

    components = load_components(as_loads)
    rows = Tuple{Int,Int}[(get(lin.index, c.positive, 0),
                           c.negative === nothing ? 0 : get(lin.index, c.negative, 0))
                          for c in components]

    pmeta = get(get(pinned, "_meta", Dict()), "projection", Dict{String,Any}())
    dmeta = get(get(as_loads, "_meta", Dict()), "dispatch_as_loads", Dict{String,Any}())
    provenance = Dict{String,Any}(
        "closure" => "frozen_dispatch",
        "pinned_generators" => collect(String, get(pmeta, "generators", String[])),
        "pinned_ibrs" => collect(String, get(pmeta, "ibrs", String[])),
        "pinned_taps" => collect(String, get(pmeta, "free_taps", String[])),
        "control_profiles_frozen" => collect(String, get(pmeta, "control_profiles_frozen", String[])),
        "injections_as_loads" => collect(String, get(dmeta, "converted", String[])),
        "dropped_on_source_bus" => collect(String, get(dmeta, "dropped_slack", String[])),
        "voltage_sources" => source_ids,
    )
    FrozenDispatchEquilibrium(lin.Y, lin.nodes, lin.index, free, fixed,
        ComplexF64[fixed_value[i] for i in fixed], components, provenance, rows, free_position,
        Union{Nothing,_DroopClosure}[nothing for _ in components])
end

"""
    equilibrium_voltages(eq, result) -> Vector{ComplexF64}
    equilibrium_voltages(eq, voltages::AbstractDict{<:Tuple}) -> Vector{ComplexF64}

The node voltages of a result as a vector in the row order of `eq.nodes`, in
volts, ready for [`equilibrium_residual`](@ref) and
[`equilibrium_jacobian`](@ref). `result` is a result dictionary with a `"bus"`
section (`vr`/`vi` per terminal); `voltages` maps `(bus, terminal)` to a
complex voltage. When aliased terminals share a row, the first one that has a
voltage in sorted order is used. A row with no voltage is `NaN`; the fixed
rows take the source voltage when the input has none.
"""
function equilibrium_voltages(eq::FrozenDispatchEquilibrium, result::AbstractDict)
    first_key = isempty(result) ? nothing : first(keys(result))
    if first_key isa Tuple
        return _fd_voltage_vector(eq, node -> ComplexF64(get(result, node, complex(NaN, NaN))))
    end
    bus_res = _record(result, "bus")
    _fd_voltage_vector(eq, node -> _resid_voltage(bus_res, node))
end

function _fd_voltage_vector(eq::FrozenDispatchEquilibrium, lookup)
    V = fill(complex(NaN, NaN), length(eq.nodes))
    for node in sort!(collect(keys(eq.index)))
        i = eq.index[node]
        (i == 0 || isfinite(V[i])) && continue
        v = lookup(node)
        isfinite(v) && (V[i] = v)
    end
    for (k, i) in enumerate(eq.fixed)
        isfinite(V[i]) || (V[i] = eq.fixed_voltage[k])
    end
    V
end

_fd_check_length(eq, V) = length(V) == length(eq.nodes) || throw(DimensionMismatch(
    "expected a voltage vector of length $(length(eq.nodes)) (one per node of eq.nodes), got $(length(V))"))

_fd_coil_voltage(V, p, q) = (p == 0 ? zero(eltype(V)) : V[p]) - (q == 0 ? zero(eltype(V)) : V[q])

# S̄(a) = P(a) − jQ(a) and its derivative, without the constant-impedance part.
# A droop closure replaces the frozen law it covers: the coil, a negative load,
# draws minus the injected power of the law.
function _fd_conj_power_and_slope(c::LoadComponent, a::Float64,
                                  closure::Union{Nothing,_DroopClosure}=nothing)
    s = 0.0im; ds = 0.0im
    for (law, unit, droop) in ((c.p, 1.0 + 0.0im, closure === nothing ? nothing : closure.p),
                               (c.q, -1.0im, closure === nothing ? nothing : closure.q))
        if droop !== nothing
            f, f1 = _law_value(droop, a)
            s -= unit * f; ds -= unit * f1
            continue
        end
        for t in load_law_terms(law; constant_impedance=false)
            s += unit * t.coefficient * a^t.exponent
            iszero(t.exponent) || (ds += unit * t.coefficient * t.exponent * a^(t.exponent - 1))
        end
    end
    s, ds
end

"""
    equilibrium_residual(eq, V) -> Vector{ComplexF64}

The current, in amperes, that leaves each free node of `eq` into the network
and the devices at the node voltages `V` (a vector over `eq.nodes`, in volts),
in the order of `eq.free`. Kirchhoff's current law at the free nodes is
`equilibrium_residual(eq, V) == 0`.

The fixed rows are not part of the residual: their current is the source's,
which is free. `V` should hold the source voltages there (as
[`equilibrium_voltages`](@ref) fills them); the function uses the values it is
given. A coil with zero voltage across it and a nonzero non-constant-impedance
law draws an undefined current: its rows are `NaN`.
"""
function equilibrium_residual(eq::FrozenDispatchEquilibrium, V::AbstractVector{<:Number})
    _fd_check_length(eq, V)
    Vc = ComplexF64.(V)
    F = eq.Y * Vc
    for (k, (c, (p, q))) in enumerate(zip(eq.components, eq._component_rows))
        u = _fd_coil_voltage(Vc, p, q)
        a = abs(u)
        s, _ = _fd_conj_power_and_slope(c, a, eq._closures[k])
        iszero(s) && continue
        I = a > 0 ? s / conj(u) : complex(NaN, NaN)
        p == 0 || (F[p] += I)
        q == 0 || (F[q] -= I)
    end
    F[eq.free]
end

"""
    equilibrium_jacobian(eq, V) -> SparseMatrixCSC{Float64,Int}

The Jacobian of [`equilibrium_residual`](@ref) at the node voltages `V`, as a
real matrix of size `2m × 2m` with `m = length(eq.free)`. Rows are
`[real(F); imag(F)]` and columns `[real(V_free); imag(V_free)]`, both in the
order of `eq.free`. Units are siemens.

The residual is not complex-differentiable (it contains conjugates), so the
Jacobian is given in rectangular real coordinates. The constant-impedance part
of the network and the loads contributes the real form `[G -B; B G]` of `Y`;
each other load coil contributes the derivative of its current law, which
depends on the load model. A coil with zero voltage across it and a nonzero
law gives `NaN` entries.
"""
function equilibrium_jacobian(eq::FrozenDispatchEquilibrium, V::AbstractVector{<:Number})
    _fd_check_length(eq, V)
    Vc = ComplexF64.(V)
    m = length(eq.free)
    pos = eq._free_position
    I = Int[]; J = Int[]; X = Float64[]
    # Real form of a complex coefficient w = ∂F_r/∂(Re v_c) + j·…, given as the
    # 2×2 block [a11 a12; a21 a22] from free row r to free column c.
    function block!(r, c, a11, a12, a21, a22)
        push!(I, r);     push!(J, c);     push!(X, a11)
        push!(I, r);     push!(J, c + m); push!(X, a12)
        push!(I, r + m); push!(J, c);     push!(X, a21)
        push!(I, r + m); push!(J, c + m); push!(X, a22)
    end
    rows, cols, vals = findnz(eq.Y)
    for (i, j, y) in zip(rows, cols, vals)
        r = pos[i]; c = pos[j]
        (r == 0 || c == 0) && continue
        block!(r, c, real(y), -imag(y), imag(y), real(y))
    end
    for (kc, (cmp, (p, q))) in enumerate(zip(eq.components, eq._component_rows))
        u = _fd_coil_voltage(Vc, p, q)
        a = abs(u)
        s, ds = _fd_conj_power_and_slope(cmp, a, eq._closures[kc])
        (iszero(s) && iszero(ds)) && continue
        if a > 0
            A = ds / (2a)
            B = ds * u / (2a * conj(u)) - s / conj(u)^2
            dr = A + B; di = im * (A - B)
            g11, g12, g21, g22 = real(dr), real(di), imag(dr), imag(di)
        else
            g11 = g12 = g21 = g22 = NaN
        end
        for (row, srow) in ((p, 1.0), (q, -1.0)), (col, scol) in ((p, 1.0), (q, -1.0))
            r = row == 0 ? 0 : pos[row]; c = col == 0 ? 0 : pos[col]
            (r == 0 || c == 0) && continue
            k = srow * scol
            block!(r, c, k * g11, k * g12, k * g21, k * g22)
        end
    end
    sparse(I, J, X, 2m, 2m)
end
