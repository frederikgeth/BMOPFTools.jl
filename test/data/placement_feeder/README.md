# DER-placement teaching feeder

Original synthetic four-wire LV example, authored for the placement-strategy
figure in `docs/src/augmentation.md`. It is not derived from a utility feeder
and is not statistically calibrated. Impedances, ratings and loads are
illustrative.

A 250 kVA, 10 kV / 400 V Dyn substation feeds a trunk of five sections
(`t1` to `t5`). Laterals hang off `t1` (`a1`-`a2`), `t2` (`b1`, and
`c1`-`c2`) and `t3` (`d1`). The trunk is the one longest source-to-leaf path,
so `:near_source` placement does not depend on a tie-break. Nine buses carry a
load; `t4` and `c1` carry none, so no strategy places there. With these
choices `:load_following`, `:topology_targeted` with `:leaves`, and
`:topology_targeted` with `:near_source` place at three different bus sets.

`generate.py` writes `feeder.json`; edit it and rerun rather than editing the
JSON by hand:

    python3 test/data/placement_feeder/generate.py

Licensed with the other bundled synthetic fixtures under CC BY 4.0;
see [the fixture license](../license.md). Code remains BSD-3-Clause.
