- `collapse_closed_switches` and `simplify_network` no longer turn a branch in
  parallel with a closed switch into a self-loop (`E.CONN.SELF_LOOP`) without
  saying so. A line or second switch that the collapsed switch shorts conductor
  by conductor is removed with a `PARALLEL_BRANCH_REMOVED` log entry; a line's
  π-shunts are kept as a bus shunt, and the entry lists the limits that went
  with the branch. A transformer of any subtype across the switch (a regulator
  with its bypass closed, for example), or a cross-phase tie, blocks the collapse
  with `MERGE_CONFLICT_PARALLEL`, and the switch stays in the case. Checked by
  comparing `ybus_passive` of the original and simplified cases on the surviving
  nodes.
