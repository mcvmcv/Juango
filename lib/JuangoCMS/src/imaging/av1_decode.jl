# AV1 decoding: the OBU syntax, the sequence and frame headers, the symbol decoder and the tile, partition, block and
# coefficient syntax of the AV1 specification (aomedia.org/av1-spec, sections 5 and 8). The reconstruction (prediction
# and inverse transforms) is in av1_recon.jl, inter frames (reference frames, motion vectors and inter prediction) in
# av1_inter.jl, and the loop filter, CDEF, super-resolution and loop restoration in av1_filter.jl. Names follow the
# specification's.

const AV1_BLOCK_4X4 = 0
const AV1_BLOCK_8X8 = 3
const AV1_BLOCK_16X16 = 6
const AV1_BLOCK_64X64 = 12
const AV1_BLOCK_128X128 = 15
const AV1_BLOCK_INVALID = 22

const AV1_PARTITION_NONE = 0
const AV1_PARTITION_HORZ = 1
const AV1_PARTITION_VERT = 2
const AV1_PARTITION_SPLIT = 3
const AV1_PARTITION_HORZ_A = 4
const AV1_PARTITION_HORZ_B = 5
const AV1_PARTITION_VERT_A = 6
const AV1_PARTITION_VERT_B = 7
const AV1_PARTITION_HORZ_4 = 8
const AV1_PARTITION_VERT_4 = 9

const AV1_DC_PRED = 0
const AV1_V_PRED = 1
const AV1_H_PRED = 2
const AV1_D45_PRED = 3
const AV1_D135_PRED = 4
const AV1_D113_PRED = 5
const AV1_D157_PRED = 6
const AV1_D203_PRED = 7
const AV1_D67_PRED = 8
const AV1_SMOOTH_PRED = 9
const AV1_SMOOTH_V_PRED = 10
const AV1_SMOOTH_H_PRED = 11
const AV1_PAETH_PRED = 12
const AV1_UV_CFL_PRED = 13

const AV1_TX_4X4 = 0
const AV1_TX_8X8 = 1
const AV1_TX_16X16 = 2
const AV1_TX_32X32 = 3
const AV1_TX_64X64 = 4
const AV1_TX_16X32 = 9
const AV1_TX_32X16 = 10
const AV1_TX_32X64 = 11
const AV1_TX_64X32 = 12
const AV1_TX_16X64 = 17
const AV1_TX_64X16 = 18

const AV1_DCT_DCT = 0
const AV1_IDTX = 9
const AV1_V_DCT = 10
const AV1_H_DCT = 11
const AV1_V_ADST = 12
const AV1_H_ADST = 13
const AV1_V_FLIPADST = 14
const AV1_H_FLIPADST = 15

const AV1_TX_SET_DCTONLY = 0
const AV1_TX_SET_INTRA_1 = 1
const AV1_TX_SET_INTRA_2 = 2

const AV1_ONLY_4X4 = 0
const AV1_TX_MODE_LARGEST = 1
const AV1_TX_MODE_SELECT = 2

const AV1_RESTORE_NONE = 0
const AV1_RESTORE_WIENER = 1
const AV1_RESTORE_SGRPROJ = 2
const AV1_RESTORE_SWITCHABLE = 3

const AV1_KEY_FRAME = 0
const AV1_INTER_FRAME = 1
const AV1_INTRA_ONLY_FRAME = 2
const AV1_SWITCH_FRAME = 3
const AV1_PRIMARY_REF_NONE = 7

const AV1_OBU_SEQUENCE_HEADER = 1
const AV1_OBU_TEMPORAL_DELIMITER = 2
const AV1_OBU_FRAME_HEADER = 3
const AV1_OBU_TILE_GROUP = 4
const AV1_OBU_METADATA = 5
const AV1_OBU_FRAME = 6
const AV1_OBU_REDUNDANT_FRAME_HEADER = 7
const AV1_OBU_PADDING = 15

@inline av1_bw4(bs::Integer) = Int(AV1_Num_4x4_Blocks_Wide[bs+1])
@inline av1_bh4(bs::Integer) = Int(AV1_Num_4x4_Blocks_High[bs+1])
@inline av1_block_width(bs::Integer) = 4 * av1_bw4(bs)
@inline av1_block_height(bs::Integer) = 4 * av1_bh4(bs)
@inline av1_txw(t::Integer) = Int(AV1_Tx_Width[t+1])
@inline av1_txh(t::Integer) = Int(AV1_Tx_Height[t+1])
@inline av1_txw_log2(t::Integer) = Int(AV1_Tx_Width_Log2[t+1])
@inline av1_txh_log2(t::Integer) = Int(AV1_Tx_Height_Log2[t+1])
@inline av1_round2(x::Integer, n::Integer) = n == 0 ? Int(x) : (Int(x) + (1 << (n - 1))) >> n
@inline av1_round2signed(x::Integer, n::Integer) = x >= 0 ? av1_round2(x, n) : -av1_round2(-x, n)
@inline av1_floorlog2(x::Integer) = 63 - leading_zeros(Int(x))
@inline function av1_ceillog2(x::Integer)
    x < 2 && return 0
    i = 1; p = 2
    while p < x
        i += 1; p <<= 1
    end
    i
end

av1_error(msg) = throw(ImageDecodeError("AV1: " * msg))

# --- the CDFs -------------------------------------------------------------------------------------------------------

"The adaptive CDFs of a tile (the specification's Tile…Cdf arrays): each array's first dimension holds one CDF, its N
values (the last 32768) and the adaptation counter."
mutable struct AV1Cdfs
    intra_frame_y_mode::Array{UInt16,3}
    uv_mode_cfl_not_allowed::Matrix{UInt16}
    uv_mode_cfl_allowed::Matrix{UInt16}
    angle_delta::Matrix{UInt16}
    intrabc::Vector{UInt16}
    txfm_split::Matrix{UInt16}
    partition_w8::Matrix{UInt16}
    partition_w16::Matrix{UInt16}
    partition_w32::Matrix{UInt16}
    partition_w64::Matrix{UInt16}
    partition_w128::Matrix{UInt16}
    segment_id::Matrix{UInt16}
    tx_8x8::Matrix{UInt16}
    tx_16x16::Matrix{UInt16}
    tx_32x32::Matrix{UInt16}
    tx_64x64::Matrix{UInt16}
    filter_intra_mode::Vector{UInt16}
    filter_intra::Matrix{UInt16}
    skip::Matrix{UInt16}
    palette_y_mode::Array{UInt16,3}
    palette_uv_mode::Matrix{UInt16}
    palette_y_size::Matrix{UInt16}
    palette_uv_size::Matrix{UInt16}
    palette_y_color::Vector{Matrix{UInt16}}
    palette_uv_color::Vector{Matrix{UInt16}}
    delta_q::Vector{UInt16}
    delta_lf::Vector{UInt16}
    delta_lf_multi::Matrix{UInt16}
    intra_tx_set1::Array{UInt16,3}
    intra_tx_set2::Array{UInt16,3}
    cfl_sign::Vector{UInt16}
    cfl_alpha::Matrix{UInt16}
    use_wiener::Vector{UInt16}
    use_sgrproj::Vector{UInt16}
    restoration_type::Vector{UInt16}
    inter_tx_set1::Matrix{UInt16}
    inter_tx_set2::Vector{UInt16}
    inter_tx_set3::Matrix{UInt16}
    # (the motion vector CDFs have a last dimension for MvCtx: 1 for inter blocks, 2 for intra block copy)
    mv_joint::Matrix{UInt16}
    mv_class::Array{UInt16,3}
    mv_class0_bit::Array{UInt16,3}
    mv_class0_fr::Array{UInt16,4}
    mv_fr::Array{UInt16,3}
    mv_sign::Array{UInt16,3}
    mv_bit::Array{UInt16,4}
    mv_class0_hp::Array{UInt16,3}
    mv_hp::Array{UInt16,3}
    txb_skip::Array{UInt16,3}
    eob_pt_16::Array{UInt16,3}
    eob_pt_32::Array{UInt16,3}
    eob_pt_64::Array{UInt16,3}
    eob_pt_128::Array{UInt16,3}
    eob_pt_256::Array{UInt16,3}
    eob_pt_512::Matrix{UInt16}
    eob_pt_1024::Matrix{UInt16}
    eob_extra::Array{UInt16,4}
    dc_sign::Array{UInt16,3}
    coeff_base_eob::Array{UInt16,4}
    coeff_base::Array{UInt16,4}
    coeff_br::Array{UInt16,4}
    # inter frames
    y_mode::Matrix{UInt16}
    is_inter::Matrix{UInt16}
    comp_mode::Matrix{UInt16}
    comp_ref_type::Matrix{UInt16}
    uni_comp_ref::Array{UInt16,3}
    comp_ref::Array{UInt16,3}
    comp_bwd_ref::Array{UInt16,3}
    single_ref::Array{UInt16,3}
    compound_mode::Matrix{UInt16}
    new_mv::Matrix{UInt16}
    zero_mv::Matrix{UInt16}
    ref_mv::Matrix{UInt16}
    drl_mode::Matrix{UInt16}
    interintra::Matrix{UInt16}
    interintra_mode::Matrix{UInt16}
    wedge_interintra::Matrix{UInt16}
    wedge_index::Matrix{UInt16}
    use_obmc::Matrix{UInt16}
    motion_mode::Matrix{UInt16}
    compound_type::Matrix{UInt16}
    comp_group_idx::Matrix{UInt16}
    compound_idx::Matrix{UInt16}
    interp_filter::Matrix{UInt16}
    skip_mode::Matrix{UInt16}
    segment_id_predicted::Matrix{UInt16}
end

"The default CDFs for a frame whose base quantizer index is `base_q_idx` (init_non_coeff_cdfs and init_coeff_cdfs)."
function av1_default_cdfs(base_q_idx::Integer)
    q = base_q_idx <= 20 ? 1 : base_q_idx <= 60 ? 2 : base_q_idx <= 120 ? 3 : 4
    AV1Cdfs(
        copy(AV1_Default_Intra_Frame_Y_Mode_Cdf),
        copy(AV1_Default_Uv_Mode_Cfl_Not_Allowed_Cdf),
        copy(AV1_Default_Uv_Mode_Cfl_Allowed_Cdf),
        copy(AV1_Default_Angle_Delta_Cdf),
        copy(AV1_Default_Intrabc_Cdf),
        copy(AV1_Default_Txfm_Split_Cdf),
        copy(AV1_Default_Partition_W8_Cdf), copy(AV1_Default_Partition_W16_Cdf), copy(AV1_Default_Partition_W32_Cdf),
        copy(AV1_Default_Partition_W64_Cdf), copy(AV1_Default_Partition_W128_Cdf),
        copy(AV1_Default_Segment_Id_Cdf),
        copy(AV1_Default_Tx_8x8_Cdf), copy(AV1_Default_Tx_16x16_Cdf), copy(AV1_Default_Tx_32x32_Cdf),
        copy(AV1_Default_Tx_64x64_Cdf),
        copy(AV1_Default_Filter_Intra_Mode_Cdf), copy(AV1_Default_Filter_Intra_Cdf),
        copy(AV1_Default_Skip_Cdf),
        copy(AV1_Default_Palette_Y_Mode_Cdf), copy(AV1_Default_Palette_Uv_Mode_Cdf),
        copy(AV1_Default_Palette_Y_Size_Cdf), copy(AV1_Default_Palette_Uv_Size_Cdf),
        Matrix{UInt16}[copy(AV1_Default_Palette_Size_2_Y_Color_Cdf), copy(AV1_Default_Palette_Size_3_Y_Color_Cdf),
            copy(AV1_Default_Palette_Size_4_Y_Color_Cdf), copy(AV1_Default_Palette_Size_5_Y_Color_Cdf),
            copy(AV1_Default_Palette_Size_6_Y_Color_Cdf), copy(AV1_Default_Palette_Size_7_Y_Color_Cdf),
            copy(AV1_Default_Palette_Size_8_Y_Color_Cdf)],
        Matrix{UInt16}[copy(AV1_Default_Palette_Size_2_Uv_Color_Cdf), copy(AV1_Default_Palette_Size_3_Uv_Color_Cdf),
            copy(AV1_Default_Palette_Size_4_Uv_Color_Cdf), copy(AV1_Default_Palette_Size_5_Uv_Color_Cdf),
            copy(AV1_Default_Palette_Size_6_Uv_Color_Cdf), copy(AV1_Default_Palette_Size_7_Uv_Color_Cdf),
            copy(AV1_Default_Palette_Size_8_Uv_Color_Cdf)],
        copy(AV1_Default_Delta_Q_Cdf), copy(AV1_Default_Delta_Lf_Cdf),
        repeat(AV1_Default_Delta_Lf_Cdf, 1, 4),
        copy(AV1_Default_Intra_Tx_Type_Set1_Cdf), copy(AV1_Default_Intra_Tx_Type_Set2_Cdf),
        copy(AV1_Default_Cfl_Sign_Cdf), copy(AV1_Default_Cfl_Alpha_Cdf),
        copy(AV1_Default_Use_Wiener_Cdf), copy(AV1_Default_Use_Sgrproj_Cdf), copy(AV1_Default_Restoration_Type_Cdf),
        copy(AV1_Default_Inter_Tx_Type_Set1_Cdf), copy(AV1_Default_Inter_Tx_Type_Set2_Cdf),
        copy(AV1_Default_Inter_Tx_Type_Set3_Cdf),
        repeat(AV1_Default_Mv_Joint_Cdf, 1, 2), repeat(AV1_Default_Mv_Class_Cdf, 1, 1, 2),
        repeat(AV1_Default_Mv_Class0_Bit_Cdf, 1, 2, 2),
        repeat(AV1_Default_Mv_Class0_Fr_Cdf, 1, 1, 1, 2), repeat(AV1_Default_Mv_Fr_Cdf, 1, 1, 2),
        repeat(AV1_Default_Mv_Sign_Cdf, 1, 2, 2), repeat(AV1_Default_Mv_Bit_Cdf, 1, 1, 2, 2),
        repeat(AV1_Default_Mv_Class0_Hp_Cdf, 1, 2, 2), repeat(AV1_Default_Mv_Hp_Cdf, 1, 2, 2),
        AV1_Default_Txb_Skip_Cdf[:, :, :, q],
        AV1_Default_Eob_Pt_16_Cdf[:, :, :, q], AV1_Default_Eob_Pt_32_Cdf[:, :, :, q],
        AV1_Default_Eob_Pt_64_Cdf[:, :, :, q], AV1_Default_Eob_Pt_128_Cdf[:, :, :, q],
        AV1_Default_Eob_Pt_256_Cdf[:, :, :, q], AV1_Default_Eob_Pt_512_Cdf[:, :, q],
        AV1_Default_Eob_Pt_1024_Cdf[:, :, q],
        AV1_Default_Eob_Extra_Cdf[:, :, :, :, q],
        AV1_Default_Dc_Sign_Cdf[:, :, :, q],
        AV1_Default_Coeff_Base_Eob_Cdf[:, :, :, :, q],
        AV1_Default_Coeff_Base_Cdf[:, :, :, :, q],
        AV1_Default_Coeff_Br_Cdf[:, :, :, :, q],
        copy(AV1_Default_Y_Mode_Cdf), copy(AV1_Default_Is_Inter_Cdf), copy(AV1_Default_Comp_Mode_Cdf),
        copy(AV1_Default_Comp_Ref_Type_Cdf), copy(AV1_Default_Uni_Comp_Ref_Cdf), copy(AV1_Default_Comp_Ref_Cdf),
        copy(AV1_Default_Comp_Bwd_Ref_Cdf), copy(AV1_Default_Single_Ref_Cdf), copy(AV1_Default_Compound_Mode_Cdf),
        copy(AV1_Default_New_Mv_Cdf), copy(AV1_Default_Zero_Mv_Cdf), copy(AV1_Default_Ref_Mv_Cdf),
        copy(AV1_Default_Drl_Mode_Cdf), copy(AV1_Default_Inter_Intra_Cdf), copy(AV1_Default_Inter_Intra_Mode_Cdf),
        copy(AV1_Default_Wedge_Inter_Intra_Cdf), copy(AV1_Default_Wedge_Index_Cdf), copy(AV1_Default_Use_Obmc_Cdf),
        copy(AV1_Default_Motion_Mode_Cdf), copy(AV1_Default_Compound_Type_Cdf), copy(AV1_Default_Comp_Group_Idx_Cdf),
        copy(AV1_Default_Compound_Idx_Cdf), copy(AV1_Default_Interp_Filter_Cdf), copy(AV1_Default_Skip_Mode_Cdf),
        copy(AV1_Default_Segment_Id_Predicted_Cdf))
end

"A copy of a set of CDFs (save_cdfs and load_cdfs), with the symbol counters zeroed when `zero_counters`."
function av1_copy_cdfs(c::AV1Cdfs; zero_counters::Bool = false)
    vals = map(fieldnames(AV1Cdfs)) do f
        v = getfield(c, f)
        if v isa Vector{Matrix{UInt16}}
            [av1_copy_cdf_array(m, zero_counters) for m in v]
        else
            av1_copy_cdf_array(v, zero_counters)
        end
    end
    AV1Cdfs(vals...)
end
function av1_copy_cdf_array(a::Array{UInt16}, zero_counters::Bool)
    b = copy(a)
    if zero_counters
        n = size(b, 1)
        for i in n:n:length(b)
            b[i] = 0
        end
    end
    b
end

# --- the decoder's state ---------------------------------------------------------------------------------------------

"The sequence header's fields that decoding needs."
Base.@kwdef mutable struct AV1SequenceHeader
    seq_profile::Int = 0
    still_picture::Bool = false
    reduced_still_picture_header::Bool = false
    timing_info_present_flag::Bool = false
    decoder_model_info_present_flag::Bool = false
    equal_picture_interval::Bool = false
    buffer_removal_time_length_minus_1::Int = 0
    frame_presentation_time_length_minus_1::Int = 0
    operating_point_idc::Vector{Int} = Int[]
    decoder_model_present_for_this_op::Vector{Bool} = Bool[]
    frame_width_bits_minus_1::Int = 0
    frame_height_bits_minus_1::Int = 0
    max_frame_width_minus_1::Int = 0
    max_frame_height_minus_1::Int = 0
    frame_id_numbers_present_flag::Bool = false
    delta_frame_id_length_minus_2::Int = 0
    additional_frame_id_length_minus_1::Int = 0
    use_128x128_superblock::Bool = false
    enable_filter_intra::Bool = false
    enable_intra_edge_filter::Bool = false
    enable_interintra_compound::Bool = false
    enable_masked_compound::Bool = false
    enable_warped_motion::Bool = false
    enable_dual_filter::Bool = false
    enable_order_hint::Bool = false
    enable_jnt_comp::Bool = false
    enable_ref_frame_mvs::Bool = false
    OrderHintBits::Int = 0
    seq_force_screen_content_tools::Int = 2
    seq_force_integer_mv::Int = 2
    enable_superres::Bool = false
    enable_cdef::Bool = false
    enable_restoration::Bool = false
    BitDepth::Int = 8
    mono_chrome::Bool = false
    NumPlanes::Int = 3
    color_description_present_flag::Bool = false
    color_primaries::Int = 2
    transfer_characteristics::Int = 2
    matrix_coefficients::Int = 2
    color_range::Int = 0
    subsampling_x::Int = 1
    subsampling_y::Int = 1
    chroma_sample_position::Int = 0
    separate_uv_delta_q::Bool = false
    film_grain_params_present::Bool = false
end

"""
    AV1Picture

A decoded AV1 frame: its planes (Y, then U and V unless monochrome) of `bit_depth`-bit samples, each a matrix indexed
`[x+1, y+1]`, the chroma subsampling and the colour description from the sequence header.
"""
struct AV1Picture
    width::Int
    height::Int
    bit_depth::Int
    subsampling_x::Int
    subsampling_y::Int
    mono_chrome::Bool
    planes::Vector{Matrix{UInt16}}
    color_primaries::Int
    transfer_characteristics::Int
    matrix_coefficients::Int
    color_range::Int
    film_grain::Bool
end

"Everything the decoding of one frame uses: the headers, the symbol decoder, the per-4×4 mode info, the block being
decoded and the frame's samples."
Base.@kwdef mutable struct AV1Decoder
    seq::AV1SequenceHeader = AV1SequenceHeader()
    seen_seq::Bool = false
    seen_frame_header::Bool = false
    # bit reader
    data::Vector{UInt8} = UInt8[]
    bitpos::Int = 0
    # frame header
    frame_type::Int = 0
    show_frame::Bool = true
    showable_frame::Bool = false
    error_resilient_mode::Bool = true
    disable_cdf_update::Bool = false
    allow_screen_content_tools::Bool = false
    force_integer_mv::Bool = true
    frame_size_override_flag::Bool = false
    FrameWidth::Int = 0
    FrameHeight::Int = 0
    UpscaledWidth::Int = 0
    RenderWidth::Int = 0
    RenderHeight::Int = 0
    use_superres::Bool = false
    SuperresDenom::Int = 8
    MiCols::Int = 0
    MiRows::Int = 0
    allow_intrabc::Bool = false
    disable_frame_end_update_cdf::Bool = true
    TileCols::Int = 1
    TileRows::Int = 1
    TileColsLog2::Int = 0
    TileRowsLog2::Int = 0
    MiColStarts::Vector{Int} = Int[]
    MiRowStarts::Vector{Int} = Int[]
    context_update_tile_id::Int = 0
    TileSizeBytes::Int = 4
    base_q_idx::Int = 0
    DeltaQYDc::Int = 0
    DeltaQUDc::Int = 0
    DeltaQUAc::Int = 0
    DeltaQVDc::Int = 0
    DeltaQVAc::Int = 0
    using_qmatrix::Bool = false
    qm_y::Int = 15
    qm_u::Int = 15
    qm_v::Int = 15
    segmentation_enabled::Bool = false
    FeatureEnabled::Matrix{Bool} = zeros(Bool, 8, 8)    # [feature+1, segment+1]
    FeatureData::Matrix{Int} = zeros(Int, 8, 8)
    SegIdPreSkip::Bool = false
    LastActiveSegId::Int = 0
    delta_q_present::Bool = false
    delta_q_res::Int = 0
    delta_lf_present::Bool = false
    delta_lf_res::Int = 0
    delta_lf_multi::Bool = false
    CodedLossless::Bool = false
    AllLossless::Bool = false
    LosslessArray::Vector{Bool} = zeros(Bool, 8)
    SegQMLevel::Matrix{Int} = fill(15, 3, 8)            # [plane+1, segment+1]
    loop_filter_level::Vector{Int} = zeros(Int, 4)
    loop_filter_sharpness::Int = 0
    loop_filter_delta_enabled::Bool = false
    loop_filter_ref_deltas::Vector{Int} = [1, 0, 0, 0, -1, 0, -1, -1]
    loop_filter_mode_deltas::Vector{Int} = [0, 0]
    cdef_damping::Int = 3
    cdef_bits::Int = 0
    cdef_y_pri_strength::Vector{Int} = zeros(Int, 8)
    cdef_y_sec_strength::Vector{Int} = zeros(Int, 8)
    cdef_uv_pri_strength::Vector{Int} = zeros(Int, 8)
    cdef_uv_sec_strength::Vector{Int} = zeros(Int, 8)
    FrameRestorationType::Vector{Int} = zeros(Int, 3)
    LoopRestorationSize::Vector{Int} = fill(64, 3)
    UsesLr::Bool = false
    TxMode::Int = 0
    reduced_tx_set::Bool = false
    film_grain_apply::Bool = false
    film_grain::AV1FilmGrainParams = AV1FilmGrainParams()
    # inter frames
    show_existing_frame::Bool = false
    frame_to_show_map_idx::Int = 0
    FrameIsIntra::Bool = true
    current_frame_id::Int = 0
    OrderHint::Int = 0
    OrderHints::Vector{Int} = zeros(Int, 8)          # [refFrame+1]
    RefFrameSignBias::Vector{Int} = zeros(Int, 8)    # [refFrame+1]
    ref_frame_idx::Vector{Int} = zeros(Int, 7)       # [refFrame - LAST_FRAME + 1]
    primary_ref_frame::Int = 7
    refresh_frame_flags::Int = 0
    allow_high_precision_mv::Bool = false
    interpolation_filter::Int = 0
    is_motion_mode_switchable::Bool = false
    use_ref_frame_mvs::Bool = false
    reference_select::Bool = false
    skip_mode_present::Bool = false
    SkipModeFrame::Vector{Int} = zeros(Int, 2)
    allow_warped_motion::Bool = false
    GmType::Vector{Int} = zeros(Int, 8)              # [refFrame+1]
    gm_params::Matrix{Int} = av1_default_gm_params() # [i+1, refFrame+1]
    PrevGmParams::Matrix{Int} = av1_default_gm_params()
    segmentation_update_map::Bool = true
    segmentation_temporal_update::Bool = false
    refs::Vector{Any} = Any[nothing for _ in 1:8]   # the reference slots: AV1RefSlot or nothing
    frame_cdf::Any = nothing                         # the frame's CDFs (AV1Cdfs), each tile starts from a copy
    saved_cdf::Any = nothing                         # the CDFs at the end of tile context_update_tile_id
    # symbol decoder
    # (SymbolValue is a window with the spec's value in its top 16 bits: see av1_init_symbol)
    SymbolValue::UInt64 = 0
    SymbolRange::Int = 0
    SymbolBits::Int = 0
    SymbolPos::Int = 0     # the next byte to read into SymbolValue (0-based)
    symbol_end::Int = 0
    cdf::AV1Cdfs = av1_default_cdfs(0)
    # tile
    MiRowStart::Int = 0
    MiRowEnd::Int = 0
    MiColStart::Int = 0
    MiColEnd::Int = 0
    CurrentQIndex::Int = 0
    DeltaLF::Vector{Int} = zeros(Int, 4)
    ReadDeltas::Bool = false
    RefSgrXqd::Matrix{Int} = zeros(Int, 2, 3)           # [pass+1, plane+1]
    RefLrWiener::Array{Int,3} = zeros(Int, 3, 2, 3)     # [coeff+1, pass+1, plane+1]
    # per 4x4 (mode info) arrays, indexed [col+1, row+1]
    YModes::Matrix{UInt8} = zeros(UInt8, 0, 0)
    UVModes::Matrix{UInt8} = zeros(UInt8, 0, 0)
    IsInters::Matrix{Bool} = zeros(Bool, 0, 0)
    Skips::Matrix{Bool} = zeros(Bool, 0, 0)
    TxSizes::Matrix{UInt8} = zeros(UInt8, 0, 0)
    InterTxSizes::Matrix{UInt8} = zeros(UInt8, 0, 0)
    MiSizes::Matrix{UInt8} = zeros(UInt8, 0, 0)
    SegmentIds::Matrix{UInt8} = zeros(UInt8, 0, 0)
    PaletteSizes::Array{UInt8,3} = zeros(UInt8, 0, 0, 0)       # [col+1, row+1, plane+1]
    PaletteColors::Array{UInt16,4} = zeros(UInt16, 0, 0, 0, 0) # [i+1, col+1, row+1, plane+1]
    DeltaLFs::Array{Int8,3} = zeros(Int8, 0, 0, 0)             # [i+1, col+1, row+1]
    TxTypes::Matrix{UInt8} = zeros(UInt8, 0, 0)
    Mvs::Array{Int16,4} = zeros(Int16, 0, 0, 0, 0)             # [comp+1, list+1, col+1, row+1]
    RefFrames::Array{Int8,3} = zeros(Int8, 0, 0, 0)            # [list+1, col+1, row+1]; AV1_NOT_WRITTEN until decoded
    InterpFilters::Array{UInt8,3} = zeros(UInt8, 0, 0, 0)      # [dir+1, col+1, row+1]
    CompGroupIdxs::Matrix{UInt8} = zeros(UInt8, 0, 0)
    CompoundIdxs::Matrix{UInt8} = zeros(UInt8, 0, 0)
    SkipModes::Matrix{Bool} = zeros(Bool, 0, 0)
    PrevSegmentIds::Matrix{UInt8} = zeros(UInt8, 0, 0)
    AboveSegPredContext::Vector{UInt8} = UInt8[]
    LeftSegPredContext::Vector{UInt8} = UInt8[]
    MotionFieldMvs::Array{Int16,4} = zeros(Int16, 0, 0, 0, 0)  # [comp+1, ref, x8+1, y8+1] for ref = LAST_FRAME..ALTREF_FRAME
    cdef_idx::Matrix{Int8} = zeros(Int8, 0, 0)
    LoopfilterTxSizes::Array{UInt8,3} = zeros(UInt8, 0, 0, 0)  # [col+1, row+1, plane+1], in the plane's 4x4 units
    AboveLevelContext::Matrix{UInt8} = zeros(UInt8, 0, 0)      # [x4+1, plane+1]
    AboveDcContext::Matrix{UInt8} = zeros(UInt8, 0, 0)
    LeftLevelContext::Matrix{UInt8} = zeros(UInt8, 0, 0)
    LeftDcContext::Matrix{UInt8} = zeros(UInt8, 0, 0)
    BlockDecoded::Array{Bool,3} = zeros(Bool, 35, 35, 3)       # [x+2, y+2, plane+1]
    LrType::Vector{Matrix{UInt8}} = Matrix{UInt8}[]            # per plane [unitCol+1, unitRow+1]
    LrWiener::Vector{Array{Int16,4}} = Array{Int16,4}[]        # per plane [coeff+1, pass+1, unitCol+1, unitRow+1]
    LrSgrSet::Vector{Matrix{UInt8}} = Matrix{UInt8}[]
    LrSgrXqd::Vector{Array{Int16,3}} = Array{Int16,3}[]        # per plane [i+1, unitCol+1, unitRow+1]
    # the block being decoded
    MiRow::Int = 0
    MiCol::Int = 0
    MiSize::Int = 0
    HasChroma::Bool = false
    AvailU::Bool = false
    AvailL::Bool = false
    AvailUChroma::Bool = false
    AvailLChroma::Bool = false
    skip::Bool = false
    segment_id::Int = 0
    Lossless::Bool = false
    is_inter::Bool = false
    use_intrabc::Bool = false
    YMode::Int = 0
    UVMode::Int = 0
    AngleDeltaY::Int = 0
    AngleDeltaUV::Int = 0
    CflAlphaU::Int = 0
    CflAlphaV::Int = 0
    use_filter_intra::Bool = false
    filter_intra_mode::Int = 0
    PaletteSizeY::Int = 0
    PaletteSizeUV::Int = 0
    palette_colors_y::Vector{Int} = zeros(Int, 8)
    palette_colors_u::Vector{Int} = zeros(Int, 8)
    palette_colors_v::Vector{Int} = zeros(Int, 8)
    PaletteCache::Vector{Int} = zeros(Int, 16)
    ColorMapY::Matrix{UInt8} = zeros(UInt8, 64, 64)    # [col+1, row+1]
    ColorMapUV::Matrix{UInt8} = zeros(UInt8, 64, 64)
    ColorOrder::Vector{Int} = zeros(Int, 8)
    ColorScores::Vector{Int} = zeros(Int, 8)
    ColorContextHash::Int = 0
    TxSize::Int = 0
    Mv::Vector{Int} = zeros(Int, 4)                     # [comp + 2 list + 1]
    MaxLumaW::Int = 0
    MaxLumaH::Int = 0
    PlaneTxType::Int = 0
    Quant::Vector{Int32} = zeros(Int32, 1024)
    Levels::Vector{UInt8} = zeros(UInt8, 36 * 36)   # a transform block's levels (at most 15) with 4 columns and rows of zeros after
    Dequant::Matrix{Int32} = zeros(Int32, 64, 64)       # [i+1, j+1] (a row's coefficients down a column)
    Residual::Matrix{Int32} = zeros(Int32, 64, 64)      # [j+1, i+1]
    T::Vector{Int} = zeros(Int, 64)
    copyT::Vector{Int} = zeros(Int, 64)
    AboveRow::Vector{Int} = zeros(Int, 290)             # index i+17 for i = -16..
    LeftCol::Vector{Int} = zeros(Int, 290)
    edge::Vector{Int} = zeros(Int, 290)
    pred::Matrix{Int} = zeros(Int, 64, 64)              # [j+1, i+1]
    # intra block copy
    RefStackMv::Matrix{Int} = zeros(Int, 2, 10)     # [comp+1, idx+1]
    WeightStack::Vector{Int} = zeros(Int, 10)
    FoundMatch::Bool = false
    RefWritten::Matrix{Bool} = zeros(Bool, 0, 0)
    NumMvFound::Int = 0
    NewMvCount::Int = 0
    # inter blocks
    RefFrame::Vector{Int} = [0, -1]
    skip_mode::Bool = false
    comp_group_idx::Int = 0
    compound_idx::Int = 1
    compound_type::Int = 2
    interintra::Bool = false
    interintra_mode::Int = 0
    wedge_interintra::Bool = false
    wedge_index::Int = 0
    wedge_sign::Int = 0
    mask_type::Int = 0
    motion_mode::Int = 0
    interp_filter::Vector{Int} = zeros(Int, 2)
    IsInterIntra::Bool = false
    LeftRefFrame::Vector{Int} = [0, -1]
    AboveRefFrame::Vector{Int} = [0, -1]
    LeftIntra::Bool = true
    AboveIntra::Bool = true
    LeftSingle::Bool = true
    AboveSingle::Bool = true
    PredMv::Vector{Int} = zeros(Int, 4)
    RefMvIdx::Int = 0
    StackMv::Array{Int,3} = zeros(Int, 2, 2, 9)        # RefStackMv [comp+1, list+1, idx+1]
    GlobalMvs::Matrix{Int} = zeros(Int, 2, 2)           # [comp+1, list+1]
    ZeroMvContext::Int = 0
    NewMvContext::Int = 0
    RefMvContext::Int = 0
    CloseMatches::Int = 0
    TotalMatches::Int = 0
    DrlCtxStack::Vector{Int} = zeros(Int, 9)
    RefIdCount::Vector{Int} = zeros(Int, 2)
    RefDiffCount::Vector{Int} = zeros(Int, 2)
    RefIdMvs::Array{Int,3} = zeros(Int, 2, 2, 2)        # [comp+1, idx+1, list+1]
    RefDiffMvs::Array{Int,3} = zeros(Int, 2, 2, 2)
    NumSamples::Int = 0
    NumSamplesScanned::Int = 0
    CandList::Matrix{Int} = zeros(Int, 4, 8)
    LocalWarpParams::Vector{Int} = zeros(Int, 6)
    LocalValid::Bool = false
    InterRound0::Int = 3
    InterRound1::Int = 11
    InterPostRound::Int = 0
    FwdWeight::Int = 0
    BckWeight::Int = 0
    preds::Array{Int32,3} = zeros(Int32, 128, 128, 2)   # [j+1, i+1, list+1]
    Mask::Matrix{Int32} = zeros(Int32, 128, 128)        # [j+1, i+1]
    obmcPred::Matrix{Int32} = zeros(Int32, 128, 128)
    interm::Matrix{Int32} = zeros(Int32, 128, 272)      # [c+1, r+1]
    warp_interm::Matrix{Int16} = zeros(Int16, 15, 8)    # the block warp's horizontal filter output [i1+8, i2+5]
    # the frame: per plane [x+1, y+1]
    CurrFrame::Vector{Matrix{UInt16}} = Matrix{UInt16}[]
    # planes no frame refers to any more, for the next frames (av1_pool_plane), and loop restoration's buffers
    plane_pool::Vector{Matrix{UInt16}} = Matrix{UInt16}[]
    lr_bufs::Vector{Matrix{Int32}} = Matrix{Int32}[]
    lr_scratch::Vector{Any} = Any[]
end

av1_default_gm_params() = repeat([0, 0, 1 << 16, 0, 0, 1 << 16], 1, 8)

# --- bit reading -----------------------------------------------------------------------------------------------------

@inline function av1_f(d::AV1Decoder, n::Integer)
    x = 0
    data = d.data
    p = d.bitpos
    byte = p >> 3
    if n <= 56 && byte + 8 <= length(data)
        # eight bytes at once, big-endian
        @inbounds w = (UInt64(data[byte+1]) << 56) | (UInt64(data[byte+2]) << 48) | (UInt64(data[byte+3]) << 40) |
                      (UInt64(data[byte+4]) << 32) | (UInt64(data[byte+5]) << 24) | (UInt64(data[byte+6]) << 16) |
                      (UInt64(data[byte+7]) << 8) | UInt64(data[byte+8])
        d.bitpos = p + n
        n == 0 && return 0
        return Int((w << (p & 7)) >> (64 - n))
    end
    for _ in 1:n
        byte = p >> 3
        byte < length(data) || av1_error("unexpected end of data")
        x = (x << 1) | ((data[byte+1] >> (7 - (p & 7))) & 1)
        p += 1
    end
    d.bitpos = p
    x
end
function av1_su(d::AV1Decoder, n::Integer)
    v = av1_f(d, n)
    m = 1 << (n - 1)
    (v & m) != 0 ? v - 2m : v
end
function av1_ns(d::AV1Decoder, n::Integer)
    w = av1_floorlog2(n) + 1
    m = (1 << w) - n
    v = av1_f(d, w - 1)
    v < m && return v
    (v << 1) - m + av1_f(d, 1)
end
function av1_leb128(d::AV1Decoder)
    v = 0
    for i in 0:7
        b = av1_f(d, 8)
        v |= (b & 0x7f) << (7i)
        b & 0x80 == 0 && break
    end
    v
end
av1_byte_alignment(d::AV1Decoder) = (d.bitpos = (d.bitpos + 7) & ~7; nothing)

# --- the symbol decoder (8.2) ----------------------------------------------------------------------------------------

function av1_init_symbol(d::AV1Decoder, sz::Integer)
    sz >= 1 || av1_error("empty tile")
    d.symbol_end = d.bitpos + 8sz
    # The spec's SymbolValue is the first 15 bits, inverted, and each renormalization by `bits` shifts the next `bits`
    # in, inverted (zeros past the tile's end, inverted to ones). Here SymbolValue is a 64-bit window: the spec's value
    # in its top 16 bits, then the next SymbolBits bits, inverted, then zeros; renormalizing shifts it left and lowers
    # SymbolBits, and whole bytes are read in when fewer than 16 are left.
    d.SymbolPos = d.bitpos >> 3
    d.SymbolValue = UInt64(0)
    d.SymbolBits = -15
    d.SymbolRange = 1 << 15
    av1_symbol_refill!(d)
    nothing
end

"Read whole bytes (inverted) into the symbol decoder's window `D` (`k` bits valid below its top 16), up to 40; returns
(D, k, pos)."
@inline function av1_symbol_fill(data::Vector{UInt8}, stop::Int, D::UInt64, k::Int, pos::Int)
    @inbounds while k <= 32
        b = pos < stop ? data[pos+1] : 0x00
        D |= UInt64(~b) << ((40 - k) & 63)
        pos += 1
        k += 8
    end
    (D, k, pos)
end
@inline function av1_symbol_refill!(d::AV1Decoder)
    d.SymbolValue, d.SymbolBits, d.SymbolPos = av1_symbol_fill(d.data, d.symbol_end >> 3, d.SymbolValue, d.SymbolBits, d.SymbolPos)
    nothing
end

"""
read_symbol on the symbol decoder's state in locals (SymbolRange, SymbolValue, SymbolBits, SymbolPos as `rng`, `D`,
`k`, `pos`; `stop` the tile's end byte): decodes a symbol with the `n`-symbol CDF at `cdf[off:off+n]`, adapts it when
`upd`, and returns (symbol, rng, D, k, pos).
"""
@inline function av1_symbol_core(data::Vector{UInt8}, stop::Int, rng::Int, D::UInt64, k::Int, pos::Int, cdf::Array{UInt16},
                                 off::Int, n::Int, upd::Bool)
    r8 = rng >> 8
    val = Int(D >> 48)
    if n <= 4
        # without branches: the bounds fall with the symbol (the last is 0), so the symbol is the number above val
        symbol = 0
        prev = rng
        cur = 0
        @inbounds for i in 0:(n - 2)
            ci = ((r8 * ((32768 - Int(cdf[off+i])) >> 6)) >> 1) + 4 * (n - i - 1)
            lt = val < ci
            symbol += lt
            prev = ifelse(lt, ci, prev)
            cur = ifelse(lt, cur, max(cur, ci))
        end
    else
        symbol = -1
        prev = rng
        cur = rng
        @inbounds while true
            symbol += 1
            prev = cur
            f = 32768 - Int(cdf[off+symbol])
            cur = ((r8 * (f >> 6)) >> 1) + 4 * (n - symbol - 1)
            val < cur || break
        end
    end
    rng = prev - cur
    bits = leading_zeros(rng) - 48
    D = (D - (UInt64(cur) << 48)) << (bits & 63)
    rng <<= bits & 63
    k -= bits
    k < 16 && ((D, k, pos) = av1_symbol_fill(data, stop, D, k, pos))
    if upd
        @inbounds begin
            cnt = Int(cdf[off+n])
            rate = 3 + (cnt > 15) + (cnt > 31) + min(av1_floorlog2(n), 2)
            for i in 0:(n - 2)
                c = Int(cdf[off+i])
                cdf[off+i] = ifelse(i >= symbol, c + ((32768 - c) >> rate), c - (c >> rate)) % UInt16
            end
            cdf[off+n] = (cnt + (cnt < 32)) % UInt16
        end
    end
    (symbol, rng, D, k, pos)
end

"read_bool on the symbol decoder's state in locals, as av1_symbol_core: returns (bit, rng, D, k, pos)."
@inline function av1_bool_core(data::Vector{UInt8}, stop::Int, rng::Int, D::UInt64, k::Int, pos::Int)
    # (read_symbol with the CDF {16384, 32768}, written out)
    cur = (((rng >> 8) * (16384 >> 6)) >> 1) + 4
    lt = Int(D >> 48) < cur
    symbol = Int(lt)
    D = ifelse(lt, D, D - (UInt64(cur) << 48))
    rng = ifelse(lt, cur, rng - cur)
    bits = leading_zeros(rng) - 48
    D <<= bits & 63
    rng <<= bits & 63
    k -= bits
    k < 16 && ((D, k, pos) = av1_symbol_fill(data, stop, D, k, pos))
    (symbol, rng, D, k, pos)
end

"read_symbol: decode a symbol with the `n`-symbol CDF at `cdf[off:off+n]` (values, then the counter), and adapt it."
@inline function av1_read_symbol(d::AV1Decoder, cdf::Array{UInt16}, off::Int, n::Int)
    symbol, d.SymbolRange, d.SymbolValue, d.SymbolBits, d.SymbolPos =
        av1_symbol_core(d.data, d.symbol_end >> 3, d.SymbolRange, d.SymbolValue, d.SymbolBits, d.SymbolPos, cdf, off, n,
                        !d.disable_cdf_update)
    symbol
end
@inline av1_sym(d::AV1Decoder, cdf::Vector{UInt16}, n::Int) = av1_read_symbol(d, cdf, 1, n)
@inline av1_sym(d::AV1Decoder, cdf::Array{UInt16}, n::Int, i::Int) = av1_read_symbol(d, cdf, (i - 1) * size(cdf, 1) + 1, n)
@inline av1_sym(d::AV1Decoder, cdf::Array{UInt16}, n::Int, i::Int, j::Int) =
    av1_read_symbol(d, cdf, ((j - 1) * size(cdf, 2) + (i - 1)) * size(cdf, 1) + 1, n)
@inline av1_sym(d::AV1Decoder, cdf::Array{UInt16}, n::Int, i::Int, j::Int, k::Int) =
    av1_read_symbol(d, cdf, (((k - 1) * size(cdf, 3) + (j - 1)) * size(cdf, 2) + (i - 1)) * size(cdf, 1) + 1, n)

"read_bool: an equiprobable bit (with a fresh CDF each time)."
@inline function av1_read_bool(d::AV1Decoder)
    symbol, d.SymbolRange, d.SymbolValue, d.SymbolBits, d.SymbolPos =
        av1_bool_core(d.data, d.symbol_end >> 3, d.SymbolRange, d.SymbolValue, d.SymbolBits, d.SymbolPos)
    symbol
end
function av1_read_literal(d::AV1Decoder, n::Integer)
    x = 0
    for _ in 1:n
        x = 2x + av1_read_bool(d)
    end
    x
end
"NS(n): a uniformly distributed value below n, with read_literal."
function av1_read_ns_symbol(d::AV1Decoder, n::Integer)
    w = av1_floorlog2(n) + 1
    m = (1 << w) - n
    v = av1_read_literal(d, w - 1)
    v < m && return v
    (v << 1) - m + av1_read_literal(d, 1)
end

function av1_exit_symbol(d::AV1Decoder)
    d.bitpos = d.symbol_end
    nothing
end

# --- the sequence header (5.5) ---------------------------------------------------------------------------------------

function av1_sequence_header!(d::AV1Decoder)
    s = AV1SequenceHeader()
    s.seq_profile = av1_f(d, 3)
    s.seq_profile <= 2 || av1_error("unknown profile $(s.seq_profile)")
    s.still_picture = av1_f(d, 1) == 1
    s.reduced_still_picture_header = av1_f(d, 1) == 1
    if s.reduced_still_picture_header
        push!(s.operating_point_idc, 0)
        av1_f(d, 5)   # seq_level_idx[0]
        push!(s.decoder_model_present_for_this_op, false)
    else
        s.timing_info_present_flag = av1_f(d, 1) == 1
        if s.timing_info_present_flag
            av1_f(d, 32); av1_f(d, 32)
            s.equal_picture_interval = av1_f(d, 1) == 1
            if s.equal_picture_interval
                # uvlc()
                lz = 0
                while av1_f(d, 1) == 0
                    lz += 1
                    lz >= 32 && break
                end
                lz < 32 && av1_f(d, lz)
            end
            s.decoder_model_info_present_flag = av1_f(d, 1) == 1
            if s.decoder_model_info_present_flag
                buffer_delay_length_minus_1 = av1_f(d, 5)
                av1_f(d, 32)
                s.buffer_removal_time_length_minus_1 = av1_f(d, 5)
                s.frame_presentation_time_length_minus_1 = av1_f(d, 5)
            end
        end
        initial_display_delay_present_flag = av1_f(d, 1) == 1
        cnt = av1_f(d, 5) + 1
        for _ in 1:cnt
            push!(s.operating_point_idc, av1_f(d, 12))
            seq_level_idx = av1_f(d, 5)
            seq_level_idx > 7 && av1_f(d, 1)
            present = false
            if s.decoder_model_info_present_flag
                present = av1_f(d, 1) == 1
                if present
                    n = buffer_delay_length_minus_1 + 1
                    av1_f(d, n); av1_f(d, n); av1_f(d, 1)
                end
            end
            push!(s.decoder_model_present_for_this_op, present)
            if initial_display_delay_present_flag
                av1_f(d, 1) == 1 && av1_f(d, 4)
            end
        end
    end
    s.frame_width_bits_minus_1 = av1_f(d, 4)
    s.frame_height_bits_minus_1 = av1_f(d, 4)
    s.max_frame_width_minus_1 = av1_f(d, s.frame_width_bits_minus_1 + 1)
    s.max_frame_height_minus_1 = av1_f(d, s.frame_height_bits_minus_1 + 1)
    s.frame_id_numbers_present_flag = s.reduced_still_picture_header ? false : av1_f(d, 1) == 1
    if s.frame_id_numbers_present_flag
        s.delta_frame_id_length_minus_2 = av1_f(d, 4)
        s.additional_frame_id_length_minus_1 = av1_f(d, 3)
    end
    s.use_128x128_superblock = av1_f(d, 1) == 1
    s.enable_filter_intra = av1_f(d, 1) == 1
    s.enable_intra_edge_filter = av1_f(d, 1) == 1
    if s.reduced_still_picture_header
        s.seq_force_screen_content_tools = 2
        s.seq_force_integer_mv = 2
        s.OrderHintBits = 0
    else
        s.enable_interintra_compound = av1_f(d, 1) == 1
        s.enable_masked_compound = av1_f(d, 1) == 1
        s.enable_warped_motion = av1_f(d, 1) == 1
        s.enable_dual_filter = av1_f(d, 1) == 1
        s.enable_order_hint = av1_f(d, 1) == 1
        if s.enable_order_hint
            s.enable_jnt_comp = av1_f(d, 1) == 1
            s.enable_ref_frame_mvs = av1_f(d, 1) == 1
        end
        seq_choose_screen_content_tools = av1_f(d, 1) == 1
        s.seq_force_screen_content_tools = seq_choose_screen_content_tools ? 2 : av1_f(d, 1)
        if s.seq_force_screen_content_tools > 0
            s.seq_force_integer_mv = av1_f(d, 1) == 1 ? 2 : av1_f(d, 1)
        else
            s.seq_force_integer_mv = 2
        end
        s.OrderHintBits = s.enable_order_hint ? av1_f(d, 3) + 1 : 0
    end
    s.enable_superres = av1_f(d, 1) == 1
    s.enable_cdef = av1_f(d, 1) == 1
    s.enable_restoration = av1_f(d, 1) == 1
    # color_config()
    high_bitdepth = av1_f(d, 1) == 1
    if s.seq_profile == 2 && high_bitdepth
        s.BitDepth = av1_f(d, 1) == 1 ? 12 : 10
    else
        s.BitDepth = high_bitdepth ? 10 : 8
    end
    s.mono_chrome = s.seq_profile == 1 ? false : av1_f(d, 1) == 1
    s.NumPlanes = s.mono_chrome ? 1 : 3
    s.color_description_present_flag = av1_f(d, 1) == 1
    if s.color_description_present_flag
        s.color_primaries = av1_f(d, 8)
        s.transfer_characteristics = av1_f(d, 8)
        s.matrix_coefficients = av1_f(d, 8)
    end
    if s.mono_chrome
        s.color_range = av1_f(d, 1)
        s.subsampling_x = 1; s.subsampling_y = 1
        s.separate_uv_delta_q = false
    else
        if s.color_primaries == 1 && s.transfer_characteristics == 13 && s.matrix_coefficients == 0
            s.color_range = 1
            s.subsampling_x = 0; s.subsampling_y = 0
        else
            s.color_range = av1_f(d, 1)
            if s.seq_profile == 0
                s.subsampling_x = 1; s.subsampling_y = 1
            elseif s.seq_profile == 1
                s.subsampling_x = 0; s.subsampling_y = 0
            else
                if s.BitDepth == 12
                    s.subsampling_x = av1_f(d, 1)
                    s.subsampling_y = s.subsampling_x == 1 ? av1_f(d, 1) : 0
                else
                    s.subsampling_x = 1; s.subsampling_y = 0
                end
            end
            if s.subsampling_x == 1 && s.subsampling_y == 1
                s.chroma_sample_position = av1_f(d, 2)
            end
        end
        s.separate_uv_delta_q = av1_f(d, 1) == 1
    end
    s.film_grain_params_present = av1_f(d, 1) == 1
    d.seq = s
    nothing
end

# --- the frame header (5.9), for key and intra-only frames ----------------------------------------------------------

function av1_superres_params!(d::AV1Decoder)
    d.use_superres = d.seq.enable_superres ? av1_f(d, 1) == 1 : false
    d.SuperresDenom = d.use_superres ? av1_f(d, 3) + 9 : 8
    d.UpscaledWidth = d.FrameWidth
    d.FrameWidth = (d.UpscaledWidth * 8 + (d.SuperresDenom ÷ 2)) ÷ d.SuperresDenom
    nothing
end

function av1_frame_size!(d::AV1Decoder)
    s = d.seq
    if d.frame_size_override_flag
        d.FrameWidth = av1_f(d, s.frame_width_bits_minus_1 + 1) + 1
        d.FrameHeight = av1_f(d, s.frame_height_bits_minus_1 + 1) + 1
    else
        d.FrameWidth = s.max_frame_width_minus_1 + 1
        d.FrameHeight = s.max_frame_height_minus_1 + 1
    end
    av1_superres_params!(d)
    d.MiCols = 2 * ((d.FrameWidth + 7) >> 3)
    d.MiRows = 2 * ((d.FrameHeight + 7) >> 3)
    # render_size()
    if av1_f(d, 1) == 1
        d.RenderWidth = av1_f(d, 16) + 1
        d.RenderHeight = av1_f(d, 16) + 1
    else
        d.RenderWidth = d.UpscaledWidth
        d.RenderHeight = d.FrameHeight
    end
    nothing
end

function av1_tile_log2(blkSize::Integer, target::Integer)
    k = 0
    while (blkSize << k) < target
        k += 1
    end
    k
end

function av1_tile_info!(d::AV1Decoder)
    s = d.seq
    sb128 = s.use_128x128_superblock
    sbCols = sb128 ? ((d.MiCols + 31) >> 5) : ((d.MiCols + 15) >> 4)
    sbRows = sb128 ? ((d.MiRows + 31) >> 5) : ((d.MiRows + 15) >> 4)
    sbShift = sb128 ? 5 : 4
    sbSize = sbShift + 2
    maxTileWidthSb = 4096 >> sbSize
    maxTileAreaSb = (4096 * 2304) >> (2 * sbSize)
    minLog2TileCols = av1_tile_log2(maxTileWidthSb, sbCols)
    maxLog2TileCols = av1_tile_log2(1, min(sbCols, 64))
    maxLog2TileRows = av1_tile_log2(1, min(sbRows, 64))
    minLog2Tiles = max(minLog2TileCols, av1_tile_log2(maxTileAreaSb, sbRows * sbCols))
    colStarts = Int[]
    rowStarts = Int[]
    if av1_f(d, 1) == 1   # uniform_tile_spacing_flag
        d.TileColsLog2 = minLog2TileCols
        while d.TileColsLog2 < maxLog2TileCols
            av1_f(d, 1) == 1 || break
            d.TileColsLog2 += 1
        end
        tileWidthSb = (sbCols + (1 << d.TileColsLog2) - 1) >> d.TileColsLog2
        startSb = 0
        while startSb < sbCols
            push!(colStarts, startSb << sbShift)
            startSb += tileWidthSb
        end
        push!(colStarts, d.MiCols)
        d.TileCols = length(colStarts) - 1
        minLog2TileRows = max(minLog2Tiles - d.TileColsLog2, 0)
        d.TileRowsLog2 = minLog2TileRows
        while d.TileRowsLog2 < maxLog2TileRows
            av1_f(d, 1) == 1 || break
            d.TileRowsLog2 += 1
        end
        tileHeightSb = (sbRows + (1 << d.TileRowsLog2) - 1) >> d.TileRowsLog2
        startSb = 0
        while startSb < sbRows
            push!(rowStarts, startSb << sbShift)
            startSb += tileHeightSb
        end
        push!(rowStarts, d.MiRows)
        d.TileRows = length(rowStarts) - 1
    else
        widestTileSb = 0
        startSb = 0
        while startSb < sbCols
            push!(colStarts, startSb << sbShift)
            maxWidth = min(sbCols - startSb, maxTileWidthSb)
            sizeSb = av1_ns(d, maxWidth) + 1
            widestTileSb = max(sizeSb, widestTileSb)
            startSb += sizeSb
        end
        push!(colStarts, d.MiCols)
        d.TileCols = length(colStarts) - 1
        d.TileColsLog2 = av1_tile_log2(1, d.TileCols)
        maxTileAreaSb = minLog2Tiles > 0 ? (sbRows * sbCols) >> (minLog2Tiles + 1) : sbRows * sbCols
        maxTileHeightSb = max(maxTileAreaSb ÷ widestTileSb, 1)
        startSb = 0
        while startSb < sbRows
            push!(rowStarts, startSb << sbShift)
            maxHeight = min(sbRows - startSb, maxTileHeightSb)
            startSb += av1_ns(d, maxHeight) + 1
        end
        push!(rowStarts, d.MiRows)
        d.TileRows = length(rowStarts) - 1
        d.TileRowsLog2 = av1_tile_log2(1, d.TileRows)
    end
    d.MiColStarts = colStarts
    d.MiRowStarts = rowStarts
    if d.TileColsLog2 > 0 || d.TileRowsLog2 > 0
        d.context_update_tile_id = av1_f(d, d.TileRowsLog2 + d.TileColsLog2)
        d.TileSizeBytes = av1_f(d, 2) + 1
    else
        d.context_update_tile_id = 0
    end
    nothing
end

function av1_read_delta_q(d::AV1Decoder)
    av1_f(d, 1) == 1 ? av1_su(d, 7) : 0
end

function av1_get_qindex(d::AV1Decoder, ignoreDeltaQ::Bool, segmentId::Integer)
    if d.segmentation_enabled && d.FeatureEnabled[1, segmentId+1]
        data = d.FeatureData[1, segmentId+1]
        qindex = d.base_q_idx + data
        (!ignoreDeltaQ && d.delta_q_present) && (qindex = d.CurrentQIndex + data)
        return clamp(qindex, 0, 255)
    end
    (!ignoreDeltaQ && d.delta_q_present) && return d.CurrentQIndex
    d.base_q_idx
end

function av1_uncompressed_header!(d::AV1Decoder)
    s = d.seq
    idLen = s.frame_id_numbers_present_flag ? s.additional_frame_id_length_minus_1 + s.delta_frame_id_length_minus_2 + 3 : 0
    allFrames = 0xff
    d.show_existing_frame = false
    if s.reduced_still_picture_header
        d.frame_type = AV1_KEY_FRAME
        d.FrameIsIntra = true
        d.show_frame = true
        d.showable_frame = false
        d.error_resilient_mode = true
    else
        d.show_existing_frame = av1_f(d, 1) == 1
        if d.show_existing_frame
            d.frame_to_show_map_idx = av1_f(d, 3)
            if s.decoder_model_info_present_flag && !s.equal_picture_interval
                av1_f(d, s.frame_presentation_time_length_minus_1 + 1)
            end
            d.refresh_frame_flags = 0
            s.frame_id_numbers_present_flag && av1_f(d, idLen)
            slot = av1_ref_slot(d, d.frame_to_show_map_idx)
            d.frame_type = slot.frame_type
            d.frame_type == AV1_KEY_FRAME && (d.refresh_frame_flags = allFrames)
            s.film_grain_params_present && (d.film_grain = av1_copy_grain(slot.grain))   # load_grain_params
            return nothing
        end
        d.frame_type = av1_f(d, 2)
        d.FrameIsIntra = d.frame_type == AV1_INTRA_ONLY_FRAME || d.frame_type == AV1_KEY_FRAME
        d.show_frame = av1_f(d, 1) == 1
        if d.show_frame && s.decoder_model_info_present_flag && !s.equal_picture_interval
            av1_f(d, s.frame_presentation_time_length_minus_1 + 1)
        end
        d.showable_frame = d.show_frame ? d.frame_type != AV1_KEY_FRAME : av1_f(d, 1) == 1
        d.error_resilient_mode = (d.frame_type == AV1_SWITCH_FRAME || (d.frame_type == AV1_KEY_FRAME && d.show_frame)) ?
                                 true : av1_f(d, 1) == 1
    end
    if d.frame_type == AV1_KEY_FRAME && d.show_frame
        for slot in d.refs
            slot === nothing && continue
            slot.valid = false
            slot.order_hint = 0
        end
        fill!(d.OrderHints, 0)
    end
    d.disable_cdf_update = av1_f(d, 1) == 1
    d.allow_screen_content_tools = s.seq_force_screen_content_tools == 2 ? av1_f(d, 1) == 1 : s.seq_force_screen_content_tools == 1
    if d.allow_screen_content_tools
        d.force_integer_mv = s.seq_force_integer_mv == 2 ? av1_f(d, 1) == 1 : s.seq_force_integer_mv == 1
    else
        d.force_integer_mv = false
    end
    d.FrameIsIntra && (d.force_integer_mv = true)
    d.current_frame_id = s.frame_id_numbers_present_flag ? av1_f(d, idLen) : 0
    d.frame_size_override_flag = d.frame_type == AV1_SWITCH_FRAME ? true :
                                 s.reduced_still_picture_header ? false : av1_f(d, 1) == 1
    d.OrderHint = av1_f(d, s.OrderHintBits)
    d.primary_ref_frame = (d.FrameIsIntra || d.error_resilient_mode) ? AV1_PRIMARY_REF_NONE : av1_f(d, 3)
    if s.decoder_model_info_present_flag
        if av1_f(d, 1) == 1   # buffer_removal_time_present_flag
            for (i, idc) in enumerate(s.operating_point_idc)
                if s.decoder_model_present_for_this_op[i]
                    # (temporal_id and spatial_id are 0 without an extension header)
                    if idc == 0 || ((idc & 1) == 1 && ((idc >> 8) & 1) == 1)
                        av1_f(d, s.buffer_removal_time_length_minus_1 + 1)
                    end
                end
            end
        end
    end
    d.allow_high_precision_mv = false
    d.use_ref_frame_mvs = false
    d.allow_intrabc = false
    d.refresh_frame_flags = (d.frame_type == AV1_SWITCH_FRAME || (d.frame_type == AV1_KEY_FRAME && d.show_frame)) ?
                            allFrames : av1_f(d, 8)
    if !d.FrameIsIntra || d.refresh_frame_flags != allFrames
        if d.error_resilient_mode && s.enable_order_hint
            for i in 1:8
                h = av1_f(d, s.OrderHintBits)
                slot = d.refs[i]
                if slot === nothing || h != slot.order_hint
                    # (a lost reference: the frame's slot holds an invalid frame with that order hint)
                    slot === nothing || (slot.valid = false; slot.order_hint = h)
                end
            end
        end
    end
    if d.FrameIsIntra
        av1_frame_size!(d)
        if d.allow_screen_content_tools && d.UpscaledWidth == d.FrameWidth
            d.allow_intrabc = av1_f(d, 1) == 1
        end
    else
        frame_refs_short_signaling = s.enable_order_hint ? av1_f(d, 1) == 1 : false
        if frame_refs_short_signaling
            last_frame_idx = av1_f(d, 3)
            gold_frame_idx = av1_f(d, 3)
            av1_set_frame_refs!(d, last_frame_idx, gold_frame_idx)
        end
        for i in 1:7
            frame_refs_short_signaling || (d.ref_frame_idx[i] = av1_f(d, 3))
            s.frame_id_numbers_present_flag && av1_f(d, s.delta_frame_id_length_minus_2 + 2)
        end
        for i in 1:7
            slot = d.refs[d.ref_frame_idx[i]+1]
            (slot === nothing || !slot.valid) && av1_error("an inter frame refers to a missing reference frame")
        end
        if d.frame_size_override_flag && !d.error_resilient_mode
            av1_frame_size_with_refs!(d)
        else
            av1_frame_size!(d)
        end
        d.allow_high_precision_mv = d.force_integer_mv ? false : av1_f(d, 1) == 1
        d.interpolation_filter = av1_f(d, 1) == 1 ? AV1_SWITCHABLE : av1_f(d, 2)
        d.is_motion_mode_switchable = av1_f(d, 1) == 1
        d.use_ref_frame_mvs = (d.error_resilient_mode || !s.enable_ref_frame_mvs) ? false : av1_f(d, 1) == 1
        for i in 0:6
            refFrame = AV1_LAST_FRAME + i
            hint = d.refs[d.ref_frame_idx[i+1]+1].order_hint
            d.OrderHints[refFrame+1] = hint
            d.RefFrameSignBias[refFrame+1] = s.enable_order_hint ? Int(av1_get_relative_dist(d, hint, d.OrderHint) > 0) : 0
        end
    end
    d.disable_frame_end_update_cdf = (s.reduced_still_picture_header || d.disable_cdf_update) ? true : av1_f(d, 1) == 1
    if d.primary_ref_frame == AV1_PRIMARY_REF_NONE
        # setup_past_independence (init_non_coeff_cdfs and init_coeff_cdfs come with the frame setup)
        fill!(d.FeatureEnabled, false)
        fill!(d.FeatureData, 0)
        d.PrevGmParams = av1_default_gm_params()
        d.loop_filter_delta_enabled = true
        d.loop_filter_ref_deltas = [1, 0, 0, 0, -1, 0, -1, -1]
        d.loop_filter_mode_deltas = [0, 0]
    else
        # load_previous (load_cdfs comes with the frame setup)
        prev = d.refs[d.ref_frame_idx[d.primary_ref_frame+1]+1]
        d.PrevGmParams = copy(prev.gm_params)
        d.loop_filter_ref_deltas = copy(prev.lf_ref_deltas)
        d.loop_filter_mode_deltas = copy(prev.lf_mode_deltas)
        d.FeatureEnabled = copy(prev.feature_enabled)
        d.FeatureData = copy(prev.feature_data)
    end
    av1_tile_info!(d)
    # quantization_params()
    d.base_q_idx = av1_f(d, 8)
    d.DeltaQYDc = av1_read_delta_q(d)
    if s.NumPlanes > 1
        diff_uv_delta = s.separate_uv_delta_q ? av1_f(d, 1) == 1 : false
        d.DeltaQUDc = av1_read_delta_q(d)
        d.DeltaQUAc = av1_read_delta_q(d)
        if diff_uv_delta
            d.DeltaQVDc = av1_read_delta_q(d)
            d.DeltaQVAc = av1_read_delta_q(d)
        else
            d.DeltaQVDc = d.DeltaQUDc
            d.DeltaQVAc = d.DeltaQUAc
        end
    else
        d.DeltaQUDc = d.DeltaQUAc = d.DeltaQVDc = d.DeltaQVAc = 0
    end
    d.using_qmatrix = av1_f(d, 1) == 1
    if d.using_qmatrix
        d.qm_y = av1_f(d, 4)
        d.qm_u = av1_f(d, 4)
        d.qm_v = s.separate_uv_delta_q ? av1_f(d, 4) : d.qm_u
    end
    # segmentation_params()
    d.segmentation_enabled = av1_f(d, 1) == 1
    d.segmentation_update_map = true
    d.segmentation_temporal_update = false
    if d.segmentation_enabled
        segmentation_update_data = true
        if d.primary_ref_frame != AV1_PRIMARY_REF_NONE
            d.segmentation_update_map = av1_f(d, 1) == 1
            d.segmentation_update_map && (d.segmentation_temporal_update = av1_f(d, 1) == 1)
            segmentation_update_data = av1_f(d, 1) == 1
        end
        if segmentation_update_data
            for i in 1:8, j in 1:8
                enabled = av1_f(d, 1) == 1
                d.FeatureEnabled[j, i] = enabled
                v = 0
                if enabled
                    bits = Int(AV1_Segmentation_Feature_Bits[j])
                    limit = Int(AV1_Segmentation_Feature_Max[j])
                    if AV1_Segmentation_Feature_Signed[j] == 1
                        v = clamp(av1_su(d, 1 + bits), -limit, limit)
                    else
                        v = clamp(av1_f(d, bits), 0, limit)
                    end
                end
                d.FeatureData[j, i] = v
            end
        end
    else
        fill!(d.FeatureEnabled, false)
        fill!(d.FeatureData, 0)
    end
    d.SegIdPreSkip = false
    d.LastActiveSegId = 0
    for i in 0:7, j in 0:7
        if d.FeatureEnabled[j+1, i+1]
            d.LastActiveSegId = i
            j >= 5 && (d.SegIdPreSkip = true)
        end
    end
    # delta_q_params(), delta_lf_params()
    d.delta_q_res = 0
    d.delta_q_present = d.base_q_idx > 0 ? av1_f(d, 1) == 1 : false
    d.delta_q_present && (d.delta_q_res = av1_f(d, 2))
    d.delta_lf_present = false
    d.delta_lf_res = 0
    d.delta_lf_multi = false
    if d.delta_q_present
        d.allow_intrabc || (d.delta_lf_present = av1_f(d, 1) == 1)
        if d.delta_lf_present
            d.delta_lf_res = av1_f(d, 2)
            d.delta_lf_multi = av1_f(d, 1) == 1
        end
    end
    d.CodedLossless = true
    for segmentId in 0:7
        qindex = av1_get_qindex(d, true, segmentId)
        ll = qindex == 0 && d.DeltaQYDc == 0 && d.DeltaQUAc == 0 && d.DeltaQUDc == 0 && d.DeltaQVAc == 0 && d.DeltaQVDc == 0
        d.LosslessArray[segmentId+1] = ll
        ll || (d.CodedLossless = false)
        if d.using_qmatrix
            d.SegQMLevel[1, segmentId+1] = ll ? 15 : d.qm_y
            d.SegQMLevel[2, segmentId+1] = ll ? 15 : d.qm_u
            d.SegQMLevel[3, segmentId+1] = ll ? 15 : d.qm_v
        end
    end
    d.AllLossless = d.CodedLossless && d.FrameWidth == d.UpscaledWidth
    # loop_filter_params()
    fill!(d.loop_filter_level, 0)
    d.loop_filter_sharpness = 0
    if d.CodedLossless || d.allow_intrabc
        d.loop_filter_ref_deltas = [1, 0, 0, 0, -1, 0, -1, -1]
        d.loop_filter_mode_deltas = [0, 0]
    else
        d.loop_filter_level[1] = av1_f(d, 6)
        d.loop_filter_level[2] = av1_f(d, 6)
        if s.NumPlanes > 1 && (d.loop_filter_level[1] != 0 || d.loop_filter_level[2] != 0)
            d.loop_filter_level[3] = av1_f(d, 6)
            d.loop_filter_level[4] = av1_f(d, 6)
        end
        d.loop_filter_sharpness = av1_f(d, 3)
        d.loop_filter_delta_enabled = av1_f(d, 1) == 1
        if d.loop_filter_delta_enabled
            if av1_f(d, 1) == 1   # loop_filter_delta_update
                for i in 1:8
                    av1_f(d, 1) == 1 && (d.loop_filter_ref_deltas[i] = av1_su(d, 7))
                end
                for i in 1:2
                    av1_f(d, 1) == 1 && (d.loop_filter_mode_deltas[i] = av1_su(d, 7))
                end
            end
        end
    end
    # cdef_params()
    if d.CodedLossless || d.allow_intrabc || !s.enable_cdef
        d.cdef_bits = 0
        fill!(d.cdef_y_pri_strength, 0); fill!(d.cdef_y_sec_strength, 0)
        fill!(d.cdef_uv_pri_strength, 0); fill!(d.cdef_uv_sec_strength, 0)
        d.cdef_damping = 3
    else
        d.cdef_damping = av1_f(d, 2) + 3
        d.cdef_bits = av1_f(d, 2)
        for i in 1:(1 << d.cdef_bits)
            d.cdef_y_pri_strength[i] = av1_f(d, 4)
            d.cdef_y_sec_strength[i] = av1_f(d, 2)
            d.cdef_y_sec_strength[i] == 3 && (d.cdef_y_sec_strength[i] += 1)
            if s.NumPlanes > 1
                d.cdef_uv_pri_strength[i] = av1_f(d, 4)
                d.cdef_uv_sec_strength[i] = av1_f(d, 2)
                d.cdef_uv_sec_strength[i] == 3 && (d.cdef_uv_sec_strength[i] += 1)
            end
        end
    end
    # lr_params()
    fill!(d.FrameRestorationType, AV1_RESTORE_NONE)
    d.UsesLr = false
    if !(d.AllLossless || d.allow_intrabc || !s.enable_restoration)
        usesChromaLr = false
        for i in 1:s.NumPlanes
            t = Int(AV1_Remap_Lr_Type[av1_f(d, 2)+1])
            d.FrameRestorationType[i] = t
            if t != AV1_RESTORE_NONE
                d.UsesLr = true
                i > 1 && (usesChromaLr = true)
            end
        end
        if d.UsesLr
            if s.use_128x128_superblock
                lr_unit_shift = av1_f(d, 1) + 1
            else
                lr_unit_shift = av1_f(d, 1)
                lr_unit_shift == 1 && (lr_unit_shift += av1_f(d, 1))
            end
            d.LoopRestorationSize[1] = 256 >> (2 - lr_unit_shift)
            lr_uv_shift = (s.subsampling_x == 1 && s.subsampling_y == 1 && usesChromaLr) ? av1_f(d, 1) : 0
            d.LoopRestorationSize[2] = d.LoopRestorationSize[1] >> lr_uv_shift
            d.LoopRestorationSize[3] = d.LoopRestorationSize[1] >> lr_uv_shift
        end
    end
    # read_tx_mode()
    d.TxMode = d.CodedLossless ? AV1_ONLY_4X4 : (av1_f(d, 1) == 1 ? AV1_TX_MODE_SELECT : AV1_TX_MODE_LARGEST)
    # frame_reference_mode(), skip_mode_params()
    d.reference_select = d.FrameIsIntra ? false : av1_f(d, 1) == 1
    av1_skip_mode_params!(d)
    d.allow_warped_motion = (d.FrameIsIntra || d.error_resilient_mode || !s.enable_warped_motion) ? false : av1_f(d, 1) == 1
    d.reduced_tx_set = av1_f(d, 1) == 1
    av1_global_motion_params!(d)
    # film_grain_params()
    if s.film_grain_params_present && (d.show_frame || d.showable_frame)
        av1_read_film_grain!(d, d.film_grain, s.mono_chrome, s.subsampling_x, s.subsampling_y,
                             d.frame_type == AV1_INTER_FRAME, idx -> av1_ref_slot(d, idx).grain)
    else
        av1_reset_grain!(d.film_grain)
    end
    d.film_grain_apply = d.film_grain.apply
    nothing
end

# --- frame setup -----------------------------------------------------------------------------------------------------

"""
`A` zeroed (filled with `v`) when it's an array of `T` of size `dims`, or a new one: a sequence's frames reuse the
previous frame's arrays.
"""
function av1_refill(A::Array, ::Type{T}, v, dims::Int...) where {T}
    (A isa Array{T} && size(A) == dims) ? fill!(A::Array{T,length(dims)}, T(v)) : fill(T(v), dims...)
end

"A `w`×`h` plane from the decoder's pool (its samples left as they were), or a new one."
function av1_pool_plane(d::AV1Decoder, w::Int, h::Int)
    pool = d.plane_pool
    for i in eachindex(pool)
        size(pool[i]) == (w, h) && return popat!(pool, i)
    end
    Matrix{UInt16}(undef, w, h)
end
"Give the planes back to the decoder's pool (at most 12 kept)."
function av1_pool_give!(d::AV1Decoder, planes::Vector{Matrix{UInt16}})
    for m in planes
        any(x -> x === m, d.plane_pool) && continue
        length(d.plane_pool) < 12 && push!(d.plane_pool, m)
    end
    nothing
end

function av1_setup_frame!(d::AV1Decoder)
    s = d.seq
    mc, mr = d.MiCols, d.MiRows
    d.YModes = av1_refill(d.YModes, UInt8, 0, mc, mr)
    d.UVModes = av1_refill(d.UVModes, UInt8, 0, mc, mr)
    d.IsInters = av1_refill(d.IsInters, Bool, false, mc, mr)
    d.Skips = av1_refill(d.Skips, Bool, false, mc, mr)
    d.TxSizes = av1_refill(d.TxSizes, UInt8, 0, mc, mr)
    d.InterTxSizes = av1_refill(d.InterTxSizes, UInt8, 0, mc, mr)
    d.MiSizes = av1_refill(d.MiSizes, UInt8, 0, mc, mr)
    d.SegmentIds = av1_refill(d.SegmentIds, UInt8, 0, mc, mr)
    d.PaletteSizes = av1_refill(d.PaletteSizes, UInt8, 0, mc, mr, 2)
    # (the palette colours, the loop filter deltas and the block copy vectors only when the frame can have them)
    d.PaletteColors = d.allow_screen_content_tools ? av1_refill(d.PaletteColors, UInt16, 0, 8, mc, mr, 2) : zeros(UInt16, 8, 1, 1, 2)
    d.DeltaLFs = d.delta_lf_present ? av1_refill(d.DeltaLFs, Int8, 0, 4, mc, mr) : zeros(Int8, 4, 1, 1)
    d.TxTypes = av1_refill(d.TxTypes, UInt8, 0, mc, mr)
    inter = !d.FrameIsIntra
    d.Mvs = (inter || d.allow_intrabc) ? av1_refill(d.Mvs, Int16, 0, 2, 2, mc, mr) : zeros(Int16, 2, 2, 1, 1)
    d.RefWritten = d.allow_intrabc ? zeros(Bool, mc, mr) : zeros(Bool, 1, 1)
    # (the inter frame arrays only in inter frames: intra frames have only INTRA_FRAME blocks)
    d.RefFrames = inter ? av1_refill(d.RefFrames, Int8, AV1_NOT_WRITTEN, 2, mc, mr) : zeros(Int8, 2, 1, 1)
    d.InterpFilters = inter ? av1_refill(d.InterpFilters, UInt8, 0, 2, mc, mr) : zeros(UInt8, 2, 1, 1)
    d.CompGroupIdxs = inter ? av1_refill(d.CompGroupIdxs, UInt8, 0, mc, mr) : zeros(UInt8, 1, 1)
    d.CompoundIdxs = inter ? av1_refill(d.CompoundIdxs, UInt8, 0, mc, mr) : zeros(UInt8, 1, 1)
    d.SkipModes = inter ? av1_refill(d.SkipModes, Bool, false, mc, mr) : zeros(Bool, 1, 1)
    d.AboveSegPredContext = zeros(UInt8, mc + 32)
    d.LeftSegPredContext = zeros(UInt8, mr + 32)
    # load_previous_segment_ids
    d.PrevSegmentIds = av1_refill(d.PrevSegmentIds, UInt8, 0, mc, mr)
    if d.primary_ref_frame != AV1_PRIMARY_REF_NONE && d.segmentation_enabled
        prev = d.refs[d.ref_frame_idx[d.primary_ref_frame+1]+1]
        if prev.mi_cols == mc && prev.mi_rows == mr
            copyto!(d.PrevSegmentIds, prev.segment_ids)
        end
    end
    d.cdef_idx = av1_refill(d.cdef_idx, Int8, -1, mc + 32, mr + 32)
    d.LoopfilterTxSizes = av1_refill(d.LoopfilterTxSizes, UInt8, 0, mc, mr, 3)
    d.AboveLevelContext = zeros(UInt8, mc + 32, 3)
    d.AboveDcContext = zeros(UInt8, mc + 32, 3)
    d.LeftLevelContext = zeros(UInt8, mr + 32, 3)
    d.LeftDcContext = zeros(UInt8, mr + 32, 3)
    d.CurrFrame = Matrix{UInt16}[]
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        # room for whole superblocks and their 64-sample transform blocks past the frame's edge
        push!(d.CurrFrame, fill!(av1_pool_plane(d, ((mc * 4) >> sx) + 160, ((mr * 4) >> sy) + 160), 0x0000))
    end
    d.LrType = Matrix{UInt8}[]
    d.LrWiener = Array{Int16,4}[]
    d.LrSgrSet = Matrix{UInt8}[]
    d.LrSgrXqd = Array{Int16,3}[]
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        unitSize = d.LoopRestorationSize[p]
        rows = av1_count_units_in_frame(unitSize, av1_round2(d.FrameHeight, sy))
        cols = av1_count_units_in_frame(unitSize, av1_round2(d.UpscaledWidth, sx))
        push!(d.LrType, zeros(UInt8, cols, rows))
        push!(d.LrWiener, zeros(Int16, 3, 2, cols, rows))
        push!(d.LrSgrSet, zeros(UInt8, cols, rows))
        push!(d.LrSgrXqd, zeros(Int16, 2, cols, rows))
    end
    # init_non_coeff_cdfs and init_coeff_cdfs, or load_cdfs
    if d.primary_ref_frame == AV1_PRIMARY_REF_NONE
        d.frame_cdf = av1_default_cdfs(d.base_q_idx)
    else
        d.frame_cdf = av1_copy_cdfs(d.refs[d.ref_frame_idx[d.primary_ref_frame+1]+1].cdfs; zero_counters = true)
    end
    d.saved_cdf = nothing
    d.use_ref_frame_mvs && av1_motion_field_estimation!(d)
    nothing
end
av1_count_units_in_frame(unitSize::Integer, frameSize::Integer) = max((frameSize + (unitSize >> 1)) ÷ unitSize, 1)

# --- tile groups and tiles (5.11) ------------------------------------------------------------------------------------

function av1_tile_group!(d::AV1Decoder, sz::Integer)
    NumTiles = d.TileCols * d.TileRows
    startBitPos = d.bitpos
    tile_start_and_end_present_flag = NumTiles > 1 ? av1_f(d, 1) == 1 : false
    if NumTiles == 1 || !tile_start_and_end_present_flag
        tg_start = 0
        tg_end = NumTiles - 1
    else
        tileBits = d.TileColsLog2 + d.TileRowsLog2
        tg_start = av1_f(d, tileBits)
        tg_end = av1_f(d, tileBits)
    end
    av1_byte_alignment(d)
    sz -= (d.bitpos - startBitPos) ÷ 8
    for TileNum in tg_start:tg_end
        tileRow = TileNum ÷ d.TileCols
        tileCol = TileNum % d.TileCols
        if TileNum == tg_end
            tileSize = sz
        else
            tileSize = 0
            for i in 0:(d.TileSizeBytes - 1)
                tileSize |= av1_f(d, 8) << (8i)
            end
            tileSize += 1
            sz -= tileSize + d.TileSizeBytes
        end
        d.MiRowStart = d.MiRowStarts[tileRow+1]
        d.MiRowEnd = d.MiRowStarts[tileRow+2]
        d.MiColStart = d.MiColStarts[tileCol+1]
        d.MiColEnd = d.MiColStarts[tileCol+2]
        d.CurrentQIndex = d.base_q_idx
        # each tile starts from the frame's CDFs (no CDFs carry over between the tiles of a frame)
        d.cdf = av1_copy_cdfs(d.frame_cdf::AV1Cdfs)
        av1_init_symbol(d, tileSize)
        av1_decode_tile!(d)
        av1_exit_symbol(d)
        TileNum == d.context_update_tile_id && (d.saved_cdf = d.cdf)
    end
    tg_end == NumTiles - 1
end

function av1_decode_tile!(d::AV1Decoder)
    s = d.seq
    fill!(d.AboveLevelContext, 0)
    fill!(d.AboveDcContext, 0)
    fill!(d.AboveSegPredContext, 0)
    fill!(d.DeltaLF, 0)
    for plane in 1:s.NumPlanes, pass in 1:2
        d.RefSgrXqd[pass, plane] = AV1_Sgrproj_Xqd_Mid[pass]
        for i in 1:3
            d.RefLrWiener[i, pass, plane] = AV1_Wiener_Taps_Mid[i]
        end
    end
    sbSize = s.use_128x128_superblock ? AV1_BLOCK_128X128 : AV1_BLOCK_64X64
    sbSize4 = av1_bw4(sbSize)
    for r in d.MiRowStart:sbSize4:(d.MiRowEnd - 1)
        fill!(d.LeftLevelContext, 0)
        fill!(d.LeftDcContext, 0)
        fill!(d.LeftSegPredContext, 0)
        for c in d.MiColStart:sbSize4:(d.MiColEnd - 1)
            d.ReadDeltas = d.delta_q_present
            av1_clear_cdef!(d, r, c)
            av1_clear_block_decoded_flags!(d, r, c, sbSize4)
            av1_read_lr!(d, r, c, sbSize)
            av1_decode_partition!(d, r, c, sbSize)
        end
    end
    nothing
end

function av1_clear_cdef!(d::AV1Decoder, r::Int, c::Int)
    d.cdef_idx[c+1, r+1] = -1
    if d.seq.use_128x128_superblock
        d.cdef_idx[c+17, r+1] = -1
        d.cdef_idx[c+1, r+17] = -1
        d.cdef_idx[c+17, r+17] = -1
    end
    nothing
end

function av1_clear_block_decoded_flags!(d::AV1Decoder, r::Int, c::Int, sbSize4::Int)
    s = d.seq
    bd = d.BlockDecoded
    for plane in 0:(s.NumPlanes - 1)
        subX = plane > 0 ? s.subsampling_x : 0
        subY = plane > 0 ? s.subsampling_y : 0
        sbWidth4 = (d.MiColEnd - c) >> subX
        sbHeight4 = (d.MiRowEnd - r) >> subY
        for y in -1:(sbSize4 >> subY), x in -1:(sbSize4 >> subX)
            bd[x+2, y+2, plane+1] = (y < 0 && x < sbWidth4) ? true : (x < 0 && y < sbHeight4) ? true : false
        end
        bd[-1+2, (sbSize4 >> subY)+2, plane+1] = false
    end
    nothing
end

@inline av1_is_inside(d::AV1Decoder, r::Int, c::Int) =
    c >= d.MiColStart && c < d.MiColEnd && r >= d.MiRowStart && r < d.MiRowEnd

function av1_decode_partition!(d::AV1Decoder, r::Int, c::Int, bSize::Int)
    (r >= d.MiRows || c >= d.MiCols) && return nothing
    AvailU = av1_is_inside(d, r - 1, c)
    AvailL = av1_is_inside(d, r, c - 1)
    num4x4 = av1_bw4(bSize)
    halfBlock4x4 = num4x4 >> 1
    quarterBlock4x4 = halfBlock4x4 >> 1
    hasRows = (r + halfBlock4x4) < d.MiRows
    hasCols = (c + halfBlock4x4) < d.MiCols
    partition = AV1_PARTITION_SPLIT
    if bSize < AV1_BLOCK_8X8
        partition = AV1_PARTITION_NONE
    elseif hasRows || hasCols
        bsl = Int(AV1_Mi_Width_Log2[bSize+1])
        above = AvailU && AV1_Mi_Width_Log2[d.MiSizes[c+1, r]+1] < bsl
        left = AvailL && AV1_Mi_Height_Log2[d.MiSizes[c, r+1]+1] < bsl
        ctx = left * 2 + above
        cdf = bsl == 1 ? d.cdf.partition_w8 : bsl == 2 ? d.cdf.partition_w16 : bsl == 3 ? d.cdf.partition_w32 :
              bsl == 4 ? d.cdf.partition_w64 : d.cdf.partition_w128
        n = bsl == 1 ? 4 : bsl == 5 ? 8 : 10
        if hasRows && hasCols
            partition = av1_sym(d, cdf, n, ctx + 1)
        else
            o = ctx * size(cdf, 1)
            @inline p(i) = Int(cdf[o+i+1]) - (i == 0 ? 0 : Int(cdf[o+i]))
            if hasCols
                psum = p(AV1_PARTITION_VERT) + p(AV1_PARTITION_SPLIT) + p(AV1_PARTITION_HORZ_A) + p(AV1_PARTITION_VERT_A) +
                       p(AV1_PARTITION_VERT_B)
                bSize != AV1_BLOCK_128X128 && (psum += p(AV1_PARTITION_VERT_4))
            else
                psum = p(AV1_PARTITION_HORZ) + p(AV1_PARTITION_SPLIT) + p(AV1_PARTITION_HORZ_A) + p(AV1_PARTITION_HORZ_B) +
                       p(AV1_PARTITION_VERT_A)
                bSize != AV1_BLOCK_128X128 && (psum += p(AV1_PARTITION_HORZ_4))
            end
            tmp = UInt16[32768 - psum, 32768, 0]
            # (the spec's CDFs count up: psum is the probability of a split)
            bit = av1_read_symbol(d, tmp, 1, 2)
            partition = bit == 1 ? AV1_PARTITION_SPLIT : hasCols ? AV1_PARTITION_HORZ : AV1_PARTITION_VERT
        end
    end
    subSize = Int(AV1_Partition_Subsize[bSize+1, partition+1])
    splitSize = Int(AV1_Partition_Subsize[bSize+1, AV1_PARTITION_SPLIT+1])
    if partition == AV1_PARTITION_NONE
        av1_decode_block!(d, r, c, subSize)
    elseif partition == AV1_PARTITION_HORZ
        av1_decode_block!(d, r, c, subSize)
        hasRows && av1_decode_block!(d, r + halfBlock4x4, c, subSize)
    elseif partition == AV1_PARTITION_VERT
        av1_decode_block!(d, r, c, subSize)
        hasCols && av1_decode_block!(d, r, c + halfBlock4x4, subSize)
    elseif partition == AV1_PARTITION_SPLIT
        av1_decode_partition!(d, r, c, subSize)
        av1_decode_partition!(d, r, c + halfBlock4x4, subSize)
        av1_decode_partition!(d, r + halfBlock4x4, c, subSize)
        av1_decode_partition!(d, r + halfBlock4x4, c + halfBlock4x4, subSize)
    elseif partition == AV1_PARTITION_HORZ_A
        av1_decode_block!(d, r, c, splitSize)
        av1_decode_block!(d, r, c + halfBlock4x4, splitSize)
        av1_decode_block!(d, r + halfBlock4x4, c, subSize)
    elseif partition == AV1_PARTITION_HORZ_B
        av1_decode_block!(d, r, c, subSize)
        av1_decode_block!(d, r + halfBlock4x4, c, splitSize)
        av1_decode_block!(d, r + halfBlock4x4, c + halfBlock4x4, splitSize)
    elseif partition == AV1_PARTITION_VERT_A
        av1_decode_block!(d, r, c, splitSize)
        av1_decode_block!(d, r + halfBlock4x4, c, splitSize)
        av1_decode_block!(d, r, c + halfBlock4x4, subSize)
    elseif partition == AV1_PARTITION_VERT_B
        av1_decode_block!(d, r, c, subSize)
        av1_decode_block!(d, r, c + halfBlock4x4, splitSize)
        av1_decode_block!(d, r + halfBlock4x4, c + halfBlock4x4, splitSize)
    elseif partition == AV1_PARTITION_HORZ_4
        for k in 0:3
            (k < 3 || r + quarterBlock4x4 * 3 < d.MiRows) && av1_decode_block!(d, r + quarterBlock4x4 * k, c, subSize)
        end
    else
        for k in 0:3
            (k < 3 || c + quarterBlock4x4 * 3 < d.MiCols) && av1_decode_block!(d, r, c + quarterBlock4x4 * k, subSize)
        end
    end
    nothing
end

function av1_decode_block!(d::AV1Decoder, r::Int, c::Int, subSize::Int)
    s = d.seq
    d.MiRow = r
    d.MiCol = c
    d.MiSize = subSize
    bw4 = av1_bw4(subSize)
    bh4 = av1_bh4(subSize)
    if bh4 == 1 && s.subsampling_y == 1 && (r & 1) == 0
        d.HasChroma = false
    elseif bw4 == 1 && s.subsampling_x == 1 && (c & 1) == 0
        d.HasChroma = false
    else
        d.HasChroma = s.NumPlanes > 1
    end
    d.AvailU = av1_is_inside(d, r - 1, c)
    d.AvailL = av1_is_inside(d, r, c - 1)
    d.AvailUChroma = d.AvailU
    d.AvailLChroma = d.AvailL
    if d.HasChroma
        (s.subsampling_y == 1 && bh4 == 1) && (d.AvailUChroma = av1_is_inside(d, r - 2, c))
        (s.subsampling_x == 1 && bw4 == 1) && (d.AvailLChroma = av1_is_inside(d, r, c - 2))
    else
        d.AvailUChroma = false
        d.AvailLChroma = false
    end
    if d.FrameIsIntra
        av1_intra_frame_mode_info!(d)
    else
        av1_inter_frame_mode_info!(d)
    end
    av1_palette_tokens!(d)
    av1_read_block_tx_size!(d)
    d.skip && av1_reset_block_context!(d, bw4, bh4)
    isCompound = d.RefFrame[2] > AV1_INTRA_FRAME
    inter = !d.FrameIsIntra
    rows = min(bh4, d.MiRows - r)
    cols = min(bw4, d.MiCols - c)
    for y in 0:(rows - 1), x in 0:(cols - 1)
        cc = c + x + 1; rr = r + y + 1
        d.YModes[cc, rr] = d.YMode
        d.allow_intrabc && (d.RefWritten[cc, rr] = true)
        (d.HasChroma && d.RefFrame[1] == AV1_INTRA_FRAME) && (d.UVModes[cc, rr] = d.UVMode)
        if inter
            d.RefFrames[1, cc, rr] = d.RefFrame[1]
            d.RefFrames[2, cc, rr] = d.RefFrame[2]
        end
        if d.is_inter
            if inter
                d.CompGroupIdxs[cc, rr] = d.comp_group_idx
                d.CompoundIdxs[cc, rr] = d.compound_idx
                d.InterpFilters[1, cc, rr] = d.interp_filter[1]
                d.InterpFilters[2, cc, rr] = d.interp_filter[2]
            end
            d.Mvs[1, 1, cc, rr] = d.Mv[1]
            d.Mvs[2, 1, cc, rr] = d.Mv[2]
            if isCompound
                d.Mvs[1, 2, cc, rr] = d.Mv[3]
                d.Mvs[2, 2, cc, rr] = d.Mv[4]
            end
        end
    end
    av1_compute_prediction!(d)
    av1_residual!(d)
    for y in 0:(rows - 1), x in 0:(cols - 1)
        cc = c + x + 1; rr = r + y + 1
        d.IsInters[cc, rr] = d.is_inter
        inter && (d.SkipModes[cc, rr] = d.skip_mode)
        d.Skips[cc, rr] = d.skip
        d.TxSizes[cc, rr] = d.TxSize
        d.MiSizes[cc, rr] = d.MiSize
        d.SegmentIds[cc, rr] = d.segment_id
        d.PaletteSizes[cc, rr, 1] = d.PaletteSizeY
        d.PaletteSizes[cc, rr, 2] = d.PaletteSizeUV
        if d.allow_screen_content_tools
            for i in 1:d.PaletteSizeY
                d.PaletteColors[i, cc, rr, 1] = d.palette_colors_y[i]
            end
            for i in 1:d.PaletteSizeUV
                d.PaletteColors[i, cc, rr, 2] = d.palette_colors_u[i]
            end
        end
        if d.delta_lf_present
            for i in 1:4
                d.DeltaLFs[i, cc, rr] = d.DeltaLF[i]
            end
        end
    end
    nothing
end

function av1_reset_block_context!(d::AV1Decoder, bw4::Int, bh4::Int)
    s = d.seq
    for plane in 0:(d.HasChroma ? 2 : 0)
        subX = plane > 0 ? s.subsampling_x : 0
        subY = plane > 0 ? s.subsampling_y : 0
        for i in (d.MiCol >> subX):(((d.MiCol + bw4) >> subX) - 1)
            d.AboveLevelContext[i+1, plane+1] = 0
            d.AboveDcContext[i+1, plane+1] = 0
        end
        for i in (d.MiRow >> subY):(((d.MiRow + bh4) >> subY) - 1)
            d.LeftLevelContext[i+1, plane+1] = 0
            d.LeftDcContext[i+1, plane+1] = 0
        end
    end
    nothing
end

# --- mode info (5.11.7) ----------------------------------------------------------------------------------------------

function av1_intra_frame_mode_info!(d::AV1Decoder)
    s = d.seq
    d.skip = false
    d.SegIdPreSkip && av1_intra_segment_id!(d)
    # read_skip()
    if d.SegIdPreSkip && av1_seg_feature_active(d, 6)
        d.skip = true
    else
        ctx = 0
        d.AvailU && (ctx += d.Skips[d.MiCol+1, d.MiRow])
        d.AvailL && (ctx += d.Skips[d.MiCol, d.MiRow+1])
        d.skip = av1_sym(d, d.cdf.skip, 2, ctx + 1) == 1
    end
    d.SegIdPreSkip || av1_intra_segment_id!(d)
    d.RefFrame[1] = AV1_INTRA_FRAME
    d.RefFrame[2] = AV1_NONE
    d.skip_mode = false
    d.motion_mode = AV1_SIMPLE
    d.compound_type = AV1_COMPOUND_AVERAGE
    d.interintra = false
    d.interp_filter[1] = d.interp_filter[2] = AV1_BILINEAR
    av1_read_cdef!(d)
    av1_read_delta_qindex!(d)
    av1_read_delta_lf!(d)
    d.ReadDeltas = false
    d.use_intrabc = d.allow_intrabc ? av1_sym(d, d.cdf.intrabc, 2) == 1 : false
    d.use_filter_intra = false
    d.AngleDeltaY = 0
    d.AngleDeltaUV = 0
    if d.use_intrabc
        d.is_inter = true
        d.YMode = AV1_DC_PRED
        d.UVMode = AV1_DC_PRED
        d.PaletteSizeY = 0
        d.PaletteSizeUV = 0
        av1_intrabc_mv!(d)
    else
        d.is_inter = false
        abovemode = Int(AV1_Intra_Mode_Context[(d.AvailU ? Int(d.YModes[d.MiCol+1, d.MiRow]) : AV1_DC_PRED)+1])
        leftmode = Int(AV1_Intra_Mode_Context[(d.AvailL ? Int(d.YModes[d.MiCol, d.MiRow+1]) : AV1_DC_PRED)+1])
        d.YMode = av1_sym(d, d.cdf.intra_frame_y_mode, 13, leftmode + 1, abovemode + 1)
        av1_intra_modes_rest!(d)
    end
    nothing
end

"The rest of intra_frame_mode_info and intra_block_mode_info after y_mode: the angles, uv_mode, the palette and the
filter intra mode."
function av1_intra_modes_rest!(d::AV1Decoder)
    s = d.seq
    begin
        # intra_angle_info_y()
        if d.MiSize >= AV1_BLOCK_8X8 && AV1_V_PRED <= d.YMode <= AV1_D67_PRED
            d.AngleDeltaY = av1_sym(d, d.cdf.angle_delta, 7, d.YMode - AV1_V_PRED + 1) - 3
        end
        if d.HasChroma
            cflAllowed = if d.Lossless && av1_plane_residual_size(d, d.MiSize, 1) == AV1_BLOCK_4X4
                true
            elseif !d.Lossless && max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)) <= 32
                true
            else
                false
            end
            d.UVMode = cflAllowed ? av1_sym(d, d.cdf.uv_mode_cfl_allowed, 14, d.YMode + 1) :
                                    av1_sym(d, d.cdf.uv_mode_cfl_not_allowed, 13, d.YMode + 1)
            d.UVMode == AV1_UV_CFL_PRED && av1_read_cfl_alphas!(d)
            if d.MiSize >= AV1_BLOCK_8X8 && AV1_V_PRED <= d.UVMode <= AV1_D67_PRED
                d.AngleDeltaUV = av1_sym(d, d.cdf.angle_delta, 7, d.UVMode - AV1_V_PRED + 1) - 3
            end
        else
            d.UVMode = AV1_DC_PRED
        end
        d.PaletteSizeY = 0
        d.PaletteSizeUV = 0
        if d.MiSize >= AV1_BLOCK_8X8 && av1_block_width(d.MiSize) <= 64 && av1_block_height(d.MiSize) <= 64 &&
           d.allow_screen_content_tools
            av1_palette_mode_info!(d)
        end
        # filter_intra_mode_info()
        if s.enable_filter_intra && d.YMode == AV1_DC_PRED && d.PaletteSizeY == 0 &&
           max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)) <= 32
            d.use_filter_intra = av1_sym(d, d.cdf.filter_intra, 2, d.MiSize + 1) == 1
            d.use_filter_intra && (d.filter_intra_mode = av1_sym(d, d.cdf.filter_intra_mode, 5))
        end
    end
    nothing
end

av1_seg_feature_active(d::AV1Decoder, feature::Int) = d.segmentation_enabled && d.FeatureEnabled[feature+1, d.segment_id+1]

function av1_intra_segment_id!(d::AV1Decoder)
    if d.segmentation_enabled
        av1_read_segment_id!(d)
    else
        d.segment_id = 0
    end
    d.Lossless = d.LosslessArray[d.segment_id+1]
    nothing
end

function av1_neg_deinterleave(diff::Int, ref::Int, max::Int)
    ref == 0 && return diff
    ref >= max - 1 && return max - diff - 1
    if 2ref < max
        if diff <= 2ref
            return isodd(diff) ? ref + ((diff + 1) >> 1) : ref - (diff >> 1)
        end
        return diff
    else
        if diff <= 2 * (max - ref - 1)
            return isodd(diff) ? ref + ((diff + 1) >> 1) : ref - (diff >> 1)
        end
        return max - (diff + 1)
    end
end

function av1_read_segment_id!(d::AV1Decoder)
    r, c = d.MiRow, d.MiCol
    prevUL = (d.AvailU && d.AvailL) ? Int(d.SegmentIds[c, r]) : -1
    prevU = d.AvailU ? Int(d.SegmentIds[c+1, r]) : -1
    prevL = d.AvailL ? Int(d.SegmentIds[c, r+1]) : -1
    pred = prevU == -1 ? (prevL == -1 ? 0 : prevL) : prevL == -1 ? prevU : (prevUL == prevU ? prevU : prevL)
    if d.skip
        d.segment_id = pred
    else
        ctx = prevUL < 0 ? 0 : (prevUL == prevU && prevUL == prevL) ? 2 :
              (prevUL == prevU || prevUL == prevL || prevU == prevL) ? 1 : 0
        v = av1_sym(d, d.cdf.segment_id, 8, ctx + 1)
        d.segment_id = av1_neg_deinterleave(v, pred, d.LastActiveSegId + 1)
    end
    nothing
end

function av1_read_cdef!(d::AV1Decoder)
    (d.skip || d.CodedLossless || !d.seq.enable_cdef || d.allow_intrabc) && return nothing
    r = d.MiRow & ~15
    c = d.MiCol & ~15
    if d.cdef_idx[c+1, r+1] == -1
        v = av1_read_literal(d, d.cdef_bits)
        d.cdef_idx[c+1, r+1] = v
        w4 = av1_bw4(d.MiSize)
        h4 = av1_bh4(d.MiSize)
        for i in r:16:(r + h4 - 1), j in c:16:(c + w4 - 1)
            d.cdef_idx[j+1, i+1] = v
        end
    end
    nothing
end

function av1_read_delta_qindex!(d::AV1Decoder)
    sbSize = d.seq.use_128x128_superblock ? AV1_BLOCK_128X128 : AV1_BLOCK_64X64
    (d.MiSize == sbSize && d.skip) && return nothing
    if d.ReadDeltas
        delta_q_abs = av1_sym(d, d.cdf.delta_q, 4)
        if delta_q_abs == 3
            rem_bits = av1_read_literal(d, 3) + 1
            delta_q_abs = av1_read_literal(d, rem_bits) + (1 << rem_bits) + 1
        end
        if delta_q_abs != 0
            reduced = av1_read_literal(d, 1) == 1 ? -delta_q_abs : delta_q_abs
            d.CurrentQIndex = clamp(d.CurrentQIndex + (reduced << d.delta_q_res), 1, 255)
        end
    end
    nothing
end

function av1_read_delta_lf!(d::AV1Decoder)
    sbSize = d.seq.use_128x128_superblock ? AV1_BLOCK_128X128 : AV1_BLOCK_64X64
    (d.MiSize == sbSize && d.skip) && return nothing
    if d.ReadDeltas && d.delta_lf_present
        frameLfCount = d.delta_lf_multi ? (d.seq.NumPlanes > 1 ? 4 : 2) : 1
        for i in 1:frameLfCount
            delta_lf_abs = d.delta_lf_multi ? av1_sym(d, d.cdf.delta_lf_multi, 4, i) : av1_sym(d, d.cdf.delta_lf, 4)
            if delta_lf_abs == 3
                n = av1_read_literal(d, 3) + 1
                deltaLfAbs = av1_read_literal(d, n) + (1 << n) + 1
            else
                deltaLfAbs = delta_lf_abs
            end
            if deltaLfAbs != 0
                reduced = av1_read_literal(d, 1) == 1 ? -deltaLfAbs : deltaLfAbs
                d.DeltaLF[i] = clamp(d.DeltaLF[i] + (reduced << d.delta_lf_res), -63, 63)
            end
        end
    end
    nothing
end

function av1_read_cfl_alphas!(d::AV1Decoder)
    signs = av1_sym(d, d.cdf.cfl_sign, 8)
    signU = (signs + 1) ÷ 3
    signV = (signs + 1) % 3
    if signU != 0
        a = 1 + av1_sym(d, d.cdf.cfl_alpha, 16, (signU - 1) * 3 + signV + 1)
        d.CflAlphaU = signU == 1 ? -a : a
    else
        d.CflAlphaU = 0
    end
    if signV != 0
        a = 1 + av1_sym(d, d.cdf.cfl_alpha, 16, (signV - 1) * 3 + signU + 1)
        d.CflAlphaV = signV == 1 ? -a : a
    else
        d.CflAlphaV = 0
    end
    nothing
end

function av1_plane_residual_size(d::AV1Decoder, subsize::Int, plane::Int)
    subx = plane > 0 ? d.seq.subsampling_x : 0
    suby = plane > 0 ? d.seq.subsampling_y : 0
    Int(AV1_Subsampled_Size[suby+1, subx+1, subsize+1])
end

# --- palettes (5.11.46, 5.11.49) -------------------------------------------------------------------------------------

function av1_get_palette_cache!(d::AV1Decoder, plane::Int)
    r, c = d.MiRow, d.MiCol
    aboveN = (r * 4) % 64 != 0 ? Int(d.PaletteSizes[c+1, r, plane+1]) : 0
    leftN = d.AvailL ? Int(d.PaletteSizes[c, r+1, plane+1]) : 0
    aboveIdx = 0; leftIdx = 0; n = 0
    cache = d.PaletteCache
    pc = d.PaletteColors
    while aboveIdx < aboveN && leftIdx < leftN
        aboveC = Int(pc[aboveIdx+1, c+1, r, plane+1])
        leftC = Int(pc[leftIdx+1, c, r+1, plane+1])
        if leftC < aboveC
            if n == 0 || leftC != cache[n]
                n += 1; cache[n] = leftC
            end
            leftIdx += 1
        else
            if n == 0 || aboveC != cache[n]
                n += 1; cache[n] = aboveC
            end
            aboveIdx += 1
            leftC == aboveC && (leftIdx += 1)
        end
    end
    while aboveIdx < aboveN
        val = Int(pc[aboveIdx+1, c+1, r, plane+1])
        aboveIdx += 1
        if n == 0 || val != cache[n]
            n += 1; cache[n] = val
        end
    end
    while leftIdx < leftN
        val = Int(pc[leftIdx+1, c, r+1, plane+1])
        leftIdx += 1
        if n == 0 || val != cache[n]
            n += 1; cache[n] = val
        end
    end
    n
end

function av1_read_palette_colors!(d::AV1Decoder, colors::Vector{Int}, n::Int, plane::Int, deltaPlusOne::Bool)
    bd = d.seq.BitDepth
    cacheN = av1_get_palette_cache!(d, plane)
    idx = 0
    i = 0
    while i < cacheN && idx < n
        if av1_read_literal(d, 1) == 1
            idx += 1
            colors[idx] = d.PaletteCache[i+1]
        end
        i += 1
    end
    if idx < n
        idx += 1
        colors[idx] = av1_read_literal(d, bd)
    end
    paletteBits = 0
    if idx < n
        minBits = bd - 3
        paletteBits = minBits + av1_read_literal(d, 2)
    end
    while idx < n
        delta = av1_read_literal(d, paletteBits)
        deltaPlusOne && (delta += 1)
        idx += 1
        colors[idx] = clamp(colors[idx-1] + delta, 0, (1 << bd) - 1)
        range = (1 << bd) - colors[idx] - (deltaPlusOne ? 1 : 0)
        paletteBits = min(paletteBits, av1_ceillog2(range))
    end
    sort!(view(colors, 1:n))
    nothing
end

function av1_palette_mode_info!(d::AV1Decoder)
    bd = d.seq.BitDepth
    bsizeCtx = Int(AV1_Mi_Width_Log2[d.MiSize+1]) + Int(AV1_Mi_Height_Log2[d.MiSize+1]) - 2
    if d.YMode == AV1_DC_PRED
        ctx = 0
        (d.AvailU && d.PaletteSizes[d.MiCol+1, d.MiRow, 1] > 0) && (ctx += 1)
        (d.AvailL && d.PaletteSizes[d.MiCol, d.MiRow+1, 1] > 0) && (ctx += 1)
        if av1_sym(d, d.cdf.palette_y_mode, 2, ctx + 1, bsizeCtx + 1) == 1
            d.PaletteSizeY = av1_sym(d, d.cdf.palette_y_size, 7, bsizeCtx + 1) + 2
            av1_read_palette_colors!(d, d.palette_colors_y, d.PaletteSizeY, 0, true)
        end
    end
    if d.HasChroma && d.UVMode == AV1_DC_PRED
        ctx = d.PaletteSizeY > 0 ? 1 : 0
        if av1_sym(d, d.cdf.palette_uv_mode, 2, ctx + 1) == 1
            d.PaletteSizeUV = av1_sym(d, d.cdf.palette_uv_size, 7, bsizeCtx + 1) + 2
            n = d.PaletteSizeUV
            av1_read_palette_colors!(d, d.palette_colors_u, n, 1, false)
            v = d.palette_colors_v
            if av1_read_literal(d, 1) == 1   # delta_encode_palette_colors_v
                minBits = bd - 4
                maxVal = 1 << bd
                paletteBits = minBits + av1_read_literal(d, 2)
                v[1] = av1_read_literal(d, bd)
                for idx in 2:n
                    delta = av1_read_literal(d, paletteBits)
                    (delta != 0 && av1_read_literal(d, 1) == 1) && (delta = -delta)
                    val = v[idx-1] + delta
                    val < 0 && (val += maxVal)
                    val >= maxVal && (val -= maxVal)
                    v[idx] = clamp(val, 0, (1 << bd) - 1)
                end
            else
                for idx in 1:n
                    v[idx] = av1_read_literal(d, bd)
                end
            end
        end
    end
    nothing
end

function av1_get_palette_color_context!(d::AV1Decoder, colorMap::Matrix{UInt8}, r::Int, c::Int, n::Int)
    sc = d.ColorScores
    fill!(sc, 0)
    order = d.ColorOrder
    for i in 1:8
        order[i] = i - 1
    end
    c > 0 && (sc[colorMap[c, r+1]+1] += 2)
    (r > 0 && c > 0) && (sc[colorMap[c, r]+1] += 1)
    r > 0 && (sc[colorMap[c+1, r]+1] += 2)
    for i in 0:2
        maxScore = sc[i+1]
        maxIdx = i
        for j in (i + 1):(n - 1)
            if sc[j+1] > maxScore
                maxScore = sc[j+1]
                maxIdx = j
            end
        end
        if maxIdx != i
            maxScore = sc[maxIdx+1]
            maxColorOrder = order[maxIdx+1]
            for k in maxIdx:-1:(i + 1)
                sc[k+1] = sc[k]
                order[k+1] = order[k]
            end
            sc[i+1] = maxScore
            order[i+1] = maxColorOrder
        end
    end
    d.ColorContextHash = sc[1] * 1 + sc[2] * 2 + sc[3] * 2
    nothing
end

function av1_read_color_map!(d::AV1Decoder, colorMap::Matrix{UInt8}, n::Int, blockWidth::Int, blockHeight::Int,
                             onscreenWidth::Int, onscreenHeight::Int, cdfs::Vector{Matrix{UInt16}})
    colorMap[1, 1] = av1_read_ns_symbol(d, n)
    cdf = cdfs[n-1]
    for i in 1:(onscreenHeight + onscreenWidth - 2)
        for j in min(i, onscreenWidth - 1):-1:max(0, i - onscreenHeight + 1)
            av1_get_palette_color_context!(d, colorMap, i - j, j, n)
            ctx = Int(AV1_Palette_Color_Context[d.ColorContextHash+1])
            idx = av1_sym(d, cdf, n, ctx + 1)
            colorMap[j+1, i-j+1] = d.ColorOrder[idx+1]
        end
    end
    for i in 0:(onscreenHeight - 1), j in onscreenWidth:(blockWidth - 1)
        colorMap[j+1, i+1] = colorMap[onscreenWidth, i+1]
    end
    for i in onscreenHeight:(blockHeight - 1), j in 0:(blockWidth - 1)
        colorMap[j+1, i+1] = colorMap[j+1, onscreenHeight]
    end
    nothing
end

function av1_palette_tokens!(d::AV1Decoder)
    s = d.seq
    blockHeight = av1_block_height(d.MiSize)
    blockWidth = av1_block_width(d.MiSize)
    onscreenHeight = min(blockHeight, (d.MiRows - d.MiRow) * 4)
    onscreenWidth = min(blockWidth, (d.MiCols - d.MiCol) * 4)
    if d.PaletteSizeY > 0
        av1_read_color_map!(d, d.ColorMapY, d.PaletteSizeY, blockWidth, blockHeight, onscreenWidth, onscreenHeight,
                            d.cdf.palette_y_color)
    end
    if d.PaletteSizeUV > 0
        blockHeight >>= s.subsampling_y
        blockWidth >>= s.subsampling_x
        onscreenHeight >>= s.subsampling_y
        onscreenWidth >>= s.subsampling_x
        if blockWidth < 4
            blockWidth += 2; onscreenWidth += 2
        end
        if blockHeight < 4
            blockHeight += 2; onscreenHeight += 2
        end
        av1_read_color_map!(d, d.ColorMapUV, d.PaletteSizeUV, blockWidth, blockHeight, onscreenWidth, onscreenHeight,
                            d.cdf.palette_uv_color)
    end
    nothing
end

# --- transform sizes (5.11.15-17) ------------------------------------------------------------------------------------

function av1_get_above_tx_width(d::AV1Decoder, row::Int, col::Int)
    if row == d.MiRow
        if !d.AvailU
            return 64
        elseif d.Skips[col+1, row] && d.IsInters[col+1, row]
            return av1_block_width(d.MiSizes[col+1, row])
        end
    end
    av1_txw(d.InterTxSizes[col+1, row])
end
function av1_get_left_tx_height(d::AV1Decoder, row::Int, col::Int)
    if col == d.MiCol
        if !d.AvailL
            return 64
        elseif d.Skips[col, row+1] && d.IsInters[col, row+1]
            return av1_block_height(d.MiSizes[col, row+1])
        end
    end
    av1_txh(d.InterTxSizes[col, row+1])
end

function av1_find_tx_size(w::Int, h::Int)
    for t in 0:18
        (av1_txw(t) == w && av1_txh(t) == h) && return t
    end
    0
end

function av1_read_tx_size!(d::AV1Decoder, allowSelect::Bool)
    if d.Lossless
        d.TxSize = AV1_TX_4X4
        return nothing
    end
    maxRectTxSize = Int(AV1_Max_Tx_Size_Rect[d.MiSize+1])
    maxTxDepth = Int(AV1_Max_Tx_Depth[d.MiSize+1])
    d.TxSize = maxRectTxSize
    if d.MiSize > AV1_BLOCK_4X4 && allowSelect && d.TxMode == AV1_TX_MODE_SELECT
        # the context
        maxTxWidth = av1_txw(maxRectTxSize)
        maxTxHeight = av1_txh(maxRectTxSize)
        r, c = d.MiRow, d.MiCol
        aboveW = (d.AvailU && d.IsInters[c+1, r]) ? av1_block_width(d.MiSizes[c+1, r]) :
                 d.AvailU ? av1_get_above_tx_width(d, r, c) : 0
        leftH = (d.AvailL && d.IsInters[c, r+1]) ? av1_block_height(d.MiSizes[c, r+1]) :
                d.AvailL ? av1_get_left_tx_height(d, r, c) : 0
        ctx = (aboveW >= maxTxWidth) + (leftH >= maxTxHeight)
        tx_depth = if maxTxDepth == 4
            av1_sym(d, d.cdf.tx_64x64, 3, ctx + 1)
        elseif maxTxDepth == 3
            av1_sym(d, d.cdf.tx_32x32, 3, ctx + 1)
        elseif maxTxDepth == 2
            av1_sym(d, d.cdf.tx_16x16, 3, ctx + 1)
        else
            av1_sym(d, d.cdf.tx_8x8, 2, ctx + 1)
        end
        for _ in 1:tx_depth
            d.TxSize = Int(AV1_Split_Tx_Size[d.TxSize+1])
        end
    end
    nothing
end

function av1_read_var_tx_size!(d::AV1Decoder, row::Int, col::Int, txSz::Int, depth::Int)
    (row >= d.MiRows || col >= d.MiCols) && return nothing
    if txSz == AV1_TX_4X4 || depth == 2
        txfm_split = false
    else
        above = av1_get_above_tx_width(d, row, col) < av1_txw(txSz)
        left = av1_get_left_tx_height(d, row, col) < av1_txh(txSz)
        size = min(64, max(av1_block_width(d.MiSize), av1_block_height(d.MiSize)))
        maxTxSz = av1_find_tx_size(size, size)
        txSzSqrUp = Int(AV1_Tx_Size_Sqr_Up[txSz+1])
        ctx = (txSzSqrUp != maxTxSz) * 3 + (4 - maxTxSz) * 6 + above + left
        txfm_split = av1_sym(d, d.cdf.txfm_split, 2, ctx + 1) == 1
    end
    w4 = av1_txw(txSz) ÷ 4
    h4 = av1_txh(txSz) ÷ 4
    if txfm_split
        subTxSz = Int(AV1_Split_Tx_Size[txSz+1])
        stepW = av1_txw(subTxSz) ÷ 4
        stepH = av1_txh(subTxSz) ÷ 4
        for i in 0:stepH:(h4 - 1), j in 0:stepW:(w4 - 1)
            av1_read_var_tx_size!(d, row + i, col + j, subTxSz, depth + 1)
        end
    else
        for i in 0:(h4 - 1), j in 0:(w4 - 1)
            (row + i < d.MiRows && col + j < d.MiCols) && (d.InterTxSizes[col+j+1, row+i+1] = txSz)
        end
        d.TxSize = txSz
    end
    nothing
end

function av1_read_block_tx_size!(d::AV1Decoder)
    bw4 = av1_bw4(d.MiSize)
    bh4 = av1_bh4(d.MiSize)
    if d.TxMode == AV1_TX_MODE_SELECT && d.MiSize > AV1_BLOCK_4X4 && d.is_inter && !d.skip && !d.Lossless
        maxTxSz = Int(AV1_Max_Tx_Size_Rect[d.MiSize+1])
        txW4 = av1_txw(maxTxSz) ÷ 4
        txH4 = av1_txh(maxTxSz) ÷ 4
        for row in d.MiRow:txH4:(d.MiRow + bh4 - 1), col in d.MiCol:txW4:(d.MiCol + bw4 - 1)
            av1_read_var_tx_size!(d, row, col, maxTxSz, 0)
        end
    else
        av1_read_tx_size!(d, !d.skip || !d.is_inter)
        for row in d.MiRow:min(d.MiRow + bh4, d.MiRows) - 1, col in d.MiCol:min(d.MiCol + bw4, d.MiCols) - 1
            d.InterTxSizes[col+1, row+1] = d.TxSize
        end
    end
    nothing
end

# --- residuals (5.11.34-39) ------------------------------------------------------------------------------------------

function av1_get_tx_size(d::AV1Decoder, plane::Int, txSz::Int)
    plane == 0 && return txSz
    uvTx = Int(AV1_Max_Tx_Size_Rect[av1_plane_residual_size(d, d.MiSize, plane)+1])
    if av1_txw(uvTx) == 64 || av1_txh(uvTx) == 64
        av1_txw(uvTx) == 16 && return AV1_TX_16X32
        av1_txh(uvTx) == 16 && return AV1_TX_32X16
        return AV1_TX_32X32
    end
    uvTx
end

function av1_residual!(d::AV1Decoder)
    s = d.seq
    sbMask = s.use_128x128_superblock ? 31 : 15
    widthChunks = max(1, av1_block_width(d.MiSize) >> 6)
    heightChunks = max(1, av1_block_height(d.MiSize) >> 6)
    miSizeChunk = (widthChunks > 1 || heightChunks > 1) ? AV1_BLOCK_64X64 : d.MiSize
    for chunkY in 0:(heightChunks - 1), chunkX in 0:(widthChunks - 1)
        miRowChunk = d.MiRow + (chunkY << 4)
        miColChunk = d.MiCol + (chunkX << 4)
        for plane in 0:(d.HasChroma ? 2 : 0)
            txSz = d.Lossless ? AV1_TX_4X4 : av1_get_tx_size(d, plane, d.TxSize)
            stepX = av1_txw(txSz) >> 2
            stepY = av1_txh(txSz) >> 2
            planeSz = av1_plane_residual_size(d, miSizeChunk, plane)
            num4x4W = av1_bw4(planeSz)
            num4x4H = av1_bh4(planeSz)
            subX = plane > 0 ? s.subsampling_x : 0
            subY = plane > 0 ? s.subsampling_y : 0
            baseX = (miColChunk >> subX) * 4
            baseY = (miRowChunk >> subY) * 4
            if d.is_inter && !d.Lossless && plane == 0
                av1_transform_tree!(d, baseX, baseY, num4x4W * 4, num4x4H * 4)
            else
                baseXBlock = (d.MiCol >> subX) * 4
                baseYBlock = (d.MiRow >> subY) * 4
                for y in 0:stepY:(num4x4H - 1), x in 0:stepX:(num4x4W - 1)
                    av1_transform_block!(d, plane, baseXBlock, baseYBlock, txSz,
                                         x + ((chunkX << 4) >> subX), y + ((chunkY << 4) >> subY))
                end
            end
        end
    end
    nothing
end

function av1_transform_tree!(d::AV1Decoder, startX::Int, startY::Int, w::Int, h::Int)
    (startX >= d.MiCols * 4 || startY >= d.MiRows * 4) && return nothing
    row = startY >> 2
    col = startX >> 2
    lumaTxSz = Int(d.InterTxSizes[col+1, row+1])
    if w <= av1_txw(lumaTxSz) && h <= av1_txh(lumaTxSz)
        av1_transform_block!(d, 0, startX, startY, av1_find_tx_size(w, h), 0, 0)
    elseif w > h
        av1_transform_tree!(d, startX, startY, w ÷ 2, h)
        av1_transform_tree!(d, startX + w ÷ 2, startY, w ÷ 2, h)
    elseif w < h
        av1_transform_tree!(d, startX, startY, w, h ÷ 2)
        av1_transform_tree!(d, startX, startY + h ÷ 2, w, h ÷ 2)
    else
        av1_transform_tree!(d, startX, startY, w ÷ 2, h ÷ 2)
        av1_transform_tree!(d, startX + w ÷ 2, startY, w ÷ 2, h ÷ 2)
        av1_transform_tree!(d, startX, startY + h ÷ 2, w ÷ 2, h ÷ 2)
        av1_transform_tree!(d, startX + w ÷ 2, startY + h ÷ 2, w ÷ 2, h ÷ 2)
    end
    nothing
end

function av1_transform_block!(d::AV1Decoder, plane::Int, baseX::Int, baseY::Int, txSz::Int, x::Int, y::Int)
    s = d.seq
    startX = baseX + 4x
    startY = baseY + 4y
    subX = plane > 0 ? s.subsampling_x : 0
    subY = plane > 0 ? s.subsampling_y : 0
    row = (startY << subY) >> 2
    col = (startX << subX) >> 2
    sbMask = s.use_128x128_superblock ? 31 : 15
    subBlockMiRow = row & sbMask
    subBlockMiCol = col & sbMask
    stepX = av1_txw(txSz) >> 2
    stepY = av1_txh(txSz) >> 2
    maxX = (d.MiCols * 4) >> subX
    maxY = (d.MiRows * 4) >> subY
    (startX >= maxX || startY >= maxY) && return nothing
    if !d.is_inter
        if (plane == 0 && d.PaletteSizeY > 0) || (plane != 0 && d.PaletteSizeUV > 0)
            av1_predict_palette!(d, plane, startX, startY, x, y, txSz)
        else
            isCfl = plane > 0 && d.UVMode == AV1_UV_CFL_PRED
            mode = plane == 0 ? d.YMode : (isCfl ? AV1_DC_PRED : d.UVMode)
            log2W = av1_txw_log2(txSz)
            log2H = av1_txh_log2(txSz)
            bd = d.BlockDecoded
            haveAboveRight = bd[(subBlockMiCol >> subX) + stepX + 2, (subBlockMiRow >> subY) - 1 + 2, plane+1]
            haveBelowLeft = bd[(subBlockMiCol >> subX) - 1 + 2, (subBlockMiRow >> subY) + stepY + 2, plane+1]
            av1_predict_intra!(d, plane, startX, startY,
                               (plane == 0 ? d.AvailL : d.AvailLChroma) || x > 0,
                               (plane == 0 ? d.AvailU : d.AvailUChroma) || y > 0,
                               haveAboveRight, haveBelowLeft, mode, log2W, log2H)
            isCfl && av1_predict_chroma_from_luma!(d, plane, startX, startY, txSz)
        end
        if plane == 0
            d.MaxLumaW = startX + stepX * 4
            d.MaxLumaH = startY + stepY * 4
        end
    end
    if !d.skip
        eob = av1_coeffs!(d, plane, startX, startY, txSz)
        eob > 0 && av1_reconstruct!(d, plane, startX, startY, txSz)
    end
    lft = d.LoopfilterTxSizes
    bd = d.BlockDecoded
    for i in 0:(stepY - 1), j in 0:(stepX - 1)
        rr = (row >> subY) + i
        cc = (col >> subX) + j
        (rr < size(lft, 2) && cc < size(lft, 1)) && (lft[cc+1, rr+1, plane+1] = txSz)
        bd[(subBlockMiCol >> subX) + j + 2, (subBlockMiRow >> subY) + i + 2, plane+1] = true
    end
    nothing
end

function av1_get_tx_set(d::AV1Decoder, txSz::Int)
    txSzSqr = Int(AV1_Tx_Size_Sqr[txSz+1])
    txSzSqrUp = Int(AV1_Tx_Size_Sqr_Up[txSz+1])
    txSzSqrUp > AV1_TX_32X32 && return AV1_TX_SET_DCTONLY
    if d.is_inter
        (d.reduced_tx_set || txSzSqrUp == AV1_TX_32X32) && return 3   # TX_SET_INTER_3
        txSzSqr == AV1_TX_16X16 && return 2                           # TX_SET_INTER_2
        return 1                                                       # TX_SET_INTER_1
    end
    txSzSqrUp == AV1_TX_32X32 && return AV1_TX_SET_DCTONLY
    d.reduced_tx_set && return AV1_TX_SET_INTRA_2
    txSzSqr == AV1_TX_16X16 && return AV1_TX_SET_INTRA_2
    AV1_TX_SET_INTRA_1
end

function av1_transform_type!(d::AV1Decoder, x4::Int, y4::Int, txSz::Int)
    set = av1_get_tx_set(d, txSz)
    txType = AV1_DCT_DCT
    q = d.segmentation_enabled ? av1_get_qindex(d, true, d.segment_id) : d.base_q_idx
    if set > 0 && q > 0
        sq = Int(AV1_Tx_Size_Sqr[txSz+1])
        if d.is_inter
            if set == 1
                txType = Int(AV1_Tx_Type_Inter_Inv_Set1[av1_sym(d, d.cdf.inter_tx_set1, 16, sq + 1)+1])
            elseif set == 2
                txType = Int(AV1_Tx_Type_Inter_Inv_Set2[av1_sym(d, d.cdf.inter_tx_set2, 12)+1])
            else
                txType = Int(AV1_Tx_Type_Inter_Inv_Set3[av1_sym(d, d.cdf.inter_tx_set3, 2, sq + 1)+1])
            end
        else
            intraDir = d.use_filter_intra ? Int(AV1_Filter_Intra_Mode_To_Intra_Dir[d.filter_intra_mode+1]) : d.YMode
            if set == AV1_TX_SET_INTRA_1
                txType = Int(AV1_Tx_Type_Intra_Inv_Set1[av1_sym(d, d.cdf.intra_tx_set1, 7, intraDir + 1, sq + 1)+1])
            else
                txType = Int(AV1_Tx_Type_Intra_Inv_Set2[av1_sym(d, d.cdf.intra_tx_set2, 5, intraDir + 1, sq + 1)+1])
            end
        end
    end
    for i in 0:((av1_txw(txSz) >> 2) - 1), j in 0:((av1_txh(txSz) >> 2) - 1)
        (x4 + i < d.MiCols && y4 + j < d.MiRows) && (d.TxTypes[x4+i+1, y4+j+1] = txType)
    end
    nothing
end

function av1_is_tx_type_in_set(d::AV1Decoder, txSet::Int, txType::Int)
    d.is_inter ? AV1_Tx_Type_In_Set_Inter[txType+1, txSet+1] == 1 : AV1_Tx_Type_In_Set_Intra[txType+1, txSet+1] == 1
end

function av1_compute_tx_type(d::AV1Decoder, plane::Int, txSz::Int, blockX::Int, blockY::Int)
    txSzSqrUp = Int(AV1_Tx_Size_Sqr_Up[txSz+1])
    (d.Lossless || txSzSqrUp > AV1_TX_32X32) && return AV1_DCT_DCT
    txSet = av1_get_tx_set(d, txSz)
    plane == 0 && return Int(d.TxTypes[blockX+1, blockY+1])
    if d.is_inter
        x4 = max(d.MiCol, blockX << d.seq.subsampling_x)
        y4 = max(d.MiRow, blockY << d.seq.subsampling_y)
        txType = Int(d.TxTypes[x4+1, y4+1])
        av1_is_tx_type_in_set(d, txSet, txType) || return AV1_DCT_DCT
        return txType
    end
    txType = Int(AV1_Mode_To_Txfm[d.UVMode+1])
    av1_is_tx_type_in_set(d, txSet, txType) || return AV1_DCT_DCT
    txType
end

function av1_get_scan(d::AV1Decoder, txSz::Int)
    txSz == AV1_TX_16X64 && return AV1_Default_Scan_16x32
    txSz == AV1_TX_64X16 && return AV1_Default_Scan_32x16
    AV1_Tx_Size_Sqr_Up[txSz+1] == AV1_TX_64X64 && return AV1_Default_Scan_32x32
    t = d.PlaneTxType
    if t != AV1_IDTX
        if t == AV1_V_DCT || t == AV1_V_ADST || t == AV1_V_FLIPADST
            return AV1_MROW_SCANS[txSz+1]
        elseif t == AV1_H_DCT || t == AV1_H_ADST || t == AV1_H_FLIPADST
            return AV1_MCOL_SCANS[txSz+1]
        end
    end
    AV1_DEFAULT_SCANS[txSz+1]
end
const AV1_DEFAULT_SCANS = (AV1_Default_Scan_4x4, AV1_Default_Scan_8x8, AV1_Default_Scan_16x16, AV1_Default_Scan_32x32,
    AV1_Default_Scan_32x32, AV1_Default_Scan_4x8, AV1_Default_Scan_8x4, AV1_Default_Scan_8x16, AV1_Default_Scan_16x8,
    AV1_Default_Scan_16x32, AV1_Default_Scan_32x16, AV1_Default_Scan_32x32, AV1_Default_Scan_32x32, AV1_Default_Scan_4x16,
    AV1_Default_Scan_16x4, AV1_Default_Scan_8x32, AV1_Default_Scan_32x8, AV1_Default_Scan_32x32, AV1_Default_Scan_32x32)
# (get_mrow_scan and get_mcol_scan: TX_16X4 for every size not listed)
const AV1_MROW_SCANS = (AV1_Mrow_Scan_4x4, AV1_Mrow_Scan_8x8, AV1_Mrow_Scan_16x16, AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_16x4,
    AV1_Mrow_Scan_4x8, AV1_Mrow_Scan_8x4, AV1_Mrow_Scan_8x16, AV1_Mrow_Scan_16x8, AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_16x4,
    AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_4x16, AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_16x4,
    AV1_Mrow_Scan_16x4, AV1_Mrow_Scan_16x4)
const AV1_MCOL_SCANS = (AV1_Mcol_Scan_4x4, AV1_Mcol_Scan_8x8, AV1_Mcol_Scan_16x16, AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_16x4,
    AV1_Mcol_Scan_4x8, AV1_Mcol_Scan_8x4, AV1_Mcol_Scan_8x16, AV1_Mcol_Scan_16x8, AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_16x4,
    AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_4x16, AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_16x4,
    AV1_Mcol_Scan_16x4, AV1_Mcol_Scan_16x4)

@inline function av1_tx_class(txType::Int)
    (txType == AV1_V_DCT || txType == AV1_V_ADST || txType == AV1_V_FLIPADST) && return 2   # TX_CLASS_VERT
    (txType == AV1_H_DCT || txType == AV1_H_ADST || txType == AV1_H_FLIPADST) && return 1   # TX_CLASS_HORIZ
    0
end

function av1_coeffs!(d::AV1Decoder, plane::Int, startX::Int, startY::Int, txSz::Int)
    s = d.seq
    cdf = d.cdf
    x4 = startX >> 2
    y4 = startY >> 2
    w4 = av1_txw(txSz) >> 2
    h4 = av1_txh(txSz) >> 2
    txSzCtx = (Int(AV1_Tx_Size_Sqr[txSz+1]) + Int(AV1_Tx_Size_Sqr_Up[txSz+1]) + 1) >> 1
    ptype = plane > 0 ? 1 : 0
    segEob = (txSz == AV1_TX_16X64 || txSz == AV1_TX_64X16) ? 512 : min(1024, av1_txw(txSz) * av1_txh(txSz))
    Quant = d.Quant
    @inbounds for c in 1:segEob
        Quant[c] = 0
    end
    eob = 0
    culLevel = 0
    dcCategory = 0
    # all_zero's context
    maxX4 = d.MiCols
    maxY4 = d.MiRows
    if plane > 0
        maxX4 >>= s.subsampling_x
        maxY4 >>= s.subsampling_y
    end
    w = av1_txw(txSz)
    h = av1_txh(txSz)
    pl = plane + 1
    if plane == 0
        top = 0; left = 0
        for k in 0:(w4 - 1)
            x4 + k < maxX4 && (top = max(top, Int(d.AboveLevelContext[x4+k+1, pl])))
        end
        for k in 0:(h4 - 1)
            y4 + k < maxY4 && (left = max(left, Int(d.LeftLevelContext[y4+k+1, pl])))
        end
        top = min(top, 255); left = min(left, 255)
        bsize = av1_plane_residual_size(d, d.MiSize, plane)
        ctx = if av1_block_width(bsize) == w && av1_block_height(bsize) == h
            0
        elseif top == 0 && left == 0
            1
        elseif top == 0 || left == 0
            2 + (max(top, left) > 3)
        elseif max(top, left) <= 3
            4
        elseif min(top, left) <= 3
            5
        else
            6
        end
    else
        above = 0; left = 0
        for i in 0:(w4 - 1)
            if x4 + i < maxX4
                above |= d.AboveLevelContext[x4+i+1, pl] | d.AboveDcContext[x4+i+1, pl]
            end
        end
        for i in 0:(h4 - 1)
            if y4 + i < maxY4
                left |= d.LeftLevelContext[y4+i+1, pl] | d.LeftDcContext[y4+i+1, pl]
            end
        end
        bsize = av1_plane_residual_size(d, d.MiSize, plane)
        ctx = (above != 0) + (left != 0) + 7
        av1_block_width(bsize) * av1_block_height(bsize) > w * h && (ctx += 3)
    end
    all_zero = av1_sym(d, cdf.txb_skip, 2, ctx + 1, txSzCtx + 1) == 1
    if all_zero
        if plane == 0
            for i in 0:(w4 - 1), j in 0:(h4 - 1)
                (x4 + i < d.MiCols && y4 + j < d.MiRows) && (d.TxTypes[x4+i+1, y4+j+1] = AV1_DCT_DCT)
            end
        end
    else
        plane == 0 && av1_transform_type!(d, x4, y4, txSz)
        d.PlaneTxType = av1_compute_tx_type(d, plane, txSz, x4, y4)
        scan = av1_get_scan(d, txSz)
        txClass = av1_tx_class(d.PlaneTxType)
        eobMultisize = min(av1_txw_log2(txSz), 5) + min(av1_txh_log2(txSz), 5) - 4
        ectx = txClass == 0 ? 0 : 1
        eobPt = 1 + if eobMultisize == 0
            av1_sym(d, cdf.eob_pt_16, 5, ectx + 1, ptype + 1)
        elseif eobMultisize == 1
            av1_sym(d, cdf.eob_pt_32, 6, ectx + 1, ptype + 1)
        elseif eobMultisize == 2
            av1_sym(d, cdf.eob_pt_64, 7, ectx + 1, ptype + 1)
        elseif eobMultisize == 3
            av1_sym(d, cdf.eob_pt_128, 8, ectx + 1, ptype + 1)
        elseif eobMultisize == 4
            av1_sym(d, cdf.eob_pt_256, 9, ectx + 1, ptype + 1)
        elseif eobMultisize == 5
            av1_sym(d, cdf.eob_pt_512, 10, ptype + 1)
        else
            av1_sym(d, cdf.eob_pt_1024, 11, ptype + 1)
        end
        eob = eobPt < 2 ? eobPt : (1 << (eobPt - 2)) + 1
        eobShift = max(-1, eobPt - 3)
        if eobShift >= 0
            if av1_sym(d, cdf.eob_extra, 2, eobPt - 3 + 1, ptype + 1, txSzCtx + 1) == 1
                eob += 1 << eobShift
            end
            for i in 1:(max(0, eobPt - 2) - 1)
                eobShift = max(0, eobPt - 2) - 1 - i
                av1_read_literal(d, 1) == 1 && (eob += 1 << eobShift)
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
        # the symbol decoder's state in locals for the coefficients
        data = d.data; stop = d.symbol_end >> 3; upd = !d.disable_cdf_update
        rng = d.SymbolRange; val = d.SymbolValue; kb = d.SymbolBits; bpos = d.SymbolPos
        cb = cdf.coeff_base; cbe = cdf.coeff_base_eob; cbr = cdf.coeff_br
        offB = ((txSzCtx * size(cb, 3) + ptype) * size(cb, 2)) * size(cb, 1) + 1
        offE = ((txSzCtx * size(cbe, 3) + ptype) * size(cbe, 2)) * size(cbe, 1) + 1
        offR = ((brCtxSz * size(cbr, 3) + ptype) * size(cbr, 2)) * size(cbr, 1) + 1
        @inbounds for c in (eob - 1):-1:0
            pos = Int(scan[c+1])
            row = pos >> bwl
            col = pos & (width - 1)
            if c == eob - 1
                # coeff_base_eob
                ctx2 = c == 0 ? 0 : c <= (height << bwl) ÷ 8 ? 1 : c <= (height << bwl) ÷ 4 ? 2 : 3
                level, rng, val, kb, bpos = av1_symbol_core(data, stop, rng, val, kb, bpos, cbe, offE + ctx2 * size(cbe, 1), 3, upd)
                level += 1
            else
                ctx2 = av1_base_ctx_pad(Lv, txSz, txClass, stride, row, col)
                level, rng, val, kb, bpos = av1_symbol_core(data, stop, rng, val, kb, bpos, cb, offB + ctx2 * size(cb, 1), 4, upd)
            end
            if level > 2
                bctx = av1_br_ctx_pad(Lv, txClass, stride, row, col)
                for _ in 1:4
                    coeff_br, rng, val, kb, bpos = av1_symbol_core(data, stop, rng, val, kb, bpos, cbr, offR + bctx * size(cbr, 1), 4, upd)
                    level += coeff_br
                    coeff_br < 3 && break
                end
            end
            Quant[pos+1] = level
            Lv[row*stride+col+1] = min(level, 15)
        end
        for c in 0:(eob - 1)
            pos = Int(scan[c+1])
            q = Int(Quant[pos+1])
            sign = 0
            if q != 0
                if c == 0
                    dcSign = 0
                    for k in 0:(w4 - 1)
                        if x4 + k < maxX4
                            sg = d.AboveDcContext[x4+k+1, pl]
                            sg == 1 ? (dcSign -= 1) : sg == 2 ? (dcSign += 1) : nothing
                        end
                    end
                    for k in 0:(h4 - 1)
                        if y4 + k < maxY4
                            sg = d.LeftDcContext[y4+k+1, pl]
                            sg == 1 ? (dcSign -= 1) : sg == 2 ? (dcSign += 1) : nothing
                        end
                    end
                    dctx = dcSign < 0 ? 1 : dcSign > 0 ? 2 : 0
                    dcs = cdf.dc_sign
                    sign, rng, val, kb, bpos = av1_symbol_core(data, stop, rng, val, kb, bpos, dcs,
                                                               (ptype * size(dcs, 2) + dctx) * size(dcs, 1) + 1, 2, upd)
                else
                    sign, rng, val, kb, bpos = av1_bool_core(data, stop, rng, val, kb, bpos)
                end
            end
            if q > 14
                length = 0
                while true
                    length += 1
                    bit, rng, val, kb, bpos = av1_bool_core(data, stop, rng, val, kb, bpos)
                    bit == 1 && break
                    length > 32 && av1_error("invalid Golomb code")
                end
                x = 1
                for _ in (length - 2):-1:0
                    bit, rng, val, kb, bpos = av1_bool_core(data, stop, rng, val, kb, bpos)
                    x = (x << 1) | bit
                end
                q = x + 14
            end
            (pos == 0 && q > 0) && (dcCategory = sign == 1 ? 1 : 2)
            q &= 0xFFFFF
            culLevel += q
            sign == 1 && (q = -q)
            @inbounds Quant[pos+1] = q
        end
        d.SymbolRange = rng; d.SymbolValue = val; d.SymbolBits = kb; d.SymbolPos = bpos
        culLevel = min(63, culLevel)
    end
    for i in 0:(w4 - 1)
        d.AboveLevelContext[x4+i+1, pl] = culLevel
        d.AboveDcContext[x4+i+1, pl] = dcCategory
    end
    for i in 0:(h4 - 1)
        d.LeftLevelContext[y4+i+1, pl] = culLevel
        d.LeftDcContext[y4+i+1, pl] = dcCategory
    end
    eob
end

"""
coeff_base's context from the padded levels `Lv` (stride `width + 4`, the levels at most 15, zeros past the block): as
the spec's get_coeff_base_ctx, without bounds checks.
"""
@inline function av1_base_ctx_pad(Lv::Vector{UInt8}, txSz::Int, txClass::Int, stride::Int, row::Int, col::Int)
    p = row * stride + col + 1
    @inbounds if txClass == 0
        (row == 0 && col == 0) && return 0
        mag = min(Int(Lv[p+1]), 3) + min(Int(Lv[p+stride]), 3) + min(Int(Lv[p+stride+1]), 3) + min(Int(Lv[p+2]), 3) +
              min(Int(Lv[p+2stride]), 3)
        return min((mag + 1) >> 1, 4) + Int(AV1_Coeff_Base_Ctx_Offset[min(col, 4)+1, min(row, 4)+1, txSz+1])
    end
    mag = 0
    @inbounds for idx in 1:5
        mag += min(Int(Lv[p + AV1_Sig_Ref_Diff_Offset[1, idx, txClass+1] * stride + AV1_Sig_Ref_Diff_Offset[2, idx, txClass+1]]), 3)
    end
    min((mag + 1) >> 1, 4) + Int(AV1_Coeff_Base_Pos_Ctx_Offset[min(txClass == 2 ? row : col, 2)+1])
end

"coeff_br's context (get_br_ctx) from the padded levels, as av1_base_ctx_pad's."
@inline function av1_br_ctx_pad(Lv::Vector{UInt8}, txClass::Int, stride::Int, row::Int, col::Int)
    p = row * stride + col + 1
    mag = 0
    @inbounds for idx in 1:3
        mag += Int(Lv[p + AV1_Mag_Ref_Offset_With_Tx_Class[1, idx, txClass+1] * stride +
                      AV1_Mag_Ref_Offset_With_Tx_Class[2, idx, txClass+1]])
    end
    mag = min((mag + 1) >> 1, 6)
    (row == 0 && col == 0) && return mag
    if txClass == 0
        return (row < 2 && col < 2) ? mag + 7 : mag + 14
    elseif txClass == 1
        return col == 0 ? mag + 7 : mag + 14
    end
    row == 0 ? mag + 7 : mag + 14
end

# --- loop restoration coefficients (5.11.57-58) ----------------------------------------------------------------------

function av1_read_lr!(d::AV1Decoder, r::Int, c::Int, bSize::Int)
    d.allow_intrabc && return nothing
    s = d.seq
    w = av1_bw4(bSize)
    h = av1_bh4(bSize)
    for plane in 0:(s.NumPlanes - 1)
        if d.FrameRestorationType[plane+1] != AV1_RESTORE_NONE
            subX = plane == 0 ? 0 : s.subsampling_x
            subY = plane == 0 ? 0 : s.subsampling_y
            unitSize = d.LoopRestorationSize[plane+1]
            unitRows = av1_count_units_in_frame(unitSize, av1_round2(d.FrameHeight, subY))
            unitCols = av1_count_units_in_frame(unitSize, av1_round2(d.UpscaledWidth, subX))
            unitRowStart = (r * (4 >> subY) + unitSize - 1) ÷ unitSize
            unitRowEnd = min(unitRows, ((r + h) * (4 >> subY) + unitSize - 1) ÷ unitSize)
            if d.use_superres
                numerator = (4 >> subX) * d.SuperresDenom
                denominator = unitSize * 8
            else
                numerator = 4 >> subX
                denominator = unitSize
            end
            unitColStart = (c * numerator + denominator - 1) ÷ denominator
            unitColEnd = min(unitCols, ((c + w) * numerator + denominator - 1) ÷ denominator)
            for unitRow in unitRowStart:(unitRowEnd - 1), unitCol in unitColStart:(unitColEnd - 1)
                av1_read_lr_unit!(d, plane, unitRow, unitCol)
            end
        end
    end
    nothing
end

function av1_decode_subexp_bool(d::AV1Decoder, numSyms::Int, k::Int)
    i = 0; mk = 0
    while true
        b2 = i > 0 ? k + i - 1 : k
        a = 1 << b2
        if numSyms <= mk + 3a
            return av1_read_ns_symbol(d, numSyms - mk) + mk
        elseif av1_read_literal(d, 1) == 1
            i += 1
            mk += a
        else
            return av1_read_literal(d, b2) + mk
        end
    end
end
function av1_inverse_recenter(r::Int, v::Int)
    v > 2r && return v
    (v & 1) == 1 ? r - ((v + 1) >> 1) : r + (v >> 1)
end
function av1_decode_signed_subexp_with_ref_bool(d::AV1Decoder, low::Int, high::Int, k::Int, r::Int)
    mx = high - low
    r -= low
    v = av1_decode_subexp_bool(d, mx, k)
    x = (r << 1) <= mx ? av1_inverse_recenter(r, v) : mx - 1 - av1_inverse_recenter(mx - 1 - r, v)
    x + low
end

function av1_read_lr_unit!(d::AV1Decoder, plane::Int, unitRow::Int, unitCol::Int)
    frt = d.FrameRestorationType[plane+1]
    restoration_type = if frt == AV1_RESTORE_WIENER
        av1_sym(d, d.cdf.use_wiener, 2) == 1 ? AV1_RESTORE_WIENER : AV1_RESTORE_NONE
    elseif frt == AV1_RESTORE_SGRPROJ
        av1_sym(d, d.cdf.use_sgrproj, 2) == 1 ? AV1_RESTORE_SGRPROJ : AV1_RESTORE_NONE
    else
        av1_sym(d, d.cdf.restoration_type, 3)
    end
    p = plane + 1
    d.LrType[p][unitCol+1, unitRow+1] = restoration_type
    if restoration_type == AV1_RESTORE_WIENER
        for pass in 1:2
            if plane > 0
                firstCoeff = 1
                d.LrWiener[p][1, pass, unitCol+1, unitRow+1] = 0
            else
                firstCoeff = 0
            end
            for j in (firstCoeff + 1):3
                v = av1_decode_signed_subexp_with_ref_bool(d, Int(AV1_Wiener_Taps_Min[j]), Int(AV1_Wiener_Taps_Max[j]) + 1,
                                                           Int(AV1_Wiener_Taps_K[j]), d.RefLrWiener[j, pass, p])
                d.LrWiener[p][j, pass, unitCol+1, unitRow+1] = v
                d.RefLrWiener[j, pass, p] = v
            end
        end
    elseif restoration_type == AV1_RESTORE_SGRPROJ
        set = av1_read_literal(d, 4)
        d.LrSgrSet[p][unitCol+1, unitRow+1] = set
        for i in 1:2
            radius = AV1_Sgr_Params[(i - 1) * 2 + 1, set+1]
            mn = Int(AV1_Sgrproj_Xqd_Min[i])
            mx = Int(AV1_Sgrproj_Xqd_Max[i])
            if radius != 0
                v = av1_decode_signed_subexp_with_ref_bool(d, mn, mx + 1, 4, d.RefSgrXqd[i, p])
            else
                v = 0
                i == 2 && (v = clamp((1 << 7) - d.RefSgrXqd[1, p], mn, mx))
            end
            d.LrSgrXqd[p][i, unitCol+1, unitRow+1] = v
            d.RefSgrXqd[i, p] = v
        end
    end
    nothing
end

# --- OBUs and frames (5.3, 7.4) --------------------------------------------------------------------------------------

"""
    av1_decode_frame(obus::Vector{UInt8}; filters=true, film_grain=true) -> AV1Picture

Decode the first shown frame of an AV1 bitstream in the low overhead format (the OBUs an AVIF item holds, with a
sequence header before them in the item's `av1C` configOBUs, or in the stream).
"""
function av1_decode_frame(obus::Vector{UInt8}; filters::Bool = true, film_grain::Bool = true)
    d = AV1Decoder()
    out = AV1Picture[]
    av1_decode_obus!(d, obus, out; filters, film_grain, first_only = true)
    isempty(out) && av1_error("no complete frame")
    out[1]
end

"""
    av1_decode_sequence(config, samples; film_grain=true) -> Vector{AV1Picture}

Decode a sequence's temporal units (each the OBUs of one sample, after the `config` OBUs, the av1C's configOBUs) with
one decoder, so that inter frames find their reference frames: the shown pictures, one per temporal unit.
"""
function av1_decode_sequence(config::Vector{UInt8}, samples::Vector{Vector{UInt8}}; film_grain::Bool = true,
                             limit::Int = typemax(Int))
    d = AV1Decoder()
    out = AV1Picture[]
    isempty(config) || av1_decode_obus!(d, config, out; film_grain)
    for smp in samples
        length(out) >= limit && break
        av1_decode_obus!(d, smp, out; film_grain)
    end
    out
end

"Decode the OBUs in `data`, pushing the shown pictures onto `out` (stopping after the first when `first_only`)."
function av1_decode_obus!(d::AV1Decoder, data::Vector{UInt8}, out::Vector{AV1Picture}; filters::Bool = true,
                          film_grain::Bool = true, first_only::Bool = false)
    d.data = data
    d.bitpos = 0
    n = length(data)
    while d.bitpos < 8n
        av1_f(d, 1)   # forbidden bit
        obu_type = av1_f(d, 4)
        obu_extension_flag = av1_f(d, 1) == 1
        obu_has_size_field = av1_f(d, 1) == 1
        av1_f(d, 1)
        temporal_id = spatial_id = 0
        if obu_extension_flag
            temporal_id = av1_f(d, 3)
            spatial_id = av1_f(d, 2)
            av1_f(d, 3)
        end
        obu_size = obu_has_size_field ? av1_leb128(d) : n - d.bitpos ÷ 8
        start = d.bitpos
        stop = start + 8 * obu_size
        stop <= 8n || av1_error("truncated OBU")
        # (operating point 0: drop the layers it leaves out)
        if obu_type != AV1_OBU_SEQUENCE_HEADER && obu_type != AV1_OBU_TEMPORAL_DELIMITER && obu_extension_flag &&
           d.seen_seq && !isempty(d.seq.operating_point_idc)
            idc = d.seq.operating_point_idc[1]
            if idc != 0 && (((idc >> temporal_id) & 1) == 0 || ((idc >> (spatial_id + 8)) & 1) == 0)
                d.bitpos = stop
                continue
            end
        end
        if obu_type == AV1_OBU_SEQUENCE_HEADER
            av1_sequence_header!(d)
            d.seen_seq = true
        elseif obu_type == AV1_OBU_TEMPORAL_DELIMITER
            d.seen_frame_header = false
        elseif obu_type == AV1_OBU_FRAME_HEADER || obu_type == AV1_OBU_FRAME || obu_type == AV1_OBU_REDUNDANT_FRAME_HEADER
            d.seen_seq || av1_error("frame before the sequence header")
            if !d.seen_frame_header
                obu_type == AV1_OBU_REDUNDANT_FRAME_HEADER && av1_error("a redundant frame header without a frame")
                av1_uncompressed_header!(d)
                if d.show_existing_frame
                    av1_show_existing_frame!(d, out; film_grain)
                else
                    av1_setup_frame!(d)
                    d.seen_frame_header = true
                end
            end
            if obu_type == AV1_OBU_FRAME
                av1_byte_alignment(d)
                if av1_tile_group!(d, (stop - d.bitpos) ÷ 8)
                    av1_decode_frame_wrapup!(d, out; filters, film_grain)
                    d.seen_frame_header = false
                end
            end
        elseif obu_type == AV1_OBU_TILE_GROUP
            d.seen_frame_header || av1_error("tile group before the frame header")
            if av1_tile_group!(d, obu_size)
                av1_decode_frame_wrapup!(d, out; filters, film_grain)
                d.seen_frame_header = false
            end
        end
        d.bitpos = stop
        (first_only && !isempty(out)) && break
    end
    nothing
end

"The visible part of the (upscaled, filtered) frame, with its film grain unless `film_grain` is false."
av1_picture(d::AV1Decoder; film_grain::Bool = true) =
    av1_make_picture(d.seq, d.CurrFrame, d.UpscaledWidth, d.FrameHeight, d.film_grain, film_grain)

function av1_make_picture(s::AV1SequenceHeader, frame::Vector{Matrix{UInt16}}, w::Int, h::Int, grain::AV1FilmGrainParams,
                          film_grain::Bool)
    planes = Matrix{UInt16}[]
    for p in 1:s.NumPlanes
        sx = p == 1 ? 0 : s.subsampling_x
        sy = p == 1 ? 0 : s.subsampling_y
        pw = (w + sx) >> sx
        ph = (h + sy) >> sy
        push!(planes, frame[p][1:pw, 1:ph])
    end
    if film_grain && grain.apply
        av1_apply_film_grain!(planes, grain, s.BitDepth, s.mono_chrome, s.subsampling_x, s.subsampling_y,
                              s.matrix_coefficients, w, h)
    end
    AV1Picture(w, h, s.BitDepth, s.subsampling_x, s.subsampling_y, s.mono_chrome, planes, s.color_primaries,
               s.transfer_characteristics, s.matrix_coefficients, s.color_range, grain.apply)
end
