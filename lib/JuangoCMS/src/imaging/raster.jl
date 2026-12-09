# The decoded image, and the operations on it that don't depend on a format --------------------------

"""
    Raster(width, height, channels, data; format=:raster, frames=1, orientation=1)

A decoded image: `channels` is 1 (grey), 2 (grey and alpha), 3 (RGB) or 4 (RGBA), and `data` holds
the 8-bit samples row by row, each pixel's channels together. `format` is the format it was decoded
from, `frames` its frame count (a GIF's), and `orientation` the EXIF orientation it was stored with.
"""
mutable struct Raster
    width::Int
    height::Int
    channels::Int
    data::Vector{UInt8}
    format::Symbol
    frames::Int
    orientation::Int
end
function Raster(width::Integer, height::Integer, channels::Integer, data::Vector{UInt8};
                format::Symbol = :raster, frames::Integer = 1, orientation::Integer = 1)
    length(data) == width * height * channels ||
        throw(ArgumentError("Raster data has $(length(data)) bytes, not $(width)×$(height)×$(channels)"))
    Raster(width, height, channels, data, format, frames, orientation)
end

"A `width`×`height` image filled with one colour (a tuple of 1 to 4 samples)."
function Raster(width::Integer, height::Integer, colour::Tuple)
    c = length(colour)
    data = Vector{UInt8}(undef, width * height * c)
    @inbounds for i in 0:(width * height - 1), k in 1:c
        data[i * c + k] = UInt8(colour[k])
    end
    Raster(width, height, c, data)
end

Base.show(io::IO, r::Raster) =
    print(io, "Raster(", r.width, "×", r.height, ", ", ("L", "LA", "RGB", "RGBA")[r.channels], ", ", r.format, ")")
Base.:(==)(a::Raster, b::Raster) =
    a.width == b.width && a.height == b.height && a.channels == b.channels && a.data == b.data

"`(width, height)`."
get_size(r::Raster) = (r.width, r.height)
"How many frames the source had: more than 1 for an animated GIF."
get_frame_count(r::Raster) = r.frames
"Whether the image has an alpha channel."
has_alpha(r::Raster) = iseven(r.channels)
"Whether the source was animated."
has_animation(r::Raster) = r.frames > 1

"The pixel at 0-based `(x, y)` as an RGBA tuple."
function pixel(r::Raster, x::Integer, y::Integer)
    o = (y * r.width + x) * r.channels
    d = r.data
    r.channels == 1 && return (d[o+1], d[o+1], d[o+1], 0xff)
    r.channels == 2 && return (d[o+1], d[o+1], d[o+1], d[o+2])
    r.channels == 3 && return (d[o+1], d[o+2], d[o+3], 0xff)
    return (d[o+1], d[o+2], d[o+3], d[o+4])
end

"The image with `channels` channels (grey is expanded to RGB, and RGB averaged to grey)."
function convert_channels(r::Raster, channels::Integer)
    r.channels == channels && return r
    n = r.width * r.height
    out = Vector{UInt8}(undef, n * channels)
    src = r.data
    c = r.channels
    @inbounds for i in 0:(n - 1)
        o = i * c
        if c <= 2
            g = src[o+1]; rr = gg = bb = g
        else
            rr = src[o+1]; gg = src[o+2]; bb = src[o+3]
        end
        a = iseven(c) ? src[o+c] : 0xff
        p = i * channels
        if channels <= 2
            # ITU-R 601-2 luma, as Pillow's convert("L")
            out[p+1] = c <= 2 ? rr : UInt8(clamp(round(Int, (299 * Int(rr) + 587 * Int(gg) + 114 * Int(bb)) / 1000), 0, 255))
        else
            out[p+1] = rr; out[p+2] = gg; out[p+3] = bb
        end
        iseven(channels) && (out[p+channels] = a)
    end
    Raster(r.width, r.height, channels, out, r.format, r.frames, r.orientation)
end

"""
    crop(img, (left, top, right, bottom)) -> Raster

The part of the image inside the rectangle (right and bottom exclusive), clamped to the image.
An empty rectangle throws an `ArgumentError`.
"""
function crop(r::Raster, rect)
    l, t, rt, b = round.(Int, Tuple(rect))
    l = max(l, 0); t = max(t, 0); rt = min(rt, r.width); b = min(b, r.height)
    (rt > l && b > t) || throw(ArgumentError("crop rectangle $(Tuple(rect)) is empty or outside the image"))
    (l, t, rt, b) == (0, 0, r.width, r.height) && return r
    w = rt - l; h = b - t; c = r.channels
    out = Vector{UInt8}(undef, w * h * c)
    @inbounds for y in 0:(h - 1)
        so = ((t + y) * r.width + l) * c
        copyto!(out, y * w * c + 1, r.data, so + 1, w * c)
    end
    Raster(w, h, c, out, r.format, r.frames, r.orientation)
end

"""
    set_background_color_rgb(img, (r, g, b)) -> Raster

Composite an image with alpha onto a solid colour, giving an RGB image; one without alpha is
returned as it is.
"""
function set_background_color_rgb(r::Raster, colour)
    has_alpha(r) || return r
    br, bg, bb = Int.(Tuple(colour))
    rgba = convert_channels(r, 4)
    n = r.width * r.height
    out = Vector{UInt8}(undef, n * 3)
    src = rgba.data
    @inbounds for i in 0:(n - 1)
        a = Int(src[4i+4])
        out[3i+1] = UInt8(div(Int(src[4i+1]) * a + br * (255 - a) + 127, 255))
        out[3i+2] = UInt8(div(Int(src[4i+2]) * a + bg * (255 - a) + 127, 255))
        out[3i+3] = UInt8(div(Int(src[4i+3]) * a + bb * (255 - a) + 127, 255))
    end
    Raster(r.width, r.height, 3, out, r.format, r.frames, r.orientation)
end

# Remap pixels: `f(x, y)` gives the source pixel of output pixel (x, y), all 0-based.
function remap(r::Raster, w::Int, h::Int, f)
    c = r.channels
    out = Vector{UInt8}(undef, w * h * c)
    src = r.data
    @inbounds for y in 0:(h - 1), x in 0:(w - 1)
        sx, sy = f(x, y)
        so = (sy * r.width + sx) * c
        o = (y * w + x) * c
        for k in 1:c
            out[o+k] = src[so+k]
        end
    end
    Raster(w, h, c, out, r.format, r.frames, 1)
end

"""
    auto_orient(img) -> Raster

Apply the EXIF orientation the image was stored with (as Pillow's `exif_transpose`), so it's the
right way up with orientation 1.
"""
function auto_orient(r::Raster)
    o = r.orientation
    W, H = r.width, r.height
    o == 2 && return remap(r, W, H, (x, y) -> (W - 1 - x, y))              # flip left-right
    o == 3 && return remap(r, W, H, (x, y) -> (W - 1 - x, H - 1 - y))      # rotate 180
    o == 4 && return remap(r, W, H, (x, y) -> (x, H - 1 - y))              # flip top-bottom
    o == 5 && return remap(r, H, W, (x, y) -> (y, x))                      # transpose
    o == 6 && return remap(r, H, W, (x, y) -> (y, H - 1 - x))              # rotate 90° clockwise
    o == 7 && return remap(r, H, W, (x, y) -> (W - 1 - y, H - 1 - x))      # transverse
    o == 8 && return remap(r, H, W, (x, y) -> (W - 1 - y, x))              # rotate 90° anticlockwise
    o == 1 && return r
    r2 = deepcopy(r); r2.orientation = 1
    return r2
end

@inline be16(b, i) = (UInt16(b[i]) << 8) | b[i+1]
@inline be32(b, i) = (UInt32(b[i]) << 24) | (UInt32(b[i+1]) << 16) | (UInt32(b[i+2]) << 8) | b[i+3]
@inline le16(b, i) = UInt16(b[i]) | (UInt16(b[i+1]) << 8)
@inline le32(b, i) = UInt32(b[i]) | (UInt32(b[i+1]) << 8) | (UInt32(b[i+2]) << 16) | (UInt32(b[i+3]) << 24)
