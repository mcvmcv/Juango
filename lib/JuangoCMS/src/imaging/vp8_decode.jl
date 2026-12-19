# WebP: lossy (VP8 key frame) decoding, as RFC 6386 and libwebp do it ----------------------------------------------------
#
# The boolean entropy decoder, the frame header, intra prediction (16×16, 4×4 and chroma), the inverse DCT and WHT, the
# loop filter (simple and normal), then YUV 4:2:0 to RGB with libwebp's "fancy" upsampling, so a file decodes to what
# libwebp (and so ImageMagick) gives.

include("vp8_tables.jl")

const VP8_BANDS = (0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0)
const VP8_ZIGZAG = (0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15)
const VP8_CAT_PROBS = ((173, 148, 140), (176, 155, 140, 135), (180, 157, 141, 134, 130),
                       (254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129))
# the 4×4 intra modes (libwebp's order) and the 16×16 / chroma ones (the same numbers for DC, TM, V and H)
const B_DC_PRED = 0; const B_TM_PRED = 1; const B_VE_PRED = 2; const B_HE_PRED = 3; const B_RD_PRED = 4
const B_VR_PRED = 5; const B_LD_PRED = 6; const B_VL_PRED = 7; const B_HD_PRED = 8; const B_HU_PRED = 9
# the 4×4 mode tree: node i's two branches at 2i+1 and 2i+2 (a leaf is -mode)
const VP8_BMODE_TREE = (-B_DC_PRED, 1, -B_TM_PRED, 2, -B_VE_PRED, 3, 4, 6, -B_HE_PRED, 5, -B_RD_PRED, -B_VR_PRED,
                        -B_LD_PRED, 7, -B_VL_PRED, 8, -B_HD_PRED, -B_HU_PRED)

mutable struct BoolDecoder
    data::Vector{UInt8}
    pos::Int            # next byte (1-based)
    stop::Int           # last byte
    value::UInt32
    range::UInt32
    bit_count::Int
end
function BoolDecoder(d::AbstractVector{UInt8}, start::Int, stop::Int)
    bd = BoolDecoder(d isa Vector{UInt8} ? d : Vector{UInt8}(d), start, stop, 0, 255, 0)
    bd.value = UInt32(vp8_next_byte!(bd)) << 8 | UInt32(vp8_next_byte!(bd))
    bd
end
@inline function vp8_next_byte!(bd::BoolDecoder)
    bd.pos > bd.stop && (bd.pos += 1; return 0x00)          # (past the end: zeros, as libwebp)
    b = bd.data[bd.pos]
    bd.pos += 1
    b
end
@inline function vp8_bool!(bd::BoolDecoder, prob::Integer)
    split = UInt32(1) + (((bd.range - UInt32(1)) * UInt32(prob)) >> 8)
    bigsplit = split << 8
    if bd.value >= bigsplit
        b = 1
        bd.range -= split
        bd.value -= bigsplit
    else
        b = 0
        bd.range = split
    end
    while bd.range < 128
        bd.value <<= 1
        bd.range <<= 1
        bd.bit_count += 1
        if bd.bit_count == 8
            bd.bit_count = 0
            bd.value |= UInt32(vp8_next_byte!(bd))
        end
    end
    b
end
@inline function vp8_literal!(bd::BoolDecoder, n::Integer)
    v = 0
    for _ in 1:n
        v = (v << 1) | vp8_bool!(bd, 128)
    end
    v
end
vp8_signed_literal!(bd::BoolDecoder, n::Integer) = (v = vp8_literal!(bd, n); vp8_bool!(bd, 128) == 1 ? -v : v)
vp8_optional_signed!(bd::BoolDecoder, n::Integer) = vp8_bool!(bd, 128) == 1 ? vp8_signed_literal!(bd, n) : 0

@inline vp8_prob_index(t::Int, b::Int, c::Int) = ((t * 8 + b) * 3 + c) * 11

# a macroblock's modes and coefficients
mutable struct VP8MacroBlock
    is_i4x4::Bool
    ymode::Int
    imodes::Vector{Int}          # the 16 4×4 modes
    uvmode::Int
    segment::Int
    skip::Bool
    coeffs::Vector{Int}          # 25 blocks × 16 (16 Y, 4 U, 4 V; the Y2's are folded into the Y DCs)
    nonzero::Bool
end

struct VP8Filter
    limit::Int
    ilevel::Int
    hev::Int
    inner::Bool
end

@inline vp8_clip255(v::Int) = v < 0 ? 0 : v > 255 ? 255 : v

function vp8_get_large_value(bd::BoolDecoder, p::Vector{UInt8}, o::Int)
    if vp8_bool!(bd, p[o+4]) == 0
        return vp8_bool!(bd, p[o+5]) == 0 ? 2 : 3 + vp8_bool!(bd, p[o+6])
    elseif vp8_bool!(bd, p[o+7]) == 0
        if vp8_bool!(bd, p[o+8]) == 0
            return 5 + vp8_bool!(bd, 159)
        end
        v = 7 + 2 * vp8_bool!(bd, 165)
        return v + vp8_bool!(bd, 145)
    else
        bit1 = vp8_bool!(bd, p[o+9])
        bit0 = vp8_bool!(bd, p[o+10+bit1])
        cat = 2bit1 + bit0
        v = 0
        for pr in VP8_CAT_PROBS[cat+1]
            v = 2v + vp8_bool!(bd, pr)
        end
        return v + 3 + (8 << cat)
    end
end

"Read one block's coefficients (dequantized, in raster order) into `out` at `off`; returns the index after the last read."
function vp8_get_coeffs!(bd::BoolDecoder, probs::Vector{UInt8}, t::Int, ctx::Int, dc::Int, ac::Int, n::Int,
                         out::Vector{Int}, off::Int)
    o = vp8_prob_index(t, VP8_BANDS[n+1], ctx)
    while n < 16
        vp8_bool!(bd, probs[o+1]) == 0 && return n                     # end of block
        while vp8_bool!(bd, probs[o+2]) == 0                            # a zero
            n += 1
            n == 16 && return 16
            o = vp8_prob_index(t, VP8_BANDS[n+1], 0)
        end
        if vp8_bool!(bd, probs[o+3]) == 0
            v = 1
            o = vp8_prob_index(t, VP8_BANDS[n+2], 1)
        else
            v = vp8_get_large_value(bd, probs, o)
            o = vp8_prob_index(t, VP8_BANDS[n+2], 2)
        end
        vp8_bool!(bd, 128) == 1 && (v = -v)
        out[off + VP8_ZIGZAG[n+1] + 1] = v * (n > 0 ? ac : dc)
        n += 1
    end
    16
end

# --- transforms -----------------------------------------------------------------------------------------------------

@inline vp8_mul1(a::Int) = ((a * 20091) >> 16) + a
@inline vp8_mul2(a::Int) = (a * 35468) >> 16

"Add the inverse DCT of 16 coefficients (at `c[co+1:co+16]`) to the 4×4 block at `buf[bo]` (stride `st`)."
function vp8_idct_add!(buf::Vector{UInt8}, bo::Int, st::Int, c::Vector{Int}, co::Int)
    # (the columns' pass in a tuple: no array made for each block)
    t = ntuple(Val(16)) do k
        i = (k - 1) >> 2; r = (k - 1) & 3
        @inbounds c0 = c[co+i+1]; @inbounds c1 = c[co+i+5]; @inbounds c2 = c[co+i+9]; @inbounds c3 = c[co+i+13]
        r == 0 ? (c0 + c2) + (vp8_mul1(c1) + vp8_mul2(c3)) : r == 1 ? (c0 - c2) + (vp8_mul2(c1) - vp8_mul1(c3)) :
        r == 2 ? (c0 - c2) - (vp8_mul2(c1) - vp8_mul1(c3)) : (c0 + c2) - (vp8_mul1(c1) + vp8_mul2(c3))
    end
    @inbounds for i in 0:3
        dc = t[i+1] + 4
        a = dc + t[i+9]
        b = dc - t[i+9]
        cc = vp8_mul2(t[i+5]) - vp8_mul1(t[i+13])
        d = vp8_mul1(t[i+5]) + vp8_mul2(t[i+13])
        p = bo + i * st
        buf[p] = UInt8(vp8_clip255(Int(buf[p]) + ((a + d) >> 3)))
        buf[p+1] = UInt8(vp8_clip255(Int(buf[p+1]) + ((b + cc) >> 3)))
        buf[p+2] = UInt8(vp8_clip255(Int(buf[p+2]) + ((b - cc) >> 3)))
        buf[p+3] = UInt8(vp8_clip255(Int(buf[p+3]) + ((a - d) >> 3)))
    end
end

"The inverse WHT of the Y2 block `y2` into the DC of each of the 16 Y blocks in `c`."
function vp8_iwht!(c::Vector{Int}, y2::Vector{Int})
    # (t[i+1], t[i+5], t[i+9], t[i+13]: column i's a0 + a1, a3 + a2, a0 - a1, a3 - a2; in a tuple)
    t = ntuple(Val(16)) do k
        r = (k - 1) >> 2; i = (k - 1) & 3
        @inbounds a0 = y2[i+1] + y2[i+13]; @inbounds a1 = y2[i+5] + y2[i+9]
        @inbounds a2 = y2[i+5] - y2[i+9]; @inbounds a3 = y2[i+1] - y2[i+13]
        r == 0 ? a0 + a1 : r == 1 ? a3 + a2 : r == 2 ? a0 - a1 : a3 - a2
    end
    @inbounds for i in 0:3
        dc = t[4i+1] + 3
        a0 = dc + t[4i+4]; a1 = t[4i+2] + t[4i+3]
        a2 = t[4i+2] - t[4i+3]; a3 = dc - t[4i+4]
        c[(4i+0)*16+1] = (a0 + a1) >> 3
        c[(4i+1)*16+1] = (a3 + a2) >> 3
        c[(4i+2)*16+1] = (a0 - a1) >> 3
        c[(4i+3)*16+1] = (a3 - a2) >> 3
    end
end

# --- prediction (on a work buffer with a border: row -1 above, column -1 to the left, as libwebp's) ------------------

@inline avg3(a, b, c) = (Int(a) + 2Int(b) + Int(c) + 2) >> 2
@inline avg2(a, b) = (Int(a) + Int(b) + 1) >> 1

function vp8_predict16!(b::Vector{UInt8}, o::Int, st::Int, mode::Int, size::Int, mb_x::Int, mb_y::Int)
    if mode == B_DC_PRED
        s = 0
        sh = size == 16 ? 3 : 2
        if mb_x > 0 && mb_y > 0
            for i in 0:(size - 1)
                s += Int(b[o - st + i]) + Int(b[o + i * st - 1])
            end
            v = (s + size) >> (sh + 2)
        elseif mb_y > 0
            for i in 0:(size - 1); s += b[o - st + i]; end
            v = (s + (size >> 1)) >> (sh + 1)
        elseif mb_x > 0
            for i in 0:(size - 1); s += b[o + i * st - 1]; end
            v = (s + (size >> 1)) >> (sh + 1)
        else
            v = 0x80
        end
        for y in 0:(size - 1), x in 0:(size - 1)
            b[o + y * st + x] = UInt8(v)
        end
    elseif mode == B_TM_PRED
        tl = Int(b[o - st - 1])
        for y in 0:(size - 1)
            l = Int(b[o + y * st - 1])
            for x in 0:(size - 1)
                b[o + y * st + x] = UInt8(vp8_clip255(Int(b[o - st + x]) + l - tl))
            end
        end
    elseif mode == B_VE_PRED
        for y in 0:(size - 1), x in 0:(size - 1)
            b[o + y * st + x] = b[o - st + x]
        end
    else                                              # H
        for y in 0:(size - 1)
            l = b[o + y * st - 1]
            for x in 0:(size - 1)
                b[o + y * st + x] = l
            end
        end
    end
end

function vp8_predict4!(b::Vector{UInt8}, o::Int, st::Int, mode::Int)
    top(i) = Int(b[o - st + i])                      # i = -1 is the top-left
    left(j) = Int(b[o + j * st - 1])
    set!(x, y, v) = (b[o + y * st + x] = UInt8(v))
    if mode == B_DC_PRED
        s = 4
        for i in 0:3
            s += top(i) + left(i)
        end
        for y in 0:3, x in 0:3; set!(x, y, s >> 3); end
    elseif mode == B_TM_PRED
        tl = top(-1)
        for y in 0:3, x in 0:3; set!(x, y, vp8_clip255(top(x) + left(y) - tl)); end
    elseif mode == B_VE_PRED
        vals = (avg3(top(-1), top(0), top(1)), avg3(top(0), top(1), top(2)), avg3(top(1), top(2), top(3)), avg3(top(2), top(3), top(4)))
        for y in 0:3, x in 0:3; set!(x, y, vals[x+1]); end
    elseif mode == B_HE_PRED
        A = top(-1); B = left(0); C = left(1); D = left(2); E = left(3)
        rows = (avg3(A, B, C), avg3(B, C, D), avg3(C, D, E), avg3(D, E, E))
        for y in 0:3, x in 0:3; set!(x, y, rows[y+1]); end
    elseif mode == B_RD_PRED
        I = left(0); J = left(1); K = left(2); L = left(3); X = top(-1); A = top(0); B = top(1); C = top(2); D = top(3)
        set!(0, 3, avg3(J, K, L))
        v = avg3(I, J, K); set!(1, 3, v); set!(0, 2, v)
        v = avg3(X, I, J); set!(2, 3, v); set!(1, 2, v); set!(0, 1, v)
        v = avg3(A, X, I); set!(3, 3, v); set!(2, 2, v); set!(1, 1, v); set!(0, 0, v)
        v = avg3(B, A, X); set!(3, 2, v); set!(2, 1, v); set!(1, 0, v)
        v = avg3(C, B, A); set!(3, 1, v); set!(2, 0, v)
        set!(3, 0, avg3(D, C, B))
    elseif mode == B_LD_PRED
        A = top(0); B = top(1); C = top(2); D = top(3); E = top(4); F = top(5); G = top(6); H = top(7)
        set!(0, 0, avg3(A, B, C))
        v = avg3(B, C, D); set!(1, 0, v); set!(0, 1, v)
        v = avg3(C, D, E); set!(2, 0, v); set!(1, 1, v); set!(0, 2, v)
        v = avg3(D, E, F); set!(3, 0, v); set!(2, 1, v); set!(1, 2, v); set!(0, 3, v)
        v = avg3(E, F, G); set!(3, 1, v); set!(2, 2, v); set!(1, 3, v)
        v = avg3(F, G, H); set!(3, 2, v); set!(2, 3, v)
        set!(3, 3, avg3(G, H, H))
    elseif mode == B_VR_PRED
        I = left(0); J = left(1); K = left(2); X = top(-1); A = top(0); B = top(1); C = top(2); D = top(3)
        v = avg2(X, A); set!(0, 0, v); set!(1, 2, v)
        v = avg2(A, B); set!(1, 0, v); set!(2, 2, v)
        v = avg2(B, C); set!(2, 0, v); set!(3, 2, v)
        set!(3, 0, avg2(C, D))
        set!(0, 3, avg3(K, J, I))
        set!(0, 2, avg3(J, I, X))
        v = avg3(I, X, A); set!(0, 1, v); set!(1, 3, v)
        v = avg3(X, A, B); set!(1, 1, v); set!(2, 3, v)
        v = avg3(A, B, C); set!(2, 1, v); set!(3, 3, v)
        set!(3, 1, avg3(B, C, D))
    elseif mode == B_VL_PRED
        A = top(0); B = top(1); C = top(2); D = top(3); E = top(4); F = top(5); G = top(6); H = top(7)
        set!(0, 0, avg2(A, B))
        v = avg2(B, C); set!(1, 0, v); set!(0, 2, v)
        v = avg2(C, D); set!(2, 0, v); set!(1, 2, v)
        v = avg2(D, E); set!(3, 0, v); set!(2, 2, v)
        set!(0, 1, avg3(A, B, C))
        v = avg3(B, C, D); set!(1, 1, v); set!(0, 3, v)
        v = avg3(C, D, E); set!(2, 1, v); set!(1, 3, v)
        v = avg3(D, E, F); set!(3, 1, v); set!(2, 3, v)
        set!(3, 2, avg3(E, F, G))
        set!(3, 3, avg3(F, G, H))
    elseif mode == B_HD_PRED
        I = left(0); J = left(1); K = left(2); L = left(3); X = top(-1); A = top(0); B = top(1); C = top(2)
        v = avg2(I, X); set!(0, 0, v); set!(2, 1, v)
        v = avg2(J, I); set!(0, 1, v); set!(2, 2, v)
        v = avg2(K, J); set!(0, 2, v); set!(2, 3, v)
        set!(0, 3, avg2(L, K))
        set!(3, 0, avg3(A, B, C))
        set!(2, 0, avg3(X, A, B))
        v = avg3(I, X, A); set!(1, 0, v); set!(3, 1, v)
        v = avg3(J, I, X); set!(1, 1, v); set!(3, 2, v)
        v = avg3(K, J, I); set!(1, 2, v); set!(3, 3, v)
        set!(1, 3, avg3(L, K, J))
    else                                              # HU
        I = left(0); J = left(1); K = left(2); L = left(3)
        set!(0, 0, avg2(I, J))
        v = avg2(J, K); set!(2, 0, v); set!(0, 1, v)
        v = avg2(K, L); set!(2, 1, v); set!(0, 2, v)
        set!(1, 0, avg3(I, J, K))
        v = avg3(J, K, L); set!(3, 0, v); set!(1, 1, v)
        v = avg3(K, L, L); set!(3, 1, v); set!(1, 2, v)
        set!(3, 2, L); set!(2, 2, L); set!(0, 3, L); set!(1, 3, L); set!(2, 3, L); set!(3, 3, L)
    end
end

# --- the loop filter --------------------------------------------------------------------------------------------------

@inline sclip1(v::Int) = v < -128 ? -128 : v > 127 ? 127 : v
@inline sclip2(v::Int) = v < -16 ? -16 : v > 15 ? 15 : v
@inline function do_filter2!(p::Vector{UInt8}, i::Int, s::Int)
    p1 = Int(p[i-2s]); p0 = Int(p[i-s]); q0 = Int(p[i]); q1 = Int(p[i+s])
    a = 3 * (q0 - p0) + sclip1(p1 - q1)
    a1 = sclip2((a + 4) >> 3); a2 = sclip2((a + 3) >> 3)
    p[i-s] = UInt8(vp8_clip255(p0 + a2)); p[i] = UInt8(vp8_clip255(q0 - a1))
end
@inline function do_filter4!(p::Vector{UInt8}, i::Int, s::Int)
    p1 = Int(p[i-2s]); p0 = Int(p[i-s]); q0 = Int(p[i]); q1 = Int(p[i+s])
    a = 3 * (q0 - p0)
    a1 = sclip2((a + 4) >> 3); a2 = sclip2((a + 3) >> 3); a3 = (a1 + 1) >> 1
    p[i-2s] = UInt8(vp8_clip255(p1 + a3)); p[i-s] = UInt8(vp8_clip255(p0 + a2))
    p[i] = UInt8(vp8_clip255(q0 - a1)); p[i+s] = UInt8(vp8_clip255(q1 - a3))
end
@inline function do_filter6!(p::Vector{UInt8}, i::Int, s::Int)
    p2 = Int(p[i-3s]); p1 = Int(p[i-2s]); p0 = Int(p[i-s]); q0 = Int(p[i]); q1 = Int(p[i+s]); q2 = Int(p[i+2s])
    a = sclip1(3 * (q0 - p0) + sclip1(p1 - q1))
    a1 = (27a + 63) >> 7; a2 = (18a + 63) >> 7; a3 = (9a + 63) >> 7
    p[i-3s] = UInt8(vp8_clip255(p2 + a3)); p[i-2s] = UInt8(vp8_clip255(p1 + a2)); p[i-s] = UInt8(vp8_clip255(p0 + a1))
    p[i] = UInt8(vp8_clip255(q0 - a1)); p[i+s] = UInt8(vp8_clip255(q1 - a2)); p[i+2s] = UInt8(vp8_clip255(q2 - a3))
end
@inline hev(p, i, s, t) = abs(Int(p[i-2s]) - Int(p[i-s])) > t || abs(Int(p[i+s]) - Int(p[i])) > t
@inline needs_filter(p, i, s, t) = 4 * abs(Int(p[i-s]) - Int(p[i])) + abs(Int(p[i-2s]) - Int(p[i+s])) <= t
@inline function needs_filter2(p, i, s, t, it)
    4 * abs(Int(p[i-s]) - Int(p[i])) + abs(Int(p[i-2s]) - Int(p[i+s])) > t && return false
    abs(Int(p[i-4s]) - Int(p[i-3s])) <= it && abs(Int(p[i-3s]) - Int(p[i-2s])) <= it && abs(Int(p[i-2s]) - Int(p[i-s])) <= it &&
        abs(Int(p[i+3s]) - Int(p[i+2s])) <= it && abs(Int(p[i+2s]) - Int(p[i+s])) <= it && abs(Int(p[i+s]) - Int(p[i])) <= it
end
# along an edge: `hs` steps across it, `vs` along it
function simple_filter!(p, i, hs, vs, n, thresh)
    t2 = 2thresh + 1
    for k in 0:(n - 1)
        j = i + k * vs
        needs_filter(p, j, hs, t2) && do_filter2!(p, j, hs)
    end
end
function filter_loop!(p, i, hs, vs, n, thresh, ithresh, hev_t, edge::Bool)
    t2 = 2thresh + 1
    for k in 0:(n - 1)
        j = i + k * vs
        if needs_filter2(p, j, hs, t2, ithresh)
            if hev(p, j, hs, hev_t)
                do_filter2!(p, j, hs)
            elseif edge
                do_filter6!(p, j, hs)
            else
                do_filter4!(p, j, hs)
            end
        end
    end
end

# --- decoding ---------------------------------------------------------------------------------------------------------

"""
    decode_vp8(bytes) -> (y, u, v, width, height)

Decode a VP8 key frame: the planes (Y with stride `16 * mb_w`, U and V with `8 * mb_w`).
"""
function decode_vp8(d::AbstractVector{UInt8})
    data = d isa Vector{UInt8} ? d : Vector{UInt8}(d)
    length(data) >= 10 || throw(ImageDecodeError("VP8: too short"))
    bits = Int(data[1]) | Int(data[2]) << 8 | Int(data[3]) << 16
    bits & 1 == 0 || throw(ImageDecodeError("VP8: not a key frame"))
    ((bits >> 1) & 7) > 3 && throw(ImageDecodeError("VP8: an unknown profile"))
    part0 = bits >> 5
    data[4:6] == [0x9d, 0x01, 0x2a] || throw(ImageDecodeError("VP8: a bad start code"))
    width = (Int(data[7]) | Int(data[8]) << 8) & 0x3fff
    height = (Int(data[9]) | Int(data[10]) << 8) & 0x3fff
    (width > 0 && height > 0) || throw(ImageDecodeError("VP8: a zero size"))
    10 + part0 <= length(data) || throw(ImageDecodeError("VP8: truncated"))
    bd = BoolDecoder(data, 11, 10 + part0)
    vp8_literal!(bd, 1); vp8_literal!(bd, 1)              # colour space, clamping
    # segmentation
    use_segment = vp8_bool!(bd, 128) == 1
    update_map = false
    absolute = false
    seg_quant = zeros(Int, 4); seg_filter = zeros(Int, 4)
    seg_probs = fill(255, 3)
    if use_segment
        update_map = vp8_bool!(bd, 128) == 1
        if vp8_bool!(bd, 128) == 1                        # update the segments' data
            absolute = vp8_bool!(bd, 128) == 1
            for s in 1:4; seg_quant[s] = vp8_optional_signed!(bd, 7); end
            for s in 1:4; seg_filter[s] = vp8_optional_signed!(bd, 6); end
        end
        if update_map
            for s in 1:3; seg_probs[s] = vp8_bool!(bd, 128) == 1 ? vp8_literal!(bd, 8) : 255; end
        end
    end
    simple = vp8_literal!(bd, 1) == 1
    level = vp8_literal!(bd, 6)
    sharpness = vp8_literal!(bd, 3)
    use_lf_delta = vp8_literal!(bd, 1) == 1
    ref_lf_delta = zeros(Int, 4); mode_lf_delta = zeros(Int, 4)
    if use_lf_delta && vp8_literal!(bd, 1) == 1
        for i in 1:4; ref_lf_delta[i] = vp8_optional_signed!(bd, 6); end
        for i in 1:4; mode_lf_delta[i] = vp8_optional_signed!(bd, 6); end
    end
    filter_type = level == 0 ? 0 : simple ? 1 : 2
    # the token partitions
    nparts = 1 << vp8_literal!(bd, 2)
    pstart = 11 + part0
    sizes_at = pstart
    pstart += 3 * (nparts - 1)
    pstart <= length(data) + 1 || throw(ImageDecodeError("VP8: truncated partitions"))
    parts = BoolDecoder[]
    for p in 1:nparts
        if p < nparts
            o = sizes_at + 3 * (p - 1)
            sz = Int(data[o]) | Int(data[o+1]) << 8 | Int(data[o+2]) << 16
        else
            sz = length(data) - pstart + 1
        end
        stop = min(pstart + sz - 1, length(data))
        push!(parts, BoolDecoder(data, pstart, stop))
        pstart += sz
    end
    # quantizers
    base_q = vp8_literal!(bd, 7)
    dqy1_dc = vp8_optional_signed!(bd, 4); dqy2_dc = vp8_optional_signed!(bd, 4); dqy2_ac = vp8_optional_signed!(bd, 4)
    dquv_dc = vp8_optional_signed!(bd, 4); dquv_ac = vp8_optional_signed!(bd, 4)
    quant = Vector{NTuple{6,Int}}(undef, 4)
    for s in 1:4
        q = use_segment ? (absolute ? seg_quant[s] : seg_quant[s] + base_q) : base_q
        y2ac = (Int(VP8_AC_TABLE[clamp(q + dqy2_ac, 0, 127)+1]) * 101581) >> 16
        quant[s] = (Int(VP8_DC_TABLE[clamp(q + dqy1_dc, 0, 127)+1]), Int(VP8_AC_TABLE[clamp(q, 0, 127)+1]),
                    Int(VP8_DC_TABLE[clamp(q + dqy2_dc, 0, 127)+1]) * 2, max(y2ac, 8),
                    Int(VP8_DC_TABLE[clamp(q + dquv_dc, 0, 117)+1]), Int(VP8_AC_TABLE[clamp(q + dquv_ac, 0, 127)+1]))
    end
    vp8_literal!(bd, 1)                                   # refresh the probabilities (a key frame: no matter)
    probs = copy(VP8_DEFAULT_COEFF_PROBS)
    for i in 1:length(probs)
        vp8_bool!(bd, VP8_COEFF_UPDATE_PROBS[i]) == 1 && (probs[i] = UInt8(vp8_literal!(bd, 8)))
    end
    use_skip = vp8_literal!(bd, 1) == 1
    skip_p = use_skip ? vp8_literal!(bd, 8) : 0
    # the filter strengths of each segment, 16×16 or 4×4
    fstrengths = Matrix{VP8Filter}(undef, 4, 2)
    for s in 1:4, i4 in 0:1
        base = use_segment ? (absolute ? seg_filter[s] : seg_filter[s] + level) : level
        lv = base
        if use_lf_delta
            lv += ref_lf_delta[1]
            i4 == 1 && (lv += mode_lf_delta[1])
        end
        lv = clamp(lv, 0, 63)
        if lv > 0
            il = lv
            if sharpness > 0
                il >>= sharpness > 4 ? 2 : 1
                il > 9 - sharpness && (il = 9 - sharpness)
            end
            il < 1 && (il = 1)
            fstrengths[s, i4+1] = VP8Filter(2lv + il, il, lv >= 40 ? 2 : lv >= 15 ? 1 : 0, i4 == 1)
        else
            fstrengths[s, i4+1] = VP8Filter(0, 0, 0, i4 == 1)
        end
    end

    mb_w = cld(width, 16); mb_h = cld(height, 16)
    ys = 16mb_w; uvs = 8mb_w
    # the planes, with a border of one row above and one column left (and 4 more columns right for the 4×4 top-right)
    Y = fill(0x00, (ys + 5) * (16mb_h + 1)); U = fill(0x00, (uvs + 1) * (8mb_h + 1)); V = fill(0x00, (uvs + 1) * (8mb_h + 1))
    yst = ys + 5; cst = uvs + 1
    # (prediction reads unfiltered samples: the macroblock's work blocks, and the top and left samples kept from them)
    top_y = fill(0x00, ys); top_u = fill(0x00, uvs); top_v = fill(0x00, uvs)
    intra_t = fill(B_DC_PRED, 4mb_w)
    filters = Matrix{VP8Filter}(undef, mb_w, mb_h)
    nz_top = zeros(Int, mb_w, 9)               # 4 Y, 2 U, 2 V, the Y2 (DC)
    coeffs = zeros(Int, 384)
    y2 = zeros(Int, 16)
    yb = fill(0x00, 22 * 17); ub = fill(0x00, 10 * 9); vb = fill(0x00, 10 * 9)
    left_y = fill(0x00, 17); left_u = fill(0x00, 9); left_v = fill(0x00, 9)    # [1] is the top-left
    for mb_y in 0:(mb_h - 1)
        tbd = parts[(mb_y & (nparts - 1)) + 1]
        intra_l = fill(B_DC_PRED, 4)
        nz_left = zeros(Int, 9)
        for mb_x in 0:(mb_w - 1)
            # --- the modes (first partition)
            segment = update_map ? (vp8_bool!(bd, seg_probs[1]) == 0 ? vp8_bool!(bd, seg_probs[2]) : 2 + vp8_bool!(bd, seg_probs[3])) : 0
            skip = use_skip ? vp8_bool!(bd, skip_p) == 1 : false
            is_i4x4 = vp8_bool!(bd, 145) == 0
            imodes = zeros(Int, 16)
            ymode = B_DC_PRED
            if !is_i4x4
                ymode = vp8_bool!(bd, 156) == 1 ? (vp8_bool!(bd, 128) == 1 ? B_TM_PRED : B_HE_PRED) :
                                                   (vp8_bool!(bd, 163) == 1 ? B_VE_PRED : B_DC_PRED)
                for k in 1:4
                    intra_t[4mb_x + k] = ymode
                    intra_l[k] = ymode
                end
            else
                for y in 0:3
                    l = intra_l[y+1]
                    for x in 0:3
                        t = intra_t[4mb_x + x + 1]
                        po = (t * 10 + l) * 9
                        i = VP8_BMODE_TREE[vp8_bool!(bd, VP8_KF_BMODE_PROBS[po+1])+1]
                        while i > 0
                            i = VP8_BMODE_TREE[2i + vp8_bool!(bd, VP8_KF_BMODE_PROBS[po+i+1])+1]
                        end
                        l = -i
                        intra_t[4mb_x + x + 1] = l
                        imodes[4y + x + 1] = l
                    end
                    intra_l[y+1] = l
                end
            end
            uvmode = vp8_bool!(bd, 142) == 0 ? B_DC_PRED : vp8_bool!(bd, 114) == 0 ? B_VE_PRED :
                     vp8_bool!(bd, 183) == 0 ? B_HE_PRED : B_TM_PRED
            # --- the coefficients (the row's token partition)
            fill!(coeffs, 0)
            q = quant[segment+1]
            nonzero = false
            if !skip
                first = 0
                if !is_i4x4
                    fill!(y2, 0)
                    ctx = nz_top[mb_x+1, 9] + nz_left[9]
                    nz = vp8_get_coeffs!(tbd, probs, 1, ctx, q[3], q[4], 0, y2, 0)
                    nz_top[mb_x+1, 9] = nz_left[9] = nz > 0 ? 1 : 0
                    vp8_iwht!(coeffs, y2)
                    first = 1
                end
                ac_type = is_i4x4 ? 3 : 0
                for y in 0:3
                    for x in 0:3
                        ctx = nz_left[y+1] + nz_top[mb_x+1, x+1]
                        nz = vp8_get_coeffs!(tbd, probs, ac_type, ctx, q[1], q[2], first, coeffs, (4y + x) * 16)
                        f = nz > first ? 1 : 0
                        nz_left[y+1] = f; nz_top[mb_x+1, x+1] = f
                    end
                end
                for (ch, base) in ((0, 16), (2, 20))
                    for y in 0:1, x in 0:1
                        ctx = nz_left[5 + ch + y] + nz_top[mb_x+1, 5 + ch + x]
                        nz = vp8_get_coeffs!(tbd, probs, 2, ctx, q[5], q[6], 0, coeffs, (base + 2y + x) * 16)
                        f = nz > 0 ? 1 : 0
                        nz_left[5 + ch + y] = f; nz_top[mb_x+1, 5 + ch + x] = f
                    end
                end
                nonzero = any(!=(0), coeffs)
            else
                for k in 1:8
                    nz_left[k] = 0; nz_top[mb_x+1, k] = 0
                end
                is_i4x4 || (nz_left[9] = 0; nz_top[mb_x+1, 9] = 0)
            end
            filter_type > 0 && (filters[mb_x+1, mb_y+1] = (fs = fstrengths[segment+1, is_i4x4+1];
                                                         VP8Filter(fs.limit, fs.ilevel, fs.hev, fs.inner || nonzero)))
            # --- reconstruction, in work blocks with a border (top row, left column, top-right), as libwebp's
            ybs = 21; cbs = 9
            # Y: row 0 is the top border, column 1 the left border; the block's pixel (x, y) is at (y+1)*ybs + x + 2
            yo = ybs + 2
            for j in 0:15
                yb[yo + j * ybs - 1] = mb_x == 0 ? 0x81 : left_y[j+2]
            end
            if mb_y == 0
                for i in -1:19; yb[yo - ybs + i] = 0x7f; end
            else
                yb[yo - ybs - 1] = mb_x == 0 ? 0x81 : left_y[1]
                for i in 0:15; yb[yo - ybs + i] = top_y[16mb_x + i + 1]; end
            end
            co = cbs + 2
            for (cb, lc, tc) in ((ub, left_u, top_u), (vb, left_v, top_v))
                for j in 0:7
                    cb[co + j * cbs - 1] = mb_x == 0 ? 0x81 : lc[j+2]
                end
                if mb_y == 0
                    for i in -1:7; cb[co - cbs + i] = 0x7f; end
                else
                    cb[co - cbs - 1] = mb_x == 0 ? 0x81 : lc[1]
                    for i in 0:7; cb[co - cbs + i] = tc[8mb_x + i + 1]; end
                end
            end
            if is_i4x4
                # the top-right of the macroblock, for the 4×4 blocks on its right: the next one's top, or repeated
                if mb_y > 0
                    for i in 16:19
                        yb[yo - ybs + i] = mb_x >= mb_w - 1 ? top_y[16mb_x + 16] : top_y[16mb_x + i + 1]
                    end
                end
                for r in (3, 7, 11), i in 16:19
                    yb[yo + r * ybs + i] = yb[yo - ybs + i]
                end
                for n in 0:15
                    bo = yo + (n >> 2) * 4 * ybs + (n & 3) * 4
                    vp8_predict4!(yb, bo, ybs, imodes[n+1])
                    vp8_idct_add!(yb, bo, ybs, coeffs, n * 16)
                end
            else
                vp8_predict16!(yb, yo, ybs, ymode, 16, mb_x, mb_y)
                if !skip
                    for n in 0:15
                        vp8_idct_add!(yb, yo + (n >> 2) * 4 * ybs + (n & 3) * 4, ybs, coeffs, n * 16)
                    end
                end
            end
            for (cb, base) in ((ub, 16), (vb, 20))
                vp8_predict16!(cb, co, cbs, uvmode, 8, mb_x, mb_y)
                for k in 0:3
                    vp8_idct_add!(cb, co + (k >> 1) * 4 * cbs + (k & 1) * 4, cbs, coeffs, (base + k) * 16)
                end
            end
            # the left samples for the next macroblock, the top ones for the next row (unfiltered)
            left_y[1] = mb_y == 0 ? 0x7f : yb[yo - ybs + 15]
            for j in 0:15; left_y[j+2] = yb[yo + j * ybs + 15]; end
            left_u[1] = mb_y == 0 ? 0x7f : ub[co - cbs + 7]; left_v[1] = mb_y == 0 ? 0x7f : vb[co - cbs + 7]
            for j in 0:7
                left_u[j+2] = ub[co + j * cbs + 7]; left_v[j+2] = vb[co + j * cbs + 7]
            end
            for i in 0:15; top_y[16mb_x + i + 1] = yb[yo + 15ybs + i]; end
            for i in 0:7
                top_u[8mb_x + i + 1] = ub[co + 7cbs + i]; top_v[8mb_x + i + 1] = vb[co + 7cbs + i]
            end
            # into the planes
            for j in 0:15, i in 0:15
                Y[(16mb_y + j) * yst + 16mb_x + i + 1] = yb[yo + j * ybs + i]
            end
            for j in 0:7, i in 0:7
                U[(8mb_y + j) * cst + 8mb_x + i + 1] = ub[co + j * cbs + i]
                V[(8mb_y + j) * cst + 8mb_x + i + 1] = vb[co + j * cbs + i]
            end
        end
    end
    # the loop filter, macroblock by macroblock in order
    if filter_type > 0
        for mb_y in 0:(mb_h - 1), mb_x in 0:(mb_w - 1)
            f = filters[mb_x+1, mb_y+1]
            f.limit == 0 && continue
            yo = 16mb_y * yst + 16mb_x + 1
            if filter_type == 1
                mb_x > 0 && simple_filter!(Y, yo, 1, yst, 16, f.limit + 4)
                f.inner && for k in 1:3; simple_filter!(Y, yo + 4k, 1, yst, 16, f.limit); end
                mb_y > 0 && simple_filter!(Y, yo, yst, 1, 16, f.limit + 4)
                f.inner && for k in 1:3; simple_filter!(Y, yo + 4k * yst, yst, 1, 16, f.limit); end
            else
                uo = 8mb_y * cst + 8mb_x + 1
                if mb_x > 0
                    filter_loop!(Y, yo, 1, yst, 16, f.limit + 4, f.ilevel, f.hev, true)
                    filter_loop!(U, uo, 1, cst, 8, f.limit + 4, f.ilevel, f.hev, true)
                    filter_loop!(V, uo, 1, cst, 8, f.limit + 4, f.ilevel, f.hev, true)
                end
                if f.inner
                    for k in 1:3; filter_loop!(Y, yo + 4k, 1, yst, 16, f.limit, f.ilevel, f.hev, false); end
                    filter_loop!(U, uo + 4, 1, cst, 8, f.limit, f.ilevel, f.hev, false)
                    filter_loop!(V, uo + 4, 1, cst, 8, f.limit, f.ilevel, f.hev, false)
                end
                if mb_y > 0
                    filter_loop!(Y, yo, yst, 1, 16, f.limit + 4, f.ilevel, f.hev, true)
                    filter_loop!(U, uo, cst, 1, 8, f.limit + 4, f.ilevel, f.hev, true)
                    filter_loop!(V, uo, cst, 1, 8, f.limit + 4, f.ilevel, f.hev, true)
                end
                if f.inner
                    for k in 1:3; filter_loop!(Y, yo + 4k * yst, yst, 1, 16, f.limit, f.ilevel, f.hev, false); end
                    filter_loop!(U, uo + 4cst, cst, 1, 8, f.limit, f.ilevel, f.hev, false)
                    filter_loop!(V, uo + 4cst, cst, 1, 8, f.limit, f.ilevel, f.hev, false)
                end
            end
        end
    end
    # the planes cropped to the picture
    cw = cld(width, 2); ch = cld(height, 2)
    yp = Vector{UInt8}(undef, width * height)
    for j in 0:(height - 1), i in 0:(width - 1)
        yp[j * width + i + 1] = Y[j * yst + i + 1]
    end
    up = Vector{UInt8}(undef, cw * ch); vp = Vector{UInt8}(undef, cw * ch)
    for j in 0:(ch - 1), i in 0:(cw - 1)
        up[j * cw + i + 1] = U[j * cst + i + 1]; vp[j * cw + i + 1] = V[j * cst + i + 1]
    end
    yp, up, vp, width, height
end

# --- YUV to RGB (libwebp's fixed point, with its fancy upsampling of the chroma) ---------------------------------------

@inline yuv_mult_hi(v::Int, c::Int) = (v * c) >> 8
@inline yuv_clip8(v::Int) = (v & ~16383) == 0 ? v >> 6 : v < 0 ? 0 : 255
@inline yuv_to_r(y, v) = yuv_clip8(yuv_mult_hi(y, 19077) + yuv_mult_hi(v, 26149) - 14234)
@inline yuv_to_g(y, u, v) = yuv_clip8(yuv_mult_hi(y, 19077) - yuv_mult_hi(u, 6419) - yuv_mult_hi(v, 13320) + 8708)
@inline yuv_to_b(y, u) = yuv_clip8(yuv_mult_hi(y, 19077) + yuv_mult_hi(u, 33050) - 17685)

"An RGB raster from Y, U and V planes (U and V at half the size, rounded up)."
function yuv420_to_raster(yp::Vector{UInt8}, up::Vector{UInt8}, vp::Vector{UInt8}, w::Int, h::Int)
    cw = cld(w, 2); ch = cld(h, 2)
    out = Vector{UInt8}(undef, w * h * 3)
    urow = zeros(Int, w); vrow = zeros(Int, w)
    for r in 0:(h - 1)
        # the chroma rows near and far: row 0 the first's alone, an odd row 2k-1 between k-1 (near) and k, an even 2k
        # between k (near) and k-1
        if r == 0
            nr = 0; fr = 0
        elseif isodd(r)
            nr = (r - 1) >> 1; fr = min(nr + 1, ch - 1)
        else
            nr = r >> 1; fr = nr - 1
        end
        for (plane, row) in ((up, urow), (vp, vrow))
            N(x) = Int(plane[nr * cw + x + 1]); F(x) = Int(plane[fr * cw + x + 1])
            row[1] = (3N(0) + F(0) + 2) >> 2
            last_pair = (w - 1) >> 1
            for x in 1:last_pair
                a = N(x - 1); b = N(x); c = F(x - 1); d = F(x)
                s = a + b + c + d + 8
                row[2x] = (((s + 2 * (b + c)) >> 3) + a) >> 1
                row[2x+1] = (((s + 2 * (a + d)) >> 3) + b) >> 1
            end
            iseven(w) && (row[w] = (3N(last_pair) + F(last_pair) + 2) >> 2)
        end
        @inbounds for x in 0:(w - 1)
            yv = Int(yp[r * w + x + 1]); u = urow[x+1]; v = vrow[x+1]
            o = 3 * (r * w + x)
            out[o+1] = UInt8(yuv_to_r(yv, v)); out[o+2] = UInt8(yuv_to_g(yv, u, v)); out[o+3] = UInt8(yuv_to_b(yv, u))
        end
    end
    Raster(w, h, 3, out)
end
