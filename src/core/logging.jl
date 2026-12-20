# Logging --------------------------------------------------------------------------------------------
#
# Named loggers in a hierarchy ("juango.db.backends" passes its records up to "juango", then the
# root), configured by the LOGGING setting in the shape of Django's dictConfig:
#
#     configure!(LOGGING = Dict(
#         "handlers" => Dict(
#             "console" => Dict("class" => "console", "level" => "INFO", "format" => "{levelname} {name}: {message}"),
#             "file" => Dict("class" => "file", "filename" => "site.log", "level" => "WARNING"),
#             "mail_admins" => Dict("class" => "mail_admins", "level" => "ERROR", "filters" => ["require_debug_false"])),
#         "loggers" => Dict(
#             "juango.request" => Dict("handlers" => ["mail_admins", "file"], "level" => "WARNING", "propagate" => false),
#             "juango.db.backends" => Dict("handlers" => ["console"], "level" => "DEBUG")),   # every SQL statement
#         "root" => Dict("handlers" => ["console"], "level" => "WARNING")))
#
# Handler classes: "julia" (Julia's logging, so @info-style output and your logger of choice),
# "console" (stderr, or "stream" => io), "file", "rotating_file" ("maxBytes", "backupCount"),
# "null", "mail_admins", "memory" (keeps records; for tests), Python's and Django's class paths
# ("logging.handlers.RotatingFileHandler", ...), or a handler value of your own (`emit(handler, record, formatter)`).
# A handler's "formatter" names one of "formatters" ("format", "style" '{' '%' or '$', "datefmt", "()"),
# or it gives its own "format". "disable_existing_loggers" => false keeps the default loggers LOGGING
# doesn't name. Juango logs to:
#   juango.request      5xx errors (ERROR, with the exception) and 4xx responses (WARNING)
#   juango.server       runserver's access log (INFO; 4xx WARNING, 5xx ERROR)
#   juango.template     variables that don't resolve (DEBUG)
#   juango.db.backends  each SQL statement and its duration (DEBUG)
#   juango.db.backends.schema  each migration (schema) statement (DEBUG)
#   juango.security     CSRF failures and disallowed hosts (WARNING)
#
#     log!("myapp.payments", :info, "charged"; amount = 10)
#
# Without LOGGING, errors go to Julia's logger, and 500 errors are mailed to ADMINS when DEBUG
# is false.

const LOG_LEVELS = Dict("DEBUG" => 10, "INFO" => 20, "WARNING" => 30, "ERROR" => 40, "CRITICAL" => 50)
log_level(l::Integer) = Int(l)
log_level(l) = LOG_LEVELS[uppercase(string(l))]
level_name(n::Integer) = something(findfirst(==(n), LOG_LEVELS), "LEVEL $n")

"A log record: logger name, level, message, time, extra data and an optional `(exception, backtrace)`."
struct LogRecord
    name::String
    level::Int
    message::String
    time::DateTime
    data::Dict{Symbol,Any}
    exception::Any
end

abstract type LogHandler end
"Write a record (define for your own handler types)."
function emit end

const DEFAULT_LOG_FORMAT = "[{asctime}] {levelname} {name}: {message}"

"""
    LoggingFormatter(format = DEFAULT_LOG_FORMAT; style = '{', datefmt = nothing, server = false, callback = nothing, colors = nothing)

How a handler writes a record (LOGGING's "formatters", Python's `logging.Formatter`): `format` in
`style` `'{'` (`"{levelname} {message}"`, `{name!r}` and `{name:<8}` too), `'%'` (`"%(levelname)-8s %(message)s"`)
or `'\$'` (`"\$levelname \${message}"`), with the record's `asctime` (`datefmt`, a strftime format), `levelname`,
`levelno`, `name`, `message`, `created`, `msecs`, `process`, `thread` and its data (`status_code`, ...).
`server` is Django's ServerFormatter (runserver's access log): the message colored by its `status_code` (with
`colors`, a termcolors style; by default the stream's), and `server_time`. `callback` (LOGGING's `"()" => f`)
is a function of the record giving the whole line instead.
"""
struct LoggingFormatter
    fmt::String
    style::Char
    datefmt::Union{Nothing,String}
    server::Bool
    callback::Any
    colors::Any
end
LoggingFormatter(fmt::AbstractString = DEFAULT_LOG_FORMAT; style = '{', datefmt = nothing, server::Bool = false, callback = nothing, colors = nothing) =
    LoggingFormatter(string(fmt), first(string(style)), datefmt === nothing ? nothing : string(datefmt), server, callback, colors)

mutable struct HandlerConf
    handler::Any
    level::Int
    filters::Vector{String}
    format::LoggingFormatter
end
HandlerConf(handler, level, filters, format::AbstractString) = HandlerConf(handler, level, filters, LoggingFormatter(format))

const STRFTIME_DAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
"A time in a strftime format (`%Y-%m-%d %H:%M:%S`, `%d/%b/%Y`, ...), for a formatter's `datefmt`."
function log_strftime(fmt::AbstractString, t::DateTime)
    io = IOBuffer()
    chars = collect(fmt)
    i = 1
    p2(x) = lpad(x, 2, '0')
    while i <= length(chars)
        c = chars[i]
        if c != '%' || i == length(chars)
            print(io, c); i += 1; continue
        end
        d = chars[i+1]
        i += 2
        d == 'Y' ? print(io, Dates.year(t)) : d == 'm' ? print(io, p2(Dates.month(t))) : d == 'd' ? print(io, p2(Dates.day(t))) :
        d == 'H' ? print(io, p2(Dates.hour(t))) : d == 'M' ? print(io, p2(Dates.minute(t))) : d == 'S' ? print(io, p2(Dates.second(t))) :
        d == 'y' ? print(io, p2(Dates.year(t) % 100)) : d == 'b' ? print(io, Dates.monthabbr(t)) : d == 'B' ? print(io, Dates.monthname(t)) :
        d == 'a' ? print(io, first(STRFTIME_DAYS[Dates.dayofweek(t)], 3)) : d == 'A' ? print(io, STRFTIME_DAYS[Dates.dayofweek(t)]) :
        d == 'j' ? print(io, lpad(Dates.dayofyear(t), 3, '0')) : d == 'f' ? print(io, lpad(Dates.millisecond(t) * 1000, 6, '0')) :
        d == 'I' ? print(io, p2(mod1(Dates.hour(t), 12))) : d == 'p' ? print(io, Dates.hour(t) < 12 ? "AM" : "PM") :
        d == '%' ? print(io, '%') : print(io, '%', d)
    end
    take_string!(io)
end

# a record's value for a format's field (nothing: no such field; the placeholder is left as it is)
function record_attr(f::LoggingFormatter, r::LogRecord, k::AbstractString)
    k == "asctime" && return f.datefmt === nothing ? Dates.format(r.time, "yyyy-mm-dd HH:MM:SS") : log_strftime(f.datefmt, r.time)
    k == "levelname" && return level_name(r.level)
    k == "levelno" && return r.level
    k == "name" && return r.name
    k == "message" && return r.message
    k == "created" && return Dates.datetime2unix(r.time)
    k == "msecs" && return Dates.millisecond(r.time)
    k == "process" && return getpid()
    k == "thread" && return Threads.threadid()
    v = get(r.data, Symbol(k), nothing)
    v === nothing || return v
    # (ServerFormatter: the time, as Django's default_time_format, unless the record has one)
    k == "server_time" && f.server && return log_strftime(something(f.datefmt, "%d/%b/%Y %H:%M:%S"), r.time)
    nothing
end

# Python's format-spec alignment: "<8", ">8", "^8", "8" ('{' style), "-8" (left) or "8" (right, '%' style)
function spec_pad(s::AbstractString, spec::AbstractString; percent::Bool = false)
    m = match(r"^([<>^-])?0?(\d+)", spec)
    m === nothing && return s
    w = parse(Int, m[2])
    a = m[1] === nothing ? (percent ? ">" : "<") : m[1] == "-" ? "<" : m[1]
    a == "<" ? rpad(s, w) : a == ">" ? lpad(s, w) : (n = max(0, w - length(s)); " "^(n ÷ 2) * s * " "^(n - n ÷ 2))
end
log_repr(v) = v isa AbstractString ? "'" * replace(v, "\\" => "\\\\", "'" => "\\'") * "'" : repr(v)

"The ServerFormatter's role for a status code (Django's)."
server_status_role(st::Integer) = 200 <= st < 300 ? "HTTP_SUCCESS" : 100 <= st < 200 ? "HTTP_INFO" : st == 304 ? "HTTP_NOT_MODIFIED" :
    300 <= st < 400 ? "HTTP_REDIRECT" : st == 404 ? "HTTP_NOT_FOUND" : 400 <= st < 500 ? "HTTP_BAD_REQUEST" : "HTTP_SERVER_ERROR"

"""
    format_record(formatter, record; io = nothing) -> String

A record as `formatter` (a `LoggingFormatter`, or a '{'-style format string) writes it; `io` is the stream it's
for, which decides the server formatter's colors.
"""
function format_record(f::LoggingFormatter, r::LogRecord; io = nothing)
    f.callback === nothing || return string(f.callback(r))
    msg = r.message
    if f.server
        st = get(r.data, :status_code, nothing)
        if st isa Integer && st != 0
            style = something(f.colors, color_style(; io = something(io, stderr)))
            msg = style.roles[server_status_role(st)](msg)
        end
    end
    val(k) = k == "message" ? msg : record_attr(f, r, k)
    if f.style == '%'
        return replace(f.fmt, r"%%|%\((\w+)\)([-#0 +]*\d*(?:\.\d+)?)([sdrfi])" => function (t)
            t == "%%" && return "%"
            m = match(r"^%\((\w+)\)([-#0 +]*\d*(?:\.\d+)?)([sdrfi])$", t)
            v = val(m[1])
            v === nothing && return t
            spec_pad(m[3] == "r" ? log_repr(v) : string(v), m[2]; percent = true)
        end)
    elseif f.style == '\$'
        return replace(f.fmt, r"\$\{(\w+)\}|\$(\w+)" => function (t)
            m = match(r"^\$(?:\{(\w+)\}|(\w+))$", t)
            v = val(something(m[1], m[2]))
            v === nothing ? t : string(v)
        end)
    end
    replace(f.fmt, r"\{(\w+)(?:!([rsa]))?(?::([^{}]*))?\}" => function (t)
        m = match(r"^\{(\w+)(?:!([rsa]))?(?::([^{}]*))?\}$", t)
        v = val(m[1])
        v === nothing && return t
        str = m[2] == "r" ? log_repr(v) : string(v)
        m[3] === nothing ? str : spec_pad(str, m[3])
    end)
end
format_record(fmt::AbstractString, r::LogRecord; io = nothing) = format_record(LoggingFormatter(fmt), r; io = io)
exception_text(r::LogRecord) = r.exception === nothing ? "" :
    (r.exception isa Tuple ? sprint(showerror, r.exception[1], r.exception[2]) : sprint(showerror, r.exception))

"Records of WARNING and up (or the configured level) to Julia's current logger."
struct JuliaHandler <: LogHandler end
function emit(::JuliaHandler, r::LogRecord, fmt)
    lvl = r.level >= 40 ? Base.CoreLogging.Error : r.level >= 30 ? Base.CoreLogging.Warn :
          r.level >= 20 ? Base.CoreLogging.Info : Base.CoreLogging.Debug
    data = Dict(k => v for (k, v) in r.data if k !== :request)
    if r.exception === nothing
        isempty(data) ? (Base.CoreLogging.@logmsg lvl r.message _group = Symbol(r.name)) : (Base.CoreLogging.@logmsg lvl r.message _group = Symbol(r.name) data)
    else
        Base.CoreLogging.@logmsg lvl r.message _group = Symbol(r.name) exception = r.exception
    end
end

"Writes formatted records to a stream (`nothing`: stderr, as it is when the record is written)."
struct StreamHandler <: LogHandler
    io::Union{Nothing,IO}
end
function emit(h::StreamHandler, r::LogRecord, fmt)
    io = something(h.io, stderr)
    println(io, format_record(fmt, r; io = io))
    r.exception === nothing || println(io, exception_text(r))
    flush(io)
end

"Appends formatted records to a file."
struct FileHandler <: LogHandler
    filename::String
    lock::ReentrantLock
end
FileHandler(f) = FileHandler(string(f), ReentrantLock())
function emit(h::FileHandler, r::LogRecord, fmt)
    lock(h.lock) do
        open(h.filename, "a") do io
            println(io, format_record(fmt, r))
            r.exception === nothing || println(io, exception_text(r))
        end
    end
end

"""
Appends formatted records to a file, starting a new one when it would grow past `max_bytes`: the old file
becomes `filename.1` (and `.1` `.2`, ... up to `backup_count`, the oldest dropped), as Python's
RotatingFileHandler (LOGGING: `"class" => "rotating_file"`, `"maxBytes"`, `"backupCount"`). With either 0,
it never rotates.
"""
struct RotatingFileHandler <: LogHandler
    filename::String
    max_bytes::Int
    backup_count::Int
    lock::ReentrantLock
end
RotatingFileHandler(f; max_bytes::Integer = 0, backup_count::Integer = 0) = RotatingFileHandler(string(f), Int(max_bytes), Int(backup_count), ReentrantLock())
function emit(h::RotatingFileHandler, r::LogRecord, fmt)
    line = format_record(fmt, r) * "\n" * (r.exception === nothing ? "" : exception_text(r) * "\n")
    lock(h.lock) do
        if h.max_bytes > 0 && h.backup_count > 0 && isfile(h.filename) && filesize(h.filename) > 0 &&
           filesize(h.filename) + sizeof(line) >= h.max_bytes
            for i in h.backup_count-1:-1:1
                src = "$(h.filename).$i"
                isfile(src) && mv(src, "$(h.filename).$(i + 1)"; force = true)
            end
            mv(h.filename, "$(h.filename).1"; force = true)
        end
        open(io -> write(io, line), h.filename, "a")
    end
    nothing
end

"Drops every record (Python's NullHandler; LOGGING: `\"class\" => \"null\"`)."
struct NullHandler <: LogHandler end
emit(::NullHandler, r::LogRecord, fmt) = nothing

"""
Emails records to ADMINS, as Django's AdminEmailHandler: the subject is the level, whether the request came from
an INTERNAL_IPS address, and the message (newlines escaped, at most 989 characters); the body adds the request
and the traceback. `"include_html" => true` attaches the debug page as HTML; with MAILERS, `"using" => "alias"`
sends through that mailer (default: "default"; nothing is sent, and no error raised, when it isn't configured).
"""
struct MailAdminsHandler <: LogHandler
    include_html::Bool
    using_::Union{Nothing,String}
    reporter_class::Any               # nothing: DEFAULT_EXCEPTION_REPORTER (Django's reporter_class)
end
MailAdminsHandler(include_html::Bool = false) = MailAdminsHandler(include_html, nothing, nothing)
MailAdminsHandler(include_html::Bool, using_) = MailAdminsHandler(include_html, using_, nothing)
"A log subject on one line, as Django's format_subject."
format_log_subject(s) = (t = replace(string(s), "\n" => "\\n", "\r" => "\\r"); length(t) > 989 ? first(t, 989) : t)
function emit(h::MailAdminsHandler, r::LogRecord, fmt)
    req = get(r.data, :request, nothing)
    subject = req isa Request ?
        "$(level_name(r.level)) ($(get(req.meta, :remote_addr, "") in string.(something(get(settings, :INTERNAL_IPS, String[]), String[])) ? "internal" : "EXTERNAL") IP): $(r.message)" :
        "$(level_name(r.level)): $(r.message)"
    body = (req isa Request ? "$(req.method) $(full_path(req))\n\n" : "") * r.message
    html = nothing
    if r.exception isa Tuple && req isa Request         # a view's exception: the exception reporter's report, as text
        cls = h.reporter_class === nothing ? get_exception_reporter_class(nothing) : as_reporter_class(h.reporter_class)
        reporter = cls(req, r.exception[1], r.exception[2]; is_email = true)
        body *= "\n\n" * string(get_traceback_text(reporter))
        h.include_html && (html = string(get_traceback_html(reporter)))
    elseif r.exception !== nothing
        body *= "\n\n" * exception_text(r)
    end
    if mailers_settings() === nothing
        mail_admins(format_log_subject(subject), body; html_message = html, fail_silently = true)
    else
        try
            mail_admins(format_log_subject(subject), body; html_message = html, mailer = something(h.using_, "default"))
        catch e
            e isa MailerDoesNotExist || rethrow()
        end
    end
end

"Keeps the records it gets (`handler.records`); useful in tests."
struct MemoryHandler <: LogHandler
    records::Vector{LogRecord}
end
MemoryHandler() = MemoryHandler(LogRecord[])
emit(h::MemoryHandler, r::LogRecord, fmt) = push!(h.records, r)

struct LoggerConf
    handlers::Vector{String}
    level::Union{Nothing,Int}
    propagate::Bool
end

struct LoggingConfig
    handlers::Dict{String,HandlerConf}
    loggers::Dict{String,LoggerConf}
    root::LoggerConf
    levels::Dict{String,Int}          # effective level per logger name, filled in on first use
    lock::ReentrantLock
    filters::Dict{String,Any}         # LOGGING's "filters": name => a function of the record (Django's CallbackFilter)
end
LoggingConfig(handlers, loggers, root, filters = Dict{String,Any}()) = LoggingConfig(handlers, loggers, root, Dict{String,Int}(), ReentrantLock(), filters)

default_logging() = Dict(
    "formatters" => Dict("juango.server" => Dict("()" => "server", "format" => "[{server_time}] {message}", "style" => "{")),
    "handlers" => Dict("julia" => Dict("class" => "julia", "level" => "ERROR"),
                       "juango.server" => Dict("class" => "console", "level" => "INFO", "formatter" => "juango.server"),
                       "mail_admins" => Dict("class" => "mail_admins", "level" => "ERROR", "filters" => ["require_debug_false"])),
    "loggers" => Dict("juango.request" => Dict("handlers" => ["mail_admins"], "level" => "WARNING", "propagate" => true),
                      "juango.server" => Dict("handlers" => ["juango.server"], "level" => "INFO", "propagate" => false)),
    "root" => Dict("handlers" => ["julia"], "level" => "WARNING"))

# Python's and Django's class paths, for LOGGING copied from a Django project
const LOG_HANDLER_CLASSES = Dict("logging.StreamHandler" => "console", "logging.FileHandler" => "file",
    "logging.handlers.RotatingFileHandler" => "rotating_file", "logging.NullHandler" => "null",
    "django.utils.log.AdminEmailHandler" => "mail_admins")
log_stream(s) = s == "ext://sys.stdout" ? stdout : s == "ext://sys.stderr" ? stderr : s
log_get(d, k, default) = haskey(d, k) ? d[k] : haskey(d, Symbol(k)) ? d[Symbol(k)] : default

function make_handler(d)
    d isa AbstractDict || return d                       # a handler value
    c = get(d, "class", "console")
    c isa AbstractString || return c
    c = get(LOG_HANDLER_CLASSES, c, c)
    c == "julia" ? JuliaHandler() : c == "console" ? StreamHandler(log_stream(get(d, "stream", nothing))) :
    c == "file" ? FileHandler(d["filename"]) :
    c == "rotating_file" ? RotatingFileHandler(d["filename"]; max_bytes = get(d, "maxBytes", get(d, "max_bytes", 0)),
                                               backup_count = get(d, "backupCount", get(d, "backup_count", 0))) :
    c == "null" ? NullHandler() : c == "mail_admins" ? MailAdminsHandler(get(d, "include_html", false) === true, (u = get(d, "using", nothing); u === nothing ? nothing : string(u)),
                                                                  get(d, "reporter_class", nothing)) :
    c == "memory" ? MemoryHandler() : throw(ImproperlyConfigured("LOGGING: unknown handler class '$c'"))
end

"""
A formatter from LOGGING's "formatters": `"format"`, `"style"` ('{' by default), `"datefmt"`; `"()"` =>
"server" (or Django's "django.utils.log.ServerFormatter") for the access log's, or a function of the record.
"""
function make_formatter(d)
    d isa LoggingFormatter && return d
    d isa AbstractString && return LoggingFormatter(d)
    d isa Function && return LoggingFormatter(; callback = d)
    d isa AbstractDict || throw(ImproperlyConfigured("LOGGING: a formatter is a Dict (\"format\", \"style\", \"datefmt\", \"()\"), not $(repr(d))"))
    factory = log_get(d, "()", nothing)
    server = factory in ("server", "django.utils.log.ServerFormatter")
    factory === nothing || server || factory isa Function ||
        throw(ImproperlyConfigured("LOGGING: unknown formatter factory $(repr(factory)) (\"server\", or a function of the record)"))
    style = string(log_get(d, "style", "{"))
    style in ("{", "%", "\$") || throw(ImproperlyConfigured("LOGGING: a formatter's style must be '{', '%' or '\$', not $(repr(style))"))
    LoggingFormatter(string(log_get(d, "format", server ? "{message}" : DEFAULT_LOG_FORMAT)); style = style,
                     datefmt = log_get(d, "datefmt", nothing), server = server, callback = factory isa Function ? factory : nothing)
end

"""
LOGGING with `"disable_existing_loggers" => false`: the default configuration's loggers the setting doesn't name
(juango.server's access log, juango.request's mail to ADMINS) and the root, when it has none, are kept, as Django
applies its DEFAULT_LOGGING before LOGGING. Without it (true, dictConfig's default), LOGGING is the whole configuration.
"""
function merge_default_logging(conf)
    get(conf, "disable_existing_loggers", true) === false || return conf
    def = default_logging()
    out = Dict{String,Any}(string(k) => v for (k, v) in pairs(conf))
    handlers = Dict{String,Any}(string(k) => v for (k, v) in pairs(get(conf, "handlers", Dict())))
    formatters = Dict{String,Any}(string(k) => v for (k, v) in pairs(get(conf, "formatters", Dict())))
    loggers = Dict{String,Any}(string(k) => v for (k, v) in pairs(get(conf, "loggers", Dict())))
    # (a default handler keeps its own definition: renamed when LOGGING has one of that name)
    hname(n) = haskey(get(conf, "handlers", Dict()), n) ? "juango.default." * n : n
    fname(n) = haskey(get(conf, "formatters", Dict()), n) ? "juango.default." * n : n
    use(lg) = for h in get(lg, "handlers", String[])
        hd = copy(def["handlers"][h])
        haskey(hd, "formatter") && (formatters[fname(hd["formatter"])] = def["formatters"][hd["formatter"]]; hd["formatter"] = fname(hd["formatter"]))
        handlers[hname(h)] = hd
    end
    for (n, lg) in def["loggers"]
        haskey(loggers, n) && continue
        use(lg)
        loggers[n] = merge(lg, Dict("handlers" => [hname(h) for h in lg["handlers"]]))
    end
    if !haskey(conf, "root")
        use(def["root"])
        out["root"] = merge(def["root"], Dict("handlers" => [hname(h) for h in def["root"]["handlers"]]))
    end
    out["handlers"], out["formatters"], out["loggers"] = handlers, formatters, loggers
    out
end

function parse_logging(conf)
    conf = merge_default_logging(conf)
    fmts = Dict{String,LoggingFormatter}(string(n) => make_formatter(d) for (n, d) in pairs(get(conf, "formatters", Dict())))
    hs = Dict{String,HandlerConf}()
    for (n, d) in pairs(get(conf, "handlers", Dict()))
        dd = d isa AbstractDict ? d : Dict("class" => d)
        fmt = if haskey(dd, "formatter")
            f = get(fmts, string(dd["formatter"]), nothing)
            f === nothing && throw(ImproperlyConfigured("LOGGING: handler '$n' names no formatter: '$(dd["formatter"])'"))
            f
        else
            LoggingFormatter(string(get(dd, "format", DEFAULT_LOG_FORMAT)))
        end
        hs[string(n)] = HandlerConf(make_handler(dd), log_level(get(dd, "level", 0)),
                                    String[string(f) for f in get(dd, "filters", String[])], fmt)
    end
    lc(d) = LoggerConf(String[string(h) for h in get(d, "handlers", String[])],
                       haskey(d, "level") ? log_level(d["level"]) : nothing, get(d, "propagate", true))
    for d in vcat([get(conf, "root", Dict())], collect(values(get(conf, "loggers", Dict()))))
        for h in get(d, "handlers", String[])
            haskey(hs, string(h)) || throw(ImproperlyConfigured("LOGGING: no handler named '$h'"))
        end
    end
    # filters: a function of the record (true: keep it), or Dict("callback" => f) as Django's CallbackFilter config
    fs = Dict{String,Any}()
    for (n, f) in pairs(get(conf, "filters", Dict()))
        fs[string(n)] = f isa AbstractDict ? get(f, "callback", get(f, :callback, nothing)) : f
        fs[string(n)] isa Function || fs[string(n)] === nothing ||
            throw(ImproperlyConfigured("LOGGING: filter '$n' must be a function of the record, or Dict(\"callback\" => f)"))
    end
    LoggingConfig(hs, Dict(string(n) => lc(d) for (n, d) in pairs(get(conf, "loggers", Dict()))),
                  lc(merge(Dict("level" => "WARNING"), get(conf, "root", Dict()))), fs)
end

const LOGGING_CONFIG = Ref{Union{Nothing,LoggingConfig}}(nothing)
const LOGGING_LOCK = ReentrantLock()
push!(SETTINGS_CHANGED_HOOKS, () -> lock(() -> (LOGGING_CONFIG[] = nothing), LOGGING_LOCK))
function logging_config()
    c = LOGGING_CONFIG[]
    c === nothing || return c
    lock(LOGGING_LOCK) do
        LOGGING_CONFIG[] === nothing && (LOGGING_CONFIG[] = parse_logging(something(get(settings, :LOGGING, nothing), default_logging())))
        LOGGING_CONFIG[]
    end
end

"The logger chain of a name: \"a.b.c\", \"a.b\", \"a\" (only configured ones), then the root."
function logger_chain(cfg::LoggingConfig, name::AbstractString)
    out = LoggerConf[]
    parts = split(name, '.')
    for i in length(parts):-1:1
        c = get(cfg.loggers, join(parts[1:i], '.'), nothing)
        c === nothing || push!(out, c)
    end
    push!(out, cfg.root)
    out
end

"The level a logger lets through: its own, or its nearest configured ancestor's (memoized: checked for every SQL statement)."
function effective_level(cfg::LoggingConfig, name::AbstractString)
    lock(cfg.lock) do
        get!(cfg.levels, name) do
            for c in logger_chain(cfg, name)
                c.level === nothing || return c.level
            end
            30
        end
    end
end

"Whether a record of `level` from logger `name` would be handled (to skip building costly messages)."
log_enabled(name::AbstractString, level) = log_level(level) >= effective_level(logging_config(), name)

passes(h::HandlerConf, r::LogRecord, filters = Dict{String,Any}()) =
    r.level >= h.level && all(h.filters) do f
        f == "require_debug_false" ? !settings.DEBUG : f == "require_debug_true" ? settings.DEBUG :
        (cb = get(filters, f, nothing); cb === nothing || cb(r) == true)
    end

"""
    log!(name, level, message; exception = nothing, data...)

Log a record from logger `name` (`:debug`, `:info`, `:warning`, `:error`, `:critical`, or a
number) to the handlers LOGGING gives it and its ancestors (until one has `propagate = false`).
"""
function log!(name::AbstractString, level, message; exception = nothing, kw...)
    cfg = logging_config()
    lvl = log_level(level)
    lvl >= effective_level(cfg, name) || return nothing
    r = LogRecord(string(name), lvl, string(message), now(), Dict{Symbol,Any}(kw), exception)
    for c in logger_chain(cfg, name)
        for hn in c.handlers
            h = cfg.handlers[hn]
            passes(h, r, cfg.filters) || continue
            try
                emit(h.handler, r, h.format)
            catch e
                @error "Logging handler '$hn' failed" exception = e
            end
        end
        c.propagate || break
    end
    nothing
end

# --- log_response (Django's django.utils.log.log_response) -------------------------------------------------

"""
A string as Python's unicode_escape writes it (Django escapes what it logs from a request): control characters
as `\\n`, `\\x1b`, ..., a backslash doubled, non-ASCII as `\\xe9`, `\\u0301`, `\\U0001f642`, so a log line
stays one line and a path can't forge one.
"""
function escape_log(s::AbstractString)
    io = IOBuffer()
    for c in s
        if !isvalid(c)              # (bytes that aren't UTF-8, from a percent-encoded path: each as \\xNN)
            foreach(b -> print(io, "\\x", string(b; base = 16, pad = 2)), codeunits(string(c)))
            continue
        end
        u = UInt32(c)
        if c == '\\'
            print(io, "\\\\")
        elseif c == '\n'
            print(io, "\\n")
        elseif c == '\r'
            print(io, "\\r")
        elseif c == '\t'
            print(io, "\\t")
        elseif u < 0x20 || 0x7f <= u <= 0xff
            print(io, "\\x", string(u; base = 16, pad = 2))
        elseif u > 0xff
            print(io, u <= 0xffff ? "\\u" * string(u; base = 16, pad = 4) : "\\U" * string(u; base = 16, pad = 8))
        else
            print(io, c)
        end
    end
    take_string!(io)
end
escape_log(x) = string(x)

"Responses already logged (an exception's response is logged where it's made, with the exception)."
const LOGGED_RESPONSES = WeakKeyDict{Any,Bool}()
const LOGGED_RESPONSES_LOCK = ReentrantLock()
mark_logged!(r) = (r === nothing || lock(() -> (LOGGED_RESPONSES[r] = true), LOGGED_RESPONSES_LOCK); r)
was_logged(r) = lock(() -> haskey(LOGGED_RESPONSES, r), LOGGED_RESPONSES_LOCK)

"""
    log_response(message, args...; response, request = nothing, logger = "juango.request", level = nothing, exception = nothing)

Log a response once, as Django's: 5xx as errors, 4xx as warnings, others as info (unless `level`), with its
`status_code` and the request; `%s`/`%d` in `message` take `args`, strings escaped (`escape_log`).
"""
function log_response(message, args...; response, request = nothing, logger = "juango.request", level = nothing, exception = nothing)
    response === nothing && throw(ArgumentError("log_response needs a response"))
    was_logged(response) && return nothing
    st = response.status
    lvl = level !== nothing ? level : st >= 500 ? :error : st >= 400 ? :warning : :info
    it = Iterators.Stateful(args)
    msg = replace(string(message), r"%[sd]" => _ -> (isempty(it) ? "" : escape_log(popfirst!(it))))
    log!(logger, lvl, msg; exception = exception, request = request, status_code = st)
    mark_logged!(response)
    nothing
end

"HTTP reason phrases (Python's http.HTTPStatus, as Django's response.reason_phrase)."
const REASON_PHRASES = Dict(100 => "Continue", 101 => "Switching Protocols", 200 => "OK", 201 => "Created", 202 => "Accepted",
    204 => "No Content", 206 => "Partial Content", 301 => "Moved Permanently", 302 => "Found", 303 => "See Other",
    304 => "Not Modified", 307 => "Temporary Redirect", 308 => "Permanent Redirect", 400 => "Bad Request", 401 => "Unauthorized",
    402 => "Payment Required", 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed", 406 => "Not Acceptable",
    408 => "Request Timeout", 409 => "Conflict", 410 => "Gone", 411 => "Length Required", 412 => "Precondition Failed",
    413 => "Request Entity Too Large", 414 => "Request-URI Too Long", 415 => "Unsupported Media Type",
    416 => "Requested Range Not Satisfiable", 417 => "Expectation Failed", 418 => "I'm a Teapot", 421 => "Misdirected Request",
    422 => "Unprocessable Entity", 423 => "Locked", 424 => "Failed Dependency", 425 => "Too Early", 426 => "Upgrade Required",
    428 => "Precondition Required", 429 => "Too Many Requests", 431 => "Request Header Fields Too Large",
    451 => "Unavailable For Legal Reasons", 500 => "Internal Server Error", 501 => "Not Implemented", 502 => "Bad Gateway",
    503 => "Service Unavailable", 504 => "Gateway Timeout", 505 => "HTTP Version Not Supported", 506 => "Variant Also Negotiates",
    507 => "Insufficient Storage", 508 => "Loop Detected", 510 => "Not Extended", 511 => "Network Authentication Required")
"A status code's reason phrase (\"Unknown Status Code\" for one HTTP doesn't name, as Django's)."
reason_phrase(status::Integer) = get(REASON_PHRASES, Int(status), "Unknown Status Code")
