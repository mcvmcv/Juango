# JPEG decoding (baseline, extended and progressive Huffman) -------------------------------------------

# The natural (row-major) index of each zigzag position.
const ZIGZAG = (0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27,
    20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45,
    38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63)

struct HuffTable
    maxcode::Vector{Int}     # by code length 1..16; -1 when there are no codes of that length
    mincode::Vector{Int}
    valptr::Vector{Int}
    vals::Vector{UInt8}
    fast::Vector{UInt16}     # 9-bit lookahead: (length << 8) | symbol, or 0
end

function HuffTable(counts::AbstractVector{<:Integer}, vals::Vector{UInt8})
    maxcode = fill(-1, 17); mincode = zeros(Int, 16); valptr = zeros(Int, 16)
    code = 0; k = 0
    fast = zeros(UInt16, 512)
    for l in 1:16
        n = Int(counts[l])
        valptr[l] = k
        mincode[l] = code
        for j in 0:(n - 1)
            if l <= 9
                c = (code + j) << (9 - l)
                for f in 0:((1 << (9 - l)) - 1)
                    fast[c+f+1] = UInt16((l << 8) | vals[k+j+1])
                end
            end
        end
        code += n; k += n
        maxcode[l] = n > 0 ? code - 1 : -1
        code <<= 1
    end
    maxcode[17] = typemax(Int)
    HuffTable(maxcode, mincode, valptr, vals, fast)
end

mutable struct BitReader
    data::Vector{UInt8}
    pos::Int
    buf::UInt64
    nbits::Int
end

# Top the buffer up to at least 25 bits, unstuffing 0xFF00 and padding with zeros at a marker.
@inline function fill_bits!(br::BitReader)
    d = br.data
    @inbounds while br.nbits <= 56
        byte = 0x00
        if br.pos <= length(d)
            byte = d[br.pos]
            if byte == 0xff
                nxt = br.pos < length(d) ? d[br.pos+1] : 0xd9
                if nxt == 0x00
                    br.pos += 2
                else
                    byte = 0x00                     # a marker: don't consume it
                end
            else
                br.pos += 1
            end
        end
        br.buf |= UInt64(byte) << (56 - br.nbits)
        br.nbits += 8
    end
end

@inline function peek_bits(br::BitReader, n::Int)
    br.nbits < n && fill_bits!(br)
    return Int(br.buf >> (64 - n))
end
@inline function skip_bits!(br::BitReader, n::Int)
    br.buf <<= n
    br.nbits -= n
end
@inline function read_bits(br::BitReader, n::Int)
    n == 0 && return 0
    v = peek_bits(br, n)
    skip_bits!(br, n)
    return v
end
@inline read_bit(br::BitReader) = read_bits(br, 1)

@inline function decode_huffman(br::BitReader, t::HuffTable)
    look = peek_bits(br, 16)
    f = t.fast[(look >> 7) + 1]
    if f != 0
        skip_bits!(br, Int(f >> 8))
        return Int(f & 0xff)
    end
    code = look >> 15
    l = 1
    @inbounds while code > t.maxcode[l]
        l += 1
        l > 16 && throw(ImageDecodeError("JPEG Huffman code is invalid"))
        code = look >> (16 - l)
    end
    skip_bits!(br, l)
    return Int(t.vals[t.valptr[l] + code - t.mincode[l] + 1])
end

@inline function extend(v::Int, n::Int)
    n == 0 && return 0
    return v < (1 << (n - 1)) ? v - (1 << n) + 1 : v
end
@inline receive_extend(br::BitReader, n::Int) = extend(read_bits(br, n), n)

mutable struct JComponent
    id::Int
    h::Int
    v::Int
    tq::Int
    bpl::Int            # blocks per line that hold image data
    bpc::Int            # blocks per column that hold image data
    bplpad::Int         # blocks per line, padded to whole MCUs
    bpcpad::Int
    coeffs::Vector{Int16}
    dc::Union{Nothing,HuffTable}
    ac::Union{Nothing,HuffTable}
    pred::Int
end

mutable struct JFrame
    progressive::Bool
    width::Int
    height::Int
    hmax::Int
    vmax::Int
    mcusx::Int
    mcusy::Int
    comps::Vector{JComponent}
end

mutable struct ScanState
    eobrun::Int
    acstate::Int
    acnext::Int
end

function decode_block_baseline!(br, c::JComponent, off::Int)
    t = decode_huffman(br, c.dc)
    c.pred += t == 0 ? 0 : receive_extend(br, t)
    co = c.coeffs
    @inbounds co[off+1] = c.pred
    k = 1
    @inbounds while k < 64
        rs = decode_huffman(br, c.ac)
        s = rs & 15; r = rs >> 4
        if s == 0
            r < 15 && break
            k += 16
            continue
        end
        k += r
        k > 63 && break
        co[off+ZIGZAG[k+1]+1] = receive_extend(br, s)
        k += 1
    end
end

function decode_dc_first!(br, c::JComponent, off::Int, al::Int)
    t = decode_huffman(br, c.dc)
    c.pred += (t == 0 ? 0 : receive_extend(br, t)) << al
    @inbounds c.coeffs[off+1] = c.pred
end

function decode_dc_successive!(br, c::JComponent, off::Int, al::Int)
    read_bit(br) == 1 && @inbounds(c.coeffs[off+1] |= Int16(1 << al))
end

function decode_ac_first!(br, c::JComponent, off::Int, ss::Int, se::Int, al::Int, st::ScanState)
    if st.eobrun > 0
        st.eobrun -= 1
        return
    end
    k = ss
    co = c.coeffs
    @inbounds while k <= se
        rs = decode_huffman(br, c.ac)
        s = rs & 15; r = rs >> 4
        if s == 0
            if r < 15
                st.eobrun = read_bits(br, r) + (1 << r) - 1
                break
            end
            k += 16
            continue
        end
        k += r
        k > 63 && break
        co[off+ZIGZAG[k+1]+1] = receive_extend(br, s) * (1 << al)
        k += 1
    end
end

function decode_ac_successive!(br, c::JComponent, off::Int, ss::Int, se::Int, al::Int, st::ScanState)
    k = ss
    r = 0
    co = c.coeffs
    p1 = 1 << al
    @inbounds while k <= se
        z = off + ZIGZAG[k+1] + 1
        cur = co[z]
        sgn = cur < 0 ? -1 : 1
        if st.acstate == 0
            rs = decode_huffman(br, c.ac)
            s = rs & 15; r = rs >> 4
            if s == 0
                if r < 15
                    st.eobrun = read_bits(br, r) + (1 << r)
                    st.acstate = 4
                else
                    r = 16
                    st.acstate = 1
                end
            else
                s == 1 || throw(ImageDecodeError("JPEG progressive AC refinement is invalid"))
                st.acnext = receive_extend(br, s)
                st.acstate = r != 0 ? 2 : 3
            end
            continue
        elseif st.acstate == 1 || st.acstate == 2
            if cur != 0
                co[z] = cur + sgn * (read_bit(br) << al)
            else
                r -= 1
                r == 0 && (st.acstate = st.acstate == 2 ? 3 : 0)
            end
        elseif st.acstate == 3
            if cur != 0
                co[z] = cur + sgn * (read_bit(br) << al)
            else
                co[z] = st.acnext * p1
                st.acstate = 0
            end
        elseif st.acstate == 4
            cur != 0 && (co[z] = cur + sgn * (read_bit(br) << al))
        end
        k += 1
    end
    if st.acstate == 4
        st.eobrun -= 1
        st.eobrun == 0 && (st.acstate = 0)
    end
end

@inline function decode_block!(mode::Int, br::BitReader, c::JComponent, off::Int, ss::Int, se::Int, al::Int, st::ScanState)
    mode == 0 ? decode_block_baseline!(br, c, off) :
    mode == 1 ? decode_dc_first!(br, c, off, al) :
    mode == 2 ? decode_dc_successive!(br, c, off, al) :
    mode == 3 ? decode_ac_first!(br, c, off, ss, se, al, st) : decode_ac_successive!(br, c, off, ss, se, al, st)
    nothing
end

# Move past a restart marker (and any junk before it), resetting the bit reader.
function next_restart!(br::BitReader)
    br.buf = 0; br.nbits = 0
    d = br.data
    while br.pos < length(d)
        if d[br.pos] == 0xff && 0xd0 <= d[br.pos+1] <= 0xd7
            br.pos += 2
            return true
        elseif d[br.pos] == 0xff && d[br.pos+1] != 0x00 && d[br.pos+1] != 0xff
            return false                            # another marker: the scan ended early
        end
        br.pos += 1
    end
    return false
end

function decode_scan!(data::Vector{UInt8}, pos::Int, fr::JFrame, comps::Vector{JComponent},
                      restart::Int, ss::Int, se::Int, ah::Int, al::Int)
    br = BitReader(data, pos, 0, 0)
    st = ScanState(0, 0, 0)
    for c in comps
        c.pred = 0
    end
    mode = !fr.progressive ? 0 : ss == 0 ? (ah == 0 ? 1 : 2) : (ah == 0 ? 3 : 4)
    if length(comps) == 1
        c = comps[1]
        total = c.bpl * c.bpc
        for m in 0:(total - 1)
            if restart > 0 && m > 0 && m % restart == 0
                next_restart!(br) || break
                c.pred = 0; st.eobrun = 0; st.acstate = 0
            end
            row, col = divrem(m, c.bpl)
            decode_block!(mode, br, c, 64 * (row * c.bplpad + col), ss, se, al, st)
        end
    else
        total = fr.mcusx * fr.mcusy
        for m in 0:(total - 1)
            if restart > 0 && m > 0 && m % restart == 0
                next_restart!(br) || break
                for c in comps
                    c.pred = 0
                end
                st.eobrun = 0; st.acstate = 0
            end
            mrow, mcol = divrem(m, fr.mcusx)
            for c in comps, v in 0:(c.v - 1), h in 0:(c.h - 1)
                decode_block!(mode, br, c, 64 * ((mrow * c.v + v) * c.bplpad + mcol * c.h + h), ss, se, al, st)
            end
        end
    end
    # Find the next marker
    p = br.pos
    while p < length(data)
        if data[p] == 0xff && data[p+1] != 0x00 && !(0xd0 <= data[p+1] <= 0xd7) && data[p+1] != 0xff
            return p
        end
        p += 1
    end
    return length(data) + 1
end

const IDCT_C = [(u == 0 ? sqrt(0.5) : 1.0) / 2 * cos((2x + 1) * u * pi / 16) for x in 0:7, u in 0:7]

# Dequantise and inverse-DCT every block of a component into a plane of samples.
function component_plane(c::JComponent, qt::Vector{Int})
    pw = c.bplpad * 8
    plane = Vector{UInt8}(undef, pw * c.bpcpad * 8)
    F = zeros(Float64, 64); G = zeros(Float64, 64)
    C = IDCT_C
    @inbounds for br in 0:(c.bpcpad - 1), bc in 0:(c.bplpad - 1)
        off = 64 * (br * c.bplpad + bc)
        nz = false
        for i in 1:64
            v = Float64(c.coeffs[off+i]) * qt[i]
            F[i] = v
            nz |= (i > 1 && v != 0.0)
        end
        if !nz
            s = round(Int, F[1] / 8 + 128)
            val = UInt8(clamp(s, 0, 255))
            for y in 0:7
                o = (br * 8 + y) * pw + bc * 8
                for x in 1:8
                    plane[o+x] = val
                end
            end
            continue
        end
        # rows: G[v, x] = Σu C[x, u] F[v, u]
        for v in 0:7, x in 0:7
            s = 0.0
            for u in 0:7
                s += C[x+1, u+1] * F[v*8+u+1]
            end
            G[v*8+x+1] = s
        end
        for y in 0:7
            o = (br * 8 + y) * pw + bc * 8
            for x in 0:7
                s = 0.0
                for v in 0:7
                    s += C[y+1, v+1] * G[v*8+x+1]
                end
                plane[o+x+1] = UInt8(clamp(round(Int, s + 128), 0, 255))
            end
        end
    end
    plane
end

# The EXIF orientation in an APP1 segment, or 1.
function exif_orientation(seg::AbstractVector{UInt8})
    length(seg) >= 14 && seg[1:6] == b"Exif\0\0" || return 1
    t = view(seg, 7:length(seg))
    length(t) >= 8 || return 1
    little = t[1] == UInt8('I')
    r16(i) = little ? Int(le16(t, i)) : Int(be16(t, i))
    r32(i) = little ? Int(le32(t, i)) : Int(be32(t, i))
    ifd = r32(5) + 1
    ifd + 1 <= length(t) || return 1
    n = r16(ifd)
    for e in 0:(n - 1)
        p = ifd + 2 + 12e
        p + 11 <= length(t) || break
        if r16(p) == 0x0112
            o = r16(p + 8)
            return 1 <= o <= 8 ? o : 1
        end
    end
    return 1
end

function decode_jpeg(data::Vector{UInt8})
    n = length(data)
    qts = Dict{Int,Vector{Int}}()
    dcs = Dict{Int,HuffTable}(); acs = Dict{Int,HuffTable}()
    fr = nothing
    restart = 0
    adobe = -1
    jfif = false
    orientation = 1
    pos = 3
    while pos < n
        if data[pos] != 0xff
            pos += 1
            continue
        end
        marker = data[pos+1]
        if marker == 0xff
            pos += 1
            continue
        end
        pos += 2
        marker == 0xd9 && break
        (marker == 0x01 || 0xd0 <= marker <= 0xd7 || marker == 0x00) && continue
        pos + 1 <= n || break
        len = Int(be16(data, pos))
        seg = view(data, (pos + 2):min(pos + len - 1, n))
        if marker == 0xdb                           # DQT
            i = 1
            while i <= length(seg)
                pq = seg[i] >> 4; tq = Int(seg[i] & 0x0f); i += 1
                q = zeros(Int, 64)
                for k in 0:63
                    v = pq == 0 ? Int(seg[i]) : Int(be16(seg, i))
                    i += pq == 0 ? 1 : 2
                    q[ZIGZAG[k+1]+1] = v
                end
                qts[tq] = q
            end
        elseif marker == 0xc4                       # DHT
            i = 1
            while i <= length(seg)
                tc = seg[i] >> 4; th = Int(seg[i] & 0x0f)
                counts = seg[(i + 1):(i + 16)]
                total = sum(Int, counts)
                vals = Vector{UInt8}(seg[(i + 17):(i + 16 + total)])
                (tc == 0 ? dcs : acs)[th] = HuffTable(counts, vals)
                i += 17 + total
            end
        elseif marker in (0xc0, 0xc1, 0xc2)         # SOF0/1/2
            seg[1] == 8 || throw(UnsupportedImageFormat("jpeg with $(seg[1])-bit samples"))
            H = Int(be16(seg, 2)); W = Int(be16(seg, 4)); nc = Int(seg[6])
            (W > 0 && H > 0) || throw(ImageDecodeError("JPEG has no size"))
            comps = JComponent[]
            for k in 0:(nc - 1)
                p = 7 + 3k
                hv = seg[p+1]
                push!(comps, JComponent(Int(seg[p]), Int(hv >> 4), Int(hv & 0x0f), Int(seg[p+2]), 0, 0, 0, 0, Int16[],
                                        nothing, nothing, 0))
            end
            hmax = maximum(c -> c.h, comps); vmax = maximum(c -> c.v, comps)
            mcusx = cld(W, 8hmax); mcusy = cld(H, 8vmax)
            for c in comps
                c.bpl = cld(cld(W * c.h, hmax), 8); c.bpc = cld(cld(H * c.v, vmax), 8)
                c.bplpad = mcusx * c.h; c.bpcpad = mcusy * c.v
                c.coeffs = zeros(Int16, 64 * c.bplpad * c.bpcpad)
            end
            fr = JFrame(marker == 0xc2, W, H, hmax, vmax, mcusx, mcusy, comps)
        elseif marker in (0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf)
            throw(UnsupportedImageFormat("jpeg (lossless, hierarchical or arithmetic-coded)"))
        elseif marker == 0xdd                       # DRI
            restart = Int(be16(seg, 1))
        elseif marker == 0xe0
            length(seg) >= 5 && seg[1:5] == b"JFIF\0" && (jfif = true)
        elseif marker == 0xe1
            orientation == 1 && (orientation = exif_orientation(seg))
        elseif marker == 0xee                       # Adobe
            length(seg) >= 12 && seg[1:5] == b"Adobe" && (adobe = Int(seg[12]))
        elseif marker == 0xda                       # SOS
            fr === nothing && throw(ImageDecodeError("JPEG scan before its frame header"))
            ns = Int(seg[1])
            scomps = JComponent[]
            for k in 0:(ns - 1)
                cid = Int(seg[2+2k]); tbl = seg[3+2k]
                ci = findfirst(c -> c.id == cid, fr.comps)
                ci === nothing && throw(ImageDecodeError("JPEG scan names an unknown component"))
                c = fr.comps[ci]
                c.dc = get(dcs, Int(tbl >> 4), c.dc)
                c.ac = get(acs, Int(tbl & 0x0f), c.ac)
                push!(scomps, c)
            end
            p = 2 + 2ns
            ss = Int(seg[p]); se = Int(seg[p+1]); ah = Int(seg[p+2] >> 4); al = Int(seg[p+2] & 0x0f)
            for c in scomps
                needs_dc = !fr.progressive || ss == 0
                needs_ac = !fr.progressive || ss > 0
                (needs_dc && ah == 0 && c.dc === nothing) && throw(ImageDecodeError("JPEG scan has no DC Huffman table"))
                (needs_ac && c.ac === nothing) && throw(ImageDecodeError("JPEG scan has no AC Huffman table"))
            end
            pos = decode_scan!(data, pos + len, fr, scomps, restart, ss, se, ah, al)
            continue
        end
        pos += len
    end
    fr === nothing && throw(ImageDecodeError("JPEG has no frame header"))
    planes = map(fr.comps) do c
        q = get(qts, c.tq, nothing)
        q === nothing && throw(ImageDecodeError("JPEG names a quantisation table it doesn't define"))
        component_plane(c, q)
    end
    nc = length(fr.comps)
    transform = if nc == 3
        adobe >= 0 ? adobe != 0 : !(Tuple(c.id for c in fr.comps) == (Int('R'), Int('G'), Int('B')))
    elseif nc == 4
        adobe == 2
    else
        false
    end
    out = jpeg_colour(fr::JFrame, planes::Vector{Vector{UInt8}}, transform, adobe::Int)
    Raster(fr.width, fr.height, nc == 1 ? 1 : 3, out; format = :jpeg, orientation = orientation::Int)
end

# Upsample (by replication) and convert the component planes to grey or RGB samples.
function jpeg_colour(fr::JFrame, planes::Vector{Vector{UInt8}}, transform::Bool, adobe::Int)
    W, H = fr.width, fr.height
    nc = length(fr.comps)
    outc = nc == 1 ? 1 : 3
    out = Vector{UInt8}(undef, W * H * outc)
    # Sample positions per component, upsampled by replication
    xs = [Int[div(x * c.h, fr.hmax) for x in 0:(W - 1)] for c in fr.comps]
    pws = [c.bplpad * 8 for c in fr.comps]
    rows = zeros(Int, nc)
    @inbounds for y in 0:(H - 1)
        for k in 1:nc
            rows[k] = div(y * fr.comps[k].v, fr.vmax) * pws[k]
        end
        for x in 0:(W - 1)
            o = (y * W + x) * outc
            if nc == 1
                out[o+1] = planes[1][rows[1]+xs[1][x+1]+1]
                continue
            end
            a = Float64(planes[1][rows[1]+xs[1][x+1]+1])
            b = Float64(planes[2][rows[2]+xs[2][x+1]+1])
            c = Float64(planes[3][rows[3]+xs[3][x+1]+1])
            if transform
                R = a + 1.402 * (c - 128); G = a - 0.344136 * (b - 128) - 0.714136 * (c - 128); B = a + 1.772 * (b - 128)
            else
                R = a; G = b; B = c
            end
            if nc == 4
                k = Float64(planes[4][rows[4]+xs[4][x+1]+1])
                if transform
                    # YCCK: the colour transform gives 255 - (Adobe's inverted CMY)
                    R = (255 - R) * k / 255; G = (255 - G) * k / 255; B = (255 - B) * k / 255
                elseif adobe >= 0
                    # Adobe stores CMYK inverted
                    R = R * k / 255; G = G * k / 255; B = B * k / 255
                else
                    R = (255 - R) * (255 - k) / 255; G = (255 - G) * (255 - k) / 255; B = (255 - B) * (255 - k) / 255
                end
            end
            out[o+1] = UInt8(clamp(round(Int, R), 0, 255))
            out[o+2] = UInt8(clamp(round(Int, G), 0, 255))
            out[o+3] = UInt8(clamp(round(Int, B), 0, 255))
        end
    end
    out
end
