# The v3 pages endpoints (Wagtail's wagtail/api/v3/routers/pages.py), under `cms_api_v3_urls()`'s "pages/":
#
#     GET    pages/                     listing ({"count", "items"}): ?type, ?child_of, ?descendant_of, ?ancestor_of,
#                                       ?translation_of, ?locale, ?site, field filters, ?order, ?search, ?limit, ?offset
#     GET    pages/find/                ?id or ?html_path: a 302 to the page's detail
#     GET    pages/<id>/                detail (?version=draft: its latest revision's, for an editor)
#     POST   pages/                     create (201): {field: value, ..., "meta": {"type", "parent_id", "action"}}
#     PATCH  pages/<id>/                update the fields given
#     DELETE pages/<id>/                delete (204), also POST|DELETE .../actions/delete/
#     GET    pages/<id>/revisions/[<revision_id>/]
#     GET    pages/<id>/workflow/[history/]
#     POST   pages/<id>/actions/{publish,unpublish,copy,move,revert,convert_alias,create_alias,copy_for_translation}/
#     POST   pages/<id>/actions/workflow/{submit,approve,reject,resume,cancel}/
#
# The listing, detail and find are open to anyone (the live pages they may see, as v2's); with a token, a user sees the
# pages they may edit or publish. The rest needs a token.

"Page's own fields every page type takes on create and update (Wagtail's `BASE_PAGE_FIELDS`)."
const PV3_BASE_FIELDS = ["title", "slug", "seo_title", "search_description", "show_in_menus"]
"The fields every page listing can be filtered and ordered by (Wagtail's `BASE_PAGE_READ_FIELDS`)."
const PV3_BASE_READ_FIELDS = vcat(PV3_BASE_FIELDS, ["id", "pk", "first_published_at", "locale"])
const PV3_LIST_PARAMS = Set(["type", "ancestor_of", "child_of", "descendant_of", "translation_of", "locale", "site", "limit", "offset",
                             "order", "search", "search_operator", "rich_text_format", "version", "fields"])

"The page types the API creates (Wagtail's page union): the creatable page models."
pv3_page_types() = Any[T for T in page_models() if is_creatable(T)]
pv3_type_of(label) = (i = findfirst(T -> sv3_label(T) == label, pv3_page_types()); i === nothing ? nothing : pv3_page_types()[i])
"The writable names of a page type: Page's own and its writable API fields."
pv3_writable(@nospecialize(T)) = unique!(vcat(PV3_BASE_FIELDS, sv3_writable_names(T)))
pv3_require_any(req, actions) = user_has_any_page_permission(req.user, actions) || throw(Juango.PermissionDenied())

"""
The pages a request may see (Wagtail's `get_pages_queryset`): anonymously, the live pages of the site (as v2's); with a
token, those the user may edit or publish. `T`: one page type's.
"""
function pv3_queryset(req, @nospecialize(T = Page))
    if !Juango.is_authenticated(req.user)
        qs = try
            get_public_pages_queryset(req; model = T)
        catch e
            e isa BadRequestError && throw(APIHttpError(400, e.msg))
            rethrow()
        end
        return qs
    end
    ids = values_list(pages_user_has_any_permission_for(req.user, ["change", "publish"]), :id; flat = true)
    filter(objects(T), Q(id__in = collect(ids)))
end
function pv3_page(req, id; qs = pv3_queryset(req))
    i = tryparse(Int, string(id))
    p = i === nothing ? nothing : first(filter(qs; id = i))
    p === nothing && throw(Http404("No Page matches the given query."))
    specific(p)
end
"A page by its id, among all pages, or a 404."
pv3_any_page(id) = pv3_page(nothing, id; qs = objects(Page))

# --- representations (Wagtail's BasePageSchema, PageSchema and the page meta schemas) -----------------------------------

pv3_detail_url(req, page) = sv3_full_url(req, "cmsapi_v3:detail_page"; page_id = page.id)
function sv3_full_url(req, name; kw...)
    path = try
        reverse_url(name; kw...)
    catch e
        e isa NoReverseMatch || rethrow()
        return nothing
    end
    sv3_absolute_url(req, path)
end
"A path as an absolute URL: with the API's base URL (`get_full_url`), else the request's scheme and host."
sv3_absolute_url(req, path) = get_base_url(req) === nothing ? Juango.build_absolute_uri(req, path) : get_full_url(req, path)
function pv3_html_url(req, page)
    try
        page_full_url(page, req)
    catch e
        e isa NoReverseMatch || rethrow()
        nothing
    end
end
"A page as a nested object (Wagtail's `SimpleBasePageSchema`: alias_of, parent)."
function pv3_simple(req, @nospecialize(page))
    page === nothing && return nothing
    p = specific(page)
    ODict{String,Any}("id" => p.id, "title" => p.title,
                      "meta" => ODict{String,Any}("type" => sv3_label(typeof(p)), "detail_url" => pv3_detail_url(req, p), "html_url" => pv3_html_url(req, p)))
end
"""
A page as the API shows it: the listing's (`detail = false`, Wagtail's `BasePageSchema`: id, title, meta) or the
detail's (its type's `api_fields` too, and more meta: `PageSchema`).
"""
function pv3_representation(req, @nospecialize(page); fmt = sv3_rich_text_format(req), detail::Bool = true, warnings = Any[])
    p = page
    d = ODict{String,Any}("id" => p.id, "title" => p.title)
    detail && sv3_api_fields!(d, p, fmt)
    loc = p.locale_id === nothing ? nothing : first(filter(objects(Locale); id = p.locale_id))
    meta = ODict{String,Any}("type" => sv3_label(typeof(p)), "detail_url" => pv3_detail_url(req, p), "html_url" => pv3_html_url(req, p),
                             "locale" => loc === nothing ? nothing : loc.language_code, "slug" => p.slug,
                             "first_published_at" => p.first_published_at === nothing ? nothing : sv3_value(p.first_published_at))
    if detail
        meta["show_in_menus"] = p.show_in_menus
        meta["seo_title"] = p.seo_title
        meta["search_description"] = p.search_description
        meta["alias_of"] = p.alias_of_id === nothing ? nothing : pv3_simple(req, first(filter(objects(Page); id = p.alias_of_id)))
        parent = p.id === nothing || p.depth === nothing || p.depth <= 1 ? nothing : get_parent(p)
        meta["parent"] = pv3_simple(req, parent)
    end
    isempty(warnings) || (meta["warnings"] = Any[sv3_removal(w) for w in warnings])
    d["meta"] = meta
    d
end
pv3_json(req, page; status = 200, kw...) = sv3_json(pv3_representation(req, page; kw...); status = status)

# --- the listing's filters (Wagtail's PageFilterSchema) -----------------------------------------------------------------

"`?type=` (one or more page types' labels), or a 422."
function pv3_types(req)
    raw = String[s for r in Juango.getlist(req.GET, "type") for s in split(r, ',') if !isempty(strip(s))]
    out = Any[]
    for (i, label) in enumerate(raw)
        T = strip(label) == sv3_label(Page) ? Page : pv3_type_of(strip(label))     # (Page: every page)
        T === nothing && sv3_invalid("literal_error", ("query", "filters", "type", i - 1), sv3_literal_msg(String[sv3_label(M) for M in pv3_page_types()]))
        push!(out, T)
    end
    out
end
function pv3_relative_page(req, name)
    raw = get(req.GET, name, "")
    isempty(raw) && return nothing, false
    if raw == "root" && name != "ancestor_of"
        site = api_site_for_request(req)
        site === nothing && return nothing, true
        return site.root_page, true
    end
    i = tryparse(Int, raw)
    i === nothing && sv3_invalid("int_parsing", ("query", name), "Input should be a valid integer, unable to parse string as an integer")
    i < 1 && sv3_invalid("greater_than", ("query", name), "Input should be greater than 0")
    first(filter(objects(Page); id = i)), true
end
function pv3_filters(req, @nospecialize(qs))
    haskey(req.GET, "child_of") && haskey(req.GET, "descendant_of") &&
        sv3_invalid("value_error", ("query",), "Value error, filtering by descendant_of with child_of is not supported.")
    p, given = pv3_relative_page(req, "ancestor_of")
    given && (qs = p === nothing ? filter(qs, Q(id__in = Int[])) : ancestor_of(qs, p))
    for name in ("child_of", "descendant_of")
        p, given = pv3_relative_page(req, name)
        given || continue
        qs = p === nothing ? filter(qs, Q(id__in = Int[])) : name == "child_of" ? child_of(qs, p) : descendant_of(qs, p)
    end
    p, given = pv3_relative_page(req, "translation_of")
    given && (qs = p === nothing ? filter(qs, Q(id__in = Int[])) : translation_of(qs, p))
    loc = get(req.GET, "locale", "")
    isempty(loc) || (qs = filter(qs; locale_id = sv3_locale(loc).id))
    qs
end
"""
Field filters on an endpoint's base read fields and a model's API fields (Wagtail's `APIFieldFilterSchema` with its
`base_fields`): `?<field>=<value>`; `reserved` are the endpoint's other parameters. (`Base`: the model of the base fields.)
"""
function sv3_base_field_filters(req, @nospecialize(T), @nospecialize(qs), base, reserved; @nospecialize(Base_ = T))
    names = Set(String[base; [f.name for f in get_fields_for_model(T; db_fields_only = true)]])
    for k in keys(req.GET)
        (k in reserved || !(k in names)) && continue
        v = get(req.GET, k, "")
        occursin('\0', v) && sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (null characters are not allowed)")
        if k in ("id", "pk")
            tryparse(Int, v) === nothing &&
                sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (Field 'id' expected a number but got '$v'.)")
            qs = filter(qs; id = parse(Int, v))
            continue
        end
        k == "locale" && continue
        sv3_is_tags_param(T, k) && (qs = sv3_tags_filter(req, qs, k); continue)
        f = Juango.findfield(modelmeta(T), Symbol(k))
        f === nothing && (f = Juango.findfield(modelmeta(Base_), Symbol(k)))
        (f === nothing || f.kind === :m2m) && continue
        if f.kind in (:int, :bigint, :smallint, :posint, :fk) && tryparse(Int, v) === nothing
            sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (Field '$k' expected a number but got '$v'.)")
        end
        lookup = f.kind === :fk ? Symbol(string(f.name) * "_id") : f.name
        qs = filter(qs; Dict{Symbol,Any}(lookup => f.kind === :bool ? parse_boolean(v) : v)...)
    end
    qs
end
"`?order=` on an endpoint's base read fields and a model's API fields (Wagtail's `OrderingSchema` with `base_fields`)."
function sv3_base_ordering(req, @nospecialize(T), @nospecialize(qs), base; default = "id")
    raw = collect(String, Juango.getlist(req.GET, "order"))
    isempty(raw) && return order_by(qs, default)
    fields = String[strip(s) for r in raw for s in split(r, ',') if !isempty(strip(s))]
    if "random" in fields
        length(fields) == 1 || sv3_invalid("value_error", (), "Value error, random ordering cannot be combined with other fields.")
        haskey(req.GET, "offset") && sv3_invalid("value_error", (), "Value error, random ordering with offset is not supported.")
        return order_by(qs, "?")
    end
    known = Set(String[base; [f.name for f in get_fields_for_model(T; db_fields_only = true)]])
    bad = String[lstrip(f, '-') for f in fields if !(lstrip(f, '-') in known)]
    isempty(bad) || sv3_invalid("value_error", (), "Value error, invalid fields for model $(nameof(T)): [" * join(("'$b'" for b in bad), ", ") * "].")
    order_by(qs, String[replace(f, "pk" => "id") for f in fields]...)
end

# --- the views ------------------------------------------------------------------------------------------------------------------

function pv3_listing_or_create(req)
    req.method == "POST" && return pv3_create(req)
    req.method == "GET" || return sv3_method_not_allowed(["GET", "POST"])
    types = pv3_types(req)
    any(M -> M === Page, types) && (types = Any[Page])
    T = length(types) == 1 ? types[1] : Page
    qs = pv3_queryset(req, T)
    length(types) > 1 && (qs = filter(qs; content_type_id__in = Int[get_for_model(M).id for M in types]))
    qs = pv3_filters(req, qs)
    qs = sv3_base_field_filters(req, T, qs, PV3_BASE_READ_FIELDS, PV3_LIST_PARAMS; Base_ = Page)
    qs = sv3_base_ordering(req, T, qs, PV3_BASE_READ_FIELDS; default = "path")
    qs = sv3_search(req, T, qs)
    fmt = sv3_rich_text_format(req)
    # (the listing's items are Wagtail's BasePageSchema: no API fields, so no tags to load)
    sv3_json(sv3_paginate(req, qs isa Juango.QuerySet ? qs : collect(qs), p -> pv3_representation(req, specific(p); fmt = fmt, detail = false)))
end

function pv3_find(req)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    page = nothing
    html_path = get(req.GET, "html_path", "")
    if !isempty(html_path)
        site = api_site_for_request(req)
        if site !== nothing
            parts = String[c for c in split(html_path, '/') if !isempty(c)]
            r = try
                route(specific(site.root_page), req, parts)
            catch e
                e isa Http404 || rethrow()
                nothing
            end
            p = r === nothing ? nothing : r isa RouteResult ? r.page : r isa Tuple ? r[1] : r
            page = p !== nothing && exists(filter(pv3_queryset(req); id = p.id)) ? p : nothing
        end
    end
    if page === nothing && haskey(req.GET, "id")
        page = pv3_page(req, get(req.GET, "id", ""))
    end
    page === nothing && throw(Http404("No Page matches the given query."))
    q = Juango.urlencode(Pair{String,String}[k => v for k in keys(req.GET) if !(k in ("id", "html_path")) for v in Juango.getlist(req.GET, k)])
    url = reverse_url("cmsapi_v3:detail_page"; page_id = page.id)
    Juango.HttpResponseRedirect(url * "?" * q)
end

function pv3_detail(req; page_id)
    if req.method == "GET"
        fmt = sv3_rich_text_format(req)
        version = get(req.GET, "version", "live")
        version in ("live", "draft") || sv3_invalid("literal_error", ("query", "version"), "Input should be 'live' or 'draft'")
        page = pv3_page(req, page_id)
        if version == "draft" && Juango.is_authenticated(req.user)
            sv3_check_can_view_revisions(req, page)
            page = latest_revision_as_object(page)
        end
        return pv3_json(req, page; fmt = fmt)
    end
    api_bearer_required(req)
    req.method == "PATCH" && return pv3_update(req, page_id)
    req.method == "DELETE" && return pv3_delete(req, page_id)
    sv3_method_not_allowed(["GET", "PATCH", "DELETE"])
end
"A write on an endpoint open to anyone: anonymous requests are refused (Wagtail's `BearerTokenAuth` on the write)."
api_bearer_required(req) = Juango.is_authenticated(req.user) || throw(Juango.PermissionDenied())

"The body's `meta` of a page create (Wagtail's `PageCreateMetaSchema` with its discriminated union)."
function pv3_create_meta(body)
    meta = get(body, "meta", nothing)
    t = meta isa AbstractDict ? get(meta, "type", nothing) : meta
    T = t isa AbstractString ? pv3_type_of(t) : nothing
    if T === nothing
        tag = t === nothing ? "" : t isa AbstractString ? t : sv3_py_literal(t)
        sv3_invalid("union_tag_invalid", ("body", "data"),
                    "Input tag '$tag' found using discriminate_meta_type() does not match any of the expected tags: " *
                    join(("'$(sv3_label(M))'" for M in pv3_page_types()), ", "))
    end
    pid = get(meta, "parent_id", nothing)
    pid === nothing && sv3_invalid("missing", ("body", "data", sv3_label(T), "meta", "parent_id"), "Field required")
    (pid isa Integer && !(pid isa Bool)) || sv3_invalid("int_type", ("body", "data", sv3_label(T), "meta", "parent_id"), "Input should be a valid integer")
    a = get(meta, "action", nothing)
    a === nothing || a == "publish" || sv3_invalid("literal_error", ("body", "data", sv3_label(T), "meta", "action"), "Input should be 'publish'")
    T, pid, a
end
"A JSON value as Python prints it (pydantic's messages)."
sv3_py_literal(v) = v isa AbstractString ? "'" * v * "'" : v isa AbstractVector ? "[" * join(sv3_py_literal.(v), ", ") * "]" :
                    v isa Bool ? (v ? "True" : "False") : v === nothing ? "None" : string(v)

function pv3_create(req)
    api_bearer_required(req)
    body = sv3_body(req)
    T, parent_id, action = pv3_create_meta(body)
    publish = action == "publish"
    fmt = sv3_rich_text_format(req)
    payload = Dict{String,Any}(k => v for (k, v) in body if k != "meta")
    writable = pv3_writable(T)
    sv3_missing_fields(T, payload; writable = filter(!=("slug"), writable))
    pv3_require_any(req, ["add"])
    parent = specific(pv3_any_page(parent_id))
    pp = page_permissions(parent, req.user)
    (can_add_subpage(pp) && T in creatable_subpage_models(specific_class(parent)) && can_create_at(T, parent)) ||
        throw(Juango.PermissionDenied("You do not have permission to create a page at this location."))
    publish && !can_publish_subpage(pp) && throw(Juango.PermissionDenied("You do not have permission to publish this page."))
    page = T(; owner = req.user)
    page.locale_id = parent.locale_id
    form, warnings = sv3_api_form(T, edit_handler(T), req.user, payload, page; partial = false, deferred = !publish,
                                  parent_page = parent, writable = writable)
    page_form_valid(form) || throw(sv3_form_errors(form))
    page = atomic() do
        p = save!(form; commit = false)
        if publish
            p = add_child!(parent, p)
            page_form_save_m2m!(form)
            set_default_privacy_setting!(p, req)
            rev = save_revision!(p; user = req.user, log_action = true)
            publish!(rev; user = req.user)
        else
            p.live = false
            p = Base.ScopedValues.with(PAGE_SAVE_CLEAN => false) do
                add_child!(parent, p)
            end
            page_form_save_m2m!(form)
            set_default_privacy_setting!(p, req)
            save_revision!(p; user = req.user, log_action = true, clean = false)
        end
        p
    end
    pv3_json(req, specific(get(objects(Page); id = page.id)); status = 201, fmt = fmt, warnings = warnings)
end

function pv3_update(req, page_id)
    fmt = sv3_rich_text_format(req)
    body = sv3_body(req)
    pv3_require_any(req, ["change"])
    real = pv3_any_page(page_id)
    T = typeof(real)
    action = sv3_meta(body, T)
    publish = action == "publish"
    payload = Dict{String,Any}(k => v for (k, v) in body if k != "meta")
    perms = page_permissions(real, req.user)
    can_edit(perms) || throw(Juango.PermissionDenied("You do not have permission to edit this page."))
    page_locked(perms) && throw(Juango.PermissionDenied("The page could not be saved as it is locked."))
    publish && !can_publish(perms) && throw(Juango.PermissionDenied("You do not have permission to publish this page."))
    real.alias_of_id === nothing || throw(Juango.PermissionDenied("An alias page can't be edited."))
    page = latest_revision_as_object(real)
    form, warnings = sv3_api_form(T, edit_handler(T), req.user, payload, page; partial = true, deferred = !publish,
                                  parent_page = specific(get_parent(real)), writable = pv3_writable(T))
    page_form_valid(form) || throw(sv3_form_errors(form))
    atomic() do
        p = save!(form; commit = real.live !== true)
        rev = save_revision!(p; user = req.user, log_action = true, clean = publish)
        publish && publish!(rev; user = req.user)
    end
    fresh = specific(get(objects(Page); id = real.id))
    pv3_json(req, publish ? fresh : latest_revision_as_object(fresh); fmt = fmt, warnings = warnings)
end

function pv3_delete(req, page_id)
    pv3_require_any(req, ["change"])
    page = pv3_any_page(page_id)
    can_delete(page_permissions(page, req.user)) || throw(Juango.PermissionDenied("You do not have permission to delete this page."))
    page_is_root(page) && throw(Juango.PermissionDenied("You do not have permission to delete this page."))
    delete_page!(page; user = req.user)
    HttpResponse(""; status = 204)
end
page_is_root(@nospecialize(page)) = page.depth !== nothing && page.depth <= 1
function pv3_delete_action(req; page_id)
    req.method in ("DELETE", "POST") || return sv3_method_not_allowed(["DELETE"])
    pv3_delete(req, page_id)
end

function pv3_revisions(req; page_id)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    pv3_require_any(req, ["add", "change", "publish"])
    page = pv3_page(req, page_id)
    sv3_check_can_view_revisions(req, page)
    qs = sv3_revision_filters(req, order_by(page_revisions(page), "-created_at", "-id"))
    sv3_json(sv3_paginate(req, qs, r -> sv3_revision(r)))
end
function pv3_revision_detail(req; page_id, revision_id)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    pv3_require_any(req, ["add", "change", "publish"])
    page = pv3_page(req, page_id)
    sv3_check_can_view_revisions(req, page)
    id = tryparse(Int, string(revision_id))
    (id === nothing || id < 1) && sv3_invalid("greater_than", ("path", "revision_id"), "Input should be greater than 0")
    r = first(filter(page_revisions(page); id = id))
    r === nothing && throw(Http404("No Revision matches the given query."))
    d = sv3_revision(r)
    d["content_type"] = sv3_content_type(r.content_type)
    d["base_content_type"] = sv3_content_type(r.base_content_type)
    d["content_object"] = pv3_representation(req, revision_object(r))
    sv3_json(d)
end

# --- actions ------------------------------------------------------------------------------------------------------------------

"A body's optional value of a type (pydantic's checks)."
function pv3_opt(body, name, kind; default = nothing)
    v = get(body, name, nothing)
    v === nothing && return default
    if kind === :bool
        v isa Bool || sv3_invalid("bool_type", ("body", "data", name), "Input should be a valid boolean")
    elseif kind === :posint
        (v isa Integer && !(v isa Bool)) || sv3_invalid("int_type", ("body", "data", name), "Input should be a valid integer")
        v > 0 || sv3_invalid("greater_than", ("body", "data", name), "Input should be greater than 0")
    elseif kind === :str
        v isa AbstractString || sv3_invalid("string_type", ("body", "data", name), "Input should be a valid string")
    end
    v
end
pv3_opt_body(req) = isempty(req.body) ? Dict{String,Any}() : sv3_body(req)
"A slug as the copy form's SlugField takes it (Wagtail's `_validate_slug`), or a 422."
function pv3_check_slug(slug)
    slug === nothing && return nothing
    unicode = get(settings, :WAGTAIL_ALLOW_UNICODE_SLUGS, true) !== false
    ok = unicode ? occursin(r"^[-\w]+\z", slug) : occursin(r"^[-a-zA-Z0-9_]+\z", slug)
    ok || sv3_invalid("value_error", ("body", "data", "slug"), unicode ?
                      "Value error, Enter a valid “slug” consisting of Unicode letters, numbers, underscores, or hyphens." :
                      "Value error, Enter a valid “slug” consisting of letters, numbers, underscores or hyphens.")
    slug
end

function pv3_publish(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["publish"])
    page = pv3_any_page(page_id)
    rev = latest_revision_of(page)
    perms = page_permissions(page, req.user)
    if rev === nothing
        can_publish(perms) || throw(Juango.PermissionDenied("You do not have permission to publish this page."))
        rev = save_revision!(page; user = req.user)
    end
    can_publish(perms) || throw(Juango.PermissionDenied("You do not have permission to publish this page."))
    publish!(rev; user = req.user)
    pv3_json(req, specific(get(objects(Page); id = page.id)))
end
function pv3_unpublish(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["publish"])
    body = pv3_opt_body(req)
    recursive = pv3_opt(body, "recursive", :bool; default = false)
    page = pv3_any_page(page_id)
    can_unpublish(page_permissions(page, req.user)) || throw(Juango.PermissionDenied("You do not have permission to unpublish this page."))
    unpublish!(page; user = req.user, include_descendants = recursive)
    pv3_json(req, specific(get(objects(Page); id = page.id)))
end
function pv3_copy(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["add"])
    body = pv3_opt_body(req)
    dest_id = pv3_opt(body, "destination_id", :posint)
    recursive = pv3_opt(body, "recursive", :bool; default = false)
    keep_live = pv3_opt(body, "keep_live", :bool; default = true)
    slug = pv3_check_slug(pv3_opt(body, "slug", :str))
    title = pv3_opt(body, "title", :str)
    page = pv3_any_page(page_id)
    dest = dest_id === nothing ? nothing : specific(pv3_any_page(dest_id))
    parent = something(dest, get_parent(page))
    attrs = Dict{Symbol,Any}()
    if slug !== nothing && !isempty(slug)
        attrs[:slug] = slug
    else
        avail = find_available_slug(parent, page.slug)
        avail == page.slug || (attrs[:slug] = avail)
    end
    title === nothing || isempty(title) || (attrs[:title] = title)
    if dest !== nothing && recursive && (dest.id == page.id || startswith(dest.path, page.path))
        sv3_invalid("copy_page_integrity_error", (), "You cannot copy a tree branch recursively into itself")
    end
    can_copy_to(page_permissions(page, req.user), parent; recursive = recursive) ||
        throw(Juango.PermissionDenied("You do not have permission to copy this page"))
    keep_live && !can_publish_subpage(page_permissions(parent, req.user)) &&
        throw(Juango.PermissionDenied("You do not have permission to publish a page at the destination."))
    s = get(attrs, :slug, page.slug)
    slug_is_available(s, parent) ||
        sv3_invalid("copy_page_integrity_error", (), "The slug '$s' is already in use at the selected parent page.")
    new = try
        copy_page!(page; to = dest, recursive = recursive, keep_live = keep_live, update_attrs = attrs, user = req.user)
    catch e
        e isa ArgumentError || rethrow()
        sv3_invalid("copy_page_integrity_error", (), e.msg)
    end
    pv3_json(req, specific(get(objects(Page); id = new.id)); status = 201)
end
const PV3_POSITIONS = ["first-child", "last-child", "left", "right", "first-sibling", "last-sibling"]
function pv3_move(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["change"])
    body = sv3_body(req)
    dest_id = pv3_opt(body, "destination_id", :posint)
    dest_id === nothing && sv3_invalid("missing", ("body", "data", "destination_id"), "Field required")
    pos = pv3_opt(body, "position", :str)
    pos === nothing || pos in PV3_POSITIONS ||
        sv3_invalid("literal_error", ("body", "data", "position"), sv3_literal_msg(PV3_POSITIONS))
    page = pv3_any_page(page_id)
    target = pv3_any_page(dest_id)
    perms = page_permissions(page, req.user)
    (can_move(perms) && can_move_to(perms, pos === nothing || pos in ("first-child", "last-child") ? target : get_parent(target))) ||
        throw(Juango.PermissionDenied("You do not have permission to move the page to the target specified."))
    try
        move_page!(page, target, something(pos, "last-child"); user = req.user)
    catch e
        e isa ArgumentError || rethrow()
        sv3_invalid("move_page_error", (), e.msg)
    end
    pv3_json(req, specific(get(objects(Page); id = page.id)))
end
function pv3_revert(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["change"])
    body = sv3_body(req)
    rid = pv3_opt(body, "revision_id", :posint)
    rid === nothing && sv3_invalid("missing", ("body", "data", "revision_id"), "Field required")
    page = pv3_any_page(page_id)
    r = first(filter(page_revisions(page); id = rid))
    r === nothing && throw(Http404("No Revision matches the given query."))
    perms = page_permissions(page, req.user)
    can_edit(perms) || throw(Juango.PermissionDenied("You do not have permission to edit this page."))
    page_locked(perms) && throw(Juango.PermissionDenied("The page could not be saved as it is locked."))
    new_rev = save_revision!(revision_object(r); user = req.user, previous_revision = r, log_action = true)
    pv3_json(req, revision_object(new_rev))
end
function pv3_convert_alias(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["change"])
    page = pv3_any_page(page_id)
    new = try
        convert_alias!(page; user = req.user)
    catch e
        e isa ArgumentError || rethrow()
        sv3_invalid("convert_alias_page_error", (), e.msg)
    end
    pv3_json(req, specific(get(objects(Page); id = page.id)))
end
function pv3_create_alias(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["add"])
    body = pv3_opt_body(req)
    dest_id = pv3_opt(body, "destination_id", :posint)
    recursive = pv3_opt(body, "recursive", :bool; default = false)
    slug = pv3_check_slug(pv3_opt(body, "slug", :str))
    page = pv3_any_page(page_id)
    dest = dest_id === nothing ? nothing : specific(pv3_any_page(dest_id))
    parent = something(dest, get_parent(page))
    slug = slug === nothing || isempty(slug) ? find_available_slug(parent, page.slug) : slug
    can_copy_to(page_permissions(page, req.user), parent; recursive = recursive) ||
        throw(Juango.PermissionDenied("You do not have permission to create an alias of this page here."))
    slug_is_available(slug, parent) ||
        sv3_invalid("create_page_alias_integrity_error", (), "The slug '$slug' is already in use at the selected parent page.")
    new = try
        create_alias!(page; recursive = recursive, parent = dest, update_slug = slug, user = req.user)
    catch e
        e isa ArgumentError || rethrow()
        sv3_invalid("create_page_alias_integrity_error", (), e.msg)
    end
    pv3_json(req, specific(get(objects(Page); id = new.id)); status = 201)
end
function pv3_copy_for_translation(req; page_id)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    pv3_require_any(req, ["add"])
    body = sv3_body(req)
    code = pv3_opt(body, "locale", :str)
    code === nothing && sv3_invalid("missing", ("body", "data", "locale"), "Field required")
    copy_parents = pv3_opt(body, "copy_parents", :bool; default = false)
    alias = pv3_opt(body, "alias", :bool; default = false)
    recursive = pv3_opt(body, "recursive", :bool; default = false)
    i18n_enabled() || throw(Http404("Internationalization is not enabled."))
    page = pv3_any_page(page_id)
    locale = sv3_locale(code)
    new = copy_for_translation(page, locale; copy_parents = copy_parents, alias = alias, user = req.user, include_subtree = recursive)
    pv3_json(req, specific(get(objects(Page); id = new.id)); status = 201)
end

function pv3_workflow_status(req; page_id)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    page = pv3_any_page(page_id)
    sv3_check_can_view_workflow(page, req.user)
    sv3_json(sv3_workflow_status(req, page))
end
function pv3_workflow_history(req; page_id)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    page = pv3_any_page(page_id)
    sv3_check_can_view_workflow(page, req.user)
    sv3_json(sv3_paginate(req, order_by(workflow_states(page), "-created_at", "-id"), ws -> sv3_workflow_state(ws)))
end
function pv3_workflow_transition(req; page_id, transition)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    transition in ("submit", "resume") && pv3_require_any(req, ["change"])
    page = pv3_any_page(page_id)
    sv3_do_transition!(req, page, transition)
    sv3_json(sv3_workflow_status(req, pv3_any_page(page_id)))
end

"The pages endpoints' URL patterns (under `cms_api_v3_urls()`)."
function pv3_urlpatterns()
    p = Juango.path
    list = sv3_view(pv3_listing_or_create; anonymous = true)
    detail = sv3_view(pv3_detail; anonymous = true)
    pats = Any[
        p("pages/", list; name = "list_pages"),
        p("pages/", list; name = "create_page"),
        p("pages/find/", sv3_view(pv3_find; anonymous = true); name = "find_page"),
        p("pages/<str:page_id>/", detail; name = "detail_page"),
        p("pages/<str:page_id>/", detail; name = "update_page"),
        p("pages/<str:page_id>/", detail; name = "delete_page"),
        p("pages/<str:page_id>/revisions/", sv3_view(pv3_revisions); name = "list_page_revisions"),
        p("pages/<str:page_id>/revisions/<str:revision_id>/", sv3_view(pv3_revision_detail); name = "detail_page_revision"),
        p("pages/<str:page_id>/workflow/", sv3_view(pv3_workflow_status); name = "get_page_workflow"),
        p("pages/<str:page_id>/workflow/history/", sv3_view(pv3_workflow_history); name = "list_page_workflow_history"),
    ]
    for (a, f) in (("publish", pv3_publish), ("unpublish", pv3_unpublish), ("copy", pv3_copy), ("move", pv3_move),
                   ("delete", pv3_delete_action), ("revert", pv3_revert), ("convert_alias", pv3_convert_alias),
                   ("create_alias", pv3_create_alias), ("copy_for_translation", pv3_copy_for_translation))
        push!(pats, p("pages/<str:page_id>/actions/$a/", sv3_view(f); name = "pages_actions_$a"))
    end
    for t in ("submit", "approve", "reject", "resume", "cancel")
        push!(pats, p("pages/<str:page_id>/actions/workflow/$t/", sv3_view(pv3_workflow_transition; transition = t);
                      name = "pages_actions_workflow_$t"))
    end
    pats
end
