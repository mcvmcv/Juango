# The v3 snippets API (Wagtail's wagtail/snippets/api/v3 and the parts of wagtail/api/v3 it stands on): a JSON read and
# write API for the snippet models that have `api_fields`, authenticated by bearer tokens (`APIToken`), answering errors
# as RFC 7807 `application/problem+json`. Mount it with
#
#     path("api/v3/", cms_api_v3_urls())          # namespace "cmsapi_v3": list_snippets, detail_snippet, create_snippet, ...
#
# and give clients a token: `token, plaintext = create_api_token!(; user, name = "CI")` (only a digest is stored). Each
# request sends `Authorization: Bearer <plaintext>`; a session cookie never authenticates.
#
# Endpoints (`<type>` is a model's label, "app.Model"; `<pk>` its key, quoted as the admin quotes it):
#
#     GET    snippets/<type>/                 listing ({"count", "items"}): ?limit, ?offset, field filters, ?order, ?search
#     POST   snippets/<type>/                 create (201): {field: value, ..., "meta": {"action": "publish"}}
#     GET    snippets/<type>/<pk>/            detail (?version=draft: the latest revision's)
#     PATCH  snippets/<type>/<pk>/            update the fields given
#     DELETE snippets/<type>/<pk>/            delete (204), also POST .../actions/delete/
#     GET    snippets/<type>/<pk>/revisions/[<id>/]
#     POST   snippets/<type>/<pk>/actions/{publish,unpublish,revert}/
#     GET    snippets/<type>/<pk>/workflow/[history/]
#     POST   snippets/<type>/<pk>/actions/workflow/{submit,approve,reject,resume,cancel}/
#
# Rich text fields take database HTML or `{"format": "db_markdown", "content": ...}`, cleaned to the field's features
# (`convert_rich_text_input`); what was taken out is in the response's `meta.warnings`. Outputs honour `?rich_text_format=`.
# Not ported: child relations (InlinePanels) and StreamFields in writes, translations (?locale, copy_for_translation), the
# OpenAPI schema and docs.

# --- tokens (Wagtail's APIToken) ------------------------------------------------------------------------------------------

"A bearer token of the API (Wagtail's `APIToken`): only its digest (`key_hash`) and display prefix are stored."
@model struct APIToken
    user = ForeignKey(:__user_model__; on_delete = :CASCADE, related_name = :api_tokens, verbose_name = "user")
    name = CharField(max_length = 255, verbose_name = "name", help_text = "A human-readable label to identify this token.")
    key_hash = CharField(max_length = 64, unique = true, editable = false)
    prefix = CharField(max_length = 16, editable = false)
    created = DateTimeField(auto_now_add = true, verbose_name = "created")
    revoked_at = DateTimeField(null = true, blank = true, verbose_name = "revoked at")
    last_used_at = DateTimeField(null = true, blank = true, verbose_name = "last used at")
    Meta(table = "cms_apitoken", app_label = "cms", verbose_name = "API token", verbose_name_plural = "API tokens")
end
Base.show(io::IO, t::APIToken) = print(io, t.name, " (", t.prefix, "…)")

const API_TOKEN_BASE62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
const API_TOKEN_PREFIX = "wagtail_"
const API_TOKEN_SECRET_BYTES = 20
const API_TOKEN_SECRET_LENGTH = ceil(Int, API_TOKEN_SECRET_BYTES * 8 * log(2) / log(62))     # (27)
const API_TOKEN_CHECKSUM_LENGTH = ceil(Int, 32 * log(2) / log(62))                          # (6)
const API_TOKEN_DISPLAY_PREFIX_LENGTH = length(API_TOKEN_PREFIX) + 4

function sv3_base62(value::Integer, len::Int)
    v = BigInt(value)
    cs = Char[]
    for _ in 1:len
        v, r = divrem(v, 62)
        push!(cs, API_TOKEN_BASE62[r + 1])
    end
    String(reverse!(cs))
end
sv3_token_checksum(secret) = sv3_base62(Juango.crc32(Vector{UInt8}(codeunits(API_TOKEN_PREFIX * secret))), API_TOKEN_CHECKSUM_LENGTH)

"`generate_api_token()`: a new plaintext token, `wagtail_<secret><checksum>` (Wagtail's `APIToken.generate_token`)."
function generate_api_token()
    bytes = rand(Juango.SECURE_RNG, UInt8, API_TOKEN_SECRET_BYTES)
    secret = sv3_base62(foldl((a, b) -> a * 256 + b, BigInt.(bytes); init = BigInt(0)), API_TOKEN_SECRET_LENGTH)
    API_TOKEN_PREFIX * secret * sv3_token_checksum(secret)
end
"`validate_api_token_format(token)`: whether a token could exist (its prefix, length, characters and checksum)."
function validate_api_token_format(token::AbstractString)
    startswith(token, API_TOKEN_PREFIX) || return false
    body = token[(length(API_TOKEN_PREFIX) + 1):end]
    length(body) == API_TOKEN_SECRET_LENGTH + API_TOKEN_CHECKSUM_LENGTH || return false
    all(c -> c in API_TOKEN_BASE62, body) || return false
    Juango.constant_time_compare(body[(API_TOKEN_SECRET_LENGTH + 1):end], sv3_token_checksum(body[1:API_TOKEN_SECRET_LENGTH]))
end
"`hash_api_token(token; secret_key = SECRET_KEY)`: the stored digest of a token (HMAC-SHA-256, hex)."
hash_api_token(token::AbstractString; secret_key = nothing) =
    bytes2hex(Juango.salted_hmac("wagtail.apitoken", token; secret = secret_key, algorithm = "sha256"))
"The digests a presented token may be stored as: one for `SECRET_KEY` and one for each of `SECRET_KEY_FALLBACKS`."
api_token_candidate_hashes(token::AbstractString) =
    String[hash_api_token(token; secret_key = k) for k in vcat([settings.SECRET_KEY], collect(get(settings, :SECRET_KEY_FALLBACKS, String[])))]
"`create_api_token!(; user, name) -> (token, plaintext)`: a new token for the user; the plaintext is only returned here."
function create_api_token!(; user, name)
    plaintext = generate_api_token()
    t = create(APIToken; user = user, name = string(name), key_hash = hash_api_token(plaintext),
               prefix = plaintext[1:API_TOKEN_DISPLAY_PREFIX_LENGTH])
    t, plaintext
end
"`revoke_api_token!(token)`: the token no longer authenticates."
revoke_api_token!(t::APIToken) = (t.revoked_at = timezone_now(); save!(t; update_fields = [:revoked_at]); t)

"""
The request's token and user from `Authorization: Bearer <token>` (Wagtail's `BearerTokenAuth`): `req.user` becomes the
token's (active) user, else anonymous, whatever the session said. Nothing without a valid token.
"""
function api_bearer_authenticate!(req)
    h = Juango.header(req, "authorization")
    m = h === nothing ? nothing : match(r"^\s*Bearer\s+(\S.*?)\s*$"i, h)
    m === nothing && (req.user = Juango.AnonymousUser(); return nothing)
    tok = first(select_related(filter(objects(APIToken); key_hash__in = api_token_candidate_hashes(String(m[1])), revoked_at__isnull = true), :user))
    user = tok === nothing ? nothing : tok.user
    if user === nothing || user.is_active !== true
        req.user = Juango.AnonymousUser()
        return nothing
    end
    req.user = user
    interval = get(settings, :WAGTAILAPI_TOKEN_LAST_USED_INTERVAL, 60)
    if interval !== nothing
        now_ = timezone_now()
        if tok.last_used_at === nothing || Dates.value(now_ - tok.last_used_at) / 1000 >= interval
            update!(filter(objects(APIToken); id = tok.id); last_used_at = now_)
        end
    end
    tok
end

# --- errors (Wagtail's wagtail/api/v3/errors.py) --------------------------------------------------------------------------

"A request the API refuses as invalid (Wagtail's validation errors): a 422 with the errors (`type`, `loc`, `msg`)."
struct APIValidationError <: Exception
    errors::Vector{Any}
end
"An error with its own status (Ninja's `HttpError`)."
struct APIHttpError <: Exception
    status::Int
    detail::String
end
"A workflow action the object's workflow isn't in the state for (Wagtail's `WorkflowStateError`): a 422 over the API."
struct WorkflowStateError <: Exception
    msg::String
end
Base.showerror(io::IO, e::WorkflowStateError) = print(io, e.msg)

sv3_error(type, loc, msg) = ODict{String,Any}("type" => type, "loc" => Any[loc...], "msg" => msg)
sv3_invalid(type, loc, msg) = throw(APIValidationError(Any[sv3_error(type, loc, msg)]))

const SV3_STATUS_TITLES = Dict(400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found",
                               405 => "Method Not Allowed", 422 => "Unprocessable Content", 500 => "Internal Server Error")
"An RFC 7807 problem response (Wagtail's `problem_response`)."
function api_problem_response(status::Int; detail = "", errors = nothing, title = nothing)
    d = ODict{String,Any}("type" => "about:blank", "title" => something(title, get(SV3_STATUS_TITLES, status, "Error")),
                          "status" => status, "detail" => string(detail))
    errors === nothing || (d["errors"] = errors)
    HttpResponse(Juango.JSON.json(d); status = status, content_type = "application/problem+json")
end
sv3_json(data; status = 200) = HttpResponse(Juango.JSON.json(data); status = status, content_type = "application/json")

# --- the snippet models, their types and values -----------------------------------------------------------------------------

"The snippet models the API serves (Wagtail's `enabled_models`): those with `api_fields`."
api_snippet_models() = Any[T for T in snippet_models() if !isempty(get_fields_for_model(T))]
sv3_label(@nospecialize(T)) = Juango.model_label(T)
sv3_literal_msg(labels) = "Input should be " * (isempty(labels) ? "''" : length(labels) == 1 ? "'$(labels[1])'" :
                                                join(("'$l'" for l in labels[1:(end - 1)]), ", ") * " or '$(labels[end])'")
"The model a path's `type` names, among those that `allowed` (its mixins) lets through, or a 422."
function sv3_model_from_type(type, allowed = T -> true)
    models = Any[T for T in api_snippet_models() if allowed(T)]
    for T in models
        sv3_label(T) == type && return T
    end
    sv3_invalid("literal_error", ("path", "type"), sv3_literal_msg(String[sv3_label(T) for T in models]))
end
sv3_policy(@nospecialize(T)) = (vs = snippet_viewset(T); vs === nothing ? permission_policy_for(T) : vs.permission_policy)
"Wagtail's `require_any_permission`: the user has one of the actions on the model, or PermissionDenied."
sv3_require_any(req, @nospecialize(T), actions) =
    user_has_any_permission(sv3_policy(T), req.user, actions) || throw(Juango.PermissionDenied())
"The object of a model by its quoted key, or a 404 (Django's get_object_or_404)."
function sv3_object(@nospecialize(T), pk; qs = objects(T))
    key = try
        Juango.parse_pk(T, Juango.Admin.admin_unquote(string(pk)))
    catch
        nothing
    end
    o = key === nothing ? nothing : first(filter(qs; pk = key))
    o === nothing && throw(Http404("No $(nameof(T)) matches the given query."))
    o
end
sv3_pk_name(@nospecialize(T)) = Juango.natural_pk(T) ? string(Juango.pk_fields(T)[1].name) : "id"
sv3_pk_field(@nospecialize(T)) = Juango.natural_pk(T) ? Juango.pk_fields(T)[1] : nothing
sv3_pk_value(v) = v isa Juango.UUID ? string(v) : v

"The output format of rich text for the request (`?rich_text_format=`), or a 422."
function sv3_rich_text_format(req)
    raw = get(req.GET, "rich_text_format", nothing)
    raw === nothing || raw in RICH_TEXT_FORMAT_NAMES ||
        sv3_invalid("literal_error", ("query", "rich_text_format"), "Input should be 'db_html', 'html', 'db_markdown' or 'markdown'")
    resolve_rich_text_format(raw)
end

"A value as JSON."
sv3_value(v) = v isa RichText ? v.source : v isa Juango.UUID ? string(v) : api_json_value(v)

"Whether a model field is a RichTextField, and its features (nothing: the default ones)."
sv3_is_rich_text(f) = f.widget isa RichTextArea || haskey(RICHTEXT_FEATURES, f)
sv3_rich_text_features(f) = f.widget isa RichTextArea ? f.widget.features : get(RICHTEXT_FEATURES, f, nothing)

"A foreign key's object (Wagtail's ForeignKey schema): its key, its own scalar api fields, `meta.type`."
function sv3_related(@nospecialize(o))
    o === nothing && return nothing
    T = typeof(o)
    d = ODict{String,Any}(sv3_pk_name(T) => sv3_pk_value(o.pk))
    for f in get_fields_for_model(T)
        mf = api_model_field(T, f.name)
        mf !== nothing && mf[1] === :field && mf[2].kind === :fk && continue
        mf !== nothing && mf[1] in (:child, :reverse, :m2m, :tags) && continue
        d[f.name] = sv3_value(api_get_value(o, f.name))
    end
    d["meta"] = ODict{String,Any}("type" => sv3_label(T))
    d
end
api_get_value(@nospecialize(o), name) = api_attribute(o, string(name))

"""
An object as the API shows it (Wagtail's snippet read schema): its key, its `api_fields`, `meta` (`type`, `detail_url`, and
`warnings`: what rich text input lost).
"""
function api_snippet_representation(req, @nospecialize(o); fmt = sv3_rich_text_format(req), warnings = Any[])
    T = typeof(o)
    d = ODict{String,Any}(sv3_pk_name(T) => sv3_pk_value(o.pk))
    for f in get_fields_for_model(T)
        mf = api_model_field(T, f.name)
        if mf === nothing
            d[f.name] = sv3_value(api_get_value(o, f.name))
        elseif mf[1] === :pk
            d[f.name] = sv3_pk_value(o.pk)
        elseif mf[1] === :field && mf[2].kind === :fk
            d[f.name] = sv3_related(getproperty(o, mf[2].name))
        elseif mf[1] === :field && sv3_is_rich_text(mf[2])
            v = getproperty(o, mf[2].name)
            d[f.name] = v === nothing ? nothing : serialize_rich_text(sv3_value(v), fmt; features = sv3_rich_text_features(mf[2]))
        elseif mf[1] === :field && mf[2].kind === :streamfield
            d[f.name] = Juango.JSON.parse(Juango.JSON.json(raw_data(getproperty(o, mf[2].name))))
        elseif mf[1] === :tags
            d[f.name] = String[t.name for t in getproperty(o, mf[2].name)]
        elseif mf[1] in (:child, :reverse, :m2m)
            d[f.name] = Any[sv3_related(x) for x in getproperty(o, Symbol(f.name))]
        else
            d[f.name] = sv3_value(getproperty(o, mf[2].name))
        end
    end
    meta = ODict{String,Any}("type" => sv3_label(T), "detail_url" => sv3_detail_url(req, o))
    isempty(warnings) || (meta["warnings"] = Any[sv3_removal(w) for w in warnings])
    d["meta"] = meta
    d
end
sv3_removal(r::RichTextRemoval) =
    ODict{String,Any}("tag" => r.tag, "action" => r.action, "reason" => r.reason, "attribute" => r.attribute, "detail" => r.detail)
sv3_removal(r) = r
function sv3_detail_url(req, @nospecialize(o))
    path = try
        reverse_url("cmsapi_v3:detail_snippet"; type = sv3_label(typeof(o)), pk = Juango.Admin.admin_pk(o))
    catch e
        e isa NoReverseMatch || rethrow()
        return nothing
    end
    get_base_url(req) === nothing ? Juango.build_absolute_uri(req, path) : get_full_url(req, path)
end

# --- query parameters ---------------------------------------------------------------------------------------------------------

"`?limit=` and `?offset=` (Wagtail's `WagtailLimitOffsetPagination`): limit 20 by default, at most `WAGTAILAPI_LIMIT_MAX`."
function sv3_pagination(req)
    function intparam(name, default, minimum)
        raw = get(req.GET, name, nothing)
        raw === nothing && return default
        v = tryparse(Int, raw)
        v === nothing && sv3_invalid("int_parsing", ("query", name), "Input should be a valid integer, unable to parse string as an integer")
        v < minimum && sv3_invalid("greater_than_equal", ("query", name), "Input should be greater than or equal to $minimum")
        v
    end
    limit = intparam("limit", 20, 1)
    offset = intparam("offset", 0, 0)
    max_ = get(settings, :WAGTAILAPI_LIMIT_MAX, 20)
    max_ !== nothing && limit > max_ && throw(APIHttpError(400, "limit cannot be higher than $max_"))
    limit, offset
end
"A page of a queryset (or vector) as `{\"count\", \"items\"}`."
function sv3_paginate(req, items, represent)
    limit, offset = sv3_pagination(req)
    n = items isa AbstractVector ? length(items) : count(items)
    page = if items isa AbstractVector
        items[min(offset + 1, n + 1):min(offset + limit, n)]
    else
        offset >= n ? Any[] : collect(items[(offset + 1):min(offset + limit, n)])
    end
    ODict{String,Any}("count" => n, "items" => Any[represent(x) for x in page])
end

const SV3_RESERVED_PARAMS = Set(["limit", "offset", "order", "search", "search_operator", "rich_text_format", "locale", "translation_of", "version"])

"Field filters (Wagtail's `APIFieldFilterSchema`): `?<field>=<value>` for the key and the api fields that are model fields."
function sv3_field_filters(req, @nospecialize(T), @nospecialize(qs))
    names = Set(String[sv3_pk_name(T); "id"; [f.name for f in get_fields_for_model(T; db_fields_only = true)]])
    for k in keys(req.GET)
        (k in SV3_RESERVED_PARAMS || !(k in names)) && continue
        v = get(req.GET, k, "")
        ispk = k == "id" || k == sv3_pk_name(T)
        f = ispk ? sv3_pk_field(T) : Juango.findfield(modelmeta(T), Symbol(k))
        (!ispk && (f === nothing || f.kind in (:m2m,))) && continue
        occursin('\0', v) && sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (null characters are not allowed)")
        if (f !== nothing && f.kind in (:auto, :bigauto, :int, :bigint, :smallint, :posint, :fk)) || (ispk && Juango.pk_kind(T) in (:auto, :bigauto, :int, :bigint))
            tryparse(Int, v) === nothing &&
                sv3_invalid("value_error", (k,), "Field filter error, '$v' is not a valid value for $k. (Field '$k' expected a number but got '$v'.)")
        end
        lookup = ispk ? :pk : f.kind === :fk ? Symbol(string(f.name) * "_id") : f.name
        qs = filter(qs; Dict{Symbol,Any}(lookup => (!ispk && f.kind === :bool) ? parse_boolean(v) : v)...)
    end
    qs
end
"`?order=` (Wagtail's `OrderingSchema`): fields (`-` for descending), or `random` (alone, without an offset)."
function sv3_ordering(req, @nospecialize(T), @nospecialize(qs))
    raw = collect(String, Juango.getlist(req.GET, "order"))
    isempty(raw) && return qs
    fields = String[strip(s) for r in raw for s in split(r, ',') if !isempty(strip(s))]
    if "random" in fields
        length(fields) == 1 || sv3_invalid("value_error", (), "Value error, random ordering cannot be combined with other fields.")
        haskey(req.GET, "offset") && sv3_invalid("value_error", (), "Value error, random ordering with offset is not supported.")
        return order_by(qs, "?")
    end
    known = Set(String[sv3_pk_name(T); "id"; [f.name for f in get_fields_for_model(T; db_fields_only = true)]])
    bad = String[lstrip(f, '-') for f in fields if !(lstrip(f, '-') in known)]
    isempty(bad) || sv3_invalid("value_error", (), "Value error, invalid fields for model $(nameof(T)): [" * join(("'$b'" for b in bad), ", ") * "].")
    order_by(qs, fields...)
end
"`?search=` (Wagtail's `SearchSchema`): the search backend's results, for an indexed model."
function sv3_search(req, @nospecialize(T), @nospecialize(qs))
    haskey(req.GET, "search") || return qs
    get(settings, :WAGTAILAPI_SEARCH_ENABLED, true) === true || throw(APIHttpError(400, "search is disabled"))
    isempty(search_fields(T)) && throw(APIHttpError(400, "the model $(nameof(T)) is not indexed"))
    query = get(req.GET, "search", "")
    try
        search(get_search_backend(), query, qs; operator = get(req.GET, "search_operator", nothing),
               order_by_relevance = !haskey(req.GET, "order"))
    catch e
        e isa FilterFieldError && throw(APIHttpError(400, "cannot filter by '$(e.field_name)' while searching (field is not indexed)"))
        e isa OrderByFieldError && throw(APIHttpError(400, "cannot order by '$(e.field_name)' while searching (field is not indexed)"))
        rethrow()
    end
end

# --- writes (Wagtail's wagtail/api/v3/form_data.py and its create/edit actions) ----------------------------------------------

"The request's JSON body: an object, or a 422."
function sv3_body(req)
    b = isempty(req.body) ? nothing : try
        Juango.JSON.parse(String(copy(req.body)))
    catch
        sv3_invalid("json_invalid", ("body",), "Invalid JSON")
    end
    b isa AbstractDict || sv3_invalid("dict_type", ("body", "data"), "Input should be a valid dictionary")
    Dict{String,Any}(string(k) => v for (k, v) in b)
end
"The body's `meta` (Wagtail's create/update meta schemas): its type must be the path's; `action` \"publish\" for a draft-state model."
function sv3_meta(body, @nospecialize(T))
    meta = get(body, "meta", nothing)
    meta === nothing && return nothing
    meta isa AbstractDict || sv3_invalid("dict_type", ("body", "meta"), "Input should be a valid dictionary")
    t = get(meta, "type", nothing)
    t === nothing || t == sv3_label(T) || sv3_invalid("literal_error", ("body", "meta", "type"), "Input should be '$(sv3_label(T))'")
    a = get(meta, "action", nothing)
    is_draftstate_model(T) || return nothing
    a === nothing || a == "publish" ||
        sv3_invalid("literal_error", ("body", "data", sv3_label(T), "meta", "action"), "Input should be 'publish'")
    a
end

"The model fields the request may write (Wagtail's `get_api_form_class`): writable api fields, less those the user's panels hide."
function sv3_writable_fields(@nospecialize(T), user)
    vs = snippet_viewset(T)
    hidden = Set{Symbol}()
    if vs !== nothing
        h = viewset_edit_handler(vs)
        all_ = Set(p.field_name for p in field_panels(h))
        mine = Set(p.field_name for p in field_panels(bound_panels(h, user)))
        hidden = setdiff(all_, mine)
    end
    out = Juango.Field[]
    for f in get_writable_fields_for_model(T)
        mf = Juango.findfield(modelmeta(T), Symbol(f.name))
        (mf === nothing || !mf.editable || mf.kind in (:m2m, :streamfield) || mf.name in hidden) && continue
        push!(out, mf)
    end
    out
end
"The field panels of a model's editor (for which fields a draft may leave empty)."
sv3_field_panels(@nospecialize(T)) = (vs = snippet_viewset(T); vs === nothing ? FieldPanel[] : field_panels(viewset_edit_handler(vs)))

"""
The form data of a JSON payload for the fields (Wagtail's `build_form_data`): foreign keys by key (`feed_image` or
`feed_image_id`), rich text through `convert_rich_text_input` (its removals added to `warnings`) and back into the
editor's HTML, which the form cleans again.
"""
function sv3_form_data(payload, fields, warnings)
    data = Dict{String,Any}()
    for f in fields
        name = string(f.name)
        key = haskey(payload, name) ? name : (f.kind === :fk && haskey(payload, name * "_id")) ? name * "_id" : nothing
        key === nothing && continue
        v = payload[key]
        if sv3_is_rich_text(f)
            features = sv3_rich_text_features(f)
            html = ""
            if v !== nothing
                html, removals = try
                    convert_rich_text_input(v; features = features)
                catch e
                    e isa RichTextFormatError || rethrow()
                    sv3_invalid("value_error", ("body", "data", name), sprint(showerror, e))
                end
                append!(warnings, removals)
            end
            data[name] = from_database_format(EditorHTMLConverter(features), html)
        elseif f.kind === :fk
            v isa AbstractDict && (v = get(v, "id", nothing))
            data[name] = v === nothing ? "" : string(v)
        elseif v === nothing
            data[name] = ""
        elseif v isa Bool
            data[name] = v ? "true" : "false"
        else
            data[name] = string(v)
        end
    end
    data
end
"The required fields a create payload lacks (Wagtail's create schema: a field that may not be blank and has no default)."
function sv3_missing_fields(@nospecialize(T), payload, fields)
    errs = Any[]
    for f in fields
        name = string(f.name)
        (haskey(payload, name) || (f.kind === :fk && haskey(payload, name * "_id"))) && continue
        (f.blank || f.null || f.default !== Juango.NO_DEFAULT) && continue
        push!(errs, sv3_error("missing", ("body", "data", sv3_label(T), name), "Field required"))
    end
    isempty(errs) || throw(APIValidationError(errs))
end
"The model form of the fields, bound (deferred: a draft's save, the fields that allow it may be left empty)."
function sv3_form(@nospecialize(T), fields, data, instance; deferred::Bool)
    form = Juango.ModelForm(T; data = data, instance = instance, fields = Symbol[f.name for f in fields], formfield_callback = cms_formfield)
    if deferred
        pf = plain_form(form)
        panels = Dict(p.field_name => p for p in sv3_field_panels(T))
        for fld in pf.fields
            p = get(panels, fld.name, nothing)
            defer = p === nothing ? (f = Juango.findfield(modelmeta(T), fld.name); f !== nothing && (f.null || f.kind in (:char, :text, :email, :url, :json))) :
                    defers_required(p, T)
            defer && !fld.blank && (fld.blank = true; push!(get!(() -> Set{Symbol}(), pf.initial, :__deferred_fields__), fld.name))
        end
        pf.initial[:__deferred__] = true
    end
    form
end
"A form's errors as the API's (Wagtail's `FormValidationError`): `type` its code, `loc` the field."
function sv3_form_errors(form)
    errs = Any[]
    pf = plain_form(form)
    for (k, msgs) in pf.errors
        codes = Juango.error_codes(pf, k)
        for (i, m) in enumerate(msgs)
            c = i <= length(codes) && !isempty(codes[i]) ? codes[i] : "invalid"
            push!(errs, sv3_error(c, k === :__all__ ? () : (string(k),), m))
        end
    end
    APIValidationError(errs)
end
sv3_verbose_name(@nospecialize(T)) = string(modelmeta(T).verbose_name)

"Create or edit an object from a payload (Wagtail's CreateAction/EditAction with the API's form): the object and its warnings."
function sv3_save!(req, @nospecialize(T), body; instance = nothing)
    creating = instance === nothing
    action = sv3_meta(body, T)
    payload = Dict{String,Any}(k => v for (k, v) in body if k != "meta")
    fields = sv3_writable_fields(T, req.user)
    creating && sv3_missing_fields(T, payload, fields)
    sv3_require_any(req, T, creating ? ["add"] : ["change"])
    draft = is_draftstate_model(T)
    publish = draft && action == "publish"
    policy = sv3_policy(T)
    live_obj = nothing
    if !creating
        user_has_permission_for_instance(policy, req.user, "change", instance) ||
            throw(Juango.PermissionDenied("You do not have permission to perform the 'edit' action on this object."))
        locked_for_user(instance, req.user) &&
            throw(Juango.PermissionDenied("The $(sv3_verbose_name(T)) could not be saved as it is locked."))
        live_obj = instance
        draft && (instance = latest_revision_as_object(instance))
    end
    publish && !user_has_permission(policy, req.user, "publish") &&
        throw(Juango.PermissionDenied("You do not have permission to publish this $(sv3_verbose_name(T))."))
    creating || (fields = filter(f -> haskey(payload, string(f.name)) || (f.kind === :fk && haskey(payload, string(f.name) * "_id")), fields))
    warnings = Any[]
    data = sv3_form_data(payload, fields, warnings)
    form = sv3_form(T, fields, data, creating ? T() : instance; deferred = draft && !publish)
    page_form_valid(form) || throw(sv3_form_errors(form))
    vs = snippet_viewset(T)
    obj, _ = atomic(() -> save_viewset_object!(vs, req, form, live_obj; publish = publish, clean = publish || !draft))
    obj, warnings
end

# --- workflows (Wagtail's wagtail/actions/workflow.py and the v3 workflow schemas) -----------------------------------------

sv3_can_edit(@nospecialize(obj), user) = user_has_permission_for_instance(sv3_policy(typeof(obj)), user, "change", obj)
sv3_check_wf_lock(@nospecialize(obj), user) =
    locked_for_user(obj, user) && throw(Juango.PermissionDenied("The $(sv3_verbose_name(typeof(obj))) is locked."))

"Check a workflow transition (Wagtail's workflow actions' `check`): PermissionDenied, or a WorkflowStateError."
function sv3_workflow_check(name, @nospecialize(obj), user)
    if name in ("submit", "resume")
        sv3_can_edit(obj, user) || throw(Juango.PermissionDenied("You do not have permission to perform the '$(name)_workflow' action on this object."))
        sv3_check_wf_lock(obj, user)
        state = current_workflow_state(obj)
        if name == "submit"
            get_workflow(obj) === nothing && throw(WorkflowStateError("There is no active workflow assigned to this object."))
            state === nothing || throw(WorkflowStateError("A workflow is already active on this object."))
        else
            (state === nothing || state.status != WF_NEEDS_CHANGES) && throw(WorkflowStateError("The workflow on this object is not awaiting changes."))
        end
    elseif name in ("approve", "reject")
        ts = sv3_current_task_state(obj)
        ts === nothing && throw(WorkflowStateError("This object is not currently awaiting moderation."))
        any(a -> a[1] == name, get_actions(specific(ts.task), obj, user)) ||
            throw(Juango.PermissionDenied("You do not have permission to perform this workflow action on this object."))
        (ts.workflow_state.status != WF_IN_PROGRESS || ts.status != WF_IN_PROGRESS) &&
            throw(WorkflowStateError("This object is not currently awaiting moderation."))
    elseif name == "cancel"
        state = current_workflow_state(obj)
        ok = state === nothing ? sv3_can_edit(obj, user) : user_can_cancel(state, user)
        ok || throw(Juango.PermissionDenied("You do not have permission to cancel this workflow."))
        state === nothing && throw(WorkflowStateError("There is no active workflow on this object to cancel."))
    end
    nothing
end
function sv3_current_task_state(@nospecialize(obj))
    ws = current_workflow_state(obj)
    (ws === nothing || ws.current_task_state_id === nothing) && return nothing
    ws.current_task_state
end
"The transitions the user may make now (Wagtail's `get_available_workflow_transitions`)."
function sv3_allowed_transitions(@nospecialize(obj), user)
    out = String[]
    for name in ("submit", "approve", "reject", "resume", "cancel")
        name in ("approve", "reject") && sv3_current_task_state(obj) === nothing && continue
        ok = try
            sv3_workflow_check(name, obj, user); true
        catch e
            (e isa Juango.PermissionDenied || e isa WorkflowStateError) || rethrow()
            false
        end
        ok && push!(out, name)
    end
    out
end
"Wagtail's `check_can_view_workflow`: an editor of the object, a reviewer of its task, or one who may cancel its workflow."
function sv3_check_can_view_workflow(@nospecialize(obj), user)
    sv3_can_edit(obj, user) && return
    ts = sv3_current_task_state(obj)
    ts !== nothing && ts.status == WF_IN_PROGRESS && !isempty(get_actions(specific(ts.task), obj, user)) && return
    state = current_workflow_state(obj)
    state !== nothing && user_can_cancel(state, user) && return
    throw(Juango.PermissionDenied())
end

sv3_user_summary(u) = u === nothing ? nothing : ODict{String,Any}("id" => sv3_pk_value(u.pk), "name" => user_display_name(u))
sv3_task_summary(t) = ODict{String,Any}("id" => t.id, "name" => t.name, "type" => sv3_label(typeof(specific(t))))
function sv3_task_state(ts)
    ts === nothing && return nothing
    ODict{String,Any}("id" => ts.id, "task" => sv3_task_summary(ts.task), "status" => ts.status, "revision_id" => ts.revision_id,
                      "started_at" => sv3_value(ts.started_at), "finished_at" => ts.finished_at === nothing ? nothing : sv3_value(ts.finished_at),
                      "finished_by" => ts.finished_by_id === nothing ? nothing : sv3_user_summary(ts.finished_by), "comment" => ts.comment,
                      "meta" => ODict{String,Any}("type" => sv3_label(TaskState)))
end
"A workflow state (Wagtail's `WorkflowStateSchema`; `detail` adds each task with its state, `WorkflowStateDetailSchema`)."
function sv3_workflow_state(ws; detail::Bool = false)
    ws === nothing && return nothing
    tss = collect(order_by(filter(objects(TaskState); workflow_state = ws.id), "started_at", "id"))
    d = ODict{String,Any}("id" => ws.id, "workflow" => ODict{String,Any}("id" => ws.workflow.id, "name" => ws.workflow.name),
                          "status" => ws.status, "created_at" => sv3_value(ws.created_at),
                          "requested_by" => ws.requested_by_id === nothing ? nothing : sv3_user_summary(ws.requested_by),
                          "current_task_state" => ws.current_task_state_id === nothing ? nothing : sv3_task_state(ws.current_task_state),
                          "task_states" => Any[sv3_task_state(t) for t in tss], "meta" => ODict{String,Any}("type" => sv3_label(WorkflowState)))
    if detail
        d["tasks"] = Any[ODict{String,Any}("task" => sv3_task_summary(t), "task_state" => sv3_task_state(get(instance_cache(t), :_wf_task_state, nothing)))
                         for t in all_tasks_with_state(ws)]
    end
    d
end
"An object's workflow status (Wagtail's `WorkflowStatusSchema`): its workflow, latest workflow state and allowed actions."
function sv3_workflow_status(req, @nospecialize(obj))
    w = get_workflow(obj)
    ws = workflows_enabled() ? first(order_by(workflow_states(obj), "-created_at", "-id")) : nothing
    ODict{String,Any}("workflow" => w === nothing ? nothing : ODict{String,Any}("id" => w.id, "name" => w.name),
                      "workflow_state" => sv3_workflow_state(ws; detail = true), "allowed_actions" => sv3_allowed_transitions(obj, req.user))
end

# --- revisions -----------------------------------------------------------------------------------------------------------------

sv3_content_type(ct) = (M = model_class(ct);
    ODict{String,Any}("id" => ct.id, "name" => M === nothing ? ct.app_label * "." * ct.model : sv3_label(M),
                      "label" => M === nothing ? ct.model : string(modelmeta(M).verbose_name), "meta" => ODict{String,Any}("type" => sv3_label(ContentType))))
function sv3_revision(r; detail::Bool = false, req = nothing)
    d = ODict{String,Any}("id" => r.id, "object_id" => r.object_id, "created_at" => sv3_value(r.created_at),
                          "user_id" => r.user_id === nothing ? nothing : sv3_pk_value(r.user_id), "object_str" => r.object_str,
                          "approved_go_live_at" => r.approved_go_live_at === nothing ? nothing : sv3_value(r.approved_go_live_at),
                          "meta" => ODict{String,Any}("type" => sv3_label(Revision)))
    if detail
        d["content_type"] = sv3_content_type(r.content_type)
        d["base_content_type"] = sv3_content_type(r.base_content_type)
        d["content_object"] = api_snippet_representation(req, revision_object(r))
    end
    d
end
"Wagtail's `RevisionFilterSchema`: ?created_at_from/to, ?user_id, ?approved_go_live_at_from/to, ?object_str (contains)."
function sv3_revision_filters(req, @nospecialize(qs))
    function when(name)
        raw = get(req.GET, name, nothing)
        raw === nothing && return nothing
        v = tryparse(Dates.DateTime, replace(raw, r"(Z|[+-]\d\d:\d\d)$" => ""))
        v === nothing && (d = tryparse(Dates.Date, raw); d === nothing || (v = Dates.DateTime(d)))
        v === nothing && sv3_invalid("datetime_from_date_parsing", ("query", name), "Input should be a valid datetime or date")
        v
    end
    (v = when("created_at_from")) === nothing || (qs = filter(qs; created_at__gte = v))
    (v = when("created_at_to")) === nothing || (qs = filter(qs; created_at__lte = v))
    (v = when("approved_go_live_at_from")) === nothing || (qs = filter(qs; approved_go_live_at__gte = v))
    (v = when("approved_go_live_at_to")) === nothing || (qs = filter(qs; approved_go_live_at__lte = v))
    haskey(req.GET, "user_id") && (qs = filter(qs; user_id = get(req.GET, "user_id", "")))
    haskey(req.GET, "object_str") && (qs = filter(qs; object_str__icontains = get(req.GET, "object_str", "")))
    qs
end
sv3_check_can_view_revisions(req, @nospecialize(obj)) =
    sv3_can_edit(obj, req.user) || throw(Juango.PermissionDenied())

# --- the views --------------------------------------------------------------------------------------------------------------------

"""
Run an endpoint (Wagtail's v3 API with its exception handlers): the bearer token first (401 without one), then the view;
errors become problem responses.
"""
function api_v3_dispatch(f, req; kw...)
    try
        api_bearer_authenticate!(req) === nothing && return api_problem_response(401; detail = "Unauthorized")
        return f(req; kw...)
    catch e
        e isa APIValidationError && return api_problem_response(422; detail = "Validation failed", errors = e.errors)
        e isa WorkflowStateError && return api_problem_response(422; detail = "Validation failed",
                                                                errors = Any[sv3_error("workflow_state_error", (), e.msg)])
        e isa Juango.PermissionDenied && return Juango.is_authenticated(req.user) ?
            api_problem_response(403; detail = isempty(e.msg) ? "Permission denied" : e.msg) : api_problem_response(401; detail = "Authentication required")
        e isa Http404 && return api_problem_response(404; detail = isempty(e.msg) ? "Not found" : e.msg)
        e isa APIHttpError && return api_problem_response(e.status; detail = e.detail)
        e isa RichTextFormatError && return api_problem_response(400; detail = e.msg)
        e isa ValidationError && return api_problem_response(422; detail = "Validation failed",
                                                             errors = Any[ODict{String,Any}("msg" => m) for m in error_messages(e)])
        rethrow()
    end
end
sv3_method_not_allowed(allowed) = (r = api_problem_response(405; detail = "Method not allowed"); Juango.setheader!(r, "Allow", join(allowed, ", ")); r)

function sv3_listing_or_create(req; type)
    if req.method == "POST"
        T = sv3_model_from_type(type)
        fmt = sv3_rich_text_format(req)
        obj, warnings = sv3_save!(req, T, sv3_body(req))
        return sv3_json(api_snippet_representation(req, obj; fmt = fmt, warnings = warnings); status = 201)
    end
    req.method == "GET" || return sv3_method_not_allowed(["GET", "POST"])
    T = sv3_model_from_type(type)
    fmt = sv3_rich_text_format(req)
    sv3_require_any(req, T, ["add", "change", "delete", "view"])
    qs = order_by(objects(T), sv3_pk_name(T))
    qs = sv3_field_filters(req, T, qs)
    qs = sv3_ordering(req, T, qs)
    qs = sv3_search(req, T, qs)
    sv3_json(sv3_paginate(req, qs isa Juango.QuerySet ? qs : collect(qs), o -> api_snippet_representation(req, o; fmt = fmt)))
end

function sv3_detail(req; type, pk)
    T = sv3_model_from_type(type)
    if req.method == "GET"
        fmt = sv3_rich_text_format(req)
        version = get(req.GET, "version", "live")
        version in ("live", "draft") || sv3_invalid("literal_error", ("query", "version"), "Input should be 'live' or 'draft'")
        sv3_require_any(req, T, ["add", "change", "delete", "view"])
        obj = sv3_object(T, pk)
        if version == "draft" && is_draftstate_model(T)
            sv3_check_can_view_revisions(req, obj)
            obj = latest_revision_as_object(obj)
        end
        return sv3_json(api_snippet_representation(req, obj; fmt = fmt))
    elseif req.method == "PATCH"
        fmt = sv3_rich_text_format(req)
        body = sv3_body(req)
        sv3_require_any(req, T, ["change"])
        obj = sv3_object(T, pk)
        obj, warnings = sv3_save!(req, T, body; instance = obj)
        return sv3_json(api_snippet_representation(req, obj; fmt = fmt, warnings = warnings))
    elseif req.method == "DELETE"
        return sv3_delete(req, T, pk)
    end
    sv3_method_not_allowed(["GET", "PATCH", "DELETE"])
end
function sv3_delete(req, @nospecialize(T), pk)
    sv3_require_any(req, T, ["delete"])
    obj = sv3_object(T, pk)
    user_has_permission_for_instance(sv3_policy(T), req.user, "delete", obj) ||
        throw(Juango.PermissionDenied("You do not have permission to perform the 'delete' action on this object."))
    atomic() do
        log_action(obj, "wagtail.delete"; user = req.user, deleted = true)
        Juango.delete!(obj)
    end
    HttpResponse(""; status = 204)
end
function sv3_delete_action(req; type, pk)
    req.method in ("DELETE", "POST") || return sv3_method_not_allowed(["DELETE"])
    sv3_delete(req, sv3_model_from_type(type), pk)
end

function sv3_revisions(req; type, pk)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    T = sv3_model_from_type(type, is_revision_model)
    sv3_require_any(req, T, ["add", "change", "delete"])
    obj = sv3_object(T, pk)
    sv3_check_can_view_revisions(req, obj)
    qs = sv3_revision_filters(req, order_by(object_revisions(obj), "-created_at", "-id"))
    sv3_json(sv3_paginate(req, qs, r -> sv3_revision(r)))
end
function sv3_revision_detail(req; type, pk, revision_id)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    T = sv3_model_from_type(type, is_revision_model)
    sv3_require_any(req, T, ["add", "change", "delete"])
    obj = sv3_object(T, pk)
    sv3_check_can_view_revisions(req, obj)
    id = tryparse(Int, string(revision_id))
    (id === nothing || id < 1) && sv3_invalid("greater_than", ("path", "revision_id"), "Input should be greater than 0")
    r = first(filter(object_revisions(obj); id = id))
    r === nothing && throw(Http404("No Revision matches the given query."))
    sv3_json(sv3_revision(r; detail = true, req = req))
end

function sv3_publish(req; type, pk)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    T = sv3_model_from_type(type, is_draftstate_model)
    obj = sv3_object(T, pk)
    policy = sv3_policy(T)
    rev = latest_revision_of(obj)
    if rev === nothing
        user_has_permission_for_instance(policy, req.user, "publish", obj) ||
            throw(Juango.PermissionDenied("You do not have permission to publish this object."))
        rev = save_revision!(obj; user = req.user)
    end
    user_has_permission(policy, req.user, "publish") || throw(Juango.PermissionDenied("You do not have permission to publish this object."))
    publish_object_revision!(rev; user = req.user)
    sv3_json(api_snippet_representation(req, get(objects(T); pk = obj.pk)))
end
function sv3_unpublish(req; type, pk)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    T = sv3_model_from_type(type, is_draftstate_model)
    obj = sv3_object(T, pk)
    user_has_permission_for_instance(sv3_policy(T), req.user, "publish", obj) ||
        throw(Juango.PermissionDenied("You do not have permission to perform the 'unpublish' action on this object."))
    unpublish!(obj; user = req.user)
    sv3_json(api_snippet_representation(req, obj))
end
function sv3_revert(req; type, pk)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    T = sv3_model_from_type(type, is_revision_model)
    body = sv3_body(req)
    rid = get(body, "revision_id", nothing)
    rid === nothing && sv3_invalid("missing", ("body", "data", "revision_id"), "Field required")
    (rid isa Integer && !(rid isa Bool)) || sv3_invalid("int_type", ("body", "data", "revision_id"), "Input should be a valid integer")
    rid > 0 || sv3_invalid("greater_than", ("body", "data", "revision_id"), "Input should be greater than 0")
    obj = sv3_object(T, pk)
    r = first(filter(object_revisions(obj); id = rid))
    r === nothing && throw(Http404("No Revision matches the given query."))
    sv3_can_edit(obj, req.user) || throw(Juango.PermissionDenied("You do not have permission to perform the 'revert' action on this object."))
    locked_for_user(obj, req.user) && throw(Juango.PermissionDenied("The $(sv3_verbose_name(T)) could not be saved as it is locked."))
    new_rev = save_revision!(revision_object(r); user = req.user, previous_revision = r, log_action = true)
    sv3_json(api_snippet_representation(req, revision_object(new_rev)))
end

sv3_workflow_object(type, pk) = sv3_object(sv3_model_from_type(type, is_workflow_model), pk)
function sv3_workflow_status_view(req; type, pk)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    obj = sv3_workflow_object(type, pk)
    sv3_check_can_view_workflow(obj, req.user)
    sv3_json(sv3_workflow_status(req, obj))
end
function sv3_workflow_history(req; type, pk)
    req.method == "GET" || return sv3_method_not_allowed(["GET"])
    obj = sv3_workflow_object(type, pk)
    sv3_check_can_view_workflow(obj, req.user)
    sv3_json(sv3_paginate(req, order_by(workflow_states(obj), "-created_at", "-id"), ws -> sv3_workflow_state(ws)))
end
"The body of an approve or reject (Wagtail's `WorkflowTaskActionSchema`): a comment, and the task state it's meant for."
function sv3_task_action_body(req)
    body = isempty(req.body) ? Dict{String,Any}() : sv3_body(req)
    c = get(body, "comment", nothing)
    c === nothing || c isa AbstractString || sv3_invalid("string_type", ("body", "data", "comment"), "Input should be a valid string")
    tsid = get(body, "task_state_id", nothing)
    tsid === nothing || (tsid isa Integer && tsid > 0) || sv3_invalid("greater_than", ("body", "data", "task_state_id"), "Input should be greater than 0")
    something(c, ""), tsid
end
function sv3_workflow_transition(req; type, pk, transition)
    req.method == "POST" || return sv3_method_not_allowed(["POST"])
    T = sv3_model_from_type(type, is_workflow_model)
    transition in ("submit", "resume") && sv3_require_any(req, T, ["change"])
    obj = sv3_object(T, pk)
    workflows_enabled() || transition != "submit" || throw(WorkflowStateError("There is no active workflow assigned to this object."))
    if transition == "submit"
        sv3_workflow_check("submit", obj, req.user)
        atomic() do
            latest_revision_of(obj) === nothing && save_revision!(obj; user = req.user)
            start_workflow!(get_workflow(obj), obj, req.user)
        end
    elseif transition in ("approve", "reject")
        comment, tsid = sv3_task_action_body(req)
        sv3_check_can_view_workflow(obj, req.user)
        ts = sv3_current_task_state(obj)
        (ts === nothing || ts.workflow_state.status != WF_IN_PROGRESS) && throw(WorkflowStateError("This object is not currently awaiting moderation."))
        tsid === nothing || tsid == ts.id ||
            throw(WorkflowStateError("The provided task_state_id does not match the object's current task state."))
        sv3_workflow_check(transition, obj, req.user)
        task = specific(ts.task)
        if transition == "approve" && task_is_last(ts) && is_draftstate_model(T) && !user_has_permission(sv3_policy(T), req.user, "publish")
            throw(Juango.PermissionDenied("You do not have permission to publish this object."))
        end
        atomic(() -> on_action!(task, specific(ts), req.user, transition; comment = comment))
    elseif transition == "resume"
        sv3_workflow_check("resume", obj, req.user)
        atomic(() -> resume_workflow!(current_workflow_state(obj); user = req.user))
    elseif transition == "cancel"
        sv3_check_can_view_workflow(obj, req.user)
        sv3_workflow_check("cancel", obj, req.user)
        atomic(() -> cancel_workflow!(current_workflow_state(obj); user = req.user))
    end
    sv3_json(sv3_workflow_status(req, sv3_object(T, pk)))
end
"Whether a task state's task is its workflow's last (approving it finishes the workflow, publishing the object)."
function task_is_last(ts)
    ids = wf_ordered_task_ids(ts.workflow_state.workflow_id; active_only = true)
    !isempty(ids) && ids[end] == ts.task_id && get(settings, :WAGTAIL_FINISH_WORKFLOW_ACTION, "wagtail.workflows.publish_workflow_state") ==
        "wagtail.workflows.publish_workflow_state"
end

sv3_view(f; kw...) = Juango.csrf_exempt((req; k...) -> api_v3_dispatch(f, req; kw..., k...))

"""
    cms_api_v3_urls() -> Include

The v3 snippets API's URLs (namespace \"cmsapi_v3\"): mount them with `path(\"api/v3/\", cms_api_v3_urls())`.
"""
function cms_api_v3_urls()
    list = sv3_view(sv3_listing_or_create)
    detail = sv3_view(sv3_detail)
    p = Juango.path
    wf(t) = sv3_view(sv3_workflow_transition; transition = t)
    pats = Any[
        p("snippets/<str:type>/", list; name = "list_snippets"),
        p("snippets/<str:type>/", list; name = "create_snippet"),
        p("snippets/<str:type>/<str:pk>/", detail; name = "detail_snippet"),
        p("snippets/<str:type>/<str:pk>/", detail; name = "update_snippet"),
        p("snippets/<str:type>/<str:pk>/", detail; name = "delete_snippet"),
        p("snippets/<str:type>/<str:pk>/revisions/", sv3_view(sv3_revisions); name = "list_snippet_revisions"),
        p("snippets/<str:type>/<str:pk>/revisions/<str:revision_id>/", sv3_view(sv3_revision_detail); name = "detail_snippet_revision"),
        p("snippets/<str:type>/<str:pk>/actions/delete/", sv3_view(sv3_delete_action); name = "snippets_actions_delete"),
        p("snippets/<str:type>/<str:pk>/actions/publish/", sv3_view(sv3_publish); name = "snippets_actions_publish"),
        p("snippets/<str:type>/<str:pk>/actions/unpublish/", sv3_view(sv3_unpublish); name = "snippets_actions_unpublish"),
        p("snippets/<str:type>/<str:pk>/actions/revert/", sv3_view(sv3_revert); name = "snippets_actions_revert"),
        p("snippets/<str:type>/<str:pk>/workflow/", sv3_view(sv3_workflow_status_view); name = "snippets_workflow_status"),
        p("snippets/<str:type>/<str:pk>/workflow/history/", sv3_view(sv3_workflow_history); name = "snippets_workflow_history"),
    ]
    for t in ("submit", "approve", "reject", "resume", "cancel")
        push!(pats, p("snippets/<str:type>/<str:pk>/actions/workflow/$t/", wf(t); name = "snippets_actions_workflow_$t"))
    end
    Juango.include_urls(pats; namespace = "cmsapi_v3")
end
