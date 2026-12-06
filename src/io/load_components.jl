# io/load_components.jl
#
# A read-only, public view of how the engine decomposes each load: one
# component per coil, with the terminal pair it connects and the law that gives
# its power as a function of the voltage across it. It wraps the sub-load
# decomposition shared by `ybus_linearized` and the OPF load constraints, so
# the three always agree.

"""
    LoadVoltageLaw

How the active or reactive power of one load component depends on the
magnitude `|v|` of the voltage across it, in volts:

    value(|v|) = constant + linear * |v| + quadratic * |v|^2

or, when `exponential` is set (then the three polynomial terms are zero),

    value(|v|) = exponential.scale * (|v| / v_nominal)^exponential.exponent

with `v_nominal` taken from the owning [`LoadComponent`](@ref).

# Fields
- `constant`: the constant-power part, in W or var.
- `linear`: the constant-current part, in W/V or var/V.
- `quadratic`: the constant-impedance part, in W/V² or var/V².
- `exponential`: `nothing`, or `(scale, exponent)` for an exponential load
  whose exponent is not 0, 1, or 2. Those three exponents are stored as the
  equivalent polynomial term.

A ZIP load fills the three polynomial terms from its fractions; a
constant-power load has only `constant`.
"""
struct LoadVoltageLaw
    constant::Float64
    linear::Float64
    quadratic::Float64
    exponential::Union{Nothing,@NamedTuple{scale::Float64, exponent::Float64}}
end

"""
    LoadComponent

One coil of a load: the part connected between two terminals.

A `WYE` load has one component per phase, from the phase terminal to the
load's neutral terminal. A `DELTA` load has one per line-to-line coil. A
two-terminal `SINGLE_PHASE` load has one.

# Fields
- `load_id`: the key of the load in `net["load"]`.
- `index`: the position of this coil in the load's `p_nom` and `q_nom`.
- `positive`, `negative`: the `(bus, terminal)` pair the coil connects. Power
  is drawn by a current that flows from `positive` to `negative`. `negative`
  is `nothing` when the load names no return terminal, so that the coil
  returns to the earth reference.
- `p_nominal`, `q_nominal`: nominal active and reactive power, in W and var.
- `v_nominal`: the nominal voltage across the coil, in volts, or `nothing` for
  a constant-power load, whose law does not depend on it.
- `p`, `q`: the [`LoadVoltageLaw`](@ref) of the active and reactive power.

Obtain components with [`load_components`](@ref). Evaluate them with
[`load_power`](@ref) and [`load_admittance`](@ref).
"""
struct LoadComponent
    load_id::String
    index::Int
    positive::Tuple{String,String}
    negative::Union{Tuple{String,String},Nothing}
    p_nominal::Float64
    q_nominal::Float64
    v_nominal::Union{Float64,Nothing}
    p::LoadVoltageLaw
    q::LoadVoltageLaw
end

function _load_voltage_law(term::NamedTuple)
    exponential = term.nl === nothing ? nothing :
        (scale = Float64(term.nl[1]), exponent = Float64(term.nl[2]))
    LoadVoltageLaw(term.cc, term.cs, term.cW, exponential)
end

const _LOAD_COMPONENT_CONFIGURATIONS = ("WYE", "DELTA", "SINGLE_PHASE")
const _LOAD_COMPONENT_MODELS = ("constant_power", "constant_impedance",
                                "constant_current", "zip", "exponential")

"""
    load_components(net) -> Vector{LoadComponent}
    load_components(net, load_id) -> Vector{LoadComponent}

Return the coils of every load of `net`, or of one load, with their terminal
pairs and voltage laws. Loads are visited in sorted order of their ids.

This is the decomposition the engine itself uses: [`ybus_linearized`](@ref)
folds the same components, and the OPF builds its load constraints from them.
The network is read and not modified.

`net` must be a single snapshot in SI units. For a time-series case, take a
snapshot first with [`get_snapshot`](@ref).

Throws an `ArgumentError` when `load_id` is not a load of `net`, when a
load's `configuration` is not `WYE`, `DELTA`, or `SINGLE_PHASE`, or when its
`model` is not `constant_power`, `constant_impedance`, `constant_current`,
`zip`, or `exponential`. A load whose
model needs a nominal voltage and has none, or whose delta coils cannot be
resolved, raises the error of the underlying check.

# Examples
```julia
for component in BMOPFTools.load_components(net)
    s = BMOPFTools.load_power(component, 230.0)
    println(component.load_id, "[", component.index, "] draws ", s, " VA at 230 V")
end
```
"""
function load_components(net::Dict{String,Any}, load_id::AbstractString)
    loads = get(net, "load", Dict{String,Any}())
    haskey(loads, load_id) ||
        throw(ArgumentError("no load \"$load_id\" in the network"))
    load = loads[load_id]
    configuration = uppercase(string(get(load, "configuration", "WYE")))
    configuration in _LOAD_COMPONENT_CONFIGURATIONS || throw(ArgumentError(
        "load \"$load_id\" has configuration \"$configuration\"; supported " *
        "configurations are " * join(_LOAD_COMPONENT_CONFIGURATIONS, ", ")))
    model = string(get(load, "model", "constant_power"))
    model in _LOAD_COMPONENT_MODELS || throw(ArgumentError(
        "load \"$load_id\" has model \"$model\"; supported models are " *
        join(_LOAD_COMPONENT_MODELS, ", ")))
    constant_power = model == "constant_power"
    components = LoadComponent[]
    for (index, sub) in enumerate(_load_subloads(load, net; id=load_id))
        push!(components, LoadComponent(String(load_id), index, sub.pos, sub.neg,
            sub.p0, sub.q0, constant_power ? nothing : sub.Vnom,
            _load_voltage_law(sub.pt), _load_voltage_law(sub.qt)))
    end
    components
end

function load_components(net::Dict{String,Any})
    components = LoadComponent[]
    for load_id in sort!(collect(keys(get(net, "load", Dict{String,Any}()))))
        append!(components, load_components(net, load_id))
    end
    components
end

# The terms are summed in the order `ybus_linearized` uses, so that the two
# give the same floating-point result, not only the same value.
function _load_law_value(law::LoadVoltageLaw, voltage::Real, v_nominal,
                         constant_impedance::Bool)
    if law.exponential !== nothing
        return law.exponential.scale * (voltage / v_nominal)^law.exponential.exponent
    end
    constant_impedance ?
        law.constant + law.quadratic * voltage^2 + law.linear * voltage :
        law.constant + law.linear * voltage
end

"""
    load_power(component, voltage; constant_impedance=true) -> Complex

The complex power `P + jQ`, in VA, that `component` draws when the magnitude of
the voltage across it is `voltage`, in volts.

With `constant_impedance=false` the constant-impedance part (the term in
`|v|^2`) is left out. That is the part of the load that is *not* represented by
[`load_admittance`](@ref), so the two together reproduce the whole load:

    load_power(c, v) == load_power(c, v; constant_impedance=false) +
                        conj(load_admittance(c)) * v^2

The result has the number type of `voltage`: a `Float64` voltage gives a
`ComplexF64`, and a dual number passes through, so the function can be
differentiated automatically. A `NaN` voltage gives a `NaN` result, so that a
diverged operating point can be recorded without a special case. Throws an
`ArgumentError` for a negative or infinite `voltage`.
"""
function load_power(component::LoadComponent, voltage::Real; constant_impedance::Bool=true)
    isnan(voltage) || (isfinite(voltage) && voltage >= 0) || throw(ArgumentError(
        "voltage magnitude must be finite and nonnegative, got $voltage"))
    v = float(voltage)
    complex(_load_law_value(component.p, v, component.v_nominal, constant_impedance),
            _load_law_value(component.q, v, component.v_nominal, constant_impedance))
end

"""
    load_admittance(component) -> ComplexF64

The admittance, in siemens, of the constant-impedance part of `component`. A
shunt of this admittance between `component.positive` and `component.negative`
draws exactly that part of the load at any voltage. It is zero for a load with
no constant-impedance part.
"""
load_admittance(component::LoadComponent) =
    complex(component.p.quadratic, -component.q.quadratic)
