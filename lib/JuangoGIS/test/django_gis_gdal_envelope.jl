# Django's gis_tests/gdal_tests/test_envelope.py (EnvelopeTest) and test_driver.py (DriverTest), ported (#322). No database.
# julia --project=test lib/JuangoGIS/test/django_gis_gdal_envelope.jl
#
# gdal.Envelope is OGREnvelope (Envelope is the database function, ST_Envelope); it's mutable here too; `expand_to_include!` is Django's `expand_to_include`. GDALException is a DataSourceError,
# Python's ValueError/TypeError an ArgumentError. Juango's drivers are the formats it reads (ESRI Shapefile, GeoJSON,
# CSV, GPKG, KML, GML, OGR_VRT, MEM): GDAL's others (MapInfo, S57, DGN, GTiff, JPEG, PNG, TIGER) aren't there.
# Not translated: test_registered (no driver registration to do).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

struct EnvTestPoint
    x::Float64
    y::Float64
end

@testset "django gis_tests gdal_tests: EnvelopeTest (#322)" begin
    # test01_init
    e1 = OGREnvelope((0, 0, 5, 5))
    @test OGREnvelope(0, 0, 5, 5) == e1 && OGREnvelope(0, "0", "5", 5) == e1 && OGREnvelope(e1) == e1
    @test_throws DataSourceError OGREnvelope((5, 5, 0, 0))
    @test_throws DataSourceError OGREnvelope(5, 5, 0, 0)
    @test_throws DataSourceError OGREnvelope((0, 0, 5, 5, 3))
    @test_throws DataSourceError OGREnvelope(())
    @test_throws ArgumentError OGREnvelope(0, "a", 5, 5)
    @test_throws ArgumentError OGREnvelope("foo")
    @test_throws DataSourceError OGREnvelope((1, 1, 0, 0))
    @test OGREnvelope(0, 0, 0, 0) isa OGREnvelope
    # test02_properties
    e = OGREnvelope(0, 0, 2, 3)
    @test e.min_x == 0 && e.min_y == 0 && e.max_x == 2 && e.max_y == 3 && ll(e) == (0, 0) && ur(e) == (2, 3) && Tuple(e) == (0, 0, 2, 3)
    @test wkt(e) == "POLYGON((0.0 0.0,0.0 3.0,2.0 3.0,2.0 0.0,0.0 0.0))" && string(e) == "(0.0, 0.0, 2.0, 3.0)"
    # test03_equivalence
    e1, e2 = OGREnvelope(0.523, 0.217, 253.23, 523.69), OGREnvelope((0.523, 0.217, 253.23, 523.69))
    @test e1 == e2 && (0.523, 0.217, 253.23, 523.69) == e1
    # test04 .. test08: expand_to_include with a point (two numbers or a tuple), an extent (four numbers or a tuple),
    # an Envelope, and anything with x and y
    e = OGREnvelope(0, 0, 5, 5); expand_to_include!(e, 2, 6); @test (0, 0, 5, 6) == e
    expand_to_include!(e, -1, -1); @test (-1, -1, 5, 6) == e
    e = OGREnvelope(0, 0, 5, 5); expand_to_include!(e, (10, 10)); @test (0, 0, 10, 10) == e
    expand_to_include!(e, (-10, -10)); @test (-10, -10, 10, 10) == e
    e = OGREnvelope(0, 0, 5, 5); expand_to_include!(e, -1, 1, 3, 7); @test (-1, 0, 5, 7) == e
    e = OGREnvelope(0, 0, 5, 5); expand_to_include!(e, (-1, 1, 3, 7)); @test (-1, 0, 5, 7) == e
    e = OGREnvelope(0, 0, 5, 5); expand_to_include!(e, OGREnvelope(-1, 1, 3, 7)); @test (-1, 0, 5, 7) == e
    e = OGREnvelope(0, 0, 5, 5); expand_to_include!(e, EnvTestPoint(-1, 1)); @test (-1, 0, 5, 5) == e
    expand_to_include!(e, EnvTestPoint(10, 10)); @test (-1, 0, 10, 10) == e
    # (Juango's own) a Point and another geometry
    e = OGREnvelope(0, 0, 1, 1); expand_to_include!(e, Point(3, 4)); expand_to_include!(e, LineString([(-2, 0), (0, -5)]))
    @test (-2, -5, 3, 4) == e
end

@testset "django gis_tests gdal_tests: DriverTest (#322)" begin
    # test01_valid_driver: the ones Juango has
    for d in ("ESRI Shapefile", "CSV", "GML", "KML", "MEM", "GeoJSON", "GPKG", "OGR_VRT")
        @test string(Driver(d)) == d
    end
    # test02_invalid_driver
    for d in ("Foo baz", "clucka", "ESRI Shp", "ESRI rast", "GTiff")
        @test_throws DataSourceError Driver(d)
    end
    # test03_aliases
    for (a, full) in ("eSrI" => "ESRI Shapefile", "SHAPE" => "ESRI Shapefile", "sHp" => "ESRI Shapefile")
        @test string(Driver(a)) == full
    end
    # test_from_index
    @test any(Driver(i).name == "MEM" for i in 0:driver_count()-1)
    # test_type_error
    e = try Driver([]) catch e; e end
    @test e isa DataSourceError && startswith(e.msg, "Unrecognized input type for GDAL/OGR Driver: ")
    # (Juango's own) each DataSource's driver is one of them
    data = joinpath(@__DIR__, "gis_data")
    for p in (joinpath(data, "test_point", "test_point.shp"), joinpath(data, "has_nulls", "has_nulls.geojson"),
              joinpath(data, "test_vrt", "test_vrt.vrt"), joinpath(data, "gpkg", "poly_golden.gpkg"))
        @test Driver(DataSource(p).driver).name == DataSource(p).driver
    end
end
