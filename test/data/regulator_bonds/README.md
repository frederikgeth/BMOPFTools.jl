# Regulators whose neutral bond is redundant

Two synthetic decks written for BMOPFTools. They contain no external case data.

- `lone_regulator.dss`: one line-to-neutral regulator earthed on both sides, as
  in a deck that writes `bus=src.1.0`, with a cable and a load behind it. The
  regulator's neutral bond joins two earthed terminals.
- `regulator_bank.dss`: two regulators on a feeder with a neutral conductor that
  is earthed at the source only. The two units share one neutral bushing, so
  their bonds are in parallel.

`test/regulator_bond_tests.jl` compares both with OpenDSS (issue #979). They are
kept out of `test/data/pf_comparison/`, whose decks a round-trip test reads.
