# JuangoGIS's precompile workload: geometry values and the plain-Julia operations a project's first
# request or script uses (WKT, WKB, GeoJSON, KML, measures, set operations, validity, form input),
# compiled into JuangoGIS's image. (GIS fields need PostGIS, so nothing here touches a database.)
function gis_precompile_workload()
    p = Point(174.7762, -41.2865)
    sq = Polygon([(0.0, 0.0), (10.0, 0.0), (10.0, 10.0), (0.0, 10.0)])
    other = Polygon([(5.0, 5.0), (15.0, 5.0), (15.0, 15.0), (5.0, 15.0)])
    line = LineString([(0.0, 0.0), (1.0, 1.5), (3.0, 2.0)])
    mp = MultiPolygon([sq, other])
    for g in (p, sq, line, mp, MultiPoint([(1.0, 2.0), (3.0, 4.0)]), MultiLineString([[(0.0, 0.0), (1.0, 1.0)], [(2.0, 2.0), (3.0, 3.0)]]))
        parse_wkt(wkt(g)); parse_wkt(ewkt(g)); parse_wkb(hexwkb(g)); parse_wkb(hexewkb(g))
        from_geojson(geojson(g)); from_geojson(JSON.json(geojson(g)))
        kml(g); extent(g); num_points(g); geom_type(g)
    end
    area(sq); geom_length(line); centroid(sq); envelope(mp); convex_hull(mp)
    distance(p, sq); intersects(sq, other); contains(sq, Point(1.0, 1.0)); within(Point(1.0, 1.0), sq)
    intersection(sq, other); union(sq, other); difference(sq, other); buffer(p, 1.0)
    is_valid(sq); valid_reason(sq); simplify(line, 0.1)
    D(km = 1.5) < D(mi = 1); A(sq_km = 2).sq_m
    f = PointField()
    parse_geometry_input(f, "POINT(1 2)"); parse_geometry_input(f, """{"type": "Point", "coordinates": [1, 2]}""")
    geometry_widget("location", "id_location", f, p)
    Juango.render(OSMWidget(), "location", p; attrs = Dict{String,Any}("id" => "id_location", "geom_type" => "POINT"))
    r = Raster(Dict("srid" => 4326, "width" => 4, "height" => 4, "datatype" => 1, "bands" => [Dict("data" => 0:15, "nodata_value" => 0)]))
    band_data(r.bands[1]); band_data!(r.bands[1], [1, 2]; shape = (2, 1)); band_statistics(r.bands[1]); from_pgraster(hexpgraster(r))
    nothing
end

@setup_workload begin
    @compile_workload begin
        gis_precompile_workload()
    end
end
