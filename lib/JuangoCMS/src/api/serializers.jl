# The REST API's serializers (Wagtail's wagtail.api.v2.serializers, images/api, documents/api): a serializer is made
# for each model and ?fields= (Wagtail makes a ModelSerializer class), and turns an object into an ordered dict with
# its id first, then its `meta` (type, detail_url, ...), then its other fields.

"""
A serializer field (Django REST framework's `Field`, as Wagtail's API uses them). Subtype it for a field of your own
and define `JuangoCMS.api_to_representation(f, value, view)` and, to read something other than the attribute of
the field's name (or `api_source(f)`), `JuangoCMS.api_get_attribute(f, instance, name, view)`; return `SKIP_FIELD`
from it to leave the field out. Give it to a model's field with `APIField(name; serializer = f)`.
"""
abstract type APISerializerField end

"What `api_get_attribute` returns to leave a field out of the representation (DRF's `SkipField`)."
struct SkipField end
const SKIP_FIELD = SkipField()

"The attribute a field reads (DRF's `source`): nothing for the field's own name."
api_source(f::APISerializerField) = hasfield(typeof(f), :source) ? getfield(f, :source) : nothing

"""
    api_attribute(obj, name)

An object's attribute for the API: a model field's value, a relation, else a computed attribute
(`Juango.tattr(obj, Val(:name))`, how models give properties); nothing for a missing one. `"a.b"` follows a path.
"""
function api_attribute(@nospecialize(obj), name::AbstractString)
    occursin('.', name) && return foldl((o, n) -> o === nothing ? nothing : api_attribute(o, String(n)), split(name, '.'); init = obj)
    s = Symbol(name)
    if obj isa Model
        (s === :pk || api_model_field(typeof(obj), name) !== nothing) && return getproperty(obj, s)
    elseif hasproperty(obj, s)
        return getproperty(obj, s)
    end
    v = Juango.tattr(obj, Val(s))
    v === Juango.NOTFOUND ? nothing : v
end

"""
    api_get_attribute(f, instance, name, view)

What the field shows of the object (DRF's `get_attribute`): by default the attribute `api_source(f)`, else `name`.
Nothing is shown as null without calling `api_to_representation`; `SKIP_FIELD` leaves the field out.
"""
api_get_attribute(f::APISerializerField, @nospecialize(instance), name, view) = api_attribute(instance, something(api_source(f), name))
"`api_to_representation(f, value, view)`: the value as JSON data (DRF's `to_representation`)."
api_to_representation(f::APISerializerField, @nospecialize(value), view) = api_json_value(value)

"A value as JSON data: dates and times as ISO 8601, models by primary key, collections element by element."
function api_json_value(@nospecialize(v))
    v === nothing && return nothing
    v isa Union{Bool,Number,AbstractString} && return v isa SafeString ? v.s : v
    v isa Dates.DateTime && return Juango.serial_datetime(v)
    v isa Dates.Date && return string(v)
    v isa Dates.Time && return Juango.time_string(v)
    v isa Model && return v.pk
    v isa AbstractDict && return Dict{String,Any}(string(k) => api_json_value(x) for (k, x) in v)
    v isa Union{AbstractVector,Tuple,AbstractSet} && return Any[api_json_value(x) for x in v]
    v isa Symbol && return string(v)
    string(v)
end

# --- the fields ---------------------------------------------------------------------------------------------------

"A model field's value (DRF's model field mapping): dates, times and datetimes as ISO 8601, as DRF's."
struct ModelValueField <: APISerializerField
    field::Juango.Field
end
api_get_attribute(f::ModelValueField, @nospecialize(instance), name, view) = getproperty(instance, f.field.name)
function api_to_representation(f::ModelValueField, @nospecialize(v), view)
    v isa Dates.DateTime && return Juango.serial_datetime(v)
    v isa Union{Bool,Number,AbstractString} && return v isa SafeString ? v.s : v
    Juango.serial_value(f.field, v)
end

"A property or anything else read-only (DRF's `ReadOnlyField`)."
struct ReadOnlyField <: APISerializerField
    source::Union{Nothing,String}
end
ReadOnlyField() = ReadOnlyField(nothing)

"The `type` meta field of an object (Wagtail's `TypeField`): `\"app_label.ModelName\"`."
struct TypeField <: APISerializerField end
api_get_attribute(::TypeField, @nospecialize(instance), name, view) = instance
function api_to_representation(::TypeField, @nospecialize(obj), view)
    name = api_type_name(typeof(obj))
    view === nothing || (view.seen_types[name] = typeof(obj))
    name
end
"`api_type_name(Model)`: how the API names a model (`\"app_label.ModelName\"`, Juango's model label)."
api_type_name(@nospecialize(T::Type)) = Juango.model_label(T)

"The `detail_url` meta field (Wagtail's `DetailUrlField`): the object's URL in its endpoint; left out without one."
struct DetailUrlField <: APISerializerField end
function api_get_attribute(::DetailUrlField, @nospecialize(instance), name, view)
    view === nothing && return SKIP_FIELD
    url = get_object_detail_url(view.router, view.request, typeof(instance), instance.pk)
    url === nothing ? SKIP_FIELD : url
end
api_to_representation(::DetailUrlField, url, view) = url

"The `html_url` meta field of a page (Wagtail's `PageHtmlUrlField`): its full URL, or null."
struct PageHtmlUrlField <: APISerializerField end
api_get_attribute(::PageHtmlUrlField, @nospecialize(instance), name, view) = instance
function api_to_representation(::PageHtmlUrlField, @nospecialize(page), view)
    try
        page_full_url(page)
    catch e
        e isa NoReverseMatch || rethrow()
        nothing
    end
end

"The `type` meta field of a page (Wagtail's `PageTypeField`): its specific type's, without loading it."
struct PageTypeField <: APISerializerField end
api_get_attribute(::PageTypeField, @nospecialize(instance), name, view) = instance
function api_to_representation(::PageTypeField, @nospecialize(page), view)
    C = specific_class(page)
    C === nothing && return nothing
    name = api_type_name(C)
    view === nothing || (view.seen_types[name] = C)
    name
end

"The `locale` meta field of a page (Wagtail's `PageLocaleField`): its language code."
struct PageLocaleField <: APISerializerField end
api_get_attribute(::PageLocaleField, @nospecialize(instance), name, view) = instance
api_to_representation(::PageLocaleField, @nospecialize(page), view) = page.locale.language_code

"A related object, as its endpoint's nested serializer shows it (Wagtail's `RelatedField`)."
struct RelatedField <: APISerializerField
    serializer::Any                  # an APISerializer
end
api_to_representation(f::RelatedField, @nospecialize(value), view) = to_representation(f.serializer, value, view)

"Related objects (a many-to-many or a reverse relation), each as `RelatedField` shows it (DRF's `ManyRelatedField`)."
struct ManyRelatedField <: APISerializerField
    serializer::Any
end
api_get_attribute(f::ManyRelatedField, @nospecialize(instance), name, view) = api_related_objects(instance, name)
api_to_representation(f::ManyRelatedField, objs, view) = Any[to_representation(f.serializer, o, view) for o in objs]

"The objects of a relation (`get_queryset` of a child relation's manager: those in memory or the database's)."
function api_related_objects(@nospecialize(instance), name)
    instance.pk === nothing && return Any[]
    m = getproperty(instance, Symbol(name))
    m isa DeferringRelatedManager && return collect(Any, Juango.get_queryset(m))
    collect(Any, m)
end

"""
The child objects of a child relation (Wagtail's `ChildRelationField`): part of the page's content, each shown with
all its fields by default.
"""
struct ChildRelationField <: APISerializerField
    serializer::Any
end
api_get_attribute(f::ChildRelationField, @nospecialize(instance), name, view) = api_related_objects(instance, name)
api_to_representation(f::ChildRelationField, objs, view) = Any[to_representation(f.serializer, o, view) for o in objs]

"The `parent` meta field of a page (Wagtail's `PageParentField`): its parent, when the API shows it (not the root)."
struct PageParentField <: APISerializerField end
function api_get_attribute(::PageParentField, @nospecialize(instance), name, view)
    parent = Juango.get_parent(instance)
    parent === nothing && return nothing
    view === nothing && return parent
    exists(filter(get_base_queryset(view), Q(id = parent.id))) ? parent : nothing
end
api_to_representation(::PageParentField, @nospecialize(value), view) = to_representation(page_summary_serializer(typeof(value)), value, view)

"The `alias_of` meta field of a page (Wagtail's `PageAliasOfField`): the page it's an alias of, or null."
struct PageAliasOfField <: APISerializerField end
api_get_attribute(::PageAliasOfField, @nospecialize(instance), name, view) = instance.alias_of
api_to_representation(::PageAliasOfField, @nospecialize(value), view) = to_representation(page_summary_serializer(typeof(value)), value, view)

page_summary_serializer(@nospecialize(T::Type)) =
    get_serializer_class(T, ["id", "type", "detail_url", "html_url", "title"]; meta_fields = ["type", "detail_url", "html_url"], base = PageSerializer)

"A StreamField's value (Wagtail's `StreamField` serializer field): its stream block's `get_api_representation`."
struct StreamFieldSerializer <: APISerializerField
    field::Juango.Field
end
api_get_attribute(f::StreamFieldSerializer, @nospecialize(instance), name, view) = getproperty(instance, f.field.name)
api_to_representation(f::StreamFieldSerializer, @nospecialize(value), view) =
    get_api_representation(stream_block(f.field), value; context = view)

"""
A rich text field (Wagtail's `RichTextFieldSerializer`): its stored HTML (`db_html`), or with `?rich_text_format=html`
(or `WAGTAILAPI_RICH_TEXT_FORMAT`) the HTML pages show (`expand_db_html`), with `db_markdown` or `markdown` as Markdown
(api/markdown.jl), by the field's features.
"""
struct RichTextFieldSerializer <: APISerializerField
    field::Juango.Field
end
api_get_attribute(f::RichTextFieldSerializer, @nospecialize(instance), name, view) = getproperty(instance, f.field.name)
function api_to_representation(f::RichTextFieldSerializer, @nospecialize(value), view)
    fmt = view === nothing ? resolve_rich_text_format(nothing) : view.rich_text_format
    # (the field's editor widget has its features: a field a model copied isn't in RICHTEXT_FEATURES, #446)
    w = f.field.widget
    serialize_rich_text(string(value), fmt; features = w isa RichTextArea ? w.features : get(RICHTEXT_FEATURES, f.field, nothing))
end

# (a RichTextBlock's value in a StreamField, in the request's format: Wagtail's RichTextBlock.get_api_representation)
function get_api_representation(b::FieldBlock, v; context = nothing)
    b.kind === :richtext || return get_prep_value(b, v)
    v === nothing && return nothing
    fmt = context isa APIView ? context.rich_text_format : resolve_rich_text_format(nothing)
    serialize_rich_text(string(get_prep_value(b, v)), fmt; features = block_option(b, :features))
end

"A TaggableManager's tags (Wagtail's `TagsField`): their names, sorted."
struct TagsField <: APISerializerField
    field::Juango.Field
end
api_get_attribute(f::TagsField, @nospecialize(instance), name, view) = instance
function api_to_representation(f::TagsField, @nospecialize(instance), view)
    instance.pk === nothing && return String[]
    cached = get(instance_cache(instance), :_cms_api_tags, nothing)     # (a listing's, `api_prefetch_field!`)
    cached === nothing || return cached::Vector{String}
    items = getproperty(instance, f.field.name)
    items isa ClusterTagManager && return tag_names(items)          # (a ClusterTaggableManager's: those in memory)
    String[string(n) for n in values_list(order_by(items, "tag__name"), "tag__name"; flat = true)]
end

"The `download_url` meta field of an image (Wagtail's `ImageDownloadUrlField`): its file's URL."
struct ImageDownloadUrlField <: APISerializerField end
api_get_attribute(::ImageDownloadUrlField, @nospecialize(instance), name, view) = instance
api_to_representation(::ImageDownloadUrlField, @nospecialize(image), view) = image.file.url

"The `download_url` meta field of a document (Wagtail's `DocumentDownloadUrlField`): its full URL."
struct DocumentDownloadUrlField <: APISerializerField end
api_get_attribute(::DocumentDownloadUrlField, @nospecialize(instance), name, view) = instance
api_to_representation(::DocumentDownloadUrlField, @nospecialize(doc), view) = get_full_url(view === nothing ? nothing : view.request, document_url(doc))

"""
    ImageRenditionField(filter_spec; preserve_svg = false, source = nothing)

A rendition of an image field (Wagtail's `ImageRenditionField`): `{"url", "full_url", "width", "height", "alt"}`, or
`{"error": "SourceImageIOError"}` when the image's file can't be read. `source` names the image field when the
APIField has a name of its own; `preserve_svg` keeps an SVG an SVG.

    APIField("feed_image_thumbnail"; serializer = ImageRenditionField("fill-300x300"; source = "feed_image"))
"""
struct ImageRenditionField <: APISerializerField
    filter_spec::String
    preserve_svg::Bool
    source::Union{Nothing,String}
end
ImageRenditionField(filter_spec; preserve_svg::Bool = false, source = nothing) =
    ImageRenditionField(string(filter_spec), preserve_svg, source === nothing ? nothing : string(source))
function api_to_representation(f::ImageRenditionField, @nospecialize(image), view)
    try
        spec = is_svg(image) && f.preserve_svg ? to_svg_safe_spec(f.filter_spec) : f.filter_spec
        r = get_rendition(image, spec)
        d = ODict{String,Any}()
        d["url"] = r.file.url
        d["full_url"] = rendition_full_url(r)
        d["width"] = r.width
        d["height"] = r.height
        d["alt"] = rendition_alt(r)
        d
    catch e
        e isa SourceImageIOError || rethrow()
        ODict{String,Any}("error" => "SourceImageIOError")
    end
end

# --- rich text formats (Wagtail's APIRichText) ----------------------------------------------------------------------

"""
The output formats of rich text (`?rich_text_format=`, Wagtail's `APIRichText` serializers): `db_html` (stored), `html` (as
pages show it), `db_markdown` (Markdown keeping `wagtail://` references) and `markdown` (Markdown with public URLs). Each
takes the stored HTML and the field's features.
"""
const RICH_TEXT_FORMATS = Dict{String,Function}(
    "db_html" => (s, features) -> s, "html" => (s, features) -> expand_db_html(s),
    "db_markdown" => (s, features) -> markdown_from_database_format(s; resolved = false, features = features),
    "markdown" => (s, features) -> markdown_from_database_format(s; resolved = true, features = features))
const RICH_TEXT_FORMAT_NAMES = ["db_html", "db_markdown", "html", "markdown"]      # (Wagtail's, for its messages)

"A bad `?rich_text_format=` or `WAGTAILAPI_RICH_TEXT_FORMAT` (Wagtail's `RichTextFormatError`)."
struct RichTextFormatError <: Exception
    msg::String
end
Base.showerror(io::IO, e::RichTextFormatError) = print(io, e.msg)

"""
    resolve_rich_text_format(raw) -> String

The rich text format of a request (Wagtail's `APIRichText.resolve_format`): `raw` (`?rich_text_format=`) when given,
checked, else `WAGTAILAPI_RICH_TEXT_FORMAT` (\"db_html\" by default).
"""
function resolve_rich_text_format(raw)
    raw === nothing && return string(get(settings, :WAGTAILAPI_RICH_TEXT_FORMAT, "db_html"))
    s = string(raw)
    s in RICH_TEXT_FORMAT_NAMES ||
        throw(RichTextFormatError("rich_text_format must be one of " * join(("'$n'" for n in RICH_TEXT_FORMAT_NAMES), ", ") * ", got '$s'"))
    s
end
"`serialize_rich_text(value, format; features = nothing)`: stored rich text in an output format (Wagtail's `APIRichText.serialize`)."
function serialize_rich_text(value::AbstractString, fmt::AbstractString; features = nothing)
    f = get(RICH_TEXT_FORMATS, fmt, nothing)
    f === nothing && throw(BadRequestError("rich_text_format '$fmt' is not supported"))
    string(f(value, features))
end
serialize_rich_text(::Nothing, fmt::AbstractString; features = nothing) = nothing

# --- rich text input (Wagtail's APIRichText.parse_input, convert_input) ---------------------------------------------------

"The input formats of rich text (Wagtail's `APIRichText._input_converters`): `db_html` and `db_markdown` (not `html` or `markdown`)."
const RICH_TEXT_INPUT_FORMAT_NAMES = ["db_html", "db_markdown"]

"""
    parse_rich_text_input(value) -> (format, content)

Rich text input as a format and its content (Wagtail's `APIRichText.parse_input`): a string is database HTML, a dict the
`{"format": ..., "content": ...}` envelope (`format` \"db_html\" by default). Anything else is a `RichTextFormatError`.
"""
function parse_rich_text_input(value)
    value isa AbstractString && return ("db_html", String(value))
    value isa AbstractDict || throw(RichTextFormatError("Rich text input must be a string or an object, got " * api_json_type_name(value)))
    fmt = get(value, "format", "db_html")
    content = get(value, "content", nothing)
    content isa AbstractString || throw(RichTextFormatError("Rich text input objects must provide a string 'content'"))
    fmt in RICH_TEXT_INPUT_FORMAT_NAMES ||
        throw(RichTextFormatError("Rich text input format must be one of " * join(("'$n'" for n in RICH_TEXT_INPUT_FORMAT_NAMES), ", ") *
                                  ", got '$fmt'"))
    (String(fmt), String(content))
end
api_json_type_name(v) = v isa AbstractVector ? "list" : v isa Bool ? "bool" : v isa Integer ? "int" : v isa Real ? "float" :
                        v === nothing ? "NoneType" : string(typeof(v))

"`sanitize_db_html(content; features = nothing)`: database HTML cleaned to the features, and its removals (Wagtail's `APIRichText.sanitize_db_html`)."
sanitize_db_html(content::AbstractString; features = nothing) = clean(DbHTMLConverter(features), content)

"""
`convert_db_markdown_input(content; features = nothing)`: Markdown as database HTML cleaned to the features, and the
removals (Wagtail's `APIRichText.convert_db_markdown_input`); a bad reference is a `RichTextFormatError`.
"""
function convert_db_markdown_input(content::AbstractString; features = nothing)
    html = try
        markdown_to_database_format(content)
    catch e
        e isa MarkdownParseError || rethrow()
        throw(RichTextFormatError("Invalid Markdown in rich text" * (e.line === nothing ? "" : " at line $(e.line)") * ": " * e.message))
    end
    sanitize_db_html(html; features = features)
end

"""
    convert_rich_text_input(value; features = nothing) -> (db_html, removals)

Rich text input of any shape `parse_rich_text_input` takes as database HTML cleaned to the field's `features`, with the
`RichTextRemoval`s (Wagtail's `APIRichText.convert_input`).
"""
function convert_rich_text_input(value; features = nothing)
    fmt, content = parse_rich_text_input(value)
    fmt == "db_markdown" ? convert_db_markdown_input(content; features = features) : sanitize_db_html(content; features = features)
end

# --- serializers ------------------------------------------------------------------------------------------------------

"""
The serializer families (Wagtail's base serializer classes): `BaseSerializer` (type and detail_url), `PageSerializer`
(pages' type, locale, html_url, parent, alias_of), `ImageSerializer` and `DocumentSerializer` (download_url). Subtype
one and define `declared_api_field(::Type{MySerializer}, name)` for fields of your own.
"""
abstract type BaseSerializer end
abstract type PageSerializer <: BaseSerializer end
abstract type ImageSerializer <: BaseSerializer end
abstract type DocumentSerializer <: BaseSerializer end

"`declared_api_field(Serializer, name)`: the field a serializer family declares for `name`, or nothing."
function declared_api_field(::Type{<:BaseSerializer}, name::AbstractString)
    name == "type" && return TypeField()
    name == "detail_url" && return DetailUrlField()
    nothing
end
function declared_api_field(::Type{<:PageSerializer}, name::AbstractString)
    name == "type" && return PageTypeField()
    name == "locale" && return PageLocaleField()
    name == "html_url" && return PageHtmlUrlField()
    name == "parent" && return PageParentField()
    name == "alias_of" && return PageAliasOfField()
    invoke(declared_api_field, Tuple{Type{<:BaseSerializer},AbstractString}, BaseSerializer, name)
end
declared_api_field(::Type{<:ImageSerializer}, name::AbstractString) =
    name == "download_url" ? ImageDownloadUrlField() : invoke(declared_api_field, Tuple{Type{<:BaseSerializer},AbstractString}, BaseSerializer, name)
declared_api_field(::Type{<:DocumentSerializer}, name::AbstractString) =
    name == "download_url" ? DocumentDownloadUrlField() : invoke(declared_api_field, Tuple{Type{<:BaseSerializer},AbstractString}, BaseSerializer, name)

"""
A serializer for one model and set of fields (the ModelSerializer class Wagtail's `get_serializer_class` makes): the
fields in order, those of them in `meta`, and each one's serializer field.
"""
struct APISerializer
    model::Type
    base::Type
    field_names::Vector{String}
    meta_fields::Vector{String}
    fields::Vector{Pair{String,Any}}         # name => APISerializerField
end

"""
    get_serializer_class(model, field_names; meta_fields, field_serializer_overrides = Dict(), child_serializer_classes = Dict(), base = BaseSerializer)

A serializer (Wagtail's `get_serializer_class`): the model's fields `field_names`, those in `meta_fields` shown in
`meta`; a field's serializer field from `field_serializer_overrides`, else the family's declared fields (`base`), else
from the model: relations through `child_serializer_classes`' serializers.
"""
Base.@nospecializeinfer function get_serializer_class(@nospecialize(model::Type), field_names; meta_fields = String[],
                                                      field_serializer_overrides = Dict{String,Any}(),
                                                      child_serializer_classes = Dict{String,Any}(), @nospecialize(base::Type = BaseSerializer))
    fields = Pair{String,Any}[]
    for n in field_names
        name = string(n)
        f = get(field_serializer_overrides, name, nothing)
        f === nothing && (f = declared_api_field(base, name))
        f === nothing && (f = build_api_field(base, model, name, child_serializer_classes))
        push!(fields, name => f)
    end
    APISerializer(model, base, String[string(n) for n in field_names], String[string(n) for n in meta_fields], fields)
end

"The serializer field of a model's field, relation or property (DRF's `build_field`, with Wagtail's mapping)."
Base.@nospecializeinfer function build_api_field(@nospecialize(base::Type), @nospecialize(model::Type), name::String, child_serializers)
    name == "pk" && return ReadOnlyField("pk")
    mf = api_model_field(model, name)
    mf === nothing && return ReadOnlyField()
    kind, x = mf
    kind === :pk && return ReadOnlyField("pk")
    child = get(child_serializers, name, nothing)
    if kind === :field
        f = x::Juango.Field
        if f.kind in (:fk, :o2o)
            return child === nothing ? ModelValueField(f) : RelatedField(child)
        end
        f.kind === :streamfield && return StreamFieldSerializer(f)
        f.widget isa RichTextArea && return RichTextFieldSerializer(f)
        return ModelValueField(f)
    elseif kind === :tags
        return TagsField(x)
    elseif kind === :child
        # (Wagtail's PageSerializer makes child relations ChildRelationFields; other serializers list them as related objects)
        child === nothing && return ReadOnlyField()
        return base <: PageSerializer ? ChildRelationField(child) : ManyRelatedField(child)
    else                                          # (:m2m, :reverse)
        child === nothing && return ReadOnlyField()
        return ManyRelatedField(child)
    end
end

"""
    to_representation(serializer, instance, view) -> ODict

The object as the API shows it (Wagtail's `BaseSerializer.to_representation`): `id` first, then `meta` (the meta
fields shown), then the other fields in order. A field whose attribute is nothing is null.
"""
function to_representation(s::APISerializer, @nospecialize(instance), view)
    data = ODict{String,Any}()
    core = Pair{String,Any}[p for p in s.fields if !(p.first in s.meta_fields)]
    any(p -> p.first == "id", core) && (data["id"] = nothing)
    meta = ODict{String,Any}()
    for (name, f) in s.fields
        name in s.meta_fields || continue
        a = api_get_attribute(f, instance, name, view)
        a === SKIP_FIELD && continue
        meta[name] = a === nothing ? nothing : api_to_representation(f, a, view)
    end
    isempty(meta) || (data["meta"] = meta)
    for (name, f) in core
        obj = name == "admin_display_title" && is_page(instance) ? specific(instance) : instance
        a = api_get_attribute(f, obj, name, view)
        a === SKIP_FIELD && continue
        data[name] = a === nothing ? nothing : api_to_representation(f, a, view)
    end
    data
end

# --- a listing's objects, loaded together (no query per object) --------------------------------------------------------

"""
    api_prefetch!(serializer, items, view) -> items

Load what the serializer's fields need for a page of a listing in a few queries, so showing each object needs none
(the pages' locales, their statuses, the renditions shown, ...): each field's `api_prefetch_field!(f, name, items,
view)`, which a field of your own can define too.
"""
function api_prefetch!(s::APISerializer, items::AbstractVector, view)
    isempty(items) && return items
    for (name, f) in s.fields
        api_prefetch_field!(f, name, items, view)
    end
    items
end
"`api_prefetch_field!(f, name, items, view)`: load what the field shows of the items, together (nothing by default)."
api_prefetch_field!(f::APISerializerField, name, items, view) = nothing

"Prefetch a relation onto objects of one or more models (`prefetch_related_objects` for each model's)."
function api_prefetch_related!(items, lookup)
    for T in unique(typeof.(items))
        T <: Model || continue
        Juango.prefetch_related_objects(Any[o for o in items if typeof(o) === T], lookup)
    end
    items
end
api_prefetch_field!(::PageLocaleField, name, items, view) = (all(is_page, items) && api_prefetch_related!(items, :locale); nothing)
api_prefetch_field!(f::RelatedField, name, items, view) =
    (all(o -> o isa Model && api_model_field(typeof(o), name) !== nothing, items) && api_prefetch_related!(items, Symbol(name)); nothing)

"""
A listing's tags (taggit's, through TaggitItem, a generic through model or one of the model's own), in one query a type:
their names, sorted, kept on each object for `TagsField`.
"""
function api_prefetch_field!(f::TagsField, name, items, view)
    g = f.field
    Juango.is_taggit_manager(g) || return nothing
    Th = Juango.related_model(g)
    direct = Juango.grel_is_direct(g)
    for T in unique(typeof.(items))
        T <: Model || continue
        objs = Any[o for o in items if typeof(o) === T && o.pk !== nothing]
        isempty(objs) && continue
        names = Dict{String,Vector{String}}(string(o.pk) => String[] for o in objs)
        key = Juango.grel_key_attr(Th, g)
        ks = Any[o.pk for o in objs]
        textkey = !direct && Juango.getfield_meta(Th, key).kind in Juango.STRING_KINDS     # (an object id that is text)
        q = direct ? Q(Symbol(key, "__in") => ks) :
            Q(content_type_id__in = descendant_content_type_ids(T)) & Q(Symbol(key, "__in") => Any[textkey ? string(k) : k for k in ks])
        for (oid, n) in values_list(order_by(filter(objects(Th), q), "tag__name"), string(key), "tag__name")
            v = get(names, string(oid), nothing)
            v === nothing || push!(v, string(n))
        end
        for o in objs
            instance_cache(o)[:_cms_api_tags] = names[string(o.pk)]
        end
    end
    nothing
end

"Prefetch the images' renditions of a filter spec (and its SVG-safe one) onto them, for `get_rendition`."
function api_prefetch_renditions!(images, spec::AbstractString)
    imgs = Any[i for i in unique(images) if i isa AbstractImage && i.pk !== nothing]
    isempty(imgs) && return
    specs = unique([String(spec), to_svg_safe_spec(spec)])
    for T in unique(typeof.(imgs))
        Juango.prefetch_related_objects(Any[i for i in imgs if typeof(i) === T],
                                        Juango.Prefetch(:renditions; queryset = filter(objects(rendition_model(T)); filter_spec__in = specs),
                                                        to_attr = :prefetched_renditions))
    end
end
function api_prefetch_field!(f::ImageRenditionField, name, items, view)
    src = something(f.source, name)
    if all(o -> o isa AbstractImage, items) && f.source === nothing
        api_prefetch_renditions!(items, f.filter_spec)
    elseif !occursin('.', src) && all(o -> o isa Model && api_model_field(typeof(o), src) !== nothing, items)
        api_prefetch_related!(items, Symbol(src))
        api_prefetch_renditions!(Any[x for x in (api_attribute(o, src) for o in items) if x !== nothing], f.filter_spec)
    end
    nothing
end
