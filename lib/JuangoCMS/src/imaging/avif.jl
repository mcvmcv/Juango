# AVIF: the HEIF (ISO/IEC 23008-12) image container of the ISO base media file format (ISO/IEC 14496-12) around AV1
# images (the AV1 Image File Format, aomediacodec.github.io/av1-avif). Reading: the primary item, its properties (ispe,
# pixi, av1C, colr, irot, imir), an alpha auxiliary image (auxl reference, auxC alpha), premultiplied alpha (prem) and
# grid images (dimg); for an image sequence (avis) without items, its first sample. Writing: a still image with an
# optional alpha auxiliary image, as libavif lays it out.

struct AvifBox
    type::String
    start::Int      # 1-based index of the box's payload
    stop::Int       # 1-based index of its last byte
end

@inline avif_u16(b, i) = (Int(b[i]) << 8) | Int(b[i+1])
@inline avif_u32(b, i) = (Int(b[i]) << 24) | (Int(b[i+1]) << 16) | (Int(b[i+2]) << 8) | Int(b[i+3])
function avif_uint(b, i, n)
    v = 0
    for k in 0:(n - 1)
        v = (v << 8) | Int(b[i+k])
    end
    v
end

avif_error(msg) = throw(ImageDecodeError("AVIF: " * msg))

"The boxes in `b[from:to]`."
function avif_boxes(b::Vector{UInt8}, from::Int, to::Int)
    boxes = AvifBox[]
    i = from
    while i + 7 <= to
        size = avif_u32(b, i)
        type = String(b[i+4:i+7])
        hdr = 8
        if size == 1
            i + 15 <= to || avif_error("truncated box")
            size = avif_uint(b, i + 8, 8)
            hdr = 16
        elseif size == 0
            size = to - i + 1
        end
        if type == "uuid"
            hdr += 16
        end
        (size >= hdr && i + size - 1 <= to) || avif_error("bad box size")
        push!(boxes, AvifBox(type, i + hdr, i + size - 1))
        i += size
    end
    boxes
end
avif_find(boxes, type) = (k = findfirst(x -> x.type == type, boxes); k === nothing ? nothing : boxes[k])

mutable struct AvifItem
    id::Int
    type::String
    extents::Vector{Tuple{Int,Int}}   # (offset, length) in the file, or in idat when construction_method is 1
    construction_method::Int
    properties::Vector{Int}           # indices into the property list (1-based)
    refs::Dict{String,Vector{Int}}    # this item's references by type
end

struct AvifProperty
    type::String
    box::AvifBox
end

"""
The parsed parts of an AVIF file: its items and their properties, the primary item, the idat box and, for an image
sequence, the first sample's location.
"""
struct AvifFile
    data::Vector{UInt8}
    brand::String
    items::Dict{Int,AvifItem}
    properties::Vector{AvifProperty}
    primary::Int
    idat::Union{Nothing,AvifBox}
    sample::Union{Nothing,Tuple{Vector{UInt8},Vector{UInt8}}}   # (av1C, sample) of an avis track
    tracks::Vector{Any}                                         # an image sequence's tracks (AvifTrack)
end

"""
An image sequence's track (moov/trak): its id, handler (pict, or auxv for alpha), the av1C box's payload, each
sample's byte range in the file and duration (in the media timescale), the track it is the alpha of (auxl), and the
edit list's repetition: -1 forever, else how many times the sequence plays after the first.
"""
struct AvifTrack
    id::Int
    handler::String
    av1c::Vector{UInt8}
    samples::Vector{UnitRange{Int}}
    durations::Vector{Int}
    timescale::Int
    auxl::Int
    repetition::Int
end

function avif_parse(b::Vector{UInt8})
    top = avif_boxes(b, 1, length(b))
    ftyp = avif_find(top, "ftyp")
    ftyp === nothing && avif_error("no ftyp box")
    brand = String(b[ftyp.start:ftyp.start+3])
    items = Dict{Int,AvifItem}()
    props = AvifProperty[]
    primary = 0
    idat = nothing
    meta = avif_find(top, "meta")
    if meta !== nothing
        mb = avif_boxes(b, meta.start + 4, meta.stop)
        idat = avif_find(mb, "idat")
        pitm = avif_find(mb, "pitm")
        if pitm !== nothing
            primary = b[pitm.start] == 0 ? avif_u16(b, pitm.start + 4) : avif_u32(b, pitm.start + 4)
        end
        iinf = avif_find(mb, "iinf")
        if iinf !== nothing
            v = b[iinf.start]
            off = iinf.start + 4 + (v == 0 ? 2 : 4)
            for infe in avif_boxes(b, off, iinf.stop)
                infe.type == "infe" || continue
                iv = b[infe.start]
                iv >= 2 || continue
                p = infe.start + 4
                id = iv == 2 ? avif_u16(b, p) : avif_u32(b, p)
                p += iv == 2 ? 2 : 4
                p += 2   # item_protection_index
                type = String(b[p:p+3])
                items[id] = AvifItem(id, type, Tuple{Int,Int}[], 0, Int[], Dict{String,Vector{Int}}())
            end
        end
        iloc = avif_find(mb, "iloc")
        if iloc !== nothing
            v = b[iloc.start]
            p = iloc.start + 4
            offset_size = b[p] >> 4
            length_size = b[p] & 0x0f
            base_offset_size = b[p+1] >> 4
            index_size = (v == 1 || v == 2) ? b[p+1] & 0x0f : 0
            p += 2
            count = v < 2 ? avif_u16(b, p) : avif_u32(b, p)
            p += v < 2 ? 2 : 4
            for _ in 1:count
                id = v < 2 ? avif_u16(b, p) : avif_u32(b, p)
                p += v < 2 ? 2 : 4
                cm = 0
                if v == 1 || v == 2
                    cm = avif_u16(b, p) & 0x0f
                    p += 2
                end
                p += 2   # data_reference_index
                base = avif_uint(b, p, base_offset_size)
                p += base_offset_size
                next = avif_u16(b, p)
                p += 2
                extents = Tuple{Int,Int}[]
                for _ in 1:next
                    p += index_size
                    eo = avif_uint(b, p, offset_size); p += offset_size
                    el = avif_uint(b, p, length_size); p += length_size
                    push!(extents, (base + eo, el))
                end
                it = get!(() -> AvifItem(id, "", Tuple{Int,Int}[], 0, Int[], Dict{String,Vector{Int}}()), items, id)
                it.extents = extents
                it.construction_method = cm
            end
        end
        iref = avif_find(mb, "iref")
        if iref !== nothing
            v = b[iref.start]
            for r in avif_boxes(b, iref.start + 4, iref.stop)
                p = r.start
                from = v == 0 ? avif_u16(b, p) : avif_u32(b, p)
                p += v == 0 ? 2 : 4
                n = avif_u16(b, p); p += 2
                tos = Int[]
                for _ in 1:n
                    push!(tos, v == 0 ? avif_u16(b, p) : avif_u32(b, p))
                    p += v == 0 ? 2 : 4
                end
                haskey(items, from) && append!(get!(items[from].refs, r.type, Int[]), tos)
            end
        end
        iprp = avif_find(mb, "iprp")
        if iprp !== nothing
            ib = avif_boxes(b, iprp.start, iprp.stop)
            ipco = avif_find(ib, "ipco")
            ipco === nothing || (props = [AvifProperty(x.type, x) for x in avif_boxes(b, ipco.start, ipco.stop)])
            for ipma in ib
                ipma.type == "ipma" || continue
                v = b[ipma.start]
                flags = avif_uint(b, ipma.start + 1, 3)
                p = ipma.start + 4
                n = avif_u32(b, p); p += 4
                for _ in 1:n
                    id = v < 1 ? avif_u16(b, p) : avif_u32(b, p)
                    p += v < 1 ? 2 : 4
                    na = b[p]; p += 1
                    for _ in 1:na
                        if flags & 1 == 1
                            idx = avif_u16(b, p) & 0x7fff; p += 2
                        else
                            idx = b[p] & 0x7f; p += 1
                        end
                        (idx > 0 && haskey(items, id)) && push!(items[id].properties, idx)
                    end
                end
            end
        end
    end
    sample = nothing
    if (primary == 0 || !haskey(items, primary)) && avif_find(top, "moov") !== nothing
        sample = avif_first_sample(b, avif_find(top, "moov"))
    end
    tracks = avif_find(top, "moov") === nothing ? AvifTrack[] : avif_tracks(b, avif_find(top, "moov"))
    AvifFile(b, brand, items, props, primary, idat, sample, tracks)
end

"Every AV1 track of an image sequence's moov box, with its samples (stsz, stsc, stco or co64) and durations (stts)."
function avif_tracks(b::Vector{UInt8}, moov::AvifBox)
    tracks = AvifTrack[]
    for trak in avif_boxes(b, moov.start, moov.stop)
        trak.type == "trak" || continue
        tb = avif_boxes(b, trak.start, trak.stop)
        tkhd = avif_find(tb, "tkhd"); tkhd === nothing && continue
        id = b[tkhd.start] == 1 ? avif_u32(b, tkhd.start + 20) : avif_u32(b, tkhd.start + 12)
        mdia = avif_find(tb, "mdia"); mdia === nothing && continue
        md = avif_boxes(b, mdia.start, mdia.stop)
        hdlr = avif_find(md, "hdlr"); hdlr === nothing && continue
        handler = String(b[hdlr.start+8:hdlr.start+11])
        handler in ("pict", "auxv", "vide") || continue
        mdhd = avif_find(md, "mdhd")
        timescale = mdhd === nothing ? 1000 : b[mdhd.start] == 1 ? avif_u32(b, mdhd.start + 20) : avif_u32(b, mdhd.start + 12)
        auxl = 0
        tref = avif_find(tb, "tref")
        if tref !== nothing
            for r in avif_boxes(b, tref.start, tref.stop)
                (r.type == "auxl" && r.stop - r.start + 1 >= 4) && (auxl = avif_u32(b, r.start))
            end
        end
        minf = avif_find(md, "minf"); minf === nothing && continue
        stbl = avif_find(avif_boxes(b, minf.start, minf.stop), "stbl"); stbl === nothing && continue
        sb = avif_boxes(b, stbl.start, stbl.stop)
        stsd = avif_find(sb, "stsd"); stsz = avif_find(sb, "stsz"); stsc = avif_find(sb, "stsc"); stts = avif_find(sb, "stts")
        stco = something(avif_find(sb, "stco"), avif_find(sb, "co64"), Some(nothing))
        (stsd === nothing || stsz === nothing || stco === nothing || stsc === nothing) && continue
        entries = avif_boxes(b, stsd.start + 8, stsd.stop)
        (isempty(entries) || entries[1].type != "av01") && continue
        av1c = avif_find(avif_boxes(b, entries[1].start + 78, entries[1].stop), "av1C")
        av1c === nothing && continue
        # sample sizes
        fixed = avif_u32(b, stsz.start + 4)
        count = avif_u32(b, stsz.start + 8)
        count <= (length(b) ÷ 4) || avif_error("bad stsz")
        sizes = fixed != 0 ? fill(fixed, count) : [avif_u32(b, stsz.start + 12 + 4i) for i in 0:(count - 1)]
        # chunk offsets, and the samples per chunk (stsc runs)
        nchunks = avif_u32(b, stco.start + 4)
        big = stco.type == "co64"
        offsets = [big ? avif_uint(b, stco.start + 8 + 8i, 8) : avif_u32(b, stco.start + 8 + 4i) for i in 0:(nchunks - 1)]
        nruns = avif_u32(b, stsc.start + 4)
        runs = [(avif_u32(b, stsc.start + 8 + 12i), avif_u32(b, stsc.start + 12 + 12i)) for i in 0:(nruns - 1)]
        ranges = UnitRange{Int}[]
        k = 1
        for (ci, off) in enumerate(offsets)
            per = 0
            for (first, n) in runs
                first <= ci && (per = n)
            end
            for _ in 1:per
                k <= count || break
                (off + sizes[k] <= length(b)) || avif_error("sample out of range")
                push!(ranges, (off + 1):(off + sizes[k]))
                off += sizes[k]
                k += 1
            end
        end
        length(ranges) == count || avif_error("bad sample tables")
        durations = Int[]
        if stts !== nothing
            for i in 0:(avif_u32(b, stts.start + 4) - 1)
                n = avif_u32(b, stts.start + 8 + 8i); delta = avif_u32(b, stts.start + 12 + 8i)
                for _ in 1:n
                    length(durations) < count && push!(durations, delta)
                end
            end
        end
        while length(durations) < count
            push!(durations, isempty(durations) ? 0 : durations[end])
        end
        # the edit list (as libavif reads it): its flags' bit 0 repeats the edits until the track's duration (tkhd, in
        # the movie's timescale) is filled; no edit list, or an indefinite duration, repeats forever
        repetition = -1
        edts = avif_find(tb, "edts")
        elst = edts === nothing ? nothing : avif_find(avif_boxes(b, edts.start, edts.stop), "elst")
        if elst !== nothing
            if (b[elst.start+3] & 0x01) == 0x01
                v1 = b[tkhd.start] == 1
                tdur = v1 ? avif_uint(b, tkhd.start + 28, 8) : avif_u32(b, tkhd.start + 20)
                indefinite = v1 ? tdur == -1 : tdur == 0xffffffff
                seg = (elst.stop - elst.start + 1 >= 16) ?
                      (b[elst.start] == 1 ? avif_uint(b, elst.start + 8, 8) : avif_u32(b, elst.start + 8)) : 0
                if !indefinite && seg > 0 && tdur > 0
                    repetition = tdur ÷ seg + (tdur % seg != 0) - 1
                end
            else
                repetition = 0
            end
        end
        push!(tracks, AvifTrack(id, handler, b[av1c.start:av1c.stop], ranges, durations, timescale, auxl, repetition))
    end
    tracks
end

"An image sequence's first sample and its track's av1C (moov/trak/mdia/minf/stbl)."
function avif_first_sample(b::Vector{UInt8}, moov::AvifBox)
    for trak in avif_boxes(b, moov.start, moov.stop)
        trak.type == "trak" || continue
        tb = avif_boxes(b, trak.start, trak.stop)
        mdia = avif_find(tb, "mdia"); mdia === nothing && continue
        md = avif_boxes(b, mdia.start, mdia.stop)
        hdlr = avif_find(md, "hdlr")
        (hdlr !== nothing && String(b[hdlr.start+8:hdlr.start+11]) == "pict") || continue
        minf = avif_find(md, "minf"); minf === nothing && continue
        stbl = avif_find(avif_boxes(b, minf.start, minf.stop), "stbl"); stbl === nothing && continue
        sb = avif_boxes(b, stbl.start, stbl.stop)
        stsd = avif_find(sb, "stsd"); stsz = avif_find(sb, "stsz")
        stco = something(avif_find(sb, "stco"), avif_find(sb, "co64"), Some(nothing))
        (stsd === nothing || stsz === nothing || stco === nothing) && continue
        entries = avif_boxes(b, stsd.start + 8, stsd.stop)
        isempty(entries) && continue
        av01 = entries[1]
        av01.type == "av01" || continue
        # a VisualSampleEntry: 78 bytes before its boxes
        av1c = avif_find(avif_boxes(b, av01.start + 78, av01.stop), "av1C")
        av1c === nothing && continue
        size = avif_u32(b, stsz.start + 4)
        size == 0 && (size = avif_u32(b, stsz.start + 12))
        offset = stco.type == "stco" ? avif_u32(b, stco.start + 8) : avif_uint(b, stco.start + 8, 8)
        offset + size <= length(b) || avif_error("sample out of range")
        return (b[av1c.start:av1c.stop], b[offset+1:offset+size])
    end
    nothing
end

function avif_item_data(f::AvifFile, it::AvifItem)
    io = IOBuffer()
    for (o, l) in it.extents
        if it.construction_method == 1
            f.idat === nothing && avif_error("no idat box")
            s = f.idat.start + o
            s + l - 1 <= f.idat.stop || avif_error("item data out of range")
            write(io, view(f.data, s:s+l-1))
        else
            o + l <= length(f.data) || avif_error("item data out of range")
            l == 0 && (l = length(f.data) - o)
            write(io, view(f.data, o+1:o+l))
        end
    end
    take!(io)
end

avif_props(f::AvifFile, it::AvifItem) =
    [f.properties[i] for i in it.properties if 1 <= i <= length(f.properties)]
function avif_prop(f::AvifFile, it::AvifItem, type::String)
    for p in avif_props(f, it)
        p.type == type && return p.box
    end
    nothing
end

"The colour description of an item's colr nclx property: (primaries, transfer, matrix, full range), or nothing."
function avif_nclx(f::AvifFile, it::AvifItem)
    for p in avif_props(f, it)
        p.type == "colr" || continue
        b = f.data; s = p.box.start
        String(b[s:s+3]) == "nclx" || continue
        return (avif_u16(b, s + 4), avif_u16(b, s + 6), avif_u16(b, s + 8), (b[s+10] >> 7) == 1)
    end
    nothing
end

"An item's ICC profile (colr rICC or prof), or nothing."
function avif_icc(f::AvifFile, it::AvifItem)
    for p in avif_props(f, it)
        p.type == "colr" || continue
        b = f.data; s = p.box.start
        t = String(b[s:s+3])
        (t == "rICC" || t == "prof") && return b[s+4:p.box.stop]
    end
    nothing
end

function avif_is_alpha(f::AvifFile, it::AvifItem)
    auxc = avif_prop(f, it, "auxC")
    auxc === nothing && return false
    s = String(f.data[auxc.start+4:auxc.stop])
    s = split(s, '\0')[1]
    s == "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha" || s == "urn:mpeg:hevc:2015:auxid:1"
end

"Decode an av01 item (its av1C configOBUs, then its own OBUs)."
function avif_decode_av1_item(f::AvifFile, it::AvifItem)
    it.type == "av01" || avif_error("item type $(it.type) isn't AV1")
    data = avif_item_data(f, it)
    av1c = avif_prop(f, it, "av1C")
    obus = av1c === nothing ? data : vcat(f.data[av1c.start+4:av1c.stop], data)
    av1_decode_frame(obus)
end

"The decoded colour and alpha pictures (a grid's cells put together)."
function avif_decode_planes(f::AvifFile, it::AvifItem)
    if it.type == "grid"
        data = avif_item_data(f, it)
        length(data) >= 8 || avif_error("bad grid")
        large = (data[2] & 1) == 1
        rows = data[3] + 1
        cols = data[4] + 1
        ow = large ? avif_u32(data, 5) : avif_u16(data, 5)
        oh = large ? avif_u32(data, 9) : avif_u16(data, 7)
        cells = get(it.refs, "dimg", Int[])
        length(cells) == rows * cols || avif_error("grid has $(length(cells)) cells, not $(rows * cols)")
        pics = AV1Picture[avif_decode_av1_item(f, f.items[c]) for c in cells]
        p1 = pics[1]
        cw = p1.width; ch = p1.height
        planes = Matrix{UInt16}[]
        for (k, pl) in enumerate(p1.planes)
            sx = k == 1 ? 0 : p1.subsampling_x
            sy = k == 1 ? 0 : p1.subsampling_y
            pw = (ow + sx) >> sx; ph = (oh + sy) >> sy
            m = zeros(UInt16, pw, ph)
            for r in 0:(rows - 1), c in 0:(cols - 1)
                pic = pics[r*cols+c+1]
                (pic.width == cw && pic.height == ch) || avif_error("grid cells differ in size")
                src = pic.planes[k]
                x0 = (c * cw) >> sx; y0 = (r * ch) >> sy
                for y in 1:size(src, 2), x in 1:size(src, 1)
                    (x0 + x <= pw && y0 + y <= ph) && (m[x0+x, y0+y] = src[x, y])
                end
            end
            push!(planes, m)
        end
        return AV1Picture(ow, oh, p1.bit_depth, p1.subsampling_x, p1.subsampling_y, p1.mono_chrome, planes,
                          p1.color_primaries, p1.transfer_characteristics, p1.matrix_coefficients, p1.color_range,
                          p1.film_grain)
    end
    avif_decode_av1_item(f, it)
end

"Kr and Kb of the matrix coefficients (ITU-T H.273), BT.601 for the unspecified ones as libavif."
function avif_kr_kb(mc::Integer)
    mc == 1 && return (0.2126, 0.0722)
    mc == 4 && return (0.30, 0.11)
    (mc == 9 || mc == 10) && return (0.2627, 0.0593)
    mc == 7 && return (0.212, 0.087)
    (0.299, 0.114)
end

"""
    avif_yuv_to_rgb(pic; matrix, full_range) -> (data, channels)

The picture's samples as 8-bit RGB (or grey for a monochrome picture), as libavif converts them: the matrix
coefficients' Kr and Kb (identity and YCgCo too), limited or full range, chroma upsampled bilinearly.
"""
function avif_yuv_to_rgb(pic::AV1Picture, mc::Integer, full::Bool)
    w, h = pic.width, pic.height
    bd = pic.bit_depth
    maxc = (1 << bd) - 1
    Y = pic.planes[1]
    yoff = full ? 0.0 : Float64(16 << (bd - 8))
    yrange = full ? Float64(maxc) : Float64(219 << (bd - 8))
    if pic.mono_chrome
        out = Vector{UInt8}(undef, w * h)
        @inbounds for y in 0:(h - 1), x in 0:(w - 1)
            v = clamp((Float64(Y[x+1, y+1]) - yoff) / yrange, 0.0, 1.0)
            out[y*w+x+1] = round(UInt8, v * 255)
        end
        return out, 1
    end
    U = pic.planes[2]; V = pic.planes[3]
    sx = pic.subsampling_x; sy = pic.subsampling_y
    coff = Float64(1 << (bd - 1))
    crange = full ? Float64(maxc) : Float64(224 << (bd - 8))
    kr, kb = avif_kr_kb(mc)
    kg = 1.0 - kr - kb
    cw = size(U, 1); ch = size(U, 2)
    out = Vector{UInt8}(undef, w * h * 3)
    @inbounds for y in 0:(h - 1)
        for x in 0:(w - 1)
            # bilinear chroma upsampling (libavif's built-in filter: chroma samples at the even luma positions)
            if sx == 0 && sy == 0
                u = Float64(U[x+1, y+1]); v = Float64(V[x+1, y+1])
            else
                fx = sx == 1 ? (x - 0.5) / 2 : Float64(x)
                fy = sy == 1 ? (y - 0.5) / 2 : Float64(y)
                x0 = floor(Int, fx); y0 = floor(Int, fy)
                ax = fx - x0; ay = fy - y0
                xa = clamp(x0, 0, cw - 1); xb = clamp(x0 + 1, 0, cw - 1)
                ya = clamp(y0, 0, ch - 1); yb = clamp(y0 + 1, 0, ch - 1)
                u = (1 - ay) * ((1 - ax) * U[xa+1, ya+1] + ax * U[xb+1, ya+1]) + ay * ((1 - ax) * U[xa+1, yb+1] + ax * U[xb+1, yb+1])
                v = (1 - ay) * ((1 - ax) * V[xa+1, ya+1] + ax * V[xb+1, ya+1]) + ay * ((1 - ax) * V[xa+1, yb+1] + ax * V[xb+1, yb+1])
            end
            yy = (Float64(Y[x+1, y+1]) - yoff) / yrange
            cb = (u - coff) / crange
            cr = (v - coff) / crange
            if mc == 0      # identity: the planes are G, B and R
                g = yy
                b = (u - yoff) / yrange
                r = (v - yoff) / yrange
            elseif mc == 8  # YCgCo
                t = yy - cb
                g = yy + cb
                b = t - cr
                r = t + cr
            else
                r = yy + 2 * (1 - kr) * cr
                b = yy + 2 * (1 - kb) * cb
                g = yy - (2 * (kr * (1 - kr) * cr + kb * (1 - kb) * cb)) / kg
            end
            o = (y * w + x) * 3
            out[o+1] = round(UInt8, clamp(r, 0.0, 1.0) * 255)
            out[o+2] = round(UInt8, clamp(g, 0.0, 1.0) * 255)
            out[o+3] = round(UInt8, clamp(b, 0.0, 1.0) * 255)
        end
    end
    out, 3
end

"The alpha plane as 8 bits (limited range alpha stretched to full)."
function avif_alpha8(pic::AV1Picture, full::Bool, w::Int, h::Int)
    A = pic.planes[1]
    bd = pic.bit_depth
    maxc = (1 << bd) - 1
    out = Vector{UInt8}(undef, w * h)
    @inbounds for y in 0:(h - 1), x in 0:(w - 1)
        v = Float64(A[min(x, size(A, 1) - 1)+1, min(y, size(A, 2) - 1)+1])
        if !full
            v = (v - (16 << (bd - 8))) / (219 << (bd - 8))
        else
            v = v / maxc
        end
        out[y*w+x+1] = round(UInt8, clamp(v, 0.0, 1.0) * 255)
    end
    out
end

"""
    decode_avif(bytes) -> Raster

Decode an AVIF image's primary item (with its alpha, rotation and mirroring) to 8-bit RGB(A) or grey(-alpha).
"""
function decode_avif(b::Vector{UInt8})
    f = avif_parse(b)
    if avif_color_track(f) !== nothing && (f.primary == 0 || !haskey(f.items, f.primary) || f.brand != "avif")
        # an image sequence (libavif's default, AVIF_DECODER_SOURCE_AUTO, reads the tracks of an avis file): its first
        # frame, with the frame count
        frames, _, _ = decode_avif_frames(b; limit = 1, file = f)
        r = frames[1]
        r.frames = length(avif_color_track(f).samples)
        return r
    end
    haskey(f.items, f.primary) || avif_error("no primary item")
    it = f.items[f.primary]
    pic = avif_decode_planes(f, it)
    nclx = avif_nclx(f, it)
    mc = nclx === nothing ? pic.matrix_coefficients : nclx[3]
    full = nclx === nothing ? pic.color_range == 1 : nclx[4]
    w, h = pic.width, pic.height
    ispe = avif_prop(f, it, "ispe")
    if ispe !== nothing
        # the image's size is the item's ispe (the AV1 frame can be larger, e.g. a grid's padding)
        w = min(w, avif_u32(b, ispe.start + 4)); h = min(h, avif_u32(b, ispe.start + 8))
    end
    data, ch = avif_yuv_to_rgb(pic, mc, full)
    if (w, h) != (pic.width, pic.height)
        data = avif_crop(data, pic.width, ch, w, h)
    end
    # alpha: an auxiliary item that references this one with auxl
    alpha = nothing
    premultiplied = false
    for (id, a) in f.items
        id == f.primary && continue
        if f.primary in get(a.refs, "auxl", Int[]) && avif_is_alpha(f, a)
            apic = avif_decode_planes(f, a)
            anclx = avif_nclx(f, a)
            afull = anclx === nothing ? apic.color_range == 1 : anclx[4]
            alpha = avif_alpha8(apic, afull, w, h)
            premultiplied = f.primary in get(a.refs, "prem", Int[]) ||
                            any(x -> f.primary in get(x.refs, "prem", Int[]) && x.id == id, values(f.items))
            break
        end
    end
    if alpha !== nothing
        n = w * h
        out = Vector{UInt8}(undef, n * (ch + 1))
        @inbounds for i in 0:(n - 1)
            a = alpha[i+1]
            for k in 1:ch
                v = data[i*ch+k]
                if premultiplied
                    v = a == 0 ? 0x00 : UInt8(min(255, round(Int, Int(v) * 255 / a)))
                end
                out[i*(ch+1)+k] = v
            end
            out[i*(ch+1)+ch+1] = a
        end
        data = out
        ch += 1
    end
    r = Raster(w, h, ch, data; format = :avif)
    # clap (the clean aperture: a crop about the centre), then irot (anti-clockwise quarter turns), then imir, in the
    # order the specification gives them
    clap = avif_prop(f, it, "clap")
    if clap !== nothing && clap.stop - clap.start + 1 >= 32
        sv(i) = (v = avif_u32(b, clap.start + 4i); v >= 2^31 ? v - 2^32 : v)
        rat(i) = sv(i + 1) == 0 ? nothing : sv(i) // sv(i + 1)
        cw, chh, ho, vo = rat(0), rat(2), rat(4), rat(6)
        if !(cw === nothing || chh === nothing || ho === nothing || vo === nothing)
            left = floor(Int, ho + (w - 1) // 2 - (cw - 1) // 2)
            top = floor(Int, vo + (h - 1) // 2 - (chh - 1) // 2)
            cwi = floor(Int, cw); chi = floor(Int, chh)
            if left >= 0 && top >= 0 && cwi >= 1 && chi >= 1 && left + cwi <= w && top + chi <= h
                r = crop(r, (left, top, left + cwi, top + chi))
                r.format = :avif
            end
        end
    end
    irot = avif_prop(f, it, "irot")
    imir = avif_prop(f, it, "imir")
    if irot !== nothing
        angle = b[irot.start] & 0x03
        for _ in 1:angle
            r = avif_rotate_ccw(r)
        end
    end
    if imir !== nothing
        axis = b[imir.start] & 0x01
        # (ISO/IEC 23008-12:2022: axis 0 exchanges the top and bottom, 1 the left and right)
        r = axis == 0 ? avif_flip_tb(r) : avif_flip_lr(r)
    end
    r.format = :avif
    r
end

function avif_crop(data::Vector{UInt8}, sw::Int, ch::Int, w::Int, h::Int)
    out = Vector{UInt8}(undef, w * h * ch)
    for y in 0:(h - 1)
        copyto!(out, y * w * ch + 1, data, y * sw * ch + 1, w * ch)
    end
    out
end

function avif_rotate_ccw(r::Raster)
    w, h, c = r.width, r.height, r.channels
    out = Vector{UInt8}(undef, w * h * c)
    # pixel (x, y) moves to (y, w-1-x) in the h-wide result
    @inbounds for y in 0:(h - 1), x in 0:(w - 1), k in 1:c
        out[((w - 1 - x) * h + y) * c + k] = r.data[(y * w + x) * c + k]
    end
    Raster(h, w, c, out; format = r.format)
end
function avif_flip_lr(r::Raster)
    w, h, c = r.width, r.height, r.channels
    out = similar(r.data)
    @inbounds for y in 0:(h - 1), x in 0:(w - 1), k in 1:c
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

function avif_box(type::String, payload::Vector{UInt8})
    io = IOBuffer()
    write(io, hton(UInt32(8 + length(payload))), codeunits(type), payload)
    take!(io)
end
avif_fullbox(type::String, version::Integer, flags::Integer, payload::Vector{UInt8}) =
    avif_box(type, vcat(UInt8[version, (flags >> 16) & 0xff, (flags >> 8) & 0xff, flags & 0xff], payload))
avif_be(v::Integer, n::Integer) = UInt8[(v >> (8 * (n - k))) & 0xff for k in 1:n]

"""
    save_as_avif(img; quality=80, subsampling="4:2:0", lossless=false, depth=8, speed=6, aq=false) -> Vector{UInt8}

The image as an AVIF file: one AV1 key frame (BT.601 full-range YUV, 4:2:0, 4:2:2 or 4:4:4, or monochrome for a grey
image), with the alpha channel, if any, as an auxiliary monochrome image. `quality` (0-100) maps to the quantizer as
libavif's does. `depth` 10 or 12 codes 10- or 12-bit samples (finer steps from the 8-bit RGB, as libavif's `--depth`;
12 bits use AV1's professional profile).
`lossless` codes the RGB samples themselves (8-bit 4:4:4 with the identity matrix) and the alpha exactly. `speed`
(0-10, as libavif's) trades the encoder's search for time: 6 takes about a second for a 1920×1440 image. `aq` turns on
adaptive quantization: coarser steps in the busier 64×64s, finer in the flatter ones (better SSIM, worse PSNR).
"""
function save_as_avif(img::Raster; quality::Integer = 80, subsampling::AbstractString = "4:2:0", lossless::Bool = false,
                      speed::Integer = 6, depth::Integer = 8, aq::Bool = false)
    W, H = img.width, img.height
    (W >= 1 && H >= 1 && W <= 65536 && H <= 65536) || throw(ArgumentError("AVIF images are at most 65536×65536"))
    subsampling in ("4:2:0", "4:2:2", "4:4:4") ||
        throw(ArgumentError("AVIF subsampling must be \"4:2:0\", \"4:2:2\" or \"4:4:4\""))
    depth in (8, 10, 12) || throw(ArgumentError("AVIF depth must be 8, 10 or 12"))
    alpha = has_alpha(img) && any(i -> img.data[i] != 0xff, img.channels:img.channels:length(img.data))
    items = avif_encode_raster(img, alpha; quality, subsampling, lossless, speed, depth, aq)
    avif_container(items, W, H)
end

"""
The AV1 encodings of an image for an AVIF file: the colour image's (OBUs, sequence header OBU, profile, monochrome,
subsampling (0 4:4:4, 1 4:2:0, 2 4:2:2), alpha, matrix, bit depth, key frame), then, when `alpha`, the alpha channel's.
`still` false gives full sequence headers, for the frames of an image sequence; with `refs` (the colour's and the
alpha's decoders of the frames before), inter frames from the last frame, when it's close enough. `aq`: adaptive
quantization of the colour image's key frame.
"""
function avif_encode_raster(img::Raster, alpha::Bool; quality::Integer = 80, subsampling::AbstractString = "4:2:0",
                            lossless::Bool = false, still::Bool = true, speed::Integer = 6, depth::Integer = 8,
                            refs = nothing, aq::Bool = false)
    W, H = img.width, img.height
    grey = img.channels <= 2
    ch = img.channels
    d = img.data
    depth = lossless ? 8 : Int(depth)
    mx = (1 << depth) - 1
    T = depth > 8 ? UInt16 : UInt8
    sc = mx / 255
    planes = Matrix{T}[]
    if grey
        Y = Matrix{T}(undef, W, H)
        @inbounds for y in 0:(H - 1), x in 0:(W - 1)
            Y[x+1, y+1] = round(T, d[(y*W+x)*ch+1] * sc)
        end
        push!(planes, Y)
        ss = 1
    elseif lossless
        # GBR: the identity matrix
        ss = 0
        for k in (2, 3, 1)
            P = Matrix{T}(undef, W, H)
            @inbounds for y in 0:(H - 1), x in 0:(W - 1)
                P[x+1, y+1] = d[(y*W+x)*ch+k]
            end
            push!(planes, P)
        end
    else
        ss = subsampling == "4:2:0" ? 1 : subsampling == "4:2:2" ? 2 : 0
        ssx = ss == 0 ? 0 : 1
        ssy = ss == 1 ? 1 : 0
        Y = Matrix{T}(undef, W, H)
        Uf = Matrix{Float64}(undef, W, H)
        Vf = Matrix{Float64}(undef, W, H)
        kr, kb = 0.299, 0.114
        kg = 1 - kr - kb
        @inbounds for y in 0:(H - 1), x in 0:(W - 1)
            o = (y * W + x) * ch
            r = d[o+1] / 255; g = d[o+2] / 255; b = d[o+3] / 255
            yy = kr * r + kg * g + kb * b
            Y[x+1, y+1] = round(T, clamp(yy * mx, 0, mx))
            Uf[x+1, y+1] = (b - yy) / (2 * (1 - kb))
            Vf[x+1, y+1] = (r - yy) / (2 * (1 - kr))
        end
        cw = (W + ssx) >> ssx
        chh = (H + ssy) >> ssy
        U = Matrix{T}(undef, cw, chh)
        V = Matrix{T}(undef, cw, chh)
        half = (mx + 1) >> 1
        @inbounds for y in 0:(chh - 1), x in 0:(cw - 1)
            su = 0.0; sv = 0.0; n = 0
            for dy in 0:ssy, dx in 0:ssx
                xx = (x << ssx) + dx
                yy = (y << ssy) + dy
                (xx < W && yy < H) || continue
                su += Uf[xx+1, yy+1]; sv += Vf[xx+1, yy+1]; n += 1
            end
            U[x+1, y+1] = round(T, clamp(su / n * mx + half, 0, mx))
            V[x+1, y+1] = round(T, clamp(sv / n * mx + half, 0, mx))
        end
        append!(planes, (Y, U, V))
    end
    seq, obus, profile, e = av1_encode_planes(planes, W, H; quality, subsampling = ss, lossless, still, speed,
                                              bitdepth = depth, ref = refs === nothing ? nothing : refs[1], aq)
    items = [(obus, seq, profile, grey, ss, false, (lossless && !grey) ? 0 : 6, depth, e.d.FrameIsIntra)]
    if alpha
        A = Matrix{T}(undef, W, H)
        if has_alpha(img)
            @inbounds for y in 0:(H - 1), x in 0:(W - 1)
                A[x+1, y+1] = round(T, d[(y*W+x)*ch+ch] * sc)
            end
        else
            fill!(A, T(mx))
        end
        aseq, aobus, aprofile, ae = av1_encode_planes([A], W, H; quality, colour = false, lossless, still, speed,
                                                      bitdepth = depth, ref = refs === nothing ? nothing : refs[2])
        push!(items, (aobus, aseq, aprofile, true, 1, true, 6, depth, ae.d.FrameIsIntra))
    end
    items
end

"The av1C box of an encoding (its profile, level, depth, monochrome and subsampling, then its sequence header OBU)."
function avif_av1c(seq::Vector{UInt8}, profile::Int, mono::Bool, ss::Int, depth::Int, W::Int, H::Int)
    b2 = UInt8((profile << 5) | av1e_level(W, H))
    b3 = UInt8((depth > 8 ? 0x40 : 0x00) | (depth == 12 ? 0x20 : 0x00) | (mono ? 0x10 : 0x00) | (mono || ss != 0 ? 0x08 : 0x00) |
               (mono || ss == 1 ? 0x04 : 0x00))
    avif_box("av1C", vcat(UInt8[0x81, b2, b3, 0x00], seq))
end

"An AVIF file holding the AV1 items (the first the colour image, a second its alpha)."
function avif_container(items, W::Int, H::Int)
    ftyp = avif_box("ftyp", vcat(codeunits("avif"), avif_be(0, 4), codeunits("avifmif1miaf")))
    avif_container(items, W, H, ftyp, (_, _) -> UInt8[], 0)
end

"""
An AVIF file: `ftyp`, the meta box of the items, then `moov(offsets, mdatStart)` (empty for a still image) and an mdat
of the items' data, then `extra` more bytes of mdat payload (the rest of an image sequence's samples).
"""
function avif_container(items, W::Int, H::Int, ftyp::Vector{UInt8}, moov::Function, extra::Int)
    hdlr = avif_fullbox("hdlr", 0, 0, vcat(avif_be(0, 4), codeunits("pict"), zeros(UInt8, 12), UInt8[0]))
    pitm = avif_fullbox("pitm", 0, 0, avif_be(1, 2))
    infes = UInt8[]
    for i in eachindex(items)
        append!(infes, avif_fullbox("infe", 2, 0, vcat(avif_be(i, 2), avif_be(0, 2), codeunits("av01"), UInt8[0])))
    end
    iinf = avif_fullbox("iinf", 0, 0, vcat(avif_be(length(items), 2), infes))
    # properties: ispe, then per item pixi and av1C (and colr / auxC)
    props = Vector{UInt8}[avif_fullbox("ispe", 0, 0, vcat(avif_be(W, 4), avif_be(H, 4)))]
    assoc = Vector{Vector{UInt8}}()
    for (obus, seq, profile, mono, ss, isalpha, mc, depth) in items
        a = UInt8[0x01]                                    # ispe
        nch = mono ? 1 : 3
        push!(props, avif_fullbox("pixi", 0, 0, vcat(UInt8[nch], fill(UInt8(depth), nch))))
        push!(a, length(props))
        push!(props, avif_av1c(seq, profile, mono, ss, depth, W, H))
        push!(a, 0x80 | length(props))
        if isalpha
            push!(props, avif_fullbox("auxC", 0, 0, vcat(codeunits("urn:mpeg:mpegB:cicp:systems:auxiliary:alpha"), UInt8[0])))
            push!(a, 0x80 | length(props))
        else
            push!(props, avif_box("colr", vcat(codeunits("nclx"), avif_be(1, 2), avif_be(13, 2), avif_be(mc, 2), UInt8[0x80])))
            push!(a, length(props))
        end
        push!(assoc, a)
    end
    ipco = avif_box("ipco", reduce(vcat, props))
    ipmap = avif_be(length(items), 4)
    for (i, a) in enumerate(assoc)
        append!(ipmap, avif_be(i, 2), UInt8[length(a)], a)
    end
    iprp = avif_box("iprp", vcat(ipco, avif_fullbox("ipma", 0, 0, ipmap)))
    iref = length(items) > 1 ? avif_fullbox("iref", 0, 0, avif_box("auxl", vcat(avif_be(2, 2), avif_be(1, 2), avif_be(1, 2)))) : UInt8[]
    build(offsets) = begin
        locs = avif_be(length(items), 2)
        for (i, it) in enumerate(items)
            append!(locs, avif_be(i, 2), avif_be(0, 2), avif_be(1, 2), avif_be(offsets[i], 4), avif_be(length(it[1]), 4))
        end
        iloc = avif_fullbox("iloc", 0, 0, vcat(UInt8[0x44, 0x00], locs))
        avif_fullbox("meta", 0, 0, vcat(hdlr, pitm, iloc, iinf, iref, iprp))
    end
    meta = build(zeros(Int, length(items)))
    mdatStart = length(ftyp) + length(meta) + length(moov(nothing, 0)) + 8
    pos = mdatStart
    offsets = Int[]
    for it in items
        push!(offsets, pos)
        pos += length(it[1])
    end
    meta = build(offsets)
    payload = reduce(vcat, [it[1] for it in items])
    mdat = vcat(avif_be(8 + length(payload) + extra, 4), codeunits("mdat"), payload)
    vcat(ftyp, meta, moov(offsets, mdatStart), mdat)
end

"""
    save_as_avif_animated(frames, durations; loop = 0, quality = 80, lossless = false, depth = 8, speed = 6) -> Vector{UInt8}

An AVIF image sequence (avis) of the frames (the first one's size), each shown for its duration in milliseconds, every
frame an AV1 inter frame from the one before (a key frame for the first, and when the picture changes a lot), with an
alpha track when any frame has transparency; `loop` is the loop count as WebP's (0:
forever, else how many times the sequence plays). The first frame is also the file's primary item, for readers of still
AVIF.
"""
function save_as_avif_animated(frames::Vector{Raster}, durations::Vector{Int}; loop::Integer = 0, quality::Integer = 80,
                               lossless::Bool = false, speed::Integer = 6, depth::Integer = 8)
    isempty(frames) && throw(ArgumentError("an animated AVIF needs a frame"))
    length(durations) == length(frames) || throw(ArgumentError("one duration per frame"))
    W, H = frames[1].width, frames[1].height
    (W <= 65536 && H <= 65536) || throw(ArgumentError("AVIF images are at most 65536×65536"))
    grey = frames[1].channels <= 2
    alpha = any(f -> has_alpha(f) && any(i -> f.data[i] != 0xff, f.channels:f.channels:length(f.data)), frames)
    # (each frame an inter frame from the one before when it's close enough: decoders of the colour and the alpha
    # hold the frames as readers will see them)
    decs = AV1Decoder[AV1Decoder(), AV1Decoder()]
    encoded = map(enumerate(frames)) do (k, f)
        (f.width, f.height) == (W, H) || (f = resize(f, (W, H)))
        grey && f.channels > 2 && (f = convert_channels(f, has_alpha(f) ? 2 : 1))
        !grey && f.channels <= 2 && (f = convert_channels(f, has_alpha(f) ? 4 : 3))
        enc = avif_encode_raster(f, alpha; quality, lossless, still = false, speed, depth, refs = k == 1 ? nothing : decs)
        if k < length(frames)
            for (t, item) in enumerate(enc)
                av1_decode_obus!(decs[t], item[1], AV1Picture[])
            end
        end
        enc
    end
    ntracks = length(encoded[1])
    durs = [max(Int(x), 1) for x in durations]
    total = sum(durs)
    ftyp = avif_box("ftyp", vcat(codeunits("avis"), avif_be(0, 4), codeunits("avifavismsf1iso8mif1miaf")))
    # the samples: the first frame's are the items' data, at the start of mdat; the rest follow, track by track
    rest = [reduce(vcat, [encoded[k][t][1] for k in 2:length(encoded)]; init = UInt8[]) for t in 1:ntracks]
    moov = (offsets, mdatStart) -> begin
        firsts = offsets === nothing ? zeros(Int, ntracks) : offsets
        restStart = mdatStart + sum(length(encoded[1][t][1]) for t in 1:ntracks)
        traks = UInt8[]
        for t in 1:ntracks
            sizes = [length(encoded[k][t][1]) for k in eachindex(encoded)]
            # chunk 1: the first sample (the item's data); chunk 2: the others, after every track's first samples
            chunk2 = restStart + sum(length(rest[u]) for u in 1:(t - 1); init = 0)
            keys = [encoded[k][t][9] for k in eachindex(encoded)]
            append!(traks, avif_trak(t, encoded[1][t], W, H, sizes, durs, firsts[t], chunk2, total, loop, keys))
        end
        matrix = vcat(avif_be(0x00010000, 4), zeros(UInt8, 12), avif_be(0x00010000, 4), zeros(UInt8, 12), avif_be(0x40000000, 4))
        mvhd = avif_fullbox("mvhd", 0, 0, vcat(zeros(UInt8, 8), avif_be(1000, 4), avif_be(loop == 0 ? 0xffffffff : total * loop, 4),
                                                avif_be(0x00010000, 4), avif_be(0x0100, 2), zeros(UInt8, 10), matrix,
                                                zeros(UInt8, 24), avif_be(ntracks + 1, 4)))
        avif_box("moov", vcat(mvhd, traks))
    end
    tail = reduce(vcat, rest)
    vcat(avif_container(encoded[1], W, H, ftyp, moov, length(tail)), tail)
end

"A trak box of an image sequence: track `id`'s samples (the encodings' first in chunk 1, the others in chunk 2)."
function avif_trak(id::Int, enc, W::Int, H::Int, sizes::Vector{Int}, durs::Vector{Int}, chunk1::Int, chunk2::Int,
                   total::Int, loop::Integer, keys::Vector{Bool})
    _, seq, profile, mono, ss, isalpha, mc, depth = enc
    matrix = vcat(avif_be(0x00010000, 4), zeros(UInt8, 12), avif_be(0x00010000, 4), zeros(UInt8, 12), avif_be(0x40000000, 4))
    tdur = loop == 0 ? 0xffffffff : total * loop
    tkhd = avif_fullbox("tkhd", 0, 3, vcat(zeros(UInt8, 8), avif_be(id, 4), zeros(UInt8, 4), avif_be(tdur, 4), zeros(UInt8, 16),
                                         matrix, avif_be(W << 16, 4), avif_be(H << 16, 4)))
    # the edit list repeats the sequence (flags 1) until the track's duration
    elst = avif_fullbox("elst", 0, 1, vcat(avif_be(1, 4), avif_be(total, 4), avif_be(0, 4), avif_be(1, 2), avif_be(0, 2)))
    edts = avif_box("edts", elst)
    tref = isalpha ? avif_box("tref", avif_box("auxl", avif_be(1, 4))) : UInt8[]
    mdhd = avif_fullbox("mdhd", 0, 0, vcat(zeros(UInt8, 8), avif_be(1000, 4), avif_be(total, 4), avif_be(0x55c4, 2), zeros(UInt8, 2)))
    hdlr = avif_fullbox("hdlr", 0, 0, vcat(avif_be(0, 4), codeunits(isalpha ? "auxv" : "pict"), zeros(UInt8, 12), UInt8[0]))
    vmhd = avif_fullbox("vmhd", 0, 1, zeros(UInt8, 8))
    dinf = avif_box("dinf", avif_fullbox("dref", 0, 0, vcat(avif_be(1, 4), avif_fullbox("url ", 0, 1, UInt8[]))))
    boxes = avif_av1c(seq, profile, mono, ss, depth, W, H)
    if isalpha
        append!(boxes, avif_fullbox("auxi", 0, 0, vcat(codeunits("urn:mpeg:mpegB:cicp:systems:auxiliary:alpha"), UInt8[0])))
    else
        append!(boxes, avif_box("colr", vcat(codeunits("nclx"), avif_be(1, 2), avif_be(13, 2), avif_be(mc, 2), UInt8[0x80])))
    end
    # every reference picture intra, intra prediction used, no references; or with inter frames, one reference
    append!(boxes, avif_fullbox("ccst", 0, 0, UInt8[all(keys) ? 0xc0 : 0x44, 0, 0, 0]))
    entry = vcat(zeros(UInt8, 6), avif_be(1, 2), zeros(UInt8, 16), avif_be(W, 2), avif_be(H, 2), avif_be(0x00480000, 4),
                 avif_be(0x00480000, 4), zeros(UInt8, 4), avif_be(1, 2), zeros(UInt8, 32), avif_be(0x18, 2), avif_be(0xffff, 2), boxes)
    stsd = avif_fullbox("stsd", 0, 0, vcat(avif_be(1, 4), avif_box("av01", entry)))
    runs = Tuple{Int,Int}[]
    for x in durs
        (!isempty(runs) && runs[end][2] == x) ? (runs[end] = (runs[end][1] + 1, x)) : push!(runs, (1, x))
    end
    stts = avif_fullbox("stts", 0, 0, vcat(avif_be(length(runs), 4), reduce(vcat, [vcat(avif_be(n, 4), avif_be(x, 4)) for (n, x) in runs])))
    n = length(sizes)
    stsc = avif_fullbox("stsc", 0, 0, n == 1 ? vcat(avif_be(1, 4), avif_be(1, 4), avif_be(1, 4), avif_be(1, 4)) :
                                      vcat(avif_be(2, 4), avif_be(1, 4), avif_be(1, 4), avif_be(1, 4),
                                           avif_be(2, 4), avif_be(n - 1, 4), avif_be(1, 4)))
    stsz = avif_fullbox("stsz", 0, 0, vcat(avif_be(0, 4), avif_be(n, 4), reduce(vcat, [avif_be(x, 4) for x in sizes])))
    stco = avif_fullbox("stco", 0, 0, n == 1 ? vcat(avif_be(1, 4), avif_be(chunk1, 4)) :
                                      vcat(avif_be(2, 4), avif_be(chunk1, 4), avif_be(chunk2, 4)))
    # (the sync samples, when not all are: the key frames)
    stss = all(keys) ? UInt8[] : avif_fullbox("stss", 0, 0, vcat(avif_be(count(keys), 4),
                                                                 reduce(vcat, [avif_be(i, 4) for i in findall(keys)])))
    stbl = avif_box("stbl", vcat(stsd, stts, stss, stsc, stsz, stco))
    mdia = avif_box("mdia", vcat(mdhd, hdlr, avif_box("minf", vcat(vmhd, dinf, stbl))))
    avif_box("trak", vcat(tkhd, tref, edts, mdia))
end

# --- image sequences ---------------------------------------------------------------------------------------------------

"An image sequence's colour track (the first pict track that isn't an alpha track), or nothing."
function avif_color_track(f::AvifFile)
    for t in f.tracks
        (t.handler == "pict" || t.handler == "vide") && t.auxl == 0 && !isempty(t.samples) && return t
    end
    nothing
end

"The pictures of a track's first `limit` samples (the configOBUs of its av1C, then each sample's OBUs)."
function avif_track_pictures(f::AvifFile, t::AvifTrack; limit::Int = typemax(Int))
    n = min(limit, length(t.samples))
    av1_decode_sequence(t.av1c[5:end], [f.data[t.samples[i]] for i in 1:n]; limit = n)
end

"""
    decode_avif_frames(bytes) -> (frames, durations, loop)

Every frame of an AVIF image sequence (avis) as 8-bit RGB(A) rasters, each frame's duration in milliseconds, and the
loop count as WebP's (0: forever, else how many times it plays). A still AVIF is one frame.
"""
function decode_avif_frames(b::Vector{UInt8}; limit::Int = typemax(Int), file::Union{Nothing,AvifFile} = nothing)
    f = file === nothing ? avif_parse(b) : file
    t = avif_color_track(f)
    t === nothing && return Raster[decode_avif(b)], [0], 0
    pics = avif_track_pictures(f, t; limit)
    alpha = nothing
    for a in f.tracks
        if a.auxl == t.id && a.handler == "auxv" && !isempty(a.samples)
            alpha = avif_track_pictures(f, a; limit)
            break
        end
    end
    frames = Raster[]
    for (i, pic) in enumerate(pics)
        data, ch = avif_yuv_to_rgb(pic, pic.matrix_coefficients, pic.color_range == 1)
        w, h = pic.width, pic.height
        if alpha !== nothing && i <= length(alpha)
            a8 = avif_alpha8(alpha[i], alpha[i].color_range == 1, w, h)
            out = Vector{UInt8}(undef, w * h * (ch + 1))
            @inbounds for k in 0:(w * h - 1)
                for c in 1:ch
                    out[k*(ch+1)+c] = data[k*ch+c]
                end
                out[k*(ch+1)+ch+1] = a8[k+1]
            end
            data = out
            ch += 1
        end
        push!(frames, Raster(w, h, ch, data; format = :avif, frames = length(t.samples)))
    end
    durations = [round(Int, 1000 * t.durations[i] / max(t.timescale, 1)) for i in eachindex(frames)]
    loop = t.repetition < 0 ? 0 : t.repetition + 1
    frames, durations, loop
end
