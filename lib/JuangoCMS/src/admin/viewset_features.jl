# The generic model admin's optional features (Wagtail's ModelViewSet and SnippetViewSet options): FilterSet list
# filters with their active filters, the listing's CSV and XLSX export, the custom order (`sort_order_field`: the
# listing sorted by it, dragging rows, the reorder view), template lookups and custom templates, form classes, viewset
# groups (a menu item with a submenu, in the main menu or the Settings menu), the permission policy registry, and the
# snippet editor's action menu hooks.
#
#     vs = JuangoCMS.ModelViewSet(Toy; list_filter = Dict("name" => ["icontains"]), list_export = ["name", "release_date"],
#                                 export_headings = Dict("release_date" => "Launch date"), sort_order_field = :sort_order)
#     JuangoCMS.register_viewset_group!(JuangoCMS.ModelViewSetGroup([vs, other]; menu_label = "Toys", menu_icon = "media"))

# --- templates (Wagtail's `get_templates`) --------------------------------------------------------------------------------

"""
    viewset_templates(vs, view; default) -> template names

The templates a viewset's view looks for, the first found used (Wagtail's `ModelViewSet.get_templates`): the viewset's
`<view>_template_name`, then with a `template_prefix` `<prefix><app>/<model>/<view>.html`, `<prefix><app>/<view>.html`
and `<prefix><view>.html`, then `cms/admin/<generic|snippets>/<app>/<model>/<view>.html` and `.../<app>/<view>.html`,
then the default.
"""
function viewset_templates(vs::ModelViewSet, view::AbstractString; default = nothing)
    names = String[]
    t = get(vs.template_names, view, nothing)
    t === nothing || append!(names, t isa AbstractString ? [String(t)] : String[string(x) for x in t])
    app, mn = string(modelmeta(vs.model).app), lowercase(string(nameof(vs.model)))
    file = view * ".html"
    if !isempty(vs.template_prefix)
        p = vs.template_prefix
        append!(names, [p * app * "/" * mn * "/" * file, p * app * "/" * file, p * file])
    end
    base = ADMIN_TEMPLATES * (vs.templates == "snippets" ? "snippets/" : "generic/")
    append!(names, [base * app * "/" * mn * "/" * file, base * app * "/" * file])
    push!(names, ADMIN_TEMPLATES * (default === nothing ? viewset_template(vs, file) : default))
    names
end
"The first of a viewset's templates for a view that exists (for an `{% include %}`)."
function first_viewset_template(vs::ModelViewSet, view::AbstractString)
    names = viewset_templates(vs, view)
    for n in names
        Juango.find_template(n; throw_missing = false) === nothing || return n
    end
    last(names)
end

# --- list filters (Wagtail's `filterset_class` and `list_filter`) -----------------------------------------------------------

"The words django-filter labels a lookup with (`name__icontains`: \"Name contains\")."
const FILTER_LOOKUP_WORDS = Dict("exact" => "", "iexact" => "", "contains" => "contains", "icontains" => "contains", "in" => "is in",
                                 "gt" => "is greater than", "gte" => "is greater than or equal to", "lt" => "is less than",
                                 "lte" => "is less than or equal to", "startswith" => "starts with", "istartswith" => "starts with",
                                 "endswith" => "ends with", "iendswith" => "ends with", "range" => "is in range", "isnull" => "is null",
                                 "regex" => "matches regex", "iregex" => "matches regex", "search" => "search", "year" => "year",
                                 "month" => "month", "day" => "day", "week_day" => "week day", "date" => "date", "hour" => "hour",
                                 "minute" => "minute", "second" => "second")
const DATE_PART_LOOKUPS = ("year", "month", "day", "week_day", "hour", "minute", "second")

"The filters of a viewset's `list_filter` (Wagtail's generated filterset): one per field and lookup, labelled as django-filter labels them."
function viewset_list_filters(vs::ModelViewSet)
    T = vs.model
    out = Pair{Symbol,Juango.Filter}[]
    for (k, lookups) in list_filter_lookups(vs)
        mf = Juango.findfield(modelmeta(T), Symbol(k))
        vname = uppercasefirst(mf === nothing ? replace(k, "_" => " ") : Juango.label(mf))
        for l in lookups
            parts = split(l, "__")
            words = String[get(FILTER_LOOKUP_WORDS, x, replace(x, "_" => " ")) for x in parts]
            label = join(filter(!isempty, vcat([vname], words)), " ")
            f = if parts[1] in DATE_PART_LOOKUPS
                Juango.NumberFilter(; field_name = k, lookup = l, label = label)
            else
                g = last(only(Juango.generated_filters(T, Dict(Symbol(k) => [l]))))
                # (a generated filter's own form field, labelled as the filter)
                ff = g.form_field === nothing ? nothing : deepcopy(g.form_field)
                ff === nothing || (ff.verbose_name = label)
                Juango.Filter(g.kind; field_name = g.field_name, lookup = g.lookup, exclude = g.exclude, method = g.method, label = label,
                              choices = g.choices, queryset = g.queryset, distinct = g.distinct, form_field = ff, ordering = g.ordering)
            end
            push!(out, Symbol(l == "exact" ? k : k * "__" * l) => f)
        end
    end
    out
end

"""
The listing's FilterSet (Wagtail's `filterset_class`), bound to the request's GET: the viewset's `filterset_class` (`name =>
Filter` pairs, or a function `(data, queryset, request) -> FilterSet`), else one of its `list_filter`, else nothing.
"""
function viewset_filterset(vs::ModelViewSet, req, qs)
    fc = vs.filterset_class
    if fc === nothing
        isempty(vs.list_filter) && return nothing
        return Juango.FilterSet(vs.model, viewset_list_filters(vs); data = req.GET, queryset = qs, request = req)
    elseif fc isa AbstractVector
        return Juango.FilterSet(vs.model, fc; data = req.GET, queryset = qs, request = req)
    end
    fc(req.GET, qs, req)
end

"The filters' fields as the listing shows them: each labelled (`label#id_<name>-label`), with its widget."
function filters_html(fs)
    form = fs.form
    io = IOBuffer()
    for bf in form
        id = Juango.html_id(form, bf.field)
        print(io, "<div class=\"w-field__wrapper\" data-field-wrapper><label class=\"w-field__label\" for=\"", hesc(id), "\" id=\"", hesc(id),
              "-label\">", hesc(Juango.label(bf.field)), "</label><div class=\"w-field__input\">", Juango.widget_html(bf), "</div></div>")
    end
    String(take!(io))
end

"A query string of the request without some parameters (and the page)."
function viewset_query_without(req, names...)
    drop = Set(String[string(n) for n in names])
    push!(drop, "p")
    parts = String[]
    for (k, vals) in req.GET.data
        k in drop && continue
        for v in vals
            push!(parts, Juango.urlquote(k) * "=" * Juango.urlquote(v))
        end
    end
    isempty(parts) ? "" : "?" * join(parts, "&")
end

"""
The filters in use (Wagtail's ActiveFilter pills): each filter with a value, `"Label: value"` (a range `"min - max"`), and
the results URL without it (`remove_url`).
"""
function active_filters(vs, req, fs, results_url = "")   # (vs: a ModelViewSet, or nothing for a report)
    form = fs.form
    out = Any[]
    for (name, f) in fs.filters
        ranged = f.kind in (:daterange, :numberrange)
        keys_ = ranged ? (f.kind === :daterange ? [Symbol(name, "_after"), Symbol(name, "_before")] : [Symbol(name, "_min"), Symbol(name, "_max")]) : [name]
        raw = String[strip(string(get(req.GET, string(k), ""))) for k in keys_]
        all(isempty, raw) && continue
        # (a range filter is one form field of two inputs, its value `(start, stop)`, as django-filter's)
        v = Juango.filter_value(form, name)
        v === nothing && continue
        ranged && v.start === nothing && v.stop === nothing && continue
        label = Juango.filter_label(f, name)
        value = ranged ? join(raw, " - ") : filter_value_text(form, name, raw[1])
        push!(out, Dict{String,Any}("field_label" => label, "value" => value,
                                    "remove_url" => results_url * viewset_query_without(req, keys_...)))
    end
    out
end
"A filter's value as its pill shows it: the label of its choice, if it has choices."
function filter_value_text(form, name, raw)
    i = findfirst(x -> x.name === name, form.fields)
    i === nothing && return raw
    fld = form.fields[i]
    ch = fld.choices
    if ch isa AbstractVector
        for c in ch
            c isa Pair && string(c.first) == raw && return string(c.second)
        end
    end
    raw
end

# --- the export (Wagtail's SpreadsheetExportMixin) -------------------------------------------------------------------------

"Whether exporting the listing needs a POST (Wagtail's `export_requires_post`: snippets' do)."
export_requires_post(vs::ModelViewSet) = something(vs.export_requires_post, vs.templates == "snippets")

"An exported column's heading (Wagtail's `get_heading`): `export_headings`, else the field's verbose name, else the name."
function export_heading(vs::ModelViewSet, col)
    col isa Pair && return string(col.first)
    s = string(col)
    haskey(vs.export_headings, s) && return vs.export_headings[s]
    parts = split(replace(s, "." => "__"), "__")
    T = vs.model
    f = nothing
    for (i, p) in enumerate(parts)
        f = Juango.findfield(modelmeta(T), Symbol(p))
        f === nothing && return uppercasefirst(replace(s, "_" => " "))
        i < length(parts) && (f.kind in (:fk, :o2o) ? (T = Juango.related_model(f)) : return uppercasefirst(replace(s, "_" => " ")))
    end
    uppercasefirst(Juango.label(f))
end
"An exported value (Wagtail's `to_row_dict`): a field path (`author__name`, `author.name`), or `label => obj -> value`."
function viewset_export_cell(@nospecialize(obj), col)
    col isa Pair && return col.second(obj)
    v = field_path_value(obj, replace(string(col), "." => "__"))
    v isa Function ? v(obj) : v
end
"A value in a CSV cell: Wagtail's `force_str` (True, False, ISO dates; a datetime with a space)."
function export_csv_text(v)
    v === nothing && return ""
    v isa Bool && return v ? "True" : "False"
    v isa Juango.TimeZones.ZonedDateTime && return replace(string(v), "T" => " ")
    v isa Juango.Dates.DateTime && return replace(string(v), "T" => " ")
    v isa AbstractVector && return join((export_csv_text(x) for x in v), ", ")
    string(v)
end
"A value in an XLSX cell: dates and numbers as they are, datetimes in UTC without their zone (Wagtail's `custom_value_preprocess`)."
function export_xlsx_value(v)
    v === nothing && return nothing
    v isa Juango.TimeZones.ZonedDateTime && return Juango.TimeZones.DateTime(v, Juango.TimeZones.UTC)
    v isa Union{Bool,Number,Juango.Dates.Date,Juango.Dates.DateTime} && return v
    v isa AbstractVector && return join((export_csv_text(x) for x in v), ", ")
    string(v)
end

"The listing as a CSV or XLSX download (Wagtail's `as_spreadsheet`), `<export_filename>.csv` or `.xlsx`."
function viewset_export_response(vs::ModelViewSet, objs, format)
    headings = Any[export_heading(vs, c) for c in vs.list_export]
    if format == "xlsx"
        rows = Vector{Any}[headings]
        for o in objs
            push!(rows, Any[export_xlsx_value(viewset_export_cell(o, c)) for c in vs.list_export])
        end
        return Juango.XlsxResponse(rows; filename = vs.export_filename * ".xlsx")
    end
    io = IOBuffer()
    print(io, join((Juango.csv_field(h) for h in headings), ","), "\r\n")
    for o in objs
        print(io, join((Juango.csv_field(export_csv_text(viewset_export_cell(o, c))) for c in vs.list_export), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv")
    Juango.setheader!(r, "Content-Disposition", "attachment; filename=\"" * vs.export_filename * ".csv\"")
    r
end

# --- the custom order (Wagtail's `sort_order_field` and ReorderView) ---------------------------------------------------------

"The permission reordering needs (Wagtail's snippets ReorderView): publish for a draft-state model, else change."
reorder_permission(vs::ModelViewSet) = is_draftstate_model(vs.model) ? "publish" : "change"
"The reorder view's URL (with the 999999 placeholder the listing's script replaces), for users who may reorder; else nothing."
viewset_reorder_url(vs::ModelViewSet, req) =
    vs.sort_order_field !== nothing && vs_can(vs, req, reorder_permission(vs)) ? viewset_url(vs, "reorder"; pk = "999999") : nothing

"""
Move an object to `?position=` in the custom order (Wagtail's ReorderView): a POST; the objects between its place and the
new one shift by one, and it takes the sort value of the one it replaces. No position, or a bad one: the end.
"""
function viewset_reorder_view(vs::ModelViewSet, req::Request; pk)
    req.method == "POST" || return HttpResponse(""; status = 405)
    vs_can(vs, req, reorder_permission(vs)) || throw(Juango.PermissionDenied())
    T = vs.model
    field = vs.sort_order_field
    key = Juango.parse_pk(T, Juango.Admin.admin_unquote(string(pk)))
    item = key === nothing ? nothing : first(filter(objects(T); pk = key))
    item === nothing && throw(Http404("No $(viewset_model_name(vs)) with key $pk"))
    pos = something(tryparse(Int, get(req.GET, "position", "")), -1)
    qs = order_by(objects(T), string(field))
    items = collect(qs)
    (pos < 0 || pos >= length(items)) && (pos = length(items) - 1)
    current_sort = getproperty(item, field)
    cur = findfirst(o -> o.pk == item.pk, items)
    cur = cur === nothing ? something(current_sort, 0) : cur - 1
    at = getproperty(items[pos + 1], field)
    atomic() do
        if pos < cur
            Juango.update!(filter(qs; Dict(Symbol(field, "__gte") => at, Symbol(field, "__lt") => current_sort)...); Dict(field => F(field) + 1)...)
        elseif pos > cur
            Juango.update!(filter(qs; Dict(Symbol(field, "__gt") => current_sort, Symbol(field, "__lte") => at)...); Dict(field => F(field) - 1)...)
        end
        if pos != cur
            setproperty!(item, field, at)
            save!(item; update_fields = [field])
        end
    end
    Juango.JsonResponse(Dict{String,Any}("success" => true))
end

"A new object's place in the custom order (Wagtail's `set_max_order`): after the last."
function set_max_order!(vs::ModelViewSet, @nospecialize(obj))
    field = vs.sort_order_field
    field === nothing && return obj
    m = Juango.aggregate(objects(vs.model); max_order = Juango.Max(field))
    mx = get(m, :max_order, nothing)
    setproperty!(obj, field, something(mx, 0) + 1)
    save!(obj; update_fields = [field])
    obj
end

# --- viewset groups (Wagtail's ViewSetGroup and ModelViewSetGroup) -----------------------------------------------------------

"""
    ModelViewSetGroup(viewsets; menu_label, menu_icon = "folder-open-inverse", menu_name, menu_order = 0,
                      add_to_admin_menu = true, add_to_settings_menu = false)

Viewsets under one menu item with a submenu (Wagtail's ModelViewSetGroup): each viewset's item in the submenu, for the
users with its model's permissions; the group's item shown when one of them is. `menu_label` defaults to the first
viewset's app label, title-cased. Register it with `register_viewset_group!`.
"""
struct ModelViewSetGroup
    viewsets::Vector{ModelViewSet}
    menu_label::String
    menu_icon::String
    menu_name::String
    menu_order::Int
    add_to_admin_menu::Bool
    add_to_settings_menu::Bool
end
function ModelViewSetGroup(viewsets; menu_label = nothing, menu_icon = "folder-open-inverse", menu_name = nothing, menu_order::Integer = 0,
                           add_to_admin_menu::Bool = true, add_to_settings_menu::Bool = false)
    vss = ModelViewSet[v for v in viewsets]
    label = menu_label === nothing ? titlecase(string(modelmeta(first(vss).model).app)) : string(menu_label)
    ModelViewSetGroup(vss, label, string(menu_icon), menu_name === nothing ? menu_item_name(label) : string(menu_name), Int(menu_order),
                      add_to_admin_menu && !add_to_settings_menu, add_to_settings_menu)
end
"The group's submenu's hook (each group a hook of its own)."
viewset_group_hook(g::ModelViewSetGroup) = "register_viewset_group_" * g.menu_name * "_menu_item"
struct ViewSetGroupMenuItem
    group::ModelViewSetGroup
end
(m::ViewSetGroupMenuItem)(req) = SubmenuMenuItem(m.group.menu_label, Menu(viewset_group_hook(m.group)); name = m.group.menu_name,
                                                 icon_name = m.group.menu_icon, order = m.group.menu_order)

"""
    register_viewset_group!(group) -> group

Register a group's viewsets (their URLs; not their own menu items) and its menu item: in the main menu, or with
`add_to_settings_menu` the Settings menu.
"""
function register_viewset_group!(g::ModelViewSetGroup)
    hook = viewset_group_hook(g)
    for vs in g.viewsets
        vs.add_to_admin_menu = false
        vs.add_to_settings_menu = false
        vs.templates == "snippets" ? register_snippet(vs) : register_viewset!(vs)
        register_hook!(ViewSetMenuItem(vs), hook; order = vs.menu_order)
    end
    g.add_to_settings_menu && register_hook!(ViewSetGroupMenuItem(g), "register_settings_menu_item"; order = g.menu_order)
    g.add_to_admin_menu && register_hook!(ViewSetGroupMenuItem(g), "register_admin_menu_item"; order = g.menu_order)
    g
end

# --- the permission policy registry (Wagtail's `wagtail.permissions.policy_registry`) ---------------------------------------

"The permission policies registered by model (Wagtail's `policy_registry`), and the fallback ones made for the others."
const POLICY_REGISTRY = IdDict{Any,Any}()
const FALLBACK_POLICIES = IdDict{Any,Any}()

"""
    register_permission_policy(model, policy)

The permission policy of a model (Wagtail's `register_permission_policy`): the admin's views of the model (its viewsets)
use it, and `permission_policy_for(model)` gives it.
"""
register_permission_policy(@nospecialize(model), policy) = (POLICY_REGISTRY[model] = policy)
"""
    permission_policy_for(model; fallback = true) -> policy or nothing

A model's permission policy (Wagtail's `policy_registry.get_by_type`): the one registered for it or its nearest parent
model, else a fallback `ModelPermissionPolicy` made once (with `fallback`), else nothing.
"""
function permission_policy_for(@nospecialize(model); fallback::Bool = true)
    T = model
    while T isa DataType && T <: Juango.Model
        p = get(POLICY_REGISTRY, T, nothing)
        p === nothing || return p
        T = supertype(T)
    end
    fallback || return nothing
    p = get(FALLBACK_POLICIES, model, nothing)
    p === nothing ? (FALLBACK_POLICIES[model] = ModelPermissionPolicy(model)) : p
end
"A model's fallback policy, if one was made (Wagtail's `policy_registry.get_fallback_policy`)."
fallback_permission_policy(@nospecialize(model)) = get(FALLBACK_POLICIES, model, nothing)

# --- the snippet editor's action menu (Wagtail's wagtail.snippets.action_menu) -----------------------------------------------

"""
    ActionMenuItem(label, name; icon_name = "", classname = "", order = 100, is_shown = ctx -> true, url = nothing,
                   js = String[], css = String[])

An item of the snippet editor's action menu (Wagtail's ActionMenuItem): a submit button named `name`, or a link to `url`
(`url` may be a function of the context); `js` and `css` are its media. Given by `register_snippet_action_menu_item`
hooks (`model -> item or nothing`), changed by `construct_snippet_action_menu` hooks (`(items, request, context)`, in
place; the context has `"view"` ("create" or "edit"), `"model"`, `"instance"` and `"request"`). The built-in items (save,
publish ...) are `ActionMenuItem`s too, with the markup of their own.
"""
struct ActionMenuItem
    label::String
    name::String
    icon_name::String
    classname::String
    order::Int
    is_shown::Any
    url::Any
    js::Vector{String}
    css::Vector{String}
    html::Any                    # (a built-in item: its markup, as the editor's footer has it)
end
ActionMenuItem(label, name; icon_name = "", classname = "", order::Integer = 100, is_shown = nothing, url = nothing, js = String[],
               css = String[], html = nothing) =
    ActionMenuItem(string(label), string(name), string(icon_name), string(classname), Int(order), is_shown, url,
                   String[string(x) for x in js], String[string(x) for x in css], html)

function action_menu_item_html(it::ActionMenuItem, ctx)
    it.html === nothing || return string(it.html)
    icon = isempty(it.icon_name) ? "" : "<svg class=\"icon icon-" * hesc(it.icon_name) * " icon\" aria-hidden=\"true\"><use href=\"#icon-" *
                                        hesc(it.icon_name) * "\"></use></svg>"
    cls = "button" * (isempty(it.classname) ? "" : " " * it.classname)
    if it.url !== nothing
        url = it.url isa Function ? it.url(ctx) : string(it.url)
        return "<a href=\"" * hesc(url) * "\" class=\"" * hesc(cls) * "\">" * icon * hesc(it.label) * "</a>"
    end
    "<button type=\"submit\" name=\"" * hesc(it.name) * "\" value=\"" * hesc(it.label) * "\" class=\"" * hesc(cls) * "\">" * icon * hesc(it.label) * "</button>"
end

"""
The snippet editor's action menu (Wagtail's SnippetActionMenu): the built-in items (`builtin`: name => markup, in order),
the `register_snippet_action_menu_item` hooks' items, those shown, in order, then the `construct_snippet_action_menu`
hooks' changes. Gives `(html, js, css)`.
"""
function snippet_action_menu(vs::ModelViewSet, req, view, @nospecialize(instance), builtin)
    items = ActionMenuItem[]
    for (i, (name, html)) in enumerate(builtin)
        isempty(strip(html)) || push!(items, ActionMenuItem(name, name; order = 10 * (i - 1), html = html))
    end
    for f in get_hooks("register_snippet_action_menu_item")
        it = f(vs.model)
        it === nothing || push!(items, it)
    end
    ctx = Dict{String,Any}("view" => string(view), "model" => vs.model, "instance" => instance, "request" => req)
    filter!(it -> it.is_shown === nothing || it.is_shown(ctx) === true, items)
    sort!(items; by = it -> it.order)
    for f in get_hooks("construct_snippet_action_menu")
        f(items, req, ctx)
    end
    html = join((action_menu_item_html(it, ctx) for it in items), "\n    ")
    js = unique!(String[j for it in items for j in it.js])
    css = unique!(String[c for it in items for c in it.css])
    html, js, css
end

"""
The action menu of a snippet's create or edit view, when action menu hooks are registered (else the footer's own
buttons): the save and publish buttons as items, the hooks' items after them.
"""
function snippet_action_menu_context(vs::ModelViewSet, req, @nospecialize(obj), creating::Bool, ctx)
    none = (; action_menu = nothing, action_menu_js = String[], action_menu_css = String[])
    vs.hook_name == "snippet" || return none
    (isempty(get_hooks("register_snippet_action_menu_item")) && isempty(get_hooks("construct_snippet_action_menu"))) && return none
    ctx.locked_for_user && return none
    revision = get(ctx, :revision, nothing) !== nothing
    save_label = ctx.draftstate_enabled ? (revision ? "Replace current draft" : "Save draft") : (revision ? "Replace current revision" : "Save")
    builtin = Pair{String,String}["save" => "<button type=\"submit\" class=\"button\">" * hesc(gettext(save_label)) * "</button>"]
    if ctx.draftstate_enabled && ctx.can_publish
        push!(builtin, "publish" => "<button type=\"submit\" class=\"button\" name=\"action-publish\" value=\"action-publish\">" *
                                    hesc(gettext(revision ? "Publish this version" : "Publish")) * "</button>")
    end
    html, js, css = snippet_action_menu(vs, req, creating ? "create" : "edit", obj, builtin)
    (; action_menu = SafeString(html), action_menu_js = String[Juango.static_url(j) for j in js],
     action_menu_css = String[Juango.static_url(c) for c in css])
end
