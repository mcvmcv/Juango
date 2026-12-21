"""
    JuangoGIS

GeoDjango for Juango: geometry and raster fields on PostGIS, spatial lookups and functions,
distances and areas, GeoJSON, WKT and KML, shapefiles and LayerMapping, spatial references and
GeoIP2. Load it next to Juango:

    using Juango, JuangoGIS

and add `"juangogis"` to `INSTALLED_APPS` for the KML templates and the `ogrinspect` command.
"""
module JuangoGIS

# (the JLLs first: loaded after Juango, their dependencies' __init__s were recompiled on every load)
import GEOS_jll, PROJ_jll, GDAL_jll
using Juango
using Dates, Printf
using PrecompileTools: @setup_workload, @compile_workload
# Juango's internals the GIS code uses, and the functions it adds methods to (the field-kind hooks
# of db/fieldkinds.jl, compile_expr, convert_result, is_valid, ...)
import Juango:
    adapt_param, Aggregate, CommandError, parse_flags, alias, all_fields, all_models, annotate, App, atomic, backend, BadRequest, cache, chain,
    compile_expr, contains_aggregate, contains_window, convert_result, ConvertedExpression, DatabaseBackend,
    DBInterface, Decimal, difference, display_string, DoesNotExist, env, escape_html, execute, Expression, extra, F,
    Field, field_message, FieldDoesNotExist, findfield, Func, geometry_expr_sql, geometry_length_sql,
    geometry_measure_result, geometry_placeholder, georss_coords, georss_geometry, georss_point, get_field,
    get_fields, get_model, gettext, gis_aggregate_arg, gis_aggregate_value, Http404, HttpResponse,
    ImproperlyConfigured, index_name, interpolate, intersection, is_measure, is_valid, JSON, json_scalar,
    kind_column_of, kind_column_type, kind_form_value, kind_from_db, kind_index_sql, kind_lookup, kind_path_lookup,
    kind_placeholder, kind_serial_value, kind_to_db, kind_widget, kind_widget_attrs, label, lookup, LookupError, Model, model_name,
    model_of, modelmeta, ms, name_view!, NOTFOUND, num, objects, opt, OuterRef, output_field, parse_csv, parse_xml,
    path, PostgresBackend, MySQLBackend, prefix, QuerySet, quote_name, raw, ref, refs_columns, register_field_kind!,
    related_model, render_to_string, request, Request, resolve_path, Reverse, reverse_url, root, save!, scale,
    serialize_format, serialize_object, settings, Sitemap, Sockets, SQLCompiler, SQLite, sqlite_run, Subquery, text,
    unzip_entries, using_db, validate, Value, value_result, vendor, Widget, with_db, within, xml_elements, xml_text,
    xml_type, XMLElement, zip_bytes

export
    GeometryField, PointField, LineStringField, PolygonField, MultiPointField, MultiLineStringField,
    MultiPolygonField, GeometryCollectionField, Point, LineString, Polygon, MultiPoint, MultiLineString,
    MultiPolygon, GeometryCollection, D, A, unit_attname, Distance, Area, GeoLength, AsGeoJSON, geojson,
    from_geojson, wkt, ewkt, parse_wkt, parse_wkb, coords, num_points, extent, wkb, ewkb, hexwkb, hexewkb,
    parse_geometry, GeoFunc, AsGML, AsKML, AsSVG, AsWKB, AsWKT, Azimuth, BoundingCircle, Centroid, ClosestPoint,
    Difference, Envelope, ForcePolygonCW, FromWKB, FromWKT, GeoHash, GeometryDistance, GeometryType, Intersection,
    IsEmpty, IsValid, LineLocatePoint, MakeValid, MemSize, NumDimensions, NumGeometries, NumPoints, Perimeter,
    PointOnSurface, Rotate, Scale, SnapToGrid, SymDifference, Transform, Translate, GeoUnion, Extent, Collect,
    MakeLine, kml, compress_kml, render_to_kml, render_to_kmz, kml_view, kmz_view, kml_urls, KMLSitemap, KMZSitemap,
    GeoIP2, GeoIP2Exception, AddressNotFoundError, country, country_code, country_name, city, lat_lon, lon_lat,
    geos, geoip_metadata, is_valid, valid_reason, make_valid, is_simple, is_ring, is_closed, num_geom, num_coords,
    line_merge, normalize_geom, point_on_surface, CircularString, CompoundCurve, CurvePolygon, MultiCurve,
    MultiSurface, has_curve, get_linear_geometry, get_curve_geometry, OGREnvelope, ll, ur, expand_to_include!,
    Driver, driver_count, SpatialReference, SRSException, CoordTransform, transform, GEOSException, juango_epsg_codes,
    identify_epsg, WKTReader, WKBReader, WKTWriter, WKBWriter, write_hex, PreparedGeometry, prepared, contains_properly, fromfile,
    LinearRing, is_counterclockwise, num_interior_rings, exterior_ring, interior_ring, geom_typeid, geom_srs, set_3d, set_measured,
    close_rings, geom_count, point_count, wkb_size, field_widths, field_precisions, test_capability, Extent3D, set_metadata!,
    pixel_count, color_interp, auth_name, auth_code, to_esri, from_esri,
    OGRGeomType, ogr_geom_type, ogr_wkt, ogr_ewkt, ogr_wkb, to_multi, from_bbox, gml, from_gml, geojson_check_crs,
    hasz, hasm, equals_identical, SpatialRefSys, spatial_ref_sys, geometry_columns, area, geom_length, geom_dims,
    geom_type, centroid, envelope, convex_hull, boundary, intersects, disjoint, within, distance, simplify,
    interpolate, interpolate_normalized, project, project_normalized, intersection, difference, sym_difference,
    unary_union, equals, buffer, buffer_with_style, relate, relate_pattern, touches, crosses, overlaps, covers,
    covered_by, DataSource, DataSourceError, Layer, Feature, OGRFieldDef, field_names, field_types, get_fields,
    get_geoms, set_spatial_filter!, ogr_field, identify_srid, LayerMapping, LayerMapError, LayerMappingError,
    InvalidString, InvalidDecimal, InvalidInteger, MissingForeignKey, ogrinspect, ogrinspect_mapping, Raster,
    RasterBand, RasterXY, RasterError, RasterField, geotransform, set_geotransform!, band_data, band_data!,
    band_statistics, from_pgraster, to_pgraster, hexpgraster, warp, raster_info, raster_srs, vsi_buffer, is_vsi_based, BaseGeometryWidget, OpenLayersWidget, OSMWidget, GISModelAdmin,
    widget_serialize, widget_deserialize, GISFeatures, gis_features, has_function

include("gis.jl")
include("gis_kml.jl")
include("gis_geos.jl")        # GEOS (GEOS_jll): predicates, overlays, buffers, validity, simplify, WKT/WKB writers, ...
include("gis_gdal.jl")        # GDAL (GDAL_jll): opening and reading vector data sources
include("gis_datasource.jl")  # DataSource (read by GDAL), LayerMapping, ogrinspect
include("gis_ogr.jl")         # OGRGeomType, OGR's WKT/WKB, GML, curves, Driver; GeoJSON CRS checks
include("gis_srs.jl")         # SpatialReference (WKT, EPSG, PROJ strings, through PROJ)
include("gis_proj.jl")        # PROJ (PROJ_jll): definitions, EPSG codes, CoordTransform and transform
include("gis_geos_api.jl")    # WKT/WKB readers, GEOS's and OGR's smaller APIs
include("gis_geoip2.jl")      # GeoIP2: MaxMind DB files, in plain Julia
include("gis_raster.jl")      # rasters (read, written, warped and transformed by GDAL) and RasterField (PostGIS raster)
include("gis_mysql.jl")      # MySQL and MariaDB spatial columns, lookups and functions; gis_features()
include("gis_widgets.jl")     # the map widgets (Django's OpenLayersWidget, OSMWidget) and GISModelAdmin

"JuangoGIS's app (Django's django.contrib.gis): the KML templates (../templates) and `ogrinspect`."
const GIS_APP = App("gis"; name = "juangogis", verbose_name = "GIS", path = dirname(@__DIR__),
                    commands = Dict("ogrinspect" => ("Write a model for a shapefile or GeoJSON layer: ogrinspect <path> <ModelName> [--mapping] [--multi-geom] [--srid N] [--layer N|name] [--geom-name geom] [--name-field f] [--decimal f,g] [--blank f,g|true] [--null f,g|true] [--no-imports]",
         function (args)
            pos, f = parse_flags([a in ("--mapping", "--multi-geom", "--no-imports") ? a * "=true" : a for a in args],   # (flags without values)
                                 ("mapping", "multi-geom", "srid", "layer", "geom-name", "name-field", "decimal", "blank", "null", "no-imports"))
            length(pos) == 2 || throw(CommandError("ogrinspect needs a data source and a model name: ogrinspect <path> <ModelName>"))
            lst(k) = (v = get(f, k, nothing); v === nothing ? false : v == "true" || v === true ? true : split(string(v), ","))
            lk = get(f, "layer", "1"); lk = something(tryparse(Int, string(lk)), string(lk))
            gname = string(get(f, "geom-name", "geom"))
            print(ogrinspect(pos[1], pos[2]; layer_key = lk, multi_geom = haskey(f, "multi-geom"), geom_name = gname,
                             srid = haskey(f, "srid") ? parse(Int, string(f["srid"])) : nothing,
                             name_field = get(f, "name-field", nothing), imports = !haskey(f, "no-imports"),
                             decimal = lst("decimal"), blank = lst("blank"), null = lst("null")), "\n")
            haskey(f, "mapping") && print("\n\n", ogrinspect_mapping_code(pos[1], pos[2]; layer_key = lk, multi_geom = haskey(f, "multi-geom"), geom_name = gname))
        end)))

include("precompile.jl")

function __init__()
    geos_reset!()
    proj_reset!()
    gdal_reset!()
    # (registries in Juango filled while JuangoGIS precompiles aren't saved: fill them at load time)
    register_field_kind!(:geometry)
    register_field_kind!(:raster)
    # geom__num_dimensions (Django 6.1's NumDimensions transform): 2, 3 or 4
    Juango.register_transform(lhs -> "ST_NDims($lhs)", "num_dimensions"; kinds = [:geometry], output = :int)
    Juango.register_package!(@__MODULE__)
end

end # module
