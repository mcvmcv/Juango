# Django's gis_tests/gdal_tests/test_geom.py (OGRGeomTest), ported (#322) onto Juango's geometry values: OGRGeometry's
# views are functions here (ogr_geom_type, ogr_wkt, ogr_ewkt, ogr_wkb, gml, from_gml, from_bbox), its geometry methods
# Juango's own (area, centroid, intersection, contains, ...). No database needed.
# julia --project=test test/django_gis_gdal_geom.jl
#
# Differences: a geometry always has an SRID in Juango (0 for none; GeoJSON without a CRS is WGS 84, 4326); GDAL's
# GDALException is a DataSourceError, Python's ValueError an ArgumentError and SuspiciousOperation a BadRequest; a
# LINEARRING reads as a closed LineString. Not translated: mutation (add, set_3d, set_measured, close_rings, srs
# assignment), SpatialReference/CoordTransform objects and transform (#322's test_srs), pickling, templates, and
# curved geometries (next). An empty collection has no dimensions of its own (MULTIPOINT Z EMPTY reads as MULTIPOINT EMPTY).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
using Juango.GIS

const DGG = JSON.parse(read(joinpath(@__DIR__, "gis_fixtures", "geometries.json"), String))
ogr(w; srid = 0) = parse_wkt(w; srid = srid)          # (OGRGeometry(wkt): no SRID unless the text gives one)

@testset "django gis_tests gdal_tests: OGRGeomTest (#322)" begin
    # test_geomtype
    for x in (1, 7, "point", "GeometrycollectioN", "LINearrING", "Unknown")
        @test OGRGeomType(x) isa OGRGeomType
    end
    @test_throws DataSourceError OGRGeomType(23)
    @test_throws DataSourceError OGRGeomType("fooD")
    @test_throws DataSourceError OGRGeomType(4001)
    @test_throws ArgumentError OGRGeomType(1.5)
    @test OGRGeomType(1) == OGRGeomType(1) && OGRGeomType(7) == "GeometryCollection" && OGRGeomType("point") == "POINT"
    @test OGRGeomType("point") != 2 && OGRGeomType("unknown") == 0 && OGRGeomType(6) == "MULtiPolyGON"
    @test OGRGeomType(1) == OGRGeomType("point") && OGRGeomType("POINT") != OGRGeomType(6)
    @test OGRGeomType("Point").django == "PointField" && OGRGeomType("Geometry").django == "GeometryField"
    @test OGRGeomType("Unknown").django == "GeometryField" && OGRGeomType("none").django === nothing
    gt = OGRGeomType("Geometry")
    @test gt.num == 0 && gt.name == "Unknown"
    # test_geom_type_repr
    @test repr(OGRGeomType("point")) == "<OGRGeomType: Point>" && string(OGRGeomType("point")) == "Point"
    # test_geomtype_25d
    w25 = Juango.OGR_WKB25BIT
    @test OGRGeomType(w25 + 1) == "Point25D" && OGRGeomType("MultiLineString25D") == 5 + w25
    @test OGRGeomType("GeometryCollection25D").django == "GeometryCollectionField"
    @test to_multi(OGRGeomType("Point25D")) == "MultiPoint25D" && to_multi(OGRGeomType("Polygon")) == "MultiPolygon"
    # test_wkt
    for g in DGG["wkt_out"]
        @test ogr_wkt(ogr(g["wkt"])) == g["wkt"]
    end
    # test_ewkt
    @test ogr_ewkt(ogr("POINT (1 2 3)")) == "POINT (1 2 3)" && ogr_ewkt(ogr("SRID=4326;POINT (1 2 3)")) == "SRID=4326;POINT (1 2 3)"
    @test ogr("SRID=4326;POINT (1 2 3)").srid == 4326
    @test ogr_ewkt(ogr("SRID=4326;LINEARRING (0 0,1 1,2 1,0 0)")) == "SRID=4326;LINESTRING (0 0,1 1,2 1,0 0)"
    # test_gml
    for g in DGG["wkt_out"]
        @test gml(ogr(g["wkt"])) == g["gml"]
    end
    # test_hex, test_wkb
    for g in DGG["hex_wkt"]
        geom = ogr(g["wkt"])
        @test uppercase(bytes2hex(ogr_wkb(geom))) == g["hex"]
        @test parse_wkb(g["hex"]; srid = 0) == geom && parse_wkb(ogr_wkb(geom); srid = 0) == geom
    end
    # test_json
    for g in DGG["json_geoms"]
        geom = parse_wkt(g["wkt"])
        haskey(g, "not_equal") || @test JSON.parse(g["json"]) == JSON.parse(JSON.json(geojson(geom)))
        @test from_geojson(JSON.json(geojson(geom))) == geom
    end
    @test from_geojson("""{"type": "Point", "coordinates": [ 100.0, 0.0 ], "other": "<test>"}""") isa Point
    # test_json_named_crs
    named = from_geojson(read(joinpath(@__DIR__, "gis_data", "legacy_crs", "named_crs.geojson"), String))
    @test named isa GeometryCollection && length(named.geoms) == 6
    # test_json_null_crs (Juango: WGS 84, GeoJSON's own CRS)
    @test from_geojson(JSON.json(Dict("type" => "Point", "coordinates" => [0, 0], "crs" => nothing))).srid == 4326
    # test_malformed_crs_values_raise_valueerror
    errmsg(f) = try f(); nothing catch e; e end
    for v in (nothing, false, 0, 1.5, "Point", [], [Dict()])
        e = errmsg(() -> from_geojson(JSON.json(v)))
        @test e isa ArgumentError && e.msg == "GeoJSON geometry must be an object."
    end
    for crs in (false, 0, 1.5, "link", [], ["link"])
        e = errmsg(() -> from_geojson(JSON.json(Dict("type" => "Point", "coordinates" => [0, 0], "crs" => crs))))
        @test e isa ArgumentError && e.msg == "GeoJSON CRS must be an object."
    end
    for name in (nothing, false, 0, 1.5, [])
        crs = Dict("type" => "name", "properties" => Dict("name" => name))
        e = errmsg(() -> from_geojson(JSON.json(Dict("type" => "Point", "coordinates" => [0, 0], "crs" => crs))))
        @test e isa ArgumentError && e.msg == "GeoJSON CRS name must be a string."
    end
    # test_null_char_in_crs_value_raises_valueerror
    crs = Dict("type" => "name", "properties" => Dict("name" => "hasnull\0"))
    e = errmsg(() -> from_geojson(JSON.json(Dict("type" => "Point", "coordinates" => [0, 0], "crs" => crs))))
    @test e isa ArgumentError && e.msg == "GeoJSON CRS name must not contain null characters."
    # test_malformed_crs_value_does_not_mask_subsequent_external_crs
    e = errmsg(() -> from_geojson(JSON.json(Dict("type" => "Point", "coordinates" => [0, 0], "crs" => Dict("type" => 0, "TYPE" => "link")))))
    @test e isa BadRequest && e.msg == "GeoJSON input specified an external CRS."
    # (Juango's own) other refused CRSs: a URL name, one inside a collection's geometry; accepted ones
    for name in ("http://example.com/crs", "/etc/passwd", "foo:bar:baz")
        crs = Dict("type" => "name", "properties" => Dict("name" => name))
        @test_throws BadRequest from_geojson(JSON.json(Dict("type" => "GeometryCollection", "geometries" => [Dict("type" => "Point", "coordinates" => [0, 0], "crs" => crs)])))
    end
    @test from_geojson("""{"type": "Point", "coordinates": [1, 2], "crs": {"type": "name", "properties": {"name": "EPSG:3857"}}}""").srid == 3857
    # test_points, test_multipoints, test_linestring, test_multilinestring
    for p in DGG["points"]
        haskey(p, "z") && continue
        pnt = ogr(p["wkt"])
        @test ogr_geom_type(pnt) == 1 && geom_type(pnt) == "POINT" && pnt.x == p["x"] && pnt.y == p["y"] && coords(pnt) == (p["x"], p["y"])
    end
    for mp in DGG["multipoints"]
        g = ogr(mp["wkt"])
        @test ogr_geom_type(g) == 4 && geom_type(g) == "MULTIPOINT" && MultiPoint(g.geoms; srid = 0) == g
        @test coords(g) == [Tuple(Float64.(c)) for c in mp["coords"]] && num_points(g) == mp["n_p"]
    end
    prev = ogr("POINT(0 0)")
    for ls in DGG["linestrings"]
        l = ogr(ls["wkt"])
        @test ogr_geom_type(l) == 2 && geom_type(l) == "LINESTRING" && num_points(l) == ls["n_p"]
        @test coords(l) == [Tuple(Float64.(c)) for c in ls["coords"]] && l == ogr(ls["wkt"]) && l != prev
        prev = l
    end
    for mls in DGG["multilinestrings"]
        m = ogr(mls["wkt"])
        @test ogr_geom_type(m) == 5 && geom_type(m) == "MULTILINESTRING" && num_points(m) == mls["n_p"] && m == ogr(mls["wkt"])
        @test all(l -> ogr_geom_type(l) == 2, m.geoms)
    end
    # test_polygons
    bbox = (-180, -90, 180, 90)
    @test extent(from_bbox(bbox)) == Float64.(bbox)
    for p in DGG["polygons"]
        poly = ogr(p["wkt"])
        @test ogr_geom_type(poly) == 3 && geom_type(poly) == "POLYGON" && num_points(poly) == p["n_p"] && length(poly.rings) == p["n_i"] + 1
        @test isapprox(area(poly), p["area"]; atol = 1e-9) && isapprox(centroid(poly).x, p["centroid"][1]; atol = 1e-9) && isapprox(centroid(poly).y, p["centroid"][2]; atol = 1e-9)
        @test poly == ogr(p["wkt"])
        p["ext_ring_cs"] isa AbstractVector && @test poly.rings[1] == [Tuple(Float64.(c)) for c in p["ext_ring_cs"]]
    end
    # test_multipolygons
    for mp in DGG["multipolygons"]
        m = ogr(mp["wkt"])
        @test ogr_geom_type(m) == 6 && geom_type(m) == "MULTIPOLYGON" && ogr_wkt(m) == ogr_wkt(ogr(mp["wkt"]))
        mp["valid"] && @test num_points(m) == mp["n_p"] && length(m.geoms) == mp["num_geom"] && all(p -> ogr_geom_type(p) == 3, m.geoms)
    end
    # test_difference, test_intersection, test_symdifference, test_union
    for (i, t) in enumerate(DGG["topology_geoms"])
        a, b = ogr(t["wkt_a"]), ogr(t["wkt_b"])
        @test equals(ogr(DGG["diff_geoms"][i]["wkt"]), difference(a, b)) && equals(ogr(DGG["diff_geoms"][i]["wkt"]), a - b)
        @test intersects(a, b) && equals(ogr(DGG["intersect_geoms"][i]["wkt"]), intersection(a, b)) && equals(ogr(DGG["intersect_geoms"][i]["wkt"]), a & b)
        @test equals(ogr(DGG["sdiff_geoms"][i]["wkt"]), sym_difference(a, b)) && equals(ogr(DGG["sdiff_geoms"][i]["wkt"]), xor(a, b))
        @test equals(ogr(DGG["union_geoms"][i]["wkt"]), union(a, b)) && equals(ogr(DGG["union_geoms"][i]["wkt"]), a | b)
    end
    # test_extent
    @test extent(ogr("MULTIPOINT(5 23, 0 0, 10 50)")) == (0.0, 0.0, 10.0, 50.0)
    poly = ogr(DGG["polygons"][4]["wkt"])
    xs, ys = first.(poly.rings[1]), last.(poly.rings[1])
    @test extent(poly) == (minimum(xs), minimum(ys), maximum(xs), maximum(ys))
    # test_25D
    p25 = ogr("POINT(1 2 3)")
    @test ogr_geom_type(p25).name == "Point25D" && p25.z == 3.0
    l25 = ogr("LINESTRING(1 1 1,2 2 2,3 3 3)")
    @test ogr_geom_type(l25).name == "LineString25D" && l25.z == [1.0, 2.0, 3.0]
    # test_equivalence_regression
    @test ogr("LINESTRING(0 0, 1 1)") != 3
    # test_contains, test_crosses, test_disjoint, test_equals, test_intersects, test_overlaps, test_touches, test_within
    @test contains(ogr("POINT(0 0)"), ogr("POINT(0 0)")) === true && contains(ogr("POINT(0 0)"), ogr("POINT(0 1)")) === false
    @test crosses(ogr("LINESTRING(0 0, 1 1)"), ogr("LINESTRING(0 1, 1 0)")) === true && crosses(ogr("LINESTRING(0 0, 0 1)"), ogr("LINESTRING(1 0, 1 1)")) === false
    @test disjoint(ogr("LINESTRING(0 0, 1 1)"), ogr("LINESTRING(0 1, 1 0)")) === false && disjoint(ogr("LINESTRING(0 0, 0 1)"), ogr("LINESTRING(1 0, 1 1)")) === true
    @test intersects(ogr("LINESTRING(0 0, 1 1)"), ogr("LINESTRING(0 1, 1 0)")) === true && intersects(ogr("LINESTRING(0 0, 0 1)"), ogr("LINESTRING(1 0, 1 1)")) === false
    @test overlaps(ogr("POLYGON ((0 0, 0 2, 2 2, 2 0, 0 0))"), ogr("POLYGON ((1 1, 1 5, 5 5, 5 1, 1 1))")) === true && overlaps(ogr("POINT(0 0)"), ogr("POINT(0 1)")) === false
    @test touches(ogr("POLYGON ((0 0, 0 1, 1 1, 1 0, 0 0))"), ogr("LINESTRING(0 2, 2 0)")) === true && touches(ogr("POINT(0 0)"), ogr("POINT(0 1)")) === false
    @test within(ogr("POINT(0.5 0.5)"), ogr("POLYGON ((0 0, 0 1, 1 1, 1 0, 0 0))")) === true && within(ogr("POINT(0 0)"), ogr("POINT(0 1)")) === false
    # test_from_gml
    @test from_gml("""<gml:Point gml:id="p21" srsName="http://www.opengis.net/def/crs/EPSG/0/4326">    <gml:pos srsDimension="2">0 0</gml:pos></gml:Point>""") == ogr("POINT(0 0)"; srid = 4326)
    # test_empty, test_empty_point_to_geos
    @test isempty(ogr("POINT (0 0)")) === false && isempty(ogr("POINT EMPTY")) === true
    @test ogr_ewkt(ogr("POINT EMPTY"; srid = 4326)) == "SRID=4326;POINT EMPTY"
    # test_geometry_types: the kinds Juango has (curves next), with Z, M and ZM; PolyhedralSurface, TIN and Triangle aren't supported
    for (name, num) in [("Point", 1), ("LineString", 2), ("Polygon", 3), ("MultiPoint", 4), ("Multilinestring", 5), ("MultiPolygon", 6),
                        ("GeometryCollection", 7), ("Linearring", 2), ("Point Z", -2147483647), ("LineString Z", -2147483646),
                        ("Polygon Z", -2147483645),
                        ("Point M", 2001), ("LineString M", 2002), ("Polygon M", 2003), ("Point ZM", 3001), ("LineString ZM", 3002), ("Polygon ZM", 3003)]
        @test ogr_geom_type(ogr("$name EMPTY")).num == num
    end
    for name in ("PolyhedralSurface", "TIN", "Triangle", "PolyhedralSurface Z", "TIN M", "Triangle ZM")
        e = errmsg(() -> ogr("$name EMPTY"))
        @test e isa ArgumentError && occursin("unsupported geometry type '$(uppercase(split(name)[1]))'", e.msg)
    end
    # test_wkt_and_wkb_output
    for (w, h) in [("POINT (1 2)", "0101000000000000000000f03f0000000000000040"),
                   ("LINESTRING (30 10,10 30)", "0102000000020000000000000000003e40000000000000244000000000000024400000000000003e40"),
                   ("POLYGON ((30 10,40 40,20 40,30 10))", "010300000001000000040000000000000000003e4000000000000024400000000000004440000000000000444000000000000034400000000000004440" * "0000000000003e400000000000002440"),
                   ("MULTIPOINT (10 40,40 30)", "010400000002000000010100000000000000000024400000000000004440010100000000000000000044400000000000003e40"),
                   ("MULTILINESTRING ((10 10,20 20),(40 40,30 30,40 20))", "010500000002000000010200000002000000000000000000244000000000000024400000000000003440000000000000344001020000000300000000000000000044400000000000004440" * "0000000000003e400000000000003e4000000000000044400000000000003440"),
                   ("MULTIPOLYGON (((30 20,45 40,10 40,30 20)),((15 5,40 10,10 20,15 5)))", "010600000002000000010300000001000000040000000000000000003e4000000000000034400000000000804640000000000000444000000000000024400000000000004440" * "0000000000003e40000000000000344001030000000100000004000000000000000000" * "2e40000000000000144000000000000044400000000000002440000000000000244000000000000034400000000000002e400000000000001440"),
                   ("GEOMETRYCOLLECTION (POINT (40 10))", "010700000001000000010100000000000000000044400000000000002440"),
                   ("POINT (1 2 3)", "0101000080000000000000f03f00000000000000400000000000000840"),
                   ("LINESTRING (30 10 3,10 30 3)", "0102000080020000000000000000003e40000000000000244000000000000008400000000000002440" * "0000000000003e400000000000000840"),
                   ("POLYGON ((30 10 3,40 40 3,30 10 3))", "010300008001000000030000000000000000003e40000000000000244000000000000008400000000000004440000000000000444000000000000008400000000000003e4000000000000024400000000000000840"),
                   ("MULTIPOINT (10 40 3,40 30 3)", "0104000080020000000101000080000000000000244000000000000044400000000000000840010100008000000000000044400000000000003e400000000000000840"),
                   ("MULTILINESTRING ((10 10 3,20 20 3))", "0105000080010000000102000080020000000000000000002440000000000000244000000000000008400000000000003440000000000000344000000000" * "00000840"),
                   ("MULTIPOLYGON (((30 20 3,45 40 3,30 20 3)))", "010600008001000000010300008001000000030000000000000000003e400000000000003440000000000000084000000000008046400000000000004440000000000000084000000000" * "00003e4000000000000034400000000000000840"),
                   ("GEOMETRYCOLLECTION (POINT (40 10 3))", "0107000080010000000101000080000000000000444000000000000024400000000000000840")]
        g = ogr(w)
        @test ogr_wkt(g) == w
        @test bytes2hex(ogr_wkb(g)) == h
    end
    # test_point_m_coordinate, test_point_m_tuple, test_point_m_wkt_wkb, test_point_m_dimension_types
    @test ogr("POINT ZM (1 2 3 4)").m == 4 && ogr("POINT (1 2 3 4)").m == 4 && ogr("POINT M (1 2 3)").m == 3 && ogr("POINT Z (1 2 3)").m === nothing
    g = ogr("POINT ZM (1 2 3 4)")
    @test ogr_wkt(g) == "POINT ZM (1 2 3 4)" && bytes2hex(ogr_wkb(g)) == "01b90b0000000000000000f03f000000000000004000000000000008400000000000001040"
    @test ogr_geom_type(g).name == "PointZM" && ogr_geom_type(g).num == 3001
    g = ogr("POINT M (1 2 3)")
    @test ogr_wkt(g) == "POINT M (1 2 3)" && bytes2hex(ogr_wkb(g)) == "01d1070000000000000000f03f00000000000000400000000000000840"
    @test ogr_geom_type(g).name == "PointM" && ogr_geom_type(g).num == 2001
    # test_centroid
    for (w, c) in [("POINT (1 2 3)", "POINT (1 2)"), ("LINESTRING (0 0 0, 1 1 1, 2 2 2)", "POINT (1 1)"), ("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0))", "POINT (5 5)"),
                   ("MULTIPOINT (0 0,10 10)", "POINT (5 5)"), ("MULTILINESTRING ((0 0,0 10,0 20),(10 0,10 10,10 20))", "POINT (5 10)"),
                   ("MULTIPOLYGON(((0 0, 10 0, 10 10, 0 10, 0 0)),((20 20, 20 30, 30 30, 30 20, 20 20)))", "POINT (15 15)"),
                   ("GEOMETRYCOLLECTION (POINT (110 260),LINESTRING (110 0,110 60))", "POINT (110 30)")]
        @test ogr_wkt(centroid(ogr(w))) == c
    end
    # test_linestring_m_dimension, test_polygon_m_dimension, test_multi_geometries_m_dimension
    g = ogr("LINESTRING(0 1 2 10, 1 2 3 11, 2 3 4 12)")
    @test hasm(g) && g.m == [10.0, 11.0, 12.0]
    g = ogr("LINESTRING M (0 1 10, 1 2 11)")
    @test hasm(g) && g.m == [10.0, 11.0]
    @test !hasm(ogr("POLYGON Z ((0 0 0, 10 0 0, 10 10 0, 0 10 0, 0 0 0))")) && hasm(ogr("POLYGON M ((0 0 0, 10 0 0, 10 10 0, 0 10 0, 0 0 0))"))
    @test ogr_wkt(ogr("POLYGON ZM ((0 0 0 1, 10 0 0 1, 10 10 0 1, 0 10 0 1, 0 0 0 1))")) == "POLYGON ZM ((0 0 0 1,10 0 0 1,10 10 0 1,0 10 0 1,0 0 0 1))"
    for w in ("MULTIPOINT M ((10 40 10), (40 30 10), (20 20 10))", "MULTIPOINT ZM ((10 40 0 10), (40 30 1 10), (20 20 1 10))",
              "MULTILINESTRING M ((10 10 1, 20 20 2),(40 40 1, 30 30 2))", "MULTIPOLYGON ZM (((30 20 1 0, 45 40 1 0, 30 20 1 0)),((15 5 0 0, 40 10 0 0, 15 5 0 0)))",
              "GEOMETRYCOLLECTION M (POINT M (40 10 0),LINESTRING M (10 10 0, 20 20 0, 10 40 0))",
              "GEOMETRYCOLLECTION ZM (POINT ZM (40 10 0 1),LINESTRING ZM (10 10 1 0, 20 20 1 0, 10 40 1 0))")
        @test hasm(ogr(w))
    end
    # (Juango's own) GML in: GML 3's posList, exterior/interior and members; GML 2 out and back
    g = from_gml("""<gml:Polygon srsName="EPSG:4326"><gml:exterior><gml:LinearRing><gml:posList>0 0 10 0 10 10 0 10 0 0</gml:posList></gml:LinearRing></gml:exterior>
                    <gml:interior><gml:LinearRing><gml:posList>2 2 4 2 4 4 2 2</gml:posList></gml:LinearRing></gml:interior></gml:Polygon>""")
    @test g == parse_wkt("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (2 2, 4 2, 4 4, 2 2))"; srid = 4326)
    @test from_gml("""<gml:MultiCurve><gml:curveMember><gml:LineString><gml:posList srsDimension="3">0 0 1 1 1 2</gml:posList></gml:LineString></gml:curveMember></gml:MultiCurve>""") ==
          ogr("MULTILINESTRING((0 0 1, 1 1 2))")
    for g in DGG["wkt_out"]
        geom = ogr(g["wkt"])
        @test from_gml(gml(geom)) == geom
    end
    @test_throws ArgumentError from_gml("<gml:Solid/>")
end
