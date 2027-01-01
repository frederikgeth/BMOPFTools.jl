# Line conductor with mutual but no self-impedance

`line-zero-self-impedance.json` is the minimized witness of
`E.INT.ZERO_SELF_IMPEDANCE`. It was written by hand for this package, with
round illustrative impedances, and derives from no published or utility case.

One phase and a neutral join two buses whose neutrals are both perfectly
earthed. With `Zₐₐ = 0.2 + 0.4j Ω`, `Zₐₙ = 0.1j Ω` and `Zₙₙ = 0`, the voltage
drop of the neutral reads `0 = Zₐₙ Iₐ`, so the phase current must be zero:

- **With the 2 kW load** the case is inconsistent. `Iₐ = 0` makes the load
  current zero, and a constant-power load with nonzero power cannot have that.
- **Without the load** the current balance at the open end already gives
  `Iₐ = 0`, and the neutral's equation repeats it. The open-end voltage and the
  neutral current are then two complex unknowns in one remaining equation, a
  rank deficiency of two in real terms.

Remove the smallest part of it and the defect is gone: with `Zₐₙ = 0` the
neutral is an ideal conductor (`E.INT.IDEAL_LOOP` between two earths), and with
any nonzero `Zₙₙ` the neutral current is determined.

The file is not in a folder with `metadata.toml` because those describe
executable contracts with a `PSK-*` identity, and this data check has none.
`test/zero_self_impedance_tests.jl` uses it.
