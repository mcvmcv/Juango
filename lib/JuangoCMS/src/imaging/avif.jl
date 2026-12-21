# AVIF, through libavif (libavif_jll; dav1d decodes, libaom encodes), in memory ---------------------------------------
#
# libavif's structs are read and written through the Julia mirrors below, of their fields up to the last one Juango
# uses (libavif adds fields only at the ends of its structs within a major version).

struct AvifRWDataC
    data::Ptr{UInt8}
    size::Csize_t
end
struct AvifImageTimingC
    timescale::UInt64
    pts::Float64
    ptsInTimescales::UInt64
    duration::Float64
    durationInTimescales::UInt64
end
struct AvifImageC                   # (avifImage, up to imir)
    width::UInt32
    height::UInt32
    depth::UInt32
    yuvFormat::Cint
    yuvRange::Cint
    yuvChromaSamplePosition::Cint
    yuvPlanes::NTuple{3,Ptr{UInt8}}
    yuvRowBytes::NTuple{3,UInt32}
    imageOwnsYUVPlanes::Cint
    alphaPlane::Ptr{UInt8}
    alphaRowBytes::UInt32
    imageOwnsAlphaPlane::Cint
    alphaPremultiplied::Cint
    icc::AvifRWDataC
    colorPrimaries::UInt16
    transferCharacteristics::UInt16
    matrixCoefficients::UInt16
    clli::NTuple{2,UInt16}
    transformFlags::UInt32
    pasp::NTuple{2,UInt32}
    clap::NTuple{8,UInt32}
    irot::UInt8
    imir::UInt8
end
struct AvifDecoderC                 # (avifDecoder, up to alphaPresent)
    codecChoice::Cint
    maxThreads::Cint
    requestedSource::Cint
    allowProgressive::Cint
    allowIncremental::Cint
    ignoreExif::Cint
    ignoreXMP::Cint
    imageSizeLimit::UInt32
    imageDimensionLimit::UInt32
    imageCountLimit::UInt32
    strictFlags::UInt32
    image::Ptr{AvifImageC}
    imageIndex::Cint
    imageCount::Cint
    progressiveState::Cint
    imageTiming::AvifImageTimingC
    timescale::UInt64
    duration::Float64
    durationInTimescales::UInt64
    repetitionCount::Cint
    alphaPresent::Cint
end
struct AvifEncoderC                 # (avifEncoder, up to autoTiling)
    codecChoice::Cint
    maxThreads::Cint
    speed::Cint
    keyframeInterval::Cint
    timescale::UInt64
    repetitionCount::Cint
    extraLayerCount::UInt32
    quality::Cint
    qualityAlpha::Cint
    minQuantizer::Cint
    maxQuantizer::Cint
    minQuantizerAlpha::Cint
    maxQuantizerAlpha::Cint
    tileRowsLog2::Cint
    tileColsLog2::Cint
    autoTiling::Cint
end
mutable struct AvifRGBImageC
    width::UInt32
    height::UInt32
    depth::UInt32
    format::Cint
    chromaUpsampling::Cint
    chromaDownsampling::Cint
    avoidLibYUV::Cint
    ignoreAlpha::Cint
    alphaPremultiplied::Cint
    isFloat::Cint
    maxThreads::Cint
    pixels::Ptr{UInt8}
    rowBytes::UInt32
    AvifRGBImageC() = new()
end
mutable struct AvifCropRectC
    x::UInt32
    y::UInt32
    width::UInt32
    height::UInt32
    AvifCropRectC() = new(0, 0, 0, 0)
end

# A field of a libavif struct `T` at `p`, read or written
avif_get(p::Ptr, ::Type{T}, f::Symbol) where {T} =
    unsafe_load(Ptr{fieldtype(T, f)}(p + fieldoffset(T, Base.fieldindex(T, f))))
avif_set!(p::Ptr, ::Type{T}, f::Symbol, v) where {T} =
    unsafe_store!(Ptr{fieldtype(T, f)}(p + fieldoffset(T, Base.fieldindex(T, f))), convert(fieldtype(T, f), v))

avif_result_string(r::Integer) = unsafe_string(ccall((:avifResultToString, libavif), Cstring, (Cint,), r))
avif_check(r::Integer, what) = r == 0 || throw(ImageDecodeError("corrupt avif image: $what: " * avif_result_string(r)))

const AVIF_PIXEL_FORMAT_YUV444 = Cint(1)
const AVIF_PIXEL_FORMAT_YUV422 = Cint(2)
const AVIF_PIXEL_FORMAT_YUV420 = Cint(3)
const AVIF_PIXEL_FORMAT_YUV400 = Cint(4)
const AVIF_RGB_FORMAT_RGB = Cint(0)
const AVIF_RGB_FORMAT_RGBA = Cint(1)
const AVIF_TRANSFORM_CLAP = UInt32(1 << 1)
const AVIF_TRANSFORM_IROT = UInt32(1 << 2)
const AVIF_TRANSFORM_IMIR = UInt32(1 << 3)

# The decoder's current image as a Raster: grey (a 4:0:0 image) or RGB, with alpha if it has any, 8 bits (libavif
# scales deeper samples and undoes premultiplied alpha); the clean aperture, rotation and mirroring applied
function avif_raster(img::Ptr{AvifImageC}, frames::Int)
    im = unsafe_load(img)
    W = Int(im.width); H = Int(im.height)
    alpha = im.alphaPlane != C_NULL
    grey = im.yuvFormat == AVIF_PIXEL_FORMAT_YUV400
    rgb = AvifRGBImageC()
    ccall((:avifRGBImageSetDefaults, libavif), Cvoid, (Ref{AvifRGBImageC}, Ptr{AvifImageC}), rgb, img)
    rgb.depth = 8; rgb.format = alpha ? AVIF_RGB_FORMAT_RGBA : AVIF_RGB_FORMAT_RGB
    rgb.alphaPremultiplied = 0; rgb.maxThreads = 1
    c = alpha ? 4 : 3
    buf = Vector{UInt8}(undef, W * H * c)
    rgb.rowBytes = W * c
    GC.@preserve buf begin
        rgb.pixels = pointer(buf)
        avif_check(ccall((:avifImageYUVToRGB, libavif), Cint, (Ptr{AvifImageC}, Ref{AvifRGBImageC}), img, rgb), "colour conversion")
    end
    r = Raster(W, H, c, buf; format = :avif, frames)
    grey && (r = Raster(W, H, alpha ? 2 : 1, UInt8[buf[i*c+k] for i in 0:(W * H - 1) for k in (alpha ? (1, 4) : (1,))];
                        format = :avif, frames))
    # clap (the clean aperture: a crop about the centre), then irot (anti-clockwise quarter turns), then imir, in the
    # order the specification gives them
    if im.transformFlags & AVIF_TRANSFORM_CLAP != 0
        rect = AvifCropRectC()
        clap = Ref(im.clap)
        ok = ccall((:avifCropRectFromCleanApertureBox, libavif), Cint, (Ref{AvifCropRectC}, Ptr{Cvoid}, UInt32, UInt32, Ptr{Cvoid}),
                   rect, clap, W, H, C_NULL)
        if ok != 0 && rect.width >= 1 && rect.height >= 1
            r = crop(r, (Int(rect.x), Int(rect.y), Int(rect.x + rect.width), Int(rect.y + rect.height)))
        end
    end
    if im.transformFlags & AVIF_TRANSFORM_IROT != 0
        for _ in 1:(im.irot & 0x03)
            r = avif_rotate_ccw(r)
        end
    end
    if im.transformFlags & AVIF_TRANSFORM_IMIR != 0
        # (ISO/IEC 23008-12:2022: axis 0 exchanges the top and bottom, 1 the left and right)
        r = im.imir & 0x01 == 0 ? avif_flip_tb(r) : avif_flip_lr(r)
    end
    r.format = :avif; r.frames = frames
    r
end

# An AVIF's images through libavif: (frames, durations in milliseconds, loop count) of up to `limit` images: the primary
# image of a still, every frame of an image sequence (libavif's AVIF_DECODER_SOURCE_AUTO)
function avif_decode(b::Vector{UInt8}; limit::Int = typemax(Int))
    dec = ccall((:avifDecoderCreate, libavif), Ptr{AvifDecoderC}, ())
    dec == C_NULL && throw(OutOfMemoryError())
    try
        # (as lenient as Pillow's and Juango's own decoder were: no strict checks of pixi, clap or the alpha's ispe)
        avif_set!(dec, AvifDecoderC, :strictFlags, 0)
        avif_set!(dec, AvifDecoderC, :maxThreads, 1)
        avif_set!(dec, AvifDecoderC, :ignoreExif, 1); avif_set!(dec, AvifDecoderC, :ignoreXMP, 1)
        GC.@preserve b begin
            avif_check(ccall((:avifDecoderSetIOMemory, libavif), Cint, (Ptr{AvifDecoderC}, Ptr{UInt8}, Csize_t), dec, b, length(b)), "reading")
            avif_check(ccall((:avifDecoderParse, libavif), Cint, (Ptr{AvifDecoderC},), dec), "parsing")
            n = Int(avif_get(dec, AvifDecoderC, :imageCount))
            frames = Raster[]; durations = Int[]
            while length(frames) < min(n, limit)
                avif_check(ccall((:avifDecoderNextImage, libavif), Cint, (Ptr{AvifDecoderC},), dec), "decoding")
                push!(frames, avif_raster(avif_get(dec, AvifDecoderC, :image), n))
                push!(durations, round(Int, 1000 * avif_get(dec, AvifDecoderC, :imageTiming).duration))
            end
            isempty(frames) && throw(ImageDecodeError("corrupt avif image: no images"))
            rep = Int(avif_get(dec, AvifDecoderC, :repetitionCount))
            return frames, durations, rep < 0 ? 0 : rep + 1
        end
    finally
        ccall((:avifDecoderDestroy, libavif), Cvoid, (Ptr{AvifDecoderC},), dec)
    end
end

"An AVIF's primary image (or an image sequence's first frame, with the frame count)."
decode_avif(b::Vector{UInt8}) = avif_decode(b; limit = 1)[1][1]

"""
    decode_avif_frames(bytes) -> (frames, durations, loop)

Every frame of an AVIF image sequence (one for a still image), each frame's duration in milliseconds, and the loop
count (0 for ever).
"""
decode_avif_frames(b::Vector{UInt8}; limit::Int = typemax(Int)) = avif_decode(b; limit)

function avif_rotate_ccw(r::Raster)
    w, h, c = r.width, r.height, r.channels
    out = Vector{UInt8}(undef, w * h * c)
    # pixel (x, y) moves to (y, w-1-x) in the h-wide result
    for y in 0:(h - 1), x in 0:(w - 1), k in 1:c
        out[((w - 1 - x) * h + y) * c + k] = r.data[(y * w + x) * c + k]
    end
    Raster(h, w, c, out; format = r.format)
end
function avif_flip_lr(r::Raster)
    w, h, c = r.width, r.height, r.channels
    out = similar(r.data)
    for y in 0:(h - 1), x in 0:(w - 1), k in 1:c
        out[(y * w + (w - 1 - x)) * c + k] = r.data[(y * w + x) * c + k]
    end
    Raster(w, h, c, out; format = r.format)
end
function avif_flip_tb(r::Raster)
    w, h, c = r.width, r.height, r.channels
    out = similar(r.data)
    for y in 0:(h - 1)
        copyto!(out, (h - 1 - y) * w * c + 1, r.data, y * w * c + 1, w * c)
    end
    Raster(w, h, c, out; format = r.format)
end

# --- writing AVIF ----------------------------------------------------------------------------------------------------

# An avifImage of the raster (free with avifImageDestroy): YUV at `depth` bits in `subsampling` (4:0:0 for a grey
# image), full range, BT.601 matrix as Pillow's (lossless: 4:4:4 with the identity matrix, so exact); alpha if
# `alpha`
function avif_image(r::Raster, alpha::Bool; subsampling::AbstractString, lossless::Bool, depth::Integer)
    fmt = lossless ? AVIF_PIXEL_FORMAT_YUV444 : r.channels <= 2 ? AVIF_PIXEL_FORMAT_YUV400 :
          subsampling == "4:4:4" ? AVIF_PIXEL_FORMAT_YUV444 : subsampling == "4:2:2" ? AVIF_PIXEL_FORMAT_YUV422 : AVIF_PIXEL_FORMAT_YUV420
    img = ccall((:avifImageCreate, libavif), Ptr{AvifImageC}, (UInt32, UInt32, UInt32, Cint), r.width, r.height, depth, fmt)
    img == C_NULL && throw(OutOfMemoryError())
    avif_set!(img, AvifImageC, :yuvRange, 1)                                # AVIF_RANGE_FULL
    avif_set!(img, AvifImageC, :colorPrimaries, 1)                          # BT.709 (sRGB's)
    avif_set!(img, AvifImageC, :transferCharacteristics, 13)                # sRGB
    avif_set!(img, AvifImageC, :matrixCoefficients, lossless ? 0 : 6)       # identity, or BT.601
    src = convert_channels(r, alpha ? 4 : 3)
    rgb = AvifRGBImageC()
    ccall((:avifRGBImageSetDefaults, libavif), Cvoid, (Ref{AvifRGBImageC}, Ptr{AvifImageC}), rgb, img)
    rgb.depth = 8; rgb.format = alpha ? AVIF_RGB_FORMAT_RGBA : AVIF_RGB_FORMAT_RGB
    rgb.rowBytes = src.width * src.channels
    res = GC.@preserve src begin
        rgb.pixels = pointer(src.data)
        ccall((:avifImageRGBToYUV, libavif), Cint, (Ptr{AvifImageC}, Ref{AvifRGBImageC}), img, rgb)
    end
    if res != 0
        ccall((:avifImageDestroy, libavif), Cvoid, (Ptr{AvifImageC},), img)
        throw(ErrorException("libavif: " * avif_result_string(res)))
    end
    img
end

# Encode with libavif's encoder (libaom): `add(enc)` adds the images
function avif_encode(add; quality::Integer, lossless::Bool, speed::Integer, loop::Union{Nothing,Integer} = nothing, aq::Bool = false)
    enc = ccall((:avifEncoderCreate, libavif), Ptr{AvifEncoderC}, ())
    enc == C_NULL && throw(OutOfMemoryError())
    try
        q = lossless ? 100 : clamp(quality, 0, 100)
        avif_set!(enc, AvifEncoderC, :quality, q); avif_set!(enc, AvifEncoderC, :qualityAlpha, q)
        avif_set!(enc, AvifEncoderC, :speed, clamp(speed, 0, 10))
        avif_set!(enc, AvifEncoderC, :maxThreads, 1)
        avif_set!(enc, AvifEncoderC, :timescale, 1000)
        loop === nothing || avif_set!(enc, AvifEncoderC, :repetitionCount, loop == 0 ? -1 : loop - 1)
        aq && ccall((:avifEncoderSetCodecSpecificOption, libavif), Cint, (Ptr{AvifEncoderC}, Cstring, Cstring), enc, "aq-mode", "1")
        add(enc)
        out = Ref(AvifRWDataC(C_NULL, 0))
        r = ccall((:avifEncoderFinish, libavif), Cint, (Ptr{AvifEncoderC}, Ref{AvifRWDataC}), enc, out)
        r == 0 || throw(ErrorException("libavif: " * avif_result_string(r)))
        bytes = copy(unsafe_wrap(Array, out[].data, Int(out[].size)))
        ccall((:avifRWDataFree, libavif), Cvoid, (Ref{AvifRWDataC},), out)
        return bytes
    finally
        ccall((:avifEncoderDestroy, libavif), Cvoid, (Ptr{AvifEncoderC},), enc)
    end
end

function avif_add_image(enc::Ptr{AvifEncoderC}, r::Raster, alpha::Bool, duration::Integer, flags::Integer;
                        subsampling::AbstractString, lossless::Bool, depth::Integer)
    img = avif_image(r, alpha; subsampling, lossless, depth)
    try
        res = ccall((:avifEncoderAddImage, libavif), Cint, (Ptr{AvifEncoderC}, Ptr{AvifImageC}, UInt64, UInt32), enc, img, duration, flags)
        res == 0 || throw(ErrorException("libavif: " * avif_result_string(res)))
    finally
        ccall((:avifImageDestroy, libavif), Cvoid, (Ptr{AvifImageC},), img)
    end
end

"""
    save_as_avif(img; quality=80, subsampling="4:2:0", lossless=false, speed=6, depth=8, aq=false) -> Vector{UInt8}

Encode as AVIF with libavif and libaom, as Pillow's `save(..., "AVIF", quality=, speed=, subsampling=)`: `quality`
0-100 (Pillow's), `speed` 0 (slowest, smallest) to 10; grey images as 4:0:0; transparency as an alpha image;
`lossless` exactly (4:4:4, the identity matrix, quality 100); `depth` 8, 10 or 12 bits; `aq` libaom's adaptive
quantisation.
"""
function save_as_avif(img::Raster; quality::Integer = 80, subsampling::AbstractString = "4:2:0", lossless::Bool = false,
                      speed::Integer = 6, depth::Integer = 8, aq::Bool = false)
    W, H = img.width, img.height
    (W >= 1 && H >= 1 && W <= 65536 && H <= 65536) || throw(ArgumentError("AVIF images are at most 65536×65536"))
    subsampling in ("4:2:0", "4:2:2", "4:4:4") ||
        throw(ArgumentError("AVIF subsampling must be \"4:2:0\", \"4:2:2\" or \"4:4:4\""))
    depth in (8, 10, 12) || throw(ArgumentError("AVIF depth must be 8, 10 or 12"))
    alpha = has_alpha(img) && any(i -> img.data[i] != 0xff, img.channels:img.channels:length(img.data))
    avif_encode(; quality, lossless, speed, aq) do enc
        avif_add_image(enc, img, alpha, 1, 2; subsampling, lossless, depth)          # (AVIF_ADD_IMAGE_FLAG_SINGLE)
    end
end

"""
    save_as_avif_animated(frames, durations; loop=0, quality=80, lossless=false, speed=6, depth=8) -> Vector{UInt8}

An AVIF image sequence through libavif (as Pillow's `save_all`): each frame's duration in milliseconds, `loop` the
loop count (0 for ever).
"""
function save_as_avif_animated(frames::Vector{Raster}, durations::Vector{Int}; loop::Integer = 0, quality::Integer = 80,
                               lossless::Bool = false, speed::Integer = 6, depth::Integer = 8)
    isempty(frames) && throw(ArgumentError("an animated AVIF needs a frame"))
    length(durations) == length(frames) || throw(ArgumentError("one duration per frame"))
    W, H = frames[1].width, frames[1].height
    (W <= 65536 && H <= 65536) || throw(ArgumentError("AVIF images are at most 65536×65536"))
    grey = frames[1].channels <= 2
    alpha = any(f -> has_alpha(f) && any(i -> f.data[i] != 0xff, f.channels:f.channels:length(f.data)), frames)
    avif_encode(; quality, lossless, speed, loop) do enc
        for (k, f) in enumerate(frames)
            (f.width, f.height) == (W, H) || (f = resize(f, (W, H)))
            f = convert_channels(f, (grey ? 1 : 3) + alpha)
            avif_add_image(enc, f, alpha, max(durations[k], 1), 0; subsampling = "4:2:0", lossless, depth)
        end
    end
end
