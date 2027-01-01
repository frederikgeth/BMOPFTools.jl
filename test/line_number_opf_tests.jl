# A case whose line or linecode holds a number that cannot be read is refused by every
# solve, with a message that names it. The expected voltage is the closed form of the
# fixture of the switch states.

@isdefined(bf_net) || include("boolean_field_fixture.jl")

# 1,000 times the constraint tolerance of `SOLVER_TIGHT`, as the case is well conditioned.
const LN_RTOL = 1e-8

@testset "Solves refuse unreadable line numbers" begin
    refused(f, id, field) = (err = bf_error(f);
        err isa ArgumentError && all(s -> occursin(s, err.msg), ("'$id'", "`$field`", "E.SCHEMA.TYPE")))
    solves = (net -> solve_pf(net), net -> solve_opf(net), net -> solve_opf(net; per_unit=false),
              net -> solve_multiperiod_opf([net, bf_net()]; duration_hours=1.0))
    edits = (("line", "l1", "length"), ("line", "l1", "i_max"), ("linecode", "lc", "R_series_1_1"),
             ("linecode", "lc", "B_from_1_1"), ("linecode", "lc", "i_max"))
    for (kind, id, field) in edits, value in (nothing, "1.0", true), solve in solves
        net = bf_net(); net[kind][id][field] = field == "i_max" ? Any[value] : value
        @test refused(() -> solve(net), id, field)
    end
    net = bf_net(); net["line"]["l1"]["i_max"] = nothing
    @test refused(() -> solve_opf(net), "l1", "i_max")

    # Before a snapshot multiplies the value.
    net = bf_net(; profile=Any[true, false]); net["line"]["l1"]["length"] = nothing
    net["line"]["l1"]["time_series"] = Dict{String,Any}("length" => "growth")
    net["time_series"]["growth"] = Dict{String,Any}("values" => [1.0, 1.0])
    @test refused(() -> solve_opf(net; t_index=2), "l1", "length")

    # The length of a line with matrices of its own is descriptive, so it is not read.
    net = bf_net(); line = net["line"]["l1"]
    delete!(line, "linecode"); line["length"] = nothing
    line["R_series_1_1"] = BF_R; line["X_series_1_1"] = 0.0
    result = solve_pf(net; solver_options=SOLVER_TIGHT)
    @test result["termination_status"] in SOLVED_STATUSES
    @test result["bus"]["load"]["1"]["vr"] ≈ bf_voltage(true) rtol=LN_RTOL
    line["R_series_1_1"] = nothing
    @test refused(() -> solve_pf(net), "l1", "R_series_1_1")
end
