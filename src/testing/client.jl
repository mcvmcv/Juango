# Test client -----------------------------------------------------------------------------------
#
#     c = Client()
#     r = get(c, "/posts/")
#     @test r.status == 200
#     r = post(c, "/posts/new/", Dict("title" => "Hi"); follow=true)

"""
    Client(; enforce_csrf = false, host = "testserver", headers = Dict(), raise_request_exception = false)

Simulates a browser without opening a socket: keeps cookies between requests and
calls `handle_request` directly. Responses carry `context` and `templates` from
`render`. With `raise_request_exception = true` an error in a view is thrown in the test
(Django's default), instead of becoming the 500 page. `c.session` is the client's session (save
it with `save_session!` after changing it), as Django's `client.session`.
"""
mutable struct Client
    cookies::Dict{String,String}
    enforce_csrf::Bool
    host::String
    default_headers::Dict{String,String}
    raise_request_exception::Bool
    forced_auth::Any
end
function Client(; enforce_csrf = false, host = "testserver", headers = Dict{String,String}(), raise_request_exception::Bool = false)
    # tests shouldn't send real mail, or print it: like Django's test runner, collect it in `Juango.outbox`
    # (a project's `debug ? :console : :smtp` too, #254; manage.jl test sets :locmem for any backend)
    settings.EMAIL_BACKEND in (:smtp, :console) && configure!(EMAIL_BACKEND = :locmem)
    locmem_mailers!()
    Client(Dict{String,String}(), enforce_csrf, host, Dict{String,String}(string(k) => string(v) for (k, v) in headers), raise_request_exception, nothing)
end
# c.session: the session of the client's cookie, or a new saved one whose cookie the client now has (Django's)
function Base.getproperty(c::Client, s::Symbol)
    s === :session || return getfield(c, s)
    key = get(getfield(c, :cookies), settings.SESSION_COOKIE_NAME, nothing)
    key === nothing || return load_session(key)
    sess = save_session!(Session())
    getfield(c, :cookies)[settings.SESSION_COOKIE_NAME] = sess.key
    sess
end

"""
A redirect chain the test client won't follow (Django's RedirectCycleError): back to a URL it has
already been to, or more than 20 redirects. `last_response` is the last redirect.
"""
struct RedirectCycleError <: Exception
    msg::String
    last_response::Any
end
Base.showerror(io::IO, e::RedirectCycleError) = print(io, "RedirectCycleError: ", e.msg)

function store_cookies!(c::Client, resp::HttpResponse)
    for sc in resp.cookies
        nv = first(split(sc, ';'))
        name, value = split(nv, '='; limit = 2)
        if occursin(r"Max-Age=0\b", sc) || occursin("Expires=Thu, 01 Jan 1970", sc)
            delete!(c.cookies, name)
        else
            c.cookies[name] = value
        end
    end
end

"A `Request` as a test client builds it (form data, JSON, files, headers and cookies)."
function make_test_request(method::AbstractString, target::AbstractString; host = "testserver", default_headers = Dict{String,String}(),
                           cookies = Dict{String,String}(), data = nothing, json = nothing, headers = Dict{String,String}(),
                           content_type = nothing, body = nothing)
    method = uppercase(method)
    hs = merge(Dict{String,String}("host" => host), default_headers,
               Dict{String,String}(lowercase(string(k)) => string(v) for (k, v) in pairs_of(headers)))
    payload = UInt8[]
    # (as Django's: a dict or list posted with a JSON content type is sent as JSON, text as it is)
    if json === nothing && data !== nothing && content_type !== nothing && !(method in ("GET", "HEAD"))
        if occursin(r"^application/(.+\+)?json"i, content_type) && (data isa AbstractDict || data isa AbstractVector || data isa Tuple || data isa NamedTuple)
            body, data = JSON.json(data), nothing
        elseif data isa Union{AbstractString,AbstractVector{UInt8}}
            body, data = data, nothing
        end
    end
    if json !== nothing
        payload = Vector{UInt8}(codeunits(JSON.json(json)))
        hs["content-type"] = "application/json"
    elseif body !== nothing
        payload = body isa AbstractString ? Vector{UInt8}(codeunits(body)) : Vector{UInt8}(body)
        content_type === nothing || (hs["content-type"] = content_type)
    elseif data !== nothing
        if method in ("GET", "HEAD", "DELETE")
            q = urlencode(data)
            isempty(q) || (target *= (occursin('?', target) ? "&" : "?") * q)
        elseif any(p -> (v = last(p); v isa UploadedFile || v isa AbstractVector && any(x -> x isa UploadedFile, v)), collect(pairs_of(data)))
            payload, ctype = multipart_body(data)
            hs["content-type"] = ctype
        else
            payload = Vector{UInt8}(codeunits(urlencode(data)))
            hs["content-type"] = "application/x-www-form-urlencoded"
        end
    end
    isempty(cookies) || (hs["cookie"] = join(["$k=$v" for (k, v) in cookies], "; "))
    Request(method, target; headers = hs, body = payload)
end

"""
    request(c::Client, method, path; data=nothing, json=nothing, headers=Dict(), follow=false, htmx=false)

`htmx = true` sends the request as htmx would (`HX-Request: true`); a NamedTuple or Dict adds
other HX-* headers too: `htmx = (target = "results", trigger = "search", boosted = true)`.
"""
function request(c::Client, method::AbstractString, target::AbstractString; data = nothing, json = nothing,
                 headers = Dict{String,String}(), follow = false, content_type = nothing, body = nothing, htmx = false,
                 query_params = nothing, host = nothing, secure = false)
    method = uppercase(method)
    # (Django 5.1's query_params: the query string for any method)
    if query_params !== nothing
        method in ("GET", "HEAD") && data !== nothing && throw(ArgumentError("query_params and data arguments are mutually exclusive."))
        q = urlencode(query_params)
        isempty(q) || (target *= (occursin('?', target) ? "&" : "?") * q)
    end
    if htmx !== false
        hx = Dict{String,String}("HX-Request" => "true")
        htmx === true || foreach(((k, v),) -> hx["HX-" * join(uppercasefirst.(split(string(k), '_')), "-")] = string(v), pairs(htmx))
        headers = merge(hx, Dict{String,String}(string(k) => string(v) for (k, v) in pairs_of(headers)))
    end
    req = make_test_request(method, target; host = something(host, c.host), default_headers = c.default_headers, cookies = c.cookies,
                            data = data, json = json, headers = headers, content_type = content_type, body = body)
    req.meta[:test_client] = true
    secure && (req.meta[:secure] = true)          # (Django's secure=True: an HTTPS request)
    c.raise_request_exception && (req.meta[:raise_request_exception] = true)
    c.enforce_csrf || (req.meta[:dont_enforce_csrf] = true)
    c.forced_auth === nothing || (req.meta[:force_auth] = c.forced_auth)
    # every template rendered while the request is handled, with its context (Django's client listening to
    # template_rendered): response.templates lists them all; response.context is the one context, or a ContextList (#416)
    rec = TemplateRecorder()
    resp = Base.ScopedValues.with(() -> handle_request(req), TEMPLATE_RECORDER => rec)
    if !isempty(rec.templates)
        resp.templates = copy(rec.templates)
        resp.context = length(rec.contexts) == 1 ? rec.contexts[1] : ContextList(copy(rec.contexts))
    end
    # a stream of known length (FileResponse) is read now, so resp.body has it; endless ones
    # (server-sent events) stay streams until text(r) or consume_stream!(r)
    is_streaming(resp) && getheader(resp, "Content-Length") !== nothing && consume_stream!(resp)
    store_cookies!(c, resp)
    lock(() -> (RESPONSE_CLIENTS[resp] = c), RESPONSE_CLIENTS_LOCK)
    lock(() -> (RESPONSE_REQUESTS[resp] = req), RESPONSE_REQUESTS_LOCK)
    if follow
        chain = Tuple{String,Int}[]
        path = first(split(target, '?'))
        while resp.status in (301, 302, 303, 307, 308)
            loc = getheader(resp, "Location")
            push!(chain, (loc, resp.status))
            # (as Django's: an absolute URL's host is the next request's; a relative one is joined to the path)
            m_ = match(r"^(?:[A-Za-z][A-Za-z0-9+.\-]*:)?//([^/?#]*)(.*)$", loc)
            h, rest = m_ === nothing ? (nothing, loc) : (m_[1], isempty(m_[2]) ? "/" : m_[2])
            startswith(rest, "/") || startswith(rest, "?") || (rest = join_relative(path, rest))
            startswith(rest, "?") && (rest = path * rest)
            m = resp.status in (307, 308) ? method : "GET"
            next_ = first(split(rest, '?'))
            sec = startswith(lowercase(loc), "https://") ? true : startswith(lowercase(loc), "http://") ? false : secure
            resp = request(c, m, rest; data = m in ("GET", "HEAD") ? nothing : data, host = h === nothing || isempty(h) ? nothing : h, secure = sec,
                           content_type = m in ("GET", "HEAD") ? nothing : content_type, json = m in ("GET", "HEAD") ? nothing : json,
                           body = m in ("GET", "HEAD") ? nothing : body)
            path = next_
            last(chain) in chain[1:end-1] && throw(RedirectCycleError("Redirect loop detected.", resp))
            length(chain) > 20 && throw(RedirectCycleError("Too many redirects.", resp))
        end
        resp.context === nothing && (resp.context = Dict{String,Any}())
        resp.context isa AbstractDict && (resp.context["__redirect_chain__"] = chain)
    end
    resp
end
"""
    ContextList

A test client response's `context` when it rendered more than one template (Django's `ContextList`): the contexts in
the order the templates were rendered (`r.context[1]` is the first, `r.context.contexts` all of them), and as a dict,
a key's value in the first context that has it (`r.context["form"]`, `get`, `haskey`); `keys` are all the contexts'
keys. (Unlike Django's, `length` and iterating are the dict's, so code that takes a response's context as a dict
keeps working.)
"""
struct ContextList <: AbstractDict{String,Any}
    contexts::Vector{Dict{String,Any}}
end
Base.getindex(c::ContextList, i::Integer) = c.contexts[i]
function Base.get(c::ContextList, k, default)
    for d in c.contexts
        haskey(d, string(k)) && return d[string(k)]
    end
    default
end
Base.haskey(c::ContextList, k) = any(d -> haskey(d, string(k)), c.contexts)
function Base.getindex(c::ContextList, k::Union{AbstractString,Symbol})
    for d in c.contexts
        haskey(d, string(k)) && return d[string(k)]
    end
    throw(KeyError(string(k)))
end
# (setting a key sets it in the first context, so it's the value found)
Base.setindex!(c::ContextList, v, k::Union{AbstractString,Symbol}) =
    (isempty(c.contexts) && push!(c.contexts, Dict{String,Any}()); c.contexts[1][string(k)] = v; c)
"The contexts as one dict, the first context's value for a key several have."
function context_list_flat(c::ContextList)
    d = Dict{String,Any}()
    for ctx in c.contexts, (k, v) in ctx
        haskey(d, k) || (d[k] = v)
    end
    d
end
Base.keys(c::ContextList) = keys(context_list_flat(c))
Base.length(c::ContextList) = length(context_list_flat(c))
function Base.iterate(c::ContextList)
    d = context_list_flat(c)
    r = iterate(d)
    r === nothing ? nothing : (r[1], (d, r[2]))
end
function Base.iterate(::ContextList, st)
    r = iterate(st[1], st[2])
    r === nothing ? nothing : (r[1], (st[1], r[2]))
end

"A relative URL joined to a path, as urljoin does: `join_relative(\"/a/b/c\", \"../d\") == \"/a/d\"`."
function join_relative(base::AbstractString, rel::AbstractString)
    q = findfirst('?', rel)
    p, query = q === nothing ? (rel, "") : (rel[1:prevind(rel, q)], rel[q:end])
    segs = split(base, '/')[1:end-1]                  # (the directory of the base)
    for s in split(p, '/')
        s == "." ? nothing : s == ".." ? (length(segs) > 1 && pop!(segs)) : push!(segs, s)
    end
    j = join(segs, '/')
    (endswith(p, "/.") || endswith(p, "/..") || p in (".", "..")) && (j *= "/")
    (startswith(j, "/") ? j : "/" * j) * query
end

"Encode form data (with `UploadedFile` values) as multipart/form-data."
function multipart_body(data)
    boundary = "----JuangoBoundary" * random_string(16)
    io = IOBuffer()
    for (k, v) in pairs_of(data)
        for x in (v isa AbstractVector ? v : [v])
            print(io, "--", boundary, "\r\n")
            if x isa UploadedFile
                print(io, "Content-Disposition: form-data; name=\"", k, "\"; filename=\"", x.name, "\"\r\n")
                print(io, "Content-Type: ", x.content_type, "\r\n\r\n")
                write(io, x.data)
            else
                print(io, "Content-Disposition: form-data; name=\"", k, "\"\r\n\r\n", x)
            end
            print(io, "\r\n")
        end
    end
    print(io, "--", boundary, "--\r\n")
    take!(io), "multipart/form-data; boundary=" * boundary
end

"GET request with the test client: `get(client, \"/path\"; data=Dict(...))`."
Base.get(c::Client, path::AbstractString; kw...) = request(c, "GET", path; kw...)
"POST request with the test client: `post(client, \"/path\", Dict(\"field\" => \"value\"))`."
post(c::Client, path::AbstractString, data = Dict{String,Any}(); kw...) = request(c, "POST", path; data = data, kw...)
"""
    put(client, path, data = ""; content_type = "application/octet-stream")    patch(...)    delete(...)    options(...)

Django's `client.put`/`patch`/`delete`/`options`: `data` is the request body as it is (a string or bytes), or
a Dict sent as JSON with `content_type = "application/json"` (else form-encoded).
"""
put(c::Client, path::AbstractString, data = ""; kw...) = body_request(c, "PUT", path, data; kw...)
patch(c::Client, path::AbstractString, data = ""; kw...) = body_request(c, "PATCH", path, data; kw...)
delete(c::Client, path::AbstractString, data = ""; kw...) = body_request(c, "DELETE", path, data; kw...)
options(c::Client, path::AbstractString, data = ""; kw...) = body_request(c, "OPTIONS", path, data; kw...)
"Django's `client.head(path)` and `client.trace(path)`: no body; query `data` as for `get`."
head(c::Client, path::AbstractString; kw...) = request(c, "HEAD", path; kw...)
trace(c::Client, path::AbstractString; kw...) = request(c, "TRACE", path; kw...)
function body_request(c::Client, method, path, data; content_type = "application/octet-stream", kw...)
    data isa AbstractDict && content_type == "application/json" && return request(c, method, path; json = data, kw...)
    data isa AbstractDict && return request(c, method, path; data = data, kw...)
    request(c, method, path; body = data, content_type = content_type, kw...)
end

"Log a user in without a password check (creates a session and sets the cookie)."
function force_login!(c::Client, u::AbstractBaseUser; backend = nothing)
    s = Session()
    s["_auth_user_id"] = u.id
    # (the backend that authenticated the user, or the first, as Django's Client.force_login)
    s["_auth_user_backend"] = backend isa AbstractString ? String(backend) : backend !== nothing ? backend_name(backend) :
        get(getfield(u, :_cache)::Dict{Symbol,Any}, :__auth_backend, backend_name(first(auth_backends())))
    s["_auth_user_hash"] = session_auth_hash(u)
    save_session!(s)
    c.cookies[settings.SESSION_COOKIE_NAME] = s.key
    u
end

"""
    force_authenticate!(c, user)                 # the API's routes and viewsets see `user`, whatever their `auth`
    force_authenticate!(c; token = tok)          # ... and `request_auth(req)` is `tok` (with or without a user)
    force_authenticate!(c, nothing)              # back to authenticating (and logged out, as DRF's)

DRF's APIClient.force_authenticate: skip the API's authentication (token, key) in tests.
"""
function force_authenticate!(c::Client, @nospecialize(user = nothing); token = nothing)
    if user === nothing && token === nothing
        c.forced_auth = nothing
        logout!(c)
    else
        # (a user alone is kept as itself; with a token, both)
        c.forced_auth = token === nothing ? user : (user = user, token = token)
    end
    user
end

"Authenticate with username/password and log the client in. Returns `true` on success."
function login!(c::Client; username, password)
    u = authenticate(username, password)
    u === nothing && return false
    force_login!(c, u)
    true
end

"""
Log the client out, as Django's `Client.logout`: the user is logged out of the session (which is
emptied, and `user_logged_out` sent), and the client forgets all its cookies.
"""
function logout!(c::Client)
    key = get(c.cookies, settings.SESSION_COOKIE_NAME, nothing)
    req = make_test_request("GET", "/"; host = c.host)
    req.session = key === nothing ? Session() : load_session(key)
    req.user = get_user(req)
    logout!(req)
    empty!(c.cookies)
    nothing
end

"Redirect chain recorded by `follow=true`: vector of `(url, status)`."
# the client each response came from (Django's response.client), for assert_redirects' fetch
const RESPONSE_CLIENTS = WeakKeyDict{HttpResponse,Client}()
const RESPONSE_CLIENTS_LOCK = ReentrantLock()
response_client(r::HttpResponse) = lock(() -> get(RESPONSE_CLIENTS, r, nothing), RESPONSE_CLIENTS_LOCK)
# the request each test client response answered (Django's response.wsgi_request)
const RESPONSE_REQUESTS = WeakKeyDict{HttpResponse,Request}()
const RESPONSE_REQUESTS_LOCK = ReentrantLock()
"""
    response_request(resp) -> Request or nothing

The request a test client response answered, as Django's `response.wsgi_request`: its `user`, `session` and messages
as the view left them.
"""
response_request(r::HttpResponse) = lock(() -> get(RESPONSE_REQUESTS, r, nothing), RESPONSE_REQUESTS_LOCK)
redirect_chain(r::HttpResponse) = r.context isa AbstractDict ? get(r.context, "__redirect_chain__", Tuple{String,Int}[]) : Tuple{String,Int}[]
