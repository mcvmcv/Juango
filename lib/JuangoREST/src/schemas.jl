# OpenAPI schemas: DRF's AutoSchema and SchemaGenerator (#542) ------------------------------------------------------
#
#     openapi_schema(api)                                   # one API's document (served at its openapi.json)
#     get_schema(SchemaGenerator(title = "Lab API"))        # every API and generic view in ROOT_URLCONF
#     manage.jl generateschema --format openapi-json --file openapi.json
#
# A viewset's (or generic view's) operations are described by its `schema` (an `AutoSchema`, or a `ViewInspector` of
# your own), else the DEFAULT_SCHEMA_CLASS setting's: each route with its path, pagination and filter parameters, its
# request body (the serializer as a component, in each of the parsers' media types), its answers (the serializer, a
# list of it, paged by the pagination) and the errors it may give, its authentication schemes and tags. Typed routes
# are described by their argument types. The document is OpenAPI 3.1: a field that may be null has "null" among its
# types (DRF writes OpenAPI 3.0's `nullable`).

"""
    ViewInspector

What describes a view's operations in the OpenAPI document (DRF's ViewInspector). `AutoSchema` is DRF's; one of your
own subtypes `ViewInspector` and defines the methods it changes (each takes the inspector, the `SchemaView` and the
path and method, as DRF's take `self.view`), falling back to `AutoSchema`'s for the rest:

    struct MySchema <: JuangoREST.ViewInspector end
    JuangoREST.get_tags(::MySchema, view, path, method) = endswith(path, "/new/") ? ["new"] : ["old"]
    JuangoREST.get_field_name(::MySchema, name) = "custom_" * string(name)

Methods, as DRF's: `get_operation`, `get_components`, `get_operation_id`, `get_operation_id_base(s, view, path, method,
action)`, `get_description`, `get_path_parameters`, `get_pagination_parameters`, `get_filter_parameters`,
`get_request_body`, `get_responses`, `get_tags`, `get_request_serializer`, `get_response_serializer`,
`get_component_name(s, view, serializer)`, `get_reference(s, view, serializer)`, `map_serializer(s, serializer)`,
`map_field(s, field)`, `map_choicefield(s, field)`, `map_field_validators(s, field, schema)`, `get_field_name(s, name)`.
A field of the inspector named `tags`, `operation_id_base` or `component_name` is read as `AutoSchema`'s.
"""
abstract type ViewInspector end

"""
    AutoSchema(; tags = nothing, operation_id_base = nothing, component_name = nothing)

DRF's AutoSchema: a viewset's or generic view's `schema = AutoSchema(...)`. `tags` replace the path's first part as the
operations' tags, `operation_id_base` the model's (or serializer's, or view's) name in their ids (`listSamples`,
`createSample`, `retrieveSample`, `partialUpdateSample`, `destroySample`, `archiveSample` for an action), and
`component_name` the serializer's component name. See `ViewInspector` for the methods to change.
"""
struct AutoSchema <: ViewInspector
    tags::Union{Nothing,Vector{String}}
    operation_id_base::Union{Nothing,String}
    component_name::Union{Nothing,String}
end
function AutoSchema(; tags = nothing, operation_id_base = nothing, component_name = nothing)
    tags === nothing || (tags isa Union{AbstractVector,Tuple} && all(t -> t isa AbstractString, tags)) ||
        throw(ArgumentError("tags must be a list or tuple of string."))
    AutoSchema(tags === nothing || isempty(tags) ? nothing : String[string(t) for t in tags],
               operation_id_base === nothing ? nothing : string(operation_id_base), component_name === nothing ? nothing : string(component_name))
end
schema_option(s, k::Symbol) = hasfield(typeof(s), k) ? getfield(s, k) : nothing

"""
    SchemaView

The view an inspector describes (DRF's `self.view`): `api`, `route` (the `APIRoute`), `viewset` (its `ViewSet`, or
`nothing` for a typed route), `action` (`:list`, `:create`, ..., an extra action's name, or a generic view's method),
`extra` (the `action!`'s, or `nothing`), `kind` (`:list` or `:detail`) and `request` (the one asking for the document,
or `nothing`).
"""
struct SchemaView
    api::Any
    route::APIRoute
    viewset::Any
    action::Union{Nothing,Symbol}
    extra::Any
    kind::Symbol
    request::Any
end

"A viewset's inspector: its own `schema`, else the DEFAULT_SCHEMA_CLASS setting's (`nothing` when it's left out)."
function view_inspector(vs)
    s = vs === nothing ? nothing : vs.schema
    s === false && return nothing
    s === nothing ? api_setting(:DEFAULT_SCHEMA_CLASS) : as_instance(s)
end

# --- names ---

const SCHEMA_METHOD_MAPPING = Dict("get" => "retrieve", "post" => "create", "put" => "update", "patch" => "partialUpdate",
                                   "delete" => "destroy")
schema_camel(s::AbstractString) = (p = split(s, '_'); p[1] * join(uppercasefirst.(lowercase.(p[2:end]))))
"English plurals, as DRF's inflection.pluralize does for names: City -> Cities, Ulysse -> Ulysses, Box -> Boxes."
function schema_plural(name::AbstractString)
    isempty(name) && return name
    occursin(r"[^aeiouAEIOU]y$", name) && return name[1:end-1] * "ies"
    occursin(r"(s|x|z|ch|sh)$"i, name) && return name * "es"
    name * "s"
end

"(DRF's is_list_view) whether an operation answers with a list: a viewset's list, or a GET on a collection's URL."
function schema_is_list(view::SchemaView, path, method)
    view.action === :list && return true
    view.action in VIEWSET_ACTIONS && return false
    view.extra !== nothing && return false
    uppercase(method) == "GET" || return false
    view.kind === :detail && return false
    !occursin(r"\{[^}]*\}/?$", path)
end

schema_model(vs) = vs === nothing ? nothing : vs.model !== nothing ? vs.model : vs.queryset isa QuerySet ? model_of(vs.queryset) : nothing

"A serializer's own name for its component (its `component_name`), or its model's name, or `nothing`."
function serializer_component_name(ser)
    ser isa Serializer && return get(ser.hooks, :component_name, nothing)
    ser isa ModelSerializer && return something(get(ser.hooks, :component_name, nothing), string(nameof(ser.model)))
    nothing
end

get_operation_id_base(s::ViewInspector, view::SchemaView, path, method, action) = begin
    base = schema_option(s, :operation_id_base)
    vs = view.viewset
    T = schema_model(vs)
    name = if base !== nothing
        base
    elseif T !== nothing
        string(nameof(T))
    elseif (ser = schema_serializer(view, path, method); serializer_component_name(ser) !== nothing)
        serializer_component_name(ser)
    elseif vs !== nothing && vs.basename !== nothing
        join(uppercasefirst.(split(vs.basename, r"[-_ ]+")))
    else
        n = vs === nothing ? "" : vs.label
        n = endswith(n, "APIView") ? n[1:end-7] : endswith(n, "View") ? n[1:end-4] : n
        endswith(n, uppercasefirst(action)) ? n[1:end-length(action)] : n
    end
    action == "list" ? schema_plural(name) : name
end

"(DRF's get_operation_id) `listSamples`, `createSample`, `retrieveSample`, `updateSample`, `partialUpdateSample`, `destroySample`, `archiveSample`."
function get_operation_id(s::ViewInspector, view::SchemaView, path, method)
    m = lowercase(string(method))
    mname = view.action === nothing ? m : string(view.action)
    action = schema_is_list(view, path, method) ? "list" : !haskey(SCHEMA_METHOD_MAPPING, mname) ? schema_camel(mname) : SCHEMA_METHOD_MAPPING[m]
    action * get_operation_id_base(s, view, path, method, action)
end

"(DRF's get_description) the route's summary is kept apart; the description is empty (DRF reads the view's docstring)."
get_description(s::ViewInspector, view::SchemaView, path, method) = ""

"(DRF's get_tags) the inspector's `tags`, else the path's first part (`user_profile` as `user-profile`)."
function get_tags(s::ViewInspector, view::SchemaView, path, method)
    t = schema_option(s, :tags)
    t === nothing || return t
    isempty(view.route.tags) || return view.route.tags
    [replace(String(first(split(lstrip(path, '/'), '/'))), '_' => '-')]
end

# --- parameters ---

"(DRF's get_pk_description)"
schema_pk_description(T, f) = f.kind in INT_KINDS || f.kind === :auto ?
    "A unique integer value identifying this $(modelmeta(T).verbose_name)." : "A unique value identifying this $(modelmeta(T).verbose_name)."
schema_pk_field(T) = (i = findfirst(f -> f.primary_key, concrete_fields(T)); i === nothing ? nothing : concrete_fields(T)[i])
"Whether a model's key is a whole number: an auto key (`pk_kind`) or an integer primary key field."
schema_int_pk(T) = (f = schema_pk_field(T); f === nothing ? Juango.is_auto_pk(pk_kind(T)) : f.kind in INT_KINDS || f.kind === :auto)

"(DRF's get_path_parameters) each `{name}` of the path: required, described by its model field."
function get_path_parameters(s::ViewInspector, view::SchemaView, path, method)
    T = schema_model(view.viewset)
    out = Any[]
    for m in eachmatch(r"\{(\w+)\}", path)
        n = Symbol(m[1])
        desc = ""
        sch = Dict{String,Any}("type" => "string")
        if T !== nothing
            vs = view.viewset
            fname = vs !== nothing && n === lookup_kwarg(vs) ? vs.lookup : n
            f = fname in (:pk, :id) ? something(findfield(modelmeta(T), fname), schema_pk_field(T), Some(nothing)) : findfield(modelmeta(T), fname)
            if f === nothing && fname in (:pk, :id) && schema_int_pk(T)
                desc = "A unique integer value identifying this $(modelmeta(T).verbose_name)."
                vs !== nothing && vs.lookup_value_regex === nothing && (sch["type"] = "integer")
            elseif f !== nothing
                ht = string(f.help_text)
                desc = !isempty(ht) ? ht : f.primary_key ? schema_pk_description(T, f) : desc
                (f.kind in INT_KINDS || f.kind === :auto) && vs !== nothing && vs.lookup_value_regex === nothing && (sch["type"] = "integer")
            end
        end
        v = view.api === nothing ? nothing : api_versioning(view.api)
        if v isa URLPathVersioning && string(n) == versioning_param(v)
            av = versioning_allowed(v)
            av === nothing || isempty(av) || (sch["enum"] = collect(Any, av))
        end
        push!(out, Dict{String,Any}("name" => string(n), "in" => "path", "required" => true, "description" => desc, "schema" => sch))
    end
    out
end

"""
    get_schema_operation_parameters(pagination_or_filter, view) -> Vector

The query parameters a pagination (or a filter backend of your own) reads, for the OpenAPI document (DRF's):
`page` (and `page_size`), `limit` and `offset`, or `cursor` (and `page_size`).
"""
get_schema_operation_parameters(p, view) = Any[]
schema_query_param(name, desc, type) = Dict{String,Any}("name" => string(name), "required" => false, "in" => "query",
                                                        "description" => desc, "schema" => Dict{String,Any}("type" => type))
function get_schema_operation_parameters(p::PageNumberPagination, view)
    out = Any[schema_query_param(p.page_query_param, "A page number within the paginated result set.", "integer")]
    p.page_size_query_param === nothing || push!(out, schema_query_param(p.page_size_query_param, "Number of results to return per page.", "integer"))
    out
end
get_schema_operation_parameters(p::LimitOffsetPagination, view) =
    Any[schema_query_param(p.limit_query_param, "Number of results to return per page.", "integer"),
        schema_query_param(p.offset_query_param, "The initial index from which to return the results.", "integer")]
function get_schema_operation_parameters(p::CursorPagination, view)
    out = Any[schema_query_param(p.cursor_query_param, "The pagination cursor value.", "string")]
    p.page_size_query_param === nothing || push!(out, schema_query_param(p.page_size_query_param, "Number of results to return per page.", "integer"))
    out
end

"The view's pagination for the document (DRF's get_paginator), or `nothing`."
schema_paginator(view::SchemaView) = (vs = view.viewset; vs isa ViewSet ? (pg = viewset_pagination(vs); pg === nothing ? nothing : fresh_pagination(pg)) : nothing)

"(DRF's get_pagination_parameters) a list's pagination's parameters."
function get_pagination_parameters(s::ViewInspector, view::SchemaView, path, method)
    schema_is_list(view, path, method) || return Any[]
    pg = schema_paginator(view)
    pg === nothing ? Any[] : collect(Any, get_schema_operation_parameters(pg, view))
end

"(DRF's get_filter_parameters) the search, ordering and filterset parameters (and your filter backends'), on the routes they filter."
function get_filter_parameters(s::ViewInspector, view::SchemaView, path, method)
    vs = view.viewset
    vs isa ViewSet || return Any[]
    ok = view.action === nothing ? lowercase(method) in ("get", "put", "patch", "delete") :
         view.action in (:list, :retrieve, :update, :partial_update, :destroy) ||
         (view.action in (:get, :put, :patch, :delete) && view.extra === nothing)
    ok || return Any[]
    out = Any[]
    for b in viewset_filter_backends(vs)
        append!(out, get_schema_operation_parameters(b, view))
    end
    out
end
schema_filter_viewset(view) = view isa SchemaView ? view.viewset : view isa ViewContext ? view.viewset : view
function get_schema_operation_parameters(::DjangoFilterBackend, view)
    vs = schema_filter_viewset(view)
    vs isa ViewSet ? filterset_parameters!(Any[], vs) : Any[]
end
function get_schema_operation_parameters(b::SearchFilter, view)
    vs = schema_filter_viewset(view)
    vs isa ViewSet && !isempty(vs.search_fields) || return Any[]
    Any[schema_query_param(something(b.search_param, string(api_setting(:SEARCH_PARAM))), "A search term.", "string")]
end
function get_schema_operation_parameters(b::RestOrderingFilter, view)
    vs = schema_filter_viewset(view)
    vs isa ViewSet && vs.ordering_fields !== nothing || return Any[]
    Any[schema_query_param(something(b.ordering_param, string(api_setting(:ORDERING_PARAM))), "Which field to use when ordering the results.", "string")]
end
"django-filter's parameters: one per `filterset_fields` entry (a Dict's lookups as `field__lookup`)."
function filterset_parameters!(out, vs)
    ff = vs.filterset_fields
    ff === nothing && return out
    T = vs.model
    names = ff isa AbstractDict ? String[l in ("exact", :exact) ? string(k) : string(k, "__", l) for (k, ls) in ff for l in ls] :
            String[string(x) for x in ff]
    for n in names
        f = T === nothing ? nothing : findfield(modelmeta(T), Symbol(first(split(n, "__"))))
        sch = f === nothing || occursin("__", n) ? Dict{String,Any}("type" => "string") : model_field_schema(f, nothing)
        delete!(sch, "readOnly")
        push!(out, Dict{String,Any}("name" => n, "required" => false, "in" => "query", "description" => n, "schema" => sch))
    end
    out
end

versioning_param(v) = something(hasfield(typeof(v), :param) ? getfield(v, :param) : nothing, api_setting(:VERSION_PARAM))
versioning_allowed(v) = something(hasfield(typeof(v), :allowed) ? getfield(v, :allowed) : nothing, api_setting(:ALLOWED_VERSIONS), Some(nothing))
"QueryParameterVersioning's `?version=` (the allowed versions its enum), for every operation of the API."
function version_parameters(api)
    api === nothing && return Any[]
    v = api_versioning(api)
    v isa QueryParameterVersioning || return Any[]
    p = schema_query_param(versioning_param(v), "The API version.", "string")
    av = versioning_allowed(v)
    av === nothing || isempty(av) || (p["schema"]["enum"] = collect(Any, av))
    Any[p]
end

# --- bodies and answers ---

"(DRF's get_serializer) the view's serializer for its action: `get_serializer(req, action)`'s, else its `serializer`."
function schema_serializer(view::SchemaView, path, method)
    vs = view.viewset
    vs isa ViewSet || return nothing
    vs.get_serializer === nothing && return vs.serializer
    try
        vs.get_serializer(view.request, something(view.action, Symbol(lowercase(method))))
    catch e
        @warn "$(vs.label).get_serializer raised an exception during schema generation. Serializer fields will not be generated for $method $path." exception = e
        nothing
    end
end
"(DRF's get_request_serializer) the serializer of the request's body."
get_request_serializer(s::ViewInspector, view::SchemaView, path, method) = schema_serializer(view, path, method)
"(DRF's get_response_serializer) the serializer of the answer."
get_response_serializer(s::ViewInspector, view::SchemaView, path, method) = schema_serializer(view, path, method)

"""
(DRF's get_component_name) the inspector's `component_name`, else the serializer's (`Serializer(...; component_name =
"Item")`, a ModelSerializer's model's name), else the view's model's or basename's. A serializer with none is an error, as
DRF's serializer named "Serializer".
"""
function get_component_name(s::ViewInspector, view, ser)
    c = schema_option(s, :component_name)
    c === nothing || return c
    n = serializer_component_name(ser)
    n === nothing || return n
    if view isa SchemaView
        T = schema_model(view.viewset)
        T === nothing || return string(nameof(T))
        vs = view.viewset
        vs isa ViewSet && vs.basename !== nothing && return join(uppercasefirst.(split(vs.basename, r"[-_ ]+")))
    end
    throw(ArgumentError("\"Serializer\" is an invalid class name for schema generation. Serializer's class name should be unique " *
                        "and explicit. e.g. \"ItemSerializer\" (give it a name: Serializer(...; component_name = \"Item\"), or the " *
                        "view schema = AutoSchema(component_name = \"Item\"))"))
end
get_reference(s::ViewInspector, view, ser) = Dict{String,Any}("\$ref" => "#/components/schemas/" * get_component_name(s, view, ser))

"The parsers' media types (DRF's map_parsers)."
function schema_parsers(view::SchemaView)
    ps = view.api === nothing || view.api.parsers === nothing ? api_setting(:DEFAULT_PARSER_CLASSES) : view.api.parsers
    unique!(String[parser_media_type(p) for p in ps])
end
"The renderers' media types, the browsable API's left out (DRF's map_renderers)."
function schema_renderers(view::SchemaView)
    rs = view.api === nothing ? api_setting(:DEFAULT_RENDERER_CLASSES) : api_renderers(view.api)
    unique!(String[renderer_media_type(r) for r in rs if !(r isa Union{BrowsableAPIRenderer,AdminRenderer})])
end

"(DRF's get_request_body) a POST's, PUT's or PATCH's body: the serializer's component, in each parser's media type."
function get_request_body(s::ViewInspector, view::SchemaView, path, method)
    uppercase(method) in ("PUT", "PATCH", "POST") || return Dict{String,Any}()
    ser = get_request_serializer(s, view, path, method)
    item = ser isa BaseSerializer ? get_reference(s, view, ser) : Dict{String,Any}()
    Dict{String,Any}("content" => Dict{String,Any}(ct => Dict{String,Any}("schema" => item) for ct in schema_parsers(view)))
end

"(DRF's get_responses) the success: 204 for DELETE; else the serializer (a list of it, paged) with 201 for POST."
function get_responses(s::ViewInspector, view::SchemaView, path, method)
    uppercase(method) == "DELETE" && return Dict{String,Any}("204" => Dict{String,Any}("description" => ""))
    ser = get_response_serializer(s, view, path, method)
    item = ser isa BaseSerializer ? get_reference(s, view, ser) : Dict{String,Any}()
    sch = item
    if schema_is_list(view, path, method)
        sch = Dict{String,Any}("type" => "array", "items" => item)
        pg = schema_paginator(view)
        pg === nothing || (sch = get_paginated_response_schema(pg, sch))
    end
    Dict{String,Any}((uppercase(method) == "POST" ? "201" : "200") =>
        Dict{String,Any}("content" => Dict{String,Any}(ct => Dict{String,Any}("schema" => sch) for ct in schema_renderers(view)),
                         "description" => ""))
end

const SCHEMA_DETAIL = Dict{String,Any}("type" => "object", "properties" => Dict{String,Any}("detail" => Dict{String,Any}("type" => "string")))
schema_error(desc, sch = SCHEMA_DETAIL) = Dict{String,Any}("description" => desc, "content" => Dict{String,Any}("application/json" => Dict{String,Any}("schema" => sch)))
"Whether permissions let anonymous users do this (AllowAny, or a read under the OrAnonReadOnly/OrReadOnly ones)."
function schema_anonymous_ok(perms, method)
    for p in perms
        p isa AllowAny && continue
        p isa Union{IsAuthenticatedOrReadOnly,DjangoModelPermissionsOrAnonReadOnly} && uppercase(method) in DRF_SAFE_METHODS && continue
        return false
    end
    true
end
"""
The errors an operation may answer (Juango's, beyond DRF's AutoSchema): 400 with the fields' errors for a body, 401 and
403 when its permissions or authentication may refuse it, 404 for an object's URL, 429 when it's throttled.
"""
function get_error_responses(s::ViewInspector, view::SchemaView, path, method)
    out = Dict{String,Any}()
    vs = view.viewset
    vs isa ViewSet || return out
    m = uppercase(method)
    m in ("POST", "PUT", "PATCH") && get_request_serializer(s, view, path, method) isa BaseSerializer &&
        (out["400"] = schema_error("Invalid input.", Dict{String,Any}("type" => "object", "additionalProperties" => Dict{String,Any}())))
    ea = view.extra
    perms = ea !== nothing && ea.permissions !== nothing ? ea.permissions : viewset_permissions(vs, view.api)
    if !schema_anonymous_ok(perms, m)
        isempty(viewset_schemes(vs, view.api)) || (out["401"] = schema_error("Authentication credentials were not provided."))
        out["403"] = schema_error("You do not have permission to perform this action.")
    end
    occursin(r"\{\w+\}", path) && (view.extra === nothing ? view.kind === :detail || view.action in DETAIL_ACTIONS : view.extra.detail) &&
        (out["404"] = schema_error("Not found."))
    ths = ea !== nothing && ea.throttles !== nothing ? ea.throttles : viewset_throttles(vs, view.api)
    isempty(ths) || (out["429"] = schema_error("Request was throttled."))
    out
end

# --- authentication ---

"""
    security_scheme(scheme) -> (name, OpenAPI security scheme) or nothing

How an authentication scheme is described in the document's `components.securitySchemes`: `TokenAuthentication` as
`tokenAuth` (an `Authorization` header with its keyword), `BasicAuthentication` as `basicAuth`, `SessionAuthentication`
as `cookieAuth` (the session cookie), `bearer_auth` as `bearerAuth`, `api_key_auth` as `apiKeyAuth` (its header). Define
it for a scheme of your own.
"""
security_scheme(x) = nothing
security_scheme(t::TokenAuthentication) = ("tokenAuth", Dict{String,Any}("type" => "apiKey", "in" => "header", "name" => "Authorization",
    "description" => "Token-based authentication with required prefix \"$(t.keyword)\""))
security_scheme(::BasicAuthentication) = ("basicAuth", Dict{String,Any}("type" => "http", "scheme" => "basic"))
security_scheme(::SessionAuthentication) = ("cookieAuth", Dict{String,Any}("type" => "apiKey", "in" => "cookie",
    "name" => string(get(Juango.settings, :SESSION_COOKIE_NAME, "sessionid"))))
function security_scheme(f::FunctionAuthentication)
    f.header == "Bearer" && return ("bearerAuth", Dict{String,Any}("type" => "http", "scheme" => "bearer"))
    h = get(API_KEY_HEADERS, f.check, nothing)
    h === nothing ? nothing : ("apiKeyAuth", Dict{String,Any}("type" => "apiKey", "in" => "header", "name" => h))
end
"`api_key_auth`'s checks and their headers, for the document."
const API_KEY_HEADERS = IdDict{Any,String}()

"An operation's `security` (nothing when it has no schemes) and the schemes it names, into `schemes`."
function operation_security!(schemes, view::SchemaView, method)
    rt = view.route
    api = view.api
    api === nothing && return nothing
    ss = route_schemes(api, rt)
    named = Any[]
    for x in ss
        r = security_scheme(x)
        r === nothing && continue
        schemes[r[1]] = r[2]
        push!(named, Dict{String,Any}(r[1] => Any[]))
    end
    isempty(named) && return nothing
    vs = view.viewset
    anon = vs isa ViewSet ? schema_anonymous_ok(view.extra !== nothing && view.extra.permissions !== nothing ? view.extra.permissions :
                                                viewset_permissions(vs, api), method) : false
    anon && push!(named, Dict{String,Any}())
    named
end

# --- serializers and fields ---

"(DRF's get_field_name) a field's name in the schema."
get_field_name(s::ViewInspector, name) = string(name)

"A schema that may be null as well: \"null\" among its types (OpenAPI 3.1), or in its enum."
function schema_nullable!(sch::AbstractDict)
    t = get(sch, "type", nothing)
    t isa AbstractString && (sch["type"] = Any[t, "null"])
    haskey(sch, "enum") && !any(isnothing, sch["enum"]) && push!(sch["enum"], nothing)
    sch
end

"(DRF's map_choicefield) the choices as an enum, with their type when they share one."
function map_choicefield(s::ViewInspector, f::SerializerField)
    cs = unique(Any[c.first for c in f.opts[:choice_pairs]])
    t = all(x -> x isa Bool, cs) ? "boolean" : all(x -> x isa Integer && !(x isa Bool), cs) ? "integer" :
        all(x -> x isa Real && !(x isa Bool), cs) ? "number" : all(x -> x isa AbstractString, cs) ? "string" : nothing
    d = Dict{String,Any}("enum" => Any[to_api_json(c) for c in cs])
    t === nothing || (d["type"] = t)
    d
end
schema_choices(choices) = (cs = unique(Any[c isa Pair ? c.first : c for c in choices if !(c isa Pair && c.second isa AbstractVector)]);
    t = all(x -> x isa Bool, cs) ? "boolean" : all(x -> x isa Integer && !(x isa Bool), cs) ? "integer" :
        all(x -> x isa Real && !(x isa Bool), cs) ? "number" : all(x -> x isa AbstractString, cs) ? "string" : nothing;
    d = Dict{String,Any}("enum" => Any[to_api_json(c) for c in cs]); t === nothing || (d["type"] = t); d)

function schema_min_max!(d, f::SerializerField)
    mx, mn = get(f.opts, :max_value, nothing), get(f.opts, :min_value, nothing)
    mx === nothing || (d["maximum"] = schema_number(mx))
    mn === nothing || (d["minimum"] = schema_number(mn))
    d
end
schema_number(x) = x isa Decimal ? (isinteger(x) ? Int(x) : Float64(x)) : x isa Real ? x : to_api_json(x)
decimal_multiple(dp) = parse(Float64, "0." * "0"^(dp - 1) * "1")
schema_coerce_decimal(f::SerializerField) = something(get(f.opts, :coerce_to_string, nothing), api_setting(:COERCE_DECIMAL_TO_STRING))

"""
    map_field(inspector, field) -> Dict

A serializer field's schema (DRF's AutoSchema.map_field): its type and format (`date`, `date-time`, `email`, `uri`,
`uuid`, `ipv4`/`ipv6`, `binary` for files, `decimal` for decimals shown as text, `int64` past 32 bits), a choice's
`enum`, a list's `items`, a nested serializer's properties, and `minimum`/`maximum`/`multipleOf`.
"""
function map_field(s::ViewInspector, f::SerializerField)
    k = f.kind
    if k === :nested
        inner = f.opts[:serializer]
        get(f.opts, :many, false) && return Dict{String,Any}("type" => "array", "items" => map_serializer(s, inner))
        d = map_serializer(s, inner); d["type"] = "object"
        return d
    end
    if k in (:pk_related, :slug_related, :hyperlinked_related) && get(f.opts, :many, false)
        one = deepcopy_field(f); one.opts[:many] = false
        return Dict{String,Any}("type" => "array", "items" => map_field(s, one))
    end
    if k === :pk_related
        pkf = get(f.opts, :pk_field, nothing)
        pkf isa SerializerField && return map_field(s, pkf)
        qs = get(f.opts, :queryset, nothing)
        R = qs isa QuerySet ? model_of(qs) : nothing
        R !== nothing && schema_int_pk(R) && return Dict{String,Any}("type" => "integer")
    end
    k in (:hyperlinked_related, :hyperlinked_identity) && return Dict{String,Any}("type" => "string", "format" => "uri")
    k === :multichoice && return Dict{String,Any}("type" => "array", "items" => map_choicefield(s, f))
    k in (:choice, :filepath) && return map_choicefield(s, f)
    if k === :list
        c = get(f.opts, :child, nothing)
        return Dict{String,Any}("type" => "array", "items" => c isa SerializerField ? map_field(s, c) : Dict{String,Any}())
    end
    k === :date && return Dict{String,Any}("type" => "string", "format" => "date")
    k === :datetime && return Dict{String,Any}("type" => "string", "format" => "date-time")
    k === :email && return Dict{String,Any}("type" => "string", "format" => "email")
    k === :url && return Dict{String,Any}("type" => "string", "format" => "uri")
    k === :uuid && return Dict{String,Any}("type" => "string", "format" => "uuid")
    if k === :ip
        d = Dict{String,Any}("type" => "string")
        p = get(f.opts, :protocol, "both")
        p == "both" || (d["format"] = p)
        return d
    end
    if k === :decimal
        d = schema_coerce_decimal(f) ? Dict{String,Any}("type" => "string", "format" => "decimal") : Dict{String,Any}("type" => "number")
        dp, md = get(f.opts, :decimal_places, nothing), get(f.opts, :max_digits, nothing)
        dp === nothing || dp == 0 || (d["multipleOf"] = decimal_multiple(dp))
        if md !== nothing
            whole = dp === nothing ? md : md - dp
            whole > 0 && (d["maximum"] = 10^whole; d["minimum"] = -10^whole)
        end
        return schema_min_max!(d, f)
    end
    k === :float && return schema_min_max!(Dict{String,Any}("type" => "number"), f)
    if k in (:int, :bigint)
        d = schema_min_max!(Dict{String,Any}("type" => "integer"), f)
        any(x -> x isa Real && (x > typemax(Int32) || x < typemin(Int32)), (get(d, "maximum", nothing), get(d, "minimum", nothing))) &&
            (d["format"] = "int64")
        return d
    end
    k in (:file, :image) && return Dict{String,Any}("type" => "string", "format" => "binary")
    k === :model && return model_field_schema(f.opts[:model_field], f)
    Dict{String,Any}("type" => k === :bool ? "boolean" : k in (:json, :dict, :hstore) ? "object" : "string")
end

"(DRF's map_field_validators) what a field's validators (and length options) say: format, pattern, lengths, limits."
function map_field_validators(s::ViewInspector, f::SerializerField, sch::AbstractDict)
    listy = f.kind in (:list, :multichoice) || (f.kind === :nested && get(f.opts, :many, false))
    if f.kind in CHAR_KINDS || listy || f.kind === :model
        mx, mn = get(f.opts, :max_length, nothing), get(f.opts, :min_length, nothing)
        mx === nothing || (sch[listy ? "maxItems" : "maxLength"] = mx)
        mn === nothing || (sch[listy ? "minItems" : "minLength"] = mn)
    end
    for v in f.validators
        v isa Juango.EmailValidator && (sch["format"] = "email")
        v isa Juango.URLValidator && (sch["format"] = "uri")
        if v isa Juango.RegexValidator
            sch["pattern"] = replace(v.regex.pattern, "\\Z" => "\\z")
        elseif v isa Juango.MaxLengthValidator
            sch[f.kind === :list ? "maxItems" : "maxLength"] = v.limit
        elseif v isa Juango.MinLengthValidator
            sch[f.kind === :list ? "minItems" : "minLength"] = v.limit
        elseif v isa Juango.MaxValueValidator
            sch["maximum"] = schema_number(v.limit)
        elseif v isa Juango.MinValueValidator
            sch["minimum"] = schema_number(v.limit)
        elseif v isa Juango.DecimalValidator && !schema_coerce_decimal(f)
            v.decimal_places === nothing || v.decimal_places == 0 || (sch["multipleOf"] = decimal_multiple(v.decimal_places))
            if v.max_digits !== nothing
                digits = v.max_digits - (v.decimal_places === nothing ? 0 : v.decimal_places)
                sch["maximum"] = 10^digits; sch["minimum"] = -10^digits
            end
        end
    end
    sch
end

schema_default_ok(d) = !(d === NO_VALUE || d === nothing || d isa Function || d isa Type || d isa CurrentUserDefault || d isa CreateOnlyDefault)

"One field's schema in a serializer's, and whether it's required (DRF's map_serializer, for each field)."
function serializer_field_schema(s::ViewInspector, f::SerializerField)
    sch = map_field(s, f)
    f.read_only && (sch["readOnly"] = true)
    f.write_only && (sch["writeOnly"] = true)
    f.allow_null && schema_nullable!(sch)
    schema_default_ok(f.default) && (sch["default"] = to_api_json(f.default))
    f.help_text === nothing || isempty(f.help_text) || (sch["description"] = f.help_text)
    map_field_validators(s, f, sch)
    sch, f.required && !f.read_only
end

"""
    map_serializer(inspector, serializer) -> Dict

A serializer's schema (DRF's AutoSchema.map_serializer): `{"type": "object", "properties": ..., "required": [...]}`, each
field's schema with `readOnly`, `writeOnly`, "null" among its types when it may be null, its `default` and its
`description` (the help text); hidden fields are left out. A ModelSerializer's model fields, relations (a key, a related
field, a nested serializer, a list of them for many-to-many and reverse relations), computed values and declared fields
are all there.
"""
function map_serializer(s::ViewInspector, ser::Serializer)
    props = Dict{String,Any}()
    required = String[]
    for (n, f) in ser.fields
        f.kind === :hidden && continue
        sch, req = serializer_field_schema(s, f)
        name = get_field_name(s, n)
        props[name] = sch
        req && push!(required, name)
    end
    d = Dict{String,Any}("type" => "object", "properties" => props)
    isempty(required) || (d["required"] = required)
    d
end
function map_serializer(s::ViewInspector, ser::ModelSerializer)
    props = Dict{String,Any}()
    required = String[]
    for n in ser.fields
        df = get(ser.declared, n, nothing)
        if df !== nothing
            df.kind === :hidden && continue
            sch, req = serializer_field_schema(s, df)
        else
            sch, req = model_property_schema(s, ser, n)
        end
        name = get_field_name(s, n)
        props[name] = sch
        req && push!(required, name)
    end
    d = Dict{String,Any}("type" => "object", "properties" => props)
    isempty(required) || (d["required"] = required)
    d
end
map_serializer(s::ViewInspector, ser) = Dict{String,Any}("type" => "object")

"A related object as the serializer shows it: its key, a field of it (`related = (; plate = :slug)`), or its text."
function related_schema(spec, R)
    spec === :str && return Dict{String,Any}("type" => "string")
    f = spec === nothing || spec === :pk ? schema_pk_field(R) : findfield(modelmeta(R), Symbol(spec))
    f === nothing ? Dict{String,Any}("type" => schema_int_pk(R) ? "integer" : "string") : model_field_schema(f, nothing)
end

"A ModelSerializer's field that comes from the model (or is computed), and whether it's required."
function model_property_schema(s::ViewInspector, ser::ModelSerializer, n::Symbol)
    T = ser.model
    ro = !writable(ser, n) || n in (:id, :pk)
    any(c -> c.first === n, ser.computed) && return (Dict{String,Any}("type" => "string", "readOnly" => true), false)
    f = n in (:id, :pk) ? something(findfield(modelmeta(T), n), schema_pk_field(T), Some(nothing)) : findfield(modelmeta(T), n)
    mf = f === nothing ? m2m_field(T, n) : nothing
    bf = get(ser.built, n, nothing)
    sub = get(ser.nested, n, nothing)
    sub !== nothing && !(sub isa BaseSerializer) && (sub = nothing)
    if f !== nothing && f.kind in (:fk, :o2o)
        sch = sub !== nothing ? map_serializer(s, sub) : related_schema(get(ser.related, n, nothing), related_model(f))
        get(ser.related, n, nothing) === :str && (ro = true)
    elseif mf !== nothing || (f === nothing && reverse_rel(T, n) !== nothing)
        R = mf !== nothing ? related_model(mf) : reverse_model(T, n)
        item = sub !== nothing ? map_serializer(s, sub) : R === nothing ? Dict{String,Any}() : related_schema(get(ser.related, n, nothing), R)
        sch = Dict{String,Any}("type" => "array", "items" => item)
    elseif f !== nothing
        sch = model_field_schema(f, bf)
    elseif n in (:id, :pk)
        sch = Dict{String,Any}("type" => schema_int_pk(T) ? "integer" : "string")
    else
        return (Dict{String,Any}("readOnly" => true), false)              # (a property of the struct)
    end
    ro && (sch["readOnly"] = true)
    n in ser.write_only && (sch["writeOnly"] = true)
    nul = bf !== nothing ? bf.allow_null : f !== nothing && f.null
    nul && schema_nullable!(sch)
    if f !== nothing && !(f.kind in (:fk, :o2o))
        d = bf !== nothing && bf.default !== NO_VALUE ? bf.default : f.default
        d === NO_DEFAULT || !schema_default_ok(d) || (sch["default"] = to_api_json(d))
        ht = bf !== nothing && bf.help_text !== nothing ? bf.help_text : string(f.help_text)
        isempty(ht) || (sch["description"] = ht)
    end
    if bf !== nothing
        for (k, key) in ((:max_length, "maxLength"), (:min_length, "minLength"))
            v = get(bf.opts, k, nothing)
            v === nothing || !(get(sch, "type", nothing) in ("string", Any["string", "null"])) || (sch[key] = v)
        end
        for (k, key) in ((:max_value, "maximum"), (:min_value, "minimum"))
            v = get(bf.opts, k, nothing)
            v === nothing || (sch[key] = schema_number(v))
        end
        for v in bf.validators
            v isa Juango.MaxValueValidator && (sch["maximum"] = schema_number(v.limit))
            v isa Juango.MinValueValidator && (sch["minimum"] = schema_number(v.limit))
            v isa Juango.RegexValidator && (sch["pattern"] = v.regex.pattern)
        end
    end
    req = !ro && (bf === nothing ? (mf !== nothing ? !mf.blank : f !== nothing && ser_required(f)) : bf.required)
    sch, req
end

"A model field's schema: its type and format, choices, length and limits (as DRF's ModelSerializer's field would map)."
function model_field_schema(f, bf)
    f isa Field || return Dict{String,Any}("type" => "array", "items" => Dict{String,Any}("type" => "integer"))   # (a many-to-many field)
    k = f.kind
    d = if f.choices isa AbstractVector && !isempty(f.choices)
        schema_choices(f.choices)
    elseif k in INT_KINDS || k === :auto
        Dict{String,Any}("type" => "integer")
    elseif k in (:fk, :o2o)
        related_schema(nothing, related_model(f))
    elseif k === :float
        Dict{String,Any}("type" => "number")
    elseif k === :decimal
        dd = api_setting(:COERCE_DECIMAL_TO_STRING) ? Dict{String,Any}("type" => "string", "format" => "decimal") : Dict{String,Any}("type" => "number")
        f.decimal_places === nothing || f.decimal_places == 0 || (dd["multipleOf"] = decimal_multiple(f.decimal_places))
        if f.max_digits !== nothing
            whole = f.max_digits - something(f.decimal_places, 0)
            whole > 0 && (dd["maximum"] = 10^whole; dd["minimum"] = -10^whole)
        end
        dd
    elseif k === :bool
        Dict{String,Any}("type" => "boolean")
    elseif k === :date
        Dict{String,Any}("type" => "string", "format" => "date")
    elseif k === :datetime
        Dict{String,Any}("type" => "string", "format" => "date-time")
    elseif k === :uuid
        Dict{String,Any}("type" => "string", "format" => "uuid")
    elseif k === :email
        Dict{String,Any}("type" => "string", "format" => "email")
    elseif k === :url
        Dict{String,Any}("type" => "string", "format" => "uri")
    elseif k in (:file, :image)
        Dict{String,Any}("type" => "string", "format" => "binary")
    elseif k in (:json, :hstore)
        Dict{String,Any}("type" => "object")
    else
        Dict{String,Any}("type" => "string")
    end
    if get(d, "type", nothing) == "string" && f.max_length !== nothing && !haskey(d, "format") && !haskey(d, "enum")
        d["maxLength"] = f.max_length
    end
    for v in f.validators
        v isa Juango.MaxValueValidator && (d["maximum"] = schema_number(v.limit))
        v isa Juango.MinValueValidator && (d["minimum"] = schema_number(v.limit))
    end
    d
end

# --- operations ---

"""
(DRF's get_operation) one operation: `operationId`, `description`, `parameters` (path, pagination, filters, version),
`requestBody`, `responses` (the success and the errors), `tags` and `security`.
"""
function get_operation(s::ViewInspector, view::SchemaView, path, method)
    op = Dict{String,Any}("operationId" => get_operation_id(s, view, path, method), "description" => get_description(s, view, path, method))
    sm = view.route.summary
    isempty(sm) || (view.viewset isa ViewSet && sm == view.viewset.label) || (op["summary"] = sm)
    op["parameters"] = vcat(Any[], get_path_parameters(s, view, path, method), get_pagination_parameters(s, view, path, method),
                            get_filter_parameters(s, view, path, method), version_parameters(view.api))
    rb = get_request_body(s, view, path, method)
    isempty(rb) || (op["requestBody"] = rb)
    op["responses"] = merge(get_error_responses(s, view, path, method), get_responses(s, view, path, method))
    op["tags"] = get_tags(s, view, path, method)
    op
end

"(DRF's get_components) the request's and the answer's serializers, by their component names (none for DELETE)."
function get_components(s::ViewInspector, view::SchemaView, path, method)
    uppercase(method) == "DELETE" && return Dict{String,Any}()
    out = Dict{String,Any}()
    for ser in (get_request_serializer(s, view, path, method), get_response_serializer(s, view, path, method))
        ser isa BaseSerializer || continue
        name = get_component_name(s, view, ser)
        haskey(out, name) || (out[name] = map_serializer(s, ser))
    end
    out
end

"A typed route's operation (its argument and reply types), as before."
function typed_operation(api, rt, path, comps, schemes)
    op = Dict{String,Any}("operationId" => lowercase(rt.method) * replace(rt.path, r"[^A-Za-z0-9]+" => "_"), "responses" => Dict{String,Any}())
    isempty(rt.summary) || (op["summary"] = rt.summary)
    isempty(rt.tags) || (op["tags"] = rt.tags)
    ps = Any[]
    for p in rt.params
        p.where === :body && continue
        push!(ps, Dict{String,Any}("name" => string(p.name), "in" => string(p.where), "required" => p.where === :path || p.default === NO_ARG_DEFAULT,
                                   "schema" => json_schema(nonnothing(p.type), comps)))
    end
    for m in eachmatch(r"\{(\w+)\}", path)              # (an include's, such as URLPathVersioning's {version})
        any(p -> p["name"] == m[1], ps) || push!(ps, Dict{String,Any}("name" => String(m[1]), "in" => "path", "required" => true,
                                                                    "schema" => Dict{String,Any}("type" => "string")))
    end
    append!(ps, version_parameters(api))
    isempty(ps) || (op["parameters"] = ps)
    b = findfirst(p -> p.where === :body, rt.params)
    if b !== nothing
        bt = rt.params[b].type
        sch = bt isa BaseSerializer ? typed_serializer_ref(bt, comps) : json_schema(bt, comps)
        op["requestBody"] = Dict{String,Any}("required" => rt.params[b].default === NO_ARG_DEFAULT,
                                             "content" => Dict("application/json" => Dict("schema" => sch)))
    end
    resp = Dict{String,Any}("description" => "OK")
    if rt.response !== nothing && rt.status != 204
        sch = rt.response isa BaseSerializer ? typed_serializer_ref(rt.response, comps) : json_schema(rt.response, comps)
        resp["content"] = Dict("application/json" => Dict("schema" => sch))
    end
    op["responses"][string(rt.status)] = resp
    if !isempty(rt.params)
        op["responses"]["422"] = Dict{String,Any}("description" => "Validation error",
                                                  "content" => Dict("application/json" => Dict("schema" => Dict("\$ref" => "#/components/schemas/ValidationError"))))
        comps["ValidationError"] = VALIDATION_ERROR_SCHEMA
    end
    a = rt.auth === :inherit ? api.auth : rt.auth
    if !(a in (nothing, false) || (a isa AbstractVector && isempty(a)))
        op["responses"]["401"] = Dict{String,Any}("description" => "Not authenticated")
        sec = operation_security!(schemes, SchemaView(api, rt, nothing, nothing, nothing, :list, nothing), rt.method)
        sec === nothing || (op["security"] = sec)
    end
    op
end
const VALIDATION_ERROR_SCHEMA = Dict{String,Any}("type" => "object", "properties" => Dict("detail" => Dict("type" => "array",
    "items" => Dict("type" => "object", "properties" => Dict("loc" => Dict("type" => "array"), "msg" => Dict("type" => "string"))))))
"A plain serializer as a typed route's body or reply: its component (named by `component_name`), else inline."
function typed_serializer_ref(ser, comps)
    n = serializer_component_name(ser)
    sch = map_serializer(AutoSchema(), ser)
    n === nothing && return sch
    comps[n] = sch
    Dict{String,Any}("\$ref" => "#/components/schemas/" * n)
end

# --- the generator ---

"""
    SchemaGenerator(; title = nothing, version = nothing, description = nothing, patterns = nothing, url = nothing)
    get_schema(generator; request = nothing) -> Dict

DRF's SchemaGenerator: the OpenAPI document of every API (`api_urls`), generic view and `obtain_auth_token` in
`patterns` (the `ROOT_URLCONF` setting by default), their paths under `url` when given. Viewsets and generic views are
described by their inspectors (see `AutoSchema`), typed routes by their types. An operation id used twice, or two
different schemas under one component name, give a warning, as DRF's. `manage.jl generateschema` writes it.
"""
struct SchemaGenerator
    title::Union{Nothing,String}
    version::Union{Nothing,String}
    description::Union{Nothing,String}
    patterns::Any
    url::Union{Nothing,String}
end
SchemaGenerator(; title = nothing, version = nothing, description = nothing, patterns = nothing, url = nothing) =
    SchemaGenerator(title === nothing ? nothing : string(title), version === nothing ? nothing : string(version),
                    description === nothing ? nothing : string(description), patterns, url === nothing ? nothing : string(url))

"The views api_urls made: view => (api, routes, the routes' path)."
const API_ROUTE_VIEWS = IdDict{Any,Tuple{Any,Vector{APIRoute},String}}()

"A route of a URL pattern as an OpenAPI path: `<int:pk>` and `(?P<pk>...)` as `{pk}`."
function schema_route_path(route::AbstractString)
    r = replace(route, r"<(?:\w+:)?(\w+)>" => s"{\1}")
    r = replace(r, r"\(\?P?<(\w+)>[^)]*\)" => s"{\1}")
    replace(r, r"^\^" => "", r"\$$" => "", r"\\z$" => "")
end

"The endpoints of URL patterns: (path, api, routes) for each API path, generic view and obtain_auth_token."
function schema_endpoints(patterns, prefix = "", out = Any[], seen = IdDict{Any,Bool}())
    for pat in patterns
        if pat isa Juango.URLPattern
            v = pat.view
            haskey(seen, v) && continue
            if v isa GenericAPIView
                seen[v] = true
                push!(out, ("/" * schema_route_path(prefix * pat.route), v.api, v.routes, v.kind))
            elseif haskey(API_ROUTE_VIEWS, v)
                seen[v] = true
                api, routes, p = API_ROUTE_VIEWS[v]
                push!(out, ("/" * rstrip(schema_route_path(prefix), '/') * p, api, routes, nothing))
            elseif v === obtain_auth_token
                seen[v] = true
                push!(out, ("/" * schema_route_path(prefix * pat.route), nothing, :authtoken, nothing))
            end
        elseif pat isa Juango.URLResolver
            schema_endpoints(pat.patterns, prefix * pat.route, out, seen)
        elseif pat isa AbstractVector
            schema_endpoints(pat, prefix, out, seen)
        end
    end
    out
end

"DRF's AuthTokenSerializer, as obtain_auth_token's body."
const AUTH_TOKEN_COMPONENT = Dict{String,Any}("type" => "object", "properties" => Dict{String,Any}(
    "username" => Dict{String,Any}("type" => "string", "writeOnly" => true), "password" => Dict{String,Any}("type" => "string", "writeOnly" => true),
    "token" => Dict{String,Any}("type" => "string", "readOnly" => true)), "required" => ["username", "password"])
function authtoken_operation()
    ref = Dict{String,Any}("\$ref" => "#/components/schemas/AuthToken")
    Dict{String,Any}("operationId" => "createAuthToken", "description" => "", "parameters" => Any[],
                     "requestBody" => Dict{String,Any}("content" => Dict{String,Any}(ct => Dict{String,Any}("schema" => ref)
                         for ct in ("application/json", "application/x-www-form-urlencoded", "multipart/form-data"))),
                     "responses" => Dict{String,Any}("200" => Dict{String,Any}("content" => Dict{String,Any}("application/json" =>
                         Dict{String,Any}("schema" => ref)), "description" => "")), "tags" => ["api-token-auth"])
end

"Add components, warning (as DRF's) when a name already stands for a different schema."
function merge_components!(comps, new)
    for (k, v) in new
        haskey(comps, k) && comps[k] != v && @warn "Schema component \"$k\" has been overridden with a different value."
        comps[k] = v
    end
end
"Warn about an operationId used twice (DRF's check_duplicate_operation_id)."
function check_duplicate_operation_id(paths)
    ids = Dict{String,Tuple{String,String}}()
    for route in sort!(collect(keys(paths))), method in sort!(collect(keys(paths[route])))
        id = get(paths[route][method], "operationId", nothing)
        id === nothing && continue
        if haskey(ids, id)
            r1, m1 = ids[id]
            @warn "You have a duplicated operationId in your OpenAPI schema: $id\n\tRoute: $r1, Method: $m1\n\tRoute: $route, Method: $method\n" *
                  "\tAn operationId has to be unique across your schema. Your schema may not work in other tools."
        end
        ids[id] = (route, method)
    end
end

"The operations of one API path (or generic view), into `paths`, `comps` and `schemes`."
function schema_path_operations!(paths, comps, schemes, path, api, routes, kind, request)
    for rt in routes
        op = if rt.view === nothing
            typed_operation(api, rt, path, comps, schemes)
        else
            vs, action, ea = rt.view
            s = view_inspector(vs)
            s === nothing && continue
            k = kind !== nothing ? kind : ea !== nothing ? (ea.detail ? :detail : :list) : action in DETAIL_ACTIONS ? :detail : :list
            view = SchemaView(api, rt, vs, action, ea, k, request)
            o = get_operation(s, view, path, rt.method)
            merge_components!(comps, get_components(s, view, path, rt.method))
            sec = operation_security!(schemes, view, rt.method)
            sec === nothing || (o["security"] = sec)
            o
        end
        get!(paths, path, Dict{String,Any}())[lowercase(rt.method)] = op
    end
end

"""
    get_schema(generator; request = nothing) -> Dict

The OpenAPI 3.1 document (see `SchemaGenerator`).
"""
function get_schema(g::SchemaGenerator; request = nothing, public::Bool = false)
    comps = Dict{String,Any}()
    schemes = Dict{String,Any}()
    paths = Dict{String,Any}()
    pats = g.patterns === nothing ? Juango.settings.ROOT_URLCONF : g.patterns
    base = g.url === nothing ? "" : rstrip(g.url, '/')
    for (p, api, routes, kind) in schema_endpoints(pats)
        path = base * p
        if routes === :authtoken
            get!(paths, path, Dict{String,Any}())["post"] = authtoken_operation()
            merge_components!(comps, Dict{String,Any}("AuthToken" => AUTH_TOKEN_COMPONENT))
            continue
        end
        schema_path_operations!(paths, comps, schemes, path, api, routes, kind, request)
    end
    check_duplicate_operation_id(paths)
    info = Dict{String,Any}("title" => something(g.title, ""), "version" => something(g.version, ""))
    g.description === nothing || (info["description"] = g.description)
    schema_document(info, paths, comps, schemes)
end
function schema_document(info, paths, comps, schemes)
    d = Dict{String,Any}("openapi" => "3.1.0", "info" => info, "paths" => paths)
    c = Dict{String,Any}()
    isempty(comps) || (c["schemas"] = comps)
    isempty(schemes) || (c["securitySchemes"] = schemes)
    isempty(c) || (d["components"] = c)
    d
end

"""
    openapi_schema(api; base = "/", request = nothing) -> Dict

The OpenAPI 3.1 document for the API (served at `openapi.json`): every route, typed routes with their parameters,
body and reply schemas and the 422 error format, viewsets' routes and extra actions as DRF's AutoSchema describes them
(see `AutoSchema`), the authentication schemes (`components.securitySchemes`) and the versioning parameter.
"""
function openapi_schema(api::API; base::AbstractString = "/", request = nothing)
    comps = Dict{String,Any}()
    schemes = Dict{String,Any}()
    paths = Dict{String,Any}()
    bypath = Dict{String,Vector{APIRoute}}()
    order = String[]
    for rt in api.routes
        haskey(bypath, rt.path) || push!(order, rt.path)
        push!(get!(bypath, rt.path, APIRoute[]), rt)
    end
    for p in order
        schema_path_operations!(paths, comps, schemes, rstrip(base, '/') * p, api, bypath[p], nothing, request)
    end
    check_duplicate_operation_id(paths)
    schema_document(Dict{String,Any}("title" => api.title, "version" => api.version, "description" => api.description), paths, comps, schemes)
end

# --- YAML (DRF's OpenAPIRenderer) and generateschema ---

"""
    openapi_yaml(schema) -> String

A schema as YAML (DRF's OpenAPIRenderer): `openapi`, `info`, `paths` and `components` first, other keys sorted.
"""
function openapi_yaml(d)
    io = IOBuffer()
    oas_yaml_node(io, d, 0)
    take_string!(io)
end
const OPENAPI_KEY_ORDER = ("openapi", "info", "paths", "components")
oas_yaml_keys(d::AbstractDict) = sort!(collect(keys(d)); by = k -> (something(findfirst(==(string(k)), OPENAPI_KEY_ORDER), 99), string(k)))
oas_yaml_key(k) = (s = string(k); occursin(r"^[A-Za-z_/$][A-Za-z0-9_./{}$+-]*$", s) && !(s in ("true", "false", "null", "yes", "no")) ? s : JSON.json(s))
function oas_yaml_node(io, x, indent::Int)
    pad = " "^indent
    if x isa AbstractDict
        isempty(x) && return print(io, pad, "{}\n")
        for k in oas_yaml_keys(x)
            v = x[k]
            if v isa AbstractDict && !isempty(v) || v isa Union{AbstractVector,Tuple} && !isempty(v)
                print(io, pad, oas_yaml_key(k), ":\n")
                oas_yaml_node(io, v, indent + 2)
            else
                print(io, pad, oas_yaml_key(k), ": ")
                oas_yaml_inline(io, v)
                print(io, '\n')
            end
        end
    elseif x isa Union{AbstractVector,Tuple}
        isempty(x) && return print(io, pad, "[]\n")
        for v in x
            if v isa AbstractDict && !isempty(v)
                b = IOBuffer()
                oas_yaml_node(b, v, indent + 2)
                s = take_string!(b)
                print(io, pad, "- ", s[indent + 3:end])          # (the first key on the dash's line)
            elseif v isa Union{AbstractVector,Tuple} && !isempty(v)
                print(io, pad, "-\n")
                oas_yaml_node(io, v, indent + 2)
            else
                print(io, pad, "- ")
                oas_yaml_inline(io, v)
                print(io, '\n')
            end
        end
    else
        print(io, pad); oas_yaml_inline(io, x); print(io, '\n')
    end
end
oas_yaml_inline(io, v) = v isa AbstractDict ? print(io, "{}") : v isa Union{AbstractVector,Tuple} ? print(io, "[]") :
                     v isa AbstractString ? Juango.yaml_value(io, String(v)) : Juango.yaml_value(io, v)

"DRF's generateschema: the project's OpenAPI document, as YAML or JSON, to stdout or a file."
function register_generateschema()
    register_command!("generateschema"; help = "Generates the OpenAPI schema of the project's APIs (DRF's generateschema).",
                      requires_system_checks = String[],
                      arguments = [arg("--title"; help = "The title of the schema"),
                                   arg("--url"; help = "The base URL of the paths"),
                                   arg("--description"; help = "The description of the schema"),
                                   arg("--api_version"; help = "The version of the API"),
                                   arg("--format"; default = "openapi", choices = ["openapi", "openapi-json"],
                                       help = "openapi (YAML) or openapi-json"),
                                   arg("--file"; help = "Write the schema to this file instead of stdout")]) do opts
        g = SchemaGenerator(; title = opts.title, url = opts.url, description = opts.description, version = opts.api_version)
        sch = get_schema(g)
        out = opts.format == "openapi-json" ? JSON.json(sch; pretty = 2) : openapi_yaml(sch)
        if opts.file === nothing
            print(cmd_stdout(), out)
        else
            write(opts.file, out)
        end
    end
end
