# Importing redirects from a spreadsheet (Wagtail's redirects base_formats.py, tmp_storages.py and utils.py, and its
# `import_redirects` command): CSV, TSV and XLSX files read into rows, kept between the admin's two steps in a
# temporary file or the cache (`WAGTAIL_REDIRECTS_FILE_STORAGE`: "tmp_file", the default, or "cache").

# --- the rows of a file (Wagtail's base_formats) ---------------------------------------------------------------------

"A file's rows: the first is the headers (Wagtail's Dataset)."
struct RedirectImportDataset
    headers::Vector{Any}
    rows::Vector{Vector{Any}}
end
function RedirectImportDataset(rows::AbstractVector, headers = nothing)
    rs = Vector{Any}[collect(Any, r) for r in rows]
    headers === nothing && (headers = isempty(rs) ? Any[] : popfirst!(rs))
    RedirectImportDataset(collect(Any, headers), rs)
end
Base.length(d::RedirectImportDataset) = length(d.rows)
Base.iterate(d::RedirectImportDataset, i = 1) = i > length(d.rows) ? nothing : (d.rows[i], i + 1)
Base.getindex(d::RedirectImportDataset, r::AbstractRange) = RedirectImportDataset(d.headers, d.rows[intersect(r, eachindex(d.rows))])
Juango.tattr(d::RedirectImportDataset, ::Val{:headers}) = d.headers

"The rows as a table of text, the columns padded (Wagtail's `Dataset.__str__`)."
function dataset_table(d::RedirectImportDataset)
    cell(v) = v === nothing ? "" : string(v)
    table = [String[cell(v) for v in d.headers]]
    widths = Int[length(s) + 1 for s in table[1]]
    for row in d.rows
        cells = String[cell(v) for v in row]
        for (i, s) in enumerate(cells)
            i <= length(widths) ? (widths[i] = max(widths[i], length(s) + 1)) : push!(widths, length(s) + 1)
        end
        push!(table, cells)
    end
    join((join((rpad(s, widths[i]) for (i, s) in enumerate(r)), "| ") for r in table), "\n")
end

"A format redirects are imported from (Wagtail's CSV, TSV and XLSX)."
abstract type RedirectImportFormat end
struct CSVImportFormat <: RedirectImportFormat end
struct TSVImportFormat <: RedirectImportFormat end
struct XLSXImportFormat <: RedirectImportFormat end
format_extension(::CSVImportFormat) = "csv"
format_extension(::TSVImportFormat) = "tsv"
format_extension(::XLSXImportFormat) = "xlsx"
is_binary_format(::RedirectImportFormat) = false
is_binary_format(::XLSXImportFormat) = true

"A file read as UTF-8 text, or a `RedirectImportDecodeError` (Python's UnicodeDecodeError)."
struct RedirectImportDecodeError <: Exception
    msg::String
end
Base.showerror(io::IO, e::RedirectImportDecodeError) = print(io, e.msg)
function utf8_text(data::AbstractVector{UInt8})
    s = String(copy(data))
    isvalid(s) && return s
    i = findfirst(c -> !isvalid(c), collect(s))
    pos = i === nothing ? 0 : sum(ncodeunits, collect(s)[1:i-1]; init = 0)
    throw(RedirectImportDecodeError("'utf-8' codec can't decode byte 0x$(string(data[pos+1]; base = 16, pad = 2)) in position $pos: invalid continuation byte"))
end

"The rows of a file's bytes (Wagtail's `create_dataset`)."
create_dataset(::CSVImportFormat, data) = RedirectImportDataset(Juango.parse_csv(data isa AbstractString ? data : utf8_text(data); unprotect = false))
create_dataset(::TSVImportFormat, data) =
    RedirectImportDataset(Juango.parse_csv(data isa AbstractString ? data : utf8_text(data); delimiter = '\t', unprotect = false))
create_dataset(::XLSXImportFormat, data) = RedirectImportDataset(Juango.read_xlsx(Vector{UInt8}(data)))

"The formats redirects can be imported from, in the order the admin's form numbers them (Wagtail's DEFAULT_FORMATS)."
get_import_formats() = RedirectImportFormat[CSVImportFormat(), XLSXImportFormat(), TSVImportFormat()]
"The file extensions of those (\"csv\", \"xlsx\", \"tsv\")."
get_supported_extensions() = String[format_extension(f) for f in get_import_formats()]
"The format of an extension, or nothing."
function get_format_by_extension(ext::AbstractString)
    i = findfirst(f -> format_extension(f) == lowercase(ext), get_import_formats())
    i === nothing ? nothing : get_import_formats()[i]
end

# --- where a file waits between the two steps (Wagtail's tmp_storages, from django-import-export) ---------------------

abstract type ImportStorage end
"A file in the temporary directory (`name` is its file name there)."
mutable struct ImportTempFolderStorage <: ImportStorage
    name::Union{Nothing,String}
end
ImportTempFolderStorage(; name = nothing) = ImportTempFolderStorage(name)
"A file kept in the default cache for a day (`name` is its key, after the storage's prefix)."
abstract type AbstractImportCacheStorage <: ImportStorage end
mutable struct ImportCacheStorage <: AbstractImportCacheStorage
    name::Union{Nothing,String}
end
ImportCacheStorage(; name = nothing) = ImportCacheStorage(name)
"The redirects importer's cache storage (Wagtail's RedirectsCacheStorage)."
mutable struct RedirectsCacheStorage <: AbstractImportCacheStorage
    name::Union{Nothing,String}
end
RedirectsCacheStorage(; name = nothing) = RedirectsCacheStorage(name)
cache_prefix(::ImportCacheStorage) = "juango-import-export-"
cache_prefix(::RedirectsCacheStorage) = "cms-redirects-"
const IMPORT_CACHE_LIFETIME = 86400

"The file's path (a name with a directory in it is refused: it came from outside)."
function storage_full_path(s::ImportTempFolderStorage)
    s.name === nothing && throw(ArgumentError("the storage has no file yet"))
    basename(s.name) == s.name && !isempty(s.name) && s.name != ".." || throw(ArgumentError("not a temporary file name: $(repr(s.name))"))
    joinpath(tempdir(), s.name)
end
function storage_save!(s::ImportTempFolderStorage, data)
    if s.name === nothing
        path, io = mktemp(tempdir(); cleanup = false)
        close(io)
        s.name = basename(path)
    end
    write(storage_full_path(s), data)
    s
end
storage_read(s::ImportTempFolderStorage) = read(storage_full_path(s))
storage_remove!(s::ImportTempFolderStorage) = (rm(storage_full_path(s); force = true); nothing)

storage_key(s::AbstractImportCacheStorage) = cache_prefix(s) * something(s.name, "")
function storage_save!(s::AbstractImportCacheStorage, data)
    s.name === nothing && (s.name = replace(string(uuid4()), "-" => ""))
    cache_set(storage_key(s), Vector{UInt8}(data); timeout = IMPORT_CACHE_LIFETIME)
    s
end
storage_read(s::AbstractImportCacheStorage) = cache_get(storage_key(s), nothing)
storage_remove!(s::AbstractImportCacheStorage) = (cache_delete(storage_key(s)); nothing)

"The storage type for uploaded files (Wagtail's `get_file_storage`): `WAGTAIL_REDIRECTS_FILE_STORAGE`."
function get_file_storage()
    v = get(settings, :WAGTAIL_REDIRECTS_FILE_STORAGE, "tmp_file")
    v == "tmp_file" && return ImportTempFolderStorage
    v == "cache" && return RedirectsCacheStorage
    throw(ImproperlyConfigured("Invalid file storage, must be either 'tmp_file' or 'cache'"))
end
"Keep an upload's bytes in a new storage (Wagtail's `write_to_file_storage`)."
write_to_file_storage(data, fmt::RedirectImportFormat) = storage_save!(get_file_storage()(), data isa Juango.UploadedFile ? data.data : data)

# --- making redirects from rows (Wagtail's RedirectForm, as the importers use it) -------------------------------------

"The cell of a row (0-based, as the importers count), as text."
row_cell(row, i::Integer) = (0 <= i < length(row) && row[i+1] !== nothing) ? string(row[i+1]) : ""

"The form data of a redirect from an imported row."
function import_row_data(from_link, to_link, permanent::Bool, site)
    d = Dict{String,Any}("old_path" => from_link, "redirect_link" => to_link)
    permanent && (d["is_permanent"] = "on")
    site === nothing || (d["site"] = string(site.id))
    d
end

"A form's errors as one line of text (Wagtail's `form.errors.as_text()`, then `to_readable_errors`)."
form_errors_text(form) = join((e for (_, es) in sort!(collect(form.errors); by = first) for e in es), ", ")

"""
    create_redirects_from_dataset(dataset, from_index, to_index, permanent, site) -> summary

Redirects from the rows' `from_index` and `to_index` columns (0-based), each checked as the admin's form checks it
(Wagtail's): a NamedTuple of `errors` ([from, to, message] each), `errors_count`, `successes` and `total`.
"""
function create_redirects_from_dataset(dataset, from_index::Integer, to_index::Integer, permanent::Bool, site)
    errors = Vector{Any}[]
    successes = total = 0
    for row in dataset
        total += 1
        from_link, to_link = row_cell(row, from_index), row_cell(row, to_index)
        form = redirect_form(; data = import_row_data(from_link, to_link, permanent, site))
        if !Juango.is_valid(form)
            push!(errors, Any[from_link, to_link, form_errors_text(form)])
            continue
        end
        atomic(() -> log_action(save!(form), "wagtail.create"))     # (as Wagtail's import)
        successes += 1
    end
    (; errors, errors_count = length(errors), successes, total)
end

# --- the import_redirects command ---------------------------------------------------------------------------------

"A yes/no answer of the command's --ask (Wagtail's `get_input`): a line of its input, after the question."
function import_get_input(msg)
    io = Juango.command_io()
    print(io.stdout, msg)
    readline(io.stdin)
end

parse_bool_option(v) = v isa Bool ? v : lowercase(strip(string(v))) in ("1", "true", "yes", "y", "on")

function import_redirects_command(opts)
    out = Juango.cmd_stdout()
    src = opts.src
    site = opts.site === nothing || opts.site == 0 ? nothing : get(objects(Site); id = opts.site)
    isfile(src) || throw(Juango.CommandError("Missing file '$src'"))
    filesize(src) > 0 || throw(Juango.CommandError("File '$src' is empty"))
    ext = lstrip(splitext(src)[2], '.')
    fmt = get_format_by_extension(something(opts.format, ext))
    fmt === nothing && throw(Juango.CommandError("Invalid format '$ext'"))
    data = create_dataset(fmt, read(src))
    println(out, "Sample data:")
    println(out, dataset_table(data[1:4]))
    println(out, "--------------")
    site === nothing || println(out, "Using site: ", site.hostname)
    println(out, "Importing redirects:")
    opts.offset === nothing || opts.offset == 0 || (data = data[opts.offset+1:length(data)])
    opts.limit === nothing || opts.limit == 0 || (data = data[1:opts.limit])
    permanent = parse_bool_option(opts.permanent)
    dry_run = opts.dry_run || opts.dry_run_dashed
    errors, successes, skipped, total = String[], 0, 0, 0
    for row in data
        total += 1
        from_link, to_link = row_cell(row, opts.from), row_cell(row, opts.to)
        form = redirect_form(; data = import_row_data(from_link, to_link, permanent, site))
        if !Juango.is_valid(form)
            err = form_errors_text(form)
            println(out, "$total. Error: $from_link -> $to_link (Reason: $err)")
            push!(errors, err)
            continue
        end
        if opts.ask
            answer = import_get_input("$total. Found $from_link -> $to_link Create? y/N: ")
            if !startswith(lowercase(answer), "y")
                skipped += 1
                continue
            end
        else
            println(out, "$total. $from_link -> $to_link")
        end
        if dry_run
            successes += 1
            continue
        end
        save!(form)
        successes += 1
    end
    println(out, "\n")
    println(out, "Found: $total")
    println(out, "Created: $successes")
    println(out, "Skipped : $skipped")
    println(out, "Errors: $(length(errors))")
    nothing
end

function register_import_redirects_command!()
    Juango.register_command!(import_redirects_command, "import_redirects"; help = "Imports redirects from a .csv, .tsv or .xlsx file",
        arguments = [Juango.arg("--src"; required = true, help = "Path to file"),
                     Juango.arg("--site"; type = Int, help = "The site where redirects will be associated"),
                     Juango.arg("--permanent"; type = parse_bool_option, default = true, help = "Save redirects as permanent redirects"),
                     Juango.arg("--from"; type = Int, default = 0, help = "The column where to read from link"),
                     Juango.arg("--to"; type = Int, default = 1, help = "The column where to read to link"),
                     Juango.arg("--dry_run"; action = :store_true, help = "Run only in test mode, will not create redirects"),
                     Juango.arg("--dry-run"; action = :store_true, dest = :dry_run_dashed, help = "Run only in test mode, will not create redirects"),
                     Juango.arg("--ask"; action = :store_true, help = "Ask before creating"),
                     Juango.arg("--format"; choices = get_supported_extensions(), help = "Source file format (csv, tsv or xlsx)"),
                     Juango.arg("--offset"; type = Int, help = "Import starting with index"),
                     Juango.arg("--limit"; type = Int, help = "Limit import to num items")],
        requires_system_checks = String[])
end
