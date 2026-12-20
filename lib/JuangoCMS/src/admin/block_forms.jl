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
help_html(b::Block) = (h = block_option(b, :help_text); h === nothing || h == "" ? "" : "<p class=\"help\">" * hesc(h) * "</p>")

# render_form(block, value, prefix; errors = nothing) -> String: the block's form (Wagtail's block widget), its inputs
# named under `prefix`, showing `value` (and `errors`, the ValidationError or BlockValidationError cleaning it raised).
# (Juango's render_form, for a Form, has these methods for blocks.)

function Juango.render_form(b::FieldBlock, value, prefix; errors = nothing)
    io = IOBuffer()
    cls = "block-field block-" * string(b.kind) * (errors === nothing ? "" : " error")
    fc = block_option(b, :form_classname)
    fc === nothing || (cls *= " " * string(fc))
    print(io, "<div class=\"", hesc(cls), "\">")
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
function block_form_html(b::StructBlock, value, prefix, cp; errors = nothing)
    io = IOBuffer()
    print(io, "<div class=\"block-struct\">", errors_html(errors))
    for (k, c) in b.child_blocks
        v = value === nothing ? get_default(c) : get(value, k, get_default(c))
        ccp = child_path(cp, k)
        button = ccp === nothing || c isa Union{StructBlock,ListBlock,StreamBlock} ? "" : block_comment_button(ccp, is_richtext_block(c))
        print(io, "<div class=\"block-struct-field\"><label for=\"", hesc("$prefix-$k"), "\">", hesc(block_label(c)),
              block_required(c) ? " <span class=\"required\">*</span>" : "", "</label>", button,
              block_form_html(c, v, "$prefix-$k", ccp; errors = child_error(errors, k)), "</div>")
    end
    print(io, "</div>")
    String(take!(io))
end
function Juango.render_form(b::ImageBlock, value, prefix; errors = nothing)
    Juango.render_form(b.struct_block, value === nothing ? nothing : image_to_struct_value(value), prefix; errors = errors)
end

"The hidden inputs and controls of a list's or stream's child at position `i` (from 0)."
# (`comment_path`: the child's content path, which takes comments: Wagtail's block comment button, shown by the editor's
# script when the form has comments; `richtext`: a rich text block's, commenting on its selected passage)
function sequence_child_html(prefix, i, label, type, id, inner; comment_path = nothing, richtext::Bool = false)
    "<div class=\"sequence-child\" data-index=\"$i\">" *
        (type === nothing ? "" : "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-type\" value=\"$(hesc(type))\">") *
        "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-deleted\" value=\"\">" *
        "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-order\" value=\"$i\">" *
        "<input type=\"hidden\" name=\"$(hesc(prefix))-$i-id\" value=\"$(hesc(something(id, "")))\">" *
        "<div class=\"sequence-child-header\"><span class=\"sequence-child-label\">$(hesc(label))</span>" *
        "<span class=\"sequence-controls\"><button type=\"button\" class=\"button button-small sequence-up\" title=\"$(hesc(gettext("Move up")))\">↑</button>" *
        "<button type=\"button\" class=\"button button-small sequence-down\" title=\"$(hesc(gettext("Move down")))\">↓</button>" *
        "<button type=\"button\" class=\"button button-small button-secondary sequence-delete\" title=\"$(hesc(gettext("Delete")))\">✕</button>" *
        (comment_path === nothing ? "" : block_comment_button(comment_path, richtext)) *
        "</span></div>" *
        "<div class=\"sequence-child-body\">" * inner * "</div></div>"
end

Juango.render_form(b::ListBlock, value, prefix; errors = nothing) = block_form_html(b, value, prefix, nothing; errors = errors)
function block_form_html(b::ListBlock, value, prefix, cp; errors = nothing)
    l = value === nothing ? ListValue(b) : value isa ListValue ? value : normalize(b, value)
    io = IOBuffer()
    print(io, "<div class=\"block-list sequence\" data-prefix=\"", hesc(prefix), "\">")
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "-count\" value=\"", length(l.children), "\" data-count>", errors_html(errors))
    print(io, "<div class=\"sequence-children\">")
    for (i, c) in enumerate(l.children)
        ccp = child_path(cp, c.id)
        print(io, sequence_child_html(prefix, i - 1, block_label(b.child_block), nothing, c.id,
                                      block_form_html(b.child_block, c.value, "$prefix-$(i - 1)-value", ccp; errors = child_error(errors, i));
                                      comment_path = ccp, richtext = is_richtext_block(b.child_block)))
    end
    print(io, "</div>")
    print(io, "<template data-child-template=\"item\">",
          sequence_child_html("__PREFIX__", "__INDEX__", block_label(b.child_block), nothing, nothing,
                              Juango.render_form(b.child_block, get_default(b.child_block), "__PREFIX__-__INDEX__-value")), "</template>")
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
    print(io, "<div class=\"block-stream sequence\" data-prefix=\"", hesc(prefix), "\">")
    print(io, "<input type=\"hidden\" name=\"", hesc(prefix), "-count\" value=\"", length(s), "\" data-count>", errors_html(errors))
    print(io, "<div class=\"sequence-children\">")
    for (i, c) in enumerate(s)
        ccp = child_path(cp, c.id)
        print(io, sequence_child_html(prefix, i - 1, block_label(c.block), block_type(c), c.id,
                                      block_form_html(c.block, c.value, "$prefix-$(i - 1)-value", ccp; errors = child_error(errors, i));
                                      comment_path = ccp, richtext = is_richtext_block(c.block)))
    end
    print(io, "</div>")
    for (k, c) in b.child_blocks
        print(io, "<template data-child-template=\"", hesc(k), "\">",
              sequence_child_html("__PREFIX__", "__INDEX__", block_label(c), k, nothing, Juango.render_form(c, get_default(c), "__PREFIX__-__INDEX__-value")),
              "</template>")
    end
    print(io, "<div class=\"sequence-add\">")
    for (k, c) in b.child_blocks
        print(io, "<button type=\"button\" class=\"button button-small sequence-add-button\" data-type=\"", hesc(k), "\">+ ", hesc(block_label(c)), "</button> ")
    end
    print(io, "</div></div>")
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
