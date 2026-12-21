# GIS: reading vector data (shapefiles, GeoJSON, CSV, VRT, GeoPackage, KML, GML) and importing it into models, without GDAL ---------------
#
#     ds = DataSource("data/cities.shp")                     # Django's gdal.DataSource: layers of features
#     layer = ds[1]; length(layer); field_names(layer); geom_type(layer); layer.srid
#     for feat in layer  feat["Name"], feat.geom  end
#     lm = LayerMapping(City, "data/cities.shp", Dict("name" => "Name", "point" => "POINT"))
#     save!(lm; strict = true)                               # Django's LayerMapping(...).save()
#     print(ogrinspect("data/cities.shp", "City"))           # a model for the file (manage.jl ogrinspect)
#
# GDAL reads them (gis_gdal.jl), as Django's: any vector format GDAL_jll's drivers open (shapefiles, GeoJSON, CSV,
# GeoPackage, KML/KMZ, GML, OGR's VRT, ...), read whole into Juango's Layer and Feature values. The field types are
# OGR's (:OFTInteger, :OFTInteger64, :OFTReal, :OFTString, :OFTDate, :OFTDateTime, :OFTTime, :OFTBinary). Layers and
# features are indexed from 1, as Julia's arrays; a feature's `fid` is OGR's.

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
    decode = decoder(encoding)                         # (an unknown encoding fails here, as Django's LookupError)
    isfile(path) || throw(DataSourceError("Could not open the datasource at '$path'"))
    ext = lowercase(splitext(path)[2])
    ext == ".vrt" && vrt_check(path)
    drv, layers = try
        gdal_read_vector(path, decode; vrt = ext == ".vrt")
    catch e
        # (a KMZ without GDAL's LIBKML driver: its zipped doc.kml, through GDAL's /vsizip/)
        e isa DataSourceError && ext == ".kmz" || rethrow()
        try
            gdal_read_vector("/vsizip/" * abspath(path) * "/doc.kml", decode)
        catch
            rethrow(e)
        end
    end
    DataSource(String(path), drv, layers, String(encoding))
end

# --- text encodings of a data source's strings (Django decodes the bytes GDAL gives with `encoding`) -------------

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

# --- spatial reference systems: an EPSG code from a .prj's WKT ---------------------------------------

const WELL_KNOWN_SRIDS = Dict("WGS84" => 4326, "WGS72" => 4322, "NAD83" => 4269, "NAD27" => 4267)
# geographic systems by their datum (ESRI's D_ names and OGC's), on the Greenwich meridian
"""
    identify_srid(wkt) -> Int or nothing

The EPSG code of a projection's WKT (a shapefile's .prj, OGC's or ESRI's; Django's `SpatialReference.srid` after GDAL's
`identify_epsg`): its own `AUTHORITY["EPSG", ...]`, else the code PROJ's proj_identify matches it to with a confidence
of 70% or more (as GDAL's FindMatches). Nothing when none matches.
"""
function identify_srid(wkt::AbstractString)
    m = match(r"AUTHORITY\[\"EPSG\",\s*\"?(\d+)\"?\]\]\s*$", wkt)
    m !== nothing && return parse(Int, m[1])
    proj_identify_epsg(wkt)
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

- `transform`: geometries in another SRID than the field's are transformed (by PostGIS; in Julia on other databases). It needs the source's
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
        push!(lines, "# This is an auto-generated Juango model module created by ogrinspect.", "using Juango", "using JuangoGIS", "")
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
