# Block previews (Wagtail's StreamFieldBlockPreview, `wagtailadmin_block_preview`): a block definition rendered with its
# preview value, as a page of its own, which the block picker shows in an iframe. The block is found by its definition id
# (`block_definition_id`, admin/block_forms.jl), `?id=`.

const FIELD_BLOCK_CLASS_NAMES = Dict{Symbol,String}(
    :char => "CharBlock", :text => "TextBlock", :blockquote => "BlockQuoteBlock", :email => "EmailBlock", :integer => "IntegerBlock",
    :float => "FloatBlock", :decimal => "DecimalBlock", :regex => "RegexBlock", :url => "URLBlock", :boolean => "BooleanBlock",
    :date => "DateBlock", :time => "TimeBlock", :datetime => "DateTimeBlock", :choice => "ChoiceBlock",
    :multiplechoice => "MultipleChoiceBlock", :richtext => "RichTextBlock", :rawhtml => "RawHTMLBlock")
"A block's class, as Wagtail names it (\"CharBlock\" for a FieldBlock of kind `:char`)."
block_class_name(b::Block) = string(nameof(typeof(b)))
block_class_name(b::FieldBlock) = get(FIELD_BLOCK_CLASS_NAMES, b.kind, "FieldBlock")

"""
    block_preview_view(request)

A block's preview page (`cmsadmin:block_preview`, `?id=<definition id>`; a 404 for an unknown one): the block's
`block_preview_value` rendered with its `block_preview_template` and `block_preview_context`. The context has `request`,
`block_def`, `block_class` (its type's name), `bound_block`, `value` and `page_title` (\"Preview for <label>
(<class>)\").
"""
function block_preview_view(req::Request)
    b = block_definition(get(req.GET, "id", ""))
    b === nothing && throw(Http404("No block definition with this id"))
    value = block_preview_value(b)
    label = block_label(b)
    ctx = Dict{String,Any}("request" => req, "block_def" => b, "block_def_name" => block_name(b), "block_class" => block_class_name(b),
                           "bound_block" => BoundBlock(b, value), "value" => value,
                           "page_title" => Juango.interpolate(gettext("Preview for %(label)s (%(type)s)"),
                                                              Dict("label" => isempty(label) ? block_class_name(b) : label, "type" => block_class_name(b))))
    template = block_preview_template(b, value, ctx)
    render(req, template, block_preview_context(b, value, ctx))
end
