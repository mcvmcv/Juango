# WebP, through libwebp (libwebp_jll): libwebp's encoder (WebPEncode) for a still, WebPAnimEncoder (libwebpmux) for
# an animation and WebPAnimDecoder (libwebpdemux) to read either, as Pillow's WebP plugin; in memory -----------------

const WEBP_ENCODER_ABI_VERSION = Cint(0x0210)
const WEBP_DECODER_ABI_VERSION = Cint(0x0210)
const WEBP_MUX_ABI_VERSION = Cint(0x0109)
const WEBP_DEMUX_ABI_VERSION = Cint(0x0107)

# libwebp's structs (encode.h, decode.h, mux.h, demux.h; libwebp 1.x), filled by its Init functions
mutable struct WebPConfigC
    lossless::Cint
    quality::Cfloat
    method::Cint
    image_hint::Cint
    target_size::Cint
    target_PSNR::Cfloat
    segments::Cint
    sns_strength::Cint
    filter_strength::Cint
    filter_sharpness::Cint
    filter_type::Cint
    autofilter::Cint
    alpha_compression::Cint
    alpha_filtering::Cint
    alpha_quality::Cint
    pass::Cint
    show_compressed::Cint
    preprocessing::Cint
    partitions::Cint
    partition_limit::Cint
    emulate_jpeg_size::Cint
    thread_level::Cint
    low_memory::Cint
    near_lossless::Cint
    exact::Cint
    use_delta_palette::Cint
    use_sharp_yuv::Cint
    qmin::Cint
    qmax::Cint
    WebPConfigC() = new()
end
mutable struct WebPPictureC
    use_argb::Cint
    colorspace::Cint
    width::Cint
    height::Cint
    y::Ptr{UInt8}
    u::Ptr{UInt8}
    v::Ptr{UInt8}
    y_stride::Cint
    uv_stride::Cint
    a::Ptr{UInt8}
    a_stride::Cint
    pad1::NTuple{2,UInt32}
    argb::Ptr{UInt32}
    argb_stride::Cint
    pad2::NTuple{3,UInt32}
    writer::Ptr{Cvoid}
    custom_ptr::Ptr{Cvoid}
    extra_info_type::Cint
    extra_info::Ptr{UInt8}
    stats::Ptr{Cvoid}
    error_code::Cint
    progress_hook::Ptr{Cvoid}
    user_data::Ptr{Cvoid}
    pad3::NTuple{3,UInt32}
    pad4::Ptr{UInt8}
    pad5::Ptr{UInt8}
    pad6::NTuple{8,UInt32}
    memory_::Ptr{Cvoid}
    memory_argb_::Ptr{Cvoid}
    pad7::NTuple{2,Ptr{Cvoid}}
    WebPPictureC() = new()
end
mutable struct WebPAnimEncoderOptionsC
    bgcolor::UInt32
    loop_count::Cint
    minimize_size::Cint
    kmin::Cint
    kmax::Cint
    allow_mixed::Cint
    verbose::Cint
    padding::NTuple{4,UInt32}
    WebPAnimEncoderOptionsC() = new()
end
mutable struct WebPDataC
    bytes::Ptr{UInt8}
    size::Csize_t
end
mutable struct WebPAnimDecoderOptionsC
    color_mode::Cint
    use_threads::Cint
    padding::NTuple{7,UInt32}
    WebPAnimDecoderOptionsC() = new()
end
mutable struct WebPAnimInfoC
    canvas_width::UInt32
    canvas_height::UInt32
    loop_count::UInt32
    bgcolor::UInt32
    frame_count::UInt32
    pad::NTuple{4,UInt32}
    WebPAnimInfoC() = new()
end
mutable struct WebPBitstreamFeaturesC
    width::Cint
    height::Cint
    has_alpha::Cint
    has_animation::Cint
    format::Cint
    pad::NTuple{5,UInt32}
    WebPBitstreamFeaturesC() = new()
end

# A WebP encoder's settings, as Pillow's: libwebp's default preset at `quality`, then the rest
function webp_config(; quality::Real = 80, lossless::Bool = false, method::Integer = 4, alpha_quality::Integer = 100,
                     exact::Bool = false, near_lossless::Integer = 100)
    c = WebPConfigC()
    ccall((:WebPConfigInitInternal, libwebp), Cint, (Ref{WebPConfigC}, Cint, Cfloat, Cint), c, 0, quality,
          WEBP_ENCODER_ABI_VERSION) == 0 && throw(ErrorException("libwebp: version mismatch"))
    c.lossless = lossless; c.quality = clamp(quality, 0, 100); c.method = clamp(method, 0, 6)
    c.alpha_quality = clamp(alpha_quality, 0, 100); c.exact = exact; c.near_lossless = clamp(near_lossless, 0, 100)
    ccall((:WebPValidateConfig, libwebp), Cint, (Ref{WebPConfigC},), c) == 0 && throw(ArgumentError("invalid WebP settings"))
    c
end

# A WebPPicture of the image's pixels as ARGB (as Pillow's: RGB with opaque alpha); free with webp_free_picture
function webp_picture(r::Raster)
    (r.width <= 16383 && r.height <= 16383) || throw(ArgumentError("WebP images are at most 16383×16383"))
    pic = WebPPictureC()
    ccall((:WebPPictureInitInternal, libwebp), Cint, (Ref{WebPPictureC}, Cint), pic, WEBP_ENCODER_ABI_VERSION) == 0 &&
        throw(ErrorException("libwebp: version mismatch"))
    pic.use_argb = 1; pic.width = r.width; pic.height = r.height
    rgba = convert_channels(r, 4)
    ccall((:WebPPictureImportRGBA, libwebp), Cint, (Ref{WebPPictureC}, Ptr{UInt8}, Cint), pic, rgba.data, 4 * r.width) == 0 &&
        throw(OutOfMemoryError())
    pic
end
webp_free_picture(pic::WebPPictureC) = ccall((:WebPPictureFree, libwebp), Cvoid, (Ref{WebPPictureC},), pic)

function webp_write(data::Ptr{UInt8}, n::Csize_t, pic::Ptr{WebPPictureC})::Cint
    io = unsafe_pointer_to_objref(unsafe_load(Ptr{Ptr{Cvoid}}(pic + fieldoffset(WebPPictureC, 17))))::IOBuffer
    unsafe_write(io, data, n)
    1
end

"""
    save_as_webp(img; quality=80, lossless=false, alpha_quality=100, exact=false, method=4, near_lossless=100) -> Vector{UInt8}

Encode with libwebp, as Pillow's `save(..., "WEBP", ...)`: lossy at `quality` (transparency in an ALPH chunk, at
`alpha_quality`), or lossless; `method` 0 (fastest) to 6 (smallest); unless `exact`, the colours under fully
transparent pixels aren't kept; `near_lossless` under 100 lets a lossless image's colours move a little for a smaller
file (libwebp's `-near_lossless`).
"""
function save_as_webp(r::Raster; quality::Real = 80, lossless::Bool = false, alpha_quality::Integer = 100, exact::Bool = false,
                      method::Integer = 4, near_lossless::Integer = 100)
    config = webp_config(; quality, lossless, method, alpha_quality, exact, near_lossless)
    pic = webp_picture(r)
    io = IOBuffer()
    try
        GC.@preserve io begin
            pic.writer = @cfunction(webp_write, Cint, (Ptr{UInt8}, Csize_t, Ptr{WebPPictureC}))
            pic.custom_ptr = pointer_from_objref(io)
            ccall((:WebPEncode, libwebp), Cint, (Ref{WebPConfigC}, Ref{WebPPictureC}), config, pic) == 0 &&
                throw(ErrorException("libwebp: encoding failed (error $(pic.error_code))"))
        end
    finally
        webp_free_picture(pic)
    end
    take!(io)
end
save_as_webp_lossless(r::Raster; kw...) = save_as_webp(r; lossless = true, kw...)

"""
    save_as_webp_animated(frames, durations; loop=0, quality=80, lossless=false, alpha_quality=100, exact=false,
                          method=4, kmin=nothing, kmax=nothing) -> Vector{UInt8}

An animated WebP through libwebp's WebPAnimEncoder (as Pillow's `save_all`): each frame's duration in milliseconds,
`loop` the loop count (0 for ever); key frames at most `kmax` and at least `kmin` frames apart (libwebp's and Pillow's
defaults: 3 and 5 lossy, 9 and 17 lossless; `kmax = 0` none after the first, `kmax = 1` every frame).
"""
function save_as_webp_animated(frames::Vector{Raster}, durations::Vector{Int}; loop::Integer = 0, quality::Real = 80,
                               lossless::Bool = false, alpha_quality::Integer = 100, exact::Bool = false,
                               method::Integer = 4, kmin::Union{Nothing,Integer} = nothing, kmax::Union{Nothing,Integer} = nothing)
    isempty(frames) && throw(ArgumentError("an animated WebP needs a frame"))
    W, H = frames[1].width, frames[1].height
    (W <= 16383 && H <= 16383) || throw(ArgumentError("animated WebP images are at most 16383×16383"))
    opts = WebPAnimEncoderOptionsC()
    ccall((:WebPAnimEncoderOptionsInitInternal, libwebpmux), Cint, (Ref{WebPAnimEncoderOptionsC}, Cint), opts,
          WEBP_MUX_ABI_VERSION) == 0 && throw(ErrorException("libwebpmux: version mismatch"))
    opts.loop_count = loop; opts.bgcolor = 0x00000000
    opts.kmin = something(kmin, lossless ? 9 : 3); opts.kmax = something(kmax, lossless ? 17 : 5)
    config = webp_config(; quality, lossless, method, alpha_quality, exact)
    enc = ccall((:WebPAnimEncoderNewInternal, libwebpmux), Ptr{Cvoid}, (Cint, Cint, Ref{WebPAnimEncoderOptionsC}, Cint),
                W, H, opts, WEBP_MUX_ABI_VERSION)
    enc == C_NULL && throw(OutOfMemoryError())
    failed() = throw(ErrorException("libwebp: " * unsafe_string(ccall((:WebPAnimEncoderGetError, libwebpmux), Cstring, (Ptr{Cvoid},), enc))))
    try
        t = 0
        for (k, f) in enumerate(frames)
            (f.width, f.height) == (W, H) || (f = resize(f, (W, H)))
            pic = webp_picture(f)
            try
                ccall((:WebPAnimEncoderAdd, libwebpmux), Cint, (Ptr{Cvoid}, Ref{WebPPictureC}, Cint, Ref{WebPConfigC}),
                      enc, pic, t, config) == 0 && failed()
            finally
                webp_free_picture(pic)
            end
            t += k <= length(durations) ? durations[k] : 100
        end
        ccall((:WebPAnimEncoderAdd, libwebpmux), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Ptr{Cvoid}), enc, C_NULL, t, C_NULL) == 0 && failed()
        data = WebPDataC(C_NULL, 0)
        ccall((:WebPAnimEncoderAssemble, libwebpmux), Cint, (Ptr{Cvoid}, Ref{WebPDataC}), enc, data) == 0 && failed()
        out = copy(unsafe_wrap(Array, data.bytes, Int(data.size)))
        ccall((:WebPFree, libwebp), Cvoid, (Ptr{Cvoid},), data.bytes)
        return out
    finally
        ccall((:WebPAnimEncoderDelete, libwebpmux), Cvoid, (Ptr{Cvoid},), enc)
    end
end

# A WebP's frames through libwebp's WebPAnimDecoder (a still is one frame): (frames as RGBA canvases, durations in
# milliseconds, loop count, whether it has alpha, frame count), up to `limit` frames.
function webp_decode_frames(b::Vector{UInt8}; limit::Int = typemax(Int))
    feat = WebPBitstreamFeaturesC()
    ccall((:WebPGetFeaturesInternal, libwebp), Cint, (Ptr{UInt8}, Csize_t, Ref{WebPBitstreamFeaturesC}, Cint),
          b, length(b), feat, WEBP_DECODER_ABI_VERSION) == 0 || throw(ImageDecodeError("corrupt webp image: no WebP header"))
    opts = WebPAnimDecoderOptionsC()
    ccall((:WebPAnimDecoderOptionsInitInternal, libwebpdemux), Cint, (Ref{WebPAnimDecoderOptionsC}, Cint), opts,
          WEBP_DEMUX_ABI_VERSION) == 0 && throw(ErrorException("libwebpdemux: version mismatch"))
    opts.color_mode = 1; opts.use_threads = 0                       # (MODE_RGBA: not premultiplied)
    GC.@preserve b begin
        data = WebPDataC(pointer(b), length(b))
        dec = ccall((:WebPAnimDecoderNewInternal, libwebpdemux), Ptr{Cvoid}, (Ref{WebPDataC}, Ref{WebPAnimDecoderOptionsC}, Cint),
                    data, opts, WEBP_DEMUX_ABI_VERSION)
        dec == C_NULL && throw(ImageDecodeError("corrupt webp image"))
        try
            info = WebPAnimInfoC()
            ccall((:WebPAnimDecoderGetInfo, libwebpdemux), Cint, (Ptr{Cvoid}, Ref{WebPAnimInfoC}), dec, info) == 0 &&
                throw(ImageDecodeError("corrupt webp image"))
            W = Int(info.canvas_width); H = Int(info.canvas_height)
            frames = Raster[]; durations = Int[]
            buf = Ref{Ptr{UInt8}}(C_NULL); ts = Ref{Cint}(0)
            prev = 0
            while length(frames) < limit && ccall((:WebPAnimDecoderHasMoreFrames, libwebpdemux), Cint, (Ptr{Cvoid},), dec) != 0
                ccall((:WebPAnimDecoderGetNext, libwebpdemux), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}, Ref{Cint}), dec, buf, ts) == 0 &&
                    throw(ImageDecodeError("corrupt webp image: a frame can't be decoded"))
                push!(frames, Raster(W, H, 4, copy(unsafe_wrap(Array, buf[], 4 * W * H)); format = :webp, frames = Int(info.frame_count)))
                push!(durations, Int(ts[]) - prev)
                prev = Int(ts[])
            end
            isempty(frames) && throw(ImageDecodeError("corrupt webp image: no frames"))
            return frames, durations, Int(info.loop_count), feat.has_alpha != 0, Int(info.frame_count)
        finally
            ccall((:WebPAnimDecoderDelete, libwebpdemux), Cvoid, (Ptr{Cvoid},), dec)
        end
    end
end

"A WebP's first frame (an animation's whole first canvas, with the frame count): RGBA if it has alpha, else RGB."
function decode_webp(b::Vector{UInt8})
    frames, _, _, alpha, n = webp_decode_frames(b; limit = 1)
    r = alpha ? frames[1] : convert_channels(frames[1], 3)
    r.format = :webp; r.frames = n
    r
end

"""
    decode_webp_frames(bytes) -> (frames, durations, loop)

Every frame of a WebP as a whole RGBA canvas (as libwebp's WebPAnimDecoder composes them), each frame's duration in
milliseconds, and the loop count (0 for ever).
"""
decode_webp_frames(b::Vector{UInt8}) = webp_decode_frames(b)[1:3]
