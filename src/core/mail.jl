# Email ------------------------------------------------------------------------------------------------
#
#     send_mail("Welcome", "Hi Ann!", "site@example.com", ["ann@example.com"]; html_message = "<p>Hi Ann!</p>")
#     msg = EmailMessage("Report", "See attached."; to = ["boss@example.com"], cc = [...], reply_to = [...])
#     attach!(msg, "report.csv", csv_text, "text/csv")
#     send!(msg)
#
# EMAIL_BACKEND picks the backend: :smtp (default), :console, :file (EMAIL_FILE_PATH), :locmem
# (messages collect in `Juango.outbox`; the test Client switches to it) or :dummy.

"""
    EmailMessage(subject, body; from_email=settings.DEFAULT_FROM_EMAIL, to=[], cc=[], bcc=[],
                 reply_to=[], headers=Dict(), attachments=[], alternatives=[])

An email. `attachments` are `(filename, content, mimetype)` tuples and `alternatives`
`(content, mimetype)` pairs, e.g. an HTML version. BCC recipients get the message but
aren't listed in its headers.
"""
mutable struct EmailMessage
    subject::String
    body::String
    from_email::String
    to::Vector{String}
    cc::Vector{String}
    bcc::Vector{String}
    reply_to::Vector{String}
    headers::Dict{String,String}
    attachments::Vector{Any}          # (filename, content, mimetype) tuples and `MIMEPart`s
    alternatives::Vector{Tuple{String,String}}
    sent_using::Union{Nothing,String} # the MAILERS alias a :locmem mailer kept it under (Django's sent_using)
end
EmailMessage(subject, body; from_email = nothing, to = String[], cc = String[], bcc = String[], reply_to = String[],
             headers = Dict{String,String}(), attachments = [], alternatives = []) =
    EmailMessage(string(something(subject, "")), string(something(body, "")), string(something(from_email, settings.DEFAULT_FROM_EMAIL)),
                 addrlist("to", to), addrlist("cc", cc), addrlist("bcc", bcc), addrlist("reply_to", reply_to),
                 Dict{String,String}(string(k) => string(v) for (k, v) in headers),
                 Any[a isa MIMEPart ? a : (string(a[1]), bytesof(a[2]), string(length(a) >= 3 && a[3] !== nothing ? a[3] : guess_mimetype(a[1])))
                     for a in attachments],
                 [(string(a[1]), string(a[2])) for a in alternatives], nothing)
# (a string where a list belongs would be split into characters: refused, as Django's TypeError)
addrlist(name, x) = x isa AbstractString ? throw(ArgumentError("\"$name\" argument must be a list or tuple")) : String[string(a) for a in x]
"An `EmailMessage` meant to carry alternatives (`attach_alternative!(msg, html, \"text/html\")`)."
const EmailMultiAlternatives = EmailMessage
bytesof(x::AbstractString) = Vector{UInt8}(codeunits(x))
bytesof(x::AbstractVector{UInt8}) = Vector{UInt8}(x)
bytesof(x::UploadedFile) = read(x)

"""
    MIMEPart(content, mimetype = "application/octet-stream"; disposition = nothing, filename = nothing, cid = nothing, headers = [])

A MIME part to attach as it is (Django's `attach(MIMEPart)`), for attachments needing more
than a file name: an inline image with a Content-ID, which the HTML refers to as `cid:...`
(the Content-ID without its angle brackets):

    cid = make_msgid()
    attach!(msg, MIMEPart(png_bytes, "image/png"; disposition = "inline", cid = cid))
    attach_alternative!(msg, "<img src=\"cid:\$(cid[2:end-1])\">", "text/html")

`headers` are more header fields for the part, as name => value pairs.
"""
struct MIMEPart
    content::Vector{UInt8}
    mimetype::String
    disposition::Union{Nothing,String}
    filename::Union{Nothing,String}
    cid::Union{Nothing,String}
    headers::Vector{Pair{String,String}}
end
MIMEPart(content, mimetype::AbstractString = "application/octet-stream"; disposition = nothing, filename = nothing, cid = nothing,
         headers = Pair{String,String}[]) =
    MIMEPart(bytesof(content), string(mimetype), disposition === nothing ? nothing : string(disposition),
             filename === nothing ? nothing : string(filename), cid === nothing ? nothing : string(cid),
             Pair{String,String}[string(k) => string(v) for (k, v) in headers])

"""
    make_msgid(idstring = nothing; domain = gethostname()) -> "<...@domain>"

A unique Message-ID / Content-ID, angle brackets included (Python's `email.utils.make_msgid`).
"""
make_msgid(idstring = nothing; domain = gethostname()) =
    string("<", Dates.format(now(Dates.UTC), "yyyymmddHHMMSS"), ".", random_string(16), idstring === nothing ? "" : "." * string(idstring),
           "@", domain, ">")

"Attach a file: `attach!(msg, \"report.pdf\", bytes, \"application/pdf\")` (no MIME type: guessed from the file name), or a `MIMEPart`."
attach!(m::EmailMessage, filename, content, mimetype = nothing) =
    (push!(m.attachments, (string(filename), bytesof(content), string(something(mimetype, guess_mimetype(filename))))); m)
attach!(m::EmailMessage, part::MIMEPart) = (push!(m.attachments, part); m)
attach!(m::EmailMessage, part::MIMEPart, content, mimetype = nothing) =
    throw(ArgumentError("content and mimetype must not be given when a MIMEPart instance is provided."))
"""
    attach_file(msg, path; mimetype = nothing)

Attach a file from disk under its own name, with a MIME type guessed from the extension.
"""
attach_file(m::EmailMessage, path::AbstractString; mimetype = nothing) =
    attach!(m, basename(path), read(path), something(mimetype, guess_mimetype(path)))
"A MIME type for a file name (application/octet-stream when unknown)."
guess_mimetype(path) = (t = get(MIME_TYPES, lowercase(splitext(path)[2]), "application/octet-stream"); first(split(t, ';')))

"Add an alternative rendering, usually HTML."
attach_alternative!(m::EmailMessage, content, mimetype = "text/html") = (push!(m.alternatives, (string(content), string(mimetype))); m)
"Everyone the message is delivered to (to, cc and bcc; empty addresses left out)."
recipients(m::EmailMessage) = unique(filter(!isempty, vcat(m.to, m.cc, m.bcc)))

# --- MIME ----------------------------------------------------------------------------------------------

"RFC 2047 encoding for header text that isn't plain ASCII."
encode_header(s) = all(c -> isascii(c) && c != '\n' && c != '\r', s) ? s : "=?utf-8?b?" * base64encode(s) * "?="
nonl(s) = replace(s, r"[\r\n]+" => " ")

# a header value with a newline in it (header injection): BadHeaderError (http.jl), as Django's mail
check_header(k, v) = (occursin('\n', v) || occursin('\r', v)) ?
    throw(BadHeaderError("Header values can't contain newlines (got $(repr(v)) for header $(repr(k)))")) : v

"""
An address for a header (Django's `sanitize_address`): a display name that isn't plain ASCII is
RFC 2047 encoded, and one with specials (`,` `"` ...) is quoted; the address itself is kept.
"""
function format_address(a::AbstractString)
    m = match(r"^\s*(.*?)\s*<([^<>]*)>\s*$"s, a)
    m === nothing && return String(strip(a))
    name, addr = strip(m[1]), m[2]
    length(name) >= 2 && startswith(name, '"') && endswith(name, '"') && (name = replace(name[2:end-1], "\\\"" => "\"", "\\\\" => "\\"))
    isempty(name) && return String(addr)
    shown = !all(isascii, name) ? encode_header(name) :
            occursin(r"[()<>\[\]:;@\\,.\"]", name) ? "\"" * replace(name, "\\" => "\\\\", "\"" => "\\\"") * "\"" : name
    string(shown, " <", addr, ">")
end
wrap76(s) = join([s[i:min(end, i + 75)] for i in 1:76:length(s)], "\r\n")
b64part(data) = wrap76(base64encode(data))

function text_part(io, content, mimetype)
    print(io, "Content-Type: $mimetype; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n", b64part(content), "\r\n")
end

"A `MIMEPart` as it is sent: its Content-Type, Content-Disposition, Content-ID and other headers, then the content."
function mime_part(io, p::MIMEPart)
    hdr(k, v) = print(io, k, ": ", check_header(k, v), "\r\n")
    hdr("Content-Type", startswith(p.mimetype, "text/") && !occursin("charset", p.mimetype) ? p.mimetype * "; charset=utf-8" : p.mimetype)
    hdr("Content-Transfer-Encoding", "base64")
    if p.disposition !== nothing
        hdr("Content-Disposition", p.filename === nothing ? p.disposition :
            string(p.disposition, "; filename=\"", replace(nonl(encode_header(p.filename)), "\"" => ""), "\""))
    end
    p.cid === nothing || hdr("Content-ID", p.cid)
    foreach(h -> hdr(h.first, h.second), p.headers)
    print(io, "\r\n", b64part(p.content), "\r\n")
end

"The Date header: now, in UTC, or in local time with EMAIL_USE_LOCALTIME (Python's `formatdate`)."
function email_date()
    get(settings, :EMAIL_USE_LOCALTIME, false) === true || return Dates.format(now(Dates.UTC), "e, dd u yyyy HH:MM:SS") * " +0000"
    t = now()
    off = round(Int, Dates.value(t - now(Dates.UTC)) / 60_000)       # minutes east of UTC
    string(Dates.format(t, "e, dd u yyyy HH:MM:SS"), " ", off < 0 ? "-" : "+", lpad(abs(off) ÷ 60, 2, '0'), lpad(abs(off) % 60, 2, '0'))
end

"The message in RFC 5322 / MIME form, as sent."
function message_string(m::EmailMessage; message_id = nothing)
    io = IOBuffer()
    hdr(k, v) = print(io, k, ": ", check_header(k, v), "\r\n")
    foreach(a -> check_header("address", a), vcat([m.from_email], m.to, m.cc, m.bcc, m.reply_to))
    # headers given in `headers` take the place of the standard ones (From, To, Cc, Reply-To, Subject,
    # Date, Message-ID; any case), as Django's extra headers; the recipients stay to + cc + bcc
    ex = Dict(lowercase(k) => k for k in keys(m.headers))
    std(k, v) = haskey(ex, lowercase(k)) ? hdr(k, m.headers[ex[lowercase(k)]]) : hdr(k, v)
    addrs(k, list) = (haskey(ex, lowercase(k)) || !isempty(list)) && std(k, join(format_address.(list), ", "))
    std("From", format_address(m.from_email))
    addrs("To", m.to)
    addrs("Cc", m.cc)
    addrs("Reply-To", m.reply_to)
    std("Subject", encode_header(check_header("Subject", m.subject)))
    std("Date", email_date())
    domain = (i = findlast('@', m.from_email); i === nothing ? "localhost" : strip(m.from_email[i+1:end], '>'))
    std("Message-ID", something(message_id, "<" * random_string(24) * "@" * domain * ">"))
    hdr("MIME-Version", "1.0")
    for (k, v) in m.headers
        lowercase(k) in ("from", "to", "cc", "reply-to", "subject", "date", "message-id", "mime-version") || hdr(k, v)
    end
    body = IOBuffer()
    if isempty(m.alternatives)
        text_part(body, m.body, "text/plain")
    else
        b = "alt-" * random_string(20)
        print(body, "Content-Type: multipart/alternative; boundary=\"$b\"\r\n\r\n")
        print(body, "--$b\r\n"); text_part(body, m.body, "text/plain")
        for (c, t) in m.alternatives
            print(body, "--$b\r\n"); text_part(body, c, t)
        end
        print(body, "--$b--\r\n")
    end
    if isempty(m.attachments)
        write(io, take!(body))
    else
        b = "mixed-" * random_string(20)
        print(io, "Content-Type: multipart/mixed; boundary=\"$b\"\r\n\r\n--$b\r\n")
        write(io, take!(body))
        for a in m.attachments
            if a isa MIMEPart
                print(io, "--$b\r\n")
                mime_part(io, a)
                continue
            end
            name, data, t = a
            print(io, "--$b\r\nContent-Type: $t\r\nContent-Transfer-Encoding: base64\r\n",
                  "Content-Disposition: attachment; filename=\"", replace(nonl(encode_header(name)), "\"" => ""), "\"\r\n\r\n",
                  b64part(data), "\r\n")
        end
        print(io, "--$b--\r\n")
    end
    take_string!(io)
end

# --- backends --------------------------------------------------------------------------------------------

"Messages sent with the `:locmem` backend (the test Client's)."
const outbox = EmailMessage[]

"The options each built-in backend takes in MAILERS (anything else is an error, as Django's)."
const MAILER_OPTIONS = Dict(:smtp => (:host, :port, :username, :password, :use_tls, :use_ssl, :timeout, :ssl_certfile, :ssl_keyfile),
                            :console => (:stream,), :file => (:file_path,), :locmem => (), :dummy => ())

"A backend name: a Symbol, or a string (Django's dotted path `\"django.core.mail.backends.smtp.EmailBackend\"` too)."
function mail_backend_name(b)
    b isa Symbol && return b
    s = string(b)
    m = match(r"^django\.core\.mail\.backends\.(\w+)(\.EmailBackend)?$", s)
    m === nothing || return m[1] == "filebased" ? :file : Symbol(m[1])
    Symbol(s)
end

"""
    email_backend(backend = settings.EMAIL_BACKEND; alias = nothing, options = Dict())

The function that sends messages for a backend: `:smtp`, `:console`, `:file`, `:locmem`,
`:dummy`, or a function of your own (called with the messages, and `options` as keywords).
`alias` is the MAILERS entry it's for; without one, the backend reads the EMAIL_* settings.
"""
function email_backend(b = settings.EMAIL_BACKEND; alias = nothing, options = Dict{Symbol,Any}())
    if b isa Function
        isempty(options) && return b
        opts = (; (k => v for (k, v) in options)...)
        return msgs -> b(msgs; opts...)
    end
    b = mail_backend_name(b)
    if alias !== nothing
        known = get(MAILER_OPTIONS, b, nothing)
        known === nothing && throw(ImproperlyConfigured("MAILERS['$alias']: Could not find BACKEND '$b'."))
        bad = [k for k in keys(options) if !(k in known)]
        isempty(bad) || throw(ImproperlyConfigured("MAILERS['$alias']: Unknown options $(join(["'$k'" for k in sort(string.(bad))], ", "))."))
    end
    opt(k, default) = get(options, k, default)
    if b === :smtp
        alias === nothing && return smtp_send
        host = opt(:host, nothing)
        host === nothing && throw(ImproperlyConfigured("MAILERS['$alias']: OPTIONS must define 'host'."))
        use_tls, use_ssl = opt(:use_tls, false) === true, opt(:use_ssl, false) === true
        use_tls && use_ssl && throw(ImproperlyConfigured("MAILERS['$alias']: The 'use_ssl' and 'use_tls' OPTIONS are incompatible. " *
                                                         "Set at most one of them to True."))
        kw = (host = string(host), port = Int(opt(:port, use_ssl ? 465 : use_tls ? 587 : 25)),
              username = string(something(opt(:username, ""), "")), password = string(something(opt(:password, ""), "")),
              use_tls = use_tls, use_ssl = use_ssl, timeout = opt(:timeout, nothing),
              ssl_certfile = opt(:ssl_certfile, nothing), ssl_keyfile = opt(:ssl_keyfile, nothing))
        return msgs -> smtp_send(msgs; kw...)
    end
    if b === :console
        stream = opt(:stream, nothing)
        return function (msgs)
            io = something(stream, stdout)
            foreach(m -> (println(io, message_string(m)); println(io, "-"^79)), msgs)
            length(msgs)
        end
    end
    # locmem renders each message first, as Django's, so a bad header fails in tests as it would in production
    b === :locmem && return msgs -> (foreach(message_string, msgs); foreach(m -> (m.sent_using = alias), msgs); append!(outbox, msgs); length(msgs))
    b === :dummy && return msgs -> length(msgs)
    if b === :file
        file_path = opt(:file_path, nothing)
        alias === nothing || file_path !== nothing || throw(ImproperlyConfigured("MAILERS['$alias']: OPTIONS must define 'file_path'."))
        return function (msgs)
            dir = string(something(file_path, settings.EMAIL_FILE_PATH))
            isempty(dir) && throw(ImproperlyConfigured("EMAIL_BACKEND = :file needs EMAIL_FILE_PATH"))
            ispath(dir) && !isdir(dir) && throw(ImproperlyConfigured("Path for saving email messages exists, but is not a directory: $dir"))
            mkpath(dir)
            path = joinpath(dir, Dates.format(now(), "yyyymmdd-HHMMSS") * "-" * random_string(8) * ".log")
            open(path, "a") do io
                foreach(m -> (println(io, message_string(m)); println(io, "-"^79)), msgs)
            end
            length(msgs)
        end
    end
    throw(ImproperlyConfigured("unknown EMAIL_BACKEND $(repr(b))"))
end

"""
    conn = get_connection(backend = settings.EMAIL_BACKEND; fail_silently = false)

A mail connection, as Django's `get_connection`: a backend for some messages other than
EMAIL_BACKEND (`get_connection(:console)`), or one to send many messages through
(`send_messages(conn, msgs)`, or `send!(msg; connection = conn)`). With MAILERS set, it's the
"default" mailer's (`mailers["default"]`), and naming a backend is an error, as Django's.
"""
struct MailConnection
    backend::Any
    fail_silently::Bool
    alias::Union{Nothing,String}
end
MailConnection(backend, fail_silently::Bool) = MailConnection(backend, fail_silently, nothing)
function get_connection(backend = nothing; fail_silently::Bool = false)
    if mailers_settings() !== nothing
        backend === nothing || throw(ErrorException("get_connection(backend, ...) is not supported with MAILERS."))
        return mailer_connection("default"; fail_silently = fail_silently ? true : nothing)
    end
    MailConnection(email_backend(something(backend, settings.EMAIL_BACKEND)), fail_silently)
end

# --- MAILERS (Django 6.1's): several mail configurations, picked with `mailer = "alias"` -----------------

"Raised for a MAILERS alias that isn't configured (Django's MailerDoesNotExist)."
struct MailerDoesNotExist <: Exception
    alias::String
end
Base.showerror(io::IO, e::MailerDoesNotExist) = print(io, "The mailer '", e.alias, "' is not configured.")

"The MAILERS setting, or `nothing` when it isn't set (then the EMAIL_* settings make the default mailer)."
mailers_settings() = get(settings, :MAILERS, nothing)
mailer_key(d, k::AbstractString) = haskey(d, k) ? d[k] : haskey(d, Symbol(k)) ? d[Symbol(k)] : nothing

"""
    mailers["alias"]

The mail connections MAILERS configures, as Django's `django.core.mail.mailers`:

    configure!(MAILERS = Dict(
        "default" => Dict("BACKEND" => :smtp, "OPTIONS" => Dict("host" => "smtp.example.net", "use_tls" => true,
                                                                  "username" => "app", "password" => ENV["SMTP_PASSWORD"])),
        "notifications" => Dict("BACKEND" => :console)))
    send_mail("Hi", "...", nothing, ["ann@example.com"]; mailer = "notifications")

`"alias" in mailers`, `get(mailers, "alias", nothing)` and iterating over the aliases work too.
"""
struct MailersHandler end
const mailers = MailersHandler()
Base.getindex(::MailersHandler, alias) = mailer_connection(string(alias))
Base.in(alias::Union{AbstractString,Symbol}, ::MailersHandler) =
    (s = mailers_settings(); s === nothing ? string(alias) == "default" : mailer_key(s, string(alias)) !== nothing)
Base.get(::MailersHandler, alias, default) = try mailer_connection(string(alias)) catch e; e isa MailerDoesNotExist ? default : rethrow() end
Base.iterate(::MailersHandler, st = nothing) = iterate(sort!([string(k) for k in keys(something(mailers_settings(), Dict()))]), something(st, 1))
Base.IteratorSize(::Type{MailersHandler}) = Base.SizeUnknown()

"The connection of a MAILERS alias (`fail_silently`, when not `nothing`, overrides the alias's option)."
function mailer_connection(alias::AbstractString; fail_silently = nothing)
    conf = mailers_settings()
    if conf === nothing
        alias == "default" || throw(MailerDoesNotExist(alias))
        return MailConnection(email_backend(settings.EMAIL_BACKEND), something(fail_silently, false))
    end
    c = mailer_key(conf, alias)
    c === nothing && throw(MailerDoesNotExist(alias))
    opts = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(something(mailer_key(c, "OPTIONS"), Dict())))
    haskey(opts, :alias) && throw(ImproperlyConfigured("MAILERS['$alias']: OPTIONS must not define 'alias'."))
    fs = pop!(opts, :fail_silently, false) === true
    MailConnection(email_backend(something(mailer_key(c, "BACKEND"), :smtp); alias = string(alias), options = opts),
                   something(fail_silently, fs), string(alias))
end

"""
Tests: the MAILERS entries that would send real mail (:smtp and :console; with `all`, every one) keep
it in `outbox` instead, as Django's test runner does (the test Client and `manage.jl test` call it).
"""
function locmem_mailers!(; all::Bool = false)
    ms = mailers_settings()
    ms === nothing && return nothing
    real(c) = all || mail_backend_name(something(mailer_key(c, "BACKEND"), :smtp)) in (:smtp, :console)
    any(real, values(ms)) || return nothing
    configure!(MAILERS = Dict{String,Any}(string(k) => (real(c) ? Dict{String,Any}("BACKEND" => :locmem) : c) for (k, c) in pairs(ms)))
    nothing
end

# the connection a sending function uses: `mailer`'s (not with `connection` or `fail_silently`, as Django's `using`),
# `connection`, or with MAILERS the default mailer's; `nothing`: EMAIL_BACKEND
function sending_connection(connection, mailer, fail_silently)
    if mailer !== nothing
        connection === nothing || throw(ArgumentError("'connection' is not compatible with 'mailer'."))
        fail_silently && throw(ArgumentError("'fail_silently' is not compatible with 'mailer'."))
        return mailer_connection(string(mailer))
    end
    connection === nothing || return connection
    mailers_settings() === nothing && return nothing
    mailer_connection("default"; fail_silently = fail_silently ? true : nothing)
end

"Send messages through a connection (one SMTP session for all of them); returns how many were sent."
function send_messages(c::MailConnection, msgs)
    msgs = [m for m in msgs if !isempty(recipients(m))]
    isempty(msgs) && return 0
    try
        return c.backend(msgs)
    catch e
        c.fail_silently || rethrow()
        @warn "Sending email failed" exception = e
        return 0
    end
end

"""
    send_mass_mail(datatuple; fail_silently = false, connection = nothing, mailer = nothing) -> Int

Send several messages, each `(subject, message, from_email, recipient_list)`, over one
connection (Django's): unlike `send_mail` in a loop, SMTP logs in once. `mailer` is a MAILERS
alias (Django's `using`).
"""
function send_mass_mail(datatuple; fail_silently::Bool = false, connection = nothing, mailer = nothing)
    msgs = [EmailMessage(s, m; from_email = f, to = collect(String, r)) for (s, m, f, r) in datatuple]
    send_messages(something(sending_connection(connection, mailer, fail_silently), get_connection(; fail_silently = fail_silently)), msgs)
end

"""
    send!(msg; fail_silently=false, connection=nothing, mailer=nothing) -> number of messages sent (0 or 1)

`mailer` sends through a MAILERS alias (Django's `send(using=...)`).
"""
function send!(m::EmailMessage; fail_silently = false, connection = nothing, mailer = nothing)
    connection = sending_connection(connection, mailer, fail_silently)
    connection === nothing || return send_messages(connection, [m])
    isempty(recipients(m)) && return 0
    try
        return email_backend()([m])
    catch e
        fail_silently || rethrow()
        @warn "Sending email failed" exception = e
        return 0
    end
end

"""
    send_mail(subject, message, from_email, recipient_list; html_message=nothing, fail_silently=false, connection=nothing, mailer=nothing) -> Int

Send one message to every address in `recipient_list` (they all see each other in To).
`from_email = nothing` uses `DEFAULT_FROM_EMAIL`; `mailer` is a MAILERS alias (Django's `using`).
"""
function send_mail(subject, message, from_email, recipient_list; html_message = nothing, fail_silently = false, connection = nothing, mailer = nothing)
    m = EmailMessage(subject, message; from_email = from_email, to = recipient_list)
    html_message === nothing || attach_alternative!(m, html_message, "text/html")
    send!(m; fail_silently = fail_silently, connection = connection, mailer = mailer)
end

"Email the site administrators (`settings.ADMINS`, a list of `(name, email)`)."
function mail_admins(subject, message; html_message = nothing, fail_silently = false, connection = nothing, mailer = nothing)
    isempty(settings.ADMINS) && return 0
    m = EmailMessage(settings.EMAIL_SUBJECT_PREFIX * subject, message; from_email = settings.SERVER_EMAIL,
                     to = [a isa Tuple || a isa Pair ? last(a) : a for a in settings.ADMINS])
    html_message === nothing || attach_alternative!(m, html_message, "text/html")
    send!(m; fail_silently = fail_silently, connection = connection, mailer = mailer)
end

"Email the site managers (`settings.MANAGERS`, a list of `(name, email)`)."
function mail_managers(subject, message; html_message = nothing, fail_silently = false, connection = nothing, mailer = nothing)
    isempty(settings.MANAGERS) && return 0
    m = EmailMessage(settings.EMAIL_SUBJECT_PREFIX * subject, message; from_email = settings.SERVER_EMAIL,
                     to = [a isa Tuple || a isa Pair ? last(a) : a for a in settings.MANAGERS])
    html_message === nothing || attach_alternative!(m, html_message, "text/html")
    send!(m; fail_silently = fail_silently, connection = connection, mailer = mailer)
end

# --- SMTP ---------------------------------------------------------------------------------------------------

# (#346: an address with a newline would add SMTP commands of its own: refused, as a header with one is)
function addr_only(s)
    occursin(r"[\r\n]", s) && throw(BadHeaderError("Email addresses can't contain newlines (got $(repr(s)))"))
    m = match(r"<([^>]+)>", s)
    m === nothing ? strip(s) : m[1]
end

function smtp_read(io)
    lines = String[]
    while true
        l = readline(io)
        isempty(l) && eof(io) && throw(ErrorException("SMTP connection closed"))
        push!(lines, l)
        (length(l) < 4 || l[4] != '-') && break
    end
    code = parse(Int, first(lines[end], 3))
    code, join(lines, "\n")
end
function smtp_cmd(io, cmd, expect)
    write(io, cmd * "\r\n")
    code, text = smtp_read(io)
    code in expect || throw(ErrorException("SMTP error after '$(first(split(cmd, ' ')))': $text"))
    code, text
end

"HMAC-MD5 (RFC 2104), for SMTP's CRAM-MD5."
function hmac_md5(key::AbstractVector{UInt8}, msg::AbstractVector{UInt8})
    k = length(key) > 64 ? MD5_hash(key) : Vector{UInt8}(key)
    k = vcat(k, zeros(UInt8, 64 - length(k)))
    MD5_hash(vcat(k .⊻ 0x5c, MD5_hash(vcat(k .⊻ 0x36, msg))))
end

"The challenge in a 334 reply, decoded."
smtp_challenge(text) = base64decode(strip(text[5:end]))

"""
Log in with SMTP AUTH, as Python's smtplib (Django's SMTP backend): the server's mechanisms are
tried in the order CRAM-MD5, PLAIN, LOGIN, each until one succeeds.
"""
function smtp_auth(io, ehlo::AbstractString, user::AbstractString, password::AbstractString)
    m = match(r"(?mi)^250[ -]AUTH[ =](.*)$", ehlo)
    m === nothing && throw(ErrorException("SMTP AUTH extension not supported by server."))
    offered = uppercase.(split(m[1]))
    err = nothing
    for mech in ("CRAM-MD5", "PLAIN", "LOGIN")
        mech in offered || continue
        try
            if mech == "CRAM-MD5"
                _, text = smtp_cmd(io, "AUTH CRAM-MD5", (334,))
                digest = bytes2hex(hmac_md5(Vector{UInt8}(codeunits(password)), smtp_challenge(text)))
                smtp_cmd(io, base64encode(user * " " * digest), (235,))
            elseif mech == "PLAIN"
                smtp_cmd(io, "AUTH PLAIN " * base64encode("\0" * user * "\0" * password), (235,))
            else
                smtp_cmd(io, "AUTH LOGIN", (334,))
                smtp_cmd(io, base64encode(user), (334,))
                smtp_cmd(io, base64encode(password), (235,))
            end
            return mech
        catch e
            e isa ErrorException || rethrow()
            err = e
        end
    end
    throw(something(err, ErrorException("No suitable authentication method found.")))
end

"""
Send with SMTP. Without keywords, the EMAIL_* settings: `EMAIL_HOST`, `EMAIL_PORT`,
`EMAIL_HOST_USER`, `EMAIL_HOST_PASSWORD`, `EMAIL_USE_TLS` for STARTTLS, `EMAIL_USE_SSL` for
implicit TLS, `EMAIL_TIMEOUT` in seconds for the whole conversation, and `EMAIL_SSL_CERTFILE`
/ `EMAIL_SSL_KEYFILE` for a client certificate. A MAILERS entry passes its OPTIONS instead.
"""
function smtp_send(msgs; host = settings.EMAIL_HOST, port = settings.EMAIL_PORT, username = settings.EMAIL_HOST_USER,
                   password = settings.EMAIL_HOST_PASSWORD, use_tls::Bool = settings.EMAIL_USE_TLS, use_ssl::Bool = settings.EMAIL_USE_SSL,
                   timeout = settings.EMAIL_TIMEOUT, ssl_certfile = get(settings, :EMAIL_SSL_CERTFILE, nothing),
                   ssl_keyfile = get(settings, :EMAIL_SSL_KEYFILE, nothing))
    use_tls && use_ssl && throw(ArgumentError("EMAIL_USE_TLS/EMAIL_USE_SSL are mutually exclusive, so only set one of those settings to true."))
    host, port = string(host), Int(port)
    tcp = TCP.connect((occursin(':', host) ? "[$host]" : host) * ":$port")
    timeout === nothing || TCP.set_deadline!(tcp, time_ns() + round(Int64, timeout * 1e9))
    tls() = tls_wrap(tcp, host; certfile = ssl_certfile, keyfile = ssl_keyfile)
    io = use_ssl ? tls() : tcp
    sent = 0
    try
        smtp_read(io)[1] == 220 || throw(ErrorException("SMTP server didn't greet us"))
        me = gethostname()
        _, ehlo = smtp_cmd(io, "EHLO $me", (250,))
        if use_tls
            occursin(r"STARTTLS"i, ehlo) || throw(ErrorException("SMTP server doesn't offer STARTTLS"))
            smtp_cmd(io, "STARTTLS", (220,))
            io = tls()
            _, ehlo = smtp_cmd(io, "EHLO $me", (250,))
        end
        user = string(something(username, ""))
        isempty(user) || smtp_auth(io, ehlo, user, string(something(password, "")))
        for m in msgs
            rcpts = recipients(m)
            isempty(rcpts) && continue
            # (the message, its headers checked, and every address, before the first command: nothing half-sent)
            data = replace(message_string(m), r"(?m)^\." => "..")        # dot-stuffing
            from, tos = addr_only(m.from_email), [addr_only(r) for r in rcpts]
            smtp_cmd(io, "MAIL FROM:<$from>", (250,))
            # (as smtplib's sendmail: the message goes to the recipients the server accepts; all refused is the error,
            # after an RSET)
            refused = String[]
            for r in tos
                write(io, "RCPT TO:<$r>\r\n")
                code, text = smtp_read(io)
                code in (250, 251) || push!(refused, "$r ($code $text)")
            end
            if length(refused) == length(tos)
                try smtp_cmd(io, "RSET", (250,)) catch end
                throw(ErrorException("SMTP server refused every recipient: " * join(refused, ", ")))
            end
            smtp_cmd(io, "DATA", (354,))
            write(io, data * (endswith(data, "\r\n") ? "" : "\r\n") * ".\r\n")
            code, text = smtp_read(io)
            code == 250 || throw(ErrorException("SMTP server refused the message: $text"))
            sent += 1
        end
        try smtp_cmd(io, "QUIT", (221,)) catch end
    finally
        close(io)
    end
    sent
end

"""
Start TLS on an open SMTP connection, verifying the server's certificate for `host`; `certfile`
(a PEM certificate chain) and `keyfile` (its private key; omitted when the chain file holds it)
are a client certificate for servers that ask for one.
"""
function tls_wrap(tcp, host; certfile = nothing, keyfile = nothing)
    certfile === nothing && keyfile !== nothing && throw(ArgumentError("ssl_keyfile needs ssl_certfile"))
    conf = certfile === nothing ? TLS.Config(; server_name = host) :
           TLS.Config(; server_name = host, cert_file = string(certfile), key_file = string(something(keyfile, certfile)))
    conn = TLS.client(tcp, conf)
    TLS.handshake!(conn)
    conn
end
