# The sitemaps app, "cmssitemaps" (Wagtail's wagtail.contrib.sitemaps), on Juango's sitemaps framework
# (src/contrib/sitemaps.jl): a sitemap of a site's live, public pages, each page's entries from `get_sitemap_urls`, with
# the links to its translations (`<xhtml:link rel="alternate" hreflang=...>`) when WAGTAIL_I18N_ENABLED.
#
#     urlpatterns = [cms_sitemap_urls()..., cms_urls()...]                      # /sitemap.xml
#     sitemap_urls(Dict("pages" => cms_sitemap(), "posts" => Sitemap(...)))     # with other sections
#
# A page type adds entries of its own with a `get_sitemap_urls` method:
#
#     JuangoCMS.get_sitemap_urls(p::EventIndex, req) =
#         vcat(default_sitemap_urls(p, req), [(location = page_full_url(p, req) * "past/", lastmod = p.latest_revision_created_at)])

"""
    get_sitemap_urls(page, req) -> Vector

The sitemap's entries of a page (Wagtail's `Page.get_sitemap_urls`): `default_sitemap_urls`, its full URL and its
`lastmod` (when it was last published, else its latest revision's time), with its translations as `alternates` when the
sitemap links them. Define a method for a page type to add entries.
"""
get_sitemap_urls(@nospecialize(page), req = nothing) = default_sitemap_urls(page, req)
function default_sitemap_urls(@nospecialize(page), req = nothing)
    info = Dict{String,Any}("location" => page_full_url(page, req),
                            "lastmod" => something(page.last_published_at, page.latest_revision_created_at, Some(nothing)))
    # (the translations are entries of their own: here only links to them)
    ts = get(sitemap_cache(page), :_cms_sitemap_translations, Any[])
    length(ts) > 1 && (info["alternates"] = Any[Dict{String,Any}("location" => page_full_url(t, req), "lang_code" => t.locale.language_code) for t in ts])
    Any[info]
end

"(an instance's own cache, as the ORM's prefetches)"
sitemap_cache(@nospecialize(m)) = getfield(m, :_cache)::Dict{Symbol,Any}

"The site a sitemap is of (Wagtail's `get_wagtail_site`): the request's, else the default site, else a 404."
function sitemap_site(req)
    site = find_site(req)
    site === nothing && (site = default_site())
    site === nothing && throw(Http404("No site found for this request, and no default site is configured."))
    site
end

"""
    sitemap_pages(req; alternates = false) -> Vector

The pages of the request's site's sitemap (Wagtail's Sitemap.items): the site's live, public pages (with
WAGTAIL_I18N_ENABLED, its root page's translations' trees too), in tree order, as their own types; with `alternates`, each
holds its live, public translations for `default_sitemap_urls`.
"""
function sitemap_pages(req; alternates::Bool = false)
    root = root_page_of(sitemap_site(req))
    q = descendant_of_q(root; inclusive = true)
    if i18n_enabled()
        for t in get_translations(root)
            q = q | descendant_of_q(t; inclusive = true)
        end
    end
    pages = Any[specific(p) for p in order_by(public(live(filter(objects(Page), q))), "path")]
    alternates && attach_sitemap_translations!(pages)
    pages
end
"Each page's live, public translations (itself too), from one query (Wagtail's `prefetch_translated_objects`)."
function attach_sitemap_translations!(pages)
    isempty(pages) && return pages
    by_key = Dict{Any,Vector{Any}}()
    keys_ = unique(Any[p.translation_key for p in pages])
    for t in order_by(select_related(public(live(filter(objects(Page); translation_key__in = keys_))), :locale), "path")
        push!(get!(by_key, t.translation_key, Any[]), specific(t))
    end
    for p in pages
        sitemap_cache(p)[:_cms_sitemap_translations] = get(by_key, p.translation_key, Any[])
    end
    pages
end

"""
    cms_sitemap(; alternates = nothing) -> Sitemap

A section of the request's site's pages (Wagtail's Sitemap): their entries from `get_sitemap_urls`. `alternates`: link
each page's translations (by default with WAGTAIL_I18N_ENABLED).
"""
cms_sitemap(; alternates = nothing, kw...) =
    Juango.Sitemap(; items = req -> sitemap_pages(req; alternates = alternates === nothing ? i18n_enabled() : alternates),
                   urls = (p, req) -> get_sitemap_urls(p, req), kw...)

"""
    cms_sitemap_urls(sitemaps = Dict("wagtail" => cms_sitemap()); index = length(sitemaps) > 1)

The URL patterns of the sitemap (Wagtail's `views.sitemap` at sitemap.xml, and `views.index` with several sections),
as Juango's `sitemap_urls`.
"""
cms_sitemap_urls(sitemaps = Dict("wagtail" => cms_sitemap()); kw...) = Juango.sitemap_urls(sitemaps; kw...)

"JuangoCMS's sitemaps app (Wagtail's wagtail.contrib.sitemaps): no tables; install it as \"cmssitemaps\" next to \"cms\"."
const CMS_SITEMAPS_APP = App("cmssitemaps"; name = "juangocms.sitemaps", verbose_name = "Sitemaps", path = @__DIR__, requires = ["cms"])
