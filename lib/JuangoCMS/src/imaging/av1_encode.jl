# A small intra-only AV1 encoder, for AVIF: one 8-bit key frame with a reduced still-picture sequence header, 4:2:0,
# 4:4:4 or monochrome, square blocks from 8×8 to 64×64 chosen by a rate-distortion search, every intra prediction mode
# but palette, chroma from luma and filter intra, the largest transform for each block (DCT, and the ADST combinations
# up to 16×16), and the deblocking filter. The decoder's own prediction, dequantization and inverse transforms
# reconstruct the blocks, so the encoder predicts from exactly what a decoder sees.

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
function av1e_symbol!(w::AV1SymWriter, cdf::Array{UInt16}, off::Int, n::Int, s::Int, adapt::Bool = true)
    @inbounds if w.costmode
        p = Int(cdf[off+s]) - (s > 0 ? Int(cdf[off+s-1]) : 0)
        w.bits += AV1E_LOG2[max(p, 1)+1]
        return nothing
    end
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
        row = Matrix{Float64}[]
        for t in 0:(n <= 4 ? 1 : 0)
            M = zeros(N, N)
            for k in 1:N
                fill!(d.T, 0)
                d.T[k] = S
                t == 0 ? av1_inverse_dct!(d, n, 48) : av1_inverse_adst!(d, n, 48)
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

mutable struct AV1EncBlock
    ymode::Int
    uvmode::Int
    ytx::Int
    skip::Bool
    coefs::Vector{Vector{Int32}}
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
end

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
end

function av1e_snap(d::AV1Decoder)
    np = d.seq.NumPlanes
    AV1EncSnap([zeros(UInt16, 64, 64) for _ in 1:np], copy(d.AboveLevelContext), copy(d.AboveDcContext),
               copy(d.LeftLevelContext), copy(d.LeftDcContext), zeros(UInt8, 16, 16, 6), zeros(Bool, 16, 16),
               zeros(UInt8, 16, 16, 3), copy(d.BlockDecoded))
end

function av1e_save!(sn::AV1EncSnap, e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    n4 = av1_bw4(bsize)
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        F = d.CurrFrame[p]
        x0 = (c * 4) >> sx
        y0 = (r * 4) >> sy
        G = sn.frame[p]
        @inbounds for y in 0:(((n4 * 4) >> sy) - 1), x in 0:(((n4 * 4) >> sx) - 1)
            G[x+1, y+1] = F[x0+x+1, y0+y+1]
        end
    end
    copyto!(sn.alc, d.AboveLevelContext); copyto!(sn.adc, d.AboveDcContext)
    copyto!(sn.llc, d.LeftLevelContext); copyto!(sn.ldc, d.LeftDcContext)
    copyto!(sn.bd, d.BlockDecoded)
    @inbounds for y in 0:(n4 - 1), x in 0:(n4 - 1)
        (r + y < d.MiRows && c + x < d.MiCols) || continue
        cc = c + x + 1; rr = r + y + 1
        sn.mi[x+1, y+1, 1] = d.YModes[cc, rr]
        sn.mi[x+1, y+1, 2] = d.UVModes[cc, rr]
        sn.mi[x+1, y+1, 3] = d.MiSizes[cc, rr]
        sn.mi[x+1, y+1, 4] = d.TxSizes[cc, rr]
        sn.mi[x+1, y+1, 5] = d.TxTypes[cc, rr]
        sn.skips[x+1, y+1] = d.Skips[cc, rr]
        for p in 1:3
            sn.lft[x+1, y+1, p] = d.LoopfilterTxSizes[cc, rr, p]
        end
    end
    nothing
end

function av1e_load!(sn::AV1EncSnap, e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    n4 = av1_bw4(bsize)
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        F = d.CurrFrame[p]
        x0 = (c * 4) >> sx
        y0 = (r * 4) >> sy
        G = sn.frame[p]
        @inbounds for y in 0:(((n4 * 4) >> sy) - 1), x in 0:(((n4 * 4) >> sx) - 1)
            F[x0+x+1, y0+y+1] = G[x+1, y+1]
        end
    end
    copyto!(d.AboveLevelContext, sn.alc); copyto!(d.AboveDcContext, sn.adc)
    copyto!(d.LeftLevelContext, sn.llc); copyto!(d.LeftDcContext, sn.ldc)
    copyto!(d.BlockDecoded, sn.bd)
    @inbounds for y in 0:(n4 - 1), x in 0:(n4 - 1)
        (r + y < d.MiRows && c + x < d.MiCols) || continue
        cc = c + x + 1; rr = r + y + 1
        d.YModes[cc, rr] = sn.mi[x+1, y+1, 1]
        d.UVModes[cc, rr] = sn.mi[x+1, y+1, 2]
        d.MiSizes[cc, rr] = sn.mi[x+1, y+1, 3]
        d.TxSizes[cc, rr] = sn.mi[x+1, y+1, 4]
        d.TxTypes[cc, rr] = sn.mi[x+1, y+1, 5]
        d.Skips[cc, rr] = sn.skips[x+1, y+1]
        for p in 1:3
            d.LoopfilterTxSizes[cc, rr, p] = sn.lft[x+1, y+1, p]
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
    d.HasChroma = s.NumPlanes > 1
    d.AvailU = av1_is_inside(d, r - 1, c)
    d.AvailL = av1_is_inside(d, r, c - 1)
    d.AvailUChroma = d.HasChroma && d.AvailU
    d.AvailLChroma = d.HasChroma && d.AvailL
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
            if set == AV1_TX_SET_INTRA_1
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
    Q = e.work
    n = width * height
    @inbounds for i in 1:n
        Q[i] = 0
    end
    for c in (eob - 1):-1:0
        pos = Int(scan[c+1])
        level = abs(Int(levels[pos+1]))
        if c == eob - 1
            ctx2 = c == 0 ? 0 : c <= (height << bwl) ÷ 8 ? 1 : c <= (height << bwl) ÷ 4 ? 2 : 3
            av1e_sym!(w, cdf.coeff_base_eob, 3, min(level, 3) - 1, ctx2 + 1, ptype + 1, txSzCtx + 1)
        else
            ctx2 = av1_coeff_base_ctx(Q, txSz, txClass, bwl, width, height, pos)
            av1e_sym!(w, cdf.coeff_base, 4, min(level, 3), ctx2 + 1, ptype + 1, txSzCtx + 1)
        end
        if level > 2
            bctx = av1_coeff_br_ctx(Q, txClass, bwl, height, pos)
            rem = level - 3
            for _ in 1:4
                br = min(rem, 3)
                av1e_sym!(w, cdf.coeff_br, 4, br, bctx + 1, ptype + 1, brCtxSz + 1)
                rem -= br
                br < 3 && break
            end
        end
        Q[pos+1] = min(level, 15)
    end
    culLevel = 0
    dcCategory = 0
    maxX4 = plane > 0 ? d.MiCols >> s.subsampling_x : d.MiCols
    maxY4 = plane > 0 ? d.MiRows >> s.subsampling_y : d.MiRows
    pl = plane + 1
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

"Forward transform and quantize the residual in e.res (h×w) into e.levels."
function av1e_forward_quantize!(e::AV1EncState, plane::Int, txSz::Int, txType::Int)
    d = e.d
    d.Lossless && return av1e_forward_wht!(e)
    bd = d.seq.BitDepth
    log2W = av1_txw_log2(txSz)
    log2H = av1_txh_log2(txSz)
    w = 1 << log2W
    h = 1 << log2H
    tw = min(32, w)
    th = min(32, h)
    rowTx = AV1_ROW_TX[txType+1]
    colTx = AV1_COL_TX[txType+1]
    Fr = AV1E_FORWARD[log2W-1][rowTx+1]
    Fc = AV1E_FORWARD[log2H-1][colTx+1]
    R = e.res
    T = e.tmp
    C = e.coef
    @inbounds for j in 1:w, k in 1:th
        acc = 0.0
        for i in 1:h
            acc += Fc[k, i] * R[i, j]
        end
        T[k, j] = acc
    end
    rowShift = Int(AV1_Transform_Row_Shift[txSz+1])
    scale = Float64(1 << (rowShift + 4))
    abs(log2W - log2H) == 1 && (scale *= 4096 / 2896)
    dqDenom = (txSz == AV1_TX_32X32 || txSz == AV1_TX_16X32 || txSz == AV1_TX_32X16 || txSz == AV1_TX_16X64 ||
               txSz == AV1_TX_64X16) ? 2 : (txSz == AV1_TX_64X64 || txSz == AV1_TX_32X64 || txSz == AV1_TX_64X32) ? 4 : 1
    qidx = d.base_q_idx
    dcq = av1_dc_q(bd, qidx)
    acq = av1_ac_q(bd, qidx)
    L = e.levels
    @inbounds for k in 1:th, l in 1:tw
        acc = 0.0
        for j in 1:w
            acc += T[k, j] * Fr[l, j]
        end
        v = acc * scale * dqDenom / (k == 1 && l == 1 ? dcq : acq)
        a = abs(v)
        q = floor(Int, a + (k == 1 && l == 1 ? 0.5 : e.deadzone))
        L[(k-1)*tw+l] = v < 0 ? -q : q
    end
    nothing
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
        av1_predict_intra!(d, plane, startX, startY,
                           (plane == 0 ? d.AvailL : d.AvailLChroma) || x > 0,
                           (plane == 0 ? d.AvailU : d.AvailUChroma) || y > 0,
                           haveAboveRight, haveBelowLeft, mode, av1_txw_log2(txSz), av1_txh_log2(txSz))
        R = e.res
        ssez = 0.0
        @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
            r = Float64(S[startX+j+1, startY+i+1]) - Float64(F[startX+j+1, startY+i+1])
            R[i+1, j+1] = r
            (startX + j < vw && startY + i < vh) && (ssez += r * r)
        end
        tt = plane == 0 ? txType : av1_compute_tx_type(d, plane, txSz, startX >> 2, startY >> 2)
        av1e_forward_quantize!(e, plane, txSz, tt)
        L = e.levels
        eob = av1e_eob(d, L, txSz, tt)
        x4 = startX >> 2
        y4 = startY >> 2
        txSzCtx = (Int(AV1_Tx_Size_Sqr[txSz+1]) + Int(AV1_Tx_Size_Sqr_Up[txSz+1]) + 1) >> 1
        zctx = av1e_txb_ctx(d, plane, x4, y4, txSz)
        o = (txSzCtx * size(d.cdf.txb_skip, 2) + zctx) * size(d.cdf.txb_skip, 1) + 1
        zbits = AV1E_LOG2[max(1, 32768 - Int(d.cdf.txb_skip[o]))+1]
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
    av1_predict_intra!(d, plane, startX, startY, plane == 0 ? d.AvailL : d.AvailLChroma,
                       plane == 0 ? d.AvailU : d.AvailUChroma, haveAboveRight, haveBelowLeft, mode,
                       av1_txw_log2(txSz), av1_txh_log2(txSz))
    S = e.src[plane+1]
    P = d.pred
    tw = av1_txw(txSz)
    th = av1_txh(txSz)
    total = 0
    @inbounds for by in 0:4:(th - 1), bx in 0:4:(tw - 1)
        # 4×4 Hadamard
        a = ntuple(k -> begin
                i = (k - 1) >> 2; j = (k - 1) & 3
                Int(S[startX+bx+j+1, startY+by+i+1]) - P[bx+j+1, by+i+1]
            end, 16)
        t = MVector16(a)
        total += av1e_hadamard4(t)
    end
    total
end

# (a tiny fixed-size buffer, without StaticArrays)
MVector16(a::NTuple{16,Int}) = collect(a)
function av1e_hadamard4(t::Vector{Int})
    @inbounds for i in 0:3
        a0 = t[4i+1] + t[4i+2]; a1 = t[4i+1] - t[4i+2]
        a2 = t[4i+3] + t[4i+4]; a3 = t[4i+3] - t[4i+4]
        t[4i+1] = a0 + a2; t[4i+2] = a1 + a3; t[4i+3] = a0 - a2; t[4i+4] = a1 - a3
    end
    s = 0
    @inbounds for j in 1:4
        a0 = t[j] + t[j+4]; a1 = t[j] - t[j+4]
        a2 = t[j+8] + t[j+12]; a3 = t[j+8] - t[j+12]
        s += abs(a0 + a2) + abs(a1 + a3) + abs(a0 - a2) + abs(a1 - a3)
    end
    s >> 1
end

"The cost in bits of the mode info of the current block (skip flag excluded)."
function av1e_mode_bits(e::AV1EncState, ymode::Int, uvmode::Int, which::Int)
    d = e.d
    w = e.w
    b0 = w.bits
    cdf = d.cdf
    if which != 2
        abovemode = Int(AV1_Intra_Mode_Context[(d.AvailU ? Int(d.YModes[d.MiCol+1, d.MiRow]) : AV1_DC_PRED)+1])
        leftmode = Int(AV1_Intra_Mode_Context[(d.AvailL ? Int(d.YModes[d.MiCol, d.MiRow+1]) : AV1_DC_PRED)+1])
        av1e_sym!(w, cdf.intra_frame_y_mode, 13, ymode, leftmode + 1, abovemode + 1)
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
    end
    bits = w.bits - b0
    w.bits = b0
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

"Whether the block's uv_mode CDF includes chroma from luma (as intra_frame_mode_info decides)."
av1e_cfl_allowed(d::AV1Decoder) = d.Lossless ? av1_plane_residual_size(d, d.MiSize, 1) == AV1_BLOCK_4X4 :
                                               max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)) <= 32

const AV1E_TX_TYPES = (AV1_DCT_DCT, 1, 2, 3)   # DCT_DCT, ADST_DCT, DCT_ADST, ADST_ADST

"Choose the modes of the block at (r, c), code it into the frame, and record it. Returns its RD cost."
function av1e_block_rd!(e::AV1EncState, r::Int, c::Int, bsize::Int)
    d = e.d
    s = d.seq
    w = e.w
    av1e_setup_block!(d, r, c, bsize)
    sn = e.snaps[end]
    av1e_save!(sn, e, r, c, bsize)
    lam = e.lambda
    # luma: the best modes by SATD, then a full RD check of them (and of the transform types of the best)
    cands = Tuple{Float64,Int}[]
    for m in 0:12
        sad = av1e_mode_satd!(e, 0, m)
        push!(cands, (sad + e.lambda_sad * av1e_mode_bits(e, m, 0, 1), m))
    end
    sort!(cands)
    nbest = bsize >= AV1_BLOCK_64X64 ? 2 : 3
    txSz = d.TxSize
    ntypes = av1_get_tx_set(d, txSz) == AV1_TX_SET_DCTONLY ? 1 : 4
    best = (Inf, 0, 0)
    for k in 1:nbest
        m = cands[k][2]
        d.YMode = m
        for t in 1:(k == 1 ? ntypes : 1)
            av1e_load!(sn, e, r, c, bsize)
            sse, bits, _ = av1e_code_plane!(e, 0, m, AV1E_TX_TYPES[t], false)
            j = sse + lam * (bits + av1e_mode_bits(e, m, 0, 1))
            j < best[1] && (best = (j, m, AV1E_TX_TYPES[t]))
        end
    end
    # (the best mode's other transform types, when another mode won the first round)
    if best[2] != cands[1][2] && ntypes > 1
        m = best[2]
        d.YMode = m
        for t in 2:ntypes
            av1e_load!(sn, e, r, c, bsize)
            sse, bits, _ = av1e_code_plane!(e, 0, m, AV1E_TX_TYPES[t], false)
            j = sse + lam * (bits + av1e_mode_bits(e, m, 0, 1))
            j < best[1] && (best = (j, m, AV1E_TX_TYPES[t]))
        end
    end
    ymode = best[2]
    ytx = best[3]
    av1e_load!(sn, e, r, c, bsize)
    d.YMode = ymode
    e.cur = Vector{Int32}[]
    sseY, bitsY, nzY = av1e_code_plane!(e, 0, ymode, ytx, true)
    J = sseY + lam * (bitsY + av1e_mode_bits(e, ymode, 0, 1))
    nonzero = nzY
    uvmode = AV1_DC_PRED
    if d.HasChroma
        # chroma: SATD over both planes, then RD of the best two
        ccands = Tuple{Float64,Int}[]
        for m in 0:12
            d.UVMode = m
            sad = av1e_mode_satd!(e, 1, m) + av1e_mode_satd!(e, 2, m)
            push!(ccands, (sad + e.lambda_sad * av1e_mode_bits(e, ymode, m, 2), m))
        end
        sort!(ccands)
        cbest = (Inf, 0)
        ncur = length(e.cur)
        snc = e.snaps[end-1]
        av1e_save!(snc, e, r, c, bsize)
        for k in 1:2
            m = ccands[k][2]
            d.UVMode = m
            av1e_load!(snc, e, r, c, bsize)
            s1, b1, _ = av1e_code_plane!(e, 1, m, 0, false)
            s2, b2, _ = av1e_code_plane!(e, 2, m, 0, false)
            j = s1 + s2 + lam * (b1 + b2 + av1e_mode_bits(e, ymode, m, 2))
            j < cbest[1] && (cbest = (j, m))
        end
        uvmode = cbest[2]
        av1e_load!(snc, e, r, c, bsize)
        d.UVMode = uvmode
        s1, b1, nz1 = av1e_code_plane!(e, 1, uvmode, 0, true)
        s2, b2, nz2 = av1e_code_plane!(e, 2, uvmode, 0, true)
        J += s1 + s2 + lam * (b1 + b2 + av1e_mode_bits(e, ymode, uvmode, 2))
        nonzero |= nz1 | nz2
    end
    skip = !nonzero
    J += lam * av1e_skip_bits(e, skip)
    if skip
        # (no all_zero flags then)
        J -= 0.0
    end
    # commit the block's mode info
    bw4 = av1_bw4(bsize)
    for y in 0:(min(bw4, d.MiRows - r) - 1), x in 0:(min(bw4, d.MiCols - c) - 1)
        cc = c + x + 1; rr = r + y + 1
        d.YModes[cc, rr] = ymode
        d.UVModes[cc, rr] = uvmode
        d.Skips[cc, rr] = skip
        d.MiSizes[cc, rr] = bsize
        d.TxSizes[cc, rr] = d.TxSize
        d.IsInters[cc, rr] = false
    end
    e.blocks[(r, c, bsize)] = AV1EncBlock(ymode, uvmode, ytx, skip, e.cur)
    J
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
    if bsize == AV1_BLOCK_8X8
        e.parts[(r, c, bsize)] = AV1_PARTITION_NONE
        return e.lambda * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_NONE) + av1e_block_rd!(e, r, c, bsize)
    end
    s0 = e.snaps[2depth+1]
    sN = e.snaps[2depth+2]
    av1e_save!(s0, e, r, c, bsize)
    Jn = e.lambda * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_NONE) + av1e_block_rd!(e, r, c, bsize)
    av1e_save!(sN, e, r, c, bsize)
    av1e_load!(s0, e, r, c, bsize)
    Js = e.lambda * av1e_partition_bits(e, r, c, bsize, AV1_PARTITION_SPLIT)
    for (rr, cc) in ((r, c), (r, c + half), (r + half, c), (r + half, c + half))
        Js += av1e_search!(e, rr, cc, sub, depth + 1)
        Js > Jn && break
    end
    if Jn <= Js
        av1e_load!(sN, e, r, c, bsize)
        e.parts[(r, c, bsize)] = AV1_PARTITION_NONE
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
    cdf = d.cdf
    ctx = 0
    d.AvailU && (ctx += d.Skips[c+1, r])
    d.AvailL && (ctx += d.Skips[c, r+1])
    av1e_sym!(w, cdf.skip, 2, b.skip ? 1 : 0, ctx + 1)
    abovemode = Int(AV1_Intra_Mode_Context[(d.AvailU ? Int(d.YModes[c+1, r]) : AV1_DC_PRED)+1])
    leftmode = Int(AV1_Intra_Mode_Context[(d.AvailL ? Int(d.YModes[c, r+1]) : AV1_DC_PRED)+1])
    av1e_sym!(w, cdf.intra_frame_y_mode, 13, b.ymode, leftmode + 1, abovemode + 1)
    (AV1_V_PRED <= b.ymode <= AV1_D67_PRED) && av1e_sym!(w, cdf.angle_delta, 7, 3, b.ymode - AV1_V_PRED + 1)
    if d.HasChroma
        if av1e_cfl_allowed(d)
            av1e_sym!(w, cdf.uv_mode_cfl_allowed, 14, b.uvmode, b.ymode + 1)
        else
            av1e_sym!(w, cdf.uv_mode_cfl_not_allowed, 13, b.uvmode, b.ymode + 1)
        end
        (AV1_V_PRED <= b.uvmode <= AV1_D67_PRED) && av1e_sym!(w, cdf.angle_delta, 7, 3, b.uvmode - AV1_V_PRED + 1)
    end
    d.YMode = b.ymode
    d.UVMode = b.uvmode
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
            tt = plane == 0 ? b.ytx : av1_compute_tx_type(d, plane, txSz, x4, y4)
            eob = isempty(L) ? 0 : av1e_eob(d, L, txSz, tt)
            cul, dcc = av1e_coeffs!(e, plane, x4, y4, txSz, L, tt, eob)
            av1e_set_txb_ctx!(d, plane, x4, y4, txSz, cul, dcc)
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
    if partition == AV1_PARTITION_NONE
        av1e_write_block!(e, r, c, bsize)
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
                              still::Bool = true)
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
    av1e_put!(w, 0, 1)          # enable_cdef
    av1e_put!(w, 0, 1)          # enable_restoration
    # color_config
    av1e_put!(w, 0, 1)          # high_bitdepth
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
        (profile == 0 && mc != 0) && av1e_put!(w, 0, 2)   # chroma_sample_position (4:2:0)
        av1e_put!(w, 0, 1)      # separate_uv_delta_q
    end
    av1e_put!(w, 0, 1)          # film_grain_params_present
    av1e_trailing_bits!(w)
    w.buf
end

"The frame header (in a frame OBU), up to the tile group."
function av1e_frame_header!(w::AV1BitWriter, width::Int, height::Int, qindex::Int, lf::NTuple{4,Int}, numPlanes::Int;
                            still::Bool = true)
    if !still
        av1e_put!(w, 0, 1)      # show_existing_frame
        av1e_put!(w, 0, 2)      # frame_type: KEY_FRAME
        av1e_put!(w, 1, 1)      # show_frame
    end
    av1e_put!(w, 0, 1)          # disable_cdf_update
    av1e_put!(w, 0, 1)          # allow_screen_content_tools
    still || av1e_put!(w, 0, 1) # frame_size_override_flag
    av1e_put!(w, 0, 1)          # render_and_frame_size_different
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
    av1e_put!(w, 0, 1)          # segmentation_enabled
    qindex > 0 && av1e_put!(w, 0, 1)   # delta_q_present
    if qindex == 0
        av1e_put!(w, 0, 1)      # reduced_tx_set (coded lossless: no loop filter and no tx_mode)
        return nothing
    end
    # loop_filter_params
    av1e_put!(w, lf[1], 6)
    av1e_put!(w, lf[2], 6)
    if numPlanes > 1 && (lf[1] > 0 || lf[2] > 0)
        av1e_put!(w, lf[3], 6)
        av1e_put!(w, lf[4], 6)
    end
    av1e_put!(w, 0, 3)          # loop_filter_sharpness
    av1e_put!(w, 0, 1)          # loop_filter_delta_enabled
    av1e_put!(w, 0, 1)          # tx_mode_select: TX_MODE_LARGEST
    av1e_put!(w, 0, 1)          # reduced_tx_set
    nothing
end

"The quality (0-100, as libavif's) as a base_q_idx: libavif's quantizer and libaom's quantizer to qindex table."
function av1e_qindex(quality::Integer)
    q = clamp(quality, 0, 100)
    quantizer = ((100 - q) * 63 + 50) ÷ 100
    qi = quantizer == 63 ? 255 : quantizer == 62 ? 249 : 4 * quantizer
    max(qi, 1)
end

"""
    av1_encode_planes(planes, width, height; quality=80, subsampling=1, colour=true) -> (sequence_header_obu, obus)

Encode 8-bit planes (`[x+1, y+1]`: one plane for monochrome, or Y, U and V, the chroma at `(width+1)÷2` when
`subsampling` is 1 (4:2:0), full size when 0 (4:4:4)) as an AV1 key frame.
"""
function av1_encode_planes(planes::Vector{Matrix{UInt8}}, width::Int, height::Int; quality::Integer = 80,
                           subsampling::Int = 1, colour::Bool = true, lossless::Bool = false, rd_scale::Float64 = 0.2, deadzone::Float64 = 0.38,
                           still::Bool = true)
    mono = length(planes) == 1
    profile = (!mono && subsampling == 0) ? 1 : 0
    qindex = lossless ? 0 : av1e_qindex(quality)
    seqpay = av1e_sequence_header(width, height, profile, mono, colour, (lossless && !mono) ? 0 : 6; still)
    # the deblocking level: libaom's guess for key frames from the quantizer
    acq = av1_ac_q(8, qindex)
    lvl = clamp(((acq * 20723 + 1015158 + (1 << 17)) >> 18) - 4, 0, 63)
    lvlc = clamp(lvl ÷ 2, 0, 63)
    hdr = AV1BitWriter()
    np = mono ? 1 : 3
    av1e_frame_header!(hdr, width, height, qindex, (lvl, lvl, lvlc, lvlc), np; still)
    av1e_byte_align!(hdr)
    # parse the headers with the decoder, for the frame's state
    d = AV1Decoder(data = seqpay)
    av1_sequence_header!(d)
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
    lam = rd_scale * (acq / 8)^2
    e = AV1EncState(d, AV1SymWriter(), src, visw, vish, lam, sqrt(lam), deadzone, Dict{NTuple{3,Int},Int}(),
                    Dict{NTuple{3,Int},AV1EncBlock}(), [av1e_snap(d) for _ in 1:10], zeros(64, 64), zeros(64, 64),
                    zeros(64, 64), zeros(Int32, 1024), zeros(Int32, 1024), Vector{Int32}[])
    tiles = Vector{UInt8}[]
    for tr in 1:d.TileRows, tc in 1:d.TileCols
        d.MiRowStart = d.MiRowStarts[tr]
        d.MiRowEnd = d.MiRowStarts[tr+1]
        d.MiColStart = d.MiColStarts[tc]
        d.MiColEnd = d.MiColStarts[tc+1]
        d.cdf = av1_default_cdfs(d.base_q_idx)
        e.w = AV1SymWriter()
        fill!(d.AboveLevelContext, 0)
        fill!(d.AboveDcContext, 0)
        for r in d.MiRowStart:16:(d.MiRowEnd - 1)
            fill!(d.LeftLevelContext, 0)
            fill!(d.LeftDcContext, 0)
            for c in d.MiColStart:16:(d.MiColEnd - 1)
                av1_clear_block_decoded_flags!(d, r, c, 16)
                ctxsave = (copy(d.AboveLevelContext), copy(d.AboveDcContext), copy(d.LeftLevelContext),
                           copy(d.LeftDcContext))
                empty!(e.parts)
                empty!(e.blocks)
                e.w.costmode = true
                av1e_search!(e, r, c, AV1_BLOCK_64X64, 0)
                e.w.costmode = false
                copyto!(d.AboveLevelContext, ctxsave[1]); copyto!(d.AboveDcContext, ctxsave[2])
                copyto!(d.LeftLevelContext, ctxsave[3]); copyto!(d.LeftDcContext, ctxsave[4])
                av1e_write_partition!(e, r, c, AV1_BLOCK_64X64)
            end
        end
        push!(tiles, av1e_done(e.w))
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
