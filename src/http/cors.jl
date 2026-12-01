# --- cross-origin requests (django-cors-headers) ---------------------------------------------------------------
#
#     MIDDLEWARE = [CorsMiddleware, ...]                       # as high as it can go: before CommonMiddleware
#     CORS_ALLOWED_ORIGINS = ["https://app.example.com", "http://localhost:3000"]
#
# A browser running a page from another origin sends an Origin header (and, before a request that isn't
# simple, an OPTIONS "preflight" with Access-Control-Request-Method). CorsMiddleware answers the preflight
# itself and adds the Access-Control-Allow-* headers to responses for origins the settings allow, for URLs
# matching CORS_URLS_REGEX, as django-cors-headers does.

const CORS_DEFAULT_METHODS = ["DELETE", "GET", "OPTIONS", "PATCH", "POST", "PUT"]
const CORS_DEFAULT_HEADERS = ["accept", "authorization", "content-type", "user-agent", "x-csrftoken", "x-requested-with"]
const CORS_DEFAULTS = Dict{Symbol,Any}(:CORS_ALLOWED_ORIGINS => String[], :CORS_ALLOWED_ORIGIN_REGEXES => Any[],
                                       :CORS_ALLOW_ALL_ORIGINS => false, :CORS_URLS_REGEX => r"^.*$",
                                       :CORS_ALLOW_METHODS => CORS_DEFAULT_METHODS, :CORS_ALLOW_HEADERS => CORS_DEFAULT_HEADERS,
                                       :CORS_EXPOSE_HEADERS => String[], :CORS_PREFLIGHT_MAX_AGE => 86400,
                                       :CORS_ALLOW_CREDENTIALS => false, :CORS_ALLOW_PRIVATE_NETWORK => false)
declare_settings!((k => v for (k, v) in CORS_DEFAULTS)...)
cors_setting(k) = get(settings, k, CORS_DEFAULTS[k])

"""
`check_request_enabled` (sender `:cors`, with `request`): a receiver returning true allows the request's
origin even though the settings don't, as django-cors-headers' signal (for origins kept in the database).
"""
const check_request_enabled = Signal("check_request_enabled")

"An origin as compared: scheme://host[:port], lower case, without a default port."
function cors_origin_key(o::AbstractString)
    o == "null" && return "null"
    u = try URIs.URI(String(o)) catch; return lowercase(String(o)) end
    isempty(u.scheme) && return lowercase(String(o))
    port = isempty(u.port) || (u.scheme == "http" && u.port == "80") || (u.scheme == "https" && u.port == "443") ? "" : ":" * u.port
    lowercase(u.scheme * "://" * u.host) * port
end

"Whether the settings (or a `check_request_enabled` receiver) allow requests from `origin`."
function cors_origin_allowed(req, origin::AbstractString)
    cors_setting(:CORS_ALLOW_ALL_ORIGINS) === true && return true
    key = cors_origin_key(origin)
    any(o -> cors_origin_key(string(o)) == key, cors_setting(:CORS_ALLOWED_ORIGINS)) && return true
    origin != "null" && any(r -> occursin(r isa Regex ? r : Regex(string(r)), origin), cors_setting(:CORS_ALLOWED_ORIGIN_REGEXES)) && return true
    has_receivers(check_request_enabled, :cors) && any(p -> p.second === true, send(check_request_enabled, :cors; request = req))
end

"Whether CORS headers apply to this request's path (CORS_URLS_REGEX)."
cors_enabled_for(req) = (r = cors_setting(:CORS_URLS_REGEX); occursin(r isa Regex ? r : Regex(string(r)), req.path))

is_preflight(req) = req.method == "OPTIONS" && header(req, "access-control-request-method") !== nothing

"""
    CorsMiddleware

Cross-origin resource sharing, as django-cors-headers: preflight requests from allowed origins get a 200
with the allowed methods and headers (CORS_ALLOW_METHODS, CORS_ALLOW_HEADERS, CORS_PREFLIGHT_MAX_AGE), and
other responses `Access-Control-Allow-Origin` (`*` with CORS_ALLOW_ALL_ORIGINS and no credentials, else the
origin), `Access-Control-Allow-Credentials` (CORS_ALLOW_CREDENTIALS) and `Access-Control-Expose-Headers`
(CORS_EXPOSE_HEADERS). Responses vary on Origin. CORS_ALLOW_PRIVATE_NETWORK answers Chrome's private
network access preflights. Put it before CommonMiddleware (and anything else that may answer first).
"""
CorsMiddleware(get_response) = function (req::Request)
    enabled = cors_enabled_for(req)
    if enabled && is_preflight(req)
        r = HttpResponse(""; status = 200)
        setheader!(r, "Content-Length", "0")
        return cors_headers!(r, req)
    end
    r = get_response(req)
    enabled ? cors_headers!(r, req) : r
end

function cors_headers!(r, req)
    patch_vary_headers!(r, ("origin",))
    origin = header(req, "origin")
    origin === nothing && return r
    cors_origin_allowed(req, origin) || return r
    creds = cors_setting(:CORS_ALLOW_CREDENTIALS) === true
    setheader!(r, "Access-Control-Allow-Origin", cors_setting(:CORS_ALLOW_ALL_ORIGINS) === true && !creds ? "*" : origin)
    creds && setheader!(r, "Access-Control-Allow-Credentials", "true")
    ex = cors_setting(:CORS_EXPOSE_HEADERS)
    isempty(ex) || setheader!(r, "Access-Control-Expose-Headers", join(ex, ", "))
    if is_preflight(req)
        setheader!(r, "Access-Control-Allow-Headers", join(cors_setting(:CORS_ALLOW_HEADERS), ", "))
        setheader!(r, "Access-Control-Allow-Methods", join(cors_setting(:CORS_ALLOW_METHODS), ", "))
        age = cors_setting(:CORS_PREFLIGHT_MAX_AGE)
        age isa Integer && age > 0 && setheader!(r, "Access-Control-Max-Age", string(age))
    end
    cors_setting(:CORS_ALLOW_PRIVATE_NETWORK) === true && header(req, "access-control-request-private-network") == "true" &&
        setheader!(r, "Access-Control-Allow-Private-Network", "true")
    r
end

"The CORS settings' system checks (django-cors-headers' corsheaders.E001-E014): `(level, message, id, hint)` tuples."
function cors_check_issues()
    out = Tuple{Symbol,String,String,Union{Nothing,String}}[]
    CorsMiddleware in get(settings, :MIDDLEWARE, Any[]) || return out
    err(msg, id) = push!(out, (:error, msg, id, nothing))
    all(h -> h isa AbstractString, cors_setting(:CORS_ALLOW_HEADERS)) || err("CORS_ALLOW_HEADERS should be a sequence of strings.", "corsheaders.E001")
    all(h -> h isa AbstractString, cors_setting(:CORS_ALLOW_METHODS)) || err("CORS_ALLOW_METHODS should be a sequence of strings.", "corsheaders.E002")
    cors_setting(:CORS_ALLOW_CREDENTIALS) isa Bool || err("CORS_ALLOW_CREDENTIALS should be a bool.", "corsheaders.E003")
    a = cors_setting(:CORS_PREFLIGHT_MAX_AGE)
    a isa Integer && a >= 0 || err("CORS_PREFLIGHT_MAX_AGE should be an integer greater than or equal to zero.", "corsheaders.E004")
    cors_setting(:CORS_ALLOW_ALL_ORIGINS) isa Bool || err("CORS_ALLOW_ALL_ORIGINS should be a bool.", "corsheaders.E005")
    for o in cors_setting(:CORS_ALLOWED_ORIGINS)
        o isa AbstractString || (err("CORS_ALLOWED_ORIGINS should be a sequence of strings.", "corsheaders.E006"); break)
        o == "null" && continue
        u = try URIs.URI(String(o)) catch; nothing end
        if u === nothing || isempty(u.scheme) || isempty(u.host)
            err("Origin $(repr(o)) in CORS_ALLOWED_ORIGINS is missing scheme or netloc", "corsheaders.E013")
        elseif !isempty(u.path) && u.path != "/" || !isempty(u.query) || !isempty(u.fragment)
            err("Origin $(repr(o)) in CORS_ALLOWED_ORIGINS should not have path", "corsheaders.E014")
        end
    end
    all(r -> r isa Regex || r isa AbstractString, cors_setting(:CORS_ALLOWED_ORIGIN_REGEXES)) ||
        err("CORS_ALLOWED_ORIGIN_REGEXES should be a sequence of strings and/or compiled regexes.", "corsheaders.E007")
    ex = cors_setting(:CORS_EXPOSE_HEADERS)
    ex isa AbstractVector && all(h -> h isa AbstractString, ex) || err("CORS_EXPOSE_HEADERS should be a sequence of strings.", "corsheaders.E008")
    r = cors_setting(:CORS_URLS_REGEX)
    r isa Regex || r isa AbstractString || err("CORS_URLS_REGEX should be a string or regex.", "corsheaders.E009")
    cors_setting(:CORS_ALLOW_PRIVATE_NETWORK) isa Bool || err("CORS_ALLOW_PRIVATE_NETWORK should be a bool.", "corsheaders.E015")
    out
end
