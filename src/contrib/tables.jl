# Tables (django-tables2) ------------------------------------------------------------------------------------
#
#     table = Table(filter(Article; published = true), req;
#                   columns = [:title => LinkColumn(),                       # links to get_absolute_url
#                              :author => Column(accessor = "author__name", order_by = "author__name"),
#                              :views,
#                              :published => BooleanColumn(),
#                              :created => DateTimeColumn(format = "Y-m-d"),
#                              :edit => TemplateColumn("<a href=\"{% url 'edit' record.id %}\">Edit</a>"; orderable = false)],
#                   order_by = "-created", per_page = 25, attrs = Dict("class" => "table"))
#     render(req, "articles.html", Dict("table" => table))          # {% render_table table %}
#     export_response(table)                                        # ?_export=csv or xlsx: nothing (no export asked)
#
# Clicking a header sorts by it (?sort=views, ?sort=-views), keeping the page's other parameters;
# querysets are sorted by the database, other data (Dicts, NamedTuples, objects) in Julia. Each
# column's value is the row's field (or the `accessor` path, `author__name`), shown with the
# column's `render(value, record)` or its type's default.

module Tables

# (explicit imports: this file loads before Juango's export list)
import ..Juango: take_string!, csv_field, lookup_value, render!, __html__, Node, Parser, Token, FilterExpr, Context, parse_filter_expr, split_contents,
                 register_tag!, eval_fe, display_string, truthy, format_date, localtime, model_of, resolve_path,
                 SQLCompiler, modelmeta, label, Field, urlencode, MIME_TYPES, xlsx_bytes, Template, Model, QuerySet,
                 SafeString, HttpResponse, setheader!, content_disposition, get_template, render, objects, order_by,
                 Paginator, get_page, concrete_fields, get_absolute_url, absolute_url, escape_html, QueryDict, TemplateSyntaxError,
                 FieldFile, localize, lookup, Undefined, NOTFOUND, tattr, any_vector, fetch, PageNotAnInteger, EmptyPage, Page,
                 generic_view, hook, opt, render_view, GENERIC_OPTIONS, VIEW_METHODS, TEMPLATE_SUFFIX, READ_METHODS, ViewCall,
                 settings, getlist, modelmeta
import JSON
import ..Juango
using Dates, TimeZones

export Table, Column, BooleanColumn, DateColumn, DateTimeColumn, TemplateColumn, LinkColumn, CheckBoxColumn,
       ManyToManyColumn, EmailColumn, URLColumn, FileColumn, JSONColumn, render_table, export_response, export_url,
       LazyPaginator, SingleTableView, MultiTableView, hide_column!, show_column!

"""
    Column(; label = nothing, accessor = nothing, order_by = nothing, orderable = true, linkify = nothing,
           default = "—", empty_values = (nothing, ""), render = nothing, value = nothing, footer = nothing,
           attrs = Dict(), visible = true, exclude_from_export = false, localize = nothing,
           initial_sort_descending = false, order = nothing)

A table column (django-tables2's): `label` for the header (default: the field's label);
`accessor` the path to the value (`"author__name"`, default the column's name); `order_by` what
sorting by it sorts on (a field name or several, default the accessor; `orderable = false` for
none); `linkify = true` links the cell to the record's `get_absolute_url` (or a function
`record -> url`); `default` for empty values; `render(value, record)` the cell's HTML (escaped
unless it returns a `SafeString`) and `value(value, record)` its plain value for exports;
`footer` a string or `table -> string`; `attrs = Dict("th" => Dict(...), "td" => Dict(...))`.
`localize = true` shows numbers and dates in the active language's format (`false`: never; `nothing`: as
they are); `initial_sort_descending = true` makes the first click on the header sort descending;
`order = (queryset, is_descending) -> (queryset, modified)` sorts by it your own way (django-tables2's
`order_<column>`; when `modified` is false the default sort is used).
"""
Base.@kwdef mutable struct Column
    label::Any = nothing
    accessor::Any = nothing
    order_by::Any = nothing
    orderable::Bool = true
    linkify::Any = nothing
    default::Any = "—"
    empty_values::Tuple = (nothing, "")
    render::Any = nothing
    value::Any = nothing
    footer::Any = nothing
    attrs::Dict{String,Any} = Dict{String,Any}()
    visible::Bool = true
    exclude_from_export::Bool = false
    localize::Union{Nothing,Bool} = nothing
    initial_sort_descending::Bool = false
    order::Any = nothing
    kind::Symbol = :plain                        # :boolean, :date, :template, :checkbox, :m2m, :email, :url, :file, :json
    options::Dict{Symbol,Any} = Dict{Symbol,Any}()
end
Column(c::Column) = c

"A ✔/✘ (or `yesno = (\"Yes\", \"No\")`) column."
BooleanColumn(; yesno = ("✔", "✘"), kw...) = Column(; kind = :boolean, options = Dict{Symbol,Any}(:yesno => yesno), kw...)
"Dates shown with the `date` filter's format (`format = \"N j, Y\"`)."
DateColumn(; format = "N j, Y", kw...) = Column(; kind = :date, options = Dict{Symbol,Any}(:format => format), kw...)
DateTimeColumn(; format = "N j, Y, P", kw...) = Column(; kind = :date, options = Dict{Symbol,Any}(:format => format), kw...)
"""
    TemplateColumn(template_code; kw...)    TemplateColumn(; template_name, kw...)

Cells rendered by a template, with `record`, `value`, `column` and `table` in the context (and
the request's context processors).
"""
TemplateColumn(code::AbstractString; kw...) = Column(; kind = :template, options = Dict{Symbol,Any}(:code => String(code)), orderable = false, kw...)
TemplateColumn(; template_name, kw...) = Column(; kind = :template, options = Dict{Symbol,Any}(:name => String(template_name)), orderable = false, kw...)
"A link to the record (or `linkify = record -> url`): its text is the value."
LinkColumn(; linkify = true, kw...) = Column(; linkify = linkify, kw...)
"A checkbox per row (`name=\"<column>\" value=\"<pk>\"`) and one in the header that selects all, for bulk actions."
CheckBoxColumn(; kw...) = Column(; kind = :checkbox, orderable = false, exclude_from_export = true, label = "", kw...)
"The related objects of a many-to-many field, joined with `separator` (each linked with `linkify_item = true`)."
ManyToManyColumn(; separator = ", ", linkify_item = false, kw...) =
    Column(; kind = :m2m, orderable = false, options = Dict{Symbol,Any}(:separator => separator, :linkify_item => linkify_item), kw...)
"A `mailto:` link."
EmailColumn(; kw...) = Column(; kind = :email, kw...)
"A link to the value."
URLColumn(; kw...) = Column(; kind = :url, kw...)
"""
    FileColumn(; verify_exists = true, text = nothing)

A stored file (a `FieldFile`): `<span title="path">basename</span>`, classed `exists` or `missing` when
`verify_exists`, in a link to the file's URL. `text` (a string or `(record, value) -> text`) replaces the
basename; `attrs` keys `"a"` and `"span"` add attributes.
"""
FileColumn(; verify_exists::Bool = true, text = nothing, kw...) =
    Column(; kind = :file, options = Dict{Symbol,Any}(:verify_exists => verify_exists, :text => text), kw...)
"""
    JSONColumn(; json_dumps_kwargs = (pretty = 2,))

The value as indented JSON in a `<pre>` (attrs key `"pre"`), for JSON and HStore fields.
"""
JSONColumn(; json_dumps_kwargs = (pretty = 2,), kw...) = Column(; kind = :json, options = Dict{Symbol,Any}(:json => json_dumps_kwargs), kw...)
"The column django-tables2 makes for a model field of its own (`Column.from_field`): files and JSON have their own."
column_for_field(f::Field) = f.kind in (:file, :image) ? FileColumn() : f.kind in (:json, :hstore) ? JSONColumn() : Column()

"""
    Table(data, req = nothing; columns = nothing, extra_columns = [], exclude = [], sequence = nothing, order_by = nothing,
          per_page = 25, paginate = true, paginator_class = Paginator, orderable = true, attrs = Dict("class" => "table"),
          empty_text = "No data", default = "—", prefix = "", page_field = "page", order_by_field = "sort",
          per_page_field = "per_page", template_name = nothing, theme = nothing, row_attrs = nothing, show_header = true,
          show_footer = true, pinned_rows_top = nothing, pinned_rows_bottom = nothing, pinned_row_attrs = Dict(),
          export_formats = (:csv, :xlsx), export_name = "table", export_trigger_param = "_export")

A table of `data`: a model, a queryset, or a vector of rows (Dicts, NamedTuples or objects).
`columns` lists them in order, each a name (`:title`) or `name => Column(...)`; for a model or
queryset, `nothing` means all its concrete fields (files and JSON get `FileColumn` and `JSONColumn`).
`extra_columns` adds (or replaces) some after them, `exclude` leaves some out and `sequence`
reorders (`[:title, :..., :edit]`, `:...` for the rest). `order_by` is the default sort.

Pagination: `per_page` rows a page, or `?per_page=` from the query string; `paginate = false` (or
`per_page = nothing`) for one page; `paginator_class = LazyPaginator` to never count the rows. The
query parameters are `page_field`, `order_by_field` and `per_page_field`, after `prefix` (which keeps
two tables on a page apart: `?<prefix>sort`).

Rendering: `theme` (`:bootstrap`, `:bootstrap4`, `:bootstrap5`, `:semantic`, their `_responsive` forms, or
django-tables2's template names, `"django_tables2/bootstrap5.html"`; the DJANGO_TABLES2_TEMPLATE setting is the
default) styles the built-in markup; `template_name` renders a template of your own (context `table`).
`row_attrs = record -> Dict(...)` gives each `<tr>` attributes; `show_header`/`show_footer` hide the head and
foot. `pinned_rows_top`/`pinned_rows_bottom` (rows, or `table -> rows`) are shown on every page, unsorted,
with class `pinned-row` and `pinned_row_attrs`.
"""
mutable struct Table
    data::Any
    request::Any
    columns::Vector{Pair{Symbol,Column}}
    order_by::Vector{String}
    per_page::Union{Nothing,Int}
    orderable::Bool
    attrs::Dict{String,Any}
    empty_text::String
    prefix::String
    template_name::Union{Nothing,String}
    row_attrs::Any
    export_formats::Tuple
    export_name::String
    model::Any
    paginator::Any
    page::Any
    paginate::Bool
    paginator_class::Any
    page_field::String
    order_by_field::String
    per_page_field::String
    show_header::Bool
    show_footer::Bool
    pinned_rows_top::Any
    pinned_rows_bottom::Any
    pinned_row_attrs::Dict{String,Any}
    theme::Symbol
    default::Any
    export_trigger_param::String
end

const TABLE_THEMES = Dict{String,Symbol}("django_tables2/table.html" => :default, "django_tables2/bootstrap.html" => :bootstrap,
    "django_tables2/bootstrap-responsive.html" => :bootstrap_responsive, "django_tables2/bootstrap4.html" => :bootstrap4,
    "django_tables2/bootstrap4-responsive.html" => :bootstrap4_responsive, "django_tables2/bootstrap5.html" => :bootstrap5,
    "django_tables2/bootstrap5-responsive.html" => :bootstrap5_responsive, "django_tables2/semantic.html" => :semantic)
const THEME_NAMES = Set(values(TABLE_THEMES))
function table_theme(theme, template_name)
    theme === nothing && template_name !== nothing && haskey(TABLE_THEMES, template_name) && return TABLE_THEMES[template_name]
    theme === nothing && template_name === nothing && (theme = get(settings, :DJANGO_TABLES2_TEMPLATE, nothing))
    theme === nothing && return :default
    t = theme isa Symbol ? theme : get(TABLE_THEMES, string(theme), Symbol(theme))
    t in THEME_NAMES || throw(ArgumentError("Table: unknown theme $(repr(theme))"))
    t
end

Base.@nospecializeinfer function Table(@nospecialize(data), req = nothing; columns = nothing, extra_columns = (), exclude = Symbol[],
                                       sequence = nothing, order_by = nothing, per_page = 25, paginate::Bool = true,
                                       paginator_class = Paginator, orderable = true, attrs = nothing,
                                       empty_text = "No data", default = "—", prefix = "", page_field = "page", order_by_field = "sort",
                                       per_page_field = "per_page", template_name = nothing, theme = nothing, row_attrs = nothing,
                                       show_header::Bool = true, show_footer::Bool = true, pinned_rows_top = nothing,
                                       pinned_rows_bottom = nothing, pinned_row_attrs = Dict{String,Any}(),
                                       export_formats = (:csv, :xlsx), export_name = "table", export_trigger_param = "_export")
    data isa Type && data <: Model && (data = objects(data))
    M = data isa QuerySet ? model_of(data) : nothing
    cols = Pair{Symbol,Column}[]
    if columns === nothing
        M === nothing && throw(ArgumentError("Table: give `columns` for data that isn't a model or queryset"))
        for f in concrete_fields(M)
            f.generated === nothing || continue
            push!(cols, f.name => column_for_field(f))
        end
    else
        for c in columns
            c isa Pair ? push!(cols, Symbol(c.first) => deepcopy(Column(c.second))) : push!(cols, Symbol(c) => Column())
        end
    end
    for c in extra_columns                              # (django-tables2's extra_columns: after the rest, or in a column's place)
        p = c isa Pair ? Symbol(c.first) => deepcopy(Column(c.second)) : Symbol(c) => Column()
        k = findfirst(x -> x.first === p.first, cols)
        k === nothing ? push!(cols, p) : (cols[k] = p)
    end
    filter!(p -> !(p.first in Symbol.(collect(exclude))), cols)
    if sequence !== nothing
        seq = Symbol.(collect(sequence))
        rest = [p for p in cols if !(p.first in seq)]
        out = Pair{Symbol,Column}[]
        for s in seq
            s === Symbol("...") ? append!(out, rest) : (k = findfirst(p -> p.first === s, cols); k === nothing || push!(out, cols[k]))
        end
        cols = out
    end
    for (name, c) in cols                               # labels from the model's fields
        c.label === nothing || continue
        fieldat(p) = M === nothing ? nothing : (try last(resolve_path(SQLCompiler(M), modelmeta(M).table, M, p)) catch; nothing end)
        f = fieldat(string(name))                      # a column named after a field: that field's label
        f isa Field || (f = fieldat(string(something(c.accessor, name))))
        c.label = f isa Field ? uppercasefirst(string(label(f))) : uppercasefirst(replace(string(name), '_' => ' '))
    end
    attrs === nothing && (attrs = get(settings, :DJANGO_TABLES2_TABLE_ATTRS, Dict{String,Any}("class" => "table")))
    t = Table(data, req, cols, order_by === nothing ? String[] : String.(string.(order_by isa Union{Symbol,AbstractString} ? [order_by] : order_by)),
              per_page, orderable, Dict{String,Any}(string(k) => v for (k, v) in attrs), string(empty_text), string(prefix),
              template_name === nothing || haskey(TABLE_THEMES, string(template_name)) ? nothing : string(template_name),
              row_attrs, Tuple(Symbol.(export_formats)), string(export_name), M, nothing, nothing,
              paginate && per_page !== nothing, paginator_class, string(page_field), string(order_by_field), string(per_page_field),
              show_header, show_footer, pinned_rows_top, pinned_rows_bottom,
              Dict{String,Any}(string(k) => v for (k, v) in pinned_row_attrs), table_theme(theme, template_name), default,
              string(export_trigger_param))
    paginate!(t)
    t
end

"Hide columns of a table (django-tables2's `table.columns.hide(name)`)."
hide_column!(t::Table, names...) = (foreach(n -> (c = table_column(t, Symbol(n)); c === nothing || (c.visible = false)), names); t)
"Show columns of a table hidden before (`table.columns.show(name)`)."
show_column!(t::Table, names...) = (foreach(n -> (c = table_column(t, Symbol(n)); c === nothing || (c.visible = true)), names); t)

param(t::Table, name) = t.prefix * name
table_column(t::Table, name::Symbol) = (k = findfirst(p -> p.first === name, t.columns); k === nothing ? nothing : t.columns[k].second)
accessor(name::Symbol, c::Column) = string(something(c.accessor, name))
column_orderable(t::Table, name::Symbol, c::Column) = t.orderable && c.orderable && c.kind ∉ (:template, :checkbox, :m2m)
order_fields(name::Symbol, c::Column) = (o = something(c.order_by, accessor(name, c));
                                          o isa Union{AbstractString,Symbol} ? [string(o)] : String.(string.(collect(o))))

"The sort asked for in the request (`?sort=-views`), checked against the columns: [(column, descending)]."
function requested_sort(t::Table)
    t.request === nothing && return Tuple{Symbol,Bool}[]
    raw = get(t.request.GET, param(t, t.order_by_field), "")
    out = Tuple{Symbol,Bool}[]
    for part in split(raw, ','; keepempty = false)
        desc = startswith(part, "-")
        # (a column's name, matched as text: a Symbol made of each request value would never be freed)
        i = findfirst(p -> string(p.first) == lstrip(part, '-'), t.columns)
        i === nothing && continue
        name, c = t.columns[i]
        c !== nothing && column_orderable(t, name, c) && push!(out, (name, desc))
    end
    out
end

"The rows in display order (the request's sort, else `order_by`), all of them."
Base.@nospecializeinfer function sorted_rows(t::Table)
    sort_ = requested_sort(t)
    keys_ = String[]
    for (name, desc) in sort_, f in order_fields(name, table_column(t, name))
        push!(keys_, desc ? (startswith(f, "-") ? f[2:end] : "-" * f) : f)
    end
    isempty(keys_) && (keys_ = t.order_by)
    d = t.data
    if d isa QuerySet
        # a column's own sort (django-tables2's order_<column>): it may sort the queryset itself
        if length(sort_) == 1 && (c = table_column(t, sort_[1][1])).order !== nothing
            qs, modified = c.order(d, sort_[1][2])
            modified && return qs
        end
        isempty(keys_) ? d : order_by(d, keys_..., "id")
    else
        rows = collect(Any, d)
        for k in reverse(keys_)                          # stable sorts, last key first
            desc = startswith(k, "-")
            path = lstrip(k, '-')
            sort!(rows; by = r -> sort_key(row_value(r, path)), rev = desc, alg = Base.Sort.DEFAULT_STABLE)
        end
        rows
    end
end
sort_key(v) = v === nothing ? (0, "") : v isa Union{Number,Dates.TimeType,AbstractString,Bool} ? (1, v) : (1, string(v))

"The rows a page: `?per_page=` (a positive number) if the request has it, else the table's."
function requested_per_page(t::Table)
    t.request === nothing && return t.per_page
    n = tryparse(Int, strip(string(get(t.request.GET, param(t, t.per_page_field), ""))))
    n === nothing || n < 1 ? t.per_page : n
end

function paginate!(t::Table)
    rows = sorted_rows(t)
    pp = requested_per_page(t)
    if !t.paginate || pp === nothing
        t.paginator = Paginator(rows, max(1, rows isa QuerySet ? count(rows) : length(rows)))
    else
        t.paginator = t.paginator_class(rows, pp)
    end
    n = t.request === nothing ? 1 : get(t.request.GET, param(t, t.page_field), "1")
    t.page = get_page(t.paginator, n)
    t
end

"""
    LazyPaginator(items, per_page; look_ahead = 1, orphans = 0)

A paginator that never counts the rows (django-tables2's): each page reads `per_page * look_ahead + 1` rows,
so it knows whether more pages follow. `num_pages` is what it has seen so far (`count` too, a lower bound);
`Table(...; paginator_class = LazyPaginator)`.
"""
mutable struct LazyPaginator
    items::Any
    per_page::Int
    orphans::Int
    look_ahead::Int
    num_pages::Union{Nothing,Int}
    final_num_pages::Union{Nothing,Int}
end
LazyPaginator(@nospecialize(items), per_page::Integer; look_ahead::Integer = 1, orphans::Integer = 0) =
    LazyPaginator(items, Int(per_page), Int(orphans), Int(look_ahead), nothing, nothing)
function validate_lazy_number(n)
    num = n isa Integer ? Int(n) : n isa AbstractFloat ? (isinteger(n) ? Int(n) : nothing) : n isa AbstractString ? tryparse(Int, strip(n)) : nothing
    num === nothing && throw(PageNotAnInteger("That page number is not an integer"))
    num < 1 && throw(EmptyPage("That page number is less than 1"))
    num
end
"Page `n` of a LazyPaginator (its Page's paginator is a Paginator of the rows seen so far)."
function Juango.page(p::LazyPaginator, n)
    num = validate_lazy_number(something(n, 1))
    bottom = (num - 1) * p.per_page
    look = (p.look_ahead - 1) * p.per_page + 1
    hi = bottom + p.per_page + p.orphans + look
    objs = p.items isa QuerySet ? collect(Any, any_vector(fetch(p.items[(bottom + 1):hi]))) : collect(Any, p.items[min(bottom + 1, end + 1):min(hi, end)])
    k = length(objs)
    if k > p.per_page + p.orphans
        p.num_pages = num + k ÷ p.per_page
        objs = objs[1:p.per_page]
    elseif num != 1 && k <= p.orphans
        throw(EmptyPage("That page contains no results"))
    else
        p.num_pages = num
        p.final_num_pages = num
    end
    seen = bottom + length(objs)
    pg = Paginator(p.items, p.per_page, seen, p.num_pages, p.orphans)
    Page(objs, num, pg, num < p.num_pages, num > 1, p.num_pages > 1, num < p.num_pages ? num + 1 : nothing, num > 1 ? num - 1 : nothing,
         isempty(objs) ? 0 : bottom + 1, seen, collect(1:p.num_pages))
end
"Whether page `n` is the last (known once it has been read)."
is_last_page(p::LazyPaginator, n) = n == p.final_num_pages
function Juango.get_page(p::LazyPaginator, n)
    try
        Juango.page(p, n)
    catch e
        e isa PageNotAnInteger ? Juango.page(p, 1) : e isa EmptyPage ? Juango.page(p, 1) : rethrow()
    end
end

"The value at `path` (`author__name` or `author.name`) of a row: a model object, a Dict, a NamedTuple."
row_value(@nospecialize(r), path::AbstractString) = lookup_value(r, path)      # (Juango.lookup_value)

cell_raw(t::Table, @nospecialize(r), name::Symbol, c::Column) = row_value(r, accessor(name, c))
isempty_value(c::Column, v) = any(e -> isequal(v, e), c.empty_values) || (v isa AbstractVector && isempty(v))

"A cell's HTML."
function cell_html(t::Table, @nospecialize(r), name::Symbol, c::Column)
    c.kind === :checkbox && return "<input type=\"checkbox\" name=\"" * escape_html(string(name)) * "\" value=\"" *
                                   escape_html(string(row_value(r, "pk"))) * "\">"
    if c.kind === :template
        ctx = Dict{String,Any}("record" => r, "value" => cell_raw(t, r, name, c), "column" => c, "table" => t)
        tpl = haskey(c.options, :code) ? cached_column_template(c.options[:code]) : get_template(c.options[:name])
        return render(tpl, ctx; request = t.request)
    end
    v = cell_raw(t, r, name, c)
    if c.kind === :m2m && v isa QuerySet
        items = collect(v)
        isempty(items) && return escape_html(string(c.default))
        sep = escape_html(string(c.options[:separator]))
        return join([c.options[:linkify_item] && (u = absolute_url(o)) !== nothing ?
                     "<a href=\"" * escape_html(u) * "\">" * escape_html(string(o)) * "</a>" : escape_html(string(o)) for o in items], sep)
    end
    c.render === nothing || return (h = c.render(v, r); h isa SafeString ? h.s : escape_html(display_string(h)))
    if c.kind === :json
        jk = c.options[:json]
        return "<pre" * attrs_html(get(c.attrs, "pre", Dict{String,Any}())) * ">" * escape_html(JSON.json(v; pairs(jk)...)) * "</pre>"
    end
    isempty_value(c, v) && return escape_html(string(c.default))
    c.kind === :file && return file_cell_html(c, r, v)
    text = if c.kind === :boolean
        yn = c.options[:yesno]
        escape_html(truthy(v) ? yn[1] : yn[2])
    elseif c.kind === :date && v isa Union{Dates.TimeType,TimeZones.ZonedDateTime}
        escape_html(format_date(v isa TimeZones.ZonedDateTime ? localtime(v) : v, c.options[:format]))
    elseif c.kind === :email
        "<a href=\"mailto:" * escape_html(string(v)) * "\">" * escape_html(string(v)) * "</a>"
    elseif c.kind === :url
        "<a href=\"" * escape_html(string(v)) * "\">" * escape_html(string(v)) * "</a>"
    elseif v isa Model
        escape_html(string(v))
    elseif c.localize === true && v isa Union{Real,Dates.TimeType}
        escape_html(string(localize(v)))
    elseif c.localize === false && v isa Real
        escape_html(string(v))
    else
        h = __html__(v)
        h === nothing ? escape_html(display_string(v)) : h
    end
    url = c.linkify === nothing || c.linkify === false ? nothing : c.linkify === true ? link_target(r, v) : c.linkify(r)
    url === nothing ? text : "<a href=\"" * escape_html(string(url)) * "\">" * text * "</a>"
end
function file_cell_html(c::Column, @nospecialize(r), v)
    name = v isa FieldFile ? v.name : hasproperty(v, :name) ? string(getproperty(v, :name)) : string(v)
    span = Dict{String,Any}(get(c.attrs, "span", Dict{String,Any}()))
    classes = String[x for x in split(string(get(span, "class", "")), ' ') if !isempty(x)]
    exists_ = nothing
    if v isa FieldFile
        c.options[:verify_exists] && (exists_ = Juango.exists(v.storage, v.name))
    elseif c.options[:verify_exists] && !isempty(name)
        exists_ = ispath(name) ? true : nothing                 # (a name that isn't a local path: neither)
    end
    exists_ === nothing || push!(classes, exists_ ? "exists" : "missing")
    span["title"] = name
    span["class"] = join(classes, " ")
    tx = c.options[:text]
    text = tx === nothing ? basename(name) : tx isa Function ? string(tx(r, v)) : string(tx)
    h = "<span" * attrs_html(span) * ">" * escape_html(text) * "</span>"
    u = v isa FieldFile ? Juango.url(v.storage, v.name) : nothing
    u === nothing ? h : "<a" * attrs_html(merge(Dict{String,Any}(get(c.attrs, "a", Dict{String,Any}())), Dict{String,Any}("href" => u))) * ">" * h * "</a>"
end
link_target(@nospecialize(r), @nospecialize(v)) = r isa Model ? absolute_url(r) : v isa Model ? absolute_url(v) : nothing

const COLUMN_TEMPLATES = Dict{String,Template}()
const COLUMN_TEMPLATES_LOCK = ReentrantLock()
cached_column_template(code::String) = lock(() -> get!(() -> Template(code), COLUMN_TEMPLATES, code), COLUMN_TEMPLATES_LOCK)

"A cell's plain value, for exports: the column's `value(value, record)`, else the value as text."
function cell_export(t::Table, @nospecialize(r), name::Symbol, c::Column)
    c.kind === :template && return strip(replace(cell_html(t, r, name, c), r"<[^>]*>" => ""))    # the rendered text
    v = cell_raw(t, r, name, c)
    c.value === nothing || return c.value(v, r)
    c.kind === :m2m && v isa QuerySet && return join(string.(collect(v)), string(c.options[:separator]))
    v isa FieldFile && return isempty(v.name) ? nothing : v.name
    isempty_value(c, v) && return nothing
    v isa Model ? string(v) : v isa TimeZones.ZonedDateTime ? DateTime(localtime(v)) : v isa SafeString ? v.s : v
end

attrs_html(d) = join([" " * escape_html(string(k)) * "=\"" * escape_html(string(v)) * "\"" for (k, v) in sort!(collect(d); by = first)])
query_url(t::Table, changes::Pair...) = begin
    q = t.request === nothing ? QueryDict() : copy(t.request.GET)
    for (k, v) in changes
        v === nothing ? delete!(q.data, k) : (q.data[k] = [string(v)])
    end
    s = urlencode(q)
    isempty(s) ? "?" : "?" * s
end

"The rows pinned above or below a table's rows (a vector, or a function of the table)."
function pinned_rows(t::Table, which)
    p = which === :top ? t.pinned_rows_top : t.pinned_rows_bottom
    p === nothing && return Any[]
    rows = p isa Function ? p(t) : p
    rows === nothing && return Any[]
    (rows isa Union{AbstractString,Number} || !applicable(iterate, rows)) && throw(ArgumentError("Table: pinned rows must be a list of rows, not $(repr(rows))"))
    collect(Any, rows)
end
"A pinned row's cell: its value as text (no column render, link or template), or the column's default."
function pinned_cell_html(t::Table, @nospecialize(r), name::Symbol, c::Column)
    v = try row_value(r, accessor(name, c)) catch; nothing end
    isempty_value(c, v) && return escape_html(string(c.default))
    escape_html(display_string(v))
end

# the markup of each theme (django-tables2's templates): the wrapper's class, the table's class, the pagination's
const THEME_WRAPPER = Dict(:default => "table-container", :bootstrap => "table-container", :bootstrap4 => "table-container",
    :bootstrap5 => "table-container", :bootstrap_responsive => "table-container table-responsive",
    :bootstrap4_responsive => "table-container table-responsive", :bootstrap5_responsive => "table-container table-responsive",
    :semantic => "ui container table-container")
const THEME_TABLE_CLASS = Dict(:default => "", :semantic => "ui celled table")
theme_table_class(th::Symbol) = get(THEME_TABLE_CLASS, th, "table")

"Header link of an orderable column: the sort it asks for next (django-tables2's `order_by_alias.next`)."
function next_sort(t::Table, name::Symbol, c::Column, sort_)
    k = findfirst(x -> x[1] === name, sort_)
    k === nothing && return (c.initial_sort_descending ? "-" : "") * string(name)
    sort_[k][2] ? string(name) : "-" * string(name)
end

function pagination_html(io::IO, t::Table)
    p, pg = t.paginator, t.page
    p.num_pages > 1 || return
    pf = param(t, t.page_field)
    th = t.theme
    href(n) = escape_html(query_url(t, pf => n))
    if th === :default
        print(io, "<nav class=\"pagination\">")
        pg.has_previous && print(io, "<a href=\"", href(pg.previous_page_number), "\" rel=\"prev\">‹ previous</a> ")
        print(io, "<span>Page ", pg.number, " of ", p.num_pages, "</span>")
        pg.has_next && print(io, " <a href=\"", href(pg.next_page_number), "\" rel=\"next\">next ›</a>")
        print(io, "</nav>")
    elseif th === :semantic
        print(io, "<div class=\"ui right floated pagination menu\">")
        pg.has_previous && print(io, "<a href=\"", href(pg.previous_page_number), "\" class=\"icon item\"><i class=\"left chevron icon\"></i></a>")
        for n in 1:p.num_pages
            print(io, "<a href=\"", href(n), "\" class=\"item", n == pg.number ? " active" : "", "\">", n, "</a>")
        end
        pg.has_next && print(io, "<a href=\"", href(pg.next_page_number), "\" class=\"icon item\"><i class=\"right chevron icon\"></i></a>")
        print(io, "</div>")
    else
        bs3 = th in (:bootstrap, :bootstrap_responsive)
        li(extra, active = false) = bs3 ? (active ? "<li class=\"active\">" : extra == "" ? "<li>" : "<li class=\"$extra\">") :
                                          "<li class=\"" * (extra == "" ? "" : extra * " ") * "page-item" * (active ? " active" : "") * "\">"
        a(n, text) = "<a href=\"" * href(n) * "\"" * (bs3 ? "" : " class=\"page-link\"") * ">" * text * "</a>"
        print(io, "<nav aria-label=\"Table navigation\"><ul class=\"pagination", bs3 ? "" : " justify-content-center", "\">")
        pg.has_previous && print(io, li("previous"), a(pg.previous_page_number, "<span aria-hidden=\"true\">&laquo;</span> previous"), "</li>")
        for n in 1:p.num_pages
            print(io, li("", n == pg.number), a(n, string(n)), "</li>")
        end
        pg.has_next && print(io, li("next"), a(pg.next_page_number, "next <span aria-hidden=\"true\">&raquo;</span>"), "</li>")
        print(io, "</ul></nav>")
    end
end

"""
    render_table(table) -> SafeString

The table's HTML: `{% render_table table %}`. With `template_name` it's that template's (context
`table`); otherwise a `<table>` with sortable headers, the page's rows (and pinned rows), footers and
pagination, in the table's theme.
"""
function render_table(t::Table)
    t.template_name === nothing || return SafeString(render(get_template(t.template_name), Dict{String,Any}("table" => t); request = t.request))
    sort_ = requested_sort(t)
    vis = [(n, c) for (n, c) in t.columns if c.visible]
    io = IOBuffer()
    th_ = t.theme
    th_ === :default || print(io, "<div class=\"", THEME_WRAPPER[th_], "\">")
    tattrs = copy(t.attrs)
    tc = theme_table_class(th_)
    if !isempty(tc)
        old = string(get(tattrs, "class", ""))
        tattrs["class"] = isempty(old) ? tc : (tc in split(old) ? old : tc * " " * old)
    end
    print(io, "<table", attrs_html(tattrs), ">")
    if t.show_header
        print(io, "<thead><tr>")
        for (name, c) in vis
            th = Dict{String,Any}(get(c.attrs, "th", Dict{String,Any}()))
            k = findfirst(x -> x[1] === name, sort_)
            if column_orderable(t, name, c)
                th["class"] = strip(string(get(th, "class", ""), " orderable", k === nothing ? "" : sort_[k][2] ? " desc" : " asc"))
            end
            th_ === :default || (th["scope"] = "col")
            print(io, "<th", attrs_html(th), ">")
            if c.kind === :checkbox
                print(io, "<input type=\"checkbox\" aria-label=\"Select all\" onclick=\"for(const b of this.closest('table').querySelectorAll('tbody input[name=&quot;",
                      escape_html(string(name)), "&quot;]'))b.checked=this.checked\">")
            elseif column_orderable(t, name, c)
                print(io, "<a href=\"", escape_html(query_url(t, param(t, t.order_by_field) => next_sort(t, name, c, sort_), param(t, t.page_field) => nothing)), "\">",
                      escape_html(string(c.label)), "</a>")
            else
                print(io, escape_html(string(c.label)))
            end
            print(io, "</th>")
        end
        print(io, "</tr></thead>")
    end
    print(io, "<tbody>")
    rows = t.page.object_list
    top, bottom = pinned_rows(t, :top), pinned_rows(t, :bottom)
    function pinned(r)
        a = copy(t.pinned_row_attrs)
        a["class"] = strip("pinned-row " * string(get(a, "class", "")))
        print(io, "<tr", attrs_html(a), ">")
        for (name, c) in vis
            print(io, "<td", attrs_html(get(c.attrs, "td", Dict{String,Any}())), ">", pinned_cell_html(t, r, name, c), "</td>")
        end
        print(io, "</tr>")
    end
    foreach(pinned, top)
    isempty(rows) && isempty(top) && isempty(bottom) && !isempty(t.empty_text) &&
        print(io, "<tr><td colspan=\"", length(vis), "\" class=\"empty\">", escape_html(t.empty_text), "</td></tr>")
    for r in rows
        print(io, "<tr", t.row_attrs === nothing ? "" : attrs_html(t.row_attrs(r)), ">")
        for (name, c) in vis
            print(io, "<td", attrs_html(get(c.attrs, "td", Dict{String,Any}())), ">", cell_html(t, r, name, c), "</td>")
        end
        print(io, "</tr>")
    end
    foreach(pinned, bottom)
    print(io, "</tbody>")
    if t.show_footer && any(x -> x[2].footer !== nothing, vis)
        print(io, "<tfoot><tr>")
        for (_, c) in vis
            print(io, "<td>", footer_html(t, c), "</td>")
        end
        print(io, "</tr></tfoot>")
    end
    print(io, "</table>")
    pagination_html(io, t)
    th_ === :default || print(io, "</div>")
    SafeString(take_string!(io))
end
footer_html(t::Table, c::Column) = (f = c.footer isa Function ? c.footer(t) : c.footer; f === nothing ? "" : f isa SafeString ? f.s : escape_html(string(f)))

# --- the template API: {{ table.columns }}, {{ table.paginated_rows }} ... for a template_name of your own ----------------

"A column as a template sees it (django-tables2's BoundColumn)."
struct BoundColumn
    table::Table
    name::Symbol
    column::Column
end
"A row as a template sees it (django-tables2's BoundRow): `record`, `cells` (HTML), `items` ((column, cell) pairs), `attrs`."
struct BoundRow
    table::Table
    record::Any
    pinned::Bool
end
function tattr(b::BoundColumn, ::Val{S}) where {S}
    t, c = b.table, b.column
    S === :name && return string(b.name)
    S === :header && return string(c.label)
    S === :orderable && return column_orderable(t, b.name, c)
    S === :is_ordered && return any(x -> x[1] === b.name, requested_sort(t))
    S === :order_by_alias && return (next = next_sort(t, b.name, c, requested_sort(t)),)
    S === :order_url && return query_url(t, param(t, t.order_by_field) => next_sort(t, b.name, c, requested_sort(t)), param(t, t.page_field) => nothing)
    S === :attrs && return Dict{String,Any}(k => SafeString(attrs_html(v)) for (k, v) in c.attrs)
    S === :footer && return SafeString(footer_html(t, c))
    S === :localize && return c.localize
    S === :visible && return c.visible
    S === :column && return c
    NOTFOUND
end
function tattr(r::BoundRow, ::Val{S}) where {S}
    t = r.table
    vis = [(n, c) for (n, c) in t.columns if c.visible]
    cell(n, c) = SafeString(r.pinned ? pinned_cell_html(t, r.record, n, c) : cell_html(t, r.record, n, c))
    S === :record && return r.record
    S === :cells && return Any[cell(n, c) for (n, c) in vis]
    S === :items && return Any[(BoundColumn(t, n, c), cell(n, c)) for (n, c) in vis]
    S === :attrs && return SafeString(attrs_html(r.pinned ? merge(copy(t.pinned_row_attrs), Dict{String,Any}("class" => strip("pinned-row " * string(get(t.pinned_row_attrs, "class", ""))))) :
                                                 t.row_attrs === nothing ? Dict{String,Any}() : t.row_attrs(r.record)))
    S === :is_pinned && return r.pinned
    NOTFOUND
end
function tattr(t::Table, ::Val{S}) where {S}
    S === :columns && return BoundColumn[BoundColumn(t, n, c) for (n, c) in t.columns if c.visible]
    S === :paginated_rows && return BoundRow[vcat([BoundRow(t, r, true) for r in pinned_rows(t, :top)], [BoundRow(t, r, false) for r in t.page.object_list],
                                                  [BoundRow(t, r, true) for r in pinned_rows(t, :bottom)])...]
    S === :rows && return BoundRow[BoundRow(t, r, false) for r in sorted_rows(t)]
    S === :has_footer && return t.show_footer && any(p -> p.second.visible && p.second.footer !== nothing, t.columns)
    S === :prefixed_page_field && return param(t, t.page_field)
    S === :prefixed_order_by_field && return param(t, t.order_by_field)
    S === :prefixed_per_page_field && return param(t, t.per_page_field)
    S === :attrs && return SafeString(attrs_html(t.attrs))
    NOTFOUND
end

Base.show(io::IO, ::MIME"text/html", t::Table) = print(io, render_table(t).s)
__html__(t::Table) = render_table(t).s

# {% render_table table %}
struct RenderTableNode <: Node
    table::FilterExpr
end
function tag_render_table(p::Parser, tok::Token)
    bits = split_contents(tok.contents)
    length(bits) == 2 || throw(TemplateSyntaxError("'render_table' takes one argument: the table"))
    RenderTableNode(parse_filter_expr(bits[2]))
end
function render!(io::IO, n::RenderTableNode, ctx::Context)
    t = eval_fe(n.table, ctx)
    t isa Table || throw(ArgumentError("render_table needs a Table, got $(typeof(t))"))
    write(io, render_table(t).s)
end
register_tag!("render_table", tag_render_table)

# --- exports ----------------------------------------------------------------------------------------------

"Header and rows of the whole table (every page, in its sort), as plain values."
function export_rows(t::Table)
    cols = [(n, c) for (n, c) in t.columns if c.visible && !c.exclude_from_export]
    header = Any[string(c.label) for (_, c) in cols]
    rows = Vector{Any}[Any[cell_export(t, r, n, c) for (n, c) in cols] for r in sorted_rows(t)]
    header, rows
end

"""
    export_response(table; format = nothing) -> HttpResponse or nothing

The whole table as a CSV or XLSX download when the request asks for it (`?_export=csv`, or
`format`), else `nothing`: `r = export_response(table); r === nothing || return r` in a view.
CSV text that starts like a formula (`=`, `+`, `-`, `@`) is prefixed with `'` so spreadsheets don't
run it; `csv_formulas = true` turns that off.
"""
function export_response(t::Table; format = nothing, csv_formulas::Bool = false)
    f = format === nothing ? (t.request === nothing ? nothing : get(t.request.GET, param(t, t.export_trigger_param), nothing)) : string(format)
    (f === nothing || isempty(f)) && return nothing
    fmt = Symbol(lowercase(f))
    fmt in t.export_formats || return nothing
    header, rows = export_rows(t)
    if fmt === :csv
        r = HttpResponse(csv_string(header, rows; formulas = csv_formulas); content_type = "text/csv; charset=utf-8")
        setheader!(r, "Content-Disposition", content_disposition(t.export_name * ".csv"; attachment = true))
        return r
    elseif fmt === :xlsx
        r = HttpResponse(xlsx_bytes(vcat([header], rows)); content_type = MIME_TYPES[".xlsx"])
        setheader!(r, "Content-Disposition", content_disposition(t.export_name * ".xlsx"; attachment = true))
        return r
    end
    nothing
end
"A link that exports the table in `format`, keeping the page's parameters."
export_url(t::Table, format) = query_url(t, param(t, t.export_trigger_param) => string(format))

# {% export_url "csv" %} / {% export_url "csv" "_format" %}: the page's URL asking for an export (django-tables2's), the
# trigger parameter the view's (its `export_trigger_param`), else "_export"
struct ExportUrlNode <: Node
    format::FilterExpr
    param::Union{Nothing,FilterExpr}
end
function tag_export_url(p::Parser, tok::Token)
    bits = split_contents(tok.contents)
    2 <= length(bits) <= 3 || throw(TemplateSyntaxError("'export_url' takes a format and, optionally, the trigger parameter"))
    ExportUrlNode(parse_filter_expr(bits[2]), length(bits) == 3 ? parse_filter_expr(bits[3]) : nothing)
end
function render!(io::IO, n::ExportUrlNode, ctx::Context)
    fmt = display_string(eval_fe(n.format, ctx))
    pname = n.param === nothing ? nothing : display_string(eval_fe(n.param, ctx))
    if pname === nothing
        v = lookup(ctx, "view")
        pname = v isa ViewCall ? opt(v, :export_trigger_param, "_export") : "_export"
    end
    q = ctx.request === nothing ? QueryDict() : copy(ctx.request.GET)
    q.data[string(pname)] = [fmt]
    write(io, escape_html("?" * urlencode(q)))
end
register_tag!("export_url", tag_export_url)

# --- views (django-tables2's SingleTableMixin, MultiTableMixin and ExportMixin) ---------------------------------------------

push!(GENERIC_OPTIONS, :table_class, :table_options, :table_data, :table_pagination, :context_table_name, :export_formats,
      :export_name, :export_trigger_param, :tables, :tables_data, :table_prefix)
VIEW_METHODS[:SingleTableView] = READ_METHODS
VIEW_METHODS[:MultiTableView] = READ_METHODS
TEMPLATE_SUFFIX[:SingleTableView] = "_list"

"A table as a view configures it: pagination from `table_pagination` (false, or `(per_page = 10, paginator_class = ...)`) or `paginate_by`."
function view_table!(v::ViewCall, t::Table)
    tp = opt(v, :table_pagination)
    changed = false
    if tp === false
        t.paginate = false; changed = true
    else
        pb = opt(v, :paginate_by)
        pb === nothing || (t.per_page = Int(pb); t.paginate = true; changed = true)
        if tp !== nothing && tp !== true
            for (k, x) in pairs(tp)
                k === :per_page ? (t.per_page = Int(x)) : k === :paginator_class ? (t.paginator_class = x) :
                    throw(ArgumentError("table_pagination: unknown option '$k'"))
            end
            t.paginate = true; changed = true
        end
        pc = opt(v, :paginator_class)
        pc === nothing || (t.paginator_class = pc; changed = true)
    end
    changed && paginate!(t)
    t
end
function view_export(v::ViewCall, t::Table)
    fmts = opt(v, :export_formats)
    fmts === nothing && return nothing
    t.export_formats = Tuple(Symbol.(fmts isa Union{Symbol,AbstractString} ? [fmts] : collect(fmts)))
    t.export_name = string(opt(v, :export_name, "table"))
    t.export_trigger_param = string(opt(v, :export_trigger_param, "_export"))
    export_response(t)
end

"""
    SingleTableView(Model; table_class = nothing, table_options = (;), table_data = nothing, table_pagination = nothing,
                    context_table_name = "table", export_formats = nothing, export_name = "table",
                    export_trigger_param = "_export", ListView options...)

A ListView with a Table of its objects in the context (django-tables2's SingleTableView): `table_class(data, req)`
makes it (default `Table(data, req; table_options...)`), from `table_data` (a value or `req -> data`) or the
view's queryset. `table_pagination = false` shows every row; `(per_page = 10, paginator_class = LazyPaginator)` or
`paginate_by` set the pages. With `export_formats` (ExportMixin), `?_export=csv` downloads the table.
"""
SingleTableView(::Type{T}; kw...) where {T<:Model} =
    generic_view(:SingleTableView, T, kw) do v
        v.object_list = hook(:get_queryset, v)
        td = opt(v, :table_data)
        data = td === nothing ? v.object_list : td isa Function ? td(v.request) : td
        tc = opt(v, :table_class)
        t = tc === nothing ? Table(data, v.request; pairs(opt(v, :table_options, (;)))...) : tc(data, v.request)
        view_table!(v, t)
        r = view_export(v, t)
        r === nothing || return r
        ctx = Dict{String,Any}(string(opt(v, :context_table_name, "table")) => t, "object_list" => v.object_list)
        n = hook(:get_context_object_name, v, v.object_list)
        n === nothing || (ctx[n] = v.object_list)
        render_view(v, ctx)
    end

"""
    MultiTableView(; tables, tables_data = nothing, table_prefix = "table_{}-", context_table_name = "tables", template, ...)

Several tables on one page (django-tables2's MultiTableMixin): `tables` are Tables, or functions `req -> Table`
(`(data, req) -> Table` with `tables_data`); each without a prefix gets `table_prefix` with its number (from 0), so
their sorts and pages are apart. The template gets them as `tables`.
"""
MultiTableView(; kw...) =
    generic_view(:MultiTableView, nothing, kw; label = "MultiTableView") do v
        ts = opt(v, :tables)
        ts === nothing && throw(ArgumentError("MultiTableView: no tables were given (`tables`)"))
        data = opt(v, :tables_data)
        data === nothing || length(data) == length(ts) || throw(ArgumentError("MultiTableView: tables_data and tables differ in length"))
        out = Table[]
        for (i, x) in enumerate(ts)
            t = data !== nothing ? x(data[i], v.request) : x isa Table ? Table((getfield(x, f) for f in fieldnames(Table))...) : x(v.request)   # (a copy: the view's own is shared by requests)
            t.request = v.request
            isempty(t.prefix) && (t.prefix = replace(string(opt(v, :table_prefix, "table_{}-")), "{}" => string(i - 1)))
            paginate!(t)
            view_table!(v, t)
            push!(out, t)
        end
        render_view(v, Dict{String,Any}(string(opt(v, :context_table_name, "tables")) => out))
    end

csv_string(header, rows; formulas::Bool = false) = sprint() do io
    println(io, join([csv_field(v; formulas) for v in header], ","))
    foreach(r -> println(io, join([csv_field(v; formulas) for v in r], ",")), rows)
end

end # module Tables
