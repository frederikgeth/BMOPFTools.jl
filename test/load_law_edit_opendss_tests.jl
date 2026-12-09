# OpenDSS oracle for LoadLawEdit (#416). The constant-power hand-built networks
# that mirror `pf_3ph_line.dss`, `pf_delta_load.dss` and the single-phase line
# receive the ZIP / exponential law by LoadLawEdit; the resulting voltages must
# match OpenDSS on the decks that declare the same loads with ZIPV (model=8) or
# exponential (model=4) laws. Every deck sets Vminpu=0 so that OpenDSS does not
# switch to constant impedance at low voltage, which BMOPF does not do.
# Requires opendss_oracle_helpers.jl (included by runtests.jl before this file).

_ll_to_constant_power(net) = (n = deepcopy(net); for l in values(n["load"])
    for k in ("model", "v_nom", "alpha_z", "alpha_i", "alpha_p", "beta_z", "beta_i",
              "beta_p", "gamma_p", "gamma_q")
        delete!(l, k)
    end
end; n)

@testset "LoadLawEdit against OpenDSS ZIPV and exponential loads" begin
    @testset "wye ZIP on a 4-wire line" begin
        net, mf = apply_scenario(_net_3ph_line(), [LoadLawEdit(law=:zip,
            alpha=(0.45, 0.25, 0.30), beta=(0.40, 0.30, 0.30), reference=:explicit, v_ref=240.0)])
        @test !isempty(mf.entries) && isempty(mf.edit_findings)   # the edit applied
        V_bm, slack_A = _bmopf_volts(net)
        @test slack_A < 1e-3
        _cmp_volts(_ods_volts(joinpath(_PF_CMP_DIR, "pf_zip_3ph.dss")), V_bm;
                   label="LoadLawEdit zip-3ph: ")
    end
    @testset "delta ZIP on a 4-wire line" begin
        net, mf = apply_scenario(_net_delta_load(), [LoadLawEdit(law=:zip,
            alpha=(0.45, 0.25, 0.30), beta=(0.40, 0.30, 0.30), reference=:explicit, v_ref=415.0)])
        @test !isempty(mf.entries) && isempty(mf.edit_findings)   # the edit applied
        V_bm, slack_A = _bmopf_volts(net)
        @test slack_A < 1e-3
        _cmp_volts(_ods_volts(joinpath(_PF_CMP_DIR, "pf_zip_delta.dss")), V_bm;
                   label="LoadLawEdit zip-delta: ")
    end
    @testset "single-phase exponential" begin
        net, mf = apply_scenario(_ll_to_constant_power(_net_exp_1ph()), [LoadLawEdit(
            law=:exponential, gamma_p=1.4, gamma_q=2.0, reference=:explicit, v_ref=240.0)])
        @test !isempty(mf.entries) && isempty(mf.edit_findings)   # the edit applied
        V_bm, slack_A = _bmopf_volts(net)
        @test slack_A < 1e-3
        _cmp_volts(_ods_volts(joinpath(_PF_CMP_DIR, "pf_exp_1ph.dss")), V_bm;
                   label="LoadLawEdit exp-1ph: ")
    end
end
