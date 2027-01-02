# [Marginal prices](@id marginal-prices)

## [The value of power at a port](@id What-does-a-solved-OPF-say-about-the-value-of-power?)

What does one more kilowatt-hour cost the system when it is drawn by a
single-phase load on phase a, by a load connected between two phases, or by a
delta-connected device? [`opf_marginal_prices`](@ref) answers that for every
device coil of a solved OPF, and for any terminal pair you name. It reads the
duals the solver already returned, so it makes no extra solve.

The multiconductor OPF writes Kirchhoff's current law in current, and its
devices draw power between two terminals of a bus. Both are handled by pricing
power on a terminal pair, called a port here. Why these prices behave so
differently from transmission LMPs, with worked cases, is explained in
[Marginal prices at electrical ports](dlmp_explained.md). This page is the
reference: the formula, the API, the report and its rules.

**Prerequisites:** [Optimal power flow](opf.md) and the
[staged API](@ref staged-api).

## The port price

### Where the formula comes from

Each terminal ``k`` of a bus has two KCL rows, for the real and the imaginary
part of the current. Each row says that the currents into the terminal sum to
zero. Write ``\mu_k`` for the complex number made of their two duals. For a
minimization, ``\mu_k`` is what the objective gains per ampere drawn out of the
terminal by something the model does not contain.

Now add such a thing: a small constant-power withdrawal ``dS = dP + j\,dQ``
across the port between terminals ``a`` and ``b``, at the solved port voltage
``U_{ab} = U_a - U_b``. To draw ``dS`` it must carry the current

```math
dI = \left(\frac{dS}{U_{ab}}\right)^{*}
```

out of terminal ``a`` and back into terminal ``b``. The objective therefore
changes by the real inner product of ``\mu_a - \mu_b`` with ``dI``: one dual
with a plus sign for the current leaving ``a``, the other with a minus sign for
the current returning to ``b``. Collecting the factors of ``dP`` and ``dQ``
gives the price of active and reactive power across the port,

```math
\pi_P + j\,\pi_Q = 1000\,\frac{\text{W}}{\text{kW}} \times
\left(\frac{\mu_a - \mu_b}{U_a - U_b}\right)^{*}.
```

The difference of duals is the two terminals, the conjugate is the one in
``dI``, and the sign is that of a withdrawal. With ``\mu`` in objective units
per hour per ampere (`node_duals`) and ``U`` in volts, the ratio is in
objective units per watt-hour. The factor 1000 gives the per-kWh and per-kvarh
prices the report prints. Without it, a price recomputed from the exported
duals comes out 1000 times too small. Earth has ``\mu = 0`` and
``U = 0``, so a port to earth is the per-phase nodal price of a three-wire
model, provided that the model fixes the voltage of that zone to earth (see
[Zones without a voltage reference](@ref price-floating-zones)). A
phase-to-neutral port, a phase-to-phase port and each coil of a delta device are
the same expression with different terminals.

For a load, the expression is also the stationarity condition of the coil
current, so it equals the dual of the load's own `P = Re(U I*)` row.
`opf_marginal_prices` checks that agreement for AC and DC loads and reports the
largest mismatch. The same is not true of a generator or an IBR: its cost is
written on the same current, and a current limit acts on it too, so the dual of
its power row is not its port price.

### [Zones without a voltage reference](@id price-floating-zones)

A delta winding passes no current to earth. If nothing behind it is earthed
and no capacitance to earth is modeled, as in an unearthed (IT) island, every
current that enters the zone also leaves it within the zone. Two things
follow. A withdrawal between one terminal and earth has no return path, so its
price does not exist. The voltages of the zone can also shift together, and
so can its duals ``\mu``, without changing any equation, so the values the
solver returns for them depend on its start point.

Differences inside the zone do not have this freedom. A port between two
terminals of the zone, and hence every delta coil, has a price and is
`assessed`. A port from the zone to earth, or to a terminal of another zone, is
`indeterminate`, and its `reason` names the zone. The Finding
`I.PRICE.UNREFERENCED_ZONE` reports each such zone, and
`indeterminate_node_duals` lists the duals concerned.

A zone is fixed to earth by an earthed terminal, a voltage source, a shunt or a
line shunt admittance to earth, a transformer neutral impedance, or a
constant-impedance load between a terminal and earth. A star winding with no
neutral in its map is built from phase to earth and fixes it too. If every
winding of the unit is built so, the unit joins its zones into one, which
another element must fix.

Coils with a given power, that is, all other loads and generators or IBRs with
fixed output, fix a zone only under two conditions:

- Their currents can balance among themselves. The current of a lone coil has no
  way back, and neither has that of several coils whose currents all point the
  same way, such as two loads on one phase. If a generator or IBR of free power
  returns the current, the zone still counts as open, for the reason given below.
- Their responses to a common shift of the zone's voltages do not cancel. A coil
  that draws constant power ``S`` at voltage ``U`` changes its current by
  ``-\bar S\,\bar\delta/\bar U^2`` under a small shift ``\delta``. For equal powers on three
  balanced phases these changes sum to zero, so the common constant in ``\mu``
  stays open. The responses are computed at the solution, and a sum below 5 % of
  its terms counts as zero. Three equal loads made unequal by one percent already
  give about 10 %. Unequal constant powers can balance at two different voltages
  to earth. Each is a solution with prices of its own, and the report gives those
  of the solution the solver returned.

The same test applies between any two zones. It decides, for example, whether
the loads on a neutral that is not earthed fix its dual. If they are equal
constant powers on balanced phases they do not, and the price at each of those
phase-to-neutral ports is `indeterminate`.

A generator or IBR whose power is free fixes nothing, whether it returns through
earth or an earthed neutral conductor: a common shift of the voltages is absorbed
by its output. An IBR whose reactive power follows its voltage counts as free.
Costs or active limits may still determine the constant at the solution. The
report does not establish that. The ports of such a coil are therefore
`indeterminate`, and the settlement is `incomplete` when the coil delivers
power.

A terminal that no element touches is listed with a reason of its own: its
voltage and its dual have no meaning.

### Convergence with an open zone

Every zone whose constant is open makes the solver's equations singular. In an
island with no path to earth, its KCL rows sum to zero, so one of them is
redundant. The multipliers that this leaves open are the common constant of the
island's KCL duals, the neutral of a four-wire island included, and matching
values in the duals of the transformer that feeds it: those of its
current-coupling rows, or of its neutral-balance row where a star winding with a
neutral that is not earthed feeds the island. The price between two terminals of
the island does not depend on them. Solved in SI (`per_unit = false`) at Ipopt's
default tolerance of 10⁻⁸, that price was within about 10⁻⁵ of the closed form in
a test island, and in per unit within 10⁻⁷.

The solver can still fail there, or stop early. Ipopt divides its dual error by
the size of the duals, and the open constant can grow until a point far from
optimal passes. The report therefore computes the gradient of the Lagrangian
itself and compares it with the gradient of the objective. If the ratio exceeds
`self_check_tolerance`, `W.PRICE.SOLUTION_NOT_CONVERGED` is raised and the report
is `indeterminate`. The check needs no extra solve. It is skipped, and
`self_checks["stationarity_residual"]` is `nothing`, if the model has a constraint
that cannot be differentiated, such as an exact complementarity condition.

If the solver fails or the report is `indeterminate` for this reason, model the
capacitance to earth or the earthing. That removes both the open constant and the
singularity. The Ipopt option `perturb_always_cd = "yes"`, which regularizes the
equations at every step, helps only if the voltage of the island to earth is held
as well, and it does not make a price to earth defined.

The test for zones does not look through a transformer. The terminals of one winding side
count as fixed to one another, although an unearthed star point of a star-star
unit is held only by what is connected to its other side. With balanced
constant-power loads there, prices from a phase to that star point are `assessed`
but ill-conditioned.

The zones are found from the network data, and no rank of the whole model is
computed. A current added with [`add_terminal_injection!`](@ref) is not in the
data. If it is written in the terminal voltages, such as a resistance to earth, the KCL rows
show whether it fixes the zone. If it is a variable of its own, or if a
constraint added by a hook fixes a voltage, the zone stays `indeterminate`.

### [Zones with a weak voltage reference](@id price-weak-zones)

A zone whose only path to earth is a small capacitance, a small or nearly balanced
load, or a line conductor of high series impedance has prices to earth that are
defined but ill-conditioned. The solver stops with a residual ``r`` in the
stationarity equations. Summed over the zone, it moves the common constant of the
duals ``\mu`` by about ``r/Y``, with ``Y`` the admittance to earth. The voltage to
earth takes up the residual of the KCL rows in the same way. A price to earth
contains both errors. A price between two firmly joined terminals of the zone
contains neither.

The report estimates this error from the optimality conditions, linearized at the
solution, and takes the larger of two values:

- **The error at the solution.** The residual of the solution goes on the
  right-hand side, and the result is the error of ``\mu`` and ``U`` to first order.
- **The error at the solver's tolerance.** A residual of size `tol` and random sign is
  put on every stationarity equation. Where a small admittance holds a zone of ``N``
  terminals, the residuals of those terminals add up to ``\sqrt N`` times `tol`. How
  much residual a solve leaves depends on rounding, hence on the platform. This value
  does not depend on it.

Both are estimates, not bounds. The verdict rests on the larger one, the
`price_error_estimate` in the detail of the Finding. If it exceeds
`earth_price_tolerance` (10⁻³ by default, relative to the magnitude of the complex
price) for a port, the port and the report are `indeterminate`. The zone itself is
judged by the price to earth at its terminal of largest voltage.
`W.PRICE.WEAK_EARTH_REFERENCE` names the zone, once, and gives both values.
`indeterminate_node_duals` lists the duals of the zone, except those whose own price
to earth is asked for and found accurate. The Finding is also raised when no
requested port is affected. Its `n_unpriced_ports` is then 0, and the status of the
report does not change.

The estimates need second derivatives and an accurate linear solve. If the model
cannot be differentiated twice, for example because of an exact complementarity
condition, or if the linearized equations are too close to singular, the zone is
treated as if the error were too large, and `not_computed` in the detail of the
Finding says why.

Not every terminal is examined. The impedances of lines, switches and transformer
windings are added up along the path from each terminal to an earthed terminal or a
source, in ohms, whatever the per-unit bases. A winding counts with its leakage
impedance and with the paths of the opposite winding, referred by the square of the
voltage ratio. A terminal within 10 Ω is taken as firmly tied. So are two terminals
of one zone with at most 10 Ω between them: a price between them is not in doubt. In
384 solves of an island tied through 10 Ω, in one line or in ten, with 96 settings
of Ipopt's linear solver, the error was at most 6·10⁻⁹. A zone is not examined
either if its shunt admittance to earth is large enough that the error is at most 1
% of the tolerance. The equations are factorized only if some terminal remains, and
once.

The table is for a test island with a cable capacitance of 24 µS to earth. Each row
covers 576 runs: 192 settings of Ipopt's linear solver with three start points,
recorded in December 2026 on an Apple arm64 processor. The error is that of the
complex price to earth, relative to the price between two phases, which is accurate
to 10⁻⁸ in all runs. Another platform or other settings give other largest errors.

| Ipopt `tol` | | estimate at `tol` | largest error | reported |
|---|---|---|---|---|
| 10⁻⁸ (default) | per unit | 6·10⁻⁵ | 7·10⁻³ | `assessed` in 573 runs, with errors up to 6·10⁻⁴; `indeterminate` in the 3 with an error above 10⁻³ |
| 10⁻⁸ (default) | SI | 1.5·10⁻² | 3·10⁻² | `indeterminate` |
| 10⁻¹⁰ | per unit | 6·10⁻⁷ | 8·10⁻⁶ | `assessed` |
| 10⁻¹⁰ | SI | 1.5·10⁻⁴ | 4·10⁻⁴ | `assessed` |

The estimate at `tol` can be too small. The error exceeded it in 50 of the 576 runs
in SI at the default tolerance, by a factor of up to 2.2, and in 366 of the 576 in
per unit, by a factor of up to 109. There are three reasons. In per unit a row kept
a residual of up to 2.9 times `tol`. The residuals of the zone can share a sign:
their sum reached 7.2 times ``\sqrt N`` times `tol` in per unit and 2.2 times in SI.
The residual of the KCL rows, which moves the voltage to earth, is not in this
estimate, and it caused the largest error in per unit. The error at the solution
contains all three. In the runs with an error above 10⁻⁵ it was between 0.990 and
1.018 times the true error, so it finds the prices that the other estimate misses.

The status is the same in every run only where the estimate at `tol` decides it, as
in SI at the default tolerance. In per unit at the default tolerance the error at
the solution decides, and the status of this island can differ between runs and
platforms.

Use `per_unit = true`, which is the default, and set `tol` to 10⁻¹⁰ to obtain prices
to earth there, or model a firmer earthing. Do not use Ipopt's `perturb_always_cd`
where a small capacitance fixes the zone: the prices to earth are then less
accurate.

For an island that a series resistance ties to earth, the outcome at the default
tolerance was, over 96 settings of the linear solver (48 for the 110 lines):

| Tie | | largest error | reported |
|---|---|---|---|
| 1 kΩ | per unit | 7·10⁻⁷ | `assessed` |
| 1 kΩ | SI | 4·10⁻⁵ | `assessed` |
| 20 lines of 90 Ω | per unit | 8·10⁻⁶ | `assessed` |
| 20 lines of 90 Ω | SI | 2·10⁻³ | `assessed` in 72 runs, with errors up to 2·10⁻⁶; `indeterminate` in 24 |
| 110 lines of 99 Ω | per unit | 4·10⁻⁴ | `assessed` |
| 110 lines of 99 Ω | SI | 4·10⁻² | `indeterminate` |
| 1 MΩ | per unit | 0.3 | `assessed` in 68 runs, with errors up to 6·10⁻¹⁰; `indeterminate` in 28 |
| 1 MΩ | SI | above 1 | `indeterminate` |

As the admittance to earth goes to zero, the estimate grows without bound. Once no
tie is left, the zone is one [without a voltage reference](@ref price-floating-zones)
and is reported as `I.PRICE.UNREFERENCED_ZONE` instead. The status of the report then
no longer depends on its ports to earth, because their price does not exist and
nothing about the solution is in doubt.

### What to expect

Phases at one bus have different prices, phase to neutral differs from phase to
earth, and a price can be negative without reverse flow. The
[technical note](dlmp_explained.md) shows each with a worked case. A port needs
a voltage: a neutral-to-earth port sits at a few volts and is reported
`indeterminate` instead of returning a large number.

## Usage

```julia
using BMOPFTools, JuMP, Ipopt

ctx = build_opf_model(net)
optimize_opf!(ctx)
report = opf_marginal_prices(ctx)

report.status                       # :assessed, :inapplicable or :indeterminate
for port in report.port_prices
    println(port.component_type, " ", port.component_id, " coil ", port.coil,
            " ", port.terminal_from, "-", something(port.terminal_to, "earth"),
            ": ", port.active_price, " per kWh, ",
            port.reactive_price, " per kvarh")
end
```

Add probe ports to price a terminal pair that carries no device:

```julia
report = opf_marginal_prices(ctx;
    ports=[("bus7", "b", "c"), ("bus7", "a", nothing)])   # nothing is earth
```

The one-call form writes the same content to the result dictionary:

```julia
result = solve_opf(net; marginal_prices=true)
result["marginal_prices"]["port"]
```

Over several periods, [`solve_multiperiod_opf`](@ref) takes the same keyword
and writes each period's prices to `result["periods"][k]["marginal_prices"]`.
Its objective is a cost in currency, each period's cost rate times the
period's duration, so the raw dual of a period's row is the duration times
the snapshot price. Each period's duals are divided by its duration before
they are reported, and a period's prices read as a snapshot's, per kWh. The
decomposition is not offered there (see
[Cost and applicability](#Cost-and-applicability)).

## Delivered power and nominal demand

For a load, two different questions have two different answers:

- `active_price` and `reactive_price` are the price of power **delivered**
  across the port: what one more kilowatt-hour drawn there costs, whatever
  draws it.
- `nominal_active_price` and `nominal_reactive_price` are the price of the
  load's **nominal demand**: what raising `p_nom` or `q_nom` by one unit costs.

The rule that links them is one multiplication: the nominal-demand price is
the delivered-power price times the load law's factor at the solved voltage,
the power the load draws per unit of its nominal power. For a constant-power
load the factor is one and the two prices are the same number. For a
constant-impedance load at 95 % of nominal voltage it is 0.95² ≈ 0.90. The
factor can exceed one, below nominal voltage for a load whose exponent is
negative, and above nominal voltage for one whose exponent is positive.

## DC network ports

Every load, source and converter port of the DC network is priced the same
way, from the duals of the DC KCL rows: ``\pi = 1000\,(\mu_a - \mu_b)/(U_a - U_b)``
per kWh,
with real quantities. These ports appear with `component_type` `:dc_load`,
`:dc_source` or `:dc_converter`, `bus` is then a `dc_bus`, and
`reactive_price` is `nothing`. A converter is listed twice: its AC coils as
`:ibr` and its DC port as `:dc_converter`.

## Decomposing a price

### Two different questions

The price is what the objective gains if the withdrawal grows and the OPF is
solved again. The parts say, with the dispatch held where the optimizer left
it, which source or limit accounts for how much of that price. Each part is one
multiplier times the network's response to the withdrawal, and the parts sum
to the price exactly. How the total is shared depends on what is held; the
[technical note](@ref dlmp-decomposition)
draws the two questions side by side.

```julia
report = opf_marginal_prices(ctx; decompose=true)
port = first(report.port_prices)
port.components   # Dict: :energy, :loss, :demand, :voltage, :congestion, :device, :other
```

The real part of an entry is its share of the active price, the imaginary part
its share of the reactive price. In the one-call form, ask for it with
`marginal_prices=:decomposed`.

### What is held

Every generator and IBR coil keeps its active and reactive power, every DC
source its power, every free tap its position, and the voltage sources
balance. A quantity that an equation of the model already determines is not
held as well; `report.decomposition["dropped_holds"]` lists those. Such a
quantity can still move. The reactive power of an IBR on a Volt-var curve
follows the voltage. The active power of a converter that controls its DC
voltage follows the DC load.

This is a held-dispatch convention. Papavasiliou (2018), Section III-A,
Proposition 3.1, derives the price as a sum of such terms by treating the
power-flow equations as an implicit function of the injections, and compares
that decomposition with two others. With several devices that balance the
network, the attribution depends on the response prescribed for each. Hanif et
al. (2018) give a related decomposition for multiphase networks with wye and
delta connections, on a linear approximation of the power flow.

### The parts

The parts add up to the price.

| Part | Source |
|---|---|
| `:energy` | The tariff shared by the voltage sources: the withdrawal itself. |
| `:loss` | The tariff times the change in the branch losses ([`opf_total_loss`](@ref) over lines, transformers and DC branches). Dissipation in the shunt conductances is in `:demand`. |
| `:demand` | The tariff times the change in what the loads and the standalone shunts draw as the voltage moves. Zero when every load is constant power and there is no shunt conductance. |
| `:voltage` | Active bus voltage limits. |
| `:congestion` | Active line, switch, transformer and DC-branch limits. |
| `:device` | Active generator, IBR, source and tap limits that are not held. |
| `:other` | Active limits the engine does not classify, such as constraints added by a hook. |

`:energy`, `:loss` and `:demand` split the part owed to the objective by where
the power that the sources supply goes. That split is made only when it can be
justified, and otherwise the three are given together as `:objective`:

- the solved objective must be the generation cost itself;
- the voltage sources must share one tariff in physical units;
- the inventory must close: at every node the objective part must equal the
  tariff plus the loss and demand shares.

The third condition fails when a priced power moves under the holds. A
converter with a cost on its active power that controls its DC voltage is the
example: its cost enters the price of a DC withdrawal, and no loss exists to
call that difference. It also fails if something draws power that the
inventory does not list, such as a current added with
`add_terminal_injection!` or the antisymmetric part of a shunt's susceptance
matrix. `report.decomposition["energy_split"]` says whether
the split was made, and `"inventory_mismatch"` by how much the inventory
missed.

The check is made at every terminal, a terminal near earth included. It
compares the objective part less the loss and demand shares with the tariff
times the terminal voltage, before dividing by that voltage, and
`"inventory_mismatch"` is the largest difference divided by the largest voltage
at the bus, in currency per kWh. A port's energy part is the difference of two
such terminal residuals divided by the port voltage. A port that carries a
price has a voltage of at least `min_port_voltage` times that largest voltage,
so its energy part is within `2 * inventory_mismatch / min_port_voltage` of the
tariff. Without this, a consumption at a low-voltage terminal that the
inventory does not list would be reported as energy on every port that ends at
that terminal.

Every key in the table is present when the decomposition is assessed, with
`:objective` in place of `:energy`, `:loss` and `:demand` when the split is
not made.

### Worked example: loss and demand cancel

A 1000 V source feeds a constant-impedance load of 100 kW nominal through
0.5 Ω, at a tariff of 0.30 per kWh.

```julia
using BMOPFTools, JuMP, Ipopt

net = parse_bmopf("""
{"bus":{
    "sourcebus":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
    "bus1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"sourcebus","terminal_map":["1"],
     "v_magnitude":[1000.0],"v_angle":[0.0],"cost":[0.30]}},
 "linecode":{"lc":{"R_series_1_1":0.5}},
 "line":{"l1":{"bus_from":"sourcebus","bus_to":"bus1",
     "terminal_map_from":["1"],"terminal_map_to":["1"],
     "linecode":"lc","length":1.0}},
 "load":{"ld1":{"bus":"bus1","terminal_map":["1","n"],
     "configuration":"SINGLE_PHASE","p_nom":[100000.0],"q_nom":[0.0],
     "model":"constant_impedance","v_nom":[1000.0]}}}
"""; from_string=true)

ctx = build_opf_model(net)
optimize_opf!(ctx)
report = opf_marginal_prices(ctx; decompose=true, ports=[("bus1", "1", "n")])
probe = only(filter(p -> p.component_type == :probe, report.port_prices))
1000 .* real.((probe.active_price, probe.components[:energy],
               probe.components[:loss], probe.components[:demand]))
# (300.0, 300.0, 28.57, -28.57)   per MWh
```

The load bus sits at 952.4 V. One more kilowatt drawn there lowers the
voltage, which raises the line loss by 95.2 W and lowers what the impedance
draws by the same 95.2 W. The source supplies the kilowatt and nothing else,
so the price is the tariff, 300 per MWh, made of 300 for energy, +28.57 for
loss and −28.57 for demand. A loss part of zero would have been wrong here:
the losses do rise. The numbers are pinned by a closed-form test.

### What follows from the convention

- **The parts are a description, not prices.** Holding something else shares
  the same total differently. Only the total is the sensitivity of the
  objective.
- **A held limit does not show up.** A generator at its active-power limit has
  its power held, so the limit contributes nothing to `:device`. What it does
  to the price appears in the other parts. The current limit of a
  generator or inverter does show up under `:device`: its power is held, but its
  current still moves with the voltage.
- **A split of an uncertain price is uncertain.** The parts can close
  algebraically while the report itself is `indeterminate`;
  `report.decomposition["price_status"]` repeats the status of the prices.

### Cost and applicability

The decomposition differentiates the solved model once and makes a bounded
number of sparse solves per model: one factorization (two when held candidates
have to be dropped) and one solve per kind of source. Reading the parts then
grows with the number of ports.

Its status is in `report.decomposition`. It is `"indeterminate"`, with
`W.PRICE.DECOMPOSITION_INDETERMINATE`, when the objective is not a
minimization, the model has a constraint it cannot differentiate or a legacy
nonlinear constraint, or the equations and the held quantities do not
determine every free variable (a variable added by a hook, or a model built
from several contexts). That last condition is decided from the numerical rank
of the system in the model's working coordinates, after its rows are scaled to
unit size; small residuals alone do not show it. A refusal on rank means a
unique response was not established, not that none exists. The prices are
unaffected.

## Reading the report

| Field | Meaning |
|---|---|
| `node_duals` | ``\mu`` per `(bus, terminal)`, in objective units per hour per ampere withdrawn. The primitive from which every price is derived. It is the [`opf_physical_dual`](@ref) of the terminal's `kcl_r` and `kcl_i` rows, read through the same conversion as every other dual. |
| `indeterminate_node_duals` | The reason, per `(bus, terminal)`, for each entry of `node_duals` that is established only up to a constant common to its [zone](@ref price-floating-zones). In the result dictionary, the `status` and `reason` of each `node_dual` entry say the same. [`opf_physical_duals`](@ref) does not mark its `kcl_r` and `kcl_i` rows. |
| `dc_node_duals` | The real KCL dual per `(dc_bus, terminal)` of the DC network, in the same unit. |
| `port_prices` | One [`OpfPortPrice`](@ref) per device coil, DC port and probe port: prices per kWh and per kvarh, port voltage in volts, the power withdrawn in W and var (negative for an injecting device), and the `reason` for a port without a price. |
| `settlement` | Per hour, over assessed device ports: `payments` by loads, `revenues` of sources, generators and IBRs, and their difference `surplus`. A converter on the DC network has a port on each side, both inside the network being priced; their net is `converter_net` and is in neither total. `status` is `complete` or `incomplete`; `omitted_ports` lists the device ports that carry power but have no price, with their power. |
| `self_checks` | Largest mismatch against device power rows, largest dual on a grounded terminal, and the number of weakly active constraints. |
| `decomposition` | Status of the optional decomposition, what was held and dropped, whether the energy split was made, the reference energy price, the rank and the residuals. |
| `findings` | [`PRICE` Finding codes](findings.md). |

Prices carry the unit of the objective. With the default generation-cost
objective they are currency per kWh. With a loss objective they are watts of
loss per kW delivered. A composed or regularized objective raises
`I.PRICE.OBJECTIVE_NOT_PURE_COST` so the unit is never assumed.

The settlement difference is reported, not asserted to be positive. Prices
from a local solution of a nonconvex problem do not guarantee that payments
cover revenues.

Check `settlement["status"]` before reading the surplus. A device port whose
voltage is below the `min_port_voltage` cutoff, or that joins a zone without a
voltage reference to earth, has no price, so its payment or
revenue cannot be in the totals. When such a port carries power the settlement
is `incomplete`, `W.PRICE.SETTLEMENT_INCOMPLETE` is raised, and the port is
listed in `omitted_ports`. A 120 W load across a 12 V port between terminals at
230 V and 218 V, supplied losslessly at 0.30 per kWh, is an example: with the
default cutoff its payment of 0.036 per hour is missing and the surplus reads
−0.036 per hour; with `min_port_voltage = 0.01` the port is priced and the
surplus is zero. A probe port carries no power and does not affect
completeness. Completeness is separate from the status of the prices.

## When prices are not reported

| Status | Condition |
|---|---|
| `inapplicable` | The model is not solved to a locally optimal point, the solver returned no duals, the model has no objective, or it has discrete variables. No prices are returned. |
| `indeterminate` | The solver stopped at an almost-optimal point, the duals of a network with an [open zone](@ref price-floating-zones) do not satisfy the optimality conditions, an active inequality has a vanishing multiplier, a blocking differentiability annotation is declared, or a self-check failed. Prices are returned with the Finding that explains the doubt. |
| port `indeterminate` | The port voltage is below `min_port_voltage` times the largest terminal voltage at the bus. |
| port `indeterminate` | The port joins a [zone without a voltage reference](@ref price-floating-zones) to earth or to another zone. |

A vanishing multiplier on an active limit is a warning about sensitivity. The
solution may sit where the limit starts or stops binding, where a price can
change with the direction of the change in demand. It can also accompany a
perfectly well-defined price. The check is conservative and the report says
what it detected; it does not establish that the multipliers are nonunique.

The converse does not hold either: `assessed` means that the implemented checks
passed, not that the price is a two-sided derivative. On one lossless bus, let
a generator supply the first 1 kW at 0.10 per kWh and a voltage source that
cannot absorb power supply the rest at 0.30 per kWh, and serve a 1 kW load.
The cost falls at 0.10 per kWh with less load and rises at 0.30 per kWh with
more. Both limits bind with nonzero multipliers, so no multiplier vanishes and
the report is `assessed`; the price it returns is one supporting multiplier
between 0.10 and 0.30. Whether every admissible multiplier gives the same port
price is not checked.

## Evidence

Agreement with published values:

- **Prices.** The 15-bus radial network of Papavasiliou (2018), Section IV, is
  reproduced: the price of real power at all 14 load buses agrees with the
  paper's Tables II and III to 0.01 \$/MWh, the last printed digit, both
  without line limits and with a binding line limit. The paper is single-phase
  and writes the balance in power; here the prices come from the KCL duals of
  a current-voltage model.
- **Decomposition.** With the line limit binding, the loss and transmission
  parts agree with the paper's Section IV-B, Table IV: the transmission part
  to 0.01 \$/MWh, the loss part to 0.02 \$/MWh, which is the rounding the
  paper itself reports between its parts and its prices.

Both comparisons are single-phase and concern the price of active power. They
do not test the explicit neutral, phase-to-phase ports, reactive prices,
voltage-dependent loads or the DC network. No published prices for a network
with an explicit neutral were found to compare against. The evidence for those
is the package's own:

- **Balanced embedding.** The 15-bus network built as three mutually coupled
  phases with the same positive-sequence impedance gives the published price
  on every phase-to-neutral port.
- **Independent formulation.** On a four-wire feeder with a floating neutral,
  the prices of phase-to-neutral and phase-to-phase ports agree with the duals
  of explicit power rows in an independently written model. On a single-phase
  feeder with a grounded neutral, the load price also equals the sensitivity
  of the optimal cost that DiffOpt computes through the optimality conditions.
- **Held-dispatch route.** On the same feeder with a binding voltage limit,
  the energy and loss parts equal the prices of a second solve in which the
  generator is fixed at the dispatch found and the limit is removed.
- **Multiconductor mechanisms.** The four cases of the
  [technical note](dlmp_explained.md): a negative marginal loss on an unloaded
  phase and a negative price under a binding neutral rating, both against
  exact closed forms, and prices under a cross-phase overvoltage, with mutual
  reactance and with a floating neutral, against the duals of explicit power
  rows in an independent model.
- **Closed forms.** A resistive feeder gives the load price, the
  nominal-demand price of a constant-impedance load, the loss and demand parts
  of the worked example above, and the price and loss part at a DC load fed
  through a converter and a DC branch. A ZIP load is checked against DiffOpt.
- **Zone without a voltage reference.** In an unearthed delta island, the
  price between two terminals equals a closed form for four combinations of
  start point and unit mode, while the ports to earth are `indeterminate`. With
  line capacitance to earth in the same island, all ports are `assessed`.
  With loads of several kinds between the island and earth, or on a neutral that
  is not earthed, every `assessed` price is the same from three start points in
  per unit and one in SI, to 10⁻⁵ relative.

The [validation matrix](@ref validation-matrix) lists the test sets and
thresholds.

## References

- A. Papavasiliou, "Analysis of distribution locational marginal prices",
  *IEEE Transactions on Smart Grid* 9(5), 2018,
  [doi:10.1109/TSG.2017.2673860](https://doi.org/10.1109/TSG.2017.2673860).
- S. Hanif, M. Barati, A. Kargarian, H. B. Gooi and T. Hamacher, "Multiphase
  distribution locational marginal prices: approximation and decomposition",
  *IEEE Power & Energy Society General Meeting*, 2018.

## Scope

- Prices are local: they describe the solution the solver returned.
- Device coils built by a custom device builder are not listed; price them
  with a probe port. The check for a zone without a voltage reference reads the
  record of such a device in the network data, not what the builder stamped.
- Probe ports are AC only.
- The check for a zone without a voltage reference covers the AC network. On a
  DC network with no reference, a port to earth is not marked.
- The cross-check against device power rows covers loads and DC loads. A
  generator or IBR has its cost written on the same coil current, so the dual
  of its power row is not its port price.
