# OpenDSS line ratings

`line_ratings.dss` is a synthetic feeder written for BMOPFTools. It contains no
external case data. Its lines state `normamps` and `emergamps` on the line, on
the linecode, on the conductor, on several of these, or nowhere.

`test/dss_line_ratings_tests.jl` checks the import and the round trip against the
values written in the deck. `test/dss_line_ratings_opendss_tests.jl` compares them
with the ratings OpenDSS reports for the same deck.
