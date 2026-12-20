# Blocks (Wagtail's wagtail.blocks): the pieces a StreamField body is made of. A block is a definition (how to check,
# store and show a value); the values are plain Julia values, or a StructValue / ListValue / StreamValue for the
# blocks made of other blocks. The functions on blocks are Wagtail's methods: to_python, get_prep_value, normalize,
# get_default, clean, render, render_basic, get_context, block_template, get_searchable_content, bulk_to_python,
# get_api_representation. A block type of your own is a struct `<: Block` with a `meta::BlockMeta` field and methods
# of those functions (each has a fallback for any block).

"""
    Block

A block definition. The built-in ones: `CharBlock`, `TextBlock`, `BlockQuoteBlock`, `EmailBlock`, `IntegerBlock`,
`FloatBlock`, `DecimalBlock`, `RegexBlock`, `URLBlock`, `BooleanBlock`, `DateBlock`, `TimeBlock`, `DateTimeBlock`,
`ChoiceBlock`, `MultipleChoiceBlock`, `RichTextBlock`, `RawHTMLBlock`, `PageChooserBlock`, `StaticBlock`,
`StructBlock`, `ListBlock` and `StreamBlock`. Each takes Wagtail's options as keywords: `label`, `icon`,
`template`, `group`, `default`, `help_text`, `required`, `form_classname`, `search_index`, `description`, and
`get_context = (block, value, ctx) -> Dict` or `get_template = (block, value, ctx) -> name` to change those.
"""
abstract type Block end

"A block's name (set by the block holding it), its label and its options."
mutable struct BlockMeta
    name::String
    label::Union{Nothing,String}
    opts::Dict{Symbol,Any}
end
function BlockMeta(kw)
    opts = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(kw))
    l = pop!(opts, :label, nothing)
    haskey(opts, :classname) && (opts[:form_classname] = pop!(opts, :classname))
    BlockMeta("", l === nothing ? nothing : string(l), opts)
end

block_meta(b::Block) = b.meta
"A block's name in the block that holds it (\"\" for one on its own): a StreamBlock child's is its type."
block_name(b::Block) = block_meta(b).name
"A block's label: the one given, else its name made readable (`\"first_name\"` -> `\"First name\"`), as Wagtail's."
function block_label(b::Block)
    m = block_meta(b)
    m.label !== nothing && return m.label
    isempty(m.name) ? "" : uppercasefirst(replace(m.name, "_" => " "))
end
"A block's option `k` (`template`, `icon`, `group`, `min_num`...), or `default`."
block_option(b::Block, k::Symbol, default = nothing) = get(block_meta(b).opts, k, default)
set_block_name!(b::Block, name) = (block_meta(b).name = string(name); b)

"A child block for a parent: a copy (so one definition can be used in several places), named."
named_copy(b::Block, name) = set_block_name!(deepcopy(b), name)
child_pairs(children) = Pair{String,Block}[string(k) => named_copy(v, k) for (k, v) in children]

# --- errors ---------------------------------------------------------------------------------------------------------

"The errors of a block holding others: a `BlockValidationError`, or a `TypedTableBlockValidationError` (table_block/)."
abstract type AbstractBlockValidationError <: Exception end
"""
    BlockValidationError(; block_errors, non_block_errors)

The errors of a StructBlock, ListBlock or StreamBlock (Wagtail's StructBlockValidationError and the others):
`block_errors` maps a child's name (a struct's) or position (a list's or stream's, from 1) to its error, a
`ValidationError` or a `BlockValidationError`; `non_block_errors` are the block's own messages.
"""
struct BlockValidationError <: AbstractBlockValidationError
    block_errors::Dict{Any,Any}
    non_block_errors::Vector{String}
end
BlockValidationError(; block_errors = Dict{Any,Any}(), non_block_errors = String[]) =
    BlockValidationError(Dict{Any,Any}(block_errors), String[string(m) for m in non_block_errors])
Base.showerror(io::IO, e::BlockValidationError) =
    print(io, "BlockValidationError: ", join(e.non_block_errors, "; "),
          isempty(e.block_errors) ? "" : string(isempty(e.non_block_errors) ? "" : "; ", "errors in ",
                                               join(sort!([string(k) for k in keys(e.block_errors)]), ", ")))

"An error's messages: a ValidationError's, or a BlockValidationError's own."
error_messages(e::ValidationError) = String[m for (_, ms) in e.errors for m in ms]
error_messages(e::BlockValidationError) = e.non_block_errors

"""
    error_json(e) -> Dict

An error as the editor takes it (Wagtail's `get_error_json_data`): `"messages"` (the block's own) and `"blockErrors"`
(a child's name or position => its error), each only when there are some.
"""
error_json(e::ValidationError) = Dict{String,Any}("messages" => error_messages(e))
function error_json(e::BlockValidationError)
    d = Dict{String,Any}()
    isempty(e.non_block_errors) || (d["messages"] = copy(e.non_block_errors))
    isempty(e.block_errors) || (d["blockErrors"] = Dict{Any,Any}(k => error_json(v) for (k, v) in e.block_errors))
    d
end

# --- the functions every block has --------------------------------------------------------------------------------

"A value as stored (JSON: strings, numbers, lists, dicts) made the block's value (an object for a chooser...)."
to_python(b::Block, v) = v
"`to_python` on many values at once: a chooser fetches all its objects in one query."
bulk_to_python(b::Block, vs) = Any[to_python(b, v) for v in vs]
"The block's value as stored (JSON), the reverse of `to_python`."
get_prep_value(b::Block, v) = v
"Any value the block takes (a Dict for a StructBlock, a string for a RichTextBlock...) as its own kind of value."
normalize(b::Block, v) = v
"The block's default value (its `default` option, normalized)."
get_default(b::Block) = normalize(b, block_option(b, :default))
"""
    clean(block, value) -> value

The value checked and cleaned: a `ValidationError` (a `BlockValidationError` for a block of blocks) when it isn't
valid.
"""
Juango.clean(b::Block, v) = v
"The words of a value for a search index."
get_searchable_content(b::Block, v) = String[]
"The value for an API (JSON), by default what's stored."
get_api_representation(b::Block, v; context = nothing) = get_prep_value(b, v)
"Whether a value is required (a StreamBlock's `required`, a field block's)."
block_required(b::Block) = block_option(b, :required, true) === true

"""
    get_context(block, value, parent_context = nothing) -> Dict

The variables a block's template gets: the parent's, then `self` and `value` (the value). A `get_context` option
(`(block, value, context) -> Dict`) changes them.
"""
function get_context(b::Block, value, parent_context = nothing)
    ctx = parent_context === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in parent_context)
    ctx["self"] = value
    ctx["value"] = value
    h = block_option(b, :get_context)
    h === nothing ? ctx : h(b, value, ctx)
end

"The template a block's value is rendered with (its `template` option), or nothing for `render_basic`."
function block_template(b::Block, value, context = nothing)
    h = block_option(b, :get_template)
    h === nothing ? block_option(b, :template) : h(b, value, context)
end

"""
    render(block, value; context = nothing)

A value as HTML: through the block's template (with `get_context`'s variables), else `render_basic`. What a
template gives is safe (a `SafeString`); `render_basic` of a field block gives the text, which a page's
template escapes.
"""
function Juango.render(b::Block, value; context = nothing)
    t = block_template(b, value, context)
    t === nothing && return render_basic(b, value; context = context)
    ctx = get_context(b, value, context)
    req = get(ctx, "request", nothing)
    SafeString(string(render_to_string(t, ctx; request = req isa Request ? req : nothing)))
end
"A value as HTML without a template: the text of a field block's."
render_basic(b::Block, value; context = nothing) = value === nothing ? "" : string(value)

"HTML for a rendering: as it is when safe, escaped when it's text."
as_html(x) = x isa SafeString ? x.s : Juango.escape_html(string(x))
rendered_html(b::Block, v, context) = as_html(Juango.render(b, v; context = context))

# --- field blocks ---------------------------------------------------------------------------------------------------

"""
A block holding one value that a form field checks (Wagtail's FieldBlock): `kind` is which (`:char`, `:text`,
`:blockquote`, `:email`, `:integer`, `:float`, `:decimal`, `:regex`, `:url`, `:boolean`, `:date`, `:time`,
`:datetime`, `:choice`, `:multiplechoice`, `:richtext`, `:rawhtml`), `field` the form field.
"""
struct FieldBlock <: Block
    kind::Symbol
    field::Juango.Field
    meta::BlockMeta
end

const FIELD_BLOCK_KEYS = (:label, :icon, :template, :group, :default, :help_text, :required, :form_classname, :classname,
                          :search_index, :description, :get_context, :get_template, :preview_value, :preview_template,
                          :form_attrs)
function field_block(kind::Symbol, field::Juango.Field, kw)
    m = BlockMeta(kw)
    m.opts[:required] = get(m.opts, :required, true)
    FieldBlock(kind, field, m)
end
form_kw(required, help_text, validators) = (; blank = !required, help_text = something(help_text, ""), validators = collect(Any, validators))

CharBlock(; required = true, help_text = nothing, max_length = nothing, min_length = nothing, validators = (), kw...) =
    field_block(:char, Juango.Field(:char; max_length = max_length, min_length = min_length, form_kw(required, help_text, validators)...),
                (; required, help_text, kw...))
TextBlock(; required = true, help_text = nothing, rows = 1, max_length = nothing, min_length = nothing, validators = (), kw...) =
    field_block(:text, Juango.Field(:text; max_length = max_length, min_length = min_length, form_kw(required, help_text, validators)...),
                (; required, help_text, rows, kw...))
BlockQuoteBlock(; kw...) = (b = TextBlock(; kw...); FieldBlock(:blockquote, b.field, b.meta))
EmailBlock(; required = true, help_text = nothing, validators = (), kw...) =
    field_block(:email, Juango.Field(:email; max_length = nothing, form_kw(required, help_text, validators)...), (; required, help_text, kw...))
URLBlock(; required = true, help_text = nothing, max_length = nothing, min_length = nothing, validators = (), kw...) =
    field_block(:url, Juango.Field(:url; max_length = max_length, min_length = min_length, form_kw(required, help_text, validators)...),
                (; required, help_text, kw...))
IntegerBlock(; required = true, help_text = nothing, min_value = nothing, max_value = nothing, validators = (), kw...) =
    field_block(:integer, Juango.Field(:int; min_value = min_value, max_value = max_value, form_kw(required, help_text, validators)...),
                (; required, help_text, kw...))
FloatBlock(; required = true, help_text = nothing, min_value = nothing, max_value = nothing, validators = (), kw...) =
    field_block(:float, Juango.Field(:float; min_value = min_value, max_value = max_value, form_kw(required, help_text, validators)...),
                (; required, help_text, kw...))
function DecimalBlock(; required = true, help_text = nothing, max_value = nothing, min_value = nothing, max_digits = nothing,
                      decimal_places = nothing, validators = (), kw...)
    f = Juango.DecimalField(; max_digits = max_digits, decimal_places = decimal_places, min_value = min_value, max_value = max_value,
                            form_kw(required, help_text, validators)...)
    field_block(:decimal, f, (; required, help_text, kw...))
end
function RegexBlock(regex; required = true, help_text = nothing, max_length = nothing, min_length = nothing, error_messages = nothing,
                    validators = (), kw...)
    rx = regex isa Regex ? regex : Regex(string(regex))
    f = Juango.Field(:char; max_length = max_length, min_length = min_length, form_kw(required, help_text, validators)...)
    pushfirst!(f.validators, Juango.RegexValidator(rx; message = error_messages === nothing ? nothing : get(error_messages, "invalid", nothing)))
    if error_messages !== nothing
        f.error_messages = Dict{String,String}(string(k) => string(v) for (k, v) in error_messages)
    end
    field_block(:regex, f, (; required, help_text, kw...))
end
"`BooleanBlock(required = false)` for a box that may be left unticked (as Wagtail's, a required one must be ticked)."
BooleanBlock(; required = true, help_text = nothing, kw...) =
    field_block(:boolean, Juango.Field(:bool; default = false, form_kw(required, help_text, ())...), (; required, help_text, kw...))
DateBlock(; required = true, help_text = nothing, format = nothing, validators = (), kw...) =
    field_block(:date, Juango.Field(:date; form_kw(required, help_text, validators)...), (; required, help_text, format, kw...))
TimeBlock(; required = true, help_text = nothing, format = nothing, validators = (), kw...) =
    field_block(:time, Juango.Field(:time; form_kw(required, help_text, validators)...), (; required, help_text, format, kw...))
DateTimeBlock(; required = true, help_text = nothing, format = nothing, validators = (), kw...) =
    field_block(:datetime, Juango.Field(:datetime; form_kw(required, help_text, validators)...), (; required, help_text, format, kw...))

choice_pairs(choices) = choices isa Function ? choices :
    Any[c isa Pair ? c : c isa Tuple && length(c) == 2 ? (c[2] isa AbstractVector ? (string(c[1]) => choice_pairs(c[2])) : (c[1] => c[2])) : c
        for c in choices]
"""
    ChoiceBlock(choices; required = true, kw...)

A choice from `choices` (`"value" => "label"` pairs or tuples, groups as `"Group" => [pairs...]`, or a function giving
them); the value is the chosen value.
"""
function ChoiceBlock(choices = Any[]; required = true, help_text = nothing, validators = (), widget = nothing, kw...)
    # (an empty first choice unless it's required with a default, as Wagtail's ChoiceBlock._get_callable_choices)
    f = Juango.ChoiceField(choice_pairs(choices); include_blank = !(required && get(kw, :default, nothing) !== nothing),
                           form_kw(required, help_text, validators)...)
    widget === nothing || (f.widget = widget)
    field_block(:choice, f, (; required, help_text, choices, kw...))
end
"A choice of any number of `choices`: the value is a vector of the chosen values."
function MultipleChoiceBlock(choices = Any[]; required = true, help_text = nothing, validators = (), widget = nothing, kw...)
    f = Juango.MultipleChoiceField(choice_pairs(choices); form_kw(required, help_text, validators)...)
    widget === nothing || (f.widget = widget)
    field_block(:multiplechoice, f, (; required, help_text, choices, kw...))
end
"""
    RichTextBlock(; features = nothing, max_length = nothing, kw...)

Rich text: the value is a `RichText`. `max_length` counts the text, not the tags (Wagtail's
RichTextMaxLengthValidator).
"""
function RichTextBlock(; required = true, help_text = nothing, features = nothing, max_length = nothing, validators = (), kw...)
    vs = collect(Any, validators)
    max_length === nothing || push!(vs, RichTextMaxLength(max_length))
    field_block(:richtext, Juango.Field(:text; form_kw(required, help_text, vs)...), (; required, help_text, features, kw...))
end
"Raw HTML, shown as it is (an editor can put anything on the page with it)."
RawHTMLBlock(; required = true, help_text = nothing, max_length = nothing, min_length = nothing, validators = (), kw...) =
    field_block(:rawhtml, Juango.Field(:text; max_length = max_length, min_length = min_length, form_kw(required, help_text, validators)...),
                (; required, help_text, kw...))

"A rich text's length limit on its text (tags and entities aren't counted)."
struct RichTextMaxLength
    limit::Int
end
function (v::RichTextMaxLength)(x)
    n = length(Juango.html_unescape(String(Juango.strip_tags(string(x)))))
    n > v.limit && throw(ValidationError(Juango.ngettext("Ensure this value has at most %(limit_value)d character (it has %(show_value)d).",
                                                         "Ensure this value has at most %(limit_value)d characters (it has %(show_value)d).", v.limit);
                                         code = "max_length", params = Dict("limit_value" => v.limit, "show_value" => n)))
    nothing
end

# A value as the form field takes it, and the form field's cleaned value as the block's
form_input(b::FieldBlock, v) = b.kind === :richtext ? (v isa RichText ? v.source : something(v, "")) :
                               b.kind === :rawhtml ? (v === nothing ? "" : v isa SafeString ? v.s : string(v)) : v
function form_output(b::FieldBlock, v)
    k = b.kind
    k === :richtext && return RichText(something(v, ""))
    k === :rawhtml && return SafeString(something(v, ""))
    k === :choice && return v === nothing ? "" : v
    k === :boolean && return v === true
    v
end

"""
Whether a draft is being saved (Wagtail's deferred validation, `with_deferred_validation(f)`): required blocks may be
left empty then, and a stream's or list's minimum counts aren't checked; a block with `required_on_save = true` still is.
"""
const DEFERRED_VALIDATION = Base.ScopedValues.ScopedValue(false)
is_deferred_validation() = DEFERRED_VALIDATION[]
with_deferred_validation(f, on::Bool = true) = Base.ScopedValues.with(f, DEFERRED_VALIDATION => on)

function Juango.clean(b::FieldBlock, v)
    k = b.kind
    if is_deferred_validation() && !b.field.blank && block_option(b, :required_on_save, false) !== true
        x = form_input(b, v)
        (x === nothing || x == "" || x === false || (x isa AbstractVector && isempty(x))) && return form_output(b, k === :boolean ? false : x)
    end
    (k === :char || k === :text || k === :blockquote || k === :email || k === :url || k === :regex) && v === nothing && (v = "")
    form_output(b, Juango.clean(b.field, form_input(b, v)))
end
block_required(b::FieldBlock) = !b.field.blank

function to_python(b::FieldBlock, v)
    k = b.kind
    k === :richtext && return RichText(v)
    k === :rawhtml && return SafeString(v === nothing ? "" : string(v))
    v === nothing && return nothing
    k === :decimal && return v isa Juango.Decimal ? v : v == "" ? nothing : Juango.to_decimal(v isa AbstractString ? v : string(v))
    k === :date && return v isa Date ? v : v isa AbstractString ? (isempty(v) ? nothing : Juango.parse_date(v)) : v
    k === :time && return v isa Dates.Time ? v : v isa AbstractString ? (isempty(v) ? nothing : Juango.to_time(v)) : v
    k === :datetime && return v isa DateTime ? v : v isa AbstractString ? (isempty(v) ? nothing : Juango.parse_datetime(v)) : v
    k === :boolean && return v === true || v == 1
    v
end
function get_prep_value(b::FieldBlock, v)
    k = b.kind
    k === :richtext && return v isa RichText ? v.source : something(v, "")
    k === :rawhtml && return v isa SafeString ? v.s : v === nothing ? "" : string(v)
    v === nothing && return nothing
    k === :decimal && return string(v)
    k === :date && v isa Date && return Dates.format(v, dateformat"yyyy-mm-dd")
    k === :time && v isa Dates.Time && return Juango.time_string(v)
    k === :datetime && v isa DateTime && return Dates.format(v, dateformat"yyyy-mm-ddTHH:MM:SS")
    v
end
normalize(b::FieldBlock, v) = b.kind === :richtext ? RichText(v) : b.kind === :rawhtml ? SafeString(v === nothing ? "" : v isa SafeString ? v.s : string(v)) : v
get_default(b::FieldBlock) = b.kind === :rawhtml ? normalize(b, something(block_option(b, :default), "")) : normalize(b, block_option(b, :default))

function render_basic(b::FieldBlock, v; context = nothing)
    k = b.kind
    k === :blockquote && return v === nothing || v == "" ? "" : SafeString("<blockquote>" * Juango.escape_html(string(v)) * "</blockquote>")
    k === :richtext && return SafeString(Juango.__html__(RichText(v)))
    k === :rawhtml && return SafeString(v isa SafeString ? v.s : string(something(v, "")))
    v === nothing ? "" : string(v)
end

function choice_entries(b::FieldBlock)
    c = block_option(b, :choices, Any[])
    c = c isa Function ? c() : c
    out = Tuple{Any,String,Union{Nothing,String}}[]          # (value, label, group)
    for x in choice_pairs(c)
        (k, l) = x isa Pair ? (x.first, x.second) : (x, x)
        if l isa AbstractVector
            for y in choice_pairs(l)
                (k2, l2) = y isa Pair ? (y.first, y.second) : (y, y)
                push!(out, (k2, string(l2), string(k)))
            end
        else
            push!(out, (k, string(l), nothing))
        end
    end
    out
end
function get_searchable_content(b::FieldBlock, v)
    block_option(b, :search_index, true) || return String[]
    k = b.kind
    (k === :char || k === :text || k === :blockquote) && return String[string(something(v, ""))]
    k === :richtext && return String[text_for_indexing(get_prep_value(b, v))]
    if k === :choice || k === :multiplechoice
        vals = k === :choice ? Any[v] : collect(Any, something(v, Any[]))
        out = String[]
        for x in vals, (cv, l, g) in choice_entries(b)
            string(cv) == string(x) || continue
            g === nothing || push!(out, g)
            push!(out, l)
            break
        end
        return out
    end
    String[]
end

# --- a page chooser -----------------------------------------------------------------------------------------------

"""
    PageChooserBlock(; page_type = nothing, can_choose_root = false, kw...)

A page: stored as its id, the value is the page, or nothing when it's gone. `page_type` limits the choice to page
types (types, `"app.Name"` or a vector of them); with one type the value is of that type, else a `Page` (as
Wagtail's: `specific(value)` for its own type).
"""
struct PageChooserBlock <: Block
    page_type::Vector{Any}
    can_choose_root::Bool
    meta::BlockMeta
end
function PageChooserBlock(; page_type = nothing, can_choose_root = false, required = true, kw...)
    pts = page_type === nothing ? Any[] : page_type isa AbstractVector ? collect(Any, page_type) : Any[page_type]
    PageChooserBlock(pts, can_choose_root, BlockMeta((; required, kw...)))
end
"The page types a PageChooserBlock may choose (resolved: `[Page]` when it doesn't say)."
target_models(b::PageChooserBlock) = isempty(b.page_type) ? Any[Page] : resolve_page_models(PageChooserBlock, b.page_type)
"The model a PageChooserBlock's values are: its one page type, else Page."
chooser_model(b::PageChooserBlock) = (ts = target_models(b); length(ts) == 1 ? ts[1] : Page)
function to_python(b::PageChooserBlock, v)
    v === nothing && return nothing
    v isa Model && return v
    id = v isa Integer ? v : tryparse(Int, string(v))
    id === nothing ? nothing : first(filter(objects(chooser_model(b)); id = id))
end
function bulk_to_python(b::PageChooserBlock, vs)
    ids = [v isa Model ? v.id : v === nothing ? nothing : v isa Integer ? Int(v) : tryparse(Int, string(v)) for v in vs]
    wanted = unique!(Int[i for i in ids if i !== nothing])
    found = Dict{Int,Any}()
    isempty(wanted) || for p in filter(objects(chooser_model(b)); id__in = wanted)
        found[p.id] = p
    end
    seen = Set{Int}()
    out = Any[]
    for i in ids
        p = i === nothing ? nothing : get(found, i, nothing)
        p !== nothing && i in seen && (p = copy(p))          # (an id twice: a distinct instance each time, as Wagtail's)
        i === nothing || push!(seen, i)
        push!(out, p)
    end
    out
end
get_prep_value(b::PageChooserBlock, v) = v === nothing ? nothing : v isa Model ? v.id : v
normalize(b::PageChooserBlock, v) = v isa Model || v === nothing ? v : to_python(b, v)
function Juango.clean(b::PageChooserBlock, v)
    p = normalize(b, v)
    if p === nothing
        block_required(b) && !is_deferred_validation() && throw(ValidationError(gettext("This field is required."); code = "required"))
        return nothing
    end
    any(T -> is_subpage_model(specific_class(p), T), target_models(b)) ||
        throw(ValidationError(gettext("Select a valid choice. That choice is not one of the available choices."); code = "invalid_choice"))
    p
end
render_basic(b::PageChooserBlock, v; context = nothing) =
    v === nothing ? "" : SafeString("<a href=\"" * Juango.escape_html(something(page_url(v), "")) * "\">" * Juango.escape_html(v.title) * "</a>")

# --- a static block -----------------------------------------------------------------------------------------------

"A block with no value, only a template (Wagtail's StaticBlock): `admin_text` is what the editor shows for it."
struct StaticBlock <: Block
    meta::BlockMeta
end
StaticBlock(; kw...) = StaticBlock(BlockMeta(kw))
normalize(b::StaticBlock, v) = nothing
to_python(b::StaticBlock, v) = nothing
get_prep_value(b::StaticBlock, v) = nothing
get_default(b::StaticBlock) = nothing
render_basic(b::StaticBlock, v; context = nothing) = ""

# --- StructBlock --------------------------------------------------------------------------------------------------

"""
    StructBlock([:name => block, ...]; kw...)

A group of named blocks (Wagtail's StructBlock): the value is a `StructValue`, a Dict of the children's values in
order. `render_basic` shows a `<dl>`.
"""
struct StructBlock <: Block
    child_blocks::Vector{Pair{String,Block}}
    meta::BlockMeta
end
"""
    BlockGroup(children = []; settings = [], heading = "Group", classname = "", help_text = "", icon = "placeholder",
               attrs = Dict(), label_format = nothing)

How a StructBlock's form lays its children out (Wagtail's BlockGroup, the StructBlock's `form_layout`): `children` (block
names, or BlockGroups nested, each a collapsible section with its `heading`, `icon`, `help_text`, `attrs` and
`classname`, \"collapsed\" to start collapsed), then `settings`, behind a \"Settings\" toggle. `label_format` is a nested
group's summary when it's collapsed (`"{surname}, {first_name}"`). The children are put in the layout's order.

    StructBlock([:title => CharBlock(), :link => URLBlock(), :new_tab => BooleanBlock(required = false)];
                form_layout = BlockGroup([:link, :title]; settings = [:new_tab]))
"""
struct BlockGroup
    children::Vector{Any}
    settings::Vector{Any}
    heading::String
    classname::String
    help_text::String
    icon::String
    attrs::Dict{String,Any}
    label_format::Union{Nothing,String}
end
block_group_item(x::BlockGroup) = x
block_group_item(x) = string(x)
function BlockGroup(ch = nothing; children = nothing, settings = nothing, heading = "", classname = "", help_text = "", icon = "placeholder",
                    attrs = nothing, label_format = nothing)
    BlockGroup(Any[block_group_item(x) for x in something(ch, children, Any[])], Any[block_group_item(x) for x in something(settings, Any[])],
               isempty(something(heading, "")) ? gettext("Group") : string(heading), string(something(classname, "")),
               string(something(help_text, "")), string(something(icon, "placeholder")),
               attrs === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(attrs)),
               label_format === nothing ? nothing : string(label_format))
end
Base.:(==)(a::BlockGroup, b::BlockGroup) = all(getfield(a, f) == getfield(b, f) for f in fieldnames(BlockGroup))
"A BlockGroup's name made from its heading (Wagtail's `clean_name`, `safe_snake_case`)."
block_group_clean_name(g::BlockGroup) = (n = lowercase(replace(strip(replace(g.heading, r"[^\w\s]" => "")), r"\s+" => "_")); isempty(n) ? "group" : n)
"Every block name in a BlockGroup and the groups in it, in its order (Wagtail's `get_sorted_block_names`)."
block_group_names(g::BlockGroup) =
    reduce(vcat, (x isa BlockGroup ? block_group_names(x) : String[x] for x in vcat(g.children, g.settings)); init = String[])
"""
A BlockGroup's children and settings, each with a name unique among them (Wagtail's `unique_children_and_settings`):
a group's is its clean name, with a number after it when another has it.
"""
function block_group_unique(g::BlockGroup)
    used = Set{String}()
    function uniq(xs)
        out = Tuple{Any,String}[]
        for x in xs
            base = x isa BlockGroup ? block_group_clean_name(x) : x
            cand, n = base, 0
            while cand in used
                n += 1
                cand = base * string(n)
            end
            push!(out, (x, cand)); push!(used, cand)
        end
        out
    end
    c = uniq(g.children)
    c, uniq(g.settings)
end
function StructBlock(children = Pair[]; kw...)
    kids = child_pairs(children)
    m = BlockMeta(kw)
    fl = get(m.opts, :form_layout, nothing)
    if fl !== nothing
        # (a list of names is a BlockGroup of them; the children go in the layout's order, the others after them)
        layout = fl isa BlockGroup ? fl : BlockGroup(collect(Any, fl))
        m.opts[:form_layout] = layout
        order = block_group_names(layout)
        kids = vcat(Pair{String,Block}[kids[i] for n in order for i in findall(p -> p.first == n, kids)],
                    Pair{String,Block}[p for p in kids if !(p.first in order)])
    end
    StructBlock(kids, m)
end
"A StructBlock's form layout (Wagtail's `get_form_layout`): its `form_layout`, else a BlockGroup of its children."
get_form_layout(b::StructBlock) = something(block_option(b, :form_layout), BlockGroup(child_names(b)))
"A child block of a StructBlock or StreamBlock by name, or nothing."
function child_block(b::Union{StructBlock,Block}, name)
    n = string(name)
    for (k, c) in b.child_blocks
        k == n && return c
    end
    nothing
end
child_names(b) = String[k for (k, _) in b.child_blocks]

"""
    StructValue

A StructBlock's value: a Dict (`sv["title"]`, `sv[:title]`, `{{ value.title }}`) of its children's values in their
order. `sv.block` is its block; in a template it shows as the block renders it.

`StructValue{C}`'s `C` is its block's `value_class` (Wagtail's custom StructValue class; `Nothing` when it has none): a
type of your own that's only a tag, so that methods and template attributes can be given to that block's values:

    struct LinkValue end
    LINK = StructBlock([:title => CharBlock(), :page => PageChooserBlock(required = false), :link => URLBlock(required = false)];
                       value_class = LinkValue)
    url(v::StructValue{LinkValue}) = v["page"] !== nothing ? v["page"].url : v["link"]
    Juango.tattr(v::StructValue{LinkValue}, ::Val{:url}) = url(v)          # {{ value.url }}
"""
struct StructValue{C} <: AbstractDict{String,Any}
    block::StructBlock
    keys::Vector{String}
    vals::Dict{String,Any}
end
"A StructBlock's `value_class` (the `C` of its values' `StructValue{C}`), `Nothing` when it has none."
struct_value_class(b::StructBlock) = block_option(b, :value_class, Nothing)::Type
StructValue(b::StructBlock, ks::Vector{String}, vals::Dict{String,Any}) = StructValue{struct_value_class(b)}(b, ks, vals)
function StructValue(b::StructBlock, pairs)
    ks = String[]; d = Dict{String,Any}()
    for (k, v) in pairs
        s = string(k)
        haskey(d, s) || push!(ks, s)
        d[s] = v
    end
    StructValue(b, ks, d)
end
Base.length(s::StructValue) = length(s.keys)
Base.iterate(s::StructValue, i = 1) = i > length(s.keys) ? nothing : (s.keys[i] => s.vals[s.keys[i]], i + 1)
Base.haskey(s::StructValue, k) = haskey(s.vals, string(k))
Base.get(s::StructValue, k, default) = get(s.vals, string(k), default)
Base.getindex(s::StructValue, k) = s.vals[string(k)]
function Base.setindex!(s::StructValue, v, k)
    n = string(k)
    haskey(s.vals, n) || push!(s.keys, n)
    s.vals[n] = v
end
Base.keys(s::StructValue) = copy(s.keys)
Base.copy(s::StructValue) = StructValue(s.block, copy(s.keys), copy(s.vals))
Base.:(==)(a::StructValue, b::StructValue) = a.keys == b.keys && a.vals == b.vals
Juango.__html__(s::StructValue) = rendered_html(s.block, s, nothing)
"A StructValue's children as `BoundBlock`s by name (Wagtail's `bound_blocks`), to render one with its block."
bound_blocks(s::StructValue) = Dict{String,BoundBlock}(k => BoundBlock(child_block(s.block, k), s.vals[k]) for k in s.keys
                                                         if child_block(s.block, k) !== nothing)

"A block with its value, which a template shows as the block renders it (Wagtail's BoundBlock)."
struct BoundBlock
    block::Block
    value::Any
end
Juango.__html__(b::BoundBlock) = rendered_html(b.block, b.value, nothing)
Juango.tattr(b::BoundBlock, ::Val{:block_type}) = block_name(b.block)

"Whether a value is a StructValue of the block's `value_class` (else it's made one, as Wagtail's `normalize`)."
is_struct_value_of(b::StructBlock, v) = v isa StructValue{struct_value_class(b)}
function to_python(b::StructBlock, v)
    is_struct_value_of(b, v) && return v
    v isa StructValue && return StructValue(b, copy(v.keys), copy(v.vals))
    d = v === nothing ? Dict{String,Any}() : v
    StructValue(b, [k => (haskey(d, k) ? to_python(c, d[k]) : get_default(c)) for (k, c) in b.child_blocks])
end
function bulk_to_python(b::StructBlock, vs)
    vs = collect(Any, vs)
    per_child = Dict{String,Vector{Any}}()
    for (k, c) in b.child_blocks
        idx = [i for (i, v) in enumerate(vs) if v !== nothing && haskey(v, k)]
        conv = bulk_to_python(c, Any[vs[i][k] for i in idx])
        col = Any[get_default(c) for _ in vs]
        for (j, i) in enumerate(idx)
            col[i] = conv[j]
        end
        per_child[k] = col
    end
    Any[StructValue(b, [k => per_child[k][i] for (k, _) in b.child_blocks]) for i in eachindex(vs)]
end
get_prep_value(b::StructBlock, v) = v === nothing ? Dict{String,Any}() :
    Dict{String,Any}(k => get_prep_value(c, haskey(v, k) ? v[k] : get_default(c)) for (k, c) in b.child_blocks)
function normalize(b::StructBlock, v)
    is_struct_value_of(b, v) && return v
    v isa StructValue && return StructValue(b, copy(v.keys), copy(v.vals))
    v === nothing && return get_default(b)
    StructValue(b, [k => normalize(c, haskey(v, k) ? v[k] : get_default(c)) for (k, c) in b.child_blocks])
end
function get_default(b::StructBlock)
    d = block_option(b, :default)
    StructValue(b, [k => (d !== nothing && haskey(d, k) ? normalize(c, d[k]) : get_default(c)) for (k, c) in b.child_blocks])
end
function Juango.clean(b::StructBlock, v)
    out = Pair{String,Any}[]
    errors = Dict{Any,Any}()
    for (k, c) in b.child_blocks
        try
            push!(out, k => Juango.clean(c, get(v, k, nothing)))
        catch e
            e isa Union{ValidationError,AbstractBlockValidationError} || rethrow()
            errors[k] = e
        end
    end
    isempty(errors) || throw(BlockValidationError(; block_errors = errors))
    StructValue(b, out)
end
function render_basic(b::StructBlock, v; context = nothing)
    rows = String["    <dt>" * Juango.escape_html(k) * "</dt>\n    <dd>" * as_html(x) * "</dd>" for (k, x) in v]
    SafeString("<dl>\n" * join(rows, "\n") * "\n</dl>")
end
function get_searchable_content(b::StructBlock, v)
    block_option(b, :search_index, true) || return String[]
    out = String[]
    for (k, c) in b.child_blocks
        append!(out, get_searchable_content(c, get(v, k, nothing)))
    end
    out
end
get_api_representation(b::StructBlock, v; context = nothing) =
    Dict{String,Any}(k => get_api_representation(c, get(v, k, nothing); context = context) for (k, c) in b.child_blocks)

# --- ListBlock ----------------------------------------------------------------------------------------------------

"""
    ListBlock(child_block; min_num = nothing, max_num = nothing, kw...)

A list of values of one block (Wagtail's ListBlock): the value is a `ListValue`. It's stored as
`[{"type": "item", "value": ..., "id": ...}]` (the older plain list of values is read too). `render_basic`
shows a `<ul>`.
"""
struct ListBlock <: Block
    child_block::Block
    meta::BlockMeta
end
ListBlock(child::Block; kw...) = ListBlock(named_copy(child, "item"), BlockMeta(kw))
ListBlock(child::Type{<:Block}; kw...) = ListBlock(child(); kw...)

"One item of a ListValue: its block, value and id."
mutable struct ListChild
    block::Block
    value::Any
    id::Union{Nothing,String}
    original_id::Union{Nothing,String}     # (the id it was read with: nothing for an item of the old format, a plain list)
end
ListChild(b::Block, v, id) = ListChild(b, v, id, id)
"A list item: one without an id gets a new one, its `original_id` nothing (as Wagtail's ListChild)."
function list_child(b::Block, v, id = nothing)
    orig = id === nothing || id == "" ? nothing : string(id)
    ListChild(b, v, something(orig, string(uuid4())), orig)
end
Juango.__html__(c::ListChild) = rendered_html(c.block, c.value, nothing)

"""
    ListValue

A ListBlock's value: a vector of the items' values (`lv[1]`, `push!`, `insert!`, `deleteat!`, `lv[2] = v`);
`bound_blocks(lv)` gives the items with their ids.
"""
mutable struct ListValue <: AbstractVector{Any}
    block::ListBlock
    children::Vector{ListChild}
end
ListValue(b::ListBlock, values = Any[]) = ListValue(b, ListChild[c isa ListChild ? c : list_child(b.child_block, c) for c in values])
Base.size(l::ListValue) = (length(l.children),)
Base.getindex(l::ListValue, i::Int) = l.children[i].value
Base.setindex!(l::ListValue, v, i::Int) = (l.children[i] = list_child(l.block.child_block, v); v)
Base.insert!(l::ListValue, i::Integer, v) = (insert!(l.children, i, list_child(l.block.child_block, v)); l)
Base.push!(l::ListValue, v) = (push!(l.children, list_child(l.block.child_block, v)); l)
Base.deleteat!(l::ListValue, i) = (deleteat!(l.children, i); l)
Base.IndexStyle(::Type{ListValue}) = IndexLinear()
Base.:(==)(a::ListValue, b::ListValue) = length(a) == length(b) && all(i -> a[i] == b[i], eachindex(a.children))
bound_blocks(l::ListValue) = l.children
Juango.__html__(l::ListValue) = rendered_html(l.block, l, nothing)

is_list_item_format(v) = !isempty(v) && all(x -> x isa AbstractDict && get(x, "type", nothing) == "item" && haskey(x, "value"), v)
function to_python(b::ListBlock, v)
    v isa ListValue && return v
    v === nothing && return ListValue(b)
    bulk_to_python(b, Any[v])[1]
end
function bulk_to_python(b::ListBlock, vs)
    flat = Any[]; shapes = Vector{Vector{Union{Nothing,String}}}()
    for v in vs
        items = v === nothing ? Any[] : collect(Any, v)
        if is_list_item_format(items)
            push!(shapes, Union{Nothing,String}[get(x, "id", nothing) for x in items])
            append!(flat, Any[x["value"] for x in items])
        else
            push!(shapes, Union{Nothing,String}[nothing for _ in items])
            append!(flat, items)
        end
    end
    conv = bulk_to_python(b.child_block, flat)
    out = Any[]; i = 0
    for ids in shapes
        push!(out, ListValue(b, ListChild[list_child(b.child_block, conv[i + j], id) for (j, id) in enumerate(ids)]))
        i += length(ids)
    end
    out
end
function get_prep_value(b::ListBlock, v)
    v === nothing && return Any[]
    l = normalize(b, v)
    Any[Dict{String,Any}("type" => "item", "value" => get_prep_value(b.child_block, c.value), "id" => c.id) for c in l.children]
end
function normalize(b::ListBlock, v)
    v isa ListValue && return v
    v === nothing && return ListValue(b)
    ListValue(b, Any[normalize(b.child_block, x) for x in v])
end
function get_default(b::ListBlock)
    d = block_option(b, :default)
    d === nothing && return ListValue(b, Any[get_default(b.child_block)])     # (Wagtail: one item, the child's default)
    normalize(b, d)
end
function Juango.clean(b::ListBlock, v)
    l = normalize(b, v)
    out = ListChild[]
    errors = Dict{Any,Any}()
    for (i, c) in enumerate(l.children)
        try
            push!(out, list_child(b.child_block, Juango.clean(b.child_block, c.value), c.id))
        catch e
            e isa Union{ValidationError,AbstractBlockValidationError} || rethrow()
            errors[i] = e
        end
    end
    non = String[]
    mn, mx = block_option(b, :min_num), block_option(b, :max_num)
    mn !== nothing && length(l) < mn && !is_deferred_validation() && push!(non, Juango.interpolate(gettext("The minimum number of items is %(min_num)d"), Dict("min_num" => mn)))
    mx !== nothing && length(l) > mx && push!(non, Juango.interpolate(gettext("The maximum number of items is %(max_num)d"), Dict("max_num" => mx)))
    (isempty(errors) && isempty(non)) || throw(BlockValidationError(; block_errors = errors, non_block_errors = non))
    ListValue(b, out)
end
render_basic(b::ListBlock, v; context = nothing) =
    SafeString("<ul>" * join(String["<li>" * rendered_html(b.child_block, x, context) * "</li>" for x in v], "\n") * "</ul>")
function get_searchable_content(b::ListBlock, v)
    block_option(b, :search_index, true) || return String[]
    out = String[]
    for x in something(v, Any[])
        append!(out, get_searchable_content(b.child_block, x))
    end
    out
end
get_api_representation(b::ListBlock, v; context = nothing) = Any[get_api_representation(b.child_block, x; context = context) for x in v]

# --- StreamBlock --------------------------------------------------------------------------------------------------

"""
    StreamBlock([:heading => CharBlock(), :paragraph => RichTextBlock(), ...]; required = true, min_num, max_num,
                block_counts, kw...)

A sequence of blocks of the named types in any order (Wagtail's StreamBlock): the value is a `StreamValue` of
`StreamChild`ren. `block_counts = Dict("heading" => Dict("max_num" => 1))` limits a type. Stored as
`[{"type": "heading", "value": ..., "id": ...}, ...]`.
"""
struct StreamBlock <: Block
    child_blocks::Vector{Pair{String,Block}}
    meta::BlockMeta
end
function StreamBlock(children = Pair[]; required = true, kw...)
    StreamBlock(child_pairs(children), BlockMeta((; required, kw...)))
end

"""
One block of a stream: its block (`block_type(c)` its type's name), value and id. In a template, `{{ child }}` shows it
as its block renders it; `{{ child.block_type }}`, `{{ child.value }}` and `{{ child.id }}` are there too.
"""
mutable struct StreamChild
    block::Block
    value::Any
    id::Union{Nothing,String}
end
"A stream child's type: its block's name."
block_type(c::StreamChild) = block_name(c.block)
Juango.tattr(c::StreamChild, ::Val{:block_type}) = block_type(c)
Juango.__html__(c::StreamChild) = rendered_html(c.block, c.value, nothing)
Base.:(==)(a::StreamChild, b::StreamChild) = block_type(a) == block_type(b) && a.value == b.value && a.id == b.id
stream_child_prep(c::StreamChild) =
    Dict{String,Any}("type" => block_type(c), "value" => get_prep_value(c.block, c.value), "id" => c.id)

"""
    StreamValue

A StreamBlock's value: a vector of `StreamChild`ren. What's read from the database is converted when first used,
each type's children together (a chooser's objects in one query); `get_prep_value` gives back what wasn't used as it
was. `sv[i] = ("heading", "Hello")` (or with an id, or a StreamChild), `push!`, `insert!`, `deleteat!`;
`blocks_by_name(sv, "heading")`, `first_block_by_name(sv, "heading")`, `raw_data(sv)`.
"""
mutable struct StreamValue <: AbstractVector{StreamChild}
    block::StreamBlock
    raw::Vector{Any}                              # the stored dict of each child not converted yet (else nothing)
    children::Vector{Union{Nothing,StreamChild}}
    raw_text::Union{Nothing,String}               # what was stored when it wasn't JSON (a text field made a StreamField)
end
function StreamValue(b::StreamBlock, items = Any[]; is_lazy::Bool = false, raw_text = nothing)
    if is_lazy
        StreamValue(b, collect(Any, items), Union{Nothing,StreamChild}[nothing for _ in items], raw_text)
    else
        StreamValue(b, Any[nothing for _ in items], Union{Nothing,StreamChild}[stream_child(b, x) for x in items], raw_text)
    end
end
function stream_child(b::StreamBlock, x)
    x isa StreamChild && return x
    t, v, id = length(x) == 3 ? (x[1], x[2], x[3]) : (x[1], x[2], nothing)
    c = child_block(b, t)
    c === nothing && throw(ArgumentError("no block type \"$t\" in this StreamBlock (it has $(join(child_names(b), ", ")))"))
    StreamChild(c, normalize(c, v), id === nothing ? nothing : string(id))
end
Base.size(s::StreamValue) = (length(s.children),)
Base.IndexStyle(::Type{StreamValue}) = IndexLinear()
function Base.getindex(s::StreamValue, i::Int)
    c = s.children[i]
    c === nothing || return c
    prefetch_type!(s, s.raw[i]["type"])
    s.children[i]::StreamChild
end
Base.setindex!(s::StreamValue, x, i::Int) = (s.children[i] = stream_child(s.block, x); s.raw[i] = nothing; x)
Base.insert!(s::StreamValue, i::Integer, x) = (insert!(s.children, i, stream_child(s.block, x)); insert!(s.raw, i, nothing); s)
Base.push!(s::StreamValue, x) = (push!(s.children, stream_child(s.block, x)); push!(s.raw, nothing); s)
Base.deleteat!(s::StreamValue, i) = (deleteat!(s.children, i); deleteat!(s.raw, i); s)
Base.:(==)(a::StreamValue, b::StreamValue) = length(a) == length(b) && all(i -> a[i] == b[i], 1:length(a))
Juango.__html__(s::StreamValue) = rendered_html(s.block, s, nothing)

# Convert every stored child of one type that isn't converted yet, together (Wagtail's _prefetch_blocks)
function prefetch_type!(s::StreamValue, t)
    c = child_block(s.block, t)
    idx = [i for i in eachindex(s.raw) if s.children[i] === nothing && s.raw[i]["type"] == t]
    conv = bulk_to_python(c, Any[get(s.raw[i], "value", nothing) for i in idx])
    for (j, i) in enumerate(idx)
        id = get(s.raw[i], "id", nothing)
        s.children[i] = StreamChild(c, conv[j], id === nothing ? nothing : string(id))
    end
    nothing
end

"""
    raw_data(sv)

A stream's children as stored (Dicts of type, value and id), converting none: setting one (`raw_data(sv)[i] = d`)
replaces that child.
"""
raw_data(s::StreamValue) = RawDataView(s)
struct RawDataView <: AbstractVector{Any}
    s::StreamValue
end
Base.size(r::RawDataView) = (length(r.s.raw),)
function Base.getindex(r::RawDataView, i::Int)
    x = r.s.raw[i]
    x === nothing || return x
    r.s.raw[i] = stream_child_prep(r.s.children[i]::StreamChild)
end
Base.setindex!(r::RawDataView, x, i::Int) = (r.s.raw[i] = x; r.s.children[i] = nothing; x)

"The children of a stream of type `name` (Wagtail's `blocks_by_name`), converting only those."
function blocks_by_name(s::StreamValue, name)
    n = string(name)
    StreamChild[s[i] for i in eachindex(s.children) if (s.children[i] === nothing ? s.raw[i]["type"] == n : block_type(s.children[i]) == n)]
end
"The first child of a stream of type `name`, or nothing."
function first_block_by_name(s::StreamValue, name)
    n = string(name)
    for i in eachindex(s.children)
        (s.children[i] === nothing ? s.raw[i]["type"] == n : block_type(s.children[i]) == n) && return s[i]
    end
    nothing
end

function to_python(b::StreamBlock, v)
    v isa StreamValue && return v
    if v isa AbstractString
        isempty(v) && return StreamValue(b)
        parsed = try
            Juango.JSON.parse(v)
        catch
            return StreamValue(b; raw_text = String(v))
        end
        v = parsed
    end
    (v === nothing || isempty(v)) && return StreamValue(b)
    items = collect(Any, v)
    if items[1] isa AbstractDict
        names = Set(child_names(b))
        return StreamValue(b, Any[Dict{String,Any}(string(k) => x for (k, x) in d) for d in items if get(d, "type", nothing) in names]; is_lazy = true)
    end
    # (a stream's children, as a StreamValue iterates: kept as they are)
    all(x -> x isa StreamChild, items) && return StreamValue(b, Any[x for x in items if child_block(b, block_type(x)) !== nothing])
    StreamValue(b, Any[x for x in items if child_block(b, x[1]) !== nothing])
end
function bulk_to_python(b::StreamBlock, vs)
    Any[to_python(b, v) for v in vs]
end
function get_prep_value(b::StreamBlock, v)
    (v === nothing || (v isa AbstractVector && isempty(v))) && return Any[]
    s = normalize(b, v)
    out = Any[]
    for i in eachindex(s.children)
        c = s.children[i]
        if c === nothing
            r = s.raw[i]
            get(r, "id", nothing) in (nothing, "") && (r["id"] = string(uuid4()))
            push!(out, r)
        else
            c.id in (nothing, "") && (c.id = string(uuid4()))
            push!(out, stream_child_prep(c))
        end
    end
    out
end
normalize(b::StreamBlock, v) = to_python(b, v)
function get_default(b::StreamBlock)
    d = block_option(b, :default)
    d === nothing ? StreamValue(b) : normalize(b, d isa Function ? d() : d)
end
block_required(b::StreamBlock) = block_option(b, :required, true) === true
function Juango.clean(b::StreamBlock, v; ignore_required_constraints::Bool = false)
    s = normalize(b, v)
    required = block_required(b) && !ignore_required_constraints && !is_deferred_validation()
    out = Any[]
    errors = Dict{Any,Any}()
    for (i, c) in enumerate(s)
        try
            push!(out, (block_type(c), Juango.clean(c.block, c.value), c.id))
        catch e
            e isa Union{ValidationError,AbstractBlockValidationError} || rethrow()
            errors[i] = e
        end
    end
    non = String[]
    mn, mx = block_option(b, :min_num), block_option(b, :max_num)
    if required
        if mn !== nothing && mn > length(s)
            push!(non, Juango.interpolate(gettext("The minimum number of items is %(min_num)d"), Dict("min_num" => mn)))
        elseif isempty(s)
            push!(non, gettext("This field is required."))
        end
    end
    mx !== nothing && mx < length(s) && push!(non, Juango.interpolate(gettext("The maximum number of items is %(max_num)d"), Dict("max_num" => mx)))
    counts = block_option(b, :block_counts)
    if counts !== nothing
        n = Dict{String,Int}()
        for c in s
            n[block_type(c)] = get(n, block_type(c), 0) + 1
        end
        for (name, mm) in counts
            cb = child_block(b, name)
            k = get(n, string(name), 0)
            cmn = get(mm, "min_num", get(mm, :min_num, nothing)); cmx = get(mm, "max_num", get(mm, :max_num, nothing))
            required && cmn !== nothing && cmn > k &&
                push!(non, block_label(cb) * ": " * Juango.interpolate(gettext("The minimum number of items is %(min_num)d"), Dict("min_num" => cmn)))
            cmx !== nothing && cmx < k &&
                push!(non, block_label(cb) * ": " * Juango.interpolate(gettext("The maximum number of items is %(max_num)d"), Dict("max_num" => cmx)))
        end
    end
    (isempty(errors) && isempty(non)) || throw(BlockValidationError(; block_errors = errors, non_block_errors = non))
    StreamValue(b, out)
end
render_basic(b::StreamBlock, v; context = nothing) =
    SafeString(join(String["<div class=\"block-" * Juango.escape_html(block_type(c)) * "\">" * rendered_html(c.block, c.value, context) * "</div>"
                           for c in v], "\n"))
function get_searchable_content(b::StreamBlock, v)
    block_option(b, :search_index, true) || return String[]
    out = String[]
    for c in normalize(b, v)
        append!(out, get_searchable_content(c.block, c.value))
    end
    out
end
get_api_representation(b::StreamBlock, v; context = nothing) =
    v === nothing ? Any[] : Any[Dict{String,Any}("type" => block_type(c), "value" => get_api_representation(c.block, c.value; context = context),
                                                 "id" => c.id) for c in v]

"""
    render_as_block(value; context = nothing)

A block value (a StreamValue, StreamChild, StructValue, ListValue or BoundBlock) as its block renders it, given a
template context (what `{% include_block %}` does); any other value as escaped text.
"""
render_as_block(s::StreamValue; context = nothing) = Juango.render(s.block, s; context = context)
render_as_block(c::Union{StreamChild,ListChild,BoundBlock}; context = nothing) = Juango.render(c.block, c.value; context = context)
render_as_block(s::StructValue; context = nothing) = Juango.render(s.block, s; context = context)
render_as_block(l::ListValue; context = nothing) = Juango.render(l.block, l; context = context)
render_as_block(x; context = nothing) = x
is_block_value(x) = x isa Union{StreamValue,StreamChild,ListChild,BoundBlock,StructValue,ListValue}

# In templates: {{ value.bound_blocks.body.render }} (Wagtail's), {{ child.render }}, {{ list.bound_blocks }}
Juango.tattr(s::StructValue, ::Val{:bound_blocks}) = bound_blocks(s)
Juango.tattr(l::ListValue, ::Val{:bound_blocks}) = bound_blocks(l)
Juango.tattr(c::Union{StreamChild,ListChild,BoundBlock}, ::Val{:render}) = render_as_block(c)
Juango.tattr(s::Union{StreamValue,StructValue,ListValue}, ::Val{:render_as_block}) = render_as_block(s)

# --- checks (Wagtail's block name checks) -------------------------------------------------------------------------

"""
    block_check_errors(block) -> Vector{String}

What's wrong with a block's definition (Wagtail's system checks, wagtailcore.E001): each child's name must be a
nonempty Python-style identifier (letters, digits and underscores, not starting with a digit), checked through
nested blocks.
"""
function block_check_errors(b::Block, path = "")
    out = String[]
    kids = b isa Union{StructBlock,StreamBlock} ? b.child_blocks : b isa ListBlock ? Pair{String,Block}[] : Pair{String,Block}[]
    for (k, c) in kids
        if isempty(k)
            push!(out, "Block name cannot be empty")
        elseif occursin(' ', k)
            push!(out, "Block name $(repr(k)) cannot contain spaces")
        elseif occursin('-', k)
            push!(out, "Block name $(repr(k)) cannot contain dashes")
        elseif isdigit(k[1])
            push!(out, "Block name $(repr(k)) cannot begin with a digit")
        elseif !occursin(r"^[A-Za-z_]\w*$", k)
            push!(out, "Block name $(repr(k)) cannot contain non-alphanumeric characters")
        end
        append!(out, block_check_errors(c))
    end
    b isa ListBlock && append!(out, block_check_errors(b.child_block))
    # (wagtailcore.E007: a custom form_template can't show nested BlockGroups)
    if b isa StructBlock && block_option(b, :form_template) !== nothing &&
       any(x -> x isa BlockGroup, (l = get_form_layout(b); vcat(l.children, l.settings)))
        push!(out, "StructBlock.Meta.form_layout cannot have nested BlockGroups when using a custom form_template.")
    end
    out
end
