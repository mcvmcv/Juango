# The locales' admin (Wagtail's wagtail.locales): a listing of the locales with how many pages and other objects use
# each, adding one for a content language that has none, changing a locale's language, and deleting a locale that
# nothing uses (but the root page, which moves to another locale). Its URLs are the editor's
# (`cmsadmin:locales_index`, `_add`, `_edit`, `_delete`); a user needs the locales' model permissions.

locales_policy() = ModelPermissionPolicy(Locale)
locales_url(view; kw...) = admin_url("locales_" * view; kw...)
function require_locales_app()
    Juango.is_installed("cmslocales") || throw(Http404("The locales app isn't installed"))
end
require_locale_permission(req, actions...) =
    user_has_any_permission(locales_policy(), req.user, collect(actions)) || throw(Juango.PermissionDenied())
function admin_locale(id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    l = i === nothing ? nothing : first(filter(objects(Locale); id = i))
    l === nothing && throw(Http404("No locale with id $id"))
    l
end
locale_breadcrumbs(label = nothing) = label === nothing ? Any[Dict("url" => "", "title" => gettext("Locales"))] :
    Any[Dict("url" => locales_url("index"), "title" => gettext("Locales")), Dict("url" => "", "title" => label)]

"""
    get_locale_usage(locale) -> (pages, others)

How many pages (but the root) and objects of other translatable models are in the locale (Wagtail's).
"""
function get_locale_usage(locale)
    n_pages = count(exclude(filter(objects(Page); locale_id = locale.id); depth = 1))
    n_others = 0
    for T in get_translatable_models()
        T === Page && continue
        n_others += count(filter(objects(T); locale_id = locale.id))
    end
    n_pages, n_others
end

"Whether a content language has no locale yet (Wagtail's `_can_add_locale`)."
function can_add_locale()
    langs = collect(keys(get_content_languages()))
    count(filter(objects(Locale); language_code__in = langs)) < length(langs)
end

"The menu item of the locales (Wagtail's LocalesMenuItem): for those who may add, change or delete them."
function locales_menu_item(req)
    Juango.is_installed("cmslocales") || return nothing
    user_has_any_permission(locales_policy(), req.user, ["add", "change", "delete"]) || return nothing
    Dict{String,Any}("label" => gettext("Locales"), "url" => locales_url("index"), "name" => "locales")
end

"""
The locale form (Wagtail's LocaleForm): its language, one of the content languages without a locale (or the locale's
own; an invalid one is replaced by "Select a new language").
"""
function locale_form(; data = nothing, instance = nothing)
    used = Set(string(c) for c in values_list(objects(Locale), :language_code; flat = true))
    choices = Any[(c, n) for (c, n) in content_language_list() if !(c in used) || (instance !== nothing && instance.language_code == c)]
    instance !== nothing && !language_code_is_valid(instance) && pushfirst!(choices, ("", gettext("Select a new language")))
    Juango.Form([:language_code => Juango.ChoiceField(choices; label = gettext("Language"))];
                data = data, initial = instance === nothing ? Dict{Symbol,Any}() : Dict{Symbol,Any}(:language_code => instance.language_code),
                name = "LocaleForm", required_css_class = "required")
end

function locales_index_view(req::Request)
    require_locales_app()
    require_locale_permission(req, "add", "change", "delete", "view")
    rows = Any[]
    for l in order_by(objects(Locale), "language_code")
        np, no = get_locale_usage(l)
        usage = no > 0 ? fmt("%(num_pages)d pages and %(num_others)d others", (; num_pages = np, num_others = no)) :
                fmt(np == 1 ? "%(num_pages)d page" : "%(num_pages)d pages", (; num_pages = np))
        push!(rows, Dict{String,Any}("locale" => l, "name" => locale_display_name(l), "usage" => usage,
                                     "edit_url" => locales_url("edit"; locale_id = l.id)))
    end
    render_admin(req, "locales/index.html", gettext("Locales"); locales = rows, breadcrumbs = locale_breadcrumbs(),
                 add_url = can_add_locale() && user_has_permission(locales_policy(), req.user, "add") ? locales_url("add") : nothing)
end

function locales_add_view(req::Request)
    require_locales_app()
    require_locale_permission(req, "add")
    can_add_locale() || throw(Juango.PermissionDenied())         # (every content language has a locale)
    if req.method == "POST"
        form = locale_form(; data = req.POST)
        if Juango.is_valid(form)
            l = create(Locale; language_code = form.cleaned_data[:language_code])
            Juango.Messages.success!(req, fmt("Locale '%(object)s' created.", (; object = string(l))); fail_silently = true)
            return redirect_to(locales_url("index"))
        end
        Juango.Messages.error!(req, gettext("The locale could not be created due to errors."); fail_silently = true)
    else
        form = locale_form()
    end
    render_admin(req, "locales/create.html", gettext("Add locale"); form = form, form_html = SafeString(image_form_html(form)),
                 breadcrumbs = locale_breadcrumbs(fmt("New: %(model_name)s", (; model_name = "Locale"))))
end

function locales_edit_view(req::Request; locale_id)
    require_locales_app()
    l = admin_locale(locale_id)
    require_locale_permission(req, "change")
    if req.method == "POST"
        form = locale_form(; data = req.POST, instance = l)
        if Juango.is_valid(form)
            l.language_code = form.cleaned_data[:language_code]
            save!(l)
            Juango.Messages.success!(req, fmt("Locale '%(object)s' updated.", (; object = string(l))); fail_silently = true)
            return redirect_to(locales_url("index"))
        end
        Juango.Messages.error!(req, gettext("The locale could not be saved due to errors."); fail_silently = true)
    else
        form = locale_form(; instance = l)
    end
    render_admin(req, "locales/edit.html", string(l); locale = l, form = form, form_html = SafeString(image_form_html(form)),
                 delete_url = user_has_permission(locales_policy(), req.user, "delete") ? locales_url("delete"; locale_id = l.id) : nothing,
                 breadcrumbs = locale_breadcrumbs(string(l)))
end

"Why a locale can't be deleted (Wagtail's DeleteView.can_delete), or nothing: the only locale, or one in use."
function locale_cannot_delete_message(l)
    exists(exclude(objects(Locale); id = l.id)) || return gettext("This locale cannot be deleted because there are no other locales.")
    get_locale_usage(l) == (0, 0) || return gettext("This locale cannot be deleted because there are pages and/or other objects using it.")
    nothing
end

function locales_delete_view(req::Request; locale_id)
    require_locales_app()
    l = admin_locale(locale_id)
    require_locale_permission(req, "delete")
    msg = locale_cannot_delete_message(l)
    if req.method == "POST"
        if msg === nothing
            name = string(l)
            delete!(l)
            Juango.Messages.success!(req, fmt("Locale '%(object)s' deleted.", (; object = name)); fail_silently = true)
            return redirect_to(locales_url("index"))
        end
        Juango.Messages.error!(req, msg; fail_silently = true)
    end
    render_admin(req, "locales/confirm_delete.html", gettext("Delete locale"); locale = l, can_delete = msg === nothing,
                 cannot_delete_message = msg, cancel_url = locales_url("edit"; locale_id = l.id))
end

function cms_locale_admin_urls(v)
    Any[
        Juango.path("locales/", v(locales_index_view); name = "locales_index"),
        Juango.path("locales/new/", v(locales_add_view); name = "locales_add"),
        Juango.path("locales/edit/<int:locale_id>/", v(locales_edit_view); name = "locales_edit"),
        Juango.path("locales/delete/<int:locale_id>/", v(locales_delete_view); name = "locales_delete"),
    ]
end
