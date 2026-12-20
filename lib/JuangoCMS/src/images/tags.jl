# --- {% load cms_image_tags %}: image, srcset_image, picture and image_url (Wagtail's wagtailimages_tags) -----------
#
#     {% image page.photo fill-300x200 class="photo" %}          <img src=… width="300" height="200" alt=… class="photo">
#     {% image page.photo width-400 as img %}{{ img.url }}
#     {% srcset_image page.photo width-{400,800} sizes="50vw" %} <img … srcset="… 400w, … 800w" sizes="50vw">
#     {% picture page.photo format-{avif,jpeg} width-400 %}      <picture><source …><img …></picture>
#     {% image_url page.photo "fill-100x100" %}                  a URL of the serve view, made on request

struct ImageNode <: Juango.Node
    kind::Symbol                                   # :image, :srcset_image or :picture
    image::Juango.FilterExpr
    filter_specs::Vector{String}
    attrs::Vector{Tuple{String,Juango.FilterExpr}}
    output_var_name::Union{Nothing,String}
end

function parse_image_tag(p, t)
    bits = Juango.split_contents(t.contents)
    tag_name = bits[1]
    length(bits) >= 2 || throw(Juango.TemplateSyntaxError("$tag_name tag requires an image"))
    image_expr = Juango.parse_filter_expr(bits[2])
    filter_specs = String[]
    attrs = Tuple{String,Juango.FilterExpr}[]
    output_var_name = nothing
    as_context = false
    errors = String[]
    multi = tag_name != "image"
    for bit in bits[3:end]
        if bit == "as"
            as_context = true
        elseif as_context
            output_var_name === nothing ? (output_var_name = bit) : push!(errors, "More than one variable name after 'as'")
        elseif count(==('='), bit) == 1
            name, value = split(bit, "="; limit = 2)
            push!(attrs, (String(name), Juango.parse_filter_expr(value)))
        else
            occursin(multi ? EXPANDING_SPEC_PATTERN : SPEC_PATTERN, bit) || throw(Juango.TemplateSyntaxError(
                "filter specs in image tags may only contain A-Z, a-z, 0-9, dots, hyphens and underscores (and commas and " *
                "curly braces for multi-image tags). (given filter: $bit)"))
            push!(filter_specs, bit)
        end
    end
    as_context && output_var_name === nothing && push!(errors, "Missing a variable name after 'as'")
    output_var_name !== nothing && !isempty(attrs) && push!(errors, "Do not use attributes with 'as' context assignments")
    isempty(filter_specs) && push!(errors, "Image tags must be used with at least one filter spec")
    isempty(errors) || throw(Juango.TemplateSyntaxError(
        "Invalid arguments provided to $tag_name: $(join(errors, "; ")). Image tags should be of the form " *
        "{% image self.photo max-320x200 [ custom-attr=\"value\" ... ] %} or {% image self.photo max-320x200 as img %}. "))
    ImageNode(Symbol(tag_name), image_expr, filter_specs, attrs, output_var_name)
end

# The image to render, or nothing (then the tag renders nothing, and `as img` sets img to nothing).
function validate_image(n::ImageNode, ctx)
    img = Juango.eval_fe(n.image, ctx)
    if img === nothing || img === Juango.NOTFOUND || !Juango.truthy(img)
        n.output_var_name === nothing || (ctx[n.output_var_name] = nothing)
        return nothing
    end
    img isa AbstractImage || throw(ArgumentError("Image template tags expect an Image object, got $(repr(img))"))
    img
end

function Juango.render!(io::IO, n::ImageNode, ctx::Juango.Context)
    img = validate_image(n, ctx)
    img === nothing && return nothing
    resolved() = ODict{String,Any}((k => Juango.eval_fe(fe, ctx) for (k, fe) in n.attrs)...)
    if n.kind === :image
        r = get_rendition_or_not_found(img, ImageFilter(join(n.filter_specs, "|")))
        n.output_var_name === nothing || (ctx[n.output_var_name] = r; return nothing)
        write(io, img_tag(r, resolved()).s)
        return nothing
    end
    rs = get_renditions_or_not_found(img, [ImageFilter(s) for s in expand_spec(n.filter_specs)])
    obj = n.kind === :picture ? Picture(rs, n.output_var_name === nothing ? resolved() : nothing) :
                                ResponsiveImage(rs, n.output_var_name === nothing ? resolved() : nothing)
    n.output_var_name === nothing ? write(io, Juango.__html__(obj)) : (ctx[n.output_var_name] = obj)
    nothing
end

# --- the serve view: renditions made on request, at signed URLs (Wagtail's views/serve.py) ---------------------------

"""
    generate_signature(image_id, filter_spec; key=SECRET_KEY)

The URL-safe base64 HMAC-SHA1 of `"<id>/<spec>/"` that a serve view URL carries (as libthumbor).
"""
function generate_signature(image_id, filter_spec; key = nothing)
    k = key === nothing ? string(Juango.settings.SECRET_KEY) : key
    kb = k isa AbstractVector{UInt8} ? Vector{UInt8}(k) : Vector{UInt8}(codeunits(string(k)))
    mac = Juango.SHA.hmac_sha1(kb, Vector{UInt8}(codeunits("$(image_id)/$(filter_spec)/")))
    replace(Juango.base64encode(mac), '+' => '-', '/' => '_')
end
verify_signature(signature, image_id, filter_spec; key = nothing) =
    Juango.constant_time_compare(signature isa AbstractVector{UInt8} ? String(copy(signature)) : string(signature),
                                 generate_signature(image_id, filter_spec; key))

"""
    generate_image_url(image, filter_spec; viewname="wagtailimages_serve", key=nothing)

The serve view's URL for a rendition: `/images/<signature>/<id>/<spec>/<file name>`.
"""
function generate_image_url(img, filter_spec; viewname = "wagtailimages_serve", key = nothing)
    sig = generate_signature(img.id, filter_spec; key)
    url = reverse_url(viewname; signature = sig, image_id = string(img.id), filter_spec = string(filter_spec))
    endswith(url, "/") || (url *= "/")
    name = img.file.name
    url * (startswith(name, "original_images/") ? name[ncodeunits("original_images/")+1:end] : name)
end

function image_url_tag(img, filter_spec, viewname = "wagtailimages_serve")
    try
        generate_image_url(img, filter_spec; viewname)
    catch e
        e isa NoReverseMatch || rethrow()
        throw(ImproperlyConfigured("'image_url' tag requires the $viewname view to be configured. Please see " *
                                   "https://docs.wagtail.org/en/stable/advanced_topics/images/image_serve_view.html#setup for instructions."))
    end
end

"""
    sendfile_response(req, path; backend = settings.SENDFILE_BACKEND, attachment = false, attachment_filename = nothing,
                      mimetype = nothing) -> response

A local file's response handed to the web server when it can send it (Wagtail's `wagtail.utils.sendfile`, after
django-sendfile): `backend` is `:x_sendfile` (Apache, lighttpd: an `X-Sendfile` header with the path), `:x_accel_redirect`
(nginx: `X-Accel-Redirect` with the path under `SENDFILE_ROOT` put under `SENDFILE_URL`, an `internal` location),
`:simple` or nothing (the file streamed by Juango), or a function `(req, path; attachment, attachment_filename, mimetype)
-> response` of your own. The response has the file's type (`mimetype`, else from its extension) and its
Content-Disposition.
"""
function sendfile_response(req, path::AbstractString; backend = get(settings, :SENDFILE_BACKEND, nothing), attachment::Bool = false,
                           attachment_filename = nothing, mimetype = nothing)
    isfile(path) || throw(Http404("\"$(basename(path))\" does not exist"))
    ct = something(mimetype, get(Juango.MIME_TYPES, lowercase(splitext(path)[2]), "application/octet-stream"))
    fname = something(attachment_filename, basename(path))
    backend isa Function && return backend(req, path; attachment, attachment_filename = fname, mimetype = ct)
    if backend === :x_sendfile || backend === :x_accel_redirect || backend in ("x_sendfile", "x_accel_redirect")
        r = HttpResponse(""; content_type = ct)
        if Symbol(backend) === :x_sendfile
            Juango.setheader!(r, "X-Sendfile", abspath(path))
        else
            root = get(settings, :SENDFILE_ROOT, nothing)
            root === nothing && throw(ImproperlyConfigured("You must specify SENDFILE_ROOT when using the x_accel_redirect sendfile backend"))
            rel = relpath(abspath(path), abspath(string(root)))
            startswith(rel, "..") && throw(Juango.PermissionDenied())
            url = rstrip(string(get(settings, :SENDFILE_URL, "/")), '/') * "/" * join(Juango.urlquote.(split(replace(rel, '\\' => '/'), '/')), "/")
            Juango.setheader!(r, "X-Accel-Redirect", url)
        end
        Juango.setheader!(r, "Content-Disposition", Juango.content_disposition(fname; attachment = attachment))
        return r
    end
    (backend === nothing || backend === :simple || backend == "simple") ||
        throw(ImproperlyConfigured("SENDFILE_BACKEND: :x_sendfile, :x_accel_redirect, :simple or a function, got $(repr(backend))"))
    Juango.FileResponse(path; as_attachment = attachment, filename = fname, content_type = ct)
end

"""
    image_serve_view(; action="serve", key=nothing, model=get_image_model(), backend = nothing)

A view for `re_path(raw"^images/(?P<signature>[^/]*)/(?P<image_id>\\d*)/(?P<filter_spec>[^/]*)/[^/]*\$", image_serve_view();
name = "wagtailimages_serve")` (`image_serve_urls()` is that):
checks the signature, makes (or finds) the rendition and serves its bytes (`action = "serve"`) or redirects to its
file (`"redirect"`), or hands its file to the web server (`"sendfile"`, Wagtail's SendFileView: `sendfile_response` with
`backend`, by default the `SENDFILE_BACKEND` setting; `image_serve_urls(; name = "wagtailimages_sendfile", action = "sendfile")`).
A missing source file is 410, a bad spec 400, a bad signature 403.
"""
function image_serve_view(; action::AbstractString = "serve", key = nothing, model = nothing, backend = nothing)
    action in ("serve", "redirect", "sendfile") || throw(ImproperlyConfigured("ServeView action must be either 'serve' or 'redirect'"))
    view = function (req; signature, image_id, filter_spec, kw...)
        verify_signature(signature, image_id, filter_spec; key) || throw(Juango.PermissionDenied())
        M = model === nothing ? get_image_model() : model
        id = tryparse(Int, string(image_id))
        img = id === nothing ? throw(Http404("No image")) : Juango.get_object_or_404(objects(M); id = id)
        r = try
            get_rendition(img, filter_spec)
        catch e
            e isa SourceImageIOError && return HttpResponse("Source image file not found"; content_type = "text/plain", status = 410)
            e isa InvalidFilterSpecError && return HttpResponse("Invalid filter spec: " * filter_spec; content_type = "text/plain", status = 400)
            rethrow()
        end
        action == "redirect" && return Juango.HttpResponseRedirect(r.file.url)
        if action == "sendfile"
            p = storage_path_or_nothing(r.file)
            if p !== nothing
                resp = sendfile_response(req, p; backend = something(backend, get(settings, :SENDFILE_BACKEND, nothing), Some(nothing)),
                                         mimetype = get(IMAGE_MIME_TYPES, String(Imaging.image_format(image_bytes(r))), nothing))
                Juango.setheader!(resp, "Content-Security-Policy", "default-src 'none'")
                Juango.setheader!(resp, "X-Content-Type-Options", "nosniff")
                return resp
            end
        end
        bytes = image_bytes(r)
        fmt = String(Imaging.image_format(bytes))
        resp = HttpResponse(bytes; content_type = get(IMAGE_MIME_TYPES, fmt, "application/octet-stream"))
        Juango.setheader!(resp, "Content-Security-Policy", "default-src 'none'")
        Juango.setheader!(resp, "X-Content-Type-Options", "nosniff")
        resp
    end
    Juango.cache_control(view; max_age = 3600, public = true)
end

"""
    image_serve_urls(; name="wagtailimages_serve", prefix="", action="serve", key=nothing, model=nothing)

The serve view's URL pattern, `<prefix>images/<signature>/<id>/<spec>/<file name>`; the other keywords go to
`image_serve_view`.
"""
image_serve_urls(; name = "wagtailimages_serve", prefix::AbstractString = "", kw...) =
    [re_path("^" * prefix * raw"images/(?P<signature>[^/]*)/(?P<image_id>\d*)/(?P<filter_spec>[^/]*)/[^/]*$", image_serve_view(; kw...); name)]

function cms_image_tag_library()
    lib = Juango.TagLibrary("cms_image_tags")
    for name in ("image", "srcset_image", "picture")
        Juango.tag!(lib, name, parse_image_tag)
    end
    Juango.simple_tag!(image_url_tag, lib, "image_url")
    lib
end
