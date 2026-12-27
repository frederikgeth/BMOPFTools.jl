# Read cases and cache their compact form. Usage:
#   julia extract_corpus.jl <cache dir> <group> <file>...
# Files larger than the package fixtures are read-only inputs and stay outside this repository.
include("prototype.jl"); using .LPD, BMOPFTools, Serialization
cache, group = ARGS[1], ARGS[2]
for f in ARGS[3:end]
    name = group * "__" * replace(basename(f), r"\.bmopf\.json$|\.json$|\.dss$" => "")
    basename(f) in ("NetworkModel.bmopf.json", "Master.dss", "master.dss") && (name = group * "__" * basename(dirname(f)))
    out = joinpath(cache, name * ".jls"); isfile(out) && continue
    try
        net = endswith(f, ".dss") ? from_dss(f) : parse_bmopf(f)
        c = LPD.extract(net, name); serialize(out, c)
        println(name, " buses=", length(c.buses), " loads=", length(c.loads))
    catch err
        println("FAILED ", name, ": ", first(split(sprint(showerror, err), '\n')))
    end
end
