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

"`(url, headers) -> (status, body)`: Juango's HTTP client (redirects followed, a 10 s timeout); an error for a failed connection."
function default_oembed_http(url, headers)
    r = Juango.HTTP.request("GET", url, headers; status_exception = false, retry = false, connect_timeout = 10, request_timeout = 10)
    (Int(r.status), String(copy(r.body)))
end
"The HTTP client the oEmbed finder asks providers with: `(url, headers) -> (status, body)` (tests replace it)."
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
            cls in ("oembed", "wagtail.embeds.finders.oembed") && (cls = OEmbedFinder)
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
