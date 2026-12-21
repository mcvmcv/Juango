# --- object permissions (django-guardian) -------------------------------------------------------------------
#
#     INSTALLED_APPS = [..., "juango.guardian"]                                # then migrate
#     AUTHENTICATION_BACKENDS = [ModelBackend(), ObjectPermissionBackend()]
#
#     assign_perm("change_plate", alice, plate)              # alice may change this plate (not the others)
#     assign_perm("lab.view_plate", technicians, plate)      # a group, too
#     has_perm(alice, "lab.change_plate"; obj = plate)       # true, through ObjectPermissionBackend
#     get_perms(alice, plate)                                # ["change_plate"]
#     get_objects_for_user(alice, "lab.change_plate")        # the plates she may change, a QuerySet
#     remove_perm("change_plate", alice, plate)
#
# Permissions for one object are rows of UserObjectPermission / GroupObjectPermission: the permission, the
# object's content type and its primary key (as text, so any key type works). As django-guardian's, they're
# separate from the model-wide permissions of ModelBackend: a user with "lab.change_plate" for every plate
# doesn't get it through `get_perms(user, plate)`, but `get_objects_for_user` counts it unless
# `accept_global_perms = false`. Active superusers have every permission; inactive and anonymous users none.
# Rows aren't removed when their object is deleted (a key can be any type, so there's no foreign key):
# `manage.jl clean_orphan_obj_perms` does it.

@model struct UserObjectPermission
    permission = ForeignKey(Permission; on_delete = :CASCADE)
    content_type = ForeignKey(ContentType; on_delete = :CASCADE)
    object_pk = CharField(max_length = 255, db_index = true, verbose_name = "object ID")
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE)
    Meta(table = "juango_guardian_userobjectpermission", app_label = "guardian", unique_together = [(:user, :permission, :object_pk)],
         verbose_name = "user object permission", verbose_name_plural = "user object permissions")
end
@model struct GroupObjectPermission
    permission = ForeignKey(Permission; on_delete = :CASCADE)
    content_type = ForeignKey(ContentType; on_delete = :CASCADE)
    object_pk = CharField(max_length = 255, db_index = true, verbose_name = "object ID")
    group = ForeignKey(Group; on_delete = :CASCADE)
    Meta(table = "juango_guardian_groupobjectpermission", app_label = "guardian", unique_together = [(:group, :permission, :object_pk)],
         verbose_name = "group object permission", verbose_name_plural = "group object permissions")
end
# (no getproperty methods for content_object: a new getproperty method can make Juango slow to load, see JuangoGIS's gis_ops.jl)
Base.show(io::IO, p::UserObjectPermission) = print(io, obj_perm_repr(p), " | ", p.user, " | ", p.permission.codename)
Base.show(io::IO, p::GroupObjectPermission) = print(io, obj_perm_repr(p), " | ", p.group, " | ", p.permission.codename)
obj_perm_repr(p) = (o = obj_perm_object(p); o === nothing ? "$(p.content_type.model) $(p.object_pk) (deleted)" : string(o))
"The object a permission row is for (django-guardian's `content_object`), or `nothing` when it's gone."
function obj_perm_object(p)
    M = model_class(p.content_type)
    M === nothing ? nothing : first(filter(base_objects(M); pk = obj_pk_value(M, p.object_pk)))
end

"`ObjectPermissionBackend()`: grants the permissions assigned to a user (or their groups) for one object."
struct ObjectPermissionBackend end

"An object's primary key as it's stored (text), and back (the model's key type)."
obj_pk_text(obj) = string(obj.pk)
Base.@nospecializeinfer function obj_pk_value(@nospecialize(M::Type), s::AbstractString)
    k = natural_pk(M) ? pk_fields(M)[1].kind : :int               # (an id unless the model has a key of its own)
    k in (:int, :bigint, :smallint) ? something(tryparse(Int, s), String(s)) : k === :uuid ? something(tryparse(UUID, s), String(s)) : String(s)
end

guardian_ct(x) = x isa Type ? get_for_model(x) : x isa QuerySet ? get_for_model(model_type(x)) : get_for_model(x)
model_type(::QuerySet{T}) where {T} = T
"(the model of an object, a model or a queryset)"
grd_model(x) = x isa Type ? x : x isa QuerySet ? model_type(x) : typeof(x)

# --- direct foreign key permission models (django-guardian's UserObjectPermissionBase / GroupObjectPermissionBase) ---
#
#     @model struct ProjectUserObjectPermission
#         permission = ForeignKey(Permission; on_delete = :CASCADE)
#         user = ForeignKey(USER_MODEL; on_delete = :CASCADE)
#         content_object = ForeignKey(Project; on_delete = :CASCADE)
#         Meta(unique_together = [(:user, :permission, :content_object)])
#     end
#
# A model with `permission` (to Permission), `user` (or `group`, to Group) and `content_object` (to one model)
# holds that model's object permissions instead of the generic tables: a real foreign key (joins, cascades).

const DIRECT_PERM_MODELS = Dict{Tuple{Any,Symbol},Any}()     # (model, :user/:group) => (models known, direct model or nothing)
const DIRECT_PERM_LOCK = ReentrantLock()
"Whether `R` is a direct permission model for `who` (:user or :group): its content_object's model, else nothing."
function direct_perm_target(@nospecialize(R::Type), who::Symbol)
    meta = modelmeta(R)
    co, p, w = findfield(meta, :content_object), findfield(meta, :permission), findfield(meta, who)
    (co === nothing || p === nothing || w === nothing || co.related === nothing || p.related === nothing || w.related === nothing) && return nothing
    (co.kind === :fk && p.kind === :fk && w.kind === :fk) || return nothing
    related_model(p) === Permission || return nothing
    who === :group && related_model(w) !== Group && return nothing
    related_model(co)
end
"The direct permission model for `M`'s objects and users (`who = :user`) or groups (`:group`), or `nothing`."
function direct_perm_model(@nospecialize(M::Type), who::Symbol)
    n = length(MODEL_LIST)
    lock(DIRECT_PERM_LOCK) do
        c = get(DIRECT_PERM_MODELS, (M, who), nothing)
        c !== nothing && c[1] == n && return c[2]
        R = nothing
        for T in all_models()
            (T === UserObjectPermission || T === GroupObjectPermission) && continue
            direct_perm_target(T, who) === M && (R = T; break)
        end
        DIRECT_PERM_MODELS[(M, who)] = (n, R)
        R
    end
end
"Every direct permission model for users (`:user`) or groups (`:group`)."
direct_perm_models(who::Symbol) = [T for T in all_models() if !(T === UserObjectPermission || T === GroupObjectPermission) &&
                                                           direct_perm_target(T, who) !== nothing]
"The model holding `M`'s object permissions for users (django-guardian's `get_user_obj_perms_model`): a direct one, else UserObjectPermission."
get_user_obj_perms_model(x) = something(direct_perm_model(grd_model(x), :user), UserObjectPermission)
"The model holding `M`'s object permissions for groups (`get_group_obj_perms_model`): a direct one, else GroupObjectPermission."
get_group_obj_perms_model(x) = something(direct_perm_model(grd_model(x), :group), GroupObjectPermission)
grd_direct(R) = !(R === UserObjectPermission || R === GroupObjectPermission)
"(the rows of `R` for objects of `M` with these keys, as text)"
function grd_rows(R, M, pks::Vector{String})
    grd_direct(R) ? filter(R; content_object__in = Any[obj_pk_value(M, k) for k in pks]) :
                    filter(R; content_type = get_for_model(M), object_pk__in = pks)
end
grd_rows(R, obj) = grd_rows(R, typeof(obj), [obj_pk_text(obj)])
"(the rows of `R` for any object of `M`)"
grd_rows_model(R, M) = grd_direct(R) ? objects(R) : filter(R; content_type = get_for_model(M))
"(the column of `R` with the object's key)"
grd_pk_col(R) = grd_direct(R) ? :content_object_id : :object_pk

"The Permission a name means: `\"app.codename\"`, or a codename of the object's (or model's) content type."
function guardian_perm(perm, target)
    perm isa Permission && return perm
    s = String(perm)
    if occursin('.', s)
        app, code = split(s, '.'; limit = 2)
        if target !== nothing
            ct = guardian_ct(target)
            ct.app_label == app || throw(ArgumentError("The permission $s is not for $(ct.app_label).$(ct.model) objects"))
            return get(Permission; content_type = ct, codename = code)
        end
        return get(Permission; content_type__app_label = app, codename = code)
    end
    target === nothing && throw(ArgumentError("The permission '$s' needs its app label (\"app.$s\") without an object"))
    get(Permission; content_type = guardian_ct(target), codename = s)
end

# --- the anonymous user ---

"`ANONYMOUS_USER_NAME` (default `\"AnonymousUser\"`): the user whose object permissions anonymous visitors have; `nothing` turns that off."
anonymous_user_name() = get(settings, :ANONYMOUS_USER_NAME, "AnonymousUser")
"""
    get_anonymous_user() -> User

django-guardian's anonymous user: the user named `ANONYMOUS_USER_NAME` (`"AnonymousUser"` by default), which
`migrate` creates (with an unusable password). Permissions assigned to it are an `AnonymousUser`'s: `assign_perm(
"view_post", get_anonymous_user(), post)`, or `assign_perm("view_post", AnonymousUser(), post)`.
"""
function get_anonymous_user()
    require_app("guardian", "get_anonymous_user")
    name = anonymous_user_name()
    name === nothing && throw(ImproperlyConfigured("ANONYMOUS_USER_NAME is nothing: there's no anonymous user"))
    U = get_user_model()
    get(U; (username_field(U) => String(name),)...)
end
"(the anonymous user, or nothing when it's turned off or isn't there)"
function grd_anonymous_or_nothing()
    name = anonymous_user_name()
    name === nothing && return nothing
    U = get_user_model()
    first(filter(objects(U); (username_field(U) => String(name),)...))
end
function create_anonymous_user!()
    name = anonymous_user_name()
    (name === nothing || !is_installed("guardian")) && return nothing
    U = get_user_model()
    exists(filter(objects(U); (username_field(U) => String(name),)...)) && return nothing
    u = U(; (username_field(U) => String(name),)...)
    set_unusable_password!(u)
    save!(u)
    nothing
end

grd_is_group(who) = who isa Group
"(a user or a group to look up: an AnonymousUser is the anonymous user, or nothing; anything else is an error)"
function grd_who(who)
    who isa AnonymousUser && return grd_anonymous_or_nothing()
    who isa AbstractBaseUser || who isa Group || throw(ArgumentError("Expected a user or a group, got $(typeof(who))"))
    who
end
check_who(who) = grd_who(who)
"(as grd_who, for assigning: an AnonymousUser without an anonymous user is an error)"
function grd_who_assign(who)
    w = grd_who(who)
    w === nothing && throw(ArgumentError("There's no anonymous user (ANONYMOUS_USER_NAME)"))
    w
end
clear_perm_cache!(u) = u isa AbstractBaseUser && (c = getfield(u, :_cache)::Dict{Symbol,Any};
                                               foreach(k -> delete!(c, k), (:_perm_cache, :_user_perm_cache, :_group_perm_cache, :_guardian_perms_cache)))

"""
    get_identity(user_or_group) -> (user, nothing) or (nothing, group)

django-guardian's: which of the two it is; a queryset or a list of users or groups too, and an AnonymousUser is
the anonymous user. Anything else is an `ArgumentError`.
"""
function get_identity(x)
    x isa AnonymousUser && return (get_anonymous_user(), nothing)
    if x isa QuerySet
        M = model_type(x)
        M <: AbstractBaseUser && return (x, nothing)
        M === Group && return (nothing, x)
    elseif x isa AbstractVector
        isempty(x) && return (nothing, nothing)
        first(x) isa AbstractBaseUser && return (x, nothing)
        first(x) isa Group && return (nothing, x)
    end
    x isa AbstractBaseUser && return (x, nothing)
    x isa Group && return (nothing, x)
    throw(ArgumentError("User/AnonymousUser or Group instance is required (got $(repr(x)))"))
end

"The permissions of a model (an object, a model, a queryset or `\"app.Model\"`): a QuerySet of Permission (django-guardian's `get_perms_for_model`)."
get_perms_for_model(x) = filter(Permission; content_type = guardian_ct(x isa AbstractString ? get_model(x) : x))

"""
    assign_perm(perm, user_or_group, obj = nothing)

Give a user or a group a permission for one object (`obj`), for each object of a queryset or list, or,
without `obj`, for every object (the model-wide permission of `user.user_permissions` / `group.permissions`).
`perm` is `"app.codename"`, a codename of the object's model, or a Permission. Returns the row (rows for
several objects; the Permission without `obj`). Assigning twice is harmless. An `AnonymousUser` means the
anonymous user (`get_anonymous_user`).
"""
function assign_perm(perm, who, obj = nothing)
    require_app("guardian", "assign_perm")
    who = grd_who_assign(who)
    if obj === nothing
        p = guardian_perm(perm, nothing)
        add!(grd_is_group(who) ? who.permissions : who.user_permissions, p)
        clear_perm_cache!(who)
        return p
    end
    if obj isa QuerySet || obj isa AbstractVector
        objs = collect(obj)
        isempty(objs) && return Any[]
        p = guardian_perm(perm, first(objs))
        r = Any[assign_one(p, who, o) for o in objs]
        clear_perm_cache!(who)
        return r
    end
    r = assign_one(guardian_perm(perm, obj), who, obj)
    clear_perm_cache!(who)
    r
end
function assign_one(p::Permission, who, obj)
    if grd_is_group(who)
        R = get_group_obj_perms_model(obj)
        grd_direct(R) ? first(get_or_create(R; group = who, permission = p, content_object = obj)) :
            first(get_or_create(GroupObjectPermission; group = who, permission = p, content_type = guardian_ct(obj), object_pk = obj_pk_text(obj)))
    else
        R = get_user_obj_perms_model(obj)
        grd_direct(R) ? first(get_or_create(R; user = who, permission = p, content_object = obj)) :
            first(get_or_create(UserObjectPermission; user = who, permission = p, content_type = guardian_ct(obj), object_pk = obj_pk_text(obj)))
    end
end

"""
    remove_perm(perm, user_or_group, obj = nothing)

Take back what `assign_perm` gave: for one object, each object of a queryset or list, or (without `obj`)
the model-wide permission.
"""
function remove_perm(perm, who, obj = nothing)
    require_app("guardian", "remove_perm")
    who = grd_who_assign(who)
    if obj === nothing
        p = guardian_perm(perm, nothing)
        remove!(grd_is_group(who) ? who.permissions : who.user_permissions, p)
        clear_perm_cache!(who)
        return nothing
    end
    objs = obj isa QuerySet || obj isa AbstractVector ? collect(obj) : Any[obj]
    isempty(objs) && return nothing
    p = guardian_perm(perm, first(objs))
    M = typeof(first(objs))
    pks = String[obj_pk_text(o) for o in objs]
    rows = grd_is_group(who) ? filter(grd_rows(get_group_obj_perms_model(M), M, pks); group = who) :
                               filter(grd_rows(get_user_obj_perms_model(M), M, pks); user = who)
    delete!(filter(rows; permission = p))
    clear_perm_cache!(who)
    nothing
end

# (codenames from rows of one object)
obj_codenames(qs) = String[string(c) for c in values_list(qs, :permission__codename; flat = true)]
user_obj_rows(u, obj) = filter(grd_rows(get_user_obj_perms_model(obj), obj); user = u)
group_obj_rows(who, obj) = grd_is_group(who) ? filter(grd_rows(get_group_obj_perms_model(obj), obj); group = who) :
                                               filter(grd_rows(get_group_obj_perms_model(obj), obj); group__user = who)

"The codenames assigned to the user themselves for `obj` (not through groups)."
function get_user_perms(u::Union{AbstractBaseUser,AnonymousUser}, obj)
    require_app("guardian", "get_user_perms")
    u = grd_who(u)
    u === nothing && return String[]
    sort!(unique!(obj_codenames(user_obj_rows(u, obj))))
end
"The codenames assigned for `obj` to a group, or to a user's groups."
function get_group_perms(who, obj)
    require_app("guardian", "get_group_perms")
    who = grd_who(who)
    who === nothing && return String[]
    sort!(unique!(obj_codenames(group_obj_rows(who, obj))))
end

"""
    get_perms(user_or_group, obj) -> Vector{String}

The codenames a user (their own and their groups') or a group has for one object. An active superuser has
every permission of the object's model; an inactive user none; an `AnonymousUser` the anonymous user's. With
`GUARDIAN_AUTO_PREFETCH = true`, a user's object permissions are all read on the first call and kept on the
user (until `assign_perm`/`remove_perm` on that user object).
"""
function get_perms(who, obj)
    require_app("guardian", "get_perms")
    who = grd_who(who)
    who === nothing && return String[]
    grd_is_group(who) && return get_group_perms(who, obj)
    user_is_active(who) || return String[]
    ct = guardian_ct(obj)
    user_is_superuser(who) && return sort!(String[string(c) for c in values_list(filter(Permission; content_type = ct), :codename; flat = true)])
    if get(settings, :GUARDIAN_AUTO_PREFETCH, false) === true
        cache = get!(() -> grd_prefetch_all(who), getfield(who, :_cache)::Dict{Symbol,Any}, :_guardian_perms_cache)
        return copy(get(cache, (ct.id, obj_pk_text(obj)), String[]))
    end
    sort!(unique!(vcat(get_user_perms(who, obj), get_group_perms(who, obj))))
end
"(GUARDIAN_AUTO_PREFETCH: every object permission of a user, theirs and their groups', by (content type id, key))"
function grd_prefetch_all(u)
    got = Dict{Tuple{Int,String},Set{String}}()
    add(ctid, pk, code) = push!(get!(Set{String}, got, (Int(ctid), string(pk))), string(code))
    for r in values(filter(UserObjectPermission; user = u), :content_type_id, :object_pk, :permission__codename)
        add(r[:content_type_id], r[:object_pk], r[:permission__codename])
    end
    for r in values(filter(GroupObjectPermission; group__user = u), :content_type_id, :object_pk, :permission__codename)
        add(r[:content_type_id], r[:object_pk], r[:permission__codename])
    end
    for (who, rel) in ((:user, (user = u,)), (:group, (group__user = u,))), R in direct_perm_models(who)
        ctid = get_for_model(direct_perm_target(R, who)).id
        for r in values(filter(objects(R); rel...), :content_object_id, :permission__codename)
            add(ctid, r[:content_object_id], r[:permission__codename])
        end
    end
    Dict{Tuple{Int,String},Vector{String}}(k => sort!(collect(v)) for (k, v) in got)
end

# --- the backend ---

"(the user the backend answers for: an AnonymousUser is the anonymous user; nothing when it can't have object permissions)"
function grd_backend_user(u, obj)
    (obj === nothing || !(obj isa Model) || !is_installed("guardian")) && return nothing
    u isa AnonymousUser && (u = grd_anonymous_or_nothing())
    (u isa AbstractBaseUser && user_is_active(u)) ? u : nothing
end
function backend_has_perm(::ObjectPermissionBackend, u, perm, obj)
    u = grd_backend_user(u, obj)
    u === nothing && return nothing
    s = String(perm)
    if occursin('.', s)
        app, s = split(s, '.'; limit = 2)
        guardian_ct(obj).app_label == app || return nothing
    end
    s in get_perms(u, obj) ? true : nothing
end
function backend_get_all_permissions(::ObjectPermissionBackend, u, obj)
    u = grd_backend_user(u, obj)
    u === nothing && return Set{String}()
    app = guardian_ct(obj).app_label
    Set{String}("$app.$c" for c in get_perms(u, obj))
end
backend_get_user_permissions(::ObjectPermissionBackend, u, obj) =
    (u = grd_backend_user(u, obj); u === nothing ? Set{String}() : Set{String}("$(guardian_ct(obj).app_label).$c" for c in get_user_perms(u, obj)))
backend_get_group_permissions(::ObjectPermissionBackend, u, obj) =
    (u = grd_backend_user(u, obj); u === nothing ? Set{String}() : Set{String}("$(guardian_ct(obj).app_label).$c" for c in get_group_perms(u, obj)))

# --- many objects at once ---

"(the model a permission names, from its content type)"
function perms_model(codes_with_app)
    cts = unique([(app, code) for (app, code) in codes_with_app if app !== nothing])
    isempty(cts) && throw(ArgumentError("get_objects_for_user needs the model (klass) when the permissions have no app label"))
    ms = unique([model_class(get(Permission; content_type__app_label = app, codename = code).content_type) for (app, code) in cts])
    length(ms) == 1 || throw(ArgumentError("The permissions are for different models; pass klass"))
    only(ms)
end
"(the queryset, the model and the codenames a get_objects_for_* call is about)"
function grd_objects_query(perms, klass)
    ps = perms isa AbstractString ? [perms] : collect(perms)
    parsed = [occursin('.', p) ? (String(split(p, '.'; limit = 2)[1]), String(split(p, '.'; limit = 2)[2])) : (nothing, String(p)) for p in ps]
    M = klass === nothing ? perms_model(parsed) : klass isa QuerySet ? model_type(klass) : klass
    qs = klass isa QuerySet ? klass : objects(M)
    ct = get_for_model(M)
    for (app, _) in parsed
        app === nothing || app == ct.app_label || throw(ArgumentError("The permission $app.… isn't for $(ct.app_label).$(ct.model) objects"))
    end
    qs, M, ct, unique([c for (_, c) in parsed])
end
"(the objects with all (or any) of the codenames in the rows of these querysets)"
function grd_objects_from_rows(qs, M, rows, codes, any_perm)
    have = Dict{String,Set{String}}()
    for r in rows
        col = grd_pk_col(model_type(r))
        for row in values(r, col, :permission__codename)
            push!(get!(Set{String}, have, string(row[col])), string(row[:permission__codename]))
        end
    end
    pks = [obj_pk_value(M, k) for (k, s) in have if (any_perm ? !isempty(s) : all(c -> c in s, codes))]
    isempty(pks) ? none(qs) : filter(qs; pk__in = pks)
end

"""
    get_objects_for_user(user, perms; klass = nothing, any_perm = false, use_groups = true,
                         with_superuser = true, accept_global_perms = true) -> QuerySet

The objects the user has the permissions for (all of them, or with `any_perm = true` at least one), as
django-guardian's: `perms` is one permission or a list, `"app.codename"` or (with `klass`, a model or a
queryset to narrow) codenames. An active superuser gets every object, unless `with_superuser = false`. With
`accept_global_perms` (the default), a model-wide permission (ModelBackend's) counts for every object.
`use_groups = false` ignores what the user's groups were given. An `AnonymousUser` has the anonymous user's.
"""
function get_objects_for_user(u, perms; klass = nothing, any_perm::Bool = false, use_groups::Bool = true,
                              with_superuser::Bool = true, accept_global_perms::Bool = true)
    require_app("guardian", "get_objects_for_user")
    qs, M, ct, codes = grd_objects_query(perms, klass)
    isempty(codes) && return qs
    u isa AnonymousUser && (u = grd_anonymous_or_nothing())
    (u isa AbstractBaseUser && user_is_active(u)) || return none(qs)
    with_superuser && user_is_superuser(u) && return qs
    if accept_global_perms
        glob = Set(c for c in codes if has_perm(u, "$(ct.app_label).$c"))
        any_perm && !isempty(glob) && return qs
        codes = [c for c in codes if !(c in glob)]
        isempty(codes) && return qs
    end
    rows = Any[filter(grd_rows_model(get_user_obj_perms_model(M), M); user = u, permission__codename__in = codes)]
    use_groups && push!(rows, filter(grd_rows_model(get_group_obj_perms_model(M), M); group__user = u, permission__codename__in = codes))
    grd_objects_from_rows(qs, M, rows, codes, any_perm)
end

"""
    get_objects_for_group(group, perms; klass = nothing, any_perm = false, accept_global_perms = true) -> QuerySet

django-guardian's: the objects a group has the permissions for, as `get_objects_for_user`. With
`accept_global_perms`, the group's model-wide permissions (`group.permissions`) count for every object.
"""
function get_objects_for_group(g::Group, perms; klass = nothing, any_perm::Bool = false, accept_global_perms::Bool = true)
    require_app("guardian", "get_objects_for_group")
    qs, M, ct, codes = grd_objects_query(perms, klass)
    isempty(codes) && return qs
    if accept_global_perms
        glob = Set(string(c) for c in values_list(filter(g.permissions; content_type = ct, codename__in = codes), :codename; flat = true))
        any_perm && !isempty(glob) && return qs
        codes = [c for c in codes if !(c in glob)]
        isempty(codes) && return qs
    end
    rows = Any[filter(grd_rows_model(get_group_obj_perms_model(M), M); group = g, permission__codename__in = codes)]
    grd_objects_from_rows(qs, M, rows, codes, any_perm)
end

"""
    get_users_with_perms(obj; attach_perms = false, with_superusers = false, with_group_users = true,
                         only_with_perms_in = nothing)

The users with any permission for `obj` (theirs or, with `with_group_users`, their groups'): a QuerySet, or
with `attach_perms = true` a Dict of user => codenames. `with_superusers` adds the active superusers;
`only_with_perms_in` (codenames) narrows to those permissions.
"""
function get_users_with_perms(obj; attach_perms::Bool = false, with_superusers::Bool = false, with_group_users::Bool = true,
                              only_with_perms_in = nothing)
    require_app("guardian", "get_users_with_perms")
    ct = guardian_ct(obj)
    narrow(qs) = only_with_perms_in === nothing ? qs : filter(qs; permission__codename__in = collect(only_with_perms_in))
    U = get_user_model()
    perms = Dict{Any,Set{String}}()
    for r in values(narrow(grd_rows(get_user_obj_perms_model(obj), obj)), :user_id, :permission__codename)
        push!(get!(Set{String}, perms, r[:user_id]), string(r[:permission__codename]))
    end
    if with_group_users
        gp = Dict{Any,Set{String}}()
        for r in values(narrow(grd_rows(get_group_obj_perms_model(obj), obj)), :group_id, :permission__codename)
            push!(get!(Set{String}, gp, r[:group_id]), string(r[:permission__codename]))
        end
        for (gid, cs) in gp, uid in values_list(filter(U; groups__id = gid), :id; flat = true)
            union!(get!(Set{String}, perms, uid), cs)
        end
    end
    if with_superusers
        allp = Set{String}(string(c) for c in values_list(filter(Permission; content_type = ct), :codename; flat = true))
        for uid in values_list(filter(U; is_superuser = true, is_active = true), :id; flat = true)
            union!(get!(Set{String}, perms, uid), allp)
        end
    end
    qs = isempty(perms) ? none(objects(U)) : filter(objects(U); id__in = collect(keys(perms)))
    attach_perms || return qs
    Dict{Any,Vector{String}}(u => sort!(collect(perms[u.id])) for u in qs)
end

"The groups with any permission for `obj`: a QuerySet, or with `attach_perms = true` a Dict of group => codenames."
function get_groups_with_perms(obj; attach_perms::Bool = false)
    require_app("guardian", "get_groups_with_perms")
    perms = Dict{Any,Set{String}}()
    for r in values(grd_rows(get_group_obj_perms_model(obj), obj), :group_id, :permission__codename)
        push!(get!(Set{String}, perms, r[:group_id]), string(r[:permission__codename]))
    end
    qs = isempty(perms) ? none(objects(Group)) : filter(objects(Group); id__in = collect(keys(perms)))
    attach_perms || return qs
    Dict{Any,Vector{String}}(g => sort!(collect(perms[g.id])) for g in qs)
end

"""
    checker = ObjectPermissionChecker(user_or_group)
    prefetch_perms!(checker, plates)                  # two queries for the whole list
    has_perm(checker, "change_plate", plate)          # then none
    get_perms(checker, plate)

Remembers each object's permissions for one user or group, as django-guardian's: a list page that checks
every row asks the database once (with `prefetch_perms!`) instead of once a row.
"""
mutable struct ObjectPermissionChecker
    who::Any
    cache::Dict{Tuple{Int,String},Vector{String}}
end
ObjectPermissionChecker(who) = ObjectPermissionChecker(check_who(who), Dict{Tuple{Int,String},Vector{String}}())
function get_perms(c::ObjectPermissionChecker, obj)
    c.who === nothing && return String[]
    key = (guardian_ct(obj).id, obj_pk_text(obj))
    get!(() -> get_perms(c.who, obj), c.cache, key)
end
function has_perm(c::ObjectPermissionChecker, perm::AbstractString, obj)
    s = String(perm)
    occursin('.', s) && ((app, s) = split(s, '.'; limit = 2); guardian_ct(obj).app_label == app || return false)
    s in get_perms(c, obj)
end
"Load the permissions of many objects (of one model) into the checker at once."
function prefetch_perms!(c::ObjectPermissionChecker, objs)
    os = collect(objs)
    (isempty(os) || c.who === nothing) && return c
    M = typeof(first(os))
    ct = guardian_ct(first(os))
    pks = unique(String[obj_pk_text(o) for o in os])
    who = c.who
    if who isa AbstractBaseUser && (!user_is_active(who) || user_is_superuser(who))
        all = user_is_active(who) ? sort!(String[string(x) for x in values_list(filter(Permission; content_type = ct), :codename; flat = true)]) : String[]
        foreach(k -> c.cache[(ct.id, k)] = all, pks)
        return c
    end
    got = Dict{String,Set{String}}(k => Set{String}() for k in pks)
    GR = get_group_obj_perms_model(M)
    rows = grd_is_group(who) ? Any[filter(grd_rows(GR, M, pks); group = who)] :
           Any[filter(grd_rows(get_user_obj_perms_model(M), M, pks); user = who), filter(grd_rows(GR, M, pks); group__user = who)]
    for r in rows
        col = grd_pk_col(model_type(r))
        for row in values(r, col, :permission__codename)
            push!(got[string(row[col])], string(row[:permission__codename]))
        end
    end
    foreach(((k, s),) -> c.cache[(ct.id, k)] = sort!(collect(s)), got)
    c
end

"""
    clean_orphan_obj_perms() -> number of rows removed

Delete the object permissions whose object no longer exists (`manage.jl clean_orphan_obj_perms`).
"""
function clean_orphan_obj_perms()
    require_app("guardian", "clean_orphan_obj_perms")
    n = 0
    for R in (UserObjectPermission, GroupObjectPermission)
        for ctid in unique(values_list(objects(R), :content_type_id; flat = true))
            ct = get_for_id(ctid)
            M = model_class(ct)
            stored = unique(String[string(k) for k in values_list(filter(R; content_type = ct), :object_pk; flat = true)])
            alive = M === nothing ? Set{String}() :
                    Set{String}(string(k) for k in values_list(filter(base_objects(M); pk__in = [obj_pk_value(M, k) for k in stored]), :pk; flat = true))
            gone = [k for k in stored if !(k in alive)]
            isempty(gone) && continue
            n += count(filter(R; content_type = ct, object_pk__in = gone))
            delete!(filter(R; content_type = ct, object_pk__in = gone))
        end
    end
    n
end

# --- views: decorators and mixins ---

"""
    get_40x_or_nothing(req, perms; obj = nothing, login_url = nothing, redirect_field_name = "next",
                       return_403 = false, return_404 = false, accept_global_perms = false, any_perm = false)

django-guardian's `get_40x_or_None`: `nothing` when the user has the permissions (for `obj`; with
`accept_global_perms`, model-wide ones count first), else the response: 403 with `return_403` (the template
`GUARDIAN_TEMPLATE_403` with `GUARDIAN_RENDER_403 = true`, a `PermissionDenied` with `GUARDIAN_RAISE_403 = true`),
404 likewise with `return_404` (`GUARDIAN_RENDER_404`/`GUARDIAN_TEMPLATE_404`/`GUARDIAN_RAISE_404`), else the
login page.
"""
function get_40x_or_nothing(req, perms; obj = nothing, login_url = nothing, redirect_field_name = "next", return_403::Bool = false,
                            return_404::Bool = false, accept_global_perms::Bool = false, any_perm::Bool = false,
                            permission_denied_message = "")
    s(k, d) = get(settings, k, d)
    (s(:GUARDIAN_RENDER_403, false) === true && s(:GUARDIAN_RAISE_403, false) === true) &&
        throw(ImproperlyConfigured("Cannot use both GUARDIAN_RENDER_403 AND GUARDIAN_RAISE_403 - only one of this config may be True"))
    (s(:GUARDIAN_RENDER_404, false) === true && s(:GUARDIAN_RAISE_404, false) === true) &&
        throw(ImproperlyConfigured("Cannot use both GUARDIAN_RENDER_404 AND GUARDIAN_RAISE_404 - only one of this config may be True"))
    u = req.user
    test(o) = any_perm ? any(p -> has_perm(u, p; obj = o), perms) : all(p -> has_perm(u, p; obj = o), perms)
    ok = accept_global_perms && test(nothing)
    ok = ok || test(obj)
    ok && return nothing
    if return_403
        s(:GUARDIAN_RENDER_403, false) === true &&
            return render(req, s(:GUARDIAN_TEMPLATE_403, "403.html"), Dict{String,Any}("exception" => permission_denied_message); status = 403)
        s(:GUARDIAN_RAISE_403, false) === true && throw(PermissionDenied(string(permission_denied_message)))
        return HttpResponseForbidden()
    end
    if return_404
        s(:GUARDIAN_RENDER_404, false) === true && return render(req, s(:GUARDIAN_TEMPLATE_404, "404.html"); status = 404)
        s(:GUARDIAN_RAISE_404, false) === true && throw(Http404("Not found"))
        return HttpResponseNotFound()
    end
    redirect_to_login(req, something(login_url, settings.LOGIN_URL); redirect_field_name = redirect_field_name)
end

"(the object a guardian decorator checks: (Model or \"app.Model\" or queryset, lookup, view kwarg, lookup, view kwarg...))"
function grd_lookup_object(lookup, kw)
    M = first(lookup)
    M isa AbstractString && (count('.', M) == 1 ||
        throw(ArgumentError("If model should be looked up from string it needs format: 'app_label.ModelClass'")); M = get_model(M))
    (M isa Type && M <: Model) || M isa QuerySet ||
        throw(ArgumentError("First lookup argument must always be a model, string pointing at app/model or queryset. Given: $(repr(M))"))
    rest = collect(lookup)[2:end]
    iseven(length(rest)) || throw(ArgumentError("Lookup variables must be provided as pairs of lookup_string and view_arg"))
    q = Pair{Symbol,Any}[]
    for i in 1:2:length(rest)
        arg = Symbol(rest[i+1])
        haskey(kw, arg) || throw(ArgumentError("Argument $arg was not passed into view function"))
        push!(q, Symbol(rest[i]) => kw[arg])
    end
    get_object_or_404(M; q...)
end

"""
    guardian_permission_required(perm, lookup = nothing; login_url, redirect_field_name = "next",
                                 return_403 = false, return_404 = false, accept_global_perms = false)(view)
    permission_required(perm, (Model, "lookup", "view_kwarg", ...); kw...)(view)

django-guardian's `permission_required`: checks `perm` for the object the view's URL names, which the
`lookup` tuple says how to find, `(Post, "slug", "slug")` (`get_object_or_404(Post; slug = kw[:slug])`; more
pairs narrow it, a model may be `"app.Model"` or a queryset). Without a lookup it's the model-wide permission.
Refused: the login page, or 403 / 404 (see `get_40x_or_nothing`). `accept_global_perms`: a model-wide
permission is enough. `permission_required_or_403` and `permission_required_or_404` set `return_403`/`return_404`.
"""
function guardian_permission_required(perm, lookup = nothing; login_url = nothing, redirect_field_name = "next",
                                      return_403::Bool = false, return_404::Bool = false, accept_global_perms::Bool = false)
    perm isa AbstractString || throw(ArgumentError("First argument must be in format: 'app_label.codename or a callable which return similar string'"))
    function (view)
        w = function (req; kw...)
            obj = lookup === nothing || isempty(lookup) ? nothing : grd_lookup_object(lookup, Dict{Symbol,Any}(kw))
            r = get_40x_or_nothing(req, [String(perm)]; obj = obj, login_url = login_url, redirect_field_name = redirect_field_name,
                                   return_403 = return_403, return_404 = return_404, accept_global_perms = accept_global_perms)
            r === nothing ? view(req; kw...) : r
        end
        propagate_flags!(w, view)
    end
end
permission_required(perm::AbstractString, lookup::Tuple; kw...) = guardian_permission_required(perm, lookup; kw...)
"`permission_required_or_403(perm, lookup = nothing; kw...)`: `guardian_permission_required` with `return_403 = true`."
permission_required_or_403(perm, lookup = nothing; kw...) = guardian_permission_required(perm, lookup; kw..., return_403 = true)
"`permission_required_or_404(perm, lookup = nothing; kw...)`: `guardian_permission_required` with `return_404 = true`."
permission_required_or_404(perm, lookup = nothing; kw...) = guardian_permission_required(perm, lookup; kw..., return_404 = true)

"""
    ListView(Post; PermissionListMixin("blog.view_post")...)

django-guardian's `PermissionListMixin`: a list view's options whose `get_queryset` keeps only the objects the
user has the permissions for (`get_objects_for_user` on the view's queryset): `any_perm`, `accept_global_perms`
(default true), `use_groups` and `with_superuser` as its; `get_queryset` (a hook of your own) narrows first.
(For one object, use a view's `object_permission_required` option: django-guardian's PermissionRequiredMixin.)
"""
function PermissionListMixin(perms; any_perm::Bool = false, accept_global_perms::Bool = true, use_groups::Bool = true,
                             with_superuser::Bool = true, get_queryset = nothing)
    ps = perms isa AbstractString ? [String(perms)] : String.(collect(perms))
    (get_queryset = v -> get_objects_for_user(v.request.user, ps;
                             klass = get_queryset === nothing ? default_hook(:get_queryset, v) : get_queryset(v),
                             any_perm = any_perm, accept_global_perms = accept_global_perms, use_groups = use_groups,
                             with_superuser = with_superuser),)
end

# --- forms ---

const OBJ_PERMS_FORMS = WeakKeyDict{Form,Any}()       # form => (user or group, object, choices)
const OBJ_PERMS_FORMS_LOCK = ReentrantLock()
"(the object permissions form: one `permissions` field of the model's permissions, the current ones checked)"
function obj_perms_form(who, obj, data, initial_perms, name; widget = nothing, required::Bool = false, label = gettext("Permissions"),
                        prefix = "")
    choices = [string(p.codename) => string(p.name) for p in get_perms_for_model(obj)]
    f = MultipleChoiceField(choices; label = label, required = required,
                            widget = widget === nothing ? SelectMultiple() : widget)
    form = Form([:permissions => f]; data = data, initial = Dict(:permissions => initial_perms), name = name, prefix = prefix)
    form.instance = obj
    lock(() -> OBJ_PERMS_FORMS[form] = (who, obj, choices), OBJ_PERMS_FORMS_LOCK)
    form
end
"""
    form = UserObjectPermissionsForm(user, obj; data = req.POST, widget = nothing, required = false)
    is_valid(form) && save_obj_perms!(form)

django-guardian's: a form with one field, `permissions` (the object's model's permissions; those the user has
for `obj` checked); `save_obj_perms!` assigns the chosen ones and removes the others. `widget` (a
`SelectMultiple` by default, e.g. `CheckboxSelectMultiple()`) and `required` as its hooks.
"""
UserObjectPermissionsForm(user, obj; data = nothing, kw...) =
    obj_perms_form(grd_who_assign(user), obj, data, get_user_perms(grd_who_assign(user), obj), "UserObjectPermissionsForm"; kw...)
"`GroupObjectPermissionsForm(group, obj; data)`: as UserObjectPermissionsForm, for a group's permissions."
GroupObjectPermissionsForm(group::Group, obj; data = nothing, kw...) =
    obj_perms_form(group, obj, data, get_group_perms(group, obj), "GroupObjectPermissionsForm"; kw...)
"Save an object permissions form's choices (after `is_valid`): assign the chosen permissions, remove the others."
function save_obj_perms!(form::Form)
    t = lock(() -> get(OBJ_PERMS_FORMS, form, nothing), OBJ_PERMS_FORMS_LOCK)
    t === nothing && throw(ArgumentError("save_obj_perms! needs a UserObjectPermissionsForm or GroupObjectPermissionsForm"))
    who, obj, choices = t
    perms = Set{String}(string(x) for x in something(get(form.cleaned_data, :permissions, nothing), String[]))
    model_perms = Set{String}(first.(choices))
    init = Set{String}(grd_is_group(who) ? get_group_perms(who, obj) : get_user_perms(who, obj))
    for p in intersect(setdiff(model_perms, perms), init)
        remove_perm(p, who, obj)
    end
    for p in setdiff(perms, init)
        assign_perm(p, who, obj)
    end
    form
end

# --- the admin: GuardedModelAdmin ---

"""
    GuardedModelAdmin(Project; user_can_access_owned_objects_only = false, user_owned_objects_field = :user,
                      user_can_access_owned_by_group_objects_only = false, group_owned_objects_field = :group,
                      user_can_access_permitted_objects_only = false, permitted_objects_perms = (),
                      permitted_objects_any_perm = true, permitted_objects_accept_global_perms = false,
                      include_object_permissions_urls = true, check_object_permissions = false, admin options...)

django-guardian's GuardedModelAdmin: registers the model with the admin (`Admin.register!`, which takes the
other options) and adds an "Object permissions" page to each object's change form (`<id>/permissions/`): the
users and groups with permissions for it, and a page for each (`permissions/user-manage/<id>/`,
`permissions/group-manage/<id>/`) to choose theirs. The pages need the model's change permission.

For staff who aren't superusers, the change list (and every page) shows only the objects
`user_can_access_owned_objects_only` (whose `user_owned_objects_field` is the user),
`user_can_access_owned_by_group_objects_only` (whose `group_owned_objects_field` is one of the user's groups)
and `user_can_access_permitted_objects_only` (that the user has `permitted_objects_perms` for, as
`get_objects_for_user`) allow. With `check_object_permissions = true`, the admin's view/change/delete checks for one object count the user's permissions for it, and those
for the change list count a permission for any object. `reinforced = true` is django-guardian's
ReinforcedGuardedModelAdmin: the permissions pages also need `guardian.view_userobjectpermission` and
`guardian.view_groupobjectpermission` (the list) or `guardian.change_userobjectpermission` /
`guardian.change_groupobjectpermission` (one user's or group's).
"""
function GuardedModelAdmin(T::Type; user_can_access_owned_objects_only::Bool = false, user_owned_objects_field = :user,
                           user_can_access_owned_by_group_objects_only::Bool = false, group_owned_objects_field = :group,
                           user_can_access_permitted_objects_only::Bool = false, permitted_objects_perms = (),
                           permitted_objects_any_perm::Bool = true, permitted_objects_accept_global_perms::Bool = false,
                           include_object_permissions_urls::Bool = true, check_object_permissions::Bool = false,
                           reinforced::Bool = false, queryset = nothing, urls = Any[], change_form_template = nothing,
                           has_view_permission = nothing, has_change_permission = nothing, has_delete_permission = nothing,
                           has_add_permission = nothing, site = Admin.site, kw...)
    base = queryset
    perms = permitted_objects_perms isa AbstractString ? [String(permitted_objects_perms)] : String.(collect(permitted_objects_perms))
    guarded_qs = function (req)
        qs = base === nothing ? objects(T) : base(req)
        u = req.user
        (u isa AbstractBaseUser && user_is_superuser(u)) && return qs
        user_can_access_permitted_objects_only &&
            (qs = get_objects_for_user(u, perms; klass = qs, any_perm = permitted_objects_any_perm,
                                       accept_global_perms = permitted_objects_accept_global_perms))
        user_can_access_owned_objects_only && (qs = filter(qs; (Symbol(user_owned_objects_field) => u,)...))
        user_can_access_owned_by_group_objects_only &&
            (qs = distinct(filter(qs; (Symbol(string(group_owned_objects_field), "__user") => u,)...)))
        qs
    end
    checked(action, given) = given !== nothing ? given : !check_object_permissions ? nothing :
        function (req, obj)
            p = perm_name(T, action)
            has_perm(req.user, p) && return true
            obj === nothing ? exists(get_objects_for_user(req.user, p; klass = T, accept_global_perms = false)) :
                              has_perm(req.user, p; obj = obj)
        end
    app, slug = modelmeta(T).app, lowercase(string(nameof(T)))
    extra = collect(Any, urls)
    if include_object_permissions_urls
        append!(extra, Any[
            path("<str:id>/permissions/", (req; id) -> obj_perms_manage_view(req, T, site, id; reinforced); name = "$(app)_$(slug)_permissions"),
            path("<str:id>/permissions/user-manage/<str:user_id>/", (req; id, user_id) -> obj_perms_manage_who_view(req, T, site, id, :user, user_id; reinforced);
                 name = "$(app)_$(slug)_permissions_manage_user"),
            path("<str:id>/permissions/group-manage/<str:group_id>/", (req; id, group_id) -> obj_perms_manage_who_view(req, T, site, id, :group, group_id; reinforced);
                 name = "$(app)_$(slug)_permissions_manage_group")])
    end
    Admin.register!(T; queryset = guarded_qs, urls = extra, site = site,
                    change_form_template = change_form_template === nothing && include_object_permissions_urls ?
                                           "admin/guardian/model/change_form.html" : change_form_template,
                    has_view_permission = checked(:view, has_view_permission), has_change_permission = checked(:change, has_change_permission),
                    has_delete_permission = checked(:delete, has_delete_permission), has_add_permission = has_add_permission, kw...)
end

"""
    GuardedInlineAdminMixin(inline) -> InlineAdmin

django-guardian's GuardedInlineAdminMixin: the inline (an `Admin.TabularInline` or `Admin.StackedInline`) with its
add/view/change/delete checks asking for the inline model's permission (`<app>.add_<model>` ...) for the object the
admin gives them (the parent, or `nothing` on the add page: then the permission itself), so an object permission
counts: `inlines = [GuardedInlineAdminMixin(Admin.StackedInline(Profile; extra = 0))]`. Checks the inline was given
stay its own.
"""
function GuardedInlineAdminMixin(ia::Admin.InlineAdmin)
    opts = copy(ia.options)
    for action in (:add, :view, :change, :delete)
        k = Symbol(:has_, action, :_permission)
        haskey(opts, k) && continue
        p = perm_name(ia.model, action)
        opts[k] = (req, obj) -> obj === nothing ? has_perm(req.user, p) : has_perm(req.user, p; obj = obj)
    end
    Admin.InlineAdmin(ia.model, ia.fields, ia.extra, ia.can_delete, ia.fk, ia.max_num, ia.style, ia.ordering, opts)
end

"(a guardian admin page's object, after the change permission checks: the ModelAdmin and the object, or a redirect)"
function grd_admin_object(req, T, site, id, reinforced_perms)
    ma = Admin.get_model_admin(T; site = site)
    index = HttpResponseRedirect(reverse_url("admin:index"))
    (Admin.can(req, ma, :change) && all(p -> has_perm(req.user, p), reinforced_perms)) || return (ma, nothing, index)
    pk = parse_pk(T, Admin.admin_unquote(string(id)))
    obj = pk === nothing ? nothing : first(filter(Admin.admin_queryset(ma, req); pk = pk))
    obj === nothing && throw(Http404("No $(modelmeta(T).verbose_name) matches the given query."))
    Admin.can(req, ma, :change, obj) || return (ma, obj, index)
    (ma, obj, nothing)
end
grd_admin_url(T, which, args...; kw...) = reverse_url("admin:$(modelmeta(T).app)_$(lowercase(string(nameof(T))))_$which"; kw...)

"(the user and group pickers of the object permissions page)"
function grd_select_form(kind::Symbol, data)
    f = kind === :user ? CharField(; label = gettext("User identification"), max_length = 200) : CharField(; label = gettext("Group"), max_length = 80)
    clean = function (form)
        v = get(form.cleaned_data, kind, nothing)
        v === nothing && return
        if kind === :user
            U = get_user_model()
            x = first(filter(objects(U); (username_field(U) => strip(string(v)),)...))
            x === nothing ? add_error!(form, :user, gettext("This user does not exist")) : (form.cleaned_data[:user] = x)
        else
            x = first(filter(Group; name = strip(string(v))))
            x === nothing ? add_error!(form, :group, gettext("This group does not exist")) : (form.cleaned_data[:group] = x)
        end
    end
    Form([kind => f]; data = data, clean = clean, name = kind === :user ? "UserManage" : "GroupManage")
end

"The admin's object permissions page (django-guardian's `obj_perms_manage_view`)."
function obj_perms_manage_view(req, T, site, id; reinforced::Bool = false)
    ma, obj, refused = grd_admin_object(req, T, site, id,
                                        reinforced ? ("guardian.view_userobjectpermission", "guardian.view_groupobjectpermission") : ())
    refused === nothing || return refused
    post = req.method == "POST"
    user_form = grd_select_form(:user, post && haskey(req.POST, "submit_manage_user") ? req.POST : nothing)
    group_form = grd_select_form(:group, post && haskey(req.POST, "submit_manage_group") ? req.POST : nothing)
    if post && haskey(req.POST, "submit_manage_user") && is_valid(user_form)
        return HttpResponseRedirect(grd_admin_url(T, "permissions_manage_user"; id = id, user_id = string(user_form.cleaned_data[:user].pk)))
    elseif post && haskey(req.POST, "submit_manage_group") && is_valid(group_form)
        return HttpResponseRedirect(grd_admin_url(T, "permissions_manage_group"; id = id, group_id = string(group_form.cleaned_data[:group].pk)))
    end
    users = sort!([(u, ps) for (u, ps) in get_users_with_perms(obj; attach_perms = true, with_group_users = false)]; by = x -> get_username(x[1]))
    groups = sort!([(g, ps) for (g, ps) in get_groups_with_perms(obj; attach_perms = true)]; by = x -> x[1].name)
    ctx = Admin.base_context(req, gettext("Object permissions"))
    merge!(ctx, Dict{String,Any}("opts" => Admin.opts(ma), "object" => obj, "original" => obj, "object_display" => Admin.object_display(obj),
                                 "change_url" => reverse_url("admin:change"; app = ma.app, model = ma.slug, id = Admin.admin_pk(obj)),
                                 "model_perms" => [(string(p.codename), string(p.name)) for p in get_perms_for_model(obj)],
                                 "users_perms" => [Dict{String,Any}("user" => u, "perms" => ps,
                                                                    "url" => grd_admin_url(T, "permissions_manage_user"; id = id, user_id = string(u.pk))) for (u, ps) in users],
                                 "groups_perms" => [Dict{String,Any}("group" => g, "perms" => ps,
                                                                     "url" => grd_admin_url(T, "permissions_manage_group"; id = id, group_id = string(g.pk))) for (g, ps) in groups],
                                 "user_form" => user_form, "group_form" => group_form))
    render(req, "admin/guardian/model/obj_perms_manage.html", ctx)
end

"The admin's page for one user's (or group's) permissions for an object (django-guardian's `obj_perms_manage_user_view`/`_group_view`)."
function obj_perms_manage_who_view(req, T, site, id, kind::Symbol, who_id; reinforced::Bool = false)
    ma, obj, refused = grd_admin_object(req, T, site, id, reinforced ? ("guardian.change_$(kind)objectpermission",) : ())
    refused === nothing || return refused
    M = kind === :user ? get_user_model() : Group
    k = tryparse(Int, string(who_id))
    who = k === nothing ? nothing : first(filter(objects(M); pk = k))
    who === nothing && throw(Http404("No such $(kind)"))
    data = req.method == "POST" ? req.POST : nothing
    form = kind === :user ? UserObjectPermissionsForm(who, obj; data = data, widget = CheckboxSelectMultiple()) :
                            GroupObjectPermissionsForm(who, obj; data = data, widget = CheckboxSelectMultiple())
    if data !== nothing && is_valid(form)
        save_obj_perms!(form)
        message!(req, :success, gettext("Permissions saved."))
        return HttpResponseRedirect(grd_admin_url(T, kind === :user ? "permissions_manage_user" : "permissions_manage_group";
                                                  id = id, (kind === :user ? :user_id : :group_id) => string(who_id)))
    end
    ctx = Admin.base_context(req, kind === :user ? gettext("Manage user object permissions") : gettext("Manage group object permissions"))
    merge!(ctx, Dict{String,Any}("opts" => Admin.opts(ma), "object" => obj, "original" => obj, "object_display" => Admin.object_display(obj),
                                 "change_url" => reverse_url("admin:change"; app = ma.app, model = ma.slug, id = Admin.admin_pk(obj)),
                                 "permissions_url" => grd_admin_url(T, "permissions"; id = id),
                                 string(kind, "_obj") => who, "who" => who, "kind" => string(kind), "form" => form))
    render(req, kind === :user ? "admin/guardian/model/obj_perms_manage_user.html" : "admin/guardian/model/obj_perms_manage_group.html", ctx)
end

"`{% get_obj_perms user for obj as \"perms\" %}`: the codenames, for `{% if \"change_plate\" in perms %}`."
function tag_get_obj_perms(p, t)
    bits = split_contents(t.contents)
    length(bits) == 6 && bits[3] == "for" && bits[5] == "as" ||
        throw(TemplateSyntaxError("get_obj_perms tag should be in format {% get_obj_perms user/group for obj as \"context_var\" %}"))
    var = strip(bits[6], ['"', '\''])
    SimpleTagNode((who, obj) -> who === nothing ? String[] : get_perms(who, obj), false,
                  [parse_filter_expr(bits[2]), parse_filter_expr(bits[4])], Tuple{String,FilterExpr}[], String(var))
end
const GUARDIAN_TAGS = tag!(TagLibrary("guardian_tags"), "get_obj_perms", tag_get_obj_perms)

const GUARDIAN_APP = App("guardian"; name = "juango.guardian", verbose_name = "Object Permissions", requires = ["auth", "contenttypes"],
                         ready = function ()
    if is_installed("admin")
        Admin.is_registered(UserObjectPermission) ||
            Admin.register!(UserObjectPermission; list_display = [:user, :permission, :content_type, :object_pk],
                            list_filter = [:content_type], search_fields = ["user__username", "object_pk", "permission__codename"])
        Admin.is_registered(GroupObjectPermission) ||
            Admin.register!(GroupObjectPermission; list_display = [:group, :permission, :content_type, :object_pk],
                            list_filter = [:content_type], search_fields = ["group__name", "object_pk", "permission__codename"])
    end
    register_command!("clean_orphan_obj_perms"; help = "Remove object permissions whose objects no longer exist") do opts
        n = clean_orphan_obj_perms()
        println(cmd_stdout(), "Removed $n object permission entries with no targets")
    end
end)

# (migrate creates the anonymous user, as django-guardian's post_migrate receiver)
function guardian_post_migrate(label; database = "default", kw...)
    label == "guardian" && is_installed("guardian") && migrate_allowed(database, "guardian") && create_anonymous_user!()
    nothing
end
connect!(post_migrate, guardian_post_migrate; dispatch_uid = :juango_guardian_anonymous_user)
