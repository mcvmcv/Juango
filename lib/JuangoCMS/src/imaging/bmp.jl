# BMP: reading (Windows and OS/2 bitmaps: 1, 4, 8, 16, 24 and 32 bits per pixel, uncompressed, RLE8/RLE4 and bit fields) --

@inline bmp_u16(b, o) = Int(b[o]) | Int(b[o+1]) << 8
@inline bmp_u32(b, o) = Int(b[o]) | Int(b[o+1]) << 8 | Int(b[o+2]) << 16 | Int(b[o+3]) << 24
@inline bmp_i32(b, o) = Int(reinterpret(Int32, UInt32(bmp_u32(b, o))))

"A channel's value from a bit field mask, scaled to 8 bits."
@inline function bmp_field(v::UInt32, mask::UInt32)
    mask == 0 && return 0xff
    shift = trailing_zeros(mask)
    bits = count_ones(mask)
    x = Int((v & mask) >> shift)
    bits >= 8 ? UInt8(x >> (bits - 8)) : UInt8(div(x * 255 + ((1 << bits) - 1) ÷ 2, (1 << bits) - 1))
end

"""
    decode_bmp(bytes) -> Raster

A BMP image: RGB, or RGBA when its bit fields have an alpha mask (Pillow's reading).
"""
function decode_bmp(b::Vector{UInt8})
    length(b) >= 26 && b[1:2] == b"BM" || throw(ImageDecodeError("not a BMP file"))
    off = bmp_u32(b, 11)
    hsize = bmp_u32(b, 15)
    if hsize == 12                                            # OS/2 1.x
        w = bmp_u16(b, 19); h = Int(reinterpret(Int16, UInt16(bmp_u16(b, 21))))
        bpp = bmp_u16(b, 25); comp = 0; ncolours = 0; palsize = 3
    elseif hsize >= 40
        w = bmp_i32(b, 19); h = bmp_i32(b, 23)
        bpp = bmp_u16(b, 29); comp = bmp_u32(b, 31); ncolours = bmp_u32(b, 47); palsize = 4
    else
        throw(UnsupportedImageFormat("bmp (a $(hsize)-byte header)"))
    end
    top_down = h < 0
    h = abs(h)
    (w > 0 && h > 0 && w * h <= 1 << 30) || throw(ImageDecodeError("BMP: a bad size"))
    bpp in (1, 4, 8, 16, 24, 32) || throw(UnsupportedImageFormat("bmp ($bpp bits per pixel)"))
    comp in (0, 1, 2, 3, 6) || throw(UnsupportedImageFormat("bmp (compression $comp)"))
    # the masks: in the header (V2 and later), or after a 40-byte one
    rmask, gmask, bmask, amask = bpp == 16 ? (0x7c00, 0x03e0, 0x001f, 0x0000) : (0x00ff0000, 0x0000ff00, 0x000000ff, 0x00000000)
    pal_at = 15 + hsize
    if comp == 3 || comp == 6
        if hsize >= 52
            rmask, gmask, bmask = bmp_u32(b, 55), bmp_u32(b, 59), bmp_u32(b, 63)
            amask = hsize >= 56 ? bmp_u32(b, 67) : 0
        else
            rmask, gmask, bmask = bmp_u32(b, pal_at), bmp_u32(b, pal_at + 4), bmp_u32(b, pal_at + 8)
            amask = comp == 6 ? bmp_u32(b, pal_at + 12) : 0
            pal_at += comp == 6 ? 16 : 12
        end
    end
    palette = NTuple{3,UInt8}[]
    if bpp <= 8
        n = ncolours == 0 ? 1 << bpp : min(ncolours, 1 << bpp)
        for i in 0:(n - 1)
            o = pal_at + i * palsize
            o + 2 <= length(b) || break
            push!(palette, (b[o+2], b[o+1], b[o]))
        end
    end
    alpha = amask != 0
    ch = alpha ? 4 : 3
    out = zeros(UInt8, w * h * ch)
    alpha && fill!(view(out, 4:4:length(out)), 0xff)
    put!(x, y, c) = (o = ((top_down ? y : h - 1 - y) * w + x) * ch; out[o+1] = c[1]; out[o+2] = c[2]; out[o+3] = c[3])
    pal(i) = i < length(palette) ? palette[i+1] : (0x00, 0x00, 0x00)
    if comp == 1 || comp == 2                                 # run-length encoded, from the bottom row
        x = 0; y = 0; p = off + 1
        while p + 1 <= length(b) && y < h
            n = Int(b[p]); c = Int(b[p+1]); p += 2
            if n > 0
                for k in 0:(n - 1)
                    idx = comp == 1 ? c : (iseven(k) ? c >> 4 : c & 0x0f)
                    x < w && put!(x, y, pal(idx))
                    x += 1
                end
            elseif c == 0                                     # end of line
                x = 0; y += 1
            elseif c == 1                                     # end of bitmap
                break
            elseif c == 2                                     # delta
                p + 1 <= length(b) || break
                x += Int(b[p]); y += Int(b[p+1]); p += 2
            else                                              # c literal pixels
                nbytes = comp == 1 ? c : cld(c, 2)
                for k in 0:(c - 1)
                    v = comp == 1 ? Int(b[p+k]) : (iseven(k) ? Int(b[p+k÷2]) >> 4 : Int(b[p+k÷2]) & 0x0f)
                    x < w && put!(x, y, pal(v))
                    x += 1
                end
                p += nbytes + isodd(nbytes)
            end
        end
        return Raster(w, h, ch, out; format = :bmp)
    end
    stride = 4 * cld(w * bpp, 32)
    off + stride * (h - 1) + cld(w * bpp, 8) <= length(b) || throw(ImageDecodeError("BMP: truncated pixel data"))
    for y in 0:(h - 1)
        row = off + y * stride + 1
        for x in 0:(w - 1)
            if bpp <= 8
                bit = x * bpp
                v = (Int(b[row + bit ÷ 8]) >> (8 - bpp - bit % 8)) & ((1 << bpp) - 1)
                put!(x, y, pal(v))
            elseif bpp == 24
                o = row + 3x
                put!(x, y, (b[o+2], b[o+1], b[o]))
            else
                v = UInt32(bpp == 16 ? bmp_u16(b, row + 2x) : bmp_u32(b, row + 4x))
                put!(x, y, (bmp_field(v, UInt32(rmask)), bmp_field(v, UInt32(gmask)), bmp_field(v, UInt32(bmask))))
                alpha && (out[((top_down ? y : h - 1 - y) * w + x) * 4 + 4] = bmp_field(v, UInt32(amask)))
            end
        end
    end
    Raster(w, h, ch, out; format = :bmp)
end
