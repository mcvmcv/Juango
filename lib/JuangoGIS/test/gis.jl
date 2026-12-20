# JuangoGIS: geometry values, fields and queries (moved from test/orm.jl).
# julia --project=test lib/JuangoGIS/test/gis.jl
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

@testset "GIS" begin
    # geometry values: WKT, EWKT, WKB and GeoJSON (no database needed)
    p = Point(174.7762, -41.2865)
    @test wkt(p) == "POINT(174.7762 -41.2865)" && ewkt(p) == "SRID=4326;POINT(174.7762 -41.2865)"
    @test parse_wkt(ewkt(p)) == p && parse_wkt("POINT (1 2)"; srid = 2193) == Point(1, 2; srid = 2193)
    sq = Polygon([(0, 0), (10, 0), (10, 10), (0, 10)])
    @test wkt(sq) == "POLYGON((0 0, 10 0, 10 10, 0 10, 0 0))"          # rings are closed
    for g in (sq, LineString([(0, 0), (1, 1.5)]), MultiPoint([(1, 2), (3, 4)]), MultiPolygon([sq, Polygon([(20, 20), (21, 20), (21, 21)])]),
              MultiLineString([[(0, 0), (1, 1)], [(2, 2), (3, 3)]]), Polygon([[(0, 0), (9, 0), (9, 9), (0, 0)], [(1, 1), (2, 1), (2, 2), (1, 1)]]))
        @test parse_wkt(wkt(g)) == g && from_geojson(geojson(g)) == g && from_geojson(JSON.json(geojson(g))) == g
    end
    @test parse_wkt("MULTIPOINT(1 2, 3 4)") == MultiPoint([(1, 2), (3, 4)])
    @test parse_wkb("0101000000000000000000F03F0000000000000040") == Point(1, 2)                 # WKB
    @test parse_wkb("0101000020E6100000000000000000F03F0000000000000040") == Point(1, 2)         # EWKB with SRID
    @test parse_wkb("0101000020910800000000000000005940000000000000F03F").srid == 2193
    @test geojson(p) == Dict("type" => "Point", "coordinates" => [174.7762, -41.2865])
    @test JuangoGIS.meters(D(km = 1.5)) == 1500 && JuangoGIS.meters(D(mi = 1)) ≈ 1609.344
    @test_throws ArgumentError parse_wkt("CIRCLE(1 2)")
    f = PointField()
    @test JuangoGIS.parse_geometry_input(f, "POINT(1 2)") == Point(1, 2)
    @test JuangoGIS.parse_geometry_input(f, "{\"type\": \"Point\", \"coordinates\": [1, 2]}") == Point(1, 2)
    @test_throws JuangoGIS.GeometryFormError JuangoGIS.parse_geometry_input(f, "LINESTRING(0 0, 1 1)")

    if !IS_POSTGRES          # (MySQL and MariaDB: django_gis_mysql.jl)
        IS_MYSQL || @test_throws Juango.ImproperlyConfigured JuangoGIS.geometry_column_type(Juango.backend(), Symbol("POINT:4326"))
    else
        quiet(fn) = redirect_stdout(fn, devnull)
        try
            @eval @model struct City
                name = CharField(max_length = 50)
                location = PointField()
                Meta(app_label = "gistest", table = "gis_city")
            end
            @eval @model struct Region
                name = CharField(max_length = 50)
                area = PolygonField()
                Meta(app_label = "gistest", table = "gis_region")
            end
            @eval @model struct Route
                name = CharField(max_length = 50)
                path = LineStringField(geography = true)
                Meta(app_label = "gistest", table = "gis_route")
            end
            quiet(() -> Juango.sync_models!([City, Region, Route]))
            @test !isempty(Juango.execute("SELECT 1 FROM pg_indexes WHERE tablename = 'gis_city' AND indexdef LIKE '%gist%'"))
            wlg = create(City; name = "Wellington", location = Point(174.7762, -41.2865))
            create(City; name = "Auckland", location = Point(174.7633, -36.8485))
            create(City; name = "Christchurch", location = Point(172.6362, -43.5321))
            region = create(Region; name = "Lower North Island",
                            area = Polygon([(174.0, -41.8), (176.5, -41.8), (176.5, -39.5), (174.0, -39.5)]))
            @test get(City; name = "Wellington").location == Point(174.7762, -41.2865)
            @test get(Region; id = region.id).area == region.area
            names(qs) = sort([c.name for c in qs])

            @test names(filter(City; location__within = region.area)) == ["Wellington"]
            @test names(filter(City; location__intersects = region.area)) == ["Wellington"]
            @test [r.name for r in filter(Region; area__contains = wlg.location)] == ["Lower North Island"]
            @test names(filter(City; location__disjoint = region.area)) == ["Auckland", "Christchurch"]
            near = Point(174.78, -41.29)
            @test names(filter(City; location__distance_lte = (near, D(km = 50)))) == ["Wellington"]
            @test names(filter(City; location__distance_gt = (near, D(km = 400)))) == ["Auckland"]
            @test names(filter(City; location__dwithin = (near, D(km = 350)))) == ["Christchurch", "Wellington"]
            @test names(filter(City; location__within = Polygon([(1748000, 5420000), (1760000, 5420000), (1760000, 5440000), (1748000, 5440000)]; srid = 2193))) == ["Wellington"]

            ranked = collect(order_by(annotate(objects(City); d = Distance(:location, near)), "d"))
            @test [c.name for c in ranked] == ["Wellington", "Christchurch", "Auckland"]
            @test ranked[3].d isa D && 400_000 < ranked[3].d.m < 500_000  # Wellington-Auckland ~495 km (a D, #306)
            @test D(km = 400) < ranked[3].d < D(km = 500) && ranked[3].d.unit == "m"
            @test_throws ArgumentError ranked[3].d < 500_000              # (a bare number: which unit? said loudly)
            @test_throws ArgumentError ranked[3].d == 5
            @test JSON.parse(JSON.json(Dict("d" => D(km = 2))))["d"] == 2000.0   # (in JSON: metres)
            @test 3e10 < first(annotate(objects(Region); a = Area(:area))).a.sq_m < 6e10
            @test JSON.parse(first(annotate(filter(City; name = "Auckland"); g = AsGeoJSON(:location))).g)["type"] == "Point"

            create(Route; name = "SH1", path = LineString([(174.7762, -41.2865), (174.7633, -36.8485)]))
            r = get(Route; name = "SH1")
            @test r.path isa LineString && 490_000 < first(annotate(objects(Route); l = GeoLength(:path))).l.m < 500_000
            @test [x.name for x in filter(Route; path__distance_lte = (Point(174.77, -40.0), D(km = 20)))] == ["SH1"]

            fc = geojson(order_by(objects(City), "name"); geometry = :location)
            @test fc["type"] == "FeatureCollection" && length(fc["features"]) == 3
            @test fc["features"][1]["properties"]["name"] == "Auckland" && fc["features"][1]["geometry"]["type"] == "Point"

            fm = ModelForm(City; data = Dict("name" => "Nelson", "location" => "POINT(173.284 -41.2706)"))
            @test is_valid(fm) && save!(fm).location == Point(173.284, -41.2706)
            bad = ModelForm(City; data = Dict("name" => "x", "location" => "LINESTRING(0 0, 1 1)"))
            @test !is_valid(bad) && only(bad.errors[:location]) == "Invalid geometry type."
            html = string(as_p(ModelForm(City; instance = wlg)))
            @test occursin("leaflet", html) && occursin("geo-map", html) && occursin("SRID=4326;POINT(174.7762 -41.2865)", html)
        finally
            foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "gistest", Juango.all_models()))
            for t in ("gis_route", "gis_region", "gis_city")
                Juango.execute("DROP TABLE IF EXISTS \"$t\"")
            end
        end
    end
end
