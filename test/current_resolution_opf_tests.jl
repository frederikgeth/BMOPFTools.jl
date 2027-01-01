using Test, BMOPFTools, JuMP, Ipopt

# A wrong current must not pass on an imported deck. `from_dss` puts a source
# impedance of about 1 µΩ in series with each source, where the numerical scale of
# the current balance reaches 1e9 A. Each deck is solved with the default solver
# options; then the current of one element at a time is scaled by 3 %.

@isdefined(ns_test_agreement) || include("network_solution_tests.jl")

const CRO_FACTOR = 1.03
# Currents below this carry no information at 3 %: the smallest current that the
# check resolves is 1 mA, which is 3 % of 33 mA.
const CRO_MIN_CURRENT_A = 0.1

cro_currents(f, rec) = for (k, v) in rec
    v isa AbstractDict ? cro_currents(f, v) :
        v isa Real && occursin(r"^c(m|g|[ri])", k) && f(rec, k, v)
end

@testset "a 3 % current error on imported decks" begin
    decks = ("pf_1ph_line", "pf_3ph_line", "pf_dy_xfmr", "pf_yd_xfmr", "pf_center_tap_loaded",
             "pf_3wdg_nwinding", "pf_autotransformer", "pf_open_delta_reg", "pf_cap_wye", "pf_delta_load",
             "pf_zip_3ph", "pf_pv_4leg")
    @testset "$deck" for deck in decks
        net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", deck * ".dss"))
        t = NSB.NetworkTables(net)
        status(r) = profile_solution(net, r).results[:verdict]["status"]
        # `solve_pf` refuses the PV deck, whose active power is a range.
        solves = deck == "pf_pv_4leg" ? (solve_opf,) : (solve_opf, solve_pf)
        for solve in solves, per_unit in (true, false)
            honest = solve(net; optimizer=optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0), per_unit)
            @test status(honest) == "checks_passed"
            solve === solve_opf && per_unit || continue
            n = 0
            for family in ("voltage_source", "load", "generator", "ibr", "line", "switch", "transformer"),
                id in keys(get(honest, family, Dict()))

                largest = 0.0
                cro_currents((_, _, v) -> largest = max(largest, abs(v)), honest[family][id])
                largest >= CRO_MIN_CURRENT_A || continue
                wrong = deepcopy(honest)
                cro_currents((rec, k, v) -> rec[k] = CRO_FACTOR * v, wrong[family][id])
                @test status(wrong) in ("failed", "indeterminate")
                n += 1
            end
            @test n >= 3
            # Of the two checks, the one on tables gives the same rows the same outcome.
            source = first(values(honest["voltage_source"]))
            cro_currents((rec, k, v) -> rec[k] = CRO_FACTOR * v, source)
            ns_test_agreement(net, t, honest)
        end
    end
end
