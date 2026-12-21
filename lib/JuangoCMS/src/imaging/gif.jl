# GIF, through giflib (Giflib_jll), in memory ---------------------------------------------------------------------
#
# giflib reads and writes the container and the LZW-coded pixels; the frames are composed here (each drawn over the
# last as its disposal says), and an image with more than 256 colours gets a median-cut palette here.

# giflib's structs, as far as Juango reads them (gif_lib.h, giflib 5 and 6)
struct GifImageDescC
    Left::Cint
    Top::Cint
    Width::Cint
    Height::Cint
    Interlace::Bool
    ColorMap::Ptr{Cvoid}
end
struct GifSavedImageC
    ImageDesc::GifImageDescC
    RasterBits::Ptr{UInt8}
    ExtensionBlockCount::Cint
    ExtensionBlocks::Ptr{Cvoid}
end
struct GifColorMapC
    ColorCount::Cint
    BitsPerPixel::Cint
    SortFlag::Bool
    Colors::Ptr{UInt8}
end
struct GifExtensionBlockC
    ByteCount::Cint
    Bytes::Ptr{UInt8}
    Function::Cint
end
struct GifFileC
    SWidth::Cint
    SHeight::Cint
    SColorResolution::Cint
    SBackGroundColor::Cint
    AspectByte::UInt8
    SColorMap::Ptr{Cvoid}
    ImageCount::Cint
    Image::GifImageDescC
    SavedImages::Ptr{GifSavedImageC}
    ExtensionBlockCount::Cint
    ExtensionBlocks::Ptr{GifExtensionBlockC}
    Error::Cint
    UserData::Ptr{Cvoid}
    Private::Ptr{Cvoid}
end
struct GifGCBC
    DisposalMode::Cint
    UserInputFlag::Bool
    DelayTime::Cint
    TransparentColor::Cint
end

gif_user(gif::Ptr{Cvoid}) = unsafe_pointer_to_objref(unsafe_load(Ptr{Ptr{Cvoid}}(gif + fieldoffset(GifFileC, 13))))
gif_errstr(code::Integer) = (p = ccall((:GifErrorString, libgif), Cstring, (Cint,), code); p == C_NULL ? "error $code" : unsafe_string(p))

"Where giflib reads a GIF from."
mutable struct GifSource
    data::Vector{UInt8}
    pos::Int
end
function gif_read(gif::Ptr{Cvoid}, buf::Ptr{UInt8}, n::Cint)::Cint
    s = gif_user(gif)::GifSource
    k = clamp(length(s.data) - s.pos, 0, Int(n))
    k > 0 && GC.@preserve s unsafe_copyto!(buf, pointer(s.data, s.pos + 1), k)
    s.pos += k
    Cint(k)
end
function gif_write(gif::Ptr{Cvoid}, buf::Ptr{UInt8}, n::Cint)::Cint
    io = gif_user(gif)::IOBuffer
    unsafe_write(io, buf, n)
    n
end

"One image of a GIF, as stored: its rectangle, colour table, palette indices and graphic control."
struct GifImage
    left::Int
    top::Int
    width::Int
    height::Int
    table::Vector{UInt8}
    indices::Vector{UInt8}
    transparent::Int
    disposal::Int
    delay::Int
end

gif_colours(map::Ptr{Cvoid}) =
    map == C_NULL ? UInt8[] : (m = unsafe_load(Ptr{GifColorMapC}(map)); copy(unsafe_wrap(Array, m.Colors, 3 * Int(m.ColorCount))))

# Every image of a GIF through giflib's DGifSlurp: (width, height, background index, global colour table, images,
# NETSCAPE2.0 loop count or nothing).
function gif_slurp(b::Vector{UInt8})
    src = GifSource(b, 0)
    err = Ref{Cint}(0)
    GC.@preserve src begin
        gif = ccall((:DGifOpen, libgif), Ptr{Cvoid}, (Any, Ptr{Cvoid}, Ref{Cint}), src,
                    @cfunction(gif_read, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Cint)), err)
        gif == C_NULL && throw(ImageDecodeError("corrupt gif image: " * gif_errstr(err[])))
        try
            if ccall((:DGifSlurp, libgif), Cint, (Ptr{Cvoid},), gif) != 1
                throw(ImageDecodeError("corrupt gif image: " * gif_errstr(unsafe_load(Ptr{GifFileC}(gif)).Error)))
            end
            f = unsafe_load(Ptr{GifFileC}(gif))
            gct = gif_colours(f.SColorMap)
            images = GifImage[]
            loop = nothing
            gcb = Ref(GifGCBC(0, false, 0, -1))
            function find_loop(blocks::Ptr{GifExtensionBlockC}, n::Integer)
                for i in 1:(n - 1)
                    e = unsafe_load(blocks, i)
                    e.Function == 0xff && e.ByteCount == 11 || continue
                    String(unsafe_wrap(Array, e.Bytes, 11)) in ("NETSCAPE2.0", "ANIMEXTS1.0") || continue
                    d = unsafe_load(blocks, i + 1)
                    d.Function == 0x00 && d.ByteCount >= 3 || continue
                    data = unsafe_wrap(Array, d.Bytes, 3)
                    data[1] == 0x01 && return Int(data[2]) | Int(data[3]) << 8
                end
                nothing
            end
            f.ExtensionBlocks == C_NULL || (loop = find_loop(f.ExtensionBlocks, f.ExtensionBlockCount))
            for k in 0:(f.ImageCount - 1)
                si = unsafe_load(f.SavedImages, k + 1)
                d = si.ImageDesc
                loop === nothing && si.ExtensionBlocks != C_NULL &&
                    (loop = find_loop(Ptr{GifExtensionBlockC}(si.ExtensionBlocks), si.ExtensionBlockCount))
                gcb[] = GifGCBC(0, false, 0, -1)
                ccall((:DGifSavedExtensionToGCB, libgif), Cint, (Ptr{Cvoid}, Cint, Ref{GifGCBC}), gif, k, gcb)
                table = d.ColorMap == C_NULL ? gct : gif_colours(d.ColorMap)
                n = Int(d.Width) * Int(d.Height)
                (n > 0 && si.RasterBits != C_NULL) || continue
                push!(images, GifImage(d.Left, d.Top, d.Width, d.Height, table, copy(unsafe_wrap(Array, si.RasterBits, n)),
                                       gcb[].TransparentColor, gcb[].DisposalMode, gcb[].DelayTime))
            end
            isempty(images) && throw(ImageDecodeError("GIF has no image"))
            return Int(f.SWidth), Int(f.SHeight), Int(f.SBackGroundColor), gct, images, loop
        finally
            ccall((:DGifCloseFile, libgif), Cint, (Ptr{Cvoid}, Ref{Cint}), gif, err)
        end
    end
end

function decode_gif(b::Vector{UInt8})
    W, H, bgindex, _, images, _ = gif_slurp(b)
    im = images[1]
    transparent = im.transparent
    table = im.table
    any_transparent = transparent >= 0
    ntab = length(table) ÷ 3
    c = any_transparent ? 4 : 3
    canvas = zeros(UInt8, W * H * c)
    if !any_transparent && 0 <= bgindex < ntab
        for i in 0:(W * H - 1)
            canvas[3i+1] = table[3bgindex+1]; canvas[3i+2] = table[3bgindex+2]; canvas[3i+3] = table[3bgindex+3]
        end
    end
    idx = im.indices
    for y in 0:(im.height - 1), x in 0:(im.width - 1)
        cx = im.left + x; cy = im.top + y
        (cx < W && cy < H) || continue
        v = Int(idx[y*im.width+x+1])
        o = (cy * W + cx) * c
        if v == transparent
            continue
        elseif v < ntab
            canvas[o+1] = table[3v+1]; canvas[o+2] = table[3v+2]; canvas[o+3] = table[3v+3]
        end
        c == 4 && (canvas[o+4] = 0xff)
    end
    Raster(W, H, c, canvas; format = :gif, frames = length(images))
end

# Median cut: up to `n` colours for the histogram (packed RGB => count); returns the palette and a
# colour => index map.
function median_cut(hist::Dict{UInt32,Int}, n::Int)
    colours = collect(keys(hist))
    boxes = [colours]
    while length(boxes) < n
        # split the box with the most pixels along its widest channel
        bi = 0; bestscore = -1
        for (i, bx) in enumerate(boxes)
            length(bx) < 2 && continue
            score = sum(hist[c] for c in bx)
            score > bestscore && (bestscore = score; bi = i)
        end
        bi == 0 && break
        bx = boxes[bi]
        ranges = map((16, 8, 0)) do s
            vs = [Int((c >> s) & 0xff) for c in bx]
            maximum(vs) - minimum(vs)
        end
        sh = (16, 8, 0)[argmax(collect(ranges))]
        sort!(bx; by = c -> (c >> sh) & 0xff)
        total = sum(hist[c] for c in bx)
        acc = 0; cut = 1
        for (i, c) in enumerate(bx)
            acc += hist[c]
            if acc * 2 >= total
                cut = i; break
            end
        end
        cut = clamp(cut, 1, length(bx) - 1)
        boxes[bi] = bx[1:cut]
        push!(boxes, bx[(cut + 1):end])
    end
    palette = UInt32[]
    lookup = Dict{UInt32,Int}()
    for bx in boxes
        tot = 0; rs = 0; gs = 0; bs = 0
        for c in bx
            k = hist[c]; tot += k
            rs += k * Int((c >> 16) & 0xff); gs += k * Int((c >> 8) & 0xff); bs += k * Int(c & 0xff)
        end
        avg = (UInt32(div(rs + tot ÷ 2, tot)) << 16) | (UInt32(div(gs + tot ÷ 2, tot)) << 8) | UInt32(div(bs + tot ÷ 2, tot))
        push!(palette, avg)
        for c in bx
            lookup[c] = length(palette) - 1
        end
    end
    palette, lookup
end

# A GIF written through giflib: `put(gif)` writes the images after the logical screen descriptor.
function gif_encode(put, W::Int, H::Int, palette::Union{Nothing,Vector{UInt32}}, bitsz::Int)
    io = IOBuffer()
    err = Ref{Cint}(0)
    GC.@preserve io begin
        gif = ccall((:EGifOpen, libgif), Ptr{Cvoid}, (Any, Ptr{Cvoid}, Ref{Cint}), io,
                    @cfunction(gif_write, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Cint)), err)
        gif == C_NULL && throw(ErrorException("giflib: " * gif_errstr(err[])))
        ok = false
        try
            ccall((:EGifSetGifVersion, libgif), Cvoid, (Ptr{Cvoid}, Bool), gif, true)
            gif_check(gif, gif_with_map(palette, bitsz) do map
                ccall((:EGifPutScreenDesc, libgif), Cint, (Ptr{Cvoid}, Cint, Cint, Cint, Cint, Ptr{Cvoid}), gif, W, H, bitsz, 0, map)
            end)
            put(gif)
            ok = true
        finally
            rc = ccall((:EGifCloseFile, libgif), Cint, (Ptr{Cvoid}, Ref{Cint}), gif, err)
            ok && rc != 1 && throw(ErrorException("giflib: " * gif_errstr(err[])))
        end
    end
    take!(io)
end
gif_check(gif::Ptr{Cvoid}, rc::Integer) =
    rc == 1 || throw(ErrorException("giflib: " * gif_errstr(unsafe_load(Ptr{GifFileC}(gif)).Error)))

# A giflib colour map of 2^bitsz entries for `f` (none for `nothing`), freed afterwards.
function gif_with_map(f, palette::Union{Nothing,Vector{UInt32}}, bitsz::Int)
    palette === nothing && return f(C_NULL)
    n = 1 << bitsz
    cols = zeros(UInt8, 3n)
    for (i, c) in enumerate(palette)
        i <= n || break
        cols[3i-2] = UInt8((c >> 16) & 0xff); cols[3i-1] = UInt8((c >> 8) & 0xff); cols[3i] = UInt8(c & 0xff)
    end
    map = GC.@preserve cols ccall((:GifMakeMapObject, libgif), Ptr{Cvoid}, (Cint, Ptr{UInt8}), n, cols)
    map == C_NULL && throw(OutOfMemoryError())
    try
        f(map)
    finally
        ccall((:GifFreeMapObject, libgif), Cvoid, (Ptr{Cvoid},), map)
    end
end

function gif_put_image(gif::Ptr{Cvoid}, w::Int, h::Int, idx::Vector{UInt8}, palette::Union{Nothing,Vector{UInt32}}, bitsz::Int)
    gif_check(gif, gif_with_map(palette, bitsz) do map
        ccall((:EGifPutImageDesc, libgif), Cint, (Ptr{Cvoid}, Cint, Cint, Cint, Cint, Bool, Ptr{Cvoid}), gif, 0, 0, w, h, false, map)
    end)
    gif_check(gif, ccall((:EGifPutLine, libgif), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Cint), gif, idx, length(idx)))
end
gif_put_gcb(gif::Ptr{Cvoid}, flags::UInt8, delay::Int, tindex::Int) =
    gif_check(gif, ccall((:EGifPutExtension, libgif), Cint, (Ptr{Cvoid}, Cint, Cint, Ptr{UInt8}), gif, 0xf9, 4,
                         UInt8[flags, UInt8(delay & 0xff), UInt8(delay >> 8), UInt8(max(tindex, 0))]))

"""
    save_as_gif(img) -> Vector{UInt8}

Encode as a single-frame GIF, with an adaptive (median cut) palette when the image has more than
256 colours; pixels less than half opaque become transparent.
"""
function save_as_gif(r::Raster)
    palette, idx, tindex, bitsz = gif_indexed(r)
    gif_encode(r.width, r.height, palette, bitsz) do gif
        tindex >= 0 && gif_put_gcb(gif, 0x01, 0, tindex)
        gif_put_image(gif, r.width, r.height, idx, nothing, bitsz)
    end
end

"""
    save_as_gif_animated(frames, delays; loop = 0) -> Vector{UInt8}

An animated GIF of whole frames (each with its own palette and its delay in hundredths of a second); `loop` is the
NETSCAPE2.0 repeat count, 0 for ever, `nothing` for no loop extension.
"""
function save_as_gif_animated(frames::Vector{Raster}, delays::Vector{Int}; loop = 0)
    isempty(frames) && throw(ArgumentError("an animated GIF needs a frame"))
    W, H = frames[1].width, frames[1].height
    gif_encode(W, H, nothing, 1) do gif
        if loop !== nothing
            gif_check(gif, ccall((:EGifPutExtensionLeader, libgif), Cint, (Ptr{Cvoid}, Cint), gif, 0xff))
            gif_check(gif, ccall((:EGifPutExtensionBlock, libgif), Cint, (Ptr{Cvoid}, Cint, Ptr{UInt8}), gif, 11, b"NETSCAPE2.0"))
            gif_check(gif, ccall((:EGifPutExtensionBlock, libgif), Cint, (Ptr{Cvoid}, Cint, Ptr{UInt8}), gif, 3,
                                 UInt8[0x01, UInt8(loop & 0xff), UInt8((loop >> 8) & 0xff)]))
            gif_check(gif, ccall((:EGifPutExtensionTrailer, libgif), Cint, (Ptr{Cvoid},), gif))
        end
        for (k, f) in enumerate(frames)
            palette, idx, tindex, bitsz = gif_indexed(f)
            d = clamp(k <= length(delays) ? delays[k] : 10, 0, 65535)
            # (each frame replaces the last: disposal 2, back to the transparent background)
            gif_put_gcb(gif, UInt8(0x08 | (tindex >= 0 ? 0x01 : 0x00)), d, tindex)
            gif_put_image(gif, f.width, f.height, idx, palette, bitsz)
        end
    end
end

"An image as GIF palette indices: (palette of packed RGB, indices, the transparent index or -1, bits a colour)."
function gif_indexed(r::Raster)
    rgba = convert_channels(r, 4)
    n = r.width * r.height
    d = rgba.data
    alpha = has_alpha(r)
    hist = Dict{UInt32,Int}()
    anytrans = false
    for i in 0:(n - 1)
        if alpha && d[4i+4] < 0x80
            anytrans = true
            continue
        end
        c = (UInt32(d[4i+1]) << 16) | (UInt32(d[4i+2]) << 8) | d[4i+3]
        hist[c] = get(hist, c, 0) + 1
    end
    maxcol = anytrans ? 255 : 256
    if length(hist) <= maxcol
        palette = sort!(collect(keys(hist)))
        lookup = Dict(c => i - 1 for (i, c) in enumerate(palette))
    else
        palette, lookup = median_cut(hist, maxcol)
    end
    tindex = anytrans ? length(palette) : -1
    anytrans && push!(palette, 0x000000)
    isempty(palette) && push!(palette, 0x000000)
    bitsz = max(1, ceil(Int, log2(max(length(palette), 2))))
    idx = Vector{UInt8}(undef, n)
    for i in 0:(n - 1)
        if alpha && d[4i+4] < 0x80
            idx[i+1] = UInt8(tindex)
        else
            c = (UInt32(d[4i+1]) << 16) | (UInt32(d[4i+2]) << 8) | d[4i+3]
            idx[i+1] = UInt8(lookup[c])
        end
    end
    palette, idx, tindex, bitsz
end

"""
    decode_gif_frames(bytes) -> (frames, delays, loop)

Every frame of a GIF as a whole RGBA picture (each drawn over the last as its disposal says), each frame's delay in
hundredths of a second, and the NETSCAPE2.0 loop count (`nothing` without one).
"""
function decode_gif_frames(b::Vector{UInt8})
    W, H, _, _, images, loop = gif_slurp(b)
    canvas = zeros(UInt8, W * H * 4)                # (the background: transparent, as browsers show it)
    frames = Raster[]; delays = Int[]
    for im in images
        saved = im.disposal == 3 ? copy(canvas) : nothing
        table = im.table
        ntab = length(table) ÷ 3
        idx = im.indices
        for y in 0:(im.height - 1), x in 0:(im.width - 1)
            cx = im.left + x; cy = im.top + y
            (cx < W && cy < H) || continue
            v = Int(idx[y*im.width+x+1])
            (v == im.transparent || v >= ntab) && continue
            o = (cy * W + cx) * 4
            canvas[o+1] = table[3v+1]; canvas[o+2] = table[3v+2]; canvas[o+3] = table[3v+3]; canvas[o+4] = 0xff
        end
        push!(frames, Raster(W, H, 4, copy(canvas); format = :gif))
        push!(delays, im.delay)
        if im.disposal == 2                         # back to the background in the frame's rectangle
            for y in im.top:min(im.top + im.height - 1, H - 1), x in im.left:min(im.left + im.width - 1, W - 1)
                o = (y * W + x) * 4
                canvas[o+1] = canvas[o+2] = canvas[o+3] = canvas[o+4] = 0x00
            end
        elseif im.disposal == 3 && saved !== nothing
            canvas = saved
        end
    end
    for f in frames
        f.frames = length(frames)
    end
    frames, delays, loop
end
