# The REST API's endpoints and router (Wagtail's wagtail.api.v2.views and router, images/api/v2/views.py,
# documents/api/v2/views.py). An endpoint is a type (Wagtail's viewset class); its settings are functions of it, so a
# subtype changes what it overrides:
#
#     abstract type BlogPagesAPIViewSet <: PagesAPIViewSet end
#     JuangoCMS.endpoint_model(::Type{BlogPagesAPIViewSet}) = BlogPage
#     JuangoCMS.meta_fields(::Type{BlogPagesAPIViewSet}) = String["type", "detail_url"]
#
# Each request gets an `APIView{Endpoint}` (the viewset instance): the request, the router, the action, and what the
# filters found. Its methods (get_queryset, get_object, find_object, ...) dispatch on the endpoint too.

"""
The endpoints (Wagtail's `BaseAPIViewSet`, `PagesAPIViewSet`, `ImagesAPIViewSet` and `DocumentsAPIViewSet`):
abstract types to register with a `WagtailAPIRouter` or subtype.
"""
abstract type BaseAPIViewSet end
abstract type PagesAPIViewSet <: BaseAPIViewSet end
abstract type ImagesAPIViewSet <: BaseAPIViewSet end
abstract type DocumentsAPIViewSet <: BaseAPIViewSet end

"A request to an endpoint (Wagtail's viewset instance): what the endpoint's methods and the serializers see."
mutable struct APIView{V}
    request::Request
    router::Any
    action::Symbol                          # :listing_view, :detail_view or :find_view
    kwargs::Dict{Symbol,Any}
    seen_types::ODict{String,Any}           # (type name => model, of the objects serialized: the admin API lists them)
    rich_text_format::String
    object::Any                             # (the detail view's object, once found)
    base_queryset::Any                      # (the pages endpoint's, once made)
    filtered_by_tag::Bool
    filtered_by_child_of::Any
end
APIView{V}(req, router, action; kwargs...) where {V} =
    APIView{V}(req, router, action, Dict{Symbol,Any}(kwargs), ODict{String,Any}(), "db_html", nothing, nothing, false, nothing)
"The endpoint of a request to it."
view_endpoint(::APIView{V}) where {V} = V

# --- the endpoints' settings (Wagtail's class attributes) ------------------------------------------------------------

"`endpoint_model(Endpoint)`: the model it lists (Wagtail's `model`)."
endpoint_model(::Type{<:BaseAPIViewSet}) = throw(ImproperlyConfigured("the endpoint has no model: define JuangoCMS.endpoint_model for it"))
endpoint_model(::Type{<:PagesAPIViewSet}) = Page
endpoint_model(::Type{<:ImagesAPIViewSet}) = get_image_model()
endpoint_model(::Type{<:DocumentsAPIViewSet}) = get_document_model()

"`endpoint_name(Endpoint)`: its name (Wagtail's `name`)."
endpoint_name(::Type{<:BaseAPIViewSet}) = nothing
endpoint_name(::Type{<:PagesAPIViewSet}) = "pages"
endpoint_name(::Type{<:ImagesAPIViewSet}) = "images"
endpoint_name(::Type{<:DocumentsAPIViewSet}) = "documents"

"`base_serializer_class(Endpoint)`: its serializer family (`BaseSerializer`, `PageSerializer`, ...)."
base_serializer_class(::Type{<:BaseAPIViewSet}) = BaseSerializer
base_serializer_class(::Type{<:PagesAPIViewSet}) = PageSerializer
base_serializer_class(::Type{<:ImagesAPIViewSet}) = ImageSerializer
base_serializer_class(::Type{<:DocumentsAPIViewSet}) = DocumentSerializer

const API_KNOWN_QUERY_PARAMETERS = ["limit", "offset", "fields", "order", "search", "search_operator", "rich_text_format", "_", "format"]
"`known_query_parameters(Endpoint)`: the query parameters that aren't field filters."
known_query_parameters(::Type{<:BaseAPIViewSet}) = API_KNOWN_QUERY_PARAMETERS
known_query_parameters(::Type{<:PagesAPIViewSet}) =
    vcat(API_KNOWN_QUERY_PARAMETERS, ["type", "child_of", "ancestor_of", "descendant_of", "translation_of", "locale", "site"])
"`find_query_parameters(Endpoint)`: those the find view uses to find the object (left out of its redirect)."
find_query_parameters(::Type{<:BaseAPIViewSet}) = ["id"]
find_query_parameters(::Type{<:PagesAPIViewSet}) = ["id", "html_path"]
"`body_fields(Endpoint)`: the fields every object shows (Wagtail's `body_fields`), before the model's `api_fields`."
body_fields(::Type{<:BaseAPIViewSet}) = Any["id"]
body_fields(::Type{<:PagesAPIViewSet}) = Any["id", "title"]
body_fields(::Type{<:ImagesAPIViewSet}) = Any["id", "title", "width", "height"]
body_fields(::Type{<:DocumentsAPIViewSet}) = Any["id", "title"]
"`meta_fields(Endpoint)`: the fields shown in `meta`, before the model's `api_meta_fields`."
meta_fields(::Type{<:BaseAPIViewSet}) = Any["type", "detail_url"]
function meta_fields(::Type{<:PagesAPIViewSet})
    out = Any["type", "detail_url", "html_url", "slug"]
    for f in (:show_in_menus, :seo_title, :search_description)
        Juango.findfield(modelmeta(Page), f) === nothing || push!(out, string(f))
    end
    append!(out, ["first_published_at", "alias_of", "parent", "locale"])
end
meta_fields(::Type{<:ImagesAPIViewSet}) = Any["type", "detail_url", "tags", "download_url"]
meta_fields(::Type{<:DocumentsAPIViewSet}) = Any["type", "detail_url", "tags", "download_url"]
"`listing_default_fields(Endpoint)`: what a listing shows without `?fields=`."
listing_default_fields(::Type{<:BaseAPIViewSet}) = Any["id", "type", "detail_url"]
listing_default_fields(::Type{<:PagesAPIViewSet}) = Any["id", "type", "detail_url", "title", "html_url", "slug", "first_published_at"]
listing_default_fields(::Type{<:ImagesAPIViewSet}) = Any["id", "type", "detail_url", "title", "tags", "download_url"]
listing_default_fields(::Type{<:DocumentsAPIViewSet}) = Any["id", "type", "detail_url", "title", "tags", "download_url"]
"`nested_default_fields(Endpoint)`: what an object shows nested in another's fields."
nested_default_fields(::Type{<:BaseAPIViewSet}) = Any["id", "type", "detail_url"]
nested_default_fields(::Type{<:PagesAPIViewSet}) = Any["id", "type", "detail_url", "title"]
nested_default_fields(::Type{<:ImagesAPIViewSet}) = Any["id", "type", "detail_url", "title", "download_url"]
nested_default_fields(::Type{<:DocumentsAPIViewSet}) = Any["id", "type", "detail_url", "title", "download_url"]
"`detail_only_fields(Endpoint)`: fields only the detail view shows (a page's `parent`)."
detail_only_fields(::Type{<:BaseAPIViewSet}) = String[]
detail_only_fields(::Type{<:PagesAPIViewSet}) = ["parent"]
"`filter_backends(Endpoint)`: the filters of its listings, functions `(queryset, view) -> queryset`, in order."
filter_backends(::Type{<:BaseAPIViewSet}) = Function[]
filter_backends(::Type{<:Union{ImagesAPIViewSet,DocumentsAPIViewSet}}) = Function[fields_filter, ordering_filter, api_search_filter]
filter_backends(::Type{<:PagesAPIViewSet}) =
    Function[fields_filter, child_of_filter, ancestor_of_filter, descendant_of_filter, ordering_filter, translation_of_filter, locale_filter,
             api_search_filter]                    # (search last: its results can't be filtered further)

# --- fields (Wagtail's classmethods) --------------------------------------------------------------------------------

"`get_body_fields(Endpoint, Model)`: the body fields and the model's `api_fields`, as `APIField`s."
get_body_fields(@nospecialize(V::Type), @nospecialize(T::Type)) = APIField[as_api_field(f) for f in vcat(body_fields(V), api_fields(T))]
get_body_fields_names(@nospecialize(V::Type), @nospecialize(T::Type)) = String[f.name for f in get_body_fields(V, T)]
"`get_meta_fields(Endpoint, Model)`: the meta fields and the model's `api_meta_fields`, as `APIField`s."
get_meta_fields(@nospecialize(V::Type), @nospecialize(T::Type)) = APIField[as_api_field(f) for f in vcat(meta_fields(V), api_meta_fields(T))]
get_meta_fields_names(@nospecialize(V::Type), @nospecialize(T::Type)) = String[f.name for f in get_meta_fields(V, T)]
"The serializer fields the model's APIFields give (`APIField(name; serializer)`)."
get_field_serializer_overrides(@nospecialize(V::Type), @nospecialize(T::Type)) =
    Dict{String,Any}(f.name => f.serializer for f in vcat(get_body_fields(V, T), get_meta_fields(V, T)) if f.serializer !== nothing)

"""
    get_available_fields(Endpoint, Model; db_fields_only = false) -> Vector{String}

Every field the model can show in the endpoint (Wagtail's); with `db_fields_only`, only those that are fields or
relations of the model (the ones filters and ordering may use).
"""
function get_available_fields(@nospecialize(V::Type), @nospecialize(T::Type); db_fields_only::Bool = false)
    fields = vcat(get_body_fields_names(V, T), get_meta_fields_names(V, T))
    db_fields_only || return fields
    String[f for f in fields if api_model_field(T, f) !== nothing]
end
get_detail_default_fields(@nospecialize(V::Type), @nospecialize(T::Type)) = get_available_fields(V, T)
function get_detail_default_fields(V::Type{<:PagesAPIViewSet}, @nospecialize(T::Type))
    fields = get_available_fields(V, T)
    i18n_enabled() || filter!(!=("locale"), fields)
    fields
end
get_listing_default_fields(@nospecialize(V::Type), @nospecialize(T::Type)) = String[string(f) for f in listing_default_fields(V)]
function get_listing_default_fields(V::Type{<:PagesAPIViewSet}, @nospecialize(T::Type))
    fields = String[string(f) for f in listing_default_fields(V)]
    i18n_enabled() && push!(fields, "locale")
    fields
end
get_nested_default_fields(@nospecialize(V::Type), @nospecialize(T::Type)) = String[string(f) for f in nested_default_fields(V)]

"""
The serializer for a model and a parsed `?fields=` (Wagtail's `_get_serializer_class`): the default fields of the
view (detail, listing or nested), changed by the parameter; nested serializers for relations, through the related
model's endpoint (a child relation's objects with all their fields by default). Throws `BadRequestError` for an
unknown field, or subfields of a field that isn't a relation.
"""
function get_api_serializer(@nospecialize(V::Type), router, @nospecialize(T::Type), fields_config; show_details::Bool = false, nested::Bool = false)
    body, meta = get_body_fields_names(V, T), get_meta_fields_names(V, T)
    all_fields = unique(vcat(body, meta))
    show_details || filter!(f -> !(f in detail_only_fields(V)), all_fields)
    fields = Set{String}(show_details ? get_detail_default_fields(V, T) : nested ? get_nested_default_fields(V, T) : get_listing_default_fields(V, T))
    config = collect(Any, fields_config)
    if !isempty(config) && config[1][1] == "*"
        fields = Set{String}(all_fields)
        config = config[2:end]
    elseif !isempty(config) && config[1][1] == "_"
        fields = Set{String}()
        config = config[2:end]
    end
    mentioned = Set{String}()
    sub_fields = Dict{String,Any}()
    for (name, negated, subs) in config
        if negated
            delete!(fields, name)
        else
            push!(fields, name)
            subs === nothing || isempty(subs) || (sub_fields[name] = subs)
        end
        push!(mentioned, name)
    end
    unknown = setdiff(mentioned, Set(all_fields))
    isempty(unknown) || throw(BadRequestError("unknown fields: " * join(sort!(collect(unknown)), ", ")))
    children = Dict{String,Any}()
    for name in all_fields                               # (in order: the same nested serializers each time)
        name in fields || continue
        mf = api_model_field(T, name)
        related = mf === nothing ? nothing : mf[1] === :field ? (mf[2].kind in (:fk, :o2o) ? Juango.related_model(mf[2]) : nothing) :
                  mf[1] === :child ? mf[2].model : mf[1] === :reverse ? mf[2][1] : mf[1] === :m2m ? Juango.related_model(mf[2]) : nothing
        if related !== nothing
            child_sub = collect(Any, get(sub_fields, name, Any[]))
            # (inline (child) objects show all their fields by default)
            if mf[1] === :child && (isempty(child_sub) || !(child_sub[1][1] in ("*", "_")))
                pushfirst!(child_sub, ("*", false, nothing))
            end
            ep = get_model_endpoint(router, related)
            CV = ep === nothing ? BaseAPIViewSet : ep[2]
            children[name] = get_api_serializer(CV, router, related, child_sub; nested = true)
        elseif haskey(sub_fields, name)
            throw(BadRequestError("'$name' does not support nested fields"))
        end
    end
    ordered = String[f for f in all_fields if f in fields]
    overrides = Dict{String,Any}(k => v for (k, v) in get_field_serializer_overrides(V, T) if k in ordered)
    get_serializer_class(T, ordered; meta_fields = meta, field_serializer_overrides = overrides, child_serializer_classes = children,
                         base = base_serializer_class(V))
end

# --- the views --------------------------------------------------------------------------------------------------------

"`get_queryset(view)`: the objects an endpoint lists (Wagtail's): the model's, by id; for pages the public live pages of the site."
Juango.get_queryset(view::APIView) = order_by(objects(endpoint_model(view_endpoint(view))), "id")
function Juango.get_queryset(view::APIView{<:Union{ImagesAPIViewSet,DocumentsAPIViewSet}})
    # (not those in collections the request may not see)
    exclude(order_by(objects(endpoint_model(view_endpoint(view))), "id"), Q(collection__in = collect(get_restricted_collection_ids(view.request))))
end
function Juango.get_queryset(view::APIView{<:PagesAPIViewSet})
    req = view.request
    models = try
        t = get(req.GET, "type", nothing)
        t === nothing || isempty(t) ? Any[] : page_models_from_string(t)
    catch e
        e isa ArgumentError || rethrow()
        throw(BadRequestError("type doesn't exist"))
    end
    M = endpoint_model(view_endpoint(view))
    if isempty(models)
        M === Page && return get_base_queryset(view)
        return filter(objects(M), Q(id__in = collect(values_list(get_base_queryset(view), :id; flat = true))))
    elseif length(models) == 1
        # (a single page type: its own queryset, so its API fields can be filtered on)
        return filter(objects(models[1]), Q(id__in = collect(values_list(get_base_queryset(view), :id; flat = true))))
    end
    of_type(get_base_queryset(view), models...)
end

"""
    get_public_pages_queryset(req; model = Page)

The live pages the request may see on the site it asks about (Wagtail's): not in a private section it doesn't pass,
in the tree of `?site=hostname[:port]` or the request's site (and the trees of its root's translations, with i18n);
none without a site. A site that isn't there is a 404; one hostname of several sites a `BadRequestError`.
"""
function get_public_pages_queryset(req; @nospecialize(model::Type = Page))
    qs = Juango.live(objects(model))
    # (the pages of the restrictions the request doesn't pass, in one query: those it passes aren't loaded)
    denied = Any[r.page_id for r in objects(PageViewRestriction) if !accept_request(r, req)]
    if !isempty(denied)
        for p in filter(objects(Page); id__in = denied)
            qs = not_descendant_of(qs, p; inclusive = true)
        end
    end
    site = api_site_for_request(req)
    site === nothing && return filter(qs, Q(pk__in = Int[]))
    root = site.root_page
    q = descendant_of_q(root; inclusive = true)
    if i18n_enabled()
        for t in get_translations(root)
            q = q | descendant_of_q(t; inclusive = true)
        end
    end
    filter(qs, q)
end

"The site `?site=` names (Wagtail's `SiteFilterValidator`), else the request's."
function api_site_for_request(req)
    s = get(req.GET, "site", "")
    isempty(s) && return find_site(req)
    hostname, port = occursin(':', s) ? split(s, ':'; limit = 2) : (s, nothing)
    sites = collect(filter(objects(Site), port === nothing ? Q(hostname = hostname) : Q(hostname = hostname, port = something(tryparse(Int, port), -1))))
    isempty(sites) && throw(Http404("No Site matches the given query."))
    length(sites) > 1 && throw(BadRequestError("Your query returned multiple sites. Try adding a port number to your site filter."))
    sites[1]
end

"`get_base_queryset(view)`: the pages the request may see (Wagtail's), the base of the listing and of the page filters."
function get_base_queryset(view::APIView)
    view.base_queryset === nothing || return view.base_queryset
    view.base_queryset = get_public_pages_queryset(view.request)
end
"`get_root_page(view)`: the page `?child_of=root` means (Wagtail's): the root page of the request's site."
get_root_page(view::APIView) = (s = find_site(view.request); s === nothing ? throw(BadRequestError("parent page doesn't exist")) : s.root_page)

"`filter_queryset(view, qs)`: the endpoint's filters applied in order (DRF's)."
function filter_queryset(view::APIView, @nospecialize(qs))
    for f in filter_backends(view_endpoint(view))
        qs = f(qs, view)
    end
    qs
end

"Ensure that only valid query parameters are in the URL (Wagtail's `check_query_parameters`): fields or operations."
function check_query_parameters(view::APIView, @nospecialize(qs))
    allowed = union(Set(get_available_fields(view_endpoint(view), qs_model(qs); db_fields_only = true)), Set(known_query_parameters(view_endpoint(view))))
    unknown = setdiff(Set(keys(view.request.GET)), allowed)
    isempty(unknown) || throw(BadRequestError("query parameter is not an operation or a recognised field: " * join(sort!(collect(unknown)), ", ")))
    nothing
end

"`get_object(view)`: the detail view's object (DRF's, through the filters), a page as its own type."
function get_object(view::APIView)
    view.object === nothing || return view.object
    qs = filter_queryset(view, Juango.get_queryset(view))
    pk = view.kwargs[:pk]
    obj = first(filter(qs isa QuerySet ? qs : objects(qs_model(qs)), Q(pk = pk)))
    obj === nothing && throw(Http404("No $(modelmeta(qs_model(qs)).name) matches the given query."))
    view.object = obj
end
function get_object(view::APIView{<:PagesAPIViewSet})
    view.object === nothing || return view.object
    obj = invoke(get_object, Tuple{APIView}, view)
    view.object = specific(obj)
end

"`find_object(view, qs)`: the object the find view's query parameters name (Wagtail's): `?id=`, a page's `?html_path=`."
function find_object(view::APIView, @nospecialize(qs))
    haskey(view.request.GET, "id") || return nothing
    id = tryparse(Int, get(view.request.GET, "id", ""))
    id === nothing && return nothing
    first(filter(qs, Q(id = id)))
end
function find_object(view::APIView{<:PagesAPIViewSet}, @nospecialize(qs))
    req = view.request
    site = find_site(req)
    if haskey(req.GET, "html_path") && site !== nothing
        parts = String[c for c in split(get(req.GET, "html_path", ""), '/') if !isempty(c)]
        r = try
            route(specific(site.root_page), req, parts)
        catch e
            e isa Http404 || rethrow()
            return nothing
        end
        page = r isa RouteResult ? r.page : r isa Tuple ? r[1] : r
        return exists(filter(qs, Q(id = page.id))) ? page : nothing
    end
    invoke(find_object, Tuple{APIView,Any}, view, qs)
end

"The serializer of the view's objects (Wagtail's `get_serializer_class`): ?fields= parsed, detail fields in the detail view."
function view_serializer(view::APIView, @nospecialize(T::Type))
    req = view.request
    fields_config = if haskey(req.GET, "fields")
        try
            parse_fields_parameter(get(req.GET, "fields", ""))
        catch e
            e isa FieldsParameterParseError || rethrow()
            throw(BadRequestError("fields error: " * e.msg))
        end
    else
        Any[]
    end
    get_api_serializer(view_endpoint(view), view.router, T, fields_config; show_details = view.action !== :listing_view)
end

"The listing's page of objects (Wagtail's `WagtailPagination`): `?offset=` and `?limit=` (at most WAGTAILAPI_LIMIT_MAX, 20)."
function paginate_api_queryset(view::APIView, @nospecialize(qs))
    req = view.request
    limit_max = get(settings, :WAGTAILAPI_LIMIT_MAX, 20)
    offset = tryparse(Int, get(req.GET, "offset", "0"))
    (offset === nothing || offset < 0) && throw(BadRequestError("offset must be a positive integer"))
    limit_default = limit_max === nothing || limit_max == 0 ? 20 : min(20, limit_max)
    limit = haskey(req.GET, "limit") ? tryparse(Int, get(req.GET, "limit", "")) : limit_default
    (limit === nothing || limit < 0) && throw(BadRequestError("limit must be a positive integer"))
    limit_max === nothing || limit_max == 0 || limit <= limit_max || throw(BadRequestError("limit cannot be higher than $limit_max"))
    total = count(qs)
    items = limit == 0 ? Any[] : collect(Any, qs[(offset + 1):(offset + limit)])
    total, items
end

"The listing view (Wagtail's `listing_view`): `{\"meta\": {\"total_count\": n}, \"items\": [...]}`."
listing_view(view::APIView) = api_response(listing_data(view))
"The listing view's data (the admin API adds `__types` to it)."
function listing_data(view::APIView)
    qs = Juango.get_queryset(view)
    check_query_parameters(view, qs)
    T = qs_model(qs)                    # (before the search: its results may have no model)
    qs = filter_queryset(view, qs)
    total, items = paginate_api_queryset(view, qs)
    s = view_serializer(view, T)
    api_prefetch!(s, items, view)               # (what the fields show, loaded together: serializers.jl)
    data = ODict{String,Any}()
    data["meta"] = ODict{String,Any}("total_count" => total)
    data["items"] = Any[to_representation(s, o, view) for o in items]
    data
end

"The detail view (Wagtail's `detail_view`): the object with its detail fields."
detail_view(view::APIView) = api_response(detail_data(view))
"The detail view's data."
function detail_data(view::APIView)
    obj = get_object(view)
    to_representation(view_serializer(view, typeof(obj)), obj, view)
end

"The find view (Wagtail's `find_view`): a redirect to the found object's detail URL, keeping the other query parameters."
function find_view(view::APIView)
    obj = find_object(view, Juango.get_queryset(view))
    obj === nothing && throw(Http404("not found"))
    url = get_object_detail_url(view.router, view.request, endpoint_model(view_endpoint(view)), obj.pk)
    url === nothing && error("Cannot generate URL to detail view. Is '$(view_endpoint(view))' installed in the API router?")
    query = copy(view.request.GET)
    for p in find_query_parameters(view_endpoint(view))
        delete!(query, p)
    end
    HttpResponseRedirect(url * "?" * Juango.urlencode(query))
end

api_response(data; status = 200) = HttpResponse(Juango.JSON.json(data); status = status, content_type = "application/json")

# --- per-endpoint authentication and permissions (DRF's authentication_classes and permission_classes) -----------------

"How an endpoint authenticates a request (DRF's authentication classes): `APISessionAuthentication`, `APITokenAuthentication`."
abstract type APIAuthentication end
"The session's user (DRF's SessionAuthentication; an endpoint's default)."
struct APISessionAuthentication <: APIAuthentication end
"""
The CMS's API tokens (`create_api_token!`, as the v3 API's): `Authorization: Bearer <token>` (DRF's TokenAuthentication,
with the CMS's tokens); an unknown or revoked token is a 401 (`Invalid token.`), and a refused anonymous request a 401 with
`WWW-Authenticate: Bearer`.
"""
struct APITokenAuthentication <: APIAuthentication end
"Who a request is, or `nothing` when the authentication doesn't apply; throws `APIAuthenticationFailed`."
api_authenticate(::APISessionAuthentication, req, session_user) = Juango.is_authenticated(session_user) ? session_user : nothing
function api_authenticate(::APITokenAuthentication, req, session_user)
    h = Juango.header(req, "authorization")
    (h === nothing || match(r"^\s*Bearer(\s|$)"i, h) === nothing) && return nothing
    tok = api_bearer_authenticate!(req)
    tok === nothing && throw(APIAuthenticationFailed("Invalid token."))
    req.user
end
"The `WWW-Authenticate` challenge of a 401 (DRF's `authenticate_header`), or `nothing` (a 403 then)."
api_authenticate_header(::APIAuthentication) = nothing
api_authenticate_header(::APITokenAuthentication) = "Bearer"
"A failed authentication (DRF's AuthenticationFailed)."
struct APIAuthenticationFailed <: Exception
    detail::String
end

"Who may use an endpoint (DRF's permission classes): `APIAllowAny`, `APIIsAuthenticated`, `APIIsAdminUser`, or a function `(req) -> Bool`."
abstract type APIPermission end
struct APIAllowAny <: APIPermission end
struct APIIsAuthenticated <: APIPermission end
"Staff only (DRF's IsAdminUser)."
struct APIIsAdminUser <: APIPermission end
api_has_permission(::APIAllowAny, req) = true
api_has_permission(::APIIsAuthenticated, req) = Juango.is_authenticated(req.user)
api_has_permission(::APIIsAdminUser, req) = Juango.is_authenticated(req.user) && req.user.is_staff === true
api_has_permission(f::Function, req) = f(req) === true

"""
    api_authentication_classes(::Type{<:BaseAPIViewSet}) -> Vector
    api_permission_classes(::Type{<:BaseAPIViewSet}) -> Vector

An endpoint's authentications and permissions (DRF's `authentication_classes` and `permission_classes`, which Wagtail's
docs set on a subclass of `PagesAPIViewSet`): the session, and anyone, by default. Define them for an endpoint type:

    abstract type PrivatePagesAPIViewSet <: PagesAPIViewSet end
    JuangoCMS.api_permission_classes(::Type{PrivatePagesAPIViewSet}) = [APIIsAuthenticated()]
    JuangoCMS.api_authentication_classes(::Type{PrivatePagesAPIViewSet}) = [APITokenAuthentication(), APISessionAuthentication()]
"""
api_authentication_classes(@nospecialize(V::Type)) = Any[APISessionAuthentication()]
"An endpoint's permissions: see `api_authentication_classes`."
api_permission_classes(@nospecialize(V::Type)) = Any[APIAllowAny()]

"""
Authenticate a request to an endpoint and check its permissions (DRF's `initial`): `nothing`, or the refusal: a 401
(`Invalid token.`; or no credentials, when the first authentication has a challenge), else a 403.
"""
function api_check_access!(@nospecialize(V::Type), req)
    auths = api_authentication_classes(V)
    session_user = req.user
    req.user = Juango.AnonymousUser()
    try
        for a in auths
            u = api_authenticate(a, req, session_user)
            u === nothing || (req.user = u; break)
        end
    catch e
        e isa APIAuthenticationFailed || rethrow()
        return api_refusal(auths, e.detail, true)
    end
    for p in api_permission_classes(V)
        api_has_permission(p, req) && continue
        authed = Juango.is_authenticated(req.user)
        return api_refusal(auths, authed ? "You do not have permission to perform this action." : "Authentication credentials were not provided.", !authed)
    end
    nothing
end
function api_refusal(auths, detail, unauthenticated)
    challenge = (unauthenticated && !isempty(auths)) ? api_authenticate_header(first(auths)) : nothing
    r = api_response(ODict{String,Any}("detail" => detail); status = challenge === nothing ? 403 : 401)
    challenge === nothing || Juango.setheader!(r, "WWW-Authenticate", challenge)
    r
end

"""
Answer a request to an endpoint (DRF's dispatch with Wagtail's `handle_exception`): the endpoint's authentication and
permissions first (`api_permission_classes`), then `Http404` and `BadRequestError` as `{\"message\": ...}` with 404 and 400.
"""
function dispatch_api_view(@nospecialize(V::Type), router, action::Symbol, req; kwargs...)
    refusal = api_check_access!(V, req)
    refusal === nothing || return refusal
    view = APIView{V}(req, router, action; kwargs...)
    try
        req.method in ("GET", "HEAD", "OPTIONS") || return api_response(ODict{String,Any}("detail" => "Method \"$(req.method)\" not allowed."); status = 405)
        view.rich_text_format = try
            resolve_rich_text_format(get(req.GET, "rich_text_format", nothing))
        catch e
            e isa RichTextFormatError || rethrow()
            throw(BadRequestError(e.msg))
        end
        action === :listing_view ? listing_view(view) : action === :detail_view ? detail_view(view) : find_view(view)
    catch e
        e isa Http404 && return api_response(ODict{String,Any}("message" => e.msg); status = 404)
        e isa BadRequestError && return api_response(ODict{String,Any}("message" => e.msg); status = 400)
        rethrow()
    end
end

"""
    endpoint_urlpatterns(Endpoint, router)

An endpoint's URLs (Wagtail's `get_urlpatterns`): the listing (`""`, "listing"), the detail (`"<int:pk>/"`, "detail")
and the find view (`"find/"`, "find").
"""
endpoint_urlpatterns(@nospecialize(V::Type), router) = Any[
    Juango.path("", router.view_wrapper((req; kw...) -> dispatch_api_view(V, router, :listing_view, req; kw...)); name = "listing"),
    Juango.path("<int:pk>/", router.view_wrapper((req; kw...) -> dispatch_api_view(V, router, :detail_view, req; kw...)); name = "detail"),
    Juango.path("find/", router.view_wrapper((req; kw...) -> dispatch_api_view(V, router, :find_view, req; kw...)); name = "find")]

# --- the router -------------------------------------------------------------------------------------------------------

"""
    WagtailAPIRouter(url_namespace)

The API's endpoints and the links between them (Wagtail's `WagtailAPIRouter`):

    api_router = WagtailAPIRouter("wagtailapi")
    register_endpoint!(api_router, "pages", PagesAPIViewSet)
    register_endpoint!(api_router, "images", ImagesAPIViewSet)
    register_endpoint!(api_router, "documents", DocumentsAPIViewSet)
    urlpatterns = [path("api/v2/", api_router_urls(api_router)), ...]
"""
struct WagtailAPIRouter
    url_namespace::String                   # (the full namespace its URLs are reversed in: "cmsadmin:api" when included in another)
    endpoints::Vector{Pair{String,Any}}
    view_wrapper::Any                       # (each view is wrapped in it: the admin API's need the editor's login)
end
WagtailAPIRouter(url_namespace; view_wrapper = identity) = WagtailAPIRouter(string(url_namespace), Pair{String,Any}[], view_wrapper)
Base.show(io::IO, r::WagtailAPIRouter) = print(io, "WagtailAPIRouter(\"", r.url_namespace, "\")")

"`register_endpoint!(router, name, Endpoint)`: serve the endpoint at `<name>/` (Wagtail's `register_endpoint`)."
function register_endpoint!(router::WagtailAPIRouter, name, @nospecialize(V::Type))
    i = findfirst(p -> p.first == string(name), router.endpoints)
    i === nothing ? push!(router.endpoints, string(name) => V) : (router.endpoints[i] = string(name) => V)
    router
end

"""
    get_model_endpoint(router, Model) -> (name, Endpoint) or nothing

The first endpoint whose model the model is or inherits from (Wagtail's).
"""
function get_model_endpoint(router::WagtailAPIRouter, @nospecialize(T::Type))
    for (name, V) in router.endpoints
        model_issubclass(T, endpoint_model(V)) && return (name, V)
    end
    nothing
end

"`get_model_listing_urlpath(router, Model)`: the path of the model's endpoint's listing, or nothing."
function get_model_listing_urlpath(router::WagtailAPIRouter, @nospecialize(T::Type))
    ep = get_model_endpoint(router, T)
    ep === nothing ? nothing : reverse_url(router.url_namespace * ":" * ep[1] * ":listing")
end
"`get_object_detail_urlpath(router, Model, pk)`: the path of an object's detail in its endpoint, or nothing."
function get_object_detail_urlpath(router::WagtailAPIRouter, @nospecialize(T::Type), pk)
    ep = get_model_endpoint(router, T)
    ep === nothing ? nothing : reverse_url(router.url_namespace * ":" * ep[1] * ":detail"; pk = pk)
end
"`get_object_detail_url(router, req, Model, pk)`: an object's detail URL, with the base URL (Wagtail's)."
function get_object_detail_url(router, req, @nospecialize(T::Type), pk)
    path = get_object_detail_urlpath(router, T, pk)
    path === nothing ? nothing : get_full_url(req, path)
end

"The router's URL patterns (Wagtail's `get_urlpatterns`): each endpoint's at `<name>/`, in the endpoint's namespace."
get_urlpatterns(router::WagtailAPIRouter) =
    Any[Juango.re_path("^" * name * "/", Juango.include_urls(endpoint_urlpatterns(V, router); namespace = name)) for (name, V) in router.endpoints]

"""
    api_router_urls(router)

The router's URLs, in its namespace (Wagtail's `router.urls`): `path("api/v2/", api_router_urls(api_router))`, and
`reverse_url("wagtailapi:pages:detail"; pk = 1)`.
"""
api_router_urls(router::WagtailAPIRouter) = Juango.include_urls(get_urlpatterns(router); namespace = String(last(split(router.url_namespace, ':'))))
