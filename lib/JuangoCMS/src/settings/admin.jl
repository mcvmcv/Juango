# The settings' admin (Wagtail's wagtail.contrib.settings views, forms and menu items): the editor's "Settings" menu,
# with an item for each registered setting its user may change, and the edit view, a form made from the setting's
# panels (with a site switcher for a site setting). Its URLs are the editor's (`cmsadmin:settings_edit`).

# --- the menu -------------------------------------------------------------------------------------------------------

"""
    SettingMenuItem(T; icon = "cog", classname = "", name = nothing, order = 1000)

A setting's item in the Settings menu (Wagtail's SettingMenuItem): its label is the model's verbose name, its URL the
setting's edit view. `is_shown(item, req)`: the user may change the setting (on some site, for a site setting).
"""
struct SettingMenuItem
    model::Any
    label::String
    url::String
    name::String
    icon_name::Union{Nothing,String}
    classname::String
    order::Int
end
function SettingMenuItem(@nospecialize(T); icon = "cog", classname = "", name = nothing, order = nothing)
    label = uppercasefirst(string(modelmeta(T).verbose_name))
    url = admin_url("settings_edit"; app_name = modelmeta(T).app, model_name = lowercase(modelmeta(T).name))
    SettingMenuItem(T, label, url, name === nothing ? Juango.slugify(label) : string(name), icon === nothing ? nothing : string(icon),
                    string(classname), order === nothing ? 1000 : Int(order))
end
"Whether the item shows for the request's user: they may change the setting (Wagtail's `is_shown`)."
function is_shown(item::SettingMenuItem, req)
    p = something(registered_setting_policy(item.model), setting_permission_policy(item.model))
    user_has_permission(p, req.user, "change")
end

"""
The Settings menu of the sidebar (a `register_admin_menu_item` hook): the `register_settings_menu_item` hooks' items
(`SettingMenuItem`s, or anything with a `label`, `url` and `is_shown`) the user may see, in order; none, no menu.
"""
function settings_menu(req)
    Juango.is_installed("cmssettings") || return nothing
    items = Any[]
    for f in get_hooks("register_settings_menu_item")
        it = f()
        (it isa SettingMenuItem ? is_shown(it, req) : true) && push!(items, it)
    end
    isempty(items) && return nothing
    sort!(items; by = it -> it isa SettingMenuItem ? it.order : 1000, alg = MergeSort)
    children = Any[it isa SettingMenuItem ?
                   Dict{String,Any}("label" => it.label, "url" => it.url, "name" => it.name, "icon" => something(it.icon_name, ""),
                                    "classname" => it.classname) : it for it in items]
    Dict{String,Any}("label" => gettext("Settings"), "url" => children[1]["url"], "name" => "settings", "children" => children)
end

# --- the edit view ----------------------------------------------------------------------------------------------------

"""
    setting_edit_handler(T) -> Panel

The panels of a setting's form (Wagtail's `get_setting_edit_handler`): the model's own `edit_handler(T)` method (a
`TabbedInterface`, say), else an `ObjectList` of its `model_panels(T)`, else of its editable fields (but `site`).
"""
function setting_edit_handler(@nospecialize(T))
    has_own_method(edit_handler, T) && return edit_handler(T)
    mp = model_panels(T)
    mp !== nothing && return ObjectList(Panel[as_panel(x) for x in mp])
    skip = is_site_setting(T) ? (:site,) : ()
    names = Symbol[f.name for f in all_fields(T) if f.editable && !f.primary_key && !(f.name in skip) && !(f.kind === :o2o && f.name === parent_accessor(T))]
    append!(names, Symbol[f.name for f in modelmeta(Juango.concrete_model(T)).m2m if f.editable])
    ObjectList(Panel[FieldPanel(n) for n in names])
end
"Whether `f` has a method for `Type{T}` of its own (not only its default for any type)."
has_own_method(f, @nospecialize(T)) = (m = which(f, Tuple{Type{T}}); m.sig !== Tuple{typeof(f),Any})

"The setting model of the URL's app label and model name (404 when none is registered: Wagtail's `get_model_from_url_params`)."
function setting_model_from_url(app_name, model_name)
    T = setting_model_by_natural_key(string(app_name), string(model_name))
    T === nothing && throw(Http404("No setting $(app_name).$(model_name)"))
    T
end
require_settings_app() = Juango.is_installed("cmssettings") || throw(Http404("The settings app isn't installed"))
setting_policy(@nospecialize(T)) = something(registered_setting_policy(T), setting_permission_policy(T))
settings_edit_url(@nospecialize(T), pk) = admin_url("settings_edit"; app_name = modelmeta(T).app, model_name = lowercase(modelmeta(T).name), pk = pk)

"""
The edit view's site switcher (Wagtail's SiteSwitchForm): the sites as options whose values are their edit URLs,
ordered by name (else hostname), then hostname, as Wagtail's sites are.
"""
function site_switch_options(current_site, @nospecialize(T), sites)
    ss = sort(collect(sites); by = s -> (lowercase(isempty(s.site_name) ? s.hostname : s.site_name), lowercase(s.hostname)))
    Any[Dict{String,Any}("value" => settings_edit_url(T, s.id), "label" => string(s), "selected" => s.id == current_site.id) for s in ss]
end

"Wagtail's redirect_to_relevant_instance: a site setting's URL for the request's site (or the first the user may edit), a generic one's for its object."
function settings_edit_redirect_view(req::Request; app_name, model_name)
    require_settings_app()
    T = setting_model_from_url(app_name, model_name)
    is_generic_setting(T) && return redirect_to(settings_edit_url(T, load_setting(T, req).id))
    p = setting_policy(T)
    site = find_site(req)
    if site === nothing || !user_has_permission_for_instance(p, req.user, "change", site)
        site = first(sites_user_has_permission_for(p, req.user, "change"))
    end
    if site === nothing
        exists(objects(Site)) && throw(Juango.PermissionDenied())        # (sites, but none the user may edit)
        Juango.Messages.error!(req, gettext("This setting could not be opened because there is no site defined."); fail_silently = true)
        return redirect_to(admin_url("home"))
    end
    redirect_to(settings_edit_url(T, site.id))
end

"""
The setting form (the setting's panels, without the fields of FieldPanels whose `permission` the user lacks): a Form,
or a ClusterForm when the panels have InlinePanels.
"""
setting_form(@nospecialize(T), handler; data = nothing, files = nothing, instance) =
    page_form(T; data = data, files = files, instance = instance, handler = handler)

"Wagtail's settings EditView: the setting's form, saved; the hooks `before_edit_setting` and `after_edit_setting` (req, setting)."
function settings_edit_view(req::Request; app_name, model_name, pk)
    require_settings_app()
    T = setting_model_from_url(app_name, model_name)
    p = setting_policy(T)
    site = nothing
    if is_site_setting(T)
        site = first(filter(objects(Site); id = pk))
        site === nothing && throw(Http404("No site with id $pk"))
        user_has_permission_for_instance(p, req.user, "change", site) || throw(Juango.PermissionDenied())
        obj = for_site(T, site)
    else
        obj = first(filter(objects(T); id = pk))
        obj === nothing && throw(Http404("No $(nameof(T)) with id $pk"))
    end
    user_has_permission(p, req.user, "change") || throw(Juango.PermissionDenied())
    r = run_hook("before_edit_setting", req, obj)
    r === nothing || return r
    handler = panel_for_user(setting_edit_handler(T), req.user)
    vname = uppercasefirst(string(modelmeta(T).verbose_name))
    if req.method == "POST"
        form = setting_form(T, handler; data = req.POST, files = req.FILES, instance = obj)
        if Juango.is_valid(form)
            obj = save!(form)
            r = run_hook("after_edit_setting", req, obj)
            r === nothing || return r
            Juango.Messages.success!(req, uppercasefirst(fmt("%(setting_type)s updated.", (; setting_type = modelmeta(T).verbose_name)));
                                     fail_silently = true)
            return redirect_to(settings_edit_url(T, pk))
        end
        Juango.Messages.error!(req, gettext("The setting could not be saved due to errors."); fail_silently = true)
    else
        form = setting_form(T, handler; instance = obj)
    end
    switcher, site_for_header = nothing, nothing
    if site !== nothing
        sites = collect(sites_user_has_permission_for(p, req.user, "change"))
        if length(sites) > 1
            switcher = site_switch_options(site, T, sites)
        elseif count(objects(Site)) > 1
            site_for_header = site
        end
    end
    e = get(SETTING_ENTRIES, T, nothing)
    render_admin(req, "settings/edit.html", vname; form = form, setting = obj, instance = obj, setting_type = vname,
                 panels = SafeString(render_panel(handler, form; instance = obj)), multipart = form_has_files(form),
                 site_switcher = switcher, site_for_header = site_for_header, header_icon = e === nothing ? nothing : e.icon,
                 breadcrumbs = Any[Dict("url" => "", "title" => gettext("Settings")), Dict("url" => "", "title" => vname)])
end

function cms_settings_admin_urls(v)
    Any[
        Juango.path("settings/<str:app_name>/<str:model_name>/", v(settings_edit_redirect_view); name = "settings_edit"),
        Juango.path("settings/<str:app_name>/<str:model_name>/<int:pk>/", v(settings_edit_view); name = "settings_edit"),
    ]
end
