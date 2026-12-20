# The document library's admin (Wagtail's wagtail.documents views): a listing of the documents (searched, filtered by
# collection and tag, ordered), adding one or several, editing (with a new file), deleting, the document chooser the
# editor opens (StreamField blocks, ForeignKeys to documents, rich text links), and its permission policy.

"""
    document_permission_policy()

The document library's policy (Wagtail's `permission_policy` for documents): permissions given at collections
(`add_document`, `change_document`, `choose_document`), and whoever may add documents may change and delete the ones
they uploaded.
"""
document_permission_policy() = CollectionOwnershipPermissionPolicy(get_document_model(); auth_model = Document, owner_field_name = :uploaded_by_user)
documents_policy() = document_permission_policy()

# --- uploads: Wagtail's WagtailDocumentField ------------------------------------------------------------------------

"""
    DocumentFileField()

The upload checks of a document's file (Wagtail's `WagtailDocumentField`), from the settings when it's made:
`WAGTAILDOCS_EXTENSIONS` (the formats named in its help text) and `WAGTAILDOCS_MAX_UPLOAD_SIZE` (default no limit).
`check_document_file_size(field, upload)` throws a `ValidationError` (code `file_too_large`) for a file too big.
"""
struct DocumentFileField
    allowed_document_extensions::Union{Nothing,Vector{String}}
    max_upload_size::Union{Nothing,Int}
    max_upload_size_text::String
    supported_formats_text::Union{Nothing,String}
    help_text::String
    error_messages::Dict{String,String}
end
function DocumentFileField()
    exts = get(settings, :WAGTAILDOCS_EXTENSIONS, nothing)
    exts = exts === nothing ? nothing : String[string(e) for e in exts]
    m = get(settings, :WAGTAILDOCS_MAX_UPLOAD_SIZE, nothing)
    mtext = cms_filesizeformat(something(m, 0))
    formats = exts === nothing ? nothing : uppercase(join(exts, ", "))
    hints = String[]
    formats === nothing || push!(hints, fmt("Supported formats: %(supported_formats)s.", (; supported_formats = formats)))
    m === nothing || push!(hints, fmt("Maximum filesize: %(max_upload_size)s.", (; max_upload_size = mtext)))
    errs = Dict{String,String}(
        "invalid_document_extension" => formats === nothing ? gettext("Not a supported document format.") :
            fmt("Not a supported document format. Supported formats: %(supported_formats)s.", (; supported_formats = formats)),
        "file_too_large" => gettext("This file is too big (%(file_size)s). Maximum filesize %(max_filesize)s."),
        "file_too_large_unknown_size" => fmt("This file is too big. Maximum filesize %(max_filesize)s.", (; max_filesize = mtext)))
    DocumentFileField(exts, m === nothing ? nothing : Int(m), mtext, formats, join(hints, " "), errs)
end
"Throw a `ValidationError` (code `file_too_large`) when the upload is bigger than the field's `max_upload_size`."
function check_document_file_size(f::DocumentFileField, up)
    f.max_upload_size === nothing && return nothing
    up.size > f.max_upload_size &&
        throw(ValidationError(Juango.interpolate(f.error_messages["file_too_large"],
                                                 Dict{String,Any}("file_size" => cms_filesizeformat(up.size), "max_filesize" => f.max_upload_size_text));
                              code = "file_too_large"))
    nothing
end
"The upload, checked (Wagtail's `WagtailDocumentField.to_python`); nothing for none."
function to_python(f::DocumentFileField, data)
    data === nothing && return nothing
    check_document_file_size(f, data)
    data
end

# --- the document form (Wagtail's BaseDocumentForm and get_document_form) -------------------------------------------

"The document form's checks (and its collections): the upload's size, and the tags' lengths."
struct DocumentFormClean
    collections::Vector{Any}
    base::AdminFormClass
end
DocumentFormClean(colls) = DocumentFormClean(colls, get_document_base_form())
"""
    get_document_base_form() -> AdminFormClass

The admin document forms' base (Wagtail's `get_document_base_form`): the `WAGTAILDOCS_DOCUMENT_FORM_BASE` setting, an
`AdminFormClass` (see `get_image_base_form`); by default one with nothing (Wagtail's BaseDocumentForm).
"""
function get_document_base_form()
    b = get(settings, :WAGTAILDOCS_DOCUMENT_FORM_BASE, nothing)
    b === nothing || b == "" ? AdminFormClass(; name = "BaseDocumentForm") : b::AdminFormClass
end
function (c::DocumentFormClean)(form)
    up = get(form.cleaned_data, :file, nothing)
    if up isa Juango.UploadedFile
        try
            check_document_file_size(DocumentFileField(), up)
        catch e
            e isa ValidationError || rethrow()
            Juango.add_error!(form, :file, first(messages_of(e)))
        end
    end
    tags = get(form.cleaned_data, :tags, nothing)
    if tags isa AbstractVector && any(t -> length(t) > 100, tags)
        Juango.add_error!(form, :tags, fmt("Tag(s) %(value_too_long)s are over %(max_tag_length)d characters.",
                                           (; value_too_long = join([t for t in tags if length(t) > 100], ", "), max_tag_length = 100)))
    end
    run_form_class_clean!(c.base, form)
end
document_form_collections(form) = form.clean isa DocumentFormClean ? form.clean.collections : Any[]

"""
    document_form(T = get_document_model(); data = nothing, files = nothing, instance = nothing, user = nothing,
                  prefix = "", multi = false, fields = nothing) -> Form

The admin's form for a document (Wagtail's `get_document_form`): the model's `admin_form_fields` (or `fields`), always
with its collection, which offers the collections the user may add documents to (and the document's own); with only
one, the field is left out and the document goes there. `multi` is the multiple uploader's edit form, without the file.
"""
function document_form(@nospecialize(T) = get_document_model(); data = nothing, files = nothing, instance = nothing, user = nothing,
                       prefix::AbstractString = "", multi::Bool = false, fields = nothing)
    names = Symbol[Symbol(n) for n in (fields === nothing ? something(page_option(T, :admin_form_fields, nothing), [:title, :file, :collection, :tags]) : fields)]
    :collection in names || push!(names, :collection)
    multi && filter!(!=(:file), names)
    colls = Any[c for c in (user === nothing ? objects(Collection) : collections_user_has_permission_for(documents_policy(), user, "add"))]
    if instance !== nothing && instance.id !== nothing && !any(c -> c.id == instance.collection_id, colls)
        own = first(filter(objects(Collection); id = instance.collection_id))
        own === nothing || push!(colls, own)
    end
    sort!(colls; by = c -> c.path)
    isempty(colls) && throw(ErrorException("Cannot construct a document form for a user with no collection permissions"))
    length(colls) == 1 && filter!(!=(:collection), names)
    widgets = Dict{Symbol,Any}()
    if :file in names
        attrs = Dict("data-controller" => "w-sync", "data-action" => "input->w-sync#apply", "data-w-sync-bubbles-param" => "true",
                     "data-w-sync-name-value" => "wagtail:documents-upload", "data-w-sync-normalize-value" => "true")
        :title in names && (attrs["data-w-sync-target-value"] = "#" * (isempty(prefix) ? "id_" : "id_" * prefix * "-") * "title")
        widgets[:file] = Juango.FileInput(attrs)
    end
    length(colls) > 1 && (widgets[:collection] = CollectionSelect(colls))
    base = get_document_base_form()                   # (WAGTAILDOCS_DOCUMENT_FORM_BASE: its widgets win, its fields are added)
    for (k, w) in base.widgets
        k in names && k !== :tags && (widgets[k] = w)
    end
    # (the tags are a generic relation: a TagField, saved by save_document_form!)
    # (of the model's tag model: a custom image or document model's TaggableManager may have one of its own)
    extra = :tags in names ? Pair{Symbol,Any}[:tags => AdminTagField(blank = true, label = gettext("Tags"), tag_model = Juango.taggit_tag_model(T),
                                                                     help_text = gettext("A comma-separated list of tags."))] : Pair{Symbol,Any}[]
    media_form_base_fields!(extra, base)
    initial = Dict{Symbol,Any}()
    instance !== nothing && instance.id !== nothing && :tags in names && (initial[:tags] = Juango.tag_names(instance))
    form = Juango.ModelForm(T; data = data, files = files, instance = instance, fields = names, widgets = widgets, prefix = prefix,
                            clean = DocumentFormClean(colls, base), extra_fields = extra, initial = initial)
    for fld in form.fields
        # (a model field's label, capitalised as Django's model form fields have it)
        isempty(fld.verbose_name) || (fld.verbose_name = uppercasefirst(String(fld.verbose_name)))
        if fld.name === :collection
            fld.form === nothing && (fld.form = Dict{Symbol,Any}())
            fld.form[:limit_choices_to] = Q(id__in = Int[c.id for c in colls])
            fld.verbose_name = gettext("Collection")
        elseif fld.name === :file
            fld.help_text = DocumentFileField().help_text
        end
    end
    form
end

"""
    save_document_form!(form; user = nothing) -> document

Save a document form, as Wagtail's: the document goes to the user's only collection when there's one; a new file's
size and hash are filled in, and the old file deleted first (so the new one may take its name). A new document is the
user's (`uploaded_by_user`).
"""
function save_document_form!(form; user = nothing)
    doc = form.instance
    up = get(form.cleaned_data, :file, nothing)
    # (a new file: the old one, as stored (the form's instance has the upload by now), is deleted first, as Wagtail's
    # edit view does, so the new file may take its name)
    if up isa Juango.UploadedFile && doc !== nothing && doc.id !== nothing
        stored = first(filter(objects(typeof(doc)); id = doc.id))
        if stored !== nothing && !isempty(string(stored.file.name))
            try
                Juango.delete_file(stored.file.storage, string(stored.file.name))
            catch e
                e isa InterruptException && rethrow()
            end
        end
    end
    doc = save!(form; commit = false)
    colls = document_form_collections(form)
    length(colls) == 1 && (doc.collection_id = colls[1].id)
    doc.id === nothing && user !== nothing && Juango.is_authenticated(user) && (doc.uploaded_by_user_id = user.id)
    up isa Juango.UploadedFile && set_document_file_metadata!(doc, read(up))
    save!(doc)
    Juango.save_m2m!(form)
    haskey(form.cleaned_data, :tags) && Juango.set_tags!(doc, form.cleaned_data[:tags])
    doc
end

# --- helpers ----------------------------------------------------------------------------------------------------

documents_url(name; kw...) = admin_url("documents_" * name; kw...)
"A document by id (404 when there's none)."
function admin_document(id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    d = i === nothing ? nothing : first(filter(objects(get_document_model()); id = i))
    d === nothing && throw(Http404("No document with id $id"))
    d
end
require_document_permission(req, action) = user_has_permission(documents_policy(), req.user, action) || throw(Juango.PermissionDenied())
require_document_permission(req, action, doc) =
    user_has_permission_for_instance(documents_policy(), req.user, action, doc) || throw(Juango.PermissionDenied())
document_breadcrumbs(label) = Any[Dict("url" => documents_url("index"), "title" => gettext("Documents")), Dict("url" => "", "title" => label)]

"The tags used on documents, the most used first."
function popular_document_tags(count = 10)
    M = get_document_model()
    n = Dict{String,Int}()
    for it in select_related(Juango.taggit_model_items(M, Juango.taggit_manager(M)), :tag)
        n[it.tag.name] = get(n, it.tag.name, 0) + 1
    end
    first(sort!(collect(keys(n)); by = k -> (-n[k], k)), min(count, length(n)))
end

# --- the listing (Wagtail's documents IndexView) --------------------------------------------------------------------

"The orderings of the document listing (Wagtail's; not by usage count when searching)."
const DOCUMENT_ORDERINGS = ["title" => "Title: (A -> Z)", "-title" => "Title: (Z -> A)", "created_at" => "Created: (oldest first)",
                            "-created_at" => "Created: (newest first)", "usage_count" => "Usage count: (low to high)",
                            "-usage_count" => "Usage count: (high to low)"]

function documents_index_view(req::Request; results_only::Bool = false)
    user_has_any_permission(documents_policy(), req.user, ["add", "change", "delete"]) || throw(Juango.PermissionDenied())
    qs = select_related(instances_user_has_any_permission_for(documents_policy(), req.user, ["change", "delete"]), :collection)
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = admin_listing_search(qs, q))   # (autocompleted, as Wagtail's generic index views)
    collections = Any[c for c in order_by(collections_user_has_any_permission_for(documents_policy(), req.user, ["add", "change"]), "path")]
    cid = tryparse(Int, get(req.GET, "collection_id", ""))
    current = cid === nothing ? nothing : findfirst(c -> c.id == cid, collections)
    current_collection = current === nothing ? nothing : collections[current]
    current_collection === nothing || (qs = filter(qs; collection = current_collection.id))
    tags = String[t for t in Juango.getlist(req.GET, "tag") if !isempty(t)]
    isempty(tags) || (qs = Juango.distinct(filter(qs; tags__tag__name__in = tags)))
    ordering = get(req.GET, "ordering", "title")
    orderings = isempty(q) ? DOCUMENT_ORDERINGS : filter(p -> !(first(p) in ("usage_count", "-usage_count")), DOCUMENT_ORDERINGS)
    any(p -> first(p) == ordering, orderings) || (ordering = "title")
    qs, annotated = usage_count_queryset(get_document_model(), qs, ordering, usage_count_range(req))
    qs = order_by(qs, ordering, "id")
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    index = documents_url("index")
    nxt = index * (isempty(req.query_string) ? "" : "?" * req.query_string)
    counts = usage_counts(page_obj.object_list, annotated)
    rows = Any[Dict{String,Any}("document" => d, "id" => d.id, "title" => d.title, "filename" => d.filename, "url" => d.url,
                                "collection" => d.collection.name, "created_at" => d.created_at, "usage_count" => counts[d],
                                "usage_url" => documents_url("usage"; document_id = d.id),
                                "edit_url" => documents_url("edit"; document_id = d.id) * "?" * Juango.urlencode(["next" => nxt]))
                for d in page_obj.object_list]
    ctx = (; documents = rows, page_obj = page_obj, paginator = paginator, query_string = q,
           bulk_actions = bulk_action_buttons(get_document_model()), bulk_actions_next = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
           bulk_actions_extra = Any[(current_collection === nothing ? Any[] : Any[bulk_extra("childOf", current_collection.id)])..., (isempty(q) ? Any[] : Any[bulk_extra("q", q)])...], is_searching = !isempty(q),
           ordering = ordering, orderings = Any[Dict("value" => k, "label" => gettext(v), "selected" => k == ordering) for (k, v) in orderings],
           usage_count_min = get(req.GET, "usage_count_min", ""), usage_count_max = get(req.GET, "usage_count_max", ""),
           show_collections = length(collections) > 1,
           collections = length(collections) > 1 ? Any[Dict("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true)),
                                                            "selected" => current_collection !== nothing && c.id == current_collection.id) for c in collections] : nothing,
           current_collection = current_collection,
           tags = Any[Dict("name" => t, "checked" => t in tags) for t in popular_document_tags()], current_tags = tags,
           next = nxt, results_url = documents_url("index_results"),
           add_url = documents_url("add_multiple") * (current_collection === nothing ? "" : "?collection_id=$(current_collection.id)"),
           prev_url = page_obj.has_previous ? images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? images_query_with(req, "p" => page_obj.number + 1) : nothing,
           can_add = user_has_permission(documents_policy(), req.user, "add"))
    results_only ? render_admin(req, "documents/results.html", gettext("Documents"); ctx...) :
                   render_admin(req, "documents/index.html", gettext("Documents"); ctx...)
end
documents_index_results_view(req::Request) = documents_index_view(req; results_only = true)

# --- adding, editing and deleting --------------------------------------------------------------------------------

function documents_add_view(req::Request)
    require_document_permission(req, "add")
    T = get_document_model()
    title = fmt("New: %(model_name)s", (; model_name = verbose_type_name(T)))
    if req.method == "POST"
        form = document_form(T; data = req.POST, files = req.FILES, instance = T(; uploaded_by_user_id = req.user.id), user = req.user)
        if Juango.is_valid(form)
            doc = save_document_form!(form; user = req.user)
            Juango.Messages.success!(req, fmt("Document '%(document_title)s' added.", (; document_title = doc.title)); fail_silently = true)
            return redirect_to(documents_url("index"))
        end
        Juango.Messages.error!(req, gettext("The document could not be created due to errors."); fail_silently = true)
    else
        form = document_form(T; user = req.user)
    end
    render_admin(req, "documents/add.html", title; form = form, form_html = SafeString(image_form_html(form)), breadcrumbs = document_breadcrumbs(title))
end

function documents_edit_view(req::Request; document_id)
    doc = admin_document(document_id)
    require_document_permission(req, "change", doc)
    nxt = next_url(req)
    if req.method == "POST"
        form = document_form(typeof(doc); data = req.POST, files = req.FILES, instance = doc, user = req.user)
        if Juango.is_valid(form)
            doc = save_document_form!(form; user = req.user)
            Juango.Messages.success!(req, fmt("Document '%(document_title)s' updated", (; document_title = doc.title)); fail_silently = true)
            return redirect_to(something(nxt, documents_url("index")))
        end
        Juango.Messages.error!(req, gettext("The document could not be saved due to errors."); fail_silently = true)
    else
        form = document_form(typeof(doc); instance = doc, user = req.user)
    end
    delete_url = documents_url("delete"; document_id = doc.id) * (nxt === nothing ? "" : "?" * Juango.urlencode(["next" => nxt]))
    if is_stored_locally(doc) && !isfile(doc.file.path)
        Juango.Messages.error!(req, gettext("The file could not be found. Please change the source or delete the document."); fail_silently = true)
    end
    filesize = get_file_size(doc)
    render_admin(req, "documents/edit.html", doc.title; document = doc, form = form, form_html = SafeString(image_form_html(form)),
                 next = nxt, filesize = filesize === nothing ? nothing : cms_filesizeformat(filesize), delete_url = delete_url,
                 can_delete = user_has_permission_for_instance(documents_policy(), req.user, "delete", doc),
                 usage_count_val = usage_count(doc), usage_url = documents_url("usage"; document_id = doc.id),
                 breadcrumbs = document_breadcrumbs(doc.title))
end

function documents_delete_view(req::Request; document_id)
    doc = admin_document(document_id)
    require_document_permission(req, "delete", doc)
    usage = usage_summary(doc, documents_url("usage"; document_id = doc.id))
    if req.method == "POST"
        usage.is_protected && throw(Juango.PermissionDenied())
        title = doc.title
        Juango.delete!(doc)
        Juango.Messages.success!(req, fmt("Document '%(document_title)s' deleted.", (; document_title = title)); fail_silently = true)
        return redirect_to(something(next_url(req), documents_url("index")))
    end
    render_admin(req, "documents/confirm_delete.html", gettext("Delete document"); document = doc, next = next_url(req),
                 delete_url = documents_url("delete"; document_id = doc.id), breadcrumbs = document_breadcrumbs(doc.title), usage...)
end

"A document's usage (Wagtail's documents UsageView): for users who may change documents."
function documents_usage_view(req::Request; document_id)
    doc = admin_document(document_id)
    require_document_permission(req, "change", doc)
    edit = documents_url("edit"; document_id = doc.id)
    render_usage_view(req, doc; usage_url = documents_url("usage"; document_id = doc.id), title = doc.title, header_icon = "doc-full-inverse",
                      edit_url = edit, breadcrumbs = Any[Dict("url" => documents_url("index"), "title" => gettext("Documents")),
                                                         Dict("url" => edit, "title" => doc.title),
                                                         Dict("url" => "", "title" => gettext("Usage"), "sublabel" => doc.title)])
end

# --- uploading several (Wagtail's multiple upload views) -----------------------------------------------------------

document_multi_prefix(doc) = "doc-$(doc.id)"
document_multi_edit_form_html(req, doc, form) =
    render_fragment(req, "documents/multiple/edit_form.html",
                     Dict{String,Any}("doc" => doc, "form" => form, "form_html" => SafeString(image_form_html(form)),
                                      "edit_action" => documents_url("edit_multiple"; doc_id = doc.id),
                                      "delete_action" => documents_url("delete_multiple"; doc_id = doc.id)))

function documents_add_multiple_view(req::Request)
    require_document_permission(req, "add")
    T = get_document_model()
    if req.method == "POST"
        haskey(req.FILES, "files[]") || return Juango.HttpResponseBadRequest("Must upload a file")
        up = req.FILES["files[]"]
        data = Juango.QueryDict(Dict("title" => get(req.POST, "title", up.name), "collection" => get(req.POST, "collection", "")))
        files = Juango.FileDict(Dict("file" => [up]))
        form = document_form(T; data = data, files = files, instance = T(), user = req.user)
        if Juango.is_valid(form)
            doc = save_document_form!(form; user = req.user)
            edit_form = document_form(T; instance = doc, user = req.user, prefix = document_multi_prefix(doc), multi = true)
            out = Dict{String,Any}("success" => true, "doc_id" => doc.id, "form" => document_multi_edit_form_html(req, doc, edit_form))
            return Juango.JsonResponse(out)
        end
        msgs = get(form.errors, :file, String[])
        isempty(msgs) && (msgs = String[e for (_, es) in form.errors for e in es])
        return Juango.JsonResponse(Dict{String,Any}("success" => false, "error_message" => join(msgs, "\n")))
    end
    colls = Any[c for c in order_by(collections_user_has_permission_for(documents_policy(), req.user, "add"), "path")]
    sel = get(req.GET, "collection_id", "")
    title_field = Juango.findfield(modelmeta(T), :title)
    field = DocumentFileField()
    render_admin(req, "documents/multiple/add.html", gettext("Add documents"); help_text = field.help_text,
                 collections = length(colls) < 2 ? nothing : Any[Dict("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true)),
                                                                       "selected" => string(c.id) == sel) for c in colls],
                 selected_collection_id = sel, max_filesize = field.max_upload_size,
                 max_title_length = title_field === nothing ? 255 : title_field.max_length,
                 error_max_file_size = field.error_messages["file_too_large_unknown_size"], upload_url = documents_url("add_multiple"),
                 breadcrumbs = document_breadcrumbs(gettext("Add documents")))
end

function documents_edit_multiple_view(req::Request; doc_id)
    req.method == "POST" || return Juango.HttpResponseNotAllowed(["POST"])
    doc = admin_document(doc_id)
    require_document_permission(req, "change", doc)
    form = document_form(typeof(doc); data = req.POST, files = req.FILES, instance = doc, user = req.user, prefix = document_multi_prefix(doc), multi = true)
    if Juango.is_valid(form)
        save_document_form!(form; user = req.user)
        return Juango.JsonResponse(Dict{String,Any}("success" => true, "doc_id" => doc.id))
    end
    html = document_multi_edit_form_html(req, doc, form)
    Juango.JsonResponse(Dict{String,Any}("success" => false, "doc_id" => doc.id, "form" => html))
end

function documents_delete_multiple_view(req::Request; doc_id)
    req.method == "POST" || return Juango.HttpResponseNotAllowed(["POST"])
    doc = admin_document(doc_id)
    require_document_permission(req, "delete", doc)
    id = doc.id
    Juango.delete!(doc)
    Juango.JsonResponse(Dict{String,Any}("success" => true, "doc_id" => id))
end

# --- the chooser (Wagtail's DocumentChooserViewSet), as modal steps -------------------------------------------------

"What a chosen document's response carries (Wagtail's `get_chosen_response_data`)."
document_chosen_data(doc) = Dict{String,Any}("id" => string(doc.id), "title" => doc.title, "edit_url" => documents_url("edit"; document_id = doc.id),
                                             "url" => doc.url, "filename" => doc.filename)
document_chosen_response(req, doc) =
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen",
                                         "result" => isempty(get(req.GET, "multiple", "")) ? document_chosen_data(doc) : Any[document_chosen_data(doc)]))

"The chooser's upload form: `nothing` when the user may not add documents."
document_chooser_upload_form(req) = user_has_permission(documents_policy(), req.user, "add") ?
                                    document_form(get_document_model(); user = req.user, prefix = "document-chooser-upload") : nothing
document_creation_context(req, form) =
    Dict{String,Any}("form" => form, "upload_form" => form, "upload_form_html" => form === nothing ? nothing : SafeString(image_form_html(form)),
                     "upload_url" => with_chooser_params(req, admin_url("document_chooser_upload")))

function document_chooser_context(req)
    qs = select_related(instances_user_has_any_permission_for(documents_policy(), req.user, ["choose"]), :collection)
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = search_filter(qs, q; autocomplete = true))
    cid = tryparse(Int, get(req.GET, "collection_id", ""))
    cid === nothing || (qs = filter(qs; collection = cid))
    qs = run_hook_queryset("construct_document_chooser_queryset", order_by(qs, "-created_at", "-id"), req)
    page_obj = try
        Juango.page(Juango.Paginator(qs, 10), get(req.GET, "p", "1"))
    catch e
        (e isa Juango.PageNotAnInteger || e isa Juango.EmptyPage) || rethrow()
        throw(Http404("Invalid page"))
    end
    colls = Any[c for c in order_by(collections_user_has_permission_for(documents_policy(), req.user, "choose"), "path")]
    upload = document_chooser_upload_form(req)
    merge!(Dict{String,Any}(
        "results" => page_obj,
        "rows" => Any[Dict{String,Any}("document" => d, "id" => d.id, "title" => d.title, "collection" => d.collection.name,
                                       "created" => created_display(d.created_at), "filename" => d.filename, "url" => d.url,
                                       "chosen_url" => with_chooser_params(req, admin_url("document_chosen"; document_id = d.id)))
                      for d in page_obj.object_list],
        "page_obj" => page_obj, "query_string" => q, "search_query" => q, "is_searching" => !isempty(q),
        "is_filtering_by_collection" => cid !== nothing, "can_create" => upload !== nothing,
        "collections" => length(colls) < 2 ? nothing : Any[Dict("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true)),
                                                                 "selected" => c.id == cid) for c in colls],
        "results_url" => with_chooser_params(req, admin_url("document_chooser_results")),
        # (`?multiple`: a box for each, and a button that chooses those ticked: Wagtail's multiple choice mode)
        "multiple" => !isempty(get(req.GET, "multiple", "")), "chosen_multiple_url" => admin_url("document_chosen_multiple"),
        "prev_url" => page_obj.has_previous ? admin_url("document_chooser_results") * images_query_with(req, "p" => page_obj.number - 1) : nothing,
        "next_page_url" => page_obj.has_next ? admin_url("document_chooser_results") * images_query_with(req, "p" => page_obj.number + 1) : nothing),
        document_creation_context(req, upload))
end

document_chooser_view(req::Request) =
    modal_response(req, "documents/chooser/chooser.html", document_chooser_context(req); json_data = Dict{String,Any}("step" => "choose"))
document_chooser_results_view(req::Request) =
    render_admin(req, "documents/chooser/results.html", ""; (Symbol(k) => v for (k, v) in document_chooser_context(req))...)

function document_chosen_view(req::Request; document_id)
    doc = admin_document(document_id)
    require_document_permission(req, "choose", doc)
    document_chosen_response(req, doc)
end
function document_chosen_multiple_view(req::Request)
    ids = Int[i for i in (tryparse(Int, s) for s in Juango.getlist(req.GET, "id")) if i !== nothing]
    docs = filter(instances_user_has_any_permission_for(documents_policy(), req.user, ["choose"]); id__in = ids)
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen", "result" => Any[document_chosen_data(d) for d in docs]))
end

"The chooser's creation form again (Wagtail's `reshow_creation_form` step, its HTML as `htmlFragment`)."
function document_reshow_creation_form(req, form)
    html = render_fragment(req, "documents/chooser/creation_form.html", document_creation_context(req, form))
    Juango.JsonResponse(Dict{String,Any}("step" => "reshow_creation_form", "htmlFragment" => html))
end

function document_chooser_upload_view(req::Request)
    require_document_permission(req, "add")
    T = get_document_model()
    req.method == "POST" || return document_reshow_creation_form(req, document_chooser_upload_form(req))
    form = document_form(T; data = req.POST, files = req.FILES, instance = T(; uploaded_by_user_id = req.user.id), user = req.user,
                         prefix = "document-chooser-upload")
    Juango.is_valid(form) || return document_reshow_creation_form(req, form)
    document_chosen_response(req, save_document_form!(form; user = req.user))
end

# --- a ForeignKey to a document in the editor's forms (Wagtail's AdminDocumentChooser) ------------------------------

"The editor's widget for a ForeignKey to the document model: the chosen document and buttons to choose another (in the chooser) and to clear it."
struct AdminDocumentChooser <: Juango.AbstractWidget
    base::Juango.TextInput
end
AdminDocumentChooser() = AdminDocumentChooser(Juango.TextInput())
widget_icon(::AdminDocumentChooser) = "doc-full-inverse"
function Juango.render(w::AdminDocumentChooser, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    doc = value isa Model ? value : (i = document_id_of(value); i === nothing ? nothing : first(filter(objects(get_document_model()); id = i)))
    SafeString(chooser_html("document", name, doc, gettext("Choose a document")))
end

# --- rich text in the editor: a document link (Wagtail's documents/rich_text/editor_html.py) -------------------------

"The stored attributes of the editor's document link: its id."
document_link_db_attributes(t::HTag) = Dict{String,String}("id" => something(attr(t, "data-id"), ""))
"The editor's tag of a document link: its id and URL (the id kept for a document that's gone)."
function document_link_editor_tag(attrs)
    haskey(attrs, "id") || return "<a data-linktype=\"document\">"
    id = tryparse(Int, string(attrs["id"]))
    d = id === nothing ? nothing : first(filter(objects(get_document_model()); id = id))
    d === nothing && return "<a data-linktype=\"document\" data-id=\"" * Juango.escape_html(string(attrs["id"])) * "\">"
    "<a data-linktype=\"document\" data-id=\"$(d.id)\" href=\"" * Juango.escape_html(d.url) * "\">"
end

# --- the URLs -------------------------------------------------------------------------------------------------------

function cms_document_admin_urls(v)
    Any[
        Juango.path("documents/", v(documents_index_view); name = "documents_index"),
        Juango.path("documents/results/", v(documents_index_results_view); name = "documents_index_results"),
        Juango.path("documents/add/", v(documents_add_view); name = "documents_add"),
        Juango.path("documents/edit/<int:document_id>/", v(documents_edit_view); name = "documents_edit"),
        Juango.path("documents/delete/<int:document_id>/", v(documents_delete_view); name = "documents_delete"),
        Juango.path("documents/usage/<int:document_id>/", v(documents_usage_view); name = "documents_usage"),
        Juango.path("documents/multiple/add/", v(documents_add_multiple_view); name = "documents_add_multiple"),
        Juango.path("documents/multiple/<int:doc_id>/", v(documents_edit_multiple_view); name = "documents_edit_multiple"),
        Juango.path("documents/multiple/<int:doc_id>/delete/", v(documents_delete_multiple_view); name = "documents_delete_multiple"),
        Juango.path("documents/chooser/", v(document_chooser_view); name = "document_chooser"),
        Juango.path("documents/chooser/results/", v(document_chooser_results_view); name = "document_chooser_results"),
        Juango.path("documents/chooser/<int:document_id>/", v(document_chosen_view); name = "document_chosen"),
        Juango.path("documents/chooser/chosen-multiple/", v(document_chosen_multiple_view); name = "document_chosen_multiple"),
        Juango.path("documents/chooser/create/", v(document_chooser_upload_view); name = "document_chooser_upload"),
    ]
end
