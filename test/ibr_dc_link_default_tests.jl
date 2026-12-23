using Test, BMOPFTools, JSON3

# The default net DC-link range of a `dc_link_coupled` IBR (augmentation), the
# Finding for a battery that its DC floor keeps from charging. Expected values
# come from hand arithmetic on the declared ratings. What the default lets the
# OPF do is in `ibr_dc_link_storage_opf_tests.jl`.

const _DCL_CODE = "W.DOM.IBR_DC_LINK_NO_CHARGE"

isdefined(@__MODULE__, :_dcl_augment) || include("ibr_dc_link_fixture.jl")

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

    # Only a battery gets a negative floor. A coil needs p_min < 0 just to pass
    # power to another phase, so it is no evidence of a store behind the link.
    for pm in ("GENERIC", "WIND"), extra in ((;), (; p_min=fill(-2000.0, 3)),
                                             (; p_max=fill(-1000.0, 3)), (; p_dc_max=-1.0))
        x, entry = _dcl_augment(; prime_mover=pm, extra...)
        @test x["p_dc_min"] == 0.0
        @test entry("p_dc_min").rule == "ibr_dc_link_balance"
        @test entry("p_dc_min").confidence === :standard
    end
    x, _ = _dcl_augment(prime_mover="GENERIC", p_min=fill(-2000.0, 3), p_dc_min=-6000.0)
    @test x["p_dc_min"] == -6000.0

    # p_avail is a PV field: a battery's range may use it, as an estimate.
    x, entry = _dcl_augment(prime_mover="BATTERY", p_avail=6000.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (-6000.0, 6000.0)
    @test entry("p_dc_max").confidence === :heuristic
    _, entry = _dcl_augment(prime_mover="BATTERY")
    @test entry("p_dc_max").confidence === :standard

    # An assumed p_min of zero leaves an assumed floor.
    x, entry = _dcl_augment(prime_mover="BATTERY", p_avail=0.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 0.0)
    @test entry("p_dc_min").confidence === :heuristic

    # One coil: a scalar p_max reads as a one-entry vector.
    for p_max in (3000.0, [3000.0])
        x, entry = _dcl_augment(prime_mover="BATTERY", topology="SINGLE_PHASE",
            terminal_map=["a", "n"], s_max=[5000.0], p_max=p_max)
        @test (x["p_dc_min"], x["p_dc_max"]) == (-3000.0, 3000.0)
        @test entry("p_dc_min").confidence === :heuristic
    end
    # On three coils a scalar is malformed and supports no range.
    x, _ = _dcl_augment(prime_mover="BATTERY", p_max=6000.0)
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 0.0)
    # Three legs and no neutral in the map (earth return) are still three coils.
    for (pm, lo) in (("BATTERY", -6000.0), ("GENERIC", 0.0))
        x, _ = _dcl_augment(prime_mover=pm, terminal_map=["a", "b", "c"],
            p_min=fill(-2000.0, 3), p_max=fill(2000.0, 3))
        @test (x["p_dc_min"], x["p_dc_max"]) == (lo, 6000.0)
    end
    # A p_min that is not a number, or a scalar on three coils, is no limit.
    for p_min in ([NaN, -1.0, -1.0], -1000.0)
        x, entry = _dcl_augment(prime_mover="BATTERY", p_min=p_min)
        @test x["p_dc_min"] == 0.0
        @test entry("p_dc_min").confidence === :heuristic
    end
    # The OPF reads an empty p_min as none, so the charge limit is assumed.
    x, entry = _dcl_augment(prime_mover="BATTERY", p_min=Float64[])
    @test x["p_dc_min"] == -15000.0
    @test entry("p_dc_min").rule == "BATTERY_symmetric_charge"
    # A rating vector that is too short supports no range in either direction.
    x, _ = _dcl_augment(prime_mover="BATTERY", s_max=[5000.0])
    @test (x["p_dc_min"], x["p_dc_max"]) == (0.0, 0.0)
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
    BMOPFTools._apply_dc_link_bounds!(inv, "x", entries, false, 3, false)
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
    # The OPF reads an absent floor as zero.
    f = only(hits(prime_mover="BATTERY", p_min=charge))
    @test f.severity == BMOPFTools.WARNING && f.component_id == "x"
    @test f.detail["p_min"] == charge
    @test collect(JSON3.read(JSON3.write(f.detail))["p_min"]) == charge
    # An absent or empty p_min leaves the coils free to absorb.
    @test isempty(only(hits(prime_mover="BATTERY")).detail["p_min"])
    @test length(hits(prime_mover="BATTERY", p_min=Float64[])) == 1
    # Boundary: the coils' limits must allow net absorption.
    @test isempty(hits(prime_mover="BATTERY", p_min=zeros(3)))
    @test isempty(hits(prime_mover="BATTERY", p_min=[-1000.0, 1000.0, 0.0]))
    @test length(hits(prime_mover="BATTERY", p_min=[-1.0, 0.0, 0.0])) == 1
    # A declared floor states the intent, whether it is a pure phase balancer
    # or a battery that may discharge but not charge.
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, p_dc_min=0.0, p_dc_max=0.0))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, p_dc_min=0.0))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, p_dc_min=-1.0))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, p_dc_min=true))  # malformed: a schema matter
    # A declared ceiling says nothing about charging.
    @test length(hits(prime_mover="BATTERY", p_min=charge, p_dc_max=0.0)) == 1
    @test isempty(hits(prime_mover="STATCOM", p_min=charge))
    @test isempty(hits(prime_mover="GENERIC", p_min=charge))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, dc_link_coupled=false))
    @test isempty(hits(prime_mover="BATTERY", p_min=charge, dc_bus="d"))
    # Augmentation leaves no such battery behind.
    _, _, net, _ = _dcl_augment(prime_mover="BATTERY")
    fs = Finding[]
    BMOPFTools.domain_rules_check(net, fs)
    @test !any(f -> f.code == _DCL_CODE, fs)
end
