# WebP: lossy (VP8 key frame) encoding ------------------------------------------------------------------------------
#
# A VP8 encoder in libwebp's way (see webp.NOTICE). RGB to YUV 4:2:0 (libwebp's coefficients). The macroblocks are
# sorted by how busy their luma is into up to four segments, each with its own quantizer: finer for the flat ones, where
# errors show, and coarser for the busy ones, which hide them (libwebp's spatial noise shaping, its curve). Each
# macroblock gets the 16×16 luma mode or the sixteen 4×4 modes, and the chroma mode, that cost least: from method 3 in
# distortion + λ × bits (rate-distortion, the bits counted with level costs from the probabilities, refreshed from the
# tokens so far every eighth of the picture as libwebp's token loop), below that by the prediction's error. The levels
# are rounded (the last ±1s dropped where that pays), or chosen by trellis quantization at methods 5 and 6 (#448, #466).
# The coefficient probabilities are then sent where the picture's own statistics beat the defaults; from method 4 the
# loop filter's levels (and from 5 its sharpness) chosen by SSIM. One token partition unless asked for more. The
# reconstruction it predicts from is the decoder's own (vp8_decode.jl's prediction and transforms), so the two can't
# drift apart. Transparency goes in an ALPH chunk, compressed losslessly (VP8L).

mutable struct BoolEncoder
    out::Vector{UInt8}
    range::UInt32
    bottom::UInt32
    bit_count::Int
end
BoolEncoder() = BoolEncoder(UInt8[], 0x000000ff, 0x00000000, 24)
# (RFC 6386 section 7.3's encoder)
function vp8_put!(e::BoolEncoder, prob::Integer, bit::Integer)
    split = UInt32(1) + (((e.range - UInt32(1)) * UInt32(prob)) >> 8)
    if bit != 0
        e.bottom += split
        e.range -= split
    else
        e.range = split
    end
    while e.range < 128
        e.range <<= 1
        if e.bottom & 0x80000000 != 0                     # a carry into the bytes already written
            i = length(e.out)
            while i >= 1 && e.out[i] == 0xff
                e.out[i] = 0x00
                i -= 1
            end
            i >= 1 && (e.out[i] += 0x01)
        end
        e.bottom <<= 1
        e.bit_count -= 1
        if e.bit_count == 0
            push!(e.out, UInt8(e.bottom >> 24))
            e.bottom &= 0x00ffffff
            e.bit_count = 8
        end
    end
end
vp8_put_literal!(e::BoolEncoder, v::Integer, n::Integer) = for k in (n - 1):-1:0; vp8_put!(e, 128, (v >> k) & 1); end
function vp8_finish!(e::BoolEncoder)
    for _ in 1:40                                         # (pushes the last bits out, as libvpx's vp8_stop_encode)
        vp8_put!(e, 128, 0)
    end
    e.out
end

# --- bit costs (for the rate-distortion choices) and token counts (for the probabilities sent) ------------------------

# what a 0 costs with probability p/256 of a 0, in 1/256ths of a bit (a 1 costs VP8_BIT_COST[256 - p])
const VP8_BIT_COST = [round(Int, -256 * log2(p / 256)) for p in 1:255]
@inline vp8_bit_cost(p::Integer, bit::Integer) = bit == 0 ? VP8_BIT_COST[Int(p)] : VP8_BIT_COST[256 - Int(p)]

"A stand-in for the bool encoder that adds up what the bits would cost (in 1/256ths of a bit)."
mutable struct VP8BitCost
    cost::Int
end
@inline vp8_put!(c::VP8BitCost, prob::Integer, bit::Integer) = (c.cost += vp8_bit_cost(prob, bit); nothing)

"A stand-in for the bool encoder that counts the 0s and 1s coded with each coefficient probability."
struct VP8TokenStats
    n::Matrix{Int}                                    # (probability index, bit + 1)
end
VP8TokenStats() = VP8TokenStats(zeros(Int, length(VP8_DEFAULT_COEFF_PROBS), 2))
@inline vp8_put!(::VP8TokenStats, ::Integer, ::Integer) = nothing     # (the fixed probabilities aren't sent)

# a bit coded with the coefficient probability probs[i]
@inline vp8_put_tok!(e, probs::Vector{UInt8}, i::Int, bit::Integer) = vp8_put!(e, probs[i], bit)
@inline vp8_put_tok!(s::VP8TokenStats, ::Vector{UInt8}, i::Int, bit::Integer) = (s.n[i, bit+1] += 1; nothing)

# the branches (node, bit) from the root of VP8_BMODE_TREE to each 4×4 mode's leaf
const VP8_BMODE_PATHS = let paths = Vector{Vector{Tuple{Int,Int}}}(undef, 10)
    function walk(i, acc)
        for b in 0:1
            v = VP8_BMODE_TREE[2i + b + 1]
            v <= 0 ? (paths[1 - v] = vcat(acc, [(i, b)])) : walk(v, vcat(acc, [(i, b)]))
        end
    end
    walk(0, Tuple{Int,Int}[])
    paths
end
"Write a 4×4 block's mode, given the modes of the blocks above (`t`) and to the left (`l`)."
function vp8_put_bmode!(e, t::Int, l::Int, mode::Int)
    po = (t * 10 + l) * 9
    for (i, b) in VP8_BMODE_PATHS[mode+1]
        vp8_put!(e, VP8_KF_BMODE_PROBS[po + i + 1], b)
    end
end
# what each 4×4 mode costs, by the modes above and to the left: [mode+1, l+1, t+1]
const VP8_BMODE_COST = [(c = VP8BitCost(0); vp8_put_bmode!(c, t, l, m); c.cost) for m in 0:9, l in 0:9, t in 0:9]
# what the 16×16 luma modes and the chroma modes cost (indexed by mode + 1: DC, TM, V, H)
const VP8_YMODE_COST = (vp8_bit_cost(145, 1) + vp8_bit_cost(156, 0) + vp8_bit_cost(163, 0),
                        vp8_bit_cost(145, 1) + vp8_bit_cost(156, 1) + vp8_bit_cost(128, 1),
                        vp8_bit_cost(145, 1) + vp8_bit_cost(156, 0) + vp8_bit_cost(163, 1),
                        vp8_bit_cost(145, 1) + vp8_bit_cost(156, 1) + vp8_bit_cost(128, 0))
const VP8_UVMODE_COST = (vp8_bit_cost(142, 0), vp8_bit_cost(142, 1) + vp8_bit_cost(114, 1) + vp8_bit_cost(183, 1),
                         vp8_bit_cost(142, 1) + vp8_bit_cost(114, 0), vp8_bit_cost(142, 1) + vp8_bit_cost(114, 1) + vp8_bit_cost(183, 0))

# --- the forward transforms (libwebp's) -------------------------------------------------------------------------------

"The DCT of the 4×4 differences `src - pred` (16 values each, row by row) into `out`."
function vp8_fdct!(out::Vector{Int}, oo::Int, d::Vector{Int})
    # (the rows' pass in a tuple: no array made for each block)
    t = ntuple(Val(16)) do k
        i = (k - 1) >> 2; c = (k - 1) & 3
        @inbounds d0 = d[4i+1]; @inbounds d1 = d[4i+2]; @inbounds d2 = d[4i+3]; @inbounds d3 = d[4i+4]
        a0 = d0 + d3; a1 = d1 + d2; a2 = d1 - d2; a3 = d0 - d3
        c == 0 ? (a0 + a1) * 8 : c == 1 ? (a2 * 2217 + a3 * 5352 + 1812) >> 9 :
        c == 2 ? (a0 - a1) * 8 : (a3 * 2217 - a2 * 5352 + 937) >> 9
    end
    @inbounds for i in 0:3
        a0 = t[i+1] + t[i+13]; a1 = t[i+5] + t[i+9]; a2 = t[i+5] - t[i+9]; a3 = t[i+1] - t[i+13]
        out[oo+i+1] = (a0 + a1 + 7) >> 4
        out[oo+i+5] = ((a2 * 2217 + a3 * 5352 + 12000) >> 16) + (a3 != 0 ? 1 : 0)
        out[oo+i+9] = (a0 - a1 + 7) >> 4
        out[oo+i+13] = (a3 * 2217 - a2 * 5352 + 51000) >> 16
    end
end
"The WHT of the 16 luma DCs (`dc[n+1]` the DC of block n, row by row) into `out`."
function vp8_fwht!(out::Vector{Int}, dc::Vector{Int})
    t = ntuple(Val(16)) do k
        i = (k - 1) >> 2; r = (k - 1) & 3
        @inbounds a0 = dc[4i+1] + dc[4i+3]; @inbounds a1 = dc[4i+2] + dc[4i+4]
        @inbounds a2 = dc[4i+2] - dc[4i+4]; @inbounds a3 = dc[4i+1] - dc[4i+3]
        r == 0 ? a0 + a1 : r == 1 ? a3 + a2 : r == 2 ? a3 - a2 : a0 - a1
    end
    @inbounds for i in 0:3
        a0 = t[i+1] + t[i+9]; a1 = t[i+5] + t[i+13]; a2 = t[i+5] - t[i+13]; a3 = t[i+1] - t[i+9]
        out[i+1] = (a0 + a1) >> 1; out[i+5] = (a3 + a2) >> 1; out[i+9] = (a3 - a2) >> 1; out[i+13] = (a0 - a1) >> 1
    end
    out
end

# a coefficient's level: rounded for the DCs, the rest rounded up from `bias`/256 past a step (a dead zone below 128)
@inline vp8_quantize(c::Int, q::Int, dc::Bool, bias::Int = 96) =
    (l = (abs(c) + (dc ? q >> 1 : (q * bias) >> 8)) ÷ q; l = min(l, 2047); c < 0 ? -l : l)
# (the AC rounding and the rate-distortion trade-off by quality, tuned against libwebp (#466): a dead zone of
# 110/256 up to quality 50, none by 95; lambda from 0.012 to 0.02)
vp8_ac_bias(quality::Real) = round(Int, 110 + 18 * clamp((quality - 50) / 45, 0, 1))
vp8_default_lambda(quality::Real) = 0.012 * (0.02 / 0.012)^clamp((quality - 50) / 45, 0, 1)
# (the trellis's λ, a share of the modes': all of it up to quality 50, a quarter by 80, half by 95; #466)
vp8_trellis_scale(quality::Real) = quality <= 80 ? 0.25^clamp((quality - 50) / 30, 0, 1) : 0.25 * 2^((min(quality, 95) - 80) / 15)

# --- tokens -----------------------------------------------------------------------------------------------------------

"Write a block's levels (zigzag order, `lv[1:16]`) from index `first`; returns whether it had any (the context flag)."
function vp8_put_coeffs!(e, probs::Vector{UInt8}, t::Int, ctx::Int, lv::AbstractVector{Int}, first::Int)
    last = -1
    for n in 15:-1:first
        lv[n+1] != 0 && (last = n; break)
    end
    n = first
    o = vp8_prob_index(t, VP8_BANDS[n+1], ctx)
    while n < 16
        if n > last
            vp8_put_tok!(e, probs, o + 1, 0)              # end of block
            break
        end
        vp8_put_tok!(e, probs, o + 1, 1)
        while lv[n+1] == 0
            vp8_put_tok!(e, probs, o + 2, 0)
            n += 1
            o = vp8_prob_index(t, VP8_BANDS[n+1], 0)
        end
        vp8_put_tok!(e, probs, o + 2, 1)
        v = abs(lv[n+1])
        if v == 1
            vp8_put_tok!(e, probs, o + 3, 0)
            o = vp8_prob_index(t, VP8_BANDS[n+2], 1)
        else
            vp8_put_tok!(e, probs, o + 3, 1)
            if v <= 4
                vp8_put_tok!(e, probs, o + 4, 0)
                if v == 2
                    vp8_put_tok!(e, probs, o + 5, 0)
                else
                    vp8_put_tok!(e, probs, o + 5, 1); vp8_put_tok!(e, probs, o + 6, v - 3)
                end
            else
                vp8_put_tok!(e, probs, o + 4, 1)
                if v <= 10
                    vp8_put_tok!(e, probs, o + 7, 0)
                    if v <= 6
                        vp8_put_tok!(e, probs, o + 8, 0); vp8_put!(e, 159, v - 5)
                    else
                        vp8_put_tok!(e, probs, o + 8, 1); vp8_put!(e, 165, ((v - 7) >> 1) & 1); vp8_put!(e, 145, (v - 7) & 1)
                    end
                else
                    vp8_put_tok!(e, probs, o + 7, 1)
                    cat = v < 19 ? 0 : v < 35 ? 1 : v < 67 ? 2 : 3
                    vp8_put_tok!(e, probs, o + 9, cat >> 1); vp8_put_tok!(e, probs, o + 10 + (cat >> 1), cat & 1)
                    extra = v - (3 + (8 << cat))
                    tab = VP8_CAT_PROBS[cat+1]
                    nb = length(tab)
                    for k in 1:nb
                        vp8_put!(e, tab[k], (extra >> (nb - k)) & 1)
                    end
                end
            end
            o = vp8_prob_index(t, VP8_BANDS[n+2], 2)
        end
        vp8_put!(e, 128, lv[n+1] < 0 ? 1 : 0)
        n += 1
    end
    last >= first
end
"What a block's levels cost (1/256ths of a bit)."
vp8_coeff_cost(c::VP8BitCost, probs::Vector{UInt8}, t::Int, ctx::Int, lv::AbstractVector{Int}, first::Int) =
    (c.cost = 0; vp8_put_coeffs!(c, probs, t, ctx, lv, first); c.cost)

"""
Write a macroblock's levels (Y2 unless 4×4, the 16 Y, the 4 U and 4 V blocks) with the contexts of the blocks above
(`nz_top[mb_x+1, :]`) and to the left (`nz_left`), which it updates as the decoder does.
"""
function vp8_put_mb_tokens!(e, probs::Vector{UInt8}, lv::AbstractVector{Int}, i4::Bool, skip::Bool, mb_x::Int,
                            nz_top::Matrix{Int}, nz_left::Vector{Int})
    if skip
        for k in 1:8
            nz_left[k] = 0; nz_top[mb_x+1, k] = 0
        end
        i4 || (nz_left[9] = 0; nz_top[mb_x+1, 9] = 0)        # (a 4×4 macroblock has no Y2: its context stays)
        return
    end
    first = 0
    if !i4
        f = vp8_put_coeffs!(e, probs, 1, nz_top[mb_x+1, 9] + nz_left[9], view(lv, 1:16), 0)
        nz_top[mb_x+1, 9] = nz_left[9] = f ? 1 : 0
        first = 1
    end
    t = i4 ? 3 : 0
    for y in 0:3, x in 0:3
        n = 4y + x
        f = vp8_put_coeffs!(e, probs, t, nz_left[y+1] + nz_top[mb_x+1, x+1], view(lv, 16(n + 1)+1:16(n + 2)), first)
        nz_left[y+1] = nz_top[mb_x+1, x+1] = f ? 1 : 0
    end
    for (ch, base) in ((0, 16), (2, 20)), y in 0:1, x in 0:1
        blk = base + 2y + x
        f = vp8_put_coeffs!(e, probs, 2, nz_left[5 + ch + y] + nz_top[mb_x+1, 5 + ch + x], view(lv, 16(blk + 1)+1:16(blk + 2)), 0)
        nz_left[5 + ch + y] = nz_top[mb_x+1, 5 + ch + x] = f ? 1 : 0
    end
end

"""
The coefficient probabilities to send: each default replaced by the one the counts call for where that saves more
than the update costs (8 bits and its flag), as libwebp's.
"""
function vp8_update_probs(stats::VP8TokenStats)
    probs = copy(VP8_DEFAULT_COEFF_PROBS)
    upd = falses(length(probs))
    for i in eachindex(probs)
        n0 = stats.n[i, 1]; n1 = stats.n[i, 2]
        n0 + n1 == 0 && continue
        old = Int(probs[i]); new = clamp(round(Int, 256 * n0 / (n0 + n1)), 1, 255)
        new == old && continue
        u = Int(VP8_COEFF_UPDATE_PROBS[i])
        keep = n0 * vp8_bit_cost(old, 0) + n1 * vp8_bit_cost(old, 1) + vp8_bit_cost(u, 0)
        change = n0 * vp8_bit_cost(new, 0) + n1 * vp8_bit_cost(new, 1) + vp8_bit_cost(u, 1) + 8 * 256
        change < keep && (probs[i] = UInt8(new); upd[i] = true)
    end
    probs, upd
end

# --- analysis: the segments -------------------------------------------------------------------------------------------

"libwebp's compression factor for a quality (0-100): the cube root of a value linear in it (the quantizer is 127 × (1 - c))."
function vp8_compression(quality::Real)
    c = clamp(quality, 0, 100) / 100
    lin = c < 0.75 ? c * (2 / 3) : 2c - 1
    cbrt(lin)
end
"The quantizer index for a quality (0-100), as libwebp's curve: 127 × (1 - c^⅓), c linear in the quality."
vp8_quality_to_q(quality::Real) = clamp(round(Int, 127 * (1 - vp8_compression(quality))), 0, 127)

"""
Each macroblock's segment (0-3) and each segment's quantizer: the macroblocks clustered (k-means) by how busy their luma
is (the sum of its 4×4 blocks' AC coefficients), and the quantizer moved from the quality's by libwebp's spatial noise
shaping curve with strength `sns` (0-100): c^(1 - amp × alpha), alpha from -127 (busiest) to 127 (flattest).
"""
function vp8_segments(Ysrc::Vector{UInt8}, ys::Int, mb_w::Int, mb_h::Int, quality::Real, sns::Real)
    nmb = mb_w * mb_h
    cbase = vp8_compression(quality)
    q0 = clamp(round(Int, 127 * (1 - cbase)), 0, 127)
    (nmb < 4 || sns <= 0) && return zeros(Int, nmb), [q0]
    act = zeros(Float64, nmb)
    d = zeros(Int, 16); t = zeros(Int, 16)
    for mb_y in 0:(mb_h - 1), mb_x in 0:(mb_w - 1)
        s = 0
        for n in 0:15
            bx = 16mb_x + (n & 3) * 4; by = 16mb_y + (n >> 2) * 4
            for j in 0:3, i in 0:3
                d[4j+i+1] = Int(Ysrc[(by + j) * ys + bx + i + 1]) - 128
            end
            vp8_fdct!(t, 0, d)
            for k in 2:16
                s += abs(t[k])
            end
        end
        act[mb_y * mb_w + mb_x + 1] = log1p(s / 16)
    end
    lo, hi = extrema(act)
    hi - lo < 1e-9 && return zeros(Int, nmb), [q0]
    centers = [lo + (hi - lo) * (2k + 1) / 8 for k in 0:3]
    seg = zeros(Int, nmb)
    for _ in 1:8
        sums = zeros(4); counts = zeros(Int, 4)
        for m in 1:nmb
            k = argmin(abs.(act[m] .- centers))
            seg[m] = k - 1
            sums[k] += act[m]; counts[k] += 1
        end
        for k in 1:4
            counts[k] > 0 && (centers[k] = sums[k] / counts[k])
        end
    end
    used = sort!(unique(seg))
    remap = Dict(s => i - 1 for (i, s) in enumerate(used))
    seg .= getindex.(Ref(remap), seg)
    cs = centers[used .+ 1]
    length(cs) == 1 && return seg, [q0]
    mn, mx = extrema(cs); mid = (mn + mx) / 2
    amp = 0.9 * sns / 100 / 128
    qs = [clamp(round(Int, 127 * (1 - cbase^(1 - amp * 255 * (mid - c) / (mx - mn)))), 0, 127) for c in cs]
    seg, qs
end

# --- the encoder ----------------------------------------------------------------------------------------------------

"""
    save_as_webp_lossy(img; quality=80, alpha_quality=100, exact=false, method=4) -> Vector{UInt8}

A lossy WebP: VP8 for the colours, and for an image with transparency an ALPH chunk in an extended file: lossless,
or with `alpha_quality` under 100 its levels reduced first (libwebp's and Pillow's `alpha_quality`). Unless `exact`,
the colour under fully transparent pixels isn't kept (libwebp's and Pillow's default: see vp8_rgb_to_yuv420).
"""
function save_as_webp_lossy(r::Raster; quality::Real = 80, alpha_quality::Integer = 100, exact::Bool = false, method::Integer = 4)
    (r.width <= 16383 && r.height <= 16383) || throw(ArgumentError("lossy WebP images are at most 16383×16383"))
    alpha = has_alpha(r) && any(i -> r.data[i] != 0xff, r.channels:r.channels:length(r.data))
    vp8 = encode_vp8(convert_channels(r, alpha ? 4 : 3), quality; exact, method)
    io = IOBuffer()
    chunk(tag, data) = (write(io, tag, htol(UInt32(length(data))), data); isodd(length(data)) && write(io, 0x00))
    if alpha
        chunk(b"VP8X", vp8x_payload(r.width, r.height; alpha = true))
        chunk(b"ALPH", webp_alph_payload(r; quality = alpha_quality))
    end
    chunk(b"VP8 ", vp8)
    body = take!(io)
    vcat(b"RIFF", reinterpret(UInt8, [htol(UInt32(4 + length(body)))]), b"WEBP", body)
end

"""
An ALPH chunk's payload for the image's alpha: as a VP8L image's green, after whichever of WebP's prediction filters
(none, horizontal, vertical, gradient) comes out smallest, as libwebp's best alpha filtering. With `quality` under 100
the alpha's levels are first reduced to `2 + quality ÷ 5` (up to 70) or `16 + 8 (quality - 70)`, as libwebp's
alpha_quality (the preprocessing flag set), unless the exact alpha comes out no bigger (a smooth one can: its levels
reduced, it filters less well).
"""
function webp_alph_payload(r::Raster; quality::Integer = 100)
    W, H = r.width, r.height
    a = r.data[r.channels:r.channels:end]
    if quality < 100
        levels = quality <= 70 ? 2 + max(quality, 0) ÷ 5 : 16 + (quality - 70) * 8
        q = webp_quantize_levels(a, levels)
        if q !== a
            exact = webp_alph_coded(a, W, H, 0)
            reduced = webp_alph_coded(q, W, H, 1)
            return length(reduced) < length(exact) ? reduced : exact
        end
    end
    webp_alph_coded(a, W, H, 0)
end
function webp_alph_coded(a::Vector{UInt8}, W::Int, H::Int, pre::Int)
    best = UInt8[]; best_f = 0
    for f in 0:3
        res = f == 0 ? a : webp_alpha_filter(a, W, H, f)
        b = vp8le_encode([0xff000000 | (UInt32(v) << 8) for v in res], W, H; header = false)
        (isempty(best) || length(b) < length(best)) && (best = b; best_f = f)
    end
    vcat(UInt8[(pre << 4) | (best_f << 2) | 0x01], best)  # (VP8L-compressed)
end

"An alpha plane's residuals after WebP's prediction filter `f` (1 horizontal, 2 vertical, 3 gradient), as decode_alph undoes it."
function webp_alpha_filter(a::Vector{UInt8}, W::Int, H::Int, f::Int)
    out = similar(a)
    @inbounds for y in 0:(H - 1), x in 0:(W - 1)
        i = y * W + x + 1
        pred = if y == 0
            x == 0 ? 0 : Int(a[i-1])
        elseif x == 0
            Int(a[i-W])
        elseif f == 1
            Int(a[i-1])
        elseif f == 2
            Int(a[i-W])
        else
            clamp(Int(a[i-1]) + Int(a[i-W]) - Int(a[i-W-1]), 0, 255)
        end
        out[i] = UInt8((Int(a[i]) - pred) & 0xff)
    end
    out
end

"""
The values reduced to at most `levels` of them, as libwebp's QuantizeLevels: the lowest and highest kept, the levels
between them moved to the mean of the values nearest each (a few rounds), each value then the nearest level. The same
vector when it has no more than `levels` values already.
"""
function webp_quantize_levels(a::Vector{UInt8}, levels::Int)
    hist = zeros(Int, 256)
    for v in a
        hist[v+1] += 1
    end
    count(>(0), hist) <= levels && return a
    lo = findfirst(>(0), hist) - 1; hi = findlast(>(0), hist) - 1
    centres = [lo + (hi - lo) * k / (levels - 1) for k in 0:(levels - 1)]
    nearest(v) = (k = searchsortedfirst(centres, v); k > levels ? levels : k == 1 ? 1 : (v - centres[k-1] <= centres[k] - v ? k - 1 : k))
    sums = zeros(levels); counts = zeros(Int, levels)
    for _ in 1:6
        fill!(sums, 0.0); fill!(counts, 0)
        for v in lo:hi
            hist[v+1] == 0 && continue
            k = nearest(v)
            sums[k] += v * hist[v+1]; counts[k] += hist[v+1]
        end
        for k in 2:(levels - 1)
            counts[k] > 0 && (centres[k] = sums[k] / counts[k])
        end
        sort!(centres)
    end
    map = [UInt8(clamp(round(Int, centres[nearest(v)]), 0, 255)) for v in 0:255]
    UInt8[map[v+1] for v in a]
end

"Work buffers for the loop filter's search: the filtered planes, and summed-area tables for the SSIM."
struct VP8SSIMBuffers
    Y::Vector{UInt8}; U::Vector{UInt8}; V::Vector{UInt8}
    S::Array{Int,3}
end

"""
The reconstruction filtered with each segment's level as the decoder filters it (the normal filter with the given
sharpness, macroblock by macroblock), into `b.Y`, `b.U` and `b.V`.
"""
function vp8_filtered!(b::VP8SSIMBuffers, RY::Vector{UInt8}, RU::Vector{UInt8}, RV::Vector{UInt8}, levels::Vector{Int},
                       sharpness::Int, seg::Vector{Int}, i4::BitVector, skips::BitVector, mb_w::Int, mb_h::Int)
    ys = 16mb_w; cs = 8mb_w
    Y = copyto!(b.Y, RY); U = copyto!(b.U, RU); V = copyto!(b.V, RV)
    for mb_y in 0:(mb_h - 1), mb_x in 0:(mb_w - 1)
        m = mb_y * mb_w + mb_x + 1
        lv = levels[seg[m]+1]
        lv == 0 && continue
        il = lv
        if sharpness > 0                                   # (as the decoder's interior limit)
            il >>= sharpness > 4 ? 2 : 1
            il > 9 - sharpness && (il = 9 - sharpness)
        end
        il = max(il, 1); limit = 2lv + il; hevt = lv >= 40 ? 2 : lv >= 15 ? 1 : 0
        inner = i4[m] || !skips[m]
        yo = 16mb_y * ys + 16mb_x + 1; uo = 8mb_y * cs + 8mb_x + 1
        if mb_x > 0
            filter_loop!(Y, yo, 1, ys, 16, limit + 4, il, hevt, true)
            filter_loop!(U, uo, 1, cs, 8, limit + 4, il, hevt, true)
            filter_loop!(V, uo, 1, cs, 8, limit + 4, il, hevt, true)
        end
        if inner
            for k in 1:3; filter_loop!(Y, yo + 4k, 1, ys, 16, limit, il, hevt, false); end
            filter_loop!(U, uo + 4, 1, cs, 8, limit, il, hevt, false)
            filter_loop!(V, uo + 4, 1, cs, 8, limit, il, hevt, false)
        end
        if mb_y > 0
            filter_loop!(Y, yo, ys, 1, 16, limit + 4, il, hevt, true)
            filter_loop!(U, uo, cs, 1, 8, limit + 4, il, hevt, true)
            filter_loop!(V, uo, cs, 1, 8, limit + 4, il, hevt, true)
        end
        if inner
            for k in 1:3; filter_loop!(Y, yo + 4k * ys, ys, 1, 16, limit, il, hevt, false); end
            filter_loop!(U, uo + 4cs, cs, 1, 8, limit, il, hevt, false)
            filter_loop!(V, uo + 4cs, cs, 1, 8, limit, il, hevt, false)
        end
    end
    Y, U, V
end

"""
The SSIM between two planes (w×h, stride `st`) at each pixel (every `step`th one, each way), over the 7×7 window around
it (clipped at the edges, as libwebp's VP8SSIMGetClipped), added into `out` by the segment of the macroblock it's in
(`mbsize` pixels square). `S` holds the summed-area tables (of a, b, a², b² and ab).
"""
function vp8_plane_ssim!(out::Vector{Float64}, S::Array{Int,3}, a::Vector{UInt8}, b::Vector{UInt8}, st::Int, w::Int, h::Int,
                         seg::Vector{Int}, mb_w::Int, mbsize::Int, weight::Float64, step::Int)
    @inbounds for x in 1:(w + 1), k in 1:5; S[k, x, 1] = 0; end
    @inbounds for y in 1:h
        for k in 1:5; S[k, 1, y+1] = 0; end
        r1 = 0; r2 = 0; r3 = 0; r4 = 0; r5 = 0
        for x in 1:w
            p = Int(a[(y - 1) * st + x]); q = Int(b[(y - 1) * st + x])
            r1 += p; r2 += q; r3 += p * p; r4 += q * q; r5 += p * q
            S[1, x+1, y+1] = S[1, x+1, y] + r1; S[2, x+1, y+1] = S[2, x+1, y] + r2; S[3, x+1, y+1] = S[3, x+1, y] + r3
            S[4, x+1, y+1] = S[4, x+1, y] + r4; S[5, x+1, y+1] = S[5, x+1, y] + r5
        end
    end
    c1 = 6.5025; c2 = 58.5225                              # ((0.01 × 255)², (0.03 × 255)²)
    @inbounds for y in (step >> 1):step:(h - 1)
        y0 = max(0, y - 3); y1 = min(h, y + 4)
        for x in (step >> 1):step:(w - 1)
            x0 = max(0, x - 3); x1 = min(w, x + 4)
            n = (x1 - x0) * (y1 - y0)
            box(k) = S[k, x1+1, y1+1] - S[k, x0+1, y1+1] - S[k, x1+1, y0+1] + S[k, x0+1, y0+1]
            sa = box(1); sb = box(2)
            ma = sa / n; mb = sb / n
            va = box(3) / n - ma^2; vb = box(4) / n - mb^2; cov = box(5) / n - ma * mb
            v = ((2ma * mb + c1) * (2cov + c2)) / ((ma^2 + mb^2 + c1) * (va + vb + c2))
            out[seg[(y ÷ mbsize) * mb_w + x ÷ mbsize + 1] + 1] += weight * v
        end
    end
    out
end

"""
Each segment's summed SSIM against the source, within the picture (every `step`th pixel each way): the luma's, and
half the chroma planes'.
"""
function vp8_segment_ssim(S::Array{Int,3}, Y::Vector{UInt8}, U::Vector{UInt8}, V::Vector{UInt8}, Ysrc::Vector{UInt8},
                          Usrc::Vector{UInt8}, Vsrc::Vector{UInt8}, seg::Vector{Int}, nseg::Int, mb_w::Int, W::Int, H::Int, step::Int)
    out = zeros(nseg)
    vp8_plane_ssim!(out, S, Y, Ysrc, 16mb_w, W, H, seg, mb_w, 16, 1.0, step)
    vp8_plane_ssim!(out, S, U, Usrc, 8mb_w, cld(W, 2), cld(H, 2), seg, mb_w, 8, 0.5, step)
    vp8_plane_ssim!(out, S, V, Vsrc, 8mb_w, cld(W, 2), cld(H, 2), seg, mb_w, 8, 0.5, step)
    out
end

"A VP8X chunk's payload: the flags (alpha, animation) and the canvas size."
function vp8x_payload(w::Integer, h::Integer; alpha::Bool = false, animation::Bool = false)
    w1 = w - 1; h1 = h - 1
    UInt8[(alpha ? 0x10 : 0x00) | (animation ? 0x02 : 0x00), 0, 0, 0,
          w1 & 0xff, (w1 >> 8) & 0xff, (w1 >> 16) & 0xff, h1 & 0xff, (h1 >> 8) & 0xff, (h1 >> 16) & 0xff]
end

# libwebp's chroma averaging in gamma-compressed light (gamma 0.8, 12-bit linear values), so a subsampled edge between
# dark and light keeps its brightness
const VP8_GAMMA_TO_LINEAR = [floor(Int, (v / 255)^0.8 * 4095 + 0.5) for v in 0:255]
const VP8_LINEAR_TO_GAMMA = [floor(Int, 255 * (v * 128 / 4095)^(1 / 0.8) + 0.5) for v in 0:32]
# (a sum of four linear values back to four times the gamma value, interpolated as libwebp's LinearToGamma)
@inline function vp8_linear_to_gamma(v::Int)
    pos = v >> 9; x = v & 511
    (VP8_LINEAR_TO_GAMMA[pos+2] * x + VP8_LINEAR_TO_GAMMA[pos+1] * (512 - x) + 64) >> 7
end

"""
RGB(A) to YUV 4:2:0 as libwebp's WebPPictureARGBToYUVA: each 2×2 block's chroma from its colours averaged in gamma-
compressed light, weighted by their alpha where it's partly transparent; then, unless `exact`, the colour under fully
transparent pixels made cheap as libwebp's WebPCleanupTransparentArea (its default, and Pillow's): an 8×8 block that's
wholly transparent flattened to one colour (the first of a run of them), the transparent pixels of a partly
transparent block given the mean luma of the rest. The planes are filled out to whole macroblocks by repeating their
last row and column.
"""
function vp8_rgb_to_yuv420(img::Raster, mb_w::Int, mb_h::Int; exact::Bool = true)
    W, H = img.width, img.height
    nc = img.channels
    ys = 16mb_w; cs = 8mb_w
    d = img.data
    Ysrc = Vector{UInt8}(undef, ys * 16mb_h); Usrc = Vector{UInt8}(undef, cs * 8mb_h); Vsrc = similar(Usrc)
    @inbounds for y in 0:(H - 1), x in 0:(W - 1)
        o = nc * (y * W + x)
        Ysrc[y * ys + x + 1] = UInt8((16839Int(d[o+1]) + 33059Int(d[o+2]) + 6420Int(d[o+3]) + (1 << 15) + (16 << 16)) >> 16)
    end
    g2l = VP8_GAMMA_TO_LINEAR
    cw = cld(W, 2); ch = cld(H, 2)
    @inbounds for y in 0:(ch - 1), x in 0:(cw - 1)
        R = 0; G = 0; B = 0; A = 0; RA = 0; GA = 0; BA = 0
        for (dx, dy) in ((0, 0), (1, 0), (0, 1), (1, 1))
            o = nc * (min(2y + dy, H - 1) * W + min(2x + dx, W - 1))
            lr = g2l[d[o+1]+1]; lg = g2l[d[o+2]+1]; lb = g2l[d[o+3]+1]
            R += lr; G += lg; B += lb
            if nc == 4
                a = Int(d[o+4])
                A += a; RA += a * lr; GA += a * lg; BA += a * lb
            end
        end
        if nc == 4 && A != 0 && A != 4 * 255
            inv = (1 << 19) ÷ A                            # (libwebp's kInvAlpha)
            R = (RA * inv) >> 17; G = (GA * inv) >> 17; B = (BA * inv) >> 17
        end
        r = vp8_linear_to_gamma(R); g = vp8_linear_to_gamma(G); b = vp8_linear_to_gamma(B)
        Usrc[y * cs + x + 1] = UInt8(clamp((-9719r - 19081g + 28800b + (1 << 17) + (128 << 18)) >> 18, 0, 255))
        Vsrc[y * cs + x + 1] = UInt8(clamp((28800r - 24116g - 4684b + (1 << 17) + (128 << 18)) >> 18, 0, 255))
    end
    (nc == 4 && !exact) && vp8_cleanup_transparent!(Ysrc, Usrc, Vsrc, ys, cs, d, W, H)
    @inbounds for y in 0:(16mb_h - 1), x in 0:(ys - 1)        # (filled out past the picture)
        (y < H && x < W) && continue
        Ysrc[y * ys + x + 1] = Ysrc[min(y, H - 1) * ys + min(x, W - 1) + 1]
    end
    @inbounds for y in 0:(8mb_h - 1), x in 0:(cs - 1)
        (y < ch && x < cw) && continue
        i = min(y, ch - 1) * cs + min(x, cw - 1) + 1
        Usrc[y * cs + x + 1] = Usrc[i]; Vsrc[y * cs + x + 1] = Vsrc[i]
    end
    Ysrc, Usrc, Vsrc
end

# libwebp's SmoothenBlock: the luma of the block's transparent pixels set to the mean of the others'; whether the
# whole block is transparent
function vp8_smoothen_block!(Y::Vector{UInt8}, ys::Int, d::Vector{UInt8}, W::Int, x0::Int, y0::Int, w::Int, h::Int)
    s = 0; n = 0
    @inbounds for y in y0:(y0 + h - 1), x in x0:(x0 + w - 1)
        d[4(y * W + x)+4] != 0 && (n += 1; s += Y[y * ys + x + 1])
    end
    if 0 < n < w * h
        avg = UInt8(s ÷ n)
        @inbounds for y in y0:(y0 + h - 1), x in x0:(x0 + w - 1)
            d[4(y * W + x)+4] == 0 && (Y[y * ys + x + 1] = avg)
        end
    end
    n == 0
end

"libwebp's WebPCleanupTransparentArea on the YUV planes (see vp8_rgb_to_yuv420), with the RGBA data's alpha."
function vp8_cleanup_transparent!(Y::Vector{UInt8}, U::Vector{UInt8}, V::Vector{UInt8}, ys::Int, cs::Int, d::Vector{UInt8},
                                  W::Int, H::Int)
    y = 0
    while y + 8 <= H
        reset = true; vy = 0x00; vu = 0x00; vv = 0x00
        x = 0
        while x + 8 <= W
            if vp8_smoothen_block!(Y, ys, d, W, x, y, 8, 8)
                if reset
                    vy = Y[y * ys + x + 1]; vu = U[(y >> 1) * cs + (x >> 1) + 1]; vv = V[(y >> 1) * cs + (x >> 1) + 1]
                    reset = false
                end
                @inbounds for j in 0:7, i in 0:7
                    Y[(y + j) * ys + x + i + 1] = vy
                end
                @inbounds for j in 0:3, i in 0:3
                    U[((y >> 1) + j) * cs + (x >> 1) + i + 1] = vu; V[((y >> 1) + j) * cs + (x >> 1) + i + 1] = vv
                end
            else
                reset = true
            end
            x += 8
        end
        x < W && vp8_smoothen_block!(Y, ys, d, W, x, y, W - x, 8)
        y += 8
    end
    if y < H
        x = 0
        while x + 8 <= W
            vp8_smoothen_block!(Y, ys, d, W, x, y, 8, H - y)
            x += 8
        end
        x < W && vp8_smoothen_block!(Y, ys, d, W, x, y, W - x, H - y)
    end
end

"""
A macroblock's work buffer borders from the reconstruction, as the decoder sets them: the column to the left (129 at
the picture's edge), the row above (127 on the first row) and, for luma, the top-right four samples (the next
macroblock's, the last one repeated at the right edge) also beside rows 3, 7 and 11 for the 4×4 blocks on the right.
"""
function vp8_enc_border!(buf::Vector{UInt8}, o::Int, st::Int, size::Int, plane::Vector{UInt8}, pst::Int, mb_x::Int, mb_y::Int, mb_w::Int)
    for j in 0:(size - 1)
        buf[o + j * st - 1] = mb_x == 0 ? 0x81 : plane[(size * mb_y + j) * pst + size * mb_x]
    end
    luma = size == 16
    if mb_y == 0
        for i in -1:(luma ? 19 : size - 1); buf[o - st + i] = 0x7f; end
    else
        buf[o - st - 1] = mb_x == 0 ? 0x81 : plane[(size * mb_y - 1) * pst + size * mb_x]
        for i in 0:(size - 1); buf[o - st + i] = plane[(size * mb_y - 1) * pst + size * mb_x + i + 1]; end
        if luma
            for i in 16:19
                buf[o - st + i] = mb_x >= mb_w - 1 ? plane[(16mb_y - 1) * pst + 16mb_x + 16] : plane[(16mb_y - 1) * pst + 16mb_x + i + 1]
            end
        end
    end
    if luma
        for r in (3, 7, 11), i in 16:19
            buf[o + r * st + i] = buf[o - st + i]
        end
    end
end

"The squared error between an n×n block of `buf` (at `bo`, stride `bst`) and the source plane's (at `so`, stride `sst`)."
function vp8_sse_block(buf::Vector{UInt8}, bo::Int, bst::Int, src::Vector{UInt8}, so::Int, sst::Int, n::Int)
    s = 0
    @inbounds for j in 0:(n - 1), i in 0:(n - 1)
        dd = Int(buf[bo + j * bst + i]) - Int(src[so + j * sst + i])
        s += dd * dd
    end
    s
end

"""
What coding level `v` (its magnitude; the sign bit included) costs at a position whose probabilities start at
`o + 1` (vp8_prob_index), in 1/256ths of a bit, without the end-of-block bit before it (as vp8_put_coeffs! codes it).
"""
@inline function vp8_token_cost(probs::Vector{UInt8}, o::Int, v::Int)
    @inbounds begin
        v == 0 && return vp8_bit_cost(probs[o+2], 0)
        c = vp8_bit_cost(probs[o+2], 1) + 256
        v == 1 && return c + vp8_bit_cost(probs[o+3], 0)
        c += vp8_bit_cost(probs[o+3], 1)
        if v <= 4
            c += vp8_bit_cost(probs[o+4], 0)
            return v == 2 ? c + vp8_bit_cost(probs[o+5], 0) : c + vp8_bit_cost(probs[o+5], 1) + vp8_bit_cost(probs[o+6], v - 3)
        end
        c += vp8_bit_cost(probs[o+4], 1)
        if v <= 10
            c += vp8_bit_cost(probs[o+7], 0)
            v <= 6 && return c + vp8_bit_cost(probs[o+8], 0) + vp8_bit_cost(159, v - 5)
            return c + vp8_bit_cost(probs[o+8], 1) + vp8_bit_cost(165, ((v - 7) >> 1) & 1) + vp8_bit_cost(145, (v - 7) & 1)
        end
        c += vp8_bit_cost(probs[o+7], 1)
        cat = v < 19 ? 0 : v < 35 ? 1 : v < 67 ? 2 : 3
        c += vp8_bit_cost(probs[o+9], cat >> 1) + vp8_bit_cost(probs[o+10+(cat>>1)], cat & 1)
        extra = v - (3 + (8 << cat))
        tab = VP8_CAT_PROBS[cat+1]
        nb = length(tab)
        for k in 1:nb
            c += vp8_bit_cost(tab[k], (extra >> (nb - k)) & 1)
        end
        c
    end
end

# --- rate: each level's cost, from the probabilities (libwebp's level costs) -----------------------------------------

"""
What each level (0-67) costs at each probability position, in 1/256ths of a bit: `lc[v + 1, p]` for the position
p = (type × 8 + band) × 3 + ctx + 1 (ctx: the level before it, 0, 1 or 2 and more), the "not yet the end of the
block" bit before it included when the level before wasn't 0, as libwebp's VP8CalculateLevelCosts. (Larger levels:
vp8_level_cost.)
"""
function vp8_level_costs!(lc::Matrix{Int32}, probs::Vector{UInt8})
    @inbounds for p in 1:96
        o = 11(p - 1)
        c0 = (p - 1) % 3 > 0 ? vp8_bit_cost(probs[o+1], 1) : 0
        for v in 0:67
            lc[v+1, p] = Int32(vp8_token_cost(probs, o, v) + c0)
        end
    end
    lc
end
@inline function vp8_level_cost(lc::Matrix{Int32}, probs::Vector{UInt8}, p::Int, v::Int)
    @inbounds v <= 67 && return Int(lc[v+1, p])
    o = 11(p - 1)
    @inbounds vp8_token_cost(probs, o, v) + ((p - 1) % 3 > 0 ? vp8_bit_cost(probs[o+1], 1) : 0)
end
# the column of the level costs for type t, coefficient n (zigzag order) and context ctx
@inline vp8_lc_col(t::Int, n::Int, ctx::Int) = @inbounds (t * 8 + VP8_BANDS[n+1]) * 3 + ctx + 1

"""
What a block's levels (`lv[lo+1:lo+16]`, zigzag order, from index `first`) cost after the neighbours' context `ctx0`,
in 1/256ths of a bit, as vp8_put_coeffs! would code them (libwebp's VP8GetResidualCost).
"""
function vp8_residual_cost(lc::Matrix{Int32}, probs::Vector{UInt8}, t::Int, ctx0::Int, lv::Vector{Int}, lo::Int, first::Int)
    last = first - 1
    @inbounds for n in 15:-1:first
        lv[lo+n+1] != 0 && (last = n; break)
    end
    @inbounds p0 = probs[vp8_prob_index(t, VP8_BANDS[first+1], ctx0)+1]
    last < first && return vp8_bit_cost(p0, 0)
    cost = ctx0 == 0 ? vp8_bit_cost(p0, 1) : 0
    ctx = ctx0
    @inbounds for n in first:last
        v = abs(lv[lo+n+1])
        cost += vp8_level_cost(lc, probs, vp8_lc_col(t, n, ctx), v)
        ctx = min(v, 2)
    end
    @inbounds last < 15 && (cost += vp8_bit_cost(probs[vp8_prob_index(t, VP8_BANDS[last+2], ctx)+1], 0))
    cost
end

# --- the encoder's state ----------------------------------------------------------------------------------------------

"The picture, the choices made for each macroblock so far, the probabilities and costs, and the work buffers."
mutable struct VP8EncState
    W::Int; H::Int; mb_w::Int; mb_h::Int; ys::Int; cs::Int
    Ysrc::Vector{UInt8}; Usrc::Vector{UInt8}; Vsrc::Vector{UInt8}
    RY::Vector{UInt8}; RU::Vector{UInt8}; RV::Vector{UInt8}          # (the reconstruction, unfiltered)
    seg::Vector{Int}; quant::Vector{NTuple{6,Int}}
    method::Int; lambda::Float64; trellis_all::Bool; trellis_final::Bool; acbias::Int; tscale::Float64
    i4::BitVector; ymodes::Vector{Int}; uvmodes::Vector{Int}; skips::BitVector; imodes::Matrix{Int}
    levels::Matrix{Int}                                             # (per macroblock: Y2, 16 Y, 4 U, 4 V, zigzag order)
    probs::Vector{UInt8}; lc::Matrix{Int32}; stats::VP8TokenStats
    nz_top::Matrix{Int}; nz_left::Vector{Int}; tnz::Vector{Int}; lnz::Vector{Int}
    intra_t::Vector{Int}; intra_l::Vector{Int}
    yb::Vector{UInt8}; cb::Vector{UInt8}
    coeffs::Vector{Int}; dq::Vector{Int}; best_dq::Vector{Int}; diff::Vector{Int}; dcs::Vector{Int}; y2::Vector{Int}
    y2deq::Vector{Int}; blk4::Vector{Int}; lv4::Vector{Int}; best_lv4::Vector{Int}; dq4::Vector{Int}; best_dq4::Vector{Int}
    cand::Vector{Int}; modes4::Vector{Int}; bt::Vector{Int}; bl::Vector{Int}
    tscore::Matrix{Float64}; tlev::Matrix{Int}; tprv::Matrix{Int}       # (the trellis's nodes)
end

function VP8EncState(W, H, mb_w, mb_h, Ysrc, Usrc, Vsrc, seg, quant, method, lambda, trellis_all, trellis_final, acbias, tscale)
    ys = 16mb_w; cs = 8mb_w; nmb = mb_w * mb_h
    probs = copy(VP8_DEFAULT_COEFF_PROBS)
    VP8EncState(W, H, mb_w, mb_h, ys, cs, Ysrc, Usrc, Vsrc,
                zeros(UInt8, ys * 16mb_h), zeros(UInt8, cs * 8mb_h), zeros(UInt8, cs * 8mb_h), seg, quant,
                method, Float64(lambda), trellis_all, trellis_final, acbias, Float64(tscale),
                falses(nmb), zeros(Int, nmb), zeros(Int, nmb), falses(nmb), zeros(Int, 16, nmb), zeros(Int, 16 * 25, nmb),
                probs, vp8_level_costs!(zeros(Int32, 68, 96), probs), VP8TokenStats(),
                zeros(Int, mb_w, 9), zeros(Int, 9), zeros(Int, 9), zeros(Int, 9), fill(B_DC_PRED, 4mb_w), fill(B_DC_PRED, 4),
                zeros(UInt8, 22 * 17), zeros(UInt8, 10 * 9),
                zeros(Int, 384), zeros(Int, 384), zeros(Int, 384), zeros(Int, 16), zeros(Int, 16), zeros(Int, 16),
                zeros(Int, 16), zeros(Int, 16), zeros(Int, 16), zeros(Int, 16), zeros(Int, 16), zeros(Int, 16),
                zeros(Int, 16 * 25), zeros(Int, 16), zeros(Int, 4), zeros(Int, 4),
                fill(Inf, 2, 16), zeros(Int, 2, 16), zeros(Int, 2, 16))
end

"Start the macroblocks again from the top (the reconstruction and the contexts; the probabilities are kept)."
function vp8_restart!(s::VP8EncState)
    fill!(s.nz_top, 0); fill!(s.intra_t, B_DC_PRED)
    fill!(s.i4, false); fill!(s.skips, false)
end

"Use the probabilities the token counts so far call for (the defaults where an update wouldn't pay), and their costs."
function vp8_refresh_probs!(s::VP8EncState)
    s.probs, _ = vp8_update_probs(s.stats)
    vp8_level_costs!(s.lc, s.probs)
end

# --- quantization -----------------------------------------------------------------------------------------------------

"""
Trellis quantization, as libwebp's TrellisQuantizeBlock: each coefficient's level (zigzag order, from `first`) is its
magnitude rounded down or to nearest, and where the block ends, whichever path costs least in distortion × 256 +
λ × bits, the bits counted with the level costs and each position's context (from the level before it), the
distortion estimated from the coefficients (a quarter of their squared error). Fills `lv[lo+1:lo+16]` (signed levels).
"""
function vp8_trellis!(s::VP8EncState, lv::Vector{Int}, lo::Int, c::Vector{Int}, co::Int, qdc::Int, qac::Int, first::Int,
                      t::Int, ctx0::Int, λ::Float64)
    lc = s.lc; probs = s.probs
    score = s.tscore; lev = s.tlev; prv = s.tprv
    @inbounds for k in first:15; lv[lo+k+1] = 0; end
    thresh = qac * qac ÷ 4
    last = first - 1
    @inbounds for n in 15:-1:first
        cv = c[co+VP8_ZIGZAG[n+1]+1]
        cv * cv > thresh && (last = n; break)
    end
    last < 15 && (last += 1)
    @inbounds p0 = probs[vp8_prob_index(t, VP8_BANDS[first+1], ctx0)+1]
    best = λ * vp8_bit_cost(p0, 0)                         # (nothing coded: the end of the block straight away)
    best_n = -1; best_m = 0
    start = ctx0 == 0 ? λ * vp8_bit_cost(p0, 1) : 0.0
    @inbounds for n in first:last
        z = VP8_ZIGZAG[n+1]
        q = n == 0 ? qdc : qac
        a = abs(c[co+z+1])
        l0 = min(a ÷ q, 2047); lr = min((a + (q >> 1)) ÷ q, 2047)
        for m in 0:1
            level = l0 + m
            if m == 1 && level > lr
                score[2, n+1] = Inf
                continue
            end
            ne = a - level * q
            base = 64.0 * (ne * ne - a * a)                # (256 × the distortion: a quarter of the squared error)
            bs = Inf; bp = 0
            for pm in 0:1
                if n == first
                    pm == 1 && continue
                    pctx = ctx0; ps = start
                else
                    ps = score[pm+1, n]
                    ps == Inf && continue
                    pctx = min(lev[pm+1, n], 2)
                end
                sc = ps + λ * vp8_level_cost(lc, probs, vp8_lc_col(t, n, pctx), level)
                sc < bs && (bs = sc; bp = pm)
            end
            bs += base
            score[m+1, n+1] = bs; lev[m+1, n+1] = level; prv[m+1, n+1] = bp
            if level != 0
                eob = n < 15 ? λ * vp8_bit_cost(probs[vp8_prob_index(t, VP8_BANDS[n+2], min(level, 2))+1], 0) : 0.0
                bs + eob < best && (best = bs + eob; best_n = n; best_m = m)
            end
        end
    end
    n = best_n; m = best_m
    @inbounds while n >= first
        z = VP8_ZIGZAG[n+1]
        lv[lo+n+1] = c[co+z+1] < 0 ? -lev[m+1, n+1] : lev[m+1, n+1]
        m = prv[m+1, n+1]
        n -= 1
    end
    lv
end

"""
Quantize a block's coefficients (`c[co+1:co+16]`, raster order) into levels (`lv[lo+1:lo+16]`, zigzag) from index
`first`: by trellis quantization when `trellis`, else rounded (a dead zone for the AC), then, with `λ > 0`, its last
levels of ±1 dropped while that lowers distortion × 256 + λ × bits (the distortion estimated from the coefficients: a
quarter of their squared error, the transform's gain). The dequantized values go to `dq[co+1:co+16]`; returns whether
any level isn't 0.
"""
function vp8_quant_block!(s::VP8EncState, lv::Vector{Int}, lo::Int, dq::Vector{Int}, c::Vector{Int}, co::Int, qdc::Int,
                          qac::Int, first::Int, t::Int, ctx::Int, λ::Float64, trellis::Bool)
    if trellis && λ > 0
        vp8_trellis!(s, lv, lo, c, co, qdc, qac, first, t, ctx, λ * s.tscale)
    else
        @inbounds for k in first:15
            lv[lo+k+1] = vp8_quantize(c[co+VP8_ZIGZAG[k+1]+1], k == 0 ? qdc : qac, k == 0, s.acbias)
        end
        if λ > 0
            r = -1
            k = 15
            @inbounds while k >= first
                l = lv[lo+k+1]
                if l == 0
                    k -= 1
                    continue
                end
                abs(l) == 1 || break
                r < 0 && (r = vp8_residual_cost(s.lc, s.probs, t, ctx, lv, lo, first))
                q = k == 0 ? qdc : qac; cv = c[co+VP8_ZIGZAG[k+1]+1]
                dd = (cv^2 - (cv - l * q)^2) / 4                     # (the distortion it adds)
                lv[lo+k+1] = 0
                r2 = vp8_residual_cost(s.lc, s.probs, t, ctx, lv, lo, first)
                if 256 * dd + λ * (r2 - r) < 0
                    r = r2
                    k -= 1
                else
                    lv[lo+k+1] = l
                    break
                end
            end
        end
    end
    nz = false
    @inbounds for k in first:15
        l = lv[lo+k+1]
        dq[co+VP8_ZIGZAG[k+1]+1] = l * (k == 0 ? qdc : qac)
        l != 0 && (nz = true)
    end
    nz
end

# --- coding a macroblock ----------------------------------------------------------------------------------------------

"The 4×4 differences between the source (at `so`, stride `sst`) and the prediction in `buf` (at `bo`, stride `bst`)."
@inline function vp8_block_diff!(diff::Vector{Int}, src::Vector{UInt8}, so::Int, sst::Int, buf::Vector{UInt8}, bo::Int, bst::Int)
    @inbounds for j in 0:3, i in 0:3
        diff[4j+i+1] = Int(src[so + j * sst + i]) - Int(buf[bo + j * bst + i])
    end
end

"""
The 16×16 luma prediction `mode` coded into the work buffer (predicted, transformed, quantized, reconstructed): its
levels to `s.cand[1:272]`, the dequantized coefficients to `s.dq`; the context left in `s.tnz`/`s.lnz`. -> the bits
(1/256ths), mode included
"""
function vp8_code_i16!(s::VP8EncState, mb_x::Int, mb_y::Int, mode::Int, q::NTuple{6,Int}, λ::Float64, trellis::Bool)
    qy1dc, qy1ac, qy2dc, qy2ac, _, _ = q
    yb = s.yb; coeffs = s.coeffs; dq = s.dq; cand = s.cand; tnz = s.tnz; lnz = s.lnz
    ys = s.ys; ybs = 21; yo = 23
    so = 16mb_y * ys + 16mb_x + 1
    vp8_enc_border!(yb, yo, ybs, 16, s.RY, ys, mb_x, mb_y, s.mb_w)
    vp8_predict16!(yb, yo, ybs, mode, 16, mb_x, mb_y)
    @inbounds for n in 0:15
        vp8_block_diff!(s.diff, s.Ysrc, so + (n >> 2) * 4 * ys + (n & 3) * 4, ys, yb, yo + (n >> 2) * 4 * ybs + (n & 3) * 4, ybs)
        vp8_fdct!(coeffs, 16n, s.diff)
        s.dcs[n+1] = coeffs[16n+1]
    end
    @inbounds for x in 1:4; tnz[x] = s.nz_top[mb_x+1, x]; end
    @inbounds tnz[9] = s.nz_top[mb_x+1, 9]
    @inbounds for k in 1:9; lnz[k] = s.nz_left[k]; end
    vp8_fwht!(s.y2, s.dcs)
    y2deq = s.y2deq
    @inbounds for k in 0:15
        z = VP8_ZIGZAG[k+1]; qq = k == 0 ? qy2dc : qy2ac
        l = vp8_quantize(s.y2[z+1], qq, k == 0, s.acbias)
        cand[k+1] = l
        y2deq[z+1] = l * qq
    end
    r = VP8_YMODE_COST[mode+1]
    ctx = tnz[9] + lnz[9]
    r += vp8_residual_cost(s.lc, s.probs, 1, ctx, cand, 0, 0)
    tnz[9] = lnz[9] = any(k -> cand[k] != 0, 1:16) ? 1 : 0
    fill!(dq, 0)
    @inbounds for y in 0:3, x in 0:3
        n = 4y + x
        ctx = lnz[y+1] + tnz[x+1]
        f = vp8_quant_block!(s, cand, 16(n + 1), dq, coeffs, 16n, qy1dc, qy1ac, 1, 0, ctx, λ, trellis)
        r += vp8_residual_cost(s.lc, s.probs, 0, ctx, cand, 16(n + 1), 1)
        lnz[y+1] = tnz[x+1] = f ? 1 : 0
    end
    vp8_iwht!(dq, y2deq)
    @inbounds for n in 0:15
        vp8_idct_add!(yb, yo + (n >> 2) * 4 * ybs + (n & 3) * 4, ybs, dq, n * 16)
    end
    r
end

"""
The 4×4 block `n` of the work buffer coded with `mode` (its border already in place): levels to `s.lv4`, dequantized
coefficients to `s.dq4`, the reconstruction in the work buffer. -> whether it has levels
"""
function vp8_code_i4_block!(s::VP8EncState, so::Int, n::Int, mode::Int, q::NTuple{6,Int}, ctx::Int, λ::Float64, trellis::Bool)
    ys = s.ys; ybs = 21
    bo = 23 + (n >> 2) * 4 * ybs + (n & 3) * 4
    sb = so + (n >> 2) * 4 * ys + (n & 3) * 4
    vp8_predict4!(s.yb, bo, ybs, mode)
    vp8_block_diff!(s.diff, s.Ysrc, sb, ys, s.yb, bo, ybs)
    vp8_fdct!(s.blk4, 0, s.diff)
    f = vp8_quant_block!(s, s.lv4, 0, s.dq4, s.blk4, 0, q[1], q[2], 0, 3, ctx, λ, trellis)
    vp8_idct_add!(s.yb, bo, ybs, s.dq4, 0)
    f
end

"""
The chroma prediction `mode` coded (both planes) into `s.cand[273:400]` and the chroma work buffers' reconstruction
(`s.dq` holding the dequantized coefficients). -> (bits, squared error)
"""
function vp8_code_uv!(s::VP8EncState, mb_x::Int, mb_y::Int, mode::Int, q::NTuple{6,Int}, λ::Float64, trellis::Bool,
                      rec::Bool = false)
    _, _, _, _, quvdc, quvac = q
    cs = s.cs; cbs = 9; co = 11; cb = s.cb
    csrc = 8mb_y * cs + 8mb_x + 1
    tnz = s.tnz; lnz = s.lnz
    @inbounds for k in 5:8; tnz[k] = s.nz_top[mb_x+1, k]; lnz[k] = s.nz_left[k]; end
    r = VP8_UVMODE_COST[mode+1]; d = 0
    for pi in 0:1
        src = pi == 0 ? s.Usrc : s.Vsrc; recp = pi == 0 ? s.RU : s.RV
        vp8_enc_border!(cb, co, cbs, 8, recp, cs, mb_x, mb_y, s.mb_w)
        vp8_predict16!(cb, co, cbs, mode, 8, mb_x, mb_y)
        @inbounds for k in 0:3
            blk = 16 + 4pi + k
            yy = k >> 1; xx = k & 1
            bo = co + yy * 4 * cbs + xx * 4
            vp8_block_diff!(s.diff, src, csrc + yy * 4 * cs + xx * 4, cs, cb, bo, cbs)
            vp8_fdct!(s.coeffs, 16blk, s.diff)
            ctx = lnz[5 + 2pi + yy] + tnz[5 + 2pi + xx]
            f = vp8_quant_block!(s, s.cand, 16(blk + 1), s.dq, s.coeffs, 16blk, quvdc, quvac, 0, 2, ctx, λ, trellis)
            r += vp8_residual_cost(s.lc, s.probs, 2, ctx, s.cand, 16(blk + 1), 0)
            lnz[5 + 2pi + yy] = tnz[5 + 2pi + xx] = f ? 1 : 0
            vp8_idct_add!(cb, bo, cbs, s.dq, 16blk)
        end
        d += vp8_sse_block(cb, co, cbs, src, csrc, cs, 8)
        if rec
            @inbounds for j in 0:7, i in 0:7
                recp[(8mb_y + j) * cs + 8mb_x + i + 1] = cb[co + j * cbs + i]
            end
        end
    end
    r, d
end

"The 16×16 prediction's squared error against the source (the prediction only, nothing coded)."
function vp8_pred_sse16(s::VP8EncState, so::Int)
    vp8_sse_block(s.yb, 23, 21, s.Ysrc, so, s.ys, 16)
end

"""
Code macroblock (mb_x, mb_y): its luma as one 16×16 prediction or sixteen 4×4 ones and its chroma prediction, each
mode whichever costs least: with rate-distortion (method 3 and up) the distortion of the reconstruction × 256 + λ ×
bits; below that (as libwebp's RefineUsingDistortion) the prediction's error and its mode's bits only (method 0: no
4×4 modes). The levels go to `s.levels`, the reconstruction to `s.RY`/`s.RU`/`s.RV`, the token counts to `s.stats`.
"""
function vp8_code_mb!(s::VP8EncState, mb_x::Int, mb_y::Int)
    mb_w = s.mb_w; ys = s.ys; ybs = 21; yo = 23
    m = mb_y * mb_w + mb_x + 1
    q = s.quant[s.seg[m]+1]
    qy1ac = q[2]; quvac = q[6]
    rd = s.method >= 3
    λ16 = rd || s.method == 2 ? s.lambda * qy1ac^2 * (qy1ac / 24)^0.8 : 0.0; λ4 = λ16
    λuv = rd || s.method == 2 ? s.lambda * quvac^2 * (quvac / 24)^0.8 : 0.0
    tr = s.trellis_all
    lv = s.levels; cand = s.cand
    lo = 400(m - 1)
    so = 16mb_y * ys + 16mb_x + 1
    yb = s.yb; tnz = s.tnz; lnz = s.lnz
    # --- luma, 16×16
    best16 = Inf; bmode = B_DC_PRED
    if rd
        for mode in (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED)
            r = vp8_code_i16!(s, mb_x, mb_y, mode, q, λ16, tr)
            j16 = 256 * vp8_sse_block(yb, yo, ybs, s.Ysrc, so, ys, 16) + λ16 * r
            if j16 < best16
                best16 = j16; bmode = mode
                copyto!(lv, lo + 1, cand, 1, 272)
                copyto!(s.best_dq, 1, s.dq, 1, 256)
            end
        end
    else
        vp8_enc_border!(yb, yo, ybs, 16, s.RY, ys, mb_x, mb_y, mb_w)
        for mode in (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED)
            vp8_predict16!(yb, yo, ybs, mode, 16, mb_x, mb_y)
            j16 = 256.0 * vp8_pred_sse16(s, so) + 106 * VP8_YMODE_COST[mode+1]
            j16 < best16 && (best16 = j16; bmode = mode)
        end
    end
    # --- luma, 4×4: each block's best mode in turn, given the blocks before it (stopping once it costs more)
    use4 = false
    if s.method >= 1
        vp8_enc_border!(yb, yo, ybs, 16, s.RY, ys, mb_x, mb_y, mb_w)
        @inbounds for x in 1:4; tnz[x] = s.nz_top[mb_x+1, x]; end
        @inbounds for k in 1:4; lnz[k] = s.nz_left[k]; end
        bt = s.bt; bl = s.bl
        @inbounds for x in 0:3; bt[x+1] = s.intra_t[4mb_x + x + 1]; end
        copyto!(bl, s.intra_l)
        # (without rate-distortion: libwebp's penalty for the 4×4 modes' extra bits, 1000 q²)
        j4 = rd ? λ4 * vp8_bit_cost(145, 0) : 1000.0 * qy1ac^2
        for n in 0:15
            y = n >> 2; x = n & 3
            bo = yo + y * 4 * ybs + x * 4
            sb = so + y * 4 * ys + x * 4
            ctx = lnz[y+1] + tnz[x+1]
            bestb = Inf; bm = B_DC_PRED; bf = false
            for mode in 0:9
                if rd
                    f = vp8_code_i4_block!(s, so, n, mode, q, ctx, λ4, tr)
                    r = vp8_residual_cost(s.lc, s.probs, 3, ctx, s.lv4, 0, 0) + VP8_BMODE_COST[mode+1, bl[y+1]+1, bt[x+1]+1]
                    jb = 256 * vp8_sse_block(yb, bo, ybs, s.Ysrc, sb, ys, 4) + λ4 * r
                    if jb < bestb
                        bestb = jb; bm = mode; bf = f
                        copyto!(s.best_lv4, s.lv4); copyto!(s.best_dq4, s.dq4)
                    end
                else
                    vp8_predict4!(yb, bo, ybs, mode)
                    jb = 256.0 * vp8_sse_block(yb, bo, ybs, s.Ysrc, sb, ys, 4) + 11 * VP8_BMODE_COST[mode+1, bl[y+1]+1, bt[x+1]+1]
                    jb < bestb && (bestb = jb; bm = mode)
                end
            end
            if rd
                vp8_predict4!(yb, bo, ybs, bm)
                vp8_idct_add!(yb, bo, ybs, s.best_dq4, 0)
            else
                bf = vp8_code_i4_block!(s, so, n, bm, q, ctx, λ4, false)
                copyto!(s.best_lv4, s.lv4)
            end
            copyto!(cand, 16(n + 1) + 1, s.best_lv4, 1, 16)
            s.modes4[n+1] = bm
            bt[x+1] = bm; bl[y+1] = bm
            lnz[y+1] = tnz[x+1] = bf ? 1 : 0
            j4 += bestb
            j4 >= best16 && break
        end
        use4 = j4 < best16
    end
    if use4
        s.i4[m] = true
        @inbounds for k in 1:16; s.imodes[k, m] = s.modes4[k]; end
        copyto!(lv, lo + 1, cand, 1, 272)
        @inbounds for k in 1:16; lv[lo+k] = 0; end
        @inbounds for x in 0:3; s.intra_t[4mb_x + x + 1] = s.bt[x+1]; end
        copyto!(s.intra_l, s.bl)
    else
        s.i4[m] = false
        s.ymodes[m] = bmode
        if rd
            vp8_enc_border!(yb, yo, ybs, 16, s.RY, ys, mb_x, mb_y, mb_w)
            vp8_predict16!(yb, yo, ybs, bmode, 16, mb_x, mb_y)
            @inbounds for n in 0:15
                vp8_idct_add!(yb, yo + (n >> 2) * 4 * ybs + (n & 3) * 4, ybs, s.best_dq, n * 16)
            end
        else
            vp8_code_i16!(s, mb_x, mb_y, bmode, q, λ16, false)
            copyto!(lv, lo + 1, cand, 1, 272)
        end
        @inbounds for x in 0:3; s.intra_t[4mb_x + x + 1] = bmode; end
        fill!(s.intra_l, bmode)
    end
    # (the 16×16 or 4×4 choice made; method 5 codes the luma again with the trellis)
    if s.trellis_final && !tr
        vp8_requant_luma!(s, mb_x, mb_y, m, q, λ16)
    end
    @inbounds for j in 0:15, i in 0:15
        s.RY[(16mb_y + j) * ys + 16mb_x + i + 1] = yb[yo + j * ybs + i]
    end
    # --- chroma: one mode for U and V
    bestc = Inf; cmode = B_DC_PRED
    if rd
        for mode in (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED)
            r, d = vp8_code_uv!(s, mb_x, mb_y, mode, q, λuv, tr)
            jc = 256 * d + λuv * r
            if jc < bestc
                bestc = jc; cmode = mode
                copyto!(lv, lo + 273, cand, 273, 128)
            end
        end
    else
        cs = s.cs; csrc = 8mb_y * cs + 8mb_x + 1
        for mode in (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED)
            d = 0
            for pi in 0:1
                vp8_enc_border!(s.cb, 11, 9, 8, pi == 0 ? s.RU : s.RV, cs, mb_x, mb_y, mb_w)
                vp8_predict16!(s.cb, 11, 9, mode, 8, mb_x, mb_y)
                d += vp8_sse_block(s.cb, 11, 9, pi == 0 ? s.Usrc : s.Vsrc, csrc, cs, 8)
            end
            jc = 256.0 * d + 120 * VP8_UVMODE_COST[mode+1]
            jc < bestc && (bestc = jc; cmode = mode)
        end
    end
    s.uvmodes[m] = cmode
    # (the chosen mode coded again, the reconstruction kept; with the trellis at method 5)
    vp8_code_uv!(s, mb_x, mb_y, cmode, q, λuv, tr || s.trellis_final, true)
    copyto!(lv, lo + 273, cand, 273, 128)
    s.skips[m] = all(k -> lv[lo+k] == 0, 1:400)
    # the token counts, and the contexts for the macroblocks after it, as the writer will leave them
    vp8_put_mb_tokens!(s.stats, s.probs, view(lv, lo+1:lo+400), s.i4[m], s.skips[m], mb_x, s.nz_top, s.nz_left)
end

"""
Code the macroblock's luma again with its modes chosen, its levels now by trellis quantization (libwebp's method 5:
the trellis only once the modes are chosen), into the work buffer and `s.levels`.
"""
function vp8_requant_luma!(s::VP8EncState, mb_x::Int, mb_y::Int, m::Int, q::NTuple{6,Int}, λ::Float64)
    lv = s.levels; lo = 400(m - 1)
    ys = s.ys; ybs = 21; yo = 23
    so = 16mb_y * ys + 16mb_x + 1
    if s.i4[m]
        vp8_enc_border!(s.yb, yo, ybs, 16, s.RY, ys, mb_x, mb_y, s.mb_w)
        @inbounds for x in 1:4; s.tnz[x] = s.nz_top[mb_x+1, x]; end
        @inbounds for k in 1:4; s.lnz[k] = s.nz_left[k]; end
        @inbounds for n in 0:15
            y = n >> 2; x = n & 3
            ctx = s.lnz[y+1] + s.tnz[x+1]
            f = vp8_code_i4_block!(s, so, n, s.imodes[n+1, m], q, ctx, λ, true)
            copyto!(lv, lo + 16(n + 1) + 1, s.lv4, 1, 16)
            s.lnz[y+1] = s.tnz[x+1] = f ? 1 : 0
        end
    else
        vp8_code_i16!(s, mb_x, mb_y, s.ymodes[m], q, λ, true)
        copyto!(lv, lo + 1, s.cand, 1, 272)
    end
end

"""
One pass over the macroblocks, the probabilities the costs are counted with refreshed from the tokens so far every
eighth of the picture (as libwebp's token loop).
"""
function vp8_encode_pass!(s::VP8EncState)
    vp8_restart!(s)
    fill!(s.stats.n, 0)
    every = max(96, (s.mb_w * s.mb_h) >> 3)                # (libwebp's, at least 96 macroblocks apart)
    left = every
    for mb_y in 0:(s.mb_h - 1)
        fill!(s.nz_left, 0); fill!(s.intra_l, B_DC_PRED)
        for mb_x in 0:(s.mb_w - 1)
            if (left -= 1) < 0
                vp8_refresh_probs!(s)
                left = every
            end
            vp8_code_mb!(s, mb_x, mb_y)
        end
    end
    s
end

"""
The loop filter: each segment's level and the picture's sharpness. With `search` (method 4 and up, as libwebp's
autofilter) each segment's level is whichever of a few around the one its quantizer calls for leaves that segment's
filtered picture most like the source by SSIM (more than 1e-5 better than none); with `sharpness` (method 5 and up)
also the sharpness that does best with them. Otherwise the levels its quantizers call for.
"""
function vp8_choose_filter(s::VP8EncState, segq::Vector{Int}, search::Bool, sharp::Bool, step::Int, scales)
    nseg = length(segq)
    filter_level(q) = q <= 2 ? 0 : min(63, q ÷ 3 + 2)
    base_lf = [filter_level(q) for q in segq]
    search || return base_lf, 0
    seg_lf = zeros(Int, nseg); sharpness = 0
    buf = VP8SSIMBuffers(similar(s.RY), similar(s.RU), similar(s.RV), zeros(Int, 5, s.W + 1, s.H + 1))
    ssim(Y, U, V) = vp8_segment_ssim(buf.S, Y, U, V, s.Ysrc, s.Usrc, s.Vsrc, s.seg, nseg, s.mb_w, s.W, s.H, step)
    filtered(lv, sh) = vp8_filtered!(buf, s.RY, s.RU, s.RV, lv, sh, s.seg, s.i4, s.skips, s.mb_w, s.mb_h)
    best_ssim = 1.00001 .* ssim(s.RY, s.RU, s.RV)
    for scale in scales
        lv = [clamp(round(Int, scale * b), 0, 63) for b in base_lf]
        all(==(0), lv) && continue
        ss = ssim(filtered(lv, 0)...)
        for k in 1:nseg
            (lv[k] > 0 && ss[k] > best_ssim[k]) && (best_ssim[k] = ss[k]; seg_lf[k] = lv[k])
        end
    end
    if sharp && any(>(0), seg_lf)
        best_total = sum(ssim(filtered(seg_lf, 0)...))
        for sh in 1:7
            t = sum(ssim(filtered(seg_lf, sh)...))
            t > best_total && (best_total = t; sharpness = sh)
        end
    end
    seg_lf, sharpness
end

"""
    encode_vp8(img, quality; method = 4, sns = 25, lambda, trellis = nothing, partitions = 0, exact = false,
               loop_filter = true) -> Vector{UInt8}

A VP8 key frame of an RGB raster, or of an RGBA one's colours (its alpha weighting the chroma, and unless `exact` the
colour under transparent pixels made cheap: vp8_rgb_to_yuv420); see the top of this file. `method` (0-6, as libwebp's
and Pillow's) trades speed for size: 0-2 choose the modes by the prediction's error (0 without the 4×4 modes; 2 with
the rate-distortion levels), 3 and up by rate-distortion; 4 (the default) also codes the picture twice (the second
time with the first's probabilities) and chooses the loop filter's levels by SSIM; 5 adds trellis quantization once
the modes are chosen (up to quality 85), and the filter's sharpness; 6, trellis quantization in every choice. `sns`, the spatial noise shaping's strength (0-100, 0: one segment), as libwebp's `-sns`;
`loop_filter = false` leaves the loop filter off (as libwebp's animation encoder does for a frame blended over the one
before); `lambda`, the rate-distortion trade-off: λ = lambda × q² × (q / 24)^0.8 for the AC quantizer q, the squared
error a bit is worth (by default from 0.012 at quality 50 to 0.02 at 95; 0: no rate-distortion levels); `trellis`
(`nothing`: by the method) turns trellis quantization in every choice on or off; `partitions`, the token partitions
(2^partitions of them, 0-3, as libwebp's `-partitions`: for decoders that read them in parallel; a little bigger).
"""
function encode_vp8(img::Raster, quality::Real; method::Integer = 4, sns::Real = 25, lambda::Real = vp8_default_lambda(quality),
                    exact::Bool = false,
                    loop_filter::Bool = true, trellis::Union{Nothing,Bool} = nothing, partitions::Integer = 0,
)
    method = clamp(Int(method), 0, 6)
    W, H = img.width, img.height
    mb_w = cld(W, 16); mb_h = cld(H, 16)
    ys = 16mb_w; cs = 8mb_w
    img.channels in (3, 4) || (img = convert_channels(img, 3))
    Ysrc, Usrc, Vsrc = vp8_rgb_to_yuv420(img, mb_w, mb_h; exact)
    nmb = mb_w * mb_h
    seg, segq = vp8_segments(Ysrc, ys, mb_w, mb_h, quality, sns)
    nseg = length(segq)
    # each segment's quantizers (Y1 DC, Y1 AC, Y2 DC, Y2 AC, UV DC, UV AC), as the decoder makes them
    quant = [(Int(VP8_DC_TABLE[q+1]), Int(VP8_AC_TABLE[q+1]), 2Int(VP8_DC_TABLE[q+1]), max((Int(VP8_AC_TABLE[q+1]) * 101581) >> 16, 8),
              Int(VP8_DC_TABLE[min(q, 117)+1]), Int(VP8_AC_TABLE[q+1])) for q in segq]
    # (trellis quantization at methods 5 and 6, as libwebp's; not above quality 85, where rounding does better, #466)
    tr_all = trellis === nothing ? method >= 6 && quality <= 85 : trellis
    tr_final = trellis === nothing && method == 5 && quality <= 85
    s = VP8EncState(W, H, mb_w, mb_h, Ysrc, Usrc, Vsrc, seg, quant, method, lambda, tr_all, tr_final, vp8_ac_bias(quality),
                    vp8_trellis_scale(quality))
    # (method 4 and up: a first pass for the probabilities the second's costs start from, as libwebp's StatLoop)
    method >= 4 && (vp8_encode_pass!(s); vp8_refresh_probs!(s))
    vp8_encode_pass!(s)
    i4 = s.i4; skips = s.skips; levels = s.levels; imodes = s.imodes; ymodes = s.ymodes; uvmodes = s.uvmodes
    probs = VP8_DEFAULT_COEFF_PROBS
    # the probabilities: counted from the levels, the defaults replaced where that pays
    stats = VP8TokenStats()
    let nzt = zeros(Int, mb_w, 9), nzl = zeros(Int, 9)
        for mb_y in 0:(mb_h - 1)
            fill!(nzl, 0)
            for mb_x in 0:(mb_w - 1)
                m = mb_y * mb_w + mb_x + 1
                vp8_put_mb_tokens!(stats, probs, view(levels, :, m), i4[m], skips[m], mb_x, nzt, nzl)
            end
        end
    end
    newprobs, upd = vp8_update_probs(stats)
    # the first partition: the header, then each macroblock's modes
    nskip = count(skips)
    skip_p = clamp(round(Int, 255 * (nmb - nskip) / nmb), 1, 254)
    # (method 4: four levels tried, the SSIM at every other pixel; 5 and 6: seven, at every pixel, and the sharpness)
    seg_lf, sharpness = loop_filter ? vp8_choose_filter(s, segq, method >= 4, method >= 5, method >= 5 ? 1 : 2,
                                                         method >= 5 ? (0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0) : (0.5, 1.0, 1.5, 2.0)) :
                                      (zeros(Int, nseg), 0)
    e0 = BoolEncoder()
    vp8_put_literal!(e0, 0, 1); vp8_put_literal!(e0, 0, 1)        # colour space, clamping
    segp = (255, 255, 255)
    if nseg > 1
        nsg = [count(==(s), seg) for s in 0:3]
        sp(a, b) = a + b == 0 ? 255 : clamp(round(Int, 255 * a / (a + b)), 1, 255)
        segp = (sp(nsg[1] + nsg[2], nsg[3] + nsg[4]), sp(nsg[1], nsg[2]), sp(nsg[3], nsg[4]))
        vp8_put_literal!(e0, 1, 1)                                 # segmentation
        vp8_put_literal!(e0, 1, 1); vp8_put_literal!(e0, 1, 1)     # update the map and the data
        vp8_put_literal!(e0, 1, 1)                                 # absolute values
        for k in 1:4                                               # the quantizers
            q = k <= nseg ? segq[k] : 0
            vp8_put_literal!(e0, 1, 1); vp8_put_literal!(e0, q, 7); vp8_put_literal!(e0, 0, 1)
        end
        for k in 1:4                                               # the filter levels
            l = k <= nseg ? seg_lf[k] : 0
            vp8_put_literal!(e0, 1, 1); vp8_put_literal!(e0, l, 6); vp8_put_literal!(e0, 0, 1)
        end
        for k in 1:3                                               # the map's probabilities
            if segp[k] == 255
                vp8_put_literal!(e0, 0, 1)
            else
                vp8_put_literal!(e0, 1, 1); vp8_put_literal!(e0, segp[k], 8)
            end
        end
    else
        vp8_put_literal!(e0, 0, 1)                                 # no segmentation
    end
    lf = maximum(seg_lf)
    vp8_put_literal!(e0, 0, 1); vp8_put_literal!(e0, lf, 6); vp8_put_literal!(e0, sharpness, 3)   # normal filter, its level, sharpness
    vp8_put_literal!(e0, 0, 1)                                     # no filter deltas
    np = 1 << clamp(partitions, 0, 3)
    vp8_put_literal!(e0, trailing_zeros(np), 2)                    # the token partitions (log2 of how many)
    vp8_put_literal!(e0, segq[1], 7)
    for _ in 1:5; vp8_put_literal!(e0, 0, 1); end                  # no quantizer deltas
    vp8_put_literal!(e0, 0, 1)                                     # refresh_entropy_probs
    for i in eachindex(VP8_COEFF_UPDATE_PROBS)
        vp8_put!(e0, VP8_COEFF_UPDATE_PROBS[i], upd[i] ? 1 : 0)
        upd[i] && vp8_put_literal!(e0, newprobs[i], 8)
    end
    vp8_put_literal!(e0, 1, 1); vp8_put_literal!(e0, skip_p, 8)
    eparts = [BoolEncoder() for _ in 1:np]                         # (macroblock row y's tokens go in partition y mod np)
    nz_top = zeros(Int, mb_w, 9); nz_left = zeros(Int, 9)
    intra_t = fill(B_DC_PRED, 4mb_w)
    for mb_y in 0:(mb_h - 1)
        fill!(nz_left, 0)
        intra_l = fill(B_DC_PRED, 4)
        for mb_x in 0:(mb_w - 1)
            m = mb_y * mb_w + mb_x + 1
            if nseg > 1
                sg = seg[m]
                vp8_put!(e0, segp[1], sg >> 1)
                vp8_put!(e0, sg < 2 ? segp[2] : segp[3], sg & 1)
            end
            vp8_put!(e0, skip_p, skips[m] ? 1 : 0)
            if i4[m]
                vp8_put!(e0, 145, 0)
                for y in 0:3, x in 0:3
                    md = imodes[4y + x + 1, m]
                    vp8_put_bmode!(e0, intra_t[4mb_x + x + 1], intra_l[y+1], md)
                    intra_t[4mb_x + x + 1] = md; intra_l[y+1] = md
                end
            else
                vp8_put!(e0, 145, 1)
                ym = ymodes[m]
                if ym == B_DC_PRED || ym == B_VE_PRED
                    vp8_put!(e0, 156, 0); vp8_put!(e0, 163, ym == B_VE_PRED ? 1 : 0)
                else
                    vp8_put!(e0, 156, 1); vp8_put!(e0, 128, ym == B_TM_PRED ? 1 : 0)
                end
                for k in 1:4
                    intra_t[4mb_x + k] = ym; intra_l[k] = ym
                end
            end
            um = uvmodes[m]
            vp8_put!(e0, 142, um == B_DC_PRED ? 0 : 1)
            if um != B_DC_PRED
                vp8_put!(e0, 114, um == B_VE_PRED ? 0 : 1)
                um != B_VE_PRED && vp8_put!(e0, 183, um == B_HE_PRED ? 0 : 1)
            end
            vp8_put_mb_tokens!(eparts[(mb_y & (np - 1)) + 1], newprobs, view(levels, :, m), i4[m], skips[m], mb_x, nz_top, nz_left)
        end
    end
    p0 = vp8_finish!(e0)
    parts = [vp8_finish!(e) for e in eparts]
    # (each partition's size but the last's, 3 bytes little-endian, after the first partition)
    p1 = vcat((UInt8[length(p) & 0xff, (length(p) >> 8) & 0xff, (length(p) >> 16) & 0xff] for p in parts[1:end-1])..., parts...)
    tag = (length(p0) << 5) | (1 << 4)                             # a key frame, version 0, shown
    vcat(UInt8[tag & 0xff, (tag >> 8) & 0xff, (tag >> 16) & 0xff, 0x9d, 0x01, 0x2a, W & 0xff, W >> 8, H & 0xff, H >> 8], p0, p1)
end
