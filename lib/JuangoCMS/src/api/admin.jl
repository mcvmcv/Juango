# The admin API (Wagtail's wagtail.admin.api, images/api/admin and documents/api/admin, and the v3 explorer endpoint
# wagtail/admin/api/v3): the REST API's endpoints for the editor, at `api/main/` in `cms_admin_urls()` (namespace
# "cmsadmin:api"), behind the editor's login. Its pages endpoint lists every page (drafts and private ones too, not the
# root), with each page's `status`, `children`, `descendants`, `ancestors`, `translations` and `admin_display_title`,
# the types of the objects shown (`__types`), the `has_children` and `for_explorer` filters, and actions
# (`POST pages/<id>/action/<name>/`: copy, move, publish, ...). The explorer endpoint (`api/explorer/<page_id>/`) is
# the page, its translations and a page of its children for the explorer.

"The admin API's endpoints (Wagtail's `PagesAdminAPIViewSet`, `ImagesAdminAPIViewSet` and `DocumentsAdminAPIViewSet`)."
abstract type PagesAdminAPIViewSet <: PagesAPIViewSet end
abstract type ImagesAdminAPIViewSet <: ImagesAPIViewSet end
abstract type DocumentsAdminAPIViewSet <: DocumentsAPIViewSet end

"The admin API's serializer families (Wagtail's `AdminPageSerializer` and `AdminImageSerializer`)."
abstract type AdminPageSerializer <: PageSerializer end
abstract type AdminImageSerializer <: ImageSerializer end

# --- the endpoints' settings -------------------------------------------------------------------------------------------

base_serializer_class(::Type{<:PagesAdminAPIViewSet}) = AdminPageSerializer
base_serializer_class(::Type{<:ImagesAdminAPIViewSet}) = AdminImageSerializer
meta_fields(::Type{<:PagesAdminAPIViewSet}) =
    vcat(meta_fields(PagesAPIViewSet), Any["latest_revision_created_at", "status", "children", "descendants", "ancestors", "translations"])
body_fields(::Type{<:PagesAdminAPIViewSet}) = vcat(body_fields(PagesAPIViewSet), Any["admin_display_title"])
listing_default_fields(::Type{<:PagesAdminAPIViewSet}) =
    vcat(listing_default_fields(PagesAPIViewSet), Any["latest_revision_created_at", "status", "children", "admin_display_title"])
detail_only_fields(::Type{<:PagesAdminAPIViewSet}) = String[]       # (the parent is in listings too)
known_query_parameters(::Type{<:PagesAdminAPIViewSet}) = vcat(known_query_parameters(PagesAPIViewSet), ["for_explorer", "has_children"])
function filter_backends(::Type{<:PagesAdminAPIViewSet})
    base = filter_backends(PagesAPIViewSet)              # (the search last still: its results can't be filtered further)
    vcat(base[1:(end - 1)], Function[has_children_filter, for_explorer_filter], base[end:end])
end
function get_detail_default_fields(V::Type{<:PagesAdminAPIViewSet}, @nospecialize(T::Type))
    fields = invoke(get_detail_default_fields, Tuple{Type{<:PagesAPIViewSet},Type}, V, T)
    i18n_enabled() || filter!(!=("translations"), fields)
    fields
end
body_fields(::Type{<:ImagesAdminAPIViewSet}) = vcat(body_fields(ImagesAPIViewSet), Any["thumbnail"])
listing_default_fields(::Type{<:ImagesAdminAPIViewSet}) = vcat(listing_default_fields(ImagesAPIViewSet), Any["width", "height", "thumbnail"])

# --- the pages endpoint's queryset ---------------------------------------------------------------------------------------

"Every page (Wagtail's admin `get_base_queryset`): the editor sees drafts and private pages too."
function get_base_queryset(view::APIView{<:PagesAdminAPIViewSet})
    view.base_queryset === nothing || return view.base_queryset
    view.base_queryset = objects(Page)
end
"`?child_of=root` is the tree's root (Wagtail's admin `get_root_page`), not a site's."
get_root_page(view::APIView{<:PagesAdminAPIViewSet}) = get(objects(Page); depth = 1)
"The pages listed: the public endpoint's, from every page, without the root (Wagtail's admin `get_queryset`)."
function Juango.get_queryset(view::APIView{<:PagesAdminAPIViewSet})
    qs = invoke(Juango.get_queryset, Tuple{APIView{<:PagesAPIViewSet}}, view)
    exclude(qs; depth = 1)
end

"`?has_children=true` (Wagtail's `HasChildrenFilter`): the pages with children, or with `false` those without."
function has_children_filter(@nospecialize(qs), view)
    haskey(view.request.GET, "has_children") || return qs
    v = try
        parse_boolean(get(view.request.GET, "has_children", ""))
    catch e
        e isa ArgumentError || rethrow()
        throw(BadRequestError("has_children must be 'true' or 'false'"))
    end
    v ? filter(qs; numchild__gt = 0) : filter(qs; numchild = 0)
end

"""
`?for_explorer=1` with `?child_of=` (Wagtail's `ForExplorerFilter`): the children the explorer shows, through the
`construct_explorer_page_queryset` hooks, and only those the user may explore.
"""
function for_explorer_filter(@nospecialize(qs), view)
    isempty(get(view.request.GET, "for_explorer", "")) && return qs
    parent = view.filtered_by_child_of
    parent === nothing && throw(BadRequestError("filtering by for_explorer without child_of is not supported"))
    for h in get_hooks("construct_explorer_page_queryset")
        qs = h(parent, qs, view.request)
    end
    filter(qs, ids_q(explorable_pages(view.request.user)))
end

# --- the views: __types and actions ------------------------------------------------------------------------------------------

"The verbose names of the types of the objects shown (Wagtail's `get_type_info`), the response's `__types`."
function get_type_info(view::APIView)
    types = ODict{String,Any}()
    for (name, T) in view.seen_types
        m = modelmeta(T)
        types[name] = ODict{String,Any}("verbose_name" => string(m.verbose_name), "verbose_name_plural" => string(m.verbose_name_plural))
    end
    types
end
function listing_view(view::APIView{<:PagesAdminAPIViewSet})
    data = listing_data(view)
    data["__types"] = get_type_info(view)
    api_response(data)
end
function detail_view(view::APIView{<:PagesAdminAPIViewSet})
    data = detail_data(view)
    data["__types"] = get_type_info(view)
    api_response(data)
end

"""
The admin pages endpoint's URLs: the public ones and `<int:pk>/action/<str:action_name>/` ("action"), the actions
(`POST`, Wagtail's `action_view`).
"""
endpoint_urlpatterns(V::Type{<:PagesAdminAPIViewSet}, router) =
    vcat(invoke(endpoint_urlpatterns, Tuple{Type,Any}, V, router),
         Any[Juango.path("<int:pk>/action/<str:action_name>/",
                         router.view_wrapper((req; kw...) -> dispatch_api_action(V, router, req; kw...)); name = "action")])

# --- the actions (Wagtail's wagtail/admin/api/actions) -----------------------------------------------------------------------

"A field of an action's data (DRF's serializer fields, as Wagtail's action serializers use them)."
struct APIActionField
    name::String
    kind::Symbol                            # :int, :bool, :char, :choice
    required::Bool
    default::Any
    choices::Vector{String}
end
APIActionField(name, kind; required::Bool = false, default = nothing, choices = String[]) =
    APIActionField(name, kind, required, default, collect(String, choices))

const API_BOOL_TRUE = Set(["t", "T", "y", "Y", "yes", "Yes", "YES", "true", "True", "TRUE", "on", "On", "ON", "1"])
const API_BOOL_FALSE = Set(["f", "F", "n", "N", "no", "No", "NO", "false", "False", "FALSE", "off", "Off", "OFF", "0"])

"The request's data (DRF's `request.data`): a JSON body's object, else the form's fields."
function api_request_data(req)
    ct = lowercase(something(Juango.header(req, "content-type"), ""))
    if startswith(ct, "application/json")
        isempty(req.body) && return Dict{String,Any}()
        d = Juango.JSON.parse(String(copy(req.body)))
        return d isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in d) : Dict{String,Any}()
    end
    Dict{String,Any}(k => get(req.POST, k, "") for k in keys(req.POST))
end

"""
An action's data checked against its fields (DRF's `Serializer(data = ...).is_valid()`): the values (defaults filled in;
a field that isn't required and wasn't given is left out unless it has a default) and the errors by field.
"""
function validate_api_action_data(fields::Vector{APIActionField}, raw::AbstractDict)
    data = Dict{String,Any}()
    errors = ODict{String,Any}()
    for f in fields
        if !haskey(raw, f.name)
            f.required && (errors[f.name] = ["This field is required."]; continue)
            f.default === nothing || (data[f.name] = f.default)
            continue
        end
        v = raw[f.name]
        if f.kind === :bool
            if v isa Bool
                data[f.name] = v
            elseif string(v) in API_BOOL_TRUE
                data[f.name] = true
            elseif string(v) in API_BOOL_FALSE
                data[f.name] = false
            else
                errors[f.name] = ["Must be a valid boolean."]
            end
        elseif f.kind === :int
            n = v isa Integer ? Int(v) : tryparse(Int, strip(string(v)))
            n === nothing ? (errors[f.name] = ["A valid integer is required."]) : (data[f.name] = n)
        elseif f.kind === :choice
            string(v) in f.choices ? (data[f.name] = string(v)) : (errors[f.name] = ["\"$(v)\" is not a valid choice."])
        else
            s = string(v)
            isempty(strip(s)) ? (errors[f.name] = ["This field may not be blank."]) : (data[f.name] = s)
        end
    end
    data, errors
end

"""
    api_action_fields(Val(name)) -> Vector{APIActionField}
    api_action_execute(Val(name), view, page, data) -> HttpResponse

An action of the admin pages endpoint (Wagtail's `APIAction`s): its data's fields, and what it does. `api_action_names()`
lists them; add one with methods of these for `Val(:my_action)` and push its name to `API_ACTION_NAMES`.
"""
api_action_fields(::Val) = APIActionField[]
const API_ACTION_NAMES = ["convert_alias", "copy", "delete", "publish", "unpublish", "move", "copy_for_translation", "create_alias",
                          "revert_to_page_revision"]

"The response of an action: the page as the detail view shows it (Wagtail's `self.view.get_serializer(page)`)."
function api_action_page_response(view::APIView, @nospecialize(page), status::Int)
    s = view_serializer(view, typeof(get_object(view)))
    api_response(to_representation(s, page, view); status = status)
end
"A page by id, else a 404 (`get_object_or_404(Page, id = ...)`)."
function api_page_or_404(id)
    p = first(filter(objects(Page); id = id))
    p === nothing && throw(Http404("No Page matches the given query."))
    p
end

api_action_fields(::Val{:copy}) = [APIActionField("destination_page_id", :int), APIActionField("recursive", :bool; default = false),
                                   APIActionField("keep_live", :bool; default = true), APIActionField("slug", :char),
                                   APIActionField("title", :char)]
"Copy the page (Wagtail's `CopyPageAPIAction`): beside it or under `destination_page_id`, a free slug found for it."
function api_action_execute(::Val{:copy}, view, @nospecialize(page), data)
    user = view.request.user
    dest = haskey(data, "destination_page_id") ? api_page_or_404(data["destination_page_id"]) : page_parent(page)
    attrs = Dict{Symbol,Any}()
    if haskey(data, "slug")
        attrs[:slug] = data["slug"]
    else
        slug = find_available_slug(dest, page.slug)
        slug == page.slug || (attrs[:slug] = slug)
    end
    haskey(data, "title") && (attrs[:title] = data["title"])
    recursive, keep_live = data["recursive"], data["keep_live"]
    # (Wagtail's CopyPageAction.check)
    recursive && (dest.id == page.id || is_descendant_of(dest, page)) &&
        throw(BadRequestError("You cannot copy a tree branch recursively into itself"))
    can_copy_to(page_permissions(page, user), dest; recursive = recursive) ||
        throw(Juango.PermissionDenied("You do not have permission to copy this page"))
    keep_live && !can_publish_subpage(page_permissions(dest, user)) &&
        throw(Juango.PermissionDenied("You do not have permission to publish a page at the destination"))
    # (the copy's slug is checked as Page.full_clean does, when its revision is saved)
    slug = get(attrs, :slug, page.slug)
    slug_is_available(slug, dest) || throw(ValidationError(Dict(:slug => [
        "The slug '$slug' is already in use within the parent page at '$(something(page_url(specific(dest)), dest.url_path))'"])))
    new = copy_page!(page; to = dest, recursive = recursive, keep_live = keep_live, update_attrs = attrs, user = user)
    api_action_page_response(view, new, 201)
end

api_action_fields(::Val{:convert_alias}) = APIActionField[]
"Make an alias an ordinary page (Wagtail's `ConvertAliasPageAPIAction`)."
function api_action_execute(::Val{:convert_alias}, view, @nospecialize(page), data)
    page.alias_of_id === nothing && throw(BadRequestError("Page must be an alias to be converted."))
    can_edit(page_permissions(page, view.request.user)) || throw(Juango.PermissionDenied("You do not have permission to edit this page."))
    new = convert_alias!(page; user = view.request.user, skip_permission_checks = true)
    api_action_page_response(view, new, 200)
end

"Delete the page and its subtree (Wagtail's `DeletePageAPIAction`): 204."
function api_action_execute(::Val{:delete}, view, @nospecialize(page), data)
    can_delete(page_permissions(page, view.request.user)) || throw(Juango.PermissionDenied("You do not have permission to delete this page"))
    delete_page!(page; user = view.request.user)
    HttpResponse(""; status = 204)
end

"Publish the page's latest revision, or its current values (Wagtail's `PublishPageAPIAction`)."
function api_action_execute(::Val{:publish}, view, @nospecialize(page), data)
    user = view.request.user
    p = specific(page)
    rev = p.latest_revision_id === nothing ? nothing : first(filter(objects(Revision); id = p.latest_revision_id))
    if rev === nothing
        p.alias_of_id === nothing || throw(BadRequestError("page.save_revision() was called on an alias page. " *
                                                           "Revisions are not required for alias pages as they are an exact copy of another page."))
        rev = save_revision!(p; user = user)
    end
    can_publish(page_permissions(p, user)) || throw(Juango.PermissionDenied("You do not have permission to publish this page"))
    publish!(rev; user = user)
    api_action_page_response(view, specific(get(objects(Page); id = p.id)), 200)
end

api_action_fields(::Val{:unpublish}) = [APIActionField("recursive", :bool; default = false)]
"Unpublish the page, with `recursive` its live descendants too (Wagtail's `UnpublishPageAPIAction`)."
function api_action_execute(::Val{:unpublish}, view, @nospecialize(page), data)
    user = view.request.user
    can_unpublish(page_permissions(page, user)) || throw(Juango.PermissionDenied("You do not have permission to unpublish this page"))
    unpublish!(page; user = user, include_descendants = data["recursive"])
    api_action_page_response(view, page, 200)
end

const API_MOVE_POSITIONS = ["left", "right", "first-child", "last-child", "first-sibling", "last-sibling"]
api_action_fields(::Val{:move}) = [APIActionField("destination_page_id", :int; required = true),
                                   APIActionField("position", :choice; choices = API_MOVE_POSITIONS)]
"Move the page to `destination_page_id` (as its last child, or at `position`: Wagtail's `MovePageAPIAction`)."
function api_action_execute(::Val{:move}, view, @nospecialize(page), data)
    target = api_page_or_404(data["destination_page_id"])
    pos = get(data, "position", "last-child")
    parent_after = pos in ("first-child", "last-child") ? target : page_parent(target)
    can_move_to(page_permissions(page, view.request.user), parent_after) ||
        throw(Juango.PermissionDenied("You do not have permission to move the page to the target specified."))
    move_page!(page, target, pos; user = view.request.user)
    api_action_page_response(view, specific(get(objects(Page); id = page.id)), 200)
end

api_action_fields(::Val{:copy_for_translation}) = [APIActionField("locale", :char; required = true),
                                                   APIActionField("copy_parents", :bool; default = false),
                                                   APIActionField("alias", :bool; default = false),
                                                   APIActionField("recursive", :bool; default = false)]
"A translation of the page in `locale` (Wagtail's `CopyForTranslationAPIAction`): 201."
function api_action_execute(::Val{:copy_for_translation}, view, @nospecialize(page), data)
    locale = first(filter(objects(Locale); language_code = data["locale"]))
    locale === nothing && throw(Http404("No Locale matches the given query."))
    new = try
        copy_for_translation(page, locale; copy_parents = data["copy_parents"], alias = data["alias"], user = view.request.user,
                             include_subtree = data["recursive"])
    catch e
        e isa ParentNotTranslatedError || rethrow()
        throw(BadRequestError(e.msg))
    end
    api_action_page_response(view, new, 201)
end

api_action_fields(::Val{:create_alias}) = [APIActionField("destination_page_id", :int), APIActionField("recursive", :bool; default = false),
                                           APIActionField("update_slug", :char)]
"An alias of the page, beside it or under `destination_page_id` (Wagtail's `CreatePageAliasAPIAction`): 201."
function api_action_execute(::Val{:create_alias}, view, @nospecialize(page), data)
    id = get(data, "destination_page_id", nothing)
    parent = id === nothing || id == 0 ? nothing : specific(api_page_or_404(id))
    dest = parent === nothing ? page_parent(page) : parent
    recursive = data["recursive"]
    # (Wagtail's CreatePageAliasAction.check)
    recursive && (dest.id == page.id || is_descendant_of(dest, page)) &&
        throw(BadRequestError("You cannot copy a tree branch recursively into itself"))
    can_publish_subpage(page_permissions(dest, view.request.user)) ||
        throw(Juango.PermissionDenied("You do not have permission to publish a page at the destination"))
    new = create_alias!(page; recursive = recursive, parent = parent, update_slug = get(data, "update_slug", nothing), user = view.request.user,
                        skip_permission_checks = true)
    api_action_page_response(view, new, 201)
end

api_action_fields(::Val{:revert_to_page_revision}) = [APIActionField("revision_id", :int; required = true)]
"Save a revision of the page with an earlier revision's content (Wagtail's `RevertToPageRevisionAPIAction`)."
function api_action_execute(::Val{:revert_to_page_revision}, view, @nospecialize(page), data)
    rev = first(filter(page_revisions(page); id = data["revision_id"]))
    rev === nothing && throw(Http404("No Revision matches the given query."))
    page.alias_of_id === nothing ||
        throw(BadRequestError("Revisions are not required for alias pages as they are an exact copy of another page."))
    user = view.request.user
    can_edit(page_permissions(page, user)) || throw(Juango.PermissionDenied("You do not have permission to edit this page"))
    new_rev = save_revision!(revision_object(rev); previous_revision = rev, user = user, log_action = true)
    api_action_page_response(view, revision_object(new_rev), 200)
end

"""
Answer an action (Wagtail's `action_view`): POST only; the page through the endpoint's filters, the data checked
(`{field: [errors]}` with 400), the action run. `Http404` and `BadRequestError` are `{\"message\": ...}` (404, 400), a
`ValidationError` its errors by field (400), `PermissionDenied` `{\"detail\": ...}` (403).
"""
function dispatch_api_action(@nospecialize(V::Type), router, req; pk, action_name, kw...)
    view = APIView{V}(req, router, :action_view; pk = pk)
    try
        req.method == "POST" || return api_response(ODict{String,Any}("detail" => "Method \"$(req.method)\" not allowed."); status = 405)
        page = get_object(view)
        action_name in API_ACTION_NAMES || throw(Http404("unrecognised action '$action_name'"))
        a = Val(Symbol(action_name))
        data, errors = validate_api_action_data(api_action_fields(a), api_request_data(req))
        isempty(errors) || return api_response(errors; status = 400)
        api_action_execute(a, view, page, data)
    catch e
        e isa Http404 && return api_response(ODict{String,Any}("message" => e.msg); status = 404)
        e isa BadRequestError && return api_response(ODict{String,Any}("message" => e.msg); status = 400)
        e isa Juango.PermissionDenied && return api_response(ODict{String,Any}("detail" => e.msg); status = 403)
        e isa ValidationError && return api_response(ODict{String,Any}((string(k) => v for (k, v) in e.errors)...); status = 400)
        rethrow()
    end
end

# --- the serializer fields -------------------------------------------------------------------------------------------------

"The `status` meta field (Wagtail's `PageStatusField`): `{\"status\": \"live\", \"live\": true, \"has_unpublished_changes\": false}`."
struct PageStatusField <: APISerializerField end
api_get_attribute(::PageStatusField, @nospecialize(instance), name, view) = instance
api_to_representation(::PageStatusField, @nospecialize(page), view) =
    ODict{String,Any}("status" => status_string(page), "live" => page.live === true, "has_unpublished_changes" => page.has_unpublished_changes === true)

api_prefetch_field!(::PageStatusField, name, items, view) =
    (all(is_page, items) && (annotate_approved_schedule!(items); prefetch_workflow_states!(items)); nothing)

"The listing URL of the router's pages endpoint, with the base URL (Wagtail's `get_model_listing_url`)."
function api_pages_listing_url(view)
    path = get_model_listing_urlpath(view.router, Page)
    path === nothing ? "" : get_full_url(view.request, path)
end

"The `children` meta field (Wagtail's `PageChildrenField`): `{\"count\": n, \"listing_url\": \".../pages/?child_of=2\"}`."
struct PageChildrenField <: APISerializerField end
api_get_attribute(::PageChildrenField, @nospecialize(instance), name, view) = instance
api_to_representation(::PageChildrenField, @nospecialize(page), view) =
    ODict{String,Any}("count" => get(() -> count(child_of(get_base_queryset(view), page)), instance_cache(page), :_cms_api_children_count),
                      "listing_url" => api_pages_listing_url(view) * "?child_of=$(page.id)")
"The pages' children counted together: one query for their children's paths."
function api_prefetch_field!(::PageChildrenField, name, items, view)
    ps = Any[p for p in items if is_page(p) && p.id !== nothing]
    isempty(ps) && return nothing
    q = reduce(|, (Q(path__startswith = p.path, depth = p.depth + 1) for p in ps))
    counts = Dict{String,Int}()
    for path in values_list(filter(get_base_queryset(view), q), :path; flat = true)
        k = Juango.mp_parent_path(String(path))
        counts[k] = get(counts, k, 0) + 1
    end
    foreach(p -> instance_cache(p)[:_cms_api_children_count] = get(counts, p.path, 0), ps)
    nothing
end

"The `descendants` meta field (Wagtail's `PageDescendantsField`): `{\"count\": n, \"listing_url\": \".../pages/?descendant_of=2\"}`."
struct PageDescendantsField <: APISerializerField end
api_get_attribute(::PageDescendantsField, @nospecialize(instance), name, view) = instance
api_to_representation(::PageDescendantsField, @nospecialize(page), view) =
    ODict{String,Any}("count" => count(descendant_of(get_base_queryset(view), page)),
                      "listing_url" => api_pages_listing_url(view) * "?descendant_of=$(page.id)")

"The `ancestors` meta field (Wagtail's `PageAncestorsField`): the page's ancestors, from the root, each in brief."
struct PageAncestorsField <: APISerializerField end
api_get_attribute(::PageAncestorsField, @nospecialize(instance), name, view) = instance
function api_to_representation(::PageAncestorsField, @nospecialize(page), view)
    s = get_serializer_class(Page, ["id", "type", "detail_url", "html_url", "title", "admin_display_title"];
                             meta_fields = ["type", "detail_url", "html_url"], base = AdminPageSerializer)
    Any[to_representation(s, p, view) for p in order_by(ancestor_of(objects(Page), page), "path")]
end

"The `translations` meta field (Wagtail's `PageTranslationsField`): the page's translations, each in brief with its locale."
struct PageTranslationsField <: APISerializerField end
api_get_attribute(::PageTranslationsField, @nospecialize(instance), name, view) = instance
function api_to_representation(::PageTranslationsField, @nospecialize(page), view)
    s = get_serializer_class(Page, ["id", "type", "detail_url", "html_url", "locale", "title", "admin_display_title"];
                             meta_fields = ["type", "detail_url", "html_url", "locale"], base = AdminPageSerializer)
    Any[to_representation(s, p, view) for p in get_translations(page)]
end

"The `admin_display_title` field (Wagtail's `get_admin_display_title`): the title the editor shows, the specific page's."
struct AdminDisplayTitleField <: APISerializerField end
api_get_attribute(::AdminDisplayTitleField, @nospecialize(instance), name, view) = instance
api_to_representation(::AdminDisplayTitleField, @nospecialize(page), view) = admin_display_title(specific(page))
"The pages as their own types, loaded together (one query a type) for their admin display titles."
function api_prefetch_field!(::AdminDisplayTitleField, name, items, view)
    ps = Any[p for p in items if is_page(p) && p.id !== nothing && !haskey(instance_cache(p), :_cms_specific)]
    bytype = Dict{Any,Vector{Any}}()
    for p in ps
        C = specific_class(p)
        (C === nothing || C === typeof(p)) && continue
        push!(get!(bytype, C, Any[]), p)
    end
    for (C, group) in bytype
        loaded = Dict(o.id => o for o in filter(base_objects(C); id__in = [p.id for p in group]))
        for p in group
            haskey(loaded, p.id) && (instance_cache(p)[:_cms_specific] = loaded[p.id])
        end
    end
    nothing
end

"An image's `thumbnail` in the admin API (Wagtail's `AdminImageSerializer.thumbnail`): its `max-165x165` rendition."
struct AdminThumbnailField <: APISerializerField end
api_get_attribute(::AdminThumbnailField, @nospecialize(instance), name, view) = instance
api_to_representation(::AdminThumbnailField, @nospecialize(image), view) = api_to_representation(ImageRenditionField("max-165x165"), image, view)
# (a listing's thumbnails: their renditions loaded together)
api_prefetch_field!(::AdminThumbnailField, name, items, view) =
    (all(o -> o isa AbstractImage, items) && api_prefetch_renditions!(items, "max-165x165"); nothing)

function declared_api_field(::Type{<:AdminPageSerializer}, name::AbstractString)
    name == "status" && return PageStatusField()
    name == "children" && return PageChildrenField()
    name == "descendants" && return PageDescendantsField()
    name == "ancestors" && return PageAncestorsField()
    name == "translations" && return PageTranslationsField()
    name == "admin_display_title" && return AdminDisplayTitleField()
    invoke(declared_api_field, Tuple{Type{<:PageSerializer},AbstractString}, PageSerializer, name)
end
declared_api_field(::Type{<:AdminImageSerializer}, name::AbstractString) =
    name == "thumbnail" ? AdminThumbnailField() : invoke(declared_api_field, Tuple{Type{<:ImageSerializer},AbstractString}, ImageSerializer, name)

# --- the router --------------------------------------------------------------------------------------------------------------

"""
    admin_api_router() -> WagtailAPIRouter

The admin API's router (Wagtail's `admin_api`): pages, images and documents, then each `construct_admin_api` hook
called with it (`(router) -> nothing`: `register_endpoint!` endpoints of your own). Its views need the editor's login.
"""
function admin_api_router()
    r = WagtailAPIRouter("cmsadmin:api"; view_wrapper = v -> cms_view(v))
    register_endpoint!(r, "pages", PagesAdminAPIViewSet)
    register_endpoint!(r, "images", ImagesAdminAPIViewSet)
    register_endpoint!(r, "documents", DocumentsAdminAPIViewSet)
    for h in get_hooks("construct_admin_api")
        h(r)
    end
    r
end

# --- the explorer endpoint (Wagtail's admin API v3, wagtail/admin/api/v3/explorer.py) ---------------------------------------

"The explorer's page size (Wagtail's `EXPLORER_PAGE_SIZE`): the page listing's, whatever WAGTAILAPI_LIMIT_MAX is."
const ADMIN_EXPLORER_PAGE_SIZE = 50

admin_explorer_type(@nospecialize(p)) = api_type_name(something(specific_class(p), Page))
admin_explorer_simple(@nospecialize(p)) =
    ODict{String,Any}("id" => p.id, "title" => p.title, "meta" => ODict{String,Any}("type" => admin_explorer_type(p)))
function admin_explorer_page(@nospecialize(p))
    meta = ODict{String,Any}("type" => admin_explorer_type(p), "locale" => p.locale.language_code, "depth" => p.depth,
                             "status" => status_string(p), "live" => p.live === true, "has_unpublished_changes" => p.has_unpublished_changes === true,
                             "has_children" => p.numchild > 0)
    ODict{String,Any}("id" => p.id, "title" => p.title, "admin_display_title" => admin_display_title(p), "meta" => meta)
end

"A 422 for a bad query parameter (django-ninja's validation error)."
admin_explorer_invalid(loc, msg) = api_response(ODict{String,Any}("detail" => Any[ODict{String,Any}("type" => "value_error", "loc" => Any["query", loc], "msg" => msg)]);
                                                status = 422)

"""
The explorer's view of a page (Wagtail's v3 `explorer` endpoint): the page (with its parent, when the user may explore
it), its translations that have children (with i18n), and its children through the `construct_explorer_page_queryset`
hooks, `?limit=` (at most 50) from `?offset=`. A page the user may not explore is a 404.
"""
function admin_explorer_api_view(req; page_id, kw...)
    limit = tryparse(Int, get(req.GET, "limit", string(ADMIN_EXPLORER_PAGE_SIZE)))
    (limit === nothing || limit < 1 || limit > ADMIN_EXPLORER_PAGE_SIZE) &&
        return admin_explorer_invalid("limit", "Input should be greater than or equal to 1 and less than or equal to $ADMIN_EXPLORER_PAGE_SIZE")
    offset = tryparse(Int, get(req.GET, "offset", "0"))
    (offset === nothing || offset < 0) && return admin_explorer_invalid("offset", "Input should be greater than or equal to 0")
    explorable = explorable_pages(req.user)
    p = first(filter(explorable; id = page_id))
    p === nothing && return api_response(ODict{String,Any}("detail" => "Not Found"); status = 404)
    page = specific(p)
    data = admin_explorer_page(page)
    parent = page.depth == 1 ? nothing : first(parent_of(explorable, page))
    data["meta"]["parent"] = parent === nothing ? nothing : admin_explorer_simple(parent)
    translations = page.depth == 1 || !i18n_enabled() ? Any[] :
        Any[ODict{String,Any}("id" => t.id, "locale" => t.locale.language_code)
            for t in filter(translation_of(explorable, page); numchild__gt = 0)]
    children = child_of(explorable, page)
    for h in get_hooks("construct_explorer_page_queryset")
        children = h(page, children, req)
    end
    total = count(children)
    # (as their own types, one query a type, with their locales, schedules and workflows loaded together, as Wagtail's
    # get_explorer_queryset)
    kids = specific(children[(offset + 1):(offset + limit)])
    annotate_approved_schedule!(kids)
    prefetch_workflow_states!(kids)
    api_prefetch_related!(kids, :locale)
    items = Any[admin_explorer_page(c) for c in kids]
    api_response(ODict{String,Any}("page" => data, "translations" => translations,
                                   "children" => ODict{String,Any}("count" => total, "items" => items)))
end

"""
The admin API's URLs in `cms_admin_urls()`: the router's at `api/main/` (`reverse_url(\"cmsadmin:api:pages:detail\"; pk = 2)`)
and the explorer endpoint at `api/explorer/<page_id>/` (\"cmsadmin:api_explorer\").
"""
cms_admin_api_urls() = Any[
    Juango.path("api/main/", api_router_urls(admin_api_router())),
    Juango.path("api/explorer/<int:page_id>/", cms_view(admin_explorer_api_view); name = "api_explorer")]
