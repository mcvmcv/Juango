# XLSX: one sheet of values, written with XLSX.jl ---------------------------------------------------------------
#
#     write_xlsx("report.xlsx", [["Name", "Born"], ["Ann", Date(1990, 5, 1)]])
#     XlsxResponse(rows; filename = "report.xlsx")              # a download from a view
#
# Numbers, booleans, dates and datetimes (as real Excel dates), and text; `nothing` is an empty
# cell. The first row is bold with `header = true` (the default). For more (formatting, several
# sheets, formulas), use XLSX.jl itself.

# --- zip (ZipArchives.jl: also what XLSX.jl uses) ------------------------------------------------

"A zip archive of `(name, bytes)` entries, stored (not compressed), or deflated with `deflate = true`."
function zip_bytes(entries; deflate::Bool = false)
    io = IOBuffer()
    ZipArchives.ZipWriter(io) do w
        for (name, data) in entries
            ZipArchives.zip_newfile(w, String(name); compress = deflate)
            write(w, data)
            ZipArchives.zip_commitfile(w)
        end
    end
    take!(io)
end

# --- the workbook ---------------------------------------------------------------------------------

"Text without the control characters XML can't hold."
xlsx_string(s) = replace(string(s), r"[\x00-\x08\x0B\x0C\x0E-\x1F]" => "")
excel_serial(d::Date) = Dates.value(d - Date(1899, 12, 30))
excel_serial(d::DateTime) = Dates.value(Date(d) - Date(1899, 12, 30)) + Dates.value(d - DateTime(Date(d))) / 86_400_000

"A value as XLSX.jl writes it: a number, Bool, Date, DateTime or text (`nothing`: an empty cell)."
function xlsx_value(@nospecialize(v), header::Bool)
    v === nothing && return nothing
    v isa TimeZones.ZonedDateTime && (v = DateTime(localtime(v)))
    v isa Bool && return v
    if !header
        v isa Union{Int8,Int16,Int32,Int64,UInt8,UInt16,UInt32} && return Int(v)
        v isa Integer && return typemin(Int) <= v <= typemax(Int) ? Int(v) : string(v)
        v isa AbstractFloat && return isfinite(v) ? Float64(v) : string(v)
        v isa Decimal && return Float64(v)
        v isa Union{Date,DateTime} && return v
    end
    xlsx_string(v isa SafeString ? v.s : display_string(v))
end

"""
    xlsx_bytes(rows; header = true, sheet = "Sheet1") -> Vector{UInt8}

An XLSX workbook of one sheet holding `rows` (each a vector of values), as bytes.
"""
function xlsx_bytes(rows; header::Bool = true, sheet::AbstractString = "Sheet1")
    name = replace(first(xlsx_string(sheet), 31), r"[\[\]:*?/\\]" => "_")      # (characters Excel refuses in a sheet name)
    xf = XLSX.newxlsx(isempty(name) ? "Sheet1" : name)
    ws = xf[1]
    width = 0
    for (i, row) in enumerate(rows)
        for (j, v) in enumerate(row)
            x = xlsx_value(v, header && i == 1)
            x === nothing || (ws[i, j] = x)
            width = max(width, j)
        end
    end
    header && width > 0 && !isempty(rows) && any(!isnothing, first(rows)) &&
        XLSX.setFont(ws, "A1:" * column_letters(width) * "1"; bold = true)
    io = IOBuffer()
    XLSX.writexlsx(io, xf)
    take!(io)
end

function column_letters(n::Int)
    s = ""
    while n > 0
        n, r = divrem(n - 1, 26)
        s = string(Char('A' + r)) * s
    end
    s
end

"Write `rows` to an XLSX file (or IO): see `xlsx_bytes`."
write_xlsx(path::AbstractString, rows; kw...) = write(path, xlsx_bytes(rows; kw...))
write_xlsx(io::IO, rows; kw...) = write(io, xlsx_bytes(rows; kw...))

"""
    XlsxResponse(rows; filename = "data.xlsx", header = true, sheet = "Sheet1")

An XLSX download of `rows` (each a vector of values; the first row a bold header).
"""
function XlsxResponse(rows; filename = "data.xlsx", kw...)
    r = HttpResponse(xlsx_bytes(rows; kw...); content_type = MIME_TYPES[".xlsx"])
    setheader!(r, "Content-Disposition", content_disposition(string(filename); attachment = true))
    r
end

# --- CSV ------------------------------------------------------------------------------------------

"""
    csv_field(v; formulas = false) -> String

`v` as one CSV field: `nothing` is empty, and a field holding a quote, comma, line break or
edge space is quoted. Text starting with `=`, `+`, `-`, `@`, a tab or a carriage return gets a
leading `'`, so a spreadsheet shows it rather than running it as a formula (CSV injection:
a value like `=HYPERLINK(...)` would otherwise come back as a live link); numbers are written
as they are. `formulas = true` leaves text alone.
"""
function csv_field(@nospecialize(v); formulas::Bool = false)
    v === nothing && return ""
    s = v isa SafeString ? v.s : string(v)
    if !formulas && !(v isa Number) && !isempty(s) && first(s) in ('=', '+', '-', '@', '\t', '\r')
        s = "'" * s
    end
    occursin(r"[\",\r\n]", s) || startswith(s, ' ') || endswith(s, ' ') ? "\"" * replace(s, "\"" => "\"\"") * "\"" : s
end
