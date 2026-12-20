# The earth-return share of `provenance["earth_points"]` against the earth
# current of a power-flow solve. The share is computed on conductor
# self-impedances, so it must reproduce the solve on an uncoupled line, and it
# must exceed the solve on a coupled one by the closed-form factor below.
using Test, BMOPFTools, JuMP, Ipopt

# The measure weights each load by its rating; the solve draws each load's
# current at its own voltage, a few percent below nominal along the feeder.
# With four loads the two differ by 0.1 %; the bound leaves a margin of two.
const EARTH_SHARE_PF_RTOL = 2e-3

# A four-wire feeder: the source neutral is solidly earthed, `nload` equal
# single-phase loads sit along `len` metres, each with a rod of `r` Ω.
function _ers_feeder(r; mutual, nload, len=500.0, lc=nothing)
    if lc === nothing
        z_self = 0.5 + 0.2im; z_mut = mutual ? 0.02 + 0.05im : 0.0im     # mΩ/m
        lc = Dict{String,Any}()
        for i in 1:4, j in 1:4
            z = (i == j ? z_self : z_mut) / 1000
            lc["R_series_$(i)_$(j)"] = real(z); lc["X_series_$(i)_$(j)"] = imag(z)
        end
    end
    four = ["a", "b", "c", "n"]
    net = Dict{String,Any}(
        "terminal_conventions" => Dict{String,Any}("phase" => ["a", "b", "c"],
            "neutral" => ["n"], "earth" => String[]),
        "bus" => Dict{String,Any}("src" => Dict{String,Any}("terminal_names" => four,
            "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "src",
            "terminal_map" => four, "v_magnitude" => [230.0, 230.0, 230.0, 0.0],
            "v_angle" => [0.0, -2pi/3, 2pi/3, 0.0])),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}(), "load" => Dict{String,Any}(), "shunt" => Dict{String,Any}())
    for k in 1:nload
        net["bus"]["b$k"] = Dict{String,Any}("terminal_names" => four)
        net["line"]["l$k"] = Dict{String,Any}("bus_from" => k == 1 ? "src" : "b$(k-1)",
            "bus_to" => "b$k", "linecode" => "lc", "length" => len / nload,
            "terminal_map_from" => four, "terminal_map_to" => four)
        net["load"]["ld$k"] = Dict{String,Any}("bus" => "b$k", "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [3000.0 / nload], "q_nom" => [1000.0 / nload])
        net["shunt"]["rod$k"] = Dict{String,Any}("bus" => "b$k", "terminal_map" => ["n"],
            "G_1_1" => 1 / r, "B_1_1" => 0.0)
    end
    net
end

# An overhead four-wire line compiled from geometry with modified Carson: the
# synthetic layout of the line-geometry tutorial (not a utility conductor).
# Its neutral-to-phase mutual impedance is a large part of the neutral's self
# impedance, as on real overhead lines, unlike the cable-like line above.
function _ers_overhead_linecode()
    net = Dict{String,Any}(
        "wire_data" => Dict{String,Any}(
            "phase" => Dict{String,Any}("kind" => "overhead", "r_ac" => 0.00021,
                "gmr" => 0.006, "radius" => 0.008, "i_max" => 450.0),
            "neutral" => Dict{String,Any}("kind" => "overhead", "r_ac" => 0.00065,
                "gmr" => 0.003, "radius" => 0.004, "i_max" => 180.0)),
        "line_geometry" => Dict{String,Any}("oh" => Dict{String,Any}(
            "frequency" => 60.0, "earth_resistivity" => 100.0, "earth_model" => "modified_carson",
            "conductors" => Any[Dict{String,Any}("wire_data" => w, "x" => x, "y" => y, "terminal" => t)
                for (w, x, y, t) in (("phase", -0.9, 10.5, "a"), ("phase", 0.2, 11.1, "b"),
                                     ("phase", 1.1, 10.0, "c"), ("neutral", 0.45, 8.8, "n"))])))
    compile_linecode(net, "oh")
    lc = net["linecode"]["oh"]
    Dict{String,Any}(k => v for (k, v) in lc if startswith(k, "R_series_") || startswith(k, "X_series_"))
end

_ers_measure(net) = only(s for s in provenance_analysis(net, Finding[])["earth_points"]["sections"]
                         if s["n_earth_points"] > 1)["earth_return_share"]

# Rod currents (terminal voltage over rod resistance) over the return current,
# which is the phase current that leaves the source.
function _ers_solved(net, r, nload, opt)
    res = solve_pf(net; optimizer=opt)
    @test string(res["termination_status"]) in SOLVED_STATUSES
    rods = sum(abs(complex(res["bus"]["b$k"]["n"]["vr"], res["bus"]["b$k"]["n"]["vi"])) / r
               for k in 1:nload)
    rods / res["line"]["l1"]["a"]["cm_fr"]
end

@testset "Earth-return share against a power-flow solve" begin
    opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)

    @testset "uncoupled line: the measure is the solved share" begin
        for nload in (1, 4), r in (10.0, 1.0, 0.1, 0.01)
            net = _ers_feeder(r; mutual=false, nload=nload)
            @test _ers_measure(net) ≈ _ers_solved(net, r, nload, opt) rtol=EARTH_SHARE_PF_RTOL
        end
    end

    @testset "coupled line: the measure overstates by |z_nn| / |z_nn − z_pn|" begin
        # The phase current induces a voltage in the neutral that drives return
        # current along it, so less leaves through earth than the neutral's
        # self-impedance alone suggests. For one load at the end the factor is
        # the self-impedance over the self-impedance less the mutual one.
        factor = abs(0.5 + 0.2im) / abs((0.5 + 0.2im) - (0.02 + 0.05im))
        @test 1.06 < factor < 1.08
        for r in (10.0, 1.0, 0.1, 0.01)
            net = _ers_feeder(r; mutual=true, nload=1)
            @test _ers_measure(net) / _ers_solved(net, r, 1, opt) ≈ factor rtol=EARTH_SHARE_PF_RTOL
        end
    end

    @testset "overhead line: the same factor, and a large one" begin
        lc = _ers_overhead_linecode()
        z(i, j) = complex(lc["R_series_$(i)_$(j)"], lc["X_series_$(i)_$(j)"])
        factor = abs(z(4, 4)) / abs(z(4, 4) - z(1, 4))
        # The documentation quotes 1.45 for this line: the measure overstates
        # the earth current by nearly half. The bracket fails if the layout or
        # the line-constants code moves the factor away from the quoted value.
        @test 1.4 < factor < 1.5
        for r in (10.0, 0.1)
            net = _ers_feeder(r; mutual=true, nload=1, lc=deepcopy(lc))
            @test _ers_measure(net) / _ers_solved(net, r, 1, opt) ≈ factor rtol=EARTH_SHARE_PF_RTOL
        end
    end
end
