# Reports (Wagtail's wagtail.admin.views.reports): a reusable ReportView (a filtered, paginated listing with a CSV and XLSX
# export: Wagtail's ReportView with its SpreadsheetExportMixin), PageReportView's defaults for page listings, and the
# built-in page reports of the Reports menu:
#
#     cmsadmin:locked_pages          reports/locked/            the locked pages the user may change (or locked themselves)
#     cmsadmin:aging_pages           reports/aging-pages/       the published pages the user may publish, the oldest first
#     cmsadmin:page_types_usage      reports/page-types-usage/  each page type with its number of pages and its last edited one
#
# Each has a results view (`..._results`): the listing alone, as the filters reload it.
#
#     const UNPUBLISHED = PageReportView(; page_title = "Pages with unpublished changes", header_icon = "doc-empty-inverse",
#         index_url_name = "cmsadmin:unpublished_changes_report", index_results_url_name = "cmsadmin:unpublished_changes_report_results",
#         queryset = req -> filter(objects(Page); has_unpublished_changes = true),
#         list_export = vcat(PAGE_REPORT_LIST_EXPORT, ["last_published_at"]), export_headings = Dict("last_published_at" => "Last Published"))
#     register_hook!(() -> report_urls(UNPUBLISHED, "reports/unpublished-changes/"; name = "unpublished_changes_report"), "register_admin_urls")

"""
    ReportView(; page_title, queryset, kw...)

A report (Wagtail's `ReportView`): a listing of the objects `queryset(req)` gives (a queryset, or a vector), filtered,
`paginate_by` (50) a page, and exported as CSV or XLSX (`?export=csv|xlsx`; a POST when `export_requires_post`). Mount it
with `report_urls` (or `report_view`). Options, as Wagtail's attributes:

- `page_title`, `header_icon`, `index_url_name` and `index_results_url_name` (URL names, `"cmsadmin:..."`: the filters' and
  the pills' URLs), `template_name` (`cms/admin/reports/base_report.html`) and `results_template_name` (the listing:
  `cms/admin/reports/base_report_results.html`, whose `results` and `no_results_message` blocks a template of yours extends).
- `model` (the headings' verbose names; the queryset's model by default), `filterset`: `name => Filter` pairs (Juango's
  FilterSet) or a function `(req, queryset) -> FilterSet`.
- `columns` (the default listing's: field paths, or `label => obj -> value`; the object's string by default).
- `list_export` (field paths, `"author__name"` or `"author.name"`, or `name => obj -> value`), `export_headings` (name =>
  heading; else the field's verbose name, else the name), `custom_field_preprocess` (name => `Dict("csv" => f, "xlsx" =>
  f)`, a function of the value or `nothing` for the value as it is), `custom_value_preprocess` (`Type => Dict(format =>
  f)` pairs, for the values of a type), `export_filename` (a string, or a function of the request), `export_requires_post`.
- `decorate_paginated_queryset = (req, objects) -> objects` (after paginating: what the page or the export shows).
- Permissions: `has_permission = user -> Bool`, or `permission_policy` with `permission_required` (one action) or
  `any_permission_required` (several); a user without it is sent to the dashboard.
- `context_object_name` (the objects' name in the context, besides `object_list`) and `extra_context = req -> Dict`.
"""
Base.@kwdef mutable struct ReportView
    page_title::String = ""
    header_icon::String = ""
    index_url_name::String = ""
    index_results_url_name::String = ""
    template_name::Any = "cms/admin/reports/base_report.html"
    results_template_name::Any = "cms/admin/reports/base_report_results.html"
    model::Any = nothing
    queryset::Any = nothing
    filterset::Any = nothing
    columns::Vector{Any} = Any[]
    list_export::Vector{Any} = Any[]
    export_headings::Dict{String,String} = Dict{String,String}()
    custom_field_preprocess::Dict{String,Dict{String,Any}} = Dict{String,Dict{String,Any}}()
    custom_value_preprocess::Vector{Pair{Any,Dict{String,Any}}} = Pair{Any,Dict{String,Any}}[]
    export_filename::Any = "spreadsheet-export"
    export_requires_post::Bool = false
    paginate_by::Int = 50
    decorate_paginated_queryset::Any = nothing
    has_permission::Any = nothing
    permission_policy::Any = nothing
    permission_required::Any = nothing
    any_permission_required::Vector{String} = String[]
    context_object_name::String = "object_list"
    extra_context::Any = nothing
    is_page_report::Bool = false
end

"PageReportView's exported columns (Wagtail's `PageReportView.list_export`): the title, the last update, the status and the type."
const PAGE_REPORT_LIST_EXPORT = Any["title", "latest_revision_created_at", "status_string" => status_string,
                                    "content_type.model_class._meta.verbose_name.title" => p -> page_report_type_label(p)]
"PageReportView's headings (Wagtail's `PageReportView.export_headings`)."
const PAGE_REPORT_EXPORT_HEADINGS = Dict("latest_revision_created_at" => "Updated", "status_string" => "Status",
                                         "content_type.model_class._meta.verbose_name.title" => "Type")
"A page's type as the page reports export it: its model's verbose name, title-cased (Wagtail's `verbose_name.title`)."
page_report_type_label(@nospecialize(p)) = (C = specific_class(p); titlecase(string(modelmeta(C === nothing ? Page : C).verbose_name)))

"""
    PageReportView(; kw...)

A report of pages (Wagtail's `PageReportView`): a `ReportView` of `Page`s with the explorer's columns (title, updated, type,
status) in `cms/admin/reports/base_page_report_results.html`, exporting `PAGE_REPORT_LIST_EXPORT` with
`PAGE_REPORT_EXPORT_HEADINGS` (the given `export_headings` are added to them). Its rows are in `page_rows` (each a Dict with
the `page` and what the explorer shows of it); a results template of yours extends
`cms/admin/reports/listing/list_page_report.html`'s `extra_columns` and `extra_page_data` blocks (`{{ page.last_published_at }}`).
"""
function PageReportView(; export_headings = Dict{String,String}(), kw...)
    h = merge(Dict{String,String}(PAGE_REPORT_EXPORT_HEADINGS), Dict{String,String}(string(k) => string(v) for (k, v) in export_headings))
    ReportView(; model = Page, results_template_name = "cms/admin/reports/base_page_report_results.html", list_export = copy(PAGE_REPORT_LIST_EXPORT),
               context_object_name = "pages", is_page_report = true, export_headings = h, kw...)
end

# --- permissions, the queryset and the filters ------------------------------------------------------------------------------

"Whether the user may see the report (Wagtail's PermissionCheckedMixin)."
function report_permitted(rv::ReportView, user)
    rv.has_permission === nothing || return rv.has_permission(user) === true
    p = rv.permission_policy
    p === nothing && return true
    rv.permission_required === nothing || return user_has_permission(p, user, string(rv.permission_required))
    isempty(rv.any_permission_required) || return user_has_any_permission(p, user, rv.any_permission_required)
    true
end

"The report's model: its `model`, else its queryset's."
report_model(rv::ReportView, qs) = rv.model !== nothing ? rv.model : qs isa AbstractVector ? nothing : Juango.queryset_model(qs)

"The report's FilterSet, bound to the request (or nothing)."
function report_filterset(rv::ReportView, req, qs)
    fc = rv.filterset
    fc === nothing && return nothing
    fc isa AbstractVector && return Juango.FilterSet(report_model(rv, qs), fc; data = req.GET, queryset = qs, request = req)
    fc(req, qs)
end

# --- the export (Wagtail's SpreadsheetExportMixin) -----------------------------------------------------------------------------

"An exported column's name (its `export_headings` and `custom_field_preprocess` key)."
report_export_name(col) = col isa Pair ? string(col.first) : string(col)

"An exported column's heading (Wagtail's `get_heading`): `export_headings`, else the field's verbose name, else the name."
function report_export_heading(rv::ReportView, @nospecialize(T), col)
    name = report_export_name(col)
    haskey(rv.export_headings, name) && return rv.export_headings[name]
    col isa Pair && return name
    (T === nothing || !(T isa Type && T <: Juango.Model)) && return name
    parts = split(replace(name, "." => "__"), "__")
    f = nothing
    for (i, p) in enumerate(parts)
        f = Juango.findfield(modelmeta(T), Symbol(p))
        f === nothing && return name
        i < length(parts) && (f.kind in (:fk, :o2o) ? (T = Juango.related_model(f)) : return name)
    end
    uppercasefirst(Juango.label(f))
end

"An exported value (Wagtail's `to_row_dict`, `multigetattr`): a field path (`author__name`, `author.name`), or `name => obj -> value`."
function report_export_value(@nospecialize(obj), col)
    col isa Pair && return col.second(obj)
    obj isa AbstractDict && return get(obj, string(col), nothing)
    v = field_path_value(obj, replace(string(col), "." => "__"))
    v isa Function ? v(obj) : v
end

"""
A value made ready for a format (Wagtail's `preprocess_field_value`): the column's `custom_field_preprocess`, else the
first `custom_value_preprocess` of its type, else the default (CSV: text; XLSX: dates and numbers as they are, datetimes in
UTC without their zone, lists joined).
"""
function report_preprocess(rv::ReportView, name, v, format)
    d = get(rv.custom_field_preprocess, name, nothing)
    if d !== nothing && haskey(d, format)
        f = d[format]
        return f === nothing ? v : f(v)
    end
    for (T, d) in rv.custom_value_preprocess
        if v isa T && haskey(d, format)
            f = d[format]
            return f === nothing ? v : f(v)
        end
    end
    format == "xlsx" ? export_xlsx_value(v) : export_csv_text(v)
end

"The export's file name, without its extension (Wagtail's `get_filename`)."
report_filename(rv::ReportView, req) = string(rv.export_filename isa Function ? rv.export_filename(req) : rv.export_filename)

"The objects as a CSV or XLSX download (Wagtail's `as_spreadsheet`)."
function report_spreadsheet(rv::ReportView, req, objs, @nospecialize(T), format)
    headings = Any[report_export_heading(rv, T, c) for c in rv.list_export]
    rows = Vector{Any}[headings]
    for o in objs
        push!(rows, Any[report_preprocess(rv, report_export_name(c), report_export_value(o, c), format) for c in rv.list_export])
    end
    fname = report_filename(rv, req)
    format == "xlsx" && return Juango.XlsxResponse(rows; filename = fname * ".xlsx")
    io = IOBuffer()
    for row in rows
        print(io, join((Juango.csv_field(v === nothing ? "" : string(v)) for v in row), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv")
    Juango.setheader!(r, "Content-Disposition", "attachment; filename=\"" * fname * ".csv\"")
    r
end

"The request's URL with `export=<format>` (Wagtail's `get_export_url`), or without it (`get_non_export_url`)."
function report_export_url(req, format)
    parts = String[Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, vs) in req.GET.data if k != "export" for v in vs]
    format === nothing || push!(parts, "export=" * format)
    req.path * "?" * join(parts, "&")
end

# --- the view ----------------------------------------------------------------------------------------------------------------

"The default listing's cells of an object: its columns' values (or its string)."
function report_cells(rv::ReportView, @nospecialize(obj))
    isempty(rv.columns) && return Any[latest_str(obj)]
    Any[listing_value_text(report_export_value(obj, c)) for c in rv.columns]
end

"The rows of a page report: what the explorer shows of each page, with the page (as its own type) and its lock."
function page_report_rows(req, pages)
    Any[merge!(page_row(req, p), Dict{String,Any}("page" => p, "locked_at" => p.locked_at, "locked_by_id" => p.locked_by_id,
                                                  "locked_by_you" => p.locked && p.locked_by_id !== nothing && p.locked_by_id == req.user.pk,
                                                  "can_unlock" => can_unlock(page_permissions(p, req.user))))
        for p in pages]
end

"""
    report_view(rv, req; results_only = false)

A report's page (Wagtail's `ReportView.get`/`post`), or with `results_only` its listing alone, or its export: a GET with
`?export=` (a POST when `export_requires_post`); a POST that isn't an export goes back to the listing.
"""
function report_view(rv::ReportView, req::Request; results_only::Bool = false)
    report_permitted(rv, req.user) || throw(Juango.PermissionDenied())
    format = get(req.GET, "export", "")
    is_export = format in ("csv", "xlsx") && (req.method == "POST" || !rv.export_requires_post)
    req.method == "POST" && !is_export && return redirect_to(report_export_url(req, nothing))
    rv.queryset === nothing && throw(ArgumentError("ReportView: no queryset"))
    qs = rv.queryset(req)
    fs = qs isa AbstractVector ? nothing : report_filterset(rv, req, qs)
    fs === nothing || (qs = fs.qs)
    T = report_model(rv, qs)
    decorate(objs) = rv.decorate_paginated_queryset === nothing ? objs : rv.decorate_paginated_queryset(req, objs)
    is_export && return report_spreadsheet(rv, req, decorate(collect(qs)), T, format)
    paginator = Juango.Paginator(qs, rv.paginate_by)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    objs = decorate(collect(page_obj.object_list))
    index_url = isempty(rv.index_url_name) ? req.path : reverse_url(rv.index_url_name)
    results_url = isempty(rv.index_results_url_name) ? req.path : reverse_url(rv.index_results_url_name)
    pills = Any[]
    if fs !== nothing
        for (a, b) in zip(active_filters(nothing, req, fs, results_url), active_filters(nothing, req, fs, index_url))
            push!(pills, Dict{String,Any}("label" => a["field_label"], "value" => a["value"], "swap_url" => a["remove_url"],
                                          "remove_url" => b["remove_url"]))
        end
    end
    title = rv.page_title
    ctx = Dict{String,Any}(
        "view" => rv, "object_list" => objs, "page_obj" => page_obj, "paginator" => paginator, "results_only" => results_only,
        "header_icon" => rv.header_icon, "filters" => fs, "filters_html" => fs === nothing ? nothing : SafeString(filters_html(fs)),
        "active_filters" => pills, "is_filtering" => !isempty(pills), "items_count" => paginator.count,
        "index_url" => index_url, "index_results_url" => results_url,
        "results_template" => rv.results_template_name, "show_export_buttons" => !isempty(rv.list_export),
        "export_requires_post" => rv.export_requires_post,
        "xlsx_export_url" => report_export_url(req, "xlsx"), "csv_export_url" => report_export_url(req, "csv"),
        "columns" => isempty(rv.columns) ? Any[Dict("label" => gettext("Title"))] :
                     Any[Dict("label" => c isa Pair ? string(c.first) : report_export_heading(rv, T, c)) for c in rv.columns],
        "prev_url" => page_obj.has_previous ? req.path * images_query_with(req, "p" => page_obj.number - 1) : nothing,
        "next_page_url" => page_obj.has_next ? req.path * images_query_with(req, "p" => page_obj.number + 1) : nothing)
    rv.context_object_name == "object_list" || (ctx[rv.context_object_name] = objs)
    if rv.is_page_report
        ctx["page_rows"] = page_report_rows(req, objs)
    else
        ctx["rows"] = Any[Dict{String,Any}("object" => o, "cells" => report_cells(rv, o)) for o in objs]
    end
    results_only || (ctx["breadcrumbs"] = Any[Dict{String,Any}("url" => "", "title" => title)])
    rv.extra_context === nothing || merge!(ctx, Dict{String,Any}(string(k) => v for (k, v) in pairs(rv.extra_context(req))))
    templates(t) = t isa AbstractString ? [String(t)] : String[string(x) for x in t]
    render_admin(req, results_only ? templates(rv.results_template_name) : templates(rv.template_name), title;
                 (Symbol(k) => v for (k, v) in ctx)...)
end

"""
    report_urls(rv, route; name) -> URL patterns

A report's two URLs (Wagtail's `View.as_view()` and `View.as_view(results_only=True)`): `route` (named `name`) and
`route * "results/"` (`name * "_results"`). For the editor's URLs, return them from a `register_admin_urls` hook (they're
then in the `"cmsadmin"` namespace, behind the editor's login).
"""
report_urls(rv::ReportView, route::AbstractString; name::AbstractString) = Any[
    Juango.path(route, (req; kw...) -> report_view(rv, req); name = name),
    Juango.path(route * "results/", (req; kw...) -> report_view(rv, req; results_only = true); name = name * "_results"),
]

# --- the locked pages (Wagtail's LockedPagesView) ------------------------------------------------------------------------------

"The users who have locked pages, by username (Wagtail's `get_users_for_filter`)."
locked_pages_report_users() =
    Juango.distinct(order_by(filter(user_queryset(); pk__in = collect(Juango.distinct(values_list(filter(objects(Page); locked_by__isnull = false), :locked_by_id; flat = true)))),
                             Juango.username_field(Juango.get_user_model())))

"The locked pages report's filters (Wagtail's LockedPagesReportFilterSet): who locked them, when, and whether they're live."
locked_pages_report_filterset(req, qs) = Juango.FilterSet(Page, Pair{Symbol,Juango.Filter}[
    :locked_by => Juango.ModelChoiceFilter(; label = gettext("Locked by"),
                                           form_field = Juango.ModelChoiceField(locked_pages_report_users(); blank = true, empty_label = gettext("Anyone"),
                                                                                verbose_name = gettext("Locked by"))),
    :locked_at => Juango.DateFromToRangeFilter(; label = gettext("Locked at")),
    :live => Juango.BooleanFilter(; label = gettext("Live"))]; data = req.GET, queryset = qs, request = req)

"The pages the user may change, and those they locked, that are locked (Wagtail's `LockedPagesView.get_queryset`)."
function locked_pages_report_queryset(req)
    user = req.user
    changeable = values_list(pages_user_has_any_permission_for(user, ["change"]), :id; flat = true)
    qs = filter(objects(Page), Q(id__in = collect(changeable)) | Q(locked_by = user.pk); locked = true)
    order_by(qs, "path")
end

"The \"Locked pages\" report (Wagtail's LockedPagesView): for users with the unlock permission anywhere."
const LOCKED_PAGES_REPORT = PageReportView(;
    page_title = "Locked pages", header_icon = "lock", index_url_name = "cmsadmin:locked_pages",
    index_results_url_name = "cmsadmin:locked_pages_results", results_template_name = "cms/admin/reports/locked_pages_results.html",
    queryset = locked_pages_report_queryset, filterset = locked_pages_report_filterset,
    list_export = vcat(PAGE_REPORT_LIST_EXPORT, Any["locked_at", "locked_by"]),
    export_filename = req -> "locked-pages-report-" * Dates.format(Dates.today(), "yyyy-mm-dd"), export_requires_post = true,
    has_permission = u -> user_has_any_page_permission(u, ["unlock"]),
    decorate_paginated_queryset = (req, objs) -> Any[specific(p) for p in objs])

# --- the aging pages (Wagtail's AgingPagesView) ---------------------------------------------------------------------------------

"The page types of the aging pages report's type filter (Wagtail's `get_page_content_types(include_base_page_type = False)`)."
aging_pages_content_types() = filter(objects(ContentType); id__in = Any[get_for_model(T).id for T in page_models() if T !== Page])

"The aging pages report's filters (Wagtail's AgingPagesReportFilterSet): live, last published before a date, the page type."
aging_pages_report_filterset(req, qs) = Juango.FilterSet(Page, Pair{Symbol,Juango.Filter}[
    :live => Juango.BooleanFilter(; label = gettext("Live")),
    :last_published_at => Juango.DateTimeFilter(; lookup = "lte", label = gettext("Last published before")),
    :content_type => Juango.ModelChoiceFilter(; label = gettext("Type"),
                                              form_field = Juango.ModelChoiceField(order_by(aging_pages_content_types(), "app_label", "model"); blank = true,
                                                                                   label_from_instance = content_type_label, verbose_name = gettext("Type")))];
    data = req.GET, queryset = qs, request = req)

"The published pages the user may publish, the longest unpublished first (Wagtail's `AgingPagesView.get_queryset`)."
aging_pages_report_queryset(req) =
    order_by(exclude(pages_user_has_any_permission_for(req.user, ["publish"]); last_published_at__isnull = true), "last_published_at", "id")

"""
The aging pages of a page of the report with who published them last (Wagtail's `decorate_paginated_queryset`): each page's
latest \"wagtail.publish\" log entry's user, by username (`user N (deleted)` for one deleted), or \"\" for none.
"""
function aging_pages_decorate(req, pages)
    pages = collect(Any, pages)
    isempty(pages) && return pages
    annotate_approved_schedule!(pages)
    by_page = Dict{Any,Any}()
    for (pid, uid) in values_list(order_by(filter(objects(PageLogEntry); page_id__in = Any[p.id for p in pages], action = "wagtail.publish"),
                                           "-timestamp", "-id"), :page_id, :user_id)
        haskey(by_page, pid) || (by_page[pid] = uid)
    end
    uids = unique(Any[u for u in values(by_page) if u !== nothing])
    users = isempty(uids) ? Dict{Any,Any}() : Dict{Any,Any}(u.pk => u for u in filter(user_queryset(); pk__in = uids))
    for p in pages
        uid = get(by_page, p.id, nothing)
        c = instance_cache(p)
        c[:last_published_by] = uid
        c[:last_published_by_user] = uid === nothing ? "" : haskey(users, uid) ? Juango.get_username(users[uid]) : fmt("user %(id)s (deleted)", (; id = uid))
    end
    pages
end
"Who published an aging page last, as `aging_pages_decorate` found (\"\" for none)."
aging_page_last_published_by(@nospecialize(p)) = get(instance_cache(p), :last_published_by_user, "")

"The \"Aging pages\" report (Wagtail's AgingPagesView): for users who may add, change or publish pages anywhere."
const AGING_PAGES_REPORT = PageReportView(;
    page_title = "Aging pages", header_icon = "time", index_url_name = "cmsadmin:aging_pages",
    index_results_url_name = "cmsadmin:aging_pages_results", results_template_name = "cms/admin/reports/aging_pages_results.html",
    queryset = aging_pages_report_queryset, filterset = aging_pages_report_filterset,
    export_headings = Dict("status_string" => "Status", "last_published_at" => "Last published at",
                           "last_published_by_user" => "Last published by", "content_type" => "Type"),
    list_export = Any["title", "status_string" => status_string, "last_published_at",
                      "last_published_by_user" => p -> (s = aging_page_last_published_by(p); isempty(s) ? nothing : s),
                      "content_type" => p -> content_type_label(first(filter(objects(ContentType); id = p.content_type_id)))],
    export_requires_post = true, has_permission = u -> user_has_any_page_permission(u, ["add", "change", "publish"]),
    decorate_paginated_queryset = aging_pages_decorate)

# --- the page types usage (Wagtail's PageTypesUsageReportView) -----------------------------------------------------------------

"The sites as the site filter offers them (Wagtail's `_get_site_choices`): each site's root page's path => the site."
page_types_site_choices() = Pair{Any,Any}[string(s.root_page.path) => string(s) for s in objects(Site)]

"""
The page types usage report's filters (Wagtail's PageTypesUsageReportFilterSet): the pages' locale (`page_locale`, the content
languages) and their site (`site`, a site's root path; only when there are several sites).
"""
function page_types_usage_filterset(req, qs)
    filters = Pair{Symbol,Juango.Filter}[
        :page_locale => Juango.ChoiceFilter(; label = gettext("Locale"), method = (q, name, v) -> q,
                                            form_field = Juango.TypedChoiceField(vcat(Pair{Any,Any}["" => gettext("All")],
                                                                                      Pair{Any,Any}[k => v for (k, v) in content_language_list()]);
                                                                                 blank = true, empty_value = nothing, verbose_name = gettext("Locale")))]
    if count(objects(Site)) > 1
        push!(filters, :site => Juango.ChoiceFilter(; label = gettext("Site"), method = (q, name, v) -> q,
                                                    form_field = Juango.TypedChoiceField(vcat(Pair{Any,Any}["" => gettext("All")], page_types_site_choices());
                                                                                         blank = true, empty_value = nothing, verbose_name = gettext("Site"))))
    end
    Juango.FilterSet(ContentType, filters; data = req.GET, queryset = qs, request = req)
end
"Whether the site filter is offered (Wagtail's `sites_filter_enabled`: several sites)."
page_types_sites_filter_enabled(fs) = any(p -> p.first === :site, fs.filters)

"""
A page type of the page types usage report (Wagtail's annotated ContentType): its `content_type`, `name` (its model's verbose
name), `app_label`, `model`, the `count` of its pages and its `last_edited_page` (the latest revision first, then by title),
each within the locale and site filtered by.
"""
struct PageTypeUsage
    content_type::Any
    name::String
    app_label::String
    model::String
    count::Int
    last_edited_page::Any
end
Juango.tattr(u::PageTypeUsage, ::Val{S}) where {S} = getfield(u, S)

"The page types and their usage, the most used first (Wagtail's `PageTypesUsageReportView.get_queryset`), with the filters."
function page_types_usage_rows(req)
    page_ct = get_for_model(Page)
    cts = Any[get_for_model(T) for T in page_models()]
    # (the base page type only when there are pages of it, below the root)
    exists(filter(objects(Page); depth__gt = 1, content_type_id = page_ct.id)) || filter!(ct -> ct.id != page_ct.id, cts)
    fs = page_types_usage_filterset(req, filter(objects(ContentType); id__in = Any[ct.id for ct in cts]))
    form = fs.form
    lang = Juango.filter_value(form, :page_locale)
    site_root = page_types_sites_filter_enabled(fs) ? Juango.filter_value(form, :site) : nothing
    pages = objects(Page)
    lang === nothing || (pages = filter(pages; locale__language_code = lang))
    site_root === nothing || (pages = filter(pages; path__startswith = site_root))
    # (unordered: the pages' tree order would join the GROUP BY)
    counts = Dict{Any,Int}(r[:content_type_id] => Int(r[:n]) for r in annotate(values(order_by(pages), :content_type_id); n = Juango.Count(:id)))
    # (a type with no pages in the locale or site is left out, as Wagtail's filters by `pages__...`)
    (lang === nothing && site_root === nothing) || filter!(ct -> get(counts, ct.id, 0) > 0, cts)
    rows = PageTypeUsage[]
    for ct in cts
        T = Juango.model_class(ct)
        last_page = first(order_by(filter(pages; content_type_id = ct.id),
                                   Juango.Desc(Juango.F(:latest_revision_created_at); nulls_last = true), "title", "-id"))
        push!(rows, PageTypeUsage(ct, T === nothing ? string(ct.model) : string(modelmeta(T).verbose_name), string(ct.app_label), string(ct.model),
                                  get(counts, ct.id, 0), last_page === nothing ? nothing : specific(last_page)))
    end
    sort!(rows; by = r -> (-r.count, r.app_label, r.model))
    rows, fs
end

"The \"Page types usage\" report (Wagtail's PageTypesUsageReportView): for users who may add, change or publish pages anywhere."
const PAGE_TYPES_USAGE_REPORT = ReportView(;
    page_title = "Page types usage", header_icon = "doc-empty-inverse", index_url_name = "cmsadmin:page_types_usage",
    index_results_url_name = "cmsadmin:page_types_usage_results", results_template_name = "cms/admin/reports/page_types_usage_results.html",
    model = ContentType, export_requires_post = true,
    has_permission = u -> user_has_any_page_permission(u, ["add", "change", "publish"]))

"The page types usage report's page (its rows aren't a queryset: they're counted and sorted here)."
function page_types_usage_view(req::Request; results_only::Bool = false)
    rv = PAGE_TYPES_USAGE_REPORT
    report_permitted(rv, req.user) || throw(Juango.PermissionDenied())
    rows, fs = page_types_usage_rows(req)
    paginator = Juango.Paginator(rows, rv.paginate_by)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    objs = collect(page_obj.object_list)
    index_url, results_url = reverse_url(rv.index_url_name), reverse_url(rv.index_results_url_name)
    pills = Any[Dict{String,Any}("label" => a["field_label"], "value" => a["value"], "swap_url" => a["remove_url"], "remove_url" => b["remove_url"])
                for (a, b) in zip(active_filters(nothing, req, fs, results_url), active_filters(nothing, req, fs, index_url))]
    rows_ctx = Any[Dict{String,Any}("page_type" => u, "type_use_url" => u.count > 0 ? type_use_url(u.app_label, u.model) : nothing,
                                    "last_edited_title" => u.last_edited_page === nothing ? nothing : admin_display_title(u.last_edited_page),
                                    "last_edited_url" => u.last_edited_page !== nothing && can_edit(page_permissions(u.last_edited_page, req.user)) ?
                                                         admin_url("edit"; page_id = u.last_edited_page.id) : nothing,
                                    "last_edited_at" => u.last_edited_page === nothing ? nothing : u.last_edited_page.latest_revision_created_at,
                                    "locale" => u.last_edited_page !== nothing && i18n_enabled() ? locale_display_name(u.last_edited_page.locale) : nothing)
                   for u in objs]
    ctx = (; view = rv, object_list = objs, page_types = rows_ctx, page_obj = page_obj, paginator = paginator, results_only = results_only,
           header_icon = rv.header_icon, filters = fs, filters_html = SafeString(filters_html(fs)), active_filters = pills,
           is_filtering = !isempty(pills), items_count = paginator.count, index_url = index_url, index_results_url = results_url,
           results_template = rv.results_template_name, show_export_buttons = false, export_requires_post = true,
           prev_url = page_obj.has_previous ? req.path * images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? req.path * images_query_with(req, "p" => page_obj.number + 1) : nothing,
           breadcrumbs = results_only ? nothing : Any[Dict{String,Any}("url" => "", "title" => rv.page_title)])
    render_admin(req, results_only ? [rv.results_template_name] : [rv.template_name], rv.page_title; ctx...)
end

# --- the Reports menu's items and the URLs -------------------------------------------------------------------------------------

"The Reports menu's \"Locked pages\" (Wagtail's LockedPagesMenuItem, order 700): for users with the unlock permission."
locked_pages_menu_item(req) = MenuItem(gettext("Locked pages"), () -> admin_url("locked_pages"); name = "locked-pages", icon_name = "lock",
                                       order = 700, is_shown = r -> user_has_any_page_permission(r.user, ["unlock"]))
"The Reports menu's \"Aging pages\" (Wagtail's AgingPagesReportMenuItem, order 1100): unless `WAGTAIL_AGING_PAGES_ENABLED = false`."
aging_pages_menu_item(req) = MenuItem(gettext("Aging pages"), () -> admin_url("aging_pages"); name = "aging-pages", icon_name = "time",
                                      order = 1100, is_shown = r -> get(settings, :WAGTAIL_AGING_PAGES_ENABLED, true) !== false &&
                                                                    user_has_any_page_permission(r.user, ["add", "change", "publish"]))
"The Reports menu's \"Page types usage\" (Wagtail's PageTypesReportMenuItem, order 1200)."
page_types_usage_menu_item(req) = MenuItem(gettext("Page types usage"), () -> admin_url("page_types_usage"); name = "page-types-usage",
                                           icon_name = "doc-empty-inverse", order = 1200,
                                           is_shown = r -> user_has_any_page_permission(r.user, ["add", "change", "publish"]))

cms_reports_admin_urls(v) = Any[
    Juango.path("reports/locked/", v(req -> report_view(LOCKED_PAGES_REPORT, req)); name = "locked_pages"),
    Juango.path("reports/locked/results/", v(req -> report_view(LOCKED_PAGES_REPORT, req; results_only = true)); name = "locked_pages_results"),
    Juango.path("reports/aging-pages/", v(req -> report_view(AGING_PAGES_REPORT, req)); name = "aging_pages"),
    Juango.path("reports/aging-pages/results/", v(req -> report_view(AGING_PAGES_REPORT, req; results_only = true)); name = "aging_pages_results"),
    Juango.path("reports/page-types-usage/", v(page_types_usage_view); name = "page_types_usage"),
    Juango.path("reports/page-types-usage/results/", v(req -> page_types_usage_view(req; results_only = true)); name = "page_types_usage_results"),
]

"The `register_admin_urls` hooks' URL patterns, each view behind the editor's login (Wagtail's `register_admin_urls`)."
hook_admin_urls() = Any[Juango.wrap_view(p, cms_view) for f in get_hooks("register_admin_urls") for p in f()]
