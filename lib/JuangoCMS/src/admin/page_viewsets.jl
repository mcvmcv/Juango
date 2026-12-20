# Page viewsets (Wagtail's wagtail.admin.viewsets.pages): listings of the pages of a type with columns, filters, an order,
# a page size and CSV/XLSX exports of their own.
#
#     vs = JuangoCMS.PageListingViewSet("event_pages"; model = EventPage, icon = "calendar", add_to_admin_menu = true,
#                                       list_display = [page_listing_columns()..., "audience"], list_filter = ["audience"],
#                                       list_export = ["pk", "title", "audience", "date_from"])
#     register_page_viewset!(vs)        # cmsadmin:event_pages:index (pages/event_pages/... under the editor), :index_results,
#                                       # :choose_parent; a sidebar item
#
#     register_page_viewset!(PageViewSet(; model = EventPage, parent_models = [EventIndex], list_display = [...],
#                                        list_filter = ["audience"], ordering = ["date_from", "title"], list_per_page = 10))
#
# A PageListingViewSet is a flat listing (the whole tree's pages of the type) at URLs of its own. A PageViewSet has no URLs:
# it's the page type's in the editor's own views (Wagtail's page_viewset_registry). The pages of its type
# (`cmsadmin:type_use`) and the explorer's listing of a page of one of its `parent_models` (by default the type's parent
# types that allow only it, or its subtypes, under them) use its columns, filters, order, page size and exports; `views`
# replaces any of the page views by name (Wagtail's `<name>_view_class`), and `get_view_by_name` (`(vs, name, view) -> view`)
# wraps them. The editor's page views find their viewset by the page they're about (its type), the parent page (the
# explorer, add_subpage), or the type in their URL (add, choose_parent, type_use); a viewset for `Page` is the default one.

"""
The columns of the page listings (Wagtail's `PageListingViewSet.columns`): `\"title\"`, `\"updated\"`, `\"type\"` and
`\"status\"`. Add your own: `list_display = [page_listing_columns()..., \"audience\"]`.
"""
page_listing_columns() = Any["title", "updated", "type", "status"]
const PAGE_BASE_COLUMNS = ("title", "updated", "type", "status")

"""
    PageViewSet(; model = Page, list_display, list_filter, list_export, export_headings, export_filename, list_per_page,
                ordering, parent_models, icon, views, get_view_by_name)

A page type's views (Wagtail's PageViewSet): register it with `register_page_viewset!`. `list_display`: the listings'
columns (`page_listing_columns()` and field names of the type, or `ListColumn`s, or `label => page -> value`; the fields'
columns can be ordered by); `list_filter`: fields of the type to filter by (`?audience=private`); `list_export`: the fields
the CSV and XLSX exports have (`?export=csv`), headed by `export_headings` or the fields' names; `export_filename`: the
downloads' name (default: the type's table); `ordering`: the default order; `list_per_page`: the page size (50).
`parent_models`: the page types whose children the explorer lists with these (default: the type's parent types that allow
only it, or its subtypes). `views`: page views by name replacing the editor's (`\"edit\" => (req; page_id) -> ...`).
"""
mutable struct PageViewSet
    model::Any
    name::String
    listing_only::Bool              # a PageListingViewSet: URLs of its own, not the page type's viewset
    icon::String
    menu_label::String
    menu_name::String
    menu_order::Int
    add_to_admin_menu::Bool
    list_display::Vector{Any}
    list_filter::Vector{Any}
    list_export::Vector{Any}
    export_headings::Dict{String,String}
    export_filename::String
    list_per_page::Int
    ordering::Union{Nothing,Vector{String}}
    parent_models::Any              # (nothing: the default, worked out when it's registered)
    views::Dict{String,Any}
    get_view_by_name::Any
end
function PageViewSet(; model = Page, name = "", listing_only::Bool = false, icon = "", menu_label = nothing, menu_name = nothing,
                     menu_order::Integer = 0, add_to_admin_menu::Bool = false, list_display = nothing, columns = nothing, list_filter = Any[],
                     list_export = Any[], export_headings = Dict{String,String}(), export_filename = nothing, list_per_page::Integer = 50,
                     ordering = nothing, parent_models = nothing, views = Dict{String,Any}(), get_view_by_name = nothing)
    m = modelmeta(model)
    cols = something(list_display, columns, page_listing_columns())
    PageViewSet(model, string(name), listing_only, string(icon),
                menu_label === nothing ? uppercasefirst(string(m.verbose_name_plural)) : string(menu_label),
                menu_name === nothing ? string(name) : string(menu_name), Int(menu_order), add_to_admin_menu, collect(Any, cols),
                collect(Any, list_filter), collect(Any, list_export), Dict{String,String}(string(k) => string(v) for (k, v) in export_headings),
                export_filename === nothing ? string(m.table) : string(export_filename), Int(list_per_page),
                ordering === nothing ? nothing : String[string(o) for o in (ordering isa AbstractVector || ordering isa Tuple ? ordering : [ordering])],
                parent_models === nothing ? nothing : collect(Any, parent_models), Dict{String,Any}(string(k) => v for (k, v) in views),
                get_view_by_name)
end
"""
    PageListingViewSet(name; model, ...)

A flat listing of the pages of a type (Wagtail's PageListingViewSet), at URLs of its own once registered
(`register_page_viewset!`): `cmsadmin:<name>:index` (`pages/<name>/` under the editor's URLs), `:index_results` and
`:choose_parent` (where to add one). Takes PageViewSet's options, and `menu_label`, `menu_name`, `menu_order` and
`add_to_admin_menu` for a sidebar item.
"""
PageListingViewSet(name; kw...) = PageViewSet(; name = name, listing_only = true, kw...)
Base.show(io::IO, vs::PageViewSet) = print(io, vs.listing_only ? "PageListingViewSet(" : "PageViewSet(", nameof(vs.model),
                                           isempty(vs.name) ? "" : ", \"" * vs.name * "\"", ")")

# --- the registry (Wagtail's page_viewset_registry) ------------------------------------------------------------------------

"The registered page viewsets by page type, and by the parent page types whose children they list."
const PAGE_VIEWSETS = IdDict{Any,Any}()
const PAGE_VIEWSETS_BY_PARENT = IdDict{Any,Any}()
const PAGE_LISTING_VIEWSETS = Any[]
const BASE_PAGE_VIEWSET = Ref{Any}(nothing)

"""
The parent page types a viewset of type `T` lists the children of by default (Wagtail's `PageViewSet.parent_models`):
those of `T`'s allowed parent types whose allowed subpage types are all `T` or its subtypes; `[Page]` for Page.
"""
function default_parent_models(@nospecialize(T))
    T === Page && return Any[Page]
    Any[P for P in allowed_parent_page_models(T) if all(C -> is_subpage_model(C, T), allowed_subpage_models(P))]
end
"A viewset's parent page types: its own, else the default ones."
viewset_parent_models(vs::PageViewSet) = vs.parent_models === nothing ? default_parent_models(vs.model) : vs.parent_models

"""
    register_page_viewset!(vs) -> vs

Register a page viewset: a PageViewSet becomes its type's (and its subtypes', unless they have their own) in the editor's
page views; a PageListingViewSet gets its URLs and, with `add_to_admin_menu`, its sidebar item.
"""
function register_page_viewset!(vs::PageViewSet)
    if vs.listing_only
        isempty(vs.name) && throw(ArgumentError("a PageListingViewSet needs a name"))
        lock(Juango.REVERSE_LOCK) do
            push!(VIEWSET_PATTERNS, Juango.path("pages/" * vs.name * "/", Juango.include_urls(page_listing_patterns(vs); namespace = vs.name)))
            push!(PAGE_LISTING_VIEWSETS, vs)
            empty!(Juango.REVERSE_CACHE)
            empty!(Juango.NAMESPACE_CACHE)
        end
        vs.add_to_admin_menu && register_hook!(PageListingMenuItem(vs), "register_admin_menu_item"; order = vs.menu_order)
    else
        PAGE_VIEWSETS[vs.model] = vs
        for P in viewset_parent_models(vs)
            PAGE_VIEWSETS_BY_PARENT[P] = vs
        end
    end
    vs
end
"Take a PageViewSet out of the registry again (its type's views go back to the default ones)."
function unregister_page_viewset!(vs::PageViewSet)
    for d in (PAGE_VIEWSETS, PAGE_VIEWSETS_BY_PARENT)
        for k in [k for (k, v) in d if v === vs]
            delete!(d, k)
        end
    end
    nothing
end

"The default page viewset (Wagtail's `base_page_viewset`): one registered for Page, else the built-in one."
function default_page_viewset()
    vs = get(PAGE_VIEWSETS, Page, nothing)
    vs === nothing || return vs
    BASE_PAGE_VIEWSET[] === nothing && (BASE_PAGE_VIEWSET[] = PageViewSet())
    BASE_PAGE_VIEWSET[]
end
"""
    page_viewset_for_type(T) -> PageViewSet

The viewset of a page type (Wagtail's `page_viewset_registry.get_by_type`): its own, else its nearest parent type's, else
the default one.
"""
function page_viewset_for_type(@nospecialize(T))
    isempty(PAGE_VIEWSETS) && return default_page_viewset()
    R = T
    while R !== nothing
        vs = get(PAGE_VIEWSETS, R, nothing)
        vs === nothing || return vs
        R = modelmeta(R).parent
    end
    default_page_viewset()
end
"The viewset listing the children of a page of type `T` (Wagtail's `get_by_parent_model`), else the default one."
function page_viewset_for_parent(@nospecialize(T))
    isempty(PAGE_VIEWSETS_BY_PARENT) && return default_page_viewset()
    R = T
    while R !== nothing
        vs = get(PAGE_VIEWSETS_BY_PARENT, R, nothing)
        vs === nothing || return vs
        R = modelmeta(R).parent
    end
    default_page_viewset()
end
"The type of the page with key `id` (from its content type alone), Page for a stale one; a 404 when there's no such page."
function page_type_by_id(id)
    ct_id = first(values_list(filter(objects(Page); pk = id), :content_type_id; flat = true))
    ct_id === nothing && throw(Http404("No page $id"))
    T = model_class(get(objects(ContentType); id = ct_id))
    T === nothing ? Page : T
end

"""
A page view routed by its viewset (Wagtail's `page_viewset_registry.as_view`): the viewset found `by` the page in the URL
(`:page_id`), the parent page (`:parent_page_id`), the type (`:app_model`) or the default one (`:base`), whose view of
that name (its own `views`, else the editor's) is called, through its `get_view_by_name`.
"""
struct PageViewRouter
    name::String
    view::Any
    by::Symbol
end
function routed_page_viewset(by::Symbol, kw)
    (by === :base || isempty(PAGE_VIEWSETS)) && return default_page_viewset()
    if by === :page_id
        id = haskey(kw, :page_id) ? kw[:page_id] : kw[:page_to_move_id]
        return page_viewset_for_type(page_type_by_id(id))
    elseif by === :parent_page_id
        return page_viewset_for_parent(page_type_by_id(kw[:parent_page_id]))
    end
    page_viewset_for_type(page_type_of(kw[:app], kw[:model]))
end
"A page viewset's view of a name: its own (`views`), else `default`, through its `get_view_by_name`."
function page_viewset_view(vs::PageViewSet, name::AbstractString, default)
    v = get(vs.views, name, default)
    vs.get_view_by_name === nothing ? v : vs.get_view_by_name(vs, String(name), v)
end
(r::PageViewRouter)(req; kw...) = page_viewset_view(routed_page_viewset(r.by, kw), r.name, r.view)(req; kw...)

"The editor's page views, each with its name and how its viewset is found (filled the first time the URLs are made)."
const PAGE_VIEW_ROUTES = IdDict{Any,Tuple{String,Symbol}}()
function page_view_routes()
    isempty(PAGE_VIEW_ROUTES) || return PAGE_VIEW_ROUTES
    for (f, name, by) in Any[
            (explore_root_view, "index", :base), (explore_view, "index", :parent_page_id), (explore_results_view, "index_results", :parent_page_id),
            (page_search_view, "search", :base), (page_search_results_view, "search_results", :base),
            (create_view, "add", :app_model), (preview_on_add_view, "preview_on_add", :app_model), (choose_parent_view, "choose_parent", :app_model),
            (type_use_view, "content_type_use", :app_model), (type_use_results_view, "content_type_use_results", :app_model),
            (add_subpage_view, "add_subpage", :parent_page_id),
            (edit_view, "edit", :page_id), (preview_on_edit_view, "preview_on_edit", :page_id), (view_draft_view, "view_draft", :page_id),
            (delete_view, "delete", :page_id), (page_usage_view, "usage", :page_id), (unpublish_view, "unpublish", :page_id),
            (lock_view, "lock", :page_id), (unlock_view, "unlock", :page_id), (move_view, "move", :page_id),
            (move_confirm_view, "move_confirm", :page_id), (set_page_position_view, "set_page_position", :page_id),
            (copy_view, "copy", :page_id), (convert_alias_view, "convert_alias", :page_id), (set_privacy_view, "set_privacy", :page_id),
            (revisions_view_view, "revisions_view", :page_id), (revisions_revert_view, "revisions_revert", :page_id),
            (page_history_view, "history", :page_id), (page_history_results_view, "history_results", :page_id),
            (page_revisions_unschedule_view, "revisions_unschedule", :page_id), (page_revisions_compare_view, "revisions_compare", :page_id),
            (page_workflow_action_view, "workflow_action", :page_id), (page_collect_workflow_action_data_view, "collect_workflow_action_data", :page_id),
            (page_confirm_workflow_cancellation_view, "confirm_workflow_cancellation", :page_id),
            (page_workflow_preview_view, "workflow_preview", :page_id), (page_workflow_history_view, "workflow_history", :page_id),
            (page_workflow_history_detail_view, "workflow_history_detail", :page_id)]
        PAGE_VIEW_ROUTES[f] = (name, by)
    end
    PAGE_VIEW_ROUTES
end
"A view as the editor's URLs mount it: a page view routed by its viewset (PageViewRouter), any other as it is."
function page_routed(f)
    r = get(page_view_routes(), f, nothing)
    r === nothing ? f : PageViewRouter(r[1], f, r[2])
end

# --- what the listings take of a viewset: columns, filters, orders, exports -----------------------------------------------

"A field's label: its verbose name, else its name with spaces."
page_vs_field_label(f) = (v = string(something(f.verbose_name, "")); uppercasefirst(isempty(v) ? replace(string(f.name), "_" => " ") : v))
"A listing column of a page viewset (one not among the base columns), as ListColumn."
function page_vs_column(vs::PageViewSet, c)
    c isa ListColumn && return c
    c isa TableColumn && return table_column_list_column(c)
    c isa Pair && return ListColumn(string(c.first), string(c.first), nothing, c.second)
    s = string(c)
    f = Juango.findfield(modelmeta(vs.model), Symbol(s))
    f === nothing && return ListColumn(s, uppercasefirst(replace(s, "_" => " ")), nothing, s)
    ListColumn(s, page_vs_field_label(f), s, s)
end
"The viewset's columns besides the base ones (title, updated, type, status), and which base ones it leaves out."
page_vs_extra_columns(vs::PageViewSet) = ListColumn[page_vs_column(vs, c) for c in vs.list_display if !(c isa AbstractString && c in PAGE_BASE_COLUMNS)]
page_vs_hidden_columns(vs::PageViewSet) =
    Dict{String,Bool}(b => true for b in PAGE_BASE_COLUMNS if !any(c -> c isa AbstractString && c == b, vs.list_display))
"The orderings the viewset's own columns add (`audience`, `-audience`)."
page_vs_orderings(vs::PageViewSet) = String[o for c in page_vs_extra_columns(vs) if c.sort_key !== nothing for o in (c.sort_key, "-" * c.sort_key)]

"A page's value in a column (a field with choices: its choice's label)."
function page_vs_cell(col::ListColumn, @nospecialize(p))
    a = col.accessor
    a isa AbstractString || return (v = a(p); v isa SafeString ? v : listing_value_text(v))
    f = Juango.findfield(modelmeta(typeof(p)), Symbol(a))
    f === nothing && !hasproperty(p, Symbol(a)) && return ""
    v = field_path_value(p, a)
    if f !== nothing && f.choices isa AbstractVector && !isempty(f.choices)
        for (k, l) in f.choices
            string(k) == string(v) && return string(l)
        end
    end
    v isa SafeString ? v : listing_value_text(v)
end

"""
The viewset's filters (its `list_filter`, Wagtail's filterset of the type's fields): a function applying them, what the
template shows of each (`name`, `label`, its `choices` or a text input, `value`, `errors`), and the active ones (a pill each).
"""
function page_vs_filters(vs::PageViewSet, req)
    out = Any[]
    active = Any[]
    applied = Pair{Symbol,Any}[]
    for name in vs.list_filter
        n = string(name)
        f = Juango.findfield(modelmeta(vs.model), Symbol(n))
        label = f === nothing ? uppercasefirst(replace(n, "_" => " ")) : page_vs_field_label(f)
        raw = String(strip(get(req.GET, n, "")))
        choices = Any[]
        if f !== nothing && f.choices isa AbstractVector && !isempty(f.choices)
            choices = Any[Dict{String,Any}("value" => string(k), "label" => string(l), "checked" => string(k) == raw) for (k, l) in f.choices]
        elseif f !== nothing && f.kind === :bool
            choices = Any[Dict{String,Any}("value" => v, "label" => l, "checked" => v == raw) for (v, l) in (("true", gettext("Yes")), ("false", gettext("No")))]
        end
        errors = String[]
        if !isempty(raw)
            k = isempty(choices) ? nothing : findfirst(c -> c["value"] == raw, choices)
            if !isempty(choices) && k === nothing
                push!(errors, invalid_choice(raw))
            else
                push!(applied, Symbol(n) => (f !== nothing && f.kind === :bool ? raw == "true" : raw))
                push!(active, Dict{String,Any}("label" => label * ": " * (k === nothing ? raw : choices[k]["label"]), "param" => n,
                                               "clear_url" => explorer_url_without(req, n)))
            end
        end
        push!(out, Dict{String,Any}("name" => n, "label" => label, "choices" => choices, "value" => raw, "errors" => errors))
    end
    apply(qs) = isempty(applied) ? qs : filter(qs; applied...)
    apply, out, active
end

"A listing's URL with the request's parameters (in their order) but `drop` and the page number, then `add`."
function page_vs_url(req, base, drop = (), add = ())
    parts = String[Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, vs) in req.GET.data if !(k in drop) && k != "p" for v in vs]
    for (k, v) in add
        push!(parts, Juango.urlquote(k) * "=" * Juango.urlquote(v))
    end
    base * (isempty(parts) ? "" : "?" * join(parts, "&"))
end
"The export links of a listing with exports (`url`: the listing's, keeping its filters): XLSX and CSV."
page_vs_export_links(vs::PageViewSet, req, url) = isempty(vs.list_export) ? Any[] :
    Any[Dict{String,Any}("label" => gettext("Download XLSX"), "url" => page_vs_url(req, url, ("export",), ("export" => "xlsx",))),
        Dict{String,Any}("label" => gettext("Download CSV"), "url" => page_vs_url(req, url, ("export",), ("export" => "csv",)))]

"An export's heading of a field: `export_headings`'s, else the field's name for people (`pk`: \"Pk\")."
function page_vs_heading(vs::PageViewSet, name)
    haskey(vs.export_headings, name) && return vs.export_headings[name]
    f = name == "pk" ? nothing : Juango.findfield(modelmeta(vs.model), Symbol(name))
    f === nothing ? uppercasefirst(replace(name, "_" => " ")) : page_vs_field_label(f)
end
"""
A listing's pages as a CSV or XLSX download (Wagtail's SpreadsheetExportMixin): the `list_export` fields' values (numbers
and dates as they are in XLSX, as text in CSV), named `export_filename`.
"""
function page_vs_export(vs::PageViewSet, pages, format)
    names = String[string(n) for n in vs.list_export]
    headings = Any[page_vs_heading(vs, n) for n in names]
    rows = Any[]
    for p in pages
        push!(rows, Any[(v = field_path_value(p, n); v isa Juango.TimeZones.ZonedDateTime ? DateTime(Juango.localtime(v)) : v) for n in names])
    end
    if format == "xlsx"
        return Juango.XlsxResponse(vcat(Any[headings], rows); filename = vs.export_filename * ".xlsx")
    end
    io = IOBuffer()
    for row in vcat(Any[headings], rows)
        print(io, join((Juango.csv_field(v === nothing ? "" : v isa DateTime ? Dates.format(v, "yyyy-mm-dd HH:MM:SS") : string(v)) for v in row), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv; charset=utf-8")
    Juango.setheader!(r, "Content-Disposition", Juango.content_disposition(vs.export_filename * ".csv"; attachment = true))
    r
end

"What every listing of a viewset gives its template: the extra columns' headers, the filters, the page count's noun, the icon."
function page_vs_context(vs::PageViewSet, req, ordering, filters, n)
    m = modelmeta(vs.model)
    noun = vs.model === Page ? (n == 1 ? gettext("page") : gettext("pages")) : string(n == 1 ? m.verbose_name : m.verbose_name_plural)
    cols = Any[Dict{String,Any}("label" => c.label, "name" => c.name,
                                "url" => c.sort_key === nothing ? nothing : explorer_query_with(req, "ordering" => (ordering == c.sort_key ? "-" * c.sort_key : c.sort_key)),
                                "sorted" => ordering == c.sort_key ? "asc" : (c.sort_key !== nothing && ordering == "-" * c.sort_key) ? "desc" : nothing)
               for c in page_vs_extra_columns(vs)]
    (; extra_columns = cols, extra_filters = filters, result_noun = noun, hidden_columns = page_vs_hidden_columns(vs),
       header_icon = vs.icon, breadcrumbs_icon = vs.icon)
end
"A row's cells in the viewset's own columns."
page_vs_cells(vs::PageViewSet, @nospecialize(p)) = Any[page_vs_cell(c, p) for c in page_vs_extra_columns(vs)]

# --- a PageListingViewSet's views and URLs ---------------------------------------------------------------------------------

"The URL of one of a listing viewset's views."
page_listing_url(vs::PageViewSet, view; kw...) = reverse_url("cmsadmin:" * vs.name * ":" * string(view); kw...)

"A listing viewset's index (Wagtail's IndexView): the pages of its type in the whole tree, searched, filtered, ordered, exported."
function page_listing_index_view(vs::PageViewSet, req::Request; results_only::Bool = false)
    index_url = page_listing_url(vs, "index")
    flat_page_listing(req, vs.model, vs; results_only = results_only, index_url = index_url, results_url = page_listing_url(vs, "index_results"),
                      add_url = page_listing_url(vs, "choose_parent"),
                      breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => vs.menu_label)], title = vs.menu_label)
end
page_listing_index_results_view(vs::PageViewSet, req::Request) = page_listing_index_view(vs, req; results_only = true)
"A listing viewset's parent chooser (Wagtail's ChooseParentView): its breadcrumbs start at the listing."
function page_listing_choose_parent_view(vs::PageViewSet, req::Request)
    T = vs.model
    choose_parent_for(req, T, modelmeta(T).app, lowercase(string(nameof(T)));
                      index_crumb = Dict{String,Any}("url" => page_listing_url(vs, "index"), "title" => vs.menu_label))
end

"A view of a listing viewset (its views take the viewset first)."
struct PageListingView
    f::Any
    vs::PageViewSet
end
(v::PageListingView)(req; kw...) = v.f(v.vs, req; kw...)
page_listing_patterns(vs::PageViewSet) = Any[
    Juango.path("", cms_view(PageListingView(page_listing_index_view, vs)); name = "index"),
    Juango.path("results/", cms_view(PageListingView(page_listing_index_results_view, vs)); name = "index_results"),
    Juango.path("choose_parent/", cms_view(PageListingView(page_listing_choose_parent_view, vs)); name = "choose_parent"),
]

"A listing viewset's sidebar item: for users with any page permission (as the explorer's)."
struct PageListingMenuItem
    vs::PageViewSet
end
function (m::PageListingMenuItem)(req)
    vs = m.vs
    user_has_any_page_permission(req.user, ["add", "change", "publish", "bulk_delete", "lock", "unlock"]) || return nothing
    Dict{String,Any}("label" => vs.menu_label, "url" => page_listing_url(vs, "index"), "name" => vs.menu_name, "icon_name" => vs.icon)
end

"`ListColumn(name; label, sort_key, accessor)`: a listing column (Wagtail's Column): `accessor` a field path or `obj -> value`."
ListColumn(name; label = nothing, sort_key = nothing, accessor = nothing) =
    ListColumn(string(name), label === nothing ? uppercasefirst(replace(string(name), "_" => " ")) : string(label),
               sort_key === nothing ? nothing : string(sort_key), accessor === nothing ? string(name) : accessor)
