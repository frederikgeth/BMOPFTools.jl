# test/simplify_tests.jl
#
# Unit tests for network/simplify.jl.
# Each testset builds a minimal in-memory network Dict, runs one or more
# simplification functions, and asserts structural and log outcomes.

# ── Fixture helpers ────────────────────────────────────────────────────────────

# Minimal 1-phase linecode entry (content irrelevant to topology tests).
_lc(id) = Dict{String,Any}(id => Dict{String,Any}("R_series_1_1" => 1e-3))

function _bus(; terminals=["1","n"], grounded=nothing)
    b = Dict{String,Any}("terminal_names" => terminals)
    grounded !== nothing && (b["perfectly_grounded_terminals"] = grounded)
    b
end

function _line(from, to; lc="lc1", len=100.0, tmap=["1","n"])
    Dict{String,Any}(
        "bus_from"         => from,
        "bus_to"           => to,
        "terminal_map_from" => copy(tmap),
        "terminal_map_to"   => copy(tmap),
        "linecode"         => lc,
        "length"           => len,
    )
end

function _load(bus)
    Dict{String,Any}(
        "bus"           => bus,
        "terminal_map"  => ["1","n"],
        "configuration" => "SINGLE_PHASE",
        "p_nom"         => [1000.0],
        "q_nom"         => [0.0],
    )
end

function _vsource(bus)
    Dict{String,Any}(
        "bus"          => bus,
        "terminal_map" => ["1"],
        "v_magnitude"  => [230.0],
        "v_angle"      => [0.0],
    )
end

function _switch(from, to; open=false, tmap=["1","n"])
    Dict{String,Any}(
        "bus_from"          => from,
        "bus_to"            => to,
        "open_switch"       => open,
        "terminal_map_from" => copy(tmap),
        "terminal_map_to"   => copy(tmap),
    )
end

function _ibr(bus)
    Dict{String,Any}(
        "bus"          => bus,
        "terminal_map" => ["1","n"],
        "topology"     => "SINGLE_PHASE",
        "prime_mover"  => "PV",
        "s_max"        => [5000.0],
    )
end

function _capacitor(bus)
    Dict{String,Any}(
        "bus"           => bus,
        "terminal_map"  => ["1","n"],
        "configuration" => "SINGLE_PHASE",
        "q_rated"       => [1000.0],
        "v_nom"         => 230.0,
    )
end

# Minimal winding-list (n_winding) transformer spanning the given buses.
function _nwinding(buses)
    Dict{String,Any}(
        "windings" => [Dict{String,Any}(
            "bus"           => b,
            "terminal_map"  => ["1","n"],
            "v_nom"         => 230.0,
            "configuration" => "WYE") for b in buses],
        "x_sc" => Dict{String,Any}("1_2" => 0.05),
    )
end

_log_codes(net) = [e["code"] for e in get(net, "_simplification_log", [])]
_log_sevs(net)  = [e["severity"] for e in get(net, "_simplification_log", [])]

# ── merge_series_lines ─────────────────────────────────────────────────────────

@testset "merge_series_lines — basic two-line merge" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"; len=100.0),
            "l2" => _line("B", "C"; len=200.0)),
        "load"     => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)

    # Bus B removed; A and C survive
    @test !haskey(net′["bus"], "B")
    @test  haskey(net′["bus"], "A")
    @test  haskey(net′["bus"], "C")

    # One line remains
    @test length(net′["line"]) == 1
    l = only(values(net′["line"]))
    @test Set([l["bus_from"], l["bus_to"]]) == Set(["A", "C"])
    @test l["length"]   ≈ 300.0

    # Provenance: whichever line was absorbed is recorded
    @test length(l["_merged_from"]) == 1

    # Log
    @test "LINES_MERGED" in _log_codes(net′)
    @test all(s == "info" for s in _log_sevs(net′))

    # Original is untouched
    @test length(net["line"]) == 2
    @test haskey(net["bus"], "B")
end

# An absent `length` is 1 m (docs/src/spec/line.md). The expected admittance is
# the series combination worked out here from the linecode by hand: z is the
# per-meter impedance, so segments of total length L between s and e have
# Y(e,e) = inv(L z) with s grounded.
@testset "merge_series_lines — absent length read as 1 m (#897)" begin
    z = [0.5+0.3im 0.05+0.1im; 0.05+0.1im 0.6+0.4im]
    lc = Dict{String,Any}()
    for i in 1:2, j in 1:2
        lc["R_series_$(i)_$(j)"] = real(z[i, j]); lc["X_series_$(i)_$(j)"] = imag(z[i, j])
    end
    seg(f, t, len) = (l = _line(f, t; lc="lc", len=len); len === nothing && delete!(l, "length"); l)
    case(len1, len2) = Dict{String,Any}(
        "bus" => Dict{String,Any}("s" => _bus(; grounded=["1", "n"]), "m" => _bus(), "e" => _bus()),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l1" => seg("s", "m", len1), "l2" => seg("m", "e", len2)),
        "load" => Dict{String,Any}("ld" => _load("e")))
    for (len1, len2, total) in ((nothing, nothing, 2.0), (nothing, 10.0, 11.0), (10.0, nothing, 11.0), (4.0, 6.0, 10.0))
        red = merge_series_lines(case(len1, len2))
        @test only(values(red["line"]))["length"] == total
        entry = only(e for e in red["_simplification_log"] if e["code"] == "LINES_MERGED")
        @test entry["detail"]["new_length"] == total
        @test entry["detail"]["segment_lengths"] == Dict("l1" => len1, "l2" => len2)
        y = ybus_passive(red)
        @test length(y.nodes) == 2
        idx = [y.index[("e", t)] for t in ("1", "n")]
        @test isapprox(Matrix(y.Y)[idx, idx], inv(total * z); rtol=RTOL_IDENTITY)
    end
    # A chain of three: 1 m + 1 m + 10 m.
    net = case(nothing, nothing)
    net["bus"]["f"] = _bus(); net["line"]["l3"] = seg("e", "f", 10.0); net["load"]["ld"]["bus"] = "f"
    @test only(values(merge_series_lines(net)["line"]))["length"] == 12.0
end

# An inline line's matrices are section totals and its `length` is descriptive,
# so an undeclared one must not become a number.
@testset "merge_series_lines — inline lines without length keep it undeclared (#897)" begin
    function case(len1, len2)
        net = Dict{String,Any}("bus" => Dict{String,Any}(b => _bus(; terminals=["1"]) for b in ("s", "m", "e")),
            "line" => Dict{String,Any}("l1" => _line("s", "m"; tmap=["1"]), "l2" => _line("m", "e"; tmap=["1"])))
        for (id, len) in (("l1", len1), ("l2", len2))
            l = net["line"][id]; delete!(l, "linecode")
            len === nothing ? delete!(l, "length") : (l["length"] = len)
            l["R_series_1_1"] = 0.5; l["X_series_1_1"] = 0.25
        end
        net
    end
    for (len1, len2, total) in ((nothing, nothing, nothing), (nothing, 10.0, nothing), (10.0, nothing, nothing), (4.0, 6.0, 10.0))
        red = merge_series_lines(case(len1, len2))
        l = only(values(red["line"]))
        detail = only(e for e in red["_simplification_log"] if e["code"] == "LINES_MERGED")["detail"]
        @test detail["new_length"] == total
        @test detail["segment_lengths"] == Dict("l1" => len1, "l2" => len2)
        @test get(l, "length", nothing) == total
        @test (l["R_series_1_1"], l["X_series_1_1"]) == (1.0, 0.5)
    end
end

@testset "merge_series_lines — absorbed line's i_max/s_max preserved" begin
    # Regression: the corridor rating was silently dropped when the rated
    # segment was the absorbed one; and with both present, the tighter wins.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"; len=100.0),
            "l2" => _line("B", "C"; len=200.0)),
        "load"     => Dict("ld" => _load("C")),
    )
    net["line"]["l2"]["i_max"] = [80.0, 80.0]
    net′ = merge_series_lines(net)
    l = only(values(net′["line"]))
    @test l["i_max"] == [80.0, 80.0]

    net2 = deepcopy(net)
    net2["line"]["l1"]["i_max"] = [120.0, 60.0]
    net2′ = merge_series_lines(net2)
    l2 = only(values(net2′["line"]))
    @test l2["i_max"] == [80.0, 60.0]   # elementwise min
end

@testset "merge_series_lines — effective limit: linecode reliance vs loosening override" begin
    # Regression: one segment relied on the linecode rating (100 A) while the
    # other carried a LOOSER line-level override (150 A). Comparing raw overrides
    # alone would pin 150 A on the merged line — beating the 100 A linecode and
    # silently RELAXING the corridor. The effective-limit rule must keep 100 A.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => Dict("lc1" => Dict{String,Any}(
            "R_series_1_1" => 1e-3, "i_max" => [100.0, 100.0])),
        "line"     => Dict(
            "l1" => _line("A", "B"; len=100.0),   # no override → effective 100 (linecode)
            "l2" => _line("B", "C"; len=200.0)),  # loosening override 150
        "load"     => Dict("ld" => _load("C")),
    )
    net["line"]["l2"]["i_max"] = [150.0, 150.0]
    l = only(values(merge_series_lines(net)["line"]))
    # Effective merged limit = min(linecode 100, override 150) = 100, not relaxed.
    @test get(l, "i_max", nothing) == [100.0, 100.0]

    # When neither segment overrides, the shared linecode still carries the
    # rating — no redundant override is pinned on the merged line.
    net2 = deepcopy(net); delete!(net2["line"]["l2"], "i_max")
    l2 = only(values(merge_series_lines(net2)["line"]))
    @test !haskey(l2, "i_max")   # relies on linecode, unchanged
end

@testset "merge_series_lines — grounded intermediate bus blocked, GROUNDED_BUS logged" begin
    # A modeled ground at the pass-through bus fixes terminal voltages; merging
    # would delete the bus and silently drop the ground.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(grounded=["n"]), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"; len=100.0),
            "l2" => _line("B", "C"; len=200.0)),
        "load"     => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)

    @test haskey(net′["bus"], "B")          # not deleted
    @test length(net′["line"]) == 2         # not merged
    @test "GROUNDED_BUS" in _log_codes(net′)
    @test "warning" in _log_sevs(net′)
end

@testset "merge_series_lines — self-loop line not merged or destroyed" begin
    # Regression: a self-loop registers twice at its bus, passed the two-line
    # gate with l1 ≡ l2, and the "merge" deleted the line and bus outright.
    # Bus B carries ONLY the self-loop: it registers twice, so B passes the
    # "exactly two lines, nothing else" pass-through gate.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1"   => _line("A", "C"; len=100.0),
            "loop" => _line("B", "B"; len=5.0)),
        "load"     => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)
    @test haskey(net′["line"], "loop")
    @test haskey(net′["line"], "l1")
    @test haskey(net′["bus"], "B")
end

@testset "merge_series_lines — reversed orientation" begin
    # l1: B→A, l2: B→C  (both depart from B — still a valid pass-through)
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("B", "A"; len=50.0),
            "l2" => _line("B", "C"; len=75.0)),
        "load"     => Dict("ldA" => _load("A"), "ldC" => _load("C")),
    )
    net′ = merge_series_lines(net)

    @test !haskey(net′["bus"], "B")
    @test length(net′["line"]) == 1
    l = only(values(net′["line"]))
    @test l["length"] ≈ 125.0
end

@testset "merge_series_lines — chain of three collapses fully" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus(), "D" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"; len=10.0),
            "l2" => _line("B", "C"; len=20.0),
            "l3" => _line("C", "D"; len=30.0)),
        "load"     => Dict("ld" => _load("D")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = merge_series_lines(net)

    @test length(net′["line"]) == 1
    @test length(net′["bus"])  == 2   # A and D only
    l = only(values(net′["line"]))
    @test l["length"] ≈ 60.0
    @test length(l["_merged_from"]) == 2
    @test count(e["code"] == "LINES_MERGED" for e in net′["_simplification_log"]) == 2
end

@testset "merge_series_lines — different linecodes blocked, LINECODE_MISMATCH logged" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => merge(_lc("lc1"), _lc("lc2")),
        "line"     => Dict(
            "l1" => _line("A", "B"; lc="lc1"),
            "l2" => _line("B", "C"; lc="lc2")),
        "load"     => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)

    @test length(net′["line"]) == 2
    @test haskey(net′["bus"], "B")
    @test "LINECODE_MISMATCH" in _log_codes(net′)
    @test all(s == "info" for s in _log_sevs(net′))
end

@testset "merge_series_lines — load on intermediate bus blocked, NON_LINE_ON_BUS logged" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"),
            "l2" => _line("B", "C")),
        "load"     => Dict(
            "ld_b" => _load("B"),   # blocks merge
            "ld_c" => _load("C")),
    )
    net′ = merge_series_lines(net)

    @test length(net′["line"]) == 2
    @test haskey(net′["bus"], "B")
    @test "NON_LINE_ON_BUS" in _log_codes(net′)
    @test all(s == "info" for s in _log_sevs(net′))
end

@testset "merge_series_lines — switch on intermediate bus, SWITCH_IN_CHAIN warning" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus(), "D" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"),
            "l2" => _line("B", "C")),
        "switch"   => Dict("sw1" => _switch("B", "D"; open=false)),
        "load"     => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)

    @test length(net′["line"]) == 2
    @test "SWITCH_IN_CHAIN" in _log_codes(net′)
    @test any(e["severity"] == "warning" for e in net′["_simplification_log"])
end

@testset "merge_series_lines — terminal map mismatch, TERMINAL_MISMATCH warning" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => Dict("bus_from" => "A", "bus_to" => "B",
                         "terminal_map_from" => ["1","n"],
                         "terminal_map_to"   => ["1","n"],
                         "linecode" => "lc1", "length" => 100.0),
            "l2" => Dict("bus_from" => "B", "bus_to" => "C",
                         "terminal_map_from" => ["1"],       # different at B
                         "terminal_map_to"   => ["1"],
                         "linecode" => "lc1", "length" => 100.0)),
        "load" => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)

    @test length(net′["line"]) == 2
    @test "TERMINAL_MISMATCH" in _log_codes(net′)
    @test any(e["severity"] == "warning" for e in net′["_simplification_log"])
end

# ── remove_dangling_lines ──────────────────────────────────────────────────────

@testset "remove_dangling_lines — single stub removed" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "X" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "main" => _line("A", "B"),
            "stub" => _line("A", "X")),     # X is a leaf with nothing at it
        "load"     => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = remove_dangling_lines(net)

    @test !haskey(net′["bus"],  "X")
    @test !haskey(net′["line"], "stub")
    @test  haskey(net′["line"], "main")
    @test "LINE_REMOVED" in _log_codes(net′)
end

@testset "remove_dangling_lines — chain of stubs pruned to convergence" begin
    # A(source)—l1—B—l2—C—l3—D  (no load anywhere past B)
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(),
                           "C" => _bus(), "D" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"),
            "l2" => _line("B", "C"),
            "l3" => _line("C", "D")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = remove_dangling_lines(net)

    # Everything past A should be gone (no load anywhere)
    @test isempty(net′["line"])
    @test length(net′["bus"]) == 1
    @test haskey(net′["bus"], "A")
    @test count(e["code"] == "LINE_REMOVED" for e in net′["_simplification_log"]) == 3
end

@testset "remove_dangling_lines — shunt-bearing stub still removed but flagged" begin
    # A stub with shunt admittance is a shunt-to-earth: pruning it can move the
    # feasible set, so it is still removed (topology pass) but flagged.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "X" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "main" => _line("A", "B"),
            "stub" => _line("A", "X")),
        "load"     => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net["line"]["stub"]["B_from_1_1"] = 3.0e-6   # non-zero charging susceptance
    net′ = remove_dangling_lines(net)

    @test !haskey(net′["bus"],  "X")             # still pruned
    @test !haskey(net′["line"], "stub")
    @test "SHUNT_DROPPED" in _log_codes(net′)
    shunt_entry = only(e for e in net′["_simplification_log"] if e["code"] == "SHUNT_DROPPED")
    @test shunt_entry["severity"] == "warning"
    @test shunt_entry["detail"]["surviving_bus"] == "A"

    # A shunt-free stub is removed with no SHUNT_DROPPED entry.
    net2 = deepcopy(net); delete!(net2["line"]["stub"], "B_from_1_1")
    @test "SHUNT_DROPPED" ∉ _log_codes(remove_dangling_lines(net2))
end

@testset "remove_dangling_lines — shunt via linecode also flagged" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "X" => _bus()),
        "linecode" => Dict(
            "lc1" => Dict{String,Any}("R_series_1_1" => 1e-3),
            "cab" => Dict{String,Any}("R_series_1_1" => 1e-3, "B_from_1_1" => 1.0e-7)),
        "line"     => Dict(
            "main" => _line("A", "B"; lc="lc1"),
            "stub" => _line("A", "X"; lc="cab")),
        "load"     => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    @test "SHUNT_DROPPED" in _log_codes(remove_dangling_lines(net))
end

@testset "remove_dangling_lines — load at leaf prevents removal" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict("l1" => _line("A", "B")),
        "load"     => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = remove_dangling_lines(net)

    @test length(net′["line"]) == 1
    @test haskey(net′["bus"], "B")
    @test isempty(_log_codes(net′))
end

# ── remove_open_switches ───────────────────────────────────────────────────────

@testset "remove_open_switches — open switch removed, buses kept" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict("l1" => _line("A", "B")),
        "switch"   => Dict(
            "sw_open"   => _switch("A", "B"; open=true),
            "sw_closed" => _switch("A", "B"; open=false)),
        "voltage_source" => Dict("vs" => _vsource("A")),
        "load"           => Dict("ld" => _load("B")),
    )
    net′ = remove_open_switches(net)

    @test !haskey(net′["switch"], "sw_open")
    @test  haskey(net′["switch"], "sw_closed")
    @test  haskey(net′["bus"], "A")
    @test  haskey(net′["bus"], "B")
    @test "SWITCH_REMOVED" in _log_codes(net′)
    @test !("ISOLATED_BUS" in _log_codes(net′))
end

@testset "remove_open_switches — isolated bus after removal, ISOLATED_BUS warning" begin
    # C is only connected via the open switch; nothing else touches it.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict("l1" => _line("A", "B")),
        "switch"   => Dict("sw" => _switch("B", "C"; open=true)),
        "voltage_source" => Dict("vs" => _vsource("A")),
        "load"           => Dict("ld" => _load("B")),
    )
    net′ = remove_open_switches(net)

    @test !haskey(net′["switch"], "sw")
    @test "ISOLATED_BUS" in _log_codes(net′)
    @test any(e["severity"] == "warning" for e in net′["_simplification_log"])
end

@testset "remove_open_switches — closed switch untouched" begin
    net = Dict{String,Any}(
        "bus"    => Dict("A" => _bus(), "B" => _bus()),
        "switch" => Dict("sw" => _switch("A", "B"; open=false)),
    )
    net′ = remove_open_switches(net)

    @test haskey(net′["switch"], "sw")
    @test isempty(_log_codes(net′))
end

# ── collapse_closed_switches ───────────────────────────────────────────────────

@testset "collapse_closed_switches — basic bus merge" begin
    net = Dict{String,Any}(
        "bus" => Dict(
            "A" => _bus(; terminals=["1","n"], grounded=["n"]),
            "B" => _bus(; terminals=["1","n"])),
        "switch" => Dict("sw" => _switch("A", "B"; open=false)),
        "load"   => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = collapse_closed_switches(net)

    # B absorbed into A
    @test !haskey(net′["bus"],    "B")
    @test !haskey(net′["switch"], "sw")

    # Load redirected to A
    @test net′["load"]["ld"]["bus"] == "A"

    # Grounding from A preserved
    @test "n" in get(net′["bus"]["A"], "perfectly_grounded_terminals", [])

    @test "SWITCH_COLLAPSED" in _log_codes(net′)
    @test all(s == "info" for s in _log_sevs(net′))
end

@testset "collapse_closed_switches — rated switch flags SWITCH_LIMIT_DROPPED" begin
    # A closed switch with an enforced i_max is flow-limited in the OPF; the
    # collapse fuses its buses into one node so the limit cannot be projected and
    # is lost. It is still collapsed, but flagged so the loss is on the record.
    net = Dict{String,Any}(
        "bus"    => Dict("A" => _bus(), "B" => _bus()),
        "switch" => Dict("sw" => _switch("A", "B"; open=false)),
        "load"   => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net["switch"]["sw"]["i_max"] = [100.0, 100.0]
    net′ = collapse_closed_switches(net)

    @test !haskey(net′["bus"], "B")              # still collapsed
    @test !haskey(net′["switch"], "sw")
    entry = only(e for e in net′["_simplification_log"] if e["code"] == "SWITCH_LIMIT_DROPPED")
    @test entry["severity"] == "warning"
    @test entry["detail"]["i_max"] == [100.0, 100.0]

    # A switch with no limit (or an all-zero one) collapses without the flag.
    net2 = deepcopy(net); delete!(net2["switch"], "sw")
    net2["switch"] = Dict("sw" => _switch("A", "B"; open=false))
    @test "SWITCH_LIMIT_DROPPED" ∉ _log_codes(collapse_closed_switches(net2))
end

@testset "collapse_closed_switches — voltage bounds tightened" begin
    net = Dict{String,Any}(
        "bus" => Dict(
            "A" => Dict("terminal_names" => ["1","n"],
                        "v_min" => [200.0], "v_max" => [260.0]),
            "B" => Dict("terminal_names" => ["1","n"],
                        "v_min" => [210.0], "v_max" => [250.0])),
        "switch" => Dict("sw" => _switch("A", "B"; open=false)),
    )
    net′ = collapse_closed_switches(net)

    @test net′["bus"]["A"]["v_min"] ≈ [210.0]   # max of 200, 210
    @test net′["bus"]["A"]["v_max"] ≈ [250.0]   # min of 260, 250
end

@testset "collapse_closed_switches — bounds aligned by phase name" begin
    # Regression: bounds were combined element-wise by INDEX, so two buses
    # ordering their phases differently had different phases' bounds paired.
    net = Dict{String,Any}(
        "bus" => Dict(
            "A" => Dict("terminal_names" => ["1","2","n"],
                        "v_min" => [200.0, 220.0], "v_max" => [260.0, 262.0]),
            "B" => Dict("terminal_names" => ["2","1","n"],       # reversed order
                        "v_min" => [230.0, 210.0], "v_max" => [250.0, 252.0])),
        "switch" => Dict("sw" => _switch("A", "B"; open=false, tmap=["1","2","n"])),
    )
    net′ = collapse_closed_switches(net)
    A = net′["bus"]["A"]
    # Merged phase order follows A: ["1","2"].
    # phase 1: max(200, 210) = 210; min(260, 252) = 252
    # phase 2: max(220, 230) = 230; min(262, 250) = 250
    @test A["v_min"] ≈ [210.0, 230.0]
    @test A["v_max"] ≈ [252.0, 250.0]

    # A phase only one side bounds keeps that side's bound; a phase neither
    # side bounds drops the field with a warning log entry.
    net2 = Dict{String,Any}(
        "bus" => Dict(
            "A" => Dict("terminal_names" => ["1","n"], "v_max" => [260.0]),
            "B" => Dict("terminal_names" => ["1","2","n"], "v_max" => [250.0, 255.0])),
        "switch" => Dict("sw" => _switch("A", "B"; open=false, tmap=["1","n"])),
    )
    net2′ = collapse_closed_switches(net2)
    A2 = net2′["bus"]["A"]
    @test A2["terminal_names"] == ["1","n","2"]
    @test A2["v_max"] ≈ [min(260.0, 250.0), 255.0]   # phase 2 from B only

    net3 = Dict{String,Any}(
        "bus" => Dict(
            "A" => Dict("terminal_names" => ["1","n"], "v_max" => [260.0]),
            "B" => Dict("terminal_names" => ["1","2","n"])),   # no bounds, adds phase 2
        "switch" => Dict("sw" => _switch("A", "B"; open=false, tmap=["1","n"])),
    )
    net3′ = collapse_closed_switches(net3)
    @test !haskey(net3′["bus"]["A"], "v_max")
    @test "BOUND_DROPPED" in _log_codes(net3′)
end

@testset "collapse_closed_switches — terminal union from both buses" begin
    net = Dict{String,Any}(
        "bus" => Dict(
            "A" => Dict("terminal_names" => ["1","2","3"]),
            "B" => Dict("terminal_names" => ["1","2","3","n"])),
        "switch" => Dict("sw" => Dict(
            "bus_from" => "A", "bus_to" => "B",
            "open_switch" => false,
            "terminal_map_from" => ["1","2","3"],
            "terminal_map_to"   => ["1","2","3"])),
    )
    net′ = collapse_closed_switches(net)

    @test Set(net′["bus"]["A"]["terminal_names"]) == Set(["1","2","3","n"])
end

@testset "collapse_closed_switches — dual voltage sources blocked, MERGE_CONFLICT_SOURCE" begin
    net = Dict{String,Any}(
        "bus" => Dict("A" => _bus(), "B" => _bus()),
        "switch" => Dict("sw" => _switch("A", "B"; open=false)),
        "voltage_source" => Dict(
            "vs1" => _vsource("A"),
            "vs2" => _vsource("B")),
    )
    net′ = collapse_closed_switches(net)

    @test haskey(net′["switch"], "sw")
    @test haskey(net′["bus"],    "B")
    @test "MERGE_CONFLICT_SOURCE" in _log_codes(net′)
    @test any(e["severity"] == "warning" for e in net′["_simplification_log"])
end

@testset "collapse_closed_switches — arity mismatch blocked, MERGE_CONFLICT_TERMINALS" begin
    net = Dict{String,Any}(
        "bus" => Dict("A" => _bus(), "B" => _bus()),
        "switch" => Dict("sw" => Dict(
            "bus_from"          => "A", "bus_to" => "B",
            "open_switch"       => false,
            "terminal_map_from" => ["1","n"],
            "terminal_map_to"   => ["1"])),   # different arity
    )
    net′ = collapse_closed_switches(net)

    @test haskey(net′["switch"], "sw")
    @test "MERGE_CONFLICT_TERMINALS" in _log_codes(net′)
end

@testset "collapse_closed_switches — self-loop blocked" begin
    net = Dict{String,Any}(
        "bus" => Dict("A" => _bus()),
        "switch" => Dict("sw" => _switch("A", "A"; open=false)),
    )
    net′ = collapse_closed_switches(net)

    @test haskey(net′["switch"], "sw")
    @test "MERGE_CONFLICT_TERMINALS" in _log_codes(net′)
end

@testset "collapse_closed_switches — chain of two closed switches collapses" begin
    # A—sw1—B—sw2—C, no other elements
    net = Dict{String,Any}(
        "bus" => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "switch" => Dict(
            "sw1" => _switch("A", "B"; open=false),
            "sw2" => _switch("B", "C"; open=false)),
        "voltage_source" => Dict("vs" => _vsource("A")),
        "load"           => Dict("ld" => _load("C")),
    )
    net′ = collapse_closed_switches(net)

    @test length(net′["bus"])    == 1
    @test isempty(get(net′, "switch", Dict()))
    @test net′["load"]["ld"]["bus"]            == "A"
    @test net′["voltage_source"]["vs"]["bus"]  == "A"
    @test count(e["code"] == "SWITCH_COLLAPSED"
                for e in net′["_simplification_log"]) == 2
end

@testset "collapse_closed_switches — lines redirected to surviving bus" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict("l1" => _line("B", "C")),
        "switch"   => Dict("sw" => _switch("A", "B"; open=false)),
        "load"     => Dict("ld" => _load("C")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = collapse_closed_switches(net)

    @test net′["line"]["l1"]["bus_from"] == "A"
    @test net′["line"]["l1"]["bus_to"]   == "C"
end

# ── simplify_network ───────────────────────────────────────────────────────────

@testset "simplify_network — runs all operations, log accumulates" begin
    # Network with: closed switch A—B, open switch B—X, dangling line A—Z,
    # then two same-linecode lines in series B—C—D.
    net = Dict{String,Any}(
        "bus" => Dict(
            "A" => _bus(), "B" => _bus(), "C" => _bus(),
            "D" => _bus(), "X" => _bus(), "Z" => _bus()),
        "linecode" => _lc("lc1"),
        "line" => Dict(
            "l_BC" => _line("B", "C"),
            "l_CD" => _line("C", "D"),
            "l_AZ" => _line("A", "Z")),  # dangling (nothing at Z)
        "switch" => Dict(
            "sw_closed" => _switch("A", "B"; open=false),
            "sw_open"   => _switch("B", "X"; open=true)),
        "voltage_source" => Dict("vs" => _vsource("A")),
        "load"           => Dict("ld" => _load("D")),
    )
    net′ = simplify_network(net)

    # After collapse_closed_switches: B merged into A
    # After remove_open_switches: sw_open gone (X becomes isolated, warns)
    # After remove_dangling_lines: l_AZ and Z removed
    # After merge_series_lines: l_BC and l_CD merged

    @test !haskey(get(net′, "switch", Dict()), "sw_closed")
    @test !haskey(get(net′, "switch", Dict()), "sw_open")
    @test !haskey(net′["bus"], "Z")
    @test !haskey(net′["bus"], "C")
    @test length(net′["line"]) == 1
    l = only(values(net′["line"]))
    @test l["length"] ≈ 200.0
    # Either orientation is valid; Dict iteration does not select a stable survivor.
    @test Set((l["bus_from"], l["bus_to"])) == Set(("A", "D"))

    log = net′["_simplification_log"]
    codes = [e["code"] for e in log]
    @test "SWITCH_COLLAPSED" in codes
    @test "SWITCH_REMOVED"   in codes
    @test "LINE_REMOVED"     in codes
    @test "LINES_MERGED"     in codes
    @test "ISOLATED_BUS"     in codes   # X isolated after sw_open removed
end

@testset "simplify_network — individual operations can be disabled" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"),
            "l2" => _line("B", "C")),
        "load"     => Dict("ld" => _load("C")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )

    # disable merge → two lines stay
    net_no_merge = simplify_network(net; series_lines=false)
    @test length(net_no_merge["line"]) == 2

    # enable merge → fused
    net_merged = simplify_network(net; series_lines=true)
    @test length(net_merged["line"]) == 1
end

@testset "simplify_network — log key present even when no operations fire" begin
    net = Dict{String,Any}(
        "bus"  => Dict("A" => _bus()),
        "load" => Dict("ld" => _load("A")),
    )
    net′ = simplify_network(net)
    @test haskey(net′, "_simplification_log")
    @test net′["_simplification_log"] isa Vector
end

@testset "simplify_network — original network is not mutated" begin
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"),
            "l2" => _line("B", "C")),
        "load"     => Dict("ld" => _load("C")),
    )
    _  = simplify_network(net)
    @test length(net["line"]) == 2
    @test haskey(net["bus"], "B")
    @test !haskey(net, "_simplification_log")
end

# ── Component-blindness regressions (#275) ──────────────────────────────────────
# The connectivity helpers (_bus_connectivity / _bus_has_connections /
# _redirect_bus!) used to enumerate only load/generator/shunt/voltage_source
# and two-bus transformers, silently ignoring `ibr`, `capacitor`, and
# winding-list (`n_winding`) transformers. That let a series merge or dangling
# prune delete a bus hosting one of those elements (orphaning it), and let a
# switch collapse absorb a bus without redirecting the element's `bus`.

@testset "merge_series_lines — ibr/capacitor on intermediate bus blocks merge (#275)" begin
    for (cat, elt) in (("ibr", _ibr("B")), ("capacitor", _capacitor("B")))
        net = Dict{String,Any}(
            "bus"      => Dict("A" => _bus(), "B" => _bus(), "C" => _bus()),
            "linecode" => _lc("lc1"),
            "line"     => Dict("l1" => _line("A", "B"), "l2" => _line("B", "C")),
            "load"     => Dict("ld" => _load("C")),
            cat        => Dict("e1" => elt),
        )
        net′ = merge_series_lines(net)
        @test length(net′["line"]) == 2                 # not merged
        @test haskey(net′["bus"], "B")                  # intermediate bus kept
        @test net′[cat]["e1"]["bus"] == "B"             # element still attached
        @test "NON_LINE_ON_BUS" in _log_codes(net′)
    end
end

@testset "remove_dangling_lines — ibr/capacitor at leaf prevents removal (#275)" begin
    for (cat, elt) in (("ibr", _ibr("B")), ("capacitor", _capacitor("B")))
        net = Dict{String,Any}(
            "bus"            => Dict("A" => _bus(), "B" => _bus()),
            "linecode"       => _lc("lc1"),
            "line"           => Dict("l1" => _line("A", "B")),
            "voltage_source" => Dict("vs" => _vsource("A")),
            cat              => Dict("e1" => elt),
        )
        net′ = remove_dangling_lines(net)
        @test length(net′["line"]) == 1                 # stub not pruned
        @test haskey(net′["bus"], "B")
    end
end

@testset "collapse_closed_switches — ibr/capacitor bus redirected (#275)" begin
    for (cat, elt) in (("ibr", _ibr("B")), ("capacitor", _capacitor("B")))
        net = Dict{String,Any}(
            "bus"            => Dict("A" => _bus(), "B" => _bus()),
            "switch"         => Dict("sw" => _switch("A", "B"; open=false)),
            "voltage_source" => Dict("vs" => _vsource("A")),
            cat              => Dict("e1" => elt),
        )
        net′ = collapse_closed_switches(net)
        @test !haskey(net′["bus"], "B")                 # B absorbed into A
        @test net′[cat]["e1"]["bus"] == "A"             # element redirected, not orphaned
    end
end

@testset "n_winding transformer visible to simplify helpers (#275)" begin
    # A winding on the intermediate bus B blocks the series merge.
    net = Dict{String,Any}(
        "bus"         => Dict("A" => _bus(), "B" => _bus(), "C" => _bus(), "D" => _bus()),
        "linecode"    => _lc("lc1"),
        "line"        => Dict("l1" => _line("A", "B"), "l2" => _line("B", "C")),
        "load"        => Dict("ld" => _load("C")),
        "transformer" => Dict("n_winding" => Dict("t1" => _nwinding(["B", "D"]))),
    )
    net′ = merge_series_lines(net)
    @test length(net′["line"]) == 2
    @test haskey(net′["bus"], "B")
    @test "NON_LINE_ON_BUS" in _log_codes(net′)

    # A switch collapse redirects the winding's bus from B to A.
    net2 = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(), "B" => _bus(), "D" => _bus()),
        "switch"         => Dict("sw" => _switch("A", "B"; open=false)),
        "voltage_source" => Dict("vs" => _vsource("A")),
        "transformer"    => Dict("n_winding" => Dict("t1" => _nwinding(["B", "D"]))),
    )
    net2′ = collapse_closed_switches(net2)
    @test !haskey(net2′["bus"], "B")
    @test net2′["transformer"]["n_winding"]["t1"]["windings"][1]["bus"] == "A"
end

# ── Terminal-map correctness on merge / collapse (#276) ─────────────────────────
# Terminal maps are positional. A series merge or switch collapse that ignores
# their ORDER/CONTENT (only their arity/set) silently turns a phase transposition
# or a partial connection into a straight-through identity, corrupting topology.

@testset "merge_series_lines — permuted terminal map at shared bus blocked (#276)" begin
    # l1 and l2 meet at B with a phase transposition (["1","2","n"] vs
    # ["2","1","n"]) — same set, different order. The linecode path used to
    # compare only Set(...) and would merge; a single line cannot carry the swap.
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(terminals=["1","2","n"]),
                           "B" => _bus(terminals=["1","2","n"]),
                           "C" => _bus(terminals=["1","2","n"])),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"; tmap=["1","2","n"]),
            "l2" => Dict("bus_from" => "B", "bus_to" => "C",
                         "terminal_map_from" => ["2","1","n"],   # permuted at B
                         "terminal_map_to"   => ["1","2","n"],
                         "linecode" => "lc1", "length" => 100.0)),
        "load"     => Dict("ld" => _load("C")),
    )
    net′ = merge_series_lines(net)
    @test length(net′["line"]) == 2                 # not merged
    @test haskey(net′["bus"], "B")
    @test "TERMINAL_MISMATCH" in _log_codes(net′)
end

@testset "collapse_closed_switches — cross-phase switch not collapsed (#276)" begin
    # The switch joins A.1↔B.2 and A.2↔B.1 (a transposition). Fusing by terminal
    # name would wrongly identify A.1 with B.1. Same arity, so the old arity-only
    # gate let it through.
    net = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(terminals=["1","2","n"]),
                                 "B" => _bus(terminals=["1","2","n"])),
        "switch"         => Dict("sw" => Dict("bus_from" => "A", "bus_to" => "B",
                             "open_switch" => false,
                             "terminal_map_from" => ["1","2","n"],
                             "terminal_map_to"   => ["2","1","n"])),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = collapse_closed_switches(net)
    @test haskey(net′["bus"], "B")                  # not collapsed
    @test haskey(net′["switch"], "sw")
    @test "MERGE_CONFLICT_TERMINALS" in _log_codes(net′)
end

@testset "collapse_closed_switches — partial switch over a shared terminal blocked (#276)" begin
    # Both buses carry phase "2", but the switch connects only "1" and "n".
    # A name-union collapse would fuse A.2 with B.2 though the switch never
    # joined them.
    net = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(terminals=["1","2","n"]),
                                 "B" => _bus(terminals=["1","2","n"])),
        "switch"         => Dict("sw" => Dict("bus_from" => "A", "bus_to" => "B",
                             "open_switch" => false,
                             "terminal_map_from" => ["1","n"],
                             "terminal_map_to"   => ["1","n"])),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = collapse_closed_switches(net)
    @test haskey(net′["bus"], "B")                  # not collapsed
    @test "MERGE_CONFLICT_TERMINALS" in _log_codes(net′)

    # Positive control: an extra terminal on ONE side only (B has "2", A does
    # not) is harmless — the switch still collapses and "2" is carried across.
    net2 = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(terminals=["1","n"]),
                                 "B" => _bus(terminals=["1","2","n"])),
        "switch"         => Dict("sw" => _switch("A", "B"; open=false, tmap=["1","n"])),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net2′ = collapse_closed_switches(net2)
    @test !haskey(net2′["bus"], "B")                # collapsed
    @test "2" in net2′["bus"]["A"]["terminal_names"]
end

# ── Rating / bound preservation on merge & collapse (#277) ──────────────────────

@testset "merge_series_lines — trailing (neutral) rating preserved (#277)" begin
    # One segment rates phases+neutral (4 entries), the other phases only (3).
    # Truncating to the shorter vector dropped the neutral limit; the merge must
    # keep every conductor's rating (tighter where both rate it).
    net = Dict{String,Any}(
        "bus"      => Dict("A" => _bus(terminals=["1","2","3","n"]),
                           "B" => _bus(terminals=["1","2","3","n"]),
                           "C" => _bus(terminals=["1","2","3","n"])),
        "linecode" => _lc("lc1"),
        "line"     => Dict(
            "l1" => _line("A", "B"; tmap=["1","2","3","n"]),
            "l2" => _line("B", "C"; tmap=["1","2","3","n"])),
        "load"     => Dict("ld" => _load("C")),
    )
    net["line"]["l1"]["i_max"] = [100.0, 100.0, 100.0, 50.0]   # incl. neutral
    net["line"]["l2"]["i_max"] = [120.0, 120.0, 120.0]         # phases only
    l = only(values(merge_series_lines(net)["line"]))
    @test l["i_max"] == [100.0, 100.0, 100.0, 50.0]            # neutral survives
end

@testset "collapse_closed_switches — s_max drop flagged (#277)" begin
    net = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(), "B" => _bus()),
        "switch"         => Dict("sw" => _switch("A", "B"; open=false)),
        "load"           => Dict("ld" => _load("B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net["switch"]["sw"]["s_max"] = [5000.0, 5000.0]
    net′ = collapse_closed_switches(net)
    @test !haskey(net′["bus"], "B")                            # still collapsed
    entry = only(e for e in net′["_simplification_log"] if e["code"] == "SWITCH_LIMIT_DROPPED")
    @test entry["detail"]["s_max"] == [5000.0, 5000.0]
end

@testset "collapse_closed_switches — scalar & vpn bounds combined, not dropped (#277)" begin
    net = Dict{String,Any}(
        "bus" => Dict(
            "A" => Dict("terminal_names" => ["1","n"], "vpn_max" => [250.0], "vneg_max" => 10.0,
                        "lvur_max" => 0.02),
            "B" => Dict("terminal_names" => ["1","n"], "vpn_max" => [245.0], "vneg_max" => 8.0,
                        "lvur_max" => 0.03, "pvur_max" => 0.01)),
        "switch" => Dict("sw" => _switch("A", "B"; open=false)),
    )
    A = collapse_closed_switches(net)["bus"]["A"]
    @test A["vpn_max"]  ≈ [245.0]   # min of 250, 245 (per-phase, name-aligned)
    @test A["vneg_max"] ≈ 8.0       # min of 10, 8 (absorbed bus's tighter scalar kept)
    @test A["lvur_max"] == 0.02     # min of 0.02, 0.03
    @test A["pvur_max"] == 0.01     # only the absorbed bus declared it
end

@testset "merge_series_lines — parallel pair not merged into self-loop (#277)" begin
    # l1 (A→B) and l2 (B→A) both connect A and B: their non-shared ends both
    # resolve to A, so a naive merge would fabricate a self-loop A→A.
    net = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(), "B" => _bus()),
        "linecode"       => _lc("lc1"),
        "line"           => Dict("l1" => _line("A", "B"), "l2" => _line("B", "A")),
        "load"           => Dict("ld" => _load("A")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = merge_series_lines(net)
    @test length(net′["line"]) == 2                            # not merged
    @test !any(l -> l["bus_from"] == l["bus_to"], values(net′["line"]))  # no self-loop
    @test "PARALLEL_LINES" in _log_codes(net′)
end

@testset "remove_dangling_lines — grounded leaf not pruned (#277)" begin
    net = Dict{String,Any}(
        "bus"            => Dict("A" => _bus(), "B" => _bus(grounded=["n"])),
        "linecode"       => _lc("lc1"),
        "line"           => Dict("l1" => _line("A", "B")),
        "voltage_source" => Dict("vs" => _vsource("A")),
    )
    net′ = remove_dangling_lines(net)
    @test haskey(net′["line"], "l1")                          # ground kept
    @test haskey(net′["bus"], "B")
    @test "GROUNDED_BUS" in _log_codes(net′)
end

# ── Scaling of the bus-elimination passes ─────────────────────────────────────
# A chain src — c1 — … — c(n-1) — tail of n equal segments with no devices on
# the interior buses. Series merging must leave one line whose length is the
# sum of the segments (n-1 merges); a grounded interior bus splits the chain
# and is logged once. Dangling-line removal must strip a bare stub completely.
# Allocation is compared on a doubled chain: the passes used to rebuild the
# whole connectivity after every edit (quadratic); now they update it in place.

const SIMPLIFY_DOUBLING_ALLOC_BOUND = 2.5   # linear doubling is 2.0; n log n heap work adds a little

function _simplify_chain(n; grounded_at=nothing, source=true)
    net = Dict{String,Any}("bus" => Dict{String,Any}(), "line" => Dict{String,Any}(),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 1e-3, "X_series_1_1" => 1e-3)),
        "voltage_source" => Dict{String,Any}(), "load" => Dict{String,Any}())
    names = vcat(["src"], ["c$k" for k in 1:n-1], ["tail"])
    for b in names
        net["bus"][b] = Dict{String,Any}("terminal_names" => ["1", "n"])
    end
    grounded_at === nothing || (net["bus"]["c$grounded_at"]["perfectly_grounded_terminals"] = ["n"])
    for k in 1:n
        net["line"]["s$k"] = Dict{String,Any}("bus_from" => names[k], "bus_to" => names[k+1],
            "linecode" => "lc", "length" => 10.0,
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
    end
    if source
        net["voltage_source"]["vs"] = Dict{String,Any}("bus" => "src", "terminal_map" => ["1", "n"])
        net["load"]["ld"] = Dict{String,Any}("bus" => "tail", "terminal_map" => ["1", "n"])
    end
    net
end

@testset "bus-elimination passes — long chains, conservation and scaling" begin
    n = 400
    merged = merge_series_lines(_simplify_chain(n))
    @test length(merged["line"]) == 1
    @test only(values(merged["line"]))["length"] == 10.0 * n
    @test sort!(collect(keys(merged["bus"]))) == ["src", "tail"]
    @test count(e -> e["code"] == "LINES_MERGED", merged["_simplification_log"]) == n - 1

    split = merge_series_lines(_simplify_chain(n; grounded_at=150))
    @test length(split["line"]) == 2
    @test sort!([l["length"] for l in values(split["line"])]) == [10.0 * 150, 10.0 * (n - 150)]
    @test count(e -> e["code"] == "GROUNDED_BUS", split["_simplification_log"]) == 1

    stub = remove_dangling_lines(_simplify_chain(n; source=false))
    @test isempty(stub["line"])
    @test length(stub["bus"]) == 1          # the last surviving end has no line left
    @test count(e -> e["code"] == "LINE_REMOVED", stub["_simplification_log"]) == n

    for f in (net -> merge_series_lines(net), net -> remove_dangling_lines(net))
        small = _simplify_chain(n; source=false); large = _simplify_chain(2n; source=false)
        f(small); f(large)                   # compile
        @test (@allocated f(large)) / (@allocated f(small)) <= SIMPLIFY_DOUBLING_ALLOC_BOUND
    end
end

# ── Ordered evaluation and high-degree buses ──────────────────────────────────

# Triangle a—m—c plus a direct a—c line whose inline resistance is not a
# number (parse_bmopf accepts it). When the walk reaches m first, the two good
# lines merge and the remaining a—c pair is parallel, so the bad matrix is
# never decoded. When it reaches an end bus first, decoding throws, as it
# always did. Bus names are picked so that both orders are exercised whatever
# the Dict's hash order is.
function _simplify_triangle(a, m, c)
    l(f, t) = Dict{String,Any}("bus_from" => f, "bus_to" => t, "length" => 10.0, "linecode" => "lc",
        "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])
    bad = Dict{String,Any}("bus_from" => a, "bus_to" => c, "length" => 10.0,
        "terminal_map_from" => ["1"], "terminal_map_to" => ["1"], "R_series_1_1" => "oops", "X_series_1_1" => 0.1)
    raw = Dict{String,Any}(
        "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => ["1"]) for b in (a, m, c)),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 1e-3, "X_series_1_1" => 1e-3)),
        "line" => Dict{String,Any}("good1" => l(a, m), "good2" => l(m, c), "bad" => bad))
    parse_bmopf(JSON3.write(raw); from_string=true)
end

@testset "merge_series_lines — candidates evaluated in walk order (malformed inline line)" begin
    names = [("x$k", "m$k", "y$k") for k in 1:50]
    nets = [_simplify_triangle(t...) for t in names]
    mid_first = findfirst(i -> first(keys(nets[i]["bus"])) == names[i][2], eachindex(nets))
    end_first = findfirst(i -> first(keys(nets[i]["bus"])) != names[i][2], eachindex(nets))
    @test mid_first !== nothing && end_first !== nothing
    merged = merge_series_lines(nets[mid_first])
    @test length(merged["line"]) == 2
    @test !haskey(merged["bus"], names[mid_first][2])
    @test any(e -> e["code"] == "PARALLEL_LINES", merged["_simplification_log"])
    @test only(e for e in merged["_simplification_log"] if e["code"] == "LINES_MERGED")["detail"]["new_length"] == 20.0
    @test_throws MethodError merge_series_lines(nets[end_first])
end

# A hub with many arms: stubs for dangling removal, hub—mid—end chains (a
# load on each end) for series merging. Each edit touches the hub, which used
# to cost a scan (and, for merging, a sort) of its whole incidence list.
const SIMPLIFY_HUB_ARMS = 16_000
const SIMPLIFY_HUB_SECONDS = 10.0   # measured ≈0.3 s; the per-edit hub scan took ≈57 s here

function _simplify_hub(K; series)
    bus = Dict{String,Any}("hub" => _bus())
    line = Dict{String,Any}(); load = Dict{String,Any}("lh" => _load("hub"))
    for k in 1:K
        if series
            bus["m$k"] = _bus(); bus["e$k"] = _bus()
            line["a$k"] = _line("hub", "m$k"; len=1.0); line["b$k"] = _line("m$k", "e$k"; len=2.0)
            load["le$k"] = _load("e$k")
        else
            bus["s$k"] = _bus(); line["a$k"] = _line("hub", "s$k"; len=1.0)
        end
    end
    Dict{String,Any}("bus" => bus, "line" => line, "load" => load, "linecode" => _lc("lc1"))
end

@testset "bus-elimination passes — high-degree hub" begin
    merge_series_lines(_simplify_hub(4; series=true)); remove_dangling_lines(_simplify_hub(4; series=false))
    t = @elapsed merged = merge_series_lines(_simplify_hub(SIMPLIFY_HUB_ARMS; series=true))
    @test length(merged["line"]) == SIMPLIFY_HUB_ARMS
    @test all(l -> l["length"] == 3.0 && "hub" in (l["bus_from"], l["bus_to"]), values(merged["line"]))
    @test t < SIMPLIFY_HUB_SECONDS
    pruned = remove_dangling_lines(_simplify_hub(SIMPLIFY_HUB_ARMS; series=false))
    @test isempty(pruned["line"]) && collect(keys(pruned["bus"])) == ["hub"]
end

# ── Switch passes at scale ────────────────────────────────────────────────────
# n closed identity switches in a chain b0 — b1 — … — bn collapse into b0 (n
# SWITCH_COLLAPSED entries); a line from the far end follows the redirects. n
# open switches from a hub to bare buses leave n isolated buses. Allocation on
# a doubled network is bounded: each collapse used to rescan every switch and
# redirect by scanning the whole network.

const SIMPLIFY_SWITCH_DOUBLING_BOUND = 2.5

function _switch_chain(n; open=false)
    bus = Dict{String,Any}("b$k" => _bus() for k in 0:n)
    sw = Dict{String,Any}()
    for k in 1:n
        f, t = open ? ("b0", "b$k") : ("b$(k-1)", "b$k")
        sw["s$k"] = Dict{String,Any}("bus_from" => f, "bus_to" => t, "open_switch" => open,
            "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
    end
    line = open ? Dict{String,Any}() : Dict{String,Any}("tail" => _line("b$n", "far"))
    open || (bus["far"] = _bus())
    Dict{String,Any}("bus" => bus, "switch" => sw, "line" => line, "linecode" => _lc("lc1"),
        "load" => Dict{String,Any}("ld" => _load("b0")))
end

@testset "switch passes — long chains and stars, outcomes and scaling" begin
    n = 1000
    collapsed = collapse_closed_switches(_switch_chain(n))
    @test isempty(collapsed["switch"])
    @test sort!(collect(keys(collapsed["bus"]))) == ["b0", "far"]
    @test collapsed["line"]["tail"]["bus_from"] == "b0"
    @test count(e -> e["code"] == "SWITCH_COLLAPSED", collapsed["_simplification_log"]) == n

    opened = remove_open_switches(_switch_chain(n; open=true))
    @test isempty(opened["switch"]) && length(opened["bus"]) == n + 1
    @test count(e -> e["code"] == "ISOLATED_BUS", opened["_simplification_log"]) == n

    for (f, open) in ((collapse_closed_switches, false), (remove_open_switches, true))
        small = _switch_chain(n; open); large = _switch_chain(2n; open)
        f(small); f(large)
        @test (@allocated f(large)) / (@allocated f(small)) <= SIMPLIFY_SWITCH_DOUBLING_BOUND
    end
end

# ── Branches in parallel with a collapsed switch (#889) ───────────────────────
# An ideal closed switch holds the two ends of a parallel branch at equal
# voltage. `ybus_passive` of the ORIGINAL case fuses the switch terminals by
# union-find and stamps every element, so it is evidence independent of the
# collapse pass: on the surviving nodes the simplified case must give the same
# matrix.

# s —l1— m =sw= e, with the load at e. Two conductors, coupled linecode.
function _parallel_case(; lines=Dict{String,Any}(), switches=Dict{String,Any}(), linecode=Dict{String,Any}())
    lc = Dict{String,Any}(
        "R_series_1_1" => 0.5e-3, "X_series_1_1" => 0.3e-3, "R_series_2_2" => 0.6e-3, "X_series_2_2" => 0.4e-3,
        "R_series_1_2" => 0.05e-3, "X_series_1_2" => 0.1e-3, "R_series_2_1" => 0.05e-3, "X_series_2_1" => 0.1e-3)
    Dict{String,Any}(
        "bus" => Dict{String,Any}("s" => _bus(; grounded=["n"]), "m" => _bus(), "e" => _bus()),
        "linecode" => Dict{String,Any}("lc1" => lc, "lcp" => merge(lc, linecode)),
        "line" => merge(Dict{String,Any}("l1" => _line("s", "m"; len=10.0)), lines),
        "switch" => merge(Dict{String,Any}("sw" => _switch("m", "e")), switches),
        "voltage_source" => Dict{String,Any}("vs" => _vsource("s")),
        "load" => Dict{String,Any}("ld" => _load("e")))
end

# Admittance matrix over the simplified case's nodes, read from each case.
function _same_ybus(orig, red)
    y0 = ybus_passive(orig); y1 = ybus_passive(red)
    i0 = [y0.index[nd] for nd in y1.nodes]
    length(y0.nodes) == length(y1.nodes) && isapprox(Matrix(y0.Y)[i0, i0], Matrix(y1.Y); rtol=RTOL_IDENTITY)
end

_entries(net, code) = [e for e in net["_simplification_log"] if e["code"] == code]
_self_loops(net) = sort!([(string(f.component_type), string(f.component_id))
                          for f in analyze(net).findings if f.code == "E.CONN.SELF_LOOP"])

@testset "collapse_closed_switches — parallel series-only line removed and logged (#889)" begin
    for f in (collapse_closed_switches, simplify_network), (a, b) in (("m", "e"), ("e", "m"))
        net = _parallel_case(lines=Dict{String,Any}("l2" => merge(_line(a, b), Dict{String,Any}("i_max" => [100.0, 80.0]))))
        red = f(net)
        @test collect(keys(red["line"])) == ["l1"]
        @test isempty(red["switch"])
        e = only(_entries(red, "PARALLEL_BRANCH_REMOVED"))
        @test (e["element_type"], e["element_id"], e["severity"]) == ("line", "l2", "info")
        @test e["detail"]["collapsed_switch"] == "sw"
        @test e["detail"]["dropped_limits"] == Dict("i_max" => [100.0, 80.0])
        @test !haskey(e["detail"], "shunt_id")
        @test isempty(get(red, "shunt", Dict()))
        @test isempty(_self_loops(red))
        @test _same_ybus(net, red)
        @test haskey(net["line"], "l2")
    end
end

@testset "collapse_closed_switches — parallel line's π-shunt kept as a bus shunt (#889)" begin
    shunt = Dict{String,Any}("G_from_1_1" => 1e-6, "B_from_1_1" => 3e-6, "B_from_2_2" => 2e-6,
        "B_from_1_2" => -1e-6, "B_from_2_1" => -1e-6, "B_to_1_1" => 5e-6, "i_max" => [100.0, 100.0])
    # Per-meter shunts from the linecode, the same with `length` absent (1 m),
    # and absolute shunts declared inline.
    unlengthed = delete!(_line("m", "e"; lc="lcp"), "length")
    inline = merge(_line("m", "e"), Dict{String,Any}("R_series_1_1" => 0.1, "R_series_2_2" => 0.1,
        "X_series_1_1" => 0.1, "X_series_2_2" => 0.1, "B_from_1_1" => 1e-4, "B_to_2_2" => 2e-4))
    for (l2, sev) in ((_line("m", "e"; lc="lcp", len=50.0), "warning"), (unlengthed, "warning"), (inline, "info"))
        net = _parallel_case(lines=Dict{String,Any}("l2" => l2), linecode=shunt)
        net["shunt"] = Dict{String,Any}("l2_shunt" => Dict{String,Any}("bus" => "e", "terminal_map" => ["1", "n"],
            "G_1_1" => 1e-3, "B_1_1" => 0.0))
        for f in (collapse_closed_switches, simplify_network)
            red = f(net)
            e = only(_entries(red, "PARALLEL_BRANCH_REMOVED"))
            @test e["severity"] == sev                  # charging current makes a rating bindable
            sid = e["detail"]["shunt_id"]
            @test sid != "l2_shunt" && red["shunt"]["l2_shunt"]["G_1_1"] == 1e-3   # no clash
            @test red["shunt"][sid]["bus"] == "m"
            # By hand, for the 50 m line: (3 + 5) µS/m of B on conductor 1.
            get(l2, "length", 0.0) == 50.0 && l2["linecode"] == "lcp" &&
                @test red["shunt"][sid]["B_1_1"] ≈ 8e-6 * 50.0 rtol=RTOL_IDENTITY
            @test _same_ybus(net, red)
            without = deepcopy(red); delete!(without["shunt"], sid)
            @test !_same_ybus(net, without)             # the comparison sees the shunt
            @test isempty(_self_loops(red))
        end
    end
end

@testset "collapse_closed_switches — kept shunt follows later collapses (#889)" begin
    # x =sa= y, b =sb= c, a =sc= b, a —up— x, and a shunted tie b — c. The shunt
    # lands on b, which another collapse absorbs. The walk order follows the
    # Dict's hash order, so every assignment of switch names is tried.
    ends = [("x", "y"), ("b", "c"), ("a", "b")]
    for p in ([1,2,3], [1,3,2], [2,1,3], [2,3,1], [3,1,2], [3,2,1])
        net = _parallel_case(linecode=Dict{String,Any}("B_from_1_1" => 3e-6, "B_to_1_1" => 5e-6))
        net["bus"] = Dict{String,Any}(b => _bus() for b in ("a", "b", "c", "x", "y"))
        net["line"] = Dict{String,Any}("up" => _line("a", "x"), "tie" => _line("b", "c"; lc="lcp"))
        net["switch"] = Dict{String,Any}("s$k" => _switch(ends[p[k]]...) for k in 1:3)
        net["voltage_source"]["vs"]["bus"] = "x"; net["load"]["ld"]["bus"] = "c"
        red = collapse_closed_switches(net)
        @test isempty(red["switch"])
        @test only(values(red["shunt"]))["bus"] in keys(red["bus"])
        @test _same_ybus(net, red)
    end
end

@testset "collapse_closed_switches — parallel transformer blocks the collapse (#889)" begin
    two_bus = Dict{String,Any}("bus_from" => "m", "bus_to" => "e",
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"])
    cases = [(st, st in BMOPFTools.WINDING_LIST_SUBTYPES ? _nwinding(["m", "e"]) : deepcopy(two_bus))
             for st in BMOPFTools.TRANSFORMER_SUBTYPES]
    push!(cases, ("n_winding", _nwinding(["s", "e", "m"])))
    for (subtype, unit) in cases
        # A line also in parallel must stay when the collapse is blocked.
        net = _parallel_case(lines=Dict{String,Any}("l2" => _line("m", "e")))
        net["transformer"] = Dict{String,Any}(subtype => Dict{String,Any}("t" => unit))
        for f in (collapse_closed_switches, simplify_network)
            red = f(net)
            @test haskey(red["switch"], "sw") && haskey(red["line"], "l2")
            @test Set(keys(red["bus"])) == Set(["s", "m", "e"])
            @test red["transformer"] == net["transformer"]
            e = only(_entries(red, "MERGE_CONFLICT_PARALLEL"))
            @test (e["severity"], e["element_id"]) == ("warning", "sw")
            @test e["detail"]["parallel"] == [Dict("element_type" => "transformer",
                "element_id" => "t", "reason" => "transformer")]
            @test isempty(_entries(red, "SWITCH_COLLAPSED"))
        end
    end
end

@testset "collapse_closed_switches — transformer across a chain of switches (#889)" begin
    # m =sw= e =sw2= f with a transformer m—f: either switch may go, not both.
    net = _parallel_case(switches=Dict{String,Any}("sw2" => _switch("e", "f")))
    net["bus"]["f"] = _bus()
    net["transformer"] = Dict{String,Any}("n_winding" => Dict{String,Any}("t" => _nwinding(["m", "f"])))
    red = collapse_closed_switches(net)
    @test length(red["switch"]) == 1
    @test length(_entries(red, "SWITCH_COLLAPSED")) == 1
    @test length(_entries(red, "MERGE_CONFLICT_PARALLEL")) == 1
    @test allunique(w["bus"] for w in red["transformer"]["n_winding"]["t"]["windings"])
end

@testset "collapse_closed_switches — parallel switches (#889)" begin
    rated = merge(_switch("e", "m"), Dict{String,Any}("i_max" => [50.0, 50.0]))
    for (other, sev, open) in ((_switch("m", "e"), "info", false), (_switch("m", "e"; tmap=["1"]), "info", false),
                               (_switch("m", "e"; open=true), "info", true))
        net = _parallel_case(switches=Dict{String,Any}("sw2" => other))
        red = collapse_closed_switches(net)
        @test isempty(red["switch"])
        @test length(_entries(red, "SWITCH_COLLAPSED")) == 1
        e = only(_entries(red, "PARALLEL_BRANCH_REMOVED"))
        @test (e["element_type"], e["severity"], e["detail"]["open_switch"]) == ("switch", sev, open)
        @test isempty(_self_loops(red))
        @test _same_ybus(net, red)
    end
    # Both rated, so whichever goes first the other's limit is reported too.
    net = _parallel_case(switches=Dict{String,Any}("sw2" => rated))
    net["switch"]["sw"]["i_max"] = [60.0, 60.0]
    red = collapse_closed_switches(net)
    e = only(_entries(red, "PARALLEL_BRANCH_REMOVED"))
    @test e["severity"] == "warning"
    @test e["detail"]["dropped_limits"] == Dict("i_max" => net["switch"][e["element_id"]]["i_max"])
    @test length(_entries(red, "SWITCH_LIMIT_DROPPED")) == 1
end

@testset "collapse_closed_switches — cross-phase or invalid parallel branch blocks (#889)" begin
    crossed = merge(_line("m", "e"), Dict{String,Any}("terminal_map_to" => ["n", "1"]))
    crossed_sw = merge(_switch("m", "e"), Dict{String,Any}("terminal_map_to" => ["n", "1"]))
    for (case, id, reason) in (
            (_parallel_case(lines=Dict{String,Any}("l2" => crossed)), "l2", "terminal_map"),
            (_parallel_case(lines=Dict{String,Any}("l2" => _line("m", "e"; len=-1.0))), "l2", "length"),
            (_parallel_case(lines=Dict{String,Any}("l2" => _line("m", "e"; len="10"))), "l2", "length"),
            (_parallel_case(switches=Dict{String,Any}("sw2" => crossed_sw)), "sw2", "terminal_map"))
        red = collapse_closed_switches(case)
        @test haskey(red["switch"], "sw") && haskey(red["bus"], "e")
        e = only(_entries(red, "MERGE_CONFLICT_PARALLEL"))
        @test only(e["detail"]["parallel"])["element_id"] == id
        @test only(e["detail"]["parallel"])["reason"] == reason
        @test red["line"] == case["line"] && red["switch"] == case["switch"]
    end
end

@testset "collapse_closed_switches — line angle window that excludes zero is a warning (#889)" begin
    for (window, sev) in ((Dict{String,Any}("va_diff_min" => -0.1, "va_diff_max" => 0.1), "info"),
                          (Dict{String,Any}("va_diff_min" => 0.05), "warning"))
        red = collapse_closed_switches(_parallel_case(lines=Dict{String,Any}("l2" => merge(_line("m", "e"), window))))
        e = only(_entries(red, "PARALLEL_BRANCH_REMOVED"))
        @test e["severity"] == sev && e["detail"]["dropped_limits"] == window
    end
end

@testset "simplification creates no self-loop (#889)" begin
    # Fixtures of this file, and every small network under test/data, each as
    # given and with a closed switch bridging every line and transformer.
    nets = Any[_parallel_case(), _switch_chain(5), _simplify_chain(5), _simplify_hub(3; series=true)]
    data = joinpath(@__DIR__, "data")
    for (root, _, files) in walkdir(data), file in files
        path = joinpath(root, file)
        endswith(file, ".json") && filesize(path) < 200_000 || continue
        net = try parse_bmopf(path) catch; continue end
        haskey(net, "bus") && haskey(net, "voltage_source") && push!(nets, net)
    end
    @test length(nets) > 10
    function bridged(net)
        out = deepcopy(net); sw = get!(out, "switch", Dict{String,Any}())
        branches = Any[l for l in values(get(out, "line", Dict()))]
        for sub in values(get(out, "transformer", Dict())), t in values(sub)
            t isa AbstractDict && haskey(t, "bus_from") && push!(branches, t)
        end
        for (k, b) in enumerate(branches)
            terms(e) = out["bus"][b[e]]["terminal_names"]
            all(e -> haskey(out["bus"], get(b, e, "")), ("bus_from", "bus_to")) || continue
            shared = intersect(terms("bus_from"), terms("bus_to"))
            b["bus_from"] == b["bus_to"] || isempty(shared) ||
                (sw["bridge$k"] = _switch(b["bus_from"], b["bus_to"]; tmap=shared))
        end
        out
    end
    function ends(net)
        out = Set{Tuple{String,String}}()
        for c in ("line", "switch"), (id, e) in get(net, c, Dict())
            e["bus_from"] == e["bus_to"] && push!(out, (c, id))
        end
        for (st, sub) in get(net, "transformer", Dict()), (id, t) in sub
            t isa AbstractDict || continue
            bs = haskey(t, "windings") ? [w["bus"] for w in t["windings"]] : [t["bus_from"], t["bus_to"]]
            allunique(bs) || push!(out, (st, id))
        end
        out
    end
    removed = blocked = 0
    for net in nets, case in (net, bridged(net)), f in (collapse_closed_switches, simplify_network)
        red = f(case)
        @test issubset(ends(red), ends(case))
        @test issubset(_self_loops(red), _self_loops(case))
        @test all(sh -> haskey(red["bus"], sh["bus"]), values(get(red, "shunt", Dict())))
        removed += length(_entries(red, "PARALLEL_BRANCH_REMOVED"))
        blocked += length(_entries(red, "MERGE_CONFLICT_PARALLEL"))
    end
    @test removed > 0 && blocked > 0        # the bridged cases exercise both outcomes
end
