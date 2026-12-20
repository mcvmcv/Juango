# Django's gis_tests geos_tests (test_geos.py, test_io.py), ported (#227): the parts about geometry values (reading and
# writing WKT, EWKT, WKB, HEXEWKB and GeoJSON; coordinates, points, extents, equality), with Django's geometries.json.
# Juango's geometries are plain values; GEOS's operations (area, buffer, union, ...) are in django_gis_ops.jl, and
# relate is PostGIS's in queries (#308); transform is Julia's (#545). No database needed.
# julia --project=test lib/JuangoGIS/test/django_gis_geos.jl   (see setup.jl)
#
# 3D (Z) and measured (M) geometries since #308 (the testsets below); test_io's readers and writers, prepared geometries
# and LinearRing (a closed LineString in Juango) since #547. Not translated: curves, mutation and the mutable-list
# protocol, pickling, KML/GML output (AsKML and AsGML are PostGIS's).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

const DGO_DATA = JSON.parse(read(joinpath(@__DIR__, "gis_fixtures", "geometries.json"), String))
dgo_2d(xs) = [x for x in xs if !occursin(r"\b(Z|M|ZM)\b|\(\s*[-0-9.]+ [-0-9.]+ [-0-9.]+", x["wkt"]) && !startswith(x["wkt"], "LINEARRING")]

@testset "django gis_tests geos_tests: GEOSTest (geometry values)" begin
    # test_wkt / test_ewkt: WKT read and written back; an EWKT's SRID kept through its output
    for g in dgo_2d(DGO_DATA["wkt_out"])
        geom = parse_wkt(g["wkt"])
        @test parse_wkt(wkt(geom)) == geom
    end
    for srid in (-1, 32140), p in DGO_DATA["polygons"]
        poly = parse_wkt("SRID=$srid;$(p["wkt"])")
        @test poly.srid == srid && parse_wkt(ewkt(poly)).srid == srid
    end
    # test_wkt_invalid / test_errors: Django's message
    for bad in ("POINT(٠٠١ ٠)", "SRID=٧٥٨٣;POINT(100 0)")
        @test_throws "String input unrecognized as WKT EWKT, and HEXEWKB." parse_geometry(bad)
    end
    for e in DGO_DATA["errors"]
        @test_throws ArgumentError parse_geometry(e["wkt"])
    end
    @test_throws "Invalid WKB input." parse_geometry("FFFFFFFFFFFFFFFFF1355555555555555555565111"[1:end-1])
    # test_hex / test_wkb / test_create_hex / test_create_wkb: WKB written and read
    for g in dgo_2d(DGO_DATA["hex_wkt"])
        geom = parse_wkt(g["wkt"])
        @test hexwkb(geom) == g["hex"]
        @test parse_wkb(g["hex"]) == geom && parse_wkb(wkb(geom)) == geom && parse_geometry(g["hex"]) == geom
    end
    # test_hexewkb: OGC WKB has no SRID; EWKB has it
    pnt = Point(0, 1; srid = 4326)
    @test hexwkb(pnt) == "01010000000000000000000000000000000000F03F"
    @test hexewkb(pnt) == "0101000020E61000000000000000000000000000000000F03F"
    @test ewkb(pnt) == hex2bytes("0101000020E61000000000000000000000000000000000F03F")
    @test parse_wkb("0101000020E61000000000000000000000000000000000F03F").srid == 4326
    # test_json / test_json_srid: GeoJSON in and out; a named CRS's SRID
    for g in DGO_DATA["json_geoms"]
        geom = parse_wkt(g["wkt"])
        haskey(g, "not_equal") || @test JSON.parse(JSON.json(geojson(geom))) == JSON.parse(g["json"])
        @test from_geojson(JSON.json(geojson(geom))) == geom             # (Django reads its own output back too)
    end
    @test from_geojson(Dict("type" => "Point", "coordinates" => [2, 49],
                            "crs" => Dict("type" => "name", "properties" => Dict("name" => "urn:ogc:def:crs:EPSG::4322")))) == Point(2, 49; srid = 4322)
    # test_fromfile: WKT and WKB from a file
    ref = parse_wkt("POINT(5 23)")
    for bytes in (Vector{UInt8}(wkt(ref)), wkb(ref))
        path, io = mktemp(); write(io, bytes); close(io)
        data = read(path)
        @test (all(b -> b < 0x80 && b >= 0x20, data) ? parse_wkt(String(data)) : parse_wkb(data)) == ref
    end
    # test_eq / test_hash / test_eq_with_srid: equal values, and the SRID counts
    p = parse_wkt("POINT(5 23)")
    @test p == parse_wkt(wkt(p)) && p == parse_wkt("POINT(5.0 23.0)") && p != parse_wkt("LINESTRING(0 0, 1 1, 5 5)")
    @test Point(5, 23; srid = 4326) != Point(5, 23; srid = 32632)
    @test hash(Point(5, 23; srid = 4326)) != hash(Point(5, 23; srid = 32632))
    @test hash(MultiPoint([Point(5, 23)]; srid = 4326)) != hash(Point(5, 23; srid = 4326))
    @test length(Set([Point(5, 23), Point(5, 23), Point(5, 23; srid = 32632)])) == 2
    # test_points / test_multipoints / test_linestring / test_multilinestring / test_polygons / test_multipolygons
    for pt in DGO_DATA["points"]
        g = parse_wkt(pt["wkt"])
        @test g isa Point && g.x == pt["x"] && g.y == pt["y"] && num_points(g) == 1
        @test haskey(pt, "z") ? (hasz(g) && g.z == pt["z"] && coords(g) == (pt["x"], pt["y"], pt["z"])) :
                                (!hasz(g) && coords(g) == (pt["x"], pt["y"]))
    end
    for mp in DGO_DATA["multipoints"]
        g = parse_wkt(mp["wkt"])
        @test g isa MultiPoint && num_points(g) == mp["n_p"] && coords(g) == [Tuple(Float64.(c)) for c in mp["coords"]]
    end
    for ls in DGO_DATA["linestrings"]
        g = parse_wkt(ls["wkt"])
        @test g isa LineString && num_points(g) == ls["n_p"] && coords(g) == [Tuple(Float64.(c)) for c in ls["coords"]]
    end
    for ml in DGO_DATA["multilinestrings"]
        g = parse_wkt(ml["wkt"])
        @test g isa MultiLineString && num_points(g) == ml["n_p"] && coords(g) == [[Tuple(Float64.(c)) for c in l] for l in ml["coords"]]
    end
    for pl in DGO_DATA["polygons"]
        g = parse_wkt(pl["wkt"])
        @test g isa Polygon && num_points(g) == pl["n_p"] && length(g.rings) - 1 == pl["n_i"]
        pl["ext_ring_cs"] === false || @test g.rings[1] == [Tuple(Float64.(c)) for c in pl["ext_ring_cs"]]
    end
    for mp in DGO_DATA["multipolygons"]
        mp["valid"] || continue                                   # (Django checks only the valid ones)
        g = parse_wkt(mp["wkt"])
        @test g isa MultiPolygon && length(g.geoms) == mp["num_geom"] && num_points(g) == mp["n_p"]
    end
    # test_extent
    @test extent(MultiPoint([Point(5, 23), Point(0, 0), Point(10, 50)])) == (0.0, 0.0, 10.0, 50.0)
    @test extent(Point(5.23, 17.8)) == (5.23, 17.8, 5.23, 17.8)
    poly = parse_wkt(DGO_DATA["polygons"][4]["wkt"])
    xs, ys = first.(poly.rings[1]), last.(poly.rings[1])
    @test extent(poly) == (minimum(xs), minimum(ys), maximum(xs), maximum(ys))
    # test_from_ewkt / test_fromstr_scientific_wkt
    @test parse_wkt("SRID=1;POINT(1 1)") == Point(1, 1; srid = 1) && parse_wkt("POINT(1 1)") == Point(1, 1)
    @test parse_wkt("POINT(1.0e-1 1.0e+1)") == Point(0.1, 10)
    @test_throws ArgumentError parse_geometry("")
    @test_throws ArgumentError parse_geometry("SRID=1;")
    # test_empty_point / test_emptyCollections
    @test isempty(Point(NaN, NaN)) && wkt(Point(NaN, NaN)) == "POINT EMPTY" && parse_wkt("POINT EMPTY") == Point(NaN, NaN)
    for w in ("GEOMETRYCOLLECTION EMPTY", "LINESTRING EMPTY", "POLYGON EMPTY", "MULTIPOINT EMPTY", "MULTILINESTRING EMPTY", "MULTIPOLYGON EMPTY")
        g = parse_wkt(w)
        @test isempty(g) && wkt(g) == w && num_points(g) == 0 && extent(g) === nothing
        @test parse_wkb(wkb(g)) == g
    end
    # test_empty_point_wkb (test_io): an empty point's WKB is NaN coordinates
    @test hexwkb(Point(NaN, NaN)) == "0101000000000000000000F87F000000000000F87F"
    @test isempty(parse_wkb("0101000000000000000000F87F000000000000F87F"))
    # (a GeometryCollection's WKB, GeoJSON and EWKB)
    gc = GeometryCollection([Point(1, 2), LineString([(0, 0), (1, 1)]), Polygon([(0, 0), (0, 1), (1, 1), (0, 0)])]; srid = 3857)
    @test parse_wkb(hexewkb(gc)) == gc && parse_wkb(wkb(gc); srid = 3857) == gc
end

@testset "django gis_tests geos_tests: GEOSTest, 3D geometries (#308)" begin
    dgo_3d(xs) = [x for x in xs if !(x in dgo_2d(xs)) && !occursin(r"\b(M|ZM)\b", x["wkt"]) && !startswith(x["wkt"], "LINEARRING")]
    # test_wkt / test_ewkt / test_kml: a 3D point's output (Django's wkt_out: GEOS's "POINT Z (...)")
    for g in dgo_3d(DGO_DATA["wkt_out"])
        geom = parse_wkt(g["wkt"])
        @test hasz(geom) && wkt(geom) == g["ewkt"] && parse_wkt(wkt(geom)) == geom && kml(geom) == g["kml"]
    end
    # test_hex: GEOS's 3D WKB flag
    for g in dgo_3d(DGO_DATA["hex_wkt"])
        geom = parse_wkt(g["wkt"])
        @test hexwkb(geom) == g["hex"] && parse_wkb(g["hex"]) == geom && parse_geometry(g["hex"]) == geom
    end
    @test !isempty(dgo_3d(DGO_DATA["wkt_out"])) && !isempty(dgo_3d(DGO_DATA["hex_wkt"]))
    # test_points' 3D point: z, and a Z added to a 2D point's coordinates isn't the same point
    p = Point(5, 23, 8)
    @test p.z == 8.0 && p != Point(5, 23) && coords(p) == (5.0, 23.0, 8.0) && wkt(p) == "POINT Z (5 23 8)"
end

@testset "django gis_tests geos_tests: GEOSTest, measured (M) geometries (#308)" begin
    # test_hasm
    @test hasm(parse_wkt("POINT M (5 23 8)")) && !hasz(parse_wkt("POINT M (5 23 8)"))
    pzm = parse_wkt("POINT (5 23 8 0)")
    @test hasm(pzm) && hasz(pzm) && pzm.z == 8.0 && pzm.m == 0.0
    @test !hasm(parse_wkt("POINT (1 2 3)")) && !hasm(Point(1, 2))
    # test_equals_identical
    for (g1, g2, same) in [
            ("POINT EMPTY", "LINESTRING EMPTY", false), ("POINT EMPTY", "POINT Z EMPTY", false),
            ("POINT Z (1 2 3)", "POINT M (1 2 3)", false), ("POINT ZM (1 2 3 4)", "POINT Z (1 2 3)", false),
            ("LINESTRING (1 1, 2 2)", "MULTILINESTRING ((1 1, 2 2))", false),
            ("GEOMETRYCOLLECTION (LINESTRING (1 1, 2 2))", "MULTILINESTRING ((1 1, 2 2))", false),
            ("LINESTRING M (1 1 0, 2 2 1)", "LINESTRING M (1 1 0, 2 2 1)", true),
            ("LINESTRING M (1 1 0, 2 2 1)", "LINESTRING M (1 1 1, 2 2 1)", false),
            ("POLYGON ((0 0, 1 0, 1 1, 0 0))", "POLYGON ((0 0, 1 0, 1 1, 0 0))", true),
            ("POLYGON ((0 0, 1 0, 1 1, 0 0))", "POLYGON ((1 0, 1 1, 0 0, 1 0))", false),
            ("POLYGON ((0 0, 10 0, 10 10, 0 10, 0 0), (1 1, 2 1, 2 2, 1 1))",
             "POLYGON ((0 0, 10 0, 10 10, 0 10, 0 0), (1 1, 2 1, 2 2, 1 1), (3 3, 4 3, 4 4, 3 3))", false),
            ("MULTILINESTRING ((1 1, 2 2), (2 2, 3 3))", "MULTILINESTRING ((1 1, 2 2), (2 2, 3 3))", true),
            ("MULTILINESTRING ((1 1, 2 2), (2 2, 3 3))", "MULTILINESTRING ((2 2, 3 3), (1 1, 2 2))", false)]
        @test equals_identical(parse_wkt(g1), parse_wkt(g2)) === same
    end
    # test_infinite_values_equals_identical
    @test equals_identical(Point(NaN, Inf; srid = 0), Point(NaN, Inf; srid = 0))
    # (Juango's own) M through WKT, EWKT, WKB and HEXEWKB, keyword measures, and dimensions kept by empty geometries
    for w in ("POINT M (5 23 8)", "POINT ZM (5 23 8 9)", "LINESTRING M (1 1 0, 2 2 1)", "LINESTRING ZM (1 1 5 0, 2 2 6 1)",
              "POLYGON M ((0 0 1, 1 0 2, 1 1 3, 0 0 1))", "MULTIPOINT M ((1 2 3), (4 5 6))", "MULTILINESTRING ZM ((1 1 5 0, 2 2 6 1))",
              "GEOMETRYCOLLECTION M (POINT M (1 2 3), LINESTRING M (1 1 0, 2 2 1))", "POINT Z EMPTY", "LINESTRING M EMPTY")
        g = parse_wkt(w)
        @test wkt(g) == w
        @test equals_identical(parse_wkb(wkb(g)), g) && equals_identical(parse_wkb(hexewkb(g)), g) && parse_wkb(hexewkb(g)).srid == g.srid
        @test equals_identical(parse_wkt(ewkt(g)), g)
    end
    @test bytes2hex(wkb(parse_wkt("POINT M (1 2 3)")))[3:10] == "01000040"          # (EWKB's M flag, as GEOS writes it)
    @test parse_wkb("0101000040000000000000F03F00000000000000400000000000000840").m == 3.0
    @test parse_wkb("01B90B0000000000000000F03F000000000000004000000000000008400000000000001040").m == 4.0   # (ISO WKB: 3001, POINT ZM)
    @test Point(1, 2; m = 3) == parse_wkt("POINT M (1 2 3)") && Point(1, 2; m = 3) != Point(1, 2) && Point(1, 2, 3; m = 4).m == 4.0
    @test LineString([(1, 1), (2, 2)]; m = [0, 1]) == parse_wkt("LINESTRING M (1 1 0, 2 2 1)")
    @test_throws ArgumentError LineString([(1, 1), (2, 2)]; m = [0])
    @test_throws ArgumentError parse_wkt("LINESTRING (1 1 0, 2 2)")
    @test equals_identical(JuangoGIS.with_srid(Point(1, 2; m = 3), 3857), Point(1, 2; m = 3))
end

@testset "GIS input limits: nested GeometryCollections, WKB counts and containers (#308)" begin
    nested(depth) = "GEOMETRYCOLLECTION(" ^ depth * "POINT(0 0)" * ")" ^ depth
    @test parse_wkt(nested(198)) isa GeometryCollection
    e = try parse_wkt(nested(199)) catch e; e end
    @test e isa ArgumentError && e.msg == "WKT contains too many possible GeometryCollections."
    @test parse_wkt(nested(3); max_geom_collections = 3) isa GeometryCollection && (try parse_wkt(nested(4); max_geom_collections = 3); false catch e; e isa ArgumentError end)
    w = wkb(parse_wkt(nested(4)))
    @test parse_wkb(w; max_geom_collections = 4) isa GeometryCollection
    e = try parse_wkb(w; max_geom_collections = 3) catch e; e end
    @test e isa ArgumentError && e.msg == "WKB contains too many possible GeometryCollections."
    # a MultiPoint's members are points: a MultiPoint inside one is refused, not recursed into
    mp_in_mp = UInt8[0x01, 0x04, 0, 0, 0, 0x01, 0, 0, 0, 0x01, 0x04, 0, 0, 0, 0x01, 0, 0, 0, 0x01, 0x01, 0, 0, 0, zeros(UInt8, 16)...]
    @test_throws ArgumentError parse_wkb(mp_in_mp)
    # a count larger than the input could hold
    @test_throws ArgumentError parse_wkb(UInt8[0x01, 0x02, 0, 0, 0, 0xff, 0xff, 0xff, 0xff])
    # a COMPOUNDCURVE's members are arcs and lines
    @test_throws ArgumentError parse_wkt("COMPOUNDCURVE(COMPOUNDCURVE((0 0, 1 1)))")
    @test_throws ArgumentError parse_wkt("MULTISURFACE(MULTISURFACE(((0 0, 1 0, 1 1, 0 0))))")
    gj(depth) = "{\"type\": \"GeometryCollection\", \"geometries\": [" ^ depth * "{\"type\": \"Point\", \"coordinates\": [0, 0]}" * "]}" ^ depth
    @test from_geojson(gj(198)) isa GeometryCollection && (try from_geojson(gj(199)); false catch e; e isa ArgumentError end)
end


@testset "django gis_tests geos_tests: GEOSTest, transform (#545)" begin
    # test_transform: with an SRID, a SpatialReference and a CoordTransform (Juango's geometries are values: transform
    # returns a new one, as Django's clone=True)
    orig = parse_wkt("POINT (-104.609 38.255)"; srid = 4326)
    trans = parse_wkt("POINT (992385.4472045 481455.4944650)"; srid = 2774)
    t1 = transform(orig, trans.srid)
    t2 = transform(orig, SpatialReference("EPSG:2774"))
    t3 = transform(orig, CoordTransform(SpatialReference("WGS84"), SpatialReference(2774)))
    @test orig == parse_wkt("POINT (-104.609 38.255)"; srid = 4326) && t1 != orig
    for p in (t1, t2, t3)
        @test p.srid == 2774 && isapprox(p.x, trans.x; atol = 1) && isapprox(p.y, trans.y; atol = 1)
    end
    # test_transform_3d
    @test isapprox(transform(Point(5, 23, 100; srid = 4326), 2774).z, 100; atol = 1e-3)
    # test_transform_noop
    g = parse_wkt("POINT (-104.609 38.255)"; srid = 4326)
    @test coords(transform(g, 4326)) == coords(g) && transform(g, 4326).srid == 4326
    # test_transform_nosrid (no SRID is 0 in Juango)
    for srid in (0, -1)
        @test_throws "Calling transform() with no SRID set is not supported." transform(Point(-104.609, 38.255; srid = srid), 2774)
        @test_throws GEOSException transform(Point(-104.609, 38.255; srid = srid), 2774)
    end
    # test_custom_srid: no SRID, or one GDAL doesn't know, through a CoordTransform from a PROJ string
    for srid in (0, 999999)
        pnt = Point(111200, 220900; srid = srid)
        @test startswith(ewkt(pnt), "SRID=$srid;POINT(111200")
        c2w = CoordTransform(SpatialReference("+proj=mill +lat_0=0 +lon_0=0 +x_0=0 +y_0=0 +R_A +datum=WGS84 +units=m +no_defs"),
                             SpatialReference(4326))
        new_pnt = transform(pnt, c2w)
        @test new_pnt.srid == 4326 && isapprox(new_pnt.x, 1; atol = 0.05) && isapprox(new_pnt.y, 2; atol = 0.05)
        @test c2w(pnt) == new_pnt         # (a CoordTransform is callable)
    end
    # (Juango's own) every kind of geometry, its Zs and Ms kept, its members in the new SRID
    for w in ("LINESTRING (0 0, 1 1)", "POLYGON ((0 0, 1 0, 1 1, 0 0), (0.1 0.1, 0.2 0.1, 0.2 0.2, 0.1 0.1))", "MULTIPOINT (0 0, 1 1)",
              "MULTILINESTRING ((0 0, 1 1), (2 2, 3 3))", "MULTIPOLYGON (((0 0, 1 0, 1 1, 0 0)))", "GEOMETRYCOLLECTION (POINT (1 2), LINESTRING (0 0, 1 1))",
              "LINESTRING Z (0 0 1, 1 1 2)", "POINT ZM (1 2 3 4)", "CIRCULARSTRING (0 0, 1 1, 2 0)", "POINT EMPTY")
        g = parse_wkt(w; srid = 4326)
        t = transform(g, 3857)
        @test typeof(t) == typeof(g) && t.srid == 3857 && hasz(t) == hasz(g) && hasm(t) == hasm(g) && num_points(t) == num_points(g)
        t isa JuangoGIS.GeomParts && @test all(x -> x.srid == 3857, t.geoms)
        back = transform(t, 4326)
        @test back.srid == 4326 && isapprox(back, g; atol = 1e-9)
    end
    @test transform(parse_wkt("POINT ZM (1 2 3 4)"), 3857).m == 4.0
end

@testset "django gis_tests geos_tests: GEOSIOTest, readers and writers (#547)" begin
    # test01_wktreader (no SRID, as GEOS's reader)
    wkt_r = WKTReader()
    ref = parse_wkt("POINT (5 23)"; srid = 0)
    @test read(wkt_r, "POINT (5 23)") == ref && read(wkt_r, Vector{UInt8}("POINT (5 23)")) == ref
    for bad in (1, 5.23, nothing, false)
        @test_throws "'wkt' must be bytes or str (got $(repr(bad)) instead)." read(wkt_r, bad)
    end
    # test02_wktwriter, test_wktwriter_constructor_arguments
    @test write(WKTWriter(), parse_wkt("POINT (5 23)")) == "POINT (5.0000000000000000 23.0000000000000000)"
    @test write(WKTWriter(dim = 3, trim = true, precision = 3), parse_wkt("POINT (5.34562 23 1.5)")) == "POINT Z (5.346 23 1.5)"
    # test03_wkbreader: bytes, hex as bytes, hex text
    wkb_r = WKBReader()
    hex = "000000000140140000000000004037000000000000"
    ref = parse_wkb(hex; srid = 0)
    @test read(wkb_r, hex2bytes(hex)) == ref && read(wkb_r, Vector{UInt8}(hex)) == ref && read(wkb_r, hex) == ref
    for bad in (1, 5.23, nothing, false)
        @test_throws "'wkb' must be bytes, str or memoryview (got $(repr(bad)) instead)." read(wkb_r, bad)
    end
    # test04_wkbwriter: byte order, output dimension, SRID
    wkb_w = WKBWriter()
    g = parse_wkt("POINT (5 23)")
    hex1, hex2 = "010100000000000000000014400000000000003740", "000000000140140000000000004037000000000000"
    @test write_hex(wkb_w, g) == uppercase(hex1) && write(wkb_w, g) == hex2bytes(hex1)
    for bad in (-1, 2, 523, "foo", nothing)
        wkb_w.byteorder = bad
        @test_throws "Byte order parameter must be 0 (Big Endian) or 1 (Little Endian)." write(wkb_w, g)
    end
    wkb_w.byteorder = 0
    @test write_hex(wkb_w, g) == uppercase(hex2) && write(wkb_w, g) == hex2bytes(hex2)
    wkb_w.byteorder = 1
    g = Point(5, 23, 17; srid = 4326)
    hex3d, hex3d_srid = "0101000080000000000000144000000000000037400000000000003140", "01010000A0E6100000000000000000144000000000000037400000000000003140"
    for bad in (-1, 0, 1, 4, 423, "foo", nothing)
        wkb_w.outdim = bad
        @test_throws "WKB output dimension must be 2 or 3" write(wkb_w, g)
    end
    wkb_w.outdim = 3
    @test write_hex(wkb_w, g) == hex3d && write(wkb_w, g) == hex2bytes(hex3d)
    wkb_w.srid = true
    @test write_hex(wkb_w, g) == hex3d_srid && write(wkb_w, g) == hex2bytes(hex3d_srid)
    # test_wkt_writer_trim
    wkt_w = WKTWriter()
    @test !wkt_w.trim && write(wkt_w, Point(1, 1)) == "POINT (1.0000000000000000 1.0000000000000000)"
    wkt_w.trim = true
    @test write(wkt_w, Point(1, 1)) == "POINT (1 1)" && write(wkt_w, Point(1.1, 1)) == "POINT (1.1 1)" &&
          write(wkt_w, Point(1 / 3, 1)) == "POINT (0.3333333333333333 1)"
    wkt_w.trim = false
    @test write(wkt_w, Point(1, 1)) == "POINT (1.0000000000000000 1.0000000000000000)"
    # test_wkt_writer_precision
    wkt_w = WKTWriter()
    @test wkt_w.precision === nothing && write(wkt_w, Point(1 / 3, 2 / 3)) == "POINT (0.3333333333333333 0.6666666666666666)"
    wkt_w.precision = 1
    @test write(wkt_w, Point(1 / 3, 2 / 3)) == "POINT (0.3 0.7)"
    wkt_w.precision = 0
    @test write(wkt_w, Point(1 / 3, 2 / 3)) == "POINT (0 1)"
    wkt_w.precision = nothing
    @test write(wkt_w, Point(1 / 3, 2 / 3)) == "POINT (0.3333333333333333 0.6666666666666666)"
    wkt_w.precision = "potato"
    @test_throws "WKT output rounding precision must be " write(wkt_w, Point(1, 2))
    # test_empty_point_wkb
    p = parse_wkt("POINT EMPTY"; srid = 4326)
    wkb_w = WKBWriter()
    @test_throws "Empty point is not representable in WKB." write(wkb_w, p)
    @test_throws "Empty point is not representable in WKB." write_hex(wkb_w, p)
    wkb_w.srid = true
    for (byteorder, h) in enumerate(["0020000001000010E67FF80000000000007FF8000000000000", "0101000020E6100000000000000000F87F000000000000F87F"])
        wkb_w.byteorder = byteorder - 1
        @test write_hex(wkb_w, p) == h && parse_wkb(write_hex(wkb_w, p)) == p && parse_wkb(write(wkb_w, p)) == p
    end
    # test_empty_polygon_wkb
    p = Polygon(Vector{Tuple{Float64,Float64}}[]; srid = 4326)
    for (byteorder, hexes) in enumerate([("000000000300000000", "0020000003000010E600000000"), ("010300000000000000", "0103000020E610000000000000")])
        wkb_w.byteorder = byteorder - 1
        for (srid, h) in enumerate(hexes)
            wkb_w.srid = srid == 2
            @test write_hex(wkb_w, p) == h && parse_wkb(write(wkb_w, p); srid = 0).srid == (srid == 2 ? 4326 : 0)
        end
    end
    # (Juango's own) GEOS's WKT for the other kinds
    w = WKTWriter(trim = true)
    @test write(w, parse_wkt("MULTIPOINT (0 0, 1 1)")) == "MULTIPOINT ((0 0), (1 1))"
    @test write(w, parse_wkt("POLYGON ((0 0, 1 0, 1 1, 0 0))")) == "POLYGON ((0 0, 1 0, 1 1, 0 0))"
    @test write(w, parse_wkt("GEOMETRYCOLLECTION (POINT (1 2), LINESTRING (0 0, 1 1))")) == "GEOMETRYCOLLECTION (POINT (1 2), LINESTRING (0 0, 1 1))"
    @test write(w, parse_wkt("LINESTRING Z (0 0 1, 1 1 2)")) == "LINESTRING (0 0, 1 1)" && write(WKTWriter(trim = true, dim = 3), parse_wkt("LINESTRING Z (0 0 1, 1 1 2)")) == "LINESTRING Z (0 0 1, 1 1 2)"
    @test write(w, parse_wkt("POINT EMPTY")) == "POINT EMPTY"
end

@testset "django gis_tests geos_tests: GEOSTest, prepared geometries and smaller APIs (#547)" begin
    # test_prepared
    mpoly = parse_wkt("MULTIPOLYGON(((0 0,0 5,5 5,5 0,0 0)),((5 5,5 10,10 10,10 5,5 5)))")
    prep = prepared(mpoly)
    for pnt in (Point(5, 5), Point(7.5, 7.5), Point(2.5, 7.5))
        @test contains(mpoly, pnt) == contains(prep, pnt) && intersects(mpoly, pnt) == intersects(prep, pnt) && covers(mpoly, pnt) == covers(prep, pnt)
    end
    @test crosses(prep, parse_wkt("LINESTRING(1 1, 15 15)")) && disjoint(prep, Point(-5, -5))
    @test overlaps(prep, Polygon([(-1, -1), (1, 1), (1, 0), (-1, -1)])) && touches(prep, Polygon([(-5, 0), (-5, 5), (0, 5), (-5, 0)]))
    @test within(prep, Polygon([(-1, -1), (-1, 11), (11, 11), (11, -1), (-1, -1)])) && covers(prep, Point(5, 5))
    @test contains_properly(prep, Point(1, 1)) && !contains_properly(prep, Point(0, 1))
    # test_fromfile: WKT and WKB
    ref_pnt = parse_geometry("POINT(5 23)")
    @test fromfile(IOBuffer(wkt(ref_pnt))) == ref_pnt && fromfile(IOBuffer(wkb(ref_pnt))) == ref_pnt
    mktempdir() do d
        f = joinpath(d, "p.wkt"); write(f, wkt(ref_pnt))
        @test fromfile(f) == ref_pnt
    end
    # test_is_counterclockwise
    lr = LinearRing((0, 0), (1, 0), (0, 1), (0, 0))
    @test is_counterclockwise(lr) === true && is_counterclockwise(LinearRing(reverse(lr.coords))) === false
    @test_throws "Orientation of an empty LinearRing cannot be determined." is_counterclockwise(LinearRing())
    # test_linearring (a closed LineString in Juango)
    for rr in DGO_DATA["linearrings"]
        l = parse_wkt(rr["wkt"])
        @test l isa LineString && num_points(l) == rr["n_p"] && is_valid(l) && !isempty(l)
        @test LinearRing(l.coords) == l && LinearRing(l.coords...) == l && LinearRing([collect(c) for c in l.coords]) == l
    end
    @test_throws "LinearRing requires at least 4 points, got 3." LinearRing((0, 0), (1, 1), (0, 0))
    @test_throws "LinearRing requires at least 4 points, got 1." LinearRing([(0, 0)])
    @test geojson(LinearRing((0, 0), (0, 1), (1, 1), (0, 0))) == Dict("type" => "LineString", "coordinates" => [[0.0, 0.0], [0.0, 1.0], [1.0, 1.0], [0.0, 0.0]])
    # test_polygons: geom_typeid, num_interior_rings, the rings
    for p in DGO_DATA["polygons"]
        poly = parse_wkt(p["wkt"])
        @test geom_typeid(poly) == 3 && num_interior_rings(poly) == p["n_i"]
        ring = exterior_ring(poly)
        @test ring isa LineString && is_closed(ring)
        p["ext_ring_cs"] isa AbstractVector && !isempty(p["ext_ring_cs"]) && @test [collect(c) for c in ring.coords] == [collect(Float64.(c)) for c in p["ext_ring_cs"]]
        for i in 1:num_interior_rings(poly)
            @test interior_ring(poly, i).coords == poly.rings[i + 1]
        end
        @test_throws BoundsError interior_ring(poly, num_interior_rings(poly) + 1)
    end
    @test geom_typeid(Point(1, 2)) == 0 && geom_typeid(LineString([(0, 0), (1, 1)])) == 1 && geom_typeid(parse_wkt("MULTIPOINT (0 0)")) == 4 &&
          geom_typeid(parse_wkt("MULTILINESTRING ((0 0, 1 1))")) == 5 && geom_typeid(parse_wkt("MULTIPOLYGON (((0 0, 1 0, 1 1, 0 0)))")) == 6 &&
          geom_typeid(parse_wkt("GEOMETRYCOLLECTION (POINT (1 2))")) == 7
    # test_srs (geom.srs): None without an SRID, or for one GDAL doesn't know
    @test geom_srs(Point(1, 2; srid = 4326)).name == "WGS 84" && geom_srs(Point(1, 2; srid = 32140)).srid == 32140
    @test geom_srs(Point(1, 2; srid = 0)) === nothing && geom_srs(Point(1, 2; srid = 999999)) === nothing
end
