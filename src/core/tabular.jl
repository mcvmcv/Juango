# Reading tables: CSV and XLSX (the other half of xlsx.jl) ------------------------------------------------
#
#     parse_csv(read("people.csv", String))      # rows of strings
#     read_xlsx(read("people.xlsx"))              # rows of the first sheet: strings, numbers, booleans, nothing
#
# Enough for imports from spreadsheets (Excel, LibreOffice, Google Sheets exports): XLSX.jl reads the
# workbook; for anything more (formulas, several sheets, styles), use XLSX.jl itself.

"""
    parse_csv(text; delimiter = ',', unprotect = true) -> Vector{Vector{String}}

The rows of a CSV text (RFC 4180: fields in double quotes may hold the delimiter, quotes doubled,
and line breaks; a byte-order mark is skipped; blank lines are dropped). With `unprotect`, a field
starting with `'` followed by `=`, `+`, `-` or `@` loses the `'` that Juango's CSV exports add
against formula injection (`csv_field`), so an export imports back unchanged.
"""
function parse_csv(text::AbstractString; delimiter::Char = ',', unprotect::Bool = true)
    s = String(text)
    startswith(s, '﻿') && (s = s[nextind(s, 1):end])
    rows = Vector{Vector{String}}()
    row, field = String[], IOBuffer()
    inq, quoted, i, n = false, false, firstindex(s), lastindex(s)
    endfield() = (v = take_string!(field); push!(row, unprotect && !quoted && occursin(r"^'[=+\-@]", v) ? v[2:end] : v); quoted = false)
    endrow() = (all(isempty, row) && length(row) <= 1 || push!(rows, row); row = String[])
    while i <= n
        c = s[i]
        if inq
            if c == '"'
                j = nextind(s, i)
                if j <= n && s[j] == '"'
                    write(field, '"'); i = j
                else
                    inq = false
                end
            else
                write(field, c)
            end
        elseif c == '"'
            inq = quoted = true
        elseif c == delimiter
            endfield()
        elseif c == '\r' || c == '\n'
            endfield(); endrow()
            c == '\r' && (j = nextind(s, i); j <= n && s[j] == '\n') && (i = j)
        else
            write(field, c)
        end
        i = nextind(s, i)
    end
    (position(field) > 0 || !isempty(row)) && (endfield(); endrow())
    rows
end

# --- zip archives (ZipArchives.jl) and XLSX (XLSX.jl) ---

"""
The entries of a zip archive, name => bytes (stored or deflated): those `want` accepts (all by default), each at most
`max_size` bytes inflated (a few compressed MB can inflate to gigabytes: an entry past it is an error, #349, #398;
ZipArchives refuses an entry that inflates past the size the archive gives it).
"""
const UNZIP_MAX_SIZE = 256 * 1024 * 1024
function unzip_entries(data::AbstractVector{UInt8}; want = _ -> true, max_size::Integer = UNZIP_MAX_SIZE)
    z = zip_reader(data)
    out = Dict{String,Vector{UInt8}}()
    for i in 1:ZipArchives.zip_nentries(z)
        name = ZipArchives.zip_name(z, i)
        want(name) || continue
        ZipArchives.zip_uncompressed_size(z, i) > max_size && throw(ArgumentError("zip entry $name is larger than $max_size bytes"))
        out[name] = try
            ZipArchives.zip_readentry(z, i)
        catch e
            e isa InterruptException && rethrow()
            throw(ArgumentError("a damaged zip entry: $name ($(sprint(showerror, e)))"))
        end
    end
    out
end
"A ZipArchives reader of `data`, its errors as ArgumentError (not a zip file, a damaged central directory)."
function zip_reader(data::AbstractVector{UInt8})
    try
        ZipArchives.ZipReader(Vector{UInt8}(data))
    catch e
        e isa InterruptException && rethrow()
        throw(ArgumentError("not a zip file ($(sprint(showerror, e)))"))
    end
end

# (a character reference past Unicode's range is U+FFFD, not an error: #349)
xml_char(n) = (n === nothing || n > 0x10FFFF || 0xD800 <= n <= 0xDFFF) ? "\ufffd" : string(Char(n))
"XML text with its entity and character references replaced, in one pass (`&amp;lt;` is `&lt;`)."
function xml_unescape(s::AbstractString)
    occursin('&', s) || return String(s)
    replace(s, r"&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);" => function (m)
        e = m[2:end-1]
        e == "amp" ? "&" : e == "lt" ? "<" : e == "gt" ? ">" : e == "quot" ? "\"" : e == "apos" ? "'" :
        xml_char(startswith(e, "#x") ? tryparse(Int, e[3:end]; base = 16) : tryparse(Int, e[2:end]))
    end)
end

# --- XML (libxml2, through EzXML.jl) ---

# (EzXML keeps libxml2's errors in one global stack: parse one document at a time)
const XML_PARSE_LOCK = ReentrantLock()

"""
    libxml_tree(mk, src; keep_space = (name -> true), prefixes = Dict()) -> the root element, or `nothing` if empty

Parse XML with libxml2 (no DTD: see `libxml_source`; libxml2's limits on depth and size), then build a tree of
`mk(name, attrs, children)`: names with their prefix (`w:p`), attributes by prefixed name, children the elements and
text (CDATA as text) in order. A text node of whitespace alone is kept only in an element for which
`keep_space(name)` is true. `prefixes` (namespace URI => prefix) names a namespace's elements and attributes
whatever prefix the document gave it; other namespaces keep the document's. Not well-formed XML is an ArgumentError.
"""
function libxml_tree(mk, src::AbstractString; keep_space = _ -> true, prefixes = Dict{String,String}())
    s = libxml_source(src)
    isempty(strip(s)) && return nothing
    lock(XML_PARSE_LOCK) do
        doc = try
            EzXML.parsexml(s)
        catch e
            e isa InterruptException && rethrow()
            throw(ArgumentError("not well-formed XML: " * (e isa EzXML.XMLError ? e.message : sprint(showerror, e))))
        end
        EzXML.hasroot(doc) || return nothing
        pre = Dict{String,String}("http://www.w3.org/XML/1998/namespace" => "xml")
        merge!(pre, prefixes)
        libxml_node(mk, EzXML.root(doc), pre, keep_space)
    end
end
"""
The XML text libxml2 is given: UTF-8 (a document declared ISO-8859-1 is converted; other encodings are refused), its
declaration saying so, and no DTD. A `<!DOCTYPE` is refused, as Django's XML deserializer (defusedxml's
DTDForbidden): it is what entity expansion and external entities need, and EzXML's finalizer never ends on a
document whose DTD entity is referenced. Checked on the text before parsing, which is why the encoding is fixed.
"""
function libxml_source(src::AbstractString)
    s = String(src)
    startswith(s, "\ufeff") && (s = s[nextind(s, 1):end])
    decl = match(r"^\s*<\?xml\b[^>]*?\bencoding\s*=\s*[\"']([A-Za-z0-9._-]+)[\"']", s)
    enc = decl === nothing ? "utf-8" : lowercase(decl[1])
    if enc in ("iso-8859-1", "latin1", "latin-1", "iso_8859-1", "l1")
        s = String(map(Char, codeunits(s)))                       # (each byte is its code point)
    elseif !(enc in ("utf-8", "utf8", "us-ascii", "ascii"))
        throw(ArgumentError("XML in the $(decl[1]) encoding isn't supported: save it as UTF-8"))
    end
    isvalid(s) || throw(ArgumentError("not well-formed XML: not valid UTF-8"))
    occursin('\0', s) && throw(ArgumentError("not well-formed XML: a NUL character"))
    decl === nothing || (s = replace(s, r"^(\s*<\?xml\b[^>]*?\bencoding\s*=\s*)[\"'][A-Za-z0-9._-]+[\"']" => s"\1\"UTF-8\"", count = 1))
    occursin("<!DOCTYPE", s) && throw(ArgumentError("DTDs are forbidden in XML Juango reads (<!DOCTYPE)"))
    s
end
function libxml_qname(n, prefixes::Dict{String,String}, elem)
    name = EzXML.nodename(n)
    EzXML.hasnamespace(n) || return name
    uri = EzXML.namespace(n)
    p = get(prefixes, uri, nothing)
    if p === nothing
        k = findfirst(x -> x.second == uri, EzXML.namespaces(elem))
        p = prefixes[uri] = k === nothing ? "" : EzXML.namespaces(elem)[k].first
    end
    isempty(p) ? name : p * ":" * name
end
function libxml_node(mk, n, prefixes::Dict{String,String}, keep_space)
    name = libxml_qname(n, prefixes, n)
    attrs = Dict{String,String}()
    for a in EzXML.eachattribute(n)
        attrs[libxml_qname(a, prefixes, n)] = EzXML.nodecontent(a)
    end
    children = Any[]
    for c in EzXML.eachnode(n)
        if EzXML.iselement(c)
            push!(children, libxml_node(mk, c, prefixes, keep_space))
        elseif EzXML.istext(c) || EzXML.iscdata(c)
            t = EzXML.nodecontent(c)
            (EzXML.iscdata(c) || !isempty(strip(t)) || (!isempty(t) && keep_space(name))) && push!(children, t)
        end
    end
    mk(name, attrs, children)
end

"""
    read_xlsx(data::Vector{UInt8}; sheet = 1) -> Vector{Vector{Any}}

The rows of a worksheet (the first, or `sheet` by number or name) of an XLSX file, read by XLSX.jl: strings,
numbers (Int when whole), booleans, dates (`Date`, or `DateTime` to the second, as XLSX.jl reads a date-time cell)
and `nothing` for empty cells, from cell A1, padded to the widest row.
"""
function read_xlsx(data::AbstractVector{UInt8}; sheet = 1)
    z = zip_reader(data)                       # (every part's size checked before XLSX.jl inflates it: #349)
    for i in 1:ZipArchives.zip_nentries(z)
        ZipArchives.zip_uncompressed_size(z, i) > UNZIP_MAX_SIZE &&
            throw(ArgumentError("zip entry $(ZipArchives.zip_name(z, i)) is larger than $UNZIP_MAX_SIZE bytes"))
    end
    xf = try
        XLSX.readxlsx(IOBuffer(Vector{UInt8}(data)))
    catch e
        e isa InterruptException && rethrow()
        throw(ArgumentError("not a readable XLSX file: $(sprint(showerror, e))"))
    end
    names = XLSX.sheetnames(xf)
    isempty(names) && throw(ArgumentError("the workbook has no sheets"))
    ws = if sheet isa Integer
        1 <= sheet <= length(names) || throw(ArgumentError("no sheet $sheet (the workbook has $(length(names)))"))
        xf[names[sheet]]
    else
        string(sheet) in names || throw(ArgumentError("no sheet named $(repr(sheet))"))
        xf[string(sheet)]
    end
    dim = XLSX.get_dimension(ws)
    cells = dim === nothing ? Matrix{Any}(undef, 0, 0) :
            XLSX.getdata(ws, XLSX.CellRange(XLSX.CellRef(1, 1), dim.stop))
    rows = Vector{Vector{Any}}()
    for i in axes(cells, 1)
        row = Any[xlsx_cell_value(cells[i, j]) for j in axes(cells, 2)]
        while !isempty(row) && row[end] === nothing
            pop!(row)
        end
        push!(rows, row)
    end
    while !isempty(rows) && all(isnothing, rows[end])      # trailing empty rows
        pop!(rows)
    end
    w = isempty(rows) ? 0 : maximum(length, rows)
    foreach(r -> append!(r, fill(nothing, w - length(r))), rows)
    rows
end
xlsx_cell_value(::Missing) = nothing
xlsx_cell_value(x::AbstractFloat) = isinteger(x) && abs(x) < 2^53 ? Int(x) : Float64(x)
xlsx_cell_value(x::Integer) = x isa Bool ? x : Int(x)
xlsx_cell_value(x::AbstractString) = String(x)
xlsx_cell_value(x) = x

"An Excel date serial (a cell of a date column) as a Date, or a DateTime when it has a time of day (a Date or DateTime: itself)."
excel_date(x::Union{Date,DateTime}) = x
function excel_date(x::Real)
    d = Date(1899, 12, 30) + Day(floor(Int, x))
    f = x - floor(x)
    f == 0 ? d : DateTime(d) + Millisecond(round(Int, f * 86_400_000))
end
