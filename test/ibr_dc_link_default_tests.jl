using Test, BMOPFTools, JSON3

# The default net DC-link range of a `dc_link_coupled` IBR (augmentation), the
# Finding for a battery that its DC floor keeps from charging, and what the
# default lets the OPF do.
#
# Expected values come from hand arithmetic on the declared ratings. The solves
# use one bus whose voltage the source fixes, with no branch, so the source's
# power is the load minus the battery's injection and the optimum follows from
# the prices and the limits.

isdefined(@__MODULE__, :SOLVER_TIGHT) || include("tolerances.jl")

const _DCL_CODE = "W.DOM.IBR_DC_LINK_NO_CHARGE"

# A 1 kW per phase load and a four-leg IBR at the source bus; `price` is the
# energy price per period, in currency/kWh.
function _dcl_net(; price=[1.0], drop=String[], fields...)
    ibr = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b", "c", "n"],
        "topology" => "FOUR_LEG", "s_max" => fill(5000.0, 3),
        "dc_link_coupled" => true, "cost" => zeros(3))
    for (k, v) in fields
        ibr[string(k)] = v
    end
    foreach(k -> delete!(ibr, k), drop)
    Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}(
            "terminal_names" => ["a", "b", "c", "n"],
            "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2π / 3, 2π / 3], "cost" => ones(3),
            "time_series" => Dict{String,Any}("cost" => "price"))),
        "load" => Dict{String,Any}("l" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_nom" => fill(1000.0, 3), "q_nom" => zeros(3))),
        "ibr" => Dict{String,Any}("x" => ibr),
        "time_series" => Dict{String,Any}("price" => Dict{String,Any}("values" => price)))
end

function _dcl_augment(; kwargs...)
    net, manifest = augment_case(_dcl_net(; kwargs...))
    entry(f) = (es = filter(e -> e.component_type === :ibr && e.field == f, manifest.entries);
                isempty(es) ? nothing : only(es))
    return net["ibr"]["x"], entry, net, manifest
end

@testset "DC-link default — range per prime mover" begin
    # Three 5 kVA legs: ±15 kW for a battery without further data.
    x, entry = _dcl_augment(prime_mover="BATTERY")
    @test x["p_min"] == fill(-5000.0, 3)
    @test (x["p_dc_min"], x["p_dc_max"]) == (-15000.0, 15000.0)
    @test entry("p_dc_min").rule == "ibr_dc_link_sum_p_min"
    @test entry("p_dc_min").confidence === :heuristic      # p_min was assumed

    # A declared charge limit is the bound, and makes it more than an estimate.
    x, entry = _dcl_augment(prime_mover="BATTERY", p_min=[-1000.0, -2000.0, -3000.0])
    @test (x["p_dc_min"], x["p_dc_max"]) == (-6000.0, 15000.0)
    @test entry("p_dc_min").confidence === :standard

    # A battery declared unable to charge stays so.
    x, _ = _dcl_augment(prime_mover="BATTERY", p_min=zeros(3))
    @test x["p_dc_min"] == 0.0

    # PV keeps a zero floor, with p_avail or the sum of p_max above it.
    x, entry = _dcl_augment(prime_mover="PV", p_avail=9000.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 9000.0)
    @test entry("p_dc_min").rule == "ibr_dc_link_balance"
    @test entry("p_dc_min").confidence === :standard
    x, _ = _dcl_augment(prime_mover="PV")
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 15000.0)

    for pm in ("STATCOM", "DSTATCOM")
        x, entry = _dcl_augment(prime_mover=pm)
        @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 0.0)
        @test entry("p_dc_min").rule == "STATCOM_dc_link_balance"
        @test entry("p_dc_min").confidence === :standard
    end

    # GENERIC says nothing about its source: a declared absorption limit
    # counts, and without one the floor is a zero assumption.
    x, entry = _dcl_augment(prime_mover="GENERIC")
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 15000.0)
    @test entry("p_dc_min").confidence === :heuristic
    x, _ = _dcl_augment(prime_mover="GENERIC", p_min=fill(-2000.0, 3))
    @test x["p_dc_min"] == -6000.0
    # A device that can only absorb gets a nonempty range from its rating.
    x, entry = _dcl_augment(prime_mover="GENERIC", p_max=fill(-1000.0, 3))
    @test (x["p_dc_min"], x["p_dc_max"]) == (-15000.0, -3000.0)
    @test entry("p_dc_min").rule == "ibr_dc_link_sum_s_max"
    @test entry("p_dc_min").confidence === :heuristic
end

@testset "DC-link default — what augmentation leaves alone" begin
    # Declared bounds, together or one at a time.
    x, entry = _dcl_augment(prime_mover="BATTERY", p_dc_min=0.0, p_dc_max=4000.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 4000.0)
    @test entry("p_dc_min") === nothing && entry("p_dc_max") === nothing
    x, entry = _dcl_augment(prime_mover="BATTERY", p_dc_min=-2500.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (-2500.0, 15000.0)
    @test entry("p_dc_min") === nothing
    x, _ = _dcl_augment(prime_mover="BATTERY", p_dc_max=4000.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (-15000.0, 4000.0)

    # Separate legs, or a shared DC bus: no private DC range at all.
    x, _ = _dcl_augment(prime_mover="BATTERY", drop=["dc_link_coupled"])
    @test x["p_min"] == fill(-5000.0, 3)
    @test !haskey(x, "p_dc_min") && !haskey(x, "p_dc_max")
    inv = _dcl_net(prime_mover="BATTERY", dc_bus="d")["ibr"]["x"]
    entries = BMOPFTools.TransformEntry[]
    BMOPFTools._apply_dc_link_bounds!(inv, "x", entries, false, false)
    @test isempty(entries) && !haskey(inv, "p_dc_min")
end

@testset "DC-link default — manifest serialization" begin
    _, _, _, manifest = _dcl_augment(prime_mover="BATTERY")
    d = JSON3.read(JSON3.write(manifest_to_dict(manifest)))
    e = only(filter(e -> e["field"] == "p_dc_min", collect(d["entries"])))
    @test e["component_type"] == "ibr" && e["component_id"] == "x"
    @test e["old_value"] === nothing && e["new_value"] == -15000.0
    @test e["rule"] == "ibr_dc_link_sum_p_min" && e["confidence"] == "heuristic"
end

@testset "$_DCL_CODE" begin
    function hits(; kwargs...)
        fs = Finding[]
        BMOPFTools.domain_rules_check(_dcl_net(; kwargs...), fs)
        filter(f -> f.code == _DCL_CODE, fs)
    end
    charge = fill(-5000.0, 3)
    f = only(hits(prime_mover="BATTERY", p_min=charge, p_dc_min=0.0))
    @test f.severity == BMOPFTools.WARNING && f.component_id == "x"
    @test f.detail["p_min"] == charge && f.detail["p_dc_min"] == 0.0
    @test f.detail["p_dc_min_declared"] === true
    @test JSON3.read(JSON3.write(f.detail))["p_dc_min"] == 0.0
    # The OPF reads an absent floor as zero.
    @test only(hits(prime_mover="BATTERY", p_min=charge)).detail["p_dc_min_declared"] === false
    # Boundary: the least negative floor allows charging.
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, p_dc_min=-1.0))
    @test isempty(hits(prime_mover="BATTERY", p_min=zeros(3), p_dc_min=0.0))
    @test isempty(hits(prime_mover="BATTERY", p_dc_min=0.0))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, p_dc_min="0"))  # malformed: a schema matter
    @test isempty(hits(prime_mover="STATCOM", p_min=charge, p_dc_min=0.0))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, dc_link_coupled=false))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, dc_bus="d"))
    # Augmentation leaves no such battery behind unless the case asked for it.
    _, _, net, _ = _dcl_augment(prime_mover="BATTERY")
    fs = Finding[]
    BMOPFTools.domain_rules_check(net, fs)
    @test !any(f -> f.code == _DCL_CODE, fs)
end
