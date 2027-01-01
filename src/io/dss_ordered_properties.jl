# io/dss_ordered_properties.jl
#
# OpenDSS properties whose effect depends on the order in which the deck states
# them, or that PowerIO carries into the BMOPF output with another value.
#
# - The steps of a capacitor (`kvar`, `cuf`, `numsteps`, `states`) and the
#   allocated power of a load (`xfkva`, `allocationfactor`): the last statement
#   wins, and `numsteps` splits only a `kvar` stated before it. PowerIO keeps
#   the last value of each property and not their order, except for an element
#   it has no record for. `_dss_ordered_properties` uses that.
# - The reactive limits of a generator that runs at a fixed reactive power.
# - The neutral impedance of a load, which is only judged here, not imported.
#
# A form these functions do not read keeps its fields in the import gate.

const _DSS_CAPACITOR_STEP_FIELDS = ("cuf", "numsteps", "states")
const _DSS_LOAD_ALLOCATION_FIELDS = ("xfkva", "allocationfactor")
const _DSS_LOAD_NEUTRAL_FIELDS = ("rneut", "xneut")

# Properties a capacitor may state besides the ones `_dss_capacitor_bank` reads.
# They do not change its admittance, or the shunt record holds their effect.
# `basefreq`, `r`, `xl`, `harm` and `cmatrix` do change it and are not listed.
const _DSS_CAPACITOR_OTHER_PROPERTIES = ("bus1", "bus2", "phases", "kv", "conn", "enabled",
    "normamps", "emergamps", "faultrate", "pctperm", "repair", "spectrum")

_dss_states_any(item, fields) = any(f -> _powerio_extra(item, f) !== nothing, fields)

# The files PowerIO read, by path relative to the deck, or `nothing` if one of
# them is not what PowerIO read.
function _dss_source_files(path, module_)
    files = Dict{String,Vector{UInt8}}()
    for source in module_.sources
        root = startswith(source.id, "/")
        file = root ? path : joinpath(dirname(path), source.id)
        isfile(file) || return nothing
        bytes = read(file)
        length(bytes) == source.byte_length || return nothing
        files[root ? basename(path) : source.id] = bytes
    end
    return haskey(files, basename(path)) ? files : nothing
end

"""
    _dss_ordered_properties(path, dn) -> Dict{Tuple{String,String},Vector{Tuple{String,String}}}

The properties of the capacitors with steps or a capacitance, and of the loads
with an allocated power, by `(class, name)`, in the order OpenDSS reads them.

PowerIO resolves names, abbreviations, `like=` and later edits, and gives the
result in order for an element that it has no record for. This function has it
read the deck a second time, from memory, with an edit at the end that makes the
elements in question such elements: a second bus for a capacitor, and for a load
`enabled=no`, which PowerIO handles this way from 0.12.8. An element that cannot
be read this way is absent from the result. The files on disk are not changed,
and a deck without such an element is not read again.
"""
function _dss_ordered_properties(path, dn)
    ordered = Dict{Tuple{String,String},Vector{Tuple{String,String}}}()
    edits = String[]; asked = Set{Tuple{String,String}}()
    function ask!(class, item, edit)
        name = lowercase(string(item.name))
        occursin(r"^[^\s\"'(){}\[\],=!]+$", name) || return
        push!(edits, "Edit $class.$name $edit"); push!(asked, (class, name))
    end
    for item in dn.data.shunts
        _dss_states_any(item, _DSS_CAPACITOR_STEP_FIELDS) || continue
        ask!("capacitor", item, "bus2=_bmopf_order_probe.1.2.3")
    end
    if _dss_state_resolved(dn)
        for item in dn.data.loads
            _dss_states_any(item, _DSS_LOAD_ALLOCATION_FIELDS) || continue
            ask!("load", item, "enabled=no")
        end
    end
    isempty(edits) && return ordered
    files = _dss_source_files(path, dn.module_)
    files === nothing && return ordered
    root = basename(path)
    files[root] = vcat(files[root], codeunits("\n" * join(edits, "\n") * "\n"))
    probe = try
        collection = PowerIO.InputCollection(files)
        result = PowerIO.parse(collection, (primary=root, format="dss", operation="parse"))
        _powerio_audit_input(getproperty(result, :module))
    catch err
        err isa Union{PowerIO.PowerIOError,ArgumentError} || rethrow()
        return ordered
    end
    for object in get(probe.data, :untyped, [])
        key = (lowercase(string(object.class)), lowercase(string(object.name)))
        # The edit added the last property, and PowerIO repeats `enabled=no`.
        key in asked && (ordered[key] = _dss_object_properties(object))
    end
    return ordered
end

# The numbers of an OpenDSS array or scalar, or `nothing` for any other text,
# such as an expression or a file name.
function _dss_numbers(text)
    values = [tryparse(Float64, part) for part in split(text, r"[\s,|\[\](){}\"']+"; keepempty=false)]
    isempty(values) || any(v -> v === nothing || !isfinite(v), values) ? nothing : Float64.(values)
end

"""
    _dss_capacitor_bank(properties) -> Union{Nothing,NamedTuple}

`(kvar, cuf, steps)`: the rating of the capacitor steps that are on, summed, and
their number. One of `kvar` and `cuf` is `nothing`. `properties` are in the order of the deck. Returns `nothing` if the
bank is stated in a form that is not read here.

As measured with OpenDSS:

- The last of `kvar` and `cuf` defines the bank; without either it has 1200 kvar.
- `numsteps` on a bank of one step divides the `kvar` stated so far over the
  steps, gives every step the `cuf` stated so far, and switches all steps on. A
  `kvar` or `cuf` after it is not divided.
- With `kvar`, every step has the value of the first entry; the others are not
  used. With `cuf`, each step has its own entry, and 0 if there is none.
- `states` switches the steps that exist when it is read. A step without an entry
  is off.
"""
function _dss_capacitor_bank(properties)
    kvar = 1200.0; cuf = [0.0]; by_cuf = false; on = [true]
    for (name, text) in properties
        name in _DSS_CAPACITOR_OTHER_PROPERTIES && continue
        name in ("kvar", _DSS_CAPACITOR_STEP_FIELDS...) || return nothing
        values = _dss_numbers(text)
        values === nothing && return nothing
        steps = length(on)
        pad(entries) = [get(entries, k, 0.0) for k in 1:steps]
        if name == "kvar"
            kvar = values[1]; by_cuf = false
        elseif name == "cuf"
            cuf = pad(values); by_cuf = true
        elseif name == "states"
            all(in((0.0, 1.0)), values) || return nothing
            on = pad(values) .== 1.0
        else
            n = values[1]
            length(values) == 1 && isinteger(n) && 1 <= n <= 100 || return nothing
            # A second change keeps some steps and adds others; not read here.
            steps == 1 || return nothing
            kvar /= n; cuf = fill(cuf[1], Int(n)); on = fill(true, Int(n))
        end
    end
    return by_cuf ? (kvar=nothing, cuf=sum(cuf[on]; init=0.0), steps=count(on)) :
                    (kvar=kvar * count(on), cuf=nothing, steps=count(on))
end

# Susceptance in siemens of one coil of an OpenDSS capacitor or shunt reactor
# of `kvar`, or `nothing`. OpenDSS gives a wye coil of a two- or three-phase
# bank `kv/√3`, and any other coil `kv`. A two-phase delta bank is not judged.
function _dss_rated_coil_susceptance(item, kvar)
    kv = _powerio_float(something(_powerio_extra(item, "kv"), 12.47))
    phases = _dss_shunt_phases(item)
    (kv === nothing || kvar === nothing || phases === nothing) && return nothing
    delta = _dss_shunt_is_delta(item)
    kv > 0 && !(delta && phases == 2) || return nothing
    coil = (!delta && phases in (2, 3) ? kv / sqrt(3) : kv) * 1e3
    return kvar * 1e3 / phases / coil^2
end

function _dss_shunt_phases(item)
    phases = _powerio_float(something(_powerio_extra(item, "phases"), 3))
    phases !== nothing && phases >= 1 && isinteger(phases) ? Int(phases) : nothing
end

_dss_shunt_is_delta(item) =
    startswith(lowercase(string(something(_powerio_extra(item, "conn"), "wye"))), r"d|ll")

# Whether a shunt record has susceptance `b` on every coil of `item`.
function _dss_shunt_has_coil_susceptance(item, record, b)
    record isa AbstractDict && b !== nothing || return false
    phases = _dss_shunt_phases(item)
    phases === nothing && return false
    n = length(get(record, "terminal_map", []))
    three_phase_delta = _dss_shunt_is_delta(item) && phases == 3
    # Each terminal of a three-phase delta bank has two coils.
    diagonal = three_phase_delta ? 2b : b
    B(i, j) = _shunt_susceptance(record, i, j)
    close(x, y) = isapprox(x, y; rtol=_DSS_RATED_SHUNT_RTOL)
    n >= phases && all(i -> close(B(i, i), diagonal), 1:phases) || return false
    return !three_phase_delta || all(close(B(i, j), -b) for i in 1:3, j in 1:3 if i != j)
end

# Whether the deck sets a solution frequency other than the base frequency of its
# elements. PowerIO reports the solution frequency as `base_frequency` in that case.
function _dss_solves_off_base_frequency(dn)
    last_option(prefix, default) = foldl(get(dn.data, :options, []); init=default) do found, (name, value)
        startswith(lowercase(string(name)), prefix) ? _powerio_float(value) : found
    end
    base = last_option("defaultb", 60.0)
    return last_option("fr", base) != base
end

function _dss_controlled_capacitors(dn)
    commands = _dss_state_commands(dn)
    names = Set{String}()
    for object in get(dn.data, :untyped, [])
        lowercase(string(object.class)) == "capcontrol" || continue
        properties = _dss_object_properties(object)
        _dss_object_is_disabled("capcontrol", lowercase(string(object.name)), properties, commands) && continue
        target = _dss_last_property(properties, "capacitor")
        target === nothing || push!(names, lowercase(target))
    end
    return names
end

"""
    _restore_dss_capacitor_steps!(net, dn, ordered, repairs) -> Dict{String,Float64}

Give each shunt that stands for a capacitor with `cuf`, `numsteps` or `states`
the susceptance of the steps that OpenDSS has on. PowerIO writes the first
`kvar`, or the default of 1200 kvar, for all of them. Returns the susceptance of
one coil by capacitor name.

A capacitor is skipped, and its fields stay in the import gate, if its properties
are in a form [`_dss_capacitor_bank`](@ref) does not read, it is a delta bank with
more than one step on, for which OpenDSS does not use the sum of the steps, a
`CapControl` may switch it, the deck solves off its base frequency, or PowerIO's
record is not the one this correction starts from.
"""
function _restore_dss_capacitor_steps!(net, dn, ordered, repairs)
    restored = Dict{String,Float64}()
    _dss_solves_off_base_frequency(dn) && return restored
    shunts = get(net, "shunt", Dict{String,Any}())
    controlled = _dss_controlled_capacitors(dn)
    for item in dn.data.shunts
        name = lowercase(string(item.name))
        properties = get(ordered, ("capacitor", name), nothing)
        (properties === nothing || name in controlled) && continue
        _dss_states_any(item, _DSS_CAPACITOR_STEP_FIELDS) || continue
        bank = _dss_capacitor_bank(properties)
        bank === nothing && continue
        # Measured: OpenDSS adds the first step of a delta bank again with every
        # further one that is on, so two equal steps give 1.5 times their sum.
        bank.steps > 1 && _dss_shunt_is_delta(item) && continue
        # What PowerIO wrote: the first entry of the last `kvar`.
        text = something(_dss_last_property(properties, "kvar"), "1200")
        emitted = _dss_rated_coil_susceptance(item, first(something(_dss_numbers(text), (nothing,))))
        b = bank.cuf === nothing ? _dss_rated_coil_susceptance(item, bank.kvar) :
            2pi * Float64(dn.data.base_frequency) * bank.cuf * 1e-6
        record = get(shunts, name, nothing)
        (emitted === nothing || b === nothing || iszero(emitted)) && continue
        _dss_shunt_has_coil_susceptance(item, record, emitted) || continue
        restored[name] = b
        b == emitted && continue
        for key in keys(record)
            startswith(key, "B_") && (record[key] = iszero(record[key]) ? 0.0 : record[key] / emitted * b)
        end
        push!(repairs, Dict{String,Any}("component" => "shunt.$name",
            "rule" => "dss_capacitor_steps_that_are_on",
            "kvar" => bank.kvar, "cuf" => bank.cuf,
            "emitted_coil_susceptance_S" => emitted, "restored_coil_susceptance_S" => b))
    end
    return restored
end

"""
    _dss_allocated_power(properties) -> Union{Nothing,NamedTuple}

`(kw, kvar)` of an OpenDSS load that states `xfkva`. `properties` are in the order
of the deck. Returns `nothing` for a form that is not read here.

As measured with OpenDSS, `xfkva` and `allocationfactor` (0.5 by default) each set
the active power to `xfkva · allocationfactor · |pf|` with the `pf` stated so far
(0.88 by default). A `kw` after them replaces it. The reactive power follows from
the last `pf`, with its sign, or is the `kvar` stated after the active power. The
result for a `kvar` before one of the others depends on whether both are in one
command, which the properties do not show.
"""
function _dss_allocated_power(properties)
    read = ("kw", "kvar", "pf", _DSS_LOAD_ALLOCATION_FIELDS...)
    any(p -> p[1] in ("", "kva", "kwh", "kwhdays", "cfactor"), properties) && return nothing
    kw = 10.0; kvar = nothing; pf = 0.88; xfkva = 0.0; factor = 0.5
    for (name, text) in properties
        name in read || continue
        kvar === nothing || return nothing
        value = tryparse(Float64, strip(text))
        value !== nothing && isfinite(value) || return nothing
        if name == "kw"
            kw = value
        elseif name == "kvar"
            kvar = value
        elseif name == "pf"
            0 < abs(value) <= 1 || return nothing
            pf = value
        else
            name == "xfkva" ? (xfkva = value) : (factor = value)
            value > 0 || return nothing
            xfkva > 0 && (kw = xfkva * factor * abs(pf))
        end
    end
    xfkva > 0 || return nothing
    return (kw=kw, kvar=something(kvar, kw * copysign(tan(acos(abs(pf))), pf)))
end

"""
    _restore_dss_allocated_loads!(net, dn, ordered, repairs, second_coils) -> Set{String}

Give each load that states `xfkva` the power OpenDSS allocates to it, where
PowerIO writes the stated or default `kw`. Returns the names of the loads whose
power is now the one of OpenDSS. Left in the import gate are a load
[`_dss_allocated_power`](@ref) cannot read, a load with a time series, and every
load of a deck that sets `allocationfactors` or runs `AllocateLoads`.
"""
function _restore_dss_allocated_loads!(net, dn, ordered, repairs, second_coils)
    restored = Set{String}()
    any(o -> lowercase(string(o[1])) == "allocationfactors", get(dn.data, :options, [])) && return restored
    any(c -> lowercase(string(c[1])) == "allocateloads", get(dn.data, :commands, [])) && return restored
    for item in dn.data.loads
        name = lowercase(string(item.name))
        properties = get(ordered, ("load", name), nothing)
        properties === nothing && continue
        power = _dss_allocated_power(properties)
        power === nothing && continue
        records = _dss_load_records(net, item, second_coils)
        isempty(records) && continue
        all(r -> _load_has_aligned_nominals(r[2]) && !haskey(r[2], "time_series"), records) || continue
        push!(restored, name)
        coils = sum(length(load["p_nom"]) for (_, load, _) in records)
        p, q = power.kw * 1e3 / coils, power.kvar * 1e3 / coils
        for (id, load, _) in records
            all(isapprox(p), load["p_nom"]) && all(isapprox(q), load["q_nom"]) && continue
            push!(repairs, Dict{String,Any}("component" => "load.$id",
                "rule" => "dss_load_allocated_from_transformer_rating",
                "emitted_p_nom" => load["p_nom"], "emitted_q_nom" => load["q_nom"],
                "restored_p_nom" => p, "restored_q_nom" => q))
            load["p_nom"] = fill(p, length(load["p_nom"]))
            load["q_nom"] = fill(q, length(load["q_nom"]))
        end
    end
    return restored
end

# OpenDSS runs a generator of model 1 at its `kw` and the reactive power of its
# `pf` or `kvar`, also where that lies outside `minkvar` and `maxkvar`: those act
# on a voltage-controlled generator only. PowerIO makes them the range of the
# reactive power, and leaves the range open at an end the deck does not state.
function _fix_dss_generator_reactive_power!(net, dn, repairs)
    generators = get(net, "generator", Dict{String,Any}())
    for item in dn.data.generators
        limits = (get(item, :q_min, nothing), get(item, :q_max, nothing))
        all(isnothing, limits) && continue
        _powerio_float(something(_powerio_extra(item, "model"), 1)) == 1 || continue
        name = lowercase(string(item.name))
        record = get(generators, name, nothing)
        record isa AbstractDict || continue
        q = Float64.(item.q_nom)
        (isempty(q) || length(q) != length(get(record, "p_max", []))) && continue
        record["q_min"] = copy(q); record["q_max"] = copy(q)
        push!(repairs, Dict{String,Any}("component" => "generator.$name",
            "rule" => "dss_generator_model_1_has_fixed_reactive_power",
            "deck_q_min" => limits[1] === nothing ? nothing : Float64.(limits[1]),
            "deck_q_max" => limits[2] === nothing ? nothing : Float64.(limits[2]),
            "restored_q" => copy(q)))
    end
    return net
end

"""
    _dss_loads_without_neutral_impedance(net, dn, second_coils) -> Set{String}

Names of the loads that state `rneut` or `xneut` without any effect in OpenDSS: a
delta load, a negative `rneut` (the default, so also `xneut` alone), and a load
whose last conductor is grounded already.

Any other neutral impedance stays in the gate, because OpenDSS has no single value
for it. It adds `1/(rneut + j·xneut)` from the last conductor to earth in the
primitive admittance, and `Set mode=direct` uses that. An iterated solution
subtracts it again as part of the load's compensation current: where it converges,
the voltages are those without the impedance.
"""
function _dss_loads_without_neutral_impedance(net, dn, second_coils)
    names = Set{String}()
    for item in dn.data.loads
        _dss_states_any(item, _DSS_LOAD_NEUTRAL_FIELDS) || continue
        r = _powerio_float(something(_powerio_extra(item, "rneut"), -1))
        records = _dss_load_records(net, item, second_coils)
        (r === nothing || isempty(records)) && continue
        returns_to_ground = all(records) do (_, load)
            grounded = get(net["bus"][load["bus"]], "perfectly_grounded_terminals", [])
            last(load["terminal_map"]) in grounded
        end
        (r < 0 || _dss_shunt_is_delta(item) || returns_to_ground) &&
            push!(names, lowercase(string(item.name)))
    end
    return names
end

"""
    _restore_dss_ordered_properties!(net, dn, path, second_coils) -> NamedTuple

Run the corrections of this file, record them in `_meta["powerio_intake_repairs"]`
and return what the source field ledger needs: `capacitors` (the coil susceptance
the network now holds, by name), `loads` (names whose allocated power it holds) and
`neutrals` (names whose neutral impedance has no effect).
"""
function _restore_dss_ordered_properties!(net, dn, path, second_coils)
    repairs = Dict{String,Any}[]
    ordered = _dss_ordered_properties(path, dn)
    held = (capacitors=_restore_dss_capacitor_steps!(net, dn, ordered, repairs),
            loads=_restore_dss_allocated_loads!(net, dn, ordered, repairs, second_coils),
            neutrals=_dss_loads_without_neutral_impedance(net, dn, second_coils))
    _fix_dss_generator_reactive_power!(net, dn, repairs)
    isempty(repairs) || append!(get!(get!(net, "_meta", Dict{String,Any}()),
        "powerio_intake_repairs", Dict{String,Any}[]), repairs)
    return held
end
