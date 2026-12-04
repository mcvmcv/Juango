# --- rate limiting views (django-ratelimit) -----------------------------------------------------------------
#
#     path("login/", ratelimit(login_view; key = "ip", rate = "5/m", method = "POST"))
#     path("search/", ratelimit(search; key = "user_or_ip", rate = "100/h", block = false))   # then req.meta[:limited]
#     is_ratelimited(req; group = "api", key = "header:x-api-key", rate = "1000/d", increment = true)
#
# Each (group, key value) gets a counter in the cache (RATELIMIT_USE_CACHE) for the rate's window. A request
# past the rate throws `Ratelimited` (a 403, as PermissionDenied; RatelimitMiddleware answers with RATELIMIT_VIEW
# instead), or with `block = false` only sets `req.meta[:limited]` for the view to decide.

declare_settings!(:RATELIMIT_ENABLE => true, :RATELIMIT_USE_CACHE => "default", :RATELIMIT_VIEW => nothing,
                  :RATELIMIT_FAIL_OPEN => false, :RATELIMIT_IP_META_KEY => nothing, :RATELIMIT_IPV4_MASK => 32,
                  :RATELIMIT_IPV6_MASK => 64, :RATELIMIT_CACHE_PREFIX => "rl:", :RATELIMIT_EXCEPTION_CLASS => nothing)

"`ratelimit(...; method = ALL)`: every HTTP method counts."
const ALL = :ALL
"`ratelimit(...; method = UNSAFE)`: the methods that change things."
const UNSAFE = ["DELETE", "PATCH", "POST", "PUT"]
const RL_UNITS = Dict('s' => 1, 'm' => 60, 'h' => 3600, 'd' => 86400)
const RL_EXPIRATION_FUDGE = 5

"""
    ratelimit_rate(rate) -> (count, seconds)

`"5/m"` is (5, 60): a number of requests per second, minute, hour or day (`s`, `m`, `h`, `d`), with an optional
multiplier (`"100/5m"`: per five minutes). A `(count, seconds)` tuple passes through; `nothing` is (nothing, nothing).
"""
function ratelimit_rate(rate)
    rate === nothing && return (nothing, nothing)
    rate isa Tuple && return (Int(rate[1]), Int(rate[2]))
    m = match(r"^\s*(\d+)\s*/\s*(\d*)\s*([smhd])\w*\s*$", string(rate))
    m === nothing && throw(ImproperlyConfigured("Invalid rate value: $(repr(rate)) (e.g. \"5/m\", \"100/5m\")"))
    (parse(Int, m[1]), (isempty(m[2]) ? 1 : parse(Int, m[2])) * RL_UNITS[m[3][1]])
end

"""
The client's address for `key = \"ip\"`, masked to RATELIMIT_IPV4_MASK / RATELIMIT_IPV6_MASK bits: `client_ip` (the
socket's, or behind NUM_PROXIES proxies the address the outermost saw), or RATELIMIT_IP_META_KEY's (a function of the
request, or a header: of a list such as X-Forwarded-For the last entry, the one the nearest proxy added; the ones to its
left are the client's to write).
"""
function rl_ip(req)
    k = get(settings, :RATELIMIT_IP_META_KEY, nothing)
    ip = k === nothing ? client_ip(req) : k isa Function ? k(req) : header(req, string(k))
    ip === nothing && throw(ImproperlyConfigured("ratelimit: no client IP address (set NUM_PROXIES, or RATELIMIT_IP_META_KEY to a function, behind a proxy)"))
    s = strip(last(split(string(ip), ',')))
    addr = try parse(Sockets.IPAddr, s) catch
        throw(ImproperlyConfigured("ratelimit: $(repr(s)) is not an IP address"))
    end
    if addr isa Sockets.IPv4
        bits = Int(get(settings, :RATELIMIT_IPV4_MASK, 32))
        bits >= 32 && return string(addr)
        return string(Sockets.IPv4(addr.host & ~((UInt32(1) << (32 - bits)) - 0x1))) * "/" * string(bits)
    end
    bits = Int(get(settings, :RATELIMIT_IPV6_MASK, 64))
    bits >= 128 && return string(addr)
    string(Sockets.IPv6(addr.host & ~((UInt128(1) << (128 - bits)) - 0x1))) * "/" * string(bits)
end

function rl_key_value(group, req, key)
    key isa Function && return key(group, req)
    k = string(key)
    k == "ip" && return rl_ip(req)
    k == "user" && return is_authenticated(req.user) ? string(req.user.pk) : nothing
    k == "user_or_ip" && return is_authenticated(req.user) ? string(req.user.pk) : rl_ip(req)
    if (i = findfirst(':', k)) !== nothing
        kind, name = k[1:i-1], k[i+1:end]
        kind == "header" && return header(req, name)
        kind == "get" && return (v = get(req.GET, name, nothing); v === nothing ? nothing : string(v))
        kind == "post" && return (v = get(req.POST, name, nothing); v === nothing ? nothing : string(v))
    end
    throw(ImproperlyConfigured("Unknown ratelimit key: $(repr(key)) (ip, user, user_or_ip, header:<name>, get:<name>, post:<name>, or a function (group, req) -> value)"))
end

"The window's end for a value: each value's windows start at its own offset, so keys don't all reset together (django-ratelimit's)."
function rl_window(value, period, ts = floor(Int, time()))
    period == 1 && return ts
    w = ts - mod(ts, period) + Int(crc32(Vector{UInt8}(codeunits(value))) % UInt32(period))
    w < ts ? w + period : w
end

"""
    get_usage(req; group = nothing, fn = nothing, key, rate = nothing, method = ALL, increment = false)

How much of the rate a request has used: `(count, limit, should_limit, time_left)` as a NamedTuple, or `nothing`
when it doesn't apply (another method, no rate, no key value, or RATELIMIT_ENABLE off). `rate` may be a
function `(group, req) -> rate` (`nothing`: no limit); `group` defaults to `fn`'s name. `increment` counts
this request.
"""
function get_usage(req; group = nothing, fn = nothing, key = nothing, rate = nothing, method = ALL, increment = false)
    (group === nothing && fn === nothing) && throw(ArgumentError("ratelimit: give a group or a view (fn)"))
    method === ALL || req.method in (method isa AbstractString ? [method] : method) || return nothing
    group = string(something(group, Some(fn === nothing ? nothing : view_qualname(fn))))
    rate isa Function && (rate = rate(group, req))
    rate === nothing && return nothing
    limit, period = ratelimit_rate(rate)
    limit === nothing && return nothing
    get(settings, :RATELIMIT_ENABLE, true) === true || return nothing
    key === nothing && throw(ArgumentError("ratelimit: key is required"))
    value = rl_key_value(group, req, key)
    value === nothing && return nothing
    value = string(value)
    ts = floor(Int, time())
    w = rl_window(value, period, ts)
    ck = string(get(settings, :RATELIMIT_CACHE_PREFIX, "rl:"), bytes2hex(SHA.sha256(string(group, "|", rate isa Tuple ? join(rate, "/") : rate, "|", value, "|", w))))
    cname = string(get(settings, :RATELIMIT_USE_CACHE, "default"))
    count = try
        cache_add(ck, 0; timeout = period + RL_EXPIRATION_FUDGE, cache_name = cname)
        increment ? incr(ck; cache_name = cname) : cache_get(ck, 0; cache_name = cname)
    catch e
        @warn "ratelimit: the cache failed" exception = e
        nothing
    end
    if count === nothing                          # (the cache is down: RATELIMIT_FAIL_OPEN says which way)
        return (count = 0, limit = limit, should_limit = get(settings, :RATELIMIT_FAIL_OPEN, false) !== true, time_left = w - ts)
    end
    (count = Int(count), limit = limit, should_limit = count > limit, time_left = w - ts)
end

"""
    is_ratelimited(req; group = nothing, fn = nothing, key, rate = nothing, method = ALL, increment = false) -> Bool

Whether the request is past the rate (counting it with `increment`); sets `req.meta[:limited]` when it is.
"""
function is_ratelimited(req; increment = false, kw...)
    u = get_usage(req; increment = increment, kw...)
    u === nothing && return false
    u.should_limit && increment && (req.meta[:limited] = true)
    u.should_limit
end

"""
    ratelimit(view; key, rate = nothing, group = nothing, method = ALL, block = true)

django-ratelimit's decorator: count each request (of `method`: a method, a list, `ALL` or `UNSAFE`) against
`key`'s value (`"ip"`, `"user"`, `"user_or_ip"`, `"header:x-api-key"`, `"get:q"`, `"post:username"`, or a
function `(group, req) -> value`) at `rate` (`"5/m"`, `"100/5m"`, `(count, seconds)` or a function `(group,
req) -> rate`). Past the rate, `block` throws `Ratelimited` (a 403; RATELIMIT_EXCEPTION_CLASS another exception);
otherwise the view runs with `req.meta[:limited] = true`. Views sharing a `group` share their counts.
"""
function ratelimit(view; key, rate = nothing, group = nothing, method = ALL, block = true)
    w = function (req; kw...)
        old = get(req.meta, :limited, false)
        lim = is_ratelimited(req; group = group, fn = view, key = key, rate = rate, method = method, increment = true)
        req.meta[:limited] = old === true || lim
        if lim && block
            E = get(settings, :RATELIMIT_EXCEPTION_CLASS, nothing)
            throw(E === nothing ? Ratelimited() : E())
        end
        view(req; kw...)
    end
    propagate_flags!(w, view)
end

"""
`RatelimitMiddleware`: answers `Ratelimited` with RATELIMIT_VIEW (a view `(req, exception)`, as
django-ratelimit's middleware) instead of the 403 page.
"""
RatelimitMiddleware(get_response) = get_response
function process_exception(::typeof(RatelimitMiddleware), req::Request, e)
    e isa Ratelimited || return nothing
    v = get(settings, :RATELIMIT_VIEW, nothing)
    v === nothing && throw(ImproperlyConfigured("RatelimitMiddleware needs RATELIMIT_VIEW: a view (req, exception) -> response"))
    to_response(v(req, e))
end
