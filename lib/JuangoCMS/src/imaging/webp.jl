# WebP: lossless (VP8L) encoding ----------------------------------------------------------------------------------
#
# The encoder applies the subtract-green transform and a predictor transform (one predictor for the whole image,
# whichever of left, top or gradient leaves the smallest residuals), then codes the residuals with Huffman codes and
# backward references for runs (copies of the pixel to the left or above). Lossy WebP is vp8_encode.jl's.

mutable struct BitWriterLSB
    out::Vector{UInt8}
    acc::UInt64
    n::Int
end
BitWriterLSB() = BitWriterLSB(UInt8[], 0, 0)
@inline function putbits!(w::BitWriterLSB, v::Integer, nbits::Integer)
    nbits == 0 && return
    w.acc |= (UInt64(v) & ((UInt64(1) << nbits) - 1)) << w.n
    w.n += nbits
    while w.n >= 8
        push!(w.out, UInt8(w.acc & 0xff))
        w.acc >>= 8
        w.n -= 8
    end
end
function finish!(w::BitWriterLSB)
    w.n > 0 && push!(w.out, UInt8(w.acc & 0xff))
    w.acc = 0; w.n = 0
    w.out
end

# Code lengths (at most `maxlen` bits) for the frequencies: Huffman's, then flattened until short enough.
function limited_code_lengths(freq::Vector{Int}, maxlen::Int)
    n = length(freq)
    lens = zeros(Int, n)
    used = [i for i in 1:n if freq[i] > 0]
    isempty(used) && return lens
    length(used) == 1 && (lens[used[1]] = 1; return lens)
    f = copy(freq)
    while true
        # Huffman by repeated merging of the two lightest nodes
        nodes = [(f[i], [i]) for i in used]
        depth = zeros(Int, n)
        while length(nodes) > 1
            sort!(nodes; by = first)
            a = popfirst!(nodes); b = popfirst!(nodes)
            for i in a[2]; depth[i] += 1; end
            for i in b[2]; depth[i] += 1; end
            push!(nodes, (a[1] + b[1], vcat(a[2], b[2])))
        end
        if maximum(depth) <= maxlen
            return depth
        end
        # too deep: flatten the distribution and try again
        for i in used
            f[i] = max(1, f[i] >> 1) + 1
        end
    end
end

# Canonical codes (bit-reversed, for an LSB-first writer) from code lengths.
function canonical_codes(lens::Vector{Int})
    maxl = maximum(lens; init = 0)
    codes = zeros(UInt32, length(lens))
    maxl == 0 && return codes
    bl_count = zeros(Int, maxl + 1)
    for l in lens
        l > 0 && (bl_count[l+1] += 1)
    end
    next = zeros(Int, maxl + 2)
    code = 0
    for bits in 1:maxl
        code = (code + bl_count[bits]) << 1
        next[bits+1] = code
    end
    for (i, l) in enumerate(lens)
        l == 0 && continue
        c = next[l+1]; next[l+1] += 1
        r = 0
        for k in 0:(l - 1)
            r = (r << 1) | ((c >> k) & 1)
        end
        codes[i] = UInt32(r)
    end
    codes
end

const VP8L_CODE_LENGTH_ORDER = (17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)

struct PrefixCode
    lens::Vector{Int}
    codes::Vector{UInt32}
end
@inline function putsym!(w::BitWriterLSB, c::PrefixCode, s::Int)
    l = c.lens[s+1]
    l > 0 && putbits!(w, c.codes[s+1], l)
end

# Write a prefix code for the frequencies and return it (single-symbol codes take no bits per symbol).
function write_prefix_code!(w::BitWriterLSB, freq::Vector{Int})
    n = length(freq)
    used = [i - 1 for i in 1:n if freq[i] > 0]
    if length(used) <= 2 && all(<(256), used)
        putbits!(w, 1, 1)                                   # a simple code
        isempty(used) && (used = [0])
        putbits!(w, length(used) - 1, 1)
        if used[1] < 2
            putbits!(w, 0, 1); putbits!(w, used[1], 1)
        else
            putbits!(w, 1, 1); putbits!(w, used[1], 8)
        end
        length(used) == 2 && putbits!(w, used[2], 8)
        lens = zeros(Int, n)
        if length(used) == 2
            lens[used[1]+1] = 1; lens[used[2]+1] = 1
        end
        codes = zeros(UInt32, n)
        length(used) == 2 && (codes[used[2]+1] = 1)
        return PrefixCode(lens, codes)
    end
    lens = limited_code_lengths(freq, 15)
    # the code lengths, run-length coded with the code length code (16: repeat previous, 17/18: zeros)
    syms = Tuple{Int,Int,Int}[]                             # (symbol, extra bits value, extra bit count)
    i = 1
    prev = 8
    while i <= n
        l = lens[i]
        run = 1
        while i + run <= n && lens[i+run] == l
            run += 1
        end
        if l == 0 && run >= 3
            r = min(run, 138)
            r <= 10 ? push!(syms, (17, r - 3, 3)) : push!(syms, (18, r - 11, 7))
            i += r
            continue
        end
        if l != 0 && l == prev && run >= 3
            r = min(run, 6)
            push!(syms, (16, r - 3, 2))
            i += r
            continue
        end
        push!(syms, (l, 0, 0))
        l != 0 && (prev = l)
        i += 1
    end
    clfreq = zeros(Int, 19)
    for (s, _, _) in syms
        clfreq[s+1] += 1
    end
    cllens = limited_code_lengths(clfreq, 7)
    if count(>(0), cllens) == 1                             # one code length symbol: give it a partner, so it has 1 bit
        j = findfirst(==(0), cllens); cllens[j] = 1
        cllens[findfirst(>(0), clfreq)] = 1
    end
    clcodes = canonical_codes(cllens)
    putbits!(w, 0, 1)                                       # a normal code
    ncl = 19
    while ncl > 4 && cllens[VP8L_CODE_LENGTH_ORDER[ncl]+1] == 0
        ncl -= 1
    end
    putbits!(w, ncl - 4, 4)
    for k in 1:ncl
        putbits!(w, cllens[VP8L_CODE_LENGTH_ORDER[k]+1], 3)
    end
    putbits!(w, 0, 1)                                       # max_symbol: the whole alphabet
    for (s, v, nb) in syms
        cllens[s+1] > 0 && putbits!(w, clcodes[s+1], cllens[s+1])
        nb > 0 && putbits!(w, v, nb)
    end
    if count(>(0), lens) == 1
        # a code with one symbol is read as zero bits long
        return PrefixCode(zeros(Int, n), zeros(UInt32, n))
    end
    PrefixCode(lens, canonical_codes(lens))
end

# VP8L's prefix coding of lengths and distances: (prefix symbol, extra bits value, extra bit count).
@inline function vp8l_prefix(v::Int)
    v <= 4 && return (v - 1, 0, 0)
    d = v - 1
    hb = 63 - leading_zeros(d)
    second = (d >> (hb - 1)) & 1
    extra = hb - 1
    (2hb + second, d & ((1 << extra) - 1), extra)
end

# Entropy-code an ARGB image (UInt32 per pixel) with optional runs; `main` images have the meta prefix bit.
function write_entropy_image!(w::BitWriterLSB, px::Vector{UInt32}, width::Int; main::Bool)
    n = length(px)
    # tokens: literal (-1, argb) or copy (length, distance code)
    toks = Tuple{Int,Int}[]
    i = 1
    while i <= n
        best = 0; bestcode = 0
        if i > 1                                            # copy of the pixel to the left (distance code 2)
            l = 0
            while i + l <= n && l < 4096 && px[i+l] == px[i+l-1]
                l += 1
            end
            l > best && (best = l; bestcode = 2)
        end
        if i > width                                        # copy of the pixel above (distance code 1)
            l = 0
            while i + l <= n && l < 4096 && px[i+l] == px[i+l-width]
                l += 1
            end
            l > best && (best = l; bestcode = 1)
        end
        if best >= 3
            push!(toks, (best, bestcode))
            i += best
        else
            push!(toks, (-1, Int(px[i])))
            i += 1
        end
    end
    fg = zeros(Int, 256 + 24); fr = zeros(Int, 256); fb = zeros(Int, 256); fa = zeros(Int, 256); fd = zeros(Int, 40)
    for (a, b) in toks
        if a < 0
            fg[((b >> 8) & 0xff) + 1] += 1; fr[((b >> 16) & 0xff) + 1] += 1; fb[(b & 0xff) + 1] += 1; fa[((b >> 24) & 0xff) + 1] += 1
        else
            fg[256 + vp8l_prefix(a)[1] + 1] += 1
            fd[vp8l_prefix(b)[1] + 1] += 1
        end
    end
    putbits!(w, 0, 1)                                       # no color cache
    main && putbits!(w, 0, 1)                               # no meta prefix codes
    cg = write_prefix_code!(w, fg); cr = write_prefix_code!(w, fr); cb = write_prefix_code!(w, fb)
    ca = write_prefix_code!(w, fa); cd = write_prefix_code!(w, fd)
    for (a, b) in toks
        if a < 0
            putsym!(w, cg, (b >> 8) & 0xff); putsym!(w, cr, (b >> 16) & 0xff); putsym!(w, cb, b & 0xff); putsym!(w, ca, (b >> 24) & 0xff)
        else
            s, v, nb = vp8l_prefix(a)
            putsym!(w, cg, 256 + s); putbits!(w, v, nb)
            s, v, nb = vp8l_prefix(b)
            putsym!(w, cd, s); putbits!(w, v, nb)
        end
    end
end

@inline argb_sub(a::UInt32, b::UInt32) = (((a & 0xff00ff00) | 0x00ff00ff) - (b & 0xff00ff00)) & 0xff00ff00 |
                                          (((a & 0x00ff00ff) | 0xff00ff00) - (b & 0x00ff00ff)) & 0x00ff00ff
@inline function clamp_add_sub_full(l::UInt32, t::UInt32, tl::UInt32)
    r = UInt32(0)
    for sh in (0, 8, 16, 24)
        v = clamp(Int((l >> sh) & 0xff) + Int((t >> sh) & 0xff) - Int((tl >> sh) & 0xff), 0, 255)
        r |= UInt32(v) << sh
    end
    r
end

function predict(px::Vector{UInt32}, w::Int, h::Int, mode::Int)
    out = similar(px)
    @inbounds for y in 0:(h - 1), x in 0:(w - 1)
        i = y * w + x + 1
        pred = if y == 0 && x == 0
            0xff000000
        elseif y == 0
            px[i-1]
        elseif x == 0
            px[i-w]
        elseif mode == 1
            px[i-1]
        elseif mode == 2
            px[i-w]
        else
            clamp_add_sub_full(px[i-1], px[i-w], px[i-w-1])
        end
        out[i] = argb_sub(px[i], pred)
    end
    out
end

function residual_cost(res::Vector{UInt32})
    c = 0
    @inbounds for v in res
        for sh in (0, 8, 16, 24)
            b = Int((v >> sh) & 0xff)
            c += min(b, 256 - b)
        end
    end
    c
end

"""
    save_as_webp(img; quality=80, lossless=false) -> Vector{UInt8}

Encode as WebP: lossy (VP8, with `quality` from 0 to 100, and an ALPH chunk for transparency; vp8_encode.jl), or
lossless (VP8L) with `lossless = true`, as Willow's `save_as_webp`.
"""
save_as_webp(r::Raster; quality::Integer = 80, lossless::Bool = false) =
    lossless ? save_as_webp_lossless(r) : save_as_webp_lossy(r; quality)

"A lossless WebP (VP8L) of the image."
function save_as_webp_lossless(r::Raster)
    (r.width <= 16384 && r.height <= 16384) || throw(ArgumentError("WebP images are at most 16384×16384"))
    rgba = convert_channels(r, 4)
    W, H = r.width, r.height
    d = rgba.data
    px = Vector{UInt32}(undef, W * H)
    alpha_used = false
    @inbounds for i in 0:(W * H - 1)
        a = d[4i+4]
        a != 0xff && (alpha_used = true)
        g = UInt32(d[4i+2])
        rr = (UInt32(d[4i+1]) - g) & 0xff                  # subtract green
        bb = (UInt32(d[4i+3]) - g) & 0xff
        px[i+1] = (UInt32(a) << 24) | (rr << 16) | (g << 8) | bb
    end
    best_mode = 1; best = predict(px, W, H, 1); bestc = residual_cost(best)
    for m in (2, 12)
        res = predict(px, W, H, m)
        c = residual_cost(res)
        c < bestc && (best = res; bestc = c; best_mode = m)
    end
    w = BitWriterLSB()
    putbits!(w, 0x2f, 8)
    putbits!(w, W - 1, 14); putbits!(w, H - 1, 14); putbits!(w, alpha_used ? 1 : 0, 1); putbits!(w, 0, 3)
    # transforms (read by the decoder in this order, undone in reverse): subtract green, then predictor
    putbits!(w, 1, 1); putbits!(w, 2, 2)                    # SUBTRACT_GREEN_TRANSFORM
    putbits!(w, 1, 1); putbits!(w, 0, 2)                    # PREDICTOR_TRANSFORM
    size_bits = 9
    putbits!(w, size_bits - 2, 3)
    bw = cld(W, 1 << size_bits); bh = cld(H, 1 << size_bits)
    write_entropy_image!(w, fill(UInt32(best_mode) << 8, bw * bh), bw; main = false)
    putbits!(w, 0, 1)                                       # no more transforms
    write_entropy_image!(w, best, W; main = true)
    data = finish!(w)
    io = IOBuffer()
    chunk = length(data)
    write(io, b"RIFF", htol(UInt32(4 + 8 + chunk + isodd(chunk))), b"WEBP", b"VP8L", htol(UInt32(chunk)), data)
    isodd(chunk) && write(io, 0x00)
    take!(io)
end
