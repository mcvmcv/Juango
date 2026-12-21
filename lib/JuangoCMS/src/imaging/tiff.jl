# TIFF, read through libtiff (Libtiff_jll) from memory -----------------------------------------------------------
#
# libtiff reads the bytes through callbacks (and maps them, so it reads them in place); its errors and warnings go to
# handlers of this open only (TIFFOpenOptions), the first error kept for the ImageDecodeError.

"The bytes libtiff reads a TIFF from, how far it has read, and the first error it reported."
mutable struct TiffSource
    data::Vector{UInt8}
    pos::Int
    error::String
end

tiff_src(h::Ptr{Cvoid}) = unsafe_pointer_to_objref(h)::TiffSource
function tiff_read(h::Ptr{Cvoid}, buf::Ptr{UInt8}, n::Int)::Int
    s = tiff_src(h)
    k = clamp(length(s.data) - s.pos, 0, n)
    k > 0 && GC.@preserve s unsafe_copyto!(buf, pointer(s.data, s.pos + 1), k)
    s.pos += k
    k
end
tiff_write(::Ptr{Cvoid}, ::Ptr{UInt8}, ::Int)::Int = 0
function tiff_seek(h::Ptr{Cvoid}, off::UInt64, whence::Cint)::UInt64
    s = tiff_src(h)
    base = whence == 0 ? 0 : whence == 1 ? s.pos : length(s.data)
    p = base + (off % Int)        # (toff_t: a negative offset from SEEK_CUR or SEEK_END arrives wrapped around)
    p < 0 && return typemax(UInt64)
    s.pos = p
    UInt64(p)
end
tiff_close(::Ptr{Cvoid})::Cint = 0
tiff_size(h::Ptr{Cvoid})::UInt64 = UInt64(length(tiff_src(h).data))
function tiff_map(h::Ptr{Cvoid}, base::Ptr{Ptr{UInt8}}, size::Ptr{UInt64})::Cint
    s = tiff_src(h)
    unsafe_store!(base, pointer(s.data)); unsafe_store!(size, UInt64(length(s.data)))
    1
end
tiff_unmap(::Ptr{Cvoid}, ::Ptr{UInt8}, ::UInt64) = nothing
function tiff_error(::Ptr{Cvoid}, user::Ptr{Cvoid}, mod::Cstring, fmt::Cstring, ::Ptr{Cvoid})::Cint
    s = tiff_src(user)
    isempty(s.error) && (s.error = (mod == C_NULL ? "" : unsafe_string(mod) * ": ") * unsafe_string(fmt))
    1
end
tiff_warning(::Ptr{Cvoid}, ::Ptr{Cvoid}, ::Cstring, ::Cstring, ::Ptr{Cvoid})::Cint = 1

function tiff_field(tif::Ptr{Cvoid}, tag::Integer, ::Type{T}) where {T}
    r = Ref{T}(zero(T))
    @ccall libtiff.TIFFGetFieldDefaulted(tif::Ptr{Cvoid}, tag::UInt32; r::Ref{T})::Cint
    r[]
end

function decode_tiff(b::Vector{UInt8})
    length(b) >= 8 || throw(ImageDecodeError("TIFF: too short"))
    src = TiffSource(b, 0, "")
    opts = ccall((:TIFFOpenOptionsAlloc, libtiff), Ptr{Cvoid}, ())
    opts == C_NULL && throw(OutOfMemoryError())
    fail(what) = throw(ImageDecodeError("corrupt tiff image: " * (isempty(src.error) ? what : src.error)))
    GC.@preserve src begin
        tif = try
            ccall((:TIFFOpenOptionsSetErrorHandlerExtR, libtiff), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Any), opts,
                  @cfunction(tiff_error, Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Cstring, Cstring, Ptr{Cvoid})), src)
            ccall((:TIFFOpenOptionsSetWarningHandlerExtR, libtiff), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Any), opts,
                  @cfunction(tiff_warning, Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Cstring, Cstring, Ptr{Cvoid})), src)
            ccall((:TIFFClientOpenExt, libtiff), Ptr{Cvoid},
                  (Cstring, Cstring, Any, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                  "upload.tif", "r", src,
                  @cfunction(tiff_read, Int, (Ptr{Cvoid}, Ptr{UInt8}, Int)), @cfunction(tiff_write, Int, (Ptr{Cvoid}, Ptr{UInt8}, Int)),
                  @cfunction(tiff_seek, UInt64, (Ptr{Cvoid}, UInt64, Cint)), @cfunction(tiff_close, Cint, (Ptr{Cvoid},)),
                  @cfunction(tiff_size, UInt64, (Ptr{Cvoid},)), @cfunction(tiff_map, Cint, (Ptr{Cvoid}, Ptr{Ptr{UInt8}}, Ptr{UInt64})),
                  @cfunction(tiff_unmap, Cvoid, (Ptr{Cvoid}, Ptr{UInt8}, UInt64)), opts)
        finally
            ccall((:TIFFOpenOptionsFree, libtiff), Cvoid, (Ptr{Cvoid},), opts)
        end
        tif == C_NULL && fail("not a TIFF file")
        try
            return tiff_raster(tif, fail)
        finally
            ccall((:TIFFClose, libtiff), Cvoid, (Ptr{Cvoid},), tif)
        end
    end
end

# The first page: 8-bit grey or RGB, with alpha if it has one, its samples as stored (Pillow's modes L, LA, RGB and
# RGBA); every other kind through libtiff's RGBA reader (which premultiplies alpha: undone as Pillow's RGBa → RGBA).
function tiff_raster(tif::Ptr{Cvoid}, fail)
    W = Int(tiff_field(tif, 256, UInt32)); H = Int(tiff_field(tif, 257, UInt32))
    (W > 0 && H > 0) || fail("no image size")
    bps = Int(tiff_field(tif, 258, UInt16)); spp = Int(tiff_field(tif, 277, UInt16))
    photo = Int(tiff_field(tif, 262, UInt16)); planar = Int(tiff_field(tif, 284, UInt16))
    orientation = clamp(Int(tiff_field(tif, 274, UInt16)), 1, 8)
    n = Ref{UInt16}(0); extra = Ref{Ptr{UInt16}}(C_NULL)
    @ccall libtiff.TIFFGetFieldDefaulted(tif::Ptr{Cvoid}, 338::UInt32; n::Ref{UInt16}, extra::Ref{Ptr{UInt16}})::Cint
    kind = n[] > 0 && extra[] != C_NULL ? Int(unsafe_load(extra[])) : 0
    alpha = kind in (1, 2)                                    # (associated or unassociated alpha)
    colour = photo in (0, 1) ? 1 : 3
    ch = colour + alpha
    out = Vector{UInt8}(undef, W * H * ch)
    if bps == 8 && planar == 1 && photo in (1, 2) && spp == ch && kind != 1
        # as stored: whole strips or tiles, decompressed and un-predicted by libtiff
        tiled = ccall((:TIFFIsTiled, libtiff), Cint, (Ptr{Cvoid},), tif) != 0
        tw = tiled ? Int(tiff_field(tif, 322, UInt32)) : W
        th = tiled ? Int(tiff_field(tif, 323, UInt32)) : min(Int(tiff_field(tif, 278, UInt32)), H)
        (tw > 0 && th > 0) || fail("no tile size")
        buf = Vector{UInt8}(undef, tw * th * ch)
        k = 0
        for y0 in 0:th:(H - 1), x0 in 0:tw:(W - 1)
            got = tiled ? ccall((:TIFFReadEncodedTile, libtiff), Int, (Ptr{Cvoid}, UInt32, Ptr{UInt8}, Int), tif, k, buf, length(buf)) :
                          ccall((:TIFFReadEncodedStrip, libtiff), Int, (Ptr{Cvoid}, UInt32, Ptr{UInt8}, Int), tif, k, buf, length(buf))
            got < 0 && fail("unreadable image data")
            k += 1
            rows = min(th, H - y0); cols = min(tw, W - x0)
            # (a short last strip: only its rows)
            got < rows * tw * ch && (rows = got ÷ (tw * ch))
            for r in 0:(rows - 1)
                copyto!(out, ((y0 + r) * W + x0) * ch + 1, buf, r * tw * ch + 1, cols * ch)
            end
        end
    else
        rgba = Vector{UInt32}(undef, W * H)
        # (asked for in the file's own orientation, so the rows come as stored: auto_orient applies it, as Pillow's)
        ccall((:TIFFReadRGBAImageOriented, libtiff), Cint, (Ptr{Cvoid}, UInt32, UInt32, Ptr{UInt32}, Cint, Cint),
              tif, W, H, rgba, orientation, 0) == 1 || fail("unsupported or unreadable image data")
        px = reinterpret(UInt8, rgba)                         # (ABGR words: R, G, B, A in little-endian memory)
        for i in 0:(W * H - 1)
            a = px[4i+4]
            for c in 1:colour
                v = px[4i+c]
                out[i*ch+c] = (alpha && a != 0x00 && a != 0xff) ? UInt8(min(255, (255 * Int(v)) ÷ Int(a))) : v
            end
            alpha && (out[i*ch+ch] = a)
        end
    end
    Raster(W, H, ch, out; format = :tiff, orientation)
end
