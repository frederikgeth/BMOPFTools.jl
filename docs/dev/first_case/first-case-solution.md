# BMOPF Solution Profile: case_development_example

**Generated:** 2027-01-02 08:22:55  
**Status:** `LOCALLY_SOLVED`  
**Objective:** 1.9568  
**Solve time:** 0.003 s  
**Findings:** 0 errors · 0 warnings · 2 info  

---

## Verdict

**checks passed.** Primal feasibility: all assessed checks pass; objective: passed; optimality evidence: local screens; case binding: matched. 16 of 16 terminal balances assessed; 24 of 24 line end currents assessed; 3 of 3 derived currents assessed; 15 of 15 reported powers assessed.

Solver's claim: `LOCALLY_SOLVED`, primal status `FEASIBLE_POINT`.

| Check | Outcome | Rows assessed | Worst location | Residual | Tolerance |
|-------|---------|---------------|----------------|---------:|----------:|
| declared bounds and ratings | passed |  |  |  |  |
| source and ground references | passed |  |  |  |  |
| result consistency | passed |  |  |  |  |
| load setpoints and models | passed |  |  |  |  |
| aggregate power balance | passed |  |  |  |  |
| dc network | not applicable |  |  |  |  |
| terminal kcl | passed | 16 of 16 | bus 'joint' terminal '1' | 2.55e-11 A | 0.00801 A |
| ideal connections | not applicable |  |  |  |  |
| open switches | not applicable |  |  |  |  |
| line end currents | passed | 24 of 24 | line 'l2' conductor '1' (fr end) | 2.8e-11 A | 0.00801 A |
| transformer winding currents | not applicable |  |  |  |  |
| derived currents | passed | 3 of 3 | line 'l1' current into earth | 1.2e-15 A | 7.75e-5 A |
| device power | passed | 15 of 15 | line 'l3' loss | 5.02e-12 VA | 0.0169 VA |
| objective value | passed |  | objective | 2.22e-16 objective units | 1.96e-6 objective units |

- *dc network*: the case has nothing for this check
- *ideal connections*: the case has no ideal connections
- *open switches*: the case has no open switch conductors
- *transformer winding currents*: the case has no transformer winding currents

Optimality evidence: local screens.
Case binding: matched.

**Not assessed:** independent_loss_reconstruction, complete_limit_coverage, stationarity, global_optimality  
**Not applicable:** dc_network, ideal_connections, open_switches, transformer_winding_currents  

No entry here proves the candidate feasible: each check holds at the tolerances of `results[:verdict]["tolerances"]`. The operability certificate, where it holds, is a Float64 sufficient condition for the frozen-dispatch model only.

## 1. Solution Summary

| Field | Value |
|-------|-------|
| Status | `LOCALLY_SOLVED` |
| Total generation | 7.827 kW |
| Total load | 7.8 kW |
| Branch losses (P) | 27.1 W |
| Branch losses (Q) | 4.84 var |
| Branch losses / load | 0.3% |
| Active power balance error | 0.0 W |
| Reactive power balance error | 0.0 var |
| Max neutral shift | 0.352 V (bus `far`) |

Branch losses cover lines, transformers and DC branches. The active power balance error is generation − load − branch losses.

### Bound status

| Category | Violated | Active (≤1 %) |
|----------|:--------:|:-------------:|
| Voltage  | 0 | 0 |
| Thermal  | 0 | 0 |
| Generator| 0 | 0 |

## 2. Voltage by Galvanic Zone

Per-unit magnitudes are relative to each zone's own voltage base; volts are not comparable across transformer boundaries.

| St | Zone | V base | Buses | Vm min (pu) | Vm max (pu) | Max imbalance | Max neutral shift |
|:--:|------|-------:|------:|------------:|------------:|--------------:|------------------:|
| ✅ | `far` | 230.0 V | 4 | 0.995 (`far`) | 1.0 (`source`) | 0.2 % (`far`) | 0.35 V (`far`) |

### Per-bus detail

**Zone `far`** (base 230.0 V):

| St | Bus | Vm min (V) | Vm max (V) | Vm min (pu) | Vm max (pu) | Imbalance | Neutral |
|:--:|-----|-----------:|-----------:|------------:|------------:|----------:|--------:|
| ✅ | `far` | 228.8 | 229.2 | 0.995 | 0.997 | 0.2 % | 0.35 V |
| ✅ | `joint` | 229.1 | 229.4 | 0.996 | 0.997 | 0.1 % | 0.25 V |
| ✅ | `near` | 229.4 | 229.6 | 0.997 | 0.998 | 0.1 % | 0.16 V |
| ✅ | `source` | 230.0 | 230.0 | 1.0 | 1.0 | 0.0 % | — |

## 3. Optimization Profile

| Metric | Value |
|--------|-------|
| Variables | 76 |
| Equality constraints | 76 |
| Inequality constraints | 72 |
| Variables minus equalities (count proxy) | 0 |
| Active (binding) constraints | 0 |
| Any assessed inequality binds | false |
| Strict complementarity screen | true |
| Weakly active inequalities | 0 |
| Barrier iterations | 1 |
| Solve time (s) | 0.0025069713592529297 |

## 4. All Findings

- INFO `I.SOL.BINDING_SUMMARY`  
  Solution bound summary: 0 violation(s), 0 active constraint(s). Voltage: 0V / 0A. Thermal: 0V / 0A. Generator: 0V / 0A. IBR: 0V / 0A.
- INFO `I.SOL.NEUTRAL_SHIFT`  
  Maximum neutral terminal voltage: 0.35 V at bus 'far' — reflects the neutral shift under unbalanced loading.

