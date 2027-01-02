# [Ground, neutral, and earth return](@id grounding-tutorial)

*Three different things called "ground", one experiment across floating,
impedance-grounded and solidly grounded neutrals, then the mathematics: null
spaces, the Kron-reduction assumption, and what the Fortescue transform does
and does not give you.*

Distribution modeling uses one word, *ground*, for three different objects,
and many four-wire modeling errors come from conflating them. This page is
for readers who want to know when a grounding assumption changes a result.
The [terminals primer](terminals_primer.md) makes the conceptual case for
explicit neutrals, and the [grounding spec](spec/grounding.md) defines the
data model. This page connects them: the same feeder solved under three
grounding assumptions, the null-space view of what "floating" means, a
demonstration of when eliminating the neutral (Kron reduction) is exact,
single-wire earth return as the limiting case, and the difference between
the Fortescue transform (always available) and sequence-network decoupling
(an assumption). Every block runs at build time on data bundled with the
package, and the numbers quoted in the prose are checked against the output
when the documentation is built.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`, plus the
    [terminals primer](terminals_primer.md). The
    [impedance-models tutorial](tutorial_impedance_models.md) is this page's
    sibling on the symmetry side of the story.

## 1. Three things called "ground"

The figure numbers the three on a feeder with one earthed neutral:

![A phase conductor and a neutral conductor run above a hatched earth line. The neutral is tied to earth by a direct link at the source and through an electrode at the load; a dashed arrow marks the neutral-to-earth voltage.](assets/feeders/three_grounds.svg)

1. **The ground reference** is a modeling convention: the single 0 V "copper
   plate" all node voltages are measured against. It is not a matrix row, not
   a conductor, and nothing flows "through" it
   ([grounding spec](spec/grounding.md)).
2. **The neutral conductor** is a physical wire with resistance, reactance,
   and mutual coupling to the phases. It has its own voltage variable at every
   bus, and that voltage is generally not zero.
3. **The grounding electrode** (rod, mat, counterpoise) is the tie between the
   two: a physical, imperfect connection from a conductor, usually the
   neutral, to the local earth.

The classic conflation is assuming the neutral is the reference: that its
voltage is zero everywhere because it is "grounded". Whether that holds is a
property of the electrodes, not of the word; §3 measures it.

## 2. The engine's vocabulary

Four data-model pieces express everything in this tutorial:

- a case-level `terminal_conventions` block declares which terminal labels
  are phases, neutrals, or (rare, for genuine earth *wires*) earth
  conductors. Absent the block, roles are inferred from naming and flagged
  [`W.CONV.TERMINAL_ROLES_INFERRED`](findings.md);
- `perfectly_grounded_terminals` on a bus pins those terminal voltages to
  exactly 0 V and adds a free earth-injection current: the ideal electrode;
- an impedance grounding is an ordinary `shunt` from the neutral terminal to
  the reference, with no special field: the real electrode;
- `vn_max` bounds how far a floating neutral may drift in an OPF.

Look at them on a real case, the bundled SWER feeder, whose grounding is its
return circuit:

```@example grounding
using BMOPFTools, JuMP, Ipopt, LinearAlgebra

swer = from_dss(joinpath(pkgdir(BMOPFTools), "test", "data", "SWER", "Master.dss"))

println("conventions        : ", swer["terminal_conventions"])
println("perfectly grounded : ",
        sort([(b, bd["perfectly_grounded_terminals"]) for (b, bd) in swer["bus"]
              if !isempty(get(bd, "perfectly_grounded_terminals", String[]))]))
println("electrodes (shunts): ",
        sort([(id, s["bus"], round(Float64(s["G_1_1"]); digits = 0))
              for (id, s) in swer["shunt"] if s["terminal_map"] == ["n"]]))
@assert count(s -> s["terminal_map"] == ["n"] && round(Float64(s["G_1_1"])) == 1000, values(swer["shunt"])) == 5 # hide
@assert swer["terminal_conventions"]["neutral"] == ["n", "n_ref"] # hide
```

Read the three lines in turn. The conventions block declares two neutral
labels. `n` is the neutral conductor. `n_ref` is how an OpenDSS node 0
arrives: a distinct, perfectly grounded return terminal that a device can
connect to, kept separate from the conductor neutral rather than merged into
it (see [the earth terminal](@ref earth-terminal) in the conversion guide).
The perfectly grounded terminals are exactly those `n_ref` references, on the
MV bus and on the source's internal bus that the importer adds behind the
source impedance. Finally, five 1000 S (1 mΩ, effectively solid) electrode
shunts tie the neutral to earth along the feeder: the SWER system's
earth-return path, written as ordinary data. (The filter on the terminal map
skips the transformers' core shunts, which the importer also stores as `shunt`
objects but which are not groundings.) §6 returns to this feeder. The
profiler does not judge the size of these electrodes: each one is the only
earth of its conductor, so there is no parallel conductor to compare it with
(see [The size of an earth tie](@ref earth-tie-size)). What they carry is
read from a solution instead.

## 3. Floating, impedance-grounded, solid: one experiment

Build the smallest network where the three assumptions differ: a 500 m
four-wire line (mutually coupled phase and neutral conductors), a single-phase
3 kW + 1 kvar customer between phase *a* and neutral, and the source neutral
solidly grounded. Vary only the *customer-end* neutral: floating, a realistic
10 Ω electrode, or perfect. Watch three quantities — the neutral-to-earth
voltage (NEV), the phase-to-neutral voltage the customer actually receives,
and how the return current splits between the neutral conductor and the earth:

```@example grounding
OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

lc4 = Dict{String,Any}()
for i in 1:4, j in 1:4
    lc4["R_series_$(i)_$(j)"] = (i == j ? 0.5 : 0.02) / 1000   # Ω/m
    lc4["X_series_$(i)_$(j)"] = (i == j ? 0.2 : 0.05) / 1000
end

function feeder(ground)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                                      "perfectly_grounded_terminals" => ["n"]),
            "lb"  => Dict{String,Any}("terminal_names" => ["a","b","c","n"],
                     "perfectly_grounded_terminals" =>
                         ground == :perfect ? ["n"] : String[])),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["a","b","c","n"],
            "v_magnitude" => [230.0, 230.0, 230.0, 0.0],
            "v_angle" => [0.0, -2π/3, 2π/3, 0.0])),
        "linecode" => Dict{String,Any}("lc4" => deepcopy(lc4)),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "lb", "linecode" => "lc4",
            "length" => 500.0,
            "terminal_map_from" => ["a","b","c","n"],
            "terminal_map_to"   => ["a","b","c","n"])),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}(
            "bus" => "lb", "terminal_map" => ["a","n"],
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [3000.0], "q_nom" => [1000.0])))
    ground == :electrode && (net["shunt"] = Dict{String,Any}(
        "rod" => Dict{String,Any}("bus" => "lb", "terminal_map" => ["n"],
                                  "G_1_1" => 0.1)))        # a 10 Ω rod
    net
end

println("neutral       NEV      V_pn(load)   I_neutral wire")
for g in (:float, :electrode, :perfect)
    r  = solve_pf(feeder(g); optimizer = OPT)
    lb = r["bus"]["lb"]
    vn = abs(lb["n"]["vr"] + im*lb["n"]["vi"])
    va = abs((lb["a"]["vr"] + im*lb["a"]["vi"]) - (lb["n"]["vr"] + im*lb["n"]["vi"]))
    println(rpad(g, 12), lpad(round(vn; digits = 2), 6), " V",
            lpad(round(va; digits = 2), 10), " V",
            lpad(round(r["line"]["l1"]["n"]["cm_fr"]; digits = 2), 10), " A")
end
nev(g) = (r = solve_pf(feeder(g); optimizer = OPT); lb = r["bus"]["lb"]; vn = lb["n"]["vr"] + im*lb["n"]["vi"]; (vn = abs(vn), vpn = abs(lb["a"]["vr"] + im*lb["a"]["vi"] - vn), i_n = r["line"]["l1"]["n"]["cm_fr"])) # hide
fl, el, pf = nev(:float), nev(:electrode), nev(:perfect) # hide
@assert 13.5 < fl.i_n < 15.0 && 3.3 < fl.vn < 3.9 # hide
@assert 0.2 < fl.i_n - el.i_n < 0.5 # hide
@assert 3.1 < pf.vpn - fl.vpn < 3.7 && 1.2 < pf.i_n < 1.6 # hide
nothing # hide
```

Three lessons from one table:

- **Floating.** All of the return current, about 14 A, flows in the neutral
  conductor, and its impedance drop appears as about 3.6 V of NEV at the
  customer. That is stray voltage a person can touch, and it comes straight
  off the voltage the load receives.
- **A real electrode barely moves it.** The 10 Ω rod diverts only about
  0.35 A to earth, because the neutral conductor's fraction of an ohm is a
  far lower-impedance return than any single rod. One electrode bonds the
  neutral to earth; it is not a return path. This is why a multi-grounded
  system needs many electrodes before the "grounded" idealization holds.
- **Perfect grounding is a different circuit.** NEV is zero by construction,
  the customer gains about 3.4 V, and the neutral conductor (last column) now
  carries 1.4 A instead of 14 A: the model has rerouted 90 % of the return
  current through the zero-impedance earth. If your physical feeder does not
  do that, neither should your model. `perfectly_grounded_terminals` is the
  right model for substation mats and dense multi-grounded neutrals, and the
  wrong one for a single rod at the end of a long rural line.

## 4. What "floating" means mathematically

The system nodal admittance matrix makes the reference story precise.
[`ybus_passive`](@ref) assembles every passive element over explicit
`(bus, terminal)` nodes, with earth as the reference (not a matrix row),
grounded terminals collapsed onto it, and, deliberately, no contribution from
ideal voltage sources. Whatever that matrix cannot see, something else must
pin:

```@example grounding
cases = [
    "no grounding anywhere" => (n = feeder(:float);
                                delete!(n["bus"]["src"], "perfectly_grounded_terminals"); n),
    "source neutral grounded" => feeder(:float),
    "both neutrals grounded"  => feeder(:perfect),
]
for (name, net) in cases
    yb = ybus_passive(net)
    sv = svdvals(Matrix(yb.Y))
    println(rpad(name, 26), "nodes: ", size(yb.Y, 1),
            "   near-zero singular values: ", count(s -> s < 1e-9 * sv[1], sv))
end
nullity(net) = (sv = svdvals(Matrix(ybus_passive(net).Y)); count(s -> s < 1e-9 * sv[1], sv)) # hide
@assert [nullity(n) for (_, n) in cases] == [4, 3, 3] # hide
nothing # hide
```

Read the counts as degrees of freedom the passive network leaves
undetermined: rigid voltage translations of conductor groups that have no tie
to the reference. With nothing grounded, all four conductor paths float
(shift both ends of any conductor equally and no current changes). Grounding
the source neutral removes exactly the neutral's mode. The three phase modes
remain in every case, because a passive matrix cannot know about sources: the
voltage source's fixed phasors, a boundary condition, pin them in an actual
solve. This is the graph-Laplacian picture of reference nodes. Sources pin
voltages, groundings tie conductors to earth, and every conductor group needs
one or the other, or the problem is singular. That singularity is the
numerical form of an electrician's "floating".

## [5. When Kron reduction is exact](@id 5.-Kron-reduction-is-an-assumption,-not-a-simplification)

Textbooks reduce the 4×4 series-impedance matrix to 3×3 by eliminating the
neutral row, which is the Schur complement
``Z_{\text{red}} = Z_{pp} - Z_{pn} Z_{nn}^{-1} Z_{np}``. The step is
algebraically exact if and only if the eliminated node's voltage is held at
zero wherever current enters it, that is, if the neutral is perfectly
grounded at every connection point. §3 showed when that premise holds. Test
the whole chain: Kron-reduce the line by hand, build the three-wire
equivalent (loads become phase-to-ground, because the reduced model has no
neutral to connect to), and compare it with the four-wire model under each
grounding:

```@example grounding
Z4  = [(i == j ? 0.5 : 0.02) + im*(i == j ? 0.2 : 0.05) for i in 1:4, j in 1:4] ./ 2 # 500 m, Ω
Zk  = Z4[1:3,1:3] .- Z4[1:3,4:4] * (Z4[4:4,4:4] \ Matrix(transpose(Z4[1:3,4:4])))

lc3 = Dict{String,Any}()
for i in 1:3, j in 1:3
    lc3["R_series_$(i)_$(j)"] = real(Zk[i,j]) / 500.0
    lc3["X_series_$(i)_$(j)"] = imag(Zk[i,j]) / 500.0
end
net3w = Dict{String,Any}(
    "bus" => Dict{String,Any}(
        "src" => Dict{String,Any}("terminal_names" => ["a","b","c"]),
        "lb"  => Dict{String,Any}("terminal_names" => ["a","b","c"])),
    "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}(
        "bus" => "src", "terminal_map" => ["a","b","c"],
        "v_magnitude" => [230.0, 230.0, 230.0], "v_angle" => [0.0, -2π/3, 2π/3])),
    "linecode" => Dict{String,Any}("lc3" => lc3),
    "line" => Dict{String,Any}("l1" => Dict{String,Any}(
        "bus_from" => "src", "bus_to" => "lb", "linecode" => "lc3",
        "length" => 500.0,
        "terminal_map_from" => ["a","b","c"], "terminal_map_to" => ["a","b","c"])),
    "load" => Dict{String,Any}("ld" => Dict{String,Any}(
        "bus" => "lb", "terminal_map" => ["a"], "configuration" => "WYE",
        "p_nom" => [3000.0], "q_nom" => [1000.0])))

va3 = let r = solve_pf(net3w; optimizer = OPT)
    abs(r["bus"]["lb"]["a"]["vr"] + im*r["bus"]["lb"]["a"]["vi"])
end
println("Kron three-wire model:  V_a = ", round(va3; digits = 3), " V, always")
for g in (:perfect, :electrode, :float)
    r  = solve_pf(feeder(g); optimizer = OPT)
    lb = r["bus"]["lb"]
    va = abs((lb["a"]["vr"] + im*lb["a"]["vi"]) - (lb["n"]["vr"] + im*lb["n"]["vi"]))
    println(rpad(g, 12), " four-wire V_pn = ", round(va; digits = 3),
            " V    Kron error = ", round(abs(va - va3); digits = 3), " V")
end
kron_err(g) = abs(nev(g).vpn - va3) # hide
@assert kron_err(:perfect) < 1e-3 # hide
@assert 3.0 < kron_err(:electrode) < 3.6 && 3.0 < kron_err(:float) < 3.6 # hide
nothing # hide
```

Under perfect grounding at both ends the reduced and four-wire models agree
to the printed precision: there the reduction is algebra, not an
approximation. Under a floating or realistically earthed neutral the reduced
model is about 3.3 V optimistic. That is 1.4 % of nominal, larger than the
margins hosting-capacity studies argue over, and invisible from inside the
reduced model, which cannot represent the NEV it mispredicts. A feeder whose
neutral is grounded at the transformer and at few points along the way is in
the regime where the reduction is not exact.

This is why nothing in the engine reduces a neutral implicitly: import,
analysis and the OPF keep four-wire models four-wire
([impedance spec](spec/impedance.md)). The reduction exists as an explicit,
opt-in transform, [`kron_reduce_neutrals`](@ref), which does the bookkeeping
above for a whole network and records which case it was in:

```@example grounding
for g in (:perfect, :electrode, :float)
    red  = kron_reduce_neutrals(feeder(g))
    prov = red["_meta"]["kron_reduction"]
    println(rpad(g, 10), " => ", rpad(prov["classification"], 28),
            " neutral forced to earth at: ", prov["forced_ground_buses"])
end

red = kron_reduce_neutrals(feeder(:perfect))
println("reduced buses carry ", red["bus"]["lb"]["terminal_names"],
        "; load now on ", red["load"]["ld"]["terminal_map"])
@assert [kron_reduce_neutrals(feeder(g))["_meta"]["kron_reduction"]["classification"] for g in (:perfect, :electrode, :float)] == ["exact", "grounded_neutral_projection", "grounded_neutral_projection"] # hide
```

Only the case whose neutral was already perfectly earthed at both ends is
labeled `"exact"`. The other two are `"grounded_neutral_projection"`: the
transform still returns a three-wire network, but records in
`_meta["kron_reduction"]` that it forced the load-end neutral to ideal earth.
That is the 3.3 V assumption above, written down where a reviewer can find it. The
same precondition is available as a line-by-line check through the scientific
contract `check_kron_boundary_recovery`
([Scientific contracts](scientific_contracts.md)). See
[Network reduction: which tool?](network_reduction.md) for where this
transform sits among the other reductions.

One reduction does happen inside the engine without being asked for, and it
is the one that satisfies the premise by construction: concentric-neutral and
tape-shield *subconductors*, held at earth potential, are collapsed inside
[`compile_linecode`](@ref) and recorded in the linecode's
`derivation.shields_reduced` provenance
([line geometry tutorial](tutorial_line_geometry.md)).

## 6. Earth as the return conductor: SWER

Push §3 to its limit: remove the neutral conductor entirely and let the
earth be the return path. This is single-wire earth return (SWER), used for
rural supply in Australia and elsewhere (the [SWER case study](tutorial_swer.md)
gives the background and sources). In the data model it needs nothing new:
one phase conductor per span, and the grounding elements of §2 carrying the
full load current at every electrode. The earth-return impedance itself lives
in the line constants: Carson's frequency- and resistivity-dependent
correction, applied when geometry compiles to a linecode
([impedance derivation](spec/impedance.md)):

```@example grounding
report = analyze(swer)
println("SWER zones found: ", report.results[:connectivity]["n_swer_zones"])
for f in report.findings
    startswith(String(f.code), "I.PROV.SWER") && println("  ", f.code, ": ", f.message)
end
@assert report.results[:connectivity]["n_swer_zones"] == 1 # hide
```

[`analyze`](@ref) recognizes the pattern (single-wire, transformer-isolated
galvanic zones) and reports it as provenance, not as an error, because
earthing is a design choice here. The [SWER case study](tutorial_swer.md)
takes this feeder on to the optimization question. The point here is
conceptual: SWER needs no special case in the model. It is §1's three objects
(a reference, no neutral conductor, and electrodes), in the configuration
where the earth path is the whole return circuit rather than a 3 V
correction.

## 7. The Fortescue transform vs sequence decoupling

The last conflation is coordinate change against physical assumption. The
Fortescue matrix ``\mathbf{F}`` (a conjugate three-point DFT,
[notation](spec/notation.md)) can always be applied: it is invertible and
needs no assumptions. The step every sequence-network diagram takes next is
not free: treating zero, positive and negative sequence as three decoupled
single-phase circuits. That requires ``\mathbf{F}^{-1} \mathbf{Z} \mathbf{F}``
to be diagonal, which holds exactly when ``\mathbf{Z}`` is circulant. A
circulant matrix does not by itself say how it was built (transposition,
averaging or symmetric construction). The §5 matrix is circulant by
construction (all mutuals equal); perturb the mutuals the way untransposed
geometry does and the decoupling is lost:

```@example grounding
a = cis(2π/3)
F = (1/sqrt(3)) .* [1 1 1; 1 a a^2; 1 a^2 a]
offdiag_max(M) = maximum(abs(M[i,j]) for i in 1:3, j in 1:3 if i != j)

Zs = inv(F) * Zk * F
println("circulant line:    Z0 = ", round(Zs[1,1]; sigdigits = 3),
        "  Z1 = Z2 = ", round(Zs[2,2]; sigdigits = 3),
        "  max off-diag = ", round(offdiag_max(Zs); sigdigits = 2), " Ω")

Zu = copy(Zk)                          # untransposed: unequal mutual spacings
Zu[1,2] = Zu[2,1] = 0.015 + 0.040im
Zu[2,3] = Zu[3,2] = 0.010 + 0.025im
Zu[1,3] = Zu[3,1] = 0.008 + 0.020im
Zsu = inv(F) * Zu * F
println("untransposed line: Z0 = ", round(Zsu[1,1]; sigdigits = 3),
        "  Z1 = ", round(Zsu[2,2]; sigdigits = 3),
        "  max off-diag = ", round(offdiag_max(Zsu); sigdigits = 2), " Ω")
@assert offdiag_max(Zs) < 1e-12 && offdiag_max(Zsu) > 1e-3 # hide
```

Two readings tie the page together. First, ``Z_0 \neq Z_1`` even for the
balanced line, because zero-sequence current needs a return path. ``Z_0`` is
where the neutral-and-earth story of §§3–6 sits inside sequence analysis:
change the grounding and you change ``Z_0``, while ``Z_1`` does not change.
Second, for the untransposed line the sequence coupling is small but
structural: the decoupled diagram is now an approximation with an error you
must budget, not a change of coordinates. The engine avoids the question by
solving in phase coordinates and using sequence quantities only as derived
outputs. The [impedance-models tutorial](tutorial_impedance_models.md)
develops the link between circulant matrices, the DFT and ``Z_1 = Z_2``, and
its consequences for OPF.

## 8. The checklist

- **Say which "ground" you mean.** Reference, neutral conductor, or
  electrode: if a sentence works with all three meanings, it is hiding an
  assumption.
- **`perfectly_grounded_terminals` is a strong claim**: zero NEV and a free
  zero-impedance return path (§3). It is defensible for substation earthing
  mats and dense multi-grounded systems, but not for a rod at the end of a
  feeder; model that as a `shunt` and let the solver report what it carries.
- **A neutral with few earths is not an error.** It states that the return
  is mostly metallic. Expect NEV and bound it with `vn_max`.
  A neutral section with no path to earth at all is different: its
  potential is undefined, [`ybus_passive`](@ref) shows the corresponding null
  mode, and [`analyze`](@ref) reports it as `E.PROV.FLOATING_NEUTRAL` when
  loads or generators use it (`W.PROV.FLOATING_NEUTRAL` when nothing does).
  One grounding shunt, a perfect grounding, a source that references the
  neutral, or a transformer neutral impedance removes the finding (§4;
  [Grounding and neutral findings explained](grounding_findings.md)).
- **Kron-reduce only what is genuinely pinned to zero volts** (§5). When you
  do reduce, use [`kron_reduce_neutrals`](@ref) and read its classification:
  `"exact"` is algebra; `"grounded_neutral_projection"` is an assumption you
  are now responsible for. [`analyze`](@ref) reports `I.PROV.KRON_REDUCIBLE` for a four-wire
  network whose every neutral is perfectly grounded, where the reduction
  would be exact.
- **Three-wire data may have been reduced before it reached you**, and the
  assumption arrived with it. `I.PROV.KRON_LIKELY`
  ([Finding reference](findings.md)) prompts review of likely prior neutral
  elimination. Compare with the original conductors and grounding; a genuine
  three-wire network or a different equivalent is also possible.
- **Decoupled sequence networks state a symmetry** (§7); the transform itself
  is only a change of coordinates. Use the transform freely on results, trust
  decoupled networks only as far as the construction is balanced, and
  remember that ``Z_0`` carries the grounding.

!!! tip "Where to go next"
    The [grounding spec](spec/grounding.md) and
    [terminals primer](terminals_primer.md) formalize §§1–2; the
    [SWER case study](tutorial_swer.md) turns §6 into an optimization
    problem; the [line-geometry tutorial](tutorial_line_geometry.md) shows
    where Carson's earth-return correction enters the impedance data; and the
    [impedance-models tutorial](tutorial_impedance_models.md) continues §7
    into OPF consequences. The profiler's hints about prior neutral
    elimination and symmetry assumptions are explained in
    [profiler interpretation](analysis.md#Evidence-qualified-profiler-results).
