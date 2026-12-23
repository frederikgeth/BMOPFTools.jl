# [Line geometry: wires → impedances](@id line-geometry)

*Defining overhead lines and cables from physical construction data (wire
types placed at coordinates) and compiling them into linecode impedance
matrices, as OpenDSS does but with the full multi-conductor matrix retained.*

This page is for readers who have conductor data and coordinates for a line
or cable and want impedance matrices they can audit. You will compile an
overhead line and a cable, apply an operating temperature, and check a
compiled linecode against its geometry.

A linecode's `R_series`/`X_series` and shunt (`B_from`/`B_to`) matrices are usually the *output* of a
physics calculation over the line's cross-section: which conductors, made of
what, hanging or buried where. BMOPF stores that construction data first-class
in two library objects, and derives linecodes from them:

| object | holds | analogous to |
|---|---|---|
| `wire_data` | one reusable conductor/cable type (resistance, GMR, radii, ratings; cable layers) | OpenDSS `WireData`/`CNData`/`TSData`, CIM `WireInfo` |
| `line_geometry` | wire types placed at (x, y) coordinates, each mapped to a circuit terminal, plus the earth model | OpenDSS `LineGeometry`+`LineSpacing`, CIM `WirePosition` |
| `linecode` | the compiled per-meter impedance matrices + provenance | OpenDSS `LineCode` |

[`compile_linecode`](@ref) is the bridge. Most lines reference a linecode
(compiled from geometry, or from finite elements, a datasheet, or an import); a
line may alternatively carry its own inline absolute matrices (see
[conventions](conventions.md#Lines,-linecodes-and-matrices)). Either way the
compiled matrices are what the OPF and power flow consume: geometry is an
input to the linecode, never a second solve-time pathway.

Geometry is the top of the impedance fidelity ladder (geometry, then
per-length linecode, then inline total matrices). Prefer it when the
construction data exists: it is the only level whose physical realizability
can be checked directly (no inverse-Carson problem), the only one that carries
the data a frequency-dependent (harmonic) impedance method would need, and the
one that keeps a provenance link back to the matrices it produced. (This engine's
modified-Carson path is fundamental-frequency; see the
[validity-domain note](#Validity-domain-of-the-analytical-models) below.)
The full rationale is in [object identity](semantic_modeling.md#impedance-ladder).
For why the impedance model changes OPF feasibility and decisions (the
symmetry-breaking argument, with worked examples), see
[Impedance models & OPF decisions](tutorial_impedance_models.md).

Everything is SI: Ω/m, meters, amps. Convert imperial datasheet values at
construction (as below) rather than carrying unit fields around.

## Design decisions worth knowing

- **Every conductor maps to a terminal.** The compiled matrix is the full
  primitive matrix of the circuit conductors, in listing order;
  `compile_linecode` performs no Kron elimination of circuit conductors. Grounding is a bus property
  (`perfectly_grounded_terminals`), not something baked into impedance data.
  This is deliberate: the four-wire OPF retains the neutral, and eliminating
  it presumes the `V_n = 0` the model is there to question.
  The one exception is sub-terminal structure: concentric-neutral strands
  and tape shields are assumed to be bonded at both ends of the section to an
  earth of negligible resistance, and are reduced into the cable's equivalent
  conductors internally (Kersting's treatment), recorded under
  `derivation.shields_reduced`
  ([boundary condition](spec/geometry/series_impedance.md)).
- **Earth model is data, not a constant.** `modified_carson` (default),
  `full_carson`, or `deri`, with `earth_resistivity` (default 100 Ω·m) and
  `frequency` (required, with no ambient default, so every case is
  self-contained) on the geometry object. On the overhead test geometry the
  three agree to within 1 % of the largest matrix entry
  (`test/lineconstants_tests.jl`). OpenDSS defaults to Deri, so set `deri`
  when comparing against OpenDSS geometry lines.
- **Cross-defaults are recorded.** As in OpenDSS: `r_ac = 1.02·r_dc`,
  `gmr = 0.7788·radius` (solid round), and `radius` from `gmr` when only the
  latter is given. For cables, `eps_r`, `gmr_strand` and `tape_lap` also have
  defaults. Each of these lands in `derivation.defaults_applied`, so a dataset
  audit can see which numbers were assumed rather than supplied. So does what
  could not be computed: `c_insulation` for a cable without insulation
  dimensions, whose capacitance is set to zero, `alpha_20` for a wire that
  could not be corrected to the geometry's temperature, and
  `screen_temperature` for a cable screen that is not at it. `cap_radius`
  silently defaults to `radius` and is not listed there; the earth model and
  resistivity used are recorded as values in `derivation`.
- **GMR and radii.** `gmr` enters the series (magnetic) terms. Using it there
  includes the internal inductance implicitly (`gmr = e^{-μᵣ/4}·radius` for
  a solid round conductor), so the engine adds no separate internal-reactance
  term; adding one on top of GMR would count it twice. OpenDSS follows the
  same convention in the 40–1000 Hz band, which is the band of the OpenDSS
  comparison in the test suite; the double-counting critique in the
  impedance-modeling literature concerns a different, higher-frequency code
  path. `cap_radius` (default `radius`) enters the
  electrostatic terms; mixing GMR into capacitance is the classic implementation
  bug. The electrostatic terms treat each conductor as a line charge at its
  center (the thin-wire approximation, the geometry's default
  `capacitance_model = "thin_wire"`), which is accurate while conductor radii
  are small against their spacing. The error grows as ``(r_i + r_j)/d``
  approaches 1; it has not been quantified here beyond the tested cases
  below. For touching insulated cores, as in an aerial
  bundled cable, the mutual between diagonally opposite cores comes out small
  and positive rather than small and negative. The compiler warns and the
  profiler reports `W.DOM.GEOM_THIN_WIRE` above 0.5 (and `I.PROV.B_OFFDIAG`
  when the sign flips; see [the Maxwell sign pattern](@ref Methodology-notes)).
  Set `capacitance_model = "charge_simulation"` on such a geometry: it places a
  ring of line charges inside each conductor and matches equal potential on
  its surface, which keeps the sign pattern. At 1 m spacing the two kernels
  agree to within 10⁻⁴ relative in the tests. The default stays `thin_wire`
  for parity with OpenDSS.

## Overhead example: original synthetic four-wire line

This asymmetric layout uses deliberately chosen synthetic SI parameters. It is
not a utility feeder, a conductor catalog entry, or an IEEE benchmark.
The matching OpenDSS deck is `test/data/line_geometry/synthetic_overhead.dss`.

```@example geom
using BMOPFTools
net = Dict{String,Any}(
    "wire_data" => Dict{String,Any}(
        "phase" => Dict{String,Any}("kind"=>"overhead", "r_ac"=>0.00021,
            "gmr"=>0.006, "radius"=>0.008, "i_max"=>450.0),
        "neutral" => Dict{String,Any}("kind"=>"overhead", "r_ac"=>0.00065,
            "gmr"=>0.003, "radius"=>0.004, "i_max"=>180.0)),
    "line_geometry" => Dict{String,Any}("synthetic_overhead" => Dict{String,Any}(
        "frequency"=>60.0, "earth_resistivity"=>100.0,
        "earth_model"=>"modified_carson",
        "conductors"=>Any[
            Dict{String,Any}("wire_data"=>w, "x"=>x, "y"=>y, "terminal"=>t)
            for (w,x,y,t) in (("phase",-0.9,10.5,"a"),("phase",0.2,11.1,"b"),
                              ("phase",1.1,10.0,"c"),("neutral",0.45,8.8,"n"))])))
compile_linecode(net, "synthetic_overhead")
lc = net["linecode"]["synthetic_overhead"]
@assert haskey(lc, "R_series_4_4") && !haskey(lc, "R_series_5_5") # hide
lc["derivation"]
```

The compiled linecode is the full 4×4 (a, b, c, n) per-meter matrix.
Circuit neutral elimination is not performed. Phase-a self impedance in Ω/km:

```@example geom
z_aa = (lc["R_series_1_1"] + im * lc["X_series_1_1"]) * 1000
round(z_aa, digits=4)
```

A line uses terminal maps in the same order as the geometry:

```@example geom
net["line"] = Dict{String,Any}("supply" => Dict{String,Any}(
    "bus_from"=>"source", "bus_to"=>"receiving",
    "terminal_map_from"=>["a","b","c","n"],
    "terminal_map_to"=>["a","b","c","n"],
    "linecode"=>"synthetic_overhead", "length"=>450.0))
net["line"]["supply"]
@assert Float64.(lc["i_max"]) == [450.0, 450.0, 450.0, 180.0] # hide
```

The illustrative conductor ratings flow into the linecode as
`i_max = [450, 450, 450, 180]`; they are test inputs, not equipment ratings.

## Cable example: original synthetic concentric-neutral trio

A `cn_cable` describes its core and neutral strands; a `ts_cable` describes a
tape shield. Shields are internal subconductors, reduced into the cable
representation. Circuit conductors remain explicit.

```@example geom
net["wire_data"]["cn"] = Dict{String,Any}(
    "kind"=>"cn_cable", "r_ac"=>0.00038, "gmr"=>0.004, "radius"=>0.006,
    "d_cable"=>0.032, "n_strands"=>12, "d_strand"=>0.0015,
    "gmr_strand"=>0.0006, "r_strand"=>0.012,
    "eps_r"=>2.7, "d_insulation"=>0.026, "t_insulation"=>0.007)
net["line_geometry"]["synthetic_cn"] = Dict{String,Any}(
    "frequency"=>60.0,
    "conductors"=>Any[
        Dict{String,Any}("wire_data"=>"cn", "x"=>x, "y"=>-1.1, "terminal"=>t)
        for (x,t) in ((-0.22,"a"),(0.03,"b"),(0.31,"c"))])
compile_linecode(net, "synthetic_cn")
@assert sort(net["linecode"]["synthetic_cn"]["derivation"]["shields_reduced"]) == ["cn:1", "cn:2", "cn:3"] # hide
net["linecode"]["synthetic_cn"]["derivation"]["shields_reduced"]
```

Negative `y` is burial depth (CIM convention). At 50/60 Hz the earth-return
depth (about 850 m at 60 Hz and 100 Ω·m) is far larger than any burial depth, so the same formulations apply
above and below ground; `modified_carson` ignores height entirely.

## Operating temperature

A wire's `r_ac` is stated at `temperature_ref` (default 20 °C). Give the wire
a temperature coefficient `alpha_20` (1/K) and the geometry a `temperature`
(°C), and the compile uses the resistance at that operating temperature.
Without a geometry `temperature`, the reference resistance is used unchanged.
Both wire types are taken as aluminum here, so both get the coefficient.

```@example geom
net["wire_data"]["phase"]["alpha_20"] = 0.00403          # aluminum
net["wire_data"]["neutral"]["alpha_20"] = 0.00403
hot = deepcopy(net["line_geometry"]["synthetic_overhead"])
hot["temperature"] = 75.0
net["line_geometry"]["synthetic_overhead_75c"] = hot
compile_linecode(net, "synthetic_overhead_75c")
r20 = net["linecode"]["synthetic_overhead"]["R_series_1_1"]
r75 = net["linecode"]["synthetic_overhead_75c"]["R_series_1_1"]
@assert 1 < r75 / r20 < 1 + 0.00403 * (75 - 20) # hide
round(r75 / r20, digits=3)
```

The ratio is below the conductor's own `1 + α·ΔT` because the self resistance
also contains the temperature-independent earth-return term.

A wire without `alpha_20` cannot be corrected. Its resistance stays at
`temperature_ref`, the compile warns, and [`analyze`](@ref) reports
`W.DOM.GEOM_TEMPERATURE_NOT_APPLIED`. The `derivation` then has
`temperature_requested` in place of `temperature`, and
`resistance_temperatures` says which wire is at which temperature:

```@example geom
delete!(net["wire_data"]["neutral"], "alpha_20")
compile_linecode(net, "synthetic_overhead_75c"; force=true)
derivation = net["linecode"]["synthetic_overhead_75c"]["derivation"]
@assert !haskey(derivation, "temperature") # hide
@assert derivation["temperature_requested"] == 75.0 # hide
@assert "alpha_20:neutral" in derivation["defaults_applied"] # hide
Dict(w => r["temperature"] for (w, r) in derivation["resistance_temperatures"])
```

The phase conductors are at 75 °C and the neutral is at 20 °C. Supply the
missing coefficient, or state `r_ac` at the operating temperature and set
`temperature_ref` to it.

For a cable, only the core is corrected. Its concentric neutral or tape shield
keeps its own temperature, so a cable geometry with a `temperature` normally
gives the same warning.

## Compiling in bulk, and without a network

[`compile_linecodes!`](@ref)`(net; force=false)` compiles every geometry in
the case that has no linecode of the same name yet, and returns the compiled
ids. `compile_linecode(net, geometry_id; id="other_name")` writes the result
under a different linecode id. [`overhead_line_constants`](@ref) is the
underlying numerical routine: it takes plain vectors of resistances, GMRs,
radii and coordinates and returns the matrices, with no network dictionary.

## Matrices from elsewhere: FEM, datasheets, imports

Geometry compilation is one *producer* of linecodes, not a privileged one. A
per-length matrix from a finite-element tool (e.g. LineCableModels.jl), a
manufacturer datasheet, or a format import is entered directly as a linecode
— stamp its origin so audits can tell them apart:

```julia
net["linecode"]["nayy_4x150"] = Dict{String,Any}(
    "R_series_1_1" => 2.075e-4, "X_series_1_1" => 7.34e-5,  # … full matrix …
    "source" => "fem",
    "derivation" => Dict{String,Any}(
        "method" => "fem_2d", "frequency" => 50.0,
        "tool" => "LineCableModels.jl", "tool_version" => "0.1.1"))
```

`source` is free-form (`"geometry"`, `"fem"`, `"datasheet"`, `"import"`, …);
`derivation` is stamped automatically by `compile_linecode` and written by
hand (or by the exporting tool) otherwise.

### Absolute impedances: matrices on the line itself

When the data is the total impedance of one specific section (a FEM run
of an exact cable route, a measured section, a utility GIS record), there is
no per-length quantity to share. Put the matrices on the line, in Ω and S:

```julia
net["line"]["service_7"] = Dict{String,Any}(
    "bus_from" => "b12", "bus_to" => "b13",
    "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
    "R_series_1_1" => 0.031, "X_series_1_1" => 0.0042,   # Ω, section total
    "R_series_1_2" => 0.009, "X_series_1_2" => 0.0031,
    "R_series_2_1" => 0.009, "X_series_2_1" => 0.0031,
    "R_series_2_2" => 0.033, "X_series_2_2" => 0.0044,
    "length" => 28.0)   # descriptive only; never scales the impedance
```

Units are unambiguous by location: linecode matrices are Ω/m and scale
with `length`; line matrices are totals and never scale. There is no units
enum and no conversion pathway. Consistency rules:

- exactly one impedance source per line (`linecode` and `length`, or inline
  matrices, not both): `E.INT.LINE_IMPEDANCE_SOURCE`;
- inline matrices pass the same physics gates as linecodes (reciprocity,
  passivity, inductive X), reported on the line;
- a descriptive `length` triggers a plausibility check on the implied Ω/m
  (`W.DOM.LINE_IMPLIED_PER_LENGTH`), which catches per-meter data mislabeled
  as totals;
- exports re-express inline lines as a 1 m section carrying the totals
  (numerically exact for PMD/OpenDSS, whose lines are per-length × length).

A linecode used with `length = 1` to smuggle in section totals is the
workaround this replaces; the provenance pass detects it and recommends
migrating.

## Validity domain of the analytical models

The engine is fundamental-frequency (50/60 Hz) circuit-parameter
calculation; every closed-form step has an assumption, and each assumption
has a guard (a `W.DOM.*` finding and a compile-time warning; see the
[finding-code reference](findings.md)):

| Assumption | Holds when | Guard |
|---|---|---|
| Carson series truncation (`modified_carson`, `full_carson`) | k = √(ωμ₀/ρ)·S ≪ 1 — true for distribution spacings at 50/60 Hz (< 1 % vs the full series, Kersting & Green 2011) | `W.DOM.GEOM_CARSON_VALIDITY` at k > 0.25 |
| Height-independence of `modified_carson` | equivalent return depth Dₑ = 658.87·√(ρ/f) m (≈ 850 m at 60 Hz/100 Ω·m) dwarfs conductor heights and burial depths | implicit in the above |
| Buried conductors treated at the surface (`modified_carson` has no guard: it ignores height) | burial depth ≪ earth skin depth (δ = √(2ρ/(ωμ₀)) ≈ 650 m at 60 Hz/100 Ω·m; the Deri complex-depth magnitude \|p\| = √(ρ/(ωμ₀)) ≈ 459 m is the same scale); the rigorous theory is Pollaczek (1926)/Saad et al. (1996), needed only beyond power frequency | `W.DOM.GEOM_BURIED_EARTH_MODEL` for buried conductors with `full_carson` |
| Deri complex-depth images | \|y\| ≪ \|p\|, p = √(ρ/jωμ₀) (Deri et al. 1981) | `W.DOM.GEOM_BURIED_EARTH_MODEL` (depth > 0.1·\|p\|) |
| Constant `r_ac`, GMR-based internal inductance | f below the critical skin frequency ``f_\mathrm{crit} = \rho_c/(\pi r^2 \mu_0)`` (Jensen et al. 2001) | `W.DOM.WIRE_SKIN_FREQUENCY` |
| Perfect-earth electrostatics (capacitance) | always at power frequency (no Carson analogue exists electrostatically) | — |

Both 50 and 60 Hz are computed from ω: no constant in the engine is
frequency-specific, `frequency` is a required field on every geometry,
and nothing is ever rescaled between frequencies (there is no analogue of
OpenDSS's `DefaultBaseFreq`). `meta.frequency`, when present, is check-only:
mismatching objects raise `W.DOM.FREQUENCY_MISMATCH`. When `meta.frequency`
is absent, geometries and derivations that disagree on frequency raise
`W.DOM.MIXED_FREQUENCY`. A geometry conductor that names a missing `wire_data`
id raises `E.INT.UNKNOWN_WIRE_DATA`, a linecode whose `line_geometry`
back-reference is missing raises `E.INT.UNKNOWN_LINE_GEOMETRY`, and a geometry
that cannot be re-derived raises `W.PROV.GEOMETRY_UNCOMPILABLE`.

Realizability of the construction data is validated separately. Impossible
data (GMR above the radius, overlapping conductor circles, non-nesting cable
layers) gives compile errors and `E.DOM.*` findings. Implausible data (implied
resistivity outside the metallic range, which catches Ω/km typed as Ω/m;
`r_ac < r_dc`; εᵣ and soil resistivity ranges; clearances; current density)
gives `W` or `I` findings.

### References

- J. R. Carson, "Wave propagation in overhead wires with ground return," *Bell Syst. Tech. J.* 5(4), 1926.
- F. Pollaczek, "Über das Feld einer unendlich langen wechselstromdurchflossenen Einfachleitung," *E.N.T.* 3(9), 1926.
- A. Deri, G. Tevan, A. Semlyen, A. Castanheira, "The complex ground return plane: a simplified model for homogeneous and multi-layer earth return," *IEEE Trans. PAS* 100(8), 1981.
- O. Saad, G. Gaba, M. Giroux, "A closed-form approximation for ground return impedance of underground cables," *IEEE Trans. Power Delivery* 11(3), 1996.
- W. H. Kersting, R. K. Green, "The application of Carson's equation to the steady-state analysis of distribution feeders," *IEEE PES PSCE*, 2011.
- W. H. Kersting, *Distribution System Modeling and Analysis*, 4th ed., CRC Press.
- M. Jensen et al., "Series impedance of the four-wire distribution cable with sector-shaped conductors," *IEEE Porto Power Tech*, 2001.
- A. J. Urquhart, M. Thomson, "Series impedance of distribution cables with sector-shaped conductors," *IET Gener. Transm. Distrib.* 9(16), 2015.
- S. Geis-Schroer et al., "Modeling of German low voltage cables with ground return path," *Energies* 14(5), 2021.
- IEC 60228 (conductor resistances), IEC 60287 (cable data conventions, insulation permittivities, temperature coefficients).

## Provenance: the compile is checkable

A compiled linecode carries a `line_geometry` back-reference. The provenance
analyzer re-derives such linecodes and flags divergence, such as a stale
hand edit or a geometry changed without recompiling:

```@example geom
net["linecode"]["synthetic_overhead"]["R_series_1_1"] *= 1.5   # simulate a hand-edit
findings = BMOPFTools.Finding[]
BMOPFTools.provenance_analysis(net, findings)
@assert any(f.code == "W.PROV.GEOMETRY_MISMATCH" for f in findings) # hide
[f.code for f in findings if f.code == "W.PROV.GEOMETRY_MISMATCH"]
```

```@example geom
compile_linecode(net, "synthetic_overhead"; force = true)      # recompile to fix
findings = BMOPFTools.Finding[]
BMOPFTools.provenance_analysis(net, findings)
@assert !any(f.code == "W.PROV.GEOMETRY_MISMATCH" for f in findings) # hide
any(f.code == "W.PROV.GEOMETRY_MISMATCH" for f in findings)
```

Both libraries serialize with the network (`write_bmopf`/`parse_bmopf`), so a
BMOPF JSON file can carry its construction data alongside the compiled
matrices. The geometry can be reviewed, re-derived, and perturbed for
sensitivity studies (edit the geometry, recompile with `force=true`,
re-solve).

## Validation status

The engine is tested against frozen and live OpenDSS matrices for original
synthetic overhead, concentric-neutral, and tape-shield geometries, plus
analytic capacitance formulas and cross-model checks at power frequency.
The frozen matrices are generated by OpenDSS without calling BMOPFTools and
record engine versions and input hashes. See `test/lineconstants_tests.jl`
and `test/data/line_geometry/README.md`. These finite regression cases do not
establish a new scientific applicability domain.

## Deferred / future work

- Kron reduction inside the compile. The shield reduction is internal; to
  eliminate circuit neutrals from a whole network, deliberately and with
  provenance, use [`kron_reduce_neutrals`](@ref) (see
  [Network reduction](network_reduction.md)).
- Sector-shaped LV cable corrections (BS 7870 / VDE 0295 actual areas,
  geometric-center distances).
- A LineCableModels.jl import bridge for `source="fem"` linecodes.
- Preserving OpenDSS geometry objects through `from_dss` (PowerIO currently
  flattens them to matrices upstream).
- Seasonal ratings.
