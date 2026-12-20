# GIS: GEOS's and OGR's smaller APIs (Django's geos and gdal modules), on Juango's geometry values -
#
#     write(WKTWriter(dim = 3, trim = true, precision = 3), g)     # "POINT Z (5.346 23 1.5)"
#     write_hex(WKBWriter(byteorder = 0, outdim = 3, srid = true), g)
#     read(WKTReader(), "POINT (5 23)"); read(WKBReader(), hex_or_bytes)
#     p = prepared(mpoly); contains(p, pt); intersects(p, pt); covers(p, pt); ...
#     fromfile("point.wkt"); LinearRing([(0, 0), (1, 0), (0, 1), (0, 0)]); is_counterclockwise(ring)
#     exterior_ring(poly); interior_ring(poly, 1); num_interior_rings(poly); geom_typeid(g); geom_srs(g)
#     set_3d(g, true); set_measured(g, false); close_rings(poly); geom_count(g); point_count(g); wkb_size(g)

# --- readers and writers (Django's WKTReader, WKTWriter, WKBReader, WKBWriter) -------------------------------------

"Reads WKT (Django's `WKTReader`): `read(WKTReader(), \"POINT (5 23)\")`, text or its bytes; no SRID (0) unless `srid`."
struct WKTReader end
"Reads WKB (Django's `WKBReader`): `read(WKBReader(), bytes_or_hex)`; EWKB's SRID kept, else none (0) unless `srid`."
struct WKBReader end
function Base.read(::WKTReader, wkt; srid::Integer = 0)
    wkt isa AbstractVector{UInt8} && (wkt = String(copy(wkt)))
    wkt isa AbstractString || throw(ArgumentError("'wkt' must be bytes or str (got $(repr(wkt)) instead)."))
    parse_wkt(wkt; srid = srid)
end
function Base.read(::WKBReader, wkb; srid::Integer = 0)
    wkb isa Union{AbstractString,AbstractVector{UInt8}} || throw(ArgumentError("'wkb' must be bytes, str or memoryview (got $(repr(wkb)) instead)."))
    # (hex given as bytes, b"0101...", as Django's reader takes it)
    wkb isa AbstractVector{UInt8} && !isempty(wkb) && wkb[1] in (UInt8('0'), UInt8('1')) && all(b -> b in codeunits("0123456789abcdefABCDEF"), wkb) &&
        (wkb = String(copy(wkb)))
    parse_wkb(wkb; srid = srid)
end

"""
    WKTWriter(; dim = 2, trim = false, precision = nothing)

Writes WKT as GEOS's writer does (Django's `WKTWriter`): `write(w, g)` is the text. `dim` 3 writes Zs (`POINT Z (...)`),
2 leaves them out; `trim` writes numbers as short as they go (else with 16 decimals); `precision` rounds to that many
decimals. Its fields may be set: `w.trim = true`; a bad value is an ArgumentError when it writes.
"""
mutable struct WKTWriter
    dim::Any
    trim::Any
    precision::Any
end
WKTWriter(; dim = 2, trim::Bool = false, precision = nothing) = WKTWriter(dim, trim, precision)
function wktw_num(w::WKTWriter, x::Float64)
    p = w.precision
    s = if p !== nothing
        Printf.format(Printf.Format("%.$(p)f"), x)
    elseif w.trim
        isinteger(x) && abs(x) < 1e15 ? string(Int(x)) : (t = string(x); occursin('e', t) ? @sprintf("%.17g", x) : t)
    else
        @sprintf("%.16f", x)
    end
    p !== nothing && w.trim && occursin('.', s) && (s = rstrip(rstrip(s, '0'), '.'))
    s == "-0" ? "0" : s
end
wktw_pts(w, cs, zs, z3) = join([wktw_num(w, c[1]) * " " * wktw_num(w, c[2]) * (z3 && zs !== nothing ? " " * wktw_num(w, zs[i]) : "") for (i, c) in enumerate(cs)], ", ")
wktw_body(w, g::Point, z3) = isempty(g) ? "EMPTY" : "(" * wktw_pts(w, [(g.x, g.y)], g.z === nothing ? nothing : [g.z], z3) * ")"
wktw_body(w, g::Union{LineString,CircularString}, z3) = isempty(g) ? "EMPTY" : "(" * wktw_pts(w, g.coords, g.z, z3) * ")"
wktw_body(w, g::Polygon, z3) = isempty(g.rings) ? "EMPTY" :
    "(" * join(["(" * wktw_pts(w, r, g.z === nothing ? nothing : g.z[i], z3) * ")" for (i, r) in enumerate(g.rings)], ", ") * ")"
wktw_body(w, g::Union{MultiPoint,MultiLineString,MultiPolygon}, z3) = isempty(g.geoms) ? "EMPTY" : "(" * join([wktw_body(w, x, z3) for x in g.geoms], ", ") * ")"
wktw_body(w, g::GeomParts, z3) = isempty(g.geoms) ? "EMPTY" :
    "(" * join([g isa GeometryCollection || !(x isa Union{LineString,Polygon}) ? wktw_text(w, x, z3) : wktw_body(w, x, z3) for x in g.geoms], ", ") * ")"
function wktw_text(w::WKTWriter, g::Geometry, z3::Bool)
    b = wktw_body(w, g, z3)
    geom_type(g) * (b == "EMPTY" ? " EMPTY" : (z3 && hasz(g) ? " Z " : " ") * b)
end
function Base.write(w::WKTWriter, g::Geometry)
    w.dim in (2, 3) || throw(ArgumentError("WKT output dimension must be 2 or 3"))
    w.trim isa Bool || throw(ArgumentError("WKT output trim must be true or false"))
    (w.precision === nothing || w.precision isa Integer && w.precision >= 0) ||
        throw(ArgumentError("WKT output rounding precision must be non-negative integer or None."))
    wktw_text(w, g, w.dim == 3)
end

"""
    WKBWriter(; byteorder = 1, outdim = 2, srid = false)

Writes WKB as GEOS's writer does (Django's `WKBWriter`): `write(w, g)` the bytes, `write_hex(w, g)` upper-case hex.
`byteorder` 1 is little-endian (NDR), 0 big-endian (XDR); `outdim` 3 writes Zs (GEOS's EWKB flag), 2 leaves them out;
`srid = true` writes the geometry's SRID (when it has one: EWKB). Ms are left out. Its fields may be set:
`w.byteorder = 0`; a bad value is an ArgumentError when it writes.
"""
mutable struct WKBWriter
    byteorder::Any
    outdim::Any
    srid::Any
end
WKBWriter(; byteorder = 1, outdim = 2, srid::Bool = false) = WKBWriter(byteorder, outdim, srid)
function wkbw_geom(io, g::Geometry, big::Bool, z3::Bool, srid)
    c(x) = big ? hton(x) : htol(x)
    z = z3 && hasz(g)
    write(io, big ? 0x00 : 0x01)
    write(io, c(UInt32(wkb_type(g)) | (z ? 0x80000000 : 0x00000000) | (srid === nothing ? 0x00000000 : 0x20000000)))
    srid === nothing || write(io, c(UInt32(srid)))
    pts(cs, zs) = (write(io, c(UInt32(length(cs)))); for (i, p) in enumerate(cs)
                       write(io, c(p[1])); write(io, c(p[2])); z && write(io, c(zs[i]))
                   end)
    if g isa Point
        write(io, c(isempty(g) ? NaN : g.x)); write(io, c(isempty(g) ? NaN : g.y)); z && write(io, c(something(g.z, NaN)))
    elseif g isa Union{LineString,CircularString}
        pts(g.coords, g.z)
    elseif g isa Polygon
        write(io, c(UInt32(length(g.rings))))
        for (i, r) in enumerate(g.rings)
            pts(r, g.z === nothing ? nothing : g.z[i])
        end
    else
        write(io, c(UInt32(length(g.geoms))))
        foreach(x -> wkbw_geom(io, x, big, z3, nothing), g.geoms)
    end
    io
end
function Base.write(w::WKBWriter, g::Geometry)
    w.byteorder in (0, 1) && !(w.byteorder isa Bool) || throw(ArgumentError("Byte order parameter must be 0 (Big Endian) or 1 (Little Endian)."))
    w.outdim in (2, 3) && !(w.outdim isa Bool) || throw(ArgumentError("WKB output dimension must be 2 or 3"))
    withsrid = w.srid === true
    g isa Point && isempty(g) && !withsrid && throw(ArgumentError("Empty point is not representable in WKB."))
    take!(wkbw_geom(IOBuffer(), g, w.byteorder == 0, w.outdim == 3, withsrid && g.srid != 0 ? g.srid : nothing))
end
"The WKB a WKBWriter writes, as upper-case hex (Django's `WKBWriter.write_hex`)."
write_hex(w::WKBWriter, g::Geometry) = uppercase(bytes2hex(write(w, g)))

# --- prepared geometries (GEOS's PreparedGeometry, Django's `geom.prepared`) ---------------------------------------

"""
    prepared(g) -> PreparedGeometry

A geometry for testing many others against (Django's `geom.prepared`): `contains(p, g)`, `contains_properly(p, g)`,
`covers`, `crosses`, `disjoint`, `intersects`, `overlaps`, `touches` and `within`, the same answers as `g`'s own.
"""
struct PreparedGeometry
    geom::Geometry
end
prepared(g::Geometry) = PreparedGeometry(g)
Base.show(io::IO, p::PreparedGeometry) = print(io, "PreparedGeometry(", p.geom, ")")
Base.contains(p::PreparedGeometry, g::Geometry) = contains(p.geom, g)
intersects(p::PreparedGeometry, g::Geometry) = intersects(p.geom, g)
disjoint(p::PreparedGeometry, g::Geometry) = disjoint(p.geom, g)
within(p::PreparedGeometry, g::Geometry) = within(p.geom, g)
covers(p::PreparedGeometry, g::Geometry) = covers(p.geom, g)
crosses(p::PreparedGeometry, g::Geometry) = crosses(p.geom, g)
overlaps(p::PreparedGeometry, g::Geometry) = overlaps(p.geom, g)
touches(p::PreparedGeometry, g::Geometry) = touches(p.geom, g)
"Whether `b` is inside `a` without touching its boundary (GEOS's and PostGIS's ST_ContainsProperly)."
contains_properly(a::Geometry, b::Geometry) = relate_pattern(a, b, "T**FF*FF*")
contains_properly(p::PreparedGeometry, g::Geometry) = contains_properly(p.geom, g)

# --- GEOS's smaller pieces ------------------------------------------------------------------------------------------

"""
    fromfile(path_or_io; srid = 4326)

A geometry from a file (Django's `fromfile`): WKT, EWKT, HEXEWKB or GeoJSON text, or WKB bytes.
"""
function fromfile(x; srid::Integer = 4326)
    bytes = x isa AbstractString ? read(x) : read(x)
    isempty(bytes) && throw(ArgumentError("String input unrecognized as WKT EWKT, and HEXEWKB."))
    bytes[1] in (0x00, 0x01) ? parse_wkb(bytes; srid = srid) : parse_geometry(String(bytes); srid = srid)
end

"""
    LinearRing(points; srid = 4326), LinearRing(p1, p2, ...; srid = 4326)

A ring (Django's `LinearRing`): Juango keeps one as a closed LineString, as GDAL reads `LINEARRING`. It needs at least 4
points, the last the first.
"""
function LinearRing(points::AbstractVector; srid::Integer = 4326)
    n = length(points)
    0 < n < 4 && throw(ArgumentError("LinearRing requires at least 4 points, got $n."))
    l = LineString(points; srid = srid)
    n == 0 || l.coords[1] == l.coords[end] || throw(ArgumentError("Points of LinearRing do not form a closed linestring"))
    l
end
LinearRing(p::Union{Tuple,AbstractVector{<:Real}}, ps::Union{Tuple,AbstractVector{<:Real}}...; srid::Integer = 4326) = LinearRing(Any[p, ps...]; srid = srid)
LinearRing(; srid::Integer = 4326) = LinearRing(Any[]; srid = srid)
"Whether a ring runs counterclockwise (Django's `LinearRing.is_counterclockwise`)."
function is_counterclockwise(r::LineString)
    isempty(r.coords) && throw(ArgumentError("Orientation of an empty LinearRing cannot be determined."))
    ring_area2(r.coords) > 0
end
"A polygon's number of holes (Django's `num_interior_rings`)."
num_interior_rings(p::Polygon) = max(length(p.rings) - 1, 0)
"A polygon's outer ring, as a closed LineString (Django's `exterior_ring`, `shell`, `poly[0]`)."
exterior_ring(p::Polygon) = polygon_ring(p, 1)
"A polygon's `i`th hole (from 1), as a closed LineString (Django's `poly[i]`)."
function interior_ring(p::Polygon, i::Integer)
    1 <= i <= num_interior_rings(p) || throw(BoundsError(p.rings, i + 1))
    polygon_ring(p, i + 1)
end
polygon_ring(p::Polygon, i) = (isempty(p.rings) ? LineString(Coord[], nothing, nothing, p.srid) :
    LineString(p.rings[i], p.z === nothing ? nothing : p.z[i], p.m === nothing ? nothing : p.m[i], p.srid))
"GEOS's number for the kind of geometry (Django's `geom_typeid`): Point 0, LineString 1, Polygon 3, MultiPoint 4, ..., GeometryCollection 7, curves 8 to 12."
geom_typeid(g::Geometry) = g isa Point ? 0 : g isa LineString ? 1 : g isa Polygon ? 3 : wkb_type(g)
"The geometry's SpatialReference (Django's `geom.srs`), or nothing without an SRID or for one Juango doesn't know."
function geom_srs(g::Geometry)
    g.srid > 0 || return nothing
    try
        SpatialReference(g.srid)
    catch e
        e isa SRSException || rethrow()
        nothing
    end
end

# --- OGR's smaller pieces -------------------------------------------------------------------------------------------

"""
    set_3d(g, value::Bool); set_measured(g, value::Bool)

`g` with Zs (0 where it had none) or without (Django's `OGRGeometry.set_3d`), with Ms or without (`set_measured`).
Juango's geometries are values: these return new ones.
"""
function set_3d(g::Geometry, value)
    value isa Bool || throw(ArgumentError("Input to 'set_3d' must be a boolean, got '$(repr(value))'."))
    geom_set_dims(g, value, nothing)
end
function set_measured(g::Geometry, value)
    value isa Bool || throw(ArgumentError("Input to 'set_measured' must be a boolean, got '$(repr(value))'."))
    geom_set_dims(g, nothing, value)
end
dims_vals(v, n, on) = on === nothing ? v : on ? (v === nothing ? zeros(n) : v) : nothing
function geom_set_dims(g::Point, z, m)
    e = isempty(g)
    Point(g.x, g.y, z === nothing ? g.z : z ? (e ? g.z : something(g.z, 0.0)) : nothing, m === nothing ? g.m : m ? (e ? g.m : something(g.m, 0.0)) : nothing, g.srid)
end
geom_set_dims(g::G, z, m) where {G<:Union{LineString,CircularString}} =
    G(g.coords, dims_vals(g.z, length(g.coords), z), dims_vals(g.m, length(g.coords), m), g.srid)
function geom_set_dims(g::Polygon, z, m)
    zs = z === nothing ? g.z : z ? Vector{Float64}[g.z === nothing ? zeros(length(r)) : g.z[i] for (i, r) in enumerate(g.rings)] : nothing
    ms = m === nothing ? g.m : m ? Vector{Float64}[g.m === nothing ? zeros(length(r)) : g.m[i] for (i, r) in enumerate(g.rings)] : nothing
    Polygon(g.rings, isempty(g.rings) && z === true ? nothing : zs, isempty(g.rings) && m === true ? nothing : ms, g.srid)
end
geom_set_dims(g::G, z, m) where {G<:GeomParts} = G(eltype(g.geoms)[geom_set_dims(x, z, m) for x in g.geoms], g.srid)

"`g` with each polygon's open rings closed, their first point added at the end (Django's `OGRGeometry.close_rings`)."
function close_rings(g::Polygon)
    open_ = [!isempty(r) && r[1] != r[end] for r in g.rings]
    any(open_) || return g
    Polygon([o ? vcat(r, [r[1]]) : r for (o, r) in zip(open_, g.rings)],
            g.z === nothing ? nothing : [o ? vcat(z, [z[1]]) : z for (o, z) in zip(open_, g.z)],
            g.m === nothing ? nothing : [o ? vcat(m, [m[1]]) : m for (o, m) in zip(open_, g.m)], g.srid)
end
close_rings(g::G) where {G<:GeomParts} = G(eltype(g.geoms)[close_rings(x) for x in g.geoms], g.srid)
close_rings(g::Geometry) = g
"The number of a geometry's elements (OGR's `geom_count`): a polygon's rings, a collection's members; 0 otherwise."
geom_count(g::Polygon) = length(g.rings)
geom_count(g::GeomParts) = length(g.geoms)
geom_count(g::Geometry) = 0
"The number of points (OGR's `point_count`, Django's alias of `num_points`)."
point_count(g::Geometry) = num_points(g)
"The size of the geometry's WKB, in bytes (OGR's `wkb_size`)."
wkb_size(g::Geometry) = length(ogr_wkb(g))

# --- layers -----------------------------------------------------------------------------------------------------------

"A layer's fields' widths (Django's `Layer.field_widths`)."
field_widths(l::Layer) = [f.width for f in l.fields]
"A layer's fields' precisions (Django's `Layer.field_precisions`)."
field_precisions(l::Layer) = [f.precision for f in l.fields]
const OGR_READ_CAPABILITIES = ("RandomRead", "FastFeatureCount", "FastGetExtent", "StringsAsUTF8", "FastSetNextByIndex")
"""
    test_capability(layer, capability) -> Bool

Whether the layer does an OGR capability (Django's `Layer.test_capability`): Juango reads data sources, so the reading
ones (\"RandomRead\", \"FastFeatureCount\", \"FastGetExtent\", \"StringsAsUTF8\", \"FastSetNextByIndex\") but not the
writing ones (\"SequentialWrite\", \"RandomWrite\", \"CreateField\", \"DeleteFeature\", \"Transactions\", ...).
"""
test_capability(l::Layer, capability::AbstractString) = capability in OGR_READ_CAPABILITIES
