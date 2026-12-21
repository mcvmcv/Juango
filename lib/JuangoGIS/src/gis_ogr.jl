# GIS: GDAL/OGR's views of a geometry (Django's django.contrib.gis.gdal OGRGeometry, OGRGeomType), by GDAL ---------
#
#     OGRGeomType("point"); OGRGeomType(3) == "Polygon"; ogr_geom_type(g).name   # "Point25D", "PointM", ...
#     ogr_wkt(g)          # GDAL's WKT: "LINESTRING (30 10,10 30)", "POINT (1 2 3)", "POINT ZM (1 2 3 4)"
#     ogr_wkb(g)          # GDAL's WKB: 2.5D flag for Z, ISO codes with M
#     gml(g); from_gml(s) # GML 2 out (GDAL's), GML 2 or 3 in
#     from_bbox((xmin, ymin, xmax, ymax))
#
# Juango has one kind of geometry value: these functions hand it to OGR (as WKB) and give what Django's OGRGeometry
# would for it.

"""
    OGRGeomType(num_or_name)

An OGR geometry type (Django's `OGRGeomType`): `t.num`, `t.name` ("Point", "Point25D", "PointM", ...), `t.django` (the
model field for it, "PointField", or nothing); `==` compares with another, a name (any case) or a number.
"""
struct OGRGeomType
    num::Int
    name::String
    django::Union{Nothing,String}
end
const OGR_WKB25BIT = -2147483648
const OGR_BASE_NAME = Dict(1 => "Point", 2 => "LineString", 3 => "Polygon", 4 => "MultiPoint", 5 => "MultiLineString", 6 => "MultiPolygon",
                           7 => "GeometryCollection", 8 => "CircularString", 9 => "CompoundCurve", 10 => "CurvePolygon", 11 => "MultiCurve",
                           12 => "MultiSurface", 15 => "PolyhedralSurface", 16 => "TIN", 17 => "Triangle")
const OGR_TYPES = let d = Dict{Int,String}(0 => "Unknown", 100 => "None", 101 => "LinearRing", 102 => "PointZ")
    for (k, n) in OGR_BASE_NAME
        d[k] = n
        d[2000 + k] = n * "M"
        d[3000 + k] = n * "ZM"
        k <= 7 ? (d[OGR_WKB25BIT + k] = n * "25D") : (d[1000 + k] = n * "Z")
    end
    d[1013] = "CurveZ"; d[1014] = "SurfaceZ"
    d
end
const OGR_TYPE_NUMS = Dict(lowercase(v) => k for (k, v) in OGR_TYPES)
function ogr_type_django(name)
    s = replace(name, "25D" => "")
    s in ("LinearRing", "None") && return nothing
    s == "Unknown" && (s = "Geometry")
    s == "PointZ" && (s = "Point")
    s * "Field"
end
OGRGeomType(t::OGRGeomType) = t
function OGRGeomType(n::Integer)
    haskey(OGR_TYPES, n) || throw(DataSourceError("Invalid OGR Integer Type: $n"))
    OGRGeomType(Int(n), OGR_TYPES[n], ogr_type_django(OGR_TYPES[n]))
end
function OGRGeomType(s::AbstractString)
    k = lowercase(s) == "geometry" ? "unknown" : lowercase(s)
    haskey(OGR_TYPE_NUMS, k) || throw(DataSourceError("Invalid OGR String Type \"$k\""))
    OGRGeomType(OGR_TYPE_NUMS[k])
end
OGRGeomType(x) = throw(ArgumentError("Invalid OGR input type given."))
Base.:(==)(a::OGRGeomType, b::OGRGeomType) = a.num == b.num
Base.:(==)(a::OGRGeomType, b::AbstractString) = lowercase(a.name) == lowercase(b)
Base.:(==)(a::OGRGeomType, b::Integer) = a.num == b
Base.:(==)(b::Union{AbstractString,Integer}, a::OGRGeomType) = a == b
Base.hash(a::OGRGeomType, h::UInt) = hash(a.num, h)
Base.print(io::IO, t::OGRGeomType) = print(io, t.name)
Base.show(io::IO, t::OGRGeomType) = print(io, "<OGRGeomType: ", t.name, ">")
"The multi type of a Point, LineString or Polygon type (and their 25D, M, ZM ones); others unchanged."
to_multi(t::OGRGeomType) = startswith(t.name, "Point") || startswith(t.name, "LineString") || startswith(t.name, "Polygon") ?
    OGRGeomType(t.num + 3) : t

"A geometry's OGR type (Django's `OGRGeometry.geom_type`): Point25D for 3D, PointM, PointZM with measures."
function ogr_geom_type(g::Geometry)
    k = wkb_type(g)
    z, m = hasz(g), hasm(g)
    OGRGeomType(m ? (z ? 3000 : 2000) + k : z ? (k <= 7 ? OGR_WKB25BIT + k : 1000 + k) : k)
end
# (OGR's geometry numbers are WKB's; an empty geometry keeps its dimensions, a collection has them when its members do)

# --- GDAL's WKT and WKB ---------------------------------------------------------------------------------------------

"""
`f(h)` with an OGR copy of `g` (from its WKB), destroyed afterwards."""
function with_ogr(f, @nospecialize(g::Geometry))
    bytes = take!(iso_wkb!(IOBuffer(), g))
    with_gdal() do
        h = Ref{Ptr{Cvoid}}(C_NULL)
        ccall((:OGR_G_CreateFromWkbEx, libgdal), Cint, (Ptr{UInt8}, Ptr{Cvoid}, Ref{Ptr{Cvoid}}, Csize_t), bytes, C_NULL, h, length(bytes)) == 0 ||
            throw(ArgumentError("OGR can't read this geometry: $(gdal_error())"))
        try
            f(h[])
        finally
            ccall((:OGR_G_DestroyGeometry, libgdal), Cvoid, (Ptr{Cvoid},), h[])
        end
    end
end
"ISO WKB (Z +1000, M +2000 on the type), which OGR reads with Ms (it doesn't know EWKB's M flag)."
function iso_wkb!(io, @nospecialize(g::Geometry))
    write(io, 0x01)
    write(io, htol(UInt32(wkb_type(g) + (hasz(g) ? 1000 : 0) + (hasm(g) ? 2000 : 0))))
    if g isa GeomParts
        write(io, htol(UInt32(length(g.geoms))))
        foreach(x -> iso_wkb!(io, x), g.geoms)
    else
        write_wkb_body(io, g)
    end
    io
end
"An OGR geometry back as a Juango one in `srid` (ISO WKB)."
function ogr_to_geom(h::Ptr{Cvoid}, srid::Integer)
    n = ccall((:OGR_G_WkbSizeEx, libgdal), Csize_t, (Ptr{Cvoid},), h)
    buf = Vector{UInt8}(undef, n)
    ccall((:OGR_G_ExportToIsoWkb, libgdal), Cint, (Ptr{Cvoid}, Cint, Ptr{UInt8}), h, 1, buf)
    parse_wkb(buf; srid = srid)
end
"A string OGR made (freed with CPLFree here)."
ogr_take_string(p::Ptr{UInt8}) = (s = gdal_str(p); ccall((:VSIFree, libgdal), Cvoid, (Ptr{Cvoid},), p); s)

"""
    ogr_wkt(g::Geometry)

The geometry as GDAL writes WKT (Django's `OGRGeometry.wkt`, OGR's exportToWkt): 3D without a Z tag (`POINT (1 2 3)`),
`M` and `ZM` tags with measures.
"""
ogr_wkt(@nospecialize(g::Geometry)) = with_ogr(g) do h
    out = Ref{Ptr{UInt8}}(C_NULL)
    # (as Django's: the old 99-402 style without M, ISO's with it)
    if ccall((:OGR_G_IsMeasured, libgdal), Cint, (Ptr{Cvoid},), h) != 0
        ccall((:OGR_G_ExportToIsoWkt, libgdal), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}), h, out)
    else
        ccall((:OGR_G_ExportToWkt, libgdal), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}), h, out)
    end
    ogr_take_string(out[])
end
"GDAL's EWKT: `SRID=4326;` and its WKT (Django's `OGRGeometry.ewkt`; no SRID prefix for SRID 0)."
ogr_ewkt(g::Geometry) = g.srid == 0 ? ogr_wkt(g) : "SRID=$(g.srid);" * ogr_wkt(g)
"""
    ogr_wkb(g::Geometry) -> Vector{UInt8}

The geometry as GDAL writes WKB (Django's `OGRGeometry.wkb`, OGR's exportToWkb): little-endian, the 2.5D flag for Z,
ISO codes (2001, 3001, ...) with measures. `bytes2hex(ogr_wkb(g))` is its `hex`.
"""
ogr_wkb(@nospecialize(g::Geometry)) = with_ogr(g) do h
    buf = Vector{UInt8}(undef, ccall((:OGR_G_WkbSizeEx, libgdal), Csize_t, (Ptr{Cvoid},), h))
    ccall((:OGR_G_ExportToWkb, libgdal), Cint, (Ptr{Cvoid}, Cint, Ptr{UInt8}), h, 1, buf)
    buf
end

"""
    from_bbox((xmin, ymin, xmax, ymax); srid = 4326)

The polygon of a bounding box (Django's `OGRGeometry.from_bbox` and `Polygon.from_bbox`).
"""
function from_bbox(bbox; srid::Integer = 4326)
    x0, y0, x1, y1 = Float64.(collect(bbox))
    Polygon([(x0, y0), (x0, y1), (x1, y1), (x1, y0), (x0, y0)]; srid = srid)
end

# --- GML ------------------------------------------------------------------------------------------------------------

"""
    gml(g::Geometry)

The geometry as GML 2, as GDAL writes it (Django's `OGRGeometry.gml`, OGR's exportToGML): `<gml:Point><gml:coordinates>110,130</gml:coordinates></gml:Point>`.
"""
gml(@nospecialize(g::Geometry)) = with_ogr(g) do h
    ogr_take_string(ccall((:OGR_G_ExportToGML, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), h))
end
"""
    from_gml(s; srid = 0)

A geometry from GML 2 or 3, read by OGR (Django's `OGRGeometry.from_gml`). An `srsName` with an EPSG code sets the SRID.
"""
function from_gml(s::AbstractString; srid::Integer = 0)
    m = match(r"srsName=\"[^\"]*?(?:EPSG|epsg)(?:/0/|::|:|\.xml#)(\d+)\"", s)
    sr = m === nothing ? Int(srid) : parse(Int, m[1])
    with_gdal() do
        h = ccall((:OGR_G_CreateFromGML, libgdal), Ptr{Cvoid}, (Cstring,), s)
        h == C_NULL && throw(ArgumentError("invalid GML: $(gdal_error())"))
        try
            ogr_to_geom(h, sr)
        finally
            ccall((:OGR_G_DestroyGeometry, libgdal), Cvoid, (Ptr{Cvoid},), h)
        end
    end
end

# --- GeoJSON CRSs: refuse those that would make GDAL fetch or read a file (Django's ExternalCRSBlocker) ---------------

const GEOJSON_CRS_AUTHORITIES = Set(["epsg", "epsga", "esri", "ogc", "iau", "iau2000", "iau_2015", "ignf", "mysql", "nkg", "nrcan", "proj"])
const GEOJSON_CRS_BARE = Set(["crs84", "crs27", "crs83", "wgs84"])
geojson_key(k) = lowercase(split(string(k), '\0'; limit = 2)[1])
function geojson_check_crs_name(name)
    name isa AbstractString || throw(ArgumentError("GeoJSON CRS name must be a string."))
    occursin('\0', name) && throw(ArgumentError("GeoJSON CRS name must not contain null characters."))
    c = lowercase(strip(name))
    m = match(r"^([a-z][a-z0-9_]*):([0-9a-z]+)$", c)
    m !== nothing && m[1] in GEOJSON_CRS_AUTHORITIES && return
    occursin(r"^urn:ogc:def:crs:[a-z0-9_]+:[0-9a-z.]*:[0-9a-z]+$", c) && return
    c in GEOJSON_CRS_BARE && return
    throw(BadRequest("GeoJSON input specified an external CRS."))
end
function geojson_check_crs_member(member::AbstractDict)
    types = [v for (k, v) in member if geojson_key(k) == "type"]
    props = [v for (k, v) in member if geojson_key(k) == "properties"]
    for t in types
        t isa AbstractString && (startswith(lowercase(t), "link") || startswith(lowercase(t), "url")) &&
            throw(BadRequest("GeoJSON input specified an external CRS."))
    end
    for p in props
        p isa AbstractDict || continue
        for (k, v) in p
            geojson_key(k) == "name" && geojson_check_crs_name(v)
        end
    end
end
"""
    geojson_check_crs(d)

Refuse GeoJSON whose CRS would make GDAL fetch or read a file (Django's `ExternalCRSBlocker`): a `link`/`url` CRS, or
a CRS name other than `AUTHORITY:CODE` of a known authority, an OGC URN or a shorthand like `CRS84` (BadRequest,
Django's SuspiciousOperation); a geometry or CRS that isn't an object, a CRS name that isn't a string (ArgumentError).
"""
function geojson_check_crs(d)
    d isa AbstractDict || throw(ArgumentError("GeoJSON geometry must be an object."))
    stack = Any[d]
    while !isempty(stack)
        x = pop!(stack)
        for (k, v) in x
            key = geojson_key(k)
            if key == "crs"
                v === nothing && continue
                v isa AbstractDict || throw(ArgumentError("GeoJSON CRS must be an object."))
                geojson_check_crs_member(v)
            elseif key == "geometries" && v isa AbstractVector
                append!(stack, [g for g in v if g isa AbstractDict])
            elseif key == "geometry" && v isa AbstractDict
                push!(stack, v)
            end
        end
    end
    nothing
end

# --- curves: as lines, and back (OGR's getLinearGeometry and getCurveGeometry) --------------------------------------

"""
    get_linear_geometry(g; step = 4)

The geometry with its arcs as lines (Django's `OGRGeometry.get_linear_geometry`, OGR's `getLinearGeometry`): a
CircularString or CompoundCurve becomes a LineString, a CurvePolygon a Polygon, a MultiCurve a MultiLineString, a
MultiSurface a MultiPolygon, each arc in steps of at most `step` degrees. Geometries without curves come back as they are.
"""
get_linear_geometry(@nospecialize(g::Geometry); step::Real = 4) = !has_curve(g) ? g : with_ogr(g) do h
    l = ccall((:OGR_G_GetLinearGeometry, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cdouble, Ptr{Cvoid}), h, step, C_NULL)
    try ogr_to_geom(l, g.srid) finally ccall((:OGR_G_DestroyGeometry, libgdal), Cvoid, (Ptr{Cvoid},), l) end
end
"""
    get_curve_geometry(g)

The geometry with runs of points along circular arcs as arcs (Django's `OGRGeometry.get_curve_geometry`, OGR's
`getCurveGeometry`). Geometries without such runs come back as they are.
"""
get_curve_geometry(@nospecialize(g::Geometry)) = with_ogr(g) do h
    c = ccall((:OGR_G_GetCurveGeometry, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), h, C_NULL)
    try ogr_to_geom(c, g.srid) finally ccall((:OGR_G_DestroyGeometry, libgdal), Cvoid, (Ptr{Cvoid},), c) end
end
geojson(g::Union{CircularString,CompoundCurve,CurvePolygon,MultiCurve,MultiSurface}) = geojson(get_linear_geometry(g))

# --- Envelope and Driver (Django's gdal.Envelope, gdal.Driver) -----------------------------------------------------

"""
    OGREnvelope(min_x, min_y, max_x, max_y) or OGREnvelope((min_x, min_y, max_x, max_y))

A bounding box (Django's `gdal.Envelope`; `Envelope` is the database function, ST_Envelope): `e.min_x`, `e.min_y`, `e.max_x`, `e.max_y`, `ll(e)`, `ur(e)`, `Tuple(e)`,
`wkt(e)`; `expand_to_include!(e, ...)` grows it to take in a point (x, y), another extent, an OGREnvelope or a geometry.
`==` compares with another or a 4-tuple. A minimum above its maximum is a DataSourceError (GDAL's GDALException).
"""
mutable struct OGREnvelope
    min_x::Float64
    min_y::Float64
    max_x::Float64
    max_y::Float64
    OGREnvelope(a::Float64, b::Float64, c::Float64, d::Float64, ::Val{:checked}) = new(a, b, c, d)
end
env_num(v) = v isa Real ? Float64(v) : v isa AbstractString ? (x = tryparse(Float64, strip(v)); x === nothing ?
    throw(ArgumentError("could not convert string to float: '$v'")) : x) : throw(ArgumentError("an envelope's coordinates are numbers, not $(typeof(v))"))
function OGREnvelope(x0, y0, x1, y1)
    a, b, c, d = env_num(x0), env_num(y0), env_num(x1), env_num(y1)
    a > c && throw(DataSourceError("OGREnvelope minimum X > maximum X."))
    b > d && throw(DataSourceError("OGREnvelope minimum Y > maximum Y."))
    OGREnvelope(a, b, c, d, Val(:checked))
end
function OGREnvelope(t::Union{Tuple,AbstractVector})
    length(t) == 4 || throw(DataSourceError("Incorrect number of tuple elements ($(length(t)))."))
    OGREnvelope(t...)
end
OGREnvelope(e::OGREnvelope) = OGREnvelope(e.min_x, e.min_y, e.max_x, e.max_y)
OGREnvelope(x) = throw(ArgumentError("Incorrect type of argument: $(typeof(x))"))
Base.Tuple(e::OGREnvelope) = (e.min_x, e.min_y, e.max_x, e.max_y)
Base.:(==)(a::OGREnvelope, b::OGREnvelope) = Tuple(a) == Tuple(b)
Base.:(==)(a::OGREnvelope, b::Tuple) = length(b) == 4 && Tuple(a) == Float64.(b)
Base.:(==)(b::Tuple, a::OGREnvelope) = a == b
Base.hash(e::OGREnvelope, h::UInt) = hash(Tuple(e), h)
"The lower-left corner of an OGREnvelope."
ll(e::OGREnvelope) = (e.min_x, e.min_y)
"The upper-right corner of an OGREnvelope."
ur(e::OGREnvelope) = (e.max_x, e.max_y)
Base.show(io::IO, e::OGREnvelope) = print(io, "(", e.min_x, ", ", e.min_y, ", ", e.max_x, ", ", e.max_y, ")")
"The OGREnvelope as Django writes its WKT: `POLYGON((0.0 0.0,0.0 3.0,2.0 3.0,2.0 0.0,0.0 0.0))`."
wkt(e::OGREnvelope) = "POLYGON((" * join(("$(x) $(y)" for (x, y) in ((e.min_x, e.min_y), (e.min_x, e.max_y), (e.max_x, e.max_y), (e.max_x, e.min_y), (e.min_x, e.min_y))), ",") * "))"
"""
    expand_to_include!(e::OGREnvelope, x, y) / (e, (x, y)) / (e, x0, y0, x1, y1) / (e, (x0, y0, x1, y1)) / (e, other) / (e, point)

Grow the OGREnvelope to take in a point, an extent, another OGREnvelope, or anything with `x` and `y` (a Point). Returns it.
"""
function expand_to_include!(e::OGREnvelope, args...)
    if length(args) == 1
        a = args[1]
        a isa OGREnvelope && return expand_to_include!(e, Tuple(a)...)
        a isa Geometry && !(a isa Point) && (x = extent(a); return x === nothing ? e : expand_to_include!(e, x...))
        a isa Union{Tuple,AbstractVector} && length(a) in (2, 4) && return expand_to_include!(e, a...)
        hasproperty(a, :x) && hasproperty(a, :y) && return expand_to_include!(e, a.x, a.y, a.x, a.y)
        throw(ArgumentError("Incorrect type of argument: $(typeof(a))"))
    elseif length(args) == 2
        return expand_to_include!(e, args[1], args[2], args[1], args[2])
    elseif length(args) == 4
        x0, y0, x1, y1 = Float64.(args)
        e.min_x = min(e.min_x, x0); e.min_y = min(e.min_y, y0); e.max_x = max(e.max_x, x1); e.max_y = max(e.max_y, y1)
        return e
    end
    throw(DataSourceError("Incorrect number of arguments: $(length(args))"))
end

"""
    Driver(name_or_index)

One of GDAL's drivers (Django's `gdal.Driver`): its short name ("ESRI Shapefile", "GeoJSON", "GPKG", "MEM", ...), found by
name (any case) or Django's aliases ("shp", "shape", "esri", ...), or by index from 0. `driver_count()`.
"""
struct Driver
    name::String
    Driver(n::String, ::Val{:known}) = new(n)
end
const DRIVER_ALIASES = Dict("esri" => "ESRI Shapefile", "shp" => "ESRI Shapefile", "shape" => "ESRI Shapefile", "tiger" => "TIGER",
                            "tiger/line" => "TIGER", "json" => "GeoJSON", "geojson" => "GeoJSON", "memory" => "MEM")
function Driver(name::AbstractString)
    n = get(DRIVER_ALIASES, lowercase(name), name)
    d = with_gdal(() -> ccall((:GDALGetDriverByName, libgdal), Ptr{Cvoid}, (Cstring,), n))
    d == C_NULL && throw(DataSourceError("Could not initialize GDAL/OGR Driver on input: $name"))
    Driver(gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), d)), Val(:known))
end
function Driver(i::Integer)
    0 <= i < driver_count() || throw(DataSourceError("Could not initialize GDAL/OGR Driver on input: $i"))
    d = with_gdal(() -> ccall((:GDALGetDriver, libgdal), Ptr{Cvoid}, (Cint,), i))
    Driver(gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), d)), Val(:known))
end
Driver(x) = throw(DataSourceError("Unrecognized input type for GDAL/OGR Driver: $(typeof(x))"))
"How many drivers GDAL has (Django's `Driver.driver_count()`)."
driver_count() = Int(with_gdal(() -> ccall((:GDALGetDriverCount, libgdal), Cint, ())))
Base.print(io::IO, d::Driver) = print(io, d.name)
Base.show(io::IO, d::Driver) = print(io, d.name)
