# Redirects made when a page's URL changes (Wagtail's wagtail.contrib.redirects.signal_handlers): moving a page or
# changing its slug adds a redirect from each of its old URLs, and its live descendants', on the sites it stays on.
# `WAGTAILREDIRECTS_AUTO_CREATE`: true (the default: for live pages), "always" (drafts too) or false.

"""
Redirects saved in batches (Wagtail's BatchRedirectCreator): `batch_add!` them, then `batch_process!`. Before each batch is saved,
the automatically made redirects it would clash with are deleted; others it clashes with are kept.
"""
mutable struct BatchRedirectCreator
    max_size::Int
    ignore_conflicts::Bool
    items::Vector{Redirect}
    created::Int
end
BatchRedirectCreator(; max_size::Integer = 2000, ignore_conflicts::Bool = false) = BatchRedirectCreator(Int(max_size), ignore_conflicts, Redirect[], 0)
function batch_add!(b::BatchRedirectCreator; kw...)
    push!(b.items, Redirect(; kw...))
    length(b.items) >= b.max_size && batch_process!(b)
    b
end
function batch_process!(b::BatchRedirectCreator)
    isempty(b.items) && return b
    # (Wagtail's pre_process: the automatically made redirects these would clash with)
    clashes = reduce(|, (Q(old_path = r.old_path, site_id = r.site_id) for r in b.items))
    delete!(filter(filter(objects(Redirect); automatically_created = true), clashes))
    Juango.bulk_create(b.items; ignore_conflicts = b.ignore_conflicts)
    if Juango.is_installed("cmsfrontendcache")            # (Wagtail's post_process: the frontend cache purges their old URLs)
        root_paths = site_root_paths()
        purge_urls_from_cache(reduce(union, (redirect_old_links(r, root_paths) for r in b.items); init = Set{String}()))
    end
    b.created += length(b.items)
    empty!(b.items)
    b
end
"How many redirects the batches made (Wagtail's `get_summary`)."
batch_summary(b::BatchRedirectCreator) = "$(b.created) Redirect objects created."

"Whether redirects are made for the page (Wagtail's `should_autocreate_redirects`): `WAGTAILREDIRECTS_AUTO_CREATE`."
function should_autocreate_redirects(@nospecialize(page))
    v = get(settings, :WAGTAILREDIRECTS_AUTO_CREATE, true)
    v == "always" ? true : v === false ? false : page.live === true
end

"The ids of the sites whose root is the page or above it (Wagtail's `_get_relevant_site_root_paths`)."
relevant_site_ids(@nospecialize(page)) = Set(rp[1] for rp in site_root_paths() if startswith(page.url_path, rp[2]))

"A request for the site (Wagtail's `get_dummy_request(site=...)`)."
site_request(s) = Request("GET", "/"; headers = Dict("host" => s.port == 80 ? s.hostname : "$(s.hostname):$(s.port)"))

"The page's URLs on these sites, as (site, normalised path, route path) (Wagtail's `_page_urls_for_sites`)."
function page_urls_for_sites(@nospecialize(page), sites)
    urls = Set{Tuple{Any,String,String}}()
    for s in sites
        parts = page_url_parts(page, site_request(s))
        parts === nothing && continue
        page_path = parts[3]
        (page_path === nothing || isempty(page_path)) && continue
        for route_path in page_route_paths(page)
            rp = normalise_page_route_path(route_path)
            push!(urls, (s, normalise_path(rstrip(page_path, '/') * (isempty(rp) ? "/" : rp)), rp))
        end
    end
    urls
end

"""
    create_redirects(page, page_old, sites)

Redirects from the URLs `page_old` had on `sites` that `page` doesn't have, and the same for each of its live
descendants (whose old URL paths are worked out from `page_old`'s), to the pages (Wagtail's `create_redirects`).
"""
function create_redirects(@nospecialize(page), @nospecialize(page_old), sites)
    sites = collect(sites)
    isempty(sites) && return nothing
    batch = BatchRedirectCreator(; max_size = 2000, ignore_conflicts = true)
    old_urls, new_urls = page_urls_for_sites(page_old, sites), page_urls_for_sites(page, sites)
    for (s, old_path, rp) in setdiff(old_urls, new_urls)
        batch_add!(batch; old_path = old_path, site_id = s.id, redirect_page_id = page.id, redirect_page_route_path = rp, automatically_created = true)
    end
    n = ncodeunits(page.url_path)
    for d in specific(live(descendant_of(objects(Page), page)))
        new_urls = page_urls_for_sites(d, sites)
        d.url_path = page_old.url_path * d.url_path[n+1:end]
        old_urls = page_urls_for_sites(d, sites)
        for (s, old_path, rp) in setdiff(old_urls, new_urls)
            batch_add!(batch; old_path = old_path, site_id = s.id, redirect_page_id = d.id, redirect_page_route_path = rp, automatically_created = true)
        end
    end
    batch_process!(batch)
    nothing
end

"The page as its own type, as it is in the database now."
fresh_specific(@nospecialize(page)) = (C = something(specific_class(page), typeof(page)); get(objects(C); id = page.id))

"page_slug_changed's receiver (Wagtail's `autocreate_redirects_on_slug_change`)."
function autocreate_redirects_on_slug_change(sender; instance, instance_before = nothing, kw...)
    Juango.is_installed("cmsredirects") || return nothing
    instance_before === nothing && return nothing
    should_autocreate_redirects(instance_before) || return nothing
    page = typeof(instance) === something(specific_class(instance), typeof(instance)) ? instance : fresh_specific(instance)
    ids = relevant_site_ids(page)
    sites = exclude(filter(objects(Site); id__in = collect(ids)); root_page = page.id)
    create_redirects(page, instance_before, sites)
end

"page_moved's receiver (Wagtail's `autocreate_redirects_on_page_move`)."
function autocreate_redirects_on_page_move(sender; instance, url_path_before, url_path_after, kw...)
    Juango.is_installed("cmsredirects") || return nothing
    should_autocreate_redirects(instance) || return nothing
    url_path_after == url_path_before && return nothing           # (a reorder)
    page = fresh_specific(instance)
    page_old = fresh_specific(instance)
    page_old.url_path = url_path_before
    # (no redirects from one site to another)
    new_ids = relevant_site_ids(page)
    ids = [i for i in relevant_site_ids(page_old) if i in new_ids]
    sites = exclude(filter(objects(Site); id__in = ids); root_page = page.id)
    create_redirects(page, page_old, sites)
end
