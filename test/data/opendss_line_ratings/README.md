# OpenDSS line ratings

`line_ratings.dss` is a synthetic feeder written for BMOPFTools. It contains no
external case data. Its lines state `normamps` and `emergamps` on the line, on
the linecode, on the conductor, on several of these, or nowhere.

`test/dss_line_ratings_tests.jl` checks the import and the round trip against the
values written in the deck. `test/dss_line_ratings_opendss_tests.jl` compares them
with the ratings OpenDSS reports for the same deck.

`wire_ratings.dss` is a synthetic feeder of the same kind whose lines are built
from rated `WireData` and `CNData`, with a neutral smaller than the phases. It has
the neutral last and first, reduced lines, ratings stated on the line or the
geometry, and wires without a rating. The same two test files read it.
