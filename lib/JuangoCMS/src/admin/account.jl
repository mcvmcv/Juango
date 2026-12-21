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
"""
The profile picture panel (Wagtail's AvatarSettingsPanel and AvatarPreferencesForm): an upload, resized to fit 400×400
(`resized_avatar`), which replaces the current picture (its file deleted). No upload keeps the current one.
"""
function avatar_panel(req, user, profile)
    f = Juango.ModelForm(UserProfile; data = account_data(req), files = req.method == "POST" ? req.FILES : nothing,
                         instance = profile, prefix = "avatar", fields = [:avatar])
    f.fields[1].verbose_name = gettext("Upload a profile picture")
    AccountPanel("avatar", gettext("Profile picture"), "profile", 300, f; save = function (f)
        up = get(f.cleaned_data, :avatar, nothing)
        up isa Juango.UploadedFile || return        # (as Wagtail's clean_avatar: no upload keeps the current picture)
        old = profile.avatar
        profile.avatar = resized_avatar(up)
        save!(profile)
        isempty(old) || old == profile.avatar || Juango.delete_file(old.storage, old.name)
    end)
end

"""
    resized_avatar(upload) -> UploadedFile

A profile picture as Wagtail's AvatarPreferencesForm.clean_avatar keeps it: one that fits in 400×400 as it is, else turned
upright (its EXIF orientation) and scaled down to 400 on its longer side, in its own format (a `.jpg` for a JPEG).
"""
function resized_avatar(up::Juango.UploadedFile)
    bytes = read(up)
    fmt = Imaging.image_format(bytes)
    fmt in (:png, :gif, :jpeg) || return up
    img = Imaging.auto_orient(Imaging.open_image(bytes))
    w, h = Imaging.get_size(img)
    (w <= 400 && h <= 400) && return up
    nw, nh = w > h ? (400, trunc(Int, h * (400 / w))) : (trunc(Int, w * (400 / h)), 400)
    out = Imaging.save_as(Imaging.resize(img, (nw, nh)), string(fmt))
    ext = fmt === :jpeg ? "jpg" : string(fmt)
    Juango.UploadedFile(first(splitext(up.name)) * "." * ext, out; content_type = "image/" * string(fmt))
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
    ps = Any[name_email_panel(req, user, profile), notifications_panel(req, user, profile), avatar_panel(req, user, profile), locale_panel(req, user, profile),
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
                 breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => gettext("Account"))], action_url = admin_url("account"),
                 menu_items = account_menu_items(req))                    # (admin_hooks.jl: the register_account_menu_item hooks')
end

# --- resetting a forgotten password (Wagtail's wagtailadmin_password_reset views) ---------------------------------------------
#
#     cmsadmin:password_reset            password_reset/
#     cmsadmin:password_reset_done       password_reset/done/
#     cmsadmin:password_reset_confirm    password_reset/confirm/<uidb64>/<token>/
#     cmsadmin:password_reset_complete   password_reset/complete/

"Whether editors may reset a forgotten password (Wagtail's): `WAGTAIL_PASSWORD_RESET_ENABLED`, else WAGTAIL_PASSWORD_MANAGEMENT_ENABLED."
password_reset_enabled() = get(Juango.settings, :WAGTAIL_PASSWORD_RESET_ENABLED, password_management_enabled()) === true
require_password_reset() = password_reset_enabled() || throw(Http404("Password reset is disabled"))

"""
Ask for an email address and mail its active users with a usable password a link to choose a new one (Wagtail's
PasswordResetView, with its email templates: the link on `WAGTAILADMIN_BASE_URL`, else the request's host, and the
username unless it's the email); then the done page, whether or not the address is known.
"""
function password_reset_view(req::Request)
    require_password_reset()
    form = password_reset_form_class()(req.method == "POST" ? req.POST : nothing)     # (WAGTAILADMIN_USER_PASSWORD_RESET_FORM)
    if req.method == "POST" && Juango.is_valid(form)
        U = Juango.get_user_model()
        base = get(Juango.settings, :WAGTAILADMIN_BASE_URL, nothing)
        for u in filter(objects(U); email__iexact = form.cleaned_data[:email], is_active = true)
            Juango.has_usable_password(u) || continue
            uid, token = Juango.uid_encode(u.id), Juango.make_reset_token(u)
            origin = base === nothing || isempty(string(base)) ? (Juango.is_secure(req) ? "https" : "http") * "://" * Juango.get_host(req) :
                                                                 rstrip(string(base), '/')
            ctx = Dict{String,Any}("user" => u, "uid" => uid, "token" => token,
                                   "reset_url" => origin * admin_url("password_reset_confirm"; uidb64 = uid, token = token),
                                   "username" => Juango.username_field(U) === :email ? nothing : Juango.get_username(u))
            subject = replace(strip(Juango.render_to_string(ADMIN_TEMPLATES * "account/password_reset/email_subject.txt", ctx)), r"\s+" => " ")
            Juango.send_mail(subject, Juango.render_to_string(ADMIN_TEMPLATES * "account/password_reset/email.txt", ctx), nothing, [u.email])
        end
        return redirect_to(admin_url("password_reset_done"))
    end
    render_admin(req, "account/password_reset/form.html", gettext("Reset password"); form)
end
password_reset_done_view(req::Request) = (require_password_reset(); render_admin(req, "account/password_reset/done.html", gettext("Reset password")))
password_reset_complete_view(req::Request) = (require_password_reset(); render_admin(req, "account/password_reset/complete.html", gettext("Reset password")))
"""
The emailed link's page (Wagtail's PasswordResetConfirmView, Juango's: the token kept in the session, the browser sent on to
`.../set-password/`): a new password twice, or `validlink` false.
"""
function password_reset_confirm_view(req::Request; uidb64, token)
    require_password_reset()
    v = Juango.PasswordResetConfirmView(template = ADMIN_TEMPLATES * "account/password_reset/confirm.html",
                                        success_url = admin_url("password_reset_complete"))
    v(req; uidb64 = uidb64, token = token)
end
cms_password_reset_urls() = Any[
    Juango.path("password_reset/", cms_view(password_reset_view; public = true); name = "password_reset"),
    Juango.path("password_reset/done/", cms_view(password_reset_done_view; public = true); name = "password_reset_done"),
    Juango.path("password_reset/confirm/<str:uidb64>/<str:token>/", cms_view(Juango.sensitive_post_parameters(password_reset_confirm_view); public = true); name = "password_reset_confirm"),
    Juango.path("password_reset/complete/", cms_view(password_reset_complete_view; public = true); name = "password_reset_complete"),
]

cms_account_admin_urls(v) = Any[Juango.path("account/", v(Juango.sensitive_post_parameters(account_view)); name = "account"),
                                Juango.path("dismissibles/", v(dismissibles_view); name = "dismissibles")]     # (menu.jl)
