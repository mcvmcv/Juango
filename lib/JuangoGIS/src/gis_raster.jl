# --- rasters (Django's GDALRaster and RasterField, through GDAL: GDAL_jll's C API) -------------------------------
#
#     r = Raster(Dict("srid" => 4326, "width" => 5, "height" => 5, "origin" => [0, 0], "scale" => [-1, 1],
#                     "bands" => [Dict("data" => 0:24, "nodata_value" => 99)]))
#     r = Raster("elevation.tif"); r = Raster(read("elevation.tif")); r = Raster("/vsizip/dem.zip/dem.tif")
#     r.width, r.srid, r.origin.x, r.scale.y, r.driver; geotransform(r); extent(r); raster_srs(r); raster_info(r)
#     band_data(r.bands[1])                    # a height x width matrix (numpy's shape)
#     band_data!(r.bands[1], [1, 2, 3, 4]; offset = (1, 1), size = (2, 2))
#     r.bands[1].nodata_value = 0; band_statistics(r.bands[1])
#     warp(r, Dict("scale" => [200, -200], "width" => 2, "height" => 2)); transform(r, 3086)
#     Raster(Dict(..., "driver" => "tif", "name" => "/data/out.tif"))   # written by GDAL's GeoTIFF driver
#
#     @model struct Elevation
#         rast = RasterField(srid = 4326)   # PostGIS's raster type (postgis_raster)
#     end
#     filter(objects(Elevation); rast__intersects = Point(1, 2)); filter(...; rast__1__contains = (r, 1))
#
# A Raster's values are Julia's (its size, geotransform, SRID, and each band's pixels in a Julia vector), so they read
# and change as fields: `r.origin.x = 3`, `band.nodata_value = 0`. GDAL does the rest: every raster it reads (GeoTIFF
# and anything else GDAL's raster drivers read, a /vsizip/ or /vsimem/ path, or bytes through /vsimem/) is read into
# one, a raster with another driver is written by GDAL, and warp, transform, statistics, `band_data!` with a shape and
# `raster_info` run on a GDAL MEM dataset over the raster's own pixels (no copy). A RasterField's raster in another SRID
# is transformed by PostGIS (ST_Transform), as Django's.

using GDAL_jll: libgdal

"Raised for a bad raster definition, or a raster GDAL can't read or write (Django's GDALException)."
struct RasterError <: Exception
    msg::String
end
Base.showerror(io::IO, e::RasterError) = print(io, "RasterError: ", e.msg)

"An x/y pair of a raster (its origin, scale or skew); mutable: `r.origin.y = 2`."
mutable struct RasterXY
    x::Float64
    y::Float64
end
Base.iterate(p::RasterXY, i = 1) = i == 1 ? (p.x, 2) : i == 2 ? (p.y, 3) : nothing
Base.length(::RasterXY) = 2
Base.show(io::IO, p::RasterXY) = print(io, "[", p.x, ", ", p.y, "]")

# GDAL's pixel types (Django's datatype numbers) and their Julia types; PostGIS's numbers for them
const RASTER_TYPES = Dict{Int,DataType}(1 => UInt8, 2 => UInt16, 3 => Int16, 4 => UInt32, 5 => Int32, 6 => Float32, 7 => Float64,
                                        12 => UInt64, 13 => Int64, 14 => Int8)
const RASTER_TYPE_NAMES = Dict(1 => "GDT_Byte", 2 => "GDT_UInt16", 3 => "GDT_Int16", 4 => "GDT_UInt32", 5 => "GDT_Int32",
                               6 => "GDT_Float32", 7 => "GDT_Float64", 8 => "GDT_CInt16", 9 => "GDT_CInt32", 10 => "GDT_CFloat32",
                               11 => "GDT_CFloat64", 12 => "GDT_UInt64", 13 => "GDT_Int64", 14 => "GDT_Int8")
const GDAL_TO_POSTGIS = Dict(1 => 4, 2 => 6, 3 => 5, 4 => 8, 5 => 7, 6 => 10, 7 => 11)
const POSTGIS_TO_GDAL = Dict(0 => 1, 1 => 1, 2 => 1, 3 => 1, 4 => 1, 5 => 3, 6 => 2, 7 => 5, 8 => 4, 10 => 6, 11 => 7)
const BANDTYPE_PIXTYPE_MASK = 0x0f
const BANDTYPE_FLAG_HASNODATA = 0x40

"""
A raster's band (Django's GDALBand): `width`, `height`, `datatype` (GDAL's number: 1 Byte ... 7 Float64, 12 UInt64,
13 Int64, 14 Int8), `nodata_value` (settable; `nothing` for none) and `description`. `band_data(band)` reads its
pixels, `band_data!(band, values)` writes them.
"""
mutable struct RasterBand
    datatype::Int
    width::Int
    height::Int
    pixels::Vector                    # row by row, as GDAL and PostGIS hold them (a Vector of the datatype's Julia type)
    nodata_value::Union{Nothing,Real}
    description::String
    metadata::Dict{String,Dict{String,String}}
    colorinterp::Int                  # (GDAL's GCI_ number: `color_interp(band)`)
end
RasterBand(dt, w, h, px, nd, desc) = RasterBand(dt, w, h, px, nd, desc, Dict{String,Dict{String,String}}(), 0)

"""
    Raster(Dict("srid" => 4326, "width" => 5, "height" => 5, "bands" => [Dict("data" => 0:24)], ...))
    Raster(json_string); Raster(path); Raster(bytes); Raster(postgis_hex)

A raster (Django's GDALRaster): `width`, `height`, `srid` (0 when its reference has no EPSG code), `origin`, `scale`,
`skew` (x/y pairs, settable: `r.origin.x = 3`), `bands`, `name`, `driver` (GDAL's short name: "MEM", "GTiff", ...) and
`metadata`. A Dict takes Django's keys: `srid` (an EPSG code, or WKT or anything `SpatialReference` reads), `width` and
`height` (required), `datatype` (6, Float32), `origin`, `scale`, `skew`, `nr_of_bands`, `name`, `driver` (a GDAL driver's
name, Django's aliases "tif" and "jpg", or its index; "MEM" by default), `papsz_options` (the driver's creation options,
`Dict("compress" => "packbits")`), and `bands`, each with `data`, `nodata_value`, `offset`, `size`, `shape`. With a
driver other than MEM the raster is written to `name` by GDAL (a /vsimem/ name stays in GDAL's memory while the raster
is alive) and read back.

A path (or a GDAL virtual path: /vsizip/, /vsimem/, ...) is opened by GDAL's raster drivers and read whole; bytes are
opened through a /vsimem/ file (`vsi_buffer(r)` gives them back). A hex string is PostGIS's raster serialization.
"""
mutable struct Raster
    width::Int
    height::Int
    srid::Int
    origin::RasterXY
    scale::RasterXY
    skew::RasterXY
    bands::Vector{RasterBand}
    name::String
    driver::String
    metadata::Dict{String,Dict{String,String}}
    srs_wkt::Union{Nothing,String}    # (the spatial reference GDAL read, used while `srid` is still its EPSG code or 0)
end
# (an in-memory raster's metadata, as GDAL's MEM driver gives it)
Raster(w, h, srid, origin, scale, skew, bands, name, driver) =
    Raster(w, h, srid, origin, scale, skew, bands, name, driver, Dict("IMAGE_STRUCTURE" => Dict("INTERLEAVE" => "BAND")), nothing)

Base.show(io::IO, r::Raster) = print(io, "Raster(", r.width, "x", r.height, ", srid=", r.srid, ", ", length(r.bands), " band",
                                     length(r.bands) == 1 ? "" : "s", ")")
Base.show(io::IO, b::RasterBand) = print(io, "RasterBand(", b.width, "x", b.height, ", ", RASTER_TYPE_NAMES[b.datatype], ")")
Base.:(==)(a::Raster, b::Raster) = a.width == b.width && a.height == b.height && a.srid == b.srid &&
    geotransform(a) == geotransform(b) && length(a.bands) == length(b.bands) &&
    all(x.datatype == y.datatype && x.pixels == y.pixels && isequal(x.nodata_value, y.nodata_value) for (x, y) in zip(a.bands, b.bands))

const RASTER_COUNTER = Threads.Atomic{Int}(0)
raster_name() = "juango_raster_" * string(Threads.atomic_add!(RASTER_COUNTER, 1) + 1)

pixel(::Type{T}, v) where {T<:Integer} = v isa Integer ? T(v) : round(T, v)
pixel(::Type{T}, v) where {T<:AbstractFloat} = T(v)
xy(v, default) = v === nothing ? RasterXY(default...) : (length(v) == 2 ? RasterXY(Float64(v[1]), Float64(v[2])) :
                                 throw(ArgumentError("an x/y pair needs 2 values, got $(repr(v))")))

# (#401) the most pixels (width × height × bands) a raster may have: Juango's rasters are read into memory
const RASTER_MAX_PIXELS = 200_000_000

# --- GDAL: drivers, option lists, the MEM dataset over a raster's pixels --------------------------------------------

const RASTER_DRIVER_ALIASES = Dict("tif" => "GTiff", "tiff" => "GTiff", "jpg" => "JPEG", "jpeg" => "JPEG", "mem" => "MEM", "memory" => "MEM")
"A GDAL raster driver's short name from Django's driver input: a name (any case), an alias (\"tif\") or an index."
function raster_driver_name(d)
    d isa Integer && !(d isa Bool) && return (try Driver(d).name catch e; e isa DataSourceError ? throw(RasterError(e.msg)) : rethrow() end)
    n = get(RASTER_DRIVER_ALIASES, lowercase(string(d)), string(d))
    p = with_gdal(() -> ccall((:GDALGetDriverByName, libgdal), Ptr{Cvoid}, (Cstring,), n))
    p == C_NULL && throw(RasterError("Could not initialize GDAL Driver on input: $d"))
    gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), p))
end

"`f(p)` with `p` a NULL-terminated array of C strings (GDAL's CSL option lists) for `strs`."
function with_csl(f, strs::Vector{String})
    ptrs = Ptr{UInt8}[pointer(s) for s in strs]
    push!(ptrs, C_NULL)
    GC.@preserve strs ptrs f(pointer(ptrs))
end
"The strings of a NULL-terminated C string array (nothing kept: GDAL owns it)."
function csl_strings(p::Ptr{Ptr{UInt8}})
    out = String[]
    p == C_NULL && return out
    i = 1
    while (s = unsafe_load(p, i)) != C_NULL
        push!(out, unsafe_string(s)); i += 1
    end
    out
end
gdal_ok(err::Integer, what) = err == 0 || throw(RasterError("$what: $(gdal_error())"))

"""
The raster's spatial reference as WKT for GDAL (\"\" for none): the one GDAL read with it while `srid` is still that
one's EPSG code (or 0), else EPSG's for `srid`.
"""
function raster_wkt(r::Raster)
    w = r.srs_wkt
    w !== nothing && (r.srid == 0 || something(identify_srid(w), 0) == r.srid) && return w
    r.srid == 0 ? "" : proj_definition_wkt("EPSG:$(r.srid)")
end
"A raster's spatial reference (Django's `GDALRaster.srs`), or nothing when it has none."
raster_srs(r::Raster) = (w = raster_wkt(r); isempty(w) ? nothing : SpatialReference(w))

"Set a GDAL object's metadata items from Juango's (by domain; GDAL's IMAGE_STRUCTURE and derived domains are its own)."
function gdal_set_metadata(obj::Ptr{Cvoid}, md::AbstractDict)
    for (domain, items) in md
        domain in ("IMAGE_STRUCTURE", "DERIVED_SUBDATASETS") && continue
        for (k, v) in items
            ccall((:GDALSetMetadataItem, libgdal), Cint, (Ptr{Cvoid}, Cstring, Cstring, Ptr{UInt8}), obj, k, v,
                  domain == "DEFAULT" ? Ptr{UInt8}(C_NULL) : pointer(domain))
        end
    end
end
"A GDAL object's metadata by domain (Django's `metadata`: the default domain as \"DEFAULT\")."
function gdal_metadata(obj::Ptr{Cvoid})
    out = Dict{String,Dict{String,String}}()
    dl = ccall((:GDALGetMetadataDomainList, libgdal), Ptr{Ptr{UInt8}}, (Ptr{Cvoid},), obj)
    domains = csl_strings(dl)
    ccall((:CSLDestroy, libgdal), Cvoid, (Ptr{Ptr{UInt8}},), dl)
    for domain in unique(vcat("", domains))
        items = csl_strings(ccall((:GDALGetMetadata, libgdal), Ptr{Ptr{UInt8}}, (Ptr{Cvoid}, Ptr{UInt8}), obj,
                                  isempty(domain) ? Ptr{UInt8}(C_NULL) : pointer(domain)))
        isempty(items) && continue
        d = get!(Dict{String,String}, out, isempty(domain) ? "DEFAULT" : domain)
        for it in items
            k, v = occursin('=', it) ? split(it, '='; limit = 2) : (it, "")
            d[String(k)] = String(v)
        end
    end
    out
end

function gdal_set_nodata(band::Ptr{Cvoid}, dt::Int, nd)
    if nd === nothing
        ccall((:GDALDeleteRasterNoDataValue, libgdal), Cint, (Ptr{Cvoid},), band)
    elseif dt == 13
        ccall((:GDALSetRasterNoDataValueAsInt64, libgdal), Cint, (Ptr{Cvoid}, Int64), band, nd)
    elseif dt == 12
        ccall((:GDALSetRasterNoDataValueAsUInt64, libgdal), Cint, (Ptr{Cvoid}, UInt64), band, nd)
    else
        ccall((:GDALSetRasterNoDataValue, libgdal), Cint, (Ptr{Cvoid}, Cdouble), band, nd)
    end
end
function gdal_get_nodata(band::Ptr{Cvoid}, dt::Int)
    ok = Ref{Cint}(0)
    v = dt == 13 ? ccall((:GDALGetRasterNoDataValueAsInt64, libgdal), Int64, (Ptr{Cvoid}, Ref{Cint}), band, ok) :
        dt == 12 ? ccall((:GDALGetRasterNoDataValueAsUInt64, libgdal), UInt64, (Ptr{Cvoid}, Ref{Cint}), band, ok) :
        ccall((:GDALGetRasterNoDataValue, libgdal), Cdouble, (Ptr{Cvoid}, Ref{Cint}), band, ok)
    ok[] == 0 && return nothing
    T = RASTER_TYPES[dt]
    T <: Integer && !(v isa Integer) ? (isinteger(v) && typemin(T) <= v <= typemax(T) ? T(v) : v) : T(v)
end

"""
`f(ds, bandptrs)` with a GDAL MEM dataset over `bands`' own pixels (GDAL's DATAPOINTER: what GDAL writes goes into the
Julia vectors), `w` x `h`, with each band's nodata value, description and colour interpretation; under GDAL's lock.
"""
function with_mem_dataset(f, w::Int, h::Int, bands::Vector{RasterBand})
    with_gdal() do
        drv = ccall((:GDALGetDriverByName, libgdal), Ptr{Cvoid}, (Cstring,), "MEM")
        ds = ccall((:GDALCreate, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Cint, Cint, Cint, Cint, Ptr{Cvoid}),
                   drv, "", max(w, 1), max(h, 1), 0, 1, C_NULL)
        ds == C_NULL && throw(RasterError("GDAL couldn't make an in-memory raster: $(gdal_error())"))
        try
            GC.@preserve bands begin
                bptrs = Ptr{Cvoid}[]
                for (i, b) in enumerate(bands)
                    (b.width == w && b.height == h && length(b.pixels) == w * h && eltype(b.pixels) === RASTER_TYPES[b.datatype]) ||
                        throw(RasterError("Band $i's pixels don't match the raster's $w x $h of $(RASTER_TYPE_NAMES[b.datatype])"))
                    err = with_csl(["DATAPOINTER=0x" * string(UInt(pointer(b.pixels)); base = 16)]) do opts
                        ccall((:GDALAddBand, libgdal), Cint, (Ptr{Cvoid}, Cint, Ptr{Ptr{UInt8}}), ds, b.datatype, opts)
                    end
                    gdal_ok(err, "GDAL couldn't add band $i")
                    bp = ccall((:GDALGetRasterBand, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cint), ds, i)
                    gdal_set_nodata(bp, b.datatype, b.nodata_value)
                    isempty(b.description) || ccall((:GDALSetDescription, libgdal), Cvoid, (Ptr{Cvoid}, Cstring), bp, b.description)
                    b.colorinterp == 0 || ccall((:GDALSetRasterColorInterpretation, libgdal), Cint, (Ptr{Cvoid}, Cint), bp, b.colorinterp)
                    gdal_set_metadata(bp, b.metadata)
                    push!(bptrs, bp)
                end
                res = f(ds, bptrs)
                # (GDAL's block cache to the pixels: what RasterIO resampled on writing; a MEM dataset drops it on closing)
                ccall((:GDALFlushCache, libgdal), Cint, (Ptr{Cvoid},), ds)
                res
            end
        finally
            ccall((:GDALClose, libgdal), Cint, (Ptr{Cvoid},), ds)
        end
    end
end
"`f(ds)` with a GDAL MEM dataset over the raster's pixels, its geotransform, spatial reference and metadata set."
function with_mem_dataset(f, r::Raster)
    w = raster_wkt(r)
    with_mem_dataset(r.width, r.height, r.bands) do ds, _
        gt = geotransform(r)
        ccall((:GDALSetGeoTransform, libgdal), Cint, (Ptr{Cvoid}, Ptr{Cdouble}), ds, gt)
        isempty(w) || ccall((:GDALSetProjection, libgdal), Cint, (Ptr{Cvoid}, Cstring), ds, w)
        gdal_set_metadata(ds, r.metadata)
        f(ds)
    end
end

# --- reading rasters GDAL opens --------------------------------------------------------------------------------------

"A raster read whole from an open GDAL dataset (named `name`)."
function raster_read_dataset(ds::Ptr{Cvoid}, name::AbstractString)
    w = Int(ccall((:GDALGetRasterXSize, libgdal), Cint, (Ptr{Cvoid},), ds))
    h = Int(ccall((:GDALGetRasterYSize, libgdal), Cint, (Ptr{Cvoid},), ds))
    n = Int(ccall((:GDALGetRasterCount, libgdal), Cint, (Ptr{Cvoid},), ds))
    big(w) * h * max(n, 1) <= RASTER_MAX_PIXELS ||
        throw(RasterError("A raster of $w × $h × $n is larger than Juango's in-memory limit ($RASTER_MAX_PIXELS pixels)."))
    gt = [0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
    ccall((:GDALGetGeoTransform, libgdal), Cint, (Ptr{Cvoid}, Ptr{Cdouble}), ds, gt)
    wkt = gdal_str(ccall((:GDALGetProjectionRef, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), ds))
    srid = isempty(wkt) ? 0 : something(identify_srid(wkt), 0)
    drv = gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},),
                         ccall((:GDALGetDatasetDriver, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), ds)))
    bands = RasterBand[]
    for i in 1:n
        bp = ccall((:GDALGetRasterBand, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cint), ds, i)
        dt = Int(ccall((:GDALGetRasterDataType, libgdal), Cint, (Ptr{Cvoid},), bp))
        haskey(RASTER_TYPES, dt) || throw(RasterError("Band $i's pixel type $(get(RASTER_TYPE_NAMES, dt, dt)) isn't supported"))
        T = RASTER_TYPES[dt]
        px = Vector{T}(undef, w * h)
        err = ccall((:GDALRasterIO, libgdal), Cint, (Ptr{Cvoid}, Cint, Cint, Cint, Cint, Cint, Ptr{Cvoid}, Cint, Cint, Cint, Cint, Cint),
                    bp, 0, 0, 0, w, h, px, w, h, dt, 0, 0)
        gdal_ok(err, "GDAL couldn't read band $i of '$name'")
        push!(bands, RasterBand(dt, w, h, px, gdal_get_nodata(bp, dt),
                                gdal_str(ccall((:GDALGetDescription, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), bp)), gdal_metadata(bp),
                                Int(ccall((:GDALGetRasterColorInterpretation, libgdal), Cint, (Ptr{Cvoid},), bp))))
    end
    Raster(w, h, srid, RasterXY(gt[1], gt[4]), RasterXY(gt[2], gt[6]), RasterXY(gt[3], gt[5]), bands, String(name), drv,
           gdal_metadata(ds), isempty(wkt) ? nothing : wkt)
end

# drivers that read other files or the network: not for bytes someone sent
const RASTER_UNSAFE_DRIVERS = Set(["VRT", "GTI", "STACIT", "STACTA", "WMS", "WMTS", "WCS", "DAAS", "PLMOSAIC", "EEDAI", "OGCAPI",
                                   "NGW", "KMLSUPEROVERLAY", "MEM"])
const GDAL_RASTER_DRIVERS = Ref{Union{Nothing,Vector{String}}}(nothing)
"GDAL's raster drivers that read only the file they're given."
gdal_safe_raster_drivers() = (d = GDAL_RASTER_DRIVERS[]; d !== nothing ? d : (GDAL_RASTER_DRIVERS[] = with_gdal() do
    out = String[]
    for i in 0:ccall((:GDALGetDriverCount, libgdal), Cint, ())-1
        d = ccall((:GDALGetDriver, libgdal), Ptr{Cvoid}, (Cint,), i)
        ccall((:GDALGetMetadataItem, libgdal), Ptr{UInt8}, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}), d, "DCAP_RASTER", C_NULL) == C_NULL && continue
        n = gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), d))
        n in RASTER_UNSAFE_DRIVERS || push!(out, n)
    end
    out
end))

"A /vsimem/ file GDAL holds for a raster: removed when the raster is garbage collected (Django's, when it's deleted)."
vsi_unlink(path::String) = (ccall((:VSIUnlink, libgdal), Cint, (Cstring,), path); nothing)
attach_vsimem!(r::Raster, path::String) = (startswith(path, "/vsimem/") && finalizer(_ -> vsi_unlink(path), r); r)

"Open `path` with GDAL's raster drivers (all of them, or `drivers`) and read it whole."
function raster_from_file(path::AbstractString; drivers = nothing, message = nothing)
    p = String(path)
    with_gdal() do
        ds = if drivers === nothing
            ccall((:GDALOpenEx, libgdal), Ptr{Cvoid}, (Cstring, Cuint, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), p, 0x02, C_NULL, C_NULL, C_NULL)
        else
            with_csl(drivers) do dl
                ccall((:GDALOpenEx, libgdal), Ptr{Cvoid}, (Cstring, Cuint, Ptr{Ptr{UInt8}}, Ptr{Cvoid}, Ptr{Cvoid}), p, 0x02, dl, C_NULL, C_NULL)
            end
        end
        ds == C_NULL && throw(RasterError(something(message, "Could not open the datasource at \"$p\" ($(gdal_error()))")))
        try
            attach_vsimem!(raster_read_dataset(ds, p), p)
        finally
            ccall((:GDALClose, libgdal), Cint, (Ptr{Cvoid},), ds)
        end
    end
end

"A raster from a file's bytes (Django's `GDALRaster(bytes)`): put in GDAL's memory as a /vsimem/ file and opened there."
function raster_from_bytes(bytes::AbstractVector{UInt8})
    path = "/vsimem/" * string(Juango.uuid4())
    n = length(bytes)
    with_gdal() do
        buf = ccall((:VSIMalloc, libgdal), Ptr{UInt8}, (Csize_t,), max(n, 1))
        buf == C_NULL && throw(OutOfMemoryError())
        src = Vector{UInt8}(bytes)
        GC.@preserve src unsafe_copyto!(buf, pointer(src), n)
        fp = ccall((:VSIFileFromMemBuffer, libgdal), Ptr{Cvoid}, (Cstring, Ptr{UInt8}, UInt64, Cint), path, buf, n, 1)
        fp == C_NULL && throw(RasterError("Failed creating VSI raster from the input buffer."))
        ccall((:VSIFCloseL, libgdal), Cint, (Ptr{Cvoid},), fp)
    end
    try
        raster_from_file(path; drivers = gdal_safe_raster_drivers(), message = "Failed creating VSI raster from the input buffer.")
    catch
        vsi_unlink(path)
        rethrow()
    end
end

"""
    vsi_buffer(r)

The bytes of a raster held in GDAL's memory (a /vsimem/ one: from bytes, or written to a /vsimem/ name), as Django's
`GDALRaster.vsi_buffer`; nothing for others.
"""
function vsi_buffer(r::Raster)
    startswith(r.name, "/vsimem/") || return nothing
    with_gdal() do
        n = Ref{UInt64}(0)
        p = ccall((:VSIGetMemFileBuffer, libgdal), Ptr{UInt8}, (Cstring, Ref{UInt64}, Cint), r.name, n, 0)
        p == C_NULL ? nothing : copy(unsafe_wrap(Array, p, Int(n[])))
    end
end
"Whether a raster's name is a GDAL virtual path (/vsimem/, /vsizip/, ...): Django's `is_vsi_based`."
is_vsi_based(r::Raster) = startswith(r.name, "/vsi")

"""
Write a raster with GDAL's `driver` to `name` (GDALCreateCopy from a MEM dataset over its pixels, with the driver's
creation `options`), and read it back from there.
"""
function raster_write_file(r::Raster, driver::AbstractString, name::AbstractString, options::Vector{String} = String[])
    isempty(name) && throw(RasterError("A raster with the $driver driver needs a name (its file)."))
    with_mem_dataset(r) do src
        drv = ccall((:GDALGetDriverByName, libgdal), Ptr{Cvoid}, (Cstring,), driver)
        drv == C_NULL && throw(RasterError("Could not initialize GDAL Driver on input: $driver"))
        out = with_csl(options) do opts
            ccall((:GDALCreateCopy, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}, Cint, Ptr{Ptr{UInt8}}, Ptr{Cvoid}, Ptr{Cvoid}),
                  drv, name, src, 0, opts, C_NULL, C_NULL)
        end
        out == C_NULL && throw(RasterError("GDAL couldn't write the raster to '$name' with $driver: $(gdal_error())"))
        ccall((:GDALClose, libgdal), Cint, (Ptr{Cvoid},), out)
    end
    raster_from_file(name)
end

# --- building rasters -----------------------------------------------------------------------------------------------

"A Dict's `srid`: (EPSG code or 0, the WKT to keep when it has none)."
function raster_srid_input(s)
    s isa Integer && return Int(s), nothing
    sr = s isa SpatialReference ? s : SpatialReference(string(s))
    sr.srid !== nothing && return sr.srid, nothing
    something(identify_srid(sr.wkt), 0), sr.wkt
end

function Raster(d::AbstractDict)
    g(k, default = nothing) = haskey(d, k) ? d[k] : haskey(d, Symbol(k)) ? d[Symbol(k)] : default
    driver = raster_driver_name(something(g("driver"), "MEM"))
    (g("width") === nothing || g("height") === nothing) && throw(RasterError("Specify width and height attributes for JSON or dict input."))
    g("srid") === nothing && throw(RasterError("Specify srid for JSON or dict input."))
    dt = Int(g("datatype", 6))
    haskey(RASTER_TYPES, dt) || throw(RasterError("Unsupported raster datatype $dt (1 to 7, 12 to 14: Byte ... Float64, UInt64, Int64, Int8)"))
    w, h = Int(g("width")), Int(g("height"))
    bdefs = collect(something(g("bands"), Any[]))
    n = Int(g("nr_of_bands", length(bdefs)))
    # (#401) the sizes a JSON or Dict asks for, bounded before the bands are made: 60000 × 60000 × 50 would be terabytes
    (w >= 0 && h >= 0 && n >= 0) || throw(RasterError("A raster's width, height and number of bands can't be negative."))
    big(w) * h * max(n, length(bdefs), 1) <= RASTER_MAX_PIXELS ||
        throw(RasterError("A raster of $w × $h × $(max(n, length(bdefs))) is larger than Juango's in-memory limit ($RASTER_MAX_PIXELS pixels)."))
    srid, wkt = try
        raster_srid_input(g("srid"))
    catch e
        e isa Union{SRSException,DataSourceError,ArgumentError} || rethrow()
        throw(RasterError("Invalid srid for a raster: $(repr(g("srid")))"))
    end
    name = string(something(g("name"), driver == "MEM" ? raster_name() : ""))
    r = Raster(w, h, srid, xy(g("origin"), (0.0, 0.0)), xy(g("scale"), (1.0, 1.0)), xy(g("skew"), (0.0, 0.0)),
               RasterBand[], name, "MEM")
    r.srs_wkt = wkt
    T = RASTER_TYPES[dt]
    for i in 1:max(n, length(bdefs))
        bd = i <= length(bdefs) ? bdefs[i] : Dict{String,Any}()
        b(k) = haskey(bd, k) ? bd[k] : haskey(bd, Symbol(k)) ? bd[Symbol(k)] : nothing
        nd = b("nodata_value")
        band = RasterBand(dt, w, h, fill(nd === nothing ? zero(T) : pixel(T, nd), w * h), nd === nothing ? nothing : pixel(T, nd), "")
        push!(r.bands, band)
        b("data") === nothing || band_data!(band, b("data"); offset = b("offset"), size = b("size"), shape = b("shape"))
    end
    driver == "MEM" && return r
    opts = String[uppercase("$k=$v") for (k, v) in something(g("papsz_options"), Dict())]
    raster_write_file(r, driver, name, opts)
end

function Raster(s::AbstractString)
    t = strip(s)
    startswith(t, "{") && return Raster(JSON.parse(t))
    (startswith(t, "/vsi") || isfile(t)) && return raster_from_file(t)
    occursin(r"^(?:[0-9A-Fa-f]{2})+$", t) && length(t) >= 122 && return from_pgraster(t)
    throw(RasterError("Unable to read raster source input \"$t\"."))
end
Raster(bytes::AbstractVector{UInt8}) = raster_from_bytes(bytes)
Raster(r::Raster) = r

"A raster's geotransform (Django's `geotransform`): [origin x, scale x, skew x, origin y, skew y, scale y]."
geotransform(r::Raster) = [r.origin.x, r.scale.x, r.skew.x, r.origin.y, r.skew.y, r.scale.y]
"`set_geotransform!(r, gt)`: sets the origin, scale and skew from 6 numbers (Django's `r.geotransform = gt`)."
function set_geotransform!(r::Raster, gt)
    v = collect(gt)
    (length(v) == 6 && all(x -> x isa Real && !(x isa Bool), v)) || throw(ArgumentError("Geotransform must consist of 6 numeric values."))
    r.origin = RasterXY(v[1], v[4]); r.scale = RasterXY(v[2], v[6]); r.skew = RasterXY(v[3], v[5])
    r
end
"A raster's extent: (xmin, ymin, xmax, ymax), from its origin, scale and size (Django's `extent`)."
function extent(r::Raster)
    xv = r.origin.x + r.scale.x * r.width
    yv = r.origin.y + r.scale.y * r.height
    (min(r.origin.x, xv), min(r.origin.y, yv), max(r.origin.x, xv), max(r.origin.y, yv))
end
"A copy of a raster in memory, with a new name and the MEM driver (its pixels its own)."
function Base.copy(r::Raster)
    Raster(r.width, r.height, r.srid, RasterXY(r.origin.x, r.origin.y), RasterXY(r.scale.x, r.scale.y), RasterXY(r.skew.x, r.skew.y),
           [RasterBand(b.datatype, b.width, b.height, copy(b.pixels), b.nodata_value, b.description, deepcopy(b.metadata), b.colorinterp)
            for b in r.bands], raster_name(), "MEM", deepcopy(r.metadata), r.srs_wkt)
end
"""
    clone(r; name = nothing)

A copy of the raster (Django's `clone()`): in memory with a new name for a MEM raster, else written by its driver to
`name` (by default its name with `_copy.<driver>` added) and read back.
"""
function clone(r::Raster, name = nothing)
    r.driver == "MEM" && return (c = copy(r); name === nothing || (c.name = string(name)); c)
    raster_write_file(r, r.driver, something(name, r.name * "_copy." * r.driver))
end

"A band's datatype: GDAL's number, or its name with `as_string = true` (\"GDT_Byte\")."
datatype(b::RasterBand; as_string::Bool = false) = as_string ? RASTER_TYPE_NAMES[b.datatype] : b.datatype

function band_block(b::RasterBand, offset, size)
    off = offset === nothing ? (0, 0) : (Int(offset[1]), Int(offset[2]))
    sz = size === nothing ? (b.width - off[1], b.height - off[2]) : (Int(size[1]), Int(size[2]))
    any(x -> x <= 0, sz) && throw(ArgumentError("Offset too big for this raster."))
    (sz[1] > b.width || sz[2] > b.height || off[1] + sz[1] > b.width || off[2] + sz[2] > b.height) &&
        throw(ArgumentError("Size is larger than raster."))
    off, sz
end

"""
    band_data(band; offset = (0, 0), size = (width, height))

A band's pixels (Django's `band.data()`): a `height x width` matrix (rows first, as numpy's); `offset` (x, y) and `size`
(width, height) take a block of it.
"""
function band_data(b::RasterBand; offset = nothing, size = nothing)
    (ox, oy), (w, h) = band_block(b, offset, size)
    T = RASTER_TYPES[b.datatype]
    m = Matrix{T}(undef, h, w)
    for r in 1:h, c in 1:w
        m[r, c] = b.pixels[(oy + r - 1) * b.width + ox + c]
    end
    m
end

"""
    band_data!(band, values; offset = (0, 0), size = (width, height), shape = size)

Writes a band's pixels (Django's `band.data(values, offset, size, shape)`, through GDAL's RasterIO): `values` row by
row (a vector, a range, a matrix of `height x width`, or packed bytes of the band's type), for the block at `offset`
(x, y) of `size` (width, height). Values for a smaller `shape` (width, height) are spread over the block, as GDAL's
nearest neighbour (`band_data!(b, [1]; shape = (1, 1))` fills it); fewer values than the shape are padded with zeros.
"""
function band_data!(b::RasterBand, values; offset = nothing, size = nothing, shape = nothing)
    (ox, oy), (w, h) = band_block(b, offset, size)
    sw, sh = shape === nothing ? (w, h) : (Int(shape[1]), Int(shape[2]))
    T = RASTER_TYPES[b.datatype]
    vals = if values isa AbstractMatrix
        vec(permutedims(values))
    elseif values isa Union{Vector{UInt8},Base.CodeUnits} && T !== UInt8
        collect(reinterpret(T, Vector{UInt8}(values)))
    else
        collect(values)
    end
    length(vals) <= sw * sh || throw(ArgumentError("$(length(vals)) values given for a block of $sw x $sh"))
    buf = zeros(T, sw * sh)
    for (i, v) in enumerate(vals)
        buf[i] = pixel(T, v)
    end
    with_mem_dataset(b.width, b.height, [b]) do _, bp
        err = ccall((:GDALRasterIO, libgdal), Cint, (Ptr{Cvoid}, Cint, Cint, Cint, Cint, Cint, Ptr{Cvoid}, Cint, Cint, Cint, Cint, Cint),
                    bp[1], 1, ox, oy, w, h, buf, sw, sh, b.datatype, 0, 0)
        gdal_ok(err, "GDAL couldn't write the band's pixels")
    end
    b
end

"""
    band_statistics(band; approximate = false)

The band's (min, max, mean, std) over its pixels that aren't `nodata_value` (Django's `band.statistics()`, GDAL's
ComputeRasterStatistics; the standard deviation the population's); `(nothing, nothing, nothing, nothing)` when there
are none. `approximate = true` lets GDAL sample the pixels. They're computed each time (`refresh` is accepted).
"""
function band_statistics(b::RasterBand; approximate::Bool = false, refresh::Bool = false)
    with_mem_dataset(b.width, b.height, [b]) do _, bp
        smin, smax, smean, sstd = (Ref{Cdouble}(0) for _ in 1:4)
        err = ccall((:GDALComputeRasterStatistics, libgdal), Cint,
                    (Ptr{Cvoid}, Cint, Ref{Cdouble}, Ref{Cdouble}, Ref{Cdouble}, Ref{Cdouble}, Ptr{Cvoid}, Ptr{Cvoid}),
                    bp[1], approximate, smin, smax, smean, sstd, C_NULL, C_NULL)
        err == 0 ? (smin[], smax[], smean[], sstd[]) : (nothing, nothing, nothing, nothing)
    end
end
band_min(b::RasterBand) = band_statistics(b)[1]
band_max(b::RasterBand) = band_statistics(b)[2]
band_mean(b::RasterBand) = band_statistics(b)[3]
band_std(b::RasterBand) = band_statistics(b)[4]

# --- warp and transform (Django's GDALRaster.warp and .transform: GDALReprojectImage) -------------------------------

const RASTER_RESAMPLING = Dict("NearestNeighbour" => 0, "Bilinear" => 1, "Cubic" => 2, "CubicSpline" => 3, "Lanczos" => 4,
                               "Average" => 5, "Mode" => 6)
resample_alg(s) = haskey(RASTER_RESAMPLING, string(s)) ? RASTER_RESAMPLING[string(s)] :
    throw(ArgumentError("Unknown resampling algorithm $(repr(s)): one of $(join(sort(collect(keys(RASTER_RESAMPLING))), ", "))"))

"""
    warp(r, ds_input = Dict(); resampling = "NearestNeighbour", max_error = 0.0)

The raster reprojected onto another grid (Django's `GDALRaster.warp`, GDAL's ReprojectImage): `ds_input` takes
`Raster`'s Dict keys (`width`, `height`, `srid`, `origin`, `scale`, `skew`, `datatype`, `driver`, `name`,
`papsz_options`), each the raster's own by default; its bands start as their nodata values. The name defaults to the
raster's with `_copy.<driver>`; a driver other than MEM writes the result there. `resampling`: "NearestNeighbour",
"Bilinear", "Cubic", "CubicSpline", "Lanczos", "Average" or "Mode".
"""
function warp(r::Raster, ds_input::AbstractDict = Dict{String,Any}(); resampling = "NearestNeighbour", max_error::Real = 0.0)
    alg = resample_alg(resampling)
    isempty(r.bands) && throw(RasterError("A raster without bands can't be warped."))
    d = Dict{String,Any}(string(k) => v for (k, v) in ds_input)
    get!(d, "width", r.width); get!(d, "height", r.height)
    get!(() -> r.srid != 0 || r.srs_wkt === nothing ? r.srid : r.srs_wkt, d, "srid")
    get!(d, "origin", collect(r.origin)); get!(d, "scale", collect(r.scale)); get!(d, "skew", collect(r.skew))
    driver = raster_driver_name(get(d, "driver", r.driver))
    get!(d, "name", r.name * "_copy." * driver)
    get!(d, "datatype", r.bands[1].datatype)
    d["bands"] = [Dict("nodata_value" => b.nodata_value) for b in r.bands]
    d["driver"] = "MEM"                       # (warped in memory, then written by the driver)
    opts = pop!(d, "papsz_options", Dict())
    target = Raster(d)
    target.name = string(d["name"])
    swkt, twkt = raster_wkt(r), raster_wkt(target)
    with_mem_dataset(r) do src
        with_mem_dataset(target) do dst
            err = ccall((:GDALReprojectImage, libgdal), Cint,
                        (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Cvoid}, Ptr{UInt8}, Cint, Cdouble, Cdouble, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                        src, isempty(swkt) ? C_NULL : pointer(swkt), dst, isempty(twkt) ? C_NULL : pointer(twkt), alg, 0.0, max_error,
                        C_NULL, C_NULL, C_NULL)
            gdal_ok(err, "GDAL couldn't warp the raster")
        end
    end
    driver == "MEM" && return target
    raster_write_file(target, driver, target.name, String[uppercase("$k=$v") for (k, v) in opts])
end

"""
    transform(r::Raster, srs; driver = nothing, name = nothing, resampling = "NearestNeighbour", max_error = 0.0)

The raster in another spatial reference (Django's `GDALRaster.transform`): `srs` an EPSG code, anything
`SpatialReference` reads, or a SpatialReference. GDAL's AutoCreateWarpedVRT finds the target grid, and `warp` fills
it. The same reference (and driver) gives `clone(r, name)`.
"""
function transform(r::Raster, srs; driver = nothing, name = nothing, resampling = "NearestNeighbour", max_error::Real = 0.0)
    alg = resample_alg(resampling)
    target = srs isa SpatialReference ? srs : srs isa Union{Integer,AbstractString} ? SpatialReference(srs) :
        throw(ArgumentError("Transform only accepts SpatialReference, string, and integer objects."))
    swkt = raster_wkt(r)
    same = target.srid !== nothing ? target.srid == r.srid : (!isempty(swkt) && SpatialReference(swkt) == target)
    same && (driver === nothing || raster_driver_name(driver) == r.driver) && return clone(r, name)
    isempty(swkt) && throw(RasterError("The raster has no spatial reference to transform from."))
    dims = with_mem_dataset(r) do src
        vrt = ccall((:GDALAutoCreateWarpedVRT, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Cstring, Cint, Cdouble, Ptr{Cvoid}),
                    src, swkt, target.wkt, alg, max_error, C_NULL)
        vrt == C_NULL && throw(RasterError("GDAL couldn't find the raster's grid in the target reference: $(gdal_error())"))
        try
            gt = zeros(6)
            ccall((:GDALGetGeoTransform, libgdal), Cint, (Ptr{Cvoid}, Ptr{Cdouble}), vrt, gt)
            (Int(ccall((:GDALGetRasterXSize, libgdal), Cint, (Ptr{Cvoid},), vrt)),
             Int(ccall((:GDALGetRasterYSize, libgdal), Cint, (Ptr{Cvoid},), vrt)), gt)
        finally
            ccall((:GDALClose, libgdal), Cint, (Ptr{Cvoid},), vrt)
        end
    end
    w, h, gt = dims
    d = Dict{String,Any}("srid" => something(target.srid, target.wkt), "width" => w, "height" => h,
                         "origin" => [gt[1], gt[4]], "scale" => [gt[2], gt[6]], "skew" => [gt[3], gt[5]])
    driver === nothing || (d["driver"] = driver)
    name === nothing || (d["name"] = name)
    warp(r, d; resampling, max_error)
end

"""
    raster_info(r; options = String[])

GDAL's description of the raster (Django's `GDALRaster.info`, gdalinfo's text; `options` gdalinfo's, e.g. `["-stats"]`):
of its file for a raster with a file driver, else of a MEM dataset over it.
"""
function raster_info(r::Raster; options::Vector{String} = String[])
    info_of(ds) = with_csl(options) do argv
        o = ccall((:GDALInfoOptionsNew, libgdal), Ptr{Cvoid}, (Ptr{Ptr{UInt8}}, Ptr{Cvoid}), argv, C_NULL)
        o == C_NULL && throw(ArgumentError("gdalinfo options GDAL doesn't take: $(join(options, " "))"))
        try
            p = ccall((:GDALInfo, libgdal), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}), ds, o)
            s = gdal_str(p)
            ccall((:VSIFree, libgdal), Cvoid, (Ptr{Cvoid},), p)
            s
        finally
            ccall((:GDALInfoOptionsFree, libgdal), Cvoid, (Ptr{Cvoid},), o)
        end
    end
    if r.driver != "MEM"
        s = with_gdal() do
            ds = ccall((:GDALOpenEx, libgdal), Ptr{Cvoid}, (Cstring, Cuint, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), r.name, 0x02, C_NULL, C_NULL, C_NULL)
            ds == C_NULL && return nothing
            try info_of(ds) finally ccall((:GDALClose, libgdal), Cint, (Ptr{Cvoid},), ds) end
        end
        s === nothing || return s
    end
    with_mem_dataset(info_of, r)
end


# --- PostGIS's raster serialization (Django's pgraster.py) --------------------------------------------------------

"A raster from PostGIS's serialization (hex, as the database gives it, or bytes)."
from_pgraster(hex::AbstractString) = from_pgraster(hex2bytes(hex))
function from_pgraster(bytes::AbstractVector{UInt8})
    io = IOBuffer(bytes)
    endian = read(io, UInt8)
    rd(T) = endian == 1 ? ltoh(read(io, T)) : ntoh(read(io, T))
    rd(UInt16)                                           # (version 0)
    nb = Int(rd(UInt16))
    sx, sy, ox, oy, kx, ky = (rd(Float64) for _ in 1:6)
    srid = Int(rd(Int32)); w = Int(rd(UInt16)); h = Int(rd(UInt16))
    bands = RasterBand[]
    for _ in 1:nb
        flags = read(io, UInt8)
        pt = Int(flags & BANDTYPE_PIXTYPE_MASK)
        haskey(POSTGIS_TO_GDAL, pt) || throw(RasterError("Unsupported PostGIS pixel type $pt"))
        flags & 0x80 != 0 && throw(RasterError("Out-of-database raster bands aren't supported"))
        dt = POSTGIS_TO_GDAL[pt]
        T = RASTER_TYPES[dt]
        ST = pt == 3 ? Int8 : T                          # (8BSI is read as GDAL's Byte, as Django's)
        nd = rd(ST)
        # (#401: the pixels the header announces, there before they're read)
        w * h * sizeof(ST) <= bytesavailable(io) || throw(RasterError("The PostGIS raster's band is shorter than its $w × $h pixels."))
        px = T[pixel(T, ST === T ? rd(ST) : reinterpret(UInt8, rd(ST))) for _ in 1:w*h]
        push!(bands, RasterBand(dt, w, h, px, flags & BANDTYPE_FLAG_HASNODATA != 0 ? (ST === T ? nd : reinterpret(UInt8, nd)) : nothing, ""))
    end
    length(unique(b.datatype for b in bands)) <= 1 || throw(RasterError("Band pixeltypes are not all equal."))
    Raster(w, h, srid, RasterXY(ox, oy), RasterXY(sx, sy), RasterXY(kx, ky), bands, raster_name(), "MEM")
end

"A raster in PostGIS's serialization, as bytes (Django's `to_pgraster`)."
function to_pgraster(r::Raster)
    (r.width > typemax(UInt16) || r.height > typemax(UInt16)) && throw(RasterError("PostGIS rasters are at most 65535 pixels a side"))
    io = IOBuffer()
    write(io, UInt8(1), htol(UInt16(0)), htol(UInt16(length(r.bands))))
    foreach(x -> write(io, htol(Float64(x))), (r.scale.x, r.scale.y, r.origin.x, r.origin.y, r.skew.x, r.skew.y))
    write(io, htol(Int32(r.srid)), htol(UInt16(r.width)), htol(UInt16(r.height)))
    for b in r.bands
        haskey(GDAL_TO_POSTGIS, b.datatype) || throw(RasterError("PostGIS rasters have no $(RASTER_TYPE_NAMES[b.datatype]) pixel type"))
        T = RASTER_TYPES[b.datatype]
        write(io, UInt8(GDAL_TO_POSTGIS[b.datatype] | (b.nodata_value === nothing ? 0 : BANDTYPE_FLAG_HASNODATA)))
        write(io, htol(pixel(T, something(b.nodata_value, 0))))
        for v in b.pixels
            write(io, htol(T(v)))
        end
    end
    take!(io)
end
"A raster as PostGIS's hex serialization (what a raster column takes)."
hexpgraster(r::Raster) = uppercase(bytes2hex(to_pgraster(r)))

# --- RasterField ------------------------------------------------------------------------------------------------

"""
    RasterField(verbose_name = nothing; srid = 4326, spatial_index = true, editable = false, kw...)

A PostGIS raster column (Django's RasterField; PostgreSQL with postgis_raster). Takes a `Raster`, or a Dict or JSON
of one (in-memory only); a raster in another SRID is transformed to the field's by PostGIS. Not editable in forms
unless `editable = true` (as Django's). A GiST index on its convex hull unless `spatial_index = false`.
"""
function RasterField(verbose_name = nothing; srid::Integer = 4326, spatial_index::Bool = true, editable::Bool = false, kw...)
    f = verbose_name === nothing ? Field(:raster; db_index = spatial_index, editable = editable, kw...) :
        Field(:raster; db_index = spatial_index, editable = editable, verbose_name = verbose_name, kw...)
    f.related = (:RASTER, Int(srid), false)
    f
end
raster_of(f::Field) = Symbol("RASTER:", geo_spec(f)[2])
raster_column_type(::DatabaseBackend) =
    throw(ImproperlyConfigured("Raster fields require backends with raster support (PostgreSQL with PostGIS; the current database is $(vendor(backend())))."))
raster_column_type(::PostgresBackend) = "raster"

"A RasterField's value from the database (PostGIS's hex), or as given."
decode_raster(v::Raster) = v
decode_raster(v::AbstractString) = from_pgraster(v)
decode_raster(v::AbstractVector{UInt8}) = from_pgraster(v)

"""
A value assigned to a RasterField as a Raster: a Dict or its JSON must be in memory (Django's message); a string is
also a file's path (or PostGIS's hex) unless `files = false` (a form's input: JSON or hex only).
"""
function to_raster(v; files::Bool = true)
    v isa Raster && return v
    if v isa AbstractDict || (v isa AbstractString && startswith(strip(v), "{"))
        d = v isa AbstractString ? JSON.parse(v) : v
        drv = get(d, "driver", get(d, :driver, "MEM"))
        drv === nothing || raster_driver_name(drv) == "MEM" ||
            throw(RasterError("Only in-memory (MEM) data definitions can be assigned to RasterField (got: '$drv'). " *
                              "Wrap the definition in Raster() to use another driver."))
        return Raster(d)
    end
    if v isa AbstractString
        files || occursin(r"^\s*(?:[0-9A-Fa-f]{2})+\s*$", v) || throw(RasterError("Enter a raster's JSON."))
        return Raster(v)
    end
    throw(RasterError("A RasterField takes a Raster, or a Dict or JSON of one, got $(typeof(v))"))
end
encode_raster(v) = hexpgraster(to_raster(v))
raster_placeholder(f::Field, v) = (v === nothing ? "?" :
    (r = to_raster(v); r.srid == geo_spec(f)[2] || r.srid == 0 ? "CAST(? AS raster)" : "ST_Transform(CAST(? AS raster), $(geo_spec(f)[2]))"))

# --- raster lookups (Django's PostGISOperator.check_raster) --------------------------------------------------------
#
#     rast__contains = geom; rast__1__intersects = (other_raster, 2); geom__intersects = raster; rast__dwithin = (r, 1, 40)
#
# Function lookups take band indices (1-based in the SQL; Django's rast__0__ is band 1, Juango's rast__1__); bounding box
# operators don't. A lookup PostGIS has only for two rasters (or two geometries) gets a raster's polygon (ST_Polygon:
# the pixels that aren't nodata) for the other.

const RASTER_OPS = Dict(   # lookup => (function or operator, :func/:op, raster support: :both, :bilateral or :none)
    "bbcontains" => ("~", :op, :both), "bboverlaps" => ("&&", :op, :both), "contained" => ("@", :op, :both),
    "overlaps_left" => ("&<", :op, :bilateral), "overlaps_right" => ("&>", :op, :bilateral),
    "overlaps_below" => ("&<|", :op, :none), "overlaps_above" => ("|&>", :op, :none), "left" => ("<<", :op, :none),
    "right" => (">>", :op, :none), "strictly_below" => ("<<|", :op, :none), "strictly_above" => ("|>>", :op, :none),
    "same_as" => ("~=", :op, :bilateral), "exact" => ("~=", :op, :bilateral),
    "contains" => ("ST_Contains", :func, :bilateral), "contains_properly" => ("ST_ContainsProperly", :func, :bilateral),
    "coveredby" => ("ST_CoveredBy", :func, :bilateral), "covers" => ("ST_Covers", :func, :bilateral),
    "crosses" => ("ST_Crosses", :func, :none), "disjoint" => ("ST_Disjoint", :func, :bilateral),
    "equals" => ("ST_Equals", :func, :none), "intersects" => ("ST_Intersects", :func, :bilateral),
    "overlaps" => ("ST_Overlaps", :func, :bilateral), "relate" => ("ST_Relate", :func, :none),
    "touches" => ("ST_Touches", :func, :bilateral), "within" => ("ST_Within", :func, :bilateral),
    "dwithin" => ("ST_DWithin", :func, :bilateral))
const RASTER_DISTANCE = ("distance_lt", "distance_lte", "distance_gt", "distance_gte")

band_index(x) = x isa Integer && !(x isa Bool) ? Int(x) :
    throw(TypeError(:raster_lookup, "Band index must be an integer, but got '$(lowercase(string(nameof(typeof(x)))))'.", Integer, x))

"The right-hand side of a lookup with a raster in it: (sql, params, is_raster)."
function raster_rhs(c::SQLCompiler, srid, value)
    if value isa Raster
        return (value.srid == srid ? "CAST(? AS raster)" : "ST_Transform(CAST(? AS raster), $srid)"), Any[hexpgraster(value)], true
    end
    if value isa AbstractString
        t = strip(value)
        g = try
            occursin(r"^[0-9A-Fa-f]+$", t) ? parse_wkb(t; srid = srid) : parse_wkt(t; srid = srid)
        catch err
            err isa Union{ArgumentError,EOFError} || rethrow()
            throw(ArgumentError("Couldn't create spatial object from lookup value '$value'."))
        end
        value = g
    end
    if value isa Geometry
        return (value.srid == srid ? "ST_GeomFromEWKT(?)" : "ST_Transform(ST_GeomFromEWKT(?), $srid)"), Any[ewkt(value)], false
    end
    if value isa Union{F,OuterRef}
        sql, ps = compile_expr(c, value)
        return sql, ps, false
    end
    value isa Expression && return (compile_expr(c, value)..., false)
    throw(ArgumentError("Couldn't create spatial object from lookup value '$value'."))
end

"""
A spatial lookup where either side is a raster: `lhs_raster` when the column is a RasterField, `band` its band index
(rast__1__contains) or `nothing`.
"""
function raster_lookup(c::SQLCompiler, f::Field, col, lookup, value, band, lhs_raster::Bool)
    (lookup == "exact" && value === nothing || lookup == "isnull") && return nothing
    lookup == "isvalid" && lhs_raster &&
        throw(TypeError(Symbol("IsValid function requires a GeometryField in position 1, got RasterField."), Field, f))
    srid = geo_spec(f)[2]
    geog = !lhs_raster && geo_spec(f)[3]
    isdist = lookup in RASTER_DISTANCE
    (haskey(RASTER_OPS, lookup) || isdist) || throw(LookupError("'$lookup' isn't a lookup for rasters"))
    # the value: a raster or geometry, then (as Django's process_rhs_params) a band index, a distance, a pattern or
    # "spheroid". A band index in the path (rast__0__) is 0-based, as Django's (band 1 in the SQL); one in the tuple
    # goes to PostGIS as given (1-based), as Django's does.
    args = value isa Tuple ? collect(Any, value) : Any[value]
    isempty(args) && throw(ArgumentError("'$lookup' needs a value"))
    spatial = popfirst!(args)
    kind, rsupport = isdist || lookup == "dwithin" ? (:func, lookup == "dwithin" ? :bilateral : :none) : RASTER_OPS[lookup][2:3]
    band_lhs = band_rhs = nothing
    lband() = band === nothing ? 1 : band_index(band) + 1
    if isdist || lookup == "dwithin"
        1 <= length(args) <= 3 || throw(ArgumentError("2, 3, or 4-element tuple required for '$lookup' lookup."))
        length(args) == 3 && args[3] != "spheroid" &&
            throw(ArgumentError("For 4-element tuples the last argument must be the 'spheroid' directive."))
        if length(args) > 1 && args[2] != "spheroid"
            band_lhs = lband(); band_rhs = popfirst!(args)
        end
    elseif !isempty(args)
        if length(args) == (lookup == "relate" ? 2 : 1)
            band_lhs = lband(); band_rhs = popfirst!(args)
        elseif length(args) > 1
            throw(ArgumentError("Tuple too long for lookup $lookup."))
        end
    elseif band !== nothing
        band_lhs = lband(); band_rhs = 1
    end
    spheroid = !isempty(args) && args[end] == "spheroid"
    rsql, rps, rhs_raster = raster_rhs(c, srid, spatial)
    lsql = geog ? "CAST($col AS geometry)" : col
    for (b, isr, side) in ((band_lhs, lhs_raster, :l), (band_rhs, rhs_raster, :r))
        (b === nothing || !isr) && continue
        bi = band_index(b)
        kind === :op && throw(ArgumentError("Band indices are not allowed for this operator, it works on bbox only."))
        side === :l ? (lsql *= ", $bi") : (rsql *= ", $bi")
    end
    # rasters to polygons where PostGIS takes only geometries (or only rasters on both sides)
    if rsupport === :none || spheroid
        lhs_raster && (lsql = "ST_Polygon($lsql)")
        rhs_raster && (rsql = "ST_Polygon($rsql)")
    elseif rsupport === :bilateral && lhs_raster != rhs_raster
        lhs_raster ? (lsql = "ST_Polygon($lsql)") : (rsql = "ST_Polygon($rsql)")
    end
    ps = copy(rps)
    if kind === :op
        return "$lsql $(RASTER_OPS[lookup][1]) $rsql", ps
    end
    if lookup == "relate"
        isempty(args) && throw(ArgumentError("relate takes (geometry or raster, pattern), got $(repr(value))"))
        pat = args[1]
        (pat isa AbstractString && occursin(r"^[012TF*]{9}$"i, pat)) || throw(ArgumentError("Invalid intersection matrix pattern \"$pat\"."))
        return "ST_Relate($lsql, $rsql, ?)", push!(ps, String(pat))
    end
    if isdist || lookup == "dwithin"
        d = args[1]
        geodetic = srid_is_geodetic(srid)
        dsql, dps = d isa Expression ? compile_expr(c, d) :
            d isa D ? (geo_literal(geodetic ? d.m : d.m / srid_info(srid)[2]), Any[]) :
            d isa Real ? (geo_literal(d), Any[]) :
            throw(ArgumentError("'$lookup' takes a distance (D(km = 5), a number or an expression), got $(repr(d))"))
        append!(ps, dps)
        if lookup == "dwithin"
            # (a raster's dwithin is in its units; a geodetic one with a D, on the sphere through geography, as Django's)
            if geodetic && d isa D
                l = lhs_raster ? (occursin("ST_Polygon", lsql) ? lsql : "ST_Polygon($lsql)") : lsql
                r = rhs_raster ? (occursin("ST_Polygon", rsql) ? rsql : "ST_Polygon($rsql)") : rsql
                return "ST_DWithin(CAST($l AS geography), CAST($r AS geography), $dsql)", ps
            end
            return "ST_DWithin($lsql, $rsql, $dsql)", ps
        end
        op = Dict("distance_lt" => "<", "distance_lte" => "<=", "distance_gt" => ">", "distance_gte" => ">=")[lookup]
        lhs = geodetic ? (spheroid ? "ST_DistanceSpheroid($lsql, $rsql, $WGS84_SPHEROID)" : "ST_DistanceSphere($lsql, $rsql)") :
              "ST_Distance($lsql, $rsql)"
        return "$lhs $op $dsql", ps
    end
    "$(RASTER_OPS[lookup][1])($lsql, $rsql)", ps
end


# --- the raster field kind: core's hooks (db/fieldkinds.jl) ---
register_field_kind!(:raster)
kind_to_db(::Val{:raster}, f, v) = encode_raster(v)
kind_from_db(::Val{:raster}, f, v) = decode_raster(v)
kind_column_of(::Val{:raster}, f) = raster_of(f)
kind_column_type(b, ::Val{:raster}, of) = raster_column_type(b)
# a raster's spatial index is on its convex hull (Django's PostGIS schema editor's)
kind_index_sql(b, ::Val{:raster}, table, c, ine) =
    ["CREATE INDEX $ine$(quote_name(b, index_name(table, c))) ON $(quote_name(b, table)) USING GIST (ST_ConvexHull($(quote_name(b, c.name))))"]
kind_placeholder(::Val{:raster}, f, v) = raster_placeholder(f, v)
kind_lookup(::Val{:raster}, c, f, col, lookup, value) = raster_lookup(c, f, col, lookup, value, nothing, true)
# rast__0__contains: a band (0-based, as Django's RasterBandTransform)
kind_path_lookup(::Val{:raster}, c, f, col, rest, lookup, value) =
    length(rest) == 1 && all(isdigit, rest[1]) ? raster_lookup(c, f, col, lookup, value, parse(Int, rest[1]), true) : NOTFOUND
kind_serial_value(::Val{:raster}, f, v) = hexpgraster(to_raster(v))
# (an editable RasterField: a raster's JSON, as Django's GDALRaster takes)
function kind_form_value(::Val{:raster}, fld, s)
    try
        return to_raster(s; files = false), nothing
    catch e
        e isa Union{RasterError,ArgumentError} || rethrow()
        return nothing, [field_message(fld, "invalid", gettext("Enter a valid raster."))]
    end
end

"""
    set_metadata!(raster_or_band, Dict("DEFAULT" => Dict("OWNER" => "me", "OLD" => nothing)))

Set metadata items (Django's `GDALRaster.metadata = ...`, `GDALBand.metadata = ...`): by domain (\"DEFAULT\", ...), each
item set, or removed when its value is `nothing`; other items and domains are kept. `r.metadata` reads it.
"""
function set_metadata!(x::Union{Raster,RasterBand}, value::AbstractDict)
    for (domain, items) in value
        d = get!(Dict{String,String}, x.metadata, string(domain))
        for (k, v) in items
            v === nothing || v == "" ? delete!(d, string(k)) : (d[string(k)] = string(v))
        end
    end
    x
end
"A band's number of pixels, width × height (Django's `GDALBand.pixel_count`)."
pixel_count(b::RasterBand) = b.width * b.height
const GDAL_COLOR_INTERPS = ("GCI_Undefined", "GCI_GrayIndex", "GCI_PaletteIndex", "GCI_RedBand", "GCI_GreenBand", "GCI_BlueBand",
                            "GCI_AlphaBand", "GCI_HueBand", "GCI_SaturationBand", "GCI_LightnessBand", "GCI_CyanBand", "GCI_MagentaBand",
                            "GCI_YellowBand", "GCI_BlackBand", "GCI_YCbCr_YBand", "GCI_YCbCr_CbBand", "GCI_YCbCr_CrBand")
"""
    color_interp(band; as_string = false)

A band's colour interpretation (Django's `GDALBand.color_interp`): GDAL's number, or its name with `as_string`
("GCI_GrayIndex"). A band Juango makes has none (0, "GCI_Undefined"); a file's is what GDAL reads.
"""
color_interp(b::RasterBand; as_string::Bool = false) =
    as_string ? (0 <= b.colorinterp < length(GDAL_COLOR_INTERPS) ? GDAL_COLOR_INTERPS[b.colorinterp + 1] : "GCI_Undefined") : b.colorinterp
