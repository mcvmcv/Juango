# JuangoGIS

GeoDjango for [Juango](../../README.md): geometry and raster fields on PostGIS, spatial lookups and
database functions, distances and areas, GeoJSON, WKT, WKB and KML, shapefiles and other layers with
`LayerMapping` and `ogrinspect`, spatial reference systems and GeoIP2. It's a package of its own so
projects without maps don't load it.

```julia
# Project.toml: JuangoGIS = {url = "https://github.com/mcvmcv/Juango", subdir = "lib/JuangoGIS"} under [sources]
using Juango, JuangoGIS
configure!(INSTALLED_APPS = [..., "juangogis"])   # the KML templates and `manage.jl ogrinspect` (django.contrib.gis)
```

Geometry and raster fields work without the app installed. JuangoGIS adds its field kinds to Juango
through Juango's field-kind hooks (`register_field_kind!`, `kind_to_db`, `kind_column_type`, ...: see
Juango's `src/db/fieldkinds.jl`), the way a package of your own can add a field type.

## Using it


```julia
using Juango, JuangoGIS

@model struct City
    name     = CharField(max_length = 100)
    location = PointField()                       # SRID 4326; also LineString/Polygon/Multi*/GeometryField
end
@model struct Region
    area = PolygonField()                         # geography = true for a geography column
end

near = Point(174.78, -41.29)                      # (longitude, latitude)
filter(City; location__within = region.area)      # also intersects, contains, covers, disjoint, touches, ...
filter(City; location__distance_lte = (near, D(km = 50)))          # D(m=...), D(mi=...)
filter(City; location__dwithin = (near, D(km = 350)))              # a bare number here is degrees, as Django's
order_by(annotate(objects(City); d = Distance(:location, near)), "d")   # a D: c.d.km, c.d.m
annotate(objects(Region); a = Area(:area))                          # an A: r.a.sq_km; also GeoLength, AsGeoJSON
geojson(objects(City); geometry = :location, properties = [:name])  # a FeatureCollection Dict
```

- **Geometry values.** `Point`, `LineString`, `Polygon`, `MultiPoint`, `MultiLineString` and `MultiPolygon` are plain Julia values. They read and write WKT/EWKT (`wkt`, `ewkt`, `parse_wkt`), GeoJSON (`geojson`, `from_geojson`) and WKB (`parse_wkb`). GDAL's views of them are there too, as Django's `OGRGeometry` gives them: `ogr_geom_type(g)` (an `OGRGeomType`: "Point25D", "PointM", ...), `ogr_wkt`, `ogr_ewkt`, `ogr_wkb`, GML 2 out (`gml`) and GML 2 or 3 in (`from_gml`), and `from_bbox`. GeoJSON from outside is refused when its CRS would make GDAL fetch or read a file (Django's `ExternalCRSBlocker`). Parsed WKT, WKB and GeoJSON may nest at most 198 GeometryCollections (Django's `max_geom_collections`; `GeometryField(max_geom_collections = 5)` sets a form's), and WKB's counts and container members are checked before anything is read, so deep or lying input is refused rather than recursed into. `SpatialReference("WGS84")` (or an EPSG code, WKT or a PROJ string) reads a coordinate system as Django's `gdal.SpatialReference`: `srs.name`, `srs.srid`, `srs.projected`, `srs.linear_units`, `srs["DATUM"]`, `srs.proj`, `to_esri(srs)`. WGS 84, WGS 72, NAD27 and NAD83 are built in; other EPSG codes come from PostGIS. `OGREnvelope` is Django's `gdal.Envelope` (`Envelope` is the database function), and `Driver` lists the formats `DataSource` reads. PostGIS does the spatial work.
- **Units.** Distances and areas for SRID 4326 and geography columns are geodetic (metres). Other SRIDs use their own units, and geometries in another SRID are transformed automatically. `Distance`, `GeoLength` and `Perimeter` give a `D`, and `Area` an `A`, as Django's measures: they compare with each other (`d < D(km = 5)`), not with bare numbers (`d.m < 5000`), and appear in JSON as metres (square metres). `dwithin` on a geodetic geometry field takes a number in degrees, as Django's, or a `D` in metres.
- **3D.** `PointField(dim = 3)` (and the other geometry fields) is a `POINTZ` column. `Point(x, y, z)`, `LineString([(x, y, z), ...])` and the rest keep their Zs through WKT (`POINT Z (1 2 3)`), WKB, GeoJSON and KML. `hasz(g)` says whether a geometry has them, and `coords` gives 3-tuples. Migrating a column between 2D and 3D adds a 0 Z, or drops it.
- **Curves.** `CircularString`, `CompoundCurve`, `CurvePolygon`, `MultiCurve` and `MultiSurface` (PostGIS's and GDAL's curved geometries) read and write WKT and WKB, with Z and M. `has_curve(g)`, `get_linear_geometry(g)` (arcs as lines, in 4° steps) and `get_curve_geometry(g)` (runs of points along a circle as arcs) work as GDAL's. Their GeoJSON is their linear version's. The planar operations (area, buffer, ...) don't take curves; linearize them first.
- **Measures (M).** `POINT M (x y m)` and `POINT ZM (x y z m)` (and the other kinds) keep their M values through WKT and WKB: `Point(x, y; m = 4)`, `LineString(points; m = [...])`, `hasm(g)`, and `equals_identical(a, b)` compares kind, structure, dimensions and coordinates exactly, as GEOS's.
- **Geometry operations in Julia** (Django's GEOS methods, without GEOS), as functions rather than Django's properties: `area(g)`, `geom_length(g)`, `centroid(g)`, `envelope(g)`, `convex_hull(g)`, `boundary(g)`, `geom_dims(g)`, `geom_type(g)`, `num_points(g)`, `wkt(g)`, `hexwkb(g)`, `geojson(g)`, and `distance(a, b)`, `intersects`, `disjoint`, `contains(a, b)`, `within`, `simplify(g, tolerance)` (Douglas-Peucker), `interpolate(line, d)` and `project(line, point)` (with `_normalized` versions). Set operations too: `intersection(a, b)` (`a & b`), `union(a, b)` (`a | b`), `difference(a, b)` (`a - b`), `sym_difference(a, b)` (`xor(a, b)`), `unary_union(g)`, and `equals(a, b)` (the same points, whatever their order: `==` compares values); results mix dimensions as GEOS's do (two squares sharing an edge intersect in a line). `buffer(g, width; quadsegs = 8)` and `buffer_with_style(g, width; end_cap_style, join_style, mitre_limit)` give GEOS's points in GEOS's order where the offset curve doesn't cross itself (a union of bands and corners where it does). Validity as GEOS judges it: `is_valid(g)`, `valid_reason(g)` ("Valid Geometry", or e.g. "Self-intersection[5 5]"), `make_valid(g)` (a bow tie becomes two triangles), and `is_simple`, `is_ring`, `is_closed`, `line_merge`, `normalize_geom`, `point_on_surface`, `num_geom`, `num_coords`. They're planar, in the geometry's own units: degrees for SRID 4326. For metres on the earth, use the database functions (`Distance`, `Area`, `Length`, or `GeoUnion`, `Intersection`, ... in queries).
- **Spatial reference systems.** `spatial_ref_sys(2276)` is PostGIS's row for an SRID (Django's `SpatialRefSys`): `name`, `geographic`, `projected`, `units` (`(0.3048006096012192, "US survey foot")`), `spheroid`, `ellipsoid`, `datum`, `wkt` and `proj4`. `geometry_columns()` lists the database's geometry columns, with their SRID, type and `coord_dimension` (Django's `GeometryColumns`).
- **Indexes and setup.** Geometry columns get a GiST index, and the `postgis` extension is created the first time a table needs it.
- **Forms and admin.** Forms accept WKT or GeoJSON. The admin shows a Leaflet map, and clicking it sets a point. The map loads Leaflet 1.9.4 from unpkg and tiles from OpenStreetMap.
- **GeoIP2** (Django's `GeoIP2`, reading MaxMind DB files in plain Julia). `g = GeoIP2()` opens the GeoLite2/GeoIP2 City or Country database (or DB-IP Lite's) in `settings.GEOIP_PATH`. Then `country(g, ip)` and `city(g, ip)` return Django's dicts, and there are `country_code`, `country_name`, `lat_lon`, `lon_lat` and `geos(g, ip)` (a `Point`). An address can be a string, a `Sockets.IPv4`/`IPv6` or a host name.
- **Shapefiles, GeoJSON, CSV, GeoPackage, KML, GML and VRT** (Django's `DataSource`, `LayerMapping` and `ogrinspect`, read in plain Julia rather than through GDAL). `DataSource("cities.shp")` reads a shapefile (with its `.dbf` attributes and `.prj` projection; a `.dbf` alone is a layer without geometries), a GeoJSON file, a CSV file (as GDAL's CSV driver: text fields, or the types a `.csvt` gives, and geometries from a `WKT` column), a GeoPackage (`.gpkg`: a layer for each feature or attributes table, its fid column, its `gpkg_spatial_ref_sys` srid), KML or KMZ (a layer for each folder of placemarks, with their Name and Description), a GML feature collection (a layer for each kind of feature, as GDAL's GML driver) or a `.vrt` (OGR's virtual format: layers over those files, with geometries from columns, WKT or WKB fields, renamed and retyped `<Field>`s, `LayerSRS` and `FID`) into layers of features: `layer = ds[1]`, `length(layer)`, `field_names(layer)`, `geom_type(layer)`, `layer.srid`, `extent(layer)`, and for each feature `feat["Name"]`, `feat.geom` and `feat.fid`. The field types are OGR's (`:OFTInteger`, `:OFTInteger64`, `:OFTReal`, `:OFTString`, `:OFTDate`, `:OFTDateTime`, `:OFTTime`). `identify_srid` finds a `.prj`'s EPSG code: from its own code, the common geographic systems and UTM zones, else by matching its projection parameters against PostGIS's `spatial_ref_sys`. Other OGR formats (MapInfo, DGN, ...) aren't read.

  ```julia
  lm = LayerMapping(County, "counties.shp",
                    Dict("name" => "Name", "state" => Dict("name" => "State"), "mpoly" => "MULTIPOLYGON");
                    source_srs = "NAD83", unique = "name")
  save!(lm; strict = true)                 # or silent = true, verbose = true, step = 1000, fid_range = 1:100
  print(ogrinspect("counties.shp", "County"; multi_geom = true))   # a model for the file
  ```

  `LayerMapping` maps model fields to layer fields, the geometry field to a geometry type, and a `ForeignKey` to a Dict of the related model's fields; it checks the mapping the way Django does (`LayerMappingError`, `InvalidString`, `InvalidDecimal`, `InvalidInteger`, `MissingForeignKey`, all `LayerMapError`s). Geometries in another SRID are transformed by PostGIS; single geometries go into a Multi field as collections; with `unique`, features with the same values update one object, adding to its geometry. `save!` runs in one transaction with each feature in a savepoint, so one bad feature doesn't stop the rest unless `strict`. `manage.jl ogrinspect cities.shp City --mapping` prints a model and its mapping. Layers and features are indexed from 1; `fid_range` also takes Python's slice as a tuple, `(3, 5)`.
- **Rasters** (Django's `GDALRaster` and `RasterField`, in memory and in plain Julia). `Raster(Dict("srid" => 4326, "width" => 5, "height" => 5, "origin" => [0, 0], "scale" => [-1, 1], "bands" => [Dict("data" => 0:24, "nodata_value" => 99)]))` builds one from Django's dict (or its JSON), with `datatype` 1 to 7 (Byte to Float64; Float32 by default). `r.width`, `r.srid`, `r.origin.x` (settable: `r.origin.y = 2`), `geotransform(r)`, `set_geotransform!(r, gt)`, `extent(r)`, `copy(r)`. A band's pixels are `band_data(r.bands[1])`, a height x width matrix, and `band_data!(band, values; offset, size, shape)` writes a block of them; `band.nodata_value` and `band_statistics(band)` as Django's. `RasterField(srid = 4326)` is a PostGIS `raster` column (the postgis_raster extension; a GiST index on its convex hull; not editable in forms unless `editable = true`). It takes a `Raster` or its dict or JSON, and PostGIS transforms one in another SRID to the field's. Every spatial lookup works with rasters on either side, as Django's: `rast__contains = point`, `geom__intersects = raster`, `rast__0__dwithin = (other, 1, 40)` with band indices for the function lookups (0-based in the path, as Django's), a raster's polygon of its pixels that aren't nodata where PostGIS takes only geometries. Juango reads no raster files (GeoTIFF is libgdal's).
- **Other databases.** GIS fields need PostgreSQL with PostGIS. On other databases they raise an error.
- **KML.** `kml(geometry)` is the geometry as KML. `render_to_kml(template, context)` and `render_to_kmz(...)` are KML responses (KMZ zips the KML as `doc.kml`). `kml_urls()` serves `kml/<app>/<model>/<field>.kml` (and `.kmz`): every row of the model as a placemark, with its `name` and `description` when it has them, rendered with `gis/kml/placemarks.kml`. `KMLSitemap([City, Country])` and `KMZSitemap(...)` are sitemaps of those URLs for each geometry field, as Django's.
