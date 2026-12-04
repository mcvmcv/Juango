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

const OGR_KIND_NUM = Dict(Point => 1, LineString => 2, Polygon => 3, MultiPoint => 4, MultiLineString => 5, MultiPolygon => 6, GeometryCollection => 7,
                          CircularString => 8, CompoundCurve => 9, CurvePolygon => 10, MultiCurve => 11, MultiSurface => 12)
"A geometry's OGR type (Django's `OGRGeometry.geom_type`): Point25D for 3D, PointM, PointZM with measures."
function ogr_geom_type(g::Geometry)
    k = ogr_kind_num(g)
    z, m = ogr_hasz(g), ogr_hasm(g)
    OGRGeomType(m ? (z ? 3000 : 2000) + k : z ? (k <= 7 ? OGR_WKB25BIT + k : 1000 + k) : k)
end
ogr_kind_num(g::Geometry) = OGR_KIND_NUM[typeof(g)]
# (an empty geometry keeps its dimensions; a collection has them when its members do)
ogr_hasz(g::Union{Point,LineString,Polygon,CircularString}) = g.z !== nothing
ogr_hasz(g::Geometry) = hasz(g)
ogr_hasm(g::Union{Point,LineString,Polygon,CircularString}) = g.m !== nothing
ogr_hasm(g::Geometry) = hasm(g)

# --- GDAL's WKT and WKB ---------------------------------------------------------------------------------------------

ogr_num(x::Float64) = (s = @sprintf("%.15g", x); s == "-0" ? "0" : s)
function ogr_coords(cs, zs, ms)
    join([join(filter(!isnothing, (ogr_num(c[1]), ogr_num(c[2]), zs === nothing ? nothing : ogr_num(zs[i]), ms === nothing ? nothing : ogr_num(ms[i]))), " ")
          for (i, c) in enumerate(cs)], ",")
end
ogr_wkt_body(g::Point) = "(" * ogr_coords([(g.x, g.y)], g.z === nothing ? nothing : [g.z], g.m === nothing ? nothing : [g.m]) * ")"
ogr_wkt_body(g::Union{LineString,CircularString}) = "(" * ogr_coords(g.coords, g.z, g.m) * ")"
ogr_wkt_body(g::Union{CompoundCurve,CurvePolygon,MultiCurve,MultiSurface}) =
    "(" * join([x isa Union{LineString,Polygon} ? ogr_wkt_body(x) : ogr_wkt(x) for x in g.geoms], ",") * ")"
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
    tag = ogr_hasm(g) ? (ogr_hasz(g) ? " ZM" : " M") : ogr_hasz(g) && ogr_kind_num(g) > 7 ? " Z" : ""   # (curves: ISO's Z tag)
    isempty(g) && return geom_type(g) * (ogr_hasz(g) && !ogr_hasm(g) ? " Z" : tag) * " EMPTY"
    geom_type(g) * tag * " " * ogr_wkt_body(g)
end
"GDAL's EWKT: `SRID=4326;` and its WKT (Django's `OGRGeometry.ewkt`; no SRID prefix for SRID 0)."
ogr_ewkt(g::Geometry) = g.srid == 0 ? ogr_wkt(g) : "SRID=$(g.srid);" * ogr_wkt(g)

function ogr_write_wkb(io, g::Geometry)
    write(io, 0x01)
    k, z, m = ogr_kind_num(g), ogr_hasz(g), ogr_hasm(g)
    write(io, htol(m ? UInt32((z ? 3000 : 2000) + k) : z && k > 7 ? UInt32(1000 + k) : UInt32(k) | (z ? 0x80000000 : 0x00000000)))
    if g isa GeomParts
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
function gml_geometry(e, srid, dim, depth = 0)
    t = kml_tag(e)
    # (nested no deeper than WKT's collections may be, #398: the walk recurses)
    depth > MAX_GEOM_COLLECTIONS && throw(ArgumentError("GML geometry nested more than $MAX_GEOM_COLLECTIONS deep"))
    srid = gml_srid(e, srid)
    dim = parse(Int, get(e.attrs, "srsDimension", string(dim)))
    ring(x) = (lr = x === nothing ? nothing : kml_kid(x, "LinearRing"); lr === nothing ? Any[] : gml_points(lr, dim))
    if t == "Point"
        ps = gml_points(e, dim)
        isempty(ps) ? Point(NaN, NaN, nothing, srid) : Point(ps[1]; srid = srid)
    elseif t in ("LineString", "LinearRing", "Curve")
        t == "Curve" ? line_merge(GeometryCollection(Geometry[gml_geometry(s, srid, dim, depth + 1) for x in xml_kids(e, "segments") for s in gml_member_kids(x)], srid)) :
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
            append!(parts, [gml_geometry(x, srid, dim, depth + 1) for x in gml_member_kids(m)])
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

const GML_GEOMETRY_TAGS = ("Point", "LineString", "LinearRing", "Curve", "Polygon", "MultiPoint", "MultiLineString", "MultiCurve",
                           "MultiPolygon", "MultiSurface", "MultiGeometry", "Surface")
"The GML geometry inside a feature's property element, if it holds one."
gml_geom_child(e) = (k = findfirst(c -> c isa XMLElement && kml_tag(c) in GML_GEOMETRY_TAGS, e.children); k === nothing ? nothing : e.children[k])
"OGR's type for a GML property from its texts: integers, reals, else strings (an empty text is unset)."
function gml_field_type(vals)
    vs = [v for v in vals if v !== nothing && !isempty(v)]
    isempty(vs) && return :OFTString
    all(v -> tryparse(Int, v) !== nothing, vs) && return all(v -> abs(parse(Int, v)) <= typemax(Int32), vs) ? :OFTInteger : :OFTInteger64
    all(v -> tryparse(Float64, v) !== nothing, vs) && return :OFTReal
    :OFTString
end
"""
A GML file (`.gml`) as GDAL's GML driver reads it: a feature collection's members (featureMember, featureMembers,
WFS 2's member), a layer for each kind of feature (its element's name), each simple child element a field (OFTInteger,
OFTReal or OFTString, from the values) and the first property holding a GML geometry the geometry. A feature's fid is
the number ending its gml:id (`places.3` is 3), else its place from 0.
"""
function read_gml(path)
    root = try
        parse_xml(read(path, String))
    catch e
        throw(DataSourceError("Could not parse '$path' as GML: $(sprint(showerror, e))"))
    end
    feats = XMLElement[]
    for m in root.children
        m isa XMLElement || continue
        t = kml_tag(m)
        if t in ("featureMember", "member")
            append!(feats, [c for c in m.children if c isa XMLElement])
        elseif t == "featureMembers"
            append!(feats, [c for c in m.children if c isa XMLElement])
        end
    end
    isempty(feats) && kml_tag(root) != "FeatureCollection" && throw(DataSourceError("'$path' isn't a GML feature collection"))
    order = String[]
    groups = Dict{String,Vector{XMLElement}}()
    for f in feats
        n = kml_tag(f)
        haskey(groups, n) || (push!(order, n); groups[n] = XMLElement[])
        push!(groups[n], f)
    end
    layers = Layer[]
    for n in order
        fs = groups[n]
        names = String[]
        for f in fs, c in f.children
            c isa XMLElement && gml_geom_child(c) === nothing && kml_tag(c) != "boundedBy" && !(kml_tag(c) in names) && push!(names, kml_tag(c))
        end
        text(f, name) = (k = findfirst(c -> c isa XMLElement && kml_tag(c) == name, f.children); k === nothing ? nothing : String(strip(xml_text(f.children[k]))))
        types = Symbol[gml_field_type([text(f, nm) for f in fs]) for nm in names]
        defs = OGRFieldDef[OGRFieldDef(nm, t, 0, 0) for (nm, t) in zip(names, types)]
        out = Feature[]
        srid = nothing
        for (i, f) in enumerate(fs)
            g = nothing
            for c in f.children
                c isa XMLElement || continue
                ge = gml_geom_child(c)
                ge === nothing && continue
                g = gml_geometry(ge, 0, 2)
                srid === nothing && haskey(ge.attrs, "srsName") && (srid = g.srid)
                break
            end
            id = something(get(f.attrs, "gml:id", nothing), get(f.attrs, "fid", nothing), Some(nothing))
            m = id === nothing ? nothing : match(r"(\d+)$", id)
            vals = Any[(v = text(f, nm); v === nothing || isempty(v) ? nothing : t === :OFTString ? v : t === :OFTReal ? parse(Float64, v) : parse(Int, v))
                       for (nm, t) in zip(names, types)]
            push!(out, Feature(m === nothing ? i - 1 : parse(Int, m[1]), defs, vals, g))
        end
        srid === nothing || (out = [Feature(f.fid, f.fields, f.values, f.geom === nothing ? nothing : with_srid(f.geom, srid)) for f in out])
        gs = Set(geom_type(f.geom) for f in out if f.geom !== nothing)
        push!(layers, Layer(n, length(gs) == 1 ? only(gs) : isempty(gs) ? "NONE" : "UNKNOWN",
                            any(f -> f.geom !== nothing, out) && all(f -> f.geom === nothing || hasz(f.geom), out), defs, nothing, srid, out, nothing))
    end
    isempty(layers) && throw(DataSourceError("'$path' holds no features"))
    layers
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

# --- curves: as lines, and back -------------------------------------------------------------------------------------

"The points of the arc through a, b and c, in steps of at most `step` degrees (GDAL's default 4°): straight if they're in a line."
function arc_points(a, b, c, za, zb, zc, step)
    if a == c && a != b                                          # a whole circle, a-b its diameter (as PostGIS's)
        ux, uy = (a[1] + b[1]) / 2, (a[2] + b[2]) / 2
        r, t0 = hypot(a[1] - ux, a[2] - uy), atan(a[2] - uy, a[1] - ux)
        n = max(4, ceil(Int, 360 / step))
        ps = [(ux + r * cos(t0 + 2π * k / n), uy + r * sin(t0 + 2π * k / n)) for k in 0:n]
        ps[1] = ps[end] = a
        return (ps, za === nothing ? nothing : [k / n <= 0.5 ? za + (zb - za) * 2k / n : zb + (zc - zb) * (2k / n - 1) for k in 0:n])
    end
    d = 2 * (a[1] * (b[2] - c[2]) + b[1] * (c[2] - a[2]) + c[1] * (a[2] - b[2]))
    abs(d) < 1e-12 * max(1.0, abs(a[1]) + abs(a[2])) && return ([a, c], za === nothing ? nothing : [za, zc])
    ux = ((a[1]^2 + a[2]^2) * (b[2] - c[2]) + (b[1]^2 + b[2]^2) * (c[2] - a[2]) + (c[1]^2 + c[2]^2) * (a[2] - b[2])) / d
    uy = ((a[1]^2 + a[2]^2) * (c[1] - b[1]) + (b[1]^2 + b[2]^2) * (a[1] - c[1]) + (c[1]^2 + c[2]^2) * (b[1] - a[1])) / d
    r = hypot(a[1] - ux, a[2] - uy)
    t0, t1, t2 = atan(a[2] - uy, a[1] - ux), atan(b[2] - uy, b[1] - ux), atan(c[2] - uy, c[1] - ux)
    ccw = cross(a, b, c) > 0                                     # (which way round, by the middle point)
    sweep(x, y) = ccw ? mod(y - x, 2π) : -mod(x - y, 2π)
    total = sweep(t0, t2)
    n = max(2, ceil(Int, abs(total) / deg2rad(step)))
    ps = [(ux + r * cos(t0 + total * k / n), uy + r * sin(t0 + total * k / n)) for k in 0:n]
    ps[1], ps[end] = a, c
    zs = za === nothing ? nothing : begin
        f1 = sweep(t0, t1) / total
        [k / n <= f1 ? za + (zb - za) * (k / n) / f1 : zb + (zc - zb) * (k / n - f1) / (1 - f1) for k in 0:n]
    end
    (ps, zs)
end
function linear_coords(g::CircularString, step)
    cs, zs = Coord[], g.z === nothing ? nothing : Float64[]
    for i in 1:2:length(g.coords)-2
        ps, pz = arc_points(g.coords[i], g.coords[i+1], g.coords[i+2], (g.z === nothing ? (nothing, nothing, nothing) : (g.z[i], g.z[i+1], g.z[i+2]))..., step)
        append!(cs, isempty(cs) ? ps : ps[2:end])
        zs === nothing || append!(zs, isempty(zs) ? pz : pz[2:end])
    end
    cs, zs
end
linear_coords(g::LineString, step) = (g.coords, g.z)
function linear_coords(g::CompoundCurve, step)
    cs, zs = Coord[], nothing
    for x in g.geoms
        c, z = linear_coords(x, step)
        z !== nothing && zs === nothing && (zs = Float64[])
        append!(cs, isempty(cs) ? c : c[2:end])
        zs === nothing || z === nothing || append!(zs, length(zs) == 0 ? z : z[2:end])
    end
    cs, zs
end
"""
    get_linear_geometry(g; step = 4)

The geometry with its arcs as lines (Django's `OGRGeometry.get_linear_geometry`, GDAL's `getLinearGeometry`): a
CircularString or CompoundCurve becomes a LineString, a CurvePolygon a Polygon, a MultiCurve a MultiLineString, a
MultiSurface a MultiPolygon, each arc in steps of at most `step` degrees. Geometries without curves come back as they are.
"""
get_linear_geometry(g::Geometry; step::Real = 4) = g
get_linear_geometry(g::Union{CircularString,CompoundCurve}; step::Real = 4) = (c = linear_coords(g, step); LineString(c[1], c[2], g.srid))
function get_linear_geometry(g::CurvePolygon; step::Real = 4)
    rs = [linear_coords(r, step) for r in g.geoms]
    Polygon([r[1] for r in rs], all(r -> r[2] !== nothing, rs) && !isempty(rs) ? Vector{Float64}[r[2] for r in rs] : nothing, g.srid)
end
get_linear_geometry(g::MultiCurve; step::Real = 4) = MultiLineString(LineString[get_linear_geometry(x; step) for x in g.geoms], g.srid)
get_linear_geometry(g::MultiSurface; step::Real = 4) = MultiPolygon(Polygon[get_linear_geometry(x; step) for x in g.geoms], g.srid)
get_linear_geometry(g::GeometryCollection; step::Real = 4) = GeometryCollection(Geometry[get_linear_geometry(x; step) for x in g.geoms], g.srid)

"The circle through three points: centre and radius (nothing when they're in a line)."
function circle3(a, b, c)
    d = 2 * (a[1] * (b[2] - c[2]) + b[1] * (c[2] - a[2]) + c[1] * (a[2] - b[2]))
    abs(d) < 1e-12 * max(1.0, hypot(b[1] - a[1], b[2] - a[2])^2) && return nothing
    ux = ((a[1]^2 + a[2]^2) * (b[2] - c[2]) + (b[1]^2 + b[2]^2) * (c[2] - a[2]) + (c[1]^2 + c[2]^2) * (a[2] - b[2])) / d
    uy = ((a[1]^2 + a[2]^2) * (c[1] - b[1]) + (b[1]^2 + b[2]^2) * (a[1] - c[1]) + (c[1]^2 + c[2]^2) * (b[1] - a[1])) / d
    ((ux, uy), hypot(a[1] - ux, a[2] - uy))
end
"""
    get_curve_geometry(g)

The geometry with runs of points along circular arcs as arcs (Django's `OGRGeometry.get_curve_geometry`, GDAL's
`getCurveGeometry`): a LineString whose points (five or more, at even angles) lie on a circle becomes a CircularString
through its first, middle and last; arcs between straight parts make a CompoundCurve; a Polygon's rings likewise
(a CurvePolygon). Geometries without such runs come back as they are.
"""
get_curve_geometry(g::Geometry) = g
function get_curve_geometry(g::LineString)
    cs = g.coords
    n = length(cs)
    parts = Geometry[]
    run = Int[]                                          # (indexes of a straight stretch not yet written)
    flush_line!(k) = (length(run) >= 1 && run[end] != k && push!(run, k); length(run) >= 2 && push!(parts, LineString(cs[run], nothing, g.srid)); empty!(run))
    i = 1
    while i <= n
        j = i
        if i + 4 <= n && (circ = circle3(cs[i], cs[i+1], cs[i+2])) !== nothing
            (u, r), turn = circ, sign(cross(cs[i], cs[i+1], cs[i+2]))
            ang(p, q) = abs(rem2pi(atan(q[2] - u[2], q[1] - u[1]) - atan(p[2] - u[2], p[1] - u[1]), RoundNearest))
            step = ang(cs[i], cs[i+1])
            j = i + 1
            while j + 1 <= n && abs(hypot(cs[j+1][1] - u[1], cs[j+1][2] - u[2]) - r) <= 1e-6 * r &&
                  sign(cross(cs[j-1], cs[j], cs[j+1])) == turn && abs(ang(cs[j], cs[j+1]) - step) <= 1e-3 * step + 1e-9
                j += 1
            end
        end
        if j - i + 1 >= 5
            flush_line!(i)
            push!(parts, CircularString([cs[i], cs[(i + j) ÷ 2], cs[j]], nothing, g.srid))
            i = j
            i == n && break
            push!(run, i)
            i += 1
        else
            push!(run, i)
            i += 1
        end
    end
    flush_line!(n)
    any(p -> p isa CircularString, parts) || return g
    length(parts) == 1 ? parts[1] : CompoundCurve(parts, g.srid)
end
function get_curve_geometry(g::Polygon)
    rs = Geometry[get_curve_geometry(LineString(r, nothing, g.srid)) for r in g.rings]
    any(has_curve, rs) ? CurvePolygon(rs, g.srid) : g
end
"GeoJSON has no curves: a curved geometry's GeoJSON is its linear one's (as GDAL writes it)."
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

A data source driver Juango has (Django's `gdal.Driver`): "ESRI Shapefile", "GeoJSON", "CSV", "GPKG", "KML",
"GML", "OGR_VRT" and, for rasters, "MEM". GDAL's aliases work ("shp", "shape", "esri"). `driver_count()`; an index from 0.
"""
struct Driver
    name::String
    Driver(n::String, ::Val{:known}) = new(n)
end
const JUANGO_DRIVERS = ["ESRI Shapefile", "GeoJSON", "CSV", "GPKG", "KML", "GML", "OGR_VRT", "MEM"]
const DRIVER_ALIASES = Dict("esri" => "ESRI Shapefile", "shp" => "ESRI Shapefile", "shape" => "ESRI Shapefile", "json" => "GeoJSON",
                            "geojson" => "GeoJSON", "gpkg" => "GPKG", "geopackage" => "GPKG", "kmz" => "KML", "vrt" => "OGR_VRT", "memory" => "MEM")
function Driver(name::AbstractString)
    k = lowercase(name)
    haskey(DRIVER_ALIASES, k) && return Driver(DRIVER_ALIASES[k], Val(:known))
    i = findfirst(d -> lowercase(d) == k, JUANGO_DRIVERS)
    i === nothing && throw(DataSourceError("Could not initialize GDAL/OGR Driver on input: $name"))
    Driver(JUANGO_DRIVERS[i], Val(:known))
end
function Driver(i::Integer)
    0 <= i < length(JUANGO_DRIVERS) || throw(DataSourceError("Could not initialize GDAL/OGR Driver on input: $i"))
    Driver(JUANGO_DRIVERS[i+1], Val(:known))
end
Driver(x) = throw(DataSourceError("Unrecognized input type for GDAL/OGR Driver: $(typeof(x))"))
"How many drivers Juango has (Django's `Driver.driver_count()`)."
driver_count() = length(JUANGO_DRIVERS)
Base.print(io::IO, d::Driver) = print(io, d.name)
Base.show(io::IO, d::Driver) = print(io, d.name)
