# --- the image library: collections, images and renditions (Wagtail's wagtail.images.models) -----------------------
#
#     img = create(Image; title = "Kitten", file = UploadedFile("kitten.jpg", bytes))   # width and height filled in
#     r = get_rendition(img, "fill-300x200")       # made once, then found in the cache or the database
#     r.url, r.width, r.height, r.img_tag           # (in templates: {% image img fill-300x200 %})
#
# A project's own image model is `@model struct MyImage <: AbstractImage` with its rendition model,
# `@model struct MyRendition <: AbstractRendition` with `image = ForeignKey(MyImage; related_name = :renditions)`, and
# `WAGTAILIMAGES_IMAGE_MODEL = MyImage` in the settings.

"""
A group of images (and other media): a tree, with one root. Every image is in one (Wagtail's `Collection`).
"""
@model struct Collection <: MPNode
    name = CharField(max_length = 255, verbose_name = "name")
    Meta(table = "cms_collection", app_label = "cms", verbose_name = "collection", verbose_name_plural = "collections")
end
Base.show(io::IO, c::Collection) = print(io, c.name)

"The root collection's id: the default collection of an image."
get_root_collection_id() = (r = Juango.get_first_root_node(Collection); r === nothing ? nothing : r.id)

"The source image's file couldn't be read (it's missing from storage, say)."
struct SourceImageIOError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SourceImageIOError) = print(io, "SourceImageIOError: ", e.msg)

"""
    image_upload_to(image, filename)

Where an image's file is stored: `original_images/<name>`, the name made ASCII and short enough for the 100-character
column. Define `get_upload_to(::MyImage, filename)` to change it.
"""
image_upload_to(obj, filename) = get_upload_to(obj, filename)
rendition_upload_to(obj, filename) = get_upload_to(obj, filename)

"The storage renditions are kept in: the `WAGTAILIMAGES_RENDITION_STORAGE` setting (a Storage or the name of one in `STORAGES`), else the default."
function get_rendition_storage()
    s = get(Juango.settings, :WAGTAILIMAGES_RENDITION_STORAGE, nothing)
    s === nothing && return Juango.default_storage()
    s isa Juango.Storage && return s
    try
        return Juango.storages(string(s))
    catch e
        e isa ImproperlyConfigured || rethrow()
        throw(ImproperlyConfigured("WAGTAILIMAGES_RENDITION_STORAGE must be either a Storage or the name of one in STORAGES."))
    end
end

"""
The fields every image model has (Wagtail's `AbstractImage`): title, the file (with its width and height), a
description, who uploaded it and when, its collection and tags, a focal point, and the file's size and SHA-1 hash.
"""
@abstract_model struct AbstractImage
    title = CharField(max_length = 255, verbose_name = "title")
    file = ImageField(verbose_name = "file", upload_to = image_upload_to, width_field = :width, height_field = :height)
    description = CharField(blank = true, max_length = 255, default = "", verbose_name = "description")
    width = IntegerField(verbose_name = "width", editable = false)
    height = IntegerField(verbose_name = "height", editable = false)
    created_at = DateTimeField(verbose_name = "created at", auto_now_add = true, db_index = true)
    uploaded_by_user = ForeignKey(:__user_model__; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                                  related_name = Symbol("+"), verbose_name = "uploaded by user")
    collection = ForeignKey(Collection; default = get_root_collection_id, on_delete = :CASCADE, related_name = Symbol("+"),
                            verbose_name = "collection")
    tags = Juango.TaggableManager(blank = true)
    focal_point_x = PositiveIntegerField(null = true, blank = true)
    focal_point_y = PositiveIntegerField(null = true, blank = true)
    focal_point_width = PositiveIntegerField(null = true, blank = true)
    focal_point_height = PositiveIntegerField(null = true, blank = true)
    file_size = PositiveIntegerField(null = true, editable = false)
    file_hash = CharField(max_length = 40, blank = true, editable = false, db_index = true, default = "")
end

"The fields every rendition model has (Wagtail's `AbstractRendition`); a concrete one adds `image`, a ForeignKey to its image model with `related_name = :renditions`."
@abstract_model struct AbstractRendition
    filter_spec = CharField(max_length = 255, db_index = true)
    file = ImageField(upload_to = rendition_upload_to, storage = get_rendition_storage, width_field = :width, height_field = :height)
    width = IntegerField(editable = false)
    height = IntegerField(editable = false)
    focal_point_key = CharField(max_length = 16, blank = true, default = "", editable = false)
end

"An image in the library (Wagtail's `wagtail.images.models.Image`)."
@model struct Image <: AbstractImage
    Meta(table = "cms_image", app_label = "cms", verbose_name = "image", verbose_name_plural = "images",
         permissions = [("choose_image", "Can choose image")],
         admin_form_fields = [:title, :file, :description, :collection, :tags, :focal_point_x, :focal_point_y,
                              :focal_point_width, :focal_point_height])
end

"A resized (or otherwise filtered) copy of an `Image`, made by a filter spec (Wagtail's `Rendition`)."
@model struct Rendition <: AbstractRendition
    image = ForeignKey(Image; related_name = :renditions, on_delete = :CASCADE)
    Meta(table = "cms_rendition", app_label = "cms", unique_together = [(:image, :filter_spec, :focal_point_key)])
end

Base.show(io::IO, i::AbstractImage) = print(io, i.title)

"""
    get_image_model()

The image model: the `WAGTAILIMAGES_IMAGE_MODEL` setting (a model, or `"app.Model"`), else `Image`.
"""
function get_image_model()
    s = get(Juango.settings, :WAGTAILIMAGES_IMAGE_MODEL, nothing)
    s === nothing && return Image
    s isa Type && return s
    app, name = split(string(s), "."; limit = 2)
    for M in all_models()
        lowercase(modelmeta(M).app) == lowercase(app) && lowercase(string(nameof(M))) == lowercase(name) && return M
    end
    throw(ImproperlyConfigured("WAGTAILIMAGES_IMAGE_MODEL refers to model '$s' that has not been installed"))
end
"`get_image_model_string()`: the image model as `\"app.Model\"`."
get_image_model_string() = (M = get_image_model(); modelmeta(M).app * "." * string(nameof(M)))

"The rendition model of an image model (or image): the model of its `renditions` relation."
function rendition_model(@nospecialize(T::Type))
    for (name, R, _) in Juango.reverse_relations(T)
        name === :renditions && return R
    end
    throw(ImproperlyConfigured("$(nameof(T)) has no rendition model (a model with image = ForeignKey($(nameof(T)); related_name = :renditions))"))
end
rendition_model(@nospecialize(img::AbstractImage)) = rendition_model(typeof(img))

# --- per-object attributes that aren't saved: an ImageBlock's alt text ------------------------------------------------

Juango.tattr(img::AbstractImage, ::Val{:contextual_alt_text}) = get(instance_cache(img), :contextual_alt_text, nothing)
Juango.tattr(img::AbstractImage, ::Val{:decorative}) = get(instance_cache(img), :decorative, false)
Juango.tattr!(img::AbstractImage, ::Val{:contextual_alt_text}, v) = (instance_cache(img)[:contextual_alt_text] = v)
Juango.tattr!(img::AbstractImage, ::Val{:decorative}, v) = (instance_cache(img)[:decorative] = v)
Juango.tattr(img::AbstractImage, ::Val{:default_alt_text}) = default_alt_text(img)
Juango.tattr(img::AbstractImage, ::Val{:filename}) = image_filename(img)

# Two objects for one image are different when an ImageBlock gave them different alt text (as Wagtail's __eq__).
function Base.:(==)(a::AbstractImage, b::AbstractImage)
    Juango.concrete_model(typeof(a)) === Juango.concrete_model(typeof(b)) || return false
    a.id === nothing && return a === b
    a.id == b.id && a.contextual_alt_text == b.contextual_alt_text && a.decorative == b.decorative
end
function Base.hash(a::AbstractImage, h::UInt)
    a.id === nothing && throw(ArgumentError("Model instances without primary key value are unhashable"))
    hash((a.id, a.contextual_alt_text, a.decorative), h)
end

# --- the image ---------------------------------------------------------------------------------------------------------

"The text to use when an image has no alt text of its own: its description, else its title."
default_alt_text(img::AbstractImage) = isempty(something(img.description, "")) ? img.title : img.description
image_filename(img::AbstractImage) = basename(img.file.name)

is_portrait(img::AbstractImage) = img.width < img.height
is_landscape(img::AbstractImage) = img.height < img.width
"Whether the image's file is an SVG (by its extension)."
is_svg(img) = lowercase(splitext(string(img.file.name))[2]) == ".svg"

"Whether the file is on the local disk (its storage has paths)."
function is_stored_locally(img)
    try
        img.file.path
        return true
    catch e
        (e isa ArgumentError || e isa MethodError) && return false
        rethrow()
    end
end

"The bytes of the image's (or rendition's) file; a missing file is a `SourceImageIOError`."
function image_bytes(img)
    f = img.file
    isempty(f.name) && throw(SourceImageIOError("the image has no file"))
    try
        return read(f)
    catch e
        e isa InterruptException && rethrow()
        throw(SourceImageIOError(sprint(showerror, e)))
    end
end

"The image decoded: an `Imaging.Raster`, or an `SvgDoc` for an SVG."
function get_willow_image(img; source = nothing)
    b = source === nothing ? image_bytes(img) : source
    Imaging.image_format(b) === :svg ? SvgDoc(b) : Imaging.open_image(b)
end

"The file's size in bytes, worked out (and saved) the first time."
function get_file_size(img::AbstractImage)
    if img.file_size === nothing
        sz = try
            img.file.size
        catch e
            e isa InterruptException && rethrow()
            throw(SourceImageIOError(sprint(showerror, e)))
        end
        img.file_size = sz
        save!(img; update_fields = [:file_size])
    end
    img.file_size
end

"The file's SHA-1 (hex), worked out (and saved) the first time."
function get_file_hash(img::AbstractImage)
    if isempty(img.file_hash)
        img.file_hash = bytes2hex(Juango.SHA.sha1(image_bytes(img)))
        save!(img; update_fields = [:file_hash])
    end
    img.file_hash
end

"Fill in the file's size and hash (when it's been replaced), as Wagtail's `_set_image_file_metadata`."
function set_image_file_metadata!(img::AbstractImage)
    b = image_bytes(img)
    img.file_size = length(b)
    img.file_hash = bytes2hex(Juango.SHA.sha1(b))
    img
end

function ascii_filename(name::AbstractString)
    s = Base.Unicode.normalize(String(name); stripmark = true, compat = true)
    String(map(c -> isascii(c) ? c : '_', collect(s)))
end

"""
    get_upload_to(image, filename)

The stored name for an image's file (`original_images/…`) or a rendition's (`images/…`).
"""
function get_upload_to(img::AbstractImage, filename)
    folder = "original_images"
    name = ascii_filename(Juango.get_valid_name(filename))
    full = folder * "/" * name
    if length(full) >= 95
        trim = length(full) - 94
        prefix, ext = splitext(name)
        name = first(prefix, max(length(prefix) - trim, 0)) * ext
        full = folder * "/" * name
    end
    full
end
get_upload_to(r::AbstractRendition, filename) = "images/" * Juango.get_valid_name(filename)

get_rect(img::AbstractImage) = Rect(0, 0, img.width, img.height)

"The image's focal point as a `Rect`, or `nothing`."
function get_focal_point(img)
    (img.focal_point_x === nothing || img.focal_point_y === nothing || img.focal_point_width === nothing ||
     img.focal_point_height === nothing) && return nothing
    rect_from_point(img.focal_point_x, img.focal_point_y, img.focal_point_width, img.focal_point_height)
end
has_focal_point(img) = get_focal_point(img) !== nothing

"Set (or, with `nothing`, clear) the focal point from a `Rect`."
function set_focal_point!(img::AbstractImage, rect)
    if rect === nothing
        img.focal_point_x = img.focal_point_y = img.focal_point_width = img.focal_point_height = nothing
    else
        r = Rect(rect)
        c = rect_centroid(r)
        img.focal_point_x = round(Int, c.x); img.focal_point_y = round(Int, c.y)
        img.focal_point_width = round(Int, rect_width(r)); img.focal_point_height = round(Int, rect_height(r))
    end
    img
end

"""
    get_suggested_focal_point(image)

A focal point found by feature detection. Juango has no face or feature detection (Wagtail's needs OpenCV), so this is
`nothing`.
"""
get_suggested_focal_point(img::AbstractImage) = nothing

# --- renditions -----------------------------------------------------------------------------------------------------

"""
    clean_filter_for_svg(image, filter)

A filter with a `preserve-svg` directive: without it, and for an SVG without the operations that would rasterise it.
"""
function clean_filter_for_svg(img, f::ImageFilter)
    parts = split(f.spec, "|")
    "preserve-svg" in parts || return f
    clean = join(filter(!=("preserve-svg"), parts), "|")
    isempty(clean) && throw(InvalidFilterSpecError("Filter should include at least one formatting directive other than 'preserve-svg'"))
    is_svg(img) && (clean = to_svg_safe_spec(clean))
    ImageFilter(clean)
end

"The operations of a spec that don't rasterise an SVG (or `original`)."
function to_svg_safe_spec(specs)
    parts = specs isa AbstractString ? split(specs, "|") : collect(specs)
    safe = [String(x) for x in parts if any(p -> startswith(x, p), ("max", "min", "width", "height", "scale", "fill", "original"))]
    isempty(safe) ? "original" : join(safe, "|")
end

to_filter(f::ImageFilter) = f
to_filter(s::AbstractString) = ImageFilter(s)
to_filter(x) = throw(InvalidFilterSpecError("Unrecognised filter format - string or Filter instance expected"))

const RENDITIONS_CACHE = "renditions"
"The cache renditions are kept in: `CACHES[\"renditions\"]` when there is one, else the default."
rendition_cache_name() = (c = get(Juango.settings, :CACHES, nothing); c !== nothing && haskey(c, RENDITIONS_CACHE) ? RENDITIONS_CACHE : "default")

construct_cache_key(img, filter_cache_key, spec) =
    "wagtail-rendition-" * join([string(img.id), string(img.file_hash), filter_cache_key, spec], "-")
rendition_cache_key(r::AbstractRendition) = construct_cache_key(r.image, r.focal_point_key, r.filter_spec)
"Drop the rendition from the renditions cache."
purge_from_cache(r::AbstractRendition) = Juango.cache_delete(rendition_cache_key(r); cache_name = rendition_cache_name())

from_cache(r) = get(instance_cache(r), :_from_cache, false) === true

function prefetched_renditions(img)
    c = getfield(img, :_cache)::Dict{Symbol,Any}
    for k in (:renditions, :prefetched_renditions)
        v = get(c, k, nothing)
        # (read past the accessor: tell the N+1 tracker the prefetch was used)
        (v isa Juango.PrefetchedList || v isa AbstractVector) && Juango.note_eager_use(typeof(img), k)
        v isa Juango.PrefetchedList && return v.items
        v isa AbstractVector && return v
    end
    nothing
end
function add_to_prefetched_renditions!(img, r)
    items = prefetched_renditions(img)
    items === nothing || push!(items, r)
    nothing
end

"""
    get_rendition(image, filter) -> rendition

The image made by the filter (a spec string or `ImageFilter`), with the image's focal point: found among prefetched
renditions, in the cache or in the database, else made and saved.
"""
function get_rendition(img::AbstractImage, spec)
    f = clean_filter_for_svg(img, to_filter(spec))
    found = find_existing_renditions(img, f)
    r = get(found, f, nothing)
    if r === nothing
        r = create_rendition(img, f)
        add_to_prefetched_renditions!(img, r)
    end
    from_cache(r) || Juango.cache_set(construct_cache_key(img, get_cache_key(f, img), f.spec), r; cache_name = rendition_cache_name())
    r
end

"An existing rendition for the filter, or `DoesNotExist`."
function find_existing_rendition(img::AbstractImage, spec)
    f = to_filter(spec)
    r = get(find_existing_renditions(img, f), f, nothing)
    r === nothing && throw(DoesNotExist("$(nameof(rendition_model(img))) matching query does not exist."))
    r
end

"""
    get_renditions(image, filters...) -> Dict{String,rendition}

Several renditions at once, keyed by spec in the order given: the missing ones are made together.
"""
function get_renditions(img::AbstractImage, filters...)
    fs = ImageFilter[]
    for x in filters
        f = clean_filter_for_svg(img, to_filter(x))
        f in fs || push!(fs, f)
    end
    found = find_existing_renditions(img, fs...)
    missing_fs = [f for f in fs if !haskey(found, f)]
    for (f, r) in create_renditions(img, missing_fs...)
        add_to_prefetched_renditions!(img, r)
        found[f] = r
    end
    additions = Dict{String,Any}(construct_cache_key(img, get_cache_key(f, img), f.spec) => r for (f, r) in found if !from_cache(r))
    isempty(additions) || Juango.cache_set_many(additions; cache_name = rendition_cache_name())
    out = ODict{String,Any}()
    for f in fs
        out[f.spec] = found[f]
    end
    out
end

"""
    find_existing_renditions(image, filters...) -> Dict{ImageFilter,rendition}

The renditions that already exist for the filters: from the prefetched renditions when there are some (and only
there), else from the cache and then the database.
"""
function find_existing_renditions(img::AbstractImage, filters::ImageFilter...)
    by_spec = Dict(f.spec => f for f in filters)
    found = Dict{ImageFilter,Any}()
    isempty(filters) && return found
    pre = prefetched_renditions(img)
    if pre !== nothing
        for f in filters
            key = get_cache_key(f, img)
            for r in pre
                if r.filter_spec == f.spec && r.focal_point_key == key
                    instance_cache(r)[:_from_cache] = true
                    found[f] = r
                    break
                end
            end
        end
        return found
    end
    keys_ = [construct_cache_key(img, get_cache_key(f, img), spec) for (spec, f) in by_spec]
    for r in values(Juango.cache_get_many(keys_; cache_name = rendition_cache_name()))
        r isa AbstractRendition || continue
        f = get(by_spec, r.filter_spec, nothing)
        f === nothing && continue
        r.image = img
        instance_cache(r)[:_from_cache] = true
        found[f] = r
    end
    not_found = [f for f in filters if !haskey(found, f)]
    if !isempty(not_found)
        q = reduce(|, [Q(filter_spec = f.spec, focal_point_key = get_cache_key(f, img)) for f in not_found])
        for r in filter(img.renditions, q)
            f = by_spec[r.filter_spec]
            r.image = img
            found[f] = r
        end
    end
    found
end

"Make, save and return the rendition for the filter (or the one another process made meanwhile)."
function create_rendition(img::AbstractImage, spec)
    f = to_filter(spec)
    R = rendition_model(img)
    key = get_cache_key(f, img)
    existing = first(filter(objects(R); image = img, filter_spec = f.spec, focal_point_key = key))
    existing === nothing || (existing.image = img; return existing)
    r = R(; image = img, filter_spec = f.spec, focal_point_key = key, file = generate_rendition_file(img, f))
    try
        save!(r)
    catch e
        e isa Juango.IntegrityError || rethrow()
        r2 = first(filter(objects(R); image = img, filter_spec = f.spec, focal_point_key = key))
        r2 === nothing && rethrow()
        r2.image = img
        return r2
    end
    r
end

"""
    create_renditions(image, filters...) -> Dict{ImageFilter,rendition}

Make and save several renditions, as Wagtail's: the source is read once and every file made, then one query finds any
another process saved meanwhile (those are returned and the new files dropped) and one `bulk_create` saves the rest.
A single filter goes through `create_rendition`.
"""
function create_renditions(img::AbstractImage, filters::ImageFilter...)
    out = Dict{ImageFilter,Any}()
    isempty(filters) && return out
    length(filters) == 1 && (out[filters[1]] = create_rendition(img, filters[1]); return out)
    R = rendition_model(img)
    fmap = Dict{String,ImageFilter}(f.spec => f for f in filters)
    source = image_bytes(img)
    to_create = Any[R(; image = img, filter_spec = f.spec, focal_point_key = get_cache_key(f, img),
                      file = generate_rendition_file(img, f; source)) for f in values(fmap)]
    # (the clash check: one query for the specs; the focal point keys are compared here)
    keys_wanted = Set((r.filter_spec, r.focal_point_key) for r in to_create)
    for ex in filter(objects(R); image_id = img.id, filter_spec__in = collect(keys(fmap)))
        (ex.filter_spec, ex.focal_point_key) in keys_wanted || continue
        ex.image = img
        out[fmap[ex.filter_spec]] = ex
        filter!(r -> !(r.filter_spec == ex.filter_spec && r.focal_point_key == ex.focal_point_key), to_create)
    end
    isempty(to_create) && return out
    made = try
        atomic(() -> Juango.bulk_create(identity.(to_create)))
    catch e
        e isa Juango.IntegrityError || rethrow()
        # (another process saved some meanwhile: one at a time, finding theirs)
        [create_rendition(img, fmap[r.filter_spec]) for r in to_create]
    end
    for r in made
        r.image = img
        out[fmap[r.filter_spec]] = r
    end
    out
end

const IMAGE_FORMAT_EXTENSIONS = Dict("avif" => ".avif", "jpeg" => ".jpg", "png" => ".png", "gif" => ".gif", "webp" => ".webp",
                                     "svg" => ".svg", "ico" => ".ico", "heic" => ".heic")
const IMAGE_MIME_TYPES = Dict("avif" => "image/avif", "jpeg" => "image/jpeg", "png" => "image/png", "gif" => "image/gif",
                              "webp" => "image/webp", "svg" => "image/svg+xml", "ico" => "image/x-icon", "heic" => "image/heic")

"""
    generate_rendition_file(image, filter; source=nothing) -> UploadedFile

Run the filter on the image (or on `source`, its bytes already read) and name the result
`<name>.<focal point key>.<spec with | as .>.<ext>`, at most 59 characters before the extension.
"""
function generate_rendition_file(img::AbstractImage, f::ImageFilter; source = nothing)
    key = get_cache_key(f, img)
    src = source === nothing ? image_bytes(img) : source
    bytes, fmt = run_filter(f, img, src)
    base, _ = splitext(basename(img.file.name))
    ext = replace(f.spec, "|" => ".") * IMAGE_FORMAT_EXTENSIONS[fmt]
    isempty(key) || (ext = key * "." * ext)
    name = first(base, max(59 - length(ext), 0)) * "." * ext
    Juango.UploadedFile(name, bytes; content_type = IMAGE_MIME_TYPES[fmt])
end

"""
    prefetch_renditions(images_queryset, filters...)

Fetch the images' renditions (for the filters, or all of them) with the images, so `get_rendition` needs no query
(Wagtail's `ImageQuerySet.prefetch_renditions`).
"""
function prefetch_renditions(qs, filters...)
    R = rendition_model(Juango.model_of(qs))
    rq = objects(R)
    isempty(filters) || (rq = filter(rq; filter_spec__in = [x isa ImageFilter ? x.spec : string(x) for x in filters]))
    Juango.prefetch_related(qs, Juango.Prefetch(:renditions; queryset = rq, to_attr = :prefetched_renditions))
end

# --- the rendition --------------------------------------------------------------------------------------------------

rendition_alt(r::AbstractRendition) = (img = r.image; img.decorative === true ? "" :
    !isempty(something(img.contextual_alt_text, "")) ? img.contextual_alt_text : default_alt_text(img))

"The `src`, `width`, `height` and `alt` of the rendition's `<img>`, in that order."
attrs_dict(r::AbstractRendition) = ODict{String,Any}("src" => r.file.url, "width" => r.width, "height" => r.height,
                                                                  "alt" => rendition_alt(r))

# HTML attributes in the order given (Django's flatatt): name="value", then the attributes set to true.
function html_attrs(attrs)
    out = IOBuffer()
    for (k, v) in attrs
        (v isa Bool || v === nothing) && continue
        print(out, " ", Juango.escape_html(string(k)), "=\"", Juango.conditional_escape(v), "\"")
    end
    for (k, v) in attrs
        v === true && print(out, " ", Juango.escape_html(string(k)))
    end
    String(take!(out))
end

"The attributes `<img>` tags get by default: `WAGTAILIMAGES_DEFAULT_ATTRS` (Wagtail's app config `default_attrs`)."
default_img_attrs() = something(get(Juango.settings, :WAGTAILIMAGES_DEFAULT_ATTRS, nothing), Dict{String,Any}())

"""
    img_tag(rendition, extra_attributes=nothing) -> SafeString

`<img src=… width=… height=… alt=…>` with the default and extra attributes.
"""
function img_tag(r::AbstractRendition, extra = nothing)
    attrs = attrs_dict(r)
    for (k, v) in default_img_attrs()
        attrs[string(k)] = v
    end
    extra === nothing || for (k, v) in extra
        attrs[string(k)] = v
    end
    SafeString("<img" * html_attrs(attrs) * ">")
end
Juango.__html__(r::AbstractRendition) = img_tag(r).s

rendition_full_url(r::AbstractRendition) = (u = r.file.url; base = get(Juango.settings, :WAGTAILADMIN_BASE_URL, nothing);
                                            base !== nothing && startswith(u, "/") ? string(base) * u : u)

"The image's focal point in the rendition's coordinates, or `nothing`."
function rendition_focal_point(r::AbstractRendition)
    get!(instance_cache(r), :_focal_point) do
        fp = get_focal_point(r.image)
        fp === nothing ? nothing : transform_rect(fp, get_transform(ImageFilter(r.filter_spec), r.image))
    end
end
background_position_x(r::AbstractRendition) =
    (fp = rendition_focal_point(r); fp === nothing ? "50%" : "$(fld(rect_centroid(fp).x * 100, r.width) |> Int)%")
background_position_y(r::AbstractRendition) =
    (fp = rendition_focal_point(r); fp === nothing ? "50%" : "$(fld(rect_centroid(fp).y * 100, r.height) |> Int)%")
background_position_style(r::AbstractRendition) = "background-position: $(background_position_x(r)) $(background_position_y(r));"

function Juango.tattr(r::AbstractRendition, ::Val{S}) where {S}
    S === :url && return r.file.url
    S === :alt && return rendition_alt(r)
    S === :attrs && return SafeString(html_attrs(attrs_dict(r)))
    S === :attrs_dict && return attrs_dict(r)
    S === :full_url && return rendition_full_url(r)
    S === :filter && return ImageFilter(r.filter_spec)
    S === :focal_point && return rendition_focal_point(r)
    S === :background_position_style && return background_position_style(r)
    S === :background_position_x && return background_position_x(r)
    S === :background_position_y && return background_position_y(r)
    S === :img_tag && return img_tag(r)
    Juango.NOTFOUND
end

# --- several renditions: srcset and <picture> --------------------------------------------------------------------

"""
    ResponsiveImage(renditions, attrs=nothing)

Renditions of one image at several widths, rendered as an `<img>` with a `srcset` (`{% srcset_image %}`).
"""
struct ResponsiveImage
    renditions::Vector{Any}
    attrs::Union{Nothing,Dict{String,Any}}
end
ResponsiveImage(renditions::AbstractDict, attrs = nothing) =
    ResponsiveImage(collect(Any, values(renditions)), attrs === nothing ? nothing : Dict{String,Any}(string(k) => v for (k, v) in attrs))
Base.:(==)(a::ResponsiveImage, b::ResponsiveImage) = a.renditions == b.renditions && a.attrs == b.attrs
Juango.truthy(r::ResponsiveImage) = !isempty(r.renditions)

width_srcset(rs) = length(rs) == 1 ? rs[1].file.url : join(["$(r.file.url) $(r.width)w" for r in rs], ", ")

function Juango.__html__(ri::ResponsiveImage)
    attrs = something(ri.attrs, Dict{String,Any}())
    length(ri.renditions) > 1 && (attrs["srcset"] = width_srcset(ri.renditions))
    img_tag(ri.renditions[1], attrs).s
end
Juango.display_string(ri::ResponsiveImage) = Juango.__html__(ri)
Juango.tattr(ri::ResponsiveImage, ::Val{:renditions}) = ri.renditions
Juango.tattr(ri::ResponsiveImage, ::Val{:attrs}) = ri.attrs

const PICTURE_SOURCE_FORMATS = [("avif", "image/avif"), ("webp", "image/webp"), ("jpeg", "image/jpeg"), ("png", "image/png"),
                                ("gif", "image/gif")]

"""
    Picture(renditions, attrs=nothing)

Renditions in several formats (and widths), rendered as a `<picture>` with a `<source>` per format and the fallback
`<img>` (`{% picture %}`).
"""
struct Picture
    renditions::Vector{Any}
    attrs::Union{Nothing,Dict{String,Any}}
    formats::ODict{String,Vector{Any}}
end
function Picture(renditions::AbstractDict, attrs = nothing)
    formats = ODict{String,Vector{Any}}()
    for (spec, r) in renditions
        for fmt in SUPPORTED_OUTPUT_FORMATS
            if occursin("format-$fmt", spec)
                push!(get!(formats, fmt, Any[]), r)
                break
            end
        end
    end
    length(formats) < 2 && empty!(formats)
    Picture(collect(Any, values(renditions)), attrs === nothing ? nothing : Dict{String,Any}(string(k) => v for (k, v) in attrs), formats)
end
Base.:(==)(a::Picture, b::Picture) = a.renditions == b.renditions && a.attrs == b.attrs
Juango.truthy(p::Picture) = !isempty(p.renditions)
fallback_format(p::Picture) = (for (name, _) in reverse(PICTURE_SOURCE_FORMATS); haskey(p.formats, name) && return name; end; nothing)

function Juango.__html__(p::Picture)
    isempty(p.formats) && return "<picture>" * Juango.__html__(ResponsiveImage(p.renditions, p.attrs)) * "</picture>"
    attrs = something(p.attrs, Dict{String,Any}())
    fb = fallback_format(p)
    sources = String[]
    for (name, mime) in PICTURE_SOURCE_FORMATS
        (name != fb && haskey(p.formats, name)) || continue
        sattrs = ODict{String,Any}("srcset" => width_srcset(p.formats[name]), "sizes" => get(attrs, "sizes", nothing),
                                                "type" => mime)
        push!(sources, "<source" * html_attrs(sattrs) * ">")
    end
    fbr = p.formats[fb]
    length(fbr) > 1 && (attrs["srcset"] = width_srcset(fbr))
    "<picture>" * join(sources) * img_tag(fbr[1], attrs).s * "</picture>"
end
Juango.display_string(p::Picture) = Juango.__html__(p)
Juango.tattr(p::Picture, ::Val{:renditions}) = p.renditions
Juango.tattr(p::Picture, ::Val{:formats}) = p.formats
Juango.tattr(p::Picture, ::Val{:attrs}) = p.attrs

# --- missing files: a broken image rather than an error while rendering (Wagtail's shortcuts) ------------------------

"""
    get_rendition_or_not_found(image, filter)

`get_rendition`, but when the source file is missing an unsaved rendition of size 0 named `not-found`, so the page
shows a broken image instead of failing.
"""
function get_rendition_or_not_found(img::AbstractImage, spec)
    try
        return get_rendition(img, spec)
    catch e
        e isa SourceImageIOError || rethrow()
        return not_found_rendition(img)
    end
end
function not_found_rendition(img)
    R = rendition_model(img)
    r = R(; image = img, width = 0, height = 0)
    r.file = "not-found"
    r
end

"`get_renditions`, with `not-found` renditions for a missing source file."
function get_renditions_or_not_found(img::AbstractImage, specs)
    try
        return get_renditions(img, specs...)
    catch e
        e isa SourceImageIOError || rethrow()
        r = not_found_rendition(img)
        out = ODict{String,Any}()
        for s in specs
            out[s isa ImageFilter ? s.spec : string(s)] = r
        end
        return out
    end
end

# --- signals: an image's or rendition's file goes when it does --------------------------------------------------------

function post_delete_file_cleanup(sender; instance, kw...)
    f = instance.file
    isempty(f.name) && return
    st, name = f.storage, f.name
    Juango.on_commit(() -> try Juango.delete_file(st, name) catch e; e isa InterruptException && rethrow(); end)
end
post_delete_purge_rendition_cache(sender; instance, kw...) = purge_from_cache(instance)

# An SVG's or ICO's width and height (which Juango's image field doesn't read).
function pre_save_svg_size(sender; instance, kw...)
    instance isa AbstractImage || instance isa AbstractRendition || return
    v = getfield(instance, :_data)[:file]
    v isa Juango.UploadedFile || return
    b = read(v)
    fmt = Imaging.image_format(b)
    fmt in (:svg, :ico) || return
    sz = fmt === :svg ? svg_size(b) : Imaging.image_dimensions(b)     # (an ICO rendition: its largest icon's)
    sz === nothing && return
    instance.width = round(Int, sz[1]); instance.height = round(Int, sz[2])
end

"Connect the image library's signal handlers for an image model and its rendition model."
function register_image_signal_handlers!(@nospecialize(IM::Type))
    RM = rendition_model(IM)
    uid = string(nameof(IM))
    Juango.connect!(Juango.post_delete, post_delete_file_cleanup; sender = IM, dispatch_uid = "cms_image_file_cleanup_" * uid)
    Juango.connect!(Juango.post_delete, post_delete_file_cleanup; sender = RM, dispatch_uid = "cms_rendition_file_cleanup_" * uid)
    Juango.connect!(Juango.post_delete, post_delete_purge_rendition_cache; sender = RM, dispatch_uid = "cms_rendition_purge_" * uid)
    Juango.connect!(Juango.pre_save, pre_save_svg_size; sender = IM, dispatch_uid = "cms_image_svg_size_" * uid)
    Juango.connect!(Juango.pre_save, pre_save_svg_size; sender = RM, dispatch_uid = "cms_rendition_svg_size_" * uid)
    nothing
end
