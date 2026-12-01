# Local geometry operations (#308): Django's GEOSGeometry properties (as functions here) and predicates (area, length, centroid,
# envelope, convex_hull, boundary, distance, intersects, contains, within, disjoint, simplify, interpolate, project)
# in plain Julia, after gis_tests geos_tests test_geos.py (test_polygons' area and centroid, test_distance,
# test_length, test_interpolate, test_project and the centroids of geometries.json). No database needed.
# Set operations (buffer, union, intersection, difference, relate patterns) are PostGIS's, in queries.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

const DGOPS = JSON.parse(read(joinpath(@__DIR__, "gis_fixtures", "geometries.json"), String))
dgops_close(p::Point, c; atol = 1e-9) = isapprox(p.x, c[1]; atol = atol) && isapprox(p.y, c[2]; atol = atol)

@testset "django gis_tests geos_tests: area, length, centroid (#308)" begin
    # test_polygons: area and centroid
    for p in DGOPS["polygons"]
        poly = parse_wkt(p["wkt"])
        @test isapprox(area(poly), p["area"]; rtol = 1e-9) && dgops_close(centroid(poly), p["centroid"])
    end
    # the centroids of points, multipoints, lines and multilines
    for k in ("points", "multipoints", "linestrings", "multilinestrings"), g in DGOPS[k]
        geom = parse_wkt(g["wkt"])
        @test dgops_close(centroid(geom), g["centroid"])
    end
    # test_length
    @test geom_length(Point(0, 0)) == 0.0 && isapprox(geom_length(LineString([(0, 0), (1, 1)])), 1.41421356237; atol = 1e-11)
    sq = Polygon([(0, 0), (0, 1), (1, 1), (1, 0)])
    @test geom_length(sq) == 4.0 && geom_length(MultiPolygon([sq, sq])) == 8.0 && area(sq) == 1.0 && area(MultiPolygon([sq, sq])) == 2.0
    holed = Polygon([[(0, 0), (10, 0), (10, 10), (0, 10)], [(2, 2), (4, 2), (4, 4), (2, 4)]])
    @test area(holed) == 96.0 && geom_length(holed) == 48.0
    @test dgops_close(centroid(holed), ((5 * 100 - 3 * 4) / 96, (5 * 100 - 3 * 4) / 96))    # (the hole pulls it away)
    @test area(Polygon([(0, 0), (0, 1), (1, 1), (1, 0)])) == area(Polygon([(0, 0), (1, 0), (1, 1), (0, 1)]))   # (either winding)
    # a collection's centroid is its highest dimension's
    @test dgops_close(centroid(GeometryCollection([sq, Point(100, 100), LineString([(50, 50), (60, 60)])])), (0.5, 0.5))
    @test isempty(centroid(GeometryCollection(Juango.Geometry[])))
    @test geom_dims(sq) == 2 && geom_dims(Point(1, 2)) == 0 && geom_dims(LineString([(0, 0), (1, 1)])) == 1 && geom_dims(GeometryCollection(Juango.Geometry[])) == -1
    @test geom_type(sq) == "POLYGON" && num_points(sq) == 5
    @test sq.srid == 4326 && sq.rings == sq.rings                                                    # (fields are still fields)
end

@testset "django gis_tests geos_tests: envelope, convex_hull, boundary, simplify (#308)" begin
    @test envelope(Polygon([(0, 0), (4, 1), (2, 5)])) == Polygon([(0, 0), (4, 0), (4, 5), (0, 5)])
    @test envelope(Point(1, 2)) == Point(1, 2) && envelope(LineString([(0, 1), (5, 1)])) == LineString([(0, 1), (5, 1)])
    @test convex_hull(MultiPoint([(0, 0), (2, 0), (1, 1), (1, 3), (2, 2), (0, 2)])) == Polygon([(0, 0), (2, 0), (2, 2), (1, 3), (0, 2)])
    @test convex_hull(MultiPoint([(0, 0), (1, 1), (2, 2)])) == LineString([(0, 0), (2, 2)]) && convex_hull(Point(3, 4)) == Point(3, 4)
    @test boundary(LineString([(0, 0), (1, 1), (2, 0)])) == MultiPoint([(0, 0), (2, 0)])
    @test isempty(boundary(LineString([(0, 0), (1, 1), (2, 0), (0, 0)])))                          # (a closed line has none)
    @test boundary(Polygon([(0, 0), (0, 1), (1, 1), (1, 0)])) == LineString([(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)])
    @test boundary(MultiLineString([[(0, 0), (1, 1)], [(1, 1), (2, 0)]])) == MultiPoint([(0, 0), (2, 0)])   # (the mod-2 rule)
    zig = LineString([(0, 0), (1, 0.1), (2, -0.1), (3, 0.05), (4, 0), (4, 5)])
    @test simplify(zig, 0.2) == LineString([(0, 0), (4, 0), (4, 5)]) && simplify(zig, 0.01) == zig
    @test simplify(Point(1, 2, 3), 1) == Point(1, 2)
    wobbly = Polygon([(0, 0), (5, 0.01), (10, 0), (10, 10), (0, 10)])
    @test simplify(wobbly, 0.1) == Polygon([(0, 0), (10, 0), (10, 10), (0, 10)])
    @test length(simplify(Polygon([(0, 0), (1, 0), (1, 1), (0, 1)]), 100).rings[1]) >= 4                  # (a ring stays a ring)
end

@testset "django gis_tests geos_tests: distance and predicates (#308)" begin
    # test_distance
    pnt = Point(0, 0)
    @test distance(pnt, Point(0, 0)) == 0.0 && distance(pnt, Point(0, 1)) == 1.0
    @test isapprox(distance(pnt, Point(1, 1)), 1.41421356237; atol = 1e-11)
    ls1, ls2 = LineString([(0, 0), (1, 1), (2, 2)]), LineString([(5, 2), (6, 1), (7, 0)])
    @test distance(ls1, ls2) == 3.0 && distance(ls2, ls1) == 3.0
    sq = Polygon([(0, 0), (0, 10), (10, 10), (10, 0)])
    @test distance(sq, Point(5, 5)) == 0.0 && distance(sq, Point(13, 14)) == 5.0 && distance(Point(5, 15), sq) == 5.0
    @test distance(sq, Polygon([(12, 0), (12, 10), (20, 10)])) == 2.0
    @test_throws ArgumentError distance(Point(0, 0), LineString(Juango.Coord[], 4326))
    # intersects / disjoint
    @test intersects(sq, Point(5, 5)) && intersects(sq, Point(10, 5)) && !intersects(sq, Point(11, 5)) && disjoint(sq, Point(11, 5))
    @test intersects(LineString([(-1, 5), (11, 5)]), sq) && intersects(LineString([(0, 0), (2, 2)]), LineString([(0, 2), (2, 0)]))
    @test !intersects(LineString([(0, 0), (1, 1)]), LineString([(2, 2), (3, 3.5)]))
    @test intersects(sq, Polygon([(2, 2), (2, 3), (3, 3)]))                                       # (inside: no edges meet)
    @test !intersects(Polygon([[(0, 0), (10, 0), (10, 10), (0, 10)], [(2, 2), (8, 2), (8, 8), (2, 8)]]), Point(5, 5))   # (in the hole)
    @test intersects(MultiPoint([(50, 50), (5, 5)]), sq) && intersects(GeometryCollection([Point(50, 50), sq]), Point(1, 1))
    # contains / within: a polygon contains a point inside it, not one on its edge (DE-9IM)
    @test contains(sq, Point(5, 5)) && !contains(sq, Point(10, 5)) && !contains(sq, Point(11, 5)) && within(Point(5, 5), sq)
    @test contains(sq, LineString([(1, 1), (9, 9)])) && contains(sq, LineString([(0, 0), (10, 10)]))   # (a diagonal: its middle is inside)
    @test !contains(sq, LineString([(0, 0), (10, 0)]))                                             # (all on the boundary)
    @test !contains(sq, LineString([(5, 5), (15, 5)])) && contains(sq, Polygon([(1, 1), (1, 2), (2, 2)]))
    @test contains(sq, sq) && !contains(sq, Polygon([(5, 5), (5, 15), (15, 15), (15, 5)]))
    notch = Polygon([(0, 0), (10, 0), (10, 10), (5, 5), (0, 10)])
    @test !contains(notch, LineString([(1, 9), (9, 9)]))                                           # (across the notch)
    holed = Polygon([[(0, 0), (10, 0), (10, 10), (0, 10)], [(4, 4), (6, 4), (6, 6), (4, 6)]])
    @test !contains(holed, Point(5, 5)) && !contains(holed, Polygon([(3, 3), (7, 3), (7, 7), (3, 7)]))
    @test contains(LineString([(0, 0), (10, 0)]), Point(5, 0)) && !contains(LineString([(0, 0), (10, 0)]), Point(0, 0))   # (an end is its boundary)
    @test contains(LineString([(0, 0), (10, 0)]), LineString([(2, 0), (5, 0)])) && contains(Point(1, 2), Point(1, 2))
    @test contains(MultiPolygon([sq, Polygon([(20, 20), (20, 30), (30, 30)])]), MultiPoint([(5, 5), (22, 25)]))
    @test !contains(sq, MultiPoint(Point[]))
    # test_interpolate / test_project
    ls = LineString([(0, 0), (5, 0), (10, 0)])
    @test interpolate(ls, 2.5) == Point(2.5, 0) && interpolate(ls, 7) == Point(7, 0) && interpolate(ls, 50) == Point(10, 0)
    @test interpolate(ls, -1) == Point(0, 0) && interpolate_normalized(ls, 0.25) == Point(2.5, 0)
    @test project(ls, Point(7, 3)) == 7.0 && project(ls, Point(-4, 1)) == 0.0 && project_normalized(ls, Point(5, 9)) == 0.5
    ml = MultiLineString([[(0, 0), (0, 10)], [(10, 0), (10, 10)]])
    @test interpolate(ml, 15) == Point(10, 5) && project(ml, Point(11, 5)) == 15.0
    # the SRID is kept
    @test centroid(Polygon([(0, 0), (0, 2), (2, 2)]; srid = 32140)).srid == 32140 && interpolate(LineString([(0, 0), (1, 0)]; srid = 3857), 0.5).srid == 3857
end
