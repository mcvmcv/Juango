# --- the document library (Wagtail's wagtail.documents): documents, serving them, their block and rich text links -----
#
#     doc = create(Document; title = "Annual report", file = UploadedFile("report.pdf", bytes))
#     doc.url                  # /documents/1/report.pdf (document_serve_urls()'s view), or the file's own URL
#     doc.filename, doc.file_extension, doc.content_type, doc.content_disposition
#
# A project's own document model is `@model struct MyDocument <: AbstractDocument` and
# `WAGTAILDOCS_DOCUMENT_MODEL = MyDocument` (or "app.MyDocument") in the settings.

"""
The fields every document model has (Wagtail's `AbstractDocument`): title, the file, who uploaded it and when, its
collection and tags, and the file's size and SHA-1 hash.
"""
@abstract_model struct AbstractDocument
    title = CharField(max_length = 255, verbose_name = "title")
    file = Juango.FileField(upload_to = "documents", verbose_name = "file")
    created_at = DateTimeField(verbose_name = "created at", auto_now_add = true)
    uploaded_by_user = ForeignKey(:__user_model__; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                                  related_name = Symbol("+"), verbose_name = "uploaded by user")
    collection = ForeignKey(Collection; default = get_root_collection_id, on_delete = :CASCADE, related_name = Symbol("+"),
                            verbose_name = "collection")
    tags = Juango.TaggableManager(blank = true)
    file_size = Juango.PositiveBigIntegerField(null = true, editable = false)
    file_hash = CharField(max_length = 40, blank = true, editable = false, default = "")
end

"A document in the library (Wagtail's `wagtail.documents.models.Document`)."
@model struct Document <: AbstractDocument
    Meta(table = "cms_document", app_label = "cms", verbose_name = "document", verbose_name_plural = "documents",
         permissions = [("choose_document", "Can choose document")], admin_form_fields = [:title, :file, :collection, :tags])
end

Base.show(io::IO, d::AbstractDocument) = print(io, d.title)

"""
    get_document_model()

The document model: the `WAGTAILDOCS_DOCUMENT_MODEL` setting (a model, or `"app.Model"`), else `Document`.
"""
function get_document_model()
    s = get(Juango.settings, :WAGTAILDOCS_DOCUMENT_MODEL, nothing)
    s === nothing && return Document
    s isa Type && return s
    parts = split(string(s), "."; limit = 2)
    length(parts) == 2 ||
        throw(ImproperlyConfigured("WAGTAILDOCS_DOCUMENT_MODEL must be of the form 'app_label.model_name'"))
    for M in all_models()
        lowercase(modelmeta(M).app) == lowercase(parts[1]) && lowercase(string(nameof(M))) == lowercase(parts[2]) && return M
    end
    throw(ImproperlyConfigured("WAGTAILDOCS_DOCUMENT_MODEL refers to model '$s' that has not been installed"))
end
"`get_document_model_string()`: the document model as `\"app.Model\"` (`\"cms.Document\"`)."
function get_document_model_string()
    s = get(Juango.settings, :WAGTAILDOCS_DOCUMENT_MODEL, nothing)
    s === nothing || s isa Type || return string(s)
    M = get_document_model()
    modelmeta(M).app * "." * string(nameof(M))
end

"Sent when a document is served, with `instance` (the document) and `request` (Wagtail's `document_served`)."
const document_served = Signal()

# --- the document's properties ------------------------------------------------------------------------------------

document_filename(d) = basename(string(d.file.name))
document_file_extension(d) = (e = splitext(document_filename(d))[2]; isempty(e) ? "" : e[2:end])

"Python's `mimetypes` guesses for the usual document types (Wagtail's `content_type` uses `guess_type`)."
const DOCUMENT_MIME_TYPES = Dict(
    "pdf" => "application/pdf", "doc" => "application/msword", "dot" => "application/msword",
    "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "xls" => "application/vnd.ms-excel", "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "ppt" => "application/vnd.ms-powerpoint", "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    "odt" => "application/vnd.oasis.opendocument.text", "ods" => "application/vnd.oasis.opendocument.spreadsheet",
    "odp" => "application/vnd.oasis.opendocument.presentation", "rtf" => "application/rtf", "txt" => "text/plain",
    "csv" => "text/csv", "tsv" => "text/tab-separated-values", "md" => "text/markdown", "html" => "text/html", "htm" => "text/html",
    "xml" => "text/xml", "json" => "application/json", "js" => "text/javascript", "css" => "text/css", "ics" => "text/calendar",
    "zip" => "application/zip", "tar" => "application/x-tar", "epub" => "application/epub+zip", "ps" => "application/postscript",
    "eps" => "application/postscript", "png" => "image/png", "jpg" => "image/jpeg", "jpeg" => "image/jpeg", "gif" => "image/gif",
    "svg" => "image/svg+xml", "webp" => "image/webp", "mp3" => "audio/mpeg", "wav" => "audio/x-wav", "mp4" => "video/mp4")

"The document's MIME type: `WAGTAILDOCS_CONTENT_TYPES[extension]`, else guessed from its extension."
function document_content_type(d)
    ext = lowercase(document_file_extension(d))
    lookup = get(Juango.settings, :WAGTAILDOCS_CONTENT_TYPES, nothing)
    ct = lookup === nothing ? nothing : get(lookup, ext, nothing)
    string(something(ct, get(DOCUMENT_MIME_TYPES, ext, "application/octet-stream")))
end

"Python's `urllib.parse.quote` (letters, digits, `_.-~` and `/` as they are)."
python_quote(s) = join(c in UInt8('0'):UInt8('9') || c in UInt8('A'):UInt8('Z') || c in UInt8('a'):UInt8('z') ||
                        c in codeunits("_.-~/") ? string(Char(c)) : "%" * uppercase(string(c, base = 16, pad = 2))
                        for c in codeunits(string(s)))

"""
The document's Content-Disposition: `inline` for the types in `WAGTAILDOCS_INLINE_CONTENT_TYPES` (default PDFs), else
`attachment` with its file name.
"""
function document_content_disposition(d)
    inline = get(Juango.settings, :WAGTAILDOCS_INLINE_CONTENT_TYPES, ["application/pdf"])
    document_content_type(d) in inline && return "inline"
    q = python_quote(document_filename(d))
    "attachment; filename=$q; filename*=UTF-8''$q"
end

"""
The document's URL: its file's URL with `WAGTAILDOCS_SERVE_METHOD = "direct"` (when the storage has URLs), else the
serve view's (`document_serve_urls()`).
"""
function document_url(d)
    if get(Juango.settings, :WAGTAILDOCS_SERVE_METHOD, nothing) == "direct"
        u = try
            d.file.url
        catch e
            (e isa ArgumentError || e isa MethodError) || rethrow()
            nothing
        end
        u === nothing || return u
    end
    reverse_url("wagtaildocs_serve"; document_id = string(d.id), document_filename = document_filename(d))
end

function Juango.tattr(d::AbstractDocument, ::Val{S}) where {S}
    S === :filename && return document_filename(d)
    S === :file_extension && return document_file_extension(d)
    S === :url && return document_url(d)
    S === :content_type && return document_content_type(d)
    S === :content_disposition && return document_content_disposition(d)
    Juango.NOTFOUND
end

"Whether `user` may change the document (Wagtail's `is_editable_by_user`)."
is_editable_by_user(d::AbstractDocument, user) = user_has_permission_for_instance(document_permission_policy(), user, "change", d)

"The file's size in bytes, worked out (and saved) the first time; `nothing` when the file is missing."
function get_file_size(d::AbstractDocument)
    if d.file_size === nothing
        sz = try
            d.file.size
        catch e
            e isa InterruptException && rethrow()
            return nothing
        end
        d.file_size = sz
        save!(d; update_fields = [:file_size])
    end
    d.file_size
end

"The file's SHA-1 (hex), worked out (and saved) the first time."
function get_file_hash(d::AbstractDocument)
    if isempty(d.file_hash)
        d.file_hash = bytes2hex(Juango.SHA.sha1(read(d.file)))
        save!(d; update_fields = [:file_hash])
    end
    d.file_hash
end

"Fill in the size and hash of the document's file (`bytes`, or the file itself), as Wagtail's `_set_document_file_metadata`."
function set_document_file_metadata!(d::AbstractDocument, bytes = nothing)
    b = bytes === nothing ? read(d.file) : bytes
    d.file_size = length(b)
    d.file_hash = bytes2hex(Juango.SHA.sha1(b))
    d
end

# The file's extension must be one of WAGTAILDOCS_EXTENSIONS, when that's set (Wagtail's AbstractDocument.clean).
function Juango.clean(d::AbstractDocument)
    allowed = get(Juango.settings, :WAGTAILDOCS_EXTENSIONS, nothing)
    (allowed === nothing || isempty(allowed)) && return nothing
    err = Juango.validation_error(Juango.FileExtensionValidator(collect(allowed)), d.file)
    err === nothing || throw(ValidationError(Dict{Symbol,Vector{String}}(:file => [err[2]])))
    nothing
end

"Connect the document library's signal handlers for a document model: its file goes when it does."
function register_document_signal_handlers!(@nospecialize(DM::Type))
    Juango.connect!(Juango.post_delete, post_delete_file_cleanup; sender = DM, dispatch_uid = "cms_document_file_cleanup_" * string(nameof(DM)))
    nothing
end

# --- serving documents (Wagtail's documents/views/serve.py) -------------------------------------------------------

storage_path_or_nothing(f) = try
    f.path
catch e
    (e isa ArgumentError || e isa MethodError) || rethrow()
    nothing
end
storage_url_or_nothing(f) = try
    f.url
catch e
    (e isa ArgumentError || e isa MethodError) || rethrow()
    nothing
end

"""
    document_serve(req; document_id, document_filename)

Serve a document (Wagtail's `serve`): 404 unless the file name matches the document's; its collection's view
restrictions may ask for a password or a login (privacy.jl); the `before_serve_document`
hooks may answer instead; `document_served` is sent. `WAGTAILDOCS_SERVE_METHOD` says how: `"redirect"` (and `"direct"`)
redirect to the file's URL, `"serve_view"` streams it (or hands it to the web server with a `SENDFILE_BACKEND`:
`sendfile_response`); by default, a storage with URLs but no local paths redirects.
Streamed files have an ETag (the file's hash, so conditional requests work), `Content-Security-Policy: default-src
'none'` (unless `WAGTAILDOCS_BLOCK_EMBEDDED_CONTENT = false`) and `X-Content-Type-Options: nosniff`.
"""
function document_serve(req::Request; document_id, document_filename)
    M = get_document_model()
    id = tryparse(Int, string(document_id))
    doc = id === nothing ? nothing : first(filter(objects(M); id = id))
    doc === nothing && throw(Http404("No document with id $document_id"))
    doc.filename == document_filename || throw(Http404("This document does not match the given filename."))
    r = check_document_view_restrictions(doc, req)      # (its collection's view restrictions: privacy.jl)
    r === nothing || return r
    for f in get_hooks("before_serve_document")
        r = f(doc, req)
        r isa HttpResponse && return r
    end
    send(document_served, M; instance = doc, request = req)
    local_path = storage_path_or_nothing(doc.file)
    direct_url = storage_url_or_nothing(doc.file)
    method = get(settings, :WAGTAILDOCS_SERVE_METHOD, nothing)
    method === nothing && (method = direct_url !== nothing && local_path === nothing ? "redirect" : "serve_view")
    method in ("redirect", "direct") && direct_url !== nothing && return Juango.HttpResponseRedirect(direct_url)
    serve_local = function (r; kw...)
        resp = if local_path !== nothing && get(settings, :SENDFILE_BACKEND, nothing) !== nothing
            # (handed to the web server: Wagtail's django-sendfile backends, sendfile_response)
            sendfile_response(req, local_path; attachment = doc.content_disposition != "inline", attachment_filename = doc.filename,
                              mimetype = doc.content_type)
        elseif local_path !== nothing
            Juango.FileResponse(local_path; as_attachment = doc.content_disposition != "inline", filename = doc.filename,
                                content_type = doc.content_type)
        else
            x = Juango.FileResponse(IOBuffer(read(doc.file)); content_type = doc.content_type)
            Juango.setheader!(x, "Content-Disposition", doc.content_disposition)
            Juango.setheader!(x, "Content-Length", string(doc.file.size))
            x
        end
        get(settings, :WAGTAILDOCS_BLOCK_EMBEDDED_CONTENT, true) === false ||
            Juango.setheader!(resp, "Content-Security-Policy", "default-src 'none'")
        Juango.setheader!(resp, "X-Content-Type-Options", "nosniff")
        resp
    end
    Juango.condition(serve_local; etag_func = (r; kw...) -> isempty(doc.file_hash) ? nothing : doc.file_hash)(req)
end

"""
    document_serve_urls(; prefix = "documents/", name = "wagtaildocs_serve")

The serve view's URL pattern, `<prefix><id>/<file name>` (Wagtail's `wagtail.documents.urls`), and the password form's
for documents in private collections (`<prefix>authenticate_with_password/<restriction id>/`). Put them before
`cms_urls()...`.
"""
document_serve_urls(; prefix::AbstractString = "documents/", name = "wagtaildocs_serve") =
    [re_path("^" * prefix * raw"(?P<document_id>\d+)/(?P<document_filename>.*)$", document_serve; name),
     Juango.path(prefix * "authenticate_with_password/<int:restriction_id>/", Juango.sensitive_post_parameters(document_authenticate_with_password_view);
                 name = "wagtaildocs_authenticate_with_password")]

# --- the block (Wagtail's wagtail.documents.blocks) ---------------------------------------------------------------

"""
    DocumentChooserBlock(; required = true, kw...)

A document from the library: stored as its id, the value is the document (of the document model), or nothing when
it's gone. `render_basic` is a link to it.
"""
struct DocumentChooserBlock <: Block
    meta::BlockMeta
end
DocumentChooserBlock(; required = true, kw...) = DocumentChooserBlock(BlockMeta((; required, icon = "doc-full-inverse", kw...)))
chooser_model(b::DocumentChooserBlock) = get_document_model()
document_id_of(v) = v isa Model ? v.id : v === nothing ? nothing : v isa Integer ? Int(v) : tryparse(Int, strip(string(v)))
function to_python(b::DocumentChooserBlock, v)
    v isa Model && return v
    id = document_id_of(v)
    id === nothing ? nothing : first(filter(objects(chooser_model(b)); id = id))
end
function bulk_to_python(b::DocumentChooserBlock, vs)
    ids = [document_id_of(v) for v in vs]
    wanted = unique!(Int[i for i in ids if i !== nothing])
    found = Dict{Int,Any}()
    isempty(wanted) || for d in filter(objects(chooser_model(b)); id__in = wanted)
        found[d.id] = d
    end
    Any[i === nothing ? nothing : get(found, i, nothing) for i in ids]
end
get_prep_value(b::DocumentChooserBlock, v) = v isa Model ? v.id : v
normalize(b::DocumentChooserBlock, v) = v isa Model || v === nothing ? v : to_python(b, v)
function Juango.clean(b::DocumentChooserBlock, v)
    d = normalize(b, v)
    if d === nothing
        block_required(b) && !is_deferred_validation() && throw(ValidationError(gettext("This field is required."); code = "required"))
        return nothing
    end
    d
end
render_basic(b::DocumentChooserBlock, v; context = nothing) =
    v === nothing ? "" : SafeString("<a href=\"" * Juango.escape_html(v.url) * "\">" * Juango.escape_html(v.title) * "</a>")
extract_references(b::DocumentChooserBlock, v) = v === nothing ? Any[] : Any[(chooser_model(b), string(v.id), "", "")]

# --- rich text: <a linktype="document" id="1"> (Wagtail's wagtail.documents.rich_text) ----------------------------

"The rich text link handler for documents: `<a href=\"url\">` for each (one query), `<a>` for one that's gone."
function document_link_handler(attrs_list)
    ids = [tryparse(Int, string(get(a, "id", ""))) for a in attrs_list]
    wanted = unique!(Int[i for i in ids if i !== nothing])
    found = Dict{Int,Any}()
    isempty(wanted) || for d in filter(objects(get_document_model()); id__in = wanted)
        found[d.id] = d
    end
    String[(i === nothing || !haskey(found, i)) ? "<a>" : "<a href=\"" * Juango.escape_html(found[i].url) * "\">" for i in ids]
end
