# The image library's admin (Wagtail's wagtail.images views): a listing of the images (a grid or a list, searched,
# filtered by collection and tag, ordered), adding one or several, editing (with a new file and a focal point),
# deleting, a URL generator for renditions, and the image chooser the editor opens. What a user may do comes from
# `image_permission_policy()`: permissions given to groups at collections (policies.jl).

# --- uploads: Wagtail's WagtailImageField checks --------------------------------------------------------------------

"""The image formats that may be uploaded (Wagtail's `WAGTAILIMAGES_EXTENSIONS`, with Wagtail's default). HEIC
uploads are taken when the setting lists them, their size read from the file, but can't be decoded for renditions."""
const DEFAULT_IMAGE_EXTENSIONS = ["avif", "gif", "jpg", "jpeg", "png", "webp"]
allowed_image_extensions() = String[lowercase(string(e)) for e in get(settings, :WAGTAILIMAGES_EXTENSIONS, DEFAULT_IMAGE_EXTENSIONS)]
max_upload_size() = get(settings, :WAGTAILIMAGES_MAX_UPLOAD_SIZE, 10 * 1024 * 1024)
max_image_pixels() = get(settings, :WAGTAILIMAGES_MAX_IMAGE_PIXELS, 128_000_000)
supported_formats_text() = uppercase(join(allowed_image_extensions(), ", "))
"The `accept` attribute of an image upload (Wagtail's `get_accept_attributes`)."
function image_accept_attribute()
    exts = allowed_image_extensions()
    "image/*" * ("heic" in exts ? ", image/heic" : "") * ("avif" in exts ? ", image/avif" : "")
end

"A file size for people, as Django's `filesizeformat` (with non-breaking spaces): \"1 byte\", \"6.1 KB\"."
function cms_filesizeformat(n)
    b = Float64(n)
    s = if b < 1024
        k = round(Int, b)
        k == 1 ? "1 byte" : "$k bytes"
    else
        u, d = b < 1024.0^2 ? ("KB", 1024.0) : b < 1024.0^3 ? ("MB", 1024.0^2) : b < 1024.0^4 ? ("GB", 1024.0^3) :
               b < 1024.0^5 ? ("TB", 1024.0^4) : ("PB", 1024.0^5)
        string(round(b / d; digits = 1)) * " " * u
    end
    replace(s, ' ' => ' ')
end

"The upload field's help text (Wagtail's): the formats, and the largest file."
function image_file_help_text()
    m = max_upload_size()
    m === nothing ? fmt("Supported formats: %(supported_formats)s.", (; supported_formats = supported_formats_text())) :
        fmt("Supported formats: %(supported_formats)s. Maximum filesize: %(max_upload_size)s.",
            (; supported_formats = supported_formats_text(), max_upload_size = cms_filesizeformat(m)))
end
image_file_too_large_text() = fmt("This file is too big. Maximum filesize %(max_filesize)s.", (; max_filesize = cms_filesizeformat(max_upload_size())))
image_bad_extension_text() = fmt("Not a supported image format. Supported formats: %(supported_formats)s.", (; supported_formats = supported_formats_text()))

"""
    image_upload_error(upload) -> message or nothing

What's wrong with an uploaded image, as Wagtail's `WagtailImageField`: it can't be read, it's too big, its extension
isn't allowed or doesn't match its format, or it has too many pixels (counting every frame of a GIF).
"""
function image_upload_error(up)
    b = up.data
    format = Imaging.image_format(b)
    raster = nothing
    dims = try
        if format === :svg
            d = SvgDoc(b)
            (round(Int, d.width), round(Int, d.height))
        elseif format in (:png, :gif, :jpeg, :webp, :bmp, :tiff, :avif)
            raster = Imaging.open_image(b)
            Imaging.get_size(raster)
        elseif format === :heic
            Imaging.image_dimensions(b)
        else
            nothing
        end
    catch e
        e isa InterruptException && rethrow()
        nothing
    end
    dims === nothing && return gettext("Upload a valid image. The file you uploaded was either not an image or a corrupted image.")
    m = max_upload_size()
    m !== nothing && up.size > m &&
        return fmt("This file is too big (%(file_size)s). Maximum filesize %(max_filesize)s.",
                   (; file_size = cms_filesizeformat(up.size), max_filesize = cms_filesizeformat(m)))
    ext = lowercase(lstrip(splitext(up.name)[2], '.'))
    ext in allowed_image_extensions() || return image_bad_extension_text()
    ext == "jpg" && (ext = "jpeg")
    ext == String(format) ||
        return fmt("Not a valid .%(extension)s image. The extension does not match the file format (%(image_format)s)",
                   (; extension = ext, image_format = String(format)))
    px = max_image_pixels()
    if px !== nothing
        frames = raster === nothing ? 1 : Imaging.get_frame_count(raster)
        n = dims[1] * dims[2] * frames
        n > px && return fmt("This file has too many pixels (%(num_pixels)s). Maximum pixels %(max_pixels_count)s.",
                             (; num_pixels = n, max_pixels_count = px))
    end
    nothing
end

# --- the image form (Wagtail's BaseImageForm and BaseCollectionMemberForm) -----------------------------------------

"A collection's name indented by its depth (Wagtail's `get_indented_name`); `html` gives `&nbsp;`s and `&#x21b3`."
function indented_collection_name(c, start_depth = 2; html::Bool = false)
    d = c.depth - start_depth
    d <= 0 && return html ? hesc(c.name) : c.name
    html ? "&nbsp;"^(4d) * "&#x21b3 " * hesc(c.name) : " "^(4d) * "↳ " * c.name
end

"A select of collections, each indented by its depth (Wagtail's CollectionChoiceField)."
struct CollectionSelect <: Juango.AbstractWidget
    base::Juango.Select
    collections::Vector{Any}
end
CollectionSelect(cs) = CollectionSelect(Juango.Select(), Any[c for c in cs])
function Juango.render(w::CollectionSelect, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    # (Wagtail's CollectionChoiceField works its start depth out from the field's first queryset, all the collections:
    # in effect always 2, the first below the root, whichever collections the user is offered)
    start = 2
    v = value isa Model ? string(value.id) : value === nothing ? "" : string(value)
    id = attrs === nothing ? "" : string(get(attrs, "id", get(attrs, :id, "")))
    io = IOBuffer()
    print(io, "<select name=\"", hesc(name), "\"", isempty(id) ? "" : " id=\"" * hesc(id) * "\"", ">")
    for c in w.collections
        print(io, "<option value=\"", c.id, "\"", string(c.id) == v ? " selected" : "", ">", indented_collection_name(c, start; html = true), "</option>")
    end
    print(io, "</select>")
    SafeString(String(take!(io)))
end

"The image form's state: the user's collections, and the image's file before the form."
struct ImageFormClean
    collections::Vector{Any}
    base::AdminFormClass
end
ImageFormClean(colls) = ImageFormClean(colls, get_image_base_form())
"""
    get_image_base_form() -> AdminFormClass

The admin image forms' base (Wagtail's `get_image_base_form`): the `WAGTAILIMAGES_IMAGE_FORM_BASE` setting, an
`AdminFormClass` whose `extra_fields` the forms add, whose `widgets` replace theirs (the file's, the tags', a field of its
own's) and whose `clean_fields` and `clean` run after their own checks; by default one with none (Wagtail's BaseImageForm).

    configure!(WAGTAILIMAGES_IMAGE_FORM_BASE = AdminFormClass(; name = "AlternateImageForm",
        extra_fields = [:credit => CharField(max_length = 100, required = false)],
        clean = form -> occursin("draft", lowercase(something(get(form.cleaned_data, :title, ""), ""))) &&
                        throw(ValidationError("No drafts, please"))))
"""
function get_image_base_form()
    b = get(settings, :WAGTAILIMAGES_IMAGE_FORM_BASE, nothing)
    b === nothing || b == "" ? AdminFormClass(; name = "BaseImageForm") : b::AdminFormClass
end
function (c::ImageFormClean)(form)
    up = get(form.cleaned_data, :file, nothing)
    if up isa Juango.UploadedFile
        err = image_upload_error(up)
        err === nothing || Juango.add_error!(form, :file, err)
    end
    tags = get(form.cleaned_data, :tags, nothing)
    if tags isa AbstractVector && any(t -> length(t) > 100, tags)
        Juango.add_error!(form, :tags, fmt("Tag(s) %(over_limit_tags)s are over %(max_tag_length)d characters",
                                           (; over_limit_tags = join([t for t in tags if length(t) > 100], ", "), max_tag_length = 100)))
    end
    run_form_class_clean!(c.base, form)
end

image_form_collections(form) = form.clean isa ImageFormClean ? form.clean.collections : Any[]
"A form base's extra fields added to an image or document form's (its widget for one, from the base's `widgets`)."
function media_form_base_fields!(extra, base::AdminFormClass)
    for (n, f) in base.extra_fields
        f = deepcopy(f)
        haskey(base.widgets, n) && (f.widget = base.widgets[n])
        i = findfirst(p -> p.first === n, extra)
        i === nothing ? push!(extra, n => f) : (extra[i] = n => f)
    end
    # (a widget for the tags: on the admin's tag field)
    for (i, (n, f)) in enumerate(extra)
        haskey(base.widgets, n) && !any(p -> p.first === n, base.extra_fields) && (f = deepcopy(f); f.widget = base.widgets[n]; extra[i] = n => f)
    end
    extra
end

"""
    image_form(T = get_image_model(); data = nothing, files = nothing, instance = nothing, user = nothing, prefix = "",
               multi = false) -> Form

The admin's form for an image (Wagtail's `get_image_form`): the model's `admin_form_fields` and its collection, which
offers the collections the user may add images to (and the image's own); with only one, the field is left out and the
image goes there. `multi` is the multiple uploader's edit form, without the file and focal point. `fields`: these fields
(and the collection) instead of `admin_form_fields`.
"""
function image_form(@nospecialize(T) = get_image_model(); data = nothing, files = nothing, instance = nothing, user = nothing,
                    prefix::AbstractString = "", multi::Bool = false, fields = nothing)
    names = Symbol[Symbol(n) for n in (fields !== nothing ? fields : something(page_option(T, :admin_form_fields, nothing),
                                                 [:title, :file, :collection, :tags, :focal_point_x, :focal_point_y, :focal_point_width, :focal_point_height]))]
    :collection in names || push!(names, :collection)
    multi && filter!(n -> !(n in (:file, :focal_point_x, :focal_point_y, :focal_point_width, :focal_point_height)), names)
    colls = Any[c for c in (user === nothing ? objects(Collection) : collections_user_has_permission_for(image_permission_policy(), user, "add"))]
    if instance !== nothing && instance.id !== nothing && !any(c -> c.id == instance.collection_id, colls)
        own = first(filter(objects(Collection); id = instance.collection_id))
        own === nothing || push!(colls, own)
    end
    sort!(colls; by = c -> c.path)
    isempty(colls) && throw(ErrorException("Cannot construct an image form for a user with no collection permissions"))
    length(colls) == 1 && filter!(!=(:collection), names)
    tid = (isempty(prefix) ? "id_" : "id_" * prefix * "-") * "title"
    widgets = Dict{Symbol,Any}(
        :file => Juango.FileInput(Dict("data-controller" => "w-sync", "data-action" => "input->w-sync#apply",
                                       "data-w-sync-bubbles-param" => "true", "data-w-sync-name-value" => "wagtail:images-upload",
                                       "data-w-sync-normalize-value" => "true", "data-w-sync-target-value" => "#" * tid,
                                       "accept" => image_accept_attribute())),
        (n => Juango.HiddenInput(Dict("class" => string(n))) for n in (:focal_point_x, :focal_point_y, :focal_point_width, :focal_point_height))...)
    length(colls) > 1 && (widgets[:collection] = CollectionSelect(colls))
    base = get_image_base_form()                      # (WAGTAILIMAGES_IMAGE_FORM_BASE: its widgets win, its fields are added)
    for (k, w) in base.widgets
        k in names && k !== :tags && (widgets[k] = w)
    end
    # (the tags are a generic relation: a TagField, saved by save_image_form!)
    # (of the model's tag model: a custom image or document model's TaggableManager may have one of its own)
    extra = :tags in names ? Pair{Symbol,Any}[:tags => AdminTagField(blank = true, label = gettext("Tags"), tag_model = Juango.taggit_tag_model(T),
                                                                     help_text = gettext("A comma-separated list of tags."))] : Pair{Symbol,Any}[]
    media_form_base_fields!(extra, base)
    initial = Dict{Symbol,Any}()
    instance !== nothing && instance.id !== nothing && :tags in names && (initial[:tags] = Juango.tag_names(instance))
    form = Juango.ModelForm(T; data = data, files = files, instance = instance, fields = names, widgets = widgets, prefix = prefix,
                            formfield_callback = image_formfield, clean = ImageFormClean(colls, base), extra_fields = extra, initial = initial)
    for fld in form.fields
        if fld.name === :collection
            fld.form === nothing && (fld.form = Dict{Symbol,Any}())
            fld.form[:limit_choices_to] = Q(id__in = Int[c.id for c in colls])
            fld.verbose_name = gettext("collection")
        elseif fld.name === :file
            fld.help_text = image_file_help_text()
        end
    end
    form
end
# (the file is checked by the form's clean, as Wagtail's field does: an SVG is a valid upload when it's allowed)
function image_formfield(f)
    f.name === :file && f.kind === :image && (f.kind = :file)
    f
end

"""
    save_image_form!(form; user = nothing) -> image

Save an image form, as Wagtail's: the image goes to the user's only collection when there's one; a new file's size and
hash are filled in, and the old file and its renditions deleted. A new image is the user's (`uploaded_by_user`).
"""
function save_image_form!(form; user = nothing)
    img = form.instance
    old_name = img === nothing || img.id === nothing ? "" : string(img.file.name)
    new_file = get(form.cleaned_data, :file, nothing) isa Juango.UploadedFile
    img = save!(form; commit = false)
    colls = image_form_collections(form)
    length(colls) == 1 && (img.collection_id = colls[1].id)
    img.id === nothing && user !== nothing && Juango.is_authenticated(user) && (img.uploaded_by_user_id = user.id)
    save!(img)
    Juango.save_m2m!(form)
    haskey(form.cleaned_data, :tags) && Juango.set_tags!(img, form.cleaned_data[:tags])
    if new_file
        set_image_file_metadata!(img)
        save!(img; update_fields = [:file_size, :file_hash])
        if !isempty(old_name) && old_name != img.file.name
            try
                Juango.delete_file(img.file.storage, old_name)
            catch e
                e isa InterruptException && rethrow()
            end
            delete!(filter(objects(rendition_model(typeof(img))); image = img.id))
        end
    end
    img
end

"The field's markup in the image admin's forms (Wagtail's field template: `w-field__label`)."
function image_field_html(form, name::Symbol)
    i = findfirst(f -> f.name === name, form.fields)
    i === nothing && return ""
    fld = form.fields[i]
    bf = Juango.BoundField(form, fld)
    fld.widget isa Juango.AbstractWidget && Juango.is_hidden(fld.widget) && return string(Juango.widget_html(bf))
    id = Juango.html_id(form, fld)
    errs = get(form.errors, name, String[])
    io = IOBuffer()
    print(io, "<div class=\"w-field field field-", name, isempty(errs) ? "" : " error", "\" data-field>")
    print(io, "<label class=\"w-field__label\" for=\"", hesc(id), "\" id=\"", hesc(id), "-label\">", Juango.label_html(fld),
          fld.blank ? "" : "<span class=\"w-required-mark\">*</span>", "</label>")
    print(io, "<div class=\"field-content\">", Juango.widget_html(bf), "</div>")
    isempty(something(fld.help_text, "")) || print(io, "<p class=\"help\">", hesc(fld.help_text), "</p>")
    isempty(errs) || print(io, "<ul class=\"error-message\">", join("<li>" * hesc(e) * "</li>" for e in errs), "</ul>")
    print(io, "</div>")
    String(take!(io))
end
image_form_html(form) = join(image_field_html(form, f.name) for f in form.fields)

# --- helpers ----------------------------------------------------------------------------------------------------

images_url(name; kw...) = admin_url("images_" * name; kw...)
images_policy() = image_permission_policy()
"An image by id (404 when there's none)."
function admin_image(id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    img = i === nothing ? nothing : first(filter(objects(get_image_model()); id = i))
    img === nothing && throw(Http404("No image with id $id"))
    img
end
require_image_permission(req, action) = user_has_permission(images_policy(), req.user, action) || throw(Juango.PermissionDenied())
require_image_permission(req, action, img) =
    user_has_permission_for_instance(images_policy(), req.user, action, img) || throw(Juango.PermissionDenied())

"The request's query string with some parameters changed (`nothing` drops one), in its own order."
function images_query_with(req, changes::Pair...)
    ch = Dict{String,Any}(string(k) => v for (k, v) in changes)
    parts = String[]
    for (k, vs) in req.GET.data
        haskey(ch, k) && continue
        for v in vs
            push!(parts, Juango.urlquote(k) * "=" * Juango.urlquote(v))
        end
    end
    for (k, v) in changes
        v === nothing || push!(parts, Juango.urlquote(string(k)) * "=" * Juango.urlquote(string(v)))
    end
    isempty(parts) ? "" : "?" * join(parts, "&")
end

"A preview of an image (a rendition), or a broken image's when its file is missing."
function preview_rendition(img, spec = "max-165x165")
    r = get_rendition_or_not_found(img, spec)
    Dict{String,Any}("url" => r.url, "width" => r.width, "height" => r.height, "alt" => default_alt_text(img))
end

"The tags used on images, the most used first (Wagtail's `popular_tags_for_model`)."
function popular_image_tags(count = 10)
    M = get_image_model()
    n = Dict{String,Int}()
    for it in select_related(Juango.taggit_model_items(M, Juango.taggit_manager(M)), :tag)
        n[it.tag.name] = get(n, it.tag.name, 0) + 1
    end
    first(sort!(collect(keys(n)); by = k -> (-n[k], k)), min(count, length(n)))
end

# --- the listing (Wagtail's images IndexView) -------------------------------------------------------------------

"The orderings of the image listing (Wagtail's; not by usage count when searching)."
const IMAGE_ORDERINGS = ["-created_at" => "Newest", "created_at" => "Oldest", "title" => "Title: (A -> Z)",
                         "-title" => "Title: (Z -> A)", "file_size" => "File size: (low to high)",
                         "-file_size" => "File size: (high to low)", "usage_count" => "Usage count: (low to high)",
                         "-usage_count" => "Usage count: (high to low)"]

"""
The listing's usage count filter (Wagtail's BaseMediaFilterSet.usage_count, a RangeFilter): `?usage_count_min=` and
`?usage_count_max=`, the bounds given (non-negative integers), else nothing.
"""
function usage_count_range(req)
    lo, hi = tryparse(Int, strip(get(req.GET, "usage_count_min", ""))), tryparse(Int, strip(get(req.GET, "usage_count_max", "")))
    (lo === nothing && hi === nothing) ? nothing : (lo, hi)
end
"""
A media listing's queryset ordered and filtered by usage count (Wagtail's `needs_usage_count_subquery`): annotated with
`usage_count` when the ordering or the filter needs it. Returns the queryset and whether it's annotated.
"""
function usage_count_queryset(@nospecialize(M), qs, ordering, range)
    (ordering in ("usage_count", "-usage_count") || range !== nothing) || return qs, false
    qs = annotate(qs; usage_count = usage_count_annotation(M))
    if range !== nothing
        range[1] === nothing || (qs = filter(qs; usage_count__gte = range[1]))
        range[2] === nothing || (qs = filter(qs; usage_count__lte = range[2]))
    end
    qs, true
end
"Each object's usage count: from the annotation, else counted for the page's objects in one query (Wagtail's `decorate_paginated_queryset`)."
function usage_counts(objs, annotated::Bool)
    annotated && return Dict{Any,Int}(o => Int(something(getproperty(o, :usage_count), 0)) for o in objs)
    get_count_references_to_in_bulk(objs)
end

function images_index_view(req::Request; results_only::Bool = false)
    user_has_any_permission(images_policy(), req.user, ["add", "change", "delete"]) || throw(Juango.PermissionDenied())
    qs = Juango.prefetch_related(select_related(instances_user_has_any_permission_for(images_policy(), req.user, ["change", "delete"]), :collection), :renditions)
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = admin_listing_search(qs, q))   # (autocompleted, as Wagtail's generic index views)
    collections = Any[c for c in order_by(collections_user_has_any_permission_for(images_policy(), req.user, ["add", "change"]), "path")]
    cid = tryparse(Int, get(req.GET, "collection_id", ""))
    current = cid === nothing ? nothing : findfirst(c -> c.id == cid, collections)
    current_collection = current === nothing ? nothing : collections[current]
    current_collection === nothing || (qs = filter(qs; collection = current_collection.id))
    tags = String[t for t in Juango.getlist(req.GET, "tag") if !isempty(t)]
    isempty(tags) || (qs = Juango.distinct(filter(qs; tags__tag__name__in = tags)))
    ordering = get(req.GET, "ordering", "-created_at")
    orderings = isempty(q) ? IMAGE_ORDERINGS : filter(p -> !(first(p) in ("usage_count", "-usage_count")), IMAGE_ORDERINGS)
    any(p -> first(p) == ordering, orderings) || (ordering = "-created_at")
    qs, annotated = usage_count_queryset(get_image_model(), qs, ordering, usage_count_range(req))
    qs = order_by(qs, ordering, "-id")
    layout = get(req.GET, "layout", "grid") == "list" ? "list" : "grid"
    paginator = Juango.Paginator(qs, Int(get(settings, :WAGTAILIMAGES_INDEX_PAGE_SIZE, 30)))
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    index = images_url("index")
    nxt = index * (isempty(req.query_string) ? "" : "?" * req.query_string)
    counts = usage_counts(page_obj.object_list, annotated)
    rows = Any[Dict{String,Any}("image" => img, "id" => img.id, "title" => img.title, "filename" => basename(string(img.file.name)),
                                "collection" => img.collection.name, "created_at" => img.created_at,
                                "edit_url" => images_url("edit"; image_id = img.id) * "?next=" * next_quote(nxt),
                                "usage_count" => counts[img], "usage_url" => images_url("usage"; image_id = img.id),
                                "preview" => preview_rendition(img)) for img in page_obj.object_list]
    ctx = (; images = rows, page_obj = page_obj, paginator = paginator, query_string = q,
           bulk_actions = bulk_action_buttons(get_image_model()), bulk_actions_next = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
           bulk_actions_extra = Any[(current_collection === nothing ? Any[] : Any[bulk_extra("childOf", current_collection.id)])..., (isempty(q) ? Any[] : Any[bulk_extra("q", q)])...], layout = layout,
           current_ordering = ordering, orderings = Any[Dict("value" => k, "label" => gettext(v), "selected" => k == ordering) for (k, v) in orderings],
           usage_count_min = get(req.GET, "usage_count_min", ""), usage_count_max = get(req.GET, "usage_count_max", ""),
           collections = length(collections) > 1 ? Any[Dict("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true)),
                                                            "selected" => current_collection !== nothing && c.id == current_collection.id) for c in collections] : nothing,
           current_collection = current_collection,
           tags = Any[Dict("name" => t, "checked" => t in tags) for t in popular_image_tags()], current_tags = tags,
           next = nxt, results_url = images_url("index_results"),
           add_url = images_url("add_multiple") * (current_collection === nothing ? "" : "?collection_id=$(current_collection.id)"),
           prev_url = page_obj.has_previous ? images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? images_query_with(req, "p" => page_obj.number + 1) : nothing,
           list_url = images_query_with(req, "layout" => "list", "p" => nothing), grid_url = images_query_with(req, "layout" => "grid", "p" => nothing),
           can_add = user_has_permission(images_policy(), req.user, "add"))
    results_only ? render_admin(req, "images/results.html", gettext("Images"); ctx...) :
                   render_admin(req, "images/index.html", gettext("Images"); ctx...)
end
images_index_results_view(req::Request) = images_index_view(req; results_only = true)

# --- adding, editing and deleting --------------------------------------------------------------------------------

function images_add_view(req::Request)
    require_image_permission(req, "add")
    T = get_image_model()
    if req.method == "POST"
        form = image_form(T; data = req.POST, files = req.FILES, instance = T(; uploaded_by_user_id = req.user.id), user = req.user)
        if Juango.is_valid(form)
            img = save_image_form!(form; user = req.user)
            Juango.Messages.success!(req, fmt("Image '%(image_title)s' added.", (; image_title = img.title)); fail_silently = true)
            return redirect_to(images_url("index"))
        end
        Juango.Messages.error!(req, gettext("The image could not be created due to errors."); fail_silently = true)
    else
        form = image_form(T; user = req.user)
    end
    render_admin(req, "images/add.html", fmt("New: %(model_name)s", (; model_name = verbose_type_name(T))); form = form,
                 form_html = SafeString(image_form_html(form)), breadcrumbs = image_breadcrumbs(fmt("New: %(model_name)s", (; model_name = verbose_type_name(T)))))
end
image_breadcrumbs(label) = Any[Dict("url" => images_url("index"), "title" => gettext("Images")), Dict("url" => "", "title" => label)]

function images_edit_view(req::Request; image_id)
    img = admin_image(image_id)
    require_image_permission(req, "change", img)
    nxt = next_url(req)
    if req.method == "POST"
        form = image_form(typeof(img); data = req.POST, files = req.FILES, instance = img, user = req.user)
        if Juango.is_valid(form)
            img = save_image_form!(form; user = req.user)
            Juango.Messages.success!(req, fmt("Image '%(image_title)s' updated.", (; image_title = img.title)); fail_silently = true)
            return redirect_to(something(nxt, images_url("index")))
        end
        Juango.Messages.error!(req, gettext("The image could not be saved due to errors."); fail_silently = true)
    else
        form = image_form(typeof(img); instance = img, user = req.user)
    end
    filesize = try
        get_file_size(img)
    catch e
        e isa SourceImageIOError || rethrow()
        nothing
    end
    if is_stored_locally(img) && !isfile(img.file.path)
        Juango.Messages.error!(req, gettext("The source image file could not be found. Please change the source or delete the image."); fail_silently = true)
    end
    url_generator = try
        reverse_url("wagtailimages_serve"; signature = "foo", image_id = "1", filter_spec = "bar")
        images_url("url_generator"; image_id = img.id)
    catch e
        e isa NoReverseMatch || rethrow()
        nothing
    end
    render_admin(req, "images/edit.html", img.title; image = img, form = form, form_html = SafeString(image_form_html(form)),
                 next = nxt, filesize = filesize === nothing ? nothing : cms_filesizeformat(filesize), url_generator_url = url_generator,
                 delete_url = images_url("delete"; image_id = img.id), preview = preview_rendition(img, "max-800x600"),
                 can_delete = user_has_permission_for_instance(images_policy(), req.user, "delete", img),
                 usage_count_val = usage_count(img), usage_url = images_url("usage"; image_id = img.id),
                 breadcrumbs = image_breadcrumbs(img.title))
end

function images_delete_view(req::Request; image_id)
    img = admin_image(image_id)
    require_image_permission(req, "delete", img)
    usage = usage_summary(img, images_url("usage"; image_id = img.id))
    if req.method == "POST"
        usage.is_protected && throw(Juango.PermissionDenied())
        title = img.title
        Juango.delete!(img)
        Juango.Messages.success!(req, fmt("Image '%(image_title)s' deleted.", (; image_title = title)); fail_silently = true)
        return redirect_to(something(next_url(req), images_url("index")))
    end
    render_admin(req, "images/confirm_delete.html", gettext("Delete image"); image = img, next = next_url(req),
                 preview = preview_rendition(img), breadcrumbs = image_breadcrumbs(img.title), usage...)
end

"An image's usage (Wagtail's images UsageView): for users who may change images."
function images_usage_view(req::Request; image_id)
    img = admin_image(image_id)
    require_image_permission(req, "change", img)
    render_usage_view(req, img; usage_url = images_url("usage"; image_id = img.id), title = img.title, header_icon = "image",
                      per_page = something(get(settings, :WAGTAILIMAGES_USAGE_PAGE_SIZE, nothing), 20),
                      edit_url = images_url("edit"; image_id = img.id),
                      breadcrumbs = Any[Dict("url" => images_url("index"), "title" => gettext("Images")),
                                        Dict("url" => images_url("edit"; image_id = img.id), "title" => img.title),
                                        Dict("url" => "", "title" => gettext("Usage"), "sublabel" => img.title)])
end

# --- the URL generator (Wagtail's URLGeneratorView and preview) -------------------------------------------------

const URL_GENERATOR_METHODS = ["original" => "Original size", "width" => "Resize to width", "height" => "Resize to height",
                               "min" => "Resize to min", "max" => "Resize to max", "fill" => "Resize to fill"]
"The filter spec the URL generator's choices make (Wagtail's `get_filter_spec`)."
function generator_filter_spec(method, width, height, closeness)
    method in ("width",) && return "width-$width"
    method == "height" && return "height-$height"
    method in ("min", "max") && return "$method-$(width)x$height"
    method == "fill" && return "fill-$(width)x$height" * (closeness == "0" ? "" : "-c$closeness")
    String(method)
end
const INVALID_FILTER_MESSAGE = "The filter options you have selected are not valid."

"Wagtail's URLGeneratorForm: the filter, the width and height, and the closeness of a fill (only its `initial` is used)."
url_generator_form(initial) =
    Juango.Form([:filter_method => Juango.ChoiceField([k => gettext(v) for (k, v) in URL_GENERATOR_METHODS]; label = gettext("Filter")),
                 :width => Juango.IntegerField(min_value = 0, label = gettext("Width")),
                 :height => Juango.IntegerField(min_value = 0, label = gettext("Height")),
                 :closeness => Juango.IntegerField(min_value = 0, max_value = 100, label = gettext("Closeness"))];
                initial = initial)

function images_url_generator_view(req::Request; image_id, output_only::Bool = false)
    try
        reverse_url("wagtailimages_serve"; signature = "foo", image_id = "1", filter_spec = "bar")
    catch e
        e isa NoReverseMatch || rethrow()
        throw(Http404("The image serve view isn't installed"))
    end
    img = admin_image(image_id)
    # (without the change permission anywhere, the user may not use the generator at all; with it at other collections,
    # the output is told that this image isn't theirs to change)
    require_image_permission(req, "change")
    if !user_has_permission_for_instance(images_policy(), req.user, "change", img)
        output_only && return Juango.HttpResponseForbidden(gettext("You do not have permission to generate a URL for this image."))
        throw(Juango.PermissionDenied())
    end
    initial = Dict{Symbol,Any}(:filter_method => get(req.GET, "filter_method", "original"),
                               :width => haskey(req.GET, "width") ? req.GET["width"] : img.width,
                               :height => haskey(req.GET, "height") ? req.GET["height"] : img.height,
                               :closeness => get(req.GET, "closeness", "0"))
    spec = generator_filter_spec(initial[:filter_method], initial[:width], initial[:height], initial[:closeness])
    try
        filter_operations(ImageFilter(spec))
    catch e
        e isa InvalidFilterSpecError || rethrow()
        output_only && return Juango.HttpResponse("Invalid filter spec: `$spec`. $(e.msg)."; status = 400, content_type = "text/plain")
        Juango.Messages.error!(req, gettext(INVALID_FILTER_MESSAGE); fail_silently = true)
    end
    site = first(filter(objects(Site); is_default_site = true))
    site === nothing && (site = first(objects(Site)))
    root = site === nothing ? "" : site_root_url(site)
    sig = generate_signature(img.id, spec)
    url = reverse_url("wagtailimages_serve"; signature = sig, image_id = string(img.id), filter_spec = spec)
    ctx = (; image = img, form = url_generator_form(initial), data = Dict(string(k) => string(v) for (k, v) in initial),
           filter_spec = spec, result_url = root * url, preview_url = images_url("preview"; image_id = img.id, filter_spec = spec),
           methods = Any[Dict("value" => k, "label" => gettext(v), "selected" => k == initial[:filter_method]) for (k, v) in URL_GENERATOR_METHODS],
           output_url = images_url("url_generator_output"; image_id = img.id),
           message_labels = "{\"400\": \"" * gettext(INVALID_FILTER_MESSAGE) * "\"}")
    output_only ? render_admin(req, "images/url_generator_output.html", gettext("Generate URL"); ctx...) :
                  render_admin(req, "images/url_generator.html", gettext("Generate URL"); breadcrumbs = image_breadcrumbs(img.title), ctx...)
end
images_url_generator_output_view(req::Request; image_id) = images_url_generator_view(req; image_id = image_id, output_only = true)

function images_preview_view(req::Request; image_id, filter_spec)
    img = admin_image(image_id)
    require_image_permission(req, "change", img)
    f = ImageFilter(filter_spec)
    allowed = Set(first.(URL_GENERATOR_METHODS))
    try
        any(op -> !(op.method in allowed), filter_operations(f)) &&
            return Juango.HttpResponse("Invalid filter spec: " * filter_spec; status = 400, content_type = "text/plain")
    catch e
        e isa InvalidFilterSpecError || rethrow()
        return Juango.HttpResponse("Invalid filter spec: " * filter_spec; status = 400, content_type = "text/plain")
    end
    bytes, format = run_filter(f, img, image_bytes(img))
    Juango.HttpResponse(bytes; content_type = format == "svg" ? "image/svg+xml" : "image/" * format)
end

# --- templates rendered into JSON responses ----------------------------------------------------------------------

"A template's HTML for a JSON response (Wagtail's `render_to_string` in a modal step or the multiple uploader)."
render_fragment(req, template, ctx) =
    String(copy(render(req, ADMIN_TEMPLATES * template, merge!(admin_context(req, ""), Dict{String,Any}(string(k) => v for (k, v) in ctx))).body))

# --- uploading several (Wagtail's multiple upload views) -----------------------------------------------------------

multi_prefix(img) = "image-$(img.id)"
multi_edit_form_html(req, img, form) =
    render_fragment(req, "images/multiple/edit_form.html",
                     Dict{String,Any}("image" => img, "form" => form, "form_html" => SafeString(image_form_html(form)),
                                      "edit_action" => images_url("edit_multiple"; image_id = img.id),
                                      "delete_action" => images_url("delete_multiple"; image_id = img.id)))

function images_add_multiple_view(req::Request)
    require_image_permission(req, "add")
    T = get_image_model()
    if req.method == "POST"
        haskey(req.FILES, "files[]") || return Juango.HttpResponseBadRequest("Must upload a file")
        up = req.FILES["files[]"]
        data = Juango.QueryDict(Dict("title" => get(req.POST, "title", up.name), "collection" => get(req.POST, "collection", "")))
        files = Juango.FileDict(Dict("file" => [up]))
        form = image_form(T; data = data, files = files, instance = T(), user = req.user)
        if Juango.is_valid(form)
            img = save_image_form!(form; user = req.user)
            edit_form = image_form(T; instance = img, user = req.user, prefix = multi_prefix(img), multi = true)
            out = Dict{String,Any}("success" => true, "image_id" => img.id, "form" => multi_edit_form_html(req, img, edit_form))
            dups = image_duplicates(img, req.user)
            if isempty(dups)
                out["duplicate"] = false
            else
                out["duplicate"] = true
                out["confirm_duplicate_upload"] = render_fragment(req, "images/confirm_duplicate_upload.html",
                    Dict{String,Any}("image" => img, "existing_image" => dups[1], "existing_preview" => preview_rendition(dups[1]),
                                     "delete_action" => images_url("delete_multiple"; image_id = img.id)))
            end
            return Juango.JsonResponse(out)
        end
        msgs = get(form.errors, :file, String[])
        isempty(msgs) && (msgs = String[e for (_, es) in form.errors for e in es])
        return Juango.JsonResponse(Dict{String,Any}("success" => false, "error_message" => join(msgs, "\n")))
    end
    form = image_form(T; user = req.user)
    colls = Any[c for c in order_by(collections_user_has_permission_for(images_policy(), req.user, "add"), "path")]
    sel = get(req.GET, "collection_id", "")
    title_field = Juango.findfield(modelmeta(T), :title)
    render_admin(req, "images/multiple/add.html", gettext("Add images"); help_text = image_file_help_text(),
                 collections = length(colls) < 2 ? nothing : Any[Dict("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true)),
                                                                       "selected" => string(c.id) == sel) for c in colls],
                 selected_collection_id = sel, max_filesize = max_upload_size(), max_title_length = title_field === nothing ? 255 : title_field.max_length,
                 allowed_extensions = allowed_image_extensions(), accept_attributes = image_accept_attribute(),
                 error_max_file_size = image_file_too_large_text(), error_accepted_file_types = image_bad_extension_text(),
                 upload_url = images_url("add_multiple"), breadcrumbs = image_breadcrumbs(gettext("Add images")))
end

"The images the user may choose with the same file as `img` (Wagtail's `find_image_duplicates`)."
image_duplicates(img, user) =
    collect(filter(exclude(instances_user_has_permission_for(images_policy(), user, "choose"); id = img.id); file_hash = img.file_hash))

function images_edit_multiple_view(req::Request; image_id)
    req.method == "POST" || return Juango.HttpResponseNotAllowed(["POST"])
    img = admin_image(image_id)
    require_image_permission(req, "change", img)
    form = image_form(typeof(img); data = req.POST, files = req.FILES, instance = img, user = req.user, prefix = multi_prefix(img), multi = true)
    if Juango.is_valid(form)
        save_image_form!(form; user = req.user)
        return Juango.JsonResponse(Dict{String,Any}("success" => true, "image_id" => img.id))
    end
    html = multi_edit_form_html(req, img, form)
    Juango.JsonResponse(Dict{String,Any}("success" => false, "image_id" => img.id, "form" => html))
end

function images_delete_multiple_view(req::Request; image_id)
    req.method == "POST" || return Juango.HttpResponseNotAllowed(["POST"])
    img = admin_image(image_id)
    require_image_permission(req, "delete", img)
    id = img.id
    Juango.delete!(img)
    Juango.JsonResponse(Dict{String,Any}("success" => true, "image_id" => id))
end

# --- the chooser (Wagtail's ImageChooserViewSet), as modal steps: JSON with the step's HTML -------------------------

"A modal step's response, as Wagtail's `render_modal_workflow`: `{\"html\": ..., <json_data>...}`."
function modal_response(req, template, ctx; json_data = Dict{String,Any}())
    out = Dict{String,Any}(json_data)
    template === nothing || (out["html"] = render_fragment(req, template, ctx))
    Juango.JsonResponse(out)
end

"The chooser's own parameters, kept on its links (Wagtail's `preserve_url_parameters`)."
chooser_params(req) = [k => v for (k, v) in pairs(req.GET) if k in ("multiple", "select_format", "layout")]
with_chooser_params(req, url) = (ps = chooser_params(req); isempty(ps) ? url : url * "?" * join([Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in ps], "&"))

"What a chosen image's response carries (Wagtail's `get_chosen_response_data`: the id as text, as its generic chooser's)."
function chosen_data(img; preview_filter = "max-165x165")
    p = preview_rendition(img, preview_filter)
    Dict{String,Any}("id" => string(img.id), "title" => img.title, "edit_url" => images_url("edit"; image_id = img.id),
                     "preview" => Dict{String,Any}("url" => p["url"], "width" => p["width"], "height" => p["height"]),
                     "default_alt_text" => default_alt_text(img))
end
"The chosen step; with `?multiple`, its result is a list (of one)."
chosen_response(req, img) =
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen",
                                         "result" => isempty(get(req.GET, "multiple", "")) ? chosen_data(img) : Any[chosen_data(img)]))

"When an image was made, for people (Wagtail's `timesince_simple`): \"Just now\", or \"3 days ago\"."
function created_display(d)
    d === nothing && return ""
    t = String(first(split(Juango.timesince(d), ",")))
    replace(t, ' ' => ' ') == "0 minutes" ? gettext("Just now") : fmt("%(time_period)s ago", (; time_period = t))
end

"The chooser's upload form (Wagtail's creation form): `nothing` when the user may not add images."
chooser_upload_form(req) = user_has_permission(images_policy(), req.user, "add") ?
                           image_form(get_image_model(); user = req.user, prefix = "image-chooser-upload") : nothing
creation_form_context(req, form) =
    Dict{String,Any}("form" => form, "upload_form" => form, "upload_form_html" => form === nothing ? nothing : SafeString(image_form_html(form)),
                     "upload_url" => with_chooser_params(req, admin_url("image_chooser_upload")))

function image_chooser_context(req)
    qs = Juango.prefetch_related(select_related(instances_user_has_any_permission_for(images_policy(), req.user, ["choose"]), :collection), :renditions)
    tag = get(req.GET, "tag", "")
    isempty(tag) || (qs = filter(qs; tags__tag__name = tag))
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = search_filter(qs, q; autocomplete = true))
    cid = tryparse(Int, get(req.GET, "collection_id", ""))
    cid === nothing || (qs = filter(qs; collection = cid))
    qs = run_hook_queryset("construct_image_chooser_queryset", order_by(qs, "-created_at", "-id"), req)
    # (a page that isn't one is a 404, as Wagtail's chooser's)
    page_obj = try
        Juango.page(Juango.Paginator(qs, Int(get(settings, :WAGTAILIMAGES_CHOOSER_PAGE_SIZE, 20))), get(req.GET, "p", "1"))
    catch e
        (e isa Juango.PageNotAnInteger || e isa Juango.EmptyPage) || rethrow()
        throw(Http404("Invalid page"))
    end
    chosen_name = get(req.GET, "select_format", "") != "" ? "image_select_format" : "image_chosen"
    colls = Any[c for c in order_by(collections_user_has_permission_for(images_policy(), req.user, "choose"), "path")]
    counts = get(req.GET, "layout", "grid") == "list" ? usage_counts(page_obj.object_list, false) : nothing   # (the list's usage column)
    merge!(Dict{String,Any}(
        "results" => Any[img for img in page_obj.object_list],
        "rows" => Any[Dict{String,Any}("image" => img, "id" => img.id, "title" => img.title, "collection" => img.collection.name,
                                       "created_at" => img.created_at, "created" => created_display(img.created_at),
                                       "filename" => basename(string(img.file.name)),
                                       "usage_count" => counts === nothing ? nothing : counts[img],
                                       "chosen_url" => with_chooser_params(req, admin_url(chosen_name; image_id = img.id)),
                                       "preview" => preview_rendition(img)) for img in page_obj.object_list],
        "page_obj" => page_obj, "query_string" => q, "search_query" => q, "is_searching" => !isempty(q), "current_tag" => tag,
        "popular_tags" => popular_image_tags(), "layout" => get(req.GET, "layout", "grid") == "list" ? "list" : "grid",
        "collections" => length(colls) < 2 ? nothing : Any[Dict("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true)),
                                                                 "selected" => c.id == cid) for c in colls],
        "results_url" => with_chooser_params(req, admin_url("image_chooser_results")),
        # (`?multiple`: a box for each, and a button that chooses those ticked: Wagtail's multiple choice mode)
        "multiple" => !isempty(get(req.GET, "multiple", "")), "chosen_multiple_url" => admin_url("image_chosen_multiple"),
        "prev_url" => page_obj.has_previous ? admin_url("image_chooser_results") * images_query_with(req, "p" => page_obj.number - 1) : nothing,
        "next_page_url" => page_obj.has_next ? admin_url("image_chooser_results") * images_query_with(req, "p" => page_obj.number + 1) : nothing),
        creation_form_context(req, chooser_upload_form(req)))
end
"Run a hook that may replace a queryset (Wagtail's `construct_*_queryset` hooks: each gets the queryset and the request)."
function run_hook_queryset(name, qs, req)
    for f in get_hooks(name)
        r = f(qs, req)
        r === nothing || (qs = r)
    end
    qs
end

image_chooser_view(req::Request) =
    modal_response(req, "images/chooser/chooser.html", image_chooser_context(req); json_data = Dict{String,Any}("step" => "choose"))
function image_chooser_results_view(req::Request)
    ctx = image_chooser_context(req)
    render_admin(req, "images/chooser/results.html", ""; (Symbol(k) => v for (k, v) in ctx)...)
end

function image_chosen_view(req::Request; image_id)
    img = admin_image(image_id)
    require_image_permission(req, "choose", img)
    chosen_response(req, img)
end
function image_chosen_multiple_view(req::Request)
    ids = Int[i for i in (tryparse(Int, s) for s in Juango.getlist(req.GET, "id")) if i !== nothing]
    imgs = filter(instances_user_has_any_permission_for(images_policy(), req.user, ["choose"]); id__in = ids)
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen", "result" => Any[chosen_data(img) for img in imgs]))
end

"Wagtail's ImageInsertionForm: the format, the alt text, or that the image is decorative."
function insertion_form(data = nothing; initial = Dict{Symbol,Any}())
    Juango.Form([:format => Juango.ChoiceField([f.name => f.label for f in get_image_formats()]; label = gettext("Format"), widget = :radio),
                 :image_is_decorative => Juango.BooleanField(blank = true, label = gettext("Image is decorative")),
                 :alt_text => Juango.CharField(max_length = nothing, required = false, label = gettext("Alt text"))];
                data = data, initial = initial, prefix = "image-chooser-insertion", clean = insertion_clean)
end
function insertion_clean(form)
    cd = form.cleaned_data
    if get(cd, :image_is_decorative, false) === true
        cd[:alt_text] = ""
    elseif isempty(something(get(cd, :alt_text, ""), ""))
        Juango.add_error!(form, :alt_text, gettext("Please add some alt text for your image or mark it as decorative"))
    end
end
select_format_response(req, img, form) =
    modal_response(req, "images/chooser/select_format.html",
                   Dict{String,Any}("image" => img, "form" => form, "preview" => preview_rendition(img),
                                    "select_format_action_url" => with_chooser_params(req, admin_url("image_select_format"; image_id = img.id)));
                   json_data = Dict{String,Any}("step" => "select_format"))

function image_select_format_view(req::Request; image_id)
    img = admin_image(image_id)
    require_image_permission(req, "choose", img)
    if req.method == "POST"
        form = insertion_form(req.POST; initial = Dict{Symbol,Any}(:alt_text => default_alt_text(img)))
        if Juango.is_valid(form)
            f = get_image_format(form.cleaned_data[:format])
            alt = form.cleaned_data[:alt_text]
            data = chosen_data(img; preview_filter = f.filter_spec)
            merge!(data, Dict{String,Any}("format" => f.name, "alt" => alt, "class" => f.classname, "html" => image_to_editor_html(f, img, alt)))
            return Juango.JsonResponse(Dict{String,Any}("step" => "chosen", "result" => data))
        end
        return select_format_response(req, img, form)
    end
    initial = Dict{Symbol,Any}(:alt_text => default_alt_text(img))
    for (k, v) in pairs(req.GET)
        initial[Symbol(k)] = v
    end
    initial[:image_is_decorative] = initial[:alt_text] == ""
    select_format_response(req, img, insertion_form(; initial = initial))
end

"The chooser's creation form again (Wagtail's `reshow_creation_form` step): empty for a GET, with its errors after a POST."
reshow_creation_form(req, form) =
    modal_response(req, "images/chooser/creation_form.html", creation_form_context(req, form);
                   json_data = Dict{String,Any}("step" => "reshow_creation_form"))

function image_chooser_upload_view(req::Request)
    require_image_permission(req, "add")
    T = get_image_model()
    req.method == "POST" || return reshow_creation_form(req, chooser_upload_form(req))
    form = image_form(T; data = req.POST, files = req.FILES, instance = T(; uploaded_by_user_id = req.user.id), user = req.user,
                      prefix = "image-chooser-upload")
    Juango.is_valid(form) || return reshow_creation_form(req, form)
    img = save_image_form!(form; user = req.user)
    dups = image_duplicates(img, req.user)
    if !isempty(dups)
        name = get(req.GET, "select_format", "") != "" ? "image_select_format" : "image_chosen"
        choose_existing = with_chooser_params(req, admin_url(name; image_id = dups[1].id))
        html = render_fragment(req, "images/chooser/confirm_duplicate_upload.html",
            Dict{String,Any}("new_image" => img, "existing_image" => dups[1], "new_preview" => preview_rendition(img),
                             "existing_preview" => preview_rendition(dups[1]),
                             "confirm_duplicate_upload_action" => with_chooser_params(req, admin_url(name; image_id = img.id)),
                             "cancel_duplicate_upload_action" => images_url("delete"; image_id = img.id) * "?" *
                                                                 Juango.urlencode(["next" => choose_existing])))
        return Juango.JsonResponse(Dict{String,Any}("step" => "duplicate_found", "htmlFragment" => html))
    end
    if get(req.GET, "select_format", "") != ""
        return select_format_response(req, img, insertion_form(; initial = Dict{Symbol,Any}(:alt_text => default_alt_text(img))))
    end
    chosen_response(req, img)
end

# --- the URLs -------------------------------------------------------------------------------------------------------

function cms_image_admin_urls(v)
    Any[
        Juango.path("images/", v(images_index_view); name = "images_index"),
        Juango.path("images/results/", v(images_index_results_view); name = "images_index_results"),
        Juango.path("images/<int:image_id>/", v(images_edit_view); name = "images_edit"),
        Juango.path("images/<int:image_id>/delete/", v(images_delete_view); name = "images_delete"),
        Juango.path("images/usage/<int:image_id>/", v(images_usage_view); name = "images_usage"),
        Juango.path("images/<int:image_id>/generate_url/", v(images_url_generator_view); name = "images_url_generator"),
        Juango.path("images/<int:image_id>/generate_url/output/", v(images_url_generator_output_view); name = "images_url_generator_output"),
        Juango.path("images/<int:image_id>/preview/<str:filter_spec>/", v(images_preview_view); name = "images_preview"),
        Juango.path("images/add/", v(images_add_view); name = "images_add"),
        Juango.path("images/multiple/add/", v(images_add_multiple_view); name = "images_add_multiple"),
        Juango.path("images/multiple/<int:image_id>/", v(images_edit_multiple_view); name = "images_edit_multiple"),
        Juango.path("images/multiple/<int:image_id>/delete/", v(images_delete_multiple_view); name = "images_delete_multiple"),
        Juango.path("images/chooser/", v(image_chooser_view); name = "image_chooser"),
        Juango.path("images/chooser/results/", v(image_chooser_results_view); name = "image_chooser_results"),
        Juango.path("images/chooser/chosen/<int:image_id>/", v(image_chosen_view); name = "image_chosen"),
        Juango.path("images/chooser/chosen-multiple/", v(image_chosen_multiple_view); name = "image_chosen_multiple"),
        Juango.path("images/chooser/<int:image_id>/select_format/", v(image_select_format_view); name = "image_select_format"),
        Juango.path("images/chooser/upload/", v(image_chooser_upload_view); name = "image_chooser_upload"),
    ]
end
