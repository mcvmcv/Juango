# An AV1 encoder, for AVIF: a key frame (8, 10 or 12 bits; 4:2:0, 4:2:2, 4:4:4 or monochrome) with a reduced
# still-picture sequence header, or for the frames of an image sequence a full one, each frame after the first an inter
# frame from the one before (NEARESTMV, NEARMV, GLOBALMV and NEWMV from a motion search, or intra blocks). Blocks from
# 8×8 to 64×64, square and (at speed 5 and below) halves, chosen by a rate-distortion search; every intra prediction
# mode but filter intra, chroma from luma, and for screen content palettes and intra block copy (libaom's hash search);
# the largest transform for each block (DCT, the ADST combinations up to 16×16, and for screen content the identity,
# V_DCT and H_DCT); the deblocking filter at libaom's level, CDEF strengths chosen on the deblocked frame, and Wiener
# loop restoration fitted per 64×64 unit. `speed` (0-10) trims the search. The decoder's own prediction,
# dequantization, inverse transforms and filters reconstruct the blocks, so the encoder predicts from exactly what a
# decoder sees; the mode and transform trials estimate their distortion in the transform domain, and only the chosen
# ones are reconstructed.

# --- the bit writer for the headers ----------------------------------------------------------------------------------

mutable struct AV1BitWriter
    buf::Vector{UInt8}
    nbits::Int
end
AV1BitWriter() = AV1BitWriter(UInt8[], 0)

function av1e_put!(w::AV1BitWriter, v::Integer, n::Integer)
    for i in (n - 1):-1:0
        (w.nbits & 7) == 0 && push!(w.buf, 0x00)
        ((v >> i) & 1) == 1 && (w.buf[end] |= 0x80 >> (w.nbits & 7))
        w.nbits += 1
    end
    nothing
end
function av1e_trailing_bits!(w::AV1BitWriter)
    av1e_put!(w, 1, 1)
    while (w.nbits & 7) != 0
        av1e_put!(w, 0, 1)
    end
    nothing
end
function av1e_byte_align!(w::AV1BitWriter)
    while (w.nbits & 7) != 0
        av1e_put!(w, 0, 1)
    end
    nothing
end

function av1e_leb128(n::Integer)
    out = UInt8[]
    while true
        b = UInt8(n & 0x7f)
        n >>= 7
        n > 0 && (b |= 0x80)
        push!(out, b)
        n > 0 || break
    end
    out
end

"An OBU with a size field."
av1e_obu(obu_type::Integer, payload::Vector{UInt8}) = vcat(UInt8[UInt8(obu_type << 3) | 0x02], av1e_leb128(length(payload)), payload)

# --- the symbol (range) encoder: the inverse of the decoder's read_symbol, as libaom's od_ec_encode_q15 -------------

mutable struct AV1SymWriter
    low::Int64
    rng::Int64
    cnt::Int
    pre::Vector{UInt16}
    costmode::Bool
    bits::Float64
end
AV1SymWriter() = AV1SymWriter(0, 0x8000, -9, UInt16[], false, 0.0)

function av1e_normalize!(w::AV1SymWriter, low::Int64, rng::Int64)
    c = w.cnt
    d = 15 - av1_floorlog2(Int(rng))
    s = c + d
    if s >= 0
        c += 16
        m = (Int64(1) << c) - 1
        if s >= 8
            push!(w.pre, UInt16((low >> c) & 0xffff))
            low &= m
            c -= 8
            m >>= 8
        end
        push!(w.pre, UInt16((low >> c) & 0xffff))
        s = c + d - 24
        low &= m
    end
    w.low = low << d
    w.rng = rng << d
    w.cnt = s
    nothing
end

const AV1E_LOG2 = [i == 0 ? 0.0 : 15 - log2(i) for i in 0:32768]

"Encode symbol `s` of the `n`-symbol CDF at `cdf[off:off+n]` (or add its cost), and adapt the CDF."
@inline function av1e_symbol!(w::AV1SymWriter, cdf::Array{UInt16}, off::Int, n::Int, s::Int, adapt::Bool = true)
    @inbounds if w.costmode
        p = Int(cdf[off+s]) - (s > 0 ? Int(cdf[off+s-1]) : 0)
        w.bits += AV1E_LOG2[max(p, 1)+1]
        return nothing
    end
    av1e_symbol_write!(w, cdf, off, n, s, adapt)
end
@noinline function av1e_symbol_write!(w::AV1SymWriter, cdf::Array{UInt16}, off::Int, n::Int, s::Int, adapt::Bool)
    @inbounds begin
        fl = s > 0 ? 32768 - Int64(cdf[off+s-1]) : Int64(32768)
        fh = 32768 - Int64(cdf[off+s])
    end
    N = n - 1
    l = w.low
    r = w.rng
    if fl < 32768
        u = (((r >> 8) * (fl >> 6)) >> 1) + 4 * (N - (s - 1))
        v = (((r >> 8) * (fh >> 6)) >> 1) + 4 * (N - s)
        l += r - u
        r = u - v
    else
        r -= (((r >> 8) * (fh >> 6)) >> 1) + 4 * (N - s)
    end
    av1e_normalize!(w, l, r)
    if adapt
        @inbounds begin
            cnt = Int(cdf[off+n])
            rate = 3 + (cnt > 15) + (cnt > 31) + min(av1_floorlog2(n), 2)
            for i in 0:(n - 2)
                c = Int(cdf[off+i])
                cdf[off+i] = i >= s ? c + ((32768 - c) >> rate) : c - (c >> rate)
            end
            cdf[off+n] = cnt + (cnt < 32)
        end
    end
    nothing
end
@inline av1e_sym!(w::AV1SymWriter, cdf::Vector{UInt16}, n::Int, s::Int) = av1e_symbol!(w, cdf, 1, n, s)
@inline av1e_sym!(w::AV1SymWriter, cdf::Array{UInt16}, n::Int, s::Int, i::Int) =
    av1e_symbol!(w, cdf, (i - 1) * size(cdf, 1) + 1, n, s)
@inline av1e_sym!(w::AV1SymWriter, cdf::Array{UInt16}, n::Int, s::Int, i::Int, j::Int) =
    av1e_symbol!(w, cdf, ((j - 1) * size(cdf, 2) + (i - 1)) * size(cdf, 1) + 1, n, s)
@inline av1e_sym!(w::AV1SymWriter, cdf::Array{UInt16}, n::Int, s::Int, i::Int, j::Int, k::Int) =
    av1e_symbol!(w, cdf, (((k - 1) * size(cdf, 3) + (j - 1)) * size(cdf, 2) + (i - 1)) * size(cdf, 1) + 1, n, s)

const AV1E_BOOL_CDF = UInt16[16384, 32768, 0]
function av1e_bool!(w::AV1SymWriter, b::Integer)
    if w.costmode
        w.bits += 1.0
    else
        av1e_symbol!(w, AV1E_BOOL_CDF, 1, 2, Int(b), false)
    end
    nothing
end
function av1e_literal!(w::AV1SymWriter, v::Integer, n::Integer)
    for i in (n - 1):-1:0
        av1e_bool!(w, (v >> i) & 1)
    end
    nothing
end

"Flush the symbol encoder: the tile's bytes."
function av1e_done(w::AV1SymWriter)
    l = w.low
    c = w.cnt
    s = 10 + c
    m = Int64(0x3FFF)
    e = ((l + m) & ~m) | (m + 1)
    pre = copy(w.pre)
    if s > 0
        n = (Int64(1) << (c + 16)) - 1
        while true
            push!(pre, UInt16((e >> (c + 16)) & 0xffff))
            e &= n
            s -= 8
            c -= 8
            n >>= 8
            s > 0 || break
        end
    end
    out = Vector{UInt8}(undef, length(pre))
    carry = 0
    for i in length(pre):-1:1
        carry += Int(pre[i])
        out[i] = carry & 0xff
        carry >>= 8
    end
    out
end

# --- forward transforms: the inverses of the decoder's own integer transforms ---------------------------------------

function av1e_invert(M::Matrix{Float64})
    n = size(M, 1)
    A = hcat(copy(M), [i == j ? 1.0 : 0.0 for i in 1:n, j in 1:n])
    for col in 1:n
        p = col
        for r in (col + 1):n
            abs(A[r, col]) > abs(A[p, col]) && (p = r)
        end
        if p != col
            for k in 1:2n
                A[col, k], A[p, k] = A[p, k], A[col, k]
            end
        end
        pv = A[col, col]
        for k in 1:2n
            A[col, k] /= pv
        end
        for r in 1:n
            r == col && continue
            f = A[r, col]
            f == 0 && continue
            for k in 1:2n
                A[r, k] -= f * A[col, k]
            end
        end
    end
    A[:, (n + 1):2n]
end

"The forward 1-D transforms, [log2 size - 1][type + 1] (type 0 DCT, 1 ADST): the inverses of the decoder's."
function av1e_build_forward()
    d = AV1Decoder()
    mats = Vector{Vector{Matrix{Float64}}}()
    S = 1 << 16
    for n in 2:6
        N = 1 << n
        # (by AV1_COL_TX's index: DCT, ADST up to 16, the identity up to 32)
        row = Matrix{Float64}[]
        for t in 0:(n <= 5 ? 2 : 0)
            if t == 1 && n > 4
                push!(row, zeros(0, 0))
                continue
            end
            M = zeros(N, N)
            for k in 1:N
                fill!(d.T, 0)
                d.T[k] = S
                t == 0 ? av1_inverse_dct!(d, n, 48) : t == 1 ? av1_inverse_adst!(d, n, 48) : av1_inverse_identity!(d, n)
                for i in 1:N
                    M[i, k] = d.T[i] / S
                end
            end
            push!(row, av1e_invert(M))
        end
        push!(mats, row)
    end
    mats
end
const AV1E_FORWARD = av1e_build_forward()

# --- the encoder's state -------------------------------------------------------------------------------------------

"A block's palettes: the luma's and the chroma's sizes (0: none), colours and colour index maps."
mutable struct AV1EncPalette
    ny::Int
    y::Vector{Int}
    mapy::Matrix{UInt8}
    nuv::Int
    u::Vector{Int}
    v::Vector{Int}
    mapuv::Matrix{UInt8}
end
AV1EncPalette() = AV1EncPalette(0, Int[], zeros(UInt8, 0, 0), 0, Int[], Int[], zeros(UInt8, 0, 0))

mutable struct AV1EncBlock
    ymode::Int
    uvmode::Int
    ytx::Int
    skip::Bool
    coefs::Vector{Vector{Int32}}
    cflu::Int
    cflv::Int
    pal::AV1EncPalette
    ibc::Bool                # intra block copy, from (mvr, mvc) samples away
    mvr::Int
    mvc::Int
    inter::Bool              # an inter block (from LAST_FRAME): its mode, and (mvr, mvc) its vector in eighths
    imode::Int
end

mutable struct AV1EncSnap
    frame::Vector{Matrix{UInt16}}
    alc::Matrix{UInt8}
    adc::Matrix{UInt8}
    llc::Matrix{UInt8}
    ldc::Matrix{UInt8}
    mi::Array{UInt8,3}
    skips::Matrix{Bool}
    lft::Array{UInt8,3}
    bd::Array{Bool,3}
    pal::Array{UInt8,3}      # palette sizes [x, y, Y/UV]
    pcol::Array{UInt16,4}    # and colours [i, x, y, Y/UV]
    ibc::Array{Int16,3}      # is_inter, the vector's row and column, written (intra block copy), RefFrames[0] [x, y, k]
end

"""
The source's luma 8×8 hashes for the intra block copy search (libaom's hash search): `h[x, y]` is the hash of the 8×8
from (x, y) (1-based), `keys` the hashes of those that aren't flat, sorted, and `pos` their positions ((y-1)·nw + x-1,
nw = size(h, 1)); a flat 8×8 of v hashes to v·flatk.
"""
mutable struct AV1EncIBC
    h::Matrix{UInt64}
    keys::Vector{UInt64}
    pos::Vector{Int32}
    flatk::UInt64
end
AV1EncIBC() = AV1EncIBC(zeros(UInt64, 0, 0), UInt64[], Int32[], UInt64(0))

mutable struct AV1EncState
    d::AV1Decoder
    w::AV1SymWriter
    src::Vector{Matrix{Int32}}
    visw::Vector{Int}
    vish::Vector{Int}
    lambda::Float64
    lambda_sad::Float64
    deadzone::Float64
    parts::Dict{NTuple{3,Int},Int}
    blocks::Dict{NTuple{3,Int},AV1EncBlock}
    snaps::Vector{AV1EncSnap}
    res::Matrix{Float64}
    tmp::Matrix{Float64}
    coef::Matrix{Float64}
    levels::Vector{Int32}
    work::Vector{Int32}
    cur::Vector{Vector{Int32}}
    speed::Int
    fparts::Dict{NTuple{3,Int},Int}              # the chosen partitions and blocks of the whole frame
    fblocks::Dict{NTuple{3,Int},AV1EncBlock}
    cdef_fb::Matrix{Int}                         # each 64×64's CDEF strength index [sbCol+1, sbRow+1]
    screen::Bool                                 # screen content: palettes allowed
    lr_types::Vector{Int}                        # loop restoration: each plane's type, and whether each unit uses it
    lr_use::Vector{Matrix{Bool}}
    ibc::AV1EncIBC                               # the intra block copy hashes (when the frame allows it)
    txsel::Bool                                  # TX_MODE_SELECT: intra blocks choose their transform size
    # the costs of coeff_base, coeff_br and coeff_base_eob's symbols in the CDFs as they are (av1e_coeff_costs!), laid
    # out as the CDFs, for the search
    cbcost::Array{Float64,4}
    brcost::Array{Float64,4}
    becost::Array{Float64,4}
    sbq::Matrix{Int}                             # adaptive quantization: each 64×64's qindex (empty: none)
    ntypes::Int                                  # the intra transform types tried (AV1E_TX_TYPES[1:ntypes])
end

# adaptive quantization: qindex steps per unit of log2 activity above the frame's mean, and the most it moves
const AV1E_AQ_STRENGTH = 4.0
const AV1E_AQ_MAX = 24.0

"""
Adaptive quantization: each 64×64's qindex from its luma's activity (the mean over its 8×8s of log2(1 + variance)),
coarser than `qindex` where it's busier than the frame's mean, finer where it's flatter, in steps of 4.
"""
function av1e_aq_map(Y::Matrix{Int32}, vw::Int, vh::Int, qindex::Int, bitdepth::Int)
    sw = (vw + 63) >> 6
    sh = (vh + 63) >> 6
    act = zeros(sw, sh)
    n = zeros(Int, sw, sh)
    sc = 1 / 4.0^(bitdepth - 8)
    for by in 0:8:(vh - 8), bx in 0:8:(vw - 8)
        s1 = 0; s2 = 0
        @inbounds for y in 1:8, x in 1:8
            v = Int(Y[bx+x, by+y]); s1 += v; s2 += v * v
        end
        var = (s2 - s1 * s1 / 64) / 64 * sc
        act[(bx >> 6)+1, (by >> 6)+1] += log2(1 + var)
        n[(bx >> 6)+1, (by >> 6)+1] += 1
    end
    for i in eachindex(act)
        act[i] = n[i] > 0 ? act[i] / n[i] : 0.0
    end
    m = sum(act) / length(act)
    k = AV1E_AQ_STRENGTH
    mx = AV1E_AQ_MAX
    lo = -4 * ((qindex - 1) >> 2)
    hi = 4 * ((255 - qindex) >> 2)
    [qindex + clamp(4 * round(Int, clamp(k * (act[i, j] - m), -mx, mx) / 4), lo, hi) for i in 1:sw, j in 1:sh]
end

"The costs of the coefficient symbols, from d.cdf as it stands, into e.cbcost, e.brcost and e.becost."
function av1e_coeff_costs!(e::AV1EncState)
    cdf = e.d.cdf
    for (C, P, n) in ((e.cbcost, cdf.coeff_base, 4), (e.brcost, cdf.coeff_br, 4), (e.becost, cdf.coeff_base_eob, 3))
        size(C) == size(P) || error("cost table size")
        st = size(P, 1)
        @inbounds for off in 1:st:length(P), sy in 0:(n - 1)
            p = Int(P[off+sy]) - (sy > 0 ? Int(P[off+sy-1]) : 0)
            C[off+sy] = AV1E_LOG2[max(p, 1)+1]
        end
    end
    nothing
end

function av1e_snap(d::AV1Decoder)
    np = d.seq.NumPlanes
    AV1EncSnap([zeros(UInt16, 64, 64) for _ in 1:np], copy(d.AboveLevelContext), copy(d.AboveDcContext),
               copy(d.LeftLevelContext), copy(d.LeftDcContext), zeros(UInt8, 16, 16, 6), zeros(Bool, 16, 16),
               zeros(UInt8, 16, 16, 3), copy(d.BlockDecoded), zeros(UInt8, 16, 16, 2), zeros(UInt16, 8, 16, 16, 2),
               zeros(Int16, 16, 16, 5))
end

"Copy the above and left coefficient contexts of the block's columns and rows, in each plane."
function av1e_ctx_copy!(a1::Matrix{UInt8}, a2::Matrix{UInt8}, b1::Matrix{UInt8}, b2::Matrix{UInt8}, l1::Matrix{UInt8},
                        l2::Matrix{UInt8}, m1::Matrix{UInt8}, m2::Matrix{UInt8}, r::Int, c::Int, w4::Int, h4::Int,
                        sx::Int, sy::Int)
    @inbounds for p in 1:size(a1, 2)
        ssx = p == 1 ? 0 : sx
        ssy = p == 1 ? 0 : sy
        # (a 4-sample-wide chroma block's contexts are one column, at the block's own x >> 1)
        for x in ((c >> ssx) + 1):min(((c + w4 + ssx) >> ssx), size(a1, 1))
            a1[x, p] = a2[x, p]; b1[x, p] = b2[x, p]
        end
        for y in ((r >> ssy) + 1):min(((r + h4 + ssy) >> ssy), size(l1, 1))
            l1[y, p] = l2[y, p]; m1[y, p] = m2[y, p]
        end
    end
    nothing
end

function av1e_save!(sn::AV1EncSnap, e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    w4 = av1_bw4(bsize)
    h4 = av1_bh4(bsize)
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        F = d.CurrFrame[p]
        # (a 4-sample-wide or -high block's chroma: the 4×4 it shares with its neighbour)
        x0 = (c >> sx) * 4
        y0 = (r >> sy) * 4
        G = sn.frame[p]
        @inbounds for y in 0:(max(4, (h4 * 4) >> sy) - 1), x in 0:(max(4, (w4 * 4) >> sx) - 1)
            G[x+1, y+1] = F[x0+x+1, y0+y+1]
        end
    end
    av1e_ctx_copy!(sn.alc, d.AboveLevelContext, sn.adc, d.AboveDcContext, sn.llc, d.LeftLevelContext, sn.ldc,
                   d.LeftDcContext, r, c, w4, h4, s.subsampling_x, s.subsampling_y)
    copyto!(sn.bd, d.BlockDecoded)
    @inbounds for y in 0:(h4 - 1), x in 0:(w4 - 1)
        (r + y < d.MiRows && c + x < d.MiCols) || continue
        cc = c + x + 1; rr = r + y + 1
        sn.mi[x+1, y+1, 1] = d.YModes[cc, rr]
        sn.mi[x+1, y+1, 2] = d.UVModes[cc, rr]
        sn.mi[x+1, y+1, 3] = d.MiSizes[cc, rr]
        sn.mi[x+1, y+1, 4] = d.TxSizes[cc, rr]
        sn.mi[x+1, y+1, 5] = d.TxTypes[cc, rr]
        sn.mi[x+1, y+1, 6] = d.InterTxSizes[cc, rr]
        sn.skips[x+1, y+1] = d.Skips[cc, rr]
        for p in 1:3
            sn.lft[x+1, y+1, p] = d.LoopfilterTxSizes[cc, rr, p]
        end
        if e.screen
            for p in 1:2
                n = d.PaletteSizes[cc, rr, p]
                sn.pal[x+1, y+1, p] = n
                for i in 1:n
                    sn.pcol[i, x+1, y+1, p] = d.PaletteColors[i, cc, rr, p]
                end
            end
        end
        if d.allow_intrabc || !d.FrameIsIntra
            sn.ibc[x+1, y+1, 1] = d.IsInters[cc, rr]
            sn.ibc[x+1, y+1, 2] = d.Mvs[1, 1, cc, rr]
            sn.ibc[x+1, y+1, 3] = d.Mvs[2, 1, cc, rr]
            d.allow_intrabc && (sn.ibc[x+1, y+1, 4] = d.RefWritten[cc, rr])
            d.FrameIsIntra || (sn.ibc[x+1, y+1, 5] = d.RefFrames[1, cc, rr])
        end
    end
    nothing
end

function av1e_load!(sn::AV1EncSnap, e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    w4 = av1_bw4(bsize)
    h4 = av1_bh4(bsize)
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        F = d.CurrFrame[p]
        # (a 4-sample-wide or -high block's chroma: the 4×4 it shares with its neighbour)
        x0 = (c >> sx) * 4
        y0 = (r >> sy) * 4
        G = sn.frame[p]
        @inbounds for y in 0:(max(4, (h4 * 4) >> sy) - 1), x in 0:(max(4, (w4 * 4) >> sx) - 1)
            F[x0+x+1, y0+y+1] = G[x+1, y+1]
        end
    end
    av1e_ctx_copy!(d.AboveLevelContext, sn.alc, d.AboveDcContext, sn.adc, d.LeftLevelContext, sn.llc, d.LeftDcContext,
                   sn.ldc, r, c, w4, h4, s.subsampling_x, s.subsampling_y)
    copyto!(d.BlockDecoded, sn.bd)
    @inbounds for y in 0:(h4 - 1), x in 0:(w4 - 1)
        (r + y < d.MiRows && c + x < d.MiCols) || continue
        cc = c + x + 1; rr = r + y + 1
        d.YModes[cc, rr] = sn.mi[x+1, y+1, 1]
        d.UVModes[cc, rr] = sn.mi[x+1, y+1, 2]
        d.MiSizes[cc, rr] = sn.mi[x+1, y+1, 3]
        d.TxSizes[cc, rr] = sn.mi[x+1, y+1, 4]
        d.TxTypes[cc, rr] = sn.mi[x+1, y+1, 5]
        d.InterTxSizes[cc, rr] = sn.mi[x+1, y+1, 6]
        d.Skips[cc, rr] = sn.skips[x+1, y+1]
        for p in 1:3
            d.LoopfilterTxSizes[cc, rr, p] = sn.lft[x+1, y+1, p]
        end
        if e.screen
            for p in 1:2
                n = sn.pal[x+1, y+1, p]
                d.PaletteSizes[cc, rr, p] = n
                for i in 1:n
                    d.PaletteColors[i, cc, rr, p] = sn.pcol[i, x+1, y+1, p]
                end
            end
        end
        if d.allow_intrabc || !d.FrameIsIntra
            d.IsInters[cc, rr] = sn.ibc[x+1, y+1, 1] != 0
            d.Mvs[1, 1, cc, rr] = sn.ibc[x+1, y+1, 2]
            d.Mvs[2, 1, cc, rr] = sn.ibc[x+1, y+1, 3]
            d.allow_intrabc && (d.RefWritten[cc, rr] = sn.ibc[x+1, y+1, 4] != 0)
            if !d.FrameIsIntra
                rf = sn.ibc[x+1, y+1, 5]
                d.RefFrames[1, cc, rr] = rf
                d.RefFrames[2, cc, rr] = rf == AV1_NOT_WRITTEN ? AV1_NOT_WRITTEN : AV1_NONE
            end
        end
    end
    nothing
end

# --- blocks ----------------------------------------------------------------------------------------------------------

"Set up the decoder's block state as decode_block does."
function av1e_setup_block!(d::AV1Decoder, r::Int, c::Int, bsize::Int)
    s = d.seq
    d.MiRow = r
    d.MiCol = c
    d.MiSize = bsize
    # (as decode_block: a 4-sample-wide or -high block's chroma is coded with its right or bottom one)
    bw4 = av1_bw4(bsize)
    bh4 = av1_bh4(bsize)
    d.HasChroma = s.NumPlanes > 1 && !((bh4 == 1 && s.subsampling_y == 1 && (r & 1) == 0) ||
                                       (bw4 == 1 && s.subsampling_x == 1 && (c & 1) == 0))
    d.AvailU = av1_is_inside(d, r - 1, c)
    d.AvailL = av1_is_inside(d, r, c - 1)
    d.AvailUChroma = d.HasChroma && (s.subsampling_y == 1 && bh4 == 1 ? av1_is_inside(d, r - 2, c) : d.AvailU)
    d.AvailLChroma = d.HasChroma && (s.subsampling_x == 1 && bw4 == 1 ? av1_is_inside(d, r, c - 2) : d.AvailL)
    d.skip = false
    d.is_inter = false
    d.use_intrabc = false
    d.use_filter_intra = false
    d.PaletteSizeY = 0
    d.PaletteSizeUV = 0
    d.segment_id = 0
    d.Lossless = d.CodedLossless
    d.AngleDeltaY = 0
    d.AngleDeltaUV = 0
    d.TxSize = Int(AV1_Max_Tx_Size_Rect[bsize+1])
    nothing
end

"The all_zero context of a transform block (as coeffs reads it)."
function av1e_txb_ctx(d::AV1Decoder, plane::Int, x4::Int, y4::Int, txSz::Int)
    s = d.seq
    w4 = av1_txw(txSz) >> 2
    h4 = av1_txh(txSz) >> 2
    maxX4 = d.MiCols
    maxY4 = d.MiRows
    if plane > 0
        maxX4 >>= s.subsampling_x
        maxY4 >>= s.subsampling_y
    end
    w = av1_txw(txSz)
    h = av1_txh(txSz)
    pl = plane + 1
    bsize = av1_plane_residual_size(d, d.MiSize, plane)
    if plane == 0
        top = 0; left = 0
        for k in 0:(w4 - 1)
            x4 + k < maxX4 && (top = max(top, Int(d.AboveLevelContext[x4+k+1, pl])))
        end
        for k in 0:(h4 - 1)
            y4 + k < maxY4 && (left = max(left, Int(d.LeftLevelContext[y4+k+1, pl])))
        end
        top = min(top, 255); left = min(left, 255)
        if av1_block_width(bsize) == w && av1_block_height(bsize) == h
            return 0
        elseif top == 0 && left == 0
            return 1
        elseif top == 0 || left == 0
            return 2 + (max(top, left) > 3)
        elseif max(top, left) <= 3
            return 4
        elseif min(top, left) <= 3
            return 5
        end
        return 6
    end
    above = 0; left = 0
    for i in 0:(w4 - 1)
        x4 + i < maxX4 && (above |= d.AboveLevelContext[x4+i+1, pl] | d.AboveDcContext[x4+i+1, pl])
    end
    for i in 0:(h4 - 1)
        y4 + i < maxY4 && (left |= d.LeftLevelContext[y4+i+1, pl] | d.LeftDcContext[y4+i+1, pl])
    end
    ctx = (above != 0) + (left != 0) + 7
    av1_block_width(bsize) * av1_block_height(bsize) > w * h && (ctx += 3)
    ctx
end

"Set the level and dc contexts after a transform block, as coeffs does."
function av1e_set_txb_ctx!(d::AV1Decoder, plane::Int, x4::Int, y4::Int, txSz::Int, culLevel::Int, dcCategory::Int)
    pl = plane + 1
    for i in 0:((av1_txw(txSz) >> 2) - 1)
        d.AboveLevelContext[x4+i+1, pl] = culLevel
        d.AboveDcContext[x4+i+1, pl] = dcCategory
    end
    for i in 0:((av1_txh(txSz) >> 2) - 1)
        d.LeftLevelContext[y4+i+1, pl] = culLevel
        d.LeftDcContext[y4+i+1, pl] = dcCategory
    end
    nothing
end

"Write (or cost) a transform block's coefficients `levels` (in the decoder's Quant layout), mirroring coeffs.
Returns (culLevel, dcCategory) for the contexts."
function av1e_coeffs!(e::AV1EncState, plane::Int, x4::Int, y4::Int, txSz::Int, levels::Vector{Int32}, txType::Int,
                      eob::Int)
    d = e.d
    w = e.w
    s = d.seq
    cdf = d.cdf
    txSzCtx = (Int(AV1_Tx_Size_Sqr[txSz+1]) + Int(AV1_Tx_Size_Sqr_Up[txSz+1]) + 1) >> 1
    ptype = plane > 0 ? 1 : 0
    ctx = av1e_txb_ctx(d, plane, x4, y4, txSz)
    av1e_sym!(w, cdf.txb_skip, 2, eob == 0 ? 1 : 0, ctx + 1, txSzCtx + 1)
    eob == 0 && return (0, 0)
    if plane == 0
        set = av1_get_tx_set(d, txSz)
        if set > 0 && d.base_q_idx > 0
            sq = Int(AV1_Tx_Size_Sqr[txSz+1])
            if d.is_inter
                # (intra block copy)
                if set == 1
                    sym = findfirst(==(txType), AV1_Tx_Type_Inter_Inv_Set1) - 1
                    av1e_sym!(w, cdf.inter_tx_set1, 16, sym, sq + 1)
                elseif set == 2
                    sym = findfirst(==(txType), AV1_Tx_Type_Inter_Inv_Set2) - 1
                    av1e_sym!(w, cdf.inter_tx_set2, 12, sym)
                else
                    sym = findfirst(==(txType), AV1_Tx_Type_Inter_Inv_Set3) - 1
                    av1e_sym!(w, cdf.inter_tx_set3, 2, sym, sq + 1)
                end
            elseif set == AV1_TX_SET_INTRA_1
                sym = findfirst(==(txType), AV1_Tx_Type_Intra_Inv_Set1) - 1
                av1e_sym!(w, cdf.intra_tx_set1, 7, sym, d.YMode + 1, sq + 1)
            else
                sym = findfirst(==(txType), AV1_Tx_Type_Intra_Inv_Set2) - 1
                av1e_sym!(w, cdf.intra_tx_set2, 5, sym, d.YMode + 1, sq + 1)
            end
        end
    end
    d.PlaneTxType = txType
    scan = av1_get_scan(d, txSz)
    txClass = av1_tx_class(txType)
    eobMultisize = min(av1_txw_log2(txSz), 5) + min(av1_txh_log2(txSz), 5) - 4
    ectx = txClass == 0 ? 0 : 1
    eobPt = eob <= 2 ? eob : av1_floorlog2(eob - 1) + 2
    sym = eobPt - 1
    if eobMultisize == 0
        av1e_sym!(w, cdf.eob_pt_16, 5, sym, ectx + 1, ptype + 1)
    elseif eobMultisize == 1
        av1e_sym!(w, cdf.eob_pt_32, 6, sym, ectx + 1, ptype + 1)
    elseif eobMultisize == 2
        av1e_sym!(w, cdf.eob_pt_64, 7, sym, ectx + 1, ptype + 1)
    elseif eobMultisize == 3
        av1e_sym!(w, cdf.eob_pt_128, 8, sym, ectx + 1, ptype + 1)
    elseif eobMultisize == 4
        av1e_sym!(w, cdf.eob_pt_256, 9, sym, ectx + 1, ptype + 1)
    elseif eobMultisize == 5
        av1e_sym!(w, cdf.eob_pt_512, 10, sym, ptype + 1)
    else
        av1e_sym!(w, cdf.eob_pt_1024, 11, sym, ptype + 1)
    end
    if eobPt >= 3
        extra = eob - ((1 << (eobPt - 2)) + 1)
        eobShift = eobPt - 3
        av1e_sym!(w, cdf.eob_extra, 2, (extra >> eobShift) & 1, eobPt - 3 + 1, ptype + 1, txSzCtx + 1)
        for i in 1:(eobPt - 3)
            av1e_bool!(w, (extra >> (eobPt - 3 - i)) & 1)
        end
    end
    adjTxSz = Int(AV1_Adjusted_Tx_Size[txSz+1])
    bwl = av1_txw_log2(adjTxSz)
    width = 1 << bwl
    height = av1_txh(adjTxSz)
    brCtxSz = min(txSzCtx, AV1_TX_32X32)
    stride = width + 4
    Lv = d.Levels
    fill!(view(Lv, 1:((height + 4) * stride)), 0x00)
    if w.costmode
        # (the symbols' costs from the tables, added in the same order as av1e_symbol!'s)
        bits = w.bits
        CB = e.cbcost; CR = e.brcost; CE = e.becost
        ob = ((txSzCtx * size(CB, 3) + ptype) * size(CB, 2)) * size(CB, 1) + 1
        orr = ((brCtxSz * size(CR, 3) + ptype) * size(CR, 2)) * size(CR, 1) + 1
        oe = ((txSzCtx * size(CE, 3) + ptype) * size(CE, 2)) * size(CE, 1) + 1
        s1b = size(CB, 1); s1r = size(CR, 1); s1e = size(CE, 1)
        @inbounds for c in (eob - 1):-1:0
            pos = Int(scan[c+1])
            row = pos >> bwl
            col = pos & (width - 1)
            level = abs(Int(levels[pos+1]))
            if c == eob - 1
                ctx2 = c == 0 ? 0 : c <= (height << bwl) ÷ 8 ? 1 : c <= (height << bwl) ÷ 4 ? 2 : 3
                bits += CE[oe+ctx2*s1e+min(level, 3)-1]
            else
                ctx2 = av1_base_ctx_pad(Lv, txSz, txClass, stride, row, col)
                bits += CB[ob+ctx2*s1b+min(level, 3)]
            end
            if level > 2
                bctx = av1_br_ctx_pad(Lv, txClass, stride, row, col)
                rem = level - 3
                for _ in 1:4
                    br = min(rem, 3)
                    bits += CR[orr+bctx*s1r+br]
                    rem -= br
                    br < 3 && break
                end
            end
            Lv[row*stride+col+1] = min(level, 15)
        end
        w.bits = bits
    else
        for c in (eob - 1):-1:0
            pos = Int(scan[c+1])
            row = pos >> bwl
            col = pos & (width - 1)
            level = abs(Int(levels[pos+1]))
            if c == eob - 1
                ctx2 = c == 0 ? 0 : c <= (height << bwl) ÷ 8 ? 1 : c <= (height << bwl) ÷ 4 ? 2 : 3
                av1e_sym!(w, cdf.coeff_base_eob, 3, min(level, 3) - 1, ctx2 + 1, ptype + 1, txSzCtx + 1)
            else
                ctx2 = av1_base_ctx_pad(Lv, txSz, txClass, stride, row, col)
                av1e_sym!(w, cdf.coeff_base, 4, min(level, 3), ctx2 + 1, ptype + 1, txSzCtx + 1)
            end
            if level > 2
                bctx = av1_br_ctx_pad(Lv, txClass, stride, row, col)
                rem = level - 3
                for _ in 1:4
                    br = min(rem, 3)
                    av1e_sym!(w, cdf.coeff_br, 4, br, bctx + 1, ptype + 1, brCtxSz + 1)
                    rem -= br
                    br < 3 && break
                end
            end
            @inbounds Lv[row*stride+col+1] = min(level, 15)
        end
    end
    culLevel = 0
    dcCategory = 0
    maxX4 = plane > 0 ? d.MiCols >> s.subsampling_x : d.MiCols
    maxY4 = plane > 0 ? d.MiRows >> s.subsampling_y : d.MiRows
    pl = plane + 1
    if w.costmode
        # (the signs and Golomb codes in cost: a bit each, but the DC's sign)
        extra = 0
        @inbounds for c in 0:(eob - 1)
            pos = Int(scan[c+1])
            v = Int(levels[pos+1])
            v == 0 && continue
            a = abs(v)
            c > 0 && (extra += 1)
            a >= 15 && (extra += 2 * av1_floorlog2(a - 14) + 1)
            culLevel += a
        end
        v = Int(levels[1])
        if v != 0
            dcSign = 0
            for k in 0:((av1_txw(txSz) >> 2) - 1)
                if x4 + k < maxX4
                    sg = d.AboveDcContext[x4+k+1, pl]
                    sg == 1 ? (dcSign -= 1) : sg == 2 ? (dcSign += 1) : nothing
                end
            end
            for k in 0:((av1_txh(txSz) >> 2) - 1)
                if y4 + k < maxY4
                    sg = d.LeftDcContext[y4+k+1, pl]
                    sg == 1 ? (dcSign -= 1) : sg == 2 ? (dcSign += 1) : nothing
                end
            end
            dctx = dcSign < 0 ? 1 : dcSign > 0 ? 2 : 0
            av1e_sym!(w, cdf.dc_sign, 2, v < 0 ? 1 : 0, dctx + 1, ptype + 1)
            dcCategory = v < 0 ? 1 : 2
        end
        w.bits += extra
        return (min(63, culLevel), dcCategory)
    end
    for c in 0:(eob - 1)
        pos = Int(scan[c+1])
        v = Int(levels[pos+1])
        if v != 0
            sign = v < 0 ? 1 : 0
            if c == 0
                dcSign = 0
                for k in 0:((av1_txw(txSz) >> 2) - 1)
                    if x4 + k < maxX4
                        sg = d.AboveDcContext[x4+k+1, pl]
                        sg == 1 ? (dcSign -= 1) : sg == 2 ? (dcSign += 1) : nothing
                    end
                end
                for k in 0:((av1_txh(txSz) >> 2) - 1)
                    if y4 + k < maxY4
                        sg = d.LeftDcContext[y4+k+1, pl]
                        sg == 1 ? (dcSign -= 1) : sg == 2 ? (dcSign += 1) : nothing
                    end
                end
                dctx = dcSign < 0 ? 1 : dcSign > 0 ? 2 : 0
                av1e_sym!(w, cdf.dc_sign, 2, sign, dctx + 1, ptype + 1)
            else
                av1e_bool!(w, sign)
            end
        end
        a = abs(v)
        if a >= 15
            x = a - 14
            len = av1_floorlog2(x) + 1
            for _ in 1:(len - 1)
                av1e_bool!(w, 0)
            end
            av1e_bool!(w, 1)
            for i in (len - 2):-1:0
                av1e_bool!(w, (x >> i) & 1)
            end
        end
        (pos == 0 && v != 0) && (dcCategory = v < 0 ? 1 : 2)
        culLevel += a
    end
    (min(63, culLevel), dcCategory)
end

"The end of block: one past the last non-zero level in scan order."
function av1e_eob(d::AV1Decoder, levels::Vector{Int32}, txSz::Int, txType::Int)
    d.PlaneTxType = txType
    scan = av1_get_scan(d, txSz)
    n = (txSz == AV1_TX_16X64 || txSz == AV1_TX_64X16) ? 512 : min(1024, av1_txw(txSz) * av1_txh(txSz))
    @inbounds for c in n:-1:1
        levels[Int(scan[c])+1] != 0 && return c
    end
    0
end

"The forward Walsh-Hadamard transform of the 4×4 residual in e.res (libaom's av1_fwht4x4) into e.levels."
function av1e_forward_wht!(e::AV1EncState)
    R = e.res
    T = zeros(Int, 16)
    @inbounds for i in 0:3
        a1 = Int(R[1, i+1]); b1 = Int(R[2, i+1]); c1 = Int(R[3, i+1]); d1 = Int(R[4, i+1])
        a1 += b1
        d1 -= c1
        e1 = (a1 - d1) >> 1
        b1 = e1 - b1
        c1 = e1 - c1
        a1 -= c1
        d1 += b1
        T[4i+1] = a1; T[4i+2] = c1; T[4i+3] = d1; T[4i+4] = b1
    end
    L = e.levels
    @inbounds for i in 0:3
        a1 = T[i+1]; b1 = T[4+i+1]; c1 = T[8+i+1]; d1 = T[12+i+1]
        a1 += b1
        d1 -= c1
        e1 = (a1 - d1) >> 1
        b1 = e1 - b1
        c1 = e1 - c1
        a1 -= c1
        d1 += b1
        # (libaom's layout is transposed from the decoder's Quant)
        L[4i+1] = a1; L[4i+2] = c1; L[4i+3] = d1; L[4i+4] = b1
    end
    nothing
end

"""
Forward transform and quantize the residual in e.res (h×w) into e.levels. Returns how much coding the levels lowers the
squared error, estimated in the transform domain (the forward transforms are orthogonal, each 1-D one scaled by
√(2/N)): the sum over the coefficients of their energy less their quantization error's.
"""
function av1e_forward_quantize!(e::AV1EncState, plane::Int, txSz::Int, txType::Int)
    e.d.Lossless && (av1e_forward_wht!(e); return 0.0)
    av1e_flip_res!(e, txSz, txType)
    av1e_forward_cols!(e, txSz, AV1_COL_TX[txType+1])
    av1e_flip_res!(e, txSz, txType)
    av1e_forward_rows_quantize!(e, txSz, AV1_ROW_TX[txType+1])
end

"Whether a transform type flips its block upside down, and left to right (as av1_reconstruct! reads them)."
av1e_flip_ud(t::Int) = t == 4 || t == 8 || t == AV1_V_FLIPADST || t == 6
av1e_flip_lr(t::Int) = t == 5 || t == 7 || t == AV1_H_FLIPADST || t == 6

"Flip the residual in e.res as `txType`'s inverse flips its output (the same again flips it back)."
function av1e_flip_res!(e::AV1EncState, txSz::Int, txType::Int)
    ud = av1e_flip_ud(txType)
    lr = av1e_flip_lr(txType)
    (ud || lr) || return nothing
    R = e.res
    w = av1_txw(txSz)
    h = av1_txh(txSz)
    if ud
        @inbounds for i in 1:(h >> 1), j in 1:w
            R[i, j], R[h+1-i, j] = R[h+1-i, j], R[i, j]
        end
    end
    if lr
        @inbounds for i in 1:h, j in 1:(w >> 1)
            R[i, j], R[i, w+1-j] = R[i, w+1-j], R[i, j]
        end
    end
    nothing
end

"""
`F[1:N, 1:n] * X[1:n, k]` into `O[1:N, k2]` (or `O[k2, 1:N]` with `trans`), accumulated in N locals (generated: N is
4, 8, 16 or 32), the forward transforms' kernel.
"""
@generated function av1e_matvec!(::Val{N}, O::Matrix{Float64}, k2::Int, trans::Bool, F::Matrix{Float64},
                                 X::Matrix{Float64}, k::Int, n::Int) where N
    accs = [Symbol(:a, l) for l in 1:N]
    init = [:($(accs[l]) = 0.0) for l in 1:N]
    upd = [:($(accs[l]) += F[$l, j] * t) for l in 1:N]
    st = [:(trans ? (O[k2, $l] = $(accs[l])) : (O[$l, k2] = $(accs[l]))) for l in 1:N]
    quote
        $(init...)
        @inbounds for j in 1:n
            t = X[j, k]
            $(upd...)
        end
        @inbounds begin
            $(st...)
        end
        nothing
    end
end

"`av1e_matvec!` for N of 4 to 32."
function av1e_matvec!(N::Int, O::Matrix{Float64}, k2::Int, trans::Bool, F::Matrix{Float64}, X::Matrix{Float64}, k::Int,
                      n::Int)
    N == 4 ? av1e_matvec!(Val(4), O, k2, trans, F, X, k, n) : N == 8 ? av1e_matvec!(Val(8), O, k2, trans, F, X, k, n) :
    N == 16 ? av1e_matvec!(Val(16), O, k2, trans, F, X, k, n) : av1e_matvec!(Val(32), O, k2, trans, F, X, k, n)
end

"""
The forward column transforms (`colTx` 0 DCT, 1 ADST, 2 identity) of the residual in e.res, into e.tmp (transposed:
T[j, k], the first min(32, h) outputs of column j).
"""
function av1e_forward_cols!(e::AV1EncState, txSz::Int, colTx::Int)
    log2W = av1_txw_log2(txSz)
    log2H = av1_txh_log2(txSz)
    w = 1 << log2W
    h = 1 << log2H
    Fc = AV1E_FORWARD[log2H-1][colTx+1]
    for j in 1:w
        av1e_matvec!(min(32, h), e.tmp, j, true, Fc, e.res, j, h)
    end
    nothing
end

"The forward row transforms of e.tmp (av1e_forward_cols!'s), quantized into e.levels; returns av1e_forward_quantize!'s."
function av1e_forward_rows_quantize!(e::AV1EncState, txSz::Int, rowTx::Int)
    d = e.d
    bd = d.seq.BitDepth
    log2W = av1_txw_log2(txSz)
    log2H = av1_txh_log2(txSz)
    w = 1 << log2W
    h = 1 << log2H
    tw = min(32, w)
    th = min(32, h)
    Fr = AV1E_FORWARD[log2W-1][rowTx+1]
    T = e.tmp
    C = e.coef
    rowShift = Int(AV1_Transform_Row_Shift[txSz+1])
    scale = Float64(1 << (rowShift + 4))
    abs(log2W - log2H) == 1 && (scale *= 4096 / 2896)
    dqDenom = (txSz == AV1_TX_32X32 || txSz == AV1_TX_16X32 || txSz == AV1_TX_32X16 || txSz == AV1_TX_16X64 ||
               txSz == AV1_TX_64X16) ? 2 : (txSz == AV1_TX_64X64 || txSz == AV1_TX_32X64 || txSz == AV1_TX_64X32) ? 4 : 1
    qidx = av1_get_qindex(d, false, d.segment_id)
    dcq = av1_dc_q(bd, qidx)
    acq = av1_ac_q(bd, qidx)
    L = e.levels
    mAc = scale * dqDenom / acq
    dz = e.deadzone
    gain = 0.0
    vd = 0.0
    @inbounds for k in 1:th
        # (row k's outputs, into C[:, 1])
        av1e_matvec!(tw, C, 1, false, Fr, T, k, w)
        k == 1 && (vd = C[1, 1] * (scale * dqDenom / dcq))
        # (the levels and their gains, vectorized; then the gains summed in order. A zero level gains a² - a², 0)
        o = (k - 1) * tw
        @simd ivdep for l in 1:tw
            v = C[l, 1] * mAc
            a = abs(v)
            q = unsafe_trunc(Int32, min(a + dz, 1.0e9))
            L[o+l] = v < 0 ? -q : q
            C[l, 2] = a * a - (a - q)^2
        end
        for l in (k == 1 ? 2 : 1):tw
            gain += C[l, 2]
        end
    end
    # (the DC: its own quantizer, rounded to the nearest)
    ad = abs(vd)
    q = unsafe_trunc(Int, min(ad + 0.5, 1.0e9))
    @inbounds L[1] = vd < 0 ? -q : q
    # (in the residual's units: a level is acq / (scale dqDenom), and each sample's energy is the coefficients' × w h / 4)
    sAc = acq / (scale * dqDenom)
    sDc = dcq / (scale * dqDenom)
    gdc = q > 0 ? ad * ad - (ad - q)^2 : 0.0
    (gain * sAc * sAc + gdc * sDc * sDc) * (w * h / 4)
end

"Predict, transform, quantize, (cost) and reconstruct one plane of the current block with `mode`. Records the
levels when `rec`. Returns (sse, bits, any non-zero)."
function av1e_code_plane!(e::AV1EncState, plane::Int, mode::Int, txType::Int, rec::Bool)
    d = e.d
    s = d.seq
    w = e.w
    txSz = d.Lossless ? AV1_TX_4X4 : av1_get_tx_size(d, plane, d.TxSize)
    stepX = av1_txw(txSz) >> 2
    stepY = av1_txh(txSz) >> 2
    planeSz = av1_plane_residual_size(d, d.MiSize, plane)
    num4x4W = av1_bw4(planeSz)
    num4x4H = av1_bh4(planeSz)
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    baseX = (d.MiCol >> subX) * 4
    baseY = (d.MiRow >> subY) * 4
    sse = 0.0
    bits = 0.0
    nonzero = false
    F = d.CurrFrame[plane+1]
    S = e.src[plane+1]
    vw = e.visw[plane+1]
    vh = e.vish[plane+1]
    sbMask = 15
    tw = av1_txw(txSz)
    th = av1_txh(txSz)
    maxX = (d.MiCols * 4) >> subX
    maxY = (d.MiRows * 4) >> subY
    for y in 0:stepY:(num4x4H - 1), x in 0:stepX:(num4x4W - 1)
        startX = baseX + 4x
        startY = baseY + 4y
        (startX >= maxX || startY >= maxY) && continue
        row = (startY << subY) >> 2
        col = (startX << subX) >> 2
        subBlockMiRow = row & sbMask
        subBlockMiCol = col & sbMask
        bdf = d.BlockDecoded
        haveAboveRight = bdf[(subBlockMiCol >> subX) + stepX + 2, (subBlockMiRow >> subY) - 1 + 2, plane+1]
        haveBelowLeft = bdf[(subBlockMiCol >> subX) - 1 + 2, (subBlockMiRow >> subY) + stepY + 2, plane+1]
        isCfl = plane > 0 && mode == AV1_UV_CFL_PRED
        if d.is_inter
            # (an inter block's or intra block copy's prediction is already in the frame)
            @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
                d.pred[j+1, i+1] = F[startX+j+1, startY+i+1]
            end
        elseif (plane == 0 && d.PaletteSizeY > 0) || (plane > 0 && d.PaletteSizeUV > 0)
            av1_predict_palette!(d, plane, startX, startY, x, y, txSz)
            @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
                d.pred[j+1, i+1] = F[startX+j+1, startY+i+1]
            end
        else
            av1_predict_intra!(d, plane, startX, startY,
                               (plane == 0 ? d.AvailL : d.AvailLChroma) || x > 0,
                               (plane == 0 ? d.AvailU : d.AvailUChroma) || y > 0,
                               haveAboveRight, haveBelowLeft, isCfl ? AV1_DC_PRED : mode, av1_txw_log2(txSz),
                               av1_txh_log2(txSz))
        end
        if isCfl
            # (the prediction, kept in d.pred for going back to it: chroma from luma uses d.pred itself)
            av1_predict_chroma_from_luma!(d, plane, startX, startY, txSz)
            @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
                d.pred[j+1, i+1] = F[startX+j+1, startY+i+1]
            end
        end
        if plane == 0
            d.MaxLumaW = startX + stepX * 4
            d.MaxLumaH = startY + stepY * 4
        end
        R = e.res
        ssez = 0.0
        @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
            r = Float64(S[startX+j+1, startY+i+1]) - Float64(F[startX+j+1, startY+i+1])
            R[i+1, j+1] = r
            (startX + j < vw && startY + i < vh) && (ssez += r * r)
        end
        x4 = startX >> 2
        y4 = startY >> 2
        txSzCtx = (Int(AV1_Tx_Size_Sqr[txSz+1]) + Int(AV1_Tx_Size_Sqr_Up[txSz+1]) + 1) >> 1
        zctx = av1e_txb_ctx(d, plane, x4, y4, txSz)
        o = (txSzCtx * size(d.cdf.txb_skip, 2) + zctx) * size(d.cdf.txb_skip, 1) + 1
        zbits = AV1E_LOG2[max(1, 32768 - Int(d.cdf.txb_skip[o]))+1]
        # (a negative txType: each transform block's own type, by av1e_tx_type_search)
        tt = plane > 0 ? av1_compute_tx_type(d, plane, txSz, x4, y4) :
             txType >= 0 ? txType : av1e_tx_type_search(e, txSz, x4, y4, ssez, zbits)
        av1e_forward_quantize!(e, plane, txSz, tt)
        L = e.levels
        eob = av1e_eob(d, L, txSz, tt)
        jz = ssez + e.lambda * zbits
        cul = 0; dcc = 0
        chosen_sse = ssez
        chosen_bits = zbits
        if eob > 0
            b0 = w.bits
            cul, dcc = av1e_coeffs!(e, plane, x4, y4, txSz, L, tt, eob)
            cbits = w.bits - b0
            w.bits = b0
            # reconstruct
            nq = min(32, tw) * min(32, th)
            @inbounds for i in 1:nq
                d.Quant[i] = L[i]
            end
            d.PlaneTxType = tt
            av1_reconstruct!(d, plane, startX, startY, txSz)
            ssec = 0.0
            @inbounds for i in 0:(min(th, vh - startY) - 1), j in 0:(min(tw, vw - startX) - 1)
                r = Float64(S[startX+j+1, startY+i+1]) - Float64(F[startX+j+1, startY+i+1])
                ssec += r * r
            end
            if d.Lossless || ssec + e.lambda * cbits < jz
                chosen_sse = ssec
                chosen_bits = cbits
                nonzero = true
            else
                # back to the prediction
                pr = d.pred
                @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
                    F[startX+j+1, startY+i+1] = pr[j+1, i+1]
                end
                eob = 0
                cul = 0; dcc = 0
            end
        end
        if rec
            nq = min(32, tw) * min(32, th)
            push!(e.cur, eob == 0 ? Int32[] : L[1:nq])
        end
        if plane == 0
            for i in 0:(stepX - 1), j in 0:(stepY - 1)
                (x4 + i < d.MiCols && y4 + j < d.MiRows) && (d.TxTypes[x4+i+1, y4+j+1] = eob == 0 ? AV1_DCT_DCT : tt)
            end
        end
        av1e_set_txb_ctx!(d, plane, x4, y4, txSz, cul, dcc)
        sse += chosen_sse
        bits += chosen_bits
        lft = d.LoopfilterTxSizes
        for i in 0:(stepY - 1), j in 0:(stepX - 1)
            rr = (row >> subY) + i
            cc = (col >> subX) + j
            (rr < size(lft, 2) && cc < size(lft, 1)) && (lft[cc+1, rr+1, plane+1] = txSz)
            bdf[(subBlockMiCol >> subX) + j + 2, (subBlockMiRow >> subY) + i + 2, plane+1] = true
        end
    end
    (sse, bits, nonzero)
end

"""
The luma transform type of one transform block (its residual in e.res, d.YMode set) by rate and distortion, the
distortion estimated in the transform domain (as av1e_luma_trials): the frame's types for the block's set
(AV1E_TX_TYPES[1:e.ntypes]: the identity and 1-D ones too for screen content and graphics), DCT_DCT alone when it
quantizes to nothing.
"""
function av1e_tx_type_search(e::AV1EncState, txSz::Int, x4::Int, y4::Int, ssez::Float64, zbits::Float64)
    d = e.d
    w = e.w
    set = av1_get_tx_set(d, txSz)
    (d.Lossless || set == AV1_TX_SET_DCTONLY || e.speed >= 9) && return AV1_DCT_DCT
    types = d.is_inter ? AV1E_INTER_TX_TYPES : AV1E_TX_TYPES
    ntypes = d.is_inter ? length(types) : e.ntypes
    best = (Inf, AV1_DCT_DCT)
    done = -1
    for colTx in 0:2, t in 1:ntypes
        tt = types[t]
        (AV1_COL_TX[tt+1] != colTx || !av1_is_tx_type_in_set(d, set, tt)) && continue
        flip = av1e_flip_ud(tt) || av1e_flip_lr(tt)
        if flip
            av1e_flip_res!(e, txSz, tt)
            av1e_forward_cols!(e, txSz, colTx)
            av1e_flip_res!(e, txSz, tt)
            done = -1
        else
            done == colTx || av1e_forward_cols!(e, txSz, colTx)
            done = colTx
        end
        gain = av1e_forward_rows_quantize!(e, txSz, AV1_ROW_TX[tt+1])
        eob = av1e_eob(d, e.levels, txSz, tt)
        j = ssez + e.lambda * zbits
        if eob > 0
            b0 = w.bits
            av1e_coeffs!(e, 0, x4, y4, txSz, e.levels, tt, eob)
            cbits = w.bits - b0
            w.bits = b0
            j = min(j, max(ssez - gain, 0.0) + e.lambda * cbits)
        end
        j < best[1] && (best = (j, tt))
        (eob == 0 && tt == AV1_DCT_DCT) && return AV1_DCT_DCT
    end
    best[2]
end

"The SATD (4×4 Hadamard) of the prediction error of the first transform block of `plane` with `mode`."
function av1e_mode_satd!(e::AV1EncState, plane::Int, mode::Int)
    d = e.d
    s = d.seq
    txSz = d.Lossless ? AV1_TX_4X4 : av1_get_tx_size(d, plane, d.TxSize)
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    startX = (d.MiCol >> subX) * 4
    startY = (d.MiRow >> subY) * 4
    stepX = av1_txw(txSz) >> 2
    stepY = av1_txh(txSz) >> 2
    sbMask = 15
    row = (startY << subY) >> 2
    col = (startX << subX) >> 2
    bdf = d.BlockDecoded
    haveAboveRight = bdf[((col & sbMask) >> subX) + stepX + 2, ((row & sbMask) >> subY) - 1 + 2, plane+1]
    haveBelowLeft = bdf[((col & sbMask) >> subX) - 1 + 2, ((row & sbMask) >> subY) + stepY + 2, plane+1]
    # (luma's prediction isn't needed in the frame; chroma's DC is, for av1e_cfl_alpha)
    if plane == 0
        av1_intra_pred!(d, 0, startX, startY, d.AvailL, d.AvailU, haveAboveRight, haveBelowLeft, mode, av1_txw_log2(txSz),
                        av1_txh_log2(txSz))
    else
        av1_predict_intra!(d, plane, startX, startY, d.AvailLChroma, d.AvailUChroma, haveAboveRight, haveBelowLeft, mode,
                           av1_txw_log2(txSz), av1_txh_log2(txSz))
    end
    S = e.src[plane+1]
    P = d.pred
    tw = av1_txw(txSz)
    th = av1_txh(txSz)
    av1e_satd_block(S, P, e.work, startX, startY, tw, th)
end

"""
The luma RD costs of `mode` with transform types `AV1E_TX_TYPES[t1:t2]`, for a block of one transform block inside the
visible picture: predicted once, the distortion estimated in the transform domain and nothing reconstructed (as
libaom's transform domain distortion). Returns `best` (J, mode, type) or the better trial.
"""
function av1e_luma_trials(e::AV1EncState, mode::Int, t1::Int, t2::Int, best::Tuple{Float64,Int,Int})
    d = e.d
    w = e.w
    txSz = d.TxSize
    startX = d.MiCol * 4
    startY = d.MiRow * 4
    stepX = av1_txw(txSz) >> 2
    stepY = av1_txh(txSz) >> 2
    tw = av1_txw(txSz)
    th = av1_txh(txSz)
    sbMask = 15
    bdf = d.BlockDecoded
    haveAboveRight = bdf[(d.MiCol & sbMask) + stepX + 2, (d.MiRow & sbMask) - 1 + 2, 1]
    haveBelowLeft = bdf[(d.MiCol & sbMask) - 1 + 2, (d.MiRow & sbMask) + stepY + 2, 1]
    d.YMode = mode
    av1_intra_pred!(d, 0, startX, startY, d.AvailL, d.AvailU, haveAboveRight, haveBelowLeft, mode,
                    av1_txw_log2(txSz), av1_txh_log2(txSz))
    P = d.pred
    S = e.src[1]
    R = e.res
    ssez = 0.0
    @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
        r = Float64(S[startX+j+1, startY+i+1]) - Float64(P[j+1, i+1])
        R[i+1, j+1] = r
        ssez += r * r
    end
    txSzCtx = (Int(AV1_Tx_Size_Sqr[txSz+1]) + Int(AV1_Tx_Size_Sqr_Up[txSz+1]) + 1) >> 1
    x4 = startX >> 2
    y4 = startY >> 2
    zctx = av1e_txb_ctx(d, 0, x4, y4, txSz)
    o = (txSzCtx * size(d.cdf.txb_skip, 2) + zctx) * size(d.cdf.txb_skip, 1) + 1
    zbits = AV1E_LOG2[max(1, 32768 - Int(d.cdf.txb_skip[o]))+1]
    lam = e.lambda
    mb = av1e_mode_bits(e, mode, 0, 1)
    # (the types by their column transform, each column transform done once; no other type when DCT_DCT quantizes to
    # nothing)
    stop = false
    done = -1
    txSet = av1_get_tx_set(d, txSz)
    for colTx in 0:2, t in t1:t2
        tt = AV1E_TX_TYPES[t]
        (stop || AV1_COL_TX[tt+1] != colTx || !av1_is_tx_type_in_set(d, txSet, tt)) && continue
        done == colTx || av1e_forward_cols!(e, txSz, colTx)
        done = colTx
        gain = av1e_forward_rows_quantize!(e, txSz, AV1_ROW_TX[tt+1])
        L = e.levels
        eob = av1e_eob(d, L, txSz, tt)
        (eob == 0 && tt == AV1_DCT_DCT) && (stop = true)
        j = ssez + lam * zbits
        if eob > 0
            b0 = w.bits
            av1e_coeffs!(e, 0, x4, y4, txSz, L, tt, eob)
            cbits = w.bits - b0
            w.bits = b0
            j = min(j, max(ssez - gain, 0.0) + lam * cbits)
        end
        j += lam * mb
        j < best[1] && (best = (j, mode, tt))
    end
    best
end

"""
A chroma plane's (sse, bits) with `mode` (d.UVMode, and the CFL alphas set), for a block whose chroma is one transform
block inside the visible picture: as av1e_luma_trials, nothing reconstructed (the prediction is left in the frame).
"""
function av1e_chroma_trial(e::AV1EncState, plane::Int, mode::Int)
    d = e.d
    s = d.seq
    w = e.w
    txSz = av1_get_tx_size(d, plane, d.TxSize)
    subX = s.subsampling_x
    subY = s.subsampling_y
    startX = (d.MiCol >> subX) * 4
    startY = (d.MiRow >> subY) * 4
    stepX = av1_txw(txSz) >> 2
    stepY = av1_txh(txSz) >> 2
    tw = av1_txw(txSz)
    th = av1_txh(txSz)
    sbMask = 15
    row = (startY << subY) >> 2
    col = (startX << subX) >> 2
    bdf = d.BlockDecoded
    haveAboveRight = bdf[((col & sbMask) >> subX) + stepX + 2, ((row & sbMask) >> subY) - 1 + 2, plane+1]
    haveBelowLeft = bdf[((col & sbMask) >> subX) - 1 + 2, ((row & sbMask) >> subY) + stepY + 2, plane+1]
    isCfl = mode == AV1_UV_CFL_PRED
    av1_predict_intra!(d, plane, startX, startY, d.AvailLChroma, d.AvailUChroma, haveAboveRight, haveBelowLeft,
                       isCfl ? AV1_DC_PRED : mode, av1_txw_log2(txSz), av1_txh_log2(txSz))
    isCfl && av1_predict_chroma_from_luma!(d, plane, startX, startY, txSz)
    F = d.CurrFrame[plane+1]
    S = e.src[plane+1]
    R = e.res
    ssez = 0.0
    @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
        r = Float64(S[startX+j+1, startY+i+1]) - Float64(F[startX+j+1, startY+i+1])
        R[i+1, j+1] = r
        ssez += r * r
    end
    x4 = startX >> 2
    y4 = startY >> 2
    tt = av1_compute_tx_type(d, plane, txSz, x4, y4)
    txSzCtx = (Int(AV1_Tx_Size_Sqr[txSz+1]) + Int(AV1_Tx_Size_Sqr_Up[txSz+1]) + 1) >> 1
    zctx = av1e_txb_ctx(d, plane, x4, y4, txSz)
    o = (txSzCtx * size(d.cdf.txb_skip, 2) + zctx) * size(d.cdf.txb_skip, 1) + 1
    zbits = AV1E_LOG2[max(1, 32768 - Int(d.cdf.txb_skip[o]))+1]
    gain = av1e_forward_quantize!(e, plane, txSz, tt)
    L = e.levels
    eob = av1e_eob(d, L, txSz, tt)
    eob == 0 && return (ssez, zbits)
    b0 = w.bits
    av1e_coeffs!(e, plane, x4, y4, txSz, L, tt, eob)
    cbits = w.bits - b0
    w.bits = b0
    sc = max(ssez - gain, 0.0)
    sc + e.lambda * cbits < ssez + e.lambda * zbits ? (sc, cbits) : (ssez, zbits)
end

"Whether the block's chroma is one transform block a plane, inside the visible picture (for av1e_chroma_trial)."
function av1e_chroma_inside(e::AV1EncState)
    d = e.d
    s = d.seq
    (d.Lossless || !d.HasChroma) && return false
    txSz = av1_get_tx_size(d, 1, d.TxSize)
    planeSz = av1_plane_residual_size(d, d.MiSize, 1)
    (av1_block_width(planeSz) == av1_txw(txSz) && av1_block_height(planeSz) == av1_txh(txSz)) || return false
    (d.MiCol >> s.subsampling_x) * 4 + av1_txw(txSz) <= e.visw[2] && (d.MiRow >> s.subsampling_y) * 4 + av1_txh(txSz) <= e.vish[2]
end

"Whether the block's luma is one transform block inside the visible picture (for av1e_luma_trials)."
av1e_luma_inside(e::AV1EncState) = !e.d.Lossless && e.d.MiCol * 4 + av1_txw(e.d.TxSize) <= e.visw[1] &&
                                   e.d.MiRow * 4 + av1_txh(e.d.TxSize) <= e.vish[1]

"The 4-point Hadamard transform of row `i` of the 4×4 difference (bounds are the callers')."
@inline function av1e_satd_row(S::Matrix{Int32}, P::Matrix{Int}, x0::Int, y0::Int, px::Int, py::Int, i::Int)
    @inbounds begin
        a0 = Int(S[x0+1, y0+i]) - P[px+1, py+i]
        a1 = Int(S[x0+2, y0+i]) - P[px+2, py+i]
        a2 = Int(S[x0+3, y0+i]) - P[px+3, py+i]
        a3 = Int(S[x0+4, y0+i]) - P[px+4, py+i]
    end
    s0 = a0 + a1; d0 = a0 - a1; s1 = a2 + a3; d1 = a2 - a3
    (s0 + s1, d0 + d1, s0 - s1, d0 - d1)
end

"The 4×4 Hadamard SATD of S[x0+1.., y0+1..] - P[px+1.., py+1..] (halved)."
@inline function av1e_satd4x4(S::Matrix{Int32}, P::Matrix{Int}, x0::Int, y0::Int, px::Int, py::Int)
    # the rows' transforms, then the columns'
    r = (av1e_satd_row(S, P, x0, y0, px, py, 1), av1e_satd_row(S, P, x0, y0, px, py, 2),
         av1e_satd_row(S, P, x0, y0, px, py, 3), av1e_satd_row(S, P, x0, y0, px, py, 4))
    s = 0
    for j in 1:4
        a0 = r[1][j] + r[2][j]; a1 = r[1][j] - r[2][j]
        a2 = r[3][j] + r[4][j]; a3 = r[3][j] - r[4][j]
        s += abs(a0 + a2) + abs(a1 + a3) + abs(a0 - a2) + abs(a1 - a3)
    end
    s >> 1
end

"""
The sum of av1e_satd4x4 over the tw×th block S[x0+1.., y0+1..] - P[1.., 1..], 4 rows at a time: the columns'
transforms first, across the row (vectorized, in V, at least 4·tw long), then each 4×4's rows' (the same sums: the
transform is separable).
"""
function av1e_satd_block(S::Matrix{Int32}, P::Matrix{Int}, V::Vector{Int32}, x0::Int, y0::Int, tw::Int, th::Int)
    total = 0
    @inbounds for by in 0:4:(th - 1)
        @simd ivdep for x in 1:tw
            a0 = S[x0+x, y0+by+1] - P[x, by+1] % Int32
            a1 = S[x0+x, y0+by+2] - P[x, by+2] % Int32
            a2 = S[x0+x, y0+by+3] - P[x, by+3] % Int32
            a3 = S[x0+x, y0+by+4] - P[x, by+4] % Int32
            s0 = a0 + a1; d0 = a0 - a1; s1 = a2 + a3; d1 = a2 - a3
            V[x] = s0 + s1
            V[tw+x] = d0 + d1
            V[2tw+x] = s0 - s1
            V[3tw+x] = d0 - d1
        end
        for bx in 0:4:(tw - 1)
            s = 0
            for j in 0:3
                o = j * tw + bx
                b0 = Int(V[o+1]); b1 = Int(V[o+2]); b2 = Int(V[o+3]); b3 = Int(V[o+4])
                s0 = b0 + b1; d0 = b0 - b1; s1 = b2 + b3; d1 = b2 - b3
                s += abs(s0 + s1) + abs(d0 + d1) + abs(s0 - s1) + abs(d0 - d1)
            end
            total += s >> 1
        end
    end
    total
end

"The cost in bits of the mode info of the current block (skip flag excluded)."
function av1e_mode_bits(e::AV1EncState, ymode::Int, uvmode::Int, which::Int)
    d = e.d
    w = e.w
    b0 = w.bits
    cdf = d.cdf
    if which != 2
        if d.FrameIsIntra
            abovemode = Int(AV1_Intra_Mode_Context[(d.AvailU ? Int(d.YModes[d.MiCol+1, d.MiRow]) : AV1_DC_PRED)+1])
            leftmode = Int(AV1_Intra_Mode_Context[(d.AvailL ? Int(d.YModes[d.MiCol, d.MiRow+1]) : AV1_DC_PRED)+1])
            av1e_sym!(w, cdf.intra_frame_y_mode, 13, ymode, leftmode + 1, abovemode + 1)
        else
            av1e_sym!(w, cdf.y_mode, 13, ymode, Int(AV1_Size_Group[d.MiSize+1]) + 1)
        end
        (d.MiSize >= AV1_BLOCK_8X8 && AV1_V_PRED <= ymode <= AV1_D67_PRED) &&
            av1e_sym!(w, cdf.angle_delta, 7, 3, ymode - AV1_V_PRED + 1)
    end
    if which != 1 && d.HasChroma
        if av1e_cfl_allowed(d)
            av1e_sym!(w, cdf.uv_mode_cfl_allowed, 14, uvmode, ymode + 1)
        else
            av1e_sym!(w, cdf.uv_mode_cfl_not_allowed, 13, uvmode, ymode + 1)
        end
        (d.MiSize >= AV1_BLOCK_8X8 && AV1_V_PRED <= uvmode <= AV1_D67_PRED) &&
            av1e_sym!(w, cdf.angle_delta, 7, 3, uvmode - AV1_V_PRED + 1)
        uvmode == AV1_UV_CFL_PRED && av1e_cfl_alphas!(w, d, d.CflAlphaU, d.CflAlphaV)
    end
    bits = w.bits - b0
    w.bits = b0
    bits
end

"""
Write (or cost) an intra block's tx_depth (read_tx_size, with TX_MODE_SELECT): d.TxSize is the block's largest
transform size split `depth` times.
"""
function av1e_tx_depth!(w::AV1SymWriter, d::AV1Decoder, depth::Int)
    (d.TxMode != AV1_TX_MODE_SELECT || d.Lossless || d.MiSize <= AV1_BLOCK_4X4) && return nothing
    maxRect = Int(AV1_Max_Tx_Size_Rect[d.MiSize+1])
    maxTxDepth = Int(AV1_Max_Tx_Depth[d.MiSize+1])
    r, c = d.MiRow, d.MiCol
    aboveW = (d.AvailU && d.IsInters[c+1, r]) ? av1_block_width(d.MiSizes[c+1, r]) :
             d.AvailU ? av1_get_above_tx_width(d, r, c) : 0
    leftH = (d.AvailL && d.IsInters[c, r+1]) ? av1_block_height(d.MiSizes[c, r+1]) :
            d.AvailL ? av1_get_left_tx_height(d, r, c) : 0
    ctx = (aboveW >= av1_txw(maxRect)) + (leftH >= av1_txh(maxRect))
    cdf = d.cdf
    if maxTxDepth == 4
        av1e_sym!(w, cdf.tx_64x64, 3, depth, ctx + 1)
    elseif maxTxDepth == 3
        av1e_sym!(w, cdf.tx_32x32, 3, depth, ctx + 1)
    elseif maxTxDepth == 2
        av1e_sym!(w, cdf.tx_16x16, 3, depth, ctx + 1)
    else
        av1e_sym!(w, cdf.tx_8x8, 2, depth, ctx + 1)
    end
    nothing
end

function av1e_tx_depth_bits(e::AV1EncState, depth::Int)
    b0 = e.w.bits
    av1e_tx_depth!(e.w, e.d, depth)
    bits = e.w.bits - b0
    e.w.bits = b0
    bits
end

"""
Write (or cost) an inter (or intra block copy) block's transform sizes with TX_MODE_SELECT (read_var_tx_size): every
largest transform unsplit. Sets InterTxSizes as the decoder does.
"""
function av1e_var_tx!(w::AV1SymWriter, d::AV1Decoder)
    maxTx = Int(AV1_Max_Tx_Size_Rect[d.MiSize+1])
    bw4 = av1_bw4(d.MiSize)
    bh4 = av1_bh4(d.MiSize)
    txW4 = av1_txw(maxTx) >> 2
    txH4 = av1_txh(maxTx) >> 2
    sz = min(64, max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)))
    maxTxSz = av1_find_tx_size(sz, sz)
    for row in d.MiRow:txH4:(d.MiRow + bh4 - 1), col in d.MiCol:txW4:(d.MiCol + bw4 - 1)
        (row >= d.MiRows || col >= d.MiCols) && continue
        if maxTx != AV1_TX_4X4
            above = av1_get_above_tx_width(d, row, col) < av1_txw(maxTx)
            left = av1_get_left_tx_height(d, row, col) < av1_txh(maxTx)
            ctx = (Int(AV1_Tx_Size_Sqr_Up[maxTx+1]) != maxTxSz) * 3 + (4 - maxTxSz) * 6 + above + left
            av1e_sym!(w, d.cdf.txfm_split, 2, 0, ctx + 1)
        end
        for i in 0:(txH4 - 1), j in 0:(txW4 - 1)
            (row + i < d.MiRows && col + j < d.MiCols) && (d.InterTxSizes[col+j+1, row+i+1] = maxTx)
        end
    end
    nothing
end

function av1e_var_tx_bits(e::AV1EncState)
    d = e.d
    d.TxMode == AV1_TX_MODE_SELECT || return 0.0
    b0 = e.w.bits
    av1e_var_tx!(e.w, d)
    bits = e.w.bits - b0
    e.w.bits = b0
    bits
end

function av1e_skip_bits(e::AV1EncState, skip::Bool)
    d = e.d
    ctx = 0
    d.AvailU && (ctx += d.Skips[d.MiCol+1, d.MiRow])
    d.AvailL && (ctx += d.Skips[d.MiCol, d.MiRow+1])
    o = ctx * size(d.cdf.skip, 1) + 1
    p = skip ? 32768 - Int(d.cdf.skip[o]) : Int(d.cdf.skip[o])
    AV1E_LOG2[max(p, 1)+1]
end

"Write chroma from luma's alphas (read_cfl_alphas): the joint sign, then each nonzero alpha's magnitude."
function av1e_cfl_alphas!(w::AV1SymWriter, d::AV1Decoder, au::Int, av::Int)
    signU = au == 0 ? 0 : au < 0 ? 1 : 2
    signV = av == 0 ? 0 : av < 0 ? 1 : 2
    av1e_sym!(w, d.cdf.cfl_sign, 8, signU * 3 + signV - 1)
    signU != 0 && av1e_sym!(w, d.cdf.cfl_alpha, 16, abs(au) - 1, (signU - 1) * 3 + signV + 1)
    signV != 0 && av1e_sym!(w, d.cdf.cfl_alpha, 16, abs(av) - 1, (signV - 1) * 3 + signU + 1)
    nothing
end

"""
The chroma from luma alpha for `plane` (of the block's one chroma transform block, whose DC prediction is in place):
the least-squares fit of the source to the luma's AC, rounded, then its neighbours checked.
"""
function av1e_cfl_alpha(e::AV1EncState, plane::Int)
    d = e.d
    s = d.seq
    txSz = av1_get_tx_size(d, plane, d.TxSize)
    tw = av1_txw(txSz); th = av1_txh(txSz)
    subX = s.subsampling_x; subY = s.subsampling_y
    startX = (d.MiCol >> subX) * 4
    startY = (d.MiRow >> subY) * 4
    Y = d.CurrFrame[1]
    F = d.CurrFrame[plane+1]
    S = e.src[plane+1]
    L = e.res
    lumaAvg = 0
    @inbounds for i in 0:(th - 1)
        lumaY = min((startY + i) << subY, d.MaxLumaH - (1 << subY))
        for j in 0:(tw - 1)
            lumaX = min((startX + j) << subX, d.MaxLumaW - (1 << subX))
            t = 0
            for dy in 0:subY, dx in 0:subX
                t += Int(Y[lumaX+dx+1, lumaY+dy+1])
            end
            v = t << (3 - subX - subY)
            L[i+1, j+1] = v
            lumaAvg += v
        end
    end
    lumaAvg = av1_round2(lumaAvg, av1_txw_log2(txSz) + av1_txh_log2(txSz))
    sxy = 0.0; sxx = 0.0
    @inbounds for i in 1:th, j in 1:tw
        a = L[i, j] - lumaAvg
        L[i, j] = a
        sxy += a * (Float64(S[startX+j, startY+i]) - Float64(F[startX+j, startY+i]))
        sxx += a * a
    end
    sxx == 0 && return 0
    maxv = (1 << s.BitDepth) - 1
    best = (Inf, 0)
    a0 = clamp(round(Int, 64 * sxy / sxx), -16, 16)
    for a in max(-16, a0 - 1):min(16, a0 + 1)
        se = 0.0
        @inbounds for i in 1:th, j in 1:tw
            p = clamp(Int(F[startX+j, startY+i]) + av1_round2signed(a * Int(L[i, j]), 6), 0, maxv)
            r = Float64(S[startX+j, startY+i]) - p
            se += r * r
        end
        se < best[1] && (best = (se, a))
    end
    best[2]
end

"Whether the block's uv_mode CDF includes chroma from luma (as intra_frame_mode_info decides)."
av1e_cfl_allowed(d::AV1Decoder) = d.Lossless ? av1_plane_residual_size(d, d.MiSize, 1) == AV1_BLOCK_4X4 :
                                               max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)) <= 32

# DCT_DCT, ADST_DCT, DCT_ADST, ADST_ADST; and for screen content and graphics (av1e_flat_runs) the identity, V_DCT and
# H_DCT (those of the set)
const AV1E_TX_TYPES = (AV1_DCT_DCT, 1, 2, 3, AV1_IDTX, AV1_V_DCT, AV1_H_DCT)
# the inter (and intra block copy) blocks' types: those and the flipped ADSTs (FLIPADST_DCT, DCT_FLIPADST,
# FLIPADST_FLIPADST, ADST_FLIPADST, FLIPADST_ADST)
const AV1E_INTER_TX_TYPES = (AV1_DCT_DCT, 1, 2, 3, 4, 5, 6, 7, 8, AV1_IDTX, AV1_V_DCT, AV1_H_DCT)
# the speeds that try an 8×8's 8×4, 4×8 and 4×4 blocks (photos, screen content), and the cost (λ a sample) under which
# they don't
const AV1E_SUB8_SPEED = 4
const AV1E_SUB8_SPEED_SCREEN = 8
const AV1E_SUB8_COST = 2.0
# the speeds that try the 3- and 4-way partitions (HORZ_A to VERT_4)
const AV1E_EXT_SPEED = 2
# the luma modes the fastest speeds try first (DC, V, H, D45, D135, SMOOTH, SMOOTH_V, SMOOTH_H, PAETH), the
# directional modes next to each directional mode (V H D45 D135 D113 D157 D203 D67), and the chroma modes
const AV1E_FAST_MODES = (0, 1, 2, 3, 4, 9, 10, 11, 12)
const AV1E_DIR_NEIGHBOURS = ((), (5, 8), (6, 7), (8,), (5, 6), (), (), (), (), (), (), (), (), ())
const AV1E_FAST_UV_MODES = (0, 1, 2, 9, 12)
# the luma palette sizes tried (up to speed 6)
const AV1E_PALETTE_SIZES = (8, 6, 4, 2)

"Choose the modes of the block at (r, c), code it into the frame, and record it. Returns its RD cost."
function av1e_block_rd!(e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    w = e.w
    av1e_setup_block!(d, r, c, bsize)
    sn = e.snaps[end]
    av1e_save!(sn, e, r, c, bsize)
    lam = e.lambda
    sp = e.speed
    # luma: the best modes by SATD, then a full RD check of them (and of the transform types of the best, or of all of
    # them for screen content and graphics); the faster speeds look at fewer modes (the directional ones next to the
    # best of the others), fewer candidates and types
    cands = Tuple{Float64,Int}[]
    fast = sp >= 6
    for m in (fast ? AV1E_FAST_MODES : 0:12)
        sad = av1e_mode_satd!(e, 0, m)
        push!(cands, (sad + e.lambda_sad * av1e_mode_bits(e, m, 0, 1), m))
    end
    if fast
        # (the two directional neighbours of the best directional mode so far)
        bm = minimum(x -> AV1_V_PRED <= x[2] <= AV1_D67_PRED ? x : (Inf, 0), cands)[2]
        for m in AV1E_DIR_NEIGHBOURS[bm+1]
            sad = av1e_mode_satd!(e, 0, m)
            push!(cands, (sad + e.lambda_sad * av1e_mode_bits(e, m, 0, 1), m))
        end
    end
    nbest = min(length(cands), sp <= 2 ? 4 : sp <= 4 ? 3 : sp <= 6 ? 2 : 1)
    # (the best nbest in order: the costs and modes are distinct, so as sort! orders them)
    partialsort!(cands, 1:nbest)
    bsize >= AV1_BLOCK_64X64 && (nbest = min(nbest, 2))
    txSz = d.TxSize
    txSet = av1_get_tx_set(d, txSz)
    # (lossless: the Walsh-Hadamard transform, the type isn't coded)
    ntypes = (sp >= 9 || d.Lossless || txSet == AV1_TX_SET_DCTONLY) ? 1 : e.ntypes
    best = (Inf, 0, 0)
    inside = av1e_luma_inside(e)
    # (screen content and graphics: every candidate with every type; else the first)
    alltypes = e.ntypes == 7
    for k in 1:nbest
        m = cands[k][2]
        d.YMode = m
        if inside
            best = av1e_luma_trials(e, m, 1, (k == 1 || alltypes) ? ntypes : 1, best)
            continue
        end
        for t in 1:((k == 1 || alltypes) ? ntypes : 1)
            av1_is_tx_type_in_set(d, txSet, AV1E_TX_TYPES[t]) || continue
            av1e_load!(sn, e, r, c, bsize)
            sse, bits, _ = av1e_code_plane!(e, 0, m, AV1E_TX_TYPES[t], false)
            j = sse + lam * (bits + av1e_mode_bits(e, m, 0, 1))
            j < best[1] && (best = (j, m, AV1E_TX_TYPES[t]))
        end
    end
    # (the best mode's other transform types, when another mode won the first round)
    if best[2] != cands[1][2] && ntypes > 1 && sp <= 5 && !alltypes
        m = best[2]
        d.YMode = m
        inside && (best = av1e_luma_trials(e, m, 2, ntypes, best))
        for t in 2:(inside ? 1 : ntypes)
            av1_is_tx_type_in_set(d, txSet, AV1E_TX_TYPES[t]) || continue
            av1e_load!(sn, e, r, c, bsize)
            sse, bits, _ = av1e_code_plane!(e, 0, m, AV1E_TX_TYPES[t], false)
            j = sse + lam * (bits + av1e_mode_bits(e, m, 0, 1))
            j < best[1] && (best = (j, m, AV1E_TX_TYPES[t]))
        end
    end
    # a palette (screen content): of the block's values when at most 8, and (up to speed 6) of 6, 4 and 2 colours from
    # k-means when it has more
    pal = AV1EncPalette()
    counts = (av1e_palette_ok(e, bsize) && sp <= 8) ? av1e_palette_counts(e, 0, r, c, bsize) : nothing
    for nn in (sp <= 6 ? AV1E_PALETTE_SIZES : (8,))
        counts === nothing && break
        nn < 8 && length(counts) <= nn && continue
        cols = av1e_palette_kmeans(counts, nn)
        if cols !== nothing
            tp = AV1EncPalette(length(cols), [x[1] for x in cols], zeros(UInt8, av1_block_width(bsize), av1_block_height(bsize)),
                               0, Int[], Int[], zeros(UInt8, 0, 0))
            av1e_palette_map!(e, tp.mapy, 0, cols, r, c, bsize)
            av1e_use_palette!(d, tp)
            d.YMode = AV1_DC_PRED
            av1e_load!(sn, e, r, c, bsize)
            sse, bits, _ = av1e_code_plane!(e, 0, AV1_DC_PRED, AV1_DCT_DCT, false)
            j = sse + lam * (bits + av1e_palette_bits(e, tp, 0, r, c, bsize))
            j < best[1] && (best = (j, AV1_DC_PRED, AV1_DCT_DCT); pal = tp)
            d.PaletteSizeY = 0
        end
    end
    ymode = best[2]
    ytx = best[3]
    # the transform size (TX_MODE_SELECT): the largest split once or twice, each transform block with its own type
    maxRect = d.TxSize
    txd = 0
    if e.txsel && pal.ny == 0 && !d.Lossless && AV1_Max_Tx_Depth[bsize+1] > 0 &&
            best[1] > (sp >= 6 ? 2.0 : 0.0) * lam * av1_block_width(bsize) * av1_block_height(bsize)
        mb = av1e_mode_bits(e, ymode, 0, 1)
        jt = best[1] + lam * av1e_tx_depth_bits(e, 0)
        ts = maxRect
        for depth in 1:min(sp <= 5 ? 2 : 1, Int(AV1_Max_Tx_Depth[bsize+1]))
            ts = Int(AV1_Split_Tx_Size[ts+1])
            d.TxSize = ts
            av1e_load!(sn, e, r, c, bsize)
            d.YMode = ymode
            sse, bits, _ = av1e_code_plane!(e, 0, ymode, -1, false)
            j = sse + lam * (bits + mb + av1e_tx_depth_bits(e, depth))
            j < jt || break
            jt = j
            txd = depth
        end
        d.TxSize = maxRect
        for _ in 1:txd
            d.TxSize = Int(AV1_Split_Tx_Size[d.TxSize+1])
        end
    end
    av1e_load!(sn, e, r, c, bsize)
    d.YMode = ymode
    av1e_use_palette!(d, pal)
    e.cur = Vector{Int32}[]
    sseY, bitsY, nzY = av1e_code_plane!(e, 0, ymode, txd > 0 ? -1 : ytx, true)
    J = sseY + lam * (bitsY + (pal.ny > 0 ? av1e_palette_bits(e, pal, 0, r, c, bsize) : av1e_mode_bits(e, ymode, 0, 1)) +
                      av1e_tx_depth_bits(e, txd))
    nonzero = nzY
    uvmode = AV1_DC_PRED
    cflu = 0; cflv = 0
    if d.HasChroma
        # chroma: SATD over both planes, then RD of the best ones, and chroma from luma
        ccands = Tuple{Float64,Int}[]
        for m in (sp >= 6 ? AV1E_FAST_UV_MODES : 0:12)
            d.UVMode = m
            sad = av1e_mode_satd!(e, 1, m) + av1e_mode_satd!(e, 2, m)
            push!(ccands, (sad + e.lambda_sad * av1e_mode_bits(e, ymode, m, 2), m))
        end
        (sp >= 6 && !(ymode in AV1E_FAST_UV_MODES)) && (d.UVMode = ymode;
            push!(ccands, (av1e_mode_satd!(e, 1, ymode) + av1e_mode_satd!(e, 2, ymode) +
                           e.lambda_sad * av1e_mode_bits(e, ymode, ymode, 2), ymode)))
        sort!(ccands)
        cbest = (Inf, 0)
        ncur = length(e.cur)
        snc = e.snaps[end-1]
        av1e_save!(snc, e, r, c, bsize)
        tries = [ccands[k][2] for k in 1:(sp <= 4 ? 3 : sp <= 6 ? 2 : 1)]
        if sp <= 8 && av1e_cfl_allowed(d)
            d.UVMode = AV1_DC_PRED
            av1e_mode_satd!(e, 1, AV1_DC_PRED)
            d.CflAlphaU = av1e_cfl_alpha(e, 1)
            av1e_mode_satd!(e, 2, AV1_DC_PRED)
            d.CflAlphaV = av1e_cfl_alpha(e, 2)
            (d.CflAlphaU != 0 || d.CflAlphaV != 0) && push!(tries, AV1_UV_CFL_PRED)
            cflu, cflv = d.CflAlphaU, d.CflAlphaV
        end
        cinside = av1e_chroma_inside(e)
        for m in tries
            d.UVMode = m
            if cinside
                s1, b1 = av1e_chroma_trial(e, 1, m)
                s2, b2 = av1e_chroma_trial(e, 2, m)
            else
                av1e_load!(snc, e, r, c, bsize)
                s1, b1, _ = av1e_code_plane!(e, 1, m, 0, false)
                s2, b2, _ = av1e_code_plane!(e, 2, m, 0, false)
            end
            j = s1 + s2 + lam * (b1 + b2 + av1e_mode_bits(e, ymode, m, 2))
            j < cbest[1] && (cbest = (j, m))
        end
        # a chroma palette (of the blocks' U and V pairs)
        if av1e_palette_ok(e, bsize) && sp <= 8
            cols = av1e_palette_colors(e, 1, r, c, bsize, 8)
            if cols !== nothing
                bw, bh, _, _ = av1e_palette_dims(d, 1, r, c, bsize)
                tp = AV1EncPalette(pal.ny, pal.y, pal.mapy, length(cols), [x[1] for x in cols], [x[2] for x in cols],
                                   zeros(UInt8, bw, bh))
                av1e_palette_map!(e, tp.mapuv, 1, cols, r, c, bsize)
                av1e_use_palette!(d, tp)
                d.UVMode = AV1_DC_PRED
                av1e_load!(snc, e, r, c, bsize)
                s1, b1, _ = av1e_code_plane!(e, 1, AV1_DC_PRED, 0, false)
                s2, b2, _ = av1e_code_plane!(e, 2, AV1_DC_PRED, 0, false)
                j = s1 + s2 + lam * (b1 + b2 + av1e_palette_bits(e, tp, 1, r, c, bsize))
                if j < cbest[1]
                    cbest = (j, AV1_DC_PRED)
                    pal = tp
                else
                    d.PaletteSizeUV = 0
                end
            end
        end
        uvmode = cbest[2]
        (uvmode == AV1_DC_PRED && pal.nuv > 0) || (pal.nuv = 0)
        uvmode == AV1_UV_CFL_PRED || (cflu = cflv = 0)
        d.CflAlphaU, d.CflAlphaV = cflu, cflv
        av1e_load!(snc, e, r, c, bsize)
        d.UVMode = uvmode
        av1e_use_palette!(d, pal)
        s1, b1, nz1 = av1e_code_plane!(e, 1, uvmode, 0, true)
        s2, b2, nz2 = av1e_code_plane!(e, 2, uvmode, 0, true)
        J += s1 + s2 + lam * (b1 + b2 + (pal.nuv > 0 ? av1e_palette_bits(e, pal, 1, r, c, bsize) :
                                         av1e_mode_bits(e, ymode, uvmode, 2)))
        nonzero |= nz1 | nz2
    end
    skip = !nonzero
    J += lam * av1e_skip_bits(e, skip)
    # intra block copy (screen content): the best few vectors, each with the DCT and the identity transform
    ibc = false; mvr = 0; mvc = 0
    itx = d.TxSize
    if d.allow_intrabc
        d.TxSize = maxRect
        J += lam * av1e_ibc_flag_bits(e, false)
        # (none for blocks 4 samples wide or high)
        icands, p0, p1 = min(av1_bw4(bsize), av1_bh4(bsize)) > 1 ? av1e_ibc_candidates(e, r, c, bsize, sp <= 4 ? 3 : sp <= 6 ? 2 : 1) :
                         (Tuple{Float64,Int,Int}[], 0, 0)
        if !isempty(icands)
            sI = e.snaps[end-2]
            av1e_save!(sI, e, r, c, bsize)
            icur = e.cur
            ib = (J, 0, 0, 0, false)
            last = false
            for (k, (_, dy, dx)) in enumerate(icands), tt in (AV1_DCT_DCT, -1)
                # (the best candidate's transform types too: each transform block's by av1e_tx_type_search)
                (tt == -1 && (k > 1 || d.Lossless)) && continue
                av1e_load!(sn, e, r, c, bsize)
                Ji, nzi = av1e_ibc_trial!(e, dy, dx, p0, p1, tt)
                last = Ji < ib[1]
                last && (ib = (Ji, dy, dx, tt, nzi))
            end
            if ib[1] < J
                if !last
                    av1e_load!(sn, e, r, c, bsize)
                    av1e_ibc_trial!(e, ib[2], ib[3], p0, p1, ib[4])
                end
                J = ib[1]
                ibc = true; mvr = ib[2]; mvc = ib[3]; ytx = ib[4]
                skip = !ib[5]
                ymode = uvmode = AV1_DC_PRED
                cflu = cflv = 0
                pal = AV1EncPalette()
            else
                av1e_load!(sI, e, r, c, bsize)
                e.cur = icur
            end
            d.use_intrabc = false
            d.is_inter = false
        end
        ibc || (d.TxSize = itx)
    end
    # inter frames: NEARESTMV, NEARMV, GLOBALMV and NEWMV (a motion search) from LAST_FRAME
    inter = false; imode = 0
    if !d.FrameIsIntra
        d.TxSize = maxRect
        av1e_inter_setup!(d)
        J += lam * av1e_is_inter_bits(e, false)
        sI = e.snaps[end-2]
        av1e_save!(sI, e, r, c, bsize)
        icur = e.cur
        ib = (J, -1, 0, 0, false)
        last = false
        mcands = min(av1_bw4(bsize), av1_bh4(bsize)) > 1 ? av1e_inter_candidates!(e, r, c, bsize) : ()
        for (mode, m0, m1) in mcands
            av1e_load!(sn, e, r, c, bsize)
            Ji, nzi = av1e_inter_trial!(e, r, c, bsize, mode, m0, m1)
            last = Ji < ib[1]
            last && (ib = (Ji, mode, m0, m1, nzi))
        end
        if ib[2] >= 0
            if !last
                av1e_load!(sn, e, r, c, bsize)
                av1e_inter_trial!(e, r, c, bsize, ib[2], ib[3], ib[4])
            end
            J = ib[1]
            inter = true; imode = ib[2]; mvr = ib[3]; mvc = ib[4]; ytx = AV1_DCT_DCT
            skip = !ib[5]
            ymode = imode
            uvmode = AV1_DC_PRED
            cflu = cflv = 0
            pal = AV1EncPalette()
        else
            av1e_load!(sI, e, r, c, bsize)
            e.cur = icur
            d.TxSize = itx
        end
        d.is_inter = false
    end
    # commit the block's mode info
    bw4 = av1_bw4(bsize)
    bh4 = av1_bh4(bsize)
    for y in 0:(min(bh4, d.MiRows - r) - 1), x in 0:(min(bw4, d.MiCols - c) - 1)
        cc = c + x + 1; rr = r + y + 1
        d.YModes[cc, rr] = ymode
        inter || (d.UVModes[cc, rr] = uvmode)
        d.Skips[cc, rr] = skip
        d.MiSizes[cc, rr] = bsize
        d.TxSizes[cc, rr] = d.TxSize
        d.InterTxSizes[cc, rr] = d.TxSize
        d.IsInters[cc, rr] = ibc || inter
        if d.allow_intrabc
            d.RefWritten[cc, rr] = true
            d.Mvs[1, 1, cc, rr] = 8mvr
            d.Mvs[2, 1, cc, rr] = 8mvc
        end
        if !d.FrameIsIntra
            d.RefFrames[1, cc, rr] = inter ? AV1_LAST_FRAME : AV1_INTRA_FRAME
            d.RefFrames[2, cc, rr] = AV1_NONE
            d.Mvs[1, 1, cc, rr] = mvr
            d.Mvs[2, 1, cc, rr] = mvc
        end
        if e.screen
            d.PaletteSizes[cc, rr, 1] = pal.ny
            d.PaletteSizes[cc, rr, 2] = pal.nuv
            for i in 1:pal.ny
                d.PaletteColors[i, cc, rr, 1] = pal.y[i]
            end
            for i in 1:pal.nuv
                d.PaletteColors[i, cc, rr, 2] = pal.u[i]
            end
        end
    end
    d.PaletteSizeY = d.PaletteSizeUV = 0
    e.blocks[(r, c, bsize)] = AV1EncBlock(ymode, uvmode, ytx, skip, e.cur, cflu, cflv, pal, ibc, mvr, mvc, inter, imode)
    J
end

"""
The blocks (row, column, size) of `partition` (any but PARTITION_SPLIT) of the block at (r, c), in coding order (a 4-way
partition's last block only when it starts inside the frame, as decode_partition reads them).
"""
function av1e_part_blocks(d::AV1Decoder, r::Int, c::Int, bsize::Int, partition::Int)
    half = av1_bw4(bsize) >> 1
    q = half >> 1
    sub = Int(AV1_Partition_Subsize[bsize+1, partition+1])
    sq = Int(AV1_Partition_Subsize[bsize+1, AV1_PARTITION_SPLIT+1])
    partition == AV1_PARTITION_NONE && return [(r, c, bsize)]
    partition == AV1_PARTITION_HORZ && return [(r, c, sub), (r + half, c, sub)]
    partition == AV1_PARTITION_VERT && return [(r, c, sub), (r, c + half, sub)]
    partition == AV1_PARTITION_HORZ_A && return [(r, c, sq), (r, c + half, sq), (r + half, c, sub)]
    partition == AV1_PARTITION_HORZ_B && return [(r, c, sub), (r + half, c, sq), (r + half, c + half, sq)]
    partition == AV1_PARTITION_VERT_A && return [(r, c, sq), (r + half, c, sq), (r, c + half, sub)]
    partition == AV1_PARTITION_VERT_B && return [(r, c, sub), (r, c + half, sq), (r + half, c + half, sq)]
    partition == AV1_PARTITION_HORZ_4 && return [(r + k * q, c, sub) for k in 0:3 if k < 3 || r + 3q < d.MiRows]
    [(r, c + k * q, sub) for k in 0:3 if k < 3 || c + 3q < d.MiCols]
end

"The partition symbol's cost."
function av1e_partition_bits(e::AV1EncState, r::Int, c::Int, bsize::Int, partition::Int)
    d = e.d
    bsl = Int(AV1_Mi_Width_Log2[bsize+1])
    AvailU = av1_is_inside(d, r - 1, c)
    AvailL = av1_is_inside(d, r, c - 1)
    above = AvailU && AV1_Mi_Width_Log2[d.MiSizes[c+1, r]+1] < bsl
    left = AvailL && AV1_Mi_Height_Log2[d.MiSizes[c, r+1]+1] < bsl
    ctx = left * 2 + above
    cdf = bsl == 1 ? d.cdf.partition_w8 : bsl == 2 ? d.cdf.partition_w16 : bsl == 3 ? d.cdf.partition_w32 :
          d.cdf.partition_w64
    n = bsl == 1 ? 4 : 10
    w = e.w
    b0 = w.bits
    av1e_sym!(w, cdf, n, partition, ctx + 1)
    bits = w.bits - b0
    w.bits = b0
    bits
end

function av1e_search!(e::AV1EncState, r::Int, c::Int, bsize::Int, depth::Int)
    d = e.d
    (r >= d.MiRows || c >= d.MiCols) && return 0.0
    half = av1_bw4(bsize) >> 1
    hasRows = (r + half) < d.MiRows
    hasCols = (c + half) < d.MiCols
    sub = Int(AV1_Partition_Subsize[bsize+1, AV1_PARTITION_SPLIT+1])
    if !(hasRows && hasCols)
        e.parts[(r, c, bsize)] = AV1_PARTITION_SPLIT
        J = 0.0
        J += av1e_search!(e, r, c, sub, depth + 1)
        J += av1e_search!(e, r, c + half, sub, depth + 1)
        J += av1e_search!(e, r + half, c, sub, depth + 1)
        J += av1e_search!(e, r + half, c + half, sub, depth + 1)
        return J
    end
    sp = e.speed
    bsize == AV1_BLOCK_8X8 && return av1e_search8!(e, r, c, depth)
    if bsize == AV1_BLOCK_16X16 && sp >= 9
        e.parts[(r, c, bsize)] = AV1_PARTITION_NONE
        return e.lambda * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_NONE) + av1e_block_rd!(e, r, c, bsize)
    end
    s0 = e.snaps[2depth+1]
    sN = e.snaps[2depth+2]
    av1e_save!(s0, e, r, c, bsize)
    Jn = e.lambda * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_NONE) + av1e_block_rd!(e, r, c, bsize)
    best = AV1_PARTITION_NONE
    av1e_save!(sN, e, r, c, bsize)
    # (the best partition's blocks kept aside: the later trials record blocks of the same sizes and places)
    keep = Pair{NTuple{3,Int},AV1EncBlock}[]
    # (whether the search state may have moved on from sN's: the early exits below go back to it)
    tried = false
    # the rectangular halves (from 16×16 up: no 4-sample-wide chroma), at speed 5 and below
    if sp <= 5 && bsize >= AV1_BLOCK_16X16 && !(sp >= 4 && bsize >= AV1_BLOCK_64X64)
        tried = true
        for part in (AV1_PARTITION_HORZ, AV1_PARTITION_VERT)
            rsub = Int(AV1_Partition_Subsize[bsize+1, part+1])
            # (4:2:2 has no chroma block for some: a 16×32's would be 8×32)
            (e.d.seq.NumPlanes > 1 && av1_plane_residual_size(e.d, rsub, 1) == AV1_BLOCK_INVALID) && continue
            av1e_load!(s0, e, r, c, bsize)
            J = e.lambda * av1e_partition_bits(e, r, c, bsize, part) + av1e_block_rd!(e, r, c, rsub)
            J < Jn && (J += part == AV1_PARTITION_HORZ ? av1e_block_rd!(e, r + half, c, rsub) :
                                                         av1e_block_rd!(e, r, c + half, rsub))
            if J < Jn
                Jn = J
                best = part
                av1e_save!(sN, e, r, c, bsize)
                keep = [k => e.blocks[k] for k in av1e_part_blocks(e.d, r, c, bsize, part)]
            end
        end
    end
    # the 3- and 4-way partitions (AV1E_EXT_SPEED and below; not of 64×64s at speed 4 and above), each given up as soon
    # as its blocks cost more than the best so far
    if sp <= AV1E_EXT_SPEED && bsize >= AV1_BLOCK_16X16 && !(sp >= 4 && bsize >= AV1_BLOCK_64X64)
        rbest = best
        for part in AV1_PARTITION_HORZ_A:AV1_PARTITION_VERT_4
            # (pruned: the horizontal ones only after the horizontal halves beat the whole block, the vertical ones only
            # after the vertical halves did)
            horz = part == AV1_PARTITION_HORZ_A || part == AV1_PARTITION_HORZ_B || part == AV1_PARTITION_HORZ_4
            rbest != (horz ? AV1_PARTITION_HORZ : AV1_PARTITION_VERT) && continue
            blocks = av1e_part_blocks(e.d, r, c, bsize, part)
            (e.d.seq.NumPlanes > 1 && any(b -> av1_plane_residual_size(e.d, b[3], 1) == AV1_BLOCK_INVALID, blocks)) &&
                continue
            av1e_load!(s0, e, r, c, bsize)
            tried = true
            J = e.lambda * av1e_partition_bits(e, r, c, bsize, part)
            for (rr, cc, sz) in blocks
                J += av1e_block_rd!(e, rr, cc, sz)
                J >= Jn && break
            end
            if J < Jn
                Jn = J
                best = part
                av1e_save!(sN, e, r, c, bsize)
                keep = [k => e.blocks[k] for k in blocks]
            end
        end
    end
    # (the faster speeds take a whole block as it is when it's already close to the source: its luma error per sample
    # under a fraction of the quantizer's noise)
    if sp >= 7 && best == AV1_PARTITION_NONE && av1e_luma_sse(e, r, c, bsize) <=
            (sp >= 9 ? 0.3 : 0.1) * e.lambda * (av1_bw4(bsize) * av1_bh4(bsize) * 16)
        tried && av1e_load!(sN, e, r, c, bsize)
        e.parts[(r, c, bsize)] = best
        return Jn
    end
    # (and from speed 6, a 16×16 whose cost is already under λ·1.2 a sample: its 8×8s rarely do better; but for
    # screen content at speed 6 they often do)
    if sp >= (e.screen ? 7 : 6) && bsize == AV1_BLOCK_16X16 && best == AV1_PARTITION_NONE && Jn <= 1.2 * e.lambda * 256
        tried && av1e_load!(sN, e, r, c, bsize)
        e.parts[(r, c, bsize)] = best
        return Jn
    end
    av1e_load!(s0, e, r, c, bsize)
    Js = e.lambda * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_SPLIT)
    for (rr, cc) in ((r, c), (r, c + half), (r + half, c), (r + half, c + half))
        Js += av1e_search!(e, rr, cc, sub, depth + 1)
        Js > Jn && break
    end
    if Jn <= Js
        av1e_load!(sN, e, r, c, bsize)
        e.parts[(r, c, bsize)] = best
        for (k, b) in keep
            e.blocks[k] = b
        end
        return Jn
    end
    e.parts[(r, c, bsize)] = AV1_PARTITION_SPLIT
    Js
end

"""
An 8×8's partition: whole, or (at AV1E_SUB8_SPEED and below, AV1E_SUB8_SPEED_SCREEN for screen content, when whole
costs over AV1E_SUB8_COST·λ a sample) its 8×4 or 4×8 halves or 4×4 quarters, intra blocks only (no intra block copy or
inter prediction below 8×8).
"""
function av1e_search8!(e::AV1EncState, r::Int, c::Int, depth::Int)
    d = e.d
    bsize = AV1_BLOCK_8X8
    lam = e.lambda
    if e.speed > (e.screen ? AV1E_SUB8_SPEED_SCREEN : AV1E_SUB8_SPEED) || d.Lossless
        e.parts[(r, c, bsize)] = AV1_PARTITION_NONE
        return lam * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_NONE) + av1e_block_rd!(e, r, c, bsize)
    end
    s0 = e.snaps[2depth+1]
    sN = e.snaps[2depth+2]
    av1e_save!(s0, e, r, c, bsize)
    Jn = lam * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_NONE) + av1e_block_rd!(e, r, c, bsize)
    best = AV1_PARTITION_NONE
    if Jn <= AV1E_SUB8_COST * lam * 64
        e.parts[(r, c, bsize)] = best
        return Jn
    end
    av1e_save!(sN, e, r, c, bsize)
    for part in (AV1_PARTITION_HORZ, AV1_PARTITION_VERT)
        rsub = Int(AV1_Partition_Subsize[bsize+1, part+1])
        (d.seq.NumPlanes > 1 && av1_plane_residual_size(d, rsub, 1) == AV1_BLOCK_INVALID) && continue
        av1e_load!(s0, e, r, c, bsize)
        J = lam * av1e_partition_bits(e, r, c, bsize, part) + av1e_block_rd!(e, r, c, rsub)
        J < Jn && (J += part == AV1_PARTITION_HORZ ? av1e_block_rd!(e, r + 1, c, rsub) : av1e_block_rd!(e, r, c + 1, rsub))
        if J < Jn
            Jn = J
            best = part
            av1e_save!(sN, e, r, c, bsize)
        end
    end
    av1e_load!(s0, e, r, c, bsize)
    Js = lam * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_SPLIT)
    for (rr, cc) in ((r, c), (r, c + 1), (r + 1, c), (r + 1, c + 1))
        Js += av1e_block_rd!(e, rr, cc, AV1_BLOCK_4X4)
        Js > Jn && break
    end
    if Jn <= Js
        av1e_load!(sN, e, r, c, bsize)
        e.parts[(r, c, bsize)] = best
        return Jn
    end
    e.parts[(r, c, bsize)] = AV1_PARTITION_SPLIT
    Js
end

# --- writing the decided blocks ------------------------------------------------------------------------------------

function av1e_write_block!(e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    w = e.w
    s = d.seq
    b = e.blocks[(r, c, bsize)]
    av1e_setup_block!(d, r, c, bsize)
    maxRect = d.TxSize
    d.TxSize = Int(d.TxSizes[c+1, r+1])
    cdf = d.cdf
    ctx = 0
    d.AvailU && (ctx += d.Skips[c+1, r])
    d.AvailL && (ctx += d.Skips[c, r+1])
    av1e_sym!(w, cdf.skip, 2, b.skip ? 1 : 0, ctx + 1)
    d.segmentation_enabled && av1e_write_segment_id!(e, r, c, bsize, b.skip)
    # read_cdef: the 64×64's strength index, at its first block with coefficients
    if !b.skip && d.seq.enable_cdef && !d.CodedLossless && !d.allow_intrabc
        r64 = r & ~15
        c64 = c & ~15
        if d.cdef_idx[c64+1, r64+1] == -1
            v = e.cdef_fb[(c64 >> 4)+1, (r64 >> 4)+1]
            av1e_literal!(w, v, d.cdef_bits)
            d.cdef_idx[c64+1, r64+1] = v
        end
    end
    d.delta_q_present && av1e_write_deltas!(e, r, c, bsize, b.skip)
    if d.allow_intrabc
        av1e_sym!(w, cdf.intrabc, 2, b.ibc ? 1 : 0)
        if b.ibc
            d.use_intrabc = true
            d.is_inter = true
            p0, p1 = av1e_ibc_pred(d)
            av1e_ibc_mv!(w, d, 8b.mvr - p0, 8b.mvc - p1)
        end
        for y in r:(min(r + av1_bh4(bsize), d.MiRows) - 1), x in c:(min(c + av1_bw4(bsize), d.MiCols) - 1)
            d.RefWritten[x+1, y+1] = true
        end
    end
    if !d.FrameIsIntra
        av1e_inter_ctx!(d)
        if b.inter
            av1e_inter_setup!(d)
            av1e_inter_mode!(w, d, b.imode, b.mvr, b.mvc)
        else
            av1e_sym!(w, cdf.is_inter, 2, 0, av1e_is_inter_ctx(d) + 1)
        end
        for y in r:(min(r + av1_bh4(bsize), d.MiRows) - 1), x in c:(min(c + av1_bw4(bsize), d.MiCols) - 1)
            d.RefFrames[1, x+1, y+1] = b.inter ? AV1_LAST_FRAME : AV1_INTRA_FRAME
            d.RefFrames[2, x+1, y+1] = AV1_NONE
        end
    end
    if !b.ibc && !b.inter
        if d.FrameIsIntra
            abovemode = Int(AV1_Intra_Mode_Context[(d.AvailU ? Int(d.YModes[c+1, r]) : AV1_DC_PRED)+1])
            leftmode = Int(AV1_Intra_Mode_Context[(d.AvailL ? Int(d.YModes[c, r+1]) : AV1_DC_PRED)+1])
            av1e_sym!(w, cdf.intra_frame_y_mode, 13, b.ymode, leftmode + 1, abovemode + 1)
        else
            av1e_sym!(w, cdf.y_mode, 13, b.ymode, Int(AV1_Size_Group[bsize+1]) + 1)
        end
        (bsize >= AV1_BLOCK_8X8 && AV1_V_PRED <= b.ymode <= AV1_D67_PRED) &&
            av1e_sym!(w, cdf.angle_delta, 7, 3, b.ymode - AV1_V_PRED + 1)
        if d.HasChroma
            if av1e_cfl_allowed(d)
                av1e_sym!(w, cdf.uv_mode_cfl_allowed, 14, b.uvmode, b.ymode + 1)
            else
                av1e_sym!(w, cdf.uv_mode_cfl_not_allowed, 13, b.uvmode, b.ymode + 1)
            end
            (bsize >= AV1_BLOCK_8X8 && AV1_V_PRED <= b.uvmode <= AV1_D67_PRED) &&
                av1e_sym!(w, cdf.angle_delta, 7, 3, b.uvmode - AV1_V_PRED + 1)
            b.uvmode == AV1_UV_CFL_PRED && av1e_cfl_alphas!(w, d, b.cflu, b.cflv)
        end
        if av1e_palette_ok(e, bsize)
            av1e_palette_info!(w, e, b.ymode, d.HasChroma ? b.uvmode : -1, b.pal)
            # palette_tokens
            b.pal.ny > 0 && av1e_color_map!(w, e, b.pal.mapy, b.pal.ny, 0, r, c, bsize)
            b.pal.nuv > 0 && av1e_color_map!(w, e, b.pal.mapuv, b.pal.nuv, 1, r, c, bsize)
        end
    end
    d.YMode = b.ymode
    d.UVMode = b.uvmode
    # read_block_tx_size
    if b.ibc || b.inter
        (d.TxMode == AV1_TX_MODE_SELECT && !b.skip && !d.Lossless) && av1e_var_tx!(w, d)
    else
        depth = 0
        t = maxRect
        while t != d.TxSize
            t = Int(AV1_Split_Tx_Size[t+1])
            depth += 1
        end
        av1e_tx_depth!(w, d, depth)
    end
    if b.skip
        av1_reset_block_context!(d, av1_bw4(bsize), av1_bh4(bsize))
        return nothing
    end
    k = 0
    for plane in 0:(d.HasChroma ? 2 : 0)
        txSz = d.Lossless ? AV1_TX_4X4 : av1_get_tx_size(d, plane, d.TxSize)
        stepX = av1_txw(txSz) >> 2
        stepY = av1_txh(txSz) >> 2
        planeSz = av1_plane_residual_size(d, bsize, plane)
        subX = plane > 0 ? s.subsampling_x : 0
        subY = plane > 0 ? s.subsampling_y : 0
        baseX = (c >> subX) * 4
        baseY = (r >> subY) * 4
        maxX = (d.MiCols * 4) >> subX
        maxY = (d.MiRows * 4) >> subY
        for y in 0:stepY:(av1_bh4(planeSz) - 1), x in 0:stepX:(av1_bw4(planeSz) - 1)
            (baseX + 4x >= maxX || baseY + 4y >= maxY) && continue
            k += 1
            L = b.coefs[k]
            x4 = (baseX >> 2) + x
            y4 = (baseY >> 2) + y
            tt = plane == 0 ? Int(d.TxTypes[x4+1, y4+1]) : av1_compute_tx_type(d, plane, txSz, x4, y4)
            eob = isempty(L) ? 0 : av1e_eob(d, L, txSz, tt)
            cul, dcc = av1e_coeffs!(e, plane, x4, y4, txSz, L, tt, eob)
            av1e_set_txb_ctx!(d, plane, x4, y4, txSz, cul, dcc)
        end
    end
    nothing
end

"The luma squared error of the block at (r, c) (its visible part)."
function av1e_luma_sse(e::AV1EncState, r::Int, c::Int, bsize::Int)
    F = e.d.CurrFrame[1]
    S = e.src[1]
    x0 = c * 4; y0 = r * 4
    se = 0.0
    @inbounds for y in y0:(min(y0 + 4av1_bh4(bsize), e.vish[1]) - 1)
        for x in x0:(min(x0 + 4av1_bw4(bsize), e.visw[1]) - 1)
            t = Float64(S[x+1, y+1]) - Float64(F[x+1, y+1])
            se += t * t
        end
    end
    se
end

# --- intra block copy (screen content) ------------------------------------------------------------------------------

const AV1E_IBC_HB = 0x00000100000001b3
const AV1E_IBC_HC = 0x9e3779b97f4a7c15

"The source luma's 8×8 hashes (of its visible part: `vw`×`vh`)."
function av1e_ibc_hash(Y::Matrix{Int32}, vw::Int, vh::Int)
    nw = vw - 7
    nh = vh - 7
    (nw < 1 || nh < 1) && return AV1EncIBC()
    R = Matrix{UInt64}(undef, nw, vh)
    @inbounds for y in 1:vh, x in 1:nw
        a = UInt64(0)
        for k in 0:7
            a = a * AV1E_IBC_HB + reinterpret(UInt32, Y[x+k, y])
        end
        R[x, y] = a
    end
    fb = UInt64(0)
    fc = UInt64(0)
    for k in 0:7
        fb = fb * AV1E_IBC_HB + UInt64(1)
        fc = fc * AV1E_IBC_HC + UInt64(1)
    end
    flatk = fb * fc
    H = Matrix{UInt64}(undef, nw, nh)
    keys = UInt64[]
    pos = Int32[]
    @inbounds for y in 1:nh, x in 1:nw
        a = UInt64(0)
        for j in 0:7
            a = a * AV1E_IBC_HC + R[x, y+j]
        end
        H[x, y] = a
        if a != reinterpret(UInt32, Y[x, y]) * flatk
            push!(keys, a)
            push!(pos, Int32((y - 1) * nw + x - 1))
        end
    end
    # (by hash, then by position)
    o = sortperm(keys; alg = Base.Sort.DEFAULT_STABLE)
    AV1EncIBC(H, keys[o], pos[o], flatk)
end

"Whether the block may copy from (dy, dx) samples away (whole samples): libaom's av1_is_dv_valid, is_mv_valid's rule."
function av1e_ibc_valid(d::AV1Decoder, r::Int, c::Int, bsize::Int, dy::Int, dx::Int)
    (abs(8dy) >= 1 << 14 || abs(8dx) >= 1 << 14) && return false
    top = r * 4 + dy
    left = c * 4 + dx
    bottom = top + av1_block_height(bsize)
    right = left + av1_block_width(bsize)
    (top < d.MiRowStart * 4 || left < d.MiColStart * 4 || bottom > d.MiRowEnd * 4 || right > d.MiColEnd * 4) &&
        return false
    sbH = d.seq.use_128x128_superblock ? 128 : 64
    activeSbRow = (r * 4) ÷ sbH
    activeSb64Col = (c * 4) >> 6
    srcSbRow = (bottom - 1) ÷ sbH
    srcSb64Col = (right - 1) >> 6
    perRow = ((d.MiColEnd - d.MiColStart - 1) >> 4) + 1
    # (4 64×64s behind, INTRABC_DELAY_SB64, and in the wavefront)
    srcSbRow * perRow + srcSb64Col >= activeSbRow * perRow + activeSb64Col - 4 && return false
    gradient = 5 + (sbH > 64)
    (srcSbRow > activeSbRow || srcSb64Col >= activeSb64Col - 4 + gradient * (activeSbRow - srcSbRow)) && return false
    true
end

"The block's intra block copy vector prediction (find_mv_stack and assign_mv's), in eighths of a sample."
function av1e_ibc_pred(d::AV1Decoder)
    av1_ibc_find_mv_stack!(d)
    p0 = d.RefStackMv[1, 1]; p1 = d.RefStackMv[2, 1]
    if p0 == 0 && p1 == 0
        p0 = d.RefStackMv[1, 2]; p1 = d.RefStackMv[2, 2]
    end
    if p0 == 0 && p1 == 0
        sbSize4 = d.seq.use_128x128_superblock ? 32 : 16
        if d.MiRow - sbSize4 < d.MiRowStart
            p0 = 0
            p1 = -(sbSize4 * 4 + 256) * 8
        else
            p0 = -(sbSize4 * 4 * 8)
            p1 = 0
        end
    end
    (p0, p1)
end

function av1e_mv_component!(w::AV1SymWriter, d::AV1Decoder, comp::Int, v::Int)
    c = d.cdf
    av1e_sym!(w, c.mv_sign, 2, v < 0 ? 1 : 0, comp + 1, 2)
    # (whole samples: the fraction and the high precision bit aren't coded)
    t = abs(v) - 8
    if t < 16
        av1e_sym!(w, c.mv_class, 11, 0, comp + 1, 2)
        av1e_sym!(w, c.mv_class0_bit, 2, t >> 3, comp + 1, 2)
    else
        cls = av1_floorlog2(t) - 3
        dd = (t - (8 << cls)) >> 3
        av1e_sym!(w, c.mv_class, 11, cls, comp + 1, 2)
        for i in 0:(cls - 1)
            av1e_sym!(w, c.mv_bit, 2, (dd >> i) & 1, i + 1, comp + 1, 2)
        end
    end
    nothing
end

"Write an intra block copy vector's difference from its prediction (read_mv with MV_INTRABC_CONTEXT), in eighths."
function av1e_ibc_mv!(w::AV1SymWriter, d::AV1Decoder, d0::Int, d1::Int)
    av1e_sym!(w, d.cdf.mv_joint, 4, (d0 != 0 ? 2 : 0) + (d1 != 0 ? 1 : 0), 2)
    d0 != 0 && av1e_mv_component!(w, d, 0, d0)
    d1 != 0 && av1e_mv_component!(w, d, 1, d1)
    nothing
end

function av1e_ibc_flag_bits(e::AV1EncState, ibc::Bool)
    w = e.w
    b0 = w.bits
    av1e_sym!(w, e.d.cdf.intrabc, 2, ibc ? 1 : 0)
    bits = w.bits - b0
    w.bits = b0
    bits
end

function av1e_ibc_mv_bits(e::AV1EncState, d0::Int, d1::Int)
    w = e.w
    b0 = w.bits
    av1e_ibc_mv!(w, e.d, d0, d1)
    bits = w.bits - b0
    w.bits = b0
    bits
end

"""
The block's intra block copy candidates: the vector predictions and the source's exact matches (by the hashes of its
8×8s) that it may copy from, the best `n` by their luma SAD (from the reconstruction) and the vector's bits, as (cost,
dy, dx); and the prediction (p0, p1).
"""
function av1e_ibc_candidates(e::AV1EncState, r::Int, c::Int, bsize::Int, n::Int)
    d = e.d
    ib = e.ibc
    bw = av1_block_width(bsize)
    bh = av1_block_height(bsize)
    x0 = c * 4
    y0 = r * 4
    out = Tuple{Float64,Int,Int}[]
    (x0 + bw > e.visw[1] || y0 + bh > e.vish[1]) && return (out, 0, 0)
    p0, p1 = av1e_ibc_pred(d)
    cand = Tuple{Int,Int}[(p0 >> 3, p1 >> 3)]
    d.NumMvFound > 1 && push!(cand, (d.RefStackMv[1, 2] >> 3, d.RefStackMv[2, 2] >> 3))
    H = ib.h
    nw = size(H, 1)
    S = e.src[1]
    if nw > 0
        # the block's first 8×8 that isn't flat, its matches, and those whose other 8×8s match too
        key = UInt64(0); ki = -1; kj = -1
        @inbounds for j in 0:8:(bh - 8), i in 0:8:(bw - 8)
            v = H[x0+i+1, y0+j+1]
            if v != reinterpret(UInt32, S[x0+i+1, y0+j+1]) * ib.flatk
                key = v; ki = i; kj = j
                break
            end
        end
        if ki >= 0
            rg = searchsorted(ib.keys, key)
            # (the nearest first, from the end of the 64-row band)
            lim = Int32(min((((y0 >> 6) + 1) << 6), size(H, 2)) * nw)
            hi = first(rg) - 1 + searchsortedlast(view(ib.pos, rg), lim)
            found = 0
            tries = 0
            @inbounds for q in hi:-1:first(rg)
                (tries += 1) > 512 && break
                pp = Int(ib.pos[q])
                sx = pp % nw - ki
                sy = pp ÷ nw - kj
                (sx < 0 || sy < 0 || sx + bw > e.visw[1] || sy + bh > e.vish[1]) && continue
                av1e_ibc_valid(d, r, c, bsize, sy - y0, sx - x0) || continue
                same = true
                for j in 0:8:(bh - 8), i in 0:8:(bw - 8)
                    H[sx+i+1, sy+j+1] == H[x0+i+1, y0+j+1] || (same = false; break)
                end
                same || continue
                push!(cand, (sy - y0, sx - x0))
                (found += 1) >= 16 && break
            end
        end
    end
    F = d.CurrFrame[1]
    for k in eachindex(cand)
        dy, dx = cand[k]
        (k > 1 && cand[k] in view(cand, 1:(k - 1))) && continue
        av1e_ibc_valid(d, r, c, bsize, dy, dx) || continue
        sad = 0
        @inbounds for y in 0:(bh - 1), x in 0:(bw - 1)
            sad += abs(Int(S[x0+x+1, y0+y+1]) - Int(F[x0+dx+x+1, y0+dy+y+1]))
        end
        push!(out, (sad + e.lambda_sad * av1e_ibc_mv_bits(e, 8dy - p0, 8dx - p1), dy, dx))
    end
    sort!(out)
    length(out) > n && resize!(out, n)
    (out, p0, p1)
end

"""
Code the block (all its planes) as an intra block copy from (dy, dx) samples away, luma with the transform type `tt`;
the block's state has been loaded. Returns its cost (with its flags and vector) and whether it has coefficients.
"""
function av1e_ibc_trial!(e::AV1EncState, dy::Int, dx::Int, p0::Int, p1::Int, tt::Int)
    d = e.d
    d.use_intrabc = true
    d.is_inter = true
    d.YMode = AV1_DC_PRED
    d.UVMode = AV1_DC_PRED
    d.PaletteSizeY = 0
    d.PaletteSizeUV = 0
    d.Mv[1] = 8dy
    d.Mv[2] = 8dx
    av1_intrabc_predict!(d)
    e.cur = Vector{Int32}[]
    sse = 0.0
    bits = av1e_ibc_flag_bits(e, true) + av1e_ibc_mv_bits(e, 8dy - p0, 8dx - p1)
    nz = false
    for plane in 0:(d.HasChroma ? 2 : 0)
        s1, b1, z1 = av1e_code_plane!(e, plane, AV1_DC_PRED, tt, true)
        sse += s1
        bits += b1
        nz |= z1
    end
    nz && (bits += av1e_var_tx_bits(e))
    (sse + e.lambda * (bits + av1e_skip_bits(e, !nz)), nz)
end

# --- inter frames ---------------------------------------------------------------------------------------------------

"The neighbours' reference frames, as inter_frame_mode_info sets them up."
function av1e_inter_ctx!(d::AV1Decoder)
    r, c = d.MiRow, d.MiCol
    d.LeftRefFrame[1] = d.AvailL ? Int(d.RefFrames[1, c, r+1]) : AV1_INTRA_FRAME
    d.AboveRefFrame[1] = d.AvailU ? Int(d.RefFrames[1, c+1, r]) : AV1_INTRA_FRAME
    d.LeftRefFrame[2] = d.AvailL ? Int(d.RefFrames[2, c, r+1]) : AV1_NONE
    d.AboveRefFrame[2] = d.AvailU ? Int(d.RefFrames[2, c+1, r]) : AV1_NONE
    d.LeftIntra = d.LeftRefFrame[1] <= AV1_INTRA_FRAME
    d.AboveIntra = d.AboveRefFrame[1] <= AV1_INTRA_FRAME
    d.LeftSingle = d.LeftRefFrame[2] <= AV1_INTRA_FRAME
    d.AboveSingle = d.AboveRefFrame[2] <= AV1_INTRA_FRAME
    nothing
end

function av1e_is_inter_ctx(d::AV1Decoder)
    if d.AvailU && d.AvailL
        (d.LeftIntra && d.AboveIntra) ? 3 : Int(d.LeftIntra || d.AboveIntra)
    elseif d.AvailU || d.AvailL
        2 * Int(d.AvailU ? d.AboveIntra : d.LeftIntra)
    else
        0
    end
end

"An inter block's state (one reference, LAST_FRAME; the frame's filter) and its vector candidates (find_mv_stack)."
function av1e_inter_setup!(d::AV1Decoder)
    av1e_inter_ctx!(d)
    d.is_inter = true
    d.RefFrame[1] = AV1_LAST_FRAME
    d.RefFrame[2] = AV1_NONE
    d.motion_mode = AV1_SIMPLE
    d.compound_type = AV1_COMPOUND_AVERAGE
    d.interintra = false
    d.interp_filter[1] = d.interp_filter[2] = d.interpolation_filter
    av1_find_mv_stack!(d, false)
    nothing
end

function av1e_is_inter_bits(e::AV1EncState, inter::Bool)
    w = e.w
    b0 = w.bits
    av1e_sym!(w, e.d.cdf.is_inter, 2, inter ? 1 : 0, av1e_is_inter_ctx(e.d) + 1)
    bits = w.bits - b0
    w.bits = b0
    bits
end

"Write a vector component's difference (read_mv_component with MvCtx 0: quarter samples, no high precision)."
function av1e_mv_comp!(w::AV1SymWriter, d::AV1Decoder, comp::Int, v::Int)
    c = d.cdf
    k = comp + 1
    av1e_sym!(w, c.mv_sign, 2, v < 0 ? 1 : 0, k, 1)
    u = abs(v) - 1
    cls = u < 16 ? 0 : av1_floorlog2(u) - 3
    cls > 0 && (u -= 8 << cls)
    av1e_sym!(w, c.mv_class, 11, cls, k, 1)
    fr = (u >> 1) & 3
    if cls == 0
        b = u >> 3
        av1e_sym!(w, c.mv_class0_bit, 2, b, k, 1)
        av1e_sym!(w, c.mv_class0_fr, 4, fr, b + 1, k, 1)
    else
        dd = u >> 3
        for i in 0:(cls - 1)
            av1e_sym!(w, c.mv_bit, 2, (dd >> i) & 1, i + 1, k, 1)
        end
        av1e_sym!(w, c.mv_fr, 4, fr, k, 1)
    end
    nothing
end

"""
Write an inter block's is_inter, its reference (LAST_FRAME: single_ref_p1, p3 and p4 0), its mode, its reference list
index and its vector's difference (MvCtx 0), after av1e_inter_setup!.
"""
function av1e_inter_mode!(w::AV1SymWriter, d::AV1Decoder, mode::Int, m0::Int, m1::Int)
    c = d.cdf
    av1e_sym!(w, c.is_inter, 2, 1, av1e_is_inter_ctx(d) + 1)
    av1e_sym!(w, c.single_ref, 2, 0, 1, av1_ctx_single_ref_p1(d) + 1)
    av1e_sym!(w, c.single_ref, 2, 0, 3, av1_ctx_comp_ref(d) + 1)
    av1e_sym!(w, c.single_ref, 2, 0, 4, av1_ctx_comp_ref_p1(d) + 1)
    av1e_sym!(w, c.new_mv, 2, mode == AV1_NEWMV ? 0 : 1, d.NewMvContext + 1)
    if mode != AV1_NEWMV
        av1e_sym!(w, c.zero_mv, 2, mode == AV1_GLOBALMV ? 0 : 1, d.ZeroMvContext + 1)
        mode == AV1_GLOBALMV || av1e_sym!(w, c.ref_mv, 2, mode == AV1_NEARMV ? 1 : 0, d.RefMvContext + 1)
    end
    if mode == AV1_NEWMV
        # (the first candidate's: RefMvIdx 0)
        d.NumMvFound > 1 && av1e_sym!(w, c.drl_mode, 2, 0, d.DrlCtxStack[1] + 1)
        d0 = m0 - d.StackMv[1, 1, 1]
        d1 = m1 - d.StackMv[2, 1, 1]
        av1e_sym!(w, c.mv_joint, 4, (d0 != 0 ? 2 : 0) + (d1 != 0 ? 1 : 0), 1)
        d0 != 0 && av1e_mv_comp!(w, d, 0, d0)
        d1 != 0 && av1e_mv_comp!(w, d, 1, d1)
    elseif mode == AV1_NEARMV
        d.NumMvFound > 2 && av1e_sym!(w, c.drl_mode, 2, 0, d.DrlCtxStack[2] + 1)
    end
    nothing
end

function av1e_inter_mode_bits(e::AV1EncState, mode::Int, m0::Int, m1::Int)
    w = e.w
    b0 = w.bits
    av1e_inter_mode!(w, e.d, mode, m0, m1)
    bits = w.bits - b0
    w.bits = b0
    bits
end

"Set the block's vector (eighths) and reference frame in the frame's arrays, for the prediction."
function av1e_set_block_mv!(d::AV1Decoder, r::Int, c::Int, bsize::Int, m0::Int, m1::Int)
    for y in r:(min(r + av1_bh4(bsize), d.MiRows) - 1), x in c:(min(c + av1_bw4(bsize), d.MiCols) - 1)
        d.Mvs[1, 1, x+1, y+1] = m0
        d.Mvs[2, 1, x+1, y+1] = m1
        d.RefFrames[1, x+1, y+1] = AV1_LAST_FRAME
        d.RefFrames[2, x+1, y+1] = AV1_NONE
        d.IsInters[x+1, y+1] = true
    end
    nothing
end

"The luma SAD of the block against the reference `R` at whole-sample offset (dy, dx), stopping past `limit`."
function av1e_ref_sad(S::Matrix{Int32}, R::Matrix{UInt16}, x0::Int, y0::Int, bw::Int, bh::Int, dy::Int, dx::Int,
                      lastX::Int, lastY::Int, limit::Int)
    s = 0
    @inbounds for y in 0:(bh - 1)
        yy = clamp(y0 + y + dy, 0, lastY) + 1
        for x in 0:(bw - 1)
            s += abs(Int(S[x0+x+1, y0+y+1]) - Int(R[clamp(x0 + x + dx, 0, lastX)+1, yy]))
        end
        s > limit && return s
    end
    s
end

"The luma SAD of the block's prediction with the vector (m0, m1) in eighths (the decoder's interpolation)."
function av1e_pred_sad(e::AV1EncState, r::Int, c::Int, bsize::Int, m0::Int, m1::Int)
    d = e.d
    av1e_set_block_mv!(d, r, c, bsize, m0, m1)
    bw = av1_block_width(bsize)
    bh = av1_block_height(bsize)
    x0 = c * 4
    y0 = r * 4
    av1_predict_inter!(d, 0, x0, y0, bw, bh, r, c)
    F = d.CurrFrame[1]
    S = e.src[1]
    s = 0
    @inbounds for y in 0:(bh - 1), x in 0:(bw - 1)
        s += abs(Int(S[x0+x+1, y0+y+1]) - Int(F[x0+x+1, y0+y+1]))
    end
    s
end

"""
The block's inter candidates (mode, m0, m1): NEARESTMV, NEARMV, GLOBALMV, and NEWMV from a motion search (whole
samples, a diamond from the best of zero and the candidates, then half and quarter samples by the decoder's
prediction).
"""
function av1e_inter_candidates!(e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    out = Tuple{Int,Int,Int}[(AV1_NEARESTMV, d.StackMv[1, 1, 1], d.StackMv[2, 1, 1]),
                             (AV1_GLOBALMV, d.GlobalMvs[1, 1], d.GlobalMvs[2, 1])]
    d.NumMvFound > 1 && push!(out, (AV1_NEARMV, d.StackMv[1, 1, 2], d.StackMv[2, 1, 2]))
    slot = av1_ref_slot(d, d.ref_frame_idx[AV1_LAST_FRAME])
    R = slot.planes[1]
    lastX = slot.upscaled_width - 1
    lastY = slot.frame_height - 1
    bw = av1_block_width(bsize)
    bh = av1_block_height(bsize)
    x0 = c * 4
    y0 = r * 4
    S = e.src[1]
    # whole samples
    best = (typemax(Int), 0, 0)
    for (_, m0, m1) in out
        dy = (m0 + 4) >> 3
        dx = (m1 + 4) >> 3
        sd = av1e_ref_sad(S, R, x0, y0, bw, bh, dy, dx, lastX, lastY, best[1])
        sd < best[1] && (best = (sd, dy, dx))
    end
    for step in (8, 4, 2, 1)
        moved = true
        while moved
            moved = false
            for (ddy, ddx) in ((-step, 0), (step, 0), (0, -step), (0, step))
                dy = best[2] + ddy
                dx = best[3] + ddx
                (abs(dy) < 1000 && abs(dx) < 1000) || continue
                sd = av1e_ref_sad(S, R, x0, y0, bw, bh, dy, dx, lastX, lastY, best[1])
                sd < best[1] && (best = (sd, dy, dx); moved = true)
            end
        end
    end
    # half and quarter samples (eighths, even: no high precision), with the vector's bits
    d.YMode = AV1_NEWMV
    lam = e.lambda_sad
    m0 = 8best[2]
    m1 = 8best[3]
    bj = av1e_pred_sad(e, r, c, bsize, m0, m1) + lam * av1e_inter_mode_bits(e, AV1_NEWMV, m0, m1)
    for step in (4, 2)
        c0, c1 = m0, m1
        for (a, b) in ((-step, -step), (-step, 0), (-step, step), (0, -step), (0, step), (step, -step), (step, 0),
                       (step, step))
            j = av1e_pred_sad(e, r, c, bsize, c0 + a, c1 + b) + lam * av1e_inter_mode_bits(e, AV1_NEWMV, c0 + a, c1 + b)
            j < bj && (bj = j; m0 = c0 + a; m1 = c1 + b)
        end
    end
    # (NEWMV only for a vector the others haven't)
    any(x -> x[2] == m0 && x[3] == m1, out) || push!(out, (AV1_NEWMV, m0, m1))
    out
end

"""
Code the block as an inter block (mode, vector (m0, m1) in eighths) from LAST_FRAME, the state loaded: its cost (with
its mode bits) and whether it has coefficients.
"""
function av1e_inter_trial!(e::AV1EncState, r::Int, c::Int, bsize::Int, mode::Int, m0::Int, m1::Int)
    d = e.d
    d.is_inter = true
    d.YMode = mode
    d.Mv[1] = m0
    d.Mv[2] = m1
    av1e_set_block_mv!(d, r, c, bsize, m0, m1)
    av1_inter_compute_prediction!(d)
    e.cur = Vector{Int32}[]
    sse = 0.0
    bits = av1e_inter_mode_bits(e, mode, m0, m1)
    nz = false
    for plane in 0:(d.HasChroma ? 2 : 0)
        s1, b1, z1 = av1e_code_plane!(e, plane, AV1_DC_PRED, -1, true)
        sse += s1
        bits += b1
        nz |= z1
    end
    nz && (bits += av1e_var_tx_bits(e))
    (sse + e.lambda * (bits + av1e_skip_bits(e, !nz)), nz)
end

# --- palettes (screen content) --------------------------------------------------------------------------------------

"Whether the block may have a palette (palette_mode_info's condition)."
av1e_palette_ok(e::AV1EncState, bsize::Int) =
    e.screen && bsize >= AV1_BLOCK_8X8 && av1_block_width(bsize) <= 64 && av1_block_height(bsize) <= 64

"""
The fraction of the luma's samples equal to the one on their left: over 0.75 for screenshots and graphics (also those
av1e_is_screen_content doesn't take for screen content, such as small ones of antialiased text), under 0.2 for photos.
"""
function av1e_flat_runs(Y::AbstractMatrix, width::Int, height::Int)
    width < 2 && return 0.0
    n = 0
    @inbounds for y in 1:height, x in 1:(width - 1)
        Y[x, y] == Y[x+1, y] && (n += 1)
    end
    n / ((width - 1) * height)
end

"""
Screen content, as libaom judges it: many 16×16 luma blocks of 2 to 4 values (text, lines, flat graphics).
"""
function av1e_is_screen_content(Y::AbstractMatrix, width::Int, height::Int)
    nb = 0
    few = 0
    seen = zeros(Int, 4)
    for by in 0:16:(height - 16), bx in 0:16:(width - 16)
        nb += 1
        n = 0
        @inbounds for y in (by + 1):(by + 16), x in (bx + 1):(bx + 16)
            v = Int(Y[x, y])
            found = false
            for k in 1:n
                seen[k] == v && (found = true; break)
            end
            if !found
                n += 1
                n > 4 && break
                seen[n] = v
            end
            n > 4 && break
        end
        2 <= n <= 4 && (few += 1)
    end
    nb > 0 && few * 10 > nb
end

"""
The palette for one plane (or the chroma's pairs) of the block: its distinct values when at most 8, else up to
`maxn` centres from a few k-means rounds (seeded with the commonest values). Returns the colours (sorted, for
luma; by U for chroma) or nothing.
"""
function av1e_palette_colors(e::AV1EncState, plane::Int, r::Int, c::Int, bsize::Int, maxn::Int)
    counts = av1e_palette_counts(e, plane, r, c, bsize)
    counts === nothing ? nothing : av1e_palette_kmeans(counts, maxn)
end

"The counts of the block's values (luma) or U and V pairs (chroma), or nothing when over 64 or fewer than 2."
function av1e_palette_counts(e::AV1EncState, plane::Int, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    x0 = (c * 4) >> subX
    y0 = (r * 4) >> subY
    bw = av1_block_width(bsize) >> subX
    bh = av1_block_height(bsize) >> subY
    vw = min(bw, e.visw[plane+1] - x0)
    vh = min(bh, e.vish[plane+1] - y0)
    (vw <= 0 || vh <= 0) && return nothing
    S = e.src[plane+1]
    S2 = plane > 0 ? e.src[3] : S
    counts = Dict{Tuple{Int,Int},Int}()
    @inbounds for y in (y0 + 1):(y0 + vh), x in (x0 + 1):(x0 + vw)
        k = (Int(S[x, y]), plane > 0 ? Int(S2[x, y]) : 0)
        counts[k] = get(counts, k, 0) + 1
        length(counts) > 64 && return nothing
    end
    length(counts) < 2 && return nothing
    counts
end

"The palette of the values `counts` (av1e_palette_counts): as av1e_palette_colors."
function av1e_palette_kmeans(counts::Dict{Tuple{Int,Int},Int}, maxn::Int)
    length(counts) <= maxn && return sort!(collect(keys(counts)))
    # k-means from the commonest (in the order counts iterates, as before)
    kv = collect(counts)
    seeds = sort(kv, by = x -> -x[2])
    cu = Float64[seeds[i][1][1] for i in 1:maxn]
    cv = Float64[seeds[i][1][2] for i in 1:maxn]
    au = zeros(maxn); av = zeros(maxn); an = zeros(maxn)
    for _ in 1:4
        fill!(au, 0.0); fill!(av, 0.0); fill!(an, 0.0)
        @inbounds for (k, n) in kv
            best = 1; bd = Inf
            for i in 1:maxn
                dd = (k[1] - cu[i])^2 + (k[2] - cv[i])^2
                dd < bd && (bd = dd; best = i)
            end
            au[best] += n * k[1]; av[best] += n * k[2]; an[best] += n
        end
        for i in 1:maxn
            an[i] > 0 && (cu[i] = au[i] / an[i]; cv[i] = av[i] / an[i])
        end
    end
    cols = unique!(sort!([(round(Int, cu[i]), round(Int, cv[i])) for i in 1:maxn]))
    length(cols) < 2 ? nothing : cols
end

function av1e_palette_map!(e::AV1EncState, map::Matrix{UInt8}, plane::Int, cols::Vector{Tuple{Int,Int}}, r::Int, c::Int,
                           bsize::Int)
    d = e.d
    s = d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    bw, bh, ow, oh = av1e_palette_dims(d, plane, r, c, bsize)
    x0 = (c * 4) >> subX
    y0 = (r * 4) >> subY
    S = e.src[plane+1]
    S2 = plane > 0 ? e.src[3] : S
    @inbounds for i in 0:(oh - 1), j in 0:(ow - 1)
        a = Int(S[x0+j+1, y0+i+1]); b = plane > 0 ? Int(S2[x0+j+1, y0+i+1]) : 0
        best = 0; bd = typemax(Int)
        for (k, col) in enumerate(cols)
            dd = (a - col[1])^2 + (b - col[2])^2
            dd < bd && (bd = dd; best = k - 1)
        end
        map[j+1, i+1] = best
    end
    @inbounds for i in 0:(oh - 1), j in ow:(bw - 1)
        map[j+1, i+1] = map[ow, i+1]
    end
    @inbounds for i in oh:(bh - 1), j in 0:(bw - 1)
        map[j+1, i+1] = map[j+1, oh]
    end
    nothing
end

"The colour index map's block and onscreen sizes (palette_tokens)."
function av1e_palette_dims(d::AV1Decoder, plane::Int, r::Int, c::Int, bsize::Int)
    s = d.seq
    bh = av1_block_height(bsize)
    bw = av1_block_width(bsize)
    oh = min(bh, (d.MiRows - r) * 4)
    ow = min(bw, (d.MiCols - c) * 4)
    if plane > 0
        bh >>= s.subsampling_y; bw >>= s.subsampling_x
        oh >>= s.subsampling_y; ow >>= s.subsampling_x
        bw < 4 && (bw += 2; ow += 2)
        bh < 4 && (bh += 2; oh += 2)
    end
    (bw, bh, ow, oh)
end

"NS(n) in the symbol coder (as read_literal bits)."
function av1e_ns!(w::AV1SymWriter, v::Int, n::Int)
    wb = av1_floorlog2(n) + 1
    m = (1 << wb) - n
    if v < m
        av1e_literal!(w, v, wb - 1)
    else
        y = v + m
        av1e_literal!(w, y >> 1, wb - 1)
        av1e_literal!(w, y & 1, 1)
    end
    nothing
end

"Write a palette's colours (as read_palette_colors reads them: cache flags, then a literal and deltas)."
function av1e_palette_colors!(w::AV1SymWriter, d::AV1Decoder, colors::Vector{Int}, plane::Int, deltaPlusOne::Bool)
    bd = d.seq.BitDepth
    n = length(colors)
    cacheN = av1_get_palette_cache!(d, plane)
    rest = copy(colors)
    idx = 0
    for i in 1:cacheN
        idx >= n && break
        v = d.PaletteCache[i]
        k = findfirst(==(v), rest)
        av1e_literal!(w, k === nothing ? 0 : 1, 1)
        if k !== nothing
            deleteat!(rest, k)
            idx += 1
        end
    end
    isempty(rest) && return nothing
    sort!(rest)
    av1e_literal!(w, rest[1], bd)
    length(rest) == 1 && return nothing
    off = deltaPlusOne ? 1 : 0
    need = maximum(rest[i] - rest[i-1] - off for i in 2:length(rest))
    nb = need <= 0 ? 0 : av1_floorlog2(need) + 1
    extra = max(0, nb - (bd - 3))
    av1e_literal!(w, extra, 2)
    paletteBits = bd - 3 + extra
    for i in 2:length(rest)
        av1e_literal!(w, rest[i] - rest[i-1] - off, paletteBits)
        range = (1 << bd) - rest[i] - off
        paletteBits = min(paletteBits, av1_ceillog2(range))
    end
    nothing
end

"palette_mode_info for the block: has_palette_y (when DC_PRED) and has_palette_uv (when the chroma's is DC_PRED)."
function av1e_palette_info!(w::AV1SymWriter, e::AV1EncState, ymode::Int, uvmode::Int, pal::AV1EncPalette)
    d = e.d
    bd = d.seq.BitDepth
    bsizeCtx = Int(AV1_Mi_Width_Log2[d.MiSize+1]) + Int(AV1_Mi_Height_Log2[d.MiSize+1]) - 2
    if ymode == AV1_DC_PRED
        ctx = 0
        (d.AvailU && d.PaletteSizes[d.MiCol+1, d.MiRow, 1] > 0) && (ctx += 1)
        (d.AvailL && d.PaletteSizes[d.MiCol, d.MiRow+1, 1] > 0) && (ctx += 1)
        av1e_sym!(w, d.cdf.palette_y_mode, 2, pal.ny > 0 ? 1 : 0, ctx + 1, bsizeCtx + 1)
        if pal.ny > 0
            av1e_sym!(w, d.cdf.palette_y_size, 7, pal.ny - 2, bsizeCtx + 1)
            av1e_palette_colors!(w, d, pal.y, 0, true)
        end
    end
    if d.HasChroma && uvmode == AV1_DC_PRED
        av1e_sym!(w, d.cdf.palette_uv_mode, 2, pal.nuv > 0 ? 1 : 0, (pal.ny > 0 ? 1 : 0) + 1)
        if pal.nuv > 0
            n = pal.nuv
            av1e_sym!(w, d.cdf.palette_uv_size, 7, n - 2, bsizeCtx + 1)
            av1e_palette_colors!(w, d, pal.u, 1, false)
            # V: by deltas (wrapping) when they fit in fewer bits than the literals
            maxVal = 1 << bd
            deltas = Int[]
            for i in 2:n
                dv = pal.v[i] - pal.v[i-1]
                dv > maxVal >> 1 && (dv -= maxVal)
                dv < -(maxVal >> 1) && (dv += maxVal)
                push!(deltas, dv)
            end
            mx = isempty(deltas) ? 0 : maximum(abs, deltas)
            nb = mx == 0 ? 0 : av1_floorlog2(mx) + 1
            extra = max(0, nb - (bd - 4))
            dbits = 2 + bd + (n - 1) * (bd - 4 + extra) + count(!=(0), deltas)
            if extra <= 3 && dbits < n * bd
                av1e_literal!(w, 1, 1)
                av1e_literal!(w, extra, 2)
                av1e_literal!(w, pal.v[1], bd)
                for dv in deltas
                    av1e_literal!(w, abs(dv), bd - 4 + extra)
                    dv != 0 && av1e_literal!(w, dv < 0 ? 1 : 0, 1)
                end
            else
                av1e_literal!(w, 0, 1)
                for i in 1:n
                    av1e_literal!(w, pal.v[i], bd)
                end
            end
        end
    end
    nothing
end

"Write a colour index map (read_color_map): the first index, then the wavefront of the others in their contexts."
function av1e_color_map!(w::AV1SymWriter, e::AV1EncState, map::Matrix{UInt8}, n::Int, plane::Int, r::Int, c::Int,
                         bsize::Int)
    d = e.d
    _, _, ow, oh = av1e_palette_dims(d, plane, r, c, bsize)
    av1e_ns!(w, Int(map[1, 1]), n)
    cdf = (plane == 0 ? d.cdf.palette_y_color : d.cdf.palette_uv_color)[n-1]
    for i in 1:(oh + ow - 2)
        for j in min(i, ow - 1):-1:max(0, i - oh + 1)
            av1_get_palette_color_context!(d, map, i - j, j, n)
            ctx = Int(AV1_Palette_Color_Context[d.ColorContextHash+1])
            v = map[j+1, i-j+1]
            sym = 0
            for k in 1:n
                d.ColorOrder[k] == v && (sym = k - 1; break)
            end
            av1e_sym!(w, cdf, n, sym, ctx + 1)
        end
    end
    nothing
end

"""
The bits of the block's luma (`plane` 0: y_mode DC_PRED, has_palette_y and the colours, the colour map) or chroma
(1: uv_mode DC_PRED, has_palette_uv and the colours, the map) palette.
"""
function av1e_palette_bits(e::AV1EncState, pal::AV1EncPalette, plane::Int, r::Int, c::Int, bsize::Int)
    w = e.w
    b0 = w.bits
    if plane == 0
        w.bits += av1e_mode_bits(e, AV1_DC_PRED, 0, 1)
        av1e_palette_info!(w, e, AV1_DC_PRED, -1, AV1EncPalette(pal.ny, pal.y, pal.mapy, 0, Int[], Int[], pal.mapuv))
        av1e_color_map!(w, e, pal.mapy, pal.ny, 0, r, c, bsize)
    else
        w.bits += av1e_mode_bits(e, e.d.YMode, AV1_DC_PRED, 2)
        av1e_palette_info!(w, e, -1, AV1_DC_PRED, pal)
        av1e_color_map!(w, e, pal.mapuv, pal.nuv, 1, r, c, bsize)
    end
    bits = w.bits - b0
    w.bits = b0
    bits
end

"Set the decoder's state for the block's palettes (for its prediction)."
function av1e_use_palette!(d::AV1Decoder, pal::AV1EncPalette)
    d.PaletteSizeY = pal.ny
    d.PaletteSizeUV = pal.nuv
    for i in 1:pal.ny
        d.palette_colors_y[i] = pal.y[i]
    end
    # (the maps are the block's size, the decoder's 64×64)
    pal.ny > 0 && (d.ColorMapY[1:size(pal.mapy, 1), 1:size(pal.mapy, 2)] .= pal.mapy)
    for i in 1:pal.nuv
        d.palette_colors_u[i] = pal.u[i]
        d.palette_colors_v[i] = pal.v[i]
    end
    pal.nuv > 0 && (d.ColorMapUV[1:size(pal.mapuv, 1), 1:size(pal.mapuv, 2)] .= pal.mapuv)
    nothing
end

# --- loop restoration: Wiener filters ------------------------------------------------------------------------------

"Solve the small system A x = b (Gaussian elimination with pivoting); nothing when it's singular."
function av1e_solve(A::Matrix{Float64}, b::Vector{Float64})
    n = length(b)
    M = hcat(copy(A), copy(b))
    for col in 1:n
        piv = col
        for r in (col + 1):n
            abs(M[r, col]) > abs(M[piv, col]) && (piv = r)
        end
        abs(M[piv, col]) < 1e-9 * max(1.0, abs(M[1, 1])) && return nothing
        if piv != col
            for k in 1:(n + 1)
                M[col, k], M[piv, k] = M[piv, k], M[col, k]
            end
        end
        for r in 1:n
            r == col && continue
            f = M[r, col] / M[col, col]
            f == 0 && continue
            for k in col:(n + 1)
                M[r, k] -= f * M[col, k]
            end
        end
    end
    [M[i, n+1] / M[i, i] for i in 1:n]
end

"""
One direction of a separable symmetric Wiener filter by least squares: the taps `a[k]` (k = 1..nk, the distance from
the centre; the centre is 1 - 2Σa) that bring T, filtered along `dir` (1 across, 2 down), nearest to the target D - T
(measured on every `step`th row).
"""
function av1e_wiener_dir(T::Matrix{Float64}, D::Matrix{Float64}, m::Int, w::Int, h::Int, dir::Int, nk::Int, step::Int)
    A = zeros(nk, nk)
    b = zeros(nk)
    P = zeros(nk)
    @inbounds for y in 1:step:h, x in 1:w
        cx = x + m; cy = y + m
        t = T[cx, cy]
        for k in 1:nk
            P[k] = dir == 1 ? T[cx-k, cy] + T[cx+k, cy] - 2t : T[cx, cy-k] + T[cx, cy+k] - 2t
        end
        dd = D[x, y] - t
        for i in 1:nk
            b[i] += P[i] * dd
            for j in 1:nk
                A[i, j] += P[i] * P[j]
            end
        end
    end
    av1e_solve(A, b)
end

"Filter X (with margin m) along `dir` with symmetric taps a (as av1e_wiener_dir's), into T."
function av1e_wiener_apply!(T::Matrix{Float64}, X::Matrix{Float64}, a::Vector{Float64}, dir::Int)
    W, H = size(X)
    nk = length(a)
    c0 = 1 - 2sum(a)
    @inbounds for y in 1:H, x in 1:W
        v = c0 * X[x, y]
        for k in 1:nk
            if dir == 1
                v += a[k] * (X[clamp(x - k, 1, W), y] + X[clamp(x + k, 1, W), y])
            else
                v += a[k] * (X[x, clamp(y - k, 1, H)] + X[x, clamp(y + k, 1, H)])
            end
        end
        T[x, y] = v
    end
    T
end

"The unit's Wiener taps (the coded coefficients [tap, pass]: pass 1 vertical, 2 horizontal), or nothing."
function av1e_wiener_estimate(X::Matrix{Float64}, D::Matrix{Float64}, m::Int, w::Int, h::Int, chroma::Bool, step::Int)
    nk = chroma ? 2 : 3
    T = similar(X)
    # across first (the vertical filter the identity), then down, then across again
    ah = av1e_wiener_dir(X, D, m, w, h, 1, nk, step)
    ah === nothing && return nothing
    av1e_wiener_apply!(T, X, ah, 1)
    av = av1e_wiener_dir(T, D, m, w, h, 2, nk, step)
    av === nothing && return nothing
    av1e_wiener_apply!(T, X, av, 2)
    ah2 = av1e_wiener_dir(T, D, m, w, h, 1, nk, step)
    ah2 === nothing || (ah = ah2)
    co = zeros(Int, 3, 2)
    for (pass, a) in ((1, av), (2, ah)), k in 1:nk
        j = 4 - k     # coefficient 1 is the outermost tap
        co[j, pass] = clamp(round(Int, a[k] * 128), Int(AV1_Wiener_Taps_Min[j]), Int(AV1_Wiener_Taps_Max[j]))
    end
    co
end

"Write a unit's Wiener coefficients against the references (as read_lr_unit reads them), updating the references."
function av1e_wiener_coeffs!(w::AV1SymWriter, co::AbstractMatrix{<:Integer}, ref::AbstractMatrix{Int}, chroma::Bool)
    for pass in 1:2, j in (chroma ? 2 : 1):3
        av1e_signed_subexp_with_ref!(w, Int(AV1_Wiener_Taps_Min[j]), Int(AV1_Wiener_Taps_Max[j]) + 1,
                                     Int(AV1_Wiener_Taps_K[j]), ref[j, pass], Int(co[j, pass]))
        ref[j, pass] = co[j, pass]
    end
    nothing
end

function av1e_recenter(r::Int, v::Int)
    v > 2r && return v
    v >= r ? (v - r) << 1 : ((r - v) << 1) - 1
end

"encode_signed_subexp_with_ref_bool: the inverse of decode_signed_subexp_with_ref_bool."
function av1e_signed_subexp_with_ref!(w::AV1SymWriter, low::Int, high::Int, k::Int, r::Int, x::Int)
    mx = high - low
    r -= low
    x -= low
    v = (r << 1) <= mx ? av1e_recenter(r, x) : av1e_recenter(mx - 1 - r, mx - 1 - x)
    # encode_subexp_bool(mx, k, v)
    i = 0; mk = 0
    while true
        b2 = i > 0 ? k + i - 1 : k
        a = 1 << b2
        if mx <= mk + 3a
            av1e_ns!(w, v - mk, mx - mk)
            return nothing
        end
        t = v >= mk + a
        av1e_literal!(w, t ? 1 : 0, 1)
        if t
            i += 1
            mk += a
        else
            av1e_literal!(w, v - mk, b2)
            return nothing
        end
    end
end

"The restoration units read at superblock (r, c), as read_lr enumerates them: (plane, unitRow, unitCol)."
function av1e_lr_units(d::AV1Decoder, r::Int, c::Int, planes)
    s = d.seq
    out = Tuple{Int,Int,Int}[]
    for plane in planes
        subX = plane == 0 ? 0 : s.subsampling_x
        subY = plane == 0 ? 0 : s.subsampling_y
        unitSize = d.LoopRestorationSize[plane+1]
        unitRows = av1_count_units_in_frame(unitSize, av1_round2(d.FrameHeight, subY))
        unitCols = av1_count_units_in_frame(unitSize, av1_round2(d.UpscaledWidth, subX))
        unitRowStart = (r * (4 >> subY) + unitSize - 1) ÷ unitSize
        unitRowEnd = min(unitRows, ((r + 16) * (4 >> subY) + unitSize - 1) ÷ unitSize)
        unitColStart = (c * (4 >> subX) + unitSize - 1) ÷ unitSize
        unitColEnd = min(unitCols, ((c + 16) * (4 >> subX) + unitSize - 1) ÷ unitSize)
        for unitRow in unitRowStart:(unitRowEnd - 1), unitCol in unitColStart:(unitColEnd - 1)
            push!(out, (plane, unitRow, unitCol))
        end
    end
    out
end

"""
Choose the Wiener filters: each 64×64 unit's taps by least squares on the CDEF output `cd` (`deb` deblocked), kept
where they lower the error by more than their bits' cost, in the order the units are coded. Sets the decoder's
restoration state and e.lr_types / e.lr_use.
"""
function av1e_lr_search!(e::AV1EncState, deb::Vector{Matrix{UInt16}}, cd::Vector{Matrix{UInt16}})
    d = e.d
    s = d.seq
    np = s.NumPlanes
    # (the units' decisions at 3λ: their error estimates are the decoder's exact ones, but on files the filters' bits
    # pay back less than λ says)
    lam = 3 * e.lambda
    cdfs = av1_default_cdfs(d.base_q_idx)
    empty!(e.lr_use)
    d.LrType = Matrix{UInt8}[]
    d.LrWiener = Array{Int16,4}[]
    for p in 1:np
        subX = p == 1 ? 0 : s.subsampling_x
        subY = p == 1 ? 0 : s.subsampling_y
        unitSize = 64
        d.LoopRestorationSize[p] = unitSize
        d.FrameRestorationType[p] = AV1_RESTORE_WIENER
        planeW = av1_round2(d.UpscaledWidth, subX)
        planeH = av1_round2(d.FrameHeight, subY)
        unitRows = av1_count_units_in_frame(unitSize, planeH)
        unitCols = av1_count_units_in_frame(unitSize, planeW)
        push!(d.LrType, fill(UInt8(AV1_RESTORE_WIENER), unitCols, unitRows))
        push!(d.LrWiener, zeros(Int16, 3, 2, unitCols, unitRows))
        # each row's unit row (by the 64-row stripes, 8 rows up)
        rowUnit = [min(unitRows - 1, ((max(0, ((((y << subY) + 8) ÷ 64) * 64) - 8) + 8) >> subY) ÷ unitSize)
                   for y in 0:(planeH - 1)]
        S = e.src[p]
        X = cd[p]
        ok = falses(unitCols, unitRows)
        m = 3
        for ur in 0:(unitRows - 1), uc in 0:(unitCols - 1)
            ys = findfirst(==(ur), rowUnit); ye = findlast(==(ur), rowUnit)
            ys === nothing && continue
            ys -= 1; ye -= 1
            xs = uc * unitSize
            xe = uc == unitCols - 1 ? planeW - 1 : xs + unitSize - 1
            w = xe - xs + 1; h = ye - ys + 1
            Xu = Matrix{Float64}(undef, w + 2m, h + 2m)
            for yy in 1:(h + 2m), xx in 1:(w + 2m)
                Xu[xx, yy] = X[clamp(xs + xx - m - 1, 0, planeW - 1)+1, clamp(ys + yy - m - 1, 0, planeH - 1)+1]
            end
            Du = Matrix{Float64}(undef, w, h)
            for yy in 1:h, xx in 1:w
                Du[xx, yy] = S[xs+xx, ys+yy]
            end
            # (the faster speeds fit the filters to every other row)
            co = av1e_wiener_estimate(Xu, Du, m, w, h, p > 1, e.speed >= 6 ? 2 : 1)
            co === nothing && continue
            d.LrWiener[p][:, :, uc+1, ur+1] .= co
            ok[uc+1, ur+1] = true
        end
        # the filtered plane, and each unit's error with and without
        LR = copy(X)
        av1_lr_plane!(d, p - 1, deb[p], X, LR)
        seOn = zeros(unitCols, unitRows)
        seOff = zeros(unitCols, unitRows)
        vw = e.visw[p]; vh = e.vish[p]
        @inbounds for y in 0:(min(vh, planeH) - 1)
            ur = rowUnit[y+1]
            for x in 0:(min(vw, planeW) - 1)
                uc = min(unitCols - 1, x ÷ unitSize)
                t = Float64(S[x+1, y+1])
                a = t - LR[x+1, y+1]; b = t - X[x+1, y+1]
                seOn[uc+1, ur+1] += a * a
                seOff[uc+1, ur+1] += b * b
            end
        end
        # the decisions, in coding order (the coefficients coded against the last unit's that used a filter)
        use = falses(unitCols, unitRows)
        ref = zeros(Int, 3, 2)
        for i in 1:3, pass in 1:2
            ref[i, pass] = AV1_Wiener_Taps_Mid[i]
        end
        cw = AV1SymWriter(); cw.costmode = true
        on1 = AV1E_LOG2[32768 - Int(cdfs.use_wiener[1])+1]
        off1 = AV1E_LOG2[Int(cdfs.use_wiener[1])+1]
        for tr in 1:d.TileRows, tc in 1:d.TileCols
            # (the references start again in each tile)
            for i in 1:3, pass in 1:2
                ref[i, pass] = AV1_Wiener_Taps_Mid[i]
            end
            for r in d.MiRowStarts[tr]:16:(d.MiRowStarts[tr+1] - 1), c in d.MiColStarts[tc]:16:(d.MiColStarts[tc+1] - 1)
                for (_, ur, uc) in av1e_lr_units(d, r, c, (p - 1,))
                    ok[uc+1, ur+1] || continue
                    cw.bits = 0.0
                    av1e_wiener_coeffs!(cw, view(d.LrWiener[p], :, :, uc+1, ur+1), copy(ref), p > 1)
                    if seOn[uc+1, ur+1] + lam * (cw.bits + on1) < seOff[uc+1, ur+1] + lam * off1
                        use[uc+1, ur+1] = true
                        ref .= view(d.LrWiener[p], :, :, uc+1, ur+1)
                    end
                end
            end
        end
        for i in eachindex(use)
            d.LrType[p][i] = use[i] ? AV1_RESTORE_WIENER : AV1_RESTORE_NONE
        end
        push!(e.lr_use, use)
        e.lr_types[p] = any(use) ? AV1_RESTORE_WIENER : AV1_RESTORE_NONE
        d.FrameRestorationType[p] = e.lr_types[p]
    end
    d.UsesLr = any(!=(AV1_RESTORE_NONE), e.lr_types)
    nothing
end

"Write the superblock's restoration units (read_lr): use_wiener, then the coefficients against the references."
function av1e_write_lr!(e::AV1EncState, r::Int, c::Int)
    d = e.d
    planes = [p - 1 for p in 1:d.seq.NumPlanes if d.FrameRestorationType[p] != AV1_RESTORE_NONE]
    isempty(planes) && return nothing
    for (plane, ur, uc) in av1e_lr_units(d, r, c, planes)
        p = plane + 1
        use = e.lr_use[p][uc+1, ur+1]
        av1e_sym!(e.w, d.cdf.use_wiener, 2, use ? 1 : 0)
        use && av1e_wiener_coeffs!(e.w, view(d.LrWiener[p], :, :, uc+1, ur+1), view(d.RefLrWiener, :, :, p), plane > 0)
    end
    nothing
end

# --- segmentation and delta loop filter levels, for exercising decoders --------------------------------------------
# (segment, feature) => value: segment 1 lowers luma's vertical edges' level, 2 raises the horizontal ones' and lowers
# U's, 3 raises V's and the vertical ones'
const AV1E_LFTEST_SEGMENTS = Dict((1, 1) => -10, (2, 2) => 8, (2, 3) => -20, (3, 4) => 15, (3, 1) => 5)

"The segment the test pattern gives a block, and each superblock's delta loop filter levels (multiples of 4, ±16)."
av1e_lftest_segment(r::Int, c::Int) = ((r >> 1) + 2 * (c >> 1)) & 3
av1e_lftest_delta(sbr::Int, sbc::Int, i::Int) = (((3sbr + sbc + i) % 9) - 4) * 4

"Write the block's segment_id (read_segment_id: against the neighbours' prediction), when not skipped."
function av1e_write_segment_id!(e::AV1EncState, r::Int, c::Int, bsize::Int, skip::Bool)
    d = e.d
    prevUL = (d.AvailU && d.AvailL) ? Int(d.SegmentIds[c, r]) : -1
    prevU = d.AvailU ? Int(d.SegmentIds[c+1, r]) : -1
    prevL = d.AvailL ? Int(d.SegmentIds[c, r+1]) : -1
    pred = prevU == -1 ? (prevL == -1 ? 0 : prevL) : prevL == -1 ? prevU : (prevUL == prevU ? prevU : prevL)
    seg = pred
    if !skip
        want = av1e_lftest_segment(r, c)
        ctx = prevUL < 0 ? 0 : (prevUL == prevU && prevUL == prevL) ? 2 :
              (prevUL == prevU || prevUL == prevL || prevU == prevL) ? 1 : 0
        n = d.LastActiveSegId + 1
        sym = findfirst(v -> av1_neg_deinterleave(v, pred, n) == want, 0:(n - 1)) - 1
        av1e_sym!(e.w, d.cdf.segment_id, 8, sym, ctx + 1)
        seg = want
    end
    d.segment_id = seg
    for y in r:(min(r + av1_bh4(bsize), d.MiRows) - 1), x in c:(min(c + av1_bw4(bsize), d.MiCols) - 1)
        d.SegmentIds[x+1, y+1] = seg
    end
    nothing
end

"Write the superblock's delta_q (to e.sbq's qindex, or none) and delta_lf (the test pattern's levels), at its first block."
function av1e_write_deltas!(e::AV1EncState, r::Int, c::Int, bsize::Int, skip::Bool)
    d = e.d
    w = e.w
    if d.ReadDeltas && !(bsize == AV1_BLOCK_64X64 && skip)
        # the superblock's qindex (e.sbq; the decoder's CurrentQIndex before it in d.CurrentQIndex)
        tq = isempty(e.sbq) ? d.CurrentQIndex : e.sbq[(c >> 4)+1, (r >> 4)+1]
        reduced = (tq - d.CurrentQIndex) >> d.delta_q_res
        a = abs(reduced)
        av1e_sym!(w, d.cdf.delta_q, 4, min(a, 3))
        if a >= 3
            n = av1_floorlog2(a - 1)
            av1e_literal!(w, n - 1, 3)
            av1e_literal!(w, a - (1 << n) - 1, n)
        end
        a != 0 && av1e_literal!(w, reduced < 0 ? 1 : 0, 1)
        d.CurrentQIndex = clamp(d.CurrentQIndex + (reduced << d.delta_q_res), 1, 255)
    end
    if d.ReadDeltas && d.delta_lf_present && !(bsize == AV1_BLOCK_64X64 && skip)
        for i in 1:(d.seq.NumPlanes > 1 ? 4 : 2)
            reduced = (av1e_lftest_delta(r >> 4, c >> 4, i) - d.DeltaLF[i]) >> d.delta_lf_res
            a = abs(reduced)
            av1e_sym!(w, d.cdf.delta_lf_multi, 4, min(a, 3), i)
            if a >= 3
                n = av1_floorlog2(a - 1)
                av1e_literal!(w, n - 1, 3)
                av1e_literal!(w, a - (1 << n) - 1, n)
            end
            a != 0 && av1e_literal!(w, reduced < 0 ? 1 : 0, 1)
            d.DeltaLF[i] = clamp(d.DeltaLF[i] + (reduced << d.delta_lf_res), -63, 63)
        end
    end
    d.ReadDeltas = false
    d.delta_lf_present || return nothing
    for y in r:(min(r + av1_bh4(bsize), d.MiRows) - 1), x in c:(min(c + av1_bw4(bsize), d.MiCols) - 1), i in 1:4
        d.DeltaLFs[i, x+1, y+1] = d.DeltaLF[i]
    end
    nothing
end

"Keep the chosen partitions and blocks under (r, c, bsize), for writing the frame again."
function av1e_keep_chosen!(e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    (r >= d.MiRows || c >= d.MiCols) && return nothing
    half = av1_bw4(bsize) >> 1
    partition = e.parts[(r, c, bsize)]
    e.fparts[(r, c, bsize)] = partition
    sub = Int(AV1_Partition_Subsize[bsize+1, partition+1])
    if partition != AV1_PARTITION_SPLIT
        for k in av1e_part_blocks(e.d, r, c, bsize, partition)
            e.fblocks[k] = e.blocks[k]
        end
    elseif bsize == AV1_BLOCK_8X8
        for (rr, cc) in ((r, c), (r, c + 1), (r + 1, c), (r + 1, c + 1))
            e.fblocks[(rr, cc, sub)] = e.blocks[(rr, cc, sub)]
        end
    else
        for (rr, cc) in ((r, c), (r, c + half), (r + half, c), (r + half, c + half))
            av1e_keep_chosen!(e, rr, cc, sub)
        end
    end
    nothing
end

function av1e_write_partition!(e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    (r >= d.MiRows || c >= d.MiCols) && return nothing
    half = av1_bw4(bsize) >> 1
    hasRows = (r + half) < d.MiRows
    hasCols = (c + half) < d.MiCols
    partition = e.parts[(r, c, bsize)]
    w = e.w
    if hasRows && hasCols
        bsl = Int(AV1_Mi_Width_Log2[bsize+1])
        above = av1_is_inside(d, r - 1, c) && AV1_Mi_Width_Log2[d.MiSizes[c+1, r]+1] < bsl
        left = av1_is_inside(d, r, c - 1) && AV1_Mi_Height_Log2[d.MiSizes[c, r+1]+1] < bsl
        ctx = left * 2 + above
        cdf = bsl == 1 ? d.cdf.partition_w8 : bsl == 2 ? d.cdf.partition_w16 : bsl == 3 ? d.cdf.partition_w32 :
              d.cdf.partition_w64
        av1e_sym!(w, cdf, bsl == 1 ? 4 : 10, partition, ctx + 1)
    elseif hasCols || hasRows
        # split_or_horz / split_or_vert: always split
        bsl = Int(AV1_Mi_Width_Log2[bsize+1])
        above = av1_is_inside(d, r - 1, c) && AV1_Mi_Width_Log2[d.MiSizes[c+1, r]+1] < bsl
        left = av1_is_inside(d, r, c - 1) && AV1_Mi_Height_Log2[d.MiSizes[c, r+1]+1] < bsl
        ctx = left * 2 + above
        cdf = bsl == 2 ? d.cdf.partition_w16 : bsl == 3 ? d.cdf.partition_w32 : d.cdf.partition_w64
        o = ctx * size(cdf, 1)
        p(i) = Int(cdf[o+i+1]) - (i == 0 ? 0 : Int(cdf[o+i]))
        psum = if hasCols
            p(AV1_PARTITION_VERT) + p(AV1_PARTITION_SPLIT) + p(AV1_PARTITION_HORZ_A) + p(AV1_PARTITION_VERT_A) +
            p(AV1_PARTITION_VERT_B) + p(AV1_PARTITION_VERT_4)
        else
            p(AV1_PARTITION_HORZ) + p(AV1_PARTITION_SPLIT) + p(AV1_PARTITION_HORZ_A) + p(AV1_PARTITION_HORZ_B) +
            p(AV1_PARTITION_VERT_A) + p(AV1_PARTITION_HORZ_4)
        end
        av1e_symbol!(w, UInt16[32768 - psum, 32768, 0], 1, 2, 1, false)
    end
    sub = Int(AV1_Partition_Subsize[bsize+1, partition+1])
    if partition != AV1_PARTITION_SPLIT
        for (rr, cc, sz) in av1e_part_blocks(e.d, r, c, bsize, partition)
            av1e_write_block!(e, rr, cc, sz)
        end
    elseif bsize == AV1_BLOCK_8X8
        # (4×4 blocks have no partition symbol)
        av1e_write_block!(e, r, c, sub)
        av1e_write_block!(e, r, c + 1, sub)
        av1e_write_block!(e, r + 1, c, sub)
        av1e_write_block!(e, r + 1, c + 1, sub)
    else
        av1e_write_partition!(e, r, c, sub)
        av1e_write_partition!(e, r, c + half, sub)
        av1e_write_partition!(e, r + half, c, sub)
        av1e_write_partition!(e, r + half, c + half, sub)
    end
    nothing
end

# --- headers -------------------------------------------------------------------------------------------------------

function av1e_level(w::Int, h::Int)
    for (idx, maxpic, maxw, maxh) in ((0, 147456, 2048, 1152), (1, 278784, 2816, 1584), (4, 665856, 4352, 2448),
                                      (5, 1065024, 5504, 3096), (8, 2359296, 6144, 3456), (12, 8912896, 8192, 4352),
                                      (16, 35651584, 16384, 8704))
        (w * h <= maxpic && w <= maxw && h <= maxh) && return idx
    end
    31
end

"The sequence header OBU's payload."
function av1e_sequence_header(width::Int, height::Int, profile::Int, mono::Bool, colour::Bool, mc::Int = 6;
                              still::Bool = true, cdef::Bool = false, bitdepth::Int = 8, restoration::Bool = false,
                              subsampling::Int = 1)
    w = AV1BitWriter()
    av1e_put!(w, profile, 3)
    level = av1e_level(width, height)
    if still
        av1e_put!(w, 1, 1)      # still_picture
        av1e_put!(w, 1, 1)      # reduced_still_picture_header
        av1e_put!(w, level, 5)
    else
        # (a frame of an image sequence: every frame a key frame)
        av1e_put!(w, 0, 1)      # still_picture
        av1e_put!(w, 0, 1)      # reduced_still_picture_header
        av1e_put!(w, 0, 1)      # timing_info_present_flag
        av1e_put!(w, 0, 1)      # initial_display_delay_present_flag
        av1e_put!(w, 0, 5)      # operating_points_cnt_minus_1
        av1e_put!(w, 0, 12)     # operating_point_idc[0]
        av1e_put!(w, level, 5)
        level > 7 && av1e_put!(w, 0, 1)   # seq_tier
    end
    wb = max(1, 64 - leading_zeros(width - 1))
    hb = max(1, 64 - leading_zeros(height - 1))
    av1e_put!(w, wb - 1, 4)
    av1e_put!(w, hb - 1, 4)
    av1e_put!(w, width - 1, wb)
    av1e_put!(w, height - 1, hb)
    still || av1e_put!(w, 0, 1) # frame_id_numbers_present_flag
    av1e_put!(w, 0, 1)          # use_128x128_superblock
    av1e_put!(w, 0, 1)          # enable_filter_intra
    av1e_put!(w, 1, 1)          # enable_intra_edge_filter
    if !still
        av1e_put!(w, 0, 4)      # enable_interintra_compound, masked_compound, warped_motion, dual_filter
        av1e_put!(w, 0, 1)      # enable_order_hint
        av1e_put!(w, 1, 1)      # seq_choose_screen_content_tools (SELECT, as the reduced header's)
        av1e_put!(w, 1, 1)      # seq_choose_integer_mv
    end
    av1e_put!(w, 0, 1)          # enable_superres
    av1e_put!(w, cdef ? 1 : 0, 1)   # enable_cdef
    av1e_put!(w, restoration ? 1 : 0, 1)   # enable_restoration
    # color_config
    av1e_put!(w, bitdepth > 8 ? 1 : 0, 1)   # high_bitdepth (10 bits, or 12: twelve_bit is profile 2's only)
    profile == 2 && bitdepth > 8 && av1e_put!(w, bitdepth == 12 ? 1 : 0, 1)
    profile != 1 && av1e_put!(w, mono ? 1 : 0, 1)
    if colour
        av1e_put!(w, 1, 1)      # color_description_present_flag
        av1e_put!(w, 1, 8)      # BT.709 primaries
        av1e_put!(w, 13, 8)     # sRGB transfer
        av1e_put!(w, mc, 8)     # BT.601 matrix, or identity (GBR) for lossless
    else
        av1e_put!(w, 0, 1)
    end
    # (with BT.709 primaries, sRGB transfer and the identity matrix, full range 4:4:4 is implied)
    (colour && mc == 0) || av1e_put!(w, 1, 1)          # color_range: full
    if !mono
        # (profile 2 at 12 bits codes its subsampling; at 8 and 10 its 4:2:2 is implied)
        twelve = profile == 2 && bitdepth == 12 && mc != 0
        if twelve
            av1e_put!(w, subsampling == 0 ? 0 : 1, 1)        # subsampling_x
            subsampling == 0 || av1e_put!(w, subsampling == 1 ? 1 : 0, 1)   # subsampling_y
        end
        ((profile == 0 || (twelve && subsampling == 1)) && mc != 0) && av1e_put!(w, 0, 2)   # chroma_sample_position
        av1e_put!(w, 0, 1)      # separate_uv_delta_q
    end
    av1e_put!(w, 0, 1)          # film_grain_params_present
    av1e_trailing_bits!(w)
    w.buf
end

"The frame header (in a frame OBU), up to the tile group."
function av1e_frame_header!(w::AV1BitWriter, width::Int, height::Int, qindex::Int, lf::NTuple{4,Int}, numPlanes::Int;
                            still::Bool = true, cdef = nothing, lftest::Bool = false, screen::Bool = false, lr = nothing,
                            intrabc::Bool = false, inter::Bool = false, txsel::Bool = false, deltaq::Bool = false)
    if !still
        av1e_put!(w, 0, 1)      # show_existing_frame
        av1e_put!(w, inter ? 1 : 0, 2)   # frame_type: KEY_FRAME or INTER_FRAME
        av1e_put!(w, 1, 1)      # show_frame
        inter && av1e_put!(w, 0, 1)      # error_resilient_mode
    end
    av1e_put!(w, 0, 1)          # disable_cdf_update
    av1e_put!(w, screen ? 1 : 0, 1)   # allow_screen_content_tools
    screen && av1e_put!(w, 0, 1)      # force_integer_mv (SELECT in the sequence header)
    still || av1e_put!(w, 0, 1) # frame_size_override_flag
    if inter
        # primary_ref_frame (none: the default CDFs), refresh_frame_flags (slot 0), every reference slot 0
        av1e_put!(w, 7, 3)
        av1e_put!(w, 1, 8)
        for _ in 1:7
            av1e_put!(w, 0, 3)
        end
    end
    av1e_put!(w, 0, 1)          # render_and_frame_size_different
    screen && !inter && av1e_put!(w, intrabc ? 1 : 0, 1)   # allow_intrabc
    if inter
        av1e_put!(w, 0, 1)      # allow_high_precision_mv
        av1e_put!(w, 0, 1)      # is_filter_switchable: no, EIGHTTAP
        av1e_put!(w, 0, 2)
        av1e_put!(w, 0, 1)      # is_motion_mode_switchable
    end
    still || av1e_put!(w, 1, 1) # disable_frame_end_update_cdf
    # tile_info: uniform spacing, the fewest tiles allowed
    av1e_put!(w, 1, 1)
    mic = 2 * ((width + 7) >> 3)
    mir = 2 * ((height + 7) >> 3)
    sbCols = (mic + 15) >> 4
    sbRows = (mir + 15) >> 4
    minLog2TileCols = av1_tile_log2(4096 >> 6, sbCols)
    maxLog2TileCols = av1_tile_log2(1, min(sbCols, 64))
    maxLog2TileRows = av1_tile_log2(1, min(sbRows, 64))
    minLog2Tiles = max(minLog2TileCols, av1_tile_log2((4096 * 2304) >> 12, sbRows * sbCols))
    minLog2TileCols < maxLog2TileCols && av1e_put!(w, 0, 1)
    minLog2TileRows = max(minLog2Tiles - minLog2TileCols, 0)
    minLog2TileRows < maxLog2TileRows && av1e_put!(w, 0, 1)
    if minLog2TileCols > 0 || minLog2TileRows > 0
        av1e_put!(w, 0, minLog2TileCols + minLog2TileRows)   # context_update_tile_id
        av1e_put!(w, 3, 2)                                   # tile_size_bytes_minus_1
    end
    # quantization_params
    av1e_put!(w, qindex, 8)
    av1e_put!(w, 0, 1)          # DeltaQYDc
    if numPlanes > 1
        av1e_put!(w, 0, 1)      # DeltaQUDc
        av1e_put!(w, 0, 1)      # DeltaQUAc
    end
    av1e_put!(w, 0, 1)          # using_qmatrix
    if lftest && qindex > 0
        # segmentation_params: segments 1-3 change the loop filter's levels (AV1E_LFTEST_SEGMENTS)
        av1e_put!(w, 1, 1)
        for i in 0:7, j in 0:7
            v = get(AV1E_LFTEST_SEGMENTS, (i, j), nothing)
            av1e_put!(w, v === nothing ? 0 : 1, 1)
            v === nothing || av1e_put!(w, v, 1 + Int(AV1_Segmentation_Feature_Bits[j+1]))
        end
        # delta_q_params (present, res 0), delta_lf_params (present, res 1, multi)
        av1e_put!(w, 1, 1); av1e_put!(w, 0, 2)
        av1e_put!(w, 1, 1); av1e_put!(w, 1, 2); av1e_put!(w, 1, 1)
    else
        av1e_put!(w, 0, 1)      # segmentation_enabled
        if qindex > 0 && deltaq
            # delta_q_params: present, res 2 (steps of 4); delta_lf_present 0
            av1e_put!(w, 1, 1); av1e_put!(w, 2, 2)
            intrabc || av1e_put!(w, 0, 1)
        else
            qindex > 0 && av1e_put!(w, 0, 1)   # delta_q_present
        end
    end
    if qindex == 0
        # (coded lossless: no loop filter and no tx_mode)
        inter && av1e_put!(w, 0, 1)   # reference_select
        av1e_put!(w, 0, 1)      # reduced_tx_set
        inter && av1e_put!(w, 0, 7)   # global motion: is_global 0 for each reference
        return nothing
    end
    # loop_filter_params (none with intra block copy, nor CDEF and loop restoration)
    if !intrabc
        av1e_put!(w, lf[1], 6)
        av1e_put!(w, lf[2], 6)
        if numPlanes > 1 && (lf[1] > 0 || lf[2] > 0)
            av1e_put!(w, lf[3], 6)
            av1e_put!(w, lf[4], 6)
        end
        av1e_put!(w, 0, 3)      # loop_filter_sharpness
        av1e_put!(w, 0, 1)      # loop_filter_delta_enabled
    end
    if cdef !== nothing && !intrabc
        # cdef_params: damping, bits, then each strength (the secondary ones' 4 coded as 3)
        damping, bits, ys, uvs = cdef
        av1e_put!(w, damping - 3, 2)
        av1e_put!(w, bits, 2)
        for i in 1:(1 << bits)
            av1e_put!(w, ys[i][1], 4)
            av1e_put!(w, min(ys[i][2], 3), 2)
            if numPlanes > 1
                av1e_put!(w, uvs[i][1], 4)
                av1e_put!(w, min(uvs[i][2], 3), 2)
            end
        end
    end
    if lr !== nothing && !intrabc
        # lr_params (`lr`: each plane's type, and whether the chroma is 4:2:0): the types (0 none, 2 Wiener), then
        # 64-sample units for all the planes
        types, is420 = lr
        for t in types
            av1e_put!(w, t == AV1_RESTORE_WIENER ? 2 : 0, 2)
        end
        if any(!=(AV1_RESTORE_NONE), types)
            av1e_put!(w, 0, 1)                 # lr_unit_shift
            (is420 && any(!=(AV1_RESTORE_NONE), types[2:end])) && av1e_put!(w, 0, 1)   # lr_uv_shift
        end
    end
    av1e_put!(w, txsel ? 1 : 0, 1)   # tx_mode_select: TX_MODE_SELECT or TX_MODE_LARGEST
    inter && av1e_put!(w, 0, 1) # reference_select
    av1e_put!(w, 0, 1)          # reduced_tx_set
    inter && av1e_put!(w, 0, 7) # global motion: is_global 0 for each reference
    nothing
end

"Whether the reference decoder's last frame (slot 0) can be the reference of this one: its size and depth."
function av1e_can_refer(ref::AV1Decoder, width::Int, height::Int, bitdepth::Int)
    slot = ref.refs[1]
    slot !== nothing && slot.valid && slot.upscaled_width == width && slot.frame_height == height &&
        slot.bit_depth == bitdepth
end

"The quality (0-100, as libavif's) as a base_q_idx: libavif's quantizer and libaom's quantizer to qindex table."
function av1e_qindex(quality::Integer)
    q = clamp(quality, 0, 100)
    quantizer = ((100 - q) * 63 + 50) ÷ 100
    qi = quantizer == 63 ? 255 : quantizer == 62 ? 249 : 4 * quantizer
    max(qi, 1)
end

"""
    av1_encode_planes(planes, width, height; quality=80, subsampling=1, bitdepth=8, colour=true, speed=6)
        -> (sequence_header_obu, obus, profile, state)

Encode planes of `bitdepth` (8, 10 or 12) bit samples (`[x+1, y+1]`: one plane for monochrome, or Y, U and V, the chroma
at `(width+1)÷2` across and down when `subsampling` is 1 (4:2:0), across only when 2 (4:2:2), full size when 0
(4:4:4)) as an AV1 key frame. `speed` (0-10) trades the search's thoroughness for time. `aq`: adaptive quantization
(each 64×64's qindex from its activity, av1e_aq_map, coded as delta_q; not for lossless, inter or intra block copy
frames).
"""
function av1_encode_planes(planes::Vector{<:AbstractMatrix{<:Unsigned}}, width::Int, height::Int; quality::Integer = 80,
                           subsampling::Int = 1, colour::Bool = true, lossless::Bool = false, rd_scale::Float64 = 0.05, deadzone::Float64 = 0.42,
                           still::Bool = true, speed::Integer = 6, bitdepth::Integer = 8, lftest::Bool = false,
                           intrabc::Bool = true, ref::Union{Nothing,AV1Decoder} = nothing, aq::Bool = false)
    mono = length(planes) == 1
    bitdepth in (8, 10, 12) || throw(ArgumentError("the AV1 encoder writes 8, 10 or 12 bits"))
    bitdepth = Int(bitdepth)
    # (12 bits: the professional profile, whatever the subsampling)
    profile = bitdepth == 12 ? 2 : mono ? 0 : subsampling == 0 ? 1 : subsampling == 2 ? 2 : 0
    qindex = lossless ? 0 : av1e_qindex(quality)
    speed = clamp(Int(speed), 0, 10)
    usecdef = !lossless && speed <= 9
    uselr = !lossless && speed <= 7
    seqpay = av1e_sequence_header(width, height, profile, mono, colour, (lossless && !mono) ? 0 : 6; still, cdef = usecdef,
                                  bitdepth, restoration = uselr, subsampling)
    is420 = !mono && subsampling == 1
    # the deblocking level: libaom's guess for key frames from the quantizer (in 8-bit terms)
    acq = av1_ac_q(8, qindex)
    lvl = clamp(((acq * 20723 + 1015158 + (1 << 17)) >> 18) - 4, 0, 63)
    lvlc = clamp(lvl ÷ 2, 0, 63)
    hdr = AV1BitWriter()
    np = mono ? 1 : 3
    # (with CDEF on, the search's header has one strength of zero, which costs no bits in the blocks)
    # palettes and intra block copy for screen content (as libaom, which allows intra block copy with the screen
    # content tools, then turns it off when no block uses it; the copies turn the loop filters off)
    # an inter frame from the reference decoder's last frame (slot 0); a key frame again when most of it is intra
    inter = !still && ref !== nothing && av1e_can_refer(ref, width, height, bitdepth)
    screen = !inter && speed <= 7 && av1e_is_screen_content(planes[1], width, height)
    ibc = intrabc && screen && !lftest
    sfilters = usecdef || uselr
    txsel = !lossless && speed <= 8
    usecdef &= !ibc
    uselr &= !ibc
    deltaq = aq && !lossless && !inter && !ibc && !lftest && qindex > 0
    av1e_frame_header!(hdr, width, height, qindex, (lvl, lvl, lvlc, lvlc), np; still,
                       cdef = usecdef ? (3, 0, [(0, 0)], [(0, 0)]) : nothing, lftest, screen,
                       lr = uselr ? (zeros(Int, np), is420) : nothing, intrabc = ibc, inter, txsel, deltaq)
    av1e_byte_align!(hdr)
    # parse the headers with the decoder, for the frame's state
    d = AV1Decoder(data = seqpay)
    av1_sequence_header!(d)
    inter && (d.refs = ref.refs)
    d.data = hdr.buf
    d.bitpos = 0
    av1_uncompressed_header!(d)
    av1_setup_frame!(d)
    s = d.seq
    # the source, padded to whole 8×8 blocks
    src = Matrix{Int32}[]
    visw = Int[]
    vish = Int[]
    for p in 1:np
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        pw = (((d.MiCols + 15) >> 4) * 64) >> sx
        ph = (((d.MiRows + 15) >> 4) * 64) >> sy
        vw = (width + sx) >> sx
        vh = (height + sy) >> sy
        P = planes[p]
        M = Matrix{Int32}(undef, pw, ph)
        @inbounds for y in 1:ph, x in 1:pw
            M[x, y] = P[min(x, vw), min(y, vh)]
        end
        push!(src, M)
        push!(visw, vw)
        push!(vish, vh)
    end
    lam = rd_scale * (av1_ac_q(bitdepth, qindex) / 8)^2
    e = AV1EncState(d, AV1SymWriter(), src, visw, vish, lam, sqrt(lam), deadzone, Dict{NTuple{3,Int},Int}(),
                    Dict{NTuple{3,Int},AV1EncBlock}(), [av1e_snap(d) for _ in 1:11], zeros(64, 64), zeros(64, 64),
                    zeros(64, 64), zeros(Int32, 1024), zeros(Int32, 1024), Vector{Int32}[], clamp(Int(speed), 0, 10),
                    Dict{NTuple{3,Int},Int}(), Dict{NTuple{3,Int},AV1EncBlock}(),
                    zeros(Int, (d.MiCols + 15) >> 4, (d.MiRows + 15) >> 4), screen, zeros(Int, np), Matrix{Bool}[],
                    ibc ? av1e_ibc_hash(src[1], visw[1], vish[1]) : AV1EncIBC(), txsel, zeros(size(d.cdf.coeff_base)),
                    zeros(size(d.cdf.coeff_br)), zeros(size(d.cdf.coeff_base_eob)),
                    deltaq ? av1e_aq_map(src[1], visw[1], vish[1], qindex, bitdepth) : zeros(Int, 0, 0),
                    (screen || av1e_flat_runs(planes[1], width, height) > 0.5) ? 7 : 4)
    # the search, block by block, each superblock written as soon as it's chosen (so the symbol costs follow the
    # adapting CDFs)
    tiles = av1e_tiles!(e, true)
    if inter
        a = sum((b.inter ? 1 : 0) * av1_bw4(k[3]) * av1_bh4(k[3]) for (k, b) in e.fblocks; init = 0)
        2a < d.MiCols * d.MiRows &&
            return av1_encode_planes(planes, width, height; quality, subsampling, colour, lossless, rd_scale, deadzone,
                                     still, speed, bitdepth, lftest, intrabc)
    end
    (ibc && sfilters && !any(b -> b.ibc, values(e.fblocks))) &&
        return av1_encode_planes(planes, width, height; quality, subsampling, colour, lossless, rd_scale, deadzone, still,
                                 speed, bitdepth, lftest, intrabc = false, ref)
    if usecdef || uselr
        # CDEF's strengths, chosen on the whole deblocked frame, then the Wiener filters on its output; then the
        # frame's header and tiles again
        cdefp = nothing
        if usecdef
            cdefp, deb = av1e_cdef_search!(e)
            d.cdef_damping, d.cdef_bits = cdefp[1], cdefp[2]
            for i in 1:(1 << cdefp[2])
                d.cdef_y_pri_strength[i], d.cdef_y_sec_strength[i] = cdefp[3][i]
                d.cdef_uv_pri_strength[i], d.cdef_uv_sec_strength[i] = cdefp[4][i]
            end
        else
            orig = d.CurrFrame
            d.CurrFrame = [copy(m) for m in orig]
            (d.loop_filter_level[1] != 0 || d.loop_filter_level[2] != 0) && av1_lf_frame!(d)
            deb = d.CurrFrame
            d.CurrFrame = orig
        end
        if uselr
            if usecdef
                for r in 0:16:(d.MiRows - 1), c in 0:16:(d.MiCols - 1)
                    d.cdef_idx[c+1, r+1] == -1 || (d.cdef_idx[c+1, r+1] = e.cdef_fb[(c >> 4)+1, (r >> 4)+1])
                end
                orig = d.CurrFrame
                d.CurrFrame = deb
                cd = av1_cdef_frame(d)
                d.CurrFrame = orig
            else
                cd = deb
            end
            av1e_lr_search!(e, deb, cd)
        end
        hdr = AV1BitWriter()
        av1e_frame_header!(hdr, width, height, qindex, (lvl, lvl, lvlc, lvlc), np; still, cdef = cdefp, lftest, screen,
                           lr = uselr ? (e.lr_types, is420) : nothing, inter, txsel, deltaq)
        av1e_byte_align!(hdr)
        e.parts = e.fparts
        e.blocks = e.fblocks
        tiles = av1e_tiles!(e, false)
    end
    # the frame OBU: header, then the tile group
    payload = copy(hdr.buf)
    if length(tiles) > 1
        # tile_start_and_end_present_flag = 0, then byte alignment
        push!(payload, 0x00)
        for (i, t) in enumerate(tiles)
            if i < length(tiles)
                n = length(t) - 1
                append!(payload, UInt8[n & 0xff, (n >> 8) & 0xff, (n >> 16) & 0xff, (n >> 24) & 0xff])
            end
            append!(payload, t)
        end
    else
        append!(payload, tiles[1])
    end
    seq = av1e_obu(AV1_OBU_SEQUENCE_HEADER, seqpay)
    (seq, vcat(seq, av1e_obu(AV1_OBU_FRAME, payload)), profile, e)
end

"Code the frame's tiles: with `search`, choosing every superblock's partitions and modes first; else writing the chosen."
function av1e_tiles!(e::AV1EncState, search::Bool)
    d = e.d
    tiles = Vector{UInt8}[]
    (d.allow_intrabc && !search) && fill!(d.RefWritten, false)
    (!d.FrameIsIntra && !search) && fill!(d.RefFrames, AV1_NOT_WRITTEN)
    for tr in 1:d.TileRows, tc in 1:d.TileCols
        d.MiRowStart = d.MiRowStarts[tr]
        d.MiRowEnd = d.MiRowStarts[tr+1]
        d.MiColStart = d.MiColStarts[tc]
        d.MiColEnd = d.MiColStarts[tc+1]
        d.cdf = av1_default_cdfs(d.base_q_idx)
        e.w = AV1SymWriter()
        fill!(d.AboveLevelContext, 0)
        fill!(d.AboveDcContext, 0)
        fill!(d.DeltaLF, 0)
        for plane in 1:d.seq.NumPlanes, pass in 1:2, i in 1:3
            d.RefLrWiener[i, pass, plane] = AV1_Wiener_Taps_Mid[i]
        end
        d.CurrentQIndex = d.base_q_idx
        lam0 = e.lambda
        for r in d.MiRowStart:16:(d.MiRowEnd - 1)
            fill!(d.LeftLevelContext, 0)
            fill!(d.LeftDcContext, 0)
            for c in d.MiColStart:16:(d.MiColEnd - 1)
                av1_clear_cdef!(d, r, c)
                d.ReadDeltas = d.delta_q_present
                search || av1e_write_lr!(e, r, c)
                if search
                    av1_clear_block_decoded_flags!(d, r, c, 16)
                    ctxsave = (copy(d.AboveLevelContext), copy(d.AboveDcContext), copy(d.LeftLevelContext),
                               copy(d.LeftDcContext))
                    empty!(e.parts)
                    empty!(e.blocks)
                    e.w.costmode = true
                    av1e_coeff_costs!(e)
                    wq = d.CurrentQIndex
                    if !isempty(e.sbq)
                        # (the superblock's own quantizer, and λ for it)
                        q = e.sbq[(c >> 4)+1, (r >> 4)+1]
                        d.CurrentQIndex = q
                        e.lambda = lam0 * (av1_ac_q(d.seq.BitDepth, q) / av1_ac_q(d.seq.BitDepth, d.base_q_idx))^2
                        e.lambda_sad = sqrt(e.lambda)
                    end
                    av1e_search!(e, r, c, AV1_BLOCK_64X64, 0)
                    d.CurrentQIndex = wq
                    e.lambda = lam0
                    e.lambda_sad = sqrt(lam0)
                    e.w.costmode = false
                    copyto!(d.AboveLevelContext, ctxsave[1]); copyto!(d.AboveDcContext, ctxsave[2])
                    copyto!(d.LeftLevelContext, ctxsave[3]); copyto!(d.LeftDcContext, ctxsave[4])
                    av1e_keep_chosen!(e, r, c, AV1_BLOCK_64X64)
                end
                if d.allow_intrabc || !d.FrameIsIntra
                    # (the blocks are written again in the decoder's order, for the vector predictions)
                    for y in r:(min(r + 16, d.MiRows) - 1), x in c:(min(c + 16, d.MiCols) - 1)
                        d.allow_intrabc && (d.RefWritten[x+1, y+1] = false)
                        d.FrameIsIntra || (d.RefFrames[1, x+1, y+1] = d.RefFrames[2, x+1, y+1] = AV1_NOT_WRITTEN)
                    end
                end
                av1e_write_partition!(e, r, c, AV1_BLOCK_64X64)
            end
        end
        push!(tiles, av1e_done(e.w))
    end
    tiles
end

# (pri, sec) CDEF strengths to try, luma and chroma, by speed
const AV1E_CDEF_Y = ((0, 0), (2, 0), (4, 0), (6, 0), (8, 0), (2, 1), (4, 1), (6, 1), (8, 1), (10, 1), (4, 2), (8, 2),
                     (12, 2), (1, 0), (3, 1), (15, 4))
const AV1E_CDEF_UV = ((0, 0), (2, 0), (4, 0), (2, 1), (4, 1), (8, 1), (1, 0), (6, 2))

"""
Choose CDEF's strengths: each 64×64's error with each candidate (on the deblocked frame), then up to 8 (luma, chroma)
pairs chosen greedily, and how many to signal, by rate and distortion. Returns (damping, bits, luma, chroma) and sets
e.cdef_fb.
"""
function av1e_cdef_search!(e::AV1EncState)
    d = e.d
    s = d.seq
    np = s.NumPlanes
    sp = e.speed
    ny = sp <= 4 ? 16 : sp <= 6 ? 10 : 6
    nuv = np == 1 ? 1 : sp <= 4 ? 8 : sp <= 6 ? 5 : 3
    YC = AV1E_CDEF_Y[1:ny]
    UC = AV1E_CDEF_UV[1:nuv]
    damping = min(6, 3 + (d.base_q_idx >> 6))
    cs = s.BitDepth - 8
    # the deblocked frame
    orig = d.CurrFrame
    d.CurrFrame = [copy(m) for m in orig]
    (d.loop_filter_level[1] != 0 || d.loop_filter_level[2] != 0) && av1_lf_frame!(d)
    deb = d.CurrFrame
    d.CurrFrame = orig
    tmp = [copy(m) for m in deb]
    fbw = (d.MiCols + 15) >> 4
    fbh = (d.MiRows + 15) >> 4
    errY = zeros(fbw * fbh, ny)
    errUV = zeros(fbw * fbh, nuv)
    coded = falses(fbw * fbh)
    cost = zeros(Int, 8)
    partial = zeros(Int, 15, 8)
    sk = d.Skips
    for r in 0:2:(d.MiRows - 1), c in 0:2:(d.MiCols - 1)
        fb = (r >> 4) * fbw + (c >> 4) + 1
        (sk[c+1, r+1] && (r + 1 >= d.MiRows || sk[c+1, r+2]) && (c + 1 >= d.MiCols || sk[c+2, r+1]) &&
         (r + 1 >= d.MiRows || c + 1 >= d.MiCols || sk[c+2, r+2])) && continue
        coded[fb] = true
        # (the faster speeds measure every other 8×8, a checkerboard, in every other 16-row band)
        (sp >= 6 && (isodd((r >> 1) + (c >> 1)) || isodd(r >> 2))) && continue
        yDir, var = av1_cdef_direction(deb[1], r, c, s.BitDepth, cost, partial)
        for (k, (pri, sec)) in enumerate(YC)
            priStr = var != 0 ? ((pri << cs) * (4 + ((var >> 6) != 0 ? min(av1_floorlog2(var >> 6), 12) : 0)) + 8) >> 4 : 0
            dir = pri == 0 ? 0 : yDir
            av1_cdef_filter!(d, deb[1], tmp[1], 0, r, c, priStr, sec << cs, damping + cs, dir, cs)
            errY[fb, k] += av1e_block_sse(e, (priStr == 0 && sec == 0) ? deb[1] : tmp[1], 0, r, c)
        end
        np == 1 && continue
        for (k, (pri, sec)) in enumerate(UC)
            dir = pri == 0 ? 0 : Int(AV1_Cdef_Uv_Dir[yDir+1, s.subsampling_y+1, s.subsampling_x+1])
            for p in 1:2
                av1_cdef_filter!(d, deb[p+1], tmp[p+1], p, r, c, pri << cs, sec << cs, damping + cs - 1, dir, cs)
                errUV[fb, k] += av1e_block_sse(e, (pri == 0 && sec == 0) ? deb[p+1] : tmp[p+1], p, r, c)
            end
        end
    end
    fbs = findall(coded)
    # greedy: the pair that lowers the total error most, until 8
    chosen = Tuple{Int,Int}[]
    bestErr = fill(Inf, length(fbs))
    totals = Float64[]
    for _ in 1:8
        bestPair = (0, 0); bestTotal = Inf
        for a in 1:ny, b in 1:nuv
            (a, b) in chosen && continue
            t = 0.0
            @inbounds for (i, fb) in enumerate(fbs)
                t += min(bestErr[i], errY[fb, a] + errUV[fb, b])
            end
            t < bestTotal && (bestTotal = t; bestPair = (a, b))
        end
        bestPair == (0, 0) && break
        push!(chosen, bestPair)
        for (i, fb) in enumerate(fbs)
            bestErr[i] = min(bestErr[i], errY[fb, bestPair[1]] + errUV[fb, bestPair[2]])
        end
        push!(totals, bestTotal)
    end
    # how many to signal: 1, 2, 4 or 8, each index costing its bits per 64×64 (and the header's strengths)
    bits = 0
    bestJ = Inf
    for nb in 0:3
        (1 << nb) <= length(chosen) || break
        J = totals[1 << nb] + e.lambda * (nb * length(fbs) + (1 << nb) * (np > 1 ? 12 : 6))
        J < bestJ && (bestJ = J; bits = nb)
    end
    set = chosen[1:(1 << bits)]
    fill!(e.cdef_fb, 0)
    for fb in fbs
        k = argmin([errY[fb, a] + errUV[fb, b] for (a, b) in set]) - 1
        e.cdef_fb[((fb - 1) % fbw)+1, ((fb - 1) ÷ fbw)+1] = k
    end
    ((damping, bits, [YC[a] for (a, _) in set], [UC[b] for (_, b) in set]), deb)
end

"The squared error against the source of the 8×8 luma (or its chroma) block at mode-info (r, c) in F."
function av1e_block_sse(e::AV1EncState, F::Matrix{UInt16}, plane::Int, r::Int, c::Int)
    s = e.d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    x0 = (c * 4) >> subX
    y0 = (r * 4) >> subY
    S = e.src[plane+1]
    vw = e.visw[plane+1]
    vh = e.vish[plane+1]
    se = 0.0
    @inbounds for y in y0:(min(y0 + (8 >> subY), vh) - 1), x in x0:(min(x0 + (8 >> subX), vw) - 1)
        t = Float64(S[x+1, y+1]) - Float64(F[x+1, y+1])
        se += t * t
    end
    se
end
