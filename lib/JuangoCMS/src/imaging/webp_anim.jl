# WebP: animations (the ANIM and ANMF chunks, RFC 9649 section 5.7), read frame by frame and written ------------------
#
# Read as libwebp's WebPAnimDecoder shows them: each frame drawn on a canvas that starts transparent, alpha-blended or
# not as the frame says, and its rectangle cleared to transparent afterwards if it's disposed of. Written as whole-canvas
# frames, each lossy (with an ALPH chunk when it has transparency) or lossless, none blended.

@inline webp_u24(b::AbstractVector{UInt8}, i::Int) = Int(b[i]) | Int(b[i+1]) << 8 | Int(b[i+2]) << 16

# libwebp's BlendPixelRowNonPremult: `src` over `dst`, non-premultiplied RGBA (an opaque pixel copied as it is)
function webp_blend_pixel!(dst::Vector{UInt8}, d::Int, src::Vector{UInt8}, s::Int)
    sa = Int(src[s+4])
    sa == 0 && return
    if sa == 255
        for k in 1:4; dst[d+k] = src[s+k]; end
        return
    end
    da = Int(dst[d+4])
    dfa = (da * (256 - sa)) >> 8
    ba = sa + dfa
    scale = (1 << 24) ÷ ba
    for k in 1:3
        dst[d+k] = UInt8(((Int(src[s+k]) * sa + Int(dst[d+k]) * dfa) * scale) >> 24)
    end
    dst[d+4] = UInt8(ba)
end

"""
    decode_webp_frames(bytes) -> (frames, durations, loop)

Every frame of an animated WebP as the whole canvas (RGBA rasters), each frame's duration in milliseconds, and the
loop count (0: forever). A still WebP is one frame.
"""
function decode_webp_frames(b::Vector{UInt8})
    chunks = webp_chunks(b)
    x = findfirst(c -> c[1] == "VP8X", chunks)
    anmf = findall(c -> c[1] == "ANMF", chunks)
    if x === nothing || isempty(anmf)
        img = decode_webp(b)
        return Raster[img], [0], 0
    end
    p = chunks[x][2]
    W = 1 + webp_u24(b, p[1] + 4); H = 1 + webp_u24(b, p[1] + 7)
    a = findfirst(c -> c[1] == "ANIM", chunks)
    loop = a === nothing || length(chunks[a][2]) < 6 ? 0 : Int(b[chunks[a][2][1]+4]) | Int(b[chunks[a][2][1]+5]) << 8
    canvas = zeros(UInt8, W * H * 4)
    frames = Raster[]; durations = Int[]
    for i in anmf
        r = chunks[i][2]
        length(r) >= 16 || throw(ImageDecodeError("WebP: a truncated animation frame"))
        fx = 2webp_u24(b, r[1]); fy = 2webp_u24(b, r[1] + 3)
        fw = 1 + webp_u24(b, r[1] + 6); fh = 1 + webp_u24(b, r[1] + 9)
        dur = webp_u24(b, r[1] + 12)
        flags = b[r[1]+15]
        blend = flags & 0x02 == 0; dispose = flags & 0x01 != 0
        sub = vcat(b"RIFF", zeros(UInt8, 4), b"WEBP", b[r[1]+16:r[end]])
        img = convert_channels(decode_webp_frame(sub, webp_chunks(sub)), 4)
        for yy in 0:(min(img.height, fh) - 1), xx in 0:(min(img.width, fw) - 1)
            (fx + xx < W && fy + yy < H) || continue
            s = (yy * img.width + xx) * 4; d = ((fy + yy) * W + fx + xx) * 4
            if blend
                webp_blend_pixel!(canvas, d, img.data, s)
            else
                for k in 1:4; canvas[d+k] = img.data[s+k]; end
            end
        end
        push!(frames, Raster(W, H, 4, copy(canvas); format = :webp))
        push!(durations, dur)
        if dispose                                     # (cleared to transparent, as WebPAnimDecoder)
            for yy in fy:min(fy + fh, H) - 1, xx in fx:min(fx + fw, W) - 1
                d = (yy * W + xx) * 4
                for k in 1:4; canvas[d+k] = 0x00; end
            end
        end
    end
    for f in frames
        f.frames = length(frames)
    end
    frames, durations, loop
end

"""
    save_as_webp_animated(frames, durations; loop = 0, quality = 80, lossless = false) -> Vector{UInt8}

An animated WebP of whole frames (the first one's size), each shown for its duration in milliseconds; `loop` is the
loop count (0: forever). Each frame is lossy with `quality` (its transparency in an ALPH chunk), or lossless.
"""
function save_as_webp_animated(frames::Vector{Raster}, durations::Vector{Int}; loop::Integer = 0, quality::Real = 80,
                               lossless::Bool = false)
    isempty(frames) && throw(ArgumentError("an animated WebP needs a frame"))
    W, H = frames[1].width, frames[1].height
    (W <= 16383 && H <= 16383) || throw(ArgumentError("animated WebP images are at most 16383×16383"))
    io = IOBuffer()
    chunk(io, tag, data) = (write(io, tag, htol(UInt32(length(data))), data); isodd(length(data)) && write(io, 0x00))
    alpha_any = false
    payloads = Vector{UInt8}[]
    for (k, f) in enumerate(frames)
        (f.width, f.height) == (W, H) || (f = resize(f, (W, H)))
        alpha = has_alpha(f) && any(i -> f.data[i] != 0xff, f.channels:f.channels:length(f.data))
        alpha_any |= alpha
        fio = IOBuffer()
        if lossless
            ll = save_as_webp_lossless(f)
            write(fio, ll[13:end])                     # (its VP8L chunk)
        else
            alpha && chunk(fio, b"ALPH", webp_alph_payload(f))
            chunk(fio, b"VP8 ", encode_vp8(convert_channels(f, 3), quality))
        end
        d = clamp(get(durations, k, 100), 0, 0xffffff)
        hdr = UInt8[0, 0, 0, 0, 0, 0, (W - 1) & 0xff, ((W - 1) >> 8) & 0xff, ((W - 1) >> 16) & 0xff,
                    (H - 1) & 0xff, ((H - 1) >> 8) & 0xff, ((H - 1) >> 16) & 0xff, d & 0xff, (d >> 8) & 0xff, (d >> 16) & 0xff,
                    0x02]                              # (not blended, not disposed of)
        push!(payloads, vcat(hdr, take!(fio)))
    end
    chunk(io, b"VP8X", vp8x_payload(W, H; alpha = alpha_any, animation = true))
    l = clamp(loop, 0, 0xffff)
    chunk(io, b"ANIM", UInt8[0, 0, 0, 0, l & 0xff, (l >> 8) & 0xff])      # (a transparent background)
    for pl in payloads
        chunk(io, b"ANMF", pl)
    end
    body = take!(io)
    vcat(b"RIFF", reinterpret(UInt8, [htol(UInt32(4 + length(body)))]), b"WEBP", body)
end
