# Getting embeds (Wagtail's wagtail.embeds.embeds and format) and showing them: rich text's media embeds and {% embed %}.

"The hash an embed is kept under: MD5 of the URL, and the sizes asked for (Wagtail's get_embed_hash)."
function get_embed_hash(url, max_width = nothing, max_height = nothing)
    s = string(url)
    max_width === nothing || (s *= "\n" * string(max_width))
    max_height === nothing || (s *= "\n" * string(max_height))
    Juango.md5_hex(Vector{UInt8}(codeunits(s)))
end

"The embed of the first finder that takes the URL (Wagtail's get_finder_for_embed), else EmbedUnsupportedProviderException."
function get_finder_for_embed(url, max_width = nothing, max_height = nothing)
    for f in embed_finders()
        finder_accept(f, url) && return find_embed(f, url; max_width = max_width, max_height = max_height)
    end
    throw(EmbedUnsupportedProviderException())
end

embed_int(v) = v isa Integer ? Int(v) : v isa AbstractFloat && isinteger(v) ? Int(v) : v isa AbstractString ? tryparse(Int, strip(v)) : nothing

"""
    get_embed(url; max_width = nothing, max_height = nothing) -> Embed

The embed of a URL (Wagtail's get_embed): the one kept in the Embed table (unless its `cache_until` has passed), else
the finders' (finders.jl), kept for next time. Throws an EmbedException when no finder gets it.
"""
function get_embed(url::AbstractString; max_width = nothing, max_height = nothing)
    h = get_embed_hash(url, max_width, max_height)
    kept = first(filter(Juango.exclude(objects(Embed); cache_until__lte = timezone_now()); hash = h))
    kept === nothing || return kept
    d = Dict{String,Any}(string(k) => v for (k, v) in pairs(get_finder_for_embed(url, max_width, max_height)))
    d["width"] = embed_int(get(d, "width", nothing))
    d["height"] = embed_int(get(d, "height", nothing))
    (get(d, "html", nothing) === nothing || isempty(string(d["html"]))) && (d["html"] = "")
    (get(d, "thumbnail_url", nothing) === nothing || isempty(string(d["thumbnail_url"]))) && (d["thumbnail_url"] = "")
    e = something(first(filter(objects(Embed); hash = h)), Embed(; hash = h))
    e.url = string(url)
    e.max_width = max_width === nothing ? nothing : Int(max_width)
    for k in ("type", "html", "title", "author_name", "provider_name", "thumbnail_url")
        haskey(d, k) && setproperty!(e, Symbol(k), string(something(d[k], "")))
    end
    e.width, e.height = d["width"], d["height"]
    e.cache_until = get(d, "cache_until", nothing)
    save!(e)
    e
end

"""
    embed_to_frontend_html(url; max_width = nothing, max_height = nothing) -> String

A URL's embed as the site shows it (Wagtail's embed_to_frontend_html): `cms/embeds/embed_frontend.html` (its HTML in a
`<div>`, a ratio-keeping box when `WAGTAILEMBEDS_RESPONSIVE_HTML`); "" when it can't be found (a failed embed doesn't
break the page).
"""
function embed_to_frontend_html(url; max_width = nothing, max_height = nothing)
    try
        e = get_embed(string(url); max_width = max_width, max_height = max_height)
        string(Juango.render_to_string("cms/embeds/embed_frontend.html", Dict{String,Any}("embed" => e)))
    catch err
        err isa EmbedException || rethrow()
        ""
    end
end

"""
Rich text's `<embed embedtype="media" url="..."/>` (Wagtail's MediaEmbedHandler): the embed's HTML while the
"cmsembeds" app is installed, else nothing (as Wagtail's without wagtail.embeds).
"""
media_embed_handler(attrs_list) = String[media_embed_html(a) for a in attrs_list]
media_embed_html(a) = Juango.is_installed("cmsembeds") ? embed_to_frontend_html(get(a, "url", "")) : ""

"`{% embed url max_width %}` (Wagtail's wagtailembeds_tags `embed`): the embed's HTML as the provider gave it, \"\" when it can't be found."
function embed_tag(url, max_width = nothing; kw...)
    try
        SafeString(get_embed(string(url); max_width = get(kw, :max_width, max_width)).html)
    catch err
        err isa EmbedException || rethrow()
        ""
    end
end

"The template library `wagtailembeds_tags`: `{% embed url %}`."
function cms_embeds_tag_library()
    lib = Juango.TagLibrary("wagtailembeds_tags")
    Juango.simple_tag!(embed_tag, lib, "embed")
    lib
end
