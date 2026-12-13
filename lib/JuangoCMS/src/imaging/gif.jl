# GIF -------------------------------------------------------------------------------------------------

# Read the data sub-blocks from `pos`, returning the concatenated bytes and the position after them.
function gif_subblocks(b::Vector{UInt8}, pos::Int; collect::Bool = true)
    io = collect ? IOBuffer() : nothing
    while true
        pos <= length(b) || throw(ImageDecodeError("GIF data is truncated"))
        n = Int(b[pos])
        pos += 1
        n == 0 && break
        pos + n - 1 <= length(b) || throw(ImageDecodeError("GIF data is truncated"))
        collect && write(io, view(b, pos:(pos + n - 1)))
        pos += n
    end
    return (collect ? take!(io) : UInt8[]), pos
end

function lzw_decode(data::Vector{UInt8}, mincode::Int, npix::Int)
    (1 <= mincode <= 11) || throw(ImageDecodeError("GIF LZW code size $mincode is invalid"))
    clear = 1 << mincode
    eoi = clear + 1
    prefix = zeros(Int, 4096)
    suffix = zeros(UInt8, 4096)
    firstb = zeros(UInt8, 4096)
    for i in 0:(clear - 1)
        suffix[i+1] = UInt8(i & 0xff); firstb[i+1] = UInt8(i & 0xff)
    end
    out = zeros(UInt8, npix)
    stack = Vector{UInt8}(undef, 4097)
    codesize = mincode + 1
    next = clear + 2
    prev = -1
    bitbuf = 0; nbits = 0; pos = 1; op = 0
    @inbounds while op < npix
        while nbits < codesize
            pos > length(data) && return out
            bitbuf |= Int(data[pos]) << nbits
            nbits += 8; pos += 1
        end
        code = bitbuf & ((1 << codesize) - 1)
        bitbuf >>= codesize; nbits -= codesize
        if code == clear
            codesize = mincode + 1; next = clear + 2; prev = -1
            continue
        end
        code == eoi && break
        if prev == -1
            code < clear || throw(ImageDecodeError("GIF LZW stream is corrupt"))
            op += 1; out[op] = UInt8(code)
            prev = code
            continue
        end
        incode = code
        sp = 0
        if code >= next
            code > next && throw(ImageDecodeError("GIF LZW stream is corrupt"))
            sp += 1; stack[sp] = firstb[prev+1]
            code = prev
        end
        while code >= clear
            sp += 1; stack[sp] = suffix[code+1]
            code = prefix[code+1]
        end
        sp += 1; stack[sp] = suffix[code+1]
        fb = suffix[code+1]
        if next < 4096
            prefix[next+1] = prev
            suffix[next+1] = fb
            firstb[next+1] = firstb[prev+1]
            next += 1
            if next == (1 << codesize) && codesize < 12
                codesize += 1
            end
        end
        while sp > 0 && op < npix
            op += 1; out[op] = stack[sp]; sp -= 1
        end
        prev = incode
    end
    return out
end

function decode_gif(b::Vector{UInt8})
    length(b) >= 13 || throw(ImageDecodeError("GIF is truncated"))
    W = Int(le16(b, 7)); H = Int(le16(b, 9))
    packed = b[11]
    bgindex = Int(b[12])
    pos = 14
    gct = UInt8[]
    if packed & 0x80 != 0
        n = 3 * (2 << (packed & 0x07))
        gct = b[pos:(pos + n - 1)]
        pos += n
    end
    frames = 0
    canvas = nothing
    transparent = -1
    any_transparent = false
    while pos <= length(b)
        tag = b[pos]
        pos += 1
        if tag == 0x3b
            break
        elseif tag == 0x21
            label = b[pos]
            pos += 1
            if label == 0xf9 && frames == 0
                data, pos = gif_subblocks(b, pos)
                if length(data) >= 4 && (data[1] & 0x01) != 0
                    transparent = Int(data[4])
                else
                    transparent = -1
                end
            else
                _, pos = gif_subblocks(b, pos; collect = false)
            end
        elseif tag == 0x2c
            frames += 1
            left = Int(le16(b, pos)); top = Int(le16(b, pos + 2))
            iw = Int(le16(b, pos + 4)); ih = Int(le16(b, pos + 6))
            ip = b[pos+8]
            pos += 9
            table = gct
            if ip & 0x80 != 0
                n = 3 * (2 << (ip & 0x07))
                table = b[pos:(pos + n - 1)]
                pos += n
            end
            mincode = Int(b[pos])
            pos += 1
            if frames == 1
                data, pos = gif_subblocks(b, pos)
                idx = lzw_decode(data, mincode, iw * ih)
                if ip & 0x40 != 0                   # interlaced: rows in passes 0/8, 4/8, 2/4, 1/2
                    rows = Int[]
                    for (s, step) in ((0, 8), (4, 8), (2, 4), (1, 2))
                        append!(rows, s:step:(ih - 1))
                    end
                    de = similar(idx)
                    for (i, rr) in enumerate(rows)
                        copyto!(de, rr * iw + 1, idx, (i - 1) * iw + 1, iw)
                    end
                    idx = de
                end
                any_transparent = transparent >= 0
                ntab = length(table) ÷ 3
                c = any_transparent ? 4 : 3
                canvas = zeros(UInt8, W * H * c)
                if !any_transparent && 0 <= bgindex < ntab
                    for i in 0:(W * H - 1)
                        canvas[3i+1] = table[3bgindex+1]; canvas[3i+2] = table[3bgindex+2]; canvas[3i+3] = table[3bgindex+3]
                    end
                end
                @inbounds for y in 0:(ih - 1), x in 0:(iw - 1)
                    cx = left + x; cy = top + y
                    (cx < W && cy < H) || continue
                    v = Int(idx[y*iw+x+1])
                    o = (cy * W + cx) * c
                    if v == transparent
                        continue
                    elseif v < ntab
                        canvas[o+1] = table[3v+1]; canvas[o+2] = table[3v+2]; canvas[o+3] = table[3v+3]
                    end
                    c == 4 && (canvas[o+4] = 0xff)
                end
            else
                _, pos = gif_subblocks(b, pos; collect = false)
            end
        else
            break                                   # trailing garbage
        end
    end
    canvas === nothing && throw(ImageDecodeError("GIF has no image"))
    Raster(W, H, any_transparent ? 4 : 3, canvas; format = :gif, frames = frames)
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

function lzw_encode(idx::Vector{UInt8}, mincode::Int)
    clear = 1 << mincode
    eoi = clear + 1
    out = UInt8[]
    bitbuf = 0; nbits = 0
    codesize = mincode + 1
    emit(code) = begin
        bitbuf |= code << nbits
        nbits += codesize
        while nbits >= 8
            push!(out, UInt8(bitbuf & 0xff)); bitbuf >>= 8; nbits -= 8
        end
    end
    dict = Dict{Int,Int}()
    next = clear + 2
    emit(clear)
    isempty(idx) && (emit(eoi); nbits > 0 && push!(out, UInt8(bitbuf & 0xff)); return out)
    cur = Int(idx[1])
    @inbounds for i in 2:length(idx)
        k = Int(idx[i])
        key = (cur << 8) | k
        nxt = get(dict, key, -1)
        if nxt >= 0
            cur = nxt
        else
            emit(cur)
            if next < 4096
                dict[key] = next
                next += 1
                next > (1 << codesize) && codesize < 12 && (codesize += 1)
            else
                emit(clear)
                empty!(dict); next = clear + 2; codesize = mincode + 1
            end
            cur = k
        end
    end
    emit(cur)
    emit(eoi)
    nbits > 0 && push!(out, UInt8(bitbuf & 0xff))
    out
end

"""
    save_as_gif(img) -> Vector{UInt8}

Encode as a single-frame GIF, with an adaptive (median cut) palette when the image has more than
256 colours; pixels less than half opaque become transparent.
"""
function save_as_gif(r::Raster)
    palette, idx, tindex, bitsz = gif_indexed(r)
    tabsize = 1 << bitsz
    io = IOBuffer()
    write(io, b"GIF89a", htol(UInt16(r.width)), htol(UInt16(r.height)))
    write(io, UInt8(0x80 | ((bitsz - 1) << 4) | (bitsz - 1)), 0x00, 0x00)
    for i in 1:tabsize
        c = i <= length(palette) ? palette[i] : 0x000000
        write(io, UInt8((c >> 16) & 0xff), UInt8((c >> 8) & 0xff), UInt8(c & 0xff))
    end
    if tindex >= 0
        write(io, 0x21, 0xf9, 0x04, 0x01, 0x00, 0x00, UInt8(tindex), 0x00)
    end
    write(io, 0x2c, htol(UInt16(0)), htol(UInt16(0)), htol(UInt16(r.width)), htol(UInt16(r.height)), 0x00)
    gif_write_pixels!(io, idx, bitsz)
    write(io, 0x3b)
    take!(io)
end

function gif_write_pixels!(io::IO, idx::Vector{UInt8}, bitsz::Int)
    mincode = max(2, bitsz)
    write(io, UInt8(mincode))
    data = lzw_encode(idx, mincode)
    for s in 1:255:length(data)
        e = min(s + 254, length(data))
        write(io, UInt8(e - s + 1), view(data, s:e))
    end
    write(io, 0x00)
end

"""
    save_as_gif_animated(frames, delays; loop = 0) -> Vector{UInt8}

An animated GIF of whole frames (each with its own palette and its delay in hundredths of a second); `loop` is the
NETSCAPE2.0 repeat count, 0 for ever, `nothing` for no loop extension.
"""
function save_as_gif_animated(frames::Vector{Raster}, delays::Vector{Int}; loop = 0)
    isempty(frames) && throw(ArgumentError("an animated GIF needs a frame"))
    W, H = frames[1].width, frames[1].height
    io = IOBuffer()
    write(io, b"GIF89a", htol(UInt16(W)), htol(UInt16(H)), 0x00, 0x00, 0x00)        # (no global palette)
    loop === nothing || write(io, 0x21, 0xff, 0x0b, b"NETSCAPE2.0", 0x03, 0x01, htol(UInt16(loop)), 0x00)
    for (k, f) in enumerate(frames)
        palette, idx, tindex, bitsz = gif_indexed(f)
        d = k <= length(delays) ? delays[k] : 10
        # (each frame replaces the last: disposal 2, back to the transparent background)
        write(io, 0x21, 0xf9, 0x04, UInt8(0x08 | (tindex >= 0 ? 0x01 : 0x00)), htol(UInt16(clamp(d, 0, 65535))),
              UInt8(max(tindex, 0)), 0x00)
        write(io, 0x2c, htol(UInt16(0)), htol(UInt16(0)), htol(UInt16(f.width)), htol(UInt16(f.height)),
              UInt8(0x80 | (bitsz - 1)))
        for i in 1:(1 << bitsz)
            c = i <= length(palette) ? palette[i] : 0x000000
            write(io, UInt8((c >> 16) & 0xff), UInt8((c >> 8) & 0xff), UInt8(c & 0xff))
        end
        gif_write_pixels!(io, idx, bitsz)
    end
    write(io, 0x3b)
    take!(io)
end

"An image as GIF palette indices: (palette of packed RGB, indices, the transparent index or -1, bits a colour)."
function gif_indexed(r::Raster)
    rgba = convert_channels(r, 4)
    n = r.width * r.height
    d = rgba.data
    alpha = has_alpha(r)
    hist = Dict{UInt32,Int}()
    anytrans = false
    @inbounds for i in 0:(n - 1)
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
    @inbounds for i in 0:(n - 1)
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
    length(b) >= 13 || throw(ImageDecodeError("GIF is truncated"))
    W = Int(le16(b, 7)); H = Int(le16(b, 9))
    packed = b[11]
    pos = 14
    gct = UInt8[]
    if packed & 0x80 != 0
        n = 3 * (2 << (packed & 0x07))
        gct = b[pos:(pos + n - 1)]
        pos += n
    end
    canvas = zeros(UInt8, W * H * 4)                # (the background: transparent, as browsers show it)
    frames = Raster[]; delays = Int[]
    loop = nothing
    transparent = -1; disposal = 0; delay = 0
    while pos <= length(b)
        tag = b[pos]
        pos += 1
        if tag == 0x3b
            break
        elseif tag == 0x21
            label = b[pos]
            pos += 1
            data, pos = gif_subblocks(b, pos)
            if label == 0xf9 && length(data) >= 4
                disposal = (data[1] >> 2) & 0x07
                delay = Int(data[2]) | Int(data[3]) << 8
                transparent = data[1] & 0x01 != 0 ? Int(data[4]) : -1
            elseif label == 0xff && length(data) >= 14 && String(data[1:11]) in ("NETSCAPE2.0", "ANIMEXTS1.0") && data[12] == 0x01
                loop = Int(data[13]) | Int(data[14]) << 8
            end
        elseif tag == 0x2c
            left = Int(le16(b, pos)); top = Int(le16(b, pos + 2))
            iw = Int(le16(b, pos + 4)); ih = Int(le16(b, pos + 6))
            ip = b[pos+8]
            pos += 9
            table = gct
            if ip & 0x80 != 0
                n = 3 * (2 << (ip & 0x07))
                table = b[pos:(pos + n - 1)]
                pos += n
            end
            mincode = Int(b[pos])
            pos += 1
            data, pos = gif_subblocks(b, pos)
            idx = lzw_decode(data, mincode, iw * ih)
            if ip & 0x40 != 0
                rows = Int[]
                for (s, step) in ((0, 8), (4, 8), (2, 4), (1, 2))
                    append!(rows, s:step:(ih - 1))
                end
                de = similar(idx)
                for (i, rr) in enumerate(rows)
                    copyto!(de, rr * iw + 1, idx, (i - 1) * iw + 1, iw)
                end
                idx = de
            end
            saved = disposal == 3 ? copy(canvas) : nothing
            ntab = length(table) ÷ 3
            @inbounds for y in 0:(ih - 1), x in 0:(iw - 1)
                cx = left + x; cy = top + y
                (cx < W && cy < H) || continue
                v = Int(idx[y*iw+x+1])
                (v == transparent || v >= ntab) && continue
                o = (cy * W + cx) * 4
                canvas[o+1] = table[3v+1]; canvas[o+2] = table[3v+2]; canvas[o+3] = table[3v+3]; canvas[o+4] = 0xff
            end
            push!(frames, Raster(W, H, 4, copy(canvas); format = :gif))
            push!(delays, delay)
            if disposal == 2                        # back to the background in the frame's rectangle
                for y in top:min(top + ih - 1, H - 1), x in left:min(left + iw - 1, W - 1)
                    o = (y * W + x) * 4
                    canvas[o+1] = canvas[o+2] = canvas[o+3] = canvas[o+4] = 0x00
                end
            elseif disposal == 3 && saved !== nothing
                canvas = saved
            end
            transparent = -1; disposal = 0; delay = 0
        else
            break
        end
    end
    isempty(frames) && throw(ImageDecodeError("GIF has no image"))
    for f in frames
        f.frames = length(frames)
    end
    frames, delays, loop
end
