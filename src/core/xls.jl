# XLS: the old Excel 97-2003 format (BIFF8 in an OLE2 compound file), read and written without a dependency (#590) ---
#
#     write("report.xls", xls_bytes([["Name", "Born"], ["Ann", Date(1990, 5, 1)]]))
#     read_xls(read("old.xls"))          # the first sheet's rows: strings, numbers, booleans, nothing
#
# django-import-export reads it with xlrd and writes it with xlwt (tablib's "xls" format). As those, a date cell is
# read as its number (an Excel date serial: `excel_date`, which an import does for a date field), and a file of
# Excel 5/95 (BIFF5) isn't read. A sheet holds at most 65536 rows and 256 columns.

const CFB_SIGNATURE = UInt8[0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]
const CFB_ENDOFCHAIN = 0xfffffffe
const CFB_FREESECT = 0xffffffff

xls_u16(d::AbstractVector{UInt8}, i::Integer) = UInt16(d[i]) | UInt16(d[i+1]) << 8
xls_u32(d::AbstractVector{UInt8}, i::Integer) = UInt32(d[i]) | UInt32(d[i+1]) << 8 | UInt32(d[i+2]) << 16 | UInt32(d[i+3]) << 24

"The streams of an OLE2 compound file (an .xls, .doc, ...): name => bytes."
function cfb_streams(data::Vector{UInt8})
    (length(data) >= 512 && data[1:8] == CFB_SIGNATURE) || throw(ArgumentError("not an XLS file (no OLE2 compound file signature)"))
    ss = 1 << xls_u16(data, 0x1e + 1)
    mss = 1 << xls_u16(data, 0x20 + 1)
    ss in (512, 4096) || throw(ArgumentError("XLS: a sector size of $ss"))
    nsect = (length(data) - ss) ÷ ss
    sector(n) = (so = (n + 1) * ss; so + ss <= length(data) || throw(ArgumentError("XLS: sector $n is past the end of the file")); view(data, so+1:so+ss))
    # the FAT, through the DIFAT (109 entries in the header, then a chain of DIFAT sectors)
    fatsecs = UInt32[]
    for i in 0:108
        s = xls_u32(data, 0x4c + 4i + 1)
        s == CFB_FREESECT || s == CFB_ENDOFCHAIN || push!(fatsecs, s)
    end
    d = xls_u32(data, 0x44 + 1)
    seen = 0
    while d != CFB_ENDOFCHAIN && d != CFB_FREESECT && seen < nsect
        sd = sector(d)
        for i in 0:(ss ÷ 4 - 2)
            s = xls_u32(sd, 4i + 1)
            s == CFB_FREESECT || s == CFB_ENDOFCHAIN || push!(fatsecs, s)
        end
        d = xls_u32(sd, ss - 4 + 1); seen += 1
    end
    fat = UInt32[]
    for s in fatsecs, i in 0:(ss ÷ 4 - 1)
        push!(fat, xls_u32(sector(s), 4i + 1))
    end
    function chain(start, table, limit)           # (names of their own: a closure shares the function's)
        ids = UInt32[]
        cur = start
        while cur != CFB_ENDOFCHAIN && cur != CFB_FREESECT
            (cur + 1 > length(table) || length(ids) > limit) && throw(ArgumentError("XLS: a broken sector chain"))
            push!(ids, cur)
            cur = table[cur + 1]
        end
        ids
    end
    readchain(start) = (buf = IOBuffer(); foreach(k -> write(buf, sector(k)), chain(start, fat, nsect)); take!(buf))
    dir = readchain(xls_u32(data, 0x30 + 1))
    minifat_bytes = xls_u32(data, 0x3c + 1) == CFB_ENDOFCHAIN ? UInt8[] : readchain(xls_u32(data, 0x3c + 1))
    minifat = UInt32[xls_u32(minifat_bytes, 4i + 1) for i in 0:(length(minifat_bytes) ÷ 4 - 1)]
    cutoff = xls_u32(data, 0x38 + 1)
    ministream = UInt8[]
    out = Dict{String,Vector{UInt8}}()
    for e in 0:(length(dir) ÷ 128 - 1)
        o = 128e
        typ = dir[o + 0x42 + 1]
        typ in (0x02, 0x05) || continue
        nl = Int(xls_u16(dir, o + 0x40 + 1))
        name = nl < 2 ? "" : transcode(String, UInt16[xls_u16(dir, o + 2k + 1) for k in 0:(min(nl, 64) ÷ 2 - 2)])
        start = xls_u32(dir, o + 0x74 + 1)
        size = Int(xls_u32(dir, o + 0x78 + 1))
        if typ == 0x05                       # (the root: the mini stream, small streams' sectors)
            ministream = size == 0 ? UInt8[] : readchain(start)[1:min(end, size)]
        elseif size < cutoff
            io = IOBuffer()
            for s in chain(start, minifat, length(ministream) ÷ mss + 1)
                write(io, view(ministream, s*mss+1:min(length(ministream), (s+1)*mss)))
            end
            b = take!(io)
            out[name] = b[1:min(end, size)]
        else
            b = readchain(start)
            out[name] = b[1:min(end, size)]
        end
    end
    out
end

"An XLS record's data, with its CONTINUE records' (each a separate piece: a string split across them restates its flags)."
struct XlsRecord
    id::UInt16
    parts::Vector{Vector{UInt8}}
end

"The records of a BIFF stream, each with its CONTINUE (0x003C) records."
function xls_records(wb::Vector{UInt8})
    recs = XlsRecord[]
    i = 1
    while i + 3 <= length(wb)
        id = xls_u16(wb, i); n = Int(xls_u16(wb, i + 2))
        body = wb[i+4:min(end, i+3+n)]
        i += 4 + n
        if id == 0x003c && !isempty(recs)
            push!(recs[end].parts, body)
        else
            push!(recs, XlsRecord(id, [body]))
        end
    end
    recs
end

"A reader of a record's data across its CONTINUE pieces (for the shared strings)."
mutable struct XlsCursor
    parts::Vector{Vector{UInt8}}
    p::Int                               # the piece
    i::Int                               # the next byte in it
end
function xls_byte!(c::XlsCursor)
    while c.i > length(c.parts[c.p])
        c.p += 1; c.i = 1
        c.p > length(c.parts) && throw(ArgumentError("XLS: a string past the end of its record"))
    end
    b = c.parts[c.p][c.i]; c.i += 1
    b
end
xls_u16!(c::XlsCursor) = (a = xls_byte!(c); UInt16(a) | UInt16(xls_byte!(c)) << 8)
xls_u32!(c::XlsCursor) = (a = xls_u16!(c); UInt32(a) | UInt32(xls_u16!(c)) << 16)
xls_skip!(c::XlsCursor, n::Integer) = (for _ in 1:n; xls_byte!(c); end)
"A BIFF8 unicode string at the cursor (`cch` characters given, or read as a `u16`): its characters may continue in the next piece, which then starts with the flags again."
function xls_string!(c::XlsCursor, cch::Integer)
    flags = xls_byte!(c)
    runs = flags & 0x08 != 0 ? Int(xls_u16!(c)) : 0
    ext = flags & 0x04 != 0 ? Int(xls_u32!(c)) : 0
    wide = flags & 0x01 != 0
    units = UInt16[]
    while length(units) < cch
        if c.i > length(c.parts[c.p])          # (a CONTINUE in the characters: the flags byte again)
            c.p += 1; c.i = 1
            c.p > length(c.parts) && throw(ArgumentError("XLS: a string past the end of its record"))
            wide = (xls_byte!(c) & 0x01) != 0
        end
        push!(units, wide ? xls_u16!(c) : UInt16(xls_byte!(c)))
    end
    xls_skip!(c, 4runs + ext)
    transcode(String, units)
end
xls_cursor(d::Vector{UInt8}, i::Integer = 1) = XlsCursor([d], 1, i)

"An RK value (a number packed in 32 bits)."
function xls_rk(rk::UInt32)
    v = rk & 0x02 != 0 ? Float64(reinterpret(Int32, rk) >> 2) : reinterpret(Float64, UInt64(rk & 0xfffffffc) << 32)
    rk & 0x01 != 0 ? v / 100 : v
end
xls_number(x::Float64) = isinteger(x) && abs(x) < 2^53 ? Int(x) : x

"""
    read_xls(data::Vector{UInt8}; sheet = 1) -> Vector{Vector{Any}}

The rows of a sheet (its number, or its name) of an Excel 97-2003 workbook (.xls): strings, numbers (Int when
whole), booleans and `nothing` for empty cells, padded to the widest row. A date is its Excel serial number (in the
1900 system, also for a workbook of the 1904 one), as xlrd's; a formula, its last computed value.
"""
function read_xls(data::Vector{UInt8}; sheet = 1)
    streams = cfb_streams(data)
    wb = get(streams, "Workbook", get(streams, "WORKBOOK", nothing))
    wb === nothing && (haskey(streams, "Book") ? throw(ArgumentError("XLS: an Excel 5/95 (BIFF5) workbook isn't read; save it as Excel 97-2003 or XLSX")) :
                                                  throw(ArgumentError("not an XLS workbook (no Workbook stream)")))
    recs = xls_records(wb)
    (isempty(recs) || recs[1].id != 0x0809) && throw(ArgumentError("XLS: the workbook doesn't start with a BOF record"))
    xls_u16(recs[1].parts[1], 1) == 0x0600 || throw(ArgumentError("XLS: not a BIFF8 (Excel 97-2003) workbook"))
    sst = String[]
    sheets = Tuple{String,Int}[]
    date1904 = false
    xfmts = Int[]                              # (each XF's number format: which cells are dates)
    formats = Dict{Int,String}()
    offset = 0                                 # (each record's position in the stream, for the sheets' BOF offsets)
    positions = Int[]
    for r in recs
        push!(positions, offset)
        offset += sum(length(p) + 4 for p in r.parts)
    end
    for r in recs
        d = r.parts[1]
        if r.id == 0x0085                      # BOUNDSHEET
            pos = Int(xls_u32(d, 1))
            d[6] == 0x00 || continue           # (worksheets only: no charts or macros)
            c = xls_cursor(d, 7)
            push!(sheets, (xls_string!(c, xls_byte!(c)), pos))
        elseif r.id == 0x0022                  # DATEMODE
            date1904 = xls_u16(d, 1) == 1
        elseif r.id == 0x00e0                  # XF
            push!(xfmts, Int(xls_u16(d, 3)))
        elseif r.id == 0x041e                  # FORMAT
            c = XlsCursor(r.parts, 1, 3)
            formats[Int(xls_u16(d, 1))] = xls_string!(c, xls_u16!(c))
        elseif r.id == 0x00fc                  # SST, with its CONTINUEs
            c = XlsCursor(r.parts, 1, 9)
            n = Int(xls_u32(d, 5))
            for _ in 1:n
                push!(sst, xls_string!(c, xls_u16!(c)))
            end
        elseif r.id == 0x000a
            break                               # (the globals' EOF)
        end
    end
    isempty(sheets) && throw(ArgumentError("the workbook has no sheets"))
    pick = if sheet isa Integer
        1 <= sheet <= length(sheets) || throw(ArgumentError("no sheet $sheet (the workbook has $(length(sheets)))"))
        sheets[sheet]
    else
        i = findfirst(s -> s[1] == string(sheet), sheets)
        i === nothing && throw(ArgumentError("no sheet named $(repr(sheet))"))
        sheets[i]
    end
    k = findfirst(==(pick[2]), positions)
    k === nothing && throw(ArgumentError("XLS: the sheet $(repr(pick[1])) isn't where the workbook says"))
    cells = Dict{Tuple{Int,Int},Any}()
    # (a 1904 workbook's date cells: their serials in the 1900 system, as excel_date reads them)
    isdate(xf) = date1904 && xf < length(xfmts) && xls_date_format(xfmts[xf+1], formats)
    num(x, xf) = xls_number(isdate(xf) ? x + 1462 : x)
    pending = nothing                          # (a formula whose string result follows, in a STRING record)
    for r in recs[k+1:end]
        d = r.parts[1]
        id = r.id
        id == 0x000a && break
        if id in (0x00fd, 0x0203, 0x027e, 0x0204, 0x0205, 0x0006, 0x00bd) && length(d) >= 6
            row, col = Int(xls_u16(d, 1)), Int(xls_u16(d, 3))
            if id == 0x00fd                    # LABELSST
                i = Int(xls_u32(d, 7))
                cells[(row, col)] = i < length(sst) ? sst[i+1] : nothing
            elseif id == 0x0203                # NUMBER
                cells[(row, col)] = num(reinterpret(Float64, UInt64(xls_u32(d, 7)) | UInt64(xls_u32(d, 11)) << 32), xls_u16(d, 5))
            elseif id == 0x027e                # RK
                cells[(row, col)] = num(xls_rk(xls_u32(d, 7)), xls_u16(d, 5))
            elseif id == 0x00bd                # MULRK: several RKs in a row
                lastcol = Int(xls_u16(d, length(d) - 1))
                for (j, cc) in enumerate(col:lastcol)
                    o = 5 + 6(j - 1)
                    cells[(row, cc)] = num(xls_rk(xls_u32(d, o + 2)), xls_u16(d, o))
                end
            elseif id == 0x0204                # LABEL
                c = XlsCursor(r.parts, 1, 7)
                cells[(row, col)] = xls_string!(c, xls_u16!(c))
            elseif id == 0x0205                # BOOLERR
                cells[(row, col)] = d[8] == 0x00 ? d[7] != 0x00 : nothing
            elseif id == 0x0006                # FORMULA: its cached result
                if d[13] == 0xff && d[14] == 0xff
                    t = d[7]
                    t == 0x00 ? (pending = (row, col)) : (cells[(row, col)] = t == 0x01 ? d[9] != 0x00 : nothing)
                else
                    cells[(row, col)] = num(reinterpret(Float64, UInt64(xls_u32(d, 7)) | UInt64(xls_u32(d, 11)) << 32), xls_u16(d, 5))
                end
            end
        elseif id == 0x0207 && pending !== nothing    # STRING: the formula's text
            c = XlsCursor(r.parts, 1, 1)
            cells[pending] = xls_string!(c, xls_u16!(c))
            pending = nothing
        end
    end
    nrows = isempty(cells) ? 0 : maximum(first, keys(cells)) + 1
    ncols = isempty(cells) ? 0 : maximum(last, keys(cells)) + 1
    rows = Vector{Vector{Any}}()
    for i in 0:nrows-1
        push!(rows, Any[get(cells, (i, j), nothing) for j in 0:ncols-1])
    end
    rows
end

"Whether a number format (built in, or the workbook's own) shows a date or time."
function xls_date_format(i::Integer, formats::Dict{Int,String})
    (14 <= i <= 22 || 27 <= i <= 36 || 45 <= i <= 47 || 50 <= i <= 58) && return true
    f = get(formats, Int(i), nothing)
    f === nothing && return false
    f = replace(f, r"\"[^\"]*\"" => "", r"\[[^\]]*\]" => "", r"\\." => "", r"_." => "")
    occursin(r"[dmyhsDMYHS]", f) && !occursin(r"^\s*general\s*$"i, f)
end

# --- writing ---

xls_put16!(io, v) = write(io, htol(UInt16(v)))
xls_put32!(io, v) = write(io, htol(UInt32(v)))
function xls_record!(io, id, body::Vector{UInt8})
    xls_put16!(io, id); xls_put16!(io, length(body)); write(io, body)
end
xls_body(f) = (b = IOBuffer(); f(b); take!(b))
"A BIFF8 unicode string as UTF-16 (flags 0x01), its length as a byte (`short`) or a u16."
function xls_ustring(s::AbstractString; short::Bool = false)
    u = transcode(UInt16, String(s))
    xls_body() do b
        short ? write(b, UInt8(length(u))) : xls_put16!(b, length(u))
        write(b, 0x01)
        foreach(x -> xls_put16!(b, x), u)
    end
end

"The shared strings table (SST, then CONTINUE records when it's past a record's 8224 bytes; a string split there restates its flags)."
function xls_sst!(io, strings::Vector{String}, total::Int)
    MAX = 8224
    recs = Vector{Vector{UInt8}}()
    cur = IOBuffer()
    xls_put32!(cur, total); xls_put32!(cur, length(strings))
    for s in strings
        u = transcode(UInt16, s)
        position(cur) + 3 + (isempty(u) ? 0 : 2) > MAX && (push!(recs, take!(cur)))     # (the header and a character together)
        xls_put16!(cur, length(u)); write(cur, 0x01)
        k = 1
        while k <= length(u)
            room = (MAX - position(cur)) ÷ 2
            if room == 0
                push!(recs, take!(cur)); write(cur, 0x01)      # (the rest in a CONTINUE, its flags first)
                continue
            end
            for x in view(u, k:min(length(u), k + room - 1))
                xls_put16!(cur, x)
            end
            k += room
        end
    end
    push!(recs, take!(cur))
    for (i, r) in enumerate(recs)
        xls_record!(io, i == 1 ? 0x00fc : 0x003c, r)
    end
end

"The BIFF8 workbook stream of one sheet of `rows`."
function xls_workbook(rows; sheet::AbstractString = "Sheet1")
    length(rows) <= 65536 || throw(ArgumentError("XLS: a sheet holds at most 65536 rows, not $(length(rows))"))
    ncols = isempty(rows) ? 0 : maximum(length, rows)
    ncols <= 256 || throw(ArgumentError("XLS: a sheet holds at most 256 columns, not $ncols"))
    name = replace(String(sheet), r"[\[\]:*?/\\]" => " ")
    name = isempty(strip(name)) ? "Sheet1" : first(name, 31)
    strings, index, total = String[], Dict{String,Int}(), 0
    for row in rows, v in row
        v isa AbstractString || v isa Symbol || (v !== nothing && !(v isa Union{Real,Date,DateTime,TimeZones.ZonedDateTime})) || continue
        str = string(v)
        total += 1
        haskey(index, str) || (push!(strings, str); index[str] = length(strings) - 1)
    end
    bof(dt) = xls_body(b -> (xls_put16!(b, 0x0600); xls_put16!(b, dt); xls_put16!(b, 0x0dbb); xls_put16!(b, 0x07cc); xls_put32!(b, 0); xls_put32!(b, 6)))
    g = IOBuffer()
    xls_record!(g, 0x0809, bof(0x0005))
    xls_record!(g, 0x0042, xls_body(b -> xls_put16!(b, 1200)))                       # CODEPAGE: UTF-16
    xls_record!(g, 0x003d, xls_body(b -> foreach(x -> xls_put16!(b, x), (0, 0, 0x3a5c, 0x23be, 0x0038, 0, 0, 1, 0x0258))))   # WINDOW1
    font = xls_body(b -> (foreach(x -> xls_put16!(b, x), (200, 0, 0x7fff, 400, 0)); write(b, UInt8[0, 0, 0, 0]); write(b, UInt8[5, 0]); write(b, codeunits("Arial"))))
    for _ in 1:4
        xls_record!(g, 0x0031, font)
    end
    xf(fmt, style) = xls_body(b -> (xls_put16!(b, 0); xls_put16!(b, fmt); xls_put16!(b, style ? 0xfff5 : 0x0001);
                                   write(b, UInt8[0x20, 0, 0, style ? 0xf4 : 0xf8]); xls_put32!(b, 0); xls_put32!(b, 0); xls_put16!(b, 0x20c0)))
    for _ in 1:15
        xls_record!(g, 0x00e0, xf(0, true))      # (the 15 style XFs Excel expects)
    end
    xls_record!(g, 0x00e0, xf(0, false))         # 15: a cell
    xls_record!(g, 0x00e0, xf(14, false))        # 16: a date (m/d/yy)
    xls_record!(g, 0x00e0, xf(22, false))        # 17: a date and time (m/d/yy h:mm)
    xls_record!(g, 0x0293, UInt8[0x00, 0x80, 0x00, 0xff])                             # STYLE: Normal
    sheetname = xls_ustring(name; short = true)
    boundsheet_at = position(g)
    xls_record!(g, 0x0085, vcat(zeros(UInt8, 4), UInt8[0, 0], sheetname))             # BOUNDSHEET (its offset filled in below)
    xls_sst!(g, strings, total)
    xls_record!(g, 0x000a, UInt8[])
    globals = take!(g)
    off = length(globals)
    globals[boundsheet_at+5:boundsheet_at+8] = reinterpret(UInt8, [htol(UInt32(off))])
    s = IOBuffer()
    xls_record!(s, 0x0809, bof(0x0010))
    xls_record!(s, 0x0200, xls_body(b -> (xls_put32!(b, 0); xls_put32!(b, length(rows)); xls_put16!(b, 0); xls_put16!(b, ncols); xls_put16!(b, 0))))
    for (i, row) in enumerate(rows), (j, v) in enumerate(row)
        v === nothing && continue
        v isa TimeZones.ZonedDateTime && (v = DateTime(localtime(v)))
        cell(xfi) = (cb = IOBuffer(); xls_put16!(cb, i - 1); xls_put16!(cb, j - 1); xls_put16!(cb, xfi); cb)
        if v isa Bool
            b = cell(15); write(b, UInt8[v ? 1 : 0, 0]); xls_record!(s, 0x0205, take!(b))
        elseif v isa Real
            b = cell(15); write(b, htol(Float64(v))); xls_record!(s, 0x0203, take!(b))
        elseif v isa Union{Date,DateTime}
            b = cell(v isa Date ? 16 : 17); write(b, htol(Float64(excel_serial(v)))); xls_record!(s, 0x0203, take!(b))
        else
            b = cell(15); xls_put32!(b, index[string(v)]); xls_record!(s, 0x00fd, take!(b))
        end
    end
    xls_record!(s, 0x023e, xls_body(b -> (xls_put16!(b, 0x06b6); xls_put16!(b, 0); xls_put16!(b, 0); xls_put32!(b, 0x40); xls_put16!(b, 0); xls_put16!(b, 0); xls_put32!(b, 0))))
    xls_record!(s, 0x000a, UInt8[])
    vcat(globals, take!(s))
end

"An OLE2 compound file of one stream (`name`), in 512-byte sectors (a stream under 4096 bytes is padded, as xlwt's)."
function cfb_bytes(name::AbstractString, stream::Vector{UInt8})
    length(stream) < 4096 && (stream = vcat(stream, zeros(UInt8, 4096 - length(stream))))
    ns = cld(length(stream), 512)
    nf, nd = 1, 0                               # FAT sectors, DIFAT sectors
    while true
        nd = nf <= 109 ? 0 : cld(nf - 109, 127)
        nf * 128 >= ns + 1 + nf + nd && break
        nf += 1
    end
    fat = fill(CFB_FREESECT, nf * 128)
    for i in 0:ns-1
        fat[i+1] = i == ns - 1 ? CFB_ENDOFCHAIN : UInt32(i + 1)
    end
    dirsec = ns
    fat[dirsec+1] = CFB_ENDOFCHAIN
    fatsecs = [UInt32(ns + 1 + k) for k in 0:nf-1]
    foreach(s -> fat[s+1] = 0xfffffffd, fatsecs)
    difsecs = [UInt32(ns + 1 + nf + k) for k in 0:nd-1]
    foreach(s -> fat[s+1] = 0xfffffffc, difsecs)
    io = IOBuffer()
    write(io, CFB_SIGNATURE); write(io, zeros(UInt8, 16))
    foreach(x -> xls_put16!(io, x), (0x003e, 0x0003, 0xfffe, 9, 6)); write(io, zeros(UInt8, 6))
    xls_put32!(io, 0); xls_put32!(io, nf); xls_put32!(io, dirsec); xls_put32!(io, 0); xls_put32!(io, 4096)
    xls_put32!(io, CFB_ENDOFCHAIN); xls_put32!(io, 0)
    xls_put32!(io, nd == 0 ? CFB_ENDOFCHAIN : difsecs[1]); xls_put32!(io, nd)
    for k in 1:109
        xls_put32!(io, k <= nf ? fatsecs[k] : CFB_FREESECT)
    end
    write(io, stream); write(io, zeros(UInt8, ns * 512 - length(stream)))
    entry(nm, typ, child, start, size) = xls_body() do b
        u = transcode(UInt16, String(nm))
        foreach(x -> xls_put16!(b, x), u); write(b, zeros(UInt8, 64 - 2length(u)))
        xls_put16!(b, isempty(u) ? 0 : 2length(u) + 2); write(b, UInt8[typ, 1])
        xls_put32!(b, CFB_FREESECT); xls_put32!(b, CFB_FREESECT); xls_put32!(b, child)
        write(b, zeros(UInt8, 16 + 4 + 16)); xls_put32!(b, start); xls_put32!(b, size); xls_put32!(b, 0)
    end
    write(io, entry("Root Entry", 5, 1, CFB_ENDOFCHAIN, 0))
    write(io, entry(name, 2, CFB_FREESECT, 0, length(stream)))
    write(io, entry("", 0, CFB_FREESECT, 0, 0)); write(io, entry("", 0, CFB_FREESECT, 0, 0))
    foreach(x -> xls_put32!(io, x), fat)
    rest = nf > 109 ? fatsecs[110:end] : UInt32[]
    for k in 1:nd
        for e in 1:127
            i = (k - 1) * 127 + e
            xls_put32!(io, i <= length(rest) ? rest[i] : CFB_FREESECT)
        end
        xls_put32!(io, k < nd ? difsecs[k+1] : CFB_ENDOFCHAIN)
    end
    take!(io)
end

"""
    xls_bytes(rows; sheet = "Sheet1") -> Vector{UInt8}

An Excel 97-2003 workbook (.xls) of one sheet holding `rows` (strings, numbers, booleans, dates and `nothing`), as
xlwt writes for django-import-export.
"""
xls_bytes(rows; sheet::AbstractString = "Sheet1") = cfb_bytes("Workbook", xls_workbook(rows; sheet = sheet))
