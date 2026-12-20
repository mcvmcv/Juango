# --- rasters (Django's GDALRaster and RasterField, in plain Julia) -------------------------------------------------
#
#     r = Raster(Dict("srid" => 4326, "width" => 5, "height" => 5, "origin" => [0, 0], "scale" => [-1, 1],
#                     "bands" => [Dict("data" => 0:24, "nodata_value" => 99)]))
#     r.width, r.srid, r.origin.x, r.scale.y; geotransform(r); extent(r)
#     band_data(r.bands[1])                    # a height x width matrix (numpy's shape)
#     band_data!(r.bands[1], [1, 2, 3, 4]; offset = (1, 1), size = (2, 2))
#     r.bands[1].nodata_value = 0; band_statistics(r.bands[1])
#
#     @model struct Elevation
#         rast = RasterField(srid = 4326)   # PostGIS's raster type (postgis_raster)
#     end
#     filter(objects(Elevation); rast__intersects = Point(1, 2)); filter(...; rast__1__contains = (r, 1))
#
# Rasters are in memory (GDAL's MEM driver): built from a Dict or its JSON, or PostGIS's raster serialization (what
# the database gives). Juango reads no raster files (GeoTIFF etc.: that's libgdal's), and transforms a raster to
# another SRID through PostGIS (ST_Transform, as when it is saved to a RasterField in another SRID).

"Raised for a bad raster definition (Django's GDALException)."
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
const RASTER_TYPES = Dict{Int,DataType}(1 => UInt8, 2 => UInt16, 3 => Int16, 4 => UInt32, 5 => Int32, 6 => Float32, 7 => Float64)
const RASTER_TYPE_NAMES = Dict(1 => "GDT_Byte", 2 => "GDT_UInt16", 3 => "GDT_Int16", 4 => "GDT_UInt32", 5 => "GDT_Int32",
                               6 => "GDT_Float32", 7 => "GDT_Float64")
const GDAL_TO_POSTGIS = Dict(1 => 4, 2 => 6, 3 => 5, 4 => 8, 5 => 7, 6 => 10, 7 => 11)
const POSTGIS_TO_GDAL = Dict(0 => 1, 1 => 1, 2 => 1, 3 => 1, 4 => 1, 5 => 3, 6 => 2, 7 => 5, 8 => 4, 10 => 6, 11 => 7)
const BANDTYPE_PIXTYPE_MASK = 0x0f
const BANDTYPE_FLAG_HASNODATA = 0x40

"""
A raster's band (Django's GDALBand): `width`, `height`, `datatype` (GDAL's number: 1 Byte ... 7 Float64) and
`nodata_value` (settable; `nothing` for none). `band_data(band)` reads its pixels, `band_data!(band, values)` writes them.
"""
mutable struct RasterBand
    datatype::Int
    width::Int
    height::Int
    pixels::Vector                    # row by row, as GDAL and PostGIS hold them
    nodata_value::Union{Nothing,Real}
    description::String
    metadata::Dict{String,Dict{String,String}}
end
RasterBand(dt, w, h, px, nd, desc) = RasterBand(dt, w, h, px, nd, desc, Dict{String,Dict{String,String}}())

"""
    Raster(Dict("srid" => 4326, "width" => 5, "height" => 5, "bands" => [Dict("data" => 0:24)], ...))
    Raster(json_string); Raster(postgis_hex)

An in-memory raster (Django's GDALRaster): `width`, `height`, `srid`, `origin`, `scale`, `skew` (x/y pairs, settable:
`r.origin.x = 3`), `bands`, `name`, `driver` ("MEM"). A Dict takes Django's keys: `srid`, `width` and `height`
(required), `datatype` (6, Float32), `origin`, `scale`, `skew`, `nr_of_bands`, `name`, `driver`, and `bands`, each with
`data`, `nodata_value`, `offset`, `size`, `shape`.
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
end
# (an in-memory raster's metadata, as GDAL's MEM driver gives it)
Raster(w, h, srid, origin, scale, skew, bands, name, driver) =
    Raster(w, h, srid, origin, scale, skew, bands, name, driver, Dict("IMAGE_STRUCTURE" => Dict("INTERLEAVE" => "BAND")))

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

# (#401) the most pixels (width × height × bands) a raster may have: Juango's rasters are in memory
const RASTER_MAX_PIXELS = 200_000_000

function Raster(d::AbstractDict)
    g(k, default = nothing) = haskey(d, k) ? d[k] : haskey(d, Symbol(k)) ? d[Symbol(k)] : default
    driver = g("driver", "MEM")
    driver isa Integer && (driver = "MEM")             # (Django takes a driver's index; MEM is Juango's one)
    uppercase(string(driver)) == "MEM" ||
        throw(RasterError("Juango's rasters are in memory: the '$driver' driver isn't supported (no GDAL)"))
    (g("width") === nothing || g("height") === nothing) && throw(RasterError("Specify width and height attributes for JSON or dict input."))
    g("srid") === nothing && throw(RasterError("Specify srid for JSON or dict input."))
    dt = Int(g("datatype", 6))
    haskey(RASTER_TYPES, dt) || throw(RasterError("Unsupported raster datatype $dt (1 to 7: Byte ... Float64)"))
    w, h = Int(g("width")), Int(g("height"))
    bdefs = collect(something(g("bands"), Any[]))
    n = Int(g("nr_of_bands", length(bdefs)))
    # (#401) the sizes a JSON or Dict asks for, bounded before the bands are made: 60000 × 60000 × 50 would be terabytes
    (w >= 0 && h >= 0 && n >= 0) || throw(RasterError("A raster's width, height and number of bands can't be negative."))
    big(w) * h * max(n, length(bdefs), 1) <= RASTER_MAX_PIXELS ||
        throw(RasterError("A raster of $w × $h × $(max(n, length(bdefs))) is larger than Juango's in-memory limit ($RASTER_MAX_PIXELS pixels)."))
    r = Raster(w, h, Int(g("srid")), xy(g("origin"), (0.0, 0.0)), xy(g("scale"), (1.0, 1.0)), xy(g("skew"), (0.0, 0.0)),
               RasterBand[], string(something(g("name"), raster_name())), "MEM")
    T = RASTER_TYPES[dt]
    for i in 1:max(n, length(bdefs))
        bd = i <= length(bdefs) ? bdefs[i] : Dict{String,Any}()
        b(k) = haskey(bd, k) ? bd[k] : haskey(bd, Symbol(k)) ? bd[Symbol(k)] : nothing
        nd = b("nodata_value")
        band = RasterBand(dt, w, h, fill(nd === nothing ? zero(T) : pixel(T, nd), w * h), nd === nothing ? nothing : pixel(T, nd), "")
        push!(r.bands, band)
        b("data") === nothing || band_data!(band, b("data"); offset = b("offset"), size = b("size"), shape = b("shape"))
    end
    r
end

function Raster(s::AbstractString)
    t = strip(s)
    startswith(t, "{") && return Raster(JSON.parse(t))
    occursin(r"^[0-9A-Fa-f]+$", t) && return from_pgraster(t)
    throw(RasterError("Juango reads rasters from a Dict, its JSON or PostGIS's raster format, not files: $(repr(first(t, 80)))"))
end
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
"A copy of a raster, with a new name (Django's `clone()`)."
function Base.copy(r::Raster)
    Raster(r.width, r.height, r.srid, RasterXY(r.origin.x, r.origin.y), RasterXY(r.scale.x, r.scale.y), RasterXY(r.skew.x, r.skew.y),
           [RasterBand(b.datatype, b.width, b.height, copy(b.pixels), b.nodata_value, b.description, deepcopy(b.metadata)) for b in r.bands],
           raster_name(), r.driver, deepcopy(r.metadata))
end
clone(r::Raster) = copy(r)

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

Writes a band's pixels (Django's `band.data(values, offset, size, shape)`): `values` row by row (a vector, a range, a
matrix of `height x width`, or packed bytes of the band's type), for the block at `offset` (x, y) of `size` (width,
height). Values for a smaller `shape` (width, height) are spread over the block (`band_data!(b, [1]; shape = (1, 1))` fills it).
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
    length(vals) == sw * sh || throw(ArgumentError("$(length(vals)) values given for a block of $sw x $sh"))
    for r in 0:h-1, c in 0:w-1
        v = vals[div(r * sh, h) * sw + div(c * sw, w) + 1]
        b.pixels[(oy + r) * b.width + ox + c + 1] = pixel(T, v)
    end
    b
end

"""
    band_statistics(band)

The band's (min, max, mean, std) over its pixels that aren't `nodata_value` (Django's `band.statistics()`; the standard
deviation the population's); `(nothing, nothing, nothing, nothing)` when there are none.
"""
function band_statistics(b::RasterBand; approximate::Bool = false, refresh::Bool = false)
    nd = b.nodata_value
    vs = Float64[Float64(v) for v in b.pixels if nd === nothing || v != nd]
    isempty(vs) && return (nothing, nothing, nothing, nothing)
    m = sum(vs) / length(vs)
    (minimum(vs), maximum(vs), m, sqrt(sum((v - m)^2 for v in vs) / length(vs)))
end
band_min(b::RasterBand) = band_statistics(b)[1]
band_max(b::RasterBand) = band_statistics(b)[2]
band_mean(b::RasterBand) = band_statistics(b)[3]
band_std(b::RasterBand) = band_statistics(b)[4]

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

"A value assigned to a RasterField as a Raster: a Dict or its JSON must be in memory (Django's message)."
function to_raster(v)
    v isa Raster && return v
    if v isa AbstractDict || (v isa AbstractString && startswith(strip(v), "{"))
        d = v isa AbstractString ? JSON.parse(v) : v
        drv = get(d, "driver", get(d, :driver, "MEM"))
        drv isa Integer || uppercase(string(drv)) == "MEM" ||
            throw(RasterError("Only in-memory (MEM) data definitions can be assigned to RasterField (got: '$drv'). " *
                              "Wrap the definition in Raster() to use another driver."))
        return Raster(d)
    end
    v isa AbstractString && return Raster(v)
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
        return to_raster(s), nothing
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
const GDAL_COLOR_INTERPS = ("GCI_Undefined", "GCI_GrayIndex", "GCI_PaletteIndex", "GCI_RedBand", "GCI_GreenBand", "GCI_BlueBand", "GCI_AlphaBand")
"""
    color_interp(band; as_string = false)

A band's colour interpretation (Django's `GDALBand.color_interp`): GDAL's number, or its name with `as_string`. An in-memory
band's is undefined (0, \"GCI_Undefined\"), as GDAL's MEM driver's.
"""
color_interp(b::RasterBand; as_string::Bool = false) = as_string ? GDAL_COLOR_INTERPS[1] : 0
