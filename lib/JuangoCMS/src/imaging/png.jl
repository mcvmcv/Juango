# PNG, through libpng (libpng_jll): read from and written to memory, no temporary files --------------------------
#
# libpng reports an error by calling the error function it was given, which mustn't return (libpng expects a
# longjmp out of it): Juango's throws, which unwinds past libpng's frames to the `try` that frees its structs.

const PNG_SIGNATURE = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

"Where libpng reads a PNG from: the bytes and how far it has read."
mutable struct PngSource
    data::Vector{UInt8}
    pos::Int
end

png_version() = ccall((:png_get_libpng_ver, libpng), Cstring, (Ptr{Cvoid},), C_NULL)

function png_read_error(::Ptr{Cvoid}, msg::Cstring)
    throw(ImageDecodeError("corrupt png image: " * unsafe_string(msg)))
end
function png_write_error(::Ptr{Cvoid}, msg::Cstring)
    throw(ErrorException("libpng: " * unsafe_string(msg)))
end
png_warning(::Ptr{Cvoid}, ::Cstring) = nothing

function png_read_bytes(png::Ptr{Cvoid}, out::Ptr{UInt8}, n::Csize_t)
    src = unsafe_pointer_to_objref(ccall((:png_get_io_ptr, libpng), Ptr{Cvoid}, (Ptr{Cvoid},), png))::PngSource
    src.pos + n <= length(src.data) || throw(ImageDecodeError("corrupt png image: the file is truncated"))
    GC.@preserve src unsafe_copyto!(out, pointer(src.data, src.pos + 1), n)
    src.pos += Int(n)
    nothing
end

function png_write_bytes(png::Ptr{Cvoid}, data::Ptr{UInt8}, n::Csize_t)
    io = unsafe_pointer_to_objref(ccall((:png_get_io_ptr, libpng), Ptr{Cvoid}, (Ptr{Cvoid},), png))::IOBuffer
    unsafe_write(io, data, n)
    nothing
end
png_flush(::Ptr{Cvoid}) = nothing

function decode_png(b::Vector{UInt8})
    length(b) >= 8 && view(b, 1:8) == PNG_SIGNATURE || throw(ImageDecodeError("not a PNG"))
    src = PngSource(b, 0)
    png = ccall((:png_create_read_struct, libpng), Ptr{Cvoid}, (Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                png_version(), C_NULL, @cfunction(png_read_error, Cvoid, (Ptr{Cvoid}, Cstring)),
                @cfunction(png_warning, Cvoid, (Ptr{Cvoid}, Cstring)))
    png == C_NULL && throw(OutOfMemoryError())
    info = ccall((:png_create_info_struct, libpng), Ptr{Cvoid}, (Ptr{Cvoid},), png)
    pp = Ref(png); ip = Ref(info)
    try
        GC.@preserve src begin
            ccall((:png_set_read_fn, libpng), Cvoid, (Ptr{Cvoid}, Any, Ptr{Cvoid}),
                  png, src, @cfunction(png_read_bytes, Cvoid, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t)))
            ccall((:png_read_info, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), png, info)
            w = Ref{UInt32}(0); h = Ref{UInt32}(0); depth = Ref{Cint}(0); ctype = Ref{Cint}(0)
            ccall((:png_get_IHDR, libpng), UInt32,
                  (Ptr{Cvoid}, Ptr{Cvoid}, Ref{UInt32}, Ref{UInt32}, Ref{Cint}, Ref{Cint}, Ptr{Cint}, Ptr{Cint}, Ptr{Cint}),
                  png, info, w, h, depth, ctype, C_NULL, C_NULL, C_NULL)
            # 8-bit grey, grey and alpha, RGB or RGBA: 16-bit samples their high byte (as Pillow's RGB and RGBA
            # modes), low depths and palettes expanded, a tRNS chunk an alpha channel
            has_trns = ccall((:png_get_valid, libpng), UInt32, (Ptr{Cvoid}, Ptr{Cvoid}, UInt32), png, info, 0x0010) != 0
            depth[] == 16 && ccall((:png_set_strip_16, libpng), Cvoid, (Ptr{Cvoid},), png)
            ctype[] == 3 && ccall((:png_set_palette_to_rgb, libpng), Cvoid, (Ptr{Cvoid},), png)
            ctype[] == 0 && depth[] < 8 && ccall((:png_set_expand_gray_1_2_4_to_8, libpng), Cvoid, (Ptr{Cvoid},), png)
            has_trns && ccall((:png_set_tRNS_to_alpha, libpng), Cvoid, (Ptr{Cvoid},), png)
            ccall((:png_set_interlace_handling, libpng), Cint, (Ptr{Cvoid},), png)
            ccall((:png_read_update_info, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), png, info)
            ch = Int(ccall((:png_get_channels, libpng), UInt8, (Ptr{Cvoid}, Ptr{Cvoid}), png, info))
            W = Int(w[]); H = Int(h[])
            stride = W * ch
            ccall((:png_get_rowbytes, libpng), Csize_t, (Ptr{Cvoid}, Ptr{Cvoid}), png, info) == stride ||
                throw(ImageDecodeError("corrupt png image: unexpected row size"))
            out = Vector{UInt8}(undef, W * H * ch)
            GC.@preserve out begin
                rows = Ptr{UInt8}[pointer(out) + y * stride for y in 0:(H - 1)]
                ccall((:png_read_image, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Ptr{UInt8}}), png, rows)
            end
            return Raster(W, H, ch, out; format = :png, orientation = 1)
        end
    finally
        ccall((:png_destroy_read_struct, libpng), Cvoid, (Ref{Ptr{Cvoid}}, Ref{Ptr{Cvoid}}, Ptr{Cvoid}), pp, ip, C_NULL)
    end
end

"""
    save_as_png(img; optimize=false) -> Vector{UInt8}

Encode as an 8-bit PNG (grey, grey and alpha, RGB or RGBA, as the image is) with libpng, each row with the filter
that compresses it best; zlib level 6, or 9 with `optimize` (Pillow's `compress_level` and `optimize`).
"""
function save_as_png(r::Raster; optimize::Bool = false)
    c = r.channels
    ctype = (0, 4, 2, 6)[c]
    stride = r.width * c
    io = IOBuffer()
    png = ccall((:png_create_write_struct, libpng), Ptr{Cvoid}, (Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                png_version(), C_NULL, @cfunction(png_write_error, Cvoid, (Ptr{Cvoid}, Cstring)),
                @cfunction(png_warning, Cvoid, (Ptr{Cvoid}, Cstring)))
    png == C_NULL && throw(OutOfMemoryError())
    info = ccall((:png_create_info_struct, libpng), Ptr{Cvoid}, (Ptr{Cvoid},), png)
    pp = Ref(png); ip = Ref(info)
    data = r.data
    try
        GC.@preserve io data begin
            ccall((:png_set_write_fn, libpng), Cvoid, (Ptr{Cvoid}, Any, Ptr{Cvoid}, Ptr{Cvoid}), png, io,
                  @cfunction(png_write_bytes, Cvoid, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t)), @cfunction(png_flush, Cvoid, (Ptr{Cvoid},)))
            ccall((:png_set_IHDR, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, UInt32, UInt32, Cint, Cint, Cint, Cint, Cint),
                  png, info, r.width, r.height, 8, ctype, 0, 0, 0)
            ccall((:png_set_compression_level, libpng), Cvoid, (Ptr{Cvoid}, Cint), png, optimize ? 9 : 6)
            # (zlib's default strategy and memory level 9, as Pillow's encoder: libpng's own are Z_FILTERED and 8)
            ccall((:png_set_compression_strategy, libpng), Cvoid, (Ptr{Cvoid}, Cint), png, 0)
            ccall((:png_set_compression_mem_level, libpng), Cvoid, (Ptr{Cvoid}, Cint), png, 9)
            ccall((:png_write_info, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), png, info)
            rows = Ptr{UInt8}[pointer(data) + y * stride for y in 0:(r.height - 1)]
            ccall((:png_write_image, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Ptr{UInt8}}), png, rows)
            ccall((:png_write_end, libpng), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), png, C_NULL)
        end
    finally
        ccall((:png_destroy_write_struct, libpng), Cvoid, (Ref{Ptr{Cvoid}}, Ref{Ptr{Cvoid}}), pp, ip)
    end
    take!(io)
end
