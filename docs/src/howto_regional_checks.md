# [Check a case against your region](@id howto-regional-checks)

Use this page when you know where a network is and want to compare its transformers,
conductors and load placement with what is usual there. By the end you can read which
comparisons ran, and what to check when one raises a Finding. You need a
case and its region. What the comparison rests on is explained in
[General and regional checks](@ref general-regional-checks).

## Set the region

Pass a two-letter country code, with a suffix for a state or a utility if there is
one. The Australian fixture has one transformer, built from the data of a Western Australian
unit:

```@example regional
using BMOPFTools

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                           "au_men_four_wire.json"))
report = analyze(net; region = "AU-WA")
for c in report.results[:regional_checks]["checks"]
    println(rpad(c["check"], 23), rpad(c["status"], 14), something(c["reason"], ""))
end
@assert report.results[:regional_checks]["checks"][1]["status"] == "checked" # hide
nothing # hide
```

The printed report shows the same above its first section. Read this block before you conclude
anything from missing Findings: here two checks did not decide anything. The case
has too few load buses for the placement check, and no earthing profile is selected.
A check can also run and find nothing to compare, which the counts show:

```@example regional
function regional_lines(report)
    lines = split(sprint(io -> render(report, io)), '\n')
    first_line = findfirst(l -> occursin("Regional checks:", l), lines)
    println(join(strip.(lines[first_line:first_line + 4]), "\n"))
end
regional_lines(report)
```

The transformer was compared, and the linecode was not, because its name contains no
standard conductor.

## Read a Finding

The transformer fits its region, so the comparison raises nothing. With its leakage reactances
three times as large, as after an error in the base, it does not:

```@example regional
reference_codes(report) = [f.code for f in report.findings if startswith(f.code, "W.PROV.XFMR")]
println("as built: ", reference_codes(report))

wrong = deepcopy(net)
unit = wrong["transformer"]["delta_wye"]["sub"]
unit["x_series_from"] *= 3
unit["x_series_to"] *= 3
checked = analyze(wrong; region = "AU-WA")
println("tripled:  ", reference_codes(checked))
println("no region: ", reference_codes(analyze(wrong)))
@assert isempty(reference_codes(report))                                                # hide
@assert Set(reference_codes(checked)) == Set(["W.PROV.XFMR_Z_ATYPICAL", "W.PROV.XFMR_XR_ATYPICAL"]) # hide
@assert isempty(reference_codes(analyze(wrong)))                                        # hide
nothing # hide
```

Without a region the error goes unreported, because no general check compares an
impedance with what is usual for the rating.

Check in this order when a comparison raises a Finding:

1. **The base.** Was the impedance converted with the rating and voltage of this
   transformer, and on the right side?
2. **The rating.** A wrong `s_rating` selects the wrong unit to compare with.
3. **The region.** An imported or older unit can differ from what is bought there today.
4. **The unit itself.** If its nameplate confirms the value, keep it and
   [accept the Finding](howto_accept_findings.md).

For a conductor, compare the name with the resistance: one of the two is wrong, or
the name means something else. [Rate lines from standard conductors](@ref howto-conductor-types)
works through one.

## When the region has no data

A region without data is reported, with the regions that have some:

```@example regional
regional_lines(analyze(net; region = "NZ"))
@assert analyze(net; region = "NZ").results[:regional_checks]["checks"][1]["status"] == "not_covered" # hide
nothing # hide
```

If another region's equipment is a fair comparison for your network, name that region yourself. You can do so for
one check, as its own key takes precedence over the shared region. `"none"` turns the
transformer or the conductor comparison off:

```@example regional
cfg = load_config()
cfg["provenance"]["region"] = "NZ"
cfg["provenance"]["transformer_reference"]["region"] = "AU-WA"
cfg["provenance"]["conductor_reference"]["region"] = "none"
mixed = analyze(net; config = cfg)
regional_lines(mixed)
@assert [c["status"] for c in mixed.results[:regional_checks]["checks"]][1:2] == ["checked", "skipped"] # hide
nothing # hide
```

For these two checks, a region without data is an error when it is written in the check's own
key. In the shared key it is not, because one region serves several checks. A `series` that
a region with data does not have is an error in both cases, so remove a check's `series` when you
change the region.

## Keep the region with the project

Write it in the TOML file that holds your other settings:

```@example regional
write("project.toml", """
[provenance]
region = "AU-WA"
""")
report = analyze(net; config = load_config("project.toml"))
println(report.results[:config]["overrides"])
@assert report.results[:regional_checks]["region"] == "AU-WA" # hide
rm("project.toml") # hide
nothing # hide
```

The report records it with the other overrides. The keyword and the file may both be
given when they agree; `analyze` refuses two different regions.

## Add an earthing practice

No region selects an earthing profile. Choose the document your network follows in
[Compare earthing with a design practice](@ref howto-earthing-profiles).
