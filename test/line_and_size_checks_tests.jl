# The integrity checks of ideal loops, line impedances and array sizes. Expected values
# are worked out by hand on a source bus "s" that feeds a load on bus "x" over one
# four-wire line, with one edit per case.

const _LS = BMOPFTools

_ls_record(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
const _LS_MAP = ["a", "b", "c", "n"]
_ls_branch(; kw...) = _ls_record(; bus_from="s", bus_to="x", terminal_map_from=Any[_LS_MAP...],
    terminal_map_to=Any[_LS_MAP...], kw...)
_ls_code(diagonal; kw...) = merge!(_ls_record(; kw...),
    Dict{String,Any}("R_series_$(k)_$(k)" => r for (k, r) in enumerate(diagonal)))

function _ls_net()
    _ls_record(bus=_ls_record(s=_ls_record(terminal_names=Any[_LS_MAP...]),
                              x=_ls_record(terminal_names=Any[_LS_MAP...])),
        linecode=_ls_record(c=_ls_code([1e-3, 2e-3, 1e-3, 1e-3])),
        line=_ls_record(l=_ls_branch(linecode="c", length=100.0)),
        voltage_source=_ls_record(v=_ls_record(bus="s", terminal_map=Any[_LS_MAP...],
            v_magnitude=[230.0, 230.0, 230.0, 0.0], v_angle=[0.0, -2.1, 2.1, 0.0])),
        load=_ls_record(d=_ls_record(bus="x", terminal_map=Any[_LS_MAP...], configuration="WYE",
            p_nom=[1e3, 1e3, 1e3], q_nom=[0.0, 0.0, 0.0])))
end

function _ls_check(edit!)
    net = _ls_net(); edit!(net)
    findings = _LS.Finding[]
    result = _LS.integrity_check(net, findings)
    findings, result
end
_ls_ids(edit!, code) = sort!([f.component_id for f in first(_ls_check(edit!)) if f.code == code])
_ls_fields(edit!) = sort!([(f.component_id, f.detail["field"]) for f in first(_ls_check(edit!))
                           if f.code == "W.INT.DIM_MISMATCH"])
_ls_loops(edit!) = (net = _ls_net(); edit!(net);
    [(l.element, l.id, l.conductor, l.from_held, l.to_held) for l in _LS._ac_ideal_loops(net)])

@testset "Integrity checks of loops, lines and sizes" begin
    @testset "a sound case raises nothing" begin
        findings, result = _ls_check(identity)
        @test isempty(findings)
        @test result["n_reference_issues"] == 0 && result["n_dimension_issues"] == 0
    end

    @testset "ideal loops" begin
        # The line has impedance, so a closed switch beside it closes no ideal loop, but its
        # neutral does once both ends are earthed (the source earths its own neutral).
        switch(n; kw...) = n["switch"] = _ls_record(w=_ls_branch(; kw...))
        earth(n) = n["bus"]["x"]["perfectly_grounded_terminals"] = Any["n"]
        @test isempty(_ls_loops(switch))
        @test _ls_loops(n -> (switch(n); earth(n))) == [("switch", "w", 4, true, true)]
        @test isempty(_ls_loops(n -> (switch(n; open_switch=true); earth(n))))
        # Two closed switches in parallel: each conductor of the second repeats the first.
        # Phases at the source are held; the neutral of "x" is not.
        twice(n) = (switch(n); n["switch"]["y"] = _ls_branch())
        @test _ls_loops(twice) == [("switch", "y", k, true, false) for k in 1:4]
        # A line is ideal where its whole impedance row is zero, or by a zero length.
        ideal_neutral(n) = n["linecode"]["c"] = _ls_code([1e-3, 1e-3, 1e-3, 0.0])
        @test _ls_loops(n -> (ideal_neutral(n); earth(n))) == [("line", "l", 4, true, true)]
        @test isempty(_ls_loops(n -> (ideal_neutral(n); earth(n);
            n["linecode"]["c"]["X_series_3_4"] = 1e-4; n["linecode"]["c"]["X_series_4_3"] = 1e-4)))
        @test length(_ls_loops(n -> (switch(n); n["line"]["l"]["length"] = 0.0))) == 4
        # Matrices on the line itself count in the same way.
        inline(n, d) = (n["line"]["l"] = merge!(_ls_branch(), _ls_code(d)))
        @test _ls_loops(n -> (inline(n, [0.1, 0.1, 0.1, 0.0]); earth(n))) == [("line", "l", 4, true, true)]
        @test isempty(_ls_loops(n -> (inline(n, [0.1, 0.1, 0.1, 0.1]); earth(n))))
        # Undeclared terminals of one name are one node: the loop closes there too.
        renamed(n) = (twice(n); foreach(w -> n["switch"][w]["terminal_map_to"][1] = "q", ("w", "y")))
        @test ("switch", "y", 1, true, false) in _ls_loops(renamed)

        # `fix_case` removes only a conductor that acts on no other.
        net = _ls_net(); ideal_neutral(net); earth(net)
        removable(n) = [(c.element, c.id, c.conductor) for c in _LS._ac_earthed_ideal_conductors(n)]
        @test removable(net) == [("line", "l", 4)]
        finding = only(filter(f -> f.code == "E.INT.IDEAL_LOOP", first(_ls_check(n -> merge!(n, net)))))
        @test finding.detail["removable_by_fix_case"]
        net["linecode"]["c"]["B_from_1_4"] = 1e-9
        @test isempty(removable(net))
    end

    @testset "line impedances" begin
        source(edit!) = _ls_ids(edit!, "E.INT.LINE_IMPEDANCE_SOURCE")
        @test source(n -> n["line"]["l"]["R_series_1_1"] = 0.1) == ["l"]
        @test source(n -> delete!(n["line"]["l"], "linecode")) == ["l"]
        @test _ls_ids(n -> n["line"]["l"]["linecode"] = "z", "E.INT.UNKNOWN_LINECODE") == ["l"]
        mismatch(edit!) = only(filter(f -> f.code == "E.INT.LINE_DIM_MISMATCH", first(_ls_check(edit!)))).detail
        detail = mismatch(n -> n["linecode"]["c"] = _ls_code([1e-3, 1e-3, 1e-3]))
        @test (detail["n"], detail["from"], detail["to"], detail["linecode"]) == (3, 4, 4, "c")
        detail = mismatch(n -> n["line"]["l"] = merge!(_ls_branch(), _ls_code([0.1, 0.1])))
        @test (detail["n"], detail["from"], detail["to"]) == (2, 4, 4) && !haskey(detail, "linecode")

        # The largest self impedance, times the length of a line that uses a line code. The
        # length of a line with matrices of its own is descriptive only.
        lines(net) = _LS._with_analysis_memo(() -> _LS._check_line_impedances!(net, _LS.Finding[]))
        net = _ls_net()
        net["linecode"]["c"]["X_series_2_2"] = 1.5e-3                  # 2.5e-3 Ω/m with R = 2e-3
        net["linecode"]["c"]["X_series_4_4"] = 0.0                     # the size of R
        net["line"]["m"] = merge!(_ls_branch(length=50.0), _ls_code([0.3, 0.1, 0.1, 0.1]; X_series_1_1=0.4, X_series_4_4=0.0))
        net["line"]["u"] = _ls_branch(linecode="c")                    # no length: 1 m
        net["line"]["f"] = _ls_branch(linecode="c", length=10.0, terminal_map_to=Any["a", "b", "c", "q"])
        z = Dict(lines(net).z)
        @test keys(z) == Set(["f", "l", "m", "u"])
        for (id, ohm) in ("l" => 0.25, "m" => 0.5, "u" => 2.5e-3, "f" => 0.025)
            @test z[id] ≈ ohm
        end
    end

    @testset "limits per conductor" begin
        four = fill(1e4, 4)
        @test isempty(_ls_fields(n -> (n["linecode"]["c"]["s_max"] = four; n["linecode"]["c"]["i_max"] = four;
            n["line"]["l"]["s_max"] = four)))
        @test _ls_fields(n -> n["linecode"]["c"]["i_max"] = [1.0, 2.0]) == [("c", "i_max")]
        # A wrong rating of a line code is reported once, not for each of its lines.
        @test _ls_fields(n -> n["linecode"]["c"]["s_max"] = [1e4]) == [("c", "s_max")]
        @test _ls_fields(n -> n["line"]["l"]["s_max"] = 1e4) == [("l", "s_max")]
        @test _ls_fields(n -> n["switch"] = _ls_record(w=_ls_branch(s_max=[1e4]))) == [("w", "s_max")]
        # A line code without matrices has no size of its own, so its line reports it.
        rated_only(n) = n["linecode"]["c"] = _ls_record(s_max=[1e4])
        @test ("l", "s_max") in _ls_fields(rated_only)
        padded = _ls_code([1e-3, 1e-3, 1e-3, 0.0])
        findings, result = _ls_check(n -> n["linecode"]["c"] = padded)
        @test only(filter(f -> f.code == "W.INT.PADDED_MATRIX", findings)).detail["linecodes"] == ["c"]
        @test result["n_dimension_issues"] == 1
    end

    @testset "sizes of loads and bus bounds" begin
        load(n; kw...) = merge!(n["load"]["d"], _ls_record(; kw...))
        @test _ls_fields(n -> load(n; p_nom=[1e3])) == [("d", "p_nom")]
        @test _ls_fields(n -> load(n; q_nom=nothing)) == [("d", "q_nom")]
        delta(n, map, p) = load(n; configuration="DELTA", terminal_map=Any[map...], p_nom=p, q_nom=zero(p))
        @test isempty(_ls_fields(n -> delta(n, ("a", "b", "c"), [1.0, 1.0, 1.0])))
        @test isempty(_ls_fields(n -> delta(n, ("a", "b"), [1.0])))     # two terminals, one coil
        @test _ls_fields(n -> delta(n, ("a", "b"), [1.0, 1.0])) == [("d", "p_nom"), ("d", "q_nom")]

        # Three phases: three entries per phase, and three phase pairs.
        bounds(n, bus; kw...) = merge!(n["bus"][bus], _ls_record(; kw...))
        three = fill(200.0, 3)
        @test isempty(_ls_fields(n -> bounds(n, "x"; v_min=three, vpn_max=three, vpp_min=three)))
        @test _ls_fields(n -> bounds(n, "x"; v_min=fill(200.0, 4), vpp_max=[400.0])) == [("x", "v_min"), ("x", "vpp_max")]
        @test _ls_fields(n -> bounds(n, "x"; v_max=250.0)) == [("x", "v_max")]

        unassessed(edit!) = _ls_ids(edit!, "W.INT.DEVICE_INDEXING_UNASSESSED")
        isolated(n; kw...) = n["bus"]["y"] = _ls_record(; terminal_names=Any["a", "b"], kw...)
        @test isempty(unassessed(n -> isolated(n; v_min=[1.0, 1.0])))
        @test unassessed(n -> isolated(n; vpn_min=[1.0, 1.0])) == ["y"]   # no neutral to refer to
        # A second conductor neutral leaves the roles open; an earthed "n_ref" is no conductor.
        second(n, label; kw...) = n["bus"]["x"] = _ls_record(; terminal_names=Any[_LS_MAP..., label], kw...)
        @test unassessed(n -> second(n, "N")) == ["d", "x"]
        @test isempty(unassessed(n -> second(n, "n_ref"; perfectly_grounded_terminals=Any["n_ref"])))
        # Declared roles decide. A protective earth in the map of a bus is not assessed.
        declared(; kw...) = n -> n["terminal_conventions"] = _ls_record(; kw...)
        @test isempty(unassessed(declared(phase=Any["a", "b", "c"], neutral=Any["n"])))
        @test unassessed(declared(phase=Any["a", "b", "c"], neutral=Any[], earth=Any["n"])) == ["d", "s", "v", "x"]
        @test unassessed(declared(phase=Any["a", "b"], neutral=Any["n"])) == ["d", "s", "v", "x"]
        # A neutral that the bus itself names although its label is that of a phase.
        named(n) = (n["bus"]["x"] = _ls_record(terminal_names=Any["a", "b"], neutral_terminal="b", v_min=[1.0]);
            n["load"]["d"] = _ls_record(bus="x", terminal_map=Any["a", "b"], configuration="WYE",
                p_nom=[1.0], q_nom=[0.0]))
        @test isempty(_ls_fields(named))
    end
end
