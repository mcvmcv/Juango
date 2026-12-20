# Development server -------------------------------------------------------------------------------

function from_http(hreq::HTTP.Request, remote = "127.0.0.1"; body = body_bytes(hreq.body), body_file = nothing)
    headers = Dict{String,String}()
    for (k, v) in hreq.headers
        lk = lowercase(k)
        headers[lk] = haskey(headers, lk) ? headers[lk] * (lk == "cookie" ? "; " : ", ") * v : v
    end
    # HTTP/2 sends the host as the :authority pseudo-header, which HTTP.jl keeps in `host`
    haskey(headers, "host") || hreq.host === nothing || (headers["host"] = hreq.host)
    Request(hreq.method, hreq.target; headers = headers, body = body, remote_addr = remote, body_file = body_file)
end

"A request body (bytes or an HTTP.jl body object) as a `Vector{UInt8}`."
body_bytes(b::Vector{UInt8}) = b
body_bytes(b::AbstractVector{UInt8}) = Vector{UInt8}(b)
body_bytes(b::HTTP.BytesBody) = Vector{UInt8}(b)
body_bytes(::Nothing) = UInt8[]
body_bytes(b) = Vector{UInt8}(codeunits(String(b)))

function to_http(resp::HttpResponse)
    hs = Pair{String,String}[h for h in resp.headers]
    for c in resp.cookies
        push!(hs, "Set-Cookie" => c)
    end
    resp.reason === nothing ? HTTP.Response(resp.status, hs, resp.body) :
                              HTTP.Response(resp.status, resp.body; headers = hs, reason = resp.reason)
end

"Timeouts for HTTP.jl's server, so slow or idle clients can't hold connections open forever."
server_timeouts() = (read_header_timeout = settings.SERVER_READ_HEADER_TIMEOUT, idle_timeout = settings.SERVER_IDLE_TIMEOUT,
                     read_timeout = settings.SERVER_READ_TIMEOUT)

"""
The access log line of a request, to the `juango.server` logger (Django's `django.server`): INFO, WARNING for
4xx and ERROR for 5xx, with `request`, `status_code` and `server_time`. The default LOGGING writes it to
stderr as `[server_time] "GET /path HTTP/1.1" 200 1234`, colored by status (ServerFormatter).
"""
function log_request(req::Request, resp::HttpResponse)
    settings.ACCESS_LOG === false && return
    size = is_streaming(resp) ? something(getheader(resp, "Content-Length"), "-") : string(length(resp.body))
    # (#361: the path escaped, as the other loggers do: a %0A in it would forge a line, a %1B drive the terminal)
    line = "\"$(escape_log(req.method)) $(escape_log(full_path(req))) HTTP/1.1\" $(resp.status) $size"
    level = resp.status >= 500 ? :error : resp.status >= 400 ? :warning : :info
    log!("juango.server", level, line; request = req, status_code = resp.status, server_time = Dates.format(now(), "dd/u/yyyy HH:MM:SS"))
end

"Request handler suitable for `HTTP.serve` (buffers streaming responses; `runserver` uses `stream_handler`)."
function http_handler(hreq::HTTP.Request)
    req = from_http(hreq)
    resp = consume_stream!(handle_request(req))
    log_request(req, resp)
    to_http(resp)
end

"The client's IP address (without the port) for a server stream."
function remote_ip(stream)
    addr = try HTTP.peeraddr(stream) catch; nothing end
    addr === nothing && return "127.0.0.1"
    a = string(addr)                                  # "1.2.3.4:5678" or "[::1]:5678"
    strip(a[1:something(findlast(':', a), lastindex(a) + 1) - 1], ['[', ']'])
end

body_allowed(status) = status >= 200 && status != 204 && status != 304

"""
Write a response to a server stream: buffered bodies with Content-Length, streaming ones
chunk by chunk (HTTP.jl uses chunked encoding on HTTP/1.1 and DATA frames on HTTP/2).
"""
function write_response(stream::HTTP.Stream, req::Request, resp::HttpResponse)
    HTTP.setstatus(stream, resp.status)
    out = stream.response.headers
    for (k, v) in resp.headers
        header_eq(k, "transfer-encoding") && continue      # HTTP.jl frames the body itself
        HTTP.appendheader(out, k, v)
    end
    for c in resp.cookies
        HTTP.appendheader(out, "Set-Cookie", c)
    end
    if !is_streaming(resp)
        body_allowed(resp.status) && getheader(resp, "Content-Length") === nothing &&
            HTTP.appendheader(out, "Content-Length", string(length(resp.body)))
        HTTP.startwrite(stream)
        isempty(resp.body) || write(stream, resp.body)
    else
        HTTP.startwrite(stream)
        try
            each_chunk(b -> (write(stream, b); nothing), resp.stream)
        catch e
            # The status line has gone out, so the client just sees the body end early.
            e isa Union{Base.IOError,EOFError} || is_disconnect(e) ||
                @error "Error while streaming $(req.path)" exception = (e, catch_backtrace())
        end
    end
    nothing
end

"Whether `e` just means the client went away."
is_disconnect(e) = e isa Union{Base.IOError,EOFError,HTTP.WebSockets.WebSocketError} ||
                   (e isa Exception && occursin(r"closed|reset|broken pipe"i, sprint(showerror, e)))

"A request header from HTTP.jl's request (case-insensitive), or `default`."
function hreq_header(hreq, name, default = "")
    for (k, v) in hreq.headers
        header_eq(k, name) && return v
    end
    default
end

"""
The most bytes a request body may have: `FILE_UPLOAD_MAX_SIZE` for uploads (multipart/form-data, the only
multipart body parsed as one: #356), `DATA_UPLOAD_MAX_MEMORY_SIZE` otherwise (`nothing` means no limit).
"""
body_limit(hreq) = startswith(lowercase(hreq_header(hreq, "Content-Type")), "multipart/form-data") ?
    get(settings, :FILE_UPLOAD_MAX_SIZE, nothing) : get(settings, :DATA_UPLOAD_MAX_MEMORY_SIZE, nothing)

"""
Read the body a chunk at a time (HTTP.jl hands the server the body as a stream): the bytes, or the path of a temporary
file in FILE_UPLOAD_TEMP_DIR once it's longer than `spool` (FILE_UPLOAD_MAX_MEMORY_SIZE), so a big upload is never
held in memory; `nothing` as soon as it's longer than `limit`.
"""
function read_body(stream, hreq, limit; spool = something(get(settings, :FILE_UPLOAD_MAX_MEMORY_SIZE, nothing), 2_621_440))
    cl = tryparse(Int, hreq_header(hreq, "Content-Length"))
    limit === nothing || cl === nothing || cl <= limit || return nothing      # refuse without reading it
    out = IOBuffer()
    file, fio = nothing, nothing
    total = 0
    chunk = Vector{UInt8}(undef, 64 * 1024)
    try
        while true
            n = readbytes!(stream, chunk, length(chunk))
            n == 0 && break
            total += n
            limit === nothing || total <= limit || (fio === nothing || close(fio); file === nothing || rm(file; force = true); return nothing)
            if fio === nothing && total > spool
                file, fio = mktemp(something(get(settings, :FILE_UPLOAD_TEMP_DIR, nothing), tempdir()); cleanup = false)
                write(fio, take!(out))
            end
            fio === nothing ? write(out, view(chunk, 1:n)) : write(fio, view(chunk, 1:n))
        end
    catch
        fio === nothing || close(fio)
        file === nothing || rm(file; force = true)
        rethrow()
    end
    fio === nothing && return take!(out)
    close(fio)
    file
end

"""
Stream handler for `HTTP.listen`: like `http_handler`, plus streaming responses sent as they
are produced and WebSocket handshakes for `websocket` views.
"""
function stream_handler(stream::HTTP.Stream; secure::Bool = false)
    RELOAD[] && reload_if_changed()                   # runserver with Revise: changed code first
    hreq = HTTP.startread(stream)
    body = read_body(stream, hreq, body_limit(hreq))
    if body === nothing             # Django's RequestDataTooBig
        log!("juango.security.RequestDataTooBig", :warning, "Request body too big: $(hreq.target)")
        msg = Vector{UInt8}("<h1>Bad Request (400)</h1><p>Request body exceeded the size limit.</p>")
        HTTP.setstatus(stream, 400)
        out = stream.response.headers
        HTTP.appendheader(out, "Content-Type", "text/html; charset=utf-8")
        HTTP.appendheader(out, "Content-Length", string(length(msg)))
        hreq.proto_major < 2 && HTTP.appendheader(out, "Connection", "close")    # the unread body is left behind
        HTTP.startwrite(stream)
        write(stream, msg)
        return nothing
    end
    req = body isa String ? from_http(hreq, remote_ip(stream); body = UInt8[], body_file = body) :
                            from_http(hreq, remote_ip(stream); body = body)
    secure && (req.meta[:secure] = true)       # served over TLS
    upgrade = HTTP.WebSockets.isupgrade(hreq)
    upgrade && (req.meta[:websocket_upgrade] = true)
    # HTTP.jl runs connections on the :interactive thread pool; views run on the :default pool so
    # slow ones don't hold up the server (start Julia with e.g. `--threads=4,1`).
    # (runserver --nothreading: one request at a time, as Django's)
    resp = RUNSERVER_THREADING[] ? Base.fetch(Threads.@spawn :default handle_request(req)) : lock(() -> handle_request(req), RUNSERVER_LOCK)
    accept = get(req.meta, :websocket_accept, nothing)
    if upgrade && accept !== nothing && resp.status == 101
        if websocket_origin_allowed(req)
            log_request(req, resp)
            view, kwargs = accept
            try
                proto = select_subprotocol(req, view.subprotocols)
                # Juango checked the origin above (same host or CSRF_TRUSTED_ORIGINS).
                # (frames up to WEBSOCKET_MAX_FRAME_BYTES, and 16 of them to a message: HTTP.jl's defaults allow 16 MiB × 1024)
                HTTP.WebSockets.upgrade(stream; subprotocols = proto === nothing ? String[] : [proto],
                                        check_origin = (_, _) -> true,
                                        maxframesize = something(get(settings, :WEBSOCKET_MAX_FRAME_BYTES, nothing), 1_048_576),
                                        maxfragmentation = 16) do ws
                    isempty(kwargs) ? view.handler(ws, req) : view.handler(ws, req; kwargs...)
                end
            catch e
                is_disconnect(e) ||
                    @error "Error in WebSocket handler for $(req.path)" exception = (e, catch_backtrace())
            end
            return nothing
        end
        resp = HttpResponseForbidden("<h1>403 Forbidden</h1><p>WebSocket origin not allowed.</p>")
    elseif resp.status == 101
        resp = HttpResponseBadRequest("<h1>Bad Request (400)</h1><p>Expected a WebSocket handshake.</p>")
    end
    log_request(req, resp)
    write_response(stream, req, resp)
end

# --- reloading code (runserver with Revise.jl) --------------------------------------------------------
#
# Revise.jl updates functions in place when their files change. Julia can't redefine a struct, so a
# changed @model needs a restart; everything else (views, urls, forms, admin, settings, Juango's own
# code when it's dev'd) takes effect on the next request.

const RELOAD = Ref(false)
const RUNSERVER_THREADING = Ref(true)
const RUNSERVER_LOCK = ReentrantLock()
const RELOAD_HOOKS = Function[]
const RELOAD_LOCK = ReentrantLock()

"""
    project_include(path)

`include` a project file into `Main`, tracked by Revise when it's loaded (so `runserver` picks up
changes to it). The project.jl that `startproject` writes uses it.
"""
project_include(path::AbstractString) = (R = revise_module(); R === nothing ? Base.include(Main, path) :
                                         Base.invokelatest(R.includet, Main, path))

"Run `f()` after runserver has reloaded changed code (the generated project.jl re-applies its settings)."
on_reload!(f) = (push!(RELOAD_HOOKS, f); f)

"The loaded Revise module, or nothing."
revise_module() = (m = get(Base.loaded_modules, Base.PkgId(Base.UUID("295af30f-e4ad-537b-8983-00126c2a3abe"), "Revise"), nothing);
                   m isa Module ? m : nothing)

"""
Apply changed code before a request (`runserver` with Revise): if any tracked file changed,
`Revise.revise()`, then the reload hooks, then Juango's caches (middleware chain, URL resolver,
model relations) are cleared. `R` is the Revise module.
"""
function reload_if_changed(R = revise_module())
    (RELOAD[] && R !== nothing) || return false
    queue = isdefined(R, :revision_queue) ? R.revision_queue : nothing
    queue !== nothing && isempty(queue) && return false
    lock(RELOAD_LOCK) do
        try
            Base.invokelatest(R.revise)
        catch e
            msg = sprint(showerror, e)
            if occursin("redefinition", msg)
                @warn "Restart the server: a struct (a @model?) changed, which Julia can't redefine.\n$msg"
            else
                @error "Reloading failed" exception = (e, catch_backtrace())
            end
            return false
        end
        for h in RELOAD_HOOKS
            try
                Base.invokelatest(h)
            catch e
                @error "A reload hook failed" exception = (e, catch_backtrace())
            end
        end
        foreach(h -> h(), SETTINGS_CHANGED_HOOKS)         # handler chain, URL reverse index, ...
        invalidate_relations!()
        @info "Reloaded changed code."
        true
    end
end

"""
The lines runserver prints when it starts listening (Django's on_bind): its address and, unless
JUANGO_RUNSERVER_HIDE_WARNING (or DJANGO_RUNSERVER_HIDE_WARNING) is "true", that it isn't for production.
"""
function runserver_banner(scheme, host, port)
    shown = host == "0" ? "0.0.0.0" : occursin(':', host) ? "[$host]" : host
    hide = lowercase(get(ENV, "JUANGO_RUNSERVER_HIDE_WARNING", get(ENV, "DJANGO_RUNSERVER_HIDE_WARNING", ""))) == "true"
    "Starting development server at $scheme://$shown:$port/\nQuit the server with CONTROL-C." *
        (hide ? "" : "\n\nWARNING: This is a development server. Do not use it in a production setting. " *
                     "Use a production server instead (see the README's Deployment section).")
end

"""
    runserver(host="127.0.0.1", port=8000; block=true, certfile=nothing, keyfile=nothing, reload=true, threading=true, static=:debug)

Start the development server. With `block=false` the server runs in the background and the
`HTTP.Server` is returned (stop it with `close(server)`). `threading = false` handles one request at a time
(Django's `--nothreading`); `static` is `:debug` (static files served with DEBUG on), `:never` (`--nostatic`)
or `:always` (`--insecure`: with DEBUG off too).

It speaks HTTP/1.1, and HTTP/2 to clients that ask for it. Pass `certfile` and `keyfile` (PEM)
to serve HTTPS, where browsers pick HTTP/2. Start Julia with an interactive thread, e.g.
`julia --threads=4,1`, so the server keeps answering while views run on the other threads.
"""
function runserver(host::AbstractString = "127.0.0.1", port::Integer = 8000; block::Bool = true, quiet = false,
                   certfile = nothing, keyfile = nothing, reload::Bool = true, threading::Bool = true, static::Symbol = :debug)
    (certfile === nothing) == (keyfile === nothing) ||
        throw(ArgumentError("runserver: pass both certfile and keyfile, or neither"))
    static in (:debug, :never, :always) || throw(ArgumentError("runserver: static must be :debug, :never or :always"))
    RUNSERVER_THREADING[] = threading
    RUNSERVER_STATIC[] = static
    scheme = certfile === nothing ? "http" : "https"
    if !quiet
        msgs = try run_checks() catch; CheckMessage[] end          # the system checks, as Django's runserver
        isempty(msgs) || report_checks(msgs)
        um = try Migrations.unapplied_migrations_message() catch; nothing end     # (as Django's: unapplied migrations, #236)
        um === nothing || println(um)
        println(Dates.format(now(), "U dd, yyyy - HH:MM:SS"))
        println("Juango version $VERSION_STRING (Julia $(VERSION)), DEBUG = $(settings.DEBUG)")
        println(runserver_banner(scheme, host, port))
    end
    RELOAD[] = reload && revise_module() !== nothing
    if !quiet
        RELOAD[] && println("Reloading changed code with Revise.jl (--noreload turns it off).")
        flush(stdout)
    end
    server = if certfile === nothing
        HTTP.listen!(stream_handler, host, Int(port); server_timeouts()...)
    else
        config = TLS.Config(; cert_file = string(certfile), key_file = string(keyfile),
                              alpn_protocols = ["h2", "http/1.1"])
        addr = (occursin(':', host) ? "[$host]" : host) * ":$port"
        HTTP.listen!(s -> stream_handler(s; secure = true), TLS.listen("tcp", addr, config); server_timeouts()...)
    end
    block || return server
    try
        wait(server)
    finally
        close(server)
    end
end
