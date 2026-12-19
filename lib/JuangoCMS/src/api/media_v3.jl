# The v3 images and documents endpoints (Wagtail's wagtail/images/api/v3 and wagtail/documents/api/v3), under
# `cms_api_v3_urls()`'s "images/" and "documents/":
#
#     GET    images/  documents/              listing: field filters, ?order, ?search, ?limit, ?offset (open to anyone)
#     GET    images/<id>/  documents/<id>/    detail (open to anyone)
#     POST   images/  documents/              create (201): a multipart form, `file` and the fields (`collection_id`)
#     PATCH  images/<id>/  documents/<id>/    update the fields given (JSON); the file isn't replaced
#     DELETE images/<id>/  documents/<id>/    delete (204)
#
# Objects in collections the request may not see (privacy) are left out. Writes go through the admin's forms
# (`image_form`, `document_form`), with their checks (the upload's size and type, the collections the user may use).

"The fields every image listing can be filtered and ordered by (Wagtail's `BASE_IMAGE_READ_FIELDS`)."
const MV3_IMAGE_READ_FIELDS = ["id", "title", "width", "height"]
const MV3_DOCUMENT_READ_FIELDS = ["id", "title"]
const MV3_LIST_PARAMS = Set(["limit", "offset", "order", "search", "search_operator", "rich_text_format", "fields"])

mv3_is_image(@nospecialize(T)) = T === get_image_model()
mv3_policy(@nospecialize(T)) = mv3_is_image(T) ? image_permission_policy() : document_permission_policy()
mv3_name(@nospecialize(T)) = mv3_is_image(T) ? "image" : "document"
"The model's own writable fields (Wagtail's `BASE_IMAGE_FIELDS`/`BASE_DOCUMENT_FIELDS`: `admin_form_fields` but the file and tags), and its writable API fields."
function mv3_writable(@nospecialize(T))
    base = mv3_is_image(T) ? [:title, :file, :description, :collection, :tags, :focal_point_x, :focal_point_y, :focal_point_width, :focal_point_height] :
                             [:title, :file, :collection, :tags]
    names = String[string(n) for n in something(page_option(T, :admin_form_fields, nothing), base) if !(Symbol(n) in (:file, :tags))]
    unique!(vcat(names, sv3_writable_names(T)))
end
"The objects a request may see (Wagtail's `get_images_queryset`): not in restricted collections, by id."
mv3_queryset(req, @nospecialize(T)) = exclude(order_by(objects(T), "id"), Q(collection__in = collect(get_restricted_collection_ids(req))))
function mv3_object(@nospecialize(T), id; qs = objects(T))
    i = tryparse(Int, string(id))
    o = i === nothing ? nothing : first(filter(qs; id = i))
    o === nothing && throw(Http404("No $(nameof(T)) matches the given query."))
    o
end
mv3_require_any(req, @nospecialize(T), actions) = user_has_any_permission(mv3_policy(T), req.user, actions) || throw(Juango.PermissionDenied())

"An image or document as the API shows it (Wagtail's `ImageSchema`/`DocumentSchema` and their `api_fields`)."
function mv3_representation(req, @nospecialize(o); fmt = sv3_rich_text_format(req))
    T = typeof(o)
    d = ODict{String,Any}("id" => o.id, "title" => o.title)
    if mv3_is_image(T)
        d["width"] = o.width
        d["height"] = o.height
        Juango.findfield(modelmeta(T), :description) === nothing || (d["description"] = o.description)
    end
    d["collection"] = sv3_related(o.collection)
    if mv3_is_image(T)
        for k in (:focal_point_x, :focal_point_y, :focal_point_width, :focal_point_height)
            d[string(k)] = getproperty(o, k)
        end
    end
    sv3_api_fields!(d, o, fmt)
    file = o.file
    has_file = file !== nothing && !isempty(string(file.name))
    # (Wagtail's: an image's file URL, as its storage gives it; a document's URL made absolute, with WAGTAILAPI_BASE_URL or
    # the site's root URL, else the request's host, as `detail_url`)
    download = !has_file ? nothing : mv3_is_image(T) ? file.url : sv3_absolute_url(req, document_url(o))
    d["meta"] = ODict{String,Any}("type" => sv3_label(T),
                                  "detail_url" => sv3_full_url(req, "cmsapi_v3:detail_" * mv3_name(T); Symbol(mv3_name(T) * "_id") => o.id),
                                  "tags" => String[string(n) for n in Juango.tag_names(o)], "download_url" => download)
    d
end
mv3_json(req, o; status = 200) = sv3_json(mv3_representation(req, o); status = status)

"""
A collection the payload names when the admin's form hides its only choice (Wagtail's `_restore_hidden_collection_field`):
it must be that choice, else a 422 at `collection`.
"""
function mv3_check_hidden_collection(@nospecialize(T), form, data, user)
    haskey(data, "collection") || return
    any(f -> f.name === :collection, form.fields) && return
    allowed = Set(string(c.id) for c in collections_user_has_permission_for(mv3_policy(T), user, "add"))
    string(data["collection"]) in allowed && return
    throw(APIValidationError(Any[ODict{String,Any}("type" => "invalid_choice", "loc" => Any["collection"],
                                                   "msg" => "Select a valid choice. That choice is not one of the available choices.")]))
end

"The admin's form of the model (Wagtail's `get_image_form`/`get_document_form`)."
mv3_form(@nospecialize(T); kw...) = mv3_is_image(T) ? image_form(T; kw...) : document_form(T; kw...)
mv3_save_form!(@nospecialize(T), form, user) = mv3_is_image(T) ? save_image_form!(form; user = user) : save_document_form!(form; user = user)
"A field's value as a form takes it (a foreign key's key)."
mv3_form_value(v) = v === nothing ? "" : v isa Bool ? (v ? "true" : "false") : v isa AbstractDict ? string(get(v, "id", "")) : string(v)

function mv3_listing_or_create(req; model)
    T = model()
    req.method == "POST" && return mv3_create(req, T)
    req.method == "GET" || return sv3_method_not_allowed(["GET", "POST"])
    base = mv3_is_image(T) ? MV3_IMAGE_READ_FIELDS : MV3_DOCUMENT_READ_FIELDS
    qs = select_related(mv3_queryset(req, T), :collection)       # (each item shows its collection)
    qs = sv3_base_field_filters(req, T, qs, base, MV3_LIST_PARAMS)
    qs = sv3_base_ordering(req, T, qs, base)
    qs = sv3_search(req, T, qs)
    fmt = sv3_rich_text_format(req)
    sv3_json(sv3_paginate(req, qs isa Juango.QuerySet ? qs : collect(qs), o -> mv3_representation(req, o; fmt = fmt);
                          prepare = os -> sv3_prefetch!(os; all_tags = true)))
end

function mv3_detail(req; model, kw...)
    T = model()
    id = first(values(kw))
    req.method == "GET" && return mv3_json(req, mv3_object(T, id; qs = mv3_queryset(req, T)))
    api_bearer_required(req)
    req.method == "PATCH" && return mv3_update(req, T, id)
    req.method == "DELETE" && return mv3_delete(req, T, id)
    sv3_method_not_allowed(["GET", "PATCH", "DELETE"])
end

"Create (Wagtail's `create_image`/`create_document`): a multipart form with the file and the fields, through the admin's form."
function mv3_create(req, @nospecialize(T))
    api_bearer_required(req)
    mv3_require_any(req, T, ["add"])
    up = get(req.FILES, "file", nothing)
    up isa AbstractVector && (up = isempty(up) ? nothing : first(up))
    up === nothing && sv3_invalid("missing", ("body", "file"), "Field required")
    writable = mv3_writable(T)
    data = Dict{String,Any}()
    for k in keys(req.POST)
        name = k == "collection_id" ? "collection" : k
        name in writable || continue
        data[name] = get(req.POST, k, "")
    end
    haskey(data, "title") || sv3_invalid("missing", ("body", "data", "title"), "Field required")
    instance = T()
    instance.uploaded_by_user_id = req.user.id
    form = mv3_form(T; data = data, files = Dict{String,Any}("file" => up), instance = instance, user = req.user,
                    fields = Symbol[:file; Symbol[Symbol(n) for n in writable if Juango.findfield(modelmeta(T), Symbol(n)) !== nothing]])
    mv3_check_hidden_collection(T, form, data, req.user)
    Juango.is_valid(form) || throw(sv3_form_errors(form))
    obj = atomic() do
        o = mv3_save_form!(T, form, req.user)
        log_action(o, "wagtail.create"; user = req.user)
        o
    end
    mv3_json(req, get(objects(T); id = obj.id); status = 201)
end

"Update (Wagtail's `update_image`/`update_document`): the fields the JSON body gives, through the admin's form."
function mv3_update(req, @nospecialize(T), id)
    body = sv3_body(req)
    mv3_require_any(req, T, ["add", "change"])      # (an uploader with add may edit their own)
    obj = mv3_object(T, id)
    user_has_permission_for_instance(mv3_policy(T), req.user, "change", obj) ||
        throw(Juango.PermissionDenied("You do not have permission to perform the 'edit' action on this object."))
    writable = mv3_writable(T)
    data = Dict{String,Any}()
    for (k, v) in body
        name = k == "collection_id" ? "collection" : k
        name in writable || continue
        data[name] = mv3_form_value(v)
    end
    names = Symbol[Symbol(n) for n in keys(data) if Juango.findfield(modelmeta(T), Symbol(n)) !== nothing]
    form = mv3_form(T; data = data, instance = obj, user = req.user, fields = names)
    if !haskey(data, "collection") && any(f -> f.name === :collection, form.fields)
        data["collection"] = string(obj.collection_id)
        form = mv3_form(T; data = data, instance = obj, user = req.user, fields = names)
    end
    mv3_check_hidden_collection(T, form, data, req.user)
    Juango.is_valid(form) || throw(sv3_form_errors(form))
    atomic() do
        o = mv3_save_form!(T, form, req.user)
        log_action(o, "wagtail.edit"; user = req.user)
    end
    mv3_json(req, get(objects(T); id = obj.id))
end

function mv3_delete(req, @nospecialize(T), id)
    mv3_require_any(req, T, ["add", "delete"])      # (an uploader with add may delete their own)
    obj = mv3_object(T, id)
    user_has_permission_for_instance(mv3_policy(T), req.user, "delete", obj) ||
        throw(Juango.PermissionDenied("You do not have permission to perform the 'delete' action on this object."))
    atomic() do
        log_action(obj, "wagtail.delete"; user = req.user, deleted = true)
        Juango.delete!(obj)
    end
    HttpResponse(""; status = 204)
end

"The images and documents endpoints' URL patterns (under `cms_api_v3_urls()`)."
function mv3_urlpatterns()
    p = Juango.path
    pats = Any[]
    for (name, model) in (("image", get_image_model), ("document", get_document_model))
        list = sv3_view(mv3_listing_or_create; anonymous = true, model = model)
        detail = sv3_view(mv3_detail; anonymous = true, model = model)
        append!(pats, Any[
            p("$(name)s/", list; name = "list_$(name)s"),
            p("$(name)s/", list; name = "create_$name"),
            p("$(name)s/<str:$(name)_id>/", detail; name = "detail_$name"),
            p("$(name)s/<str:$(name)_id>/", detail; name = "update_$name"),
            p("$(name)s/<str:$(name)_id>/", detail; name = "delete_$name"),
        ])
    end
    pats
end
