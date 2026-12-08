# GIS: validity, simplicity, line merging, normalizing, make_valid, point_on_surface, in plain Julia (GEOS's) -----
#
#     is_valid(g); valid_reason(g)        # "Valid Geometry", or GEOS's reason: "Self-intersection[5 5]", ...
#     make_valid(g)                       # a bow tie polygon becomes two triangles (GEOS's linework method)
#     is_simple(g); is_ring(l); is_closed(l); line_merge(ml); normalize_geom(g); point_on_surface(g)
#     num_geom(g); num_coords(g)
#
# Django's GEOSGeometry.valid, valid_reason, make_valid, simple, ring, closed, merged, normalize, point_on_surface,
# num_geom and num_coords. (`is_valid`, `is_simple` ...: `valid` and `simple` would be easy names to clash with.)

fmt_pt(p) = "[" * fmtnum(Float64(p[1])) * " " * fmtnum(Float64(p[2])) * "]"
dedup_coords(cs) = (out = Coord[]; for c in cs; (isempty(out) || out[end] != c) && push!(out, c); end; out)

"How two segments meet: :none, :cross (inside both), :overlap (along each other), or :touch, with a point."
function seg_relation(a, b, c, d)
    segments_cross(a, b, c, d) && return (:cross, something(seg_intersection(a, b, c, d), a))
    if abs(cross(a, b, c)) <= 1e-12 * max(1.0, seglen(a, b)) && abs(cross(a, b, d)) <= 1e-12 * max(1.0, seglen(a, b))
        # collinear: along each other when they share more than a point
        t(p) = ov_param(p, a, b)
        lo, hi = minmax(t(c), t(d))
        max(lo, 0.0) < min(hi, 1.0) - 1e-12 && return (:overlap, max(lo, 0.0) == 0.0 ? a : (lo > 0 ? (lo == t(c) ? c : d) : a))
    end
    for p in (a, b)
        on_segment(p, c, d) && return (:touch, p)
    end
    for p in (c, d)
        on_segment(p, a, b) && return (:touch, p)
    end
    (:none, a)
end

ring_poly(r) = Polygon(Vector{Coord}[r], nothing, 0)
"Where ring `b` lies against ring `a`, which it doesn't cross: :inside, :outside, :mixed (it crosses at vertices), or :same."
function ring_against(b::Vector{Coord}, a::Vector{Coord})
    pa = ring_poly(a)
    # b's pieces, cut where a's vertices touch it; each piece's middle against a
    ins = outs = 0
    for i in 1:length(b)-1
        p, q = b[i], b[i+1]
        cuts = Float64[0.0, 1.0]
        for v in a
            on_segment(v, p, q) && push!(cuts, ov_param(v, p, q))
        end
        sort!(unique!(cuts))
        for k in 1:length(cuts)-1
            t = (cuts[k] + cuts[k+1]) / 2
            m = (p[1] + t * (q[1] - p[1]), p[2] + t * (q[2] - p[2]))
            l = locate(m, pa)
            l === :inside ? (ins += 1) : l === :outside ? (outs += 1) : nothing
        end
    end
    ins > 0 && outs > 0 ? :mixed : ins > 0 ? :inside : outs > 0 ? :outside : :same
end

"GEOS's IsValidOp for a polygon's rings (first the shell): nothing when valid, else the reason."
function polygon_invalid(rings::Vector{Vector{Coord}})
    rs = Vector{Coord}[]
    for r in rings
        any(c -> !isfinite(c[1]) || !isfinite(c[2]), r) && return "Invalid Coordinate" * fmt_pt(r[findfirst(c -> !isfinite(c[1]) || !isfinite(c[2]), r)])
        isempty(r) && continue
        r[1] == r[end] || return "Ring is not closed" * fmt_pt(r[1])
        d = dedup_coords(r)
        length(d) < 4 && return "Too few points in geometry component" * fmt_pt(r[1])
        push!(rs, d)
    end
    isempty(rs) && return nothing
    # a ring against itself: crossing, or touching itself
    for r in rs
        n = length(r) - 1
        for i in 1:n, j in i+1:n
            adjacent = j == i + 1 || (i == 1 && j == n)
            rel, p = seg_relation(r[i], r[i+1], r[j], r[j+1])
            rel === :cross && return "Self-intersection" * fmt_pt(p)
            rel === :overlap && return "Self-intersection" * fmt_pt(p)
            if rel === :touch && !adjacent
                return "Ring Self-intersection" * fmt_pt(p)
            elseif rel === :touch && adjacent
                shared = j == i + 1 ? r[j] : r[1]
                p == shared || return "Self-intersection" * fmt_pt(p)       # (a spike folding back)
            end
        end
    end
    # rings against each other
    touches = Dict{Tuple{Int,Int},Set{Coord}}()
    for x in eachindex(rs), y in x+1:length(rs)
        a, b = rs[x], rs[y]
        for i in 1:length(a)-1, j in 1:length(b)-1
            rel, p = seg_relation(a[i], a[i+1], b[j], b[j+1])
            rel in (:cross, :overlap) && return "Self-intersection" * fmt_pt(p)
            rel === :touch && push!(get!(touches, (x, y), Set{Coord}()), p)
        end
        w = ring_against(b, a)
        w === :mixed && return "Self-intersection" * fmt_pt(first(get(touches, (x, y), Set([b[1]]))))
        w === :same && return "Duplicate Rings" * fmt_pt(b[1])
        if x == 1
            w === :outside && return "Hole lies outside shell" * fmt_pt(b[findfirst(c -> locate(c, ring_poly(a)) === :outside, b)])
        else
            w === :inside && return "Nested holes" * fmt_pt(b[1])
            ring_against(a, b) === :inside && return "Nested holes" * fmt_pt(a[1])
        end
    end
    # the interior is connected: rings touch once at most, and their touches make no cycle
    parent = collect(eachindex(rs))
    root(i) = parent[i] == i ? i : (parent[i] = root(parent[i]))
    for ((x, y), ps) in sort!(collect(touches); by = first)
        length(ps) > 1 && return "Interior is disconnected" * fmt_pt(minimum(ps))
        rx, ry = root(x), root(y)
        rx == ry && return "Interior is disconnected" * fmt_pt(first(ps))
        parent[rx] = ry
    end
    nothing
end

"GEOS's reason a geometry is invalid, or nothing."
function geom_invalid(g::Geometry)
    if g isa Point
        isempty(g) && return nothing
        isfinite(g.x) && isfinite(g.y) ? nothing : "Invalid Coordinate" * fmt_pt((g.x, g.y))
    elseif g isa LineString
        isempty(g) && return nothing
        i = findfirst(c -> !isfinite(c[1]) || !isfinite(c[2]), g.coords)
        i === nothing || return "Invalid Coordinate" * fmt_pt(g.coords[i])
        length(dedup_coords(g.coords)) < 2 ? "Too few points in geometry component" * fmt_pt(g.coords[1]) : nothing
    elseif g isa Polygon
        polygon_invalid(g.rings)
    elseif g isa MultiPolygon
        for p in g.geoms
            r = polygon_invalid(p.rings)
            r === nothing || return r
        end
        ps = [p for p in g.geoms if !isempty(p)]
        for x in eachindex(ps), y in x+1:length(ps)
            a, b = dedup_coords(ps[x].rings[1]), dedup_coords(ps[y].rings[1])
            for i in 1:length(a)-1, j in 1:length(b)-1
                rel, p = seg_relation(a[i], a[i+1], b[j], b[j+1])
                rel in (:cross, :overlap) && return "Self-intersection" * fmt_pt(p)
            end
            for (s, t, ts) in ((b, a, ps[x]), (a, b, ps[y]))
                w = ring_against(s, t)
                w === :mixed && return "Self-intersection" * fmt_pt(s[1])
                w === :same && return "Self-intersection" * fmt_pt(s[1])
                # (a shell inside another is fine in one of its holes)
                w === :inside && !any(h -> ring_against(s, dedup_coords(h)) in (:inside, :same), ts.rings[2:end]) &&
                    return "Nested shells" * fmt_pt(s[1])
            end
        end
        nothing
    elseif g isa Union{MultiPoint,MultiLineString,GeometryCollection}
        for x in g.geoms
            r = geom_invalid(x)
            r === nothing || return r
        end
        nothing
    else
        nothing
    end
end
"""
    is_valid(g::Geometry) -> Bool

Whether a geometry is valid by OGC's rules (GEOS's `isValid`, Django's `valid`): a line has two distinct points, a
polygon's rings are closed, don't cross or touch themselves, its holes are in its shell and not in each other and
leave its interior connected, a multipolygon's polygons don't overlap. `valid_reason(g)` says why not.
"""
is_valid(g::Geometry) = geom_invalid(g) === nothing
"\"Valid Geometry\", or GEOS's reason a geometry is invalid, with where (Django's `valid_reason`)."
valid_reason(g::Geometry) = something(geom_invalid(g), "Valid Geometry")

# --- simple, ring, closed ---------------------------------------------------------------------------------------

function line_simple(cs::Vector{Coord})
    r = dedup_coords(cs)
    n = length(r) - 1
    n < 1 && return true
    closed = r[1] == r[end]
    for i in 1:n, j in i+1:n
        rel, p = seg_relation(r[i], r[i+1], r[j], r[j+1])
        rel === :none && continue
        rel in (:cross, :overlap) && return false
        # a touch: only where neighbouring segments join, or where a closed line closes
        (j == i + 1 && p == r[j]) && continue
        (closed && i == 1 && j == n && p == r[1]) && continue
        return false
    end
    true
end
"""
    is_simple(g::Geometry) -> Bool

Whether a geometry doesn't meet itself (GEOS's `isSimple`, Django's `simple`): a line that doesn't cross or touch
itself (but where a closed line closes), lines that meet only at their ends, points that aren't repeated, polygons
whose rings are simple.
"""
function is_simple(g::Geometry)
    g isa Point && return true
    g isa LineString && return line_simple(g.coords)
    g isa MultiPoint && return (ps = [(p.x, p.y) for p in g.geoms if !isempty(p)]; length(unique(ps)) == length(ps))
    g isa Polygon && return all(line_simple, g.rings)
    g isa MultiPolygon && return all(is_simple, g.geoms)
    if g isa MultiLineString
        all(l -> line_simple(l.coords), g.geoms) || return false
        ends(l) = isempty(l.coords) || l.coords[1] == l.coords[end] ? Coord[] : [l.coords[1], l.coords[end]]
        for x in eachindex(g.geoms), y in x+1:length(g.geoms)
            a, b = dedup_coords(g.geoms[x].coords), dedup_coords(g.geoms[y].coords)
            for i in 1:length(a)-1, j in 1:length(b)-1
                rel, p = seg_relation(a[i], a[i+1], b[j], b[j+1])
                rel === :none && continue
                rel === :touch && p in ends(g.geoms[x]) && p in ends(g.geoms[y]) && continue
                return false
            end
        end
        return true
    end
    all(is_simple, g.geoms)
end
"Whether a line is closed: its last point its first (Django's `closed`); a multilinestring when all its lines are."
is_closed(g::LineString) = !isempty(g.coords) && g.coords[1] == g.coords[end]
is_closed(g::MultiLineString) = !isempty(g.geoms) && all(is_closed, g.geoms)
is_closed(g::Geometry) = false
"Whether a line is a ring: closed and simple (Django's `ring`); other geometries aren't."
is_ring(g::LineString) = length(g.coords) >= 4 && is_closed(g) && is_simple(g)
is_ring(g::Geometry) = false
"How many geometries a geometry holds: 1 for a single one (Django's `num_geom`)."
num_geom(g::Geometry) = g isa Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection} ? length(g.geoms) : 1
"How many coordinates a geometry has (Django's `num_coords`, the same as `num_points`)."
num_coords(g::Geometry) = num_points(g)

# --- line_merge -------------------------------------------------------------------------------------------------

"""
    line_merge(g::Geometry)

Lines joined where they meet end to end, at points where only two of them meet (GEOS's `LineMerger`, Django's
`merged`): a LineString, or a MultiLineString when they don't join up into one. Repeated points are dropped.
"""
function line_merge(g::Geometry)
    ls = Vector{Coord}[]
    collect_lines!(x) = x isa LineString ? (d = dedup_coords(x.coords); length(d) >= 2 && push!(ls, d)) :
                        x isa Union{MultiLineString,GeometryCollection} ? foreach(collect_lines!, x.geoms) : nothing
    collect_lines!(g)
    isempty(ls) && return GeometryCollection(Geometry[], g.srid)
    deg = Dict{Coord,Int}()
    for l in ls
        deg[l[1]] = get(deg, l[1], 0) + 1; deg[l[end]] = get(deg, l[end], 0) + 1
    end
    used = falses(length(ls))
    out = Vector{Coord}[]
    function extend!(chain)
        while deg[chain[end]] == 2 && chain[end] != chain[1]
            k = findfirst(i -> !used[i] && (ls[i][1] == chain[end] || ls[i][end] == chain[end]), eachindex(ls))
            k === nothing && break
            used[k] = true
            append!(chain, (ls[k][1] == chain[end] ? ls[k] : reverse(ls[k]))[2:end])
        end
        chain
    end
    # chains start at nodes where other than two lines meet; what's left are loops
    for i in eachindex(ls)
        used[i] && continue
        l = ls[i]
        if deg[l[1]] != 2
            used[i] = true; push!(out, extend!(copy(l)))
        elseif deg[l[end]] != 2
            used[i] = true; push!(out, extend!(reverse(l)))
        end
    end
    for i in eachindex(ls)
        used[i] && continue
        used[i] = true; push!(out, extend!(copy(ls[i])))
    end
    length(out) == 1 ? LineString(out[1], nothing, g.srid) : MultiLineString(LineString[LineString(c, nothing, g.srid) for c in out], g.srid)
end

# --- normalize --------------------------------------------------------------------------------------------------

const GEOM_ORDER = Dict(Point => 1, MultiPoint => 2, LineString => 3, MultiLineString => 5, Polygon => 6, MultiPolygon => 7, GeometryCollection => 8)
"GEOS's compareTo: by kind, then coordinates in order."
function geom_cmp(a::Geometry, b::Geometry)
    ka, kb = GEOM_ORDER[typeof(a)], GEOM_ORDER[typeof(b)]
    ka != kb && return cmp(ka, kb)
    pa, pb = collect_points!(Coord[], a), collect_points!(Coord[], b)
    for (p, q) in zip(pa, pb)
        c = cmp(p, q)
        c != 0 && return c
    end
    cmp(length(pa), length(pb))
end
"A closed ring starting at its smallest point, turning one way (clockwise: `cw`)."
function norm_ring(r::Vector{Coord}, cw::Bool)
    length(r) < 4 && return r
    body = r[1:end-1]
    k = argmin(body)
    body = vcat(body[k:end], body[1:k-1])
    ring = vcat(body, [body[1]])
    (ring_area2(ring) < 0) == cw ? ring : vcat([ring[1]], reverse(ring[2:end-1]), [ring[1]])
end
"""
    normalize_geom(g::Geometry)

The geometry in GEOS's normal form (Django's `normalize`, with `clone = True`): a line from its smaller end, a
polygon's shell clockwise and its holes counterclockwise, each from its smallest point, holes and members of a
collection in descending order. Two geometries with the same points in a different order normalize to the same one.
"""
function normalize_geom(g::Geometry)
    g isa Point && return g
    if g isa LineString
        cs = g.coords
        n = length(cs)
        for i in 1:n÷2
            c = cmp(cs[i], cs[n-i+1])
            c < 0 && return g
            c > 0 && return LineString(reverse(cs), g.z === nothing ? nothing : reverse(g.z), g.m === nothing ? nothing : reverse(g.m), g.srid)
        end
        return g
    end
    if g isa Polygon
        isempty(g.rings) && return g
        holes = [norm_ring(r, false) for r in g.rings[2:end]]
        sort!(holes; lt = (x, y) -> geom_cmp(LineString(x, nothing, 0), LineString(y, nothing, 0)) > 0)
        return Polygon(vcat([norm_ring(g.rings[1], true)], holes), nothing, g.srid)
    end
    parts = [normalize_geom(x) for x in g.geoms]
    sort!(parts; lt = (x, y) -> geom_cmp(x, y) > 0)
    typeof(g)(eltype(g.geoms)[parts...], g.srid)
end

# --- make_valid -------------------------------------------------------------------------------------------------

"Crossings of the rings' edges by a ray from p to the right: odd inside (the even-odd rule)."
function evenodd_inside(p::Coord, rings)
    inside = false
    for r in rings, i in 1:length(r)-1
        a, b = r[i], r[i+1]
        ((a[2] > p[2]) != (b[2] > p[2])) && p[1] < (b[1] - a[1]) * (p[2] - a[2]) / (b[2] - a[2]) + a[1] && (inside = !inside)
    end
    inside
end
"A polygon's area by the even-odd rule over its rings' edges, noded where they cross: valid polygons (GEOS's linework)."
function make_valid_polygon(rings::Vector{Vector{Coord}}, srid::Int)
    rs = [dedup_coords(r) for r in rings if length(dedup_coords(r)) >= 2]
    rs = [r[1] == r[end] ? r : vcat(r, [r[1]]) for r in rs]
    isempty(rs) && return Polygon(Vector{Coord}[], srid)
    q = ov_grid(rs, OvSeg[], Coord[])
    rs = [[ov_snap(c, q) for c in r] for r in rs]
    segs = OvSeg[(r[i], r[i+1]) for r in rs for i in 1:length(r)-1 if r[i] != r[i+1]]
    pieces, _ = ov_node(segs, q)
    key(s) = s[1] <= s[2] ? s : (s[2], s[1])
    count = Dict{OvSeg,Int}()
    for s in pieces
        k = key(s); count[k] = get(count, k, 0) + 1
    end
    uniq = [k for (k, c) in count if isodd(c)]          # (an edge drawn twice cancels out, as even-odd says)
    edges = OvSeg[]
    for s in uniq
        m = ((s[1][1] + s[2][1]) / 2, (s[1][2] + s[2][2]) / 2)
        l = seglen(s[1], s[2]); nx, ny = -(s[2][2] - s[1][2]) / l, (s[2][1] - s[1][1]) / l
        δ = l / 4
        for t in uniq
            t == s || (δ = min(δ, point_piece_dist(m, t) / 2))
        end
        il = evenodd_inside((m[1] + δ * nx, m[2] + δ * ny), rs)
        ir = evenodd_inside((m[1] - δ * nx, m[2] - δ * ny), rs)
        il && !ir ? push!(edges, s) : ir && !il ? push!(edges, (s[2], s[1])) : nothing
    end
    polys = ov_polygons(edges, Set{Coord}(reduce(vcat, rs)), srid)
    isempty(polys) ? Polygon(Vector{Coord}[], srid) : length(polys) == 1 ? polys[1] : MultiPolygon(Polygon[polys...], srid)
end
"""
    make_valid(g::Geometry)

A valid geometry with the same points (GEOS's `MakeValid`, linework method; Django's `make_valid`): a polygon whose
rings cross becomes the polygons the even-odd rule makes of its edges (a bow tie: two triangles), a line of one
repeated point a Point. A valid geometry comes back unchanged.
"""
function make_valid(g::Geometry)
    is_valid(g) && return g
    if g isa LineString
        d = dedup_coords(g.coords)
        return length(d) >= 2 ? LineString(d, nothing, g.srid) : isempty(d) ? g : Point(d[1][1], d[1][2], nothing, g.srid)
    elseif g isa Polygon
        return make_valid_polygon(g.rings, g.srid)
    elseif g isa MultiPolygon
        parts = [make_valid_polygon(p.rings, g.srid) for p in g.geoms]
        return unary_union(GeometryCollection(Geometry[p for p in parts if !isempty(p)], g.srid))
    elseif g isa Union{MultiPoint,MultiLineString,GeometryCollection}
        parts = Geometry[make_valid(x) for x in g.geoms]
        return all(p -> p isa eltype(g.geoms), parts) ? typeof(g)(eltype(g.geoms)[parts...], g.srid) : GeometryCollection(parts, g.srid)
    end
    g
end

# --- point_on_surface -------------------------------------------------------------------------------------------

"""
    point_on_surface(g::Geometry)

A point certain to lie on the geometry (GEOS's interior point, Django's `point_on_surface`): for polygons the middle
of the widest stretch of a horizontal line through them, between the vertices nearest their middle height; for lines
the interior vertex nearest the centroid (else an end); for points the one nearest the centroid.
"""
function point_on_surface(g::Geometry)
    isempty(g) && return Point(NaN, NaN, nothing, g.srid)
    polys = Polygon[]
    collect_polys!(x) = x isa Polygon ? (isempty(x) || push!(polys, x)) : x isa Union{MultiPolygon,GeometryCollection} ? foreach(collect_polys!, x.geoms) : nothing
    collect_polys!(g)
    if !isempty(polys)
        best, bw = nothing, -1.0
        for p in polys
            ys = [c[2] for c in p.rings[1]]
            y0, y1 = minimum(ys), maximum(ys)
            mid = (y0 + y1) / 2
            hi, lo = y1, y0
            for r in p.rings, c in r
                c[2] > mid && c[2] < hi && (hi = c[2])
                c[2] <= mid && c[2] > lo && (lo = c[2])
            end
            y = (hi + lo) / 2
            xs = Float64[]
            for r in p.rings, i in 1:length(r)-1
                a, b = r[i], r[i+1]
                ((a[2] > y) != (b[2] > y)) && push!(xs, a[1] + (y - a[2]) * (b[1] - a[1]) / (b[2] - a[2]))
            end
            sort!(xs)
            for k in 1:2:length(xs)-1
                w = xs[k+1] - xs[k]
                w > bw && (bw = w; best = ((xs[k] + xs[k+1]) / 2, y))
            end
        end
        best === nothing || return Point(best[1], best[2], nothing, g.srid)
    end
    c = centroid(g)
    cc = (c.x, c.y)
    lines = Vector{Coord}[]
    collect_ls!(x) = x isa LineString ? (isempty(x) || push!(lines, x.coords)) : x isa Union{MultiLineString,GeometryCollection} ? foreach(collect_ls!, x.geoms) : nothing
    collect_ls!(g)
    if !isempty(lines)
        inner = [p for l in lines for p in l[2:end-1]]
        cands = isempty(inner) ? [p for l in lines for p in (l[1], l[end])] : inner
        p = cands[argmin([seglen(x, cc) for x in cands])]
        return Point(p[1], p[2], nothing, g.srid)
    end
    pts = collect_points!(Coord[], g)
    p = pts[argmin([seglen(x, cc) for x in pts])]
    Point(p[1], p[2], nothing, g.srid)
end
