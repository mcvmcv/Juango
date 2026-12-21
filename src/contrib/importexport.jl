# Import and export of model rows (django-import-export, #568) ----------------------------------------------
#
#     r = ModelResource(Sample; fields = [:id, :name, :plate, :volume, ResourceField(:plate__project__name; column_name = "Project")],
#                       fk = Dict(:plate => :label))
#     write("samples.xlsx", export_data(r, filter(Sample; plate__project = p); format = :xlsx))
#     res = import_data(r, read("samples.xlsx"); format = :xlsx)          # a dry run: nothing is kept
#     res.totals                       # Dict(:new => 3, :update => 10, :skip => 40, :invalid => 0, ...)
#     has_errors(res) || import_data(r, read("samples.xlsx"); format = :xlsx, dry_run = false)
#
# Formats: CSV, TSV, XLSX, XLS, ODS, JSON and YAML both ways, HTML exported only. Rows match existing records by
# `import_id_fields` (the id by default; a natural key such as `[:code]` is often better for reference data
# maintained in spreadsheets). Each value goes through the field's form conversion and the model's validation;
# foreign keys are given by id, or by a field of the related model (`fk = Dict(:plate => :label)`), as are
# many-to-many fields (a comma-separated list). An import runs in one transaction: a dry run, or any invalid row,
# rolls all of it back, and the result says row by row what would change and why a row is refused. The
# resource's hooks (`before_import_row`, `skip_row`, `before_save_instance`, ...) are django-import-export's
# `Resource` methods. The admin offers it as Import and Export buttons (`Admin.register!(Sample; import_export =
# r)`), and the `import` and `export` commands from the command line.

"""
    ResourceField(attribute = nothing; name, column_name, default, readonly = false, dehydrate = nothing)

A column of a `ModelResource` that isn't simply a model field (django-import-export's `Field`), given in its
`fields` among the field names:

- `attribute`: the model field it is (`:volume`), or a path through relations (`:plate__project__name`: exported
  only), or nothing for a column computed by `dehydrate`.
- `name`: its key in the resource (default: the attribute).
- `column_name`: its header (default: the name).
- `default`: the value when the object's is `nothing` (export) or the cell is blank (import); a function is called.
- `readonly`: exported, not imported.
- `dehydrate(obj)`: its exported value (django-import-export's `dehydrate_method` and `dehydrate_<field>`); such
  a column isn't imported.
"""
struct ResourceField
    name::Symbol
    attribute::Union{Nothing,Symbol}
    column_name::Union{Nothing,String}
    default::Any
    readonly::Bool
    dehydrate::Any
end
function ResourceField(attribute = nothing; name = nothing, column_name = nothing, default = NO_DEFAULT, readonly::Bool = false, dehydrate = nothing)
    attribute === nothing && name === nothing && throw(ArgumentError("ResourceField: give an attribute or a name"))
    ResourceField(Symbol(something(name, attribute)), attribute === nothing ? nothing : Symbol(attribute),
                  column_name === nothing ? nothing : string(column_name), default, readonly, dehydrate)
end

"The hooks a `ModelResource` takes (django-import-export's `Resource` methods)."
const RESOURCE_HOOKS = (:before_import, :after_import, :before_import_row, :after_import_row, :skip_row, :for_delete,
                        :before_save_instance, :after_save_instance, :before_delete_instance, :after_delete_instance,
                        :before_export, :after_export, :filter_export)

"How a model's rows are exported and imported: see `ModelResource(...)`."
struct ModelResource
    model::Any
    fields::Vector{Symbol}
    import_id_fields::Vector{Symbol}
    headers::Dict{Symbol,String}
    fk::Dict{Symbol,Symbol}
    skip_unchanged::Bool
    delete_column::Union{Nothing,String}
    before_save::Any                     # nothing, or (obj, row::Dict{Symbol,Any}) -> anything
    convert::Dict{Symbol,Any}            # field => (render = value -> cell, clean = cell -> value)
    declared::Dict{Symbol,ResourceField} # columns that aren't simply a model field
    hooks::Dict{Symbol,Any}              # RESOURCE_HOOKS given
    options::Dict{Symbol,Any}            # use_bulk, batch_size, skip_diff, report_skipped, store_instance, ...
end

"How rows that aren't a model's are exported and imported (django-import-export's `Resource`): see `Resource(...)`."
struct Resource
    fields::Vector{Symbol}
    import_id_fields::Vector{Symbol}
    headers::Dict{Symbol,String}
    skip_unchanged::Bool
    delete_column::Union{Nothing,String}
    convert::Dict{Symbol,Any}
    declared::Dict{Symbol,ResourceField}
    hooks::Dict{Symbol,Any}
    options::Dict{Symbol,Any}
end
"A resource: a `ModelResource` or a `Resource`."
const AnyResource = Union{ModelResource,Resource}
"The hooks only a `Resource` (not a model's) takes: where its objects come from and go to."
const NONMODEL_HOOKS = (:get_queryset, :init_instance, :get_instance, :save_instance, :delete_instance)

"""
    Resource(; fields, import_id_fields = [], headers = Dict(), skip_unchanged = false, delete_column = nothing,
             convert = Dict(), dehydrate = Dict(), name = nothing, hooks..., options...)

Export and import of rows that aren't a model's (django-import-export's `Resource`, without a model): `Dict`s
(keyed by `Symbol` or `String`), `NamedTuple`s or structs, exported from any collection and imported through your
own functions. `fields` are its columns: names (`:title`, or a path `:author__name` through nested values) or
`ResourceField`s (`attribute`, `column_name`, `default`, `readonly`, `dehydrate`), with `headers`, `convert` and
`dehydrate` as a `ModelResource`'s. A value missing from an object is `nothing`.

    r = Resource(; fields = [:sku, ResourceField(:qty; column_name = "Quantity")],
                 get_queryset = () -> stock_rows(), save_instance = (obj, is_create, row; kw...) -> store!(obj))
    export_data(r; format = :csv)                     # get_queryset's rows (or export_data(r, rows))
    import_data(r, read("stock.csv"); format = :csv, dry_run = false)

Where its objects come from and go to (django-import-export's methods to override), each optional:
`get_queryset() -> rows` (what an export without rows exports), `get_instance(values, row) -> obj or nothing`
(the existing object a row is, from the cleaned `values`, a `Dict` of field => value; default nothing: every row is
new), `init_instance(row) -> obj` (a new object, default a `Dict{Symbol,Any}`), `save_instance(obj, is_create, row;
dry_run)` and `delete_instance(obj, row; dry_run)`. A row's values are set on the object (`obj[key] = v` for a
`Dict`, else `setproperty!`) before it's saved. The other hooks and options are a `ModelResource`'s (but no
`use_bulk`, `fk` or model validation): `before_import`, `after_import`, `before_import_row`, `after_import_row`,
`skip_row`, `for_delete`, `before_save_instance`, `after_save_instance`, `before_delete_instance`,
`after_delete_instance`, `before_export`, `after_export`, `filter_export`; `skip_diff`, `report_skipped`,
`store_instance`, `use_transactions` (an import runs in a transaction unless false, so database writes in
`save_instance` are rolled back by a dry run or an invalid row) and `chunk_size`.
"""
function Resource(; fields, import_id_fields = Symbol[], headers = Dict(), skip_unchanged::Bool = false, delete_column = nothing,
                  convert = Dict(), dehydrate = Dict(), name = nothing, skip_diff::Bool = false, report_skipped::Bool = true,
                  store_instance::Bool = false, use_transactions = nothing, chunk_size = nothing, kw...)
    hooks = Dict{Symbol,Any}()
    for (k, v) in kw
        (k in RESOURCE_HOOKS || k in NONMODEL_HOOKS) || throw(ArgumentError("Resource: unknown option '$k'"))
        v === nothing || (hooks[k] = v)
    end
    declared = Dict{Symbol,ResourceField}()
    names = Symbol[]
    for x in collect(fields)
        d = x isa ResourceField ? x : ResourceField(Symbol(x))
        declared[d.name] = d
        push!(names, d.name)
    end
    for (k, f) in dehydrate
        n = Symbol(k)
        d = get(declared, n, nothing)
        declared[n] = d === nothing ? ResourceField(n; dehydrate = f) : ResourceField(d.name, d.attribute, d.column_name, d.default, d.readonly, f)
        n in names || push!(names, n)
    end
    conv = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in convert)
    for (k, c) in conv
        k in names || throw(ArgumentError("Resource: convert names '$k', which isn't one of the resource's fields"))
        c isa NamedTuple && issubset(keys(c), (:render, :clean)) && !isempty(c) ||
            throw(ArgumentError("Resource: convert[:$k] must be (render = f, clean = g), either one or both"))
    end
    ids = Symbol.(collect(import_id_fields))
    for n in ids
        n in names || throw(ArgumentError("Resource: import_id_fields names '$n', which isn't one of its fields"))
    end
    opts = Dict{Symbol,Any}(:use_bulk => false, :skip_diff => skip_diff, :report_skipped => report_skipped, :store_instance => store_instance,
                            :use_transactions => use_transactions, :chunk_size => chunk_size, :name => name)
    Resource(names, ids, Dict{Symbol,String}(Symbol(k) => string(v) for (k, v) in headers), skip_unchanged,
             delete_column === nothing ? nothing : string(delete_column), conv, declared, hooks, opts)
end
function with_fields(r::Resource, names)
    keep = Symbol[n for n in r.fields if n in Symbol.(collect(names))]
    Resource(keep, r.import_id_fields, r.headers, r.skip_unchanged, r.delete_column,
             Dict{Symbol,Any}(k => v for (k, v) in r.convert if k in keep), r.declared, r.hooks, r.options)
end
resource_name(r::Resource) = something(r.options[:name], "Resource")
Base.show(io::IO, r::Resource) = print(io, "<Resource: ", join(r.fields, ", "), ">")
readonly_column(r::Resource, n::Symbol) = (d = r.declared[n]; d.readonly || d.dehydrate !== nothing || d.attribute === nothing)

"A value of a row that isn't a model's: a `Dict`'s entry (by `Symbol` or `String`), else a property, through a `__` path."
function resource_value(obj, path::Symbol)
    v = obj
    for part in split(string(path), "__")
        v === nothing && return nothing
        k = Symbol(part)
        v = if v isa AbstractDict
            haskey(v, k) ? v[k] : get(v, String(k), nothing)
        else
            hasproperty(v, k) ? getproperty(v, k) : nothing
        end
    end
    v
end
"Set a value of an object that isn't a model's (a `Dict`'s entry, else a property)."
function set_resource_value!(obj, n::Symbol, v)
    if obj isa AbstractDict
        keytype(obj) <: AbstractString || (keytype(obj) === Any && haskey(obj, String(n))) ? (obj[String(n)] = v) : (obj[n] = v)
    else
        setproperty!(obj, n, v)
    end
    obj
end

"""
    ModelResource(Model; fields = nothing, exclude = [], import_id_fields = [:id], headers = Dict(),
                  fk = Dict(), skip_unchanged = true, delete_column = nothing, before_save = nothing,
                  convert = Dict(), dehydrate = Dict(), name = nothing, hooks..., options...)

- `fields`: the columns, in order (default: the id and every concrete field and many-to-many). A
  `ResourceField` among them is a column of its own (a path through relations, a computed column, a
  default); a name with `__` (`:plate__name`) is a related object's field, exported only.
- `import_id_fields`: the fields that find a row's existing record; a row matching none is new.
- `headers`: column headers other than the field names (`Dict(:volume => "Volume (µl)")`); on
  import a column is matched by its header, the field's name or its label, ignoring case.
- `fk`: foreign keys and many-to-many fields given by a field of the related model, not its id.
- `skip_unchanged`: rows that change nothing are reported as skipped and not saved.
- `delete_column`: a column whose true values (1, yes, true, x) delete the row's record.
- `before_save(obj, row)`: called on each record before it's validated and saved (set a user, a default).
- `convert`: a field's own conversion, for a column whose form in the file differs from what's
  stored (a django-import-export widget's `render` and `clean`): `Dict(:well => (render = p ->
  well_name(p, 96), clean = s -> well_index(s, 96)))`. `render` (export) gets the stored value
  (not `nothing`); `clean` (import) gets the cell (not blank: blank cells are handled as the field
  handles them). Either may be left out. An exception or `nothing` from `clean` makes the row
  invalid, with the exception's message.
- `dehydrate`: a column's exported value, `Dict(:full_title => obj -> ...)` (django-import-export's
  `dehydrate_<field>`); a name that isn't a model field is a column of its own, exported only.
- `name`: what the admin calls the resource, when it offers several.

The hooks, django-import-export's `Resource` methods (`row` is a `Dict` of header => cell, which
`before_import_row` may change; each gets `dry_run` as a keyword, and may take others with `kw...`):
`before_import(rows; kw...)` (the file's rows, the header first), `after_import(rows, result; kw...)`,
`before_import_row(row; row_number, kw...)`, `after_import_row(row, row_result; row_number, kw...)`,
`skip_row(obj, original, row, errors) -> Bool` (as well as `skip_unchanged`; `original` is the record as
it was, `nothing` for a new one), `for_delete(row, obj) -> Bool` (instead of `delete_column`),
`before_save_instance(obj, row; kw...)`, `after_save_instance`, `before_delete_instance`,
`after_delete_instance`, `filter_export(qs; kw...) -> qs`, `before_export(qs; kw...)` and
`after_export(qs, rows; kw...)` (the rows may be changed).

The options: `use_bulk` (new rows `bulk_create`d, changed ones `bulk_update`d and deleted ones
deleted together, in batches of `batch_size`, default 1000: no signals, no many-to-many values),
`skip_diff` (no diff in the results), `report_skipped = true` (false: skipped rows left out of the
results, though counted), `store_instance` (each row's result keeps its object), `use_transactions`
(default the IMPORT_EXPORT_USE_TRANSACTIONS setting, true: false saves the valid rows even when others
are invalid, and a dry run saves nothing rather than rolling back), `clean_model_instances = false`
(django-import-export's default: the fields' conversions only; true: the model's validation too, `full_clean`, so a
row it refuses is invalid rather than an error from the database), `chunk_size` (export: rows read at a
time, default the IMPORT_EXPORT_CHUNK_SIZE setting, 100) and `use_natural_foreign_keys` (foreign keys
as their natural key, `natural_key`/`get_by_natural_key`, a JSON list).
"""
function ModelResource(T::Type; fields = nothing, exclude = Symbol[], import_id_fields = [:id], headers = Dict(),
                       fk = Dict(), skip_unchanged::Bool = true, delete_column = nothing, before_save = nothing,
                       convert = Dict(), dehydrate = Dict(), name = nothing, use_bulk::Bool = false, batch_size::Integer = 1000,
                       skip_diff::Bool = false, report_skipped::Bool = true, store_instance::Bool = false, use_transactions = nothing,
                       clean_model_instances::Bool = false, chunk_size = nothing, use_natural_foreign_keys::Bool = false, kw...)
    meta = modelmeta(T)
    hooks = Dict{Symbol,Any}()
    for (k, v) in kw
        k in RESOURCE_HOOKS || throw(ArgumentError("ModelResource: unknown option '$k'"))
        v === nothing || (hooks[k] = v)
    end
    default = vcat([:id], Symbol[f.name for f in concrete_fields(T) if f.name !== :id && f.kind !== :m2m], Symbol[f.name for f in meta.m2m])
    declared = Dict{Symbol,ResourceField}()
    names = Symbol[]
    ex = Symbol.(collect(exclude))
    for x in (fields === nothing ? default : collect(fields))
        if x isa ResourceField
            declared[x.name] = x
            push!(names, x.name)
        else
            n = Symbol(x)
            n in ex && continue
            occursin("__", string(n)) && (declared[n] = ResourceField(n; readonly = true))
            push!(names, n)
        end
    end
    model_name(n) = n === :id || findfield(meta, n) !== nothing || any(f -> f.name === n, meta.m2m)
    for (k, f) in dehydrate                       # (dehydrate_<field>: a column of its own when it isn't a model field)
        n = Symbol(k)
        d = get(declared, n, nothing)
        declared[n] = d === nothing ? ResourceField(model_name(n) ? n : nothing; name = n, dehydrate = f) :
                      ResourceField(d.name, d.attribute, d.column_name, d.default, d.readonly, f)
        n in names || push!(names, n)
    end
    for n in names
        d = get(declared, n, nothing)
        a = d === nothing ? n : d.attribute
        (a === nothing || occursin("__", string(a)) || model_name(a)) ||
            throw(ArgumentError("ModelResource: $(nameof(T)) has no field '$a'"))
    end
    conv = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in convert)
    for (k, c) in conv
        k in names || throw(ArgumentError("ModelResource: convert names '$k', which isn't one of the resource's fields"))
        c isa NamedTuple && issubset(keys(c), (:render, :clean)) && !isempty(c) ||
            throw(ArgumentError("ModelResource: convert[:$k] must be (render = f, clean = g), either one or both"))
    end
    opts = Dict{Symbol,Any}(:use_bulk => use_bulk, :batch_size => Int(batch_size), :skip_diff => skip_diff, :report_skipped => report_skipped,
                            :store_instance => store_instance, :use_transactions => use_transactions,
                            :clean_model_instances => clean_model_instances, :chunk_size => chunk_size,
                            :use_natural_foreign_keys => use_natural_foreign_keys, :name => name)
    ModelResource(T, names, Symbol.(collect(import_id_fields)), Dict{Symbol,String}(Symbol(k) => string(v) for (k, v) in headers),
                  Dict{Symbol,Symbol}(Symbol(k) => Symbol(v) for (k, v) in fk), skip_unchanged,
                  delete_column === nothing ? nothing : string(delete_column), before_save, conv, declared, hooks, opts)
end
"The resource with only some of its columns (the admin's export field choice)."
function with_fields(r::ModelResource, names)
    keep = Symbol[n for n in r.fields if n in Symbol.(collect(names))]
    ModelResource(r.model, keep, r.import_id_fields, r.headers, r.fk, r.skip_unchanged, r.delete_column, r.before_save,
                  Dict{Symbol,Any}(k => v for (k, v) in r.convert if k in keep), r.declared, r.hooks, r.options)
end
"What the admin calls a resource: its `name`, else the model's and \"resource\"."
resource_name(r::ModelResource) = something(r.options[:name], string(nameof(r.model)) * "Resource")
Base.show(io::IO, r::ModelResource) = print(io, "<ModelResource ", nameof(r.model), ": ", join(r.fields, ", "), ">")

"The model field a resource column is (its name, or its `ResourceField`'s attribute), or nothing (a path, a computed column)."
function model_attr(r::ModelResource, n::Symbol)
    d = get(r.declared, n, nothing)
    d === nothing && return n
    a = d.attribute
    (a === nothing || occursin("__", string(a))) ? nothing : a
end
"Whether a column is exported only: a path, a computed column, or `readonly`."
function readonly_column(r::ModelResource, n::Symbol)
    d = get(r.declared, n, nothing)
    d !== nothing && (d.readonly || d.dehydrate !== nothing || model_attr(r, n) === nothing)
end
function resource_field(r, n)
    a = model_attr(r, n)
    (a === nothing || a === :id) && return nothing
    something(findfield(modelmeta(r.model), a),
              (i = findfirst(f -> f.name === a, modelmeta(r.model).m2m); i === nothing ? nothing : modelmeta(r.model).m2m[i]))
end
function header_of(r::AnyResource, n::Symbol)
    d = get(r.declared, n, nothing)
    d !== nothing && d.column_name !== nothing && return d.column_name
    get(r.headers, n, string(n))
end
field_default(d::ResourceField) = d.default isa Union{Function,Type} ? d.default() : d.default

# --- export ---

"A value of a related object, through a path of relations (`plate__project__name`), or nothing where the path ends."
function path_value(@nospecialize(obj), path::Symbol)
    v = obj
    for part in split(string(path), "__")
        v === nothing && return nothing
        v = getproperty(v, Symbol(part))
    end
    v
end

"A field's value of an object as exported: foreign keys as ids or their `fk` field, many-to-many as a comma-separated list."
function export_value(r::ModelResource, @nospecialize(obj), n::Symbol, typed::Bool)
    d = get(r.declared, n, nothing)
    if d !== nothing
        v = d.dehydrate !== nothing ? d.dehydrate(obj) :
            d.attribute === nothing ? nothing :
            model_attr(r, n) === nothing ? path_value(obj, d.attribute) : model_export_value(r, obj, n, typed)
        v === nothing && !(d.default isa NoDefault) && (v = field_default(d))
        v isa Model && (v = string(v))
        v === nothing || typed || v isa Union{Number,Bool,AbstractString} || (v = v isa Union{Date,DateTime} ? string(v) : string(v))
        return v
    end
    model_export_value(r, obj, n, typed)
end
function model_export_value(r::ModelResource, @nospecialize(obj), n::Symbol, typed::Bool)
    c = get(r.convert, n, nothing)
    if c !== nothing && haskey(c, :render)
        v = model_attr(r, n) === :id ? obj.pk : (f = resource_field(r, n); f.kind === :m2m ? collect(getproperty(obj, f.name)) : field_data(obj, attname(f)))
        return v === nothing ? nothing : c.render(v)
    end
    model_attr(r, n) === :id && return obj.pk
    f = resource_field(r, n)
    if f.kind === :m2m
        lf = get(r.fk, n, get(r.fk, f.name, :id))
        return join([string(lf === :id ? o.pk : getproperty(o, lf)) for o in getproperty(obj, f.name)], ", ")
    elseif f.kind === :fk
        id = field_data(obj, attname(f))
        id === nothing && return nothing
        if r.options[:use_natural_foreign_keys] && has_natural_key(related_model(f))
            rel = getproperty(obj, f.name)
            return rel === nothing ? nothing : JSON.json(collect(natural_key(rel)))
        end
        lf = get(r.fk, n, get(r.fk, f.name, nothing))
        return lf === nothing ? id : (rel = getproperty(obj, f.name); rel === nothing ? nothing : getproperty(rel, lf))
    end
    v = field_data(obj, attname(f))
    v === nothing && return nothing
    typed && (v isa Union{Number,Bool,Date,DateTime,AbstractString}) && return v
    value_to_json(f, v)
end

resource_hook(r::AnyResource, k::Symbol) = get(r.hooks, k, nothing)

"""
    export_rows(resource, queryset = all; fields = nothing) -> Vector{Vector{Any}}

The header row and a row per object, as the resource defines them (only `fields`' columns, when given), through
its `filter_export`, `before_export` and `after_export` hooks.
"""
function export_rows(r::ModelResource, qs = objects(r.model); typed::Bool = false, fields = nothing)
    fields === nothing || (r = with_fields(r, fields))
    h = resource_hook(r, :filter_export)
    h === nothing || (qs = h(qs))
    h = resource_hook(r, :before_export)
    h === nothing || h(qs)
    rows = Vector{Vector{Any}}()
    push!(rows, Any[header_of(r, n) for n in r.fields])
    chunk = something(r.options[:chunk_size], get(settings, :IMPORT_EXPORT_CHUNK_SIZE, nothing), 100)
    for o in (qs isa QuerySet ? iterator(qs; chunk_size = chunk) : qs)
        push!(rows, Any[export_value(r, o, n, typed) for n in r.fields])
    end
    h = resource_hook(r, :after_export)
    h === nothing || h(qs, rows)
    rows
end

"The formats the admin offers by default (django-import-export's without its optional XLS)."
const IMPORT_EXPORT_FORMATS = (:csv, :xlsx, :tsv, :ods, :json, :yaml, :html)
"Every format an export can be in: the defaults and XLS (Excel 97-2003), which a setting or `format = :xls` asks for."
const ALL_EXPORT_FORMATS = (IMPORT_EXPORT_FORMATS..., :xls)
"The formats an import can read (HTML is exported only, as django-import-export's)."
const IMPORT_FORMATS_READABLE = (:csv, :xlsx, :xls, :tsv, :ods, :json, :yaml)
format_symbol(x) = (s = Symbol(lowercase(string(x))); s === :yml ? :yaml : s)
"""
    export_formats() / import_formats()

The formats the admin offers: the IMPORT_EXPORT_EXPORT_FORMATS (IMPORT_EXPORT_IMPORT_FORMATS) setting, else
IMPORT_EXPORT_FORMATS, else all of them (`[:csv, :xlsx, :tsv, :ods, :json, :yaml, :html]`; an import can't read HTML).
"""
export_formats() = [format_symbol(x) for x in something(get(settings, :IMPORT_EXPORT_EXPORT_FORMATS, nothing),
                                                        get(settings, :IMPORT_EXPORT_FORMATS, nothing), IMPORT_EXPORT_FORMATS)]
import_formats() = [f for f in (format_symbol(x) for x in something(get(settings, :IMPORT_EXPORT_IMPORT_FORMATS, nothing),
                                                                     get(settings, :IMPORT_EXPORT_FORMATS, nothing), IMPORT_EXPORT_FORMATS))
                    if f in IMPORT_FORMATS_READABLE]

tsv_field(v) = (f = csv_field(v); occursin('\t', f) && !startswith(f, '"') ? "\"" * replace(f, '"' => "\"\"") * "\"" : f)

"YAML of a list of mappings: a row each, header => value."
function yaml_rows(rows)
    length(rows) <= 1 && return "[]\n"
    io = IOBuffer()
    hs = string.(rows[1])
    for row in rows[2:end]
        for (j, (h, v)) in enumerate(zip(hs, row))
            print(io, j == 1 ? "- " : "  ")
            yaml_value(io, h); print(io, ": ")
            yaml_value(io, v isa Union{Date,DateTime} ? string(v) : v)
            print(io, '\n')
        end
    end
    String(take!(io))
end

"An HTML table of the rows (the header in `<thead>`), as django-import-export's HTML export."
function html_rows(rows)
    io = IOBuffer()
    print(io, "<table>\n<thead>\n<tr>")
    foreach(h -> print(io, "<th>", escape_html(string(h)), "</th>"), rows[1])
    print(io, "</tr>\n</thead>\n<tbody>\n")
    for row in rows[2:end]
        print(io, "<tr>")
        foreach(v -> print(io, "<td>", v === nothing ? "" : escape_html(string(v)), "</td>"), row)
        print(io, "</tr>\n")
    end
    print(io, "</tbody>\n</table>\n")
    String(take!(io))
end

xml_esc(s) = replace(string(s), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")
"An OpenDocument spreadsheet (.ods) of one sheet holding `rows`, as bytes."
function ods_bytes(rows; sheet::AbstractString = "Sheet1")
    io = IOBuffer()
    print(io, """<?xml version="1.0" encoding="UTF-8"?>
<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2"><office:body><office:spreadsheet><table:table table:name="$(xml_esc(sheet))">""")
    for row in rows
        print(io, "<table:table-row>")
        for v in row
            if v === nothing
                print(io, "<table:table-cell/>")
            elseif v isa Bool
                print(io, "<table:table-cell office:value-type=\"boolean\" office:boolean-value=\"", v, "\"><text:p>", uppercase(string(v)), "</text:p></table:table-cell>")
            elseif v isa Real
                print(io, "<table:table-cell office:value-type=\"float\" office:value=\"", v, "\"><text:p>", v, "</text:p></table:table-cell>")
            elseif v isa Union{Date,DateTime}
                print(io, "<table:table-cell office:value-type=\"date\" office:date-value=\"", v, "\"><text:p>", v, "</text:p></table:table-cell>")
            else
                print(io, "<table:table-cell office:value-type=\"string\"><text:p>", xml_esc(v), "</text:p></table:table-cell>")
            end
        end
        print(io, "</table:table-row>")
    end
    print(io, "</table:table></office:spreadsheet></office:body></office:document-content>")
    manifest = """<?xml version="1.0" encoding="UTF-8"?>
<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>"""
    zip_bytes(["mimetype" => Vector{UInt8}(codeunits("application/vnd.oasis.opendocument.spreadsheet")),
               "META-INF/manifest.xml" => Vector{UInt8}(codeunits(manifest)),
               "content.xml" => take!(io)])
end

"""
    read_ods(data::Vector{UInt8}) -> Vector{Vector{Any}}

The rows of the first sheet of an OpenDocument spreadsheet: strings, numbers (Int when whole), booleans, dates
and `nothing` for empty cells, padded to the widest row.
"""
function read_ods(data::Vector{UInt8})
    z = unzip_entries(data; want = n -> n == "content.xml")
    haskey(z, "content.xml") || throw(ArgumentError("not an OpenDocument spreadsheet (no content.xml)"))
    xml = String(z["content.xml"])
    t = match(r"<table:table\b[^>]*>(.*?)</table:table>"s, xml)
    t === nothing && throw(ArgumentError("the spreadsheet has no sheets"))
    attr(a, name) = (m = match(Regex("\\b" * name * "=\"([^\"]*)\""), a); m === nothing ? nothing : xml_unescape(m[1]))
    rows = Vector{Vector{Any}}()
    for rm in eachmatch(r"<table:table-row\b([^>]*?)(?:/>|>(.*?)</table:table-row>)"s, t[1])
        cells = Any[]
        rm[2] === nothing || for cm in eachmatch(r"<table:(?:covered-)?table-cell\b([^>]*?)(?:/>|>(.*?)</table:(?:covered-)?table-cell>)"s, rm[2])
            a, body = cm[1], something(cm[2], "")
            vt = attr(a, "office:value-type")
            val = if vt === nothing
                nothing
            elseif vt in ("float", "percentage", "currency")
                x = parse(Float64, attr(a, "office:value")); isinteger(x) && abs(x) < 2^53 ? Int(x) : x
            elseif vt == "boolean"
                attr(a, "office:boolean-value") == "true"
            elseif vt == "date"
                s = attr(a, "office:date-value"); occursin('T', s) ? DateTime(s[1:min(end, 23)]) : Date(s)
            else
                join([xml_unescape(replace(p[1], r"<text:s\b[^>]*/>" => " ", r"<[^>]+>" => "")) for p in eachmatch(r"<text:p\b[^>]*>(.*?)</text:p>"s, body)], "\n")
            end
            n = something(tryparse(Int, something(attr(a, "table:number-columns-repeated"), "1")), 1)
            append!(cells, fill(val, val === nothing ? min(n, 1024) : n))
        end
        while !isempty(cells) && cells[end] === nothing
            pop!(cells)
        end
        n = something(tryparse(Int, something(attr(rm[1], "table:number-rows-repeated"), "1")), 1)
        for _ in 1:(isempty(cells) ? min(n, 1) : n)
            push!(rows, copy(cells))
        end
    end
    while !isempty(rows) && all(isnothing, rows[end])
        pop!(rows)
    end
    w = isempty(rows) ? 0 : maximum(length, rows)
    foreach(r -> append!(r, fill(nothing, w - length(r))), rows)
    rows
end

"""
    export_data(resource, queryset = all; format = :csv, fields = nothing) -> Vector{UInt8}

The objects as a CSV (with formula protection, `csv_field`; lines end with `\\r\\n`, as RFC 4180
and Python's csv module have them), TSV, XLSX, XLS (Excel 97-2003), ODS, JSON (a list of objects keyed by header), YAML (the
same) or HTML (a table) file; only `fields`' columns, when given.
"""
function export_data(r::ModelResource, qs = objects(r.model); format = :csv, fields = nothing)
    fmt = format_symbol(format)
    fmt in ALL_EXPORT_FORMATS || throw(ArgumentError("export_data: format is one of $(join(ALL_EXPORT_FORMATS, ", ")), not $(repr(format))"))
    typed = fmt in (:xlsx, :xls, :ods)
    format_rows(export_rows(r, qs; typed = typed, fields = fields), fmt, string(modelmeta(r.model).verbose_name_plural))
end
"Rows (the header first) as a file in an export format (`export_data`'s): bytes."
function format_rows(rows, fmt::Symbol, sheet::AbstractString)
    bytes(s) = Vector{UInt8}(codeunits(s))
    fmt === :csv && return bytes(join([join(csv_field.(row), ",") for row in rows], "\r\n") * "\r\n")
    fmt === :tsv && return bytes(join([join(tsv_field.(row), "\t") for row in rows], "\r\n") * "\r\n")
    fmt === :xlsx && return xlsx_bytes(rows; sheet = sheet)
    fmt === :xls && return xls_bytes(rows; sheet = sheet)
    fmt === :ods && return ods_bytes(rows; sheet = sheet)
    fmt === :yaml && return bytes(yaml_rows(rows))
    fmt === :html && return bytes(html_rows(rows))
    hs = string.(rows[1])          # (each object's keys in the columns' order)
    jv(v) = JSON.json(v isa Union{Date,DateTime} ? string(v) : v)
    bytes("[" * join(["{" * join([JSON.json(h) * ": " * jv(v) for (h, v) in zip(hs, row)], ", ") * "}" for row in rows[2:end]], ", ") * "]")
end
const EXPORT_TYPES = Dict(:csv => "text/csv; charset=utf-8", :xlsx => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                          :json => "application/json", :tsv => "text/tab-separated-values; charset=utf-8",
                          :ods => "application/vnd.oasis.opendocument.spreadsheet", :xls => "application/vnd.ms-excel", :yaml => "text/yaml; charset=utf-8",
                          :html => "text/html; charset=utf-8")

"A download of `export_data(resource, queryset; format, fields)` named `filename` (default: the model's plural name and the date)."
function export_download(r::ModelResource, qs = objects(r.model); format = :csv, filename = nothing, fields = nothing)
    fmt = format_symbol(format)
    name = something(filename, replace(string(modelmeta(r.model).verbose_name_plural), ' ' => '-') * "-" * string(today()) * "." * string(fmt))
    resp = HttpResponse(export_data(r, qs; format = fmt, fields = fields); content_type = EXPORT_TYPES[fmt])
    setheader!(resp, "Content-Disposition", content_disposition(name; attachment = true))
    resp
end

# --- import ---

"""
One row of an import: what happened (`:new`, `:update`, `:skip`, `:delete`, `:invalid`, or `:error` for an
exception), the changes, the errors, the object's key (`object_id`) and, with `store_instance`, the object.
"""
struct RowResult
    number::Int                                   # the row's line in the file (the header is line 1)
    kind::Symbol
    object_repr::String
    diff::Vector{Tuple{String,Any,Any}}           # (field, old value, new value)
    errors::Dict{String,Vector{String}}           # field (or "row") => messages
    object_id::Any
    instance::Any
end
RowResult(number, kind, object_repr, diff, errors) = RowResult(number, kind, object_repr, diff, errors, nothing, nothing)
"What an import did (or would do): the rows, totals per kind, columns it didn't use and errors about the file itself."
struct ImportResult
    rows::Vector{RowResult}
    totals::Dict{Symbol,Int}
    ignored_columns::Vector{String}
    errors::Vector{String}
    dry_run::Bool
end
"Whether an import refused anything: a file error, an invalid row or an exception (then nothing was kept)."
has_errors(res::ImportResult) = !isempty(res.errors) || any(r -> r.kind in (:invalid, :error), res.rows) ||
                                get(res.totals, :invalid, 0) + get(res.totals, :error, 0) > 0

text_of(data) = data isa AbstractString ? String(data) : String(copy(data))

"""
    read_table(data; format) -> Vector{Vector{Any}}

The rows of a CSV or TSV (`String` or bytes), XLSX, XLS or ODS (bytes), JSON or YAML (a list of objects: the keys
are the header) file, the header first.
"""
function read_table(data; format)
    fmt = format_symbol(format)
    fmt === :csv && return Vector{Any}[Vector{Any}(r) for r in parse_csv(text_of(data))]
    fmt === :tsv && return Vector{Any}[Vector{Any}(r) for r in parse_csv(text_of(data); delimiter = '\t')]
    bytes_of(d) = d isa AbstractString ? Vector{UInt8}(codeunits(d)) : Vector{UInt8}(d)
    fmt === :xlsx && return read_xlsx(bytes_of(data))
    fmt === :xls && return read_xls(bytes_of(data))
    fmt === :ods && return read_ods(bytes_of(data))
    if fmt in (:json, :yaml)
        items = fmt === :json ? JSON.parse(text_of(data)) : parse_yaml(text_of(data))
        items === nothing && return Vector{Any}[]
        items isa AbstractVector && all(x -> x isa AbstractDict, items) ||
            throw(ArgumentError("a $(uppercase(string(fmt))) import is a list of objects"))
        isempty(items) && return Vector{Any}[]
        hs = String[]
        for it in items, k in keys(it)                # (every key, the first object's first, in their order)
            string(k) in hs || push!(hs, string(k))
        end
        return vcat(Vector{Any}[Any[h for h in hs]], Vector{Any}[Any[get(it, h, nothing) for h in hs] for it in items])
    end
    throw(ArgumentError("format is one of $(join(IMPORT_FORMATS_READABLE, ", ")), not $(repr(format))"))
end
"The import format of a file name (`.csv`, `.tsv`, `.xlsx`, `.xls`, `.ods`, `.json`, `.yaml`/`.yml`), or nothing."
function format_of(filename)
    e = lowercase(splitext(string(filename))[2])
    f = isempty(e) ? nothing : format_symbol(e[2:end])
    f in IMPORT_FORMATS_READABLE ? f : nothing
end

norm_header(h) = lowercase(replace(strip(string(h)), r"[\s_]+" => " "))
"Which resource field each column is (nothing for a column it doesn't use)."
function column_fields(r::ModelResource, header)
    names = Dict{String,Symbol}()
    for n in r.fields
        readonly_column(r, n) && continue
        names[norm_header(n)] = n
        names[norm_header(header_of(r, n))] = n
        f = resource_field(r, n)
        f === nothing || (names[norm_header(label(f))] = n)
    end
    Union{Nothing,Symbol}[get(names, norm_header(h), nothing) for h in header]
end

truthy_cell(v) = v === true || (v isa Real && v == 1) || (v isa AbstractString && lowercase(strip(v)) in ("1", "true", "yes", "y", "x"))
cell_string(v) = v === nothing ? "" : v isa AbstractFloat && isinteger(v) ? string(Int(v)) : string(v)

blank_cell(v) = v === nothing || (v isa AbstractString && isempty(strip(v)))

"A cell as the field's value: `(value, error)`."
function import_value(r::ModelResource, f::Field, n::Symbol, v)
    d = get(r.declared, n, nothing)
    d !== nothing && blank_cell(v) && !(d.default isa NoDefault) && return field_default(d), nothing
    c = get(r.convert, n, nothing)
    if c !== nothing && haskey(c, :clean) && !blank_cell(v)
        val = try
            c.clean(v)
        catch e
            return nothing, e isa ValidationError ? join(reduce(vcat, collect(values(e.errors)); init = String[]), " ") :
                            e isa ErrorException ? e.msg : sprint(showerror, e)
        end
        val === nothing && return nothing, "$(repr(cell_string(v))) isn't a valid $(header_of(r, n))."
        return val, nothing
    end
    if f.kind === :m2m
        R, lf = related_model(f), get(r.fk, n, get(r.fk, f.name, :id))
        keys_ = [strip(s) for s in split(cell_string(v), ',') if !isempty(strip(s))]
        objs = Any[]
        for k in keys_
            o = first(filter(base_objects(R), Q(lf => (lf === :id ? parse_pk(R, k) : k))))
            o === nothing && return nothing, "No $(modelmeta(R).verbose_name) with $lf $(repr(k))."
            push!(objs, o)
        end
        return objs, nothing
    elseif f.kind === :fk
        s = strip(cell_string(v))
        isempty(s) && return nothing, nothing
        R = related_model(f)
        if r.options[:use_natural_foreign_keys] && has_natural_key(R)
            key = try JSON.parse(s) catch; nothing end
            key isa AbstractVector || (key = Any[s])
            o = try get_by_natural_key(R, key...) catch; nothing end
            o === nothing && return nothing, "No $(modelmeta(R).verbose_name) with the natural key $(repr(s))."
            return o, nothing
        end
        lf = get(r.fk, n, get(r.fk, f.name, :id))
        o = first(filter(base_objects(R), Q(lf => (lf === :id ? parse_pk(R, s) : s))))
        o === nothing && return nothing, "No $(modelmeta(R).verbose_name) with $lf $(repr(s))."
        return o, nothing
    end
    f.kind in (:date, :datetime) && v isa Real && !(v isa Bool) && (v = excel_date(v))      # an Excel date serial
    f.kind === :date && v isa DateTime && (v = Date(v))
    v isa Union{Date,DateTime} && return v, nothing
    f.kind === :bool && v isa Bool && return v, nothing
    val, err = to_julia(f, cell_string(v))
    val, err
end

same_value(a, b) = isequal(a, b) || (a isa Model && b isa Model && a.pk == b.pk) ||
                   (a isa AbstractVector && b isa AbstractVector && Set(x isa Model ? x.pk : x for x in a) == Set(x isa Model ? x.pk : x for x in b))
shown(v) = v isa Model ? string(v) : v isa AbstractVector ? join(string.(v), ", ") : v


"Rows waiting to be written together (`use_bulk`)."
struct ImportBatch
    creates::Vector{Any}
    updates::Vector{Any}
    update_fields::Vector{Symbol}
    deletes::Vector{Any}
end
ImportBatch() = ImportBatch(Any[], Any[], Symbol[], Any[])
function flush_batch!(r::ModelResource, b::ImportBatch; all::Bool = false)
    n = r.options[:batch_size]
    T = r.model
    if !isempty(b.creates) && (all || length(b.creates) >= n)
        bulk_create(T[o for o in b.creates]; batch_size = n); empty!(b.creates)
    end
    if !isempty(b.updates) && (all || length(b.updates) >= n)
        isempty(b.update_fields) || bulk_update(T[o for o in b.updates], copy(b.update_fields); batch_size = n)
        empty!(b.updates); empty!(b.update_fields)
    end
    if !isempty(b.deletes) && (all || length(b.deletes) >= n)
        delete!(filter(base_objects(T); pk__in = [o.pk for o in b.deletes])); empty!(b.deletes)
    end
end

call_hook(r::AnyResource, k::Symbol, args...; kw...) = (h = resource_hook(r, k); h === nothing ? nothing : h(args...; kw...))

"""
    import_data(resource, data; format, dry_run = true, raise_errors = false, use_transactions) -> ImportResult

Import a file's rows (see the comment at the top of this file). With `dry_run` (the default) nothing is kept:
the result says what would happen. Without it, the rows are saved in one transaction, unless some row is invalid
or raises an exception (an `:error` row; `raise_errors` raises it instead): then nothing is kept either. With
`use_transactions = false` (or the resource's or the IMPORT_EXPORT_USE_TRANSACTIONS setting), a dry run saves
nothing and a real one keeps the valid rows.
"""
function import_data(r::AnyResource, data; format, dry_run::Bool = true, raise_errors::Bool = false, use_transactions = nothing)
    rows = read_table(data; format = format)
    fmt = format_symbol(format)
    results, ignored, file_errors = RowResult[], String[], String[]
    isempty(rows) && return ImportResult(results, Dict{Symbol,Int}(), ignored, ["The file has no rows."], dry_run)
    call_hook(r, :before_import, rows; dry_run = dry_run)
    header = rows[1]
    cols = column_fields(r, header)
    append!(ignored, [string(h) for (h, c) in zip(header, cols) if c === nothing && !(r.delete_column !== nothing && norm_header(h) == norm_header(r.delete_column))])
    delcol = r.delete_column === nothing ? nothing : findfirst(h -> norm_header(h) == norm_header(r.delete_column), header)
    for idf in r.import_id_fields
        idf in cols || idf === :id || push!(file_errors, "The file has no column for $(idf), which finds each row's record.")
    end
    isempty(file_errors) || return ImportResult(results, Dict{Symbol,Int}(), ignored, file_errors, dry_run)
    use_tx = something(use_transactions, r.options[:use_transactions], get(settings, :IMPORT_EXPORT_USE_TRANSACTIONS, nothing), true) === true
    persist = use_tx || !dry_run
    batch = r.options[:use_bulk] ? ImportBatch() : nothing
    totals = Dict{Symbol,Int}(k => 0 for k in (:new, :update, :skip, :delete, :invalid, :error))
    run = function ()
        for (k, row) in enumerate(rows[2:end])
            skip_blank_row(row, fmt) && continue
            res = try
                use_tx && batch === nothing ? atomic(() -> import_row(r, cols, header, row, k + 1, delcol; dry_run, persist, batch)) :
                                              import_row(r, cols, header, row, k + 1, delcol; dry_run, persist, batch)
            catch e
                (raise_errors || e isa InterruptException) && rethrow()
                RowResult(k + 1, :error, "", Tuple{String,Any,Any}[], Dict("row" => [sprint(showerror, e)]))
            end
            totals[res.kind] = get(totals, res.kind, 0) + 1
            (res.kind === :skip && !r.options[:report_skipped]) || push!(results, res)
        end
        if batch !== nothing && persist
            try
                flush_batch!(r, batch; all = true)
            catch e
                raise_errors && rethrow()
                push!(file_errors, sprint(showerror, e))
            end
        end
        use_tx && (dry_run || totals[:invalid] + totals[:error] > 0 || !isempty(file_errors)) && set_rollback!(true)
    end
    use_tx ? atomic(run) : run()
    res = ImportResult(results, totals, ignored, file_errors, dry_run)
    call_hook(r, :after_import, rows, res; dry_run = dry_run)
    res
end

"""
Whether an import passes over a row with no content: an empty line of a CSV or TSV file (as tablib's reader does;
a line of empty cells, `,,`, is a row), and in a spreadsheet (XLSX, XLS, ODS) a row of empty cells only with the
IMPORT_EXPORT_IMPORT_IGNORE_BLANK_LINES setting (default false: django-import-export's).
"""
function skip_blank_row(row, fmt::Symbol)
    blank = all(blank_cell, row)
    fmt in (:csv, :tsv) && return length(row) <= 1 && blank
    fmt in (:xlsx, :xls, :ods) && return blank && get(settings, :IMPORT_EXPORT_IMPORT_IGNORE_BLANK_LINES, false) === true
    false
end

"A copy of a loaded object as it is (its values, not its caches): a row's `original`."
copy_instance(@nospecialize(obj)) = (o = typeof(obj)(copy(getfield(obj, :_data)::Dict{Symbol,Any}), Dict{Symbol,Any}()); setfield!(o, :_db, getfield(obj, :_db)); o)

function import_row(r::ModelResource, cols, header, row, number, delcol; dry_run::Bool = true, persist::Bool = true, batch = nothing)
    T = r.model
    rowd = Dict{String,Any}(string(h) => (j <= length(row) ? row[j] : nothing) for (j, h) in enumerate(header))
    if resource_hook(r, :before_import_row) !== nothing
        call_hook(r, :before_import_row, rowd; row_number = number, dry_run = dry_run)
        row = Any[get(rowd, string(h), nothing) for h in header]          # (the hook may change the cells)
    end
    errors = Dict{String,Vector{String}}()
    vals = Dict{Symbol,Any}()
    for (j, n) in enumerate(cols)
        n === nothing && continue
        v = j <= length(row) ? row[j] : nothing
        if model_attr(r, n) === :id
            s = strip(cell_string(v))
            vals[:id] = isempty(s) ? nothing : parse_pk(T, s)
            continue
        end
        val, err = import_value(r, resource_field(r, n), n, v)
        err === nothing ? (vals[n] = val) : (errors[string(n)] = [err])
    end
    # the existing record, by the import id fields
    obj = nothing
    keyvals = [model_attr(r, n) => get(vals, n, nothing) for n in r.import_id_fields]
    if all(p -> p.second !== nothing && p.second != "", keyvals)
        obj = first(filter(base_objects(T), [Q(p.first => (p.second isa Model ? p.second.pk : p.second)) for p in keyvals]...))
    end
    new = obj === nothing
    keep = r.options[:store_instance]
    result(kind, o, diff) = (res = RowResult(number, kind, o === nothing || (kind === :new && o.pk === nothing && !persist) ? "" : string(o),
                                             r.options[:skip_diff] ? Tuple{String,Any,Any}[] : diff, errors,
                                             o === nothing ? nothing : o.pk, keep ? o : nothing);
                             call_hook(r, :after_import_row, rowd, res; row_number = number, dry_run = dry_run); res)
    deleting = resource_hook(r, :for_delete) !== nothing ? call_hook(r, :for_delete, rowd, something(obj, T())) === true :
               delcol !== nothing && delcol <= length(row) && truthy_cell(row[delcol])
    if deleting
        obj === nothing && return result(:skip, nothing, Tuple{String,Any,Any}[])
        call_hook(r, :before_delete_instance, obj, rowd; dry_run = dry_run)
        name = string(obj)
        gone = keep ? copy_instance(obj) : obj
        if persist
            batch === nothing ? delete!(obj) : push!(batch.deletes, obj)
            batch === nothing || flush_batch!(r, batch)
        end
        call_hook(r, :after_delete_instance, gone, rowd; dry_run = dry_run)
        res = RowResult(number, :delete, name, Tuple{String,Any,Any}[], errors, gone.pk, keep ? gone : nothing)
        call_hook(r, :after_import_row, rowd, res; row_number = number, dry_run = dry_run)
        return res
    end
    isempty(errors) || return result(:invalid, obj, Tuple{String,Any,Any}[])
    original = new ? nothing : copy_instance(obj)
    new && (obj = T(); haskey(vals, :id) && vals[:id] !== nothing && setproperty!(obj, :id, vals[:id]))
    diff = Tuple{String,Any,Any}[]
    m2m = Pair{Symbol,Any}[]
    changed_fields = Symbol[]
    for (n, v) in vals
        n === :id && continue
        f = resource_field(r, n)
        if f.kind === :m2m
            old = new ? Any[] : collect(getproperty(obj, f.name))
            same_value(old, v) || (push!(diff, (header_of(r, n), shown(old), shown(v))); push!(m2m, f.name => v))
            continue
        end
        old = new ? nothing : (f.kind === :fk ? getproperty(obj, f.name) : field_data(obj, attname(f)))
        if new || !same_value(old, v)
            new || (push!(diff, (header_of(r, n), shown(old), shown(v))); push!(changed_fields, f.name))
            setproperty!(obj, f.name, v)
        end
    end
    skip = !new && isempty(diff) && r.skip_unchanged
    resource_hook(r, :skip_row) === nothing || (skip = skip || call_hook(r, :skip_row, obj, original, rowd, errors) === true)
    skip && return result(:skip, new ? nothing : obj, diff)
    r.before_save === nothing || r.before_save(obj, vals)
    if r.options[:clean_model_instances]
        for (k, msgs) in model_errors(obj; exclude = [n for n in keys(vals) if model_attr(r, n) !== :id && resource_field(r, n).kind === :m2m])
            errors[string(k)] = msgs
        end
    end
    isempty(errors) || return result(:invalid, new ? nothing : obj, diff)
    call_hook(r, :before_save_instance, obj, rowd; dry_run = dry_run)
    if persist
        if batch === nothing
            save!(obj)
            for (n, v) in m2m
                set!(getproperty(obj, n), v)
            end
        else
            new ? push!(batch.creates, obj) : (push!(batch.updates, obj); union!(batch.update_fields, changed_fields))
            flush_batch!(r, batch)
        end
    end
    call_hook(r, :after_save_instance, obj, rowd; dry_run = dry_run)
    if new
        for (n, v) in vals
            n === :id || push!(diff, (header_of(r, n), nothing, shown(v)))
        end
    end
    result(new ? :new : :update, obj, diff)
end

# --- a Resource's rows (not a model's) ---

"A column's exported value of an object that isn't a model's."
function export_value(r::Resource, obj, n::Symbol, typed::Bool)
    d = r.declared[n]
    v = d.dehydrate !== nothing ? d.dehydrate(obj) : d.attribute === nothing ? nothing : resource_value(obj, d.attribute)
    c = get(r.convert, n, nothing)
    d.dehydrate === nothing && v !== nothing && c !== nothing && haskey(c, :render) && (v = c.render(v))
    v === nothing && !(d.default isa NoDefault) && (v = field_default(d))
    v === nothing && return nothing
    typed && v isa Union{Number,Bool,Date,DateTime,AbstractString} && return v
    v isa Union{Number,Bool,AbstractString} ? v : string(v)
end

"""
    export_rows(r::Resource, rows = get_queryset(); fields = nothing) -> Vector{Vector{Any}}

The header and a row per object of `rows` (any collection), as the resource defines them.
"""
function export_rows(r::Resource, qs = nothing; typed::Bool = false, fields = nothing)
    fields === nothing || (r = with_fields(r, fields))
    if qs === nothing
        resource_hook(r, :get_queryset) === nothing && throw(ArgumentError("export_rows: give the rows, or the resource a get_queryset"))
        qs = call_hook(r, :get_queryset)
    end
    h = resource_hook(r, :filter_export)
    h === nothing || (qs = h(qs))
    h = resource_hook(r, :before_export)
    h === nothing || h(qs)
    rows = Vector{Vector{Any}}()
    push!(rows, Any[header_of(r, n) for n in r.fields])
    chunk = something(r.options[:chunk_size], get(settings, :IMPORT_EXPORT_CHUNK_SIZE, nothing), 100)
    for o in (qs isa QuerySet ? iterator(qs; chunk_size = chunk) : qs)
        push!(rows, Any[export_value(r, o, n, typed) for n in r.fields])
    end
    h = resource_hook(r, :after_export)
    h === nothing || h(qs, rows)
    rows
end
"`export_data(r::Resource, rows = get_queryset(); format, fields)`: as a `ModelResource`'s."
function export_data(r::Resource, qs = nothing; format = :csv, fields = nothing)
    fmt = format_symbol(format)
    fmt in ALL_EXPORT_FORMATS || throw(ArgumentError("export_data: format is one of $(join(ALL_EXPORT_FORMATS, ", ")), not $(repr(format))"))
    format_rows(export_rows(r, qs; typed = fmt in (:xlsx, :xls, :ods), fields = fields), fmt, resource_name(r))
end
"`export_download(r::Resource, rows = get_queryset(); format, filename, fields)`: a download (default name `export-<date>.<format>`)."
function export_download(r::Resource, qs = nothing; format = :csv, filename = nothing, fields = nothing)
    fmt = format_symbol(format)
    resp = HttpResponse(export_data(r, qs; format = fmt, fields = fields); content_type = EXPORT_TYPES[fmt])
    setheader!(resp, "Content-Disposition", content_disposition(something(filename, "export-" * string(today()) * "." * string(fmt)); attachment = true))
    resp
end

function column_fields(r::Resource, header)
    names = Dict{String,Symbol}()
    for n in r.fields
        readonly_column(r, n) && continue
        names[norm_header(n)] = n
        names[norm_header(header_of(r, n))] = n
    end
    Union{Nothing,Symbol}[get(names, norm_header(h), nothing) for h in header]
end

"A cell as a `Resource` field's value: `(value, error)` (the cell itself, `convert`'s `clean`, or the default for a blank one)."
function import_value(r::Resource, n::Symbol, v)
    d = r.declared[n]
    if blank_cell(v)
        return (d.default isa NoDefault ? nothing : field_default(d)), nothing
    end
    c = get(r.convert, n, nothing)
    (c === nothing || !haskey(c, :clean)) && return v, nothing
    val = try
        c.clean(v)
    catch e
        return nothing, e isa ValidationError ? join(reduce(vcat, collect(values(e.errors)); init = String[]), " ") :
                        e isa ErrorException ? e.msg : sprint(showerror, e)
    end
    val === nothing && return nothing, "$(repr(cell_string(v))) isn't a valid $(header_of(r, n))."
    val, nothing
end

function import_row(r::Resource, cols, header, row, number, delcol; dry_run::Bool = true, persist::Bool = true, batch = nothing)
    rowd = Dict{String,Any}(string(h) => (j <= length(row) ? row[j] : nothing) for (j, h) in enumerate(header))
    if resource_hook(r, :before_import_row) !== nothing
        call_hook(r, :before_import_row, rowd; row_number = number, dry_run = dry_run)
        row = Any[get(rowd, string(h), nothing) for h in header]
    end
    errors = Dict{String,Vector{String}}()
    vals = Dict{Symbol,Any}()
    for (j, n) in enumerate(cols)
        n === nothing && continue
        val, err = import_value(r, n, j <= length(row) ? row[j] : nothing)
        err === nothing ? (vals[n] = val) : (errors[string(n)] = [err])
    end
    obj = resource_hook(r, :get_instance) === nothing ? nothing : call_hook(r, :get_instance, vals, rowd)
    new = obj === nothing
    keep = r.options[:store_instance]
    repr_of(o) = o === nothing || o isa AbstractDict ? "" : string(o)
    result(kind, o, diff) = (res = RowResult(number, kind, repr_of(o), r.options[:skip_diff] ? Tuple{String,Any,Any}[] : diff, errors,
                                             nothing, keep ? o : nothing);
                             call_hook(r, :after_import_row, rowd, res; row_number = number, dry_run = dry_run); res)
    newobj() = resource_hook(r, :init_instance) === nothing ? Dict{Symbol,Any}() : call_hook(r, :init_instance, rowd)
    deleting = resource_hook(r, :for_delete) !== nothing ? call_hook(r, :for_delete, rowd, something(obj, newobj())) === true :
               delcol !== nothing && delcol <= length(row) && truthy_cell(row[delcol])
    if deleting
        new && return result(:skip, nothing, Tuple{String,Any,Any}[])
        call_hook(r, :before_delete_instance, obj, rowd; dry_run = dry_run)
        persist && call_hook(r, :delete_instance, obj, rowd; dry_run = dry_run)
        call_hook(r, :after_delete_instance, obj, rowd; dry_run = dry_run)
        return result(:delete, obj, Tuple{String,Any,Any}[])
    end
    isempty(errors) || return result(:invalid, obj, Tuple{String,Any,Any}[])
    new && (obj = newobj())
    diff = Tuple{String,Any,Any}[]
    for n in r.fields
        haskey(vals, n) || continue
        a = something(r.declared[n].attribute, n)
        old = new ? nothing : resource_value(obj, a)
        v = vals[n]
        if new || !isequal(old, v)
            push!(diff, (header_of(r, n), old, v))
            set_resource_value!(obj, a, v)
        end
    end
    skip = !new && isempty(diff) && r.skip_unchanged
    resource_hook(r, :skip_row) === nothing || (skip = skip || call_hook(r, :skip_row, obj, nothing, rowd, errors) === true)
    skip && return result(:skip, new ? nothing : obj, diff)
    call_hook(r, :before_save_instance, obj, rowd; dry_run = dry_run)
    persist && call_hook(r, :save_instance, obj, new, rowd; dry_run = dry_run)
    call_hook(r, :after_save_instance, obj, rowd; dry_run = dry_run)
    result(new ? :new : :update, obj, diff)
end
