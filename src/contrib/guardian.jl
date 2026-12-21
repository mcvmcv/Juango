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

grd_is_group(who) = who isa Group
function check_who(who)
    who isa AbstractBaseUser || who isa Group || throw(ArgumentError("Expected a user or a group, got $(typeof(who))"))
    who
end
clear_perm_cache!(u) = u isa AbstractBaseUser && (c = getfield(u, :_cache)::Dict{Symbol,Any};
                                               foreach(k -> delete!(c, k), (:_perm_cache, :_user_perm_cache, :_group_perm_cache)))

"""
    assign_perm(perm, user_or_group, obj = nothing)

Give a user or a group a permission for one object (`obj`), for each object of a queryset or list, or,
without `obj`, for every object (the model-wide permission of `user.user_permissions` / `group.permissions`).
`perm` is `"app.codename"`, a codename of the object's model, or a Permission. Returns the row (rows for
several objects; the Permission without `obj`). Assigning twice is harmless.
"""
function assign_perm(perm, who, obj = nothing)
    require_app("guardian", "assign_perm")
    check_who(who)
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
        return Any[assign_one(p, who, o) for o in objs]
    end
    assign_one(guardian_perm(perm, obj), who, obj)
end
function assign_one(p::Permission, who, obj)
    ct = guardian_ct(obj)
    grd_is_group(who) ?
        first(get_or_create(GroupObjectPermission; group = who, permission = p, content_type = ct, object_pk = obj_pk_text(obj))) :
        first(get_or_create(UserObjectPermission; user = who, permission = p, content_type = ct, object_pk = obj_pk_text(obj)))
end

"""
    remove_perm(perm, user_or_group, obj = nothing)

Take back what `assign_perm` gave: for one object, each object of a queryset or list, or (without `obj`)
the model-wide permission.
"""
function remove_perm(perm, who, obj = nothing)
    require_app("guardian", "remove_perm")
    check_who(who)
    if obj === nothing
        p = guardian_perm(perm, nothing)
        remove!(grd_is_group(who) ? who.permissions : who.user_permissions, p)
        clear_perm_cache!(who)
        return nothing
    end
    objs = obj isa QuerySet || obj isa AbstractVector ? collect(obj) : Any[obj]
    isempty(objs) && return nothing
    p = guardian_perm(perm, first(objs))
    pks = String[obj_pk_text(o) for o in objs]
    rows = grd_is_group(who) ? filter(GroupObjectPermission; group = who) : filter(UserObjectPermission; user = who)
    delete!(filter(rows; permission = p, content_type = guardian_ct(first(objs)), object_pk__in = pks))
    nothing
end

# (codenames from rows of one object)
obj_codenames(qs) = String[string(c) for c in values_list(qs, :permission__codename; flat = true)]
user_obj_rows(u, ct, pk) = filter(UserObjectPermission; user = u, content_type = ct, object_pk = pk)
group_obj_rows(who, ct, pk) = grd_is_group(who) ? filter(GroupObjectPermission; group = who, content_type = ct, object_pk = pk) :
                                              filter(GroupObjectPermission; group__user = who, content_type = ct, object_pk = pk)

"The codenames assigned to the user themselves for `obj` (not through groups)."
get_user_perms(u::AbstractBaseUser, obj) = (require_app("guardian", "get_user_perms");
                                        sort!(unique!(obj_codenames(user_obj_rows(u, guardian_ct(obj), obj_pk_text(obj))))))
"The codenames assigned for `obj` to a group, or to a user's groups."
get_group_perms(who, obj) = (require_app("guardian", "get_group_perms"); check_who(who);
                             sort!(unique!(obj_codenames(group_obj_rows(who, guardian_ct(obj), obj_pk_text(obj))))))

"""
    get_perms(user_or_group, obj) -> Vector{String}

The codenames a user (their own and their groups') or a group has for one object. An active superuser has
every permission of the object's model; an inactive user none.
"""
function get_perms(who, obj)
    require_app("guardian", "get_perms")
    check_who(who)
    grd_is_group(who) && return get_group_perms(who, obj)
    user_is_active(who) || return String[]
    ct = guardian_ct(obj)
    user_is_superuser(who) && return sort!(String[string(c) for c in values_list(filter(Permission; content_type = ct), :codename; flat = true)])
    sort!(unique!(vcat(get_user_perms(who, obj), get_group_perms(who, obj))))
end

# --- the backend ---

function backend_has_perm(::ObjectPermissionBackend, u, perm, obj)
    (obj === nothing || !(obj isa Model) || !(u isa AbstractBaseUser) || !user_is_active(u) || !is_installed("guardian")) && return nothing
    s = String(perm)
    if occursin('.', s)
        app, s = split(s, '.'; limit = 2)
        guardian_ct(obj).app_label == app || return nothing
    end
    s in get_perms(u, obj) ? true : nothing
end
function backend_get_all_permissions(::ObjectPermissionBackend, u, obj)
    (obj === nothing || !(obj isa Model) || !(u isa AbstractBaseUser) || !user_is_active(u) || !is_installed("guardian")) && return Set{String}()
    app = guardian_ct(obj).app_label
    Set{String}("$app.$c" for c in get_perms(u, obj))
end
backend_get_user_permissions(::ObjectPermissionBackend, u, obj) =
    obj isa Model && u isa AbstractBaseUser && user_is_active(u) && is_installed("guardian") ?
        Set{String}("$(guardian_ct(obj).app_label).$c" for c in get_user_perms(u, obj)) : Set{String}()
backend_get_group_permissions(::ObjectPermissionBackend, u, obj) =
    obj isa Model && u isa AbstractBaseUser && user_is_active(u) && is_installed("guardian") ?
        Set{String}("$(guardian_ct(obj).app_label).$c" for c in get_group_perms(u, obj)) : Set{String}()

# --- many objects at once ---

"(the model a permission names, from its content type)"
function perms_model(codes_with_app)
    cts = unique([(app, code) for (app, code) in codes_with_app if app !== nothing])
    isempty(cts) && throw(ArgumentError("get_objects_for_user needs the model (klass) when the permissions have no app label"))
    ms = unique([model_class(get(Permission; content_type__app_label = app, codename = code).content_type) for (app, code) in cts])
    length(ms) == 1 || throw(ArgumentError("The permissions are for different models; pass klass"))
    only(ms)
end

"""
    get_objects_for_user(user, perms; klass = nothing, any_perm = false, use_groups = true,
                         with_superuser = true, accept_global_perms = true) -> QuerySet

The objects the user has the permissions for (all of them, or with `any_perm = true` at least one), as
django-guardian's: `perms` is one permission or a list, `"app.codename"` or (with `klass`, a model or a
queryset to narrow) codenames. An active superuser gets every object, unless `with_superuser = false`. With
`accept_global_perms` (the default), a model-wide permission (ModelBackend's) counts for every object.
`use_groups = false` ignores what the user's groups were given.
"""
function get_objects_for_user(u, perms; klass = nothing, any_perm::Bool = false, use_groups::Bool = true,
                              with_superuser::Bool = true, accept_global_perms::Bool = true)
    require_app("guardian", "get_objects_for_user")
    ps = perms isa AbstractString ? [perms] : collect(perms)
    parsed = [occursin('.', p) ? (String(split(p, '.'; limit = 2)[1]), String(split(p, '.'; limit = 2)[2])) : (nothing, String(p)) for p in ps]
    M = klass === nothing ? perms_model(parsed) : klass isa QuerySet ? model_type(klass) : klass
    qs = klass isa QuerySet ? klass : objects(M)
    ct = get_for_model(M)
    for (app, _) in parsed
        app === nothing || app == ct.app_label || throw(ArgumentError("The permission $app.… isn't for $(ct.app_label).$(ct.model) objects"))
    end
    codes = unique([c for (_, c) in parsed])
    isempty(codes) && return qs
    (u isa AbstractBaseUser && user_is_active(u)) || return none(qs)
    with_superuser && user_is_superuser(u) && return qs
    if accept_global_perms
        glob = Set(c for c in codes if has_perm(u, "$(ct.app_label).$c"))
        any_perm && !isempty(glob) && return qs
        codes = [c for c in codes if !(c in glob)]
        isempty(codes) && return qs
    end
    have = Dict{String,Set{String}}()
    rows = Any[filter(UserObjectPermission; user = u, content_type = ct, permission__codename__in = codes)]
    use_groups && push!(rows, filter(GroupObjectPermission; group__user = u, content_type = ct, permission__codename__in = codes))
    for r in rows, row in values(r, :object_pk, :permission__codename)
        push!(get!(Set{String}, have, string(row[:object_pk])), string(row[:permission__codename]))
    end
    pks = [obj_pk_value(M, k) for (k, s) in have if (any_perm ? !isempty(s) : all(c -> c in s, codes))]
    isempty(pks) ? none(qs) : filter(qs; pk__in = pks)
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
    ct, pk = guardian_ct(obj), obj_pk_text(obj)
    narrow(qs) = only_with_perms_in === nothing ? qs : filter(qs; permission__codename__in = collect(only_with_perms_in))
    U = get_user_model()
    perms = Dict{Any,Set{String}}()
    for r in values(narrow(filter(UserObjectPermission; content_type = ct, object_pk = pk)), :user_id, :permission__codename)
        push!(get!(Set{String}, perms, r[:user_id]), string(r[:permission__codename]))
    end
    if with_group_users
        gp = Dict{Any,Set{String}}()
        for r in values(narrow(filter(GroupObjectPermission; content_type = ct, object_pk = pk)), :group_id, :permission__codename)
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
    for r in values(filter(GroupObjectPermission; content_type = guardian_ct(obj), object_pk = obj_pk_text(obj)), :group_id, :permission__codename)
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
    isempty(os) && return c
    ct = guardian_ct(first(os))
    pks = unique(String[obj_pk_text(o) for o in os])
    who = c.who
    if who isa AbstractBaseUser && (!user_is_active(who) || user_is_superuser(who))
        all = user_is_active(who) ? sort!(String[string(x) for x in values_list(filter(Permission; content_type = ct), :codename; flat = true)]) : String[]
        foreach(k -> c.cache[(ct.id, k)] = all, pks)
        return c
    end
    got = Dict{String,Set{String}}(k => Set{String}() for k in pks)
    rows = grd_is_group(who) ? Any[filter(GroupObjectPermission; group = who, content_type = ct, object_pk__in = pks)] :
           Any[filter(UserObjectPermission; user = who, content_type = ct, object_pk__in = pks),
               filter(GroupObjectPermission; group__user = who, content_type = ct, object_pk__in = pks)]
    for r in rows, row in values(r, :object_pk, :permission__codename)
        push!(got[string(row[:object_pk])], string(row[:permission__codename]))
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

"`{% get_obj_perms user for obj as \"perms\" %}`: the codenames, for `{% if \"change_plate\" in perms %}`."
function tag_get_obj_perms(p, t)
    bits = split_contents(t.contents)
    length(bits) == 6 && bits[3] == "for" && bits[5] == "as" ||
        throw(TemplateSyntaxError("get_obj_perms tag should be in format {% get_obj_perms user/group for obj as \"context_var\" %}"))
    var = strip(bits[6], ['"', '\''])
    SimpleTagNode((who, obj) -> who === nothing || who isa AnonymousUser ? String[] : get_perms(who, obj), false,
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
