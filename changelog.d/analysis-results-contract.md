- New page "Read, copy and edit analysis results". It explains that some lists of a
  report build their records on each read, so that an edit to a record in place is lost
  without an error, and that `copy` gives a list to edit. The result-key reference marks these lists
  and now covers `conductor_reference`, `zone_current_bases`, `zero_capacitors` and the
  configuration record. A test fails when `analyze` returns a top-level key that
  the reference does not list, or the reference lists one that no test case produces.
