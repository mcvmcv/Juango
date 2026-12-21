# Django's gis_tests rasterapp (RasterFieldTest, RasterFieldFormTest) and gdal_tests/test_raster.py (GDALRasterTests,
# GDALBandTests), ported (#308, #598): Raster values on every backend, RasterField on PostGIS.
# julia --project=test lib/JuangoGIS/test/django_gis_raster.jl   (RasterFieldTest needs JUANGO_TEST_DATABASE=postgresql://... with PostGIS)
#
# Juango's rasters are Julia values that GDAL reads, writes, warps and transforms (GDAL_jll), so:
# - `band.data()` is `band_data(band)`, a height x width matrix (numpy's shape); `band.data(values, offset, size, shape)`
#   is `band_data!(band, values; offset, size, shape)`; `band.statistics()` is `band_statistics(band)`.
#   `rast.geotransform = gt` is `set_geotransform!(rast, gt)`; `rast.srs` is `raster_srs(rast)`, `rast.srs.srid`
#   `rast.srid`; `rast.info` is `raster_info(rast)`; `rast.vsi_buffer` is `vsi_buffer(rast)`; `rast.driver.name` is
#   `rast.driver`; `clone()` is `JuangoGIS.clone(r)` (`copy(r)` the in-memory copy).
# - bands are numbered from 1 in Julia (`rast.bands[1]`); in a lookup path, as Django's, from 0 (rast__0__contains).
# - a bad raster definition, or a file GDAL can't read, is a RasterError (GDALException).
# - a raster is read whole into memory: a file raster's later changes stay in memory (write them with `warp` or
#   `clone` to a file name), so test_read_mode_error and the PAM file of test_band_statistics aren't translated, and
#   approximate statistics are GDAL's sampling of an in-memory band (not of the GeoTIFF's 50-row blocks).
# Not translated: test_lookup_invalid_band_lhs (a custom transform class), test_raster_transform_clone (a mock),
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

# (gis_data/rasters: Django's raster.tif, and its raster.numpy.txt with the values written as integers)
const DGR_RS_PATH = joinpath(@__DIR__, "gis_data", "rasters", "raster.tif")
"(a raster made in a function, so nothing on the test's stack keeps it alive for the GC test)"
dgr_vsi_raster(path) = (r = Raster(Dict("name" => path, "driver" => "tif", "width" => 4, "height" => 4, "srid" => 4326,
                                        "bands" => [Dict("data" => 0:15)])); (r.width, Raster(path).width))

@testset "django gis_tests gdal_tests: GDALRasterTests, GDALBandTests (files, through GDAL)" begin
    rs = Raster(DGR_RS_PATH)
    # test_gdalraster_input_as_path, test_rs_name_repr, test_rs_driver
    @test rs.name == DGR_RS_PATH && rs.driver == "GTiff"
    @test sprint(show, rs) == "Raster(163x174, srid=3086, 1 band)"
    # test_rs_driver_instantiated_from_index
    mktempdir() do dir
        tiff = only(i for i in 0:driver_count()-1 if Driver(i).name == "GTiff")
        r = Raster(Dict("name" => joinpath(dir, "newraster.tif"), "driver" => tiff, "width" => 4, "height" => 4, "srid" => 4326,
                        "bands" => [Dict("data" => 0:15)]))
        @test r.driver == "GTiff" && isfile(joinpath(dir, "newraster.tif"))
    end
    # test_rs_size, test_rs_srs
    @test (rs.width, rs.height) == (163, 174)
    @test rs.srid == 3086 && raster_srs(rs).srid == 3086 && raster_srs(rs).units == (1.0, "metre")
    # test_geotransform_and_friends (the file's)
    @test geotransform(rs) == [511700.4680706557, 100.0, 0.0, 435103.3771231986, 0.0, -100.0]
    @test collect(rs.origin) == [511700.4680706557, 435103.3771231986] && rs.origin.x == 511700.4680706557
    @test collect(rs.scale) == [100.0, -100.0] && collect(rs.skew) == [0, 0]
    # test_rs_extent, test_rs_bands
    @test extent(rs) == (511700.4680706557, 417703.3771231986, 528000.4680706557, 435103.3771231986)
    @test length(rs.bands) == 1 && rs.bands[1] isa RasterBand

    # test_file_based_raster_creation
    mktempdir() do dir
        path = joinpath(dir, "raster.tif")
        Raster(Dict("datatype" => JuangoGIS.datatype(rs.bands[1]), "driver" => "tif", "name" => path, "width" => 163, "height" => 174,
                    "nr_of_bands" => 1, "srid" => raster_srs(rs).wkt, "origin" => collect(rs.origin), "scale" => collect(rs.scale),
                    "skew" => collect(rs.skew), "bands" => [Dict("data" => band_data(rs.bands[1]), "nodata_value" => rs.bands[1].nodata_value)]))
        restored = Raster(path)
        @test replace(raster_srs(restored).wkt, "TOWGS84[0,0,0,0,0,0,0]," => "") == replace(raster_srs(rs).wkt, "TOWGS84[0,0,0,0,0,0,0]," => "")
        @test geotransform(restored) == geotransform(rs)
        @test band_data(restored.bands[1]) == band_data(rs.bands[1])
    end
    # test_nonexistent_file
    @test_throws "Unable to read raster source input \"nonexistent.tif\"." Raster("nonexistent.tif")

    # test_vsi_raster_creation, test_vsi_buffer_length
    bytes = read(DGR_RS_PATH)
    vsimem = Raster(bytes)
    @test startswith(vsimem.name, "/vsimem/") && is_vsi_based(vsimem)
    @test band_data(vsimem.bands[1]) == band_data(rs.bands[1])
    @test length(vsi_buffer(vsimem)) == length(bytes)
    # test_vsi_raster_deletion: the /vsimem/ file is GDAL's while a raster of it is alive
    path = "/vsimem/raster_juango_test.tif"
    @test dgr_vsi_raster(path) == (4, 4)
    GC.gc(true); GC.gc(true)
    @test_throws "Could not open the datasource at \"$path\"" Raster(path)
    # test_vsi_invalid_buffer_error
    @test_throws "Failed creating VSI raster from the input buffer." Raster(Vector{UInt8}(b"not-a-raster-buffer"))
    # (bytes aren't opened as a VRT: it would read other files)
    vrt = """<VRTDataset rasterXSize="163" rasterYSize="174"><VRTRasterBand dataType="Byte" band="1"><SimpleSource>
             <SourceFilename relativeToVRT="0">$DGR_RS_PATH</SourceFilename><SourceBand>1</SourceBand></SimpleSource></VRTRasterBand></VRTDataset>"""
    @test_throws "Failed creating VSI raster from the input buffer." Raster(Vector{UInt8}(codeunits(vrt)))
    # test_vsi_buffer_property
    rast = Raster(Dict("name" => "/vsimem/raster_juango_buffer.tif", "driver" => "tif", "width" => 4, "height" => 4, "srid" => 4326,
                       "bands" => [Dict("data" => 0:15)]))
    @test rowmajor(band_data(Raster(vsi_buffer(rast)).bands[1])) == collect(0:15)
    @test vsi_buffer(rs) === nothing
    # test_vsi_vsizip_filesystem, test_non_vsimem_raster_not_unlinked
    mktempdir() do dir
        zpath = joinpath(dir, "raster.zip")
        write(zpath, Juango.zip_bytes(["raster.tif" => bytes]))
        zp = "/vsizip/" * joinpath(zpath, "raster.tif")
        rst = Raster(zp)
        @test rst.driver == rs.driver && rst.name == zp && is_vsi_based(rst) && vsi_buffer(rst) === nothing
        rst = nothing; GC.gc(true)
        @test isfile(zpath) && Raster(zp).width == 163
    end

    # test_raster_metadata_property (the file's)
    @test rs.metadata["DEFAULT"] == Dict("AREA_OR_POINT" => "Area")
    @test rs.metadata["IMAGE_STRUCTURE"] == Dict("INTERLEAVE" => "BAND")

    # test_raster_info_accessor
    infos = raster_info(rs)
    info_lines = [strip(l) for l in split(infos, "\n") if !isempty(strip(l))]
    for line in ["Driver: GTiff/GeoTIFF", "Files: $DGR_RS_PATH", "Size is 163, 174", "Origin = (511700.468070655711927,435103.377123198588379)",
                 "Pixel Size = (100.000000000000000,-100.000000000000000)", "Metadata:", "AREA_OR_POINT=Area", "Image Structure Metadata:",
                 "INTERLEAVE=BAND", "Band 1 Block=163x50 Type=Byte, ColorInterp=Gray", "NoData Value=15"]
        @test line in info_lines
    end
    for re in [r"Upper Left  \(  511700.468,  435103.377\) \( 82d51'46.1\d\"W, 27d55' 1.5\d\"N\)",
               r"Lower Left  \(  511700.468,  417703.377\) \( 82d51'52.0\d\"W, 27d45'37.5\d\"N\)",
               r"Upper Right \(  528000.468,  435103.377\) \( 82d41'48.8\d\"W, 27d54'56.3\d\"N\)",
               r"Lower Right \(  528000.468,  417703.377\) \( 82d41'55.5\d\"W, 27d45'32.2\d\"N\)",
               r"Center      \(  519850.468,  426403.377\) \( 82d46'50.6\d\"W, 27d50'16.9\d\"N\)"]
        @test occursin(re, infos)
    end
    @test occursin("NAD83 / Florida GDL Albers", infos)
    @test occursin("Driver: MEM", raster_info(Raster(JSON_RASTER)))     # (an in-memory raster's: its MEM dataset's)

    # test_compressed_file_based_raster_creation
    mktempdir() do dir
        path = joinpath(dir, "raster.tif")
        compressed = warp(rs, Dict("papsz_options" => Dict("compress" => "packbits"), "name" => path))
        @test compressed.driver == "GTiff" && filesize(compressed.name) < filesize(rs.name)
        compressed = Raster(Dict("datatype" => 14, "driver" => "tif", "name" => path, "width" => 40, "height" => 40, "srid" => 3086,
                                 "origin" => (500000, 400000), "scale" => (100, -100), "skew" => (0, 0),
                                 "bands" => [Dict("data" => 0:41, "nodata_value" => 127)],
                                 "papsz_options" => Dict("compress" => "packbits", "blockxsize" => 23, "blockysize" => 23)))
        compressed = Raster(compressed.name)
        @test compressed.metadata["IMAGE_STRUCTURE"]["COMPRESSION"] == "PACKBITS"
        @test JuangoGIS.datatype(compressed.bands[1]) == 14 && eltype(band_data(compressed.bands[1])) == Int8
        @test rowmajor(band_data(compressed.bands[1]))[1:43] == [0:41; 0]          # (fewer values than pixels: zeros after, as Django's)
        @test occursin("Block=40x23", raster_info(compressed))
    end

    # test_raster_warp
    source = Raster(Dict("datatype" => 1, "driver" => "MEM", "name" => "sourceraster", "width" => 4, "height" => 4, "nr_of_bands" => 1,
                         "srid" => 3086, "origin" => (500000, 400000), "scale" => (100, -100), "skew" => (0, 0),
                         "bands" => [Dict("data" => 0:15, "nodata_value" => 255)]))
    target = warp(source, Dict("scale" => [200, -200], "width" => 2, "height" => 2))
    @test (target.width, target.height) == (2, 2) && collect(target.scale) == [200, -200]
    @test JuangoGIS.datatype(target.bands[1]) == JuangoGIS.datatype(source.bands[1])
    @test target.name == "sourceraster_copy.MEM"
    @test rowmajor(band_data(target.bands[1])) == [5, 7, 13, 15]
    target = warp(source, Dict("name" => "/path/to/targetraster.tif", "datatype" => 6))
    @test JuangoGIS.datatype(target.bands[1]) == 6 && target.name == "/path/to/targetraster.tif" && target.driver == "MEM"
    @test rowmajor(band_data(target.bands[1])) == Float32.(0:15)
    @test rowmajor(band_data(warp(source, Dict("scale" => [200, -200], "width" => 2, "height" => 2, "datatype" => 6);
                                  resampling = "Average").bands[1])) == [2.5, 4.5, 10.5, 12.5]
    @test_throws ArgumentError warp(source; resampling = "Nearest")
    # test_raster_warp_nodata_zone
    source = Raster(Dict("datatype" => 1, "driver" => "MEM", "width" => 4, "height" => 4, "srid" => 3086, "origin" => (500000, 400000),
                         "scale" => (100, -100), "skew" => (0, 0), "bands" => [Dict("data" => 0:15, "nodata_value" => 23)]))
    @test rowmajor(band_data(warp(source, Dict("origin" => (200000, 200000))).bands[1])) == fill(23, 16)

    # test_raster_clone (in memory, and file based)
    mktempdir() do dir
        for (driver, name, nodata) in (("MEM", "", 23), ("tif", joinpath(dir, "raster.tif"), 99))
            source = Raster(Dict("datatype" => 1, "driver" => driver, "name" => name, "width" => 4, "height" => 4, "srid" => 3086,
                                 "origin" => (500000, 400000), "scale" => (100, -100), "skew" => (0, 0),
                                 "bands" => [Dict("data" => 0:15, "nodata_value" => nodata)]))
            c = JuangoGIS.clone(source)
            @test c.name != source.name && c !== source && c.driver == source.driver
            @test (c.srid, c.width, c.height) == (source.srid, source.width, source.height)
            @test collect(c.origin) == collect(source.origin) && collect(c.scale) == collect(source.scale) && collect(c.skew) == collect(source.skew)
            driver == "tif" && @test c.name == source.name * "_copy.GTiff" && isfile(c.name)
        end
    end

    # test_raster_transform
    mktempdir() do dir
        for (i, srs) in enumerate((3086, "3086", SpatialReference(3086)))
            ndv = 99
            source = Raster(Dict("datatype" => 1, "driver" => "tif", "name" => joinpath(dir, "raster$i.tif"), "width" => 5, "height" => 5,
                                 "nr_of_bands" => 1, "srid" => 4326, "origin" => (-5, 5), "scale" => (2, -2), "skew" => (0, 0),
                                 "bands" => [Dict("data" => 0:24, "nodata_value" => ndv)]))
            target = Raster(transform(source, srs).name)             # (reloaded from its file)
            @test target.srid == 3086 && (target.width, target.height) == (7, 7)
            @test JuangoGIS.datatype(target.bands[1]) == JuangoGIS.datatype(source.bands[1])
            @test isapprox(target.origin.x, 9124842.791079799; atol = 1e-3) && isapprox(target.origin.y, 1589911.6476407414; atol = 1e-3)
            @test isapprox(target.scale.x, 223824.82664250192; atol = 1e-3) && isapprox(target.scale.y, -223824.82664250192; atol = 1e-3)
            @test collect(target.skew) == [0, 0]
            @test rowmajor(band_data(target.bands[1])) ==
                [ndv, ndv, ndv, ndv, 4, ndv, ndv, ndv, ndv, 2, 3, 9, ndv, ndv, ndv, 1, 2, 8, 13, 19, ndv, 0, 6, 6, 12, 18, 18, 24, ndv,
                 10, 11, 16, 22, 23, ndv, ndv, ndv, 15, 21, 22, ndv, ndv, ndv, ndv, 20, ndv, ndv, ndv, ndv]
        end
        # test_raster_transform_clone_name: the same SRS and driver, a clone with the name given
        source = Raster(Dict("datatype" => 1, "driver" => "tif", "name" => joinpath(dir, "src.tif"), "width" => 5, "height" => 5,
                             "srid" => 4326, "origin" => (-5, 5), "scale" => (2, -2), "bands" => [Dict("data" => 0:24, "nodata_value" => 99)]))
        clone_name = joinpath(dir, "src.tif_respect_name.GTiff")
        target = transform(source, 4326; name = clone_name)
        @test target.name == clone_name && target == source
        # (an in-memory raster stays in memory)
        @test transform(Raster(JSON_RASTER), 3086).driver == "MEM"
        @test_throws ArgumentError transform(source, 1.5)
    end

    # GDALBandTests.test_band_data
    band = rs.bands[1]
    @test (band.width, band.height) == (163, 174) && band.description == ""
    @test JuangoGIS.datatype(band) == 1 && JuangoGIS.datatype(band; as_string = true) == "GDT_Byte"
    @test color_interp(band) == 1 && color_interp(band; as_string = true) == "GCI_GrayIndex"
    @test band.nodata_value == 15
    expected = permutedims(reduce(hcat, [parse.(Float64, split(l)) for l in eachline(joinpath(@__DIR__, "gis_data", "rasters", "raster.numpy.txt"))]))
    @test size(band_data(band)) == (band.height, band.width) && band_data(band) == expected
    # test_band_statistics (exact; approximate is GDAL's sampling of the band in memory)
    smin, smax, smean, sstd = band_statistics(band)
    @test (smin, smax) == (0, 9) && smean ≈ 2.828326634228898 && sstd ≈ 2.4260526986669095
    @test (JuangoGIS.band_min(band), JuangoGIS.band_max(band)) == (0, 9) && JuangoGIS.band_mean(band) ≈ 2.828326634228898
    amin, amax, amean, _ = band_statistics(band; approximate = true)
    @test (amin, amax) == (0, 9) && abs(amean - smean) < 0.1
    # (bands of GDAL's other integer types)
    for (dt, T) in ((12, UInt64), (13, Int64), (14, Int8))
        r = Raster(Dict("datatype" => dt, "width" => 2, "height" => 1, "srid" => 4326, "bands" => [Dict("data" => [1, 2], "nodata_value" => 2)]))
        @test eltype(band_data(r.bands[1])) == T && band_statistics(r.bands[1]) == (1.0, 1.0, 1.0, 0.0)
        @test_throws "PostGIS rasters have no" to_pgraster(r)
    end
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
    # (a form's input is a raster's JSON (or PostGIS's hex), never a path on the server for GDAL to open)
    fld = Juango.getfield_meta(DgrRasterModel, :rastprojected)
    v, errs = Juango.kind_form_value(Val(:raster), fld, DGR_RS_PATH)
    @test v === nothing && !isempty(errs)
    v, errs = Juango.kind_form_value(Val(:raster), fld, JSON_RASTER)
    @test v isa Raster && errs === nothing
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
        mktempdir() do dir                                 # (wrapped in Raster(): written by GDAL)
            d["name"] = joinpath(dir, "new_raster.tif")
            r = create(DgrRasterModel; rast = Raster(d))
            @test isfile(d["name"]) && (o = r; refresh!(o); o).rast.width == 5
        end
        d["name"] = "/vsimem/raster.tif"                   # (no exception for virtual paths: some drivers still write to disk)
        @test_throws "Only in-memory (MEM) data definitions" create(DgrRasterModel; rast = d)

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

        # test_instantiate_raster_driver_from_index
        d = JSON.parse(JSON_RASTER); d["driver"] = only(i for i in 0:driver_count()-1 if Driver(i).name == "MEM")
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
