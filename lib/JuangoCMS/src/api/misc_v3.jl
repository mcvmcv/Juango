# The v3 API's other endpoints (Wagtail's wagtail/api/v3/routers/sites.py, whoami.py, schema.py, wagtail/locales/api/v3
# and wagtail/contrib/redirects/api/v3), under `cms_api_v3_urls()`:
#
#     GET    whoami/                    the token's user, their profile and groups (a token required)
#     GET    schema/                    the content types the API serves: {"types": [{"name", "label"}]} (a token required)
#     GET    schema/<type>/             a type's JSON schemas: {"read", "create", "patch"} (404 for an unknown type)
#     GET    sites/  POST sites/        the sites (a token, and a permission on Site); create (201) through the site form
#     GET    sites/<id>/  PUT  DELETE   one site; replace it; delete it (204)
#     GET    locales/  POST locales/    the locales ("cmslocales"), as the sites; create from {"language_code"}
#     GET    locales/<id>/  PUT  DELETE (the last locale, or one in use, can't be deleted: 422)
#     GET    redirects/  POST           the redirects ("cmsredirects"): reads open to anyone, writes need a token
#     GET    redirects/find/            ?html_path= (as the middleware finds it) or ?id=: a 302 to the redirect's detail
#     GET    redirects/<id>/  PUT  DELETE

xv3_policy(@nospecialize(T)) = permission_policy_for(T)
"Wagtail's `require_any_permission`: the user has one of the actions on the model, or PermissionDenied (a 403)."
xv3_require_any(req, @nospecialize(T), actions = ["add", "change", "delete", "view"]) =
    user_has_any_permission(xv3_policy(T), req.user, actions) || throw(Juango.PermissionDenied())
"The object of a model by its id, from `qs`, or a 404."
function xv3_object(@nospecialize(T), id; qs = objects(T))
    i = tryparse(Int, string(id))
    o = i === nothing ? nothing : first(filter(qs; id = i))
    o === nothing && throw(Http404("No $(nameof(T)) matches the given query."))
    o
end
"A JSON body's values as a form takes them (`key => form data key`, each converted as the media endpoints' are)."
function xv3_form_data(body, names)
    d = Dict{String,Any}()
    for (src, dst) in names
        haskey(body, src) || continue
        d[dst] = mv3_form_value(body[src])
    end
    d
end
"A body's field that must be there (a pydantic `missing` error otherwise)."
xv3_required(body, name) = haskey(body, name) || sv3_invalid("missing", ("body", "data", name), "Field required")

# --- whoami (Wagtail's routers/whoami.py) -------------------------------------------------------------------------------------

"`GET whoami/`: the token's user (`id` as a string, `username`, `email`, names, `is_superuser`), `profile` (`avatar_url`) and `groups`."
function xv3_whoami(req)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    u = req.user
    profile = first(filter(objects(UserProfile); user_id = u.pk))
    sv3_json(ODict{String,Any}(
        "user" => ODict{String,Any}("id" => string(u.pk), "username" => string(Juango.get_username(u)),
                                    "email" => string(something(u.email, "")), "first_name" => string(something(u.first_name, "")),
                                    "last_name" => string(something(u.last_name, "")), "is_superuser" => u.is_superuser === true),
        "profile" => ODict{String,Any}("avatar_url" => profile === nothing || isempty(profile.avatar) ? nothing : profile.avatar.url),
        "groups" => Any[g.name for g in order_by(u.groups, "name")]))
end

# --- schema discovery (Wagtail's routers/schema.py and the content type registry) ---------------------------------------------

"The `\$ref`s a schema refers to, rewritten from the OpenAPI document's components to the schema's own `\$defs`."
function xv3_localise_refs(x, refs)
    if x isa AbstractDict
        d = ODict{String,Any}()
        for (k, v) in x
            if k == "\$ref" && v isa AbstractString && startswith(v, OA3_REF)
                name = v[(length(OA3_REF) + 1):end]
                push!(refs, name)
                d[k] = "#/\$defs/" * name
            else
                d[k] = xv3_localise_refs(v, refs)
            end
        end
        return d
    end
    x isa AbstractVector && return Any[xv3_localise_refs(v, refs) for v in x]
    x
end
"""
A schema of the OpenAPI document's as a JSON schema of its own (pydantic's `model_json_schema`): its `meta` object as a
`<Object>MetaSchema` (optional and nullable in a patch), the schemas it refers to in its `\$defs`.
"""
function xv3_json_schema(components, name, object_name, direction)
    s = deepcopy(components[name])
    props = get(s, "properties", nothing)
    defs = ODict{String,Any}()
    if props isa AbstractDict && haskey(props, "meta")
        meta = props["meta"]
        mname = object_name * (direction == "read" ? "" : direction == "create" ? "Create" : "Update") * "MetaSchema"
        m = ODict{String,Any}("type" => "object", "title" => mname, "properties" => get(meta, "properties", ODict{String,Any}()))
        haskey(meta, "required") && (m["required"] = meta["required"])
        defs[mname] = m
        ref = ODict{String,Any}("\$ref" => OA3_REF * mname)
        props["meta"] = direction == "patch" ? ODict{String,Any}("anyOf" => Any[ref, ODict{String,Any}("type" => "null")], "default" => nothing) : ref
        direction == "patch" && haskey(s, "required") && (s["required"] = filter(!=("meta"), s["required"]))
    end
    all_components = copy(components)
    for (k, v) in defs
        all_components[k] = v
    end
    refs = Set{String}()
    s = xv3_localise_refs(s, refs)
    seen = Set{String}()
    while !isempty(setdiff(refs, seen))
        for r in collect(setdiff(refs, seen))
            push!(seen, r)
            haskey(all_components, r) || continue
            defs[r] = xv3_localise_refs(all_components[r], refs)
        end
    end
    used = ODict{String,Any}()
    for (k, v) in defs
        k in seen && (used[k] = v)
    end
    isempty(used) || (s["\$defs"] = used)
    s
end

"""
The content types the v3 API serves (Wagtail's `ContentTypeRegistry`): each page type (`Page` itself with its read schema
only), each snippet model with `api_fields`, the image and the document models; `name` =>
(label, the OpenAPI document's schema name prefix, the object name).
"""
function xv3_content_types()
    out = ODict{String,Any}()
    for T in page_models()
        out[sv3_label(T)] = (string(modelmeta(T).verbose_name), (T === Page ? "BasePage" : string(nameof(T)) * "Page"), string(nameof(T)), T)
    end
    for T in api_snippet_models()
        out[sv3_label(T)] = (string(modelmeta(T).verbose_name), string(nameof(T)), string(nameof(T)), T)
    end
    for (T, nm) in ((get_image_model(), "Image"), (get_document_model(), "Document"))
        out[sv3_label(T)] = (string(modelmeta(T).verbose_name), nm, string(nameof(T)), T)
    end
    out
end

"`GET schema/`: the registered content types (`{\"types\": [{\"name\", \"label\"}]}`)."
function xv3_schema_list(req)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    sv3_json(ODict{String,Any}("types" => Any[ODict{String,Any}("name" => k, "label" => v[1]) for (k, v) in xv3_content_types()]))
end

"`GET schema/<type_name>/`: the type's `read`, `create` and `patch` JSON schemas (`{\"description\": \"Not available.\"}` for none)."
function xv3_schema_detail(req; type_name)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    types = xv3_content_types()
    haskey(types, string(type_name)) || throw(Http404("Unknown content type: $type_name"))
    _, prefix, object_name, T = types[string(type_name)]
    components = cms_api_v3_openapi(req)["components"]["schemas"]
    na = ODict{String,Any}("description" => "Not available.")
    creatable = T !== Page        # (the base page type: its read schema only, as Wagtail's)
    out = ODict{String,Any}("read" => haskey(components, prefix * "Schema") ? xv3_json_schema(components, prefix * "Schema", object_name, "read") : na)
    for (dir, suffixes) in (("create", ("CreateSchema",)), ("patch", ("UpdateSchema", "PatchSchema")))
        i = findfirst(sfx -> haskey(components, prefix * sfx), suffixes)
        out[dir] = creatable && i !== nothing ? xv3_json_schema(components, prefix * suffixes[i], object_name, dir) : na
    end
    sv3_json(out)
end

# --- sites (Wagtail's routers/sites.py) --------------------------------------------------------------------------------------

"A site as the API shows it (Wagtail's SiteSchema)."
xv3_site(s) = ODict{String,Any}("id" => s.id, "hostname" => s.hostname, "port" => s.port, "site_name" => s.site_name,
                                "root_page_id" => s.root_page_id, "is_default_site" => s.is_default_site)
"The site form (Wagtail's SiteForm): hostname, port, site name, root page and whether it's the default site."
xv3_site_form(; data, instance = Site()) =
    Juango.ModelForm(Site; data = data, instance = instance, fields = [:hostname, :port, :site_name, :root_page, :is_default_site])
"A site's form data from a JSON body (Wagtail's SiteInputSchema: hostname required, port 80, site_name \"\", root_page_id required)."
function xv3_site_data(body)
    xv3_required(body, "hostname")
    xv3_required(body, "root_page_id")
    d = xv3_form_data(body, ("hostname" => "hostname", "port" => "port", "site_name" => "site_name", "root_page_id" => "root_page",
                             "is_default_site" => "is_default_site"))
    get!(d, "port", "80")
    get!(d, "site_name", "")
    get!(d, "is_default_site", "false")
    d
end

function xv3_sites(req)
    if req.method == "POST"
        xv3_require_any(req, Site, ["add"])
        form = xv3_site_form(; data = xv3_site_data(sv3_body(req)))
        Juango.is_valid(form) || throw(sv3_form_errors(form))
        s = atomic() do
            o = save!(form); log_action(o, "wagtail.create"; user = req.user, content_changed = true); o
        end
        return sv3_json(xv3_site(s); status = 201)
    end
    req.method == "GET" || return sv3_method_not_allowed(["GET", "POST"])
    xv3_require_any(req, Site)
    sv3_json(sv3_paginate(req, order_by(instances_user_has_any_permission_for(xv3_policy(Site), req.user, ["add", "change", "delete", "view"]), "id"), xv3_site))
end

function xv3_site_detail(req; site_id)
    if req.method == "GET"
        xv3_require_any(req, Site)
        return sv3_json(xv3_site(xv3_object(Site, site_id; qs = instances_user_has_any_permission_for(xv3_policy(Site), req.user,
                                                                                                        ["add", "change", "delete", "view"]))))
    elseif req.method == "PUT"
        xv3_require_any(req, Site, ["change"])
        s = xv3_object(Site, site_id)
        form = xv3_site_form(; data = xv3_site_data(sv3_body(req)), instance = s)
        Juango.is_valid(form) || throw(sv3_form_errors(form))
        s = atomic() do
            o = save!(form); log_action(o, "wagtail.edit"; user = req.user, content_changed = true); o
        end
        return sv3_json(xv3_site(s))
    elseif req.method == "DELETE"
        xv3_require_any(req, Site, ["delete"])
        s = xv3_object(Site, site_id)
        atomic() do
            log_action(s, "wagtail.delete"; user = req.user, deleted = true)
            Juango.delete!(s)
        end
        return HttpResponse(""; status = 204)
    end
    sv3_method_not_allowed(["GET", "PUT", "DELETE"])
end

# --- locales (Wagtail's wagtail/locales/api/v3) ---------------------------------------------------------------------------------

xv3_require_locales_app() = Juango.is_installed("cmslocales") || throw(Http404("Not found"))
"Whether a locale is the default one (the locale of LANGUAGE_CODE)."
function xv3_is_default_locale(l)
    d = try
        default_locale()
    catch e
        e isa Union{DoesNotExist,KeyError,ImproperlyConfigured} || rethrow()
        nothing
    end
    d !== nothing && d.id == l.id
end
"A locale as the API shows it (Wagtail's LocaleSchema)."
xv3_locale(l) = ODict{String,Any}("meta" => ODict{String,Any}("type" => sv3_label(Locale)), "id" => l.id, "language_code" => l.language_code,
                                  "display_name" => locale_display_name(l), "is_bidi" => locale_is_bidi(l), "is_default" => xv3_is_default_locale(l))
"A locale's form from a JSON body (`{\"language_code\"}`), checked."
function xv3_locale_form(body; instance = nothing)
    xv3_required(body, "language_code")
    form = locale_form(; data = xv3_form_data(body, ("language_code" => "language_code",)), instance = instance)
    Juango.is_valid(form) || throw(sv3_form_errors(form))
    form
end

function xv3_locales(req)
    xv3_require_locales_app()
    if req.method == "POST"
        xv3_require_any(req, Locale, ["add"])
        form = xv3_locale_form(sv3_body(req))
        l = atomic() do
            o = create(Locale; language_code = form.cleaned_data[:language_code])
            log_action(o, "wagtail.create"; user = req.user, content_changed = true)
            o
        end
        return sv3_json(xv3_locale(l); status = 201)
    end
    req.method == "GET" || return sv3_method_not_allowed(["GET", "POST"])
    xv3_require_any(req, Locale)
    sv3_json(sv3_paginate(req, order_by(instances_user_has_any_permission_for(xv3_policy(Locale), req.user, ["add", "change", "delete", "view"]), "id"),
                          xv3_locale))
end

function xv3_locale_detail(req; locale_id)
    xv3_require_locales_app()
    if req.method == "GET"
        xv3_require_any(req, Locale)
        return sv3_json(xv3_locale(xv3_object(Locale, locale_id; qs = instances_user_has_any_permission_for(xv3_policy(Locale), req.user,
                                                                                                            ["add", "change", "delete", "view"]))))
    elseif req.method == "PUT"
        xv3_require_any(req, Locale, ["change"])
        l = xv3_object(Locale, locale_id)
        form = xv3_locale_form(sv3_body(req); instance = l)
        atomic() do
            l.language_code = form.cleaned_data[:language_code]
            save!(l)
            log_action(l, "wagtail.edit"; user = req.user, content_changed = true)
        end
        return sv3_json(xv3_locale(l))
    elseif req.method == "DELETE"
        xv3_require_any(req, Locale, ["delete"])
        l = xv3_object(Locale, locale_id)
        msg = locale_cannot_delete_message(l)
        msg === nothing || throw(ValidationError(msg))
        atomic() do
            log_action(l, "wagtail.delete"; user = req.user, deleted = true)
            Juango.delete!(l)
        end
        return HttpResponse(""; status = 204)
    end
    sv3_method_not_allowed(["GET", "PUT", "DELETE"])
end

# --- redirects (Wagtail's wagtail/contrib/redirects/api/v3) ---------------------------------------------------------------------

xv3_require_redirects_app() = Juango.is_installed("cmsredirects") || throw(Http404("Not found"))
"The fields the redirects listing filters and orders by (Wagtail's `BASE_REDIRECT_READ_FIELDS`)."
const XV3_REDIRECT_FIELDS = ["id", "old_path", "site", "is_permanent", "redirect_page", "redirect_page_route_path", "automatically_created", "created_at"]
"A redirect as the API shows it (Wagtail's RedirectSchema): its fields, and `location`, where it goes."
xv3_redirect(r) = ODict{String,Any}("id" => r.id, "old_path" => r.old_path, "site_id" => r.site_id, "is_permanent" => r.is_permanent,
                                    "redirect_page_id" => r.redirect_page_id, "redirect_page_route_path" => r.redirect_page_route_path,
                                    "redirect_link" => something(r.redirect_link, ""), "automatically_created" => r.automatically_created,
                                    "created_at" => r.created_at === nothing ? nothing : sv3_value(r.created_at),
                                    "location" => redirect_link_url(r))

"The listing's field filters (Wagtail's `APIFieldFilterSchema`): a field's exact value; other parameters are ignored."
function xv3_redirect_filters(req, qs)
    for k in keys(req.GET)
        k in XV3_REDIRECT_FIELDS || continue
        v = get(req.GET, k, "")
        occursin('\0', v) && sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (null characters are not allowed)")
        f = Juango.findfield(modelmeta(Redirect), Symbol(k))
        if f.kind in (:auto, :bigauto, :fk)
            tryparse(Int, v) === nothing &&
                sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (Field '$k' expected a number but got '$v'.)")
        end
        lookup = f.kind === :fk ? Symbol(k * "_id") : Symbol(k)
        qs = filter(qs; Dict{Symbol,Any}(lookup => f.kind === :bool ? parse_boolean(v) : v)...)
    end
    qs
end
"`?order=` (Wagtail's `OrderingSchema`, of the read fields)."
function xv3_redirect_ordering(req, qs)
    fields = String[strip(s) for r in Juango.getlist(req.GET, "order") for s in split(r, ',') if !isempty(strip(s))]
    isempty(fields) && return qs
    if "random" in fields
        length(fields) == 1 || sv3_invalid("value_error", (), "Value error, random ordering cannot be combined with other fields.")
        return order_by(qs, "?")
    end
    bad = String[lstrip(f, '-') for f in fields if !(lstrip(f, '-') in XV3_REDIRECT_FIELDS)]
    isempty(bad) || sv3_invalid("value_error", (), "Value error, invalid fields for model Redirect: [" * join(("'$b'" for b in bad), ", ") * "].")
    order_by(qs, fields...)
end

"A redirect's form from a JSON body (Wagtail's RedirectInputSchema through RedirectForm)."
function xv3_redirect_form(body; instance = nothing)
    xv3_required(body, "old_path")
    d = xv3_form_data(body, ("old_path" => "old_path", "site" => "site", "is_permanent" => "is_permanent", "redirect_page_id" => "redirect_page",
                             "redirect_link" => "redirect_link"))
    get!(d, "is_permanent", "true")
    form = redirect_form(; data = d, instance = instance)
    Juango.is_valid(form) || throw(sv3_form_errors(form))
    form
end
"Save a redirect's form (with its route path, which the admin's form doesn't take), logged as `action`."
function xv3_save_redirect!(req, form, body, action)
    atomic() do
        o = Juango.save!(form; commit = false)
        o.redirect_page_route_path = string(something(get(body, "redirect_page_route_path", nothing), ""))
        save!(o)
        log_action(o, action; user = req.user, content_changed = true)
        o
    end
end

function xv3_redirects(req)
    xv3_require_redirects_app()
    if req.method == "POST"
        Juango.is_authenticated(req.user) || return api_problem_response(401; detail = "Unauthorized")
        xv3_require_any(req, Redirect, ["add"])
        body = sv3_body(req)
        r = xv3_save_redirect!(req, xv3_redirect_form(body), body, "wagtail.create")
        return sv3_json(xv3_redirect(get(objects(Redirect); id = r.id)); status = 201)
    end
    req.method == "GET" || return sv3_method_not_allowed(["GET", "POST"])
    qs = xv3_redirect_ordering(req, xv3_redirect_filters(req, order_by(objects(Redirect), "id")))
    sv3_json(sv3_paginate(req, qs, xv3_redirect))
end

"`GET redirects/find/`: the redirect of `html_path` (as the middleware finds it), else of `id`; a 302 to its detail."
function xv3_redirect_find(req)
    xv3_require_redirects_app()
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    r = nothing
    path = get(req.GET, "html_path", "")
    isempty(path) || (r = get_redirect(req, normalise_path(path)))
    id = get(req.GET, "id", "")
    if r === nothing && !isempty(id)
        r = xv3_object(Redirect, id)
    end
    r === nothing && throw(Http404("No Redirect matches the given query."))
    q = String[Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, vs) in req.GET.data if !(k in ("id", "html_path")) for v in vs]
    Juango.HttpResponseRedirect(reverse_url("cmsapi_v3:detail_redirect"; redirect_id = r.id) * "?" * join(q, "&"))
end

function xv3_redirect_detail(req; redirect_id)
    xv3_require_redirects_app()
    req.method == "GET" && return sv3_json(xv3_redirect(xv3_object(Redirect, redirect_id)))
    req.method in ("PUT", "DELETE") || return sv3_method_not_allowed(["GET", "PUT", "DELETE"])
    Juango.is_authenticated(req.user) || return api_problem_response(401; detail = "Unauthorized")
    if req.method == "PUT"
        xv3_require_any(req, Redirect, ["change"])
        r = xv3_object(Redirect, redirect_id)
        body = sv3_body(req)
        xv3_save_redirect!(req, xv3_redirect_form(body; instance = r), body, "wagtail.edit")
        return sv3_json(xv3_redirect(get(objects(Redirect); id = r.id)))
    end
    xv3_require_any(req, Redirect, ["delete"])
    r = xv3_object(Redirect, redirect_id)
    atomic() do
        log_action(r, "wagtail.delete"; user = req.user, deleted = true)
        Juango.delete!(r)
    end
    HttpResponse(""; status = 204)
end

"The URL patterns of these endpoints (under `cms_api_v3_urls()`)."
function xv3_urlpatterns()
    p = Juango.path
    sites, site = sv3_view(xv3_sites), sv3_view(xv3_site_detail)
    locales, locale = sv3_view(xv3_locales), sv3_view(xv3_locale_detail)
    redirects, redirect = sv3_view(xv3_redirects; anonymous = true), sv3_view(xv3_redirect_detail; anonymous = true)
    Any[
        p("whoami/", sv3_view(xv3_whoami); name = "whoami"),
        p("schema/", sv3_view(xv3_schema_list); name = "list_schemas"),
        p("schema/<str:type_name>/", sv3_view(xv3_schema_detail); name = "get_schema_for_type"),
        p("sites/", sites; name = "list_sites"), p("sites/", sites; name = "create_site"),
        p("sites/<str:site_id>/", site; name = "detail_site"), p("sites/<str:site_id>/", site; name = "update_site"),
        p("sites/<str:site_id>/", site; name = "delete_site"),
        p("locales/", locales; name = "list_locales"), p("locales/", locales; name = "create_locale"),
        p("locales/<str:locale_id>/", locale; name = "detail_locale"), p("locales/<str:locale_id>/", locale; name = "update_locale"),
        p("locales/<str:locale_id>/", locale; name = "delete_locale"),
        p("redirects/", redirects; name = "list_redirects"), p("redirects/", redirects; name = "create_redirect"),
        p("redirects/find/", sv3_view(xv3_redirect_find; anonymous = true); name = "find_redirect"),
        p("redirects/<str:redirect_id>/", redirect; name = "detail_redirect"), p("redirects/<str:redirect_id>/", redirect; name = "update_redirect"),
        p("redirects/<str:redirect_id>/", redirect; name = "delete_redirect"),
    ]
end
