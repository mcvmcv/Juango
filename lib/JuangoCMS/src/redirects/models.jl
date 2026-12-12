# Redirects (Wagtail's wagtail.contrib.redirects): old paths that answer with a redirect to a page or a URL, when
# nothing else answers them (RedirectMiddleware, middleware.jl). An app of its own, "cmsredirects" (Wagtail's
# wagtailredirects), with its own table and migrations (redirects/migrations/):
#
#     configure!(INSTALLED_APPS = [..., "cms", "cmsredirects"], MIDDLEWARE = [..., RedirectMiddleware])
#
#     JuangoCMS.add_redirect("/old-news", page)                                # 301 to the page's URL
#     JuangoCMS.add_redirect("/promo?utm=x", "https://example.com/"; is_permanent = false, site = site)
#
# Moving a page or changing its slug adds redirects from its old URLs (and its descendants'), signal_handlers.jl.

"""
A redirect from `old_path` (normalised by `normalise_path`) on `site` (or every site, when it's `nothing`) to
`redirect_page` (at `redirect_page_route_path` below it), or to `redirect_link` (Wagtail's Redirect).
`is_permanent` answers 301, else 302. `r.link` is where it goes.
"""
@model struct Redirect
    old_path = CharField(max_length = 255, db_index = true, verbose_name = "redirect from")
    site = ForeignKey(Site; null = true, blank = true, related_name = :redirects, on_delete = :CASCADE, verbose_name = "site")
    is_permanent = BooleanField(default = true, verbose_name = "permanent",
                                help_text = "Recommended. Permanent redirects ensure search engines forget the old page (the 'Redirect from') and index the new page instead.")
    redirect_page = ForeignKey(Page; null = true, blank = true, on_delete = :CASCADE, verbose_name = "redirect to a page")
    redirect_page_route_path = CharField(max_length = 255, blank = true, verbose_name = "target page route",
                                         help_text = "Optionally specify a route on the target page to redirect to. Leave blank to redirect to the default page route.")
    redirect_link = URLField(max_length = 255, blank = true, verbose_name = "redirect to any URL")
    automatically_created = BooleanField(default = false, editable = false, verbose_name = "automatically created")
    created_at = DateTimeField(auto_now_add = true, null = true, verbose_name = "created at")
    Meta(table = "cmsredirects_redirect", app_label = "cmsredirects", verbose_name = "redirect", verbose_name_plural = "redirects",
         unique_together = [(:old_path, :site)])
end
Base.show(io::IO, r::Redirect) = print(io, r.old_path)
Juango.tattr(r::Redirect, ::Val{:title}) = r.old_path
Juango.tattr(r::Redirect, ::Val{:link}) = redirect_link_url(r)
Juango.tattr(r::Redirect, ::Val{:get_is_permanent_display}) = is_permanent_display(r)

"\"permanent\" or \"temporary\" (Wagtail's `get_is_permanent_display`)."
is_permanent_display(r::Redirect) = r.is_permanent ? gettext("permanent") : gettext("temporary")

"""
    resolve_subpage(page, route_path) -> Bool

Whether the page answers `route_path` below its URL ("/archive/2024/"): Wagtail's routable pages' `resolve_subpage`.
A page type that routes paths of its own (`route`) can say so with a method; the default is false.
"""
resolve_subpage(@nospecialize(page), route_path::AbstractString) = false

"""
    page_route_paths(page) -> Vector{String}

The paths below its URL a page answers at (Wagtail's `get_route_paths`, default `["/"]`): moving the page adds a
redirect from each. Define a method for a page type that routes paths of its own.
"""
page_route_paths(@nospecialize(page)) = ["/"]

"""
    redirect_link_url(r) -> String or nothing

Where the redirect goes (Wagtail's `link`): its page's URL (with the route path, when the page answers it), else its
link, else nothing (the redirect isn't followed).
"""
function redirect_link_url(r::Redirect)
    p = r.redirect_page                     # (read even when there's none: the listing select_related's it)
    if p !== nothing
        page = specific(p)
        base_url = page_url(page)
        (isempty(r.redirect_page_route_path) || base_url === nothing) && return base_url
        resolve_subpage(page, r.redirect_page_route_path) || return base_url
        return rstrip(base_url, '/') * r.redirect_page_route_path
    end
    isempty(something(r.redirect_link, "")) ? nothing : r.redirect_link
end

"The URLs the redirect answers (Wagtail's `old_links`): its site's root URL and its path, or every site's."
function redirect_old_links(r::Redirect, root_paths = nothing)
    r.site_id === nothing || return Set([site_root_url(r.site) * r.old_path])
    Set(rp[3] * r.old_path for rp in something(root_paths, site_root_paths()))
end

"""
    get_for_site(site = nothing) -> QuerySet

The redirects that apply on `site`: its own and those for every site (all of them without a site).
"""
get_for_site(site = nothing) = site === nothing ? objects(Redirect) : filter(objects(Redirect), Q(site = site.id) | Q(site__isnull = true))

"""
    add_redirect(old_path, redirect_to = nothing; is_permanent = true, page_route_path = nothing, site = nothing,
                 automatically_created = false) -> Redirect

Make and save a redirect (Wagtail's `Redirect.add_redirect`): from `old_path` (normalised) to a page (at
`page_route_path` below it) or a URL, on `site` or every site.
"""
function add_redirect(old_path, redirect_to = nothing, is_permanent::Bool = true; page_route_path = nothing, site = nothing,
                      automatically_created::Bool = false)
    r = Redirect(; old_path = normalise_path(old_path), site_id = site === nothing ? nothing : site.id,
                 is_permanent = is_permanent, automatically_created = automatically_created)
    if redirect_to isa Model && is_page(redirect_to)
        r.redirect_page_id = redirect_to.id
        page_route_path isa AbstractString && (r.redirect_page_route_path = normalise_page_route_path(page_route_path))
    elseif redirect_to isa AbstractString
        r.redirect_link = redirect_to
    end
    save!(r)
    r
end

"""
The parts of a URL as Python's `urlparse` splits them: (scheme, netloc, path, params, query, fragment). Enough for
paths written by people, rubbish included (it never fails).
"""
function split_url(url::AbstractString)
    s = String(url)
    frag = ""
    (i = findfirst('#', s)) === nothing || ((s, frag) = (s[1:prevind(s, i)], s[nextind(s, i):end]))
    scheme = ""
    m = match(r"^([A-Za-z][A-Za-z0-9+\-.]*):", s)
    m === nothing || ((scheme, s) = (lowercase(m[1]), s[ncodeunits(m.match)+1:end]))
    netloc = ""
    if startswith(s, "//")
        rest = s[3:end]
        j = findfirst(c -> c in ('/', '?', '#'), rest)
        netloc, s = j === nothing ? (rest, "") : (rest[1:prevind(rest, j)], rest[j:end])
    end
    query = ""
    (i = findfirst('?', s)) === nothing || ((s, query) = (s[1:prevind(s, i)], s[nextind(s, i):end]))
    # (the parameters of the last path segment: after the first ";" past the last "/")
    params = ""
    slash = findlast('/', s)
    semi = slash === nothing ? findfirst(';', s) : findnext(';', s, slash)
    semi === nothing || ((s, params) = (s[1:prevind(s, semi)], s[nextind(s, semi):end]))
    (scheme, netloc, s, params, query, frag)
end

"""
    normalise_path(url; decode_unicode = true) -> String

A path for storing or finding a redirect (Wagtail's `Redirect.normalise_path`): without the scheme, host and fragment,
with a leading slash and no trailing one, its parameters and query string sorted, and percent-encoded UTF-8 decoded
(unless `decode_unicode = false`). Paths that normalise to the same value are the same redirect.
"""
function normalise_path(url::AbstractString; decode_unicode::Bool = true)
    _, _, path, params, query, _ = split_url(strip(url))
    startswith(path, "/") || (path = "/" * path)
    endswith(path, "/") && length(path) > 1 && (path = chop(path))
    params = join(sort!(split(params, ';')), ';')
    query = join(sort!(split(query, '&')), '&')
    isempty(params) || (path = path * ";" * params)
    isempty(query) || (path = path * "?" * query)
    decode_unicode ? Juango.uri_to_iri(path) : String(path)
end

"""
    normalise_page_route_path(url) -> String

A route below a page's URL (Wagtail's): its path with a leading slash; "" for none or "/". A trailing slash is kept.
"""
function normalise_page_route_path(url::AbstractString)
    u = strip(url)
    isempty(u) && return ""
    path = split_url(u)[3]
    path == "/" && return ""
    startswith(path, "/") ? String(path) : "/" * path
end

function Juango.clean(r::Redirect)
    r.old_path = normalise_path(something(r.old_path, ""))
    r.redirect_page_route_path = r.redirect_page_id === nothing ? "" : normalise_page_route_path(something(r.redirect_page_route_path, ""))
    nothing
end

"""
The redirects' permission policy (Wagtail's `policy_registry.get_by_type(Redirect)`): Juango's model permissions
(`cmsredirects.add_redirect`, `change_redirect`, `delete_redirect`).
"""
redirect_permission_policy() = ModelPermissionPolicy(Redirect)
