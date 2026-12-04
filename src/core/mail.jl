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
    attachments::Vector{Tuple{String,Vector{UInt8},String}}
    alternatives::Vector{Tuple{String,String}}
end
EmailMessage(subject, body; from_email = nothing, to = String[], cc = String[], bcc = String[], reply_to = String[],
             headers = Dict{String,String}(), attachments = [], alternatives = []) =
    EmailMessage(string(something(subject, "")), string(something(body, "")), string(something(from_email, settings.DEFAULT_FROM_EMAIL)),
                 addrlist("to", to), addrlist("cc", cc), addrlist("bcc", bcc), addrlist("reply_to", reply_to),
                 Dict{String,String}(string(k) => string(v) for (k, v) in headers),
                 [(string(a[1]), bytesof(a[2]), string(length(a) >= 3 && a[3] !== nothing ? a[3] : guess_mimetype(a[1]))) for a in attachments],
                 [(string(a[1]), string(a[2])) for a in alternatives])
# (a string where a list belongs would be split into characters: refused, as Django's TypeError)
addrlist(name, x) = x isa AbstractString ? throw(ArgumentError("\"$name\" argument must be a list or tuple")) : String[string(a) for a in x]
"An `EmailMessage` meant to carry alternatives (`attach_alternative!(msg, html, \"text/html\")`)."
const EmailMultiAlternatives = EmailMessage
bytesof(x::AbstractString) = Vector{UInt8}(codeunits(x))
bytesof(x::AbstractVector{UInt8}) = Vector{UInt8}(x)
bytesof(x::UploadedFile) = read(x)

"Attach a file: `attach!(msg, \"report.pdf\", bytes, \"application/pdf\")` (no MIME type: guessed from the file name)."
attach!(m::EmailMessage, filename, content, mimetype = nothing) =
    (push!(m.attachments, (string(filename), bytesof(content), string(something(mimetype, guess_mimetype(filename))))); m)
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
    std("Date", Dates.format(now(Dates.UTC), "e, dd u yyyy HH:MM:SS") * " +0000")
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
        for (name, data, t) in m.attachments
            print(io, "--$b\r\nContent-Type: $t\r\nContent-Transfer-Encoding: base64\r\n",
                  "Content-Disposition: attachment; filename=\"", replace(nonl(encode_header(name)), "\"" => ""), "\"\r\n\r\n",
                  b64part(data), "\r\n")
        end
        print(io, "--$b--\r\n")
    end
    String(take!(io))
end

# --- backends --------------------------------------------------------------------------------------------

"Messages sent with the `:locmem` backend (the test Client's)."
const outbox = EmailMessage[]

function email_backend(b = settings.EMAIL_BACKEND)
    b isa Function && return b
    b === :smtp && return smtp_send
    b === :console && return msgs -> (foreach(m -> (println(message_string(m)); println("-"^79)), msgs); length(msgs))
    # locmem renders each message first, as Django's, so a bad header fails in tests as it would in production
    b === :locmem && return msgs -> (foreach(message_string, msgs); append!(outbox, msgs); length(msgs))
    b === :dummy && return msgs -> length(msgs)
    if b === :file
        return function (msgs)
            dir = string(settings.EMAIL_FILE_PATH)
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
(`send_messages(conn, msgs)`, or `send!(msg; connection = conn)`).
"""
struct MailConnection
    backend::Any
    fail_silently::Bool
end
get_connection(backend = nothing; fail_silently::Bool = false) =
    MailConnection(email_backend(something(backend, settings.EMAIL_BACKEND)), fail_silently)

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
    send_mass_mail(datatuple; fail_silently = false, connection = nothing) -> Int

Send several messages, each `(subject, message, from_email, recipient_list)`, over one
connection (Django's): unlike `send_mail` in a loop, SMTP logs in once.
"""
function send_mass_mail(datatuple; fail_silently::Bool = false, connection = nothing)
    msgs = [EmailMessage(s, m; from_email = f, to = collect(String, r)) for (s, m, f, r) in datatuple]
    send_messages(something(connection, get_connection(; fail_silently = fail_silently)), msgs)
end

"""
    send!(msg; fail_silently=false, connection=nothing) -> number of messages sent (0 or 1)
"""
function send!(m::EmailMessage; fail_silently = false, connection = nothing)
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
    send_mail(subject, message, from_email, recipient_list; html_message=nothing, fail_silently=false, connection=nothing) -> Int

Send one message to every address in `recipient_list` (they all see each other in To).
`from_email = nothing` uses `DEFAULT_FROM_EMAIL`.
"""
function send_mail(subject, message, from_email, recipient_list; html_message = nothing, fail_silently = false, connection = nothing)
    m = EmailMessage(subject, message; from_email = from_email, to = recipient_list)
    html_message === nothing || attach_alternative!(m, html_message, "text/html")
    send!(m; fail_silently = fail_silently, connection = connection)
end

"Email the site administrators (`settings.ADMINS`, a list of `(name, email)`)."
function mail_admins(subject, message; html_message = nothing, fail_silently = false, connection = nothing)
    isempty(settings.ADMINS) && return 0
    m = EmailMessage(settings.EMAIL_SUBJECT_PREFIX * subject, message; from_email = settings.SERVER_EMAIL,
                     to = [a isa Tuple || a isa Pair ? last(a) : a for a in settings.ADMINS])
    html_message === nothing || attach_alternative!(m, html_message, "text/html")
    send!(m; fail_silently = fail_silently, connection = connection)
end

"Email the site managers (`settings.MANAGERS`, a list of `(name, email)`)."
function mail_managers(subject, message; html_message = nothing, fail_silently = false, connection = nothing)
    isempty(settings.MANAGERS) && return 0
    m = EmailMessage(settings.EMAIL_SUBJECT_PREFIX * subject, message; from_email = settings.SERVER_EMAIL,
                     to = [a isa Tuple || a isa Pair ? last(a) : a for a in settings.MANAGERS])
    html_message === nothing || attach_alternative!(m, html_message, "text/html")
    send!(m; fail_silently = fail_silently, connection = connection)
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

"""
Send with SMTP (`EMAIL_HOST`, `EMAIL_PORT`, `EMAIL_HOST_USER`, `EMAIL_HOST_PASSWORD`,
`EMAIL_USE_TLS` for STARTTLS, `EMAIL_USE_SSL` for implicit TLS, `EMAIL_TIMEOUT` in seconds
for the whole conversation).
"""
function smtp_send(msgs)
    host, port = string(settings.EMAIL_HOST), Int(settings.EMAIL_PORT)
    tcp = TCP.connect((occursin(':', host) ? "[$host]" : host) * ":$port")
    timeout = settings.EMAIL_TIMEOUT
    timeout === nothing || TCP.set_deadline!(tcp, time_ns() + round(Int64, timeout * 1e9))
    io = settings.EMAIL_USE_SSL ? tls_wrap(tcp, host) : tcp
    sent = 0
    try
        smtp_read(io)[1] == 220 || throw(ErrorException("SMTP server didn't greet us"))
        me = gethostname()
        _, ehlo = smtp_cmd(io, "EHLO $me", (250,))
        if settings.EMAIL_USE_TLS && !settings.EMAIL_USE_SSL
            occursin(r"STARTTLS"i, ehlo) || throw(ErrorException("SMTP server doesn't offer STARTTLS"))
            smtp_cmd(io, "STARTTLS", (220,))
            io = tls_wrap(tcp, host)
            _, ehlo = smtp_cmd(io, "EHLO $me", (250,))
        end
        user = string(settings.EMAIL_HOST_USER)
        if !isempty(user)
            smtp_cmd(io, "AUTH PLAIN " * base64encode("\0" * user * "\0" * string(settings.EMAIL_HOST_PASSWORD)), (235,))
        end
        for m in msgs
            rcpts = recipients(m)
            isempty(rcpts) && continue
            # (the message, its headers checked, and every address, before the first command: nothing half-sent)
            data = replace(message_string(m), r"(?m)^\." => "..")        # dot-stuffing
            from, tos = addr_only(m.from_email), [addr_only(r) for r in rcpts]
            smtp_cmd(io, "MAIL FROM:<$from>", (250,))
            foreach(r -> smtp_cmd(io, "RCPT TO:<$r>", (250, 251)), tos)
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

"Start TLS on an open SMTP connection, verifying the server's certificate for `host`."
function tls_wrap(tcp, host)
    conn = TLS.client(tcp, TLS.Config(; server_name = host))
    TLS.handshake!(conn)
    conn
end
