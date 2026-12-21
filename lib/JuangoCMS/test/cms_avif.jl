# JuangoCMS's AVIF reading and writing (src/imaging/avif.jl, through libavif: dav1d decodes, libaom encodes): files from
# libaom, rav1e and SVT-AV1 (fixtures/images/avif, made with libavif 1.2.1) against their reference decodes, image
# sequences, irot and imir, broken files; the encoder's settings (quality, subsampling, depth, speed, lossless, alpha),
# odd sizes, the container and image sequences.
# julia --project=test lib/JuangoCMS/test/cms_avif.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

const AVT_IMG = JuangoCMS.Imaging
const AVT_DIR = joinpath(@__DIR__, "fixtures", "images", "avif")
avt_file(name) = read(joinpath(AVT_DIR, name))

function avt_max_diff(a::AVT_IMG.Raster, b::AVT_IMG.Raster)
    (a.width, a.height) == (b.width, b.height) || return typemax(Int)
    a4 = AVT_IMG.convert_channels(a, 4).data
    b4 = AVT_IMG.convert_channels(b, 4).data
    maximum(abs(Int(a4[i]) - Int(b4[i])) for i in eachindex(a4))
end

@testset "AVIF: reading files from libaom, rav1e and SVT-AV1" begin
    # every fixture: 4:2:0, 4:2:2 and 4:4:4 at 8, 10 and 12 bits, monochrome, film grain, a grid, intra block copy,
    # palettes, quantizer matrices, super-resolution, alpha
    for name in ("aom_420", "aom_444_10", "aom_444_12_odd", "aom_alpha", "aom_deltaq_444_10", "aom_grain_420",
                 "aom_grain_422_12", "aom_grain_444_10", "aom_grain_cfl", "aom_grain_clip_444_10", "aom_grain_mono", "aom_grid",
                 "aom_intrabc", "aom_mono", "aom_qm_dq", "aom_screen", "rav1e_420", "rav1e_422_10", "svt_420_10", "svt_superres")
        b = avt_file("$name.avif")
        img = AVT_IMG.open_image(b)
        @test (name, img.format, AVT_IMG.get_size(img)) == (name, :avif, AVT_IMG.image_dimensions(b))
    end
    # exactly as Pillow 13 (libavif 1.4, dav1d) decodes them (the .ref.png files)
    for name in ("aom_420", "aom_alpha", "aom_mono", "rav1e_422_10")
        img = AVT_IMG.open_image(avt_file("$name.avif"))
        ref = AVT_IMG.open_image(avt_file("$name.ref.png"))
        @test (name, avt_max_diff(img, ref)) == (name, 0)
    end
    @test AVT_IMG.has_alpha(AVT_IMG.open_image(avt_file("aom_alpha.avif")))
    @test AVT_IMG.open_image(avt_file("aom_mono.avif")).channels == 1
    # irot 1 (a quarter turn anticlockwise) and imir 0 (top and bottom exchanged), which libavif leaves to the caller:
    # as Pillow turns it
    rot = AVT_IMG.open_image(avt_file("aom_irot.avif"))
    @test AVT_IMG.get_size(rot) == (72, 96) && avt_max_diff(rot, AVT_IMG.open_image(avt_file("aom_irot.ref.png"))) == 0
    @test AVT_IMG.image_dimensions(avt_file("aom_grid.avif")) == (128, 128)
    # broken files
    good = avt_file("aom_420.avif")
    @test_throws AVT_IMG.ImageDecodeError AVT_IMG.open_image(good[1:div(length(good), 2)])
    @test_throws AVT_IMG.ImageDecodeError AVT_IMG.open_image(good[1:40])
end

@testset "AVIF: image sequences" begin
    # a sequence opens as its first frame, animated; its frames come as rasters with their durations and loop count
    img = AVT_IMG.open_image(avt_file("aom_seq_alpha.avif"))
    @test (AVT_IMG.get_size(img), img.channels, AVT_IMG.get_frame_count(img), AVT_IMG.has_animation(img)) ==
          ((45, 30), 4, 5, true)
    frames, durations, loop = AVT_IMG.decode_avif_frames(avt_file("aom_seq_alpha.avif"))
    @test (length(frames), durations, loop) == (5, [40, 50, 60, 70, 80], 2)
    @test frames[1] == img && frames[2] != frames[1]
    @test AVT_IMG.decode_avif_frames(avt_file("svt_seq_10.avif"))[3] == 0
    @test length(AVT_IMG.decode_avif_frames(avt_file("rav1e_seq.avif"))[1]) == 5
end

@testset "AVIF: the encoder" begin
    src = AVT_IMG.open_image(read(joinpath(@__DIR__, "fixtures", "images", "codecs", "src.png")))
    srca = AVT_IMG.open_image(read(joinpath(@__DIR__, "fixtures", "images", "codecs", "srca.png")))
    psnr(a, b) = (se = sum((Float64(a.data[i]) - Float64(b.data[i]))^2 for i in eachindex(a.data));
                  10 * log10(255^2 * length(a.data) / max(se, 1e-9)))
    # lossy: 4:2:0, 4:2:2 and 4:4:4, the quality setting's size and fidelity
    for ss in ("4:2:0", "4:2:2", "4:4:4")
        lo = AVT_IMG.save_as_avif(src; quality = 20, subsampling = ss)
        hi = AVT_IMG.save_as_avif(src; quality = 90, subsampling = ss)
        @test AVT_IMG.image_format(lo) === :avif && length(lo) < length(hi)
        dlo = AVT_IMG.open_image(lo)
        dhi = AVT_IMG.open_image(hi)
        @test AVT_IMG.get_size(dhi) == (45, 30) && dhi.channels == 3
        @test (ss, psnr(dlo, src) < psnr(dhi, src), psnr(dhi, src) > 30) == (ss, true, true)
    end
    # 10 and 12 bits, the faster and slower speeds: the same picture
    for kw in ((depth = 10,), (depth = 12,), (speed = 2,), (speed = 9,))
        d = AVT_IMG.open_image(AVT_IMG.save_as_avif(src; quality = 90, kw...))
        @test (kw, psnr(d, src) > 30) == (kw, true)
    end
    @test length(AVT_IMG.save_as_avif(src; quality = 61, speed = 9)) != length(AVT_IMG.save_as_avif(src; quality = 61, speed = 2))
    # the same bytes each time
    @test AVT_IMG.save_as_avif(src; quality = 50) == AVT_IMG.save_as_avif(src; quality = 50)
    @test AVT_IMG.save_as(src, "avif"; quality = 50) == AVT_IMG.save_as_avif(src; quality = 50)
    # alpha: an auxiliary image
    a = AVT_IMG.open_image(AVT_IMG.save_as_avif(srca; quality = 80))
    @test a.channels == 4 && maximum(abs(Int(a.data[i]) - Int(srca.data[i])) for i in 4:4:length(a.data)) <= 16
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(srca; quality = 50, depth = 10)).channels == 4
    # lossless: RGB with the identity matrix, alpha and grey exact
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(src; lossless = true)) == src
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(srca; lossless = true)) == srca
    grey = AVT_IMG.convert_channels(src, 1)
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(grey; lossless = true)) == AVT_IMG.convert_channels(grey, 3)
    @test AVT_IMG.open_image(AVT_IMG.save_as_avif(grey; quality = 70)).channels == 1
    # odd sizes, one pixel, a flat colour
    for (w, h) in ((1, 1), (7, 3), (65, 9), (130, 66))
        r = AVT_IMG.resize(src, (w, h))
        d = AVT_IMG.open_image(AVT_IMG.save_as_avif(r; quality = 95))
        @test (w, h, AVT_IMG.get_size(d), psnr(d, r) > 30) == (w, h, (w, h), true)
        @test AVT_IMG.open_image(AVT_IMG.save_as_avif(r; lossless = true)) == r
    end
    flat = AVT_IMG.Raster(40, 24, (10, 200, 30))
    @test avt_max_diff(AVT_IMG.open_image(AVT_IMG.save_as_avif(flat; quality = 61)), flat) <= 2
    # the container: ftyp avif, the primary item's size
    b = AVT_IMG.save_as_avif(srca)
    @test String(b[5:12]) == "ftypavif" && AVT_IMG.image_dimensions(b) == (45, 30)
    @test_throws ArgumentError AVT_IMG.save_as_avif(src; subsampling = "4:1:1")
    @test_throws ArgumentError AVT_IMG.save_as_avif(src; depth = 16)
    # image sequences: an alpha track, the durations and the loop count
    frames, durations, _ = AVT_IMG.decode_avif_frames(avt_file("aom_seq_alpha.avif"))
    anim = AVT_IMG.save_as_avif_animated(frames, durations; loop = 3, quality = 70)
    @test String(anim[5:12]) == "ftypavis"
    f2, d2, l2 = AVT_IMG.decode_avif_frames(anim)
    @test (length(f2), d2, l2, f2[1].channels) == (5, durations, 3, 4)
    @test all(avt_max_diff(f2[k], frames[k]) <= 40 for k in 1:5)
    @test AVT_IMG.has_animation(AVT_IMG.open_image(anim))
    rgb = AVT_IMG.decode_avif_frames(avt_file("rav1e_seq.avif"))[1]
    ll = AVT_IMG.save_as_avif_animated(rgb, durations; lossless = true)
    f3, _, l3 = AVT_IMG.decode_avif_frames(ll)
    @test [f.data for f in f3] == [f.data for f in rgb] && l3 == 0
    @test_throws ArgumentError AVT_IMG.save_as_avif_animated(AVT_IMG.Raster[], Int[])
    # inter frames: a photograph moving 3 right and 2 down each frame, much smaller than as stills
    photo = AVT_IMG.resize(AVT_IMG.open_image(read(joinpath(@__DIR__, "fixtures", "images", "landscape_1.jpg"))), (160, 120))
    moving = [AVT_IMG.crop(photo, (3k, 2k, 3k + 96, 2k + 64)) for k in 0:3]
    inter = AVT_IMG.save_as_avif_animated(moving, [100, 100, 100, 100]; quality = 61)
    @test length(inter) < 0.8 * sum(length(AVT_IMG.save_as_avif(f; quality = 61)) for f in moving)
    fi, di, _ = AVT_IMG.decode_avif_frames(inter)
    @test length(fi) == 4 && di == [100, 100, 100, 100] && all(psnr(fi[k], moving[k]) > 30 for k in 1:4)
end
