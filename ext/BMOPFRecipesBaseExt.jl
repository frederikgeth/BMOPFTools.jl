"""
    BMOPFRecipesBaseExt

Loaded with RecipesBase, which Plots.jl and other plotting packages load. It
adds plot recipes for the plot-ready views of a result:

- `plot(voltage_profile(net, result))`: voltage against electrical distance
  from the source, one marker series per terminal label, with the declared
  bounds as grey horizontal-line markers at each bus;
- `plot(conductor_loading(net, result))`: the current loading of rated
  conductor ends as bars, highest first, with a dashed line at 1.0; up to 40
  bars are labeled `id terminal side`.

The recipes only arrange the columns of each view's `table`; they compute
nothing that the table does not hold.
"""
module BMOPFRecipesBaseExt

using BMOPFTools: BMOPFTools, ConductorLoading, VoltageProfile
using RecipesBase: RecipesBase, @recipe, @series

# One marker shape per terminal, so that the terminals differ without color.
const _TERMINAL_MARKERS = (:circle, :diamond, :utriangle, :square, :dtriangle, :pentagon)

@recipe function f(profile::VoltageProfile)
    t = profile.table
    xguide --> "distance from source (m)"
    yguide --> (all(==("phase_to_neutral"), t.basis) ? "phase-to-neutral voltage (V)" :
                all(==("phase_to_ground"), t.basis) ? "phase-to-ground voltage (V)" :
                "voltage (V)")
    legend --> :best
    for (k, label) in enumerate(sort!(unique(t.terminal)))
        rows = findall(==(label), t.terminal)
        @series begin
            seriestype := :scatter
            markershape --> _TERMINAL_MARKERS[mod1(k, length(_TERMINAL_MARKERS))]
            label := "terminal $label"
            t.distance[rows], t.v[rows]
        end
    end
    for (name, col) in (("v_min", t.v_min), ("v_max", t.v_max))
        rows = findall(!ismissing, col)
        isempty(rows) && continue
        @series begin
            seriestype := :scatter
            markershape := :hline
            markercolor := :gray
            label := name == "v_min" ? "bounds" : ""
            t.distance[rows], Float64.(col[rows])
        end
    end
end

# Up to this many bars, each gets an "id terminal side" tick label.
const _MAX_LABELED_BARS = 40

@recipe function f(loading::ConductorLoading)
    t = loading.table
    n = length(t.loading)
    xguide --> "conductor end, highest loading first"
    yguide --> "current / rating"
    legend --> false
    # Leave room above the rating line, and above any overload.
    ylims --> (0.0, max(1.1, 1.05 * maximum(Float64.(t.loading); init=0.0)))
    # Name each bar while the labels still fit; past that, the table names them.
    if 0 < n <= _MAX_LABELED_BARS
        xticks --> (1:n, ["$(t.id[i]) $(t.terminal[i]) $(t.side[i])" for i in 1:n])
        xrotation --> 60
    end
    isempty(loading.unrated) || (title --> "$(length(loading.unrated)) conductor(s) without a rating not shown")
    @series begin
        seriestype := :bar
        1:n, Float64.(t.loading)
    end
    @series begin
        seriestype := :hline
        linestyle := :dash
        linecolor := :black
        [1.0]
    end
end

end # module BMOPFRecipesBaseExt
