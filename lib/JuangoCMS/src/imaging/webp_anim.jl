# WebP: animations (the ANIM and ANMF chunks, RFC 9649 section 5.7), read frame by frame and written ------------------
#
# Read as libwebp's WebPAnimDecoder shows them: each frame drawn on a canvas that starts transparent, alpha-blended or
# not as the frame says, and its rectangle cleared to transparent afterwards if it's disposed of. Written as libwebp's
# WebPAnimEncoder does in outline (#444): each frame only the rectangle that changed since the one before, either
# replacing the canvas there or, where the changed pixels are opaque, blended over it with the unchanged pixels made
# transparent, whichever comes out smaller; each lossy (with an ALPH chunk when it has transparency) or lossless.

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

# --- writing --------------------------------------------------------------------------------------------------------
#
# Pixels are handled as UInt32s over the RGBA bytes (R in the low byte, alpha in the high one).

"libwebp's QualityToMaxDiff: how far (per channel, at full opacity) a lossy frame's pixel may be from the canvas and count as unchanged."
webp_max_diff(quality::Real) = (v = sqrt(clamp(quality, 0, 100) / 100); round(Int, 31 * (1 - v) + v))

# libwebp's PixelsAreSimilar: the same alpha, and each colour channel within `maxdiff` (scaled by the alpha)
@inline function webp_similar(a::UInt32, b::UInt32, maxdiff::Int)
    a == b && return true
    al = Int(b >> 24)
    (a >> 24) == (b >> 24) || return false
    for sh in (0, 8, 16)
        abs(Int((a >> sh) & 0xff) - Int((b >> sh) & 0xff)) * al <= maxdiff * 255 || return false
    end
    true
end

"""
The rectangle `(x, y, w, h)` holding every pixel where the canvases `cur` and `prev` (W×H) differ (lossy, with
`maxdiff > 0`: aren't similar, libwebp's MinimizeChangeRectangle), its corner at even coordinates (as an ANMF chunk
stores them); `nothing` when there's none.
"""
function webp_changed_rect(prev::AbstractVector{UInt32}, cur::AbstractVector{UInt32}, W::Int, H::Int, maxdiff::Int = 0)
    x0 = W; y0 = H; x1 = -1; y1 = -1
    @inbounds for y in 0:(H - 1)
        row = y * W
        for x in 0:(W - 1)
            a = prev[row+x+1]; b = cur[row+x+1]
            if a != b && (maxdiff == 0 || !webp_similar(a, b, maxdiff))
                x < x0 && (x0 = x); x > x1 && (x1 = x)
                y < y0 && (y0 = y); y1 = y
            end
        end
    end
    x1 < 0 && return nothing
    x0 &= ~1; y0 &= ~1
    (x0, y0, x1 - x0 + 1, y1 - y0 + 1)
end

"""
A frame's rectangle as an RGBA raster over the canvas `base`, and which of its pixels show `base` through (are
carried over): as it is (`blend = false`), or for blending over `base` (`nothing` when blending can't give the frame
back: a pixel that isn't opaque differs). Blended lossless (`maxdiff == 0`), the pixels that haven't changed are made
transparent black (libwebp's IncreaseTransparency); lossy, each 8×8 block whose opaque pixels are all similar to the
canvas is made transparent in its mean colour (FlattenSimilarBlocks) and partly transparent pixels fully so
(ClearSemiTransparentPixels).
"""
function webp_subframe(base::Vector{UInt32}, cur::Vector{UInt32}, W::Int, rect, blend::Bool, maxdiff::Int)
    x0, y0, w, h = rect
    sub = Vector{UInt32}(undef, w * h)
    carried = falses(w * h)
    @inbounds for y in 0:(h - 1), x in 0:(w - 1)
        sub[y*w+x+1] = cur[(y0 + y) * W + x0 + x + 1]
    end
    if blend
        @inbounds for y in 0:(h - 1), x in 0:(w - 1)
            c = sub[y*w+x+1]; b = base[(y0 + y) * W + x0 + x + 1]
            if c >> 24 != 0xff && !(maxdiff == 0 ? c == b : webp_similar(c, b, maxdiff))
                return nothing
            end
        end
        if maxdiff == 0
            @inbounds for y in 0:(h - 1), x in 0:(w - 1)
                k = y * w + x + 1
                if sub[k] == base[(y0 + y) * W + x0 + x + 1] && sub[k] != 0x00000000
                    sub[k] = 0x00000000; carried[k] = true
                end
            end
        else
            @inbounds for by in (((y0 + 7) & ~7):8:(y0 + h - 8)), bx in (((x0 + 7) & ~7):8:(x0 + w - 8))
                r = 0; g = 0; b = 0; all_similar = true
                for y in by:(by + 7), x in bx:(bx + 7)
                    c = cur[y*W+x+1]
                    if c >> 24 == 0xff && webp_similar(c, base[y*W+x+1], maxdiff)
                        r += Int(c & 0xff); g += Int((c >> 8) & 0xff); b += Int((c >> 16) & 0xff)
                    else
                        all_similar = false
                        break
                    end
                end
                all_similar || continue
                colour = UInt32(r >> 6) | UInt32(g >> 6) << 8 | UInt32(b >> 6) << 16
                for y in by:(by + 7), x in bx:(bx + 7)
                    k = (y - y0) * w + (x - x0) + 1
                    sub[k] = colour; carried[k] = true
                end
            end
            @inbounds for k in eachindex(sub)
                a = sub[k] >> 24
                (a != 0 && a != 0xff) && (sub[k] &= 0x00ffffff; carried[k] = true)
            end
        end
    end
    Raster(w, h, 4, copy(reinterpret(UInt8, sub))), carried
end

# an ANMF chunk's payload: the frame's rectangle, duration and flags, then its image chunks
function webp_anmf_payload(rect, duration::Int, blend::Bool, dispose::Bool, data::Vector{UInt8})
    x0, y0, w, h = rect
    d = clamp(duration, 0, 0xffffff)
    hdr = UInt8[(x0 >> 1) & 0xff, (x0 >> 9) & 0xff, (x0 >> 17) & 0xff, (y0 >> 1) & 0xff, (y0 >> 9) & 0xff, (y0 >> 17) & 0xff,
                (w - 1) & 0xff, ((w - 1) >> 8) & 0xff, ((w - 1) >> 16) & 0xff, (h - 1) & 0xff, ((h - 1) >> 8) & 0xff,
                ((h - 1) >> 16) & 0xff, d & 0xff, (d >> 8) & 0xff, (d >> 16) & 0xff,
                (blend ? 0x00 : 0x02) | (dispose ? 0x01 : 0x00)]
    vcat(hdr, data)
end

mutable struct WebPAnimFrame
    rect::NTuple{4,Int}
    duration::Int
    blend::Bool
    dispose::Bool
    data::Vector{UInt8}
    key::Union{Nothing,WebPAnimFrame}        # (the frame coded as a key frame too, when it may be one)
    use_key::Bool
    WebPAnimFrame(rect, duration, blend, dispose, data) = new(rect, duration, blend, dispose, data, nothing, false)
end
# the version of the frame that's written
webp_chosen(f::WebPAnimFrame) = f.use_key ? something(f.key) : f

"""
libwebp's SanitizeEncoderOptions for the key frame distances: kmax 1, every frame a key frame; kmax 0 or less, none;
else kmin under kmax, at least kmax ÷ 2 + 1 and kmax - 30. -> (kmin, kmax)
"""
function webp_key_distances(kmin::Integer, kmax::Integer)
    kmax == 1 && return 0, 0
    kmax <= 0 && return typemax(Int) - 1, typemax(Int)
    if kmin >= kmax
        kmin = kmax - 1
    else
        lim = kmax ÷ 2 + 1
        (kmin < lim && lim < kmax) && (kmin = lim)
    end
    kmin < kmax - 30 && (kmin = kmax - 30)
    Int(kmin), Int(kmax)
end

"""
    save_as_webp_animated(frames, durations; loop = 0, quality = 80, lossless = false, alpha_quality = 100, exact = false,
                          method = 4, kmin = nothing, kmax = nothing) -> Vector{UInt8}

An animated WebP of the frames (the first one's size), each shown for its duration in milliseconds; `loop` is the loop
count (0: forever). Each frame is lossy with `quality` and `method` (vp8_encode.jl; its transparency in an ALPH chunk,
with `alpha_quality` except in a blended frame, whose alpha must be exact), or lossless. As libwebp's WebPAnimEncoder
(not mixed): each frame only the rectangle that changed on the canvas, lossy ignoring pixels within libwebp's
tolerance for the quality; a frame with no change merged into the one before (their durations added); the frame
before disposed of to the background when that leaves a smaller rectangle; blended over the canvas, with the pixels
that can show through made transparent, when that comes out smaller. Key frames (the whole canvas, not blended, so a
player can start there) as libwebp's: none until `kmin` frames after the last one, then of the frames up to `kmax`
after it the one that costs least over its changed rectangle; by default `kmin` 3 and `kmax` 5 lossy, 9 and 17
lossless; `kmax = 0` for none, 1 for every frame. Unless `exact`, fully transparent pixels' colours aren't kept. The
defaults are those of Wagtail's animated renditions, which Willow makes with Wand, so ImageMagick's WebP writer
(libwebp's WebPConfigInit, method 4, and those key frame distances, which Pillow's and gif2webp's are too); Pillow's
`save_all` has method 0, but Willow's Pillow plugin doesn't animate (#471). The canvas the frames are compared against is the one a decoder shows (lossy frames taken as exact), so
small changes can't pile up unseen.
"""
function save_as_webp_animated(frames::Vector{Raster}, durations::Vector{Int}; loop::Integer = 0, quality::Real = 80,
                               lossless::Bool = false, alpha_quality::Integer = 100, exact::Bool = false,
                               method::Integer = 4, kmin::Union{Nothing,Integer} = nothing, kmax::Union{Nothing,Integer} = nothing)
    isempty(frames) && throw(ArgumentError("an animated WebP needs a frame"))
    W, H = frames[1].width, frames[1].height
    (W <= 16383 && H <= 16383) || throw(ArgumentError("animated WebP images are at most 16383×16383"))
    kmin, kmax = webp_key_distances(something(kmin, lossless ? 9 : 3), something(kmax, lossless ? 17 : 5))
    io = IOBuffer()
    chunk(io, tag, data) = (write(io, tag, htol(UInt32(length(data))), data); isodd(length(data)) && write(io, 0x00))
    maxdiff = lossless ? 0 : webp_max_diff(quality)
    function encode(sub::Raster, blend::Bool)
        fio = IOBuffer()
        alpha = any(i -> sub.data[i] != 0xff, 4:4:length(sub.data))
        if lossless
            write(fio, save_as_webp_lossless(sub; exact)[13:end])     # (its VP8L chunk)
        else
            alpha && chunk(fio, b"ALPH", webp_alph_payload(sub; quality = blend ? 100 : alpha_quality))
            chunk(fio, b"VP8 ", encode_vp8(alpha ? sub : convert_channels(sub, 3), quality; exact, method, loop_filter = !blend))
        end
        take!(fio), alpha
    end
    out = WebPAnimFrame[]
    canvas = zeros(UInt32, W * H)                          # (what a decoder shows; it starts transparent)
    prev_orig = UInt32[]
    prev_rect = (0, 0, 0, 0)
    alpha_any = false
    since_key = 0; best_delta = typemax(Int); keyidx = 0; undecided = false
    for (k, f) in enumerate(frames)
        (f.width, f.height) == (W, H) || (f = resize(f, (W, H)))
        cur = copy(reinterpret(UInt32, convert_channels(f, 4).data))
        exact || (cur .= ifelse.(cur .>> 24 .== 0, 0x00000000, cur))
        d = get(durations, k, 100)
        if k > 1
            # (where the frame is as the one before, the canvas is taken to show it: libwebp's CopyIdenticalPixels)
            @inbounds for i in eachindex(cur)
                cur[i] == prev_orig[i] && (canvas[i] = cur[i])
            end
        end
        rect = webp_changed_rect(canvas, cur, W, H, maxdiff)
        if rect === nothing && k > 1
            if out[end].duration + d <= 0xffffff                # no change: the frame before shows for longer
                out[end].duration += d
                out[end].key === nothing || (out[end].key.duration += d)
            else                                            # (a transparent pixel blended on, for the extra time)
                push!(out, WebPAnimFrame((0, 0, 1, 1), d, true, false, save_as_webp_lossless(Raster(1, 1, 4, zeros(UInt8, 4)))[13:end]))
                alpha_any = true
                prev_rect = (0, 0, 1, 1)
                since_key += 1
                if keyidx > 0                               # (the key frame chosen so far is kept)
                    since_key = length(out) - keyidx; best_delta = typemax(Int); keyidx = 0
                end
                undecided = false
            end
            prev_orig = cur
            continue
        end
        rect = something(rect, (0, 0, 1, 1))
        base = canvas; dispose = false
        if k > 1 && !undecided                             # the frame before disposed of to the background instead?
            disposed = copy(canvas)
            px0, py0, pw, ph = prev_rect
            for y in py0:(py0 + ph - 1), x in px0:(px0 + pw - 1)
                disposed[y*W+x+1] = 0x00000000
            end
            rbg = something(webp_changed_rect(disposed, cur, W, H, maxdiff), (0, 0, 1, 1))
            if rbg[3] * rbg[4] < rect[3] * rect[4]
                rect = rbg; base = disposed; dispose = true
            end
        end
        best = UInt8[]; best_blend = false; best_carried = BitVector(); best_alpha = false
        for blend in (false, true)
            (blend && k == 1) && continue                  # (over a transparent canvas, the same thing)
            r = webp_subframe(base, cur, W, rect, blend, maxdiff)
            r === nothing && continue
            sub, carried = r
            b, alpha = encode(sub, blend)
            if isempty(best) || length(b) < length(best)
                best = b; best_blend = blend; best_carried = carried; best_alpha = alpha
            end
        end
        fr = WebPAnimFrame(rect, d, best_blend, false, best)
        # key frames (libwebp's CacheFrame): the frame coded whole as well, once far enough from the last key frame
        is_key = k == 1
        if k > 1
            since_key += 1
            if since_key > kmin
                full = Raster(W, H, 4, copy(reinterpret(UInt8, cur)))
                kb, kalpha = encode(full, false)
                fr.key = WebPAnimFrame((0, 0, W, H), d, false, false, kb)
                delta = length(kb) - length(best)
                if delta <= best_delta                     # (the best key frame of this stretch so far)
                    keyidx > 0 && (out[keyidx].use_key = false)
                    fr.use_key = true; is_key = true
                    keyidx = length(out) + 1; best_delta = delta
                    undecided = true
                    alpha_any |= kalpha
                else
                    undecided = false
                end
                if since_key >= kmax                       # (the stretch's key frame settled)
                    since_key = 0; best_delta = typemax(Int); keyidx = 0; undecided = false
                end
            else
                undecided = false
            end
        end
        dispose && (webp_chosen(out[end]).dispose = true)
        alpha_any |= best_alpha
        if is_key && k > 1                                 # (a key frame carries nothing over)
            canvas = copy(cur)
        else
            canvas = base
            x0, y0, w, h = rect
            @inbounds for y in 0:(h - 1), x in 0:(w - 1)
                (best_blend && best_carried[y*w+x+1]) && continue
                i = (y0 + y) * W + x0 + x + 1
                canvas[i] = cur[i]
            end
        end
        push!(out, fr)
        prev_rect = webp_chosen(fr).rect
        prev_orig = cur
    end
    chunk(io, b"VP8X", vp8x_payload(W, H; alpha = alpha_any, animation = true))
    l = clamp(loop, 0, 0xffff)
    chunk(io, b"ANIM", UInt8[0, 0, 0, 0, l & 0xff, (l >> 8) & 0xff])      # (a transparent background)
    for f in out
        fr = webp_chosen(f)
        chunk(io, b"ANMF", webp_anmf_payload(fr.rect, fr.duration, fr.blend, fr.dispose, fr.data))
    end
    body = take!(io)
    vcat(b"RIFF", reinterpret(UInt8, [htol(UInt32(4 + length(body)))]), b"WEBP", body)
end
