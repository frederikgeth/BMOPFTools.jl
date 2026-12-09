"""
    BMOPFMathOptComplementsExt

Loaded with JuMP and MathOptComplements. Lets `droop_encoding =
:complementarity` run on solvers that accept a complementarity pair only in
MathOptComplements' standard form, two variables in
`ComplementsWithSetType{Nonnegatives}` (CCOpt). The OPF extension writes each
hinge as `[t - z, t] ∈ MOI.Complements(2)`; this extension adds the bridges that
rewrite that pair into the standard form.

Only the exact bridges are added. They introduce a slack for the function side,
fix the set type from the variable's bounds, split or flip a bounded side, and
reduce a pair whose variable is free or fixed to an equality; none changes the
law. The bridges that would let any solver accept a pair (`NonlinearBridge`, a
smoothed relaxation, and `ToSOS1Bridge`) are not added, so a solver without
native pairs is still refused.
"""
module BMOPFMathOptComplementsExt

using BMOPFTools: BMOPFTools
using JuMP: JuMP
using MathOptComplements: MathOptComplements

const MOI = JuMP.MOI

const _NATIVE_PAIR_SET = MathOptComplements.ComplementsWithSetType{MOI.Nonnegatives}

const _STRUCTURAL_BRIDGES = (
    MathOptComplements.Bridges.SpecifySetTypeBridge,
    MathOptComplements.Bridges.ComplementsVectorizeBridge,
    MathOptComplements.Bridges.SplitIntervalBridge,
    MathOptComplements.Bridges.FlipSignBridge,
    MathOptComplements.Bridges.VerticalBridge,
    MathOptComplements.Bridges.ToZerosBridge,
)

# The solver under JuMP's cache and bridge layers, or `nothing` before one is
# attached.
function _inner_optimizer(model::JuMP.Model)
    optimizer = JuMP.backend(model)
    while true
        if optimizer isa MOI.Utilities.CachingOptimizer
            optimizer.optimizer === nothing && return nothing
            optimizer = optimizer.optimizer
        elseif optimizer isa MOI.Bridges.LazyBridgeOptimizer
            optimizer = optimizer.model
        else
            return optimizer
        end
    end
end

function _add_structural_complementarity_bridges!(model)
    model isa JuMP.Model || return false
    inner = _inner_optimizer(model)
    inner === nothing && return false
    MOI.supports_constraint(inner, MOI.VectorOfVariables, _NATIVE_PAIR_SET) || return false
    for bridge in _STRUCTURAL_BRIDGES
        JuMP.add_bridge(model, bridge)
    end
    return true
end

function __init__()
    push!(BMOPFTools._COMPLEMENTARITY_BRIDGE_PROVIDERS,
          _add_structural_complementarity_bridges!)
    return
end

end
