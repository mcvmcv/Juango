# The collections admin (Wagtail's wagtail.admin.views.collections and collection_privacy): the collection tree, adding,
# renaming, moving and deleting collections, and a collection's privacy dialog. Its URLs are the editor's
# (`cmsadmin:collections_index`, `_add`, `_edit`, `_delete`, `_set_privacy`); what a user may do comes from the
# collection-management permissions (`add_collection`, `change_collection`, `delete_collection`) their groups were given
# at a collection, as `CollectionManagementPermissionPolicy` says.

"Collections keep their siblings sorted by name (Wagtail's `Collection.node_order_by`)."
Juango.node_order_by(::Type{Collection}) = [:name]

"The collections' permission policy (Wagtail's `policy_registry.get_by_type(Collection)`)."
collection_permission_policy() = CollectionManagementPermissionPolicy(Collection)
collections_url(view; kw...) = admin_url("collections_" * view; kw...)
require_collection_permission(req, actions...) =
    user_has_any_permission(collection_permission_policy(), req.user, collect(String, actions)) || throw(Juango.PermissionDenied())
"A collection by id from a queryset (404 when it isn't there)."
function collection_in(qs, id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    c = i === nothing ? nothing : first(filter(qs; id = i))
    c === nothing && throw(Http404("No collection with id $id"))
    c
end
collections_breadcrumbs(label = nothing) = label === nothing ? Any[Dict{String,Any}("url" => "", "title" => gettext("Collections"))] :
    Any[Dict{String,Any}("url" => collections_url("index"), "title" => gettext("Collections")), Dict{String,Any}("url" => "", "title" => label)]

"The Collections item of the Settings menu (Wagtail's CollectionsMenuItem): for those who may add, change or delete some."
collections_menu_item(req) =
    MenuItem(gettext("Collections"), () -> collections_url("index"); name = "collections", icon_name = "folder-open-1", order = 700,
             is_shown = r -> user_has_any_permission(collection_permission_policy(), r.user, ["add", "change", "delete"]))

# --- describing what's in a collection (Wagtail's describe_collection_contents hooks) ------------------------------------

"A collection's descendant collections, for the delete view (Wagtail's `describe_collection_children`)."
function describe_collection_children(collection)
    n = count(filter(objects(Collection); path__startswith = collection.path, depth__gt = collection.depth))
    n == 0 && return nothing
    Dict{String,Any}("count" => n, "url" => collections_url("index"),
                     "count_text" => fmt(Juango.ngettext("%(count)s descendant collection", "%(count)s descendant collections", n), (; count = n)))
end
"A collection's images (Wagtail's images `describe_collection_docs` hook)."
function describe_collection_images(collection)
    n = count(filter(objects(get_image_model()); collection_id = collection.id))
    n == 0 && return nothing
    Dict{String,Any}("count" => n, "url" => admin_url("images_index") * "?collection_id=$(collection.id)",
                     "count_text" => fmt(Juango.ngettext("%(count)s image", "%(count)s images", n), (; count = n)))
end
"A collection's documents (Wagtail's documents `describe_collection_docs` hook)."
function describe_collection_documents(collection)
    n = count(filter(objects(get_document_model()); collection_id = collection.id))
    n == 0 && return nothing
    Dict{String,Any}("count" => n, "url" => admin_url("documents_index") * "?collection_id=$(collection.id)",
                     "count_text" => fmt(Juango.ngettext("%(count)s document", "%(count)s documents", n), (; count = n)))
end
"What the `describe_collection_contents` hooks say a collection holds (those with nothing left out)."
collection_contents(collection) =
    Any[d for d in (h(collection) for h in get_hooks("describe_collection_contents")) if d !== nothing && get(d, "count", 0) > 0]

"Register the collections admin's menu item and hooks (once): from the cms app's `ready`."
function register_collections_admin!()
    any(f -> f === collections_menu_item, get_hooks("register_settings_menu_item")) ||
        register_hook!(collections_menu_item, "register_settings_menu_item"; order = 700)
    for f in (describe_collection_children, describe_collection_images, describe_collection_documents)
        any(g -> g === f, get_hooks("describe_collection_contents")) || register_hook!(f, "describe_collection_contents")
    end
    nothing
end

# --- the form (Wagtail's CollectionForm, CollectionChoiceField and SelectWithDisabledOptions) ---------------------------

"""
    SelectWithDisabledOptions(collections; disabled = ())

A select of collections, each indented by its depth below the first one's parent, where the collections whose ids are in
`disabled` can't be chosen (Wagtail's `SelectWithDisabledOptions` with a `CollectionChoiceField`).
"""
mutable struct SelectWithDisabledOptions <: Juango.AbstractWidget
    base::Juango.Select
    collections::Vector{Any}
    disabled_values::Vector{Any}
    empty_label::Union{Nothing,String}
end
SelectWithDisabledOptions(cs; disabled = (), empty_label = nothing) =
    SelectWithDisabledOptions(Juango.Select(), Any[c for c in cs], Any[d for d in disabled], empty_label)
function Juango.render(w::SelectWithDisabledOptions, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    # (indented from one below the shallowest collection offered, as Wagtail's CollectionChoiceField)
    start = isempty(w.collections) ? 2 : minimum(c.depth for c in w.collections) + 1
    v = value isa Model ? string(value.id) : value === nothing ? "" : string(value isa AbstractVector ? first(value) : value)
    id = attrs === nothing ? "" : string(get(attrs, "id", get(attrs, :id, "")))
    io = IOBuffer()
    print(io, "<select name=\"", hesc(name), "\"", isempty(id) ? "" : " id=\"" * hesc(id) * "\"", ">")
    w.empty_label === nothing || print(io, "<option value=\"\"", isempty(v) ? " selected" : "", ">", hesc(w.empty_label), "</option>")
    for c in w.collections
        print(io, "<option value=\"", c.id, "\"", string(c.id) == v ? " selected" : "", c.id in w.disabled_values ? " disabled" : "", ">",
              indented_collection_name(c, start; html = true), "</option>")
    end
    print(io, "</select>")
    SafeString(String(take!(io)))
end

"""
    collection_form(; data = nothing, instance = nothing, parents = objects(Collection), disabled = (), with_parent = true)

The collection form (Wagtail's CollectionForm): its name and parent, one of `parents` (those in `disabled` can't be
chosen). Moving a collection under itself or one of its descendants is refused ("Please select another parent.").
"""
function collection_form(; data = nothing, instance = nothing, parents = objects(Collection), disabled = (), with_parent::Bool = true)
    fields = Pair{Symbol,Any}[:name => CharField(max_length = 255, label = gettext("Name"), widget = Juango.TextInput())]
    if with_parent
        cs = collect(order_by(parents, "path"))
        push!(fields, :parent => Juango.ModelChoiceField(parents; label = gettext("Parent"), empty_label = nothing,
            help_text = gettext("Select hierarchical position. Note: a collection cannot become a child of itself or one of its descendants."),
            widget = SelectWithDisabledOptions(cs; disabled = disabled, empty_label = instance === nothing ? "---------" : nothing)))
    end
    initial = Dict{Symbol,Any}()
    if instance !== nothing
        initial[:name] = instance.name
        p = Juango.get_parent(instance)
        p === nothing || (initial[:parent] = p.id)
    end
    Juango.Form(fields; data = data, initial = initial, name = "CollectionForm", instance = instance, clean = function (f)
        p = get(f.cleaned_data, :parent, nothing)
        (instance === nothing || p === nothing || p.id == get(f.initial, :parent, nothing)) && return
        if startswith(p.path, instance.path)
            Juango.add_error!(f, :parent, gettext("Please select another parent."))
        end
    end)
end

# --- the views --------------------------------------------------------------------------------------------------------

"""
The collection tree (Wagtail's collections Index view): the collections below the root that the user may add to,
change or delete, in tree order (siblings by name), each indented by its depth.
"""
function collections_index_view(req::Request)
    p = collection_permission_policy()
    require_collection_permission(req, "add", "change", "delete")
    qs = order_by(exclude(instances_user_has_any_permission_for(p, req.user, ["add", "change", "delete"]); depth = 1), "path")
    object_list = collect(qs)
    start = isempty(object_list) ? 2 : minimum(c.depth for c in object_list)
    rows = Any[Dict{String,Any}("pk" => c.id, "cells" => Any[SafeString("<a href=\"" * hesc(collections_url("edit"; pk = c.id)) * "\">" *
                                                                        indented_collection_name(c, start; html = true) * "</a>")])
               for c in object_list]
    add_url = user_has_permission(p, req.user, "add") ? collections_url("add") : nothing
    render_admin(req, "collections/index.html", gettext("Collections"); object_list = object_list, collections = object_list,
                 rows = rows, columns = Any[Dict{String,Any}("label" => gettext("Name"))], add_url = add_url,
                 add_label = gettext("Add a collection"), header_icon = "folder-open-1", verbose_name_plural = "collections",
                 breadcrumbs = collections_breadcrumbs())
end

"Add a collection (Wagtail's collections Create view), under a collection the user may add to."
function collections_add_view(req::Request)
    p = collection_permission_policy()
    require_collection_permission(req, "add")
    parents = instances_user_has_permission_for(p, req.user, "add")
    form = collection_form(; data = req.method == "POST" ? req.POST : nothing, parents = parents)
    if req.method == "POST"
        if Juango.is_valid(form)
            c = Juango.add_child!(form.cleaned_data[:parent], Collection(; name = form.cleaned_data[:name]))
            Juango.Messages.success!(req, fmt("Collection '%(object)s' created.", (; object = string(c))); fail_silently = true)
            return redirect_to(collections_url("index"))
        end
        Juango.Messages.error!(req, gettext("The collection could not be created due to errors."); fail_silently = true)
    end
    render_admin(req, "generic/create.html", gettext("Add collection"); form = form, panels = SafeString(image_form_html(form)),
                 action_url = collections_url("add"), header_icon = "folder-open-1",
                 breadcrumbs = collections_breadcrumbs(fmt("New: %(model_name)s", (; model_name = "Collection"))))
end

"""
Whether the user may move the collection (Wagtail's `_user_may_move_collection`): a superuser, or someone whose
collection permissions weren't given at it.
"""
function user_may_move_collection(p::CollectionManagementPermissionPolicy, user, c)
    active_superuser(user) && return true
    !any(x -> x.id == c.id, direct_collections(p, user, ["add", "change", "delete"]))
end

"""
Rename and move a collection (Wagtail's collections Edit view): the parent is offered to those who may add collections
and whose permissions weren't given at this one, from the collections they may add to (this one and those below it
disabled). The root can't be edited.
"""
function collections_edit_view(req::Request; pk)
    p = collection_permission_policy()
    require_collection_permission(req, "change")
    c = collection_in(exclude(instances_user_has_permission_for(p, req.user, "change"); depth = 1), pk)
    may_move = user_has_permission(p, req.user, "add") && user_may_move_collection(p, req.user, c)
    data = req.method == "POST" ? req.POST : nothing
    form = may_move ?
        collection_form(; data = data, instance = c, parents = instances_user_has_permission_for(p, req.user, "add"),
                        disabled = Int[x.id for x in filter(objects(Collection); path__startswith = c.path)]) :
        collection_form(; data = data, instance = c, with_parent = false)
    if req.method == "POST"
        if Juango.is_valid(form)
            atomic() do
                renamed = c.name != form.cleaned_data[:name]
                c.name = form.cleaned_data[:name]
                save!(c)
                np = get(form.cleaned_data, :parent, nothing)
                if np !== nothing && np.id != get(form.initial, :parent, nothing)
                    move_node!(c, np, "sorted-child")
                elseif renamed && (par = Juango.get_parent(c)) !== nothing
                    # (a renamed collection takes its sorted place, so its siblings stay sorted by name for the next one)
                    move_node!(c, par, "sorted-child")
                end
            end
            Juango.Messages.success!(req, fmt("Collection '%(object)s' updated.", (; object = string(c))); fail_silently = true)
            return redirect_to(collections_url("index"))
        end
        Juango.Messages.error!(req, gettext("The collection could not be saved due to errors."); fail_silently = true)
    end
    is_public = !exists(get_view_restrictions(c))
    render_admin(req, "collections/edit.html", string(c); collection = c, object = c, form = form,
                 panels = SafeString(image_form_html(form)), action_url = collections_url("edit"; pk = c.id), header_icon = "folder-open-1",
                 is_public = is_public, privacy_url = collections_url("set_privacy"; pk = c.id),
                 delete_url = user_has_permission_for_instance(p, req.user, "delete", c) ? collections_url("delete"; pk = c.id) : nothing,
                 breadcrumbs = collections_breadcrumbs(string(c)))
end

"""
Delete a collection (Wagtail's collections Delete view): one below those the user's delete permissions were given at.
A collection that holds anything (images, documents, collections: the `describe_collection_contents` hooks) can't be:
GET says what it holds, POST is refused (403).
"""
function collections_delete_view(req::Request; pk)
    p = collection_permission_policy()
    require_collection_permission(req, "delete")
    c = collection_in(exclude(instances_user_has_permission_for(p, req.user, "delete"); depth = 1), pk)
    contents = collection_contents(c)
    if req.method == "POST"
        isempty(contents) || return Juango.HttpResponseForbidden()
        name = string(c)
        Juango.delete_node!(c)
        Juango.Messages.success!(req, fmt("Collection '%(object)s' deleted.", (; object = name)); fail_silently = true)
        return redirect_to(collections_url("index"))
    end
    ctx = (; object = c, collection = c, model_name = "collection", action_url = collections_url("delete"; pk = c.id),
           cancel_url = collections_url("edit"; pk = c.id), header_icon = "folder-open-1")
    isempty(contents) || return render_admin(req, "collections/delete_not_empty.html", gettext("Delete collection");
                                             collection_contents = contents, ctx...)
    render_admin(req, "generic/confirm_delete.html", gettext("Delete collection"); ctx...)
end

"""
A collection's privacy dialog (Wagtail's collection_privacy `set_privacy`), for those who may change the collection:
GET gives the form (`{"step": "set_privacy", "html": ...}`), or, when a collection above it is private, says so and
links to it; a valid POST saves the restriction (or removes it, for "none") and answers
`{"step": "set_privacy_done", "is_public": ...}`. `WAGTAILDOCS_PRIVATE_COLLECTION_OPTIONS = Dict("SHARED_PASSWORD" =>
false)` leaves out passwords.
"""
function collections_set_privacy_view(req::Request; pk)
    c = collection_in(objects(Collection), pk)
    user_has_permission_for_instance(collection_permission_policy(), req.user, "change", c) || throw(Juango.PermissionDenied())
    rs = collect(order_by(get_view_restrictions(c), "collection__depth"))      # (the collection read only when an ancestor's)
    restriction = isempty(rs) ? nothing : rs[1]
    on_ancestor = restriction !== nothing && restriction.collection_id != c.id
    if on_ancestor
        return modal_response(req, "collection_privacy/ancestor_privacy.html",
                              Dict{String,Any}("collection_with_restriction" => restriction.collection,
                                               "edit_url" => collections_url("edit"; pk = restriction.collection_id)))
    end
    shared_password = get(get(settings, :WAGTAILDOCS_PRIVATE_COLLECTION_OPTIONS, Dict()), "SHARED_PASSWORD", true) !== false
    choices = Any[ch.first => gettext(ch.second) for ch in RESTRICTION_CHOICES if shared_password || ch.first != RESTRICTION_PASSWORD]
    form = view_restriction_form(choices; data = req.method == "POST" ? req.POST : nothing, restriction, shared_password)
    if req.method == "POST" && Juango.is_valid(form)
        t = form.cleaned_data[:restriction_type]
        if t == RESTRICTION_NONE
            restriction === nothing || delete!(restriction)
        else
            r = restriction === nothing ? CollectionViewRestriction(; collection_id = c.id) : restriction
            r.restriction_type = t
            haskey(form.cleaned_data, :password) && (r.password = something(form.cleaned_data[:password], ""))
            save!(r)
            Juango.set!(r.groups, collect(something(get(form.cleaned_data, :groups, Any[]), Any[])))
        end
        return Juango.JsonResponse(Dict{String,Any}("step" => "set_privacy_done", "is_public" => t == RESTRICTION_NONE))
    end
    ctx = Dict{String,Any}("form" => form, "object" => c, "action_url" => collections_url("set_privacy"; pk = c.id),
                           "has_password_field" => shared_password, "inherited_label" => nothing)
    modal_response(req, "shared/set_privacy.html", ctx; json_data = Dict{String,Any}("step" => "set_privacy"))
end

function cms_collection_admin_urls(v)
    Any[
        Juango.path("collections/", v(collections_index_view); name = "collections_index"),
        Juango.path("collections/add/", v(collections_add_view); name = "collections_add"),
        Juango.path("collections/<int:pk>/", v(collections_edit_view); name = "collections_edit"),
        Juango.path("collections/<int:pk>/delete/", v(collections_delete_view); name = "collections_delete"),
        Juango.path("collections/<int:pk>/privacy/", v(Juango.sensitive_post_parameters(collections_set_privacy_view)); name = "collections_set_privacy"),
    ]
end
