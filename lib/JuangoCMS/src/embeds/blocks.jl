# EmbedBlock (Wagtail's wagtail.embeds.blocks): a StreamField block holding a media URL, shown as its embed.

"""
    EmbedValue(url, max_width = nothing, max_height = nothing)

An EmbedBlock's value (Wagtail's EmbedValue): the URL, shown in a template as its embed's HTML (`embed_to_frontend_html`,
found once and kept). It isn't an `Embed`, so `{% embed value.url 500 %}` doesn't find the embed at another width first.
"""
mutable struct EmbedValue
    url::String
    max_width::Any
    max_height::Any
    found_html::Union{Nothing,String}
end
EmbedValue(url, max_width = nothing, max_height = nothing) = EmbedValue(string(url), max_width, max_height, nothing)
"The embed's HTML as the site shows it, \"\" when it can't be found (Wagtail's `EmbedValue.html`)."
function embed_value_html(v::EmbedValue)
    v.found_html === nothing && (v.found_html = string(embed_to_frontend_html(v.url; max_width = v.max_width, max_height = v.max_height)))
    v.found_html
end
Juango.__html__(v::EmbedValue) = embed_value_html(v)
Base.print(io::IO, v::EmbedValue) = print(io, embed_value_html(v))
Base.show(io::IO, v::EmbedValue) = print(io, "EmbedValue(", repr(v.url), ")")
Base.:(==)(a::EmbedValue, b::EmbedValue) = a.url == b.url && a.max_width == b.max_width && a.max_height == b.max_height
Base.hash(v::EmbedValue, h::UInt) = hash(v.url, hash(:EmbedValue, h))
Juango.tattr(v::EmbedValue, ::Val{:html}) = SafeString(embed_value_html(v))

"""
    EmbedBlock(; required = true, max_width = nothing, max_height = nothing, kw...)

A media URL (a YouTube video, a tweet...) shown as its embed (Wagtail's EmbedBlock, a URLBlock): stored as the URL, its
value an `EmbedValue` (or `nothing`). `max_width` and `max_height` are the sizes the embed is asked for. A URL no
finder gets isn't valid ("Cannot find an embed for this URL."). It needs the "cmsembeds" app.
"""
struct EmbedBlock <: Block
    url_block::FieldBlock
    meta::BlockMeta
end
function EmbedBlock(; required = true, help_text = nothing, max_length = nothing, min_length = nothing, validators = (), kw...)
    u = URLBlock(; required, help_text, max_length, min_length, validators)
    EmbedBlock(u, BlockMeta((; icon = "media", required, help_text, kw...)))
end
embed_value_of(b::EmbedBlock, url) = EmbedValue(url, block_option(b, :max_width), block_option(b, :max_height))
function get_default(b::EmbedBlock)
    d = block_option(b, :default)
    d isa Function && (d = d())
    (d === nothing || d == "") && return nothing
    d isa EmbedValue ? d : embed_value_of(b, d)
end
to_python(b::EmbedBlock, v) = v isa EmbedValue ? v : (v === nothing || v == "") ? nothing : embed_value_of(b, v)
get_prep_value(b::EmbedBlock, v) = v === nothing ? "" : v isa EmbedValue ? v.url : string(v)
normalize(b::EmbedBlock, v) = v isa EmbedValue ? (isempty(v.url) ? nothing : v) : (v === nothing || v == "") ? nothing : EmbedValue(v)
block_required(b::EmbedBlock) = block_required(b.url_block)
function Juango.clean(b::EmbedBlock, v)
    v isa EmbedValue && isempty(embed_value_html(v)) && throw(ValidationError(gettext("Cannot find an embed for this URL.")))
    url = Juango.clean(b.url_block, v isa EmbedValue ? v.url : v)
    url === nothing || url == "" ? nothing : v isa EmbedValue ? v : embed_value_of(b, url)
end
render_basic(b::EmbedBlock, v; context = nothing) = v === nothing ? "" : SafeString(embed_value_html(v))
"The value as the form shows it, a URL (Wagtail's `value_for_form`), and the form's URL as the value (`value_from_form`)."
embed_value_for_form(v) = v === nothing ? "" : v isa EmbedValue ? v.url : string(v)
embed_value_from_form(b::EmbedBlock, s) = (s === nothing || s == "") ? nothing : embed_value_of(b, s)

# (the editor's form: the URL block's input)
value_from_datadict(b::EmbedBlock, data, files, prefix) = embed_value_from_form(b, value_from_datadict(b.url_block, data, files, prefix))
value_omitted_from_data(b::EmbedBlock, data, files, prefix) = value_omitted_from_data(b.url_block, data, files, prefix)
function Juango.render_form(b::EmbedBlock, value, prefix; errors = nothing)
    html = Juango.render_form(b.url_block, embed_value_for_form(value), prefix; errors = errors)
    replace(html, "block-field block-url" => "block-field block-embed"; count = 1)
end
