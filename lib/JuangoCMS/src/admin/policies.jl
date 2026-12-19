# Permission policies (Wagtail's wagtail.permission_policies): what a user may do with a model's objects, asked the
# same way whatever the rules behind it are.
#
#     p = CollectionOwnershipPermissionPolicy(Image; owner_field_name = :uploaded_by_user)
#     user_has_permission(p, user, "add")                       # on some objects of the model, at least
#     user_has_permission_for_instance(p, user, "change", img)
#     instances_user_has_permission_for(p, user, "choose")      # a queryset
#     users_with_permission(p, "add"), collections_user_has_permission_for(p, user, "add")
#
# The policies: `BlanketPermissionPolicy` (everyone, everything), `AuthenticationOnlyPermissionPolicy` (any active
# signed-in user), `ModelPermissionPolicy` (Juango's model permissions, `<action>_<model>`), `OwnershipPermissionPolicy`
# (as that, and those with "add" may change and delete their own), and for objects in collections, with the permissions
# given to groups at a collection for it and everything below it (`GroupCollectionPermission`):
# `CollectionPermissionPolicy`, `CollectionOwnershipPermissionPolicy` and `CollectionManagementPermissionPolicy` (for
# the collections themselves). An action a policy doesn't know ("frobnicate") is allowed to active superusers only,
# as Wagtail's.

"""
A group's permission (`add_image`, `change_image`, `choose_image`, ...) at a collection: it has it on that collection
and the ones below it (Wagtail's `GroupCollectionPermission`).
"""
@model struct GroupCollectionPermission
    group = ForeignKey(Juango.Group; on_delete = :CASCADE, related_name = :collection_permissions, verbose_name = "group")
    collection = ForeignKey(Collection; on_delete = :CASCADE, related_name = :group_permissions, verbose_name = "collection")
    permission = ForeignKey(Juango.Permission; on_delete = :CASCADE, verbose_name = "permission")
    Meta(table = "cms_groupcollectionpermission", app_label = "cms", verbose_name = "group collection permission",
         unique_together = [(:group, :collection, :permission)])
end
Base.show(io::IO, g::GroupCollectionPermission) =
    print(io, "Group $(g.group_id) ('$(g.group)') has permission '$(g.permission)' on collection $(g.collection_id) ('$(g.collection)')")

"""
    grant_collection_permission!(group, collection, codename; model = get_image_model()) -> GroupCollectionPermission

Give `group` a model's permission (`"add_image"`, or just `"add"`) at `collection`.
"""
function grant_collection_permission!(group, collection, codename::AbstractString; model = get_image_model())
    code = occursin('_', codename) ? codename : codename * "_" * model_name_of(model)
    perm = get(objects(Juango.Permission); content_type = get_for_model(model), codename = code)
    create(GroupCollectionPermission; group = group, collection = collection, permission = perm)
end

abstract type PermissionPolicy end

model_name_of(@nospecialize(T)) = lowercase(string(nameof(T)))
has_model_field(@nospecialize(T), name::Symbol) = any(f -> f.name === name, modelmeta(T).fields)
user_queryset() = objects(Juango.get_user_model())
none_of(@nospecialize(T)) = Juango.none(objects(T))
is_signed_in(u) = u !== nothing && Juango.is_authenticated(u)
active_superuser(u) = is_active_user(u) && is_superuser(u)

# --- what every policy can be asked (Wagtail's BasePermissionPolicy), in terms of each other ------------------------

"Whether the user may do `action` to some (or all) of the policy's model's objects."
user_has_permission(p::PermissionPolicy, user, action) =
    is_signed_in(user) && exists(filter(users_with_permission(p, action); id = user.id))
"Whether the user may do any of `actions` to some of the objects."
user_has_any_permission(p::PermissionPolicy, user, actions) = any(a -> user_has_permission(p, user, a), actions)
"The users who may do any of `actions` to some of the objects (a queryset)."
users_with_any_permission(p::PermissionPolicy, actions) = error("users_with_any_permission isn't defined for $(typeof(p))")
"The users who may do `action` to some of the objects."
users_with_permission(p::PermissionPolicy, action) = users_with_any_permission(p, [action])
"Whether the user may do `action` to this object."
user_has_permission_for_instance(p::PermissionPolicy, user, action, instance) = user_has_permission(p, user, action)
"Whether the user may do any of `actions` to this object."
user_has_any_permission_for_instance(p::PermissionPolicy, user, actions, instance) =
    any(a -> user_has_permission_for_instance(p, user, a, instance), actions)
"""
    policy_model(p::PermissionPolicy)

The model a policy is about: its `model` field, or for a policy that wraps another in a `base` field, the base's. A policy
type with neither defines a method of this.
"""
function policy_model(p::PermissionPolicy)
    hasfield(typeof(p), :model) && return getfield(p, :model)
    hasfield(typeof(p), :base) && getfield(p, :base) isa PermissionPolicy && return policy_model(getfield(p, :base))
    error("$(typeof(p)) has no model: define JuangoCMS.policy_model(::$(typeof(p)))")
end
"The objects the user may do any of `actions` to (a queryset)."
instances_user_has_any_permission_for(p::PermissionPolicy, user, actions) =
    user_has_any_permission(p, user, actions) ? objects(policy_model(p)) : none_of(policy_model(p))
"The objects the user may do `action` to."
instances_user_has_permission_for(p::PermissionPolicy, user, action) = instances_user_has_any_permission_for(p, user, [action])
"The users who may do any of `actions` to this object."
users_with_any_permission_for_instance(p::PermissionPolicy, actions, instance) = users_with_any_permission(p, actions)
"The users who may do `action` to this object."
users_with_permission_for_instance(p::PermissionPolicy, action, instance) = users_with_any_permission_for_instance(p, [action], instance)

"Everyone may do everything (Wagtail's `BlanketPermissionPolicy`)."
struct BlanketPermissionPolicy <: PermissionPolicy
    model::Any
end
user_has_permission(::BlanketPermissionPolicy, user, action) = true
user_has_any_permission(::BlanketPermissionPolicy, user, actions) = true
users_with_any_permission(::BlanketPermissionPolicy, actions) = filter(user_queryset(); is_active = true)

"Any active, signed-in user may do everything (Wagtail's `AuthenticationOnlyPermissionPolicy`)."
struct AuthenticationOnlyPermissionPolicy <: PermissionPolicy
    model::Any
end
user_has_permission(::AuthenticationOnlyPermissionPolicy, user, action) = is_active_user(user)
user_has_any_permission(::AuthenticationOnlyPermissionPolicy, user, actions) = is_active_user(user)
users_with_any_permission(::AuthenticationOnlyPermissionPolicy, actions) = filter(user_queryset(); is_active = true)

# --- policies on Juango's permissions (Wagtail's BaseDjangoAuthPermissionPolicy) ------------------------------------

"A policy whose permissions are `auth_model`'s (`<action>_<model name>`)."
abstract type AuthPermissionPolicy <: PermissionPolicy end
codename(p::AuthPermissionPolicy, action) = string(action) * "_" * model_name_of(p.auth_model)
codenames(p::AuthPermissionPolicy, actions) = Set(codename(p, a) for a in actions)
perm_name(p::AuthPermissionPolicy, action) = modelmeta(p.auth_model).app * "." * codename(p, action)
permission_ids(p::AuthPermissionPolicy, actions) =
    Int[x for x in values_list(filter(objects(Juango.Permission); content_type = get_for_model(p.auth_model), codename__in = collect(codenames(p, actions))),
                               :id; flat = true)]
user_perm(p::AuthPermissionPolicy, user, action) = is_signed_in(user) && Juango.has_perm(user, perm_name(p, action))
"The active users who are superusers or have one of these permissions, themselves or through a group."
function users_with_codenames_q(p::AuthPermissionPolicy, actions)
    ids = permission_ids(p, actions)
    Q(is_active = true) & (Q(is_superuser = true) | Q(user_permissions__in = ids) | Q(groups__permissions__in = ids))
end
users_with_codenames(p::AuthPermissionPolicy, actions) = Juango.distinct(filter(user_queryset(), users_with_codenames_q(p, actions)))

"Juango's model permissions: `add_image` to add, and so on (Wagtail's `ModelPermissionPolicy`)."
struct ModelPermissionPolicy <: AuthPermissionPolicy
    model::Any
    auth_model::Any
end
ModelPermissionPolicy(model; auth_model = model) = ModelPermissionPolicy(model, auth_model)
user_has_permission(p::ModelPermissionPolicy, user, action) = user_perm(p, user, action)
users_with_any_permission(p::ModelPermissionPolicy, actions) = users_with_codenames(p, actions)

"""
Model permissions, where those who may add may also change and delete the objects they own (`owner_field_name`), and
"change" lets you change and delete all of them (Wagtail's `OwnershipPermissionPolicy`).
"""
struct OwnershipPermissionPolicy <: AuthPermissionPolicy
    model::Any
    auth_model::Any
    owner_field_name::Symbol
    function OwnershipPermissionPolicy(model, auth_model, owner::Symbol)
        has_model_field(model, owner) || throw(ImproperlyConfigured(
            "$(model) has no field named '$(owner)'. To use this model with OwnershipPermissionPolicy, you must specify a valid field name as owner_field_name."))
        new(model, auth_model, owner)
    end
end
OwnershipPermissionPolicy(model; auth_model = model, owner_field_name = :owner) = OwnershipPermissionPolicy(model, auth_model, Symbol(owner_field_name))
owner_id(p, instance) = getproperty(instance, Symbol(string(p.owner_field_name), "_id"))
is_owner(p, user, instance) = is_signed_in(user) && (o = owner_id(p, instance); o !== nothing && o == user.id)
function user_has_permission(p::OwnershipPermissionPolicy, user, action)
    action == "add" && return user_perm(p, user, "add")
    action in ("change", "delete") && return user_perm(p, user, "add") || user_perm(p, user, "change")
    active_superuser(user)
end
function users_with_any_permission(p::OwnershipPermissionPolicy, actions)
    ("change" in actions || "delete" in actions) && return users_with_codenames(p, ["add", "change"])
    "add" in actions && return users_with_codenames(p, ["add"])
    filter(user_queryset(); is_active = true, is_superuser = true)
end
user_has_permission_for_instance(p::OwnershipPermissionPolicy, user, action, instance) =
    user_has_any_permission_for_instance(p, user, [action], instance)
function user_has_any_permission_for_instance(p::OwnershipPermissionPolicy, user, actions, instance)
    if "change" in actions || "delete" in actions
        user_perm(p, user, "change") && return true
        return user_perm(p, user, "add") && is_owner(p, user, instance)
    end
    active_superuser(user)
end
function instances_user_has_any_permission_for(p::OwnershipPermissionPolicy, user, actions)
    active_superuser(user) && return objects(p.model)
    if "change" in actions || "delete" in actions
        user_perm(p, user, "change") && return objects(p.model)
        user_perm(p, user, "add") && return filter(objects(p.model), Q(; Symbol(p.owner_field_name, "_id") => user.id))
    end
    none_of(p.model)
end
function users_with_any_permission_for_instance(p::OwnershipPermissionPolicy, actions, instance)
    ("change" in actions || "delete" in actions) || return filter(user_queryset(); is_active = true, is_superuser = true)
    q = users_with_codenames_q(p, ["change"])
    o = owner_id(p, instance)
    if o !== nothing
        owner = first(filter(user_queryset(); id = o))
        owner !== nothing && user_perm(p, owner, "add") && (q = q | Q(id = o))
    end
    Juango.distinct(filter(user_queryset(), q))
end

# --- policies for objects in collections ----------------------------------------------------------------------------

"""
A policy whose permissions are given to groups at collections (`GroupCollectionPermission`), and hold there and in the
collections below.
"""
abstract type CollectionPolicy <: AuthPermissionPolicy end

"The user's collection permissions, `(codename, collection)` pairs from their groups, kept on the user object."
function cached_collection_permissions(user)
    (is_active_user(user) && !is_superuser(user)) || return Tuple{String,Any}[]
    get!(instance_cache(user), :cms_collection_permissions) do
        qs = select_related(filter(objects(GroupCollectionPermission); group__user = user.id), :permission, :collection)
        Tuple{String,Any}[(g.permission.codename, g.collection) for g in qs]
    end
end
"The collections where the user was given any of these actions' permissions."
function direct_collections(p::CollectionPolicy, user, actions)
    codes = codenames(p, actions)
    [c for (code, c) in cached_collection_permissions(user) if code in codes]
end
"Whether the user has any of these actions' permissions (at `collection`, if given: there, or at one above it)."
function check_perm(p::CollectionPolicy, user, actions; collection = nothing, instance = nothing)
    is_active_user(user) || return false
    is_superuser(user) && return true
    cs = direct_collections(p, user, actions)
    # (an instance's collection, read only when it decides: a superuser's check, or one without permissions, loads none)
    if instance !== nothing
        isempty(cs) && return false
        collection = instance.collection
    end
    collection === nothing ? !isempty(cs) : any(c -> startswith(collection.path, c.path), cs)
end
"A filter on `prefix * \"path\"` for the collections at or below these ones (nothing if there are none)."
function below_q(cs, prefix = "")
    q = nothing
    for c in cs
        x = Q(; Symbol(prefix, "path__startswith") => c.path)
        q = q === nothing ? x : q | x
    end
    q
end
"The collections at or below those where the user has any of these actions' permissions."
function collections_with_perm(p::CollectionPolicy, user, actions)
    q = below_q(direct_collections(p, user, actions))
    q === nothing ? none_of(Collection) : filter(objects(Collection), q)
end
"The users who are active superusers, or in a group with one of these permissions (at `collection` or above it)."
function users_with_perm_q(p::CollectionPolicy, actions; collection = nothing)
    gcp = filter(objects(GroupCollectionPermission); permission__in = permission_ids(p, actions))
    if collection !== nothing
        anc = Int[c.id for c in Juango.get_ancestors(collection)]
        push!(anc, collection.id)
        gcp = filter(gcp; collection__in = anc)
    end
    groups = unique(Int[g.group_id for g in gcp])
    Q(is_active = true) & (Q(is_superuser = true) | Q(groups__in = groups))
end
users_with_perm(p::CollectionPolicy, actions; collection = nothing) =
    Juango.distinct(filter(user_queryset(), users_with_perm_q(p, actions; collection = collection)))

"The collections where the user may do any of `actions` (a queryset; all of them for an active superuser)."
function collections_user_has_any_permission_for(p::CollectionPolicy, user, actions)
    active_superuser(user) && return objects(Collection)
    is_signed_in(user) || return none_of(Collection)
    collections_with_perm(p, user, actions)
end
"The collections where the user may do `action`."
collections_user_has_permission_for(p::CollectionPolicy, user, action) = collections_user_has_any_permission_for(p, user, [action])

"Permissions given at collections, on the objects in them (Wagtail's `CollectionPermissionPolicy`)."
struct CollectionPermissionPolicy <: CollectionPolicy
    model::Any
    auth_model::Any
end
CollectionPermissionPolicy(model; auth_model = model) = CollectionPermissionPolicy(model, auth_model)
user_has_permission(p::CollectionPermissionPolicy, user, action) = check_perm(p, user, [action])
user_has_any_permission(p::CollectionPermissionPolicy, user, actions) = check_perm(p, user, actions)
users_with_any_permission(p::CollectionPermissionPolicy, actions) = users_with_perm(p, actions)
user_has_permission_for_instance(p::CollectionPermissionPolicy, user, action, instance) =
    check_perm(p, user, [action]; instance = instance)
user_has_any_permission_for_instance(p::CollectionPermissionPolicy, user, actions, instance) =
    check_perm(p, user, actions; instance = instance)
function instances_user_has_any_permission_for(p::CollectionPermissionPolicy, user, actions)
    is_active_user(user) || return none_of(p.model)
    is_superuser(user) && return objects(p.model)
    q = below_q(direct_collections(p, user, actions), "collection__")
    q === nothing ? none_of(p.model) : filter(objects(p.model), q)
end
users_with_any_permission_for_instance(p::CollectionPermissionPolicy, actions, instance) =
    users_with_perm(p, actions; collection = instance.collection)

"""
Permissions given at collections, where those who may add there may also change and delete the objects they own
(Wagtail's `CollectionOwnershipPermissionPolicy`; images use it, with `owner_field_name = :uploaded_by_user`).
"""
struct CollectionOwnershipPermissionPolicy <: CollectionPolicy
    model::Any
    auth_model::Any
    owner_field_name::Symbol
    function CollectionOwnershipPermissionPolicy(model, auth_model, owner::Symbol)
        has_model_field(model, owner) || throw(ImproperlyConfigured(
            "$(model) has no field named '$(owner)'. To use this model with CollectionOwnershipPermissionPolicy, you must specify a valid field name as owner_field_name."))
        new(model, auth_model, owner)
    end
end
CollectionOwnershipPermissionPolicy(model; auth_model = model, owner_field_name = :owner) =
    CollectionOwnershipPermissionPolicy(model, auth_model, Symbol(owner_field_name))
"The actions of `actions` the ownership rules know (\"delete\" needs \"change\"), as Wagtail's."
function known_actions(actions, known)
    k = Set{String}(a for a in string.(actions) if a in known)
    "delete" in actions && push!(k, "change")
    k
end
function user_has_permission(p::CollectionOwnershipPermissionPolicy, user, action)
    action == "add" && return check_perm(p, user, ["add"])
    action == "choose" && return check_perm(p, user, ["choose"])
    action in ("change", "delete") && return check_perm(p, user, ["add", "change"])
    active_superuser(user)
end
function users_with_any_permission(p::CollectionOwnershipPermissionPolicy, actions)
    k = known_actions(actions, ("add", "choose", "change"))
    "change" in k && push!(k, "add")
    isempty(k) && return filter(user_queryset(); is_active = true, is_superuser = true)
    users_with_perm(p, collect(k))
end
user_has_permission_for_instance(p::CollectionOwnershipPermissionPolicy, user, action, instance) =
    user_has_any_permission_for_instance(p, user, [action], instance)
function user_has_any_permission_for_instance(p::CollectionOwnershipPermissionPolicy, user, actions, instance)
    k = known_actions(actions, ("add", "choose", "change"))
    "change" in k && is_owner(p, user, instance) && push!(k, "add")
    isempty(k) && return active_superuser(user)
    check_perm(p, user, collect(k); instance = instance)
end
function instances_user_has_any_permission_for(p::CollectionOwnershipPermissionPolicy, user, actions)
    k = known_actions(actions, ("change", "choose"))
    active_superuser(user) && return objects(p.model)
    (is_signed_in(user) && !isempty(k)) || return none_of(p.model)
    q = below_q(direct_collections(p, user, collect(k)), "collection__")
    if "change" in k
        a = below_q(direct_collections(p, user, ["add"]), "collection__")
        a === nothing || (o = a & Q(; Symbol(p.owner_field_name, "_id") => user.id); q = q === nothing ? o : q | o)
    end
    q === nothing ? none_of(p.model) : filter(objects(p.model), q)
end
function users_with_any_permission_for_instance(p::CollectionOwnershipPermissionPolicy, actions, instance)
    k = known_actions(actions, ("choose", "change"))
    isempty(k) && return filter(user_queryset(); is_active = true, is_superuser = true)
    q = users_with_perm_q(p, collect(k); collection = instance.collection)
    if "change" in k
        o = owner_id(p, instance)
        if o !== nothing
            owner = first(filter(user_queryset(); id = o))
            owner !== nothing && check_perm(p, owner, ["add"]; collection = instance.collection) && (q = q | Q(id = o))
        end
    end
    Juango.distinct(filter(user_queryset(), q))
end
function collections_user_has_any_permission_for(p::CollectionOwnershipPermissionPolicy, user, actions)
    k = known_actions(actions, ("add", "choose", "change"))
    "change" in k && push!(k, "add")
    active_superuser(user) && return objects(Collection)
    (is_signed_in(user) && !isempty(k)) || return none_of(Collection)
    collections_with_perm(p, user, collect(k))
end

"""
Permissions to manage the collections themselves, given at a collection (Wagtail's
`CollectionManagementPermissionPolicy`): "add" there and below it, "change" and "delete" only below it.
"""
struct CollectionManagementPermissionPolicy <: CollectionPolicy
    model::Any
    auth_model::Any
end
CollectionManagementPermissionPolicy(model = Collection; auth_model = model) = CollectionManagementPermissionPolicy(model, auth_model)
"The collections strictly below those where the user's groups have the action's permission."
function descendants_with_perm(p::CollectionManagementPermissionPolicy, user, action)
    q = nothing
    for c in direct_collections(p, user, [action])
        x = Q(path__startswith = c.path) & Q(depth__gt = c.depth)
        q = q === nothing ? x : q | x
    end
    q === nothing ? none_of(Collection) : filter(objects(Collection), q)
end
user_has_permission(p::CollectionManagementPermissionPolicy, user, action) = check_perm(p, user, [action])
user_has_any_permission(p::CollectionManagementPermissionPolicy, user, actions) = check_perm(p, user, actions)
users_with_any_permission(p::CollectionManagementPermissionPolicy, actions) = users_with_perm(p, actions)
user_has_permission_for_instance(p::CollectionManagementPermissionPolicy, user, action, instance) =
    check_perm(p, user, [action]; collection = instance)
user_has_any_permission_for_instance(p::CollectionManagementPermissionPolicy, user, actions, instance) =
    check_perm(p, user, actions; collection = instance)
users_with_any_permission_for_instance(p::CollectionManagementPermissionPolicy, actions, instance) =
    users_with_perm(p, actions; collection = instance)
function instances_user_has_permission_for(p::CollectionManagementPermissionPolicy, user, action)
    if active_superuser(user)
        return action == "delete" ? exclude(objects(Collection); depth = 1) : objects(Collection)
    end
    is_signed_in(user) || return none_of(Collection)
    action == "delete" ? descendants_with_perm(p, user, action) : collections_with_perm(p, user, [action])
end
instances_user_has_any_permission_for(p::CollectionManagementPermissionPolicy, user, actions) =
    collections_user_has_any_permission_for(p, user, actions)

"""
    image_permission_policy()

The image library's policy (Wagtail's `permission_policy` for images): permissions given at collections, and whoever may
add images may change and delete the ones they uploaded.
"""
image_permission_policy() = CollectionOwnershipPermissionPolicy(get_image_model(); auth_model = get_image_model(), owner_field_name = :uploaded_by_user)
