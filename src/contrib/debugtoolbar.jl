# Debug toolbar --------------------------------------------------------------------------------
#
# django-debug-toolbar: panels showing what a request did. The SQL it ran (with timings,
# duplicates, "similar" queries that differ only in their parameters, which is what an N+1 looks
# like, where in your code each query came from, and EXPLAIN / Select / Profile for each SELECT),
# the templates it rendered and their context, the request and response, timings, settings,
# versions, cache calls, signals, static files, tasks enqueued, alerts (a file input in a form
# without multipart), and, off by default, profiling and redirect interception. Add the
# middleware and list your address in INTERNAL_IPS:
#
#     configure!(DEBUG = true, INTERNAL_IPS = ["127.0.0.1", "::1"],
#                MIDDLEWARE = [DebugToolbarMiddleware, Juango.default_settings()[:MIDDLEWARE]...])
#
# HTML pages get the toolbar before `</body>`. Every recorded request (htmx partials and JSON
# responses too) is also kept for /__debug__/ (DEBUG_TOOLBAR_PREFIX), the last
# DEBUG_TOOLBAR_HISTORY of them, and its response carries an `X-Juango-Debug` header with its
# page there.
#
# DEBUG_TOOLBAR_PANELS lists the panels (types or instances of DebugPanel, or django-debug-toolbar's
# dotted names); third-party panels subtype DebugPanel. DEBUG_TOOLBAR_CONFIG takes
# django-debug-toolbar's options: DISABLE_PANELS, SHOW_COLLAPSED, RENDER_PANELS,
# SKIP_TEMPLATE_PREFIXES, HIDE_IN_STACKTRACES, SHOW_TEMPLATE_CONTEXT, EXTRA_SIGNALS,
# OBSERVE_REQUEST_CALLBACK, UPDATE_ON_FETCH, SQL_WARNING_THRESHOLD and PRETTIFY_SQL.
#
# The recording is task-local, so requests served at the same time don't mix, and queries run
# by tasks a view starts with `run_async` count for the request too.

const DEBUG_HISTORY = Pair{String,DebugRecord}[]
const DEBUG_HISTORY_LOCK = ReentrantLock()
const DEBUG_MAX_QUERIES = 5000                # per request; after that only the count goes up
const JUANGO_SRC = normpath(joinpath(@__DIR__, ".."))

const DEBUG_TOOLBAR_CONFIG_DEFAULTS = Dict{String,Any}(
    "DISABLE_PANELS" => ["ProfilingPanel", "RedirectsPanel"],
    "SHOW_COLLAPSED" => false,
    "RENDER_PANELS" => true,
    "SKIP_TEMPLATE_PREFIXES" => ["django/forms/widgets/", "admin/widgets/", "juango/forms/widgets/"],
    "HIDE_IN_STACKTRACES" => String[],
    "SHOW_TEMPLATE_CONTEXT" => true,
    "EXTRA_SIGNALS" => Any[],
    "OBSERVE_REQUEST_CALLBACK" => nothing,
    "UPDATE_ON_FETCH" => false,
    "SQL_WARNING_THRESHOLD" => 500,             # ms: slower queries are flagged
    "PRETTIFY_SQL" => true,
    "PROFILER_MAX_DEPTH" => 10,
)
"A DEBUG_TOOLBAR_CONFIG option (django-debug-toolbar's), or its default."
function toolbar_config(k::AbstractString)
    c = get(settings, :DEBUG_TOOLBAR_CONFIG, nothing)
    if c isa AbstractDict
        haskey(c, k) && return c[k]
        haskey(c, Symbol(k)) && return c[Symbol(k)]
    end
    DEBUG_TOOLBAR_CONFIG_DEFAULTS[k]
end

"""
    show_debug_toolbar(req) -> Bool

Whether to record `req` and show it the toolbar: `DEBUG_TOOLBAR_SHOW(req)` when that setting is
a function, otherwise `DEBUG` is on and the client's address is in `INTERNAL_IPS`.
"""
function show_debug_toolbar(req::Request)
    f = settings.DEBUG_TOOLBAR_SHOW
    f === nothing || return f(req)::Bool
    settings.DEBUG && string(get(req.meta, :remote_addr, "")) in settings.INTERNAL_IPS
end

function record_query!(rec::DebugRecord, sql::AbstractString, @nospecialize(params), seconds::Float64, err)
    bt = rec.stacktraces ? backtrace() : Union{Ptr{Nothing},Base.InterpreterIP}[]
    lock(rec.lock) do
        q = DebugQuery(String(sql), Any[p for p in params], seconds, current_alias(), bt, err, length(rec.templates))
        if length(rec.queries) < DEBUG_MAX_QUERIES
            push!(rec.queries, q)
        else
            rec.info[:dropped_queries] = get(rec.info, :dropped_queries, 0)::Int + 1
            rec.info[:dropped_seconds] = get(rec.info, :dropped_seconds, 0.0)::Float64 + seconds
        end
    end
    nothing
end

function record_template!(rec::DebugRecord, name::AbstractString, how::String, @nospecialize(stack))
    any(p -> startswith(name, p), toolbar_config("SKIP_TEMPLATE_PREFIXES")) && return nothing
    ctx = Pair{String,String}[]
    if stack !== nothing && toolbar_config("SHOW_TEMPLATE_CONTEXT") === true
        seen = Set{String}()
        for layer in Iterators.reverse(stack), (k, v) in layer       # innermost first, as the template sees it
            k = string(k)
            k in seen && continue
            push!(seen, k)
            push!(ctx, k => debug_repr(v))
        end
        sort!(ctx; by = first)
    end
    lock(() -> push!(rec.templates, DebugTemplate(String(name), how, ctx)), rec.lock)
    nothing
end

"Add an entry to one of the record's lists (cache calls, static files, tasks: the panels' data)."
function record_debug_item!(rec::DebugRecord, key::Symbol, @nospecialize(item))
    lock(rec.lock) do
        push!(get!(() -> Any[], rec.info, key)::Vector{Any}, item)
    end
    nothing
end
"(the cache panel) A cache call: `op`, the key, what came back and how long it took."
function record_cache_call!(op::String, @nospecialize(key), @nospecialize(result), seconds::Float64, cache_name)
    rec = current_debug_record()
    rec === nothing && return nothing
    record_debug_item!(rec, :cache_calls, (op = op, key = string(key), result = debug_repr(result), seconds = seconds, cache = string(cache_name)))
end
"(the static files panel) A static file a page linked to."
function record_static_file!(path::AbstractString, url::AbstractString)
    rec = current_debug_record()
    rec === nothing && return nothing
    record_debug_item!(rec, :static_files, String(path) => String(url))
end
function debug_task_enqueued(sender; task_result = nothing, kw...)
    rec = current_debug_record()
    (rec === nothing || task_result === nothing) && return nothing
    t = try task_result.task.module_path catch; string(typeof(task_result)) end
    args = try debug_repr(task_result.args) catch; "" end
    record_debug_item!(rec, :tasks, (task = string(t), args = args, backend = string(sender), id = string(try task_result.id catch; "" end)))
end

"""
A short description of a value for the toolbar, which never runs a query or evaluates anything
lazy (querysets, the lazy user, lazy translations are described by their type).
"""
function debug_repr(@nospecialize(v))
    s = try
        if v isa Union{AbstractString,Number,Bool,Nothing,Symbol,Dates.TimeType,Char}
            repr(v)
        elseif v isa Model
            string("<", nameof(typeof(v)), ": pk=", repr(get(getfield(v, :_data)::Dict{Symbol,Any}, :id, nothing)), ">")
        elseif v isa QuerySet
            sprint(show, v)
        elseif v isa Union{AbstractVector,AbstractSet,Tuple}
            n = length(v)
            string(typeof(v) <: Tuple ? "Tuple" : nameof(typeof(v)), " with ", n, n == 1 ? " item" : " items",
                   n == 0 ? "" : ": " * join((debug_repr(x) for x in Iterators.take(v, 3)), ", ") * (n > 3 ? ", …" : ""))
        elseif v isa AbstractDict
            n = length(v)
            string(nameof(typeof(v)), " with ", n, n == 1 ? " key" : " keys",
                   n == 0 ? "" : ": " * join((repr(string(k)) for k in Iterators.take(keys(v), 6)), ", ") * (n > 6 ? ", …" : ""))
        else
            string(typeof(v))
        end
    catch
        string(typeof(v))
    end
    length(s) > 300 ? first(s, 300) * "…" : s
end

# --- panels ---------------------------------------------------------------------------------

"""
    DebugPanel

A debug toolbar panel. Third-party panels subtype it, list the type in DEBUG_TOOLBAR_PANELS, and
define `panel_title(p)`, `panel_content(io, p, req, rec)` (the panel's HTML) and as needed
`panel_nav_subtitle(p, rec)`, `panel_process_request!(p, req, rec)` (before the view),
`panel_generate_stats!(p, req, resp, rec)` (after it; keep what you need in `rec.info`),
`panel_enabled_by_default(p)`, `panel_has_content(p)` and `panel_id(p)`.
"""
abstract type DebugPanel end
"The toolbar's panels, in order: `DEBUG_TOOLBAR_PANELS` takes types, instances or django-debug-toolbar's dotted names."
struct VersionsPanel <: DebugPanel end
struct TimerPanel <: DebugPanel end
struct SettingsPanel <: DebugPanel end
struct RequestPanel <: DebugPanel end
struct SQLPanel <: DebugPanel end
struct StaticFilesPanel <: DebugPanel end
struct TemplatesPanel <: DebugPanel end
struct AlertsPanel <: DebugPanel end
struct CachePanel <: DebugPanel end
struct SignalsPanel <: DebugPanel end
struct TasksPanel <: DebugPanel end
struct ResponsePanel <: DebugPanel end
struct RedirectsPanel <: DebugPanel end
struct ProfilingPanel <: DebugPanel end

panel_id(p::DebugPanel) = string(nameof(typeof(p)))
panel_title(p::DebugPanel) = replace(string(nameof(typeof(p))), r"Panel$" => "")
panel_nav_subtitle(::DebugPanel, rec) = ""
panel_has_content(::DebugPanel) = true
panel_enabled_by_default(::DebugPanel) = true
panel_process_request!(::DebugPanel, req, rec) = nothing
panel_generate_stats!(::DebugPanel, req, resp, rec) = nothing
panel_content(io::IO, p::DebugPanel, req, rec) = nothing
"Whether the panel's section starts open in the toolbar."
panel_open(::DebugPanel, rec) = false

const DEBUG_DEFAULT_PANELS = Any[VersionsPanel, TimerPanel, SettingsPanel, RequestPanel, SQLPanel, StaticFilesPanel,
                                 TemplatesPanel, AlertsPanel, CachePanel, SignalsPanel, TasksPanel, ResponsePanel,
                                 RedirectsPanel, ProfilingPanel]
const DEBUG_PANEL_NAMES = Dict{String,Any}(
    "debug_toolbar.panels.history.HistoryPanel" => nothing,        # (the history is the toolbar's own pages here)
    "debug_toolbar.panels.versions.VersionsPanel" => VersionsPanel, "debug_toolbar.panels.timer.TimerPanel" => TimerPanel,
    "debug_toolbar.panels.settings.SettingsPanel" => SettingsPanel, "debug_toolbar.panels.headers.HeadersPanel" => ResponsePanel,
    "debug_toolbar.panels.request.RequestPanel" => RequestPanel, "debug_toolbar.panels.sql.SQLPanel" => SQLPanel,
    "debug_toolbar.panels.staticfiles.StaticFilesPanel" => StaticFilesPanel, "debug_toolbar.panels.templates.TemplatesPanel" => TemplatesPanel,
    "debug_toolbar.panels.alerts.AlertsPanel" => AlertsPanel, "debug_toolbar.panels.cache.CachePanel" => CachePanel,
    "debug_toolbar.panels.signals.SignalsPanel" => SignalsPanel, "debug_toolbar.panels.tasks.TasksPanel" => TasksPanel,
    "debug_toolbar.panels.community.CommunityPanel" => nothing,
    "debug_toolbar.panels.redirects.RedirectsPanel" => RedirectsPanel, "debug_toolbar.panels.profiling.ProfilingPanel" => ProfilingPanel)

function debug_panel_instance(@nospecialize(x))
    x isa DebugPanel && return x
    x isa Type && x <: DebugPanel && return x()
    if x isa AbstractString || x isa Symbol
        s = string(x)
        haskey(DEBUG_PANEL_NAMES, s) && return (t = DEBUG_PANEL_NAMES[s]; t === nothing ? nothing : t())
        for t in DEBUG_DEFAULT_PANELS
            string(nameof(t)) == s && return t()
        end
    end
    throw(ImproperlyConfigured("DEBUG_TOOLBAR_PANELS: $(repr(x)) is not a DebugPanel"))
end
"The configured panels (DEBUG_TOOLBAR_PANELS, or all of them)."
debug_panels() = DebugPanel[p for p in (debug_panel_instance(x) for x in something(get(settings, :DEBUG_TOOLBAR_PANELS, nothing), DEBUG_DEFAULT_PANELS)) if p !== nothing]
"Whether a panel is on for this request: a `jdt<id>` cookie (`on`/`off`), else not in DISABLE_PANELS (or its own default)."
function debug_panel_enabled(p::DebugPanel, req::Request)
    c = get(req.COOKIES, "jdt" * panel_id(p), nothing)
    c == "on" && return true
    c == "off" && return false
    disabled = Set(string(d) for d in toolbar_config("DISABLE_PANELS"))
    names = (panel_id(p), string(nameof(typeof(p))), string(parentmodule(typeof(p)), ".", nameof(typeof(p))))
    any(n -> n in disabled || any(d -> endswith(d, "." * n), disabled), names) && return false
    panel_enabled_by_default(p)
end

"""
    DebugToolbarMiddleware

Records what each request shown the toolbar did (see `show_debug_toolbar`), adds the toolbar to
HTML pages, and serves the history of recorded requests at `DEBUG_TOOLBAR_PREFIX`. Put it after
any middleware that compresses or encodes the body (GZipMiddleware) and after
ContentSecurityPolicyMiddleware, as early as possible otherwise so the queries of later
middleware (sessions, authentication) are recorded too.
"""
function DebugToolbarMiddleware(get_response)
    isdefined(@__MODULE__, :task_enqueued) && connect!(task_enqueued, debug_task_enqueued; dispatch_uid = "juango.debugtoolbar.tasks")
    function (req::Request)
        show_debug_toolbar(req) || return get_response(req)
        prefix = settings.DEBUG_TOOLBAR_PREFIX
        startswith(req.path, prefix) && return debug_history_response(req, req.path[ncodeunits(prefix)+1:end])
        rec = DebugRecord(settings.DEBUG_TOOLBAR_STACKTRACES)
        panels = [p for p in debug_panels() if debug_panel_enabled(p, req)]
        rec.info[:panels] = panels
        gc0, bytes0 = Base.gc_num(), Base.gc_bytes()
        t0 = time()
        resp = task_local_storage(:juango_debug, rec) do
            foreach(p -> panel_process_request!(p, req, rec), panels)
            prof = findfirst(p -> p isa ProfilingPanel, panels)
            r = prof === nothing ? get_response(req) : debug_profile(() -> get_response(req), rec)
            r.deferred === nothing || render_template_response!(req, r)   # so its queries and templates are recorded
            r
        end
        elapsed = time() - t0
        gc1 = Base.gc_num()
        fill_debug_info!(rec, req, resp, elapsed, Base.gc_bytes() - bytes0, (gc1.total_time - gc0.total_time) / 1e9)
        for p in panels
            r2 = panel_generate_stats!(p, req, resp, rec)
            r2 isa HttpResponse && (resp = r2)            # (the redirects panel replaces the response)
        end
        observe = toolbar_config("OBSERVE_REQUEST_CALLBACK")
        observe === nothing || observe(req) === true || return (inject_debug_toolbar!(resp, req, rec, ""); resp)
        id = string(time_ns(); base = 36)
        lock(DEBUG_HISTORY_LOCK) do
            push!(DEBUG_HISTORY, id => rec)
            n = length(DEBUG_HISTORY) - max(1, settings.DEBUG_TOOLBAR_HISTORY)
            n > 0 && deleteat!(DEBUG_HISTORY, 1:n)
        end
        setheader!(resp, "X-Juango-Debug", prefix * id * "/")
        inject_debug_toolbar!(resp, req, rec, id)
        resp
    end
end

function fill_debug_info!(rec::DebugRecord, req::Request, resp::HttpResponse, elapsed, allocated, gctime)
    rm = req.resolver_match
    mask(k, v) = occursin(r"pass|secret|token|key|signature"i, k) ? "********" : v
    info = rec.info
    info[:method] = req.method
    info[:path] = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string)
    info[:view] = rm === nothing ? "" : debug_view_name(rm.view)
    info[:url_name] = rm === nothing || rm.url_name === nothing ? "" :
                      (rm.namespace === nothing || isempty(rm.namespace) ? rm.url_name : rm.namespace * ":" * rm.url_name)
    info[:route] = rm === nothing ? "" : rm.route
    info[:kwargs] = rm === nothing ? Pair{String,String}[] : [string(k) => debug_repr(v) for (k, v) in rm.kwargs]
    info[:GET] = [k => join(v, ", ") for (k, v) in req.GET.data]
    info[:POST] = [k => mask(k, join(v, ", ")) for (k, v) in req.POST.data]
    info[:cookies] = sort!(collect(keys(req.COOKIES)))
    info[:request_headers] = sort!([k => (k in ("cookie", "authorization") ? "********" : v) for (k, v) in req.headers]; by = first)
    s = req.session
    info[:session] = s isa Session && s.loaded ? sort!([k => debug_repr(v) for (k, v) in s.data]; by = first) : nothing
    u = getfield(req, :user)                   # not req.user, which would look the user up
    info[:user] = u === nothing || u isa LazyUser ? "" : debug_repr(u)
    info[:status] = resp.status
    info[:response_headers] = [k => v for (k, v) in resp.headers]
    info[:content_type] = something(getheader(resp, "Content-Type"), "")
    info[:elapsed] = elapsed
    info[:allocated] = allocated
    info[:gctime] = gctime
    info[:when] = Dates.now()
    nothing
end

function debug_view_name(@nospecialize(v))
    try
        v isa Function ? string(parentmodule(v), ".", nameof(v)) : string(typeof(v))
    catch
        string(typeof(v))
    end
end

"Add the toolbar before the last `</body>` of an HTML response (left alone otherwise)."
function inject_debug_toolbar!(resp::HttpResponse, req::Request, rec::DebugRecord, id::String)
    resp.stream === nothing || return
    hasheader(resp, "Content-Encoding") && return
    occursin("text/html", lowercase(something(getheader(resp, "Content-Type"), ""))) || return
    body = String(copy(resp.body))
    m = nothing
    for x in eachmatch(r"</body\s*>"i, body)
        m = x
    end
    m === nothing && return
    io = IOBuffer()
    write(io, SubString(body, 1, prevind(body, m.offset)))
    write_debug_toolbar(io, req, rec, id; open = false)
    write(io, SubString(body, m.offset))
    resp.body = take!(io)
    hasheader(resp, "Content-Length") && setheader!(resp, "Content-Length", string(length(resp.body)))
    nothing
end

# --- the history pages and the SQL actions ----------------------------------------------------

function debug_history_response(req::Request, rest::AbstractString)
    rest = strip(rest, '/')
    hist = lock(() -> copy(DEBUG_HISTORY), DEBUG_HISTORY_LOCK)
    rest in ("sql_select", "sql_explain", "sql_profile") && return debug_sql_action(req, rest, hist)
    io = IOBuffer()
    write(io, "<!doctype html><html><head><meta charset=\"utf-8\"><title>Juango debug</title></head><body>")
    if isempty(rest)
        write(io, "<div class=\"jdt-history\"><h1>Recorded requests</h1>")
        if isempty(hist)
            write(io, "<p>Nothing recorded yet.</p>")
        else
            write(io, "<table><tr><th>When</th><th>Request</th><th>Status</th><th>Queries</th><th>SQL ms</th><th>Total ms</th></tr>")
            for (id, rec) in Iterators.reverse(hist)
                i = rec.info
                n, secs = query_totals(rec)
                print(io, "<tr><td>", Dates.format(i[:when], "HH:MM:SS"), "</td><td><a href=\"", escape_html(id), "/\">",
                      escape_html(i[:method]), " ", escape_html(i[:path]), "</a></td><td>", i[:status], "</td><td>", n,
                      "</td><td>", ms(secs), "</td><td>", ms(i[:elapsed]), "</td></tr>")
            end
            write(io, "</table>")
        end
        write(io, "</div>")
        write(io, "<style>", DEBUG_HISTORY_CSS, "</style>")
    else
        k = findfirst(p -> p.first == rest, hist)
        k === nothing && return HttpResponse("This request is no longer in the debug toolbar's history."; status = 404,
                                             content_type = "text/plain; charset=utf-8")
        print(io, "<p class=\"jdt-back\"><a href=\"", escape_html(settings.DEBUG_TOOLBAR_PREFIX), "\">← all recorded requests</a></p>")
        write_debug_toolbar(io, req, hist[k].second, rest; open = true)
    end
    write(io, "</body></html>")
    HttpResponse(take!(io))
end

"Whether a recorded statement may be run again from the toolbar: a single SELECT."
debug_sql_rerunnable(sql) = occursin(r"^\s*(\(\s*)*SELECT\b"i, sql) && !occursin(';', rstrip(sql, [';', ' ', '\n']))

"""
The SQL panel's actions (django-debug-toolbar's Select, Explain and Profile), at
`<prefix>sql_select/?request=<id>&query=<n>` and so on: run a recorded SELECT again and show its
rows, its query plan (EXPLAIN; EXPLAIN QUERY PLAN on SQLite), or (PostgreSQL and MySQL) its plan
with timings (EXPLAIN ANALYZE; ANALYZE on MariaDB).
"""
function debug_sql_action(req::Request, action::AbstractString, hist)
    bad(msg, st = 400) = HttpResponse(msg; status = st, content_type = "text/plain; charset=utf-8")
    k = findfirst(p -> p.first == get(req.GET, "request", ""), hist)
    k === nothing && return bad("This request is no longer in the debug toolbar's history.", 404)
    rec = hist[k].second
    n = something(tryparse(Int, get(req.GET, "query", "")), 0)
    1 <= n <= length(rec.queries) || return bad("No such query.", 404)
    q = rec.queries[n]
    debug_sql_rerunnable(q.sql) || return bad("Only SELECT statements can be run again.")
    rows, title = try
        using_db(q.alias) do
            b = backend()
            v = lowercase(vendor(b))
            if action == "sql_select"
                execute(q.sql, q.params), "SQL selected"
            elseif action == "sql_explain"
                execute((occursin("sqlite", v) ? "EXPLAIN QUERY PLAN " : "EXPLAIN ") * q.sql, q.params), "SQL explained"
            elseif occursin("postgres", v)
                execute("EXPLAIN ANALYZE " * q.sql, q.params), "SQL profiled"
            elseif occursin("mysql", v)
                r = try execute("ANALYZE " * q.sql, q.params) catch; execute("EXPLAIN ANALYZE " * q.sql, q.params) end
                r, "SQL profiled"
            else
                return bad("Profiling needs PostgreSQL or MySQL.")
            end
        end
    catch e
        e isa HttpResponse && return e
        return bad("The query failed: " * sprint(showerror, e))
    end
    rows isa HttpResponse && return rows
    io = IOBuffer()
    print(io, "<!doctype html><html><head><meta charset=\"utf-8\"><title>", title, "</title></head><body><div id=\"jdt\" class=\"jdt-page\">",
          "<h3>", title, "</h3><p class=\"jdt-dim\">", escape_html(q.alias), " · ", ms(q.seconds), " ms when recorded</p><pre>",
          escape_html(format_sql(q.sql)), "</pre>")
    isempty(q.params) || print(io, "<div class=\"jdt-params\">params: <code>", escape_html(repr(q.params)), "</code></div>")
    cols = isempty(rows) ? Symbol[] : collect(keys(first(rows)))
    write(io, "<table class=\"jdt-sql-result\"><tr>")
    foreach(c -> print(io, "<th>", escape_html(string(c)), "</th>"), cols)
    write(io, "</tr>")
    for r in rows
        write(io, "<tr>")
        foreach(c -> print(io, "<td><code>", escape_html(string(something(get(r, c, nothing), "NULL"))), "</code></td>"), cols)
        write(io, "</tr>")
    end
    isempty(rows) && write(io, "<tr><td>Empty set</td></tr>")
    print(io, "</table><p><a href=\"", escape_html(settings.DEBUG_TOOLBAR_PREFIX * hist[k].first), "/\">← back</a></p></div>",
          "<style nonce=\"", csp_nonce(req), "\">", DEBUG_TOOLBAR_CSS, "</style></body></html>")
    HttpResponse(take!(io))
end

const DEBUG_HISTORY_CSS = """
body{font:14px/1.4 system-ui,sans-serif;margin:0 0 4em;padding:1em;background:#fff;color:#222}
.jdt-history table{border-collapse:collapse}.jdt-history td,.jdt-history th{padding:.25em .75em;border-bottom:1px solid #ddd;text-align:left}
"""

# --- rendering --------------------------------------------------------------------------------

ms(secs) = string(round(secs * 1000; digits = 2))

function query_totals(rec::DebugRecord)
    n = length(rec.queries) + get(rec.info, :dropped_queries, 0)::Int
    secs = sum((q.seconds for q in rec.queries); init = 0.0) + get(rec.info, :dropped_seconds, 0.0)::Float64
    n, secs
end

"Line breaks before the main SQL clauses, so long statements can be read (unless PRETTIFY_SQL is off)."
function format_sql(sql::AbstractString)
    toolbar_config("PRETTIFY_SQL") === true || return String(sql)
    replace(sql, r"\s+(FROM|WHERE|INNER JOIN|LEFT OUTER JOIN|LEFT JOIN|GROUP BY|HAVING|ORDER BY|LIMIT|UNION ALL|UNION|RETURNING|VALUES|SET)\b" =>
                 s"\n\1")
end

"Juango's files left out of query stack traces: the query runner and request plumbing (handler, middleware, test client)."
const DEBUG_HIDDEN_FILES = ("core/utils.jl", "http/handler.jl", "http/server.jl", "http/middleware.jl", "http/security.jl",
                            "http/httpcache.jl", "contrib/htmx.jl", "contrib/debugtoolbar.jl", "testing/client.jl",
                            "template/engine.jl")

"Frames of a query's backtrace worth showing: the caller's code and Juango's views, templates and admin, not the ORM's internals, Base, packages or HIDE_IN_STACKTRACES."
function query_frames(q::DebugQuery, cache::Dict{Any,Vector{Base.StackTraces.StackFrame}})
    out = Base.StackTraces.StackFrame[]
    hide = [string(h) for h in toolbar_config("HIDE_IN_STACKTRACES")]
    for ip in q.backtrace
        frames = get!(() -> Base.StackTraces.lookup(ip), cache, ip)
        for f in frames
            f.from_c && continue
            file = string(f.file)
            if within(JUANGO_SRC, file)
                rel = relpath(file, JUANGO_SRC)
                (startswith(rel, "db") || rel in DEBUG_HIDDEN_FILES) && continue
            elseif startswith(file, "./") || startswith(file, "/cache/build/") || occursin("/share/julia/", file) ||
                   occursin("/packages/", file) || file == "none" || startswith(file, "REPL[")
                continue
            end
            if !isempty(hide)
                mod = f.linfo isa Core.MethodInstance ? string(parentmodule(f.linfo.def)) : ""
                any(h -> occursin(h, file) || (!isempty(mod) && (mod == h || startswith(mod, h * "."))), hide) && continue
            end
            push!(out, f)
            length(out) >= 12 && return out
        end
    end
    out
end

"A query's origin, in one line: the first frame of the caller's code, and the template it ran in, if any."
function write_query_origin(io::IO, rec::DebugRecord, q::DebugQuery, frames)
    k = findfirst(f -> !within(JUANGO_SRC, string(f.file)), frames)
    f = frames[something(k, 1)]
    print(io, "from ", escape_html(string(f.func)), " <span class=\"jdt-loc\">", escape_html(basename(string(f.file))), ":", f.line, "</span>")
    intemplate = any(f -> within(JUANGO_SRC, string(f.file)) && startswith(relpath(string(f.file), JUANGO_SRC), "template"), frames)
    if intemplate && q.templates_started > 0
        print(io, ", in template <code>", escape_html(rec.templates[q.templates_started].name), "</code>")
    end
end

function write_frames(io::IO, frames)
    for f in frames
        file = string(f.file)
        juango = within(JUANGO_SRC, file)
        print(io, "<div", juango ? " class=\"jdt-dim\"" : "", ">", escape_html(string(f.func)), " <span class=\"jdt-loc\">",
              escape_html(juango ? "Juango/src/" * relpath(file, JUANGO_SRC) : file), ":", f.line, "</span></div>")
    end
end

function write_pairs(io::IO, title, ps)
    print(io, "<h4>", title, "</h4>")
    if ps === nothing || isempty(ps)
        write(io, "<p class=\"jdt-dim\">None</p>")
        return
    end
    write(io, "<table class=\"jdt-kv\">")
    for (k, v) in ps
        print(io, "<tr><th>", escape_html(k), "</th><td><code>", escape_html(v), "</code></td></tr>")
    end
    write(io, "</table>")
end

# the panels' content

panel_title(::TimerPanel) = "Timing"
panel_open(::TimerPanel, rec) = true
panel_nav_subtitle(::TimerPanel, rec) = ms(rec.info[:elapsed]) * " ms"
function panel_content(io::IO, ::TimerPanel, req, rec)
    info = rec.info
    nq, sql_secs = query_totals(rec)
    print(io, "<table class=\"jdt-kv\">",
          "<tr><th>Total</th><td>", ms(info[:elapsed]), " ms</td></tr>",
          "<tr><th>SQL</th><td>", ms(sql_secs), " ms in ", nq, nq == 1 ? " query" : " queries", "</td></tr>",
          "<tr><th>GC</th><td>", ms(info[:gctime]), " ms</td></tr>",
          "<tr><th>Allocated</th><td>", Base.format_bytes(info[:allocated]), " (by the whole process meanwhile)</td></tr>",
          "</table>")
end

panel_nav_subtitle(::VersionsPanel, rec) = "Julia " * string(VERSION)
function panel_generate_stats!(::VersionsPanel, req, resp, rec)
    vs = Pair{String,String}["Julia" => string(VERSION)]
    for m in sort!(collect(values(Base.loaded_modules)); by = m -> string(nameof(m)))
        v = try pkgversion(m) catch; nothing end
        v === nothing || push!(vs, string(nameof(m)) => string(v))
    end
    rec.info[:versions] = vs
    nothing
end
panel_content(io::IO, ::VersionsPanel, req, rec) = write_pairs(io, "Packages", get(rec.info, :versions, nothing))

panel_title(::SettingsPanel) = "Settings"
panel_generate_stats!(::SettingsPanel, req, resp, rec) = (rec.info[:settings] = report_settings(); nothing)
panel_content(io::IO, ::SettingsPanel, req, rec) = write_pairs(io, "Settings", get(rec.info, :settings, nothing))

panel_title(::SQLPanel) = "SQL"
panel_open(::SQLPanel, rec) = !isempty(rec.queries)
function panel_nav_subtitle(::SQLPanel, rec)
    nq, secs = query_totals(rec)
    string(nq, nq == 1 ? " query" : " queries", " in ", ms(secs), " ms")
end
function panel_content(io::IO, ::SQLPanel, req, rec)
    queries = rec.queries
    by_sql, by_both, preps = sql_groups(rec)
    similar = sort!([(c, s) for (s, c) in by_sql if c > 1]; rev = true)
    for (c, s) in similar
        print(io, "<p class=\"jdt-warn\">", c, " similar queries (same SQL, different parameters: an N+1?): <code>",
              escape_html(first(s, 160)), length(s) > 160 ? "…" : "", "</code></p>")
    end
    threshold = toolbar_config("SQL_WARNING_THRESHOLD")
    if get(rec.info, :dropped_queries, 0)::Int > 0
        print(io, "<p class=\"jdt-warn\">Only the first ", DEBUG_MAX_QUERIES, " queries are shown.</p>")
    end
    isempty(queries) && return nothing
    id = get(rec.info, :history_id, "")
    cache = Dict{Any,Vector{Base.StackTraces.StackFrame}}()
    write(io, "<table class=\"jdt-sql\"><tr><th>#</th><th>ms</th><th>Query</th></tr>")
    for (i, (q, p)) in enumerate(zip(queries, preps))
        dups = by_both[(q.sql, p)]
        sims = by_sql[q.sql]
        slow = threshold !== nothing && q.seconds * 1000 > threshold
        print(io, "<tr", slow ? " class=\"jdt-slow\"" : "", "><td>", i, "</td><td>", ms(q.seconds), "</td><td>")
        q.alias == "default" || print(io, "<span class=\"jdt-badge\">", escape_html(q.alias), "</span> ")
        slow && print(io, "<span class=\"jdt-badge jdt-bad\">slow</span> ")
        dups > 1 && print(io, "<span class=\"jdt-badge jdt-bad\">duplicated ×", dups, "</span> ")
        sims > 1 && dups < sims && print(io, "<span class=\"jdt-badge\">similar ×", sims, "</span> ")
        q.error === nothing || print(io, "<span class=\"jdt-badge jdt-bad\">error</span> ")
        print(io, "<pre>", escape_html(format_sql(q.sql)), "</pre>")
        isempty(q.params) || print(io, "<div class=\"jdt-params\">params: <code>", escape_html(p), "</code></div>")
        q.error === nothing || print(io, "<div class=\"jdt-err\">", escape_html(q.error), "</div>")
        if !isempty(id) && q.error === nothing && debug_sql_rerunnable(q.sql)
            base = settings.DEBUG_TOOLBAR_PREFIX
            qs = "?request=" * id * "&amp;query=" * string(i)
            print(io, "<div class=\"jdt-actions\"><a href=\"", escape_html(base), "sql_select/", qs, "\">Sel</a> · <a href=\"",
                  escape_html(base), "sql_explain/", qs, "\">Expl</a> · <a href=\"", escape_html(base), "sql_profile/", qs, "\">Prof</a></div>")
        end
        if rec.stacktraces
            frames = query_frames(q, cache)
            if !isempty(frames)
                write(io, "<details class=\"jdt-stack\"><summary>")
                write_query_origin(io, rec, q, frames)
                write(io, "</summary>")
                write_frames(io, frames)
                write(io, "</details>")
            end
        end
        write(io, "</td></tr>")
    end
    write(io, "</table>")
end
"Duplicates (same SQL and parameters) and similar queries (same SQL)."
function sql_groups(rec::DebugRecord)
    by_sql = Dict{String,Int}()
    by_both = Dict{Tuple{String,String},Int}()
    preps = [repr(q.params) for q in rec.queries]
    for (q, p) in zip(rec.queries, preps)
        by_sql[q.sql] = get(by_sql, q.sql, 0) + 1
        by_both[(q.sql, p)] = get(by_both, (q.sql, p), 0) + 1
    end
    by_sql, by_both, preps
end

panel_title(::TemplatesPanel) = "Templates"
panel_nav_subtitle(::TemplatesPanel, rec) = string(length(rec.templates), length(rec.templates) == 1 ? " template" : " templates")
function panel_content(io::IO, ::TemplatesPanel, req, rec)
    isempty(rec.templates) && write(io, "<p class=\"jdt-dim\">No templates were rendered.</p>")
    for t in rec.templates
        print(io, "<details class=\"jdt-tpl\"><summary><code>", escape_html(t.name), "</code> <span class=\"jdt-dim\">",
              t.how, "</span></summary>")
        if isempty(t.context)
            write(io, "<p class=\"jdt-dim\">", toolbar_config("SHOW_TEMPLATE_CONTEXT") === true ?
                                                (t.how == "render" ? "Empty context." : "Same context as the template that uses it.") :
                                                "The context isn't shown (SHOW_TEMPLATE_CONTEXT).", "</p>")
        else
            write_pairs(io, "Context", t.context)
        end
        write(io, "</details>")
    end
end

panel_title(::RequestPanel) = "Request"
panel_nav_subtitle(::RequestPanel, rec) = rec.info[:view]
function panel_content(io::IO, ::RequestPanel, req, rec)
    info = rec.info
    write(io, "<table class=\"jdt-kv\">")
    for (label, key) in (("Request", :path), ("View", :view), ("URL name", :url_name), ("Route", :route), ("User", :user))
        v = info[key]
        key == :path && (v = info[:method] * " " * v)
        isempty(v) || print(io, "<tr><th>", label, "</th><td><code>", escape_html(v), "</code></td></tr>")
    end
    write(io, "</table>")
    write_pairs(io, "URL arguments", info[:kwargs])
    write_pairs(io, "GET", info[:GET])
    write_pairs(io, "POST", info[:POST])
    write_pairs(io, "Cookies (names)", [c => "" for c in info[:cookies]])
    write_pairs(io, info[:session] === nothing ? "Session (not loaded by this request)" : "Session", info[:session])
    write_pairs(io, "Headers", info[:request_headers])
end

panel_title(::ResponsePanel) = "Response"
panel_nav_subtitle(::ResponsePanel, rec) = string(rec.info[:status])
panel_content(io::IO, ::ResponsePanel, req, rec) = write_pairs(io, "Headers", rec.info[:response_headers])

panel_title(::StaticFilesPanel) = "Static files"
panel_nav_subtitle(::StaticFilesPanel, rec) = (n = length(get(rec.info, :static_files, ())); string(n, n == 1 ? " file used" : " files used"))
function panel_content(io::IO, ::StaticFilesPanel, req, rec)
    print(io, "<p>STATIC_URL <code>", escape_html(string(settings.STATIC_URL)), "</code></p>")
    write_pairs(io, "Static files used", [String(first(x)) => String(last(x)) for x in get(rec.info, :static_files, Any[])])
end

panel_title(::CachePanel) = "Cache"
function panel_nav_subtitle(::CachePanel, rec)
    calls = get(rec.info, :cache_calls, Any[])
    string(length(calls), length(calls) == 1 ? " call in " : " calls in ", ms(sum((c.seconds for c in calls); init = 0.0)), " ms")
end
function panel_content(io::IO, ::CachePanel, req, rec)
    calls = get(rec.info, :cache_calls, Any[])
    if isempty(calls)
        write(io, "<p class=\"jdt-dim\">No cache calls.</p>")
        return nothing
    end
    gets = [c for c in calls if c.op == "get"]
    misses = count(c -> c.result == "nothing", gets)
    print(io, "<p>", length(calls), " calls · ", length(gets) - misses, " hits · ", misses, " misses</p>",
          "<table class=\"jdt-cache\"><tr><th>ms</th><th>Call</th><th>Key</th><th>Result</th><th>Cache</th></tr>")
    for c in calls
        print(io, "<tr><td>", ms(c.seconds), "</td><td>", escape_html(c.op), "</td><td><code>", escape_html(c.key), "</code></td><td><code>",
              escape_html(c.result), "</code></td><td>", escape_html(c.cache), "</td></tr>")
    end
    write(io, "</table>")
end

panel_title(::SignalsPanel) = "Signals"
"The signals the panel lists: Juango's own and EXTRA_SIGNALS."
function debug_signals()
    out = Pair{String,Signal}[]
    for n in (:pre_init, :post_init, :pre_save, :post_save, :pre_delete, :post_delete, :m2m_changed, :pre_migrate, :post_migrate,
              :class_prepared, :request_started, :request_finished, :got_request_exception, :setting_changed, :template_rendered,
              :connection_created, :user_logged_in, :user_logged_out, :user_login_failed, :task_enqueued, :task_started, :task_finished)
        isdefined(@__MODULE__, n) && (s = getfield(@__MODULE__, n)) isa Signal && push!(out, string(n) => s)
    end
    for s in toolbar_config("EXTRA_SIGNALS")
        s isa Signal && push!(out, (isempty(s.name) ? "(unnamed)" : s.name) => s)
        s isa Pair && last(s) isa Signal && push!(out, string(first(s)) => last(s))
    end
    out
end
function panel_generate_stats!(::SignalsPanel, req, resp, rec)
    rec.info[:signals] = [name => join([debug_view_name(r[2]) for r in lock(() -> copy(s.receivers), s.lock)], ", ") for (name, s) in debug_signals()]
    nothing
end
panel_nav_subtitle(::SignalsPanel, rec) = (s = get(rec.info, :signals, ()); string(sum((v == "" ? 0 : length(split(v, ", ")) for (_, v) in s); init = 0), " receivers of ", length(s), " signals"))
panel_content(io::IO, ::SignalsPanel, req, rec) = write_pairs(io, "Signals and their receivers", [k => (v == "" ? "—" : v) for (k, v) in get(rec.info, :signals, ())])

panel_title(::TasksPanel) = "Tasks"
panel_nav_subtitle(::TasksPanel, rec) = (n = length(get(rec.info, :tasks, ())); string(n, n == 1 ? " task enqueued" : " tasks enqueued"))
function panel_content(io::IO, ::TasksPanel, req, rec)
    ts = get(rec.info, :tasks, Any[])
    isempty(ts) && return write(io, "<p class=\"jdt-dim\">No tasks were enqueued.</p>")
    write(io, "<table><tr><th>Task</th><th>Arguments</th><th>Backend</th><th>Id</th></tr>")
    for t in ts
        print(io, "<tr><td><code>", escape_html(t.task), "</code></td><td><code>", escape_html(t.args), "</code></td><td>",
              escape_html(t.backend), "</td><td>", escape_html(t.id), "</td></tr>")
    end
    write(io, "</table>")
end

panel_title(::AlertsPanel) = "Alerts"
panel_nav_subtitle(::AlertsPanel, rec) = (n = length(get(rec.info, :alerts, ())); n == 0 ? "" : string(n, n == 1 ? " alert" : " alerts"))
panel_open(::AlertsPanel, rec) = !isempty(get(rec.info, :alerts, ()))
function panel_generate_stats!(::AlertsPanel, req, resp, rec)
    resp.stream === nothing && !hasheader(resp, "Content-Encoding") &&
        occursin("text/html", lowercase(something(getheader(resp, "Content-Type"), ""))) || return nothing
    rec.info[:alerts] = debug_form_alerts(String(copy(resp.body)))
    nothing
end
"django-debug-toolbar's alerts for a page: forms with a file input but no `enctype=\"multipart/form-data\"`."
function debug_form_alerts(html::AbstractString)
    attrs(tag) = Dict(lowercase(m[1]) => something(m[2], m[3], m[4], "") for m in eachmatch(r"([\w:-]+)(?:\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+)))?", tag))
    alerts = String[]
    forms = Dict{String,Dict{String,String}}()
    referencing = Dict{String,String}[]
    infile = nothing
    for m in eachmatch(r"<(/?)(form|input|button)\b([^>]*)>"i, html)
        tag, a = lowercase(m[2]), attrs(m[3])
        if m[1] == "/"
            if tag == "form" && infile !== nothing
                f, file, submits = infile
                if file && get(f, "enctype", "") != "multipart/form-data" && !any(s -> get(s, "formenctype", "") == "multipart/form-data", submits)
                    fa = join(["$k=\"$(f[k])\"" for k in ("class", "name", "action") if !isempty(get(f, k, ""))], " ")
                    push!(alerts, if haskey(f, "id")
                        "Form with id \"$(f["id"])\" contains file input, but does not have the attribute enctype=\"multipart/form-data\"."
                    elseif !isempty(fa)
                        "Form with attributes $fa contains file input, but does not have the attribute enctype=\"multipart/form-data\"."
                    else
                        "Form contains file input, but does not have the attribute enctype=\"multipart/form-data\"."
                    end)
                end
                infile = nothing
            end
        elseif tag == "form"
            haskey(a, "id") && (forms[a["id"]] = a)
            infile = (a, false, Dict{String,String}[])
        elseif infile !== nothing && isempty(get(a, "form", ""))
            if tag == "input" && get(a, "type", "") == "file"
                infile = (infile[1], true, infile[3])
            elseif (tag == "input" && get(a, "type", "") in ("submit", "image")) || tag == "button"
                push!(infile[3], a)
            end
        elseif tag == "input" && !isempty(get(a, "form", ""))
            push!(referencing, a)
        end
    end
    for a in referencing
        get(a, "type", "") == "file" || continue
        f = get(forms, a["form"], nothing)
        f !== nothing && get(f, "enctype", "") != "multipart/form-data" &&
            push!(alerts, "Input element references form with id \"$(a["form"])\", but the form does not have the attribute enctype=\"multipart/form-data\".")
    end
    alerts
end
function panel_content(io::IO, ::AlertsPanel, req, rec)
    as = get(rec.info, :alerts, String[])
    isempty(as) && return write(io, "<p class=\"jdt-dim\">There are no alerts.</p>")
    foreach(a -> print(io, "<p class=\"jdt-warn\">", escape_html(a), "</p>"), as)
end

panel_title(::RedirectsPanel) = "Intercept redirects"      # (off by default: in DISABLE_PANELS)
panel_has_content(::RedirectsPanel) = false
"With the redirects panel on, a redirect becomes a page with the toolbar and a link to where it went."
function panel_generate_stats!(::RedirectsPanel, req, resp, rec)
    (300 <= resp.status < 400 && (loc = getheader(resp, "Location")) !== nothing) || return nothing
    io = IOBuffer()
    print(io, "<!doctype html><html><head><meta charset=\"utf-8\"><title>Redirect</title></head><body><h1>", resp.status, " ",
          escape_html(resp.reason_phrase), "</h1><h2>Location: <a href=\"", escape_html(loc), "\">", escape_html(loc),
          "</a></h2><p class=\"notice\">The debug toolbar has intercepted this redirect so that you can see its debug information. ",
          "Turn off the Intercept redirects panel to go on as normal.</p></body></html>")
    r = HttpResponse(take!(io))
    for (k, v) in resp.headers
        lowercase(k) in ("location", "content-type", "content-length") || setheader!(r, k, v)
    end
    append!(r.cookies, resp.cookies)
    r
end

panel_title(::ProfilingPanel) = "Profiling"                # (off by default: in DISABLE_PANELS)
"The Profile standard library, when the project has loaded it (`using Profile`), or `nothing`."
debug_profile_module() = get(Base.loaded_modules, Base.PkgId(UUID("9abbd945-dff8-562f-b5e8-e1ebf5ef1b79"), "Profile"), nothing)
function debug_profile(f, rec)
    P = debug_profile_module()
    if P === nothing
        rec.info[:profile] = nothing
        return f()
    end
    Base.invokelatest(P.clear)
    r = nothing
    Base.invokelatest(P.start_timer)
    try
        r = f()
    finally
        Base.invokelatest(P.stop_timer)
    end
    io = IOBuffer()
    Base.invokelatest(P.print, IOContext(io, :displaysize => (1000, 200)); format = :tree, maxdepth = Int(toolbar_config("PROFILER_MAX_DEPTH")),
                      noisefloor = 2.0, mincount = 2)
    rec.info[:profile] = String(take!(io))
    r
end
function panel_content(io::IO, ::ProfilingPanel, req, rec)
    p = get(rec.info, :profile, nothing)
    p === nothing && return write(io, "<p class=\"jdt-dim\">Load Julia's Profile standard library (<code>using Profile</code>) to profile requests.</p>")
    print(io, "<pre>", escape_html(p), "</pre>")
end

"The toolbar's HTML for one recorded request."
function write_debug_toolbar(io::IO, req::Request, rec::DebugRecord, id::AbstractString; open::Bool)
    info = rec.info
    info[:history_id] = id
    nq, sql_secs = query_totals(rec)
    nonce = csp_nonce(req)
    by_sql, by_both, _ = sql_groups(rec)
    ndup = sum((c - 1 for c in values(by_both)); init = 0)
    panels = get(info, :panels, nothing)
    panels === nothing && (panels = DebugPanel[p for p in debug_panels() if debug_panel_enabled(p, req)])
    collapsed = !open && toolbar_config("SHOW_COLLAPSED") === true
    print(io, "<div id=\"jdt\"", open ? " class=\"jdt-page\"" : collapsed ? " class=\"jdt-collapsed\"" : "", "><details", open ? " open" : "",
          "><summary>", collapsed ? "JDT" : string("Juango debug · ", nq, nq == 1 ? " query" : " queries", ndup > 0 ? " ($ndup duplicated)" : "",
          " · ", ms(sql_secs), " ms SQL · ", ms(info[:elapsed]), " ms"), "</summary><div class=\"jdt-body\">")
    render = open || toolbar_config("RENDER_PANELS") !== false
    for p in panels
        panel_has_content(p) || continue
        title = panel_title(p)
        sub = panel_nav_subtitle(p, rec)
        label = p isa SQLPanel ? "SQL ($nq)" : p isa TemplatesPanel ? "Templates ($(length(rec.templates)))" :
                p isa ResponsePanel ? "Response ($(info[:status]))" : title
        if !render
            print(io, "<p class=\"jdt-nav\" data-panel=\"", escape_html(panel_id(p)), "\"><a href=\"", escape_html(settings.DEBUG_TOOLBAR_PREFIX * id),
                  "/#jdt-", escape_html(panel_id(p)), "\">", escape_html(label), "</a> <span class=\"jdt-dim\">", escape_html(sub), "</span></p>")
            continue
        end
        print(io, "<details id=\"jdt-", escape_html(panel_id(p)), "\"", panel_open(p, rec) ? " open" : "", "><summary>", escape_html(label),
              isempty(sub) || label != title ? "" : " <span class=\"jdt-dim\">" * escape_html(sub) * "</span>", "</summary>")
        panel_content(io, p, req, rec)
        write(io, "</details>")
    end
    print(io, "<p class=\"jdt-foot\"><a href=\"", escape_html(settings.DEBUG_TOOLBAR_PREFIX), "\">History</a>",
          open || isempty(id) ? "" : " · <a href=\"" * escape_html(settings.DEBUG_TOOLBAR_PREFIX * id) * "/\">This request</a>",
          "<span class=\"jdt-latest\"></span></p>")
    write(io, "</div></details></div>")
    print(io, "<style nonce=\"", nonce, "\">", DEBUG_TOOLBAR_CSS, "</style>")
    if !open && toolbar_config("UPDATE_ON_FETCH") === true
        # (UPDATE_ON_FETCH: a fetch() whose response was recorded links to its page in the toolbar)
        print(io, "<script nonce=\"", nonce, "\">(function(){var f=window.fetch;if(!f)return;window.fetch=function(){return f.apply(this,arguments)",
              ".then(function(r){var h=r.headers.get('X-Juango-Debug');if(h){var s=document.querySelector('#jdt .jdt-latest');",
              "if(s){s.textContent=' · ';var a=document.createElement('a');a.href=h;a.textContent='Latest fetch';s.appendChild(a);}}return r;});};})();</script>")
    end
    nothing
end

const DEBUG_TOOLBAR_CSS = """
#jdt{all:initial;position:fixed;right:8px;bottom:8px;z-index:2147483647;font:13px/1.4 system-ui,sans-serif;color:#1d1d1f;
  max-width:min(960px,calc(100vw - 16px))}
#jdt.jdt-page{position:static;max-width:none}
#jdt *{box-sizing:border-box}
#jdt>details{background:#fff;border:1px solid #c9c9cf;border-radius:6px;box-shadow:0 2px 10px rgba(0,0,0,.18)}
#jdt>details>summary{cursor:pointer;padding:6px 10px;background:#0b6e4f;color:#fff;border-radius:5px;font-weight:600;white-space:nowrap}
#jdt>details[open]>summary{border-radius:5px 5px 0 0}
#jdt .jdt-body{max-height:75vh;overflow:auto;padding:6px 10px}
#jdt.jdt-page .jdt-body{max-height:none}
#jdt .jdt-body>details>summary{cursor:pointer;font-weight:600;padding:4px 0;border-bottom:1px solid #e3e3e8}
#jdt table{border-collapse:collapse;width:100%;margin:4px 0}
#jdt td,#jdt th{text-align:left;vertical-align:top;padding:3px 6px;border-bottom:1px solid #eee}
#jdt .jdt-kv th{width:12em;font-weight:500;color:#555;word-break:break-all}
#jdt pre{margin:2px 0;white-space:pre-wrap;word-break:break-word;font:12px/1.35 ui-monospace,monospace}
#jdt code{font:12px ui-monospace,monospace;word-break:break-word}
#jdt h4{margin:8px 0 2px;font-size:13px}
#jdt p{margin:4px 0}
#jdt a{color:#0b6e4f}
#jdt .jdt-dim{color:#777}
#jdt .jdt-loc{color:#777;font-size:12px}
#jdt .jdt-warn{background:#fff4d6;border-left:3px solid #e0a800;padding:3px 6px}
#jdt .jdt-err{color:#b00020}
#jdt .jdt-badge{display:inline-block;font-size:11px;padding:0 5px;border-radius:8px;background:#e6e6eb}
#jdt .jdt-bad{background:#fbd5d5;color:#8a1010}
#jdt .jdt-params{color:#555}
#jdt .jdt-stack summary{cursor:pointer;color:#555;font-size:12px}
#jdt .jdt-stack div{font:12px ui-monospace,monospace;padding-left:1em}
#jdt .jdt-foot{margin-top:8px}
#jdt .jdt-slow{background:#fff0f0}
#jdt .jdt-actions{font-size:12px}
#jdt.jdt-collapsed>details:not([open])>summary{padding:4px 8px}
@media (prefers-color-scheme:dark){
  #jdt{color:#e6e6e6}#jdt>details{background:#1e1f22;border-color:#3a3b40}
  #jdt td,#jdt th,#jdt .jdt-body>details>summary{border-color:#33343a}#jdt .jdt-kv th,#jdt .jdt-dim,#jdt .jdt-loc,#jdt .jdt-params{color:#a0a0a8}
  #jdt .jdt-warn{background:#3a3115}#jdt .jdt-badge{background:#33343a}#jdt .jdt-bad{background:#5a1e1e;color:#ffd0d0}
  #jdt a{color:#5fd3a8}#jdt .jdt-err{color:#ff8a8a}}
"""
