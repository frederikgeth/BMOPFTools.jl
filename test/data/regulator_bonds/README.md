# Regulators whose neutral bond is redundant

Three synthetic decks written for BMOPFTools. They contain no external case data.

- `lone_regulator.dss`: one line-to-neutral regulator earthed on both sides, as
  in a deck that writes `bus=src.1.0`, with a cable and a load behind it. The
  regulator's neutral bond joins two earthed terminals.
- `regulator_bank.dss`: two regulators on a feeder with a neutral conductor that
  is earthed at the source only. The two units share one neutral bushing, so
  their bonds are in parallel.
- `regulator_switch.dss`: one regulator earthed on its supply side only. A closed
  switch joins its load side to a bus whose neutral is earthed, so the bond, the
  switch and the earth form a loop (issue #982).

`test/regulator_bond_tests.jl` compares them with OpenDSS (issues #979 and #982).
They are kept out of `test/data/pf_comparison/`, whose decks a round-trip test reads.
