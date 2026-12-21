# AV1 in-loop filtering (the AV1 specification's sections 7.14-7.17): the deblocking loop filter, CDEF, super-resolution
# upscaling and loop restoration (Wiener and self-guided).
#
# Frames are the decoder's planes: Matrix{UInt16} indexed [x+1, y+1].

"The post-processing of decode_frame_wrapup (7.4): loop filter, CDEF, upscaling and loop restoration. Leaves the
final frame in d.CurrFrame."
function av1_postprocess!(d::AV1Decoder)
    # 1. deblocking (in place)
    if d.loop_filter_level[1] != 0 || d.loop_filter_level[2] != 0
        av1_lf_frame!(d)
    end
    # 2. CDEF: CdefFrame (the same matrices as CurrFrame when CDEF changes nothing)
    cdef = av1_cdef_frame(d)
    # 3./4. upscaling
    curr = d.CurrFrame
    if d.use_superres
        upCdef = av1_superres_upscale(d, cdef)
        upCurr = (cdef === curr || !d.UsesLr) ? upCdef : av1_superres_upscale(d, curr)
    else
        upCdef = cdef
        upCurr = curr
    end
    # 5. loop restoration
    d.CurrFrame = d.UsesLr ? av1_lr_frame(d, upCurr, upCdef) : upCdef
    # (the deblocked planes the final frame doesn't use are free for the next frames)
    if !d.use_superres
        av1_pool_give!(d, filter(m -> !any(x -> x === m, d.CurrFrame), curr))
    end
    nothing
end

# --- the loop filter (7.14) ------------------------------------------------------------------------------------------

"The adaptive filter strength selection (7.14.4, 7.14.5) of the block at luma 4x4 position (row, col): lvl."
function av1_lf_level(d::AV1Decoder, row::Int, col::Int, plane::Int, pass::Int)
    segment = Int(d.SegmentIds[col+1, row+1])
    i = plane == 0 ? pass : plane + 1
    deltaLF = !d.delta_lf_present ? 0 : Int(d.delta_lf_multi ? d.DeltaLFs[i+1, col+1, row+1] : d.DeltaLFs[1, col+1, row+1])
    lvlSeg = clamp(deltaLF + d.loop_filter_level[i+1], 0, 63)
    feature = 1 + i   # SEG_LVL_ALT_LF_Y_V + i
    if d.segmentation_enabled && d.FeatureEnabled[feature+1, segment+1]
        lvlSeg = clamp(d.FeatureData[feature+1, segment+1] + lvlSeg, 0, 63)
    end
    if d.loop_filter_delta_enabled
        nShift = lvlSeg >> 5
        # (intra frames: every block's reference frame is INTRA_FRAME)
        ref = d.FrameIsIntra ? AV1_INTRA_FRAME : Int(d.RefFrames[1, col+1, row+1])
        if ref == AV1_INTRA_FRAME
            lvlSeg = clamp(lvlSeg + (d.loop_filter_ref_deltas[1] << nShift), 0, 63)
        else
            mode = Int(d.YModes[col+1, row+1])
            modeType = (mode >= AV1_NEARESTMV && mode != AV1_GLOBALMV && mode != AV1_GLOBAL_GLOBALMV) ? 1 : 0
            lvlSeg = clamp(lvlSeg + (d.loop_filter_ref_deltas[ref+1] << nShift) +
                           (d.loop_filter_mode_deltas[modeType+1] << nShift), 0, 63)
        end
    end
    lvlSeg
end

function av1_lf_frame!(d::AV1Decoder)
    s = d.seq
    bd = s.BitDepth
    buf = zeros(Int, 32)
    # (without segmentation and delta_lf, a block's level depends only on the edge's plane and direction, its reference
    # frame and its mode type: av1_lf_level's values for those, [i+1, ref+1, modeType+1])
    simple = !d.segmentation_enabled && !d.delta_lf_present
    lvls = zeros(Int, 4, 8, 2)
    if simple
        for i in 0:3, ref in 0:7, mt in 0:1
            lvlSeg = clamp(d.loop_filter_level[i+1], 0, 63)
            if d.loop_filter_delta_enabled
                nShift = lvlSeg >> 5
                lvlSeg = ref == AV1_INTRA_FRAME ? clamp(lvlSeg + (d.loop_filter_ref_deltas[1] << nShift), 0, 63) :
                         clamp(lvlSeg + (d.loop_filter_ref_deltas[ref+1] << nShift) + (d.loop_filter_mode_deltas[mt+1] << nShift),
                               0, 63)
            end
            lvls[i+1, ref+1, mt+1] = lvlSeg
        end
    end
    sharp = d.loop_filter_sharpness
    shift = sharp > 4 ? 2 : sharp > 0 ? 1 : 0
    for plane in 0:(s.NumPlanes - 1)
        (plane == 0 || d.loop_filter_level[plane+2] != 0) || continue
        subX = plane == 0 ? 0 : s.subsampling_x
        subY = plane == 0 ? 0 : s.subsampling_y
        F = d.CurrFrame[plane+1]
        # (the SIMD kernels read and write 16 samples along an edge from its first 4x4 block, and 8 across it, so
        # past the frame's last blocks: into the planes' padding, which the decoder's planes have)
        vec = size(F, 1) >= ((d.MiCols * 4) >> subX) + 16 && size(F, 2) >= ((d.MiRows * 4) >> subY) + 16
        rstep = 1 << subY
        cstep = 1 << subX
        # (pass 0's filters work along rows and pass 1's along columns, and both still meet a row's or column's edges
        # in the specification's order; the SIMD kernels take four edge segments along an edge at a time)
        GC.@preserve F begin
            for row in 0:(4rstep):(d.MiRows - 1), col in 0:cstep:(d.MiCols - 1)
                av1_lf_group!(d, F, lvls, simple, plane, 0, row, col, sharp, shift, vec, buf)
            end
            for row in 0:rstep:(d.MiRows - 1), col in 0:(4cstep):(d.MiCols - 1)
                av1_lf_group!(d, F, lvls, simple, plane, 1, row, col, sharp, shift, vec, buf)
            end
        end
    end
    nothing
end

"""The edge of pass `pass` (0 vertical, 1 horizontal) at the left or top of the 4x4 block (row, col) of `plane` (in
luma 4x4 units): its filter length (0 when it isn't filtered, 4, 6 (chroma), 8 or 16) and its level (7.14.2 - 7.14.5)."""
@inline function av1_lf_edge(d::AV1Decoder, lvls::Array{Int,3}, simple::Bool, plane::Int, pass::Int, row::Int, col::Int)
    (row >= d.MiRows || col >= d.MiCols) && return (0, 0)
    s = d.seq
    subX = plane == 0 ? 0 : s.subsampling_x
    subY = plane == 0 ? 0 : s.subsampling_y
    x = col * 4
    y = row * 4
    (x >= d.FrameWidth || y >= d.FrameHeight) && return (0, 0)
    (pass == 0 && x == 0) && return (0, 0)
    (pass == 1 && y == 0) && return (0, 0)
    lft = d.LoopfilterTxSizes
    dx = pass == 0 ? 1 : 0
    dy = 1 - dx
    rr = row | subY
    cc = col | subX
    xP = x >> subX
    yP = y >> subY
    # (only the transform blocks' edges: checked first, as the cheapest; the sizes are powers of 2)
    txSz = Int(@inbounds lft[(cc >> subX)+1, (rr >> subY)+1, plane+1])
    (pass == 0 ? xP & (av1_txw(txSz) - 1) : yP & (av1_txh(txSz) - 1)) == 0 || return (0, 0)
    prevRow = rr - (dy << subY)
    prevCol = cc - (dx << subX)
    # (isIntra is 1 for every block of an intra frame, so there applyFilter is isTxEdge)
    if !d.FrameIsIntra && @inbounds(d.Skips[cc+1, rr+1] && d.RefFrames[1, cc+1, rr+1] > AV1_INTRA_FRAME)
        planeSize = av1_plane_residual_size(d, Int(d.MiSizes[cc+1, rr+1]), plane)
        isBlockEdge = pass == 0 ? xP & (av1_block_width(planeSize) - 1) == 0 : yP & (av1_block_height(planeSize) - 1) == 0
        isBlockEdge || return (0, 0)
    end
    prevTxSz = Int(@inbounds lft[(prevCol >> subX)+1, (prevRow >> subY)+1, plane+1])
    baseSize = pass == 0 ? min(av1_txw(prevTxSz), av1_txw(txSz)) : min(av1_txh(prevTxSz), av1_txh(txSz))
    filterSize = plane == 0 ? min(16, baseSize) : min(8, baseSize)
    li = plane == 0 ? pass : plane + 1
    if simple
        lvl = av1_lf_level_simple(d, lvls, li, rr, cc)
        lvl == 0 && (lvl = av1_lf_level_simple(d, lvls, li, prevRow, prevCol))
    else
        lvl = av1_lf_level(d, rr, cc, plane, pass)
        lvl == 0 && (lvl = av1_lf_level(d, prevRow, prevCol, plane, pass))
    end
    lvl == 0 && return (0, 0)
    (filterSize == 4 ? 4 : plane != 0 ? 6 : filterSize, lvl)
end

"""The loop filter of pass `pass` on the four edge segments along the edge from the 4x4 block (row, col) of `plane`
(down for pass 0, right for pass 1; in luma 4x4 units): with av1_lf16! when `vec`, else sample by sample."""
@inline function av1_lf_group!(d::AV1Decoder, F::Matrix{UInt16}, lvls::Array{Int,3}, simple::Bool, plane::Int, pass::Int,
                               row::Int, col::Int, sharp::Int, shift::Int, vec::Bool, buf::Vector{Int})
    s = d.seq
    subX = plane == 0 ? 0 : s.subsampling_x
    subY = plane == 0 ? 0 : s.subsampling_y
    dr = pass == 0 ? 1 << subY : 0
    dc = pass == 0 ? 0 : 1 << subX
    bd = s.BitDepth
    sh = bd - 8
    stride = size(F, 1)
    # (first a branchless look at the four segments' transform sizes: most 4x4 blocks' edges aren't transform edges)
    lft = d.LoopfilterTxSizes
    edges = 0
    for g in 0:3
        r = min(row + g * dr, d.MiRows - 1)
        c = min(col + g * dc, d.MiCols - 1)
        txSz = Int(@inbounds lft[((c | subX) >> subX)+1, ((r | subY) >> subY)+1, plane+1])
        pos = pass == 0 ? (c * 4) >> subX : (r * 4) >> subY
        w = Int(@inbounds pass == 0 ? AV1_Tx_Width[txSz+1] : AV1_Tx_Height[txSz+1])
        edges |= Int(pos & (w - 1) == 0) << g
    end
    edges == 0 && return nothing
    lens = lims = blims = thrs = UInt64(0)
    kind = 0
    for g in 0:3
        (edges >> g) & 1 == 0 && continue
        len, lvl = av1_lf_edge(d, lvls, simple, plane, pass, row + g * dr, col + g * dc)
        len == 0 && continue
        limit = sharp > 0 ? clamp(lvl >> shift, 1, 9 - sharp) : max(1, lvl >> shift)
        blimit = 2 * (lvl + 2) + limit
        thresh = lvl >> 4
        if vec
            lens |= UInt64(len) << 16g
            lims |= UInt64(limit << sh) << 16g
            blims |= UInt64(blimit << sh) << 16g
            thrs |= UInt64(thresh << sh) << 16g
            kind = max(kind, len)
        else
            r = row + g * dr
            c = col + g * dc
            k = ((c * 4) >> subX) + 1 + ((r * 4) >> subY) * stride
            step = pass == 0 ? 1 : stride
            along = pass == 0 ? stride : 1
            for _ in 0:3
                av1_lf_sample!(F, k, step, plane, limit, blimit, thresh, len == 6 ? 8 : len, bd, buf)
                k += along
            end
        end
    end
    kind == 0 && return nothing
    q0 = pointer(F, ((col * 4) >> subX) + 1 + ((row * 4) >> subY) * stride)
    av1_lf16!(pass, kind, q0, stride, lens, lims, blims, thrs, Int16(1 << sh), Int16(128 << sh), Int16(-(1 << (bd - 1))),
              Int16((1 << (bd - 1)) - 1))
end

"av1_lf_level without segmentation or delta_lf: from av1_lf_frame!'s table `lvls` (`li` the level's index)."
@inline function av1_lf_level_simple(d::AV1Decoder, lvls::Array{Int,3}, li::Int, row::Int, col::Int)
    d.FrameIsIntra && return @inbounds lvls[li+1, AV1_INTRA_FRAME+1, 1]
    @inbounds begin
        ref = Int(d.RefFrames[1, col+1, row+1])
        ref <= AV1_INTRA_FRAME && return lvls[li+1, AV1_INTRA_FRAME+1, 1]
        mode = Int(d.YModes[col+1, row+1])
        modeType = (mode >= AV1_NEARESTMV && mode != AV1_GLOBALMV && mode != AV1_GLOBAL_GLOBALMV) ? 1 : 0
        lvls[li+1, ref+1, modeType+1]
    end
end

"The sample filtering process (7.14.6) at linear index k of F, st the step across the edge."
@inline function av1_lf_sample!(F::Matrix{UInt16}, k::Int, st::Int, plane::Int, limit::Int, blimit::Int,
                                thresh::Int, filterSize::Int, bd::Int, buf::Vector{Int})
    @inbounds begin
        sh = bd - 8
        q0 = Int(F[k]); q1 = Int(F[k+st])
        p0 = Int(F[k-st]); p1 = Int(F[k-2st])
        threshBd = thresh << sh
        hevMask = abs(p1 - p0) > threshBd || abs(q1 - q0) > threshBd
        filterLen = filterSize == 4 ? 4 : plane != 0 ? 6 : filterSize == 8 ? 8 : 16
        limitBd = limit << sh
        blimitBd = blimit << sh
        mask = abs(p1 - p0) > limitBd || abs(q1 - q0) > limitBd || abs(p0 - q0) * 2 + abs(p1 - q1) ÷ 2 > blimitBd
        q2 = q3 = p2 = p3 = 0
        if filterLen >= 6
            q2 = Int(F[k+2st]); p2 = Int(F[k-3st])
            mask = mask || abs(p2 - p1) > limitBd || abs(q2 - q1) > limitBd
        end
        if filterLen >= 8
            q3 = Int(F[k+3st]); p3 = Int(F[k-4st])
            mask = mask || abs(p3 - p2) > limitBd || abs(q3 - q2) > limitBd
        end
        mask && return nothing
        one = 1 << sh
        flat = false
        if filterSize >= 8
            flat = !(abs(p1 - p0) > one || abs(q1 - q0) > one || abs(p2 - p0) > one || abs(q2 - q0) > one)
            if filterLen >= 8
                flat = flat && !(abs(p3 - p0) > one || abs(q3 - q0) > one)
            end
        end
        if filterSize == 4 || !flat
            # narrow filter (7.14.6.3)
            lo = -(1 << (bd - 1)); hi = (1 << (bd - 1)) - 1
            off = 128 << sh
            ps1 = p1 - off; ps0 = p0 - off; qs0 = q0 - off; qs1 = q1 - off
            filter = hevMask ? clamp(ps1 - qs1, lo, hi) : 0
            filter = clamp(filter + 3 * (qs0 - ps0), lo, hi)
            filter1 = clamp(filter + 4, lo, hi) >> 3
            filter2 = clamp(filter + 3, lo, hi) >> 3
            F[k] = clamp(qs0 - filter1, lo, hi) + off
            F[k-st] = clamp(ps0 + filter2, lo, hi) + off
            if !hevMask
                f = (filter1 + 1) >> 1
                F[k+st] = clamp(qs1 - f, lo, hi) + off
                F[k-2st] = clamp(ps1 + f, lo, hi) + off
            end
            return nothing
        end
        flat2 = false
        if filterSize >= 16
            q4 = Int(F[k+4st]); q5 = Int(F[k+5st]); q6 = Int(F[k+6st])
            p4 = Int(F[k-5st]); p5 = Int(F[k-6st]); p6 = Int(F[k-7st])
            flat2 = !(abs(p6 - p0) > one || abs(q6 - q0) > one || abs(p5 - p0) > one || abs(q5 - q0) > one ||
                      abs(p4 - p0) > one || abs(q4 - q0) > one)
        end
        log2Size = (filterSize == 8 || !flat2) ? 3 : 4
        # wide filter (7.14.6.4)
        n = log2Size == 4 ? 6 : plane == 0 ? 3 : 2
        n2 = (log2Size == 3 && plane == 0) ? 0 : 1
        for p in -(n + 1):n
            buf[p+9] = Int(F[k+p*st])
        end
        rnd = 1 << (log2Size - 1)
        for i in -n:(n - 1)
            t = 0
            for j in -n:n
                p = clamp(i + j, -(n + 1), n)
                t += buf[p+9] * (abs(j) <= n2 ? 2 : 1)
            end
            buf[i+25] = (t + rnd) >> log2Size
        end
        for i in -n:(n - 1)
            F[k+i*st] = buf[i+25]
        end
    end
    nothing
end

# --- CDEF (7.15) -----------------------------------------------------------------------------------------------------

"The CDEF process: returns CdefFrame (d.CurrFrame itself when no block is filtered)."
function av1_cdef_frame(d::AV1Decoder)
    s = d.seq
    any_str = false
    for i in 1:(1 << d.cdef_bits)
        (d.cdef_y_pri_strength[i] | d.cdef_y_sec_strength[i] | d.cdef_uv_pri_strength[i] | d.cdef_uv_sec_strength[i]) != 0 &&
            (any_str = true)
    end
    any_str || return d.CurrFrame
    any(!=(-1), d.cdef_idx) || return d.CurrFrame
    src = d.CurrFrame
    # (dst from the pool, its samples undefined: every 8x8 block is either filtered, which writes all of it, or copied;
    # the samples past the last block, in the planes' margins, are never read)
    dst = [av1_pool_plane(d, size(m)...) for m in src]
    bd = s.BitDepth
    coeffShift = bd - 8
    cost = zeros(Int, 8)
    partial = zeros(Int, 15, 8)
    np = s.NumPlanes
    for r in 0:2:(d.MiRows - 1), c in 0:2:(d.MiCols - 1)
        idx = Int(d.cdef_idx[(c & ~15)+1, (r & ~15)+1])
        sk = d.Skips
        if idx == -1 || (sk[c+1, r+1] && sk[c+1, r+2] && sk[c+2, r+1] && sk[c+2, r+2])
            for p in 1:np
                av1_cdef_copy_block!(d, src[p], dst[p], p - 1, r, c)
            end
            continue
        end
        yDir, var = av1_cdef_direction(src[1], r, c, bd, cost, partial)
        priStr = d.cdef_y_pri_strength[idx+1] << coeffShift
        secStr = d.cdef_y_sec_strength[idx+1] << coeffShift
        dir = priStr == 0 ? 0 : yDir
        varStr = (var >> 6) != 0 ? min(av1_floorlog2(var >> 6), 12) : 0
        priStr = var != 0 ? (priStr * (4 + varStr) + 8) >> 4 : 0
        damping = d.cdef_damping + coeffShift
        if priStr == 0 && secStr == 0
            av1_cdef_copy_block!(d, src[1], dst[1], 0, r, c)
        else
            av1_cdef_filter!(d, src[1], dst[1], 0, r, c, priStr, secStr, damping, dir, coeffShift)
        end
        np == 1 && continue
        priStr = d.cdef_uv_pri_strength[idx+1] << coeffShift
        secStr = d.cdef_uv_sec_strength[idx+1] << coeffShift
        dir = priStr == 0 ? 0 : Int(AV1_Cdef_Uv_Dir[yDir+1, s.subsampling_y+1, s.subsampling_x+1])
        damping = d.cdef_damping + coeffShift - 1
        for p in 2:3
            if priStr == 0 && secStr == 0
                av1_cdef_copy_block!(d, src[p], dst[p], p - 1, r, c)
            else
                av1_cdef_filter!(d, src[p], dst[p], p - 1, r, c, priStr, secStr, damping, dir, coeffShift)
            end
        end
    end
    dst
end

"Copy av1_cdef_filter!'s block (the plane's part of the 8x8 block at (r, c)) from src to dst unfiltered."
function av1_cdef_copy_block!(d::AV1Decoder, src::Matrix{UInt16}, dst::Matrix{UInt16}, plane::Int, r::Int, c::Int)
    subX = plane > 0 ? d.seq.subsampling_x : 0
    subY = plane > 0 ? d.seq.subsampling_y : 0
    x0 = (c * 4) >> subX
    y0 = (r * 4) >> subY
    w = 8 >> subX
    @inbounds for i in 0:((8 >> subY) - 1)
        y = y0 + i + 1
        @simd for j in 1:w
            dst[x0+j, y] = src[x0+j, y]
        end
    end
    nothing
end

"The CDEF direction process (7.15.2): (yDir, var)."
function av1_cdef_direction(F::Matrix{UInt16}, r::Int, c::Int, bd::Int, cost::Vector{Int}, partial::Matrix{Int})
    fill!(cost, 0)
    fill!(partial, 0)   # [j+1, i+1]
    x0 = c << 2
    y0 = r << 2
    sh = bd - 8
    @inbounds for i in 0:7, j in 0:7
        x = (Int(F[x0+j+1, y0+i+1]) >> sh) - 128
        partial[i+j+1, 1] += x
        partial[i+(j>>1)+1, 2] += x
        partial[i+1, 3] += x
        partial[3+i-(j>>1)+1, 4] += x
        partial[7+i-j+1, 5] += x
        partial[3-(i>>1)+j+1, 6] += x
        partial[j+1, 7] += x
        partial[(i>>1)+j+1, 8] += x
    end
    dt = AV1_Div_Table
    @inbounds begin
        for i in 0:7
            cost[3] += partial[i+1, 3]^2
            cost[7] += partial[i+1, 7]^2
        end
        cost[3] *= dt[9]
        cost[7] *= dt[9]
        for i in 0:6
            cost[1] += (partial[i+1, 1]^2 + partial[15-i, 1]^2) * dt[i+2]
            cost[5] += (partial[i+1, 5]^2 + partial[15-i, 5]^2) * dt[i+2]
        end
        cost[1] += partial[8, 1]^2 * dt[9]
        cost[5] += partial[8, 5]^2 * dt[9]
        for i in 1:2:7
            for j in 0:4
                cost[i+1] += partial[3+j+1, i+1]^2
            end
            cost[i+1] *= dt[9]
            for j in 0:2
                cost[i+1] += (partial[j+1, i+1]^2 + partial[10-j+1, i+1]^2) * dt[2j+3]
            end
        end
    end
    bestCost = 0
    yDir = 0
    for i in 0:7
        if cost[i+1] > bestCost
            bestCost = cost[i+1]
            yDir = i
        end
    end
    var = (bestCost - cost[((yDir + 4) & 7)+1]) >> 10
    yDir, var
end

@inline function av1_cdef_constrain(diff::Int, threshold::Int, dampingAdj::Int)
    threshold == 0 && return 0
    ad = abs(diff)
    v = clamp(threshold - (ad >> dampingAdj), 0, ad)
    diff < 0 ? -v : v
end

"The CDEF filter process (7.15.3) of one plane of the 8x8 block at (r, c), reading src and writing dst."
function av1_cdef_filter!(d::AV1Decoder, src::Matrix{UInt16}, dst::Matrix{UInt16}, plane::Int, r::Int, c::Int,
                          priStr::Int, secStr::Int, damping::Int, dir::Int, coeffShift::Int)
    (priStr == 0 && secStr == 0) && return nothing
    s = d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    x0 = (c * 4) >> subX
    y0 = (r * 4) >> subY
    w = 8 >> subX
    h = 8 >> subY
    W = (d.MiCols * 4) >> subX     # is_inside_filter_region: the whole frame of mode info
    H = (d.MiRows * 4) >> subY
    priAdj = priStr == 0 ? 0 : max(0, damping - av1_floorlog2(priStr))
    secAdj = secStr == 0 ? 0 : max(0, damping - av1_floorlog2(secStr))
    ti = ((priStr >> coeffShift) & 1) + 1
    D = AV1_Cdef_Directions
    dir2 = (dir + 2) & 7
    dir6 = (dir + 6) & 7
    # (the taps' offsets reach 2 samples: away from the frame's edges, no checks)
    if x0 >= 2 && y0 >= 2 && x0 + w + 2 <= W && y0 + h + 2 <= H
        @inbounds begin
            pt0 = Int(AV1_Cdef_Pri_Taps[1, ti]); pt1 = Int(AV1_Cdef_Pri_Taps[2, ti])
            st0 = Int(AV1_Cdef_Sec_Taps[1, ti]); st1 = Int(AV1_Cdef_Sec_Taps[2, ti])
            py0 = Int(D[1, 1, dir+1]); px0 = Int(D[2, 1, dir+1]); py1 = Int(D[1, 2, dir+1]); px1 = Int(D[2, 2, dir+1])
            ay0 = Int(D[1, 1, dir2+1]); ax0 = Int(D[2, 1, dir2+1]); ay1 = Int(D[1, 2, dir2+1]); ax1 = Int(D[2, 2, dir2+1])
            by0 = Int(D[1, 1, dir6+1]); bx0 = Int(D[2, 1, dir6+1]); by1 = Int(D[1, 2, dir6+1]); bx1 = Int(D[2, 2, dir6+1])
        end
        # (16 samples at a time in explicit SIMD, av1_simd.jl: two rows of 8, or four rows of 4)
        S = size(src, 1)
        o1 = px0 + py0 * S; o2 = px1 + py1 * S; o3 = ax0 + ay0 * S; o4 = bx0 + by0 * S; o5 = ax1 + ay1 * S; o6 = bx1 + by1 * S
        offs = (o1, -o1, o2, -o2, o3, -o3, o4, -o4, o5, -o5, o6, -o6)
        T = (Int16(priStr), Int16(priAdj), Int16(secStr), Int16(secAdj), Int16(pt0), Int16(pt1), Int16(st0), Int16(st1))
        GC.@preserve src dst begin
            ps = pointer(src); pd = pointer(dst)
            if w == 8
                for i in 0:2:(h - 1)
                    k = 2 * (x0 + (y0 + i) * S)
                    av1_cdef16x2!(ps + k, ps + k + 2S, pd + k, pd + k + 2S, offs, T)
                end
            else
                for i in 0:4:(h - 1)
                    k = 2 * (x0 + (y0 + i) * S)
                    av1_cdef16x4!(ps + k, ps + k + 2S, ps + k + 4S, ps + k + 6S, pd + k, pd + k + 2S, pd + k + 4S, pd + k + 6S, offs, T)
                end
            end
        end
        return nothing
    end
    @inbounds for i in 0:(h - 1), j in 0:(w - 1)
        x = Int(src[x0+j+1, y0+i+1])
        sum = 0
        mx = x
        mn = x
        for k in 0:1
            pt = Int(AV1_Cdef_Pri_Taps[k+1, ti])
            st = Int(AV1_Cdef_Sec_Taps[k+1, ti])
            for sign in (-1, 1)
                yy = y0 + i + sign * D[1, k+1, dir+1]
                xx = x0 + j + sign * D[2, k+1, dir+1]
                if 0 <= xx < W && 0 <= yy < H
                    p = Int(src[xx+1, yy+1])
                    sum += pt * av1_cdef_constrain(p - x, priStr, priAdj)
                    mx = max(p, mx); mn = min(p, mn)
                end
                for sd in (dir2, dir6)
                    yy = y0 + i + sign * D[1, k+1, sd+1]
                    xx = x0 + j + sign * D[2, k+1, sd+1]
                    if 0 <= xx < W && 0 <= yy < H
                        p = Int(src[xx+1, yy+1])
                        sum += st * av1_cdef_constrain(p - x, secStr, secAdj)
                        mx = max(p, mx); mn = min(p, mn)
                    end
                end
            end
        end
        dst[x0+j+1, y0+i+1] = clamp(x + ((8 + sum - (sum < 0)) >> 4), mn, mx)
    end
    nothing
end

# --- super-resolution upscaling (7.16) -------------------------------------------------------------------------------

function av1_superres_upscale(d::AV1Decoder, frame::Vector{Matrix{UInt16}})
    s = d.seq
    pmax = (1 << s.BitDepth) - 1
    out = Matrix{UInt16}[]
    for plane in 0:(s.NumPlanes - 1)
        subX = plane > 0 ? s.subsampling_x : 0
        subY = plane > 0 ? s.subsampling_y : 0
        F = frame[plane+1]
        downW = av1_round2(d.FrameWidth, subX)
        upW = av1_round2(d.UpscaledWidth, subX)
        planeH = av1_round2(d.FrameHeight, subY)
        stepX = ((downW << 14) + (upW ÷ 2)) ÷ upW
        err = upW * stepX - (downW << 14)
        initialSubpelX = (-((upW - downW) << 13) + upW ÷ 2) ÷ upW + (1 << 7) - err ÷ 2
        initialSubpelX &= (1 << 14) - 1
        maxX = (d.MiCols >> subX) * 4 - 1
        O = zeros(UInt16, upW, size(F, 2))
        @inbounds for y in 0:(planeH - 1)
            for x in 0:(upW - 1)
                srcX = -(1 << 14) + initialSubpelX + x * stepX
                srcXPx = srcX >> 14
                srcXSubpel = (srcX & ((1 << 14) - 1)) >> 8
                sum = 0
                for k in 0:7
                    sampleX = clamp(srcXPx + k - 3, 0, maxX)
                    sum += Int(F[sampleX+1, y+1]) * Int(AV1_Upscale_Filter[k+1, srcXSubpel+1])
                end
                O[x+1, y+1] = clamp((sum + 64) >> 7, 0, pmax)
            end
        end
        push!(out, O)
    end
    out
end

# --- loop restoration (7.17) -----------------------------------------------------------------------------------------

"""
Loop restoration of the CDEF output `cdef` (with the deblocked `curr` for the stripes' edges): in place, the stripes'
filters reading only their own rows of it (from the stripe buffer, or before writing them), unless the plane is the
deblocked plane itself (no CDEF), whose rows above a stripe the stripe needs as they were.
"""
function av1_lr_frame(d::AV1Decoder, curr::Vector{Matrix{UInt16}}, cdef::Vector{Matrix{UInt16}})
    s = d.seq
    lr = copy(cdef)
    for plane in 0:(s.NumPlanes - 1)
        d.FrameRestorationType[plane+1] == AV1_RESTORE_NONE && continue
        p = plane + 1
        curr[p] === cdef[p] && (lr[p] = copyto!(av1_pool_plane(d, size(cdef[p])...), cdef[p]))
        av1_lr_plane!(d, plane, curr[p], cdef[p], lr[p])
    end
    lr
end

function av1_lr_plane!(d::AV1Decoder, plane::Int, UC::Matrix{UInt16}, UD::Matrix{UInt16}, LR::Matrix{UInt16})
    s = d.seq
    subX = plane == 0 ? 0 : s.subsampling_x
    subY = plane == 0 ? 0 : s.subsampling_y
    bd = s.BitDepth
    p = plane + 1
    unitSize = d.LoopRestorationSize[p]
    planeW = av1_round2(d.UpscaledWidth, subX)
    planeH = av1_round2(d.FrameHeight, subY)
    unitRows = av1_count_units_in_frame(unitSize, planeH)
    unitCols = av1_count_units_in_frame(unitSize, planeW)
    PlaneEndX = planeW - 1
    PlaneEndY = planeH - 1
    PAD = 4
    maxStripeH = 64 >> subY
    # the stripe's source samples (get_source_sample), columns -PAD..PlaneEndX+PAD, rows ys-PAD..ye+PAD
    # (the buffers kept for the plane's next frames)
    while length(d.lr_bufs) < p
        push!(d.lr_bufs, zeros(Int16, 0, 0)); push!(d.lr_scratch, nothing)
    end
    size(d.lr_bufs[p]) == (planeW + 2PAD, maxStripeH + 2PAD) || (d.lr_bufs[p] = zeros(Int16, planeW + 2PAD, maxStripeH + 2PAD))
    buf = d.lr_bufs[p]
    sc = d.lr_scratch[p]
    scratch = (sc isa AV1LrScratch && size(sc.A) == (2 * unitSize + 8, maxStripeH + 8)) ? sc : av1_lr_scratch(unitSize, maxStripeH)
    d.lr_scratch[p] = scratch
    stripeNum = 0
    while true
        StripeStartY = (-8 + stripeNum * 64) >> subY
        StripeEndY = StripeStartY + (64 >> subY) - 1
        ys = max(0, StripeStartY)
        ys > PlaneEndY && break
        ye = min(PlaneEndY, StripeEndY)
        # fill the source buffer
        @inbounds for by in (ys - PAD):(ye + PAD)
            yy = clamp(by, 0, PlaneEndY)
            if yy < StripeStartY
                yy = max(StripeStartY - 2, yy); S = UC
            elseif yy > StripeEndY
                yy = min(StripeEndY + 2, yy); S = UC
            else
                S = UD
            end
            row = by - ys + PAD + 1
            for bx in -PAD:-1
                buf[bx+PAD+1, row] = S[1, yy+1] % Int16
            end
            @simd for bx in 0:PlaneEndX
                buf[bx+PAD+1, row] = S[bx+1, yy+1] % Int16
            end
            for bx in (PlaneEndX + 1):(PlaneEndX + PAD)
                buf[bx+PAD+1, row] = S[PlaneEndX+1, yy+1] % Int16
            end
        end
        lumaY = max(0, stripeNum * 64 - 8)
        unitRow = min(unitRows - 1, ((lumaY + 8) >> subY) ÷ unitSize)
        for unitCol in 0:(unitCols - 1)
            xs = unitCol * unitSize
            xe = unitCol == unitCols - 1 ? PlaneEndX : min(PlaneEndX, xs + unitSize - 1)
            xs > PlaneEndX && break
            rType = Int(d.LrType[p][unitCol+1, unitRow+1])
            if rType == AV1_RESTORE_WIENER
                av1_lr_wiener!(d, p, unitRow, unitCol, buf, PAD, ys, xs, xe - xs + 1, ye - ys + 1, LR, UD, bd, scratch)
            elseif rType == AV1_RESTORE_SGRPROJ
                av1_lr_sgr!(d, p, unitRow, unitCol, buf, PAD, ys, xs, xe - xs + 1, ye - ys + 1, LR, UD, bd, scratch)
            end
        end
        stripeNum += 1
    end
    nothing
end

struct AV1LrScratch
    inter::Matrix{Int16} # Wiener intermediate [c+1, r+1]
    A::Matrix{Int}       # [j+2, i+2]
    B::Matrix{Int}
    flt0::Matrix{Int}
    flt1::Matrix{Int}
end
function av1_lr_scratch(unitSize::Int, stripeH::Int)
    W = 2 * unitSize + 8   # the last unit can be up to 1.5 units wide
    H = stripeH + 8
    AV1LrScratch(zeros(Int16, W, H), zeros(Int, W, H), zeros(Int, W, H), zeros(Int, W, H), zeros(Int, W, H))
end

function av1_lr_wiener!(d::AV1Decoder, p::Int, unitRow::Int, unitCol::Int, buf::Matrix{Int16}, PAD::Int, ys::Int,
                        xs::Int, w::Int, h::Int, LR::Matrix{UInt16}, UD::Matrix{UInt16}, bd::Int, sc::AV1LrScratch)
    co = d.LrWiener[p]
    vf = ntuple(Val(7)) do t
        i = t <= 4 ? t - 1 : 7 - t
        i == 3 ? 128 - 2 * (Int(co[1, 1, unitCol+1, unitRow+1]) + Int(co[2, 1, unitCol+1, unitRow+1]) + Int(co[3, 1, unitCol+1, unitRow+1])) :
                 Int(co[i+1, 1, unitCol+1, unitRow+1])
    end
    hf = ntuple(Val(7)) do t
        i = t <= 4 ? t - 1 : 7 - t
        i == 3 ? 128 - 2 * (Int(co[1, 2, unitCol+1, unitRow+1]) + Int(co[2, 2, unitCol+1, unitRow+1]) + Int(co[3, 2, unitCol+1, unitRow+1])) :
                 Int(co[i+1, 2, unitCol+1, unitRow+1])
    end
    r0 = bd == 12 ? 5 : 3
    r1 = bd == 12 ? 9 : 11
    offset = 1 << (bd + 7 - r0 - 1)
    limit = (1 << (bd + 1 + 7 - r0)) - 1
    pmax = (1 << bd) - 1
    inter = sc.inter
    # (the samples, the intermediate (at most 2^(bd + 1 + 7 - r0) in magnitude: 2^15 at 12 bits) and the taps in 16
    # bits, the sums in 32: 16 or 8 outputs at a time in explicit SIMD (av1_simd.jl), the rest of a row scalar)
    h1, h2, h3, h4, h5, h6, h7 = Int32.(hf)
    v1, v2, v3, v4, v5, v6, v7 = Int32.(vf)
    rh = Int32(1 << (r0 - 1)); lo = Int32(-offset); hi = Int32(limit - offset)
    rv = Int32(1 << (r1 - 1)); pm = Int32(pmax)
    hc = (av1_pack16(h1, h2), av1_pack16(h3, h4), av1_pack16(h5, h6), av1_pack16(h7, 0))
    vc = (av1_pack16(v1, v2), av1_pack16(v3, v4), av1_pack16(v5, v6), av1_pack16(v7, 0))
    S = size(buf, 1)
    SI = size(inter, 1)
    SL = size(LR, 1)
    nb = length(buf)
    w8 = w & ~7
    GC.@preserve buf inter LR begin
        pb = pointer(buf); pin = pointer(inter); pl = pointer(LR)
        @inbounds for r in 0:(h + 5)
            brow = r - 3 + PAD + 1        # buffer row of y + r - 3 (relative to ys)
            bx = xs - 3 + PAD
            c = 1
            while c + 15 <= w
                av1_wiener_h16!(pb + 2 * (bx + c - 1 + (brow - 1) * S), pin + 2 * (c - 1 + r * SI), rh, Int32(r0), lo, hi, hc[1], hc[2])
                c += 16
            end
            # (the 8-output kernel reads 19 samples from bx + c: within the buffer)
            while c <= w8 && bx + c + 18 + (brow - 1) * S <= nb
                av1_wiener_h8!(pb + 2 * (bx + c - 1 + (brow - 1) * S), pin + 2 * (c - 1 + r * SI), rh, Int32(r0), lo, hi, hc...)
                c += 8
            end
            for c in c:w
                s = h1 * Int32(buf[bx+c, brow]) + h2 * Int32(buf[bx+c+1, brow]) + h3 * Int32(buf[bx+c+2, brow]) +
                    h4 * Int32(buf[bx+c+3, brow]) + h5 * Int32(buf[bx+c+4, brow]) + h6 * Int32(buf[bx+c+5, brow]) +
                    h7 * Int32(buf[bx+c+6, brow])
                inter[c, r+1] = clamp((s + rh) >> r0, lo, hi) % Int16
            end
        end
        @inbounds for r in 0:(h - 1)
            c = 1
            while c + 15 <= w
                av1_wiener_v16!(pin + 2 * (c - 1 + r * SI), SI, pl + 2 * (xs + c - 1 + (ys + r) * SL), rv, Int32(r1), pm, vc...)
                c += 16
            end
            for c in c:8:w8
                av1_wiener_v8!(pin + 2 * (c - 1 + r * SI), SI, pl + 2 * (xs + c - 1 + (ys + r) * SL), rv, Int32(r1), pm, vc...)
            end
            for c in (w8 + 1):w
                s = v1 * Int32(inter[c, r+1]) + v2 * Int32(inter[c, r+2]) + v3 * Int32(inter[c, r+3]) + v4 * Int32(inter[c, r+4]) +
                    v5 * Int32(inter[c, r+5]) + v6 * Int32(inter[c, r+6]) + v7 * Int32(inter[c, r+7])
                LR[xs+c, ys+r+1] = clamp((s + rv) >> r1, Int32(0), pm) % UInt16
            end
        end
    end
    nothing
end

"The box filter process (7.17.3) into F (indexed [j+1, i+1]) for the region; false when r is 0."
function av1_lr_box!(F::Matrix{Int}, A::Matrix{Int}, B::Matrix{Int}, buf::Matrix{Int16}, PAD::Int, ys::Int, xs::Int,
                     w::Int, h::Int, set::Int, pass::Int, UD::Matrix{UInt16}, bd::Int)
    r = Int(AV1_Sgr_Params[pass*2+1, set+1])
    r == 0 && return false
    eps = Int(AV1_Sgr_Params[pass*2+2, set+1])
    n = (2r + 1) * (2r + 1)
    n2e = n * n * eps
    s = ((1 << 20) + n2e ÷ 2) ÷ n2e
    oneOverN = ((1 << 12) + n ÷ 2) ÷ n
    sh2 = 2 * (bd - 8)
    sh1 = bd - 8
    @inbounds for i in -1:h
        # pass 0 only reads rows i with (ys + i) odd (ys is even)
        (pass == 0 && iseven(i)) && continue
        by = i + PAD + 1
        for j in -1:w
            bx = xs + j + PAD + 1
            a = 0
            b = 0
            for dy in -r:r, dx in -r:r
                c = Int(buf[bx+dx, by+dy])
                a += c * c
                b += c
            end
            a = sh2 == 0 ? a : (a + (1 << (sh2 - 1))) >> sh2
            dd = sh1 == 0 ? b : (b + (1 << (sh1 - 1))) >> sh1
            pp = max(0, a * n - dd * dd)
            z = (pp * s + (1 << 19)) >> 20
            a2 = z >= 255 ? 256 : z == 0 ? 1 : ((z << 8) + (z ÷ 2)) ÷ (z + 1)
            b2 = ((1 << 8) - a2) * b * oneOverN
            A[j+2, i+2] = a2
            B[j+2, i+2] = (b2 + (1 << 11)) >> 12
        end
    end
    @inbounds for i in 0:(h - 1)
        shift = (pass == 0 && isodd(i)) ? 4 : 5
        rs = 8 + shift - 4
        for j in 0:(w - 1)
            a = 0
            b = 0
            if pass == 0
                if isodd(i)
                    # rows i-1 and i+1 are even: weight 0; row i odd
                    # (i + dy) & 1 with dy = 0 -> odd
                    a = 6 * A[j+2, i+2] + 5 * (A[j+1, i+2] + A[j+3, i+2])
                    b = 6 * B[j+2, i+2] + 5 * (B[j+1, i+2] + B[j+3, i+2])
                else
                    a = 6 * (A[j+2, i+1] + A[j+2, i+3]) + 5 * (A[j+1, i+1] + A[j+3, i+1] + A[j+1, i+3] + A[j+3, i+3])
                    b = 6 * (B[j+2, i+1] + B[j+2, i+3]) + 5 * (B[j+1, i+1] + B[j+3, i+1] + B[j+1, i+3] + B[j+3, i+3])
                end
            else
                a = 4 * (A[j+2, i+2] + A[j+1, i+2] + A[j+3, i+2] + A[j+2, i+1] + A[j+2, i+3]) +
                    3 * (A[j+1, i+1] + A[j+3, i+1] + A[j+1, i+3] + A[j+3, i+3])
                b = 4 * (B[j+2, i+2] + B[j+1, i+2] + B[j+3, i+2] + B[j+2, i+1] + B[j+2, i+3]) +
                    3 * (B[j+1, i+1] + B[j+3, i+1] + B[j+1, i+3] + B[j+3, i+3])
            end
            v = a * Int(UD[xs+j+1, ys+i+1]) + b
            F[j+1, i+1] = (v + (1 << (rs - 1))) >> rs
        end
    end
    true
end

function av1_lr_sgr!(d::AV1Decoder, p::Int, unitRow::Int, unitCol::Int, buf::Matrix{Int16}, PAD::Int, ys::Int,
                     xs::Int, w::Int, h::Int, LR::Matrix{UInt16}, UD::Matrix{UInt16}, bd::Int, sc::AV1LrScratch)
    set = Int(d.LrSgrSet[p][unitCol+1, unitRow+1])
    has0 = av1_lr_box!(sc.flt0, sc.A, sc.B, buf, PAD, ys, xs, w, h, set, 0, UD, bd)
    has1 = av1_lr_box!(sc.flt1, sc.A, sc.B, buf, PAD, ys, xs, w, h, set, 1, UD, bd)
    w0 = Int(d.LrSgrXqd[p][1, unitCol+1, unitRow+1])
    w1 = Int(d.LrSgrXqd[p][2, unitCol+1, unitRow+1])
    w2 = (1 << 7) - w0 - w1
    pmax = (1 << bd) - 1
    flt0 = sc.flt0
    flt1 = sc.flt1
    @inbounds for i in 0:(h - 1), j in 0:(w - 1)
        u = Int(UD[xs+j+1, ys+i+1]) << 4
        v = w1 * u
        v += has0 ? w0 * flt0[j+1, i+1] : w0 * u
        v += has1 ? w2 * flt1[j+1, i+1] : w2 * u
        sv = (v + (1 << 10)) >> 11
        LR[xs+j+1, ys+i+1] = clamp(sv, 0, pmax)
    end
    nothing
end
