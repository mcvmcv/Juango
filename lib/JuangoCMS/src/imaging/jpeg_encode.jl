# JPEG encoding (baseline or progressive, with optimised Huffman tables) -------------------------------

const STD_LUMINANCE_QT = (16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56,
    14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99)
const STD_CHROMINANCE_QT = (17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99)

# The IJG scaling of a standard table (natural order) for a quality of 1-100.
function scaled_qt(base, quality::Int)
    q = clamp(quality, 1, 100)
    scale = q < 50 ? 5000 ÷ q : 200 - 2q
    Int[clamp((b * scale + 50) ÷ 100, 1, 255) for b in base]
end

struct EncComponent
    id::Int
    h::Int
    v::Int
    tq::Int
    bpl::Int
    bpc::Int
    bplpad::Int
    bpcpad::Int
    coeffs::Vector{Int16}       # quantised, natural order, 64 per block
end

# Forward DCT and quantisation of a plane (`pw`×`ph`, already padded to whole blocks).
function encode_plane(plane::Vector{Float32}, pw::Int, ph::Int, qt::Vector{Int})
    bw = pw ÷ 8; bh = ph ÷ 8
    coeffs = Vector{Int16}(undef, 64 * bw * bh)
    C = IDCT_C
    f = zeros(Float64, 64); G = zeros(Float64, 64)
    @inbounds for br in 0:(bh - 1), bc in 0:(bw - 1)
        for y in 0:7, x in 0:7
            f[y*8+x+1] = Float64(plane[(br*8+y)*pw+bc*8+x+1]) - 128.0
        end
        # G[y, u] = Σx f[y, x] C[x, u]
        for y in 0:7, u in 0:7
            s = 0.0
            for x in 0:7
                s += f[y*8+x+1] * C[x+1, u+1]
            end
            G[y*8+u+1] = s
        end
        off = 64 * (br * bw + bc)
        for v in 0:7, u in 0:7
            s = 0.0
            for y in 0:7
                s += C[y+1, v+1] * G[y*8+u+1]
            end
            coeffs[off+v*8+u+1] = Int16(round(Int, s / qt[v*8+u+1]))
        end
    end
    coeffs
end

# A plane of `pw`×`ph` samples from `get(x, y)` over the w×h image, repeating the edges.
function padded_plane(get, w::Int, h::Int, pw::Int, ph::Int)
    p = Vector{Float32}(undef, pw * ph)
    @inbounds for y in 0:(ph - 1), x in 0:(pw - 1)
        p[y*pw+x+1] = get(min(x, w - 1), min(y, h - 1))
    end
    p
end

function jpeg_components(r::Raster, quality::Int)
    grey = r.channels <= 2
    img = convert_channels(r, grey ? 1 : 3)
    W, H = img.width, img.height
    d = img.data
    qy = scaled_qt(STD_LUMINANCE_QT, quality)
    qc = scaled_qt(STD_CHROMINANCE_QT, quality)
    if grey
        mx = cld(W, 8); my = cld(H, 8)
        plane = padded_plane((x, y) -> Float32(d[y*W+x+1]), W, H, mx * 8, my * 8)
        comps = [EncComponent(1, 1, 1, 0, mx, my, mx, my, encode_plane(plane, mx * 8, my * 8, qy))]
        return comps, [qy], (1, 1, mx, my)
    end
    n = W * H
    Y = Vector{Float32}(undef, n); Cb = Vector{Float32}(undef, n); Cr = Vector{Float32}(undef, n)
    @inbounds for i in 0:(n - 1)
        R = Float32(d[3i+1]); G = Float32(d[3i+2]); B = Float32(d[3i+3])
        Y[i+1] = 0.299f0 * R + 0.587f0 * G + 0.114f0 * B
        Cb[i+1] = -0.168736f0 * R - 0.331264f0 * G + 0.5f0 * B + 128f0
        Cr[i+1] = 0.5f0 * R - 0.418688f0 * G - 0.081312f0 * B + 128f0
    end
    mx = cld(W, 16); my = cld(H, 16)
    yplane = padded_plane((x, y) -> Y[y*W+x+1], W, H, mx * 16, my * 16)
    # chroma: 2×2 averages over the image (half size, rounded up), then padded
    cw = cld(W, 2); ch = cld(H, 2)
    avg(P) = (x, y) -> begin
        x0 = 2x; y0 = 2y; x1 = min(x0 + 1, W - 1); y1 = min(y0 + 1, H - 1)
        (P[y0*W+x0+1] + P[y0*W+x1+1] + P[y1*W+x0+1] + P[y1*W+x1+1]) / 4f0
    end
    cbplane = padded_plane(avg(Cb), cw, ch, mx * 8, my * 8)
    crplane = padded_plane(avg(Cr), cw, ch, mx * 8, my * 8)
    comps = [EncComponent(1, 2, 2, 0, cld(W, 8), cld(H, 8), 2mx, 2my, encode_plane(yplane, mx * 16, my * 16, qy)),
             EncComponent(2, 1, 1, 1, cld(cw, 8), cld(ch, 8), mx, my, encode_plane(cbplane, mx * 8, my * 8, qc)),
             EncComponent(3, 1, 1, 1, cld(cw, 8), cld(ch, 8), mx, my, encode_plane(crplane, mx * 8, my * 8, qc))]
    return comps, [qy, qc], (2, 2, mx, my)
end

mutable struct JWriter
    out::IOBuffer
    bitbuf::UInt64
    nbits::Int
    counting::Bool
    freqs::Vector{Vector{Int}}                  # by table slot
    codes::Vector{Vector{UInt16}}
    sizes::Vector{Vector{UInt8}}
end
JWriter(nslots::Int) = JWriter(IOBuffer(), 0, 0, true, [zeros(Int, 256) for _ in 1:nslots],
                               [zeros(UInt16, 256) for _ in 1:nslots], [zeros(UInt8, 256) for _ in 1:nslots])

@inline function putbits!(w::JWriter, v::Int, n::Int)
    n == 0 && return
    w.bitbuf = (w.bitbuf << n) | ((v % UInt64) & ((UInt64(1) << n) - 1))
    w.nbits += n
    while w.nbits >= 8
        byte = UInt8((w.bitbuf >> (w.nbits - 8)) & 0xff)
        write(w.out, byte)
        byte == 0xff && write(w.out, 0x00)
        w.nbits -= 8
    end
end
function flushbits!(w::JWriter)
    w.counting && return
    w.nbits > 0 && putbits!(w, (1 << (8 - w.nbits)) - 1, 8 - w.nbits)
    w.bitbuf = 0
end
@inline function sym!(w::JWriter, slot::Int, s::Integer)
    if w.counting
        @inbounds w.freqs[slot][s+1] += 1
    else
        sz = @inbounds w.sizes[slot][s+1]
        sz == 0 && error("JPEG encoder: symbol $s has no code")
        putbits!(w, Int(w.codes[slot][s+1]), Int(sz))
    end
end
@inline bits!(w::JWriter, v::Int, n::Int) = w.counting || putbits!(w, v, n)

@inline bitlen(v::Int) = v == 0 ? 0 : 64 - leading_zeros(abs(v))
@inline magnitude_bits(v::Int, n::Int) = v < 0 ? v - 1 : v

# The optimal code lengths for the frequencies (JPEG Annex K.2), as (bits[1..16], symbols).
function optimal_table(freq::Vector{Int})
    f = vcat(freq, 1)                           # a reserved symbol, so no code is all ones
    codesize = zeros(Int, 257); others = fill(-1, 257)
    while true
        v1 = -1; v2 = -1
        for i in 1:257
            f[i] == 0 && continue
            if v1 == -1 || f[i] <= f[v1]
                v1 = i
            end
        end
        for i in 1:257
            (f[i] == 0 || i == v1) && continue
            if v2 == -1 || f[i] <= f[v2]
                v2 = i
            end
        end
        v2 == -1 && break
        f[v1] += f[v2]; f[v2] = 0
        codesize[v1] += 1
        while others[v1] >= 0
            v1 = others[v1]; codesize[v1] += 1
        end
        others[v1] = v2
        codesize[v2] += 1
        while others[v2] >= 0
            v2 = others[v2]; codesize[v2] += 1
        end
    end
    bits = zeros(Int, 33)
    for i in 1:257
        codesize[i] > 0 && (bits[codesize[i]] += 1)
    end
    for i in 32:-1:17
        while bits[i] > 0
            j = i - 2
            while bits[j] == 0
                j -= 1
            end
            bits[i] -= 2; bits[i-1] += 1; bits[j+1] += 2; bits[j] -= 1
        end
    end
    i = 16
    while i > 0 && bits[i] == 0
        i -= 1
    end
    i > 0 && (bits[i] -= 1)                     # drop the reserved symbol
    syms = UInt8[]
    for len in 1:32, s in 1:256
        codesize[s] == len && push!(syms, UInt8(s - 1))
    end
    bits[1:16], syms
end

function set_codes!(w::JWriter, slot::Int, bits::Vector{Int}, syms::Vector{UInt8})
    fill!(w.sizes[slot], 0x00)
    code = 0; k = 1
    for len in 1:16
        for _ in 1:bits[len]
            s = Int(syms[k]) + 1
            w.codes[slot][s] = UInt16(code); w.sizes[slot][s] = UInt8(len)
            code += 1; k += 1
        end
        code <<= 1
    end
end

function encode_dc!(w::JWriter, slot::Int, c::EncComponent, off::Int, pred::Vector{Int}, ci::Int)
    v = Int(c.coeffs[off+1])
    diff = v - pred[ci]
    pred[ci] = v
    n = bitlen(diff)
    sym!(w, slot, n)
    n > 0 && bits!(w, magnitude_bits(diff, n), n)
end

function encode_ac_baseline!(w::JWriter, slot::Int, c::EncComponent, off::Int)
    r = 0
    @inbounds for k in 1:63
        v = Int(c.coeffs[off+ZIGZAG[k+1]+1])
        if v == 0
            r += 1
            continue
        end
        while r > 15
            sym!(w, slot, 0xf0); r -= 16
        end
        n = bitlen(v)
        sym!(w, slot, (r << 4) | n)
        bits!(w, magnitude_bits(v, n), n)
        r = 0
    end
    r > 0 && sym!(w, slot, 0x00)
end

function emit_eobrun!(w::JWriter, slot::Int, eob::Base.RefValue{Int})
    eob[] == 0 && return
    n = 63 - leading_zeros(eob[])               # floor(log2)
    sym!(w, slot, n << 4)
    n > 0 && bits!(w, eob[], n)
    eob[] = 0
end

function encode_ac_first!(w::JWriter, slot::Int, c::EncComponent, off::Int, ss::Int, se::Int, eob::Base.RefValue{Int})
    r = 0
    @inbounds for k in ss:se
        v = Int(c.coeffs[off+ZIGZAG[k+1]+1])
        if v == 0
            r += 1
            continue
        end
        emit_eobrun!(w, slot, eob)
        while r > 15
            sym!(w, slot, 0xf0); r -= 16
        end
        n = bitlen(v)
        sym!(w, slot, (r << 4) | n)
        bits!(w, magnitude_bits(v, n), n)
        r = 0
    end
    if r > 0
        eob[] += 1
        eob[] == 0x7fff && emit_eobrun!(w, slot, eob)
    end
end

# One pass over a scan: `kind` is :baseline, :dc or :ac.
function encode_scan_pass!(w::JWriter, comps::Vector{EncComponent}, scan::Vector{Int}, kind::Symbol,
                           ss::Int, se::Int, mcus::Tuple, dcslots, acslots)
    pred = zeros(Int, length(comps))
    eob = Ref(0)
    if length(scan) == 1 && kind === :ac
        ci = scan[1]; c = comps[ci]
        for row in 0:(c.bpc - 1), col in 0:(c.bpl - 1)
            encode_ac_first!(w, acslots[ci], c, 64 * (row * c.bplpad + col), ss, se, eob)
        end
        emit_eobrun!(w, acslots[ci], eob)
    else
        _, _, mx, my = mcus
        for mrow in 0:(my - 1), mcol in 0:(mx - 1), ci in scan
            c = comps[ci]
            for v in 0:(c.v - 1), h in 0:(c.h - 1)
                off = 64 * ((mrow * c.v + v) * c.bplpad + mcol * c.h + h)
                encode_dc!(w, dcslots[ci], c, off, pred, ci)
                kind === :baseline && encode_ac_baseline!(w, acslots[ci], c, off)
            end
        end
    end
    flushbits!(w)
end

function write_marker(io::IO, marker::UInt8, payload::Vector{UInt8})
    write(io, 0xff, marker, hton(UInt16(length(payload) + 2)), payload)
end

"""
    save_as_jpeg(img; quality=85, progressive=false, optimize=true) -> Vector{UInt8}

Encode as a JFIF JPEG: grey images as one component, others as YCbCr with 4:2:0 chroma. Alpha is
dropped (composite onto a background first). Huffman tables are always optimised for the image;
`progressive` writes a DC scan and then spectral-selection AC scans.
"""
function save_as_jpeg(r::Raster; quality::Integer = 85, progressive::Bool = false, optimize::Bool = true)
    comps, qts, mcus = jpeg_components(r, Int(quality))
    nc = length(comps)
    out = IOBuffer()
    write(out, 0xff, 0xd8)
    write_marker(out, 0xe0, UInt8[b"JFIF\0"..., 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00])
    for (i, q) in enumerate(qts)
        write_marker(out, 0xdb, UInt8[UInt8(i - 1); UInt8[q[ZIGZAG[k+1]+1] for k in 0:63]])
    end
    sof = IOBuffer()
    write(sof, 0x08, hton(UInt16(r.height)), hton(UInt16(r.width)), UInt8(nc))
    for c in comps
        write(sof, UInt8(c.id), UInt8((c.h << 4) | c.v), UInt8(c.tq))
    end
    write_marker(out, progressive ? 0xc2 : 0xc0, take!(sof))
    # Table slots: 1, 2 = DC luma, chroma; 3, 4 = AC luma, chroma
    dcslots = [c.tq == 0 ? 1 : 2 for c in comps]
    acslots = [c.tq == 0 ? 3 : 4 for c in comps]
    scans = if !progressive
        [(collect(1:nc), :baseline, 0, 63)]
    else
        s = Tuple{Vector{Int},Symbol,Int,Int}[(collect(1:nc), :dc, 0, 0)]
        push!(s, ([1], :ac, 1, 5), ([1], :ac, 6, 63))
        for ci in 2:nc
            push!(s, ([ci], :ac, 1, 63))
        end
        s
    end
    for (scan, kind, ss, se) in scans
        w = JWriter(4)
        encode_scan_pass!(w, comps, scan, kind, ss, se, mcus, dcslots, acslots)
        # Huffman tables for this scan, from its statistics
        dht = IOBuffer()
        slots = kind === :ac ? unique(acslots[scan]) :
                kind === :dc ? unique(dcslots[scan]) : unique(vcat(dcslots[scan], acslots[scan]))
        for slot in slots
            bits, syms = optimal_table(w.freqs[slot])
            set_codes!(w, slot, bits, syms)
            write(dht, UInt8((slot >= 3 ? 0x10 : 0x00) | ((slot - 1) % 2)), UInt8.(bits), syms)
        end
        write_marker(out, 0xc4, take!(dht))
        sos = IOBuffer()
        write(sos, UInt8(length(scan)))
        for ci in scan
            write(sos, UInt8(comps[ci].id), UInt8(((dcslots[ci] - 1) << 4) | (acslots[ci] - 3)))
        end
        write(sos, UInt8(ss), UInt8(se), 0x00)
        write_marker(out, 0xda, take!(sos))
        w.counting = false
        w.out = out
        encode_scan_pass!(w, comps, scan, kind, ss, se, mcus, dcslots, acslots)
    end
    write(out, 0xff, 0xd9)
    take!(out)
end
