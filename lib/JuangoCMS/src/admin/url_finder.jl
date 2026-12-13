# The admin URL finder (Wagtail's wagtail.admin.admin_url_finder): an object's edit URL in the editor, for a user who may
# edit it.
#
#     finder = AdminURLFinder(req.user)
#     get_edit_url(finder, page)          # "/admin/pages/3/edit/"
#     get_edit_url(finder, image)         # "/admin/images/7/", or nothing when the user may not change it
#     register_admin_url_finder(Sprocket, ModelAdminURLFinder(s -> reverse_url("sprockets:edit"; pk = s.pk)))
#
# Pages, images, documents, collections, the models of registered viewsets (snippets included), settings, redirects, locales,
# workflows and tasks have finders of their own.

"""
    ModelAdminURLFinder(construct_edit_url; policy = nothing)

A model's edit URLs (Wagtail's ModelAdminURLFinder): `construct_edit_url(obj)` gives an object's URL, whether or not
the user may use it; with a `policy` (a permission policy, or a function of the object giving one) the URL is only given
to users with the "change" permission for the object.
"""
struct ModelAdminURLFinder
    construct_edit_url::Any
    policy::Any
end
ModelAdminURLFinder(construct_edit_url; policy = nothing) = ModelAdminURLFinder(construct_edit_url, policy)
function admin_url_finder_edit_url(f::ModelAdminURLFinder, user, @nospecialize(obj))
    p = f.policy isa Function ? f.policy(obj) : f.policy
    if user !== nothing && p !== nothing && !user_has_permission_for_instance(p, user, "change", obj)
        return nothing
    end
    f.construct_edit_url(obj)
end
"A page's edit URL, for users who may edit it (Wagtail's PageAdminURLFinder)."
struct PageAdminURLFinder end
admin_url_finder_edit_url(::PageAdminURLFinder, user, @nospecialize(obj)) =
    user !== nothing && !can_edit(page_permissions(specific_or_self(obj), user)) ? nothing : admin_url("edit"; page_id = obj.id)
"A finder that finds nothing (Wagtail's NullAdminURLFinder)."
struct NullAdminURLFinder end
admin_url_finder_edit_url(::NullAdminURLFinder, user, @nospecialize(obj)) = nothing
"A finder given as a function `(user, obj) -> url or nothing`."
admin_url_finder_edit_url(f::Function, user, @nospecialize(obj)) = f(user, obj)

"The finders registered by model (Wagtail's `finder_classes`), the ones found by `register_admin_url_finder`."
const ADMIN_URL_FINDERS = IdDict{Any,Any}()

"""
    register_admin_url_finder(Model, finder)

Find the edit URLs of a model's objects (and its multi-table children's) with `finder` (Wagtail's
`register_admin_url_finder`): a `ModelAdminURLFinder`, or a function `(user, obj) -> url or nothing`.
"""
register_admin_url_finder(@nospecialize(model::Type), finder) = (ADMIN_URL_FINDERS[model] = finder; nothing)

# (the built-in finders: worked out each time, since the image and document models are settings and viewsets are
# registered later)
function builtin_admin_url_finder(@nospecialize(T::Type))
    is_page_model(T) && return PageAdminURLFinder()
    T === get_image_model() &&
        return ModelAdminURLFinder(o -> admin_url("images_edit"; image_id = o.id); policy = image_permission_policy())
    T === get_document_model() &&
        return ModelAdminURLFinder(o -> admin_url("documents_edit"; document_id = o.id); policy = document_permission_policy())
    T === Collection &&
        return ModelAdminURLFinder(o -> admin_url("collections_edit"; pk = o.id); policy = collection_permission_policy())
    T === Juango.Group && return ModelAdminURLFinder(o -> groups_url("edit"; pk = string(o.id)); policy = group_permission_policy())
    T === Juango.get_user_model() && return ModelAdminURLFinder(o -> users_url("edit"; pk = string(o.id)); policy = user_permission_policy())
    T === Locale && Juango.is_installed("cmslocales") &&
        return ModelAdminURLFinder(o -> admin_url("locales_edit"; locale_id = o.id); policy = locales_policy())
    T === Redirect && Juango.is_installed("cmsredirects") && return ModelAdminURLFinder(o -> admin_url("redirects_edit"; redirect_id = o.id); policy = redirect_permission_policy())
    T === Workflow && return ModelAdminURLFinder(o -> admin_url("workflows_edit"; pk = string(o.id)); policy = workflow_permission_policy())
    T <: CMSTask && return ModelAdminURLFinder(o -> admin_url("workflows_edit_task"; pk = string(o.id)); policy = task_permission_policy())
    is_registered_setting(T) &&
        return ModelAdminURLFinder(o -> settings_edit_url(T, T <: BaseSiteSetting ? o.site_id : o.id); policy = setting_policy(T))
    for vs in VIEWSETS
        vs.model === T && return ModelAdminURLFinder(o -> viewset_url(vs, "edit", o); policy = vs.permission_policy)
    end
    nothing
end
Base.@nospecializeinfer function find_admin_url_finder(@nospecialize(T::Type))
    for M in Juango.lineage(T)
        f = get(ADMIN_URL_FINDERS, M, nothing)
        f === nothing || return f
        f = builtin_admin_url_finder(M)
        f === nothing || return f
    end
    NullAdminURLFinder()
end

"""
    AdminURLFinder(user = nothing)

Finds objects' edit URLs for a user (Wagtail's AdminURLFinder): `get_edit_url(finder, obj)` is the URL, or nothing when
there's none or the user may not edit the object. Without a user, permissions aren't checked.
"""
struct AdminURLFinder
    user::Any
    finders::IdDict{Any,Any}
end
AdminURLFinder(user = nothing) = AdminURLFinder(user, IdDict{Any,Any}())
"An object's edit URL in the editor for the finder's user, or nothing (Wagtail's `AdminURLFinder.get_edit_url`)."
function get_edit_url(f::AdminURLFinder, @nospecialize(obj))
    T = typeof(obj)
    finder = get!(() -> find_admin_url_finder(T), f.finders, T)
    admin_url_finder_edit_url(finder, f.user, obj)
end
