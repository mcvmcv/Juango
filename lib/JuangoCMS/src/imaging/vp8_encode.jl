# WebP: lossy (VP8 key frame) encoding ------------------------------------------------------------------------------
#
# A plain VP8 encoder: RGB to YUV 4:2:0 (libwebp's coefficients), each macroblock predicted with the best 16×16 luma mode
# and chroma mode (DC, V, H or TM, by the squared error), the residuals transformed (DCT, and the WHT of the luma DCs),
# quantized with a step from the quality (libwebp's curve), and coded with the default coefficient probabilities. One
# segment and one token partition; no 4×4 modes. The reconstruction it predicts from is the decoder's own (vp8_decode.jl's
# transforms), so the two can't drift apart. Transparency goes in an ALPH chunk, compressed losslessly (VP8L).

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

# --- the forward transforms (libwebp's) -------------------------------------------------------------------------------

"The DCT of the 4×4 differences `src - pred` (16 values each, row by row) into `out`."
function vp8_fdct!(out::Vector{Int}, oo::Int, d::Vector{Int})
    t = zeros(Int, 16)
    for i in 0:3
        d0 = d[4i+1]; d1 = d[4i+2]; d2 = d[4i+3]; d3 = d[4i+4]
        a0 = d0 + d3; a1 = d1 + d2; a2 = d1 - d2; a3 = d0 - d3
        t[4i+1] = (a0 + a1) * 8
        t[4i+2] = (a2 * 2217 + a3 * 5352 + 1812) >> 9
        t[4i+3] = (a0 - a1) * 8
        t[4i+4] = (a3 * 2217 - a2 * 5352 + 937) >> 9
    end
    for i in 0:3
        a0 = t[i+1] + t[i+13]; a1 = t[i+5] + t[i+9]; a2 = t[i+5] - t[i+9]; a3 = t[i+1] - t[i+13]
        out[oo+i+1] = (a0 + a1 + 7) >> 4
        out[oo+i+5] = ((a2 * 2217 + a3 * 5352 + 12000) >> 16) + (a3 != 0 ? 1 : 0)
        out[oo+i+9] = (a0 - a1 + 7) >> 4
        out[oo+i+13] = (a3 * 2217 - a2 * 5352 + 51000) >> 16
    end
end
"The WHT of the 16 luma DCs (`dc[n+1]` the DC of block n, row by row)."
function vp8_fwht(dc::Vector{Int})
    t = zeros(Int, 16); out = zeros(Int, 16)
    for i in 0:3
        a0 = dc[4i+1] + dc[4i+3]; a1 = dc[4i+2] + dc[4i+4]; a2 = dc[4i+2] - dc[4i+4]; a3 = dc[4i+1] - dc[4i+3]
        t[4i+1] = a0 + a1; t[4i+2] = a3 + a2; t[4i+3] = a3 - a2; t[4i+4] = a0 - a1
    end
    for i in 0:3
        a0 = t[i+1] + t[i+9]; a1 = t[i+5] + t[i+13]; a2 = t[i+5] - t[i+13]; a3 = t[i+1] - t[i+9]
        out[i+1] = (a0 + a1) >> 1; out[i+5] = (a3 + a2) >> 1; out[i+9] = (a3 - a2) >> 1; out[i+13] = (a0 - a1) >> 1
    end
    out
end

# a coefficient's level: rounded for the DCs, with a dead zone for the rest
@inline vp8_quantize(c::Int, q::Int, dc::Bool) = (l = (abs(c) + (dc ? q >> 1 : (q * 3) >> 3)) ÷ q; l = min(l, 2047); c < 0 ? -l : l)

# --- tokens -----------------------------------------------------------------------------------------------------------

"Write a block's levels (zigzag order, `lv[1:16]`) from index `first`; returns whether it had any (the context flag)."
function vp8_put_coeffs!(e::BoolEncoder, probs::Vector{UInt8}, t::Int, ctx::Int, lv::AbstractVector{Int}, first::Int)
    last = -1
    for n in 15:-1:first
        lv[n+1] != 0 && (last = n; break)
    end
    n = first
    o = vp8_prob_index(t, VP8_BANDS[n+1], ctx)
    while n < 16
        if n > last
            vp8_put!(e, probs[o+1], 0)                    # end of block
            break
        end
        vp8_put!(e, probs[o+1], 1)
        while lv[n+1] == 0
            vp8_put!(e, probs[o+2], 0)
            n += 1
            o = vp8_prob_index(t, VP8_BANDS[n+1], 0)
        end
        vp8_put!(e, probs[o+2], 1)
        v = abs(lv[n+1])
        if v == 1
            vp8_put!(e, probs[o+3], 0)
            o = vp8_prob_index(t, VP8_BANDS[n+2], 1)
        else
            vp8_put!(e, probs[o+3], 1)
            if v <= 4
                vp8_put!(e, probs[o+4], 0)
                if v == 2
                    vp8_put!(e, probs[o+5], 0)
                else
                    vp8_put!(e, probs[o+5], 1); vp8_put!(e, probs[o+6], v - 3)
                end
            else
                vp8_put!(e, probs[o+4], 1)
                if v <= 10
                    vp8_put!(e, probs[o+7], 0)
                    if v <= 6
                        vp8_put!(e, probs[o+8], 0); vp8_put!(e, 159, v - 5)
                    else
                        vp8_put!(e, probs[o+8], 1); vp8_put!(e, 165, ((v - 7) >> 1) & 1); vp8_put!(e, 145, (v - 7) & 1)
                    end
                else
                    vp8_put!(e, probs[o+7], 1)
                    cat = v < 19 ? 0 : v < 35 ? 1 : v < 67 ? 2 : 3
                    vp8_put!(e, probs[o+9], cat >> 1); vp8_put!(e, probs[o+10+(cat >> 1)], cat & 1)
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

# --- the encoder ----------------------------------------------------------------------------------------------------

"The quantizer index for a quality (0-100), as libwebp's curve: 127 × (1 - c^⅓), c linear in the quality."
function vp8_quality_to_q(quality::Integer)
    c = clamp(quality, 0, 100) / 100
    lin = c < 0.75 ? c * (2 / 3) : 2c - 1
    clamp(round(Int, 127 * (1 - cbrt(lin))), 0, 127)
end

"""
    save_as_webp_lossy(img; quality=80) -> Vector{UInt8}

A lossy WebP: VP8 for the colours, and for an image with transparency an ALPH chunk (lossless) in an extended file.
"""
function save_as_webp_lossy(r::Raster; quality::Integer = 80)
    (r.width <= 16383 && r.height <= 16383) || throw(ArgumentError("lossy WebP images are at most 16383×16383"))
    alpha = has_alpha(r) && any(i -> r.data[i] != 0xff, r.channels:r.channels:length(r.data))
    rgb = convert_channels(r, 3)
    vp8 = encode_vp8(rgb, vp8_quality_to_q(quality))
    io = IOBuffer()
    chunk(tag, data) = (write(io, tag, htol(UInt32(length(data))), data); isodd(length(data)) && write(io, 0x00))
    if alpha
        a = r.data[r.channels:r.channels:end]
        # the alpha as a lossless image's green: its VP8L bitstream, less the 5-byte header
        g = Raster(r.width, r.height, 3, vcat((UInt8[0x00, x, 0x00] for x in a)...))
        ll = save_as_webp_lossless(g)
        payload = ll[21+5:20+Int(ltoh(reinterpret(UInt32, ll[17:20])[1]))]
        alph = vcat(UInt8[0x01], payload)                 # (lossless, no filter, no preprocessing)
        x = UInt8[0x10, 0, 0, 0]
        w1 = r.width - 1; h1 = r.height - 1
        append!(x, UInt8[w1 & 0xff, (w1 >> 8) & 0xff, (w1 >> 16) & 0xff, h1 & 0xff, (h1 >> 8) & 0xff, (h1 >> 16) & 0xff])
        chunk(b"VP8X", x)
        chunk(b"ALPH", alph)
    end
    chunk(b"VP8 ", vp8)
    body = take!(io)
    vcat(b"RIFF", reinterpret(UInt8, [htol(UInt32(4 + length(body)))]), b"WEBP", body)
end

"Pixel `(x, y)` of a plane with the given stride, the edge repeated past the picture."
@inline plane_at(p::Vector{UInt8}, st::Int, w::Int, h::Int, x::Int, y::Int) = p[min(y, h - 1) * st + min(x, w - 1) + 1]

function encode_vp8(img::Raster, qi::Int)
    W, H = img.width, img.height
    mb_w = cld(W, 16); mb_h = cld(H, 16)
    ys = 16mb_w; cs = 8mb_w
    d = img.data
    # RGB to YUV 4:2:0 (libwebp's VP8RGBToY/U/V), the planes filled out to whole macroblocks
    Ysrc = Vector{UInt8}(undef, ys * 16mb_h); Usrc = Vector{UInt8}(undef, cs * 8mb_h); Vsrc = similar(Usrc)
    px(x, y) = (o = 3 * (min(y, H - 1) * W + min(x, W - 1)); (Int(d[o+1]), Int(d[o+2]), Int(d[o+3])))
    for y in 0:(16mb_h - 1), x in 0:(ys - 1)
        rr, gg, bb = px(x, y)
        Ysrc[y * ys + x + 1] = UInt8((16839rr + 33059gg + 6420bb + (1 << 15) + (16 << 16)) >> 16)
    end
    for y in 0:(8mb_h - 1), x in 0:(cs - 1)
        R = 0; G = 0; B = 0
        for (dx, dy) in ((0, 0), (1, 0), (0, 1), (1, 1))
            rr, gg, bb = px(2x + dx, 2y + dy)
            R += rr; G += gg; B += bb
        end
        Usrc[y * cs + x + 1] = UInt8(clamp((-9719R - 19081G + 28800B + (1 << 17) + (128 << 18)) >> 18, 0, 255))
        Vsrc[y * cs + x + 1] = UInt8(clamp((28800R - 24116G - 4684B + (1 << 17) + (128 << 18)) >> 18, 0, 255))
    end
    q_y1dc = Int(VP8_DC_TABLE[qi+1]); q_y1ac = Int(VP8_AC_TABLE[qi+1])
    q_y2dc = 2Int(VP8_DC_TABLE[qi+1]); q_y2ac = max((Int(VP8_AC_TABLE[qi+1]) * 101581) >> 16, 8)
    q_uvdc = Int(VP8_DC_TABLE[min(qi, 117)+1]); q_uvac = Int(VP8_AC_TABLE[qi+1])
    # the reconstruction (unfiltered: what the decoder predicts from)
    RY = zeros(UInt8, ys * 16mb_h); RU = zeros(UInt8, cs * 8mb_h); RV = zeros(UInt8, cs * 8mb_h)
    ybs = 21; cbs = 9; yo = ybs + 2; co = cbs + 2
    yb = zeros(UInt8, 22 * 17); cb = zeros(UInt8, 10 * 9)
    nmb = mb_w * mb_h
    ymodes = zeros(Int, nmb); uvmodes = zeros(Int, nmb); skips = falses(nmb)
    levels = zeros(Int, 16 * 25, nmb)            # per macroblock: Y2, 16 Y, 4 U, 4 V (zigzag order)
    coeffs = zeros(Int, 384); diff = zeros(Int, 16); tmp = zeros(Int, 16)
    function border!(buf, o, st, size, plane, pst, mb_x, mb_y)
        for j in 0:(size - 1)
            buf[o + j * st - 1] = mb_x == 0 ? 0x81 : plane[(size * mb_y + j) * pst + size * mb_x]
        end
        if mb_y == 0
            for i in -1:(size - 1); buf[o - st + i] = 0x7f; end
        else
            buf[o - st - 1] = mb_x == 0 ? 0x81 : plane[(size * mb_y - 1) * pst + size * mb_x]
            for i in 0:(size - 1); buf[o - st + i] = plane[(size * mb_y - 1) * pst + size * mb_x + i + 1]; end
        end
    end
    sse(buf, o, st, size, plane, pst, mb_x, mb_y) =
        sum((Int(buf[o + j * st + i]) - Int(plane[(size * mb_y + j) * pst + size * mb_x + i + 1]))^2 for j in 0:(size - 1), i in 0:(size - 1))
    for mb_y in 0:(mb_h - 1), mb_x in 0:(mb_w - 1)
        m = mb_y * mb_w + mb_x + 1
        lv = view(levels, :, m)
        # luma: the 16×16 mode with the least error
        best = typemax(Int); bmode = B_DC_PRED
        for mode in (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED)
            border!(yb, yo, ybs, 16, RY, ys, mb_x, mb_y)
            vp8_predict16!(yb, yo, ybs, mode, 16, mb_x, mb_y)
            e = sse(yb, yo, ybs, 16, Ysrc, ys, mb_x, mb_y)
            e < best && (best = e; bmode = mode)
        end
        border!(yb, yo, ybs, 16, RY, ys, mb_x, mb_y)
        vp8_predict16!(yb, yo, ybs, bmode, 16, mb_x, mb_y)
        ymodes[m] = bmode
        fill!(coeffs, 0)
        dcs = zeros(Int, 16)
        for n in 0:15
            bx = 16mb_x + (n & 3) * 4; by = 16mb_y + (n >> 2) * 4
            bo = yo + (n >> 2) * 4 * ybs + (n & 3) * 4
            for j in 0:3, i in 0:3
                diff[4j+i+1] = Int(Ysrc[(by + j) * ys + bx + i + 1]) - Int(yb[bo + j * ybs + i])
            end
            vp8_fdct!(tmp, 0, diff)
            dcs[n+1] = tmp[1]
            for k in 1:15                                  # the AC levels (zigzag), and their dequantized values
                z = VP8_ZIGZAG[k+1]
                l = vp8_quantize(tmp[z+1], q_y1ac, false)
                lv[16 + 16n + k + 1] = l
                coeffs[16n + z + 1] = l * q_y1ac
            end
        end
        y2 = vp8_fwht(dcs)
        y2deq = zeros(Int, 16)
        for k in 0:15
            z = VP8_ZIGZAG[k+1]
            q = k == 0 ? q_y2dc : q_y2ac
            l = vp8_quantize(y2[z+1], q, k == 0)
            lv[k+1] = l
            y2deq[z+1] = l * q
        end
        vp8_iwht!(coeffs, y2deq)
        for n in 0:15
            vp8_idct_add!(yb, yo + (n >> 2) * 4 * ybs + (n & 3) * 4, ybs, coeffs, n * 16)
        end
        for j in 0:15, i in 0:15
            RY[(16mb_y + j) * ys + 16mb_x + i + 1] = yb[yo + j * ybs + i]
        end
        # chroma: one mode for U and V
        best = typemax(Int); cmode = B_DC_PRED
        for mode in (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED)
            e = 0
            for (src, rec) in ((Usrc, RU), (Vsrc, RV))
                border!(cb, co, cbs, 8, rec, cs, mb_x, mb_y)
                vp8_predict16!(cb, co, cbs, mode, 8, mb_x, mb_y)
                e += sse(cb, co, cbs, 8, src, cs, mb_x, mb_y)
            end
            e < best && (best = e; cmode = mode)
        end
        uvmodes[m] = cmode
        for (pi, src, rec) in ((0, Usrc, RU), (1, Vsrc, RV))
            border!(cb, co, cbs, 8, rec, cs, mb_x, mb_y)
            vp8_predict16!(cb, co, cbs, cmode, 8, mb_x, mb_y)
            for k in 0:3
                blk = 16 + 4pi + k
                bx = 8mb_x + (k & 1) * 4; by = 8mb_y + (k >> 1) * 4
                bo = co + (k >> 1) * 4 * cbs + (k & 1) * 4
                for j in 0:3, i in 0:3
                    diff[4j+i+1] = Int(src[(by + j) * cs + bx + i + 1]) - Int(cb[bo + j * cbs + i])
                end
                vp8_fdct!(tmp, 0, diff)
                for kk in 0:15
                    z = VP8_ZIGZAG[kk+1]
                    q = kk == 0 ? q_uvdc : q_uvac
                    l = vp8_quantize(tmp[z+1], q, kk == 0)
                    lv[16 * (blk + 1) + kk + 1] = l
                    coeffs[16blk + z + 1] = l * q
                end
                vp8_idct_add!(cb, bo, cbs, coeffs, 16blk)
            end
            for j in 0:7, i in 0:7
                rec[(8mb_y + j) * cs + 8mb_x + i + 1] = cb[co + j * cbs + i]
            end
        end
        skips[m] = all(==(0), lv)
    end
    # the first partition: the header, then each macroblock's modes
    nskip = count(skips)
    skip_p = clamp(round(Int, 255 * (nmb - nskip) / nmb), 1, 254)
    lf = qi <= 2 ? 0 : min(63, qi ÷ 3 + 2)
    e0 = BoolEncoder()
    vp8_put_literal!(e0, 0, 1); vp8_put_literal!(e0, 0, 1)        # colour space, clamping
    vp8_put_literal!(e0, 0, 1)                                     # no segmentation
    vp8_put_literal!(e0, 0, 1); vp8_put_literal!(e0, lf, 6); vp8_put_literal!(e0, 0, 3)   # normal filter, its level, sharpness
    vp8_put_literal!(e0, 0, 1)                                     # no filter deltas
    vp8_put_literal!(e0, 0, 2)                                     # one token partition
    vp8_put_literal!(e0, qi, 7)
    for _ in 1:5; vp8_put_literal!(e0, 0, 1); end                  # no quantizer deltas
    vp8_put_literal!(e0, 0, 1)                                     # refresh_entropy_probs
    for i in eachindex(VP8_COEFF_UPDATE_PROBS)
        vp8_put!(e0, VP8_COEFF_UPDATE_PROBS[i], 0)                 # the default probabilities
    end
    vp8_put_literal!(e0, 1, 1); vp8_put_literal!(e0, skip_p, 8)
    probs = VP8_DEFAULT_COEFF_PROBS
    e1 = BoolEncoder()
    nz_top = zeros(Int, mb_w, 9)
    for mb_y in 0:(mb_h - 1)
        nz_left = zeros(Int, 9)
        for mb_x in 0:(mb_w - 1)
            m = mb_y * mb_w + mb_x + 1
            vp8_put!(e0, skip_p, skips[m] ? 1 : 0)
            vp8_put!(e0, 145, 1)                                    # not 4×4
            ym = ymodes[m]
            if ym == B_DC_PRED || ym == B_VE_PRED
                vp8_put!(e0, 156, 0); vp8_put!(e0, 163, ym == B_VE_PRED ? 1 : 0)
            else
                vp8_put!(e0, 156, 1); vp8_put!(e0, 128, ym == B_TM_PRED ? 1 : 0)
            end
            um = uvmodes[m]
            vp8_put!(e0, 142, um == B_DC_PRED ? 0 : 1)
            if um != B_DC_PRED
                vp8_put!(e0, 114, um == B_VE_PRED ? 0 : 1)
                um != B_VE_PRED && vp8_put!(e0, 183, um == B_HE_PRED ? 0 : 1)
            end
            if skips[m]
                nz_left .= 0
                nz_top[mb_x+1, :] .= 0
                continue
            end
            lv = view(levels, :, m)
            f = vp8_put_coeffs!(e1, probs, 1, nz_top[mb_x+1, 9] + nz_left[9], view(lv, 1:16), 0)
            nz_top[mb_x+1, 9] = nz_left[9] = f ? 1 : 0
            for y in 0:3, x in 0:3
                n = 4y + x
                f = vp8_put_coeffs!(e1, probs, 0, nz_left[y+1] + nz_top[mb_x+1, x+1], view(lv, 16(n + 1)+1:16(n + 2)), 1)
                nz_left[y+1] = nz_top[mb_x+1, x+1] = f ? 1 : 0
            end
            for (ch, base) in ((0, 16), (2, 20)), y in 0:1, x in 0:1
                blk = base + 2y + x
                f = vp8_put_coeffs!(e1, probs, 2, nz_left[5 + ch + y] + nz_top[mb_x+1, 5 + ch + x], view(lv, 16(blk + 1)+1:16(blk + 2)), 0)
                nz_left[5 + ch + y] = nz_top[mb_x+1, 5 + ch + x] = f ? 1 : 0
            end
        end
    end
    p0 = vp8_finish!(e0); p1 = vp8_finish!(e1)
    tag = (length(p0) << 5) | (1 << 4)                             # a key frame, version 0, shown
    vcat(UInt8[tag & 0xff, (tag >> 8) & 0xff, (tag >> 16) & 0xff, 0x9d, 0x01, 0x2a, W & 0xff, W >> 8, H & 0xff, H >> 8], p0, p1)
end
