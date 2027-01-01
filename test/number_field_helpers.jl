# Where the numbers of a case are, and the values that stand in for one that cannot be
# read. Shared by the analysis and the solve tests of `validation/number_fields.jl`.

const NF_BAD = (nothing, "1", true, Any[nothing], Any["1"])
const NF_CODE = "E.SCHEMA.TYPE"

nf_number(x) = x isa Real && !(x isa Bool)
nf_numeric(v) = nf_number(v) || v isa AbstractVector && any(nf_number, v) && all(x -> nf_number(x) || x === nothing, v)

# The place of every numeric field of a case, as the keys that lead to it. Keys that
# begin with an underscore are the package's own.
function nf_places!(out, v, place=Any[])
    if nf_numeric(v)
        push!(out, place)
    elseif v isa AbstractDict
        foreach(k -> startswith(k, "_") || nf_places!(out, v[k], Any[place; k]), sort!(collect(keys(v))))
    elseif v isa AbstractVector
        foreach(i -> nf_places!(out, v[i], Any[place; i]), eachindex(v))
    end
    return out
end

# The same place for every element and every index: `transformer.n_winding.*.windings.#.v_nom`.
function nf_family(place)
    element = place[1] in ("meta", "extras") ? 0 : place[1] == "transformer" ? 3 : 2
    return join((i == element ? "*" : replace(string(k), r"\d+" => "#") for (i, k) in enumerate(place)), ".")
end

# A check in a long loop that says which item failed.
nf_ok(condition, item...) = condition || (@error "failed for" item; false)

nf_at(net, place) = foldl(getindex, place; init=net)
function nf_with(net, place, value)
    net = deepcopy(net)
    nf_at(net, place[1:end-1])[place[end]] = value
    return net
end
