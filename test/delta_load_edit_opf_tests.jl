# Solved witness for DeltaLoadEdit (#415). An unbalanced wye load on the source
# bus is reconnected in delta. The source holds the balanced nominal phasors,
# so the reference of the allocation is the operating point, and the source's
# phase currents must change by exactly their zero-sequence component (computed
# here by Fortescue), with the total complex power unchanged.
using Test, BMOPFTools, JuMP, Ipopt

# Source currents follow from load currents pinned by equality rows that
# SOLVER_TIGHT satisfies to 1e-11 (scaled); 1e-8 relative at the ampere scale
# of these loads leaves margin and still detects a wrong allocation (≥ 1e-3).
const RTOL_DELTA_SOLVED = 1e-8
# A relative difference this large is a different allocation, not rounding.
const RTOL_DELTA_DISTINCT = 1e-3

function _dl_bus_case()
    Dict{String,Any}("name" => "delta_witness",
        "bus" => Dict{String,Any}("s" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
            "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => [230.0, 230.0, 230.0],
            "v_angle" => [0.0, -2pi/3, 2pi/3])),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["1", "2", "3", "n"], "configuration" => "WYE",
            "model" => "constant_power", "p_nom" => [3000.0, 1000.0, 2000.0],
            "q_nom" => [600.0, -200.0, 900.0])))
end

_dl_src_currents(res) = [complex(res["voltage_source"]["grid"][t]["cr"],
                                 res["voltage_source"]["grid"][t]["ci"]) for t in ("1", "2", "3")]
_dl_src_power(res) = sum(complex(res["voltage_source"]["grid"][t]["ps"],
                                 res["voltage_source"]["grid"][t]["qs"]) for t in ("1", "2", "3"))

@testset "DeltaLoadEdit solved line currents" begin
    opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
    wye = _dl_bus_case()
    rw = solve_pf(wye; optimizer=opt)
    @test rw["termination_status"] in SOLVED_STATUSES
    for (label, edit) in (("sequence_match", DeltaLoadEdit(load_ids=:all)),
                          ("equal", DeltaLoadEdit(load_ids=:all, allocation=:equal)))
        @testset "$label" begin
            delta, _ = apply_scenario(wye, [edit])
            rd = solve_pf(delta; optimizer=opt)
            @test rd["termination_status"] in SOLVED_STATUSES
            Iw = _dl_src_currents(rw); Id = _dl_src_currents(rd)
            scale = maximum(abs, Iw)
            @test isapprox(sum(Id), 0; atol=RTOL_DELTA_SOLVED * scale)        # no neutral return
            @test _dl_src_power(rd) ≈ _dl_src_power(rw) rtol=RTOL_DELTA_SOLVED
            if label == "sequence_match"
                @test Id ≈ Iw .- sum(Iw) / 3 rtol=RTOL_DELTA_SOLVED
            else
                # Equal thirds also drop the zero sequence but change the
                # negative sequence of this unbalanced load.
                @test !isapprox(Id, Iw .- sum(Iw) / 3; rtol=RTOL_DELTA_DISTINCT)
            end
        end
    end
end
