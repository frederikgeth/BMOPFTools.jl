# Capacitance from geometry

The conductors of a [line geometry](series_impedance.md) hold charge against
one another and against the earth. This page derives the per-meter capacitance
matrix $\textcolor{red}{\mathbf{C}}$ of the conductors and from it the shunt
susceptance of a [linecode](../line.md#Linecode). For the electric field the
earth is a perfect conductor at zero potential: its resistivity, which governs
the [series impedance](series_impedance.md), plays no part. Symbols are defined
in [Notation](../notation.md).

## 1. Data model

One field of the `line_geometry` entry selects how the capacitance of bare
conductors is computed.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `capacitance_model` | string | – | | `thin_wire` (default) or `charge_simulation` |

The conductors, their coordinates and the frequency are those of the geometry.
From [wire data](wire_data.md) come the capacitance radius of a bare conductor
and the insulation capacitance of a cable.

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `cap_radius` | $\textcolor{red}{a^{\text{c}}_i}$ | conductor $i$; default its outside radius |
| `x`, `y` | $\textcolor{red}{x_i}$, $\textcolor{red}{y_i}$ | conductor $i$ |
| insulation capacitance | $\textcolor{red}{C_{w}}$ | of a cable, see [Wire data](wire_data.md#Insulation-capacitance) |
| `frequency` | $\omega=2\pi\textcolor{red}{f}$ | |

With $\varepsilon_0=8.854\,187\,8128\times10^{-12}$ F/m, and
$\textcolor{red}{D_{ij}}$, $\textcolor{red}{S_{ij}}$ the distances between
conductors and to images defined on the
[series impedance](series_impedance.md#2.-Input-symbols) page.

## 3. The capacitance matrix

### Bare conductors above the earth

The conductors are parallel cylinders above a conducting plane, each at one
potential. Each lies wholly above the plane,
$\textcolor{red}{y_i}>\textcolor{red}{a^{\text{c}}_i}$, and no two touch. Their charges per meter $\mathbf{q}$ and potentials $\mathbf{v}$ are
related by the potential coefficients, $\mathbf{v}=\textcolor{red}{\mathbf{P}}\,\mathbf{q}$,
and the capacitance matrix is the inverse:

```math
\textcolor{red}{\mathbf{C}}=\textcolor{red}{\mathbf{P}}^{-1} .
```

**Thin wire.** Each conductor is taken as a line charge at its center, with
the plane replaced by image charges of opposite sign:

```math
\textcolor{red}{P_{ii}}=\frac{1}{2\pi\varepsilon_0}\ln\frac{2\textcolor{red}{y_i}}{\textcolor{red}{a^{\text{c}}_i}},
\qquad
\textcolor{red}{P_{ij}}=\frac{1}{2\pi\varepsilon_0}\ln\frac{\textcolor{red}{S_{ij}}}{\textcolor{red}{D_{ij}}} .
```

**Charge simulation.** The same electrostatic problem, solved without the
line-charge assumption: the charge on each conductor is free to distribute
itself around the surface so that the whole surface is at one potential. The
capacitance matrix is the one that relates the total charge of each conductor
to the potentials. The method of solution is not prescribed. Its reference is
the exact capacitance of a single cylinder of radius $\textcolor{red}{a}$ at
height $\textcolor{red}{y}$,

```math
C=\frac{2\pi\varepsilon_0}{\operatorname{arcosh}(\textcolor{red}{y}/\textcolor{red}{a})},
```

which diverges as the cylinder approaches the plane. A numerical solution
resolves that limit only so far, and so an implementation states the range of
$\textcolor{red}{y}/\textcolor{red}{a}$ and of
$(\textcolor{red}{a^{\text{c}}_i}+\textcolor{red}{a^{\text{c}}_j})/\textcolor{red}{D_{ij}}$
over which it meets a stated tolerance, and rejects a geometry outside it.

The two models agree when the radii are small against the distances.

### Cables

A cable with a grounded screen has no electric field outside its insulation.
It contributes its own insulation capacitance on the diagonal and nothing
else (zero when its insulation dimensions are not given):

```math
\textcolor{red}{C_{ii}}=\textcolor{red}{C_{w(i)}},\qquad\textcolor{red}{C_{ij}}=0 .
```

### Mixed and buried conductors

The potential coefficients are formed over the bare conductors above the
surface only. A bare conductor at or below the surface contributes no
capacitance, and there is none between a cable and any other conductor.

### Shunt susceptance

The shunt admittance per meter is
$\textcolor{brown}{j}\,\omega\,\textcolor{red}{\mathbf{C}}$. A linecode divides
it equally between the two ends of the line:

```math
\textcolor{red}{\mathbf{B}^{\text{fr}}}=\textcolor{red}{\mathbf{B}^{\text{to}}}=\tfrac12\,\omega\,\textcolor{red}{\mathbf{C}} .
```

No shunt conductance is derived.

## 4. Properties and boundary cases

**Sign pattern.** For bare conductors the diagonal of
$\textcolor{red}{\mathbf{C}}$ is positive and the off-diagonal entries are
negative: raising one conductor's potential draws charge of the opposite sign
onto the others. Each row sum is positive; it is the capacitance of that
conductor to earth.

**The thin-wire model fails for close conductors.** It ignores how the charge
on one conductor shifts toward its neighbors. For two conductors of equal
radius side by side, far above the plane, the error in their mutual
capacitance is about 0.5 % at
$(\textcolor{red}{a^{\text{c}}_i}+\textcolor{red}{a^{\text{c}}_j})/\textcolor{red}{D_{ij}}=0.2$,
about 5 % at 0.5 and about 25 % at 0.8. For four equal conductors on a square,
as the touching insulated cores of a bundled cable, it gives a positive mutual
capacitance between diagonally opposite cores from a ratio of about 0.7 and
loses the sign pattern. Other arrangements have other figures.

**The plane is a neighbor too.** For one conductor, the thin-wire value
$2\pi\varepsilon_0/\ln(2y/a)$ and the exact one differ by 0.4 % at $y/a=5$
and by 2 % at $y/a=3$. Below $y=a/2$ the thin-wire value is negative. A
conductor at $y\le a$ touches or cuts the plane and has no capacitance to it
in either model.

**Capacitance uses the surface radius.** The geometric mean radius describes
magnetic flux inside the conductor and has no electrostatic meaning. Using it
here overstates the potential coefficient.

**Elimination is done on potential coefficients.** Holding a conductor at
earth potential is an electrostatic condition of its own. It is not implied by
the zero voltage drop along a conductor that eliminates it from the
[series impedance](series_impedance.md#5.-Properties-and-boundary-cases), and
a conductor can meet one without the other. Removing a conductor held
at zero potential means removing its row and column from
$\textcolor{red}{\mathbf{C}}$. The equivalent statement on
$\textcolor{red}{\mathbf{P}}$ is the reduction
$\textcolor{red}{\mathbf{P}_{kk}}-\textcolor{red}{\mathbf{P}_{ke}}\textcolor{red}{\mathbf{P}_{ee}}^{-1}\textcolor{red}{\mathbf{P}_{ek}}$
followed by inversion. Applying that reduction to
$\textcolor{red}{\mathbf{C}}$ is a different operation, for a conductor that
floats with zero net charge.

**Frequency.** The capacitance does not depend on frequency; the susceptance
is proportional to it.

**Covered conductors.** A bare-conductor entry has no permittivity. The thin
covering of an aerial conductor or the insulation of an unscreened bundled
cable raises the capacitance, and neither model accounts for it.

**Equal halves.** Dividing the susceptance between the two ends is the nominal
representation of a line that is short against the wavelength. It is not exact
for a long line.

## Implementation in BMOPFTools

`_shunt_c` and `_overhead_shunt_c` in `src/lineconstants/shunt.jl` compute the
matrix; `compile_linecode` writes `B_from_i_j` and `B_to_i_j` when any entry is
nonzero.

- **Charge simulation.** Each conductor carries 48 line charges on a ring at
  0.7 of its radius, matched in the least-squares sense to unit potential at
  96 points on its surface, with images in the plane. The matrix is then
  symmetrized. With this resolution the single-cylinder capacitance is exact
  to $10^{-8}$ at $y/a=1.05$, 0.1 % off at 1.01 and 27 % off at 1.001.
  Conductors closer to the plane than $y/a=1.05$, and pairs with
  $(a_i+a_j)/D_{ij}\ge0.99$, are rejected.
- **Earth clearance.** A bare conductor with $0<y\le a^{\text{c}}$ is rejected
  under either model and reported by validation
  (`E.DOM.GEOM_CONDUCTOR_OVERLAP`, `detail["with"] == "earth"`).
- **Thin-wire guard.** Under `thin_wire`, a pair with
  $(a_i+a_j)/D_{ij}>0.5$ warns when the linecode is compiled and is reported
  by validation (`W.DOM.GEOM_THIN_WIRE`).
- **Bare conductors at or below the surface** contribute zero and warn.
- **OpenDSS.** The thin-wire model and the diagonal cable capacitance are
  those of OpenDSS; the tests compare both with it. For a concentric-neutral
  cable the coaxial formula takes the ring of strands as a closed cylinder. It
  has no term for the gaps between the strands, which Kersting's formula has,
  and so gives a larger capacitance: about 4 % for a 250 kcmil core with 13
  strands of 14 AWG (see Kersting in [References](../references.md)).
- **Permittivity.** A missing `eps_r` on a cable is taken as 2.3 and recorded
  as an applied default; values outside 1.5 to 10 warn
  (`W.DOM.WIRE_EPS_R_RANGE`).
- **Missing insulation dimensions.** A cable without `d_insulation` or
  `t_insulation` contributes zero, warns, and is recorded as an applied
  default (`W.DOM.WIRE_INSULATION_MISSING`). A cable with `eps_r = 0` does too
  (`W.DOM.WIRE_EPS_R_RANGE`).
- **Zero matrices.** The linecode has no `B_from_*` and `B_to_*` entries when
  the whole matrix is zero, which the line model reads as zero.
