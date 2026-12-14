# Settings (Wagtail's wagtail.contrib.settings): models of which there's one object per site (`BaseSiteSetting`) or one
# altogether (`BaseGenericSetting`), edited in the editor's "Settings" menu and read in templates as
# `{{ settings.app_label.ModelName.field }}` (templates.jl). An app of its own, "cmssettings", for the editor's views and
# the site permissions' table (settings/migrations/):
#
#     @model struct SocialMediaSettings <: BaseSiteSetting
#         facebook = URLField(blank = true)
#         Meta(app_label = "blog")
#     end
#     register_setting(SocialMediaSettings; icon = "site")      # (where it's defined, or from your app's ready)
#
#     for_site(SocialMediaSettings, site); for_request(SocialMediaSettings, req)    # made when there's none yet
#     load_setting(SiteBanner)                                 # a generic setting (Wagtail's `SiteBanner.load()`)

"The fields and options every setting model has (Wagtail's AbstractSetting): none of its own."
@abstract_model struct AbstractSetting
end

"""
A setting with an object per site (Wagtail's BaseSiteSetting): `site` is a one-to-one key to the site, not edited.
`for_site(T, site)` and `for_request(T, req)` get it, made when the site has none yet.
"""
@abstract_model struct BaseSiteSetting <: AbstractSetting
    site = OneToOneField(Site; on_delete = :CASCADE, editable = false, db_index = true)
end

"""
A setting with one object for every site (Wagtail's BaseGenericSetting): `load_setting(T)` gets it, made when there's
none yet.
"""
@abstract_model struct BaseGenericSetting <: AbstractSetting
end

function Base.show(io::IO, s::BaseSiteSetting)
    print(io, Juango.interpolate(gettext("%(site_setting)s for %(site)s"),
                                 Dict{String,Any}("site_setting" => modelmeta(typeof(s)).verbose_name, "site" => string(s.site))))
end
Base.show(io::IO, s::BaseGenericSetting) = print(io, modelmeta(typeof(s)).verbose_name)

# --- the site permissions (Wagtail's GroupSitePermission and SitePermissionPolicy) -----------------------------------

"""
A group's permission (a site setting's `change_<model>`) on one site (Wagtail's `GroupSitePermission`): its users may
edit that site's setting. In the cms app, as Wagtail's (wagtailcore): the cms migration 0019 makes its table, the settings
app's 0002 moves that app's old table's rows there.
"""
@model struct GroupSitePermission
    group = ForeignKey(Juango.Group; on_delete = :CASCADE, related_name = :site_permissions, verbose_name = "group")
    site = ForeignKey(Site; on_delete = :CASCADE, related_name = :group_permissions, verbose_name = "site")
    permission = ForeignKey(Juango.Permission; on_delete = :CASCADE, verbose_name = "permission")
    Meta(table = "cms_groupsitepermission", app_label = "cms", verbose_name = "group site permission",
         verbose_name_plural = "group site permissions", unique_together = [(:group, :site, :permission)])
end
Base.show(io::IO, g::GroupSitePermission) =
    print(io, "Group $(g.group_id) ('$(g.group)') has permission '$(g.permission)' on site $(g.site_id) ('$(g.site)')")

"""
    grant_site_permission!(group, site, codename; model) -> GroupSitePermission

Give `group` a setting model's permission (`"change_socialmediasettings"`, or just `"change"`) on `site`.
"""
function grant_site_permission!(group, site, codename::AbstractString; model)
    code = occursin('_', codename) ? codename : codename * "_" * model_name_of(model)
    perm = get(objects(Juango.Permission); content_type = get_for_model(model), codename = code)
    create(GroupSitePermission; group = group, site = site, permission = perm)
end

"""
Permissions on objects that belong to a site (Wagtail's `SitePermissionPolicy`), such as site settings: Juango's model
permissions hold for every site, and a group's `GroupSitePermission`s for their sites.
"""
struct SitePermissionPolicy <: AuthPermissionPolicy
    model::Any
    auth_model::Any
    site_field_name::Symbol
end
SitePermissionPolicy(model; auth_model = model, site_field_name = :site) = SitePermissionPolicy(model, auth_model, Symbol(site_field_name))

"The user's site permissions, `(permission's content type id, codename, site id)` from their groups, kept on the user object."
function cached_site_permissions(user)
    (is_active_user(user) && !is_superuser(user)) || return Tuple{Int,String,Int}[]
    get!(instance_cache(user), :cms_site_permissions) do
        qs = select_related(filter(objects(GroupSitePermission); group__user = user.id), :permission)
        Tuple{Int,String,Int}[(g.permission.content_type_id, g.permission.codename, g.site_id) for g in qs]
    end
end
site_global_perm(p::SitePermissionPolicy, user, actions) = any(a -> user_perm(p, user, a), actions)
function site_perm(p::SitePermissionPolicy, user, actions; site_id = nothing)
    (is_signed_in(user) && is_active_user(user)) || return false
    is_superuser(user) && return true
    site_global_perm(p, user, actions) && return true
    ct = get_for_model(p.auth_model).id
    codes = codenames(p, actions)
    any(x -> x[1] == ct && x[2] in codes && (site_id === nothing || x[3] == site_id), cached_site_permissions(user))
end
user_has_permission(p::SitePermissionPolicy, user, action) = site_perm(p, user, [action])
user_has_any_permission(p::SitePermissionPolicy, user, actions) = site_perm(p, user, actions)
"The site of an instance: a Site itself, or the site its `site_field_name` points at."
instance_site_id(p::SitePermissionPolicy, instance) =
    instance isa Site ? instance.id : getproperty(instance, Symbol(string(p.site_field_name), "_id"))
user_has_permission_for_instance(p::SitePermissionPolicy, user, action, instance) =
    site_perm(p, user, [action]; site_id = instance_site_id(p, instance))
user_has_any_permission_for_instance(p::SitePermissionPolicy, user, actions, instance) =
    site_perm(p, user, actions; site_id = instance_site_id(p, instance))
function site_users_q(p::SitePermissionPolicy, actions; site = nothing)
    ids = permission_ids(p, actions)
    gsp = filter(objects(GroupSitePermission); permission__in = ids)
    site === nothing || (gsp = filter(gsp; site = site))
    groups = unique(Int[g.group_id for g in gsp])
    Q(is_active = true) & (Q(is_superuser = true) | Q(user_permissions__in = ids) | Q(groups__permissions__in = ids) | Q(groups__in = groups))
end
users_with_any_permission(p::SitePermissionPolicy, actions) = Juango.distinct(filter(user_queryset(), site_users_q(p, actions)))
function users_with_any_permission_for_instance(p::SitePermissionPolicy, actions, instance)
    site = instance isa Site ? instance : getproperty(instance, p.site_field_name)
    Juango.distinct(filter(user_queryset(), site_users_q(p, actions; site = site)))
end
"The sites where the user may do any of `actions` (a queryset: all of them for a superuser or a global permission)."
function sites_user_has_any_permission_for(p::SitePermissionPolicy, user, actions)
    (is_signed_in(user) && is_active_user(user)) || return none_of(Site)
    (is_superuser(user) || site_global_perm(p, user, actions)) && return objects(Site)
    ct = get_for_model(p.auth_model).id
    codes = codenames(p, actions)
    filter(objects(Site); id__in = unique(Int[x[3] for x in cached_site_permissions(user) if x[1] == ct && x[2] in codes]))
end
"The sites where the user may do `action`."
sites_user_has_permission_for(p::SitePermissionPolicy, user, action) = sites_user_has_any_permission_for(p, user, [action])
instances_user_has_any_permission_for(p::SitePermissionPolicy, user, actions) =
    filter(objects(p.model), Q(; Symbol(p.site_field_name, "__in") => Int[s.id for s in sites_user_has_any_permission_for(p, user, actions)]))

# --- the registry (Wagtail's registry.py) ------------------------------------------------------------------------------

"A registered setting model's options: its menu item's icon and keywords, and its permission policy."
mutable struct SettingEntry
    icon::Union{Nothing,String}
    menu_kw::Dict{Symbol,Any}
    policy::Any
end
"The registered setting models, in order (Wagtail's `registry`)."
const SETTING_MODELS = Any[]
const SETTING_ENTRIES = IdDict{Any,SettingEntry}()

is_site_setting(@nospecialize(T)) = T isa Type && T <: BaseSiteSetting
is_generic_setting(@nospecialize(T)) = T isa Type && T <: BaseGenericSetting

"""
    setting_permission_policy(T) -> PermissionPolicy

A new permission policy for a setting model (Wagtail's `get_permission_policy`): a `SitePermissionPolicy` for a site
setting, a `ModelPermissionPolicy` for a generic one. `registered_setting_policy(T)` is the registered one.
"""
setting_permission_policy(@nospecialize(T)) = is_site_setting(T) ? SitePermissionPolicy(T) : ModelPermissionPolicy(T)
"The permission policy registered for a setting model (Wagtail's `policy_registry.get_by_type`), or nothing."
registered_setting_policy(@nospecialize(T)) = (e = get(SETTING_ENTRIES, T, nothing); e === nothing ? nothing : e.policy)

# (callable structs, not closures: a closure would capture the model's exact type)
struct SettingMenuHook
    model::Any
end
(h::SettingMenuHook)() = SettingMenuItem(h.model; icon = SETTING_ENTRIES[h.model].icon, SETTING_ENTRIES[h.model].menu_kw...)
struct SettingPermissionsHook
    model::Any
end
(h::SettingPermissionsHook)() = filter(objects(Juango.Permission); content_type = get_for_model(h.model),
                                       codename = "change_" * model_name_of(h.model))

"""
    register_setting(T; icon = "cog", name = nothing, order = nothing, classname = "") -> T

Register a setting model (a `BaseSiteSetting` or `BaseGenericSetting`): its item in the editor's Settings menu (with
the icon, and the menu item's `name`, `order` and `classname`), its `change_<model>` permission for the
`register_permissions` hook, and its permission policy. A model already registered only takes the new icon.

Call it where the model is defined (Wagtail's `@register_setting`) or from your app's `ready`. In a precompiled package
the registration is recorded in the package's module and made again when it loads, by
`__init__() = Juango.register_package!(@__MODULE__)` (as its models are).
"""
function register_setting(@nospecialize(T); icon = "cog", kw...)
    (is_site_setting(T) || is_generic_setting(T)) ||
        throw(ArgumentError("$T: a setting model must be a BaseSiteSetting or a BaseGenericSetting"))
    # (precompiling a package: Julia keeps nothing it puts in JuangoCMS's registry, so the package keeps a record)
    Juango.record_for_package!(parentmodule(T), (:cms_setting, T, icon, Dict{Symbol,Any}(kw)))
    e = get(SETTING_ENTRIES, T, nothing)
    if e !== nothing
        (icon === nothing || isempty(icon)) || (e.icon = string(icon))
        return T
    end
    push!(SETTING_MODELS, T)
    SETTING_ENTRIES[T] = SettingEntry(icon === nothing || isempty(icon) ? nothing : string(icon), Dict{Symbol,Any}(kw),
                                      setting_permission_policy(T))
    register_hook!(SettingMenuHook(T), "register_settings_menu_item")
    register_hook!(SettingPermissionsHook(T), "register_permissions")
    T
end
"""
    register_setting(; icon = "cog", name, order, classname) -> registrar

Wagtail's `@register_setting(icon=...)`, the decorator with options: a function that registers the setting model it's
given with these options and returns it, `register_setting(icon = "tag")(SocialMediaSettings)` or
`SocialMediaSettings |> register_setting(icon = "tag")`.
"""
register_setting(; kw...) = SettingRegistrar(Dict{Symbol,Any}(kw))
"`register_setting(; kw...)`'s registrar: called with a setting model, registers it with the options."
struct SettingRegistrar
    options::Dict{Symbol,Any}
end
(r::SettingRegistrar)(@nospecialize(T)) = register_setting(T; r.options...)
"A setting registration recorded while a package precompiled, made again as it loads (`Juango.PACKAGE_RECORD_HANDLERS`)."
replay_setting_record(r) = (register_setting(r[2]; icon = r[3], r[4]...); nothing)

"""
Delete the settings app's old content type of the site permissions (`cmssettings | groupsitepermission`, from before they
moved to the cms app) and, by cascade, its permissions: its 0002_move_groupsitepermission's last step, as
`remove_stale_contenttypes` would.
"""
function delete_old_site_permission_content_type()
    foreach(delete!, collect(filter(objects(Juango.ContentType); app_label = "cmssettings", model = "groupsitepermission")))
    nothing
end

"Forget a registered setting model (its menu item and hooks too)."
function unregister_setting(@nospecialize(T))
    haskey(SETTING_ENTRIES, T) || return nothing
    delete!(SETTING_ENTRIES, T)
    filter!(x -> x !== T, SETTING_MODELS)
    for name in ("register_settings_menu_item", "register_permissions")
        foreach(f -> unregister_hook!(f, name), [f for f in get_hooks(name) if f isa Union{SettingMenuHook,SettingPermissionsHook} && f.model === T])
    end
    nothing
end
"Whether `T` is a registered setting model."
is_registered_setting(@nospecialize(T)) = haskey(SETTING_ENTRIES, T)

"""
    setting_model_by_natural_key(app_label, model_name) -> model or nothing

A registered setting model by its app label and (case-insensitive) model name (Wagtail's `registry.get_by_natural_key`).
"""
function setting_model_by_natural_key(app_label::AbstractString, model_name::AbstractString)
    n = lowercase(model_name)
    for T in SETTING_MODELS
        m = modelmeta(T)
        m.app == app_label && lowercase(m.name) == n && return T
    end
    nothing
end

# --- getting a setting's object ----------------------------------------------------------------------------------------

"The key a setting's object is kept under on a request (Wagtail's `get_cache_attr_name`): `_app_label.modelname`."
setting_cache_key(@nospecialize(T)) = Symbol(lowercase("_" * modelmeta(T).app * "." * modelmeta(T).name))

"""
    base_queryset(T) -> QuerySet

The queryset a setting's object is read from (Wagtail's `base_queryset`): `objects(T)`, with `select_related` of the
fields its `Meta(select_related = [...])` names, so they come in the same query. Define a method for more.
"""
function base_queryset(@nospecialize(T))
    qs = objects(T)
    sr = get(modelmeta(T).extra, :select_related, nothing)
    sr === nothing ? qs : select_related(qs, (Symbol(x) for x in sr)...)
end

"""
    for_site(T, site) -> setting

The site setting's object for `site`, made (and saved) when it has none yet (Wagtail's `for_site`). `DoesNotExist`
for no site.
"""
function for_site(@nospecialize(T), site)
    site === nothing && throw(DoesNotExist(T, "$(nameof(T)) does not exist for site None."))
    o = first(filter(base_queryset(T); site = site))
    o === nothing ? get_or_create(T; site = site)[1] : o
end

"""
    for_request(T, req) -> setting

The site setting's object for the request's site (`find_site`), kept on the request so it's read once (Wagtail's
`for_request`). The object remembers the request, so its `page_url`s are relative to that site.
"""
function for_request(@nospecialize(T), req)
    k = setting_cache_key(T)
    v = get(req.meta, k, nothing)
    v === nothing || return v
    s = for_site(T, find_site(req))
    instance_cache(s)[:__cms_request] = req
    req.meta[k] = s
end

"""
    load_setting(T, request_or_site = nothing) -> setting

The generic setting's object, made (and saved) when there's none yet (Wagtail's `load`). Given a request, it's kept on
the request so it's read once.
"""
function load_setting(@nospecialize(T), request_or_site = nothing)
    (request_or_site === nothing || request_or_site isa Site) && return first_or_create_setting(T)
    k = setting_cache_key(T)
    v = get(request_or_site.meta, k, nothing)
    v === nothing || return v
    request_or_site.meta[k] = first_or_create_setting(T)
end
# (the first object, not id 1: not every database numbers from 1, as Wagtail's `_get_or_create`)
first_or_create_setting(@nospecialize(T)) = (o = first(base_queryset(T)); o === nothing ? create(T) : o)

# --- page URLs ----------------------------------------------------------------------------------------------------------

"""
    get_page_url(setting, attribute_name) -> String or nothing

The URL of the page the setting's foreign key (or other attribute) `attribute_name` points at, kept on the object
(Wagtail's `get_page_url`): relative to the site of the request `for_request` got it for, else as `page_url` gives it
without one. "" when the value isn't a page; an `ArgumentError` when there's no such attribute. In templates:
`{{ settings.app.Model.page_url.sign_up_page }}` (and `setting.page_url` gives that shortcut in Julia).
"""
function get_page_url(@nospecialize(obj::AbstractSetting), attribute_name)
    s = Symbol(attribute_name)
    cache = get!(() -> Dict{Symbol,Any}(), instance_cache(obj), :__cms_page_urls)::Dict{Symbol,Any}
    haskey(cache, s) && return cache[s]
    page = getproperty(obj, s)
    url = is_page(page) ? page_url(specific(page), get(instance_cache(obj), :__cms_request, nothing)) : ""
    cache[s] = url
end

"`setting.page_url`: its pages' URLs by attribute name, `get_page_url` for each (Wagtail's `InvokeViaAttributeShortcut`)."
struct PageUrlShortcut
    obj::Any
end
Juango.tattr(s::AbstractSetting, ::Val{:page_url}) = PageUrlShortcut(s)
Juango.tattr(p::PageUrlShortcut, ::Val{S}) where {S} = get_page_url(p.obj, S)
