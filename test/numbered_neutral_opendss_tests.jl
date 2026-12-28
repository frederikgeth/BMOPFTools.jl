# Two `numbered_neutral` fixtures against OpenDSS: the wye-wye bank with an earthed neutral
# `4`, and the open delta whose earthed corner is called `4`. Included from runtests.jl when
# JuMP, Ipopt and OpenDSSDirect load.
#
# The decks state the same circuits in OpenDSS terms. Each unit of the fixtures has 10 + j40 Ω
# on its high side and nothing on its low side. On 25 kVA that is, in percent of V²/S, 0.482253
# and 1.929012 at 7200 V, and 0.160771 and 0.643083 at 12470 V.
# The voltages that OpenDSS solves must also lie within the bounds of `augment_case`, near
# the 240 V nameplates, and have the sequence that it writes `vuf_max` for (issue #960).

using Test
using OpenDSSDirect
using BMOPFTools

# The drop across the units is below 0.6 % at these loads.
const _NN_NOMINAL_RTOL = 0.01

function _nn_unit(name, primary, secondary, kv, r, x)
    """
    New Transformer.$name phases=1 windings=2 ppm_antifloat=0 %noloadloss=0 %imag=0
    ~ wdg=1 bus=s.$primary kv=$kv kva=25 %r=$r
    ~ wdg=2 bus=l.$secondary kv=0.24 kva=25 %r=0
    ~ XHL=$x
    """
end
_nn_load(name, nodes, kv) =
    "New Load.$name phases=1 bus1=l.$nodes kv=$kv kw=3 kvar=0.5 model=1 vminpu=0.5 vmaxpu=1.5\n"
const _NN_SOURCE = "New Circuit.nn basekv=$(7.2 * sqrt(3)) phases=3 bus1=s.1.2.3 pu=1.0 angle=0 MVAsc3=1e10 MVAsc1=1e10\n"
const _NN_BANK = _NN_SOURCE * join(_nn_unit("t$k", "$k.0", "$k.0", 7.2, 0.482253, 1.929012) for k in 1:3) *
    join(_nn_load("d$k", "$k.0", 0.24) for k in 1:3)
const _NN_OPEN_DELTA = _NN_SOURCE * _nn_unit("t1", "1.2", "1.0", 12.47, 0.160771, 0.643083) *
    _nn_unit("t2", "2.3", "0.2", 12.47, 0.160771, 0.643083) * _nn_load("d1", "1.2", 0.24)

function _nn_ods(deck, nodes)
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss(deck * "Set tolerance=1e-10\nSet maxiterations=100\nSolve\n")
    OpenDSSDirect.Solution.Converged() || error("OpenDSS did not converge; not a valid oracle")
    node = Dict(lowercase.(OpenDSSDirect.Circuit.AllNodeNames()) .=> OpenDSSDirect.Circuit.AllBusVolts())
    Dict("4" => 0.0im, (t => node["l.$t"] for t in nodes)...)
end

@testset "numbered neutral and delta corner match OpenDSS" begin
    recipe = AugmentationRecipe()
    for (file, deck, nodes) in (("three_units", _NN_BANK, ("1", "2", "3")), ("open_delta_corner", _NN_OPEN_DELTA, ("1", "2")))
        @testset "$file" begin
            net = parse_bmopf(joinpath(@__DIR__, "data", "numbered_neutral", "$file.json"))
            ref = _nn_ods(deck, nodes)
            res = redirect_stdout(() -> solve_pf(net; optimizer=Main.Ipopt.Optimizer), devnull)
            @test string(res["termination_status"]) in SOLVED_STATUSES
            for t in nodes
                v = res["bus"]["l"][t]
                @test isapprox(complex(v["vr"], v["vi"]), ref[t]; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
            end
            bus = first(augment_case(net; recipe))["bus"]["l"]
            names = bus["terminal_names"]
            if file == "three_units"
                volts = [abs(ref[t]) for t in nodes]
                @test all(bus["v_min"][1:3] .< volts .< bus["v_max"][1:3])
                @test all(isapprox.(volts, bus["v_max"][1:3] ./ recipe.v_max_pu; rtol=_NN_NOMINAL_RTOL))
            else
                pairs = [abs(ref[names[i]] - ref[names[j]]) for i in 1:3 for j in i+1:3]
                @test all(bus["vpp_min"] .< pairs .< bus["vpp_max"])
                @test all(isapprox.(pairs, bus["vpp_max"] ./ last(recipe.vpp_lv_pu); rtol=_NN_NOMINAL_RTOL))
                # Clockwise in the listed order: positive sequence.
                a, b, c = (ref[t] for t in names)
                @test imag(conj(b - a) * (c - a)) < 0 && haskey(bus, "vuf_max")
            end
        end
    end
end
