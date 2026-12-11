"""
    YbusCutoffs(; line_z_ohm=1e-4, xfmr_z_ohm=1e-6)

Numerical cutoffs of the admittance representation used by
[`ybus_passive`](@ref), [`ybus_augmented`](@ref), [`ybus_linearized`](@ref),
[`transformer_yprim`](@ref), [`nwinding_yprim`](@ref), the Kron-reduction
functions and Opti-KRON. An admittance matrix cannot hold an exact zero
impedance (`Y = Z⁻¹`), and a tiny one ill-conditions it, so:

- `line_z_ohm`: a line whose series impedance ‖Z‖_F (Ω, impedance × length)
  is below this is a unity coupling. Its terminal pairs are merged into shared
  nodes instead of being stamped.
- `xfmr_z_ohm`: a transformer whose effective leakage impedance (Ω) is at or
  below this needs a bordered representation (an ideal-coupling constraint row
  in `ybus_augmented`; an `ArgumentError` in `ybus_passive`). Leakage is never
  rounded to zero.

Both must be finite and nonnegative. These are properties of the matrix, not
of the network: the OPF formulation keeps every impedance, including exact
zeros, in its KVL rows and uses no cutoff. They are independent of the
`[domain_rules]` thresholds in the configuration file, which only decide
whether a Finding is reported.
"""
struct YbusCutoffs
    line_z_ohm::Float64
    xfmr_z_ohm::Float64
    function YbusCutoffs(line_z_ohm, xfmr_z_ohm)
        for (name, v) in (("line_z_ohm", line_z_ohm), ("xfmr_z_ohm", xfmr_z_ohm))
            v isa Real && !(v isa Bool) && isfinite(v) && v >= 0 ||
                throw(ArgumentError("YbusCutoffs: $name must be a finite nonnegative number, got $(repr(v))"))
        end
        new(Float64(line_z_ohm), Float64(xfmr_z_ohm))
    end
end
YbusCutoffs(; line_z_ohm=1e-4, xfmr_z_ohm=1e-6) = YbusCutoffs(line_z_ohm, xfmr_z_ohm)

# Resolve the `cutoffs=` / deprecated `config=` keywords of a Ybus entry point.
# Earlier releases read the cutoffs from `config["domain_rules"]`
# (`z_line_min_ohm`, `xfmr_z_min_ohm`), so a lint threshold changed the matrix.
function _ybus_cutoffs(cutoffs::YbusCutoffs, config, caller::Symbol)
    config === nothing && return cutoffs
    config isa AbstractDict ||
        throw(ArgumentError("$caller: `config` must be a configuration Dict; pass `cutoffs=YbusCutoffs(...)`"))
    Base.depwarn("`$caller(...; config=...)` is deprecated: the `[domain_rules]` thresholds " *
                 "only gate Findings. Pass `cutoffs=YbusCutoffs(line_z_ohm=..., xfmr_z_ohm=...)`.",
                 caller)
    th = get(config, "domain_rules", Dict{String,Any}())
    YbusCutoffs(get(th, "z_line_min_ohm", cutoffs.line_z_ohm),
                get(th, "xfmr_z_min_ohm", cutoffs.xfmr_z_ohm))
end

function _xfmr_series_ohms(x, side)
    vals = [get(x, "$(p)_series_$side", 0.0) for p in ("r", "x")]
    all(v -> v isa Real && !(v isa Bool) && isfinite(v), vals) ||
        throw(ArgumentError("transformer series impedance must be finite real ohms"))
    complex(Float64(vals[1]), Float64(vals[2]))
end

function _xfmr_checked_ratio(r)
    isfinite(r) && !iszero(r) || throw(ArgumentError("transformer coil ratio must be finite and nonzero"))
    r
end

function _ybus_regulator_ratios(x, subtype)
    rt = uppercase(strip(string(get(x, "regulator_type", "B"))))
    rt in ("A", "B") || throw(ArgumentError("regulator_type must be A or B"))
    taps = subtype == "open_delta_regulator" ? get(x,"tap_ratio",[1.,1.]) : [get(x,"tap_ratio",1.)]
    taps isa AbstractVector && length(taps) in (1,2) ||
        throw(ArgumentError("regulator requires one or two fixed taps"))
    all(t -> t isa Real && !(t isa Bool) && isfinite(t) && t > 0, taps) ||
        throw(ArgumentError("regulator taps must be positive finite real numbers"))
    n = subtype == "open_delta_regulator" ? 2 : 1
    [_xfmr_checked_ratio(_autotransformer_neff(taps[min(k,end)],rt)) for k in 1:n]
end

# Ybus must not use the legacy ratio helper's missing/zero-voltage fallback.
# PSK-000002: an undeclared winding voltage does not establish a unity ratio.
function _ybus_xfmr_turns_ratio(x)
    voltages = Float64[]
    for key in ("v_nom_from", "v_nom_to")
        v = get(x, key, nothing)
        v isa Real && !(v isa Bool) && isfinite(v) && v > 0 ||
            throw(ArgumentError("$key must be an explicit positive finite nominal voltage"))
        value = Float64(v)
        isfinite(value) && value > 0 ||
            throw(ArgumentError("$key must be representable as a positive finite Float64"))
        push!(voltages, value)
    end
    _xfmr_checked_ratio(voltages[1] / voltages[2])
end

# The exact rational a data value denotes: the shortest decimal that
# round-trips to the stored float. Data is authored in decimal, so `-1.8` and
# `0.4` cancel as written although their binary neighbors do not. The built
# model evaluates the same cancellation to roundoff, so a certificate on the
# binary values would miss relations the equations actually contain.
function _decimal_rational(v::Real)
    Q = Rational{BigInt}
    v isa Union{Integer,Rational} && return Q(v)
    isfinite(v) || throw(ArgumentError("nonfinite transformer data value"))
    mantissa, exponent = (split(string(Float64(v)), 'e')..., "0")[1:2]
    negative = startswith(mantissa, '-')
    whole, fraction = (split(lstrip(mantissa, '-'), '.')..., "")[1:2]
    q = Q(parse(BigInt, whole * fraction), big(10)^length(fraction)) *
        Q(10)^parse(Int, exponent)
    negative ? -q : q
end

# A structural zero of the common mode means 2 Z_h V_l² + Z_l V_h² = 0.
# Certify it on the SI input values as written (see `_decimal_rational`):
# independently rounded per-unit bases can otherwise introduce or remove a
# rigid voltage relation.
function _center_tap_exact_cancellation(x)
    zh = _xfmr_series_ohms(x, "from")
    zl = _xfmr_series_ohms(x, "to")
    iszero(zh) && return iszero(zl)
    iszero(zl) && return false
    real(zh) * real(zl) > 0 && return false
    imag(zh) * imag(zl) > 0 && return false
    q = _decimal_rational
    vh2 = q(get(x, "v_nom_from", 1.0))^2
    vl2 = q(get(x, "v_nom_to", 1.0))^2
    iszero(2 * q(real(zh)) * vl2 + q(real(zl)) * vh2) &&
        iszero(2 * q(imag(zh)) * vl2 + q(imag(zl)) * vh2)
end

# Effective impedances use the SAME reference as the associated primitive row.
function _xfmr_leakage_values(x, subtype)
    if subtype == "n_winding"
        _validate_nw_ybus_domain(x)
        ws = _nw_windings(x)
        length(ws) >= 2 || throw(ArgumentError("n_winding requires at least two windings"))
        all(w -> isfinite(w.v_nom) && w.v_nom > 0, ws) ||
            throw(ArgumentError("n_winding requires positive finite coil voltages"))
        Z = _nw_zb_matrix(x)
        all(isfinite, Z) || throw(ArgumentError("n_winding ZB must be finite"))
        return svdvals(Z) # winding-1 coil base, detects partially singular ZB
    end
    zf = _xfmr_series_ohms(x, "from"); zt = _xfmr_series_ohms(x, "to")
    if subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye")
        n = _ybus_xfmr_turns_ratio(x)
        t = _xfmr_checked_ratio(_xfmr_tap_mult(x))
        if subtype == "single_phase"
            return ComplexF64[t^2 * (zf + n^2 * zt)]
        elseif subtype == "center_tap"
            zh = zf / n^2
            # The fixed primitive divides by the arms and by their common
            # mode. The bordered model retains the full two-port impedance.
            return ComplexF64[zh, zt, 2zh + zt]
        end
        yd = subtype == "wye_delta"
        np = length(get(x, yd ? "terminal_map_to" : "terminal_map_from", []))
        n0 = yd ? sqrt(3.0)/n : sqrt(3.0)*n
        return ComplexF64[(yd ? t^2 : 1.0) * ((yd ? zf : zt) + np/n0^2 * (yd ? zt : zf))]
    elseif subtype == "single_phase_autotransformer"
        _ybus_regulator_ratios(x, subtype) # validate the taps
        return ComplexF64[zf + zt]          # tap-independent (#559)
    elseif subtype == "open_delta_regulator"
        return ComplexF64[zf + zt for _ in _ybus_regulator_ratios(x, subtype)]
    end
    throw(ArgumentError("unknown transformer subtype: $subtype"))
end

function _xfmr_leakage_policy(x, subtype, zmin)
    z = _xfmr_leakage_values(x, subtype)
    all(isfinite, z) || throw(ArgumentError("nonfinite effective transformer leakage"))
    # Coupled ports can lose numerical rank through cancellation, even with
    # a zero configured cutoff. A border retains their full impedance block.
    cutoff = subtype in ("n_winding", "center_tap") ? max(zmin, eps(Float64)*length(z)*maximum(abs,z)) : zmin
    (exact_zero=all(iszero, z), needs_border=any(v -> abs(v) <= cutoff, z), impedances=z)
end

function _require_finite_xfmr_primitive(x, subtype, cutoffs::YbusCutoffs)
    p = _xfmr_leakage_policy(x, subtype, cutoffs.xfmr_z_ohm)
    p.needs_border && throw(ArgumentError(
        "$subtype leakage requires a bordered representation; use ybus_augmented " *
        "where supported, or shunt_only=true solely to inspect finite shunts"))
    p
end
