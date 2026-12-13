# The account page (Wagtail's wagtail.admin.views.account.AccountView): the user's settings in panels on tabs, saved in one
# go: "Name and Email", "Notifications", "Locale", "Theme preferences" and "Password" (Wagtail's settings panels; more from
# `register_account_settings_panel` hooks: `(req, user, profile) -> AccountPanel` or nothing). At cmsadmin:account
# (/admin/account/), with a link in the sidebar's footer.
#
#     cmsadmin:account    account/

password_management_enabled() = get(Juango.settings, :WAGTAIL_PASSWORD_MANAGEMENT_ENABLED, true) === true
email_management_enabled() = get(Juango.settings, :WAGTAIL_EMAIL_MANAGEMENT_ENABLED, true) === true

"""
    AccountPanel(name, title, tab, order, form; save = form -> ...)

A panel of the account page (Wagtail's BaseSettingsPanel): its form (prefixed with its name) and how to save it. `tab` is
"profile" or "notifications"; a form that isn't bound (no data) is left as it is.
"""
struct AccountPanel
    name::String
    title::String
    tab::String
    order::Int
    form::Any
    save::Any
end
AccountPanel(name, title, tab, order, form; save = f -> save!(f)) = AccountPanel(string(name), string(title), string(tab), Int(order), form, save)
Juango.tattr(p::AccountPanel, ::Val{:form_html}) = SafeString(image_form_html(p.form))

const ACCOUNT_TABS = ["profile" => "Profile", "notifications" => "Notifications"]

"The POST data for a panel, or nothing on a GET."
account_data(req) = req.method == "POST" ? req.POST : nothing

"The name and email panel (Wagtail's NameEmailSettingsPanel and NameEmailForm: all required; no email when WAGTAIL_EMAIL_MANAGEMENT_ENABLED is off)."
function name_email_panel(req, user, profile)
    fields = Pair{Symbol,Any}[:first_name => Juango.CharField(; required = true, max_length = 150, label = gettext("First name")),
                              :last_name => Juango.CharField(; required = true, max_length = 150, label = gettext("Last name"))]
    email_management_enabled() && push!(fields, :email => Juango.EmailField(; required = true, label = gettext("Email")))
    f = Juango.Form(fields; data = account_data(req), prefix = "name_email",
                    initial = Dict{Symbol,Any}(:first_name => user.first_name, :last_name => user.last_name, :email => user.email))
    AccountPanel("name_email", email_management_enabled() ? gettext("Name and Email") : gettext("Name"), "profile", 100, f; save = function (f)
        for (k, v) in f.cleaned_data
            setproperty!(user, k, something(v, ""))
        end
        save!(user)
    end)
end
"The notifications panel (Wagtail's NotificationsSettingsPanel and NotificationPreferencesForm)."
function notifications_panel(req, user, profile)
    # (what the user can't get left out: "submitted" without publishing any page, the rest without editing any; no panel
    # when none is left)
    fields = Symbol[]
    user_has_any_page_permission(user, ["publish"]) && push!(fields, :submitted_notifications)
    user_has_any_page_permission(user, ["change"]) && append!(fields, [:approved_notifications, :rejected_notifications, :updated_comments_notifications])
    isempty(fields) && return nothing
    f = Juango.ModelForm(UserProfile; data = account_data(req), instance = profile, prefix = "notifications", fields = fields)
    AccountPanel("notifications", gettext("Notifications"), "notifications", 100, f)
end
"The locale panel (Wagtail's LocaleSettingsPanel and LocalePreferencesForm): shown when there's a choice of language or time zone."
function locale_panel(req, user, profile)
    langs = available_admin_languages()
    zones = available_admin_time_zones()
    (length(langs) > 1 || length(zones) > 1) || return nothing
    server = something(findfirst(l -> l[1] == string(Juango.settings.LANGUAGE_CODE), langs), 0)
    server_name = server == 0 ? string(Juango.settings.LANGUAGE_CODE) : Juango.get_language_info(langs[server][1]).name_local
    fields = Pair{Symbol,Any}[]
    length(langs) > 1 &&
        push!(fields, :preferred_language => Juango.ChoiceField(; required = false, label = gettext("Preferred language"),
                                                                help_text = gettext("Select language for the admin"),
                                                                choices = vcat(["" => fmt("Use server language: %(language_name)s", (; language_name = server_name))],
                                                                               [l[1] => l[2] for l in langs])))
    length(zones) > 1 &&
        push!(fields, :current_time_zone => Juango.ChoiceField(; required = false, label = gettext("Current time zone"),
                                                               help_text = gettext("Select your current time zone"),
                                                               choices = vcat(["" => fmt("Use server time zone: %(time_zone)s", (; time_zone = string(Juango.settings.TIME_ZONE)))],
                                                                              [z => z for z in zones])))
    data = account_data(req)
    f = Juango.Form(fields; data = data, prefix = "locale",
                    initial = Dict{Symbol,Any}(:preferred_language => profile.preferred_language, :current_time_zone => profile.current_time_zone))
    AccountPanel("locale", gettext("Locale"), "profile", 400, f; save = function (f)
        for (k, v) in f.cleaned_data
            setproperty!(profile, k, something(v, ""))
        end
        save!(profile)
    end)
end
"The theme panel (Wagtail's ThemeSettingsPanel and ThemePreferencesForm)."
theme_panel(req, user, profile) =
    AccountPanel("theme", gettext("Theme preferences"), "profile", 450,
                 Juango.ModelForm(UserProfile; data = account_data(req), instance = profile, prefix = "theme",
                                  fields = [:theme, :density, :contrast, :keyboard_shortcuts]))
"""
The password panel (Wagtail's ChangePasswordPanel): when WAGTAIL_PASSWORD_MANAGEMENT_ENABLED and the user has a usable
password; its form is bound only when a new password was given (so it can be left empty).
"""
function password_panel(req, user, profile)
    (password_management_enabled() && Juango.has_usable_password(user)) || return nothing
    bind = req.method == "POST" && (!isempty(get(req.POST, "password-new_password1", "")) || !isempty(get(req.POST, "password-new_password2", "")))
    f = Juango.PasswordChangeForm(bind ? req.POST : nothing; prefix = "password")
    AccountPanel("password", gettext("Password"), "profile", 500, f; save = function (f)
        Juango.set_password!(user, f.cleaned_data[:new_password1])
        save!(user)
    end)
end
"Check a bound password form: the old password, and the validators on the new one."
function account_password_valid(p::AccountPanel, user)
    Juango.is_valid(p.form) || return false
    Juango.check_password(user, p.form.cleaned_data[:old_password]) ||
        (Juango.add_error!(p.form, :old_password, gettext("Your old password was entered incorrectly. Please enter it again.")); return false)
    Juango.check_new_password!(p.form, user)
end

"The account page's panels: the built-in ones and the hooks', those active, by tab and order (Wagtail's `get_panels`)."
function account_panels(req, user, profile)
    ps = Any[name_email_panel(req, user, profile), notifications_panel(req, user, profile), locale_panel(req, user, profile),
             theme_panel(req, user, profile), password_panel(req, user, profile)]
    for fn in get_hooks("register_account_settings_panel")
        push!(ps, fn(req, user, profile))
    end
    AccountPanel[p for p in ps if p !== nothing]
end
"The panels grouped by tab, each tab's in order (Wagtail's `panels_by_tab`)."
function account_panels_by_tab(panels)
    out = Any[]
    for (tab, title) in ACCOUNT_TABS
        tps = sort(AccountPanel[p for p in panels if p.tab == tab]; by = p -> p.order)
        isempty(tps) || push!(out, Dict{String,Any}("name" => tab, "title" => gettext(title), "panels" => tps))
    end
    out
end

function account_view(req::Request)
    user = req.user
    profile = get_user_profile(user)
    panels = account_panels(req, user, profile)
    if req.method == "POST"
        ok = all(panels) do p
            p.form.data === nothing || (p.name == "password" ? account_password_valid(p, user) : Juango.is_valid(p.form))
        end
        if ok
            Juango.atomic() do
                for p in panels
                    p.form.data === nothing || p.save(p.form)
                end
            end
            log_action(user, "wagtail.edit")
            # (a password change mustn't log them out)
            Juango.update_session_auth_hash!(req, user)
            # (the message in the language they may just have chosen)
            lang = preferred_language(get(objects(UserProfile); id = profile.id))
            Juango.with_language(lang) do
                wf_msg_success(req, gettext("Your account settings have been changed successfully!"))
            end
            return redirect_to(admin_url("account"))
        end
    end
    render_admin(req, "account/account.html", gettext("Account"); panels = panels, panels_by_tab = account_panels_by_tab(panels),
                 breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => gettext("Account"))], action_url = admin_url("account"))
end

cms_account_admin_urls(v) = Any[Juango.path("account/", v(account_view); name = "account"),
                                Juango.path("dismissibles/", v(dismissibles_view); name = "dismissibles")]     # (menu.jl)
