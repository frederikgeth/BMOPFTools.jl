# lineconstants/stranded.jl
#
# The conductor's own impedance from its construction: the calculation layer
# between a conductor catalog's primitive data (stranding, diameter, DC
# resistance) and the wire parameters Carson's equations take (GMR, AC
# resistance). Kept apart from the catalog so that this model can be
# replaced (finite elements, LineCableModels.jl) without touching the data.
#
# Two models, each with a stated domain:
#
# - GMR of concentric-lay stranding: the geometric mean distance among the
#   conducting strands, each carrying an equal share of the current (equal
#   wires of one material in parallel), the self-distance of a strand being
#   e^(-1/4) times its radius. A steel core carries a few percent of the
#   current and is left out, as in the conventional stranded-conductor GMR.
#   Strand lay (helix) and the current redistribution of skin and proximity
#   effect are neglected.
#
# - AC resistance: the exact skin effect of a round tube (solid when the inner
#   radius is zero) with the conductivity that reproduces the conductor's DC
#   resistance over the tube's cross-section, computed by dividing the tube
#   into thin coaxial shells of equal area and solving their coupled
#   impedances. The shell count is chosen so the discretization error is far
#   below the precision of any published resistance.
#
# Outside the domain each model returns `nothing` with a reason, so callers
# can fall back explicitly: magnetic conductors (steel, aluminum-clad steel),
# whose internal inductance and resistance depend on permeability and current;
# mixed-material single layers, whose strand arrangement standards do not fix;
# and what the core magnetization of steel-cored conductors with an odd number
# of aluminum layers changes (the internal inductance with one layer, the AC
# resistance with one or three), unless the caller accepts the nonmagnetic
# values explicitly.

# Wires in a centered concentric steel or homogeneous core: 1, 7, 19, 37
# wires span 1, 3, 5, 7 wire diameters.
const _CORE_SPAN = Dict(1 => 1, 7 => 3, 19 => 5, 37 => 7)
const _INCH = 0.0254

"""
    _parse_stranding(s) -> Vector{Tuple{Int,Float64}}

Wire counts and diameters [m] of a printed stranding: `"7/4.75"` (count /
diameter in mm) or `"26x0.1013 + 7x0.0788"` (count x diameter in inches), the
first group the conducting wires, an optional second group (after `+`) the
reinforcing core.
"""
function _parse_stranding(s::AbstractString)
    groups = Tuple{Int,Float64}[]
    for part in split(s, '+')
        p = strip(part)
        m = match(r"^(\d+)\s*([/x])\s*([0-9.]+)$", p)
        m === nothing && throw(ArgumentError("cannot read stranding group '$p' in '$s'"))
        scale = m.captures[2] == "/" ? 1e-3 : _INCH
        push!(groups, (parse(Int, m.captures[1]), scale * parse(Float64, m.captures[3])))
    end
    1 <= length(groups) <= 2 || throw(ArgumentError("stranding '$s' has more than two groups"))
    groups
end

"""
    _strand_layers(stranding) -> NamedTuple

Concentric-lay geometry of a stranding: `layers`, a vector of `(n, radius,
wire_diameter)` for the conducting wires (radius of the layer's wire centers);
`core_radius`, the outer radius of a reinforcing core (0 for a homogeneous
conductor); `n_conducting_layers`; and `reason`, `nothing` or why the
geometry is outside the model's domain (then `layers` is empty).

Homogeneous conductors are centered (1, 6, 12, ... wires) or three wires in
contact. Around a core, each aluminum layer holds six more wires than the
one inside it, and the first layer holds as many as fit on its circle or
fewer: the arrangement of the standards' common constructions (6/1, 26/7,
30/7, 45/7, 54/7, ...).
"""
function _strand_layers(stranding::AbstractString)
    g = _parse_stranding(stranding)
    out(layers, rc, nl, reason) = (layers = layers, core_radius = rc,
                                   n_conducting_layers = nl, reason = reason)
    if length(g) == 1
        n, d = g[1]
        n == 1 && return out([(1, 0.0, d)], 0.0, 1, nothing)
        n == 3 && return out([(3, d / sqrt(3), d)], 0.0, 1, nothing)
        layers = [(1, 0.0, d)]
        rem, k = n - 1, 1
        while rem > 0
            push!(layers, (6k, k * d, d))
            rem -= 6k
            k += 1
        end
        rem == 0 || return out(Tuple{Int,Float64,Float64}[], 0.0, 0,
                               "$n wires do not form a centered concentric conductor")
        return out(layers, 0.0, length(layers) - 1, nothing)
    end
    (na, da), (nc, dc) = g
    haskey(_CORE_SPAN, nc) || return out(Tuple{Int,Float64,Float64}[], 0.0, 0,
        "a $nc-wire core shares its layer with the conducting wires; the strand " *
        "arrangement is not fixed by the stranding")
    rc = _CORE_SPAN[nc] * dc / 2
    r1 = rc + da / 2
    # Wires that fit on the first layer's circle, with an allowance of a tenth
    # of a wire for printed (rounded) diameters: Dog's 6/4.72 around a 4.71 mm
    # core fits 5.99 times.
    fit = floor(Int, pi / asin(min(1.0, da / (2r1))) + 0.1)
    for nl in 1:12
        n1, r = divrem(na - 3nl * (nl - 1), nl)
        if r == 0 && 0 < n1 <= fit
            return out([(n1 + 6k, r1 + k * da, da) for k in 0:nl-1], rc, nl, nothing)
        end
    end
    out(Tuple{Int,Float64,Float64}[], rc, 0,
        "$na wires do not form concentric layers of 6 more wires each around the core")
end

"""
    _stranding_diameter(stranding) -> Union{Float64,Nothing}

Overall diameter [m] that a stranding fixes when its wires lie in contact:
the outermost layer's radius plus a wire radius, or three wire diameters for
seven equal wires of two materials. `nothing` where the layout is not fixed.
"""
function _stranding_diameter(stranding::AbstractString)
    geo = _strand_layers(stranding)
    if !isempty(geo.layers)
        n, R, d = geo.layers[end]
        return 2R + d
    end
    g = _parse_stranding(stranding)
    if length(g) == 2 && g[1][1] + g[2][1] == 7 && isapprox(g[1][2], g[2][2]; rtol = 1e-9)
        return 3 * g[1][2]
    end
    nothing
end

"""
    _stranded_gmr(layers) -> Float64

Geometric mean radius [m] of the wires in `layers`, each carrying the same
current: exp of the mean of ln(distance) over all ordered pairs of wires,
the self-distance of a wire being e^(-1/4) times its radius.
"""
function _stranded_gmr(layers)
    pts = ComplexF64[]
    rads = Float64[]
    for (n, R, d) in layers, j in 0:n-1
        push!(pts, R * cis(2pi * j / n))
        push!(rads, d / 2)
    end
    N = length(pts)
    s = 0.0
    for i in 1:N, j in 1:N
        s += i == j ? log(_GMR_FACTOR * rads[i]) : log(abs(pts[i] - pts[j]))
    end
    exp(s / N^2)
end

# Shells for the tube model. The ratio's discretization error falls as 1/M²;
# at 400 shells it is below 1e-6 for every overhead conductor at 50/60 Hz
# (test/stranded_conductor_tests.jl checks it against the closed forms).
const _SKIN_SHELLS = 400

"""
    _tube_ac_dc_ratio(r_in, r_out, r_dc, frequency) -> Float64

R_ac / R_dc of a round tube (`r_in = 0` for a solid rod) of DC resistance
`r_dc` [Ω/m] at `frequency` [Hz], nonmagnetic. The tube is split into
`_SKIN_SHELLS` coaxial shells of equal area (equal resistance M·r_dc each);
shell i links the flux of every shell inside it, so with a far return its
partial inductance to shell j is (μ0/2π)·ln(1/max(ρ_i, ρ_j)), ρ the
root-mean-square radius of a shell. The shells are in parallel; the real part
of their combined impedance is the AC resistance.
"""
function _tube_ac_dc_ratio(r_in::Real, r_out::Real, r_dc::Real, frequency::Real;
                           shells::Int = _SKIN_SHELLS)
    0 <= r_in < r_out || throw(ArgumentError("need 0 ≤ r_in < r_out"))
    M = shells
    w = 2pi * frequency
    a2 = range(Float64(r_in)^2, Float64(r_out)^2; length = M + 1)
    rho = [sqrt((a2[k] + a2[k+1]) / 2) for k in 1:M]
    Z = Matrix{ComplexF64}(undef, M, M)
    k = w * _MU0 / (2pi)
    for i in 1:M, j in 1:M
        Z[i, j] = im * k * log(1 / max(rho[i], rho[j]))
    end
    for i in 1:M
        Z[i, i] += M * r_dc
    end
    y = Z \ ones(ComplexF64, M)
    real(1 / sum(y)) / r_dc
end

"""
    stranded_conductor_parameters(stranding, diameter, r_dc_20C;
        alpha_20=nothing, temperature_C=20, frequency_Hz=50,
        magnetic=false) -> NamedTuple

The conductor's own series parameters from its construction, for Carson's
equations: `(gmr, r_dc, r_ac, ac_dc_ratio, diameter, temperature_C, frequency_Hz,
n_conducting_layers, model, caveats)` in SI. `gmr` and `r_ac` are `nothing`
outside the models' domain, with the reason in `caveats`.

- `stranding`: as printed, `"7/4.75"` (mm) or `"26x0.1013 + 7x0.0788"`
  (inches); a second group is a reinforcing core, left out of the current
  path.
- `diameter`: overall diameter [m]; the AC resistance uses a tube from the
  core to this radius.
- `r_dc_20C`: the published DC resistance at 20 °C [Ω/m], corrected to
  `temperature_C` with `alpha_20`. Without it both resistances stay at 20 °C,
  the returned `temperature_C` is 20 and a caveat says so.
- `magnetic`: the conducting wires are steel or aluminum-clad steel; both
  models then decline.
- `core_magnetization`: a steel core under an odd number of aluminum layers
  is magnetized by the layers' net helical current. With one layer this
  changes the internal inductance and the AC resistance markedly (published
  single-layer ACSR GMRs are 15 % to several times smaller than the
  nonmagnetic value, depending on the publisher's current); with three layers
  it adds a few percent to the AC resistance. `:decline` (the default)
  returns `nothing` for what is affected (`gmr` and `r_ac` for one layer,
  `r_ac` for three); `:neglect` returns the nonmagnetic values with a caveat.

GMR: equal current in every conducting wire (see `_stranded_gmr`). AC
resistance: exact skin effect of the equivalent tube (see
`_tube_ac_dc_ratio`). `diameter = nothing` takes the overall diameter from
the stranding.

# Example
```julia
p = stranded_conductor_parameters("7/4.75", 14.3e-3, 0.232e-3;
                                  alpha_20 = 0.00403, temperature_C = 75)
p.gmr * 1e3, p.r_ac * 1e3        # mm, Ω/km
```
"""
function stranded_conductor_parameters(stranding::AbstractString, diameter::Union{Real,Nothing},
                                       r_dc_20C::Union{Real,Nothing};
                                       alpha_20::Union{Real,Nothing} = nothing,
                                       temperature_C::Real = 20.0,
                                       frequency_Hz::Real = 50.0,
                                       magnetic::Bool = false,
                                       core_magnetization::Symbol = :decline)
    core_magnetization in (:decline, :neglect) || throw(ArgumentError(
        "core_magnetization must be :decline or :neglect, got :$core_magnetization"))
    caveats = String[]
    geo = _strand_layers(stranding)
    diameter === nothing && (diameter = _stranding_diameter(stranding))
    diameter === nothing && throw(ArgumentError(
        "stranding '$stranding' does not fix an overall diameter; give one"))
    t = Float64(temperature_C)
    r_dc = r_dc_20C === nothing ? nothing :
           (alpha_20 === nothing ? Float64(r_dc_20C) :
            Float64(r_dc_20C) * (1 + Float64(alpha_20) * (t - 20)))
    if alpha_20 === nothing && r_dc !== nothing && t != 20
        push!(caveats, "no temperature coefficient: resistances left at 20 °C, not $t °C")
        t = 20.0   # the temperature the returned resistances refer to
    end
    gmr = nothing
    r_ac = nothing
    ratio = nothing
    if magnetic
        push!(caveats, "magnetic conducting wires: internal inductance and AC " *
                       "resistance depend on permeability and current; not modeled")
    elseif geo.reason !== nothing
        push!(caveats, geo.reason)
    else
        # A steel core under an odd number of aluminum layers is magnetized
        # by the net helical current: extra internal flux (single layer) and
        # a current-dependent core loss (one and three layers).
        magnetized = geo.core_radius > 0 && isodd(geo.n_conducting_layers)
        neglect = core_magnetization === :neglect
        single = magnetized && geo.n_conducting_layers == 1
        if magnetized && !neglect
            push!(caveats, "steel core under $(geo.n_conducting_layers) aluminum " *
                "layer(s): core magnetization changes the AC resistance" *
                (single ? " and the internal inductance" : "") *
                "; not modeled (pass core_magnetization = :neglect to accept the " *
                "nonmagnetic values)")
        elseif magnetized
            push!(caveats, "steel core under $(geo.n_conducting_layers) aluminum " *
                "layer(s): core magnetization neglected; r_ac is a lower bound" *
                (single ? " and gmr an upper bound" : ""))
        end
        (single && !neglect) || (gmr = _stranded_gmr(geo.layers))
        if r_dc !== nothing && (!magnetized || neglect)
            ratio = _tube_ac_dc_ratio(geo.core_radius, diameter / 2, r_dc, frequency_Hz)
            r_ac = ratio * r_dc
        end
    end
    (gmr = gmr, r_dc = r_dc, r_ac = r_ac, ac_dc_ratio = ratio, diameter = Float64(diameter),
     temperature_C = t,
     frequency_Hz = Float64(frequency_Hz), n_conducting_layers = geo.n_conducting_layers,
     model = "equal-current stranded GMR; equivalent-tube skin effect " *
             "($(_SKIN_SHELLS) shells); steel core excluded",
     caveats = caveats)
end
