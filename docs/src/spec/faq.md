# [Modeling notes and FAQ](@id Modelling-notes-and-FAQ)

Practical questions that recur when building cases, answered for the BMOPFTools
implementation (some answers differ from guidance written for the Task Force PDF).
Symbols are defined in [Notation](notation.md).

## How do I model a constant-impedance or constant-current load?

Use the [load](load.md) `model` field: `constant_impedance` ($P\propto|V|^2$),
`constant_current` ($P\propto|V|$), or a full `zip` mix, with `v_nom` giving the
reference voltage (required for `zip` and `exponential`). A constant-impedance load
does not need to be emulated with a [shunt](shunt.md).

## How do I define a triplex (split-phase service) load?

As one or more **single-phase** loads across the triplex terminals. For a 1 kW load
across legs `1`–`2` of a triplex bus with `terminal_names` `["1","n","2"]`, define a
`SINGLE_PHASE` load with `terminal_map` `["1","2"]` and `p_nom` `[1000.0]`. A
two-terminal `SINGLE_PHASE` map is modeled across exactly those two terminals (here
line-to-line, 240 V), not phase-to-ground — see [Loads](load.md).

## I converted a wye load to delta with the standard transform and got a different answer. Why?

Because a distribution **wye load is four-wire** — three phase branches to a *neutral
return* conductor — whereas the textbook delta–wye (Y–Δ) transform assumes a *three-wire*
wye with no return (a graph-theoretic star). The transform is **not applicable** to a
wye-with-neutral load. Model the wye and delta connections directly via the load
`configuration` field; do not pre-transform.

## How do I model a three-wire wye load (no neutral return)?

Add a **floating midpoint** terminal at the bus and connect three single-phase loads (or
a wye-with-return whose neutral ties to that floating node) across the phases to it. The
floating node carries no external connection, so it enforces the zero-return-current
condition of a true three-wire star. There is no dedicated "wye-without-neutral" load
subtype.

## How do I get center-tap transformer impedances from OpenDSS or Gridlab-D?

**OpenDSS** specifies the three inter-winding short-circuit reactances
$\texttt{Xhl},\texttt{Xlt},\texttt{Xht}$ (% p.u.). These map to the per-winding
reactances by the star (T) transform

```math
\begin{bmatrix}\texttt{Xh}\\ \texttt{Xl}\\ \texttt{Xt}\end{bmatrix}
=\frac12
\begin{bmatrix}1&-1&1\\1&1&-1\\-1&1&1\end{bmatrix}
\begin{bmatrix}\texttt{Xhl}\\ \texttt{Xlt}\\ \texttt{Xht}\end{bmatrix},
```

then to ohms via the winding voltage/power base. [Transformer impedance
bases](../conversion.md#Transformer-impedance-bases) gives the full partitioning (and
warns against the common $\texttt{Xhl}/2$ shortcut, which is wrong for center-tap
under unbalance).

**Gridlab-D** gives per-unit primary `impedance` and secondary `impedance1` with a
`power_rating` for the *whole* transformer. The per-winding SI impedances are

```math
\textcolor{brown}{Z_i} = \texttt{impedance}\cdot\frac{3}{1000}\cdot\frac{\texttt{primary\_voltage}^2}{\texttt{power\_rating}},
\qquad
\textcolor{brown}{Z_j} = \texttt{impedance1}\cdot\frac{3}{1000}\cdot\frac{\texttt{secondary\_voltage}^2}{\texttt{power\_rating}},
```

where 1000 converts the kVA rating to VA. The factor 3 applies when `power_rating` is the
only rating given: Gridlab-D then assigns a third of it to each phase and uses that phase
rating as the base. When the rating of the connected phase is given (`powerA_rating`,
`powerB_rating` or `powerC_rating`), use that rating without the factor 3. The formulas need
a nonzero `impedance1`; without one, Gridlab-D derives the winding impedances from
`impedance` by fixed fractions.

!!! note "Which conversions are automatic"
    `from_dss` delivers the OpenDSS star values directly (PowerIO's BMOPF export
    carries them), so an OpenDSS import needs no manual conversion. BMOPFTools has no
    native Gridlab-D reader; apply the Gridlab-D formulas by hand. The formulas are
    given here for authors constructing data by hand or auditing an import.
