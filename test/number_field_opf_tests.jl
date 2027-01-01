# A case that holds a number that cannot be read, in any table, is refused by every
# solve with a message that names it. In particular a Boolean is not solved as 0 or 1.
# The expected voltage is the closed form of `boolean_field_fixture.jl`.

@isdefined(bf_net) || include("boolean_field_fixture.jl")
@isdefined(NF_BAD) || include("number_field_helpers.jl")

# 1,000 times the constraint tolerance of `SOLVER_TIGHT`, as the case is well conditioned.
const NF_RTOL = 1e-8

@testset "Solves refuse unreadable numbers" begin
    # The power flow converts limits and costs to per unit too, so it refuses them as well.
    full() = begin
        net = bf_add_ibr!(bf_net(false); p_min=[4000.0])
        net["bus"]["load"]["v_min"] = [100.0]
        net["switch"]["s1"]["i_max"] = [1e4]
        net["shunt"] = Dict{String,Any}("sh" => Dict{String,Any}("bus" => "load", "terminal_map" => ["1", "n"],
            "G_1_1" => 0.0, "G_1_2" => 0.0, "G_2_2" => 0.0))
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "load", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE", "p_min" => [0.0], "p_max" => [0.0], "q_min" => [0.0],
            "q_max" => [0.0], "cost" => [1.0]))
        net
    end
    @test bf_error(() -> solve_pf(full())) === nothing
    @test bf_error(() -> solve_opf(full())) === nothing
    for place in nf_places!([], full()), value in NF_BAD, solve in (solve_pf, solve_opf)
        table, id, field = place[1], place[2], place[end]
        # These have rules of their own (`line_number_opf_tests.jl`, `unlimited_ratings.jl`).
        table in ("line", "linecode") && continue
        field == "s_max" && continue
        field == "v_min" && !(value isa String) && continue
        net = nf_with(full(), place, value)
        err = bf_error(() -> solve(net))
        named = err isa ArgumentError && all(s -> occursin(s, err.msg), ("'$id'", "`$field`", NF_CODE))
        @test nf_ok(named, place, value, err)
    end

    # The builders refuse these with a message of their own.
    for value in NF_BAD, solve in (solve_pf, solve_opf)
        net = full(); t = bf_error(() -> solve(nf_with(net, Any["ibr", "pv", "p_avail"], [55000.0])))
        @test t isa ArgumentError && occursin("must be one number", t.msg) && occursin("[55000.0]", t.msg)
        value isa Vector{Any} && value[1] === nothing && continue        # no limit
        @test bf_error(() -> solve_opf(nf_with(net, Any["ibr", "pv", "s_max"], value))) isa ArgumentError
    end

    # A period of a profile is refused when it holds no number. The others are solved.
    net = bf_net(true)
    net["load"]["ld"]["time_series"] = Dict{String,Any}("p_nom" => "shape")
    net["time_series"] = Dict{String,Any}("shape" => Dict{String,Any}("values" => Any[1.0, nothing, true]))
    result = solve_pf(net; t_index=1, solver_options=SOLVER_TIGHT)
    @test result["termination_status"] in SOLVED_STATUSES
    @test result["bus"]["load"]["1"]["vr"] ≈ bf_voltage(true) rtol=NF_RTOL
    for t in 2:3
        err = bf_error(() -> solve_pf(net; t_index=t))
        @test err isa ArgumentError && occursin("period $t", err.msg) && occursin(NF_CODE, err.msg)
    end

    # The frequency in `meta` is read by no model.
    net = bf_net(true); net["meta"] = Dict{String,Any}("frequency" => nothing)
    @test solve_pf(net)["termination_status"] in SOLVED_STATUSES
end
