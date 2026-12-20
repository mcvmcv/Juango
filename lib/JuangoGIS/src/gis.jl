# GIS: geometry fields and spatial queries on PostGIS ----------------------------------------------
#
#     @model struct City
#         name     = CharField(max_length = 100)
#         location = PointField()                       # SRID 4326 (longitude, latitude)
#     end
#     wellington = Point(174.7762, -41.2865)
#     filter(City; location__distance_lte = (wellington, D(km = 50)))
#     filter(City; location__within = region.area)
#     order_by(annotate(objects(City); d = Distance(:location, wellington)), "d")   # metres
#     geojson(objects(City); geometry = :location, properties = [:name])          # FeatureCollection
#
# Geometries are small Julia values that read and write WKT/EWKT, GeoJSON and (E)WKB; the
# spatial work is done by PostGIS. Coordinates are (x, y) = (longitude, latitude) in SRID 4326.

abstract type Geometry end
"How many GeometryCollections parsed input may nest (Django's MAX_GEOM_COLLECTIONS): deeper input is refused, not recursed into."
const MAX_GEOM_COLLECTIONS = 198

const Coord = NTuple{2,Float64}
coord(p) = (Float64(p[1]), Float64(p[2]))
# 3D geometries (Django's `dim = 3`): a Z for each point, kept beside the (x, y) coordinates (nothing: 2D)
"The Zs of points given as (x, y, z): nothing when they're (x, y); all or none."
function zs_of(cs)
    isempty(cs) && return nothing
    n = length(first(cs))
    all(c -> length(c) == n, cs) || throw(ArgumentError("a geometry's points must all be 2D or all 3D"))
    n == 3 ? Float64[Float64(c[3]) for c in cs] : n == 2 ? nothing : throw(ArgumentError("a point has 2 or 3 coordinates, not $n"))
end
# measured geometries (Django's `hasm`): an M for each point, beside the Zs (nothing: none)
function ms_of(m, n)
    m === nothing && return nothing
    length(m) == n || throw(ArgumentError("a geometry needs one measure for each of its $n points, not $(length(m))"))
    Float64[Float64(x) for x in m]
end

"""
`Point(x, y; srid=4326)`, or `Point(x, y, z; srid=4326)` in 3D: for SRID 4326, x is longitude and y latitude.
`m = value` gives it a measure (Django's `hasm`: `POINT M (x y m)`, `POINT ZM (x y z m)`).
"""
struct Point <: Geometry
    x::Float64
    y::Float64
    z::Union{Nothing,Float64}
    m::Union{Nothing,Float64}
    srid::Int
end
Point(x::Real, y::Real, z, srid::Integer) = Point(Float64(x), Float64(y), z === nothing ? nothing : Float64(z), nothing, Int(srid))
Point(x::Real, y::Real; srid::Integer = 4326, m::Union{Nothing,Real} = nothing) = Point(Float64(x), Float64(y), nothing, m === nothing ? nothing : Float64(m), Int(srid))
Point(x::Real, y::Real, z::Real; srid::Integer = 4326, m::Union{Nothing,Real} = nothing) = Point(Float64(x), Float64(y), Float64(z), m === nothing ? nothing : Float64(m), Int(srid))
Point(c::Union{Tuple,AbstractVector}; srid::Integer = 4326) = length(c) == 3 ? Point(c[1], c[2], c[3]; srid = srid) : Point(c[1], c[2]; srid = srid)

"`LineString([(x, y), ...]; srid=4326)`, or `[(x, y, z), ...]` in 3D; `m = [measure, ...]`, one for each point."
struct LineString <: Geometry
    coords::Vector{Coord}
    z::Union{Nothing,Vector{Float64}}
    m::Union{Nothing,Vector{Float64}}
    srid::Int
end
LineString(cs, z, srid::Integer) = LineString(cs, z, nothing, Int(srid))
LineString(cs::Vector{Coord}, srid::Int) = LineString(cs, nothing, nothing, srid)
LineString(cs; srid::Integer = 4326, m = nothing) = (v = collect(cs); LineString(Coord[coord(c) for c in v], zs_of(v), ms_of(m, length(v)), Int(srid)))

"`Polygon([(x, y), ...]; srid=4326)` or `Polygon([outer_ring, hole...])` (points `(x, y, z)` in 3D). Rings are closed automatically."
struct Polygon <: Geometry
    rings::Vector{Vector{Coord}}
    z::Union{Nothing,Vector{Vector{Float64}}}
    m::Union{Nothing,Vector{Vector{Float64}}}
    srid::Int
end
Polygon(rings, z, srid::Integer) = Polygon(rings, z, nothing, Int(srid))
Polygon(rings::Vector{Vector{Coord}}, srid::Int) = Polygon(rings, nothing, nothing, srid)
closering(r) = (isempty(r) || r[1] == r[end]) ? r : vcat(r, [r[1]])
function Polygon(rings; srid::Integer = 4326)
    rs = collect(rings)
    isempty(rs) && return Polygon(Vector{Coord}[], Int(srid))                                  # (an empty polygon)
    (rs[1] isa Tuple || rs[1] isa AbstractVector{<:Real}) && (rs = [rs])   # a single ring
    full = [closering([Tuple(Float64.(collect(c))) for c in r]) for r in rs]
    zs = [zs_of(r) for r in full]
    any(z -> z === nothing, zs) && !all(z -> z === nothing, zs) && throw(ArgumentError("a polygon's rings must all be 2D or all 3D"))
    Polygon([Coord[coord(c) for c in r] for r in full], zs[1] === nothing ? nothing : Vector{Float64}[z for z in zs], Int(srid))
end
"Whether a geometry has Z coordinates (Django's `hasz`): a collection when its members have."
hasz(g::Point) = g.z !== nothing
hasz(g::Union{LineString,Polygon}) = g.z !== nothing
hasz(g::Geometry) = !isempty(g.geoms) && all(hasz, g.geoms)
"Whether a geometry has measures, M values (Django's `hasm`): a collection when its members have."
hasm(g::Union{Point,LineString,Polygon}) = g.m !== nothing
hasm(g::Geometry) = !isempty(g.geoms) && all(hasm, g.geoms)
"A point's coordinates: (x, y), or (x, y, z) in 3D."
xyz(x, y, z) = z === nothing ? (x, y) : (x, y, z)

"Collections of points, lines or polygons."
struct MultiPoint <: Geometry
    geoms::Vector{Point}
    srid::Int
end
struct MultiLineString <: Geometry
    geoms::Vector{LineString}
    srid::Int
end
struct MultiPolygon <: Geometry
    geoms::Vector{Polygon}
    srid::Int
end
MultiPoint(ps; srid::Integer = 4326) = MultiPoint(Point[p isa Point ? with_srid(p, srid) : Point(p; srid = srid) for p in ps], Int(srid))
MultiLineString(ls; srid::Integer = 4326) = MultiLineString(LineString[l isa LineString ? with_srid(l, srid) : LineString(l; srid = srid) for l in ls], Int(srid))
MultiPolygon(ps; srid::Integer = 4326) = MultiPolygon(Polygon[p isa Polygon ? with_srid(p, srid) : Polygon(p; srid = srid) for p in ps], Int(srid))
"`GeometryCollection([geometry, ...]; srid=4326)`: geometries of any kinds together (PostGIS gives an empty one for an empty result)."
struct GeometryCollection <: Geometry
    geoms::Vector{Geometry}
    srid::Int
end
# (a collection's members are in its SRID, as GEOS's)
GeometryCollection(gs; srid::Integer = 4326) = GeometryCollection(Geometry[with_srid(g, srid) for g in gs], Int(srid))

# Curved geometries (PostGIS's and GDAL's; GEOS has none): arcs, and lines, polygons and collections of them
"""
`CircularString([(x, y), ...]; srid=4326)`: circular arcs, each through three points (its start, a point on it and its
end; the end of one is the start of the next), as PostGIS's and GDAL's.
"""
struct CircularString <: Geometry
    coords::Vector{Coord}
    z::Union{Nothing,Vector{Float64}}
    m::Union{Nothing,Vector{Float64}}
    srid::Int
end
CircularString(cs, z, srid::Integer) = CircularString(cs, z, nothing, Int(srid))
hasz(g::CircularString) = g.z !== nothing
hasm(g::CircularString) = g.m !== nothing
CircularString(cs; srid::Integer = 4326, m = nothing) = (v = collect(cs); CircularString(Coord[coord(c) for c in v], zs_of(v), ms_of(m, length(v)), Int(srid)))
"`CompoundCurve([line_or_arc, ...]; srid=4326)`: LineStrings and CircularStrings end to end."
struct CompoundCurve <: Geometry
    geoms::Vector{Geometry}
    srid::Int
end
"`CurvePolygon([ring, ...]; srid=4326)`: a polygon whose rings may be curves (LineStrings, CircularStrings, CompoundCurves)."
struct CurvePolygon <: Geometry
    geoms::Vector{Geometry}
    srid::Int
end
"`MultiCurve([curve, ...]; srid=4326)`: LineStrings, CircularStrings and CompoundCurves."
struct MultiCurve <: Geometry
    geoms::Vector{Geometry}
    srid::Int
end
"`MultiSurface([surface, ...]; srid=4326)`: Polygons and CurvePolygons."
struct MultiSurface <: Geometry
    geoms::Vector{Geometry}
    srid::Int
end
CompoundCurve(gs; srid::Integer = 4326) = CompoundCurve(Geometry[with_srid(g, srid) for g in gs], Int(srid))
CurvePolygon(gs; srid::Integer = 4326) = CurvePolygon(Geometry[with_srid(g, srid) for g in gs], Int(srid))
MultiCurve(gs; srid::Integer = 4326) = MultiCurve(Geometry[with_srid(g, srid) for g in gs], Int(srid))
MultiSurface(gs; srid::Integer = 4326) = MultiSurface(Geometry[with_srid(g, srid) for g in gs], Int(srid))
"The geometries made of others (collections, and the curves' compound ones)."
const GeomParts = Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection,CompoundCurve,CurvePolygon,MultiCurve,MultiSurface}
"Whether a geometry is or holds a curve (Django's `OGRGeometry.has_curve`)."
has_curve(g::Union{CircularString,CompoundCurve,CurvePolygon,MultiCurve,MultiSurface}) = true
has_curve(g::GeometryCollection) = any(has_curve, g.geoms)
has_curve(g::Geometry) = false

Base.:(==)(a::G, b::G) where {G<:Geometry} = all(getfield(a, f) == getfield(b, f) for f in fieldnames(G))
Base.:(==)(a::Point, b::Point) = a.srid == b.srid && (a.x == b.x && a.y == b.y && isequal(a.z, b.z) && isequal(a.m, b.m) || isempty(a) && isempty(b))
"""
    isapprox(a::Geometry, b::Geometry; atol = 0)

The same kind of geometry with the same points in the same order, each coordinate within `atol` (Django's
`equals_exact(other, tolerance)`).
"""
function Base.isapprox(a::Geometry, b::Geometry; atol::Real = 0)
    typeof(a) == typeof(b) || return false
    pa, pb = collect_points!(Coord[], a), collect_points!(Coord[], b)
    length(pa) == length(pb) && coords_shape(a) == coords_shape(b) && hasz(a) == hasz(b) &&
        all(abs(p[1] - q[1]) <= atol && abs(p[2] - q[2]) <= atol for (p, q) in zip(pa, pb)) &&
        (!hasz(a) || all(abs(p - q) <= atol for (p, q) in zip(collect_zs!(Float64[], a), collect_zs!(Float64[], b))))
end
coords_shape(g::Point) = isempty(g) ? 0 : 1
coords_shape(g::Union{LineString,CircularString}) = length(g.coords)
coords_shape(g::Polygon) = length.(g.rings)
coords_shape(g::GeomParts) = Any[(typeof(x), coords_shape(x)) for x in g.geoms]
"Whether a geometry has no points (`POINT EMPTY`, `GEOMETRYCOLLECTION EMPTY`; Django's `geom.empty`)."
Base.isempty(g::Point) = isnan(g.x)
Base.isempty(g::Union{LineString,CircularString}) = isempty(g.coords)
Base.isempty(g::Polygon) = all(isempty, g.rings)
Base.isempty(g::GeomParts) = all(isempty, g.geoms)
"The coordinates: `(x, y)` for a point, the points of a line, the rings of a polygon, those of each part of a collection (Django's `geom.coords`)."
coords(g::Point) = xyz(g.x, g.y, g.z)
coords(g::Union{LineString,CircularString}) = g.z === nothing ? g.coords : [(c[1], c[2], z) for (c, z) in zip(g.coords, g.z)]
coords(g::Polygon) = g.z === nothing ? g.rings : [[(c[1], c[2], z) for (c, z) in zip(r, rz)] for (r, rz) in zip(g.rings, g.z)]
coords(g::GeomParts) = [coords(x) for x in g.geoms]
"The number of points (Django's `geom.num_points`)."
num_points(g::Point) = isempty(g) ? 0 : 1
num_points(g::Union{LineString,CircularString}) = length(g.coords)
num_points(g::Polygon) = sum(length, g.rings; init = 0)
num_points(g::GeomParts) = sum(num_points, g.geoms; init = 0)
"The bounding box, `(xmin, ymin, xmax, ymax)` (Django's `geom.extent`); `nothing` when empty."
function extent(g::Geometry)
    ps = Coord[]
    collect_points!(ps, g)
    isempty(ps) && return nothing
    (minimum(first, ps), minimum(last, ps), maximum(first, ps), maximum(last, ps))
end
collect_points!(ps, g::Point) = isempty(g) ? ps : push!(ps, (g.x, g.y))
collect_points!(ps, g::Union{LineString,CircularString}) = append!(ps, g.coords)
collect_points!(ps, g::Polygon) = (foreach(r -> append!(ps, r), g.rings); ps)
collect_points!(ps, g::GeomParts) = (foreach(x -> collect_points!(ps, x), g.geoms); ps)
collect_zs!(zs, g::Point) = g.z === nothing ? zs : push!(zs, g.z)
collect_zs!(zs, g::Union{LineString,CircularString}) = g.z === nothing ? zs : append!(zs, g.z)
collect_zs!(zs, g::Polygon) = g.z === nothing ? zs : (foreach(r -> append!(zs, r), g.z); zs)
collect_zs!(zs, g::Geometry) = (foreach(x -> collect_zs!(zs, x), g.geoms); zs)
Base.hash(g::Geometry, h::UInt) = hash(ewkt(g), h)        # (the SRID too, as ==)
Base.show(io::IO, g::Geometry) = print(io, ewkt(g))
display_string(g::Geometry) = ewkt(g)
geom_type(g::Geometry) = uppercase(string(nameof(typeof(g))))
"""
    equals_identical(a, b)

The same kind of geometry, with the same structure, dimensions (Z, M) and coordinates, point for point (GEOS's
`equals_identical`, Django's `GEOSGeometry.equals_identical`): `POINT EMPTY` and `POINT Z EMPTY` aren't, a NaN
matches a NaN. The SRIDs aren't compared.
"""
equals_identical(a::Geometry, b::Geometry) = false
equals_identical(a::G, b::G) where {G<:Union{Point,LineString,Polygon,CircularString}} =
    all(isequal(getfield(a, f), getfield(b, f)) for f in fieldnames(G) if f !== :srid)
equals_identical(a::G, b::G) where {G<:GeomParts} =
    length(a.geoms) == length(b.geoms) && all(equals_identical(x, y) for (x, y) in zip(a.geoms, b.geoms))
with_srid(g::Point, s) = Point(g.x, g.y, g.z, g.m, Int(s))
with_srid(g::G, s) where {G<:Geometry} = G((getfield(g, f) for f in fieldnames(G)[1:end-1])..., s)
with_srid(g::G, s) where {G<:GeomParts} =
    G(eltype(g.geoms)[with_srid(x, s) for x in g.geoms], Int(s))

# --- WKT --------------------------------------------------------------------------------------------

fmtnum(x::Float64) = isinteger(x) && abs(x) < 1e15 ? string(Int(x)) : string(x)
wkt_coords(cs, zs = nothing, ms = nothing) = join([fmtnum(c[1]) * " " * fmtnum(c[2]) * (zs === nothing ? "" : " " * fmtnum(zs[i])) *
                                                    (ms === nothing ? "" : " " * fmtnum(ms[i])) for (i, c) in enumerate(cs)], ", ")
wkt_body(g::Point) = "(" * fmtnum(g.x) * " " * fmtnum(g.y) * (g.z === nothing ? "" : " " * fmtnum(g.z)) * (g.m === nothing ? "" : " " * fmtnum(g.m)) * ")"
wkt_body(g::Union{LineString,CircularString}) = "(" * wkt_coords(g.coords, g.z, g.m) * ")"
# (a curve's plain lines and polygons are written bare, as PostGIS writes them: COMPOUNDCURVE((0 0, 1 1), CIRCULARSTRING(...)))
curve_member_wkt(x) = x isa Union{LineString,Polygon} ? wkt_body(x) : wkt(x)
wkt_body(g::Union{CompoundCurve,CurvePolygon,MultiCurve,MultiSurface}) = "(" * join([curve_member_wkt(x) for x in g.geoms], ", ") * ")"
wkt_body(g::Polygon) = "(" * join(["(" * wkt_coords(r, g.z === nothing ? nothing : g.z[i], g.m === nothing ? nothing : g.m[i]) * ")" for (i, r) in enumerate(g.rings)], ", ") * ")"
wkt_body(g::Union{MultiPoint,MultiLineString,MultiPolygon}) = "(" * join([wkt_body(x) for x in g.geoms], ", ") * ")"
wkt_body(g::GeometryCollection) = "(" * join([wkt(x) for x in g.geoms], ", ") * ")"
"Well-known text: `POINT(1 2)`, `POINT EMPTY`."
# (3D: "POINT Z (1 2 3)", as GEOS writes it; measured: "POINT M (1 2 4)", "POINT ZM (1 2 3 4)")
wkt_dims(g) = hasz(g) ? (hasm(g) ? " ZM " : " Z ") : hasm(g) ? " M " : ""
wkt(g::Geometry) = geom_type(g) * (isempty(g) ? rstrip(wkt_dims(g)) * " EMPTY" : wkt_dims(g) * wkt_body(g))
"Extended WKT with the SRID: `SRID=4326;POINT(1 2)`."
ewkt(g::Geometry) = "SRID=$(g.srid);" * wkt(g)

const WKT_TYPE_NAMES = ("POINT", "LINESTRING", "LINEARRING", "POLYGON", "MULTIPOINT", "MULTILINESTRING", "MULTIPOLYGON",
                        "GEOMETRYCOLLECTION", "CIRCULARSTRING", "COMPOUNDCURVE", "CURVEPOLYGON", "MULTICURVE", "MULTISURFACE")
"Parse WKT or EWKT (`SRID=4326;POINT(1 2)`)."
function parse_wkt(s::AbstractString; srid::Integer = 4326, max_geom_collections::Integer = MAX_GEOM_COLLECTIONS)
    s = strip(s)
    m = match(r"^SRID=(-?[0-9]+);(.*)$"is, s)
    m === nothing || (srid = parse(Int, m[1]); s = strip(m[2]))
    toks = [t.match for t in eachmatch(r"[A-Za-z]+|\(|\)|,|[-+0-9.eE]+", s)]
    i = Ref(1)
    peek() = i[] <= length(toks) ? toks[i[]] : ""
    next() = (t = peek(); i[] += 1; t)
    expect(t) = next() == t || throw(ArgumentError("invalid WKT near '$(join(toks[max(1, i[]-1):end], " "))'"))
    # a point's numbers: x y, then z unless the type says M only (POINT M), then m; four numbers are x y z m
    mflag = Ref(false)
    function pt()
        x = parse(Float64, next()); y = parse(Float64, next())
        extra = Float64[]
        while occursin(r"^[-+0-9.]", peek()); push!(extra, parse(Float64, next())); end
        length(extra) > 2 && throw(ArgumentError("invalid WKT: a point has 2 to 4 coordinates"))
        mflag[] && length(extra) == 1 ? (x, y, nothing, extra[1]) :
            (x, y, isempty(extra) ? nothing : extra[1], length(extra) == 2 ? extra[2] : nothing)
    end
    function ptsdim(ps, k, what)
        vs = [p[k] for p in ps]
        all(v -> v === nothing, vs) ? nothing : any(v -> v === nothing, vs) ?
            throw(ArgumentError("invalid WKT: a geometry's points must all have $what or none")) : Float64[v for v in vs]
    end
    coords() = (expect("("); cs = Any[pt()]; while peek() == ","; next(); push!(cs, pt()); end; expect(")");
                (Coord[(p[1], p[2]) for p in cs], ptsdim(cs, 3, "a Z"), ptsdim(cs, 4, "an M")))
    rings() = (expect("("); rs = [coords()]; while peek() == ","; next(); push!(rs, coords()); end; expect(")"); rs)
    line(c) = LineString(c[1], c[2], c[3], srid)
    ringsdim(rs, k) = all(r -> r[k] === nothing, rs) ? nothing : any(r -> r[k] === nothing, rs) ?
        throw(ArgumentError("invalid WKT: a polygon's rings must all have the same dimensions")) : Vector{Float64}[r[k] for r in rs]
    poly(rs) = Polygon([r[1] for r in rs], ringsdim(rs, 2), ringsdim(rs, 3), srid)
    depth = Ref(0)
    function geom()
        typ = uppercase(next())
        mflag[] = false
        dims = ""
        # (#405) PostGIS's EWKT writes a measured geometry's type with the M on it: POINTM(1 2 3), as ST_AsEWKT gives it
        if endswith(typ, "M") && typ[1:end-1] in WKT_TYPE_NAMES
            typ = typ[1:end-1]; dims = "M"; mflag[] = true
        end
        typ == "LINEARRING" && (typ = "LINESTRING")       # (Juango has no LinearRing: a ring is a closed LineString, as GDAL reads it)
        while uppercase(peek()) in ("Z", "M", "ZM"); dims = uppercase(next()); mflag[] = dims == "M"; end
        if uppercase(peek()) == "EMPTY"
            next()
            # (an empty geometry keeps its dimensions, as GEOS's: POINT Z EMPTY isn't POINT EMPTY)
            ez, em = occursin('Z', dims), occursin('M', dims)
            typ == "POINT" && return Point(NaN, NaN, ez ? NaN : nothing, em ? NaN : nothing, srid)
            typ == "LINESTRING" && return LineString(Coord[], ez ? Float64[] : nothing, em ? Float64[] : nothing, srid)
            typ == "POLYGON" && return Polygon(Vector{Coord}[], ez ? Vector{Float64}[] : nothing, em ? Vector{Float64}[] : nothing, srid)
            typ == "CIRCULARSTRING" && return CircularString(Coord[], ez ? Float64[] : nothing, em ? Float64[] : nothing, srid)
            typ == "COMPOUNDCURVE" && return CompoundCurve(Geometry[], srid)
            typ == "CURVEPOLYGON" && return CurvePolygon(Geometry[], srid)
            typ == "MULTICURVE" && return MultiCurve(Geometry[], srid)
            typ == "MULTISURFACE" && return MultiSurface(Geometry[], srid)
            typ == "MULTIPOINT" && return MultiPoint(Point[], srid)
            typ == "MULTILINESTRING" && return MultiLineString(LineString[], srid)
            typ == "MULTIPOLYGON" && return MultiPolygon(Polygon[], srid)
            typ == "GEOMETRYCOLLECTION" && return GeometryCollection(Geometry[], srid)
        end
        typ == "POINT" && (c = (expect("("); p = pt(); expect(")"); p); return Point(c[1], c[2], c[3], c[4], srid))
        typ == "LINESTRING" && return line(coords())
        typ == "CIRCULARSTRING" && (c = coords(); return CircularString(c[1], c[2], c[3], srid))
        if typ in ("COMPOUNDCURVE", "CURVEPOLYGON", "MULTICURVE", "MULTISURFACE")
            # members: bare "(...)" plain lines (polygons in a MULTISURFACE), else typed curves
            kinds = typ == "COMPOUNDCURVE" ? ("CIRCULARSTRING",) : typ == "MULTISURFACE" ? ("CURVEPOLYGON", "POLYGON") :
                    ("CIRCULARSTRING", "COMPOUNDCURVE", "LINESTRING")      # (the members a curve container may have, as GEOS's)
            member = () -> peek() == "(" ? (typ == "MULTISURFACE" ? poly(rings()) : line(coords())) :
                           uppercase(peek()) in kinds ? (saved = mflag[]; g = geom(); mflag[] = saved; g) :
                           throw(ArgumentError("invalid WKT: $(uppercase(peek())) can't be in a $typ"))
            expect("(")
            gs = Geometry[member()]
            while peek() == ","; next(); push!(gs, member()); end
            expect(")")
            T = typ == "COMPOUNDCURVE" ? CompoundCurve : typ == "CURVEPOLYGON" ? CurvePolygon : typ == "MULTICURVE" ? MultiCurve : MultiSurface
            return T(gs, srid)
        end
        typ == "POLYGON" && return poly(rings())
        if typ == "MULTIPOINT"
            expect("(")
            ps = Point[]
            while true
                if peek() == "("; next(); c = pt(); expect(")") else c = pt() end
                push!(ps, Point(c[1], c[2], c[3], c[4], srid))
                peek() == "," ? next() : break
            end
            expect(")")
            return MultiPoint(ps, srid)
        end
        typ == "MULTILINESTRING" && return MultiLineString([line(r) for r in rings()], srid)
        if typ == "MULTIPOLYGON"
            expect("(")
            ps = [poly(rings())]
            while peek() == ","; next(); push!(ps, poly(rings())); end
            expect(")")
            return MultiPolygon(ps, srid)
        end
        if typ == "GEOMETRYCOLLECTION"
            (depth[] += 1) > max_geom_collections && throw(ArgumentError("WKT contains too many possible GeometryCollections."))
            expect("(")
            gs = Geometry[geom()]
            while peek() == ","; next(); push!(gs, geom()); end
            expect(")")
            depth[] -= 1
            return GeometryCollection(gs, srid)
        end
        throw(ArgumentError("unsupported geometry type '$typ'"))
    end
    geom()
end

# --- WKB (what PostGIS returns, as hex EWKB) -----------------------------------------------------------

"Parse (E)WKB, given as bytes or a hex string; at most `max_geom_collections` GeometryCollections nested (Django's guard)."
parse_wkb(hex::AbstractString; srid::Integer = 4326, max_geom_collections::Integer = MAX_GEOM_COLLECTIONS) =
    parse_wkb(hex2bytes(hex); srid = srid, max_geom_collections = max_geom_collections)
function parse_wkb(bytes::AbstractVector{UInt8}; srid::Integer = 4326, max_geom_collections::Integer = MAX_GEOM_COLLECTIONS)
    io = IOBuffer(bytes)
    read_geom(io, Int(srid), Int(max_geom_collections))
end
# the kinds a WKB container's members may be (as GEOS's reader and Django's guard): no endless MultiPoint in MultiPoint
const WKB_CHILD_TYPES = Dict(4 => (1,), 5 => (2,), 6 => (3,), 9 => (2, 8), 10 => (2, 8, 9), 11 => (2, 8, 9), 12 => (3, 10))
function read_geom(io, srid, maxgc = MAX_GEOM_COLLECTIONS, allowed = nothing)
    le = read(io, UInt8) == 1
    rd(T) = (v = read(io, T); le ? ltoh(v) : ntoh(v))
    t = rd(UInt32)
    hasz = t & 0x80000000 != 0 || (t % 1000) != t && (t ÷ 1000) in (1, 3)
    hasm = t & 0x40000000 != 0 || (t ÷ 1000) in (2, 3)
    t & 0x20000000 != 0 && (srid = Int(rd(UInt32)))
    base = Int((t & 0x0fffffff) % 1000)
    allowed === nothing || base in allowed || throw(ArgumentError("invalid WKB: a geometry of type $base can't be in this container"))
    pt() = (x = rd(Float64); y = rd(Float64); z = hasz ? rd(Float64) : nothing; m = hasm ? rd(Float64) : nothing; (x, y, z, m))
    # (a count no larger than the bytes left could hold: a short input can't ask for billions of points)
    cnt(minsize) = (n = Int(rd(UInt32)); n * minsize <= bytesavailable(io) || throw(ArgumentError("invalid WKB: a count of $n is more than the input holds")); n)
    pts() = (ps = [pt() for _ in 1:cnt(16)]; (Coord[(p[1], p[2]) for p in ps], hasz ? Float64[p[3] for p in ps] : nothing, hasm ? Float64[p[4] for p in ps] : nothing))
    base == 1 && (c = pt(); return Point(c[1], c[2], c[3], c[4], srid))
    base == 2 && (c = pts(); return LineString(c[1], c[2], c[3], srid))
    base == 3 && (rs = [pts() for _ in 1:cnt(4)]; return Polygon([r[1] for r in rs], hasz ? Vector{Float64}[r[2] for r in rs] : nothing,
                                                                     hasm ? Vector{Float64}[r[3] for r in rs] : nothing, srid))
    base == 8 && (c = pts(); return CircularString(c[1], c[2], c[3], srid))
    base in (4, 5, 6, 7, 9, 10, 11, 12) || throw(ArgumentError("unsupported WKB geometry type $base"))
    base == 7 && maxgc < 1 && throw(ArgumentError("WKB contains too many possible GeometryCollections."))
    parts = [read_geom(io, srid, base == 7 ? maxgc - 1 : maxgc, get(WKB_CHILD_TYPES, base, nothing)) for _ in 1:cnt(5)]
    base == 9 && return CompoundCurve(Geometry[with_srid(p, srid) for p in parts], srid)
    base == 10 && return CurvePolygon(Geometry[with_srid(p, srid) for p in parts], srid)
    base == 11 && return MultiCurve(Geometry[with_srid(p, srid) for p in parts], srid)
    base == 12 && return MultiSurface(Geometry[with_srid(p, srid) for p in parts], srid)
    base == 7 && return GeometryCollection(Geometry[with_srid(p, srid) for p in parts], srid)
    base == 4 && return MultiPoint(Point[with_srid(p, srid) for p in parts], srid)
    base == 5 && return MultiLineString(LineString[with_srid(p, srid) for p in parts], srid)
    MultiPolygon(Polygon[with_srid(p, srid) for p in parts], srid)
end

# --- writing WKB (Django's geom.wkb, .hex, .ewkb, .hexewkb) --------------------------------------------------

wkb_type(::Point) = 1
wkb_type(::LineString) = 2
wkb_type(::Polygon) = 3
wkb_type(::MultiPoint) = 4
wkb_type(::MultiLineString) = 5
wkb_type(::MultiPolygon) = 6
wkb_type(::GeometryCollection) = 7
wkb_type(::CircularString) = 8
wkb_type(::CompoundCurve) = 9
wkb_type(::CurvePolygon) = 10
wkb_type(::MultiCurve) = 11
wkb_type(::MultiSurface) = 12
function write_wkb(io, g::Geometry, with_srid::Bool)
    write(io, 0x01)                                               # little-endian (NDR)
    write(io, htol(UInt32(wkb_type(g)) | (with_srid ? 0x20000000 : 0x00000000) | (hasz(g) ? 0x80000000 : 0x00000000) |
                   (hasm(g) ? 0x40000000 : 0x00000000)))   # (GEOS's 3D and M flags)
    with_srid && write(io, htol(UInt32(g.srid)))
    write_wkb_body(io, g)
end
function wkb_pts(io, cs, zs = nothing, ms = nothing)
    write(io, htol(UInt32(length(cs))))
    for (i, c) in enumerate(cs)
        write(io, htol(c[1])); write(io, htol(c[2]))
        zs === nothing || write(io, htol(zs[i]))
        ms === nothing || write(io, htol(ms[i]))
    end
end
write_wkb_body(io, g::Point) = (write(io, htol(g.x)); write(io, htol(g.y)); g.z === nothing || write(io, htol(g.z)); g.m === nothing || write(io, htol(g.m)))
write_wkb_body(io, g::Union{LineString,CircularString}) = wkb_pts(io, g.coords, g.z, g.m)
write_wkb_body(io, g::Polygon) = (write(io, htol(UInt32(length(g.rings))));
    foreach(i -> wkb_pts(io, g.rings[i], g.z === nothing ? nothing : g.z[i], g.m === nothing ? nothing : g.m[i]), eachindex(g.rings)))
write_wkb_body(io, g::GeomParts) =
    (write(io, htol(UInt32(length(g.geoms)))); foreach(x -> write_wkb(io, x, false), g.geoms))
"Well-known binary (little-endian, no SRID): Django's `geom.wkb`."
wkb(g::Geometry) = (io = IOBuffer(); write_wkb(io, g, false); take!(io))
"Extended WKB, with the SRID (PostGIS's): Django's `geom.ewkb`."
ewkb(g::Geometry) = (io = IOBuffer(); write_wkb(io, g, true); take!(io))
"WKB as upper-case hex: Django's `geom.hex`."
hexwkb(g::Geometry) = uppercase(bytes2hex(wkb(g)))
"EWKB as upper-case hex (PostGIS's ST_AsHEXEWKB): Django's `geom.hexewkb`."
hexewkb(g::Geometry) = uppercase(bytes2hex(ewkb(g)))
"A geometry from WKT, EWKT, (E)WKB hex or GeoJSON text (Django's `fromstr` / `GEOSGeometry(text)`)."
function parse_geometry(s::AbstractString; srid::Integer = 4326)
    t = strip(s)
    isempty(t) && throw(ArgumentError("String input unrecognized as WKT EWKT, and HEXEWKB."))
    startswith(t, "{") && return from_geojson(t)
    occursin(r"^[0-9A-Fa-f]+$", t) && return (try parse_wkb(t; srid = srid) catch; throw(ArgumentError("Invalid WKB input.")) end)
    try
        parse_wkt(t; srid = srid)
    catch
        throw(ArgumentError("String input unrecognized as WKT EWKT, and HEXEWKB."))
    end
end

# --- GeoJSON ---------------------------------------------------------------------------------------------

gj(cs::Vector{Coord}, zs = nothing) = zs === nothing ? [[c[1], c[2]] for c in cs] : [[c[1], c[2], z] for (c, z) in zip(cs, zs)]
gjp(p::Point) = p.z === nothing ? [p.x, p.y] : [p.x, p.y, p.z]
gjr(p::Polygon) = [gj(r, p.z === nothing ? nothing : p.z[i]) for (i, r) in enumerate(p.rings)]
"GeoJSON geometry object (a `Dict`); a 3D geometry's positions have three coordinates."
geojson(g::Point) = Dict{String,Any}("type" => "Point", "coordinates" => gjp(g))
geojson(g::LineString) = Dict{String,Any}("type" => "LineString", "coordinates" => gj(g.coords, g.z))
geojson(g::Polygon) = Dict{String,Any}("type" => "Polygon", "coordinates" => gjr(g))
geojson(g::MultiPoint) = Dict{String,Any}("type" => "MultiPoint", "coordinates" => [gjp(p) for p in g.geoms])
geojson(g::MultiLineString) = Dict{String,Any}("type" => "MultiLineString", "coordinates" => [gj(l.coords, l.z) for l in g.geoms])
geojson(g::MultiPolygon) = Dict{String,Any}("type" => "MultiPolygon", "coordinates" => [gjr(p) for p in g.geoms])
geojson(g::GeometryCollection) = Dict{String,Any}("type" => "GeometryCollection", "geometries" => [geojson(x) for x in g.geoms])

"Read a GeoJSON geometry (`Dict` or JSON text). GeoJSON is always SRID 4326."
function from_geojson(d; max_geom_collections::Integer = MAX_GEOM_COLLECTIONS)
    d isa AbstractString && (d = JSON.parse(strip(d)); geojson_check_crs(d))   # (text from outside: no external CRS)
    srid = geojson_srid(d)
    if d["type"] == "GeometryCollection"
        max_geom_collections < 1 && throw(ArgumentError("GeoJSON contains too many possible GeometryCollections."))
        return GeometryCollection(Geometry[from_geojson(x; max_geom_collections = max_geom_collections - 1) for x in d["geometries"]]; srid = srid)
    end
    t, c = d["type"], d["coordinates"]
    t == "Point" && return Point(c; srid = srid)
    t == "LineString" && return LineString(c; srid = srid)
    t == "Polygon" && return Polygon(c; srid = srid)
    t == "MultiPoint" && return MultiPoint([Point(p; srid = srid) for p in c]; srid = srid)
    t == "MultiLineString" && return MultiLineString([LineString(l; srid = srid) for l in c]; srid = srid)
    t == "MultiPolygon" && return MultiPolygon([Polygon(p; srid = srid) for p in c]; srid = srid)
    throw(ArgumentError("unsupported GeoJSON type '$t'"))
end
"A GeoJSON object's SRID: a named CRS's EPSG code (`urn:ogc:def:crs:EPSG::4322`, `EPSG:4322`), else 4326."
function geojson_srid(d)
    crs = get(d, "crs", nothing)
    crs isa AbstractDict && get(crs, "type", "") == "name" || return 4326
    m = match(r"EPSG:+([0-9]+)$", string(get(get(crs, "properties", Dict()), "name", "")))
    m === nothing ? 4326 : parse(Int, m[1])
end

"""
    geojson(qs; geometry=:location, properties=nothing) -> Dict

A GeoJSON FeatureCollection of a queryset. `properties` are field names (default: all
non-geometry fields); each feature's `id` is the object's id.
"""
Base.@nospecializeinfer function geojson(@nospecialize(qs::QuerySet); geometry::Symbol, properties = nothing)
    T = model_of(qs)
    props = properties === nothing ? [f.name for f in all_fields(T) if f.kind !== :geometry] : Symbol.(properties)
    feats = Any[]
    for o in qs
        g = getproperty(o, geometry)
        push!(feats, Dict{String,Any}("type" => "Feature", "id" => json_scalar(o.id),
                                      "geometry" => g === nothing ? nothing : geojson(g),
                                      "properties" => Dict{String,Any}(string(p) => json_scalar(getproperty(o, p) isa Model ? getproperty(o, p).id : getproperty(o, p)) for p in props)))
    end
    Dict{String,Any}("type" => "FeatureCollection", "features" => feats)
end

# --- distances -------------------------------------------------------------------------------------------

# D and A are Django's measure objects (django.contrib.gis.measure.Distance and Area: Juango's Distance and Area
# are the database functions): a length or an area in one of many units, kept in metres (square metres), that
# remembers the unit it was given in: `D(km = 5).mi`, `D(mi = 2) + D(km = 1)`, `D(m = 3) * D(m = 4) == A(sq_m = 12)`.

const DISTANCE_UNITS = Dict{String,Float64}(
    "chain" => 20.1168, "chain_benoit" => 20.116782, "chain_sears" => 20.1167645,
    "british_chain_benoit" => 20.1167824944, "british_chain_sears" => 20.1167651216,
    "british_chain_sears_truncated" => 20.116756, "cm" => 0.01, "british_ft" => 0.304799471539,
    "british_yd" => 0.914398414616, "clarke_ft" => 0.3047972654, "clarke_link" => 0.201166195164,
    "fathom" => 1.8288, "ft" => 0.3048, "furlong" => 201.168, "german_m" => 1.0000135965,
    "gold_coast_ft" => 0.304799710181508, "indian_yd" => 0.914398530744, "inch" => 0.0254, "km" => 1000.0,
    "link" => 0.201168, "link_benoit" => 0.20116782, "link_sears" => 0.20116765, "m" => 1.0, "mi" => 1609.344,
    "mm" => 0.001, "nm" => 1852.0, "nm_uk" => 1853.184, "rod" => 5.0292, "sears_yd" => 0.91439841,
    "survey_ft" => 0.304800609601, "um" => 0.000001, "yd" => 0.9144)
# the names of units in spatial reference systems' WKT
const DISTANCE_ALIAS = Dict{String,String}(
    "centimeter" => "cm", "foot" => "ft", "inches" => "inch", "kilometer" => "km", "kilometre" => "km",
    "meter" => "m", "metre" => "m", "micrometer" => "um", "micrometre" => "um", "millimeter" => "mm",
    "millimetre" => "mm", "mile" => "mi", "yard" => "yd", "British chain (Benoit 1895 B)" => "british_chain_benoit",
    "British chain (Sears 1922)" => "british_chain_sears", "British chain (Sears 1922 truncated)" => "british_chain_sears_truncated",
    "British foot (Sears 1922)" => "british_ft", "British foot" => "british_ft", "British yard (Sears 1922)" => "british_yd",
    "British yard" => "british_yd", "Clarke's Foot" => "clarke_ft", "Clarke's link" => "clarke_link",
    "Chain (Benoit)" => "chain_benoit", "Chain (Sears)" => "chain_sears", "Foot (International)" => "ft",
    "Furrow Long" => "furlong", "German legal metre" => "german_m", "Gold Coast foot" => "gold_coast_ft",
    "Indian yard" => "indian_yd", "Link (Benoit)" => "link_benoit", "Link (Sears)" => "link_sears",
    "Nautical Mile" => "nm", "Nautical Mile (UK)" => "nm_uk", "US survey foot" => "survey_ft", "U.S. Foot" => "survey_ft",
    "Yard (Indian)" => "indian_yd", "Yard (Sears)" => "sears_yd")
const AREA_UNITS = merge(Dict{String,Float64}("sq_" * k => v^2 for (k, v) in DISTANCE_UNITS), Dict("ha" => 10000.0))
const AREA_ALIAS = merge(Dict{String,String}(k => "sq_" * v for (k, v) in DISTANCE_ALIAS), Dict("hectare" => "ha"))

abstract type Measure end
"A distance: `D(km = 5)`, `D(m = 300)`, `D(mi = 2)`, `D(survey_ft = 10)`; `d.km`, `d.mi` in other units (Django's D)."
struct D <: Measure
    m::Float64                 # the length in metres
    unit::String               # the unit it shows in
end
"An area: `A(sq_km = 5)`, `A(ha = 2)`, `A(sq_mi = 1)`; `a.sq_m`, `a.ha` in other units (Django's A)."
struct A <: Measure
    sq_m::Float64
    unit::String
end
measure_units(::Type{D}) = DISTANCE_UNITS
measure_units(::Type{A}) = AREA_UNITS
measure_alias(::Type{D}) = DISTANCE_ALIAS
measure_alias(::Type{A}) = AREA_ALIAS
standard_unit(::Type{D}) = "m"
standard_unit(::Type{A}) = "sq_m"
standard(x::Measure) = getfield(x, 1)

"""
    unit_attname(D, unit) -> String

The unit's name as `D` knows it (Django's `unit_attname`): `"metre"` → `"m"`, `"Nautical Mile"` → `"nm"`.
"""
function unit_attname(::Type{T}, unit::AbstractString) where {T<:Measure}
    units, lower = measure_units(T), lowercase(unit)
    haskey(units, unit) && return String(unit)
    haskey(units, lower) && return lower
    for (k, v) in measure_alias(T)
        lowercase(k) == lower && return v
    end
    throw(ArgumentError("Unknown unit type: $unit"))
end
# the amount and unit of keyword arguments (Django's default_units): exact names, then aliases, then either ignoring case
function measure_value(::Type{T}, kw) where {T<:Measure}
    val, unit = 0.0, standard_unit(T)
    units, alias = measure_units(T), measure_alias(T)
    for (k, v) in kw
        k = string(k)
        u = haskey(units, k) ? k : haskey(alias, k) ? alias[k] : unit_attname(T, k)
        val += units[u] * Float64(v)
        unit = u
    end
    val, unit
end
function (::Type{T})(; default_unit = nothing, kw...) where {T<:Measure}
    v, u = measure_value(T, kw)
    T(v, default_unit isa AbstractString ? String(default_unit) : u)
end
D(m::Real) = D(Float64(m), "m")
A(sq_m::Real) = A(Float64(sq_m), "sq_m")

function Base.getproperty(x::T, name::Symbol) where {T<:Measure}
    name in fieldnames(T) && return getfield(x, name)
    name === :standard && return standard(x)
    units = measure_units(T)
    haskey(units, string(name)) || throw(ArgumentError("Unknown unit type: $name"))
    standard(x) / units[string(name)]
end
Base.propertynames(x::T) where {T<:Measure} = (fieldnames(T)..., Symbol.(keys(measure_units(T)))...)
# `D(m=100.0)` as code, "100.0 m" as text (Django's repr and str)
Base.show(io::IO, x::T) where {T<:Measure} = print(io, nameof(T), "(", x.unit, "=", getproperty(x, Symbol(x.unit)), ")")
Base.print(io::IO, x::Measure) = print(io, getproperty(x, Symbol(x.unit)), " ", x.unit)
Base.:(==)(a::T, b::T) where {T<:Measure} = standard(a) == standard(b)
Base.hash(x::Measure, h::UInt) = hash(standard(x), hash(typeof(x), h))
Base.isless(a::T, b::T) where {T<:Measure} = standard(a) < standard(b)
Base.:+(a::T, b::T) where {T<:Measure} = T(standard(a) + standard(b), a.unit)
Base.:-(a::T, b::T) where {T<:Measure} = T(standard(a) - standard(b), a.unit)
Base.:-(a::T) where {T<:Measure} = T(-standard(a), a.unit)
Base.:*(a::T, n::Real) where {T<:Measure} = T(standard(a) * n, a.unit)
Base.:*(n::Real, a::Measure) = a * n
Base.:*(a::D, b::D) = A(a.m * b.m, "sq_" * a.unit)             # a distance times a distance is an area
Base.:/(a::T, n::Real) where {T<:Measure} = T(standard(a) / n, a.unit)
Base.:/(a::D, b::D) = a.m / b.m                                # (a ratio)
Base.:/(::A, ::A) = throw(ArgumentError("A must be divided by a number"))
Base.:*(::A, ::A) = throw(ArgumentError("A must be multiplied with a number"))
Base.iszero(x::Measure) = iszero(standard(x))
Base.:+(::T, ::Any) where {T<:Measure} = throw(ArgumentError("$(nameof(T)) must be added with $(nameof(T))"))
Base.:-(::T, ::Any) where {T<:Measure} = throw(ArgumentError("$(nameof(T)) must be subtracted from $(nameof(T))"))
Base.:+(::Real, ::T) where {T<:Measure} = throw(ArgumentError("$(nameof(T)) must be added with $(nameof(T))"))
Base.:-(::Real, ::T) where {T<:Measure} = throw(ArgumentError("$(nameof(T)) must be subtracted from $(nameof(T))"))
# A measure isn't a number (#306): compared with one, which unit would the number be in? Say so, loudly.
measure_number_error(::Type{T}, n) where {T<:Measure} =
    throw(ArgumentError("a $(nameof(T)) compares only with a $(nameof(T)): write $(nameof(T))($(standard_unit(T)) = $n), " *
                        "or compare a number in a unit, x.$(standard_unit(T))"))
Base.isless(::T, n::Real) where {T<:Measure} = measure_number_error(T, n)
Base.isless(n::Real, ::T) where {T<:Measure} = measure_number_error(T, n)
Base.:(==)(::T, n::Number) where {T<:Measure} = measure_number_error(T, n)
Base.:(==)(n::Number, ::T) where {T<:Measure} = measure_number_error(T, n)
Base.isapprox(a::T, b::T; kw...) where {T<:Measure} = isapprox(standard(a), standard(b); kw...)
# in JSON (JsonResponse, values() of an annotation): a number in its standard unit, metres or square metres
JSON.lower(x::Measure) = standard(x)

meters(d::D) = d.m
"""
The name of the distance unit `factor` metres long (an SRID's unit: `"m"`, `"survey_ft"`, `"ft"`), as D knows it;
`"m"` when it isn't one.
"""
function distance_unit_name(factor::Real)
    isapprox(factor, 1.0; rtol = 1e-9) && return "m"
    names = sort!([k for (k, v) in DISTANCE_UNITS if isapprox(v, factor; rtol = 1e-9)]; by = k -> (length(k), k))
    isempty(names) ? "m" : names[1]
end
"A measurement's SQL in metres (`power` 2: square metres), from an SRID's units `factor` metres long."
measure_scale_sql(sql, factor, power = 1) = factor == 1 ? sql : "($sql * $(geo_literal(Float64(factor)^power)))"
# a measure as a query parameter: its standard unit (`filter(qs; area__lt = A(sq_km = 5))` against square metres)
adapt_param(::DatabaseBackend, x::Measure) = standard(x)
meters(x::Real) = Float64(x)

# --- fields ------------------------------------------------------------------------------------------------

"""
    GeometryField(; srid=4326, geom_type=:GEOMETRY, dim=2, geography=false, spatial_index=true, kw...)

A PostGIS geometry column (`geometry(POINT, 4326)`; `geography=true` for `geography`; `dim=3` for Z coordinates,
`geometry(POINTZ, 4326)`, as Django's). A GiST index is created unless `spatial_index=false`. Needs PostgreSQL
with PostGIS.
"""
function GeometryField(; srid = 4326, geom_type = :GEOMETRY, dim::Integer = 2, geography = false, spatial_index = true,
                       max_geom_collections::Union{Nothing,Integer} = nothing, kw...)
    dim in (2, 3) || throw(ArgumentError("dim must be 2 or 3, not $dim"))
    t = uppercase(string(geom_type))
    f = Field(:geometry; db_index = spatial_index, kw...)
    spec = (Symbol(t, dim == 3 && !endswith(t, "Z") ? "Z" : ""), Int(srid), geography)
    # (a form's limit on nested GeometryCollections, Django's max_geom_collections, kept only when given)
    f.related = max_geom_collections === nothing ? spec : (spec..., Int(max_geom_collections))
    f
end
"A geometry field's dimension: 3 when its type ends in Z (`PointField(dim = 3)`: POINTZ), else 2."
geo_dim(f::Field) = endswith(string(geo_spec(f)[1]), "Z") ? 3 : 2
"The geometry type without its Z (POINTZ's POINT)."
geo_base_type(t) = (s = string(t); endswith(s, "Z") ? s[1:end-1] : s)
PointField(; kw...) = GeometryField(; geom_type = :POINT, kw...)
LineStringField(; kw...) = GeometryField(; geom_type = :LINESTRING, kw...)
PolygonField(; kw...) = GeometryField(; geom_type = :POLYGON, kw...)
MultiPointField(; kw...) = GeometryField(; geom_type = :MULTIPOINT, kw...)
MultiLineStringField(; kw...) = GeometryField(; geom_type = :MULTILINESTRING, kw...)
MultiPolygonField(; kw...) = GeometryField(; geom_type = :MULTIPOLYGON, kw...)
GeometryCollectionField(; kw...) = GeometryField(; geom_type = :GEOMETRYCOLLECTION, kw...)

geo_spec(f::Field) = (r = f.related::Tuple; (r[1]::Symbol, r[2]::Int, r[3]::Bool))
"How many GeometryCollections a geometry field's form input may nest (Django's `max_geom_collections`, default 198)."
geo_max_collections(f::Field) = (r = f.related::Tuple; length(r) >= 4 ? r[4]::Int : MAX_GEOM_COLLECTIONS)
function geo_of(f::Field)
    t, s, g = geo_spec(f)
    Symbol(t, ":", s, g ? ":geog" : "")
end
function geo_parse_of(of::Symbol)
    parts = split(string(of), ":")
    (parts[1], parse(Int, parts[2]), length(parts) > 2)
end

"Column type of a geometry column (`of` is `TYPE:SRID[:geog]`)."
geometry_column_type(::DatabaseBackend, of) =
    throw(ImproperlyConfigured("GIS fields need PostgreSQL with PostGIS (the current database is $(vendor(backend())))"))
function geometry_column_type(::PostgresBackend, of)
    t, s, geog = geo_parse_of(of)
    "$(geog ? "geography" : "geometry")($t, $s)"
end

decode_geometry(v::Geometry; srid = 4326) = v
"A geometry from the database or a fixture: (E)WKB hex or (E)WKT, in `srid` unless it says (a field's SRID)."
decode_geometry(v::AbstractString; srid = 4326) = occursin(r"^[0-9A-Fa-f]+$", v) ? parse_wkb(v; srid = srid) : parse_wkt(v; srid = srid)
encode_geometry(g::Geometry) = ewkt(g)

"A geometry parameter in the field's SRID, as SQL."
function geom_param(f::Field, g::Geometry)
    _, srid, _ = geo_spec(f)
    g.srid == srid ? ("ST_GeomFromEWKT(?)", Any[ewkt(g)]) : ("ST_Transform(ST_GeomFromEWKT(?), $srid)", Any[ewkt(g)])
end
geometry_placeholder(f::Field, v) =
    v isa Geometry && v.srid != geo_spec(f)[2] && v.srid != 0 ? "ST_Transform(ST_GeomFromEWKT(?), $(geo_spec(f)[2]))" : "?"
"""
Whether an SRID is geodetic (longitude/latitude, as 4326 and 4269), and the metres in one of its units (a projected
SRID's: 1 for metres, 0.3048006 for US survey feet), from PostGIS's spatial_ref_sys; remembered.
"""
function srid_info(srid::Integer)
    srid == 4326 && return (true, 1.0)
    srid <= 0 && return (false, 1.0)
    lock(SRID_LOCK) do
        get!(SRID_INFO, Int(srid)) do
            rows = backend() isa PostgresBackend ?
                collect(execute("SELECT proj4text FROM spatial_ref_sys WHERE srid = ?", Any[Int(srid)])) : []
            p = isempty(rows) || rows[1][:proj4text] === nothing ? "" : string(rows[1][:proj4text])
            m = match(r"\+to_meter=([0-9.eE+-]+)", p)
            factor = m !== nothing ? parse(Float64, m[1]) : occursin("+units=us-ft", p) ? 1200 / 3937 :
                     occursin("+units=ft", p) ? 0.3048 : 1.0
            (occursin("+proj=longlat", p) || occursin("+proj=latlong", p), factor)
        end
    end
end
const SRID_INFO = Dict{Int,Tuple{Bool,Float64}}()
const SRID_LOCK = ReentrantLock()
srid_is_geodetic(srid) = srid_info(srid)[1]
"Whether a geometry field's distances and areas are on the earth (metres): a geography field, or a geodetic SRID."
is_geodetic(f::Field) = (s = geo_spec(f); s[3] || srid_is_geodetic(s[2]))
as_geom(f::Field, col) = geo_spec(f)[3] ? "CAST($col AS geometry)" : col

const SPATIAL_FUNCS = Dict("intersects" => "ST_Intersects", "within" => "ST_Within", "contains" => "ST_Contains",
                           "covers" => "ST_Covers", "coveredby" => "ST_CoveredBy", "disjoint" => "ST_Disjoint",
                           "touches" => "ST_Touches", "crosses" => "ST_Crosses", "overlaps" => "ST_Overlaps",
                           "equals" => "ST_Equals", "exact" => "ST_Equals", "contains_properly" => "ST_ContainsProperly")
const WGS84_SPHEROID = "'SPHEROID[\"WGS 84\",6378137,298.257223563]'"
# PostGIS's bounding box operators (Django's bbcontains, contained, left, strictly_above, ...) and ~= (same_as)
const BBOX_OPS = Dict("bbcontains" => "~", "bboverlaps" => "&&", "contained" => "@", "left" => "<<", "right" => ">>",
                      "overlaps_left" => "&<", "overlaps_right" => "&>", "overlaps_above" => "|&>", "overlaps_below" => "&<|",
                      "strictly_above" => "|>>", "strictly_below" => "<<|", "same_as" => "~=")

"""
The right-hand side of a spatial lookup as SQL: a geometry; WKT, EWKT or (E)WKB hex text (in the field's SRID unless
it says); or an expression (`F(:poly)`, a GIS function, a subquery).
"""
function geom_rhs(c::SQLCompiler, f::Field, lookup, value)
    if value isa AbstractString
        t = strip(value)
        value = try
            occursin(r"^[0-9A-Fa-f]+$", t) ? parse_wkb(t; srid = geo_spec(f)[2]) : parse_wkt(t; srid = geo_spec(f)[2])
        catch err
            err isa Union{ArgumentError,EOFError} || rethrow()
            throw(ArgumentError("Couldn't create spatial object from lookup value '$value'."))     # (Django's message)
        end
    end
    value isa Geometry && return geom_param(f, value)
    if value isa Union{F,OuterRef} && !geo_spec(f)[3]           # (another geometry field, maybe in another SRID)
        sql, ps = compile_expr(c, value)
        return "ST_Transform($sql, $(geo_spec(f)[2]))", ps
    end
    value isa Expression && return compile_expr(c, value)
    value isa QuerySet && return compile_expr(c, Subquery(value))     # (point__within = values(qs, :mpoly))
    throw(LookupError("spatial lookup '$lookup' needs a geometry, got $(typeof(value))"))
end

function spatial_lookup(c::SQLCompiler, f::Field, col, lookup, value)
    lookup == "exact" && value === nothing && return nothing          # (poly = nothing: IS NULL, as everywhere)
    # (geom__intersects = raster, geom__dwithin = (raster, 500): gis_raster.jl)
    (value isa Raster || value isa Tuple && !isempty(value) && value[1] isa Raster) &&
        return raster_lookup(c, f, col, lookup, value, nothing, false)
    if haskey(SPATIAL_FUNCS, lookup)
        g, ps = geom_rhs(c, f, lookup, value)
        return "$(SPATIAL_FUNCS[lookup])($(as_geom(f, col)), $g)", ps
    end
    if haskey(BBOX_OPS, lookup)
        g, ps = geom_rhs(c, f, lookup, value)
        return "$(as_geom(f, col)) $(BBOX_OPS[lookup]) $g", ps
    end
    # poly__relate = (geom, "T*T***FF*"): a DE-9IM intersection matrix pattern
    if lookup == "relate"
        (value isa Tuple && length(value) == 2) ||
            throw(ArgumentError("relate takes (geometry, pattern), e.g. (Point(1, 2), \"T*T***FF*\"), got $(repr(value))"))
        pat = value[2]
        (pat isa AbstractString && occursin(r"^[012TF*]{9}$"i, pat)) || throw(ArgumentError("Invalid intersection matrix pattern \"$pat\"."))
        value[1] isa Union{Geometry,Expression,AbstractString} ||
            throw(ArgumentError("relate takes a geometry first, got $(repr(value[1]))"))
        g, ps = geom_rhs(c, f, lookup, value[1])
        return "ST_Relate($(as_geom(f, col)), $g, ?)", vcat(ps, Any[String(pat)])
    end
    # point__isempty = true, poly__isvalid = false, geom__geom_type = "POINT" (Django's isempty, isvalid, geom_type)
    if lookup in ("isempty", "isvalid")
        value isa Bool || throw(LookupError("'$lookup' takes true or false"))
        sql = "ST_Is$(lookup == "isempty" ? "Empty" : "Valid")($(as_geom(f, col)))"
        return value ? sql : "NOT $sql", Any[]
    end
    lookup == "geom_type" && return "GeometryType($(as_geom(f, col))) = ?", Any[uppercase(string(value))]
    # (geometry, distance[, "spheroid"]): the distance a D, a number in the field's units (metres when it's geodetic),
    # or an expression (F(:radius) * 2); the geometry anything geom_rhs takes. dwithin on a geodetic geometry field
    # (not geography) takes a number or an expression in its units, degrees, as Django's; a D there is metres (#307)
    if lookup in ("distance_lt", "distance_lte", "distance_gt", "distance_gte", "dwithin")
        (value isa Tuple && length(value) in (2, 3, 4)) || throw(ArgumentError("2, 3, or 4-element tuple required for '$lookup' lookup."))
        length(value) == 4 && value[4] != "spheroid" &&
            throw(ArgumentError("For 4-element tuples the last argument must be the 'spheroid' directive."))
        spheroid = length(value) >= 3 && value[end] == "spheroid"
        g, ps = geom_rhs(c, f, lookup, value[1])
        _, srid, geog = geo_spec(f)
        geodetic = is_geodetic(f)
        d = value[2]
        dsql, dps = if d isa Expression
            compile_expr(c, d)
        elseif d isa D
            geo_literal(geodetic ? d.m : d.m / srid_info(srid)[2]), Any[]
        elseif d isa Real
            geo_literal(d), Any[]
        else
            throw(ArgumentError("'$lookup' takes a distance (D(km = 5), a number or an expression), got $(repr(d))"))
        end
        ps = vcat(ps, dps)
        if lookup == "dwithin"
            metres = geog || (geodetic && d isa D)
            return (metres ? "ST_DWithin(CAST($col AS geography), CAST($g AS geography), $dsql)" : "ST_DWithin($col, $g, $dsql)"), ps
        end
        op = Dict("distance_lt" => "<", "distance_lte" => "<=", "distance_gt" => ">", "distance_gte" => ">=")[lookup]
        lhs = geog ? "ST_Distance($col, CAST($g AS geography))" :
              geodetic ? (spheroid ? "ST_DistanceSpheroid($col, $g, $WGS84_SPHEROID)" : "ST_DistanceSphere($col, $g)") :
              "ST_Distance($col, $g)"
        return "$lhs $op $dsql", ps
    end
    nothing
end

# --- expressions --------------------------------------------------------------------------------------------

function geo_field(c::SQLCompiler, name)
    col, f = resolve_path(c, c.base, c.T, name)
    (f === nothing || f.kind !== :geometry) && throw(LookupError("'$name' is not a geometry field"))
    col, f
end
# --- GIS functions (Django's django.contrib.gis.db.models.functions) ------------------------------------------
#
#     annotate(objects(Country); c = Centroid(:mpoly), n = NumPoints(:mpoly), kml = AsKML(:mpoly))
#     annotate(objects(City); u = GeoUnion(:point, Point(-95.36, 29.76)))     # (Union is Julia's)
#
# The geometric arguments are geometry fields (a name), geometries and other GIS functions; the others go after
# them. Geometries in another SRID are transformed to the first geometric argument's (as Django's). Geometry
# results come back as geometries (with the SRID PostGIS gives them), the rest as numbers, text, booleans, bytes.

"""
    GeoFunc(name, func, geoms, params; output = :geometry, srid = nothing)

A PostGIS function `func` of the geometric arguments `geoms` (field names, geometries, GIS functions) and then
`params` (numbers, put in the SQL as literals; or expressions). `output`: `:geometry`, `:float`, `:int`, `:text`,
`:bool`, `:bytes`, `:distance` (a `D`), `:area` (an `A`). `srid`: the result's SRID when it isn't the first argument's (Transform's, FromWKT's).
"""
struct GeoFunc <: ConvertedExpression
    name::String
    func::String
    geoms::Vector{Any}
    params::Vector{Any}
    output::Symbol
    srid::Union{Nothing,Int}
end
function GeoFunc(name, func, geoms, params = Any[]; output::Symbol = :geometry, srid = nothing)
    gs = Any[g isa Symbol ? string(g) : g for g in geoms]
    for (i, g) in enumerate(gs)
        g isa Union{AbstractString,F,Geometry,Expression} ||
            throw(ArgumentError("$name function requires a geometric argument in position $i."))
    end
    GeoFunc(String(name), String(func), gs, Any[params...], output, srid === nothing ? nothing : Int(srid))
end
# (what the query compiler asks of an expression: an aggregate inside groups the query, as Centroid(Collect(...)))
contains_aggregate(e::GeoFunc) = any(contains_aggregate, e.geoms) || any(contains_aggregate, e.params)
contains_window(e::GeoFunc) = any(contains_window, e.geoms) || any(contains_window, e.params)
refs_columns(e::GeoFunc) = any(a -> a isa AbstractString || refs_columns(a), e.geoms) || any(refs_columns, e.params)
Base.:(==)(a::GeoFunc, b::GeoFunc) = all(getfield(a, f) == getfield(b, f) for f in fieldnames(GeoFunc))
Base.hash(e::GeoFunc, h::UInt) = hash((e.func, e.geoms, e.params, e.srid), h)

geo_numeric(name, x) = x isa Union{Real,Decimal} && !(x isa Bool) ? x :
    throw(ArgumentError("$name: the arguments must be numbers, got $(repr(x))"))
"A number as SQL (a literal: PostGIS's functions take float8 and integer arguments, which parameters don't type)."
geo_literal(x::Integer) = string(x)
geo_literal(x::Real) = isfinite(x) ? repr(Float64(x)) : throw(ArgumentError("not a finite number: $x"))
geo_literal(x::Decimal) = string(x)

"The SRID of a geometric argument (or nothing: unknown)."
function geo_arg_srid(c::SQLCompiler, e::GeoFunc, i, a)
    a isa Geometry && return a.srid
    if a isa Union{AbstractString,F}
        name = a isa F ? a.name : a
        _, f = resolve_path(c, c.base, c.T, name)
        (f === nothing || f.kind !== :geometry) &&
            throw(ArgumentError("$(e.name) function requires a GeometryField in position $i, got $(f === nothing ? "nothing" : xml_type(f))."))
        return geo_spec(f)[2]
    end
    a isa GeoFunc && return geo_result_srid(c, a)
    nothing
end
geo_result_srid(c::SQLCompiler, e::GeoFunc) = e.srid !== nothing ? e.srid : isempty(e.geoms) ? nothing : geo_arg_srid(c, e, 1, e.geoms[1])

"A geometric argument as SQL (a geometry, in SRID `srid` when that's given)."
function geo_arg_sql(c::SQLCompiler, e::GeoFunc, i, a, srid)
    s = geo_arg_srid(c, e, i, a)
    sql, ps = if a isa Geometry
        "ST_GeomFromEWKT(?)", Any[ewkt(a)]
    elseif a isa Union{AbstractString,F}
        col, f = geo_field(c, a isa F ? a.name : a)
        as_geom(f, col), Any[]
    else
        compile_expr(c, a)
    end
    (srid === nothing || s === nothing || s == srid) ? (sql, ps) : ("ST_Transform($sql, $srid)", ps)
end

function compile_expr(c::SQLCompiler, e::GeoFunc)
    backend() isa PostgresBackend || throw(ImproperlyConfigured("GIS functions need PostgreSQL with PostGIS"))
    srid = isempty(e.geoms) ? nothing : geo_arg_srid(c, e, 1, e.geoms[1])
    parts = [geo_arg_sql(c, e, i, a, srid) for (i, a) in enumerate(e.geoms)]
    for x in e.params
        push!(parts, x isa Expression ? compile_expr(c, x) : x isa SQLFragment ? (x.sql, Any[]) : (geo_literal(x), Any[]))
    end
    sqls, ps = first.(parts), reduce(vcat, last.(parts); init = Any[])
    e.func == "<->" && return "($(sqls[1]) <-> $(sqls[2]))", ps
    # measurements: in metres when the first argument is geodetic (Django's sphere or spheroid; a geography's
    # spheroid), else in its SRID's units
    if startswith(e.func, "ST_Distance") || e.func in ("ST_Area", "ST_Length", "ST_Perimeter")
        geodetic, geog = geo_arg_kind(c, e, e.geoms[1])
        if startswith(e.func, "ST_Distance")
            sph = e.func == "ST_Distance+spheroid" ? true : e.func == "ST_Distance-spheroid" ? false : nothing
            geog && return "ST_Distance(CAST($(sqls[1]) AS geography), CAST($(sqls[2]) AS geography)$(sph === false ? ", false" : ""))", ps
            geodetic && return (sph === true ? "ST_DistanceSpheroid($(sqls[1]), $(sqls[2]), $WGS84_SPHEROID)" :
                                "ST_DistanceSphere($(sqls[1]), $(sqls[2]))"), ps
            return measure_scale_sql("ST_Distance($(sqls[1]), $(sqls[2]))", srid_factor(srid)), ps
        end
        # (a projected SRID's units as metres: the result is a D or an A, #306)
        return (geodetic ? "$(e.func)(CAST($(sqls[1]) AS geography))" :
                measure_scale_sql("$(e.func)($(sqls[1]))", srid_factor(srid), e.func == "ST_Area" ? 2 : 1)), ps
    end
    if e.func == "ST_AsGML"                                   # (the version comes first)
        return "ST_AsGML($(sqls[2]), $(sqls[1]), $(sqls[3]))", ps
    end
    e.func * "(" * join(sqls, ", ") * ")", ps
end
"Whether a geometric argument is geodetic (its measurements in metres), and whether it's a geography field."
function geo_arg_kind(c::SQLCompiler, e::GeoFunc, a)
    if a isa Union{AbstractString,F}
        _, f = geo_field(c, a isa F ? a.name : a)
        return (is_geodetic(f), geo_spec(f)[3])
    end
    s = geo_arg_srid(c, e, 1, a)
    (s !== nothing && srid_is_geodetic(s), false)
end
"`Length(:path)` of a geometry field (expressions.jl's Length: the same function as the text one's, as Django's)."
function geometry_expr_sql(c::SQLCompiler, f::Field, v, sql)
    s = if v isa F
        _, g = resolve_path(c, c.base, c.T, v.name)
        g !== nothing && g.kind === :geometry ? geo_spec(g)[2] : nothing
    elseif v isa GeoFunc
        geo_result_srid(c, v)
    else
        nothing
    end
    s === nothing || s == geo_spec(f)[2] ? sql : "ST_Transform($sql, $(geo_spec(f)[2]))"
end
value_result(x::Geometry, v) = v isa Geometry ? v : decode_geometry(string(v); srid = x.srid)
geometry_length_sql(f::Field, sql) = is_geodetic(f) ? "ST_Length(CAST($sql AS geography))" :
    measure_scale_sql("ST_Length($sql)", srid_factor(geo_spec(f)[2]))
"The metres in one of an SRID's units (1 when it's unknown)."
srid_factor(srid) = srid === nothing ? 1.0 : srid_info(srid)[2]

"Literal SQL among a GIS function's arguments."
struct SQLFragment
    sql::String
end

function convert_result(e::GeoFunc, v)
    o = e.output
    o === :distance && return D(v isa Real ? Float64(v) : parse(Float64, string(v)), "m")
    o === :area && return A(v isa Real ? Float64(v) : parse(Float64, string(v)), "sq_m")
    o === :geometry && return v isa Geometry ? v : v isa AbstractString ?
        (occursin(r"^[0-9A-Fa-f]+$", v) ? parse_wkb(v; srid = 0) : parse_wkt(v; srid = 0)) : parse_wkb(Vector{UInt8}(v); srid = 0)
    o === :float && return v isa Real ? Float64(v) : parse(Float64, string(v))
    o === :int && return v isa Integer ? Int(v) : parse(Int, string(v))
    o === :bool && return v isa Bool ? v : v isa AbstractString ? v in ("t", "true", "1") : v != 0
    o === :bytes && return v isa AbstractString ? (startswith(v, "\\x") ? hex2bytes(v[3:end]) : Vector{UInt8}(codeunits(v))) : Vector{UInt8}(v)
    v isa AbstractString ? String(v) : v
end

# a measurement for model T: a D or an A in metres, shown in the unit of the first geometry's SRID (#306)
function convert_result(e::GeoFunc, v, T)
    e.output in (:distance, :area) || return convert_result(e, v)
    x = Float64(v isa Real ? v : parse(Float64, string(v)))
    u = measure_unit(T, e)
    e.output === :distance ? D(x, u) : A(x, "sq_" * u)
end
const MEASURE_UNITS = Dict{Any,String}()
"The unit a measurement of model T shows in: metres for a geodetic geometry, else its SRID's unit (remembered)."
function measure_unit(@nospecialize(T), e::GeoFunc)
    k = (T, e)
    u = lock(() -> get(MEASURE_UNITS, k, nothing), SRID_LOCK)
    u === nothing || return u
    u = try
        c = SQLCompiler(T)
        geodetic, _ = geo_arg_kind(c, e, e.geoms[1])
        geodetic ? "m" : distance_unit_name(srid_factor(geo_arg_srid(c, e, 1, e.geoms[1])))
    catch
        "m"
    end
    lock(() -> (MEASURE_UNITS[k] = u), SRID_LOCK)
end
# Length(:path) of a geometry field (expressions.jl's Length): a D too
function geometry_measure_result(@nospecialize(T), e::Func, v)
    e.name === :length && !isempty(e.args) || return nothing
    of = output_field(T, e.args[1])
    of !== nothing && of.kind === :geometry || return nothing
    D(Float64(v isa Real ? v : parse(Float64, string(v))), is_geodetic(of) ? "m" : distance_unit_name(srid_factor(geo_spec(of)[2])))
end
is_measure(e::GeoFunc) = e.output in (:distance, :area)

geo_precision(name, p) = p isa Integer && !(p isa Bool) ? p : throw(ArgumentError("$name: precision must be an integer, got $(repr(p))"))

"`AsGeoJSON(geom; bbox = false, crs = false, precision = 8)`: the geometry as GeoJSON text."
function AsGeoJSON(g; bbox::Bool = false, crs::Bool = false, precision = 8)
    GeoFunc("AsGeoJSON", "ST_AsGeoJSON", [g], Any[geo_precision("AsGeoJSON", precision), (bbox ? 1 : 0) + (crs ? 2 : 0)]; output = :text)
end
"`AsGML(geom; version = 2, precision = 8)`: the geometry as GML."
AsGML(g; version::Integer = 2, precision = 8) =
    GeoFunc("AsGML", "ST_AsGML", [g], Any[version, geo_precision("AsGML", precision)]; output = :text)
"`AsKML(geom; precision = 8)`: the geometry as KML."
AsKML(g; precision = 8) = GeoFunc("AsKML", "ST_AsKML", [g], Any[geo_precision("AsKML", precision)]; output = :text)
"`AsSVG(geom; relative = false, precision = 8)`: the geometry as SVG path data (`cx=... cy=...` for a point)."
AsSVG(g; relative = false, precision = 8) =
    GeoFunc("AsSVG", "ST_AsSVG", [g], Any[relative isa Bool ? Int(relative) : geo_precision("AsSVG", relative), geo_precision("AsSVG", precision)]; output = :text)
"`AsWKB(geom)`: the geometry as WKB bytes."
AsWKB(g) = GeoFunc("AsWKB", "ST_AsBinary", [g]; output = :bytes)
"`AsWKT(geom)`: the geometry as WKT."
AsWKT(g) = GeoFunc("AsWKT", "ST_AsText", [g]; output = :text)
"`Azimuth(point_a, point_b)`: the angle from north, in radians (`nothing` when the points are the same)."
Azimuth(a, b) = GeoFunc("Azimuth", "ST_Azimuth", [a, b]; output = :float)
"`BoundingCircle(geom; num_seg = 48)`: the smallest circle around it, a polygon with `num_seg` segments a quarter."
BoundingCircle(g; num_seg = 48) = GeoFunc("BoundingCircle", "ST_MinimumBoundingCircle", [g], Any[num_seg isa Expression ? num_seg : Int(num_seg)])
"`Centroid(geom)`: the geometric centre."
Centroid(g) = GeoFunc("Centroid", "ST_Centroid", [g])
"`ClosestPoint(a, b)`: the point of `a` closest to `b`."
ClosestPoint(a, b) = GeoFunc("ClosestPoint", "ST_ClosestPoint", [a, b])
"`Difference(a, b)`: the part of `a` not in `b`."
Difference(a, b) = GeoFunc("Difference", "ST_Difference", [a, b])
"`Envelope(geom)`: the bounding box, as a polygon."
Envelope(g) = GeoFunc("Envelope", "ST_Envelope", [g])
"`ForcePolygonCW(geom)`: exterior rings clockwise, holes counter-clockwise."
ForcePolygonCW(g) = GeoFunc("ForcePolygonCW", "ST_ForcePolygonCW", [g])
"`FromWKB(bytes_expr; srid = 0)`: a geometry from WKB."
FromWKB(x; srid::Integer = 0) = GeoFunc("FromWKB", "ST_GeomFromWKB", Any[], Any[x isa Expression ? x : Value(x), srid]; srid = srid == 0 ? nothing : srid)
"`FromWKT(text_expr; srid = 0)`: a geometry from WKT."
FromWKT(x; srid::Integer = 0) = GeoFunc("FromWKT", "ST_GeomFromText", Any[], Any[x isa Expression ? x : Value(x), srid]; srid = srid == 0 ? nothing : srid)
"`GeoHash(geom; precision = nothing)`: the GeoHash of the geometry (PostGIS's full precision when nothing)."
GeoHash(g; precision = nothing) =
    GeoFunc("GeoHash", "ST_GeoHash", [g], precision === nothing ? Any[] : Any[geo_precision("GeoHash", precision)]; output = :text)
"`GeometryDistance(a, b)`: the 2D distance between the bounding boxes' centres (PostGIS's `<->`, index-assisted)."
GeometryDistance(a, b) = GeoFunc("GeometryDistance", "<->", [a, b]; output = :float)
"`GeometryType(geom)`: `\"POINT\"`, `\"POLYGON\"`, ..."
GeometryType(g) = GeoFunc("GeometryType", "GeometryType", [g]; output = :text)
"`Intersection(a, b)`: the part they share."
Intersection(a, b) = GeoFunc("Intersection", "ST_Intersection", [a, b])
"`IsEmpty(geom)`: whether it has no points."
IsEmpty(g) = GeoFunc("IsEmpty", "ST_IsEmpty", [g]; output = :bool)
"`IsValid(geom)`: whether it's well-formed (OGC's rules)."
IsValid(g) = GeoFunc("IsValid", "ST_IsValid", [g]; output = :bool)
"`LineLocatePoint(line, point)`: where on the line the point is closest, a fraction of its length (0 to 1)."
LineLocatePoint(l, p) = GeoFunc("LineLocatePoint", "ST_LineLocatePoint", [l, p]; output = :float)
"`MakeValid(geom)`: a valid geometry with the same points (another type, maybe)."
MakeValid(g) = GeoFunc("MakeValid", "ST_MakeValid", [g])
"`MemSize(geom)`: the bytes it takes."
MemSize(g) = GeoFunc("MemSize", "ST_MemSize", [g]; output = :int)
"`NumDimensions(geom)`: 2, or 3 for 3D coordinates."
NumDimensions(g) = GeoFunc("NumDimensions", "ST_NDims", [g]; output = :int)
"`NumGeometries(geom)`: the number of parts of a collection (1 for a single geometry)."
NumGeometries(g) = GeoFunc("NumGeometries", "ST_NumGeometries", [g]; output = :int)
"`NumPoints(geom)`: the number of points."
NumPoints(g) = GeoFunc("NumPoints", "ST_NPoints", [g]; output = :int)
"""
    Distance(a, b; spheroid = nothing)

The distance between two geometries (fields, geometries, GIS functions), as a `D` (Django's): `c.distance.km`,
`c.distance.m`. On a geodetic first geometry (SRID 4326 and other longitude/latitude systems: on a sphere, or on the
WGS 84 spheroid with `spheroid = true`; a geography field: on the spheroid, on a sphere with `spheroid = false`) it's
in metres; else it's shown in the first's SRID's unit (`D(survey_ft = ...)` for a US-survey-feet SRID). A `D`
compares with a `D`, not a bare number (`d < D(km = 5)`, or `d.m < 5000`); filter an annotation with either a `D` or
a number of metres.
"""
Distance(a, b; spheroid::Union{Nothing,Bool} = nothing) =
    GeoFunc("Distance", spheroid === nothing ? "ST_Distance" : spheroid ? "ST_Distance+spheroid" : "ST_Distance-spheroid", [a, b]; output = :distance)
"`Area(geom)`: an `A` (`z.area.sq_km`), in square metres when it's geodetic (SRID 4326, geography), else shown in its SRID's unit."
Area(g) = GeoFunc("Area", "ST_Area", [g]; output = :area)
"`GeoLength(geom)`, or `Length(:path)`: a `D`, in metres when it's geodetic, else shown in its SRID's unit."
GeoLength(g) = GeoFunc("Length", "ST_Length", [g]; output = :distance)
"`Perimeter(geom)`: a `D`, in metres when it's geodetic (SRID 4326, geography), else shown in its SRID's unit."
Perimeter(g) = GeoFunc("Perimeter", "ST_Perimeter", [g]; output = :distance)
"`PointOnSurface(geom)`: a point certain to lie on it."
PointOnSurface(g) = GeoFunc("PointOnSurface", "ST_PointOnSurface", [g])
# Reverse(:line) on a geometry field is ST_Reverse (expressions.jl; the same Reverse as the text function's, as Django's
# two Reverse functions read alike); of a geometry or a GIS function:
"`Reverse(geom)`: the points in reverse order (of a geometry field: `Reverse(:line)`)."
Reverse(g::Union{Geometry,GeoFunc}) = GeoFunc("Reverse", "ST_Reverse", [g])
"`Rotate(geom, angle; origin = nothing)`: rotated by `angle` radians counter-clockwise about `origin` (a Point; default (0, 0))."
function Rotate(g, angle; origin = nothing)
    origin === nothing || origin isa Point || throw(ArgumentError("origin argument must be a Point"))
    GeoFunc("Rotate", "ST_Rotate", [g], origin === nothing ? Any[geo_numeric("Rotate", angle)] :
            Any[geo_numeric("Rotate", angle), origin.x, origin.y])
end
"`Scale(geom, x, y)`: each coordinate multiplied."
Scale(g, x, y) = GeoFunc("Scale", "ST_Scale", [g], Any[geo_numeric("Scale", x), geo_numeric("Scale", y)])
"""
    SnapToGrid(geom, size)  /  SnapToGrid(geom, size_x, size_y)  /  SnapToGrid(geom, size_x, size_y, origin_x, origin_y)

Each point moved to the nearest point of a grid.
"""
function SnapToGrid(g, args...)
    length(args) in (1, 2, 4) || throw(ArgumentError("Must provide 1, 2, or 4 arguments to `SnapToGrid`."))
    a = Any[geo_numeric("SnapToGrid", x) for x in args]
    GeoFunc("SnapToGrid", "ST_SnapToGrid", [g], length(a) == 4 ? Any[a[3], a[4], a[1], a[2]] : a)   # (PostgreSQL: origin first)
end
"`SymDifference(a, b)`: the parts in one but not both."
SymDifference(a, b) = GeoFunc("SymDifference", "ST_SymDifference", [a, b])
"`Transform(geom, srid)`: in another spatial reference system."
Transform(g, srid::Integer) = GeoFunc("Transform", "ST_Transform", [g], Any[Int(srid)]; srid = srid)
"`Translate(geom, x, y)`: moved by (x, y)."
Translate(g, x, y) = GeoFunc("Translate", "ST_Translate", [g], Any[geo_numeric("Translate", x), geo_numeric("Translate", y)])
"`GeoUnion(a, b)`: the points in either (Django's Union function; `Union` is Julia's type union)."
GeoUnion(a, b) = GeoFunc("Union", "ST_Union", [a, b])

# --- GIS aggregates (Django's django.contrib.gis.db.models.aggregates) ------------------------------------------

"`Extent(:point)`: the bounding box of the geometries, `(xmin, ymin, xmax, ymax)` (an aggregate; `nothing` for no rows)."
Extent(x; filter = nothing) = Aggregate("ST_Extent", ref(x), false, filter)
"`Extent3D(:point)`: the 3D bounding box of the geometries, `(xmin, ymin, zmin, xmax, ymax, zmax)` (an aggregate; `nothing` for no rows)."
Extent3D(x; filter = nothing) = Aggregate("ST_3DExtent", ref(x), false, filter)
"`Collect(:point)`: the geometries together, as one (a MultiPoint, ...; an aggregate)."
Collect(x; filter = nothing) = Aggregate("ST_Collect", ref(x), false, filter)
"`MakeLine(:point)`: a line through the points, in the rows' order (an aggregate)."
MakeLine(x; filter = nothing) = Aggregate("ST_MakeLine", ref(x), false, filter)
"`GeoUnion(:poly)`, one argument: the union of the geometries (an aggregate: Django's Union aggregate)."
GeoUnion(x; filter = nothing) = Aggregate("ST_UnionAgg", ref(x), false, filter)

function gis_aggregate_arg(c::SQLCompiler, a, sql)
    a isa F || return sql
    _, f = resolve_path(c, c.base, c.T, a.name)
    f !== nothing && f.kind === :geometry && geo_spec(f)[3] ? "CAST($sql AS geometry)" : sql
end
function gis_aggregate_value(e::Aggregate, v)
    if e.func == "ST_Extent"
        m = match(r"BOX\(([-+0-9.eE]+) ([-+0-9.eE]+),([-+0-9.eE]+) ([-+0-9.eE]+)\)", string(v))
        m === nothing && throw(ArgumentError("unexpected extent $(repr(v))"))
        return Tuple(parse.(Float64, m.captures))
    end
    if e.func == "ST_3DExtent"
        m = match(r"BOX3D\(([-+0-9.eE]+) ([-+0-9.eE]+) ([-+0-9.eE]+),\s*([-+0-9.eE]+) ([-+0-9.eE]+) ([-+0-9.eE]+)\)", string(v))
        m === nothing && throw(ArgumentError("unexpected 3D extent $(repr(v))"))
        return Tuple(parse.(Float64, m.captures))
    end
    v isa Geometry ? v : v isa AbstractString ?
        (occursin(r"^[0-9A-Fa-f]+$", v) ? parse_wkb(v; srid = 0) : parse_wkt(v; srid = 0)) : parse_wkb(Vector{UInt8}(v); srid = 0)
end

# --- forms and the admin map widget --------------------------------------------------------------------------

"A geometry form field's error (Django's codes: invalid_geom, invalid_geom_type, transform_error)."
struct GeometryFormError <: Exception
    code::String
end
const GEOMETRY_FORM_MESSAGES = Dict("invalid_geom" => "Invalid geometry value.", "invalid_geom_type" => "Invalid geometry type.",
    "transform_error" => "An error occurred when transforming the geometry to the SRID of the geometry form field.")
"""
Parse form input for a geometry field: WKT, EWKT, (E)WKB hex or GeoJSON, in the field's SRID unless the input says;
of the field's type (`GeometryFormError("invalid_geom_type")`); transformed to the field's SRID by PostGIS when it's
in another (as Django's GeometryField.clean).
"""
function parse_geometry_input(f::Field, s::AbstractString)
    t, srid, _ = geo_spec(f)
    s = strip(s)
    g = try
        if startswith(s, "{")
            d = JSON.parse(s)
            geojson_check_crs(d)                         # (refuses an external CRS: Django's ExternalCRSBlocker)
            from_geojson(d; max_geom_collections = geo_max_collections(f))
        elseif occursin(r"^[0-9A-Fa-f]+$", s)
            parse_wkb(s; srid = srid, max_geom_collections = geo_max_collections(f))
        else
            parse_wkt(s; srid = srid, max_geom_collections = geo_max_collections(f))
        end
    catch e
        e isa BadRequest && rethrow()
        throw(GeometryFormError("invalid_geom"))
    end
    (geo_base_type(t) == "GEOMETRY" || geom_type(g) == geo_base_type(t)) || throw(GeometryFormError("invalid_geom_type"))
    g.srid == srid || g.srid == 0 || (g = form_transform(g, srid))
    g
end
function form_transform(g::Geometry, srid)
    try
        transform_geometry(g, srid)
    catch
        throw(GeometryFormError("transform_error"))
    end
end
"""
`g` in another SRID (Django's `geom.transform(srid, clone=True)`): by PostGIS on PostgreSQL (`db`: the database's
alias, else the current one), so with PROJ's datum grids and every system in its spatial_ref_sys; else in Julia (`transform`).
"""
function transform_geometry(g::Geometry, srid::Integer; db = nothing)
    g.srid == srid && return g
    pg = db === nothing ? backend() isa PostgresBackend : with_db(() -> backend() isa PostgresBackend, db)
    pg || return transform(g, Int(srid))
    q() = execute("SELECT ST_AsEWKT(ST_Transform(ST_GeomFromEWKT(?), $(Int(srid)))) AS r", Any[ewkt(g)])
    rows = collect(db === nothing ? q() : with_db(q, db))
    parse_wkt(String(only(rows)[:r]); srid = Int(srid))
end

const LEAFLET = "https://unpkg.com/leaflet@1.9.4/dist"

"A textarea (WKT/GeoJSON) with a Leaflet map; clicking the map sets a point."
function geometry_widget(name, id, f::Field, val)
    t, srid, _ = geo_spec(f)
    g = val isa Geometry ? val : nothing
    text = g === nothing ? (val === nothing ? "" : string(val)) : ewkt(g)
    gjs = g === nothing ? "null" : JSON.json(geojson(g))
    # where an empty map starts: the widget's default_lat, default_lon, default_zoom attrs (Django's OSMWidget's;
    # formfield_overrides = Dict(:geometry => Dict(:widget => Widget(attrs = Dict("default_lat" => 55, ...)))))
    wa = f.widget isa Widget ? f.widget.attrs : Dict{String,String}()
    num(k, d) = (v = tryparse(Float64, get(wa, k, "")); v === nothing ? d : v)
    lat, lon, zoom = num("default_lat", 0.0), num("default_lon", 0.0), num("default_zoom", 1.0)
    """<div class="geo-widget">
    <div id="$(id)_map" class="geo-map" style="height:300px;margin-bottom:6px;border:1px solid var(--border, #ccc)"
         data-geom-type="$(t)" data-srid="$(srid)" data-default-lat="$(fmtnum(lat))" data-default-lon="$(fmtnum(lon))" data-default-zoom="$(fmtnum(zoom))"></div>
    <textarea name="$name" id="$id" rows="3" cols="60" placeholder="WKT (POINT(lon lat)) or GeoJSON">$(escape_html(text))</textarea>
    <link rel="stylesheet" href="$LEAFLET/leaflet.css">
    <script src="$LEAFLET/leaflet.js"></script>
    <script>(function(){
      var ta = document.getElementById("$id"), el = document.getElementById("$(id)_map");
      if (!window.L) { el.style.display = "none"; return; }
      var map = L.map(el).setView([+el.dataset.defaultLat, +el.dataset.defaultLon], +el.dataset.defaultZoom), layer = null;
      L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {maxZoom: 19, attribution: "&copy; OpenStreetMap"}).addTo(map);
      function show(gj) { if (layer) map.removeLayer(layer); if (!gj) return; layer = L.geoJSON(gj).addTo(map);
        var b = layer.getBounds(); if (b.isValid()) map.fitBounds(b, {maxZoom: 14}); }
      show($gjs);
      if (el.dataset.geomType === "POINT" && el.dataset.srid === "4326") {
        map.on("click", function(e) { var x = e.latlng.lng.toFixed(6), y = e.latlng.lat.toFixed(6);
          ta.value = "SRID=4326;POINT(" + x + " " + y + ")"; show({type: "Point", coordinates: [+x, +y]}); });
      }
    })();</script>
    </div>"""
end

# --- spatial reference systems: PostGIS's spatial_ref_sys and geometry_columns (Django's SpatialRefSys, GeometryColumns) ---

"A node of a WKT spatial reference (`PROJCS[\"name\", GEOGCS[...], UNIT[\"metre\", 1]]`): its keyword and arguments."
struct SRSNode
    keyword::String
    args::Vector{Any}            # String (quoted), Float64, or SRSNode
end
"Parse WKT 1 (or 2) spatial reference text into nodes."
function parse_srs_wkt(s::AbstractString)
    toks = [m.match for m in eachmatch(r"\"(?:[^\"]|\"\")*\"|[A-Za-z_][A-Za-z0-9_]*|[-+]?[0-9.]+(?:[eE][-+]?[0-9]+)?|[\[\](),]", s)]
    i = Ref(1)
    peek() = i[] <= length(toks) ? toks[i[]] : ""
    next() = (t = peek(); i[] += 1; t)
    function node()
        kw = uppercase(next())
        args = Any[]
        if peek() in ("[", "(")
            next()
            while !(peek() in ("]", ")", ""))
                t = peek()
                if startswith(t, "\"")
                    next(); push!(args, replace(t[2:end-1], "\"\"" => "\""))
                elseif occursin(r"^[-+0-9.]", t)
                    next(); push!(args, parse(Float64, t))
                else
                    push!(args, node())
                end
                peek() == "," && next()
            end
            next()
        end
        SRSNode(kw, args)
    end
    isempty(toks) ? nothing : node()
end
srs_children(n::SRSNode, kws...) = SRSNode[a for a in n.args if a isa SRSNode && a.keyword in kws]
function srs_find(n::SRSNode, kws...)
    n.keyword in kws && return n
    for a in n.args
        a isa SRSNode || continue
        r = srs_find(a, kws...)
        r === nothing || return r
    end
    nothing
end
srs_name(n) = n === nothing || isempty(n.args) || !(n.args[1] isa String) ? nothing : n.args[1]
srs_unit(n) = (u = n === nothing ? nothing : (c = srs_children(n, "UNIT", "LENGTHUNIT", "ANGLEUNIT"); isempty(c) ? nothing : c[end]);
               u === nothing || length(u.args) < 2 ? (nothing, nothing) : (Float64(u.args[2]), u.args[1]))

const SRS_GEOGRAPHIC = ("GEOGCS", "GEOGCRS", "GEODCRS", "GEOGRAPHICCRS")
const SRS_PROJECTED = ("PROJCS", "PROJCRS", "PROJECTEDCRS")

"""
    SpatialRefSys

A row of PostGIS's spatial_ref_sys (Django's `SpatialRefSys`): `srid`, `auth_name`, `auth_srid`, `srtext` (`wkt`) and
`proj4text` (`proj4`), and, read from the WKT, `name`, `geographic`, `projected`, `datum`, `spheroid`, `ellipsoid`
(semi-major, semi-minor, inverse flattening), `semi_major`, `semi_minor`, `inverse_flattening`, `units` (the linear
units for a projected system, else the angular, as `(value, name)`), `linear_units`, `linear_name`, `angular_units`
and `angular_name`. `spatial_ref_sys(srid)` reads one.
"""
struct SpatialRefSys
    srid::Int
    auth_name::Union{Nothing,String}
    auth_srid::Union{Nothing,Int}
    srtext::String
    proj4text::String
end
function Base.getproperty(r::SpatialRefSys, s::Symbol)
    s in fieldnames(SpatialRefSys) && return getfield(r, s)
    s === :wkt && return getfield(r, :srtext)
    s === :proj4 && return getfield(r, :proj4text)
    root = parse_srs_wkt(getfield(r, :srtext))
    root === nothing && return nothing
    s === :name && return srs_name(root)
    s === :geographic && return root.keyword in SRS_GEOGRAPHIC
    s === :projected && return root.keyword in SRS_PROJECTED
    s === :datum && return srs_name(srs_find(root, "DATUM", "GEODETICDATUM", "TRF"))
    sph = srs_find(root, "SPHEROID", "ELLIPSOID")
    s === :spheroid && return srs_name(sph)
    if s in (:ellipsoid, :semi_major, :semi_minor, :inverse_flattening)
        (sph === nothing || length(sph.args) < 3) && return nothing
        a, invf = Float64(sph.args[2]), Float64(sph.args[3])
        b = invf == 0 ? a : a * (1 - 1 / invf)
        return s === :ellipsoid ? (a, b, invf) : s === :semi_major ? a : s === :semi_minor ? b : invf
    end
    geog = root.keyword in SRS_GEOGRAPHIC ? root : srs_find(root, SRS_GEOGRAPHIC...)
    s === :angular_units && return srs_unit(geog)[1]
    s === :angular_name && return srs_unit(geog)[2]
    lin = root.keyword in SRS_PROJECTED ? srs_unit(root) : (nothing, nothing)
    s === :linear_units && return lin[1]
    s === :linear_name && return lin[2]
    s === :units && return root.keyword in SRS_PROJECTED ? lin : srs_unit(geog)
    getfield(r, s)
end
Base.propertynames(::SpatialRefSys, private::Bool = false) =
    (fieldnames(SpatialRefSys)..., :wkt, :proj4, :name, :geographic, :projected, :datum, :spheroid, :ellipsoid, :semi_major,
     :semi_minor, :inverse_flattening, :units, :linear_units, :linear_name, :angular_units, :angular_name)
Base.show(io::IO, r::SpatialRefSys) = print(io, "SpatialRefSys(", getfield(r, :srid), ", ", repr(something(r.name, "")), ")")
srs_row(row) = SpatialRefSys(Int(row[:srid]), row[:auth_name] === nothing ? nothing : String(row[:auth_name]),
                             row[:auth_srid] === nothing ? nothing : Int(row[:auth_srid]),
                             row[:srtext] === nothing ? "" : String(row[:srtext]), row[:proj4text] === nothing ? "" : String(row[:proj4text]))
gis_backend_check() = backend() isa PostgresBackend ||
    throw(ImproperlyConfigured("spatial_ref_sys and geometry_columns need PostgreSQL with PostGIS (the current database is $(vendor(backend())))"))
"""
    spatial_ref_sys(srid) -> SpatialRefSys or nothing
    spatial_ref_sys(; auth_name=nothing, auth_srid=nothing) -> Vector{SpatialRefSys}

PostGIS's spatial reference system for an SRID (Django's `SpatialRefSys.objects.get(srid=...)`), or those of an
authority (`spatial_ref_sys(auth_name = "EPSG", auth_srid = 4326)`).
"""
function spatial_ref_sys(srid::Integer)
    gis_backend_check()
    rows = collect(execute("SELECT srid, auth_name, auth_srid, srtext, proj4text FROM spatial_ref_sys WHERE srid = ?", Any[Int(srid)]))
    isempty(rows) ? nothing : srs_row(rows[1])
end
function spatial_ref_sys(; auth_name = nothing, auth_srid = nothing)
    gis_backend_check()
    where, ps = String[], Any[]
    auth_name === nothing || (push!(where, "auth_name = ?"); push!(ps, String(auth_name)))
    auth_srid === nothing || (push!(where, "auth_srid = ?"); push!(ps, Int(auth_srid)))
    sql = "SELECT srid, auth_name, auth_srid, srtext, proj4text FROM spatial_ref_sys" *
          (isempty(where) ? "" : " WHERE " * join(where, " AND ")) * " ORDER BY srid"
    SpatialRefSys[srs_row(r) for r in execute(sql, ps)]
end
"""
    geometry_columns(; table=nothing) -> Vector of NamedTuples

PostGIS's geometry_columns in the current schema (Django's `GeometryColumns`): `f_table_name`, `f_geometry_column`,
`coord_dimension`, `srid` and `type` for each geometry column (of one table's, with `table`). A model's are
`geometry_columns(table = Juango.modelmeta(Model).table)`.
"""
function geometry_columns(; table = nothing)
    gis_backend_check()
    sql = "SELECT f_table_name, f_geometry_column, coord_dimension, srid, type FROM geometry_columns WHERE f_table_schema = current_schema()" *
          (table === nothing ? "" : " AND f_table_name = ?") * " ORDER BY f_table_name, f_geometry_column"
    [(f_table_name = String(r[:f_table_name]), f_geometry_column = String(r[:f_geometry_column]), coord_dimension = Int(r[:coord_dimension]),
      srid = Int(r[:srid]), type = String(r[:type])) for r in execute(sql, table === nothing ? Any[] : Any[String(table)])]
end


# --- the geometry field kind: core's hooks (db/fieldkinds.jl) ---
register_field_kind!(:geometry)
kind_to_db(::Val{:geometry}, f, v) = encode_geometry(v)
kind_from_db(::Val{:geometry}, f, v) = decode_geometry(v; srid = geo_spec(f)[2])
kind_column_of(::Val{:geometry}, f) = geo_of(f)
kind_column_type(b, ::Val{:geometry}, of) = geometry_column_type(b, of)
# a spatial index (a 3D geometry's indexes all its dimensions, as Django's: gist_geometry_ops_nd)
function kind_index_sql(b, ::Val{:geometry}, table, c, ine)
    t, _, geog = c.of === nothing ? ("", 0, false) : geo_parse_of(c.of)
    ops = !geog && endswith(t, "Z") ? " gist_geometry_ops_nd" : ""
    ["CREATE INDEX $ine$(quote_name(b, index_name(table, c))) ON $(quote_name(b, table)) USING GIST ($(quote_name(b, c.name))$ops)"]
end
kind_placeholder(::Val{:geometry}, f, v) = geometry_placeholder(f, v)
kind_lookup(::Val{:geometry}, c, f, col, lookup, value) = spatial_lookup(c, f, col, lookup, value)
kind_serial_value(::Val{:geometry}, f, v) = ewkt(v)
function kind_form_value(::Val{:geometry}, fld, s)
    try
        return parse_geometry_input(fld, s), nothing
    catch e
        e isa GeometryFormError || rethrow()
        return nothing, [field_message(fld, e.code, gettext(GEOMETRY_FORM_MESSAGES[e.code]))]
    end
end
kind_widget(::Val{:geometry}, name, id, fld, val) = geometry_widget(name, id, fld, val)

"A geometry as GeoRSS (feeds.jl's `georss_element`): a point (W3C Geo too), a line or a polygon's outer ring."
function georss_geometry(geom::Geometry, w3c::Bool)
    geom isa Point && return georss_point((geom.x, geom.y), w3c)
    w3c && throw(ArgumentError("W3C Geo only supports Point geometries."))
    geom isa LineString && return "<georss:line>$(georss_coords(geom.coords))</georss:line>"
    geom isa Polygon && return "<georss:polygon>$(georss_coords(geom.rings[1]))</georss:polygon>"
    throw(ArgumentError("Geometry type \"$(geom_type(geom))\" not supported."))
end

serialize_format(::Val{:geojson}, objs; fields = nothing, geometry_field = nothing, id_field = nothing, srid = 4326, indent = nothing, kw...) =
    geojson_serialize(objs; fields, geometry_field, id_field, srid, indent)
"""
`serialize(:geojson, objects; geometry_field, id_field, srid = 4326, fields)`: a GeoJSON FeatureCollection (Django's
geojson serializer), one Feature per object: its geometry (`geometry_field`, else the model's first geometry field,
transformed to `srid` by PostGIS), its `id` (the pk, or `id_field`'s value) and its other fields as properties (with
"pk"). Serialization only.
"""
Base.@nospecializeinfer function geojson_serialize(@nospecialize(objs); fields = nothing, geometry_field = nothing, id_field = nothing,
                                                   srid = 4326, indent = nothing)
    sel = fields === nothing ? nothing : Symbol.(collect(fields))
    gf = geometry_field === nothing ? nothing : Symbol(geometry_field)
    sel !== nothing && gf !== nothing && !(gf in sel) && (sel = vcat(sel, gf))
    features = Any[]
    for o in objs
        T = typeof(o)
        g = gf
        if g === nothing
            i = findfirst(f -> f.kind === :geometry, all_fields(T))
            g = i === nothing ? nothing : all_fields(T)[i].name
        end
        props = serialize_object(o; fields = sel === nothing ? nothing : filter(!=(g), sel))["fields"]
        g === nothing || delete!(props, string(g))
        (sel === nothing || :pk in sel) && !haskey(props, "pk") && (props["pk"] = string(o.pk))
        geom = g === nothing ? nothing : getproperty(o, g)
        geom === nothing || geom.srid == srid || (geom = transform_geometry(geom, srid))
        push!(features, JSON.Object{String,Any}("type" => "Feature", "id" => id_field === nothing ? o.pk : getproperty(o, Symbol(id_field)),
                                                "properties" => props, "geometry" => geom === nothing ? nothing : geojson(geom)))
    end
    d = JSON.Object{String,Any}("type" => "FeatureCollection", "features" => features)
    indent === nothing ? JSON.json(d) : JSON.json(d; pretty = indent)
end
