# WebP: reading (the RIFF container, lossless VP8L and, in vp8_decode.jl, lossy VP8 with its ALPH alpha) ------------
#
# As libwebp reads them (RFC 9649): a simple file (one VP8 or VP8L chunk), or an extended one (VP8X) with an alpha
# chunk, metadata, or an animation, whose first frame is read (and its frame count kept, as a GIF's).

# --- the container --------------------------------------------------------------------------------------------------

"The chunks of a RIFF/WEBP file: (fourcc, payload range) in order."
function webp_chunks(b::Vector{UInt8})
    length(b) >= 12 && b[1:4] == b"RIFF" && b[9:12] == b"WEBP" || throw(ImageDecodeError("not a WebP file"))
    out = Tuple{String,UnitRange{Int}}[]
    pos = 13
    while pos + 7 <= length(b)
        tag = String(b[pos:pos+3])
        n = Int(b[pos+4]) | Int(b[pos+5]) << 8 | Int(b[pos+6]) << 16 | Int(b[pos+7]) << 24
        start = pos + 8
        stop = min(start + n - 1, length(b))
        push!(out, (tag, start:stop))
        pos = start + n + isodd(n)
    end
    out
end

"""
    decode_webp(bytes) -> Raster

A WebP image: lossless or lossy (with its alpha), the first frame of an animation (the frame count kept).
"""
function decode_webp(b::Vector{UInt8})
    chunks = webp_chunks(b)
    isempty(chunks) && throw(ImageDecodeError("empty WebP file"))
    frames = 1
    canvas = nothing
    i = findfirst(c -> c[1] == "ANMF", chunks)
    if i !== nothing
        # an animation: the frames' count, and the first frame (its own chunks follow a 16-byte header)
        frames = count(c -> c[1] == "ANMF", chunks)
        x = findfirst(c -> c[1] == "VP8X", chunks)
        if x !== nothing
            p = chunks[x][2]
            canvas = (1 + (Int(b[p[1]+4]) | Int(b[p[1]+5]) << 8 | Int(b[p[1]+6]) << 16),
                      1 + (Int(b[p[1]+7]) | Int(b[p[1]+8]) << 8 | Int(b[p[1]+9]) << 16))
        end
        r = chunks[i][2]
        fx = 2 * (Int(b[r[1]]) | Int(b[r[1]+1]) << 8 | Int(b[r[1]+2]) << 16)
        fy = 2 * (Int(b[r[1]+3]) | Int(b[r[1]+4]) << 8 | Int(b[r[1]+5]) << 16)
        sub = vcat(b"RIFF", zeros(UInt8, 4), b"WEBP", b[r[1]+16:r[end]])
        img = decode_webp_frame(sub, webp_chunks(sub))
        img.frames = frames
        canvas === nothing && return img
        # (placed on the canvas, transparent around it)
        out = Raster(canvas[1], canvas[2], (0, 0, 0, 0))
        img4 = convert_channels(img, 4)
        for y in 0:(img.height - 1), x in 0:(img.width - 1)
            (fx + x < canvas[1] && fy + y < canvas[2]) || continue
            s = (y * img.width + x) * 4; d = ((fy + y) * canvas[1] + fx + x) * 4
            for k in 1:4
                out.data[d+k] = img4.data[s+k]
            end
        end
        out.format = :webp
        out.frames = frames
        return out
    end
    decode_webp_frame(b, chunks)
end

function decode_webp_frame(b::Vector{UInt8}, chunks)
    i = findfirst(c -> c[1] == "VP8L", chunks)
    if i !== nothing
        img = decode_vp8l(view(b, chunks[i][2]))
        img.format = :webp
        return img
    end
    i = findfirst(c -> c[1] == "VP8 ", chunks)
    i === nothing && throw(UnsupportedImageFormat("webp (no image data)"))
    y, u, v, w, h = decode_vp8(view(b, chunks[i][2]))
    a = findfirst(c -> c[1] == "ALPH", chunks)
    img = yuv420_to_raster(y, u, v, w, h)
    if a !== nothing
        alpha = decode_alph(view(b, chunks[a][2]), w, h)
        rgba = Vector{UInt8}(undef, w * h * 4)
        @inbounds for p in 0:(w * h - 1)
            rgba[4p+1] = img.data[3p+1]; rgba[4p+2] = img.data[3p+2]; rgba[4p+3] = img.data[3p+3]; rgba[4p+4] = alpha[p+1]
        end
        img = Raster(w, h, 4, rgba)
    end
    img.format = :webp
    img
end

"An ALPH chunk's alpha plane: raw or VP8L-compressed (its green channel), with its filter undone."
function decode_alph(d::AbstractVector{UInt8}, w::Int, h::Int)
    hdr = d[1]
    method = hdr & 0x03
    filter = (hdr >> 2) & 0x03
    a = if method == 0
        Vector{UInt8}(d[2:min(end, 1 + w * h)])
    else
        argb = decode_vp8l_stream(view(d, 2:length(d)), w, h)
        UInt8[UInt8((p >> 8) & 0xff) for p in argb]
    end
    length(a) < w * h && append!(a, fill(0xff, w * h - length(a)))
    # the prediction filter: horizontal, vertical or gradient (WebP's unfiltering, row by row)
    if filter != 0
        @inbounds for y in 0:(h - 1), x in 0:(w - 1)
            i = y * w + x + 1
            pred = if y == 0
                x == 0 ? 0 : Int(a[i-1])
            elseif x == 0
                Int(a[i-w])
            elseif filter == 1
                Int(a[i-1])
            elseif filter == 2
                Int(a[i-w])
            else
                clamp(Int(a[i-1]) + Int(a[i-w]) - Int(a[i-w-1]), 0, 255)
            end
            a[i] = UInt8((Int(a[i]) + pred) & 0xff)
        end
    end
    a
end

# --- lossless: VP8L -------------------------------------------------------------------------------------------------

mutable struct LSBReader
    data::Vector{UInt8}
    pos::Int          # next byte to load (1-based)
    acc::UInt64
    n::Int            # bits in acc
end
LSBReader(d::AbstractVector{UInt8}) = LSBReader(Vector{UInt8}(d), 1, 0, 0)
@inline function lsb_fill!(r::LSBReader)
    while r.n <= 56
        b = r.pos <= length(r.data) ? r.data[r.pos] : 0x00
        r.pos += 1
        r.acc |= UInt64(b) << r.n
        r.n += 8
    end
end
@inline function lsb_bits!(r::LSBReader, k::Integer)
    k == 0 && return 0
    r.n < k && lsb_fill!(r)
    v = Int(r.acc & ((UInt64(1) << k) - 1))
    r.acc >>= k
    r.n -= k
    v
end
@inline function lsb_peek!(r::LSBReader, k::Integer)
    r.n < k && lsb_fill!(r)
    Int(r.acc & ((UInt64(1) << k) - 1))
end
@inline function lsb_skip!(r::LSBReader, k::Integer)
    r.acc >>= k
    r.n -= k
end
lsb_overrun(r::LSBReader) = r.pos - 1 - r.n ÷ 8 > length(r.data) + 8

# A canonical prefix code, decoded with an 8-bit table and, for longer codes, one bit at a time.
struct VP8LCode
    single::Int                  # >= 0: the only symbol (read with no bits)
    table::Vector{Int32}         # 256 entries: symbol << 4 | length, or -1 for a longer code
    counts::Vector{Int}          # codes of each length 1..15
    symbols::Vector{Int}         # symbols in canonical order
end
const VP8L_TABLE_BITS = 8
function VP8LCode(lens::Vector{Int})
    used = findall(>(0), lens)
    isempty(used) && return VP8LCode(0, Int32[], Int[], Int[])     # (an empty code: never read, symbol 0)
    length(used) == 1 && return VP8LCode(used[1] - 1, Int32[], Int[], Int[])
    counts = zeros(Int, 15)
    for l in lens
        l > 0 && (counts[l] += 1)
    end
    # the code must be complete
    left = 1
    for l in 1:15
        left = 2left - counts[l]
        left < 0 && throw(ImageDecodeError("WebP: an oversubscribed prefix code"))
    end
    left == 0 || throw(ImageDecodeError("WebP: an incomplete prefix code"))
    symbols = Int[]
    for l in 1:15, (s, sl) in enumerate(lens)
        sl == l && push!(symbols, s - 1)
    end
    table = fill(Int32(-1), 1 << VP8L_TABLE_BITS)
    code = 0
    k = 1
    for l in 1:15
        for _ in 1:counts[l]
            if l <= VP8L_TABLE_BITS
                # (the code's bits come first-bit-lowest in the stream: reversed)
                rev = 0
                for j in 0:(l - 1)
                    rev |= ((code >> (l - 1 - j)) & 1) << j
                end
                step = 1 << l
                for t in rev:step:((1 << VP8L_TABLE_BITS) - 1)
                    table[t+1] = Int32(symbols[k] << 4 | l)
                end
            end
            code += 1
            k += 1
        end
        code <<= 1
    end
    VP8LCode(-1, table, counts, symbols)
end
@inline function read_symbol(r::LSBReader, c::VP8LCode)
    c.single >= 0 && return c.single
    e = c.table[lsb_peek!(r, VP8L_TABLE_BITS)+1]
    if e >= 0
        lsb_skip!(r, e & 0x0f)
        return Int(e >> 4)
    end
    # longer than the table: canonical decoding bit by bit
    code = 0; first = 0; index = 0
    for l in 1:15
        code |= lsb_bits!(r, 1)
        cnt = c.counts[l]
        code - first < cnt && return c.symbols[index + code - first + 1]
        index += cnt
        first = (first + cnt) << 1
        code <<= 1
    end
    throw(ImageDecodeError("WebP: a bad prefix code"))
end

# (the code length codes come in webp.jl's VP8L_CODE_LENGTH_ORDER)
function read_prefix_code(r::LSBReader, alphabet::Int)
    lens = zeros(Int, alphabet)
    if lsb_bits!(r, 1) == 1                       # a simple code: one or two symbols
        nsym = lsb_bits!(r, 1) + 1
        s0 = lsb_bits!(r, lsb_bits!(r, 1) == 1 ? 8 : 1)
        s0 < alphabet || throw(ImageDecodeError("WebP: a bad simple code"))
        if nsym == 1
            return VP8LCode(s0, Int32[], Int[], Int[])
        end
        s1 = lsb_bits!(r, 8)
        s1 < alphabet || throw(ImageDecodeError("WebP: a bad simple code"))
        lens[s0+1] = 1; lens[s1+1] = 1
        return VP8LCode(lens)
    end
    clens = zeros(Int, 19)
    n = 4 + lsb_bits!(r, 4)
    for i in 1:n
        clens[VP8L_CODE_LENGTH_ORDER[i]+1] = lsb_bits!(r, 3)
    end
    lcode = VP8LCode(clens)
    max_symbol = alphabet
    if lsb_bits!(r, 1) == 1
        nbits = 2 + 2 * lsb_bits!(r, 3)
        max_symbol = 2 + lsb_bits!(r, nbits)
        max_symbol > alphabet && throw(ImageDecodeError("WebP: a bad code length count"))
    end
    prev = 8
    s = 1
    while s <= alphabet
        max_symbol == 0 && break
        max_symbol -= 1
        c = read_symbol(r, lcode)
        if c < 16
            lens[s] = c
            s += 1
            c != 0 && (prev = c)
        else
            rep, val = c == 16 ? (3 + lsb_bits!(r, 2), prev) : c == 17 ? (3 + lsb_bits!(r, 3), 0) : (11 + lsb_bits!(r, 7), 0)
            s + rep - 1 > alphabet && throw(ImageDecodeError("WebP: code lengths overrun"))
            for _ in 1:rep
                lens[s] = val
                s += 1
            end
        end
    end
    VP8LCode(lens)
end

# the (x, y) offsets the first 120 distance codes stand for
const VP8L_DISTANCE_MAP = (
    (0, 1), (1, 0), (1, 1), (-1, 1), (0, 2), (2, 0), (1, 2), (-1, 2), (2, 1), (-2, 1), (2, 2), (-2, 2), (0, 3), (3, 0),
    (1, 3), (-1, 3), (3, 1), (-3, 1), (2, 3), (-2, 3), (3, 2), (-3, 2), (0, 4), (4, 0), (1, 4), (-1, 4), (4, 1), (-4, 1),
    (3, 3), (-3, 3), (2, 4), (-2, 4), (4, 2), (-4, 2), (0, 5), (3, 4), (-3, 4), (4, 3), (-4, 3), (5, 0), (1, 5), (-1, 5),
    (5, 1), (-5, 1), (2, 5), (-2, 5), (5, 2), (-5, 2), (4, 4), (-4, 4), (3, 5), (-3, 5), (5, 3), (-5, 3), (0, 6), (6, 0),
    (1, 6), (-1, 6), (6, 1), (-6, 1), (2, 6), (-2, 6), (6, 2), (-6, 2), (4, 5), (-4, 5), (5, 4), (-5, 4), (3, 6), (-3, 6),
    (6, 3), (-6, 3), (0, 7), (7, 0), (1, 7), (-1, 7), (5, 5), (-5, 5), (7, 1), (-7, 1), (4, 6), (-4, 6), (6, 4), (-6, 4),
    (2, 7), (-2, 7), (7, 2), (-7, 2), (3, 7), (-3, 7), (7, 3), (-7, 3), (5, 6), (-5, 6), (6, 5), (-6, 5), (8, 0), (4, 7),
    (-4, 7), (7, 4), (-7, 4), (8, 1), (8, 2), (6, 6), (-6, 6), (8, 3), (5, 7), (-5, 7), (7, 5), (-7, 5), (8, 4), (6, 7),
    (-6, 7), (7, 6), (-7, 6), (8, 5), (7, 7), (-7, 7), (8, 6), (8, 7))

@inline function vp8l_prefix_value(r::LSBReader, sym::Int)
    sym < 4 && return sym + 1
    extra = (sym - 2) >> 1
    ((2 + (sym & 1)) << extra) + lsb_bits!(r, extra) + 1
end

"An entropy-coded image of `w`×`h` ARGB pixels; `main` for the image itself (which may have meta prefix codes)."
function read_entropy_image(r::LSBReader, w::Int, h::Int, main::Bool)
    cache_bits = 0
    if lsb_bits!(r, 1) == 1
        cache_bits = lsb_bits!(r, 4)
        1 <= cache_bits <= 11 || throw(ImageDecodeError("WebP: a bad colour cache size"))
    end
    prefix_bits = 0
    meta = UInt32[]
    meta_w = 1
    ngroups = 1
    if main && lsb_bits!(r, 1) == 1
        prefix_bits = lsb_bits!(r, 3) + 2
        meta_w = cld(w, 1 << prefix_bits)
        meta = read_entropy_image(r, meta_w, cld(h, 1 << prefix_bits), false)
        ngroups = 1 + maximum(p -> Int((p >> 8) & 0xffff), meta)
    end
    cache_size = cache_bits == 0 ? 0 : 1 << cache_bits
    groups = Vector{NTuple{5,VP8LCode}}(undef, ngroups)
    for g in 1:ngroups
        groups[g] = (read_prefix_code(r, 256 + 24 + cache_size), read_prefix_code(r, 256), read_prefix_code(r, 256),
                     read_prefix_code(r, 256), read_prefix_code(r, 40))
    end
    cache = zeros(UInt32, cache_size)
    out = Vector{UInt32}(undef, w * h)
    total = w * h
    p = 1
    last_cached = 1
    shift = 32 - cache_bits
    @inbounds while p <= total
        x = (p - 1) % w; y = (p - 1) ÷ w
        g = isempty(meta) ? groups[1] : groups[Int((meta[(y >> prefix_bits) * meta_w + (x >> prefix_bits) + 1] >> 8) & 0xffff) + 1]
        s = read_symbol(r, g[1])
        if s < 256
            red = read_symbol(r, g[2]); blue = read_symbol(r, g[3]); alpha = read_symbol(r, g[4])
            out[p] = UInt32(alpha) << 24 | UInt32(red) << 16 | UInt32(s) << 8 | UInt32(blue)
            p += 1
        elseif s < 280
            len = vp8l_prefix_value(r, s - 256)
            dsym = read_symbol(r, g[5])
            dcode = vp8l_prefix_value(r, dsym)
            dist = if dcode > 120
                dcode - 120
            else
                xi, yi = VP8L_DISTANCE_MAP[dcode]
                max(1, xi + yi * w)
            end
            (dist >= p || p + len - 1 > total) && throw(ImageDecodeError("WebP: a bad backward reference"))
            for k in 0:(len - 1)
                out[p+k] = out[p+k-dist]
            end
            p += len
        else
            ci = s - 280
            ci < cache_size || throw(ImageDecodeError("WebP: a bad colour cache index"))
            # (the cache holds every pixel decoded so far)
            while last_cached < p
                c = out[last_cached]
                cache[((0x1e35a7bd * c) >> shift) + 1] = c
                last_cached += 1
            end
            out[p] = cache[ci+1]
            p += 1
        end
        if cache_size > 0
            while last_cached < p
                c = out[last_cached]
                cache[((0x1e35a7bd * c) >> shift) + 1] = c
                last_cached += 1
            end
        end
        lsb_overrun(r) && throw(ImageDecodeError("WebP: truncated lossless data"))
    end
    out
end

@inline vp8l_add(a::UInt32, b::UInt32) =
    (((a & 0xff00ff00) + (b & 0xff00ff00)) & 0xff00ff00) | (((a & 0x00ff00ff) + (b & 0x00ff00ff)) & 0x00ff00ff)
@inline vp8l_avg2(a::UInt32, b::UInt32) = (((a ⊻ b) & 0xfefefefe) >> 1) + (a & b)
@inline function vp8l_select(l::UInt32, t::UInt32, tl::UInt32)
    pl = 0; pt = 0
    for s in (24, 16, 8, 0)
        a = Int((l >> s) & 0xff); b = Int((t >> s) & 0xff); c = Int((tl >> s) & 0xff)
        p = a + b - c
        pl += abs(p - a); pt += abs(p - b)
    end
    pl < pt ? l : t
end
@inline function vp8l_clamp_full(a::UInt32, b::UInt32, c::UInt32)
    v = UInt32(0)
    for s in (24, 16, 8, 0)
        v |= UInt32(clamp(Int((a >> s) & 0xff) + Int((b >> s) & 0xff) - Int((c >> s) & 0xff), 0, 255)) << s
    end
    v
end
@inline function vp8l_clamp_half(a::UInt32, b::UInt32)
    v = UInt32(0)
    for s in (24, 16, 8, 0)
        x = Int((a >> s) & 0xff); y = Int((b >> s) & 0xff)
        v |= UInt32(clamp(x + div(x - y, 2), 0, 255)) << s
    end
    v
end
@inline function vp8l_predict(mode::Int, l::UInt32, t::UInt32, tr::UInt32, tl::UInt32)
    mode == 0 && return 0xff000000
    mode == 1 && return l
    mode == 2 && return t
    mode == 3 && return tr
    mode == 4 && return tl
    mode == 5 && return vp8l_avg2(vp8l_avg2(l, tr), t)
    mode == 6 && return vp8l_avg2(l, tl)
    mode == 7 && return vp8l_avg2(l, t)
    mode == 8 && return vp8l_avg2(tl, t)
    mode == 9 && return vp8l_avg2(t, tr)
    mode == 10 && return vp8l_avg2(vp8l_avg2(l, tl), vp8l_avg2(t, tr))
    mode == 11 && return vp8l_select(l, t, tl)
    mode == 12 && return vp8l_clamp_full(l, t, tl)
    mode == 13 && return vp8l_clamp_half(vp8l_avg2(l, t), tl)
    0xff000000            # (14 and 15: as 0, libwebp's)
end
@inline ctd(t::UInt32, c::UInt32) = (Int(reinterpret(Int8, UInt8(t & 0xff))) * Int(reinterpret(Int8, UInt8(c & 0xff)))) >> 5

function vp8l_inverse!(px::Vector{UInt32}, w::Int, h::Int, tr)
    kind = tr[1]
    if kind == 2                                          # subtract green
        @inbounds for i in eachindex(px)
            p = px[i]; g = (p >> 8) & 0xff
            px[i] = (p & 0xff00ff00) | ((((p >> 16) + g) & 0xff) << 16) | (((p & 0xff) + g) & 0xff)
        end
    elseif kind == 0                                      # predictor
        bits, data = tr[2], tr[3]
        bw = cld(w, 1 << bits)
        @inbounds for y in 0:(h - 1), x in 0:(w - 1)
            i = y * w + x + 1
            pred = if y == 0
                x == 0 ? 0xff000000 : px[i-1]
            elseif x == 0
                px[i-w]
            else
                mode = Int((data[(y >> bits) * bw + (x >> bits) + 1] >> 8) & 0x0f)
                # (the rightmost column's top-right is the row's first pixel: i - w + 1 wraps there)
                vp8l_predict(mode, px[i-1], px[i-w], px[i-w+1], px[i-w-1])
            end
            px[i] = vp8l_add(px[i], pred)
        end
    elseif kind == 1                                      # colour transform
        bits, data = tr[2], tr[3]
        bw = cld(w, 1 << bits)
        @inbounds for y in 0:(h - 1), x in 0:(w - 1)
            i = y * w + x + 1
            e = data[(y >> bits) * bw + (x >> bits) + 1]
            g2r = e & 0xff; g2b = (e >> 8) & 0xff; r2b = (e >> 16) & 0xff
            p = px[i]
            g = (p >> 8) & 0xff
            red = Int((p >> 16) & 0xff) + ctd(g2r, g)
            red &= 0xff
            blue = Int(p & 0xff) + ctd(g2b, g) + ctd(r2b, UInt32(red))
            px[i] = (p & 0xff00ff00) | (UInt32(red) << 16) | UInt32(blue & 0xff)
        end
    end
    px
end

"Decode a VP8L bitstream (after its 5-byte header) of `w`×`h` pixels: ARGB values, row by row."
function decode_vp8l_stream(d::AbstractVector{UInt8}, w::Int, h::Int)
    r = LSBReader(d)
    transforms = Any[]
    seen = falses(4)
    xsize = w
    while lsb_bits!(r, 1) == 1
        kind = lsb_bits!(r, 2)
        seen[kind+1] && throw(ImageDecodeError("WebP: a transform used twice"))
        seen[kind+1] = true
        if kind == 0 || kind == 1
            bits = lsb_bits!(r, 3) + 2
            data = read_entropy_image(r, cld(xsize, 1 << bits), cld(h, 1 << bits), false)
            push!(transforms, (kind, bits, data, xsize))
        elseif kind == 2
            push!(transforms, (2, 0, UInt32[], xsize))
        else
            n = lsb_bits!(r, 8) + 1
            pal = read_entropy_image(r, n, 1, false)
            for i in 2:n
                pal[i] = vp8l_add(pal[i], pal[i-1])
            end
            wbits = n <= 2 ? 3 : n <= 4 ? 2 : n <= 16 ? 1 : 0
            push!(transforms, (3, wbits, pal, xsize))
            xsize = cld(xsize, 1 << wbits)
        end
    end
    px = read_entropy_image(r, xsize, h, true)
    for tr in Iterators.reverse(transforms)
        if tr[1] == 3
            wbits, pal, full = tr[2], tr[3], tr[4]
            out = Vector{UInt32}(undef, full * h)
            per = 1 << wbits
            bpp = 8 >> wbits
            mask = (1 << bpp) - 1
            packed_w = cld(full, per)
            @inbounds for y in 0:(h - 1), x in 0:(full - 1)
                g = Int((px[y * packed_w + (x >> wbits) + 1] >> 8) & 0xff)
                idx = wbits == 0 ? g : (g >> ((x & (per - 1)) * bpp)) & mask
                out[y * full + x + 1] = idx < length(pal) ? pal[idx+1] : 0x00000000
            end
            px = out
        else
            vp8l_inverse!(px, tr[4], h, tr)
        end
    end
    px
end

"A VP8L chunk's image."
function decode_vp8l(d::AbstractVector{UInt8})
    length(d) >= 5 && d[1] == 0x2f || throw(ImageDecodeError("not a VP8L bitstream"))
    v = UInt32(d[2]) | UInt32(d[3]) << 8 | UInt32(d[4]) << 16 | UInt32(d[5]) << 24
    w = Int(v & 0x3fff) + 1
    h = Int((v >> 14) & 0x3fff) + 1
    alpha = (v >> 28) & 1 == 1
    (v >> 29) == 0 || throw(ImageDecodeError("WebP: an unknown VP8L version"))
    px = decode_vp8l_stream(view(d, 6:length(d)), w, h)
    ch = alpha ? 4 : 3
    data = Vector{UInt8}(undef, w * h * ch)
    @inbounds for i in 0:(w * h - 1)
        p = px[i+1]
        data[ch*i+1] = UInt8((p >> 16) & 0xff); data[ch*i+2] = UInt8((p >> 8) & 0xff); data[ch*i+3] = UInt8(p & 0xff)
        alpha && (data[ch*i+4] = UInt8(p >> 24))
    end
    Raster(w, h, ch, data)
end
