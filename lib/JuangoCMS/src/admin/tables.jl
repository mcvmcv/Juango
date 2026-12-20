# The generic admin UI components (Wagtail's wagtail.admin.ui.components and wagtail.admin.ui.tables): a component is
# something that renders itself in a template (`{% component obj %}`, or `{{ obj }}`), with media; a table is one, made of
# typed columns (a plain value, a number, a title with a link, a status, a tick or cross, a date, a user, ...).
#
#     table = AdminTable([TitleColumn("hostname"; get_url = s -> "/sites/$(s.pk)/"), TableColumn("site_name"; label = "Site name"),
#                         BooleanColumn("is_default_site")], collect(objects(Site)); ordering = "hostname", base_url = "/sites/")
#
# A column type of your own is a `TableColumn` with `render_cell = (column, instance, context) -> html` (the `<td>` too), or
# with `cell_template_name` (a template given the cell's context: instance, column, row, table, request, value, raw_value).

"""
    AdminComponent

Wagtail's `Component`: a piece of the admin that renders itself. A type of your own (`struct Welcome <: AdminComponent`)
gives a `component_template_name(c)` (and `component_context(c, parent_context)`, a Dict, by default `parent_context`
itself), or a `render_html(c, parent_context)` of its own; `component_media(c)` is its Media. It renders in a template
with `{% component obj %}` (Wagtail's tag) or `{{ obj }}`.
"""
abstract type AdminComponent end
"A component's template (Wagtail's `template_name`)."
component_template_name(c::AdminComponent) = throw(ArgumentError("$(typeof(c)) needs a component_template_name (or a render_html of its own)"))
"The context a component's template is given (Wagtail's `get_context_data`): by default the parent context's."
component_context(c::AdminComponent, parent_context) = Dict{String,Any}(string(k) => v for (k, v) in pairs(something(parent_context, Dict{String,Any}())))
"A component's media (Wagtail's `media`)."
component_media(c::AdminComponent) = Juango.Media()
"""
    render_html(component, parent_context = Dict()) -> SafeString

A component's HTML (Wagtail's `Component.render_html`): its template rendered with `component_context`.
"""
render_html(c::AdminComponent, parent_context = nothing) =
    SafeString(string(render_to_string(component_template_name(c), component_context(c, parent_context))))
Juango.__html__(c::AdminComponent) = string(render_html(c))
"The context of a template as a Dict (a `{% component %}` tag's parent context)."
function context_dict(ctx::Juango.Context)
    d = Dict{String,Any}()
    for frame in ctx.stack
        for (k, v) in pairs(frame)
            d[string(k)] = v
        end
    end
    ctx.request === nothing || (d["request"] = ctx.request)
    d
end
Juango.component_object_html(c::AdminComponent, ctx::Juango.Context) = render_html(c, context_dict(ctx))

# --- columns ----------------------------------------------------------------------------------------------------------

"""
    TableColumn(name; label, accessor, classname, sort_key, width, ascending_title_text, descending_title_text,
                cell_template_name, render_cell, render_header, empty_value_display = "", media)

A table's column (Wagtail's `Column`): its header is `label` (by default the name made readable, `"first_name"` ->
\"First name\"), ordered by `sort_key` when there is one, and its cells show the row's `accessor` (a field path,
`"author__name"`, or a function of the row's object; by default `name`; a Dict row's key). The typed columns are
`NumberColumn`, `TitleColumn`, `StatusFlagColumn`, `StatusTagColumn`, `LiveStatusTagColumn`, `BooleanColumn`,
`DateColumn`, `UpdatedAtColumn`, `UserColumn`, `LocaleColumn`, `DownloadColumn`, `RelatedObjectsColumn` and
`BulkActionsCheckboxColumn`. They go in an `AdminTable`, or in a viewset's `list_display`.
"""
mutable struct TableColumn
    kind::Symbol
    name::String
    label::String
    accessor::Any
    classname::Union{Nothing,String}
    sort_key::Union{Nothing,String}
    width::Any
    ascending_title_text::Union{Nothing,String}
    descending_title_text::Union{Nothing,String}
    cell_template_name::Union{Nothing,String}
    render_cell::Any                    # nothing, or (column, instance, context) -> the cell's HTML
    render_header::Any                  # nothing, or (column, context) -> the header's HTML
    empty_value_display::String
    media::Any
    opts::Dict{Symbol,Any}
end
function TableColumn(name; label = nothing, accessor = nothing, classname = nothing, sort_key = nothing, width = nothing,
                     ascending_title_text = nothing, descending_title_text = nothing, cell_template_name = nothing,
                     render_cell = nothing, render_header = nothing, empty_value_display = "", media = nothing, kind::Symbol = :text, opts...)
    n = string(name)
    TableColumn(kind, n, label === nothing ? uppercasefirst(replace(n, "_" => " ")) : string(label), something(accessor, n),
                classname === nothing ? nothing : string(classname), sort_key === nothing ? nothing : string(sort_key), width,
                ascending_title_text === nothing ? nothing : string(ascending_title_text),
                descending_title_text === nothing ? nothing : string(descending_title_text),
                cell_template_name === nothing ? nothing : string(cell_template_name), render_cell, render_header,
                string(empty_value_display), media, Dict{Symbol,Any}(opts))
end
"`NumberColumn(name; kw...)`: a number, with thousands separators (Wagtail's, `intcomma`)."
NumberColumn(name; kw...) = TableColumn(name; kind = :number, kw...)
"""
    TitleColumn(name; url_name, get_url, get_title_id, label_prefix, get_label_id, link_classname, link_attrs, id_accessor = "pk", kw...)

A title in a link to `get_url(obj)` (or the URL named `url_name` with the object's id), else in a `<label>` for
`get_label_id(obj)` (or \"<label_prefix>-<id>\"); an empty one is \"(blank)\" (Wagtail's TitleColumn). `buttons`:
`(obj, context) -> [Button...]` shown under it.
"""
TitleColumn(name; url_name = nothing, get_url = nothing, get_title_id = nothing, label_prefix = nothing, get_label_id = nothing,
            link_classname = nothing, link_attrs = nothing, id_accessor = "pk", buttons = nothing, kw...) =
    TableColumn(name; kind = :title, empty_value_display = gettext("(blank)"), url_name, get_url, get_title_id, label_prefix,
                get_label_id, link_classname, link_attrs = link_attrs === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(link_attrs)),
                id_accessor = string(id_accessor), buttons, kw...)
"`StatusFlagColumn(name; true_label, false_label)`: a status tag for a true value (`true_label`), or for a false one."
StatusFlagColumn(name; true_label = nothing, false_label = nothing, kw...) = TableColumn(name; kind = :status_flag, true_label, false_label, kw...)
"`StatusTagColumn(name; primary)`: the value as a status tag, primary when `primary` (or `primary(obj)`) is true."
StatusTagColumn(name; primary = nothing, kw...) = TableColumn(name; kind = :status_tag, primary, kw...)
"`LiveStatusTagColumn()`: an object's live/draft status (Wagtail's, ordered by `live`)."
LiveStatusTagColumn(; label = gettext("Status"), sort_key = "live", kw...) =
    TableColumn("status_string"; kind = :status_tag, label, sort_key, accessor = o -> object_status_string(o), primary = o -> o.live === true, kw...)
"`BooleanColumn(name)`: true, false or nothing as a tick, cross or question mark icon."
BooleanColumn(name; kw...) = TableColumn(name; kind = :boolean, kw...)
"`DateColumn(name)`: a date or time as the time since it (\"3 days ago\"), the date itself in its title."
DateColumn(name; kw...) = TableColumn(name; kind = :date, kw...)
"`UpdatedAtColumn()`: the listing's `_updated_at` (Wagtail's)."
UpdatedAtColumn(; label = gettext("Updated"), sort_key = "_updated_at", kw...) =
    TableColumn("_updated_at"; kind = :date, label, sort_key, accessor = o -> o isa AbstractDict ? get(o, "_updated_at", nothing) :
                                                                       get(instance_cache(o), :_cms_updated_at, nothing), kw...)
"`UserColumn(name; blank_display_name = \"\")`: a user's full name (else username) and avatar."
UserColumn(name; blank_display_name = "", kw...) = TableColumn(name; kind = :user, blank_display_name = string(blank_display_name), kw...)
"`LocaleColumn()`: a translatable object's locale (Wagtail's, by `locale_id`)."
LocaleColumn(; label = gettext("Locale"), sort_key = "locale", classname = "w-text-16", kw...) =
    TableColumn("locale_id"; kind = :locale, label, sort_key, classname, kw...)
"`DownloadColumn(name)`: the value as a link to download the object's `url`."
DownloadColumn(name; kw...) = TableColumn(name; kind = :download, kw...)
"`RelatedObjectsColumn(name)`: the objects of a one-to-many relation, in a list."
RelatedObjectsColumn(name; kw...) = TableColumn(name; kind = :related_objects, kw...)
"`BulkActionsCheckboxColumn(name; obj_type)`: the bulk actions' checkbox, described by `<obj_type>_<pk>_title`."
BulkActionsCheckboxColumn(name = "bulk_actions"; obj_type, label = "", kw...) = TableColumn(name; kind = :bulk_actions, obj_type = string(obj_type), label, kw...)

"A row's value in a column (Wagtail's `Column.get_value`): its accessor's, nothing when there's no such attribute."
function table_column_value(col::TableColumn, @nospecialize(instance))
    a = col.accessor
    a isa AbstractString || a isa Symbol || return a(instance)
    v = instance
    for p in split(string(a), r"__|\.")
        v === nothing && return nothing
        if v isa AbstractDict
            v = haskey(v, p) ? v[p] : haskey(v, Symbol(p)) ? v[Symbol(p)] : return nothing
        elseif hasproperty(v, Symbol(p))
            v = getproperty(v, Symbol(p))
        else
            r = Juango.tattr(v, Val(Symbol(p)))
            r === Juango.NOTFOUND && return nothing
            v = r
        end
    end
    col.kind === :boolean && v !== nothing && return Juango.truthy(v)
    col.kind === :related_objects && v isa Juango.QuerySet && return collect(v)
    v
end
"A column's value as text, escaped (an empty one: its `empty_value_display`)."
function table_value_html(col::TableColumn, v)
    v isa SafeString && return isempty(strip(v.s)) ? hesc(col.empty_value_display) : v.s
    t = v === nothing ? "" : col.kind === :number && v isa Number && !(v isa Bool) ? string(Juango.intcomma(v)) : listing_value_text(v)
    isempty(strip(t)) ? hesc(col.empty_value_display) : hesc(t)
end
table_td_open(col::TableColumn, extra = "") =
    (cls = strip(something(col.classname, "") * " " * extra); isempty(cls) ? "<td>" : "<td class=\"" * hesc(cls) * "\">")
"A status tag (Wagtail's `{% status %}`)."
status_html(label, classname = "") = "<span class=\"" * hesc(strip("w-status " * classname)) * "\">" * hesc(string(label)) * "</span>"
"A value's id for a URL or label (a column's `id_accessor`)."
table_object_id(col::TableColumn, @nospecialize(instance)) =
    table_column_value(TableColumn("id"; accessor = string(get(col.opts, :id_accessor, "pk"))), instance)

"""
    render_cell_html(column, instance, context) -> String

A column's cell (`<td>`) for a row (Wagtail's `Column.render_cell_html`); `context` has the \"table\", the \"row\" (its
`index` from 0 and `instance`) and the \"request\".
"""
function render_cell_html(col::TableColumn, @nospecialize(instance), context)
    col.render_cell === nothing || return string(col.render_cell(col, instance, context))
    raw = table_column_value(col, instance)
    if col.cell_template_name !== nothing
        d = Dict{String,Any}("instance" => instance, "column" => col, "row" => get(context, "row", nothing), "table" => get(context, "table", nothing),
                             "request" => get(context, "request", nothing), "raw_value" => raw,
                             "value" => raw === nothing || isempty(strip(string(raw))) ? col.empty_value_display : raw)
        return string(render_to_string(col.cell_template_name, d))
    end
    k = col.kind
    k === :title && return title_cell_html(col, instance, raw, context)
    if k === :status_flag
        l = Juango.truthy(raw) ? get(col.opts, :true_label, nothing) : get(col.opts, :false_label, nothing)
        return table_td_open(col) * (l === nothing ? "" : status_html(l, "w-status--primary")) * "</td>"
    elseif k === :status_tag
        p = get(col.opts, :primary, nothing)
        p isa Function && (p = p(instance))
        return table_td_open(col) * status_html(something(raw, ""), p === true ? "w-status--primary" : "") * "</td>"
    elseif k === :locale
        v = raw isa Integer ? (l = first(filter(objects(Locale); pk = raw)); l === nothing ? raw : locale_display_name(l)) :
            raw isa Locale ? locale_display_name(raw) : raw
        return table_td_open(col) * status_html(something(v, ""), "w-status--label") * "</td>"
    elseif k === :boolean
        name, cls = raw === nothing ? ("help", "default") : raw ? ("check", "default w-text-positive-100") : ("cross", "default w-text-text-error")
        return table_td_open(col) * string(icon_html(name; classname = cls, title = raw === nothing ? "None" : raw ? "True" : "False")) * "</td>"
    elseif k === :date
        raw === nothing && return table_td_open(col) * "</td>"
        return table_td_open(col) * "<span class=\"w-human-readable-date\" title=\"" * hesc(listing_value_text(raw)) * "\">" *
               hesc(Juango.timesince(raw) * " " * gettext("ago")) * "</span></td>"
    elseif k === :user
        name = raw === nothing ? get(col.opts, :blank_display_name, "") : user_display_name(raw)
        isempty(name) && return table_td_open(col) * "</td>"
        av = raw === nothing ? nothing : user_avatar_url(raw)
        return table_td_open(col) * "<div class=\"w-flex w-items-center w-gap-3\">" *
               (av === nothing ? "" : "<span class=\"avatar small\"><img src=\"" * hesc(av) * "\" alt=\"\"></span>") *
               "<span>" * hesc(name) * "</span></div></td>"
    elseif k === :download
        url = instance isa AbstractDict ? get(instance, "url", "") : instance.url
        return "<td class=\"wrap-anywhere\"><a href=\"" * hesc(string(something(url, ""))) * "\" class=\"nolink\" download>" * table_value_html(col, raw) * "</a></td>"
    elseif k === :related_objects
        items = raw === nothing ? Any[] : collect(raw)
        return table_td_open(col) * (isempty(items) ? "" : "<ul>" * join("<li>" * hesc(x isa Juango.Model ? latest_str(x) : string(x)) * "</li>" for x in items) * "</ul>") * "</td>"
    elseif k === :bulk_actions
        pk = string(instance.pk)
        return "<td><input type=\"checkbox\" name=\"id\" class=\"bulk-action-checkbox\" value=\"" * hesc(pk) * "\" data-bulk-action-checkbox" *
               " aria-describedby=\"" * hesc(get(col.opts, :obj_type, "") * "_" * pk * "_title") * "\"></td>"
    end
    table_td_open(col) * table_value_html(col, raw) * "</td>"
end
function title_cell_html(col::TableColumn, @nospecialize(instance), raw, context)
    o = col.opts
    url = if get(o, :get_url, nothing) !== nothing
        o[:get_url](instance)
    elseif get(o, :url_name, nothing) !== nothing
        reverse_url(o[:url_name]; args = (table_object_id(col, instance),))
    else
        nothing
    end
    title_id = get(o, :get_title_id, nothing) === nothing ? nothing : o[:get_title_id](instance)
    label_id = get(o, :get_label_id, nothing) !== nothing ? o[:get_label_id](instance) :
               get(o, :label_prefix, nothing) !== nothing ? string(o[:label_prefix]) * "-" * string(table_object_id(col, instance)) : nothing
    v = table_value_html(col, raw)
    title = title_id === nothing ? v : "<span id=\"" * hesc(title_id) * "\">" * v * "</span>"
    io = IOBuffer()
    print(io, table_td_open(col, "title"), "<div class=\"title-wrapper\">")
    if url !== nothing
        attrs = copy(get(o, :link_attrs, Dict{String,Any}()))
        attrs["href"] = url
        get(o, :link_classname, nothing) === nothing || (attrs["class"] = o[:link_classname])
        print(io, "<a", Juango.flatatt(attrs), ">", title, "</a>")
    elseif label_id !== nothing
        print(io, "<label for=\"", hesc(label_id), "\">", title, "</label>")
    else
        print(io, title)
    end
    print(io, "</div>")
    bf = get(o, :buttons, nothing)
    if bf !== nothing
        bs = bf(instance, context)
        isempty(bs) || print(io, buttons_html(bs, get(context, "request", nothing)))
    end
    print(io, "</td>")
    String(take!(io))
end

"""
    render_header_html(column, context) -> String

A column's header (`<th>`): its label, a link that orders the table by its `sort_key` (reversed when it's the current
ordering) with its title text (Wagtail's column_header.html).
"""
function render_header_html(col::TableColumn, context)
    col.render_header === nothing || return string(col.render_header(col, context))
    table = get(context, "table", nothing)
    open = col.classname === nothing ? "<th>" : "<th class=\"" * hesc(col.classname) * "\">"
    if col.kind === :bulk_actions
        return open * "<input type=\"checkbox\" aria-label=\"" * hesc(gettext("Select all")) * "\" data-bulk-action-select-all-checkbox></th>"
    end
    col.sort_key === nothing && return open * hesc(col.label) * "</th>"
    ordering = table === nothing ? nothing : table.ordering
    asc, desc = ordering == col.sort_key, ordering == "-" * col.sort_key
    target = asc ? "-" * col.sort_key : col.sort_key
    title = asc ? something(col.descending_title_text, table_title_text(table, col, false)) :
                  something(col.ascending_title_text, table_title_text(table, col, true))
    cls = asc ? "icon icon-arrow-up-after teal label" : desc ? "icon icon-arrow-down-after teal label" : "icon icon-arrow-down-after label"
    href = (table === nothing ? "" : table.base_url) * table_ordering_query(get(context, "request", nothing), target)
    open * "<a href=\"" * hesc(href) * "\"" * (title === nothing ? "" : " title=\"" * hesc(title) * "\"") * " class=\"" * cls * "\">" *
        hesc(col.label) * "</a></th>"
end
"The request's query string with `ordering` set and the page (`p`) left out (Wagtail's `{% querystring p=None ordering=... %}`)."
function table_ordering_query(req, ordering)
    ps = Pair{String,String}[]
    if req !== nothing
        for (k, v) in Juango.lists(req.GET)
            k in ("p", "ordering") && continue
            for x in v
                push!(ps, string(k) => string(x))
            end
        end
    end
    push!(ps, "ordering" => ordering)
    "?" * join((Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in ps), "&")
end

"A table column's media (Wagtail's `Column.media`)."
column_media(col::TableColumn) = something(col.media, Juango.Media())

# --- tables -------------------------------------------------------------------------------------------------------------

"""
    AdminTable(columns, data; template_name, base_url = "", ordering, classname = "listing", attrs, caption,
               row_classname, row_attrs, header_row_classname = "")

A table of `data` (objects, or Dicts) with `columns` (Wagtail's `Table`): a component, rendered by `{% component table %}`,
`{{ table }}` or `render_html(table, context)`. `ordering` (a column's `sort_key`, \"-\" first for descending) marks the
header it's ordered by; the headers' links go to `base_url` with `?ordering=`. `row_classname(obj)` and `row_attrs(obj)`
(a Dict) give each row's class and attributes (Wagtail's `get_row_classname` and `get_row_attrs`). `template_name`
renders it with a template instead (given `table`).
"""
struct AdminTable <: AdminComponent
    columns::Vector{TableColumn}
    data::Any
    template_name::Union{Nothing,String}
    base_url::String
    ordering::Union{Nothing,String}
    classname::String
    base_attrs::Dict{String,Any}
    caption::Any
    row_classname::Any
    row_attrs::Any
    header_row_classname::String
end
AdminTable(columns, data; template_name = nothing, base_url = "", ordering = nothing, classname = "listing", attrs = nothing, caption = nothing,
           row_classname = nothing, row_attrs = nothing, header_row_classname = "") =
    AdminTable(TableColumn[c for c in columns], data, template_name === nothing ? nothing : string(template_name), string(something(base_url, "")),
               ordering === nothing ? nothing : string(ordering), string(classname),
               attrs === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(attrs)), caption,
               row_classname, row_attrs, string(header_row_classname))
"A table's row: its table, object and index (from 0), as a column's cell sees it (Wagtail's `Table.Row`)."
struct AdminTableRow
    table::AdminTable
    instance::Any
    index::Int
end
table_rows(t::AdminTable) = AdminTableRow[AdminTableRow(t, x, i - 1) for (i, x) in enumerate(collect(t.data))]
"The number of rows (Wagtail's `row_count`)."
table_row_count(t::AdminTable) = length(collect(t.data))
"The `<table>`'s attributes: `attrs`, and the class."
table_attrs(t::AdminTable) = merge(t.base_attrs, Dict{String,Any}("class" => t.classname))
"A row's attributes (Wagtail's `get_row_attrs`): `row_attrs(obj)`, with `row_classname(obj)` as its class."
function table_row_attrs(t::AdminTable, @nospecialize(instance))
    a = t.row_attrs === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(t.row_attrs(instance)))
    cls = t.row_classname === nothing ? "" : string(something(t.row_classname(instance), ""))
    isempty(cls) || (a["class"] = haskey(a, "class") ? cls * " " * string(a["class"]) : cls)
    a
end
table_has_column_widths(t::AdminTable) = any(c -> c.width !== nothing && c.width != "", t.columns)
table_title_text(t, col::TableColumn, ascending::Bool) =
    fmt(ascending ? "Sort by '%(label)s' in ascending order." : "Sort by '%(label)s' in descending order.", (label = col.label,))
Juango.tattr(t::AdminTable, ::Val{:rows}) = table_rows(t)
Juango.tattr(t::AdminTable, ::Val{:row_count}) = table_row_count(t)
Juango.tattr(t::AdminTable, ::Val{:attrs}) = table_attrs(t)
Juango.tattr(t::AdminTable, ::Val{:has_column_widths}) = table_has_column_widths(t)
Juango.tattr(r::AdminTableRow, ::Val{:attrs}) = table_row_attrs(r.table, r.instance)
Juango.tattr(r::AdminTableRow, ::Val{:classname}) = get(table_row_attrs(r.table, r.instance), "class", "")
component_media(t::AdminTable) = reduce(+, (column_media(c) for c in t.columns); init = Juango.Media())
component_context(t::AdminTable, parent_context) =
    Dict{String,Any}("table" => t, "request" => parent_context === nothing ? nothing : get(parent_context, "request", nothing))
function render_html(t::AdminTable, parent_context = nothing)
    t.template_name === nothing || return SafeString(string(render_to_string(t.template_name, component_context(t, parent_context))))
    req = parent_context === nothing ? nothing : get(parent_context, "request", nothing)
    io = IOBuffer()
    print(io, "<table", Juango.flatatt(table_attrs(t)), ">")
    t.caption === nothing || isempty(string(t.caption)) || print(io, "<caption class=\"w-sr-only\">", hesc(string(t.caption)), "</caption>")
    if table_has_column_widths(t)
        for c in t.columns
            print(io, c.width === nothing || c.width == "" ? "<col />" : "<col width=\"" * hesc(string(c.width)) * "\" />")
        end
    end
    hctx = Dict{String,Any}("table" => t, "request" => req)
    print(io, "<thead><tr", isempty(t.header_row_classname) ? "" : " class=\"" * hesc(t.header_row_classname) * "\"", ">")
    for c in t.columns
        print(io, render_header_html(c, hctx))
    end
    print(io, "</tr></thead><tbody>")
    for row in table_rows(t)
        print(io, "<tr", Juango.flatatt(table_row_attrs(t, row.instance)), ">")
        cctx = Dict{String,Any}("table" => t, "row" => row, "request" => req)
        for c in t.columns
            print(io, render_cell_html(c, row.instance, cctx))
        end
        print(io, "</tr>")
    end
    print(io, "</tbody></table>")
    SafeString(String(take!(io)))
end
"A typed column in a viewset's `list_display`: a listing column whose cells are its own (without the `<td>`)."
function table_column_list_column(col::TableColumn)
    inner(o) = SafeString(replace(render_cell_html(col, o, Dict{String,Any}()), r"^<td[^>]*>" => "", r"</td>$" => ""))
    ListColumn(col.name, col.label, col.sort_key, inner)
end

# --- template tags: {% fragment %}, {% classnames %}, {% dialog %}, {% dropdown %}, ... (Wagtail's wagtailadmin_tags) ------

struct FragmentNode <: Juango.Node
    nodes::Vector{Juango.Node}
    target::String
    stripped::Bool
end
"""
`{% fragment [stripped] as name %}...{% endfragment %}` (Wagtail's): the rendered contents stored in `name` (safe), with
its leading and trailing whitespace taken off when `stripped`.
"""
function tag_fragment(p::Juango.Parser, t::Juango.Token)
    bits = Juango.split_contents(t.contents)
    (length(bits) >= 3 && bits[end-1] == "as") || throw(Juango.TemplateSyntaxError("The syntax for fragment is {% fragment as variable_name %}"))
    nodes, _ = Juango.parse_nodes(p, ["endfragment"])
    FragmentNode(nodes, bits[end], "stripped" in bits[2:end-2])
end
function Juango.render!(io::IO, n::FragmentNode, ctx::Juango.Context)
    s = Juango.render_nodes(n.nodes, ctx)
    ctx[n.target] = SafeString(n.stripped ? strip(s) : s)
    nothing
end
"`{% classnames a b c %}` (Wagtail's): the non-empty arguments joined by spaces (each stripped)."
classnames_tag(args...) = join(filter(!isempty, [strip(string(something(a, ""))) for a in args if a !== false]), " ")

"""
A block tag rendering a template with its contents as `children` (Wagtail's BlockInclusionNode): `{% dialog %}`,
`{% dropdown %}`, `{% dropdown_button %}`, `{% help_block %}` and `{% panel %}`, each `{% name key=value ... [as var] %}...{% endname %}`.
"""
struct BlockInclusionNode <: Juango.Node
    tag::String
    template::String
    nodes::Vector{Juango.Node}
    kwargs::Vector{Tuple{String,Juango.FilterExpr}}
    target::Union{Nothing,String}
    prepare::Any                        # nothing, or Dict -> Dict (the tag's own checks and context)
end
function block_inclusion_tag(name, template; prepare = nothing)
    function (p::Juango.Parser, t::Juango.Token)
        bits = Juango.split_contents(t.contents)[2:end]
        target = nothing
        if length(bits) >= 2 && bits[end-1] == "as"
            target = bits[end]
            bits = bits[1:end-2]
        end
        nodes, _ = Juango.parse_nodes(p, ["end" * name])
        BlockInclusionNode(name, template, nodes, Juango.parse_kwargs(bits), target, prepare)
    end
end
function Juango.render!(io::IO, n::BlockInclusionNode, ctx::Juango.Context)
    children = SafeString(Juango.render_nodes(n.nodes, ctx))
    d = Dict{String,Any}(k => Juango.eval_fe(fe, ctx) for (k, fe) in n.kwargs)
    d["children"] = children
    ctx.request === nothing || (d["request"] = ctx.request)
    n.prepare === nothing || (d = n.prepare(d))
    out = string(render_to_string(n.template, d))
    n.target === nothing ? write(io, out) : (ctx[n.target] = SafeString(out))
    nothing
end
const DIALOG_MESSAGE_ICONS = Dict("info" => "info-circle", "warning" => "warning", "critical" => "warning", "success" => "circle-check")
function dialog_context(d)
    haskey(d, "title") || throw(ArgumentError("You must supply a title"))
    haskey(d, "id") || throw(ArgumentError("You must supply an id"))
    st = get(d, "message_status", nothing)
    (st === nothing || st == "") || (d["message_icon_name"] = DIALOG_MESSAGE_ICONS[string(st)])
    d
end
"`{% dialog_toggle dialog_id=... classname=... text=... %}` (Wagtail's): a button that opens the dialog."
function dialog_toggle_tag(id = nothing; dialog_id = id, classname = "", text = nothing)
    (dialog_id === nothing || dialog_id == "") && throw(ArgumentError("You must supply the dialog ID"))
    SafeString("<button type=\"button\" class=\"" * hesc(classname) * "\" data-a11y-dialog-show=\"" * hesc(dialog_id) * "\">" *
               hesc(something(text, "")) * "</button>")
end
"`{% status label classname=... url=... title=... hidden_label=... %}` (Wagtail's): a status tag, a link when `url`."
function status_tag(label = nothing; classname = "", url = nothing, title = nothing, hidden_label = nothing, attrs = nothing)
    cls = classnames_tag("w-status", classname)
    hid = hidden_label === nothing || hidden_label == "" ? "" : "<span class=\"w-sr-only\">" * hesc(hidden_label) * "</span> "
    lab = label === nothing ? "" : hesc(label)
    SafeString(url === nothing || url == "" ?
        "<span class=\"" * hesc(cls) * "\">" * hid * lab * "</span>" :
        "<a href=\"" * hesc(url) * "\" class=\"" * hesc(cls) * "\"" * (title === nothing ? "" : " title=\"" * hesc(title) * "\"") * ">" * hid * lab * "</a>")
end
"`{% panel %}`'s `attrs` (a Dict) as HTML attributes."
function panel_tag_context(d)
    a = get(d, "attrs", nothing)
    d["attrs_html"] = SafeString(a isa AbstractDict ? Juango.flatatt(Dict{String,Any}(string(k) => v for (k, v) in a)) : a === nothing ? "" : " " * string(a))
    d
end
"Adds the generic UI tags to the `wagtailadmin_tags` library."
function register_ui_component_tags!(lib)
    Juango.tag!(lib, "fragment", tag_fragment)
    Juango.simple_tag!(classnames_tag, lib, "classnames")
    Juango.simple_tag!(dialog_toggle_tag, lib, "dialog_toggle")
    Juango.simple_tag!(status_tag, lib, "status")
    Juango.tag!(lib, "dialog", block_inclusion_tag("dialog", "cms/admin/shared/dialog/dialog.html"; prepare = dialog_context))
    Juango.tag!(lib, "dropdown", block_inclusion_tag("dropdown", "cms/admin/shared/dropdown/dropdown.html"))
    Juango.tag!(lib, "dropdown_button", block_inclusion_tag("dropdown_button", "cms/admin/shared/dropdown/dropdown_button.html"))
    Juango.tag!(lib, "help_block", block_inclusion_tag("help_block", "cms/admin/shared/help_block.html"))
    Juango.tag!(lib, "panel", block_inclusion_tag("panel", "cms/admin/shared/panel.html"; prepare = panel_tag_context))
    lib
end
