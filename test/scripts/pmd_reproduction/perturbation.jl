# The cost-ratio check of the PMD reproduction scripts. It needs neither PMD
# nor a solver, so `test/pmd_perturbation_check_tests.jl` runs it in CI on
# stub solves; the scripts themselves are run by hand (see README.md).

"""
Smallest change of a dispatch, in kW, that counts as a response to a cost
perturbation. Five times the 0.01 kW tolerance at which the two-generator
targets are locked, so a difference inside the locking tolerance is not read
as movement.
"""
const PERTURBATION_MIN_MOVE_KW = 0.05

"""
    perturbation_check(solve_fn, costs::Dict, der_ids; ratio=1.5,
                       must_move=nothing, min_move_kw=PERTURBATION_MIN_MOVE_KW)

Re-solve a two-generator case with each unit's cost scaled by `ratio`, one at
a time, print the splits, and stop with an error unless the dispatch responds.
`solve_fn(costs) -> Dict(name => (pg, qg))`, with `pg` in kW.

Scaling the cost of unit `id` by `ratio > 1` makes it dearer when the cost is
positive and more rewarding when it is negative, so its own active power may
only move against the sign of its cost. The check requires that:

- no perturbed unit moves the wrong way by more than `min_move_kw`;
- every unit named in `must_move` moves the right way by at least
  `min_move_kw` when its own cost is scaled;
- with `must_move = nothing`, at least one perturbation does so.

A dispatch that stays put under one perturbation can be legitimate: a unit at
a box bound, or an active set that stays optimal. Name in `must_move` only the
units the case was designed to move.

Passing shows that the dispatch responds to this perturbation. It does not
show that the unperturbed optimum is unique or non-degenerate.

Returns the base dispatch and the perturbed ones, keyed by the perturbed unit.
"""
function perturbation_check(solve_fn::Function, costs::Dict, der_ids; ratio=1.5,
                            must_move=nothing, min_move_kw=PERTURBATION_MIN_MOVE_KW)
    ratio > 1 || throw(ArgumentError("ratio must exceed 1, got $ratio"))
    base = solve_fn(costs)
    println("  base split: ", [(id, round(base[id].pg; digits=4)) for id in der_ids])
    perturbed = Dict{String,Any}()
    moved = Dict{String,Float64}()   # unit => movement in the expected direction, kW
    for id in der_ids
        iszero(costs[id]) &&
            throw(ArgumentError("unit $id has zero cost; scaling it perturbs nothing"))
        c = copy(costs); c[id] *= ratio
        alt = solve_fn(c)
        println("  ", id, " cost ×", ratio, ": ",
                [(i, round(alt[i].pg; digits=4)) for i in der_ids])
        perturbed[id] = alt
        moved[id] = -sign(costs[id]) * (alt[id].pg - base[id].pg)
        isfinite(moved[id]) || error("the dispatch of $id is not finite")
        moved[id] >= -min_move_kw || error(
            "scaling the cost of $id by $ratio moved its dispatch the wrong way " *
            "by $(round(-moved[id]; digits=4)) kW")
    end
    required = must_move === nothing ? String[] : collect(String, must_move)
    for id in required
        haskey(moved, id) || throw(ArgumentError("must_move names $id, which is not perturbed"))
        moved[id] >= min_move_kw || error(
            "scaling the cost of $id by $ratio moved its dispatch by " *
            "$(round(moved[id]; digits=4)) kW; at least $min_move_kw kW is required")
    end
    must_move === nothing && !any(>=(min_move_kw), values(moved)) && error(
        "no cost perturbation moved the dispatch by $min_move_kw kW; " *
        "the split does not respond to the cost ratio")
    return (base=base, perturbed=perturbed, moved=moved)
end
