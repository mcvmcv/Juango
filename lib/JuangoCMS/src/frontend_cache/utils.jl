# Purging URLs and pages from the frontend cache (Wagtail's wagtail.contrib.frontend_cache.utils and tasks):
#
#     configure!(WAGTAILFRONTENDCACHE = Dict("varnish" => Dict("BACKEND" => JuangoCMS.HTTPBackend, "LOCATION" => "http://localhost:8000")))
#     purge_page_from_cache(page)                       # its URL, and get_cached_paths' paths below it
#     purge_urls_from_cache(["http://example.com/feed/"]; backends = ["varnish"])
#     batch = PurgeBatch(); add_pages!(batch, pages); add_url!(batch, url); purge!(batch)
#
# The purge runs when the current transaction commits (Wagtail's task, enqueued on commit), at once outside one.

"The backends a `\"BACKEND\"` string can name (its last dotted part: Wagtail's \"wagtail.contrib.frontend_cache.backends.HTTPBackend\")."
const FRONTEND_CACHE_BACKENDS = Dict{String,Any}("HTTPBackend" => HTTPBackend, "CloudflareBackend" => CloudflareBackend,
                                                 "CloudfrontBackend" => CloudfrontBackend, "AzureCdnBackend" => AzureCdnBackend,
                                                 "AzureFrontDoorBackend" => AzureFrontDoorBackend)

function frontend_cache_backend_class(b)
    b isa AbstractString || return b
    s = String(b)
    i = findlast('.', s)
    name = i === nothing ? s : s[nextind(s, i):end]
    haskey(FRONTEND_CACHE_BACKENDS, name) && return FRONTEND_CACHE_BACKENDS[name]
    v = i === nothing ? nothing : Juango.resolve_dotted(s)
    v === nothing && throw(ImproperlyConfigured("Could not find backend '$s': no backend of that name"))
    v
end

"""
    get_backends(; backend_settings = nothing, backends = nothing) -> Dict{String,Any}

The configured backends by name (Wagtail's `get_backends`): from `backend_settings`, else `WAGTAILFRONTENDCACHE`
(`name => Dict("BACKEND" => HTTPBackend or "HTTPBackend", options...)`), else an HTTPBackend at
`WAGTAILFRONTENDCACHE_LOCATION`; only those named in `backends`, when given.
"""
function get_backends(; backend_settings = nothing, backends = nothing)
    backend_settings === nothing && (backend_settings = get(settings, :WAGTAILFRONTENDCACHE, nothing))
    if backend_settings === nothing
        loc = get(settings, :WAGTAILFRONTENDCACHE_LOCATION, nothing)
        loc === nothing || (backend_settings = Dict("default" => Dict("BACKEND" => "HTTPBackend", "LOCATION" => loc)))
    end
    out = Dict{String,Any}()
    backend_settings === nothing && return out
    for (name, conf) in pairs(backend_settings)
        n = string(name)
        backends === nothing || n in string.(backends) || continue
        c = backend_params(conf)
        haskey(c, "BACKEND") || throw(ImproperlyConfigured("WAGTAILFRONTENDCACHE['$n'] has no 'BACKEND'"))
        cls = frontend_cache_backend_class(pop!(c, "BACKEND"))
        out[n] = cls(c)
    end
    out
end

"""
The URLs again for each language of `WAGTAILFRONTENDCACHE_LANGUAGES` (else the content languages, with
`WAGTAIL_I18N_ENABLED`), their language prefix replaced, when `USE_I18N` is on (Wagtail's task).
"""
function frontend_cache_language_urls(urls)
    content_languages = get(settings, :WAGTAIL_I18N_ENABLED, false) === true ? String[first(l) for l in content_language_list()] : String[]
    languages = something(get(settings, :WAGTAILFRONTENDCACHE_LANGUAGES, nothing), content_languages)
    (settings.USE_I18N === true && !isempty(languages)) || return collect(String, urls)
    langs = Regex("^/(" * join((Juango.regex_escape(string(l)) for l in languages), "|") * ")/")
    out = String[]
    for code in languages, url in urls
        scheme, netloc, path, params, query, frag = split_url(url)
        isempty(params) || (path *= ";" * params)
        new_url = url_unsplit(scheme, netloc, replace(path, langs => "/$(code)/"; count = 1), query, frag)
        new_url in out || push!(out, new_url)
    end
    out
end

"""
    purge_urls_from_cache_task(urls, backend_settings = nothing, backends = nothing)

What `purge_urls_from_cache` runs on commit (Wagtail's `purge_urls_from_cache_task`): the URLs (in each managed
language) grouped by host, each group purged by the backends that invalidate its host. A host no backend invalidates
is logged.
"""
function purge_urls_from_cache_task(urls, backend_settings = nothing, backends = nothing)
    isempty(urls) && return nothing
    bs = get_backends(; backend_settings = backend_settings, backends = backends)
    isempty(bs) && return nothing
    by_host = Pair{String,Vector{String}}[]
    for url in frontend_cache_language_urls(urls)
        host = split_url(url)[2]
        i = findfirst(p -> p.first == host, by_host)
        i === nothing ? push!(by_host, host => [url]) : push!(by_host[i].second, url)
    end
    for (host, hurls) in by_host
        hbs = [(n, b) for (n, b) in bs if invalidates_hostname(b, host)]
        if isempty(hbs)
            Juango.log!(FRONTEND_CACHE_LOGGER, :info, "Unable to find purge backend for $host")
            continue
        end
        for (n, b) in hbs
            for url in hurls
                Juango.log!(FRONTEND_CACHE_LOGGER, :info, "[$n] Purging URL: $url")
            end
            purge_batch(b, hurls)
        end
    end
    nothing
end

"""
    purge_urls_from_cache(urls; backend_settings = nothing, backends = nothing)

Purge the URLs from the frontend cache (Wagtail's `purge_urls_from_cache`), by the backends of `backend_settings`
(else `WAGTAILFRONTENDCACHE`), only those named in `backends` when given; once the current transaction commits.
"""
function purge_urls_from_cache(urls; backend_settings = nothing, backends = nothing)
    us = String[string(u) for u in urls]
    isempty(us) && return nothing
    Juango.on_commit(() -> purge_urls_from_cache_task(us, backend_settings, backends))
    nothing
end
"`purge_url_from_cache(url; backend_settings, backends)`: one URL (Wagtail's `purge_url_from_cache`)."
purge_url_from_cache(url; backend_settings = nothing, backends = nothing) =
    purge_urls_from_cache([url]; backend_settings = backend_settings, backends = backends)

"""
    get_cached_paths(page) -> Vector{String}

The paths below a page's URL to purge from the frontend cache with it (Wagtail's `get_cached_paths`): `["/"]`. Define a
method for a page type that answers more (`["/", "/past/"]`).
"""
get_cached_paths(@nospecialize(page)) = String["/"]

# (a page's own type's paths, without loading it when that type keeps the default: Wagtail's specific_deferred)
function page_cached_paths(@nospecialize(page))
    C = something(specific_class(page), typeof(page))
    (C === typeof(page) || which(get_cached_paths, Tuple{C}) === which(get_cached_paths, Tuple{Any})) && return get_cached_paths(page)
    get_cached_paths(specific(page))
end

"What keeps the site root paths for a `cache_object` (Wagtail's attribute on it): a page's instance cache, a PurgeBatch's store, a Dict."
cache_object_store(::Nothing) = nothing
cache_object_store(d::AbstractDict) = d
cache_object_store(@nospecialize(o)) = o isa Model ? instance_cache(o) : o isa PurgeBatch ? o.store :
                                        throw(ArgumentError("a cache_object must be a model instance, a PurgeBatch or a Dict, not $(typeof(o))"))

"""
    prime_site_root_paths!(cache_object)

Read the site root paths into `cache_object` now (Wagtail's `page._get_relevant_site_root_paths(cache_object)`), so the
URLs worked out with it don't query them.
"""
prime_site_root_paths!(@nospecialize(cache_object)) = (with_site_root_paths_store(site_root_paths, cache_object_store(cache_object)); nothing)

"The full URLs of a page to purge: its URL with each of its `get_cached_paths` (Wagtail's `_get_page_cached_urls`)."
function page_cached_urls(@nospecialize(page), @nospecialize(cache_object = nothing))
    store = cache_object_store(cache_object)
    url = store === nothing ? page_full_url(page) : Base.ScopedValues.@with(SITE_ROOT_PATHS_STORE => store, page_full_url(page))
    url === nothing && return String[]
    String[url * lstrip(p, '/') for p in page_cached_paths(page)]
end

"""
    purge_page_from_cache(page; backend_settings = nothing, backends = nothing, cache_object = nothing)

Purge a page's URLs (Wagtail's `purge_page_from_cache`): its URL with each of its `get_cached_paths`. `cache_object`
(a page, a PurgeBatch) keeps the site root paths between calls.
"""
purge_page_from_cache(@nospecialize(page); backend_settings = nothing, backends = nothing, cache_object = nothing) =
    purge_urls_from_cache(page_cached_urls(page, cache_object); backend_settings = backend_settings, backends = backends)

"""
    purge_pages_from_cache(pages; backend_settings = nothing, backends = nothing, cache_object = nothing)

Purge several pages' URLs in one batch (Wagtail's `purge_pages_from_cache`).
"""
function purge_pages_from_cache(pages; backend_settings = nothing, backends = nothing, cache_object = nothing)
    batch = PurgeBatch(; cache_object = cache_object)
    add_pages!(batch, pages)
    purge!(batch; backend_settings = backend_settings, backends = backends)
end

"""
    PurgeBatch(urls = nothing; cache_object = nothing)

URLs to purge in one go (Wagtail's PurgeBatch): `add_url!`, `add_urls!`, `add_page!` (its URLs, with the site root
paths kept in `cache_object`, else the batch), `add_pages!`, then `purge!`. `batch.urls` is the set of them.
"""
mutable struct PurgeBatch
    urls::Set{String}
    cache_object::Any
    store::Dict{Symbol,Any}
end
function PurgeBatch(urls = nothing; cache_object = nothing)
    b = PurgeBatch(Set{String}(), cache_object, Dict{Symbol,Any}())
    urls === nothing || add_urls!(b, urls)
    b
end
"Add a URL (Wagtail's `add_url`)."
add_url!(b::PurgeBatch, url) = (push!(b.urls, string(url)); b)
"Add URLs (Wagtail's `add_urls`)."
add_urls!(b::PurgeBatch, urls) = (foreach(u -> push!(b.urls, string(u)), urls); b)
"Add a page's URLs: its URL with each of its `get_cached_paths` (Wagtail's `add_page`)."
add_page!(b::PurgeBatch, @nospecialize(page)) = add_urls!(b, page_cached_urls(page, something(b.cache_object, b)))
"Add pages' URLs (Wagtail's `add_pages`)."
add_pages!(b::PurgeBatch, pages) = (foreach(p -> add_page!(b, p), pages); b)
"Purge the batch's URLs (Wagtail's `purge`), by the backends of `backend_settings`, or those named in `backends`."
purge!(b::PurgeBatch; backend_settings = nothing, backends = nothing) =
    purge_urls_from_cache(b.urls; backend_settings = backend_settings, backends = backends)

# --- the signal handlers (Wagtail's wagtail.contrib.frontend_cache.signal_handlers) ----------------------------------

frontend_cache_on() = Juango.is_installed("cmsfrontendcache")
function frontend_cache_page_published(sender; instance, kw...)
    (frontend_cache_on() && is_page(instance)) || return nothing
    purge_pages_from_cache([instance])
end
function frontend_cache_page_unpublished(sender; instance, kw...)
    (frontend_cache_on() && is_page(instance)) || return nothing
    purge_pages_from_cache([instance])
end
function frontend_cache_page_slug_changed(sender; instance, instance_before = nothing, kw...)
    (frontend_cache_on() && is_page(instance)) || return nothing
    purge_pages_from_cache(instance_before === nothing ? Any[instance] : Any[instance, instance_before])
end
"After a move: the page's new and old URLs (Wagtail's `post_page_move_signal_handler`)."
function frontend_cache_page_moved(sender; instance, url_path_before = nothing, kw...)
    (frontend_cache_on() && is_page(instance)) || return nothing
    pages = Any[instance]
    if url_path_before !== nothing && url_path_before != instance.url_path
        before = fresh_specific(instance)
        before.url_path = url_path_before
        push!(pages, before)
    end
    purge_pages_from_cache(pages)
end
