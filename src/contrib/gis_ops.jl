# --- local geometry operations (Django's GEOSGeometry properties and predicates, in plain Julia) --------------
#
#     poly.area; line.length; poly.centroid; g.envelope; g.convex_hull; g.boundary
#     distance(a, b); intersects(a, b); contains(poly, p); within(p, poly); disjoint(a, b)
#     simplify(line, 0.5); interpolate(line, 2.0); project(line, p)
#
# Planar, in the geometry's own units (degrees for SRID 4326, as GEOS's): for metres on the earth, use PostGIS in a
# query (Distance, Area, GeoLength, a geography field). Z values are ignored, as by GEOS's 2D operations. Set
# operations (union, intersection, difference, buffer) are PostGIS's (GeoUnion, Intersection, ...).

const GEOM_PROPERTIES = (:area, :length, :centroid, :envelope, :convex_hull, :boundary, :dims, :geom_type, :hasz,
                         :empty, :num_points, :extent, :wkt, :ewkt, :hex, :hexewkb, :json, :geojson, :kml)
function Base.getproperty(g::Geometry, s::Symbol)
    hasfield(typeof(g), s) && return getfield(g, s)
    s === :area && return geom_area(g)
    s === :length && return geom_length(g)
    s === :centroid && return centroid(g)
    s === :envelope && return envelope(g)
    s === :convex_hull && return convex_hull(g)
    s === :boundary && return boundary(g)
    s === :dims && return geom_dims(g)
    s === :geom_type && return geom_type(g)
    s === :hasz && return hasz(g)
    s === :empty && return isempty(g)
    s === :num_points && return num_points(g)
    s === :extent && return extent(g)
    s === :wkt && return wkt(g)
    s === :ewkt && return ewkt(g)
    s === :hex && return hexwkb(g)
    s === :hexewkb && return hexewkb(g)
    s === :json && return JSON.json(geojson(g))
    s === :geojson && return geojson(g)
    s === :kml && return kml(g)
    getfield(g, s)
end
Base.propertynames(g::Geometry, private::Bool = false) = (fieldnames(typeof(g))..., GEOM_PROPERTIES...)

"A geometry's topological dimension (Django's `dims`): 0 for points, 1 for lines, 2 for polygons; a collection's highest; -1 empty."
geom_dims(g::Union{Point,MultiPoint}) = isempty(g) ? -1 : 0
geom_dims(g::Union{LineString,MultiLineString}) = isempty(g) ? -1 : 1
geom_dims(g::Union{Polygon,MultiPolygon}) = isempty(g) ? -1 : 2
geom_dims(g::GeometryCollection) = maximum(geom_dims, g.geoms; init = -1)

# --- the parts: points, segments and rings -----------------------------------------------------------------------
flat_parts(g::Geometry) = flat_parts!(Geometry[], g)
flat_parts!(out, g::Union{Point,LineString,Polygon}) = isempty(g) ? out : push!(out, g)
flat_parts!(out, g::Geometry) = (foreach(x -> flat_parts!(out, x), g.geoms); out)
part_points(g::Geometry) = collect_points!(Coord[], g)
segments(cs::AbstractVector{Coord}) = [(cs[i], cs[i+1]) for i in 1:length(cs)-1]
part_segments(p::Point) = Tuple{Coord,Coord}[]
part_segments(l::LineString) = segments(l.coords)
part_segments(p::Polygon) = reduce(vcat, (segments(r) for r in p.rings); init = Tuple{Coord,Coord}[])

# twice the signed area; the coordinates taken from the first's, as GEOS does, so that far from the origin
# (degrees of longitude) the products don't cancel each other's digits
function ring_area2(r, o = isempty(r) ? (0.0, 0.0) : r[1])
    sum(((r[i][1] - o[1]) * (r[i+1][2] - o[2]) - (r[i+1][1] - o[1]) * (r[i][2] - o[2]) for i in 1:length(r)-1); init = 0.0)
end
seglen(a, b) = hypot(b[1] - a[1], b[2] - a[2])
cross(o, a, b) = (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1])

"The area (Django's `geom.area`): polygons' (holes taken out), in the units of the SRID squared; 0 for points and lines."
geom_area(g::Polygon) = isempty(g) ? 0.0 : abs(ring_area2(g.rings[1])) / 2 - sum((abs(ring_area2(r)) / 2 for r in g.rings[2:end]); init = 0.0)
geom_area(g::Union{Point,LineString}) = 0.0
geom_area(g::Geometry) = sum(geom_area, g.geoms; init = 0.0)
"The length (Django's `geom.length`): a line's, a polygon's perimeter (all its rings), in the units of the SRID."
geom_length(g::Point) = 0.0
geom_length(g::LineString) = sum((seglen(a, b) for (a, b) in segments(g.coords)); init = 0.0)
geom_length(g::Polygon) = sum((geom_length(LineString(r, g.srid)) for r in g.rings); init = 0.0)
geom_length(g::Geometry) = sum(geom_length, g.geoms; init = 0.0)

"""
    centroid(g) -> Point

The centre of mass (Django's `geom.centroid`): of a polygon's area, a line's length, or the points; a collection's
parts of its highest dimension only, as GEOS's. Empty for an empty geometry.
"""
function centroid(g::Geometry)
    parts = flat_parts(g)
    isempty(parts) && return Point(NaN, NaN, nothing, g.srid)
    d = maximum(geom_dims, parts)
    pts = part_points(g)                              # (sums taken from the first point: see ring_area2)
    ox, oy = isempty(pts) ? (0.0, 0.0) : (Float64(pts[1][1]), Float64(pts[1][2]))
    sx = sy = w = 0.0
    for p in parts
        geom_dims(p) == d || continue
        if p isa Polygon
            for (k, r) in enumerate(p.rings)
                a2 = ring_area2(r, (ox, oy))
                # (each ring's moments signed by its own orientation; the holes' taken away)
                for i in 1:length(r)-1
                    x1, y1, x2, y2 = r[i][1] - ox, r[i][2] - oy, r[i+1][1] - ox, r[i+1][2] - oy
                    c = x1 * y2 - x2 * y1
                    sx += (k == 1 ? sign(a2) : -sign(a2)) * (x1 + x2) * c / 6
                    sy += (k == 1 ? sign(a2) : -sign(a2)) * (y1 + y2) * c / 6
                end
                w += (k == 1 ? 1 : -1) * abs(a2) / 2
            end
        elseif p isa LineString
            for (a, b) in segments(p.coords)
                l = seglen(a, b)
                sx += l * ((a[1] - ox) + (b[1] - ox)) / 2; sy += l * ((a[2] - oy) + (b[2] - oy)) / 2; w += l
            end
        else
            sx += p.x - ox; sy += p.y - oy; w += 1
        end
    end
    if w == 0                                         # (degenerate: a zero-area polygon, a zero-length line) the points' mean
        ps = part_points(g)
        return Point(sum(c -> c[1], ps) / length(ps), sum(c -> c[2], ps) / length(ps), nothing, g.srid)
    end
    Point(ox + sx / w, oy + sy / w, nothing, g.srid)
end

"The bounding box as a geometry (Django's `geom.envelope`): a Polygon, or a Point / LineString when it's flat."
function envelope(g::Geometry)
    e = extent(g)
    e === nothing && return Polygon(Vector{Coord}[], g.srid)
    x0, y0, x1, y1 = e
    x0 == x1 && y0 == y1 && return Point(x0, y0, nothing, g.srid)
    (x0 == x1 || y0 == y1) && return LineString(Coord[(x0, y0), (x1, y1)], g.srid)
    Polygon([Coord[(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)]], g.srid)
end

"The smallest convex geometry around all the points (Django's `geom.convex_hull`): a Polygon, LineString or Point."
function convex_hull(g::Geometry)
    ps = sort(unique(part_points(g)))
    isempty(ps) && return GeometryCollection(Geometry[], g.srid)
    length(ps) == 1 && return Point(ps[1][1], ps[1][2], nothing, g.srid)
    lower, upper = Coord[], Coord[]
    for p in ps
        while length(lower) >= 2 && cross(lower[end-1], lower[end], p) <= 0; pop!(lower); end
        push!(lower, p)
    end
    for p in Iterators.reverse(ps)
        while length(upper) >= 2 && cross(upper[end-1], upper[end], p) <= 0; pop!(upper); end
        push!(upper, p)
    end
    hull = vcat(lower[1:end-1], upper[1:end-1])
    length(hull) <= 2 && return LineString(Coord[ps[1], ps[end]], g.srid)          # (all on one line)
    Polygon([vcat(hull, [hull[1]])], g.srid)
end

"The boundary (Django's `geom.boundary`): a polygon's rings as lines, a line's two ends (none when it's closed)."
boundary(g::Point) = GeometryCollection(Geometry[], g.srid)
boundary(g::LineString) = length(g.coords) < 2 || g.coords[1] == g.coords[end] ? MultiPoint(Point[], g.srid) :
    MultiPoint([Point(c[1], c[2], nothing, g.srid) for c in (g.coords[1], g.coords[end])], g.srid)
boundary(g::Polygon) = length(g.rings) == 1 ? LineString(g.rings[1], g.srid) : MultiLineString([LineString(r, g.srid) for r in g.rings], g.srid)
boundary(g::MultiPolygon) = MultiLineString(LineString[LineString(r, g.srid) for p in g.geoms for r in p.rings], g.srid)
function boundary(g::MultiLineString)                  # (the ends that end an odd number of lines: the mod-2 rule)
    n = Dict{Coord,Int}()
    for l in g.geoms
        (length(l.coords) < 2 || l.coords[1] == l.coords[end]) && continue
        for c in (l.coords[1], l.coords[end]); n[c] = get(n, c, 0) + 1; end
    end
    MultiPoint([Point(c[1], c[2], nothing, g.srid) for c in sort([c for (c, k) in n if isodd(k)])], g.srid)
end
boundary(g::Geometry) = throw(ArgumentError("$(geom_type(g)) has no boundary operation here"))

# --- predicates and distance ------------------------------------------------------------------------------------
"Whether `p` is on segment a-b."
on_segment(p, a, b) = abs(cross(a, b, p)) <= 1e-12 * max(1.0, seglen(a, b)) &&
    min(a[1], b[1]) - 1e-12 <= p[1] <= max(a[1], b[1]) + 1e-12 && min(a[2], b[2]) - 1e-12 <= p[2] <= max(a[2], b[2]) + 1e-12
"Whether segments a-b and c-d meet (touching counts)."
function segments_meet(a, b, c, d)
    d1, d2, d3, d4 = cross(c, d, a), cross(c, d, b), cross(a, b, c), cross(a, b, d)
    ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) && return true
    on_segment(a, c, d) || on_segment(b, c, d) || on_segment(c, a, b) || on_segment(d, a, b)
end
"Whether segments cross at a point inside both (not at an end, not along each other)."
function segments_cross(a, b, c, d)
    d1, d2, d3, d4 = cross(c, d, a), cross(c, d, b), cross(a, b, c), cross(a, b, d)
    ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
end
"Where a point is against a polygon: :inside, :boundary or :outside (even-odd over its rings)."
function locate(p::Coord, poly::Polygon)
    inside = false
    for r in poly.rings
        for i in 1:length(r)-1
            a, b = r[i], r[i+1]
            on_segment(p, a, b) && return :boundary
            ((a[2] > p[2]) != (b[2] > p[2])) && p[1] < (b[1] - a[1]) * (p[2] - a[2]) / (b[2] - a[2]) + a[1] && (inside = !inside)
        end
    end
    inside ? :inside : :outside
end
point_seg_dist(p, a, b) = (l2 = (b[1] - a[1])^2 + (b[2] - a[2])^2;
    l2 == 0 ? seglen(p, a) : (t = clamp(((p[1] - a[1]) * (b[1] - a[1]) + (p[2] - a[2]) * (b[2] - a[2])) / l2, 0, 1);
                              seglen(p, (a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2])))))
seg_seg_dist(a, b, c, d) = segments_meet(a, b, c, d) ? 0.0 :
    min(point_seg_dist(a, c, d), point_seg_dist(b, c, d), point_seg_dist(c, a, b), point_seg_dist(d, a, b))

function parts_intersect(x::Geometry, y::Geometry)
    x isa Point && y isa Point && return (x.x, x.y) == (y.x, y.y)
    x isa Point && return y isa Polygon ? locate((x.x, x.y), y) !== :outside : any(s -> on_segment((x.x, x.y), s...), part_segments(y))
    y isa Point && return parts_intersect(y, x)
    any(s -> any(t -> segments_meet(s..., t...), part_segments(y)), part_segments(x)) && return true
    # (no edges meet: one inside the other)
    y isa Polygon && locate(first(part_points(x)), y) === :inside && return true
    x isa Polygon && locate(first(part_points(y)), x) === :inside && return true
    false
end
"Whether two geometries share any point (Django's `a.intersects(b)`)."
intersects(a::Geometry, b::Geometry) = any(x -> any(y -> parts_intersect(x, y), flat_parts(b)), flat_parts(a))
"Whether two geometries share no point (Django's `a.disjoint(b)`)."
disjoint(a::Geometry, b::Geometry) = !intersects(a, b)

"Whether part `y` lies in part `x` with some of its interior in x's interior (DE-9IM contains, for points, lines and polygons)."
function part_contains(x::Geometry, y::Geometry)
    if x isa Point
        return y isa Point && (x.x, x.y) == (y.x, y.y)
    elseif x isa LineString
        ends = length(x.coords) >= 2 && x.coords[1] != x.coords[end] ? (x.coords[1], x.coords[end]) : ()
        y isa Point && return any(s -> on_segment((y.x, y.y), s...), part_segments(x)) && !((y.x, y.y) in ends)
        y isa LineString || return false
        # each of y's segments along x: its ends and middle on x
        return all(((a, b),) -> all(p -> any(s -> on_segment(p, s...), part_segments(x)), (a, b, ((a[1] + b[1]) / 2, (a[2] + b[2]) / 2))),
                   part_segments(y))
    else                                                # a polygon
        y isa Point && return locate((y.x, y.y), x) === :inside
        ps = part_points(y)
        any(p -> locate(p, x) === :outside, ps) && return false
        any(s -> any(t -> segments_cross(s..., t...), part_segments(x)), part_segments(y)) && return false
        # each of y's edges: its middle not outside (an edge between two boundary points may cut across a notch)
        all(((a, b),) -> locate(((a[1] + b[1]) / 2, (a[2] + b[2]) / 2), x) !== :outside, part_segments(y)) || return false
        y isa Polygon && any(r -> any(p -> locate(p, y) === :inside, r), x.rings[2:end]) && return false   # (a hole of x in y)
        # some interior in common: a point of y inside x, or a polygon's centroid
        return any(p -> locate(p, x) === :inside, ps) ||
               any(((a, b),) -> locate(((a[1] + b[1]) / 2, (a[2] + b[2]) / 2), x) === :inside, part_segments(y)) ||
               (y isa Polygon && locate((centroid(y).x, centroid(y).y), x) === :inside)
    end
end
"""
    contains(a::Geometry, b::Geometry) -> Bool

Whether `b` lies inside `a`, no point of it outside and some of its interior in a's interior (Django's
`a.contains(b)`): a polygon contains a point inside it, not one on its edge.
"""
Base.contains(a::Geometry, b::Geometry) = !isempty(b) && all(y -> any(x -> part_contains(x, y), flat_parts(a)), flat_parts(b))
"Whether `a` lies inside `b` (Django's `a.within(b)`): `contains(b, a)`."
within(a::Geometry, b::Geometry) = contains(b, a)

"""
    distance(a::Geometry, b::Geometry) -> Float64

The shortest planar distance between two geometries, in their SRID's units (Django's `a.distance(b)`); 0 when they
intersect. For metres on the earth, use the Distance function or a `distance_lte` lookup in a query.
"""
function distance(a::Geometry, b::Geometry)
    (isempty(a) || isempty(b)) && throw(ArgumentError("distance to an empty geometry"))
    intersects(a, b) && return 0.0
    best = Inf
    for x in flat_parts(a), y in flat_parts(b)
        sx, sy = part_segments(x), part_segments(y)
        px, py = part_points(x), part_points(y)
        if isempty(sx) && isempty(sy)
            best = min(best, minimum(seglen(p, q) for p in px for q in py))
        elseif isempty(sx)
            best = min(best, minimum(point_seg_dist(p, s...) for p in px for s in sy))
        elseif isempty(sy)
            best = min(best, minimum(point_seg_dist(q, s...) for q in py for s in sx))
        else
            best = min(best, minimum(seg_seg_dist(s..., t...) for s in sx for t in sy))
        end
    end
    best
end

# --- simplify, interpolate and project ---------------------------------------------------------------------------
function douglas_peucker(cs::Vector{Coord}, tol)
    length(cs) <= 2 && return copy(cs)
    dmax, k = 0.0, 0
    for i in 2:length(cs)-1
        d = point_seg_dist(cs[i], cs[1], cs[end])
        d > dmax && ((dmax, k) = (d, i))
    end
    dmax <= tol && return Coord[cs[1], cs[end]]
    vcat(douglas_peucker(cs[1:k], tol)[1:end-1], douglas_peucker(cs[k:end], tol))
end
function simplify_ring(r, tol)
    length(r) <= 4 && return r
    # (split at the point farthest from the start, so a closed ring doesn't collapse to its first point)
    k = argmax([seglen(r[1], p) for p in r])
    s = vcat(douglas_peucker(r[1:k], tol)[1:end-1], douglas_peucker(r[k:end], tol))
    length(s) < 4 ? r : s
end
"""
    simplify(g, tolerance) -> Geometry

The geometry with fewer points (Django's `geom.simplify(tolerance)`): the Douglas-Peucker algorithm, every
dropped point within `tolerance` of the line kept; a polygon's rings keep at least four points. 2D.
"""
simplify(g::Point, tol::Real) = Point(g.x, g.y, nothing, g.srid)
simplify(g::LineString, tol::Real) = LineString(douglas_peucker(g.coords, Float64(tol)), g.srid)
simplify(g::Polygon, tol::Real) = Polygon([simplify_ring(r, Float64(tol)) for r in g.rings], g.srid)
simplify(g::G, tol::Real) where {G<:Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection}} =
    G(eltype(g.geoms)[simplify(x, tol) for x in g.geoms], g.srid)

"""
    interpolate(line, distance) -> Point
    interpolate_normalized(line, fraction) -> Point

The point that far along a line (Django's `line.interpolate(distance)` / `interpolate_normalized`): clamped to
its ends; a multi-line's lines are taken one after another.
"""
function interpolate(g::Union{LineString,MultiLineString}, d::Real)
    segs = g isa LineString ? segments(g.coords) : reduce(vcat, (segments(l.coords) for l in g.geoms); init = Tuple{Coord,Coord}[])
    isempty(segs) && throw(ArgumentError("interpolate on an empty line"))
    d = max(Float64(d), 0.0)
    for (a, b) in segs
        l = seglen(a, b)
        if d <= l
            t = l == 0 ? 0.0 : d / l
            return Point(a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2]), nothing, g.srid)
        end
        d -= l
    end
    Point(segs[end][2][1], segs[end][2][2], nothing, g.srid)
end
interpolate_normalized(g::Union{LineString,MultiLineString}, f::Real) = interpolate(g, Float64(f) * geom_length(g))
"""
    project(line, point) -> Float64
    project_normalized(line, point) -> Float64

How far along a line its point nearest to `point` is (Django's `line.project(point)`; normalized: as a fraction of
the length).
"""
function project(g::Union{LineString,MultiLineString}, p::Point)
    segs = g isa LineString ? segments(g.coords) : reduce(vcat, (segments(l.coords) for l in g.geoms); init = Tuple{Coord,Coord}[])
    isempty(segs) && throw(ArgumentError("project on an empty line"))
    q = (p.x, p.y)
    best, at, run = Inf, 0.0, 0.0
    for (a, b) in segs
        l = seglen(a, b)
        t = l == 0 ? 0.0 : clamp(((q[1] - a[1]) * (b[1] - a[1]) + (q[2] - a[2]) * (b[2] - a[2])) / l^2, 0, 1)
        d = seglen(q, (a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2])))
        d < best && ((best, at) = (d, run + t * l))
        run += l
    end
    at
end
project_normalized(g::Union{LineString,MultiLineString}, p::Point) = (l = geom_length(g); l == 0 ? 0.0 : project(g, p) / l)
