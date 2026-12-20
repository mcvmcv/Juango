# JuangoCMS's AVIF codec (src/imaging/av1_*.jl, avif.jl): the AV1 decoder against files from libaom, rav1e and SVT-AV1
# (through libavif), compared exactly with dav1d's planes (film grain applied), and libavif's YUV to RGB conversion; the encoder's files
# against dav1d's planes of them, its lossless round trips, alpha, odd sizes, and the AVIF container. The fixtures in fixtures/images/avif were made with libavif 1.2.1 (libaom 3.12, rav1e 0.7,
# SVT-AV1 2.3); dav1d.sha1 holds the SHA-1 of dav1d's planes of each.
# julia --project=test lib/JuangoCMS/test/cms_avif.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

const AVT_IMG = JuangoCMS.Imaging
const AVT_DIR = joinpath(@__DIR__, "fixtures", "images", "avif")
avt_file(name) = read(joinpath(AVT_DIR, name))

"The planes of a decoded picture as the reference decoder writes them: 8-bit, or 16-bit little-endian samples."
function avt_plane_bytes(planes, depth)
    io = IOBuffer()
    for p in planes
        for y in 1:size(p, 2), x in 1:size(p, 1)
            depth > 8 ? write(io, htol(UInt16(p[x, y]))) : write(io, UInt8(p[x, y]))
        end
    end
    take!(io)
end

"Our decode of a fixture's primary item (and its alpha item), or of a raw AV1 stream (name.obu): the planes, with the
reference's header fields."
function avt_decode_planes(name::AbstractString)
    endswith(name, ".obu") || return avt_decode_planes(avt_file(name * ".avif"))
    pic = AVT_IMG.av1_decode_frame(avt_file(name))
    fmt = pic.mono_chrome ? 4 : pic.subsampling_x == 0 ? 1 : pic.subsampling_y == 0 ? 2 : 3
    "$(pic.width) $(pic.height) $(pic.bit_depth) $fmt 0", bytes2hex(Juango.SHA.sha1(avt_plane_bytes(pic.planes, pic.bit_depth)))
end
function avt_decode_planes(b::Vector{UInt8})
    f = AVT_IMG.avif_parse(b)
    it = f.items[f.primary]
    pic = AVT_IMG.avif_decode_planes(f, it)
    planes = copy(pic.planes)
    alpha = 0
    for (id, a) in f.items
        if f.primary in get(a.refs, "auxl", Int[]) && AVT_IMG.avif_is_alpha(f, a)
            push!(planes, AVT_IMG.avif_decode_planes(f, a).planes[1])
            alpha = 1
        end
    end
    fmt = pic.mono_chrome ? 4 : pic.subsampling_x == 0 ? 1 : pic.subsampling_y == 0 ? 2 : 3
    "$(pic.width) $(pic.height) $(pic.bit_depth) $fmt $alpha", bytes2hex(Juango.SHA.sha1(avt_plane_bytes(planes, pic.bit_depth)))
end

"""
Our decode of every frame of a raw AV1 stream (`obu`) or an AVIF image sequence: the first frame's header fields and the
frame count, the SHA-1 of every frame's planes (and alpha) in turn, and the durations in milliseconds.
"""
function avt_sequence_planes(b::Vector{UInt8}; obu::Bool = false)
    if obu
        pics = AVT_IMG.av1_decode_sequence(UInt8[], [b])
        alphas = nothing
        durations = zeros(Int, length(pics))
    else
        f = AVT_IMG.avif_parse(b)
        t = AVT_IMG.avif_color_track(f)
        pics = AVT_IMG.avif_track_pictures(f, t)
        alphas = nothing
        for a in f.tracks
            a.auxl == t.id && (alphas = AVT_IMG.avif_track_pictures(f, a))
        end
        durations = AVT_IMG.decode_avif_frames(b)[2]
    end
    io = IOBuffer()
    for (k, pic) in enumerate(pics)
        write(io, avt_plane_bytes(pic.planes, pic.bit_depth))
        alphas === nothing || write(io, avt_plane_bytes(alphas[k].planes, pic.bit_depth))
    end
    p = pics[1]
    fmt = p.mono_chrome ? 4 : p.subsampling_x == 0 ? 1 : p.subsampling_y == 0 ? 2 : 3
    ("$(p.width) $(p.height) $(p.bit_depth) $fmt $(alphas === nothing ? 0 : 1) $(length(pics))",
     bytes2hex(Juango.SHA.sha1(take!(io))), join(durations, ","))
end

function avt_max_diff(a::AVT_IMG.Raster, b::AVT_IMG.Raster)
    (a.width, a.height) == (b.width, b.height) || return typemax(Int)
    a4 = AVT_IMG.convert_channels(a, 4).data
    b4 = AVT_IMG.convert_channels(b, 4).data
    maximum(abs(Int(a4[i]) - Int(b4[i])) for i in eachindex(a4))
end

@testset "AVIF: the AV1 decoder against dav1d (libaom, rav1e and SVT-AV1 files)" begin
    refs = [split(l) for l in eachline(joinpath(AVT_DIR, "dav1d.sha1")) if !startswith(l, "#") && !isempty(strip(l))]
    @test length(refs) == 26
    for r in refs
        name = r[1]
        header, sha = avt_decode_planes(name)
        # aom_420: deblocking and Wiener restoration; aom_444_10, aom_444_12_odd: 4:4:4 at 10 and 12 bits, self-guided
        # restoration, an odd size; aom_qm_dq: quantizer matrices; aom_deltaq_444_10: delta q and delta lf;
        # aom_screen: palette; aom_intrabc: palette and intra block copy; aom_grid: a 2×2 grid; rav1e_*:
        # segmentation, CDEF, restoration, 4:2:2; svt_superres: super-resolution and CDEF; aom_alpha: an alpha item;
        # aom_grain_*: film grain (libaom's test vectors: 4:2:0 without overlap, 4:2:2 at 12 bits, 4:4:4 at 10 bits,
        # chroma scaled from luma, monochrome, and clip_to_restricted_range set by hand in aom_grain_clip_444_10);
        # aom_superres_*.obu: raw libaom streams with super-resolution at odd sizes (37×29 at 9/8 and 16/8, 95×67
        # in 4:2:0, 4:2:2 and 10-bit 4:4:4), each with Wiener restoration
        @test (name, header, sha) == (name, join(r[2:6], " "), r[7])
    end
end

@testset "AVIF: inter frames and image sequences against dav1d" begin
    # aom_inter_*.obu: raw libaom streams (a moving, rotating and zooming picture) decoded whole: dual: compound
    # prediction (wedge, difference-weighted, average and distance-weighted), inter-intra (smooth and wedge), OBMC, local
    # and global warps and dual interpolation filters; altref: hidden frames shown later with show_existing_frame;
    # skipmode: skip mode; resize: reference frames of another size (scaled prediction); superres: super-resolution in
    # inter frames; grain: film grain on inter frames (and loaded from the reference); 422, 422_10 and 12_444: other
    # formats and depths. *_seq*.avif: libavif image sequences (libaom with an alpha track, rav1e, SVT-AV1 at 10 bits)
    refs = [split(l) for l in eachline(joinpath(AVT_DIR, "dav1d_frames.sha1")) if !startswith(l, "#") && !isempty(strip(l))]
    @test length(refs) == 12
    for r in refs
        name = r[1]
        @test (name, avt_sequence_planes(avt_file(name); obu = endswith(name, ".obu"))...) ==
              (name, join(r[2:7], " "), r[8], r[9])
    end
    # a sequence opens as its first frame, animated; its frames come as rasters with their durations and loop count
    img = AVT_IMG.open_image(avt_file("aom_seq_alpha.avif"))
    @test (AVT_IMG.get_size(img), img.channels, AVT_IMG.get_frame_count(img), AVT_IMG.has_animation(img)) ==
          ((45, 30), 4, 5, true)
    frames, durations, loop = AVT_IMG.decode_avif_frames(avt_file("aom_seq_alpha.avif"))
    @test (length(frames), durations, loop) == (5, [40, 50, 60, 70, 80], 2)
    @test frames[1] == img && frames[2] != frames[1]
    @test AVT_IMG.decode_avif_frames(avt_file("svt_seq_10.avif"))[3] == 0
end

@testset "AVIF: decode_avif's RGB against libavif's" begin
    # libavif's YUV to RGB, bilinear chroma upsampling (libavif's own goes through libyuv's fixed-point arithmetic, so
    # a few samples round differently: nearly all within 1, and none by more than 4)
    for name in ("aom_420", "aom_alpha", "aom_mono", "rav1e_422_10")
        img = AVT_IMG.open_image(avt_file("$name.avif"))
        ref = AVT_IMG.open_image(avt_file("$name.ref.png"))
        a4 = AVT_IMG.convert_channels(img, 4).data
        b4 = AVT_IMG.convert_channels(ref, 4).data
        near = count(i -> abs(Int(a4[i]) - Int(b4[i])) <= 1, eachindex(a4)) / length(a4)
        @test (name, img.format, avt_max_diff(img, ref) <= 4, near > 0.97) == (name, :avif, true, true)
    end
    @test AVT_IMG.has_alpha(AVT_IMG.open_image(avt_file("aom_alpha.avif")))
    @test AVT_IMG.open_image(avt_file("aom_mono.avif")).channels == 1
    # irot 1 (a quarter turn anticlockwise) and imir 0 (top and bottom exchanged), which libavif leaves to the caller
    rot = AVT_IMG.open_image(avt_file("aom_irot.avif"))
    ref = AVT_IMG.avif_flip_tb(AVT_IMG.avif_rotate_ccw(AVT_IMG.open_image(avt_file("aom_irot.ref.png"))))
    @test AVT_IMG.get_size(rot) == (72, 96) && avt_max_diff(rot, ref) <= 4
    @test AVT_IMG.image_dimensions(avt_file("aom_grid.avif")) == (128, 128)
    @test AVT_IMG.get_size(AVT_IMG.open_image(avt_file("aom_grid.avif"))) == (128, 128)
    @test AVT_IMG.get_size(AVT_IMG.open_image(avt_file("svt_superres.avif"))) == (128, 128)
    # broken files
    good = avt_file("aom_420.avif")
    @test_throws AVT_IMG.ImageDecodeError AVT_IMG.open_image(good[1:div(length(good), 2)])
    @test_throws AVT_IMG.ImageDecodeError AVT_IMG.open_image(good[1:40])
end

"A screen-like image: three colours in glyph-ish runs over a grey ramp."
function avt_screen_image()
    cols = ((20, 20, 30), (240, 240, 235), (200, 40, 40))
    data = UInt8[]
    for y in 0:47, x in 0:63
        append!(data, y < 40 ? cols[((x ÷ 3) + (y ÷ 5) + (x * y) % 7) % 3 + 1] : (4x, 4x, 4x))
    end
    AVT_IMG.Raster(64, 48, 3, data)
end

"A text-like screen image: three lines of glyphs, again and again (intra block copy's)."
function avt_text_image(W, H)
    data = UInt8[]
    for y in 0:(H - 1), x in 0:(W - 1)
        ly = y % 42; line = ly ÷ 14; gy = ly % 14
        cx = x ÷ 7; gx = x % 7
        g = (cx * 5 + line * 3) % 11
        on = 1 <= gx <= 5 && 2 <= gy <= 11 && ((g * 37 + gx * 13 + gy * 7) % 5 < 2)
        append!(data, on ? (g == 0 ? (200, 40, 40) : (20, 20, 30)) : (240, 240, 235))
    end
    AVT_IMG.Raster(W, H, 3, data)
end

"A 192×128 photo-like image for adaptive quantization: smooth gradients on the left, texture on the right."
function avt_aq_image()
    data = UInt8[]
    for y in 0:127, x in 0:191
        v = x < 96 ? 60 + (x + y) ÷ 3 : (x * 7 + y * 3 + ((x * y) % 23) * 5 + ((x ÷ 9 + y ÷ 7) % 4) * 30) % 256
        append!(data, (UInt8(v), UInt8((v + 2y) % 256), UInt8(255 - v)))
    end
    AVT_IMG.Raster(192, 128, 3, data)
end

"A textured plane for the loop filter test (integers only, so the same everywhere)."
avt_lf_pattern(W, H, k) = [UInt8((x * (7 + k) + y * 3 + ((x * y) % 23) * 5 + ((x ÷ 9 + y ÷ 7 + k) % 4) * 30) % 256)
                           for x in 0:(W - 1), y in 0:(H - 1)]

@testset "AVIF: segmentation and per-plane delta loop filter levels against dav1d" begin
    # libaom, rav1e and SVT-AV1 don't write segments that change the loop filter's levels, nor delta_lf_multi: the
    # encoder's test pattern does (segments 1-3 with LF_Y_V, LF_Y_H, LF_U and LF_V; delta_lf_present with
    # delta_lf_multi, each superblock's four levels moving by up to 32). dav1d 1.5.1's planes of each.
    for (name, W, H, q, mono, ss, bd, sha) in (
            ("4:2:0", 200, 136, 61, false, 1, 8, "d910d61c32defa3a3fd4a03cf610f940f2a56ee8"),
            ("10-bit 4:4:4", 150, 100, 40, false, 0, 10, "1e97d35235094148a16dd9278568036d21bdd63c"),
            ("monochrome", 130, 70, 55, true, 1, 8, "8e7dfbd444b398926ce5f52efa4d59e4cc619c73"),
            ("4:2:2", 140, 90, 75, false, 2, 8, "6cf9d53f367064d70c607392877fd18c22ad8db5"))
        Y = avt_lf_pattern(W, H, 0)
        cw = ss == 0 ? W : (W + 1) >> 1
        ch = ss == 1 ? (H + 1) >> 1 : H
        planes = mono ? [Y] : [Y, avt_lf_pattern(cw, ch, 1), avt_lf_pattern(cw, ch, 2)]
        bd == 10 && (planes = [UInt16.(p) .* UInt16(4) for p in planes])
        _, obus, _, st = AVT_IMG.av1_encode_planes(planes, W, H; quality = q, subsampling = ss, bitdepth = bd,
                                                   lftest = true, colour = !mono)
        # (the encoder's reconstruction is the decoder's, before the loop filters: delta_q is on, at 0)
        @test (name, AVT_IMG.av1_decode_frame(obus; filters = false).planes[1] == st.d.CurrFrame[1][1:W, 1:H]) == (name, true)
        d = AVT_IMG.AV1Decoder()
        out = AVT_IMG.AV1Picture[]
        AVT_IMG.av1_decode_obus!(d, obus, out)
        @test (name, d.segmentation_enabled, d.LastActiveSegId, d.delta_lf_present, d.delta_lf_multi) == (name, true, 3, true, true)
        pic = out[1]
        @test (name, bytes2hex(Juango.SHA.sha1(avt_plane_bytes(pic.planes, pic.bit_depth)))) == (name, sha)
    end
end

@testset "AVIF: the encoder" begin
    src = AVT_IMG.open_image(read(joinpath(@__DIR__, "fixtures", "images", "codecs", "src.png")))
    srca = AVT_IMG.open_image(read(joinpath(@__DIR__, "fixtures", "images", "codecs", "srca.png")))
    psnr(a, b) = (se = sum((Float64(a.data[i]) - Float64(b.data[i]))^2 for i in eachindex(a.data));
                  10 * log10(255^2 * length(a.data) / max(se, 1e-9)))
    # lossy: 4:2:0 and 4:4:4, the quality setting's size and fidelity
    for ss in ("4:2:0", "4:4:4")
        lo = AVT_IMG.save_as_avif(src; quality = 20, subsampling = ss)
        hi = AVT_IMG.save_as_avif(src; quality = 90, subsampling = ss)
        @test AVT_IMG.image_format(lo) === :avif && length(lo) < length(hi)
        dlo = AVT_IMG.open_image(lo)
        dhi = AVT_IMG.open_image(hi)
        @test AVT_IMG.get_size(dhi) == (45, 30) && dhi.channels == 3
        @test (ss, psnr(dlo, src) < psnr(dhi, src), psnr(dhi, src) > (ss == "4:4:4" ? 38 : 30)) == (ss, true, true)
    end
    # the planes dav1d 1.5.1 decodes from these files (so dav1d reads the encoder's files as Juango's decoder does): with
    # CDEF, Wiener restoration, chroma from luma and rectangular partitions; 4:2:2 and 10-bit; the faster and slower
    # speeds; and screen-like images (palettes, intra block copy)
    screen = avt_screen_image()
    text = avt_text_image(256, 128)
    aqimg = avt_aq_image()
    for (name, bytes, header, sha) in (
            ("4:2:0", AVT_IMG.save_as_avif(src; quality = 61), "45 30 8 3 0", "e5159c2400e5ccf45559ff74e3ac306c407d240a"),
            ("4:4:4", AVT_IMG.save_as_avif(src; quality = 61, subsampling = "4:4:4"), "45 30 8 1 0", "76b7a1732bdb4ce48ac84a9bac96b7bf99370101"),
            ("4:2:2", AVT_IMG.save_as_avif(src; quality = 61, subsampling = "4:2:2"), "45 30 8 2 0", "d31dd0d71d41e39ea06c0675ba7045524b40f335"),
            ("alpha", AVT_IMG.save_as_avif(srca; quality = 50), "45 30 8 3 1", "bf814487eb287fecfea24959cfdc890bd970f1a9"),
            ("lossless", AVT_IMG.save_as_avif(srca; lossless = true), "45 30 8 1 1", "2095f1832b96c00ada7ba627be302be047aa892e"),
            ("10-bit", AVT_IMG.save_as_avif(src; quality = 61, depth = 10), "45 30 10 3 0", "9ba3ea07f7ead11178f3d26de1ff0c1bc5863a96"),
            ("10-bit 4:2:2", AVT_IMG.save_as_avif(src; quality = 61, depth = 10, subsampling = "4:2:2"), "45 30 10 2 0", "8491c4085d6e21917f01a10454ac2c30ebce2ba6"),
            ("10-bit alpha", AVT_IMG.save_as_avif(srca; quality = 50, depth = 10), "45 30 10 3 1", "4f271ed3a84e2ddc35b88446f0003d072008b4c4"),
            ("12-bit", AVT_IMG.save_as_avif(src; quality = 61, depth = 12), "45 30 12 3 0", "76099281650599ab87c1e54a68f4ff557f2ee12b"),
            ("12-bit 4:2:2", AVT_IMG.save_as_avif(src; quality = 61, depth = 12, subsampling = "4:2:2"), "45 30 12 2 0", "d45173c8a059fcec99e6ddc66b60b7514b355643"),
            ("12-bit alpha", AVT_IMG.save_as_avif(srca; quality = 50, depth = 12), "45 30 12 3 1", "0d51ebb007fff271f84c37d019d23949d5e6302d"),
            ("speed 2", AVT_IMG.save_as_avif(src; quality = 61, speed = 2), "45 30 8 3 0", "4ac2eb6b87bb3720721b14521d1c212808551163"),
            ("speed 9", AVT_IMG.save_as_avif(src; quality = 61, speed = 9), "45 30 8 3 0", "b057bebf0529c282178dd75a2980d4c46ffdd7f5"),
            ("adaptive quantization", AVT_IMG.save_as_avif(aqimg; quality = 50, aq = true), "192 128 8 3 0", "3ec9756c73da37eda8a1d480a2e8a5a6a0c0ec4d"),
            ("screen", AVT_IMG.save_as_avif(screen; quality = 61), "64 48 8 3 0", "9f11842eb747fb3a49f2ed487b6af657dc9586c4"),
            ("intra block copy", AVT_IMG.save_as_avif(text; quality = 61), "256 128 8 3 0", "88d1d430dcb1d0670db0ed8336447e5453108aae"),
            ("lossless intra block copy", AVT_IMG.save_as_avif(text; lossless = true), "256 128 8 1 0", "ae9dad65e0dafd8b83188a2fbe508fdcba143d27"))
        @test (name, avt_decode_planes(bytes)...) == (name, header, sha)
    end
    # (the screen-like image has palettes; the photo hasn't)
    scry = [screen.data[(y*64+x)*3+1] for x in 0:63, y in 0:47]
    _, sobus, _, st = AVT_IMG.av1_encode_planes([scry], 64, 48; quality = 61, colour = false)
    @test st.screen && any(b -> b.pal.ny > 0, values(st.fblocks))
    # (the encoder's reconstruction is what a decoder sees, before the loop filters: no drift)
    @test AVT_IMG.av1_decode_frame(sobus; filters = false).planes[1] == st.d.CurrFrame[1][1:64, 1:48]
    # (the text copies its lines: intra block copy, no drift either)
    texty = [text.data[(y*256+x)*3+1] for x in 0:255, y in 0:127]
    _, tobus, _, tt = AVT_IMG.av1_encode_planes([texty], 256, 128; quality = 61, colour = false)
    @test tt.d.allow_intrabc && any(b -> b.ibc, values(tt.fblocks))
    @test AVT_IMG.av1_decode_frame(tobus; filters = false).planes[1] == tt.d.CurrFrame[1][1:256, 1:128]
    srcy = [src.data[(y*45+x)*3+1] for x in 0:44, y in 0:29]
    @test !AVT_IMG.av1_encode_planes([srcy], 45, 30; quality = 61, colour = false)[4].screen
    # 10 bits: finer steps than 8, the same picture
    d10 = AVT_IMG.open_image(AVT_IMG.save_as_avif(src; quality = 90, depth = 10))
    @test psnr(d10, src) > 30 && AVT_IMG.avif_parse(AVT_IMG.save_as_avif(src; depth = 10)).items[1] !== nothing
    # (adaptive quantization: the busier 64×64s coarser, coded as delta_q, no drift)
    aqy = [aqimg.data[(y*192+x)*3+1] for x in 0:191, y in 0:127]
    _, aobus, _, at = AVT_IMG.av1_encode_planes([aqy], 192, 128; quality = 50, colour = false, aq = true)
    @test at.d.delta_q_present && at.sbq[1, 1] < at.sbq[3, 1] && !AVT_IMG.av1_encode_planes([aqy], 192, 128;
                                                                         quality = 50, colour = false)[4].d.delta_q_present
    @test AVT_IMG.av1_decode_frame(aobus; filters = false).planes[1] == at.d.CurrFrame[1][1:192, 1:128]
    # the same bytes each time
    @test AVT_IMG.save_as_avif(src; quality = 50) == AVT_IMG.save_as_avif(src; quality = 50)
    @test AVT_IMG.save_as(src, "avif"; quality = 50) == AVT_IMG.save_as_avif(src; quality = 50)
    # alpha: an auxiliary image
    a = AVT_IMG.open_image(AVT_IMG.save_as_avif(srca; quality = 80))
    @test a.channels == 4 && maximum(abs(Int(a.data[i]) - Int(srca.data[i])) for i in 4:4:length(a.data)) <= 16
    # lossless: RGB with the identity matrix, alpha and grey exact
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(src; lossless = true)) == src
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(srca; lossless = true)) == srca
    grey = AVT_IMG.convert_channels(src, 1)
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(grey; lossless = true)) == grey
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(grey; quality = 70)).channels == 1
    # odd sizes, one pixel, a flat colour, and a frame wider than 64 superblock columns' worth of 4:2:0 chroma
    for (w, h) in ((1, 1), (7, 3), (65, 9), (130, 66))
        r = AVT_IMG.resize(src, (w, h))
        d = AVT_IMG.open_image(AVT_IMG.save_as_avif(r; quality = 95))
        @test (w, h, AVT_IMG.get_size(d), psnr(d, r) > 30) == (w, h, (w, h), true)
        @test AVT_IMG.open_image(AVT_IMG.save_as_avif(r; lossless = true)) == r
    end
    flat = AVT_IMG.Raster(40, 24, (10, 200, 30))
    @test avt_max_diff(AVT_IMG.open_image(AVT_IMG.save_as_avif(flat; quality = 61)), flat) <= 2
    # the container: ftyp avif, the primary item's ispe, pixi, av1C and colr, an alpha item's auxC and auxl reference
    b = AVT_IMG.save_as_avif(srca)
    f = AVT_IMG.avif_parse(b)
    it = f.items[f.primary]
    @test String(b[5:12]) == "ftypavif" && AVT_IMG.image_dimensions(b) == (45, 30)
    @test all(t -> AVT_IMG.avif_prop(f, it, t) !== nothing, ("ispe", "pixi", "av1C", "colr"))
    @test AVT_IMG.avif_nclx(f, it)[1:3] == (1, 13, 6)
    @test count(a -> f.primary in get(a.refs, "auxl", Int[]) && AVT_IMG.avif_is_alpha(f, a), collect(values(f.items))) == 1
    @test_throws ArgumentError AVT_IMG.save_as_avif(src; subsampling = "4:1:1")
    @test_throws ArgumentError AVT_IMG.save_as_avif(src; depth = 16)
    # image sequences: a key frame, then inter frames (full sequence headers), an alpha track, the loop count in the edit list;
    # the planes dav1d (through libavif 1.2.1, which reads repetitionCount 2 and -1 from these) decodes from them
    frames, durations, _ = AVT_IMG.decode_avif_frames(avt_file("aom_seq_alpha.avif"))
    anim = AVT_IMG.save_as_avif_animated(frames, durations; loop = 3, quality = 70)
    @test String(anim[5:12]) == "ftypavis"
    @test avt_sequence_planes(anim) ==
          ("45 30 8 3 1 5", "fe20345990f03b84f3240118ca915d9c670ecf92", "40,50,60,70,80")
    f2, d2, l2 = AVT_IMG.decode_avif_frames(anim)
    @test (length(f2), d2, l2, f2[1].channels) == (5, durations, 3, 4)
    @test all(avt_max_diff(f2[k], frames[k]) <= 40 for k in 1:5)
    # (the first frame is the primary item too)
    @test AVT_IMG.avif_parse(anim).primary == 1 && AVT_IMG.has_animation(AVT_IMG.open_image(anim))
    rgb = AVT_IMG.decode_avif_frames(avt_file("rav1e_seq.avif"))[1]
    ll = AVT_IMG.save_as_avif_animated(rgb, durations; lossless = true)
    @test avt_sequence_planes(ll) == ("45 30 8 1 0 5", "cb74ec8ddfa6aa4f4b4a09296b1e8e6ac70276c6", "40,50,60,70,80")
    f3, _, l3 = AVT_IMG.decode_avif_frames(ll)
    @test [f.data for f in f3] == [f.data for f in rgb] && l3 == 0
    @test_throws ArgumentError AVT_IMG.save_as_avif_animated(AVT_IMG.Raster[], Int[])
    # inter frames: a textured picture moving 3 right and 2 down each frame (dav1d's planes); smaller than key frames,
    # the first frame the only sync sample
    big = [UInt8((x * 7 + y * 3 + ((x * y) % 23) * 5 + ((x ÷ 9 + y ÷ 7) % 4) * 30) % 256) for x in 0:139, y in 0:99]
    moving = [AVT_IMG.Raster(96, 64, 3, vcat([UInt8[big[x+1+3k, y+1+2k], big[x+1+3k, y+1+2k] ÷ 2, 255 - big[x+1+3k, y+1+2k]]
                                              for y in 0:63 for x in 0:95]...)) for k in 0:3]
    inter = AVT_IMG.save_as_avif_animated(moving, [100, 100, 100, 100]; quality = 61)
    @test avt_sequence_planes(inter) == ("96 64 8 3 0 4", "ab96210cb65ab894ff11b7385e8a8b5dc15ba17d", "100,100,100,100")
    keyonly = sum(length(AVT_IMG.avif_encode_raster(f, false; quality = 61, still = false)[1][1]) for f in moving)
    @test length(inter) < 0.8keyonly
    i = findfirst(codeunits("stss"), inter)
    @test i !== nothing && inter[last(i)+5:last(i)+12] == UInt8[0, 0, 0, 1, 0, 0, 0, 1]
end
