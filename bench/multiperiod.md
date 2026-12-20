# Multiperiod OPF scaling

`multiperiod.jl` times `solve_multiperiod_opf` on the repository's synthetic
feeder (`benchmark/cases.jl`, `synthetic_feeder`) with a day attached: every
load follows a residential shape, every generator's `p_max` a solar shape, the
source price a three-level tariff, and every 8th bus gets a 5 kVA, 10 kWh
battery with 95 % charge and discharge efficiency. Hourly shapes are held
within the hour for 15-minute steps. The shapes are the time-series tutorial's
illustrative profiles, not measured data. The script changes no package
default.

## Run

```sh
OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 \
  julia --project=test --startup-file=no bench/multiperiod.jl \
  --sizes 30,120 --horizons 24,96
```

It prints a Markdown table: Ipopt iterations, the number of model variables,
the time Ipopt reports (`solve_time`), and the total time of the call, which
adds building the joint model and extracting the period results. One small
case is solved first so that compilation is not timed.

## Recorded results

Recorded 2026-12-18 with Julia 1.12.6, Ipopt 1.17.3 (MUMPS), Apple M4, one
thread. Each row is a single run.

Before shared extraction (each period re-read the primal values and recomputed
the optimization profile of the whole joint model):

| buses | batteries | periods | status | iterations | variables | Ipopt s | total s | objective |
|---:|---:|---:|---|---:|---:|---:|---:|---:|
| 31 | 3 | 24 | LOCALLY_SOLVED | 19 | 14859 | 0.5 | 2.4 | 34.8642 |
| 31 | 3 | 96 | LOCALLY_SOLVED | 20 | 59427 | 1.6 | 19.3 | 34.8642 |
| 121 | 15 | 24 | LOCALLY_SOLVED | 19 | 59079 | 1.7 | 7.8 | 124.3860 |
| 121 | 15 | 96 | LOCALLY_SOLVED | 21 | 236271 | 8.1 | 109.2 | 124.3860 |

After (one read and one profile per solve, shared by the periods):

| buses | batteries | periods | status | iterations | variables | Ipopt s | total s | objective |
|---:|---:|---:|---|---:|---:|---:|---:|---:|
| 31 | 3 | 24 | LOCALLY_SOLVED | 19 | 14859 | 0.5 | 1.5 | 34.8642 |
| 31 | 3 | 96 | LOCALLY_SOLVED | 20 | 59427 | 2.2 | 5.6 | 34.8642 |
| 121 | 15 | 24 | LOCALLY_SOLVED | 19 | 59079 | 2.5 | 6.3 | 124.3860 |
| 121 | 15 | 96 | LOCALLY_SOLVED | 21 | 236271 | 13.0 | 27.8 | 124.3860 |

The iterations and objectives are the same in both tables; only the time
outside Ipopt changed. The Ipopt times of the second table are higher because
a test run shared the machine during it; compare the iteration counts, not
those times.

## Reading the results

- The iteration count barely moves with the size of the joint model: 19 to 21
  iterations from 15 thousand to 236 thousand variables.
- Before the change, the time outside Ipopt grew with the square of the
  number of periods: 101 s of the 109 s at 96 periods. After it, the time
  outside Ipopt is roughly proportional to the number of periods.

## Warm start from a per-period sweep: measured, not adopted

A primal start from solving each period on its own (with the batteries idle)
was tried before this benchmark was written. It did not reduce iterations: 20
against 19 on 31 buses × 24 periods, 22 against 21 on 121 × 96, at the cost of
one extra solve per period (16 s at 121 × 96). Adding Ipopt's
`warm_start_init_point = "yes"` with small `mu_init` and bound pushes made it
worse (41 and 444 iterations). An interior-point method moves a primal start
back into the interior, and the cold start already converges in about 20
iterations on these cases, so the package offers no warm-start option.

## Cost of the result options

Recorded 2026-12-18 on the same machine, after the price-pass change, on
121 buses × 96 periods (15-minute steps, 236 thousand variables). Each row is a
single run; Ipopt took 19–21 iterations and 6.9–7.4 s in every run.

| option | total s | over the plain call |
|---|---:|---:|
| none | 16.4 | — |
| `marginal_prices=true` | 18.3 | 1.9 s |
| `duals=true` | 22.8 | 6.4 s |
| `global_bound=true` | 258.6 | 242 s |

Outside Ipopt, the plain call spends about 45 % of its profile building the
96 period models, which grows linearly with the number of periods. The prices
and the duals table also grow linearly (duals: 1.2 s extra at 12 hourly
periods, 2.4 s at 24).

The global bound did not when this table was recorded: on the hourly 121-bus
case it took 8.9 s at 12 periods and 21.2 s at 24, and 259 s on the 96-period
case above. Its time went to the full-space stage
(`global_bound_full_space.jl`), which solved the whole factored block against
one dense column per kept coordinate coupled to it; both counts grow with the
horizon.

### Global bound after the per-component kept block (#809)

Recorded 2026-12-20 on the same machine and case, each row a single run. The
factored block of a multiperiod model is not connected (2,961 components at 96
periods), so the stage now solves each component against the kept coordinates
coupled to it only.

| periods | variables | kept coordinates | components | full-space stage s, before | after | plain call s | with `global_bound=true` s |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 12 (hourly) | 29,547 | 1,425 | 357 | 6.4 | 0.8 | 1.7 | — |
| 24 (hourly) | 59,079 | 2,865 | 729 | 17.5 | 1.0–1.2 | 3.4 | 5.9 |
| 96 (15 min) | 236,271 | 11,505 | 2,961 | ≈ 240 | 4.5 | 14.4 | 24.6 |

The lower bounds agree with the earlier ones to rounding (6 periods:
21.2497461700 before and after). The 12-period total is left out because that
run included compilation. Of the 10 s the bound adds at 96 periods, the stage
is 4.6 s; the rest is reading the model and propagating the box.

On these cases the estimate is above the default Ipopt point's objective by
about 1e-8 relative. That is the candidate's infeasibility, not the bound: the
point violates a variable bound by 1e-8 (Ipopt's `bound_relax_factor`).
Re-solved with `bound_relax_factor = 0` and tolerances of 1e-10 to 1e-12, the
objectives are 14.0200980802 (12 periods) and 124.3859956216 (24 periods),
above the bounds 14.0200979361 and 124.3859949282.
