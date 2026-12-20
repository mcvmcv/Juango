# --- image blocks (Wagtail's wagtail.images.blocks) and rich text images (wagtail.images.rich_text, formats) ---------

"""
    ImageChooserBlock(; required = true, kw...)

An image from the library: stored as its id, the value is the image (of the image model), or nothing when it's gone.
`render_basic` shows its original rendition.
"""
struct ImageChooserBlock <: Block
    meta::BlockMeta
end
ImageChooserBlock(; required = true, kw...) = ImageChooserBlock(BlockMeta((; required, icon = "image", kw...)))
chooser_model(b::ImageChooserBlock) = get_image_model()
function to_python(b::ImageChooserBlock, v)
    v === nothing && return nothing
    v isa Model && return v
    id = v isa Integer ? v : tryparse(Int, string(v))
    id === nothing ? nothing : first(filter(objects(chooser_model(b)); id = id))
end
function bulk_to_python(b::ImageChooserBlock, vs)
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
        p !== nothing && i in seen && (p = copy(p))          # (one image twice: distinct objects, for their alt text)
        i === nothing || push!(seen, i)
        push!(out, p)
    end
    out
end
get_prep_value(b::ImageChooserBlock, v) = v === nothing ? nothing : v isa Model ? v.id : v
normalize(b::ImageChooserBlock, v) = v isa Model || v === nothing ? v : to_python(b, v)
function Juango.clean(b::ImageChooserBlock, v)
    img = normalize(b, v)
    if img === nothing
        block_required(b) && !is_deferred_validation() && throw(ValidationError(gettext("This field is required."); code = "required"))
        return nothing
    end
    img
end
render_basic(b::ImageChooserBlock, v; context = nothing) =
    v === nothing ? "" : img_tag(get_rendition_or_not_found(v, "original"))
"The objects a value refers to, as `(model, id string, model path, content path)` (Wagtail's extract_references)."
extract_references(b::ImageChooserBlock, v) = v === nothing ? Any[] : Any[(chooser_model(b), string(v.id), "", "")]

"""
    ImageBlock(; required = true, kw...)

An image with alt text (Wagtail's ImageBlock): stored as `{"image": id, "alt_text": …, "decorative": …}`, the value
is the image itself, carrying `contextual_alt_text` and `decorative` (so it works where an `ImageChooserBlock`'s value
did). An image needs alt text unless it's marked decorative. Rendered with `cms/widgets/image.html`.
"""
struct ImageBlock <: Block
    struct_block::StructBlock
    meta::BlockMeta
end
function ImageBlock(; required = true, kw...)
    sb = StructBlock(["image" => ImageChooserBlock(; required),
                      "decorative" => BooleanBlock(; default = false, required = false, label = "Image is decorative"),
                      "alt_text" => CharBlock(; required = false, label = "Alt text")])
    ImageBlock(sb, BlockMeta((; icon = "image", template = "cms/widgets/image.html", required, kw...)))
end
child_block(b::ImageBlock, name) = child_block(b.struct_block, name)

function struct_value_to_image(sv)
    img = get(sv, "image", nothing)
    decorative = get(sv, "decorative", false)
    if img !== nothing
        img.contextual_alt_text = decorative === true ? "" : get(sv, "alt_text", nothing)
        img.decorative = decorative
    end
    img
end
image_to_struct_value(img) = Dict{String,Any}("image" => img, "alt_text" => img === nothing ? nothing : img.contextual_alt_text,
                                              "decorative" => img === nothing ? nothing : img.decorative)

function to_python(b::ImageBlock, v)
    if v === nothing || v isa Integer
        img = to_python(child_block(b.struct_block, "image"), v)
        return struct_value_to_image(Dict{String,Any}("image" => img, "decorative" => false,
                                                      "alt_text" => img === nothing ? "" : default_alt_text(img)))
    end
    struct_value_to_image(to_python(b.struct_block, v))
end
function bulk_to_python(b::ImageBlock, vs)
    vs = collect(Any, vs)
    if !isempty(vs) && all(v -> v === nothing || v isa Integer, vs)
        imgs = bulk_to_python(child_block(b.struct_block, "image"), vs)
        return Any[struct_value_to_image(Dict{String,Any}("image" => img, "decorative" => false,
                                                          "alt_text" => img === nothing ? "" : default_alt_text(img))) for img in imgs]
    end
    Any[struct_value_to_image(sv) for sv in bulk_to_python(b.struct_block, vs)]
end
get_prep_value(b::ImageBlock, v) = Dict{String,Any}("image" => get_prep_value(child_block(b.struct_block, "image"), v),
                                                    "alt_text" => v === nothing ? nothing : v.contextual_alt_text,
                                                    "decorative" => v === nothing ? nothing : v.decorative)
normalize(b::ImageBlock, v) = v === nothing || v isa AbstractImage ? v : struct_value_to_image(normalize(b.struct_block, v))
get_default(b::ImageBlock) = nothing
function Juango.clean(b::ImageBlock, v)
    try
        Juango.clean(child_block(b.struct_block, "image"), v)
    catch e
        e isa ValidationError || rethrow()
        throw(BlockValidationError(; block_errors = Dict{Any,Any}("image" => e)))
    end
    if v !== nothing && !is_deferred_validation() && isempty(something(v.contextual_alt_text, "")) && v.decorative !== true
        throw(BlockValidationError(; block_errors = Dict{Any,Any}("alt_text" => ValidationError(
            gettext("Please add some alt text for your image or mark it as decorative")))))
    end
    v
end
function get_searchable_content(b::ImageBlock, v)
    (block_option(b, :search_index, true) && v !== nothing) || return String[]
    get_searchable_content(child_block(b.struct_block, "alt_text"), v.contextual_alt_text)
end
get_api_representation(b::ImageBlock, v; context = nothing) =
    get_api_representation(b.struct_block, image_to_struct_value(v); context = context)
render_basic(b::ImageBlock, v; context = nothing) = render_basic(child_block(b.struct_block, "image"), v; context = context)
extract_references(b::ImageBlock, v) = extract_references(child_block(b.struct_block, "image"), v)


# --- rich text: <embed embedtype="image" id="1" format="left" alt="…"/> --------------------------------------------

"""
    AbstractImageFormat

A rich text image format (Wagtail's `Format`, to subclass): a type of your own with the fields `name`, `label`,
`classname` and `filter_spec` whose `image_to_html(f, img, alt_text, extra = nothing)` gives other HTML, as Wagtail's
subclasses overriding `image_to_html`:

    struct CaptionedFormat <: AbstractImageFormat
        name::String; label::String; classname::Union{Nothing,String}; filter_spec::String
    end
    JuangoCMS.image_to_html(f::CaptionedFormat, img, alt_text, extra = nothing) =
        "<figure>" * default_image_to_html(f, img, alt_text, extra) * "<figcaption>" * Juango.escape_html(alt_text) * "</figcaption></figure>"
    register_image_format!(CaptionedFormat("captioned", "Captioned", "richtext-image", "width-600"))

`image_to_editor_html` (what the editor shows) is `image_to_html` with `editor_attributes`.
"""
abstract type AbstractImageFormat end
"""
    ImageFormat(name, label, classname, filter_spec)

How an image embedded in rich text is shown: a rendition by `filter_spec` with the class `classname`. Wagtail's
`fullwidth` (width-800), `left` and `right` (width-500) are registered; add more with `register_image_format!`.
"""
struct ImageFormat <: AbstractImageFormat
    name::String
    label::String
    classname::Union{Nothing,String}
    filter_spec::String
end
Base.show(io::IO, f::ImageFormat) = print(io, "Format(\"", f.name, "\", \"", f.label, "\", ", repr(f.classname), ", \"", f.filter_spec, "\")")

"The attributes an image gets inside the rich text editor."
editor_attributes(f::AbstractImageFormat, img, alt_text) =
    ODict{String,Any}("data-embedtype" => "image", "data-id" => img.id, "data-format" => f.name, "data-alt" => alt_text)

"The `<img>` of an image in this format (a format type's own method may give other HTML: `default_image_to_html` is this)."
image_to_html(f::AbstractImageFormat, img, alt_text, extra = nothing) = default_image_to_html(f, img, alt_text, extra)
"An image's `<img>`: a rendition by the format's `filter_spec`, with its `classname` and the alt text (Wagtail's `Format.image_to_html`)."
function default_image_to_html(f::AbstractImageFormat, img, alt_text, extra = nothing)
    attrs = extra === nothing ? ODict{String,Any}() : ODict{String,Any}((string(k) => v for (k, v) in extra)...)
    r = get_rendition_or_not_found(img, f.filter_spec)
    attrs["alt"] = alt_text
    isempty(something(f.classname, "")) || (attrs["class"] = f.classname)
    img_tag(r, attrs).s
end
image_to_editor_html(f::AbstractImageFormat, img, alt_text) = image_to_html(f, img, alt_text, editor_attributes(f, img, alt_text))

const IMAGE_FORMATS = AbstractImageFormat[]
"Add an image format for rich text (an existing name is a `KeyError`)."
function register_image_format!(f::AbstractImageFormat)
    any(x -> x.name == f.name, IMAGE_FORMATS) && throw(KeyError("Image format '$(f.name)' is already registered"))
    push!(IMAGE_FORMATS, f)
    nothing
end
"Remove an image format (by name or format)."
function unregister_image_format!(name)
    n = name isa AbstractImageFormat ? name.name : string(name)
    i = findfirst(x -> x.name == n, IMAGE_FORMATS)
    i === nothing && throw(KeyError("Image format '$n' is not registered"))
    deleteat!(IMAGE_FORMATS, i)
    nothing
end
get_image_formats() = IMAGE_FORMATS
function get_image_format(name)
    i = findfirst(x -> x.name == string(name), IMAGE_FORMATS)
    i === nothing && throw(KeyError(name))
    IMAGE_FORMATS[i]
end
function register_default_image_formats!()
    empty!(IMAGE_FORMATS)
    register_image_format!(ImageFormat("fullwidth", "Full width", "richtext-image full-width", "width-800"))
    register_image_format!(ImageFormat("left", "Left-aligned", "richtext-image left", "width-500"))
    register_image_format!(ImageFormat("right", "Right-aligned", "richtext-image right", "width-500"))
end

"The rich text embed handler for images: fetches the images together and renders each in its format."
function image_embed_handler(attrs_list)
    M = get_image_model()
    ids = [tryparse(Int, get(a, "id", "")) for a in attrs_list]
    wanted = unique!(Int[i for i in ids if i !== nothing])
    found = Dict{Int,Any}()
    isempty(wanted) || for img in filter(objects(M); id__in = wanted)
        found[img.id] = img
    end
    map(zip(attrs_list, ids)) do (attrs, id)
        img = id === nothing ? nothing : get(found, id, nothing)
        img === nothing && return "<img alt=\"\">"
        image_to_html(get_image_format(get(attrs, "format", "")), img, get(attrs, "alt", ""))
    end
end
