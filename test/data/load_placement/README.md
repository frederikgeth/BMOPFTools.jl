# Minimized witness of loads on too few buses

`piled_100_load_buses.json` is an original synthetic network for
`W.PROV.LOAD_PLACEMENT`, used by `test/load_placement_tests.jl`. It has 113
single-phase customers in six low-voltage areas. Junctions are 100 m apart and
carry four services of 12 m each; the last one carries five. At the first 13
junctions the customer of the second service (`.s2`) was moved to the first
(`.s1`), so 13 of the 100 load buses hold two customers and have an empty end
24 m away.

It is minimal in two ways. The check needs 100 load buses, and 13 is the
smallest count out of 100 whose binomial tail at 6 % is at most 1 %; the test
computes that tail from rational numbers. Moving one customer back gives 12 of
101 and no warning.

The fixture is here and not in `test/fixtures/negative/`, because every fixture
there belongs to a scientific contract with a `PSK-*` identity, and this check
has none.
