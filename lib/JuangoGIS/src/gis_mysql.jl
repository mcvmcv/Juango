# --- MySQL and MariaDB's spatial support, and GeoDjango's per-backend feature flags (#544) ------------------------
#
# MySQL and MariaDB have spatial columns and functions of their own (no extension): geometry columns
# (`POINT REF_SYSTEM_ID=4326`, a SPATIAL index when NOT NULL), the spatial lookups Django's MySQL backend has, and the
# GIS functions they implement. They have no transform (geometries in another SRID are transformed in Julia first),
# no 3D storage, no geography and no rasters; `gis_features()` says what the current database has, as Django's
# `connection.features` and `connection.ops` do. SpatiaLite isn't supported: Juango's SQLite has no spatial extension.

"""
    GISFeatures

What a database's spatial backend has (Django's `BaseSpatialFeatures`, `DatabaseFeatures` and the operations'
`gis_operators`, `unsupported_functions` and `disallowed_aggregates`), from `gis_features()`. `has_function(feat,
"Area")` is Django's `has_Area_function`.
"""
struct GISFeatures
    name::String                          # "postgis", "mysql" (MariaDB's too) or "" (no spatial backend)
    gis_enabled::Bool
    has_spatialrefsys_table::Bool
    supports_add_srs_entry::Bool
    supports_geometry_field_introspection::Bool
    supports_geography::Bool
    supports_3d_storage::Bool
    supports_3d_functions::Bool
    supports_transform::Bool
    supports_null_geometries::Bool
    supports_empty_geometries::Bool
    supports_distance_geodetic::Bool
    supports_length_geodetic::Bool
    supports_perimeter_geodetic::Bool
    supports_area_geodetic::Bool
    supports_num_points_poly::Bool
    supports_dwithin_distance_expr::Bool
    supports_raster::Bool
    supports_geometry_field_unique_index::Bool
    can_alter_geometry_field::Bool
    supports_tolerance_parameter::Bool
    empty_intersection_returns_none::Bool
    unsupported_geojson_options::Set{String}
    gis_operators::Set{String}            # the spatial lookups
    unsupported_functions::Set{String}
    disallowed_aggregates::Set{String}    # "Extent", "Extent3D", "Collect", "MakeLine", "Union"
end

"Every GIS function's name (Django's `BaseSpatialOperations.unsupported_functions`, all of them)."
const GIS_FUNCTION_NAMES = Set(["Area", "AsGeoJSON", "AsGML", "AsKML", "AsSVG", "AsWKB", "AsWKT", "Azimuth", "BoundingCircle",
    "Centroid", "ClosestPoint", "Difference", "Distance", "Envelope", "ForcePolygonCW", "FromWKB", "FromWKT", "GeoHash",
    "GeometryDistance", "GeometryType", "Intersection", "IsEmpty", "IsValid", "Length", "LineLocatePoint", "MakeValid",
    "MemSize", "NumDimensions", "NumGeometries", "NumPoints", "Perimeter", "PointOnSurface", "Reverse", "Rotate", "Scale",
    "SnapToGrid", "SymDifference", "Transform", "Translate", "Union"])
const POSTGIS_OPERATORS = Set(vcat(collect(keys(SPATIAL_FUNCS)), collect(keys(BBOX_OPS)),
    ["relate", "isempty", "isvalid", "geom_type", "distance_lt", "distance_lte", "distance_gt", "distance_gte", "dwithin"]))
"Django's MySQL gis_operators (MariaDB's: no covers, coveredby before 12.0.1; relate), the MBR ones as MySQL names them."
const MYSQL_OPERATORS = Dict("bbcontains" => "MBRContains", "bboverlaps" => "MBROverlaps", "contained" => "MBRWithin",
    "contains" => "ST_Contains", "crosses" => "ST_Crosses", "disjoint" => "ST_Disjoint", "equals" => "ST_Equals",
    "exact" => "ST_Equals", "intersects" => "ST_Intersects", "overlaps" => "ST_Overlaps", "same_as" => "ST_Equals",
    "touches" => "ST_Touches", "within" => "ST_Within")

"""
    gis_features(; db = nothing) -> GISFeatures

The spatial features of the current database (or `db`'s alias): PostGIS's on PostgreSQL, MySQL's or MariaDB's
(Django's flags for each, by the server's version), none on SQLite (`gis_enabled = false`).
"""
function gis_features(; db = nothing)
    b = db === nothing ? backend() : with_db(backend, db)
    b isa PostgresBackend && return POSTGIS_FEATURES
    b isa MySQLBackend || return NO_GIS_FEATURES
    mariadb, version = db === nothing ? my_gis_server() : with_db(my_gis_server, db)
    ops = Set(keys(MYSQL_OPERATORS))
    unsupported = Set(["AsGML", "AsKML", "AsSVG", "Azimuth", "BoundingCircle", "ClosestPoint", "ForcePolygonCW", "GeometryDistance",
                       "IsEmpty", "LineLocatePoint", "MakeValid", "MemSize", "NumDimensions", "Perimeter", "PointOnSurface", "Reverse",
                       "Rotate", "Scale", "SnapToGrid", "Transform", "Translate"])
    aggs = Set(["Extent", "Extent3D", "MakeLine", "Union"])
    if mariadb
        push!(ops, "relate", "distance_lt", "distance_lte", "distance_gt", "distance_gte")
        delete!(unsupported, "PointOnSurface")
        if version < v"12.0.1"
            union!(unsupported, ["GeoHash", "IsValid"])
            push!(aggs, "Collect")
        else
            push!(ops, "coveredby")
        end
    else
        push!(ops, "covers", "coveredby", "distance_lt", "distance_lte", "distance_gt", "distance_gte")
    end
    "IsValid" in unsupported || push!(ops, "isvalid")
    GISFeatures("mysql", true, false, false, true, false, false, false, false, false, false, true, false, false, false, false,
                true, false, mariadb, true, false, false, mariadb || version < v"9.5" ? Set(["crs"]) : Set{String}(), ops,
                unsupported, aggs)
end
const POSTGIS_FEATURES = GISFeatures("postgis", true, true, true, true, true, true, true, true, true, true, true, true, false, true,
    true, true, true, true, true, false, true, Set{String}(), POSTGIS_OPERATORS, Set{String}(), Set{String}())
const NO_GIS_FEATURES = GISFeatures("", false, false, false, false, false, false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false, Set{String}(), Set{String}(), copy(GIS_FUNCTION_NAMES),
    Set(["Extent", "Extent3D", "Collect", "MakeLine", "Union"]))

"Django's `features.has_<name>_function`: whether the backend has the GIS function `name` (\"Area\", \"AsGeoJSON\", ...)."
function has_function(f::GISFeatures, name::AbstractString)
    name in GIS_FUNCTION_NAMES || throw(ArgumentError("has_$(name)_function isn't valid. Is \"$name\" missing from the GIS functions?"))
    !(name in f.unsupported_functions)
end
# (Django's derived flags)
supports_relate_lookup(f::GISFeatures) = "relate" in f.gis_operators
supports_crosses_lookup(f::GISFeatures) = "crosses" in f.gis_operators
supports_isvalid_lookup(f::GISFeatures) = has_function(f, "IsValid")
supports_distances_lookups(f::GISFeatures) = has_function(f, "Distance")
supports_collect_aggr(f::GISFeatures) = !("Collect" in f.disallowed_aggregates)
supports_extent_aggr(f::GISFeatures) = !("Extent" in f.disallowed_aggregates)
supports_make_line_aggr(f::GISFeatures) = !("MakeLine" in f.disallowed_aggregates)
supports_union_aggr(f::GISFeatures) = !("Union" in f.disallowed_aggregates)

"Whether the server is MariaDB, and its version (remembered per database URL)."
function my_gis_server()
    url = backend().url
    lock(SRID_LOCK) do
        get!(MY_GIS_SERVERS, url) do
            v = string(only(collect(execute("SELECT VERSION() AS v")))[:v])
            m = match(r"^(\d+)\.(\d+)\.(\d+)", v)
            (occursin("MariaDB", v), m === nothing ? v"0" : VersionNumber(parse.(Int, m.captures)...))
        end
    end
end
const MY_GIS_SERVERS = Dict{String,Tuple{Bool,VersionNumber}}()

# --- columns, values and indexes -------------------------------------------------------------------------------

function geometry_column_type(::MySQLBackend, of)
    t, s, geog = geo_parse_of(of)
    geog && throw(ImproperlyConfigured("MySQL and MariaDB have no geography columns (geography = true is PostGIS's)"))
    endswith(t, "Z") && throw(ImproperlyConfigured("MySQL and MariaDB don't store 3D geometries (dim = 3 is PostGIS's)"))
    "$t REF_SYSTEM_ID=$s"
end
"A spatial index: MySQL's SPATIAL index, which only a NOT NULL column can have (nothing for a nullable one, as Django's)."
my_gis_index_sql(b, table, c, ine) = c.null ? String[] :
    ["CREATE SPATIAL INDEX $ine$(quote_name(b, index_name(table, c))) ON $(quote_name(b, table)) ($(quote_name(b, c.name)))"]

"Whether text is MySQL's own geometry value: its SRID's 4 bytes, then WKB (whose first byte, the byte order, is 0 or 1)."
my_gis_internal(v::AbstractString) = sizeof(v) >= 9 && codeunit(v, 5) <= 0x01
"MySQL's own geometry value (the SRID, little-endian, then WKB) as a geometry."
function my_gis_decode(v::AbstractString)
    b = Vector{UInt8}(codeunits(v))
    srid = Int(reinterpret(UInt32, b[1:4])[1])
    parse_wkb(b[5:end]; srid = srid)
end
"A geometry in the field's SRID, transformed in Julia when it's in another (MySQL can't transform)."
my_gis_in_srid(g::Geometry, srid) = g.srid == srid || g.srid <= 0 ? g : transform(g, srid)
"A geometry parameter as MySQL takes it: its WKB as hex, with the SRID (WKB, as Django's: MariaDB's WKT dialect is narrower)."
my_gis_param(g::Geometry, srid) = ("ST_GeomFromWKB(UNHEX(?), $srid)", Any[hexwkb(my_gis_in_srid(g, srid))])
my_gis_unsupported(what) = throw(Juango.NotSupportedError("$what is not supported by MySQL/MariaDB."))

# --- lookups ---------------------------------------------------------------------------------------------------

"A spatial lookup on MySQL or MariaDB (Django's MySQL gis_operators), or nothing when it isn't one."
function my_gis_lookup(c::SQLCompiler, f::Field, col, lookup, value)
    lookup == "exact" && value === nothing && return nothing
    feats = gis_features()
    (value isa Raster || value isa Tuple && !isempty(value) && value[1] isa Raster) && my_gis_unsupported("Raster lookups")
    known = haskey(SPATIAL_FUNCS, lookup) || haskey(BBOX_OPS, lookup) || lookup in POSTGIS_OPERATORS
    known || return nothing
    lookup in feats.gis_operators || throw(Juango.NotSupportedError("The '$lookup' spatial lookup is not supported by MySQL/MariaDB."))
    if haskey(MYSQL_OPERATORS, lookup) || lookup in ("covers", "coveredby")
        fn = get(MYSQL_OPERATORS, lookup, lookup == "covers" ? "MBRCovers" : "MBRCoveredBy")
        g, ps = geom_rhs(c, f, lookup, value)
        return "$fn($col, $g)", ps
    end
    if lookup == "relate"
        (value isa Tuple && length(value) == 2) ||
            throw(ArgumentError("relate takes (geometry, pattern), e.g. (Point(1, 2), \"T*T***FF*\"), got $(repr(value))"))
        pat = value[2]
        (pat isa AbstractString && occursin(r"^[012TF*]{9}$"i, pat)) || throw(ArgumentError("Invalid intersection matrix pattern \"$pat\"."))
        g, ps = geom_rhs(c, f, lookup, value[1])
        return "ST_Relate($col, $g, ?)", vcat(ps, Any[String(pat)])
    end
    if lookup == "isvalid"
        value isa Bool || throw(LookupError("'$lookup' takes true or false"))
        return value ? "ST_IsValid($col)" : "NOT ST_IsValid($col)", Any[]
    end
    # distance_lt, ...: ST_Distance_Sphere in metres for a geodetic field (a D, or a number of metres), else
    # ST_Distance in the field's units (a D converted to them)
    (value isa Tuple && length(value) in (2, 3)) || throw(ArgumentError("2 or 3-element tuple required for '$lookup' lookup."))
    length(value) == 3 && value[3] != "spheroid" && throw(ArgumentError("For 3-element tuples the last argument must be the 'spheroid' directive."))
    g, ps = geom_rhs(c, f, lookup, value[1])
    _, srid, _ = geo_spec(f)
    geodetic = is_geodetic(f)
    d = value[2]
    dsql, dps = d isa Expression ? compile_expr(c, d) : d isa D ? (geo_literal(geodetic ? d.m : d.m / srid_info(srid)[2]), Any[]) :
                d isa Real ? (geo_literal(d), Any[]) :
                throw(ArgumentError("'$lookup' takes a distance (D(km = 5), a number or an expression), got $(repr(d))"))
    op = Dict("distance_lt" => "<", "distance_lte" => "<=", "distance_gt" => ">", "distance_gte" => ">=")[lookup]
    lhs = geodetic ? "ST_Distance_Sphere($col, $g)" : "ST_Distance($col, $g)"
    "$lhs $op $dsql", vcat(ps, dps)
end

# --- functions -------------------------------------------------------------------------------------------------

"A GIS function on MySQL or MariaDB: the ones it has, with geometries in the first argument's SRID (transformed in Julia)."
function my_gis_compile(c::SQLCompiler, e::GeoFunc)
    feats = gis_features()
    has_function(feats, e.name) || throw(Juango.NotSupportedError("This backend doesn't support the $(e.name) function."))
    srid = isempty(e.geoms) ? nothing : geo_arg_srid(c, e, 1, e.geoms[1])
    parts = Tuple{String,Vector{Any}}[]
    for (i, a) in enumerate(e.geoms)
        s = geo_arg_srid(c, e, i, a)
        if a isa Geometry
            push!(parts, my_gis_param(a, something(srid, a.srid)))
        elseif a isa Union{AbstractString,F}
            col, _ = geo_field(c, a isa F ? a.name : a)
            srid === nothing || s === nothing || s == srid || my_gis_unsupported("Transforming a geometry field to another SRID")
            push!(parts, (col, Any[]))
        else
            sql, ps = compile_expr(c, a)
            srid === nothing || s === nothing || s == srid || my_gis_unsupported("Transforming a geometry to another SRID")
            push!(parts, (sql, ps))
        end
    end
    for x in e.params
        push!(parts, x isa Expression ? compile_expr(c, x) : x isa SQLFragment ? (x.sql, Any[]) : (geo_literal(x), Any[]))
    end
    sqls, ps = first.(parts), reduce(vcat, last.(parts); init = Any[])
    geodetic = srid !== nothing && srid_is_geodetic(srid)
    n = e.name
    if n == "Distance"
        geodetic && return "ST_Distance_Sphere($(sqls[1]), $(sqls[2]))", ps                 # (metres)
        return measure_scale_sql("ST_Distance($(sqls[1]), $(sqls[2]))", srid_factor(srid)), ps
    elseif n in ("Area", "Length")
        geodetic && throw(Juango.NotSupportedError(n == "Area" ? "Area on geodetic coordinate systems not supported." :
                                                   "This backend doesn't support Length on geodetic fields"))
        return measure_scale_sql("$(e.func)($(sqls[1]))", srid_factor(srid), n == "Area" ? 2 : 1), ps
    elseif n == "AsGeoJSON"
        # (MySQL's options: 1 a bounding box, 2 a short CRS; precision is required, as Django's as_mysql)
        return "ST_AsGeoJSON($(sqls[1]), $(sqls[2]), $(sqls[3]))", ps
    elseif n == "NumPoints"
        return "ST_NumPoints($(sqls[1]))", ps
    elseif n == "GeometryType"
        return "ST_GeometryType($(sqls[1]))", ps
    elseif n in ("FromWKB", "FromWKT")
        return "$(e.func)($(join(sqls, ", ")))", ps
    elseif n == "Union"
        return "ST_Union($(sqls[1]), $(sqls[2]))", ps
    end
    e.func * "(" * join(sqls, ", ") * ")", ps
end
