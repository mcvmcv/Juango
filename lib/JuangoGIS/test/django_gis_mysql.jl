# MySQL and MariaDB's spatial backend (#544): Django's gis_tests geoapp tests (tests.py and test_functions.py) where
# they apply to MySQL, with Django's per-backend skips as gis_features() flags, and the flags themselves.
# julia --project=test lib/JuangoGIS/test/django_gis_mysql.jl   (JUANGO_TEST_DATABASE=mysql://...; elsewhere only the flags)
#
# Not translated (Django skips them on MySQL too): transforms in the database (Juango transforms in Julia first),
# geography, 3D storage (geo3d: MySQL has no Z), rasters, empty geometries, the bounding box lookups MySQL lacks
# (left, right, strictly_above, ...), the spatial aggregates (Extent, MakeLine, Union; Collect before MariaDB 12.0.1)
# and the functions in gis_features().unsupported_functions.
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
isdefined(Main, :DgfModels) || include("django_gis_functions.jl")

@testset "GeoDjango's spatial features per backend (#544)" begin
    feats = gis_features()
    if IS_POSTGRES
        @test feats.name == "postgis" && feats.supports_transform && feats.supports_geography && feats.supports_3d_storage && feats.supports_raster
        @test has_function(feats, "Transform") && has_function(feats, "AsKML") && JuangoGIS.supports_union_aggr(feats)
    elseif IS_MYSQL
        @test feats.name == "mysql" && feats.gis_enabled && !feats.supports_transform && !feats.supports_geography && !feats.supports_3d_storage
        @test !feats.has_spatialrefsys_table && !feats.supports_raster && !feats.supports_area_geodetic && !feats.supports_null_geometries
        @test !has_function(feats, "Transform") && !has_function(feats, "AsKML") && has_function(feats, "Area") && has_function(feats, "Centroid")
        @test !JuangoGIS.supports_extent_aggr(feats) && !JuangoGIS.supports_union_aggr(feats) && !JuangoGIS.supports_make_line_aggr(feats)
        @test "contains" in feats.gis_operators && !("left" in feats.gis_operators) && JuangoGIS.supports_crosses_lookup(feats)
    else
        @test !feats.gis_enabled && feats.name == "" && !has_function(feats, "Area")
    end
    @test_throws ArgumentError has_function(feats, "Frobnicate")          # (Django: has_Frobnicate_function isn't valid)
end

if IS_MYSQL
const DGM_MARIADB = JuangoGIS.my_gis_server()[1]

@testset "django gis_tests geoapp on MySQL/MariaDB (#544)" begin
  override_settings(FIXTURE_DIRS = [DGF_FIXTURES]) do
    port_block() do
        feats = gis_features()
        @test loaddata("geoapp_initial") == 12
        cities, countries, states = objects(DgfCity), objects(DgfCountry), objects(DgfState)
        names(qs) = sort([x.name for x in qs])
        # test_fixtures; the columns are MySQL's spatial types, with their SRIDs
        @test count(countries) == 2 && count(cities) == 8 && count(states) == 2
        cols = Dict(String(r[:c]) => (Int(r[:s]), Int(r[:t])) for r in execute(
            "SELECT G_GEOMETRY_COLUMN AS c, SRID AS s, GEOMETRY_TYPE AS t FROM information_schema.GEOMETRY_COLUMNS WHERE G_TABLE_NAME = 'dgf_countrywm'"))
        @test cols["mpoly"] == (3857, 6)                                   # (6: MULTIPOLYGON)
        # (a SPATIAL index on a NOT NULL column; none on a nullable one, which MySQL can't index)
        idx = Dict(String(r[:c]) => String(r[:t]) for r in execute(
            "SELECT COLUMN_NAME AS c, INDEX_TYPE AS t FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('dgf_city', 'dgf_state')"))
        @test get(idx, "point", "") == "SPATIAL" && !haskey(idx, "poly")
        # (no geography, no 3D)
        @test_throws Juango.ImproperlyConfigured JuangoGIS.geometry_column_type(Juango.backend(), Symbol("POINT:4326:geog"))
        @test_throws Juango.ImproperlyConfigured JuangoGIS.geometry_column_type(Juango.backend(), Symbol("POINTZ:4326"))

        # test_lookup_insert_transform: a point in another SRID, transformed (in Julia) when it's saved and looked up
        sa_4326 = parse_wkt("POINT (-98.493183 29.424170)")
        @test get(countries; mpoly__intersects = sa_4326).name == "Texas"
        p3857 = transform(sa_4326, 3857)
        @test get(countries; mpoly__intersects = p3857).name == "Texas"
        create(DgfCity; name = "San Antonio", point = p3857)
        sa = get(cities; name = "San Antonio").point
        @test sa.srid == 4326 && isapprox(sa, sa_4326; atol = 1e-6)
        # test_createnull
        @test_throws Exception create(DgfCity; name = "nowhere", point = nothing)
        # test_geometryfield
        for gm in (Point(5, 23), LineString([(0, 0), (1, 1), (5, 5)]), Polygon([(0, 0), (0, 5), (5, 5), (5, 0)]),
                   MultiPolygon([Polygon([(0, 0), (0, 5), (5, 5), (5, 0)]), Polygon([(1, 1), (1, 2), (2, 2), (2, 1)])]))
            f = create(DgfFeature; name = JuangoGIS.geom_type(gm), geom = gm)
            @test get(objects(DgfFeature); id = f.id).geom == gm
        end
        # test_raw_sql_query
        r = only(collect(raw(DgfCity, "SELECT id, name, point FROM dgf_city WHERE name = 'Pueblo'")))
        @test r.point isa Point && r.point.srid == 4326 && r.point == Point(-104.609252, 38.255001)
        # test_dumpdata_loaddata_cycle
        data = dumpdata("geoapp.city")
        @test occursin("\"point\":\"SRID=4326;POINT(-104.609252 38.255001)\"", data)
        before = sort([(x.name, x.point) for x in cities]; by = first)
        delete!(cities)
        path = joinpath(mktempdir(), "cities.json"); write(path, data)
        loaddata(path)
        @test sort([(x.name, x.point) for x in cities]; by = first) == before
        # SaveLoadTests (MariaDB: no nested collections)
        for gm in (MultiLineString([[(0, 0), (1, 1)], [(2, 2), (3, 3)]]), MultiPoint([(1, 1), (2, 2)]),
                   GeometryCollection([Point(2, 2), LineString([(0, 0), (2, 2)]), Polygon([(0, 0), (0, 1), (1, 1), (0, 0)])]))
            f = create(DgfFeature; name = "saveload", geom = gm)
            @test get(objects(DgfFeature); id = f.id).geom == gm
        end
        # (update! and bulk_update! too)
        f = create(DgfFeature; name = "moved", geom = Point(1, 1))
        update!(filter(objects(DgfFeature); id = f.id); geom = Point(2, 2))
        @test get(objects(DgfFeature); id = f.id).geom == Point(2, 2)
        delete!(objects(DgfFeature))

        # GeoLookupTest
        ptown = get(cities; name = "Pueblo")
        @test count(filter(cities; point__disjoint = ptown.point)) == count(cities) - 1
        @test names(filter(states; poly__disjoint = ptown.point)) == ["Kansas"]
        texas = get(countries; name = "Texas")
        @test names(filter(cities; point__contained = texas.mpoly)) == ["Dallas", "Houston", "Oklahoma City", "San Antonio"]
        houston, wellington, okcity, lawrence = (get(cities; name = n) for n in ("Houston", "Wellington", "Oklahoma City", "Lawrence"))
        @test get(countries; mpoly__contains = houston.point).name == "Texas"
        @test get(countries; mpoly__contains = hexewkb(wellington.point)).name == "New Zealand"
        @test get(states; poly__contains = lawrence.point).name == "Kansas"
        @test isempty(collect(filter(countries; mpoly__contains = ptown.point)))
        @test isempty(collect(filter(countries; mpoly__contains = wkt(okcity.point))))
        @test names(filter(countries; mpoly__bbcontains = okcity.point)) == ["Texas"]
        create(DgfTrack; name = "Line1", line = LineString([(-95, 29), (-60, 0)]))
        @test count(filter(objects(DgfTrack); line__crosses = LineString([(-95, 0), (-60, 29)]))) == 1
        @test count(filter(objects(DgfTrack); line__crosses = LineString([(-95, 30), (0, 30)]))) == 0
        pnt = parse_wkt("POINT (-95.363151 29.763374)")
        @test get(cities; point = pnt).name == get(cities; point__same_as = pnt).name == get(cities; point__equals = pnt).name == "Houston"
        @test names(filter(states; poly__bboverlaps = Polygon([(-103, 38), (-101, 38), (-101, 39), (-103, 39)]))) == ["Colorado", "Kansas"]
        @test names(filter(cities; point__within = texas.mpoly)) == ["Dallas", "Houston", "San Antonio"]
        # test_null_geometries (a nullable column: no spatial index, but NULL works)
        create(DgfState; name = "Puerto Rico")
        @test names(filter(states; poly__isnull = true)) == ["Puerto Rico"]
        @test names(exclude(states; poly = nothing)) == ["Colorado", "Kansas"]
        delete!(filter(states; name = "Puerto Rico"))
        # test_relate_lookup (MariaDB's ST_Relate; MySQL has none)
        ks = get(states; name = "Kansas").poly
        if DGM_MARIADB
            @test_throws ArgumentError count(filter(countries; mpoly__relate = (sa_4326, 0)))
            @test get(countries; mpoly__relate = (parse_wkt("POINT(-98.4919715741052 29.4333344025053)"), "T*T***FF*")).name == "Texas"
            @test get(countries; mpoly__relate = (transform(parse_wkt("POINT(-98.4919715741052 29.4333344025053)"), 3857), "T********")).name == "Texas"
            @test get(cities; point__relate = (ks, "T********")).name == "Lawrence"
        end
        # an F() on the right: another geometry field of the row, in the same SRID
        create(DgfManyPointModel; name = "near", point1 = Point(1, 1), point2 = Point(1, 1), point3 = Point(0, 0; srid = 3857))
        create(DgfManyPointModel; name = "far", point1 = Point(1, 1), point2 = Point(2, 2), point3 = Point(0, 0; srid = 3857))
        @test names(filter(objects(DgfManyPointModel); point1__equals = F(:point2))) == ["near"]
        # (test_within_subquery isn't: MariaDB refuses a spatial subquery under the test runner's READ UNCOMMITTED isolation)
        # distance lookups: metres on the sphere for a geodetic field (ST_Distance_Sphere)
        @test names(filter(cities; point__distance_lte = (houston.point, D(km = 400)))) == ["Dallas", "Houston", "San Antonio"]
        @test names(filter(cities; point__distance_lt = (houston.point, 1))) == ["Houston"]           # (metres)
        @test count(filter(cities; point__distance_gte = (houston.point, D(km = 400)))) == count(cities) - 3
        # the lookups MySQL doesn't have (Django's skipUnlessDBFeature / gis_operators), and those MariaDB lacks
        for lk in ("left", "right", "strictly_above", "overlaps_left", "dwithin", "isempty", "contains_properly", "covers")
            @test_throws Juango.NotSupportedError count(filter(cities; Symbol("point__$lk") => lk == "dwithin" ? (houston.point, 1) : houston.point))
        end
        "isvalid" in feats.gis_operators || @test_throws Juango.NotSupportedError count(filter(states; poly__isvalid = true))
        @test_throws Juango.NotSupportedError aggregate(cities, Extent(:point))
        @test_throws Juango.NotSupportedError aggregate(cities, GeoUnion(:point))
        @test_throws Juango.NotSupportedError collect(filter(cities; point__intersects = Raster(Dict("srid" => 4326, "width" => 1, "height" => 1,
                                                       "origin" => [0, 0], "scale" => [1, -1], "bands" => [Dict("data" => [1])]))))

        # GISFunctionsTests where MySQL has the function
        @test JSON.parse(dgf_get(annotate(cities; json = AsGeoJSON(:point)), "Pueblo").json) ==
              JSON.parse("""{"type":"Point","coordinates":[-104.609252,38.255001]}""")
        @test JSON.parse(dgf_get(annotate(cities; json = AsGeoJSON(:point; precision = 2)), "Pueblo").json)["coordinates"] == [-104.61, 38.26]
        @test dgf_get(annotate(cities; wkt = AsWKT(:point)), "Pueblo").wkt == "POINT(-104.609252 38.255001)"
        @test parse_wkb(dgf_get(annotate(cities; wkb = AsWKB(:point)), "Pueblo").wkb) == Point(-104.609252, 38.255001)
        # test_centroid, test_envelope, test_point_on_surface (MariaDB)
        for c in annotate(states; centroid = Centroid(:poly), env = Envelope(:poly))
            @test c.centroid isa Point && c.centroid.srid == 4326 && isapprox(c.centroid, centroid(c.poly); atol = 1e-6)
            @test c.env isa Polygon && c.env == envelope(c.poly)
        end
        if has_function(feats, "PointOnSurface")
            for c in annotate(countries; pos = PointOnSurface(:mpoly))
                @test c.pos isa Point && contains(c.mpoly, c.pos)
            end
        end
        # test_difference, test_intersection, test_sym_difference, test_union (Juango's own set operations check them)
        geom = Point(5, 23)
        for c in annotate(countries; diff = Difference(:mpoly, geom), inter = Intersection(:mpoly, geom), sym = SymDifference(:mpoly, geom),
                          uni = GeoUnion(:mpoly, geom))
            @test equals(c.diff, difference(c.mpoly, geom)) && equals(c.sym, sym_difference(c.mpoly, geom))
            @test isempty(c.inter) || equals(c.inter, intersection(c.mpoly, geom))
            @test equals(c.uni, union(c.mpoly, geom))
        end
        # (a geometry in another SRID: transformed in Julia to the field's)
        tx_wm = transform(texas.mpoly, 3857)
        @test equals(dgf_get(annotate(countries; i = Intersection(:mpoly, tx_wm)), "Texas").i, texas.mpoly) ||
              isapprox(area(dgf_get(annotate(countries; i = Intersection(:mpoly, tx_wm)), "Texas").i), area(texas.mpoly); rtol = 1e-6)
        # test_num_geom, test_num_points (lines only on MySQL: supports_num_points_poly is false)
        for c in annotate(countries; n = NumGeometries(:mpoly))
            @test c.n == num_geom(c.mpoly)
        end
        @test all(c.n === nothing for c in annotate(cities; n = NumGeometries(:point)))      # (MySQL counts only collections' members)
        @test dgf_get(annotate(objects(DgfTrack); n = NumPoints(:line)), "Line1").n == 2
        @test dgf_get(annotate(cities; t = GeometryType(:point)), "Pueblo").t == "POINT"
        # test_distance: a geodetic field's distance in metres on the sphere; a projected field's in its units
        d = dgf_get(annotate(cities; d = Distance(:point, houston.point)), "Dallas").d
        @test d isa D && isapprox(d.km, 362.0; rtol = 0.01)
        @test [c.name for c in order_by(annotate(cities; d = Distance(:point, houston.point)), "d")][1:3] == ["Houston", "San Antonio", "Dallas"]
        create(DgfCountryWebMercator; name = "Texas", mpoly = transform(texas.mpoly, 3857))
        wm = dgf_get(annotate(objects(DgfCountryWebMercator); a = Area(:mpoly), d = Distance(:mpoly, transform(Point(0, 0), 3857))), "Texas")
        @test wm.a isa A && isapprox(wm.a.sq_m, area(transform(texas.mpoly, 3857)); rtol = 1e-6) && wm.d isa D && wm.d.m > 0
        # test_area / test_length on a geodetic field: not supported (Django's NotSupportedError)
        @test_throws Juango.NotSupportedError collect(annotate(countries; a = Area(:mpoly)))
        @test_throws Juango.NotSupportedError collect(annotate(objects(DgfTrack); l = GeoLength(:line)))
        # the functions MySQL lacks
        for fn in (AsKML(:point), AsGML(:point), AsSVG(:point), Transform(:point, 3857), Azimuth(:point, :point), MakeValid(:point),
                   MemSize(:point), Perimeter(:point), Reverse(Centroid(:point)), Scale(:point, 2, 2), Translate(:point, 1, 1))
            @test_throws Juango.NotSupportedError collect(annotate(cities; x = fn))
        end
        # FromWKT / FromWKB
        @test dgf_get(annotate(cities; g = FromWKT("POINT(1 2)"; srid = 4326)), "Pueblo").g == Point(1, 2)
    end
  end
end
end
