# Independent OpenDSS primitive oracle for #393. Source %R/X and bases are
# declared in package-owned DSS fixtures; no BMOPF stamp builds the oracle.
using OpenDSSDirect, PowerIO, SHA
include(joinpath(@__DIR__, "voltage_comparison.jl"))

function _interop_ods_primitive(nodes)
    OpenDSSDirect.Circuit.SetActiveElement("Transformer.tx")
    ce = OpenDSSDirect.CktElement
    buses = first.(split.(lowercase.(ce.BusNames()), '.'))
    order = ce.NodeOrder()
    ncond = ce.NumConductors()
    source_nodes = [(buses[cld(i,ncond)], string(order[i])) for i in eachindex(order)]
    source_y = reshape(ce.YPrim(), length(order), length(order))
    # Explicit terminal identity map, including repeated center-tap terminals.
    A = [a == b ? 1.0 : 0.0 for a in source_nodes, b in nodes]
    @test Set(source_nodes) == Set(nodes) || Set(filter(n->n[2]!="0",source_nodes)) == Set(nodes)
    transpose(A) * source_y * A
end

@testset "OpenDSS one-, two-, and three-coil wye excitation bases" begin
    template = read(joinpath(@__DIR__,"data","transformer_interoperability","wye_bank.dss"),String)
    for ncoil in 1:3
        phases = string.(1:ncoil)
        nodes = join(phases,'.')
        source = replace(template, "phases=3"=>"phases=$ncoil",
            "f.1.2.3.4"=>"f.$nodes.4", "t.1.2.3.4"=>"t.$nodes.4")
        mktempdir() do dir
            path = joinpath(dir,"bank.dss")
            write(path,source)
            OpenDSSDirect.dss("redirect \"$path\"")
            OpenDSSDirect.Circuit.SetActiveElement("transformer.tx")
            Y0 = reshape(OpenDSSDirect.CktElement.YPrim(),2*(ncoil+1),2*(ncoil+1))
            excitation = "\nedit transformer.tx %noloadloss=.2 %imag=.4\nsolve\n"
            OpenDSSDirect.dss(excitation)
            OpenDSSDirect.Circuit.SetActiveElement("transformer.tx")
            Y1 = reshape(OpenDSSDirect.CktElement.YPrim(),size(Y0))
            oracle = (Y1-Y0)[ncoil+2:end,ncoil+2:end]
            write(path,source*excitation)
            module_ = PowerIO.parse(path)
            for neutral in ("n","4")
                terminals = vcat(phases,neutral)
                x = Dict{String,Any}("bus_from"=>"f", "bus_to"=>"t",
                    "terminal_map_from"=>copy(terminals), "terminal_map_to"=>copy(terminals),
                    # Without series impedance the export has the core branch as a shunt.
                    "v_nom_from"=>400., "v_nom_to"=>200., "s_rating"=>10000., "r_series_to"=>.01)
                net = Dict{String,Any}("bus"=>Dict{String,Any}(b=>Dict{String,Any}("terminal_names"=>copy(terminals)) for b in ("f","t")),
                    "transformer"=>Dict{String,Any}("single_phase"=>Dict{String,Any}("tx"=>x)),
                    "terminal_conventions"=>Dict("phase"=>phases,"neutral"=>[neutral],"earth"=>String[]))
                BMOPFTools._normalize_transformer_no_load_shunts!(net,(;module_))
                A = hcat(Matrix{Float64}(I,ncoil,ncoil),fill(-1.,ncoil))
                recovered = complex(x["g_no_load"],x["b_no_load"])/ncoil * (transpose(A)*A)
                @test recovered ≈ oracle rtol=1e-9 atol=1e-11
                V = ComplexF64[(70+13*k)*cis(.3*k) for k in 1:ncoil+1]
                @test sum(V.*conj.(recovered*V)) ≈ sum(V.*conj.(oracle*V)) rtol=1e-9 atol=1e-8
                exported = to_pmd(net)["transformer"]["tx"]
                @test exported["noloadloss"] ≈ .002
                @test exported["cmag"] ≈ .004
            end
        end
    end
end

function _interop_manual_ods(kind, tap; excitation=false)
    net = _interop_case(kind)
    x = _interop_tx(net,kind)
    for field in ("r_series","x_series")
        pop!(x,field,nothing)
    end
    vf,vt=x["v_nom_from"],x["v_nom_to"]
    x["tap"]=tap
    # DSS fixture: each winding %R=1; XHL=4 (CT: XHT=XLT=4 too).
    x["r_series_from"]=.01*vf^2/10000
    x["x_series_from"]=.02*vf^2/10000
    x["r_series_to"]=.01*vt^2/10000
    x["x_series_to"]=.02*vt^2/10000
    x["terminal_map_from"]=kind in ("single_phase","center_tap") ? ["1","n"] :
        kind=="wye_delta" ? ["1","2","3","n"] : ["1","2","3"]
    x["terminal_map_to"]=kind=="center_tap" ? ["1","n","2"] :
        kind=="single_phase" ? ["1","n"] :
        kind=="delta_wye" ? ["1","2","3","n"] : ["1","2","3"]
    if excitation
        coil_voltage = kind=="delta_wye" ? vt/sqrt(3) : vt
        # Legacy total across the winding-2 coils; center tap has one such coil.
        x["g_no_load"] = .002*10000/coil_voltage^2
        x["b_no_load"] = -.004*10000/coil_voltage^2
    end
    x
end

function _interop_add_shunts!(Y, nodes, net; aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4"))
    for shunt in values(get(net,"shunt",Dict()))
        ts=shunt["terminal_map"];bus=shunt["bus"]
        for i in eachindex(ts),j in eachindex(ts)
            a=findfirst(==((bus,get(aliases,ts[i],ts[i]))),nodes)
            b=findfirst(==((bus,get(aliases,ts[j],ts[j]))),nodes)
            Y[a,b] += complex(shunt["G_$(i)_$(j)"],shunt["B_$(i)_$(j)"])
        end
    end
    Y
end

@testset "OpenDSS nominal transformer bases and excitation (#393, #279)" begin
    @info "Transformer interoperability oracle" julia=string(VERSION) powerio=BMOPFTools.powerio_version() opendss=OpenDSSDirect.Basic.Version()
    aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4")
    for kind in ("single_phase","center_tap","wye_delta","delta_wye"),
        tap in (.95,1.0,1.06), excitation in (false,true)
        path=joinpath(@__DIR__,"data","transformer_interoperability","$kind.dss")
        source=read(path,String)*"\nedit transformer.tx wdg=1 tap=$tap"*
            (excitation ? " %noloadloss=.2 %imag=.4" : "")*"\nsolve\n"
        mktempdir() do dir
            p=joinpath(dir,"case.dss");write(p,source)
            OpenDSSDirect.dss("redirect \"$p\"")
            x=_interop_manual_ods(kind,tap;excitation)
            nodes,Y=transformer_yprim(x,kind)
            nodes=[(b,get(aliases,t,t)) for (b,t) in nodes]
            reference=_interop_ods_primitive(nodes)
            @test norm(Y-reference,Inf) <= 1e-11*norm(reference,Inf)
            # Arbitrary, unbalanced prescribed node voltages exercise every
            # column and terminal; no solver termination enters this assertion.
            V=ComplexF64[(50+17*k)*cis(.31*k) for k in eachindex(nodes)]
            @test Y*V ≈ reference*V rtol=1e-11 atol=1e-9
            @test sum(V.*conj.(Y*V)) ≈ sum(V.*conj.(reference*V)) rtol=1e-11 atol=1e-7
            imported=from_dss(p)
            ix=only(values(imported["transformer"][kind]))
            inode,I=transformer_yprim(ix,kind)
            inode=[(b,get(aliases,t,t)) for (b,t) in inode]
            _interop_add_shunts!(I,inode,imported)
            permutation=[findfirst(==(n),inode) for n in nodes]
            @test all(!isnothing,permutation)
            @test I[permutation,permutation] ≈ reference rtol=1e-11 atol=1e-10
            @test haskey(imported["_meta"],"powerio_diagnostics")
            @test haskey(imported["meta"],"\$schema")
            if excitation
                @test length(imported["shunt"])==1
                @test !haskey(ix,"g_no_load") # explicit imported excitation
                # Difference isolates the per-winding core loss independently.
                zero=deepcopy(x);delete!(zero,"g_no_load");delete!(zero,"b_no_load")
                _,Y0=transformer_yprim(zero,kind)
                loss=sum(V.*conj.((Y-Y0)*V))
                @test real(loss)>0 && imag(loss)>0
                if kind != "center_tap"
                    tiny=Dict{String,Any}("bus"=>Dict(b=>Dict("terminal_names"=>tm) for (b,tm) in
                        (("f",x["terminal_map_from"]),("t",x["terminal_map_to"]))),
                        "transformer"=>Dict{String,Any}(kind=>Dict{String,Any}("tx"=>x)))
                    pmd=to_pmd(BMOPFTools._deep_convert(tiny))["transformer"]["tx"]
                    @test pmd["noloadloss"]≈.002
                    @test pmd["cmag"]≈.004
                end
            end
        end
    end
end

@testset "Imported secondary-winding taps against the OpenDSS primitive" begin
    # OpenDSS keeps each winding's per-unit leakage on its TAPPED base. The
    # import folds the winding taps into one from-side tap t1/t2 and must
    # rescale the stored ohms by t2²; before that correction the primitive was
    # 9-11% off (4.7-5.3% for center-tap) at t2 = 1.05 / 0.95.
    aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4")
    for kind in ("single_phase","center_tap","wye_delta","delta_wye"),
        (t1,t2) in ((1.0,1.05),(1.0,.95),(1.03,.96)), excitation in (false,true)
        path=joinpath(@__DIR__,"data","transformer_interoperability","$kind.dss")
        secondary=kind=="center_tap" ? "\nedit transformer.tx wdg=2 tap=$t2\nedit transformer.tx wdg=3 tap=$t2" :
            "\nedit transformer.tx wdg=2 tap=$t2"
        source=read(path,String)*"\nedit transformer.tx wdg=1 tap=$t1"*
            (excitation ? " %noloadloss=.2 %imag=.4" : "")*secondary*"\nsolve\n"
        mktempdir() do dir
            p=joinpath(dir,"case.dss");write(p,source)
            OpenDSSDirect.dss("redirect \"$p\"")
            imported=from_dss(p)
            ix=only(values(imported["transformer"][kind]))
            @test ix["tap"] ≈ t1/t2
            inode,I=transformer_yprim(ix,kind)
            inode=[(b,get(aliases,t,t)) for (b,t) in inode]
            _interop_add_shunts!(I,inode,imported)
            reference=_interop_ods_primitive(inode)
            @test norm(I-reference,Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL*norm(reference,Inf)
            V=ComplexF64[(50+17*k)*cis(.31*k) for k in eachindex(inode)]
            @test I*V ≈ reference*V rtol=ORACLE_YPRIM_TRANSFORMER_RTOL
        end
    end
    # A center tap tapped on one half-winding only has no single-tap image.
    path=joinpath(@__DIR__,"data","transformer_interoperability","center_tap.dss")
    mktempdir() do dir
        p=joinpath(dir,"case.dss")
        write(p,read(path,String)*"\nedit transformer.tx wdg=2 tap=1.05\nsolve\n")
        @test_throws ArgumentError from_dss(p)
    end
end

@testset "Winding resistances at unequal ratings against the OpenDSS primitive" begin
    # OpenDSS refers every winding's %r to the kVA of winding 1. PowerIO refers it to
    # the winding's own kVA for a delta-wye or wye-delta unit.
    aliases = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4")
    rule = "dss_resistance_first_winding_power_base"
    for kind in ("single_phase", "wye_delta", "delta_wye"),
        kvas in ((10, 8), (8, 10), (10, 10)), percent in ((1, 2), (0, 2), (2, 0)), t2 in (1.0, 1.05)
        template = read(joinpath(@__DIR__, "data", "transformer_interoperability", "$kind.dss"), String)
        source = template * "\nedit transformer.tx kvas=[$(join(kvas, ' '))] %rs=[$(join(percent, ' '))]" *
            "\nedit transformer.tx wdg=2 tap=$t2\nsolve\n"
        mktempdir() do dir
            path = joinpath(dir, "case.dss"); write(path, source)
            OpenDSSDirect.dss("redirect \"$path\"")
            imported = from_dss(path)
            x = only(values(imported["transformer"][kind]))
            agrees() = begin
                nodes, Y = transformer_yprim(x, kind)
                reference = _interop_ods_primitive([(b, get(aliases, t, t)) for (b, t) in nodes])
                norm(Y - reference, Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL * norm(reference, Inf)
            end
            @test agrees()
            repairs = filter(r -> r["rule"] == rule, get(imported["_meta"], "powerio_intake_repairs", []))
            # Winding 1's own percentage is on its own rating either way.
            changed = kind != "single_phase" && kvas[1] != kvas[2] && percent[2] != 0
            @test length(repairs) == changed
            if changed
                wye = kind == "delta_wye" ? "r_series_to" : "r_series_from"
                @test only(repairs)["component"] == "transformer.$kind.tx"
                @test x[wye] ≈ only(repairs)["restored_ohm"] * t2^2 rtol=RTOL_IDENTITY
                x[wye] = only(repairs)["emitted_ohm"] * t2^2
                @test !agrees()      # the value PowerIO wrote is another unit
            end
        end
    end
    # An exported resistance that follows neither base is refused, not rescaled.
    winding(conn, v, s, r) = (bus="b", conn, v_ref=v, s_rating=s, r_pct=r)
    dn = (data=(transformers=[(name="tx", windings=[winding("delta", 400.0, 10e3, 1.0),
                                                    winding("wye", 200.0, 8e3, 2.0)])],),)
    unit(r, other=0.0) = Dict{String,Any}("transformer" => Dict{String,Any}("delta_wye" =>
        Dict{String,Any}("tx" => Dict{String,Any}("r_series_to" => r, "r_series_from" => other))))
    @test_throws ArgumentError BMOPFTools._restore_dss_two_winding_resistance!(unit(1.0), dn)
    @test_throws ArgumentError BMOPFTools._restore_dss_two_winding_resistance!(unit(0.12, 0.1), dn)
    right = unit(0.03 * 200^2 / 10e3)
    @test BMOPFTools._restore_dss_two_winding_resistance!(deepcopy(right), dn) == right
end

"""
Absolute agreement, in volts, of the loaded imported transformer states with
OpenDSS: both tools solve the same deck to a tight tolerance, and 2e-5 V is
the bound this comparison has always used.
"""
const LOADED_STATE_ATOL_V = 2e-5

@testset "Loaded imported OpenDSS states at fixed taps (#393)" begin
    aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4")
    for kind in ("single_phase","center_tap","wye_delta","delta_wye"), tap in (.95,1.06), wdg in (1,2)
        path=joinpath(@__DIR__,"data","transformer_interoperability","$kind.dss")
        # Add references and loads before the first solve: the passive
        # primitive fixture intentionally contains floating winding neutrals.
        # A winding-2 tap (both half-windings of a center tap) exercises the
        # tapped-base leakage correction on import.
        tapped=wdg==1 ? [1] : kind=="center_tap" ? [2,3] : [2]
        source=replace(read(path,String), "\nSolve\n"=>"\n")*
            "\nedit transformer.tx %noloadloss=.2 %imag=.4\n"*
            join(("edit transformer.tx wdg=$w tap=$tap\n" for w in tapped))
        # Solid source/secondary neutrals avoid conflating the Vsource's earth
        # conductor with a separate finite-grounded neutral on the same bus.
        source=replace(source,"f.1.4"=>"f.1.0", "f.1.2.3.4"=>"f.1.2.3.0",
            "t.1.4"=>"t.1.0", "t.4.2"=>"t.0.2", "t.1.2.3.4"=>"t.1.2.3.0")
        kind=="wye_delta" && (source*="new reactor.gt phases=1 bus1=t.3 bus2=t.0 r=.001 x=0\n")
        pairs=kind=="single_phase" ? [("1","0")] : kind=="center_tap" ? [("1","0"),("2","0")] :
            kind=="wye_delta" ? [("1","2"),("2","3"),("3","1")] : [("1","0"),("2","0"),("3","0")]
        kv=kind in ("single_phase","center_tap") ? .12 : kind=="wye_delta" ? .2 : .2/sqrt(3)
        for (k,(p,q)) in enumerate(pairs)
            source*="new load.l$k phases=1 bus1=t.$p.$q kv=$kv kw=$(0.25*k) kvar=$(0.065*k) model=1 vminpu=0 vmaxpu=2\n"
        end
        source*="set voltagebases=[$(kind in ("single_phase","center_tap") ? ".24,.12" : ".4,.2")]\ncalcvoltagebases\nset maxiterations=100\nsolve\n"
        mktempdir() do dir
            p=joinpath(dir,"loaded.dss");write(p,source)
            OpenDSSDirect.dss("redirect \"$p\"")
            @test OpenDSSDirect.Solution.Converged()
            reference=node_voltages(OpenDSSDirect.Circuit.AllNodeNames(),OpenDSSDirect.Circuit.AllBusVolts();rename=lowercase)
            net=from_dss(p)
            # PowerIO now retains the source impedance and internal EMF.
            # Use that imported boundary unchanged; compare original physical
            # buses against OpenDSS rather than overwriting the source voltage.
            # Retain ratings: these deliberately light loads do not bind them.
            result=solve_opf(net;optimizer=Ipopt.Optimizer,per_unit=true,
                solver_options=("print_level"=>0,"tol"=>1e-10,"bound_relax_factor"=>0.))
            @test result["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
            candidate=collect_node_voltages("$bus.$(get(aliases,terminal,terminal))"=>complex(v["vr"],v["vi"])
                for (bus,values) in result["bus"] for (terminal,v) in values)
            # Candidate nodes with no OpenDSS counterpart, each by identity:
            # the PowerIO source-equivalent EMF bus (reserved prefix `_pio_`),
            # internal to the imported Vsource; and the `n_ref` return of each
            # winding, which from_dss declares perfectly grounded (OpenDSS's
            # node 0, which it does not report). Those must sit at earth.
            earth_returns=sort!([node for node in keys(candidate) if endswith(node,".n_ref")])
            @test all(node->abs(candidate[node])<=LOADED_STATE_ATOL_V, earth_returns)
            extra=vcat(earth_returns, sort!([node for node in keys(candidate) if startswith(node,"_pio_")]))
            comparison=compare_node_voltages(reference,candidate;atol=LOADED_STATE_ATOL_V,rtol=1e-7,extra)
            voltage_comparison_ok(comparison) || @warn "$kind wdg=$wdg tap=$tap against OpenDSS: $(describe(comparison))"
            @test voltage_comparison_ok(comparison)
            @test comparison.compared>=(kind=="single_phase" ? 2 : kind=="center_tap" ? 3 : 6)
        end
    end
end

"""
Relative bound of the loaded-state voltage comparison, the same as the
loaded imported states above use; at these 120 V legs the absolute bound
`LOADED_STATE_ATOL_V` is the one that binds.
"""
const UNEQUAL_LEG_STATE_RTOL = 1e-7

"""
Relative width of the window that pins a free tap at its imported value:
equal bounds would declare a fixed tap, and a 1e-12 window moves the
120 V legs by about 1e-10 V, far inside `LOADED_STATE_ATOL_V`.
"""
const FREE_TAP_PIN_WIDTH = 1e-12

# OpenDSS split-phase units whose half-windings differ: XHT ≠ XHL gives the
# legs different leakage reactances, and a winding-3 %r different from
# winding 2's gives them different resistances.
const _UNEQUAL_LEG_EDITS = [
    "xht" => "edit transformer.tx xht=4.4",
    "r3" => "edit transformer.tx wdg=3 %r=1.3",
    "xht_r3_xlt" => "edit transformer.tx xht=3.6 xlt=3.4\nedit transformer.tx wdg=3 %r=1.3",
    "tapped" => "edit transformer.tx xht=4.4 %noloadloss=.2 %imag=.4\n" *
        "edit transformer.tx wdg=1 tap=1.03\nedit transformer.tx wdg=2 tap=.96\n" *
        "edit transformer.tx wdg=3 tap=.96 %r=1.2",
]

@testset "Unequal center-tap legs against OpenDSS" begin
    aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4")
    path=joinpath(@__DIR__,"data","transformer_interoperability","center_tap.dss")
    for (label,edit) in _UNEQUAL_LEG_EDITS
        mktempdir() do dir
            p=joinpath(dir,"case.dss")
            write(p,replace(read(path,String),"\nSolve\n"=>"\n")*edit*"\nsolve\n")
            OpenDSSDirect.dss("redirect \"$p\"")
            imported=from_dss(p)
            # PowerIO exports XHT ≠ XHL as an n_winding record, which cannot
            # dot winding 3 at the center tap; the import restores center_tap.
            @test collect(keys(imported["transformer"]))==["center_tap"]
            ix=imported["transformer"]["center_tap"]["tx"]
            @test haskey(ix,"r_series_to_2") && haskey(ix,"x_series_to_2")
            inode,I=transformer_yprim(ix,"center_tap")
            inode=[(b,get(aliases,t,t)) for (b,t) in inode]
            _interop_add_shunts!(I,inode,imported)
            reference=_interop_ods_primitive(inode)
            scale=norm(reference,Inf)
            @test norm(I-reference,Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL*scale
            # Counterfactual: equal legs (the record without leg-2 fields)
            # miss the oracle by far more than the tolerance.
            eq=copy(ix); delete!(eq,"r_series_to_2"); delete!(eq,"x_series_to_2")
            _,E=transformer_yprim(eq,"center_tap"); _interop_add_shunts!(E,inode,imported)
            @test norm(E-reference,Inf) > 1e3*ORACLE_YPRIM_TRANSFORMER_RTOL*scale
            # Export writes winding 3 back; re-import reproduces the primitive.
            q=joinpath(dir,"roundtrip.dss")
            to_dss(imported,q;allow_unverified_ratings=true)
            back=only(values(from_dss(q)["transformer"]["center_tap"]))
            _,R=transformer_yprim(back,"center_tap"); _,J=transformer_yprim(ix,"center_tap")
            @test norm(R-J,Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL*norm(J,Inf)
        end
    end
    # Unequal leg loads make the two leg impedances visible in the state.
    for (label,edit) in _UNEQUAL_LEG_EDITS, per_unit in (true,false), free_tap in (false,true)
        source=replace(read(path,String),"\nSolve\n"=>"\n")*edit*"\n"
        source=replace(source,"f.1.4"=>"f.1.0","t.1.4"=>"t.1.0","t.4.2"=>"t.0.2")
        source*="new load.l1 phases=1 bus1=t.1.0 kv=.12 kw=.9 kvar=.3 model=1 vminpu=0 vmaxpu=2\n"
        source*="new load.l2 phases=1 bus1=t.2.0 kv=.12 kw=.2 kvar=.05 model=1 vminpu=0 vmaxpu=2\n"
        source*="new load.l3 phases=1 bus1=t.1.2 kv=.24 kw=.6 kvar=.1 model=1 vminpu=0 vmaxpu=2\n"
        source*="set voltagebases=[.24,.12]\ncalcvoltagebases\nset maxiterations=100\nsolve\n"
        mktempdir() do dir
            p=joinpath(dir,"loaded.dss");write(p,source)
            OpenDSSDirect.dss("redirect \"$p\"")
            @test OpenDSSDirect.Solution.Converged()
            reference=node_voltages(OpenDSSDirect.Circuit.AllNodeNames(),OpenDSSDirect.Circuit.AllBusVolts();rename=lowercase)
            net=from_dss(p)
            x=net["transformer"]["center_tap"]["tx"]
            if free_tap
                # A free tap pinned at the imported ratio takes the T-model
                # equations instead of the fixed primitive.
                t=get(x,"tap",1.0); x["tap_min"]=t; x["tap_max"]=t*(1+FREE_TAP_PIN_WIDTH)
            end
            result=solve_opf(net;optimizer=Ipopt.Optimizer,per_unit,
                solver_options=("print_level"=>0,"tol"=>1e-10,"constr_viol_tol"=>1e-10,"bound_relax_factor"=>0.))
            @test result["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
            candidate=collect_node_voltages("$bus.$(get(aliases,terminal,terminal))"=>complex(v["vr"],v["vi"])
                for (bus,values) in result["bus"] for (terminal,v) in values)
            extra=sort!([node for node in keys(candidate) if endswith(node,".n_ref") || startswith(node,"_pio_")])
            comparison=compare_node_voltages(reference,candidate;atol=LOADED_STATE_ATOL_V,rtol=UNEQUAL_LEG_STATE_RTOL,extra)
            voltage_comparison_ok(comparison) ||
                @warn "unequal legs $label per_unit=$per_unit free_tap=$free_tap: $(describe(comparison))"
            @test voltage_comparison_ok(comparison)
            @test comparison.compared>=3
        end
    end
end

# Primitive of any imported transformer record, assembled from its coil
# incidence and impedance blocks (the seam ybus_passive stamps); n_winding has
# no transformer_yprim.
function _interop_record_primitive(x, subtype)
    subtype == "n_winding" || return transformer_yprim(x, subtype)
    blocks = BMOPFTools._xfmr_port_blocks(x, subtype)
    nodes = unique(vcat([vcat(e.w1_nodes, e.w2_nodes) for (inc, _) in blocks for e in inc]...))
    Y = zeros(ComplexF64, length(nodes), length(nodes))
    for (inc, Z) in blocks
        R = reduce(vcat, [BMOPFTools._xfmr_core_row(nodes, e)' for e in inc])
        Y .+= transpose(R) * inv(Z) * R
    end
    nodes, Y
end

const _POLARITY_HEAD = "Clear\nSet DefaultBaseFreq=50\nNew Circuit.c phases=3 bus1=h.1.2.3 basekv=11 pu=1\n"
const _POLARITY_EXC = "ppm_antifloat=0 %imag=1 %noloadloss=0.3"
# OpenDSS reverses a coil by listing its nodes in the other order. leadlag=lead
# gives the clock-11 wye–delta coupling.
const _POLARITY_DECKS = [
    "1ph reversed secondary" => "New Transformer.tx phases=1 windings=2 buses=(h.1.4, l.4.1) conns=(wye,wye) kvs=(6.35,0.23) kvas=(100,100) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n",
    "1ph reversed primary" => "New Transformer.tx phases=1 windings=2 buses=(h.4.1, l.1.4) conns=(wye,wye) kvs=(6.35,0.23) kvas=(100,100) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n",
    "1ph reversed to ground" => "New Transformer.tx phases=1 windings=2 buses=(h.1.0, l.0.1) conns=(wye,wye) kvs=(6.35,0.23) kvas=(100,100) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n",
    "1ph reversed, grounded return" => "New Transformer.tx phases=1 windings=2 buses=(h.1.4, l.4.1) conns=(wye,wye) kvs=(6.35,0.23) kvas=(100,100) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n~ wdg=2 rneut=0.5\n",
    "3-winding, winding 2 reversed" => "New Transformer.tx phases=1 windings=3 buses=(h.1.4, m.4.1, l.1.4) conns=(wye,wye,wye) kvs=(6.35,0.23,0.23) kvas=(100,50,50) %Rs=(0.5,0.6,0.7) xhl=4 xht=5 xlt=3 $_POLARITY_EXC\n",
    "3-winding, winding 3 reversed" => "New Transformer.tx phases=1 windings=3 buses=(h.1.4, m.1.4, l.4.1) conns=(wye,wye,wye) kvs=(6.35,0.23,0.23) kvas=(100,50,50) %Rs=(0.5,0.6,0.7) xhl=4 xht=5 xlt=3 $_POLARITY_EXC\n",
    "Dy11 (leadlag=lead)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3, l.1.2.3.4) conns=(delta,wye) kvs=(11,0.4) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lead $_POLARITY_EXC\n",
    "Yd11 (leadlag=lead)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3.4, l.1.2.3) conns=(wye,delta) kvs=(11,0.4) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lead $_POLARITY_EXC\n",
    # OpenDSS refers leadlag to the higher-voltage winding: a step-up unit
    # (winding 1 the lower-voltage winding) is clock 11 under lag, 1 under lead.
    "step-up Dy, lag (clock 11)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3, l.1.2.3.4) conns=(delta,wye) kvs=(0.4,11) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lag $_POLARITY_EXC\n",
    "step-up Dy, lead (clock 1)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3, l.1.2.3.4) conns=(delta,wye) kvs=(0.4,11) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lead $_POLARITY_EXC\n",
    "step-up Yd, lag (clock 11)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3.4, l.1.2.3) conns=(wye,delta) kvs=(0.4,11) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lag $_POLARITY_EXC\n",
    "step-up Yd, lead (clock 1)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3.4, l.1.2.3) conns=(wye,delta) kvs=(0.4,11) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lead $_POLARITY_EXC\n",
    # No leadlag in the deck: OpenDSS's default, lag.
    "step-up Dy, default leadlag (clock 11)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3, l.1.2.3.4) conns=(delta,wye) kvs=(0.4,11) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n",
    "step-up Yd, default leadlag (clock 11)" => "New Transformer.tx phases=3 windings=2 buses=(h.1.2.3.4, l.1.2.3) conns=(wye,delta) kvs=(0.4,11) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n",
]

@testset "Coil polarity and leadlag clock against OpenDSS" begin
    aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4","n_ref"=>"0")
    for (label,deck) in _POLARITY_DECKS
        mktempdir() do dir
            p=joinpath(dir,"case.dss"); write(p,_POLARITY_HEAD*deck*"solve\n")
            OpenDSSDirect.dss("redirect \"$p\"")
            imported=from_dss(p)
            subtype,x=only([(st,r) for (st,g) in imported["transformer"] for (_,r) in g])
            inode,I=_interop_record_primitive(x,subtype)
            inode=[(b,get(aliases,t,t)) for (b,t) in inode]
            _interop_add_shunts!(I,inode,imported;aliases)
            reference=_interop_ods_primitive(inode)
            scale=norm(reference,Inf)
            @test norm(I-reference,Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL*scale
            # Counterfactual: the unreversed record (phase-first maps, or the
            # other of clocks 1 and 11) misses the oracle.
            plain=deepcopy(x)
            if subtype=="n_winding"
                for w in plain["windings"]; sort!(w["terminal_map"]); end
            else
                for side in ("from","to")
                    tm=plain["terminal_map_$side"]
                    plain["terminal_map_$side"]=length(tm)==2 ? sort(tm) : tm[[1,3,2,(4:length(tm))...]]
                end
            end
            _,P=_interop_record_primitive(plain,subtype)
            @test norm(P-I,Inf) > 1e3*ORACLE_YPRIM_TRANSFORMER_RTOL*scale
        end
    end
    # Loaded states: unbalanced loads behind a Dy11 unit and a reversed
    # single-phase unit, solved by the OPF and compared with OpenDSS.
    loaded=[
        "Dy11" => ("New Transformer.tx phases=3 windings=2 buses=(h.1.2.3, l.1.2.3.0) conns=(delta,wye) kvs=(11,0.4) kvas=(500,500) %Rs=(0.5,0.6) xhl=4 leadlag=lead $_POLARITY_EXC\n" *
            "new load.l1 phases=1 bus1=l.1.0 kv=.23 kw=40 kvar=10 model=1 vminpu=0 vmaxpu=2\n" *
            "new load.l2 phases=1 bus1=l.2.0 kv=.23 kw=15 kvar=5 model=1 vminpu=0 vmaxpu=2\n" *
            "new load.l3 phases=1 bus1=l.1.2 kv=.4 kw=20 kvar=2 model=1 vminpu=0 vmaxpu=2\n",
            "set voltagebases=[11,.4]\n"),
        "1ph reversed" => ("New Transformer.tx phases=1 windings=2 buses=(h.1.0, l.0.1) conns=(wye,wye) kvs=(6.35,0.23) kvas=(100,100) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n" *
            "new load.l1 phases=1 bus1=l.1.0 kv=.23 kw=30 kvar=8 model=1 vminpu=0 vmaxpu=2\n",
            "set voltagebases=[11,.4]\n"),
        # rneut on a reversed coil grounds its second conductor, the phase
        # end `a`; the load returns through it, so the earth current is the
        # load current.
        "1ph reversed rneut" => ("New Transformer.tx phases=1 windings=2 buses=(h.1.0, l.4.1) conns=(wye,wye) kvs=(6.35,0.23) kvas=(100,100) %Rs=(0.5,0.6) xhl=4 $_POLARITY_EXC\n" *
            "~ wdg=2 rneut=2 xneut=0.5\n" *
            "new load.l1 phases=1 bus1=l.4.0 kv=.23 kw=5 kvar=1 model=1 vminpu=0 vmaxpu=2\n",
            "set voltagebases=[11,.4]\nset tolerance=1e-12\n"),
    ]
    for (label,(body,bases)) in loaded, per_unit in (true,false)
        mktempdir() do dir
            p=joinpath(dir,"loaded.dss")
            write(p,_POLARITY_HEAD*body*bases*"calcvoltagebases\nset maxiterations=100\nsolve\n")
            OpenDSSDirect.dss("redirect \"$p\"")
            @test OpenDSSDirect.Solution.Converged()
            reference=node_voltages(OpenDSSDirect.Circuit.AllNodeNames(),OpenDSSDirect.Circuit.AllBusVolts();rename=lowercase)
            result=solve_opf(from_dss(p);optimizer=Ipopt.Optimizer,per_unit,
                solver_options=("print_level"=>0,"tol"=>1e-10,"constr_viol_tol"=>1e-10,"bound_relax_factor"=>0.))
            @test result["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
            candidate=collect_node_voltages("$bus.$(get(aliases,terminal,terminal))"=>complex(v["vr"],v["vi"])
                for (bus,values) in result["bus"] for (terminal,v) in values)
            extra=sort!([node for node in keys(candidate) if endswith(node,".n_ref") || endswith(node,".0") || startswith(node,"_pio_")])
            comparison=compare_node_voltages(reference,candidate;atol=LOADED_STATE_ATOL_V,rtol=UNEQUAL_LEG_STATE_RTOL,extra)
            voltage_comparison_ok(comparison) || @warn "$label per_unit=$per_unit: $(describe(comparison))"
            @test voltage_comparison_ok(comparison)
            if label == "1ph reversed rneut"
                # The only path from the coil's phase end is the grounding
                # branch, so its earth current is minus the load current.
                OpenDSSDirect.Circuit.SetActiveElement("Load.l1")
                i_load=OpenDSSDirect.CktElement.Currents()[1]
                g=result["transformer"]["tx"]["ground"]
                @test abs(complex(g["cg_r"],g["cg_i"])+i_load) <= UNEQUAL_LEG_STATE_RTOL*abs(i_load)
            end
        end
    end
end

# Zig-zag connections built from coils of different legs in series: each leg
# of the earthing unit is a single-phase unit from a phase to a midpoint (zig)
# and, reversed, from the neutral to the next leg's midpoint (zag); the Dzn
# unit adds a delta primary coil to every leg. Midpoints are buses' internal
# nodes 5-7, kept by number on import.
const _ZIGZAG_KV = round(0.4/3; digits=6)
const _ZIGZAG_EXC = "ppm_antifloat=0 %imag=0.5 %noloadloss=0.2"
_zigzag_leg(k) = (k, 4+k, 4+mod1(k-1,3))
const _ZIGZAG_DECKS = [
    "ZN earthing" => "New Transformer.t phases=3 windings=2 buses=(h.1.2.3, s.1.2.3) conns=(wye,delta) kvs=(11,0.4) kvas=(500,500) %Rs=(0.5,0.5) xhl=4 $_ZIGZAG_EXC\n" *
        join(["New Transformer.z$k phases=1 windings=2 buses=(s.$p.$m, s.4.$q) conns=(wye,wye) kvs=($_ZIGZAG_KV,$_ZIGZAG_KV) kvas=(50,50) %Rs=(0.4,0.4) xhl=3 $_ZIGZAG_EXC\n"
              for (k,(p,m,q)) in ((k,_zigzag_leg(k)) for k in 1:3)]),
    "Dzn" => join(["New Transformer.t$k phases=1 windings=3 buses=(h.$k.$(mod1(k+1,3)), s.$p.$m, s.4.$q) conns=(delta,wye,wye) kvs=(11,$_ZIGZAG_KV,$_ZIGZAG_KV) kvas=(100,100,100) %Rs=(0.4,0.5,0.5) xhl=3 xht=3.2 xlt=1.5 $_ZIGZAG_EXC\n"
              for (k,(p,m,q)) in ((k,_zigzag_leg(k)) for k in 1:3)]),
]

@testset "Zig-zag and earthing transformers against OpenDSS" begin
    aliases=Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4","n_ref"=>"0")
    head="Clear\nSet DefaultBaseFreq=50\nNew Circuit.c phases=3 bus1=h.1.2.3 basekv=11 pu=1 r1=0.01 x1=0.1 r0=0.01 x0=0.1\n"
    # A grounding resistor on the zig-zag neutral, a phase-to-ground load that
    # returns through it, a phase-to-neutral and a phase-to-phase load.
    loads="New Reactor.g phases=1 bus1=s.4 bus2=s.0 r=0.5 x=0.2\n" *
        "New Load.l1 phases=1 bus1=s.1.0 kv=0.23 kw=5 kvar=1.5 model=1 vminpu=0 vmaxpu=2\n" *
        "New Load.l2 phases=1 bus1=s.2.4 kv=0.23 kw=12 kvar=2 model=1 vminpu=0 vmaxpu=2\n" *
        "New Load.l3 phases=1 bus1=s.2.3 kv=0.4 kw=10 kvar=3 model=1 vminpu=0 vmaxpu=2\n" *
        "Set voltagebases=[11,0.4]\ncalcvoltagebases\nset tolerance=1e-12\nset maxiterations=100\nsolve\n"
    # Primitive admittance of one leg unit, with its core shunt, against the
    # one OpenDSS reports: a coil to an internal node, a reversed coil, and a
    # one-phase delta coil in a three-winding unit.
    legs=[
        "ZN leg" => "New Transformer.tx phases=1 windings=2 buses=(s.1.5, s.4.6) conns=(wye,wye) kvs=($_ZIGZAG_KV,$_ZIGZAG_KV) kvas=(50,50) %Rs=(0.4,0.4) xhl=3 $_ZIGZAG_EXC\n",
        "Dzn leg" => "New Transformer.tx phases=1 windings=3 buses=(h.1.2, s.1.5, s.4.7) conns=(delta,wye,wye) kvs=(11,$_ZIGZAG_KV,$_ZIGZAG_KV) kvas=(100,100,100) %Rs=(0.4,0.5,0.5) xhl=3 xht=3.2 xlt=1.5 $_ZIGZAG_EXC\n",
    ]
    for (label,deck) in legs
        mktempdir() do dir
            p=joinpath(dir,"leg.dss"); write(p,_POLARITY_HEAD*deck*"solve\n")
            OpenDSSDirect.dss("redirect \"$p\"")
            imported=from_dss(p)
            subtype,x=only([(st,r) for (st,g) in imported["transformer"] for (_,r) in g])
            inode,I=_interop_record_primitive(x,subtype)
            inode=[(b,get(aliases,t,t)) for (b,t) in inode]
            _interop_add_shunts!(I,inode,imported;aliases)
            reference=_interop_ods_primitive(inode)
            @test norm(I-reference,Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL*norm(reference,Inf)
        end
    end
    for (label,body) in _ZIGZAG_DECKS
        mktempdir() do dir
            p=joinpath(dir,"zigzag.dss"); write(p,head*body*loads)
            OpenDSSDirect.dss("redirect \"$p\"")
            @test OpenDSSDirect.Solution.Converged()
            reference=node_voltages(OpenDSSDirect.Circuit.AllNodeNames(),OpenDSSDirect.Circuit.AllBusVolts();rename=lowercase)
            net=from_dss(p)
            # The midpoints keep their node numbers and the case is coherent.
            @test issubset(["5","6","7"],net["bus"]["s"]["terminal_names"])
            codes=[f.code for f in analyze(net).findings]
            for code in ("E.CONN.SELF_LOOP","E.VOLT.LEVEL_MISMATCH","E.CONV.BUS_ROLE_CONFLICT","E.TMAP.WINDING_ROLES",
                         "W.INT.UNDETERMINED_WINDING_NODE")
                @test !(code in codes)
            end
            # Without a magnetizing branch the earthing unit's midpoints shift
            # together freely, and only they are reported. The Dzn primaries
            # fix their midpoints.
            pbare=joinpath(dir,"bare.dss")
            write(pbare,replace(head*body*loads,_ZIGZAG_EXC=>"ppm_antifloat=0 %imag=0 %noloadloss=0"))
            bare=from_dss(pbare)
            free=[f for f in analyze(bare).findings if f.code=="W.INT.UNDETERMINED_WINDING_NODE"]
            if label=="ZN earthing"
                @test length(free)==1 && sort(only(free).detail["terminals"])==[["s","5"],["s","6"],["s","7"]]
            else
                @test isempty(free)
            end
            for per_unit in (true,false)
                result=solve_opf(deepcopy(net);optimizer=Ipopt.Optimizer,per_unit,
                    solver_options=("print_level"=>0,"tol"=>1e-10,"constr_viol_tol"=>1e-10,"bound_relax_factor"=>0.))
                @test result["termination_status"] in ("LOCALLY_SOLVED","OPTIMAL")
                candidate=collect_node_voltages("$bus.$(get(aliases,terminal,terminal))"=>complex(v["vr"],v["vi"])
                    for (bus,values) in result["bus"] for (terminal,v) in values)
                extra=sort!([node for node in keys(candidate) if endswith(node,".n_ref") || endswith(node,".0") || startswith(node,"_pio_")])
                comparison=compare_node_voltages(reference,candidate;atol=LOADED_STATE_ATOL_V,rtol=UNEQUAL_LEG_STATE_RTOL,extra)
                voltage_comparison_ok(comparison) || @warn "$label per_unit=$per_unit: $(describe(comparison))"
                @test voltage_comparison_ok(comparison)
            end
        end
    end
end

@testset "Three-phase wye-bank legacy excitation compatibility (#279)" begin
    path=joinpath(@__DIR__,"data","transformer_interoperability","wye_bank.dss")
    for primary_tap in (.95,1.06), secondary_tap in (1.,1.03)
        source=read(path,String)*"\nedit transformer.tx wdg=1 tap=$primary_tap %noloadloss=.2 %imag=.4\nedit transformer.tx wdg=2 tap=$secondary_tap\nsolve\n"
        mktempdir() do dir
            p=joinpath(dir,"bank.dss");write(p,source)
            module_=PowerIO.parse(p)
            # PowerIO currently splits a Yy bank into separate single-phase
            # records. Exercise the supported multi-pair BMOPF representation
            # explicitly against the original PMD bank's voltage/power bases.
            net=_interop_case("delta_wye")
            x=_interop_tx(net,"delta_wye")
            x["terminal_map_from"]=["a","b","c","n"]
            net["transformer"]=Dict{String,Any}("single_phase"=>Dict{String,Any}("tx"=>x))
            BMOPFTools._normalize_transformer_no_load_shunts!(net,(;module_))
            coil_voltage=200/sqrt(3)*secondary_tap
            @test x["g_no_load"] ≈ .002*10000/coil_voltage^2
            @test x["b_no_load"] ≈ -.004*10000/coil_voltage^2
            # Legacy bank totals and the explicit per-coil representation must
            # have identical winding-2 admittance at arbitrary phase voltages.
            V=ComplexF64[110+3im,-50-95im,-60+92im,2+im]
            power=conj(complex(x["g_no_load"],x["b_no_load"]))/3 * sum(abs2.(V[1:3].-V[4]))
            @test real(power)>0 && imag(power)>0
        end
    end
end
