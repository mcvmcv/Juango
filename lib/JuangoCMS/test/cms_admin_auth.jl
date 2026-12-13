# The editor's login, logout and password reset views (src/admin/views.jl, src/admin/account.jl), with Wagtail's tests ported:
# wagtail/admin/tests/test_account_management.py's TestAuthentication and TestPasswordReset, and
# wagtail/admin/tests/test_password_reset.py's TestUserPasswordReset. Wagtail's test classes are the testsets, their test
# methods comments. Left out: test_password_reset_email_contains_username's and test_password_reset_no_username_when_email_is_username's
# custom user models (Wagtail's CustomUser and EmailUser test apps; the username line is tested with Juango's User, whose
# username isn't its email). Helpers are named al_.
# julia --project=test lib/JuangoCMS/test/cms_admin_auth.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

append!(CMS_TEST_USERNAMES, ["al-test", "al-unprivileged"])

al_auth_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
al_location(r) = Juango.getheader(r, "Location")
"A user with the password `password` (Wagtail's create_superuser / create_user)."
function al_auth_user(username; superuser = false, password = "password", email = nothing)
    u = cms_user(username; superuser = superuser)
    email === nothing || (u.email = email)
    Juango.set_password!(u, password); save!(u)
    u
end
const AL_XHR = Dict("X-Requested-With" => "XMLHttpRequest")

@testset "TestAuthentication" begin
    cms_block() do
        c = Client()
        # test_login_view
        r = get(c, al_auth_url("login"))
        @test r.status == 200 && "cms/admin/login.html" in r.templates
        # test_login_view_post
        u = al_auth_user("al-test"; superuser = true, email = "al-test@email.com")
        r = post(c, al_auth_url("login"), Dict("username" => "al-test", "password" => "password", "next" => al_auth_url("home")))
        @test r.status == 302 && al_location(r) == al_auth_url("home")
        @test string(c.session["_auth_user_id"]) == string(u.pk)
        # test_already_logged_in_redirect
        r = get(c, al_auth_url("login"))
        @test r.status == 302 && al_location(r) == al_auth_url("home")
        # test_logout
        r = post(c, al_auth_url("logout"))
        @test r.status == 302 && al_location(r) == al_auth_url("login")
        @test !haskey(c.session, "_auth_user_id")
        # test_logout_redirect_with_custom_login_url
        cms_login(c)
        override_settings(; WAGTAILADMIN_LOGIN_URL = "cmsadmin:account") do
            r = post(c, al_auth_url("logout"))
            @test r.status == 302 && al_location(r) == al_auth_url("account")
        end
        @test !haskey(c.session, "_auth_user_id")
        # test_not_logged_in_redirect
        c = Client()
        r = get(c, al_auth_url("home"))
        @test r.status == 302 && al_location(r) == al_auth_url("login") * "?next=" * al_auth_url("home")
        # test_not_logged_in_gives_403_to_ajax_requests
        @test get(c, al_auth_url("home"); headers = AL_XHR).status == 403
        # test_not_logged_in_redirect_default_settings
        override_settings(; LOGIN_URL = "/accounts/somewhere-else/") do
            r = get(c, al_auth_url("home"))
            @test r.status == 302 && al_location(r) == al_auth_url("login") * "?next=" * al_auth_url("home")
        end
        # (WAGTAILADMIN_LOGIN_URL is where the editor sends a visitor who isn't logged in, as Wagtail's reject_request)
        override_settings(; WAGTAILADMIN_LOGIN_URL = "/accounts/login/") do
            r = get(c, al_auth_url("home"))
            @test r.status == 302 && al_location(r) == "/accounts/login/?next=" * al_auth_url("home")
        end
        # test_logged_in_as_non_privileged_user_doesnt_redirect
        al_auth_user("al-unprivileged"; password = "123")
        @test Juango.login!(c; username = "al-unprivileged", password = "123")
        r = get(c, al_auth_url("login"))
        @test r.status == 200 && "cms/admin/login.html" in r.templates
        # test_logged_in_no_permission_redirect
        r = get(c, al_auth_url("home"))
        @test r.status == 302 && al_location(r) == al_auth_url("login") * "?next=" * al_auth_url("home")
        @test occursin("You do not have permission to access the admin", text(get(c, al_location(r))))
        # test_logged_in_no_permission_gives_403_to_ajax_requests
        @test get(c, al_auth_url("home"); headers = AL_XHR).status == 403
    end
end

"Wagtail's setup_password_reset_confirm_tests: the token in the client's session and the confirm URL's kwargs with Django's reset_url_token."
function al_reset_session!(c, u)
    s = c.session
    s["_password_reset_token"] = Juango.make_reset_token(u)
    Juango.save_session!(s)
    (; uidb64 = Juango.uid_encode(u.id), token = "set-password")
end

@testset "TestPasswordReset" begin
    cms_block(; AUTH_PASSWORD_VALIDATORS = Any[]) do       # (no password validators, as Wagtail's test settings)
        u = al_auth_user("al-test"; superuser = true, email = "al-test@email.com")
        c = Client()
        empty!(Juango.outbox)
        # test_password_reset_view
        r = get(c, al_auth_url("password_reset"))
        @test r.status == 200 && "cms/admin/account/password_reset/form.html" in r.templates
        # test_password_reset_view_post
        r = post(c, al_auth_url("password_reset"), Dict("email" => "al-test@email.com"))
        @test r.status == 302 && al_location(r) == al_auth_url("password_reset_done")
        @test length(Juango.outbox) == 1
        @test Juango.outbox[1].to == ["al-test@email.com"] && Juango.outbox[1].subject == "Password reset"
        # (the emailed link works)
        m = match(r"http://testserver(/\S+)", Juango.outbox[1].body)
        @test m !== nothing
        r = get(c, m[1])
        @test r.status == 302 && endswith(al_location(r), "/set-password/")
        r = get(c, al_location(r))
        @test r.status == 200 && r.context["validlink"] == true
        empty!(Juango.outbox)
        # test_password_reset_view_post_unknown_email
        r = post(c, al_auth_url("password_reset"), Dict("email" => "unknown@email.com"))
        @test r.status == 302 && al_location(r) == al_auth_url("password_reset_done")
        @test isempty(Juango.outbox)
        # test_password_reset_view_post_invalid_email
        r = post(c, al_auth_url("password_reset"), Dict("email" => "Hello world!"))
        @test r.status == 200
        @test "Enter a valid email address." in r.context["form"].errors[:email]
        @test isempty(Juango.outbox)

        # test_password_reset_confirm_view_invalid_link
        c = Client()
        kw = al_reset_session!(c, u)
        r = get(c, al_auth_url("password_reset_confirm"; uidb64 = kw.uidb64, token = "invalid-token"))
        @test r.status == 200 && "cms/admin/account/password_reset/confirm.html" in r.templates
        @test r.context["validlink"] == false
        @test occursin("The password reset link was invalid, possibly because it has already been used.", text(r))
        @test occursin("Request a new password reset", text(r))
        # test_password_reset_confirm_view
        r = get(c, al_auth_url("password_reset_confirm"; kw...))
        @test r.status == 200 && "cms/admin/account/password_reset/confirm.html" in r.templates
        # test_password_reset_confirm_view_post_password_mismatch
        r = post(c, al_auth_url("password_reset_confirm"; kw...), Dict("new_password1" => "newpassword", "new_password2" => "badpassword"))
        @test r.status == 200
        @test "The two password fields didn’t match." in r.context["form"].errors[:new_password2]
        @test Juango.check_password(reload_user(u), "password")
        # test_password_reset_confirm_view_post
        r = post(c, al_auth_url("password_reset_confirm"; kw...), Dict("new_password1" => "newpassword", "new_password2" => "newpassword"))
        @test r.status == 302 && al_location(r) == al_auth_url("password_reset_complete")
        @test Juango.check_password(reload_user(u), "newpassword")
        # test_password_reset_done_view
        r = get(c, al_auth_url("password_reset_done"))
        @test r.status == 200 && "cms/admin/account/password_reset/done.html" in r.templates
        # test_password_reset_complete_view
        r = get(c, al_auth_url("password_reset_complete"))
        @test r.status == 200 && "cms/admin/account/password_reset/complete.html" in r.templates
    end
end

@testset "TestUserPasswordReset" begin
    cms_block(; fixture = true) do
        u = get(objects(Juango.User); username = "siteeditor")
        Juango.set_password!(u, "password"); save!(u)
        c = Client()
        empty!(Juango.outbox)
        # test_login_has_password_reset_option
        r = get(c, al_auth_url("login"))
        @test r.status == 200 && occursin("Forgotten password?", text(r))
        override_settings(; WAGTAIL_PASSWORD_RESET_ENABLED = false) do
            # test_login_has_no_password_reset_option_when_disabled
            r = get(c, al_auth_url("login"))
            @test r.status == 200 && !occursin("Forgotten password?", text(r))
            # test_password_reset_view_disabled
            @test get(c, al_auth_url("password_reset")).status == 404
            @test get(c, al_auth_url("password_reset_done")).status == 404
        end
        # (WAGTAIL_PASSWORD_MANAGEMENT_ENABLED = false turns it off too)
        override_settings(; WAGTAIL_PASSWORD_MANAGEMENT_ENABLED = false) do
            @test get(c, al_auth_url("password_reset")).status == 404
            @test !occursin("Forgotten password?", text(get(c, al_auth_url("login"))))
        end
        # test_email_found_default_url
        r = post(c, al_auth_url("password_reset"), Dict("email" => "siteeditor@example.com"))
        @test r.status == 302 && length(Juango.outbox) == 1
        @test occursin("testserver", Juango.outbox[1].body)
        # test_password_reset_email_contains_username (Juango's User: the username isn't the email)
        @test occursin("Your username (in case you've forgotten): siteeditor", Juango.outbox[1].body)
        empty!(Juango.outbox)
        # test_email_found_base_url
        override_settings(; WAGTAILADMIN_BASE_URL = "http://mysite.com") do
            r = post(c, al_auth_url("password_reset"), Dict("email" => "siteeditor@example.com"))
            @test r.status == 302 && length(Juango.outbox) == 1
            @test occursin("http://mysite.com" * al_auth_url("password_reset"), Juango.outbox[1].body)
        end
        empty!(Juango.outbox)
        # test_email_without_base_url
        override_settings(; WAGTAILADMIN_BASE_URL = nothing) do
            r = post(c, al_auth_url("password_reset"), Dict("email" => "siteeditor@example.com"))
            @test r.status == 302 && length(Juango.outbox) == 1
        end
        empty!(Juango.outbox)
        # (a user without a usable password gets no email, as Django's)
        u.password = "!"; save!(u)
        post(c, al_auth_url("password_reset"), Dict("email" => "siteeditor@example.com"))
        @test isempty(Juango.outbox)
    end
end
