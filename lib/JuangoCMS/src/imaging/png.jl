# PNG -------------------------------------------------------------------------------------------------

const PNG_SIGNATURE = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

# Adam7 passes: (x start, y start, x step, y step)
const ADAM7 = ((0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2))

@inline function paeth(a::UInt8, b::UInt8, c::UInt8)
    p = Int(a) + Int(b) - Int(c)
    pa = abs(p - Int(a)); pb = abs(p - Int(b)); pc = abs(p - Int(c))
    pa <= pb && pa <= pc && return a
    pb <= pc && return b
    return c
end

# Undo the row filters in place: `ph` rows of `stride` bytes, each after its filter-type byte, from `start`.
function png_unfilter!(buf::Vector{UInt8}, start::Int, stride::Int, ph::Int, bpp::Int)
    @inbounds for r in 0:(ph - 1)
        o = start + r * (stride + 1)
        p = o - (stride + 1)
        ft = buf[o]
        if ft == 0
        elseif ft == 1
            for i in (bpp + 1):stride
                buf[o+i] += buf[o+i-bpp]
            end
        elseif ft == 2
            r > 0 && for i in 1:stride
                buf[o+i] += buf[p+i]
            end
        elseif ft == 3
            for i in 1:stride
                a = i > bpp ? Int(buf[o+i-bpp]) : 0
                b = r > 0 ? Int(buf[p+i]) : 0
                buf[o+i] += UInt8((a + b) >> 1)
            end
        elseif ft == 4
            for i in 1:stride
                a = i > bpp ? buf[o+i-bpp] : 0x00
                b = r > 0 ? buf[p+i] : 0x00
                c = (r > 0 && i > bpp) ? buf[p+i-bpp] : 0x00
                buf[o+i] += paeth(a, b, c)
            end
        else
            throw(ImageDecodeError("PNG row filter type $ft is unknown"))
        end
    end
end

# The i-th sample (0-based) of a row starting at byte `o` (1-based), at bit depth `depth`.
@inline function png_sample(buf::Vector{UInt8}, o::Int, i::Int, depth::Int)
    depth == 8 && return UInt16(buf[o+i])
    depth == 16 && return (UInt16(buf[o+2i]) << 8) | buf[o+2i+1]
    bit = i * depth
    byte = buf[o+(bit>>3)]
    shift = 8 - depth - (bit & 7)
    return UInt16((byte >> shift) & ((0x01 << depth) - 0x01))
end

function decode_png(b::Vector{UInt8})
    length(b) >= 8 && b[1:8] == PNG_SIGNATURE || throw(ImageDecodeError("not a PNG"))
    pos = 9
    w = h = depth = ctype = interlace = 0
    plte = UInt8[]
    trns = UInt8[]
    idat = IOBuffer()
    seen_ihdr = false
    while pos + 7 <= length(b)
        len = Int(be32(b, pos))
        typ = String(b[pos+4:pos+7])
        dstart = pos + 8
        dend = dstart + len - 1
        dend <= length(b) || throw(ImageDecodeError("PNG chunk $typ is truncated"))
        if typ == "IHDR"
            w = Int(be32(b, dstart)); h = Int(be32(b, dstart + 4))
            depth = Int(b[dstart+8]); ctype = Int(b[dstart+9]); interlace = Int(b[dstart+12])
            seen_ihdr = true
        elseif typ == "PLTE"
            plte = b[dstart:dend]
        elseif typ == "tRNS"
            trns = b[dstart:dend]
        elseif typ == "IDAT"
            write(idat, view(b, dstart:dend))
        elseif typ == "IEND"
            break
        end
        pos = dend + 5
    end
    seen_ihdr || throw(ImageDecodeError("PNG has no IHDR chunk"))
    (w > 0 && h > 0) || throw(ImageDecodeError("PNG has no pixels"))
    ctype in (0, 2, 3, 4, 6) || throw(ImageDecodeError("PNG colour type $ctype is unknown"))
    depth in (1, 2, 4, 8, 16) || throw(ImageDecodeError("PNG bit depth $depth is unknown"))
    raw = transcode(CodecZlib.ZlibDecompressor, take!(idat))
    nsamp = (1, 0, 3, 1, 2, 0, 4)[ctype+1]
    bits = nsamp * depth
    bpp = max(1, bits >> 3)
    # Output channels
    has_trns = !isempty(trns)
    outc = ctype == 0 ? (has_trns ? 2 : 1) :
           ctype == 2 ? (has_trns ? 4 : 3) :
           ctype == 3 ? (has_trns ? 4 : 3) :
           ctype == 4 ? 2 : 4
    out = Vector{UInt8}(undef, w * h * outc)
    maxv = (1 << depth) - 1
    gray_key = ctype == 0 && length(trns) >= 2 ? Int(be16(trns, 1)) : -1
    rgb_key = ctype == 2 && length(trns) >= 6 ? (Int(be16(trns, 1)), Int(be16(trns, 3)), Int(be16(trns, 5))) : (-1, -1, -1)
    npal = length(plte) ÷ 3
    passes = interlace == 1 ? ADAM7 : ((0, 0, 1, 1),)
    off = 1
    for (xs, ys, xstep, ystep) in passes
        pw = w > xs ? cld(w - xs, xstep) : 0
        ph = h > ys ? cld(h - ys, ystep) : 0
        (pw == 0 || ph == 0) && continue
        stride = cld(pw * bits, 8)
        need = off + ph * (stride + 1) - 1
        need <= length(raw) || throw(ImageDecodeError("PNG image data is truncated"))
        png_unfilter!(raw, off, stride, ph, bpp)
        @inbounds for r in 0:(ph - 1)
            ro = off + r * (stride + 1) + 1
            y = ys + r * ystep
            for c in 0:(pw - 1)
                x = xs + c * xstep
                o = (y * w + x) * outc
                si = c * nsamp
                if ctype == 3
                    idx = Int(png_sample(raw, ro, si, depth))
                    if idx < npal
                        out[o+1] = plte[3idx+1]; out[o+2] = plte[3idx+2]; out[o+3] = plte[3idx+3]
                    else
                        out[o+1] = out[o+2] = out[o+3] = 0x00
                    end
                    has_trns && (out[o+4] = idx < length(trns) ? trns[idx+1] : 0xff)
                elseif ctype == 0
                    v = Int(png_sample(raw, ro, si, depth))
                    out[o+1] = depth == 16 ? UInt8(v >> 8) : UInt8(div(v * 255, maxv))
                    has_trns && (out[o+2] = v == gray_key ? 0x00 : 0xff)
                elseif ctype == 2
                    rv = Int(png_sample(raw, ro, si, depth)); gv = Int(png_sample(raw, ro, si + 1, depth))
                    bv = Int(png_sample(raw, ro, si + 2, depth))
                    if depth == 16
                        out[o+1] = UInt8(rv >> 8); out[o+2] = UInt8(gv >> 8); out[o+3] = UInt8(bv >> 8)
                    else
                        out[o+1] = UInt8(rv); out[o+2] = UInt8(gv); out[o+3] = UInt8(bv)
                    end
                    has_trns && (out[o+4] = (rv, gv, bv) == rgb_key ? 0x00 : 0xff)
                else
                    for k in 1:nsamp
                        v = png_sample(raw, ro, si + k - 1, depth)
                        out[o+k] = depth == 16 ? UInt8(v >> 8) : UInt8(v)
                    end
                end
            end
        end
        off = need + 1
    end
    Raster(w, h, outc, out; format = :png, orientation = 1)
end

function png_chunk(io::IO, typ::String, data::AbstractVector{UInt8})
    t = Vector{UInt8}(typ)
    write(io, hton(UInt32(length(data))))
    write(io, t)
    write(io, data)
    write(io, hton(crc32(t, data)))
end

"""
    save_as_png(img; optimize=false) -> Vector{UInt8}

Encode as an 8-bit PNG (grey, grey and alpha, RGB or RGBA, as the image is), each row with the
filter that compresses it best; `optimize` compresses harder.
"""
function save_as_png(r::Raster; optimize::Bool = false)
    c = r.channels
    ctype = (0, 4, 2, 6)[c]
    stride = r.width * c
    filtered = Vector{UInt8}(undef, r.height * (stride + 1))
    cand = [Vector{UInt8}(undef, stride) for _ in 1:5]
    src = r.data
    @inbounds for y in 0:(r.height - 1)
        ro = y * stride
        po = ro - stride
        best = 0; bestsum = typemax(Int)
        for ft in 0:4
            buf = cand[ft+1]
            s = 0
            for i in 1:stride
                x = src[ro+i]
                a = i > c ? src[ro+i-c] : 0x00
                b = y > 0 ? src[po+i] : 0x00
                cc = (y > 0 && i > c) ? src[po+i-c] : 0x00
                v = ft == 0 ? x : ft == 1 ? x - a : ft == 2 ? x - b :
                    ft == 3 ? x - UInt8((Int(a) + Int(b)) >> 1) : x - paeth(a, b, cc)
                buf[i] = v
                s += v < 0x80 ? Int(v) : 256 - Int(v)
            end
            if s < bestsum
                bestsum = s; best = ft
            end
        end
        o = y * (stride + 1) + 1
        filtered[o] = UInt8(best)
        copyto!(filtered, o + 1, cand[best+1], 1, stride)
    end
    z = transcode(CodecZlib.ZlibCompressor(level = optimize ? 9 : 6), filtered)
    io = IOBuffer()
    write(io, PNG_SIGNATURE)
    ihdr = IOBuffer()
    write(ihdr, hton(UInt32(r.width)), hton(UInt32(r.height)), UInt8(8), UInt8(ctype), 0x00, 0x00, 0x00)
    png_chunk(io, "IHDR", take!(ihdr))
    png_chunk(io, "IDAT", z)
    png_chunk(io, "IEND", UInt8[])
    take!(io)
end
