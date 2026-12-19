# WebP: lossless (VP8L) encoding ----------------------------------------------------------------------------------
#
# As libwebp's encoder, in outline (#444): an image of at most 256 colours gets a palette (the colour-indexing
# transform, its pixels bundled two, four or eight to a byte when there are few colours); any other image (and one
# of 17-256 colours, where that comes out smaller) gets subtract-green, a predictor per tile (whichever of the 14
# modes costs least against the residuals' histograms so far) and a cross-colour transform per tile. The pixels are
# then coded with LZ77 backward references (hash chains; the short 2D codes for nearby pixels), the colour cache of
# the size estimated to cost least, and Huffman codes. Lossy WebP is vp8_encode.jl's.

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

@inline argb_sub(a::UInt32, b::UInt32) = (((a & 0xff00ff00) | 0x00ff00ff) - (b & 0xff00ff00)) & 0xff00ff00 |
                                          (((a & 0x00ff00ff) | 0xff00ff00) - (b & 0x00ff00ff)) & 0x00ff00ff

# --- backward references and the colour cache ------------------------------------------------------------------------

const VP8LE_HASH_BITS = 18
const VP8LE_MAX_CHAIN = 64                                  # (hash chain candidates looked at per pixel)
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
The image as LZ77 tokens: `lens[k] == 0` for a literal pixel `vals[k]`, else a copy of `lens[k]` pixels from `vals[k]`
pixels back (the pixel to the left and the one above tried first, then the hash chain of the pixel pair, nearest first).
"""
function vp8le_backward_refs(px::Vector{UInt32}, width::Int)
    n = length(px)
    lens = Int32[]; vals = UInt32[]
    sizehint!(lens, n ÷ 2); sizehint!(vals, n ÷ 2)
    head = zeros(Int32, 1 << VP8LE_HASH_BITS)
    prev = zeros(Int32, n)
    i = 1
    @inbounds while i <= n
        maxlen = min(4096, n - i + 1)
        bestlen = 0; bestdist = 0
        if maxlen >= 3
            if i > 1
                l = vp8le_match_length(px, i, i - 1, maxlen)
                l > bestlen && (bestlen = l; bestdist = 1)
            end
            if i > width && bestlen < maxlen
                l = vp8le_match_length(px, i, i - width, maxlen)
                l > bestlen && (bestlen = l; bestdist = width)
            end
            if bestlen < maxlen
                c = Int(head[vp8le_hash(px[i], px[i+1])])
                steps = 0
                while c > 0 && steps < VP8LE_MAX_CHAIN && i - c <= VP8LE_MAX_DISTANCE
                    if px[c+bestlen] == px[i+bestlen]
                        l = vp8le_match_length(px, i, c, maxlen)
                        if l > bestlen
                            bestlen = l; bestdist = i - c
                            l == maxlen && break
                        end
                    end
                    c = Int(prev[c]); steps += 1
                end
            end
        end
        step = bestlen >= 3 ? bestlen : 1
        if bestlen >= 3
            push!(lens, Int32(bestlen)); push!(vals, UInt32(bestdist))
        else
            push!(lens, Int32(0)); push!(vals, px[i])
        end
        for k in i:min(i + step - 1, n - 1)                 # (every pixel goes in the chains, copied or not)
            h = vp8le_hash(px[k], px[k+1])
            prev[k] = head[h]; head[h] = Int32(k)
        end
        i += step
    end
    lens, vals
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
        total += used <= 1 ? 2.0 * used : t * log2(t) - s + 3.0 * used + 10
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

"""
Entropy-code an ARGB image (one UInt32 per pixel, row by row) `width` wide: backward references, the colour cache
estimated to cost least (none for small images) and Huffman codes; for a main image (which has the meta prefix code bit)
of some size, also with codes per group of tiles, kept if that comes out smaller.
"""
function write_entropy_image!(w::BitWriterLSB, px::Vector{UInt32}, width::Int; main::Bool)
    lens, vals = vp8le_backward_refs(px, width)
    dcodes = vp8le_distance_codes(width)
    best_cb = 0; best_bits = Inf
    one = [1]
    for cb in 0:(length(px) < 64 ? 0 : 10)
        h, extra = vp8le_symbol_histograms(lens, vals, px, cb, dcodes, width, 0, one, 1)
        bits = vp8le_group_bits(h, 1, h, 0, 280 + (cb == 0 ? 0 : 1 << cb)) + extra
        bits < best_bits && (best_bits = bits; best_cb = cb)
    end
    height = cld(length(px), width)
    if !main || length(px) < 4096
        vp8le_write_tokens!(w, px, width, lens, vals, dcodes, best_cb, main, 0, one, 1)
        return w
    end
    hbits = 3                                               # (libwebp's tile size, larger for big images)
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

@inline function vp8le_prediction(px::Vector{UInt32}, i::Int, x::Int, y::Int, W::Int, mode::Int)
    y == 0 && return x == 0 ? 0xff000000 : px[i-1]
    x == 0 && return px[i-W]
    vp8l_predict(mode, px[i-1], px[i-W], px[i-W+1], px[i-W-1])
end

# Per-symbol costs from histograms: -log2 of each value's (smoothed) share.
function vp8le_costs!(cost::Matrix{Float64}, hist::Matrix{Int})
    @inbounds for c in 1:size(hist, 2)
        t = log2(sum(view(hist, :, c)) + 256)
        for v in 1:256
            cost[v, c] = t - log2(hist[v, c] + 1)
        end
    end
    cost
end

"""
The predictor transform: for each tile of 2^bits pixels, the mode (0-13) whose residuals cost least against the residual
histograms so far. -> (residuals, the modes' sub-image)
"""
function vp8le_predictor(px::Vector{UInt32}, W::Int, H::Int, bits::Int)
    tw = cld(W, 1 << bits); th = cld(H, 1 << bits)
    res = similar(px)
    modes = Vector{UInt32}(undef, tw * th)
    hist = zeros(Int, 256, 4)
    cost = zeros(256, 4)
    prev_mode = 11
    @inbounds for ty in 0:(th - 1), tx in 0:(tw - 1)
        x0 = tx << bits; x1 = min(W, x0 + (1 << bits)) - 1
        y0 = ty << bits; y1 = min(H, y0 + (1 << bits)) - 1
        vp8le_costs!(cost, hist)
        best_mode = prev_mode; best = Inf
        for m in (prev_mode, 0:13...)
            (m == prev_mode && best < Inf) && continue
            c = 0.0
            for y in y0:y1
                for x in x0:x1
                    i = y * W + x + 1
                    r = argb_sub(px[i], vp8le_prediction(px, i, x, y, W, m))
                    c += cost[(r & 0xff) + 1, 1] + cost[((r >> 8) & 0xff) + 1, 2] + cost[((r >> 16) & 0xff) + 1, 3] + cost[(r >> 24) + 1, 4]
                end
                c >= best && break
            end
            c < best && (best = c; best_mode = m)
        end
        for y in y0:y1, x in x0:x1
            i = y * W + x + 1
            r = argb_sub(px[i], vp8le_prediction(px, i, x, y, W, best_mode))
            res[i] = r
            hist[(r & 0xff) + 1, 1] += 1; hist[((r >> 8) & 0xff) + 1, 2] += 1; hist[((r >> 16) & 0xff) + 1, 3] += 1; hist[(r >> 24) + 1, 4] += 1
        end
        modes[ty*tw+tx+1] = 0xff000000 | (UInt32(best_mode) << 8)
        prev_mode = best_mode
    end
    res, modes
end

# A cross-colour multiplier's cost on a tile: the transformed channel's entropy, plus half its cost against the
# image's histogram so far.
function vp8le_multiplier_cost(target::Vector{Int}, src::Vector{Int}, n::Int, m::Int, acc::Vector{Float64}, counts::Vector{Int})
    fill!(counts, 0)
    c = 0.0
    @inbounds for k in 1:n
        v = (target[k] - ((m * src[k]) >> 5)) & 0xff
        counts[v+1] += 1
        c += acc[v+1]
    end
    s = 0.0
    @inbounds for k in counts
        k > 0 && (s += k * log2(n / k))
    end
    s + 0.5c
end

# The multiplier (-128..127) for which the tile's `target - (m * src) >> 5` costs least: a coarse search, then around
# the best (ties to the previous tile's, then 0).
function vp8le_best_multiplier(target::Vector{Int}, src::Vector{Int}, n::Int, acc::Vector{Float64}, counts::Vector{Int}, prev::Int)
    best = prev; bestc = vp8le_multiplier_cost(target, src, n, prev, acc, counts) - 1.0
    c0 = vp8le_multiplier_cost(target, src, n, 0, acc, counts) - 0.5
    c0 < bestc && (best = 0; bestc = c0)
    for m in -128:8:127
        c = vp8le_multiplier_cost(target, src, n, m, acc, counts)
        c < bestc && (best = m; bestc = c)
    end
    centre = best
    for m in max(-128, centre - 7):min(127, centre + 7)
        m == centre && continue
        c = vp8le_multiplier_cost(target, src, n, m, acc, counts)
        c < bestc && (best = m; bestc = c)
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
    hr = zeros(Int, 256, 1); hb = zeros(Int, 256, 1)
    accr = zeros(256, 1); accb = zeros(256, 1)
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
        vp8le_costs!(accr, hr); vp8le_costs!(accb, hb)
        g2r = vp8le_best_multiplier(r, g, n, vec(accr), counts, pg2r)
        # green-to-blue with red-to-blue 0, then red-to-blue given it
        g2b = vp8le_best_multiplier(b, g, n, vec(accb), counts, pg2b)
        for k in 1:n
            b[k] = (b[k] - ((g2b * g[k]) >> 5)) & 0xff
        end
        r2b = vp8le_best_multiplier(b, sr, n, vec(accb), counts, pr2b)
        k = 0
        for y in y0:y1, x in x0:x1
            i = y * W + x + 1
            k += 1
            p = res[i]
            nr = (r[k] - ((g2r * g[k]) >> 5)) & 0xff
            nb = (b[k] - ((r2b * sr[k]) >> 5)) & 0xff
            res[i] = (p & 0xff00ff00) | (UInt32(nr) << 16) | UInt32(nb)
            hr[nr+1, 1] += 1; hb[nb+1, 1] += 1
        end
        (g2r | g2b | r2b) != 0 && (used = true)
        out[ty*tw+tx+1] = 0xff000000 | (UInt32(r2b & 0xff) << 16) | (UInt32(g2b & 0xff) << 8) | UInt32(g2r & 0xff)
        pg2r, pg2b, pr2b = g2r, g2b, r2b
    end
    out, used
end

"""
A VP8L bitstream for ARGB pixels: the 5-byte header first when `header` (not for an ALPH chunk's), then the transforms
and the entropy-coded image. A palette when there are at most 256 colours; with 17 or more, the spatial transforms too,
whichever comes out smaller.
"""
function vp8le_encode(px::Vector{UInt32}, W::Int, H::Int; header::Bool = true, alpha::Bool = true)
    function start()
        w = BitWriterLSB()
        if header
            putbits!(w, 0x2f, 8)
            putbits!(w, W - 1, 14); putbits!(w, H - 1, 14); putbits!(w, alpha ? 1 : 0, 1); putbits!(w, 0, 3)
        end
        w
    end
    pal = vp8le_palette(px)
    best = UInt8[]
    if pal !== nothing
        w = start()
        packed, pw, _ = vp8le_bundle(px, W, H, pal)
        putbits!(w, 1, 1); putbits!(w, 3, 2)                # COLOR_INDEXING_TRANSFORM
        putbits!(w, length(pal) - 1, 8)
        write_entropy_image!(w, [k == 1 ? pal[1] : argb_sub(pal[k], pal[k-1]) for k in eachindex(pal)], length(pal); main = false)
        putbits!(w, 0, 1)
        write_entropy_image!(w, packed, pw; main = true)
        best = finish!(w)
        length(pal) <= 16 && return best
    end
    w = start()
    g = similar(px)
    @inbounds for i in eachindex(px)                       # subtract green
        p = px[i]; gr = (p >> 8) & 0xff
        g[i] = (p & 0xff00ff00) | ((((p >> 16) - gr) & 0xff) << 16) | (((p & 0xff) - gr) & 0xff)
    end
    pbits = 3                                               # (libwebp's 8×8 tiles; 16×16 for colour, 32×32 when big)
    res, modes = vp8le_predictor(g, W, H, pbits)
    cbits = W * H > 100_000 ? 5 : 4
    xform, used = vp8le_cross_colour!(res, W, H, cbits)
    # (written in this order, undone by the decoder in reverse: subtract green last)
    putbits!(w, 1, 1); putbits!(w, 2, 2)                    # SUBTRACT_GREEN_TRANSFORM
    putbits!(w, 1, 1); putbits!(w, 0, 2)                    # PREDICTOR_TRANSFORM
    putbits!(w, pbits - 2, 3)
    write_entropy_image!(w, modes, cld(W, 1 << pbits); main = false)
    if used
        putbits!(w, 1, 1); putbits!(w, 1, 2)                # CROSS_COLOR_TRANSFORM
        putbits!(w, cbits - 2, 3)
        write_entropy_image!(w, xform, cld(W, 1 << cbits); main = false)
    end
    putbits!(w, 0, 1)                                       # no more transforms
    write_entropy_image!(w, res, W; main = true)
    out = finish!(w)
    (isempty(best) || length(out) < length(best)) ? out : best
end

"""
    save_as_webp(img; quality=80, lossless=false, alpha_quality=100, exact=false) -> Vector{UInt8}

Encode as WebP: lossy (VP8, with `quality` from 0 to 100, and an ALPH chunk for transparency, lossless unless
`alpha_quality` is under 100; vp8_encode.jl), or lossless (VP8L) with `lossless = true`, as Willow's `save_as_webp`.
Unless `exact`, the colour of a fully transparent pixel isn't kept (libwebp's and Pillow's default): lossless, it's
made transparent black; lossy, see vp8_rgb_to_yuv420.
"""
save_as_webp(r::Raster; quality::Integer = 80, lossless::Bool = false, alpha_quality::Integer = 100, exact::Bool = false) =
    lossless ? save_as_webp_lossless(r; exact) : save_as_webp_lossy(r; quality, alpha_quality, exact)

"A lossless WebP (VP8L) of the image; unless `exact`, its fully transparent pixels made transparent black (libwebp's default)."
function save_as_webp_lossless(r::Raster; exact::Bool = false)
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
    data = vp8le_encode(px, W, H; alpha = alpha_used)
    io = IOBuffer()
    chunk = length(data)
    write(io, b"RIFF", htol(UInt32(4 + 8 + chunk + isodd(chunk))), b"WEBP", b"VP8L", htol(UInt32(chunk)), data)
    isodd(chunk) && write(io, 0x00)
    take!(io)
end
