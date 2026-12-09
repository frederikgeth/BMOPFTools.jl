# [Comparing OPF objectives on one feeder](@id tutorial-objectives)

This tutorial is for readers who can already run [`solve_opf`](@ref) and want
to choose what the OPF minimizes. It solves one unbalanced four-wire LV feeder
under six objectives and compares cost, losses, voltage unbalance, and neutral
current. Afterward you can compose an objective from terms, read the trade-offs
it makes, and record the weights you used.

By default `solve_opf` minimizes generation cost. Least-cost dispatch puts no
price on losses or on unbalance, so on a distribution feeder it may not answer
the question you are asking.

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus **JuMP** and **Ipopt**, or
    `julia --project=docs` from a clone of the repository. The page uses the
    JSON input format from the [end-to-end tutorial](tutorial_end_to_end.md).
    Building it runs six Ipopt OPF solves on a three-bus case. The reference
    for each objective term is [Choosing an objective](objectives.md).

## The feeder

A 230 V four-wire feeder, two spans, with a badly unbalanced load at the far end
(7 kW / 1.5 kW / 0.8 kW). Two things can respond: a four-leg STATCOM at the
midpoint, and an expensive local generator at the load end. The grid supply
is cheap (0.30/kWh) and far away; the local generator is dear (0.45/kWh) and
close.

Because of that price gap, minimizing cost and minimizing losses lead to
different dispatches.

```@example objectives
using BMOPFTools, JuMP, Ipopt, Printf

feeder() = parse_bmopf("""
{"bus":{
  "src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"],
         "v_min":[200.0,200.0,200.0],"v_max":[260.0,260.0,260.0]},
  "mid":{"terminal_names":["a","b","c","n"],
         "v_min":[200.0,200.0,200.0],"v_max":[260.0,260.0,260.0]},
  "end":{"terminal_names":["a","b","c","n"],
         "v_min":[200.0,200.0,200.0],"v_max":[260.0,260.0,260.0]}},
 "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944],
     "cost":[0.30,0.30,0.30]}},
 "linecode":{"lc":{"R_series_1_1":0.16,"R_series_2_2":0.16,"R_series_3_3":0.16,
                   "R_series_4_4":0.16,
                   "X_series_1_1":0.07,"X_series_2_2":0.07,"X_series_3_3":0.07,
                   "X_series_4_4":0.07}},
 "line":{"l1":{"bus_from":"src","bus_to":"mid",
     "terminal_map_from":["a","b","c","n"],"terminal_map_to":["a","b","c","n"],
     "linecode":"lc","length":1.0},
         "l2":{"bus_from":"mid","bus_to":"end",
     "terminal_map_from":["a","b","c","n"],"terminal_map_to":["a","b","c","n"],
     "linecode":"lc","length":1.0}},
 "load":{"ld":{"bus":"end","terminal_map":["a","b","c","n"],
     "configuration":"WYE","p_nom":[7000.0,1500.0,800.0],
     "q_nom":[1200.0,300.0,150.0]}},
 "ibr":{"statcom":{"bus":"mid","terminal_map":["a","b","c","n"],
     "topology":"FOUR_LEG","prime_mover":"STATCOM",
     "s_max":[8000.0,8000.0,8000.0],
     "p_max":[4000.0,4000.0,4000.0],"p_min":[-4000.0,-4000.0,-4000.0],
     "dc_link_coupled":true,
     "cost":[0.0,0.0,0.0]}},
 "generator":{"dg":{"bus":"end","terminal_map":["a","b","c","n"],
     "configuration":"WYE",
     "p_max":[3000.0,3000.0,3000.0],"p_min":[0.0,0.0,0.0],
     "q_max":[1500.0,1500.0,1500.0],"q_min":[-1500.0,-1500.0,-1500.0],
     "cost":[0.45,0.45,0.45]}}}
""";from_string=true)
nothing # hide
```

## One harness, six objectives

Each study builds the model without its default objective, assembles terms,
sets them, enforces KCL, and solves. The reported quantities are physical
(currency per hour, W, V, A), so they are comparable across objectives.
`study` prints one row and returns the same values for the comparisons below.

```@example objectives
function study(label, maketerms)
    ctx = build_opf_model(feeder(); add_objective = false)
    set_opf_objective!(ctx, maketerms(ctx))
    m = opf_model(ctx)
    set_attribute(m, "print_level", 0)
    optimize_opf!(ctx)                     # finalize KCL and solve once
    @assert is_solved_and_feasible(m) # hide
    res = extract_result(ctx)
    v2(b) = hypot(value.(opf_sequence_voltage(ctx, b; component = :negative))...) *
            opf_physical_scale(ctx, :V; bus = b)
    In = hypot(value.(opf_neutral_current(ctx, "line", "l2"; side = :to))...) *
         opf_physical_scale(ctx, :A; bus = "end")
    r = (cost = value(generation_cost(ctx)), loss = res["losses"]["p_loss"],
         v2mid = v2("mid"), v2end = v2("end"), In = In)
    @printf("%-20s cost=%6.3f  loss=%7.1f W  |V2|mid=%5.3f V  |V2|end=%5.3f V  |In|=%5.2f A\n",
            label, r.cost, r.loss, r.v2mid, r.v2end, r.In)
    return r
end

r = Dict(
    :cost    => study("min cost",      ctx -> [opf_generation_cost_term(ctx)]),
    :loss    => study("min loss",      ctx -> [opf_loss_term(ctx)]),
    :v2sq    => study("min |V2|^2",    ctx -> [opf_sequence_term(ctx, ["mid","end"]; norm = :squared)]),
    :v2l1    => study("min |V2| (L1)", ctx -> [opf_sequence_term(ctx, ["mid","end"]; norm = :magnitude)]),
    :in      => study("min |In|^2",    ctx -> [opf_current_term(ctx, [("line","l2",:to)])]),
    :blended => study("cost + unbal",  ctx -> [opf_generation_cost_term(ctx; weight = 1.0),
                                               opf_sequence_term(ctx, ["mid","end"];
                                                                 norm = :squared, weight = 2e-3)]))
nothing # hide
```

## Reading the table

These ratios are computed from the rows above:

```@example objectives
ratio(a, b, f) = getfield(r[a], f) / getfield(r[b], f)
@printf("loss (min loss)     / loss (min cost)   = %.2f\n", ratio(:loss, :cost, :loss))
@printf("cost (min loss)     / cost (min cost)   = %.2f\n", ratio(:loss, :cost, :cost))
@printf("loss (min |V2|^2)   / loss (min cost)   = %.2f\n", ratio(:v2sq, :cost, :loss))
@printf("cost (cost + unbal) / cost (min cost)   = %.4f\n", ratio(:blended, :cost, :cost))
@printf("|V2|end (cost + unbal) / |V2|end (min cost) = %.2f\n", ratio(:blended, :cost, :v2end))
@assert ratio(:loss, :cost, :loss) < 0.35                    # hide
@assert 1.2 < ratio(:loss, :cost, :cost) < 1.35              # hide
@assert 1.7 < ratio(:v2sq, :cost, :loss) < 2.5               # hide
@assert r[:in].v2end > maximum(r[k].v2end for k in keys(r) if k != :in) # hide
@assert r[:in].v2mid > maximum(r[k].v2mid for k in keys(r) if k != :in) # hide
@assert r[:in].In < 0.01 * r[:cost].In                       # hide
@assert ratio(:blended, :cost, :cost) < 1.01                 # hide
@assert r[:blended].v2end < r[:cost].v2end                   # hide
const NORMTOL = 1e-3  # V; far above Ipopt's default tol (1e-8) and the norm's ε smoothing  # hide
@assert abs(r[:v2sq].v2end - r[:v2l1].v2end) < NORMTOL       # hide
@assert abs(r[:v2sq].v2mid - r[:v2l1].v2mid) < NORMTOL       # hide
nothing # hide
```

Cost and losses lead to different dispatches. Least-cost dispatch leaves the
expensive local generator idle and sends all the power down the resistive
feeder. Least-loss dispatch buys the dearer local power instead: it cuts the
losses to about a quarter of the least-cost value, for about a quarter more
money (first two ratios). When prices differ by location, minimizing losses is
a poor proxy for minimizing cost.

Balancing voltage costs losses. Driving `|V₂|` toward zero roughly doubles the
losses relative to least-cost dispatch (third ratio), because the STATCOM
circulates active power between phases and that circulation flows through the
line resistance.

Voltage unbalance and current unbalance conflict on this feeder. Minimizing the
neutral current drives `|In|` close to zero and gives the largest `|V₂|` of all
six rows, larger even than least-cost dispatch, which ignores unbalance. Zero
neutral current and balanced voltage are different conditions. If someone says
they minimize unbalance, ask which unbalance.

A small weight buys an inexpensive improvement. The combined objective changes
the cost by less than 1 % and lowers `|V₂|` at the load end (last two ratios).
That is the flat part of the Pareto front; going all the way to balanced
voltage is the expensive part.

The two norms of `|V₂|` give the same row here. The `:magnitude` (group-lasso)
norm differs from `:squared` only when the targets are independently
controllable, and on this radial feeder `mid` and `end` share one compensator.
[Pitfalls](@ref objective-pitfalls) on the objectives page says when to choose
each norm.

The harness calls [`optimize_opf!`](@ref), which finalizes KCL before solving.
A model solved before KCL is finalized has disconnected buses, so an unbalance
objective can reach zero with every compensator idle. `JuMP.optimize!` and
`extract_result` refuse an unfinalized context; building with
`kcl_guard=false` turns off the optimize-time check.

## What you combined is recorded

A weighted objective whose weights are not written down cannot be reproduced.
Every term registers its weight, units, and purpose:

```@example objectives
ctx = build_opf_model(feeder(); add_objective = false)
set_opf_objective!(ctx, [opf_generation_cost_term(ctx; weight = 1.0),
                         opf_sequence_term(ctx, ["mid","end"];
                                           norm = :squared, weight = 2e-3)])
for (_, r) in sort(collect(opf_regularizations(ctx)); by = first)
    println(rpad(r.name, 32), " weight=", rpad(r.weight, 8), " units=", r.units)
end
```

Look at the `units` field. A weight of `2e-3` here means per V²; the same number
against `norm = :magnitude` would mean per V, a different trade-off, and the
objective value would look plausible either way. Weights are declared per
physical unit so that this stays visible and so that the same specification
gives the same answer with `per_unit = true` and `per_unit = false`.

Other mistakes with composed objectives also fail silently, such as sizing `ε`
from a unit-conversion factor or putting a smoothed norm inside a ratio.
[Pitfalls](@ref objective-pitfalls) lists them with their effects.

## Where to go next

- [Choosing an objective](objectives.md): the full catalog, the ε guidance,
  and which quantities need a square root.
- [D-STATCOM unbalance study](@ref statcom-unbalance): how a four-leg converter
  balances a feeder.
