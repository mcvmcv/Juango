# Users' profiles (src/user_profile.jl) and the account page (src/admin/account.jl), with Wagtail's tests ported:
# wagtail/admin/tests/test_account_management.py's TestAccountSection, TestAccountManagementForNonModerator and
# TestAccountManagementForAdminOnlyUser and TestAccountUploadAvatar (at the end; its image tests call resized_avatar, Wagtail's
# AvatarPreferencesForm.clean_avatar). Wagtail's test classes are the testsets, their test methods comments. Left out, each
# where it would be: the form media (Wagtail's colorpicker.js), Wagtail's own language list and time zone widget's Stimulus
# attributes. TestAuthentication and TestPasswordReset are in
# cms_admin_auth.jl. Helpers are named ac_ (and al_ for the avatar's).
# julia --project=test lib/JuangoCMS/test/cms_account.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

append!(CMS_TEST_USERNAMES, ["ac-submitter", "ac-admin-only"])

ac_url() = reverse_url("cmsadmin:account")
"Wagtail's TestAccountSection setUp: the superuser logged in, with the password \"password\"."
function ac_login(c)
    u = cms_login(c)
    u.first_name = "Test"; u.last_name = "User"
    Juango.set_password!(u, "password"); save!(u)
    force_login!(c, u)
    u
end
ac_reload(u) = get(objects(Juango.User); pk = u.pk)
ac_profile(u) = get_user_profile(ac_reload(u))
"The names of the account page's active panels."
ac_panels(r) = Set(p.name for tab in r.context["panels_by_tab"] for p in tab["panels"])
ac_panel(r, name) = only(p for tab in r.context["panels_by_tab"] for p in tab["panels"] if p.name == name)
"Wagtail's post_form: every panel's data, with `extra`."
function ac_post(c, user, extra = Dict{String,String}())
    d = Dict{String,String}("name_email-first_name" => "Test", "name_email-last_name" => "User", "name_email-email" => user.email,
                            "notifications-submitted_notifications" => "false", "notifications-approved_notifications" => "false",
                            "notifications-rejected_notifications" => "true", "notifications-updated_comments_notifications" => "true",
                            "locale-preferred_language" => "es", "locale-current_time_zone" => "Europe/London",
                            "theme-theme" => "dark", "theme-density" => "default", "theme-contrast" => "system", "keyboard-shortcuts" => "true")
    merge!(d, extra)
    # (Django's CheckboxInput: "false" is off; Juango's: an absent box is)
    for (k, v) in collect(d)
        v == "false" && delete!(d, k)
    end
    post(c, ac_url(), d)
end
ac_redirects(r) = r.status == 302 && Juango.getheader(r, "Location") == ac_url()
const AC_LANGS = [("en", "English"), ("es", "Spanish"), ("fr", "French"), ("id", "Indonesian")]
ac_block(f; kw...) = cms_block(f; LANGUAGES = AC_LANGS, kw...)

@testset "TestAccountSection" begin
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_account_view
        r = get(c, ac_url())
        @test r.status == 200 && "cms/admin/account/account.html" in r.templates
        @test issubset(Set(["name_email", "notifications", "locale", "theme", "password"]), ac_panels(r))
        h = text(r)
        # (these fields may hide themselves)
        @test occursin("Email", h) && occursin("Preferred language", h)
        @test occursin("Current time zone", h) == Juango.settings.USE_TZ
        @test occursin("enctype=\"multipart/form-data\"", h)
        @test occursin("Name and Email", h)
        @test [(b["url"], b["title"]) for b in r.context["breadcrumbs"]] == [("", "Account")]
        # (the heading: JuangoCMS's header shows the title)
        @test occursin(">Account<", h)
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_name_post
        @test ac_redirects(ac_post(c, user, Dict("name_email-first_name" => "Fox", "name_email-last_name" => "Mulder")))
        u = ac_reload(user)
        @test u.first_name == "Fox" && u.last_name == "Mulder"
        # test_change_email_post
        @test ac_redirects(ac_post(c, u, Dict("name_email-email" => "test@email.com")))
        @test ac_reload(user).email == "test@email.com"
        # test_change_email_not_valid
        r = ac_post(c, u, Dict("name_email-email" => "test@email"))
        @test r.status == 200
        @test haskey(r.context["panels_by_tab"][1]["panels"][1].form.errors, :email)
        @test ac_reload(user).email != "test@email"
    end
    ac_block(; WAGTAIL_EMAIL_MANAGEMENT_ENABLED = false) do
        # test_with_email_management_disabled
        c = Client(); ac_login(c)
        r = get(c, ac_url())
        @test r.status == 200 && "cms/admin/account/account.html" in r.templates
        @test !occursin("id_name_email-email", text(r))
        @test !occursin("Name and Email", text(r)) && occursin("Name", text(r))
    end
    ac_block(; WAGTAIL_PASSWORD_MANAGEMENT_ENABLED = false) do
        # test_account_view_with_password_management_disabled, test_change_password_view_disabled
        c = Client(); ac_login(c)
        r = get(c, ac_url())
        @test r.status == 200 && "cms/admin/account/account.html" in r.templates
        @test !occursin("Change password", text(r))
        @test !("password" in ac_panels(r))
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_password
        @test ac_redirects(ac_post(c, user, Dict("password-old_password" => "password", "password-new_password1" => "newpassword",
                                                 "password-new_password2" => "newpassword")))
        @test Juango.check_password(ac_reload(user), "newpassword")
        # (still logged in: update_session_auth_hash)
        @test get(c, ac_url()).status == 200
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_password_whitespaced (the whitespace kept)
        @test ac_redirects(ac_post(c, user, Dict("password-old_password" => "password", "password-new_password1" => "  whitespaced_password  ",
                                                 "password-new_password2" => "  whitespaced_password  ")))
        @test Juango.check_password(ac_reload(user), "  whitespaced_password  ")
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_password_post_password_mismatch
        r = ac_post(c, user, Dict("password-old_password" => "password", "password-new_password1" => "newpassword",
                                  "password-new_password2" => "badpassword"))
        @test r.status == 200
        password_form = ac_panel(r, "password").form
        @test haskey(password_form.errors, :new_password2)
        @test "The two password fields didn’t match." in password_form.errors[:new_password2]
        @test Juango.check_password(ac_reload(user), "password")
        # test_ignore_change_password_if_only_old_password_supplied
        @test ac_redirects(ac_post(c, user, Dict("password-old_password" => "password", "password-new_password1" => "", "password-new_password2" => "")))
        @test Juango.check_password(ac_reload(user), "password")
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_notifications (Wagtail's extra data has no prefix: the post_form's own values count)
        @test ac_redirects(ac_post(c, user, Dict("submitted_notifications" => "false", "approved_notifications" => "false",
                                                 "rejected_notifications" => "true", "updated_comments_notifications" => "true")))
        profile = ac_profile(user)
        @test profile.submitted_notifications == false && profile.approved_notifications == false
        @test profile.rejected_notifications == true && profile.updated_comments_notifications == true
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_language_preferences
        @test ac_redirects(ac_post(c, user, Dict("locale-preferred_language" => "es")))
        @test ac_profile(user).preferred_language == "es"
        # (the language and the theme in the admin's <html>)
        @test occursin("<html lang=\"es\" dir=\"ltr\" class=\"w-theme-dark w-density-default w-contrast-system\">", text(get(c, reverse_url("cmsadmin:home"))))
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_unset_language_preferences
        profile = get_user_profile(user); profile.preferred_language = "en"; save!(profile)
        @test ac_redirects(ac_post(c, user, Dict("locale-preferred_language" => "")))
        profile = ac_profile(user)
        @test profile.preferred_language == ""
        @test preferred_language(profile) == "en"           # (the current language)
    end
    ac_block(; WAGTAILADMIN_PERMITTED_LANGUAGES = [("en", "English"), ("es", "Spanish")]) do
        # test_available_admin_languages_with_permitted_languages
        @test JuangoCMS.available_admin_languages() == [("en", "English"), ("es", "Spanish")]
    end
    ac_block() do
        # test_available_admin_languages_by_default (Wagtail's: the languages it's translated into; JuangoCMS's: LANGUAGES)
        @test JuangoCMS.available_admin_languages() == AC_LANGS
    end
    ac_block(; LANGUAGE_CODE = "id") do
        # test_default_language_follows_server_setting
        c = Client(); ac_login(c)
        r = get(c, ac_url())
        @test r.status == 200
        m = match(r"<select[^>]*name=\"locale-preferred_language\"[^>]*>\s*<option value=\"\"[^>]*>([^<]*)</option>", text(r))
        @test m !== nothing && strip(m[1]) == "Use server language: Bahasa Indonesia"
    end
    ac_block(; WAGTAILADMIN_PERMITTED_LANGUAGES = [("en", "English")]) do
        # test_not_show_options_if_only_one_language_is_permitted
        c = Client(); ac_login(c)
        @test !occursin("Preferred language", text(get(c, ac_url())))
    end
    if Juango.settings.USE_TZ
        ac_block() do
            c = Client(); user = ac_login(c)
            # test_change_current_time_zone
            @test ac_redirects(ac_post(c, user, Dict("locale-current_time_zone" => "Pacific/Fiji")))
            @test ac_profile(user).current_time_zone == "Pacific/Fiji"
            # test_unset_current_time_zone
            @test ac_redirects(ac_post(c, user, Dict("locale-current_time_zone" => "")))
            @test ac_profile(user).current_time_zone == ""
        end
        ac_block(; WAGTAIL_USER_TIME_ZONES = ["Africa/Addis_Ababa", "America/Argentina/Buenos_Aires"]) do
            # test_available_admin_time_zones_with_permitted_time_zones
            @test JuangoCMS.available_admin_time_zones() == ["Africa/Addis_Ababa", "America/Argentina/Buenos_Aires"]
        end
        ac_block() do
            # test_available_admin_time_zones_by_default (Wagtail's select's Stimulus attributes left out)
            @test JuangoCMS.available_admin_time_zones() == sort(String[string(z) for z in Juango.TimeZones.timezone_names()])
            c = Client(); ac_login(c)
            @test occursin(r"<select[^>]*name=\"locale-current_time_zone\"", text(get(c, ac_url())))
        end
        ac_block(; WAGTAIL_USER_TIME_ZONES = ["Europe/London"]) do
            # test_not_show_options_if_only_one_time_zone_is_permitted
            c = Client(); ac_login(c)
            @test !occursin("Current time zone", text(get(c, ac_url())))
        end
        ac_block(; WAGTAIL_USER_TIME_ZONES = ["Europe/London"], WAGTAILADMIN_PERMITTED_LANGUAGES = [("en", "English")]) do
            # test_doesnt_render_locale_panel_when_only_one_timezone_and_one_locale_permitted
            c = Client(); ac_login(c)
            @test !("locale" in ac_panels(get(c, ac_url())))
        end
    else
        ac_block() do
            # test_not_show_options_if_timezone_support_disabled
            c = Client(); ac_login(c)
            @test !occursin("Current time zone", text(get(c, ac_url())))
        end
    end
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_change_theme_post
        @test ac_redirects(ac_post(c, user, Dict("theme-theme" => "light")))
        @test ac_profile(user).theme == "light"
        # test_change_contrast_post
        @test ac_redirects(ac_post(c, user, Dict("theme-contrast" => "more_contrast")))
        @test ac_profile(user).contrast == "more_contrast"
        # test_change_density_post
        @test ac_redirects(ac_post(c, user, Dict("theme-density" => "snug")))
        @test ac_profile(user).density == "snug"
        # test_change_keyboard_shortcut_preference (Wagtail's extra data has no prefix: its own value is "true"; here the
        # box left out of the form's own field)
        @test ac_redirects(ac_post(c, user, Dict("theme-keyboard_shortcuts" => "false")))
        @test ac_profile(user).keyboard_shortcuts == false
    end
    # test_sensitive_post_parameters
    cms_block() do
        user = ac_login(Client())
        req = Juango.post(Juango.RequestFactory(), ac_url(), Dict{String,Any}())
        req.user = user
        req.resolver_match.view(req; req.resolver_match.kwargs...)
        @test req.sensitive_post_parameters === :all
    end
    # (and so a non-DEBUG error report leaves out the passwords posted to the account page, the admin's login, the
    # frontend login and the password reset: Juango's own, not Wagtail's)
    cms_block() do
        user = ac_login(Client())
        secret = join(["hunter", "two"], "-")      # (built: the report's source excerpts mustn't hold it)
        for (path, data) in [(ac_url(), Dict{String,Any}("password-old_password" => secret, "password-new_password1" => secret)),
                             (reverse_url("cmsadmin:login"), Dict{String,Any}("username" => "nobody", "password" => secret)),
                             (reverse_url("cms_login"), Dict{String,Any}("username" => "nobody", "password" => secret))]
            req = Juango.post(Juango.RequestFactory(), path, data)
            req.user = path == ac_url() ? user : Juango.AnonymousUser()
            req.resolver_match.view(req; req.resolver_match.kwargs...)
            Juango.override_settings(DEBUG = false) do
                report = Juango.get_traceback_text(Juango.ExceptionReporter(req, ErrorException("boom"), backtrace(); is_email = true))
                @test occursin("boom", report)
                @test !occursin(secret, report)
            end
        end
    end
end

@testset "TestAccountManagementForNonModerator" begin
    cms_block() do
        # (Wagtail's "Editors" group: adding and editing pages at the root, and the editor's access)
        editors = create(Juango.Group; name = "cmstest Editors")
        root = get(objects(Page); depth = 1)
        for pt in ("add", "change")
            grant_page_permission!(editors, root, pt)
        end
        submitter = cms_user("ac-submitter"; access_admin = true)
        Juango.add!(submitter.groups, editors)
        c = Client(); force_login!(c, submitter)
        # test_notification_preferences_panel_reduced_for_non_moderators
        r = get(c, ac_url())
        names = [f.name for f in ac_panel(r, "notifications").form.fields]
        @test :approved_notifications in names && :rejected_notifications in names
        @test !(:submitted_notifications in names)
        @test :updated_comments_notifications in names
    end
end

@testset "TestAccountManagementForAdminOnlyUser" begin
    cms_block() do
        admin_only_group = create(Juango.Group; name = "cmstest Admin Only")
        Juango.add!(admin_only_group.permissions, get(objects(Juango.Permission); codename = "access_admin"))
        admin_only_user = cms_user("ac-admin-only")
        Juango.add!(admin_only_user.groups, admin_only_group)
        c = Client(); force_login!(c, admin_only_user)
        # test_notification_preferences_not_rendered_for_admin_only_users
        @test !("notifications" in ac_panels(get(c, ac_url())))
    end
end

@testset "UserProfile" begin
    cms_block() do
        # (wagtail/users/tests: get_for_user makes one with the defaults, once)
        u = cms_user("ac-submitter")
        p = get_user_profile(u)
        @test p.submitted_notifications && p.approved_notifications && p.rejected_notifications && p.updated_comments_notifications
        @test p.preferred_language == "" && p.current_time_zone == "" && p.theme == "system" && p.density == "default" && p.contrast == "system"
        @test p.dismissibles == Dict() && p.keyboard_shortcuts
        @test get_user_profile(u).id == p.id && count(filter(objects(UserProfile); user_id = u.pk)) == 1
        @test profile_time_zone(p) == string(Juango.settings.TIME_ZONE)
        # (notification_enabled: the profile's preference)
        @test notification_enabled(u, "approved")
        p.approved_notifications = false; save!(p)
        @test !notification_enabled(u, "approved") && notification_enabled(u, "rejected")
    end
end

# --- TestAccountUploadAvatar --------------------------------------------------------------------------------------------

const AL_RED = (255, 0, 0)
"Wagtail's create_image_file: a red image of `size` in the format its name's extension names."
function al_avatar_file(; size = (800, 800), name = "test.png")
    r = JuangoCMS.Imaging.Raster(size[1], size[2], AL_RED)
    jpg = lowercase(splitext(name)[2]) in (".jpg", ".jpeg")
    UploadedFile(name, jpg ? JuangoCMS.Imaging.save_as_jpeg(r) : JuangoCMS.Imaging.save_as_png(r); content_type = jpg ? "image/jpeg" : "image/png")
end
"A JPEG with an EXIF orientation (an APP1 segment after its SOI, as Pillow writes `exif=`)."
function al_exif_jpeg(size, orientation)
    b = JuangoCMS.Imaging.save_as_jpeg(JuangoCMS.Imaging.Raster(size[1], size[2], AL_RED))
    tiff = UInt8[0x4d, 0x4d, 0x00, 0x2a, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, UInt8(orientation), 0, 0, 0, 0, 0, 0]
    payload = vcat(Vector{UInt8}(b"Exif\0\0"), tiff)
    n = length(payload) + 2
    vcat(b[1:2], UInt8[0xff, 0xe1, UInt8(n >> 8), UInt8(n & 0xff)], payload, b[3:end])
end
al_image_size(up) = JuangoCMS.Imaging.get_size(JuangoCMS.Imaging.open_image(read(up)))
"Wagtail's post_form with files: every panel's data, with `extra` (uploads too)."
function al_avatar_post(c, user, extra = Dict{String,Any}())
    d = Dict{String,Any}("name_email-first_name" => "Test", "name_email-last_name" => "User", "name_email-email" => user.email,
                         "notifications-rejected_notifications" => "true", "notifications-updated_comments_notifications" => "true",
                         "locale-preferred_language" => "es", "locale-current_time_zone" => "Europe/London",
                         "theme-theme" => "dark", "theme-density" => "default", "theme-contrast" => "system", "keyboard-shortcuts" => "true")
    post(c, ac_url(), merge!(d, extra))
end
al_reload_profile(p) = get(objects(UserProfile); id = p.id)

@testset "TestAccountUploadAvatar" begin
    ac_block() do
        c = Client(); user = ac_login(c)
        # test_account_view
        r = get(c, ac_url())
        @test r.status == 200 && occursin("Upload a profile picture", text(r))
        @test "avatar" in ac_panels(r)
        # test_set_custom_avatar_stores_and_get_custom_avatar
        @test ac_redirects(al_avatar_post(c, user, Dict("avatar-avatar" => al_avatar_file(; size = (100, 100), name = "other.png"))))
        profile = al_reload_profile(get_user_profile(user))
        @test occursin("other.png", profile.avatar.url) && startswith(profile.avatar.name, "avatar_images/avatar_")
        # (the comments' authors show it: Wagtail's avatar_url)
        @test JuangoCMS.user_avatar_url(user) == profile.avatar.url
        # test_user_upload_another_image_removes_previous_one
        old_avatar_path = profile.avatar.path
        @test isfile(old_avatar_path)
        @test ac_redirects(al_avatar_post(c, user, Dict("avatar-avatar" => al_avatar_file(; size = (100, 100), name = "another.png"))))
        profile = al_reload_profile(profile)
        @test occursin("another.png", profile.avatar.url)
        @test !isfile(old_avatar_path)
        # test_no_value_preserves_current_avatar
        old_url = profile.avatar.url
        @test ac_redirects(al_avatar_post(c, user))
        profile = al_reload_profile(profile)
        @test profile.avatar.url == old_url && endswith(profile.avatar.url, ".png")
        # test_clear_removes_current_avatar (as Wagtail's: "avatar-clear" isn't the field's clear box, and no upload keeps the picture)
        @test ac_redirects(al_avatar_post(c, user, Dict("avatar-clear" => "on")))
        @test !isempty(al_reload_profile(profile).avatar)
        # (not an image: the form's error)
        r = al_avatar_post(c, user, Dict("avatar-avatar" => UploadedFile("bad.png", b"not an image"; content_type = "image/png")))
        @test r.status == 200 && occursin("Upload a valid image", text(r))
    end
    # test_avatar_resize_large_image
    @test all(<=(400), al_image_size(JuangoCMS.resized_avatar(al_avatar_file(; size = (800, 800), name = "large_image.jpg"))))
    # test_avatar_no_resize_small_image
    @test al_image_size(JuangoCMS.resized_avatar(al_avatar_file(; size = (300, 300), name = "small_image.jpg"))) == (300, 300)
    # test_avatar_resize_width_greater_than_height
    @test al_image_size(JuangoCMS.resized_avatar(al_avatar_file(; size = (500, 300), name = "wide_image.jpg"))) == (400, 240)
    # test_avatar_resize_height_greater_than_width
    @test al_image_size(JuangoCMS.resized_avatar(al_avatar_file(; size = (300, 500), name = "tall_image.jpg"))) == (240, 400)
    # test_avatar_resize_applies_exif_orientation
    up = JuangoCMS.resized_avatar(UploadedFile("rotated_image.jpg", al_exif_jpeg((800, 450), 6); content_type = "image/jpeg"))
    img = JuangoCMS.Imaging.open_image(read(up))
    @test JuangoCMS.Imaging.get_size(img) == (225, 400) && img.orientation == 1
    # test_avatar_preserves_original_format
    up = JuangoCMS.resized_avatar(al_avatar_file(; size = (500, 500), name = "test.jpg"))
    @test endswith(up.name, ".jpg") && JuangoCMS.Imaging.image_format(read(up)) === :jpeg
    up = JuangoCMS.resized_avatar(al_avatar_file(; size = (500, 500), name = "test.png"))
    @test endswith(up.name, ".png") && JuangoCMS.Imaging.image_format(read(up)) === :png
end
