# Transformer equations in the OPF

This page is an index. The constraint rows the [optimal power flow](opf.md)
builds for each transformer and regulator subtype are stated on that
subtype's specification page: the equations in its §4 and §5, and what the
OPF builder stamps in its final section, *Implementation in BMOPFTools*. Read
those pages when you need the exact rows: to interpret a dual, to audit a
result against another solver, or to extend the formulation. Read
[Transformer models](transformer_models.md) first for which subtype to use and
what each field means.

| Subtype | Equations | OPF builder |
|---|---|---|
| all | [Foundations](spec/transformers/index.md): coils, ideal core, loss elements, tap, ratings | [Transformers: realization](spec/transformer.md#Realisation) |
| `single_phase` | [Single-phase](spec/transformers/single_phase.md) | [Implementation](spec/transformers/single_phase.md#Implementation-in-BMOPFTools) |
| `center_tap` | [Center-tap](spec/transformers/center_tap.md) | [Implementation](spec/transformers/center_tap.md#Implementation-in-BMOPFTools) |
| `wye_delta` | [Wye–delta](spec/transformers/wye_delta.md) | [Implementation](spec/transformers/wye_delta.md#Implementation-in-BMOPFTools) |
| `delta_wye` | [Delta–wye](spec/transformers/delta_wye.md) | [Implementation](spec/transformers/delta_wye.md#Implementation-in-BMOPFTools) |
| `n_winding` | [n-winding](spec/transformers/n_winding.md) | [Implementation](spec/transformers/n_winding.md#Implementation-in-BMOPFTools) |
| `single_phase_autotransformer` | [Step-voltage regulator](spec/transformers/single_phase_autotransformer.md) | [Implementation](spec/transformers/single_phase_autotransformer.md#Implementation-in-BMOPFTools) |
| `open_delta_regulator` | [Open-delta regulator](spec/transformers/open_delta_regulator.md) | [Implementation](spec/transformers/open_delta_regulator.md#Implementation-in-BMOPFTools) |

The variables, sign conventions, earth reference and per-unit bases are
defined on [the OPF page](opf.md), and the map from symbols to the model's
variables is in [Notation](@ref notation-code-map). The nodal admittance view
of the same devices is [Transformer primitive admittance](spec/transformer-admittance.md).

## [Current ratings per subtype](@id opf-transformer-current-ratings)

What each `i_max` entry caps, and when a Cartesian box is added, is on
[Transformers: current ratings per subtype](@ref transformer-current-ratings).

## [Continuous tap optimization](@id Continuous-tap-optimisation)

Which taps can be decision variables, the bound rule and the variables a free
tap adds are on
[Transformers: continuous tap optimization](@ref transformer-tap-optimization).

## Zero-impedance (ideal) transformers

Zero leakage is admissible for every subtype; see
[Transformers: zero-impedance transformers](spec/transformer.md#Zero-impedance-(ideal)-transformers)
and [Lossless and degenerate cases](spec/transformers/edge_cases.md).
