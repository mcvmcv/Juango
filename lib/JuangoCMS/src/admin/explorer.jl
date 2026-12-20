# The explorer's listing (Wagtail's wagtail.admin.views.pages.listing ExplorableIndexView): a page's children, or, while
# searching or filtering, its descendants (`search_all=1`: the whole tree), filtered as Wagtail's PageFilterSet (page type,
# date updated, owner, edited by, site, has child pages, and the locale with translations), searched with the search
# backend's autocomplete, with bulk actions (bulk_actions.jl). Also the page search (Wagtail's
# wagtail.admin.views.pages.search, `cmsadmin:search`): the whole tree searched, its results by page type.

"""
    page_filter_search(q, pages, all_pages = nothing; ordered = false) -> (pages, all_pages)

Search pages as the editor does (Wagtail's `page_filter_search`): `live:yes`/`published:no` filters, then the rest of `q`
with the search backend's autocomplete (everything when there's nothing left). Both querysets are narrowed; the pages come
back with their relevance order (`ranked`, a vector of keys) unless `ordered`.
"""
function page_filter_search(q, @nospecialize(pages), @nospecialize(all_pages) = nothing; ordered::Bool = false)
    filters, query = parse_query_string(string(q); operator = "and", zero_terms = MATCH_ALL)
    live_v = lowercase(string(something(get(filters, "live", nothing), get(filters, "published", nothing), "")))
    if live_v in ("yes", "true")
        pages = filter(pages; live = true)
        all_pages === nothing || (all_pages = filter(all_pages; live = true))
    elseif live_v in ("no", "false")
        pages = filter(pages; live = false)
        all_pages === nothing || (all_pages = filter(all_pages; live = false))
    end
    query isa MatchAll && return pages, all_pages, nothing
    ranked = Any[o.pk for o in Juango.autocomplete(objects(Page), query; order_by_relevance = !ordered)]
    pages = filter(pages; pk__in = ranked)
    all_pages === nothing || (all_pages = filter(all_pages; pk__in = ranked))
    pages, all_pages, ordered ? nothing : ranked
end
"Objects in a search's relevance order (`ranked`: their keys, the best first)."
function in_ranked_order(objs, ranked)
    ranked === nothing && return collect(objs)
    pos = Dict{Any,Int}(k => i for (i, k) in enumerate(ranked))
    sort!(collect(objs); by = o -> get(pos, o.pk, typemax(Int)))
end

# --- the explorer's filters (Wagtail's PageFilterSet and GenericPageFilterSet) ----------------------------------------

"The users the filter offers, by key (`ids`: their keys), by name."
filter_users(ids) = isempty(ids) ? Any[] : sort!(collect(filter(user_queryset(); pk__in = collect(ids))); by = u -> lowercase(user_display_name(u)))
"The page types the explorer filters by (Wagtail's `get_page_content_types(include_base_page_type = False)`), by name."
explorer_page_types() = sort!(Any[(get_for_model(T), verbose_type_name(T)) for T in page_models() if T !== Page]; by = t -> lowercase(t[2]))
"A date of a filter as the active filter shows it (Django's DATE_FORMAT, `Jan. 1, 2015`)."
filter_date_label(d) = d === nothing ? gettext("any") : Juango.format_date(d, "N j, Y")
invalid_choice(v) = fmt("Select a valid choice. %(value)s is not one of the available choices.", (; value = v))

"""
The explorer's filters from the request: a function applying them to a queryset (all of them, or none when one is
invalid, as Wagtail's IndexView), what the template shows of each, and the active ones (a pill each, with the URL that
clears it).
"""
function explorer_filters(req)
    g = req.GET
    errors = Dict{String,Vector{String}}()
    active = Any[]
    ints(key) = (vs = String[s for s in Juango.getlist(g, key) if !isempty(strip(s))]; (vs, Any[tryparse(Int, strip(s)) for s in vs]))
    pill(label, value, key, v = nothing) = push!(active, Dict{String,Any}("label" => label * ": " * value, "param" => key,
                                                                          "clear_url" => history_query_without(req, key, v)))
    # (page type)
    types = explorer_page_types()
    ct_raw, ct_ids = ints("content_type")
    for (s, i) in zip(ct_raw, ct_ids)
        k = i === nothing ? nothing : findfirst(t -> t[1].id == i, types)
        k === nothing ? push!(get!(errors, "content_type", String[]), invalid_choice(s)) : pill(gettext("Page type"), types[k][2], "content_type", s)
    end
    # (date updated)
    dates = Dict{String,Any}()
    for k in ("latest_revision_created_at_from", "latest_revision_created_at_to")
        s = strip(get(g, k, ""))
        isempty(s) && continue
        d = tryparse(Date, s)
        d === nothing ? push!(get!(errors, "latest_revision_created_at", String[]), gettext("Enter a valid date.")) : (dates[k] = d)
    end
    from, to = get(dates, "latest_revision_created_at_from", nothing), get(dates, "latest_revision_created_at_to", nothing)
    if from !== nothing || to !== nothing
        push!(active, Dict{String,Any}("label" => gettext("Date updated") * ": " * filter_date_label(from) * " - " * filter_date_label(to),
                                       "param" => "latest_revision_created_at",
                                       "clear_url" => explorer_url_without(req, "latest_revision_created_at_from", "latest_revision_created_at_to")))
    end
    # (owner, edited by)
    owners = filter_users(unique(collect(values_list(filter(objects(Page); owner__isnull = false), :owner_id; flat = true))))
    editors = filter_users(unique(collect(values_list(filter(objects(PageLogEntry); action = "wagtail.edit", user_id__isnull = false), :user_id; flat = true))))
    user_filter(key, label, users) = begin
        raw, ids = ints(key)
        out = Any[]
        for (s, i) in zip(raw, ids)
            k = i === nothing ? nothing : findfirst(u -> u.pk == i, users)
            if k === nothing
                push!(get!(errors, key, String[]), invalid_choice(s))
            else
                push!(out, users[k].pk)
                pill(label, user_display_name(users[k]), key, s)
            end
        end
        out
    end
    owner_ids = user_filter("owner", gettext("Owner"), owners)
    editor_ids = user_filter("edited_by", gettext("Edited by"), editors)
    # (site)
    sites = collect(order_by(objects(Site), "hostname", "port"))
    site_raw, site_ids = ints("site")
    chosen_sites = Any[]
    for (s, i) in zip(site_raw, site_ids)
        k = i === nothing ? nothing : findfirst(x -> x.id == i, sites)
        k === nothing ? push!(get!(errors, "site", String[]), invalid_choice(s)) : (push!(chosen_sites, sites[k]); pill(gettext("Site"), site_label(sites[k]), "site", s))
    end
    # (has child pages)
    hc = strip(get(g, "has_child_pages", ""))
    if hc in ("true", "false")
        pill(gettext("Has child pages"), hc == "true" ? gettext("Yes") : gettext("No"), "has_child_pages")
    elseif !isempty(hc)
        errors["has_child_pages"] = [invalid_choice(hc)]
    end
    valid = isempty(errors)
    function apply(qs)
        valid || return qs
        isempty(ct_ids) || (qs = filter(qs; content_type_id__in = Any[i for i in ct_ids if i !== nothing]))
        from === nothing || (qs = filter(qs; latest_revision_created_at__gte = day_start(from)))
        to === nothing || (qs = filter(qs; latest_revision_created_at__lt = day_start(to + Day(1))))
        isempty(owner_ids) || (qs = filter(qs; owner_id__in = owner_ids))
        if !isempty(editor_ids)
            ids = unique(collect(values_list(filter(objects(PageLogEntry); action = "wagtail.edit", user_id__in = editor_ids), :page_id; flat = true)))
            qs = filter(qs; pk__in = ids)
        end
        if !isempty(chosen_sites)
            q = nothing
            for s in chosen_sites
                root = first(filter(objects(Page); id = s.root_page_id))
                root === nothing && continue
                c = Q(path__startswith = root.path)
                q = q === nothing ? c : q | c
            end
            qs = q === nothing ? Juango.none(qs) : filter(qs, q)
        end
        hc == "true" && (qs = filter(qs; numchild__gt = 0))
        hc == "false" && (qs = filter(qs; numchild = 0))
        qs
    end
    choice(value, label, checked) = Dict{String,Any}("value" => string(value), "label" => label, "checked" => checked)
    form = Dict{String,Any}(
        "content_types" => Any[choice(ct.id, n, string(ct.id) in ct_raw) for (ct, n) in types],
        "latest_revision_created_at_from" => from === nothing ? "" : string(from), "latest_revision_created_at_to" => to === nothing ? "" : string(to),
        "owners" => Any[choice(u.pk, user_display_name(u), string(u.pk) in first(ints("owner"))) for u in owners],
        "editors" => Any[choice(u.pk, user_display_name(u), string(u.pk) in first(ints("edited_by"))) for u in editors],
        "sites" => Any[choice(s.id, site_label(s), any(c -> c.id == s.id, chosen_sites)) for s in sites],
        "has_child_pages" => hc, "errors" => errors)
    apply, form, valid ? active : Any[]
end
site_label(s) = string(s.hostname) * (s.port == 80 ? "" : ":" * string(s.port))
"The request's URL without some parameters, nor the page number."
function explorer_url_without(req, keys...)
    parts = String[Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, vs) in req.GET.data if !(k in keys) && k != "p" for v in vs]
    req.path * (isempty(parts) ? "" : "?" * join(parts, "&"))
end

# --- the explorer -----------------------------------------------------------------------------------------------------

"The query string of the request with some parameters changed (`nothing`: removed), the page number dropped."
function explorer_query_with(req, changes...)
    d = Dict{String,Vector{String}}(k => collect(String, Juango.getlist(req.GET, k)) for k in keys(req.GET) if k != "p")
    for (k, v) in changes
        v === nothing ? delete!(d, k) : (d[k] = [string(v)])
    end
    parts = String[Juango.urlquote(k) * "=" * Juango.urlquote(x) for k in sort!(collect(keys(d))) for x in d[k]]
    isempty(parts) ? "" : "?" * join(parts, "&")
end

"""
    get_admin_default_ordering(page)

How the explorer orders a page's children when no `?ordering=` is given (Wagtail's `get_admin_default_ordering`): the
page type's `Meta(admin_default_ordering = "title")`, else "-latest_revision_created_at" (one of the explorer's
orderings: "title", "-title", "latest_revision_created_at", "live", "ord" (the menu order), ...). A page type's own method
can decide per page:

    JuangoCMS.get_admin_default_ordering(p::BlogIndex) = p.sort_by_title ? "title" : "-latest_revision_created_at"
"""
get_admin_default_ordering(@nospecialize(page)) = string(page_option(typeof(page), :admin_default_ordering, "-latest_revision_created_at"))

"The column headers' links: each ordering's URL, reversed when it's the current one."
sort_urls(req, ordering) = Dict{String,Any}(o => explorer_query_with(req, "ordering" => (ordering == o ? "-" * o : o))
                                            for o in ("title", "latest_revision_created_at", "content_type", "live"))

"""
The explorer's listing of `parent` (Wagtail's ExplorableIndexView): its children in the user's order, or, while searching
(`q`) or filtering, its descendants (the whole tree with `search_all`) narrowed to those the user may explore
(`WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS = false`: any, while searching), ordered by relevance unless ordered.
"""
function explorer_listing(req, @nospecialize(parent); results_only::Bool = false)
    q = strip(get(req.GET, "q", ""))
    searching = !isempty(q)
    apply_filters, filter_form, active = explorer_filters(req)
    # (the viewset of the parent's type, page_viewsets.jl: its type's pages, columns, filters, order, page size and exports)
    vs = page_viewset_for_parent(something(specific_class(parent), typeof(parent)))
    vs_apply, vs_filters, vs_active = page_vs_filters(vs, req)
    append!(active, vs_active)
    pages_base = objects(vs.model)
    pages_base, locale_filter = explorer_locale_filter(req, pages_base)          # (i18n.jl: with WAGTAIL_I18N_ENABLED)
    locale_filter === nothing || pushfirst!(active, merge(locale_filter, Dict{String,Any}("param" => "locale")))
    filtering = !isempty(active)
    search_all = !isempty(get(req.GET, "search_all", "")) && (searching || filtering)
    pages = searching || filtering ? (search_all ? pages_base : descendant_of(pages_base, parent)) : child_of(pages_base, parent)
    if !is_superuser(req.user) && (!searching || get(settings, :WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS, true))
        pages = filter(pages; pk__in = collect(values_list(explorable_pages(req.user), :pk; flat = true)))
    end
    pages = vs_apply(apply_filters(pages))
    # (the orderings: not by type while searching, not the menu order while searching or filtering; the default is
    # relevance while searching, else the viewset's, else the latest update)
    explicit = haskey(req.GET, "ordering")
    valid = String[String[o for o in EXPLORER_ORDERINGS if !(searching && o in ("content_type", "-content_type")) && !((searching || filtering) && o == "ord")];
                   page_vs_orderings(vs)]
    default = searching && !explicit ? nothing : vs.ordering === nothing ? get_admin_default_ordering(specific(parent)) : nothing
    ordering = get(req.GET, "ordering", default)
    ordering in valid || (ordering = default)
    for h in get_hooks("construct_explorer_page_queryset")
        pages = h(parent, pages, req)
    end
    ranked = nothing
    if searching
        pages, _, ranked = page_filter_search(q, pages; ordered = ordering !== nothing)
    end
    if ordering !== nothing
        pages = ordering == "ord" ? order_by(pages, "path") :
                ordering in ("content_type", "-content_type") ? order_by(pages, ordering, "path") :
                ordering in ("latest_revision_created_at", "-latest_revision_created_at") ?
                    order_by(pages, startswith(ordering, "-") ? Juango.Desc(:latest_revision_created_at; nulls_first = true) :
                                                                Juango.Asc(:latest_revision_created_at; nulls_first = true), "path") :
                order_by(pages, ordering, "path")
    elseif vs.ordering !== nothing && !searching
        pages = order_by(pages, vs.ordering..., "path")
    end
    listing = in_ranked_order(pages, ranked)
    format = get(req.GET, "export", "")
    format in ("csv", "xlsx") && !isempty(vs.list_export) && return page_vs_export(vs, listing, format)
    paginator = Juango.Paginator(listing, vs.list_per_page)
    pg = Juango.get_page(paginator, get(req.GET, "p", "1"))
    pp = page_permissions(parent, req.user)
    base_url = explore_url(parent)
    rows = Any[]
    objs = Any[]
    for p in pg
        sp = specific(p)
        push!(objs, sp)
        row = page_row(req, sp)
        row["cells"] = page_vs_cells(vs, p)
        if searching || filtering
            pa = p.depth > 1 ? get_parent(p) : nothing
            (pa !== nothing && pa.id != parent.id) && (row["parent"] = Dict{String,Any}("title" => admin_display_title(specific(pa)), "url" => explore_url(pa)))
        end
        push!(rows, row)
    end
    n = paginator.count
    results_url = admin_url("explore_results"; parent_page_id = parent.id)
    ctx = (; parent_page = parent, parent_row = page_row(req, parent), page_obj = pg, paginator = paginator, pages = rows, object_list = objs,
           ordering = ordering, q = q,
           query_string = q, is_searching = searching, is_filtering = filtering, is_searching_whole_tree = search_all,
           breadcrumbs = breadcrumbs(req, parent), can_add = can_add_subpage(pp), can_reorder = ordering == "ord" && can_reorder_children(pp),
           add_url = admin_url("add_subpage"; parent_page_id = parent.id), is_root = parent.depth == 1,
           parent_is_public = !exists(get_view_restrictions(parent)),
           privacy_url = can_set_view_restrictions(pp) ? admin_url("set_privacy"; page_id = parent.id) : nothing,
           locale_selector = explorer_locale_selector(req, parent), active_filter = locale_filter, active_filters = active,
           filters = filter_form, index_url = base_url, results_url = results_url,
           # (the links between this page's descendants and the whole tree keep the search and filters)
           search_all_url = page_vs_url(req, base_url, ("search_all", "export"), ("search_all" => "1",)),
           search_in_parent_url = page_vs_url(req, base_url, ("search_all", "export")),
           result_count = n, result_range = n == 0 ? "0" : string(pg.start_index) * "-" * string(pg.end_index),
           show_type_ordering = !searching,
           bulk_actions = bulk_action_buttons(Page), bulk_actions_next = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
           bulk_actions_extra = Any[bulk_extra("childOf", parent.id), (searching ? Any[bulk_extra("q", q)] : Any[])...],
           sort_urls = sort_urls(req, ordering), export_links = page_vs_export_links(vs, req, results_only ? results_url : base_url), results_only = results_only,
           page_vs_context(vs, req, ordering, vs_filters, n)...)
    results_only ? render_admin(req, "pages/index_results.html", admin_display_title(parent); ctx...) :
                   render_admin(req, "pages/index.html", admin_display_title(parent); ctx...)
end

"A hidden field of a listing's bulk actions footer (the parent page, the search)."
bulk_extra(name, value) = Dict{String,Any}("name" => name, "value" => string(value))

"`pages/<id>/results/`: the explorer's listing alone (Wagtail's `wagtailadmin_explore_results`, which the filters reload)."
function explore_results_view(req::Request; parent_page_id)
    root = explorable_root_page(req.user)
    root === nothing && throw(Juango.PermissionDenied())
    parent = admin_page(parent_page_id)
    startswith(parent.path, root.path) || throw(Juango.PermissionDenied())
    explorer_listing(req, parent; results_only = true)
end

# --- the page search (Wagtail's wagtail.admin.views.pages.search SearchView) -------------------------------------------

const PAGE_SEARCH_ORDERINGS = ["title", "-title", "latest_revision_created_at", "-latest_revision_created_at", "live", "-live"]

"""
`pages/search/` (`cmsadmin:search`): the whole tree searched (`q`, with `live:yes`), the pages the user may explore
(`WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS`), `?content_type=app.model` for one page type, `?ordering=`; the
results' page types with their counts (Wagtail's facets).
"""
function page_search_view(req::Request; results_only::Bool = false)
    user_has_any_page_permission(req.user, ["add", "change", "publish", "bulk_delete", "lock", "unlock"]) || throw(Juango.PermissionDenied())
    ordering = get(req.GET, "ordering", nothing)
    ordering in PAGE_SEARCH_ORDERINGS || (ordering = nothing)
    selected = nothing
    if haskey(req.GET, "content_type")
        parts = split(req.GET["content_type"], '.')
        length(parts) == 2 || throw(Http404("No content type $(req.GET["content_type"])"))
        selected = first(filter(objects(ContentType); app_label = parts[1], model = parts[2]))
        selected === nothing && throw(Http404("No content type $(req.GET["content_type"])"))
    end
    all_pages = objects(Page)
    if !is_superuser(req.user) && get(settings, :WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS, true)
        all_pages = filter(all_pages; pk__in = collect(values_list(explorable_pages(req.user), :pk; flat = true)))
    end
    pages = all_pages
    ordering === nothing || (pages = order_by(pages, ordering, "path"))
    selected === nothing || (pages = filter(pages; content_type_id = selected.id))
    q = strip(get(req.GET, "q", ""))
    pages, all_pages, ranked = page_filter_search(q, pages, all_pages; ordered = ordering !== nothing)
    # (the facets: the results' page types and their counts)
    counts = Dict{Int,Int}()
    for ct in values_list(all_pages, :content_type_id; flat = true)
        counts[ct] = get(counts, ct, 0) + 1
    end
    url = admin_url("search")
    content_types = Any[]
    for (id, n) in counts
        ct = get(objects(ContentType); id = id)
        T = model_class(ct)
        push!(content_types, Dict{String,Any}("label" => T === nothing ? string(ct.model) : verbose_type_name(T), "count" => n,
                                              "url" => url * "?" * "q=" * Juango.urlquote(q) * "&content_type=" * ct.app_label * "." * ct.model,
                                              "selected" => selected !== nothing && selected.id == id))
    end
    sort!(content_types; by = c -> lowercase(c["label"]))
    listing = in_ranked_order(pages, ranked)
    paginator = Juango.Paginator(listing, 20)
    pg = Juango.get_page(paginator, get(req.GET, "p", "1"))
    nxt = query_string(Dict("next" => url))
    rows = Any[]
    for p in pg
        row = page_row(req, specific(p))
        row["copy_url"] = admin_url("copy"; page_id = p.id) * "?" * nxt
        pa = p.depth > 1 ? get_parent(p) : nothing
        pa === nothing || (row["parent"] = Dict{String,Any}("title" => admin_display_title(specific(pa)), "url" => explore_url(pa)))
        push!(rows, row)
    end
    ctx = (; pages = rows, page_obj = pg, paginator = paginator, query_string = q, ordering = ordering, all_pages_count = count(all_pages),
           content_types = content_types, selected_content_type = selected, result_count = paginator.count,
           all_url = url * "?q=" * Juango.urlquote(q), index_url = url, results_url = admin_url("search_results"),
           sort_urls = sort_urls(req, ordering),
           bulk_actions = bulk_action_buttons(Page), bulk_actions_next = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
           bulk_actions_extra = isempty(q) ? Any[] : Any[bulk_extra("q", q)])
    results_only ? render_admin(req, "pages/search_results.html", gettext("Search"); ctx...) :
                   render_admin(req, "pages/search.html", gettext("Search"); ctx...)
end
page_search_results_view(req::Request) = page_search_view(req; results_only = true)

cms_explorer_admin_urls(v) = Any[
    Juango.path("pages/<int:parent_page_id>/results/", v(explore_results_view); name = "explore_results"),
    Juango.path("pages/search/", v(page_search_view); name = "search"),
    Juango.path("pages/search/results/", v(page_search_results_view); name = "search_results"),
    cms_choose_parent_admin_urls(v)...,                # (choose_parent.jl)
]
