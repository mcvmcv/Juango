# Requests & responses ---------------------------------------------------------------

# The lists of a QueryDict, keeping the order keys were first given in (as Django's, so a query
# string re-encodes as it came). A Dict{String,Vector{String}} otherwise.
struct OrderedLists <: AbstractDict{String,Vector{String}}
    order::Vector{String}
    d::Dict{String,Vector{String}}
end
OrderedLists() = OrderedLists(String[], Dict{String,Vector{String}}())
Base.getindex(l::OrderedLists, k) = l.d[k]
Base.setindex!(l::OrderedLists, v, k) = (k = String(k); haskey(l.d, k) || push!(l.order, k); l.d[k] = v; l)
Base.delete!(l::OrderedLists, k) = (haskey(l.d, k) && (delete!(l.d, k); filter!(!=(k), l.order)); l)
Base.haskey(l::OrderedLists, k) = haskey(l.d, k)
Base.get(l::OrderedLists, k, default) = get(l.d, k, default)
Base.get!(l::OrderedLists, k, default) = haskey(l.d, k) ? l.d[k] : (l[k] = default; default)
Base.length(l::OrderedLists) = length(l.order)
Base.keys(l::OrderedLists) = copy(l.order)
Base.values(l::OrderedLists) = [l.d[k] for k in l.order]
Base.empty!(l::OrderedLists) = (empty!(l.order); empty!(l.d); l)
Base.iterate(l::OrderedLists, i = 1) = i > length(l.order) ? nothing : (l.order[i] => l.d[l.order[i]], i + 1)
Base.copy(l::OrderedLists) = OrderedLists(copy(l.order), Dict(k => copy(v) for (k, v) in l.d))

"""
    QueryDict

A multi-valued dict of form / query-string data. `qd["k"]` returns the last value,
`getlist(qd, "k")` returns all values; keys keep their order. As Django's: `setlist!`,
`appendlist!`, `setlistdefault!`, `lists`, `update!` (which appends) and `urlencode(qd; safe)`.
"""
struct QueryDict <: AbstractDict{String,String}
    data::OrderedLists
end
QueryDict() = QueryDict(OrderedLists())

# (text that isn't UTF-8, from %ff and the like, has U+FFFD in its place, as Django's decoding with errors="replace")
valid_text(s::AbstractString) = isvalid(s) ? String(s) : String(map(c -> isvalid(c) ? c : '\ufffd', s))

function QueryDict(qs::AbstractString)
    q = QueryDict()
    for part in split(qs, '&'; keepempty = false)
        k, v = occursin('=', part) ? split(part, '='; limit = 2) : (part, "")
        push!(get!(q.data, valid_text(urlunquote(k)), String[]), valid_text(urlunquote(v)))
    end
    q
end

function QueryDict(d::Union{AbstractDict,AbstractVector{<:Pair}})
    q = QueryDict()
    for (k, v) in d
        q.data[string(k)] = v isa AbstractVector ? String[string(x) for x in v] : [string(v)]
    end
    q
end

Base.getindex(q::QueryDict, k::AbstractString) = last(q.data[k])
Base.getindex(q::QueryDict, k::Symbol) = q[string(k)]
Base.get(q::QueryDict, k::AbstractString, default) = haskey(q.data, k) ? last(q.data[k]) : default
Base.get(q::QueryDict, k::Symbol, default) = get(q, string(k), default)
Base.haskey(q::QueryDict, k::AbstractString) = haskey(q.data, k)
Base.haskey(q::QueryDict, k::Symbol) = haskey(q.data, string(k))
Base.length(q::QueryDict) = length(q.data)
Base.keys(q::QueryDict) = keys(q.data)
function Base.iterate(q::QueryDict, st...)
    r = iterate(q.data, st...)
    r === nothing && return nothing
    (r[1].first => last(r[1].second)), r[2]
end
Base.setindex!(q::QueryDict, v, k::AbstractString) = (q.data[k] = [string(v)]; q)
Base.setindex!(q::QueryDict, v, k::Symbol) = (q[string(k)] = v)
Base.delete!(q::QueryDict, k) = (delete!(q.data, string(k)); q)
Base.empty!(q::QueryDict) = (empty!(q.data); q)
"The key's last value, removed with its list (`default` if missing)."
Base.pop!(q::QueryDict, k) = (v = q[string(k)]; delete!(q, k); v)
Base.pop!(q::QueryDict, k, default) = haskey(q, string(k)) ? pop!(q, k) : default
"The key's last value, setting it to `default` first if it's missing (Django's setdefault)."
Base.get!(q::QueryDict, k, default) = (haskey(q, string(k)) || (q[string(k)] = default); q[string(k)])
"All values submitted for key `k`."
getlist(q::QueryDict, k) = get(q.data, string(k), String[])
"Replace the key's values (Django's setlist)."
setlist!(q::QueryDict, k, vs) = (q.data[string(k)] = String[string(v) for v in vs]; q)
"Add a value to the key's list (Django's appendlist)."
appendlist!(q::QueryDict, k, v) = (push!(get!(q.data, string(k), String[]), string(v)); q)
"The key's list, set to `default` first if it's missing (Django's setlistdefault)."
setlistdefault!(q::QueryDict, k, default = String[]) = get!(q.data, string(k), String[string(v) for v in default])
"Each key with all its values, in order (Django's lists())."
lists(q::QueryDict) = [k => copy(v) for (k, v) in q.data]
"Add another dict's values to the lists, as Django's QueryDict.update (it appends, not replaces)."
function update!(q::QueryDict, other)
    for (k, v) in (other isa QueryDict ? lists(other) : pairs_of(other))
        for x in (v isa AbstractVector ? v : [v])
            appendlist!(q, k, x)
        end
    end
    q
end

"""
    get(q::QueryDict, key, T) -> T or nothing
    getlist(q::QueryDict, key, T) -> Vector{T}

A parameter as a `T` (`Int` and other integers, `Float64`, `Decimal`, `Bool`, `Date`, `DateTime`,
`UUID`, `String`), or `nothing` when it's missing, blank or doesn't parse: `get(req.POST, "id", Int)`.
`getlist` drops the values that don't parse. (For a 400 on junk instead, see `query_param`.)
"""
Base.get(q::QueryDict, k::AbstractString, ::Type{T}) where {T<:Union{Number,Bool,Dates.TimeType,UUID,AbstractString}} =
    parse_param(T, get(q, string(k), nothing))
getlist(q::QueryDict, k, ::Type{T}) where {T} = T[v for v in (parse_param(T, s) for s in getlist(q, k)) if v !== nothing]
parse_param(::Type, ::Nothing) = nothing
function parse_param(::Type{T}, raw::AbstractString) where {T}
    s = strip(raw)
    isempty(s) && return nothing
    T <: AbstractString && return T(s)
    T === Bool && return lowercase(s) in ("1", "true", "on", "yes", "y") ? true : lowercase(s) in ("0", "false", "off", "no", "n") ? false : nothing
    T <: Union{Number,UUID} && return tryparse(T, s)
    T === Date && return parse_input_datetime(s, :date)
    T === DateTime && return parse_input_datetime(s, :datetime)
    nothing
end
Base.copy(q::QueryDict) = QueryDict(copy(q.data))
"""
    urlencode(q::QueryDict; safe = "")

Re-encode as a query string, keys in their order, as Django's: spaces as `+`; or, with characters in `safe` (e.g.
"/") left as they are, quoted as Python's `quote` (spaces as `%20`).
"""
function urlencode(q::QueryDict; safe::AbstractString = "")
    enc(s) = isempty(safe) ? quote_plus(s) : py_quote(s, safe)            # (Django's: urlencode, or quote(s, safe))
    join([enc(k) * "=" * enc(v) for (k, vs) in q.data for v in vs], "&")
end

"""
    Request

An incoming HTTP request. Notable fields: `method`, `path`, `GET`, `POST`,
`COOKIES`, `session`, `user`, `resolver_match`, and `meta` for arbitrary
per-request data set by middleware.
"""
mutable struct Request
    method::String
    path::String
    query_string::String
    headers::Dict{String,String}
    body::Vector{UInt8}
    GET::QueryDict
    POST::QueryDict
    COOKIES::Dict{String,String}
    session::Any
    user::Any
    resolver_match::Any
    meta::Dict{Symbol,Any}
end

"""
    client_ip(req) -> String or nothing

The client's address: the socket's peer, or with `NUM_PROXIES = n` (the reverse proxies in front of the
app, as DRF's setting) the address the outermost of them saw, the n-th `X-Forwarded-For` entry from the
right. The entries to its left are the client's to write, so they're never trusted: without NUM_PROXIES
behind a proxy every client has the proxy's address (axes, ratelimit and the API throttles key on this).
"""
function client_ip(req)
    peer = get(req.meta, :remote_addr, nothing)
    n = get(settings, :NUM_PROXIES, nothing)
    (n === nothing || n == 0) && return peer === nothing ? nothing : string(peer)
    xff = get(req.headers, "x-forwarded-for", nothing)
    xff === nothing && return peer === nothing ? nothing : string(peer)
    addrs = [strip(a) for a in split(xff, ',') if !isempty(strip(a))]
    isempty(addrs) && return peer === nothing ? nothing : string(peer)
    String(addrs[end - min(Int(n), length(addrs)) + 1])
end

function Request(method::AbstractString, target::AbstractString;
                 headers = Dict{String,String}(), body = UInt8[], remote_addr = "127.0.0.1", body_file = nothing)
    p, q = occursin('?', target) ? split(target, '?'; limit = 2) : (target, "")
    hdrs = Dict{String,String}(lowercase(string(k)) => string(v) for (k, v) in pairs_of(headers))
    body = body isa AbstractString ? Vector{UInt8}(codeunits(body)) : Vector{UInt8}(body)
    path = percent_decode(String(p))
    isempty(path) && (path = "/")
    req = Request(uppercase(method), path, String(q), hdrs, body, QueryDict(q), QueryDict(),
                  parse_cookies(get(hdrs, "cookie", "")), nothing, nothing, nothing,
                  Dict{Symbol,Any}(:remote_addr => remote_addr))
    # (a body the server spooled to a temporary file: read from there, when asked for)
    body_file === nothing || (req.meta[:body_file] = String(body_file))
    # (as Django's _load_post_and_files: only a POST's form content types fill req.POST; any other body, or one
    # without a Content-Type, or a PUT's or PATCH's, stays in req.body: parse_form_body reads those)
    ctype = lowercase(get(hdrs, "content-type", ""))
    if req.method != "POST"
    elseif startswith(ctype, "application/x-www-form-urlencoded")
        body_file === nothing ? (req.POST = QueryDict(String(copy(body)))) : (req.meta[:post_pending] = :urlencoded)
    elseif startswith(ctype, "multipart/form-data")
        req.meta[:post_pending] = :multipart          # (parsed when req.POST or req.FILES is read, as Django's)
    end
    req
end

"""
    parse_cookies(header) -> Dict{String,String}

A Cookie header's cookies, as Django's `parse_cookie` (and the browsers) read it: `;`-separated
`name=value` pairs, a chunk without `=` being a value with an empty name, later names winning,
and quoted values unquoted (`"a\\073b"` is `a;b`).
"""
function parse_cookies(s::AbstractString)
    d = Dict{String,String}()
    for chunk in split(s, ';')
        k, v = occursin('=', chunk) ? split(chunk, '='; limit = 2) : ("", chunk)
        k, v = strip(k), strip(v)
        (isempty(k) && isempty(v)) || (d[String(k)] = cookie_unquote(v))
    end
    d
end
"Python's http.cookies._unquote: a quoted value without its quotes, \\ooo (octal) and \\x escapes read."
function cookie_unquote(v::AbstractString)
    (length(v) >= 2 && startswith(v, '"') && endswith(v, '"')) || return String(v)
    s = v[nextind(v, 1):prevind(v, lastindex(v))]
    replace(s, r"\\[0-3][0-7][0-7]" => m -> string(Char(parse(Int, m[2:end]; base = 8))), r"\\(.)" => s"\1")
end
# Python's http.cookies._LegalChars: other characters make the value quoted, with octal escapes
const COOKIE_LEGAL = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#\$%&'*+-.^_`|~:")
"A cookie value as Python's SimpleCookie writes it: as it is, or quoted with `;`, `,`, spaces and the like as \\ooo."
function cookie_quote(v::AbstractString)
    all(in(COOKIE_LEGAL), v) && return String(v)
    io = IOBuffer()
    print(io, '"')
    for c in v
        if c == '"' || c == '\\'
            print(io, '\\', c)
        elseif c in COOKIE_LEGAL || UInt32(c) > 0xff
            print(io, c)
        else
            print(io, '\\', string(UInt32(c); base = 8, pad = 3))
        end
    end
    print(io, '"')
    take_string!(io)
end

"""
    UploadedFile(name, data; content_type="application/octet-stream")

A file from a multipart upload (`req.FILES["avatar"]`): `name`, `content_type`, `size` and
the bytes (`read(f)`). Also used to post files with the test `Client`.
"""
struct UploadedFile
    name::String
    content_type::String
    bytes::Union{Nothing,Vector{UInt8}}   # in memory, or
    path::Union{Nothing,String}           # a temporary file (big uploads; see FILE_UPLOAD_HANDLERS)
    filesize::Int
    charset::Union{Nothing,String}        # the part's Content-Type charset, as Django's
    content_type_extra::Dict{String,String}   # its other Content-Type parameters (Django's content_type_extra)
end
UploadedFile(name::String, content_type::String, bytes, path, filesize::Int) =
    UploadedFile(name, content_type, bytes, path, filesize, nothing, Dict{String,String}())
UploadedFile(name, data; content_type = "application/octet-stream") =
    (b = data isa AbstractString ? Vector{UInt8}(codeunits(data)) : Vector{UInt8}(data);
     UploadedFile(string(name), string(content_type), b, nothing, length(b)))
"An upload kept in a temporary file (Django's `TemporaryUploadedFile`)."
TemporaryUploadedFile(name, path; content_type = "application/octet-stream") =
    UploadedFile(string(name), string(content_type), nothing, String(path), filesize(path))
Base.read(f::UploadedFile) = (b = getfield(f, :bytes); b === nothing ? read(getfield(f, :path)) : copy(b))
Base.read(f::UploadedFile, ::Type{String}) = String(read(f))
Base.size(f::UploadedFile) = getfield(f, :filesize)
"The temporary file holding a big upload, or `nothing` when it's in memory."
temporary_file_path(f::UploadedFile) = getfield(f, :path)
Base.getproperty(f::UploadedFile, s::Symbol) = s === :size ? getfield(f, :filesize) : s === :data ? read(f) : getfield(f, s)
Base.show(io::IO, f::UploadedFile) = print(io, "<UploadedFile ", repr(f.name), " (", f.size, " bytes", f.path === nothing ? "" : ", on disk", ")>")

# --- upload handlers: Django's streaming upload handler API --------------------------------------------
#
# A multipart body is read a chunk at a time (64 KiB) and each file's data handed to the request's upload handlers
# (`req.upload_handlers`, made from FILE_UPLOAD_HANDLERS for each request), as Django's MultiPartParser does: a handler
# is a `FileUploadHandler` with methods of `new_file`, `receive_data_chunk`, `file_complete` and optionally
# `handle_raw_input`, `upload_complete`, `upload_interrupted` and `chunk_size`. The defaults keep a request of up to
# FILE_UPLOAD_MAX_MEMORY_SIZE bytes in memory and write the files of a bigger one to temporary files.

"""
    StopUpload(; connection_reset = false)

Django's: thrown by an upload handler to stop the upload. The files completed so far are kept; the rest of the body
is ignored.
"""
struct StopUpload <: Exception
    connection_reset::Bool
end
StopUpload(; connection_reset::Bool = false) = StopUpload(connection_reset)
Base.showerror(io::IO, e::StopUpload) =
    print(io, e.connection_reset ? "StopUpload: Halt current upload." : "StopUpload: Consume request data, then halt.")
"Django's SkipFile: thrown by an upload handler (from `new_file` or `receive_data_chunk`) to leave this file out."
struct SkipFile <: Exception end
"Django's StopFutureHandlers: thrown from `new_file` by a handler that takes the file, so the handlers after it aren't told of it."
struct StopFutureHandlers <: Exception end

"""
    FileUploadHandler

Django's upload handler base: subtype it and define (each with a fallback)

- `chunk_size(h)`: the most bytes handed over at once (64 KiB; the parser uses the smallest of the handlers');
- `handle_raw_input(h, input::IO, req, content_length, boundary, encoding)`: called first; return `(POST, FILES)` to
  parse the body yourself, or `nothing`;
- `new_file(h, field_name, file_name, content_type, content_length, charset, content_type_extra)`: a file starts
  (throw `StopFutureHandlers()` to keep it from the handlers after this one, `SkipFile()` to skip it);
- `receive_data_chunk(h, data::Vector{UInt8}, start)`: return the data for the next handler, or `nothing` to keep it;
- `file_complete(h, file_size)`: return an `UploadedFile`, or `nothing` to let the next handler give one;
- `upload_complete(h)`, `upload_interrupted(h)`: the body is done, or ended in the middle of a file.

`throw(StopUpload())` stops the upload. A handler is made for each request: put a type (called with the request
if it has such a method, else with nothing) or a function `req -> handler` in FILE_UPLOAD_HANDLERS, or an instance
(copied for each request).
"""
abstract type FileUploadHandler end
chunk_size(::FileUploadHandler) = 64 * 1024
handle_raw_input(::FileUploadHandler, input, req, content_length, boundary, encoding) = nothing
new_file(::FileUploadHandler, field_name, file_name, content_type, content_length, charset, content_type_extra) = nothing
receive_data_chunk(h::FileUploadHandler, data, start) =
    throw(ArgumentError("$(nameof(typeof(h))) must provide a receive_data_chunk method"))
file_complete(h::FileUploadHandler, file_size) = throw(ArgumentError("$(nameof(typeof(h))) must provide a file_complete method"))
upload_complete(::FileUploadHandler) = nothing
upload_interrupted(::FileUploadHandler) = nothing
"Drop what a handler holds of a file not handed over (a temporary file): a skipped, stopped or failed upload."
discard_partial!(::FileUploadHandler) = nothing

"The file a handler is receiving: what `new_file` was told."
const UploadFileInfo = NamedTuple{(:field_name, :file_name, :content_type, :charset, :content_type_extra),
                                  Tuple{String,String,String,Union{Nothing,String},Dict{String,String}}}
upload_info(field_name, file_name, content_type, charset, extra) =
    UploadFileInfo((String(field_name), String(file_name), String(content_type), charset === nothing ? nothing : String(charset),
                    Dict{String,String}(extra === nothing ? () : extra)))

"""
    MemoryFileUploadHandler()

Django's: keeps the files of a request of up to `FILE_UPLOAD_MAX_MEMORY_SIZE` bytes (the whole body) in memory and
takes them from the handlers after it; a bigger request's files go on to them.
"""
mutable struct MemoryFileUploadHandler <: FileUploadHandler
    activated::Bool
    buf::IOBuffer
    info::Union{Nothing,UploadFileInfo}
end
MemoryFileUploadHandler() = MemoryFileUploadHandler(false, IOBuffer(), nothing)
function handle_raw_input(h::MemoryFileUploadHandler, input, req, content_length, boundary, encoding)
    h.activated = content_length !== nothing && content_length <= something(get(settings, :FILE_UPLOAD_MAX_MEMORY_SIZE, nothing), typemax(Int))
    nothing
end
function new_file(h::MemoryFileUploadHandler, field_name, file_name, content_type, content_length, charset, content_type_extra)
    h.activated || return nothing
    h.buf = IOBuffer()
    h.info = upload_info(field_name, file_name, content_type, charset, content_type_extra)
    throw(StopFutureHandlers())
end
receive_data_chunk(h::MemoryFileUploadHandler, data, start) = h.activated ? (write(h.buf, data); nothing) : data
function file_complete(h::MemoryFileUploadHandler, file_size)
    (h.activated && h.info !== nothing) || return nothing
    i = h.info
    h.info = nothing
    UploadedFile(i.file_name, i.content_type, take!(h.buf), nothing, Int(file_size), i.charset, i.content_type_extra)
end

"""
    TemporaryFileUploadHandler()

Django's: writes each file, as it arrives, to a temporary file in `FILE_UPLOAD_TEMP_DIR` (removed when the request
is done; `temporary_file_path(f)` gives it).
"""
mutable struct TemporaryFileUploadHandler <: FileUploadHandler
    path::Union{Nothing,String}
    io::Union{Nothing,IOStream}
    info::Union{Nothing,UploadFileInfo}
end
TemporaryFileUploadHandler() = TemporaryFileUploadHandler(nothing, nothing, nothing)
function new_file(h::TemporaryFileUploadHandler, field_name, file_name, content_type, content_length, charset, content_type_extra)
    discard_partial!(h)
    dir = something(get(settings, :FILE_UPLOAD_TEMP_DIR, nothing), tempdir())
    h.path, h.io = mktemp(dir; cleanup = false)
    h.info = upload_info(field_name, file_name, content_type, charset, content_type_extra)
    nothing
end
receive_data_chunk(h::TemporaryFileUploadHandler, data, start) = (h.io === nothing || write(h.io, data); nothing)
function file_complete(h::TemporaryFileUploadHandler, file_size)
    (h.io === nothing || h.info === nothing) && return nothing
    close(h.io)
    i, p = h.info, h.path
    h.io = h.path = h.info = nothing                 # (handed over: the request removes it when it's done)
    UploadedFile(i.file_name, i.content_type, nothing, p, Int(file_size), i.charset, i.content_type_extra)
end
upload_interrupted(h::TemporaryFileUploadHandler) = discard_partial!(h)
function discard_partial!(h::TemporaryFileUploadHandler)
    h.io === nothing || close(h.io)
    h.path === nothing || rm(h.path; force = true)
    h.io = h.path = h.info = nothing
    nothing
end

# Before the handler API, a handler was any value with a method `upload_file(handler, field, name, content_type,
# data)` given the whole file; such a handler still works: it gets the file when it's complete (in memory).
upload_file(h, field, name, content_type, data) = nothing
mutable struct LegacyUploadHandler <: FileUploadHandler
    handler::Any
    buf::IOBuffer
    info::Union{Nothing,UploadFileInfo}
end
function new_file(h::LegacyUploadHandler, field_name, file_name, content_type, content_length, charset, content_type_extra)
    h.buf = IOBuffer()
    h.info = upload_info(field_name, file_name, content_type, charset, content_type_extra)
    nothing
end
receive_data_chunk(h::LegacyUploadHandler, data, start) = (write(h.buf, data); data)
function file_complete(h::LegacyUploadHandler, file_size)
    i = h.info
    i === nothing && return nothing
    h.info = nothing
    f = upload_file(h.handler, i.field_name, i.file_name, i.content_type, take!(h.buf))
    f isa UploadedFile || return nothing
    UploadedFile(getfield(f, :name), getfield(f, :content_type), getfield(f, :bytes), getfield(f, :path), getfield(f, :filesize),
                 i.charset, i.content_type_extra)
end

const DEFAULT_UPLOAD_HANDLERS = (MemoryFileUploadHandler, TemporaryFileUploadHandler)
"A FILE_UPLOAD_HANDLERS entry as a handler for one request."
function make_upload_handler(h, req)
    h isa FileUploadHandler && return deepcopy(h)
    h isa Type && (x = applicable(h, req) ? h(req) : h(); return as_upload_handler(x))
    h isa Function && return as_upload_handler(h(req))
    as_upload_handler(h)
end
as_upload_handler(h) = h isa FileUploadHandler ? h : LegacyUploadHandler(h, IOBuffer(), nothing)

"`req.upload_handlers` once the upload has been parsed: changing it is an error, as Django's ImmutableList."
struct ProcessedUploadHandlers <: AbstractVector{Any}
    handlers::Vector{Any}
end
Base.size(h::ProcessedUploadHandlers) = size(h.handlers)
Base.getindex(h::ProcessedUploadHandlers, i::Int) = h.handlers[i]
upload_handlers_frozen(_...) = throw(ErrorException("You cannot alter upload handlers after the upload has been processed."))
Base.setindex!(h::ProcessedUploadHandlers, v, i::Int) = upload_handlers_frozen()
Base.push!(h::ProcessedUploadHandlers, v...) = upload_handlers_frozen()
Base.pushfirst!(h::ProcessedUploadHandlers, v...) = upload_handlers_frozen()
Base.insert!(h::ProcessedUploadHandlers, i::Integer, v) = upload_handlers_frozen()
Base.append!(h::ProcessedUploadHandlers, v) = upload_handlers_frozen()
Base.empty!(h::ProcessedUploadHandlers) = upload_handlers_frozen()
Base.deleteat!(h::ProcessedUploadHandlers, i) = upload_handlers_frozen()
Base.pop!(h::ProcessedUploadHandlers) = upload_handlers_frozen()
Base.popfirst!(h::ProcessedUploadHandlers) = upload_handlers_frozen()

"""
    req.upload_handlers

The handlers this request's uploads go through (Django's `request.upload_handlers`), made from FILE_UPLOAD_HANDLERS
when first asked for. Change it (`pushfirst!(req.upload_handlers, ProgressHandler(req))`, or assign a vector) before
`req.POST` or `req.FILES` is read; CsrfViewMiddleware reads `req.POST`, so such a view is `csrf_exempt` and checks
the token itself (`csrf_protect`), as in Django.
"""
function request_upload_handlers(r::Request)
    meta = getfield(r, :meta)
    hs = get(meta, :upload_handlers, nothing)
    hs === nothing || return hs
    hs = Any[make_upload_handler(h, r) for h in something(get(settings, :FILE_UPLOAD_HANDLERS, nothing), DEFAULT_UPLOAD_HANDLERS)]
    meta[:upload_handlers] = hs
end
function set_upload_handlers!(r::Request, v)
    get(getfield(r, :meta), :upload_handlers, nothing) isa ProcessedUploadHandlers &&
        throw(ErrorException("You cannot set the upload handlers after the upload has been processed."))
    getfield(r, :meta)[:upload_handlers] = Any[as_upload_handler(h) for h in v]
end

"Remove the temporary files of a request's uploads, and the spooled body."
function cleanup_uploads(req)
    meta = getfield(req, :meta)
    for fs in values(get(meta, :FILES, FileDict()).data), f in fs
        p = getfield(f, :path)
        p === nothing || rm(p; force = true)
    end
    io = get(meta, :body_io, nothing)
    io === nothing || close(io)
    p = get(meta, :body_file, nothing)
    p === nothing || rm(p; force = true)
    nothing
end

"Uploaded files by field name (several per name for `multiple` inputs): `get(req.FILES, \"doc\", nothing)`, `getlist`."
struct FileDict
    data::Dict{String,Vector{UploadedFile}}
end
FileDict() = FileDict(Dict{String,Vector{UploadedFile}}())
Base.get(d::FileDict, k, default) = (v = get(d.data, string(k), nothing); v === nothing || isempty(v) ? default : first(v))
Base.getindex(d::FileDict, k) = (v = get(d, k, nothing); v === nothing ? throw(KeyError(k)) : v)
Base.haskey(d::FileDict, k) = haskey(d.data, string(k))
Base.keys(d::FileDict) = keys(d.data)
Base.isempty(d::FileDict) = isempty(d.data)
Base.length(d::FileDict) = length(d.data)
getlist(d::FileDict, k) = get(d.data, string(k), UploadedFile[])

"`req.user` before it is needed: AuthenticationMiddleware sets this, and the first read of `req.user` looks the user up."
struct LazyUser end
const LAZY_USER = LazyUser()

function Base.getproperty(r::Request, s::Symbol)
    if s === :POST
        haskey(getfield(r, :meta), :post_pending) && load_post_and_files!(r)
        return getfield(r, :POST)
    end
    if s === :FILES
        haskey(getfield(r, :meta), :post_pending) && load_post_and_files!(r)
        return get(getfield(r, :meta), :FILES, FileDict())
    end
    s === :body && return request_body(r)
    s === :upload_handlers && return request_upload_handlers(r)
    s === :htmx && return htmx_details(r)                 # contrib/htmx.jl
    s === :site && return get(getfield(r, :meta), :site, nothing)       # CurrentSiteMiddleware
    s === :urlconf && return get(getfield(r, :meta), :urlconf, nothing)  # a URLconf for this request (Django's request.urlconf)
    s === :script_name && return request_script_name(r)
    s === :path_info && return path_info(r)
    (s === :exception_reporter_filter || s === :exception_reporter_class || s === :sensitive_post_parameters) &&
        return get(getfield(r, :meta), s, nothing)       # debugpage.jl, as Django's request attributes
    if s === :user
        u = getfield(r, :user)
        u isa LazyUser || return u
        u = get_user(r)
        setfield!(r, :user, u)
        return u
    end
    getfield(r, s)
end
Base.propertynames(r::Request, private::Bool = false) = (fieldnames(Request)..., :FILES, :htmx, :site, :urlconf, :script_name, :path_info, :upload_handlers,
                                                         :exception_reporter_filter, :exception_reporter_class, :sensitive_post_parameters)

"The sub-path the site is served under: FORCE_SCRIPT_NAME without its trailing slash (\"\" for none), as Django's get_script_name."
# (concretely typed, no call on an Any: getproperty(::SettingsProxy) and Request's reach these, and a call on an Any
# would have them invalidated, and all their callers recompiled, by any project's `Base.string` or `isempty` method, #319)
function script_name_setting()::String
    s = get(settings, :FORCE_SCRIPT_NAME, nothing)
    s === nothing && return ""
    str = s isa String ? s : s isa SubString{String} ? String(s) : Base.invokelatest(string, s)::String
    String(rstrip(str, '/'))
end
request_script_name(r::Request)::String = (s = get(getfield(r, :meta), :script_name, nothing); s isa String ? s : script_name_setting())
"""
    req.path_info

The part of the path URLs are resolved against: `req.path` without the script name (FORCE_SCRIPT_NAME),
as Django's. `req.path` is the whole path, for redirects and links.
"""
function path_info(r::Request)
    p = getfield(r, :path)
    s = request_script_name(r)
    isempty(s) && return p
    startswith(p, s) && (ncodeunits(p) == ncodeunits(s) || codeunit(p, ncodeunits(s) + 1) == UInt8('/')) || return p
    rest = p[ncodeunits(s)+1:end]
    isempty(rest) ? "/" : rest
end
"Give the request its script name: a path a proxy passed on without it gets it back, so `req.path` is the whole path."
function apply_script_name!(r::Request)
    s = script_name_setting()
    getfield(r, :meta)[:script_name] = s
    isempty(s) && return r
    p = getfield(r, :path)
    startswith(p, s) && (ncodeunits(p) == ncodeunits(s) || codeunit(p, ncodeunits(s) + 1) == UInt8('/')) || setfield!(r, :path, s * p)
    r
end
function Base.setproperty!(r::Request, s::Symbol, v)
    (s === :urlconf || s === :exception_reporter_filter || s === :exception_reporter_class) && return (getfield(r, :meta)[s] = v)
    s === :upload_handlers && return set_upload_handlers!(r, v)
    s === :POST && delete!(getfield(r, :meta), :post_pending)       # (set: no longer parsed from the body)
    setfield!(r, s, convert(fieldtype(Request, s), v))
end

# --- multipart/form-data, as Django's MultiPartParser ------------------------------------------------------

"A header's value and its parameters (`form-data; name=\"a\"; filename*=UTF-8''%C3%A9`), RFC 2231 ones decoded."
function header_params(v::AbstractString)
    items = String[]
    buf, inq = IOBuffer(), false
    for c in v
        if c == '"'
            inq = !inq; print(buf, c)
        elseif c == ';' && !inq
            push!(items, take_string!(buf))
        else
            print(buf, c)
        end
    end
    push!(items, take_string!(buf))
    params = Dict{String,String}()
    for it in items[2:end]
        i = findfirst('=', it)
        i === nothing && continue
        k, x = lowercase(strip(it[1:prevind(it, i)])), strip(it[nextind(it, i):end])
        length(x) >= 2 && x[1] == '"' && x[end] == '"' && (x = replace(x[2:prevind(x, lastindex(x))], "\\\"" => "\"", "\\\\" => "\\"))
        if endswith(k, "*")                                  # RFC 2231: charset'language'percent-encoded
            m = match(r"^([^']*)'[^']*'(.*)$", x)
            m === nothing || (x = String(unescape_uri_bytes(m[2]; charset = isempty(m[1]) ? "utf-8" : lowercase(m[1]))))
            params[k[1:end-1]] = x                            # (it wins over the plain parameter)
        else
            haskey(params, k) || (params[k] = x)
        end
    end
    lowercase(strip(items[1])), params
end
function unescape_uri_bytes(s::AbstractString; charset = "utf-8")
    b = UInt8[]
    i = 1
    cu = codeunits(s)
    while i <= length(cu)
        # (two hex digits: tryparse alone would take "% f" or "%+f")
        if cu[i] == UInt8('%') && i + 2 <= length(cu) && isxdigit(Char(cu[i+1])) && isxdigit(Char(cu[i+2]))
            push!(b, parse(UInt8, String(cu[i+1:i+2]); base = 16)); i += 3
        else
            push!(b, cu[i]); i += 1
        end
    end
    charset in ("utf-8", "utf8") ? String(b) : String(map(Char, b))      # (latin-1 otherwise)
end

"""
An upload's file name made safe, as Django's MultiPartParser.sanitize_file_name and UploadedFile's name: HTML
entities resolved, only what follows the last `/` or `\\`, without non-printable characters, at most 255
characters (keeping the extension); `nothing` for a name that is empty, `.` or `..` after that.
"""
function sanitize_file_name(name::AbstractString)
    n = html_unescape(String(name))
    n = String(last(split(n, '/')))
    n = String(last(split(n, '\\')))
    n = filter(isprint, n)
    n in ("", ".", "..") && return nothing
    if length(n) > 255
        dot = findlast('.', n)
        root, ext = dot === nothing || dot == firstindex(n) ? (n, "") : (n[1:prevind(n, dot)], n[dot:end])
        ext = first(ext, 255)
        n = first(root, 255 - length(ext)) * ext
    end
    n
end

"A multipart body read a chunk at a time: the unread bytes are `buf[start:end]`."
mutable struct PartReader
    io::IO
    buf::Vector{UInt8}
    start::Int
    chunk::Int
    eof::Bool
end
"Read another chunk; false at the end of the body."
function more!(r::PartReader)
    r.eof && return false
    d = read(r.io, r.chunk)
    isempty(d) && (r.eof = true; return false)
    r.start > 1 && (deleteat!(r.buf, 1:r.start-1); r.start = 1)
    append!(r.buf, d)
    true
end
avail(r::PartReader) = length(r.buf) - r.start + 1
"At least `n` unread bytes, if the body has them."
ensure!(r::PartReader, n) = (while avail(r) < n && more!(r) end; avail(r) >= n)
"""
Hand `sink` the bytes up to the next `delim`, a chunk at a time, and move past it: true, or false when the body ends
first (a truncated part).
"""
function read_part!(sink, r::PartReader, delim::Vector{UInt8})
    while true
        rg = findnext(delim, r.buf, r.start)
        if rg !== nothing
            first(rg) > r.start && sink(r.buf[r.start:first(rg)-1])
            r.start = last(rg) + 1
            return true
        end
        safe = length(r.buf) - length(delim) + 1          # (the bytes that can't be the start of the delimiter)
        safe >= r.start && (sink(r.buf[r.start:safe]); r.start = safe + 1)
        more!(r) || return false
    end
end

const MULTIPART_HEADER_END = Vector{UInt8}(codeunits("\r\n\r\n"))
"The most bytes of a part's headers (Django's MAX_TOTAL_HEADER_SIZE is 1024; Juango allows more, then refuses)."
const MAX_PART_HEADER_BYTES = 64 * 1024
"Base64 data decoded in multiples of 4 bytes, the rest carried to the next chunk, as Django's parser."
function base64_chunk(rem::Vector{UInt8}, chunk::Vector{UInt8})
    s = vcat(rem, filter(c -> !(c in (UInt8('\r'), UInt8('\n'), UInt8(' '), UInt8('\t'))), chunk))
    n = length(s) ÷ 4 * 4
    n == 0 && return (UInt8[], s)
    out = try Base64.base64decode(s[1:n]) catch; throw(BadRequest("Could not decode base64 data.")) end
    (out, s[n+1:end])
end

"""
Parse a multipart body from `io` as Django's MultiPartParser: fields into a QueryDict, each file's data a chunk at a
time through `handlers` into a FileDict. A part that isn't complete (a truncated body) is left out; a part with
`Content-Transfer-Encoding: base64` is decoded.
"""
function multipart_stream_parse(io::IO, boundary::AbstractString, handlers::Vector{Any})
    q = QueryDict()
    files = FileDict()
    csize = minimum((chunk_size(h) for h in handlers); init = 64 * 1024)
    r = PartReader(io, UInt8[], 1, max(Int(csize), 1024), false)
    delim = Vector{UInt8}(codeunits("--" * boundary))
    next_delim = Vector{UInt8}(codeunits("\r\n--" * boundary))
    maxfiles = get(settings, :DATA_UPLOAD_MAX_NUMBER_FILES, nothing)
    maxfields = get(settings, :DATA_UPLOAD_MAX_NUMBER_FIELDS, nothing)
    maxmem = get(settings, :DATA_UPLOAD_MAX_MEMORY_SIZE, nothing)
    nfiles = nfields = field_bytes = 0
    interrupted = false
    read_part!(_ -> nothing, r, delim) || return q, files          # (the preamble)
    try
        while true
            ensure!(r, 2) || break
            r.buf[r.start] == UInt8('-') && r.buf[r.start+1] == UInt8('-') && break          # the closing delimiter
            (r.buf[r.start] == UInt8('\r') && r.buf[r.start+1] == UInt8('\n')) || break
            r.start += 2
            he = findnext(MULTIPART_HEADER_END, r.buf, r.start)
            while he === nothing
                avail(r) > MAX_PART_HEADER_BYTES && throw(BadRequest("Request max total header size exceeded."))
                more!(r) || break
                he = findnext(MULTIPART_HEADER_END, r.buf, max(r.start, length(r.buf) - r.chunk - 3))
            end
            he === nothing && break                                   # (truncated in the headers)
            first(he) - r.start > MAX_PART_HEADER_BYTES && throw(BadRequest("Request max total header size exceeded."))
            headers = Dict{String,String}()
            for line in split(String(r.buf[r.start:first(he)-1]), "\r\n")
                i = findfirst(':', line)
                i === nothing || (headers[lowercase(strip(line[1:prevind(line, i)]))] = strip(line[nextind(line, i):end]))
            end
            r.start = last(he) + 1
            disp, dps = header_params(get(headers, "content-disposition", ""))
            name = get(dps, "name", nothing)
            if disp != "form-data" || name === nothing
                read_part!(_ -> nothing, r, next_delim) || break
                continue
            end
            b64 = lowercase(get(headers, "content-transfer-encoding", "")) == "base64"
            filename = get(dps, "filename", nothing)
            if filename === nothing                                   # a field
                nfields += 1
                maxfields === nothing || nfields <= maxfields ||
                    throw(BadRequest("The number of GET/POST parameters exceeded settings.DATA_UPLOAD_MAX_NUMBER_FIELDS."))
                buf = IOBuffer()
                done = read_part!(r, next_delim) do d
                    write(buf, d)
                    maxmem === nothing || field_bytes + position(buf) <= maxmem ||
                        throw(BadRequest("Request body exceeded settings.DATA_UPLOAD_MAX_MEMORY_SIZE."))
                end
                done || break                                         # (a truncated field is left out)
                data = take!(buf)
                field_bytes += length(data) + ncodeunits(name) + 2    # (+2: as the urlencoded check counts '&=')
                maxmem === nothing || field_bytes <= maxmem ||
                    throw(BadRequest("Request body exceeded settings.DATA_UPLOAD_MAX_MEMORY_SIZE."))
                if b64
                    data = try Base64.base64decode(filter(c -> !(c in (UInt8('\r'), UInt8('\n'), UInt8(' '))), data)) catch; data end
                end
                # (#359: invalid UTF-8 replaced, as urlencoded fields are, not a String that fails later)
                push!(get!(q.data, valid_text(name), String[]), valid_text(String(data)))
                continue
            end
            nfiles += 1
            maxfiles === nothing || nfiles <= maxfiles ||
                throw(BadRequest("The number of files exceeded settings.DATA_UPLOAD_MAX_NUMBER_FILES."))
            fname = sanitize_file_name(filename)
            if fname === nothing                                      # an empty file input, or a name that's only a path
                read_part!(_ -> nothing, r, next_delim) || break
                continue
            end
            ct, cps = header_params(get(headers, "content-type", ""))
            ctype = isempty(ct) ? "application/octet-stream" : ct
            extra = Dict{String,String}(k => v for (k, v) in cps if k != "charset")
            clen = tryparse(Int, get(headers, "content-length", ""))
            counters = zeros(Int, length(handlers))
            skipped = false
            done = try
                for h in handlers
                    try
                        new_file(h, valid_text(name), fname, ctype, clen, get(cps, "charset", nothing), extra)
                    catch e
                        e isa StopFutureHandlers || rethrow()
                        break
                    end
                end
                rem = UInt8[]
                ok = read_part!(r, next_delim) do d
                    if b64
                        d, rem = base64_chunk(rem, d)
                        isempty(d) && return
                    end
                    for (i, h) in enumerate(handlers)
                        n = length(d)
                        d = receive_data_chunk(h, d, counters[i])
                        counters[i] += n
                        d === nothing && break
                    end
                end
                ok && b64 && !isempty(rem) && throw(BadRequest("Could not decode base64 data."))
                ok
            catch e
                e isa SkipFile || rethrow()
                foreach(discard_partial!, handlers)
                skipped = true
                read_part!(_ -> nothing, r, next_delim)
            end
            skipped && (done ? continue : break)
            if !done                                                  # (the body ended in the middle of the file)
                interrupted = true
                break
            end
            for (i, h) in enumerate(handlers)
                f = file_complete(h, counters[i])
                if f isa UploadedFile
                    push!(get!(files.data, valid_text(name), UploadedFile[]), f)
                    foreach(discard_partial!, handlers[i+1:end])
                    break
                end
            end
        end
    catch e
        foreach(discard_partial!, handlers)
        e isa StopUpload || (cleanup_files!(files); rethrow())
        interrupted = false
    end
    interrupted && foreach(upload_interrupted, handlers)
    for h in handlers                                                 # (until one returns something, as Django's any())
        x = upload_complete(h)
        (x === nothing || x === false) || break
    end
    q, files
end
"Remove the temporary files of uploads parsed before an error."
cleanup_files!(files::FileDict) = for fs in values(files.data), f in fs
    p = getfield(f, :path)
    p === nothing || rm(p; force = true)
end

"A `handle_raw_input`'s FILES as a FileDict."
as_filedict(d::FileDict) = d
function as_filedict(d)
    fd = FileDict()
    for (k, v) in pairs(d)
        fd.data[string(k)] = v isa UploadedFile ? UploadedFile[v] : UploadedFile[x for x in v]
    end
    fd
end

"""
The request's body as an IO (from the start): the bytes, or the temporary file a big body was spooled to.
"""
request_body_io(r::Request) = (p = get(getfield(r, :meta), :body_file, nothing); p === nothing ? IOBuffer(getfield(r, :body)) : open(p))
"The length of the request's body, in memory or spooled to a file."
request_body_length(r::Request) = (p = get(getfield(r, :meta), :body_file, nothing); p === nothing ? length(getfield(r, :body)) : filesize(p))

"Parse a multipart request: `(POST, FILES)`, through its upload handlers."
function parse_multipart_request(r::Request)
    meta = getfield(r, :meta)
    _, ps = header_params(something(header(r, "content-type"), ""))
    boundary = get(ps, "boundary", nothing)
    (boundary === nothing || isempty(boundary)) && throw(BadRequest("Invalid boundary in multipart: None"))
    hs = request_upload_handlers(r)
    handlers = Any[as_upload_handler(h) for h in hs]
    meta[:upload_handlers] = ProcessedUploadHandlers(collect(Any, hs))
    len = request_body_length(r)
    len == 0 && return QueryDict(), FileDict()
    io = request_body_io(r)
    try
        for h in handlers
            res = handle_raw_input(h, io, r, len, boundary, "utf-8")
            seek(io, 0)
            res === nothing || return (res[1] isa QueryDict ? res[1] : QueryDict(res[1])), as_filedict(res[2])
        end
        multipart_stream_parse(io, boundary, handlers)
    finally
        close(io)
    end
end

"Parse `req.POST` and `req.FILES` when first read (a multipart body, or a spooled urlencoded one), as Django's."
function load_post_and_files!(r::Request)
    meta = getfield(r, :meta)
    kind = pop!(meta, :post_pending, nothing)
    kind === nothing && return nothing
    if kind === :multipart
        q, files = try
            parse_multipart_request(r)
        catch
            setfield!(r, :POST, QueryDict())         # (empty afterwards, and the error raised once, as Django's)
            meta[:FILES] = FileDict()
            rethrow()
        end
        setfield!(r, :POST, q)
        meta[:FILES] = files
    else
        setfield!(r, :POST, QueryDict(String(request_body(r))))
    end
    nothing
end

"""
    Juango.parse_form_body(req) -> (QueryDict, FileDict)

The request's body read as a form, whatever its method, by its Content-Type (urlencoded, or multipart through the
request's upload handlers); empty for any other body. `req.POST` and `req.FILES` are only a POST's form, as Django's;
this is how a PUT's or PATCH's form is read (as DRF's FormParser and MultiPartParser do, which JuangoREST's use).
"""
function parse_form_body(r::Request)
    ctype = lowercase(something(header(r, "content-type"), ""))
    startswith(ctype, "application/x-www-form-urlencoded") && return QueryDict(String(request_body(r))), FileDict()
    startswith(ctype, "multipart/form-data") || return QueryDict(), FileDict()
    q, files = parse_multipart_request(r)
    (q isa QueryDict ? q : QueryDict(q)), files
end

"""
    req.body

The request's body as bytes. A body too big to keep in memory was spooled to a temporary file by the server; it's read
when first asked for, and a multipart one bigger than DATA_UPLOAD_MAX_MEMORY_SIZE is refused (a 400), as Django's
RequestDataTooBig: read `req.POST`/`req.FILES`, or the body as a stream (`read(req, n)`, `readline(req)`), instead.
"""
function request_body(r::Request)
    b = getfield(r, :body)
    meta = getfield(r, :meta)
    p = get(meta, :body_file, nothing)
    (p === nothing || !isempty(b)) && return b
    lim = get(settings, :DATA_UPLOAD_MAX_MEMORY_SIZE, nothing)
    lim === nothing || filesize(p) <= lim || throw(BadRequest("Request body exceeded settings.DATA_UPLOAD_MAX_MEMORY_SIZE."))
    b = read(p)
    setfield!(r, :body, b)
    b
end

"The request's body as a stream (Django's request.read()/readline()/iteration), opened when first read."
request_stream(r::Request) = get!(() -> request_body_io(r), getfield(r, :meta), :body_io)::IO
"""
    read(req)    read(req, n)    readline(req)    eachline(req)    eof(req)

Read the request's body as a stream, as Django's `request.read()`, `readline()` and iteration: a big body (spooled to
disk by the server) is read a piece at a time, without `req.body`'s limit.
"""
Base.read(r::Request) = read(request_stream(r))
Base.read(r::Request, n::Integer) = read(request_stream(r), n)
Base.readline(r::Request; keep::Bool = false) = readline(request_stream(r); keep = keep)
Base.eachline(r::Request; keep::Bool = false) = eachline(request_stream(r); keep = keep)
Base.eof(r::Request) = eof(request_stream(r))

"Case-insensitive request header lookup."
function header(req::Request, name::AbstractString, default = nothing)
    # (lowercased only when it has a capital: middleware asks for a dozen headers per request)
    any(b -> UInt8('A') <= b <= UInt8('Z'), codeunits(name)) && (name = lowercase(name))
    get(req.headers, name, default)
end

"Parse the request body as JSON."
json_body(req::Request) = JSON.parse(String(copy(req.body)))

"""
The request's host (and port): its Host header, or with `USE_X_FORWARDED_HOST` (behind a proxy
that sets it) X-Forwarded-Host, as Django's get_host. ALLOWED_HOSTS is checked on it.
"""
function get_host(req::Request)
    if get(settings, :USE_X_FORWARDED_HOST, false)
        f = get(req.headers, "x-forwarded-host", nothing)
        f === nothing || return strip(String(first(split(f, ','))))
    end
    get(req.headers, "host", "testserver")
end
"""
The port the request came to (Django's get_port): with `USE_X_FORWARDED_PORT`, X-Forwarded-Port;
otherwise the Host's, or 443 / 80.
"""
function get_port(req::Request)
    if get(settings, :USE_X_FORWARDED_PORT, false)
        f = get(req.headers, "x-forwarded-port", nothing)
        f === nothing || return strip(String(f))
    end
    m = match(r":(\d+)$", get_host(req))
    m === nothing ? (is_secure(req) ? "443" : "80") : String(m[1])
end

const MAX_URL_LENGTH = 2048
const MAX_HEADER_LENGTH = 10_000

"""
Python's `urlsplit` (3.12): `(scheme, netloc)` with the scheme lowercased (empty strings when there are none), or
nothing for an invalid IPv6 netloc. Leading control characters and spaces, and tabs and newlines anywhere, are
dropped first, as browsers do.
"""
function py_urlsplit(url::AbstractString)
    u = replace(lstrip(c -> c <= ' ', url), r"[\t\r\n]" => "")
    scheme = ""
    i = findfirst(':', u)
    if i !== nothing && i > 1 && isascii(u[1]) && isletter(u[1]) &&
       all(c -> isascii(c) && (isletter(c) || isdigit(c) || c in "+-."), u[1:prevind(u, i)])
        scheme, u = lowercase(u[1:prevind(u, i)]), u[nextind(u, i):end]
    end
    netloc = ""
    if startswith(u, "//")
        rest = u[3:end]
        j = findfirst(c -> c in "/?#", rest)
        netloc = j === nothing ? rest : rest[1:prevind(rest, j)]
        (occursin('[', netloc) != occursin(']', netloc)) && return nothing
        if occursin('[', netloc)
            m = match(r"\[([^\]]*)\]", netloc)
            (m === nothing || (!is_valid_ipv6_address(m[1]) && !occursin(r"^v[0-9A-Fa-f]+\.", m[1]))) && return nothing
        end
    end
    (scheme, netloc)
end

function _url_has_allowed_host_and_scheme(url::AbstractString, allowed_hosts, require_https::Bool)
    (startswith(url, "///") || length(url) > MAX_URL_LENGTH) && return false
    parts = py_urlsplit(url)
    parts === nothing && return false
    scheme, netloc = parts
    isempty(netloc) && !isempty(scheme) && return false
    Base.Unicode.category_code(url[1]) in (Base.Unicode.UTF8PROC_CATEGORY_CC, Base.Unicode.UTF8PROC_CATEGORY_CF,
        Base.Unicode.UTF8PROC_CATEGORY_CS, Base.Unicode.UTF8PROC_CATEGORY_CO, Base.Unicode.UTF8PROC_CATEGORY_CN) && return false
    isempty(scheme) && !isempty(netloc) && (scheme = "http")
    (isempty(netloc) || netloc in allowed_hosts) && (isempty(scheme) || scheme in (require_https ? ("https",) : ("http", "https")))
end

"""
    url_has_allowed_host_and_scheme(url, allowed_hosts; require_https = false) -> Bool

Whether redirecting to `url` (from a `next` parameter, say) is safe, as Django's: a path on this site, or an http(s)
URL whose host (with its port and any `user:pass@`, as written) is one of `allowed_hosts` (a collection, a string, or
nothing). It refuses what browsers would read as another site, checking the URL as written and with `\\` read as `/`:
`//evil.example`, `/\\evil.example`, `https:evil.example`, `javascript:...`, a leading control character, URLs over 2048
characters.
"""
function url_has_allowed_host_and_scheme(url, allowed_hosts; require_https::Bool = false)
    url === nothing && return false
    u = strip(string(url))
    isempty(u) && return false
    hosts = allowed_hosts === nothing ? Set{String}() : allowed_hosts isa AbstractString ? Set([String(allowed_hosts)]) :
            Set{String}(string(h) for h in allowed_hosts)
    _url_has_allowed_host_and_scheme(u, hosts, require_https) && _url_has_allowed_host_and_scheme(replace(u, '\\' => '/'), hosts, require_https)
end

"""
    int_to_base36(i) / base36_to_int(s)

Django's: a non-negative integer as base 36 text (`818469960` is `"django"`), and back (at most 13 characters).
"""
function int_to_base36(i::Integer)
    i < 0 && throw(ArgumentError("Negative base36 conversion input."))
    string(i; base = 36)
end
function base36_to_int(s::AbstractString)
    length(s) > 13 && throw(ArgumentError("Base36 input too large"))
    n = tryparse(Int, s; base = 36)
    (n === nothing || !all(c -> isascii(c) && (isdigit(c) || isletter(c)), s)) &&
        throw(ArgumentError("invalid literal for int() with base 36: '$s'"))
    n
end

"Django's `urlsafe_base64_encode`: bytes as URL-safe base64 text, without the trailing `=`."
urlsafe_base64_encode(b) = rstrip(replace(Base64.base64encode(b), '+' => '-', '/' => '_'), ['=', '\n'])
"Django's `urlsafe_base64_decode`: the bytes back (the `=` restored); an `ArgumentError` for what isn't base64."
function urlsafe_base64_decode(s::AbstractString)
    t = replace(String(s), '-' => '+', '_' => '/')
    t = rpad(t, 4 * cld(length(t), 4), '=')           # (Django pads len % 4, which Python's decoder forgives and Julia's doesn't)
    try Base64.base64decode(t) catch e; throw(ArgumentError("Invalid base64-encoded string: $(sprint(showerror, e))")) end
end

"""
    split_header_value(value, sep = ",") -> Vector{String}

Django's: a header's token list split at `sep`, each part stripped, empty ones dropped (`" no-store , max-age=0 "` →
`["no-store", "max-age=0"]`). Not for headers with quoted strings.
"""
split_header_value(value::AbstractString, sep::AbstractString = ",") = String[strip(p) for p in split(value, sep) if !isempty(strip(p))]

"Django's `split_directive_names`: a header's directive names, lowercased, without their values (`private=\"x\"` → `private`)."
split_directive_names(value::AbstractString) = String[lowercase(strip(first(split(p, '='; limit = 2)))) for p in split_header_value(value)]

"Django's `escape_leading_slashes`: `//example.com` as `/%2Fexample.com`, so a browser doesn't read it as another host."
escape_leading_slashes(url::AbstractString) = startswith(url, "//") ? "/%2F" * url[3:end] : String(url)

"`content_disposition_header(as_attachment, filename)`: Django's name for `content_disposition`."
content_disposition_header(as_attachment::Bool, filename) = content_disposition(filename; attachment = as_attachment)

# (Python's email header parameters, which Django's parse_header_parameters uses)
function email_parseparams(s::AbstractString)
    s = ";" * s
    out = String[]
    while startswith(s, ";")
        s = s[2:end]
        stop = findfirst(';', s)
        quotes(k) = count(==('"'), s[1:prevind(s, k)]) - length(findall("\\\"", s[1:prevind(s, k)]))
        while stop !== nothing && stop > 1 && isodd(quotes(stop))
            stop = findnext(';', s, stop + 1)
        end
        f = stop === nothing ? s : s[1:prevind(s, stop)]
        if (k = findfirst('=', f)) !== nothing
            f = lowercase(strip(f[1:prevind(f, k)])) * "=" * strip(f[nextind(f, k):end])
        end
        push!(out, strip(f))
        s = stop === nothing ? "" : s[stop:end]
    end
    out
end
email_unquote(v::AbstractString) = length(v) > 1 && startswith(v, '"') && endswith(v, '"') ?
    replace(replace(v[2:prevind(v, lastindex(v))], "\\\\" => "\\"), "\\\"" => "\"") :
    length(v) > 1 && startswith(v, '<') && endswith(v, '>') ? v[2:prevind(v, lastindex(v))] : String(v)
"Bytes in a charset Python's codecs know (the common ones), or nothing for a charset it doesn't."
function decode_charset(b::Vector{UInt8}, charset::AbstractString)
    c = replace(lowercase(charset), '_' => '-')
    c in ("utf-8", "utf8", "u8", "utf") && return String(copy(b))
    c in ("us-ascii", "ascii", "646") && return join(x < 0x80 ? Char(x) : '�' for x in b)
    c in ("iso-8859-1", "iso8859-1", "latin-1", "latin1", "l1", "8859", "cp819", "iso-ir-100") && return join(Char(x) for x in b)
    nothing
end

"""
    parse_header_parameters(line; max_length = 10_000) -> (main, Dict)

Django's: a Content-Type-like header's main value (lowercased) and its parameters (`'attachment; filename="a;b.txt"'` →
`("attachment", Dict("filename" => "a;b.txt"))`), quoted values unquoted, RFC 2231 ones (`title*=UTF-8''foo-%c3%a4`)
decoded; an unknown charset is an `ArgumentError` ("Invalid encoding"), as is a line over `max_length` (nothing: no limit).
"""
function parse_header_parameters(line; max_length = MAX_HEADER_LENGTH)
    (line === nothing || isempty(line)) && return ("", Dict{String,String}())
    max_length !== nothing && length(line) > max_length && throw(ArgumentError("Unable to parse header parameters (value too long)."))
    occursin(';', line) || return (lowercase(strip(line)), Dict{String,String}())
    params = Tuple{String,String}[]
    for p in email_parseparams(line)
        name, val = occursin('=', p) ? Tuple(split(p, '='; limit = 2)) : (p, "")
        push!(params, (String(strip(name)), String(strip(val))))
    end
    key = lowercase(params[1][1])
    pdict = Dict{String,String}()
    continued = Dict{String,Vector{Tuple{Int,String,Bool}}}()
    order = String[]
    for (name, value) in params[2:end]
        isempty(name) && continue
        encoded = endswith(name, "*")
        value = email_unquote(value)
        m = match(r"^(\w+)\*(?:([0-9]+)\*?)?$", name)
        if m === nothing
            pdict[name] = value
        else
            haskey(continued, m[1]) || push!(order, m[1])
            push!(get!(continued, m[1], Tuple{Int,String,Bool}[]), (m[2] === nothing ? -1 : parse(Int, m[2]), value, encoded))
        end
    end
    for name in order
        parts = sort(continued[name]; by = first)
        extended = any(p -> p[3], parts)
        # (an encoded part: percent-decoded as Latin-1, one character per byte)
        text = join(p[3] ? join(Char(b) for b in py_unquote_bytes(p[2])) : p[2] for p in parts)
        if extended
            ticks = split(text, '\''; limit = 3)
            charset, value = length(ticks) <= 2 ? ("", text) : (ticks[1], ticks[3])
            bytes = UInt8[UInt8(min(Int(c), 255)) for c in value]
            if !isempty(charset)
                dec = decode_charset(bytes, charset)
                dec === nothing && throw(ArgumentError("Invalid encoding '$charset' for RFC 2231 param."))
                pdict[name] = dec
            else
                pdict[name] = something(decode_charset(bytes, "us-ascii"), value)
            end
        else
            pdict[name] = text
        end
    end
    (key, pdict)
end
"Python's `unquote_to_bytes`: %XX escapes as their bytes, the rest as its UTF-8."
function py_unquote_bytes(s::AbstractString)
    out = UInt8[]
    i = 1
    cu = codeunits(s)
    while i <= length(cu)
        if cu[i] == UInt8('%') && i + 2 <= length(cu) && all(b -> b in UInt8('0'):UInt8('9') || b in UInt8('a'):UInt8('f') || b in UInt8('A'):UInt8('F'), cu[i+1:i+2])
            push!(out, parse(UInt8, String(cu[i+1:i+2]); base = 16)); i += 3
        else
            push!(out, cu[i]); i += 1
        end
    end
    out
end

# --- django.utils.ipv6 -----------------------------------------------------------------------------------------------

const MAX_IPV6_ADDRESS_LENGTH = 39
"""
An IPv6 address's 128 bits, as Python's `IPv6Address(text)` reads it (eight hextets, or fewer with one `::`; the last
two may be a dotted IPv4 address; a `%zone` is dropped), or nothing.
"""
function ipv6_int(s)
    s isa AbstractString || return nothing
    s = String(s)
    occursin('%', s) && (s = s[1:prevind(s, findfirst('%', s))])
    parts = String.(split(s, ':'))
    length(parts) < 3 && return nothing
    if occursin('.', parts[end])
        o = split(pop!(parts), '.')
        (length(o) == 4 && all(x -> occursin(r"^[0-9]{1,3}$", x) && parse(Int, x) <= 255 && !(length(x) > 1 && x[1] == '0'), o)) || return nothing
        v4 = foldl((a, x) -> (a << 8) | parse(UInt32, x), o; init = UInt32(0))
        push!(parts, string(v4 >> 16; base = 16), string(v4 & 0xffff; base = 16))
    end
    length(parts) > 9 && return nothing
    skip = nothing
    for i in 2:length(parts)-1
        if isempty(parts[i])
            skip === nothing || return nothing
            skip = i
        end
    end
    if skip !== nothing
        hi, lo = skip - 1, length(parts) - skip
        if isempty(parts[1]); hi -= 1; hi == 0 || return nothing; end
        if isempty(parts[end]); lo -= 1; lo == 0 || return nothing; end
        skipped = 8 - (hi + lo)
        skipped < 1 && return nothing
    else
        (length(parts) == 8 && !isempty(parts[1]) && !isempty(parts[end])) || return nothing
        hi, lo, skipped = 8, 0, 0
    end
    hextet(x) = occursin(r"^[0-9a-fA-F]{1,4}$", x) ? parse(UInt128, x; base = 16) : nothing
    n = UInt128(0)
    for x in parts[1:hi]
        h = hextet(x); h === nothing && return nothing
        n = (n << 16) | h
    end
    n <<= 16 * skipped
    for x in parts[end-lo+1:end]
        h = hextet(x); h === nothing && return nothing
        n = (n << 16) | h
    end
    n
end
"An IPv6 address as Python writes it (RFC 5952: lowercase, the longest run of zero hextets as `::`)."
function ipv6_text(n::UInt128)
    hs = [string((n >> (16 * (8 - i))) & 0xffff; base = 16) for i in 1:8]
    best, bestlen, cur, curlen = 0, 0, 0, 0
    for (i, h) in enumerate(hs)
        if h == "0"
            curlen == 0 && (cur = i)
            curlen += 1
            curlen > bestlen && ((best, bestlen) = (cur, curlen))
        else
            curlen = 0
        end
    end
    bestlen > 1 || return join(hs, ":")
    left, right = join(hs[1:best-1], ":"), join(hs[best+bestlen:end], ":")
    left * "::" * right
end
ipv4_text(n::UInt128) = join((Int((n >> s) & 0xff) for s in (24, 16, 8, 0)), ".")

"""
    is_valid_ipv6_address(s) -> Bool

Django's: whether `s` is text naming an IPv6 address (at most 39 characters).
"""
is_valid_ipv6_address(s) = s isa AbstractString && length(s) <= MAX_IPV6_ADDRESS_LENGTH && ipv6_int(s) !== nothing

"""
    clean_ipv6_address(s; unpack_ipv4 = false, error_message = "This is not a valid IPv6 address.", max_length = 39)

Django's: an IPv6 address in its normal form (`DEAD::0:BEEF` → `dead::beef`; an IPv4-mapped one as `::ffff:10.10.10.10`,
or with `unpack_ipv4` just `10.10.10.10`). Anything else is a `ValidationError` with `error_message`.
"""
function clean_ipv6_address(s; unpack_ipv4::Bool = false, error_message = gettext("This is not a valid IPv6 address."),
                            max_length::Integer = MAX_IPV6_ADDRESS_LENGTH)
    n = s isa AbstractString && length(s) <= max_length ? ipv6_int(s) : nothing
    n === nothing && throw(ValidationError(string(error_message); code = "invalid"))
    if n >> 32 == 0xffff
        return unpack_ipv4 ? ipv4_text(n) : "::ffff:" * ipv4_text(n)
    end
    ipv6_text(n)
end
"""
    MediaType(line)

A media type from an Accept header or a response (`"text/html; level=1; q=0.7"`), as Django's: `main_type`,
`sub_type`, `params` (in order, `q` included), `range_params(m)` (without `q`), `quality(m)` (0 to 1, 3 digits;
an invalid q counts as 1) and `specificity(m)` (`*/*` 0, `text/*` 1, `text/html` 2, with parameters 3).
`match(m, other)`: whether `other` is in the range `m` names.
"""
struct MediaType
    main_type::String
    sub_type::String
    params::Vector{Pair{String,String}}
end
function MediaType(line::Union{Nothing,AbstractString})
    parts = split(something(line, ""), ';')
    full = lowercase(strip(parts[1]))
    params = Pair{String,String}[]
    for p in parts[2:end]
        occursin('=', p) || continue
        k, v = split(p, '='; limit = 2)
        v = strip(v)
        length(v) >= 2 && startswith(v, '"') && endswith(v, '"') && (v = v[2:end-1])
        push!(params, lowercase(strip(k)) => String(v))
    end
    i = findfirst('/', full)
    i === nothing ? MediaType(full, "", params) : MediaType(full[1:i-1], full[i+1:end], params)
end
MediaType(m::MediaType) = m
Base.string(m::MediaType) = m.main_type * (isempty(m.sub_type) ? "" : "/" * m.sub_type) * join("; $k=$v" for (k, v) in m.params)
Base.print(io::IO, m::MediaType) = print(io, string(m))
Base.show(io::IO, m::MediaType) = print(io, "<MediaType: ", string(m), ">")
Base.:(==)(a::MediaType, b::MediaType) = a.main_type == b.main_type && a.sub_type == b.sub_type && a.params == b.params
range_params(m::MediaType) = Dict{String,String}(k => v for (k, v) in m.params if k != "q")
function quality(m::MediaType)
    i = findfirst(p -> p.first == "q", m.params)
    i === nothing && return 1.0
    q = tryparse(Float64, strip(m.params[i].second))
    (q === nothing || isnan(q) || q < 0 || q > 1) && return 1.0
    round(q; digits = 3)
end
specificity(m::MediaType) = m.main_type == "*" ? 0 : m.sub_type == "*" ? 1 : isempty(range_params(m)) ? 2 : 3
function Base.match(m::MediaType, other)
    (other === nothing || (other isa AbstractString && isempty(strip(other)))) && return false
    o = other isa MediaType ? other : MediaType(other)
    all(!isempty, (m.main_type, o.main_type, m.sub_type, o.sub_type)) || return false
    for (a, b) in ((m.main_type, o.main_type), (m.sub_type, o.sub_type))
        a != b && a != "*" && b != "*" && return false
    end
    rp, orp = range_params(m), range_params(o)
    isempty(rp) == isempty(orp) ? rp == orp : (!isempty(rp) || isempty(orp))
end

"""
    accepted_types(req) -> Vector{MediaType}

The media types the request's Accept header takes, most preferred first (quality, then specificity), without
those of quality 0; no header is `*/*`. `accepted_types_by_precedence(req)`: most specific first.
"""
function accepted_types(req::Request)
    a = header(req, "accept")
    a === nothing && (a = "*/*")
    ts = [m for t in split(a, ',') if !isempty(strip(t)) for m in (MediaType(t),) if quality(m) != 0]
    sort(ts; by = m -> (quality(m), specificity(m)), rev = true)
end
accepted_types_by_precedence(req::Request) = sort(accepted_types(req); by = m -> (specificity(m), quality(m)), rev = true)
"The accepted type that best matches `media_type` (the most specific range it's in), or `nothing`."
function accepted_type(req::Request, media_type)
    mt = MediaType(media_type)
    for a in accepted_types_by_precedence(req)
        match(mt, a) && return a
    end
    nothing
end
"""
    get_preferred_type(req, media_types) -> one of them, or nothing

Of the media types a view can answer with, the one the request prefers, as Django's.
"""
function get_preferred_type(req::Request, media_types)
    isempty(media_types) && return nothing
    prefs = accepted_types(req)
    isempty(prefs) && return nothing
    best, rank = nothing, typemax(Int)
    for t in media_types
        a = accepted_type(req, t)
        a === nothing && continue
        r = findfirst(==(a), prefs)
        r < rank && ((best, rank) = (t, r))
    end
    best
end
"""
    accepts(req, media_type) -> Bool

Whether the request's Accept header takes `media_type` (Django's `HttpRequest.accepts`): `text/html` is
taken by `text/html`, `text/*` and `*/*`, and by a request without an Accept header (an empty one takes nothing).
"""
accepts(req::Request, media_type) = accepted_type(req, media_type) !== nothing

full_path(req::Request) = isempty(req.query_string) ? req.path : req.path * "?" * req.query_string
build_absolute_uri(req::Request, loc = full_path(req)) =
    (is_secure(req) ? "https://" : "http://") * get_host(req) * loc
Base.show(io::IO, r::Request) = print(io, "<Request: ", r.method, " ", repr(full_path(r)), ">")

# --- responses ------------------------------------------------------------------------

"""
    HttpResponse(content=""; status=200, content_type="text/html; charset=utf-8")

An outgoing HTTP response. `context` and `templates` are filled in by `render` so
tests can inspect them.
"""
mutable struct HttpResponse
    status::Int
    headers::Vector{Pair{String,String}}
    body::Vector{UInt8}
    cookies::Vector{String}
    context::Any
    templates::Vector{String}
    stream::Any             # an iterable of chunks for a streaming response (see streaming.jl), else nothing
    deferred::Any           # a TemplateResponse not rendered yet: DeferredTemplate, else nothing
    reason::Union{Nothing,String}   # a reason phrase of its own (Django's reason=), else the status's
end
HttpResponse(status, headers, body, cookies, context, templates, stream, deferred) =
    HttpResponse(status, headers, body, cookies, context, templates, stream, deferred, nothing)

"What a `TemplateResponse` renders, kept until it's rendered."
mutable struct DeferredTemplate
    request::Any
    template_name::Any       # a name, a list of names (the first that exists) or a Template
    context_data::Dict{String,Any}
end

"""
A response body's bytes, as Django's make_bytes: text or bytes as they are, anything else iterable
(a vector of chunks, a generator) its chunks joined, any other value its text (`12345`).
"""
content_bytes(c::AbstractVector{UInt8}) = Vector{UInt8}(c)
content_bytes(c::AbstractString) = Vector{UInt8}(codeunits(c))
content_bytes(c::Union{AbstractVector,Base.Generator,Tuple}) = reduce(vcat, (content_bytes(x) for x in c); init = UInt8[])
content_bytes(c) = Vector{UInt8}(codeunits(string(c)))

"Django's check: a status code is an integer from 100 to 599."
function check_status(status)
    s = status isa Integer ? Int(status) : status isa AbstractString ? tryparse(Int, status) : nothing
    s === nothing && throw(ArgumentError("HTTP status code must be an integer."))
    100 <= s <= 599 || throw(ArgumentError("HTTP status code must be an integer from 100 to 599."))
    s
end

function HttpResponse(content = ""; status = 200, content_type = nothing, charset = nothing, reason = nothing,
                      headers = Pair{String,String}[])
    body = content_bytes(content)
    hs = Pair{String,String}[header_pair(k, v) for (k, v) in headers]
    ct = something(content_type, "text/html; charset=$(something(charset, "utf-8"))")
    any(h -> header_eq(h.first, "content-type"), hs) || pushfirst!(hs, "Content-Type" => ct)
    r = HttpResponse(check_status(status), hs, body, String[], nothing, String[], nothing, nothing, check_reason(reason))
    # (a charset with a content type: the charset wins, in the header too)
    content_type === nothing || charset === nothing || (r.charset = string(charset))
    r
end
"A reason phrase can't hold control characters (Django's: a header could be injected)."
check_reason(::Nothing) = nothing
check_reason(s) = any(c -> iscntrl(c), string(s)) ? throw(BadHeaderError("reason_phrase can't contain control characters.")) : string(s)
"""
The response's charset (Django's HttpResponse.charset): the one given to the constructor, else the
Content-Type's `charset=` (quoted or not), else utf-8.
"""
function response_charset(r::HttpResponse)
    ct = getheader(r, "Content-Type")
    m = ct === nothing ? nothing : match(r"charset=\"?([^\";,\s]+)\"?"i, ct)
    m === nothing ? "utf-8" : String(m[1])
end
"Set a header only if the response doesn't have it yet, ignoring case (Django's setdefault); returns its value."
function Base.get!(r::HttpResponse, name::AbstractString, default)
    v = getheader(r, name)
    v === nothing || return v
    setheader!(r, name, default)
    getheader(r, name)
end

"""
Thrown for a header name or value with a newline in it (Django's BadHeaderError): a value from the
request put into a header could otherwise add headers of its own.
"""
struct BadHeaderError <: Exception
    msg::String
end
Base.showerror(io::IO, e::BadHeaderError) = print(io, "BadHeaderError: ", e.msg)
"""
A header as it can be sent, as Django's: a newline in the name or value is a `BadHeaderError`, a
name must be ASCII, and a value that isn't Latin-1 is MIME-encoded (RFC 2047: `=?utf-8?b?...?=`).
"""
function header_pair(name, value)
    k, v = string(name), string(value)
    (occursin('\n', k) || occursin('\r', k)) && throw(BadHeaderError("Header names can't contain newlines (got $(repr(k)))"))
    (occursin('\n', v) || occursin('\r', v)) && throw(BadHeaderError("Header values can't contain newlines (got $(repr(v)))"))
    isascii(k) || throw(ArgumentError("Header names must be ASCII (got $(repr(k)))"))
    all(c -> UInt32(c) <= 0xff, v) || (v = "=?utf-8?b?" * base64encode(v) * "?=")
    k => v
end

function Base.getproperty(r::HttpResponse, s::Symbol)
    s === :template_name && return (d = getfield(r, :deferred); d === nothing ? nothing : d.template_name)
    s === :context_data && return (d = getfield(r, :deferred); d === nothing ? getfield(r, :context) : d.context_data)
    s === :is_rendered && return getfield(r, :deferred) === nothing
    s === :reason_phrase && return something(getfield(r, :reason), reason_phrase(getfield(r, :status)))
    s === :charset && return response_charset(r)
    s === :status_code && return getfield(r, :status)
    getfield(r, s)
end
function Base.setproperty!(r::HttpResponse, s::Symbol, v)
    s === :reason_phrase && return setfield!(r, :reason, check_reason(v))
    s === :status_code && return setfield!(r, :status, check_status(v))
    if s === :charset              # (the Content-Type's charset changed, as Django's charset setter does for encoding)
        ct = something(getheader(r, "Content-Type"), "text/html")
        setheader!(r, "Content-Type", occursin(r"charset="i, ct) ? replace(ct, r"charset=\"?[^\";,\s]*\"?"i => "charset=$v") : "$ct; charset=$v")
        return v
    end
    if s in (:template_name, :context_data)
        d = getfield(r, :deferred)
        d === nothing && throw(ArgumentError("the response is already rendered"))
        return setfield!(d, s, s === :context_data ? to_context_dict(v) : v)
    end
    setfield!(r, s, convert(fieldtype(HttpResponse, s), v))
end

"Response body as a `String` (a streaming response is read to the end first)."
text(r::HttpResponse) = (consume_stream!(r); String(copy(r.body)))
Base.String(r::HttpResponse) = text(r)
Base.show(io::IO, r::HttpResponse) = (ct = getheader(r, "Content-Type");
    print(io, "<HttpResponse status_code=", r.status, ct === nothing ? "" : ", " * repr(ct), ">"))

"Whether two header names are equal ignoring ASCII case (without allocating)."
function header_eq(a::AbstractString, b::AbstractString)
    ca, cb = codeunits(a), codeunits(b)
    length(ca) == length(cb) || return false
    @inbounds for i in eachindex(ca)
        x, y = ca[i], cb[i]
        x == y && continue
        (x | 0x20) == (y | 0x20) && UInt8('a') <= (x | 0x20) <= UInt8('z') || return false
    end
    true
end

function getheader(r::HttpResponse, name::AbstractString, default = nothing)
    for (k, v) in r.headers
        header_eq(k, name) && return v
    end
    default
end
function setheader!(r::HttpResponse, name::AbstractString, value)
    h = header_pair(name, value)
    filter!(h -> !header_eq(h.first, name), r.headers)
    push!(r.headers, h)
    r
end
"Remove a header (Django's `del response[name]`)."
delheader!(r::HttpResponse, name::AbstractString) = (filter!(h -> !header_eq(h.first, name), r.headers); r)
"Add to the body, as Django's HttpResponse.write; returns the number of bytes."
Base.write(r::HttpResponse, x::Union{AbstractString,AbstractVector{UInt8}}) = (b = content_bytes(x); append!(r.body, b); length(b))
"Add each chunk to the body (Django's writelines)."
writelines(r::HttpResponse, xs) = (foreach(x -> write(r, x), xs); nothing)
hasheader(r::HttpResponse, name) = getheader(r, name) !== nothing

"""
    set_cookie!(resp, name, value; max_age, path="/", domain, secure, httponly, samesite="Lax")
"""
function set_cookie!(r::HttpResponse, name, value; max_age = nothing, expires = nothing, path = "/",
                     domain = nothing, secure = false, httponly = false, samesite = "Lax")
    # (as Django's: an expiry date becomes a Max-Age (so not with max_age as well); a max_age may be a
    # Period or a fraction; SameSite is Lax, Strict or None; the value is quoted when it holds ; , spaces and the like)
    expires isa Union{DateTime,TimeZones.ZonedDateTime} && max_age !== nothing &&
        throw(ArgumentError("'expires' and 'max_age' can't be used together."))
    max_age isa Dates.Period && (max_age = Dates.value(convert(Dates.Millisecond, max_age)) ÷ 1000)
    max_age === nothing || (max_age = trunc(Int, max_age))
    if expires isa Union{DateTime,TimeZones.ZonedDateTime}
        e = expires isa TimeZones.ZonedDateTime ? DateTime(TimeZones.astimezone(expires, TimeZones.tz"UTC")) : expires
        max_age = max(0, Dates.value(convert(Dates.Millisecond, e - now(UTC))) ÷ 1000 + 1)
        expires = nothing
    end
    samesite === nothing || lowercase(string(samesite)) in ("lax", "none", "strict") ||
        throw(ArgumentError("samesite must be \"lax\", \"none\", or \"strict\"."))
    s = string(name, "=", cookie_quote(string(value)), "; Path=", path)
    max_age !== nothing && (s *= "; Max-Age=$(max_age)")
    if expires !== nothing
        s *= "; Expires=" * (expires isa AbstractString ? expires : http_date(expires))
    elseif max_age !== nothing
        s *= "; Expires=" * http_date(now(UTC) + Second(max_age))
    end
    domain !== nothing && (s *= "; Domain=$domain")
    secure && (s *= "; Secure")
    httponly && (s *= "; HttpOnly")
    samesite !== nothing && (s *= "; SameSite=$samesite")
    filter!(c -> !startswith(c, string(name, "=")), r.cookies)
    push!(r.cookies, s)
    r
end
"""
Delete a cookie: Secure for a `__Secure-`, `__Host-` or `__Http-` name or with SameSite=None, and HttpOnly for
an `__Http-` or `__Host-Http-` name, as browsers require (Django's).
"""
function delete_cookie!(r::HttpResponse, name; path = "/", domain = nothing, samesite = "Lax")
    n = string(name)
    secure = any(p -> startswith(n, p), ("__Secure-", "__Host-", "__Http-")) ||
             (samesite !== nothing && lowercase(string(samesite)) == "none")
    httponly = startswith(n, "__Http-") || startswith(n, "__Host-Http-")
    set_cookie!(r, name, ""; max_age = 0, expires = "Thu, 01 Jan 1970 00:00:00 GMT", path = path, domain = domain,
                samesite = samesite, secure = secure, httponly = httponly)
end

# The salt length goes first, so (name, salt) pairs can't collide: with the old salt, cookie "a" signed with salt
# "bc" was also valid as cookie "ab" with salt "c" (Django's CVE-2026-6873 fix).
signed_cookie_salt(name, salt) = string("juango.signed_cookies.v2:", length(string(salt)), ":", salt, name)
signed_cookie_legacy_salt(name, salt) = string("juango.signed_cookies.", name, salt)

"""
    set_signed_cookie!(resp, name, value; salt = "", kwargs...)

Set a cookie whose value is signed with SECRET_KEY (and `salt`) and timestamped, so it can't be
changed by the client without `get_signed_cookie` noticing. It is not encrypted: the client can
read it. Takes `set_cookie!`'s keywords. The signer is `get_cookie_signer` (SIGNING_BACKEND, default
`TimestampSigner`); the value is signed base64-encoded, so it needs no quoting in the header.
"""
function set_signed_cookie!(r::HttpResponse, name, value; salt = "", kwargs...)
    signer = get_cookie_signer(; salt = signed_cookie_salt(name, salt))
    set_cookie!(r, name, sign(signer, b64url(Vector{UInt8}(codeunits(string(value))))); kwargs...)
end

"""
    get_signed_cookie(req, name; default, salt = "", max_age = nothing) -> String

The value of a cookie set with `set_signed_cookie!`. Without a `default`, a missing cookie
throws `KeyError`, a tampered one `BadSignature` and one older than `max_age` seconds
`SignatureExpired`; with a `default`, those return it instead (as Django). A `SIGNING_BACKEND` whose `unsign` takes no
`max_age` (a `Signer`) given one throws an `ArgumentError` (Django's TypeError), with a default too.
"""
function get_signed_cookie(req::Request, name; default = NO_COOKIE_DEFAULT, salt = "", max_age = nothing)
    raw = get(req.COOKIES, string(name), nothing)
    if raw === nothing
        default === NO_COOKIE_DEFAULT && throw(KeyError(name))
        return default
    end
    unsign_with(signer) = max_age === nothing ? unsign(signer, raw) : unsign(signer, raw; max_age)
    signer = get_cookie_signer(; salt = signed_cookie_salt(name, salt))
    # a backend without max_age (a Signer) given one: refused, even with a default (Django's TypeError)
    max_age === nothing || hasmethod(unsign, Tuple{typeof(signer),String}, (:max_age,)) ||
        throw(ArgumentError("$(nameof(typeof(signer))).unsign() got an unexpected keyword argument 'max_age'"))
    try
        v = try
            unsign_with(signer)
        catch e
            e isa BadSignature || rethrow()
            # a cookie set before the salt changed (SIGNED_COOKIE_LEGACY_SALT_FALLBACK)
            if get(settings, :SIGNED_COOKIE_LEGACY_SALT_FALLBACK, false) === true
                try
                    unsign_with(get_cookie_signer(; salt = signed_cookie_legacy_salt(name, salt)))
                catch e2
                    e2 isa BadSignature || rethrow()
                    pre_backend_cookie(raw, name, salt, max_age)
                end
            else
                pre_backend_cookie(raw, name, salt, max_age)
            end
        end
        String(b64url_decode(v))
    catch e
        (e isa Union{BadSignature,SignatureExpired,ArgumentError} && default !== NO_COOKIE_DEFAULT) || rethrow()
        default
    end
end
# A cookie signed before SIGNING_BACKEND (#518): base64 and a base-36 timestamp, signed with sign_value; still read.
function pre_backend_cookie(raw, name, salt, max_age)
    v = try
        unsign_value(raw; salt = signed_cookie_salt(name, salt))
    catch e
        (e isa BadSignature && get(settings, :SIGNED_COOKIE_LEGACY_SALT_FALLBACK, false) === true) || rethrow()
        unsign_value(raw; salt = signed_cookie_legacy_salt(name, salt))
    end
    max_age isa Dates.Period && (max_age = Dates.value(convert(Dates.Millisecond, max_age)) / 1000)
    i = findlast(':', v)
    i === nothing && throw(BadSignature("no timestamp"))
    ts = parse(Int, v[i+1:end]; base = 36)
    max_age !== nothing && time() - ts > max_age && throw(SignatureExpired("signature is $(round(Int, time() - ts)) seconds old"))
    v[1:i-1]
end
struct NoCookieDefault end
const NO_COOKIE_DEFAULT = NoCookieDefault()

"JSON response. `data` may be any JSON-serialisable value."
JsonResponse(data; status = 200, kw...) =
    HttpResponse(JSON.json(data); status = status, content_type = "application/json", kw...)

"""
A redirect to a URL Django's redirects refuse (`DisallowedRedirect`, answered with 400): a scheme
other than `allowed_schemes` (`javascript:`, `data:`, `file:`...), or a URL longer than 2048 characters.
"""
struct DisallowedRedirect <: Exception
    msg::String
end
Base.showerror(io::IO, e::DisallowedRedirect) = print(io, "DisallowedRedirect: ", e.msg)
const MAX_REDIRECT_URL_LENGTH = 2048
function check_redirect_url(url::AbstractString, allowed_schemes)
    length(url) > MAX_REDIRECT_URL_LENGTH && throw(DisallowedRedirect("Unsafe redirect exceeding $MAX_REDIRECT_URL_LENGTH characters"))
    # (as Python's urlsplit: leading spaces and control characters, and tabs and newlines anywhere, are ignored)
    u = filter(c -> !(c in ('\t', '\r', '\n')), lstrip(c -> c <= ' ', url))
    m = match(r"^([A-Za-z][A-Za-z0-9+.\-]*):", u)
    m === nothing || lowercase(m[1]) in allowed_schemes ||
        throw(DisallowedRedirect("Unsafe redirect to URL with protocol '$(lowercase(m[1]))'"))
    nothing
end
"""
    HttpResponseRedirect(url; status = 302, allowed_schemes = ("http", "https", "ftp"))

A redirect. As Django's, a URL with another scheme (`javascript:`...) or over 2048 characters is
refused with `DisallowedRedirect`.
"""
function HttpResponseRedirect(url; status = 302, allowed_schemes = ("http", "https", "ftp"))
    check_redirect_url(string(url), allowed_schemes)
    r = HttpResponse(""; status = status)
    setheader!(r, "Location", iri_to_uri(url))        # (as Django's: a URL with é in it goes as %C3%A9)
end
HttpResponsePermanentRedirect(url; kw...) = HttpResponseRedirect(url; status = 301, kw...)
HttpResponseNotFound(content = "<h1>Not Found</h1>") = HttpResponse(content; status = 404)
HttpResponseForbidden(content = "<h1>403 Forbidden</h1>") = HttpResponse(content; status = 403)
HttpResponseBadRequest(content = "<h1>Bad Request (400)</h1>") = HttpResponse(content; status = 400)
HttpResponseGone(content = "<h1>Gone</h1>") = HttpResponse(content; status = 410)
HttpResponseServerError(content = "<h1>Server Error (500)</h1>") = HttpResponse(content; status = 500)
"A 304 response: no body and no Content-Type (as Django's)."
function HttpResponseNotModified()
    r = HttpResponse(""; status = 304)
    filter!(h -> !header_eq(h.first, "Content-Type"), r.headers)
    r
end
function HttpResponseNotAllowed(methods)
    r = HttpResponse("<h1>405 Method Not Allowed</h1>"; status = 405)
    setheader!(r, "Allow", join(methods, ", "))
end

"Coerce whatever a view returned into an `HttpResponse`."
to_response(r::HttpResponse) = r
to_response(s::AbstractString) = HttpResponse(s)
to_response(s::SafeString) = HttpResponse(s.s)
to_response(x::Union{AbstractDict,NamedTuple,AbstractVector}) = JsonResponse(x)
to_response(t::Task) = to_response(await_task(t))      # async views
to_response(::Nothing) = error("The view returned `nothing` instead of an HttpResponse.")
to_response(x) = error("The view returned a $(typeof(x)) instead of an HttpResponse.")

# --- exceptions ----------------------------------------------------------------------

"Raise to produce a 404 response."
struct Http404 <: Exception
    msg::String
end
Http404() = Http404("Not found")
"Raise to produce a 403 response."
struct PermissionDenied <: Exception
    msg::String
end
PermissionDenied() = PermissionDenied("Permission denied")
"Thrown by a `ratelimit`ed view past its rate: a 403, as PermissionDenied (RatelimitMiddleware's RATELIMIT_VIEW answers it instead)."
struct Ratelimited <: Exception
    msg::String
end
Ratelimited() = Ratelimited("Ratelimited")
"Raise to produce a 400 response."
struct BadRequest <: Exception
    msg::String
end
BadRequest() = BadRequest("Bad request")
Base.showerror(io::IO, e::Union{Http404,PermissionDenied,BadRequest,Ratelimited}) = print(io, nameof(typeof(e)), ": ", e.msg)
