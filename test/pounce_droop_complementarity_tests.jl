# droop_encoding = :complementarity on POUNCE: the exact Volt-var / Volt-watt
# law, solved through POUNCE's native MOI.Complements support.
#
# Included from pounce_engine_tests.jl. Expected values are the AS/NZS 4777.2
# curves evaluated here with exact kinks: a single inverter at a stiff source
# sees exactly the source voltage, so its Q (or its Volt-watt cap) is the
# kinked curve at that voltage. The smooth encodings differ from it near each
# knot by more than the tolerance below, so these checks tell them apart.

# A stiff single-bus case: source at `voltage`, one 6 kVA PV unit behind it.
function _pounce_droop_net(; voltage, topology="SINGLE_PHASE", vv=true, vw=true)
    net = parse_bmopf(joinpath(@__DIR__, "data", "pf_ibr_droop", "rating_base.json"))
    phases = topology == "SINGLE_PHASE" ? ["a"] : ["a", "b", "c"]
    net["bus"]["b"]["terminal_names"] = vcat(phases, ["n"])
    source = net["voltage_source"]["source"]
    source["terminal_map"] = phases
    source["v_magnitude"] = fill(voltage, length(phases))
    source["v_angle"] = length(phases) == 1 ? [0.0] : [0.0, -2pi/3, 2pi/3]
    inv = net["ibr"]["pv"]
    inv["topology"] = topology
    inv["terminal_map"] = vcat(phases, ["n"])
    for (field, value) in (("p_min", 0.0), ("p_max", 0.0), ("s_max", 6000.0))
        inv[field] = fill(value, length(phases))
    end
    delete!(inv, "i_max")
    vv || delete!(net["control_profile"]["aus_a"], "volt_var")
    vw || delete!(net["control_profile"]["aus_a"], "volt_watt")
    return net
end

_pounce_relu(z) = max(z, 0.0)
# Volt-var 207/220/240/258 V: +44 % to 0, deadband, 0 to −60 % of 6 kVA.
_pounce_vv(U) = 6000 * (0.44 - 0.44/13 * (_pounce_relu(U - 207) - _pounce_relu(U - 220)) -
                                0.6/18 * (_pounce_relu(U - 240) - _pounce_relu(U - 258)))
# Volt-watt 253/260 V: 100 % falling to 20 % of 6 kVA.
_pounce_vw(U) = 6000 * (1 - 0.8/7 * (_pounce_relu(U - 253) - _pounce_relu(U - 260)))

# POUNCE re-solves a pair whose smaller side exceeds 10·tol, so every hinge
# ends complementary to about 1e-9 in the dimensionless knot scale: 2.4e-7 V
# at a 240 V knot, 5e-5 var on the steepest 203 var/V slope at tol = 1e-10.
# 1e-3 var keeps a margin of 20.
const POUNCE_DROOP_ATOL_VA = 1e-3
const POUNCE_DROOP_OPTIONS = ("tol" => 1e-10,)

@testset "POUNCE: exact droop via complementarity (PSK-000013)" begin
    @testset "Volt-var in the power flow lands on the kinked curve" begin
        # Deadband, exactly at a knot (a biactive pair), just past a knot
        # (where the smooth encodings are off by ~1e2 var), on the slope, and
        # beyond the last knot.
        for voltage in (230.0, 240.0, 240.5, 250.0, 262.0),
            topology in ("SINGLE_PHASE", "FOUR_LEG"), per_unit in (false, true)
            net = _pounce_droop_net(; voltage, topology, vw=false)
            result = solve_pf(net; per_unit, droop_encoding=:complementarity,
                              optimizer=Pounce.Optimizer, verbose=false,
                              solver_options=POUNCE_DROOP_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            for phase in net["voltage_source"]["source"]["terminal_map"]
                @test result["ibr"]["pv"][phase]["qg"] ≈ _pounce_vv(voltage) atol=POUNCE_DROOP_ATOL_VA
            end
            for row in values(result["droop_law_residual"]["pv"])
                @test abs(row["volt_var"]["deviation_var"]) <= POUNCE_DROOP_ATOL_VA
                @test row["volt_var"]["monitored_voltage_V"] ≈ voltage rtol=RTOL_IDENTITY
            end
        end
        # The closed form at 240.5 V differs from the softplus surrogate by far
        # more than the tolerance, so the check above is about exactness.
        ε = 2e-3 * (207 + 220 + 240 + 258) / 4
        soft(z) = max(z, 0.0) + ε * log1p(exp(-abs(z) / ε))
        softplus_vv = 6000 * (0.44 - 0.44/13 * (soft(240.5 - 207) - soft(240.5 - 220)) -
                                     0.6/18 * (soft(240.5 - 240) - soft(240.5 - 258)))
        @test abs(softplus_vv - _pounce_vv(240.5)) > 1000 * POUNCE_DROOP_ATOL_VA
    end

    @testset "Volt-watt cap in the OPF is the kinked curve" begin
        # Export is priced, so P rises to the cap: below the first knot the cap
        # is the full 6 kW, on the slope it is the kinked line, past the last
        # knot it is 20 %.
        for voltage in (250.0, 253.0, 255.0, 256.5, 262.0), per_unit in (false, true)
            net = _pounce_droop_net(; voltage, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]
            result = solve_opf(net; per_unit, droop_encoding=:complementarity,
                               optimizer=Pounce.Optimizer, verbose=false,
                               solver_options=POUNCE_DROOP_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            @test result["ibr"]["pv"]["a"]["pg"] ≈ _pounce_vw(voltage) atol=POUNCE_DROOP_ATOL_VA
            row = result["droop_law_residual"]["pv"]["1"]["volt_watt"]
            @test row["excess_W"] <= POUNCE_DROOP_ATOL_VA
            @test row["cap_W"] ≈ _pounce_vw(voltage) rtol=RTOL_IDENTITY
            modeled = result["modeled_volt_watt"]["pv"]["1"]
            @test modeled["mode"] == "complementarity"
            @test BMOPFTools._modeled_volt_watt_cap(modeled, voltage) ≈ _pounce_vw(voltage) rtol=RTOL_IDENTITY
        end
    end
end
