# GIS: reading vector data (shapefiles, GeoJSON, CSV, VRT, GeoPackage, KML, GML) and importing it into models, without GDAL ---------------
#
#     ds = DataSource("data/cities.shp")                     # Django's gdal.DataSource: layers of features
#     layer = ds[1]; length(layer); field_names(layer); geom_type(layer); layer.srid
#     for feat in layer  feat["Name"], feat.geom  end
#     lm = LayerMapping(City, "data/cities.shp", Dict("name" => "Name", "point" => "POINT"))
#     save!(lm; strict = true)                               # Django's LayerMapping(...).save()
#     print(ogrinspect("data/cities.shp", "City"))           # a model for the file (manage.jl ogrinspect)
#
# Django reads these through GDAL/OGR. Juango reads the formats people hand around in plain Julia: an ESRI
# shapefile (.shp with its .dbf attributes and .prj projection; a .dbf alone is a layer without geometries),
# GeoJSON, CSV (GDAL's CSV driver: text fields, a WKT column), GeoPackage (.gpkg, a SQLite database of feature
# tables), KML and KMZ (a layer for each folder of placemarks), GML feature collections and OGR's virtual
# format (.vrt: layers over those files, with PointFromColumns, WKT, WKB or the source's geometries). The field types are OGR's (:OFTInteger, :OFTInteger64, :OFTReal, :OFTString, :OFTDate,
# :OFTDateTime, :OFTTime, :OFTBinary), with GDAL's rules for a .dbf's numeric fields. Layers and features are
# indexed from 1, as Julia's arrays; a feature's `fid` is OGR's (from 0 in shapefiles and GeoJSON, 1 in CSV, the
# fid column's in a GeoPackage, from 0 in each KML layer, a GML feature's gml:id number).

"An error reading a data source (Django's `GDALException`): a missing or unreadable file, an unknown field."
struct DataSourceError <: Exception
    msg::String
end
Base.showerror(io::IO, e::DataSourceError) = print(io, "DataSourceError: ", e.msg)

"A layer's field (Django's `Field` of an OGR layer): its name, OGR type, width and precision."
struct OGRFieldDef
    name::String
    type::Symbol
    width::Int
    precision::Int
end

"A feature of a layer: OGR's `fid`, its field values (`feat[\"Name\"]`) and its geometry (`feat.geom`, or nothing)."
struct Feature
    fid::Int
    fields::Vector{OGRFieldDef}
    values::Vector{Any}
    geom::Union{Nothing,Geometry}
end

"""
A layer of a `DataSource` (Django's `Layer`): `name`, `geom_type` (\"POINT\", \"LINESTRING\", \"POLYGON\", ...,
\"NONE\" for a .dbf alone), `hasz` (OGR's 25D), `fields`, `srs_wkt` (the projection's WKT, or nothing), `srid` (its
EPSG code when Juango recognises it, see `identify_srid`), and its features. `set_spatial_filter!(layer, g)`
limits iteration to the features whose geometries meet `g` (a geometry or `(xmin, ymin, xmax, ymax)`).
"""
mutable struct Layer
    name::String
    geom_type::String
    hasz::Bool
    fields::Vector{OGRFieldDef}
    srs_wkt::Union{Nothing,String}
    srid::Union{Nothing,Int}
    features::Vector{Feature}
    spatial_filter::Union{Nothing,Geometry}
end

"""
    DataSource(path; encoding = "utf-8")

A shapefile (`.shp`, or a `.dbf` alone), a GeoJSON file (`.geojson`, `.json`), a CSV file, a GeoPackage (`.gpkg`), KML
(`.kml`, `.kmz`), GML (`.gml`) or a `.vrt` (OGR's virtual format, over those), as Django's `gdal.DataSource`: `ds.name` (the path), `ds.driver` (\"ESRI
Shapefile\", \"GeoJSON\", \"CSV\", \"GPKG\", \"KML\", \"GML\" or \"OGR_VRT\"), `length(ds)` layers, `ds[1]` or
`ds[\"name\"]`. A shapefile's text fields are decoded with `encoding` (\"utf-8\", \"latin-1\", \"cp1252\", \"ascii\").
"""
struct DataSource
    name::String
    driver::String
    layers::Vector{Layer}
    encoding::String
end

Base.length(ds::DataSource) = length(ds.layers)
Base.iterate(ds::DataSource, i = 1) = i > length(ds.layers) ? nothing : (ds.layers[i], i + 1)
function Base.getindex(ds::DataSource, i::Integer)
    1 <= i <= length(ds.layers) || throw(BoundsError(ds.layers, i))
    ds.layers[i]
end
function Base.getindex(ds::DataSource, name::AbstractString)
    i = findfirst(l -> l.name == name, ds.layers)
    i === nothing && throw(KeyError("Invalid OGR layer name given: $name."))
    ds.layers[i]
end
Base.show(io::IO, ds::DataSource) = print(io, ds.name, " (", ds.driver, ")")

"The features iteration sees: all of them, or those meeting the spatial filter."
active_features(l::Layer) = l.spatial_filter === nothing ? l.features :
    Feature[f for f in l.features if f.geom !== nothing && intersects(with_srid(f.geom, 0), with_srid(l.spatial_filter, 0))]
Base.length(l::Layer) = length(active_features(l))
Base.iterate(l::Layer, st = (active_features(l), 1)) = st[2] > length(st[1]) ? nothing : (st[1][st[2]], (st[1], st[2] + 1))
Base.eltype(::Type{Layer}) = Feature
function Base.getindex(l::Layer, i::Integer)
    1 <= i <= length(l.features) || throw(BoundsError(l.features, i))
    l.features[i]
end
Base.getindex(l::Layer, r::AbstractRange) = l.features[r]
Base.show(io::IO, l::Layer) = print(io, l.name)
"The names of a layer's (or a feature's) fields, in order."
field_names(l::Union{Layer,Feature}) = String[f.name for f in l.fields]
"Each field's OGR type (`:OFTString`, ...), in order."
field_types(l::Union{Layer,Feature}) = Symbol[f.type for f in l.fields]
geom_type(l::Layer) = l.geom_type
hasz(l::Layer) = l.hasz
"The layer's extent, `(xmin, ymin, xmax, ymax)` of its features' geometries (nothing without any)."
function extent(l::Layer)
    es = [extent(f.geom) for f in active_features(l) if f.geom !== nothing]
    filter!(!isnothing, es)
    isempty(es) ? nothing : (minimum(e[1] for e in es), minimum(e[2] for e in es), maximum(e[3] for e in es), maximum(e[4] for e in es))
end
"One field's values for every feature (Django's `Layer.get_fields`)."
function get_fields(l::Layer, name::AbstractString)
    i = findfirst(f -> f.name == name, l.fields)
    i === nothing && throw(DataSourceError("invalid field name: $name"))
    Any[f.values[i] for f in active_features(l)]
end
"Every feature's geometry (Django's `Layer.get_geoms`)."
get_geoms(l::Layer) = Any[f.geom for f in active_features(l)]
"""
    set_spatial_filter!(layer, g)

Iterate only over the features whose geometries meet `g`: a geometry, `(xmin, ymin, xmax, ymax)`, or nothing
for all of them again (Django's `Layer.spatial_filter`).
"""
function set_spatial_filter!(l::Layer, g)
    g === nothing && (l.spatial_filter = nothing; return l)
    if g isa Union{Tuple,AbstractVector}
        length(g) == 4 && all(x -> x isa Real, g) || throw(ArgumentError("a spatial filter's extent is (xmin, ymin, xmax, ymax)"))
        x0, y0, x1, y1 = Float64.(g)
        g = Polygon([(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)]; srid = something(l.srid, 0))
    end
    g isa Geometry || throw(ArgumentError("a spatial filter is a geometry or (xmin, ymin, xmax, ymax), not $(typeof(g))"))
    l.spatial_filter = g
    l
end

Base.length(f::Feature) = length(f.fields)
function Base.getindex(f::Feature, name::AbstractString)
    i = findfirst(x -> x.name == name, f.fields)
    i === nothing && throw(KeyError("Invalid OFT field name given: $name."))
    f.values[i]
end
function Base.getindex(f::Feature, i::Integer)
    1 <= i <= length(f.values) || throw(BoundsError(f.values, i))
    f.values[i]
end
Base.get(f::Feature, name::AbstractString, default) = (i = findfirst(x -> x.name == name, f.fields); i === nothing ? default : f.values[i])
Base.haskey(f::Feature, name::AbstractString) = any(x -> x.name == name, f.fields)
Base.iterate(f::Feature, i = 1) = i > length(f.fields) ? nothing : (f.fields[i].name => f.values[i], i + 1)
"A feature's field: its definition (name, OGR type, width, precision)."
ogr_field(f::Feature, name::AbstractString) = (i = findfirst(x -> x.name == name, f.fields); i === nothing ? throw(KeyError(name)) : f.fields[i])
geom_type(f::Feature) = f.geom === nothing ? "NONE" : geom_type(f.geom)
Base.show(io::IO, f::Feature) = print(io, "Feature FID ", f.fid)

function DataSource(path::AbstractString; encoding::AbstractString = "utf-8")
    decoder(encoding)                                  # (an unknown encoding fails here, as Django's LookupError)
    ext = lowercase(splitext(path)[2])
    isfile(path) || throw(DataSourceError("Could not open the datasource at '$path'"))
    ext in (".shp", ".dbf") && return DataSource(String(path), "ESRI Shapefile", [read_shapefile(path, encoding)], String(encoding))
    ext in (".geojson", ".json") && return DataSource(String(path), "GeoJSON", [read_geojson_layer(path)], String(encoding))
    ext == ".csv" && return DataSource(String(path), "CSV", [read_csv_layer(path)], String(encoding))
    ext == ".vrt" && return DataSource(String(path), "OGR_VRT", read_vrt(path, encoding), String(encoding))
    ext == ".gpkg" && return DataSource(String(path), "GPKG", read_gpkg(path), String(encoding))
    ext in (".kml", ".kmz") && return DataSource(String(path), "KML", read_kml(path), String(encoding))
    ext == ".gml" && return DataSource(String(path), "GML", read_gml(path), String(encoding))
    throw(DataSourceError("Could not open the datasource at '$path' (Juango reads shapefiles, GeoJSON, CSV, VRT, GeoPackages, KML and GML)"))
end

# --- text encodings of a .dbf -----------------------------------------------------------------------

const CP1252_HIGH = Char[0x20ac, 0xfffd, 0x201a, 0x0192, 0x201e, 0x2026, 0x2020, 0x2021, 0x02c6, 0x2030, 0x0160, 0x2039, 0x0152, 0xfffd, 0x017d, 0xfffd,
                         0xfffd, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, 0x02dc, 0x2122, 0x0161, 0x203a, 0x0153, 0xfffd, 0x017e, 0x0178]
"A function decoding bytes in `encoding` to a String (an unknown one throws ArgumentError, Python's LookupError)."
function decoder(encoding::AbstractString)
    e = replace(lowercase(encoding), "_" => "-")
    e in ("utf-8", "utf8") && return b -> String(copy(b))
    e in ("latin-1", "latin1", "iso-8859-1", "iso8859-1", "l1") && return b -> String(Char.(b))
    e in ("ascii", "us-ascii") && return b -> (all(<(0x80), b) ? String(copy(b)) : throw(ArgumentError("bytes that aren't ASCII")))
    e in ("cp1252", "windows-1252") && return b -> String([0x80 <= x <= 0x9f ? CP1252_HIGH[x - 0x7f] : Char(x) for x in b])
    throw(ArgumentError("unknown encoding: $encoding"))
end

# --- shapefiles ---------------------------------------------------------------------------------------

"OGR's type for a .dbf field (GDAL's rules: N/F without decimals is an integer below width 10, a 64-bit one below 19)."
function dbf_field_type(t::Char, width::Integer, dec::Integer)
    t in ('N', 'F') && return dec > 0 || width >= 19 ? :OFTReal : width < 10 ? :OFTInteger : :OFTInteger64
    t in ('I', '+') && return :OFTInteger
    t == 'O' && return :OFTReal
    t == 'D' && return :OFTDate
    t == 'L' && return :OFTInteger                 # (a logical: true, false or nothing)
    :OFTString
end

function dbf_value(def::OGRFieldDef, t::Char, raw::AbstractVector{UInt8}, decode)
    if t == 'C' || def.type === :OFTString
        s = rstrip(decode(raw), (' ', '\0'))
        return isempty(s) ? nothing : String(s)
    end
    s = strip(String(copy(raw)), (' ', '\0'))
    (isempty(s) || all(==('*'), s)) && return nothing
    if t == 'D'
        (s == "00000000" || length(s) != 8) && return nothing
        return Date(parse(Int, s[1:4]), parse(Int, s[5:6]), parse(Int, s[7:8]))
    end
    t == 'L' && return s[1] in "TtYy" ? true : s[1] in "FfNn" ? false : nothing
    def.type === :OFTReal && return something(tryparse(Float64, s), nothing)
    v = tryparse(Int64, s)
    v === nothing ? something(tryparse(Float64, s), nothing) : v
end

"A .dbf's fields and records (the deleted ones as nothing)."
function read_dbf(path, encoding)
    b = read(path)
    length(b) >= 32 || throw(DataSourceError("not a dBASE file: $path"))
    n = Int(reinterpret(UInt32, b[5:8])[1]); hl = Int(reinterpret(UInt16, b[9:10])[1]); rl = Int(reinterpret(UInt16, b[11:12])[1])
    defs, types, widths = OGRFieldDef[], Char[], Int[]
    i = 33
    while i + 31 <= length(b) && b[i] != 0x0d
        name = String(b[i:i+10][1:something(findfirst(==(0x00), b[i:i+10]), 12) - 1])
        t = Char(b[i+11]); w = Int(b[i+16]); d = Int(b[i+17])
        push!(defs, OGRFieldDef(name, dbf_field_type(t, w, d), w, d)); push!(types, t); push!(widths, w)
        i += 32
    end
    decode = decoder(encoding)
    # (#396) a record is the deletion flag and its fields, and there are no more records than the file holds: the header's
    # count and length aren't trusted (rl = 0 and n = 2^32 would otherwise loop four billion times)
    rl >= 1 + sum(widths; init = 0) || throw(DataSourceError("bad dBASE file (a record of $rl bytes for fields of $(sum(widths; init = 0))): $path"))
    n = min(n, max(length(b) - hl, 0) ÷ rl)
    recs = Union{Nothing,Vector{Any}}[]
    for r in 0:n-1
        off = hl + r * rl + 1
        off + rl - 1 <= length(b) || break
        if b[off] == UInt8('*')
            push!(recs, nothing)
            continue
        end
        p = off + 1
        vals = Any[]
        for (k, def) in enumerate(defs)
            push!(vals, dbf_value(def, types[k], view(b, p:p+widths[k]-1), decode))
            p += widths[k]
        end
        push!(recs, vals)
    end
    defs, recs
end

"A shapefile ring's signed area (negative: clockwise, an outer ring in a shapefile)."
ring_area(r) = 0.5 * sum(r[i][1] * r[mod1(i + 1, length(r))][2] - r[mod1(i + 1, length(r))][1] * r[i][2] for i in eachindex(r); init = 0.0)
function point_in_ring(p, r)
    inside = false
    j = length(r)
    for i in eachindex(r)
        (xi, yi), (xj, yj) = r[i], r[j]
        ((yi > p[2]) != (yj > p[2])) && p[1] < (xj - xi) * (p[2] - yi) / (yj - yi) + xi && (inside = !inside)
        j = i
    end
    inside
end

"""
A shapefile polygon's rings as polygons (OGR's organizePolygons, by containment): a ring inside an outer
ring is its hole, a ring inside a hole is a new outer ring (an island). One polygon, or a MultiPolygon.
"""
# Whether ring `inner` lies in ring `outer`: one of its vertices that isn't on `outer`'s boundary is inside (a vertex
# on it, a corner they share, says nothing); all of them on it: the same ring
function ring_within(inner, outer)
    for v in inner
        any(i -> on_segment(v, outer[i], outer[mod1(i + 1, length(outer))]), eachindex(outer)) && continue
        return point_in_ring(v, outer)
    end
    true
end

"""
A shapefile polygon's rings as GDAL's organizePolygons reads them (#397): clockwise rings are outer, counterclockwise
ones holes, each in the smallest outer ring it lies in (a hole in none is a polygon of its own). Rings all turning the same
way (a writer that ignored the rule): by containment, the largest first.
"""
function shp_polygons(rings::Vector{Vector{Coord}}, zs, srid)
    areas = [ring_area(r) for r in rings]
    shells, holes = [i for i in eachindex(rings) if areas[i] < 0], [i for i in eachindex(rings) if areas[i] > 0]
    isempty(shells) && !isempty(holes) && return shp_polygons_by_containment(rings, zs, srid)
    sort!(shells; by = i -> abs(areas[i]))                        # (the smallest shell first)
    owner = Dict{Int,Int}()
    for h in holes
        j = findfirst(s -> abs(areas[s]) > abs(areas[h]) && ring_within(rings[h], rings[s]), shells)
        j === nothing || (owner[h] = shells[j])
    end
    polys = Polygon[]
    for s in sort(shells; by = i -> -abs(areas[i]))
        idx = [s; [h for h in holes if get(owner, h, 0) == s]]
        push!(polys, Polygon(rings[idx], zs === nothing ? nothing : zs[idx], srid))
    end
    for h in holes                                                # (a hole in no shell: a polygon of its own)
        haskey(owner, h) || push!(polys, Polygon(rings[[h]], zs === nothing ? nothing : zs[[h]], srid))
    end
    isempty(polys) && return Polygon(Vector{Coord}[], srid)
    length(polys) == 1 ? polys[1] : MultiPolygon(polys, srid)
end
function shp_polygons_by_containment(rings::Vector{Vector{Coord}}, zs, srid)
    order = sortperm(rings; by = r -> -abs(ring_area(r)))
    parent = zeros(Int, length(rings)); outer = falses(length(rings))
    for (k, i) in enumerate(order)
        p = 0
        for j in Iterators.reverse(order[1:k-1])                 # (the smallest ring containing it)
            !isempty(rings[i]) && ring_within(rings[i], rings[j]) && (p = j; break)
        end
        parent[i] = p
        outer[i] = p == 0 || !outer[p]
    end
    polys = Polygon[]
    for i in order
        outer[i] || continue
        idx = [i; [h for h in order if parent[h] == i && !outer[h]]]
        push!(polys, Polygon(rings[idx], zs === nothing ? nothing : zs[idx], srid))
    end
    length(polys) == 1 ? polys[1] : MultiPolygon(polys, srid)
end

# (#396) a count from the file, checked against the bytes left: one record can't ask for gigabytes up front
function shp_count(io, n, size; reserved = 0)
    (0 <= n && Int(n) * size + reserved <= bytesavailable(io)) || throw(DataSourceError("bad shapefile record (a count of $n)"))
    Int(n)
end

function read_shp_geom(io, srid)
    t = ltoh(read(io, Int32))
    t == 0 && return nothing
    base = t in (1, 11, 21) ? 1 : t in (3, 13, 23) ? 3 : t in (5, 15, 25) ? 5 : t in (8, 18, 28) ? 8 :
           throw(DataSourceError("unsupported shapefile shape type $t"))
    z = t in (11, 13, 15, 18)
    if base == 1
        x, y = ltoh(read(io, Float64)), ltoh(read(io, Float64))
        return z ? Point(x, y, ltoh(read(io, Float64)), srid) : Point(x, y, nothing, srid)
    end
    skip(io, 32)                                                   # (the bounding box)
    if base == 8
        np = shp_count(io, ltoh(read(io, Int32)), 16)
        pts = [(ltoh(read(io, Float64)), ltoh(read(io, Float64))) for _ in 1:np]
        zv = z ? (skip(io, 16); [ltoh(read(io, Float64)) for _ in 1:np]) : nothing
        return MultiPoint(Point[Point(p[1], p[2], zv === nothing ? nothing : zv[k], srid) for (k, p) in enumerate(pts)], srid)
    end
    nparts_, np_ = ltoh(read(io, Int32)), ltoh(read(io, Int32))
    nparts = shp_count(io, nparts_, 4)
    np = shp_count(io, np_, 16; reserved = 4 * nparts)
    parts = [Int(ltoh(read(io, Int32))) for _ in 1:nparts]
    # (the parts' first points: in order, from 0, within the points)
    (isempty(parts) || (parts[1] == 0 && issorted(parts) && parts[end] <= np)) || throw(DataSourceError("bad shapefile record (its parts)"))
    pts = Coord[(ltoh(read(io, Float64)), ltoh(read(io, Float64))) for _ in 1:np]
    zv = z ? (skip(io, 16); Float64[ltoh(read(io, Float64)) for _ in 1:np]) : nothing
    ranges = [parts[k]+1:(k < nparts ? parts[k+1] : np) for k in 1:nparts]
    if base == 3
        ls = LineString[LineString(pts[r], zv === nothing ? nothing : zv[r], srid) for r in ranges]
        return length(ls) == 1 ? ls[1] : MultiLineString(ls, srid)
    end
    shp_polygons([pts[r] for r in ranges], zv === nothing ? nothing : [zv[r] for r in ranges], srid)
end

function read_shapefile(path, encoding)
    stem = splitext(path)[1]
    find(ext) = (p = stem * ext; isfile(p) ? p : (p = stem * uppercase(ext); isfile(p) ? p : nothing))
    dbf = find(".dbf"); shp = find(".shp"); prj = find(".prj"); shx = find(".shx")
    defs, recs = dbf === nothing ? (OGRFieldDef[], Union{Nothing,Vector{Any}}[]) : read_dbf(dbf, encoding)
    wkt = prj === nothing ? nothing : String(strip(read(prj, String)))
    srid = wkt === nothing ? nothing : identify_srid(wkt)
    geoms = Any[]
    gtype, z = "NONE", false
    if shp !== nothing
        bytes = read(shp)
        io = IOBuffer(bytes)
        seek(io, 32)
        st = ltoh(read(io, Int32))
        gtype = st in (1, 11, 21) ? "POINT" : st in (3, 13, 23) ? "LINESTRING" : st in (5, 15, 25) ? "POLYGON" :
                st in (8, 18, 28) ? "MULTIPOINT" : st == 0 ? "NONE" : "UNKNOWN"
        z = st in (11, 13, 15, 18)
        # where each record starts: the .shx index's offsets (as GDAL, which doesn't trust the records' own
        # lengths: some writers leave out the M values), else one record after another
        starts = Int[]
        if shx !== nothing
            x = read(shx)
            for k in 101:8:length(x)-7
                push!(starts, 2 * Int(ntoh(reinterpret(Int32, x[k:k+3])[1])))
            end
        else
            pos = 100
            while pos + 8 <= length(bytes)
                push!(starts, pos)
                len = 2 * Int(ntoh(reinterpret(Int32, bytes[pos+5:pos+8])[1]))
                len < 0 && break
                pos += 8 + len
            end
        end
        for st in starts
            st + 12 <= length(bytes) || (push!(geoms, nothing); continue)
            seek(io, st + 8)
            g = try
                read_shp_geom(io, something(srid, 0))
            catch e
                e isa Union{EOFError,BoundsError} || rethrow()
                throw(DataSourceError("bad shapefile record at byte $st: $path"))
            end
            push!(geoms, g)
        end
    end
    n = max(length(geoms), length(recs))
    feats = Feature[]
    for i in 1:n
        i <= length(recs) && recs[i] === nothing && continue           # (deleted)
        vals = i <= length(recs) ? recs[i] : Any[nothing for _ in defs]
        push!(feats, Feature(i - 1, defs, vals, i <= length(geoms) ? geoms[i] : nothing))
    end
    Layer(basename(stem), gtype, z, defs, wkt, srid, feats, nothing)
end

# --- GeoJSON ------------------------------------------------------------------------------------------

const OGR_DATETIME_RE = r"^(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d)(?::(\d\d)(?:\.(\d+))?)?(Z|[+-]\d\d:?\d\d)?$"
const OGR_TIME_RE = r"^(\d\d):(\d\d)(?::(\d\d)(?:\.(\d+))?)?$"
const OGR_DATE_RE = r"^\d{4}-\d\d-\d\d$"
"Milliseconds from a fraction of a second's digits (\"123\" is 123 ms, \"5\" is 500)."
frac_ms(s) = s === nothing ? 0 : round(Int, parse(Float64, "0." * s) * 1000)
"A GeoJSON date/time string as a DateTime in UTC (OGR's OFTDateTime; the offset, if any, applied)."
function ogr_datetime(s)
    m = match(OGR_DATETIME_RE, s)
    dt = DateTime(parse(Int, m[1]), parse(Int, m[2]), parse(Int, m[3]), parse(Int, m[4]), parse(Int, m[5]),
                  m[6] === nothing ? 0 : parse(Int, m[6]), frac_ms(m[7]))
    (m[8] === nothing || m[8] == "Z") && return dt
    off = replace(m[8], ":" => "")
    dt - Minute((off[1] == '-' ? -1 : 1) * (60 * parse(Int, off[2:3]) + parse(Int, off[4:5])))
end
function ogr_time(s)
    m = match(OGR_TIME_RE, s)
    Time(parse(Int, m[1]), parse(Int, m[2]), m[3] === nothing ? 0 : parse(Int, m[3]), frac_ms(m[4]))
end
"OGR's type for a GeoJSON property from its values: integers, reals, dates/times/date-times in ISO form, else strings."
function geojson_field_type(vals)
    vs = [v for v in vals if v !== nothing]
    isempty(vs) && return :OFTString
    all(v -> v isa Bool, vs) && return :OFTInteger
    all(v -> v isa Integer && !(v isa Bool), vs) && return all(v -> typemin(Int32) <= v <= typemax(Int32), vs) ? :OFTInteger : :OFTInteger64
    all(v -> v isa Real && !(v isa Bool), vs) && return :OFTReal
    if all(v -> v isa AbstractString, vs)
        all(v -> occursin(OGR_DATETIME_RE, v), vs) && return :OFTDateTime
        all(v -> occursin(OGR_DATE_RE, v), vs) && return :OFTDate
        all(v -> occursin(OGR_TIME_RE, v), vs) && return :OFTTime
    end
    :OFTString
end
function geojson_value(t::Symbol, v)
    v === nothing && return nothing
    t === :OFTDateTime && return ogr_datetime(v)
    t === :OFTDate && return Date(v)
    t === :OFTTime && return ogr_time(v)
    t === :OFTReal && return Float64(v)
    t === :OFTString && return v isa AbstractString ? String(v) : JSON.json(v)
    v
end

function read_geojson_layer(path)
    d = try
        JSON.parse(read(path, String))
    catch e
        throw(DataSourceError("Could not parse '$path' as GeoJSON: $(sprint(showerror, e))"))
    end
    d isa AbstractDict || throw(DataSourceError("'$path' isn't a GeoJSON object"))
    feats = get(d, "type", "") == "FeatureCollection" ? d["features"] : get(d, "type", "") == "Feature" ? [d] :
            [Dict{String,Any}("type" => "Feature", "properties" => Dict{String,Any}(), "geometry" => d)]
    srid = geojson_srid(d)
    names = String[]
    for f in feats, k in keys(something(get(f, "properties", nothing), Dict{String,Any}()))
        k in names || push!(names, String(k))
    end
    props(f) = something(get(f, "properties", nothing), Dict{String,Any}())
    types = Symbol[geojson_field_type([get(props(f), n, nothing) for f in feats]) for n in names]
    defs = OGRFieldDef[OGRFieldDef(n, t, 0, 0) for (n, t) in zip(names, types)]
    out = Feature[]
    gtypes = Set{String}()
    for (i, f) in enumerate(feats)
        g = get(f, "geometry", nothing)
        geom = g === nothing ? nothing : with_srid(from_geojson(g), srid)
        geom === nothing || push!(gtypes, geom_type(geom))
        fid = get(f, "id", nothing)
        push!(out, Feature(fid isa Integer ? Int(fid) : i - 1, defs, Any[geojson_value(t, get(props(f), n, nothing)) for (n, t) in zip(names, types)], geom))
    end
    z = !isempty(out) && all(f -> f.geom === nothing || hasz(f.geom), out) && any(f -> f.geom !== nothing, out)
    name = get(d, "name", nothing)
    Layer(name isa AbstractString ? String(name) : splitext(basename(path))[1], length(gtypes) == 1 ? only(gtypes) : isempty(gtypes) ? "NONE" : "UNKNOWN",
          z, defs, nothing, srid, out, nothing)
end

# --- CSV and OGR's virtual format (VRT) ---------------------------------------------------------------

const CSVT_TYPES = Dict("INTEGER" => :OFTInteger, "INTEGER64" => :OFTInteger64, "REAL" => :OFTReal, "STRING" => :OFTString,
                        "DATE" => :OFTDate, "TIME" => :OFTTime, "DATETIME" => :OFTDateTime, "WKT" => :OFTString)
"A text value as OGR's type `t` (an empty one is nothing, as OGR's unset field); what doesn't parse stays nothing."
function ogr_text_value(t::Symbol, s)
    s === nothing && return nothing
    if !(s isa AbstractString)
        t in (:OFTInteger, :OFTInteger64) && s isa Real && return s isa Integer ? s : trunc(Int, s)
        t === :OFTReal && s isa Real && return Float64(s)
        t === :OFTString && return string(s)
        return s
    end
    t === :OFTString && return String(s)
    isempty(strip(s)) && return nothing
    v = strip(s)
    t in (:OFTInteger, :OFTInteger64) && return something(tryparse(Int, v), (f = tryparse(Float64, v); f === nothing ? nothing : trunc(Int, f)), Some(nothing))
    t === :OFTReal && return tryparse(Float64, v)
    t === :OFTDate && return occursin(OGR_DATE_RE, v) ? Date(v) : nothing
    t === :OFTTime && return occursin(OGR_TIME_RE, v) ? ogr_time(v) : nothing
    t === :OFTDateTime && return occursin(OGR_DATETIME_RE, replace(v, '/' => '-')) ? ogr_datetime(replace(v, '/' => '-')) : nothing
    String(s)
end

"""
A CSV file as GDAL's CSV driver reads it: the first row names the fields, every field is an OFTString (or the
type a `.csvt` file beside it gives: Integer, Integer64, Real, String, Date, Time, DateTime), a `WKT` column
holds the geometries, a `.prj` beside it the projection; fids count from 1.
"""
function read_csv_layer(path)
    rows = try
        parse_csv(read(path, String); unprotect = false)
    catch e
        throw(DataSourceError("Could not parse '$path' as CSV: $(sprint(showerror, e))"))
    end
    isempty(rows) && throw(DataSourceError("'$path' has no header row"))
    names = String.(strip.(rows[1]))
    stem = splitext(path)[1]
    types = fill(:OFTString, length(names))
    csvt = stem * ".csvt"
    if isfile(csvt)
        ts = parse_csv(read(csvt, String); unprotect = false)
        if !isempty(ts)
            for (i, t) in enumerate(ts[1])
                i <= length(types) && (types[i] = get(CSVT_TYPES, uppercase(replace(strip(t), r"\(.*\)$" => "")), :OFTString))
            end
        end
    end
    prj = stem * ".prj"
    wkt = isfile(prj) ? String(strip(read(prj, String))) : nothing
    srid = wkt === nothing ? nothing : identify_srid(wkt)
    wcol = findfirst(n -> uppercase(n) == "WKT", names)
    defs = OGRFieldDef[OGRFieldDef(n, t, 0, 0) for (n, t) in zip(names, types)]
    feats = Feature[]
    for (i, r) in enumerate(rows[2:end])
        vals = Any[ogr_text_value(types[k], k <= length(r) ? r[k] : "") for k in eachindex(names)]
        geom = wcol === nothing || wcol > length(r) || isempty(strip(r[wcol])) ? nothing :
               (try with_srid(parse_wkt(r[wcol]), something(srid, 0)) catch; nothing end)
        push!(feats, Feature(i, defs, vals, geom))
    end
    gtypes = Set(geom_type(f.geom) for f in feats if f.geom !== nothing)
    z = any(f -> f.geom !== nothing, feats) && all(f -> f.geom === nothing || hasz(f.geom), feats)
    Layer(basename(stem), wcol === nothing ? "NONE" : length(gtypes) == 1 ? only(gtypes) : isempty(gtypes) ? "UNKNOWN" : "UNKNOWN",
          z, defs, wkt, srid, feats, nothing)
end

const VRT_FIELD_TYPES = Dict("INTEGER" => :OFTInteger, "INTEGER64" => :OFTInteger64, "REAL" => :OFTReal, "STRING" => :OFTString,
                             "DATE" => :OFTDate, "TIME" => :OFTTime, "DATETIME" => :OFTDateTime)
"A VRT GeometryType (`wkbPoint25D`, `wkbMultiPolygon`, `wkbNone`, ...) as a layer's geometry type and whether it has Z."
function vrt_geom_type(s::AbstractString)
    t = uppercase(replace(strip(s), r"^wkb"i => ""))
    z = endswith(t, "25D") || (endswith(t, "Z") && !endswith(t, "ZM") && t != "Z")
    t = replace(t, r"(25D|ZM|Z|M)$" => "")
    t == "NONE" ? ("NONE", false) : t == "UNKNOWN" ? ("UNKNOWN", z) : t == "GEOMETRYCOLLECTION" ? ("GEOMETRYCOLLECTION", z) : (t, z)
end
vrt_child(e, tag) = (es = xml_elements(e, tag); isempty(es) ? nothing : es[1])
vrt_text(e) = e === nothing ? nothing : String(strip(xml_text(e)))
vrt_float(v) = v === nothing ? nothing : v isa Real ? Float64(v) : tryparse(Float64, strip(string(v)))

"One OGRVRTLayer of a .vrt file: its source layer's features, with the fields, geometries and fids the VRT gives."
function read_vrt_layer(e, dir::AbstractString, encoding)
    name = get(e.attrs, "name", nothing)
    name === nothing && throw(DataSourceError("an OGRVRTLayer needs a name"))
    vrt_child(e, "SrcSQL") === nothing || throw(DataSourceError("VRT layer '$name': SrcSQL needs a database (Juango reads files)"))
    srcel = vrt_child(e, "SrcDataSource")
    srcel === nothing && throw(DataSourceError("VRT layer '$name' has no SrcDataSource"))
    src = vrt_text(srcel)
    get(srcel.attrs, "relativeToVRT", "0") in ("1", "true", "TRUE", "yes", "YES") && (src = joinpath(dir, src))
    # (#403) the source is a file in the VRT's directory (or below): a VRT someone supplied can't read any file on the
    # server (GDAL's allows it). A VRT already being opened is a cycle.
    real = realpath_or(abspath(src))
    root = realpath_or(dir)
    (real == root || startswith(real, root * "/")) ||
        throw(DataSourceError("VRT layer '$name': its SrcDataSource '$src' is outside the VRT's directory"))
    real in vrt_open() && throw(DataSourceError("VRT layer '$name': its SrcDataSource '$src' is a VRT already being read (a cycle)"))
    sds = DataSource(src; encoding)
    sname = vrt_text(vrt_child(e, "SrcLayer"))
    sl = sname === nothing ? sds[1] : sds[sname]
    # fields: the <Field>s given (name, src, type, width, precision), else all of the source's
    fels = xml_elements(e, "Field")
    picks = isempty(fels) ? [(f, f) for f in sl.fields] : map(fels) do fe
        n = get(fe.attrs, "name", "")
        s = get(fe.attrs, "src", n)
        i = findfirst(f -> f.name == s, sl.fields)
        i === nothing && throw(DataSourceError("VRT layer '$name': no source field '$s'"))
        t = haskey(fe.attrs, "type") ? get(VRT_FIELD_TYPES, uppercase(fe.attrs["type"]), nothing) : sl.fields[i].type
        t === nothing && throw(DataSourceError("VRT layer '$name': unknown field type '$(fe.attrs["type"])'"))
        (sl.fields[i], OGRFieldDef(n, t, something(tryparse(Int, get(fe.attrs, "width", "")), 0), something(tryparse(Int, get(fe.attrs, "precision", "")), 0)))
    end
    defs = OGRFieldDef[p[2] for p in picks]
    srcidx = Int[findfirst(==(p[1]), sl.fields) for p in picks]
    # the projection: LayerSRS ("WGS84", "EPSG:4326" or WKT), else the source's
    srs = vrt_text(vrt_child(e, "LayerSRS"))
    wkt, srid = srs === nothing ? (sl.srs_wkt, sl.srid) :
                (startswith(srs, r"GEOGCS|PROJCS|GEOGCRS|PROJCRS") ? srs : nothing, try srs_srid(srs) catch; nothing end)
    # geometries: GeometryField encoding = Direct (the source's), PointFromColumns (x, y, z), WKT or WKB (a field)
    gel = vrt_child(e, "GeometryField")
    enc = gel === nothing ? "Direct" : get(gel.attrs, "encoding", "Direct")
    fieldval(f, col) = (i = findfirst(d -> d.name == col, sl.fields); i === nothing ? throw(DataSourceError("VRT layer '$name': no source field '$col'")) : f.values[i])
    function geom_of(f::Feature)
        if enc == "Direct"
            f.geom === nothing ? nothing : with_srid(f.geom, something(srid, 0))
        elseif enc == "PointFromColumns"
            x, y = vrt_float(fieldval(f, gel.attrs["x"])), vrt_float(fieldval(f, gel.attrs["y"]))
            (x === nothing || y === nothing) && return nothing
            zc = get(gel.attrs, "z", nothing)
            z = zc === nothing ? nothing : vrt_float(fieldval(f, zc))
            z === nothing ? Point(x, y; srid = something(srid, 0)) : Point(x, y, z; srid = something(srid, 0))
        elseif enc in ("WKT", "WKB")
            v = fieldval(f, gel.attrs["field"])
            (v === nothing || v isa AbstractString && isempty(strip(v))) && return nothing
            with_srid(enc == "WKT" ? parse_wkt(v) : parse_wkb(v isa AbstractString ? strip(v) : v), something(srid, 0))
        else
            throw(DataSourceError("VRT layer '$name': GeometryField encoding '$enc' isn't supported (Direct, PointFromColumns, WKT, WKB)"))
        end
    end
    fidcol = vrt_text(vrt_child(e, "FID"))
    feats = Feature[]
    for f in sl.features
        fid = fidcol === nothing ? f.fid : (v = fieldval(f, fidcol); v isa Integer ? Int(v) : parse(Int, strip(string(v))))
        push!(feats, Feature(fid, defs, Any[i === nothing ? nothing : ogr_text_value(d.type, f.values[i]) for (d, i) in zip(defs, srcidx)], geom_of(f)))
    end
    gt = vrt_text(vrt_child(e, "GeometryType"))
    gtype, z = gt !== nothing ? vrt_geom_type(gt) : enc == "Direct" ? (sl.geom_type, sl.hasz) :
               (gs = Set(geom_type(f.geom) for f in feats if f.geom !== nothing); (length(gs) == 1 ? only(gs) : "UNKNOWN",
                any(f -> f.geom !== nothing && hasz(f.geom), feats)))
    Layer(String(name), gtype, z, defs, wkt, srid, feats, nothing)
end

"A .vrt file (OGR's virtual format): its OGRVRTLayers, each over a CSV, shapefile or GeoJSON file Juango reads."
realpath_or(p) = try realpath(p) catch; normpath(p) end
"The VRT files being read (task-local): a VRT whose source leads back to one of them is a cycle."
vrt_open() = get!(() -> Set{String}(), task_local_storage(), :juango_vrt_open)::Set{String}
function read_vrt(path, encoding)
    me = realpath_or(abspath(path))
    open_ = vrt_open()
    me in open_ && throw(DataSourceError("'$path' is a VRT already being read (a cycle)"))
    length(open_) >= 8 && throw(DataSourceError("VRTs nested more than 8 deep"))
    push!(open_, me)
    try
        read_vrt_here(path, encoding)
    finally
        delete!(open_, me)
    end
end
function read_vrt_here(path, encoding)
    root = try
        parse_xml(read(path, String))
    catch e
        throw(DataSourceError("Could not parse '$path' as VRT: $(sprint(showerror, e))"))
    end
    root.tag == "OGRVRTDataSource" || throw(DataSourceError("'$path' isn't an OGRVRTDataSource"))
    dir = dirname(abspath(path))
    layers = Layer[]
    for c in root.children
        c isa XMLElement || continue
        c.tag == "OGRVRTLayer" || throw(DataSourceError("VRT element <$(c.tag)> isn't supported (OGRVRTLayer only)"))
        push!(layers, read_vrt_layer(c, dir, encoding))
    end
    isempty(layers) && throw(DataSourceError("'$path' has no OGRVRTLayer"))
    layers
end

# --- GeoPackage ---------------------------------------------------------------------------------------

"OGR's type and width for a GeoPackage column's declared type (GDAL's GPKG driver)."
function gpkg_field_type(decl::AbstractString)
    t = uppercase(strip(decl))
    m = match(r"^(TEXT|BLOB)\s*\((\d+)\)$", t)
    m !== nothing && return (m[1] == "TEXT" ? :OFTString : :OFTBinary, parse(Int, m[2]))
    t == "INTEGER" && return (:OFTInteger64, 0)
    t in ("INT", "MEDIUMINT", "SMALLINT", "TINYINT", "BOOLEAN") && return (:OFTInteger, 0)
    t in ("FLOAT", "DOUBLE", "REAL") && return (:OFTReal, 0)
    t == "DATE" && return (:OFTDate, 0)
    t == "DATETIME" && return (:OFTDateTime, 0)
    t == "BLOB" && return (:OFTBinary, 0)
    (:OFTString, 0)
end
function gpkg_value(t::Symbol, decl::AbstractString, v)
    v === nothing && return nothing
    uppercase(strip(decl)) == "BOOLEAN" && v isa Integer && return v != 0
    t === :OFTReal && v isa Real && return Float64(v)
    t in (:OFTInteger, :OFTInteger64) && v isa Real && return v isa Integer ? Int(v) : trunc(Int, v)
    t === :OFTBinary && return v isa AbstractVector{UInt8} ? Vector{UInt8}(v) : v
    v isa AbstractString ? ogr_text_value(t, v) : v
end

"A GeoPackage geometry blob (a GP header, its envelope, then WKB) as a Geometry; nothing for NULL."
function gpkg_geometry(blob, srid)
    blob === nothing && return nothing
    b = blob isa AbstractString ? Vector{UInt8}(codeunits(blob)) : Vector{UInt8}(blob)
    length(b) >= 8 && b[1] == 0x47 && b[2] == 0x50 || throw(DataSourceError("not a GeoPackage geometry (no GP header)"))
    flags = b[4]
    env = (flags >> 1) & 0x07
    env <= 4 || throw(DataSourceError("bad GeoPackage envelope type $env"))
    off = 8 + (0, 32, 48, 48, 64)[env + 1]
    parse_wkb(@view(b[off+1:end]); srid = something(srid, 0))
end

"""
A GeoPackage (`.gpkg`, a SQLite database, GDAL's GPKG driver): one layer for each table of `gpkg_contents`
(features, and attributes tables without geometries), with its fid column, its other columns as fields, and its
geometries from the GP blobs; a layer's srid is its `gpkg_spatial_ref_sys` row's EPSG code.
"""
function read_gpkg(path)
    db = try
        SQLite.DB(path)
    catch e
        throw(DataSourceError("Could not open '$path' as a GeoPackage: $(sprint(showerror, e))"))
    end
    q(sql, params = Any[]) = sqlite_run(db, sql, params, true)
    try
        contents = try
            q("SELECT table_name, data_type, srs_id FROM gpkg_contents WHERE data_type IN ('features', 'attributes') ORDER BY rowid")
        catch e
            throw(DataSourceError("'$path' isn't a GeoPackage (no gpkg_contents table)"))
        end
        layers = Layer[]
        for c in contents
            tname = String(c[:table_name])
            gc = c[:data_type] == "features" ?
                 q("SELECT column_name, geometry_type_name, srs_id, z FROM gpkg_geometry_columns WHERE table_name = ?", Any[tname]) : Dict{Symbol,Any}[]
            gcol = isempty(gc) ? nothing : String(gc[1][:column_name])
            srs_id = isempty(gc) ? c[:srs_id] : gc[1][:srs_id]
            wkt, srid = nothing, nothing
            if srs_id !== nothing && srs_id > 0
                srs = q("SELECT organization, organization_coordsys_id, definition FROM gpkg_spatial_ref_sys WHERE srs_id = ?", Any[srs_id])
                if !isempty(srs)
                    d = srs[1][:definition]
                    wkt = d isa AbstractString && d != "undefined" ? String(d) : nothing
                    srid = uppercase(string(srs[1][:organization])) == "EPSG" ? Int(srs[1][:organization_coordsys_id]) :
                           wkt === nothing ? nothing : identify_srid(wkt)
                end
            end
            cols = q("SELECT name, type, pk FROM pragma_table_info(?) ORDER BY cid", Any[tname])
            pk = findfirst(r -> r[:pk] == 1 && uppercase(string(r[:type])) == "INTEGER", cols)
            fidcol = pk === nothing ? nothing : String(cols[pk][:name])
            fcols = [r for r in cols if String(r[:name]) != something(fidcol, "") && String(r[:name]) != something(gcol, "")]
            decls = String[string(r[:type]) for r in fcols]
            defs = OGRFieldDef[(tw = gpkg_field_type(d); OGRFieldDef(String(r[:name]), tw[1], tw[2], 0)) for (r, d) in zip(fcols, decls)]
            qi(n) = "\"" * replace(n, "\"" => "\"\"") * "\""
            sel = join([qi(something(fidcol, "rowid")); (gcol === nothing ? String[] : [qi(gcol)]); [qi(d.name) for d in defs]], ", ")
            rows = DBInterface.execute(db, "SELECT $sel FROM $(qi(tname)) ORDER BY $(qi(something(fidcol, "rowid")))")
            feats = Feature[]
            for r in rows
                vs = Any[(v = getproperty(r, n); v === missing ? nothing : v) for n in propertynames(r)]
                g = gcol === nothing ? nothing : gpkg_geometry(vs[2], srid)
                k = gcol === nothing ? 1 : 2
                push!(feats, Feature(Int(vs[1]), defs, Any[gpkg_value(d.type, decl, vs[k + i]) for (i, (d, decl)) in enumerate(zip(defs, decls))], g))
            end
            gtype, z = if gcol === nothing
                ("NONE", false)
            else
                t = uppercase(String(gc[1][:geometry_type_name]))
                (t == "GEOMETRY" ? "UNKNOWN" : t, gc[1][:z] == 1 || gc[1][:z] == 2 && any(f -> f.geom !== nothing && hasz(f.geom), feats))
            end
            push!(layers, Layer(tname, gtype, z, defs, wkt, srid, feats, nothing))
        end
        layers
    finally
        DBInterface.close!(db)
    end
end

# --- KML and KMZ --------------------------------------------------------------------------------------

xml_kids(e, tag) = [c for c in e.children if c isa XMLElement && kml_tag(c) == tag]
kml_tag(e) = (t = e.tag; i = findlast(':', t); i === nothing ? t : t[i+1:end])     # (a prefix, kml:Point, dropped)
kml_kid(e, tag) = (k = xml_kids(e, tag); isempty(k) ? nothing : k[1])
"A KML <coordinates>' points: lon,lat[,alt] separated by spaces."
function kml_points(e)
    e === nothing && return Any[]
    pts = Any[]
    for t in split(strip(xml_text(e)))
        v = [parse(Float64, x) for x in split(t, ',') if !isempty(x)]
        length(v) in (2, 3) || throw(DataSourceError("bad KML coordinates '$t'"))
        push!(pts, Tuple(v))
    end
    pts
end
kml_read_ring(e) = (lr = e === nothing ? nothing : kml_kid(e, "LinearRing"); lr === nothing ? Any[] : kml_points(kml_kid(lr, "coordinates")))
function kml_geometry(e, depth = 0)
    t = kml_tag(e)
    if t == "Point"
        ps = kml_points(kml_kid(e, "coordinates"))
        isempty(ps) ? Point(NaN, NaN, nothing, 4326) : Point(ps[1]; srid = 4326)
    elseif t == "LineString" || t == "LinearRing"
        LineString(kml_points(kml_kid(e, "coordinates")); srid = 4326)
    elseif t == "Polygon"
        rings = Any[kml_read_ring(kml_kid(e, "outerBoundaryIs"))]
        append!(rings, [kml_read_ring(b) for b in xml_kids(e, "innerBoundaryIs")])
        isempty(rings[1]) ? Polygon(Vector{Coord}[], 4326) : Polygon(rings; srid = 4326)
    elseif t == "MultiGeometry"
        # (nested no deeper than WKT's collections may be, #398: the walk recurses)
        depth >= MAX_GEOM_COLLECTIONS && throw(DataSourceError("MultiGeometry nested more than $MAX_GEOM_COLLECTIONS deep"))
        gs = Geometry[kml_geometry(c, depth + 1) for c in e.children if c isa XMLElement && kml_tag(c) in KML_GEOMS]
        all(g -> g isa Point, gs) && !isempty(gs) ? MultiPoint(Point[g for g in gs], 4326) :
        all(g -> g isa LineString, gs) && !isempty(gs) ? MultiLineString(LineString[g for g in gs], 4326) :
        all(g -> g isa Polygon, gs) && !isempty(gs) ? MultiPolygon(Polygon[g for g in gs], 4326) : GeometryCollection(gs, 4326)
    else
        nothing
    end
end
const KML_GEOMS = ("Point", "LineString", "LinearRing", "Polygon", "MultiGeometry")
kml_name(e) = (n = kml_kid(e, "name"); n === nothing ? nothing : String(strip(xml_text(n))))

"""
A KML file (or a KMZ, its zipped doc.kml) as GDAL's KML driver reads it: a layer for each Document or Folder that
holds Placemarks (named by its <name>), with the fields Name and Description (OFTString) and each Placemark's
geometry (Point, LineString, Polygon, MultiGeometry; Z where the coordinates have an altitude), in EPSG:4326.
"""
function read_kml(path)
    text = if lowercase(splitext(path)[2]) == ".kmz"
        z = try
            unzip_entries(read(path); want = n -> endswith(lowercase(n), ".kml"))     # (only the KML, its size capped: #398)
        catch e
            throw(DataSourceError("Could not open '$path' as a KMZ (zip) file: $(sprint(showerror, e))"))
        end
        k = haskey(z, "doc.kml") ? "doc.kml" : (ks = sort([k for k in keys(z) if endswith(lowercase(k), ".kml")]); isempty(ks) ? nothing : ks[1])
        k === nothing && throw(DataSourceError("'$path' holds no .kml file"))
        String(z[k])
    else
        read(path, String)
    end
    root = try
        parse_xml(text)
    catch e
        throw(DataSourceError("Could not parse '$path' as KML: $(sprint(showerror, e))"))
    end
    kml_tag(root) == "kml" || throw(DataSourceError("'$path' isn't KML (its root is <$(root.tag)>)"))
    defs = [OGRFieldDef("Name", :OFTString, 0, 0), OGRFieldDef("Description", :OFTString, 0, 0)]
    layers = Layer[]
    function walk(e, depth = 0)
        depth > MAX_GEOM_COLLECTIONS && throw(DataSourceError("Documents and Folders nested more than $MAX_GEOM_COLLECTIONS deep"))
        marks = xml_kids(e, "Placemark")
        if !isempty(marks)
            feats = Feature[]
            for (i, pm) in enumerate(marks)
                gel = findfirst(c -> c isa XMLElement && kml_tag(c) in KML_GEOMS, pm.children)
                g = gel === nothing ? nothing : kml_geometry(pm.children[gel])
                d = kml_kid(pm, "description")
                push!(feats, Feature(i - 1, defs, Any[something(kml_name(pm), ""), d === nothing ? "" : String(strip(xml_text(d)))], g))
            end
            gs = Set(geom_type(f.geom) for f in feats if f.geom !== nothing)
            name = something(kml_name(e), length(layers) == 0 ? splitext(basename(path))[1] : "Layer #$(length(layers))")
            push!(layers, Layer(name, length(gs) == 1 ? only(gs) : isempty(gs) ? "NONE" : "UNKNOWN",
                                any(f -> f.geom !== nothing, feats) && all(f -> f.geom === nothing || hasz(f.geom), feats),
                                defs, nothing, 4326, feats, nothing))
        end
        for c in e.children
            c isa XMLElement && kml_tag(c) in ("Document", "Folder") && walk(c, depth + 1)
        end
    end
    walk(root)
    layers
end

# --- spatial reference systems: an EPSG code from a .prj's WKT ---------------------------------------

const WELL_KNOWN_SRIDS = Dict("WGS84" => 4326, "WGS72" => 4322, "NAD83" => 4269, "NAD27" => 4267)
# geographic systems by their datum (ESRI's D_ names and OGC's), on the Greenwich meridian
const DATUM_SRIDS = ["NORTH_AMERICAN_1983_HARN" => 4152, "NAD83_HARN" => 4152, "NORTH_AMERICAN_1983_CSRS" => 4617, "NAD83_CSRS" => 4617,
                     "NAD_1983_2011" => 6318, "NAD83_2011" => 6318, "WGS_1984" => 4326, "WGS84" => 4326, "WGS_1972" => 4322, "NORTH_AMERICAN_1983" => 4269, "NAD83" => 4269,
                     "NORTH_AMERICAN_1927" => 4267, "NAD27" => 4267, "ETRS_1989" => 4258, "EUROPEAN_TERRESTRIAL_REFERENCE_SYSTEM_1989" => 4258,
                     "GDA94" => 4283, "GEOCENTRIC_DATUM_OF_AUSTRALIA_1994" => 4283, "GDA2020" => 7844, "NZGD_2000" => 4167,
                     "NEW_ZEALAND_GEODETIC_DATUM_2000" => 4167, "OSGB_1936" => 4277, "ED_1950" => 4230, "EUROPEAN_DATUM_1950" => 4230]
const ELLIPSOID_PROJ = Dict("BESSEL_1841" => "bessel", "GRS_1980" => "GRS80", "GRS80" => "GRS80", "WGS_1984" => "WGS84", "WGS84" => "WGS84",
                            "CLARKE_1866" => "clrk66", "INTERNATIONAL_1924" => "intl", "AIRY_1830" => "airy", "WGS_1972" => "WGS72",
                            "KRASSOVSKY_1940" => "krass", "CLARKE_1880_RGS" => "clrk80", "AUSTRALIAN_NATIONAL_SPHEROID" => "aust_SA")
const PROJECTION_PROJ = Dict("TRANSVERSE_MERCATOR" => "tmerc", "GAUSS_KRUGER" => "tmerc", "LAMBERT_CONFORMAL_CONIC" => "lcc",
                             "LAMBERT_CONFORMAL_CONIC_1SP" => "lcc", "LAMBERT_CONFORMAL_CONIC_2SP" => "lcc", "ALBERS" => "aea",
                             "ALBERS_CONIC_EQUAL_AREA" => "aea", "MERCATOR" => "merc", "MERCATOR_1SP" => "merc", "MERCATOR_2SP" => "merc",
                             "POLAR_STEREOGRAPHIC" => "stere", "OBLIQUE_STEREOGRAPHIC" => "sterea", "DOUBLE_STEREOGRAPHIC" => "sterea",
                             "LAMBERT_AZIMUTHAL_EQUAL_AREA" => "laea", "CASSINI" => "cass", "CASSINI_SOLDNER" => "cass", "POLYCONIC" => "poly")
const PARAMETER_PROJ = Dict("FALSE_EASTING" => "x_0", "FALSE_NORTHING" => "y_0", "CENTRAL_MERIDIAN" => "lon_0", "LONGITUDE_OF_CENTER" => "lon_0",
                            "LONGITUDE_OF_ORIGIN" => "lon_0", "LATITUDE_OF_ORIGIN" => "lat_0", "LATITUDE_OF_CENTER" => "lat_0",
                            "SCALE_FACTOR" => "k", "STANDARD_PARALLEL_1" => "lat_1", "STANDARD_PARALLEL_2" => "lat_2")
wktkey(s) = uppercase(replace(s, r"[^A-Za-z0-9]+" => "_"))

"""
    identify_srid(wkt) -> Int or nothing

The EPSG code of a projection's WKT (a shapefile's .prj; Django's `SpatialReference.srid` after GDAL's
`identify_epsg`): its own `AUTHORITY["EPSG", ...]`; the common geographic systems by datum (WGS 84, NAD83,
NAD27, ETRS89, GDA94, GDA2020, NZGD2000, ...); WGS 84 / NAD83 UTM zones, Web Mercator and NZTM2000 by name;
else, on PostGIS, the `spatial_ref_sys` row whose PROJ parameters match (projection, ellipsoid, prime meridian
and each parameter, in metres). Nothing when none matches.
"""
function identify_srid(wkt::AbstractString)
    m = match(r"AUTHORITY\[\"EPSG\",\s*\"?(\d+)\"?\]\]\s*$", wkt)
    m !== nothing && return parse(Int, m[1])
    s = wktkey(wkt)
    if startswith(s, "GEOGCS") || startswith(s, "GEOGCRS")
        occursin("PRIMEM_GREENWICH", s) || return nothing
        # (#404: the datum's whole name, up to its spheroid: NORTH_AMERICAN_1983_HARN isn't NORTH_AMERICAN_1983)
        for (k, v) in DATUM_SRIDS
            occursin(Regex("DATUM_(?:D_)?" * k * "_(?:SPHEROID|ELLIPSOID)"), s) && return v
        end
        return nothing
    end
    name = (m = match(r"^PROJCS\[\"([^\"]+)\"", wkt); m === nothing ? "" : wktkey(m[1]))
    occursin(r"WEB_MERCATOR|PSEUDO_MERCATOR|POPULAR_VISUALISATION", name) && return 3857
    occursin("NEW_ZEALAND_TRANSVERSE_MERCATOR", name) && return 2193
    # (UTM zones are 1 to 60; NAD83's EPSG:269xx codes go to zone 23: #404)
    (m = match(r"^WGS_1984_UTM_ZONE_(\d+)([NS])$", name)) !== nothing && 1 <= parse(Int, m[1]) <= 60 &&
        return (m[2] == "N" ? 32600 : 32700) + parse(Int, m[1])
    (m = match(r"^NAD_1983_UTM_ZONE_(\d+)N$", name)) !== nothing && 1 <= parse(Int, m[1]) <= 23 && return 26900 + parse(Int, m[1])
    srid_from_proj(wkt)
end

"A projected WKT's PROJ parameters (proj, ellps, pm, x_0, ...), in metres and degrees."
function wkt_proj_params(wkt)
    p = Dict{String,Any}()
    (m = match(r"PROJECTION\[\"([^\"]+)\"", wkt)) === nothing && return nothing
    proj = get(PROJECTION_PROJ, wktkey(m[1]), nothing)
    proj === nothing && return nothing
    p["proj"] = proj
    (m = match(r"SPHEROID\[\"([^\"]+)\"", wkt)) !== nothing && (p["ellps"] = get(ELLIPSOID_PROJ, wktkey(m[1]), nothing))
    (m = match(r"PRIMEM\[\"([^\"]+)\",\s*([-0-9.eE]+)", wkt)) !== nothing && parse(Float64, m[2]) != 0 && (p["pm"] = lowercase(m[1]))
    unit = (m = match(r"UNIT\[\"[^\"]+\",\s*([-0-9.eE]+)\]\s*\]\s*$", wkt)) === nothing ? 1.0 : parse(Float64, m[1])
    for m in eachmatch(r"PARAMETER\[\"([^\"]+)\",\s*([-0-9.eE]+)\]", wkt)
        k = get(PARAMETER_PROJ, wktkey(m[1]), nothing)
        k === nothing && continue
        v = parse(Float64, m[2])
        p[k] = k in ("x_0", "y_0") ? v * unit : v
    end
    p
end
proj4_params(s) = Dict{String,String}(String(m[1]) => String(something(m[2], "")) for m in eachmatch(r"\+(\w+)(?:=(\S+))?", s))
function srid_from_proj(wkt)
    backend() isa PostgresBackend || return nothing
    p = wkt_proj_params(wkt)
    (p === nothing || get(p, "ellps", nothing) === nothing) && return nothing
    rows = try
        collect(execute("SELECT srid, proj4text FROM spatial_ref_sys WHERE auth_name = 'EPSG' AND proj4text LIKE ? ORDER BY srid",
                        Any["%+proj=$(p["proj"]) %"]))
    catch
        return nothing
    end
    defaults = Dict("x_0" => 0.0, "y_0" => 0.0, "lat_0" => 0.0, "lon_0" => 0.0, "k" => 1.0)
    for r in rows
        q = proj4_params(String(r[:proj4text]))
        haskey(q, "k_0") && !haskey(q, "k") && (q["k"] = q["k_0"])
        get(q, "ellps", nothing) == p["ellps"] || continue
        lowercase(get(q, "pm", "greenwich")) == get(p, "pm", "greenwich") || continue
        ok = all(k -> begin
                     want = get(p, k, get(defaults, k, nothing)); have = haskey(q, k) ? tryparse(Float64, q[k]) : get(defaults, k, nothing)
                     want === nothing || have !== nothing && isapprox(want, have; atol = 1e-6)
                 end, ("x_0", "y_0", "lat_0", "lon_0", "k", "lat_1", "lat_2"))
        ok && return Int(r[:srid])
    end
    nothing
end

"The SRID given as LayerMapping's `source_srs`: an EPSG code, \"NAD83\"-style names, \"EPSG:4269\", WKT or a SpatialRefSys."
function srs_srid(x)
    x isa Integer && return Int(x)
    x isa SpatialRefSys && return x.srid
    if x isa AbstractString
        haskey(WELL_KNOWN_SRIDS, uppercase(x)) && return WELL_KNOWN_SRIDS[uppercase(x)]
        (m = match(r"^EPSG:(\d+)$"i, x)) !== nothing && return parse(Int, m[1])
        (s = identify_srid(x)) !== nothing && return s
    end
    throw(LayerMappingError("Could not translate the source spatial reference system: $(repr(x))"))
end

# --- LayerMapping -------------------------------------------------------------------------------------

"LayerMapping's errors (Django's `LayerMapError` and its subclasses)."
abstract type LayerMapError <: Exception end
"A bad mapping or option (Django's plain `LayerMapError`)."
struct LayerMappingError <: LayerMapError
    msg::String
end
"A string too long for its CharField."
struct InvalidString <: LayerMapError
    msg::String
end
"A number that doesn't fit its DecimalField."
struct InvalidDecimal <: LayerMapError
    msg::String
end
"A value that isn't an integer, for an integer field."
struct InvalidInteger <: LayerMapError
    msg::String
end
"No related object for a ForeignKey's mapping."
struct MissingForeignKey <: LayerMapError
    msg::String
end
Base.showerror(io::IO, e::LayerMapError) = print(io, nameof(typeof(e)), ": ", e.msg)

# the OGR types each kind of model field takes (Django's LayerMapping.FIELD_TYPES; OFTInteger64 is an OFTInteger)
const LM_INTS = (:OFTInteger, :OFTInteger64, :OFTReal, :OFTString)
const LM_FIELD_TYPES = Dict{Symbol,Tuple}(
    :char => (:OFTString,), :text => (:OFTString,), :email => (:OFTString,), :slug => (:OFTString,), :url => (:OFTString,), :uuid => (:OFTString,),
    :int => LM_INTS, :bigint => LM_INTS, :smallint => LM_INTS, :posint => LM_INTS, :posbigint => LM_INTS, :possmallint => LM_INTS,
    :float => (:OFTInteger, :OFTInteger64, :OFTReal), :decimal => (:OFTInteger, :OFTInteger64, :OFTReal), :bool => (:OFTInteger, :OFTInteger64),
    :date => (:OFTDate,), :datetime => (:OFTDateTime,), :time => (:OFTTime,))
const OGR_GEOM_NAMES = ("UNKNOWN", "GEOMETRY", "POINT", "LINESTRING", "POLYGON", "MULTIPOINT", "MULTILINESTRING", "MULTIPOLYGON",
                        "GEOMETRYCOLLECTION", "LINEARRING", "NONE")
const MULTI_OF = Dict("POINT" => "MULTIPOINT", "LINESTRING" => "MULTILINESTRING", "POLYGON" => "MULTIPOLYGON")

"""
    LayerMapping(Model, source, mapping; layer = 1, source_srs = nothing, encoding = "utf-8",
                 transaction_mode = :commit_on_success, transform = true, unique = nothing, db = nothing)

Import a data source's features as model objects (Django's `LayerMapping`). `source` is a `DataSource` or a
path; `mapping` maps model field names to the layer's field names, the geometry field to an OGR geometry type
(\"POINT\", \"MULTIPOLYGON\", ... ; a Multi field takes single geometries too, made collections), and a
ForeignKey to a Dict of the related model's fields to layer fields (the object found with them). Then
`save!(lm; ...)`.

- `transform`: geometries in another SRID than the field's are transformed (by PostGIS). It needs the source's
  SRID: the layer's (`identify_srid` of its .prj) or `source_srs` (an EPSG code, \"NAD83\", \"WGS84\", \"EPSG:2193\",
  WKT); `transform = false` takes the coordinates as they are, in the field's SRID.
- `unique`: a field name or names; features with the same values update one object, their geometries added to
  its geometry collection (all the islands of a county in one MULTIPOLYGON).
- `transaction_mode`: `:commit_on_success` (all of `save!` in one transaction; each feature in a savepoint, so a
  failed one doesn't spoil the rest) or `:autocommit`.

Mapping errors throw `LayerMappingError` (a `LayerMapError`), as do an unknown field or geometry type.
"""
mutable struct LayerMapping
    model::Any
    ds::DataSource
    layer::Layer
    mapping::Vector{Pair{Symbol,Any}}
    fields::Dict{Symbol,Any}
    geom_field::Union{Nothing,Symbol}
    coord_dim::Int
    source_srid::Union{Nothing,Int}
    transform::Bool
    unique::Union{Nothing,Vector{Symbol}}
    transaction_mode::Symbol
    db::Union{Nothing,String}
    encoding::String
end

Base.@nospecializeinfer function LayerMapping(@nospecialize(M::Type), source, mapping; layer = 1, source_srs = nothing, encoding::AbstractString = "utf-8",
                                              transaction_mode::Symbol = :commit_on_success, transform::Bool = true, unique = nothing, db = nothing)
    ds = source isa DataSource ? source : DataSource(string(source); encoding = encoding)
    decoder(encoding)
    lyr = ds[layer]
    transaction_mode in (:commit_on_success, :autocommit) || throw(LayerMappingError("Unrecognized transaction mode: $transaction_mode"))
    maps = Pair{Symbol,Any}[Symbol(k) => v for (k, v) in mapping]
    lm = LayerMapping(M, ds, lyr, maps, Dict{Symbol,Any}(), nothing, 2, nothing, transform, nothing, transaction_mode,
                      db === nothing ? nothing : string(db), String(encoding))
    check_layer_mapping!(lm)
    if transform && lm.geom_field !== nothing
        lm.source_srid = source_srs === nothing ? lyr.srid : srs_srid(source_srs)
        lm.source_srid === nothing && throw(LayerMappingError("No source reference system defined."))
    elseif source_srs !== nothing
        lm.source_srid = srs_srid(source_srs)
    end
    unique === nothing || (lm.unique = check_unique(lm, unique))
    lm
end

function check_unique(lm::LayerMapping, unique)
    keys_ = Set(first.(lm.mapping))
    us = unique isa Union{AbstractString,Symbol} ? [Symbol(unique)] :
         unique isa Union{Tuple,AbstractVector} ? Symbol[Symbol(u) for u in unique] :
         throw(ArgumentError("Unique keyword argument must be set with a tuple, list, or string."))
    for u in us
        u in keys_ || throw(ArgumentError("Unique keyword argument must name mapped fields, not '$u'."))
    end
    us
end

ogr_field_index(l::Layer, name) = findfirst(f -> f.name == string(name), l.fields)

function check_layer_mapping!(lm::LayerMapping)
    M, lyr = lm.model, lm.layer
    for (name, ogr) in lm.mapping
        f = try
            get_field(M, name)
        catch e
            e isa FieldDoesNotExist || rethrow()
            throw(LayerMappingError("Given mapping field \"$name\" not in given Model fields."))
        end
        if f.kind === :geometry
            lm.geom_field === nothing || throw(LayerMappingError("LayerMapping does not support more than one GeometryField per model."))
            ogr isa AbstractString || throw(LayerMappingError("Invalid mapping for GeometryField \"$name\"."))
            g = replace(uppercase(ogr), r"25D$" => "")
            g in OGR_GEOM_NAMES || throw(LayerMappingError("Invalid mapping for GeometryField \"$name\"."))
            g == "GEOMETRY" && (g = "UNKNOWN")
            dim = geo_dim(f)
            if !(startswith(lyr.geom_type, g) || make_multi(lyr.geom_type, f))
                throw(LayerMappingError("Invalid mapping geometry; model has $(geo_base_type(geo_spec(f)[1]))$(dim == 3 ? "(dim=3)" : ""), layer geometry type is $(lyr.geom_type)."))
            end
            lm.geom_field = name; lm.coord_dim = dim
        elseif f.kind === :fk
            ogr isa AbstractDict || throw(ArgumentError("ForeignKey mapping must be of dictionary type."))
            R = related_model(f)
            for (rel_name, rel_ogr) in ogr
                any(x -> x.name === Symbol(rel_name), all_fields(R)) ||
                    throw(LayerMappingError("ForeignKey mapping field \"$rel_name\" not in $(nameof(R)) fields."))
                ogr_field_index(lyr, rel_ogr) === nothing && throw(LayerMappingError("OGR field \"$rel_ogr\" does not exist in layer \"$(lyr.name)\"."))
            end
        else
            ogr isa AbstractString || throw(LayerMappingError("Mapping of field \"$name\" must be an OGR field name."))
            i = ogr_field_index(lyr, ogr)
            i === nothing && throw(LayerMappingError("OGR field \"$ogr\" does not exist in layer \"$(lyr.name)\"."))
            t = lyr.fields[i].type
            allowed = get(LM_FIELD_TYPES, f.kind, nothing)
            allowed === nothing && throw(LayerMappingError("Django field type \"$(f.kind)\" has no OGR mapping (yet)."))
            t in allowed || throw(LayerMappingError("OGR field \"$ogr\" (of type $t) cannot be mapped to a $(f.kind) field."))
        end
        lm.fields[name] = f
    end
    lm
end

"Whether a layer's single geometries go into a field of the Multi type (Django's make_multi)."
make_multi(ltype::AbstractString, f::Field) = haskey(MULTI_OF, ltype) && geo_base_type(geo_spec(f)[1]) == MULTI_OF[ltype]

"A geometry with `dim` coordinates: 2D drops the Zs, 3D adds 0 where there are none."
force_dim(g::Geometry, dim::Int) = dim == 3 ? (hasz(g) ? g : add_z(g)) : (hasz(g) ? drop_z(g) : g)
drop_z(g::Point) = Point(g.x, g.y, nothing, g.srid)
drop_z(g::LineString) = LineString(g.coords, nothing, g.srid)
drop_z(g::Polygon) = Polygon(g.rings, nothing, g.srid)
drop_z(g::G) where {G<:Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection}} = G(eltype(g.geoms)[drop_z(x) for x in g.geoms], g.srid)
add_z(g::Point) = Point(g.x, g.y, 0.0, g.srid)
add_z(g::LineString) = LineString(g.coords, zeros(length(g.coords)), g.srid)
add_z(g::Polygon) = Polygon(g.rings, [zeros(length(r)) for r in g.rings], g.srid)
add_z(g::G) where {G<:Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection}} = G(eltype(g.geoms)[add_z(x) for x in g.geoms], g.srid)

"A geometry in another SRID, transformed by PostGIS."
function transform_geometry(g::Geometry, srid::Int; db = nothing)
    q() = execute("SELECT ST_AsEWKT(ST_Transform(ST_GeomFromEWKT(?), $(Int(srid)))) AS g", Any[ewkt(g)])
    rows = db === nothing ? q() : with_db(q, db)
    parse_wkt(String(rows[1][:g]); srid = srid)
end

function verify_geom(lm::LayerMapping, g::Geometry, f::Field)
    g = force_dim(g, lm.coord_dim)
    multi = make_multi(geom_type(g), f)
    target = geo_spec(f)[2]
    if lm.transform && lm.source_srid !== nothing && lm.source_srid != target
        g = transform_geometry(with_srid(g, lm.source_srid), target; db = lm.db)
    else
        g = with_srid(g, target)
    end
    multi || return g
    g isa Point ? MultiPoint(Point[g], g.srid) : g isa LineString ? MultiLineString(LineString[g], g.srid) : MultiPolygon(Polygon[g], g.srid)
end

"Digits before the decimal point of a number's shortest form (Python's Decimal(str(x)) digits[:exponent])."
function integer_digits(s::AbstractString)
    s = lstrip(s, ['-', '+'])
    occursin(r"[eE]", s) && (s = string(Decimal(s)))
    ip = lstrip(split(s, '.')[1], '0')
    length(ip)
end

function verify_ogr_field(lm::LayerMapping, def::OGRFieldDef, v, f::Field)
    v === nothing && return nothing
    if def.type === :OFTString && f.kind in (:char, :text, :email, :slug, :url)
        f.max_length !== nothing && length(v) > f.max_length &&
            throw(InvalidString("$(f.name) model field maximum string length is $(f.max_length), given $(length(v)) characters."))
        return v
    elseif def.type === :OFTReal && f.kind === :decimal
        s = string(v)
        d = try
            Decimal(s)
        catch
            throw(InvalidDecimal("Could not construct decimal from: $v"))
        end
        max_prec = something(f.max_digits, 0) - something(f.decimal_places, 0)
        integer_digits(s) > max_prec &&
            throw(InvalidDecimal("A DecimalField with max_digits $(f.max_digits), decimal_places $(f.decimal_places) must round to an absolute value less than 10^$max_prec."))
        return d
    elseif def.type in (:OFTReal, :OFTString) && f.kind in (:int, :bigint, :smallint, :posint, :posbigint, :possmallint)
        v isa Real && return trunc(Int, v)
        n = tryparse(Int, strip(v))
        n === nothing && (x = tryparse(Float64, strip(v)); x !== nothing && isfinite(x) && (n = trunc(Int, x)))
        n === nothing && throw(InvalidInteger("Could not construct integer from: $v"))
        return n
    elseif f.kind === :uuid
        return Base.UUID(v)
    elseif f.kind === :bool
        return Bool(v)
    elseif f.kind === :decimal
        return Decimal(v)
    elseif f.kind === :float
        return Float64(v)
    end
    v
end

function verify_fk(lm::LayerMapping, feat::Feature, f::Field, rel_map)
    R = related_model(f)
    kw = Pair{Symbol,Any}[Symbol(k) => feat[string(o)] for (k, o) in rel_map]
    qs = lm.db === nothing ? objects(R) : using_db(objects(R), lm.db)
    try
        get(qs; kw...)
    catch e
        e isa DoesNotExist || rethrow()
        throw(MissingForeignKey("No ForeignKey $(nameof(R)) model found with keyword arguments: $(Dict(kw))"))
    end
end

"The model's keyword arguments for a feature (Django's feature_kwargs)."
function feature_kwargs(lm::LayerMapping, feat::Feature)
    kw = Pair{Symbol,Any}[]
    for (name, ogr) in lm.mapping
        f = lm.fields[name]
        v = if f.kind === :geometry
            feat.geom === nothing && throw(LayerMappingError("Could not retrieve geometry from feature."))
            verify_geom(lm, feat.geom, f)
        elseif f.kind === :fk
            verify_fk(lm, feat, f, ogr)
        else
            i = ogr_field_index(lm.layer, ogr)
            verify_ogr_field(lm, lm.layer.fields[i], feat.values[i], f)
        end
        push!(kw, name => v)
    end
    kw
end

"Two geometries of the same kind of collection as one (a unique object's geometry and a new feature's)."
merge_geoms(a::G, b::G) where {G<:Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection}} = G(vcat(a.geoms, b.geoms), a.srid)
merge_geoms(a::Geometry, b::Geometry) = GeometryCollection(Geometry[a, b], a.srid)

"Python's slice of the layer's features, as `fid_range`: a 1-based range, or (start, stop) from 0 with stop excluded."
function fid_positions(lm::LayerMapping, fid_range)
    n = length(lm.layer.features)
    fid_range isa AbstractUnitRange{<:Integer} && return fid_range
    if fid_range isa Tuple && length(fid_range) == 2 && all(x -> x === nothing || x isa Integer, fid_range)
        a = fid_range[1] === nothing ? 0 : fid_range[1]; b = fid_range[2] === nothing ? n : min(fid_range[2], n)
        return a+1:b
    end
    throw(ArgumentError("fid_range must be a range of feature positions or a (start, stop) tuple, not $(repr(fid_range))"))
end

"""
    save!(lm::LayerMapping; verbose = false, fid_range = nothing, step = nothing, progress = false,
          silent = false, stream = stdout, strict = false)

Save the layer's features as model objects (Django's `LayerMapping.save`). A feature that can't be mapped or
saved is reported on `stream` and skipped, unless `strict` (then its error is thrown) or `silent` (nothing
reported). `fid_range`: some of the features, a 1-based range of positions (`4:5`) or Python's slice as a tuple
(`(3, 5)`, `(5, nothing)`). `step`: save in transactions of that many features. `progress`: report every
`progress` features (`true`: 1000). `verbose`: report each object saved.
"""
function save!(lm::LayerMapping; verbose::Bool = false, fid_range = nothing, step = nothing, progress = false,
               silent::Bool = false, stream::IO = stdout, strict::Bool = false)
    fid_range !== nothing && step !== nothing &&
        throw(LayerMappingError("The `step` keyword may not be used in conjunction with the `fid_range` keyword."))
    step === nothing || step isa Integer && step > 0 || throw(ArgumentError("step must be a positive integer, not $(repr(step))"))
    interval = progress === true ? 1000 : progress === false ? 0 : Int(progress)
    counts = [0, 0]                                            # features seen, saved
    go(r) = lm.transaction_mode === :commit_on_success ?
        atomic(() -> save_features!(lm, r, counts; verbose, silent, stream, strict, interval); db = lm.db) :
        save_features!(lm, r, counts; verbose, silent, stream, strict, interval)
    n = length(lm.layer.features)
    if step !== nothing
        for i in 1:step:n
            go(i:min(i + step - 1, n))
        end
    else
        go(fid_range === nothing ? (1:n) : fid_positions(lm, fid_range))
    end
    counts[2]
end

function save_features!(lm::LayerMapping, r, counts; verbose, silent, stream, strict, interval)
    M = lm.model
    for feat in lm.layer.features[r]
        counts[1] += 1
        kw = try
            feature_kwargs(lm, feat)
        catch e
            e isa LayerMapError || rethrow()
            strict && rethrow()
            silent || println(stream, "Ignoring Feature ID ", feat.fid, " because: ", e.msg)
            continue
        end
        updated = false
        o = nothing
        if lm.unique !== nothing
            ukw = Pair{Symbol,Any}[u => last(kw[findfirst(p -> first(p) === u, kw)]) for u in lm.unique]
            qs = lm.db === nothing ? objects(M) : using_db(objects(M), lm.db)
            o = try
                get(qs; ukw...)
            catch e
                e isa DoesNotExist || rethrow()
                nothing
            end
            if o !== nothing
                updated = true
                if lm.geom_field !== nothing
                    new = last(kw[findfirst(p -> first(p) === lm.geom_field, kw)])
                    old = getproperty(o, lm.geom_field)
                    setproperty!(o, lm.geom_field, old === nothing ? new : merge_geoms(old, new))
                end
            end
        end
        o === nothing && (o = M(; kw...))
        try
            save = () -> save!(o; db = lm.db)
            lm.transaction_mode === :commit_on_success ? atomic(save; db = lm.db) : save()
            counts[2] += 1
            verbose && println(stream, updated ? "Updated" : "Saved", ": ", o)
        catch e
            e isa InterruptException && rethrow()
            if strict
                silent || println(stream, "Failed to save the feature (id: ", feat.fid, ") into the model with the keyword arguments:\n", Dict(kw))
                rethrow()
            end
            silent || println(stream, "Failed to save ", Dict(kw), ":\n ", sprint(showerror, e), "\nContinuing")
        end
        interval > 0 && counts[1] % interval == 0 && println(stream, "Processed ", counts[1], " features, saved ", counts[2], " ...")
    end
end

# --- ogrinspect -------------------------------------------------------------------------------------

const JULIA_RESERVED = Set(["baremodule", "begin", "break", "catch", "const", "continue", "do", "else", "elseif", "end", "export", "false",
                            "finally", "for", "function", "global", "if", "import", "let", "local", "macro", "module", "quote", "return",
                            "struct", "true", "try", "using", "while", "abstract", "mutable", "primitive", "type", "id"])
"A model field name for a layer's field (Django's: lower case, a trailing `_` gets `field`; here also a valid Julia name)."
function ogr_model_field_name(name::AbstractString)
    s = replace(lowercase(name), r"[^a-z0-9_]" => "_")
    endswith(s, "_") && (s *= "field")
    (isempty(s) || isdigit(s[1])) && (s = "f_" * s)
    s in JULIA_RESERVED ? s * "_field" : s
end

"The layer's geometry type for a model field (Django's ogrinspect: `PointField`, `MultiPolygonField` with `multi_geom`)."
function ogr_geom_field_type(l::Layer, multi_geom::Bool)
    g = l.geom_type
    multi_geom && haskey(MULTI_OF, g) && (g = MULTI_OF[g])
    get(Dict("POINT" => "PointField", "LINESTRING" => "LineStringField", "POLYGON" => "PolygonField", "MULTIPOINT" => "MultiPointField",
             "MULTILINESTRING" => "MultiLineStringField", "MULTIPOLYGON" => "MultiPolygonField", "GEOMETRYCOLLECTION" => "GeometryCollectionField"),
        g, "GeometryField")
end

"""
    ogrinspect_mapping(source; geom_name = "geom", layer_key = 1, multi_geom = false) -> Vector{Pair{String,String}}

A `LayerMapping` mapping for the model `ogrinspect` writes (Django's `gis.utils.mapping`): each model field
to its layer field, and `geom_name` to the geometry type.
"""
function ogrinspect_mapping(source; geom_name::AbstractString = "geom", layer_key = 1, multi_geom::Bool = false)
    l = (source isa DataSource ? source : DataSource(string(source)))[layer_key]
    out = Pair{String,String}[ogr_model_field_name(f.name) => f.name for f in l.fields]
    g = l.geom_type
    multi_geom && haskey(MULTI_OF, g) && (g = MULTI_OF[g])
    push!(out, String(geom_name) => g)
    out
end

"""
    ogrinspect(source, model_name; layer_key = 1, srid = nothing, multi_geom = false, name_field = nothing,
               imports = true, decimal = false, blank = false, null = false, geom_name = "geom") -> String

Juango model code for a data source's layer (Django's `ogrinspect`): a field for each of its fields (OFTReal a
`FloatField`, or a `DecimalField` for those in `decimal`; OFTInteger an `IntegerField`, OFTInteger64 a
`BigIntegerField`; OFTString a `CharField` of its width; dates and times), and a geometry field. `srid` is the
layer's (`identify_srid`): left out for 4326, `-1` when it's unknown. `decimal`, `blank` and `null` are `true` for
every field or a list of the layer's field names (or `geom_name`). `name_field`: a `Base.show` printing it.
"""
function ogrinspect(source, model_name::AbstractString; layer_key = 1, srid = nothing, multi_geom::Bool = false, name_field = nothing,
                    imports::Bool = true, decimal = false, blank = false, null = false, geom_name::AbstractString = "geom")
    l = (source isa DataSource ? source : DataSource(string(source)))[layer_key]
    inlist(opt, name) = opt === true || opt isa Union{AbstractVector,Tuple} && any(x -> string(x) == name, opt)
    function kwstr(name)
        s = String[]
        inlist(null, name) && push!(s, "null = true")
        inlist(blank, name) && push!(s, "blank = true")
        s
    end
    call(t, args) = t * "(" * join(args, ", ") * ")"
    lines = String[]
    if imports
        push!(lines, "# This is an auto-generated Juango model module created by ogrinspect.", "using Juango", "using Juango.GIS", "")
    end
    push!(lines, "@model struct $model_name")
    for f in l.fields
        mf = ogr_model_field_name(f.name)
        kws = kwstr(f.name)
        t = if f.type === :OFTReal
            inlist(decimal, f.name) ? call("DecimalField", ["max_digits = $(f.width)", "decimal_places = $(f.precision)", kws...]) : call("FloatField", kws)
        elseif f.type === :OFTInteger
            call("IntegerField", kws)
        elseif f.type === :OFTInteger64
            call("BigIntegerField", kws)
        elseif f.type === :OFTString
            call("CharField", ["max_length = $(f.width)", kws...])
        elseif f.type === :OFTDate
            call("DateField", kws)
        elseif f.type === :OFTDateTime
            call("DateTimeField", kws)
        elseif f.type === :OFTTime
            call("TimeField", kws)
        else
            throw(ArgumentError("Unknown field type $(f.type) in $mf"))
        end
        push!(lines, "    $mf = $t")
    end
    if l.geom_type != "NONE"
        s = srid !== nothing ? "srid = $srid" : l.srid === nothing ? "srid = -1" : l.srid == 4326 ? "" : "srid = $(l.srid)"
        push!(lines, "    $geom_name = " * call(ogr_geom_field_type(l, multi_geom), filter(!isempty, [s, kwstr(geom_name)...])))
    end
    push!(lines, "end")
    name_field === nothing || push!(lines, "", "Base.show(io::IO, x::$model_name) = print(io, x.$(ogr_model_field_name(string(name_field))))")
    join(lines, "\n")
end

"`manage.jl ogrinspect`'s `--mapping` output: the LayerMapping mapping as Julia code."
function ogrinspect_mapping_code(source, model_name; kw...)
    m = ogrinspect_mapping(source; kw...)
    "# Auto-generated LayerMapping mapping for the $model_name model\n$(lowercase(model_name))_mapping = Dict(\n" *
        join(["    $(repr(k)) => $(repr(v)),\n" for (k, v) in m]) * ")\n"
end
