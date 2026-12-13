# Routable pages (Wagtail's wagtail.contrib.routable_page): page types that answer URLs below their own with views of
# their own. A page type declares its routes, Juango's path()/re_path() patterns whose views are handlers
# `(page, request, args...; kwargs...) -> response`:
#
#     archive_by_year(page, req, year) = HttpResponse("ARCHIVE BY YEAR: $year")
#     archive_by_title(page, req; title) = JuangoCMS.routable_render(page, req; context_overrides = Dict("title" => title))
#     JuangoCMS.routable_routes(::Type{BlogIndex}) = Any[
#         re_path(raw"^archive/year/(\d+)/$", archive_by_year),                  # (named "archive_by_year", the handler's name)
#         Juango.path("archive/title/<slug:title>/", archive_by_title; name = "by_title"),
#     ]
#
# The routes are tried in order, then `index_route` at "" (the page's own URL, rendered as usual); a route at "" or
# r"^$" overrides it. `reverse_subpage(page, name)` and `{% routablepageurl page "name" ... %}` (cms_routablepage_tags)
# give a route's URL, `resolve_subpage(page, path)` its handler.

"""
    routable_routes(T) -> Vector or nothing

The routes of a routable page type (Wagtail's `@path`/`@re_path` decorated methods): `Juango.path(route, handler)` and
`re_path(regex, handler)` patterns, tried in order, a pattern without `name` named after its handler. Handlers are
called `handler(page, request, args...; kwargs...)` (path parameters and re_path's named groups as keyword arguments,
re_path's unnamed groups as positional ones) and return a response. Nothing (the default) for a page type that isn't
routable. A method for an abstract type makes its subtypes routable.
"""
routable_routes(@nospecialize(T)) = nothing

"Whether a page type declares routes (`routable_routes`): Wagtail's `issubclass(T, RoutablePageMixin)`."
is_routable_page_model(@nospecialize(T)) = routable_routes(T) !== nothing
"Whether a page's type is routable (`routable_routes`)."
is_routable_page(@nospecialize(page)) = page isa Model && is_routable_page_model(typeof(page))

"""
    index_route(page, request, args...; kwargs...)

A routable page's default route, at its own URL (Wagtail's `RoutablePageMixin.index_route`): its template with its
context, as a page that isn't routable is served.
"""
index_route(@nospecialize(page), req, args...; kwargs...) =
    TemplateResponse(req, page_template(page, req), get_context(page, req, args...; kwargs...))

"""
    routable_render(page, request, args...; template = nothing, context_overrides = nothing, kwargs...)

What serving the page does, for a route's handler (Wagtail's `RoutablePageMixin.render`): `template` (else the page's
template) rendered with `get_context(page, request, args...; kwargs...)`, updated with `context_overrides` (a Dict).
"""
function routable_render(@nospecialize(page), req, args...; template = nothing, context_overrides = nothing, kwargs...)
    t = template === nothing ? page_template(page, req) : template
    ctx = get_context(page, req, args...; kwargs...)
    if context_overrides !== nothing
        for (k, v) in pairs(context_overrides)
            ctx[string(k)] = v
        end
    end
    TemplateResponse(req, t, ctx)
end

# (a pattern without a name is named after its handler, as Wagtail's routes after their methods)
function named_subpage_pattern(@nospecialize(p))
    p isa Juango.URLPattern || throw(ArgumentError("routable_routes must give path() or re_path() patterns, not $(typeof(p))"))
    (p.name !== nothing || !(p.view isa Function)) && return p
    Juango.URLPattern(p.route, p.regex, p.params, p.view, string(nameof(p.view)), p.defaults, p.lazy)
end

const SUBPAGE_URLS = IdDict{Any,Vector{Any}}()
const SUBPAGE_URLS_LOCK = ReentrantLock()

"""
    get_subpage_urls(T) -> Vector

A routable page type's URL patterns (Wagtail's `get_subpage_urls`): its `routable_routes`, then `index_route` at "".
Made once per type (the same patterns each time, so reversing them is cached as well).
"""
function get_subpage_urls(@nospecialize(T))
    lock(SUBPAGE_URLS_LOCK)
    try
        urls = get(SUBPAGE_URLS, T, nothing)
        urls === nothing || return urls
        urls = Any[named_subpage_pattern(p) for p in something(routable_routes(T), Any[])]
        push!(urls, Juango.path("", index_route; name = "index_route"))
        SUBPAGE_URLS[T] = urls
        return urls
    finally
        unlock(SUBPAGE_URLS_LOCK)
    end
end

"A route's handler bound to its page (Wagtail's bound method): called `view(request, args...; kwargs...)`."
struct BoundSubpageView
    page::Any
    view::Any
end
(v::BoundSubpageView)(req, args...; kwargs...) = v.view(v.page, req, args...; kwargs...)
Base.:(==)(a::BoundSubpageView, b::BoundSubpageView) = a.view === b.view && a.page == b.page

"""
What `resolve_subpage` finds (Wagtail's ResolverMatch): `func` (the handler bound to the page), `args`, `kwargs`,
`url_name` and `route`. It destructures as `view, args, kwargs = resolve_subpage(page, path)`.
"""
struct SubpageMatch
    func::BoundSubpageView
    args::Vector{Any}
    kwargs::Dict{Symbol,Any}
    url_name::Union{Nothing,String}
    route::String
end
Base.iterate(m::SubpageMatch, i::Int = 1) = i == 1 ? (m.func, 2) : i == 2 ? (m.args, 3) : i == 3 ? (m.kwargs, 4) : nothing
Base.length(::SubpageMatch) = 3
Juango.tattr(m::SubpageMatch, ::Val{:url_name}) = m.url_name
Juango.tattr(m::SubpageMatch, ::Val{:kwargs}) = m.kwargs
Juango.tattr(m::SubpageMatch, ::Val{:args}) = m.args

"""
    resolve_subpage(page, path) -> SubpageMatch

The route of a routable page that answers `path` below its URL ("/archive/year/2014/"; "/" is its own URL): its
handler bound to the page, with the arguments it gets (Wagtail's `resolve_subpage`). Raises `Http404` when no route
answers it, or the page isn't routable.
"""
function resolve_subpage(@nospecialize(page), path::AbstractString)
    is_routable_page(page) || throw(Http404("$(nameof(typeof(page))) isn't a routable page"))
    startswith(path, "/") || throw(Http404("no route for $(repr(path))"))
    m = Juango.resolve(String(path), get_subpage_urls(typeof(page)))
    m === nothing && throw(Http404("no route for $(repr(path))"))
    SubpageMatch(BoundSubpageView(page, m.view), m.args, m.kwargs, m.url_name, m.route)
end

"Whether a routable page has a route for `path` (the redirects' check: `resolve_subpage` without the `Http404`)."
function subpage_resolves(@nospecialize(page), path::AbstractString)
    is_routable_page(page) || return false
    try
        resolve_subpage(page, path)
        true
    catch e
        e isa Http404 || rethrow()
        false
    end
end

"""
    reverse_subpage(page, name; args = (), kwargs = Dict()) -> String

The path of a routable page's route below its URL, without a leading slash ("archive/year/2014/"; "" for
`index_route`), as Wagtail's `reverse_subpage`. Raises `NoReverseMatch` for a name it doesn't have.
"""
function reverse_subpage(@nospecialize(page), name::AbstractString; args = (), kwargs = Dict{Symbol,Any}())
    T = page isa Model ? typeof(page) : page
    is_routable_page_model(T) || throw(NoReverseMatch("$(nameof(T)) isn't a routable page"))
    url = Juango.reverse_url_(String(name), Any[a for a in args], Pair{Symbol,Any}[Symbol(k) => v for (k, v) in pairs(kwargs)],
                              get_subpage_urls(T), nothing, nothing, nothing)
    String(chopprefix(chopprefix(url, Juango.get_script_prefix()), "/"))
end

"""
    routable_route(page, request, path_components) -> RouteResult

`route` for a routable page (Wagtail's `RoutablePageMixin.route`): a live page's route for the path answers it (its
handler is called by `serve`; the match is the request's `routable_resolver_match`), else the page's child pages
(`default_route`). A routable page type's own `route` can fall back on it.
"""
function routable_route(@nospecialize(page), req, path_components)
    if page.live === true
        path = isempty(path_components) ? "/" : "/" * join(path_components, "/") * "/"
        m = try
            resolve_subpage(page, path)
        catch e
            e isa Http404 || rethrow()
            nothing
        end
        if m !== nothing
            req isa Request && (req.meta[:routable_resolver_match] = m)
            return RouteResult(page, Any[m], Dict{Symbol,Any}())
        end
    end
    default_route(page, req, path_components)
end

"The route the request was routed to on a routable page, or nothing (Wagtail's `request.routable_resolver_match`)."
routable_resolver_match(req) = req isa Request ? get(req.meta, :routable_resolver_match, nothing) : nothing

"`serve` of a routable page's route (Wagtail's `RoutablePageMixin.serve` with a view): its handler."
serve_subpage(@nospecialize(page), req, m::SubpageMatch) = m.func(req, m.args...; m.kwargs...)

"A routable page's preview (Wagtail's `RoutablePageMixin.serve_preview`): its route at \"/\", `index_route` unless overridden."
function serve_routable_preview(@nospecialize(page), req, mode = nothing)
    m = resolve_subpage(page, "/")
    m.func(req, m.args...; m.kwargs...)
end

# --- checks (Wagtail's RoutablePageMixin.check) -----------------------------------------------------------------------

"""
    routable_page_check_errors(T, routes = get_subpage_urls(T)) -> Vector{CheckMessage}

A warning for each path() route that looks like a regular expression (it contains "(?P<", begins with "^" or ends
with "\$"): Wagtail's wagtailroutablepage.W001.
"""
function routable_page_check_errors(@nospecialize(T), routes = get_subpage_urls(T))
    out = Juango.CheckMessage[]
    for r in routes
        r isa Juango.URLPattern || continue
        is_path_route(r) || continue
        pattern = r.route
        if occursin("(?P<", pattern) || startswith(pattern, "^") || endswith(pattern, "\$")
            name = something(r.name, r.view isa Function ? string(nameof(r.view)) : string(r.view))
            push!(out, Juango.CheckMessage(:warning, "Your URL pattern $name has a route that contains '(?P<', begins with a '^', or ends with a '\$'.";
                                           id = "wagtailroutablepage.W001", hint = "Decorate your view with re_path if you want to use regexp."))
        end
    end
    out
end
# (a path() pattern's regex is its route compiled; a re_path()'s is the regex as written)
function is_path_route(r::Juango.URLPattern)
    try
        Juango.compile_route(r.route; endpoint = true)[1].pattern == r.regex.pattern
    catch e
        e isa Juango.ImproperlyConfigured || rethrow()
        false
    end
end

register_routable_page_checks!() =
    Juango.register_check!(() -> reduce(vcat, (routable_page_check_errors(T) for T in page_models() if is_routable_page_model(T) && Juango.in_checked_apps(T)); init = Juango.CheckMessage[]);
                           tags = [:models])

# --- template tags: {% load cms_routablepage_tags %} (Wagtail's wagtailroutablepage_tags) -----------------------------

"""
`{% routablepageurl page "name" args... kwargs... %}`: the URL of a routable page's route (Wagtail's `routablepageurl`),
the page's URL relative to the request's site followed by `reverse_subpage`.
"""
function routablepageurl_tag(ctx, page, url_name, args...; kwargs...)
    req = request_of(ctx)
    site = req === nothing ? nothing : find_site(req)
    base_url = something(relative_url(page, site, req), "")
    routed = reverse_subpage(page, string(url_name); args = args, kwargs = kwargs)
    endswith(base_url, "/") || (base_url *= "/")
    base_url * routed
end
"`{% routablefullpageurl page \"name\" ... %}`: the same with the page's full URL (Wagtail's `routablefullpageurl`)."
function routablefullpageurl_tag(ctx, page, url_name, args...; kwargs...)
    base_url = something(page_full_url(page, request_of(ctx)), "")
    routed = reverse_subpage(page, string(url_name); args = args, kwargs = kwargs)
    endswith(base_url, "/") || (base_url *= "/")
    base_url * routed
end

function cms_routablepage_tag_library()
    lib = Juango.TagLibrary("cms_routablepage_tags")
    Juango.simple_tag!(routablepageurl_tag, lib, "routablepageurl"; takes_context = true)
    Juango.simple_tag!(routablefullpageurl_tag, lib, "routablefullpageurl"; takes_context = true)
    lib
end
