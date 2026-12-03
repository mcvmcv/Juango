# --- set operations and buffers (GEOS's intersection, union, difference, sym_difference, buffer) ---------------
#
#     intersection(a, b)  a & b        union(a, b)  a | b        difference(a, b)  a - b
#     sym_difference(a, b)  xor(a, b)  unary_union(g)            equals(a, b)
#     buffer(g, width; quadsegs = 8); buffer_with_style(g, width; quadsegs, end_cap_style, join_style, mitre_limit)
#
# Overlay: every segment of the two geometries is split where it meets another (noding). A piece of an area's
# boundary is kept when the result's area is on one side of it and not the other, judged by the winding numbers of
# the two inputs at points just off its middle; kept pieces are chained into rings (the result's area on their left)
# and the rings into polygons. Pieces of lines, and points, are kept by where they lie, unless the result's area or
# lines already cover them, so a result has GEOS's mix of dimensions (two squares touching along an edge intersect
# in a LineString). Planar and 2D (Zs are dropped); results compare with `equals`, not `==` (GEOS's vertex order
# isn't reproduced, except by buffers).

const OvSeg = Tuple{Coord,Coord}

ov_area2(r) = length(r) < 4 ? 0.0 : ring_area2(r)
"A polygonal geometry's rings, each shell counterclockwise and each hole clockwise (its area on their left)."
function ov_rings!(out, g::Geometry)
    if g isa Polygon
        for (k, r) in enumerate(g.rings)
            length(r) < 4 && continue
            a = ov_area2(r)
            a == 0 && continue
            push!(out, (k == 1) == (a > 0) ? r : reverse(r))
        end
    elseif g isa Union{MultiPolygon,GeometryCollection}
        foreach(x -> ov_rings!(out, x), g.geoms)
    end
    out
end
function ov_lines!(out, g::Geometry)
    if g isa LineString
        for i in 1:length(g.coords)-1
            g.coords[i] != g.coords[i+1] && push!(out, (g.coords[i], g.coords[i+1]))
        end
    elseif g isa Union{MultiLineString,GeometryCollection}
        foreach(x -> ov_lines!(out, x), g.geoms)
    end
    out
end
function ov_points!(out, g::Geometry)
    if g isa Point
        isempty(g) || push!(out, (g.x, g.y))
    elseif g isa Union{MultiPoint,GeometryCollection}
        foreach(x -> ov_points!(out, x), g.geoms)
    end
    out
end

"The nonzero winding number of rings at p (p off their edges)."
function ov_winding(p::Coord, rings)
    w = 0
    for r in rings, i in 1:length(r)-1
        a, b = r[i], r[i+1]
        if a[2] <= p[2]
            b[2] > p[2] && cross(a, b, p) > 0 && (w += 1)
        else
            b[2] <= p[2] && cross(a, b, p) < 0 && (w -= 1)
        end
    end
    w
end

# where p lies on a-b (0 at a, 1 at b), when it's on its line
ov_param(p, a, b) = (dx = b[1] - a[1]; dy = b[2] - a[2]; ((p[1] - a[1]) * dx + (p[2] - a[2]) * dy) / (dx * dx + dy * dy))
# (within tol of it: the overlay's grid)
ov_on(p, a, b, tol = 0.0) = p != a && p != b && abs(cross(a, b, p)) <= tol * seglen(a, b) && 0 < ov_param(p, a, b) < 1

"Split segments where they meet each other: the pieces, each with the index of the segment it came from."
function ov_node(segs::Vector{OvSeg}, q::Float64)
    n = length(segs)
    cuts = [Coord[] for _ in 1:n]
    for i in 1:n
        a, b = segs[i]
        for j in i+1:n
            c, d = segs[j]
            (max(a[1], b[1]) < min(c[1], d[1]) || max(c[1], d[1]) < min(a[1], b[1]) ||
             max(a[2], b[2]) < min(c[2], d[2]) || max(c[2], d[2]) < min(a[2], b[2])) && continue
            d1, d2, d3, d4 = cross(c, d, a), cross(c, d, b), cross(a, b, c), cross(a, b, d)
            if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) &&
               !ov_on(a, c, d, q) && !ov_on(b, c, d, q) && !ov_on(c, a, b, q) && !ov_on(d, a, b, q)
                t = d1 / (d1 - d2)
                p = ov_snap((a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2])), q)
                push!(cuts[i], p); push!(cuts[j], p)
            else
                ov_on(c, a, b, q) && push!(cuts[i], c)
                ov_on(d, a, b, q) && push!(cuts[i], d)
                ov_on(a, c, d, q) && push!(cuts[j], a)
                ov_on(b, c, d, q) && push!(cuts[j], b)
            end
        end
    end
    pieces = OvSeg[]; from = Int[]
    for i in 1:n
        a, b = segs[i]
        ps = sort!(unique!(vcat([a], cuts[i], [b])); by = p -> ov_param(p, a, b))
        for k in 1:length(ps)-1
            ps[k] != ps[k+1] && (push!(pieces, (ps[k], ps[k+1])); push!(from, i))
        end
    end
    pieces, from
end

point_piece_dist(p, s::OvSeg) = point_seg_dist(p, s[1], s[2])
ov_snap(c::Coord, q::Float64) = (round(c[1] / q) * q + 0.0, round(c[2] / q) * q + 0.0)     # (+ 0.0: no -0.0, a key apart from 0.0)
"The overlay's grid: about 1e-12 of the coordinates' size (points closer are one point, as GEOS's snapping)."
function ov_grid(rings, lines, pts)
    m = 1.0
    for r in rings, c in r
        m = max(m, abs(c[1]), abs(c[2]))
    end
    for s in lines, c in s
        m = max(m, abs(c[1]), abs(c[2]))
    end
    for c in pts
        m = max(m, abs(c[1]), abs(c[2]))
    end
    2.0^(floor(log2(m)) - 40)
end
function ov_snap_rings(rings, q)
    out = Vector{Coord}[]
    for r in rings
        rr = Coord[]
        for c in r
            c = ov_snap(c, q)
            (isempty(rr) || rr[end] != c) && push!(rr, c)
        end
        length(rr) >= 4 && rr[1] == rr[end] && ov_area2(rr) != 0 && push!(out, rr)
    end
    out
end
ov_snap_lines(ls, q) = [(ov_snap(s[1], q), ov_snap(s[2], q)) for s in ls if ov_snap(s[1], q) != ov_snap(s[2], q)]

"""
The arrangement of two geometries: their snapped parts, and the pieces their segments are split into, each with
where it came from (a's rings, b's rings, a's lines, b's lines) and whether each input's area is on its left and on
its right.
"""
function ov_arrange(a::Geometry, b::Geometry)
    ra, rb = ov_rings!(Vector{Coord}[], a), ov_rings!(Vector{Coord}[], b)
    la, lb = ov_lines!(OvSeg[], a), ov_lines!(OvSeg[], b)
    pa, pb = ov_points!(Coord[], a), ov_points!(Coord[], b)
    q = ov_grid(vcat(ra, rb), vcat(la, lb), vcat(pa, pb))
    ra, rb = ov_snap_rings(ra, q), ov_snap_rings(rb, q)
    la, lb = ov_snap_lines(la, q), ov_snap_lines(lb, q)
    pa, pb = [ov_snap(p, q) for p in pa], [ov_snap(p, q) for p in pb]
    segs = OvSeg[]; tags = Int[]                        # 1: a's rings, 2: b's rings, 3: a's lines, 4: b's lines
    for (k, rs) in ((1, ra), (2, rb)), r in rs, i in 1:length(r)-1
        r[i] != r[i+1] && (push!(segs, (r[i], r[i+1])); push!(tags, k))
    end
    for (k, ls) in ((3, la), (4, lb)), s in ls
        push!(segs, s); push!(tags, k)
    end
    pieces, from = ov_node(segs, q)
    # the same piece from several segments: one, with where it came from
    key(s) = s[1] <= s[2] ? s : (s[2], s[1])
    idx = Dict{OvSeg,Int}(); uniq = OvSeg[]; flags = Vector{NTuple{4,Bool}}()
    for (s, i) in zip(pieces, from)
        k = key(s); t = tags[i]
        j = get!(idx, k) do
            push!(uniq, k); push!(flags, (false, false, false, false)); length(uniq)
        end
        fl = collect(flags[j]); fl[t] = true; flags[j] = Tuple(fl)
    end
    ring_pieces = [uniq[j] for j in eachindex(uniq) if flags[j][1] || flags[j][2]]
    sides = Vector{NTuple{4,Bool}}(undef, length(uniq))
    for (j, s) in enumerate(uniq)
        m = ((s[1][1] + s[2][1]) / 2, (s[1][2] + s[2][2]) / 2)
        if flags[j][1] || flags[j][2]
            # points just off its middle, closer than any other boundary piece
            δ = seglen(s[1], s[2]) / 4
            for t in ring_pieces
                t == s || (δ = min(δ, point_piece_dist(m, t) / 2))
            end
            l = seglen(s[1], s[2]); nx, ny = -(s[2][2] - s[1][2]) / l, (s[2][1] - s[1][1]) / l
            pl, pr = (m[1] + δ * nx, m[2] + δ * ny), (m[1] - δ * nx, m[2] - δ * ny)
            sides[j] = (ov_winding(pl, ra) != 0, ov_winding(pr, ra) != 0, ov_winding(pl, rb) != 0, ov_winding(pr, rb) != 0)
        else
            ina, inb = ov_winding(m, ra) != 0, ov_winding(m, rb) != 0
            sides[j] = (ina, ina, inb, inb)
        end
    end
    (; ra, rb, la, lb, pa, pb, q, uniq, flags, sides)
end

"""
The overlay of a and b: `f(in_a, in_b)` says whether a point is in the result, from whether it's in each input.
`dim` is the dimension of an empty result (GEOS's: the lower input's for an intersection, a's for a difference).
"""
function overlay(a::Geometry, b::Geometry, f::Function, empty_dim::Int)
    srid = a.srid
    (; ra, rb, pa, pb, q, uniq, flags, sides) = ov_arrange(a, b)
    nodes = Set{Coord}()
    for s in uniq
        push!(nodes, s[1]); push!(nodes, s[2])
    end
    area_edges = OvSeg[]; line_edges = OvSeg[]
    on_a = Set{Coord}(); on_b = Set{Coord}()            # nodes on a's (b's) lines or boundary
    for (j, s) in enumerate(uniq)
        ina_ring, inb_ring, ina_line, inb_line = flags[j]
        al, ar, bl, br = sides[j]
        (ina_ring || ina_line) && (push!(on_a, s[1]); push!(on_a, s[2]))
        (inb_ring || inb_line) && (push!(on_b, s[1]); push!(on_b, s[2]))
        rl, rr = f(al, bl), f(ar, br)
        if rl && !rr
            push!(area_edges, s)
        elseif rr && !rl
            push!(area_edges, (s[2], s[1]))
        elseif !rl && !rr && f(ina_ring || ina_line || al || ar, inb_ring || inb_line || bl || br)
            push!(line_edges, s)
        end
    end
    polys = ov_polygons(area_edges, Set{Coord}(vcat(reduce(vcat, ra; init = Coord[]), reduce(vcat, rb; init = Coord[]))), srid)
    lines = ov_linestrings(line_edges, srid)
    # points: the inputs', and the nodes (where lines cross), not on the result's lines or area
    covered = Set{Coord}()
    for s in area_edges
        push!(covered, s[1]); push!(covered, s[2])
    end
    for s in line_edges
        push!(covered, s[1]); push!(covered, s[2])
    end
    pts = Coord[]
    for p in unique!(vcat(pa, pb, collect(nodes)))
        p in covered && continue
        ina = p in on_a || p in pa || ov_winding_safe(p, ra, q)
        inb = p in on_b || p in pb || ov_winding_safe(p, rb, q)
        f(ina, inb) || continue
        # (inside the result's area?)
        isempty(polys) || !any(pg -> locate(p, pg) === :inside, polys) || continue
        any(s -> ov_on(p, s[1], s[2], q), line_edges) && continue
        any(s -> ov_on(p, s[1], s[2], q), area_edges) && continue
        push!(pts, p)
    end
    sort!(pts)
    ov_result(polys, lines, [Point(p[1], p[2], nothing, srid) for p in pts], empty_dim, srid)
end
# (winding at a point that may be on an edge: on an edge counts as in)
ov_winding_safe(p, rings, q) = any(r -> any(i -> p == r[i] || ov_on(p, r[i], r[i+1], q), 1:length(r)-1), rings) || ov_winding(p, rings) != 0

"Chain directed edges (the area on their left) into rings, and the rings into polygons (GEOS's: shells clockwise)."
function ov_polygons(edges::Vector{OvSeg}, original::Set{Coord}, srid::Int)
    isempty(edges) && return Polygon[]
    out = Dict{Coord,Vector{Int}}()
    for (i, e) in enumerate(edges)
        push!(get!(out, e[1], Int[]), i)
    end
    used = falses(length(edges))
    rings = Vector{Coord}[]
    for i0 in eachindex(edges)
        used[i0] && continue
        ring = Coord[edges[i0][1]]
        i = i0
        while true
            used[i] = true
            u, v = edges[i]
            push!(ring, v)
            v == ring[1] && break
            # the sharpest left turn: the area stays on the left, and rings that touch at a point stay apart
            din = (v[1] - u[1], v[2] - u[2])
            best = 0; bestθ = -Inf
            for k in get(out, v, Int[])
                used[k] && continue
                w = edges[k][2]; dout = (w[1] - v[1], w[2] - v[2])
                θ = atan(din[1] * dout[2] - din[2] * dout[1], din[1] * dout[1] + din[2] * dout[2])
                θ > bestθ && (best = k; bestθ = θ)
            end
            best == 0 && break
            i = best
        end
        ring[end] == ring[1] && length(ring) >= 4 && push!(rings, ov_drop_collinear(ring, original))
    end
    shells = [r for r in rings if ov_area2(r) > 0]
    holes = [r for r in rings if ov_area2(r) < 0]
    owned = [Vector{Coord}[] for _ in shells]
    for h in holes
        best = 0; besta = Inf
        for (k, s) in enumerate(shells)
            sp = Polygon([s], srid)
            inside = any(p -> locate(p, sp) === :inside, h[1:end-1]) ||
                     all(p -> locate(p, sp) !== :outside, h[1:end-1]) &&
                     any(i -> locate(((h[i][1] + h[i+1][1]) / 2, (h[i][2] + h[i+1][2]) / 2), sp) === :inside, 1:length(h)-1)
            inside && (a = ov_area2(s)) < besta && (best = k; besta = a)
        end
        best > 0 && push!(owned[best], h)
    end
    [Polygon(vcat([reverse(s)], [reverse(h) for h in hs]), srid) for (s, hs) in zip(shells, owned)]
end
"A ring without the vertices noding added in the middle of a straight run."
function ov_drop_collinear(ring::Vector{Coord}, original::Set{Coord})
    r = ring[1:end-1]
    changed = true
    while changed && length(r) > 3
        changed = false
        for i in eachindex(r)
            p, q, s = r[mod1(i - 1, length(r))], r[i], r[mod1(i + 1, length(r))]
            if !(q in original) && cross(p, q, s) == 0 && ov_param(q, p, s) > 0
                deleteat!(r, i); changed = true
                break
            end
        end
    end
    # (start at an original vertex where there's one, as GEOS's)
    k = findfirst(in(original), r)
    k === nothing || (r = vcat(r[k:end], r[1:k-1]))
    push!(r, r[1])
end
"Pieces of lines merged where exactly two meet."
function ov_linestrings(edges::Vector{OvSeg}, srid::Int)
    isempty(edges) && return LineString[]
    deg = Dict{Coord,Int}()
    for e in edges
        deg[e[1]] = get(deg, e[1], 0) + 1; deg[e[2]] = get(deg, e[2], 0) + 1
    end
    at = Dict{Coord,Vector{Int}}()
    for (i, e) in enumerate(edges)
        push!(get!(at, e[1], Int[]), i); push!(get!(at, e[2], Int[]), i)
    end
    used = falses(length(edges))
    out = LineString[]
    walk(p, i) = begin
        cs = Coord[p]
        while true
            used[i] = true
            e = edges[i]; q = e[1] == p ? e[2] : e[1]
            push!(cs, q)
            deg[q] == 2 || break
            nxt = findfirst(k -> !used[k], at[q])
            nxt === nothing && break
            p, i = q, at[q][nxt]
        end
        cs
    end
    for (i, e) in enumerate(edges)                       # from the ends first
        used[i] && continue
        if deg[e[1]] != 2
            push!(out, LineString(walk(e[1], i), srid))
        elseif deg[e[2]] != 2
            push!(out, LineString(walk(e[2], i), srid))
        end
    end
    for (i, e) in enumerate(edges)                       # then closed loops
        used[i] || push!(out, LineString(walk(e[1], i), srid))
    end
    sort!(out; by = l -> l.coords)
end
function ov_result(polys, lines, pts, empty_dim, srid)
    parts = Geometry[polys; lines; pts]
    if isempty(parts)
        return empty_dim >= 2 ? Polygon(Vector{Coord}[], srid) : empty_dim == 1 ? LineString(Coord[], srid) :
               Point(NaN, NaN, nothing, srid)
    end
    length(parts) == 1 && return parts[1]
    isempty(lines) && isempty(pts) && return MultiPolygon(Polygon[polys...], srid)
    isempty(polys) && isempty(pts) && return MultiLineString(LineString[lines...], srid)
    isempty(polys) && isempty(lines) && return MultiPoint(Point[pts...], srid)
    GeometryCollection(parts, srid)
end
ov_dim(g::Geometry) = geom_dims(g)

"""
    intersection(a, b)   (also `a & b`)

The points the geometries share (GEOS's `intersection`), as a geometry of the kinds needed.
"""
intersection(a::Geometry, b::Geometry) = overlay(a, b, (x, y) -> x && y, min(ov_dim(a), ov_dim(b)))
"""
    union(a, b)   (also `a | b`)

All the points of either geometry (GEOS's `union`): overlapping polygons merge.
"""
Base.union(a::Geometry, b::Geometry) = overlay(a, b, (x, y) -> x || y, max(ov_dim(a), ov_dim(b)))
"""
    difference(a, b)   (also `a - b`)

The points of `a` that aren't in `b` (GEOS's `difference`).
"""
difference(a::Geometry, b::Geometry) = overlay(a, b, (x, y) -> x && !y, ov_dim(a))
"""
    sym_difference(a, b)   (also `xor(a, b)`, Django's `a ^ b`)

The points in one geometry but not both (GEOS's `sym_difference`).
"""
sym_difference(a::Geometry, b::Geometry) = overlay(a, b, (x, y) -> x != y, max(ov_dim(a), ov_dim(b)))
"The union of a geometry's own parts (GEOS's `unary_union`): a collection's overlapping members merged."
unary_union(g::Geometry) = overlay(g, GeometryCollection(Geometry[], g.srid), (x, y) -> x, ov_dim(g))
Base.:&(a::Geometry, b::Geometry) = intersection(a, b)
Base.:|(a::Geometry, b::Geometry) = union(a, b)
Base.:-(a::Geometry, b::Geometry) = difference(a, b)
Base.xor(a::Geometry, b::Geometry) = sym_difference(a, b)
"""
    equals(a, b)

Whether the geometries are the same set of points (GEOS's `equals`): the same shape, whatever the order or start of
their points. `==` compares the values, point for point.
"""
function equals(a::Geometry, b::Geometry)
    isempty(a) && isempty(b) && return true
    (isempty(a) || isempty(b) || ov_dim(a) != ov_dim(b)) && return false
    isempty(sym_difference(a, b))
end

# --- relate: the DE-9IM matrix --------------------------------------------------------------------------------
# Each face, piece and node of the arrangement is in the interior, on the boundary or outside of each geometry; an
# entry of the matrix is the highest dimension of what's at that pair of places (F: nothing). A line's boundary is
# its ends, by GEOS's mod-2 rule (the ends of an odd number of a multiline's lines); a closed line has none.

const DE9IM_I, DE9IM_B, DE9IM_E = 1, 2, 3
function line_boundary(g::Geometry, q)
    n = Dict{Coord,Int}()
    for p in flat_parts(g)
        p isa LineString && length(p.coords) >= 2 || continue
        a, b = ov_snap(p.coords[1], q), ov_snap(p.coords[end], q)
        a == b && continue
        n[a] = get(n, a, 0) + 1; n[b] = get(n, b, 0) + 1
    end
    Set{Coord}(k for (k, v) in n if isodd(v))
end
function de9im_node(p, rings, lines, pts, bnd, q)
    p in bnd && return DE9IM_B
    (p in pts || any(s -> p == s[1] || p == s[2] || ov_on(p, s[1], s[2], q), lines)) && return DE9IM_I
    any(r -> any(i -> p == r[i] || ov_on(p, r[i], r[i+1], q), 1:length(r)-1), rings) && return DE9IM_B
    ov_winding(p, rings) != 0 ? DE9IM_I : DE9IM_E
end
"""
    relate(a, b)

The DE-9IM intersection matrix of two geometries (GEOS's `relate`), as 9 characters: for a's interior, boundary
and exterior against b's, the dimension of where they meet (0, 1 or 2), or F where they don't.
"""
function relate(a::Geometry, b::Geometry)
    (; ra, rb, la, lb, pa, pb, q, uniq, flags, sides) = ov_arrange(a, b)
    m = fill(-1, 3, 3)
    m[DE9IM_E, DE9IM_E] = 2                              # (the outside of both, always)
    mark!(i, j, d) = (m[i, j] = max(m[i, j], d))
    ba, bb = line_boundary(a, q), line_boundary(b, q)
    nodes = Set{Coord}(vcat(pa, pb))
    for (j, s) in enumerate(uniq)
        onra, onrb, onla, onlb = flags[j]
        al, ar, bl, br = sides[j]
        # the faces on either side
        mark!(al ? DE9IM_I : DE9IM_E, bl ? DE9IM_I : DE9IM_E, 2)
        mark!(ar ? DE9IM_I : DE9IM_E, br ? DE9IM_I : DE9IM_E, 2)
        # the piece itself
        pla = onra ? DE9IM_B : onla ? DE9IM_I : al ? DE9IM_I : DE9IM_E
        plb = onrb ? DE9IM_B : onlb ? DE9IM_I : bl ? DE9IM_I : DE9IM_E
        mark!(pla, plb, 1)
        push!(nodes, s[1]); push!(nodes, s[2])
    end
    for p in nodes
        mark!(de9im_node(p, ra, la, pa, ba, q), de9im_node(p, rb, lb, pb, bb, q), 0)
    end
    join(d < 0 ? 'F' : Char('0' + d) for d in permutedims(m)[:])
end
"""
    relate_pattern(a, b, pattern)

Whether the geometries' DE-9IM matrix matches a pattern (GEOS's `relate_pattern`): 9 of `T` (any dimension),
`F` (none), `*` (anything), `0`, `1` or `2`.
"""
function relate_pattern(a::Geometry, b::Geometry, pattern::AbstractString)
    (length(pattern) == 9 && all(in("TF*012"), uppercase(pattern))) || throw(ArgumentError("Invalid intersection matrix pattern."))
    de9im_matches(relate(a, b), pattern)
end
de9im_matches(m::AbstractString, pattern::AbstractString) =
    all(((c, p),) -> p == '*' || (p == 'T' && c != 'F') || p == c, zip(m, uppercase(pattern)))
"Whether the geometries touch (GEOS's `touches`): they meet, but only at their boundaries."
function touches(a::Geometry, b::Geometry)
    geom_dims(a) == 0 && geom_dims(b) == 0 && return false
    m = relate(a, b)
    any(p -> de9im_matches(m, p), ("FT*******", "F**T*****", "F***T****"))
end
"Whether the geometries cross (GEOS's `crosses`): their interiors meet in something of a lower dimension than both, and each goes outside the other."
function crosses(a::Geometry, b::Geometry)
    da, db = geom_dims(a), geom_dims(b)
    m = relate(a, b)
    da < db ? de9im_matches(m, "T*T******") : da > db ? de9im_matches(m, "T*****T**") : da == 1 && de9im_matches(m, "0********")
end
"Whether the geometries overlap (GEOS's `overlaps`): of the same dimension, they share some of their interiors and each has some the other hasn't."
function overlaps(a::Geometry, b::Geometry)
    da, db = geom_dims(a), geom_dims(b)
    da == db || return false
    de9im_matches(relate(a, b), da == 1 ? "1*T***T**" : "T*T***T**")
end
"Whether no point of `b` is outside `a` (GEOS's `covers`: `contains`, but a point on `a`'s boundary counts)."
function covers(a::Geometry, b::Geometry)
    (isempty(a) || isempty(b)) && return false
    m = relate(a, b)
    any(p -> de9im_matches(m, p), ("T*****FF*", "*T****FF*", "***T**FF*", "****T*FF*"))
end
"Whether no point of `a` is outside `b` (GEOS's `covered_by`)."
covered_by(a::Geometry, b::Geometry) = covers(b, a)

# --- buffers: GEOS's offset curves ---------------------------------------------------------------------------
# A curve at the width's distance from the geometry, with GEOS's joins and caps (OffsetCurveBuilder and
# OffsetSegmentGenerator), so a buffer has GEOS's points in GEOS's order. When a curve crosses itself (a narrow
# bay, a sharp turn), the buffer is instead the union of a shape for each segment and vertex.

const BUF_CAP_ROUND, BUF_CAP_FLAT, BUF_CAP_SQUARE = 1, 2, 3
const BUF_JOIN_ROUND, BUF_JOIN_MITRE, BUF_JOIN_BEVEL = 1, 2, 3

mutable struct OffsetGen
    dist::Float64
    quadsegs::Int
    cap::Int
    join::Int
    mitre::Float64
    pts::Vector{Coord}
    s0::Coord; s1::Coord; s2::Coord
    side::Int                        # 1 left, -1 right
    o0::OvSeg; o1::OvSeg
end
OffsetGen(d, q, c, j, m) = OffsetGen(d, q, c, j, m, Coord[], (0.0, 0.0), (0.0, 0.0), (0.0, 0.0), 1, ((0.0, 0.0), (0.0, 0.0)), ((0.0, 0.0), (0.0, 0.0)))

function og_add!(g::OffsetGen, p::Coord)
    isempty(g.pts) || seglen(g.pts[end], p) >= g.dist * 1e-6 || return
    push!(g.pts, p)
end
function og_offset(a::Coord, b::Coord, side::Int, d::Float64)
    l = seglen(a, b); ux = side * d * (b[1] - a[1]) / l; uy = side * d * (b[2] - a[2]) / l
    ((a[1] - uy, a[2] + ux), (b[1] - uy, b[2] + ux))
end
function og_init!(g::OffsetGen, s1::Coord, s2::Coord, side::Int)
    g.s1, g.s2, g.side = s1, s2, side
    g.o1 = og_offset(s1, s2, side, g.dist)
end
orient_index(a, b, c) = (x = cross(a, b, c); x > 0 ? 1 : x < 0 ? -1 : 0)
function og_fillet!(g::OffsetGen, p::Coord, a0::Float64, a1::Float64, dir::Int, r::Float64)
    total = abs(a0 - a1)
    n = trunc(Int, total / (π / 2 / g.quadsegs) + 0.5)
    n < 1 && return
    inc = total / n
    for i in 0:n-1
        θ = a0 + dir * i * inc
        og_add!(g, (p[1] + r * cos(θ), p[2] + r * sin(θ)))
    end
end
function og_fillet!(g::OffsetGen, p::Coord, p0::Coord, p1::Coord, dir::Int, r::Float64)
    a0 = atan(p0[2] - p[2], p0[1] - p[1]); a1 = atan(p1[2] - p[2], p1[1] - p[1])
    if dir == -1
        a0 <= a1 && (a0 += 2π)
    else
        a0 >= a1 && (a0 -= 2π)
    end
    og_add!(g, p0); og_fillet!(g, p, a0, a1, dir, r); og_add!(g, p1)
end
function line_intersection(a, b, c, d)                    # of the lines through a-b and c-d (nothing: parallel)
    den = (a[1] - b[1]) * (c[2] - d[2]) - (a[2] - b[2]) * (c[1] - d[1])
    den == 0 && return nothing
    t = ((a[1] - c[1]) * (c[2] - d[2]) - (a[2] - c[2]) * (c[1] - d[1])) / den
    (a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2]))
end
function seg_intersection(a, b, c, d)                     # of the segments (nothing: they don't meet)
    segments_meet(a, b, c, d) || return nothing
    p = line_intersection(a, b, c, d)
    p === nothing ? (on_segment(c, a, b) ? c : on_segment(d, a, b) ? d : on_segment(a, c, d) ? a : b) : p
end
function og_mitre!(g::OffsetGen)
    p = g.s1; lim = g.mitre * g.dist
    q = line_intersection(g.o0[1], g.o0[2], g.o1[1], g.o1[2])
    q !== nothing && seglen(q, p) <= lim && return og_add!(g, q)
    if point_seg_dist(p, g.o0[2], g.o1[1]) >= lim
        og_add!(g, g.o0[2]); og_add!(g, g.o1[1]); return
    end
    # a limited mitre: cut square across the bisector at the limit's distance
    m = ((g.o0[2][1] + g.o1[1][1]) / 2 - p[1], (g.o0[2][2] + g.o1[1][2]) / 2 - p[2])
    lm = hypot(m...); u = (m[1] / lm, m[2] / lm)
    c = (p[1] + lim * u[1], p[2] + lim * u[2]); c2 = (c[1] - u[2], c[2] + u[1])
    for (a, b) in (g.o0, g.o1)
        x = line_intersection(a, b, c, c2)
        x === nothing || og_add!(g, x)
    end
end
function og_next!(g::OffsetGen, p::Coord, add_start::Bool)
    g.s0, g.s1, g.s2 = g.s1, g.s2, p
    g.o0 = og_offset(g.s0, g.s1, g.side, g.dist)
    g.s1 == g.s2 && return
    g.o1 = og_offset(g.s1, g.s2, g.side, g.dist)
    o = orient_index(g.s0, g.s1, g.s2)
    outside = (o == -1 && g.side == 1) || (o == 1 && g.side == -1)
    if o == 0
        # (a straight run adds nothing; turning right back adds a half circle, or a cut)
        if (g.s2[1] - g.s1[1]) * (g.s1[1] - g.s0[1]) + (g.s2[2] - g.s1[2]) * (g.s1[2] - g.s0[2]) < 0
            if g.join == BUF_JOIN_ROUND
                og_fillet!(g, g.s1, g.o0[2], g.o1[1], -1, g.dist)
            else
                add_start && og_add!(g, g.o0[2]); og_add!(g, g.o1[1])
            end
        end
    elseif outside
        if seglen(g.o0[2], g.o1[1]) < g.dist * 1e-3
            og_add!(g, g.o0[2])
        elseif g.join == BUF_JOIN_MITRE
            og_mitre!(g)
        elseif g.join == BUF_JOIN_BEVEL
            og_add!(g, g.o0[2]); og_add!(g, g.o1[1])
        else
            add_start && og_add!(g, g.o0[2])
            og_fillet!(g, g.s1, g.o0[2], g.o1[1], o, g.dist)
            og_add!(g, g.o1[1])
        end
    else
        x = seg_intersection(g.o0[1], g.o0[2], g.o1[1], g.o1[2])
        if x !== nothing
            og_add!(g, x)
        elseif seglen(g.o0[2], g.o1[1]) < g.dist * 1e-3
            og_add!(g, g.o0[2])
        else
            og_add!(g, g.o0[2])
            f = g.quadsegs >= 8 && g.join == BUF_JOIN_ROUND ? 80.0 : 1.0
            og_add!(g, ((f * g.o0[2][1] + g.s1[1]) / (f + 1), (f * g.o0[2][2] + g.s1[2]) / (f + 1)))
            og_add!(g, ((f * g.o1[1][1] + g.s1[1]) / (f + 1), (f * g.o1[1][2] + g.s1[2]) / (f + 1)))
            og_add!(g, g.o1[1])
        end
    end
end
function og_cap!(g::OffsetGen, p0::Coord, p1::Coord)
    l, r = og_offset(p0, p1, 1, g.dist), og_offset(p0, p1, -1, g.dist)
    θ = atan(p1[2] - p0[2], p1[1] - p0[1])
    if g.cap == BUF_CAP_ROUND
        og_add!(g, l[2]); og_fillet!(g, p1, θ + π / 2, θ - π / 2, -1, g.dist); og_add!(g, r[2])
    elseif g.cap == BUF_CAP_FLAT
        og_add!(g, l[2]); og_add!(g, r[2])
    else
        sx, sy = g.dist * cos(θ), g.dist * sin(θ)
        og_add!(g, (l[2][1] + sx, l[2][2] + sy)); og_add!(g, (r[2][1] + sx, r[2][2] + sy))
    end
end
og_close!(g::OffsetGen) = (isempty(g.pts) || g.pts[1] == g.pts[end] || push!(g.pts, g.pts[1]); g.pts)

function buffer_point_curve(g::OffsetGen, p::Coord)
    if g.cap == BUF_CAP_ROUND
        og_fillet!(g, p, 0.0, 2π, -1, g.dist)
    elseif g.cap == BUF_CAP_SQUARE
        d = g.dist
        foreach(q -> og_add!(g, q), ((p[1] + d, p[2] + d), (p[1] + d, p[2] - d), (p[1] - d, p[2] - d), (p[1] - d, p[2] + d)))
    end
    og_close!(g)
end
function buffer_line_curve(g::OffsetGen, cs::Vector{Coord})
    n = length(cs)
    og_init!(g, cs[1], cs[2], 1)
    for i in 3:n
        og_next!(g, cs[i], true)
    end
    og_add!(g, g.o1[2]); og_cap!(g, cs[n-1], cs[n])
    og_init!(g, cs[n], cs[n-1], 1)
    for i in n-2:-1:1
        og_next!(g, cs[i], true)
    end
    og_add!(g, g.o1[2]); og_cap!(g, cs[2], cs[1])
    og_close!(g)
end
function buffer_ring_curve(g::OffsetGen, r::Vector{Coord}, side::Int)
    n = length(r) - 1
    og_init!(g, r[n], r[1], side)
    for i in 2:n+1
        og_next!(g, r[i], i != 2)
    end
    og_close!(g)
end
ov_dedup(cs) = (out = Coord[]; for c in cs; (isempty(out) || out[end] != c) && push!(out, c); end; out)
"Whether a closed ring crosses or touches itself."
function ring_self_meets(r::Vector{Coord})
    n = length(r) - 1
    for i in 1:n, j in i+2:n
        (i == 1 && j == n) && continue
        segments_meet(r[i], r[i+1], r[j], r[j+1]) && return true
    end
    false
end
ov_cw(r) = ov_area2(r) > 0 ? reverse(r) : r
curves_meet(a, b) = any(i -> any(j -> segments_meet(a[i], a[i+1], b[j], b[j+1]), 1:length(b)-1), 1:length(a)-1)
"Whether a negative buffer leaves nothing of a ring (GEOS's isErodedCompletely: narrower than the width twice)."
function buf_eroded(r, d)
    xs, ys = first.(r), last.(r)
    min(maximum(xs) - minimum(xs), maximum(ys) - minimum(ys)) < -2d
end
"Whether every point of an offset curve is the width from the polygon's boundary (else it turned inside out)."
buf_far_enough(c, p::Polygon, d) = all(x -> minimum(r -> minimum(i -> point_seg_dist(x, r[i], r[i+1]), 1:length(r)-1), p.rings) >= d * (1 - 1e-6), c)

"""
    buffer(g, width; quadsegs = 8)

The area within `width` of a geometry (GEOS's `buffer`), round at its corners and ends, with `quadsegs` segments to
a quarter circle; a negative width shrinks a polygon. `buffer_with_style` picks the ends and corners.
"""
buffer(g::Geometry, width::Real; quadsegs::Integer = 8) = buffer_with_style(g, width; quadsegs = quadsegs)
"""
    buffer_with_style(g, width; quadsegs = 8, end_cap_style = 1, join_style = 1, mitre_limit = 5.0)

A buffer with GEOS's styles: `end_cap_style` 1 round, 2 flat, 3 square; `join_style` 1 round, 2 mitre, 3 bevel
(a mitre longer than `mitre_limit` times the width is cut off).
"""
function buffer_with_style(g::Geometry, width::Real; quadsegs::Integer = 8, end_cap_style::Integer = 1,
                           join_style::Integer = 1, mitre_limit::Real = 5.0)
    end_cap_style in 1:3 || throw(ArgumentError("end_cap_style must be 1 (round), 2 (flat) or 3 (square), not $end_cap_style"))
    join_style in 1:3 || throw(ArgumentError("join_style must be 1 (round), 2 (mitre) or 3 (bevel), not $join_style"))
    q = max(Int(quadsegs), 1); d = Float64(width); srid = g.srid
    empty = Polygon(Vector{Coord}[], srid)
    d == 0 && return geom_dims(g) == 2 ? unary_union(g) : empty
    gen() = OffsetGen(abs(d), q, Int(end_cap_style), Int(join_style), Float64(mitre_limit))
    parts = flat_parts(g)
    # one part: GEOS's curve itself, when it doesn't cross itself
    if length(parts) == 1
        p = parts[1]
        if p isa Point && d > 0
            isempty(p) && return empty
            r = buffer_point_curve(gen(), (p.x, p.y))
            return length(r) < 4 ? empty : Polygon([r], srid)
        elseif p isa LineString && d > 0
            cs = ov_dedup(p.coords)
            length(cs) == 1 && return buffer_with_style(Point(cs[1][1], cs[1][2], nothing, srid), d;
                                                        quadsegs = q, end_cap_style = end_cap_style, join_style = join_style, mitre_limit = mitre_limit)
            r = buffer_line_curve(gen(), cs)
            ring_self_meets(r) || return Polygon([ov_cw(r)], srid)
        elseif p isa Polygon && !isempty(p)
            d < 0 && buf_eroded(p.rings[1], d) && return empty
            curves = Vector{Coord}[]
            ok = true
            for (k, ring) in enumerate(p.rings)
                rr = ov_dedup(ring)
                k > 1 && d > 0 && buf_eroded(rr, -d) && continue      # (a hole the buffer fills)
                length(rr) < 4 && (ok = false; break)
                # GEOS keeps the ring's direction and offsets to the side away from the area
                side = (k == 1) == (d > 0) ? 1 : -1
                ov_area2(rr) > 0 && (side = -side)
                c = buffer_ring_curve(gen(), rr, side)
                (length(c) < 4 || ring_self_meets(c) || !buf_far_enough(c, p, abs(d))) && (ok = false; break)
                push!(curves, c)
            end
            # (with holes: when no two curves meet, the shell's curve and the holes')
            if ok && (length(curves) == 1 || !any(i -> any(j -> curves_meet(curves[i], curves[j]), i+1:length(curves)), 1:length(curves)))
                return Polygon(vcat([ov_cw(curves[1])], [reverse(ov_cw(c)) for c in curves[2:end]]), srid)
            end
        end
    end
    buffer_by_union(g, d, gen)
end
"The buffer as a union of shapes: for each segment a band, for each vertex a corner; less like GEOS's points."
function buffer_by_union(g::Geometry, d::Float64, gen)
    srid = g.srid
    shapes = Vector{Coord}[]
    ad = abs(d)
    disc(p) = (o = gen(); o.cap = BUF_CAP_ROUND; ov_cw(buffer_point_curve(o, p)))
    band(a, b) = (l = og_offset(a, b, 1, ad); r = og_offset(a, b, -1, ad); [l[1], r[1], r[2], l[2], l[1]])
    function corner!(a, p, b)                       # the join at p between a-p and p-b, on both sides
        o = gen()
        if o.join == BUF_JOIN_ROUND
            push!(shapes, disc(p))
        else
            for side in (1, -1)
                o = gen(); o.pts = Coord[]
                og_init!(o, a, p, side); og_next!(o, b, true)
                length(o.pts) >= 1 && push!(shapes, vcat([p, og_offset(a, p, side, ad)[2]], o.pts, [og_offset(p, b, side, ad)[1], p]))
            end
        end
    end
    function cap!(a, p)                             # the end at p of a-p
        o = gen()
        if o.cap == BUF_CAP_ROUND
            push!(shapes, disc(p))
        elseif o.cap == BUF_CAP_SQUARE
            u = ((p[1] - a[1]) / seglen(a, p) * ad, (p[2] - a[2]) / seglen(a, p) * ad)
            l = og_offset(a, p, 1, ad)[2]; r = og_offset(a, p, -1, ad)[2]
            push!(shapes, [l, r, (r[1] + u[1], r[2] + u[2]), (l[1] + u[1], l[2] + u[2]), l])
        end
    end
    lines = Vector{Coord}[]; rings = Vector{Coord}[]
    for p in flat_parts(g)
        if p isa Point
            isempty(p) || (d > 0 && (r = buffer_point_curve(gen(), (p.x, p.y)); length(r) >= 4 && push!(shapes, r)))
        elseif p isa LineString
            cs = ov_dedup(p.coords)
            length(cs) == 1 ? (d > 0 && push!(shapes, buffer_point_curve(gen(), cs[1]))) : push!(lines, cs)
        elseif p isa Polygon
            append!(rings, [ov_dedup(r) for r in p.rings if length(r) >= 4])
        end
    end
    for cs in lines
        d > 0 || break
        for i in 1:length(cs)-1
            push!(shapes, band(cs[i], cs[i+1]))
        end
        for i in 2:length(cs)-1
            corner!(cs[i-1], cs[i], cs[i+1])
        end
        cap!(cs[2], cs[1]); cap!(cs[end-1], cs[end])
    end
    for r in rings, i in 1:length(r)-1
        push!(shapes, band(r[i], r[i+1]))
        corner!(r[i == 1 ? end - 1 : i - 1], r[i], r[i+1])
    end
    # (each shape counterclockwise, so their union is the points any of them wind around)
    shapes = [ov_area2(s) < 0 ? reverse(s) : s for s in shapes if length(s) >= 4 && ov_area2(s) != 0]
    bands = MultiPolygon([Polygon([s], srid) for s in shapes], srid)
    polys = MultiPolygon([p for p in flat_parts(g) if p isa Polygon && !isempty(p)], srid)
    if d > 0
        isempty(polys.geoms) ? unary_union(bands) : union(unary_union(polys), bands)
    else
        isempty(polys.geoms) ? Polygon(Vector{Coord}[], srid) : difference(unary_union(polys), bands)
    end
end
