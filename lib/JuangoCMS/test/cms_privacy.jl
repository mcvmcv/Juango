# JuangoCMS's view restrictions (#412), with Wagtail's own tests ported: wagtail/tests/test_page_privacy.py,
# test_views.py (TestLoginView), wagtail/admin/tests/test_privacy.py, the default privacy tests of
# admin/tests/pages/test_create_page.py, and wagtail/documents/tests/test_collection_privacy.py, on Wagtail's test
# fixture (its view restrictions included). Left out: Wagtail's privacy-switch.js script tag
# (the editor's script does the same inline) and the " (simple page)" Wagtail's test SimplePage adds to its admin title.
# The queryset filters (public, not_public, private), copying restrictions with a page and test_page_queryset's tests
# are in cms_pages.jl; aliases' restrictions are in cms_aliases.jl too.
# julia --project=test lib/JuangoCMS/test/cms_privacy.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module PvTests
using Juango, JuangoCMS
"What the page type's get_default_privacy_setting gives (Wagtail's tests mock SimplePage's)."
const PV_DEFAULT_PRIVACY = Ref{Any}(Dict{String,Any}("type" => "none"))
@model struct PvDefaultPrivacyPage <: Page
    content = TextField()
    Meta(app_label = "cmstests", table = "cmstests_pvdefaultprivacypage", template = "tests/simple_page.html")
end
JuangoCMS.get_default_privacy_setting(p::PvDefaultPrivacyPage, req) = PV_DEFAULT_PRIVACY[]
end # module PvTests

redirect_stdout(devnull) do
    ms = Any[PvTests.PvDefaultPrivacyPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

# --- helpers (all named pv_: test files share one process) -----------------------------------------------------------

pv_aurl(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
pv_json(r) = Juango.JSON.parse(text(r))
"The text of a `<label for=...>` in some HTML, its tags taken out (Wagtail's soup.select_one(...).text.strip())."
function pv_label_text(html, for_id)
    m = match(Regex("<label[^>]*for=\"" * for_id * "\"[^>]*>(.*?)</label>", "s"), html)
    m === nothing ? nothing : strip(replace(replace(m.captures[1], r"<[^>]*>" => ""), r"\s+" => " "))
end
"The class of the element with `data-w-zone-switch-key-value=key` (Wagtail's privacy indicators)."
function pv_zone_class(html, key)
    m = match(Regex("<[a-z]+[^>]*data-w-zone-switch-key-value=\"\\Q" * key * "\\E\"[^>]*>"), html)
    m === nothing && return nothing
    c = match(r"class=\"([^\"]*)\"", m.match)
    c === nothing ? String[] : split(c.captures[1])
end
pv_choice_values(form, name) = [string(c isa Pair ? c.first : c[1]) for c in form[name].field.choices]
pv_has_field(form, name) = any(f -> f.name === Symbol(name), form.fields)
pv_value(form, name) = Juango.display_value(form[name])
"Wagtail's TestCase without a fixture: the root and home pages (the home page id 2, as Wagtail's) and the default site."
function pv_bare_block(f; kw...)
    cms_block(; fixture = false, kw...) do
        ct = get_for_model(Page)
        create(Page; id = 1, title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id, path = "0001", depth = 1,
               numchild = 1, url_path = "/")
        home = create(Page; id = 2, title = "Welcome to your new Wagtail site!", draft_title = "Welcome to your new Wagtail site!",
                      slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0, url_path = "/home/")
        create(JuangoCMS.Site; hostname = "localhost", root_page_id = home.id, is_default_site = true)
        JuangoCMS.clear_site_root_paths_cache!()
        f()
    end
end

# --- wagtail/tests/test_page_privacy.py -------------------------------------------------------------------------------

@testset "wagtail test_page_privacy: TestPagePrivacy" begin
    cms_block() do
        secret_plans_page = page_at("/home/secret-plans/")
        view_restriction = get(objects(PageViewRestriction); page_id = secret_plans_page.id)
        @test exists(filter(objects(Juango.Group); name = "Event editors"))
        # test_anonymous_user_must_authenticate
        c = Client()
        r = get(c, "/secret-plans/")
        @test r.templates[1] == "cms/password_required.html"
        # (test that preview attributes are set on the request: JuangoCMS's is_preview; it has no preview_mode attribute)
        @test !is_preview(r.context["request"])
        submit_url = "/_util/authenticate_with_password/$(view_restriction.id)/$(secret_plans_page.id)/"
        @test assert_contains(r, "<form action=\"$submit_url\"")
        @test assert_contains(r, "<input id=\"id_return_url\" name=\"return_url\" type=\"hidden\" value=\"/secret-plans/\" />"; html = true)
        # (posting the wrong password should redisplay the password page)
        r = post(c, submit_url, Dict("password" => "wrongpassword", "return_url" => "/secret-plans/"))
        @test r.templates[1] == "cms/password_required.html"
        @test assert_contains(r, "<form action=\"$submit_url\"")
        # (posting the correct password should redirect back to return_url)
        r = post(c, submit_url, Dict("password" => "swordfish", "return_url" => "/secret-plans/"))
        @test assert_redirects(r, "/secret-plans/")
        # (now requests to /secret-plans/ should pass authentication)
        r = get(c, "/secret-plans/")
        @test r.templates[1] == "tests/simple_page.html"
        logout!(c)
        # (posting an invalid return_url will redirect to default login redirect)
        override_settings(; LOGIN_REDIRECT_URL = "/") do
            r = post(c, submit_url, Dict("password" => "swordfish", "return_url" => "https://invaliddomain.com"))
            @test assert_redirects(r, "/")
        end
    end
    cms_block(; WAGTAIL_PASSWORD_REQUIRED_TEMPLATE = "tests/custom_page_password_required.html") do
        # test_anonymous_user_must_authenticate_with_custom_password_required_template
        r = get(Client(), "/secret-plans/")
        @test r.templates[1] != "cms/password_required.html"
        @test r.templates[1] == "tests/custom_page_password_required.html"
    end
    cms_block() do
        view_restriction = get(objects(PageViewRestriction); page_id = page_at("/home/secret-plans/").id)
        # test_view_restrictions_apply_to_subpages
        underpants_page = page_at("/home/secret-plans/steal-underpants/")
        c = Client()
        r = get(c, "/secret-plans/steal-underpants/")
        # (check that we're overriding the default password_required template for this page type)
        @test r.templates[1] == "tests/event_page_password_required.html"
        submit_url = "/_util/authenticate_with_password/$(view_restriction.id)/$(underpants_page.id)/"
        @test assert_contains(r, "<title>Steal underpants</title>")
        @test assert_contains(r, "<form action=\"$submit_url\"")
        @test assert_contains(r, "<input id=\"id_return_url\" name=\"return_url\" type=\"hidden\" value=\"/secret-plans/steal-underpants/\" />"; html = true)
        r = post(c, submit_url, Dict("password" => "wrongpassword", "return_url" => "/secret-plans/steal-underpants/"))
        @test r.templates[1] == "tests/event_page_password_required.html"
        @test assert_contains(r, "<form action=\"$submit_url\"")
        r = post(c, submit_url, Dict("password" => "swordfish", "return_url" => "/secret-plans/steal-underpants/"))
        @test assert_redirects(r, "/secret-plans/steal-underpants/")
        r = get(c, "/secret-plans/steal-underpants/")
        @test r.templates[1] == "tests/event_page.html"
    end
    cms_block() do
        view_restriction = get(objects(PageViewRestriction); page_id = page_at("/home/secret-plans/").id)
        # test_view_restrictions_apply_to_aliases
        secret_plans_page = page_at("/home/secret-plans/")
        secret_plans_alias_page = create_alias!(secret_plans_page; update_slug = "alias-secret-plans")
        r = get(Client(), "/alias-secret-plans/")
        @test r.templates[1] == "cms/password_required.html"
        submit_url = "/_util/authenticate_with_password/$(view_restriction.id)/$(secret_plans_alias_page.id)/"
        @test assert_contains(r, "<form action=\"$submit_url\"")
        @test assert_contains(r, "<input id=\"id_return_url\" name=\"return_url\" type=\"hidden\" value=\"/alias-secret-plans/\" />"; html = true)
        # test_view_restrictions_apply_to_subpages_of_aliases
        underpants_page = page_at("/home/secret-plans/steal-underpants/")
        underpants_alias_page = create_alias!(underpants_page; parent = secret_plans_alias_page)
        r = get(Client(), "/alias-secret-plans/steal-underpants/")
        @test r.templates[1] == "tests/event_page_password_required.html"
        submit_url = "/_util/authenticate_with_password/$(view_restriction.id)/$(underpants_alias_page.id)/"
        @test assert_contains(r, "<title>Steal underpants</title>")
        @test assert_contains(r, "<form action=\"$submit_url\"")
        @test assert_contains(r, "<input id=\"id_return_url\" name=\"return_url\" type=\"hidden\" value=\"/alias-secret-plans/steal-underpants/\" />"; html = true)
    end
    cms_block() do
        # test_group_restriction_with_anonymous_user
        r = get(Client(), "/secret-event-editor-plans/")
        @test assert_redirects(r, "/_util/login/?next=/secret-event-editor-plans/")
        # test_group_restriction_with_unpermitted_user
        c = Client(); cms_login(c; username = "eventmoderator")
        @test assert_redirects(get(c, "/secret-event-editor-plans/"), "/_util/login/?next=/secret-event-editor-plans/")
        # test_group_restriction_with_permitted_user
        c = Client(); cms_login(c; username = "eventeditor")
        r = get(c, "/secret-event-editor-plans/")
        @test r.status == 200 && assert_contains(r, "<title>Secret event editor plans</title>")
        # test_group_restriction_with_superuser
        c = Client(); cms_login(c; username = "superuser")
        r = get(c, "/secret-event-editor-plans/")
        @test r.status == 200 && assert_contains(r, "<title>Secret event editor plans</title>")
        # test_login_restriction_with_anonymous_user
        @test assert_redirects(get(Client(), "/secret-login-plans/"), "/_util/login/?next=/secret-login-plans/")
        # test_login_restriction_with_logged_in_user
        c = Client(); cms_login(c; username = "eventmoderator")
        r = get(c, "/secret-login-plans/")
        @test r.status == 200 && assert_contains(r, "<title>Secret login plans</title>")
        # test_password_protected_page_headers
        r = get(Client(), "/secret-plans/")
        @test r.templates[1] == "cms/password_required.html"
        cc = Juango.getheader(r, "Cache-Control")
        @test occursin("no-cache", cc) && occursin("no-store", cc) && occursin("must-revalidate", cc) && occursin("max-age=0", cc)
        # (JuangoCMS: a page under a login restriction is served not to be cached, as Wagtail's on_serve_page hook does)
        c = Client(); cms_login(c; username = "eventmoderator")
        @test occursin("no-store", Juango.getheader(get(c, "/secret-login-plans/"), "Cache-Control"))
    end
    cms_block() do
        # (JuangoCMS: a restriction and the session, as Wagtail's accept_request and mark_as_passed)
        r = get(objects(PageViewRestriction); page_id = page_at("/home/secret-plans/").id)
        req = cms_request("/secret-plans/")
        req.session = Juango.Session()
        req.user = Juango.AnonymousUser()
        @test !accept_request(r, req)
        mark_as_passed!(r, req)
        @test accept_request(r, req) && req.session["passed_page_view_restrictions"] == [r.id]
        @test Juango.get_expire_at_browser_close(req.session)
        @test string(r) == "Private, accessible with a shared password"
    end
end

# --- wagtail/tests/test_views.py: TestLoginView (the login page of private pages) ----------------------------------

@testset "wagtail test_views: TestLoginView" begin
    cms_block() do
        user = cms_user("test@email.com"; superuser = true)
        Juango.set_password!(user, "password"); save!(user)
        events_index = page_at("/home/events/")
        c = Client()
        # test_get
        r = get(c, reverse_url("cms_login"))
        @test r.status == 200
        @test assert_contains(r, "<h1>Log in</h1>")
        @test assert_not_contains(r, "<p>Your username and password didn't match. Please try again.</p>")
        # test_post_incorrect_password
        r = post(c, reverse_url("cms_login"), Dict("username" => "test@email.com", "password" => "wrongpassword", "next" => events_index.url))
        @test r.status == 200
        @test assert_contains(r, "<h1>Log in</h1>")
        @test assert_contains(r, "<p>Your username and password didn't match. Please try again.</p>")
        # test_post_correct_password
        r = post(c, reverse_url("cms_login"), Dict("username" => "test@email.com", "password" => "password", "next" => events_index.url))
        @test assert_redirects(r, events_index.url)
    end
    # (TestServeView's query counts: Wagtail's hooks mocked out; JuangoCMS's serve view is tested in cms_pages.jl)
end

# --- wagtail/admin/tests/test_privacy.py --------------------------------------------------------------------------

"Wagtail's TestSetPrivacyView/TestPrivacyIndicators setUp: public, private (a password) and private-groups pages, with children."
function pv_privacy_setup()
    homepage = get(objects(Page); id = 2)
    public_page = add_child!(homepage, CT.SimplePage(; title = "Public page", content = "hello", live = true))
    private_page = add_child!(get(objects(Page); id = 2), CT.SimplePage(; title = "Private page", content = "hello", live = true))
    create(PageViewRestriction; page = private_page, restriction_type = "password", password = "password123")
    private_child_page = add_child!(private_page, CT.SimplePage(; title = "Private child page", content = "hello", live = true))
    private_groups_page = add_child!(get(objects(Page); id = 2), CT.SimplePage(; title = "Private groups page", content = "hello", live = true))
    restriction = create(PageViewRestriction; page = private_groups_page, restriction_type = "groups")
    group = create(Juango.Group; name = "cmstest Private page group")
    group2 = create(Juango.Group; name = "cmstest Private page group2")
    Juango.add!(restriction.groups, group)
    Juango.add!(restriction.groups, group2)
    private_groups_child_page = add_child!(private_groups_page, CT.SimplePage(; title = "Private groups child page", content = "hello", live = true))
    (; homepage = get(objects(Page); id = 2), public_page, private_page, private_child_page, private_groups_page, group, group2,
       private_groups_child_page)
end

@testset "wagtail admin test_privacy: TestSetPrivacyView" begin
    pv_bare_block() do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_get_public
        url = pv_aurl("set_privacy"; page_id = s.public_page.id)
        r = get(c, url)
        @test r.status == 200
        @test assert_template_used(r, "cms/admin/shared/set_privacy.html")
        @test r.context["object"] == specific(s.public_page) && r.context["object"] isa CT.SimplePage
        @test r.context["action_url"] == url
        @test pv_value(r.context["form"], :restriction_type) == "none"
        # test_get_private
        url = pv_aurl("set_privacy"; page_id = s.private_page.id)
        r = get(c, url)
        @test r.status == 200
        @test assert_template_used(r, "cms/admin/shared/set_privacy.html")
        @test r.context["object"] == specific(s.private_page)
        @test r.context["action_url"] == url
        @test pv_value(r.context["form"], :restriction_type) == "password"
        @test pv_value(r.context["form"], :password) == "password123"
        @test pv_value(r.context["form"], :groups) == []
        # test_get_private_child
        r = get(c, pv_aurl("set_privacy"; page_id = s.private_child_page.id))
        @test r.status == 200
        parent_edit_url = pv_aurl("edit"; page_id = s.private_page.id)
        html = pv_json(r)["html"]
        @test pv_label_text(html, "id_restriction_type_0") == "Privacy is inherited from the ancestor page - Private page"
        @test occursin("<a href=\"$parent_edit_url\">Private page</a>", html)
        # test_get_private_groups
        url = pv_aurl("set_privacy"; page_id = s.private_groups_page.id)
        r = get(c, url)
        @test r.status == 200
        @test assert_template_used(r, "cms/admin/shared/set_privacy.html")
        @test r.context["object"] == specific(s.private_groups_page)
        @test r.context["action_url"] == url
        @test pv_value(r.context["form"], :restriction_type) == "groups"
        @test pv_value(r.context["form"], :password) == ""
        @test pv_value(r.context["form"], :groups) == [string(s.group.id), string(s.group2.id)]   # (the choices' keys, as text)
        # test_set_shared_password_page
        r = get(c, pv_aurl("set_privacy"; page_id = s.public_page.id))
        @test r.status == 200
        @test pv_has_field(r.context["form"], :password)
        @test occursin("data-field-input", pv_json(r)["html"])
    end
    pv_bare_block() do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_get_private_child_escapes_ancestor_title
        p = specific(s.private_page)
        p.title = "Private <script>alert('xss')</script> & page"
        p.draft_title = "Private <script>alert('xss')</script> & page"
        save!(p)
        r = get(c, pv_aurl("set_privacy"; page_id = s.private_child_page.id))
        @test r.status == 200
        parent_edit_url = pv_aurl("edit"; page_id = s.private_page.id)
        html = pv_json(r)["html"]
        @test occursin("<a href=\"$parent_edit_url\">Private &lt;script&gt;alert(&#x27;xss&#x27;)&lt;/script&gt; &amp; page</a>", html)
        @test !occursin("<script>alert('xss')</script>", html)
    end
    pv_bare_block() do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_set_password_restriction
        r = post(c, pv_aurl("set_privacy"; page_id = s.public_page.id), Dict("restriction_type" => "password", "password" => "helloworld", "groups" => String[]))
        @test r.status == 200
        j = pv_json(r)
        @test j["step"] == "set_privacy_done" && j["is_public"] == false
        @test exists(filter(objects(PageViewRestriction); page_id = s.public_page.id))
        restriction = get(objects(PageViewRestriction); page_id = s.public_page.id)
        @test restriction.password == "helloworld"
        @test restriction.restriction_type == "password"
        @test count(restriction.groups) == 0
    end
    pv_bare_block() do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_set_password_restriction_password_unset
        r = post(c, pv_aurl("set_privacy"; page_id = s.public_page.id), Dict("restriction_type" => "password", "password" => "", "groups" => String[]))
        @test r.status == 200
        @test pv_json(r)["step"] == "set_privacy"
        @test assert_form_error(r.context["form"], "password", "This field is required.")
        # test_set_password_restriction_password_unset_on_private_child
        r = post(c, pv_aurl("set_privacy"; page_id = s.private_child_page.id), Dict("restriction_type" => "password", "password" => "", "groups" => String[]))
        @test r.status == 200
        j = pv_json(r)
        @test j["step"] == "set_privacy"
        @test assert_form_error(r.context["form"], "password", "This field is required.")
        parent_edit_url = pv_aurl("edit"; page_id = s.private_page.id)
        @test pv_label_text(j["html"], "id_restriction_type_0") == "Privacy is inherited from the ancestor page - Private page"
        @test occursin("<a href=\"$parent_edit_url\">Private page</a>", j["html"])
        # test_unset_password_restriction
        r = post(c, pv_aurl("set_privacy"; page_id = s.private_page.id), Dict("restriction_type" => "none", "password" => "", "groups" => String[]))
        @test r.status == 200
        j = pv_json(r)
        @test j["step"] == "set_privacy_done" && j["is_public"] == true
        @test !exists(filter(objects(PageViewRestriction); page_id = s.private_page.id))
        r = get(c, pv_aurl("history"; page_id = s.private_page.id))
        @test occursin("Removed the $(JuangoCMS.hesc("'"))Private, accessible with a shared password$(JuangoCMS.hesc("'")) view restriction. The page is public.", text(r))
    end
    pv_bare_block(; WAGTAIL_PRIVATE_PAGE_OPTIONS = Dict("SHARED_PASSWORD" => false)) do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_unset_shared_password_page
        r = get(c, pv_aurl("set_privacy"; page_id = s.public_page.id))
        @test r.status == 200
        @test !pv_has_field(r.context["form"], :password)
        @test !("password" in pv_choice_values(r.context["form"], :restriction_type))
        @test !occursin("<div class=\"w-field__input\" data-field-input>", pv_json(r)["html"])
    end
    pv_bare_block() do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_set_group_restriction
        r = post(c, pv_aurl("set_privacy"; page_id = s.public_page.id),
                 Dict("restriction_type" => "groups", "password" => "", "groups" => [string(s.group.id), string(s.group2.id)]))
        @test r.status == 200
        j = pv_json(r)
        @test j["step"] == "set_privacy_done" && j["is_public"] == false
        @test exists(filter(objects(PageViewRestriction); page_id = s.public_page.id))
        restriction = get(objects(PageViewRestriction); page_id = s.public_page.id)
        @test restriction.restriction_type == "groups"
        @test restriction.password == ""
        @test Set(values_list(restriction.groups, :id; flat = true)) == Set([s.group.id, s.group2.id])
        # test_set_group_restriction_password_unset
        r = post(c, pv_aurl("set_privacy"; page_id = s.public_page.id), Dict("restriction_type" => "groups", "password" => "", "groups" => String[]))
        @test r.status == 200
        @test assert_form_error(r.context["form"], "groups", "Please select at least one group.")
        # test_unset_group_restriction
        r = post(c, pv_aurl("set_privacy"; page_id = s.private_page.id), Dict("restriction_type" => "none", "password" => "", "groups" => String[]))
        @test r.status == 200
        j = pv_json(r)
        @test j["step"] == "set_privacy_done" && j["is_public"] == true
        @test !exists(filter(objects(PageViewRestriction); page_id = s.private_page.id))
        # (JuangoCMS: a user who may not publish the page may not change its privacy, as Wagtail's can_set_view_restrictions)
        cn = Client(); force_login!(cn, cms_user("cmstest-admin"; access_admin = true))
        @test get(cn, pv_aurl("set_privacy"; page_id = s.public_page.id)).status == 302
    end
end

@testset "wagtail admin test_privacy: TestPrivacyIndicators" begin
    pv_bare_block() do
        c = Client(); cms_login(c)
        s = pv_privacy_setup()
        # test_explorer_public
        r = get(c, pv_aurl("explore"; parent_page_id = s.public_page.id))
        @test r.status == 200
        @test pv_zone_class(text(r), "!isPublic") == ["page-status-tag", "w-hidden"]
        @test pv_zone_class(text(r), "isPublic") == ["page-status-tag"]
        # test_explorer_private
        r = get(c, pv_aurl("explore"; parent_page_id = s.private_page.id))
        @test r.status == 200
        @test pv_zone_class(text(r), "!isPublic") == ["page-status-tag"]
        @test pv_zone_class(text(r), "isPublic") == ["page-status-tag", "w-hidden"]
        # test_explorer_private_child
        r = get(c, pv_aurl("explore"; parent_page_id = s.private_child_page.id))
        @test r.status == 200
        @test pv_zone_class(text(r), "!isPublic") == ["page-status-tag"]
        @test pv_zone_class(text(r), "isPublic") == ["page-status-tag", "w-hidden"]
        # test_explorer_list_homepage (Wagtail's homepage has the public and private pages under it; the private groups
        # page of TestSetPrivacyView's setUp is here too: two padlocks)
        r = get(c, pv_aurl("explore"; parent_page_id = s.homepage.id))
        @test r.status == 200
        @test assert_contains(r, "class=\"indicator privacy-indicator\""; count = 2)
        # test_explorer_list_private
        r = get(c, pv_aurl("explore"; parent_page_id = s.private_page.id))
        @test r.status == 200
        @test assert_contains(r, "class=\"indicator privacy-indicator\""; count = 1)
        # test_edit_public (Wagtail's privacy-switch.js script tag: the editor's own script does it)
        r = get(c, pv_aurl("edit"; page_id = s.public_page.id))
        @test r.status == 200
        @test pv_zone_class(text(r), "isPublic") == ["page-status-tag"]
        @test pv_zone_class(text(r), "!isPublic") == ["page-status-tag", "w-hidden"]
        @test occursin("data-privacy-url=\"$(pv_aurl("set_privacy"; page_id = s.public_page.id))\"", text(r))
        # test_edit_private
        r = get(c, pv_aurl("edit"; page_id = s.private_page.id))
        @test r.status == 200
        @test pv_zone_class(text(r), "!isPublic") == ["page-status-tag"]
        @test pv_zone_class(text(r), "isPublic") == ["page-status-tag", "w-hidden"]
        # test_edit_private_child
        r = get(c, pv_aurl("edit"; page_id = s.private_child_page.id))
        @test r.status == 200
        @test pv_zone_class(text(r), "!isPublic") == ["page-status-tag"]
        @test pv_zone_class(text(r), "isPublic") == ["page-status-tag", "w-hidden"]
        # test_private_page_options_only_password_groups (Wagtail changes the class's private_page_options; here its Meta)
        extra = Juango.modelmeta(CT.SimplePage).extra
        try
            extra[:private_page_options] = ["password", "groups"]
            r = get(c, pv_aurl("set_privacy"; page_id = s.public_page.id))
            @test pv_choice_values(r.context["form"], :restriction_type) == ["none", "password", "groups"]
            # test_private_page_options_only_password_login
            extra[:private_page_options] = ["password", "login"]
            r = get(c, pv_aurl("set_privacy"; page_id = s.public_page.id))
            @test pv_choice_values(r.context["form"], :restriction_type) == ["none", "password", "login"]
            # test_private_page_no_options
            extra[:private_page_options] = String[]
            r = get(c, pv_aurl("set_privacy"; page_id = s.public_page.id))
            @test r.status == 200
            @test assert_template_used(r, "cms/admin/page_privacy/no_privacy.html")
        finally
            delete!(extra, :private_page_options)
        end
    end
end

# --- admin/tests/pages/test_create_page.py: the default privacy of a new page --------------------------------------

@testset "wagtail admin test_create_page: TestPageCreation (default privacy)" begin
    post_data = Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world", "action-publish" => "Publish")
    cms_block() do
        c = Client(); cms_login(c)
        root_page = page_at("/home/")
        # test_create_default_privacy_page_public
        post(c, pv_aurl("add"; app = "cmstests", model = "simplepage", parent_page_id = root_page.id), post_data)
        page = first(filter(get_children(root_page); slug = "hello-world"))
        @test page !== nothing && count(filter(objects(PageViewRestriction); page_id = page.id)) == 0
        add(slug) = post(c, pv_aurl("add"; app = "cmstests", model = "pvdefaultprivacypage", parent_page_id = root_page.id),
                         merge(post_data, Dict("slug" => slug)))
        created(slug) = get(objects(Page); path__startswith = root_page.path, slug = slug)
        # test_create_default_privacy_page_logged_in (Wagtail mocks SimplePage.get_default_privacy_setting; here a page type's method)
        PvTests.PV_DEFAULT_PRIVACY[] = Dict{String,Any}("type" => "login")
        add("hello-world-2")
        @test count(filter(objects(PageViewRestriction); page_id = created("hello-world-2").id, restriction_type = "login")) == 1
        # test_create_default_privacy_page_shared_password
        PvTests.PV_DEFAULT_PRIVACY[] = Dict{String,Any}("type" => "password", "password" => "password")
        add("hello-world-3")
        @test count(filter(objects(PageViewRestriction); page_id = created("hello-world-3").id, restriction_type = "password")) == 1
        # test_create_default_privacy_page_user_groups
        PvTests.PV_DEFAULT_PRIVACY[] = Dict{String,Any}("type" => "groups", "groups" => [])
        add("hello-world-4")
        @test count(filter(objects(PageViewRestriction); page_id = created("hello-world-4").id, restriction_type = "groups")) == 1
        PvTests.PV_DEFAULT_PRIVACY[] = Dict{String,Any}("type" => "none")
    end
end

# --- wagtail/documents/tests/test_collection_privacy.py --------------------------------------------------------------

pv_doc_url(d) = reverse_url("wagtaildocs_serve"; document_id = string(d.id), document_filename = d.filename)
"Wagtail's get_document: a document in the collection, and a client's response to its URL."
function pv_get_document(c, collection; headers = Dict{String,String}())
    secret_document = create(Document; title = "Test document", file = UploadedFile("test.txt", Vector{UInt8}("A boring example document")),
                             collection = collection, file_hash = "123456")
    url = pv_doc_url(secret_document)
    get(c, url; headers = headers), replace(Juango.urlquote(url), "%2F" => "/")
end

@testset "wagtail documents test_collection_privacy: TestCollectionPrivacyDocument" begin
    cms_block() do
        password_collection = get(objects(Collection); name = "Password protected")
        login_collection = get(objects(Collection); name = "Login protected")
        group_collection = get(objects(Collection); name = "Group protected")
        view_restriction = get(objects(CollectionViewRestriction); collection_id = password_collection.id)
        # test_anonymous_user_must_authenticate
        secret_document = create(Document; title = "Test document", file = UploadedFile("test.txt", Vector{UInt8}("A boring example document")),
                                 collection = password_collection)
        doc_url = pv_doc_url(secret_document)
        c = Client()
        r = get(c, doc_url)
        @test r.templates[1] == "cms/documents/password_required.html"
        submit_url = reverse_url("wagtaildocs_authenticate_with_password"; restriction_id = view_restriction.id)
        @test r.status == 200
        @test assert_contains(r, "<form action=\"$submit_url\"")
        @test assert_contains(r, "<input id=\"id_return_url\" name=\"return_url\" type=\"hidden\" value=\"$doc_url\" />"; html = true)
        r = post(c, submit_url, Dict("password" => "wrongpassword", "return_url" => doc_url))
        @test r.status == 200
        @test r.templates[1] == "cms/documents/password_required.html"
        @test assert_contains(r, "<form action=\"$submit_url\"")
        r = post(c, submit_url, Dict("password" => "swordfish", "return_url" => doc_url))
        @test assert_redirects(r, doc_url)
        # (now requests to the documents url should pass authentication)
        @test get(c, doc_url).status == 200
        logout!(c)
        override_settings(; LOGIN_REDIRECT_URL = "/") do
            r = post(c, submit_url, Dict("password" => "swordfish", "return_url" => "https://invaliddomain.com"))
            @test assert_redirects(r, "/")
        end
        # test_group_restriction_with_anonymous_user
        r, url = pv_get_document(Client(), group_collection)
        @test assert_redirects(r, "/_util/login/?next=$url")
        @test Juango.getheader(r, "ETag") === nothing
        # test_unauthenticated_response_ignores_if_match_header
        r, url = pv_get_document(Client(), group_collection; headers = Dict("If-Match" => "\"123456\""))
        @test assert_redirects(r, "/_util/login/?next=$url")
        r, url = pv_get_document(Client(), group_collection; headers = Dict("If-Match" => "\"654321\""))
        @test assert_redirects(r, "/_util/login/?next=$url")
        # test_unauthenticated_response_ignores_if_none_match_header
        r, url = pv_get_document(Client(), group_collection; headers = Dict("If-None-Match" => "\"123456\""))
        @test assert_redirects(r, "/_util/login/?next=$url")
        r, url = pv_get_document(Client(), group_collection; headers = Dict("If-None-Match" => "\"654321\""))
        @test assert_redirects(r, "/_util/login/?next=$url")
        # test_group_restriction_with_unpermitted_user
        c = Client(); cms_login(c; username = "eventmoderator")
        r, url = pv_get_document(c, group_collection)
        @test assert_redirects(r, "/_util/login/?next=$url")
        # test_group_restriction_with_permitted_user
        c = Client(); cms_login(c; username = "eventeditor")
        r, url = pv_get_document(c, group_collection)
        @test r.status == 200
        @test Juango.getheader(r, "ETag") == "\"123456\""
        # test_authenticated_response_respects_if_match_header
        @test pv_get_document(c, group_collection; headers = Dict("If-Match" => "\"123456\""))[1].status == 200
        @test pv_get_document(c, group_collection; headers = Dict("If-Match" => "\"654321\""))[1].status == 412
        # test_authenticated_response_respects_if_none_match_header
        @test pv_get_document(c, group_collection; headers = Dict("If-None-Match" => "\"123456\""))[1].status == 304
        @test pv_get_document(c, group_collection; headers = Dict("If-None-Match" => "\"654321\""))[1].status == 200
        # test_group_restriction_with_superuser
        c = Client(); cms_login(c; username = "superuser")
        @test pv_get_document(c, group_collection)[1].status == 200
        # test_login_restriction_with_anonymous_user
        r, url = pv_get_document(Client(), login_collection)
        @test assert_redirects(r, "/_util/login/?next=$url")
        # test_login_restriction_with_logged_in_user
        c = Client(); cms_login(c; username = "eventmoderator")
        @test pv_get_document(c, login_collection)[1].status == 200
        # test_set_shared_password_with_logged_in_user (the fixture's collection 2)
        collection = get(objects(Collection); id = 2)
        c = Client(); cms_login(c)
        url = reverse_url("cmsadmin:collections_set_privacy"; pk = collection.id)
        r = get(c, url)
        @test r.status == 200
        @test pv_has_field(r.context["form"], :password)
        @test occursin("data-field-input", pv_json(r)["html"])
        @test assert_template_used(r, "cms/admin/shared/set_privacy.html")
        @test r.context["object"] == collection && r.context["action_url"] == url
        # (JuangoCMS: a restriction on a collection holds for the collections below it, as Wagtail's get_view_restrictions)
        sub = Juango.add_child!(login_collection, Collection(; name = "Below login"))
        @test collect(values_list(get_view_restrictions(sub), :id; flat = true)) ==
              collect(values_list(filter(objects(CollectionViewRestriction); collection_id = login_collection.id), :id; flat = true))
    end
    cms_block(; WAGTAILDOCS_PRIVATE_COLLECTION_OPTIONS = Dict("SHARED_PASSWORD" => false)) do
        # test_unset_shared_password_with_logged_in_user
        collection = get(objects(Collection); id = 2)
        c = Client(); cms_login(c)
        url = reverse_url("cmsadmin:collections_set_privacy"; pk = collection.id)
        r = get(c, url)
        @test r.status == 200
        @test !pv_has_field(r.context["form"], :password)
        @test !("password" in pv_choice_values(r.context["form"], :restriction_type))
        @test assert_template_used(r, "cms/admin/shared/set_privacy.html")
        @test r.context["object"] == collection && r.context["action_url"] == url
    end
    cms_block(; WAGTAILDOCS_PASSWORD_REQUIRED_TEMPLATE = "tests/custom_docs_password_required.html") do
        # test_anonymous_user_must_authenticate_with_custom_password_required_template
        secret_document = create(Document; title = "Test document", file = UploadedFile("test.txt", Vector{UInt8}("A boring example document")),
                                 collection = get(objects(Collection); name = "Password protected"))
        r = get(Client(), pv_doc_url(secret_document))
        @test r.templates[1] != "cms/documents/password_required.html"
        @test r.templates[1] == "tests/custom_docs_password_required.html"
    end
end
