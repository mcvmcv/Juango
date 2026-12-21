# Local geometry operations (#308): Django's GEOSGeometry properties (as functions here) and predicates (area, length, centroid,
# envelope, convex_hull, boundary, distance, intersects, contains, within, disjoint, simplify, interpolate, project)
# through GEOS (#598), after gis_tests geos_tests test_geos.py (test_polygons' area and centroid, test_distance,
# test_length, test_interpolate, test_project and the centroids of geometries.json). No database needed.
# Set operations and buffers (#308): test_intersection, test_union, test_unary_union, test_difference, test_symdifference,
# test_buffer and test_buffer_with_style, with geometries.json's topology and buffer geometries; then lines, points,
# holes and touching shapes; test_relate_pattern and test_covers, and test_prepared's predicates with relate's
# DE-9IM matrix. Where GEOS's answer differs from what the plain-Julia version gave (#598), GEOS's is expected.
# Validity and the rest (#308): test_valid_reason, test_make_valid, test_closed, test_line_merge, test_normalize, and
# geometries.json's valid, num_geom and num_coords for multipolygons and ring for lines and polygons.
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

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
    @test isempty(centroid(GeometryCollection(JuangoGIS.Geometry[])))
    @test geom_dims(sq) == 2 && geom_dims(Point(1, 2)) == 0 && geom_dims(LineString([(0, 0), (1, 1)])) == 1 && geom_dims(GeometryCollection(JuangoGIS.Geometry[])) == -1
    @test geom_type(sq) == "POLYGON" && num_points(sq) == 5
    @test sq.srid == 4326 && sq.rings == sq.rings                                                    # (fields are still fields)
end

@testset "django gis_tests geos_tests: envelope, convex_hull, boundary, simplify (#308)" begin
    @test envelope(Polygon([(0, 0), (4, 1), (2, 5)])) == Polygon([(0, 0), (4, 0), (4, 5), (0, 5)])
    # (GEOS's: a flat box is a polygon whose ring goes there and back)
    @test envelope(Point(1, 2)) == Point(1, 2) && envelope(LineString([(0, 1), (5, 1)])) == parse_wkt("POLYGON((0 1, 5 1, 5 1, 0 1, 0 1))")
    @test convex_hull(MultiPoint([(0, 0), (2, 0), (1, 1), (1, 3), (2, 2), (0, 2)])) == Polygon([(0, 0), (0, 2), (1, 3), (2, 2), (2, 0)])
    @test convex_hull(MultiPoint([(0, 0), (1, 1), (2, 2)])) == LineString([(0, 0), (2, 2)]) && convex_hull(Point(3, 4)) == Point(3, 4)
    @test boundary(LineString([(0, 0), (1, 1), (2, 0)])) == MultiPoint([(0, 0), (2, 0)])
    @test isempty(boundary(LineString([(0, 0), (1, 1), (2, 0), (0, 0)])))                          # (a closed line has none)
    @test boundary(Polygon([(0, 0), (0, 1), (1, 1), (1, 0)])) == LineString([(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)])
    @test boundary(MultiLineString([[(0, 0), (1, 1)], [(1, 1), (2, 0)]])) == MultiPoint([(0, 0), (2, 0)])   # (the mod-2 rule)
    zig = LineString([(0, 0), (1, 0.1), (2, -0.1), (3, 0.05), (4, 0), (4, 5)])
    @test simplify(zig, 0.2) == LineString([(0, 0), (4, 0), (4, 5)]) && simplify(zig, 0.01) == zig
    @test simplify(Point(1, 2, 3), 1) == Point(1, 2, 3)
    wobbly = Polygon([(0, 0), (5, 0.01), (10, 0), (10, 10), (0, 10)])
    @test simplify(wobbly, 0.1) == Polygon([(0, 0), (10, 0), (10, 10), (0, 10)])
    # (Douglas-Peucker collapses a small polygon; the topology-preserving one keeps a ring)
    @test isempty(simplify(Polygon([(0, 0), (1, 0), (1, 1), (0, 1)]), 100))
    @test length(simplify(Polygon([(0, 0), (1, 0), (1, 1), (0, 1)]), 100; preserve_topology = true).rings[1]) == 4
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
    @test distance(Point(0, 0), LineString(JuangoGIS.Coord[], 4326)) == Inf                      # (GEOS's, to an empty geometry)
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
    @test interpolate(ls, -1) == Point(9, 0) && interpolate_normalized(ls, 0.25) == Point(2.5, 0)       # (GEOS's: negative from the end)
    @test project(ls, Point(7, 3)) == 7.0 && project(ls, Point(-4, 1)) == 0.0 && project_normalized(ls, Point(5, 9)) == 0.5
    ml = MultiLineString([[(0, 0), (0, 10)], [(10, 0), (10, 10)]])
    @test interpolate(ml, 15) == Point(10, 5) && project(ml, Point(11, 5)) == 15.0
    # the SRID is kept
    @test centroid(Polygon([(0, 0), (0, 2), (2, 2)]; srid = 32140)).srid == 32140 && interpolate(LineString([(0, 0), (1, 0)]; srid = 3857), 0.5).srid == 3857
end

@testset "predicates: concave polygons, metre coordinates, measured EWKT (#399, #400, #405)" begin
    # (#399) a U-shaped polygon contains and is within itself (its centroid is in the notch)
    u = parse_wkt("POLYGON((0 0,3 0,3 3,2 3,2 1,1 1,1 3,0 3,0 0))")
    @test contains(u, u) && within(u, u)
    # (#400) in metres, at UTM's magnitudes: a point computed on a diagonal edge is on it, to GEOS's rounding
    a, b = (500000.123, 4649776.224), (500777.701, 4650333.909)
    m = ((a[1] + b[1]) / 2, (a[2] + b[2]) / 2)
    @test distance(Point(m...; srid = 32610), LineString([a, b]; srid = 32610)) < 1e-9 && distance(Point(m[1] + 0.01, m[2]; srid = 32610), LineString([a, b]; srid = 32610)) > 1e-3
    # (#405) PostGIS's EWKT for measured geometries (ST_AsEWKT): POINTM, LINESTRINGM
    p = parse_wkt("SRID=3857;POINTM(1 2 3)")
    @test p.srid == 3857 && p.x == 1 && p.m == 3 && p.z === nothing
    l = parse_wkt("LINESTRINGM(0 0 1,1 1 2)")
    @test l.m == [1.0, 2.0]
end

@testset "django gis_tests geos_tests: set operations (#308)" begin
    for (k, op, sym) in (("intersect_geoms", intersection, &), ("union_geoms", union, |), ("diff_geoms", difference, -), ("sdiff_geoms", sym_difference, xor))
        for (t, r) in zip(DGOPS["topology_geoms"], DGOPS[k])
            a, b, want = parse_wkt(t["wkt_a"]), parse_wkt(t["wkt_b"]), parse_wkt(r["wkt"])
            # test_intersection also: they intersect; operators &, |, - and xor (Django's ^)
            k == "intersect_geoms" && @test intersects(a, b)
            @test equals(want, op(a, b)) && equals(want, sym(a, b))
            k == "union_geoms" && @test equals(want, unary_union(GeometryCollection([a, b])))      # test_unary_union
        end
    end
    # equals is the same points, not the same values
    sq = parse_wkt("POLYGON((0 0,1 0,1 1,0 1,0 0))")
    @test equals(parse_wkt("POLYGON((1 0,1 1,0 1,0 0,1 0))"), sq) && !(parse_wkt("POLYGON((1 0,1 1,0 1,0 0,1 0))") == sq)
    @test !equals(parse_wkt("POLYGON((0 0,1 0,1 1.000001,0 1,0 0))"), sq) && !equals(LineString([(0, 0), (1, 0)]), sq)
    @test equals(LineString([(0, 0), (1, 1), (2, 2)]), LineString([(2, 2), (0, 0)])) && equals(MultiPoint([(1, 1), (0, 0)]), MultiPoint([(0, 0), (1, 1)]))
    @test equals(Polygon(Vector{Tuple{Float64,Float64}}[]), LineString(Tuple{Float64,Float64}[]))      # (empty is empty)
end

@testset "set operations: lines, points, holes, touching (#308)" begin
    P = parse_wkt
    sq, right, corner = P("POLYGON((0 0,1 0,1 1,0 1,0 0))"), P("POLYGON((1 0,2 0,2 1,1 1,1 0))"), P("POLYGON((1 1,2 1,2 2,1 2,1 1))")
    # touching along an edge or at a corner: GEOS's lower-dimensional results
    @test equals(sq & right, P("LINESTRING(1 0,1 1)")) && equals(sq | right, P("POLYGON((0 0,2 0,2 1,0 1,0 0))"))
    @test equals(sq - right, sq) && equals(xor(sq, right), P("POLYGON((0 0,2 0,2 1,0 1,0 0))"))
    @test (sq & corner) == Point(1, 1) && (sq | corner) isa MultiPolygon && length((sq | corner).geoms) == 2
    # disjoint: an empty result of the inputs' kind (GEOS's)
    r = sq & P("POLYGON((5 5,6 5,6 6,5 5))")
    @test r isa Polygon && isempty(r)
    @test isempty(xor(sq, P("POLYGON((1 0,1 1,0 1,0 0,1 0))")))
    # lines against polygons and lines
    l = P("LINESTRING(-1 0.5,2 0.5)")
    @test equals(l & sq, P("LINESTRING(0 0.5,1 0.5)")) && equals(l - sq, P("MULTILINESTRING((-1 0.5,0 0.5),(1 0.5,2 0.5))"))
    @test equals(sq - l, sq)
    u = l | sq
    @test u isa GeometryCollection && equals(u, P("GEOMETRYCOLLECTION(POLYGON((0 0,1 0,1 1,0 1,0 0)),LINESTRING(-1 0.5,0 0.5),LINESTRING(1 0.5,2 0.5))"))
    @test (P("LINESTRING(0 0,2 2)") & P("LINESTRING(0 2,2 0)")) == Point(1, 1)
    @test equals(P("LINESTRING(0 0,2 2)") | P("LINESTRING(0 2,2 0)"), P("MULTILINESTRING((0 0,1 1),(1 1,2 2),(0 2,1 1),(1 1,2 0))"))
    @test equals(P("LINESTRING(0 0,2 0)") & P("LINESTRING(1 0,3 0)"), P("LINESTRING(1 0,2 0)"))
    @test equals(P("LINESTRING(0 0,2 0)") | P("LINESTRING(1 0,3 0)"), P("LINESTRING(0 0,3 0)"))
    @test (P("LINESTRING(0 0,1 0)") & P("LINESTRING(1 0,1 1)")) == Point(1, 0)
    # points: a polygon's boundary is in it
    @test equals(P("MULTIPOINT(0 0,5 5,0.5 0.5)") & sq, P("MULTIPOINT(0 0,0.5 0.5)")) && (P("MULTIPOINT(0 0,5 5)") - sq) == Point(5, 5)
    @test equals(Point(0.5, 0.5) | sq, sq) && equals(Point(0.5, 0) | sq, sq) && equals(Point(0.5, 0) | Point(3, 3), P("MULTIPOINT(0.5 0,3 3)"))
    # holes and islands
    h = P("POLYGON((0 0,10 0,10 10,0 10,0 0),(2 2,2 8,8 8,8 2,2 2))")
    @test equals(h | P("POLYGON((2 2,8 2,8 8,2 8,2 2))"), P("POLYGON((0 0,10 0,10 10,0 10,0 0))"))
    @test equals(h & P("POLYGON((1 1,9 1,9 9,1 9,1 1))"), P("POLYGON((1 1,9 1,9 9,1 9,1 1),(2 2,2 8,8 8,8 2,2 2))"))
    @test equals(h | P("POLYGON((4 4,6 4,6 6,4 6,4 4))"), P("MULTIPOLYGON(((0 0,10 0,10 10,0 10,0 0),(2 2,2 8,8 8,8 2,2 2)),((4 4,6 4,6 6,4 6,4 4)))"))
    cut = P("POLYGON((0 0,10 0,10 10,0 10,0 0))") - P("POLYGON((4 -1,6 -1,6 11,4 11,4 -1))")
    @test cut isa MultiPolygon && equals(cut, P("MULTIPOLYGON(((0 0,4 0,4 10,0 10,0 0)),((6 0,10 0,10 10,6 10,6 0)))"))
    @test isapprox(area(cut), 80.0) && cut.srid == 4326
    # a collection's overlapping members merge
    @test equals(unary_union(P("MULTIPOLYGON(((0 0,2 0,2 2,0 2,0 0)),((1 1,3 1,3 3,1 3,1 1)))")), P("POLYGON((0 0,2 0,2 1,3 1,3 3,1 3,1 2,0 2,0 0))"))
    # the SRID is the first geometry's
    @test intersection(Polygon([(0, 0), (2, 0), (2, 2), (0, 0)]; srid = 32140), Polygon([(1, 0), (3, 0), (3, 2), (1, 0)]; srid = 32140)).srid == 32140
end

@testset "django gis_tests geos_tests: test_buffer, test_buffer_with_style (#308)" begin
    # GEOS's points, in GEOS's order
    for bg in vcat(DGOPS["buffer_geoms"], DGOPS["buffer_with_style_geoms"])
        g, want = parse_wkt(bg["wkt"]), parse_wkt(bg["buffer_wkt"])
        kw = Dict(Symbol(k) => bg[k] for k in ("quadsegs", "end_cap_style", "join_style", "mitre_limit") if haskey(bg, k))
        buf = haskey(bg, "end_cap_style") ? buffer_with_style(g, bg["width"]; kw...) : buffer(g, bg["width"]; kw...)
        @test num_points(buf) == num_points(want) && length(buf.rings) == length(want.rings)
        @test isempty(want) || all(isapprox(p[1], q[1]; atol = 1e-9) && isapprox(p[2], q[2]; atol = 1e-9) for (p, q) in zip(coords(want)[1], coords(buf)[1]))
    end
    # can't use a floating-point for the number of quadsegs, the end cap style or the join style
    g = parse_wkt(DGOPS["buffer_geoms"][1]["wkt"])
    @test_throws TypeError buffer(g, 5.0; quadsegs = 1.1)
    @test_throws TypeError buffer_with_style(g, 5.0; quadsegs = 1.1)
    @test_throws TypeError buffer_with_style(g, 5.0; end_cap_style = 1.2)
    @test_throws TypeError buffer_with_style(g, 5.0; join_style = 1.3)
    # nor a style that isn't one
    @test_throws "end_cap_style must be 1 (round), 2 (flat) or 3 (square), not 55" buffer_with_style(g, 5.0; end_cap_style = 55)
    @test_throws "join_style must be 1 (round), 2 (mitre) or 3 (bevel), not 66" buffer_with_style(g, 5.0; join_style = 66)
end

@testset "buffers: shrinking, holes, curves that cross themselves (#308)" begin
    P = parse_wkt
    sq = P("POLYGON((0 0,10 0,10 10,0 10,0 0))")
    @test equals(buffer(sq, -2), P("POLYGON((2 2,8 2,8 8,2 8,2 2))"))
    @test buffer(sq, -6) isa Polygon && isempty(buffer(sq, -6))                 # eroded away
    @test isempty(buffer(P("LINESTRING(0 0,1 0)"), -1)) && isempty(buffer(Point(0, 0), -1))
    @test equals(buffer(sq, 0), sq) && isempty(buffer(Point(1, 1), 0))
    # a square end cap on a point; a line's square caps
    @test equals(buffer_with_style(Point(0, 0), 1; end_cap_style = 3), P("POLYGON((-1 -1,1 -1,1 1,-1 1,-1 -1))"))
    @test equals(buffer_with_style(P("LINESTRING(0 0,10 0)"), 2; end_cap_style = 3), P("POLYGON((-2 -2,12 -2,12 2,-2 2,-2 -2))"))
    # a bevel join; a mitre cut at the limit
    @test equals(buffer_with_style(P("LINESTRING(0 0,10 0,10 10)"), 1; end_cap_style = 2, join_style = 3),
                 P("POLYGON((0 1,9 1,9 10,11 10,11 0,10 -1,0 -1,0 1))"))
    tip(lim) = maximum(first, coords(buffer_with_style(P("LINESTRING(0 0,10 0,0 1)"), 1; end_cap_style = 2, join_style = 2, mitre_limit = lim))[1])
    @test tip(2.0) < 12.5 && tip(100.0) > 25
    # holes: the buffer's hole shrinks (a hole narrower than twice the width fills)
    h = P("POLYGON((0 0,10 0,10 10,0 10,0 0),(2 2,2 8,8 8,8 2,2 2))")
    b = buffer(h, 1)
    @test b isa Polygon && length(b.rings) == 2 && isapprox(area(b), 144 - 4 + π - 16; rtol = 1e-2)
    @test length(buffer(h, 4).rings) == 1
    @test isapprox(area(buffer(h, -1)), 64 - (64 - 4 + π); rtol = 0.05)
    # a curve that would cross itself: the union of each segment's band and each corner
    u = buffer(P("LINESTRING(0 0,10 0,10 1,0 1)"), 2)
    @test u isa Polygon
    for (x, y, inside) in ((5, 0.5, true), (5, -1.9, true), (5, -2.1, false), (-1.9, 0.5, true), (12.1, 0.5, false), (11.9, 0.5, true))
        @test contains(u, Point(x, y)) == inside
    end
end

@testset "django gis_tests geos_tests: test_relate_pattern, test_covers, test_prepared's predicates (#308)" begin
    @test_throws "Invalid intersection matrix pattern." relate_pattern(Point(0, 0), Point(0, 0), "invalid pattern, yo")
    for rg in DGOPS["relate_geoms"]
        a, b = parse_wkt(rg["wkt_a"]), parse_wkt(rg["wkt_b"])
        @test relate_pattern(a, b, rg["pattern"]) == rg["result"]
        @test relate(a, b) == rg["pattern"]
    end
    poly = Polygon([(0, 0), (0, 10), (10, 10), (10, 0), (0, 0)])
    @test covers(poly, Point(5, 5)) && !covers(poly, Point(100, 100)) && covers(poly, Point(0, 5)) && !contains(poly, Point(0, 5))
    mpoly = parse_wkt("MULTIPOLYGON(((0 0,0 5,5 5,5 0,0 0)),((5 5,5 10,10 10,10 5,5 5)))")
    for (p, c, i, cv) in ((Point(5, 5), false, true, true), (Point(7.5, 7.5), true, true, true), (Point(2.5, 7.5), false, false, false))
        @test contains(mpoly, p) == c && intersects(mpoly, p) == i && covers(mpoly, p) == cv
    end
    @test crosses(mpoly, parse_wkt("LINESTRING(1 1, 15 15)")) && disjoint(mpoly, Point(-5, -5))
    @test overlaps(mpoly, Polygon([(-1, -1), (1, 1), (1, 0), (-1, -1)]))
    @test touches(mpoly, Polygon([(-5, 0), (-5, 5), (0, 5), (-5, 0)]))
    @test within(mpoly, Polygon([(-1, -1), (-1, 11), (11, 11), (11, -1), (-1, -1)]))
end

@testset "relate: the DE-9IM matrix (#308)" begin
    P = parse_wkt
    sq = P("POLYGON((0 0,2 0,2 2,0 2,0 0))")
    @test relate(sq, P("POLYGON((1 1,3 1,3 3,1 3,1 1))")) == "212101212"         # overlapping
    @test relate(sq, P("POLYGON((2 0,4 0,4 2,2 2,2 0))")) == "FF2F11212"         # sharing an edge
    @test relate(sq, P("POLYGON((2 2,4 2,4 4,2 4,2 2))")) == "FF2F01212"         # at a corner
    @test relate(sq, P("POLYGON((2 0,0 0,0 2,2 2,2 0))")) == "2FFF1FFF2"         # the same
    @test relate(sq, P("POLYGON((0.5 0.5,1.5 0.5,1.5 1.5,0.5 1.5,0.5 0.5))")) == "212FF1FF2"   # containing
    @test relate(Point(1, 1), sq) == "0FFFFF212" && relate(Point(0, 1), sq) == "F0FFFF212"
    @test relate(P("LINESTRING(-1 1,3 1)"), sq) == "101FF0212"
    @test relate(P("LINESTRING(0 0,2 2)"), P("LINESTRING(0 2,2 0)")) == "0F1FF0102"
    @test relate_pattern(sq, Point(1, 1), "T*****FF*") && relate_pattern(sq, Point(1, 1), "t*****ff*") && !relate_pattern(sq, Point(5, 5), "T********")
    # the predicates
    @test touches(sq, P("POLYGON((2 0,4 0,4 2,2 2,2 0))")) && !touches(sq, P("POLYGON((1 1,3 1,3 3,1 3,1 1))")) && !touches(Point(0, 0), Point(0, 0))
    @test crosses(P("LINESTRING(-1 1,3 1)"), sq) && crosses(P("LINESTRING(0 0,2 2)"), P("LINESTRING(0 2,2 0)")) && !crosses(P("LINESTRING(0.5 1,1.5 1)"), sq)
    @test overlaps(sq, P("POLYGON((1 1,3 1,3 3,1 3,1 1))")) && !overlaps(sq, P("POLYGON((2 0,4 0,4 2,2 2,2 0))")) && !overlaps(sq, Point(1, 1))
    @test overlaps(P("LINESTRING(0 0,2 0)"), P("LINESTRING(1 0,3 0)")) && !overlaps(P("LINESTRING(0 0,2 0)"), P("LINESTRING(0 0,3 0)"))
    @test covers(sq, P("LINESTRING(0 0,2 0)")) && !contains(sq, P("LINESTRING(0 0,2 0)")) && covered_by(P("LINESTRING(0 0,2 0)"), sq)
    @test !covers(sq, Polygon(Vector{Tuple{Float64,Float64}}[]))
end

@testset "django gis_tests geos_tests: valid, valid_reason, make_valid, closed, merged, normalize (#308)" begin
    P = parse_wkt
    # test_valid_reason
    g = P("POINT(0 0)")
    @test is_valid(g) && valid_reason(g) == "Valid Geometry"
    g = P("LINESTRING(0 0, 0 0)")
    @test !is_valid(g) && valid_reason(g) isa String && startswith(valid_reason(g), "Too few points in geometry component")
    # test_make_valid
    poly = P("POLYGON((0 0, 0 23, 23 0, 23 23, 0 0))")
    @test is_valid(poly) === false
    vp = make_valid(poly)
    @test is_valid(vp) === true && vp != poly
    vp2 = make_valid(vp)
    @test is_valid(vp2) === true && vp == vp2
    # test_closed
    @test !is_closed(LineString([(0, 0), (1, 1)])) && is_closed(LineString([(0, 0), (1, 1), (0, 0)]))
    # test_line_merge
    @test line_merge(P("LINESTRING(1 1, 1 1, 3 3)")) == P("LINESTRING(1 1, 3 3)")
    @test line_merge(P("MULTILINESTRING((1 1, 3 3), (3 3, 4 2))")) == P("LINESTRING (1 1, 3 3, 4 2)")
    # test_normalize
    mp = MultiPoint([Point(0, 0), Point(2, 2), Point(1, 1)])
    @test normalize_geom(mp) == MultiPoint([Point(2, 2), Point(1, 1), Point(0, 0)]) && mp != normalize_geom(mp)
    # test_multipolygons: valid, num_geom, num_coords; test_linestring, test_polygons: not rings; test_multipoints: valid points
    for m in DGOPS["multipolygons"]
        mpoly = P(m["wkt"])
        @test is_valid(mpoly) == m["valid"]
        if m["valid"]
            @test num_geom(mpoly) == m["num_geom"] && num_coords(mpoly) == m["n_p"] && all(is_valid, mpoly.geoms)
        end
    end
    for l in DGOPS["linestrings"]
        @test is_ring(P(l["wkt"])) === false && is_valid(P(l["wkt"]))
    end
    for p in DGOPS["polygons"]
        @test is_ring(P(p["wkt"])) === false && is_valid(P(p["wkt"]))
    end
    for m in DGOPS["multipoints"], pt in P(m["wkt"]).geoms
        @test is_valid(pt)
    end
    # (Juango's own) GEOS's reasons, with where
    @test valid_reason(poly) == "Self-intersection[11.5 11.5]"
    @test valid_reason(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (20 20, 21 20, 21 21, 20 20))")) == "Hole lies outside shell[20 20]"
    @test valid_reason(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (2 2, 8 2, 8 8, 2 8, 2 2), (3 3, 4 3, 4 4, 3 3))")) == "Holes are nested[3 3]"
    @test startswith(valid_reason(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (5 0, 10 5, 5 10, 0 5, 5 0))")), "Interior is disconnected")
    @test startswith(valid_reason(P("POLYGON((0 0, 10 0, 5 5, 10 10, 0 10, 5 5, 0 0))")), "Ring Self-intersection")
    @test valid_reason(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (0 0, 5 2, 5 5, 0 0))")) == "Valid Geometry"     # (a hole touching the shell once)
    @test startswith(valid_reason(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (5 5, 15 5, 15 6, 5 5))")), "Self-intersection")
    @test valid_reason(P("MULTIPOLYGON(((0 0, 10 0, 10 10, 0 10, 0 0)), ((2 2, 3 2, 3 3, 2 2)))")) == "Nested shells[2 2]"
    @test is_valid(P("MULTIPOLYGON(((0 0, 10 0, 10 10, 0 10, 0 0), (1 1, 9 1, 9 9, 1 9, 1 1)), ((2 2, 3 2, 3 3, 2 2)))"))   # (a shell in a hole)
    @test startswith(valid_reason(P("MULTIPOLYGON(((0 0, 10 0, 10 10, 0 10, 0 0)), ((5 5, 15 5, 15 15, 5 15, 5 5)))")), "Self-intersection")
    @test valid_reason(Point(NaN, NaN; srid = 0)) == "Valid Geometry" && valid_reason(Point(Inf, 1.0; srid = 0)) == "Invalid Coordinate[inf 1]"
    # make_valid: the bow tie's two triangles, a hole outside its shell as a second polygon, a line of one point
    @test vp isa MultiPolygon && length(vp.geoms) == 2 && isapprox(area(vp), 264.5) && equals(vp, P("MULTIPOLYGON(((0 0, 0 23, 11.5 11.5, 0 0)), ((11.5 11.5, 23 0, 23 23, 11.5 11.5)))"))
    mv = make_valid(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (20 20, 21 20, 21 21, 20 20))"))
    @test mv isa MultiPolygon && is_valid(mv) && isapprox(area(mv), 100.5)
    @test make_valid(P("LINESTRING(3 4, 3 4)")) == Point(3, 4)
    @test make_valid(P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0))")) == P("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0))")
    # simple, ring
    @test is_simple(P("LINESTRING(0 0, 10 10)")) && !is_simple(P("LINESTRING(0 0, 10 10, 10 0, 0 10)")) && !is_simple(P("LINESTRING(0 0, 10 0, 5 0)"))
    @test is_ring(P("LINESTRING(0 0, 1 0, 1 1, 0 0)")) && !is_ring(P("LINESTRING(0 0, 1 0, 0 1, 1 1, 0 0)"))
    @test !is_simple(P("MULTIPOINT(1 1, 1 1)")) && is_simple(P("MULTIPOINT(1 1, 2 2)"))
    @test is_simple(P("MULTILINESTRING((0 0, 1 1), (1 1, 2 0))")) && !is_simple(P("MULTILINESTRING((0 0, 2 2), (0 2, 2 0))"))
    @test is_closed(P("MULTILINESTRING((0 0, 1 1, 0 0), (2 2, 3 3, 2 2))")) && !is_closed(P("POINT(1 1)")) && num_geom(P("POINT(1 1)")) == 1
    # line_merge: a loop, lines that don't join, the ends of a line in the other direction
    @test line_merge(P("MULTILINESTRING((0 0, 1 0), (1 0, 1 1), (1 1, 0 0))")) == P("LINESTRING(0 0, 1 0, 1 1, 0 0)")
    @test line_merge(P("MULTILINESTRING((0 0, 1 0), (5 5, 6 6))")) == P("MULTILINESTRING((0 0, 1 0), (5 5, 6 6))")
    @test line_merge(P("MULTILINESTRING((0 0, 1 0), (2 0, 1 0))")) == P("LINESTRING(0 0, 1 0, 2 0)")
    @test isempty(line_merge(P("POINT(1 1)")))
    # normalize: a line from its smaller end; a polygon's shell clockwise from its smallest point
    @test normalize_geom(P("LINESTRING(3 3, 1 1)")) == P("LINESTRING(1 1, 3 3)")
    @test normalize_geom(P("POLYGON((10 0, 10 10, 0 10, 0 0, 10 0))")) == P("POLYGON((0 0, 0 10, 10 10, 10 0, 0 0))")
    # point_on_surface: on (in) the geometry
    for w in ("POLYGON((0 0, 10 0, 10 10, 0 10, 0 0), (2 2, 8 2, 8 8, 2 8, 2 2))", "POLYGON((0 0, 10 0, 10 10, 9 10, 9 1, 1 1, 1 10, 0 10, 0 0))",
              "MULTIPOLYGON(((0 0, 1 0, 1 1, 0 1, 0 0)), ((5 5, 9 5, 9 9, 5 9, 5 5)))")
        g = P(w)
        @test contains(g, point_on_surface(g))
    end
    @test point_on_surface(P("LINESTRING(0 0, 5 0, 10 0)")) == Point(5, 0) && point_on_surface(P("MULTIPOINT(0 0, 4 0, 10 0)")) == Point(4, 0)
end
