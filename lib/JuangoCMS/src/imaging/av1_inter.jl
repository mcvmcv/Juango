# AV1 inter frames (the AV1 specification's sections 5.9 and 5.11 for inter frames, 7.8-7.11.3, 7.19-7.21): reference
# frames and their saved state, the inter frame header, the inter block syntax, motion vector prediction, motion field
# estimation, and inter prediction (scaled sub-sample interpolation, global and local warps, overlapped block motion
# compensation, compound averaging, distance weights, wedge and difference masks, and inter-intra).
#
# Arrays follow the decoder's conventions: per-4x4 arrays [col+1, row+1], planes and predictions [x+1, y+1].

const AV1_NONE = -1
const AV1_INTRA_FRAME = 0
const AV1_LAST_FRAME = 1
const AV1_LAST2_FRAME = 2
const AV1_LAST3_FRAME = 3
const AV1_GOLDEN_FRAME = 4
const AV1_BWDREF_FRAME = 5
const AV1_ALTREF2_FRAME = 6
const AV1_ALTREF_FRAME = 7
const AV1_NOT_WRITTEN = Int8(-2)   # RefFrames[0] of a position not yet decoded in this frame

const AV1_NEARESTMV = 14
const AV1_NEARMV = 15
const AV1_GLOBALMV = 16
const AV1_NEWMV = 17
const AV1_NEAREST_NEARESTMV = 18
const AV1_NEAR_NEARMV = 19
const AV1_NEAREST_NEWMV = 20
const AV1_NEW_NEARESTMV = 21
const AV1_NEAR_NEWMV = 22
const AV1_NEW_NEARMV = 23
const AV1_GLOBAL_GLOBALMV = 24
const AV1_NEW_NEWMV = 25

const AV1_COMPOUND_WEDGE = 0
const AV1_COMPOUND_DIFFWTD = 1
const AV1_COMPOUND_AVERAGE = 2
const AV1_COMPOUND_INTRA = 3
const AV1_COMPOUND_DISTANCE = 4

const AV1_SIMPLE = 0
const AV1_OBMC = 1
const AV1_LOCALWARP = 2

const AV1_EIGHTTAP = 0
const AV1_EIGHTTAP_SMOOTH = 1
const AV1_EIGHTTAP_SHARP = 2
const AV1_BILINEAR = 3
const AV1_SWITCHABLE = 4

const AV1_IDENTITY = 0
const AV1_TRANSLATION = 1
const AV1_ROTZOOM = 2
const AV1_AFFINE = 3

const AV1_BLOCK_32X32 = 9

"A reference frame slot: the saved state of the reference frame update process (7.20)."
Base.@kwdef mutable struct AV1RefSlot
    valid::Bool = true
    frame_id::Int = 0
    upscaled_width::Int = 0
    frame_width::Int = 0
    frame_height::Int = 0
    render_width::Int = 0
    render_height::Int = 0
    mi_cols::Int = 0
    mi_rows::Int = 0
    frame_type::Int = 0
    showable::Bool = false
    order_hint::Int = 0
    saved_order_hints::Vector{Int} = zeros(Int, 8)          # [refFrame+1]
    planes::Vector{Matrix{UInt16}} = Matrix{UInt16}[]       # [x+1, y+1]
    saved_ref_frames::Matrix{Int8} = zeros(Int8, 0, 0)      # MfRefFrames [col+1, row+1]
    saved_mvs::Array{Int16,3} = zeros(Int16, 0, 0, 0)       # MfMvs [comp+1, col+1, row+1]
    gm_params::Matrix{Int} = av1_default_gm_params()
    segment_ids::Matrix{UInt8} = zeros(UInt8, 0, 0)
    cdfs::Any = nothing
    grain::AV1FilmGrainParams = AV1FilmGrainParams()
    lf_ref_deltas::Vector{Int} = [1, 0, 0, 0, -1, 0, -1, -1]
    lf_mode_deltas::Vector{Int} = [0, 0]
    feature_enabled::Matrix{Bool} = zeros(Bool, 8, 8)
    feature_data::Matrix{Int} = zeros(Int, 8, 8)
    bit_depth::Int = 8
    subsampling_x::Int = 1
    subsampling_y::Int = 1
end

function av1_ref_slot(d::AV1Decoder, idx::Integer)
    slot = d.refs[idx+1]
    slot === nothing && av1_error("a frame refers to an empty reference slot")
    slot::AV1RefSlot
end

# --- the inter frame header ------------------------------------------------------------------------------------------

function av1_get_relative_dist(d::AV1Decoder, a::Int, b::Int)
    s = d.seq
    s.enable_order_hint || return 0
    diff = a - b
    m = 1 << (s.OrderHintBits - 1)
    (diff & (m - 1)) - (diff & m)
end

av1_ref_order_hint(d::AV1Decoder, i::Int) = (slot = d.refs[i+1]; slot === nothing ? 0 : (slot::AV1RefSlot).order_hint)

"The set frame refs process (7.8)."
function av1_set_frame_refs!(d::AV1Decoder, last_frame_idx::Int, gold_frame_idx::Int)
    fill!(d.ref_frame_idx, -1)
    d.ref_frame_idx[AV1_LAST_FRAME] = last_frame_idx
    d.ref_frame_idx[AV1_GOLDEN_FRAME] = gold_frame_idx
    usedFrame = falses(8)
    usedFrame[last_frame_idx+1] = true
    usedFrame[gold_frame_idx+1] = true
    curFrameHint = 1 << (d.seq.OrderHintBits - 1)
    shifted = [curFrameHint + av1_get_relative_dist(d, av1_ref_order_hint(d, i), d.OrderHint) for i in 0:7]
    # ALTREF: the latest backward reference
    ref = -1; latest = 0
    for i in 0:7
        hint = shifted[i+1]
        if !usedFrame[i+1] && hint >= curFrameHint && (ref < 0 || hint >= latest)
            ref = i; latest = hint
        end
    end
    if ref >= 0
        d.ref_frame_idx[AV1_ALTREF_FRAME] = ref
        usedFrame[ref+1] = true
    end
    # BWDREF and ALTREF2: the earliest backward references
    for refFrame in (AV1_BWDREF_FRAME, AV1_ALTREF2_FRAME)
        ref = -1; earliest = 0
        for i in 0:7
            hint = shifted[i+1]
            if !usedFrame[i+1] && hint >= curFrameHint && (ref < 0 || hint < earliest)
                ref = i; earliest = hint
            end
        end
        if ref >= 0
            d.ref_frame_idx[refFrame] = ref
            usedFrame[ref+1] = true
        end
    end
    # the rest: forward references in anti-chronological order
    for refFrame in (AV1_LAST2_FRAME, AV1_LAST3_FRAME, AV1_BWDREF_FRAME, AV1_ALTREF2_FRAME, AV1_ALTREF_FRAME)
        if d.ref_frame_idx[refFrame] < 0
            ref = -1; latest = 0
            for i in 0:7
                hint = shifted[i+1]
                if !usedFrame[i+1] && hint < curFrameHint && (ref < 0 || hint >= latest)
                    ref = i; latest = hint
                end
            end
            if ref >= 0
                d.ref_frame_idx[refFrame] = ref
                usedFrame[ref+1] = true
            end
        end
    end
    ref = -1; earliest = 0
    for i in 0:7
        hint = shifted[i+1]
        if ref < 0 || hint < earliest
            ref = i; earliest = hint
        end
    end
    for i in 1:7
        d.ref_frame_idx[i] < 0 && (d.ref_frame_idx[i] = ref)
    end
    nothing
end

function av1_frame_size_with_refs!(d::AV1Decoder)
    found = false
    for i in 1:7
        if av1_f(d, 1) == 1
            slot = av1_ref_slot(d, d.ref_frame_idx[i])
            d.UpscaledWidth = slot.upscaled_width
            d.FrameWidth = d.UpscaledWidth
            d.FrameHeight = slot.frame_height
            d.RenderWidth = slot.render_width
            d.RenderHeight = slot.render_height
            found = true
            break
        end
    end
    if !found
        av1_frame_size!(d)
    else
        av1_superres_params!(d)
        d.MiCols = 2 * ((d.FrameWidth + 7) >> 3)
        d.MiRows = 2 * ((d.FrameHeight + 7) >> 3)
    end
    nothing
end

function av1_skip_mode_params!(d::AV1Decoder)
    skipModeAllowed = false
    if !(d.FrameIsIntra || !d.reference_select || !d.seq.enable_order_hint)
        forwardIdx = -1; backwardIdx = -1
        forwardHint = 0; backwardHint = 0
        for i in 0:6
            refHint = av1_ref_order_hint(d, d.ref_frame_idx[i+1])
            if av1_get_relative_dist(d, refHint, d.OrderHint) < 0
                if forwardIdx < 0 || av1_get_relative_dist(d, refHint, forwardHint) > 0
                    forwardIdx = i; forwardHint = refHint
                end
            elseif av1_get_relative_dist(d, refHint, d.OrderHint) > 0
                if backwardIdx < 0 || av1_get_relative_dist(d, refHint, backwardHint) < 0
                    backwardIdx = i; backwardHint = refHint
                end
            end
        end
        if forwardIdx < 0
            skipModeAllowed = false
        elseif backwardIdx >= 0
            skipModeAllowed = true
            d.SkipModeFrame[1] = AV1_LAST_FRAME + min(forwardIdx, backwardIdx)
            d.SkipModeFrame[2] = AV1_LAST_FRAME + max(forwardIdx, backwardIdx)
        else
            secondForwardIdx = -1; secondForwardHint = 0
            for i in 0:6
                refHint = av1_ref_order_hint(d, d.ref_frame_idx[i+1])
                if av1_get_relative_dist(d, refHint, forwardHint) < 0
                    if secondForwardIdx < 0 || av1_get_relative_dist(d, refHint, secondForwardHint) > 0
                        secondForwardIdx = i; secondForwardHint = refHint
                    end
                end
            end
            if secondForwardIdx >= 0
                skipModeAllowed = true
                d.SkipModeFrame[1] = AV1_LAST_FRAME + min(forwardIdx, secondForwardIdx)
                d.SkipModeFrame[2] = AV1_LAST_FRAME + max(forwardIdx, secondForwardIdx)
            end
        end
    end
    d.skip_mode_present = skipModeAllowed ? av1_f(d, 1) == 1 : false
    nothing
end

function av1_global_motion_params!(d::AV1Decoder)
    fill!(d.GmType, AV1_IDENTITY)
    d.gm_params = av1_default_gm_params()
    d.FrameIsIntra && return nothing
    for ref in AV1_LAST_FRAME:AV1_ALTREF_FRAME
        typ = AV1_IDENTITY
        if av1_f(d, 1) == 1
            typ = av1_f(d, 1) == 1 ? AV1_ROTZOOM : (av1_f(d, 1) == 1 ? AV1_TRANSLATION : AV1_AFFINE)
        end
        d.GmType[ref+1] = typ
        if typ >= AV1_ROTZOOM
            av1_read_global_param!(d, typ, ref, 2)
            av1_read_global_param!(d, typ, ref, 3)
            if typ == AV1_AFFINE
                av1_read_global_param!(d, typ, ref, 4)
                av1_read_global_param!(d, typ, ref, 5)
            else
                d.gm_params[5, ref+1] = -d.gm_params[4, ref+1]
                d.gm_params[6, ref+1] = d.gm_params[3, ref+1]
            end
        end
        if typ >= AV1_TRANSLATION
            av1_read_global_param!(d, typ, ref, 0)
            av1_read_global_param!(d, typ, ref, 1)
        end
    end
    nothing
end

function av1_read_global_param!(d::AV1Decoder, typ::Int, ref::Int, idx::Int)
    absBits = 12   # GM_ABS_ALPHA_BITS
    precBits = 15  # GM_ALPHA_PREC_BITS
    if idx < 2
        if typ == AV1_TRANSLATION
            absBits = 9 - !d.allow_high_precision_mv
            precBits = 3 - !d.allow_high_precision_mv
        else
            absBits = 12
            precBits = 6
        end
    end
    precDiff = 16 - precBits
    round = (idx % 3) == 2 ? (1 << 16) : 0
    sub = (idx % 3) == 2 ? (1 << precBits) : 0
    mx = 1 << absBits
    r = (d.PrevGmParams[idx+1, ref+1] >> precDiff) - sub
    d.gm_params[idx+1, ref+1] = (av1_header_signed_subexp_with_ref(d, -mx, mx + 1, r) << precDiff) + round
    nothing
end

function av1_header_signed_subexp_with_ref(d::AV1Decoder, low::Int, high::Int, r::Int)
    mx = high - low
    r -= low
    # decode_unsigned_subexp_with_ref( mx, r )
    v = av1_header_subexp(d, mx)
    x = (r << 1) <= mx ? av1_inverse_recenter(r, v) : mx - 1 - av1_inverse_recenter(mx - 1 - r, v)
    x + low
end

function av1_header_subexp(d::AV1Decoder, numSyms::Int)
    i = 0; mk = 0; k = 3
    while true
        b2 = i > 0 ? k + i - 1 : k
        a = 1 << b2
        if numSyms <= mk + 3a
            return av1_ns(d, numSyms - mk) + mk
        elseif av1_f(d, 1) == 1
            i += 1
            mk += a
        else
            return av1_f(d, b2) + mk
        end
    end
end

# --- motion field estimation (7.9) -----------------------------------------------------------------------------------

function av1_motion_field_estimation!(d::AV1Decoder)
    w8 = d.MiCols >> 1
    h8 = d.MiRows >> 1
    d.MotionFieldMvs = av1_refill(d.MotionFieldMvs, Int16, -32768, 2, 7, w8, h8)
    lastIdx = d.ref_frame_idx[1]
    curGoldOrderHint = d.OrderHints[AV1_GOLDEN_FRAME+1]
    lastAltOrderHint = av1_ref_slot(d, lastIdx).saved_order_hints[AV1_ALTREF_FRAME+1]
    lastAltOrderHint != curGoldOrderHint && av1_mf_project!(d, AV1_LAST_FRAME, -1)
    refStamp = 3 - 2   # MFMV_STACK_SIZE - 2
    if av1_get_relative_dist(d, d.OrderHints[AV1_BWDREF_FRAME+1], d.OrderHint) > 0
        av1_mf_project!(d, AV1_BWDREF_FRAME, 1) && (refStamp -= 1)
    end
    if av1_get_relative_dist(d, d.OrderHints[AV1_ALTREF2_FRAME+1], d.OrderHint) > 0
        av1_mf_project!(d, AV1_ALTREF2_FRAME, 1) && (refStamp -= 1)
    end
    if av1_get_relative_dist(d, d.OrderHints[AV1_ALTREF_FRAME+1], d.OrderHint) > 0 && refStamp >= 0
        av1_mf_project!(d, AV1_ALTREF_FRAME, 1) && (refStamp -= 1)
    end
    refStamp >= 0 && av1_mf_project!(d, AV1_LAST2_FRAME, -1)
    nothing
end

@inline function av1_mv_projection(mv::Int, numerator::Int, denominator::Int)
    clippedDenominator = min(31, denominator)
    clippedNumerator = clamp(numerator, -31, 31)
    scaled = av1_round2signed(mv * clippedNumerator * Int(AV1_Div_Mult[clippedDenominator+1]), 14)
    clamp(scaled, -(1 << 14) + 1, (1 << 14) - 1)
end

@inline function av1_mf_project_pos(v8::Int, delta::Int, dstSign::Int, max8::Int, maxOff8::Int)
    base8 = (v8 >> 3) << 3
    offset8 = delta >= 0 ? delta >> 6 : -((-delta) >> 6)
    v8 += dstSign * offset8
    valid = !(v8 < 0 || v8 >= max8 || v8 < base8 - maxOff8 || v8 >= base8 + 8 + maxOff8)
    v8, valid
end

function av1_mf_project!(d::AV1Decoder, src::Int, dstSign::Int)
    srcIdx = d.ref_frame_idx[src]
    slot = av1_ref_slot(d, srcIdx)
    w8 = d.MiCols >> 1
    h8 = d.MiRows >> 1
    (slot.mi_rows != d.MiRows || slot.mi_cols != d.MiCols ||
     slot.frame_type == AV1_INTRA_ONLY_FRAME || slot.frame_type == AV1_KEY_FRAME) && return false
    refToCur = av1_get_relative_dist(d, d.OrderHints[src+1], d.OrderHint)
    refToDst = [av1_get_relative_dist(d, d.OrderHint, d.OrderHints[dst+1]) for dst in 1:7]
    MF = d.MotionFieldMvs
    for y8 in 0:(h8 - 1), x8 in 0:(w8 - 1)
        row = 2y8 + 1
        col = 2x8 + 1
        srcRef = Int(slot.saved_ref_frames[col+1, row+1])
        srcRef > AV1_INTRA_FRAME || continue
        refOffset = av1_get_relative_dist(d, d.OrderHints[src+1], slot.saved_order_hints[srcRef+1])
        (abs(refToCur) <= 31 && abs(refOffset) <= 31 && refOffset > 0) || continue
        mv0 = Int(slot.saved_mvs[1, col+1, row+1])
        mv1 = Int(slot.saved_mvs[2, col+1, row+1])
        p0 = av1_mv_projection(mv0, refToCur * dstSign, refOffset)
        p1 = av1_mv_projection(mv1, refToCur * dstSign, refOffset)
        PosY8, vy = av1_mf_project_pos(y8, p0, dstSign, h8, 0)
        PosX8, vx = av1_mf_project_pos(x8, p1, dstSign, w8, 8)
        (vy && vx) || continue
        for dst in 1:7
            MF[1, dst, PosX8+1, PosY8+1] = av1_mv_projection(mv0, refToDst[dst], refOffset)
            MF[2, dst, PosX8+1, PosY8+1] = av1_mv_projection(mv1, refToDst[dst], refOffset)
        end
    end
    true
end

# --- inter frame mode info (5.11.18-5.11.33) -------------------------------------------------------------------------

function av1_inter_frame_mode_info!(d::AV1Decoder)
    r, c = d.MiRow, d.MiCol
    d.use_intrabc = false
    d.LeftRefFrame[1] = d.AvailL ? Int(d.RefFrames[1, c, r+1]) : AV1_INTRA_FRAME
    d.AboveRefFrame[1] = d.AvailU ? Int(d.RefFrames[1, c+1, r]) : AV1_INTRA_FRAME
    d.LeftRefFrame[2] = d.AvailL ? Int(d.RefFrames[2, c, r+1]) : AV1_NONE
    d.AboveRefFrame[2] = d.AvailU ? Int(d.RefFrames[2, c+1, r]) : AV1_NONE
    d.LeftIntra = d.LeftRefFrame[1] <= AV1_INTRA_FRAME
    d.AboveIntra = d.AboveRefFrame[1] <= AV1_INTRA_FRAME
    d.LeftSingle = d.LeftRefFrame[2] <= AV1_INTRA_FRAME
    d.AboveSingle = d.AboveRefFrame[2] <= AV1_INTRA_FRAME
    d.skip = false
    av1_inter_segment_id!(d, true)
    av1_read_skip_mode!(d)
    if d.skip_mode
        d.skip = true
    elseif d.SegIdPreSkip && av1_seg_feature_active(d, 6)
        d.skip = true
    else
        ctx = 0
        d.AvailU && (ctx += d.Skips[c+1, r])
        d.AvailL && (ctx += d.Skips[c, r+1])
        d.skip = av1_sym(d, d.cdf.skip, 2, ctx + 1) == 1
    end
    d.SegIdPreSkip || av1_inter_segment_id!(d, false)
    d.Lossless = d.LosslessArray[d.segment_id+1]
    av1_read_cdef!(d)
    av1_read_delta_qindex!(d)
    av1_read_delta_lf!(d)
    d.ReadDeltas = false
    # read_is_inter()
    if d.skip_mode
        d.is_inter = true
    elseif av1_seg_feature_active(d, 5)
        d.is_inter = d.FeatureData[6, d.segment_id+1] != AV1_INTRA_FRAME
    elseif av1_seg_feature_active(d, 7)
        d.is_inter = true
    else
        ctx = if d.AvailU && d.AvailL
            (d.LeftIntra && d.AboveIntra) ? 3 : Int(d.LeftIntra || d.AboveIntra)
        elseif d.AvailU || d.AvailL
            2 * Int(d.AvailU ? d.AboveIntra : d.LeftIntra)
        else
            0
        end
        d.is_inter = av1_sym(d, d.cdf.is_inter, 2, ctx + 1) == 1
    end
    d.motion_mode = AV1_SIMPLE
    d.compound_type = AV1_COMPOUND_AVERAGE
    d.interintra = false
    d.comp_group_idx = 0
    d.compound_idx = 1
    d.use_filter_intra = false
    d.AngleDeltaY = 0
    d.AngleDeltaUV = 0
    if d.is_inter
        av1_inter_block_mode_info!(d)
    else
        # intra_block_mode_info()
        d.RefFrame[1] = AV1_INTRA_FRAME
        d.RefFrame[2] = AV1_NONE
        d.YMode = av1_sym(d, d.cdf.y_mode, 13, Int(AV1_Size_Group[d.MiSize+1]) + 1)
        av1_intra_modes_rest!(d)
    end
    nothing
end

function av1_inter_segment_id!(d::AV1Decoder, preSkip::Bool)
    if !d.segmentation_enabled
        d.segment_id = 0
        return nothing
    end
    # get_segment_id(): the smallest previous segment id under the block
    bw4 = av1_bw4(d.MiSize); bh4 = av1_bh4(d.MiSize)
    pred = 7
    for y in 0:(min(d.MiRows - d.MiRow, bh4) - 1), x in 0:(min(d.MiCols - d.MiCol, bw4) - 1)
        pred = min(pred, Int(d.PrevSegmentIds[d.MiCol+x+1, d.MiRow+y+1]))
    end
    if !d.segmentation_update_map
        d.segment_id = pred
        return nothing
    end
    if preSkip && !d.SegIdPreSkip
        d.segment_id = 0
        return nothing
    end
    if !preSkip && d.skip
        for i in 0:(bw4 - 1); d.AboveSegPredContext[d.MiCol+i+1] = 0; end
        for i in 0:(bh4 - 1); d.LeftSegPredContext[d.MiRow+i+1] = 0; end
        av1_read_segment_id!(d)
        return nothing
    end
    if d.segmentation_temporal_update
        ctx = Int(d.LeftSegPredContext[d.MiRow+1]) + Int(d.AboveSegPredContext[d.MiCol+1])
        p = av1_sym(d, d.cdf.segment_id_predicted, 2, ctx + 1)
        if p == 1
            d.segment_id = pred
        else
            av1_read_segment_id!(d)
        end
        for i in 0:(bw4 - 1); d.AboveSegPredContext[d.MiCol+i+1] = p; end
        for i in 0:(bh4 - 1); d.LeftSegPredContext[d.MiRow+i+1] = p; end
    else
        av1_read_segment_id!(d)
    end
    nothing
end

function av1_read_skip_mode!(d::AV1Decoder)
    if av1_seg_feature_active(d, 6) || av1_seg_feature_active(d, 5) || av1_seg_feature_active(d, 7) ||
       !d.skip_mode_present || av1_block_width(d.MiSize) < 8 || av1_block_height(d.MiSize) < 8
        d.skip_mode = false
    else
        ctx = 0
        d.AvailU && (ctx += d.SkipModes[d.MiCol+1, d.MiRow])
        d.AvailL && (ctx += d.SkipModes[d.MiCol, d.MiRow+1])
        d.skip_mode = av1_sym(d, d.cdf.skip_mode, 2, ctx + 1) == 1
    end
    nothing
end

@inline av1_has_nearmv(m::Int) = m == AV1_NEARMV || m == AV1_NEAR_NEARMV || m == AV1_NEAR_NEWMV || m == AV1_NEW_NEARMV
@inline av1_has_newmv(m::Int) = m == AV1_NEWMV || m == AV1_NEW_NEWMV || m == AV1_NEAR_NEWMV || m == AV1_NEW_NEARMV ||
                                m == AV1_NEAREST_NEWMV || m == AV1_NEW_NEARESTMV

function av1_inter_block_mode_info!(d::AV1Decoder)
    s = d.seq
    c = d.cdf
    d.PaletteSizeY = 0
    d.PaletteSizeUV = 0
    av1_read_ref_frames!(d)
    isCompound = d.RefFrame[2] > AV1_INTRA_FRAME
    av1_find_mv_stack!(d, isCompound)
    if d.skip_mode
        d.YMode = AV1_NEAREST_NEARESTMV
    elseif av1_seg_feature_active(d, 6) || av1_seg_feature_active(d, 7)
        d.YMode = AV1_GLOBALMV
    elseif isCompound
        ctx = Int(AV1_Compound_Mode_Ctx_Map[min(d.NewMvContext, 4)+1, (d.RefMvContext >> 1)+1])
        d.YMode = AV1_NEAREST_NEARESTMV + av1_sym(d, c.compound_mode, 8, ctx + 1)
    else
        if av1_sym(d, c.new_mv, 2, d.NewMvContext + 1) == 0
            d.YMode = AV1_NEWMV
        elseif av1_sym(d, c.zero_mv, 2, d.ZeroMvContext + 1) == 0
            d.YMode = AV1_GLOBALMV
        else
            d.YMode = av1_sym(d, c.ref_mv, 2, d.RefMvContext + 1) == 0 ? AV1_NEARESTMV : AV1_NEARMV
        end
    end
    d.RefMvIdx = 0
    if d.YMode == AV1_NEWMV || d.YMode == AV1_NEW_NEWMV
        for idx in 0:1
            if d.NumMvFound > idx + 1
                if av1_sym(d, c.drl_mode, 2, d.DrlCtxStack[idx+1] + 1) == 0
                    d.RefMvIdx = idx
                    break
                end
                d.RefMvIdx = idx + 1
            end
        end
    elseif av1_has_nearmv(d.YMode)
        d.RefMvIdx = 1
        for idx in 1:2
            if d.NumMvFound > idx + 1
                if av1_sym(d, c.drl_mode, 2, d.DrlCtxStack[idx+1] + 1) == 0
                    d.RefMvIdx = idx
                    break
                end
                d.RefMvIdx = idx + 1
            end
        end
    end
    av1_assign_mv!(d, isCompound)
    # read_interintra_mode()
    d.interintra = false
    if !d.skip_mode && s.enable_interintra_compound && !isCompound && AV1_BLOCK_8X8 <= d.MiSize <= AV1_BLOCK_32X32
        ctx = Int(AV1_Size_Group[d.MiSize+1]) - 1
        d.interintra = av1_sym(d, c.interintra, 2, ctx + 1) == 1
        if d.interintra
            d.interintra_mode = av1_sym(d, c.interintra_mode, 4, ctx + 1)
            d.RefFrame[2] = AV1_INTRA_FRAME
            d.AngleDeltaY = 0
            d.AngleDeltaUV = 0
            d.use_filter_intra = false
            d.wedge_interintra = av1_sym(d, c.wedge_interintra, 2, d.MiSize + 1) == 1
            if d.wedge_interintra
                d.wedge_index = av1_sym(d, c.wedge_index, 16, d.MiSize + 1)
                d.wedge_sign = 0
            end
        end
    end
    av1_read_motion_mode!(d, isCompound)
    # read_compound_type()
    d.comp_group_idx = 0
    d.compound_idx = 1
    if d.skip_mode
        d.compound_type = AV1_COMPOUND_AVERAGE
    elseif isCompound
        n = Int(AV1_Wedge_Bits[d.MiSize+1])
        if s.enable_masked_compound
            d.comp_group_idx = av1_sym(d, c.comp_group_idx, 2, av1_comp_group_idx_ctx(d) + 1)
        end
        if d.comp_group_idx == 0
            if s.enable_jnt_comp
                d.compound_idx = av1_sym(d, c.compound_idx, 2, av1_compound_idx_ctx(d) + 1)
                d.compound_type = d.compound_idx == 1 ? AV1_COMPOUND_AVERAGE : AV1_COMPOUND_DISTANCE
            else
                d.compound_type = AV1_COMPOUND_AVERAGE
            end
        else
            d.compound_type = n == 0 ? AV1_COMPOUND_DIFFWTD : av1_sym(d, c.compound_type, 2, d.MiSize + 1)
        end
        if d.compound_type == AV1_COMPOUND_WEDGE
            d.wedge_index = av1_sym(d, c.wedge_index, 16, d.MiSize + 1)
            d.wedge_sign = av1_read_literal(d, 1)
        elseif d.compound_type == AV1_COMPOUND_DIFFWTD
            d.mask_type = av1_read_literal(d, 1)
        end
    else
        d.compound_type = d.interintra ? (d.wedge_interintra ? AV1_COMPOUND_WEDGE : AV1_COMPOUND_INTRA) :
                          AV1_COMPOUND_AVERAGE
    end
    # the interpolation filters
    if d.interpolation_filter == AV1_SWITCHABLE
        for dir in 0:(s.enable_dual_filter ? 1 : 0)
            if av1_needs_interp_filter(d)
                d.interp_filter[dir+1] = av1_sym(d, c.interp_filter, 3, av1_interp_filter_ctx(d, dir) + 1)
            else
                d.interp_filter[dir+1] = AV1_EIGHTTAP
            end
        end
        s.enable_dual_filter || (d.interp_filter[2] = d.interp_filter[1])
    else
        d.interp_filter[1] = d.interp_filter[2] = d.interpolation_filter
    end
    nothing
end

function av1_needs_interp_filter(d::AV1Decoder)
    large = min(av1_block_width(d.MiSize), av1_block_height(d.MiSize)) >= 8
    if d.skip_mode || d.motion_mode == AV1_LOCALWARP
        return false
    elseif large && d.YMode == AV1_GLOBALMV
        return d.GmType[d.RefFrame[1]+1] == AV1_TRANSLATION
    elseif large && d.YMode == AV1_GLOBAL_GLOBALMV
        return d.GmType[d.RefFrame[1]+1] == AV1_TRANSLATION || d.GmType[d.RefFrame[2]+1] == AV1_TRANSLATION
    end
    true
end

function av1_interp_filter_ctx(d::AV1Decoder, dir::Int)
    r, c = d.MiRow, d.MiCol
    ctx = ((dir & 1) * 2 + (d.RefFrame[2] > AV1_INTRA_FRAME)) * 4
    leftType = 3
    aboveType = 3
    if d.AvailL
        if d.RefFrames[1, c, r+1] == d.RefFrame[1] || d.RefFrames[2, c, r+1] == d.RefFrame[1]
            leftType = Int(d.InterpFilters[dir+1, c, r+1])
        end
    end
    if d.AvailU
        if d.RefFrames[1, c+1, r] == d.RefFrame[1] || d.RefFrames[2, c+1, r] == d.RefFrame[1]
            aboveType = Int(d.InterpFilters[dir+1, c+1, r])
        end
    end
    if leftType == aboveType
        ctx += leftType
    elseif leftType == 3
        ctx += aboveType
    elseif aboveType == 3
        ctx += leftType
    else
        ctx += 3
    end
    ctx
end

function av1_comp_group_idx_ctx(d::AV1Decoder)
    r, c = d.MiRow, d.MiCol
    ctx = 0
    if d.AvailU
        if !d.AboveSingle
            ctx += d.CompGroupIdxs[c+1, r]
        elseif d.AboveRefFrame[1] == AV1_ALTREF_FRAME
            ctx += 3
        end
    end
    if d.AvailL
        if !d.LeftSingle
            ctx += d.CompGroupIdxs[c, r+1]
        elseif d.LeftRefFrame[1] == AV1_ALTREF_FRAME
            ctx += 3
        end
    end
    min(5, ctx)
end

function av1_compound_idx_ctx(d::AV1Decoder)
    r, c = d.MiRow, d.MiCol
    fwd = abs(av1_get_relative_dist(d, d.OrderHints[d.RefFrame[1]+1], d.OrderHint))
    bck = abs(av1_get_relative_dist(d, d.OrderHints[d.RefFrame[2]+1], d.OrderHint))
    ctx = fwd == bck ? 3 : 0
    if d.AvailU
        if !d.AboveSingle
            ctx += d.CompoundIdxs[c+1, r]
        elseif d.AboveRefFrame[1] == AV1_ALTREF_FRAME
            ctx += 1
        end
    end
    if d.AvailL
        if !d.LeftSingle
            ctx += d.CompoundIdxs[c, r+1]
        elseif d.LeftRefFrame[1] == AV1_ALTREF_FRAME
            ctx += 1
        end
    end
    ctx
end

# --- reference frames (5.11.25) --------------------------------------------------------------------------------------

function av1_count_refs(d::AV1Decoder, frameType::Int)
    c = 0
    if d.AvailU
        d.AboveRefFrame[1] == frameType && (c += 1)
        d.AboveRefFrame[2] == frameType && (c += 1)
    end
    if d.AvailL
        d.LeftRefFrame[1] == frameType && (c += 1)
        d.LeftRefFrame[2] == frameType && (c += 1)
    end
    c
end
@inline av1_ref_count_ctx(c0::Int, c1::Int) = c0 < c1 ? 0 : c0 == c1 ? 1 : 2
av1_ctx_comp_ref(d) = av1_ref_count_ctx(av1_count_refs(d, AV1_LAST_FRAME) + av1_count_refs(d, AV1_LAST2_FRAME),
                                        av1_count_refs(d, AV1_LAST3_FRAME) + av1_count_refs(d, AV1_GOLDEN_FRAME))
av1_ctx_comp_ref_p1(d) = av1_ref_count_ctx(av1_count_refs(d, AV1_LAST_FRAME), av1_count_refs(d, AV1_LAST2_FRAME))
av1_ctx_comp_ref_p2(d) = av1_ref_count_ctx(av1_count_refs(d, AV1_LAST3_FRAME), av1_count_refs(d, AV1_GOLDEN_FRAME))
av1_ctx_comp_bwdref(d) = av1_ref_count_ctx(av1_count_refs(d, AV1_BWDREF_FRAME) + av1_count_refs(d, AV1_ALTREF2_FRAME),
                                           av1_count_refs(d, AV1_ALTREF_FRAME))
av1_ctx_comp_bwdref_p1(d) = av1_ref_count_ctx(av1_count_refs(d, AV1_BWDREF_FRAME), av1_count_refs(d, AV1_ALTREF2_FRAME))
function av1_ctx_single_ref_p1(d)
    fwd = av1_count_refs(d, AV1_LAST_FRAME) + av1_count_refs(d, AV1_LAST2_FRAME) + av1_count_refs(d, AV1_LAST3_FRAME) +
          av1_count_refs(d, AV1_GOLDEN_FRAME)
    bwd = av1_count_refs(d, AV1_BWDREF_FRAME) + av1_count_refs(d, AV1_ALTREF2_FRAME) + av1_count_refs(d, AV1_ALTREF_FRAME)
    av1_ref_count_ctx(fwd, bwd)
end
av1_ctx_uni_comp_ref_p1(d) = av1_ref_count_ctx(av1_count_refs(d, AV1_LAST2_FRAME),
                                               av1_count_refs(d, AV1_LAST3_FRAME) + av1_count_refs(d, AV1_GOLDEN_FRAME))

@inline av1_samedir(r0::Int, r1::Int) = (r0 >= AV1_BWDREF_FRAME) == (r1 >= AV1_BWDREF_FRAME)

function av1_comp_ref_type_ctx(d::AV1Decoder)
    above0, above1 = d.AboveRefFrame[1], d.AboveRefFrame[2]
    left0, left1 = d.LeftRefFrame[1], d.LeftRefFrame[2]
    aboveCompInter = d.AvailU && !d.AboveIntra && !d.AboveSingle
    leftCompInter = d.AvailL && !d.LeftIntra && !d.LeftSingle
    aboveUniComp = aboveCompInter && av1_samedir(above0, above1)
    leftUniComp = leftCompInter && av1_samedir(left0, left1)
    if d.AvailU && !d.AboveIntra && d.AvailL && !d.LeftIntra
        samedir = Int(av1_samedir(above0, left0))
        if !aboveCompInter && !leftCompInter
            return 1 + 2samedir
        elseif !aboveCompInter
            return !leftUniComp ? 1 : 3 + samedir
        elseif !leftCompInter
            return !aboveUniComp ? 1 : 3 + samedir
        else
            !aboveUniComp && !leftUniComp && return 0
            (!aboveUniComp || !leftUniComp) && return 2
            return 3 + Int((above0 == AV1_BWDREF_FRAME) == (left0 == AV1_BWDREF_FRAME))
        end
    elseif d.AvailU && d.AvailL
        aboveCompInter && return 1 + 2Int(aboveUniComp)
        leftCompInter && return 1 + 2Int(leftUniComp)
        return 2
    elseif aboveCompInter
        return 4Int(aboveUniComp)
    elseif leftCompInter
        return 4Int(leftUniComp)
    end
    2
end

function av1_comp_mode_ctx(d::AV1Decoder)
    @inline back(r) = r >= AV1_BWDREF_FRAME && r <= AV1_ALTREF_FRAME
    if d.AvailU && d.AvailL
        if d.AboveSingle && d.LeftSingle
            return Int(back(d.AboveRefFrame[1])) ⊻ Int(back(d.LeftRefFrame[1]))
        elseif d.AboveSingle
            return 2 + Int(back(d.AboveRefFrame[1]) || d.AboveIntra)
        elseif d.LeftSingle
            return 2 + Int(back(d.LeftRefFrame[1]) || d.LeftIntra)
        end
        return 4
    elseif d.AvailU
        return d.AboveSingle ? Int(back(d.AboveRefFrame[1])) : 3
    elseif d.AvailL
        return d.LeftSingle ? Int(back(d.LeftRefFrame[1])) : 3
    end
    1
end

function av1_read_ref_frames!(d::AV1Decoder)
    c = d.cdf
    if d.skip_mode
        d.RefFrame[1] = d.SkipModeFrame[1]
        d.RefFrame[2] = d.SkipModeFrame[2]
    elseif av1_seg_feature_active(d, 5)
        d.RefFrame[1] = d.FeatureData[6, d.segment_id+1]
        d.RefFrame[2] = AV1_NONE
    elseif av1_seg_feature_active(d, 6) || av1_seg_feature_active(d, 7)
        d.RefFrame[1] = AV1_LAST_FRAME
        d.RefFrame[2] = AV1_NONE
    else
        bw4 = av1_bw4(d.MiSize); bh4 = av1_bh4(d.MiSize)
        comp_mode = (d.reference_select && min(bw4, bh4) >= 2) ? av1_sym(d, c.comp_mode, 2, av1_comp_mode_ctx(d) + 1) : 0
        if comp_mode == 1
            if av1_sym(d, c.comp_ref_type, 2, av1_comp_ref_type_ctx(d) + 1) == 0   # UNIDIR_COMP_REFERENCE
                if av1_sym(d, c.uni_comp_ref, 2, 1, av1_ctx_single_ref_p1(d) + 1) == 1
                    d.RefFrame[1] = AV1_BWDREF_FRAME; d.RefFrame[2] = AV1_ALTREF_FRAME
                elseif av1_sym(d, c.uni_comp_ref, 2, 2, av1_ctx_uni_comp_ref_p1(d) + 1) == 1
                    if av1_sym(d, c.uni_comp_ref, 2, 3, av1_ctx_comp_ref_p2(d) + 1) == 1
                        d.RefFrame[1] = AV1_LAST_FRAME; d.RefFrame[2] = AV1_GOLDEN_FRAME
                    else
                        d.RefFrame[1] = AV1_LAST_FRAME; d.RefFrame[2] = AV1_LAST3_FRAME
                    end
                else
                    d.RefFrame[1] = AV1_LAST_FRAME; d.RefFrame[2] = AV1_LAST2_FRAME
                end
            else
                if av1_sym(d, c.comp_ref, 2, 1, av1_ctx_comp_ref(d) + 1) == 0
                    d.RefFrame[1] = av1_sym(d, c.comp_ref, 2, 2, av1_ctx_comp_ref_p1(d) + 1) == 1 ? AV1_LAST2_FRAME :
                                    AV1_LAST_FRAME
                else
                    d.RefFrame[1] = av1_sym(d, c.comp_ref, 2, 3, av1_ctx_comp_ref_p2(d) + 1) == 1 ? AV1_GOLDEN_FRAME :
                                    AV1_LAST3_FRAME
                end
                if av1_sym(d, c.comp_bwd_ref, 2, 1, av1_ctx_comp_bwdref(d) + 1) == 0
                    d.RefFrame[2] = av1_sym(d, c.comp_bwd_ref, 2, 2, av1_ctx_comp_bwdref_p1(d) + 1) == 1 ?
                                    AV1_ALTREF2_FRAME : AV1_BWDREF_FRAME
                else
                    d.RefFrame[2] = AV1_ALTREF_FRAME
                end
            end
        else
            if av1_sym(d, c.single_ref, 2, 1, av1_ctx_single_ref_p1(d) + 1) == 1
                if av1_sym(d, c.single_ref, 2, 2, av1_ctx_comp_bwdref(d) + 1) == 0
                    d.RefFrame[1] = av1_sym(d, c.single_ref, 2, 6, av1_ctx_comp_bwdref_p1(d) + 1) == 1 ?
                                    AV1_ALTREF2_FRAME : AV1_BWDREF_FRAME
                else
                    d.RefFrame[1] = AV1_ALTREF_FRAME
                end
            else
                if av1_sym(d, c.single_ref, 2, 3, av1_ctx_comp_ref(d) + 1) == 1
                    d.RefFrame[1] = av1_sym(d, c.single_ref, 2, 5, av1_ctx_comp_ref_p2(d) + 1) == 1 ?
                                    AV1_GOLDEN_FRAME : AV1_LAST3_FRAME
                else
                    d.RefFrame[1] = av1_sym(d, c.single_ref, 2, 4, av1_ctx_comp_ref_p1(d) + 1) == 1 ?
                                    AV1_LAST2_FRAME : AV1_LAST_FRAME
                end
            end
            d.RefFrame[2] = AV1_NONE
        end
    end
    nothing
end

# --- motion vectors (5.11.26, 5.11.31, 5.11.32) ----------------------------------------------------------------------

function av1_get_mode(d::AV1Decoder, refList::Int)
    y = d.YMode
    if refList == 0
        y < AV1_NEAREST_NEARESTMV && return y
        (y == AV1_NEW_NEWMV || y == AV1_NEW_NEARESTMV || y == AV1_NEW_NEARMV) && return AV1_NEWMV
        (y == AV1_NEAREST_NEARESTMV || y == AV1_NEAREST_NEWMV) && return AV1_NEARESTMV
        (y == AV1_NEAR_NEARMV || y == AV1_NEAR_NEWMV) && return AV1_NEARMV
        return AV1_GLOBALMV
    end
    (y == AV1_NEW_NEWMV || y == AV1_NEAREST_NEWMV || y == AV1_NEAR_NEWMV) && return AV1_NEWMV
    (y == AV1_NEAREST_NEARESTMV || y == AV1_NEW_NEARESTMV) && return AV1_NEARESTMV
    (y == AV1_NEAR_NEARMV || y == AV1_NEW_NEARMV) && return AV1_NEARMV
    AV1_GLOBALMV
end

function av1_assign_mv!(d::AV1Decoder, isCompound::Bool)
    for i in 0:Int(isCompound)
        compMode = av1_get_mode(d, i)
        if compMode == AV1_GLOBALMV
            d.PredMv[2i+1] = d.GlobalMvs[1, i+1]
            d.PredMv[2i+2] = d.GlobalMvs[2, i+1]
        else
            pos = compMode == AV1_NEARESTMV ? 0 : d.RefMvIdx
            (compMode == AV1_NEWMV && d.NumMvFound <= 1) && (pos = 0)
            d.PredMv[2i+1] = d.StackMv[1, i+1, pos+1]
            d.PredMv[2i+2] = d.StackMv[2, i+1, pos+1]
        end
        if compMode == AV1_NEWMV
            # read_mv( i ) with MvCtx 0
            joint = av1_sym(d, d.cdf.mv_joint, 4, 1)
            d0 = (joint == 2 || joint == 3) ? av1_read_mv_comp(d, 0) : 0
            d1 = (joint == 1 || joint == 3) ? av1_read_mv_comp(d, 1) : 0
            d.Mv[2i+1] = d.PredMv[2i+1] + d0
            d.Mv[2i+2] = d.PredMv[2i+2] + d1
        else
            d.Mv[2i+1] = d.PredMv[2i+1]
            d.Mv[2i+2] = d.PredMv[2i+2]
        end
    end
    nothing
end

function av1_read_mv_comp(d::AV1Decoder, comp::Int)
    c = d.cdf
    k = comp + 1
    sign = av1_sym(d, c.mv_sign, 2, k, 1)
    mv_class = av1_sym(d, c.mv_class, 11, k, 1)
    if mv_class == 0
        b = av1_sym(d, c.mv_class0_bit, 2, k, 1)
        fr = d.force_integer_mv ? 3 : av1_sym(d, c.mv_class0_fr, 4, b + 1, k, 1)
        hp = d.allow_high_precision_mv ? av1_sym(d, c.mv_class0_hp, 2, k, 1) : 1
        mag = ((b << 3) | (fr << 1) | hp) + 1
    else
        dd = 0
        for i in 0:(mv_class - 1)
            dd |= av1_sym(d, c.mv_bit, 2, i + 1, k, 1) << i
        end
        mag = 2 << (mv_class + 2)
        fr = d.force_integer_mv ? 3 : av1_sym(d, c.mv_fr, 4, k, 1)
        hp = d.allow_high_precision_mv ? av1_sym(d, c.mv_hp, 2, k, 1) : 1
        mag += ((dd << 3) | (fr << 1) | hp) + 1
    end
    sign == 1 ? -mag : mag
end

# --- motion mode (5.11.27) and warp samples (7.10.4) ------------------------------------------------------------------

function av1_is_scaled(d::AV1Decoder, refFrame::Int)
    slot = av1_ref_slot(d, d.ref_frame_idx[refFrame])
    xScale = ((slot.upscaled_width << 14) + (d.FrameWidth ÷ 2)) ÷ d.FrameWidth
    yScale = ((slot.frame_height << 14) + (d.FrameHeight ÷ 2)) ÷ d.FrameHeight
    xScale != (1 << 14) || yScale != (1 << 14)
end

function av1_read_motion_mode!(d::AV1Decoder, isCompound::Bool)
    d.motion_mode = AV1_SIMPLE
    d.skip_mode && return nothing
    d.is_motion_mode_switchable || return nothing
    min(av1_block_width(d.MiSize), av1_block_height(d.MiSize)) < 8 && return nothing
    if !d.force_integer_mv && (d.YMode == AV1_GLOBALMV || d.YMode == AV1_GLOBAL_GLOBALMV)
        d.GmType[d.RefFrame[1]+1] > AV1_TRANSLATION && return nothing
    end
    (isCompound || d.RefFrame[2] == AV1_INTRA_FRAME || !av1_has_overlappable_candidates(d)) && return nothing
    av1_find_warp_samples!(d)
    if d.force_integer_mv || d.NumSamples == 0 || !d.allow_warped_motion || av1_is_scaled(d, d.RefFrame[1])
        d.motion_mode = av1_sym(d, d.cdf.use_obmc, 2, d.MiSize + 1) == 1 ? AV1_OBMC : AV1_SIMPLE
    else
        d.motion_mode = av1_sym(d, d.cdf.motion_mode, 3, d.MiSize + 1)
    end
    nothing
end

function av1_has_overlappable_candidates(d::AV1Decoder)
    if d.AvailU
        w4 = av1_bw4(d.MiSize)
        for x4 in d.MiCol:2:(min(d.MiCols, d.MiCol + w4) - 1)
            d.RefFrames[1, (x4 | 1)+1, d.MiRow] > AV1_INTRA_FRAME && return true
        end
    end
    if d.AvailL
        h4 = av1_bh4(d.MiSize)
        for y4 in d.MiRow:2:(min(d.MiRows, d.MiRow + h4) - 1)
            d.RefFrames[1, d.MiCol, (y4 | 1)+1] > AV1_INTRA_FRAME && return true
        end
    end
    false
end

function av1_find_warp_samples!(d::AV1Decoder)
    d.NumSamples = 0
    d.NumSamplesScanned = 0
    w4 = av1_bw4(d.MiSize)
    h4 = av1_bh4(d.MiSize)
    doTopLeft = true
    doTopRight = true
    if d.AvailU
        srcW = av1_bw4(d.MiSizes[d.MiCol+1, d.MiRow])
        if w4 <= srcW
            colOffset = -(d.MiCol & (srcW - 1))
            colOffset < 0 && (doTopLeft = false)
            colOffset + srcW > w4 && (doTopRight = false)
            av1_add_sample!(d, -1, 0)
        else
            i = 0
            while i < min(w4, d.MiCols - d.MiCol)
                srcW = av1_bw4(d.MiSizes[d.MiCol+i+1, d.MiRow])
                miStep = min(w4, srcW)
                av1_add_sample!(d, -1, i)
                i += miStep
            end
        end
    end
    if d.AvailL
        srcH = av1_bh4(d.MiSizes[d.MiCol, d.MiRow+1])
        if h4 <= srcH
            rowOffset = -(d.MiRow & (srcH - 1))
            rowOffset < 0 && (doTopLeft = false)
            av1_add_sample!(d, 0, -1)
        else
            i = 0
            while i < min(h4, d.MiRows - d.MiRow)
                srcH = av1_bh4(d.MiSizes[d.MiCol, d.MiRow+i+1])
                miStep = min(h4, srcH)
                av1_add_sample!(d, i, -1)
                i += miStep
            end
        end
    end
    doTopLeft && av1_add_sample!(d, -1, -1)
    (doTopRight && max(w4, h4) <= 16) && av1_add_sample!(d, -1, w4)
    (d.NumSamples == 0 && d.NumSamplesScanned > 0) && (d.NumSamples = 1)
    nothing
end

function av1_add_sample!(d::AV1Decoder, deltaRow::Int, deltaCol::Int)
    d.NumSamplesScanned >= 8 && return nothing
    mvRow = d.MiRow + deltaRow
    mvCol = d.MiCol + deltaCol
    av1_is_inside(d, mvRow, mvCol) || return nothing
    rf = d.RefFrames[1, mvCol+1, mvRow+1]
    rf == AV1_NOT_WRITTEN && return nothing
    rf == d.RefFrame[1] || return nothing
    d.RefFrames[2, mvCol+1, mvRow+1] == AV1_NONE || return nothing
    candSz = Int(d.MiSizes[mvCol+1, mvRow+1])
    candW4 = av1_bw4(candSz)
    candH4 = av1_bh4(candSz)
    candRow = mvRow & ~(candH4 - 1)
    candCol = mvCol & ~(candW4 - 1)
    midY = candRow * 4 + candH4 * 2 - 1
    midX = candCol * 4 + candW4 * 2 - 1
    threshold = clamp(max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)), 16, 112)
    cm0 = Int(d.Mvs[1, 1, candCol+1, candRow+1])
    cm1 = Int(d.Mvs[2, 1, candCol+1, candRow+1])
    valid = abs(cm0 - d.Mv[1]) + abs(cm1 - d.Mv[2]) <= threshold
    d.NumSamplesScanned += 1
    (!valid && d.NumSamplesScanned > 1) && return nothing
    k = d.NumSamples + 1
    d.CandList[1, k] = midY * 8
    d.CandList[2, k] = midX * 8
    d.CandList[3, k] = midY * 8 + cm0
    d.CandList[4, k] = midX * 8 + cm1
    valid && (d.NumSamples += 1)
    nothing
end

# --- the motion vector stack (7.10.2) ---------------------------------------------------------------------------------

@inline function av1_lower_precision(d::AV1Decoder, v::Int)
    d.allow_high_precision_mv && return v
    if d.force_integer_mv
        aInt = (abs(v) + 3) >> 3
        return v > 0 ? aInt << 3 : -(aInt << 3)
    end
    isodd(v) ? (v > 0 ? v - 1 : v + 1) : v
end

function av1_setup_global_mv!(d::AV1Decoder, refList::Int)
    ref = d.RefFrame[refList+1]
    typ = ref != AV1_INTRA_FRAME ? d.GmType[ref+1] : AV1_IDENTITY
    if ref == AV1_INTRA_FRAME || typ == AV1_IDENTITY
        m0 = 0; m1 = 0
    elseif typ == AV1_TRANSLATION
        m0 = d.gm_params[1, ref+1] >> 13
        m1 = d.gm_params[2, ref+1] >> 13
    else
        gm = view(d.gm_params, :, ref+1)
        x = d.MiCol * 4 + av1_block_width(d.MiSize) ÷ 2 - 1
        y = d.MiRow * 4 + av1_block_height(d.MiSize) ÷ 2 - 1
        xc = (gm[3] - (1 << 16)) * x + gm[4] * y + gm[1]
        yc = gm[5] * x + (gm[6] - (1 << 16)) * y + gm[2]
        if d.allow_high_precision_mv
            m0 = av1_round2signed(yc, 13)
            m1 = av1_round2signed(xc, 13)
        else
            m0 = av1_round2signed(yc, 14) * 2
            m1 = av1_round2signed(xc, 14) * 2
        end
    end
    d.GlobalMvs[1, refList+1] = av1_lower_precision(d, m0)
    d.GlobalMvs[2, refList+1] = av1_lower_precision(d, m1)
    nothing
end

function av1_find_mv_stack!(d::AV1Decoder, isCompound::Bool)
    bw4 = av1_bw4(d.MiSize)
    bh4 = av1_bh4(d.MiSize)
    d.NumMvFound = 0
    d.NewMvCount = 0
    d.GlobalMvs[2, 2] = d.GlobalMvs[1, 2] = 0
    av1_setup_global_mv!(d, 0)
    isCompound && av1_setup_global_mv!(d, 1)
    d.FoundMatch = false
    av1_mvs_scan_row!(d, -1, isCompound)
    foundAboveMatch = d.FoundMatch
    d.FoundMatch = false
    av1_mvs_scan_col!(d, -1, isCompound)
    foundLeftMatch = d.FoundMatch
    d.FoundMatch = false
    max(bw4, bh4) <= 16 && av1_mvs_scan_point!(d, -1, bw4, isCompound)
    d.FoundMatch && (foundAboveMatch = true)
    d.CloseMatches = Int(foundAboveMatch) + Int(foundLeftMatch)
    numNearest = d.NumMvFound
    numNew = d.NewMvCount
    for idx in 1:numNearest
        d.WeightStack[idx] += 640   # REF_CAT_LEVEL
    end
    d.ZeroMvContext = 0
    d.use_ref_frame_mvs && av1_mvs_temporal_scan!(d, isCompound)
    av1_mvs_scan_point!(d, -1, -1, isCompound)
    d.FoundMatch && (foundAboveMatch = true)
    d.FoundMatch = false
    av1_mvs_scan_row!(d, -3, isCompound)
    d.FoundMatch && (foundAboveMatch = true)
    d.FoundMatch = false
    av1_mvs_scan_col!(d, -3, isCompound)
    d.FoundMatch && (foundLeftMatch = true)
    d.FoundMatch = false
    bh4 > 1 && av1_mvs_scan_row!(d, -5, isCompound)
    d.FoundMatch && (foundAboveMatch = true)
    d.FoundMatch = false
    bw4 > 1 && av1_mvs_scan_col!(d, -5, isCompound)
    d.FoundMatch && (foundLeftMatch = true)
    d.TotalMatches = Int(foundAboveMatch) + Int(foundLeftMatch)
    av1_mvs_sort!(d, 0, numNearest, isCompound)
    av1_mvs_sort!(d, numNearest, d.NumMvFound, isCompound)
    d.NumMvFound < 2 && av1_mvs_extra_search!(d, isCompound)
    # the context and clamping process
    for idx in 0:(d.NumMvFound - 1)
        z = 0
        if idx + 1 < d.NumMvFound
            w0 = d.WeightStack[idx+1]
            w1 = d.WeightStack[idx+2]
            if w0 >= 640
                w1 < 640 && (z = 1)
            else
                z = 2
            end
        end
        d.DrlCtxStack[idx+1] = z
    end
    bw = av1_block_width(d.MiSize); bh = av1_block_height(d.MiSize)
    mbToTopEdge = -((d.MiRow * 4) * 8)
    mbToBottomEdge = ((d.MiRows - bh4 - d.MiRow) * 4) * 8
    mbToLeftEdge = -((d.MiCol * 4) * 8)
    mbToRightEdge = ((d.MiCols - bw4 - d.MiCol) * 4) * 8
    for list in 1:(1 + isCompound), idx in 1:d.NumMvFound
        d.StackMv[1, list, idx] = clamp(d.StackMv[1, list, idx], mbToTopEdge - 128 - bh * 8, mbToBottomEdge + 128 + bh * 8)
        d.StackMv[2, list, idx] = clamp(d.StackMv[2, list, idx], mbToLeftEdge - 128 - bw * 8, mbToRightEdge + 128 + bw * 8)
    end
    if d.CloseMatches == 0
        d.NewMvContext = min(d.TotalMatches, 1)
        d.RefMvContext = d.TotalMatches
    elseif d.CloseMatches == 1
        d.NewMvContext = 3 - min(numNew, 1)
        d.RefMvContext = 2 + d.TotalMatches
    else
        d.NewMvContext = 5 - min(numNew, 1)
        d.RefMvContext = 5
    end
    nothing
end

function av1_mvs_scan_row!(d::AV1Decoder, deltaRow::Int, isCompound::Bool)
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
        av1_mvs_add_candidate!(d, mvRow, mvCol, isCompound, len * 2)
        i += len
    end
    nothing
end

function av1_mvs_scan_col!(d::AV1Decoder, deltaCol::Int, isCompound::Bool)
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
        av1_mvs_add_candidate!(d, mvRow, mvCol, isCompound, len * 2)
        i += len
    end
    nothing
end

function av1_mvs_scan_point!(d::AV1Decoder, deltaRow::Int, deltaCol::Int, isCompound::Bool)
    mvRow = d.MiRow + deltaRow
    mvCol = d.MiCol + deltaCol
    if av1_is_inside(d, mvRow, mvCol) && d.RefFrames[1, mvCol+1, mvRow+1] != AV1_NOT_WRITTEN
        av1_mvs_add_candidate!(d, mvRow, mvCol, isCompound, 4)
    end
    nothing
end

function av1_mvs_add_candidate!(d::AV1Decoder, mvRow::Int, mvCol::Int, isCompound::Bool, weight::Int)
    d.IsInters[mvCol+1, mvRow+1] || return nothing
    if !isCompound
        for candList in 0:1
            if d.RefFrames[candList+1, mvCol+1, mvRow+1] == d.RefFrame[1]
                av1_mvs_search_stack!(d, mvRow, mvCol, candList, weight)
            end
        end
    elseif d.RefFrames[1, mvCol+1, mvRow+1] == d.RefFrame[1] && d.RefFrames[2, mvCol+1, mvRow+1] == d.RefFrame[2]
        av1_mvs_compound_search_stack!(d, mvRow, mvCol, weight)
    end
    nothing
end

function av1_mvs_search_stack!(d::AV1Decoder, mvRow::Int, mvCol::Int, candList::Int, weight::Int)
    candMode = Int(d.YModes[mvCol+1, mvRow+1])
    candSize = Int(d.MiSizes[mvCol+1, mvRow+1])
    large = min(av1_block_width(candSize), av1_block_height(candSize)) >= 8
    if (candMode == AV1_GLOBALMV || candMode == AV1_GLOBAL_GLOBALMV) && d.GmType[d.RefFrame[1]+1] > AV1_TRANSLATION &&
       large
        m0 = d.GlobalMvs[1, 1]; m1 = d.GlobalMvs[2, 1]
    else
        m0 = Int(d.Mvs[1, candList+1, mvCol+1, mvRow+1])
        m1 = Int(d.Mvs[2, candList+1, mvCol+1, mvRow+1])
    end
    m0 = av1_lower_precision(d, m0)
    m1 = av1_lower_precision(d, m1)
    av1_has_newmv(candMode) && (d.NewMvCount += 1)
    d.FoundMatch = true
    S = d.StackMv
    for idx in 1:d.NumMvFound
        if S[1, 1, idx] == m0 && S[2, 1, idx] == m1
            d.WeightStack[idx] += weight
            return nothing
        end
    end
    if d.NumMvFound < 8
        d.NumMvFound += 1
        S[1, 1, d.NumMvFound] = m0
        S[2, 1, d.NumMvFound] = m1
        d.WeightStack[d.NumMvFound] = weight
    end
    nothing
end

function av1_mvs_compound_search_stack!(d::AV1Decoder, mvRow::Int, mvCol::Int, weight::Int)
    candMode = Int(d.YModes[mvCol+1, mvRow+1])
    a0 = Int(d.Mvs[1, 1, mvCol+1, mvRow+1]); a1 = Int(d.Mvs[2, 1, mvCol+1, mvRow+1])
    b0 = Int(d.Mvs[1, 2, mvCol+1, mvRow+1]); b1 = Int(d.Mvs[2, 2, mvCol+1, mvRow+1])
    if candMode == AV1_GLOBAL_GLOBALMV
        if d.GmType[d.RefFrame[1]+1] > AV1_TRANSLATION
            a0 = d.GlobalMvs[1, 1]; a1 = d.GlobalMvs[2, 1]
        end
        if d.GmType[d.RefFrame[2]+1] > AV1_TRANSLATION
            b0 = d.GlobalMvs[1, 2]; b1 = d.GlobalMvs[2, 2]
        end
    end
    a0 = av1_lower_precision(d, a0); a1 = av1_lower_precision(d, a1)
    b0 = av1_lower_precision(d, b0); b1 = av1_lower_precision(d, b1)
    d.FoundMatch = true
    S = d.StackMv
    found = false
    for idx in 1:d.NumMvFound
        if S[1, 1, idx] == a0 && S[2, 1, idx] == a1 && S[1, 2, idx] == b0 && S[2, 2, idx] == b1
            d.WeightStack[idx] += weight
            found = true
            break
        end
    end
    if !found && d.NumMvFound < 8
        d.NumMvFound += 1
        k = d.NumMvFound
        S[1, 1, k] = a0; S[2, 1, k] = a1; S[1, 2, k] = b0; S[2, 2, k] = b1
        d.WeightStack[k] = weight
    end
    av1_has_newmv(candMode) && (d.NewMvCount += 1)
    nothing
end

function av1_mvs_temporal_scan!(d::AV1Decoder, isCompound::Bool)
    bw4 = av1_bw4(d.MiSize)
    bh4 = av1_bh4(d.MiSize)
    stepW4 = bw4 >= 16 ? 4 : 2
    stepH4 = bh4 >= 16 ? 4 : 2
    for deltaRow in 0:stepH4:(min(bh4, 16) - 1), deltaCol in 0:stepW4:(min(bw4, 16) - 1)
        av1_mvs_add_tpl_ref_mv!(d, deltaRow, deltaCol, isCompound)
    end
    allowExtension = bh4 >= 2 && bh4 < 16 && bw4 >= 2 && bw4 < 16
    if allowExtension
        for (deltaRow, deltaCol) in ((bh4, -2), (bh4, bw4), (bh4 - 2, bw4))
            row = (d.MiRow & 15) + deltaRow
            col = (d.MiCol & 15) + deltaCol
            if row >= 0 && row < 16 && col >= 0 && col < 16
                av1_mvs_add_tpl_ref_mv!(d, deltaRow, deltaCol, isCompound)
            end
        end
    end
    nothing
end

function av1_mvs_add_tpl_ref_mv!(d::AV1Decoder, deltaRow::Int, deltaCol::Int, isCompound::Bool)
    mvRow = (d.MiRow + deltaRow) | 1
    mvCol = (d.MiCol + deltaCol) | 1
    av1_is_inside(d, mvRow, mvCol) || return nothing
    x8 = mvCol >> 1
    y8 = mvRow >> 1
    MF = d.MotionFieldMvs
    (deltaRow == 0 && deltaCol == 0) && (d.ZeroMvContext = 1)
    S = d.StackMv
    if !isCompound
        c0 = Int(MF[1, d.RefFrame[1], x8+1, y8+1])
        c0 == -32768 && return nothing
        c1 = Int(MF[2, d.RefFrame[1], x8+1, y8+1])
        c0 = av1_lower_precision(d, c0)
        c1 = av1_lower_precision(d, c1)
        if deltaRow == 0 && deltaCol == 0
            d.ZeroMvContext = (abs(c0 - d.GlobalMvs[1, 1]) >= 16 || abs(c1 - d.GlobalMvs[2, 1]) >= 16) ? 1 : 0
        end
        for idx in 1:d.NumMvFound
            if c0 == S[1, 1, idx] && c1 == S[2, 1, idx]
                d.WeightStack[idx] += 2
                return nothing
            end
        end
        if d.NumMvFound < 8
            d.NumMvFound += 1
            S[1, 1, d.NumMvFound] = c0
            S[2, 1, d.NumMvFound] = c1
            d.WeightStack[d.NumMvFound] = 2
        end
    else
        a0 = Int(MF[1, d.RefFrame[1], x8+1, y8+1])
        a0 == -32768 && return nothing
        b0 = Int(MF[1, d.RefFrame[2], x8+1, y8+1])
        b0 == -32768 && return nothing
        a1 = Int(MF[2, d.RefFrame[1], x8+1, y8+1])
        b1 = Int(MF[2, d.RefFrame[2], x8+1, y8+1])
        a0 = av1_lower_precision(d, a0); a1 = av1_lower_precision(d, a1)
        b0 = av1_lower_precision(d, b0); b1 = av1_lower_precision(d, b1)
        if deltaRow == 0 && deltaCol == 0
            d.ZeroMvContext = (abs(a0 - d.GlobalMvs[1, 1]) >= 16 || abs(a1 - d.GlobalMvs[2, 1]) >= 16 ||
                               abs(b0 - d.GlobalMvs[1, 2]) >= 16 || abs(b1 - d.GlobalMvs[2, 2]) >= 16) ? 1 : 0
        end
        for idx in 1:d.NumMvFound
            if a0 == S[1, 1, idx] && a1 == S[2, 1, idx] && b0 == S[1, 2, idx] && b1 == S[2, 2, idx]
                d.WeightStack[idx] += 2
                return nothing
            end
        end
        if d.NumMvFound < 8
            d.NumMvFound += 1
            k = d.NumMvFound
            S[1, 1, k] = a0; S[2, 1, k] = a1; S[1, 2, k] = b0; S[2, 2, k] = b1
            d.WeightStack[k] = 2
        end
    end
    nothing
end

function av1_mvs_sort!(d::AV1Decoder, start::Int, stop::Int, isCompound::Bool)
    W = d.WeightStack; S = d.StackMv
    while stop > start
        newEnd = start
        for idx in (start + 1):(stop - 1)
            if W[idx] < W[idx+1]
                W[idx], W[idx+1] = W[idx+1], W[idx]
                for list in 1:(1 + isCompound), comp in 1:2
                    S[comp, list, idx], S[comp, list, idx+1] = S[comp, list, idx+1], S[comp, list, idx]
                end
                newEnd = idx
            end
        end
        stop = newEnd
    end
    nothing
end

function av1_mvs_extra_search!(d::AV1Decoder, isCompound::Bool)
    fill!(d.RefIdCount, 0)
    fill!(d.RefDiffCount, 0)
    w4 = min(min(16, av1_bw4(d.MiSize)), d.MiCols - d.MiCol)
    h4 = min(min(16, av1_bh4(d.MiSize)), d.MiRows - d.MiRow)
    num4x4 = min(w4, h4)
    for pass in 0:1
        idx = 0
        while idx < num4x4 && d.NumMvFound < 2
            if pass == 0
                mvRow = d.MiRow - 1; mvCol = d.MiCol + idx
            else
                mvRow = d.MiRow + idx; mvCol = d.MiCol - 1
            end
            av1_is_inside(d, mvRow, mvCol) || break
            av1_mvs_add_extra_candidate!(d, mvRow, mvCol, isCompound)
            idx += pass == 0 ? av1_bw4(d.MiSizes[mvCol+1, mvRow+1]) : av1_bh4(d.MiSizes[mvCol+1, mvRow+1])
        end
    end
    S = d.StackMv
    if isCompound
        combined = zeros(Int, 2, 2, 2)   # [comp+1, list+1, idx+1]
        for list in 1:2
            compCount = 0
            for idx in 1:d.RefIdCount[list]
                combined[1, list, compCount+1] = d.RefIdMvs[1, idx, list]
                combined[2, list, compCount+1] = d.RefIdMvs[2, idx, list]
                compCount += 1
            end
            idx = 1
            while idx <= d.RefDiffCount[list] && compCount < 2
                combined[1, list, compCount+1] = d.RefDiffMvs[1, idx, list]
                combined[2, list, compCount+1] = d.RefDiffMvs[2, idx, list]
                compCount += 1
                idx += 1
            end
            while compCount < 2
                combined[1, list, compCount+1] = d.GlobalMvs[1, list]
                combined[2, list, compCount+1] = d.GlobalMvs[2, list]
                compCount += 1
            end
        end
        if d.NumMvFound == 1
            k = d.NumMvFound + 1
            pick = (combined[1, 1, 1] == S[1, 1, 1] && combined[2, 1, 1] == S[2, 1, 1] &&
                    combined[1, 2, 1] == S[1, 2, 1] && combined[2, 2, 1] == S[2, 2, 1]) ? 2 : 1
            for list in 1:2, comp in 1:2
                S[comp, list, k] = combined[comp, list, pick]
            end
            d.WeightStack[k] = 2
            d.NumMvFound += 1
        else
            for idx in 1:2
                k = d.NumMvFound + 1
                for list in 1:2, comp in 1:2
                    S[comp, list, k] = combined[comp, list, idx]
                end
                d.WeightStack[k] = 2
                d.NumMvFound += 1
            end
        end
    else
        for idx in (d.NumMvFound + 1):2
            S[1, 1, idx] = d.GlobalMvs[1, 1]
            S[2, 1, idx] = d.GlobalMvs[2, 1]
        end
    end
    nothing
end

function av1_mvs_add_extra_candidate!(d::AV1Decoder, mvRow::Int, mvCol::Int, isCompound::Bool)
    bias = d.RefFrameSignBias
    if isCompound
        for candList in 0:1
            candRef = Int(d.RefFrames[candList+1, mvCol+1, mvRow+1])
            candRef > AV1_INTRA_FRAME || continue
            for list in 1:2
                m0 = Int(d.Mvs[1, candList+1, mvCol+1, mvRow+1])
                m1 = Int(d.Mvs[2, candList+1, mvCol+1, mvRow+1])
                if candRef == d.RefFrame[list] && d.RefIdCount[list] < 2
                    d.RefIdCount[list] += 1
                    d.RefIdMvs[1, d.RefIdCount[list], list] = m0
                    d.RefIdMvs[2, d.RefIdCount[list], list] = m1
                elseif d.RefDiffCount[list] < 2
                    if bias[candRef+1] != bias[d.RefFrame[list]+1]
                        m0 = -m0; m1 = -m1
                    end
                    d.RefDiffCount[list] += 1
                    d.RefDiffMvs[1, d.RefDiffCount[list], list] = m0
                    d.RefDiffMvs[2, d.RefDiffCount[list], list] = m1
                end
            end
        end
    else
        S = d.StackMv
        for candList in 0:1
            candRef = Int(d.RefFrames[candList+1, mvCol+1, mvRow+1])
            candRef > AV1_INTRA_FRAME || continue
            m0 = Int(d.Mvs[1, candList+1, mvCol+1, mvRow+1])
            m1 = Int(d.Mvs[2, candList+1, mvCol+1, mvRow+1])
            if bias[candRef+1] != bias[d.RefFrame[1]+1]
                m0 = -m0; m1 = -m1
            end
            found = false
            for idx in 1:d.NumMvFound
                if m0 == S[1, 1, idx] && m1 == S[2, 1, idx]
                    found = true
                    break
                end
            end
            if !found
                d.NumMvFound += 1
                S[1, 1, d.NumMvFound] = m0
                S[2, 1, d.NumMvFound] = m1
                d.WeightStack[d.NumMvFound] = 2
            end
        end
    end
    nothing
end

# --- inter prediction (7.11.3) ----------------------------------------------------------------------------------------

"compute_prediction() for an inter block: the inter-intra intra prediction, then predict_inter for each plane."
function av1_inter_compute_prediction!(d::AV1Decoder)
    s = d.seq
    sbMask = s.use_128x128_superblock ? 31 : 15
    subBlockMiRow = d.MiRow & sbMask
    subBlockMiCol = d.MiCol & sbMask
    d.IsInterIntra = d.is_inter && d.RefFrame[2] == AV1_INTRA_FRAME
    for plane in 0:(d.HasChroma ? 2 : 0)
        planeSz = av1_plane_residual_size(d, d.MiSize, plane)
        num4x4W = av1_bw4(planeSz)
        num4x4H = av1_bh4(planeSz)
        log2W = 2 + Int(AV1_Mi_Width_Log2[planeSz+1])
        log2H = 2 + Int(AV1_Mi_Height_Log2[planeSz+1])
        subX = plane > 0 ? s.subsampling_x : 0
        subY = plane > 0 ? s.subsampling_y : 0
        baseX = (d.MiCol >> subX) * 4
        baseY = (d.MiRow >> subY) * 4
        candRow = (d.MiRow >> subY) << subY
        candCol = (d.MiCol >> subX) << subX
        if d.IsInterIntra
            m = d.interintra_mode
            mode = m == 0 ? AV1_DC_PRED : m == 1 ? AV1_V_PRED : m == 2 ? AV1_H_PRED : AV1_SMOOTH_PRED
            bd = d.BlockDecoded
            haveAboveRight = bd[(subBlockMiCol >> subX) + num4x4W + 2, (subBlockMiRow >> subY) - 1 + 2, plane+1]
            haveBelowLeft = bd[(subBlockMiCol >> subX) - 1 + 2, (subBlockMiRow >> subY) + num4x4H + 2, plane+1]
            av1_predict_intra!(d, plane, baseX, baseY, plane == 0 ? d.AvailL : d.AvailLChroma,
                               plane == 0 ? d.AvailU : d.AvailUChroma, haveAboveRight, haveBelowLeft, mode, log2W, log2H)
        end
        predW = av1_block_width(d.MiSize) >> subX
        predH = av1_block_height(d.MiSize) >> subY
        someUseIntra = false
        # (positions past the frame's edge belong to this inter block)
        for r in 0:(min(num4x4H << subY, d.MiRows - candRow) - 1), c in 0:(min(num4x4W << subX, d.MiCols - candCol) - 1)
            d.RefFrames[1, candCol+c+1, candRow+r+1] == AV1_INTRA_FRAME && (someUseIntra = true)
        end
        if someUseIntra
            predW = num4x4W * 4
            predH = num4x4H * 4
            candRow = d.MiRow
            candCol = d.MiCol
        end
        r = 0
        for y in 0:predH:(num4x4H * 4 - 1)
            c = 0
            for x in 0:predW:(num4x4W * 4 - 1)
                av1_predict_inter!(d, plane, baseX + x, baseY + y, predW, predH, candRow + r, candCol + c)
                c += 1
            end
            r += 1
        end
    end
    nothing
end

function av1_predict_inter!(d::AV1Decoder, plane::Int, x::Int, y::Int, w::Int, h::Int, candRow::Int, candCol::Int)
    s = d.seq
    bd = s.BitDepth
    maxv = (1 << bd) - 1
    isCompound = d.RefFrames[2, candCol+1, candRow+1] > AV1_INTRA_FRAME
    av1_rounding_variables!(d, isCompound)
    if plane == 0 && d.motion_mode == AV1_LOCALWARP
        av1_warp_estimation!(d)
        d.LocalValid && (d.LocalValid = av1_setup_shear(d.LocalWarpParams)[1])
    end
    isGlobalMode = d.YMode == AV1_GLOBALMV || d.YMode == AV1_GLOBAL_GLOBALMV
    for refList in 0:Int(isCompound)
        refFrame = Int(d.RefFrames[refList+1, candCol+1, candRow+1])
        globalValid = false
        if isGlobalMode && d.GmType[refFrame+1] > AV1_TRANSLATION
            globalValid = av1_setup_shear(view(d.gm_params, :, refFrame+1))[1]
        end
        useWarp = if w < 8 || h < 8
            0
        elseif d.force_integer_mv
            0
        elseif d.motion_mode == AV1_LOCALWARP && d.LocalValid
            1
        elseif isGlobalMode && d.GmType[refFrame+1] > AV1_TRANSLATION && !av1_is_scaled(d, refFrame) && globalValid
            2
        else
            0
        end
        mv0 = Int(d.Mvs[1, refList+1, candCol+1, candRow+1])
        mv1 = Int(d.Mvs[2, refList+1, candCol+1, candRow+1])
        slot = av1_ref_slot(d, d.ref_frame_idx[refFrame])
        pred = view(d.preds, :, :, refList+1)
        if useWarp != 0
            wp = useWarp == 1 ? d.LocalWarpParams : view(d.gm_params, :, d.RefFrame[refList+1]+1)
            _, alpha, beta, gamma, delta = av1_setup_shear(wp)
            for i8 in 0:((h - 1) >> 3), j8 in 0:((w - 1) >> 3)
                av1_block_warp!(d, wp, plane, slot, x, y, i8, j8, w, h, pred, (alpha, beta, gamma, delta))
            end
        else
            startX, startY, stepX, stepY = av1_mv_scaling(d, plane, slot, x, y, mv0, mv1)
            av1_block_inter_prediction!(d, slot, plane, startX, startY, stepX, stepY, w, h, candRow, candCol, pred)
        end
    end
    ct = d.compound_type
    if ct == AV1_COMPOUND_WEDGE && plane == 0
        av1_wedge_mask!(d, w, h)
    elseif ct == AV1_COMPOUND_INTRA
        av1_intra_variant_mask!(d, w, h)
    elseif ct == AV1_COMPOUND_DIFFWTD && plane == 0
        av1_diff_weight_mask!(d, w, h)
    end
    ct == AV1_COMPOUND_DISTANCE && av1_distance_weights!(d, candRow, candCol)
    F = d.CurrFrame[plane+1]
    P = d.preds
    if !isCompound && !d.IsInterIntra
        # (in 32 bits: vectorized)
        mv32 = Int32(maxv)
        @inbounds for i in 0:(h - 1)
            @simd for j in 0:(w - 1)
                F[x+j+1, y+i+1] = clamp(P[j+1, i+1, 1], Int32(0), mv32) % UInt16
            end
        end
    elseif ct == AV1_COMPOUND_AVERAGE
        # (the sum of two predictions and the rounding fit in 32 bits)
        sh = Int32(1 + d.InterPostRound)
        rnd = Int32(1) << (sh - Int32(1))
        mv32 = Int32(maxv)
        @inbounds for i in 0:(h - 1)
            @simd for j in 0:(w - 1)
                F[x+j+1, y+i+1] = clamp((P[j+1, i+1, 1] + P[j+1, i+1, 2] + rnd) >> sh, Int32(0), mv32) % UInt16
            end
        end
    elseif ct == AV1_COMPOUND_DISTANCE
        sh = 4 + d.InterPostRound
        fw = d.FwdWeight; bw = d.BckWeight
        @inbounds for i in 0:(h - 1), j in 0:(w - 1)
            F[x+j+1, y+i+1] = clamp(av1_round2(fw * Int(P[j+1, i+1, 1]) + bw * Int(P[j+1, i+1, 2]), sh), 0, maxv)
        end
    else
        av1_mask_blend!(d, plane, x, y, w, h)
    end
    d.motion_mode == AV1_OBMC && av1_overlapped_motion_compensation!(d, plane, w, h)
    nothing
end

function av1_rounding_variables!(d::AV1Decoder, isCompound::Bool)
    d.InterRound0 = 3
    d.InterRound1 = isCompound ? 7 : 11
    if d.seq.BitDepth == 12
        d.InterRound0 += 2
        isCompound || (d.InterRound1 -= 2)
    end
    d.InterPostRound = 2 * 7 - (d.InterRound0 + d.InterRound1)
    nothing
end

"The motion vector scaling process (7.11.3.3): (startX, startY, stepX, stepY)."
function av1_mv_scaling(d::AV1Decoder, plane::Int, slot::AV1RefSlot, x::Int, y::Int, mv0::Int, mv1::Int)
    s = d.seq
    xScale = ((slot.upscaled_width << 14) + (d.FrameWidth ÷ 2)) ÷ d.FrameWidth
    yScale = ((slot.frame_height << 14) + (d.FrameHeight ÷ 2)) ÷ d.FrameHeight
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    origX = (x << 4) + ((2 * mv1) >> subX) + 8
    origY = (y << 4) + ((2 * mv0) >> subY) + 8
    baseX = origX * xScale - (8 << 14)
    baseY = origY * yScale - (8 << 14)
    startX = av1_round2signed(baseX, 8) + 32
    startY = av1_round2signed(baseY, 8) + 32
    stepX = av1_round2signed(xScale, 4)
    stepY = av1_round2signed(yScale, 4)
    startX, startY, stepX, stepY
end

@inline function av1_small_filter(f::Int, n::Int)
    n <= 4 || return f
    (f == AV1_EIGHTTAP || f == AV1_EIGHTTAP_SHARP) && return 4
    f == AV1_EIGHTTAP_SMOOTH && return 5
    f
end

"The block inter prediction process (7.11.3.4) into pred[j+1, i+1]."
function av1_block_inter_prediction!(d::AV1Decoder, slot::AV1RefSlot, plane::Int, x::Int, y::Int, xStep::Int, yStep::Int,
                                     w::Int, h::Int, candRow::Int, candCol::Int, pred::AbstractMatrix{Int32})
    s = d.seq
    ref = slot.planes[plane+1]
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    lastX = ((slot.upscaled_width + subX) >> subX) - 1
    lastY = ((slot.frame_height + subY) >> subY) - 1
    iH = (((h - 1) * yStep + (1 << 10) - 1) >> 10) + 8
    size(d.interm, 2) < iH && (d.interm = zeros(Int32, 128, iH))
    T = d.interm
    filtH = av1_small_filter(Int(d.InterpFilters[2, candCol+1, candRow+1]), w) + 1
    filtV = av1_small_filter(Int(d.InterpFilters[1, candCol+1, candRow+1]), h) + 1
    SF = AV1_Subpel_Filters
    r0 = d.InterRound0
    r1 = d.InterRound1
    y0 = (y >> 10) - 3
    @inbounds for r in 0:(iH - 1)
        yy = clamp(y0 + r, 0, lastY) + 1
        for c in 0:(w - 1)
            p = x + xStep * c
            fi = (p >> 6) & 15
            x0 = (p >> 10) - 3
            sacc = 0
            if x0 >= 0 && x0 + 7 <= lastX
                for t in 0:7
                    sacc += Int(SF[t+1, fi+1, filtH]) * Int(ref[x0+t+1, yy])
                end
            else
                for t in 0:7
                    sacc += Int(SF[t+1, fi+1, filtH]) * Int(ref[clamp(x0 + t, 0, lastX)+1, yy])
                end
            end
            T[c+1, r+1] = av1_round2(sacc, r0)
        end
    end
    @inbounds for r in 0:(h - 1)
        p = (y & 1023) + yStep * r
        fi = (p >> 6) & 15
        b = p >> 10
        for c in 0:(w - 1)
            sacc = 0
            for t in 0:7
                sacc += Int(SF[t+1, fi+1, filtV]) * Int(T[c+1, b+t+1])
            end
            pred[c+1, r+1] = av1_round2(sacc, r1)
        end
    end
    nothing
end

"""
The block warp process (7.11.3.5) for the 8x8 block (i8, j8), `shear` the warp's (alpha, beta, gamma, delta) from
av1_setup_shear.
"""
function av1_block_warp!(d::AV1Decoder, wp::AbstractVector{Int}, plane::Int, slot::AV1RefSlot, x::Int, y::Int,
                         i8::Int, j8::Int, w::Int, h::Int, pred::AbstractMatrix{Int32}, shear::NTuple{4,Int})
    s = d.seq
    ref = slot.planes[plane+1]
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    lastX = ((slot.upscaled_width + subX) >> subX) - 1
    lastY = ((slot.frame_height + subY) >> subY) - 1
    srcX = (x + j8 * 8 + 4) << subX
    srcY = (y + i8 * 8 + 4) << subY
    dstX = wp[3] * srcX + wp[4] * srcY + wp[1]
    dstY = wp[5] * srcX + wp[6] * srcY + wp[2]
    alpha, beta, gamma, delta = shear
    x4 = dstX >> subX
    y4 = dstY >> subY
    ix4 = x4 >> 16
    sx4 = x4 & ((1 << 16) - 1)
    iy4 = y4 >> 16
    sy4 = y4 & ((1 << 16) - 1)
    WF = AV1_Warped_Filters
    T = d.warp_interm
    r0 = d.InterRound0
    r1 = d.InterRound1
    # (the horizontal filter's output, which fits in 16 bits (-6015 to 22395 at 12 bits), kept as rows of 8, T[i2 + 5, i1 + 8];
    # both filters in explicit SIMD (av1_simd.jl) for the 8 outputs of a row, in the same 32-bit sums of products of
    # 16-bit values as the scalar code, which is kept for the samples that need clamping and for partial blocks)
    inside = ix4 >= 7 && ix4 + 7 <= lastX
    rh = Int32(r0 == 0 ? 0 : 1 << (r0 - 1))
    pw = pointer(WF)
    stride1 = size(ref, 1)
    GC.@preserve WF ref T begin
        pT = pointer(T)
        @inbounds for i1 in -7:7
            yy = clamp(iy4 + i1, 0, lastY)
            sx = sx4 + beta * i1 + 512 - 4alpha    # output i2 = j - 4 takes the filter column (sx + alpha * j) >> 10, + 64
            if inside
                av1_warp_hrow!(pointer(ref) + 2 * ((ix4 - 7) + yy * stride1), pT + 16 * (i1 + 7), rh, Int32(r0),
                               pw + 16 * ((sx >> 10) + 64), pw + 16 * (((sx + alpha) >> 10) + 64),
                               pw + 16 * (((sx + 2alpha) >> 10) + 64), pw + 16 * (((sx + 3alpha) >> 10) + 64),
                               pw + 16 * (((sx + 4alpha) >> 10) + 64), pw + 16 * (((sx + 5alpha) >> 10) + 64),
                               pw + 16 * (((sx + 6alpha) >> 10) + 64), pw + 16 * (((sx + 7alpha) >> 10) + 64))
            else
                for i2 in -4:3
                    offs = ((sx + alpha * (i2 + 4)) >> 10) + 65
                    sacc = Int32(0)
                    for i3 in 0:7
                        sacc += Int32(WF[i3+1, offs]) * Int32(ref[clamp(ix4 + i2 - 3 + i3, 0, lastX)+1, yy+1])
                    end
                    T[i2+5, i1+8] = ((sacc + rh) >> r0) % Int16
                end
            end
        end
    end
    rv = Int32(1 << (r1 - 1))
    nh = min(4, h - i8 * 8 - 4)
    nw = min(4, w - j8 * 8 - 4)
    if nw == 4 && pred isa StridedMatrix{Int32} && stride(pred, 1) == 1
        ps = stride(pred, 2)
        GC.@preserve WF T pred begin
            pT = pointer(T)
            pp = pointer(pred) + 4 * (j8 * 8 + (i8 * 8) * ps)
            @inbounds for i1 in -4:(nh - 1)
                sy = sy4 + delta * i1 + 512 - 4gamma
                av1_warp_vrow!(pT + 16 * (i1 + 4), pp + 4 * ((i1 + 4) * ps), rv, Int32(r1),
                               pw + 16 * ((sy >> 10) + 64), pw + 16 * (((sy + gamma) >> 10) + 64),
                               pw + 16 * (((sy + 2gamma) >> 10) + 64), pw + 16 * (((sy + 3gamma) >> 10) + 64),
                               pw + 16 * (((sy + 4gamma) >> 10) + 64), pw + 16 * (((sy + 5gamma) >> 10) + 64),
                               pw + 16 * (((sy + 6gamma) >> 10) + 64), pw + 16 * (((sy + 7gamma) >> 10) + 64))
            end
        end
    else
        @inbounds for i1 in -4:(nh - 1), i2 in -4:(nw - 1)
            sy = sy4 + gamma * i2 + delta * i1
            offs = ((sy + 512) >> 10) + 65
            k = i1 + 4
            sacc = Int32(0)
            for t in 1:8
                sacc += Int32(WF[t, offs]) * Int32(T[i2+5, k+t])
            end
            pred[j8*8+i2+5, i8*8+i1+5] = (sacc + rv) >> r1
        end
    end
    nothing
end

"The setup shear process (7.11.3.6): (warpValid, alpha, beta, gamma, delta)."
function av1_setup_shear(wp::AbstractVector{Int})
    alpha0 = clamp(wp[3] - (1 << 16), -32768, 32767)
    beta0 = clamp(wp[4], -32768, 32767)
    divShift, divFactor = av1_resolve_divisor(wp[3])
    v = wp[5] << 16
    gamma0 = clamp(av1_round2signed(v * divFactor, divShift), -32768, 32767)
    w = wp[4] * wp[5]
    delta0 = clamp(wp[6] - av1_round2signed(w * divFactor, divShift) - (1 << 16), -32768, 32767)
    alpha = av1_round2signed(alpha0, 6) << 6
    beta = av1_round2signed(beta0, 6) << 6
    gamma = av1_round2signed(gamma0, 6) << 6
    delta = av1_round2signed(delta0, 6) << 6
    valid = !(4 * abs(alpha) + 7 * abs(beta) >= (1 << 16)) && !(4 * abs(gamma) + 4 * abs(delta) >= (1 << 16))
    valid, alpha, beta, gamma, delta
end

function av1_resolve_divisor(dv::Int)
    n = av1_floorlog2(abs(dv))
    e = abs(dv) - (1 << n)
    f = n > 8 ? av1_round2(e, n - 8) : e << (8 - n)
    divShift = n + 14
    divFactor = dv < 0 ? -Int(AV1_Div_Lut[f+1]) : Int(AV1_Div_Lut[f+1])
    divShift, divFactor
end

"The warp estimation process (7.11.3.8): LocalWarpParams and LocalValid."
function av1_warp_estimation!(d::AV1Decoder)
    A00 = A01 = A11 = 0
    Bx0 = Bx1 = By0 = By1 = 0
    w4 = av1_bw4(d.MiSize)
    h4 = av1_bh4(d.MiSize)
    midY = d.MiRow * 4 + h4 * 2 - 1
    midX = d.MiCol * 4 + w4 * 2 - 1
    suy = midY * 8
    sux = midX * 8
    duy = suy + d.Mv[1]
    dux = sux + d.Mv[2]
    @inline lsp(a, b) = ((a * b) >> 2) + (a + b)
    for i in 1:d.NumSamples
        sy = d.CandList[1, i] - suy
        sx = d.CandList[2, i] - sux
        dy = d.CandList[3, i] - duy
        dx = d.CandList[4, i] - dux
        if abs(sx - dx) < 256 && abs(sy - dy) < 256
            A00 += lsp(sx, sx) + 8
            A01 += lsp(sx, sy) + 4
            A11 += lsp(sy, sy) + 8
            Bx0 += lsp(sx, dx) + 8
            Bx1 += lsp(sy, dx) + 4
            By0 += lsp(sx, dy) + 4
            By1 += lsp(sy, dy) + 8
        end
    end
    det = A00 * A11 - A01 * A01
    d.LocalValid = det != 0
    det == 0 && return nothing
    divShift, divFactor = av1_resolve_divisor(det)
    divShift -= 16
    if divShift < 0
        divFactor = divFactor << (-divShift)
        divShift = 0
    end
    P = d.LocalWarpParams
    dlo = (1 << 16) - (1 << 13) + 1; dhi = (1 << 16) + (1 << 13) - 1
    P[3] = Int(clamp(av1_round2signed(Int128(A11 * Bx0 - A01 * Bx1) * divFactor, divShift), dlo, dhi))
    P[4] = Int(clamp(av1_round2signed(Int128(-A01 * Bx0 + A00 * Bx1) * divFactor, divShift), -(1 << 13) + 1, (1 << 13) - 1))
    P[5] = Int(clamp(av1_round2signed(Int128(A11 * By0 - A01 * By1) * divFactor, divShift), -(1 << 13) + 1, (1 << 13) - 1))
    P[6] = Int(clamp(av1_round2signed(Int128(-A01 * By0 + A00 * By1) * divFactor, divShift), dlo, dhi))
    vx = d.Mv[2] * (1 << 13) - (midX * (P[3] - (1 << 16)) + midY * P[4])
    vy = d.Mv[1] * (1 << 13) - (midX * P[5] + midY * (P[6] - (1 << 16)))
    P[1] = clamp(vx, -(1 << 23), (1 << 23) - 1)
    P[2] = clamp(vy, -(1 << 23), (1 << 23) - 1)
    nothing
end

av1_round2signed(x::Int128, n::Integer) = x >= 0 ? (x + (Int128(1) << (n - 1))) >> n : -((-x + (Int128(1) << (n - 1))) >> n)

av1_obmc_mask(n::Int) = n == 2 ? AV1_Obmc_Mask_2 : n == 4 ? AV1_Obmc_Mask_4 : n == 8 ? AV1_Obmc_Mask_8 :
                        n == 16 ? AV1_Obmc_Mask_16 : AV1_Obmc_Mask_32

"The overlapped motion compensation process (7.11.3.9)."
function av1_overlapped_motion_compensation!(d::AV1Decoder, plane::Int, w::Int, h::Int)
    s = d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    maxv = (1 << s.BitDepth) - 1
    F = d.CurrFrame[plane+1]
    O = d.obmcPred
    if d.AvailU && av1_plane_residual_size(d, d.MiSize, plane) >= AV1_BLOCK_8X8
        w4 = av1_bw4(d.MiSize)
        x4 = d.MiCol
        y4 = d.MiRow
        nCount = 0
        nLimit = min(4, Int(AV1_Mi_Width_Log2[d.MiSize+1]))
        while nCount < nLimit && x4 < min(d.MiCols, d.MiCol + w4)
            candRow = d.MiRow - 1
            candCol = x4 | 1
            candSz = Int(d.MiSizes[candCol+1, candRow+1])
            step4 = clamp(av1_bw4(candSz), 2, 16)
            if d.RefFrames[1, candCol+1, candRow+1] > AV1_INTRA_FRAME
                nCount += 1
                predW = min(w, (step4 * 4) >> subX)
                predH = min(h >> 1, 32 >> subY)
                mask = av1_obmc_mask(predH)
                predX, predY = av1_predict_overlap!(d, plane, candRow, candCol, x4, y4, predW, predH)
                @inbounds for i in 0:(predH - 1), j in 0:(predW - 1)
                    m = Int(mask[i+1])
                    F[predX+j+1, predY+i+1] = av1_round2(m * Int(F[predX+j+1, predY+i+1]) + (64 - m) * Int(O[j+1, i+1]), 6)
                end
            end
            x4 += step4
        end
    end
    if d.AvailL
        h4 = av1_bh4(d.MiSize)
        x4 = d.MiCol
        y4 = d.MiRow
        nCount = 0
        nLimit = min(4, Int(AV1_Mi_Height_Log2[d.MiSize+1]))
        while nCount < nLimit && y4 < min(d.MiRows, d.MiRow + h4)
            candCol = d.MiCol - 1
            candRow = y4 | 1
            candSz = Int(d.MiSizes[candCol+1, candRow+1])
            step4 = clamp(av1_bh4(candSz), 2, 16)
            if d.RefFrames[1, candCol+1, candRow+1] > AV1_INTRA_FRAME
                nCount += 1
                predW = min(w >> 1, 32 >> subX)
                predH = min(h, (step4 * 4) >> subY)
                mask = av1_obmc_mask(predW)
                predX, predY = av1_predict_overlap!(d, plane, candRow, candCol, x4, y4, predW, predH)
                @inbounds for i in 0:(predH - 1), j in 0:(predW - 1)
                    m = Int(mask[j+1])
                    F[predX+j+1, predY+i+1] = av1_round2(m * Int(F[predX+j+1, predY+i+1]) + (64 - m) * Int(O[j+1, i+1]), 6)
                end
            end
            y4 += step4
        end
    end
    nothing
end

function av1_predict_overlap!(d::AV1Decoder, plane::Int, candRow::Int, candCol::Int, x4::Int, y4::Int, predW::Int,
                              predH::Int)
    s = d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    maxv = (1 << s.BitDepth) - 1
    mv0 = Int(d.Mvs[1, 1, candCol+1, candRow+1])
    mv1 = Int(d.Mvs[2, 1, candCol+1, candRow+1])
    slot = av1_ref_slot(d, d.ref_frame_idx[Int(d.RefFrames[1, candCol+1, candRow+1])])
    predX = (x4 * 4) >> subX
    predY = (y4 * 4) >> subY
    startX, startY, stepX, stepY = av1_mv_scaling(d, plane, slot, predX, predY, mv0, mv1)
    O = d.obmcPred
    av1_block_inter_prediction!(d, slot, plane, startX, startY, stepX, stepY, predW, predH, candRow, candCol, O)
    @inbounds for i in 1:predH, j in 1:predW
        O[j, i] = clamp(O[j, i], 0, maxv)
    end
    predX, predY
end

# --- masks (7.11.3.11-7.11.3.15) --------------------------------------------------------------------------------------

const AV1_WEDGE_MASKS = Dict{Int,Array{UInt8,4}}()   # bsize => [j+1, i+1, wedge+1, sign+1], filled when first used
const AV1_WEDGE_LOCK = ReentrantLock()

function av1_wedge_masks(bsize::Int)
    lock(AV1_WEDGE_LOCK) do
        isempty(AV1_WEDGE_MASKS) && av1_init_wedge_masks!()
        AV1_WEDGE_MASKS[bsize]
    end
end

function av1_init_wedge_masks!()
    # MasterMask[dir+1][j+1, i+1] (the specification's MasterMask[dir][i][j])
    M = [zeros(Int, 64, 64) for _ in 1:6]
    WEDGE_HORIZONTAL, WEDGE_VERTICAL, WEDGE_OBLIQUE27, WEDGE_OBLIQUE63, WEDGE_OBLIQUE117, WEDGE_OBLIQUE153 = 0:5
    for j in 0:63
        shift = 16
        for i in 0:2:63
            M[WEDGE_OBLIQUE63+1][j+1, i+1] = AV1_Wedge_Master_Oblique_Even[clamp(j - shift, 0, 63)+1]
            shift -= 1
            M[WEDGE_OBLIQUE63+1][j+1, i+2] = AV1_Wedge_Master_Oblique_Odd[clamp(j - shift, 0, 63)+1]
            M[WEDGE_VERTICAL+1][j+1, i+1] = AV1_Wedge_Master_Vertical[j+1]
            M[WEDGE_VERTICAL+1][j+1, i+2] = AV1_Wedge_Master_Vertical[j+1]
        end
    end
    for i in 0:63, j in 0:63
        msk = M[WEDGE_OBLIQUE63+1][j+1, i+1]
        M[WEDGE_OBLIQUE27+1][i+1, j+1] = msk
        M[WEDGE_OBLIQUE117+1][64-j, i+1] = 64 - msk
        M[WEDGE_OBLIQUE153+1][i+1, 64-j] = 64 - msk
        M[WEDGE_HORIZONTAL+1][i+1, j+1] = M[WEDGE_VERTICAL+1][j+1, i+1]
    end
    for bsize in AV1_BLOCK_8X8:21
        AV1_Wedge_Bits[bsize+1] > 0 || continue
        w = av1_block_width(bsize)
        h = av1_block_height(bsize)
        bw4 = av1_bw4(bsize); bh4 = av1_bh4(bsize)
        shape = bh4 > bw4 ? 0 : bh4 < bw4 ? 1 : 2
        masks = zeros(UInt8, w, h, 16, 2)
        for wedge in 0:15
            dir = Int(AV1_Wedge_Codebook[1, wedge+1, shape+1])
            xoff = 32 - ((Int(AV1_Wedge_Codebook[2, wedge+1, shape+1]) * w) >> 3)
            yoff = 32 - ((Int(AV1_Wedge_Codebook[3, wedge+1, shape+1]) * h) >> 3)
            MM = M[dir+1]
            sm = 0
            for i in 0:(w - 1)
                sm += MM[xoff+i+1, yoff+1]
            end
            for i in 1:(h - 1)
                sm += MM[xoff+1, yoff+i+1]
            end
            avg = (sm + (w + h - 1) ÷ 2) ÷ (w + h - 1)
            flipSign = avg < 32 ? 1 : 0
            for i in 0:(h - 1), j in 0:(w - 1)
                v = MM[xoff+j+1, yoff+i+1]
                masks[j+1, i+1, wedge+1, flipSign+1] = v
                masks[j+1, i+1, wedge+1, (1 - flipSign)+1] = 64 - v
            end
        end
        AV1_WEDGE_MASKS[bsize] = masks
    end
    nothing
end

function av1_wedge_mask!(d::AV1Decoder, w::Int, h::Int)
    masks = av1_wedge_masks(d.MiSize)
    @inbounds for i in 1:h, j in 1:w
        d.Mask[j, i] = masks[j, i, d.wedge_index+1, d.wedge_sign+1]
    end
    nothing
end

function av1_intra_variant_mask!(d::AV1Decoder, w::Int, h::Int)
    sizeScale = 128 ÷ max(h, w)
    m = d.interintra_mode
    @inbounds for i in 0:(h - 1), j in 0:(w - 1)
        d.Mask[j+1, i+1] = m == 1 ? AV1_Ii_Weights_1d[i*sizeScale+1] :
                           m == 2 ? AV1_Ii_Weights_1d[j*sizeScale+1] :
                           m == 3 ? AV1_Ii_Weights_1d[min(i, j)*sizeScale+1] : 32
    end
    nothing
end

function av1_diff_weight_mask!(d::AV1Decoder, w::Int, h::Int)
    sh = (d.seq.BitDepth - 8) + d.InterPostRound
    P = d.preds
    @inbounds for i in 1:h, j in 1:w
        diff = av1_round2(abs(Int(P[j, i, 1]) - Int(P[j, i, 2])), sh)
        m = clamp(38 + diff ÷ 16, 0, 64)
        d.Mask[j, i] = d.mask_type == 1 ? 64 - m : m
    end
    nothing
end

function av1_mask_blend!(d::AV1Decoder, plane::Int, dstX::Int, dstY::Int, w::Int, h::Int)
    s = d.seq
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    maxv = (1 << s.BitDepth) - 1
    F = d.CurrFrame[plane+1]
    P = d.preds
    M = d.Mask
    pr = d.InterPostRound
    full = (subX == 0 && subY == 0) || (d.interintra && !d.wedge_interintra)
    @inbounds for y in 0:(h - 1), x in 0:(w - 1)
        m = if full
            Int(M[x+1, y+1])
        elseif subX == 1 && subY == 0
            av1_round2(Int(M[2x+1, y+1]) + Int(M[2x+2, y+1]), 1)
        else
            av1_round2(Int(M[2x+1, 2y+1]) + Int(M[2x+2, 2y+1]) + Int(M[2x+1, 2y+2]) + Int(M[2x+2, 2y+2]), 2)
        end
        if d.interintra
            pred0 = clamp(av1_round2(Int(P[x+1, y+1, 1]), pr), 0, maxv)
            pred1 = Int(F[dstX+x+1, dstY+y+1])
            F[dstX+x+1, dstY+y+1] = av1_round2(m * pred1 + (64 - m) * pred0, 6)
        else
            F[dstX+x+1, dstY+y+1] = clamp(av1_round2(m * Int(P[x+1, y+1, 1]) + (64 - m) * Int(P[x+1, y+1, 2]), 6 + pr),
                                          0, maxv)
        end
    end
    nothing
end

function av1_distance_weights!(d::AV1Decoder, candRow::Int, candCol::Int)
    h0 = d.OrderHints[Int(d.RefFrames[1, candCol+1, candRow+1])+1]
    h1 = d.OrderHints[Int(d.RefFrames[2, candCol+1, candRow+1])+1]
    dist0 = clamp(abs(av1_get_relative_dist(d, h0, d.OrderHint)), 0, 31)
    dist1 = clamp(abs(av1_get_relative_dist(d, h1, d.OrderHint)), 0, 31)
    d0 = dist1
    d1 = dist0
    order = Int(d0 <= d1)
    if d0 == 0 || d1 == 0
        d.FwdWeight = Int(AV1_Quant_Dist_Lookup[order+1, 4])
        d.BckWeight = Int(AV1_Quant_Dist_Lookup[(1 - order)+1, 4])
    else
        i = 0
        while i < 3
            c0 = Int(AV1_Quant_Dist_Weight[order+1, i+1])
            c1 = Int(AV1_Quant_Dist_Weight[(1 - order)+1, i+1])
            if order == 1
                d0 * c0 > d1 * c1 && break
            else
                d0 * c0 < d1 * c1 && break
            end
            i += 1
        end
        d.FwdWeight = Int(AV1_Quant_Dist_Lookup[order+1, i+1])
        d.BckWeight = Int(AV1_Quant_Dist_Lookup[(1 - order)+1, i+1])
    end
    nothing
end

# --- the end of a frame (7.4, 7.19, 7.20) and sequences ---------------------------------------------------------------

"decode_frame_wrapup for a decoded frame: the filters, the motion field motion vector storage, the reference frame
update, and the frame's picture when it's shown (pushed onto `out`)."
function av1_decode_frame_wrapup!(d::AV1Decoder, out::Vector{AV1Picture}; filters::Bool = true, film_grain::Bool = true)
    s = d.seq
    filters && av1_postprocess!(d)
    if d.segmentation_enabled && !d.segmentation_update_map
        d.SegmentIds = copy(d.PrevSegmentIds)
    end
    if !d.disable_frame_end_update_cdf && d.saved_cdf !== nothing
        d.frame_cdf = d.saved_cdf
    end
    # (a reduced still picture header has no further frames to refer to this one)
    old = Any[]
    if d.refresh_frame_flags != 0 && !s.reduced_still_picture_header
        slot = av1_make_ref_slot(d)
        for i in 0:7
            if ((d.refresh_frame_flags >> i) & 1) == 1
                push!(old, d.refs[i+1])
                d.refs[i+1] = slot
            end
        end
    end
    d.show_frame && push!(out, av1_picture(d; film_grain))
    # the planes no reference slot holds any more (the pictures are copies) are free for the next frames
    av1_pool_give!(d, av1_unreferenced_planes(d, d.CurrFrame))
    for o in old
        o isa AV1RefSlot && av1_pool_give!(d, av1_unreferenced_planes(d, o.planes))
    end
    nothing
end

"The planes of `planes` that no reference slot holds."
function av1_unreferenced_planes(d::AV1Decoder, planes::Vector{Matrix{UInt16}})
    filter(planes) do m
        !any(r -> r isa AV1RefSlot && any(x -> x === m, r.planes), d.refs)
    end
end

function av1_make_ref_slot(d::AV1Decoder)
    s = d.seq
    mc, mr = d.MiCols, d.MiRows
    # the motion field motion vector storage process (7.19): only odd positions are read back
    if d.FrameIsIntra
        mfRefs = fill(Int8(AV1_NONE), 1, 1)
        mfMvs = zeros(Int16, 2, 1, 1)
    else
        mfRefs = fill(Int8(AV1_NONE), mc, mr)
        mfMvs = zeros(Int16, 2, mc, mr)
        for row in 1:2:(mr - 1), col in 1:2:(mc - 1)
            for list in 0:1
                r = Int(d.RefFrames[list+1, col+1, row+1])
                if r > AV1_INTRA_FRAME
                    refIdx = d.ref_frame_idx[r]
                    dist = av1_get_relative_dist(d, av1_ref_order_hint(d, refIdx), d.OrderHint)
                    if dist < 0
                        mvRow = d.Mvs[1, list+1, col+1, row+1]
                        mvCol = d.Mvs[2, list+1, col+1, row+1]
                        if abs(mvRow) <= 4095 && abs(mvCol) <= 4095
                            mfRefs[col+1, row+1] = r
                            mfMvs[1, col+1, row+1] = mvRow
                            mfMvs[2, col+1, row+1] = mvCol
                        end
                    end
                end
            end
        end
    end
    AV1RefSlot(valid = true, frame_id = d.current_frame_id, upscaled_width = d.UpscaledWidth,
               frame_width = d.FrameWidth, frame_height = d.FrameHeight, render_width = d.RenderWidth,
               render_height = d.RenderHeight, mi_cols = mc, mi_rows = mr, frame_type = d.frame_type,
               showable = d.showable_frame, order_hint = d.OrderHint, saved_order_hints = copy(d.OrderHints),
               planes = d.CurrFrame, saved_ref_frames = mfRefs, saved_mvs = mfMvs, gm_params = copy(d.gm_params),
               segment_ids = copy(d.SegmentIds), cdfs = d.frame_cdf, grain = av1_copy_grain(d.film_grain),
               lf_ref_deltas = copy(d.loop_filter_ref_deltas), lf_mode_deltas = copy(d.loop_filter_mode_deltas),
               feature_enabled = copy(d.FeatureEnabled), feature_data = copy(d.FeatureData), bit_depth = s.BitDepth,
               subsampling_x = s.subsampling_x, subsampling_y = s.subsampling_y)
end

"show_existing_frame: output the slot's frame, and for a key frame, the reference frame loading and update processes."
function av1_show_existing_frame!(d::AV1Decoder, out::Vector{AV1Picture}; film_grain::Bool = true)
    slot = av1_ref_slot(d, d.frame_to_show_map_idx)
    if d.frame_type == AV1_KEY_FRAME
        # (loading the slot's state and saving it into every slot: every slot becomes this frame)
        for i in 1:8
            d.refs[i] = slot
        end
    end
    s = d.seq
    push!(out, av1_make_picture(s, slot.planes, slot.upscaled_width, slot.frame_height, slot.grain, film_grain))
    nothing
end
