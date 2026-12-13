# TIFF: reading baseline images (the first page): bilevel, grey, palette and RGB(A), 1 to 16 bits a sample, in strips or
# tiles, uncompressed, PackBits, LZW or Deflate, with the horizontal predictor, and its orientation tag kept.

struct TiffReader
    b::Vector{UInt8}
    le::Bool
end
@inline tiff_u16(t::TiffReader, o::Int) = t.le ? Int(t.b[o]) | Int(t.b[o+1]) << 8 : Int(t.b[o]) << 8 | Int(t.b[o+1])
@inline tiff_u32(t::TiffReader, o::Int) = t.le ? Int(t.b[o]) | Int(t.b[o+1]) << 8 | Int(t.b[o+2]) << 16 | Int(t.b[o+3]) << 24 :
                                                 Int(t.b[o]) << 24 | Int(t.b[o+1]) << 16 | Int(t.b[o+2]) << 8 | Int(t.b[o+3])

"A tag's values (BYTE, SHORT or LONG), its data at 1-based offset `o` of the entry."
function tiff_values(t::TiffReader, o::Int)
    typ = tiff_u16(t, o + 2); n = tiff_u32(t, o + 4)
    sz = typ in (1, 2, 6, 7) ? 1 : typ in (3, 8) ? 2 : typ in (4, 9) ? 4 : 0
    sz == 0 && return Int[]
    at = n * sz <= 4 ? o + 8 : tiff_u32(t, o + 8) + 1
    at + n * sz - 1 <= length(t.b) || throw(ImageDecodeError("TIFF: a tag past the end"))
    Int[sz == 1 ? Int(t.b[at+i]) : sz == 2 ? tiff_u16(t, at + 2i) : tiff_u32(t, at + 4i) for i in 0:(n - 1)]
end

"PackBits: runs and literals."
function tiff_packbits(d::AbstractVector{UInt8}, expected::Int)
    out = UInt8[]
    sizehint!(out, expected)
    p = 1
    while p <= length(d) && length(out) < expected
        n = Int(reinterpret(Int8, d[p])); p += 1
        if n >= 0
            append!(out, d[p:min(p + n, length(d))]); p += n + 1
        elseif n != -128
            p <= length(d) && append!(out, fill(d[p], 1 - n)); p += 1
        end
    end
    out
end

"TIFF's LZW: codes of 9 to 12 bits, most significant bit first, widening one code early."
function tiff_lzw(d::AbstractVector{UInt8}, expected::Int)
    length(d) >= 2 && d[1] == 0x00 && d[2] & 0x01 == 0x01 && throw(UnsupportedImageFormat("tiff (old-style LZW)"))
    out = UInt8[]
    sizehint!(out, expected)
    table = Vector{Vector{UInt8}}(undef, 4096)
    for i in 0:255; table[i+1] = UInt8[i]; end
    next = 258; width = 9
    acc = UInt32(0); nacc = 0; p = 1
    prev = Int(-1)
    while true
        while nacc < width
            acc = (acc << 8) | UInt32(p <= length(d) ? d[p] : 0x00); p += 1; nacc += 8
            p > length(d) + 2 && return out
        end
        code = Int((acc >> (nacc - width)) & ((UInt32(1) << width) - 1)); nacc -= width
        if code == 256                                      # clear
            next = 258; width = 9; prev = -1
            continue
        end
        code == 257 && break                                # end of information
        if prev < 0
            code < 256 || throw(ImageDecodeError("TIFF: a bad LZW code"))
            entry = table[code+1]
        elseif code < next
            entry = table[code+1]
            next < 4096 && (table[next+1] = vcat(table[prev+1], entry[1]); next += 1)
        elseif code == next
            entry = vcat(table[prev+1], table[prev+1][1])
            next < 4096 && (table[next+1] = entry; next += 1)
        else
            throw(ImageDecodeError("TIFF: a bad LZW code"))
        end
        append!(out, entry)
        length(out) >= expected && break
        prev = code
        width = next + 1 >= 4096 ? 12 : next + 1 >= 2048 ? 12 : next + 1 >= 1024 ? 11 : next + 1 >= 512 ? 10 : 9
    end
    out
end

"""
    decode_tiff(bytes) -> Raster

The first page of a TIFF: grey, palette or RGB, with its alpha (an extra sample), 8 bits a channel.
"""
function decode_tiff(b::Vector{UInt8})
    length(b) >= 8 || throw(ImageDecodeError("TIFF: too short"))
    le = b[1:2] == b"II"
    le || b[1:2] == b"MM" || throw(ImageDecodeError("not a TIFF file"))
    t = TiffReader(b, le)
    tiff_u16(t, 3) == 42 || throw(UnsupportedImageFormat("tiff (BigTIFF)"))
    ifd = tiff_u32(t, 5) + 1
    ifd + 1 <= length(b) || throw(ImageDecodeError("TIFF: no directory"))
    n = tiff_u16(t, ifd)
    tags = Dict{Int,Vector{Int}}()
    for i in 0:(n - 1)
        o = ifd + 2 + 12i
        o + 11 <= length(b) || break
        tags[tiff_u16(t, o)] = tiff_values(t, o)
    end
    tag(k, default = nothing) = haskey(tags, k) && !isempty(tags[k]) ? tags[k][1] : default
    w = tag(256); h = tag(257)
    (w !== nothing && h !== nothing && w > 0 && h > 0 && w * h <= 1 << 30) || throw(ImageDecodeError("TIFF: a bad size"))
    spp = tag(277, 1)
    bps = get(tags, 258, [1])[1]
    comp = tag(259, 1)
    photo = tag(262, spp >= 3 ? 2 : 1)
    tag(284, 1) == 1 || throw(UnsupportedImageFormat("tiff (planar)"))
    predictor = tag(317, 1)
    tag(339, 1) in (1, 2) || throw(UnsupportedImageFormat("tiff (floating point samples)"))
    bps in (1, 2, 4, 8, 16) || throw(UnsupportedImageFormat("tiff ($bps bits per sample)"))
    photo in (0, 1, 2, 3) || throw(UnsupportedImageFormat("tiff (photometric $photo)"))
    comp in (1, 5, 8, 32946, 32773) || throw(UnsupportedImageFormat("tiff (compression $comp)"))
    (photo == 2 && spp < 3) && throw(ImageDecodeError("TIFF: RGB with $spp samples"))
    extra = get(tags, 338, Int[])
    colour = photo == 2 ? 3 : 1
    has_a = spp > colour && (isempty(extra) || extra[1] in (1, 2))
    associated = has_a && !isempty(extra) && extra[1] == 1
    # the pieces: tiles, or strips (a strip a tile as wide as the image)
    tiled = haskey(tags, 322)
    tw = tiled ? tag(322) : w
    th = tiled ? tag(323) : min(tag(278, h), h)
    offsets = tiled ? get(tags, 324, Int[]) : get(tags, 273, Int[])
    counts = tiled ? get(tags, 325, Int[]) : get(tags, 279, Int[])
    isempty(offsets) && throw(ImageDecodeError("TIFF: no image data"))
    row_bytes = cld(tw * spp * bps, 8)
    samples = zeros(UInt16, w * h * spp)              # every sample, at its own depth
    across = cld(w, tw)
    for (k, off) in enumerate(offsets)
        cnt = k <= length(counts) ? counts[k] : length(b) - off
        raw = view(b, (off + 1):min(off + cnt, length(b)))
        expected = row_bytes * th
        data = comp == 1 ? Vector{UInt8}(raw) :
               comp == 32773 ? tiff_packbits(raw, expected) :
               comp == 5 ? tiff_lzw(raw, expected) :
               transcode(CodecZlib.ZlibDecompressor, Vector{UInt8}(raw))
        length(data) < expected && append!(data, zeros(UInt8, expected - length(data)))
        x0 = tiled ? ((k - 1) % across) * tw : 0
        y0 = tiled ? ((k - 1) ÷ across) * th : (k - 1) * th
        for ty in 0:(th - 1)
            y = y0 + ty
            y >= h && break
            rb = ty * row_bytes
            if predictor == 2                                 # horizontal differencing, per sample
                if bps == 8
                    for i in (spp + 1):(tw * spp)
                        data[rb + i] = data[rb + i] + data[rb + i - spp]
                    end
                elseif bps == 16
                    get16(i) = le ? UInt16(data[rb+2i-1]) | UInt16(data[rb+2i]) << 8 : UInt16(data[rb+2i-1]) << 8 | UInt16(data[rb+2i])
                    for i in (spp + 1):(tw * spp)
                        v = get16(i) + get16(i - spp)
                        le ? (data[rb+2i-1] = UInt8(v & 0xff); data[rb+2i] = UInt8(v >> 8)) : (data[rb+2i-1] = UInt8(v >> 8); data[rb+2i] = UInt8(v & 0xff))
                    end
                end
            end
            for tx in 0:(tw - 1)
                x = x0 + tx
                x >= w && break
                for s in 0:(spp - 1)
                    i = tx * spp + s
                    v = if bps == 8
                        UInt16(data[rb + i + 1])
                    elseif bps == 16
                        le ? UInt16(data[rb+2i+1]) | UInt16(data[rb+2i+2]) << 8 : UInt16(data[rb+2i+1]) << 8 | UInt16(data[rb+2i+2])
                    else
                        bit = i * bps
                        UInt16((data[rb + bit ÷ 8 + 1] >> (8 - bps - bit % 8)) & ((1 << bps) - 1))
                    end
                    samples[(y * w + x) * spp + s + 1] = v
                end
            end
        end
    end
    maxv = (1 << bps) - 1
    to8(v) = bps == 8 ? UInt8(v) : bps == 16 ? UInt8((Int(v) * 255 + 32767) ÷ 65535) : UInt8(div(Int(v) * 255 + maxv ÷ 2, maxv))
    ch = (photo == 2 || photo == 3 ? 3 : 1) + (has_a ? 1 : 0)
    out = Vector{UInt8}(undef, w * h * ch)
    cmap = get(tags, 320, Int[])
    cm8(v) = UInt8((Int(v) * 255 + 32767) ÷ 65535)            # (16-bit colour map entries, rounded as libtiff's users)
    ncm = length(cmap) ÷ 3
    for p in 0:(w * h - 1)
        s = p * spp
        o = p * ch
        if photo == 3
            idx = Int(samples[s+1])
            if idx < ncm
                out[o+1] = cm8(cmap[idx+1]); out[o+2] = cm8(cmap[ncm+idx+1]); out[o+3] = cm8(cmap[2ncm+idx+1])
            else
                out[o+1] = out[o+2] = out[o+3] = 0x00
            end
        elseif photo == 2
            for c in 1:3; out[o+c] = to8(samples[s+c]); end
        else
            g = to8(samples[s+1])
            out[o+1] = photo == 0 ? 0xff - g : g
        end
        if has_a
            a = to8(samples[s+colour+1])
            out[o+ch] = a
            if associated && a != 0xff                     # premultiplied: undone
                for c in 1:(ch - 1)
                    out[o+c] = a == 0 ? 0x00 : UInt8(min(255, div(Int(out[o+c]) * 255 + a ÷ 2, a)))
                end
            end
        end
    end
    Raster(w, h, ch, out; format = :tiff, orientation = clamp(tag(274, 1), 1, 8))
end
