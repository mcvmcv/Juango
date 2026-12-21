# --- GEOS: geometry operations through GEOS_jll's C API (the reentrant `_r` one), as Django's GEOSGeometry ---------
#
#     area(g); geom_length(g); centroid(g); envelope(g); convex_hull(g); boundary(g); geom_dims(g); distance(a, b)
#     intersects(a, b); contains(a, b); within(a, b); disjoint; touches; crosses; overlaps; covers; covered_by; equals
#     relate(a, b); relate_pattern(a, b, "T*F**F***")
#     intersection(a, b)  a & b    union(a, b)  a | b    difference(a, b)  a - b    sym_difference(a, b)  xor(a, b)
#     unary_union(g); buffer(g, w); buffer_with_style(g, w; end_cap_style, join_style, mitre_limit)
#     simplify(g, tol; preserve_topology = false); interpolate(line, d); project(line, p)
#     is_valid(g); valid_reason(g); make_valid(g); is_simple(g); is_ring(l); is_closed(l); line_merge(ml)
#     normalize_geom(g); point_on_surface(g); prepared(g)
#
# Juango's geometry values stay plain Julia structs; each operation hands GEOS a copy as WKB and reads the result back
# as WKB, with the first geometry's SRID. Functions, not properties (Django's `poly.area`): a getproperty method for
# Geometry made Juango take minutes to load. Planar, in the geometry's own units (degrees for SRID 4326, as GEOS's):
# for metres on the earth, use PostGIS in a query (Distance, Area, GeoLength, a geography field).
#
# GEOS_jll directly rather than LibGEOS.jl: the C API takes and gives WKB, which Juango's values already read and
# write, so the wrapper's own geometry types (and GeoInterface, Extents, ...) would only be a detour.

using GEOS_jll: libgeos

"An error from GEOS, or from a geometry operation (Django's GEOSException)."
struct GEOSException <: Exception
    msg::String
end
Base.showerror(io::IO, e::GEOSException) = print(io, "GEOSException: ", e.msg)

# One GEOS context for the process, its WKB reader and writer, used under a lock (a context is for one thread at a
# time). Made on first use, not in __init__: the precompile workload runs before __init__ would.
const GEOS_LOCK = ReentrantLock()
const GEOS_CTX = Ref{Ptr{Cvoid}}(C_NULL)
const GEOS_WKB_READER = Ref{Ptr{Cvoid}}(C_NULL)
const GEOS_WKB_WRITER = Ref{Ptr{Cvoid}}(C_NULL)
const GEOS_ERROR = Ref{String}("")
# prepared geometries their finalizers gave up (a finalizer can't take the lock): freed at the next GEOS call
const GEOS_TO_FREE = Tuple{Ptr{Cvoid},Ptr{Cvoid}}[]
const GEOS_TO_FREE_LOCK = Threads.SpinLock()

geos_error_handler(msg::Cstring, ::Ptr{Cvoid}) = (GEOS_ERROR[] = unsafe_string(msg); nothing)

"Forget the context a precompiled image may have saved a pointer to (from __init__)."
geos_reset!() = (GEOS_CTX[] = C_NULL; GEOS_WKB_READER[] = C_NULL; GEOS_WKB_WRITER[] = C_NULL; empty!(GEOS_TO_FREE); nothing)

"The context (with GEOS_LOCK held), made on first use."
function geos_ctx()
    h = GEOS_CTX[]
    if h == C_NULL
        h = ccall((:GEOS_init_r, libgeos), Ptr{Cvoid}, ())
        ccall((:GEOSContext_setErrorMessageHandler_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
              h, @cfunction(geos_error_handler, Cvoid, (Cstring, Ptr{Cvoid})), C_NULL)
        GEOS_WKB_READER[] = ccall((:GEOSWKBReader_create_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid},), h)
        w = ccall((:GEOSWKBWriter_create_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid},), h)
        ccall((:GEOSWKBWriter_setOutputDimension_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), h, w, 4)   # (Z and M, when there)
        ccall((:GEOSWKBWriter_setByteOrder_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), h, w, 1)
        GEOS_WKB_WRITER[] = w
        GEOS_CTX[] = h
    elseif !isempty(GEOS_TO_FREE)
        lock(GEOS_TO_FREE_LOCK)
        try
            for (pg, g) in GEOS_TO_FREE
                ccall((:GEOSPreparedGeom_destroy_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), h, pg)
                geos_destroy(h, g)
            end
            empty!(GEOS_TO_FREE)
        finally
            unlock(GEOS_TO_FREE_LOCK)
        end
    end
    h
end

geos_destroy(ctx, p::Ptr{Cvoid}) = p == C_NULL || ccall((:GEOSGeom_destroy_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p)
geos_fail(what) = throw(GEOSException(isempty(GEOS_ERROR[]) ? "Error encountered in GEOS C function \"$what\"." : GEOS_ERROR[]))

"A GEOS copy of a geometry (through its WKB), to be destroyed by the caller."
function to_geos(ctx, @nospecialize(g::Geometry))
    bytes = wkb(g)
    GEOS_ERROR[] = ""
    p = ccall((:GEOSWKBReader_read_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{UInt8}, Csize_t),
              ctx, GEOS_WKB_READER[], bytes, length(bytes))
    p == C_NULL && geos_fail("GEOSWKBReader_read_r")
    ccall((:GEOSSetSRID_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, p, g.srid)
    p
end
"A GEOS geometry back as a Juango one (through WKB), with `srid`; `p` is destroyed. NULL: the error GEOS gave."
function from_geos(ctx, p::Ptr{Cvoid}, srid::Integer, what = "GEOS")
    p == C_NULL && geos_fail(what)
    try
        n = Ref{Csize_t}(0)
        buf = ccall((:GEOSWKBWriter_write_r, libgeos), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ref{Csize_t}),
                    ctx, GEOS_WKB_WRITER[], p, n)
        buf == C_NULL && geos_fail("GEOSWKBWriter_write_r")
        bytes = unsafe_wrap(Array, buf, n[]) |> copy
        ccall((:GEOSFree_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, buf)
        parse_wkb(bytes; srid = srid)
    finally
        geos_destroy(ctx, p)
    end
end
"A string GEOS made (freed here)."
function geos_string(ctx, s::Ptr{UInt8}, what)
    s == C_NULL && geos_fail(what)
    r = unsafe_string(s)
    ccall((:GEOSFree_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, s)
    r
end
geos_bool(c::Cchar, what) = c == 2 ? geos_fail(what) : c == 1

"`f(ctx, p)` on a GEOS copy of `g`, freed afterwards."
function with_geos(f, @nospecialize(g::Geometry))
    lock(GEOS_LOCK)
    try
        ctx = geos_ctx()
        p = to_geos(ctx, g)
        try
            GEOS_ERROR[] = ""
            f(ctx, p)
        finally
            geos_destroy(ctx, p)
        end
    finally
        unlock(GEOS_LOCK)
    end
end
"`f(ctx, pa, pb)` on GEOS copies of `a` and `b`, freed afterwards."
function with_geos(f, @nospecialize(a::Geometry), @nospecialize(b::Geometry))
    with_geos(a) do ctx, pa
        pb = to_geos(ctx, b)
        try
            GEOS_ERROR[] = ""
            f(ctx, pa, pb)
        finally
            geos_destroy(ctx, pb)
        end
    end
end

# --- measures and derived geometries --------------------------------------------------------------------------

"`area(g)`: the area (Django's `geom.area`): polygons' (holes taken out), in the units of the SRID squared; 0 for points and lines."
area(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    r = Ref{Cdouble}(0)
    ccall((:GEOSArea_r, libgeos), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ref{Cdouble}), ctx, p, r) == 0 && geos_fail("GEOSArea_r")
    r[]
end
"`geom_length(g)`: the length (Django's `geom.length`): a line's, a polygon's perimeter (all its rings), in the units of the SRID."
geom_length(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    r = Ref{Cdouble}(0)
    ccall((:GEOSLength_r, libgeos), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ref{Cdouble}), ctx, p, r) == 0 && geos_fail("GEOSLength_r")
    r[]
end
"A geometry's topological dimension (Django's `dims`): 0 for points, 1 for lines, 2 for polygons; a collection's highest; -1 empty."
geom_dims(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    isempty(g) ? -1 : Int(ccall((:GEOSGeom_getDimensions_r, libgeos), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p))
end
"""
    distance(a::Geometry, b::Geometry) -> Float64

The shortest planar distance between two geometries, in their SRID's units (Django's `a.distance(b)`); 0 when they
intersect, or when either is empty (GEOS's). For metres on the earth, use the Distance function or a `distance_lte`
lookup in a query.
"""
distance(@nospecialize(a::Geometry), @nospecialize(b::Geometry)) = with_geos(a, b) do ctx, pa, pb
    r = Ref{Cdouble}(0)
    ccall((:GEOSDistance_r, libgeos), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ref{Cdouble}), ctx, pa, pb, r) == 0 && geos_fail("GEOSDistance_r")
    r[]
end

# unary operations giving a geometry: (name, GEOS function, doc)
for (f, c, doc) in (
        (:centroid, :GEOSGetCentroid_r, "The centre of mass (Django's `geom.centroid`): of a polygon's area, a line's length, or the points; a collection's parts of its highest dimension only. Empty for an empty geometry."),
        (:envelope, :GEOSEnvelope_r, "The bounding box as a geometry (Django's `geom.envelope`): a Polygon, or a Point when it's a point."),
        (:convex_hull, :GEOSConvexHull_r, "The smallest convex geometry around all the points (Django's `geom.convex_hull`): a Polygon, LineString or Point."),
        (:boundary, :GEOSBoundary_r, "The boundary (Django's `geom.boundary`): a polygon's rings as lines, a line's two ends (none when it's closed); a GeometryCollection has none (a GEOSException)."),
        (:unary_union, :GEOSUnaryUnion_r, "The union of a geometry's own parts (GEOS's `unary_union`, Django's `unary_union`): a collection's overlapping members merged."),
        (:point_on_surface, :GEOSPointOnSurface_r, "A point certain to lie on the geometry (GEOS's interior point, Django's `point_on_surface`)."),
        (:make_valid, :GEOSMakeValid_r, "A valid geometry with the same points (GEOS's `MakeValid`, Django's `make_valid`): a bow tie polygon becomes two triangles. A valid geometry comes back the same."),
        (:line_merge, :GEOSLineMerge_r, "Lines joined where they meet end to end, at points where only two of them meet (GEOS's `LineMerger`, Django's `merged`): a LineString, or a MultiLineString when they don't join up into one."))
    @eval begin
        @doc $doc $f(@nospecialize(g::Geometry)) =
            with_geos(g) do ctx, p
                from_geos(ctx, ccall(($(QuoteNode(c)), libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p), g.srid, $(string(c)))
            end
    end
end

"""
    normalize_geom(g::Geometry)

The geometry in GEOS's normal form (Django's `normalize`, with `clone = True`): a line from its smaller end, a
polygon's shell clockwise and its holes counterclockwise, each from its smallest point, holes and members of a
collection in descending order. Two geometries with the same points in a different order normalize to the same one.
"""
normalize_geom(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    ccall((:GEOSNormalize_r, libgeos), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p) == -1 && geos_fail("GEOSNormalize_r")
    q = ccall((:GEOSGeom_clone_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p)
    from_geos(ctx, q, g.srid, "GEOSGeom_clone_r")
end

"""
    simplify(g, tolerance; preserve_topology = false) -> Geometry

The geometry with fewer points (Django's `geom.simplify(tolerance, preserve_topology)`): GEOS's Douglas-Peucker
simplification, every dropped point within `tolerance` of the line kept; with `preserve_topology`, GEOS's
topology-preserving one (no rings collapse or cross).
"""
simplify(@nospecialize(g::Geometry), tol::Real; preserve_topology::Bool = false) = with_geos(g) do ctx, p
    q = preserve_topology ?
        ccall((:GEOSTopologyPreserveSimplify_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cdouble), ctx, p, tol) :
        ccall((:GEOSSimplify_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cdouble), ctx, p, tol)
    from_geos(ctx, q, g.srid, "GEOSSimplify_r")
end

"""
    interpolate(line, distance) -> Point
    interpolate_normalized(line, fraction) -> Point

The point that far along a line (Django's `line.interpolate(distance)` / `interpolate_normalized`): clamped to
its ends; a multi-line's lines are taken one after another.
"""
interpolate(g::Union{LineString,MultiLineString}, d::Real) = with_geos(g) do ctx, p
    from_geos(ctx, ccall((:GEOSInterpolate_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cdouble), ctx, p, d), g.srid, "GEOSInterpolate_r")
end
interpolate_normalized(g::Union{LineString,MultiLineString}, f::Real) = with_geos(g) do ctx, p
    from_geos(ctx, ccall((:GEOSInterpolateNormalized_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cdouble), ctx, p, f), g.srid, "GEOSInterpolateNormalized_r")
end
"""
    project(line, point) -> Float64
    project_normalized(line, point) -> Float64

How far along a line its point nearest to `point` is (Django's `line.project(point)`; normalized: as a fraction of
the length).
"""
project(g::Union{LineString,MultiLineString}, pt::Point) = with_geos(g, pt) do ctx, p, q
    r = ccall((:GEOSProject_r, libgeos), Cdouble, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, p, q)
    r == -1 && !isempty(GEOS_ERROR[]) && geos_fail("GEOSProject_r")
    r
end
project_normalized(g::Union{LineString,MultiLineString}, pt::Point) = with_geos(g, pt) do ctx, p, q
    r = ccall((:GEOSProjectNormalized_r, libgeos), Cdouble, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, p, q)
    r == -1 && !isempty(GEOS_ERROR[]) && geos_fail("GEOSProjectNormalized_r")
    r
end

# --- set operations and buffers ------------------------------------------------------------------------------

for (f, c, doc) in (
        (:intersection, :GEOSIntersection_r, "The points the geometries share (GEOS's `intersection`, Django's `a & b`)."),
        (:(Base.union), :GEOSUnion_r, "All the points of either geometry (GEOS's `union`, Django's `a | b`): overlapping polygons merge."),
        (:difference, :GEOSDifference_r, "The points of `a` that aren't in `b` (GEOS's `difference`, Django's `a - b`)."),
        (:sym_difference, :GEOSSymDifference_r, "The points in one geometry but not both (GEOS's `sym_difference`, Django's `a ^ b`)."))
    @eval begin
        @doc $doc $f(@nospecialize(a::Geometry), @nospecialize(b::Geometry)) =
            with_geos(a, b) do ctx, pa, pb
                from_geos(ctx, ccall(($(QuoteNode(c)), libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, pa, pb), a.srid, $(string(c)))
            end
    end
end
Base.:&(a::Geometry, b::Geometry) = intersection(a, b)
Base.:|(a::Geometry, b::Geometry) = union(a, b)
Base.:-(a::Geometry, b::Geometry) = difference(a, b)
Base.xor(a::Geometry, b::Geometry) = sym_difference(a, b)

"""
    buffer(g, width; quadsegs = 8)

The area within `width` of a geometry (GEOS's `buffer`), round at its corners and ends, with `quadsegs` segments to
a quarter circle; a negative width shrinks a polygon. `buffer_with_style` picks the ends and corners.
"""
buffer(@nospecialize(g::Geometry), width::Real; quadsegs::Integer = 8) = with_geos(g) do ctx, p
    from_geos(ctx, ccall((:GEOSBuffer_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cdouble, Cint), ctx, p, width, quadsegs), g.srid, "GEOSBuffer_r")
end
"""
    buffer_with_style(g, width; quadsegs = 8, end_cap_style = 1, join_style = 1, mitre_limit = 5.0)

A buffer with GEOS's styles: `end_cap_style` 1 round, 2 flat, 3 square; `join_style` 1 round, 2 mitre, 3 bevel
(a mitre longer than `mitre_limit` times the width is cut off).
"""
function buffer_with_style(@nospecialize(g::Geometry), width::Real; quadsegs::Integer = 8, end_cap_style::Integer = 1,
                           join_style::Integer = 1, mitre_limit::Real = 5.0)
    end_cap_style in 1:3 || throw(ArgumentError("end_cap_style must be 1 (round), 2 (flat) or 3 (square), not $end_cap_style"))
    join_style in 1:3 || throw(ArgumentError("join_style must be 1 (round), 2 (mitre) or 3 (bevel), not $join_style"))
    with_geos(g) do ctx, p
        from_geos(ctx, ccall((:GEOSBufferWithStyle_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cdouble, Cint, Cint, Cint, Cdouble),
                             ctx, p, width, quadsegs, end_cap_style, join_style, mitre_limit), g.srid, "GEOSBufferWithStyle_r")
    end
end

# --- predicates ---------------------------------------------------------------------------------------------------

for (f, c, doc) in (
        (:intersects, :GEOSIntersects_r, "Whether two geometries share any point (Django's `a.intersects(b)`)."),
        (:disjoint, :GEOSDisjoint_r, "Whether two geometries share no point (Django's `a.disjoint(b)`)."),
        (:(Base.contains), :GEOSContains_r, "Whether `b` lies inside `a`, no point of it outside and some of its interior in a's interior (Django's `a.contains(b)`): a polygon contains a point inside it, not one on its edge."),
        (:within, :GEOSWithin_r, "Whether `a` lies inside `b` (Django's `a.within(b)`): `contains(b, a)`."),
        (:touches, :GEOSTouches_r, "Whether the geometries touch (GEOS's `touches`): they meet, but only at their boundaries."),
        (:crosses, :GEOSCrosses_r, "Whether the geometries cross (GEOS's `crosses`): their interiors meet in something of a lower dimension than both, and each goes outside the other."),
        (:overlaps, :GEOSOverlaps_r, "Whether the geometries overlap (GEOS's `overlaps`): of the same dimension, they share some of their interiors and each has some the other hasn't."),
        (:covers, :GEOSCovers_r, "Whether no point of `b` is outside `a` (GEOS's `covers`: `contains`, but a point on `a`'s boundary counts)."),
        (:covered_by, :GEOSCoveredBy_r, "Whether no point of `a` is outside `b` (GEOS's `covered_by`)."),
        (:equals, :GEOSEquals_r, "Whether the geometries are the same set of points (GEOS's `equals`): the same shape, whatever the order or start of their points. `==` compares the values, point for point."))
    @eval begin
        @doc $doc $f(@nospecialize(a::Geometry), @nospecialize(b::Geometry)) =
            with_geos(a, b) do ctx, pa, pb
                geos_bool(ccall(($(QuoteNode(c)), libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, pa, pb), $(string(c)))
            end
    end
end
"Whether `b` is inside `a` without touching its boundary (GEOS's and PostGIS's ST_ContainsProperly)."
contains_properly(@nospecialize(a::Geometry), @nospecialize(b::Geometry)) = relate_pattern(a, b, "T**FF*FF*")
"""
    relate(a, b) -> String

The DE-9IM intersection matrix of two geometries (GEOS's `relate`), as 9 characters: for a's interior, boundary
and exterior against b's, the dimension of where they meet (0, 1 or 2), or F where they don't.
"""
relate(@nospecialize(a::Geometry), @nospecialize(b::Geometry)) = with_geos(a, b) do ctx, pa, pb
    geos_string(ctx, ccall((:GEOSRelate_r, libgeos), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, pa, pb), "GEOSRelate_r")
end
"""
    relate_pattern(a, b, pattern) -> Bool

Whether the geometries' DE-9IM matrix matches a pattern (GEOS's `relate_pattern`): 9 of `T` (any dimension),
`F` (none), `*` (anything), `0`, `1` or `2`.
"""
function relate_pattern(@nospecialize(a::Geometry), @nospecialize(b::Geometry), pattern::AbstractString)
    (length(pattern) == 9 && all(in("TF*012"), uppercase(pattern))) || throw(GEOSException("Invalid intersection matrix pattern."))
    with_geos(a, b) do ctx, pa, pb
        geos_bool(ccall((:GEOSRelatePattern_r, libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Cstring), ctx, pa, pb, uppercase(pattern)), "GEOSRelatePattern_r")
    end
end

# --- validity, simplicity ------------------------------------------------------------------------------------------

"""
    is_valid(g::Geometry) -> Bool

Whether a geometry is valid by OGC's rules (GEOS's `isValid`, Django's `valid`): a line has two distinct points, a
polygon's rings are closed, don't cross or touch themselves, its holes are in its shell and not in each other and
leave its interior connected, a multipolygon's polygons don't overlap. `valid_reason(g)` says why not.
"""
is_valid(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    geos_bool(ccall((:GEOSisValid_r, libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p), "GEOSisValid_r")
end
"\"Valid Geometry\", or GEOS's reason a geometry is invalid, with where (Django's `valid_reason`)."
valid_reason(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    geos_string(ctx, ccall((:GEOSisValidReason_r, libgeos), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p), "GEOSisValidReason_r")
end
"""
    is_simple(g::Geometry) -> Bool

Whether a geometry doesn't meet itself (GEOS's `isSimple`, Django's `simple`): a line that doesn't cross or touch
itself (but where a closed line closes), lines that meet only at their ends, points that aren't repeated.
"""
is_simple(@nospecialize(g::Geometry)) = with_geos(g) do ctx, p
    geos_bool(ccall((:GEOSisSimple_r, libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p), "GEOSisSimple_r")
end
"Whether a line is closed: its last point its first (Django's `closed`); a multilinestring when all its lines are."
is_closed(g::Union{LineString,MultiLineString}) = with_geos(g) do ctx, p
    geos_bool(ccall((:GEOSisClosed_r, libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p), "GEOSisClosed_r")
end
is_closed(@nospecialize(g::Geometry)) = false
"Whether a line is a ring: closed and simple (Django's `ring`); other geometries aren't."
is_ring(g::LineString) = with_geos(g) do ctx, p
    geos_bool(ccall((:GEOSisRing_r, libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p), "GEOSisRing_r")
end
is_ring(@nospecialize(g::Geometry)) = false
"How many geometries a geometry holds: 1 for a single one (Django's `num_geom`)."
num_geom(@nospecialize(g::Geometry)) = g isa Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection} ? length(g.geoms) : 1
"How many coordinates a geometry has (Django's `num_coords`, the same as `num_points`)."
num_coords(@nospecialize(g::Geometry)) = num_points(g)

# --- prepared geometries (GEOS's PreparedGeometry, Django's `geom.prepared`) ---------------------------------------

"""
    prepared(g) -> PreparedGeometry

A geometry for testing many others against (Django's `geom.prepared`, GEOS's PreparedGeometry, which indexes its
segments once): `contains(p, g)`, `contains_properly(p, g)`, `covers`, `crosses`, `disjoint`, `intersects`,
`overlaps`, `touches` and `within`, the same answers as `g`'s own.
"""
mutable struct PreparedGeometry
    geom::Geometry
    gptr::Ptr{Cvoid}          # the GEOS geometry (the prepared one points into it)
    pptr::Ptr{Cvoid}
    function PreparedGeometry(g::Geometry)
        lock(GEOS_LOCK)
        p = try
            ctx = geos_ctx()
            gp = to_geos(ctx, g)
            pp = ccall((:GEOSPrepare_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, gp)
            pp == C_NULL && (geos_destroy(ctx, gp); geos_fail("GEOSPrepare_r"))
            new(g, gp, pp)
        finally
            unlock(GEOS_LOCK)
        end
        finalizer(p) do x
            ctx_now = GEOS_CTX[]
            ctx_now == C_NULL && return            # (a context from before a restart: gone with it)
            lock(GEOS_TO_FREE_LOCK)
            push!(GEOS_TO_FREE, (x.pptr, x.gptr))
            unlock(GEOS_TO_FREE_LOCK)
        end
    end
end
prepared(g::Geometry) = PreparedGeometry(g)
Base.show(io::IO, p::PreparedGeometry) = print(io, "PreparedGeometry(", p.geom, ")")
for (f, c) in ((:(Base.contains), :GEOSPreparedContains_r), (:contains_properly, :GEOSPreparedContainsProperly_r),
               (:intersects, :GEOSPreparedIntersects_r), (:disjoint, :GEOSPreparedDisjoint_r), (:within, :GEOSPreparedWithin_r),
               (:covers, :GEOSPreparedCovers_r), (:crosses, :GEOSPreparedCrosses_r), (:overlaps, :GEOSPreparedOverlaps_r),
               (:touches, :GEOSPreparedTouches_r))
    @eval function $f(p::PreparedGeometry, @nospecialize(g::Geometry))
        lock(GEOS_LOCK)
        try
            ctx = geos_ctx()
            q = to_geos(ctx, g)
            try
                GEOS_ERROR[] = ""
                geos_bool(ccall(($(QuoteNode(c)), libgeos), Cchar, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, p.pptr, q), $(string(c)))
            finally
                geos_destroy(ctx, q)
            end
        finally
            unlock(GEOS_LOCK)
        end
    end
end

# --- GEOS's WKT and WKB writers (Django's WKTWriter, WKBWriter) -----------------------------------------------------

"""
    WKTWriter(; dim = 2, trim = false, precision = nothing)

GEOS's WKT writer (Django's `WKTWriter`): `write(w, g)` is the text. `dim` 3 writes Zs (`POINT Z (...)`), 2 leaves
them out; `trim` writes numbers as short as they go (else with 16 decimals); `precision` rounds to that many
decimals. Its fields may be set: `w.trim = true`; a bad value is an ArgumentError when it writes.
"""
mutable struct WKTWriter
    dim::Any
    trim::Any
    precision::Any
end
WKTWriter(; dim = 2, trim::Bool = false, precision = nothing) = WKTWriter(dim, trim, precision)
function Base.write(w::WKTWriter, @nospecialize(g::Geometry))
    w.dim in (2, 3) || throw(ArgumentError("WKT output dimension must be 2 or 3"))
    w.trim isa Bool || throw(ArgumentError("WKT output trim must be true or false"))
    (w.precision === nothing || w.precision isa Integer && w.precision >= 0) ||
        throw(ArgumentError("WKT output rounding precision must be non-negative integer or None."))
    with_geos(g) do ctx, p
        wr = ccall((:GEOSWKTWriter_create_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid},), ctx)
        try
            ccall((:GEOSWKTWriter_setTrim_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cchar), ctx, wr, w.trim)
            ccall((:GEOSWKTWriter_setRoundingPrecision_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, wr, something(w.precision, -1))
            ccall((:GEOSWKTWriter_setOutputDimension_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, wr, w.dim)
            ccall((:GEOSWKTWriter_setOld3D_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, wr, 0)
            geos_string(ctx, ccall((:GEOSWKTWriter_write_r, libgeos), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), ctx, wr, p), "GEOSWKTWriter_write_r")
        finally
            ccall((:GEOSWKTWriter_destroy_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, wr)
        end
    end
end

"""
    WKBWriter(; byteorder = 1, outdim = 2, srid = false)

GEOS's WKB writer (Django's `WKBWriter`): `write(w, g)` the bytes, `write_hex(w, g)` upper-case hex.
`byteorder` 1 is little-endian (NDR), 0 big-endian (XDR); `outdim` 3 writes Zs (GEOS's EWKB flag), 2 leaves them out;
`srid = true` writes the geometry's SRID (when it has one: EWKB). Its fields may be set: `w.byteorder = 0`; a bad
value is an ArgumentError when it writes.
"""
mutable struct WKBWriter
    byteorder::Any
    outdim::Any
    srid::Any
end
WKBWriter(; byteorder = 1, outdim = 2, srid::Bool = false) = WKBWriter(byteorder, outdim, srid)
function Base.write(w::WKBWriter, @nospecialize(g::Geometry))
    w.byteorder in (0, 1) && !(w.byteorder isa Bool) || throw(ArgumentError("Byte order parameter must be 0 (Big Endian) or 1 (Little Endian)."))
    w.outdim in (2, 3) && !(w.outdim isa Bool) || throw(ArgumentError("WKB output dimension must be 2 or 3"))
    withsrid = w.srid === true
    g isa Point && isempty(g) && !withsrid && throw(ArgumentError("Empty point is not representable in WKB."))
    with_geos(g) do ctx, p
        wr = ccall((:GEOSWKBWriter_create_r, libgeos), Ptr{Cvoid}, (Ptr{Cvoid},), ctx)
        try
            ccall((:GEOSWKBWriter_setByteOrder_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, wr, w.byteorder)
            ccall((:GEOSWKBWriter_setOutputDimension_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, wr, w.outdim)
            ccall((:GEOSWKBWriter_setIncludeSRID_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cchar), ctx, wr, withsrid)
            n = Ref{Csize_t}(0)
            buf = ccall((:GEOSWKBWriter_write_r, libgeos), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ref{Csize_t}), ctx, wr, p, n)
            buf == C_NULL && geos_fail("GEOSWKBWriter_write_r")
            bytes = copy(unsafe_wrap(Array, buf, n[]))
            ccall((:GEOSFree_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, buf)
            bytes
        finally
            ccall((:GEOSWKBWriter_destroy_r, libgeos), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, wr)
        end
    end
end
"The WKB a WKBWriter writes, as upper-case hex (Django's `WKBWriter.write_hex`)."
write_hex(w::WKBWriter, g::Geometry) = uppercase(bytes2hex(write(w, g)))

# --- small planar helpers other readers still use (shapefile rings, OGR's curves) ----------------------------------

cross(o, a, b) = (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1])
seglen(a, b) = hypot(b[1] - a[1], b[2] - a[2])
# twice the signed area; the coordinates taken from the first's, as GEOS does, so that far from the origin
# (degrees of longitude) the products don't cancel each other's digits
ring_area2(r, o = isempty(r) ? (0.0, 0.0) : r[1]) =
    sum(((r[i][1] - o[1]) * (r[i+1][2] - o[2]) - (r[i+1][1] - o[1]) * (r[i][2] - o[2]) for i in 1:length(r)-1); init = 0.0)
"""
Whether `p` is on segment a-b, within a distance that follows the coordinates' magnitude (#400: 16 ulps of the largest,
at least 1e-12): in metres, at UTM's millions, rounding alone is about 1e-9, far past a fixed 1e-12.
"""
function on_segment(p, a, b)
    t = max(1e-12, 16 * eps(Float64) * max(abs(a[1]), abs(a[2]), abs(b[1]), abs(b[2]), abs(p[1]), abs(p[2])))
    abs(cross(a, b, p)) <= t * max(1.0, seglen(a, b)) &&
        min(a[1], b[1]) - t <= p[1] <= max(a[1], b[1]) + t && min(a[2], b[2]) - t <= p[2] <= max(a[2], b[2]) + t
end
