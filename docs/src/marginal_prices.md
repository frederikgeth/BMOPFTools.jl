# [Marginal prices](@id marginal-prices)

## What does a solved OPF say about the value of power?

What does one more kilowatt-hour cost the system when it is drawn by a
single-phase load on phase a, by a load connected between two phases, or by a
delta-connected device? [`opf_marginal_prices`](@ref) answers that for every
device coil of a solved OPF, and for any terminal pair you name. It reads the
duals the solver already returned, so it makes no extra solve.

In a transmission model this quantity is the locational marginal price, and it
is the dual of a nodal power balance. The multiconductor OPF differs in two
ways:

- Kirchhoff's current law is written in **current**, so its dual is a price of
  current, not of power.
- A device draws power **between two terminals** of a bus (phase to neutral,
  phase to phase), not from a node to ground.

Both are handled by pricing power on a terminal pair, called a port here.

**Prerequisites:** [Optimal power flow](opf.md) and
[Extending the OPF model](differentiable_extensions.md) for the staged API.

## The port price

Let ``\mu_k`` be the complex dual of the real and imaginary KCL rows at
terminal ``k`` of a bus, and ``U_k`` the terminal voltage. The price of active
and reactive power withdrawn across the port between terminals ``a`` and ``b``
is

```math
\pi_P + j\,\pi_Q = \left(\frac{\mu_a - \mu_b}{U_a - U_b}\right)^{*}
```

Earth has ``\mu = 0`` and ``U = 0``, so a port to earth is the per-phase nodal
price of a three-wire model. A phase-to-neutral port, a phase-to-phase port and
each coil of a delta device are the same expression with different terminals.

For a load, the expression is the stationarity condition of the coil current,
so it equals the dual of the load's own `P = Re(U I*)` row.
`opf_marginal_prices` checks that agreement for AC and DC loads and reports the
largest mismatch. The same is not true of a generator or an IBR: its cost is
written on the same current, and a current limit acts on it too, so the dual of
its power row is not its port price.

Three consequences are worth knowing before reading a report:

- **Phases differ.** In an unbalanced feeder the three phase-to-neutral prices
  at one bus are different numbers, and one of them can be negative.
- **Phase to neutral is not phase to earth.** With a floating neutral the two
  ports have different voltages and different prices.
- **A port needs a voltage.** A price divides by the port voltage. A
  neutral-to-earth port sits at a few volts and has no usable price; the
  report marks it `indeterminate` instead of returning a large number.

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

## Delivered power and nominal demand

For a load, two different questions have two different answers:

- `active_price` and `reactive_price` are the price of power **delivered**
  across the port: what one more kilowatt-hour drawn there costs, whatever
  draws it.
- `nominal_active_price` and `nominal_reactive_price` are the price of the
  load's **nominal demand**: what raising `p_nom` or `q_nom` by one unit costs.

For a constant-power load they are the same number. A voltage-dependent load
(constant impedance, constant current, ZIP, exponential) draws only a share of
its nominal power at the solved voltage, and its nominal-demand price is the
delivered-power price times that share. Below nominal voltage it is the
smaller of the two in magnitude.

## DC network ports

Every load, source and converter port of the DC network is priced the same
way, from the duals of the DC KCL rows: ``\pi = (\mu_a - \mu_b)/(U_a - U_b)``,
with real quantities. These ports appear with `component_type` `:dc_load`,
`:dc_source` or `:dc_converter`, `bus` is then a `dc_bus`, and
`reactive_price` is `nothing`. A converter is listed twice: its AC coils as
`:ibr` and its DC port as `:dc_converter`.

## Decomposing a price

```julia
report = opf_marginal_prices(ctx; decompose=true)
port = first(report.port_prices)
port.components          # Dict: :energy, :loss, :voltage, :congestion, :device, :other
```

With `decompose=true` every price is split into parts that sum to it. The real
part of an entry is its share of the active price, the imaginary part its
share of the reactive price.

| Part | Source |
|---|---|
| `:energy` | The tariff shared by the voltage sources: the withdrawal itself. |
| `:loss` | The tariff times the change in network losses. |
| `:demand` | The tariff times the change in what the voltage-dependent loads draw as the voltage moves. Zero when every load is constant power. |
| `:voltage` | Active bus voltage limits. |
| `:congestion` | Active line, switch, transformer and DC-branch limits. |
| `:device` | Active generator, IBR, source and tap limits that are not held (see below). |
| `:other` | Active limits the engine does not classify, such as constraints added by a hook. |

`:energy`, `:loss` and `:demand` are the objective part, split by where the
power that the sources supply goes. The split needs one tariff: when the
solved objective is not the generation cost, or the voltage sources do not
share one cost in physical units, the three are given together as
`:objective`.

`:loss` and `:demand` can cancel. On a feeder whose load is a constant
impedance, a withdrawal lowers the voltage, the line loss rises, and the
impedance draws less by the same amount: the price is the tariff, with a
positive `:loss` and an equal negative `:demand`.

A part is the multiplier of its source times the response of the network to a
marginal withdrawal at the port **with the dispatch held**: every generator and
IBR coil keeps its active and reactive power, every DC source its power, every
free tap its position, and the voltage sources balance. A quantity that an
equation of the model already determines, such as the reactive power of an IBR
on a Volt-var curve, is not held twice; `report.decomposition["dropped_holds"]`
lists those. This is a held-dispatch convention. It reproduces the
implicit-function decomposition of Papavasiliou (2018) on the 15-bus case
(the paper's Table IV); that paper compares three decompositions, and with
several balancing devices the attribution depends on the response prescribed
for each.

Two things follow from that convention:

- **The parts are a description, not prices.** Holding something else shares
  the same total differently. Only the total is the sensitivity of the
  objective.
- **A held limit does not show up.** A generator at its active-power limit has
  its power held, so the limit contributes nothing to `:device`. What it does
  to the price appears in the other parts. An inverter's current limit does
  show up under `:device`: its power is held, but its current still moves with
  the voltage.
- **A split of an uncertain price is uncertain.** The parts can close
  algebraically while the report itself is `indeterminate`;
  `report.decomposition["price_status"]` repeats the status of the prices.

The decomposition differentiates the solved model once and makes a bounded
number of sparse solves per model: one factorization (two when held candidates
have to be dropped) and one solve per kind of source. Reading the parts then
grows with the number of ports. Its status is in `report.decomposition`. It is
`"indeterminate"`, with `W.PRICE.DECOMPOSITION_INDETERMINATE`, when the
objective is not a minimization, the model has a constraint it cannot
differentiate or a legacy nonlinear constraint, or the equations and the held
quantities do not determine every free variable (a variable added by a hook,
or a model built from several contexts). That last condition is checked from
the numerical rank of the system, not from its residuals. The prices are
unaffected.

In the one-call form, ask for it with `marginal_prices=:decomposed`.

## Reading the report

| Field | Meaning |
|---|---|
| `node_duals` | ``\mu`` per `(bus, terminal)`, in objective units per hour per ampere withdrawn. The primitive from which every price is derived. |
| `dc_node_duals` | The real KCL dual per `(dc_bus, terminal)` of the DC network, in the same unit. |
| `port_prices` | One [`OpfPortPrice`](@ref) per device coil, DC port and probe port: prices per kWh and per kvarh, port voltage in volts, and the power withdrawn in W and var (negative for an injecting device). |
| `settlement` | Per hour: `payments` by loads, `revenues` of sources, generators and IBRs, and their difference `surplus`. A converter on the DC network has a port on each side, both inside the network being priced; their net is `converter_net` and is in neither total. |
| `self_checks` | Largest mismatch against device power rows, largest dual on a grounded terminal, and the number of weakly active constraints. |
| `decomposition` | Status of the optional decomposition, what was held, the reference energy price and the residuals. |
| `findings` | [`PRICE` Finding codes](findings.md). |

Prices carry the unit of the objective. With the default generation-cost
objective they are currency per kWh. With a loss objective they are watts of
loss per kW delivered. A composed or regularized objective raises
`I.PRICE.OBJECTIVE_NOT_PURE_COST` so the unit is never assumed.

The settlement difference is reported, not asserted to be positive. Prices
from a local solution of a nonconvex problem do not guarantee that payments
cover revenues.

## When prices are not reported

| Status | Condition |
|---|---|
| `inapplicable` | The model is not solved to a locally optimal point, the solver returned no duals, the model has no objective, or it has discrete variables. No prices are returned. |
| `indeterminate` | The solver stopped at an almost-optimal point, an active inequality has a vanishing multiplier, a blocking differentiability annotation is declared, or a self-check failed. Prices are returned with the Finding that explains the doubt. |
| port `indeterminate` | The port voltage is below `min_port_voltage` times the largest terminal voltage at the bus. |

A vanishing multiplier on an active limit is a warning about sensitivity. The
solution may sit where the limit starts or stops binding, where a price can
change with the direction of the change in demand. It can also accompany a
perfectly well-defined price. The check is conservative and the report says
what it detected; it does not establish that the multipliers are nonunique.

## Evidence

- **Published values.** The 15-bus radial network of Papavasiliou (2018),
  Section IV, is reproduced: the price of real power at all 14 load buses
  agrees with the paper's Tables II and III to 0.01 \$/MWh, the last printed
  digit, both without line limits and with a binding line limit. The paper is
  single-phase and writes the balance in power; here the prices come from the
  KCL duals of a current-voltage model.
- **Balanced embedding.** The same network built as three mutually coupled
  phases with the same positive-sequence impedance gives the published price
  on every phase-to-neutral port.
- **Independent routes.** On a four-wire feeder with a floating neutral, the
  prices agree with the duals of explicit power rows in an independently
  written model, and with the sensitivity of the optimal cost that DiffOpt
  computes through the optimality conditions.
- **Published decomposition.** With the line limit binding, the loss and
  transmission parts of the 15-bus case agree with the paper's Table IV: the
  transmission part to 0.01 \$/MWh, the loss part to 0.02 \$/MWh, which is the
  rounding the paper itself reports between its parts and its prices.
- **Held-dispatch route.** On the four-wire feeder with a binding voltage
  limit, the energy and loss parts equal the prices of a second solve in which
  the generator is fixed at the dispatch found and the limit is removed.
- **Closed forms.** A resistive feeder gives the load price, the
  nominal-demand price of a constant-impedance load, and the price at a DC
  load fed through a converter and a DC branch.

No published prices for a network with an explicit neutral were found to
compare against. The [validation matrix](@ref validation-matrix) lists the
test sets and thresholds.

A. Papavasiliou, "Analysis of distribution locational marginal prices", *IEEE
Transactions on Smart Grid* 9(5), 2018,
[doi:10.1109/TSG.2017.2673860](https://doi.org/10.1109/TSG.2017.2673860).

## Scope

- Prices are local: they describe the solution the solver returned.
- Device coils built by a custom device builder are not listed; price them
  with a probe port.
- Probe ports are AC only.
- The cross-check against device power rows covers loads and DC loads. A
  generator or IBR has its cost written on the same coil current, so the dual
  of its power row is not its port price.
