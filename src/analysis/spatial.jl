# Descriptive geometry only. A field named longitude/latitude is not evidence
# of WGS84: sideload_coordinates! also copies arbitrary OpenDSS x/y verbatim.

function _spatial_point(x, y)
    (x isa Real && y isa Real && !(x isa Bool) && !(y isa Bool) &&
     isfinite(x) && isfinite(y)) || return nothing
    # Signed zero denotes the same position and must hash into the same group.
    point = (iszero(x) ? 0.0 : Float64(x), iszero(y) ? 0.0 : Float64(y))
    all(isfinite, point) ? point : nothing
end

function _spatial_length(value)
    value isa Real && !(value isa Bool) && isfinite(value) && value >= 0 || return nothing
    converted = Float64(value)
    isfinite(converted) ? converted : nothing
end

function _spatial_route_length(route)
    route === nothing && return (status="inapplicable", reason="no_route", length=nothing)
    get(route, "basis", nothing) == "WGS84_geodesic_polyline" ||
        return (status="inapplicable", reason="unsupported_route_basis", length=nothing)
    raw = get(route, "coordinates", nothing)
    raw isa AbstractVector && length(raw) >= 2 ||
        return (status="indeterminate", reason="invalid_route_coordinates", length=nothing)
    points = Tuple{Float64,Float64}[]
    for vertex in raw
        vertex isa AbstractVector && length(vertex) >= 2 ||
            return (status="indeterminate", reason="invalid_route_vertex", length=nothing)
        p = _spatial_point(vertex[1], vertex[2])
        _wgs84_point(p) || return (status="indeterminate", reason="invalid_route_vertex", length=nothing)
        push!(points, p)
    end
    distance = sum(_spatial_haversine(points[i-1], points[i]) for i in 2:length(points))
    (status="passed", reason="valid_wgs84_polyline", length=distance)
end

# The `[spatial]` keys that set the W.GEO.* rules, merged over the packaged
# defaults. Returns `(thresholds, invalid)`: `invalid` names every key whose
# value is not a finite non-negative number (or, for a count, an integer >= 1).
const _SPATIAL_THRESHOLD_FLOATS = ("length_tolerance_floor_m", "length_tolerance_fraction",
    "chord_excess_factor", "chord_excess_margin_m", "route_gap_floor_m", "route_gap_chord_fraction",
    "length_scale_min_chord_m", "length_scale_tolerance", "length_scale_bulk_tolerance",
    "length_scale_min_agreeing_fraction", "outlier_min_distance_m", "outlier_p90_factor")
const _SPATIAL_THRESHOLD_COUNTS = ("length_scale_min_lines", "outlier_min_buses")

function _spatial_thresholds(config)
    options = _config_section(config, "spatial")
    invalid = String[]
    vals = Pair{Symbol,Any}[]
    for key in _SPATIAL_THRESHOLD_FLOATS
        v = options[key]
        ok = v isa Real && !(v isa Bool) && isfinite(v) && v >= 0
        ok ? push!(vals, Symbol(key) => Float64(v)) : push!(invalid, "spatial.$key")
    end
    for key in _SPATIAL_THRESHOLD_COUNTS
        v = options[key]
        ok = v isa Integer && !(v isa Bool) && v >= 1
        ok ? push!(vals, Symbol(key) => Int(v)) : push!(invalid, "spatial.$key")
    end
    ((; vals...), invalid)
end

const _SPATIAL_DEFAULT_THRESHOLDS = first(_spatial_thresholds(_PACKAGED_DEFAULTS))

# "5" for 5.0, so rule strings read the same as the documented defaults.
_spatial_number(x::Real) = isinteger(x) ? string(Int(x)) : string(x)
_spatial_percent(x::Real) = _spatial_number(round(100 * x, sigdigits=6))

function _spatial_length_comparison(a, b; lower_bound=false, unavailable="indeterminate",
                                    thresholds=_SPATIAL_DEFAULT_THRESHOLDS)
    if a === nothing || b === nothing
        return Dict{String,Any}("status" => unavailable, "tolerance_m" => nothing,
                               "difference_m" => nothing)
    end
    tolerance = _spatial_length_tolerance(b, thresholds)
    failed = lower_bound ? a + tolerance < b : abs(a - b) > tolerance
    Dict{String,Any}("status" => failed ? "failed" : "passed",
        "tolerance_m" => tolerance, "difference_m" => a - b)
end

_spatial_length_tolerance(reference, th) =
    max(th.length_tolerance_floor_m, th.length_tolerance_fraction * reference)

function _spatial_line_context(id, line, chord, metric_status, th=_SPATIAL_DEFAULT_THRESHOLDS)
    meta = get(line, "meta", nothing)
    meta = meta isa AbstractDict ? meta : Dict()
    declared = _spatial_length(get(line, "length", nothing))
    physical = _spatial_length(get(meta, "physical_length_m", nothing))
    regularized = get(meta, "electrical_length_regularized", false)
    # An invalid explicit physical length or regularization flag must not fall
    # back to a physical interpretation of the electrical declaration.
    basis = haskey(meta, "physical_length_m") ? "physical_length_m" :
        regularized === false ? "declared_length" : "unavailable"
    comparison = basis == "physical_length_m" ? physical :
        basis == "declared_length" ? declared : nothing
    route = _spatial_route(line)
    geometry = haskey(meta, "route_geometry") && route === nothing ?
        (status="indeterminate", reason="invalid_route_object", length=nothing) : _spatial_route_length(route)
    stored_route = route === nothing ? nothing : _spatial_length(get(route, "length_m", nothing))
    chord_check = _spatial_length_comparison(comparison, chord; lower_bound=true, unavailable=metric_status,
        thresholds=th)
    chord_check["basis"] = basis
    route_check = _spatial_length_comparison(stored_route, geometry.length;
        unavailable=geometry.status == "inapplicable" ? "inapplicable" : "indeterminate", thresholds=th)
    physical_route_check = _spatial_length_comparison(comparison, geometry.length;
        unavailable=geometry.status == "inapplicable" ? "inapplicable" : "indeterminate", thresholds=th)
    declared_physical_check = _spatial_length_comparison(declared, physical;
        unavailable=haskey(meta, "physical_length_m") ? "indeterminate" : "inapplicable", thresholds=th)
    tags = String[]
    for (tag, check) in (("shorter_than_chord", chord_check),
                         ("stored_route_length_mismatch", route_check),
                         ("physical_route_length_mismatch", physical_route_check),
                         ("declared_physical_length_mismatch", declared_physical_check))
        check["status"] == "failed" && push!(tags, tag)
    end
    # Far above the chord with no route of matching length to account for it:
    # sag and street routing lengthen a line, but not several times over.
    excess_threshold = chord === nothing ? nothing :
        _chord_excess_threshold(chord, th)
    route_explains = geometry.length !== nothing && physical_route_check["status"] == "passed"
    far_longer = comparison !== nothing && excess_threshold !== nothing &&
        comparison > excess_threshold && !route_explains
    far_longer && push!(tags, "far_longer_than_chord")
    regularized === true && push!(tags, "regularized_electrical_length")
    geometry.status == "indeterminate" && push!(tags, "invalid_route_geometry")
    route !== nothing && haskey(route, "length_m") && stored_route === nothing &&
        push!(tags, "invalid_route_length")
    (declared === nothing || (haskey(meta, "physical_length_m") && physical === nothing) ||
        !(regularized isa Bool)) && push!(tags, "invalid_length_declaration")
    Dict{String,Any}("line_id" => string(id),
        "bus_from" => get(line, "bus_from", nothing), "bus_to" => get(line, "bus_to", nothing),
        "declared_length_m" => declared, "physical_length_m" => physical,
        "comparison_length_m" => comparison, "comparison_basis" => basis,
        "electrical_length_regularized" => regularized isa Bool ? regularized : nothing,
        "length_scales_impedance" => _length_scales_impedance(line),
        "chord_m" => chord, "stored_route_length_m" => stored_route,
        "recomputed_route_length_m" => geometry.length,
        "route_geometry_status" => geometry.status, "route_geometry_reason" => geometry.reason,
        "chord_excess_threshold_m" => excess_threshold,
        "chord_check" => chord_check, "route_length_check" => route_check,
        "physical_route_check" => physical_route_check, "declared_physical_check" => declared_physical_check,
        "contexts" => tags,
        "source_references" => Dict(k => meta[k] for k in ("raw_key", "raw_layer", "source_entity_id") if haskey(meta, k)))
end

# Whether `_spatial_line_context` has nothing to report on a line: without metadata there
# is only the declared length to compare with the chord. Such a line has no context tag,
# and only the first of its four comparisons applies.
function _has_plain_length(line, declared, chord, th)
    haskey(line, "meta") && return false
    declared === nothing && return false
    chord === nothing && return true
    return declared + _spatial_length_tolerance(chord, th) >= chord && declared <= _chord_excess_threshold(chord, th)
end

_chord_excess_threshold(chord, th) =
    max(th.chord_excess_factor * chord, chord + th.chord_excess_margin_m)

_length_scales_impedance(line) = haskey(line, "linecode") || haskey(line, "geometry")

# `rows` are the contexts of the lines that are not plain, and `plain` counts the plain
# lines by the status of their chord comparison.
function _spatial_length_summary(rows, plain, th=_SPATIAL_DEFAULT_THRESHOLDS)
    status_counts = Dict{String,Any}()
    for key in ("chord_check", "route_length_check", "physical_route_check", "declared_physical_check")
        counts = Dict(status => 0 for status in ("passed", "failed", "indeterminate", "inapplicable"))
        for row in rows
            counts[row[key]["status"]] += 1
        end
        for (status, n) in plain
            counts[key == "chord_check" ? status : "inapplicable"] += n
        end
        status_counts[key] = counts
    end
    counts = Dict{String,Int}()
    witnesses = Dict{String,Any}[]
    selected = Dict{String,Int}()
    for row in sort(rows, by=r -> r["line_id"])
        tags = row["contexts"]
        for tag in tags
            counts[tag] = get(counts, tag, 0) + 1
        end
        any(tag -> get(selected, tag, 0) < 5, tags) || continue
        push!(witnesses, row)
        for tag in tags
            selected[tag] = get(selected, tag, 0) + 1
        end
    end
    Dict{String,Any}("n_lines" => length(rows) + sum(values(plain); init=0), "comparison_status_counts" => status_counts,
        "context_counts" => counts, "witnesses" => witnesses, "witnesses_per_context_limit" => 5,
        "tolerance" => "max($(_spatial_number(th.length_tolerance_floor_m)) m, " *
            "$(_spatial_percent(th.length_tolerance_fraction))% of reference distance)",
        "caution" => "Physical length metadata takes precedence over declared electrical length. Regularized electrical length alone has no physical interpretation. Route agreement is internal consistency, not independent confirmation of surveyed geometry.")
end

_wgs84_point(p) = p !== nothing && -180 <= p[1] <= 180 && -90 <= p[2] <= 90

# Known unit factors between a declared length and the bus-to-bus distance.
# `factor` is length ÷ distance when the named slip is present.
const _SPATIAL_LENGTH_SCALE_FACTORS = (
    (0.001, "lengths look like kilometers stored where meters are expected"),
    (1000.0, "lengths look like meters while positions are 1000 times closer (kilometer coordinates declared as meters, or millimeter lengths)"),
    (1 / 0.3048, "lengths look like feet stored where meters are expected"),
    (0.3048, "positions look like feet declared as meters"),
    (1 / 304.8, "lengths look like kilofeet stored where meters are expected"),
    (1 / 1609.344, "lengths look like miles stored where meters are expected"),
)

# Network-level reading of the length/distance ratio. Individual lines differ
# from their chord for good reasons (sag, routing along streets); a ratio that
# sits on a unit factor across the whole network is a unit, not a route.
function _spatial_length_scale(chord_rows, th=_SPATIAL_DEFAULT_THRESHOLDS)
    min_lines = th.length_scale_min_lines
    min_chord_m = th.length_scale_min_chord_m
    tolerance = th.length_scale_tolerance
    ratios = sort!(Float64[r.length / r.chord for r in chord_rows
                           if r.chord >= min_chord_m && r.length > 0])
    out = Dict{String,Any}("status" => "indeterminate", "reason" => "too_few_lines",
        "n_lines" => length(ratios), "min_lines" => min_lines, "min_chord_m" => min_chord_m,
        "tolerance" => tolerance, "bulk_tolerance" => th.length_scale_bulk_tolerance,
        "min_agreeing_fraction" => th.length_scale_min_agreeing_fraction,
        "median_length_to_chord" => nothing, "factor" => nothing, "reading" => nothing,
        "length_basis" => "the per-line comparison length: meta.physical_length_m when declared, " *
            "else the declared length unless it is regularized or an inline-impedance placeholder")
    length(ratios) >= min_lines || return out
    n = length(ratios)
    med = isodd(n) ? ratios[(n + 1) ÷ 2] : (ratios[n ÷ 2] + ratios[n ÷ 2 + 1]) / 2
    out["median_length_to_chord"] = med
    out["status"] = "passed"; out["reason"] = "no_unit_factor_matched"
    for (factor, reading) in _SPATIAL_LENGTH_SCALE_FACTORS
        abs(med / factor - 1) <= tolerance || continue
        # The bulk must agree, not only the median.
        agree = count(r -> abs(r / factor - 1) <= th.length_scale_bulk_tolerance, ratios)
        agree >= th.length_scale_min_agreeing_fraction * n || continue
        out["status"] = "suspect"; out["reason"] = "unit_factor_matched"
        out["factor"] = factor; out["reading"] = reading
        out["fraction_agreeing"] = agree / n
        break
    end
    out
end

# Buses whose position cannot belong to the network it is drawn in: the
# geographic origin (0, 0), a common placeholder for "no position", and
# positions far outside the extent of all the others.
function _spatial_coordinate_outliers(metric_coords, raw_coords, kind, th=_SPATIAL_DEFAULT_THRESHOLDS)
    min_buses = th.outlier_min_buses
    out = Dict{String,Any}("buses" => String[], "reasons" => Dict{String,Any}(),
        "n_assessed" => length(metric_coords), "min_buses" => min_buses,
        "rule" => "geographic (0, 0); or farther from the median position than " *
            "max($(_spatial_number(th.outlier_min_distance_m / 1000)) km, " *
            "$(_spatial_number(th.outlier_p90_factor)) x the 90th-percentile distance)")
    ids = sort!(collect(keys(metric_coords)))
    reasons = Dict{String,Any}()
    if kind == "wgs84"
        for id in ids
            p = metric_coords[id]
            p == (0.0, 0.0) && (reasons[id] = Dict{String,Any}("reason" => "null_island"))
        end
    end
    placed = [id for id in ids if !haskey(reasons, id)]
    if length(placed) >= min_buses
        mid(v) = (s = sort(v); s[(length(s) + 1) ÷ 2])
        center = (mid([metric_coords[id][1] for id in placed]), mid([metric_coords[id][2] for id in placed]))
        dist = Dict(id => _coordinate_distance(metric_coords[id], center, kind) for id in placed)
        finite = sort!(Float64[d for d in values(dist) if d !== nothing])
        if !isempty(finite)
            p90 = finite[clamp(round(Int, 1 + (length(finite) - 1) * 0.9), 1, length(finite))]
            limit = max(th.outlier_min_distance_m, th.outlier_p90_factor * p90)
            out["extent_p90_m"] = p90; out["limit_m"] = limit
            for id in placed
                d = dist[id]
                d !== nothing && d > limit && (reasons[id] = Dict{String,Any}(
                    "reason" => "far_from_network", "distance_from_median_m" => d))
            end
        end
    end
    out["buses"] = sort!(collect(keys(reasons)))
    out["reasons"] = reasons
    out
end

# A coordinate-free case may still carry PowerIO's GeoLayer in extras.geojson.
# Say so instead of silently treating the case as coordinate-free; applying the
# layer stays an explicit sideload_geolayer! call.
function _spatial_unapplied_geolayer(net)
    extras = get(net, "extras", nothing)
    layer = extras isa AbstractDict ? get(extras, "geojson", nothing) : nothing
    (layer isa AbstractDict && get(layer, "type", nothing) == "FeatureCollection") || return nothing
    features = get(layer, "features", nothing)
    geo = get(layer, "powerio_geo", nothing)
    Dict{String,Any}("status" => "indeterminate", "reason" => "unapplied_geolayer",
        "analysis_performed" => false,
        "geolayer" => Dict{String,Any}("path" => "extras.geojson",
            "n_features" => features isa AbstractVector ? length(features) : nothing,
            "space" => geo isa AbstractDict ? get(geo, "space", nothing) : nothing,
            "crs" => geo isa AbstractDict ? get(geo, "crs", nothing) : nothing),
        "caution" => "Buses carry no coordinate fields, but extras.geojson holds a GeoJSON " *
            "GeoLayer. Apply it explicitly with sideload_geolayer!(net) before analysis to " *
            "enable spatial checks; no geographic checks were run.")
end

function _spatial_haversine(a, b)
    lon1, lat1 = deg2rad(a[1]), deg2rad(a[2])
    lon2, lat2 = deg2rad(b[1]), deg2rad(b[2])
    h = sin((lat2 - lat1) / 2)^2 + cos(lat1) * cos(lat2) * sin((lon2 - lon1) / 2)^2
    2 * 6_371_008.8 * asin(sqrt(clamp(h, 0.0, 1.0)))
end

function _spatial_quantiles(values::Vector{Float64})::Dict{String,Any}
    isempty(values) && return Dict{String,Any}("n" => 0)
    sorted = sort(values)
    at(p) = sorted[clamp(round(Int, 1 + (length(sorted) - 1) * p), 1, length(sorted))]
    Dict{String,Any}("n" => length(sorted), "p50" => at(0.5),
                     "p95" => at(0.95), "p99" => at(0.99), "max" => last(sorted))
end

function _spatial_crs_declaration(net)
    meta = get(net, "meta", nothing)
    for source in (net, meta)
        source isa AbstractDict || continue
        for key in ("coordinate_reference_system", "crs", "coordinate_system")
            value = get(source, key, nothing)
            value === nothing && continue
            if value isa AbstractDict
                value = get(value, "epsg", get(value, "code", get(value, "name", nothing)))
            end
            value === nothing || return string(value)
        end
    end
    nothing
end

function _spatial_is_wgs84(crs::AbstractString)
    token = lowercase(replace(strip(crs), r"[\s_\-]" => ""))
    token in ("epsg:4326", "4326", "wgs84", "ogc:crs84", "crs84")
end

function _spatial_route(line)
    meta = get(line, "meta", nothing)
    meta isa AbstractDict || return nothing
    route = get(meta, "route_geometry", nothing)
    route isa AbstractDict ? route : nothing
end

function _spatial_route_ends(route)
    points = get(route, "coordinates", nothing)
    points isa AbstractVector && length(points) >= 2 || return nothing
    first_pt = first(points); last_pt = last(points)
    first_pt isa AbstractVector && length(first_pt) >= 2 || return nothing
    last_pt isa AbstractVector && length(last_pt) >= 2 || return nothing
    a = _spatial_point(first_pt[1], first_pt[2])
    b = _spatial_point(last_pt[1], last_pt[2])
    a === nothing || b === nothing ? nothing : (a, b)
end

function _spatial_route_matches(a, b, ends)
    ends === nothing && return false
    p, q = ends
    near(x, y) = max(abs(x[1] - y[1]), abs(x[2] - y[2])) <= 1e-5
    (near(a, p) && near(b, q)) || (near(a, q) && near(b, p))
end

# Read endpoint declarations without decoding electrical transformer parameters.
# Preserve winding order and missing entries so partial geometry is never passed
# off as the extent of the entire device.
function _spatial_transformer_buses(t, subtype)
    t isa AbstractDict || return Any[]
    if subtype in WINDING_LIST_SUBTYPES
        ws = get(t, "windings", nothing)
        ws isa AbstractVector || return Any[]
        return Any[w isa AbstractDict ? get(w, "bus", nothing) : nothing for w in ws]
    end
    Any[get(t, "bus_from", nothing), get(t, "bus_to", nothing)]
end

function _spatial_coincidence(net, coords, level_by_bus, crs_status; excluded=Set{String}())
    # Equality is descriptive even without a metric CRS. Never mix x/y and
    # longitude/latitude field families or silently snap almost-equal positions.
    groups = Dict{Tuple{String,Float64,Float64},Vector{String}}()
    for (id, p) in coords
        id in excluded && continue
        crs_status == "declared_wgs84" && !_wgs84_point(p) && continue
        push!(get!(groups, ("longitude_latitude", p...), String[]), id)
    end
    for (id, bus) in get(net, "bus", Dict())
        string(id) in excluded && continue
        bus isa AbstractDict || continue
        # A bus with lon/lat fields uses that family, including invalid pairs.
        any(k -> haskey(bus, k), ("longitude", "latitude")) && continue
        p = _spatial_point(get(bus, "x", nothing), get(bus, "y", nothing))
        p === nothing && continue
        push!(get!(groups, ("xy", p...), String[]), string(id))
    end
    eligible = sum(length, values(groups); init=0)
    filter!(kv -> length(last(kv)) > 1, groups)
    members = sort!([sort!(ids) for ids in values(groups)], by=first)
    group_of = Dict(id => i for (i, ids) in enumerate(members) for id in ids)
    point_of = Dict(first(sort(ids)) => key for (key, ids) in groups)
    contexts = [Set{String}() for _ in members]
    references = [Dict{String,Any}[] for _ in members]
    reference_counts = zeros(Int, length(members))
    function record!(kind, id, buses, ports; state=nothing)
        ids = unique(String[b for b in buses if b isa AbstractString])
        by_group = Dict{Int,Int}()
        for bus in ids
            i = get(group_of, bus, 0)
            i == 0 || (by_group[i] = get(by_group, i, 0) + 1)
        end
        for (i, count) in by_group
            count >= 2 || continue
            context = startswith(kind, "transformer:") ? "transformer_ports" :
                kind == "switch" ? (state === true ? "open_switch" :
                    state === false ? "closed_switch" : "unknown_switch_state") : "line_connected"
            push!(contexts[i], context)
            reference_counts[i] += 1
            # Input traversal is sorted, so the bounded selection is stable.
            length(references[i]) >= 20 && continue
            push!(references[i], Dict{String,Any}("kind" => kind,
                "component_id" => string(id), "ports" => ports, "open_switch" => state))
        end
    end
    for kind in ("line", "switch")
        for (id, component) in sort!(collect(get(net, kind, Dict())), by=first)
            component isa AbstractDict || continue
            buses = Any[get(component, "bus_from", nothing), get(component, "bus_to", nothing)]
            ports = [Dict("bus" => buses[i], "terminal_map" => get(component, "terminal_map_$side", nothing))
                     for (i, side) in enumerate(("from", "to"))]
            record!(kind, id, buses, ports; state=kind == "switch" ? get(component, "open_switch", nothing) : nothing)
        end
    end
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(get(net, "transformer", Dict()), subtype, nothing)
        sub isa AbstractDict || continue
        for (id, t) in sort!(collect(sub), by=first)
            t isa AbstractDict || continue
            buses = _spatial_transformer_buses(t, subtype)
            ports = if subtype in WINDING_LIST_SUBTYPES
                [Dict("winding" => i, "bus" => buses[i], "terminal_map" =>
                    w isa AbstractDict ? get(w, "terminal_map", nothing) : nothing)
                 for (i, w) in enumerate(get(t, "windings", Any[]) isa AbstractVector ? t["windings"] : Any[])]
            else
                [Dict("winding" => i, "bus" => buses[i], "terminal_map" => get(t, "terminal_map_$side", nothing))
                 for (i, side) in enumerate(("from", "to"))]
            end
            record!("transformer:$subtype", id, buses, ports)
        end
    end
    counts = Dict{String,Int}()
    for tags in contexts
        isempty(tags) && push!(tags, "no_direct_branch")
        for tag in tags
            counts[tag] = get(counts, tag, 0) + 1
        end
    end
    # Retain examples per context, so plentiful transformer ports cannot hide
    # groups with no direct branch. These tags explain declarations, not intent.
    witnesses = Dict{String,Any}[]
    selected = Dict{String,Int}()
    for (i, ids) in enumerate(members)
        tags = sort!(collect(contexts[i]))
        any(tag -> get(selected, tag, 0) < 5, tags) || continue
        for tag in tags
            selected[tag] = get(selected, tag, 0) + 1
        end
        family, x, y = point_of[first(ids)]
        bus_rows = [Dict{String,Any}("bus_id" => id,
            "voltage_tier" => get(level_by_bus, id, "unassigned"),
            "terminal_names" => get(net["bus"][id], "terminal_names", nothing))
            for id in Iterators.take(ids, 20)]
        push!(witnesses, Dict{String,Any}("anchor_bus" => first(ids),
            "coordinate_fields" => family, "coordinate" => [x, y],
            "n_buses" => length(ids), "buses" => bus_rows,
            "contexts" => tags, "n_internal_components" => reference_counts[i],
            "internal_components" => references[i],
            "members_truncated" => length(ids) > 20,
            "components_truncated" => reference_counts[i] > 20))
    end
    Dict{String,Any}("status" => eligible > 0 ? "assessed" : "indeterminate",
        "basis" => "exact_coordinate_equality_within_field_family",
        "n_eligible_buses" => eligible, "n_groups" => length(members),
        "n_buses_in_groups" => sum(length, members; init=0),
        "context_counts" => counts, "witnesses" => witnesses,
        "witnesses_per_context_limit" => 5, "members_per_witness_limit" => 20,
        "components_per_witness_limit" => 20,
        "caution" => "Coordinate equality does not establish electrical connectivity, duplicate assets, or a need to merge buses. Context tags describe direct branch declarations only.")
end

function _spatial_transformer_extent(net, coords, eligible; distance_kind="wgs84")
    rows = Dict{String,Any}[]
    incomplete = Dict{String,Any}[]
    n_total = 0
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(get(net, "transformer", Dict()), subtype, nothing)
        sub isa AbstractDict || continue
        for (id, t) in sort!(collect(sub), by=first)
            n_total += 1
            buses = _spatial_transformer_buses(t, subtype)
            if length(buses) < 2 || !all(b -> b isa AbstractString && b in eligible, buses)
                push!(incomplete, Dict{String,Any}("transformer_id" => string(id),
                    "subtype" => subtype, "status" => "indeterminate", "winding_buses" => buses))
                continue
            end
            distance = 0.0
            distance_valid = true
            farthest = [buses[1], buses[2]]
            for i in eachindex(buses), j in (i+1):length(buses)
                d = _coordinate_distance(coords[buses[i]], coords[buses[j]], distance_kind)
                if d === nothing
                    distance_valid = false
                    break
                end
                if d > distance
                    distance = d
                    farthest = [buses[i], buses[j]]
                end
            end
            if !distance_valid
                push!(incomplete, Dict{String,Any}("transformer_id" => string(id),
                    "subtype" => subtype, "status" => "indeterminate", "winding_buses" => buses,
                    "reason" => "distance_overflow"))
                continue
            end
            push!(rows, Dict{String,Any}("transformer_id" => string(id),
                "subtype" => subtype, "distance_m" => distance,
                "winding_buses" => buses, "farthest_bus_pair" => farthest))
        end
    end
    sort!(rows, by=r -> (-r["distance_m"], r["subtype"], r["transformer_id"]))
    Dict{String,Any}("n_transformers" => n_total, "n_assessed" => length(rows),
        "n_indeterminate" => length(incomplete),
        "n_zero_extent" => count(r -> r["distance_m"] == 0, rows),
        "separation_m" => _spatial_quantiles(Float64[r["distance_m"] for r in rows]),
        "farthest_witnesses" => collect(Iterators.take(rows, 10)),
        "indeterminate_witnesses" => collect(Iterators.take(incomplete, 10)),
        "caution" => "Extent is the maximum separation of all winding buses. Coincident ports can represent equipment at one location; zero extent alone is not an anomaly.")
end

"""
    _spatial_analysis(net, voltage_levels) -> Union{Nothing,Dict{String,Any}}

Run by default when buses contain coordinate fields; otherwise return nothing.
`config["spatial"]["enabled"] = false` skips all spatial work and returns an
explicit inapplicable/disabled record. Invalid enable settings are indeterminate.
Distances in meters use
unambiguous WGS84 or explicit local Cartesian declarations, or endpoint-scoped
WGS84 route evidence. Unsupported/conflicting declarations suppress distances.
Ranked examples are descriptive. Findings require an explicit WGS84 declaration.
"""
function _spatial_analysis(net::Dict{String,Any}, voltage_levels::Dict{String,Any},
                           findings::Vector{Finding}=Finding[]; config::Dict=_DEFAULT_CONFIG)
    options = get(config, "spatial", Dict())
    enabled = options isa AbstractDict ? get(options, "enabled", true) : nothing
    if !(enabled isa Bool) || !enabled
        return Dict{String,Any}("status" => enabled === false ? "inapplicable" : "indeterminate",
            "reason" => enabled === false ? "disabled" : "invalid_configuration",
            "analysis_performed" => false,
            "caution" => enabled === false ? "Geospatial analysis was disabled by configuration; no geographic checks were run." :
                "The spatial section must be an object and spatial.enabled must be boolean; no geographic checks were run.")
    end
    th, invalid_thresholds = _spatial_thresholds(config)
    if !isempty(invalid_thresholds)
        return Dict{String,Any}("status" => "indeterminate", "reason" => "invalid_configuration",
            "analysis_performed" => false, "invalid_keys" => invalid_thresholds,
            "caution" => "Spatial thresholds must be finite non-negative numbers (counts: integers of at least 1); " *
                "invalid: $(join(invalid_thresholds, ", ")). No geographic checks were run.")
    end
    # The checks below read `spatial` directly, and the review records it with its hash, so
    # they get the whole section also when the caller names only some of its keys.
    options = _config_section(config, "spatial")
    config = Dict{String,Any}("spatial" => options)
    # `n_endpoint_gaps_over_5m` keeps its fixed 5 m meaning;
    # `n_endpoint_gaps_over_tolerance` counts gaps beyond the configured
    # route-endpoint tolerance, and an invalid tolerance leaves it unassessed
    # (the discrepancy checks report it as invalid_configuration).
    gap_tolerance = _spatial_length(options["route_endpoint_tolerance_m"])
    gap_tolerance = gap_tolerance !== nothing && gap_tolerance > 0 ? gap_tolerance : nothing
    buses = get(net, "bus", Dict())
    any(bus -> bus isa AbstractDict && any(k -> haskey(bus, k),
        ("longitude", "latitude", "x", "y")), values(buses)) || return _spatial_unapplied_geolayer(net)

    coords = Dict{String,Tuple{Float64,Float64}}()
    n_any = 0; n_complete = 0; n_xy = 0; n_partial = 0; n_invalid = 0; n_outside = 0
    for (id, bus) in buses
        bus isa AbstractDict || continue
        has_lonlat = haskey(bus, "longitude") || haskey(bus, "latitude")
        has_xy = haskey(bus, "x") || haskey(bus, "y")
        (has_lonlat || has_xy) || continue
        n_any += 1
        has_xy && (n_xy += 1)
        if haskey(bus, "longitude") && haskey(bus, "latitude")
            point = _spatial_point(bus["longitude"], bus["latitude"])
            if point === nothing
                n_invalid += 1
            else
                coords[string(id)] = point
                n_complete += 1
                _wgs84_point(point) || (n_outside += 1)
            end
        elseif has_lonlat || has_xy && !(haskey(bus, "x") && haskey(bus, "y"))
            n_partial += 1
        end
    end

    lines = get(net, "line", Dict())
    route_basis = Dict{String,Int}()
    route_matched = 0
    route_supported_buses = Set{String}()
    n_routes = 0
    for line in values(lines)
        line isa AbstractDict || continue
        route = _spatial_route(line)
        route === nothing && continue
        n_routes += 1
        basis = string(get(route, "basis", "unspecified"))
        route_basis[basis] = get(route_basis, basis, 0) + 1
        basis == "WGS84_geodesic_polyline" || continue
        a = get(coords, string(get(line, "bus_from", "")), nothing)
        b = get(coords, string(get(line, "bus_to", "")), nothing)
        if a !== nothing && b !== nothing && _wgs84_point(a) && _wgs84_point(b) &&
           _spatial_route_matches(a, b, _spatial_route_ends(route)) &&
           _spatial_route_length(route).status == "passed"
            route_matched += 1
            push!(route_supported_buses, string(line["bus_from"]), string(line["bus_to"]))
        end
    end
    declared_crs = _spatial_crs_declaration(net)
    route_supports_wgs84 = route_matched > 0 &&
        all(==("WGS84_geodesic_polyline"), keys(route_basis))
    frame = _coordinate_frame(net)
    if frame.status == "unspecified" && route_supports_wgs84
        if frame.unit === nothing || first(frame.unit) == "degrees"
            frame = merge(frame, (status="wgs84_route_evidence", kind="wgs84", token="WGS84", unit=("degrees", 1.0),
                report=merge(frame.report, Dict("status" => "wgs84_route_evidence", "frame" => "WGS84", "units" => "degrees"))))
        else
            frame = merge(frame, (status="ambiguous", report=merge(frame.report,
                Dict("status" => "ambiguous", "issues" => ["coordinate_unit_domain_conflict"]))))
        end
    end
    crs_status = frame.status
    coordinates = _coordinate_inventory(net, frame, route_supported_buses)
    geodesic = crs_status in ("declared_wgs84", "wgs84_route_evidence")
    metric_coords = coordinates.points
    eligible = Set(keys(metric_coords))
    metric = geodesic || crs_status == "declared_cartesian"
    if crs_status == "declared_wgs84"
        for id in sort!(collect(keys(coords)))
            point = coords[id]
            _wgs84_point(point) && continue
            # Evidence only: the values would be a valid position with the two
            # fields exchanged. Named fields are never swapped on the reader's behalf.
            swapped = _wgs84_point((point[2], point[1]))
            push!(findings, Finding(WARNING, "W.GEO.WGS84_RANGE", :connectivity,
                :bus, id, "Bus '$id' has coordinates outside the declared geographic longitude/latitude range." *
                    (swapped ? " The values are in range with longitude and latitude exchanged." : ""),
                Dict{String,Any}("longitude" => point[1], "latitude" => point[2],
                                 "declared_crs" => declared_crs,
                                 "in_range_if_axes_exchanged" => swapped)))
        end
    end
    caution = crs_status == "declared_wgs84" ?
        "Network metadata declares a geographic longitude/latitude frame ($(something(frame.report["datum"], "WGS84"))); meter distances use valid longitude/latitude pairs only." :
        crs_status == "declared_cartesian" ?
        "Explicit local Cartesian x/y coordinates are converted to meters using declared units; no map projection is inferred." :
        crs_status == "ambiguous" ?
        "Conflicting or incomplete coordinate declarations prevent metric comparisons; inspect coordinate_semantics issues." :
        crs_status == "wgs84_route_evidence" ?
        "No network CRS is declared. Only bus endpoints matched to valid WGS84 route polylines support meter distances; the coordinate frame of other buses remains indeterminate." :
        crs_status == "declared_other" ?
        "The declared coordinate system is outside the supported WGS84 metric domain; bus geodesic comparisons are inapplicable. Exact coordinate equality remains descriptive." :
        "Coordinate system is not confirmed as WGS84. Longitude/latitude fields may contain arbitrary x/y; bus meter distances remain indeterminate."

    level_by_bus = Dict{String,String}()
    for (label, level) in get(voltage_levels, "levels", Dict())
        for bus in get(level, "buses", String[])
            level_by_bus[string(bus)] = string(label)
        end
    end
    lengths_by_level = Dict{String,Vector{Float64}}()
    length_rows = NamedTuple[]
    chord_rows = NamedTuple[]
    scale_rows = NamedTuple[]
    route_gap_rows = NamedTuple[]
    n_gaps_over_tolerance = 0
    context_rows = Dict{String,Any}[]       # of the lines that are not plain
    n_plain_lines = Dict{String,Int}()
    metric_status = crs_status == "declared_other" ? "inapplicable" : "indeterminate"
    chord_between(from, to) = from in eligible && to in eligible ?
        _coordinate_distance(metric_coords[from], metric_coords[to], frame.kind) : nothing
    function line_context(id)
        line = lines[id]
        chord = chord_between(string(get(line, "bus_from", "")), string(get(line, "bus_to", "")))
        _spatial_line_context(id, line, chord, metric_status, th)
    end
    n_route_length_mismatch = 0
    n_route_endpoint_comparisons = 0; n_route_length_comparisons = 0
    for (id, line) in sort!(collect(lines), by=first)
        line isa AbstractDict || continue
        from = string(get(line, "bus_from", "")); to = string(get(line, "bus_to", ""))
        a = get(coords, from, nothing); b = get(coords, to, nothing)
        tier_a = get(level_by_bus, from, "unassigned")
        tier_b = get(level_by_bus, to, "unassigned")
        tier = tier_a == tier_b ? tier_a : "cross_tier"
        length_m = _spatial_length(get(line, "length", nothing))
        chord = chord_between(from, to)
        is_plain = _has_plain_length(line, length_m, chord, th)
        if is_plain
            status = chord === nothing ? metric_status : "passed"
            n_plain_lines[status] = get(n_plain_lines, status, 0) + 1
        else
            context = _spatial_line_context(id, line, chord, metric_status, th)
            push!(context_rows, context)
        end
        if length_m !== nothing
            push!(get!(lengths_by_level, tier, Float64[]), length_m)
            push!(length_rows, (id=string(id), tier=tier, length=length_m))
        end
        if chord !== nothing
            if length_m !== nothing
                push!(chord_rows, (id=string(id), tier=tier, length=length_m,
                                   chord=chord, ratio=chord > 0 ? length_m / chord : nothing))
            end
            # The network frame is declared (geographic or local Cartesian),
            # so a length disagreement is a statement about this line. A
            # length of exactly 1 on a line whose impedance is given as inline
            # totals is the OpenDSS default placeholder, not a physical length.
            declared_frame = crs_status in ("declared_wgs84", "declared_cartesian")
            placeholder_length = length_m == 1.0 && !_length_scales_impedance(line) && _line_has_inline_z(line) &&
                (is_plain || context["comparison_basis"] == "declared_length")
            placement() = geodesic ?
                Dict{String,Any}("from_lonlat" => collect(a), "to_lonlat" => collect(b)) :
                Dict{String,Any}("from_xy_m" => collect(metric_coords[from]),
                                 "to_xy_m" => collect(metric_coords[to]))
            reference_length = is_plain ? length_m : context["comparison_length_m"]
            # The network-wide unit check follows the same length basis as the
            # per-line checks: the physical length when one is declared, no
            # regularized electrical length, no placeholder.
            reference_length !== nothing && !placeholder_length &&
                push!(scale_rows, (length=reference_length, chord=chord))
            if declared_frame && !placeholder_length && !is_plain && "far_longer_than_chord" in context["contexts"]
                push!(findings, Finding(WARNING, "W.GEO.LINE_LONGER_THAN_CHORD",
                    :connectivity, :line, string(id),
                    "Line '$id' is far longer than the distance between its buses " *
                    "($(round(reference_length, digits=1)) m against $(round(chord, digits=1)) m) " *
                    "and no route geometry accounts for it; inspect the length unit and the bus positions.",
                    merge(placement(), Dict{String,Any}("bus_from" => from, "bus_to" => to,
                        "length_m" => length_m, "chord_m" => chord,
                        "comparison_length_m" => reference_length,
                        "comparison_basis" => context["comparison_basis"],
                        "length_to_chord" => chord > 0 ? reference_length / chord : nothing,
                        "threshold_m" => context["chord_excess_threshold_m"],
                        "declared_crs" => declared_crs,
                        "length_scales_impedance" => context["length_scales_impedance"]))))
            end
            if declared_frame && !placeholder_length && !is_plain && context["chord_check"]["status"] == "failed"
                push!(findings, Finding(WARNING, "W.GEO.LINE_SHORTER_THAN_CHORD",
                    :connectivity, :line, string(id),
                    "Line '$id' has a length below the distance between its buses; inspect its physical/electrical length basis.",
                    merge(placement(), Dict{String,Any}("bus_from" => from, "bus_to" => to,
                        "length_m" => length_m, "chord_m" => chord,
                        "comparison_length_m" => context["comparison_length_m"],
                        "comparison_basis" => context["comparison_basis"],
                        "physical_length_m" => context["physical_length_m"],
                        "electrical_length_regularized" => context["electrical_length_regularized"],
                        "tolerance_m" => context["chord_check"]["tolerance_m"], "declared_crs" => declared_crs,
                        "length_scales_impedance" => context["length_scales_impedance"]))))
            end
            route = _spatial_route(line)
            if geodesic && route !== nothing && get(route, "basis", nothing) == "WGS84_geodesic_polyline"
                ends = _spatial_route_ends(route)
                if ends !== nothing && _wgs84_point(ends[1]) && _wgs84_point(ends[2])
                    p, q = ends
                    n_route_endpoint_comparisons += 1
                    gap = min(max(_spatial_haversine(a, p), _spatial_haversine(b, q)),
                              max(_spatial_haversine(a, q), _spatial_haversine(b, p)))
                    gap > 5 && push!(route_gap_rows, (id=string(id), gap=gap))
                    gap_tolerance !== nothing && gap > gap_tolerance && (n_gaps_over_tolerance += 1)
                    threshold = max(th.route_gap_floor_m, th.route_gap_chord_fraction * chord)
                    if crs_status == "declared_wgs84" && gap > threshold
                        push!(findings, Finding(WARNING, "W.GEO.ROUTE_ENDPOINT_GAP",
                            :connectivity, :line, string(id),
                            "Line '$id' route endpoints are far from its connected buses.",
                            Dict{String,Any}("bus_from" => from, "bus_to" => to,
                                "from_lonlat" => collect(a), "to_lonlat" => collect(b),
                                "route_first_lonlat" => collect(p),
                                "route_last_lonlat" => collect(q), "gap_m" => gap,
                                "threshold_m" => threshold, "declared_crs" => declared_crs,
                                "route_basis" => "WGS84_geodesic_polyline")))
                    end
                end
                route_length = _spatial_length(get(route, "length_m", nothing))
                if length_m !== nothing && route_length !== nothing
                    n_route_length_comparisons += 1
                    abs(length_m - route_length) > _spatial_length_tolerance(length_m, th) &&
                        (n_route_length_mismatch += 1)
                end
            end
        end
    end

    length_scale = _spatial_length_scale(scale_rows, th)
    if crs_status in ("declared_wgs84", "declared_cartesian") && length_scale["status"] == "suspect"
        push!(findings, Finding(WARNING, "W.GEO.LENGTH_SCALE_SUSPECT", :connectivity,
            :network, nothing,
            "Across $(length_scale["n_lines"]) lines the median ratio of physical length to " *
            "bus-to-bus distance is $(round(length_scale["median_length_to_chord"], sigdigits=4)), " *
            "close to $(length_scale["factor"]): $(length_scale["reading"]). " *
            "A consistent factor points at a unit, not at individual lines.",
            copy(length_scale)))
    end
    outliers = _spatial_coordinate_outliers(metric_coords, coords, frame.kind, th)
    if crs_status in ("declared_wgs84", "declared_cartesian") && !isempty(outliers["buses"])
        push!(findings, Finding(WARNING, "W.GEO.COORDINATE_OUTLIER", :connectivity,
            :bus, nothing,
            "$(length(outliers["buses"])) bus(es) carry a placeholder position or lie far " *
            "outside the extent of the rest of the network: " *
            "$(join(first(outliers["buses"], 5), ", "))$(length(outliers["buses"]) > 5 ? ", …" : "").",
            copy(outliers)))
    end

    transformers = _spatial_transformer_extent(net, metric_coords, eligible; distance_kind=frame.kind)
    excluded = Set(id for (id, ev) in coordinates.evidence if crs_status == "ambiguous" ||
        any(r -> r in ("bus_crs_conflict", "bus_units_conflict", "bus_axis_order_conflict"), ev["issues"]))

    sort!(length_rows, by=r -> (-r.length, r.id))
    sort!(chord_rows, by=r -> (r.length - r.chord, r.id))
    short_chord_rows = filter(r -> r.length + _spatial_length_tolerance(r.chord, th) < r.chord,
                              chord_rows)
    sort!(route_gap_rows, by=r -> (-r.gap, r.id))
    length_stats = Dict(k => _spatial_quantiles(v) for (k, v) in lengths_by_level)
    relative_length_rows = [(id=r.id, tier=r.tier, length=r.length,
                             relative_to_p99=r.length / max(length_stats[r.tier]["p99"], eps()))
                            for r in length_rows]
    sort!(relative_length_rows, by=r -> (-r.relative_to_p99, r.id))
    discrepancies = _spatial_discrepancies(net, coordinates, frame, level_by_bus, config)
    cleanup_review = _spatial_cleanup_review(net, coordinates, frame, config, discrepancies.report["checks"],
        context_rows, line_context)
    for check in values(discrepancies.report["checks"])
        delete!(check, "_review_candidates"); delete!(check, "_review_limit")
    end
    Dict{String,Any}(
        "coordinate_reference" => Dict{String,Any}(
            "status" => crs_status, "declared_crs" => declared_crs,
            "caution" => caution, "n_matching_wgs84_routes" => route_matched,
            "n_metric_eligible_buses" => length(eligible),
            "distance_scope" => crs_status in ("declared_wgs84", "declared_cartesian") ? "declared_network_frame" :
                crs_status == "wgs84_route_evidence" ? "matched_route_endpoints_only" : "unavailable",
            "metric_distances_applicable" => metric,
            "geodesic_distances_applicable" => geodesic),
        "coordinate_semantics" => coordinates.report,
        "proximity" => discrepancies.proximity,
        "discrepancy_candidates" => discrepancies.report,
        "cleanup_review" => cleanup_review,
        "coordinate_coverage" => Dict{String,Any}(
            "n_buses" => length(buses), "n_with_any_coordinate" => n_any,
            "n_complete_lonlat" => n_complete, "n_with_xy_fields" => n_xy,
            "n_partial" => n_partial, "n_invalid" => n_invalid,
            "n_outside_wgs84_range" => n_outside),
        "coincidence" => _spatial_coincidence(net, coords, level_by_bus, crs_status; excluded=excluded),
        "length_context" => _spatial_length_summary(context_rows, n_plain_lines, th),
        "length_scale" => length_scale,
        "coordinate_outliers" => outliers,
        "routes" => Dict{String,Any}(
            "n_lines" => length(lines), "n_with_route" => n_routes,
            "basis_counts" => route_basis,
            "n_endpoint_comparisons" => n_route_endpoint_comparisons,
            "n_length_comparisons" => n_route_length_comparisons,
            "n_endpoint_gaps_over_5m" => n_route_endpoint_comparisons > 0 ?
                length(route_gap_rows) : nothing,
            "n_endpoint_gaps_over_tolerance" => n_route_endpoint_comparisons > 0 && gap_tolerance !== nothing ?
                n_gaps_over_tolerance : nothing,
            "endpoint_gap_tolerance_m" => gap_tolerance,
            "n_length_mismatches" => n_route_length_comparisons > 0 ?
                n_route_length_mismatch : nothing,
            "endpoint_gap_witnesses" => [Dict("line_id" => r.id, "gap_m" => r.gap)
                                         for r in Iterators.take(route_gap_rows, 10)]),
        "lines" => Dict{String,Any}(
            "length_by_tier_m" => length_stats,
            "n_with_chord_comparison" => length(chord_rows),
            "length_tolerance_floor_m" => th.length_tolerance_floor_m,
            "length_tolerance_fraction" => th.length_tolerance_fraction,
            "n_shorter_than_chord_beyond_tolerance" => !isempty(chord_rows) ?
                length(short_chord_rows) : nothing,
            "longest_witnesses" => [Dict("line_id" => r.id, "tier" => r.tier,
                                         "length_m" => r.length) for r in Iterators.take(length_rows, 10)],
            "relative_length_witnesses" => [Dict("line_id" => r.id, "tier" => r.tier,
                "length_m" => r.length, "relative_to_tier_p99" => r.relative_to_p99)
                for r in Iterators.take(relative_length_rows, 10)],
            "shorter_than_chord_witnesses" => [Dict("line_id" => r.id, "tier" => r.tier,
                "length_m" => r.length, "chord_m" => r.chord, "length_to_chord" => r.ratio)
                for r in Iterators.take(short_chord_rows, 10)]),
        "transformers" => transformers)
end
