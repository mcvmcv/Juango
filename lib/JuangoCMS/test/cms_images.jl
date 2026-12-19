# JuangoCMS's image library, with Wagtail's own tests ported (wagtail/images/tests: test_models.py, tests.py,
# test_image_operations.py, test_templatetags.py, test_blocks.py, test_rich_text.py, test_shortcuts.py), plus checks of
# the pure-Julia codecs against images made by ImageMagick-free round trips. Left out: search, permissions and usage
# (#413), the admin's views and forms (the editor, #410), HEIC and feature detection (#413); the AVIF codec's own
# checks are in cms_avif.jl.
# julia --project=test lib/JuangoCMS/test/cms_images.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

const IMG = JuangoCMS.Imaging
const IMG_FILES = joinpath(@__DIR__, "fixtures", "images")

const NAMED_COLOURS = Dict("white" => (255, 255, 255, 255), "green" => (0, 128, 0, 255), "red" => (255, 0, 0, 255))
"Wagtail's get_test_image_file: a PNG of one colour (640×480 white by default)."
function test_image_file(name = "test.png"; colour = "white", size = (640, 480))
    UploadedFile(name, IMG.save_as_png(IMG.Raster(size[1], size[2], NAMED_COLOURS[colour])); content_type = "image/png")
end
function test_image_file_svg(name = "test.svg"; width = 100, height = 100, view_box = "0 0 100 100")
    svg = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
<svg version="1.1" id="Layer_1" xmlns="http://www.w3.org/2000/svg" width="$width" height="$height" viewBox="$view_box">
</svg>"""
    UploadedFile(name, Vector{UInt8}(svg); content_type = "image/svg+xml")
end
"Wagtail's get_test_image_filename: the URL of a rendition of `image` with `filterspec` ('.'-joined)."
function test_image_filename(image, filterspec)
    name, ext = splitext(basename(image.file.name))
    if occursin("format-", filterspec)
        ext = "." * replace(split(split(split(filterspec, "format-")[2], "-")[1], ".")[1], "jpeg" => "jpg")
    end
    "/media/images/$name.$filterspec$ext"
end
new_image(; title = "Test image", file = test_image_file(), kw...) = create(Image; title, file, kw...)
"A Wagtail TestCase without the page fixture: the cms app and its root collection (made by the migrations there)."
img_block(f; kw...) = cms_block(; fixture = false, kw...) do
    Juango.add_root!(Collection; name = "Root")
    f()
end
render_src(src, ctx = Dict{String,Any}()) = render(Template(src), ctx)

# Wagtail's DummyImageTransform: records the operations run on it
struct DummyTransform
    size::Tuple{Int,Int}
    operations::Vector{Any}
end
function dummy_check(size)
    (isinteger(size[1]) && isinteger(size[2])) || throw(ArgumentError("Image size must be a 2-tuple of integers"))
    (size[1] >= 1 && size[2] >= 1) || throw(DomainError(size, "Image width and height must both be 1 or greater"))
end
DummyTransform(size) = (dummy_check(size); DummyTransform(Tuple(Int.(size)), Any[]))
JuangoCMS.transform_size(t::DummyTransform) = t.size
function JuangoCMS.resize_transform(t::DummyTransform, size)
    dummy_check(size)
    DummyTransform(Tuple(Int.(size)), vcat(t.operations, [("resize", Tuple(Int.(size)))]))
end
function JuangoCMS.crop_transform(t::DummyTransform, r::Rect)
    sz = (rect_width(r), rect_height(r))
    dummy_check(sz)
    DummyTransform(Tuple(Int.(sz)), vcat(t.operations, [("crop", Int.((r.left, r.top, r.right, r.bottom)))]))
end

const FILL_RUN_TESTS = [
    ("fill-800x600", (width = 1000, height = 1000), [("crop", (0, 125, 1000, 875)), ("resize", (800, 600))]),
    ("fill-200x200", (width = 539, height = 720), [("crop", (0, 90, 539, 630)), ("resize", (200, 200))]),
    ("fill-800x600-c100", (width = 1000, height = 1000), [("crop", (0, 125, 1000, 875)), ("resize", (800, 600))]),
    ("fill-80x60", (width = 1000, height = 1000, focal_point_x = 1000, focal_point_y = 500, focal_point_width = 0, focal_point_height = 0),
     [("crop", (0, 125, 1000, 875)), ("resize", (80, 60))]),
    ("fill-80x60-c100", (width = 1000, height = 1000, focal_point_x = 1000, focal_point_y = 500, focal_point_width = 0, focal_point_height = 0),
     [("crop", (920, 470, 1000, 530))]),
    ("fill-100x60-c100", (width = 2000, height = 1000, focal_point_x = 2000, focal_point_y = 500, focal_point_width = 0, focal_point_height = 0),
     [("crop", (1900, 470, 2000, 530))]),
    ("fill-50x50-c100", (width = 2000, height = 1000, focal_point_x = 1000, focal_point_y = 500, focal_point_width = 100, focal_point_height = 20),
     [("crop", (950, 450, 1050, 550)), ("resize", (50, 50))]),
    ("fill-1000x800", (width = 100, height = 100), [("crop", (0, 10, 100, 90))]),
    ("fill-1000x800-c100", (width = 1500, height = 1000, focal_point_x = 750, focal_point_y = 500, focal_point_width = 0, focal_point_height = 0),
     [("crop", (250, 100, 1250, 900))]),
    ("fill-1500x1500-c100", (width = 1500, height = 1500, focal_point_x = 750, focal_point_y = 750, focal_point_width = 1500, focal_point_height = 1500),
     [("crop", (0, 0, 1500, 1500))]),
    ("fill-100x100", (width = 1, height = 1), [("crop", (0, 0, 1, 1))]),
    ("fill-100x150", (width = 1, height = 1), [("crop", (0, 0, 1, 1))]),
    ("fill-150x100", (width = 1, height = 1), [("crop", (0, 0, 1, 1))]),
]
const OTHER_RUN_TESTS = [
    ("min-800x600", (width = 1000, height = 1000), [("resize", (800, 800))]),
    ("max-800x600", (width = 1000, height = 1000), [("resize", (600, 600))]),
    ("max-400x400", (width = 1000, height = 1), [("resize", (400, 1))]),
    ("max-400x400", (width = 1, height = 1000), [("resize", (1, 400))]),
    ("width-400", (width = 1000, height = 500), [("resize", (400, 200))]),
    ("height-400", (width = 1000, height = 500), [("resize", (800, 400))]),
    ("width-400", (width = 1000, height = 1), [("resize", (400, 1))]),
    ("height-400", (width = 1, height = 800), [("resize", (1, 400))]),
    ("scale-100", (width = 1000, height = 500), [("resize", (1000, 500))]),
    ("scale-50", (width = 1000, height = 500), [("resize", (500, 250))]),
    ("scale-83.0322", (width = 1000, height = 500), [("resize", (trunc(Int, 1000 * 0.830322), trunc(Int, 500 * 0.830322)))]),
    ("scale-50", (width = 1000, height = 1), [("resize", (500, 1))]),
    ("scale-50", (width = 1, height = 500), [("resize", (1, 250))]),
]

@testset "JuangoCMS: images (#410)" begin

@testset "codecs" begin
    # PNG: every colour type round-trips exactly
    for ch in 1:4
        r = IMG.Raster(7, 5, ch, UInt8[UInt8((i * 53) % 256) for i in 1:7*5*ch])
        back = IMG.open_image(IMG.save_as_png(r))
        @test back.channels == ch && back.data == r.data && IMG.image_format(IMG.save_as_png(r)) === :png
    end
    # GIF: a few colours exactly, transparency kept
    r = IMG.Raster(9, 4, 4, vcat([[0xff, 0x00, 0x00, 0xff], [0x00, 0x00, 0xff, 0xff], [0x00, 0x00, 0x00, 0x00]][mod1.(1:36, 3)]...))
    g = IMG.open_image(IMG.save_as_gif(r))
    @test IMG.image_format(IMG.save_as_gif(r)) === :gif && IMG.get_size(g) == (9, 4) && IMG.has_alpha(g)
    @test IMG.convert_channels(g, 4).data == r.data
    # JPEG: close to the original (lossy), baseline and progressive, grey and colour
    grad = IMG.Raster(64, 48, 3, UInt8[UInt8(c == 1 ? 4x : c == 2 ? 5y : 128) for y in 0:47 for x in 0:63 for c in 1:3])
    for progressive in (false, true), quality in (50, 95)
        j = IMG.open_image(IMG.save_as_jpeg(grad; quality, progressive))
        @test IMG.get_size(j) == (64, 48) && maximum(abs.(Int.(j.data) .- Int.(grad.data))) < (quality == 95 ? 8 : 24)
    end
    grey = IMG.convert_channels(grad, 1)
    @test IMG.open_image(IMG.save_as_jpeg(grey)).channels == 1
    # WebP lossless: the signature and the header's size, and exactly the pixels back
    w = IMG.save_as_webp(grad; lossless = true)
    @test IMG.image_format(w) === :webp && String(w[13:16]) == "VP8L"
    @test 1 + (Int(w[22]) | (Int(w[23]) & 0x3f) << 8) == 64
    @test IMG.open_image(w) == grad
    # #444: libwebp's transforms: a palette under 257 colours (its pixels bundled 8, 4 or 2 to a byte under 17), else
    # subtract-green, a predictor and a cross-colour transform per tile; the colour cache and codes per group of tiles
    lw_first_transform(b) = (r = IMG.LSBReader(b[26:end]); IMG.lsb_bits!(r, 1) == 1 ? Int(IMG.lsb_bits!(r, 2)) : -1)
    for ncol in (2, 3, 12, 200)
        cols = [UInt8[(37k) % 256, (91k) % 256, (13k) % 256, k % 3 == 0 ? 128 : 255] for k in 1:ncol]
        pr = IMG.Raster(37, 23, 4, vcat((cols[(x * 7 + y * 3 + x * y) % ncol + 1] for y in 0:22 for x in 0:36)...))
        b = IMG.save_as_webp(pr; lossless = true)
        @test (ncol, IMG.convert_channels(IMG.open_image(b), 4).data == pr.data) == (ncol, true)
        ncol <= 16 && @test lw_first_transform(b) == 3                  # (COLOR_INDEXING_TRANSFORM)
    end
    # (SUBTRACT_GREEN_TRANSFORM, or for a small image straight to the PREDICTOR_TRANSFORM when that's smaller, #448)
    @test lw_first_transform(w) in (0, 2)
    lw_photo = IMG.resize(IMG.open_image(read(joinpath(IMG_FILES, "landscape_1.jpg"))), (160, 120))
    @test IMG.open_image(IMG.save_as_webp(lw_photo; lossless = true)).data == lw_photo.data
    # #471: libwebp's references (its hash chain, RLE and for a few colours nearby 2D distances only): long runs, a
    # tiny gradient (smaller than libwebp's 64 bytes) and stripes of 12 colours, all back exactly
    wz_imgs = [IMG.Raster(9000, 1, 3, UInt8[x < 8999 ? 5 : 6 for x in 0:8999 for c in 1:3]),
               IMG.Raster(150, 150, 4, UInt8[c == 4 ? 0xff : y < 75 ? 0x05 : 0x06 for y in 0:149 for x in 0:149 for c in 1:4]),
               IMG.Raster(24, 24, 3, UInt8[(x * 10, y * 10, 100)[c] for y in 0:23 for x in 0:23 for c in 1:3]),
               IMG.Raster(130, 300, 3, UInt8[(((x + 3y) ÷ 9) % 12 * 20, 100, 7)[c] for y in 0:299 for x in 0:129 for c in 1:3])]
    for (k, wz) in enumerate(wz_imgs)
        wz_b = IMG.save_as_webp(wz; lossless = true)
        @test (k, IMG.convert_channels(IMG.open_image(wz_b), wz.channels).data == wz.data) == (k, true)
        k == 3 && @test length(wz_b) < 64
    end
    # WebP lossy (#413): a VP8 chunk, close to the original, smaller at a lower quality; transparency in an ALPH chunk
    w = IMG.save_as_webp(grad; quality = 80)
    @test String(w[13:16]) == "VP8 " && IMG.get_size(IMG.open_image(w)) == (64, 48)
    @test maximum(abs.(Int.(IMG.open_image(w).data) .- Int.(grad.data))) < 24
    @test length(IMG.save_as_webp(grad; quality = 20)) < length(IMG.save_as_webp(grad; quality = 95))
    ga = IMG.Raster(64, 48, 4, UInt8[c == 4 ? UInt8(4x) : grad.data[3(64y + x)+c] for y in 0:47 for x in 0:63 for c in 1:4])
    wa = IMG.save_as_webp(ga)
    @test String(wa[13:16]) == "VP8X" && occursin("ALPH", String(copy(wa)))
    @test IMG.open_image(wa).data[4:4:end] == ga.data[4:4:end]
    # #444: the alpha's prediction filter (whichever of the four comes out smallest), and with
    # alpha_quality under 100 its levels reduced (the preprocessing flag), the lowest and highest kept; not when the
    # exact alpha is no bigger (the smooth ramp)
    lw_alph(b) = (c = first(r for (tag, r) in IMG.webp_chunks(b) if tag == "ALPH"); b[c])
    @test lw_alph(wa)[1] & 0x03 == 1
    @test lw_alph(IMG.save_as_webp(ga; alpha_quality = 20)) == lw_alph(wa)
    lw_na = IMG.Raster(64, 48, 4, UInt8[c == 4 ? UInt8(hash((x, y)) % 256) : grad.data[3(64y + x)+c] for y in 0:47 for x in 0:63 for c in 1:4])
    lw_aq = IMG.save_as_webp(lw_na; alpha_quality = 20)
    lw_av = IMG.open_image(lw_aq).data[4:4:end]
    @test (lw_alph(lw_aq)[1] >> 4) & 0x03 == 1 && length(unique(lw_av)) <= 6 && maximum(abs.(Int.(lw_av) .- Int.(lw_na.data[4:4:end]))) <= 32
    @test extrema(lw_av) == extrema(lw_na.data[4:4:end]) && length(lw_alph(lw_aq)) < length(lw_alph(IMG.save_as_webp(lw_na))) ÷ 2
    @test IMG.open_image(IMG.save_as_webp(IMG.Raster(17, 9, (200, 10, 10, 255)); quality = 90)).data[1:3] |> d -> all(abs.(Int.(d) .- [200, 10, 10]) .<= 4)
    # #440: a busy half and a flat half: two segments (the header's segmentation flag), close to the original
    # (PSNR), and the rate-distortion choices (lambda > 0) make it smaller than coding for the least error alone
    wq_busy = IMG.Raster(64, 64, 3, UInt8[UInt8(x < 32 ? 120 : (x * 37 + y * 91 + c * 53) % 256) for y in 0:63 for x in 0:63 for c in 1:3])
    wq_v = IMG.encode_vp8(wq_busy, 80)
    wq_bd = IMG.BoolDecoder(wq_v, 11, length(wq_v))
    IMG.vp8_literal!(wq_bd, 2)
    @test IMG.vp8_bool!(wq_bd, 128) == 1
    @test length(wq_v) < length(IMG.encode_vp8(wq_busy, 80; lambda = 0))
    wq_psnr(a, b) = 10log10(255^2 / (sum(abs2, Int.(a.data) .- Int.(b.data)) / length(a.data)))
    @test wq_psnr(IMG.open_image(IMG.save_as_webp(grad; quality = 90)), grad) > 38
end

@testset "WebP encoding as libwebp's (#448)" begin
    # exact = false (libwebp's and Pillow's default): the colours under fully transparent pixels aren't kept: lossless,
    # they come back transparent (their colour whatever the predictor predicted, #466); lossy, they're flattened (much
    # smaller); exact = true keeps them
    wx_cut = IMG.Raster(48, 40, 4, UInt8[c == 4 ? ((x - 24)^2 + (y - 20)^2 < 150 ? 0xff : 0x00) : UInt8(hash((x, y, c)) % 256)
                                     for y in 0:39 for x in 0:47 for c in 1:4])
    wx_ll = IMG.convert_channels(IMG.open_image(IMG.save_as_webp(wx_cut; lossless = true)), 4).data
    @test all(wx_ll[i+3] == 0 for i in 1:4:length(wx_ll) if wx_cut.data[i+3] == 0)
    @test all(wx_ll[i] == wx_cut.data[i] for i in 1:length(wx_ll) if wx_cut.data[4((i - 1) ÷ 4) + 4] != 0)
    @test IMG.convert_channels(IMG.open_image(IMG.save_as_webp(wx_cut; lossless = true, exact = true)), 4).data == wx_cut.data
    @test length(IMG.save_as_webp(wx_cut; lossless = true)) < length(IMG.save_as_webp(wx_cut; lossless = true, exact = true)) ÷ 2
    @test length(IMG.save_as_webp(wx_cut)) < length(IMG.save_as_webp(wx_cut; exact = true)) ÷ 2
    # (the circle itself still close, its alpha exact)
    wx_lossy = IMG.convert_channels(IMG.open_image(IMG.save_as_webp(wx_cut; quality = 90)), 4).data
    @test wx_lossy[4:4:end] == wx_cut.data[4:4:end]
    # palettes: every colour count round-trips, whichever palette order and predictor came out smallest (transparent
    # black among them: past 17 colours, left out of the stored palette)
    for ncol in (5, 17, 60, 256)
        wx_pal = IMG.Raster(50, 30, 4, vcat(((k == 1 ? zeros(UInt8, 4) : UInt8[(13k) % 256, (29k) % 256, (71k) % 256, 255]) for y in 0:29 for x in 0:49
                                             for k in (((x ÷ 3) * 7 + y ÷ 2) % ncol + 1,))...))
        wx_back = IMG.convert_channels(IMG.open_image(IMG.save_as_webp(wx_pal; lossless = true)), 4).data
        @test (ncol, wx_back == wx_pal.data) == (ncol, true)
    end
    # token partitions: the same picture, in 4 partitions
    wx_photo = IMG.resize(IMG.open_image(read(joinpath(IMG_FILES, "landscape_1.jpg"))), (120, 90))
    wx_p0 = IMG.encode_vp8(wx_photo, 80); wx_p2 = IMG.encode_vp8(wx_photo, 80; partitions = 2)
    wx_wrap(b) = vcat(b"RIFF", reinterpret(UInt8, [UInt32(12 + length(b) + isodd(length(b)))]), b"WEBPVP8 ", reinterpret(UInt8, [UInt32(length(b))]),
                      b, isodd(length(b)) ? [0x00] : UInt8[])
    @test IMG.open_image(wx_wrap(wx_p2)).data == IMG.open_image(wx_wrap(wx_p0)).data && length(wx_p2) > length(wx_p0)
    # trellis quantization (methods 5 and 6, or asked for): at about the size and the error of rounding
    wx_mse(b) = sum(abs2, Int.(IMG.open_image(wx_wrap(b)).data) .- Int.(IMG.convert_channels(wx_photo, 3).data)) / length(wx_photo.data)
    wx_tr = IMG.encode_vp8(wx_photo, 80; trellis = true)
    @test wx_tr != wx_p0 && length(wx_tr) < 1.1 * length(wx_p0) && wx_mse(wx_tr) < 1.1 * wx_mse(wx_p0)
    # method (#466): 0-6 as libwebp's, each a VP8 libwebp's decoder reads as Juango's does (the decoding tests below);
    # the fastest bigger at about the same error, the slowest about the default's size × error (smaller error)
    wx_m = [IMG.encode_vp8(wx_photo, 80; method) for method in 0:6]
    @test wx_m[5] == wx_p0 && all(wx_mse(b) < 1.3 * wx_mse(wx_p0) for b in wx_m)
    @test length(wx_m[1]) > 1.1 * length(wx_p0) && length(wx_m[7]) * wx_mse(wx_m[7]) < 1.05 * length(wx_p0) * wx_mse(wx_p0)
    # near-lossless (#466, libwebp's -near_lossless): smaller, each channel within a few levels where the picture
    # isn't smooth; 100 is lossless; a palette image stays exact
    wx_big = IMG.convert_channels(IMG.resize(IMG.open_image(read(joinpath(IMG_FILES, "landscape_1.jpg"))), (96, 72)), 4)
    wx_ll0 = IMG.save_as_webp(wx_big; lossless = true)
    @test IMG.save_as_webp(wx_big; lossless = true, near_lossless = 100) == wx_ll0
    for nl in (80, 40)
        wx_nl = IMG.save_as_webp(wx_big; lossless = true, near_lossless = nl)
        wx_nd = maximum(abs.(Int.(IMG.convert_channels(IMG.open_image(wx_nl), 4).data) .- Int.(wx_big.data)))
        @test (nl, length(wx_nl) < length(wx_ll0), 0 < wx_nd <= 1 << (5 - nl ÷ 20)) == (nl, true, true)
    end
    wx_pal16 = IMG.Raster(64, 64, 4, UInt8[c == 4 ? 0xff : UInt8(((x ÷ 8 + y ÷ 8) % 16) * 16) for y in 0:63 for x in 0:63 for c in 1:4])
    @test IMG.open_image(IMG.save_as_webp(wx_pal16; lossless = true, near_lossless = 0)).data == IMG.convert_channels(wx_pal16, 3).data
    # animations, as libwebp's WebPAnimEncoder: a dot moving over a transparent canvas, then standing still for three
    # frames: those merged into one shown three times as long, and the frames before disposed of to the background
    wx_dots = [IMG.Raster(60, 40, 4, UInt8[c == 4 ? ((x - 12 - 8k)^2 + (y - 20)^2 < 30 ? 0xff : 0x00) : (c == 1 ? 0xff : 0x00)
                                       for y in 0:39 for x in 0:59 for c in 1:4]) for k in (0, 1, 2, 3, 3, 3)]
    for wx_lossless in (true, false)
        wx_anim = IMG.save_as_webp_animated(wx_dots, fill(100, 6); lossless = wx_lossless, quality = 90)
        wx_fr, wx_d, _ = IMG.decode_webp_frames(wx_anim)
        @test length(wx_fr) == 4 && wx_d == [100, 100, 100, 300]
        @test all(wx_fr[k].data[4:4:end] == wx_dots[k].data[4:4:end] for k in 1:4)
        wx_anmf = [r for (tag, r) in IMG.webp_chunks(wx_anim) if tag == "ANMF"]
        @test all(wx_anim[r[1]+15] & 0x01 == 0x01 for r in wx_anmf[1:3]) && wx_anim[wx_anmf[4][1]+15] & 0x01 == 0x00
        @test all(1 + IMG.webp_u24(wx_anim, r[1] + 6) < 30 for r in wx_anmf[2:end])
    end
    # lossy: a frame that differs from the one before only by a little noise isn't coded again
    wx_still = IMG.convert_channels(wx_photo, 4)
    wx_noisy = IMG.Raster(120, 90, 4, UInt8[i % 4 == 0 ? 0xff : UInt8(clamp(Int(v) + (i * 7919) % 3 - 1, 0, 255)) for (i, v) in enumerate(wx_still.data)])
    wx_fr, wx_d, _ = IMG.decode_webp_frames(IMG.save_as_webp_animated([wx_still, wx_noisy], [100, 100]; quality = 80))
    @test length(wx_fr) == 1 && wx_d == [200]
    wx_fr, wx_d, _ = IMG.decode_webp_frames(IMG.save_as_webp_animated([wx_still, wx_noisy], [100, 100]; lossless = true))
    @test length(wx_fr) == 2 && wx_fr[2].data == wx_noisy.data
    # key frames (#466, as libwebp's WebPAnimEncoder with kmin and kmax): a moving dot over a still photograph; none
    # with kmax = 0; with kmin 2 and kmax 3, one of every few frames is the whole canvas, not blended (one key frame per
    # stretch, the one that costs least); kmax = 1, every frame; the frames the same whichever
    wx_walk = [(f = copy(wx_still.data); for y in 30:39, x in (5 + 10k):(14 + 10k); o = 4(y * 120 + x); f[o+1:o+4] .= (0xff, 0, 0, 0xff); end;
                IMG.Raster(120, 90, 4, f)) for k in 0:8]
    wx_full(b) = [(1 + IMG.webp_u24(b, r[1] + 6), b[r[1]+15] & 0x02) == (120, 0x02) for (tag, r) in IMG.webp_chunks(b) if tag == "ANMF"]
    for wx_lossless in (true, false)
        wx_k0 = IMG.save_as_webp_animated(wx_walk, fill(100, 9); lossless = wx_lossless, kmax = 0)
        wx_k3 = IMG.save_as_webp_animated(wx_walk, fill(100, 9); lossless = wx_lossless, kmin = 2, kmax = 3)
        wx_k1 = IMG.save_as_webp_animated(wx_walk, fill(100, 9); lossless = wx_lossless, kmax = 1)
        @test wx_full(wx_k0) == [true; falses(8)] && wx_full(wx_k1) == trues(9)
        @test wx_full(wx_k3)[1] && 2 <= count(wx_full(wx_k3)[2:end]) <= 3 && !any(wx_full(wx_k3)[2:3])
        @test length(wx_k0) < length(wx_k3) < length(wx_k1)
        for b in (wx_k3, wx_k1)
            wx_fr, _, _ = IMG.decode_webp_frames(b)
            wx_err = [sum(abs.(Int.(wx_fr[k].data) .- Int.(wx_walk[k].data))) / length(wx_walk[k].data) for k in 1:9]
            @test length(wx_fr) == 9 && all(e <= (wx_lossless ? 0 : 4) for e in wx_err)
        end
    end
    # (Pillow's defaults: kmin 3, kmax 5 lossy: no key frame among the first three after the first)
    @test !any(wx_full(IMG.save_as_webp_animated(wx_walk[1:4], fill(100, 4)))[2:end])
end

"A codec fixture (fixtures/images/codecs), and its ImageMagick-decoded reference as RGBA."
ig_codec_file(name) = read(joinpath(IMG_FILES, "codecs", name))
ig_codec_ref(name) = IMG.convert_channels(IMG.open_image(ig_codec_file(name)), 4)
ig_max_diff(a, b) = maximum(abs.(Int.(IMG.convert_channels(a, 4).data) .- Int.(IMG.convert_channels(b, 4).data)))

@testset "reading WebP, BMP and TIFF, against ImageMagick's decodes (#413)" begin
    # WebP: lossless exactly; lossy as libwebp decodes it (ImageMagick's), within a step of rounding
    @test ig_max_diff(IMG.open_image(ig_codec_file("lossless_alpha.webp")), ig_codec_ref("lossless_alpha.ref.png")) == 0
    for f in ("lossy", "lossy_alpha")
        img = IMG.open_image(ig_codec_file("$f.webp"))
        @test (f, img.format, IMG.get_size(img), ig_max_diff(img, ig_codec_ref("$f.ref.png")) <= 2) == (f, :webp, (45, 30), true)
    end
    @test IMG.has_alpha(IMG.open_image(ig_codec_file("lossy_alpha.webp"))) && !IMG.has_alpha(IMG.open_image(ig_codec_file("lossy.webp")))
    # BMP: 1, 4, 24 and 32 bits (with alpha), 16 bits as 5-6-5 (rounded differently: within a step)
    for f in ("mono", "pal4", "rgb24", "rgba32")
        img = IMG.open_image(ig_codec_file("$f.bmp"))
        @test (f, img.format, ig_max_diff(img, ig_codec_ref("$f.ref.png"))) == (f, :bmp, 0)
    end
    @test ig_max_diff(IMG.open_image(ig_codec_file("rgb565.bmp")), ig_codec_ref("rgb565.ref.png")) <= 4
    # TIFF: LZW, PackBits, Deflate, alpha, 16-bit grey, a palette, tiles
    for f in ("rgb_lzw", "rgb_packbits", "rgb_deflate", "rgba_lzw", "grey16", "palette", "tiled")
        img = IMG.open_image(ig_codec_file("$f.tif"))
        @test (f, img.format, IMG.get_size(img), ig_max_diff(img, ig_codec_ref("$f.ref.png")) <= 1) == (f, :tiff, (45, 30), true)
    end
    @test IMG.image_dimensions(ig_codec_file("tiled.tif")) == (45, 30) && Juango.image_size(ig_codec_file("rgb24.bmp")) == (45, 30)
    @test Juango.image_size(ig_codec_file("palette.tif")) == (45, 30)
    # AVIF: its size from the 'ispe' box (this one has no image to decode)
    avif = vcat(UInt8[0, 0, 0, 0x1c], Vector{UInt8}("ftypavif"), zeros(UInt8, 16), UInt8[0, 0, 0, 0x14], Vector{UInt8}("ispe"),
                zeros(UInt8, 4), UInt8[0, 0, 0x01, 0x40, 0, 0, 0, 0xf0])
    @test IMG.image_format(avif) === :avif && IMG.image_dimensions(avif) == (320, 240) && Juango.image_size(avif) == (320, 240)
    @test_throws IMG.ImageDecodeError IMG.open_image(avif)
    @test_throws IMG.ImageDecodeError IMG.open_image(vcat(Vector{UInt8}("RIFF"), zeros(UInt8, 4), Vector{UInt8}("WEBPVP8L"), UInt8[5, 0, 0, 0, 0x2f, 0xff]))
    # animated GIFs: every frame, as ImageMagick's -coalesce gives them, and written back animated
    frames, delays, loop = IMG.decode_gif_frames(ig_codec_file("animated.gif"))
    @test length(frames) == 3 && delays == [20, 20, 20] && loop == 0
    @test all(ig_max_diff(frames[k], ig_codec_ref("animated_$(k-1).ref.png")) == 0 for k in 1:3)
    g = IMG.save_as_gif_animated(frames, delays; loop = 0)
    f2, d2, l2 = IMG.decode_gif_frames(g)
    @test [f.data for f in f2] == [f.data for f in frames] && d2 == delays && l2 == 0 && IMG.get_frame_count(IMG.open_image(g)) == 3
    # animated WebPs (#440): every frame as libwebp's WebPAnimDecoder (ImageMagick's -coalesce) gives them, from
    # libwebp's encoder (sub-rectangles, alpha-blended); written back animated, lossless exactly and lossy close
    wq_fr, wq_d, wq_l = IMG.decode_webp_frames(ig_codec_file("animated_lossless.webp"))
    @test length(wq_fr) == 3 && wq_d == [200, 200, 200] && wq_l == 0
    # (the colour of a fully transparent pixel isn't kept by every decoder: compared where a pixel shows)
    wq_shown(r) = (d = IMG.convert_channels(r, 4).data; [d[i+4] == 0 ? 0x00 : d[i+c] for i in 0:4:length(d)-4 for c in 1:4])
    @test all(wq_shown(wq_fr[k]) == wq_shown(ig_codec_ref("animated_$(k-1).ref.png")) for k in 1:3)
    lframes, _, _ = IMG.decode_webp_frames(ig_codec_file("animated_lossy.webp"))
    @test all(ig_max_diff(lframes[k], ig_codec_ref("animated_lossy_$(k-1).ref.png")) <= 2 for k in 1:3)
    @test IMG.get_frame_count(IMG.open_image(ig_codec_file("animated_lossy.webp"))) == 3
    wqa = IMG.save_as_webp_animated(wq_fr, wq_d; loop = 2, lossless = true)
    f2, d2, l2 = IMG.decode_webp_frames(wqa)
    @test [f.data for f in f2] == [f.data for f in wq_fr] && d2 == wq_d && l2 == 2 && IMG.has_animation(IMG.open_image(wqa))
    f3, _, _ = IMG.decode_webp_frames(IMG.save_as_webp_animated(wq_fr, wq_d; quality = 90))
    @test length(f3) == 3 && all(maximum(abs.(Int.(f3[k].data[4:4:end]) .- Int.(wq_fr[k].data[4:4:end]))) == 0 for k in 1:3)
    @test IMG.decode_webp_frames(IMG.save_as_webp(wq_fr[1]))[1] |> length == 1
    # #444: each frame only the rectangle that changed, blended over the one before where that's smaller: a square
    # moving over a busy background, back exactly (lossless) or close (lossy), much smaller than whole frames
    lw_bg = [UInt8[(x * x * 7 + y * 13 + x * y) % 256, (x * 31 + y * y * 5) % 256, (x * y * 3 + 17) % 256, 255] for y in 0:39 for x in 0:59]
    lw_frames = IMG.Raster[]
    for k in 0:3
        d = copy(lw_bg)
        for y in 10:17, x in (5 + 9k):(12 + 9k)
            d[y*60+x+1] = UInt8[255, 255, 0, 255]
        end
        push!(lw_frames, IMG.Raster(60, 40, 4, vcat(d...)))
    end
    lw_anim = IMG.save_as_webp_animated(lw_frames, [100, 100, 100, 100]; lossless = true)
    @test [f.data for f in IMG.decode_webp_frames(lw_anim)[1]] == [f.data for f in lw_frames]
    @test length(lw_anim) < sum(length(IMG.save_as_webp(f; lossless = true)) for f in lw_frames) ÷ 2
    lw_anmf = [r for (tag, r) in IMG.webp_chunks(lw_anim) if tag == "ANMF"]
    @test 1 + IMG.webp_u24(lw_anim, lw_anmf[1][1] + 6) == 60 && all(1 + IMG.webp_u24(lw_anim, r[1] + 6) < 60 for r in lw_anmf[2:end])
    @test any(lw_anim[r[1]+15] & 0x02 == 0 for r in lw_anmf[2:end])            # (some blended)
    lw_lossy = IMG.decode_webp_frames(IMG.save_as_webp_animated(lw_frames, [100, 100, 100, 100]; quality = 90))[1]
    lw_mae(a, b) = sum(abs.(Int.(a.data) .- Int.(b.data))) / length(a.data)
    @test all(lw_mae(lw_lossy[k], lw_frames[k]) <= 1.5 * lw_mae(IMG.convert_channels(IMG.open_image(IMG.save_as_webp(lw_frames[k]; quality = 90)), 4), lw_frames[k]) + 1
              for k in 1:4)
    # ImageMagick, when it's installed, reads what Juango writes: lossy WebP as Juango decodes it, the animation's frames
    magick = Sys.which("magick")
    if magick !== nothing
        mktempdir() do dir
            src = IMG.open_image(ig_codec_file("src.png"))
            p = joinpath(dir, "out.webp"); write(p, IMG.save_as_webp(src; quality = 75))
            theirs = read(`$magick $p -depth 8 rgb:-`)
            @test maximum(abs.(Int.(theirs) .- Int.(IMG.open_image(read(p)).data))) <= 2
            # (#440: a photograph, with 4×4 modes, segments and its own coefficient probabilities: libwebp reads it as
            # Juango does, and it's no bigger than libwebp's at the same quality, give or take)
            photo = IMG.resize(IMG.open_image(read(joinpath(IMG_FILES, "landscape_1.jpg"))), (200, 150))
            p = joinpath(dir, "photo.webp"); write(p, IMG.save_as_webp(photo; quality = 75))
            theirs = read(`$magick $p -depth 8 rgb:-`)
            @test maximum(abs.(Int.(theirs) .- Int.(IMG.open_image(read(p)).data))) <= 2
            write(joinpath(dir, "photo.png"), IMG.save_as_png(photo))
            run(`$magick $(joinpath(dir, "photo.png")) -quality 75 $(joinpath(dir, "lib.webp"))`)
            @test filesize(p) < 1.15 * filesize(joinpath(dir, "lib.webp"))
            # (#444: lossless, libwebp reads it exactly, and it's about the size of libwebp's own)
            p = joinpath(dir, "photo_ll.webp"); write(p, IMG.save_as_webp(photo; lossless = true))
            @test read(`$magick $p -depth 8 rgb:-`) == IMG.convert_channels(photo, 3).data
            run(`$magick $(joinpath(dir, "photo.png")) -define webp:lossless=true -define webp:exact=true $(joinpath(dir, "lib_ll.webp"))`)
            @test filesize(p) < 1.03 * filesize(joinpath(dir, "lib_ll.webp"))
            p = joinpath(dir, "anim.webp"); write(p, wqa)
            @test read(`$magick $p -coalesce -depth 8 rgba:-`) == vcat([f.data for f in wq_fr]...)
            p = joinpath(dir, "out.gif"); write(p, g)
            @test length(split(strip(read(`$magick identify $p`, String)), '\n')) == 3
            theirs = read(`$magick $p -coalesce -depth 8 rgba:-`)
            @test theirs == vcat([f.data for f in frames]...)
        end
    end
    # resizing (Lanczos): a flat colour stays flat; a size of its own
    flat = IMG.resize(IMG.Raster(640, 480, (10, 20, 30, 255)), (321, 17))
    @test IMG.get_size(flat) == (321, 17) && all(==(0x0a), flat.data[1:4:end]) && all(==(0x1e), flat.data[3:4:end])
    @test_throws IMG.ImageDecodeError IMG.open_image(vcat(Vector{UInt8}("II*\0"), zeros(UInt8, 20)))   # (TIFF is read since #413)
    @test_throws IMG.UnsupportedImageFormat IMG.open_image(UInt8[0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    @test_throws IMG.ImageDecodeError IMG.open_image(UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0])
    @test IMG.image_format(Vector{UInt8}("<svg xmlns=\"http://www.w3.org/2000/svg\"/>")) === :svg
end

@testset "Rect (wagtail/images/tests/tests.py TestRect)" begin
    rect = Rect(100, 150, 200, 250)
    @test (rect.left, rect.top, rect.right, rect.bottom) == (100, 150, 200, 250)
    @test JuangoCMS.rect_attr(rect, :size) == Vec2(100, 100) && JuangoCMS.rect_attr(rect, :centroid) == Vec2(150, 200)
    @test rect_width(rect) == 100 && rect_height(rect) == 100
    @test JuangoCMS.with_size(rect, (200, 400)) == Rect(50, 0, 250, 400)
    @test JuangoCMS.with_centroid(rect, (0, 0)) == Rect(-50, -50, 50, 50)
    @test rect_from_point(100, 200, 50, 20) == Rect(75, 190, 125, 210)
    @test move_to_clamp(Rect(-100, -100, 0, 0), Rect(0, 0, 640, 480)) == Rect(0, 0, 100, 100)
    @test move_to_clamp(Rect(600, 400, 700, 500), Rect(0, 0, 640, 480)) == Rect(540, 380, 640, 480)
    @test round_rect(Rect(1.4, 1.6, 3.2, 3.9)) == Rect(1, 1, 4, 4)
end

@testset "filters (test_models.py TestFilters)" begin
    @test expand_spec("width-100") == ["width-100"]
    @test expand_spec("width-100 jpegquality-20") == ["width-100|jpegquality-20"]
    @test expand_spec("width-100|jpegquality-20") == ["width-100|jpegquality-20"]
    @test expand_spec(["width-100", "jpegquality-20"]) == ["width-100|jpegquality-20"]
    @test expand_spec("width-{100,200}") == ["width-100", "width-200"]
    @test expand_spec("width-{100,200} jpegquality-40") == ["width-100|jpegquality-40", "width-200|jpegquality-40"]
    @test expand_spec("width-{100,200}|jpegquality-40") == ["width-100|jpegquality-40", "width-200|jpegquality-40"]
    @test expand_spec("width-{100,200} jpegquality-{40,80} grayscale") ==
          ["width-100|jpegquality-40|grayscale", "width-100|jpegquality-80|grayscale",
           "width-200|jpegquality-40|grayscale", "width-200|jpegquality-80|grayscale"]
end

@testset "image model (test_models.py TestImage)" begin
    img_block() do
        image = new_image()
        @test get_image_model() === Image && rendition_model(Image) === Rendition
        @test !is_portrait(image) && is_landscape(image)
        @test get_rect(image) == Rect(0, 0, 640, 480)
        @test get_focal_point(image) === nothing && !has_focal_point(image)
        image.focal_point_x = 100; image.focal_point_y = 200; image.focal_point_width = 50; image.focal_point_height = 20
        @test get_focal_point(image) == Rect(75, 190, 125, 210) && has_focal_point(image)
        image2 = new_image()
        @test image2.focal_point_x === nothing && image2.focal_point_height === nothing
        set_focal_point!(image2, Rect(100, 150, 200, 350))
        @test (image2.focal_point_x, image2.focal_point_y, image2.focal_point_width, image2.focal_point_height) == (150, 250, 100, 200)
        set_focal_point!(image2, nothing)
        @test image2.focal_point_x === nothing && image2.focal_point_y === nothing && image2.focal_point_width === nothing
        @test is_stored_locally(image)
        @test get_file_size(image) isa Integer && get_file_size(image) > 0
        @test get_file_hash(image) == bytes2hex(Juango.SHA.sha1(read(image.file)))
        @test image.file_size == get_file_size(image) && image.file_hash == get_file_hash(image)
        @test image.width == 640 && image.height == 480 && image.collection_id == get_root_collection_id()
        svg = new_image(title = "Test SVG", file = test_image_file_svg())
        @test get_suggested_focal_point(svg) === nothing && is_svg(svg) && svg.width == 100 && svg.height == 100
        withdesc = new_image(title = "Test Image", description = "This is a test description")
        @test withdesc.default_alt_text == "This is a test description"
        @test new_image(title = "Test Image").default_alt_text == "Test Image"
        # a missing file (Wagtail's test empties the field with file.delete(save=False); the size it stored goes too)
        rm(image.file.path)
        image.file_size = nothing
        @test_throws SourceImageIOError get_file_size(image)
    end
end

@testset "renditions (test_models.py TestRenditions)" begin
    img_block(; CACHES = Dict("default" => Dict(:backend => :dummy))) do
        image = new_image()
        svg_image = new_image(title = "Test SVG image", file = test_image_file_svg())
        r = get_rendition(image, "width-400")
        @test r.width == 400 && r.height == 300 && r.filter_spec == "width-400"
        @test (get_rendition(image, "max-100x100").width, get_rendition(image, "max-100x100").height) == (100, 75)
        @test (get_rendition(image, "min-120x120").width, get_rendition(image, "min-120x120").height) == (160, 120)
        @test (get_rendition(image, "original").width, get_rendition(image, "original").height) == (640, 480)
        # the same rendition again, from a filter too
        @test get_rendition(image, "width-400") == r && get_rendition(image, ImageFilter("width-400")) == r
        # prefetched renditions are used (test_prefetched_rendition_found/not_found, prefetch_renditions)
        # (Wagtail counts 5 and 4 queries here: its test settings put the cache in the database, 2 more each time; the
        # cache is a dummy here)
        local original
        @test nq(() -> (original = get_rendition(image, "width-100"))) == 3
        for qs in (prefetch_related(objects(Image), "renditions"), prefetch_renditions(objects(Image), "width-100"))
            fresh = get(qs; pk = image.pk)
            local second, third, other
            @test nq(() -> (second = get_rendition(fresh, "width-100"))) == 0
            @test second == original
            spec = "height-66"
            delete!(filter(objects(Rendition); image_id = image.id, filter_spec = spec))
            fresh = get(qs; pk = image.pk)
            @test nq(() -> (other = get_rendition(fresh, spec))) == 2
            @test other != original
            @test nq(() -> (third = get_rendition(fresh, spec))) == 0
            @test third === other
        end
        # get_renditions: in the order asked
        @test collect(values(get_renditions(image, "width-400")))[1] == collect(values(get_renditions(image, ImageFilter("width-400"))))[1]
        get_rendition(image, "width-40")
        @test collect(keys(get_renditions(image, "width-30", "width-40", "width-50"))) == ["width-30", "width-40", "width-50"]
        # get_renditions' queries, the renditions cache disabled (dummy)
        specs = ("height-66", "width-100", "width-400")
        delete!(filter(objects(Rendition); image_id = image.id, filter_spec__in = collect(specs)))
        perf(n; prefetch = nothing) = begin
            qs = prefetch === :all ? prefetch_related(objects(Image), "renditions") :
                 prefetch === :restricted ? prefetch_renditions(objects(Image), specs...) : objects(Image)
            im = get(qs; id = image.id)
            nq(() -> get_renditions(im, specs...)) == n
        end
        @test perf(3)
        @test perf(1)
        @test perf(0; prefetch = :all) && perf(0; prefetch = :restricted)
        # create_renditions
        filters = [ImageFilter(s) for s in specs]
        delete!(filter(objects(Rendition); image_id = image.id))
        local res, res2, res3
        @test nq(() -> (res = create_renditions(image, filters...))) == 2
        @test all(f.spec == rr.filter_spec for (f, rr) in res) && Set(f.spec for f in keys(res)) == Set(specs)
        @test nq(() -> (res2 = create_renditions(image, filters...))) == 1
        @test Set(f.spec for f in keys(res2)) == Set(specs) && collect(values(res2)) == collect(values(res))
        delete!(filter(objects(Rendition); image_id = image.id, filter_spec = specs[1]))
        @test nq(() -> (res3 = create_renditions(image, filters...))) == 2
        @test collect(values(res3)) != collect(values(res)) && [f.spec for f in keys(res3)] == [f.spec for f in keys(res)]
        # alt text, full URL
        @test get_rendition(image, "width-400").alt == "Test image"
        o = get_rendition(image, "original")
        @test o.full_url == "http://testserver/media/images/" * split(o.file.name, "/")[2] ||
              o.full_url == "/media/images/" * split(o.file.name, "/")[2]
        # focal points
        image.focal_point_x = 100; image.focal_point_y = 200; image.focal_point_width = 50; image.focal_point_height = 20
        save!(image)
        fp = get_rendition(image, "width-320")
        @test round_rect(fp.focal_point) == Rect(37, 95, 63, 105)
        @test rect_centroid(fp.focal_point) == Vec2(50, 100) && rect_width(fp.focal_point) == 25 && rect_height(fp.focal_point) == 10
        @test fp.background_position_style == "background-position: 15% 41%;"
        @test fp.background_position_x == "15%" && fp.background_position_y == "41%"
        plain = new_image()
        d = get_rendition(plain, "width-320")
        @test d.background_position_style == "background-position: 50% 50%;" && d.background_position_x == "50%"
        # the storage setting
        @test get_rendition_storage() === Juango.default_storage()
        # preserve-svg
        r1 = get_rendition(image, "width-400|bgcolor-000|format-jpeg|preserve-svg")
        @test r1.filter_spec == "width-400|bgcolor-000|format-jpeg"
        @test get_rendition(image, "width-400|bgcolor-000|format-jpeg") == r1
        @test get_rendition(image, ImageFilter("width-400|bgcolor-000|format-jpeg|preserve-svg")) == r1
        @test_throws InvalidFilterSpecError get_rendition(image, "preserve-svg")
        s1 = get_rendition(svg_image, "width-400|bgcolor-000|format-jpeg|preserve-svg")
        @test s1.filter_spec == "width-400"
        @test get_rendition(svg_image, ImageFilter("width-400|bgcolor-000|format-jpeg|preserve-svg")) == s1
        @test get_rendition(svg_image, ImageFilter("bgcolor-000|format-jpeg|preserve-svg")).filter_spec == "original"
        s4 = get_rendition(svg_image, ImageFilter("width-400"))
        @test s4.filter_spec == "width-400" && get_rendition(svg_image, ImageFilter("width-400|preserve-svg")) == s4
        @test_throws Exception get_rendition(svg_image, ImageFilter("width-400|bgcolor-000|format-jpeg"))
        rs = get_renditions(plain, "width-400|bgcolor-000|format-jpeg|preserve-svg", "width-200|bgcolor-000|format-jpeg|preserve-svg")
        @test rs["width-400|bgcolor-000|format-jpeg"].filter_spec == "width-400|bgcolor-000|format-jpeg"
        @test rs["width-400|bgcolor-000|format-jpeg"].url == test_image_filename(plain, "width-400.bgcolor-000.format-jpeg")
        @test rs["width-200|bgcolor-000|format-jpeg"].url == test_image_filename(plain, "width-200.bgcolor-000.format-jpeg")
        srs = get_renditions(svg_image, "width-400|bgcolor-000|format-jpeg|preserve-svg", "width-200|bgcolor-000|format-jpeg|preserve-svg")
        @test srs["width-400"].filter_spec == "width-400" && srs["width-400"].url == test_image_filename(svg_image, "width-400")
        @test srs["width-200"].url == test_image_filename(svg_image, "width-200")
        # TestIssue312: the database refuses a duplicate
        a = get_rendition(image, "fill-100x100")
        @test get_rendition(image, "fill-100x100") == a
        @test_throws Juango.IntegrityError atomic(() -> create(Rendition; image = a.image, filter_spec = a.filter_spec, width = a.width,
                                                               height = a.height, focal_point_key = a.focal_point_key))
    end
end

@testset "renditions cache (test_models.py, CACHES[\"renditions\"])" begin
    img_block(; CACHES = Dict("default" => Dict(:backend => :dummy), "renditions" => Dict(:backend => :locmem, :location => "cms-renditions-test"))) do
        Juango.cache_clear(; cache_name = "renditions")
        @test JuangoCMS.rendition_cache_name() == "renditions"
        image = new_image()
        specs = ("height-66", "width-100", "width-400")
        perf(n; all = false) = (im = get(all ? prefetch_related(objects(Image), "renditions") : objects(Image); id = image.id);
                                nq(() -> get_renditions(im, specs...)) == n)
        @test perf(3)
        @test perf(0)
        @test perf(0; all = true)
        # test_renditions_cache: what's cached is what get_rendition returns; prefetched renditions win
        r = get_rendition(image, "width-500")
        key = JuangoCMS.rendition_cache_key(r)
        @test Juango.cache_get(key; cache_name = "renditions") == r
        @test nq(() -> get_rendition(image, "width-500")) == 0
        # changing the file and deleting the renditions makes new ones
        image.file = test_image_file(colour = "green"); save!(image)
        delete!(filter(objects(Rendition); image_id = image.id))
        r2 = get_rendition(image, "width-500")
        @test r2.id != r.id
        Juango.cache_clear(; cache_name = "renditions")
    end
    override_settings(; CACHES = Dict("default" => Dict(:backend => :dummy))) do
        @test JuangoCMS.rendition_cache_name() == "default"
    end
end

@testset "prefetching renditions through a relation (TestPrefetchRenditions)" begin
    cms_block(; CACHES = Dict("default" => Dict(:backend => :dummy))) do
        images = Any[]; pks = Int[]
        for page in collect(objects(CT.EventPage))[1:3]
            image = new_image(title = "Test image {i}")
            page.feed_image = image
            save!(page; update_fields = [:feed_image])
            push!(images, image); push!(pks, page.pk)
        end
        small = [get_rendition(i, "max-100x100") for i in images]
        large = [get_rendition(i, "min-300x600") for i in images]
        local pages
        @test nq(() -> (pages = collect(filter(prefetch_related(objects(CT.EventPage),
                                                                Prefetch("feed_image"; queryset = prefetch_renditions(objects(Image), "max-100x100")));
                                               pk__in = pks)))) == 3
        local got
        @test nq(() -> (got = [get_rendition(p.feed_image, "max-100x100") for p in pages])) == 0
        @test got == small
        @test nq(() -> (got = [get_rendition(p.feed_image, "min-300x600") for p in pages])) == 3
        @test got == large
    end
end

@testset "file names, missing files, orientation (TestIssue573, TestFilenameReduction, TestRenditionOrientation)" begin
    img_block() do
        image = new_image(file = test_image_file("thisisaverylongfilename-cdefghijklmnopqrstuvwxyzab-supercalifragilisticexpialidocious.png"),
                          focal_point_x = 1000, focal_point_y = 1000, focal_point_width = 1000, focal_point_height = 1000)
        r = get_rendition(image, "fill-800x600")
        @test length(basename(r.file.name)) <= 60
        noext = new_image(file = test_image_file("thisisaverylongfilename-defghijklmnopqrstuvwxyzabc-supercalifragilisticexpialidocioussuperlong"))
        save!(noext)
        @test noext.file.name == "original_images/thisisaverylongfilename-defghijklmnopqrstuvwxyzabc-supercalifragilisticexpiali"
        ext = new_image(file = test_image_file("thisisaverylongfilename-efghijklmnopqrstuvwxyzabcd-supercalifragilisticexpialidocioussuperlong.png"))
        save!(ext)
        @test ext.file.name == "original_images/thisisaverylongfilename-efghijklmnopqrstuvwxyzabcd-supercalifragilisticexp.png"
        # get_willow_image: a missing file is a SourceImageIOError
        bad = new_image()
        rm(bad.file.path)
        @test_throws SourceImageIOError get_willow_image(bad)
        @test get_willow_image(image) isa IMG.Raster
        # EXIF orientation: the rendition is upright (600×450), whatever the stored size
        near(c, want) = all(abs(Int(c[i]) - want[i]) <= 25 for i in 1:3)
        for n in (1, 3, 6, 8)
            im = create(Image; title = "Test image", file = UploadedFile("landscape_$n.jpg", read(joinpath(IMG_FILES, "landscape_$n.jpg"))))
            @test (im.width, im.height) == (n >= 5 ? (450, 600) : (600, 450))
            o = get_rendition(im, "original")
            @test (o.width, o.height) == (600, 450)
            raster = IMG.convert_channels(IMG.open_image(read(o.file)), 3)
            @test IMG.get_size(raster) == (600, 450)
            @test near(IMG.pixel(raster, 155, 282), (217, 38, 46))        # the red flower, bottom left
            @test near(IMG.pixel(raster, 377, 434), (85, 93, 65))         # the water at the bottom
        end
    end
end

@testset "ResponsiveImage and Picture (TestResponsiveImage, TestPicture)" begin
    img_block() do
        image = new_image()
        r10 = get_rendition(image, "width-10")
        @test ResponsiveImage(Dict()).renditions == [] && ResponsiveImage(Dict()).attrs === nothing
        @test ResponsiveImage(Dict("a" => r10)).renditions == [r10]
        @test !Juango.truthy(ResponsiveImage(Dict())) && !Juango.truthy(ResponsiveImage(Dict(), Dict("sizes" => "100vw")))
        @test Juango.truthy(ResponsiveImage(Dict("a" => r10)))
        v1 = ResponsiveImage(Dict("a" => r10))
        @test v1 == ResponsiveImage(Dict("a" => r10)) && v1 != ResponsiveImage(Dict("a" => get_rendition(image, "width-15")))
        @test v1 != 12345 && v1 != ResponsiveImage(Dict("a" => r10), Dict("sizes" => "100vw"))
        r90 = get_rendition(image, "width-90")
        f10, f90 = test_image_filename(image, "width-10"), test_image_filename(image, "width-90")
        @test JuangoCMS.width_srcset([r10, r90]) == "$f10 10w, $f90 90w"
        @test JuangoCMS.width_srcset([r10]) == f10
        two = ResponsiveImage(JuangoCMS.ODict{String,Any}("width-10" => r10, "width-90" => r90))
        @test assert_html_equal(Juango.__html__(two), """<img alt="Test image" src="$f10" srcset="$f10 10w, $f90 90w" width="10" height="7">""")
        @test assert_html_equal(Juango.__html__(ResponsiveImage(Dict("width-10" => r10))), img_tag(r10).s)
        # Picture
        P(pairs...) = Picture(JuangoCMS.ODict{String,Any}(pairs...))
        @test P("format-jpeg" => r10, "format-webp" => r10).formats == Dict("jpeg" => [r10], "webp" => [r10])
        @test isempty(P("format-jpeg" => r10).formats)
        @test P("format-jpeg" => r10, "format-webp" => r10, "format-webp-lossless" => r10).formats == Dict("jpeg" => [r10], "webp" => [r10, r10])
        rs = get_renditions(image, "format-jpeg", "format-webp")
        pic = Picture(rs)
        fj, fw = test_image_filename(image, "format-jpeg"), test_image_filename(image, "format-webp")
        @test assert_html_equal(Juango.__html__(pic),
            """<picture><source srcset="$fw" type="image/webp"><img alt="Test image" src="$fj" width="640" height="480"></picture>""")
        @test assert_html_equal(Juango.__html__(P("width-10" => r10)), "<picture>" * img_tag(r10).s * "</picture>")
    end
end

@testset "operations (test_image_operations.py)" begin
    op(T, spec) = JuangoCMS.make_operation(T, split(spec, "-")...)
    F, MM, WH, SC = JuangoCMS.FillOperation, JuangoCMS.MinMaxOperation, JuangoCMS.WidthHeightOperation, JuangoCMS.ScaleOperation
    for (spec, w, h, c) in [("fill-800x600", 800, 600, 0), ("hello-800x600", 800, 600, 0), ("fill-800x600-c0", 800, 600, 0),
                            ("fill-800x600-c100", 800, 600, 1), ("fill-800x600-c50", 800, 600, 0.5), ("fill-800x600-c1000", 800, 600, 1),
                            ("fill-800000x100", 800000, 100, 0)]
        o = op(F, spec)
        @test (o.width, o.height, o.crop_closeness) == (w, h, c)
    end
    @test (op(MM, "min-800x600").method, op(MM, "min-800x600").width, op(MM, "max-800x600").method) == ("min", 800, "max")
    @test (op(WH, "width-800").method, op(WH, "width-800").size, op(WH, "height-600").size) == ("width", 800, 600)
    @test op(SC, "scale-100").percent == 100 && op(SC, "scale-50").percent == 50
    for (T, bad) in [(F, ["fill", "fill-800", "fill-abc", "fill-800xabc", "fill-800x600-", "fill-800x600x10", "fill-800x600-d100"]),
                     (MM, ["min", "min-800", "min-abc", "min-800xabc", "min-800x600-", "min-800x600-c100", "min-800x600x10"]),
                     (WH, ["width", "width-800x600", "width-abc", "width-800-c100"]),
                     (SC, ["scale", "scale-800x600", "scale-abc", "scale-800-c100"])], spec in bad
        @test_throws InvalidFilterSpecError op(T, spec)
    end
    img_block() do
        for (spec, kw, expected) in vcat(FILL_RUN_TESTS, OTHER_RUN_TESTS)
            image = Image(; title = "t", file = "original_images/t.png", kw...)
            T = JuangoCMS.IMAGE_OPERATIONS[split(spec, "-")[1]]
            t = JuangoCMS.run_operation(op(T, spec), DummyTransform((image.width, image.height)), image)
            @test t.operations == expected
        end
    end
    # a whole filter's size, on the real transform
    tr(spec, size) = JuangoCMS.transform_size(JuangoCMS.get_transform(ImageFilter(spec),
                                                                      Image(; title = "t", width = size[1], height = size[2], file = "original_images/t.png")))
    @test tr("width-400|height-150", (640, 480)) == (200, 150)
    for bad in ("jpegquality-abc", "jpegquality-101", "format-abc", "bgcolor-xyz", "bgcolor-1234", "nonexistant-100")
        @test_throws InvalidFilterSpecError JuangoCMS.filter_operations(ImageFilter(bad))
    end
    # cache keys: only operations that vary on the focal point
    img_block() do
        image = new_image(focal_point_x = 100, focal_point_y = 100, focal_point_width = 20, focal_point_height = 20)
        @test JuangoCMS.get_cache_key(ImageFilter("width-400"), image) == ""
        k = JuangoCMS.get_cache_key(ImageFilter("fill-100x100"), image)
        @test length(k) == 8 && k == JuangoCMS.get_cache_key(ImageFilter("fill-100x100"), image)
        image.focal_point_x = 200
        @test JuangoCMS.get_cache_key(ImageFilter("fill-100x100"), image) != k
        # output formats and quality
        fmt(spec) = IMG.image_format(read(get_rendition(image, spec).file))
        @test fmt("width-100") === :png
        @test fmt("width-100|format-jpeg") === :jpeg && fmt("width-100|format-gif") === :gif && fmt("width-100|format-webp") === :webp
        @test fmt("width-100|format-png") === :png
        @test get_rendition(image, "width-100|format-jpeg").file.name |> endswith(".jpg")
        @test filesize(get_rendition(image, "width-100|format-jpeg|jpegquality-20").file.path) <=
              filesize(get_rendition(image, "width-100|format-jpeg|jpegquality-95").file.path)
        # AVIF (TestFormatFilter.test_avif and test_avif_lossless, TestAvifQualityFilter): lossy at avifquality, else
        # WAGTAILIMAGES_AVIF_QUALITY, else 61; format-avif-lossless keeps every pixel
        r = get_rendition(image, "width-400|format-avif")
        @test fmt("width-400|format-avif") === :avif && r.file.name |> endswith(".avif") && (r.width, r.height) == (400, 300)
        @test IMG.get_size(IMG.open_image(read(r.file))) == (400, 300)
        asize(spec) = length(read(get_rendition(image, spec).file))
        @test asize("width-100|avifquality-10|format-avif") <= asize("width-100|avifquality-95|format-avif")
        q61 = read(get_rendition(image, "width-102|avifquality-61|format-avif").file)
        @test q61 == read(get_rendition(image, "width-102|format-avif").file)
        @test override_settings(() -> read(get_rendition(image, "width-103|format-avif").file); WAGTAILIMAGES_AVIF_QUALITY = 30) ==
              read(get_rendition(image, "width-103|avifquality-30|format-avif").file)
        for bad in ("width-400|avifquality-abc|format-avif", "width-400|avifquality", "width-400|avifquality-101|format-avif")
            @test_throws InvalidFilterSpecError JuangoCMS.filter_operations(ImageFilter(bad))
        end
        photo = create(Image; title = "p", file = UploadedFile("p.png", ig_codec_file("srca.png")))
        lossless = IMG.open_image(read(get_rendition(photo, "original|format-avif-lossless").file))
        @test lossless.format === :avif && lossless == IMG.open_image(ig_codec_file("srca.png"))
        # bgcolor: a transparent PNG composited on the colour
        t = create(Image; title = "t", file = UploadedFile("t.png", IMG.save_as_png(IMG.Raster(10, 10, (0, 0, 0, 0)))))
        bg = IMG.open_image(read(get_rendition(t, "original|bgcolor-f00").file))
        @test IMG.pixel(bg, 5, 5)[1:3] == (0xff, 0x00, 0x00) && !IMG.has_alpha(bg)
        # an unanimated GIF becomes a PNG, as Wagtail's default conversions
        gif = create(Image; title = "g", file = UploadedFile("g.gif", IMG.save_as_gif(IMG.Raster(10, 10, (1, 2, 3, 255)))))
        @test IMG.image_format(read(get_rendition(gif, "width-5").file)) === :png
        @test override_settings(() -> IMG.image_format(read(get_rendition(gif, "width-6").file)); WAGTAILIMAGES_FORMAT_CONVERSIONS = Dict("gif" => "gif")) === :gif
        # WebP (#413, TestFormatFilter.test_webp_lossless, TestWebpQualityFilter): lossy by default, with webpquality
        # or WAGTAILIMAGES_WEBP_QUALITY; format-webp-lossless writes VP8L
        chunk(spec) = String(read(get_rendition(image, spec).file)[13:16])
        @test chunk("width-100|format-webp") == "VP8 " && chunk("width-100|format-webp-lossless") == "VP8L"
        wsize(spec) = length(read(get_rendition(image, spec).file))
        @test wsize("width-100|webpquality-10|format-webp") < wsize("width-100|webpquality-95|format-webp")
        q50 = override_settings(() -> read(get_rendition(image, "width-101|format-webp").file); WAGTAILIMAGES_WEBP_QUALITY = 50)
        @test q50 == read(get_rendition(image, "width-101|webpquality-50|format-webp").file)
        @test q50 != read(get_rendition(image, "width-101|webpquality-90|format-webp").file)
        for bad in ("width-400|webpquality-abc|format-webp", "width-400|webpquality", "width-400|webpquality-101|format-webp")
            @test_throws InvalidFilterSpecError JuangoCMS.filter_operations(ImageFilter(bad))
        end
        # TestWebpFormatConversion: an uploaded WebP stays WebP, unless WAGTAILIMAGES_FORMAT_CONVERSIONS says otherwise
        webp = create(Image; title = "w", file = UploadedFile("w.webp", ig_codec_file("lossy.webp")))
        @test (webp.width, webp.height) == (45, 30)
        @test IMG.image_format(read(get_rendition(webp, "width-20").file)) === :webp
        @test override_settings(() -> IMG.image_format(read(get_rendition(webp, "width-21").file)); WAGTAILIMAGES_FORMAT_CONVERSIONS = Dict("webp" => "png")) === :png
        # BMP and TIFF uploads are read; a BMP becomes a PNG (Wagtail's default conversion)
        bmp = create(Image; title = "b", file = UploadedFile("b.bmp", ig_codec_file("rgb24.bmp")))
        @test (bmp.width, bmp.height) == (45, 30) && IMG.image_format(read(get_rendition(bmp, "width-20").file)) === :png
        # an animated GIF's rendition is animated: every frame resized (Wagtail's Wand backend)
        anim = create(Image; title = "a", file = UploadedFile("a.gif", ig_codec_file("animated.gif")))
        out = read(get_rendition(anim, "width-10").file)
        frames, delays, _ = IMG.decode_gif_frames(out)
        @test IMG.image_format(out) === :gif && length(frames) == 3 && delays == [20, 20, 20]
        @test IMG.get_size(frames[1])[1] == 10 && all(IMG.get_size(f) == IMG.get_size(frames[1]) for f in frames) && frames[2].data != frames[1].data
        @test IMG.image_format(read(get_rendition(anim, "width-10|format-png").file)) === :png
        # #440: an animated WebP's rendition keeps every frame, and an animated GIF made WebP is an animated WebP
        awebp = create(Image; title = "aw", file = UploadedFile("aw.webp", ig_codec_file("animated_lossless.webp")))
        out = read(get_rendition(awebp, "width-10").file)
        frames, durs, _ = IMG.decode_webp_frames(out)
        @test IMG.image_format(out) === :webp && length(frames) == 3 && durs == [200, 200, 200]
        @test IMG.get_size(frames[1])[1] == 10 && frames[2].data != frames[1].data
        frames, durs, _ = IMG.decode_webp_frames(read(get_rendition(anim, "width-10|format-webp-lossless").file))
        @test length(frames) == 3 && durs == [200, 200, 200] && IMG.get_size(frames[3])[1] == 10
        frames, delays, _ = IMG.decode_gif_frames(read(get_rendition(awebp, "width-10|format-gif").file))
        @test length(frames) == 3 && delays == [20, 20, 20]
        # #468: an AVIF image sequence's rendition is an image sequence (of key frames), and an animated WebP made AVIF
        # one; an AVIF sequence made WebP or GIF is animated
        aavif = create(Image; title = "aa", file = UploadedFile("aa.avif",
                                                                read(joinpath(@__DIR__, "fixtures", "images", "avif", "aom_seq_alpha.avif"))))
        @test (aavif.width, aavif.height) == (45, 30)
        out = read(get_rendition(aavif, "width-20").file)
        frames, durs, loop = IMG.decode_avif_frames(out)
        @test IMG.image_format(out) === :avif && length(frames) == 5 && durs == [40, 50, 60, 70, 80] && loop == 2
        @test IMG.get_size(frames[1]) == (20, 13) && frames[1].channels == 4 && frames[2].data != frames[1].data
        frames, durs, _ = IMG.decode_webp_frames(read(get_rendition(aavif, "width-20|format-webp").file))
        @test length(frames) == 5 && durs == [40, 50, 60, 70, 80]
        frames, delays, _ = IMG.decode_gif_frames(read(get_rendition(aavif, "width-20|format-gif").file))
        @test length(frames) == 5 && delays == [4, 5, 6, 7, 8]
        frames, durs, _ = IMG.decode_avif_frames(read(get_rendition(awebp, "width-10|format-avif").file))
        @test length(frames) == 3 && durs == [200, 200, 200] && IMG.get_size(frames[3])[1] == 10
        @test IMG.image_format(read(get_rendition(aavif, "width-20|format-png").file)) === :png
    end
end

@testset "image tags (tests.py TestImageTag, test_templatetags.py)" begin
    img_block(; SECRET_KEY = "not needed") do
        image = new_image()
        tag(spec, ctx = Dict{String,Any}("image_obj" => image)) = render_src("{% load cms_image_tags %}{% image image_obj " * spec * "%}", ctx)
        res = tag("width-400")
        @test occursin("width=\"400\"", res) && occursin("height=\"300\"", res) && occursin("alt=\"Test image\"", res)
        @test tag("width-500", Dict{String,Any}("image_obj" => nothing)) == ""
        @test_throws Exception tag("width-500", Dict{String,Any}("image_obj" => "foobar"))
        res = render_src("{% load cms_image_tags %}{% image image_obj width-400 as test_img %}<img {{ test_img.attrs }} />", Dict{String,Any}("image_obj" => image))
        @test occursin("width=\"400\"", res) && occursin("height=\"300\"", res) && occursin("alt=\"Test image\"", res)
        res = render_src("{% load cms_image_tags %}{% image image_obj width-400 class=\"photo\" title=title|lower alt=\"Alternate\" %}",
                         Dict{String,Any}("image_obj" => image, "title" => "My Wonderful Title"))
        @test all(s -> occursin(s, res), ["width=\"400\"", "height=\"300\"", "class=\"photo\"", "alt=\"Alternate\"", "title=\"my wonderful title\""])
        res = render_src("{% load cms_image_tags %}{% image image_primary|default:image_alternate width-400 %}",
                         Dict{String,Any}("image_primary" => nothing, "image_alternate" => image))
        @test occursin("width=\"400\"", res) && occursin("height=\"300\"", res)
        res = tag("fill-200x200 height-150")
        @test occursin("width=\"150\"", res) && occursin("height=\"150\"", res)
        for bad in ("{% image image_obj fill-200x200|height-150 %}", "{% image image_obj fill-800x600 alt\"test\" %}",
                    "{% image image_obj fill-200x200 as test_img this_one_should_not_be_there %}", "{% image image_obj %}",
                    "{% image image_obj as foo %}", "{% image image_obj class=\"cover-image\"%}")
            @test_throws Juango.TemplateSyntaxError Template("{% load cms_image_tags %}" * bad)
        end
        # image_url
        url = render_src("{% load cms_image_tags %}{% image_url image_obj \"width-400\" \"wagtailimages_serve\" %}", Dict{String,Any}("image_obj" => image))
        @test occursin(Regex("/images/.*/width-400/" * split(image.file.name, "/")[end]), url)
        @test_throws Juango.ImproperlyConfigured render_src("{% load cms_image_tags %}{% image_url image_obj \"width-400\" \"mynonexistingimageserve_view\" %}",
                                                             Dict{String,Any}("image_obj" => image))
        # srcset_image and picture
        res = render_src("{% load cms_image_tags %}{% srcset_image image_obj width-{20,40} sizes=\"100vw\" class=\"test\" %}", Dict{String,Any}("image_obj" => image))
        f20, f40 = test_image_filename(image, "width-20"), test_image_filename(image, "width-40")
        @test assert_html_equal(res, """<img alt="Test image" class="test" height="15" sizes="100vw" src="$f20" srcset="$f20 20w, $f40 40w" width="20">""")
        res = render_src("{% load cms_image_tags %}{% srcset_image image_obj width-{20,40} as bg %}{{ bg.renditions.0.url }} {{ bg.renditions.1.width }}",
                         Dict{String,Any}("image_obj" => image))
        @test res == "$f20 40"
        res = render_src("{% load cms_image_tags %}{% picture image_obj format-{webp,jpeg} width-40 %}", Dict{String,Any}("image_obj" => image))
        fw, fj = test_image_filename(image, "format-webp.width-40"), test_image_filename(image, "format-jpeg.width-40")
        @test occursin("<picture>", res) && occursin("type=\"image/webp\"", res) && occursin(fw, res) && occursin("src=\"$fj\"", res)
        @test render_src("{% load cms_image_tags %}{% picture image_obj width-40 %}", Dict{String,Any}("image_obj" => nothing)) == ""
        # a missing file: a broken image instead of an error (TestMissingImage, shortcuts)
        gone = new_image()
        rm(gone.file.path)
        res = tag("width-400", Dict{String,Any}("image_obj" => gone))
        @test assert_html_equal(res, """<img src="/media/not-found" width="0" height="0" alt="Test image">""")
    end
end

@testset "missing images on pages (TestMissingImage)" begin
    cms_block() do
        r = get(Client(), "/events/christmas/")
        @test r.status == 200
        @test occursin(r"<img[^>]*src=\"/media/not-found\"", text(r)) && occursin("alt=\"A missing image\"", text(r)) &&
              occursin("class=\"feed-image\"", text(r))
        r = get(Client(), "/events/final-event/")
        @test r.status == 200 && occursin("class=\"richtext-image full-width\"", text(r)) &&
              occursin("alt=\"where did my image go?\"", text(r)) && occursin("src=\"/media/not-found\"", text(r))
    end
end

@testset "image formats and rich text (TestFormat, test_rich_text.py)" begin
    img_block() do
        image = new_image()
        fmt = ImageFormat("test name", "test label", "test is-primary", "original")
        @test editor_attributes(fmt, image, "test alt text") ==
              Dict("data-alt" => "test alt text", "data-embedtype" => "image", "data-format" => "test name", "data-id" => image.pk)
        h = image_to_editor_html(fmt, image, "test alt text")
        @test all(s -> occursin(s, h), ["data-embedtype=\"image\"", "data-id=\"$(image.pk)\"", "data-format=\"test name\"",
                                         "data-alt=\"test alt text\"", "class=\"test is-primary\"", "width=\"640\"", "alt=\"test alt text\""])
        h = image_to_editor_html(fmt, image, "Arthur \"two sheds\" Jackson")
        @test occursin("data-alt=\"Arthur &quot;two sheds&quot; Jackson\"", h) && occursin("alt=\"Arthur &quot;two sheds&quot; Jackson\"", h)
        nocls = ImageFormat("test name", "test label", nothing, "original")
        h = image_to_html(nocls, image, "test alt text")
        @test !occursin("class=", h) && occursin("width=\"640\"", h) && occursin("height=\"480\"", h)
        h = image_to_html(fmt, image, "Arthur \"two sheds\" Jackson")
        @test occursin("class=\"test is-primary\"", h) && occursin("alt=\"Arthur &quot;two sheds&quot; Jackson\"", h)
        register_image_format!(fmt)
        @test get_image_format("test name") === fmt
        unregister_image_format!("test name")
        # rich text: an image embed becomes the format's <img>
        html = expand_db_html("<p>a <embed embedtype=\"image\" id=\"$(image.id)\" alt=\"test-alt\" format=\"left\" /></p>")
        @test occursin("class=\"richtext-image left\"", html) && occursin("alt=\"test-alt\"", html) && occursin("width=\"500\"", html)
        html = expand_db_html("<embed embedtype=\"image\" id=\"$(image.id)\" alt=\"x\" format=\"fullwidth\" />")
        @test occursin("class=\"richtext-image full-width\"", html) && occursin("width=\"640\"", html)
        # an unknown image: an <img> with no src
        @test occursin("<img alt=\"\">", expand_db_html("<embed embedtype=\"image\" id=\"999999\" alt=\"x\" format=\"left\" />"))
    end
end

@testset "ImageChooserBlock and ImageBlock (test_blocks.py)" begin
    img_block() do
        image = new_image()
        b = ImageChooserBlock()
        @test to_python(b, image.id) == image && to_python(b, nothing) === nothing
        @test get_prep_value(b, image) == image.id
        @test normalize(b, image.id) == image && normalize(b, image) == image
        html = string(render(b, image))
        @test occursin("<img", html) && occursin("alt=\"Test image\"", html) && occursin("src=\"" * get_rendition(image, "original").url, html)
        local vals
        @test nq(() -> (vals = bulk_to_python(b, [image.id, nothing, image.id]))) == 1
        @test vals[1] == image && vals[2] === nothing && vals[3] == image && vals[1] !== vals[3]
        @test extract_references(b, image) == [(Image, string(image.pk), "", "")]
        # ImageBlock: image, decorative and alt text together
        ib = ImageBlock(required = false)
        v = to_python(ib, Dict("image" => image.id, "decorative" => false, "alt_text" => "Sample alt text"))
        @test v.id == image.id && v.contextual_alt_text == "Sample alt text" && v.decorative == false
        @test v != image                                            # (the alt text counts, as Wagtail's __eq__)
        @test get_prep_value(ib, v) == Dict("image" => image.id, "decorative" => false, "alt_text" => "Sample alt text")
        d = to_python(ib, Dict("image" => image.id, "decorative" => true, "alt_text" => "x"))
        @test d.decorative == true && d.contextual_alt_text == ""
        fromid = to_python(ib, image.id)                            # a stored id (an ImageChooserBlock before)
        @test fromid.id == image.id && fromid.contextual_alt_text == "Test image" && fromid.decorative == false
        @test to_python(ib, Dict("image" => nothing, "decorative" => false, "alt_text" => "")) === nothing
        html = string(render(ib, v))
        @test occursin("<figure>", html) && occursin("alt=\"Sample alt text\"", html) && occursin("width=\"600\"", html) && occursin("loading=\"lazy\"", html)
        @test assert_html_equal(string(render(ImageBlock(), d)), "<figure>" * img_tag(get_rendition(d, "fill-600x338"), Dict("loading" => "lazy")).s * "</figure>")
        req = ImageBlock()
        @test_throws BlockValidationError clean(req, to_python(req, Dict("image" => image.id, "decorative" => false, "alt_text" => "")))
        @test clean(req, to_python(req, Dict("image" => image.id, "decorative" => true, "alt_text" => ""))).id == image.id
        @test_throws BlockValidationError clean(req, nothing)
        @test clean(ImageBlock(required = false), nothing) === nothing
    end
end

@testset "the serve view (tests.py TestFrontendServeView, TestSignatureGeneration)" begin
    @test generate_signature(100, "fill-800x600"; key = "not needed") == "xnZOzQyUg6pkfciqcfRJRosOrGg="
    override_settings(; SECRET_KEY = "not needed") do
        @test generate_signature(100, "fill-800x600") == "xnZOzQyUg6pkfciqcfRJRosOrGg="
        @test verify_signature("xnZOzQyUg6pkfciqcfRJRosOrGg=", 100, "fill-800x600")
        @test !verify_signature("xnZOzQyUg6pkfciqcfRJRosOrGg=", 200, "fill-800x600")
        @test !verify_signature("xnZOzQyUg6pkfciqcfRJRosOrGg=", 100, "fill-800x700")
    end
    urls = Any[image_serve_urls()...,
               image_serve_urls(; name = "wagtailimages_serve_action_serve", prefix = "testimages/actions/serve/", action = "serve")...,
               image_serve_urls(; name = "wagtailimages_serve_action_redirect", prefix = "testimages/actions/redirect/", action = "redirect")...,
               image_serve_urls(; name = "wagtailimages_serve_custom_key", prefix = "testimages/custom_key/", key = "custom")...,
               cms_urls()...]
    img_block(; SECRET_KEY = "not needed", ROOT_URLCONF = urls) do
        image = new_image()
        sig(id = image.id, spec = "fill-800x600"; key = nothing) = generate_signature(id, spec; key)
        u(name, s, spec = "fill-800x600"; id = image.id) = (x = reverse_url(name; signature = s, image_id = string(id), filter_spec = spec);
                                                            endswith(x, "/") ? x : x * "/")
        r = get(Client(), u("wagtailimages_serve", sig()))
        @test r.status == 200 && getheader(r, "Content-Type") == "image/png"
        @test getheader(r, "Content-Security-Policy") == "default-src 'none'" && getheader(r, "X-Content-Type-Options") == "nosniff"
        @test IMG.image_format(Vector{UInt8}(r.body)) === :png && IMG.get_size(IMG.open_image(Vector{UInt8}(r.body))) == (640, 480)
        svg = new_image(title = "Test SVG", file = test_image_file_svg())
        r = get(Client(), u("wagtailimages_serve", sig(svg.id); id = svg.id))
        @test r.status == 200 && getheader(r, "Content-Type") == "image/svg+xml" && occursin("<svg", String(copy(r.body)))
        # test_get_avif: an AVIF upload served as AVIF (with WAGTAILIMAGES_FORMAT_CONVERSIONS avif => avif)
        avif = new_image(title = "Test AVIF", file = UploadedFile("test.png", IMG.save_as_avif(IMG.Raster(640, 480, (255, 255, 255, 255)))))
        override_settings(; WAGTAILIMAGES_FORMAT_CONVERSIONS = Dict("avif" => "avif")) do
            r = get(Client(), u("wagtailimages_serve", sig(avif.id); id = avif.id))
            @test r.status == 200 && getheader(r, "Content-Type") == "image/avif"
            @test IMG.open_image(Vector{UInt8}(r.body)).format === :avif
        end
        @test get(Client(), u("wagtailimages_serve", sig()) * "test.png").status == 200
        @test get(Client(), u("wagtailimages_serve", sig()) * "test/test.png").status == 404
        r = get(Client(), u("wagtailimages_serve_action_serve", sig()))
        @test r.status == 200 && getheader(r, "Content-Type") == "image/png" && getheader(r, "Cache-Control") == "max-age=3600, public"
        r = get(Client(), u("wagtailimages_serve_action_redirect", sig()))
        name, ext = splitext(basename(image.file.name))
        @test r.status == 302 && getheader(r, "Location") == "/media/images/$name.2e16d0ba.fill-800x600$ext"
        @test_throws Juango.ImproperlyConfigured image_serve_view(; action = "unknown")
        @test get(Client(), u("wagtailimages_serve_custom_key", sig(; key = "custom")) * "test.png").status == 200
        @test get(Client(), u("wagtailimages_serve_custom_key", sig()) * "test.png").status == 403
        @test get(Client(), u("wagtailimages_serve", sig(image.id + 1))).status == 403
        @test get(Client(), u("wagtailimages_serve", sig(image.id, "bad-filter-spec"), "bad-filter-spec")).status == 400
        rm(image.file.path)
        delete!(filter(objects(Rendition); image_id = image.id))           # (Wagtail's test has made none yet)
        @test get(Client(), u("wagtailimages_serve", sig())).status == 410
    end
end

@testset "deleting files (signal handlers)" begin
    img_block() do
        image = new_image()
        r = get_rendition(image, "width-100")
        paths = [image.file.path, r.file.path]
        @test all(isfile, paths)
        delete!(image)
        @test !any(isfile, paths)
        @test count(objects(Rendition)) == 0
    end
end

end # testset
