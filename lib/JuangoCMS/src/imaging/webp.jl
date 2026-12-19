# WebP: lossless (VP8L) encoding ----------------------------------------------------------------------------------
#
# As libwebp's encoder, in outline (#444, #448, #466, #471; see webp.NOTICE): an image of at most 256 colours gets a
# palette (the colour-indexing transform, its pixels bundled two, four or eight to a byte when there are few colours; in
# libwebp's orders, and with a predictor on the indices where that's smaller); any other image (and one of 17-256
# colours, where that comes out smaller) gets subtract-green, a predictor per tile (whichever of the 14 modes costs
# least against the residuals' histograms so far; a small image also tries one mode for the whole picture) and a
# cross-colour transform per tile (a small image also tries fewer transforms, a tiny one no cross-colour); unless
# `exact`, a transparent pixel's colour residual is 0, and with near-lossless the residuals (or without the predictor
# the pixels) are rounded where the image isn't smooth. The pixels are then coded with LZ77 backward references
# (libwebp's: its hash chains, RLE and, for a few colours, nearby 2D distances only; then its cost-based search; the
# short 2D codes for nearby pixels), the colour cache of the size estimated to cost least, and Huffman codes (their
# lengths evened out for run-length coding, as libwebp's). Lossy WebP is vp8_encode.jl's.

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

# Code lengths (at most `maxlen` bits) for the frequencies: Huffman's (two queues over the sorted weights), then the
# weights flattened until the code is short enough.
function limited_code_lengths(freq::Vector{Int}, maxlen::Int)
    n = length(freq)
    lens = zeros(Int, n)
    used = [i for i in 1:n if freq[i] > 0]
    isempty(used) && return lens
    length(used) == 1 && (lens[used[1]] = 1; return lens)
    f = freq[used]
    m = length(used)
    weight = Vector{Int}(undef, 2m - 1)
    parent = zeros(Int, 2m - 1)
    depth = zeros(Int, 2m - 1)
    while true
        order = sortperm(f)
        for k in 1:m
            weight[k] = f[order[k]]
        end
        q1 = 1; q2 = m + 1
        for k in (m + 1):(2m - 1)
            x = (q1 <= m && (q2 >= k || weight[q1] <= weight[q2])) ? (q1 += 1; q1 - 1) : (q2 += 1; q2 - 1)
            y = (q1 <= m && (q2 >= k || weight[q1] <= weight[q2])) ? (q1 += 1; q1 - 1) : (q2 += 1; q2 - 1)
            weight[k] = weight[x] + weight[y]
            parent[x] = k; parent[y] = k
        end
        depth[2m-1] = 0
        for k in (2m - 2):-1:1
            depth[k] = depth[parent[k]] + 1
        end
        if maximum(view(depth, 1:m)) <= maxlen
            for k in 1:m
                lens[used[order[k]]] = depth[k]
            end
            return lens
        end
        for i in 1:m                                        # too deep: flatten the distribution and try again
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

"""
libwebp's OptimizeHuffmanForRle: the counts evened out over stretches where they're close (and stretches of zeros
kept), so the code lengths come in runs that the code length code's repeats describe cheaply.
"""
function vp8le_rle_counts(freq::Vector{Int})
    counts = copy(freq)
    len = length(counts)
    while len > 0 && counts[len] == 0
        len -= 1
    end
    len == 0 && return counts
    good = falses(len)
    sym = counts[1]; stride = 0
    for i in 0:len                                          # (0-based, as libwebp's)
        if i == len || counts[i+1] != sym
            if (sym == 0 && stride >= 5) || (sym != 0 && stride >= 7)
                for k in 0:(stride - 1); good[i-k] = true; end
            end
            stride = 1
            i != len && (sym = counts[i+1])
        else
            stride += 1
        end
    end
    stride = 0; limit = counts[1]; total = 0
    for i in 0:len
        if i == len || good[i+1] || (i != 0 && good[i]) || abs(counts[i+1] - limit) >= 4
            if stride >= 4 || (stride >= 3 && total == 0)
                c = max(1, (total + stride ÷ 2) ÷ stride)
                total == 0 && (c = 0)
                for k in 0:(stride - 1); counts[i-k] = c; end
            end
            stride = 0; total = 0
            limit = i < len - 3 ? (counts[i+1] + counts[i+2] + counts[i+3] + counts[i+4] + 2) ÷ 4 : i < len ? counts[i+1] : 0
        end
        stride += 1
        if i != len
            total += counts[i+1]
            stride >= 4 && (limit = (total + stride ÷ 2) ÷ stride)
        end
    end
    counts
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
    lens = limited_code_lengths(vp8le_rle_counts(freq), 15)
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
    # the trailing zeros left out (max_symbol: how many code length symbols are read) when that saves bits, as libwebp's
    ntok = length(syms); tz_bits = 0
    while ntok > 0 && syms[ntok][1] in (0, 17, 18)
        tz_bits += cllens[syms[ntok][1]+1] + syms[ntok][3]
        ntok -= 1
    end
    if ntok > 1 && tz_bits > 12
        putbits!(w, 1, 1)
        if ntok == 2
            putbits!(w, 0, 5)
        else
            pairs = (63 - leading_zeros(ntok - 2)) ÷ 2 + 1
            putbits!(w, pairs - 1, 3); putbits!(w, ntok - 2, 2pairs)
        end
    else
        putbits!(w, 0, 1)                                   # max_symbol: the whole alphabet
        ntok = length(syms)
    end
    for k in 1:ntok
        s, v, nb = syms[k]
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

@inline argb_sub(a::UInt32, b::UInt32) = (((a & 0xff00ff00) | 0x00ff00ff) - (b & 0xff00ff00)) & 0xff00ff00 |
                                          (((a & 0x00ff00ff) | 0xff00ff00) - (b & 0x00ff00ff)) & 0x00ff00ff
@inline argb_add(a::UInt32, b::UInt32) = ((a & 0xff00ff00) + (b & 0xff00ff00)) & 0xff00ff00 |
                                          ((a & 0x00ff00ff) + (b & 0x00ff00ff)) & 0x00ff00ff

# --- backward references and the colour cache ------------------------------------------------------------------------

const VP8LE_HASH_BITS = 18
const VP8LE_MAX_DISTANCE = (1 << 20) - 120

@inline vp8le_hash(a::UInt32, b::UInt32) = Int(((a * 0x1e35a7bd) ⊻ (b * 0x5bd1e995 + 0x9e3779b9)) >> (32 - VP8LE_HASH_BITS)) + 1
@inline function vp8le_match_length(px::Vector{UInt32}, i::Int, c::Int, maxlen::Int)
    l = 0
    @inbounds while l < maxlen && px[i+l] == px[c+l]
        l += 1
    end
    l
end

"""
libwebp's VP8LHashChainFill: for each pixel, its match as `(distance, length)` (length 0: none; at most 4096, not
reaching the last pixel). From the last pixel back: the row above and the pixel to the left tried first, then up to
`iters` candidates of the hash chain of the pixel pair (a pixel in a run: of its colour and how far the run goes on),
nearest first, the search stopping at 256 pixels; the match then given to the pixels before it that extend it.
"""
function vp8le_hash_chain(px::Vector{UInt32}, width::Int; iters::Int = 58)
    n = length(px)
    mdist = zeros(Int32, n); mlen = zeros(Int32, n)
    n <= 2 && return mdist, mlen
    chain = zeros(Int32, n)                                 # (0: none)
    head = zeros(Int32, 1 << VP8LE_HASH_BITS)
    comp = px[1] == px[2]
    pos = 1
    @inbounds while pos <= n - 2
        compn = px[pos+1] == px[pos+2]
        if comp && compn
            len = 1
            while pos + len + 2 <= n && px[pos+len+2] == px[pos]
                len += 1
            end
            if len > 4096
                pos += len - 4096; len = 4096
            end
            while len > 0
                h = vp8le_hash(px[pos], UInt32(len)); len -= 1
                chain[pos] = head[h]; head[h] = Int32(pos); pos += 1
            end
            comp = false
        else
            h = vp8le_hash(px[pos], px[pos+1])
            chain[pos] = head[h]; head[h] = Int32(pos); pos += 1
            comp = compn
        end
    end
    @inbounds chain[pos] = head[vp8le_hash(px[pos], px[pos+1])]
    base = n - 1
    @inbounds while base > 1
        maxlen = min(4096, n - base)
        bl = 0; bd = 0; it = iters
        minpos = max(1, base - VP8LE_MAX_DISTANCE)
        lmax = min(maxlen, 256)
        p = Int(chain[base])
        if base > width
            l = vp8le_match_length(px, base, base - width, maxlen)
            l > bl && (bl = l; bd = width)
            it -= 1
        end
        l = vp8le_match_length(px, base, base - 1, maxlen)
        l > bl && (bl = l; bd = 1)
        it -= 1
        bl == 4096 && (p = 0)
        bpx = px[base+bl]
        while p >= minpos && (it -= 1) > 0
            if px[p+bl] == bpx
                l = vp8le_match_length(px, base, p, maxlen)
                if l > bl
                    bl = l; bd = base - p; bpx = px[base+bl]
                    bl >= lmax && break
                end
            end
            p = Int(chain[p])
        end
        maxb = base
        while true
            mdist[base] = Int32(bd); mlen[base] = Int32(bl)
            base -= 1
            (bd == 0 || base == 1) && break
            (base <= bd || px[base-bd] != px[base]) && break
            (bl == 4096 && bd != 1 && base + 4096 < maxb) && break
            bl < 4096 && (bl += 1; maxb = base)
        end
    end
    mdist, mlen
end

"""
libwebp's BackwardReferencesRle: the image as literals and copies of at least 4 pixels from the pixel to the left (a
run) or the one above, whichever reaches further (the run on a tie).
"""
function vp8le_rle_refs(px::Vector{UInt32}, width::Int)
    n = length(px)
    lens = Int32[0]; vals = UInt32[px[1]]
    i = 2
    @inbounds while i <= n
        maxlen = min(4096, n - i + 1)
        rl = vp8le_match_length(px, i, i - 1, maxlen)
        ul = i > width ? vp8le_match_length(px, i, i - width, maxlen) : 0
        if rl >= ul && rl >= 4
            push!(lens, Int32(rl)); push!(vals, UInt32(1)); i += rl
        elseif ul >= 4
            push!(lens, Int32(ul)); push!(vals, UInt32(width)); i += ul
        else
            push!(lens, Int32(0)); push!(vals, px[i]); i += 1
        end
    end
    lens, vals
end

"""
libwebp's BackwardReferencesLz77Box's matches: for each pixel, the longest match (over 4 pixels, at most 4096) at one of
the 32 nearest 2D distances (the first 32 of VP8L's short distance codes), so copies cost few bits for their distance.
-> (distances, lengths) as vp8le_hash_chain's
"""
function vp8le_box_matches(px::Vector{UInt32}, width::Int, dcodes::Dict{Int,Int})
    n = length(px)
    offs = Int[]
    for k in 1:32, y in 0:6, x in -6:6
        o = y * width + x
        (o > 0 && get(dcodes, o, 0) == k && !(o in offs)) && push!(offs, o)
    end
    # (the offsets that reach a pixel the previous pixel's offsets can't, for continuing the previous pixel's match)
    offs_new = [o for o in offs if !((o - 1) in offs)]
    counts = ones(Int32, n)                                 # (how many times each pixel repeats from there on)
    @inbounds for i in (n - 1):-1:1
        px[i] == px[i+1] && (counts[i] = min(counts[i+1] + Int32(1), Int32(4096)))
    end
    mdist = zeros(Int32, n); mlen = zeros(Int32, n)
    prev_off = 0; prev_len = 0
    @inbounds for i in 2:n
        use_prev = 1 < prev_len < 4096
        bl = use_prev ? prev_len - 1 : 0; bo = use_prev ? prev_off : 0
        for o in (use_prev ? offs_new : offs)
            j0 = i - o
            (j0 < 1 || px[j0] != px[i]) && continue
            l = 0; j = i
            while true
                cj0 = Int(counts[j0]); cj = Int(counts[j])
                if cj0 != cj
                    l += min(cj0, cj)
                    break
                end
                l += cj0; j0 += cj0; j += cj0
                (l <= 4096 && j <= n && px[j0] == px[j]) || break
            end
            if l > bl
                bo = o
                l >= 4096 && (bl = 4096; break)
                bl = l
            end
        end
        bl = min(bl, n - i + 1)
        if bl <= 4
            prev_off = 0; prev_len = 0
        else
            mdist[i] = Int32(bo); mlen[i] = Int32(bl)
            prev_off = bo; prev_len = bl
        end
    end
    mdist, mlen
end

"""
libwebp's BackwardReferencesLz77 over the matches `(mdist, mlen)`: a copy where the pixel's match is 4 or more long,
cut short where a later pixel's match reaches further.
"""
function vp8le_greedy_refs(px::Vector{UInt32}, mdist::Vector{Int32}, mlen::Vector{Int32})
    n = length(px)
    lens = Int32[]; vals = UInt32[]
    i = 1
    @inbounds while i <= n
        len = Int(mlen[i])
        if len >= 4
            reach = 0
            for j in (i + 1):min(n, i + len)
                lj = Int(mlen[j]) >= 4 ? Int(mlen[j]) : 1
                if j + lj > reach
                    len = j - i; reach = j + lj
                    reach > n && break
                end
            end
        else
            len = 1
        end
        if len <= 1
            push!(lens, Int32(0)); push!(vals, px[i]); i += 1
        else
            push!(lens, Int32(len)); push!(vals, UInt32(mdist[i])); i += len
        end
    end
    lens, vals
end

# libwebp's ConvertPopulationCountTableToBitEstimates: each symbol's bits, -log2 of its share (an unseen one: log2 of
# the total; none at all when the alphabet has one symbol used)
function vp8le_bit_estimates(h::AbstractVector{Int})
    t = sum(h); used = count(>(0), h)
    used <= 1 && return zeros(length(h))
    lt = log2(t)
    [c == 0 ? lt : lt - log2(c) for c in h]
end

"""
The cost-based backward references, as libwebp's BackwardReferencesTraceBackwards: with each symbol's cost estimated
from the histogram `h` of tokens found already (cache of `cb` bits), the cheapest way to code the image as literals,
colour cache hits and copies of the matches found (vp8le_hash_chain's or vp8le_box_matches') (any length up to each), by dynamic programming
over the pixels, then read back from the end. Literals and cache hits weighted as libwebp's (82% and 68%).
"""
function vp8le_trace_backwards(px::Vector{UInt32}, width::Int, mdist::Vector{Int32}, mlen::Vector{Int32}, h::Matrix{Int},
                               cb::Int, dcodes::Dict{Int,Int})
    n = length(px)
    ng = 280 + (cb == 0 ? 0 : 1 << cb)
    cg = vp8le_bit_estimates(view(h, 1:ng, 1)); cr = vp8le_bit_estimates(view(h, ng+1:ng+256, 1))
    cbl = vp8le_bit_estimates(view(h, ng+257:ng+512, 1)); ca = vp8le_bit_estimates(view(h, ng+513:ng+768, 1))
    cd = vp8le_bit_estimates(view(h, ng+769:ng+808, 1))
    lencost = zeros(4096)
    for l in 1:4096
        s, _, nb = vp8l_prefix(l)
        lencost[l] = cg[257+s] + nb
    end
    lit = Vector{Float64}(undef, n)
    cache = zeros(UInt32, cb == 0 ? 0 : 1 << cb)
    @inbounds for i in 1:n                                 # (every pixel goes in the cache, whatever codes it)
        c = px[i]
        if cb > 0
            key = vp8le_cache_key(c, cb)
            if cache[key] == c
                lit[i] = 0.68 * cg[280+key]
                continue
            end
            cache[key] = c
        end
        lit[i] = 0.82 * (cg[((c >> 8) & 0xff) + 1] + cr[((c >> 16) & 0xff) + 1] + cbl[(c & 0xff) + 1] + ca[(c >> 24) + 1])
    end
    cost = fill(Inf, n + 1); cost[1] = 0.0                 # (cost[k + 1]: the first k pixels')
    tlen = zeros(Int32, n); tdist = zeros(Int32, n)         # (the token that ends at each pixel)
    last_d = 0; last_end = 0
    @inbounds for i in 1:n
        c = cost[i] + lit[i]
        c < cost[i+1] && (cost[i+1] = c; tlen[i] = 1)
        L = Int(mlen[i])
        L >= 2 || continue
        d = Int(mdist[i])
        s, _, nb = vp8l_prefix(get(dcodes, d, d + 120))
        base = cost[i] + cd[s+1] + nb
        # (a run of pixels copied from the same distance: only the lengths that reach past what the run's first
        # copy reached, libwebp's shortcut)
        lstart = (d == last_d && i < last_end) ? last_end - i + 1 : 1
        for l in lstart:L
            e = i + l - 1
            c2 = base + lencost[l]
            c2 < cost[e+1] && (cost[e+1] = c2; tlen[e] = Int32(l); tdist[e] = Int32(d))
        end
        (d != last_d || i + L > last_end) && (last_d = d; last_end = i + L)
    end
    lens = Int32[]; vals = UInt32[]
    e = n
    while e >= 1
        l = Int(tlen[e])
        if l == 1
            push!(lens, Int32(0)); push!(vals, px[e])
        else
            push!(lens, Int32(l)); push!(vals, UInt32(tdist[e]))
        end
        e -= l
    end
    reverse!(lens), reverse!(vals)
end

"A distance's code for an image `width` wide: the first of VP8L's 120 short 2D codes that means it, else distance + 120."
function vp8le_distance_codes(width::Int)
    d = Dict{Int,Int}()
    for k in 1:120
        xi, yi = VP8L_DISTANCE_MAP[k]
        dist = max(1, xi + yi * width)
        haskey(d, dist) || (d[dist] = k)
    end
    d
end

@inline vp8le_cache_key(c::UInt32, bits::Int) = Int((0x1e35a7bd * c) >> (32 - bits)) + 1

# Shannon's estimate of a histogram's bits, with a little for the code's description.
function vp8le_bits(h::AbstractVector{Int})
    t = 0; s = 0.0; used = 0
    @inbounds for c in h
        c == 0 && continue
        t += c; s += c * log2(c); used += 1
    end
    used <= 1 && return 2.0 * used
    t * log2(t) - s + 3.0 * used + 10
end

# The five alphabets' ranges in a histogram column: green/length/cache (`ng` symbols), red, blue, alpha, distance.
@inline vp8le_ranges(ng::Int) = ((1, ng), (ng + 1, ng + 256), (ng + 257, ng + 512), (ng + 513, ng + 768), (ng + 769, ng + 808))

# The estimated bits of histogram column `a` of `h` (plus column `b` of `h2`, when `b > 0`): the five codes' symbols.
function vp8le_group_bits(h::Matrix{Int}, a::Int, h2::Matrix{Int}, b::Int, ng::Int)
    total = 0.0
    @inbounds for (lo, hi) in vp8le_ranges(ng)
        t = 0; s = 0.0; used = 0
        for i in lo:hi
            c = h[i, a] + (b == 0 ? 0 : h2[i, b])
            c == 0 && continue
            t += c; s += c * log2(c); used += 1
        end
        total += used <= 1 ? 2.0 * used : t * log2(t) - s + 5.0 * used + 10
    end
    total
end

"""
The symbol histograms of the tokens with a colour cache of `cb` bits, one column per group: each token counts in the
group of the tile (2^hbits pixels square; `hbits == 0`: one group) its first pixel is in. -> (histograms, extra bits)
"""
function vp8le_symbol_histograms(lens::Vector{Int32}, vals::Vector{UInt32}, px::Vector{UInt32}, cb::Int, dcodes::Dict{Int,Int},
                                 width::Int, hbits::Int, tilegroup::Vector{Int}, ngroups::Int)
    ng = 280 + (cb == 0 ? 0 : 1 << cb)
    h = zeros(Int, ng + 808, ngroups)
    cache = zeros(UInt32, cb == 0 ? 0 : 1 << cb)
    tw = hbits == 0 ? 1 : cld(width, 1 << hbits)
    extra = 0
    p = 1
    @inbounds for k in eachindex(lens)
        g = hbits == 0 ? 1 : tilegroup[((((p - 1) ÷ width) >> hbits) * tw + (((p - 1) % width) >> hbits)) + 1]
        l = Int(lens[k])
        if l == 0
            c = vals[k]
            if cb > 0
                key = vp8le_cache_key(c, cb)
                if cache[key] == c
                    h[280+key, g] += 1
                    p += 1
                    continue
                end
                cache[key] = c
            end
            h[((c >> 8) & 0xff) + 1, g] += 1; h[ng+((c >> 16) & 0xff) + 1, g] += 1; h[ng+256+(c & 0xff) + 1, g] += 1
            h[ng+512+(c >> 24) + 1, g] += 1
            p += 1
        else
            s, _, nb = vp8l_prefix(l)
            h[256+s+1, g] += 1; extra += nb
            s, _, nb = vp8l_prefix(get(dcodes, Int(vals[k]), Int(vals[k]) + 120))
            h[ng+768+s+1, g] += 1; extra += nb
            if cb > 0
                for q in p:(p + l - 1)
                    c = px[q]; cache[vp8le_cache_key(c, cb)] = c
                end
            end
            p += l
        end
    end
    h, extra
end

"""
Group an image's tiles for meta prefix codes, as libwebp's histogram clustering in outline: tiles binned by their
literals' entropy, bins merged greedily while a merge saves bits, then each tile moved to the group whose codes cost
it least. -> (each tile's group, the number of groups)
"""
function vp8le_cluster_tiles(th::Matrix{Int}, ng::Int)
    L, T = size(th)
    rg = vp8le_ranges(ng)
    ent = zeros(3, T)
    filled = falses(T)
    @inbounds for t in 1:T
        for (j, (lo, hi)) in enumerate(rg[1:3])
            tot = 0; s = 0.0
            for i in lo:hi
                c = th[i, t]
                c == 0 && continue
                tot += c; s += c * log2(c)
            end
            tot > 0 && (filled[t] = true)
            ent[j, t] = tot == 0 ? 0.0 : log2(tot) - s / tot
        end
    end
    lo3 = [minimum(view(ent, j, filled); init = Inf) for j in 1:3]
    hi3 = [maximum(view(ent, j, filled); init = -Inf) for j in 1:3]
    bin = zeros(Int, T)
    for t in 1:T
        filled[t] || continue
        b = 0
        for j in 1:3
            q = hi3[j] > lo3[j] ? min(3, floor(Int, 4 * (ent[j, t] - lo3[j]) / (hi3[j] - lo3[j]))) : 0
            b = 4b + q
        end
        bin[t] = b + 1
    end
    ids = sort!(unique(bin[filled]))
    K = length(ids)
    K <= 1 && return ones(Int, T), 1
    C = zeros(Int, L, K)
    for t in 1:T
        filled[t] || continue
        k = searchsortedfirst(ids, bin[t])
        @inbounds for i in 1:L
            C[i, k] += th[i, t]
        end
    end
    # greedy merging, the pair that saves most first
    cost = [vp8le_group_bits(C, k, C, 0, ng) for k in 1:K]
    sav = fill(-Inf, K, K)
    for i in 1:K, j in (i + 1):K
        sav[i, j] = cost[i] + cost[j] - vp8le_group_bits(C, i, C, j, ng)
    end
    active = trues(K)
    while true
        best = 0.0; bi = 0; bj = 0
        for i in 1:K
            active[i] || continue
            for j in (i + 1):K
                (active[j] && sav[i, j] > best) && (best = sav[i, j]; bi = i; bj = j)
            end
        end
        bi == 0 && break
        @inbounds for r in 1:L
            C[r, bi] += C[r, bj]
        end
        active[bj] = false
        cost[bi] = vp8le_group_bits(C, bi, C, 0, ng)
        for k in 1:K
            (k == bi || !active[k]) && continue
            i, j = minmax(k, bi)
            sav[i, j] = cost[i] + cost[j] - vp8le_group_bits(C, i, C, j, ng)
        end
    end
    groups = findall(active)
    length(groups) <= 1 && return ones(Int, T), 1
    # each tile to the group whose codes cost it least (-log2 of the symbol's share; a missing symbol, dearly)
    G = length(groups)
    lc = zeros(L, G)
    for (gi, k) in enumerate(groups), (lo, hi) in rg
        tot = sum(view(C, lo:hi, k))
        lt = log2(tot + 1)
        for i in lo:hi
            lc[i, gi] = C[i, k] == 0 ? lt + 10 : lt - log2(C[i, k])
        end
    end
    tilegroup = zeros(Int, T)
    nz = Int[]
    prevg = 1
    for t in 1:T
        if !filled[t]
            tilegroup[t] = prevg
            continue
        end
        empty!(nz)
        @inbounds for i in 1:L
            th[i, t] != 0 && push!(nz, i)
        end
        bestg = 1; bestc = Inf
        for gi in 1:G
            c = 0.0
            @inbounds for i in nz
                c += th[i, t] * lc[i, gi]
            end
            c < bestc && (bestc = c; bestg = gi)
        end
        tilegroup[t] = bestg; prevg = bestg
    end
    # (numbered in order of first use: groups no tile chose dropped)
    renum = zeros(Int, G); n = 0
    for t in 1:T
        g = tilegroup[t]
        renum[g] == 0 && (n += 1; renum[g] = n)
        tilegroup[t] = renum[g]
    end
    tilegroup, n
end

# Write the cache bits, the meta prefix codes (when `hbits > 0`), each group's five codes and the tokens.
function vp8le_write_tokens!(w::BitWriterLSB, px::Vector{UInt32}, width::Int, lens::Vector{Int32}, vals::Vector{UInt32},
                             dcodes::Dict{Int,Int}, cb::Int, main::Bool, hbits::Int, tilegroup::Vector{Int}, ngroups::Int)
    h, _ = vp8le_symbol_histograms(lens, vals, px, cb, dcodes, width, hbits, tilegroup, ngroups)
    ng = 280 + (cb == 0 ? 0 : 1 << cb)
    if cb > 0
        putbits!(w, 1, 1); putbits!(w, cb, 4)
    else
        putbits!(w, 0, 1)
    end
    if main
        if hbits > 0
            putbits!(w, 1, 1); putbits!(w, hbits - 2, 3)
            write_entropy_image!(w, [0xff000000 | (UInt32(g - 1) << 8) for g in tilegroup], cld(width, 1 << hbits); main = false)
        else
            putbits!(w, 0, 1)
        end
    end
    codes = Vector{NTuple{5,PrefixCode}}(undef, ngroups)
    for g in 1:ngroups
        r = vp8le_ranges(ng)
        codes[g] = ntuple(j -> write_prefix_code!(w, h[r[j][1]:r[j][2], g]), 5)
    end
    cache = zeros(UInt32, cb == 0 ? 0 : 1 << cb)
    tw = hbits == 0 ? 1 : cld(width, 1 << hbits)
    p = 1
    @inbounds for k in eachindex(lens)
        cg, cr, cbl, ca, cd = codes[hbits == 0 ? 1 : tilegroup[((((p - 1) ÷ width) >> hbits) * tw + (((p - 1) % width) >> hbits)) + 1]]
        l = Int(lens[k])
        if l == 0
            c = vals[k]
            if cb > 0
                key = vp8le_cache_key(c, cb)
                if cache[key] == c
                    putsym!(w, cg, 256 + 24 + key - 1)
                    p += 1
                    continue
                end
                cache[key] = c
            end
            putsym!(w, cg, Int((c >> 8) & 0xff)); putsym!(w, cr, Int((c >> 16) & 0xff)); putsym!(w, cbl, Int(c & 0xff))
            putsym!(w, ca, Int(c >> 24))
            p += 1
        else
            s, v, nb = vp8l_prefix(l)
            putsym!(w, cg, 256 + s); putbits!(w, v, nb)
            s, v, nb = vp8l_prefix(get(dcodes, Int(vals[k]), Int(vals[k]) + 120))
            putsym!(w, cd, s); putbits!(w, v, nb)
            if cb > 0
                for q in p:(p + l - 1)
                    c = px[q]; cache[vp8le_cache_key(c, cb)] = c
                end
            end
            p += l
        end
    end
    w
end

"The colour cache size (bits, 0: none) estimated to code the tokens in the fewest bits. -> (bits of cache, estimated bits)"
function vp8le_best_cache(px::Vector{UInt32}, width::Int, dcodes::Dict{Int,Int}, lens::Vector{Int32}, vals::Vector{UInt32})
    bcb = 0; bbits = Inf
    one = [1]
    for cb in 0:(length(px) < 64 ? 0 : 10)
        h, extra = vp8le_symbol_histograms(lens, vals, px, cb, dcodes, width, 0, one, 1)
        bits = vp8le_group_bits(h, 1, h, 0, 280 + (cb == 0 ? 0 : 1 << cb)) + extra
        bits < bbits && (bbits = bits; bcb = cb)
    end
    bcb, bbits
end

"""
Entropy-code an ARGB image (one UInt32 per pixel, row by row) `width` wide: backward references, the colour cache
estimated to cost least (none for small images) and Huffman codes; for a main image (which has the meta prefix code bit)
of some size, also with codes per group of tiles, kept if that comes out smaller. The references as libwebp's: its
LZ77 (hash chains) and RLE ones, then the cost-based search on the matches; with `box`, also those of matches at
nearby 2D distances only (libwebp's LZ77 Box, for a palette of at most 16 colours). For a small image each set of
references is written and the smallest kept; else the one estimated to cost least.
"""
function write_entropy_image!(w::BitWriterLSB, px::Vector{UInt32}, width::Int; main::Bool, hbits0::Int = 3, box::Bool = false)
    dcodes = vp8le_distance_codes(width)
    one = [1]
    cands = Tuple{Vector{Int32},Vector{UInt32},Int,Float64}[]          # (lengths, values, cache bits, estimated bits)
    add!(lv) = (r = (lv[1], lv[2], vp8le_best_cache(px, width, dcodes, lv[1], lv[2])...); push!(cands, r); r)
    hd, hl = vp8le_hash_chain(px, width)
    std = add!(vp8le_greedy_refs(px, hd, hl))
    if length(px) > 1
        add!(vp8le_rle_refs(px, width))
        # the cost-based references, with costs from these, kept if they come out smaller (libwebp's, from quality 25)
        # (twice: the second time with the costs of the first's references)
        trace!(from, md, ml) = for _ in 1:2
            h, _ = vp8le_symbol_histograms(from[1], from[2], px, from[3], dcodes, width, 0, one, 1)
            t = add!(vp8le_trace_backwards(px, width, md, ml, h, from[3], dcodes))
            t[4] < from[4] || break
            from = t
        end
        trace!(std, hd, hl)
        if box
            bd, bl = vp8le_box_matches(px, width, dcodes)
            trace!(add!(vp8le_greedy_refs(px, bd, bl)), bd, bl)
        end
    end
    if length(px) <= 1 << 14
        best = nothing
        for (lens, vals, cb, _) in cands
            w2 = BitWriterLSB(copy(w.out), w.acc, w.n)
            vp8le_emit_tokens!(w2, px, width, lens, vals, dcodes, cb, main, hbits0)
            (best === nothing || (length(w2.out) << 3) + w2.n < (length(best.out) << 3) + best.n) && (best = w2)
        end
        w.out = best.out; w.acc = best.acc; w.n = best.n
        return w
    end
    lens, vals, cb, _ = cands[argmin(c[4] for c in cands)]
    vp8le_emit_tokens!(w, px, width, lens, vals, dcodes, cb, main, hbits0)
end

# The tokens written with one prefix code group, or for a main image of 4096 pixels or more, also with groups of
# tiles (kept if smaller).
function vp8le_emit_tokens!(w::BitWriterLSB, px::Vector{UInt32}, width::Int, lens::Vector{Int32}, vals::Vector{UInt32},
                            dcodes::Dict{Int,Int}, best_cb::Int, main::Bool, hbits0::Int)
    one = [1]
    height = cld(length(px), width)
    if !main || length(px) < 4096
        vp8le_write_tokens!(w, px, width, lens, vals, dcodes, best_cb, main, 0, one, 1)
        return w
    end
    hbits = hbits0                                          # (libwebp's tile size, larger for big images)
    while hbits < 9 && cld(width, 1 << hbits) * cld(height, 1 << hbits) > 2600
        hbits += 1
    end
    tw = cld(width, 1 << hbits)
    th, _ = vp8le_symbol_histograms(lens, vals, px, best_cb, dcodes, width, hbits, collect(1:(tw * cld(height, 1 << hbits))),
                                    tw * cld(height, 1 << hbits))
    tilegroup, ngroups = vp8le_cluster_tiles(th, 280 + (best_cb == 0 ? 0 : 1 << best_cb))
    single = BitWriterLSB(copy(w.out), w.acc, w.n)
    vp8le_write_tokens!(single, px, width, lens, vals, dcodes, best_cb, main, 0, one, 1)
    if ngroups > 1
        vp8le_write_tokens!(w, px, width, lens, vals, dcodes, best_cb, main, hbits, tilegroup, ngroups)
        (length(w.out) << 3) + w.n <= (length(single.out) << 3) + single.n && return w
    end
    w.out = single.out; w.acc = single.acc; w.n = single.n
    w
end

# --- transforms -------------------------------------------------------------------------------------------------------

"The image's colours, sorted, if it has at most 256 of them (else `nothing`)."
function vp8le_palette(px::Vector{UInt32})
    seen = Set{UInt32}()
    last = ~px[1]
    @inbounds for p in px
        p == last && continue
        last = p
        push!(seen, p)
        length(seen) > 256 && return nothing
    end
    sort!(collect(seen))
end

"The colour-indexing transform's image: each pixel's palette index in green, bundled 2, 4 or 8 to a pixel. -> (packed, width, bits)"
function vp8le_bundle(px::Vector{UInt32}, W::Int, H::Int, pal::Vector{UInt32})
    n = length(pal)
    wbits = n <= 2 ? 3 : n <= 4 ? 2 : n <= 16 ? 1 : 0
    index = Dict{UInt32,UInt32}(pal[k] => UInt32(k - 1) for k in 1:n)
    pw = cld(W, 1 << wbits)
    bpp = 8 >> wbits
    packed = fill(0xff000000, pw * H)
    last = pal[1]; li = UInt32(0)
    @inbounds for y in 0:(H - 1), x in 0:(W - 1)
        p = px[y*W+x+1]
        p == last || (last = p; li = index[p])
        packed[y*pw+(x>>wbits)+1] |= li << (8 + (x & ((1 << wbits) - 1)) * bpp)
    end
    packed, pw, wbits
end

# --- palette orders (libwebp's utils/palette.c) ----------------------------------------------------------------------

@inline vp8le_component_distance(v::UInt32) = v <= 128 ? Int(v) : 256 - Int(v)
# what a palette entry's delta from the one before costs, roughly (the colours weighted 9 to the alpha's 1)
function vp8le_colour_distance(a::UInt32, b::UInt32)
    d = argb_sub(a, b)
    9 * (vp8le_component_distance(d & 0xff) + vp8le_component_distance((d >> 8) & 0xff) +
         vp8le_component_distance((d >> 16) & 0xff)) + vp8le_component_distance(d >> 24)
end

"""
libwebp's kMinimizeDelta: unless the sorted palette's colours only ever rise (or fall), each next entry the one closest
to the entry before, for small deltas (the palette is stored delta-coded); with more than 17 colours, transparent
black last (where the decoder can fill it in unstored).
"""
function vp8le_palette_minimize_deltas(sorted::Vector{UInt32})
    pal = copy(sorted)
    pred = 0x00000000; sign = 0
    for p in sorted
        d = argb_sub(p, pred)
        rd = (d >> 16) & 0xff; gd = (d >> 8) & 0xff; bd = d & 0xff
        rd != 0 && (sign |= rd < 0x80 ? 1 : 2)
        gd != 0 && (sign |= gd < 0x80 ? 8 : 16)
        bd != 0 && (sign |= bd < 0x80 ? 64 : 128)
        pred = p
    end
    sign & (sign << 1) == 0 && return pal
    n = length(pal)
    if n > 17 && pal[1] == 0x00000000
        pal[1], pal[n] = pal[n], pal[1]
        n -= 1
    end
    pred = 0x00000000
    for i in 1:n
        best = i; bs = typemax(Int)
        for k in i:n
            c = vp8le_colour_distance(pal[k], pred)
            c < bs && (bs = c; best = k)
        end
        pal[i], pal[best] = pal[best], pal[i]
        pred = pal[i]
    end
    pal
end

"How often each two colours (indices into the sorted palette) are 4-neighbours in the image (libwebp's CoOccurrenceBuild)."
function vp8le_cooccurrence(px::Vector{UInt32}, W::Int, sorted::Vector{UInt32})
    n = length(sorted)
    index = Dict{UInt32,Int}(sorted[k] => k for k in 1:n)
    cooc = zeros(Int, n, n)
    H = length(px) ÷ W
    idx = Vector{Int}(undef, length(px))
    last = ~px[1]; li = 0
    @inbounds for i in eachindex(px)
        p = px[i]
        p == last || (last = p; li = index[p])
        idx[i] = li
    end
    @inbounds for y in 0:(H - 1), x in 0:(W - 1)
        i = y * W + x + 1; c = idx[i]
        if x > 0 && idx[i-1] != c
            cooc[c, idx[i-1]] += 1; cooc[idx[i-1], c] += 1
        end
        if y > 0 && idx[i-W] != c
            cooc[c, idx[i-W]] += 1; cooc[idx[i-W], c] += 1
        end
    end
    cooc
end

# libwebp's MinLACutProfile: cut[k+1], how the weight of the first k+1 colours' edges to the rest leans
function vp8le_minla_cut!(cut::Vector{Int}, cooc::Matrix{Int}, order::Vector{Int})
    n = length(order)
    running = 0; cut[1] = 0
    @inbounds for k in 1:n
        c = order[k]; before = 0; after = 0
        for m in 1:(k - 1); before += cooc[c, order[m]]; end
        for m in (k + 1):n; after += cooc[c, order[m]]; end
        running += after - before
        cut[k+1] = running
    end
    cut
end

# libwebp's MinLABestSlot (0-based slots as there): the slot where colour order[at] costs least, `at` on a tie
function vp8le_minla_best_slot(cooc::Matrix{Int}, at::Int, cut::Vector{Int}, order::Vector{Int}, rowsum::Vector{Int})
    n = length(order)
    colour = order[at+1]; m = n - 1
    total = rowsum[colour]
    left_w = 0; left_wr = 0; pre_v = 0
    best = typemax(Int); best_j = 0; at_cost = 0
    @inbounds for j in 0:(n - 1)
        r = j == m ? order[at+1] : j < at ? order[j+1] : order[j+2]
        own = j * (2left_w - total) - left_w - 2left_wr
        rj = cooc[colour, order[j+1]]
        straddle = j <= at ? cut[j+1] - pre_v : cut[j+2] - (total - pre_v - rj)
        cost = own + straddle
        cost < best && (best = cost; best_j = j)
        j == at && (at_cost = cost)
        pre_v += rj
        w = cooc[colour, r]
        left_w += w; left_wr += w * j
    end
    at_cost == best ? at : best_j
end

"""
libwebp's PaletteMinLARefine: the order (colour indices) improved by moving one colour at a time to the slot where the
co-occurrence linear arrangement cost, the sum of co-occurrences × distance apart, is least, until no move helps.
"""
function vp8le_minla_refine!(order::Vector{Int}, cooc::Matrix{Int})
    n = length(order)
    rowsum = [sum(view(cooc, c, :)) for c in 1:n]
    cut = zeros(Int, n + 1)
    vp8le_minla_cut!(cut, cooc, order)
    for _ in 1:40
        moved = false
        for at in 0:(n - 1)
            bj = vp8le_minla_best_slot(cooc, at, cut, order, rowsum)
            bj == at && continue
            c = order[at+1]
            if bj > at
                for q in (at + 1):bj; order[q] = order[q+1]; end
            else
                for q in (at + 1):-1:(bj + 2); order[q] = order[q-1]; end
            end
            order[bj+1] = c
            vp8le_minla_cut!(cut, cooc, order)
            moved = true
        end
        moved || break
    end
    order
end

"""
libwebp's modified Zeng palette order (Pinho and Neves' survey): start from the two colours most often side by side,
then repeatedly add the colour most often next to those placed, at whichever end is nearer its neighbours; with
`min_la`, refined by vp8le_minla_refine!. -> the palette in that order
"""
function vp8le_palette_zeng(sorted::Vector{UInt32}, cooc::Matrix{Int}; min_la::Bool)
    n = length(sorted)
    n <= 1 && return copy(sorted)
    c1 = 0; bs = 0
    for i in 1:n
        s = sum(view(cooc, i, :))
        s > bs && (bs = s; c1 = i)
    end
    c1 == 0 && return copy(sorted)                          # (no two colours touch)
    c2 = 0; bc = 0
    for i in 1:n
        cooc[c1, i] > bc && (bc = cooc[c1, i]; c2 = i)
    end
    remap = zeros(Int, n)                                   # (a ring: entries first..last, 0-based positions)
    remap[1] = c1; remap[2] = c2
    first = 0; last = 1
    idxs = [i for i in 1:n if i != c1 && i != c2]
    sums = [cooc[i, c1] + cooc[i, c2] for i in idxs]
    while !isempty(idxs)
        b = 1
        for i in 2:length(sums)
            sums[i] > sums[b] && (b = i)
        end
        bi = idxs[b]
        placed = n - length(idxs)
        delta = 0
        for j in 0:(placed - 1)
            delta += (placed - 1 - 2j) * cooc[bi, remap[(first + j) % n + 1]]
        end
        if delta > 0
            first = first == 0 ? n - 1 : first - 1
            remap[first+1] = bi
        else
            last += 1
            remap[last+1] = bi
        end
        idxs[b] = idxs[end]; sums[b] = sums[end]
        pop!(idxs); pop!(sums)
        for i in eachindex(idxs)
            sums[i] += cooc[bi, idxs[i]]
        end
    end
    order = [remap[(first + i) % n + 1] for i in 0:(n - 1)]
    min_la && vp8le_minla_refine!(order, cooc)
    sorted[order]
end

"libwebp's kMinLAFromDelta: the minimized-delta order refined by vp8le_minla_refine!."
function vp8le_palette_minla_from_delta(sorted::Vector{UInt32}, cooc::Matrix{Int})
    md = vp8le_palette_minimize_deltas(sorted)
    index = Dict{UInt32,Int}(sorted[k] => k for k in eachindex(sorted))
    order = [index[c] for c in md]
    vp8le_minla_refine!(order, cooc)
    sorted[order]
end

@inline function vp8le_prediction(px::Vector{UInt32}, i::Int, x::Int, y::Int, W::Int, mode::Int)
    y == 0 && return x == 0 ? 0xff000000 : px[i-1]
    x == 0 && return px[i-W]
    vp8l_predict(mode, px[i-1], px[i-W], px[i-W+1], px[i-W-1])
end

# Per-symbol costs from histograms, kept up to date as they're counted: -log2 of each value's (smoothed) count, plus
# `top` (at least log2 of any total, so a cost is never negative; the same for every value, so it doesn't change which
# choice costs least).
@inline function vp8le_count!(hist::Matrix{Int}, cost::Matrix{Float64}, v::Integer, c::Int, top::Float64)
    @inbounds begin
        h = hist[v+1, c] += 1
        cost[v+1, c] = top - log2(h + 1)
    end
    nothing
end

# --- near-lossless (libwebp's near_lossless_enc.c and predictor_enc.c) ------------------------------------------------

"libwebp's VP8LNearLosslessBits: how many low bits near-lossless may change, for its quality (100: none, 0-19: 5)."
vp8le_near_lossless_bits(q::Integer) = q >= 100 ? 0 : 5 - clamp(Int(q), 0, 99) ÷ 20

# a channel value rounded to a multiple of 2^bits (ties to even), at most 255 (libwebp's FindClosestDiscretized)
@inline function vp8le_discretized(a::UInt32, bits::Int)
    mask = (UInt32(1) << bits) - 0x1
    biased = a + (mask >> 1) + ((a >> bits) & 0x1)
    biased > 0xff ? 0x000000ff : biased & ~mask
end
@inline vp8le_discretized_argb(a::UInt32, bits::Int) =
    (vp8le_discretized(a >> 24, bits) << 24) | (vp8le_discretized((a >> 16) & 0xff, bits) << 16) |
    (vp8le_discretized((a >> 8) & 0xff, bits) << 8) | vp8le_discretized(a & 0xff, bits)
@inline function vp8le_is_near(a::UInt32, b::UInt32, limit::Int)
    for k in 0:3
        d = Int((a >> 8k) & 0xff) - Int((b >> 8k) & 0xff)
        (d >= limit || d <= -limit) && return false
    end
    true
end

"""
libwebp's near-lossless preprocessing (VP8ApplyNearLossless), for an image coded without the predictor: each pixel not
on the border whose 4 neighbours aren't all within 2^bits of it rounded to a multiple of 2^bits, `bits` from its
quality's down to 1, a pass each. Not for an image under 64 pixels each way (or under 3 rows). -> a new image
"""
function vp8le_near_lossless(px::Vector{UInt32}, W::Int, H::Int, bits::Int)
    out = copy(px)
    ((W < 64 && H < 64) || H < 3 || bits == 0) && return out
    src = copy(px)
    for b in bits:-1:1
        limit = 1 << b
        @inbounds for y in 1:(H - 2), x in 1:(W - 2)
            i = y * W + x + 1
            c = src[i]
            smooth = vp8le_is_near(c, src[i-1], limit) && vp8le_is_near(c, src[i+1], limit) &&
                     vp8le_is_near(c, src[i-W], limit) && vp8le_is_near(c, src[i+W], limit)
            out[i] = smooth ? c : vp8le_discretized_argb(c, b)
        end
        copyto!(src, out)
    end
    out
end

@inline function vp8le_add_green(p::UInt32)
    g = (p >> 8) & 0xff
    (p & 0xff00ff00) | (((p & 0x00ff00ff) + ((g << 16) | g)) & 0x00ff00ff)
end
@inline function vp8le_max_diff(a::UInt32, b::UInt32)
    m = 0
    for k in 0:3
        m = max(m, abs(Int((a >> 8k) & 0xff) - Int((b >> 8k) & 0xff)))
    end
    m
end
"Each pixel's largest channel difference from its 4 neighbours, in the original colours (libwebp's MaxDiffsForRow)."
function vp8le_max_diffs(px::Vector{UInt32}, W::Int, H::Int, sub_green::Bool)
    md = zeros(UInt8, W * H)
    col(i) = sub_green ? vp8le_add_green(px[i]) : px[i]
    @inbounds for y in 1:(H - 2), x in 1:(W - 2)
        i = y * W + x + 1
        c = col(i)
        d = max(vp8le_max_diff(c, col(i-W)), vp8le_max_diff(c, col(i+W)), vp8le_max_diff(c, col(i-1)), vp8le_max_diff(c, col(i+1)))
        md[i] = UInt8(min(d, 255))
    end
    md
end

# libwebp's NearLosslessComponent: the residual rounded to a multiple of `q`, without crossing `boundary`
@inline function vp8le_nl_component(value::Int, predict::Int, boundary::Int, q::Int)
    residual = (value - predict) & 0xff
    boundary_residual = (boundary - predict) & 0xff
    lower = residual & ~(q - 1)
    upper = lower + q
    bias = ((boundary - value) & 0xff) < boundary_residual ? 1 : 0
    if residual - lower < upper - residual + bias
        (residual > boundary_residual && lower <= boundary_residual) && return lower + (q >> 1)
        return lower
    else
        (residual <= boundary_residual && upper > boundary_residual) && return lower + (q >> 1)
        return upper & 0xff
    end
end
"libwebp's near-lossless residual: each channel's rounded to a multiple of a power of 2 under `max_diff` (at most `maxq`)."
function vp8le_nl_residual(value::UInt32, predict::UInt32, maxq::Int, max_diff::Int, sub_green::Bool)
    max_diff <= 2 && return argb_sub(value, predict)
    q = maxq
    while q >= max_diff
        q >>= 1
    end
    va = Int(value >> 24)
    a = (va == 0 || va == 255) ? (va - Int(predict >> 24)) & 0xff : vp8le_nl_component(va, Int(predict >> 24), 255, q)
    g = vp8le_nl_component(Int((value >> 8) & 0xff), Int((predict >> 8) & 0xff), 255, q)
    new_green = 0; green_diff = 0
    if sub_green
        new_green = (Int((predict >> 8) & 0xff) + g) & 0xff
        green_diff = (new_green - Int((value >> 8) & 0xff)) & 0xff
    end
    r = vp8le_nl_component((Int((value >> 16) & 0xff) - green_diff) & 0xff, Int((predict >> 16) & 0xff), 255 - new_green, q)
    b = vp8le_nl_component((Int(value & 0xff) - green_diff) & 0xff, Int(predict & 0xff), 255 - new_green, q)
    (UInt32(a) << 24) | (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
end

"""
A pixel's residual under predictor `mode`, as libwebp's GetResidual: near-lossless (`maxq > 1`) away from the
border; unless `exact`, a fully transparent pixel's colour residual 0 (only its alpha's kept). With `update`, `px[i]`
becomes what the decoder will see, for the pixels predicted from it.
"""
@inline function vp8le_residual!(px::Vector{UInt32}, i::Int, x::Int, y::Int, W::Int, H::Int, mode::Int, exact::Bool,
                                 maxq::Int, md::Vector{UInt8}, sub_green::Bool, update::Bool)
    @inbounds begin
        pred = vp8le_prediction(px, i, x, y, W, mode)
        v = px[i]
        if maxq == 1 || mode == 0 || y == 0 || y == H - 1 || x == 0 || x == W - 1
            r = argb_sub(v, pred)
        else
            r = vp8le_nl_residual(v, pred, maxq, Int(md[i]), sub_green)
            v = argb_add(pred, r)
            update && (px[i] = v)
        end
        if !exact && v >> 24 == 0
            r &= 0xff000000
            update && (px[i] = pred & 0x00ffffff)
        end
        r
    end
end

# a tile's pixels saved to `saved` (or with `back`, put back from it)
function vp8le_tile_copy!(saved::Vector{UInt32}, px::Vector{UInt32}, W::Int, x0::Int, x1::Int, y0::Int, y1::Int, back::Bool)
    k = 0
    @inbounds for y in y0:y1, x in x0:x1
        k += 1
        back ? (px[y*W+x+1] = saved[k]) : (saved[k] = px[y*W+x+1])
    end
end

"""
The predictor transform: for each tile of 2^bits pixels, the mode (0-13) whose residuals cost least against the residual
histograms so far. Unless `exact`, fully transparent pixels' colour residuals are 0 (their colour becomes the
prediction's); with `maxq > 1`, near-lossless (libwebp's, its residuals rounded where the image isn't smooth; `sub_green`:
the pixels have had green subtracted). Either way the residuals a mode is judged by are libwebp's: each pixel of the tile
predicted from the tile's pixels before it as the decoder will see them. -> (residuals, the modes' sub-image)
"""
function vp8le_predictor(px::Vector{UInt32}, W::Int, H::Int, bits::Int; exact::Bool = true, maxq::Int = 1, sub_green::Bool = false,
                         single::Bool = false)
    lossy = !exact || maxq > 1
    md = maxq > 1 ? vp8le_max_diffs(px, W, H, sub_green) : UInt8[]
    px = lossy ? copy(px) : px                               # (what the decoder will see, as it's coded)
    only = -1
    if single                                                # (one mode for the whole image: the one whose residuals cost least)
        h = zeros(Int, 256, 4); bestc = Inf
        q = copy(px)
        for m in 0:13
            fill!(h, 0)
            copyto!(q, px)
            @inbounds for y in 0:(H - 1), x in 0:(W - 1)
                i = y * W + x + 1
                r = vp8le_residual!(q, i, x, y, W, H, m, exact, maxq, md, sub_green, true)
                h[(r & 0xff) + 1, 1] += 1; h[((r >> 8) & 0xff) + 1, 2] += 1; h[((r >> 16) & 0xff) + 1, 3] += 1; h[(r >> 24) + 1, 4] += 1
            end
            c = sum(vp8le_bits(view(h, :, k)) for k in 1:4)
            c < bestc && (bestc = c; only = m)
        end
    end
    tw = cld(W, 1 << bits); th = cld(H, 1 << bits)
    res = similar(px)
    modes = Vector{UInt32}(undef, tw * th)
    hist = zeros(Int, 256, 4)
    top = log2(W * H + 256)
    cost = fill(top, 256, 4)
    prev_mode = 11
    # (lossy, a mode's residuals as libwebp's search takes them: the tile's pixels as the decoder will see them, each
    # predicted from those before it in the tile, but from the pixels around the tile as they are; then put back)
    saved = lossy ? Vector{UInt32}(undef, 1 << 2bits) : UInt32[]
    @inbounds for ty in 0:(th - 1), tx in 0:(tw - 1)
        x0 = tx << bits; x1 = min(W, x0 + (1 << bits)) - 1
        y0 = ty << bits; y1 = min(H, y0 + (1 << bits)) - 1
        lossy && vp8le_tile_copy!(saved, px, W, x0, x1, y0, y1, false)
        best_mode = prev_mode; best = Inf
        for m in (prev_mode, 0:13...)
            (m == prev_mode && best < Inf) && continue
            (only >= 0 && m != only) && continue
            c = 0.0
            for y in y0:y1
                for x in x0:x1
                    i = y * W + x + 1
                    r = lossy ? vp8le_residual!(px, i, x, y, W, H, m, exact, maxq, md, sub_green, true) :
                                argb_sub(px[i], vp8le_prediction(px, i, x, y, W, m))
                    c += cost[(r & 0xff) + 1, 1] + cost[((r >> 8) & 0xff) + 1, 2] + cost[((r >> 16) & 0xff) + 1, 3] + cost[(r >> 24) + 1, 4]
                end
                c >= best && break
            end
            lossy && vp8le_tile_copy!(saved, px, W, x0, x1, y0, y1, true)
            c < best && (best = c; best_mode = m)
        end
        for y in y0:y1, x in x0:x1
            i = y * W + x + 1
            r = lossy ? vp8le_residual!(px, i, x, y, W, H, best_mode, exact, maxq, md, sub_green, true) :
                        argb_sub(px[i], vp8le_prediction(px, i, x, y, W, best_mode))
            res[i] = r
            vp8le_count!(hist, cost, r & 0xff, 1, top); vp8le_count!(hist, cost, (r >> 8) & 0xff, 2, top)
            vp8le_count!(hist, cost, (r >> 16) & 0xff, 3, top); vp8le_count!(hist, cost, r >> 24, 4, top)
        end
        lossy && vp8le_tile_copy!(saved, px, W, x0, x1, y0, y1, true)
        modes[ty*tw+tx+1] = 0xff000000 | (UInt32(best_mode) << 8)
        prev_mode = best_mode
    end
    if lossy
        # (the residuals again in the decoder's order, row by row, each pixel as the decoder will see it: a tile's last
        # column is predicted from the next tile's pixel above and to the right)
        @inbounds for y in 0:(H - 1), x in 0:(W - 1)
            i = y * W + x + 1
            mode = Int((modes[(y >> bits) * tw + (x >> bits) + 1] >> 8) & 0xff)
            res[i] = vp8le_residual!(px, i, x, y, W, H, mode, exact, maxq, md, sub_green, true)
        end
    end
    res, modes
end

# A cross-colour multiplier's cost on a tile: the transformed channel's entropy, plus half its cost against the
# image's histogram so far.
# (`klogk[k + 1]`: k log2 k)
function vp8le_multiplier_cost(target::Vector{Int}, src::Vector{Int}, n::Int, m::Int, acc::AbstractVector{Float64}, counts::Vector{Int},
                               klogk::Vector{Float64})
    c = 0.0
    @inbounds for k in 1:n
        v = (target[k] - ((m * src[k]) >> 5)) & 0xff
        counts[v+1] += 1
        c += acc[v+1]
    end
    s = klogk[n+1]
    @inbounds for k in 1:n                                  # (each value's count taken off once, then cleared)
        v = (target[k] - ((m * src[k]) >> 5)) & 0xff
        q = counts[v+1]
        q > 0 && (s -= klogk[q+1]; counts[v+1] = 0)
    end
    s + 0.5c
end

# The multiplier (-128..127) for which the tile's `target - (m * src) >> 5` costs least: from the previous tile's or 0
# (favoured a little), libwebp's search either side of the best so far, 32 away and then closer.
function vp8le_best_multiplier(target::Vector{Int}, src::Vector{Int}, n::Int, acc::AbstractVector{Float64}, counts::Vector{Int}, prev::Int,
                               klogk::Vector{Float64})
    best = prev; bestc = vp8le_multiplier_cost(target, src, n, prev, acc, counts, klogk) - 1.0
    c0 = vp8le_multiplier_cost(target, src, n, 0, acc, counts, klogk) - 0.5
    c0 < bestc && (best = 0; bestc = c0)
    for d in (32, 16, 8, 4, 2, 1)                           # (libwebp's search: either side of the best, closer each time)
        centre = best
        for m in (centre - d, centre + d)
            -128 <= m <= 127 || continue
            c = vp8le_multiplier_cost(target, src, n, m, acc, counts, klogk)
            c < bestc && (best = m; bestc = c)
        end
    end
    best
end

"""
The cross-colour transform, in place on the residuals: per tile of 2^bits pixels, the green-to-red, green-to-blue and
red-to-blue multipliers that cost least. -> (the multipliers' sub-image, whether any isn't 0)
"""
function vp8le_cross_colour!(res::Vector{UInt32}, W::Int, H::Int, bits::Int)
    tw = cld(W, 1 << bits); th = cld(H, 1 << bits)
    out = Vector{UInt32}(undef, tw * th)
    tile = (1 << bits)^2
    g = Vector{Int}(undef, tile); r = Vector{Int}(undef, tile); sr = Vector{Int}(undef, tile); b = Vector{Int}(undef, tile)
    counts = zeros(Int, 256)
    klogk = [k == 0 ? 0.0 : k * log2(k) for k in 0:tile]
    hr = zeros(Int, 256, 1); hb = zeros(Int, 256, 1)
    top = log2(W * H + 256)
    accr = fill(top, 256, 1); accb = fill(top, 256, 1)
    pg2r = 0; pg2b = 0; pr2b = 0
    used = false
    @inbounds for ty in 0:(th - 1), tx in 0:(tw - 1)
        x0 = tx << bits; x1 = min(W, x0 + (1 << bits)) - 1
        y0 = ty << bits; y1 = min(H, y0 + (1 << bits)) - 1
        n = 0
        for y in y0:y1, x in x0:x1
            p = res[y*W+x+1]
            n += 1
            g[n] = Int(reinterpret(Int8, UInt8((p >> 8) & 0xff)))
            r[n] = Int((p >> 16) & 0xff); sr[n] = Int(reinterpret(Int8, UInt8((p >> 16) & 0xff)))
            b[n] = Int(p & 0xff)
        end
        g2r = vp8le_best_multiplier(r, g, n, view(accr, :, 1), counts, pg2r, klogk)
        # green-to-blue with red-to-blue 0, then red-to-blue given it
        g2b = vp8le_best_multiplier(b, g, n, view(accb, :, 1), counts, pg2b, klogk)
        for k in 1:n
            b[k] = (b[k] - ((g2b * g[k]) >> 5)) & 0xff
        end
        r2b = vp8le_best_multiplier(b, sr, n, view(accb, :, 1), counts, pr2b, klogk)
        k = 0
        for y in y0:y1, x in x0:x1
            i = y * W + x + 1
            k += 1
            p = res[i]
            nr = (r[k] - ((g2r * g[k]) >> 5)) & 0xff
            nb = (b[k] - ((r2b * sr[k]) >> 5)) & 0xff
            res[i] = (p & 0xff00ff00) | (UInt32(nr) << 16) | UInt32(nb)
            vp8le_count!(hr, accr, nr, 1, top); vp8le_count!(hb, accb, nb, 1, top)
        end
        (g2r | g2b | r2b) != 0 && (used = true)
        out[ty*tw+tx+1] = 0xff000000 | (UInt32(r2b & 0xff) << 16) | (UInt32(g2b & 0xff) << 8) | UInt32(g2r & 0xff)
        pg2r, pg2b, pr2b = g2r, g2b, r2b
    end
    out, used
end

"""
A VP8L bitstream for ARGB pixels: the 5-byte header first when `header` (not for an ALPH chunk's), then the transforms
and the entropy-coded image (unless `exact`, transparent pixels' colours not kept; `near_lossless` as
save_as_webp_lossless's). As libwebp's cruncher, several ways are tried and the smallest kept: with at most 256
colours, a palette (sorted, and in libwebp's minimized-delta order), and the palette's indices also under a predictor
(in the minimized-delta order and libwebp's two co-occurrence orders: palette.c); with 17 or more colours, also
subtract-green, a predictor and a cross-colour transform.
"""
function vp8le_encode(px::Vector{UInt32}, W::Int, H::Int; header::Bool = true, alpha::Bool = true, exact::Bool = true,
                      near_lossless::Integer = 100)
    function start()
        w = BitWriterLSB()
        if header
            putbits!(w, 0x2f, 8)
            putbits!(w, W - 1, 14); putbits!(w, H - 1, 14); putbits!(w, alpha ? 1 : 0, 1); putbits!(w, 0, 3)
        end
        w
    end
    sorted = vp8le_palette(px)
    best = UInt8[]
    keep(out) = (isempty(best) || length(out) < length(best)) && (best = out)
    if sorted !== nothing
        n = length(sorted)
        md = vp8le_palette_minimize_deltas(sorted)
        default = (n > 17 && sorted[1] == 0) ? vcat(sorted[2:end], sorted[1:1]) : sorted
        tried = Tuple{Vector{UInt32},Bool}[]
        cooc = n > 2 && W * H > 1 ? vp8le_cooccurrence(px, W, sorted) : nothing
        orders = Tuple{Vector{UInt32},Bool}[(md, false), (default, false), (md, true)]
        if cooc !== nothing
            push!(orders, (vp8le_palette_zeng(sorted, cooc; min_la = true), true), (vp8le_palette_minla_from_delta(sorted, cooc), true))
        end
        for (pal, spatial) in orders
            (pal, spatial) in tried && continue
            push!(tried, (pal, spatial))
            w = start()
            packed, pw, _ = vp8le_bundle(px, W, H, pal)
            putbits!(w, 1, 1); putbits!(w, 3, 2)            # COLOR_INDEXING_TRANSFORM
            # (transparent black last, past 17 colours, isn't stored: the decoder fills it in)
            ns = (n > 17 && pal[end] == 0) ? n - 1 : n
            putbits!(w, ns - 1, 8)
            write_entropy_image!(w, [k == 1 ? pal[1] : argb_sub(pal[k], pal[k-1]) for k in 1:ns], ns; main = false)
            if spatial
                pbits = vp8le_transform_bits(pw, H, 5)      # (libwebp's tiles for a palette's predictor)
                res, modes = vp8le_predictor(packed, pw, H, pbits)
                modes, pbits = vp8le_optimize_sampling(modes, pw, H, pbits)
                putbits!(w, 1, 1); putbits!(w, 0, 2)        # PREDICTOR_TRANSFORM
                putbits!(w, pbits - 2, 3)
                write_entropy_image!(w, modes, cld(pw, 1 << pbits); main = false)
                packed = res
            end
            putbits!(w, 0, 1)
            write_entropy_image!(w, packed, pw; main = true, hbits0 = 5, box = n <= 16)
            keep(finish!(w))
        end
        n <= 16 && return best
    end
    nlbits = vp8le_near_lossless_bits(near_lossless)
    # (near-lossless, without the predictor: the image itself rounded where it isn't smooth, as libwebp's)
    pxn = nlbits > 0 ? vp8le_near_lossless(px, W, H, nlbits) : px
    subtract_green(px) = map(px) do p
        gr = (p >> 8) & 0xff
        (p & 0xff00ff00) | ((((p >> 16) - gr) & 0xff) << 16) | (((p & 0xff) - gr) & 0xff)
    end
    g = subtract_green(px)
    gn = nlbits > 0 ? subtract_green(pxn) : g
    # (libwebp's spatial-and-subtract-green; for a small image, also its direct, subtract-green and spatial modes, which
    # libwebp picks between by estimating entropies)
    # (and for a small one, the predictor with one mode for the whole image: #466)
    for (sub_green, spatial, single) in (W * H <= 1 << 16 ? ((true, true, false), (false, false, false), (true, false, false), (false, true, false),
                                                             (true, true, true), (false, true, true)) : ((true, true, false),))
        src = spatial ? (sub_green ? g : px) : (sub_green ? gn : pxn)
        if !spatial
            w = start()
            sub_green && (putbits!(w, 1, 1); putbits!(w, 2, 2))        # SUBTRACT_GREEN_TRANSFORM
            putbits!(w, 0, 1)                               # no more transforms
            write_entropy_image!(w, src, W; main = true)
            keep(finish!(w))
            continue
        end
        pbits = vp8le_transform_bits(W, H, 3)              # (libwebp's 8×8 tiles; 16×16 for colour, 32×32 when big)
        res, modes = vp8le_predictor(src, W, H, pbits; exact, maxq = 1 << nlbits, sub_green, single)
        modes, pbits = vp8le_optimize_sampling(modes, W, H, pbits)
        cbits = W * H > 100_000 ? 5 : 4
        # (a tiny image also without the cross-colour transform, whose sub-image may cost more than it saves)
        plain = W * H <= 4096 ? copy(res) : nothing
        xform, used = vp8le_cross_colour!(res, W, H, cbits)
        used && ((xform, cbits) = vp8le_optimize_sampling(xform, W, H, cbits))
        for cross in (used ? (plain === nothing ? (true,) : (true, false)) : (false,))
            w = start()
            # (written in this order, undone by the decoder in reverse: subtract green last)
            sub_green && (putbits!(w, 1, 1); putbits!(w, 2, 2))        # SUBTRACT_GREEN_TRANSFORM
            putbits!(w, 1, 1); putbits!(w, 0, 2)            # PREDICTOR_TRANSFORM
            putbits!(w, pbits - 2, 3)
            write_entropy_image!(w, modes, cld(W, 1 << pbits); main = false)
            if cross
                putbits!(w, 1, 1); putbits!(w, 1, 2)        # CROSS_COLOR_TRANSFORM
                putbits!(w, cbits - 2, 3)
                write_entropy_image!(w, xform, cld(W, 1 << cbits); main = false)
            end
            putbits!(w, 0, 1)                               # no more transforms
            write_entropy_image!(w, (cross || !used) ? res : plain, W; main = true)
            keep(finish!(w))
        end
    end
    best
end

"""
libwebp's VP8LOptimizeSampling: a transform's sub-image (tiles of 2^bits) made coarser, up to 2^max_bits, while its
groups of tiles are uniform (the rows checked as libwebp checks them: the first of each group's against the next's).
-> (sub-image, bits)
"""
function vp8le_optimize_sampling(img::Vector{UInt32}, W::Int, H::Int, bits::Int, max_bits::Int = 9)
    w = cld(W, 1 << bits); h = cld(H, 1 << bits)
    best = bits
    while best < max_bits
        sq = 1 << (best - bits); nsq = sq << 1
        good = true
        y = 0
        while y + sq < h
            if view(img, y*w+1:y*w+w) != view(img, (y+sq)*w+1:(y+sq)*w+w)
                good = false
                break
            end
            y += nsq
        end
        good || break
        best += 1
    end
    best == bits && return img, bits
    while best > bits
        sq = 1 << (best - bits)
        good = true
        for y in 0:(h - 1), x in 0:sq:(w - 1), i in (x + 1):(min(x + sq, w) - 1)
            img[y*w+i+1] != img[y*w+x+1] && (good = false; break)
        end
        good && break
        best -= 1
    end
    best == bits && return img, bits
    sq = 1 << (best - bits)
    nw = cld(W, 1 << best); nh = cld(H, 1 << best)
    [img[sq * (y * w + x) + 1] for y in 0:(nh - 1) for x in 0:(nw - 1)], best
end

"libwebp's ClampBits for a transform's tiles: `bits`, but larger while the sub-image is over 2^14 tiles, smaller while it's one tile."
function vp8le_transform_bits(W::Int, H::Int, bits::Int)
    tiles(b) = cld(W, 1 << b) * cld(H, 1 << b)
    while bits < 9 && tiles(bits) > 1 << 14
        bits += 1
    end
    while bits > 2 && tiles(bits) == 1 && tiles(bits - 1) == 1
        bits -= 1
    end
    bits
end

"""
    save_as_webp(img; quality=80, lossless=false, alpha_quality=100, exact=false, method=4, near_lossless=100) -> Vector{UInt8}

Encode as WebP: lossy (VP8, with `quality` from 0 to 100, and an ALPH chunk for transparency, lossless unless
`alpha_quality` is under 100; `method` 0-6, libwebp's and Pillow's speed/size trade-off, 4 by default:
vp8_encode.jl's encode_vp8), or lossless (VP8L) with `lossless = true` (`near_lossless` under 100 for libwebp's
near-lossless: save_as_webp_lossless), as Willow's `save_as_webp`. Unless `exact`, the colour of a fully
transparent pixel isn't kept (libwebp's and Pillow's default): lossless, it's made transparent black and then whatever
the predictor predicts there; lossy, see vp8_rgb_to_yuv420.
"""
save_as_webp(r::Raster; quality::Integer = 80, lossless::Bool = false, alpha_quality::Integer = 100, exact::Bool = false,
             method::Integer = 4, near_lossless::Integer = 100) =
    lossless ? save_as_webp_lossless(r; exact, near_lossless) : save_as_webp_lossy(r; quality, alpha_quality, exact, method)

"""
A lossless WebP (VP8L) of the image; unless `exact`, the colour of its fully transparent pixels isn't kept (libwebp's
default: made transparent black, and under the predictor whatever it predicts). With `near_lossless` under 100 (as
libwebp's `-near_lossless`: 100 off, 0 the most), the colours may move by up to 2^(5 - near_lossless ÷ 20) where
the image isn't smooth (not with a palette), for a smaller file.
"""
function save_as_webp_lossless(r::Raster; exact::Bool = false, near_lossless::Integer = 100)
    (r.width <= 16384 && r.height <= 16384) || throw(ArgumentError("WebP images are at most 16384×16384"))
    rgba = convert_channels(r, 4)
    W, H = r.width, r.height
    d = rgba.data
    px = Vector{UInt32}(undef, W * H)
    alpha_used = false
    @inbounds for i in 0:(W * H - 1)
        a = d[4i+4]
        a != 0xff && (alpha_used = true)
        px[i+1] = (a == 0 && !exact) ? 0x00000000 : (UInt32(a) << 24) | (UInt32(d[4i+1]) << 16) | (UInt32(d[4i+2]) << 8) | UInt32(d[4i+3])
    end
    data = vp8le_encode(px, W, H; alpha = alpha_used, exact, near_lossless)
    io = IOBuffer()
    chunk = length(data)
    write(io, b"RIFF", htol(UInt32(4 + 8 + chunk + isodd(chunk))), b"WEBP", b"VP8L", htol(UInt32(chunk)), data)
    isodd(chunk) && write(io, 0x00)
    take!(io)
end
