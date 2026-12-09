# [Porting an OpenDSS feeder: what the profiler tells you](@id opendss-port)

This tutorial is for anyone bringing an OpenDSS model into BMOPFTools. You
import a small North American style OpenDSS deck and read the report in three
layers: what the import could not carry, what the profiler recognized, and what
looks like a tool default rather than data. Afterward you can read the report
of your own imported deck in the same order.

An OpenDSS model and a BMOPF case do not describe a network the same way.
OpenDSS has an implicit earth node, default values for almost every field, and
controls; BMOPF has explicit terminals and only what the data states. Porting
is therefore a translation, and the report is where the translation shows its
working. This page is executed when the documentation is built, on a deck that
ships with the package.

!!! note "Prerequisites"
    Only `BMOPFTools`. For the conversion rules themselves, see the
    [conversion guide](conversion.md).

## 1. The deck

A 12.47 kV source feeds two transformers: a three-phase delta-wye unit with a
416 V secondary, and a single-phase center-tapped unit with a 120/240 V
secondary, the North American service arrangement.

```@example port
using BMOPFTools

deck = joinpath(pkgdir(BMOPFTools), "test", "data", "pf_comparison",
                "pf_combined_3ph_split.dss")
for line in readlines(deck)
    startswith(line, "New ") && println(first(line, 100))
end
```

```@example port
net = from_dss(deck)
println(sort(collect(keys(net["bus"]))))
report = analyze(net)
println(length(errors(report)), " errors, ", length(warnings(report)), " warnings, ",
        length(infos(report)), " infos")
@assert isempty(errors(report)) # hide
nothing # hide
```

Note the extra bus. The importer represents the OpenDSS source as an ideal
voltage behind its series impedance, which needs a bus of its own
(`_pio_vsource_source_emf`) and a short line (`_pio_vsource_source_impedance`).
The deck declares `model=ideal`, which in OpenDSS still keeps a very small
series impedance, so the line is nearly a short circuit rather than absent:

```@example port
src_line = net["line"]["_pio_vsource_source_impedance"]
lc = net["linecode"][src_line["linecode"]]
x_src = lc["X_series_1_1"] * src_line["length"]
println("source reactance per phase: ", round(1e3 * x_src, digits = 2), " mΩ")
@assert 1e-3 < x_src < 2e-3 # hide
nothing # hide
```

## 2. Layer one: what the import could not carry

Findings whose code does not start with `E.`, `W.` or `I.` come from the
importer ([PowerIO](https://powerio.dev)), not from this package. Their first
part names the stage that raised them.

```@example port
ours(f) = first(f.code, 2) in ("E.", "W.", "I.")
for f in report.findings
    ours(f) && continue
    println(rpad(f.code, 34), first(f.message, 95))
end
dropped = Set(a["field"] for f in report.findings if f.code == "EMIT.BMOPF.FIELD_DROPPED" for a in f.detail["attributions"]) # hide
@assert dropped == Set(["kv", "phases", "basemva", "nominal_phase_kv"]) # hide
nothing # hide
```

Each line is a difference between the two formats, not an error in your data:

- `EMIT.BMOPF.FIELD_DROPPED`: a field with no place in the target: here the
  load `kv` and `phases` fields and the source `basemva` and
  `nominal_phase_kv`. The full list is in `net["_meta"]["powerio_warnings"]`.
- `EMIT.BMOPF.VALUE_SUBSTITUTED`: OpenDSS loads switch model outside a voltage
  band (`Vminpu`/`Vmaxpu`); BMOPF has one load law, so the nominal law is kept.
  This deck sets `Vminpu=0 Vmaxpu=2` on every load, so OpenDSS never leaves the
  nominal law in practice and the substitution changes nothing here.
- `EMIT.BMOPF.RETAINED_SOURCE_ONLY`: data kept under `extras` because the
  target subtype has no slot for it: here the no-load shunt of both
  transformers, the delta-wye `t3` and the center-tapped `tsp`.

Read this layer once and decide whether anything dropped matters for your
study. On a deck with a real voltage band, the load model switch would be a
modeling decision to make now, not something the solver will tell you later.

## 3. Layer two: what the profiler recognized

```@example port
conn = report.results[:connectivity]
for z in sort(conn["zones"], by = z -> z["label"])
    println(rpad(z["label"], 26), rpad(z["topology"], 13), z["phases"])
end
levels = report.results[:voltage_levels]["bus_voltage_map"]
println(Dict(b => round(Int, v) for (b, v) in levels))
@assert length(conn["zones"]) == 3 # hide
@assert only(z for z in conn["zones"] if z["label"] == "lvsp")["topology"] == "split_phase" # hide
@assert round(Int, levels["lv3"]) == 240 && round(Int, levels["lvsp"]) == 120 # hide
nothing # hide
```

Three zones: the 12.47 kV source side, the three-phase 416 V secondary
(240 V per phase), and the split-phase service at 120 V per leg. The
split-phase zone is announced explicitly:

```@example port
for f in report.findings
    f.code == "I.PROV.SPLIT_PHASE_ZONE" && println(f.message)
end
```

OpenDSS writes the earth as node `0`; this deck uses node `4` for the neutral,
a common convention but not an OpenDSS rule. After import they are separate
named terminals, and you can see which is which:

```@example port
for id in ("src", "lv3", "lvsp")
    b = net["bus"][id]
    println(rpad(id, 6), b["terminal_names"], "  grounded: ",
            get(b, "perfectly_grounded_terminals", String[]))
end
```

`n` is the neutral (node 4 of the deck). On the source bus, `n_ref` is what OpenDSS
node 0 became where a device was connected to it: a perfectly grounded
terminal, the earth reference itself and not a conductor. The grounding
reactors of the deck (`Reactor.grnd_*`) became finite shunts from each neutral
to earth, with the resistances the deck gives: 1 mΩ at `lv3` and `lvsp`, and
0.1 µΩ at the source:

```@example port
g = report.results[:provenance]["grounding"]
println("buses with a neutral: ", g["n_buses_with_neutral"],
        ", earthing points: ", g["n_grounding_points"], ", floating: ", g["n_floating"])
for (id, s) in sort(collect(net["shunt"]), by = first)
    length(s["terminal_map"]) == 1 &&
        println(rpad(id, 12), s["bus"], ".", s["terminal_map"][1], "  ", round(1 / s["G_1_1"], sigdigits = 2), " Ω")
end
@assert g["n_floating"] == 0 # hide
nothing # hide
```

## 4. Layer three: defaults that look like data

OpenDSS fills in a value for every field you leave out. After conversion those
values look exactly like data. The profiler fingerprints the common ones.

```@example port
for f in report.findings
    startswith(f.code, "I.PROV.DSS_DEFAULT") && println(f.code, "\n    ", f.message)
end
@assert length(only(f for f in report.findings if f.code == "I.PROV.DSS_DEFAULT_KV").detail["components"]) == 2 # hide
nothing # hide
```

`I.PROV.DSS_DEFAULT_KV` says two components sit exactly at 12.47 kV, an OpenDSS
default. Here the value is correct: this is a 12.47 kV feeder, a common North
American primary voltage. The finding is a prompt to check, and the check takes
a second. On a European or Australian case the same finding would be a strong
sign that a `kv` was never set.

Once you have checked it, record the decision rather than switching the
fingerprint off, as in [Accept and track findings](howto_accept_findings.md).
Record the evidence with it, so that a new component at 12.47 kV reopens the
question:

```@example port
kv = only(f for f in report.findings if f.code == "I.PROV.DSS_DEFAULT_KV")
decision = (code = kv.code, components = kv.detail["components"],
            reason = "12.47 kV is the design primary voltage of this feeder.")
covered(f) = f.code == decision.code && f.detail["components"] == decision.components
println(covered(kv) ? "covered by the recorded decision" : "new evidence: review again")
```

The `kv_v` entry in the [thresholds](howto_thresholds.md) serves a different
purpose: set it to the voltage your own tool chain fills in by default, so that
value is the one fingerprinted.

## 5. What is left to do

```@example port
for f in warnings(report)
    ours(f) && println(f.code, "\n    ", first(f.message, 150))
end
@assert [f.code for f in warnings(report) if ours(f)] == ["W.PROV.I_MAX_ABSENT"] # hide
@assert only(f for f in warnings(report) if ours(f)).detail["lines"] == ["_pio_vsource_source_impedance"] # hide
nothing # hide
```

The line that models the source impedance has no current rating, which is
expected: it stands for the source's internal impedance, not a conductor.
Real lines without a rating would be a gap
to fill before an OPF, since no thermal limit is enforced on them. The case
also has no voltage limits and no priced generation yet:

```@example port
for f in infos(report)
    f.code in ("I.PRE.NO_VOLT_BOUNDS", "I.BENCH.AUGMENTATION") && println(first(f.message, 140))
end
```

Those are the job of [case augmentation](augmentation.md), not of the import.

This deck has no controls. On a deck that has them, regulator and capacitor
controls have no counterpart in the case: a regulator arrives as a fixed-tap
transformer, and `W.PROV.REGULATOR_PATTERN` flags transformers that look like
one.

## Next steps

See [System types and regional practice](tutorial_system_types.md) for the
split-phase and bank arrangements, and the
[utility-data end-to-end tutorial](tutorial_end_to_end.md) for a full feeder.
