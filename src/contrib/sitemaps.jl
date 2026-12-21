# Sitemaps ---------------------------------------------------------------------------------------------------
#
#     posts = Sitemap(() -> filter(Post; published = true); lastmod = :updated, changefreq = "weekly", priority = 0.6)
#     pages = Sitemap(["home", "about"]; location = name -> reverse_url(name))
#     urlpatterns = [..., sitemap_urls(Dict("posts" => posts, "pages" => pages))...]
#
# `sitemap_urls` serves /sitemap.xml: a sitemap index pointing at /sitemap-<section>.xml when
# there are several sections, else the single urlset. A section with more than `limit`
# (50,000) URLs is split into pages (?p=2).

"""
    Sitemap(items; location=get_absolute_url, lastmod=nothing, changefreq=nothing, priority=nothing,
            protocol=nothing, limit=50_000, urls=nothing, i18n=false, languages=nothing, alternates=false,
            x_default=false, get_languages_for_item=nothing)

One section of a sitemap. `items` is a collection, a `QuerySet` or a function returning one (of the request, when it
takes one argument).
`location`, `lastmod`, `changefreq` and `priority` are each a value, a function of the item,
or a `Symbol` naming the item's field. Without a `location`, items that are strings are used
as URLs and other items need `get_absolute_url`. `location` gives a path (or absolute URL); paths are
made absolute with the request's host and `protocol` (default: the request's).
`urls`: instead of those, a function `(item, request)` giving the item's entries, each a NamedTuple or Dict with
`location` and optionally `lastmod`, `changefreq`, `priority` and `alternates` (each with `location` and `lang_code`:
an `<xhtml:link rel="alternate" hreflang=...>`, as Django's sitemap template has them).

`i18n = true` lists each item once per language (`languages`, default the codes in `LANGUAGES`, or
`get_languages_for_item(item)` for the item's own; `sitemap_languages(sitemap)` is the default), with `location` called
with that language active (`with_language`), so `reverse_url` gives `i18n_patterns` URLs. `alternates = true` adds an
`<xhtml:link rel="alternate" hreflang>` per language to each entry, and `x_default = true` one with `hreflang="x-default"`:
the `LANGUAGE_CODE` URL without its `/<code>/` prefix.
"""
Base.@kwdef struct Sitemap
    items::Any
    location::Any = nothing
    lastmod::Any = nothing
    changefreq::Any = nothing
    priority::Any = nothing
    protocol::Union{Nothing,String} = nothing
    limit::Int = 50_000
    urls::Any = nothing
    i18n::Bool = false
    languages::Any = nothing
    alternates::Bool = false
    x_default::Bool = false
    get_languages_for_item::Any = nothing
end
Sitemap(items; kw...) = Sitemap(; items = items, kw...)
"A copy of a sitemap with some options changed: `Sitemap(posts; i18n = true)`."
Sitemap(s::Sitemap; kw...) = Sitemap(; (k => getfield(s, k) for k in fieldnames(Sitemap))..., kw...)

item_value(f, item) = f === nothing ? nothing : f isa Symbol ? getproperty(item, f) : f isa Function ? f(item) : f
"The sitemap's items (its `items`, called with the request when it takes one)."
sitemap_base_items(s::Sitemap, req = nothing) =
    (x = s.items isa Function ? (req !== nothing && applicable(s.items, req) ? s.items(req) : s.items()) : s.items; x isa QuerySet ? x : collect(x))
"What a section's pages list: its items, or with `i18n` an `(item, lang_code)` for each item and language (Django's `_items`)."
function sitemap_items(s::Sitemap, req = nothing)
    items = sitemap_base_items(s, req)
    s.i18n || return items
    Any[(item, string(lang)) for item in items for lang in sitemap_item_languages(s, item)]
end
"The languages of an i18n sitemap (Django's `Sitemap._languages`): `languages`, else the codes in `LANGUAGES`."
sitemap_languages(s::Sitemap) = s.languages !== nothing ? collect(s.languages) : [string(first(l)) for l in settings.LANGUAGES]
"The languages an item is listed in (Django's `get_languages_for_item`)."
sitemap_item_languages(s::Sitemap, item) = s.get_languages_for_item === nothing ? sitemap_languages(s) : s.get_languages_for_item(item)
sitemap_count(items) = items isa QuerySet ? count(items) : length(items)
num_pages(s::Sitemap, items) = max(1, cld(sitemap_count(items), s.limit))

"A <lastmod> in a urlset: the date (Django's `date:\"Y-m-d\"`)."
w3c_day(x) = (d = x isa Date ? x : x isa TimeZones.ZonedDateTime ? Date(localtime(x)) : todatetime(x); d === nothing ? string(x) : Dates.format(Date(d), "yyyy-mm-dd"))
"W3C datetime for an index's <lastmod> (Django's `date:\"c\"`: an aware time keeps its offset, a naive one has none)."
w3c_date(z::TimeZones.ZonedDateTime) = Dates.format(DateTime(z), "yyyy-mm-ddTHH:MM:SS") * offset_string(z)
offset_string(z) = (m = round(Int, Dates.value(DateTime(z) - DateTime(TimeZones.astimezone(z, UTC_TZ))) / 60_000);
                    (m < 0 ? "-" : "+") * lpad(abs(m) ÷ 60, 2, '0') * ":" * lpad(abs(m) % 60, 2, '0'))
"W3C datetime for <lastmod>."
w3c_date(d::Date) = Dates.format(d, "yyyy-mm-dd")
w3c_date(d::DateTime) = Dates.format(d, "yyyy-mm-ddTHH:MM:SS")
w3c_date(x) = (d = todatetime(x); d === nothing ? string(x) : w3c_date(d))
utc_datetime(d::Date) = DateTime(d)
utc_datetime(d::DateTime) = d
utc_datetime(z::TimeZones.ZonedDateTime) = DateTime(TimeZones.astimezone(z, UTC_TZ))
utc_datetime(x) = todatetime(x)

absolute(req::Request, url::AbstractString, protocol) =
    occursin(r"^[a-z][a-z0-9+.-]*://"i, url) ? String(url) :
    something(protocol, is_secure(req) ? "https" : "http") * "://" * site_domain(req) * (startswith(url, "/") ? url : "/" * url)

"The `<url>` entries of one page of a section: (loc, lastmod, changefreq, priority, alternates) tuples."
function sitemap_entries(req::Request, s::Sitemap, items, page::Int)
    lo = (page - 1) * s.limit + 1
    hi = min(page * s.limit, sitemap_count(items))
    lo > hi && return NamedTuple[]
    slice = items isa QuerySet ? collect(items[lo:hi]) : items[lo:hi]
    s.urls === nothing || return NamedTuple[url_entry(req, s, u) for item in slice for u in s.urls(item, req)]
    s.i18n && return NamedTuple[i18n_entry(req, s, item, lang) for (item, lang) in slice]
    [(loc = absolute(req, string(something(item_value(something(s.location, get_absolute_url_or_error), item), "")), s.protocol),
      lastmod = item_value(s.lastmod, item), changefreq = item_value(s.changefreq, item), priority = item_value(s.priority, item),
      alternates = Any[], item = item)
     for item in slice]
end
sitemap_location(req, s::Sitemap, item) =
    absolute(req, string(something(item_value(something(s.location, get_absolute_url_or_error), item), "")), s.protocol)
"An i18n sitemap's entry: the item's location in `lang`, and its alternates (Django's `Sitemap._urls`)."
function i18n_entry(req, s::Sitemap, item, lang)
    loc_in(l) = with_language(() -> sitemap_location(req, s, item), l)
    alternates = Any[]
    if s.alternates
        langs = [string(l) for l in sitemap_item_languages(s, item)]
        append!(alternates, [(location = loc_in(l), lang_code = l) for l in langs])
        lc = string(settings.LANGUAGE_CODE)
        s.x_default && lc in langs && push!(alternates, (location = replace(loc_in(lc), "/$lc/" => "/"; count = 1), lang_code = "x-default"))
    end
    (loc = loc_in(lang), lastmod = item_value(s.lastmod, item), changefreq = item_value(s.changefreq, item),
     priority = item_value(s.priority, item), alternates = alternates, item = (item, lang))
end
url_field(u, k) = u isa AbstractDict ? get(u, string(k), get(u, k, nothing)) : (hasproperty(u, k) ? getproperty(u, k) : nothing)
"An entry of a `urls` function's: its location made absolute, as its alternates'."
url_entry(req, s::Sitemap, u) =
    (loc = absolute(req, string(url_field(u, :location)), s.protocol), lastmod = url_field(u, :lastmod),
     changefreq = url_field(u, :changefreq), priority = url_field(u, :priority),
     alternates = Any[(location = absolute(req, string(url_field(a, :location)), s.protocol), lang_code = string(url_field(a, :lang_code)))
                      for a in something(url_field(u, :alternates), Any[])])
function get_absolute_url_or_error(item)
    item isa AbstractString && return item                   # a list of URLs or paths
    u = absolute_url(item)
    u === nothing && throw(ImproperlyConfigured("give the Sitemap a location, or define get_absolute_url for $(typeof(item))"))
    u
end

xml_escape(s) = replace(string(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;", "'" => "&apos;")

function sitemap_response(xml, lastmod; content_type = "application/xml; charset=utf-8")
    r = HttpResponse(xml; content_type)
    setheader!(r, "X-Robots-Tag", "noindex, noodp, noarchive")
    lastmod === nothing || setheader!(r, "Last-Modified", Dates.format(lastmod, Dates.RFC1123Format) * " GMT")
    r
end

"The ?p= page (Django's messages: \"No page 'x'\" for one that isn't a number, \"Page 0 empty\" for one out of range)."
function page_param(req)
    raw = get(req.GET, "p", "1")
    p = tryparse(Int, raw)
    p === nothing && throw(Http404("No page '$raw'"))
    p < 1 && throw(Http404("Page $p empty"))
    p
end

"""
    sitemap_view(sitemaps; template_name = nothing, content_type = "application/xml; charset=utf-8")

A view for one sitemap urlset: all `sitemaps` (a Dict or Vector of `Sitemap`s), or the `section` in the URL. With a
`template_name` the urlset is that template rendered with `urlset` in the context, as Django's: one dictionary per entry
with `location`, `lastmod`, `changefreq`, `priority` (a string, `""` for none), `alternates` (each with `location` and
`lang_code`) and `item`.
"""
function sitemap_view(sitemaps; template_name = nothing, content_type = "application/xml; charset=utf-8")
    name_view!(function (req::Request; section = nothing, kw...)
        selected = section === nothing ? collect(values_of(sitemaps)) :
                   (haskey_of(sitemaps, section) ? [get_of(sitemaps, section)] : throw(Http404("No sitemap available for section: '$section'")))
        page = page_param(req)
        entries = NamedTuple[]
        for s in selected
            items = sitemap_items(s, req)
            page > num_pages(s, items) && (length(selected) == 1 ? throw(Http404("Page $page empty")) : continue)
            append!(entries, sitemap_entries(req, s, items, page))
        end
        mods = [utc_datetime(e.lastmod) for e in entries]
        lastmod = !isempty(mods) && all(!isnothing, mods) ? maximum(mods) : nothing
        if template_name !== nothing
            urlset = [Dict{String,Any}("location" => e.loc, "lastmod" => e.lastmod, "changefreq" => e.changefreq,
                                       "priority" => e.priority === nothing ? "" : string(e.priority),
                                       "alternates" => [Dict{String,Any}("location" => a.location, "lang_code" => a.lang_code) for a in e.alternates],
                                       "item" => get(e, :item, nothing)) for e in entries]
            return sitemap_response(render_to_string(template_name, Dict{String,Any}("urlset" => urlset); request = req), lastmod; content_type)
        end
        io = IOBuffer()
        print(io, """<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">\n""")
        for e in entries
            print(io, "<url><loc>", xml_escape(e.loc), "</loc>")
            e.lastmod === nothing || print(io, "<lastmod>", w3c_day(e.lastmod), "</lastmod>")
            e.changefreq === nothing || print(io, "<changefreq>", xml_escape(e.changefreq), "</changefreq>")
            e.priority === nothing || print(io, "<priority>", string(e.priority), "</priority>")
            for a in e.alternates
                print(io, "<xhtml:link rel=\"alternate\" hreflang=\"", xml_escape(a.lang_code), "\" href=\"", xml_escape(a.location), "\"/>")
            end
            print(io, "</url>\n")
        end
        print(io, "</urlset>\n")
        sitemap_response(take_string!(io), lastmod; content_type)
    end, "sitemap")
end

"""
A section's lastmod in the index (Django's `Sitemap.get_latest_lastmod`): a fixed `lastmod` itself; with a function (or
field) the latest of its items', or `nothing` when an item has none.
"""
function sitemap_latest_lastmod(s::Sitemap, req)
    s.lastmod === nothing && return nothing
    s.lastmod isa Union{Symbol,Function} || return s.lastmod
    base = sitemap_base_items(s, req)
    mods = Any[item_value(s.lastmod, x) for x in (base isa QuerySet ? collect(base) : base)]
    (isempty(mods) || any(isnothing, mods)) && return nothing
    mods[argmax(utc_datetime.(mods))]
end

"""
    sitemap_index_view(sitemaps; section_url = nothing, sitemap_url_name = nothing, template_name = nothing,
                       content_type = "application/xml; charset=utf-8")

A sitemap index view: one `<sitemap>` per section page, pointing at `section_url(section)`, or at the URL named
`sitemap_url_name` reversed with `section` (Django's), by default `sitemap-<section>.xml` next to the index's own URL.
With a `template_name` the index is that template rendered with `sitemaps` in the context: one dictionary per page with
`location` and `last_mod`. Each section's `last_mod` is `sitemap_latest_lastmod` (on every page of it), and when every
section has one the response's `Last-Modified` is the latest, as Django's.
"""
function sitemap_index_view(sitemaps; section_url = nothing, sitemap_url_name = nothing, template_name = nothing,
                            content_type = "application/xml; charset=utf-8")
    name_view!(function (req::Request; kw...)
        pages = Dict{String,Any}[]
        all_lastmod, latest = true, nothing          # (Last-Modified: the latest section lastmod, when every section has one)
        for (name, s) in sort(collect(pairs_of_sitemaps(sitemaps)); by = first)
            items = sitemap_items(s, req)
            url = section_url !== nothing ? section_url(name) : sitemap_url_name !== nothing ? reverse_url(sitemap_url_name; section = name) :
                  replace(req.path, r"[^/]*$" => "sitemap-$name.xml")
            loc = absolute(req, url, s.protocol)
            last_mod = sitemap_latest_lastmod(s, req)
            if all_lastmod
                last_mod === nothing ? (all_lastmod = false) :
                    (latest = latest === nothing ? utc_datetime(last_mod) : max(latest, utc_datetime(last_mod)))
            end
            for p in 1:num_pages(s, items)
                push!(pages, Dict{String,Any}("location" => p == 1 ? loc : "$loc?p=$p", "last_mod" => last_mod))
            end
        end
        header = all_lastmod ? latest : nothing
        if template_name !== nothing
            return sitemap_response(render_to_string(template_name, Dict{String,Any}("sitemaps" => pages); request = req), header; content_type)
        end
        io = IOBuffer()
        print(io, """<?xml version="1.0" encoding="UTF-8"?>\n<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n""")
        for pg in pages
            print(io, "<sitemap><loc>", xml_escape(pg["location"]), "</loc>")
            pg["last_mod"] === nothing || print(io, "<lastmod>", w3c_date(pg["last_mod"]), "</lastmod>")
            print(io, "</sitemap>\n")
        end
        print(io, "</sitemapindex>\n")
        sitemap_response(take_string!(io), header; content_type)
    end, "sitemap_index")
end

values_of(d::AbstractDict) = values(d)
values_of(v) = v
haskey_of(d::AbstractDict, k) = haskey(d, string(k))
haskey_of(v, k) = false
get_of(d::AbstractDict, k) = d[string(k)]
pairs_of_sitemaps(d::AbstractDict) = [string(k) => v for (k, v) in d]
pairs_of_sitemaps(v) = ["$i" => s for (i, s) in enumerate(v)]

"""
    sitemap_urls(sitemaps; index = length(sitemaps) > 1, template_name = nothing, index_template_name = nothing,
                 content_type = "application/xml; charset=utf-8")

URL patterns for `sitemap.xml` (an index of the sections, or with one section its urlset)
and `sitemap-<section>.xml`. Splice them into urlpatterns: `[..., sitemap_urls(maps)...]`. `template_name` and
`index_template_name` render the urlsets and the index with templates of your own (see `sitemap_view`).
"""
function sitemap_urls(sitemaps::AbstractDict; index = length(sitemaps) > 1, template_name = nothing, index_template_name = nothing,
                      content_type = "application/xml; charset=utf-8")
    d = Dict{String,Sitemap}(string(k) => v for (k, v) in sitemaps)
    section = sitemap_view(d; template_name, content_type)
    [path("sitemap.xml", index ? sitemap_index_view(d; template_name = index_template_name, content_type) : section; name = "sitemap"),
     path("sitemap-<str:section>.xml", section; name = "sitemap_section")]
end
