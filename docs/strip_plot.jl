# Dependency-free strip plots for executed tutorials (Julia Base only).
#
# The docs environment carries no plotting package; the static tutorial
# figures are hand-written SVG (scripts/diagrams/). This helper draws figures
# from values computed while the page builds, with the same palette, and
# Documenter embeds the returned object as image/svg+xml.
#
#     strip_plot(panels; rows, width=720)
#
# `panels` is a vector of (title, unit, data) named tuples, where `data[row]`
# is a NamedTuple (draws = Vector{Float64}, marks = [(label, value), ...]).
# Each panel is one horizontal axis; each row is one strip with its draws as
# dots (deterministically spread vertically) and its marks as labeled symbols.

const _INK = "#1f2328"     # axes, text
const _MUTE = "#57606a"    # captions, grid labels
const _GRID = "#d0d7de"
const _DRAW = "#1a47c8"    # seeded draws (blue)
const _MARK_COLORS = ("#bc4c00", "#1a7f37", "#8250df")   # orange, green, purple
const _MARK_SHAPES = (:diamond, :triangle, :square)

struct SVGFigure
    svg::String
end
Base.show(io::IO, ::MIME"image/svg+xml", f::SVGFigure) = print(io, f.svg)

_fmt(x) = isinteger(round(x; sigdigits=6)) ? string(round(Int, x)) : string(round(x; sigdigits=3))
_esc(s) = replace(string(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;")

# Ticks at 1, 2 or 5 times a power of ten, the finest step giving at most `n`.
function _nice_ticks(lo, hi; n=7)
    span = hi - lo
    base = 10.0^floor(log10(span / n))
    step = 10base
    for m in (1, 2, 5, 10)
        if span / (m * base) <= n
            step = m * base
            break
        end
    end
    first = ceil(lo / step) * step
    collect(first:step:(hi + 1e-12 * abs(hi)))
end

function _marker(io, shape, x, y, color; r=6)
    if shape === :diamond
        print(io, """<path d="M$(x),$(y - r) L$(x + r),$(y) L$(x),$(y + r) L$(x - r),$(y) Z" """,
            """fill="$color" stroke="white" stroke-width="1"/>""")
    elseif shape === :triangle
        print(io, """<path d="M$(x),$(y - r) L$(x + r),$(y + 0.8r) L$(x - r),$(y + 0.8r) Z" """,
            """fill="$color" stroke="white" stroke-width="1"/>""")
    else
        print(io, """<rect x="$(x - 0.8r)" y="$(y - 0.8r)" width="$(1.6r)" height="$(1.6r)" """,
            """fill="$color" stroke="white" stroke-width="1"/>""")
    end
end

function strip_plot(panels; rows, width=720)
    left, right = 210, 30
    row_h, panel_gap, title_h, axis_h = 34, 18, 26, 30
    panel_h = title_h + row_h * length(rows) + axis_h
    mark_labels = unique(l for p in panels for r in rows for (l, _) in p.data[r].marks)
    legend_h = 28
    height = legend_h + length(panels) * (panel_h + panel_gap)
    plot_w = width - left - right
    io = IOBuffer()
    print(io, """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $width $height" """,
        """width="$width" font-family="Helvetica, Arial, sans-serif" font-size="13">""",
        """<rect width="$width" height="$height" fill="white"/>""")
    # Legend: draws, then each mark label in order of first appearance.
    lx = left
    print(io, """<circle cx="$(lx + 5)" cy="14" r="4" fill="$_DRAW" fill-opacity="0.6"/>""",
        """<text x="$(lx + 14)" y="18" fill="$_INK">seeded draws</text>""")
    lx += 120
    for (k, l) in enumerate(mark_labels)
        _marker(io, _MARK_SHAPES[k], lx + 5, 14, _MARK_COLORS[k])
        print(io, """<text x="$(lx + 16)" y="18" fill="$_INK">$(_esc(l))</text>""")
        lx += 24 + 8 * length(l)
    end
    y0 = legend_h
    for p in panels
        vals = Float64[]
        for r in rows
            append!(vals, p.data[r].draws)
            append!(vals, [v for (_, v) in p.data[r].marks])
        end
        lo, hi = extrema(vals)
        pad = 0.06 * max(hi - lo, abs(hi) * 1e-3, eps())
        lo -= pad; hi += pad
        ticks = _nice_ticks(lo, hi)
        X(v) = left + plot_w * (v - lo) / (hi - lo)
        print(io, """<text x="$left" y="$(y0 + 17)" fill="$_INK" font-weight="bold">""",
            """$(_esc(p.title)) [$(_esc(p.unit))]</text>""")
        ytop = y0 + title_h
        ybot = ytop + row_h * length(rows)
        for t in ticks
            print(io, """<line x1="$(X(t))" y1="$ytop" x2="$(X(t))" y2="$ybot" stroke="$_GRID"/>""",
                """<text x="$(X(t))" y="$(ybot + 17)" fill="$_MUTE" text-anchor="middle">$(_fmt(t))</text>""")
        end
        print(io, """<line x1="$left" y1="$ybot" x2="$(left + plot_w)" y2="$ybot" stroke="$_INK"/>""")
        for (i, r) in enumerate(rows)
            yc = ytop + row_h * (i - 0.5)
            print(io, """<text x="$(left - 10)" y="$(yc + 4)" fill="$_INK" text-anchor="end">$(_esc(r))</text>""")
            d = p.data[r]
            for (j, v) in enumerate(d.draws)
                dy = 9 * (((j * 0.6180339887) % 1.0) - 0.5)   # deterministic spread
                print(io, """<circle cx="$(X(v))" cy="$(yc + dy)" r="4" fill="$_DRAW" fill-opacity="0.55"/>""")
            end
            for (l, v) in d.marks
                k = findfirst(==(l), mark_labels)
                _marker(io, _MARK_SHAPES[k], X(v), yc, _MARK_COLORS[k])
            end
        end
        y0 += panel_h + panel_gap
    end
    print(io, "</svg>")
    SVGFigure(String(take!(io)))
end
