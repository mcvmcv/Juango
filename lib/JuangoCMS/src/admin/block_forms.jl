# Blocks in the editor's forms (Wagtail's Block.value_from_datadict and the block widgets): a block's value read from
# the submitted data, and its form rendered as HTML. Wagtail builds the form in JavaScript (telepath); here it's
# rendered on the server, with a small script (cms/admin/js/blocks.js) to add, delete and move a stream's or a list's
# children. The submitted data is Wagtail's: under a block's prefix (a StreamField's name),
#
#     body-count = 2                    a stream's or list's number of children (deleted ones included)
#     body-0-type = "heading"           a stream child's type
#     body-0-value = "Hello"            its value (a struct's children under body-0-value-<name>, and so on down)
#     body-0-deleted = ""               "1" when it was deleted
#     body-0-order = 0                  its position
#     body-0-id = "…"                   its id

data_value(data, k) = Juango.data_get(data, k)
data_str(data, k) = (v = data_value(data, k); v === nothing ? "" : string(v))
data_has(data, k) = data !== nothing && haskey(data, k)
hesc(x) = Juango.escape_html(x === nothing ? "" : string(x))

# --- value_from_datadict ------------------------------------------------------------------------------------------

# value_from_datadict(block, data, files, prefix): the block's value in submitted form data under `prefix` (Wagtail's),
# not cleaned yet (`clean(block, value)` does that). (Juango's widgets' function, imported.)
"Whether submitted data leaves the block's value out (Wagtail's `value_omitted_from_data`)."
value_omitted_from_data(b::Block, data, files, prefix) = !data_has(data, prefix)

"A one-field form for a field block's field, named `prefix` (so its input's name and id are the prefix)."
field_block_form(b::FieldBlock, prefix, data = nothing, files = nothing; initial = nothing) =
    Juango.Form([Symbol(prefix) => b.field]; data = data, files = files, auto_id = "%s", use_required_attribute = false,
                initial = initial === nothing ? Dict{Symbol,Any}() : Dict{Symbol,Any}(Symbol(prefix) => initial))

richtext_converter(b::FieldBlock) = EditorHTMLConverter(block_option(b, :features))

function value_from_datadict(b::FieldBlock, data, files, prefix)
    if b.kind === :richtext
        return RichText(to_database_format(richtext_converter(b), data_str(data, prefix)))
    end
    f = field_block_form(b, prefix, data, files)
    v = Juango.raw_value(f, f.fields[1])
    b.kind === :boolean && return v === true
    b.kind === :rawhtml && return SafeString(v === nothing ? "" : string(v))     # (marked safe, as Wagtail's RawHTMLBlock)
    v
end
function value_omitted_from_data(b::FieldBlock, data, files, prefix)
    f = field_block_form(b, prefix, data, files)
    Juango.value_omitted(f, f.fields[1])
end

function chooser_value_from_datadict(b, data, prefix)
    v = data_str(data, prefix)
    isempty(strip(v)) ? nothing : to_python(b, strip(v))
end
value_from_datadict(b::PageChooserBlock, data, files, prefix) = chooser_value_from_datadict(b, data, prefix)
value_from_datadict(b::ImageChooserBlock, data, files, prefix) = chooser_value_from_datadict(b, data, prefix)
value_from_datadict(b::DocumentChooserBlock, data, files, prefix) = chooser_value_from_datadict(b, data, prefix)
value_from_datadict(b::StaticBlock, data, files, prefix) = nothing

value_from_datadict(b::StructBlock, data, files, prefix) =
    StructValue(b, Any[k => value_from_datadict(c, data, files, "$prefix-$k") for (k, c) in b.child_blocks])
value_omitted_from_data(b::StructBlock, data, files, prefix) =
    all(((k, c),) -> value_omitted_from_data(c, data, files, "$prefix-$k"), b.child_blocks)
value_from_datadict(b::ImageBlock, data, files, prefix) = struct_value_to_image(value_from_datadict(b.struct_block, data, files, prefix))
value_omitted_from_data(b::ImageBlock, data, files, prefix) = value_omitted_from_data(b.struct_block, data, files, prefix)

data_count(data, prefix) = something(tryparse(Int, strip(data_str(data, "$prefix-count"))), 0)
data_order(data, k, i) = something(tryparse(Int, strip(data_str(data, k))), i)
is_deleted(data, k) = (v = data_value(data, k); !(v === nothing || v == "" || v === false))

function value_from_datadict(b::ListBlock, data, files, prefix)
    items = Tuple{Int,Int,ListChild}[]
    for i in 0:(data_count(data, prefix) - 1)
        is_deleted(data, "$prefix-$i-deleted") && continue
        v = value_from_datadict(b.child_block, data, files, "$prefix-$i-value")
        id = data_value(data, "$prefix-$i-id")
        push!(items, (data_order(data, "$prefix-$i-order", i), i, ListChild(b.child_block, v, id === nothing || id == "" ? nothing : string(id))))
    end
    sort!(items; by = x -> (x[1], x[2]))
    ListValue(b, ListChild[c for (_, _, c) in items])
end
value_omitted_from_data(b::ListBlock, data, files, prefix) = !data_has(data, "$prefix-count")

function value_from_datadict(b::StreamBlock, data, files, prefix)
    items = Tuple{Int,Int,StreamChild}[]
    for i in 0:(data_count(data, prefix) - 1)
        is_deleted(data, "$prefix-$i-deleted") && continue
        t = data_str(data, "$prefix-$i-type")
        c = child_block(b, t)
        c === nothing && continue
        v = value_from_datadict(c, data, files, "$prefix-$i-value")
        id = data_value(data, "$prefix-$i-id")
        push!(items, (data_order(data, "$prefix-$i-order", i), i, StreamChild(c, v, id === nothing || id == "" ? nothing : string(id))))
    end
    sort!(items; by = x -> (x[1], x[2]))
    StreamValue(b, Any[c for (_, _, c) in items])
end
value_omitted_from_data(b::StreamBlock, data, files, prefix) = !data_has(data, "$prefix-count")

# --- previews and descriptions in the block picker (Wagtail's Block.get_preview_value and the others) ----------------

const BLOCK_DEFINITIONS = Dict{String,Block}()                # (a definition's id => the block: the preview view's lookup)
const BLOCK_DEFINITION_IDS = IdDict{Any,String}()
const BLOCK_DEFINITIONS_LOCK = ReentrantLock()
"""
    block_definition_id(block) -> String

A block definition's id in this process (Wagtail's `definition_prefix`), for its preview (`cmsadmin:block_preview`,
`?id=`): the same block keeps its id.
"""
function block_definition_id(b::Block)
    lock(BLOCK_DEFINITIONS_LOCK) do
        get!(BLOCK_DEFINITION_IDS, b) do
            id = "blockdef-" * string(length(BLOCK_DEFINITION_IDS) + 1)
            BLOCK_DEFINITIONS[id] = b
            id
        end
    end
end
"The block a definition id names, or nothing."
block_definition(id) = lock(() -> get(BLOCK_DEFINITIONS, string(id), nothing), BLOCK_DEFINITIONS_LOCK)

"""
    block_preview_value(block)

The value a block's preview shows (Wagtail's `get_preview_value`): its `preview_value` option (a function is called),
else its default. A method for a block type of your own gives it another.
"""
function block_preview_value(b::Block)
    haskey(block_meta(b).opts, :preview_value) || return get_default(b)
    v = block_meta(b).opts[:preview_value]
    normalize(b, v isa Function ? v() : v)
end
"""
    block_preview_context(block, value, parent_context) -> Dict

The preview template's variables (Wagtail's `get_preview_context`): `parent_context` has `request`, `block_def`,
`block_class`, `bound_block` and `page_title`; a `get_preview_context` option (`(block, value, ctx) -> Dict`) or a method
changes them.
"""
function block_preview_context(b::Block, value, parent_context)
    h = block_option(b, :get_preview_context)
    h === nothing ? parent_context : h(b, value, parent_context)
end
"The project's own template for every block's preview (Wagtail's global preview template), when it has one."
const GLOBAL_BLOCK_PREVIEW_TEMPLATE = "wagtailcore/shared/block_preview.html"
const DEFAULT_BLOCK_PREVIEW_TEMPLATE = "cms/shared/block_preview.html"
has_global_block_preview_template() =
    try
        Juango.get_template(GLOBAL_BLOCK_PREVIEW_TEMPLATE); true
    catch e
        e isa Juango.TemplateDoesNotExist || rethrow()
        false
    end
"""
    block_preview_template(block, value, context) -> template name

The template a block's preview page is rendered with (Wagtail's `get_preview_template`): its `preview_template` option,
else the project's `wagtailcore/shared/block_preview.html`, else JuangoCMS's (the block, in a `div.block-<name>`).
"""
block_preview_template(b::Block, value, context) =
    something(block_option(b, :preview_template), has_global_block_preview_template() ? GLOBAL_BLOCK_PREVIEW_TEMPLATE : DEFAULT_BLOCK_PREVIEW_TEMPLATE)
"""
    block_is_previewable(block) -> Bool

Whether the block picker shows a preview of the block (Wagtail's `is_previewable`): it has a `preview_template`, or a
`preview_value` (or a default) and the project has a global preview template. `is_previewable = true/false` decides.
"""
function block_is_previewable(b::Block)
    o = block_meta(b).opts
    haskey(o, :is_previewable) && return o[:is_previewable] === true
    haskey(o, :preview_template) && return true
    (haskey(o, :preview_value) || get(o, :default, nothing) !== nothing || haskey(o, :get_preview_context)) && has_global_block_preview_template()
end
"""
    block_description(block) -> String

A block's description in the block picker (Wagtail's `get_description`): its `description`, else a field block's
`help_text`.
"""
block_description(b::Block) = string(something(block_option(b, :description), ""))
block_description(b::FieldBlock) = string(something(block_option(b, :description), block_option(b, :help_text), ""))

"""
    block_summary(block, value) -> String

A block's value in a word or two, shown by its label when it's collapsed in the editor (Wagtail's summary label): a
field's text (rich text without its tags), a chosen object's title; a StructBlock's `label_format` (`"{surname},
{first_name}"`, its children's summaries; "" for none), else its first child's; a list's or stream's first child's.
"""
function block_summary(b::Block, value)
    value === nothing && return ""
    t = value isa RichText ? value.source : value isa SafeString ? value.s : string(value)
    t = strip(replace(replace(t, r"<[^>]*>" => " "), r"\s+" => " "))
    length(t) > 80 ? first(t, 79) * "…" : t
end
block_summary(b::StaticBlock, value) = ""
function block_summary(b::StructBlock, value)
    value === nothing && return ""
    lf = block_option(b, :label_format)
    if lf !== nothing
        return replace(string(lf), r"\{(\w+)\}" => m -> (k = m[2:end-1]; c = child_block(b, k);
                                                     c === nothing ? m : block_summary(c, get(value, k, nothing))))
    end
    for (k, c) in b.child_blocks
        s = block_summary(c, get(value, k, nothing))
        isempty(s) || return s
    end
    ""
end
function block_summary(b::ListBlock, value)
    l = value isa ListValue ? value : value === nothing ? nothing : normalize(b, value)
    l === nothing || isempty(l.children) ? "" : block_summary(b.child_block, l.children[1].value)
end
function block_summary(b::StreamBlock, value)
    s = value isa StreamValue ? value : value === nothing ? nothing : normalize(b, value)
    (s === nothing || isempty(s)) ? "" : block_summary(s[1].block, s[1].value)
end

"""
    grouped_child_blocks(stream_block) -> [group => [name => block, ...], ...]

A stream's block types in the block picker's groups (Wagtail's `grouped_child_blocks`): by their `group` option (\"\"
for none), the groups in the order their first block comes.
"""
function grouped_child_blocks(b::StreamBlock)
    groups = Pair{String,Vector{Pair{String,Block}}}[]
    for (k, c) in b.child_blocks
        g = string(something(block_option(c, :group), ""))
        i = findfirst(p -> p.first == g, groups)
        i === nothing ? push!(groups, g => Pair{String,Block}[k => c]) : push!(groups[i].second, k => c)
    end
    groups
end
"A block's preview page's URL, or nothing where the editor's URLs aren't installed."
function block_preview_url(b::Block)
    try
        admin_url("block_preview") * "?id=" * block_definition_id(b)
    catch e
        e isa Juango.NoReverseMatch || rethrow()
        nothing
    end
end
"""
The block picker of a stream (Wagtail's BlockChooser): its block types in their groups, each with its icon
(\"placeholder\" by default), label and description, and a preview (`cmsadmin:block_preview`) of those that have one.
"""
function block_picker_html(b::StreamBlock)
    io = IOBuffer()
    print(io, "<div class=\"block-picker\" data-block-picker hidden role=\"menu\"><div class=\"block-picker-groups\">")
    for (g, kids) in grouped_child_blocks(b)
        print(io, "<div class=\"block-picker-group\" data-block-picker-group=\"", hesc(g), "\">")
        isempty(g) || print(io, "<h4 class=\"block-picker-group-heading\">", hesc(g), "</h4>")
        for (k, c) in kids
            desc = block_description(c)
            print(io, "<button type=\"button\" class=\"block-picker-item sequence-add-button\" role=\"menuitem\" data-type=\"", hesc(k), "\"")
            isempty(desc) || print(io, " data-description=\"", hesc(desc), "\"")
            url = block_is_previewable(c) ? block_preview_url(c) : nothing
            url === nothing || print(io, " data-preview-url=\"", hesc(url), "\"")
            print(io, ">", icon_html(string(something(block_option(c, :icon), "placeholder"))).s, "<span class=\"block-picker-label\">",
                  hesc(block_label(c)), "</span>", isempty(desc) ? "" : "<span class=\"block-picker-description\">" * hesc(desc) * "</span>", "</button>")
        end
        print(io, "</div>")
    end
    print(io, "</div><div class=\"block-picker-preview\" data-block-picker-preview hidden></div></div>")
    String(take!(io))
end

# --- rendering a block's form -------------------------------------------------------------------------------------

"An error's messages for the form (a block error's own ones)."
messages_of(::Nothing) = String[]
messages_of(e::ValidationError) = error_messages(e)
messages_of(e::BlockValidationError) = e.non_block_errors
messages_of(e) = String[sprint(showerror, e)]
"A child's error in a block's error: by name (a struct's child) or position from 1 (a list's or stream's)."
child_error(::Nothing, k) = nothing
child_error(e::BlockValidationError, k) = get(e.block_errors, k, get(e.block_errors, string(k), nothing))
child_error(e, k) = nothing

errors_html(e) = (ms = messages_of(e); isempty(ms) ? "" :
    "<ul class=\"error-message\">" * join("<li>" * hesc(m) * "</li>" for m in ms) * "</ul>")
"A block's `form_attrs` (Wagtail's: HTML attributes of its form), as attributes."
form_attrs_html(b::Block) = (a = block_option(b, :form_attrs); a === nothing ? "" : Juango.flatatt(a))
help_html(b::Block) = (h = block_option(b, :help_text); h === nothing || h == "" ? "" : "<p class=\"help\">" * hesc(h) * "</p>")

# render_form(block, value, prefix; errors = nothing) -> String: the block's form (Wagtail's block widget), its inputs
# named under `prefix`, showing `value` (and `errors`, the ValidationError or BlockValidationError cleaning it raised).
# (Juango's render_form, for a Form, has these methods for blocks.)

function Juango.render_form(b::FieldBlock, value, prefix; errors = nothing)
    io = IOBuffer()
    cls = "block-field block-" * string(b.kind) * (errors === nothing ? "" : " error")
    fc = block_option(b, :form_classname)
    fc === nothing || (cls *= " " * string(fc))
    print(io, "<div class=\"", hesc(cls), "\"", form_attrs_html(b), ">")
    if b.kind === :richtext
        print(io, richtext_editor_html(prefix, value isa RichText ? value.source : something(value, ""), block_option(b, :features)))
    else
        f = field_block_form(b, prefix; initial = form_input(b, value))
        b.kind === :text || b.kind === :blockquote || b.kind === :rawhtml ? (f.fields[1].widget = Juango.Textarea(Dict("rows" => string(something(block_option(b, :rows), 3))))) : nothing
        print(io, Juango.widget_html(Juango.BoundField(f, f.fields[1])))
    end
    print(io, help_html(b), errors_html(errors), "</div>")
    String(take!(io))
end

"The rich text editor: a toolbar, an editable area and the textarea it writes the editor's HTML to."
function richtext_editor_html(name, source, features)
    fs = features === nothing ? DEFAULT_RICHTEXT_FEATURES : String[string(f) for f in features]
    html = from_database_format(EditorHTMLConverter(fs), source)
    tools = String[]
    for (f, label, cmd) in (("bold", "B", "bold"), ("italic", "I", "italic"), ("h2", "H2", "h2"), ("h3", "H3", "h3"), ("h4", "H4", "h4"),
                            ("ol", "1.", "ol"), ("ul", "•", "ul"), ("link", "Link", "link"), ("link", "Page", "pagelink"),
                            ("document-link", "Document", "documentlink"), ("image", "Image", "image"), ("embed", "Embed", "embed"),
                            ("hr", "―", "hr"))
        f == "embed" && !Juango.is_installed("cmsembeds") && continue     # (the embed chooser is the embeds app's)
        f in fs && push!(tools, "<button type=\"button\" class=\"rt-tool\" data-command=\"$cmd\" title=\"$(hesc(cmd))\">$(hesc(label))</button>")
    end
    "<div class=\"richtext-editor\" data-features=\"" * hesc(join(fs, " ")) * "\">" *
        "<div class=\"rt-toolbar\">" * join(tools) * "</div>" *
        "<div class=\"rt-content\" contenteditable=\"true\">" * html * "</div>" *
        "<textarea name=\"" * hesc(name) * "\" id=\"" * hesc(name) * "\" class=\"rt-source\" hidden>" * hesc(html) * "</textarea></div>"
end

"A chooser's input: the chosen object's id in a hidden input, its title, and buttons to choose another and to clear it."
function chooser_html(kind, prefix, obj, label; target = nothing)
    title = obj === nothing ? "" : string(obj)
    "<div class=\"chooser" * (obj === nothing ? " blank" : "") * "\" data-chooser=\"" * kind * "\"" *
        (target === nothing ? "" : " data-target-models=\"" * hesc(target) * "\"") * ">" *
        "<input type=\"hidden\" name=\"" * hesc(prefix) * "\" id=\"" * hesc(prefix) * "\" value=\"" * hesc(obj === nothing ? "" : obj.id) * "\">" *
        "<span class=\"chooser-title\">" * hesc(title) * "</span> " *
        "<button type=\"button\" class=\"button button-small chooser-choose\">" * hesc(label) * "</button> " *
        "<button type=\"button\" class=\"button button-small button-secondary chooser-clear\">" * hesc(gettext("Clear")) * "</button></div>"
end
model_label(T) = modelmeta(T).app * "." * lowercase(string(nameof(T)))
function Juango.render_form(b::PageChooserBlock, value, prefix; errors = nothing)
    target = isempty(b.page_type) ? nothing : join(model_label.(target_models(b)), ",")
    "<div class=\"block-field block-page" * (errors === nothing ? "" : " error") * "\">" *
        chooser_html("page", prefix, value isa Model ? value : nothing, gettext("Choose a page"); target = target) * help_html(b) * errors_html(errors) * "</div>"
end
Juango.render_form(b::ImageChooserBlock, value, prefix; errors = nothing) =
    "<div class=\"block-field block-image" * (errors === nothing ? "" : " error") * "\">" *
        chooser_html("image", prefix, value isa Model ? value : nothing, gettext("Choose an image")) * help_html(b) * errors_html(errors) * "</div>"
Juango.render_form(b::DocumentChooserBlock, value, prefix; errors = nothing) =
    "<div class=\"block-field block-document" * (errors === nothing ? "" : " error") * "\">" *
        chooser_html("document", prefix, value isa Model ? value : nothing, gettext("Choose a document")) * help_html(b) * errors_html(errors) * "</div>"
Juango.render_form(b::StaticBlock, value, prefix; errors = nothing) =
    "<div class=\"block-static\">" * hesc(something(block_option(b, :admin_text), block_label(b))) * "</div>"

# Comments on blocks: each block of a StreamField (`contentpath`, Wagtail's content path: `body.<id>`, then a struct's
# children by name and a list's or stream's by id, `body.<id>.price`) has an add comment button, shown by the editor's
# script when the form has comments; a rich-text block's button comments on the passage selected in it.
"Whether a block is a rich text block (its comments may mark a passage)."
is_richtext_block(b) = b isa FieldBlock && b.kind === :richtext
"A block's add comment button (`path` its content path), hidden until the editor's script shows it."
block_comment_button(path, richtext::Bool) =
    "<button type=\"button\" class=\"button button-small button-secondary block-comment-button\" data-comment-add" *
    " data-contentpath=\"$(hesc(path))\"" * (richtext ? " data-comment-richtext" : "") * " title=\"$(hesc(gettext("Add comment")))\" hidden>💬</button>"
"""
A block's form with its content path (`cp`, nothing for none: no comment buttons), for the blocks holding others; any
other block's is its render_form.
"""
block_form_html(b::Block, value, prefix, cp; errors = nothing) = Juango.render_form(b, value, prefix; errors = errors)
child_path(cp, k) = cp === nothing || k === nothing ? nothing : cp * "." * string(k)

Juango.render_form(b::StructBlock, value, prefix; errors = nothing) = block_form_html(b, value, prefix, nothing; errors = errors)
# One child of a StructBlock's form: its label, comment button and form.
function struct_child_html(b::StructBlock, k, value, prefix, cp, errors)
    c = child_block(b, k)
    c === nothing && return ""
    v = value === nothing ? get_default(c) : get(value, k, get_default(c))
    ccp = child_path(cp, k)
    button = ccp === nothing || c isa Union{StructBlock,ListBlock,StreamBlock} ? "" : block_comment_button(ccp, is_richtext_block(c))
    "<div class=\"block-struct-field\" data-struct-child=\"" * hesc(k) * "\"><label for=\"" * hesc("$prefix-$k") * "\">" * hesc(block_label(c)) *
        (block_required(c) ? " <span class=\"required\">*</span>" : "") * "</label>" * button *
        block_form_html(c, v, "$prefix-$k", ccp; errors = child_error(errors, k)) * "</div>"
end
"Whether an error is in one of a BlockGroup's blocks (a collapsed group with one opens)."
group_has_errors(g::BlockGroup, errors) =
    errors isa BlockValidationError && any(n -> child_error(errors, n) !== nothing, block_group_names(g))
# A BlockGroup's items (block names or nested groups) in a StructBlock's form (Wagtail's BlockGroup in its StructBlock form).
function layout_items_html(io::IO, b::StructBlock, items, value, prefix, cp, errors)
    for x in items
        if x isa BlockGroup
            collapsed = starts_collapsed(x.classname) && !group_has_errors(x, errors)
            cls = join(filter(!=("collapsed"), split(x.classname)), " ")
            print(io, "<section class=\"block-group", isempty(cls) ? "" : " " * hesc(cls), collapsed ? " collapsed" : "", "\" data-block-group=\"",
                  hesc(block_group_clean_name(x)), "\"", x.label_format === nothing ? "" : " data-label-format=\"" * hesc(x.label_format) * "\"",
                  Juango.flatatt(x.attrs), "><div class=\"block-group-header\">", icon_html(x.icon; classname = "icon block-group-icon").s,
                  "<span class=\"block-group-heading\">", hesc(x.heading), "</span><span class=\"block-group-summary\" data-block-summary></span>",
                  "<button type=\"button\" class=\"block-group-toggle\" data-block-group-toggle aria-expanded=\"", collapsed ? "false" : "true",
                  "\" title=\"", hesc(gettext("Toggle section")), "\">", icon_html("arrow-down"; classname = "icon").s, "</button></div>")
            isempty(x.help_text) || print(io, "<p class=\"help\">", hesc(x.help_text), "</p>")
            print(io, "<div class=\"block-group-content\">")
            layout_items_html(io, b, x.children, value, prefix, cp, errors)
            isempty(x.settings) || settings_html(io, b, x.settings, value, prefix, cp, errors)
            print(io, "</div></section>")
        else
            print(io, struct_child_html(b, x, value, prefix, cp, errors))
        end
    end
end
# A BlockGroup's settings: behind a "Settings" toggle, shown when one has an error.
function settings_html(io::IO, b::StructBlock, items, value, prefix, cp, errors)
    open = errors isa BlockValidationError && any(n -> child_error(errors, n) !== nothing,
                                                  reduce(vcat, (x isa BlockGroup ? block_group_names(x) : String[x] for x in items); init = String[]))
    print(io, "<div class=\"block-settings\"><button type=\"button\" class=\"button button-small button-secondary block-settings-toggle\" data-block-settings-toggle aria-expanded=\"",
          open ? "true" : "false", "\">", icon_html("cog"; classname = "icon").s, hesc(gettext("Settings")), "</button>",
          "<div class=\"block-settings-content\" data-block-settings", open ? "" : " hidden", ">")
    layout_items_html(io, b, items, value, prefix, cp, errors)
    print(io, "</div></div>")
end
function block_form_html(b::StructBlock, value, prefix, cp; errors = nothing)
    io = IOBuffer()
    lf = block_option(b, :label_format)
    fc = block_option(b, :form_classname)
    print(io, "<div class=\"block-struct", fc === nothing ? "" : " " * hesc(fc), "\"", lf === nothing ? "" : " data-label-format=\"" * hesc(lf) * "\"",
          form_attrs_html(b), ">", errors_html(errors))
    layout = get_form_layout(b)
    ft = block_option(b, :form_template)
    if ft !== nothing
        # (Wagtail's form_template: the children's and settings' forms by name, `{{ children.title.render_form }}`)
        bound(items) = Dict{String,Any}(string(k) => Dict{String,Any}("render_form" => SafeString(struct_child_html(b, k, value, prefix, cp, errors)),
                                                                        "block" => child_block(b, k), "label" => block_label(child_block(b, k)),
                                                                        "value" => value === nothing ? nothing : get(value, k, nothing))
                                        for k in items if !(k isa BlockGroup) && child_block(b, k) !== nothing)
        ctx = Dict{String,Any}("children" => bound(layout.children), "settings" => bound(layout.settings), "prefix" => prefix,
                               "block_definition" => b, "help_text" => block_option(b, :help_text), "classname" => something(fc, "struct-block"),
                               "value" => value)
        print(io, string(render_to_string(string(ft), ctx)))
    else
        layout_items_html(io, b, layout.children, value, prefix, cp, errors)
        isempty(layout.settings) || settings_html(io, b, layout.settings, value, prefix, cp, errors)
    end
    print(io, "</div>")
    String(take!(io))
end
function Juango.render_form(b::ImageBlock, value, prefix; errors = nothing)
    Juango.render_form(b.struct_block, value === nothing ? nothing : image_to_struct_value(value), prefix; errors = errors)
end

"The hidden inputs and controls of a list's or stream's child at position `i` (from 0)."
# (`comment_path`: the child's content path, which takes comments: Wagtail's block comment button, shown by the editor's
# script when the form has comments; `richtext`: a rich text block's, commenting on its selected passage. `collapsed`:
# the child starts collapsed, its `summary` by its label; `icon`, its block's icon)
function sequence_child_html(prefix, i, label, type, id, inner; comment_path = nothing, richtext::Bool = false, collapsed::Bool = false,
                             summary = "", icon = nothing)
    "<div class=\"sequence-child" * (collapsed ? " collapsed" : "") * "\" data-index=\"$i\">" *
        (type === nothing ? "" : "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-type\" value=\"$(hesc(type))\">") *
        "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-deleted\" value=\"\">" *
        "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-order\" value=\"$i\">" *
        "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-id\" value=\"$(hesc(something(id, "")))\">" *
        "<div class=\"sequence-child-header\">" *
        "<button type=\"button\" class=\"sequence-toggle\" data-sequence-toggle aria-expanded=\"" * (collapsed ? "false" : "true") * "\" title=\"" *
        hesc(gettext("Toggle section")) * "\">" * icon_html("arrow-down"; classname = "icon").s * "</button>" *
        (icon === nothing ? "" : icon_html(string(icon); classname = "icon sequence-child-icon").s) *
        "<span class=\"sequence-child-label\">$(hesc(label))</span>" *
        "<span class=\"sequence-child-summary\" data-block-summary>" * hesc(summary) * "</span>" *
        "<span class=\"sequence-controls\"><button type=\"button\" class=\"button button-small sequence-up\" title=\"$(hesc(gettext("Move up")))\">↑</button>" *
        "<button type=\"button\" class=\"button button-small sequence-down\" title=\"$(hesc(gettext("Move down")))\">↓</button>" *
        "<button type=\"button\" class=\"button button-small sequence-duplicate\" title=\"$(hesc(gettext("Duplicate")))\">" * icon_html("copy"; classname = "icon").s * "</button>" *
        "<button type=\"button\" class=\"button button-small button-secondary sequence-delete\" title=\"$(hesc(gettext("Delete")))\">✕</button>" *
        (comment_path === nothing ? "" : block_comment_button(comment_path, richtext)) *
        "</span></div>" *
        "<div class=\"sequence-child-body\">" * inner * "</div>" * sequence_insert_html() * "</div>"
end
"The button between a stream's or list's children that inserts one there (Wagtail's insert button, \"+\")."
sequence_insert_html() = "<button type=\"button\" class=\"sequence-insert\" data-sequence-insert title=\"" * hesc(gettext("Insert a block")) * "\">" *
                         icon_html("plus"; classname = "icon").s * "</button>"
"Whether a stream's or list's children start collapsed (the block's `collapsed`, or the child block's own)."
child_collapsed(parent::Block, child::Block, err) =
    err === nothing && (block_option(parent, :collapsed, false) === true || block_option(child, :collapsed, false) === true)

Juango.render_form(b::ListBlock, value, prefix; errors = nothing) = block_form_html(b, value, prefix, nothing; errors = errors)
function block_form_html(b::ListBlock, value, prefix, cp; errors = nothing)
    l = value === nothing ? ListValue(b) : value isa ListValue ? value : normalize(b, value)
    io = IOBuffer()
    print(io, "<div class=\"block-list sequence\" data-prefix=\"", hesc(prefix), "\"", form_attrs_html(b), ">")
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "-count\" value=\"", length(l.children), "\" data-count>", errors_html(errors))
    print(io, sequence_insert_html(), "<div class=\"sequence-children\">")
    cb = b.child_block
    for (i, c) in enumerate(l.children)
        ccp = child_path(cp, c.id)
        err = child_error(errors, i)
        print(io, sequence_child_html(prefix, i - 1, block_label(cb), nothing, c.id,
                                      block_form_html(cb, c.value, "$prefix-$(i - 1)-value", ccp; errors = err);
                                      comment_path = ccp, richtext = is_richtext_block(cb), collapsed = child_collapsed(b, cb, err),
                                      summary = block_summary(cb, c.value), icon = block_option(cb, :icon)))
    end
    print(io, "</div>")
    print(io, "<template data-child-template=\"item\">",
          sequence_child_html("__PREFIX__", "__INDEX__", block_label(cb), nothing, nothing,
                              Juango.render_form(cb, get_default(cb), "__PREFIX__-__INDEX__-value"); icon = block_option(cb, :icon)), "</template>")
    print(io, "<div class=\"sequence-add\"><button type=\"button\" class=\"button button-small sequence-add-button\" data-type=\"item\">+ ",
          hesc(gettext("Add")), "</button></div></div>")
    String(take!(io))
end

# (a StreamField's own stream, named by its field: its content path is the field's name)
Juango.render_form(b::StreamBlock, value, prefix; errors = nothing) =
    block_form_html(b, value, prefix, occursin('-', prefix) ? nothing : prefix; errors = errors)
function block_form_html(b::StreamBlock, value, prefix, cp; errors = nothing)
    s = value === nothing ? StreamValue(b) : value isa StreamValue ? value : normalize(b, value)
    io = IOBuffer()
    print(io, "<div class=\"block-stream sequence\" data-prefix=\"", hesc(prefix), "\"", form_attrs_html(b), ">")
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "-count\" value=\"", length(s), "\" data-count>", errors_html(errors))
    print(io, sequence_insert_html(), "<div class=\"sequence-children\">")
    for (i, c) in enumerate(s)
        ccp = child_path(cp, c.id)
        err = child_error(errors, i)
        print(io, sequence_child_html(prefix, i - 1, block_label(c.block), block_type(c), c.id,
                                      block_form_html(c.block, c.value, "$prefix-$(i - 1)-value", ccp; errors = err);
                                      comment_path = ccp, richtext = is_richtext_block(c.block), collapsed = child_collapsed(b, c.block, err),
                                      summary = block_summary(c.block, c.value), icon = something(block_option(c.block, :icon), "placeholder")))
    end
    print(io, "</div>")
    for (k, c) in b.child_blocks
        print(io, "<template data-child-template=\"", hesc(k), "\">",
              sequence_child_html("__PREFIX__", "__INDEX__", block_label(c), k, nothing, Juango.render_form(c, get_default(c), "__PREFIX__-__INDEX__-value");
                                  icon = something(block_option(c, :icon), "placeholder")),
              "</template>")
    end
    # (the block picker: the "+ Add" button opens it, as each insert button does at its place)
    print(io, "<div class=\"sequence-add\"><button type=\"button\" class=\"button button-small sequence-picker-toggle\" data-block-picker-toggle aria-expanded=\"false\">+ ",
          hesc(gettext("Add")), "</button>", block_picker_html(b), "</div></div>")
    String(take!(io))
end

# --- the form fields' widgets ---------------------------------------------------------------------------------------

"""
    BlockWidget(block)

A StreamField's form widget (Wagtail's BlockWidget): the stream's form, read back as a `StreamValue`; the cleaning's
error (kept on the form's copy of the widget) shows at each block.
"""
mutable struct BlockWidget <: Juango.AbstractWidget
    base::Juango.Textarea
    block::Block
    error::Any
end
BlockWidget(b::Block) = BlockWidget(Juango.Textarea(), b, nothing)
# (a StreamValue already in the data is taken as it is: the v3 API's writes, as Wagtail's APIBlockWidget)
bw_native(data, name) = data isa AbstractDict && (v = get(data, name, nothing); v isa StreamValue) ? data[name] : nothing
function Juango.value_from_datadict(w::BlockWidget, data, files, name)
    v = bw_native(data, name)
    v === nothing || return v
    value_omitted_from_data(w.block, data, files, name) ? nothing : value_from_datadict(w.block, data, files, name)
end
Juango.value_omitted_from_data(w::BlockWidget, data, files, name) =
    bw_native(data, name) === nothing && value_omitted_from_data(w.block, data, files, name)
Juango.use_required_attribute(w::BlockWidget, initial) = false
Juango.id_for_label(w::BlockWidget, id, index...) = ""
Juango.render(w::BlockWidget, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing) =
    SafeString(Juango.render_form(w.block, value === nothing ? get_default(w.block) : value, name; errors = w.error))

"""
    RichTextArea(features = nothing)

A rich text field's form widget: the editor, whose HTML is stored as the cleaned rich text (`to_database_format`).
"""
struct RichTextArea <: Juango.AbstractWidget
    base::Juango.Textarea
    features::Union{Nothing,Vector{String}}
end
RichTextArea(features = nothing) = RichTextArea(Juango.Textarea(), features === nothing ? nothing : String[string(f) for f in features])
Juango.value_from_datadict(w::RichTextArea, data, files, name) =
    data_has(data, name) ? to_database_format(EditorHTMLConverter(w.features), data_str(data, name)) : nothing
Juango.use_required_attribute(w::RichTextArea, initial) = false
Juango.render(w::RichTextArea, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing) =
    SafeString(richtext_editor_html(name, value isa RichText ? value.source : something(value, ""), w.features))

# (a StreamField's form value: the widget's StreamValue, cleaned by its block; the error stays on the widget)
function Juango.kind_form_clean(::Val{:streamfield}, fld, raw)
    raw isa StreamValue || return Juango.NOTFOUND
    b = stream_block(fld)
    fld.widget isa BlockWidget && (fld.widget.error = nothing)
    try
        return Juango.clean(b, raw), nothing
    catch e
        e isa Union{ValidationError,AbstractBlockValidationError} || rethrow()
        fld.widget isa BlockWidget && (fld.widget.error = e)
        ms = messages_of(e)
        return nothing, isempty(ms) ? [gettext("Validation error in StreamBlock")] : ms
    end
end
