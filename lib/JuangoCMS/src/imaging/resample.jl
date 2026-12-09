# Resizing with a Lanczos-3 filter, as Pillow's LANCZOS (alpha is premultiplied while resampling) ------

@inline function sinc(x::Float64)
    x == 0.0 && return 1.0
    px = pi * x
    return sin(px) / px
end
@inline lanczos3(x::Float64) = -3.0 < x < 3.0 ? sinc(x) * sinc(x / 3.0) : 0.0

# For each output position, the first input index (0-based), and the normalised weights.
function resample_coefficients(insize::Int, outsize::Int)
    scale = insize / outsize
    filterscale = max(scale, 1.0)
    support = 3.0 * filterscale
    starts = Vector{Int}(undef, outsize)
    weights = Vector{Vector{Float64}}(undef, outsize)
    for i in 0:(outsize - 1)
        center = (i + 0.5) * scale
        xmin = max(floor(Int, center - support + 0.5), 0)
        xmax = min(floor(Int, center + support + 0.5), insize)
        ws = Float64[lanczos3((x - center + 0.5) / filterscale) for x in xmin:(xmax - 1)]
        s = sum(ws)
        s != 0.0 && (ws ./= s)
        starts[i+1] = xmin
        weights[i+1] = ws
    end
    starts, weights
end

"""
    resize(img, (width, height)) -> Raster

Resample to the size with a Lanczos filter.
"""
function resize(r::Raster, size)
    W, H = Int(size[1]), Int(size[2])
    (W >= 1 && H >= 1) || throw(ArgumentError("image width and height must both be 1 or greater"))
    (W, H) == (r.width, r.height) && return r
    c = r.channels
    alpha = iseven(c)
    n = r.width * r.height
    src = Vector{Float32}(undef, n * c)
    @inbounds for i in 0:(n - 1)
        o = i * c
        if alpha
            a = Float32(r.data[o+c]) / 255f0
            for k in 1:(c - 1)
                src[o+k] = Float32(r.data[o+k]) * a
            end
            src[o+c] = Float32(r.data[o+c])
        else
            for k in 1:c
                src[o+k] = Float32(r.data[o+k])
            end
        end
    end
    # Horizontal pass: r.height × W
    hs, hw = resample_coefficients(r.width, W)
    tmp = zeros(Float32, r.height * W * c)
    @inbounds for y in 0:(r.height - 1), x in 0:(W - 1)
        ws = hw[x+1]; x0 = hs[x+1]
        o = (y * W + x) * c
        for (j, wt) in enumerate(ws)
            so = (y * r.width + x0 + j - 1) * c
            wf = Float32(wt)
            for k in 1:c
                tmp[o+k] += src[so+k] * wf
            end
        end
    end
    # Vertical pass: H × W
    vs, vw = resample_coefficients(r.height, H)
    out = Vector{UInt8}(undef, W * H * c)
    acc = zeros(Float32, c)
    @inbounds for y in 0:(H - 1), x in 0:(W - 1)
        ws = vw[y+1]; y0 = vs[y+1]
        fill!(acc, 0f0)
        for (j, wt) in enumerate(ws)
            so = ((y0 + j - 1) * W + x) * c
            wf = Float32(wt)
            for k in 1:c
                acc[k] += tmp[so+k] * wf
            end
        end
        o = (y * W + x) * c
        if alpha
            a = clamp(acc[c], 0f0, 255f0)
            out[o+c] = round(UInt8, a)
            for k in 1:(c - 1)
                v = a > 0f0 ? acc[k] * 255f0 / a : 0f0
                out[o+k] = round(UInt8, clamp(v, 0f0, 255f0))
            end
        else
            for k in 1:c
                out[o+k] = round(UInt8, clamp(acc[k], 0f0, 255f0))
            end
        end
    end
    Raster(W, H, c, out, r.format, r.frames, r.orientation)
end
