# A line conductor with mutual but no self-impedance (issue #989). Its voltage drop does
# not depend on its own current, so between two terminals held at one voltage the model is
# singular or forces the other currents. Validation reports it as
# E.INT.ZERO_SELF_IMPEDANCE and the OPF build refuses it.
#
# The witness, test/fixtures/negative/line-zero-self-impedance.json, is one phase and a
# neutral between two earthed neutrals; its note derives both failures by hand.

using LinearAlgebra: rank

const _ZS_CODE = "E.INT.ZERO_SELF_IMPEDANCE"
_zs_case() = parse_bmopf(joinpath(@__DIR__, "fixtures", "negative", "line-zero-self-impedance.json"))
_zs_set!(d, entries...) = (foreach(((key, value),) -> d[key] = value, entries); d)

# The witness with other entries in its linecode and the neutral of bus "b" unearthed, so
# that an ideal neutral conductor closes no loop.
function _zs_floating(entries...)
    net = _zs_case()
    delete!(net["bus"]["b"], "perfectly_grounded_terminals")
    _zs_set!(net["linecode"]["lc"], entries...)
    return net
end
# The same with the matrix on the line itself (length 1 m, so the same totals).
function _zs_inline(net)
    line = net["line"]["l"]
    merge!(line, net["linecode"]["lc"])
    delete!(line, "linecode"); delete!(line, "length"); delete!(net, "linecode")
    return net
end
function _zs_findings(net)
    findings = Finding[]
    integrity_check(net, findings)
    return filter(f -> f.code == _ZS_CODE, findings)
end
_zs_conductors(net) = [c["conductor"] for f in _zs_findings(net) for c in f.detail["conductors"]]

# Each case, the component that is reported, and its conductors.
const _ZS_REFUSED = [
    ("witness", _zs_case, :linecode, [2]),
    ("unloaded", () -> (n = _zs_case(); delete!(n, "load"); n), :linecode, [2]),
    ("no two terminals held equal", _zs_floating, :linecode, [2]),
    ("mutual resistance only", () -> _zs_floating("R_series_1_2" => 0.1, "X_series_1_2" => 0.0), :linecode, [2]),
    ("negative mutual", () -> _zs_floating("X_series_1_2" => -0.1), :linecode, [2]),
    ("phase conductor", () -> _zs_floating("R_series_1_1" => 0.0, "X_series_1_1" => 0.0,
        "R_series_2_2" => 0.2), :linecode, [1]),
    ("both conductors", () -> _zs_floating("R_series_1_1" => 0.0, "X_series_1_1" => 0.0), :linecode, [1, 2]),
    ("matrices on the line", () -> _zs_inline(_zs_case()), :line, [2]),
    # A nonzero row entry whose mirror is zero: the conductor's current is in no voltage equation.
    ("asymmetric, zero column", () -> _zs_floating("X_series_1_2" => 0.0, "X_series_2_1" => 0.1,
        "R_series_2_1" => 0.0), :linecode, [2]),
    ("entry left out of the matrix", () -> (n = _zs_floating(); delete!(n["linecode"]["lc"], "R_series_2_2");
        delete!(n["linecode"]["lc"], "X_series_2_2"); n), :linecode, [2]),
]
const _ZS_ACCEPTED = [
    ("self-resistance only", () -> _zs_floating("R_series_2_2" => 0.2)),
    ("self-reactance only", () -> _zs_floating("X_series_2_2" => 0.4)),
    # The rule is exact: a small self-impedance, below the mutual, is not a zero.
    ("self-impedance below the mutual", () -> _zs_floating("R_series_2_2" => 1e-9)),
    ("ideal conductor: row and column zero", () -> _zs_floating("X_series_1_2" => 0.0)),
    ("row zero, column not", () -> _zs_floating("X_series_1_2" => 0.1, "X_series_2_1" => 0.0,
        "R_series_2_1" => 0.0)),
    # Zero length makes every conductor ideal, whatever the linecode holds.
    ("zero length", () -> (n = _zs_floating(); n["line"]["l"]["length"] = 0.0; n)),
    ("linecode no line uses", () -> (n = _zs_floating("R_series_2_2" => 0.2);
        n["linecode"]["unused"] = _zs_case()["linecode"]["lc"]; n)),
]

@testset "Zero self-impedance with mutual impedance" begin
    @testset "the witness is singular or inconsistent" begin
        # Unknowns Iₐ, Iₙ and the phase voltage V at the far end; both neutrals at 0 V.
        # Rows: phase drop, neutral drop, current balance at the open far end.
        Z = first(BMOPFTools._line_z_complex(_zs_case()["line"]["l"], _zs_case()["linecode"]))
        open_end(Z) = [Z[1, 1] Z[1, 2] 1; Z[2, 1] Z[2, 2] 0; 1 0 0]
        @test rank(open_end(Z)) == 2
        # Under load the neutral row alone forces Iₐ = 0, so no power can be delivered.
        @test rank([Z[2, 1] Z[2, 2]]) == 1 && iszero(Z[2, 2]) && !iszero(Z[2, 1])
        # Any self-impedance of the neutral determines its current.
        @test rank(open_end(Z + [0 0; 0 0.2])) == 3
    end

    @testset "reported: $name" for (name, make, kind, conductors) in _ZS_REFUSED
        finding = only(_zs_findings(make()))
        @test finding.severity == ERROR
        @test finding.component_type == kind
        @test finding.component_id == (kind === :line ? "l" : "lc")
        @test _zs_conductors(make()) == conductors
    end

    @testset "not reported: $name" for (name, make) in _ZS_ACCEPTED
        @test isempty(_zs_findings(make()))
    end

    @testset "evidence" begin
        net = _zs_case()
        net["line"]["l"]["length"] = 250.0
        net["line"]["k"] = deepcopy(net["line"]["l"])
        detail = only(_zs_findings(net)).detail                # one Finding for both lines
        @test detail["lines"] == ["k", "l"] && detail["n_lines"] == 2
        # Entries as declared, per meter, not scaled by the length.
        @test detail["unit"] == "Ω/m"
        @test detail["conductors"] == [Dict("conductor" => 2, "mutual_entries" =>
            [Dict("row" => 2, "column" => 1, "r" => 0.0, "x" => 0.1)])]
        @test only(_zs_findings(_zs_inline(_zs_case()))).detail["unit"] == "Ω"

        # The list of lines is capped and the count is not.
        for k in 1:30
            net["line"]["m$k"] = deepcopy(net["line"]["l"])
        end
        detail = only(_zs_findings(net)).detail
        @test detail["n_lines"] == 32 && length(detail["lines"]) == 20
    end

    @testset "registry, analyze and JSON report" begin
        entry = explain_finding(_ZS_CODE)
        @test entry["code"] == _ZS_CODE && entry["severity"] == "ERROR"
        io = IOBuffer()
        BMOPFTools.render_json(analyze(_zs_case()), io)
        found = only(f for f in JSON3.read(String(take!(io))).findings if f.code == _ZS_CODE)
        @test found.component_id == "lc"
        entries = only(found.detail.conductors)
        @test entries.conductor == 2 && only(entries.mutual_entries).column == 1
    end

    if !_HAS_JUMP_IPOPT
        @test_skip "JuMP/Ipopt not in load path"
    else
        refusal(build) = try
            build(); ""
        catch err
            err isa ArgumentError || rethrow()
            err.msg
        end
        @testset "the build refuses what validation reports" begin
            for (name, make, _, _) in _ZS_REFUSED, per_unit in (true, false)
                @test occursin(_ZS_CODE, refusal(() -> build_opf_model(make(); per_unit)))
            end
            for (name, make) in _ZS_ACCEPTED, per_unit in (true, false)
                @test refusal(() -> build_opf_model(make(); per_unit)) == ""
            end
            @test occursin(_ZS_CODE, refusal(() -> solve_opf(_zs_case())))
            @test occursin(_ZS_CODE, refusal(() -> solve_pf(_zs_case())))
        end

        @testset "a parameter in place of the self-impedance is accepted" begin
            model = JuMP.Model(Ipopt.Optimizer)
            self = JuMP.@variable(model, set = JuMP.Parameter(0.2))
            spec = OpfBuildSpec(coefficient_providers=Dict(
                OpfCoefficientKey(:physics, :line, "l", :R_series, (2, 2)) =>
                    OpfCoefficientProvider(:ZeroSelfTest, (ctx, key, default) -> self)))
            @test refusal(() -> build_opf_model(_zs_case(); model, build_spec=spec, per_unit=false)) == ""
        end
    end
end
