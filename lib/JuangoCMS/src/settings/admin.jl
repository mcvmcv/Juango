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

# (a setting's item in the editor's Settings menu, admin/menu.jl: shown while the app is installed, to those who may change it)
menu_item_order(it::SettingMenuItem, hook_order) = it.order
function render_menu_item(it::SettingMenuItem, req)
    (Juango.is_installed("cmssettings") && is_shown(it, req)) || return nothing
    Dict{String,Any}("label" => it.label, "url" => it.url, "name" => it.name, "icon" => something(it.icon_name, ""),
                     "icon_name" => something(it.icon_name, ""), "classname" => it.classname, "order" => it.order)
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

settings_preview_url(@nospecialize(T), pk) =
    admin_url("settings_preview_on_edit"; app_name = modelmeta(T).app, model_name = lowercase(modelmeta(T).name), pk = pk)

"""
The edit view's site switcher (Wagtail's SiteSwitchForm): the sites as options whose values are their edit URLs, in the
sites' order (by name, else hostname, then hostname: `Site`'s Meta ordering).
"""
site_switch_options(current_site, @nospecialize(T), sites) =
    Any[Dict{String,Any}("value" => settings_edit_url(T, s.id), "label" => string(s), "selected" => s.id == current_site.id) for s in sites]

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

"""
The setting a settings URL's `pk` names, for a user who may change it (Wagtail's EditView/PreviewOnEdit `get_object`): a
site setting's object for the site with that id, a generic setting's object with that id. Returns `(setting, site)`.
"""
function setting_object_for_edit(req, @nospecialize(T), pk)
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
    obj, site
end

"Wagtail's settings EditView: the setting's form, saved; the hooks `before_edit_setting` and `after_edit_setting` (req, setting)."
function settings_edit_view(req::Request; app_name, model_name, pk)
    require_settings_app()
    T = setting_model_from_url(app_name, model_name)
    p = setting_policy(T)
    obj, site = setting_object_for_edit(req, T, pk)
    r = run_hook("before_edit_setting", req, obj)
    r === nothing || return r
    handler = bound_panels(setting_edit_handler(T), req.user)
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
    preview = previewable_model(T) && is_previewable(obj) ? preview_panel_context(obj, settings_preview_url(T, pk)) :
              (; preview_enabled = false, preview_url = nothing, preview_modes = Any[])            # (previews.jl)
    render_admin(req, "settings/edit.html", vname; preview..., form = form, setting = obj, instance = obj, setting_type = vname,
                 panels = SafeString(render_panel(handler, form; instance = obj)), multipart = form_has_files(form),
                 site_switcher = switcher, site_for_header = site_for_header, header_icon = e === nothing ? nothing : e.icon,
                 breadcrumbs = Any[Dict("url" => "", "title" => gettext("Settings")), Dict("url" => "", "title" => vname)])
end

"The key a setting's preview data is kept under (Wagtail's FormState of the setting)."
settings_preview_key(@nospecialize(T), pk) = "cms-preview-settings-" * modelmeta(T).app * "." * lowercase(modelmeta(T).name) * "-" * string(pk)

"""
`settings/<app>/<model>/<pk>/preview/` (Wagtail's settings PreviewOnEdit): a previewable setting's preview, as the
other editors' (a POST keeps valid form data, a GET shows the setting with it, a DELETE forgets it). While the preview
renders, the setting with that data is the request's own (Wagtail's `get_extra_request_attrs`), so `{{ settings... }}`
shows it.
"""
function settings_preview_view(req::Request; app_name, model_name, pk)
    require_settings_app()
    T = setting_model_from_url(app_name, model_name)
    previewable_model(T) || throw(Http404("Not previewable"))
    obj, _ = setting_object_for_edit(req, T, pk)
    key = settings_preview_key(T, pk)
    req.method == "DELETE" && return clear_preview_data(req, key)                  # (previews.jl)
    handler = bound_panels(setting_edit_handler(T), req.user)
    if req.method == "POST"
        valid = page_form_valid(setting_form(T, handler; data = req.POST, files = req.FILES, instance = obj))
        valid && store_preview_data!(req, key, post_pairs(req.POST))
        return Juango.JsonResponse(Dict("is_valid" => valid, "is_available" => preview_data(req, key) !== nothing))
    end
    unavailable() = render(req, ADMIN_TEMPLATES * "generic/preview_error.html", admin_context(req, gettext("Preview not available")))
    data = preview_data(req, key)
    data === nothing && return unavailable()
    form = setting_form(T, handler; data = pairs_post(data), instance = obj)
    page_form_valid(form) || return unavailable()
    previewed = save!(form; commit = false)
    req.meta[setting_cache_key(T)] = previewed
    is_site_setting(T) && (instance_cache(previewed)[:__cms_request] = req)
    serve_object_preview(previewed, req, preview_mode_of(req, previewed))
end

function cms_settings_admin_urls(v)
    Any[
        Juango.path("settings/<str:app_name>/<str:model_name>/<int:pk>/preview/", v(settings_preview_view); name = "settings_preview_on_edit"),
        Juango.path("settings/<str:app_name>/<str:model_name>/", v(settings_edit_redirect_view); name = "settings_edit"),
        Juango.path("settings/<str:app_name>/<str:model_name>/<int:pk>/", v(settings_edit_view); name = "settings_edit"),
    ]
end
