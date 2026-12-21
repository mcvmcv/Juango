# --- GDAL/OGR (GDAL_jll's C API): reading vector data sources, as Django's gdal.DataSource does --------------------
#
# GDAL opens the file and Juango reads every layer into its Layer and Feature values: each layer's name, geometry
# type, fields (name, OGR type, width, precision), spatial reference (GDAL's WKT, its EPSG code by PROJ), and each
# feature's fid, field values and geometry (as ISO WKB, read into Juango's geometry values). GDAL_jll directly rather
# than ArchGDAL.jl: ArchGDAL brings ImageCore, Tables and DiskArrays along, and its geometry and feature types would
# only be converted to Juango's here.

using GDAL_jll: libgdal

const GDAL_LOCK = ReentrantLock()
const GDAL_READY = Ref(false)
gdal_reset!() = (GDAL_READY[] = false; GDAL_VECTOR_DRIVERS[] = nothing; GDAL_RASTER_DRIVERS[] = nothing; nothing)

"Register GDAL's drivers (once), with GDAL's messages kept off stderr and without network access."
function gdal_init()
    GDAL_READY[] && return
    ccall((:GDALAllRegister, libgdal), Cvoid, ())
    ccall((:CPLSetErrorHandler, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), cglobal((:CPLQuietErrorHandler, libgdal)))
    for (k, v) in ("GDAL_HTTP_TIMEOUT" => "1", "CPL_VSIL_CURL_ALLOWED_EXTENSIONS" => "none", "GDAL_DISABLE_READDIR_ON_OPEN" => "NO",
                   "PROJ_NETWORK" => "OFF", "OGR_GEOJSON_MAX_OBJ_SIZE" => "200")
        ccall((:CPLSetConfigOption, libgdal), Cvoid, (Cstring, Cstring), k, v)
    end
    GDAL_READY[] = true
end
"`f()` under GDAL's lock, its drivers registered and its last error cleared."
function with_gdal(f)
    lock(GDAL_LOCK)
    try
        gdal_init()
        ccall((:CPLErrorReset, libgdal), Cvoid, ())
        f()
    finally
        unlock(GDAL_LOCK)
    end
end
"GDAL's last error message (\"\" when none)."
gdal_error() = (m = ccall((:CPLGetLastErrorMsg, libgdal), Ptr{UInt8}, ()); m == C_NULL ? "" : unsafe_string(m))
gdal_str(p::Ptr{UInt8}) = p == C_NULL ? "" : unsafe_string(p)

const OGR_FIELD_TYPES = Dict(0 => :OFTInteger, 1 => :OFTIntegerList, 2 => :OFTReal, 3 => :OFTRealList, 4 => :OFTString, 5 => :OFTStringList,
                             6 => :OFTWideString, 7 => :OFTWideStringList, 8 => :OFTBinary, 9 => :OFTDate, 10 => :OFTTime,
                             11 => :OFTDateTime, 12 => :OFTInteger64, 13 => :OFTInteger64List)
const OGR_TYPE_NAMES = Dict(0 => "UNKNOWN", 1 => "POINT", 2 => "LINESTRING", 3 => "POLYGON", 4 => "MULTIPOINT", 5 => "MULTILINESTRING",
                            6 => "MULTIPOLYGON", 7 => "GEOMETRYCOLLECTION", 8 => "CIRCULARSTRING", 9 => "COMPOUNDCURVE", 10 => "CURVEPOLYGON",
                            11 => "MULTICURVE", 12 => "MULTISURFACE", 100 => "NONE")

"A feature's value for field `i` of OGR type `t`: nothing when unset or null; strings decoded with `decode`."
function ogr_value(f::Ptr{Cvoid}, i::Integer, t::Symbol, decode)
    ccall((:OGR_F_IsFieldSetAndNotNull, libgdal), Cint, (Ptr{Cvoid}, Cint), f, i) == 0 && return nothing
    if t in (:OFTInteger, :OFTInteger64)
        return Int(ccall((:OGR_F_GetFieldAsInteger64, libgdal), Int64, (Ptr{Cvoid}, Cint), f, i))
    elseif t === :OFTReal
        return ccall((:OGR_F_GetFieldAsDouble, libgdal), Cdouble, (Ptr{Cvoid}, Cint), f, i)
    elseif t in (:OFTDate, :OFTTime, :OFTDateTime)
        y, mo, d, h, mi, tz = (Ref{Cint}(0) for _ in 1:6)
        s = Ref{Cfloat}(0)
        ccall((:OGR_F_GetFieldAsDateTimeEx, libgdal), Cint, (Ptr{Cvoid}, Cint, Ref{Cint}, Ref{Cint}, Ref{Cint}, Ref{Cint}, Ref{Cint}, Ref{Cfloat}, Ref{Cint}),
              f, i, y, mo, d, h, mi, s, tz) == 0 && return nothing
        sec = floor(Int, s[]); ms = round(Int, (s[] - sec) * 1000)
        t === :OFTDate && return Date(y[], mo[], d[])
        t === :OFTTime && return Time(h[], mi[], sec, ms)
        dt = DateTime(y[], mo[], d[], h[], mi[], sec, ms)
        # (OGR's time zone flag: 100 is UTC, 100 ± 4n is n quarter hours off it: brought to UTC, as before)
        tz[] > 1 && tz[] != 100 && (dt -= Minute(15 * (tz[] - 100)))
        return dt
    elseif t === :OFTBinary
        n = Ref{Cint}(0)
        p = ccall((:OGR_F_GetFieldAsBinary, libgdal), Ptr{UInt8}, (Ptr{Cvoid}, Cint, Ref{Cint}), f, i, n)
        return p == C_NULL ? UInt8[] : copy(unsafe_wrap(Array, p, n[]))
    end
    s = ccall((:OGR_F_GetFieldAsString, libgdal), Ptr{UInt8}, (Ptr{Cvoid}, Cint), f, i)
    s == C_NULL ? nothing : decode(codeunits(unsafe_string(s)))
end

"A feature's geometry as a Juango geometry in `srid` (ISO WKB from OGR), or nothing."
function ogr_geometry(f::Ptr{Cvoid}, srid::Int)
    g = ccall((:OGR_F_GetGeometryRef, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), f)
    g == C_NULL && return nothing
    ccall((:OGR_G_IsEmpty, libgdal), Cint, (Ptr{Cvoid},), g) != 0 &&
        ccall((:OGR_G_GetGeometryType, libgdal), UInt32, (Ptr{Cvoid},), g) & 0xff == 1 && return nothing    # (a shapefile's null shape)
    n = ccall((:OGR_G_WkbSizeEx, libgdal), Csize_t, (Ptr{Cvoid},), g)
    buf = Vector{UInt8}(undef, n)
    ccall((:OGR_G_ExportToIsoWkb, libgdal), Cint, (Ptr{Cvoid}, Cint, Ptr{UInt8}), g, 1, buf) == 0 ||
        throw(DataSourceError("OGR couldn't write a geometry as WKB: $(gdal_error())"))
    parse_wkb(buf; srid = srid)
end

"A layer's spatial reference as GDAL's WKT1, or nothing."
function ogr_layer_wkt(l::Ptr{Cvoid})
    srs = ccall((:OGR_L_GetSpatialRef, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), l)
    srs == C_NULL && return nothing
    out = Ref{Ptr{UInt8}}(C_NULL)
    ccall((:OSRExportToWkt, libgdal), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}), srs, out) == 0 || return nothing
    w = gdal_str(out[])
    ccall((:VSIFree, libgdal), Cvoid, (Ptr{Cvoid},), out[])
    isempty(w) ? nothing : w
end

"One of GDAL's layers read into a Layer: its fields, spatial reference and every feature."
function ogr_read_layer(l::Ptr{Cvoid}, decode)
    name = gdal_str(ccall((:OGR_L_GetName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), l))
    gt = ccall((:OGR_L_GetGeomType, libgdal), UInt32, (Ptr{Cvoid},), l)
    flat = Int(ccall((:OGR_GT_Flatten, libgdal), UInt32, (UInt32,), gt))
    z = ccall((:OGR_GT_HasZ, libgdal), Cint, (UInt32,), gt) != 0
    defn = ccall((:OGR_L_GetLayerDefn, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), l)
    nf = ccall((:OGR_FD_GetFieldCount, libgdal), Cint, (Ptr{Cvoid},), defn)
    defs = OGRFieldDef[]
    for i in 0:nf-1
        fd = ccall((:OGR_FD_GetFieldDefn, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cint), defn, i)
        push!(defs, OGRFieldDef(decode(codeunits(gdal_str(ccall((:OGR_Fld_GetNameRef, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), fd)))),
                                get(OGR_FIELD_TYPES, Int(ccall((:OGR_Fld_GetType, libgdal), Cint, (Ptr{Cvoid},), fd)), :OFTString),
                                Int(ccall((:OGR_Fld_GetWidth, libgdal), Cint, (Ptr{Cvoid},), fd)),
                                Int(ccall((:OGR_Fld_GetPrecision, libgdal), Cint, (Ptr{Cvoid},), fd))))
    end
    wkt = ogr_layer_wkt(l)
    srid = wkt === nothing ? nothing : identify_srid(wkt)
    feats = Feature[]
    ccall((:OGR_L_ResetReading, libgdal), Cvoid, (Ptr{Cvoid},), l)
    while (f = ccall((:OGR_L_GetNextFeature, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), l)) != C_NULL
        try
            vals = Any[ogr_value(f, i - 1, defs[i].type, decode) for i in eachindex(defs)]
            fid = Int(ccall((:OGR_F_GetFID, libgdal), Int64, (Ptr{Cvoid},), f))
            push!(feats, Feature(fid, defs, vals, ogr_geometry(f, something(srid, 0))))
        finally
            ccall((:OGR_F_Destroy, libgdal), Cvoid, (Ptr{Cvoid},), f)
        end
    end
    msg = gdal_error()
    isempty(msg) || ccall((:CPLGetLastErrorType, libgdal), Cint, ()) < 3 || throw(DataSourceError("GDAL couldn't read layer '$name': $msg"))
    Layer(name, get(OGR_TYPE_NAMES, flat, "UNKNOWN"), z, defs, wkt, srid, feats, nothing)
end

"""
A data source GDAL opens as vector data, read whole: (its driver's short name, its layers). `path` may be a
GDAL virtual path (/vsizip/...).
"""
function gdal_read_vector(path::AbstractString, decode; vrt::Bool = false)
    # (OGR's VRT driver only for a .vrt, which vrt_check has looked at: a file of another name is never read as one)
    drivers = filter(d -> vrt || d != "OGR_VRT", gdal_vector_drivers())
    with_gdal() do
        dptrs = Ptr{UInt8}[pointer(d) for d in drivers]; push!(dptrs, C_NULL)
        ds = GC.@preserve drivers ccall((:GDALOpenEx, libgdal), Ptr{Cvoid}, (Cstring, Cuint, Ptr{Ptr{UInt8}}, Ptr{Cvoid}, Ptr{Cvoid}),
                   path, 0x04, dptrs, C_NULL, C_NULL)            # (GDAL_OF_VECTOR, read-only)
        ds == C_NULL && throw(DataSourceError("Could not open the datasource at '$path'" * (isempty(gdal_error()) ? "" : ": " * gdal_error())))
        try
            drv = gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},),
                                 ccall((:GDALGetDatasetDriver, libgdal), Ptr{Cvoid}, (Ptr{Cvoid},), ds)))
            n = ccall((:GDALDatasetGetLayerCount, libgdal), Cint, (Ptr{Cvoid},), ds)
            layers = Layer[ogr_read_layer(ccall((:GDALDatasetGetLayer, libgdal), Ptr{Cvoid}, (Ptr{Cvoid}, Cint), ds, i), decode) for i in 0:n-1]
            drv, layers
        finally
            ccall((:GDALClose, libgdal), Cint, (Ptr{Cvoid},), ds)
        end
    end
end

"The names of GDAL's vector drivers (Django's `Driver` lists these)."
gdal_vector_drivers() = (d = GDAL_VECTOR_DRIVERS[]; d !== nothing ? d : (GDAL_VECTOR_DRIVERS[] = gdal_list_vector_drivers()))
const GDAL_VECTOR_DRIVERS = Ref{Union{Nothing,Vector{String}}}(nothing)
gdal_list_vector_drivers() = with_gdal() do
    n = ccall((:GDALGetDriverCount, libgdal), Cint, ())
    out = String[]
    for i in 0:n-1
        d = ccall((:GDALGetDriver, libgdal), Ptr{Cvoid}, (Cint,), i)
        v = ccall((:GDALGetMetadataItem, libgdal), Ptr{UInt8}, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}), d, "DCAP_VECTOR", C_NULL)
        v == C_NULL || push!(out, gdal_str(ccall((:GDALGetDriverShortName, libgdal), Ptr{UInt8}, (Ptr{Cvoid},), d)))
    end
    out
end

# --- OGR's VRT: the checks Juango makes before GDAL reads one (#403) ------------------------------------------------

realpath_or(p) = try realpath(p) catch; normpath(p) end
"""
Refuse a .vrt that would read outside its own directory (a VRT someone supplied can't read any file on the server, as
GDAL's would), a SrcSQL (a database), or a VRT leading back to itself; VRTs nested in it are checked too.
"""
function vrt_check(path::AbstractString, open_ = Set{String}())
    me = realpath_or(abspath(path))
    me in open_ && throw(DataSourceError("'$path' is a VRT already being read (a cycle)"))
    length(open_) >= 8 && throw(DataSourceError("VRTs nested more than 8 deep"))
    push!(open_, me)
    root = try
        parse_xml(read(path, String))
    catch e
        throw(DataSourceError("Could not parse '$path' as VRT: $(sprint(showerror, e))"))
    end
    root.tag == "OGRVRTDataSource" || throw(DataSourceError("'$path' isn't an OGRVRTDataSource"))
    dir = dirname(abspath(path))
    for e in xml_elements(root, "OGRVRTLayer")
        name = get(e.attrs, "name", "?")
        isempty(xml_elements(e, "SrcSQL")) || throw(DataSourceError("VRT layer '$name': SrcSQL needs a database (Juango reads files)"))
        for srcel in xml_elements(e, "SrcDataSource")
            src = String(strip(xml_text(srcel)))
            get(srcel.attrs, "relativeToVRT", "0") in ("1", "true", "TRUE", "yes", "YES") && (src = joinpath(dir, src))
            real = realpath_or(abspath(src))
            rootdir = realpath_or(dir)
            (real == rootdir || startswith(real, rootdir * "/")) ||
                throw(DataSourceError("VRT layer '$name': its SrcDataSource '$src' is outside the VRT's directory"))
            real in open_ && throw(DataSourceError("VRT layer '$name': its SrcDataSource '$src' is a VRT already being read (a cycle)"))
            lowercase(splitext(src)[2]) == ".vrt" && isfile(src) && vrt_check(src, open_)
        end
    end
    delete!(open_, me)
    nothing
end
