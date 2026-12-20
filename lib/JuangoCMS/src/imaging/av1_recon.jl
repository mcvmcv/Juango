# AV1 reconstruction (the AV1 specification's sections 7.11.2 and 7.11.4-7.13): intra prediction (DC, directional with
# edge filtering and upsampling, smooth, Paeth, the recursive filter intra), palette prediction, chroma from luma, and
# dequantization with the inverse DCT, ADST, flipped ADST, identity and Walsh-Hadamard transforms.

# AboveRow and LeftCol are indexed i + 17 for i = -16..: the edge upsampling writes from index -2
const AV1_EDGE0 = 17

function av1_predict_intra!(d::AV1Decoder, plane::Int, x::Int, y::Int, haveLeft::Bool, haveAbove::Bool,
                            haveAboveRight::Bool, haveBelowLeft::Bool, mode::Int, log2W::Int, log2H::Int)
    av1_intra_pred!(d, plane, x, y, haveLeft, haveAbove, haveAboveRight, haveBelowLeft, mode, log2W, log2H)
    F = d.CurrFrame[plane+1]
    pred = d.pred
    @inbounds for i in 0:((1 << log2H) - 1), j in 0:((1 << log2W) - 1)
        F[x+j+1, y+i+1] = pred[j+1, i+1]
    end
    nothing
end

"The intra prediction of av1_predict_intra!, left in d.pred only (the encoder's trials)."
function av1_intra_pred!(d::AV1Decoder, plane::Int, x::Int, y::Int, haveLeft::Bool, haveAbove::Bool,
                         haveAboveRight::Bool, haveBelowLeft::Bool, mode::Int, log2W::Int, log2H::Int)
    s = d.seq
    F = d.CurrFrame[plane+1]
    bd = s.BitDepth
    w = 1 << log2W
    h = 1 << log2H
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    maxX = ((d.MiCols * 4) >> subX) - 1
    maxY = ((d.MiRows * 4) >> subY) - 1
    A = d.AboveRow
    L = d.LeftCol
    o = AV1_EDGE0
    n = w + h
    @inbounds begin
        if !haveAbove && haveLeft
            v = Int(F[x, y+1])
            for i in 0:(n - 1); A[o+i] = v; end
        elseif !haveAbove && !haveLeft
            v = (1 << (bd - 1)) - 1
            for i in 0:(n - 1); A[o+i] = v; end
        else
            aboveLimit = min(maxX, x + (haveAboveRight ? 2w : w) - 1)
            for i in 0:(n - 1); A[o+i] = Int(F[min(aboveLimit, x + i)+1, y]); end
        end
        if !haveLeft && haveAbove
            v = Int(F[x+1, y])
            for i in 0:(n - 1); L[o+i] = v; end
        elseif !haveLeft && !haveAbove
            v = (1 << (bd - 1)) + 1
            for i in 0:(n - 1); L[o+i] = v; end
        else
            leftLimit = min(maxY, y + (haveBelowLeft ? 2h : h) - 1)
            for i in 0:(n - 1); L[o+i] = Int(F[x, min(leftLimit, y + i)+1]); end
        end
        corner = if haveAbove && haveLeft
            Int(F[x, y])
        elseif haveAbove
            Int(F[x+1, y])
        elseif haveLeft
            Int(F[x, y+1])
        else
            1 << (bd - 1)
        end
        A[o-1] = corner
        L[o-1] = corner
    end
    pred = d.pred
    maxv = (1 << bd) - 1
    if plane == 0 && d.use_filter_intra
        av1_recursive_intra_prediction!(d, w, h, maxv)
    elseif AV1_V_PRED <= mode <= AV1_D67_PRED
        av1_directional_intra_prediction!(d, plane, x, y, haveLeft, haveAbove, mode, w, h, maxX, maxY, maxv)
    elseif mode == AV1_SMOOTH_PRED || mode == AV1_SMOOTH_V_PRED || mode == AV1_SMOOTH_H_PRED
        av1_smooth_intra_prediction!(d, mode, log2W, log2H, w, h)
    elseif mode == AV1_DC_PRED
        @inbounds if haveLeft && haveAbove
            sum = 0
            for k in 0:(h - 1); sum += L[o+k]; end
            for k in 0:(w - 1); sum += A[o+k]; end
            sum += (w + h) >> 1
            avg = sum ÷ (w + h)
        elseif haveLeft
            sum = 0
            for k in 0:(h - 1); sum += L[o+k]; end
            avg = clamp((sum + (h >> 1)) >> log2H, 0, maxv)
        elseif haveAbove
            sum = 0
            for k in 0:(w - 1); sum += A[o+k]; end
            avg = clamp((sum + (w >> 1)) >> log2W, 0, maxv)
        else
            avg = 1 << (bd - 1)
        end
        @inbounds for i in 1:h, j in 1:w
            pred[j, i] = avg
        end
    else   # PAETH_PRED
        @inbounds for i in 0:(h - 1), j in 0:(w - 1)
            base = A[o+j] + L[o+i] - A[o-1]
            pLeft = abs(base - L[o+i])
            pTop = abs(base - A[o+j])
            pTopLeft = abs(base - A[o-1])
            pred[j+1, i+1] = (pLeft <= pTop && pLeft <= pTopLeft) ? L[o+i] : pTop <= pTopLeft ? A[o+j] : A[o-1]
        end
    end
    nothing
end

function av1_recursive_intra_prediction!(d::AV1Decoder, w::Int, h::Int, maxv::Int)
    A = d.AboveRow
    L = d.LeftCol
    o = AV1_EDGE0
    pred = d.pred
    w4 = w >> 2
    h2 = h >> 1
    mode = d.filter_intra_mode
    p = zeros(Int, 7)
    @inbounds for i2 in 0:(h2 - 1), j4 in 0:(w4 - 1)
        for i in 0:6
            if i < 5
                p[i+1] = if i2 == 0
                    A[o + (j4 << 2) + i - 1]
                elseif j4 == 0 && i == 0
                    L[o + (i2 << 1) - 1]
                else
                    pred[(j4 << 2) + i - 1 + 1, (i2 << 1) - 1 + 1]
                end
            else
                p[i+1] = j4 == 0 ? L[o + (i2 << 1) + i - 5] : pred[(j4 << 2) - 1 + 1, (i2 << 1) + i - 5 + 1]
            end
        end
        for i1 in 0:1, j1 in 0:3
            pr = 0
            for i in 0:6
                pr += Int(AV1_Intra_Filter_Taps[i+1, (i1 << 2) + j1 + 1, mode+1]) * p[i+1]
            end
            pred[(j4 << 2) + j1 + 1, (i2 << 1) + i1 + 1] = clamp(av1_round2signed(pr, 4), 0, maxv)
        end
    end
    nothing
end

function av1_is_smooth(d::AV1Decoder, row::Int, col::Int, plane::Int)
    if plane == 0
        mode = Int(d.YModes[col+1, row+1])
    else
        (!d.FrameIsIntra && d.RefFrames[1, col+1, row+1] > AV1_INTRA_FRAME) && return false
        mode = Int(d.UVModes[col+1, row+1])
    end
    mode == AV1_SMOOTH_PRED || mode == AV1_SMOOTH_V_PRED || mode == AV1_SMOOTH_H_PRED
end

function av1_get_filter_type(d::AV1Decoder, plane::Int)
    s = d.seq
    aboveSmooth = false
    leftSmooth = false
    if plane == 0 ? d.AvailU : d.AvailUChroma
        r = d.MiRow - 1
        c = d.MiCol
        if plane > 0
            (s.subsampling_x == 1 && (d.MiCol & 1) == 0) && (c += 1)
            (s.subsampling_y == 1 && (d.MiRow & 1) == 1) && (r -= 1)
        end
        aboveSmooth = av1_is_smooth(d, r, c, plane)
    end
    if plane == 0 ? d.AvailL : d.AvailLChroma
        r = d.MiRow
        c = d.MiCol - 1
        if plane > 0
            (s.subsampling_x == 1 && (d.MiCol & 1) == 1) && (c -= 1)
            (s.subsampling_y == 1 && (d.MiRow & 1) == 0) && (r += 1)
        end
        leftSmooth = av1_is_smooth(d, r, c, plane)
    end
    aboveSmooth || leftSmooth
end

function av1_intra_edge_filter_strength(w::Int, h::Int, filterType::Bool, delta::Int)
    d = abs(delta)
    blkWh = w + h
    strength = 0
    if !filterType
        if blkWh <= 8
            d >= 56 && (strength = 1)
        elseif blkWh <= 12
            d >= 40 && (strength = 1)
        elseif blkWh <= 16
            d >= 40 && (strength = 1)
        elseif blkWh <= 24
            d >= 8 && (strength = 1)
            d >= 16 && (strength = 2)
            d >= 32 && (strength = 3)
        elseif blkWh <= 32
            strength = 1
            d >= 4 && (strength = 2)
            d >= 32 && (strength = 3)
        else
            strength = 3
        end
    else
        if blkWh <= 8
            d >= 40 && (strength = 1)
            d >= 64 && (strength = 2)
        elseif blkWh <= 16
            d >= 20 && (strength = 1)
            d >= 48 && (strength = 2)
        elseif blkWh <= 24
            d >= 4 && (strength = 3)
        else
            strength = 3
        end
    end
    strength
end

function av1_intra_edge_upsample_select(w::Int, h::Int, filterType::Bool, delta::Int)
    d = abs(delta)
    blkWh = w + h
    (d <= 0 || d >= 40) && return false
    !filterType ? blkWh <= 16 : blkWh <= 8
end

"The intra edge filter process: filter `sz` samples of `buf` (AboveRow or LeftCol) from index -1."
function av1_intra_edge_filter!(d::AV1Decoder, buf::Vector{Int}, sz::Int, strength::Int)
    strength == 0 && return nothing
    o = AV1_EDGE0
    edge = d.edge
    @inbounds for i in 0:(sz - 1)
        edge[i+1] = buf[o + i - 1]
    end
    @inbounds for i in 1:(sz - 1)
        s = 0
        for j in 0:4
            k = clamp(i - 2 + j, 0, sz - 1)
            s += Int(AV1_Intra_Edge_Kernel[j+1, strength]) * edge[k+1]
        end
        buf[o + i - 1] = (s + 8) >> 4
    end
    nothing
end

function av1_intra_edge_upsample!(d::AV1Decoder, buf::Vector{Int}, numPx::Int, maxv::Int)
    o = AV1_EDGE0
    dup = d.edge
    @inbounds begin
        dup[1] = buf[o-1]
        for i in -1:(numPx - 1)
            dup[i+3] = buf[o+i]
        end
        dup[numPx+3] = buf[o+numPx-1]
        buf[o-2] = dup[1]
        for i in 0:(numPx - 1)
            s = -dup[i+1] + 9 * dup[i+2] + 9 * dup[i+3] - dup[i+4]
            s = clamp(av1_round2(s, 4), 0, maxv)
            buf[o + 2i - 1] = s
            buf[o + 2i] = dup[i+3]
        end
    end
    nothing
end

function av1_directional_intra_prediction!(d::AV1Decoder, plane::Int, x::Int, y::Int, haveLeft::Bool, haveAbove::Bool,
                                           mode::Int, w::Int, h::Int, maxX::Int, maxY::Int, maxv::Int)
    A = d.AboveRow
    L = d.LeftCol
    o = AV1_EDGE0
    pred = d.pred
    angleDelta = plane == 0 ? d.AngleDeltaY : d.AngleDeltaUV
    pAngle = Int(AV1_Mode_To_Angle[mode+1]) + angleDelta * 3
    upsampleAbove = 0
    upsampleLeft = 0
    if d.seq.enable_intra_edge_filter
        if pAngle != 90 && pAngle != 180
            if pAngle > 90 && pAngle < 180 && (w + h) >= 24
                c = av1_round2(L[o] * 5 + A[o-1] * 6 + A[o] * 5, 4)
                L[o-1] = c
                A[o-1] = c
            end
            filterType = av1_get_filter_type(d, plane)
            if haveAbove
                strength = av1_intra_edge_filter_strength(w, h, filterType, pAngle - 90)
                numPx = min(w, maxX - x + 1) + (pAngle < 90 ? h : 0) + 1
                av1_intra_edge_filter!(d, A, numPx, strength)
            end
            if haveLeft
                strength = av1_intra_edge_filter_strength(w, h, filterType, pAngle - 180)
                numPx = min(h, maxY - y + 1) + (pAngle > 180 ? w : 0) + 1
                av1_intra_edge_filter!(d, L, numPx, strength)
            end
        end
        filterType = av1_get_filter_type(d, plane)
        upsampleAbove = av1_intra_edge_upsample_select(w, h, filterType, pAngle - 90) ? 1 : 0
        numPx = w + (pAngle < 90 ? h : 0)
        upsampleAbove == 1 && av1_intra_edge_upsample!(d, A, numPx, maxv)
        upsampleLeft = av1_intra_edge_upsample_select(w, h, filterType, pAngle - 180) ? 1 : 0
        numPx = h + (pAngle > 180 ? w : 0)
        upsampleLeft == 1 && av1_intra_edge_upsample!(d, L, numPx, maxv)
    end
    dx = pAngle < 90 ? Int(AV1_Dr_Intra_Derivative[pAngle+1]) :
         (pAngle > 90 && pAngle < 180) ? Int(AV1_Dr_Intra_Derivative[180-pAngle+1]) : 0
    dy = (pAngle > 90 && pAngle < 180) ? Int(AV1_Dr_Intra_Derivative[pAngle-90+1]) :
         pAngle > 180 ? Int(AV1_Dr_Intra_Derivative[270-pAngle+1]) : 0
    @inbounds if pAngle < 90
        maxBaseX = (w + h - 1) << upsampleAbove
        for i in 0:(h - 1)
            idx = (i + 1) * dx
            shift = ((idx << upsampleAbove) >> 1) & 0x1F
            for j in 0:(w - 1)
                base = (idx >> (6 - upsampleAbove)) + (j << upsampleAbove)
                pred[j+1, i+1] = base < maxBaseX ? av1_round2(A[o+base] * (32 - shift) + A[o+base+1] * shift, 5) : A[o+maxBaseX]
            end
        end
    elseif pAngle > 90 && pAngle < 180
        for i in 0:(h - 1), j in 0:(w - 1)
            idx = (j << 6) - (i + 1) * dx
            base = idx >> (6 - upsampleAbove)
            if base >= -(1 << upsampleAbove)
                shift = ((idx << upsampleAbove) >> 1) & 0x1F
                pred[j+1, i+1] = av1_round2(A[o+base] * (32 - shift) + A[o+base+1] * shift, 5)
            else
                idx = (i << 6) - (j + 1) * dy
                base = idx >> (6 - upsampleLeft)
                shift = ((idx << upsampleLeft) >> 1) & 0x1F
                pred[j+1, i+1] = av1_round2(L[o+base] * (32 - shift) + L[o+base+1] * shift, 5)
            end
        end
    elseif pAngle > 180
        for j in 0:(w - 1)
            idx = (j + 1) * dy
            shift = ((idx << upsampleLeft) >> 1) & 0x1F
            for i in 0:(h - 1)
                base = (idx >> (6 - upsampleLeft)) + (i << upsampleLeft)
                pred[j+1, i+1] = av1_round2(L[o+base] * (32 - shift) + L[o+base+1] * shift, 5)
            end
        end
    elseif pAngle == 90
        for i in 0:(h - 1), j in 0:(w - 1)
            pred[j+1, i+1] = A[o+j]
        end
    else
        for i in 0:(h - 1), j in 0:(w - 1)
            pred[j+1, i+1] = L[o+i]
        end
    end
    nothing
end

@inline av1_sm_weights(log2::Int) = log2 == 2 ? AV1_Sm_Weights_Tx_4x4 : log2 == 3 ? AV1_Sm_Weights_Tx_8x8 :
    log2 == 4 ? AV1_Sm_Weights_Tx_16x16 : log2 == 5 ? AV1_Sm_Weights_Tx_32x32 : AV1_Sm_Weights_Tx_64x64

function av1_smooth_intra_prediction!(d::AV1Decoder, mode::Int, log2W::Int, log2H::Int, w::Int, h::Int)
    A = d.AboveRow
    L = d.LeftCol
    o = AV1_EDGE0
    pred = d.pred
    wx = av1_sm_weights(log2W)
    wy = av1_sm_weights(log2H)
    @inbounds if mode == AV1_SMOOTH_PRED
        for i in 0:(h - 1), j in 0:(w - 1)
            sp = Int(wy[i+1]) * A[o+j] + (256 - Int(wy[i+1])) * L[o+h-1] + Int(wx[j+1]) * L[o+i] + (256 - Int(wx[j+1])) * A[o+w-1]
            pred[j+1, i+1] = av1_round2(sp, 9)
        end
    elseif mode == AV1_SMOOTH_V_PRED
        for i in 0:(h - 1), j in 0:(w - 1)
            sp = Int(wy[i+1]) * A[o+j] + (256 - Int(wy[i+1])) * L[o+h-1]
            pred[j+1, i+1] = av1_round2(sp, 8)
        end
    else
        for i in 0:(h - 1), j in 0:(w - 1)
            sp = Int(wx[j+1]) * L[o+i] + (256 - Int(wx[j+1])) * A[o+w-1]
            pred[j+1, i+1] = av1_round2(sp, 8)
        end
    end
    nothing
end

function av1_predict_palette!(d::AV1Decoder, plane::Int, startX::Int, startY::Int, x::Int, y::Int, txSz::Int)
    w = av1_txw(txSz)
    h = av1_txh(txSz)
    palette = plane == 0 ? d.palette_colors_y : plane == 1 ? d.palette_colors_u : d.palette_colors_v
    map = plane == 0 ? d.ColorMapY : d.ColorMapUV
    F = d.CurrFrame[plane+1]
    @inbounds for i in 0:(h - 1), j in 0:(w - 1)
        F[startX+j+1, startY+i+1] = palette[map[x*4+j+1, y*4+i+1]+1]
    end
    nothing
end

function av1_predict_chroma_from_luma!(d::AV1Decoder, plane::Int, startX::Int, startY::Int, txSz::Int)
    s = d.seq
    w = av1_txw(txSz)
    h = av1_txh(txSz)
    subX = s.subsampling_x
    subY = s.subsampling_y
    alpha = plane == 1 ? d.CflAlphaU : d.CflAlphaV
    Y = d.CurrFrame[1]
    F = d.CurrFrame[plane+1]
    Lb = d.pred
    maxv = (1 << s.BitDepth) - 1
    lumaAvg = 0
    @inbounds for i in 0:(h - 1)
        lumaY = min((startY + i) << subY, d.MaxLumaH - (1 << subY))
        for j in 0:(w - 1)
            lumaX = min((startX + j) << subX, d.MaxLumaW - (1 << subX))
            t = 0
            for dy in 0:subY, dx in 0:subX
                t += Int(Y[lumaX+dx+1, lumaY+dy+1])
            end
            v = t << (3 - subX - subY)
            Lb[j+1, i+1] = v
            lumaAvg += v
        end
    end
    lumaAvg = av1_round2(lumaAvg, av1_txw_log2(txSz) + av1_txh_log2(txSz))
    @inbounds for i in 0:(h - 1), j in 0:(w - 1)
        dc = Int(F[startX+j+1, startY+i+1])
        scaledLuma = av1_round2signed(alpha * (Lb[j+1, i+1] - lumaAvg), 6)
        F[startX+j+1, startY+i+1] = clamp(dc + scaledLuma, 0, maxv)
    end
    nothing
end

# --- dequantization and the inverse transforms (7.12.3, 7.13) --------------------------------------------------------

@inline av1_dc_q(bd::Int, b::Int) = Int(AV1_Dc_Qlookup[clamp(b, 0, 255)+1, ((bd - 8) >> 1)+1])
@inline av1_ac_q(bd::Int, b::Int) = Int(AV1_Ac_Qlookup[clamp(b, 0, 255)+1, ((bd - 8) >> 1)+1])

# Quantizer_Matrix, derived from the fundamental matrices (the specification's informative process, which gives its table)
function av1_build_qm()
    qm = Vector{Vector{UInt8}}(undef, 15 * 2 * 19)
    for lvl in 0:14, pt in 0:1
        f = hex2bytes(AV1_QM_FUNDAMENTAL[lvl*2+pt+1])
        f32 = f[1:1024]; f3216 = f[1025:1536]; f1632 = f[1537:2048]
        for tx in 0:18
            w = min(av1_txw(tx), 32); h = min(av1_txh(tx), 32)
            fm, fw, fh = w == h ? (f32, 32, 32) : w > h ? (f3216, 32, 16) : (f1632, 16, 32)
            rw = fw ÷ w; rh = fh ÷ h
            pw = (rw + 1) ÷ 2 - 1; ph = (rh + 1) ÷ 2 - 1
            m = Vector{UInt8}(undef, w * h)
            for i in 0:(h - 1), j in 0:(w - 1)
                m[i*w+j+1] = fm[(rh * i + ph) * fw + rw * j + pw + 1]
            end
            qm[(lvl * 2 + pt) * 19 + tx + 1] = m
        end
    end
    qm
end
const AV1_QM = av1_build_qm()

function av1_reconstruct!(d::AV1Decoder, plane::Int, x::Int, y::Int, txSz::Int)
    s = d.seq
    bd = s.BitDepth
    dqDenom = (txSz == AV1_TX_32X32 || txSz == AV1_TX_16X32 || txSz == AV1_TX_32X16 || txSz == AV1_TX_16X64 ||
               txSz == AV1_TX_64X16) ? 2 : (txSz == AV1_TX_64X64 || txSz == AV1_TX_32X64 || txSz == AV1_TX_64X32) ? 4 : 1
    log2W = av1_txw_log2(txSz)
    log2H = av1_txh_log2(txSz)
    w = 1 << log2W
    h = 1 << log2H
    tw = min(32, w)
    th = min(32, h)
    t = d.PlaneTxType
    flipUD = t == 4 || t == 8 || t == AV1_V_FLIPADST || t == 6     # FLIPADST_DCT, FLIPADST_ADST, V_FLIPADST, FLIPADST_FLIPADST
    flipLR = t == 5 || t == 7 || t == AV1_H_FLIPADST || t == 6     # DCT_FLIPADST, ADST_FLIPADST, H_FLIPADST, FLIPADST_FLIPADST
    qidx = av1_get_qindex(d, false, d.segment_id)
    dcq = av1_dc_q(bd, qidx + (plane == 0 ? d.DeltaQYDc : plane == 1 ? d.DeltaQUDc : d.DeltaQVDc))
    acq = av1_ac_q(bd, qidx + (plane == 0 ? 0 : plane == 1 ? d.DeltaQUAc : d.DeltaQVAc))
    qmLevel = d.using_qmatrix ? d.SegQMLevel[plane+1, d.segment_id+1] : 15
    useQm = d.using_qmatrix && t < AV1_IDTX && qmLevel < 15
    qm = useQm ? AV1_QM[(qmLevel * 2 + (plane > 0)) * 19 + txSz + 1] : AV1_QM[1]
    Dq = d.Dequant
    Quant = d.Quant
    lim = 1 << (7 + bd)
    lastRow = -1        # the last row with a nonzero coefficient
    nonDc = false       # whether any coefficient but the DC is nonzero
    if useQm
        @inbounds for i in 0:(th - 1), j in 0:(tw - 1)
            qv = Int(Quant[i*tw+j+1])
            if qv == 0
                Dq[i+1, j+1] = 0
                continue
            end
            lastRow = i
            (i | j) != 0 && (nonDc = true)
            q = (i == 0 && j == 0) ? dcq : acq
            q = av1_round2(q * Int(qm[i*tw+j+1]), 5)
            dq = qv * q
            dq2 = dq < 0 ? -((-dq & 0xFFFFFF) ÷ dqDenom) : (dq & 0xFFFFFF) ÷ dqDenom
            Dq[i+1, j+1] = clamp(dq2, -lim, lim - 1)
        end
    else
        # (without branches: a zero level dequantizes to 0; the DC done again with its own quantizer)
        sh = dqDenom == 1 ? 0 : dqDenom == 2 ? 1 : 2
        @inbounds for i in 0:(th - 1)
            o = i * tw
            any = 0
            for j in 1:tw
                qv = Int(Quant[o+j])
                any |= qv
                dq = qv * acq
                a = (abs(dq) & 0xFFFFFF) >> sh
                Dq[i+1, j] = clamp(ifelse(dq < 0, -a, a), -lim, lim - 1)
            end
            any != 0 && (lastRow = i)
        end
        @inbounds begin
            dq = Int(Quant[1]) * dcq
            a = (abs(dq) & 0xFFFFFF) >> sh
            Dq[1, 1] = clamp(ifelse(dq < 0, -a, a), -lim, lim - 1)
            nonDc = lastRow > 0
            for j in 2:tw
                Quant[j] != 0 && (nonDc = true)
            end
        end
    end
    av1_inverse_transform_2d!(d, txSz, log2W, log2H, w, h, lastRow, nonDc)
    F = d.CurrFrame[plane+1]
    R = d.Residual
    maxv = (1 << bd) - 1
    if !flipLR && !flipUD
        mv = Int32(maxv)
        @inbounds for i in 0:(h - 1)
            @simd ivdep for j in 1:w
                F[x+j, y+i+1] = clamp(Int32(F[x+j, y+i+1]) + R[j, i+1], Int32(0), mv) % UInt16
            end
        end
        return nothing
    end
    @inbounds for i in 0:(h - 1), j in 0:(w - 1)
        xx = flipLR ? w - j - 1 : j
        yy = flipUD ? h - i - 1 : i
        F[x+xx+1, y+yy+1] = clamp(Int(F[x+xx+1, y+yy+1]) + Int(R[j+1, i+1]), 0, maxv)
    end
    nothing
end

function av1_cos128_slow(angle::Int)
    a = angle & 255
    a <= 64 && return Int(AV1_Cos128_Lookup[a+1])
    a <= 128 && return -Int(AV1_Cos128_Lookup[128-a+1])
    a <= 192 && return -Int(AV1_Cos128_Lookup[a-128+1])
    Int(AV1_Cos128_Lookup[256-a+1])
end
const AV1_COS128 = [av1_cos128_slow(a) for a in 0:255]
@inline av1_cos128(angle::Int) = @inbounds AV1_COS128[(angle & 255)+1]
@inline av1_sin128(angle::Int) = av1_cos128(angle - 64)

"B( a, b, angle, flip ): a butterfly rotation of T[a] and T[b] (0-based), swapped after when `flip`."
@inline function av1_B!(T::Vector{Int}, a::Int, b::Int, angle::Int, flip::Bool)
    @inbounds begin
        ta = T[a+1]; tb = T[b+1]
        c = av1_cos128(angle); s = av1_sin128(angle)
        x = ta * c - tb * s
        y = ta * s + tb * c
        x = (x + 2048) >> 12
        y = (y + 2048) >> 12
        if flip
            T[a+1] = y; T[b+1] = x
        else
            T[a+1] = x; T[b+1] = y
        end
    end
    nothing
end
"H( a, b, flip ): a Hadamard rotation, clamped to `r` bits."
@inline function av1_H!(T::Vector{Int}, a::Int, b::Int, flip::Bool, r::Int)
    flip && ((a, b) = (b, a))
    @inbounds begin
        x = T[a+1]; y = T[b+1]
        lo = -(1 << (r - 1)); hi = (1 << (r - 1)) - 1
        T[a+1] = clamp(x + y, lo, hi)
        T[b+1] = clamp(x - y, lo, hi)
    end
    nothing
end
@inline function av1_brev(numBits::Int, x::Int)
    t = 0
    for i in 0:(numBits - 1)
        t |= ((x >> i) & 1) << (numBits - 1 - i)
    end
    t
end
# brev(n, i) for n = 1..6, i = 0..63: AV1_BREV[n][i+1]
const AV1_BREV = ntuple(n -> [av1_brev(n, i) for i in 0:63], 6)

"""
The inverse DCT's butterfly steps for size 2^n (8.7.1.3), as calls of `B(a, b, angle, flip)` and `H(a, b, flip)` on the
0-based (bit-reversed) inputs: av1_inverse_dct_ops records them, to generate the straight-line transforms.
"""
function av1_inverse_dct_steps(n::Int, B, H)
    if n == 6
        for i in 0:15; B(32 + i, 63 - i, 63 - 4 * AV1_BREV[4][i+1], false); end
    end
    if n >= 5
        for i in 0:7; B(16 + i, 31 - i, 6 + (AV1_BREV[3][8-i] << 3), false); end
    end
    if n == 6
        for i in 0:15; H(32 + i * 2, 33 + i * 2, (i & 1) == 1); end
    end
    if n >= 4
        for i in 0:3; B(8 + i, 15 - i, 12 + (AV1_BREV[2][4-i] << 4), false); end
    end
    if n >= 5
        for i in 0:7; H(16 + 2i, 17 + 2i, (i & 1) == 1); end
    end
    if n == 6
        for i in 0:3, j in 0:1; B(62 - i * 4 - j, 33 + i * 4 + j, 60 - 16 * AV1_BREV[2][i+1] + 64 * j, true); end
    end
    if n >= 3
        for i in 0:1; B(4 + i, 7 - i, 56 - 32i, false); end
    end
    if n >= 4
        for i in 0:3; H(8 + 2i, 9 + 2i, (i & 1) == 1); end
    end
    if n >= 5
        for i in 0:1, j in 0:1; B(30 - 4i - j, 17 + 4i + j, 24 + (j << 6) + ((1 - i) << 5), true); end
    end
    if n == 6
        for i in 0:7, j in 0:1; H(32 + i * 4 + j, 35 + i * 4 - j, (i & 1) == 1); end
    end
    for i in 0:1; B(2i, 2i + 1, 32 + 16i, i == 0); end
    if n >= 3
        for i in 0:1; H(4 + 2i, 5 + 2i, i == 1); end
    end
    if n >= 4
        for i in 0:1; B(14 - i, 9 + i, 48 + 64i, true); end
    end
    if n >= 5
        for i in 0:3, j in 0:1; H(16 + 4i + j, 19 + 4i - j, (i & 1) == 1); end
    end
    if n == 6
        for i in 0:1, j in 0:3; B(61 - i * 8 - j, 34 + i * 8 + j, 56 - i * 32 + (j >> 1) * 64, true); end
    end
    for i in 0:1; H(i, 3 - i, false); end
    n >= 3 && B(6, 5, 32, true)
    if n >= 4
        for i in 0:1, j in 0:1; H(8 + 4i + j, 11 + 4i - j, i == 1); end
    end
    if n >= 5
        for i in 0:3; B(29 - i, 18 + i, 48 + (i >> 1) * 64, true); end
    end
    if n == 6
        for i in 0:3, j in 0:3; H(32 + 8i + j, 39 + 8i - j, (i & 1) == 1); end
    end
    if n >= 3
        for i in 0:3; H(i, 7 - i, false); end
    end
    if n >= 4
        for i in 0:1; B(13 - i, 10 + i, 32, true); end
    end
    if n >= 5
        for i in 0:1, j in 0:3; H(16 + i * 8 + j, 23 + i * 8 - j, i == 1); end
    end
    if n == 6
        for i in 0:7; B(59 - i, 36 + i, i < 4 ? 48 : 112, true); end
    end
    if n >= 4
        for i in 0:7; H(i, 15 - i, false); end
    end
    if n >= 5
        for i in 0:3; B(27 - i, 20 + i, 32, true); end
    end
    if n == 6
        for i in 0:7
            H(32 + i, 47 - i, false)
            H(48 + i, 63 - i, true)
        end
    end
    if n >= 5
        for i in 0:15; H(i, 31 - i, false); end
    end
    if n == 6
        for i in 0:7; B(55 - i, 40 + i, 32, true); end
    end
    if n == 6
        for i in 0:31; H(i, 63 - i, false); end
    end
    nothing
end

"The inverse DCT's operations for size 2^n: (:B, a, b, angle, flip) and (:H, a, b, flip)."
function av1_inverse_dct_ops(n::Int)
    ops = Tuple{Symbol,Int,Int,Int,Bool}[]
    av1_inverse_dct_steps(n, (a, b, angle, flip) -> push!(ops, (:B, a, b, angle, flip)),
                          (a, b, flip) -> push!(ops, (:H, a, b, 0, flip)))
    ops
end

# the inverse DCTs of 4 to 64 samples as straight-line code over locals: av1_idct_n!(T, r) for n = 2..6, the input in T
# (in order), the output back in T
for n in 2:6
    n0 = 1 << n
    v = [Symbol("t", i) for i in 0:(n0 - 1)]
    code = Expr[]
    for i in 0:(n0 - 1)
        push!(code, :($(v[i+1]) = @inbounds T[$(AV1_BREV[n][i+1] + 1)]))
    end
    for (op, a, b, angle, flip) in av1_inverse_dct_ops(n)
        if op === :B
            c = av1_cos128(angle); sn = av1_sin128(angle)
            x = flip ? v[b+1] : v[a+1]; y = flip ? v[a+1] : v[b+1]
            push!(code, :(($x, $y) = (($(v[a+1]) * $c - $(v[b+1]) * $sn + 2048) >> 12,
                                      ($(v[a+1]) * $sn + $(v[b+1]) * $c + 2048) >> 12)))
        else
            (a, b) = flip ? (b, a) : (a, b)
            push!(code, :(($(v[a+1]), $(v[b+1])) = (clamp($(v[a+1]) + $(v[b+1]), lo, hi), clamp($(v[a+1]) - $(v[b+1]), lo, hi))))
        end
    end
    for i in 0:(n0 - 1)
        push!(code, :(@inbounds T[$(i + 1)] = $(v[i+1])))
    end
    @eval function $(Symbol("av1_idct", n0, "!"))(T::Vector{Int}, r::Int)
        lo = -(1 << (r - 1)); hi = (1 << (r - 1)) - 1
        $(code...)
        nothing
    end
end

# and the column transforms of a whole block at once, av1_idct_cols_n!(R, w, r, shift): each of R's columns
# R[j, 1:n] (j in 1:w) transformed and rounded by `shift` in place, the columns side by side (vectorized along j, in
# 32 bits: the column clamp is at most 18 bits, so the rotations' products stay under 2^31)
for n in 2:6
    n0 = 1 << n
    v = [Symbol("t", i) for i in 0:(n0 - 1)]
    code = Expr[]
    for i in 0:(n0 - 1)
        push!(code, :($(v[i+1]) = R[j, $(AV1_BREV[n][i+1] + 1)]))
    end
    for (op, a, b, angle, flip) in av1_inverse_dct_ops(n)
        if op === :B
            c = Int32(av1_cos128(angle)); sn = Int32(av1_sin128(angle))
            x = flip ? v[b+1] : v[a+1]; y = flip ? v[a+1] : v[b+1]
            push!(code, :(($x, $y) = (($(v[a+1]) * $c - $(v[b+1]) * $sn + Int32(2048)) >> 12,
                                      ($(v[a+1]) * $sn + $(v[b+1]) * $c + Int32(2048)) >> 12)))
        else
            (a, b) = flip ? (b, a) : (a, b)
            push!(code, :(($(v[a+1]), $(v[b+1])) = (clamp($(v[a+1]) + $(v[b+1]), lo, hi), clamp($(v[a+1]) - $(v[b+1]), lo, hi))))
        end
    end
    for i in 0:(n0 - 1)
        push!(code, :(R[j, $(i + 1)] = ($(v[i+1]) + rnd) >> sh))
    end
    @eval function $(Symbol("av1_idct_cols_", n0, "!"))(R::Matrix{Int32}, w::Int, r::Int, shift::Int)
        lo = Int32(-(1 << (r - 1))); hi = Int32((1 << (r - 1)) - 1)
        sh = Int32(shift); rnd = Int32(shift == 0 ? 0 : 1 << (shift - 1))
        @inbounds @simd ivdep for j in 1:w
            $(code...)
        end
        nothing
    end
end

# and the row transforms of a block's first `nrows` rows at once, av1_idct_rows_n!(R, Dq, nrows, rect, r, lo2, hi2,
# shift): the dequantized coefficients Dq[i, j] (row i), scaled by 1/√2 first when `rect`, transformed, rounded by
# `shift` and clamped to lo2:hi2 into R[j, i], the rows side by side (in 32 bits: for depths to 10, the row clamp is at
# most 18 bits). Only the first 32 coefficients of a 64-sample row can be nonzero.
for n in 2:6
    n0 = 1 << n
    v = [Symbol("t", i) for i in 0:(n0 - 1)]
    code = Expr[]
    for i in 0:(n0 - 1)
        k = AV1_BREV[n][i+1]
        if k >= 32
            push!(code, :($(v[i+1]) = Int32(0)))
        else
            push!(code, :($(v[i+1]) = Dq[i, $(k + 1)]))
            push!(code, :($(v[i+1]) = rect ? ($(v[i+1]) * Int32(2896) + Int32(2048)) >> 12 : $(v[i+1])))
        end
    end
    for (op, a, b, angle, flip) in av1_inverse_dct_ops(n)
        if op === :B
            c = Int32(av1_cos128(angle)); sn = Int32(av1_sin128(angle))
            x = flip ? v[b+1] : v[a+1]; y = flip ? v[a+1] : v[b+1]
            push!(code, :(($x, $y) = (($(v[a+1]) * $c - $(v[b+1]) * $sn + Int32(2048)) >> 12,
                                      ($(v[a+1]) * $sn + $(v[b+1]) * $c + Int32(2048)) >> 12)))
        else
            (a, b) = flip ? (b, a) : (a, b)
            push!(code, :(($(v[a+1]), $(v[b+1])) = (clamp($(v[a+1]) + $(v[b+1]), lo, hi), clamp($(v[a+1]) - $(v[b+1]), lo, hi))))
        end
    end
    for j in 0:(n0 - 1)
        push!(code, :(R[$(j + 1), i] = clamp(($(v[j+1]) + rnd) >> sh, lo2, hi2)))
    end
    @eval function $(Symbol("av1_idct_rows_", n0, "!"))(R::Matrix{Int32}, Dq::Matrix{Int32}, nrows::Int, rect::Bool, r::Int,
                                                       lo2::Int32, hi2::Int32, shift::Int)
        lo = Int32(-(1 << (r - 1))); hi = Int32((1 << (r - 1)) - 1)
        sh = Int32(shift); rnd = Int32(shift == 0 ? 0 : 1 << (shift - 1))
        @inbounds @simd ivdep for i in 1:nrows
            $(code...)
        end
        nothing
    end
end

"The inverse DCT of the first `nrows` rows of the dequantized coefficients (av1_idct_rows_n!)."
function av1_inverse_dct_rows!(R::Matrix{Int32}, Dq::Matrix{Int32}, n::Int, nrows::Int, rect::Bool, r::Int, lo2::Int32,
                               hi2::Int32, shift::Int)
    n == 2 ? av1_idct_rows_4!(R, Dq, nrows, rect, r, lo2, hi2, shift) :
    n == 3 ? av1_idct_rows_8!(R, Dq, nrows, rect, r, lo2, hi2, shift) :
    n == 4 ? av1_idct_rows_16!(R, Dq, nrows, rect, r, lo2, hi2, shift) :
    n == 5 ? av1_idct_rows_32!(R, Dq, nrows, rect, r, lo2, hi2, shift) :
             av1_idct_rows_64!(R, Dq, nrows, rect, r, lo2, hi2, shift)
    nothing
end

"The inverse DCT of each column of the residual (av1_idct_cols_n!)."
function av1_inverse_dct_cols!(R::Matrix{Int32}, n::Int, w::Int, r::Int, shift::Int)
    n == 2 ? av1_idct_cols_4!(R, w, r, shift) : n == 3 ? av1_idct_cols_8!(R, w, r, shift) :
    n == 4 ? av1_idct_cols_16!(R, w, r, shift) : n == 5 ? av1_idct_cols_32!(R, w, r, shift) :
             av1_idct_cols_64!(R, w, r, shift)
    nothing
end

function av1_inverse_dct!(d::AV1Decoder, n::Int, r::Int)
    T = d.T
    n == 2 ? av1_idct4!(T, r) : n == 3 ? av1_idct8!(T, r) : n == 4 ? av1_idct16!(T, r) : n == 5 ? av1_idct32!(T, r) :
             av1_idct64!(T, r)
    nothing
end

function av1_inverse_adst_in_perm!(d::AV1Decoder, n::Int)
    T = d.T; cT = d.copyT
    n0 = 1 << n
    @inbounds for i in 1:n0; cT[i] = T[i]; end
    @inbounds for i in 0:(n0 - 1)
        idx = (i & 1) == 1 ? i - 1 : n0 - i - 1
        T[i+1] = cT[idx+1]
    end
    nothing
end
function av1_inverse_adst_out_perm!(d::AV1Decoder, n::Int)
    T = d.T; cT = d.copyT
    n0 = 1 << n
    @inbounds for i in 1:n0; cT[i] = T[i]; end
    @inbounds for i in 0:(n0 - 1)
        a = (i >> 3) & 1
        b = ((i >> 2) & 1) ⊻ ((i >> 3) & 1)
        c = ((i >> 1) & 1) ⊻ ((i >> 2) & 1)
        dd = (i & 1) ⊻ ((i >> 1) & 1)
        idx = ((dd << 3) | (c << 2) | (b << 1) | a) >> (4 - n)
        T[i+1] = (i & 1) == 1 ? -cT[idx+1] : cT[idx+1]
    end
    nothing
end

function av1_inverse_adst!(d::AV1Decoder, n::Int, r::Int)
    T = d.T
    if n == 2
        @inbounds begin
            s0 = 1321 * T[1]; s1 = 2482 * T[1]; s2 = 3344 * T[2]; s3 = 3803 * T[3]
            s4 = 1321 * T[3]; s5 = 2482 * T[4]; s6 = 3803 * T[4]
            a7 = T[1] - T[3]
            b7 = a7 + T[4]
            s0 = s0 + s3
            s1 = s1 - s4
            s3 = s2
            s2 = 3344 * b7
            s0 = s0 + s5
            s1 = s1 - s6
            x0 = s0 + s3
            x1 = s1 + s3
            x2 = s2
            x3 = s0 + s1
            x3 = x3 - s3
            T[1] = av1_round2(x0, 12); T[2] = av1_round2(x1, 12); T[3] = av1_round2(x2, 12); T[4] = av1_round2(x3, 12)
        end
    elseif n == 3
        av1_inverse_adst_in_perm!(d, 3)
        for i in 0:3; av1_B!(T, 2i, 2i + 1, 60 - 16i, true); end
        for i in 0:3; av1_H!(T, i, 4 + i, false, r); end
        for i in 0:1; av1_B!(T, 4 + 3i, 5 + i, 48 - 32i, true); end
        for i in 0:1, j in 0:1; av1_H!(T, 4j + i, 2 + 4j + i, false, r); end
        for i in 0:1; av1_B!(T, 2 + 4i, 3 + 4i, 32, true); end
        av1_inverse_adst_out_perm!(d, 3)
    else
        av1_inverse_adst_in_perm!(d, 4)
        for i in 0:7; av1_B!(T, 2i, 2i + 1, 62 - 8i, true); end
        for i in 0:7; av1_H!(T, i, 8 + i, false, r); end
        for i in 0:1
            av1_B!(T, 8 + 2i, 9 + 2i, 56 - 32i, true)
            av1_B!(T, 13 + 2i, 12 + 2i, 8 + 32i, true)
        end
        for i in 0:3, j in 0:1; av1_H!(T, 8j + i, 4 + 8j + i, false, r); end
        for i in 0:1, j in 0:1; av1_B!(T, 4 + 8j + 3i, 5 + 8j + i, 48 - 32i, true); end
        for i in 0:1, j in 0:3; av1_H!(T, 4j + i, 2 + 4j + i, false, r); end
        for i in 0:3; av1_B!(T, 2 + 4i, 3 + 4i, 32, true); end
        av1_inverse_adst_out_perm!(d, 4)
    end
    nothing
end

function av1_inverse_identity!(d::AV1Decoder, n::Int)
    T = d.T
    @inbounds if n == 2
        for i in 1:4; T[i] = av1_round2(T[i] * 5793, 12); end
    elseif n == 3
        for i in 1:8; T[i] = T[i] * 2; end
    elseif n == 4
        for i in 1:16; T[i] = av1_round2(T[i] * 11586, 12); end
    else
        for i in 1:32; T[i] = T[i] * 4; end
    end
    nothing
end

function av1_inverse_wht!(d::AV1Decoder, shift::Int)
    T = d.T
    @inbounds begin
        a = T[1] >> shift; c = T[2] >> shift; dd = T[3] >> shift; b = T[4] >> shift
        a += c
        dd -= b
        e = (a - dd) >> 1
        b = e - b
        c = e - c
        a -= b
        dd += c
        T[1] = a; T[2] = b; T[3] = c; T[4] = dd
    end
    nothing
end

# the row (horizontal) and column (vertical) 1D transform of each transform type: 0 DCT, 1 ADST, 2 identity
const AV1_ROW_TX = (0, 0, 1, 1, 0, 1, 1, 1, 1, 2, 2, 0, 2, 1, 2, 1)
const AV1_COL_TX = (0, 1, 0, 1, 1, 0, 1, 1, 1, 2, 0, 2, 1, 2, 1, 2)

function av1_inverse_transform_2d!(d::AV1Decoder, txSz::Int, log2W::Int, log2H::Int, w::Int, h::Int,
                                   lastRow::Int = 31, nonDc::Bool = true)
    bd = d.seq.BitDepth
    T = d.T
    Dq = d.Dequant
    R = d.Residual
    lossless = d.Lossless
    rowShift = lossless ? 0 : Int(AV1_Transform_Row_Shift[txSz+1])
    colShift = lossless ? 0 : 4
    rowClampRange = bd + 8
    colClampRange = max(bd + 6, 16)
    t = d.PlaneTxType
    rowTx = AV1_ROW_TX[t+1]
    colTx = AV1_COL_TX[t+1]
    rect = abs(log2W - log2H) == 1
    clo = -(1 << (colClampRange - 1)); chi = (1 << (colClampRange - 1)) - 1
    if !nonDc && !lossless && rowTx == 0 && colTx == 0
        # only the DC: every row transform's outputs are equal, and so are every column's, so the residual is one
        # value, found by one row and one column transform
        @inbounds begin
            T[1] = Int(Dq[1, 1])
            for j in 2:w; T[j] = 0; end
            rect && (T[1] = av1_round2(T[1] * 2896, 12))
        end
        av1_inverse_dct!(d, log2W, rowClampRange)
        v = @inbounds clamp(av1_round2(T[1], rowShift), clo, chi)
        @inbounds begin
            T[1] = v
            for i in 2:h; T[i] = 0; end
        end
        av1_inverse_dct!(d, log2H, colClampRange)
        v = @inbounds av1_round2(T[1], colShift)
        @inbounds for i in 1:h, j in 1:w
            R[j, i] = v
        end
        return nothing
    end
    if !lossless && rowTx == 0 && rowClampRange <= 18
        nrows = min(lastRow + 1, h, 32)
        av1_inverse_dct_rows!(R, Dq, log2W, nrows, rect, rowClampRange, Int32(clo), Int32(chi), rowShift)
        @inbounds for i in nrows:(h - 1), j in 1:w
            R[j, i+1] = 0
        end
    else
    for i in 0:(h - 1)
        if i > lastRow
            # a row of zero coefficients transforms to zeros
            @inbounds for j in 1:w; R[j, i+1] = 0; end
            continue
        end
        @inbounds if i < 32
            for j in 0:(w - 1)
                T[j+1] = j < 32 ? Int(Dq[i+1, j+1]) : 0
            end
        else
            for j in 0:(w - 1); T[j+1] = 0; end
        end
        if rect
            @inbounds for j in 1:w
                T[j] = av1_round2(T[j] * 2896, 12)
            end
        end
        if lossless
            av1_inverse_wht!(d, 2)
        elseif rowTx == 0
            av1_inverse_dct!(d, log2W, rowClampRange)
        elseif rowTx == 1
            av1_inverse_adst!(d, log2W, rowClampRange)
        else
            av1_inverse_identity!(d, log2W)
        end
        @inbounds for j in 0:(w - 1)
            R[j+1, i+1] = clamp(av1_round2(T[j+1], rowShift), clo, chi)
        end
    end
    end
    if !lossless && colTx == 0 && colClampRange <= 18
        av1_inverse_dct_cols!(R, log2H, w, colClampRange, colShift)
        return nothing
    end
    for j in 0:(w - 1)
        @inbounds for i in 0:(h - 1)
            T[i+1] = Int(R[j+1, i+1])
        end
        if lossless
            av1_inverse_wht!(d, 0)
        elseif colTx == 0
            av1_inverse_dct!(d, log2H, colClampRange)
        elseif colTx == 1
            av1_inverse_adst!(d, log2H, colClampRange)
        else
            av1_inverse_identity!(d, log2H)
        end
        @inbounds for i in 0:(h - 1)
            R[j+1, i+1] = av1_round2(T[i+1], colShift)
        end
    end
    nothing
end

# --- intra block copy (5.11.24-26, 7.10.2, 7.11.3) -------------------------------------------------------------------

function av1_compute_prediction!(d::AV1Decoder)
    d.use_intrabc && return av1_intrabc_predict!(d)
    d.is_inter && return av1_inter_compute_prediction!(d)
    nothing
end

# find_mv_stack( 0 ) for an intra block copy block: the candidates are the intra block copy vectors of the
# neighbouring blocks (the other blocks of an intra frame have no vectors, and there are no temporal or global ones)
function av1_ibc_add_candidate!(d::AV1Decoder, mvRow::Int, mvCol::Int, weight::Int)
    d.IsInters[mvCol+1, mvRow+1] || return nothing
    # (RefFrames[][][0] is INTRA_FRAME, as RefFrame[0]: search stack with candList 0)
    m0 = Int(d.Mvs[1, 1, mvCol+1, mvRow+1])
    m1 = Int(d.Mvs[2, 1, mvCol+1, mvRow+1])
    # lower_mv_precision with force_integer_mv
    m0 = m0 > 0 ? ((abs(m0) + 3) >> 3) << 3 : -(((abs(m0) + 3) >> 3) << 3)
    m1 = m1 > 0 ? ((abs(m1) + 3) >> 3) << 3 : -(((abs(m1) + 3) >> 3) << 3)
    d.FoundMatch = true
    for idx in 1:d.NumMvFound
        if d.RefStackMv[1, idx] == m0 && d.RefStackMv[2, idx] == m1
            d.WeightStack[idx] += weight
            return nothing
        end
    end
    if d.NumMvFound < 8
        d.NumMvFound += 1
        d.RefStackMv[1, d.NumMvFound] = m0
        d.RefStackMv[2, d.NumMvFound] = m1
        d.WeightStack[d.NumMvFound] = weight
    end
    nothing
end

function av1_ibc_scan_row!(d::AV1Decoder, deltaRow::Int)
    bw4 = av1_bw4(d.MiSize)
    end4 = min(min(bw4, d.MiCols - d.MiCol), 16)
    deltaCol = 0
    useStep16 = bw4 >= 16
    if abs(deltaRow) > 1
        deltaRow += d.MiRow & 1
        deltaCol = 1 - (d.MiCol & 1)
    end
    i = 0
    while i < end4
        mvRow = d.MiRow + deltaRow
        mvCol = d.MiCol + deltaCol + i
        av1_is_inside(d, mvRow, mvCol) || break
        len = min(bw4, av1_bw4(d.MiSizes[mvCol+1, mvRow+1]))
        abs(deltaRow) > 1 && (len = max(2, len))
        useStep16 && (len = max(4, len))
        av1_ibc_add_candidate!(d, mvRow, mvCol, len * 2)
        i += len
    end
    nothing
end

function av1_ibc_scan_col!(d::AV1Decoder, deltaCol::Int)
    bh4 = av1_bh4(d.MiSize)
    end4 = min(min(bh4, d.MiRows - d.MiRow), 16)
    deltaRow = 0
    useStep16 = bh4 >= 16
    if abs(deltaCol) > 1
        deltaRow = 1 - (d.MiRow & 1)
        deltaCol += d.MiCol & 1
    end
    i = 0
    while i < end4
        mvRow = d.MiRow + deltaRow + i
        mvCol = d.MiCol + deltaCol
        av1_is_inside(d, mvRow, mvCol) || break
        len = min(bh4, av1_bh4(d.MiSizes[mvCol+1, mvRow+1]))
        abs(deltaCol) > 1 && (len = max(2, len))
        useStep16 && (len = max(4, len))
        av1_ibc_add_candidate!(d, mvRow, mvCol, len * 2)
        i += len
    end
    nothing
end

function av1_ibc_scan_point!(d::AV1Decoder, deltaRow::Int, deltaCol::Int)
    mvRow = d.MiRow + deltaRow
    mvCol = d.MiCol + deltaCol
    if av1_is_inside(d, mvRow, mvCol) && mvRow < d.MiRows && mvCol < d.MiCols && d.RefWritten[mvCol+1, mvRow+1]
        av1_ibc_add_candidate!(d, mvRow, mvCol, 4)
    end
    nothing
end

function av1_ibc_sort!(d::AV1Decoder, start::Int, stop::Int)
    W = d.WeightStack; S = d.RefStackMv
    while stop > start
        newEnd = start
        for idx in (start + 1):(stop - 1)
            if W[idx] < W[idx+1]
                W[idx], W[idx+1] = W[idx+1], W[idx]
                S[1, idx], S[1, idx+1] = S[1, idx+1], S[1, idx]
                S[2, idx], S[2, idx+1] = S[2, idx+1], S[2, idx]
                newEnd = idx
            end
        end
        stop = newEnd
    end
    nothing
end

function av1_ibc_find_mv_stack!(d::AV1Decoder)
    bw4 = av1_bw4(d.MiSize)
    bh4 = av1_bh4(d.MiSize)
    d.NumMvFound = 0
    d.FoundMatch = false
    av1_ibc_scan_row!(d, -1)
    d.FoundMatch = false
    av1_ibc_scan_col!(d, -1)
    d.FoundMatch = false
    max(bw4, bh4) <= 16 && av1_ibc_scan_point!(d, -1, bw4)
    numNearest = d.NumMvFound
    for idx in 1:numNearest
        d.WeightStack[idx] += 640   # REF_CAT_LEVEL
    end
    av1_ibc_scan_point!(d, -1, -1)
    av1_ibc_scan_row!(d, -3)
    av1_ibc_scan_col!(d, -3)
    bh4 > 1 && av1_ibc_scan_row!(d, -5)
    bw4 > 1 && av1_ibc_scan_col!(d, -5)
    av1_ibc_sort!(d, 0, numNearest)
    av1_ibc_sort!(d, numNearest, d.NumMvFound)
    # (the extra search finds nothing in an intra frame; the global motion candidates are zero)
    for idx in (d.NumMvFound + 1):2
        d.RefStackMv[1, idx] = 0
        d.RefStackMv[2, idx] = 0
    end
    # clamping
    bw = av1_block_width(d.MiSize); bh = av1_block_height(d.MiSize)
    for idx in 1:d.NumMvFound
        border = 128 + bh * 8
        mbToTopEdge = -((d.MiRow * 4) * 8)
        mbToBottomEdge = ((d.MiRows - bh4 - d.MiRow) * 4) * 8
        d.RefStackMv[1, idx] = clamp(d.RefStackMv[1, idx], mbToTopEdge - border, mbToBottomEdge + border)
        border = 128 + bw * 8
        mbToLeftEdge = -((d.MiCol * 4) * 8)
        mbToRightEdge = ((d.MiCols - bw4 - d.MiCol) * 4) * 8
        d.RefStackMv[2, idx] = clamp(d.RefStackMv[2, idx], mbToLeftEdge - border, mbToRightEdge + border)
    end
    nothing
end

function av1_read_mv_component(d::AV1Decoder, comp::Int)
    c = d.cdf
    sign = av1_sym(d, c.mv_sign, 2, comp + 1, 2)
    mv_class = av1_sym(d, c.mv_class, 11, comp + 1, 2)
    if mv_class == 0
        class0_bit = av1_sym(d, c.mv_class0_bit, 2, comp + 1, 2)
        # (force_integer_mv: fr 3 and hp 1)
        mag = ((class0_bit << 3) | (3 << 1) | 1) + 1
    else
        dd = 0
        for i in 0:(mv_class - 1)
            dd |= av1_sym(d, c.mv_bit, 2, i + 1, comp + 1, 2) << i
        end
        mag = 2 << (mv_class + 2)
        mag += ((dd << 3) | (3 << 1) | 1) + 1
    end
    sign == 1 ? -mag : mag
end

"An intra block copy block's vector: find_mv_stack( 0 ) and assign_mv( 0 )."
function av1_intrabc_mv!(d::AV1Decoder)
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
    # read_mv( 0 ) with MvCtx MV_INTRABC_CONTEXT
    joint = av1_sym(d, d.cdf.mv_joint, 4, 2)
    d0 = (joint == 2 || joint == 3) ? av1_read_mv_component(d, 0) : 0   # MV_JOINT_HZVNZ, MV_JOINT_HNZVNZ
    d1 = (joint == 1 || joint == 3) ? av1_read_mv_component(d, 1) : 0   # MV_JOINT_HNZVZ, MV_JOINT_HNZVNZ
    d.Mv[1] = p0 + d0
    d.Mv[2] = p1 + d1
    nothing
end

"The intra block copy prediction: the block inter prediction process from the current (unfiltered) frame, with the
bilinear filter and no scaling."
function av1_intrabc_predict!(d::AV1Decoder)
    s = d.seq
    bd = s.BitDepth
    maxv = (1 << bd) - 1
    round0 = bd == 12 ? 5 : 3
    round1 = bd == 12 ? 9 : 11
    for plane in 0:(d.HasChroma ? 2 : 0)
        planeSz = av1_plane_residual_size(d, d.MiSize, plane)
        w = av1_bw4(planeSz) * 4
        h = av1_bh4(planeSz) * 4
        subX = plane > 0 ? s.subsampling_x : 0
        subY = plane > 0 ? s.subsampling_y : 0
        x = (d.MiCol >> subX) * 4
        y = (d.MiRow >> subY) * 4
        F = d.CurrFrame[plane+1]
        startX = (((x << 4) + ((2 * d.Mv[2]) >> subX)) << 6) + 32
        startY = (((y << 4) + ((2 * d.Mv[1]) >> subY)) << 6) + 32
        lastX = ((d.MiCols * 4 + subX) >> subX) - 1
        lastY = ((d.MiRows * 4 + subY) >> subY) - 1
        fx = (startX >> 6) & 15
        fy = (startY >> 6) & 15
        ih = h + 7
        inter = zeros(Int, w, ih)
        for r in 0:(ih - 1)
            yy = clamp((startY >> 10) + r - 3, 0, lastY)
            for c in 0:(w - 1)
                p = startX + 1024c
                xx = p >> 10
                # bilinear taps 3 and 4: 128 - 8f and 8f
                a = Int(F[clamp(xx, 0, lastX)+1, yy+1])
                b = Int(F[clamp(xx + 1, 0, lastX)+1, yy+1])
                inter[c+1, r+1] = av1_round2((128 - 8fx) * a + 8fx * b, round0)
            end
        end
        for r in 0:(h - 1), c in 0:(w - 1)
            p = (startY & 1023) + 1024r
            base = p >> 10
            v = (128 - 8fy) * inter[c+1, base+3+1] + 8fy * inter[c+1, base+4+1]
            F[x+c+1, y+r+1] = clamp(av1_round2(v, round1), 0, maxv)
        end
    end
    nothing
end
