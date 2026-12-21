"""
    JuangoCMS.Imaging

Image decoding, encoding and processing in pure Julia, the part of Willow and Pillow that Wagtail's
image library uses: PNG, GIF (with its animation) and JPEG (baseline and progressive) in and out, WebP (lossy,
lossless and animated) in and out, AVIF in (an AV1 decoder: 8 to 12 bits, every chroma format, alpha, grids,
rotation and mirroring, film grain, image sequences with inter frames) and out (an intra-only AV1 encoder, lossy or
lossless, stills and image sequences), BMP and baseline TIFF in, Lanczos resizing, cropping, compositing onto a background colour and EXIF
auto-orientation.

    img = Imaging.open_image(read("photo.jpg"))
    Imaging.get_size(img)                       # (width, height)
    small = Imaging.resize(Imaging.auto_orient(img), (320, 240))
    write("small.png", Imaging.save_as_png(small))
"""
module Imaging

import Juango
const CodecZlib = Juango.CodecZlib
using libpng_jll: libpng
using JpegTurbo_jll: libturbojpeg
using Libtiff_jll: libtiff
using Giflib_jll: libgif

export Raster, open_image, get_size, get_frame_count, has_alpha, has_animation, image_format,
    crop, resize, auto_orient, set_background_color_rgb, save_as_png, save_as_jpeg, save_as_gif,
    save_as_webp, save_as, UnsupportedImageFormat, ImageDecodeError, decode_gif_frames, save_as_gif_animated, image_dimensions,
    decode_webp_frames, save_as_webp_animated, save_as_avif, save_as_avif_animated, decode_avif_frames, save_as_ico

"An image whose format Juango's imaging can't read or write (HEIC, ICO and the rest)."
struct UnsupportedImageFormat <: Exception
    format::String
end
Base.showerror(io::IO, e::UnsupportedImageFormat) = print(io, "UnsupportedImageFormat: ", e.format)

"Bytes that claim to be an image but can't be decoded."
struct ImageDecodeError <: Exception
    msg::String
end
Base.showerror(io::IO, e::ImageDecodeError) = print(io, "ImageDecodeError: ", e.msg)

include("raster.jl")
include("png.jl")
include("gif.jl")
include("jpeg.jl")
include("resample.jl")
include("ico.jl")
include("webp.jl")
include("webp_decode.jl")
include("vp8_decode.jl")
include("vp8_encode.jl")
include("webp_anim.jl")
include("bmp.jl")
include("tiff.jl")
include("av1_tables.jl")
include("av1_inter_tables.jl")
include("av1_simd.jl")
include("av1_grain.jl")
include("av1_decode.jl")
include("av1_inter.jl")
include("av1_recon.jl")
include("av1_filter.jl")
include("av1_encode.jl")
include("avif.jl")

"""
    image_format(bytes) -> Symbol

The format the bytes' signature names: `:png`, `:gif`, `:jpeg`, `:webp`, `:avif`, `:heic`, `:tiff`,
`:bmp`, `:ico`, `:svg`, or `:unknown`.
"""
function image_format(b::AbstractVector{UInt8})
    n = length(b)
    n >= 8 && b[1:8] == PNG_SIGNATURE && return :png
    n >= 6 && (b[1:6] == b"GIF87a" || b[1:6] == b"GIF89a") && return :gif
    n >= 3 && b[1] == 0xff && b[2] == 0xd8 && b[3] == 0xff && return :jpeg
    n >= 12 && b[1:4] == b"RIFF" && b[9:12] == b"WEBP" && return :webp
    if n >= 12 && b[5:8] == b"ftyp"
        brand = String(b[9:12])
        brand in ("avif", "avis") && return :avif
        brand in ("heic", "heix", "hevc", "heim", "heis", "mif1", "msf1") && return :heic
    end
    n >= 4 && (b[1:4] == UInt8[0x49, 0x49, 0x2a, 0x00] || b[1:4] == UInt8[0x4d, 0x4d, 0x00, 0x2a]) && return :tiff
    n >= 2 && b[1:2] == b"BM" && return :bmp
    n >= 4 && b[1:4] == UInt8[0x00, 0x00, 0x01, 0x00] && return :ico
    head = lowercase(String(b[1:min(n, 1024)]))
    occursin("<svg", head) && return :svg
    return :unknown
end

"""
    open_image(bytes) -> Raster

Decode a PNG, GIF (its first frame; the frame count is kept), JPEG, WebP (lossy or lossless; an animation's first
frame), AVIF (its primary image, or an image sequence's first frame), BMP or TIFF (its first page). Other formats throw `UnsupportedImageFormat`, and broken files `ImageDecodeError`.
"""
function open_image(b::AbstractVector{UInt8})
    fmt = image_format(b)
    bytes = b isa Vector{UInt8} ? b : Vector{UInt8}(b)
    try
        fmt === :png && return decode_png(bytes)
        fmt === :gif && return decode_gif(bytes)
        fmt === :jpeg && return decode_jpeg(bytes)
        fmt === :webp && return decode_webp(bytes)
        fmt === :bmp && return decode_bmp(bytes)
        fmt === :tiff && return decode_tiff(bytes)
        fmt === :avif && return decode_avif(bytes)
    catch e
        e isa ImageDecodeError && rethrow()
        e isa UnsupportedImageFormat && rethrow()
        (e isa BoundsError || e isa ArgumentError || e isa ErrorException || e isa EOFError ||
         e isa CodecZlib.TranscodingStreams.Codecs.Error || e isa InexactError || e isa DimensionMismatch) &&
            throw(ImageDecodeError("corrupt $(fmt) image: " * sprint(showerror, e)))
        rethrow()
    end
    throw(UnsupportedImageFormat(String(fmt)))
end
open_image(io::IO) = open_image(read(io))

"""
    image_dimensions(bytes) -> (width, height) or nothing

An image's size from its header, without decoding it: for the formats `open_image` reads, and AVIF and HEIC from their
`ispe` property.
"""
function image_dimensions(b::AbstractVector{UInt8})
    fmt = image_format(b)
    if fmt in (:avif, :heic)
        # the ISO base media file's 'ispe' (image spatial extents) box: version/flags, then width and height
        n = length(b)
        for i in 1:(n - 15)
            if b[i] == UInt8('i') && b[i+1] == UInt8('s') && b[i+2] == UInt8('p') && b[i+3] == UInt8('e')
                w = Int(b[i+8]) << 24 | Int(b[i+9]) << 16 | Int(b[i+10]) << 8 | Int(b[i+11])
                h = Int(b[i+12]) << 24 | Int(b[i+13]) << 16 | Int(b[i+14]) << 8 | Int(b[i+15])
                return w > 0 && h > 0 ? (w, h) : nothing
            end
        end
        return nothing
    end
    if fmt === :ico
        # (the largest icon's size, as Pillow's: each 16-byte ICONDIRENTRY starts with its width and height, 0 for 256)
        n = length(b) >= 6 ? Int(b[5]) | Int(b[6]) << 8 : 0
        sizes = [(b[7+16i] == 0 ? 256 : Int(b[7+16i]), b[8+16i] == 0 ? 256 : Int(b[8+16i])) for i in 0:n-1 if 8 + 16i <= length(b)]
        return isempty(sizes) ? nothing : sizes[argmax(map(x -> x[1] * x[2], sizes))]
    end
    fmt in (:png, :gif, :jpeg, :webp, :bmp, :tiff) || return nothing
    try
        get_size(open_image(b))
    catch e
        (e isa ImageDecodeError || e isa UnsupportedImageFormat) || rethrow()
        nothing
    end
end

"""
    save_as(img, format; quality=85, progressive=true, optimize=true) -> Vector{UInt8}

Encode as `"png"`, `"jpeg"`, `"gif"`, `"webp"` or `"avif"` (lossy, or lossless with `lossless = true`); any other
format throws `UnsupportedImageFormat`.
"""
function save_as(img::Raster, format::AbstractString; quality::Integer = 85, progressive::Bool = true,
                 optimize::Bool = true, lossless::Bool = false)
    format == "png" && return save_as_png(img; optimize)
    format in ("jpeg", "jpg") && return save_as_jpeg(img; quality, progressive, optimize)
    format == "gif" && return save_as_gif(img)
    format == "webp" && return save_as_webp(img; quality, lossless)
    format == "avif" && return save_as_avif(img; quality, lossless)
    format == "ico" && return save_as_ico(img)
    throw(UnsupportedImageFormat(String(format)))
end

end # module
