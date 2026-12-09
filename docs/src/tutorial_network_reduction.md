# [Reducing a four-wire feeder, step by step](@id tutorial-network-reduction)

This tutorial is for you if you have a detailed four-wire LV model and a study
that would run faster on a smaller one. It takes one generated feeder through
the three reductions in BMOPFTools, in the order you would use them in
practice, and at each step asks what the reduction removed and what that cost
in voltage error. By the end you will know when each tool is exact, when it is
not, and how to check a reduced case against the full model.
[Network reduction](@ref network-reduction) compares the tools on larger
feeders; this page shows the same trade-offs on one feeder you can rerun.

!!! note "Prerequisites"
    Read [Reducing a feeder with a voltage guarantee](@ref tutorial-opti-kron)
    first: it introduces super-nodes, the hop limit H, uncertainty sets and
    the lift on a six-bus feeder. You need `BMOPFTools`, `JuMP` and `Ipopt`
    to run the executed blocks, and a MILP solver such as `HiGHS` for
    `opti_kron_reduction` in §4. The complete script is
    `examples/opti_kron/reduction_workflow.jl` (about two minutes, most of it
    compilation). It generates the feeder, so no external data are needed.

The blocks on this page run when the documentation is built, except the
Opti-KRON reduction in §4, which needs a MILP solver that the documentation
build does not install. The feeder generator, the two days of loadings and
two helpers come from the first part of the example script, which a hidden
setup block evaluates:

```@setup wf
using BMOPFTools
# Evaluate the example script up to its section 3: the feeder generator, the
# loadings (`train`, `test`), `with_loads`, `vpn`, `compare`, and the AC
# ground truth (`truth`). HiGHS is dropped because that part never uses it.
script = joinpath(pkgdir(BMOPFTools), "examples", "opti_kron", "reduction_workflow.jl")
head = first(split(read(script, String), "# ── 3."))
include_string(@__MODULE__, replace(head, "HiGHS, " => ""))
```

- `with_loads(red, net, mult, h)` returns a copy of a case with the loads of
  hour `h` applied;
- `compare(red, superof, test)` solves an AC power flow of the reduced case
  for each of the 24 test hours and returns the worst phase-to-neutral
  voltage-magnitude error against an AC power flow of the full model, at
  every LV bus the reduced case can still estimate (a bus eliminated by
  Opti-KRON is read from its super-node, given by `superof`). It returns
  that error, the error after [`lift_solution`](@ref) when `lift_model` is
  passed, and the number of LV buses it could compare.

## 1. The feeder

```text
mv ──Dyn── lv0 ── p1 ── p2 ── … ── p12        trunk, 40 m spans
                        │           │
                        q1 … q4     r1 … r4   laterals at p4 and p8, 30 m spans
```

An 11 kV / 415 V transformer feeds a four-core cable trunk with two laterals.
Thirty single-phase customers sit on rotating phases, two per loaded pole;
five poles (p1, p2, p5, p9, q1) carry no customer. The neutral is solidly
earthed at the transformer and, as is common in practice, through finite MEN
(multiple earthed neutral) electrodes of 10 Ω at every third pole.

```@example wf
net = synthetic_lv_feeder()
@printf("feeder: %d buses, %d lines, %d customers, %d MEN electrodes, Ybus %d nodes\n",
        length(net["bus"]), length(net["line"]), length(net["load"]),
        length(net["shunt"]), size(ybus_passive(net).Y, 1))
```

For loadings, the script generates two days of hourly data: an evening peak
and per-customer noise, with a third of the customers exporting PV at midday.
Day 1 (`train`) trains the reductions and day 2 (`test`) tests them, so every
error below is measured on loadings the reduction has not seen. The reference
is an AC power flow of the full model for each test hour:

```@example wf
@printf("full model, test day: lowest phase-to-neutral voltage %.1f V\n", vmin_full)
```

## 2. Neutral Kron reduction: check the earthing first

Eliminating the neutral conductor turns the four-wire model into a three-wire
one. It is a Schur complement,
``Z_{abc} = Z_{pp} - Z_{pn} Z_{nn}^{-1} Z_{np}``, and it is exact when the
neutral is at earth potential at both ends of every line. So the first step
is to check that condition, which [`kron_reduce_neutrals`](@ref) records in
its provenance:

```@example wf
nk = kron_reduce_neutrals(net)
prov = nk["_meta"]["kron_reduction"]
println(prov["classification"], ", forced-ground buses: ",
        length(prov["forced_ground_buses"]))
```

The reducer had to force the neutral to earth at 20 buses. Only the
transformer bus was perfectly earthed; the MEN electrodes are 10 Ω, not 0 Ω,
and the poles between them have no electrode at all. On the test day the
cost is:

```@example wf
e_nk, _, _ = compare(nk, Dict{String,String}(), test)
@printf("neutral Kron: Ybus %d → %d nodes, worst voltage error %.2f V\n",
        size(ybus_passive(net).Y, 1), size(ybus_passive(nk).Y, 1), e_nk)
@assert prov["classification"] != "exact" # hide
@assert e_nk > 0.03 * 240 # hide
```

A matrix 23% smaller cost an error of more than 3% of the 240 V
phase-to-neutral voltage. The error cannot be undone, because the neutral
voltages it threw away are the information that was needed. The scientific
contract [`check_kron_boundary_recovery`](@ref) refuses the same
transformation for the same reason.

!!! tip "Lesson 1"
    Neutral elimination is a statement about earthing, not about cables.
    Apply it only where the model earths the neutral perfectly (check for
    `"classification" => "exact"`). This tutorial keeps the four-wire model.

## 3. Simplification: exact here, but some voltages are gone

[`simplify_network`](@ref) merges lines through poles that carry nothing:
no load, no shunt, one line in, one line out.

```@example wf
sp = simplify_network(net)
e_sp, _, cov_sp = compare(sp, Dict{String,String}(), test)
@printf("simplify: %d → %d buses, Ybus %d nodes, worst error %.2e V, voltages kept for %d of %d LV buses\n",
        length(net["bus"]), length(sp["bus"]), size(ybus_passive(sp).Y, 1), e_sp, cov_sp, nbus_lv)
println("removed: ", sort(collect(setdiff(keys(net["bus"]), keys(sp["bus"])))))
@assert e_sp < 1e-6 # hide
@assert sort(collect(setdiff(keys(net["bus"]), keys(sp["bus"])))) == ["p1", "p2", "p5", "q1"] # hide
```

The error is at the level of solver round-off: merging series impedances
through an empty bus is exact here because the cable has no shunt
admittance. But four poles no longer exist in the model, so their voltages
are no longer computed. Pole p9 carries no customer either, yet it survives:
its MEN electrode is a shunt that must stay attached somewhere.

!!! tip "Lesson 2"
    Simplification is exact for what it keeps and silent about what it
    removes. Use it when the voltages at pass-through poles do not matter. It
    cannot remove a pole that has a customer.

## 4. Opti-KRON: removing loaded buses, with a guarantee

To remove buses that carry customers, the customers must move to a
super-node. Opti-KRON chooses the fewest super-nodes that keep every voltage
estimate within Ē, for every loading in an uncertainty set built from the
training day. This step needs a MILP solver, so it is shown here and not run
in the documentation build:

```julia
using HiGHS
m = opti_kron_model(net; H=4)
U = opti_kron_load_injections(m, net, train)       # 24 training loadings
res = opti_kron_reduction(m, OptiKronBox(U), 0.01; optimizer=HiGHS.Optimizer,
                          keep=opti_kron_required_buses(net))   # keep transformer buses
```

The choice of set is a choice of how much to trust the training day. The
example script reduces with each set at two thresholds, then checks each
reduction on the test day with the linear voltage model (the AC check follows
in §5). Every reduction in the table finished with status `:optimal`. The
table is the script's output with HiGHS; it is not recomputed when the
documentation is built.

| Set | Ē = 0.005 p.u. | test-day error (linear model) | Ē = 0.010 p.u. | test-day error (linear model) |
|---|---|---|---|---|
| scenarios (2 extreme hours) | 8 buses | 1.77 Ē | 5 buses | 1.38 Ē |
| convex hull of day 1 | 13 buses | 1.18 Ē | 6 buses | 0.91 Ē |
| box of day 1 | 13 buses | 0.50 Ē | 11 buses | 0.84 Ē |

Read the table from top to bottom:

- **Scenarios** are the classical approach: guarantee the bound at the
  heaviest and lightest hours. They keep the fewest buses but break the bound
  on an ordinary day, because the error depends on where the load is, not
  only on how much there is. PV export at a few poles is such a pattern.
- **The convex hull** guarantees every mixture of the training hours. That
  covers day 1 completely, but day 2 can still step outside it (1.18 Ē at the
  tighter threshold). A certificate covers its set, and only its set.
- **The box** lets every customer vary independently within its observed
  range. It is wider, keeps more buses, and held on the test day.

The box reduction at Ē = 0.01 keeps the transformer buses, the trunk up to
p8, and r4. Lateral q folds into p4; the trunk end (p9 to p12) and the first
three poles of lateral r fold into p8. Checking that assignment needs no
MILP solver: [`opti_kron_worst_errors`](@ref) evaluates its worst case over
the box in closed form, and [`opti_kron_errors`](@ref) its error at each test
hour.

```@example wf
m = opti_kron_model(net; H=4)
U = opti_kron_load_injections(m, net, train)
superof = Dict("q1" => "p4", "q2" => "p4", "q3" => "p4", "q4" => "p4",
               "p9" => "p8", "p10" => "p8", "p11" => "p8", "p12" => "p8",
               "r1" => "p8", "r2" => "p8", "r3" => "p8")   # res.assignment, by name
sup = [m.busof[get(superof, b, b)] for b in m.buses]
Ebar = 0.01
worst_set = maximum(opti_kron_worst_errors(m, sup, OptiKronBox(U))) / Ebar
worst_test = maximum(abs.(opti_kron_errors(m, sup, opti_kron_load_injections(m, net, test)))) / Ebar
@printf("worst case over the box: %.2f Ē; worst on the test day: %.2f Ē\n",
        worst_set, worst_test)
# certified up to the reduction's default tolerance, 1e-3 Ē # hide
@assert worst_set ≤ 1 + 1e-3 # hide
@assert worst_test < 1 # hide
```

!!! tip "Lesson 3"
    A smaller set means a smaller model and a weaker guarantee. Build the set
    from data that represent the conditions you will study, and keep a test
    day aside to find out whether it did.

## 5. Build, solve, lift, verify

[`kron_reduce_buses`](@ref) turns the box assignment at Ē = 0.01 into a
solvable case. It accepts the `OptiKronResult` itself or, as here, its
assignment vector:

```@example wf
red = kron_reduce_buses(net, m, sup; Ebar = Ebar)
lg = red["_kron_reduction"]
@printf("reduced case: %d buses, %d lines (%d equivalent), %d shunts (%d equivalent), Ybus %d nodes\n",
        length(red["bus"]), length(red["line"]), length(lg["equivalent_lines"]),
        length(red["shunt"]), length(lg["equivalent_shunts"]), size(ybus_passive(red).Y, 1))
println("equivalents: ", lg["equivalent_lines"], " ", lg["equivalent_shunts"])
```

p8 now reaches r4 through one equivalent line. The customers of the
eliminated poles sit on the kept poles, and the MEN electrodes at p9 and p12
reappear in one equivalent shunt at p8: the earthing is re-expressed, not
lost. `compare` solves the reduced case for each test hour and compares it
with the full model; passing the model also runs [`lift_solution`](@ref) on
each solution:

```@example wf
e_ok, e_ok_lift, _ = compare(red, lg["super_node_of"], test; lift_model = m)
@printf("worst AC error on the test day: %.2f V (Ē = %.1f V), after lift %.2f V\n",
        e_ok, Ebar * 240, e_ok_lift)
@assert e_ok < Ebar * minimum(m.u0) # hide
@assert e_ok_lift < e_ok / 4 # hide
```

The super-node voltages stay within the 2.4 V bound in the AC power flow on
these 24 test hours, not only in the linear model; that is a sampled check,
not part of the certificate. [`lift_solution`](@ref) reduces the error by a
factor of about eight. The reduced case has half the matrix size, and 6 of
the 15 customer poles remain as buses.

## 6. What each step cost

All values come from the blocks above; the Opti-KRON row uses the assignment
the MILP chose in §4.

| Step | Kept | Matrix | Worst error on test day | What was given up |
|---|---|---|---|---|
| original | 22 buses | 86 nodes | — | — |
| neutral Kron | 22 buses | 66 nodes | 7.67 V | neutral voltages and currents; finite earthing |
| simplify | 18 buses | 70 nodes | round-off | voltages at 4 pass-through poles |
| Opti-KRON (box, Ē = 0.01) | 11 buses | 42 nodes | 2.14 V (0.25 V lifted) | exact device locations; currents of eliminated lines |

!!! tip "The workflow in four lines"
    1. Check earthing before eliminating neutrals.
    2. Simplify when pass-through voltages do not matter.
    3. Reduce loaded buses with Opti-KRON, using a set built from representative
       data and keeping the transformer buses.
    4. Verify on loadings the reduction has not seen, and lift the answer back.

```@example wf
# keep the table above in step with the computed values # hide
@assert round(e_nk; digits = 2) == 7.67 && round(e_ok; digits = 2) == 2.14 # hide
@assert round(e_ok_lift; digits = 2) == 0.25 # hide
@assert size(ybus_passive(sp).Y, 1) == 70 && size(ybus_passive(red).Y, 1) == 42 # hide
nothing # hide
```
