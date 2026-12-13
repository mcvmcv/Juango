# Page permissions (Wagtail's GroupPagePermission, PagePermissionPolicy and PagePermissionTester): a group is given
# a permission (add, change, publish, bulk_delete, lock, unlock) at a page, and has it on that page and every page
# below it. Superusers have them all.
#
#     perms = page_permissions(page, user)
#     can_edit(perms), can_publish(perms), can_add_subpage(perms), can_move_to(perms, destination), ...

@model struct GroupPagePermission
    group = ForeignKey(Juango.Group; on_delete = :CASCADE, related_name = :page_permissions, verbose_name = "group")
    page = ForeignKey(Page; on_delete = :CASCADE, related_name = :group_permissions, verbose_name = "page")
    permission = ForeignKey(Juango.Permission; on_delete = :CASCADE, verbose_name = "permission")
    Meta(table = "cms_grouppagepermission", app_label = "cms", verbose_name = "group page permission",
         unique_together = [(:group, :page, :permission)])
end
Base.show(io::IO, g::GroupPagePermission) =
    print(io, "Group $(g.group_id) ('$(g.group)') has permission '$(g.permission.codename)' on page $(g.page_id) ('$(g.page)')")

"The page permissions a group can be given at a page (their codenames are `<type>_page`)."
const PAGE_PERMISSION_TYPES = ["add", "change", "publish", "bulk_delete", "lock", "unlock"]

"""
    grant_page_permission!(group, page, permission_type) -> GroupPagePermission

Give `group` a page permission (\"add\", \"change\", \"publish\", \"bulk_delete\", \"lock\" or \"unlock\") at `page`
(Wagtail's `GroupPagePermission.objects.create(permission_type = ...)`).
"""
function grant_page_permission!(group, page, permission_type::AbstractString)
    perm = get(objects(Juango.Permission); content_type = get_for_model(Page), codename = string(permission_type, "_page"))
    create(GroupPagePermission; group = group, page = page, permission = perm)
end

is_superuser(u) = u !== nothing && hasproperty(u, :is_superuser) && u.is_superuser === true
is_active_user(u) = u !== nothing && Juango.is_authenticated(u) && (!hasproperty(u, :is_active) || u.is_active === true)

"The user's page permissions, `(codename, page)` pairs from their groups, kept on the user object (reload it after a change)."
function cached_page_permissions(user)
    (is_active_user(user) && !is_superuser(user)) || return Tuple{String,Any}[]
    c = instance_cache(user)
    get!(c, :cms_page_permissions) do
        qs = select_related(filter(objects(GroupPagePermission); group__user = user.id), :page, :permission)
        Tuple{String,Any}[(g.permission.codename, g.page) for g in qs]
    end
end

"""
What a user may do to a page (Wagtail's PagePermissionTester): `page_permissions(page, user)`, then `can_edit`,
`can_delete`, `can_publish`, `can_unpublish`, `can_add_subpage`, `can_publish_subpage`, `can_reorder_children`,
`can_lock`, `can_unlock`, `can_move`, `can_move_to`, `can_copy`, `can_copy_to`, `can_view_revisions`.
"""
struct PagePermissionTester
    user::Any
    page::Any
    permissions::Set{String}           # the permission types the user has here ("add", "change", ...)
end
function page_permissions(page, user)
    perms = Set{String}()
    if is_active_user(user) && !is_superuser(user)
        for (code, p) in cached_page_permissions(user)
            startswith(page.path, p.path) && push!(perms, rsplit(code, '_'; limit = 2)[1])
        end
    end
    PagePermissionTester(user, page, perms)
end

page_is_root(t::PagePermissionTester) = t.page.depth == 1
user_pk(t::PagePermissionTester) = t.user === nothing || !Juango.is_authenticated(t.user) ? nothing : t.user.id
active(t::PagePermissionTester) = is_active_user(t.user)
superuser(t::PagePermissionTester) = is_superuser(t.user)

"Whether the user holds the page's lock."
user_has_lock(t::PagePermissionTester) = t.page.locked && t.page.locked_by_id !== nothing && t.page.locked_by_id == user_pk(t)
"""
Whether the page is locked against the user (Wagtail's `get_lock().for_user`): locked by someone else (with
`WAGTAILADMIN_GLOBAL_EDIT_LOCK`, by anyone), else by its workflow's task (only its reviewers may edit it: workflows.jl).
"""
function page_locked(t::PagePermissionTester)
    if !t.page.locked
        wl = page_workflow_lock(t)
        return wl !== nothing && wl.locked
    end
    global_lock = get(settings, :WAGTAILADMIN_GLOBAL_EDIT_LOCK, false) === true
    global_lock || t.page.locked_by_id === nothing || t.page.locked_by_id != user_pk(t)
end
page_workflow_lock(t::PagePermissionTester) = page_is_root(t) || t.page.id === nothing ? nothing : workflow_lock(t.page, t.user)
"The task the page's workflow in progress is at (Wagtail's `current_workflow_task`)."
page_workflow_task(t::PagePermissionTester) = page_is_root(t) || t.page.id === nothing ? nothing : current_workflow_task(t.page)

function can_add_subpage(t::PagePermissionTester)
    active(t) || return false
    T = specific_class(t.page)
    T === nothing && return false
    any(M -> can_create_at(M, t.page), creatable_subpage_models(T)) || return false
    superuser(t) || "add" in t.permissions
end
function can_edit(t::PagePermissionTester)
    active(t) || return false
    page_is_root(t) && return false               # (the root isn't a page: nobody edits it)
    superuser(t) && return true
    "change" in t.permissions && return true
    "add" in t.permissions && t.page.owner_id !== nothing && t.page.owner_id == user_pk(t) && return true
    # (a reviewer of the task its workflow is at: workflows.jl)
    task = page_workflow_task(t)
    task !== nothing && user_can_access_editor(task, t.page, t.user) === true
end
function can_delete(t::PagePermissionTester; ignore_bulk::Bool = false)
    active(t) || return false
    page_is_root(t) && return false
    superuser(t) && return true
    !("bulk_delete" in t.permissions) && t.page.numchild > 0 && !ignore_bulk && return false
    pages = descendant_of(objects(Page), t.page; inclusive = true)
    if "change" in t.permissions
        "publish" in t.permissions || return !exists(live(pages))
        return true
    elseif "add" in t.permissions
        "publish" in t.permissions && return !exists(exclude(pages; owner = user_pk(t)))
        return !exists(filter(pages, Q(live = true) | ~Q(owner = user_pk(t)) | Q(owner__isnull = true)))
    end
    false
end
function can_unpublish(t::PagePermissionTester)
    active(t) || return false
    (!t.page.live || page_is_root(t)) && return false
    page_locked(t) && return false
    superuser(t) || "publish" in t.permissions
end
function can_publish(t::PagePermissionTester)
    active(t) || return false
    page_is_root(t) && return false
    superuser(t) || "publish" in t.permissions
end
can_unschedule(t::PagePermissionTester) = can_publish(t)
function can_lock(t::PagePermissionTester)
    superuser(t) && return true
    task = page_workflow_task(t)                    # (the task of its workflow decides: workflows.jl)
    task === nothing ? "lock" in t.permissions : user_can_lock(task, t.page, t.user) === true
end
function can_unlock(t::PagePermissionTester)
    (superuser(t) || user_has_lock(t)) && return true
    task = page_workflow_task(t)
    task === nothing ? "unlock" in t.permissions : user_can_unlock(task, t.page, t.user) === true
end
"Whether the user may submit the page to its workflow: not locked against them, with a workflow, none in progress (Wagtail's)."
can_submit_for_moderation(t::PagePermissionTester) = !page_locked(t) && has_workflow(t.page) && !workflow_in_progress(t.page)
"Whether the user may publish a new page under this one (the root's children too, unlike `can_publish`)."
function can_publish_subpage(t::PagePermissionTester)
    active(t) || return false
    T = specific_class(t.page)
    (T === nothing || isempty(creatable_subpage_models(T))) && return false
    superuser(t) || "publish" in t.permissions
end
can_reorder_children(t::PagePermissionTester) = active(t) && (superuser(t) || "publish" in t.permissions)
"Moving a page is as deleting it and adding it again: allowed when deleting it would be (subpages and all)."
can_move(t::PagePermissionTester) = can_delete(t; ignore_bulk = true)
function can_copy(t::PagePermissionTester; recursive::Bool = false)
    recursive || return can_edit(t)
    active(t) || return false
    superuser(t) && return true
    all(p -> can_edit(page_permissions(p, t.user)), descendant_of(objects(Page), t.page; inclusive = true))
end
function can_move_to(t::PagePermissionTester, destination)
    (t.page.id == destination.id || is_descendant_of(destination, t.page)) && return false
    (get_parent(t.page).id == destination.id || can_move_to(specific(t.page), destination)) || return false
    active(t) || return false
    superuser(t) && return true
    can_move(t) || return false
    dp = page_permissions(destination, t.user)
    "add" in dp.permissions || return false
    (t.page.live || exists(live(descendant_of(objects(Page), t.page)))) ? "publish" in dp.permissions : true
end
function can_copy_to(t::PagePermissionTester, destination; recursive::Bool = false)
    can_copy(t; recursive = recursive) || return false
    recursive && (t.page.id == destination.id || is_descendant_of(destination, t.page)) && return false
    active(t) || return false
    can_create_at(specific_class(t.page), destination) || return false
    superuser(t) && return true
    can_add_subpage(page_permissions(destination, t.user))
end
can_view_revisions(t::PagePermissionTester) = !page_is_root(t)

# --- the policy: which pages a user may do anything to (Wagtail's PagePermissionPolicy) ---------------------------

const EXPLORE_PERMISSIONS = Set(["add_page", "change_page", "publish_page", "lock_page", "unlock_page", "bulk_delete_page"])

"Whether the user has any of these page permission types anywhere (\"change\" includes \"add\", as Wagtail's)."
function user_has_any_page_permission(user, actions)
    is_active_user(user) || return false
    is_superuser(user) && return true
    as = Set(string.(actions))
    "change" in as && push!(as, "add")
    codes = Set(a * "_page" for a in as)
    any(((c, _),) -> c in codes, cached_page_permissions(user))
end

"Only the pages of `pages` that no other one of them is above."
function deduplicate_roots(pages)
    roots = Any[]
    for p in sort(collect(pages); by = p -> p.path)
        (isempty(roots) || !startswith(p.path, roots[end].path)) && push!(roots, p)
    end
    roots
end

"The pages a user has any of these permission types on (all of them for a superuser), as a queryset of `Page`."
function pages_user_has_any_permission_for(user, actions)
    is_active_user(user) || return filter(objects(Page); id__in = Int[])
    is_superuser(user) && return objects(Page)
    as = Set(string.(actions))
    owned_only = !("add" in as) && "change" in as
    codes = Set(a * "_page" for a in as)
    all_pages, owned = Any[], Any[]
    for (c, p) in cached_page_permissions(user)
        if c == "add_page" && owned_only
            push!(owned, p)
        elseif c in codes
            push!(all_pages, p)
        end
    end
    all_pages = deduplicate_roots(all_pages)
    paths = [p.path for p in all_pages]
    owned = [p for p in deduplicate_roots(owned) if !any(x -> startswith(p.path, x), paths)]
    q = nothing
    for p in all_pages
        q = q === nothing ? descendant_of_q(p; inclusive = true) : q | descendant_of_q(p; inclusive = true)
    end
    for p in owned
        o = descendant_of_q(p; inclusive = true) & Q(owner = user.id)
        q = q === nothing ? o : q | o
    end
    q === nothing ? filter(objects(Page); id__in = Int[]) : filter(objects(Page), q)
end

"The pages the user was given permissions at (the root for a superuser)."
function pages_with_direct_explore_permission(user)
    is_superuser(user) && return Any[get(objects(Page); depth = 1)]
    Any[p for (c, p) in cached_page_permissions(user) if c in EXPLORE_PERMISSIONS]
end

"""
    explorable_root_page(user)

The page the user's explorer starts at (Wagtail's `explorable_root_instance`): the closest common ancestor of the pages
they have permissions at (the root for a superuser), or nothing when they have none.
"""
function explorable_root_page(user)
    pages = pages_with_direct_explore_permission(user)
    isempty(pages) && return nothing
    try
        first_common_ancestor(filter(objects(Page); id__in = Int[p.id for p in pages]); include_self = true, strict = true)
    catch e
        e isa DoesNotExist || rethrow()
        nothing
    end
end

"""
    explorable_pages(user)

The pages the user may see in the explorer: those they have a permission on, and the pages above those down from the
first common ancestor.
"""
function explorable_pages(user)
    is_active_user(user) || return filter(objects(Page); id__in = Int[])
    is_superuser(user) && return objects(Page)
    qs = pages_user_has_any_permission_for(user, ["add", "change", "publish", "lock", "unlock", "bulk_delete"])
    perm_pages = Any[p for (_, p) in cached_page_permissions(user)]
    isempty(perm_pages) && return qs
    ancestors = Set{String}()
    for p in perm_pages, k in MP_STEPLEN:MP_STEPLEN:(length(p.path) - 1)
        push!(ancestors, p.path[1:k])
    end
    fca = first_common_ancestor(filter(objects(Page); id__in = Int[p.id for p in perm_pages]))
    q = ids_q(qs)
    isempty(ancestors) || (q = q | Q(path__in = collect(ancestors)))
    filter(objects(Page), q, Q(path__startswith = fca.path))
end
"A queryset's rows as a Q (its ids)."
ids_q(qs) = Q(id__in = collect(values_list(qs, :id; flat = true)))
