# --- QR codes (ISO/IEC 18004), in Julia: for django-otp's authenticator app setup pages -------------------------
#
#     qr_matrix("otpauth://totp/...")          # a BitMatrix: true for a dark module
#     qr_svg("otpauth://totp/..."; scale = 4)  # an SVG image of it, with the quiet zone around
#
# Byte mode (UTF-8), the smallest version (1-40) that holds the data at the error correction level (:L, :M, :Q or
# :H), and the mask with the lowest penalty, as the standard says (after Project Nayuki's QR code generator).

# per version (1-40), by level: the error correction codewords in each block, and the number of blocks
const QR_ECC_PER_BLOCK = Dict(
    :L => [7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
    :M => [10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28],
    :Q => [13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30, 28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
    :H => [17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28, 30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30])
const QR_NUM_BLOCKS = Dict(
    :L => [1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25],
    :M => [1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49],
    :Q => [1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20, 23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68],
    :H => [1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25, 25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81])
const QR_ECL_BITS = Dict(:L => 1, :M => 0, :Q => 3, :H => 2)

"The modules of a version that hold data and error correction (all but the function patterns)."
function qr_raw_modules(ver::Int)
    n = (16 * ver + 128) * ver + 64
    if ver >= 2
        na = ver ÷ 7 + 2
        n -= (25 * na - 10) * na - 55
        ver >= 7 && (n -= 36)
    end
    n
end
qr_data_codewords(ver::Int, ecl::Symbol) = qr_raw_modules(ver) ÷ 8 - QR_ECC_PER_BLOCK[ecl][ver] * QR_NUM_BLOCKS[ecl][ver]

# GF(256) with the polynomial x^8 + x^4 + x^3 + x^2 + 1
function qr_gf_mul(x::Integer, y::Integer)
    z = 0
    for i in 7:-1:0
        z = (z << 1) ⊻ ((z >> 7) * 0x11d)
        z ⊻= ((y >> i) & 1) * x
    end
    z & 0xff
end
"The Reed-Solomon generator polynomial of a degree (its coefficients, highest first, without the leading 1)."
function qr_rs_divisor(degree::Int)
    r = zeros(Int, degree); r[end] = 1
    root = 1
    for _ in 1:degree
        for j in 1:degree
            r[j] = qr_gf_mul(r[j], root)
            j < degree && (r[j] ⊻= r[j+1])
        end
        root = qr_gf_mul(root, 2)
    end
    r
end
"The Reed-Solomon remainder (the error correction codewords) of data."
function qr_rs_remainder(data::AbstractVector{<:Integer}, divisor::Vector{Int})
    r = zeros(Int, length(divisor))
    for b in data
        f = b ⊻ r[1]
        r = vcat(r[2:end], 0)
        for i in eachindex(r)
            r[i] ⊻= qr_gf_mul(divisor[i], f)
        end
    end
    r
end

"The alignment patterns' centre coordinates (0-based) of a version."
function qr_alignment_positions(ver::Int)
    ver == 1 && return Int[]
    na = ver ÷ 7 + 2
    step = ver == 32 ? 26 : ((ver * 4 + na * 2 + 1) ÷ (na * 2 - 2)) * 2
    size = ver * 4 + 17
    pos = [size - 7 - i * step for i in 0:na-2]
    vcat(6, reverse(pos))
end

mutable struct QRBuild
    size::Int
    modules::BitMatrix          # (row, column), 1-based
    func::BitMatrix             # function modules (not data, not masked)
end
qr_set!(q::QRBuild, x, y, dark::Bool) = (q.modules[y+1, x+1] = dark; q.func[y+1, x+1] = true)

function qr_draw_function_patterns!(q::QRBuild, ver::Int)
    n = q.size
    for i in 0:n-1                                         # timing patterns
        qr_set!(q, 6, i, iseven(i)); qr_set!(q, i, 6, iseven(i))
    end
    for (cx, cy) in ((3, 3), (n - 4, 3), (3, n - 4))         # finder patterns and their separators
        for dy in -4:4, dx in -4:4
            x, y = cx + dx, cy + dy
            (0 <= x < n && 0 <= y < n) || continue
            d = max(abs(dx), abs(dy))
            qr_set!(q, x, y, d != 2 && d != 4)
        end
    end
    al = qr_alignment_positions(ver)
    na = length(al)
    for i in 1:na, j in 1:na                               # alignment patterns, but not over the finders
        ((i == 1 && j == 1) || (i == 1 && j == na) || (i == na && j == 1)) && continue
        for dy in -2:2, dx in -2:2
            qr_set!(q, al[i] + dx, al[j] + dy, max(abs(dx), abs(dy)) != 1)
        end
    end
    qr_draw_format!(q, :L, 0)                               # (reserved for now)
    if ver >= 7                                            # version information
        rem = ver
        for _ in 1:12
            rem = (rem << 1) ⊻ ((rem >> 11) * 0x1f25)
        end
        bits = ver << 12 | rem
        for i in 0:17
            b = ((bits >> i) & 1) == 1
            a, c = n - 11 + i % 3, i ÷ 3
            qr_set!(q, a, c, b); qr_set!(q, c, a, b)
        end
    end
end

"The 15 format bits for a level and mask (BCH-coded and masked)."
function qr_format_bits(ecl::Symbol, mask::Int)
    data = QR_ECL_BITS[ecl] << 3 | mask
    rem = data
    for _ in 1:10
        rem = (rem << 1) ⊻ ((rem >> 9) * 0x537)
    end
    (data << 10 | rem) ⊻ 0x5412
end
function qr_draw_format!(q::QRBuild, ecl::Symbol, mask::Int)
    bits = qr_format_bits(ecl, mask)
    b(i) = ((bits >> i) & 1) == 1
    n = q.size
    for i in 0:5; qr_set!(q, 8, i, b(i)); end
    qr_set!(q, 8, 7, b(6)); qr_set!(q, 8, 8, b(7)); qr_set!(q, 7, 8, b(8))
    for i in 9:14; qr_set!(q, 14 - i, 8, b(i)); end
    for i in 0:7; qr_set!(q, n - 1 - i, 8, b(i)); end
    for i in 8:14; qr_set!(q, 8, n - 15 + i, b(i)); end
    qr_set!(q, 8, n - 8, true)                              # (the dark module)
end

"The codewords, with their error correction, split into blocks and interleaved."
function qr_add_ecc_and_interleave(data::Vector{Int}, ver::Int, ecl::Symbol)
    nb, eccn = QR_NUM_BLOCKS[ecl][ver], QR_ECC_PER_BLOCK[ecl][ver]
    raw = qr_raw_modules(ver) ÷ 8
    nshort = nb - raw % nb
    shortlen = raw ÷ nb
    div = qr_rs_divisor(eccn)
    blocks = Vector{Vector{Int}}()
    k = 1
    for i in 0:nb-1
        len = shortlen - eccn + (i < nshort ? 0 : 1)
        d = data[k:k+len-1]; k += len
        ecc = qr_rs_remainder(d, div)
        i < nshort && push!(d, -1)                         # (a gap where the long blocks have one more)
        push!(blocks, vcat(d, ecc))
    end
    out = Int[]
    for i in 1:length(blocks[1]), (j, blk) in enumerate(blocks)
        (i != shortlen - eccn + 1 || j > nshort) && push!(out, blk[i])
    end
    out
end

function qr_draw_codewords!(q::QRBuild, words::Vector{Int})
    n = q.size
    i = 0
    right = n - 1
    while right >= 1
        right == 6 && (right = 5)
        for vert in 0:n-1, j in 0:1
            x = right - j
            upward = ((right + 1) & 2) == 0
            y = upward ? n - 1 - vert : vert
            if !q.func[y+1, x+1] && i < length(words) * 8
                q.modules[y+1, x+1] = ((words[i÷8+1] >> (7 - (i & 7))) & 1) == 1
                i += 1
            end
        end
        right -= 2
    end
end

function qr_apply_mask!(q::QRBuild, mask::Int)
    n = q.size
    for y in 0:n-1, x in 0:n-1
        q.func[y+1, x+1] && continue
        inv = mask == 0 ? (x + y) % 2 == 0 : mask == 1 ? y % 2 == 0 : mask == 2 ? x % 3 == 0 : mask == 3 ? (x + y) % 3 == 0 :
              mask == 4 ? (x ÷ 3 + y ÷ 2) % 2 == 0 : mask == 5 ? x * y % 2 + x * y % 3 == 0 :
              mask == 6 ? (x * y % 2 + x * y % 3) % 2 == 0 : ((x + y) % 2 + x * y % 3) % 2 == 0
        inv && (q.modules[y+1, x+1] = !q.modules[y+1, x+1])
    end
end

"The standard's penalty score of a symbol (lower is better)."
function qr_penalty(m::BitMatrix)
    n = size(m, 1)
    p = 0
    line(get) = begin                                       # runs of 5+ (N1) and finder-like patterns (N3)
        s = 0
        run, prev = 0, false
        v = [get(i) for i in 1:n]
        for i in 1:n
            if v[i] == prev && i > 1
                run += 1
                run == 5 ? (s += 3) : run > 5 ? (s += 1) : nothing
            else
                prev, run = v[i], 1
            end
        end
        pat = Bool[1, 0, 1, 1, 1, 0, 1]
        for i in 1:n-6
            v[i:i+6] == pat || continue
            before = i >= 5 && !any(v[i-4:i-1])
            after = i + 10 <= n && !any(v[i+7:i+10])
            (before || after || i < 5 || i + 10 > n) && (s += 40)
        end
        s
    end
    for r in 1:n; p += line(i -> m[r, i]); end
    for c in 1:n; p += line(i -> m[i, c]); end
    for r in 1:n-1, c in 1:n-1                              # 2x2 blocks (N2)
        a = m[r, c]
        (m[r, c+1] == a && m[r+1, c] == a && m[r+1, c+1] == a) && (p += 3)
    end
    dark = count(m)                                         # balance (N4)
    total = n * n
    k = cld(abs(dark * 20 - total * 10), total) - 1
    p + max(k, 0) * 10
end

"""
    qr_matrix(data; ecl = :M, mask = nothing) -> BitMatrix

The QR code of `data` (a string, as UTF-8, or bytes) in byte mode, at error correction level `ecl` (`:L`, `:M`,
`:Q`, `:H`), in the smallest version that holds it: `true` for a dark module. The mask is the one with the
lowest penalty unless given (0-7). An `ArgumentError` when the data is too long for a QR code.
"""
function qr_matrix(data; ecl::Symbol = :M, mask::Union{Nothing,Integer} = nothing)
    haskey(QR_ECL_BITS, ecl) || throw(ArgumentError("ecl must be :L, :M, :Q or :H"))
    bytes = data isa AbstractString ? Vector{UInt8}(codeunits(String(data))) : Vector{UInt8}(data)
    ver = 0
    for v in 1:40
        need = 4 + (v <= 9 ? 8 : 16) + 8 * length(bytes)
        need <= qr_data_codewords(v, ecl) * 8 && (ver = v; break)
    end
    ver == 0 && throw(ArgumentError("Data too long for a QR code ($(length(bytes)) bytes)"))
    bits = Bool[]
    put(v, n) = for i in n-1:-1:0; push!(bits, ((v >> i) & 1) == 1); end
    put(0x4, 4); put(length(bytes), ver <= 9 ? 8 : 16)
    foreach(b -> put(b, 8), bytes)
    cap = qr_data_codewords(ver, ecl) * 8
    put(0, min(4, cap - length(bits)))
    put(0, mod(-length(bits), 8))
    words = [foldl((a, b) -> a << 1 | b, Int.(bits[i:i+7])) for i in 1:8:length(bits)]
    pad = 0xec
    while length(words) < cap ÷ 8
        push!(words, pad); pad = pad == 0xec ? 0x11 : 0xec
    end
    n = ver * 4 + 17
    q = QRBuild(n, falses(n, n), falses(n, n))
    qr_draw_function_patterns!(q, ver)
    qr_draw_codewords!(q, qr_add_ecc_and_interleave(words, ver, ecl))
    best, bestm = nothing, -1
    for msk in (mask === nothing ? (0:7) : (Int(mask):Int(mask)))
        t = QRBuild(n, copy(q.modules), copy(q.func))
        qr_apply_mask!(t, msk)
        qr_draw_format!(t, ecl, msk)
        if mask !== nothing
            return t.modules
        end
        s = qr_penalty(t.modules)
        (best === nothing || s < best[1]) && (best = (s, t.modules))
    end
    best[2]
end

"""
    qr_svg(data; ecl = :M, scale = 4, border = 4, dark = "#000", light = "#fff") -> String

An SVG image of `data`'s QR code (`qr_matrix`): `scale` pixels a module, `border` modules of quiet zone.
"""
function qr_svg(data; ecl::Symbol = :M, scale::Integer = 4, border::Integer = 4, dark = "#000", light = "#fff")
    m = qr_matrix(data; ecl = ecl)
    n = size(m, 1)
    w = (n + 2border) * scale
    io = IOBuffer()
    print(io, "<svg xmlns=\"http://www.w3.org/2000/svg\" version=\"1.1\" width=\"$w\" height=\"$w\" viewBox=\"0 0 $(n + 2border) $(n + 2border)\" ",
          "shape-rendering=\"crispEdges\"><rect width=\"100%\" height=\"100%\" fill=\"", escape_html(string(light)), "\"/><path d=\"")
    for y in 1:n, x in 1:n
        m[y, x] && print(io, "M", x - 1 + border, ",", y - 1 + border, "h1v1h-1z")
    end
    print(io, "\" fill=\"", escape_html(string(dark)), "\"/></svg>")
    String(take!(io))
end
