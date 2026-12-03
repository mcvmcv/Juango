# GIS: GDAL/OGR's views of a geometry (Django's django.contrib.gis.gdal OGRGeometry, OGRGeomType), in plain Julia ----
#
#     OGRGeomType("point"); OGRGeomType(3) == "Polygon"; ogr_geom_type(g).name   # "Point25D", "PointM", ...
#     ogr_wkt(g)          # GDAL's WKT: "LINESTRING (30 10,10 30)", "POINT (1 2 3)", "POINT ZM (1 2 3 4)"
#     ogr_wkb(g)          # GDAL's WKB: 2.5D flag for Z, ISO codes with M
#     gml(g); from_gml(s) # GML 2 out (GDAL's), GML 2 or 3 in
#     from_bbox((xmin, ymin, xmax, ymax))
#
# Juango has one kind of geometry value: these functions give what Django's OGRGeometry would for it.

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

const OGR_KIND_NUM = Dict(Point => 1, LineString => 2, Polygon => 3, MultiPoint => 4, MultiLineString => 5, MultiPolygon => 6, GeometryCollection => 7)
"A geometry's OGR type (Django's `OGRGeometry.geom_type`): Point25D for 3D, PointM, PointZM with measures."
function ogr_geom_type(g::Geometry)
    k = ogr_kind_num(g)
    z, m = ogr_hasz(g), ogr_hasm(g)
    OGRGeomType(m ? (z ? 3000 : 2000) + k : z ? (k <= 7 ? OGR_WKB25BIT + k : 1000 + k) : k)
end
ogr_kind_num(g::Geometry) = OGR_KIND_NUM[typeof(g)]
# (an empty geometry keeps its dimensions; a collection has them when its members do)
ogr_hasz(g::Union{Point,LineString,Polygon}) = g.z !== nothing
ogr_hasz(g::Geometry) = hasz(g)
ogr_hasm(g::Union{Point,LineString,Polygon}) = g.m !== nothing
ogr_hasm(g::Geometry) = hasm(g)

# --- GDAL's WKT and WKB ---------------------------------------------------------------------------------------------

ogr_num(x::Float64) = (s = @sprintf("%.15g", x); s == "-0" ? "0" : s)
function ogr_coords(cs, zs, ms)
    join([join(filter(!isnothing, (ogr_num(c[1]), ogr_num(c[2]), zs === nothing ? nothing : ogr_num(zs[i]), ms === nothing ? nothing : ogr_num(ms[i]))), " ")
          for (i, c) in enumerate(cs)], ",")
end
ogr_wkt_body(g::Point) = "(" * ogr_coords([(g.x, g.y)], g.z === nothing ? nothing : [g.z], g.m === nothing ? nothing : [g.m]) * ")"
ogr_wkt_body(g::LineString) = "(" * ogr_coords(g.coords, g.z, g.m) * ")"
ogr_wkt_body(g::Polygon) = "(" * join(["(" * ogr_coords(r, g.z === nothing ? nothing : g.z[i], g.m === nothing ? nothing : g.m[i]) * ")" for (i, r) in enumerate(g.rings)], ",") * ")"
ogr_wkt_body(g::MultiPoint) = "(" * join([ogr_coords([(p.x, p.y)], p.z === nothing ? nothing : [p.z], p.m === nothing ? nothing : [p.m]) for p in g.geoms], ",") * ")"
ogr_wkt_body(g::Union{MultiLineString,MultiPolygon}) = "(" * join([ogr_wkt_body(x) for x in g.geoms], ",") * ")"
ogr_wkt_body(g::GeometryCollection) = "(" * join([ogr_wkt(x) for x in g.geoms], ",") * ")"
"""
    ogr_wkt(g::Geometry)

The geometry as GDAL writes WKT (Django's `OGRGeometry.wkt`): no space after commas, 3D without a Z tag
(`POINT (1 2 3)`), `M` and `ZM` tags with measures.
"""
function ogr_wkt(g::Geometry)
    tag = ogr_hasm(g) ? (ogr_hasz(g) ? " ZM" : " M") : ""
    isempty(g) && return geom_type(g) * (ogr_hasz(g) && !ogr_hasm(g) ? " Z" : tag) * " EMPTY"
    geom_type(g) * tag * " " * ogr_wkt_body(g)
end
"GDAL's EWKT: `SRID=4326;` and its WKT (Django's `OGRGeometry.ewkt`; no SRID prefix for SRID 0)."
ogr_ewkt(g::Geometry) = g.srid == 0 ? ogr_wkt(g) : "SRID=$(g.srid);" * ogr_wkt(g)

function ogr_write_wkb(io, g::Geometry)
    write(io, 0x01)
    k, z, m = ogr_kind_num(g), ogr_hasz(g), ogr_hasm(g)
    write(io, htol(m ? UInt32((z ? 3000 : 2000) + k) : UInt32(k) | (z ? 0x80000000 : 0x00000000)))
    if g isa Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection}
        write(io, htol(UInt32(length(g.geoms))))
        foreach(x -> ogr_write_wkb(io, x), g.geoms)
    else
        write_wkb_body(io, g)
    end
end
"""
    ogr_wkb(g::Geometry) -> Vector{UInt8}

The geometry as GDAL writes WKB (Django's `OGRGeometry.wkb`): little-endian, the 2.5D flag for Z, ISO codes (2001,
3001, ...) with measures. `bytes2hex(ogr_wkb(g))` is its `hex`.
"""
ogr_wkb(g::Geometry) = (io = IOBuffer(); ogr_write_wkb(io, g); take!(io))

"""
    from_bbox((xmin, ymin, xmax, ymax); srid = 4326)

The polygon of a bounding box (Django's `OGRGeometry.from_bbox` and `Polygon.from_bbox`).
"""
function from_bbox(bbox; srid::Integer = 4326)
    x0, y0, x1, y1 = Float64.(collect(bbox))
    Polygon([(x0, y0), (x0, y1), (x1, y1), (x1, y0), (x0, y0)]; srid = srid)
end

# --- GML ------------------------------------------------------------------------------------------------------------

gml_coords(cs, zs = nothing) = join([fmtnum(c[1]) * "," * fmtnum(c[2]) * (zs === nothing ? "" : "," * fmtnum(zs[i])) for (i, c) in enumerate(cs)], " ")
gml_ring(r, zs) = "<gml:LinearRing><gml:coordinates>" * gml_coords(r, zs) * "</gml:coordinates></gml:LinearRing>"
"""
    gml(g::Geometry)

The geometry as GML 2, as GDAL writes it (Django's `OGRGeometry.gml`): `<gml:Point><gml:coordinates>110,130</gml:coordinates></gml:Point>`.
"""
gml(g::Point) = "<gml:Point><gml:coordinates>" * (isempty(g) ? "" : gml_coords([(g.x, g.y)], g.z === nothing ? nothing : [g.z])) * "</gml:coordinates></gml:Point>"
gml(g::LineString) = "<gml:LineString><gml:coordinates>" * gml_coords(g.coords, g.z) * "</gml:coordinates></gml:LineString>"
gml(g::Polygon) = "<gml:Polygon>" * join([(i == 1 ? "<gml:outerBoundaryIs>" : "<gml:innerBoundaryIs>") * gml_ring(r, g.z === nothing ? nothing : g.z[i]) *
                                          (i == 1 ? "</gml:outerBoundaryIs>" : "</gml:innerBoundaryIs>") for (i, r) in enumerate(g.rings)]) * "</gml:Polygon>"
gml(g::MultiPoint) = "<gml:MultiPoint>" * join("<gml:pointMember>" * gml(p) * "</gml:pointMember>" for p in g.geoms) * "</gml:MultiPoint>"
gml(g::MultiLineString) = "<gml:MultiLineString>" * join("<gml:lineStringMember>" * gml(l) * "</gml:lineStringMember>" for l in g.geoms) * "</gml:MultiLineString>"
gml(g::MultiPolygon) = "<gml:MultiPolygon>" * join("<gml:polygonMember>" * gml(p) * "</gml:polygonMember>" for p in g.geoms) * "</gml:MultiPolygon>"
gml(g::GeometryCollection) = "<gml:MultiGeometry>" * join("<gml:geometryMember>" * gml(x) * "</gml:geometryMember>" for x in g.geoms) * "</gml:MultiGeometry>"

"A GML element's points: <coordinates> (x,y[,z] by spaces), <pos>, <posList> (srsDimension numbers each) or <coord>s."
function gml_points(e, dim)
    c = kml_kid(e, "coordinates")
    if c !== nothing
        dec, cs, ts = get(c.attrs, "decimal", "."), get(c.attrs, "cs", ","), get(c.attrs, "ts", " ")
        pts = Any[]
        for t in split(strip(xml_text(c)), ts == " " ? r"\s+" : ts; keepempty = false)
            push!(pts, Tuple(parse(Float64, replace(x, dec => ".")) for x in split(strip(t), cs)))
        end
        return pts
    end
    pl = kml_kid(e, "posList")
    if pl !== nothing
        d = parse(Int, get(pl.attrs, "srsDimension", string(dim)))
        v = parse.(Float64, split(strip(xml_text(pl))))
        return Any[Tuple(v[i:i+d-1]) for i in 1:d:length(v)-d+1]
    end
    ps = xml_kids(e, "pos")
    isempty(ps) || return Any[Tuple(parse.(Float64, split(strip(xml_text(p))))) for p in ps]
    cs = xml_kids(e, "coord")
    Any[Tuple(parse(Float64, xml_text(kml_kid(k, a))) for a in ("X", "Y", "Z") if kml_kid(k, a) !== nothing) for k in cs]
end
function gml_srid(e, default)
    n = get(e.attrs, "srsName", nothing)
    n === nothing && return default
    m = match(r"(?:EPSG|epsg)(?:/0/|::|:|\.xml#)(\d+)$", n)
    m === nothing ? default : parse(Int, m[1])
end
gml_member_kids(e) = [c for c in e.children if c isa XMLElement]
function gml_geometry(e, srid, dim)
    t = kml_tag(e)
    srid = gml_srid(e, srid)
    dim = parse(Int, get(e.attrs, "srsDimension", string(dim)))
    ring(x) = (lr = x === nothing ? nothing : kml_kid(x, "LinearRing"); lr === nothing ? Any[] : gml_points(lr, dim))
    if t == "Point"
        ps = gml_points(e, dim)
        isempty(ps) ? Point(NaN, NaN, nothing, srid) : Point(ps[1]; srid = srid)
    elseif t in ("LineString", "LinearRing", "Curve")
        t == "Curve" ? line_merge(GeometryCollection(Geometry[gml_geometry(s, srid, dim) for x in xml_kids(e, "segments") for s in gml_member_kids(x)], srid)) :
                       LineString(gml_points(e, dim); srid = srid)
    elseif t == "LineStringSegment"
        LineString(gml_points(e, dim); srid = srid)
    elseif t in ("Polygon", "PolygonPatch")
        outer = something(kml_kid(e, "outerBoundaryIs"), kml_kid(e, "exterior"), Some(nothing))
        rs = Any[ring(outer)]
        append!(rs, [ring(x) for x in vcat(xml_kids(e, "innerBoundaryIs"), xml_kids(e, "interior"))])
        isempty(rs[1]) ? Polygon(Vector{Coord}[], srid) : Polygon(rs; srid = srid)
    elseif t in ("MultiPoint", "MultiLineString", "MultiCurve", "MultiPolygon", "MultiSurface", "MultiGeometry")
        parts = Geometry[]
        for m in gml_member_kids(e)
            mt = kml_tag(m)
            endswith(mt, "Member") || endswith(mt, "Members") || continue
            append!(parts, [gml_geometry(x, srid, dim) for x in gml_member_kids(m)])
        end
        t == "MultiPoint" ? MultiPoint(Point[p for p in parts], srid) :
        t in ("MultiLineString", "MultiCurve") ? MultiLineString(LineString[p for p in parts], srid) :
        t in ("MultiPolygon", "MultiSurface") ? MultiPolygon(Polygon[p for p in parts], srid) : GeometryCollection(parts, srid)
    else
        throw(ArgumentError("unsupported GML geometry <$(e.tag)>"))
    end
end
"""
    from_gml(s; srid = 0)

A geometry from GML 2 or 3 (Django's `OGRGeometry.from_gml`): Point, LineString, LinearRing, Curve, Polygon (with
outerBoundaryIs/innerBoundaryIs or exterior/interior), MultiPoint, MultiLineString, MultiCurve, MultiPolygon,
MultiSurface and MultiGeometry, from <coordinates>, <pos>, <posList> or <coord>. An `srsName` with an EPSG code sets
the SRID.
"""
function from_gml(s::AbstractString; srid::Integer = 0)
    root = try
        parse_xml(s)
    catch e
        throw(ArgumentError("invalid GML: $(sprint(showerror, e))"))
    end
    gml_geometry(root, Int(srid), 2)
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
