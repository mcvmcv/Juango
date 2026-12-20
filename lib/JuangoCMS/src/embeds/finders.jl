# The embed finders (Wagtail's wagtail.embeds.finders): what gets an embed for a URL. `WAGTAILEMBEDS_FINDERS` lists them,
# each a finder or a Dict with "class" (a finder type, or "oembed") and its options; the default is one oEmbed finder
# of every provider Wagtail knows (oembed_providers.jl):
#
#     WAGTAILEMBEDS_FINDERS = [Dict("class" => "oembed", "providers" => [JuangoCMS.OEMBED_YOUTUBE, JuangoCMS.OEMBED_VIMEO],
#                                   "options" => Dict("scheme" => "https")), MyFinder()]
#
# A finder of your own subtypes EmbedFinder with `finder_accept(f, url)` and `find_embed(f, url; max_width, max_height)`,
# which gives a Dict of the Embed's fields ("type", "html", "title", ... "cache_until") or throws an EmbedException.

"An embed finder (Wagtail's EmbedFinder): `finder_accept(f, url)`, `find_embed(f, url; max_width, max_height)`."
abstract type EmbedFinder end
finder_accept(::EmbedFinder, url) = false
find_embed(f::EmbedFinder, url; max_width = nothing, max_height = nothing) = throw(EmbedNotFoundException())

"""
    OEmbedFinder(; providers = OEMBED_PROVIDERS, options = Dict())

Asks a URL's oEmbed provider for its embed (Wagtail's OEmbedFinder): the first provider with a URL pattern that matches
is asked at its endpoint (`?url=&format=json&maxwidth=&maxheight=` and the `options`); a photo becomes an `<img>`, a
`cache_age` the time the embed may be kept.
"""
struct OEmbedFinder <: EmbedFinder
    endpoints::Vector{Pair{String,Vector{Regex}}}
    options::Dict{String,Any}
end
function OEmbedFinder(; providers = nothing, options = nothing)
    eps = Pair{String,Vector{Regex}}[]
    for p in something(providers, OEMBED_PROVIDERS)
        ep, urls = p isa AbstractDict ? (string(p["endpoint"]), p["urls"]) : (string(p.endpoint), p.urls)
        push!(eps, replace(ep, "{format}" => "json") => Regex[u isa Regex ? u : Regex(string(u)) for u in urls])
    end
    OEmbedFinder(eps, options === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(options)))
end
"The endpoint of the provider whose pattern matches the URL (from its start, as Python's re.match), or nothing."
function oembed_endpoint(f::OEmbedFinder, url)
    for (ep, pats) in f.endpoints, p in pats
        m = match(p, url)
        m !== nothing && m.offset == 1 && return ep
    end
    nothing
end
finder_accept(f::OEmbedFinder, url) = oembed_endpoint(f, string(url)) !== nothing

"""
`(url, headers[, unredirected]) -> (status, body)`: Juango's HTTP client (redirects followed, a 10 s timeout); an error
for a failed connection. The `unredirected` headers (an access token) go to `url` only, not to where it redirects (as
urllib's `add_unredirected_header`).
"""
function default_oembed_http(url, headers, unredirected = Pair{String,String}[])
    hs = vcat(Pair{String,String}[string(k) => string(v) for (k, v) in headers], Pair{String,String}[string(k) => string(v) for (k, v) in unredirected])
    r = Juango.HTTP.request("GET", url, hs; status_exception = false, retry = false, connect_timeout = 10, request_timeout = 10,
                            redirect = isempty(unredirected))
    status = Int(r.status)
    if !isempty(unredirected) && status in (301, 302, 303, 307, 308)
        loc = Juango.HTTP.header(r.headers, "Location", "")
        isempty(loc) || return default_oembed_http(string(Juango.URIs.resolvereference(Juango.URIs.URI(url), Juango.URIs.URI(loc))), headers)
    end
    (status, String(copy(r.body)))
end
"""
The HTTP client the embed finders ask providers with: `(url, headers) -> (status, body)`, and `(url, headers,
unredirected)` for the Facebook and Instagram finders' access token (tests replace it).
"""
const OEMBED_HTTP = Ref{Any}(default_oembed_http)

function find_embed(f::OEmbedFinder, url; max_width = nothing, max_height = nothing)
    url = string(url)
    ep = oembed_endpoint(f, url)
    ep === nothing && throw(EmbedNotFoundException())
    params = Pair{String,String}[string(k) => string(v) for (k, v) in sort!(collect(f.options); by = first)]
    filter!(p -> !(p.first in ("url", "format")), params)
    push!(params, "url" => url, "format" => "json")
    (max_width === nothing || max_width == 0) || push!(params, "maxwidth" => string(max_width))
    (max_height === nothing || max_height == 0) || push!(params, "maxheight" => string(max_height))
    full = ep * (occursin('?', ep) ? "&" : "?") * join((Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in params), "&")
    oembed = try
        status, body = OEMBED_HTTP[](full, ["User-agent" => "Mozilla/5.0"])
        200 <= status < 400 || throw(EmbedNotFoundException("Request failed: $status"))
        Juango.JSON.parse(body)
    catch e
        e isa InterruptException && rethrow()
        e isa EmbedException && rethrow()
        throw(EmbedNotFoundException("Request failed: " * sprint(showerror, e)))
    end
    oembed isa AbstractDict || throw(EmbedNotFoundException("Not an oEmbed response"))
    haskey(oembed, "type") || throw(EmbedNotFoundException("Missing 'type' in response"))
    str(k) = (v = get(oembed, k, nothing); v === nothing ? "" : string(v))
    html = oembed["type"] == "photo" ? "<img src=\"" * Juango.escape_html(str("url")) * "\" alt=\"\">" : get(oembed, "html", nothing)
    result = Dict{String,Any}("title" => str("title"), "author_name" => str("author_name"), "provider_name" => str("provider_name"),
                              "type" => string(oembed["type"]), "thumbnail_url" => get(oembed, "thumbnail_url", nothing),
                              "width" => get(oembed, "width", nothing), "height" => get(oembed, "height", nothing), "html" => html)
    age = get(oembed, "cache_age", nothing)
    secs = age isa Integer ? age : age isa Real ? floor(Int, age) : age isa AbstractString ? tryparse(Int, age) : nothing
    secs === nothing || (result["cache_until"] = timezone_now() + Dates.Second(secs))
    result
end

"""
    embed_finders() -> Vector

The finders of `WAGTAILEMBEDS_FINDERS` (Wagtail's get_finders), made from its Dicts: "class" "oembed" (or OEmbedFinder,
or a finder type), with the Dict's other keys as keyword arguments. Default: one OEmbedFinder.
"""
function embed_finders()
    conf = get(Juango.settings, :WAGTAILEMBEDS_FINDERS, nothing)
    conf === nothing && return Any[default_oembed_finder()]
    out = Any[]
    for c in conf
        if c isa AbstractDict
            d = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(c))
            cls = pop!(d, :class, "oembed")
            cls isa AbstractString && (cls = get(EMBED_FINDER_CLASSES, replace(cls, r"^wagtail\.embeds\.finders\." => ""), cls))
            cls isa Union{Type,Function} || throw(Juango.ImproperlyConfigured("WAGTAILEMBEDS_FINDERS: no finder \"$cls\""))
            push!(out, cls(; d...))
        else
            push!(out, c)
        end
    end
    out
end
const DEFAULT_OEMBED_FINDER = Ref{Any}(nothing)
default_oembed_finder() = (f = DEFAULT_OEMBED_FINDER[]; f === nothing ? (DEFAULT_OEMBED_FINDER[] = OEmbedFinder()) : f)

"The finders `WAGTAILEMBEDS_FINDERS` names by their Wagtail module (\"oembed\", or \"wagtail.embeds.finders.oembed\")."
const EMBED_FINDER_CLASSES = Dict{String,Any}()

# --- Embed.ly (Wagtail's wagtail.embeds.finders.embedly) -------------------------------------------------------------

"Embed.ly couldn't get the embed (Wagtail's EmbedlyException)."
struct EmbedlyException <: EmbedException
    msg::String
end
EmbedlyException() = EmbedlyException("")
"Embed.ly refused the API key (Wagtail's AccessDeniedEmbedlyException)."
struct AccessDeniedEmbedlyException <: EmbedException
    msg::String
end
AccessDeniedEmbedlyException() = AccessDeniedEmbedlyException("")

"""
    EmbedlyFinder(; key = nothing)

Asks Embed.ly's oEmbed API (`https://api.embed.ly/1/oembed`) for every URL, with the API `key` (Wagtail's EmbedlyFinder):

    WAGTAILEMBEDS_FINDERS = [Dict("class" => "embedly", "key" => "...")]

A refused key is an AccessDeniedEmbedlyException, an unknown URL an EmbedNotFoundException, another error an EmbedlyException.
"""
struct EmbedlyFinder <: EmbedFinder
    key::Union{Nothing,String}
end
EmbedlyFinder(; key = nothing) = EmbedlyFinder(key === nothing || key == "" ? nothing : string(key))
const EMBEDLY_ENDPOINT = "https://api.embed.ly/1/oembed"
"The finder's API key (Wagtail's `get_key`)."
embedly_key(f::EmbedlyFinder) = f.key
finder_accept(::EmbedlyFinder, url) = true             # (what Embed.ly supports isn't known: everything is tried)

"Embed.ly's answer as its Python client gives it: the JSON, or `error` and `error_code` for a failed request."
function embedly_oembed(key, url; max_width = nothing)
    params = Pair{String,String}["key" => something(key, ""), "url" => string(url)]
    max_width === nothing || push!(params, "maxwidth" => string(max_width))
    status, body = try
        OEMBED_HTTP[](EMBEDLY_ENDPOINT * "?" * Juango.urlencode(params), ["User-agent" => "Mozilla/5.0"])
    catch e
        e isa InterruptException && rethrow()
        throw(EmbedlyException("Request failed: " * sprint(showerror, e)))
    end
    status == 200 || return Dict{String,Any}("error" => true, "error_code" => status)
    j = try
        Juango.JSON.parse(body)
    catch
        nothing
    end
    j isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in j) : Dict{String,Any}("error" => true, "error_code" => status)
end

"An oEmbed answer as an embed's fields; a photo becomes an `<img>` (`provider` the provider name when it gives none)."
function oembed_result(oembed; provider = "", photo = true)
    s(k) = (v = get(oembed, k, nothing); v === nothing ? "" : string(v))
    html = photo && get(oembed, "type", nothing) == "photo" ? "<img src=\"" * Juango.escape_html(s("url")) * "\" alt=\"\">" : get(oembed, "html", nothing)
    Dict{String,Any}("title" => s("title"), "author_name" => s("author_name"),
                     "provider_name" => haskey(oembed, "provider_name") ? s("provider_name") : provider,
                     "type" => s("type"), "thumbnail_url" => get(oembed, "thumbnail_url", nothing),
                     "width" => get(oembed, "width", nothing), "height" => get(oembed, "height", nothing), "html" => html)
end

function find_embed(f::EmbedlyFinder, url; max_width = nothing, max_height = nothing, key = nothing)
    oembed = embedly_oembed(something(key, embedly_key(f), Some(nothing)), url; max_width = max_width)
    err = get(oembed, "error", false)
    if !(err === false || err === nothing)
        code = get(oembed, "error_code", nothing)
        code in (401, 403) && throw(AccessDeniedEmbedlyException())
        code == 404 && throw(EmbedNotFoundException())
        throw(EmbedlyException())
    end
    oembed_result(oembed)
end

# --- Facebook and Instagram (Wagtail's finders.facebook and finders.instagram): their oEmbed endpoints, with an app's token

"Facebook refused the app's token (Wagtail's AccessDeniedFacebookOEmbedException)."
struct AccessDeniedFacebookOEmbedException <: EmbedException
    msg::String
end
AccessDeniedFacebookOEmbedException() = AccessDeniedFacebookOEmbedException("")
"Instagram refused the app's token (Wagtail's AccessDeniedInstagramOEmbedException)."
struct AccessDeniedInstagramOEmbedException <: EmbedException
    msg::String
end
AccessDeniedInstagramOEmbedException() = AccessDeniedInstagramOEmbedException("")

const FACEBOOK_PROVIDERS = [
    (endpoint = "https://graph.facebook.com/v11.0/oembed_video",          # videos
     urls = Regex[r"^https://(?:www\.)?facebook\.com/.+?/videos/.+$", r"^https://(?:www\.)?facebook\.com/video\.php\?(?:v|id)=.+$",
                  r"^https://fb.watch/.+$"]),
    (endpoint = "https://graph.facebook.com/v11.0/oembed_post",           # posts
     urls = Regex[r"^https://(?:www\.)?facebook\.com/.+?/(?:posts|activity)/.+$", r"^https://(?:www\.)?facebook\.com/photo\.php\?fbid=.+$",
                  r"^https://(?:www\.)?facebook\.com/(?:photos|questions)/.+$", r"^https://(?:www\.)?facebook\.com/permalink\.php\?story_fbid=.+$",
                  r"^https://(?:www\.)?facebook\.com/media/set/?\?set=.+$", r"^https://(?:www\.)?facebook\.com/notes/.+?/.+?/.+$",
                  r"^https://(?:www\.)?facebook\.com/.+?/photos/.+$"]),
]
const INSTAGRAM_PROVIDER = (endpoint = "https://graph.facebook.com/v11.0/instagram_oembed",
                            urls = Regex[r"^https?://(?:www\.)?instagram\.com/p/.+$", r"^https?://(?:www\.)?instagram\.com/tv/.+$",
                                         r"^https?://(?:www\.)?instagram\.com/reel/.+$"])

"""
    FacebookOEmbedFinder(; app_id = nothing, app_secret = nothing, omitscript = false)
    InstagramOEmbedFinder(; app_id = nothing, app_secret = nothing, omitscript = false)

Facebook's and Instagram's oEmbed endpoints, asked with the app's token (`Authorization: Bearer <app_id>|<app_secret>`,
sent to the endpoint only, not where it redirects); `omitscript` asks for the HTML without its script (Wagtail's
FacebookOEmbedFinder and InstagramOEmbedFinder):

    WAGTAILEMBEDS_FINDERS = [Dict("class" => "facebook", "app_id" => "...", "app_secret" => "..."),
                             Dict("class" => "instagram", "app_id" => "...", "app_secret" => "..."),
                             Dict("class" => "oembed")]
"""
struct FacebookOEmbedFinder <: EmbedFinder
    oembed::OEmbedFinder
    app_id::Any
    app_secret::Any
    omitscript::Bool
end
FacebookOEmbedFinder(; omitscript = false, app_id = nothing, app_secret = nothing) =
    FacebookOEmbedFinder(OEmbedFinder(; providers = FACEBOOK_PROVIDERS), app_id, app_secret, omitscript === true)
"Instagram's oEmbed endpoint, asked with the app's token (see FacebookOEmbedFinder; Wagtail's InstagramOEmbedFinder)."
struct InstagramOEmbedFinder <: EmbedFinder
    oembed::OEmbedFinder
    app_id::Any
    app_secret::Any
    omitscript::Bool
end
InstagramOEmbedFinder(; omitscript = false, app_id = nothing, app_secret = nothing) =
    InstagramOEmbedFinder(OEmbedFinder(; providers = [INSTAGRAM_PROVIDER]), app_id, app_secret, omitscript === true)

const AuthenticatedOEmbedFinder = Union{FacebookOEmbedFinder,InstagramOEmbedFinder}
finder_accept(f::AuthenticatedOEmbedFinder, url) = finder_accept(f.oembed, url)
access_denied(::FacebookOEmbedFinder) = AccessDeniedFacebookOEmbedException()
access_denied(::InstagramOEmbedFinder) = AccessDeniedInstagramOEmbedException()

function find_embed(f::AuthenticatedOEmbedFinder, url; max_width = nothing, max_height = nothing)
    url = string(url)
    ep = oembed_endpoint(f.oembed, url)
    ep === nothing && throw(EmbedNotFoundException())
    params = Pair{String,String}["url" => url, "format" => "json"]
    (max_width === nothing || max_width == 0) || push!(params, "maxwidth" => string(max_width))
    (max_height === nothing || max_height == 0) || push!(params, "maxheight" => string(max_height))
    f.omitscript && push!(params, "omitscript" => "true")
    status, body = try
        OEMBED_HTTP[](ep * "?" * Juango.urlencode(params), Pair{String,String}[],
                      ["Authorization" => "Bearer $(something(f.app_id, "None"))|$(something(f.app_secret, "None"))"])
    catch e
        e isa InterruptException && rethrow()
        throw(EmbedNotFoundException("Request failed: " * sprint(showerror, e)))
    end
    status == 404 && throw(EmbedNotFoundException())
    status in (400, 401, 403) && throw(access_denied(f))
    200 <= status < 300 || throw(EmbedNotFoundException("Request failed: $status"))
    oembed = try
        Juango.JSON.parse(body)
    catch
        throw(EmbedNotFoundException("Not an oEmbed response"))
    end
    oembed isa AbstractDict || throw(EmbedNotFoundException("Not an oEmbed response"))
    f isa FacebookOEmbedFinder ? oembed_result(oembed; provider = "Facebook", photo = false) : oembed_result(oembed; provider = "Instagram")
end

merge!(EMBED_FINDER_CLASSES, Dict{String,Any}("oembed" => OEmbedFinder, "embedly" => EmbedlyFinder,
                                              "facebook" => FacebookOEmbedFinder, "instagram" => InstagramOEmbedFinder))
