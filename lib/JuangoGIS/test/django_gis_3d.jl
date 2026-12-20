# 3D geometries and spatial reference systems (#308): Z coordinates in Juango's geometry values (WKT, WKB, GeoJSON,
# KML), PointField(dim = 3) and the rest on PostGIS; Django's SpatialRefSys and GeometryColumns as spatial_ref_sys and
# geometry_columns. After Django's gis_tests geo3d (the parts that are values and columns, not GEOS operations) and
# test_spatialrefsys.py.
# julia --project=test lib/JuangoGIS/test/django_gis_3d.jl   (the PostGIS parts need JUANGO_TEST_DATABASE=postgresql://... with PostGIS)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

@testset "GIS 3D geometries: Z coordinates in WKT, WKB, GeoJSON and KML (#308)" begin
    p = Point(1, 2, 3)
    @test hasz(p) && coords(p) == (1.0, 2.0, 3.0) && p.z == 3.0
    @test !hasz(Point(1, 2)) && coords(Point(1, 2)) == (1.0, 2.0) && wkt(Point(1, 2)) == "POINT(1 2)"
    @test wkt(p) == "POINT Z (1 2 3)" && ewkt(p) == "SRID=4326;POINT Z (1 2 3)"
    @test parse_wkt("POINT Z (1 2 3)") == p && parse_wkt("POINT (1 2 3)") == p           # (three numbers: Z, as PostGIS)
    @test parse_wkt("SRID=32140;POINT Z (1 2 3)") == Point(1, 2, 3; srid = 32140)
    @test !hasz(parse_wkt("POINT M (1 2 3)")) && parse_wkt("POINT ZM (1 2 3 4)") != p && JuangoGIS.with_srid(parse_wkt("POINT ZM (1 2 3 4)"), p.srid) == Point(p.x, p.y, p.z; srid = p.srid, m = 4)   # (M values are kept)
    @test p != Point(1, 2) && p != Point(1, 2, 4) && hash(p) != hash(Point(1, 2))
    # lines and polygons
    l = LineString([(0, 0, 10), (1, 1, 20), (2, 0, 30)])
    @test hasz(l) && l.coords == [(0.0, 0.0), (1.0, 1.0), (2.0, 0.0)] && l.z == [10.0, 20.0, 30.0]
    @test coords(l) == [(0.0, 0.0, 10.0), (1.0, 1.0, 20.0), (2.0, 0.0, 30.0)] && num_points(l) == 3
    @test wkt(l) == "LINESTRING Z (0 0 10, 1 1 20, 2 0 30)" && parse_wkt(wkt(l)) == l
    poly = Polygon([(0, 0, 1), (4, 0, 2), (4, 4, 3), (0, 4, 4)])                         # (the ring is closed, its Z too)
    @test hasz(poly) && coords(poly)[1][end] == (0.0, 0.0, 1.0) && length(poly.z[1]) == 5
    @test wkt(poly) == "POLYGON Z ((0 0 1, 4 0 2, 4 4 3, 0 4 4, 0 0 1))" && parse_wkt(wkt(poly)) == poly
    holed = Polygon([[(0, 0, 0), (9, 0, 0), (9, 9, 0), (0, 9, 0)], [(2, 2, 5), (3, 2, 5), (3, 3, 5)]])
    @test length(holed.z) == 2 && parse_wkt(wkt(holed)) == holed
    @test_throws ArgumentError LineString([(0, 0, 1), (1, 1)])
    @test_throws ArgumentError Polygon([[(0, 0, 0), (9, 0, 0), (9, 9, 0)], [(2, 2), (3, 2), (3, 3)]])
    @test_throws ArgumentError parse_wkt("LINESTRING (0 0 1, 1 1)")
    # collections: 3D when their members are
    mp = MultiPoint([(1, 2, 3), (4, 5, 6)])
    @test hasz(mp) && wkt(mp) == "MULTIPOINT Z ((1 2 3), (4 5 6))" && parse_wkt(wkt(mp)) == mp
    ml = MultiLineString([[(0, 0, 1), (1, 1, 2)], [(2, 2, 3), (3, 3, 4)]])
    @test hasz(ml) && parse_wkt(wkt(ml)) == ml
    mpoly = MultiPolygon([poly, holed])
    @test hasz(mpoly) && parse_wkt(wkt(mpoly)) == mpoly
    gc = GeometryCollection([p, l])
    @test hasz(gc) && wkt(gc) == "GEOMETRYCOLLECTION Z (POINT Z (1 2 3), LINESTRING Z (0 0 10, 1 1 20, 2 0 30))"
    @test parse_wkt(wkt(gc)) == gc && !hasz(GeometryCollection([p, Point(1, 2)])) && !hasz(MultiPoint(Point[]))
    # WKB / EWKB: the 3D flag, as GEOS writes it
    @test startswith(hexewkb(p), "01010000A0E6100000") && startswith(hexwkb(p), "0101000080")
    for g in (p, l, poly, holed, mp, ml, mpoly, gc)
        g2 = JuangoGIS.with_srid(g, 32140)
        @test parse_wkb(wkb(g)) == g && parse_wkb(hexewkb(g2)) == g2
    end
    @test parse_wkb(hexwkb(Point(1, 2))) == Point(1, 2)                                  # (2D unchanged)
    # GeoJSON: three coordinates
    @test geojson(p)["coordinates"] == [1.0, 2.0, 3.0] && geojson(l)["coordinates"][2] == [1.0, 1.0, 20.0]
    for g in (p, l, poly, mp, ml, mpoly, gc)
        @test from_geojson(Juango.JSON.json(geojson(g))) == g
    end
    # KML: the height is the Z
    @test kml(p) == "<Point><coordinates>1.0,2.0,3.0</coordinates></Point>"
    @test kml(Point(1, 2)) == "<Point><coordinates>1.0,2.0,0</coordinates></Point>"
    @test occursin("<coordinates>0.0,0.0,10.0 1.0,1.0,20.0 2.0,0.0,30.0</coordinates>", kml(l))
    # isapprox compares the Zs too
    @test isapprox(p, Point(1, 2, 3.0004); atol = 1e-3) && !isapprox(p, Point(1, 2, 3.1); atol = 1e-3)
    @test !isapprox(p, Point(1, 2); atol = 1)
    @test extent(l) == (0.0, 0.0, 2.0, 1.0)                                              # (a 2D extent, as Django's)

    # fields: dim = 3 is the type with Z, as PostGIS names it
    f = PointField(dim = 3)
    @test JuangoGIS.geo_spec(f)[1] === :POINTZ && JuangoGIS.geo_dim(f) == 3 && JuangoGIS.geo_dim(PointField()) == 2
    @test JuangoGIS.geo_of(LineStringField(dim = 3, srid = 32140)) === Symbol("LINESTRINGZ:32140")
    @test JuangoGIS.geo_spec(GeometryField(dim = 3))[1] === :GEOMETRYZ
    @test_throws ArgumentError PointField(dim = 4)
    @test JuangoGIS.geometry_column_type(Juango.PostgresBackend(""), JuangoGIS.geo_of(f)) == "geometry(POINTZ, 4326)"
    # the alter of a column's dimension forces its values to it
    sql = Juango.alter_column_type_sql(Juango.PostgresBackend(""), "t", "pt", "geometry(POINTZ, 4326)")
    @test occursin("USING ST_Force3D(\"pt\")::geometry(POINTZ, 4326)", sql)
    @test occursin("USING ST_Force2D(\"pt\")::geometry(POINT, 4326)", Juango.alter_column_type_sql(Juango.PostgresBackend(""), "t", "pt", "geometry(POINT, 4326)"))
    @test occursin("USING \"n\"::integer", Juango.alter_column_type_sql(Juango.PostgresBackend(""), "t", "n", "integer"))
end

@testset "GIS spatial reference systems: SpatialRefSys from its WKT (#308)" begin
    # test_spatialrefsys.py's test_get_units / test_ellipsoid / test_osr, on WKT as PostGIS stores it
    wgs84 = JuangoGIS.SpatialRefSys(4326, "EPSG", 4326,
        """GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563,AUTHORITY["EPSG","7030"]],AUTHORITY["EPSG","6326"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4326"]]""",
        "+proj=longlat +datum=WGS84 +no_defs")
    @test wgs84.name == "WGS 84" && wgs84.geographic && !wgs84.projected && wgs84.datum == "WGS_1984"
    @test wgs84.spheroid == "WGS 84" && wgs84.semi_major == 6378137.0 && wgs84.inverse_flattening == 298.257223563
    @test isapprox(wgs84.semi_minor, 6356752.314245179; rtol = 1e-12) && wgs84.ellipsoid[1] == 6378137.0
    @test wgs84.units == (0.0174532925199433, "degree") && wgs84.angular_name == "degree" && wgs84.linear_units === nothing
    @test wgs84.wkt == wgs84.srtext && wgs84.proj4 == "+proj=longlat +datum=WGS84 +no_defs" && wgs84.auth_srid == 4326
    tx = JuangoGIS.SpatialRefSys(2276, "EPSG", 2276,
        """PROJCS["NAD83 / Texas North Central (ftUS)",GEOGCS["NAD83",DATUM["North_American_Datum_1983",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY["EPSG","6269"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4269"]],PROJECTION["Lambert_Conformal_Conic_2SP"],PARAMETER["standard_parallel_1",33.98333333333333],UNIT["US survey foot",0.3048006096012192,AUTHORITY["EPSG","9003"]],AXIS["X",EAST],AXIS["Y",NORTH],AUTHORITY["EPSG","2276"]]""",
        "+proj=lcc +units=us-ft +no_defs")
    @test tx.projected && !tx.geographic && tx.name == "NAD83 / Texas North Central (ftUS)"
    @test tx.units == (0.3048006096012192, "US survey foot") && tx.linear_name == "US survey foot"
    @test tx.angular_units == 0.0174532925199433 && tx.spheroid == "GRS 1980" && tx.datum == "North_American_Datum_1983"
    @test :ellipsoid in propertynames(tx) && sprint(show, tx) == "SpatialRefSys(2276, \"NAD83 / Texas North Central (ftUS)\")"
    @test JuangoGIS.parse_srs_wkt("") === nothing && JuangoGIS.SpatialRefSys(1, nothing, nothing, "", "").name === nothing
end

if IS_POSTGRES
@model struct Gis3dCity
    name = CharField(max_length = 50)
    point = PointField(dim = 3)
end
@model struct Gis3dRoute
    name = CharField(max_length = 50)
    line = LineStringField(dim = 3, srid = 32140, null = true)
    flat = PointField(null = true)
end

redirect_stdout(devnull) do
    Juango.sync_models!([Gis3dCity, Gis3dRoute]); append!(PORT_MODELS, [Gis3dCity, Gis3dRoute])
end
@testset "GIS 3D geometries on PostGIS, spatial_ref_sys and geometry_columns (#308)" begin
    port_block() do
        tc, tr = Juango.modelmeta(Gis3dCity).table, Juango.modelmeta(Gis3dRoute).table
        # geo3d's test_3d_hasz / test_3d_point: a Z goes in and comes back
        houston = create(Gis3dCity; name = "Houston", point = Point(-95.363151, 29.763374, 18))
        got = get(Gis3dCity; name = "Houston").point
        @test hasz(got) && got.z == 18.0 && isapprox(got, Point(-95.363151, 29.763374, 18); atol = 1e-9)
        line = LineString([(0, 0, 10), (100, 100, 20)]; srid = 32140)
        r = create(Gis3dRoute; name = "r1", line = line, flat = Point(1, 2))
        r2 = get(Gis3dRoute; id = r.id)
        @test r2.line == line && !hasz(r2.flat)
        # PostGIS keeps a 3D column 3D
        @test_throws Exception Juango.atomic(() -> create(Gis3dCity; name = "Flat", point = Point(1, 2)))
        @test filter(Gis3dCity; point__intersects = Point(-95.363151, 29.763374, 18)) |> count == 1
        # GeometryColumns (inspectapp test_3d_columns's coord_dimension)
        cols = geometry_columns(table = tr)
        @test [(c.f_geometry_column, c.coord_dimension, c.srid, c.type) for c in cols] == [("flat", 2, 4326, "POINT"), ("line", 3, 32140, "LINESTRING")]
        @test any(c -> c.f_table_name == tc && c.coord_dimension == 3, geometry_columns())
        # inspectdb writes dim = 3
        @test first(Juango.geometry_field_for(tc, "point", false)) == "PointField(dim = 3)"
        @test first(Juango.geometry_field_for(tr, "line", false)) == "LineStringField(srid = 32140, dim = 3)"
        # the spatial index of a 3D column is n-dimensional
        idx = only(collect(Juango.execute("SELECT indexdef FROM pg_indexes WHERE tablename = ? AND indexdef ILIKE '%gist%'", Any[tc])))[:indexdef]
        @test occursin("gist_geometry_ops_nd", idx)
        # SpatialRefSys (test_spatialrefsys.py: test_retrieve, test_add_entry's lookups)
        s = spatial_ref_sys(4326)
        @test s isa SpatialRefSys && s.auth_name == "EPSG" && s.auth_srid == 4326 && s.geographic && s.name == "WGS 84"
        @test s.spheroid == "WGS 84" && s.semi_major == 6378137.0 && s.units[2] == "degree" && occursin("+proj=longlat", s.proj4)
        tx = spatial_ref_sys(2276)
        @test tx.projected && occursin("US survey foot", tx.linear_name) && isapprox(tx.linear_units, 0.3048006096; atol = 1e-9)
        @test spatial_ref_sys(999999) === nothing
        @test [x.srid for x in spatial_ref_sys(auth_name = "EPSG", auth_srid = 32140)] == [32140]
    end
end

@testset "GIS 3D on PostGIS: Extent3D and num_dimensions (#547)" begin
    port_block() do
        for (n, x, y, z) in (("Houston", -95.363151, 29.763374, 18), ("Dallas", -96.801611, 32.782057, 147), ("Wellington", 174.783117, -41.315268, 14),
                             ("Victoria", -123.305196, 48.462611, 1433))
            create(Gis3dCity; name = n, point = Point(x, y, z))
        end
        # geo3d's test_extent and test_extent3d_filter
        ext = aggregate(objects(Gis3dCity), Extent3D(:point))[:point__extent3d]
        @test all(isapprox.(ext, (-123.305196, -41.315268, 14, 174.783117, 48.462611, 1433); atol = 1e-6))
        @test aggregate(Juango.none(objects(Gis3dCity)), Extent3D(:point))[:point__extent3d] === nothing
        ll = aggregate(objects(Gis3dCity); ll_cities = Extent3D(:point; filter = Q(name__contains = "ll")))[:ll_cities]
        @test all(isapprox.(ll, (-96.801611, -41.315268, 14.0, 174.783117, 32.782057, 147.0); atol = 1e-6))
        # geoapp's test_num_dimensions: the function, and the lookup (a transform, Django 6.1's num_dimensions)
        @test all(c -> c.n == 3, annotate(objects(Gis3dCity); n = NumDimensions(:point)))
        @test all(c -> c.n == 3, annotate(objects(Gis3dCity); n = F("point__num_dimensions")))
        @test count(filter(Gis3dCity; point__num_dimensions = 3)) == 4 && count(filter(Gis3dCity; point__num_dimensions__lt = 3)) == 0
        create(Gis3dRoute; name = "flat", flat = Point(1, 2))
        @test count(filter(Gis3dRoute; flat__num_dimensions = 2)) == 1 && count(filter(Gis3dRoute; flat__num_dimensions__gt = 2)) == 0
    end
end
end
