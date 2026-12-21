# Django's gis_tests layermap/tests.py (LayerMapTest), gdal_tests/test_ds.py (DataSourceTest) and the ogrinspect
# tests of inspectapp/tests.py, ported (#308). The data files in gis_data/ are Django's (tests/gis_tests/data), but
# gpkg/poly_golden.gpkg, GDAL's (autotest/ogr/data/gpkg, MIT).
# julia --project=test lib/JuangoGIS/test/django_gis_layermap.jl   (LayerMapTest needs JUANGO_TEST_DATABASE=postgresql://... with PostGIS)
#
# Juango reads shapefiles, GeoJSON, CSV, VRT, GeoPackages, KML and GML in plain Julia rather than through GDAL, so:
# - layers and features are indexed from 1 (Julia's arrays); `feat.fid` is OGR's, from 0. `feat["Name"]` is the
#   value (Django's `feat["Name"].value`); `ogr_field(feat, name)` is the field's definition.
# - an index out of range is a BoundsError, an unknown name a KeyError (Django's IndexError), a bad encoding or
#   option an ArgumentError (Python's LookupError, TypeError and ValueError), a bad file a DataSourceError
#   (GDALException). `fid_range` takes Python's slice as a tuple, `(3, 5)`, or a 1-based range.
# Not translated: test03c_layer_references (no C objects to keep alive), get_geoms(geos=True)
# (one kind of geometry), test_time_field (ogrinspect of a database through OGR) and LayerMapRouterTest (one database).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")
using Dates

const LM_DATA = joinpath(@__DIR__, "gis_data")
lm_file(name, ext = "shp") = joinpath(LM_DATA, name, "$name.$ext")

# test_data.py's TestDS, for the sources Juango reads
const LM_DS_LIST = [
    (name = "test_point", path = lm_file("test_point"), nfeat = 5, nfld = 3, geom = "POINT", driver = "ESRI Shapefile",
     fields = Dict("dbl" => :OFTReal, "int" => :OFTInteger64, "str" => :OFTString), extent = (-1.35011, 0.166623, -0.524093, 0.824508), srid = 4326,
     field_values = Dict("dbl" => Any[Float64(i) for i in 1:5], "int" => Any[1:5...], "str" => Any[string(i) for i in 1:5]), fids = 0:4),
    (name = "test_poly", path = lm_file("test_poly"), nfeat = 3, nfld = 3, geom = "POLYGON", driver = "ESRI Shapefile",
     fields = Dict("float" => :OFTReal, "int" => :OFTInteger64, "str" => :OFTString), extent = (-1.01513, -0.558245, 0.161876, 0.839637), srid = 4326,
     field_values = nothing, fids = 0:2),
    (name = "has_nulls", path = lm_file("has_nulls", "geojson"), nfeat = 3, nfld = 7, geom = "POLYGON", driver = "GeoJSON",
     fields = Dict("uuid" => :OFTString, "name" => :OFTString, "num" => :OFTReal, "integer" => :OFTInteger, "datetime" => :OFTDateTime,
                   "time" => :OFTTime, "boolean" => :OFTInteger),
     extent = (-75.274200, 39.846504, -74.959717, 40.119040), srid = 4326,
     field_values = Dict("uuid" => Any["1378c26f-cbe6-44b0-929f-eb330d4991f5", "fa2ba67c-a135-4338-b924-a9622b5d869f", "4494c1f3-55ab-4256-b365-12115cb388d5"],
                         "name" => Any["Philadelphia", nothing, "north"], "num" => Any[1.001, nothing, 0.0], "integer" => Any[5, nothing, 8],
                         "boolean" => Any[true, nothing, false],
                         "datetime" => Any[DateTime(1994, 8, 14, 11, 32, 14, 123), nothing, DateTime(2018, 11, 29, 3, 2, 52)],
                         "time" => Any[Time(11, 32, 14, 123), nothing, Time(3, 2, 52)]), fids = 0:2),
    # VRT over a CSV: every field a string, Point25D from the columns, no projection
    (name = "test_vrt", path = lm_file("test_vrt", "vrt"), nfeat = 3, nfld = 3, geom = "POINT", driver = "OGR_VRT",
     fields = Dict("POINT_X" => :OFTString, "POINT_Y" => :OFTString, "NUM" => :OFTString), extent = (1.0, 2.0, 100.0, 523.5), srid = nothing,
     field_values = Dict("POINT_X" => Any["1.0", "5.0", "100.0"], "POINT_Y" => Any["2.0", "23.0", "523.5"], "NUM" => Any["5", "17", "23"]), fids = 1:3),
]

@testset "django gis_tests gdal_tests: DataSourceTest" begin
    # test01_valid_shp, test_ds_input_pathlib
    for src in LM_DS_LIST
        ds = DataSource(src.path)
        @test length(ds) == 1 && ds.name == src.path && ds.driver == src.driver
        @test_throws BoundsError ds[length(ds) + 1]
        @test_throws KeyError ds["invalid"]
    end
    # test02_invalid_shp
    @test_throws DataSourceError DataSource(joinpath(LM_DATA, "foo", "foo.shp"))
    @test_throws DataSourceError DataSource(@__FILE__)                  # (not a format Juango reads)
    # test03a_layers
    for src in LM_DS_LIST, layer in DataSource(src.path)
        @test layer.name == src.name && string(layer) == src.name && length(layer) == src.nfeat
        @test length(layer.fields) == src.nfld && length(field_names(layer)) == src.nfld
        e = extent(layer)
        @test all(isapprox(e[i], src.extent[i]; atol = 1e-5) for i in 1:4)
        @test all(f -> haskey(src.fields, f), field_names(layer))
        @test_throws BoundsError layer[0]
        @test_throws BoundsError layer[50000]
        if src.field_values !== nothing
            for (fld, vals) in src.field_values
                @test isequal(get_fields(layer, fld), vals)
            end
            for (i, fid) in enumerate(src.fids)
                feat = layer[i]
                @test feat.fid == fid
                for (fld, vals) in src.field_values
                    @test isequal(feat[fld], vals[i])
                end
                @test_throws BoundsError feat[length(feat) + 1]
                @test_throws KeyError feat["invalid"]
            end
        end
    end
    # test03b_layer_slice
    src = LM_DS_LIST[1]
    lyr = DataSource(src.path)[1]
    for fld in field_names(lyr)
        @test [f[fld] for f in lyr[2:3]] == src.field_values[fld][2:3]
    end
    @test string(lyr[1]["str"]) == "1" && length(lyr) == src.nfeat && geom_type(lyr) == "POINT"
    # test04_features
    for src in LM_DS_LIST, layer in DataSource(src.path), feat in layer
        @test length(collect(feat)) == src.nfld && geom_type(feat) == src.geom
        @test all(ogr_field(feat, k).type === t for (k, t) in src.fields)
        @test feat.fields[1].name isa String && all(p -> haskey(src.fields, first(p)), collect(feat))
    end
    # test05_geometries
    for src in LM_DS_LIST, layer in DataSource(src.path)
        geoms = get_geoms(layer)
        @test length(geoms) == length(layer)
        for (feat, g) in zip(layer, geoms)
            @test feat.geom == g && geom_type(g) == src.geom && g.srid == something(src.srid, 0)
        end
        @test layer.srid == src.srid
        src.driver == "ESRI Shapefile" && @test occursin(r"^GEOGCS\[\"(GCS_)?WGS[ _](19)?84", layer.srs_wkt)
    end
    # test06_spatial_filter
    lyr = DataSource(lm_file("cities"))[1]
    @test lyr.spatial_filter === nothing
    @test_throws ArgumentError set_spatial_filter!(lyr, "foo")
    @test_throws ArgumentError set_spatial_filter!(lyr, collect(0:4))
    set_spatial_filter!(lyr, (-105.609252, 37.255001, -103.609252, 39.255001))
    @test lyr.spatial_filter == Polygon([(-105.609252, 37.255001), (-103.609252, 37.255001), (-103.609252, 39.255001), (-105.609252, 39.255001)])
    feats = collect(lyr)
    @test length(feats) == 1 && feats[1]["Name"] == "Pueblo"
    g = parse_wkt("POLYGON((-96.363151 28.763374,-94.363151 28.763374,-94.363151 30.763374,-96.363151 30.763374,-96.363151 28.763374))")
    set_spatial_filter!(lyr, g)
    @test lyr.spatial_filter == g
    feats = collect(lyr)
    @test length(feats) == 1 && feats[1]["Name"] == "Houston"
    set_spatial_filter!(lyr, nothing)
    @test length(lyr) == 3
    # test07_integer_overflow: a Real field without decimals, read as a 64-bit integer
    @test DataSource(joinpath(LM_DATA, "texas.dbf"))[1][1]["ALAND10"] == 676586997978
    @test geom_type(DataSource(joinpath(LM_DATA, "texas.dbf"))[1]) == "NONE"
    # test_nonexistent_field
    @test_throws DataSourceError get_fields(DataSource(src.path)[1], "nonexistent")
    @test (try get_fields(DataSource(src.path)[1], "nonexistent") catch e; e.msg end) == "invalid field name: nonexistent"
    # test_datetime_with_milliseconds
    feat = DataSource(lm_file("has_nulls", "geojson"))[1][1]
    @test millisecond(feat["datetime"]) == 123 && millisecond(feat["time"]) == 123
    # (Juango's own) a shapefile's other parts: a 2.5D line layer whose records' lengths are wrong (read at the .shx's offsets),
    # a polygon layer with several rings per feature, a utf-8 name, an empty geometry, encodings
    gas = DataSource(joinpath(LM_DATA, "gas_lines", "gas_leitung.shp"); encoding = "latin-1")[1]
    @test length(gas) == 213 && gas.geom_type == "LINESTRING" && gas.hasz && hasz(gas[1].geom) && field_types(gas) == [:OFTReal, :OFTReal, :OFTInteger64]
    co = DataSource(lm_file("counties"))[1]
    @test length(co) == 24 && co.srid === nothing && co.srs_wkt === nothing && sum(num_points(f.geom) for f in co if f["Name"] == "Honolulu") == 449
    @test DataSource(lm_file("ch-city"))[1][1]["Name"] == "Zürich"
    @test DataSource(lm_file("ch-city"); encoding = "latin-1")[1][1]["Name"] == "ZÃ¼rich"
    @test DataSource(joinpath(LM_DATA, "invalid", "emptypoints.shp"))[1][1].geom === nothing
    @test_throws ArgumentError DataSource(lm_file("cities"); encoding = "foobar")
    # srids from .prj files: a code in the WKT, else PROJ's identification (#598)
    @test identify_srid("""GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433],AUTHORITY["EPSG","4326"]]""") == 4326
    @test identify_srid("""GEOGCS["GCS_North_American_1983",DATUM["D_North_American_1983",SPHEROID["GRS_1980",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["Degree",0.017453292519943295]]""") == 4269
    @test identify_srid("""PROJCS["WGS_1984_UTM_Zone_59S",GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137,298.257223563]],PRIMEM["Greenwich",0],UNIT["Degree",0.017453292519943295]],PROJECTION["Transverse_Mercator"],PARAMETER["latitude_of_origin",0],PARAMETER["central_meridian",171],PARAMETER["scale_factor",0.9996],PARAMETER["false_easting",500000],PARAMETER["false_northing",10000000],UNIT["Meter",1]]""") == 32759
    @test identify_srid("""PROJCS["NZGD_2000_New_Zealand_Transverse_Mercator",GEOGCS["GCS_NZGD_2000",DATUM["D_NZGD_2000",SPHEROID["GRS_1980",6378137.0,298.257222101]],PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]],PROJECTION["Transverse_Mercator"],PARAMETER["False_Easting",1600000.0],PARAMETER["False_Northing",10000000.0],PARAMETER["Central_Meridian",173.0],PARAMETER["Scale_Factor",0.9996],PARAMETER["Latitude_Of_Origin",0.0],UNIT["Meter",1.0]]""") == 2193
    @test identify_srid("""GEOGCS["Unknown",DATUM["D_Unknown",SPHEROID["Unknown",6378137,298]],PRIMEM["Greenwich",0],UNIT["Degree",0.0174]]""") === nothing
    # (#397) rings by orientation: clockwise outer, counterclockwise holes; a square touching another at a corner is a polygon
    # of its own, not a hole (its first vertex is on the other's boundary)
    A = JuangoGIS.Coord[(0.0, 0.0), (0.0, 1.0), (1.0, 1.0), (1.0, 0.0), (0.0, 0.0)]          # clockwise
    B = JuangoGIS.Coord[(0.0, 0.0), (-1.0, 0.0), (-1.0, -1.0), (0.0, -1.0), (0.0, 0.0)]      # clockwise, touching A at (0, 0)
    H = JuangoGIS.Coord[(0.25, 0.25), (0.75, 0.25), (0.75, 0.75), (0.25, 0.75), (0.25, 0.25)]  # counterclockwise, in A
    g = JuangoGIS.shp_polygons([A, B], nothing, 0)
    @test g isa MultiPolygon && length(g.geoms) == 2
    g = JuangoGIS.shp_polygons([A, H, B], nothing, 0)
    @test g isa MultiPolygon && length(g.geoms) == 2 && length(g.geoms[1].rings) == 2
    # (#404) a datum's whole name (HARN isn't NAD83), and UTM zones that exist
    @test identify_srid("""GEOGCS["GCS_North_American_1983_HARN",DATUM["D_North_American_1983_HARN",SPHEROID["GRS_1980",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["Degree",0.017453292519943295]]""") == 4152
    @test identify_srid("""PROJCS["NAD_1983_UTM_Zone_59N",GEOGCS["GCS_North_American_1983",DATUM["D_North_American_1983",SPHEROID["GRS_1980",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["Degree",0.017453292519943295]],PROJECTION["Transverse_Mercator"],UNIT["Meter",1]]""") != 26959
    @test identify_srid("""PROJCS["WGS_1984_UTM_Zone_99N",GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137,298.257223563]],PRIMEM["Greenwich",0],UNIT["Degree",0.017453292519943295]],PROJECTION["Transverse_Mercator"],UNIT["Meter",1]]""") != 32699
    # test_vrt's gtype: Point25D, the z from the NUM column
    vrt = DataSource(lm_file("test_vrt", "vrt"))[1]
    @test vrt.geom_type == "POINT" && vrt.hasz && vrt[3].geom == Point(100.0, 523.5, 23.0; srid = 0)
    # (Juango's own) CSV directly, with a .csvt's types and a WKT column; a VRT with <Field>s, LayerSRS, FID and WKT geometries
    mktempdir() do dir
        write(joinpath(dir, "places.csv"), "id,name,pop,WKT\n7,Ann,12.5,POINT (1 2)\n9,\"Bo, B\",,\"LINESTRING (0 0, 1 1)\"\n")
        csv = DataSource(joinpath(dir, "places.csv"))
        l = csv[1]
        @test csv.driver == "CSV" && l.name == "places" && field_types(l) == [:OFTString, :OFTString, :OFTString, :OFTString]
        @test [f.fid for f in l] == [1, 2] && l[2]["name"] == "Bo, B" && l[2]["pop"] == "" && l.geom_type == "UNKNOWN"
        @test l[1].geom == Point(1, 2; srid = 0) && geom_type(l[2].geom) == "LINESTRING"
        write(joinpath(dir, "places.csvt"), "Integer,String,Real,WKT\n")
        l = DataSource(joinpath(dir, "places.csv"))[1]
        @test field_types(l) == [:OFTInteger, :OFTString, :OFTReal, :OFTString] && l[1]["id"] == 7 && l[1]["pop"] == 12.5 && l[2]["pop"] === nothing
        for f in readdir(joinpath(LM_DATA, "test_point")); cp(joinpath(LM_DATA, "test_point", f), joinpath(dir, f)); end
        write(joinpath(dir, "v.vrt"), """<OGRVRTDataSource>
          <OGRVRTLayer name="towns">
            <SrcDataSource relativeToVRT="1">places.csv</SrcDataSource>
            <SrcLayer>places</SrcLayer>
            <LayerSRS>EPSG:4326</LayerSRS>
            <FID>id</FID>
            <GeometryType>wkbUnknown</GeometryType>
            <GeometryField encoding="WKT" field="WKT"/>
            <Field name="label" src="name"/>
            <Field name="people" src="pop" type="Integer"/>
          </OGRVRTLayer>
          <OGRVRTLayer name="pts">
            <SrcDataSource>$(joinpath(dir, "test_point.shp"))</SrcDataSource>
          </OGRVRTLayer>
        </OGRVRTDataSource>""")
        v = DataSource(joinpath(dir, "v.vrt"))
        t = v["towns"]
        @test length(v) == 2 && field_names(t) == ["label", "people"] && field_types(t) == [:OFTString, :OFTInteger]
        @test [f.fid for f in t] == [7, 9] && t[1]["people"] == 12 && t[1].geom == Point(1, 2; srid = 4326) && t.srid == 4326
        pts = v[2]
        @test pts.name == "pts" && length(pts) == 5 && pts.srid == 4326 && pts.geom_type == "POINT" && pts[1]["str"] == "1"
        write(joinpath(dir, "bad.vrt"), """<OGRVRTDataSource><OGRVRTLayer name="x"><SrcDataSource>nowhere.csv</SrcDataSource></OGRVRTLayer></OGRVRTDataSource>""")
        @test_throws DataSourceError DataSource(joinpath(dir, "bad.vrt"))
        write(joinpath(dir, "bad2.vrt"), """<OGRVRTDataSource><OGRVRTLayer name="x"><SrcDataSource relativeToVRT="1">places.csv</SrcDataSource><Field name="a" src="nope"/></OGRVRTLayer></OGRVRTDataSource>""")
        @test_throws DataSourceError DataSource(joinpath(dir, "bad2.vrt"))
        # (#403) a source outside the VRT's directory, and a VRT that leads back to itself, are refused
        write(joinpath(dir, "out.vrt"), """<OGRVRTDataSource><OGRVRTLayer name="x"><SrcDataSource>$(joinpath(LM_DATA, "test_point", "test_point.shp"))</SrcDataSource></OGRVRTLayer></OGRVRTDataSource>""")
        @test_throws "outside the VRT's directory" DataSource(joinpath(dir, "out.vrt"))
        write(joinpath(dir, "up.vrt"), """<OGRVRTDataSource><OGRVRTLayer name="x"><SrcDataSource relativeToVRT="1">../places.csv</SrcDataSource></OGRVRTLayer></OGRVRTDataSource>""")
        @test_throws "outside the VRT's directory" DataSource(joinpath(dir, "up.vrt"))
        write(joinpath(dir, "a.vrt"), """<OGRVRTDataSource><OGRVRTLayer name="x"><SrcDataSource relativeToVRT="1">b.vrt</SrcDataSource></OGRVRTLayer></OGRVRTDataSource>""")
        write(joinpath(dir, "b.vrt"), """<OGRVRTDataSource><OGRVRTLayer name="x"><SrcDataSource relativeToVRT="1">a.vrt</SrcDataSource></OGRVRTLayer></OGRVRTDataSource>""")
        @test_throws "a cycle" DataSource(joinpath(dir, "a.vrt"))
    end
    # (Juango's own) GeoPackages: GDAL's poly_golden.gpkg (its poly.shp, in EPSG:27700)
    gp = DataSource(joinpath(LM_DATA, "gpkg", "poly_golden.gpkg"))
    poly = gp[1]
    @test gp.driver == "GPKG" && length(gp) == 1 && poly.name == "poly" && gp["poly"] === poly && poly.geom_type == "POLYGON" && !poly.hasz
    @test poly.srid == 27700 && startswith(poly.srs_wkt, "PROJCS[\"OSGB36 / British National Grid\"") && length(poly) == 10 && [f.fid for f in poly] == 1:10
    @test field_names(poly) == ["AREA", "EAS_ID", "PRFEDEA"] && field_types(poly) == [:OFTReal, :OFTInteger64, :OFTString] && poly.fields[3].width == 16
    @test get_fields(poly, "EAS_ID") == [168, 179, 171, 173, 172, 169, 166, 158, 165, 170] && poly[9]["AREA"] == -596610.313 && poly[1]["PRFEDEA"] == "35043411"
    @test extent(poly[1].geom) == (479647.0, 4764856.5, 480389.6875, 4765610.5) && poly[1].geom.srid == 27700
    @test all(isapprox.(extent(poly), (478315.53125, 4762880.5, 481645.3125, 4765610.5)))
    # a GeoPackage written here: header flags (big-endian header, no envelope; an xy envelope), a 3D point, NULL geometries,
    # BOOLEAN/INT/DATE/DATETIME/BLOB columns, an attributes table, a table without an srs
    mktempdir() do dir
        path = joinpath(dir, "t.gpkg")
        db = Juango.SQLite.DB(path)
        ex(sql, ps = ()) = Juango.DBInterface.execute(db, sql, collect(Any, ps))
        ex("CREATE TABLE gpkg_spatial_ref_sys (srs_name TEXT, srs_id INTEGER PRIMARY KEY, organization TEXT, organization_coordsys_id INTEGER, definition TEXT, description TEXT)")
        ex("INSERT INTO gpkg_spatial_ref_sys VALUES ('WGS 84', 4326, 'EPSG', 4326, 'GEOGCS[\"WGS 84\"]', NULL), ('u', 0, 'NONE', 0, 'undefined', NULL)")
        ex("CREATE TABLE gpkg_contents (table_name TEXT PRIMARY KEY, data_type TEXT, identifier TEXT, srs_id INTEGER)")
        ex("CREATE TABLE gpkg_geometry_columns (table_name TEXT, column_name TEXT, geometry_type_name TEXT, srs_id INTEGER, z TINYINT, m TINYINT)")
        ex("INSERT INTO gpkg_contents VALUES ('sites', 'features', 'sites', 4326), ('notes', 'attributes', 'notes', NULL), ('lines', 'features', 'lines', 0)")
        ex("INSERT INTO gpkg_geometry_columns VALUES ('sites', 'shape', 'POINT', 4326, 1, 0), ('lines', 'geom', 'GEOMETRY', 0, 0, 0)")
        ex("CREATE TABLE sites (id INTEGER PRIMARY KEY AUTOINCREMENT, shape POINT, ok BOOLEAN, n INT, day DATE, at DATETIME, raw BLOB, label TEXT)")
        pz = UInt8[0x01; reinterpret(UInt8, [htol(UInt32(1001))]); reinterpret(UInt8, htol.([1.5, 2.5, 3.5]))]
        bighdr = UInt8[0x47, 0x50, 0x00, 0x00, reinterpret(UInt8, [hton(Int32(4326))])...]        # flags 0: big-endian header, no envelope
        ex("INSERT INTO sites VALUES (5, ?, 1, 42, '2024-02-29', '2024-02-29T10:20:30.500Z', ?, 'a')", (vcat(bighdr, pz), UInt8[1, 2, 3]))
        ex("INSERT INTO sites VALUES (8, NULL, 0, NULL, NULL, NULL, NULL, NULL)")
        ex("CREATE TABLE notes (fid INTEGER PRIMARY KEY, body TEXT)")
        ex("INSERT INTO notes VALUES (1, 'hello')")
        ex("CREATE TABLE lines (fid INTEGER PRIMARY KEY, geom GEOMETRY)")
        ls = UInt8[0x01; reinterpret(UInt8, [htol(UInt32(2)), htol(UInt32(2))]); reinterpret(UInt8, htol.([0.0, 0.0, 3.0, 4.0]))]
        envhdr = UInt8[0x47, 0x50, 0x00, 0x03, reinterpret(UInt8, [htol(Int32(0))])..., reinterpret(UInt8, htol.([0.0, 3.0, 0.0, 4.0]))...]   # LE, xy envelope
        ex("INSERT INTO lines VALUES (1, ?)", (vcat(envhdr, ls),))
        Juango.DBInterface.close!(db)
        g = DataSource(path)
        @test [l.name for l in g] == ["sites", "notes", "lines"]
        s = g["sites"]
        @test s.geom_type == "POINT" && s.hasz && s.srid == 4326 && field_names(s) == ["ok", "n", "day", "at", "raw", "label"]
        @test field_types(s) == [:OFTInteger, :OFTInteger, :OFTDate, :OFTDateTime, :OFTBinary, :OFTString]
        @test [f.fid for f in s] == [5, 8] && s[1].geom == Point(1.5, 2.5, 3.5; srid = 4326) && s[2].geom === nothing
        @test s[1]["ok"] === true && s[2]["ok"] === false && s[1]["n"] == 42 && s[1]["day"] == Date(2024, 2, 29)
        @test s[1]["at"] == DateTime(2024, 2, 29, 10, 20, 30, 500) && s[1]["raw"] == UInt8[1, 2, 3] && s[2]["label"] === nothing
        n = g["notes"]
        @test n.geom_type == "NONE" && n.srid === nothing && n[1]["body"] == "hello" && n[1].geom === nothing
        l = g["lines"]
        @test l.geom_type == "UNKNOWN" && l.srid === nothing && l[1].geom == LineString([(0.0, 0.0), (3.0, 4.0)]; srid = 0)
        write(joinpath(dir, "plain.gpkg"), "not a database")
        @test_throws DataSourceError DataSource(joinpath(dir, "plain.gpkg"))
    end
    # (Juango's own) KML and KMZ: a layer for each folder of placemarks, Name and Description, Juango's own kml() read back
    mktempdir() do dir
        poly = Polygon([[(0, 0), (4, 0), (4, 4), (0, 4)], [(1, 1), (2, 1), (2, 2), (1, 2)]])
        doc = """<?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>Trip</name>
          <Placemark><name>Start</name><description><![CDATA[<b>here</b> & now]]></description>
            <Point><coordinates>174.77,-41.28,10</coordinates></Point></Placemark>
          <Folder><name>Routes</name>
            <Placemark><name>Road</name><LineString><coordinates>
              0,0 1,1
              2,0
            </coordinates></LineString></Placemark>
            <Placemark><name>Ferry</name><MultiGeometry><LineString><coordinates>0,0 1,1</coordinates></LineString><LineString><coordinates>2,2 3,3</coordinates></LineString></MultiGeometry></Placemark>
          </Folder>
          <Folder><name>Areas</name>
            <Placemark><name>Park</name>$(kml(poly))</Placemark>
            <Placemark><name>Nothing here</name></Placemark>
            <Placemark><MultiGeometry><Point><coordinates>1,2</coordinates></Point><Polygon><outerBoundaryIs><LinearRing><coordinates>0,0 1,0 1,1 0,0</coordinates></LinearRing></outerBoundaryIs></Polygon></MultiGeometry></Placemark>
          </Folder>
        </Document></kml>"""
        write(joinpath(dir, "trip.kml"), doc)
        for path in (joinpath(dir, "trip.kml"), (p = joinpath(dir, "trip.kmz"); write(p, JuangoGIS.compress_kml(doc)); p))
            k = DataSource(path)
            @test k.driver == "KML" && [l.name for l in k] == ["Trip", "Routes", "Areas"]
            @test all(l -> field_names(l) == ["Name", "Description"] && field_types(l) == [:OFTString, :OFTString] && l.srid == 4326, k)
            t = k["Trip"]
            @test t.geom_type == "POINT" && t.hasz && t[1].fid == 0 && t[1]["Name"] == "Start" && t[1]["Description"] == "<b>here</b> & now"
            @test t[1].geom == Point(174.77, -41.28, 10.0)
            r = k["Routes"]
            @test r.geom_type == "UNKNOWN" && !r.hasz && [f.fid for f in r] == [0, 1] && r[1]["Description"] == ""
            @test r[1].geom == LineString([(0, 0), (1, 1), (2, 0)]) && r[2].geom == MultiLineString([[(0, 0), (1, 1)], [(2, 2), (3, 3)]])
            a = k["Areas"]                                          # (kml() writes 2D points with a 0 height: Z = 0)
            @test hasz(a[1].geom) && JuangoGIS.drop_z(a[1].geom) == poly && a[2].geom === nothing && a[3]["Name"] == "" && geom_type(a[3].geom) == "GEOMETRYCOLLECTION"
        end
        write(joinpath(dir, "bad.kml"), "<gpx></gpx>")
        @test_throws DataSourceError DataSource(joinpath(dir, "bad.kml"))
        write(joinpath(dir, "bad.kmz"), "not a zip")
        @test_throws DataSourceError DataSource(joinpath(dir, "bad.kmz"))
        # (#398) MultiGeometry nested past MAX_GEOM_COLLECTIONS is refused (not a stack overflow)
        deep = "<Point><coordinates>1,2</coordinates></Point>"
        for _ in 1:300; deep = "<MultiGeometry>" * deep * "</MultiGeometry>"; end
        write(joinpath(dir, "deep.kml"), "<kml><Document><Placemark>$deep</Placemark></Document></kml>")
        @test_throws DataSourceError DataSource(joinpath(dir, "deep.kml"))
        # (#396) a .dbf whose header asks for 4 billion records of no bytes
        hdr = zeros(UInt8, 32); hdr[1] = 0x03; hdr[5:8] .= 0xff; hdr[9] = 33
        write(joinpath(dir, "bomb.dbf"), vcat(hdr, UInt8[0x0d]))
        @test_throws DataSourceError DataSource(joinpath(dir, "bomb.dbf"))
    end
    # (Juango's own) GML feature collections: GDAL's GML 2 output (ogr:FeatureCollection) and WFS 2's members
    mktempdir() do dir
        write(joinpath(dir, "places.gml"), """<?xml version="1.0" encoding="utf-8" ?>
        <ogr:FeatureCollection xmlns:ogr="http://ogr.maptools.org/" xmlns:gml="http://www.opengis.net/gml">
          <gml:featureMember><ogr:places fid="places.0"><ogr:geometryProperty><gml:Point srsName="EPSG:4326"><gml:coordinates>174.77,-41.28</gml:coordinates></gml:Point></ogr:geometryProperty>
            <ogr:name>Wellington</ogr:name><ogr:pop>215400</ogr:pop><ogr:area>290.0</ogr:area></ogr:places></gml:featureMember>
          <gml:featureMember><ogr:places fid="places.1"><ogr:geometryProperty><gml:Point srsName="EPSG:4326"><gml:coordinates>172.64,-43.53</gml:coordinates></gml:Point></ogr:geometryProperty>
            <ogr:name>Christchurch</ogr:name><ogr:pop></ogr:pop><ogr:area>1426.1</ogr:area></ogr:places></gml:featureMember>
          <gml:featureMember><ogr:roads fid="roads.7"><ogr:geometryProperty><gml:LineString><gml:coordinates>0,0 1,1</gml:coordinates></gml:LineString></ogr:geometryProperty>
            <ogr:ref>SH1</ogr:ref></ogr:roads></gml:featureMember>
        </ogr:FeatureCollection>""")
        g = DataSource(joinpath(dir, "places.gml"))
        @test g.driver == "GML" && [l.name for l in g] == ["places", "roads"]
        p = g["places"]
        @test field_names(p) == ["name", "pop", "area"] && field_types(p) == [:OFTString, :OFTInteger, :OFTReal] && p.srid == 4326
        @test [f.fid for f in p] == [0, 1] && p[1]["pop"] == 215400 && p[2]["pop"] === nothing && p[1].geom == Point(174.77, -41.28)
        r = g["roads"]
        @test r.geom_type == "LINESTRING" && r[1].fid == 7 && r[1]["ref"] == "SH1" && r.srid === nothing
        write(joinpath(dir, "wfs.gml"), """<wfs:FeatureCollection xmlns:wfs="http://www.opengis.net/wfs/2.0" xmlns:gml="http://www.opengis.net/gml/3.2">
          <wfs:member><app:site gml:id="s.12"><app:shape><gml:Polygon srsName="urn:ogc:def:crs:EPSG::2193"><gml:exterior><gml:LinearRing><gml:posList>0 0 10 0 10 10 0 0</gml:posList></gml:LinearRing></gml:exterior></gml:Polygon></app:shape>
            <app:label>A</app:label></app:site></wfs:member></wfs:FeatureCollection>""")
        w = DataSource(joinpath(dir, "wfs.gml"))[1]
        @test w.name == "site" && w[1].fid == 12 && w.srid == 2193 && w[1].geom.srid == 2193 && w[1]["label"] == "A" && geom_type(w[1].geom) == "POLYGON"
        write(joinpath(dir, "bad.gml"), "<nothing/>")
        @test_throws DataSourceError DataSource(joinpath(dir, "bad.gml"))
    end
end

@testset "django gis_tests inspectapp: OGRInspectTest" begin
    old_apps = settings.INSTALLED_APPS
    configure!(INSTALLED_APPS = vcat(old_apps, ["juangogis"]))   # (its KML templates and ogrinspect)
    try
        expected(model, fields) = join(["# This is an auto-generated Juango model module created by ogrinspect.", "using Juango", "using JuangoGIS", "",
                                        "@model struct $model", ["    " * f for f in fields]..., "end"], "\n")
        # test_poly
        @test ogrinspect(lm_file("test_poly"), "MyModel") ==
              expected("MyModel", ["float = FloatField()", "int = BigIntegerField()", "str = CharField(max_length = 80)", "geom = PolygonField()"])
        # test_poly_multi (the 2.5D gas lines: their srid only where PostGIS can match the .prj, as GDAL's database does;
        # checked in LayerMapTest, once PostGIS is set up)
        @test occursin("geom = MultiPolygonField()", ogrinspect(lm_file("test_poly"), "MyModel"; multi_geom = true))
        @test occursin(r"geom = MultiLineStringField\(srid = (31253|-1)\)", ogrinspect(joinpath(LM_DATA, "gas_lines", "gas_leitung.shp"), "MyModel"; multi_geom = true))
        # test_date_field
        @test ogrinspect(lm_file("cities"), "City") ==
              expected("City", ["name = CharField(max_length = 80)", "population = BigIntegerField()", "density = FloatField()",
                                "created = DateField()", "geom = PointField()"])
        # (Juango's own) the options: decimal, null, blank, srid, name_field, imports; no .prj (srid = -1)
        m = ogrinspect(lm_file("cities"), "City"; decimal = ["Density"], null = true, blank = ["Name"], srid = 4269, name_field = "Name", imports = false)
        @test startswith(m, "@model struct City\n")
        @test occursin("    name = CharField(max_length = 80, null = true, blank = true)\n", m)
        @test occursin("    density = DecimalField(max_digits = 24, decimal_places = 15, null = true)\n", m)
        @test occursin("    geom = PointField(srid = 4269, null = true)\nend\n\nBase.show(io::IO, x::City) = print(io, x.name)", m)
        @test occursin("geom = PolygonField(srid = -1)", ogrinspect(lm_file("counties"), "County"))
        @test JuangoGIS.ogr_model_field_name("end") == "end_field" && JuangoGIS.ogr_model_field_name("Area_") == "area_field" &&
              JuangoGIS.ogr_model_field_name("2nd name") == "f_2nd_name"
        # test_management_command, test_mapping_option
        function command_output(args)
            f = tempname()
            open(io -> redirect_stdout(() -> Juango.execute_from_command_line(args), io), f, "w")
            read(f, String)
        end
        @test occursin("@model struct City\n", command_output(["ogrinspect", lm_file("cities"), "City"]))
        out = command_output(["ogrinspect", lm_file("cities"), "--mapping", "City"])
        @test occursin("""    geom = PointField()
            end


            # Auto-generated LayerMapping mapping for the City model
            city_mapping = Dict(
                "name" => "Name",
                "population" => "Population",
                "density" => "Density",
                "created" => "Created",
                "geom" => "POINT",
            )
            """, out)
        @test ogrinspect_mapping(lm_file("counties"); multi_geom = true) == ["name" => "Name", "state" => "State", "geom" => "MULTIPOLYGON"]
    finally
        configure!(INSTALLED_APPS = old_apps)
    end
end

if IS_POSTGRES
@model struct LmState
    name = CharField(max_length = 25)
end
@model struct LmCounty
    name = CharField(max_length = 25)
    state = ForeignKey(LmState)
    mpoly = MultiPolygonField(srid = 4269, null = true)      # MultiPolygon in NAD83
end
@model struct LmCountyFeat
    name = CharField(max_length = 25)
    poly = PolygonField(srid = 4269)
end
@model struct LmCity
    name = CharField(max_length = 25)
    name_txt = TextField(default = "")
    name_short = CharField(max_length = 5)
    population = IntegerField()
    density = DecimalField(max_digits = 7, decimal_places = 1)
    dt = DateField()
    point = PointField()
end
@model struct LmInterstate
    name = CharField(max_length = 25)
    length = DecimalField(max_digits = 6, decimal_places = 2)
    path = LineStringField()
end
# the same as LmCity, for model inheritance (multi-table)
@model struct LmCityBase
    name = CharField(max_length = 25)
    population = IntegerField()
    density = DecimalField(max_digits = 7, decimal_places = 1)
    point = PointField()
end
@model struct LmICity1 <: LmCityBase
    dt = DateField()
end
@model struct LmICity2 <: LmICity1
    dt_time = DateTimeField(auto_now = true)
end
@model struct LmInvalid
    point = PointField()
end
@model struct LmHasNulls
    uuid = UUIDField(primary_key = true, editable = false)
    geom = PolygonField(srid = 4326, blank = true, null = true)
    datetime = DateTimeField(blank = true, null = true)
    integer = IntegerField(blank = true, null = true)
    num = FloatField(blank = true, null = true)
    boolean = BooleanField(blank = true, null = true)
    name = CharField(blank = true, null = true, max_length = 20)
end
@model struct LmDoesNotAllowNulls
    uuid = UUIDField(primary_key = true, editable = false)
    geom = PolygonField(srid = 4326)
    datetime = DateTimeField()
    integer = IntegerField()
    num = FloatField()
    boolean = BooleanField()
    name = CharField(max_length = 20)
end
redirect_stdout(devnull) do
    ms = [LmState, LmCounty, LmCountyFeat, LmCity, LmInterstate, LmCityBase, LmICity1, LmICity2, LmInvalid, LmHasNulls, LmDoesNotAllowNulls]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

const LM_CO_MAPPING = Dict{String,Any}("name" => "Name", "state" => Dict("name" => "State"), "mpoly" => "MULTIPOLYGON")
const LM_COFEAT_MAPPING = Dict("name" => "Name", "poly" => "POLYGON")
const LM_CITY_MAPPING = Dict("name" => "Name", "population" => "Population", "density" => "Density", "dt" => "Created", "point" => "POINT")
const LM_INTER_MAPPING = Dict("name" => "Name", "length" => "Length", "path" => "LINESTRING")
const LM_HAS_NULLS_MAPPING = Dict("geom" => "POLYGON", "uuid" => "uuid", "datetime" => "datetime", "name" => "name", "integer" => "integer",
                                  "num" => "num", "boolean" => "boolean")
const LM_NAMES = ["Bexar", "Galveston", "Harris", "Honolulu", "Pueblo"]
const LM_NUMS = [1, 2, 1, 19, 1]                                   # polygons in each
const LM_STATES = ["Texas", "Texas", "Texas", "Hawaii", "Colorado"]
lm_states!() = bulk_create([LmState(name = "Colorado"), LmState(name = "Hawaii"), LmState(name = "Texas")])
function lm_county_helper(county_feat = true)
    for (name, n, st) in zip(LM_NAMES, LM_NUMS, LM_STATES)
        c = get(LmCounty; name = name)                             # one, because of `unique`
        @test length(c.mpoly.geoms) == n
        @test get(LmState; pk = c.state_id).name == st             # the ForeignKey's mapping
        county_feat && @test count(filter(objects(LmCountyFeat); name = name)) == n
    end
end
quiet(f) = redirect_stdout(f, devnull)

@testset "django gis_tests layermap: LayerMapTest" begin
    city_shp, co_shp, inter_shp = lm_file("cities"), lm_file("counties"), lm_file("interstates")
    invalid_shp, has_nulls = joinpath(LM_DATA, "invalid", "emptypoints.shp"), lm_file("has_nulls", "geojson")
    port_block() do      # test_init
        for bad in (merge(LM_CITY_MAPPING, Dict("foobar" => "FooField")), merge(LM_CITY_MAPPING, Dict("name" => "Nombre")),
                    merge(LM_CITY_MAPPING, Dict("point" => "CURVE")))
            @test_throws LayerMapError LayerMapping(LmCity, city_shp, bad)
        end
        @test_throws ArgumentError LayerMapping(LmCity, city_shp, LM_CITY_MAPPING; encoding = "foobar")
    end
    port_block() do      # test_simple_layermap, test_data_source_str
        save!(LayerMapping(LmCity, city_shp, LM_CITY_MAPPING))
        @test count(objects(LmCity)) == 3
        for feat in DataSource(city_shp)[1]
            city = get(LmCity; name = feat["Name"])
            @test feat["Population"] == city.population
            @test Decimal(string(feat["Density"])) == city.density
            @test feat["Created"] == city.dt
            @test isapprox(feat.geom.x, city.point.x; atol = 1e-5) && isapprox(feat.geom.y, city.point.y; atol = 1e-5)
        end
        @test save!(LayerMapping(LmCity, DataSource(city_shp), LM_CITY_MAPPING)) == 3 && count(objects(LmCity)) == 6
    end
    port_block() do      # test_layermap_strict: an error stops a strict import (and rolls it back)
        @test_throws InvalidDecimal save!(LayerMapping(LmInterstate, inter_shp, LM_INTER_MAPPING); silent = true, strict = true)
        @test count(objects(LmInterstate)) == 0
        save!(LayerMapping(LmInterstate, inter_shp, LM_INTER_MAPPING); silent = true)
        @test count(objects(LmInterstate)) == 2                  # (only the first two features are valid)
        for feat in DataSource(inter_shp)[1][1:2]
            istate = get(LmInterstate; name = feat["Name"])
            if feat.fid == 0
                @test Decimal(string(feat["Length"])) == istate.length
            else                                                   # (rounded to the field's 2 decimal places)
                @test abs(feat["Length"] - Float64(istate.length)) < 0.005
            end
            @test all(isapprox(p1[1], p2[1]; atol = 1e-6) && isapprox(p1[2], p2[2]; atol = 1e-6) for (p1, p2) in zip(coords(feat.geom), coords(istate.path)))
        end
        # what a non-strict import reports
        out = sprint(io -> save!(LayerMapping(LmInterstate, inter_shp, LM_INTER_MAPPING); stream = io))
        @test occursin("Ignoring Feature ID 2 because: A DecimalField with max_digits 6, decimal_places 2 must round to an absolute value less than 10^4.", out)
        @test occursin("Saved: ", sprint(io -> save!(LayerMapping(LmInterstate, inter_shp, LM_INTER_MAPPING); stream = io, verbose = true, fid_range = 1:1)))
    end
    port_block() do      # test_layermap_unique_multigeometry_fk
        LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false)
        LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; source_srs = 4269)
        LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; source_srs = "NAD83")
        for arg in ("name", ("name", "mpoly"))
            @test LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false, unique = arg) isa LayerMapping
        end
        for arg in (5.0, "foobar", ("name", "mpolygon"))
            @test_throws ArgumentError LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false, unique = arg)
        end
        @test_throws LayerMapError LayerMapping(LmCounty, co_shp, LM_CO_MAPPING)      # (no .prj: no source SRS)
        @test_throws ArgumentError LayerMapping(LmCounty, co_shp, merge(LM_CO_MAPPING, Dict("state" => "name")); transform = false)
        @test_throws LayerMapError LayerMapping(LmCounty, co_shp, merge(LM_CO_MAPPING, Dict("state" => Dict("nombre" => "State"))); transform = false)
        lm = LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false, unique = "name")
        @test_throws MissingForeignKey save!(lm; silent = true, strict = true)       # (no states yet)
        lm_states!()
        save!(LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false, unique = "name"); silent = true, strict = true)
        save!(LayerMapping(LmCountyFeat, co_shp, LM_COFEAT_MAPPING; transform = false); silent = true, strict = true)
        lm_county_helper()
        @test all(c -> c.mpoly.srid == 4269, objects(LmCounty))
    end
    port_block() do      # test_test_fid_range_step
        lm_states!()
        lm = LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false, unique = "name")
        for bad in (5.0, "foo", co_shp)
            @test_throws ArgumentError save!(lm; fid_range = bad)
        end
        @test_throws LayerMapError save!(lm; fid_range = (3, 5), step = 10)
        save!(lm; fid_range = (3, 5))                             # (layer[3:5]: Galveston's two features)
        @test count(objects(LmCounty)) == 1 && first(objects(LmCounty)).name == "Galveston"
        delete!(objects(LmCounty))
        save!(lm; fid_range = (5, nothing), silent = true, strict = true)    # layer[5:]
        save!(lm; fid_range = (nothing, 1), silent = true, strict = true)    # layer[:1]
        hi, co = collect(order_by(objects(LmCounty), "name"))
        @test co.name == "Pueblo" && length(co.mpoly.geoms) == 1
        @test hi.name == "Honolulu" && length(hi.mpoly.geoms) == 19
        @test (delete!(objects(LmCounty)); save!(lm; fid_range = 5:6, silent = true); count(objects(LmCounty))) == 2   # (1-based: fids 4 and 5)
        for st in (4, 7, 1000)
            delete!(objects(LmCounty))
            save!(lm; step = st, strict = true)
            lm_county_helper(false)
        end
    end
    port_block() do      # test_model_inheritance
        icity_mapping = Dict("name" => "Name", "population" => "Population", "density" => "Density", "point" => "POINT", "dt" => "Created")
        save!(LayerMapping(LmICity1, city_shp, icity_mapping))                # (the parent has the geometry field)
        save!(LayerMapping(LmICity2, city_shp, icity_mapping))                # (the grandparent has it)
        @test count(objects(LmICity1)) == 6 && count(objects(LmICity2)) == 3
    end
    port_block() do      # test_invalid_layer: a feature without a geometry is skipped
        @test save!(LayerMapping(LmInvalid, invalid_shp, Dict("point" => "POINT"); source_srs = 4326); silent = true) == 0
        @test occursin("Ignoring Feature ID 0 because: Could not retrieve geometry from feature.",
                       sprint(io -> save!(LayerMapping(LmInvalid, invalid_shp, Dict("point" => "POINT"); source_srs = 4326); stream = io)))
    end
    port_block() do      # test_charfield_too_short, test_textfield, test_encoded_name
        @test_throws InvalidString save!(LayerMapping(LmCity, city_shp, merge(LM_CITY_MAPPING, Dict("name_short" => "Name"))); silent = true, strict = true)
        save!(LayerMapping(LmCity, city_shp, merge(LM_CITY_MAPPING, Dict("name_txt" => "Name"))); silent = true, strict = true)
        @test count(objects(LmCity)) == 3 && get(LmCity; name = "Houston").name_txt == "Houston"
        delete!(objects(LmCity))
        save!(LayerMapping(LmCity, lm_file("ch-city"), LM_CITY_MAPPING); silent = true, strict = true)
        @test count(objects(LmCity)) == 1 && first(objects(LmCity)).name == "Zürich"
    end
    port_block() do      # test_null_geom_with_unique
        lm_states!()
        hu = create(LmCounty; name = "Honolulu", state = get(LmState; name = "Hawaii"), mpoly = nothing)
        save!(LayerMapping(LmCounty, co_shp, LM_CO_MAPPING; transform = false, unique = "name"); silent = true, strict = true)
        hu = get(LmCounty; pk = hu.pk)
        @test hu.mpoly !== nothing && num_points(hu.mpoly) == 449
    end
    port_block() do      # test_null_number_imported, test_null_string_imported, test_nullable_boolean_imported,
                         # test_nullable_datetime_imported, test_uuids_imported
        save!(LayerMapping(LmHasNulls, has_nulls, LM_HAS_NULLS_MAPPING))
        hn = objects(LmHasNulls)
        @test count(hn) == 3
        @test count(filter(hn; num = 0)) == 1 && count(filter(hn; num__isnull = true)) == 1
        @test count(filter(hn; name = "None")) == 0 && count(filter(hn; name = "")) == 0 && count(filter(hn; name__isnull = true)) == 1
        @test count(filter(hn; boolean = true)) == 1 && count(filter(hn; boolean = false)) == 1 && count(filter(hn; boolean__isnull = true)) == 1
        @test count(filter(hn; datetime__lt = DateTime(1994, 8, 15))) == 1
        @test count(filter(hn; datetime = DateTime(2018, 11, 29, 3, 2, 52))) == 1 && count(filter(hn; datetime__isnull = true)) == 1
        @test count(filter(hn; uuid = Base.UUID("1378c26f-cbe6-44b0-929f-eb330d4991f5"))) == 1
    end
    port_block() do      # test_null_number_imported_not_allowed: the feature with nulls fails alone
        # (Django allows at most 1: on PostgreSQL the failed save spoils its transaction for the features after it.
        # Juango saves each feature in a savepoint, so both features without nulls, the first and the third, are kept.)
        save!(LayerMapping(LmDoesNotAllowNulls, has_nulls, LM_HAS_NULLS_MAPPING); silent = true)
        @test count(objects(LmDoesNotAllowNulls)) == 2
    end
    port_block() do      # (Juango's own) transform: geometries in another SRID are transformed by PostGIS
        save!(LayerMapping(LmCountyFeat, co_shp, LM_COFEAT_MAPPING; source_srs = 4326))
        @test count(objects(LmCountyFeat)) == 24 && all(c -> c.poly.srid == 4269, objects(LmCountyFeat))
        @test identify_srid(read(joinpath(LM_DATA, "gas_lines", "gas_leitung.prj"), String)) == 31253      # (by PROJ's proj_identify)
        @test occursin("geom = MultiLineStringField(srid = 31253)", ogrinspect(joinpath(LM_DATA, "gas_lines", "gas_leitung.shp"), "MyModel"; multi_geom = true))
    end
end
end

@testset "django gis_tests gdal_tests: DataSource layers' field widths, precisions and capabilities (#547)" begin
    layer = DataSource(joinpath(LM_DATA, "cities", "cities.shp"))[1]
    @test field_names(layer) == ["Name", "Population", "Density", "Created"]
    @test field_widths(layer)[1:3] == [80, 11, 24] && length(field_widths(layer)) == 4
    @test field_precisions(layer)[1:3] == [0, 0, 15]
    @test test_capability(layer, "RandomRead") && test_capability(layer, "FastFeatureCount") && !test_capability(layer, "SequentialWrite")
    @test !test_capability(layer, "CreateField") && !test_capability(layer, "nonesuch")
end
