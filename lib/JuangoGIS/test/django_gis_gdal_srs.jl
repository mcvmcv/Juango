# Django's gis_tests/gdal_tests/test_srs.py (SpatialRefTest), ported (#322). EPSG codes come from PROJ's database (#598).
# julia --project=test lib/JuangoGIS/test/django_gis_gdal_srs.jl
#
# SpatialReference's attributes are fields; `srs[...]` is attr_value; SRSException and GDALException are SRSException
# and DataSourceError, Python's TypeError/ValueError an ArgumentError. Mutation (import_wkt, srs assignment) has no
# counterpart: to_esri/from_esri return new references. axis_order is a keyword, :traditional or :authority (Django's
# AxisOrder). Not translated: the xml output (GDAL 3.9 dropped it too).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

const SRS_LIST = [
    (wkt = """GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563,AUTHORITY["EPSG","7030"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY["EPSG","6326"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AXIS["Latitude",NORTH],AXIS["Longitude",EAST],AUTHORITY["EPSG","4326"]]""",
     epsg = 4326, projected = false, geographic = true, lin_name = "unknown", ang_name = "degree", lin_units = 1.0, ang_units = 0.0174532925199,
     auth = [nothing => ("EPSG", "4326"), "GEOGCS" => ("EPSG", "4326"), "spheroid" => ("EPSG", "7030")],
     attr = [("DATUM", 0) => "WGS_1984", ("SPHEROID", 1) => "6378137", ("primem|authority", 0) => "EPSG"]),
    (wkt = """PROJCS["NAD83 / Texas South Central",GEOGCS["NAD83",DATUM["North_American_Datum_1983",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],AUTHORITY["EPSG","6269"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4269"]],PROJECTION["Lambert_Conformal_Conic_2SP"],PARAMETER["standard_parallel_1",30.2833333333333],PARAMETER["standard_parallel_2",28.3833333333333],PARAMETER["latitude_of_origin",27.8333333333333],PARAMETER["central_meridian",-99],PARAMETER["false_easting",600000],PARAMETER["false_northing",4000000],UNIT["metre",1,AUTHORITY["EPSG","9001"]],AXIS["Easting",EAST],AXIS["Northing",NORTH],AUTHORITY["EPSG","32140"]]""",
     epsg = 32140, projected = true, geographic = false, lin_name = "metre", ang_name = "degree", lin_units = 1.0, ang_units = 0.0174532925199,
     auth = [nothing => ("EPSG", "32140"), "PROJCS" => ("EPSG", "32140"), "spheroid" => ("EPSG", "7019"), "unit" => ("EPSG", "9001")],
     attr = [("DATUM", 0) => "North_American_Datum_1983", ("SPHEROID", 2) => "298.257222101", ("PROJECTION", 0) => "Lambert_Conformal_Conic_2SP"]),
    (wkt = """PROJCS["NAD83 / Texas South Central (ftUS)",GEOGCS["NAD83",DATUM["North_American_Datum_1983",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],AUTHORITY["EPSG","6269"]],PRIMEM["Greenwich",0],UNIT["Degree",0.0174532925199433]],PROJECTION["Lambert_Conformal_Conic_2SP"],PARAMETER["false_easting",1968500],PARAMETER["false_northing",13123333.3333333],PARAMETER["central_meridian",-99],PARAMETER["standard_parallel_1",28.3833333333333],PARAMETER["standard_parallel_2",30.2833333333333],PARAMETER["latitude_of_origin",27.8333333333333],UNIT["US survey foot",0.304800609601219],AXIS["Easting",EAST],AXIS["Northing",NORTH]]""",
     epsg = nothing, projected = true, geographic = false, lin_name = "US survey foot", ang_name = "Degree", lin_units = 0.3048006096012192, ang_units = 0.0174532925199,
     auth = [nothing => (nothing, nothing), "PROJCS" => (nothing, nothing)],
     attr = [("PROJCS|GeOgCs|spheroid", 0) => "GRS 1980", ("projcs", 9) => "UNIT", ("projcs", 11) => "AXIS"]),
    (wkt = """LOCAL_CS["Non-Earth (Meter)",LOCAL_DATUM["Local Datum",32767],UNIT["Meter",1],AXIS["X",EAST],AXIS["Y",NORTH]]""",
     epsg = nothing, projected = false, geographic = false, lin_name = "Meter", ang_name = "degree", lin_units = 1.0, ang_units = 0.0174532925199,
     auth = nothing, attr = [("LOCAL_DATUM", 0) => "Local Datum"]),
]
const SRS_WELL_KNOWN = [
    (wk = "WGS84", name = "WGS 84", attrs = [("GEOGCS|AUTHORITY", 1) => "4326", ("SPHEROID", 0) => "WGS 84"]),
    (wk = "WGS72", name = "WGS 72", attrs = [("GEOGCS|AUTHORITY", 1) => "4322", ("SPHEROID", 0) => "WGS 72"]),
    (wk = "NAD27", name = "NAD27", attrs = [("GEOGCS|AUTHORITY", 1) => "4267", ("SPHEROID", 0) => "Clarke 1866"]),
    (wk = "NAD83", name = "NAD83", attrs = [("GEOGCS|AUTHORITY", 1) => "4269", ("SPHEROID", 0) => "GRS 1980"]),
    (wk = "EPSG:27216", name = "NZGD49 / Karamea Circuit", attrs = [("PROJECTION", 0) => "Transverse_Mercator", ("SPHEROID", 0) => "International 1924"]),
]

@testset "django gis_tests gdal_tests: SpatialRefTest (#322)" begin
    # test01_wkt
    @test all(s -> SpatialReference(s.wkt) isa SpatialReference, SRS_LIST)
    # test02_bad_wkt
    for bad in ("Foobar", replace(SRS_LIST[2].wkt, r"^PROJCS" => "OOJCS"))
        @test_throws SRSException Juango.validate(SpatialReference(bad))
    end
    # test03_get_wkt
    for s in SRS_LIST
        @test replace(SpatialReference(s.wkt).wkt, ",UNIT[\"Meter\",1]" => "") == replace(s.wkt, ",UNIT[\"Meter\",1]" => "")
    end
    # test04_proj
    parts = ["+proj=longlat", "+ellps=WGS84", "+towgs84=0,0,0,0,0,0,0", "+datum=WGS84", "+no_defs"]
    @test all(in(parts), split(SpatialReference(SRS_LIST[1].wkt).proj)) && all(in(parts), split(SpatialReference("+proj=longlat +datum=WGS84 +no_defs").proj))
    # test05_epsg (32140 is one of Juango's own since #545)
    for s in SRS_LIST
        s.epsg === nothing && continue
        for srs in (SpatialReference(s.wkt), SpatialReference(s.epsg), SpatialReference(string(s.epsg)), SpatialReference("EPSG:$(s.epsg)"))
            @test all(srs[k...] == v for (k, v) in s.attr)
        end
    end
    # test07_boolean_props, test08_angular_linear
    for s in SRS_LIST
        srs = SpatialReference(s.wkt)
        @test srs.projected == s.projected && srs.geographic == s.geographic
        @test srs.angular_name == s.ang_name && srs.linear_name == s.lin_name
        @test isapprox(srs.angular_units, s.ang_units; atol = 1e-9) && isapprox(srs.linear_units, s.lin_units; atol = 1e-9)
    end
    @test SpatialReference(SRS_LIST[4].wkt).is_local && !SpatialReference(SRS_LIST[1].wkt).is_local
    # test09_authority, test10_attributes
    for s in SRS_LIST
        srs = SpatialReference(s.wkt)
        s.auth === nothing || @test all(auth_name(srs, t) == a[1] && auth_code(srs, t) == a[2] for (t, a) in s.auth)
        @test all(srs[k...] == v for (k, v) in s.attr)
    end
    # test11_wellknown
    for s in SRS_WELL_KNOWN
        srs = SpatialReference(s.wk)
        @test srs.name == s.name && all(srs[k...] == v for (k, v) in s.attrs)
    end
    # test12_coordtransform
    @test CoordTransform(SpatialReference(SRS_LIST[1].wkt), SpatialReference("WGS84")) isa CoordTransform
    # test13_attr_value
    s1 = SpatialReference("WGS84")
    @test_throws ArgumentError s1[0]
    @test_throws ArgumentError s1[("GEOGCS", "foo")]
    @test s1["GEOGCS"] == "WGS 84" && s1["DATUM"] == "WGS_1984" && s1["AUTHORITY"] == "EPSG" && parse(Int, s1["AUTHORITY", 1]) == 4326
    @test s1["FOOBAR"] === nothing
    # test_unicode
    wkt = """PROJCS["DHDN / Soldner 39 Langschoß",GEOGCS["DHDN",DATUM["Deutsches_Hauptdreiecksnetz",SPHEROID["Bessel 1841",6377397.155,299.1528128,AUTHORITY["EPSG","7004"]],AUTHORITY["EPSG","6314"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4314"]],PROJECTION["Cassini_Soldner"],PARAMETER["latitude_of_origin",50.66738711],PARAMETER["central_meridian",6.28935703],PARAMETER["false_easting",0],PARAMETER["false_northing",0],UNIT["metre",1,AUTHORITY["EPSG","9001"]],AXIS["X",NORTH],AXIS["Y",EAST],AUTHORITY["mj10777.de","187939"]]"""
    for srs in (SpatialReference(wkt), JuangoGIS.clone(SpatialReference(wkt)))
        @test srs.name == "DHDN / Soldner 39 Langschoß" && srs.wkt == wkt && occursin("Langschoß", srs.pretty_wkt) && srs.srid === nothing
    end
    # test_axis_order_invalid has no counterpart (no axis_order keyword); test_esri
    srs = SpatialReference("NAD83")
    esri = to_esri(srs)
    @test esri.wkt != srs.wkt && occursin("DATUM[\"D_North_American_1983\"", esri.wkt)
    @test occursin("DATUM[\"North_American_Datum_1983\"", from_esri(esri).wkt)
    # test_srid
    @test all(SpatialReference(s.wkt).srid == s.epsg for s in SRS_LIST)
    # test_no_dictionary_access
    mktempdir() do dir
        dict = joinpath(dir, "srs.wkt")
        write(dict, "4326,$(SRS_LIST[1].wkt)\n")
        for prefix in ("DICT:", "dict:", "DiCt:", "ESRI::DICT:", "esri::dict:", "eSrI::DiCt:"), ws in ("", " ", "\t\r\n\v\f")
            e = try SpatialReference("$ws$prefix$dict,4326") catch e; e end
            @test e isa DataSourceError && e.msg == "Spatial references from dictionaries are not supported."
        end
    end
    # test_esri_prefixed_wkt
    for prefix in ("ESRI::", "esri::", " \teSrI::")
        @test SpatialReference(prefix * SRS_LIST[1].wkt).wkt == SpatialReference(SRS_LIST[1].wkt).wkt
    end
    # test_no_file_access, test_no_network_access
    @test_throws DataSourceError SpatialReference(joinpath(@__DIR__, "gis_data", "cities", "cities.prj"))
    @test_throws DataSourceError SpatialReference("https://spatialreference.org/ref/epsg/2796/")
    # (Juango's own) PROJ strings out for projected systems (PROJ's), in for an ellipsoid; unknown codes; a SpatialRefSys
    @test SpatialReference(SRS_LIST[2].wkt).proj == "+proj=lcc +lat_0=27.8333333333333 +lon_0=-99 +lat_1=30.2833333333333 +lat_2=28.3833333333333 +x_0=600000 +y_0=4000000 +datum=NAD83 +units=m +no_defs"
    @test occursin("+units=us-ft", SpatialReference(SRS_LIST[3].wkt).proj)
    g = SpatialReference("+proj=longlat +ellps=GRS80 +no_defs")
    @test g.geographic && g["SPHEROID"] == "GRS 1980" && g.proj == "+proj=longlat +ellps=GRS80 +no_defs"
    @test SpatialReference(27216).name == "NZGD49 / Karamea Circuit" && 4326 in juango_epsg_codes() && 27216 in juango_epsg_codes()
    @test_throws SRSException SpatialReference(99999)
    @test_throws SRSException SpatialReference("+proj=nonesuch +datum=WGS84")
    @test_throws ArgumentError SpatialReference(1.5)
end

@testset "django gis_tests gdal_tests: SpatialRefTest, transforms (#545)" begin
    # test_axis_order: the authority's order (latitude first for EPSG:4326) or the traditional one (x is longitude)
    wgs84_trad = SpatialReference(4326; axis_order = :traditional)
    wgs84_auth = SpatialReference(4326; axis_order = :authority)
    @test SpatialReference(4326).axis_order == :traditional && wgs84_auth.axis_order == :authority
    pt = parse_wkt("POINT (992385.4472045 481455.4944650)"; srid = 2774)
    pt_trad = transform(pt, wgs84_trad)
    @test isapprox(pt_trad.x, -104.609; atol = 1e-3) && isapprox(pt_trad.y, 38.255; atol = 1e-3)
    pt_auth = transform(pt, wgs84_auth)
    @test isapprox(pt_auth.x, 38.255; atol = 1e-3) && isapprox(pt_auth.y, -104.609; atol = 1e-3)
    pt_auth = transform(pt, JuangoGIS.clone(wgs84_auth))       # (clone keeps the axis order)
    @test isapprox(pt_auth.x, 38.255; atol = 1e-3) && isapprox(pt_auth.y, -104.609; atol = 1e-3)
    # test_axis_order_invalid
    @test_throws "SpatialReference.axis_order must be :traditional or :authority" SpatialReference(4326; axis_order = :other)
    # test12_coordtransform, and its str()
    ct = CoordTransform(SpatialReference(SRS_LIST[1].wkt), SpatialReference(2774))
    @test sprint(print, ct) == "Transform from \"WGS 84\" to \"NAD83(HARN) / Colorado South\""

    # (Juango's own) projections against the published examples: Snyder's "Map Projections: A Working Manual" and
    # EPSG's Guidance Note 7-2, the OS's transverse Mercator example, Web Mercator; and back again
    check(src, dst, inp, out; atol) = begin
        ct = CoordTransform(SpatialReference(src), SpatialReference(dst))
        p = ct(Point(inp...; srid = 0))
        ok = isapprox(p.x, out[1]; atol = atol) && isapprox(p.y, out[2]; atol = atol)
        back = CoordTransform(SpatialReference(dst), SpatialReference(src))(p)
        ok || @info "projection check" src dst p
        ok && isapprox(back.x, inp[1]; atol = 1e-8) && isapprox(back.y, inp[2]; atol = 1e-8)
    end
    @test check(4326, 3857, (10, 50), (1113194.9079327357, 6446275.841017158); atol = 1e-6)
    @test check(4326, 3857, (180, 85.0511287798066), (20037508.342789244, 20037508.342789244); atol = 1e-4)
    @test check(4326, 32631, (3, 0), (500000, 0); atol = 1e-6)                               # UTM zone 31N
    @test check(4326, 32731, (3, 0), (500000, 10000000); atol = 1e-6)                        # and 31S
    @test check(4326, "+proj=utm +zone=31 +south +datum=WGS84 +units=m +no_defs", (3, 0), (500000, 10000000); atol = 1e-6)
    dms(d, m, s) = d + m / 60 + s / 3600
    @test check(4277, 27700, (dms(1, 43, 4.5177), dms(52, 39, 27.2531)), (651409.903, 313177.270); atol = 1e-3)   # (OSGB36: British National Grid)
    @test check(4258, 3035, (5, 50), (3962799.45, 2999718.85); atol = 0.01)                  # LAEA Europe
    @test check("+proj=longlat +ellps=clrk66", "+proj=lcc +lat_1=33 +lat_2=45 +lat_0=23 +lon_0=-96 +x_0=0 +y_0=0 +ellps=clrk66 +units=m",
                (-75, 35), (1894410.9, 1564649.5); atol = 0.1)
    @test check("+proj=longlat +ellps=clrk66", "+proj=aea +lat_1=29.5 +lat_2=45.5 +lat_0=23 +lon_0=-96 +x_0=0 +y_0=0 +ellps=clrk66 +units=m",
                (-75, 35), (1885472.7, 1535925.0); atol = 0.1)
    @test check(4326, "+proj=stere +lat_0=90 +lon_0=0 +k=0.994 +x_0=2000000 +y_0=2000000 +datum=WGS84 +units=m",
                (44, 73), (3320416.75, 632668.43); atol = 0.01)                               # polar stereographic, variant A
    @test check(4326, "+proj=stere +lat_0=-90 +lat_ts=-71 +lon_0=70 +x_0=6000000 +y_0=6000000 +datum=WGS84 +units=m",
                (120, -75), (7255380.79, 7053389.56); atol = 0.01)                            # and B
    # in US survey feet: Texas South Central in metres and feet
    m = transform(Point(-95.37, 29.70; srid = 4326), 32140)
    ft = transform(Point(-95.37, 29.70; srid = 4326), SpatialReference(SRS_LIST[3].wkt))
    @test isapprox(ft.x * 0.3048006096012192, m.x; atol = 1e-3) && isapprox(ft.y * 0.3048006096012192, m.y; atol = 1e-3)
    # a datum shift (OSGB36's TOWGS84): about a hundred metres here, and back
    w = Point(-2, 52; srid = 4326)
    o = transform(w, 4277)
    @test 50 < hypot((o.x - w.x) * 111320 * cosd(52), (o.y - w.y) * 110574) < 200
    @test isapprox(transform(o, 4326), w; atol = 1e-7)       # (PROJ inverts a Helmert transformation approximately too)
    # Cassini-Soldner (PROJ has every projection), and a local system, which PROJ can't transform
    cass = SpatialReference("""PROJCS["DHDN / Soldner 39",GEOGCS["DHDN",DATUM["Deutsches_Hauptdreiecksnetz",SPHEROID["Bessel 1841",6377397.155,299.1528128]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]],PROJECTION["Cassini_Soldner"],PARAMETER["latitude_of_origin",50.66738711],PARAMETER["central_meridian",6.28935703],PARAMETER["false_easting",0],PARAMETER["false_northing",0],UNIT["metre",1]]""")
    p = transform(Point(6, 50; srid = 4326), cass)
    @test isapprox(transform(p, CoordTransform(cass, SpatialReference(4326))), Point(6, 50; srid = 4326); atol = 1e-7)
    @test_throws SRSException transform(Point(1, 2; srid = 4326), SpatialReference(SRS_LIST[4].wkt))   # (a local system)
    # PROJ strings for projected systems read as WKT and back
    utm = SpatialReference("+proj=utm +zone=59 +south +datum=WGS84 +units=m +no_defs")
    @test utm.projected && utm["PROJECTION"] == "Transverse_Mercator" && utm.linear_units == 1.0 && utm.proj == "+proj=utm +zone=59 +south +datum=WGS84 +units=m +no_defs"
    @test SpatialReference(3857).name == "WGS 84 / Pseudo-Mercator" && SpatialReference(3857).srid == 3857 && SpatialReference(32759).name == "WGS 84 / UTM zone 59S"
end

@testset "django gis_tests gdal_tests: SpatialReference's ellipsoid, identify_epsg (#547)" begin
    wgs = SpatialReference("WGS84")
    @test wgs.semi_major == 6378137.0 && isapprox(wgs.semi_minor, 6356752.314245179; atol = 1e-6) && wgs.inverse_flattening == 298.257223563
    @test wgs.ellipsoid == (wgs.semi_major, wgs.semi_minor, wgs.inverse_flattening)
    @test wgs.units == (wgs.angular_units, "degree")
    tx = SpatialReference(SRS_LIST[3].wkt)
    @test tx.units[2] == "US survey foot" && isapprox(tx.units[1], 0.3048006096012192; atol = 1e-12) && tx.semi_major == 6378137.0
    local_cs = SpatialReference(SRS_LIST[4].wkt)
    @test local_cs.units == (1.0, "Meter") && local_cs.semi_major === nothing && local_cs.ellipsoid === nothing
    # identify_epsg: a reference without its authority gets its EPSG code
    bare = SpatialReference(replace(SRS_LIST[1].wkt, r",AUTHORITY\[\"EPSG\",\"4326\"\]\]$" => "]"))
    @test bare.srid === nothing && JuangoGIS.identify_epsg(bare).srid == 4326 && auth_name(JuangoGIS.identify_epsg(bare)) == "EPSG"
    @test JuangoGIS.identify_epsg(SpatialReference(SRS_LIST[4].wkt)).srid === nothing
end
