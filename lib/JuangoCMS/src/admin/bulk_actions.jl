# Bulk actions (Wagtail's wagtail.admin.views.bulk_action): an action done to several objects of a listing at once, chosen
# with the listing's checkboxes. `cmsadmin:wagtail_bulk_action` (`bulk/<app_label>/<model_name>/<action>/?id=1&id=2&next=...`)
# asks to confirm (a GET, listing the objects the user may and may not act on), then acts (a POST) and goes back to `next`.
# `?id=all` takes every object of the listing (`childOf`, `q`: the explorer's parent page and search).
#
# The actions: pages' delete, move, publish and unpublish; images' and documents' delete, add tags and add to collection;
# snippets' delete. Others come from the `register_bulk_action` hook, whose values are `BulkAction`s:
#
#     register_hook!(BulkAction("disable"; display_name = "Disable", aria_label = "Disable selected snippets",
#                               models = [MySnippet], execute = (v, objs) -> (foreach(disable!, objs); (length(objs), 0)),
#                               success_message = (v, n, _) -> "$n snippets disabled"), "register_bulk_action")
#
# The `before_bulk_action` and `after_bulk_action` hooks get `(req, action_type, objects, view)`; a response answers in the
# action's place.

"""
    BulkAction(action_type; display_name, aria_label, models, execute, kw...)

A bulk action (Wagtail's `BulkAction` class). `models`: the model types it acts on (or a function giving them). Its
behaviour is given by functions of the running action (a `BulkActionView`: `v.request`, `v.model`, `v.cleaned` the form's
data, `v.next_url`, `v.state`):

- `execute(v, objects) -> (num_parent_objects, num_child_objects)` does it (in a transaction);
- `check_perm(v, obj)`: whether the user may act on an object (the others are listed as without access);
- `success_message(v, num_parents, num_children)`: the message after it (nothing: none);
- `object_context(v, obj)`: what the confirmation template has of each object (`Dict("item" => obj)` by default);
- `context!(v, ctx)`: more of the template's context;
- `form(v, data) -> (cleaned, errors)`: the confirmation form's fields (Wagtail's `form_class`; none by default);
- `queryset(v, ids)`: the objects of the keys (a 404 when there are none);
- `all_objects(v, parent_id)`: the keys `?id=all` means (the listing's);
- `actionable(v, objects, extras) -> (objects, extras)`: a further split, after the permission check (move's);
- `prepare(v, objects, extras)`: a response instead of acting, or nothing;
- `post(v)`: a response for a POST instead of acting, or nothing (deleting pages' typed confirmation);
- `before(v)`, `after(v)`: responses before the confirmation or acting, and after acting (snippets' delete hooks).
"""
struct BulkAction
    action_type::String
    display_name::String
    aria_label::String
    models::Any
    template_name::String
    action_priority::Int
    classes::Vector{String}
    check_perm::Any
    execute::Any
    success_message::Any
    object_context::Any
    context!::Any
    form::Any
    queryset::Any
    all_objects::Any
    actionable::Any
    prepare::Any
    post::Any
    before::Any
    after::Any
end
function BulkAction(action_type::AbstractString; display_name, aria_label, models, execute,
                    template_name = "cms/admin/bulk_actions/confirmation/base.html", action_priority::Integer = 100,
                    classes = String[], check_perm = (v, obj) -> true, success_message = (v, np, nc) -> nothing,
                    object_context = (v, obj) -> Dict{String,Any}("item" => obj), context! = (v, ctx) -> nothing,
                    form = (v, data) -> (Dict{String,Any}(), Dict{String,Vector{String}}()), queryset = default_bulk_queryset,
                    all_objects = (v, parent_id) -> collect(values_list(objects(v.model), :pk; flat = true)),
                    actionable = (v, objs, extras) -> (objs, extras), prepare = (v, objs, extras) -> nothing, post = v -> nothing,
                    before = v -> nothing, after = v -> nothing)
    BulkAction(String(action_type), String(display_name), String(aria_label), models, String(template_name), Int(action_priority),
               String[string(c) for c in classes], check_perm, execute, success_message, object_context, context!, form, queryset,
               all_objects, actionable, prepare, post, before, after)
end
bulk_action_models(a::BulkAction) = a.models isa Function ? a.models() : a.models

"A bulk action as it runs on a request (Wagtail's BulkAction view instance)."
mutable struct BulkActionView
    action::BulkAction
    request::Any
    model::Any
    next_url::String
    cleaned::Union{Nothing,Dict{String,Any}}
    errors::Dict{String,Vector{String}}
    actionable_objects::Vector{Any}
    state::Dict{Symbol,Any}
end

"The actions JuangoCMS defines (pages', images', documents', snippets'), made once the editor's code is loaded."
const BUILTIN_BULK_ACTIONS = BulkAction[]

"Every bulk action: JuangoCMS's and the `register_bulk_action` hooks'."
all_bulk_actions() = BulkAction[BUILTIN_BULK_ACTIONS..., (a for a in get_hooks("register_bulk_action") if a isa BulkAction)...]

"The bulk actions of a model, by priority (Wagtail's `bulk_action_registry.get_bulk_actions_for_model`): one per action type, the hooks' winning."
function bulk_actions_for_model(@nospecialize(T))
    byname = Dict{String,BulkAction}()
    for a in all_bulk_actions()
        any(M -> M === T, bulk_action_models(a)) && (byname[a.action_type] = a)
    end
    sort!(collect(values(byname)); by = a -> (a.action_priority, a.action_type))
end
"The model of a bulk action's URL (`app_label`, `model_name`), or nothing."
function bulk_action_model(app_label, model_name)
    for T in all_models()
        m = modelmeta(T)
        (m.app == app_label && lowercase(string(nameof(T))) == lowercase(model_name) && isconcretetype(T)) && return T
    end
    nothing
end
bulk_url(@nospecialize(T), action_type) =
    admin_url("wagtail_bulk_action"; app_label = modelmeta(T).app, model_name = lowercase(string(nameof(T))), action = action_type)

"""
The buttons of a listing's bulk actions footer (Wagtail's `bulk_action_choices`): each action's `url` (without `next`, which
the footer's form adds), label and aria label, for the user's listing of `T`.
"""
bulk_action_buttons(@nospecialize(T)) =
    Any[Dict{String,Any}("url" => bulk_url(T, a.action_type), "display_name" => a.display_name, "aria_label" => a.aria_label,
                         "classes" => join(a.classes, " "), "action_type" => a.action_type) for a in bulk_actions_for_model(T)]

"The keys of the request (`?id=` several times; `all`: the listing's)."
function bulk_object_ids(v::BulkActionView)
    ids = Juango.getlist(v.request.GET, "id")
    "all" in ids && return collect(Any, v.action.all_objects(v, get(v.request.GET, "childOf", nothing)))
    Any[k for k in (Juango.parse_pk(v.model, s) for s in ids) if k !== nothing]
end
"The objects of the keys (Wagtail's `get_list_or_404(model, pk__in = ...)`)."
function default_bulk_queryset(v::BulkActionView, ids)
    objs = isempty(ids) ? Any[] : collect(filter(objects(v.model); pk__in = collect(ids)))
    isempty(objs) && throw(Http404("No $(modelmeta(v.model).verbose_name) found"))
    objs
end

"The objects the user may act on, and the others (`items_with_no_access`, and the action's own lists), as Wagtail's `get_actionable_objects`."
function get_actionable_objects(v::BulkActionView)
    haskey(v.state, :actionable) && return v.state[:actionable]
    objs, no_access = Any[], Any[]
    for o in v.action.queryset(v, bulk_object_ids(v))
        push!(v.action.check_perm(v, o) === true ? objs : no_access, o)
    end
    r = v.action.actionable(v, objs, Dict{String,Any}("items_with_no_access" => no_access))
    v.state[:actionable] = r
    r
end

"The confirmation page's context (Wagtail's `get_context_data`)."
function bulk_context(v::BulkActionView)
    items, extras = get_actionable_objects(v)
    req = v.request
    ctx = Dict{String,Any}("items" => Any[v.action.object_context(v, o) for o in items], "next" => v.next_url,
                           "submit_url" => req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
                           "model_opts" => modelmeta(v.model), "form_errors" => v.errors, "cleaned" => something(v.cleaned, Dict{String,Any}()),
                           "action_type" => v.action.action_type)
    merge!(ctx, extras)
    v.action.context!(v, ctx)
    ctx
end
function render_bulk(v::BulkActionView; status = 200, kw...)
    ctx = bulk_context(v)        # (first: the action's context! sets the title)
    render(v.request, v.action.template_name,
           merge!(admin_context(v.request, get(v.state, :title, v.action.display_name)), ctx, Dict{String,Any}(string(k) => x for (k, x) in kw));
           status = status)
end

"""
`bulk/<app_label>/<model_name>/<action>/`: a bulk action (Wagtail's dispatcher and BulkAction view): a GET asks to confirm,
a POST acts and goes to `next` (the listing).
"""
function bulk_action_view(req::Request; app_label, model_name, action)
    T = bulk_action_model(app_label, model_name)
    T === nothing && throw(Http404("No model $app_label.$model_name"))
    a = findfirst(x -> x.action_type == action, bulk_actions_for_model(T))
    a === nothing && throw(Http404("No bulk action $action for $app_label.$model_name"))
    act = bulk_actions_for_model(T)[a]
    v = BulkActionView(act, req, T, something(next_url(req), req.path), nothing, Dict{String,Vector{String}}(), Any[], Dict{Symbol,Any}())
    r = act.before(v)
    r === nothing || return r
    req.method == "POST" || return render_bulk(v)
    r = act.post(v)
    r === nothing || return r
    cleaned, errors = act.form(v, req.POST)
    if !isempty(errors)
        v.errors = errors
        return render_bulk(v)
    end
    v.cleaned = cleaned
    delete!(v.state, :actionable)            # (with the form's data: move splits by its destination)
    objs, extras = get_actionable_objects(v)
    v.actionable_objects = objs
    r = act.prepare(v, objs, extras)
    r === nothing || return r
    resp = atomic() do
        for h in get_hooks("before_bulk_action")
            x = h(req, act.action_type, objs, v)
            x isa HttpResponse && return x
        end
        np, nc = act.execute(v, objs)
        for h in get_hooks("after_bulk_action")
            x = h(req, act.action_type, objs, v)
            x isa HttpResponse && return x
        end
        msg = act.success_message(v, np, nc)
        msg === nothing || Juango.Messages.success!(req, msg; fail_silently = true)
        nothing
    end
    resp === nothing || return resp
    r = act.after(v)
    r === nothing || return r
    redirect_to(v.next_url)
end

"`n` with a word in its singular or plural (Wagtail's `ngettext`)."
nplural(n, one, many) = fmt(n == 1 ? one : many, (; n))

# --- pages' bulk actions (Wagtail's wagtail.admin.views.pages.bulk_actions) ---------------------------------------------

"The pages `?id=all` means (Wagtail's PageBulkAction): the children of `childOf`, its descendants when searching (`q`)."
function page_bulk_all_objects(v::BulkActionView, parent_id)
    pages = objects(Page)
    q = strip(get(v.request.GET, "q", ""))
    if parent_id !== nothing
        parent = admin_page(parent_id)
        pages = isempty(q) ? child_of(pages, parent) : descendant_of(pages, parent)
    end
    isempty(q) || (pages = first(page_filter_search(q, pages)))
    collect(values_list(pages, :pk; flat = true))
end
page_bulk_object_context(v, p) = Dict{String,Any}("item" => specific(p), "title" => admin_display_title(specific(p)), "edit_url" => admin_url("edit"; page_id = p.id))
page_no_access(v, pages) = Any[Dict{String,Any}("item" => p, "title" => admin_display_title(specific(p)), "edit_url" => admin_url("edit"; page_id = p.id),
                                                "can_edit" => can_edit(page_permissions(specific(p), v.request.user))) for p in pages]
function page_bulk_context!(v, ctx)
    ctx["items_with_no_access"] = page_no_access(v, ctx["items_with_no_access"])
    nothing
end
page_parent_text(n) = nplural(n, "%(n)s page", "%(n)s pages")
page_child_text(n) = nplural(n, "%(n)s child page", "%(n)s child pages")
"The pages' include_descendants checkbox (Wagtail's DefaultPageForm)."
page_bulk_form(v, data) = (Dict{String,Any}("include_descendants" => post_bool(get(data, "include_descendants", ""))), Dict{String,Vector{String}}())
"A page bulk action (Wagtail's PageBulkAction)."
page_bulk_action(action_type; context! = (v, ctx) -> nothing, kw...) =
    BulkAction(action_type; models = () -> Any[Page], all_objects = page_bulk_all_objects, object_context = page_bulk_object_context,
               form = page_bulk_form, context! = (v, ctx) -> (page_bulk_context!(v, ctx); context!(v, ctx)),
               queryset = (v, ids) -> Any[specific(p) for p in default_bulk_queryset(v, ids)], kw...)

function page_bulk_delete_context!(v, ctx)
    total = length(ctx["items"]) + sum((i["descendant_count"] for i in ctx["items"]); init = 0)
    ctx["wagtail_site_name"] = get(settings, :WAGTAIL_SITE_NAME, "wagtail")
    ctx["total_page_count"] = total
    ctx["type_to_confirm_before_delete"] = total >= get(settings, :WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT, 10)
    v.state[:title] = nplural(length(ctx["items"]), "Delete %(n)s page", "Delete %(n)s pages")
    nothing
end
"Deleting many pages asks for the site's name (Wagtail's `type_to_delete_confirmation`): a wrong one shows the page again."
function page_bulk_delete_post(v)
    typed = get(v.request.POST, "confirm_site_name", nothing)
    site_name = get(settings, :WAGTAIL_SITE_NAME, nothing)
    (typed === nothing || site_name === nothing || typed == string(site_name)) && return nothing
    Juango.Messages.error!(v.request, fmt("Please type '%(site_name)s' to confirm.", (; site_name)); fail_silently = true)
    render_bulk(v)
end
function page_bulk_delete!(v, pages)
    np = nc = 0
    for p in pages
        np += 1
        nc += count(get_descendants(p))
        delete_page!(p; user = v.request.user)
    end
    np, nc
end
page_bulk_delete_message(v, np, nc) =
    nc > 0 ? fmt("%(parent_pages)s and %(child_pages)s have been deleted", (; parent_pages = page_parent_text(np), child_pages = page_child_text(nc))) :
             nplural(np, "%(n)s page has been deleted", "%(n)s pages have been deleted")

function page_bulk_move_form(v, data)
    dest = chosen_page(get(data, "chooser", nothing))
    dest === nothing && return (Dict{String,Any}(), Dict{String,Vector{String}}("chooser" => [gettext("This field is required.")]))
    (Dict{String,Any}("chooser" => dest), Dict{String,Vector{String}}())
end
function page_bulk_move_actionable(v, pages, extras)
    targets = isempty(pages) ? Set{Any}() : Set{Any}(allowed_parent_page_models(typeof(pages[1])))
    for p in pages
        intersect!(targets, Set{Any}(allowed_parent_page_models(typeof(p))))
    end
    v.state[:target_parent_models] = targets
    v.state[:pages_to_move] = Any[p.id for p in pages]
    if v.cleaned === nothing
        isempty(targets) && !isempty(pages) && return (Any[], merge(extras, Dict{String,Any}("pages_without_common_parent_page" => page_no_access(v, pages))))
        return pages, extras
    end
    dest = v.cleaned["chooser"]
    ok, no_dest, dup = Any[], Any[], Any[]
    for p in pages
        if !can_move_to(page_permissions(p, v.request.user), dest)
            push!(no_dest, p)
        elseif !slug_is_available(p.slug, dest, p)
            push!(dup, p)
        else
            push!(ok, p)
        end
    end
    ok, merge(extras, Dict{String,Any}("pages_without_destination_access" => page_no_access(v, no_dest), "pages_with_duplicate_slugs" => page_no_access(v, dup)))
end
function page_bulk_move_prepare(v, pages, extras)
    (isempty(get(extras, "pages_without_destination_access", Any[])) && isempty(get(extras, "pages_with_duplicate_slugs", Any[]))) && return nothing
    render_bulk(v; destination = v.cleaned["chooser"])
end
function page_bulk_move_context!(v, ctx)
    targets = get(v.state, :target_parent_models, Set{Any}())
    dest = get(ctx, "destination", v.cleaned === nothing ? nothing : get(v.cleaned, "chooser", nothing))
    ctx["destination"] = dest
    dt = dest === nothing ? "" : string(dest.title)
    ctx["no_dest_one"] = fmt("The following page cannot be moved to %(dest_title)s", (; dest_title = dt))
    ctx["no_dest_many"] = fmt("The following pages cannot be moved to %(dest_title)s", (; dest_title = dt))
    ctx["chooser"] = SafeString(chooser_html("page", "chooser", dest, gettext("Select a new parent page");
                                             target = join(model_label.(collect(targets)), ",")) * "<input type=\"hidden\" data-can-choose-root=\"1\">")
    for k in ("pages_without_destination_access", "pages_with_duplicate_slugs", "pages_without_common_parent_page")
        haskey(ctx, k) || (ctx[k] = Any[])
    end
    v.state[:title] = nplural(length(ctx["items"]), "Move %(n)s page", "Move %(n)s pages")
    nothing
end
function page_bulk_move!(v, pages)
    dest = v.cleaned["chooser"]
    n = 0
    for p in pages
        move_page!(p, dest, "last-child"; user = v.request.user)
        n += 1
    end
    n, 0
end

function page_bulk_publish!(v, pages)
    user = v.request.user
    np = nc = 0
    for p in pages
        rev = p.latest_revision_id === nothing ? save_revision!(p; user = user) : get(objects(Revision); id = p.latest_revision_id)
        publish!(rev; user = user)
        np += 1
        if v.cleaned["include_descendants"]
            for d in specific(not_live(get_descendants(p)))
                can_publish(page_permissions(d, user)) || continue
                drev = d.latest_revision_id === nothing ? save_revision!(d; user = user) : get(objects(Revision); id = d.latest_revision_id)
                publish!(drev; user = user)
                nc += 1
            end
        end
    end
    np, nc
end
page_bulk_publish_message(v, np, nc) =
    (v.cleaned["include_descendants"] && nc > 0) ?
        fmt("%(parent_pages)s and %(child_pages)s have been published", (; parent_pages = page_parent_text(np), child_pages = page_child_text(nc))) :
        nplural(np, "%(n)s page has been published", "%(n)s pages have been published")
function page_bulk_unpublish!(v, pages)
    user = v.request.user
    np = nc = 0
    for p in pages
        unpublish!(p; user = user)
        np += 1
        if v.cleaned["include_descendants"]
            for d in specific(live(get_descendants(p)))
                can_unpublish(page_permissions(d, user)) || continue
                unpublish!(d)
                nc += 1
            end
        end
    end
    np, nc
end
page_bulk_unpublish_message(v, np, nc) =
    (v.cleaned["include_descendants"] && nc > 0) ?
        fmt("%(parent_pages)s and %(child_pages)s have been unpublished", (; parent_pages = page_parent_text(np), child_pages = page_child_text(nc))) :
        nplural(np, "%(n)s page has been unpublished", "%(n)s pages have been unpublished")

const PAGE_BULK_TEMPLATES = "cms/admin/pages/bulk_actions/"
function page_bulk_actions()
    BulkAction[
        page_bulk_action("move"; display_name = gettext("Move"), aria_label = gettext("Move selected pages"),
                         template_name = PAGE_BULK_TEMPLATES * "confirm_bulk_move.html", action_priority = 10,
                         check_perm = (v, p) -> can_move(page_permissions(p, v.request.user)), form = page_bulk_move_form,
                         actionable = page_bulk_move_actionable, prepare = page_bulk_move_prepare, context! = page_bulk_move_context!,
                         object_context = (v, p) -> merge!(page_bulk_object_context(v, p), Dict{String,Any}("child_pages" => count(get_descendants(p)))),
                         execute = page_bulk_move!, success_message = (v, np, nc) -> nplural(np, "%(n)s page has been moved", "%(n)s pages have been moved")),
        page_bulk_action("delete"; display_name = gettext("Delete"), aria_label = gettext("Delete selected pages"),
                         template_name = PAGE_BULK_TEMPLATES * "confirm_bulk_delete.html", action_priority = 30, classes = ["serious"],
                         check_perm = (v, p) -> can_delete(page_permissions(p, v.request.user)),
                         object_context = (v, p) -> merge!(page_bulk_object_context(v, p), Dict{String,Any}("descendant_count" => count(get_descendants(p)))),
                         context! = page_bulk_delete_context!, post = page_bulk_delete_post, execute = page_bulk_delete!,
                         success_message = page_bulk_delete_message),
        page_bulk_action("publish"; display_name = gettext("Publish"), aria_label = gettext("Publish selected pages"),
                         template_name = PAGE_BULK_TEMPLATES * "confirm_bulk_publish.html", action_priority = 40,
                         check_perm = (v, p) -> can_publish(page_permissions(p, v.request.user)),
                         object_context = (v, p) -> merge!(page_bulk_object_context(v, p), Dict{String,Any}("draft_descendant_count" => count(not_live(get_descendants(p))))),
                         context! = (v, ctx) -> (ctx["has_draft_descendants"] = any(i -> i["draft_descendant_count"] > 0, ctx["items"]);
                                                 v.state[:title] = nplural(length(ctx["items"]), "Publish %(n)s page", "Publish %(n)s pages"); nothing),
                         execute = page_bulk_publish!, success_message = page_bulk_publish_message),
        page_bulk_action("unpublish"; display_name = gettext("Unpublish"), aria_label = gettext("Unpublish selected pages"),
                         template_name = PAGE_BULK_TEMPLATES * "confirm_bulk_unpublish.html", action_priority = 50,
                         check_perm = (v, p) -> can_unpublish(page_permissions(p, v.request.user)),
                         object_context = (v, p) -> merge!(page_bulk_object_context(v, p), Dict{String,Any}("live_descendant_count" => count(live(get_descendants(p))))),
                         context! = (v, ctx) -> (ctx["has_live_descendants"] = any(i -> i["live_descendant_count"] > 0, ctx["items"]);
                                                 v.state[:title] = nplural(length(ctx["items"]), "Unpublish %(n)s page", "Unpublish %(n)s pages"); nothing),
                         execute = page_bulk_unpublish!, success_message = page_bulk_unpublish_message),
    ]
end

# --- images' and documents' bulk actions (Wagtail's images and documents views.bulk_actions) --------------------------------

"A collection-permissioned model's bulk actions (images, documents): delete, add tags, add to collection."
function collection_bulk_actions(model_fn, policy_fn, noun::AbstractString, nouns::AbstractString, template_dir::AbstractString)
    policy(v) = policy_fn()
    can(v, o, action) = user_has_permission_for_instance(policy(v), v.request.user, action, o)
    function all_objects(v, parent_id)
        qs = instances_user_has_permission_for(policy(v), v.request.user, "change")
        cid = parent_id === nothing ? nothing : tryparse(Int, string(parent_id))
        cid === nothing || (qs = filter(qs; collection_id = cid))
        q = strip(get(v.request.GET, "q", ""))
        isempty(q) || (qs = search_filter(qs, q))
        collect(values_list(qs, :pk; flat = true))
    end
    function context!(v, ctx)
        ctx["items_with_no_access"] = Any[Dict{String,Any}("item" => o, "can_edit" => can(v, o, "change"),
                                                           "edit_url" => admin_url(template_dir == "images" ? "images_edit" : "documents_edit"; Symbol(noun * "_id") => o.pk))
                                          for o in ctx["items_with_no_access"]]
        nothing
    end
    edit_url(o) = admin_url(template_dir == "images" ? "images_edit" : "documents_edit"; Symbol(noun * "_id") => o.pk)
    object_context(v, o) = Dict{String,Any}("item" => o, "edit_url" => edit_url(o))
    function tag_form(v, data)
        tags = strip(get(data, "tags", ""))
        isempty(tags) && return (Dict{String,Any}(), Dict{String,Vector{String}}("tags" => [gettext("This field is required.")]))
        (Dict{String,Any}("tags" => String[strip(t) for t in split(tags, ',') if !isempty(strip(t))]), Dict{String,Vector{String}}())
    end
    collections(v) = collect(order_by(collections_user_has_permission_for(policy(v), v.request.user, "add"), "path"))
    function collection_form(v, data)
        cid = tryparse(Int, strip(get(data, "collection", "")))
        cs = collections(v)
        c = cid === nothing ? nothing : findfirst(x -> x.id == cid, cs)
        c === nothing && return (Dict{String,Any}(), Dict{String,Vector{String}}("collection" => [cid === nothing ? gettext("This field is required.") :
                                                                                                  gettext("Select a valid choice. That choice is not one of the available choices.")]))
        (Dict{String,Any}("collection" => cs[c]), Dict{String,Vector{String}}())
    end
    base(action_type; kw...) = BulkAction(action_type; models = () -> Any[model_fn()], all_objects, object_context,
                                          context! = (v, ctx) -> (context!(v, ctx); nothing), kw...)
    BulkAction[
        base("add_tags"; display_name = gettext("Tag"), aria_label = gettext("Add tags to the selected $nouns"),
             template_name = "cms/admin/$template_dir/bulk_actions/confirm_bulk_add_tags.html", action_priority = 20,
             check_perm = (v, o) -> can(v, o, "change"), form = tag_form,
             execute = (v, objs) -> (foreach(o -> Juango.add_tags!(o, v.cleaned["tags"]...), objs); (length(objs), 0)),
             success_message = (v, np, nc) -> nplural(np, "New tags have been added to %(n)s $noun", "New tags have been added to %(n)s $nouns")),
        base("add_to_collection"; display_name = gettext("Add to collection"), aria_label = gettext("Add selected $nouns to collection"),
             template_name = "cms/admin/$template_dir/bulk_actions/confirm_bulk_add_to_collection.html", action_priority = 30,
             check_perm = (v, o) -> can(v, o, "change"), form = collection_form,
             context! = (v, ctx) -> (context!(v, ctx); ctx["collections"] = Any[Dict{String,Any}("id" => c.id, "label" => SafeString(indented_collection_name(c; html = true))) for c in collections(v)]; nothing),
             execute = (v, objs) -> (update!(filter(objects(model_fn()); pk__in = Any[o.pk for o in objs]); collection_id = v.cleaned["collection"].id), 0),
             success_message = (v, np, nc) -> fmt(np == 1 ? "%(n)s $noun has been added to %(collection)s" : "%(n)s $nouns have been added to %(collection)s",
                                                 (; n = np, collection = v.cleaned["collection"].name))),
        base("delete"; display_name = gettext("Delete"), aria_label = gettext("Delete selected $nouns"),
             template_name = "cms/admin/$template_dir/bulk_actions/confirm_bulk_delete.html", action_priority = 100, classes = ["serious"],
             check_perm = (v, o) -> can(v, o, "delete"),
             # (an object with a protected reference to it can't be deleted: usage.jl, as the delete view)
             prepare = (v, objs, extras) -> any(o -> get_grouped_references_to(o).is_protected, objs) ? throw(Juango.PermissionDenied()) : nothing,
             execute = (v, objs) -> (n = length(objs); foreach(Juango.delete!, objs); (n, 0)),
             success_message = (v, np, nc) -> nplural(np, "%(n)s $noun has been deleted", "%(n)s $nouns have been deleted")),
    ]
end

# --- snippets' bulk delete (Wagtail's snippets DeleteBulkAction) ------------------------------------------------------------

function snippet_bulk_delete()
    vs(v) = SNIPPET_VIEWSETS[v.model]
    BulkAction("delete"; display_name = gettext("Delete"), aria_label = gettext("Delete selected snippets"), models = () -> Any[SNIPPET_MODELS...],
               template_name = "cms/admin/snippets/bulk_actions/confirm_bulk_delete.html", action_priority = 30, classes = ["serious"],
               check_perm = (v, o) -> user_has_permission_for_instance(vs(v).permission_policy, v.request.user, "delete", o),
               queryset = (v, ids) -> isempty(ids) ? Any[] : collect(filter(viewset_queryset(vs(v), v.request); pk__in = collect(ids))),
               all_objects = (v, parent_id) -> collect(values_list(viewset_queryset(vs(v), v.request), :pk; flat = true)),
               object_context = function (v, o)
                   u = usage_summary(o, viewset_url(vs(v), "usage", o))       # (usage.jl: as Wagtail's ReferenceIndexMixin)
                   Dict{String,Any}("item" => o, "object" => o, "title" => latest_str(o), "edit_url" => viewset_url(vs(v), "edit", o),
                                    "usage_url" => u.usage_url, "usage_count" => u.usage_count, "is_protected" => u.is_protected,
                                    "usage_model_name" => u.usage_model_name)
               end,
               context! = function (v, ctx)
                   s = vs(v)
                   items = ctx["items"]
                   ctx["items_with_no_access"] = Any[Dict{String,Any}("item" => o, "object" => o, "title" => latest_str(o)) for o in ctx["items_with_no_access"]]
                   all_ = vcat(Any[i["item"] for i in items], Any[i["item"] for i in ctx["items_with_no_access"]])
                   ctx["is_protected"] = any(i -> get(i, "is_protected", false) === true, items)
                   v.state[:title] = length(all_) == 1 ? fmt("Delete %(model_name)s - %(object)s", (; model_name = viewset_model_name(s), object = latest_str(all_[1]))) :
                                                         fmt("Delete %(model_name)s", (; model_name = viewset_plural(s)))
                   merge!(ctx, Dict{String,Any}("header_icon" => s.icon, "model" => v.model, "model_name" => viewset_model_name(s),
                                                "model_name_plural" => viewset_plural(s), "action_url" => ctx["submit_url"],
                                                "breadcrumbs" => viewset_breadcrumbs(s, gettext("Delete"))))
                   nothing
               end,
               # (the snippets' delete hooks, which they had before bulk actions: before at the start, after once deleted)
               before = v -> run_vs_hook(vs(v), "before_delete", v.request, first(get_actionable_objects(v))),
               after = v -> run_vs_hook(vs(v), "after_delete", v.request, v.actionable_objects),
               # (none the user may delete, or one with a protected reference to it: refused)
               prepare = (v, objs, extras) -> ((isempty(objs) && !isempty(extras["items_with_no_access"])) ||
                                               any(o -> usage_summary(o, viewset_url(vs(v), "usage", o)).is_protected, objs)) ?
                                              throw(Juango.PermissionDenied()) : nothing,
               execute = function (v, objs)
                   for o in objs     # (each logged before it goes)
                       log_action(o, "wagtail.delete"; user = v.request.user, deleted = true)
                   end
                   # (as a queryset, as Wagtail's: the instances the after hooks get keep their keys)
                   isempty(objs) || Juango.delete!(filter(objects(v.model); pk__in = Any[o.pk for o in objs]))
                   length(objs), 0
               end,
               success_message = (v, np, nc) -> np == 0 ? nothing :
                   np == 1 ? fmt("%(model_name)s '%(object)s' deleted.", (; model_name = viewset_title_name(vs(v)), object = latest_str(v.actionable_objects[1]))) :
                             fmt("%(count)s %(model_name)s deleted.", (; count = np, model_name = viewset_plural(vs(v)))))
end

function init_bulk_actions!()
    empty!(BUILTIN_BULK_ACTIONS)
    append!(BUILTIN_BULK_ACTIONS, page_bulk_actions())
    append!(BUILTIN_BULK_ACTIONS, collection_bulk_actions(get_image_model, image_permission_policy, "image", "images", "images"))
    append!(BUILTIN_BULK_ACTIONS, collection_bulk_actions(get_document_model, document_permission_policy, "document", "documents", "documents"))
    push!(BUILTIN_BULK_ACTIONS, snippet_bulk_delete())
    append!(BUILTIN_BULK_ACTIONS, user_bulk_actions())             # (users.jl)
    nothing
end

cms_bulk_action_urls(v) = Any[Juango.path("bulk/<str:app_label>/<str:model_name>/<str:action>/", v(bulk_action_view); name = "wagtail_bulk_action")]
