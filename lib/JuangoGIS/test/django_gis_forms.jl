# Django's gis_tests test_geoforms.py, ported (#227): GeometryFieldTest and SpecializedFieldTest's cleaning. A geometry
# form field is Juango's GeometryField (PointField, ...) in a Form, as any field.
# julia --project=test lib/JuangoGIS/test/django_gis_forms.jl   (see setup.jl)
#
# The map widgets (#546) are Django's BaseGeometryWidget, OpenLayersWidget and OSMWidget, drawn with Leaflet: their
# options and textarea are Django's (OSMWidgetTest, GeometryWidgetTests, test_override_attrs, test_field_string_value).
# A field without one has Juango's own map (its textarea shown, input in the field's SRID).
#
# Not translated: the custom-widget tests (test_custom_serialization_widget, test_max_geom_collections_custom_widget_uses_default:
# Juango's widgets are structs, not classes to subclass), test_subwidgets, rasters (test_raster_types), the logged
# message's escaping of control characters (Julia's escape_string, not Python's repr).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

dgo_errors(f, v) = try
    Juango.clean(f, v); nothing
catch e
    e isa Juango.ValidationError || rethrow()
    reduce(vcat, collect(values(e.errors)))
end

@testset "django gis_tests test_geoforms: GeometryFieldTest" begin
    # test_init: bad values are refused
    fld = GeometryField()
    for bad in ("blah", 3, "FoO", nothing, 0)
        @test dgo_errors(fld, bad) !== nothing
    end
    # test_srid: input without an SRID is in the field's; in another SRID, transformed to the field's (by PostGIS on PostgreSQL, else in Julia: #545)
    @test Juango.clean(GeometryField(srid = 4326), "POINT(5 23)").srid == 4326
    merc = "SRID=3857;POINT (-10615777.40976205 3473169.895707852)"
    g = Juango.clean(GeometryField(srid = 32140), merc)
    @test g.srid == 32140 && isapprox(g, Point(951640.547328465, 4219369.26171664; srid = 32140); atol = 1)
    # (a system Juango can't transform from: Django's transform_error)
    @test dgo_errors(GeometryField(srid = 32140), "SRID=999999;POINT (1 2)") ==
          ["An error occurred when transforming the geometry to the SRID of the geometry form field."]
    # test_widgets_reject_external_crs, test_nested_external_crs_rejected: GeoJSON whose CRS would make GDAL fetch or read
    # a file (a 400, Django's SuspiciousOperation), with Django's fixtures
    crsdir = joinpath(@__DIR__, "gis_data", "invalid", "external_crs")
    ext = read(joinpath(crsdir, "root.geojson"), String)
    for f in readdir(crsdir)
        e = try Juango.clean(GeometryField(), read(joinpath(crsdir, f), String)); nothing catch e; e end
        @test e isa Juango.BadRequest && e.msg == "GeoJSON input specified an external CRS."
    end
    # test_external_crs_variants_rejected
    for v in (replace(ext, "type" => "\\u0074\\u0079\\u0070\\u0065"), replace(ext, "link" => "\\u006c\\u0069\\u006e\\u006b"),
              replace(ext, "link" => "\\u004c\\u0049\\u004e\\u004b"), replace(ext, "\"type\"" => "\"TYPE\""), replace(ext, "\"link\"" => "\"LINK\""),
              replace(ext, "\"link\"" => "\"linkSuffix\""), replace(ext, "\"link\"" => "\"link \""), replace(ext, "\"link\"" => "\"url\""),
              replace(ext, "\"type\"" => "\"type\\u0000suffix\""))
        @test_throws Juango.BadRequest Juango.clean(GeometryField(), v)
    end
    # test_geojson_comments, test_geojson_single_quotes: not JSON, so not a geometry
    @test dgo_errors(GeometryField(), replace(ext, "\"link\"" => "/* comment */ \"link\"")) == ["Invalid geometry value."]
    @test dgo_errors(GeometryField(), replace(ext, "\"" => "'")) == ["Invalid geometry value."]
    # test_max_geom_collections_default, test_max_geom_collections_override, test_max_geom_collections_widget_without_deserialize
    @test JuangoGIS.geo_max_collections(GeometryField()) == JuangoGIS.MAX_GEOM_COLLECTIONS == 198
    nested(depth) = "GEOMETRYCOLLECTION(" ^ depth * "POINT(0 0)" * ")" ^ depth
    fld = GeometryField(max_geom_collections = 5)
    @test JuangoGIS.geo_max_collections(fld) == 5 && dgo_errors(fld, nested(6)) == ["Invalid geometry value."] && Juango.clean(fld, nested(5)) isa GeometryCollection
    @test dgo_errors(GeometryField(), nested(199)) == ["Invalid geometry value."] && Juango.clean(GeometryField(), nested(198)) isa GeometryCollection
    # (the same limit for WKB and GeoJSON input)
    @test dgo_errors(fld, hexewkb(parse_wkt(nested(6)))) == ["Invalid geometry value."] && Juango.clean(fld, hexewkb(parse_wkt(nested(5)))) isa GeometryCollection
    gj(depth) = "{\"type\": \"GeometryCollection\", \"geometries\": [" ^ depth * "{\"type\": \"Point\", \"coordinates\": [0, 0]}" * "]}" ^ depth
    @test dgo_errors(fld, gj(6)) == ["Invalid geometry value."]
    @test Juango.clean(fld, gj(5)) isa GeometryCollection
    # test_geojson_deeply_nested: JSON nested past what the parser takes is invalid input, not a crash
    @test dgo_errors(GeometryField(), "{\"type\": \"Point\", \"coordinates\": " * "[" ^ 200_000 * "]" ^ 200_000 * "}") == ["Invalid geometry value."]
    # (a name-type CRS with no name, or a known authority's code, is fine)
    @test Juango.clean(GeometryField(), """{"type": "Point", "coordinates": [0, 0], "crs": {"type": "name", "properties": {"href": "http://example.com/crs"}}}""") isa Point
    @test Juango.clean(GeometryField(), """{"type": "Point", "coordinates": [5, 23]}""") == Point(5, 23)
    # test_null
    @test dgo_errors(GeometryField(), nothing) == ["No geometry value provided."]
    @test Juango.clean(GeometryField(required = false), nothing) === nothing
    # test_geom_type: any type by default; PointField refuses the others
    for w in ("POINT(5 23)", "MULTIPOLYGON(((0 0, 0 1, 1 1, 1 0, 0 0)))", "LINESTRING(0 0, 1 1)")
        @test Juango.clean(GeometryField(), w) == parse_wkt(w)
    end
    @test Juango.clean(PointField(), "POINT(5 23)") == Point(5, 23)
    @test dgo_errors(PointField(), "LINESTRING(0 0, 1 1)") == ["Invalid geometry type."]
    # test_to_python: WKT, EWKT and HEXEWKB in; other text, a bad WKT or a FeatureCollection refused
    for w in ("POINT(5 23)", "MULTIPOLYGON(((0 0, 0 1, 1 1, 1 0, 0 0)))", "LINESTRING(0 0, 1 1)")
        @test Juango.clean(GeometryField(), w) == parse_wkt(w)
    end
    @test Juango.clean(GeometryField(), "0101000020E6100000000000000000F03F0000000000000040") == Point(1, 2)
    for bad in ("POINT(5)", "MULTI   POLYGON(((0 0, 0 1, 1 1, 1 0, 0 0)))", "BLAH(0 0, 1 1)",
                """{"type": "FeatureCollection", "features": [{"geometry": {"type": "Point", "coordinates": [508375, 148905]}, "type": "Feature"}]}""")
        @test dgo_errors(GeometryField(), bad) == ["Invalid geometry value."]
    end
    # test_to_python_different_map_srid: GeoJSON in
    @test Juango.clean(GeometryField(), """{ "type": "Point", "coordinates": [ 5.0, 23.0 ] }""") == Point(5, 23)
    # test_field_with_text_widget / has_changed: the same point is no change
    pf = PointField(srid = 4326, widget = :text)
    @test Juango.clean(pf, "POINT(5 23)") == Point(5, 23)
    @test dgo_errors(pf, "POINT(5)") == ["Invalid geometry value."]
    form = Form([:pt => PointField(srid = 4326)]; data = Dict("pt" => "POINT(5 23)"), initial = Dict(:pt => parse_wkt("SRID=4326;POINT(5 23)")))
    @test !has_changed(form)
    form = Form([:pt => PointField(srid = 4326)]; data = Dict("pt" => "POINT(5 23.0000001)"), initial = Dict(:pt => Point(5, 23)))
    @test !has_changed(form)                                      # (within a millionth)
    form = Form([:pt => PointField(srid = 4326)]; data = Dict("pt" => "POINT(5 24)"), initial = Dict(:pt => Point(5, 23)))
    @test has_changed(form)
    # (a form's errors)
    form = Form([:pt1 => PointField(srid = 4326), :pt2 => PointField(srid = 4326), :pt3 => PointField(srid = 4326)];
                data = Dict("pt1" => "SRID=4326;POINT(7.3 44)", "pt2" => "", "pt3" => "PNT(0)"))
    @test !is_valid(form) && form.errors[:pt2] == ["No geometry value provided."] && form.errors[:pt3] == ["Invalid geometry value."]
    @test form.cleaned_data[:pt1] == Point(7.3, 44)
end

@testset "django gis_tests test_geoforms: SpecializedFieldTest" begin
    # each specialized field takes its own type and refuses the others
    geoms = Dict("POINT" => "POINT(5 23)", "MULTIPOINT" => "MULTIPOINT(5 23, 13 27)", "LINESTRING" => "LINESTRING(0 0, 1 1)",
                 "MULTILINESTRING" => "MULTILINESTRING((0 0, 1 1), (2 2, 3 3))", "POLYGON" => "POLYGON((0 0, 0 1, 1 1, 0 0))",
                 "MULTIPOLYGON" => "MULTIPOLYGON(((0 0, 0 1, 1 1, 0 0)))",
                 "GEOMETRYCOLLECTION" => "GEOMETRYCOLLECTION(POINT(5 23), LINESTRING(0 0, 1 1))")
    fields = Dict("POINT" => PointField, "MULTIPOINT" => MultiPointField, "LINESTRING" => LineStringField,
                  "MULTILINESTRING" => MultiLineStringField, "POLYGON" => PolygonField, "MULTIPOLYGON" => MultiPolygonField,
                  "GEOMETRYCOLLECTION" => GeometryCollectionField)
    for (t, F_) in fields
        f = F_()
        @test Juango.clean(f, geoms[t]) == parse_wkt(geoms[t])
        for (t2, w) in geoms
            t2 == t && continue
            @test dgo_errors(f, w) == ["Invalid geometry type."]
        end
        form = Form([:f => F_()]; data = Dict("f" => geoms[t]))
        @test is_valid(form)
        @test occursin("data-geom-type=\"$t\"", Juango.widget_html(form[:f]))
    end
end

# (the options a map widget renders, as JSON, and its textarea)
dgw_options(html, id) = JSON.parse(match(Regex("<script id=\"$(id)_mapwidget_options\" type=\"application/json\">(.*?)</script>"), html)[1])
dgw_textarea(html, id) = match(Regex("<textarea id=\"$id\"[^>]*>([^<]*)</textarea>"), html)

@testset "django gis_tests test_geoforms: the map widgets (#546)" begin
    # test_override_attrs: BaseGeometryWidget's defaults; a widget's attrs override them, the field sets geom_type
    w = BaseGeometryWidget()
    @test w.attrs["base_layer"] === nothing && w.attrs["geom_type"] == "GEOMETRY" && w.attrs["map_srid"] == 4326 && w.attrs["display_raw"] === false
    form = Form([:p => PointField(widget = OpenLayersWidget(attrs = Dict("base_layer" => "some-test-file", "map_srid" => 1234)))])
    html = Juango.widget_html(form[:p])
    @test dgw_options(html, "id_p") == Dict("base_layer" => "some-test-file", "geom_type" => "POINT", "map_srid" => 1234, "display_raw" => false,
                                            "required" => true, "id" => "id_p", "geom_name" => "Point")
    # OSMWidgetTest: test_osm_widget, test_default_lat_lon
    form = Form([:p => PointField(widget = OSMWidget())]; data = Dict("p" => "SRID=4326;POINT(9.052734375 42.451171875)"))
    html = Juango.widget_html(form[:p])
    @test occursin("\"base_layer\": \"osm\"", html) && occursin("<textarea id=\"id_p\"", html)
    w = OSMWidget()
    @test (w.attrs["default_lon"], w.attrs["default_lat"], w.attrs["default_zoom"]) == (5, 47, 12)
    form = Form([:p => PointField(widget = OSMWidget(attrs = Dict("default_lon" => 20, "default_lat" => 30, "default_zoom" => 17)))])
    @test dgw_options(Juango.widget_html(form[:p]), "id_p") ==
          Dict("base_layer" => "osm", "geom_type" => "POINT", "map_srid" => 3857, "display_raw" => false, "default_lon" => 20,
               "default_lat" => 30, "default_zoom" => 17, "required" => true, "id" => "id_p", "geom_name" => "Point")
    # GeometryWidgetTests.test_get_context_attrs: get_context's attrs override the widget's; geom_name is OGR's name
    ctx = Juango.get_context(BaseGeometryWidget(attrs = Dict("geom_type" => "POINT")), "point", nothing, Dict("geom_type" => "POINT2"))
    @test ctx["widget"]["attrs"]["geom_type"] == "POINT2"
    @test Juango.get_context(BaseGeometryWidget(attrs = Dict("geom_type" => "POLYGON")), "polygon", nothing)["widget"]["attrs"]["geom_name"] == "Polygon"
    @test Juango.get_context(BaseGeometryWidget(attrs = Dict("geom_type" => "GEOMETRY")), "geometry", nothing)["widget"]["attrs"]["geom_name"] == "Geometry"
    # test_invalid_values, test_deserialize_logs_trimmed_value: nothing, with an error logged
    for bad in ("POINT(5)", "MULTI   POLYGON(((0 0, 0 1, 1 1, 1 0, 0 0)))", "BLAH(0 0, 1 1)",
                """{"type": "FeatureCollection", "features": [{"geometry": {"type": "Point", "coordinates": [508375, 148905]}, "type": "Feature"}]}""")
        @test (@test_logs (:error, r"^Error creating geometry from value") widget_deserialize(BaseGeometryWidget(), bad)) === nothing
    end
    @test_logs (:error, "Error creating geometry from value '$("x" ^ 4096)… <trimmed 904 chars out of 5000>' (String input unrecognized as WKT EWKT, and HEXEWKB.)") widget_deserialize(BaseGeometryWidget(), "x" ^ 5000)
    # test_field_string_value: a valid value is shown as GeoJSON in the map's SRID (3857), an empty or invalid one as nothing
    form = Form([:pt1 => PointField(srid = 4326, widget = OpenLayersWidget()), :pt2 => PointField(srid = 4326, widget = OpenLayersWidget()),
                 :pt3 => PointField(srid = 4326, widget = OpenLayersWidget())];
                data = Dict("pt1" => "SRID=4326;POINT(7.3 44)", "pt2" => "", "pt3" => "PNT(0)"))
    html = @test_logs (:error, r"PNT\(0\)") Juango.widget_html(form[:pt1]) * Juango.widget_html(form[:pt2]) * Juango.widget_html(form[:pt3])
    pt1 = from_geojson(Juango.html_unescape(dgw_textarea(html, "id_pt1")[1]))
    @test isapprox(pt1, transform(Point(7.3, 44), 3857); atol = 1e-6)        # (EPSG:3857)
    for id in ("id_pt2", "id_pt3")
        @test occursin("<textarea id=\"$id\" class=\"vSerializedField required\" cols=\"150\" rows=\"10\" name=\"$(id[4:end])\" hidden></textarea>", html)
    end
    # test_to_python_different_map_srid: GeoJSON (and WKT without an SRID) from a map widget is in its map_srid, and
    # transformed to the field's
    f = GeometryField(srid = 3857, widget = OpenLayersWidget())
    @test Juango.clean(f, """{ "type": "Point", "coordinates": [ 5.0, 23.0 ] }""") == Point(5, 23; srid = 3857)
    @test Juango.clean(f, "POINT(5 23)") == Point(5, 23; srid = 3857)
    merc = transform(Point(7.3, 44), 3857)
    g = Juango.clean(PointField(widget = OSMWidget()), "{\"type\": \"Point\", \"coordinates\": [$(merc.x), $(merc.y)]}")
    @test g.srid == 4326 && isapprox(g, Point(7.3, 44); atol = 1e-6)
    @test Juango.clean(PointField(widget = OSMWidget()), "SRID=4326;POINT(7.3 44)") == Point(7.3, 44)   # (an SRID given stays)
    # SpecializedFieldTest's assertMapWidget and assertTextarea: each field's options and its geometry in 3857
    geoms = Dict("POINT" => "SRID=4326;POINT(9.052734375 42.451171875)",
                 "MULTIPOINT" => "SRID=4326;MULTIPOINT((13.18634033203125 14.504356384277344),(13.207969665527 14.490966796875),(13.177070617675 14.454917907714))",
                 "LINESTRING" => "SRID=4326;LINESTRING(-8.26171875 -0.52734375,-7.734375 4.21875,6.85546875 3.779296875,5.44921875 -3.515625)",
                 "MULTILINESTRING" => "SRID=4326;MULTILINESTRING((-16.435546875 -2.98828125,-17.2265625 2.98828125,-0.703125 3.515625,-1.494140625 -3.33984375),(-8.0859375 -5.9765625,8.525390625 -8.7890625,12.392578125 -0.87890625,10.01953125 7.646484375))",
                 "POLYGON" => "SRID=4326;POLYGON((-1.669921875 6.240234375,-3.8671875 -0.615234375,5.9765625 -3.955078125,18.193359375 3.955078125,9.84375 9.4921875,-1.669921875 6.240234375))",
                 "MULTIPOLYGON" => "SRID=4326;MULTIPOLYGON(((-17.578125 13.095703125,-17.2265625 10.8984375,-13.974609375 10.1953125,-13.359375 12.744140625,-15.732421875 13.7109375,-17.578125 13.095703125)),((-8.525390625 5.537109375,-8.876953125 2.548828125,-5.888671875 1.93359375,-5.09765625 4.21875,-6.064453125 6.240234375,-8.525390625 5.537109375)))",
                 "GEOMETRYCOLLECTION" => "SRID=4326;GEOMETRYCOLLECTION(POINT(5.625 -0.263671875),POINT(6.767578125 -3.603515625),POINT(8.525390625 0.087890625),POINT(8.0859375 -2.13134765625),LINESTRING(6.273193359375 -1.175537109375,5.77880859375 -1.812744140625,7.27294921875 -2.230224609375,7.657470703125 -1.25244140625))")
    names = Dict("POINT" => "Point", "MULTIPOINT" => "MultiPoint", "LINESTRING" => "LineString", "MULTILINESTRING" => "MultiLineString",
                 "POLYGON" => "Polygon", "MULTIPOLYGON" => "MultiPolygon", "GEOMETRYCOLLECTION" => "GeometryCollection")
    for (t, v) in geoms
        form = Form([:f => GeometryField(geom_type = t, widget = OpenLayersWidget())]; data = Dict("f" => v))
        @test is_valid(form) && form.cleaned_data[:f] == parse_wkt(v)
        html = Juango.widget_html(form[:f])
        @test dgw_options(html, "id_f") == Dict("base_layer" => "nasaWorldview", "geom_type" => t, "map_srid" => 3857, "display_raw" => false,
                                                "required" => true, "id" => "id_f", "geom_name" => names[t])
        shown = from_geojson(Juango.html_unescape(dgw_textarea(html, "id_f")[1]))
        @test geom_type(shown) == t && isapprox(shown, transform(parse_wkt(v), 3857); atol = 1e-6)
        @test occursin("<textarea ", html) && occursin("required", html)
        # (the map draws the geometry from longitude/latitude, and draws the field's type)
        @test occursin("data-initial=", html) && occursin("JuangoMapWidget.init", html)
    end
    # display_raw shows the textarea; disabled hides "Delete all Features"
    html = Juango.widget_html(Form([:p => PointField(widget = BaseGeometryWidget(attrs = Dict("display_raw" => true)))])[:p])
    @test occursin("Debugging window (serialized value)", html) && !occursin(" hidden>", html) && occursin("Delete all Features", html)
    # BaseGeometryWidget's textarea holds WKT in its map_srid (4326)
    html = Juango.widget_html(Form([:p => PointField(srid = 3857, widget = BaseGeometryWidget())]; initial = Dict(:p => merc))[:p])
    m = match(r"POINT\(([-0-9.e]+) ([-0-9.e]+)\)", dgw_textarea(html, "id_p")[1])
    @test isapprox(parse(Float64, m[1]), 7.3; atol = 1e-6) && isapprox(parse(Float64, m[2]), 44; atol = 1e-6)
    # the field's own map (no map widget): its textarea shown, EWKT, the map editable for 2D fields only
    html = Juango.widget_html(Form([:l => LineStringField()]; initial = Dict(:l => LineString([(0, 0), (1, 1)])))[:l])
    @test occursin("<textarea name=\"l\" id=\"id_l\"", html) && occursin(">SRID=4326;LINESTRING(0 0, 1 1)</textarea>", html)
    @test dgw_options(html, "id_l")["geom_name"] == "LineString" && occursin("data-format=\"ewkt\"", html) && !occursin("data-editable=\"false\"", html)
    @test occursin("data-editable=\"false\"", Juango.widget_html(Form([:l => LineStringField(dim = 3)])[:l]))
end
