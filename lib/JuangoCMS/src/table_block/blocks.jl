# --- tables in a StreamField: TableBlock (Wagtail's wagtail.contrib.table_block) and TypedTableBlock -----------------
# (wagtail.contrib.typed_table_block). A TableBlock's value is a Dict as the editor writes it: "data" (rows of cells,
# strings or nothing), "table_header_choice", "first_row_is_table_header", "first_col_is_header", "table_caption",
# "cell" (each cell's className and hidden) and "mergeCells". A TypedTableBlock's columns are blocks: its value is a
# TypedTable. Their editors are plain HTML forms and the editor's script (templates/cms/admin/includes/scripts.html).

"The table options a TableBlock starts from (Wagtail's DEFAULT_TABLE_OPTIONS: Handsontable's, which the editor reads)."
const DEFAULT_TABLE_OPTIONS = Dict{String,Any}(
    "minSpareRows" => 0, "startRows" => 3, "startCols" => 3, "colHeaders" => false, "rowHeaders" => false,
    "contextMenu" => Any["row_above", "row_below", "---------", "col_left", "col_right", "---------", "remove_row",
                         "remove_col", "---------", "undo", "redo"],
    "editor" => "text", "stretchH" => "all", "height" => 108, "renderer" => "text", "autoColumnSize" => false)

"""
    TableBlock(; required = true, help_text = nothing, table_options = nothing, kw...)

A table of text that the editor types into (Wagtail's TableBlock): the value is a Dict, `"data"` its rows (vectors of
strings, `nothing` for an empty cell), with the header choice (`"table_header_choice"`: `"row"`, `"column"`, `"both"`
or `"neither"`), `"table_caption"`, and each cell's `"className"` and `"hidden"` (`"cell"`) and merged cells
(`"mergeCells"`). `table_options` changes `DEFAULT_TABLE_OPTIONS` (`"startRows"`, `"startCols"`, `"renderer" => "html"`
to show the cells' HTML as it is, ...). Rendered with `table_block/blocks/table.html`.
"""
struct TableBlock <: Block
    table_options::Dict{String,Any}
    meta::BlockMeta
end
function TableBlock(; required = true, help_text = nothing, table_options = nothing, kw...)
    TableBlock(get_table_options(; table_options = table_options),
               BlockMeta((; icon = "table", template = "table_block/blocks/table.html", required, help_text, kw...)))
end

"""
    get_table_options(; table_options = nothing) -> Dict

`DEFAULT_TABLE_OPTIONS` with `table_options` over them (Wagtail's `TableBlock.get_table_options`): `"contextMenu" =>
true` keeps the default menu, and `"language"` is the active language unless given.
"""
function get_table_options(; table_options = nothing)
    opts = copy(DEFAULT_TABLE_OPTIONS)
    if table_options !== nothing
        given = Dict{String,Any}(string(k) => v for (k, v) in pairs(table_options))
        get(given, "contextMenu", nothing) === true && delete!(given, "contextMenu")
        merge!(opts, given)
    end
    haskey(opts, "language") || (opts["language"] = Juango.get_language())
    opts
end
get_table_options(b::TableBlock; table_options = nothing) = get_table_options(; table_options = table_options)
"Whether a TableBlock shows its cells' HTML as it is (its `\"renderer\"` option is `\"html\"`)."
is_html_renderer(b::TableBlock) = get(b.table_options, "renderer", "text") == "html"

"The cells' metadata with only what's safe kept (`row`, `col`, `className`, `hidden`: a `renderer` could run script)."
function table_clean_cell_metadata!(v)
    v isa AbstractDict || return v
    cell = get(v, "cell", nothing)
    (cell === nothing || cell === false || (cell isa AbstractVector && isempty(cell))) && return v
    v["cell"] = cell isa AbstractVector ?
        Any[Dict{String,Any}(string(k) => x for (k, x) in m if string(k) in ("row", "col", "className", "hidden")) for m in cell if m isa AbstractDict] :
        Any[]
    v
end
table_dict(v) = v isa AbstractString ? (isempty(strip(v)) ? nothing : Juango.JSON.parse(v)) :
                v isa AbstractDict ? Dict{String,Any}(string(k) => x for (k, x) in v) : v
truthy_flag(d, k) = (x = get(d, k, false); x !== nothing && x !== false && x != 0 && x != "")

function to_python(b::TableBlock, v)
    v = table_dict(v)
    v === nothing && return nothing
    if v isa AbstractDict && !isempty(v) && isempty(string(something(get(v, "table_header_choice", ""), "")))
        # (a table saved before Wagtail 6.0: its header choice from the old flags)
        row, col = truthy_flag(v, "first_row_is_table_header"), truthy_flag(v, "first_col_is_header")
        v["table_header_choice"] = row && col ? "both" : row ? "row" : col ? "column" : "neither"
    end
    table_clean_cell_metadata!(v)
end
normalize(b::TableBlock, v) = table_clean_cell_metadata!(table_dict(v))
get_prep_value(b::TableBlock, v) = table_clean_cell_metadata!(table_dict(v))
get_default(b::TableBlock) = normalize(b, block_option(b, :default))

"""
A table cleaned: its header choice sets the `first_row_is_table_header` and `first_col_is_header` flags; a table
without one is refused (unless a draft is being saved). An empty value is left as it is.
"""
function Juango.clean(b::TableBlock, v)
    v = normalize(b, v)
    (v === nothing || isempty(v)) && return v
    choice = string(something(get(v, "table_header_choice", ""), ""))
    if !isempty(choice)
        v["first_row_is_table_header"] = choice in ("row", "both")
        v["first_col_is_header"] = choice in ("column", "col", "both")
    elseif !is_deferred_validation()
        throw(ValidationError(gettext("This field is required."); code = "required"))
    end
    v
end
"`clean` as when a draft is saved (Wagtail's `clean_deferred`): what only a published version needs isn't checked."
clean_deferred(b::Block, v) = with_deferred_validation(() -> Juango.clean(b, v))

function get_searchable_content(b::TableBlock, v)
    out = String[]
    (v === nothing || !(v isa AbstractDict)) && return out
    for row in something(get(v, "data", nothing), Any[])
        for x in row
            (x === nothing || x == "" || x === false) || push!(out, string(x))
        end
    end
    out
end

"The variables a TableBlock's template gets (Wagtail's TableBlock.render): the header row, the other rows, the flags."
function table_block_context(b::TableBlock, value, context)
    data = something(get(value, "data", nothing), Any[])
    header = !isempty(data) && truthy_flag(value, "first_row_is_table_header") ? data[1] : nothing
    ctx = context === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => x for (k, x) in context)
    ctx["self"] = value
    ctx["value"] = value
    ctx["table_header"] = header
    ctx["first_col_is_header"] = truthy_flag(value, "first_col_is_header")
    ctx["html_renderer"] = is_html_renderer(b)
    ctx["table_caption"] = get(value, "table_caption", nothing)
    ctx["data"] = header === nothing ? data : data[2:end]
    cells = get(value, "cell", nothing)
    if cells isa AbstractVector && !isempty(cells)
        classnames = Dict{Tuple{Int,Int},Any}(); hidden = Dict{Tuple{Int,Int},Any}()
        for m in cells
            haskey(m, "className") && (classnames[(Int(m["row"]), Int(m["col"]))] = m["className"])
            haskey(m, "hidden") && (hidden[(Int(m["row"]), Int(m["col"]))] = m["hidden"])
        end
        ctx["classnames"] = classnames
        ctx["hidden"] = hidden
    end
    merges = get(value, "mergeCells", nothing)
    if merges isa AbstractVector && !isempty(merges)
        ctx["spans"] = Dict{Tuple{Int,Int},Any}((Int(m["row"]), Int(m["col"])) => Dict("rowspan" => m["rowspan"], "colspan" => m["colspan"])
                                                 for m in merges)
    end
    h = block_option(b, :get_context)
    h === nothing ? ctx : h(b, value, ctx)
end
function Juango.render(b::TableBlock, value; context = nothing)
    t = block_template(b, value, context)
    if t !== nothing && value !== nothing && !isempty(value)
        ctx = table_block_context(b, value, context)
        req = get(ctx, "request", nothing)
        return SafeString(string(render_to_string(t, ctx; request = req isa Request ? req : nothing)))
    end
    render_basic(b, value === nothing ? "" : value; context = context)
end

# {% load table_block_tags %}: Wagtail's cell_classname, cell_hidden and cell_span, read from the template's context.
table_cell_key(row_index, col_index, table_header) = (Int(row_index) + (table_header === nothing ? 0 : 1), Int(col_index))
function table_ctx_get(ctx, k)
    v = Juango.lookup(ctx, k)
    v === Juango.UNDEF ? nothing : v
end
function cell_classname_tag(ctx, row_index, col_index, table_header = nothing)
    classnames = table_ctx_get(ctx, "classnames")
    (classnames === nothing || isempty(classnames)) && return ""
    c = get(classnames, table_cell_key(row_index, col_index, table_header), nothing)
    c === nothing || c == "" ? "" : SafeString("class=\"" * Juango.escape_html(string(c)) * "\"")
end
function cell_hidden_tag(ctx, row_index, col_index, table_header = nothing)
    hidden = table_ctx_get(ctx, "hidden")
    (hidden === nothing || isempty(hidden)) && return false
    get(hidden, table_cell_key(row_index, col_index, table_header), false)
end
function cell_span_tag(ctx, row_index, col_index, table_header = nothing)
    spans = table_ctx_get(ctx, "spans")
    (spans === nothing || isempty(spans)) && return ""
    s = get(spans, table_cell_key(row_index, col_index, table_header), nothing)
    s === nothing ? "" : SafeString("rowspan=\"" * Juango.escape_html(string(s["rowspan"])) * "\" colspan=\"" *
                                    Juango.escape_html(string(s["colspan"])) * "\"")
end
"`{{ cell|cell_text }}`: a cell's text without the spaces around it (Wagtail's template's `cell.strip`; \"\" for other values)."
cell_text_filter(v, _ = nothing) = v isa SafeString ? SafeString(strip(v.s)) : v isa AbstractString ? String(strip(v)) : ""
function table_block_tag_library()
    lib = Juango.TagLibrary("table_block_tags")
    Juango.simple_tag!(cell_classname_tag, lib, "cell_classname"; takes_context = true)
    Juango.simple_tag!(cell_hidden_tag, lib, "cell_hidden"; takes_context = true)
    Juango.simple_tag!(cell_span_tag, lib, "cell_span"; takes_context = true)
    filter!(lib, "cell_text", cell_text_filter)
    lib
end

# --- TypedTableBlock ------------------------------------------------------------------------------------------------

"""
    TypedTableBlock([:text => CharBlock(), :country => ChoiceBlock(...)]; kw...)

A table whose columns are blocks of the named types (Wagtail's TypedTableBlock): the editor adds columns of any of
them, each with a heading, and rows. The value is a `TypedTable`; it's stored as `{"columns": [{"type", "heading"}],
"rows": [{"values": [...]}], "caption": ...}`. Rendered with `typed_table_block/typed_table_block.html`.
"""
struct TypedTableBlock <: Block
    child_blocks::Vector{Pair{String,Block}}
    meta::BlockMeta
end
TypedTableBlock(children = Pair[]; kw...) =
    TypedTableBlock(child_pairs(children), BlockMeta((; icon = "table", required = false, kw...)))
block_required(b::TypedTableBlock) = false

"""
    TypedTable

A TypedTableBlock's value: `columns` (each a Dict of its `"block"` and `"heading"`), `row_data` (each row a Dict with
its `"values"`, one per column) and `caption`. `typed_table_rows(t)` (`{{ value.rows }}` in a template) gives each row as
`BoundBlock`s, which `{% include_block %}` renders with their column's block.
"""
struct TypedTable
    columns::Vector{Dict{String,Any}}
    row_data::Vector{Dict{String,Any}}
    caption::String
end
TypedTable(; columns = Dict{String,Any}[], row_data = Dict{String,Any}[], caption = "") =
    TypedTable(Dict{String,Any}[Dict{String,Any}(string(k) => v for (k, v) in c) for c in columns],
               Dict{String,Any}[Dict{String,Any}(string(k) => v for (k, v) in r) for r in row_data], string(something(caption, "")))
"A TypedTable's rows, each a vector of `BoundBlock`s (its cells with their columns' blocks: Wagtail's `TypedTable.rows`)."
typed_table_rows(t::TypedTable) =
    Vector{BoundBlock}[BoundBlock[BoundBlock(c["block"], v) for (c, v) in zip(t.columns, r["values"])] for r in t.row_data]
Juango.tattr(t::TypedTable, ::Val{:rows}) = typed_table_rows(t)
Base.:(==)(a::TypedTable, b::TypedTable) =
    a.caption == b.caption && length(a.columns) == length(b.columns) &&
    all(block_name(x["block"]) == block_name(y["block"]) && x["heading"] == y["heading"] for (x, y) in zip(a.columns, b.columns)) &&
    [r["values"] for r in a.row_data] == [r["values"] for r in b.row_data]
Base.isempty(t::TypedTable) = isempty(t.columns) && isempty(t.row_data) && isempty(t.caption)
"A TypedTable as its template renders it (Wagtail's `TypedTable.render_as_block`)."
render_as_block(t::TypedTable; context = nothing) =
    SafeString(string(render_to_string("typed_table_block/typed_table_block.html", typed_table_context(t, context))))
function typed_table_context(t::TypedTable, context)
    ctx = context === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => x for (k, x) in context)
    ctx["self"] = t
    ctx["value"] = t
    ctx
end
Juango.__html__(t::TypedTable) = render_as_block(t).s

typed_child(b::TypedTableBlock, t) = (c = child_block(b, t); c === nothing ? throw(ValidationError("Unrecognised column type $(repr(string(t)))")) : c)
empty_typed_table() = TypedTable(Dict{String,Any}[], Dict{String,Any}[], "")

function to_python(b::TypedTableBlock, v)
    v isa TypedTable && return v
    (v === nothing || isempty(v)) && return empty_typed_table()
    columns = Dict{String,Any}[Dict{String,Any}("block" => typed_child(b, c["type"]), "heading" => something(get(c, "heading", ""), ""))
                               for c in something(get(v, "columns", nothing), Any[])]
    rows = collect(Any, something(get(v, "rows", nothing), Any[]))
    # (column by column, so a chooser column's objects come in one query)
    data = [bulk_to_python(c["block"], Any[get(r["values"], i, nothing) for r in rows]) for (i, c) in enumerate(columns)]
    TypedTable(columns, Dict{String,Any}[Dict{String,Any}("values" => Any[d[j] for d in data]) for j in eachindex(rows)],
               string(something(get(v, "caption", ""), "")))
end
bulk_to_python(b::TypedTableBlock, vs) = Any[to_python(b, v) for v in vs]
normalize(b::TypedTableBlock, v) = v === nothing ? empty_typed_table() : v isa TypedTable ? v : to_python(b, v)
get_default(b::TypedTableBlock) = normalize(b, block_option(b, :default))
function get_prep_value(b::TypedTableBlock, v)
    t = normalize(b, v)
    Dict{String,Any}("columns" => Any[Dict{String,Any}("type" => block_name(c["block"]), "heading" => c["heading"]) for c in t.columns],
                     "rows" => Any[Dict{String,Any}("values" => Any[get_prep_value(c["block"], x) for (c, x) in zip(t.columns, r["values"])])
                                   for r in t.row_data],
                     "caption" => t.caption)
end
function get_api_representation(b::TypedTableBlock, v; context = nothing)
    t = normalize(b, v)
    Dict{String,Any}("columns" => Any[Dict{String,Any}("type" => block_name(c["block"]), "heading" => c["heading"]) for c in t.columns],
                     "rows" => Any[Dict{String,Any}("values" => Any[get_api_representation(c["block"], x; context = context)
                                                                    for (c, x) in zip(t.columns, r["values"])]) for r in t.row_data],
                     "caption" => t.caption)
end

"""
    TypedTableBlockValidationError(; cell_errors, non_block_errors)

A TypedTable's errors (Wagtail's TypedTableBlockValidationError): `cell_errors` maps a row's position (from 1, as a
ListBlock's) to its cells' errors by column position; `non_block_errors` are the table's own messages.
"""
struct TypedTableBlockValidationError <: AbstractBlockValidationError
    cell_errors::Dict{Int,Dict{Int,Any}}
    non_block_errors::Vector{String}
end
TypedTableBlockValidationError(; cell_errors = Dict{Int,Dict{Int,Any}}(), non_block_errors = String[]) =
    TypedTableBlockValidationError(Dict{Int,Dict{Int,Any}}(Int(r) => Dict{Int,Any}(Int(c) => e for (c, e) in cs) for (r, cs) in something(cell_errors, Dict())),
                                   String[m isa ValidationError ? join(error_messages(m), " ") : string(m) for m in something(non_block_errors, String[])])
Base.showerror(io::IO, e::TypedTableBlockValidationError) =
    print(io, "TypedTableBlockValidationError: ", join(e.non_block_errors, "; "),
          isempty(e.cell_errors) ? "" : string(isempty(e.non_block_errors) ? "" : "; ", "errors in rows ", join(sort!(collect(keys(e.cell_errors))), ", ")))
error_messages(e::TypedTableBlockValidationError) = e.non_block_errors
function error_json(e::TypedTableBlockValidationError)
    d = Dict{String,Any}()
    isempty(e.non_block_errors) || (d["messages"] = copy(e.non_block_errors))
    isempty(e.cell_errors) ||
        (d["blockErrors"] = Dict{Any,Any}(r => Dict{Any,Any}(c => error_json(x) for (c, x) in cs) for (r, cs) in e.cell_errors))
    d
end

function Juango.clean(b::TypedTableBlock, v)
    t = normalize(b, v)
    errors = Dict{Int,Dict{Int,Any}}()
    rows = Dict{String,Any}[]
    for (ri, r) in enumerate(t.row_data)
        row_errors = Dict{Int,Any}()
        vals = Any[]
        for (ci, c) in enumerate(t.columns)
            try
                push!(vals, Juango.clean(c["block"], r["values"][ci]))
            catch e
                e isa Union{ValidationError,AbstractBlockValidationError} || rethrow()
                row_errors[ci] = e
            end
        end
        isempty(row_errors) ? push!(rows, Dict{String,Any}("values" => vals)) : (errors[ri] = row_errors)
    end
    isempty(errors) || throw(TypedTableBlockValidationError(; cell_errors = errors))
    TypedTable(t.columns, rows, t.caption)
end

render_basic(b::TypedTableBlock, v; context = nothing) =
    v === nothing || (v isa TypedTable && isempty(v.columns) && isempty(v.row_data)) ? "" : render_as_block(normalize(b, v); context = context)

"The words of a typed table for a search index: its caption, its headings, then each cell's (by its column's block)."
function get_searchable_content(b::TypedTableBlock, v)
    out = String[]
    v === nothing && return out
    t = normalize(b, v)
    isempty(t.caption) || push!(out, t.caption)
    for c in t.columns
        h = get(c, "heading", nothing)
        h === nothing || h == "" || push!(out, string(h))
    end
    for r in t.row_data, (c, x) in zip(t.columns, r["values"])
        append!(out, get_searchable_content(c["block"], x))
    end
    out
end

"The objects a typed table's cells refer to, with paths through its rows and columns (`rows.0.values.1`)."
function extract_references(b::TypedTableBlock, v)
    out = Any[]
    v === nothing && return out
    t = normalize(b, v)
    for (ri, r) in enumerate(t.row_data), (ci, (c, x)) in enumerate(zip(t.columns, r["values"]))
        for (M, id, mp, cp) in extract_references(c["block"], x)
            mpath = "rows.item.values.$(ci - 1)"; cpath = "rows.$(ri - 1).values.$(ci - 1)"
            push!(out, (M, id, isempty(mp) ? mpath : mpath * "." * mp, isempty(cp) ? cpath : cpath * "." * cp))
        end
    end
    out
end

"""
`f(child_block, value, path)` on each cell of a typed table in its stored shape (Wagtail's `map_child_values`), for the
API's writes: an unknown column type is refused.
"""
function map_child_values(b::TypedTableBlock, v, f)
    v === nothing && (v = Dict{String,Any}())
    v isa AbstractDict || throw(ValidationError("value must be an object"))
    columns = collect(Any, something(get(v, "columns", nothing), Any[]))
    blocks = Block[]
    for c in columns
        t = c isa AbstractDict ? get(c, "type", nothing) : nothing
        cb = t isa AbstractString ? child_block(b, t) : nothing
        cb === nothing && throw(ValidationError("Unrecognised column type $(repr(t === nothing ? nothing : string(t)))"))
        push!(blocks, cb)
    end
    rows = Any[]
    for (ri, r) in enumerate(something(get(v, "rows", nothing), Any[]))
        vals = something(get(r, "values", nothing), Any[])
        push!(rows, Dict{String,Any}("values" => Any[f(cb, ci <= length(vals) ? vals[ci] : nothing, "cell-$(ri - 1)-$(ci - 1)")
                                                     for (ci, cb) in enumerate(blocks)]))
    end
    Dict{String,Any}("columns" => Any[Dict{String,Any}("type" => c["type"], "heading" => something(get(c, "heading", nothing), ""))
                                      for c in columns],
                     "rows" => rows, "caption" => something(get(v, "caption", nothing), ""))
end

# --- the editor: TableBlock's and TypedTableBlock's forms -------------------------------------------------------------

value_from_datadict(b::TableBlock, data, files, prefix) = (s = data_str(data, prefix); isempty(strip(s)) ? nothing : Juango.JSON.parse(s))
"A TableBlock's value as its form holds it: JSON (Wagtail's `value_for_form`)."
value_for_form(b::TableBlock, v) = Juango.JSON.json(v)
"A TableBlock's value from its form's JSON (Wagtail's `value_from_form`)."
value_from_form(b::TableBlock, s) = Juango.JSON.parse(s)

const TABLE_HEADER_CHOICES = [("", "Select a header option"), ("row", "Display the first row as a header"),
                              ("column", "Display the first column as a header"),
                              ("both", "Display the first row AND first column as headers"), ("neither", "No headers")]

"The rows of a table's grid in the editor: the value's, else `startRows` by `startCols` empty cells."
function table_grid(b::TableBlock, v)
    data = v isa AbstractDict ? get(v, "data", nothing) : nothing
    if data isa AbstractVector && !isempty(data)
        n = maximum(length, data; init = 0)
        return [Any[get(r, i, nothing) for i in 1:n] for r in data]
    end
    [Any[nothing for _ in 1:Int(get(b.table_options, "startCols", 3))] for _ in 1:Int(get(b.table_options, "startRows", 3))]
end

"""
A TableBlock's form: its value as JSON in a hidden input (named by the prefix, as Wagtail's TableInput), the caption,
the header choice and a grid of cells. The editor's script writes the grid back into the JSON, adds and removes rows
and columns.
"""
function Juango.render_form(b::TableBlock, value, prefix; errors = nothing)
    v = value === nothing ? nothing : normalize(b, value)
    io = IOBuffer()
    print(io, "<div class=\"block-field block-table", errors === nothing ? "" : " error", "\">")
    print(io, "<div class=\"table-block-editor\" data-table-block data-table-options=\"", hesc(Juango.JSON.json(b.table_options)), "\">")
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "\" id=\"", hesc(prefix), "\" value=\"",
          hesc(v === nothing ? "" : value_for_form(b, v)), "\" data-table-value>")
    caption = v isa AbstractDict ? something(get(v, "table_caption", nothing), "") : ""
    print(io, "<div class=\"table-block-caption\"><label for=\"", hesc(prefix), "-caption\">", hesc(gettext("Table caption")), "</label>",
          "<input type=\"text\" id=\"", hesc(prefix), "-caption\" value=\"", hesc(caption), "\" data-table-caption>",
          "<p class=\"help\">", hesc(gettext("A heading that identifies the overall topic of the table, and is useful for screen reader users.")), "</p></div>")
    choice = v isa AbstractDict ? string(something(get(v, "table_header_choice", ""), "")) : ""
    choice == "col" && (choice = "column")
    print(io, "<div class=\"table-block-headers\"><label for=\"", hesc(prefix), "-header-choice\">", hesc(gettext("Which cells should be displayed as headers?")),
          "</label><select id=\"", hesc(prefix), "-header-choice\" data-table-header-choice>")
    for (k, l) in TABLE_HEADER_CHOICES
        print(io, "<option value=\"", k, "\"", k == choice ? " selected" : "", ">", hesc(gettext(l)), "</option>")
    end
    print(io, "</select></div>")
    print(io, "<table class=\"table-block-grid\"><tbody>")
    for row in table_grid(b, v)
        print(io, "<tr>")
        for x in row
            print(io, "<td><textarea rows=\"1\" data-table-cell>", hesc(x === nothing ? "" : string(x)), "</textarea></td>")
        end
        print(io, "<td class=\"table-block-row-controls\"><button type=\"button\" class=\"button button-small button-secondary\" data-table-delete-row title=\"",
              hesc(gettext("Delete row")), "\">✕</button></td></tr>")
    end
    print(io, "</tbody></table>")
    print(io, "<div class=\"table-block-controls\"><button type=\"button\" class=\"button button-small\" data-table-add-row>+ ", hesc(gettext("Add row")),
          "</button> <button type=\"button\" class=\"button button-small\" data-table-add-column>+ ", hesc(gettext("Add column")),
          "</button> <button type=\"button\" class=\"button button-small button-secondary\" data-table-delete-column>− ", hesc(gettext("Delete last column")),
          "</button></div>")
    print(io, "</div>", help_html(b), errors_html(errors), "</div>")
    String(take!(io))
end

"""
A TypedTable from its form (Wagtail's `value_from_datadict`): `prefix-caption`, `prefix-column-count` columns (each
`-type`, `-order`, `-heading`, `-deleted`), `prefix-row-count` rows (each `-order`, `-deleted`) and a form for each cell,
`prefix-cell-<row>-<column>`; deleted ones are left out, the rest put in their order.
"""
function value_from_datadict(b::TypedTableBlock, data, files, prefix)
    caption = data_str(data, "$prefix-caption")
    columns = Dict{String,Any}[]
    for i in 0:(data_count(data, "$prefix-column") - 1)
        is_deleted(data, "$prefix-column-$i-deleted") && continue
        t = data_str(data, "$prefix-column-$i-type")
        push!(columns, Dict{String,Any}("id" => i, "block" => typed_child(b, t), "order" => data_order(data, "$prefix-column-$i-order", i),
                                        "heading" => data_str(data, "$prefix-column-$i-heading")))
    end
    sort!(columns; by = c -> c["order"])
    rows = Tuple{Int,Vector{Any}}[]
    for r in 0:(data_count(data, "$prefix-row") - 1)
        is_deleted(data, "$prefix-row-$r-deleted") && continue
        push!(rows, (data_order(data, "$prefix-row-$r-order", r),
                     Any[value_from_datadict(c["block"], data, files, "$prefix-cell-$r-$(c["id"])") for c in columns]))
    end
    sort!(rows; by = first)
    TypedTable(Dict{String,Any}[Dict{String,Any}("block" => c["block"], "heading" => c["heading"]) for c in columns],
               Dict{String,Any}[Dict{String,Any}("values" => vals) for (_, vals) in rows], caption)
end
value_omitted_from_data(b::TypedTableBlock, data, files, prefix) = !data_has(data, "$prefix-column-count")
child_error(e::TypedTableBlockValidationError, k) = get(e.cell_errors, k, nothing)
messages_of(e::TypedTableBlockValidationError) = e.non_block_errors

"The hidden inputs and heading of a typed table's column `i` (from 0) of type `type`."
typed_column_html(prefix, i, type, label, heading) =
    "<th data-typed-table-column=\"$i\" data-type=\"$(hesc(type))\">" *
    "<input type=\"hidden\" name=\"$(hesc(prefix))-column-$i-type\" value=\"$(hesc(type))\">" *
    "<input type=\"hidden\" name=\"$(hesc(prefix))-column-$i-order\" value=\"$i\" data-order>" *
    "<input type=\"hidden\" name=\"$(hesc(prefix))-column-$i-deleted\" value=\"\" data-deleted>" *
    "<span class=\"typed-table-column-type\">$(hesc(label))</span>" *
    "<input type=\"text\" name=\"$(hesc(prefix))-column-$i-heading\" value=\"$(hesc(heading))\" placeholder=\"$(hesc(gettext("Column heading")))\" aria-label=\"$(hesc(gettext("Column heading")))\">" *
    "<button type=\"button\" class=\"button button-small button-secondary\" data-typed-table-delete-column title=\"$(hesc(gettext("Delete column")))\">✕</button></th>"
typed_row_controls_html(prefix, r) =
    "<td class=\"typed-table-row-controls\"><input type=\"hidden\" name=\"$(hesc(prefix))-row-$r-order\" value=\"$r\" data-order>" *
    "<input type=\"hidden\" name=\"$(hesc(prefix))-row-$r-deleted\" value=\"\" data-deleted>" *
    "<button type=\"button\" class=\"button button-small button-secondary\" data-typed-table-delete-row title=\"$(hesc(gettext("Delete row")))\">✕</button></td>"

"""
A TypedTableBlock's form: the caption, a column (heading, type) per column and a form per cell, with a template per
column type for the cells the editor's script adds (`__CELL__` stands for the new cell's prefix).
"""
function Juango.render_form(b::TypedTableBlock, value, prefix; errors = nothing)
    t = normalize(b, value)
    io = IOBuffer()
    print(io, "<div class=\"block-typed-table\" data-typed-table data-prefix=\"", hesc(prefix), "\">", errors_html(errors))
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "-column-count\" value=\"", length(t.columns), "\" data-column-count>")
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "-row-count\" value=\"", length(t.row_data), "\" data-row-count>")
    print(io, "<div class=\"typed-table-caption\"><label for=\"", hesc(prefix), "-caption\">", hesc(gettext("Caption")), "</label>",
          "<input type=\"text\" name=\"", hesc(prefix), "-caption\" id=\"", hesc(prefix), "-caption\" value=\"", hesc(t.caption), "\">",
          "<p class=\"help\">", hesc(gettext("A heading that identifies the overall topic of the table, and is useful for screen reader users.")), "</p></div>")
    print(io, "<table class=\"typed-table-grid\"><thead><tr>")
    for (i, c) in enumerate(t.columns)
        print(io, typed_column_html(prefix, i - 1, block_name(c["block"]), block_label(c["block"]), c["heading"]))
    end
    print(io, "<th></th></tr></thead><tbody>")
    for (ri, r) in enumerate(t.row_data)
        rerr = child_error(errors, ri)
        print(io, "<tr data-typed-table-row=\"", ri - 1, "\">")
        for (ci, c) in enumerate(t.columns)
            print(io, "<td data-column=\"", ci - 1, "\">", block_form_html(c["block"], r["values"][ci], "$prefix-cell-$(ri - 1)-$(ci - 1)", nothing;
                                                                       errors = rerr === nothing ? nothing : get(rerr, ci, nothing)), "</td>")
        end
        print(io, typed_row_controls_html(prefix, ri - 1), "</tr>")
    end
    print(io, "</tbody></table>")
    for (k, c) in b.child_blocks
        print(io, "<template data-typed-table-cell=\"", hesc(k), "\">", Juango.render_form(c, get_default(c), "__CELL__"), "</template>")
        print(io, "<template data-typed-table-column-template=\"", hesc(k), "\">", typed_column_html("__TABLE__", "__COLUMN__", k, block_label(c), ""), "</template>")
    end
    print(io, "<template data-typed-table-row-controls>", typed_row_controls_html("__TABLE__", "__ROW__"), "</template>")
    print(io, "<div class=\"typed-table-controls\"><button type=\"button\" class=\"button button-small\" data-typed-table-add-row>+ ", hesc(gettext("Add row")),
          "</button> <select data-typed-table-column-type aria-label=\"", hesc(gettext("Column type")), "\">")
    for (k, c) in b.child_blocks
        print(io, "<option value=\"", hesc(k), "\">", hesc(block_label(c)), "</option>")
    end
    print(io, "</select> <button type=\"button\" class=\"button button-small\" data-typed-table-add-column>+ ", hesc(gettext("Add column")), "</button></div>")
    print(io, help_html(b), "</div>")
    String(take!(io))
end
