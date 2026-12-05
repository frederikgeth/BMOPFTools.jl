using Test, BMOPFTools, JuMP, Ipopt

# Checks the equations stated on the staged inverter-based-resource pages
# (docs/src/spec/ibr/*.md) against solved points. Each case solves a small
# four-wire network with the engine, then evaluates the page's equations on the
# reported bus voltages, coil currents and line currents. The coil rules and the
# control functions are re-implemented here from the page text, independently of
# the engine's helpers.

const _IBR_TOL = ("tol" => 1e-11, "constr_viol_tol" => 1e-11,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)
# Cases with a voltage-dependent law carry a smooth hinge, whose rounding
# limits how far the solver can drive its convergence measure.
const _IBR_TOL_LAW = ("tol" => 1e-9, "constr_viol_tol" => 1e-9,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)
const _IBR_SOLVED = ("LOCALLY_SOLVED", "OPTIMAL")

# Source bus `s` (grounded neutral) -- 200 m four-wire line -- bus `l`, whose
# neutral floats: every current the device injects at `l` returns through the
# line, so the line's to-end currents are the device's terminal currents.
function _ibr_net(; magnitude=[240.0, 236.0, 244.0])
    terms = ["a", "b", "c", "n"]
    linecode = Dict{String,Any}()
    for i in 1:4, j in 1:4
        linecode["R_series_$(i)_$(j)"] = i == j ? 4e-4 : 1e-4
        linecode["X_series_$(i)_$(j)"] = i == j ? 3e-4 : 1e-4
    end
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => terms,
                                    "perfectly_grounded_terminals" => ["n"]),
            "l" => Dict{String,Any}("terminal_names" => terms)),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}(
            "bus" => "s", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => magnitude, "v_angle" => [0.02, -2.1, 2.08],
            "cost" => [1.0, 1.0, 1.0])),
        "linecode" => Dict{String,Any}("lc" => linecode),
        "line" => Dict{String,Any}("ln" => Dict{String,Any}(
            "bus_from" => "s", "bus_to" => "l", "length" => 200.0, "linecode" => "lc",
            "terminal_map_from" => terms, "terminal_map_to" => terms)),
        "ibr" => Dict{String,Any}())
end

_ibr(tm, topology; kw...) = merge(
    Dict{String,Any}("bus" => "l", "terminal_map" => tm, "topology" => topology,
                     "prime_mover" => "PV"),
    Dict{String,Any}(string(k) => v for (k, v) in kw))

_ibr_u(r, t) = t === nothing ? 0.0im : complex(r["bus"]["l"][t]["vr"], r["bus"]["l"][t]["vi"])
_ibr_j(r, id, t) = complex(r["ibr"][id][t]["cri"], r["ibr"][id][t]["cii"])
_ibr_s(r, id, t) = complex(r["ibr"][id][t]["pg"], r["ibr"][id][t]["qg"])
# Current entering the line at bus `l`: what the devices at `l` inject there.
_ibr_line(r, t) = complex(r["line"]["ln"][t]["cr_to"], r["line"]["ln"][t]["ci_to"])

# The coils of a device as the page defines them: (positive, reference) labels.
function _ibr_coils(topology, tm)
    topology == "SINGLE_PHASE" && return [(tm[1], tm[2])]
    topology == "THREE_LEG" && return [(tm[k], tm[mod1(k + 1, length(tm))]) for k in eachindex(tm)]
    neutral = "n" in tm ? "n" : nothing
    [(t, neutral) for t in tm if t != "n"]
end

# The control functions as the page defines them.
function _ibr_fvv(u, U, qabs, qinj)
    u <= U[1] && return qinj
    u <= U[2] && return qinj * (U[2] - u) / (U[2] - U[1])
    u <= U[3] && return 0.0
    u <= U[4] && return qabs * (u - U[3]) / (U[4] - U[3])
    qabs
end
function _ibr_fvw(u, U, plow, phigh)
    u <= U[1] && return phigh
    u <= U[2] && return phigh + (plow - phigh) * (u - U[1]) / (U[2] - U[1])
    plow
end

# The page's hinge form through the points (x, y), with max(0, z) replaced by
# the smooth hinge eps*log(1 + exp(z/eps)) the engine uses by default,
# eps = 2e-3 * mean breakpoint. `_ibr_hinge_gap` bounds its distance from the
# exact function: each hinge is off by at most eps*log(2).
function _ibr_hinge(u, x, y; smooth=true)
    eps = 2e-3 * sum(x) / length(x)
    slopes = [0.0; [(y[j+1] - y[j]) / (x[j+1] - x[j]) for j in 1:length(x)-1]; 0.0]
    hinge(z) = smooth ? max(z, 0.0) + eps * log1p(exp(-abs(z) / eps)) : max(z, 0.0)
    y[1] + sum((slopes[j+1] - slopes[j]) * hinge(u - x[j]) for j in eachindex(x))
end
function _ibr_hinge_gap(x, y)
    slopes = [0.0; [(y[j+1] - y[j]) / (x[j+1] - x[j]) for j in 1:length(x)-1]; 0.0]
    2e-3 * sum(x) / length(x) * log(2) * sum(abs(slopes[j+1] - slopes[j]) for j in eachindex(x))
end

function _ibr_monitored(r, tm, quantity)
    phases = [t for t in tm if t != "n"]
    [quantity == :PG ? abs(_ibr_u(r, t)) :
     quantity == :PN ? abs(_ibr_u(r, t) - _ibr_u(r, "n")) :
     abs(_ibr_u(r, t) - _ibr_u(r, phases[mod1(k + 1, length(phases))]))
     for (k, t) in enumerate(phases)]
end

_ibr_options(net) = any(p -> haskey(p, "volt_var") || haskey(p, "volt_watt"),
    values(get(net, "control_profile", Dict()))) ? _IBR_TOL_LAW : _IBR_TOL
_ibr_pf(net) = solve_pf(net; per_unit=false, solver_options=_ibr_options(net))
_ibr_opf(net) = solve_opf(net; per_unit=false, solver_options=_ibr_options(net))

@testset "Staged IBR spec: current-voltage equations" begin
    @testset "coil voltage, coil power and terminal currents" begin
        cases = (
            ("SINGLE_PHASE", ["a", "n"]), ("SINGLE_PHASE", ["a", "b"]),
            ("THREE_LEG", ["a", "b", "c"]),
            ("FOUR_LEG", ["a", "b", "c", "n"]), ("FOUR_LEG", ["a", "b", "c"]))
        for (topology, tm) in cases
            coils = _ibr_coils(topology, tm)
            n = length(coils)
            p = [3000.0, 1000.0, 2000.0][1:n]; q = [500.0, -200.0, 300.0][1:n]
            net = _ibr_net()
            net["ibr"]["pv"] = _ibr(tm, topology; s_max=fill(6000.0, n),
                p_min=p, p_max=p, q_min=q, q_max=q)
            r = _ibr_pf(net)
            @test r["termination_status"] in _IBR_SOLVED
            J = [_ibr_j(r, "pv", pos) for (pos, _) in coils]
            V = [_ibr_u(r, pos) - _ibr_u(r, ref) for (pos, ref) in coils]
            S = V .* conj.(J)
            for k in 1:n
                @test S[k] ≈ complex(p[k], q[k]) atol=1e-6          # coil power
                @test _ibr_s(r, "pv", coils[k][1]) ≈ S[k] atol=1e-6
            end
            # Terminal currents: coil currents leaving, less those returning.
            terminal = Dict(t => 0.0im for t in ["a", "b", "c", "n"])
            for (k, (pos, ref)) in enumerate(coils)
                terminal[pos] += J[k]
                ref === nothing || (terminal[ref] -= J[k])
            end
            for t in ["a", "b", "c", "n"]
                @test _ibr_line(r, t) ≈ terminal[t] atol=1e-7
            end
            earth_return = topology == "FOUR_LEG" && !("n" in tm)
            @test (abs(sum(values(terminal))) < 1e-7) == !earth_return
            earth_return && @test abs(_ibr_line(r, "n")) < 1e-9
            # Power delivered at the terminals equals the sum of the coil powers.
            @test sum(_ibr_u(r, t) * conj(terminal[t]) for t in keys(terminal)) ≈ sum(S) atol=1e-6
        end
    end

    @testset "THREE_LEG: one more coil than independent terminal current" begin
        net = _ibr_net()
        net["ibr"]["pv"] = _ibr(["a", "b", "c"], "THREE_LEG"; s_max=fill(6000.0, 3),
            p_min=[3000.0, 1000.0, 2000.0], p_max=[3000.0, 1000.0, 2000.0],
            q_min=[500.0, -200.0, 0.0], q_max=[500.0, -200.0, 0.0])
        r = _ibr_pf(net)
        tm = ["a", "b", "c"]
        J = [_ibr_j(r, "pv", t) for t in tm]
        V = [_ibr_u(r, tm[k]) - _ibr_u(r, tm[mod1(k + 1, 3)]) for k in 1:3]
        @test abs(sum(V)) < 1e-9
        # A common current in every coil changes no terminal current and not
        # the total power; only the split over the coils.
        J0 = 4.0 - 7.0im
        I(Jc) = [Jc[k] - Jc[mod1(k - 1, 3)] for k in 1:3]
        @test I(J .+ J0) ≈ I(J)
        @test sum(V .* conj.(J .+ J0)) ≈ sum(V .* conj.(J))
        @test !(V[1] * conj(J[1] + J0) ≈ V[1] * conj(J[1]))
        @test abs(sum(I(J))) < 1e-9                       # no zero-sequence current
        # Conductor current of a balanced set: sqrt(3) times the coil current.
        Jb = 10.0 .* cis.([0.0, -2pi / 3, 2pi / 3])
        @test abs.(I(Jb)) ≈ fill(10sqrt(3), 3)
        # Per-coil prices: the same terminal operating point changes cost by
        # Re{J0* sum(c_k V_k)}, which vanishes for every J0 only for equal prices.
        cost(c, Jc) = sum(c .* real.(V .* conj.(Jc)))
        c = [1.0, 2.0, 3.0]
        @test cost(c, J .+ J0) - cost(c, J) ≈ real(conj(J0) * sum(c .* V))
        @test abs(cost(c, J .+ J0) - cost(c, J)) > 100
        @test abs(cost(fill(2.0, 3), J .+ J0) - cost(fill(2.0, 3), J)) < 1e-6
    end

    @testset "constant power factor" begin
        for pf in (0.9, -0.9, 0.2, -0.2, 1.0, -1.0), p in (3000.0, 0.0, -2000.0)
            net = _ibr_net()
            net["control_profile"] = Dict{String,Any}("cp" => Dict{String,Any}(
                "power_factor" => Dict{String,Any}("pf" => pf)))
            net["ibr"]["pv"] = _ibr(["a", "n"], "SINGLE_PHASE"; s_max=[6000.0],
                p_min=[p], p_max=[p], control_profile="cp")
            r = _ibr_pf(net)
            @test r["termination_status"] in _IBR_SOLVED
            S = _ibr_s(r, "pv", "a")
            @test real(S) ≈ p atol=1e-6
            @test pf * imag(S) + sqrt(1 - pf^2) * real(S) ≈ 0 atol=1e-6
            @test imag(S) ≈ -sign(pf) * tan(acos(abs(pf))) * p atol=1e-5
            p == 0 && @test abs(imag(S)) < 1e-6
            abs(pf) == 1 && @test abs(imag(S)) < 1e-6
            # Generating: positive pf absorbs, negative injects. Absorbing
            # active power reverses the reactive direction.
            abs(pf) < 1 && p != 0 && @test sign(imag(S)) == -sign(pf) * sign(p)
        end
    end

    vv_points = [207.0, 220.0, 240.0, 258.0]
    vv_values = [0.44, 0.0, 0.0, -0.6]
    # The hinge form reproduces the case form of each function exactly.
    for u in 195.0:0.7:270.0
        @test _ibr_hinge(u, vv_points, vv_values; smooth=false) ≈ _ibr_fvv(u, vv_points, -0.6, 0.44) atol=1e-12
        @test _ibr_hinge(u, [253.0, 260.0], [1.0, 0.2]; smooth=false) ≈ _ibr_fvw(u, [253.0, 260.0], 0.2, 1.0) atol=1e-12
    end
    profile(reference; scale=1.0, watt=nothing) = Dict{String,Any}("cp" => merge(
        Dict{String,Any}("volt_var" => Dict{String,Any}(
            "voltage_reference" => reference, "breakpoints" => scale .* vv_points,
            "q_limits" => [-0.6, 0.44])),
        watt === nothing ? Dict{String,Any}() : Dict{String,Any}("volt_watt" => watt)))

    @testset "Volt-VAr on every monitored voltage" begin
        # Source magnitudes spread the three phases over different segments.
        magnitudes = ([203.0, 214.0, 231.0], [226.0, 249.0, 262.0], [240.0, 236.0, 244.0])
        for magnitude in magnitudes, quantity in (:PN, :PG, :PP), averaged in (false, true)
            reference = string(quantity, averaged ? "_AVERAGED" : "_PER_PHASE")
            scale = quantity == :PP ? sqrt(3) : 1.0
            tm = ["a", "b", "c", "n"]
            net = _ibr_net(; magnitude)
            net["control_profile"] = profile(reference; scale)
            net["ibr"]["pv"] = _ibr(tm, "FOUR_LEG"; s_max=[6000.0, 5000.0, 4000.0],
                p_min=[1500.0, 0.0, 800.0], p_max=[1500.0, 0.0, 800.0],
                control_profile="cp")
            r = _ibr_pf(net)
            @test r["termination_status"] in _IBR_SOLVED
            own = _ibr_monitored(r, tm, quantity)
            monitored = averaged ? fill(sum(own) / 3, 3) : own
            for (k, t) in enumerate(["a", "b", "c"])
                rating = [6000.0, 5000.0, 4000.0][k]
                q = imag(_ibr_s(r, "pv", t))
                @test q ≈ rating * _ibr_hinge(monitored[k], scale .* vv_points, vv_values) atol=1e-3
                @test abs(q - rating * _ibr_fvv(monitored[k], scale .* vv_points, -0.6, 0.44)) ≤
                    rating * _ibr_hinge_gap(scale .* vv_points, vv_values) + 1e-3
            end
            # Averaging gives every coil the same fraction of its rating.
            fractions = [imag(_ibr_s(r, "pv", t)) for t in ["a", "b", "c"]] ./ [6000.0, 5000.0, 4000.0]
            averaged && @test maximum(fractions) - minimum(fractions) < 1e-4
        end
    end

    @testset "Volt-VAr on a SINGLE_PHASE device" begin
        for (reference, tm) in (("PG_PER_PHASE", ["a", "n"]), ("PN_PER_PHASE", ["a", "n"]),
                                ("PP_PER_PHASE", ["a", "n"]), ("PN_AVERAGED", ["a", "n"]))
            net = _ibr_net(; magnitude=[212.0, 236.0, 244.0])
            # A load on another phase lifts the floating neutral off zero, so
            # phase-to-earth and the coil voltage differ.
            net["load"] = Dict{String,Any}("ld" => Dict{String,Any}("bus" => "l",
                "terminal_map" => ["b", "n"], "configuration" => "SINGLE_PHASE",
                "model" => "constant_power", "p_nom" => [9000.0], "q_nom" => [2000.0]))
            net["control_profile"] = profile(reference)
            net["ibr"]["pv"] = _ibr(tm, "SINGLE_PHASE"; s_max=[6000.0],
                p_min=[1000.0], p_max=[1000.0], control_profile="cp")
            r = _ibr_pf(net)
            @test r["termination_status"] in _IBR_SOLVED
            earth = abs(_ibr_u(r, "a")); coil = abs(_ibr_u(r, "a") - _ibr_u(r, "n"))
            @test abs(earth - coil) > 0.5
            monitored = startswith(reference, "PG") ? earth : coil
            @test imag(_ibr_s(r, "pv", "a")) ≈
                6000.0 * _ibr_hinge(monitored, vv_points, vv_values) atol=1e-3
            # Breakpoints are volts: the per-unit solve gives the same point.
            pu = solve_pf(net; per_unit=true, solver_options=_IBR_TOL_LAW)
            @test pu["termination_status"] in _IBR_SOLVED
            @test pu["ibr"]["pv"]["a"]["qg"] ≈ imag(_ibr_s(r, "pv", "a")) atol=1e-2
        end
    end

    @testset "a law is not clipped by the reactive bounds" begin
        # At 203 V the law asks for 0.44 * 6000 = 2640 var.
        solve(qmax) = begin
            net = _ibr_net(; magnitude=[203.0, 236.0, 244.0])
            net["control_profile"] = profile("PN_PER_PHASE")
            net["ibr"]["pv"] = _ibr(["a", "n"], "SINGLE_PHASE"; s_max=[6000.0],
                p_min=[0.0], p_max=[0.0], q_min=[-qmax], q_max=[qmax], control_profile="cp")
            _ibr_pf(net)
        end
        r = solve(3000.0)
        @test r["termination_status"] in _IBR_SOLVED
        @test imag(_ibr_s(r, "pv", "a")) > 2000
        @test !(solve(1000.0)["termination_status"] in _IBR_SOLVED)
    end

    @testset "Volt-Watt caps active power" begin
        watt(ref) = Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0], "p_ref" => ref)
        # The device is paid to inject, so it runs at its ceiling.
        function solve(ref; magnitude, p_max=5000.0, p_avail=4500.0)
            net = _ibr_net(; magnitude=[magnitude, 236.0, 244.0])
            net["control_profile"] = Dict{String,Any}("cp" =>
                Dict{String,Any}("volt_watt" => watt(ref)))
            net["ibr"]["pv"] = _ibr(["a", "n"], "SINGLE_PHASE"; s_max=[6000.0],
                p_min=[0.0], p_max=[p_max], q_min=[0.0], q_max=[0.0],
                p_avail=p_avail, cost=[-2.0], control_profile="cp")
            r = _ibr_opf(net)
            @test r["termination_status"] in _IBR_SOLVED
            r
        end
        for (ref, base) in (("S_MAX", 6000.0), ("P_MAX", 5000.0), ("P_AVAILABLE", 4500.0))
            for magnitude in (255.0, 258.0, 263.0)
                r = solve(ref; magnitude)
                u = abs(_ibr_u(r, "a") - _ibr_u(r, "n"))
                cap = base * _ibr_hinge(u, [253.0, 260.0], [1.0, 0.2])
                p = real(_ibr_s(r, "pv", "a"))
                @test p ≈ min(cap, 5000.0) atol=1e-2
                exact = min(base * _ibr_fvw(u, [253.0, 260.0], 0.2, 1.0), 5000.0)
                @test abs(p - exact) ≤ base * _ibr_hinge_gap([253.0, 260.0], [1.0, 0.2]) + 1e-2
            end
        end
        # Below the first breakpoint the cap is the full base; p_max then binds.
        r = solve("S_MAX"; magnitude=240.0)
        @test real(_ibr_s(r, "pv", "a")) ≈ 5000.0 atol=1e-3
        # P_AVAILABLE is divided equally over the coils.
        net = _ibr_net(; magnitude=[258.0, 258.0, 258.0])
        net["control_profile"] = Dict{String,Any}("cp" =>
            Dict{String,Any}("volt_watt" => watt("P_AVAILABLE")))
        net["ibr"]["pv"] = _ibr(["a", "b", "c", "n"], "FOUR_LEG"; s_max=fill(6000.0, 3),
            p_min=zeros(3), p_max=fill(5000.0, 3), q_min=zeros(3), q_max=zeros(3),
            p_avail=9000.0, cost=fill(-2.0, 3), control_profile="cp")
        r = _ibr_opf(net)
        for t in ["a", "b", "c"]
            u = abs(_ibr_u(r, t) - _ibr_u(r, "n"))
            @test real(_ibr_s(r, "pv", t)) ≈ 3000.0 * _ibr_hinge(u, [253.0, 260.0], [1.0, 0.2]) atol=1e-2
        end
    end

    @testset "ratings" begin
        # Apparent-power circle: paid to inject, free reactive power.
        net = _ibr_net()
        net["ibr"]["pv"] = _ibr(["a", "n"], "SINGLE_PHASE"; s_max=[4000.0],
            p_min=[0.0], p_max=[9000.0], cost=[-2.0])
        r = _ibr_opf(net)
        @test r["termination_status"] in _IBR_SOLVED
        @test abs(_ibr_s(r, "pv", "a")) ≤ 4000.0 + 1e-3
        @test real(_ibr_s(r, "pv", "a")) > 3990
        # The power flow does not enforce it.
        net["ibr"]["pv"]["p_min"] = [9000.0]; net["ibr"]["pv"]["q_min"] = [0.0]
        net["ibr"]["pv"]["q_max"] = [0.0]
        r = _ibr_pf(net)
        @test real(_ibr_s(r, "pv", "a")) ≈ 9000.0 atol=1e-5

        # SINGLE_PHASE: two entries bound the one current at the smaller.
        net = _ibr_net()
        net["ibr"]["pv"] = _ibr(["a", "b"], "SINGLE_PHASE"; s_max=[9000.0], p_min=[0.0],
            p_max=[8000.0], q_min=[0.0], q_max=[0.0], i_max=[25.0, 12.0], cost=[-2.0])
        r = _ibr_opf(net)
        @test abs(_ibr_j(r, "pv", "a")) ≈ 12.0 atol=1e-6
        # Apparent power follows the voltage at the current limit.
        @test abs(_ibr_s(r, "pv", "a")) ≈ 12.0 * abs(_ibr_u(r, "a") - _ibr_u(r, "b")) atol=1e-4

        # THREE_LEG: the limit is on the coil current; the conductor carries more.
        net = _ibr_net()
        net["ibr"]["pv"] = _ibr(["a", "b", "c"], "THREE_LEG"; s_max=fill(9000.0, 3),
            p_min=zeros(3), p_max=fill(8000.0, 3), q_min=zeros(3), q_max=zeros(3),
            i_max=fill(10.0, 3), cost=fill(-2.0, 3))
        r = _ibr_opf(net)
        @test r["termination_status"] in _IBR_SOLVED
        for t in ["a", "b", "c"]
            @test abs(_ibr_j(r, "pv", t)) ≈ 10.0 atol=1e-6
            @test abs(_ibr_line(r, t)) > 16.0
        end

        # FOUR_LEG: a trailing entry bounds the neutral return current.
        statcom(i_max) = begin
            net = _ibr_net()
            net["load"] = Dict{String,Any}("ld" => Dict{String,Any}("bus" => "l",
                "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
                "model" => "constant_power", "p_nom" => [4000.0], "q_nom" => [1000.0]))
            net["ibr"]["st"] = merge(_ibr(["a", "b", "c", "n"], "FOUR_LEG";
                s_max=fill(6000.0, 3), dc_link_coupled=true, i_max=i_max),
                Dict{String,Any}("prime_mover" => "STATCOM"))
            r = _ibr_opf(net)
            @test r["termination_status"] in _IBR_SOLVED
            r
        end
        free = statcom(fill(30.0, 3)); limited = statcom([30.0, 30.0, 30.0, 5.0])
        neutral(r) = abs(sum(_ibr_j(r, "st", t) for t in ["a", "b", "c"]))
        @test neutral(free) > 6.0
        @test neutral(limited) ≈ 5.0 atol=1e-5

        @testset "DC-link balance" begin
            # Both bounds default to zero: no net active power, yet each coil
            # carries some, taken from two phases and returned on the third.
            P = [real(_ibr_s(limited, "st", t)) for t in ["a", "b", "c"]]
            @test abs(sum(P)) < 1e-6
            @test minimum(P) < -100 && maximum(P) > 100
            # A range: paid to inject, the net reaches its upper bound.
            net = _ibr_net()
            net["ibr"]["b"] = _ibr(["a", "b", "c", "n"], "FOUR_LEG"; s_max=fill(6000.0, 3),
                dc_link_coupled=true, p_dc_min=-500.0, p_dc_max=2500.0,
                q_min=zeros(3), q_max=zeros(3), cost=fill(-2.0, 3))
            r = _ibr_opf(net)
            @test r["termination_status"] in _IBR_SOLVED
            @test sum(real(_ibr_s(r, "b", t)) for t in ["a", "b", "c"]) ≈ 2500.0 atol=1e-3
        end
    end

    @testset "the solution check reads the same operating point" begin
        check(net, r) = (f = Finding[]; (BMOPFTools.solution_check(net, r, f), f))
        ibr_errors(f) = [x for x in f if x.code == "E.SOL.IBR_VIOLATION"]

        # Volt-Watt on a phase-to-phase SINGLE_PHASE unit: the default
        # phase-to-neutral reference reads the coil voltage |U_a - U_b|, not a
        # phase-to-earth magnitude.
        net = _ibr_net(; magnitude=fill(240.0, 3))
        net["control_profile"] = Dict{String,Any}("cp" => Dict{String,Any}(
            "volt_watt" => Dict{String,Any}("breakpoints" => [400.0, 420.0],
                "p_limits" => [0.2, 1.0])))
        net["ibr"]["pv"] = _ibr(["a", "b"], "SINGLE_PHASE"; s_max=[5000.0], p_min=[0.0],
            q_min=[0.0], q_max=[0.0], cost=[-2.0], control_profile="cp")
        r = _ibr_opf(net)
        @test r["termination_status"] in _IBR_SOLVED
        u = abs(_ibr_u(r, "a") - _ibr_u(r, "b"))
        @test 400 < u < 420 && abs(_ibr_u(r, "a")) < 250
        p = real(_ibr_s(r, "pv", "a"))
        @test p ≈ 5000.0 * _ibr_hinge(u, [400.0, 420.0], [1.0, 0.2]) atol=1e-2
        summary, f = check(net, r)
        detail = only(summary["controller_compliance"])
        @test detail["voltage_V"] ≈ u
        @test detail["exact_cap_W"] ≈ 5000.0 * _ibr_fvw(u, [400.0, 420.0], 0.2, 1.0)
        @test detail["exact_cap_W"] < 0.9 * 5000.0
        # Three times the dispatched output is far above the cap.
        bad = deepcopy(r); bad["ibr"]["pv"]["a"]["pg"] = 3p
        summary, f = check(net, bad)
        @test only(summary["controller_compliance"])["exact_profile_compliance"] == "failed"
        @test any(x -> get(x.detail, "field", nothing) == "pg", ibr_errors(f))

        # A selected Volt-Watt base the device does not declare is a zero base,
        # in the solve and in the check alike.
        net["control_profile"]["cp"]["volt_watt"]["p_ref"] = "P_MAX"
        r = _ibr_opf(net)
        @test r["termination_status"] in _IBR_SOLVED
        @test abs(real(_ibr_s(r, "pv", "a"))) < 1e-3
        @test only(check(net, r)[1]["controller_compliance"])["exact_cap_W"] == 0.0

        # Current limits, on power-flow solutions (which do not enforce them).
        # SINGLE_PHASE: the smaller of the two entries bounds the one current.
        single(i_max) = begin
            net = _ibr_net()
            net["ibr"]["pv"] = _ibr(["a", "n"], "SINGLE_PHASE"; s_max=[9000.0],
                p_min=[3000.0], p_max=[3000.0], q_min=[0.0], q_max=[0.0], i_max=i_max)
            r = _ibr_pf(net)
            @test 12 < abs(_ibr_j(r, "pv", "a")) < 13
            check(net, r)
        end
        summary, f = single([30.0, 5.0])
        @test summary["n_inv_violations"] == 1
        @test only(ibr_errors(f)).detail["i_max"] == 5.0
        summary, f = single([30.0, 30.0])
        @test summary["n_inv_violations"] == 0 && isempty(ibr_errors(f))

        # FOUR_LEG: the trailing entry bounds the neutral return |sum(J)|.
        four(i_max) = begin
            net = _ibr_net()
            net["ibr"]["pv"] = _ibr(["a", "b", "c", "n"], "FOUR_LEG"; s_max=fill(9000.0, 3),
                p_min=[3000.0, 0.0, 0.0], p_max=[3000.0, 0.0, 0.0],
                q_min=zeros(3), q_max=zeros(3), i_max=i_max)
            r = _ibr_pf(net)
            @test 12 < abs(sum(_ibr_j(r, "pv", t) for t in ["a", "b", "c"])) < 13
            check(net, r)
        end
        summary, f = four([30.0, 30.0, 30.0, 5.0])
        @test summary["n_inv_violations"] == 1
        e = only(ibr_errors(f))
        @test e.detail["field"] == "neutral_current" && e.detail["terminal"] == "n"
        @test 12 < e.detail["i_mag"] < 13 && e.detail["i_max"] == 5.0
        for ok in ([30.0, 30.0, 30.0, 30.0], fill(30.0, 3))
            summary, f = four(ok)
            @test summary["n_inv_violations"] == 0 && isempty(ibr_errors(f))
        end

        # The same two rules for a star-connected generator.
        gen(tm, cfg, p, i_max) = begin
            net = _ibr_net()
            n = length(p)
            net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "l",
                "terminal_map" => tm, "configuration" => cfg, "p_min" => p, "p_max" => p,
                "q_min" => zeros(n), "q_max" => zeros(n), "i_max" => i_max))
            f = Finding[]
            (BMOPFTools.solution_check(net, _ibr_pf(net), f)["n_gen_violations"],
             [x for x in f if x.code == "E.SOL.GEN_VIOLATION"])
        end
        count, f = gen(["a", "b", "c", "n"], "WYE", [3000.0, 0.0, 0.0], [30.0, 30.0, 30.0, 5.0])
        @test count == 1 && only(f).detail["field"] == "neutral_current"
        @test gen(["a", "b", "c", "n"], "WYE", [3000.0, 0.0, 0.0], fill(30.0, 4))[1] == 0
        count, f = gen(["a", "n"], "SINGLE_PHASE", [3000.0], [30.0, 5.0])
        @test count == 1 && only(f).detail["i_max"] == 5.0
        @test gen(["a", "n"], "SINGLE_PHASE", [3000.0], [30.0, 30.0])[1] == 0
    end

    @testset "every documentation page has its own URL" begin
        # With pretty URLs (the CI build) `x/name.md` is served at
        # `x/name/index.html` and `x/index.md` at `x/index.html`, so a page
        # `x.md` and a page `x/index.md` would collide.
        make = read(joinpath(@__DIR__, "..", "docs", "make.jl"), String)
        pages = unique(m.captures[1] for m in eachmatch(r"\"([A-Za-z0-9_\-/]+\.md)\"", make))
        @test "spec/ibr.md" in pages && "spec/ibr/ac_model.md" in pages
        html(page) = (stem = page[1:end-3];
            basename(stem) == "index" ? stem * ".html" : stem * "/index.html")
        targets = html.(pages)
        @test allunique(targets)
        @test html("spec/ibr.md") != html("spec/ibr/ac_model.md")
        @test html("spec/ibr.md") == html("spec/ibr/index.md")   # why the draft moved
    end

    @testset "smoothing: largest at a breakpoint, negligible away from it" begin
        eps = 2e-3 * sum(vv_points) / 4
        slope = 6000.0 * 0.44 / 13
        for (magnitude, low, high) in ((220.0, 0.9 * eps * log(2) * slope, 1.1 * eps * log(2) * slope),
                                       (230.0, 0.0, 1e-3), (200.0, 0.0, 1e-3))
            net = _ibr_net(; magnitude=[magnitude, 236.0, 244.0])
            delete!(net, "line"); delete!(net["bus"], "l")
            net["control_profile"] = profile("PG_PER_PHASE")
            net["ibr"]["pv"] = merge(_ibr(["a", "n"], "SINGLE_PHASE"; s_max=[6000.0],
                p_min=[0.0], p_max=[0.0], control_profile="cp"), Dict{String,Any}("bus" => "s"))
            r = _ibr_pf(net)
            gap = abs(r["ibr"]["pv"]["a"]["qg"] - 6000.0 * _ibr_fvv(magnitude, vv_points, -0.6, 0.44))
            @test low ≤ gap ≤ high
        end
    end

    @testset "staged pages carve out cleanly (staging.md)" begin
        # Same rule as the staged transformer pages: local content lives only in
        # staging.md, the final "Implementation in BMOPFTools" section of a
        # page, and admonitions titled "Staging note".
        dir = joinpath(@__DIR__, "..", "docs", "src", "spec", "ibr")
        pages = filter(f -> endswith(f, ".md") && f != "staging.md", readdir(dir))
        @test sort(pages) == ["ac_model.md", "control_profile.md"]
        @test isfile(joinpath(dir, "staging.md"))
        local_marker = r"BMOPFTools|staging\.md|\b[EWI]\.[A-Z]+\.[A-Z_]+\b|\bengine\b|0\.2\.0|\.jl\b|\btest/|_add_[a-z_]+!|Task Force|\bbuilder\b"
        for page in pages
            lines = readlines(joinpath(dir, page))
            kept = String[]; in_impl = false; in_note = false
            for line in lines
                if startswith(line, "## ")
                    in_impl = line == "## Implementation in BMOPFTools"
                end
                if line == "!!! note \"Staging note\""
                    in_note = true; continue
                elseif in_note
                    (startswith(line, "    ") || isempty(line)) && continue
                    in_note = false
                end
                in_impl || push!(kept, line)
            end
            idx = findall(==("## Implementation in BMOPFTools"), lines)
            @test length(idx) == 1
            @test !any(l -> startswith(l, "## "), lines[idx[1]+1:end])
            leaks = [l for l in kept if occursin(local_marker, l)]
            isempty(leaks) || @info "local content in proposed text" page leaks
            @test isempty(leaks)
        end
    end
end
