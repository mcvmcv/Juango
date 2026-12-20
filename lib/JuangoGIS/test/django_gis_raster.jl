# Django's gis_tests rasterapp (RasterFieldTest, RasterFieldFormTest) and the in-memory parts of gdal_tests/test_raster.py
# (GDALRasterTests, GDALBandTests), ported (#308): Raster values on every backend, RasterField on PostGIS.
# julia --project=test lib/JuangoGIS/test/django_gis_raster.jl   (RasterFieldTest needs JUANGO_TEST_DATABASE=postgresql://... with PostGIS)
#
# Juango's rasters are in memory, in plain Julia (no GDAL), so:
# - `band.data()` is `band_data(band)`, a height x width matrix (numpy's shape); `band.data(values, offset, size, shape)`
#   is `band_data!(band, values; offset, size, shape)`; `band.statistics()` is `band_statistics(band)`.
#   `rast.geotransform = gt` is `set_geotransform!(rast, gt)`; `rast.srs.srid` is `rast.srid`; `clone()` is `copy`.
# - bands are numbered from 1 in Julia (`rast.bands[1]`); in a lookup path, as Django's, from 0 (rast__0__contains).
# - a bad raster definition is a RasterError (GDALException).
# Not translated: the file-based rasters (GeoTIFF: reading, writing, compression, /vsimem/ and zip paths, metadata,
# info), warp and transform (GDAL's; a raster saved to a RasterField in another SRID is transformed by PostGIS, as
# test_implicit_raster_transformation checks), color_interp, test_lookup_invalid_band_lhs (a custom transform class),
# test_geometry_lookup_falls_back_to_default_max_geom_collections (Juango's WKT parser has no such limit).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")
const JSON = Juango.JSON

const JSON_RASTER = """{
    "srid": 4326,
    "origin": [0, 0],
    "scale": [-1, 1],
    "skew": [0, 0],
    "width": 5,
    "height": 5,
    "nr_of_bands": 1,
    "bands": [{"data": [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
                        15, 16, 17, 18, 19, 20, 21, 22, 23, 24]}]
}
"""
rowmajor(m) = vec(permutedims(m))

@testset "django gis_tests gdal_tests: GDALRasterTests, GDALBandTests (in memory)" begin
    # test_rs_srid
    rast = Raster(Dict("width" => 16, "height" => 16, "srid" => 4326))
    @test rast.srid == 4326
    rast.srid = 3086
    @test rast.srid == 3086
    # test_geotransform_and_friends (the in-memory part)
    rsmem = Raster(JSON_RASTER)
    set_geotransform!(rsmem, [0.0, 1.0, 2.0, 3.0, 4.0, 5.0])
    @test geotransform(rsmem) == [0.0, 1.0, 2.0, 3.0, 4.0, 5.0]
    set_geotransform!(rsmem, 0:5)
    @test geotransform(rsmem) == Float64.(0:5)
    @test collect(rsmem.origin) == [0, 3] && rsmem.origin.x == 0 && rsmem.origin.y == 3
    @test collect(rsmem.scale) == [1, 5] && rsmem.scale.x == 1 && rsmem.scale.y == 5
    @test collect(rsmem.skew) == [2, 4] && rsmem.skew.x == 2 && rsmem.skew.y == 4
    @test (rsmem.width, rsmem.height) == (5, 5)
    # test_geotransform_bad_inputs
    for gt in ([1, 2], [1, 2, 3, 4, 5, "foo"], [1, 2, 3, 4, 5, 6, "foo"])
        @test_throws "Geotransform must consist of 6 numeric values." set_geotransform!(rsmem, gt)
    end
    # test_rs_extent (Django's is of a file; the same arithmetic on one in memory)
    r = Raster(Dict("width" => 163, "height" => 174, "srid" => 3086, "origin" => [511700.4680706557, 435103.3771231986],
                    "scale" => [100.0, -100.0]))
    @test extent(r) == (511700.4680706557, 417703.3771231986, 528000.4680706557, 435103.3771231986)
    @test length(r.bands) == 0 && length(Raster(JSON_RASTER).bands) == 1 && Raster(JSON_RASTER).bands[1] isa RasterBand
    # test_memory_based_raster_creation
    rast = Raster(Dict("datatype" => 1, "width" => 16, "height" => 16, "srid" => 4326,
                       "bands" => [Dict("data" => 0:255, "nodata_value" => 255)]))
    @test rowmajor(band_data(rast.bands[1])) == collect(0:255)
    @test size(band_data(rast.bands[1])) == (16, 16) && eltype(band_data(rast.bands[1])) == UInt8
    # test_offset_size_and_shape_on_raster_creation
    rast = Raster(Dict("datatype" => 1, "width" => 4, "height" => 4, "srid" => 4326,
                       "bands" => [Dict("data" => (1,), "offset" => (1, 1), "size" => (2, 2), "shape" => (1, 1), "nodata_value" => 2)]))
    @test rowmajor(band_data(rast.bands[1])) == [2, 2, 2, 2, 2, 1, 1, 2, 2, 1, 1, 2, 2, 2, 2, 2]
    # test_set_nodata_value_on_raster_creation, test_set_nodata_none_on_raster_creation
    rast = Raster(Dict("datatype" => 1, "width" => 2, "height" => 2, "srid" => 4326, "bands" => [Dict("nodata_value" => 23)]))
    @test rowmajor(band_data(rast.bands[1])) == fill(23, 4)
    rast = Raster(Dict("datatype" => 1, "width" => 2, "height" => 2, "srid" => 4326, "bands" => [Dict("nodata_value" => nothing)]))
    @test rowmajor(band_data(rast.bands[1])) == fill(0, 4)
    # test_raster_clone (in memory)
    source = Raster(Dict("datatype" => 1, "width" => 4, "height" => 4, "srid" => 3086, "origin" => (500000, 400000),
                         "scale" => (100, -100), "skew" => (0, 0), "bands" => [Dict("data" => 0:15, "nodata_value" => 23)]))
    clone = copy(source)
    @test clone.name != source.name && clone !== source && clone == source
    @test (clone.srid, clone.width, clone.height) == (source.srid, source.width, source.height)
    @test collect(clone.origin) == collect(source.origin) && collect(clone.scale) == collect(source.scale) &&
          collect(clone.skew) == collect(source.skew)
    clone.origin.x = 1
    @test source.origin.x == 500000                # (a copy: its x/y pairs and pixels its own)
    # test_band_data_setters
    rsmem = Raster(Dict("datatype" => 1, "driver" => "MEM", "name" => "mem_rst", "width" => 10, "height" => 10,
                        "nr_of_bands" => 1, "srid" => 4326))
    @test rsmem.name == "mem_rst" && rsmem.driver == "MEM"
    bandmem = rsmem.bands[1]
    bandmem.nodata_value = 99
    @test bandmem.nodata_value == 99
    band_data!(bandmem, 0:99)
    @test band_data(bandmem) == permutedims(reshape(0:99, 10, 10))
    block = collect(100:103)
    band_data!(bandmem, block; offset = (1, 1), size = (2, 2))
    @test rowmajor(band_data(bandmem; offset = (1, 1), size = (2, 2))) == block
    band_data!(bandmem, zeros(Int, 4); offset = (1, 1), size = (2, 2))
    band_data!(bandmem, UInt8.(block); offset = (1, 1), size = (2, 2))           # (packed bytes)
    @test rowmajor(band_data(bandmem; offset = (1, 1), size = (2, 2))) == block
    band_data!(bandmem, [100 101; 102 103]; offset = (1, 1), size = (2, 2))      # (a matrix, rows first)
    @test band_data(bandmem; offset = (1, 1), size = (2, 2)) == [100 101; 102 103]
    @test band_data(bandmem)[2, 2:3] == [100, 101]
    @test rowmajor(band_data(Raster(JSON_RASTER).bands[1])) == collect(0:24)
    @test_throws "Offset too big for this raster." band_data(bandmem; offset = (10, 0))
    @test_throws "Size is larger than raster." band_data(bandmem; size = (11, 1))
    # packed bytes of a wider type
    rf = Raster(Dict("datatype" => 7, "width" => 2, "height" => 1, "srid" => 4326, "bands" => [Dict()]))
    band_data!(rf.bands[1], reinterpret(UInt8, [1.5, 2.5]) |> collect)
    @test rowmajor(band_data(rf.bands[1])) == [1.5, 2.5]
    # test_band_statistics_automatic_refresh
    band = Raster(Dict("srid" => 4326, "width" => 2, "height" => 2, "bands" => [Dict("data" => fill(0, 4), "nodata_value" => 99)])).bands[1]
    @test band_statistics(band) == (0, 0, 0, 0)
    band_data!(band, [1, 1, 0, 0])
    @test band_statistics(band) == (0.0, 1.0, 0.5, 0.5)
    band.nodata_value = 0
    @test band_statistics(band) == (1.0, 1.0, 1.0, 0.0)
    # test_band_statistics_empty_band
    @test band_statistics(Raster(Dict("srid" => 4326, "width" => 1, "height" => 1,
                                      "bands" => [Dict("data" => [0], "nodata_value" => 0)])).bands[1]) == (nothing, nothing, nothing, nothing)
    # test_band_delete_nodata
    rsmem = Raster(Dict("srid" => 4326, "width" => 1, "height" => 1, "bands" => [Dict("data" => [0], "nodata_value" => 1)]))
    rsmem.bands[1].nodata_value = nothing
    @test rsmem.bands[1].nodata_value === nothing
    # test_band_data_replication
    band = Raster(Dict("srid" => 4326, "width" => 3, "height" => 3, "bands" => [Dict("data" => 10:18, "nodata_value" => 0)])).bands[1]
    for (vals, shape, expected) in (([1], (1, 1), fill(1, 9)), (0:2, (1, 3), [0, 0, 0, 1, 1, 1, 2, 2, 2]),
                                    (0:2, (3, 1), [0, 1, 2, 0, 1, 2, 0, 1, 2]))
        band_data!(band, vals; shape = shape)
        @test rowmajor(band_data(band)) == expected
    end
    # dict input errors (Django's GDALException messages)
    @test_throws "Specify width and height attributes for JSON or dict input." Raster(Dict("srid" => 4326))
    @test_throws "Specify srid for JSON or dict input." Raster(Dict("width" => 1, "height" => 1))
    @test_throws RasterError Raster(Dict("width" => 1, "height" => 1, "srid" => 4326, "driver" => "tif"))
    @test_throws RasterError Raster("/no/such/raster.tif")
    # (#401) sizes past the in-memory limit, or negative, before any band is made
    @test_throws RasterError Raster(Dict("width" => 60000, "height" => 60000, "srid" => 4326, "nr_of_bands" => 50))
    @test_throws RasterError Raster(Dict("width" => -1, "height" => 1, "srid" => 4326))

    # PostGIS's raster serialization (Django's pgraster), both ways
    for dt in 1:7
        r = Raster(Dict("datatype" => dt, "srid" => 3086, "width" => 3, "height" => 2, "origin" => [5.5, -2], "scale" => [2, -0.5],
                        "skew" => [0.25, 0], "bands" => [Dict("data" => 1:6, "nodata_value" => 4), Dict("data" => 6:-1:1)]))
        back = from_pgraster(hexpgraster(r))
        @test back == r && back.bands[1].nodata_value == 4 && back.bands[2].nodata_value === nothing
    end
    # (Django's test_deserialize_with_pixeltype_flags: PostGIS's isnodata flag on a band)
    r = Raster(Dict("srid" => 4326, "width" => 1, "height" => 1, "bands" => [Dict("data" => [3], "nodata_value" => 3)]))
    bytes = to_pgraster(r)
    bytes[62] |= 0x20                               # (the band's pixel type byte, after the 61-byte header)
    back = from_pgraster(bytes)
    @test rowmajor(band_data(back.bands[1])) == [3] && back.bands[1].nodata_value == 3
end

module DgrastModels   # (unmanaged off PostgreSQL: another file's migrate on SQLite would create raster columns)
using Juango, JuangoGIS
@model struct RasterModel
    rast = RasterField("A Verbose Raster Name"; null = true, srid = 4326, spatial_index = true, blank = true)
    rastprojected = RasterField("A Projected Raster Table"; srid = 3086, null = true, editable = true)
    geom = PointField(null = true)
    Meta(app_label = "rasterapp", table = "dgr_rastermodel", managed = Main.IS_POSTGRES)
end
@model struct RasterRelatedModel
    rastermodel = ForeignKey(RasterModel, on_delete = :CASCADE)
    Meta(app_label = "rasterapp", table = "dgr_rasterrelatedmodel", managed = Main.IS_POSTGRES)
end
end
const DgrRasterModel, DgrRasterRelatedModel = DgrastModels.RasterModel, DgrastModels.RasterRelatedModel

@testset "django gis_tests rasterapp: RasterFieldFormTest" begin
    # test_raster_field_defaults_editable_false
    names = [f.name for f in ModelForm(DgrRasterModel; fields = "__all__").fields]
    @test !(:rast in names) && :rastprojected in names
    # test_verbose_name_arg
    @test Juango.getfield_meta(DgrRasterModel, :rast).verbose_name == "A Verbose Raster Name"
end

if !IS_POSTGRES
@testset "django gis_tests gis_migrations: NoRasterSupportTests" begin
    @test_throws "Raster fields require backends with raster support" Juango.column_type_for(Juango.backend(),
        Juango.column_state(Juango.getfield_meta(DgrRasterModel, :rast)))
end
else
redirect_stdout(devnull) do
    ms = [DgrRasterModel, DgrRasterRelatedModel]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django gis_tests rasterapp: RasterFieldTest" begin
    port_block() do
        setup() = begin
            rast = Raster(Dict("srid" => 4326, "origin" => [0, 0], "scale" => [-1, 1], "skew" => [0, 0], "width" => 5, "height" => 5,
                               "nr_of_bands" => 2, "bands" => [Dict("data" => 0:24), Dict("data" => 25:49)]))
            m = create(DgrRasterModel; rast = rast, rastprojected = rast, geom = Point(-95.37040, 29.70486))
            create(DgrRasterRelatedModel; rastermodel = m)
            m
        end
        reset() = (delete!(objects(DgrRasterRelatedModel)); delete!(objects(DgrRasterModel)); setup())
        setup()
        # the spatial index is on the raster's convex hull
        @test any(r -> occursin("st_convexhull", lowercase(string(r[:indexdef]))),
                  Juango.execute("SELECT indexdef FROM pg_indexes WHERE tablename = 'dgr_rastermodel'"))

        # test_field_null_value
        r = create(DgrRasterModel; rast = nothing)
        @test (o = r; refresh!(o); o).rast === nothing

        # test_dict_assignment_rejects_non_memory_drivers
        d = JSON.parse(JSON_RASTER)
        d["name"] = "/tmp/new_raster.tif"
        r = create(DgrRasterModel; rast = d)                # (the default MEM driver is fine)
        @test (o = r; refresh!(o); o).rast isa Raster
        d["driver"] = "tif"
        @test_throws ("Only in-memory (MEM) data definitions can be assigned to RasterField (got: 'tif'). " *
                      "Wrap the definition in Raster() to use another driver.") create(DgrRasterModel; rast = d)

        # test_access_band_data_directly_from_queryset
        create(DgrRasterModel; rast = JSON_RASTER)
        @test band_data(first(objects(DgrRasterModel)).rast.bands[1]) isa Matrix

        # test_deserialize_with_pixeltype_flags
        r = create(DgrRasterModel; rast = Raster(Dict("srid" => 4326, "origin" => [0, 0], "scale" => [-1, 1], "skew" => [0, 0],
                                                      "width" => 1, "height" => 1, "nr_of_bands" => 1,
                                                      "bands" => [Dict("data" => [3], "nodata_value" => 3)])))
        update!(filter(objects(DgrRasterModel); pk = r.pk); rast = SQLFunction("ST_SetBandIsNoData", :rast))
        refresh!(r)
        @test rowmajor(band_data(r.rast.bands[1])) == [3] && r.rast.bands[1].nodata_value == 3

        # test_model_creation
        r = (o = create(DgrRasterModel; rast = JSON_RASTER); refresh!(o); o)
        @test (r.rast.width, r.rast.height) == (5, 5)
        @test geotransform(r.rast) == [0.0, -1.0, 0.0, 0.0, 0.0, 1.0]
        @test r.rast.bands[1].nodata_value === nothing
        @test r.rast.srid == 4326
        @test rowmajor(band_data(r.rast.bands[1])) == Float64.(0:24)

        # test_implicit_raster_transformation: PostGIS transforms it to the field's SRID
        d = JSON.parse(JSON_RASTER); d["srid"] = 3086
        r = (o = create(DgrRasterModel; rast = d); refresh!(o); o)
        @test r.rast.srid == 4326
        @test all(isapprox.(geotransform(r.rast),
                            [-87.9298551266551, 9.459646421449934e-06, 0.0, 23.94249275457565, 0.0, -9.459646421449934e-06]; atol = 1e-6))

        # test_instantiate_raster_driver_from_index (Juango has one driver, MEM)
        d = JSON.parse(JSON_RASTER); d["driver"] = 0
        @test (o = create(DgrRasterModel; rast = d); refresh!(o); o).rast.driver == "MEM"

        reset()
        # test_all_gis_lookups_with_rasters: every lookup, raster-raster, raster-geometry and geometry-raster, in both SRIDs
        rast = Raster(JSON_RASTER)
        stx_pnt = only(values_list(annotate(objects(DgrRasterModel); p = Transform(Point(-95.370401017314293, 29.704867409475465), 3086)), :p; flat = true))
        @test stx_pnt.srid == 3086
        lookups = ["bbcontains", "bboverlaps", "contained", "overlaps_left", "overlaps_right", "overlaps_below", "overlaps_above",
                   "left", "right", "strictly_below", "strictly_above", "same_as", "exact", "contains", "contains_properly",
                   "coveredby", "covers", "crosses", "disjoint", "equals", "intersects", "overlaps", "relate", "touches", "within",
                   "dwithin", "distance_gt", "distance_gte", "distance_lt", "distance_lte"]
        funcs = Set(["contains", "contains_properly", "coveredby", "covers", "crosses", "disjoint", "equals", "intersects",
                     "overlaps", "touches", "within"])
        for name in lookups
            keys = [p * name for p in ("rast__", "rast__", "rastprojected__0__", "rast__", "rastprojected__", "geom__", "rast__")]
            vals = if name == "dwithin" || startswith(name, "distance_")
                Any[(rast, 50, "spheroid"), (rast, 0, 50, "spheroid"), (rast, 0, D(km = 1)), (stx_pnt, 0, 500), (stx_pnt, D(km = 1000)),
                    (rast, 500), (Raster(JSON_RASTER), 500)]
            elseif name == "relate"
                Any[(rast, "T*T***FF*"), (rast, 0, "T*T***FF*"), (rast, 0, "T*T***FF*"), (stx_pnt, 0, "T*T***FF*"),
                    (stx_pnt, "T*T***FF*"), (rast, "T*T***FF*"), (Raster(JSON_RASTER), "T*T***FF*")]
            elseif name in funcs
                Any[rast, (rast, 0), (rast, 0), (stx_pnt, 0), stx_pnt, rast, Raster(JSON_RASTER)]
            else
                keys[3] = "rastprojected__" * name            # (band indices aren't for bounding box operators)
                Any[rast, nothing, rast, stx_pnt, stx_pnt, rast, Raster(JSON_RASTER)]
            end
            combos = [Symbol(k) => v for (k, v) in zip(keys, vals) if v !== nothing]
            for combo in combos
                @test count(filter(objects(DgrRasterModel); (combo,)...)) in (0, 1)
            end
            @test count(filter(objects(DgrRasterModel), Q(; (combos[1],)...) & Q(; (combos[2],)...))) in (0, 1)
        end

        # test_dwithin_gis_lookup_output_with_rasters
        cnt(T = DgrRasterModel; kw...) = count(filter(objects(T); kw...))
        @test cnt(; rastprojected__dwithin = (rast, D(km = 1))) == 1
        @test cnt(; rast__dwithin = (rast, 40)) == 1
        @test cnt(; rast__1__dwithin = (rast, 1, 40)) == 1
        @test cnt(; rast__1__dwithin = (rast, 40)) == 1
        @test cnt(; rast__dwithin = (rast, 1, 40)) == 1
        @test cnt(; rast__dwithin = (stx_pnt, 500)) == 1
        @test cnt(; rastprojected__dwithin = (stx_pnt, D(km = 10000))) == 1
        @test cnt(; rast__dwithin = (stx_pnt, 5)) == 0
        @test cnt(; rastprojected__dwithin = (stx_pnt, D(km = 100))) == 0
        @test cnt(; geom__dwithin = (rast, 500)) == 1
        @test cnt(DgrRasterRelatedModel; rastermodel__rast__dwithin = (rast, 40)) == 1
        @test cnt(DgrRasterRelatedModel; rastermodel__rast__1__dwithin = (rast, 40)) == 1
        @test count(filter(objects(DgrRasterModel), Q(rast__dwithin = (rast, 40)) & Q(rastprojected__dwithin = (stx_pnt, D(km = 10000))))) == 1
        @test cnt(; rastprojected__bbcontains = rast) == 1

        # test_lookup_input_tuple_too_long, test_lookup_input_band_not_allowed, test_lookup_invalid_band_rhs
        @test_throws "Tuple too long for lookup bbcontains." cnt(; rast__bbcontains = (rast, 1, 2))
        @test_throws "Band indices are not allowed for this operator, it works on bbox only." cnt(; rast__bbcontains = (rast, 1))
        @test_throws "Band index must be an integer, but got 'string'." cnt(; rast__contains = (rast, "evil"))
        # test_isvalid_lookup_with_raster_error
        @test_throws "IsValid function requires a GeometryField in position 1, got RasterField." cnt(; rast__isvalid = true)

        # test_result_of_gis_lookup_with_rasters
        @test cnt(; rast__contains = Point(-0.5, 0.5; srid = 4326)) == 1        # (in the interior)
        @test cnt(; rast__contains = Point(0.5, 0.5; srid = 4326)) == 0         # (outside)
        @test cnt(; rast__contains_properly = Point(0, 0; srid = 4326)) == 0    # (on the boundary)
        @test cnt(; rast__left = Point(1, 0; srid = 4326)) == 1

        # test_lookup_with_raster_bbox
        rast = Raster(JSON_RASTER)
        rast.origin.y = 2
        @test cnt(; rast__strictly_below = rast) == 0
        rast.origin.y = 6
        @test cnt(; rast__strictly_below = rast) == 1

        # test_lookup_with_polygonized_raster
        rast = Raster(JSON_RASTER)
        rast.origin.x = -95.37040 + 1
        rast.origin.y = 29.70486
        @test cnt(; geom__intersects = rast) == 1
        band_data!(rast.bands[1], [0, 0, 0, 1, 1]; shape = (5, 1))
        rast.bands[1].nodata_value = 0
        @test cnt(; geom__intersects = rast) == 0          # (the nodata zone isn't in the raster's polygon)

        # test_lookup_value_error
        @test_throws "Couldn't create spatial object from lookup value 'POINT()'." cnt(; geom__intersects = "POINT()")

        # test_db_function_errors
        point = parse_wkt("SRID=3086;POINT (-697024.9213808845 683729.1705516104)")
        rast = Raster(JSON_RASTER)
        @test_throws "Distance function requires a geometric argument in position 2." annotate(objects(DgrRasterModel); d = Distance(:geom, rast))
        @test_throws "Distance function requires a geometric argument in position 2." annotate(objects(DgrRasterModel); d = Distance(:rastprojected, rast))
        @test_throws "Distance function requires a GeometryField in position 1, got RasterField." count(annotate(objects(DgrRasterModel); d = Distance(:rastprojected, point)))

        # test_lhs_with_index_rhs_without_index
        sqls = String[]
        Juango.execute_wrapper((ex, sql, ps, ctx) -> (push!(sqls, sql); ex(sql, ps))) do
            exists(filter(objects(DgrRasterModel); rast__0__contains = Raster(JSON_RASTER)))
        end
        @test occursin(r"WHERE \(?ST_Contains\(\"dgr_rastermodel\"\.\"rast\", 1, CAST\(\? AS raster\), 1\)", sqls[end])

        # (serialized as PostGIS's hex, and back)
        s = Juango.serialize(:json, objects(DgrRasterModel))
        @test occursin("\"rast\":\"01", s)
    end
end
end

@testset "django gis_tests gdal_tests: GDALRasterTests, metadata, pixel_count, color_interp (#547)" begin
    # test_raster_metadata_property (an in-memory raster's: GDAL's MEM driver's)
    source = Raster(Dict("datatype" => 1, "width" => 2, "height" => 2, "srid" => 4326, "bands" => [Dict("data" => 0:3, "nodata_value" => 99)]))
    @test source.metadata["IMAGE_STRUCTURE"] == Dict("INTERLEAVE" => "BAND") && !haskey(source.metadata, "DEFAULT")
    metadata = Dict("DEFAULT" => Dict("OWNER" => "Django", "VERSION" => "1.0", "AREA_OR_POINT" => "Point"))
    set_metadata!(source, metadata)
    set_metadata!(source.bands[1], metadata)
    @test source.metadata["DEFAULT"] == metadata["DEFAULT"] && source.bands[1].metadata["DEFAULT"] == metadata["DEFAULT"]
    set_metadata!(source, Dict("DEFAULT" => Dict("VERSION" => "2.0")))
    @test source.metadata["DEFAULT"]["VERSION"] == "2.0" && source.metadata["DEFAULT"]["OWNER"] == "Django"
    set_metadata!(source, Dict("DEFAULT" => Dict("OWNER" => nothing)))
    @test !haskey(source.metadata["DEFAULT"], "OWNER")
    @test copy(source).metadata == source.metadata && copy(source).metadata !== source.metadata
    # GDALBand.pixel_count, color_interp
    band = source.bands[1]
    @test pixel_count(band) == 4 && pixel_count(Raster(Dict("width" => 3, "height" => 5, "srid" => 4326, "nr_of_bands" => 1)).bands[1]) == 15
    @test color_interp(band) == 0 && color_interp(band; as_string = true) == "GCI_Undefined"
end
