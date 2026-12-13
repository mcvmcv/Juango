# The editor's history views and the site history report (Wagtail's generic HistoryView, PageHistoryView and the
# reports' LogEntriesView), from the audit log (audit_log.jl):
#
#     cmsadmin:history (page_id)                 a page's history: its log entries, filtered and paginated
#     cmsadmin:<viewset>:history (pk)            a snippet's, or the object's of any ModelViewSet
#     cmsadmin:site_history                      every entry the user may see (pages they may explore, models they have
#                                                any permission of), filtered, exported as CSV or XLSX
#
# Each has a results view (`cmsadmin:history_results`, `cmsadmin:<viewset>:history_results`,
# `cmsadmin:site_history_results`): the listing alone, as the filters reload it (Wagtail's partial results views).
#
# The entries of one request with the same action show once (`latest_by_uuid_and_action`). An entry with a revision
# links to its preview, to reviewing it (or editing, for the latest), to comparing it with the one before and with the
# current one, and to cancelling its scheduled publication.

const HISTORY_PER_PAGE = 20

"A date of a filter (`yyyy-mm-dd`), or nothing."
history_date(s) = (s === nothing || isempty(strip(s))) ? nothing : tryparse(Date, strip(s))
"The start of a day as a time to compare the entries' timestamps with (in the current time zone)."
day_start(d::Date) = Juango.settings.USE_TZ ? Juango.make_aware(DateTime(d)) : DateTime(d)

"""
A history's filters (Wagtail's HistoryFilterSet, PageHistoryFilterSet and SiteHistoryReportFilterSet): `action`
(several), `user` (several), `timestamp_from`, `timestamp_to`; `is_commenting_action` for pages; `label` and `object_type`
for the site history. Returns the filtered queryset (or `f(qs)` applied to each of several) and what the template shows.
"""
function history_filters(req, base_qs; commenting::Bool = false, site::Bool = false, action_choices = nothing, users = nothing,
                         content_types = nothing, results_url = nothing)
    g = req.GET
    actions = String[a for a in Juango.getlist(g, "action") if !isempty(a)]
    user_ids = Any[u for u in (tryparse(Int, s) for s in Juango.getlist(g, "user")) if u !== nothing]
    from, to = history_date(get(g, "timestamp_from", nothing)), history_date(get(g, "timestamp_to", nothing))
    commenting_v = commenting ? lowercase(strip(get(g, "is_commenting_action", ""))) : ""
    label = site ? strip(get(g, "label", "")) : ""
    object_type = site ? tryparse(Int, strip(get(g, "object_type", ""))) : nothing
    function apply(qs)
        isempty(actions) || (qs = filter(qs; action__in = actions))
        isempty(user_ids) || (qs = filter(qs; user_id__in = user_ids))
        from === nothing || (qs = filter(qs; timestamp__gte = day_start(from)))
        to === nothing || (qs = filter(qs; timestamp__lt = day_start(to + Day(1))))
        if commenting_v == "true"
            qs = filter(qs; action__startswith = "wagtail.comments")
        elseif commenting_v == "false"
            qs = exclude(qs; action__startswith = "wagtail.comments")
        end
        isempty(label) || (qs = filter(qs; label__icontains = label))
        if object_type !== nothing
            ct = first(filter(objects(ContentType); id = object_type))
            qs = ct === nothing ? Juango.none(qs) : filter_log_entries_on_content_type(qs, ct)
        end
        qs
    end
    choices = action_choices === nothing ? (used = log_entry_actions(base_qs); [c for c in log_action_choices() if c[1] in used]) : action_choices
    us = users === nothing ? collect(log_entry_users(base_qs)) : users
    active = Any[]
    labels = Dict(choices)
    for a in actions
        push!(active, Dict{String,Any}("id" => "id_action", "label" => gettext("Action"), "value" => get(labels, a, a),
                                       "remove_url" => history_query_without(req, "action", a)))
    end
    for u in us
        u.pk in user_ids && push!(active, Dict{String,Any}("id" => "id_user", "label" => gettext("User"), "value" => user_display_name(u),
                                                           "remove_url" => history_query_without(req, "user", string(u.pk))))
    end
    for (k, v) in (("timestamp_from", from), ("timestamp_to", to))
        v === nothing || push!(active, Dict{String,Any}("id" => "id_timestamp", "label" => gettext("Date"), "value" => string(v),
                                                        "remove_url" => history_query_without(req, k, nothing)))
    end
    commenting_v in ("true", "false") &&
        push!(active, Dict{String,Any}("id" => "id_is_commenting_action", "label" => gettext("Is commenting action"),
                                       "value" => commenting_v == "true" ? gettext("Yes") : gettext("No"),
                                       "remove_url" => history_query_without(req, "is_commenting_action", nothing)))
    isempty(label) || push!(active, Dict{String,Any}("id" => "id_label", "label" => gettext("Name"), "value" => label,
                                                     "remove_url" => history_query_without(req, "label", nothing)))
    cts = content_types === nothing ? Any[] : content_types
    object_type === nothing || push!(active, Dict{String,Any}("id" => "id_object_type", "label" => gettext("Type"),
                                                              "value" => (ct = findfirst(c -> c.id == object_type, cts); ct === nothing ? string(object_type) : content_type_label(cts[ct])),
                                                              "remove_url" => history_query_without(req, "object_type", nothing)))
    filters = Dict{String,Any}(
        "actions" => Any[Dict{String,Any}("value" => a, "label" => l, "checked" => a in actions) for (a, l) in choices],
        "users" => Any[Dict{String,Any}("value" => string(u.pk), "label" => user_display_name(u), "checked" => u.pk in user_ids) for u in us],
        "timestamp_from" => from === nothing ? "" : string(from), "timestamp_to" => to === nothing ? "" : string(to),
        "commenting" => commenting, "is_commenting_action" => commenting_v, "site" => site, "label" => label,
        "object_types" => Any[Dict{String,Any}("value" => string(c.id), "label" => content_type_label(c), "selected" => c.id == object_type) for c in cts],
        "active" => active)
    # (each pill's remove link, and the results view's URL its swap loads: Wagtail's active filters)
    for f in active
        f["swap_url"] = results_url === nothing ? f["remove_url"] : swap_results_url(f["remove_url"], results_url)
    end
    filters["results_url"] = something(results_url, "")
    apply, filters
end
"The request's query string without one filter value (`nothing`: all of that key's) nor the page."
function history_query_without(req, key, value)
    parts = String[]
    for (k, vs) in req.GET.data
        k == "p" && continue
        for v in vs
            (k == key && (value === nothing || v == value)) && continue
            push!(parts, Juango.urlquote(k) * "=" * Juango.urlquote(v))
        end
    end
    req.path * (isempty(parts) ? "" : "?" * join(parts, "&"))
end

"A listing URL (`path?query`) with the results view's path instead of its own."
function swap_results_url(url, results_url)
    i = findfirst('?', url)
    i === nothing ? results_url : results_url * url[i:end]
end

"A content type's name in the site history (Wagtail's `get_content_type_label`): its model's verbose name, else its model name."
function content_type_label(ct)
    ct === nothing && return gettext("Unknown content type")
    T = Juango.model_class(ct)
    T === nothing ? uppercasefirst(string(ct.model)) : uppercasefirst(string(modelmeta(T).verbose_name))
end

"The users of some entries, by key, in one query (deleted users missing)."
function history_users(entries)
    ids = unique(Any[e.user_id for e in entries if e.user_id !== nothing])
    isempty(ids) ? Dict{Any,Any}() : Dict{Any,Any}(u.pk => u for u in filter(user_queryset(); pk__in = ids))
end

"""
The rows of an object's history (Wagtail's ActionColumn, LogEntryUserColumn and DateColumn): each entry's message, its
status (\"Live version\", \"Current draft\" for a draft-state object), comment, user, time, and the links of its revision
(`urls`: functions `edit()`, `view(rev_id)`, `revert(rev_id)`, `compare(a, b)` (`b` an id or "latest"), `unschedule(rev_id)`, or nothing each).
"""
function history_rows(@nospecialize(obj), entries; urls, can_unschedule::Bool, revisions::Bool, draftstate::Bool, previewable::Bool)
    users = history_users(entries)
    # (each revision's previous one: the object's revisions, in one query)
    prev = Dict{Any,Any}()
    revs = Dict{Any,Any}()
    if revisions && any(e -> e.revision_id !== nothing, entries)
        all_revs = collect(is_page(obj) ? order_by(page_revisions(obj), "created_at", "id") : order_by(object_revisions(obj), "created_at", "id"))
        for (i, r) in enumerate(all_revs)
            revs[r.id] = r
            prev[r.id] = i == 1 ? nothing : all_revs[i - 1].id
        end
    end
    rows = Any[]
    for e in entries
        e isa PageLogEntry && (instance_cache(e)[:_cms_page] = obj)      # (Wagtail's select_related("page"))
        status = nothing
        if draftstate
            # (as Wagtail's: an entry without a revision matches an object without one)
            if e.action == "wagtail.publish" && isequal(e.revision_id, obj.live_revision_id)
                status = gettext("Live version")
            elseif e.content_changed && isequal(e.revision_id, obj.latest_revision_id)
                status = gettext("Current draft")
            end
        end
        actions = Any[]
        if revisions && e.revision_id !== nothing && e.content_changed && e.action != "wagtail.publish"
            rid = e.revision_id
            previewable && urls.view !== nothing && push!(actions, Dict{String,Any}("url" => urls.view(rid), "label" => gettext("Preview")))
            if rid == obj.latest_revision_id
                urls.edit === nothing || push!(actions, Dict{String,Any}("url" => urls.edit(), "label" => gettext("Edit")))
            elseif urls.revert !== nothing
                push!(actions, Dict{String,Any}("url" => urls.revert(rid), "label" => gettext("Review this version")))
            end
            if urls.compare !== nothing
                p = get(prev, rid, nothing)
                p === nothing || push!(actions, Dict{String,Any}("url" => urls.compare(p, rid), "label" => gettext("Compare with previous version")))
                rid != obj.latest_revision_id &&
                    push!(actions, Dict{String,Any}("url" => urls.compare(rid, "latest"), "label" => gettext("Compare with current version")))
            end
            r = get(revs, rid, nothing)
            if urls.unschedule !== nothing && r !== nothing && r.approved_go_live_at !== nothing && can_unschedule
                push!(actions, Dict{String,Any}("url" => urls.unschedule(rid), "label" => gettext("Cancel scheduled publish")))
            end
        end
        push!(rows, Dict{String,Any}("entry" => e, "message" => log_entry_message(e), "comment" => log_entry_comment(e), "status" => status,
                                     "actions" => actions, "user" => log_entry_user_display_name(e; users = users),
                                     "timestamp" => render_timestamp(e.timestamp)))
    end
    rows
end

"""
An object's history (Wagtail's HistoryView's listing): its entries filtered and paginated, as the template has them.
`index_url`: the history's URL (the pagination's links, also from the results view); `results_url`: its results view's.
"""
function history_context(req, @nospecialize(obj), base_qs; commenting::Bool = false, index_url = req.path, results_url = nothing, kw...)
    base_qs = latest_by_uuid_and_action(base_qs)
    apply, filters = history_filters(req, base_qs; commenting = commenting, results_url = results_url)
    qs = order_by(apply(base_qs), "-timestamp", "-id")
    paginator = Juango.Paginator(qs, HISTORY_PER_PAGE)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    entries = collect(page_obj.object_list)
    (; object = obj, page_obj = page_obj, object_list = entries, rows = history_rows(obj, entries; kw...), filters = filters,
     is_filtering = !isempty(filters["active"]), items_count = paginator.count, index_url = index_url, results_url = something(results_url, ""),
     prev_url = page_obj.has_previous ? index_url * images_query_with(req, "p" => page_obj.number - 1) : nothing,
     next_page_url = page_obj.has_next ? index_url * images_query_with(req, "p" => page_obj.number + 1) : nothing)
end

# --- a page's history (Wagtail's PageHistoryView) -------------------------------------------------------------------------

function page_history_view(req::Request; page_id, results_only::Bool = false)
    page = admin_page(page_id)
    perms = page_permissions(page, req.user)
    (can_publish(perms) || can_edit(perms)) || throw(Juango.PermissionDenied())
    title = admin_display_title(page)
    urls = (; edit = () -> admin_url("edit"; page_id = page.id),
            view = rid -> admin_url("revisions_view"; page_id = page.id, revision_id = rid),
            revert = rid -> admin_url("revisions_revert"; page_id = page.id, revision_id = rid),
            compare = (a, b) -> admin_url("revisions_compare"; page_id = page.id, revision_id_a = string(a), revision_id_b = string(b)),
            unschedule = rid -> admin_url("revisions_unschedule"; page_id = page.id, revision_id = rid))
    ctx = history_context(req, page, filter(objects(PageLogEntry); page_id = page.id); commenting = true, urls = urls,
                          can_unschedule = can_unschedule(perms), revisions = true, draftstate = true, previewable = is_previewable(page),
                          index_url = admin_url("history"; page_id = page.id), results_url = admin_url("history_results"; page_id = page.id))
    results_only && return render_admin(req, "shared/history_listing.html", gettext("History"); page = page, ctx...)
    crumbs = breadcrumbs(req, page)
    push!(crumbs, Dict{String,Any}("title" => gettext("History"), "url" => "", "sublabel" => title))
    render_admin(req, "pages/history.html", gettext("History"); page = page, subtitle = title, breadcrumbs = crumbs,
                 edit_url = can_edit(perms) ? admin_url("edit"; page_id = page.id) : nothing, ctx...)
end

page_history_results_view(req::Request; page_id) = page_history_view(req; page_id = page_id, results_only = true)

# --- the history of a ModelViewSet's object, a snippet's too (Wagtail's generic HistoryView) ---------------------------------

function viewset_history_view(vs::ModelViewSet, req::Request; pk, results_only::Bool = false)
    obj = viewset_object(vs, req, pk)
    # (Wagtail's HistoryView: any of add, change, delete; a snippet's view permission too, as its SnippetViewSet's)
    vs.templates == "snippets" ? require_vs_permission(vs, req, "add", "change", "delete", "view") :
                                 require_vs_permission(vs, req, "add", "change", "delete")
    T = vs.model
    rev = is_revision_model(T)
    pv = previewable_model(T) && is_previewable(obj)
    urls = (; edit = vs_can(vs, req, "change") ? (() -> viewset_url(vs, "edit", obj)) : nothing,
            view = pv ? (rid -> viewset_url(vs, "revisions_view", obj; revision_id = rid)) : nothing,
            revert = rev && vs_can(vs, req, "change") ? (rid -> viewset_url(vs, "revisions_revert", obj; revision_id = rid)) : nothing,
            compare = rev ? ((a, b) -> viewset_url(vs, "revisions_compare", obj; revision_id_a = string(a), revision_id_b = string(b))) : nothing,
            unschedule = is_draftstate_model(T) ? (rid -> viewset_url(vs, "revisions_unschedule", obj; revision_id = rid)) : nothing)
    ctx = history_context(req, obj, get_logs_for_instance(obj); urls = urls, can_unschedule = vs_can(vs, req, "publish"),
                          revisions = rev, draftstate = is_draftstate_model(T), previewable = pv,
                          index_url = viewset_url(vs, "history", obj), results_url = viewset_url(vs, "history_results", obj))
    results_only && return render_admin(req, "shared/history_listing.html", gettext("History"); model = T, ctx...)
    title = latest_str(obj)
    crumbs = viewset_breadcrumbs(vs)
    crumbs[end]["url"] = viewset_url(vs, index_view_name(vs))
    vs_can(vs, req, "change") && push!(crumbs, Dict{String,Any}("url" => viewset_url(vs, "edit", obj), "title" => title))
    push!(crumbs, Dict{String,Any}("url" => "", "title" => gettext("History"), "sublabel" => title))
    render_admin(req, "snippets/history.html", gettext("History"); model = T, header_icon = vs.icon, subtitle = title,
                 edit_url = viewset_url(vs, "edit", obj), breadcrumbs = crumbs, ctx...)
end
viewset_history_results_view(vs::ModelViewSet, req::Request; pk) = viewset_history_view(vs, req; pk = pk, results_only = true)

# --- the site history (Wagtail's LogEntriesView report) ---------------------------------------------------------------------

"The edit URL of an object in the editor for a user, or nothing (the admin URL finder's: admin/url_finder.jl)."
admin_edit_url(@nospecialize(obj), user) = obj === nothing ? nothing : get_edit_url(AdminURLFinder(user), obj)

"The log models' entries the user may see, each filtered (`apply`), merged by time, the latest first: `(model index, id)`s."
function site_history_keys(user, apply)
    models = log_entry_models()
    rows = Tuple{Any,Int,Any}[]
    for (i, L) in enumerate(models)
        for (id, t) in values_list(order_by(apply(log_entries_viewable_by_user(L, user))), :id, :timestamp)
            push!(rows, (t, i, id))
        end
    end
    sort!(rows; by = r -> (r[1], r[3]), rev = true)
    models, rows
end

function site_history_view(req::Request; results_only::Bool = false)
    user = req.user
    models = log_entry_models()
    viewable = Any[log_entries_viewable_by_user(L, user) for L in models]
    used_actions = Set{String}()
    user_ids = Set{Any}()
    ct_ids = Set{Any}()
    for qs in viewable
        union!(used_actions, log_entry_actions(qs))
        union!(user_ids, log_entry_user_ids(qs))
        union!(ct_ids, log_entry_content_type_ids(qs))
    end
    uids = collect(filter(!isnothing, user_ids))
    users = isempty(uids) ? Any[] : collect(order_by(filter(user_queryset(); pk__in = uids), "username"))
    cts = isempty(filter(!isnothing, ct_ids)) ? Any[] : collect(order_by(filter(objects(ContentType); id__in = collect(filter(!isnothing, ct_ids))), "model"))
    apply, filters = history_filters(req, nothing; commenting = true, site = true, users = users, content_types = cts,
                                     action_choices = [c for c in log_action_choices() if c[1] in used_actions],
                                     results_url = admin_url("site_history_results"))
    models, keys_ = site_history_keys(user, apply)
    export_format = get(req.GET, "export", "")
    if export_format in ("csv", "xlsx")
        return site_history_export(models, keys_, export_format)
    end
    paginator = Juango.Paginator(keys_, 50)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    page_keys = collect(page_obj.object_list)
    entries = site_history_entries(models, page_keys)
    users_by_id = history_users(entries)
    rows = Any[]
    for (e, inst) in log_entries_with_instances_of(entries)
        push!(rows, Dict{String,Any}("entry" => e, "label" => e.label, "message" => log_entry_message(e), "comment" => log_entry_comment(e),
                                     "content_type" => e isa PageLogEntry ? content_type_label(get_for_model(Page)) :
                                                       content_type_label(e.content_type_id === nothing ? nothing : first(filter(objects(ContentType); id = e.content_type_id))),
                                     "edit_url" => admin_edit_url(inst, user), "user" => log_entry_user_display_name(e; users = users_by_id),
                                     "timestamp" => render_timestamp(e.timestamp)))
    end
    q = isempty(req.query_string) ? "" : "?" * req.query_string
    ctx = (; results_only = results_only, object_list = entries, rows = rows, page_obj = page_obj, filters = filters, header_icon = "history",
           export_csv_url = req.path * (isempty(q) ? "?" : q * "&") * "export=csv",
           export_xlsx_url = req.path * (isempty(q) ? "?" : q * "&") * "export=xlsx",
           results_url = admin_url("site_history_results"),
           is_filtering = !isempty(filters["active"]), items_count = paginator.count,
           prev_url = page_obj.has_previous ? admin_url("site_history") * images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? admin_url("site_history") * images_query_with(req, "p" => page_obj.number + 1) : nothing,
           breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => gettext("Site history"))])
    render_admin(req, results_only ? "reports/site_history_results.html" : "reports/site_history.html", gettext("Site history"); ctx...)
end
site_history_results_view(req::Request) = site_history_view(req; results_only = true)

"The entries of some `(model index, id)` keys, in their order."
function site_history_entries(models, page_keys)
    byidx = Dict{Int,Vector{Any}}()
    for (_, i, id) in page_keys
        push!(get!(byidx, i, Any[]), id)
    end
    found = Dict{Tuple{Int,Any},Any}()
    for (i, ids) in byidx
        for e in filter(objects(models[i]); id__in = ids)
            found[(i, e.id)] = e
        end
    end
    Any[found[(i, id)] for (_, i, id) in page_keys if haskey(found, (i, id))]
end
"Entries (of any log models) with their objects (Wagtail's `with_instances`)."
function log_entries_with_instances_of(entries)
    out = Dict{Any,Any}()
    for L in unique(Any[typeof(e) for e in entries])
        es = Any[e for e in entries if typeof(e) === L]
        for (e, inst) in log_entries_with_instances(filter(objects(L); id__in = Any[e.id for e in es]))
            out[(L, e.id)] = inst
        end
    end
    Any[(e, get(out, (typeof(e), e.id), nothing)) for e in entries]
end

"The site history as a file (Wagtail's report export): ID, Name, Type, Action type, User, Date/Time."
function site_history_export(models, keys_, format)
    entries = site_history_entries(models, keys_)
    users = history_users(entries)
    headings = Any[gettext("ID"), gettext("Name"), gettext("Type"), gettext("Action type"), gettext("User"), gettext("Date/Time")]
    rows = Any[]
    for e in entries
        ct = e isa PageLogEntry ? get_for_model(Page) : (e.content_type_id === nothing ? nothing : first(filter(objects(ContentType); id = e.content_type_id)))
        label = log_action_exists(e.action) ? log_action_label(e.action) : e.action
        push!(rows, Any[string(log_entry_object_id(e)), e.label, content_type_label(ct), label, log_entry_user_display_name(e; users = users),
                        format == "xlsx" ? Juango.TimeZones.DateTime(e.timestamp isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(e.timestamp) : e.timestamp) :
                                           render_timestamp(e.timestamp)])
    end
    fname = "audit-log-" * Dates.format(Dates.today(), "yyyy-mm-dd")
    format == "xlsx" && return Juango.XlsxResponse(vcat([headings], rows); filename = fname * ".xlsx")
    io = IOBuffer()
    for row in vcat([headings], rows)
        print(io, join((Juango.csv_field(string(v)) for v in row), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv; charset=utf-8")
    Juango.setheader!(r, "Content-Disposition", Juango.content_disposition(fname * ".csv"; attachment = true))
    r
end

"""
The sidebar's Reports menu (Wagtail's, order 9000): the site history, for those with pages to explore (Wagtail's
SiteHistoryReportMenuItem.is_shown), and the workflow reports; none of them, no menu.
"""
function reports_menu_item(req)
    children = Any[]
    (exists(filter(objects(Page); depth = 1)) && explorable_root_page(req.user) !== nothing) &&   # (no page tree: nothing to explore)
        push!(children, Dict{String,Any}("label" => gettext("Site history"), "url" => admin_url("site_history"), "name" => "site-history",
                                         "icon" => "history", "classname" => ""))
    append!(children, reports_menu_children(req))
    isempty(children) && return nothing
    Dict{String,Any}("label" => gettext("Reports"), "name" => "reports", "children" => children, "icon_name" => "site")
end
"More reports' items (workflows.jl and search_promotions/admin.jl add their own)."
reports_menu_children(req) = vcat(workflow_report_menu_items(req), search_terms_report_menu_items(req))

# --- comparing revisions (Wagtail's RevisionsCompareView, compare.jl) and unscheduling a page's ------------------------------

"A version to compare (Wagtail's `_get_revision_and_heading`): \"live\" (the object), \"earliest\", \"latest\" or a revision's id."
function compare_version(@nospecialize(obj), revs, revision_id)
    revision_id == "live" && return obj, gettext("Live")
    r, heading = if revision_id == "earliest"
        first(order_by(revs, "created_at", "id")), gettext("Earliest")
    elseif revision_id == "latest"
        last(collect(order_by(revs, "created_at", "id"))), gettext("Latest")
    else
        r_ = first(filter(revs; id = something(tryparse(Int, string(revision_id)), 0)))
        r_, r_ === nothing ? "" : render_timestamp(r_.created_at)
    end
    r === nothing && throw(Http404("No revision $revision_id"))
    revision_object(r), heading
end
"The changed comparisons of two versions by an edit handler as `user` sees it (Wagtail's `_get_comparison`, of the panel bound to the request)."
changed_comparisons(handler, @nospecialize(T), a, b, user) =
    Any[c for c in object_comparisons(panel_for_user(handler, user), T, a, b) if Juango.has_changed(c)]

function page_revisions_compare_view(req::Request; page_id, revision_id_a, revision_id_b)
    page = admin_page(page_id)
    perms = page_permissions(page, req.user)
    (can_publish(perms) || can_edit(perms)) || throw(Juango.PermissionDenied())
    a, ha = compare_version(page, page_revisions(page), revision_id_a)
    b, hb = compare_version(page, page_revisions(page), revision_id_b)
    title = admin_display_title(page)
    crumbs = breadcrumbs(req, page)
    push!(crumbs, Dict{String,Any}("title" => gettext("History"), "url" => admin_url("history"; page_id = page.id)))
    push!(crumbs, Dict{String,Any}("title" => gettext("Compare"), "url" => "", "sublabel" => title))
    render_admin(req, "shared/revisions/compare.html", gettext("Compare"); object = page, subtitle = title, breadcrumbs = crumbs,
                 edit_url = admin_url("edit"; page_id = page.id), revision_a = a, revision_a_heading = ha, revision_b = b,
                 revision_b_heading = hb, comparison = changed_comparisons(edit_handler(typeof(page)), typeof(page), a, b, req.user))
end

function viewset_revisions_compare_view(vs::ModelViewSet, req::Request; pk, revision_id_a, revision_id_b)
    is_revision_model(vs.model) || throw(Http404("Not a revision model"))
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "change", "publish")
    a, ha = compare_version(obj, object_revisions(obj), revision_id_a)
    b, hb = compare_version(obj, object_revisions(obj), revision_id_b)
    title = string(obj)
    crumbs = viewset_breadcrumbs(vs)
    crumbs[end]["url"] = viewset_url(vs, index_view_name(vs))
    push!(crumbs, Dict{String,Any}("url" => viewset_url(vs, "edit", obj), "title" => title))
    push!(crumbs, Dict{String,Any}("url" => viewset_url(vs, "history", obj), "title" => gettext("History")))
    push!(crumbs, Dict{String,Any}("url" => "", "title" => gettext("Compare"), "sublabel" => title))
    render_admin(req, "shared/revisions/compare.html", gettext("Compare"); object = obj, subtitle = title, breadcrumbs = crumbs,
                 header_icon = vs.icon, edit_url = viewset_url(vs, "edit", obj), revision_a = a, revision_a_heading = ha, revision_b = b,
                 revision_b_heading = hb, comparison = changed_comparisons(viewset_edit_handler(vs), vs.model, a, b, req.user))
end

"Cancel a page revision's scheduled publication (Wagtail's pages RevisionsUnscheduleView): to its history."
function page_revisions_unschedule_view(req::Request; page_id, revision_id)
    page = admin_page(page_id)
    can_unschedule(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    rev = page_revision(page, revision_id)
    title = admin_display_title(page)
    if req.method == "POST"
        rev.approved_go_live_at = nothing
        save!(rev; update_fields = [:approved_go_live_at])     # (logs wagtail.schedule.cancel: audit_log.jl)
        Juango.Messages.success!(req, fmt("Version %(revision_id)s of \"%(object)s\" unscheduled.", (; revision_id = rev.id, object = title));
                                 fail_silently = true)
        return redirect_to(something(next_url(req), admin_url("history"; page_id = page.id)))
    end
    render_admin(req, "generic/confirm_unschedule.html", gettext("Unschedule page"); object = page, revision = rev, object_title = title,
                 action_url = req.path, next = next_url(req), breadcrumbs = breadcrumbs(req, page))
end

cms_history_admin_urls(v) = Any[
    Juango.path("pages/<int:page_id>/history/", v(page_history_view); name = "history"),
    Juango.path("pages/<int:page_id>/history/results/", v(page_history_results_view); name = "history_results"),
    Juango.path("pages/<int:page_id>/revisions/<int:revision_id>/unschedule/", v(page_revisions_unschedule_view); name = "revisions_unschedule"),
    Juango.re_path(raw"^pages/(?P<page_id>\d+)/revisions/compare/(?P<revision_id_a>live|earliest|\d+)\.\.\.(?P<revision_id_b>live|latest|\d+)/$",
                   v(page_revisions_compare_view); name = "revisions_compare"),
    Juango.path("reports/site-history/", v(site_history_view); name = "site_history"),
    Juango.path("reports/site-history/results/", v(site_history_results_view); name = "site_history_results"),
]
