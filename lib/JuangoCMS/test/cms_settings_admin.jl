# The settings' admin (src/settings/admin.jl), with Wagtail's own tests ported: wagtail/contrib/settings/tests/
# site_specific/test_admin.py and generic/test_admin.py. Wagtail's test classes are the testsets, their test methods
# comments. Left out, each noted where it would be: Wagtail's markup for
# errors (the "Go to the first error" button, `panel-child-*-errors` ids: the messages and errors are checked).
# shared/test_preview.py is left out too: JuangoCMS previews pages only (no
# PreviewableMixin for other models).
# julia --project=test lib/JuangoCMS/test/cms_settings_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(ST_SETUP_DONE) || include(joinpath(@__DIR__, "cms_settings_setup.jl"))

const ST_HOME = "/admin/"
st_html(r) = text(r)
"The number of times `needle` occurs in `s` (Django's assertContains(..., count=n))."
st_count(s, needle) = count(needle, s)
"The texts of the site switcher's options."
function st_switcher_options(html)
    m = match(r"<form[^>]*id=\"settings-site-switch\".*?</form>"s, html)
    m === nothing ? String[] : String[strip(x[1]) for x in eachmatch(r"<option[^>]*>(.*?)</option>"s, m.match)]
end
"Wagtail's hook: checks the instance, answers \"Overridden!\"."
struct StHook
    check::Any
end
(h::StHook)(req, instance) = (h.check(req, instance); HttpResponse("Overridden!"))

# --- site_specific/test_admin.py: TestSiteSettingMenu ------------------------------------------------------------------

@testset "TestSiteSettingMenu" begin
    st_block() do
        edit = st_start_url(STG.TestSiteSetting)
        # test_menu_item_in_admin
        c = Client(); cms_login(c)
        r = get(c, ST_HOME)
        @test occursin("Test site setting", st_html(r))
        @test occursin(edit, st_html(r))
        @test occursin("\"tag\"", st_html(r))                 # (the custom icon is used)
        # test_menu_item_no_permissions
        c = Client(); st_login_only_admin(c)
        r = get(c, ST_HOME)
        @test !occursin("Test site setting", st_html(r))
        @test !occursin(edit, st_html(r))
        # test_menu_item_with_site_specific_permission
        st_grant_default_site_permission(reload_user(cms_user("cmstest-admin")))
        r = get(c, ST_HOME)
        @test occursin("Test site setting", st_html(r))
        @test occursin(edit, st_html(r))
        # test_menu_item_icon
        item = SettingMenuItem(STG.IconSiteSetting; icon = "tag", classname = "test-class")
        @test item.icon_name == "tag"
        @test item.classname == "test-class"
    end
end

# --- TestSiteSettingCreateView ------------------------------------------------------------------------------------------

@testset "TestSiteSettingCreateView" begin
    st_block() do
        site = st_default_site()
        url = st_edit_url(STG.TestSiteSetting, site.id)
        c = Client(); user = cms_login(c)
        # test_get_edit
        @test get(c, url).status == 200
        # test_edit_invalid
        r = post(c, url, Dict("foo" => "bar"))
        @test "The setting could not be saved due to errors." in cms_messages(c, r)
        @test st_count(st_html(r), "class=\"error-message\"") == 2
        @test st_count(st_html(r), "This field is required.") == 2
        # test_edit
        r = post(c, url, Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test r.status == 302
        setting = get(objects(STG.TestSiteSetting); site = site)
        @test setting.title == "Edited site title"
        @test setting.email == "test@example.com"
        @test get_edit_url(AdminURLFinder(user), setting) == "/admin/settings/cmstests/testsitesetting/$(site.id)/"
        @test st_redirects(r, "/admin/settings/cmstests/testsitesetting/$(site.id)/")     # (the edit URL, as Wagtail's success URL)
        # test_file_upload_multipart
        @test occursin("enctype=\"multipart/form-data\"", st_html(get(c, st_edit_url(STG.FileSiteSetting, site.id))))
        # test_before_edit_setting_hook_get
        delete!(objects(STG.TestSiteSetting))
        h = StHook((req, inst) -> (@test req isa Juango.Request; @test inst.title == ""; @test inst.email == ""))
        r = with_hook("before_edit_setting", h) do
            get(c, url)
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        # test_before_edit_setting_hook_post
        delete!(objects(STG.TestSiteSetting))
        r = with_hook("before_edit_setting", h) do
            post(c, url, Dict("title" => "Setting title", "email" => "email@example.com"))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        @test for_site(STG.TestSiteSetting, site).title == ""
        @test for_site(STG.TestSiteSetting, site).email == ""
        # test_after_edit_setting_hook
        delete!(objects(STG.TestSiteSetting))
        h = StHook((req, inst) -> (@test req isa Juango.Request; @test inst.id !== nothing; @test inst.title == "Setting title";
                                   @test inst.email == "email@example.com"))
        r = with_hook("after_edit_setting", h) do
            post(c, url, Dict("title" => "Setting title", "email" => "email@example.com"))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        @test for_site(STG.TestSiteSetting, site).title == "Setting title"
        @test for_site(STG.TestSiteSetting, site).email == "email@example.com"
    end
    st_block() do
        site = st_default_site()
        url = st_edit_url(STG.TestSiteSetting, site.id)
        c = Client(); cms_login(c)
        # test_get_edit_without_permission
        c2 = Client(); st_login_only_admin(c2)
        @test st_redirects(get(c2, url), ST_HOME)
        # test_edit_without_permission
        r = post(c2, url, Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test st_redirects(r, ST_HOME)
        @test !exists(objects(STG.TestSiteSetting))
        # test_get_edit_with_site_specific_permission
        st_grant_default_site_permission(reload_user(cms_user("cmstest-admin")))
        @test get(c2, url).status == 200
        # test_get_edit_without_site_specific_permission
        other_site = create(StSite; hostname = "example.com", root_page = st_home())
        delete!(objects(STG.TestSiteSetting))
        @test st_redirects(get(c2, st_edit_url(STG.TestSiteSetting, other_site.id)), ST_HOME)
        # test_edit_without_site_specific_permission
        r = post(c2, st_edit_url(STG.TestSiteSetting, other_site.id), Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test st_redirects(r, ST_HOME)
        @test !exists(objects(STG.TestSiteSetting))
        # test_edit_with_site_specific_permission
        r = post(c2, url, Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test r.status == 302
        setting = get(objects(STG.TestSiteSetting); site = site)
        @test setting.title == "Edited site title"
        @test setting.email == "test@example.com"
    end
    # test_create_restricted_field_without_any_permission
    st_block() do
        site = st_default_site()
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin")])
        url = st_edit_url(STG.TestPermissionedSiteSetting, site.id)
        @test !exists(objects(STG.TestPermissionedSiteSetting))
        @test st_redirects(get(c, url), ST_HOME)
        @test st_redirects(post(c, url, Dict("sensitive_email" => "test@example.com", "title" => "test")), ST_HOME)
        s = for_site(STG.TestPermissionedSiteSetting, site)
        @test s.title == ""
        @test s.sensitive_email == ""
    end
    # test_create_restricted_field_without_field_permission
    st_block() do
        site = st_default_site()
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedsitesetting", STG.TestPermissionedSiteSetting)])
        url = st_edit_url(STG.TestPermissionedSiteSetting, site.id)
        @test !exists(objects(STG.TestPermissionedSiteSetting))
        r = get(c, url)
        @test r.status == 200
        @test :title in st_field_names(r)
        @test !(:sensitive_email in st_field_names(r))
        delete!(objects(STG.TestPermissionedSiteSetting))
        r = post(c, url, Dict("sensitive_email" => "test@example.com", "title" => "test"))
        @test r.status == 302
        s = get(objects(STG.TestPermissionedSiteSetting))
        @test s.title == "test"
        @test s.sensitive_email == ""
    end
    # test_create_restricted_field
    st_block() do
        site = st_default_site()
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedsitesetting", STG.TestPermissionedSiteSetting),
                          st_perm("can_edit_sensitive_email_site_setting", STG.TestPermissionedSiteSetting)])
        url = st_edit_url(STG.TestPermissionedSiteSetting, site.id)
        @test !exists(objects(STG.TestPermissionedSiteSetting))
        r = get(c, url)
        @test r.status == 200
        @test :title in st_field_names(r)
        @test :sensitive_email in st_field_names(r)
        delete!(objects(STG.TestPermissionedSiteSetting))
        r = post(c, url, Dict("sensitive_email" => "test@example.com", "title" => "test"))
        @test r.status == 302
        s = get(objects(STG.TestPermissionedSiteSetting))
        @test s.title == "test"
        @test s.sensitive_email == "test@example.com"
    end
end

# --- TestSiteSettingEditView --------------------------------------------------------------------------------------------

"Wagtail's TestSiteSettingEditView.setUp: the default site's TestSiteSetting."
st_edit_setup() = create(STG.TestSiteSetting; title = "Site title", email = "initial@example.com", site = st_default_site())

@testset "TestSiteSettingEditView" begin
    st_block() do
        test_setting = st_edit_setup()
        site = st_default_site()
        url = st_edit_url(STG.TestSiteSetting, site.id)
        c = Client(); cms_login(c)
        # test_get_edit
        @test get(c, url).status == 200
        # test_non_existent_model
        @test get(c, reverse_url("cmsadmin:settings_edit"; app_name = "test", model_name = "foo", pk = 1)).status == 404
        # test_register_with_icon
        r = get(c, reverse_url("cmsadmin:settings_edit"; app_name = "cmstests", model_name = "IconGenericSetting"); follow = true)
        @test occursin("<use href=\"#icon-tag\">", st_html(r))
        # test_edit_invalid
        r = post(c, url, Dict("foo" => "bar"))
        @test "The setting could not be saved due to errors." in cms_messages(c, r)
        @test st_count(st_html(r), "class=\"error-message\"") == 2
        @test st_count(st_html(r), "This field is required.") == 2
        # test_edit
        r = post(c, url, Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test r.status == 302
        setting = get(objects(STG.TestSiteSetting); site = site)
        @test setting.title == "Edited site title"
        @test setting.email == "test@example.com"
        # test_get_redirect_to_relevant_instance
        start = st_start_url(STG.TestSiteSetting)
        @test st_redirects(get(c, start), "$(start)$(site.id)/")
    end
    st_block() do
        test_setting = st_edit_setup()
        site = st_default_site()
        url = st_edit_url(STG.TestSiteSetting, site.id)
        c = Client(); st_login_only_admin(c)
        # test_get_edit_without_permission
        @test st_redirects(get(c, url), ST_HOME)
        # test_edit_without_permission
        r = post(c, url, Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test st_redirects(r, ST_HOME)
        test_setting = st_reload(test_setting)
        @test test_setting.title == "Site title"
        @test test_setting.email == "initial@example.com"
        # test_get_edit_with_site_specific_permission
        st_grant_default_site_permission(reload_user(cms_user("cmstest-admin")))
        @test get(c, url).status == 200
        # test_get_edit_without_site_specific_permission
        other_site = create(StSite; hostname = "example.com", root_page = st_home())
        @test st_redirects(get(c, st_edit_url(STG.TestSiteSetting, other_site.id)), ST_HOME)
        # test_edit_without_site_specific_permission
        r = post(c, st_edit_url(STG.TestSiteSetting, other_site.id), Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test st_redirects(r, ST_HOME)
        test_setting = st_reload(test_setting)
        @test test_setting.title == "Site title"
        @test test_setting.email == "initial@example.com"
        # test_edit_with_site_specific_permission
        r = post(c, url, Dict("title" => "Edited site title", "email" => "test@example.com"))
        @test r.status == 302
        test_setting = st_reload(test_setting)
        @test test_setting.title == "Edited site title"
        @test test_setting.email == "test@example.com"
    end
    # test_get_redirect_to_relevant_instance_invalid
    st_block() do
        st_edit_setup()
        c = Client(); cms_login(c)
        delete!(objects(StSite))
        r = get(c, st_start_url(STG.TestSiteSetting))
        @test st_redirects(r, ST_HOME)
        @test "This setting could not be opened because there is no site defined." in cms_messages(c, r)
    end
    # test_get_redirect_to_relevant_instance_with_specific_site_permission
    st_block() do
        st_edit_setup()
        c = Client(); user = st_login_only_admin(c)
        other_site = create(StSite; hostname = "example.com", root_page = st_home())
        g = create(Juango.Group; name = "cmstest Site Owners")
        grant_site_permission!(g, other_site, "change_testsitesetting"; model = STG.TestSiteSetting)
        Juango.add!(user.groups, g)
        start = st_start_url(STG.TestSiteSetting)
        @test st_redirects(get(c, start), "$(start)$(other_site.id)/")
    end
    # test_edit_restricted_field
    st_block() do
        st_edit_setup()
        site = st_default_site()
        test_setting = create(STG.TestPermissionedSiteSetting; title = "Old title", sensitive_email = "test@example.com", site = site)
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedsitesetting", STG.TestPermissionedSiteSetting),
                          st_perm("can_edit_sensitive_email_site_setting", STG.TestPermissionedSiteSetting)])
        url = st_edit_url(STG.TestPermissionedSiteSetting, site.id)
        r = get(c, url)
        @test r.status == 200
        @test :title in st_field_names(r)
        @test :sensitive_email in st_field_names(r)
        r = post(c, url, Dict("sensitive_email" => "test-updated@example.com", "title" => "New title"))
        @test r.status == 302
        test_setting = st_reload(test_setting)
        @test test_setting.sensitive_email == "test-updated@example.com"
        @test test_setting.title == "New title"
    end
    # test_edit_restricted_field_without_field_permission
    st_block() do
        st_edit_setup()
        site = st_default_site()
        test_setting = create(STG.TestPermissionedSiteSetting; title = "Old title", sensitive_email = "test@example.com", site = site)
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedsitesetting", STG.TestPermissionedSiteSetting)])
        url = st_edit_url(STG.TestPermissionedSiteSetting, site.id)
        r = get(c, url)
        @test r.status == 200
        @test :title in st_field_names(r)
        @test !(:sensitive_email in st_field_names(r))
        r = post(c, url, Dict("sensitive_email" => "test-updated@example.com", "title" => "New title"))
        @test r.status == 302
        test_setting = st_reload(test_setting)
        @test test_setting.sensitive_email == "test@example.com"
        @test test_setting.title == "New title"
    end
    # test_edit_restricted_field_without_any_permission
    st_block() do
        st_edit_setup()
        site = st_default_site()
        test_setting = create(STG.TestPermissionedSiteSetting; title = "Old title", sensitive_email = "test@example.com", site = site)
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin")])
        url = st_edit_url(STG.TestPermissionedSiteSetting, site.id)
        @test st_redirects(get(c, url), ST_HOME)
        @test st_redirects(post(c, url, Dict("sensitive_email" => "test-updated@example.com", "title" => "New title")), ST_HOME)
        test_setting = st_reload(test_setting)
        @test test_setting.sensitive_email == "test@example.com"
        @test test_setting.title == "Old title"
    end
end

# --- TestMultiSite ------------------------------------------------------------------------------------------------------

@testset "TestMultiSite" begin
    st_block() do
        default_site = st_default_site()
        other_site = create(StSite; hostname = "example.com", root_page = st_home())
        c = Client(); cms_login(c)
        start = st_start_url(STG.TestSiteSetting)
        # test_redirect_to_default
        @test st_redirects(get(c, start), st_edit_url(STG.TestSiteSetting, default_site.id))
        # test_redirect_to_current: the site of the request's host
        @test st_redirects(get(c, start; host = other_site.hostname), st_edit_url(STG.TestSiteSetting, other_site.id))
        # test_switcher
        r = get(c, st_edit_url(STG.TestSiteSetting, default_site.id))
        @test r.status == 200
        @test st_switcher_options(st_html(r)) == ["example.com", "localhost [default]"]
        # test_unknown_site (Wagtail's pk 3: here an id no site has)
        @test get(c, st_edit_url(STG.TestSiteSetting, maximum(s.id for s in objects(StSite)) + 1000)).status == 404
        # test_edit: the setting of the site edited, the other left alone
        delete!(objects(STG.TestSiteSetting))                 # (the switcher's GET made one: a test of its own in Wagtail's)
        create(STG.TestSiteSetting; title = "default", email = "default@example.com", site = default_site)
        create(STG.TestSiteSetting; title = "other", email = "other@example.com", site = other_site)
        r = post(c, st_edit_url(STG.TestSiteSetting, other_site.id), Dict("title" => "other-new", "email" => "other-other@example.com"))
        @test r.status == 302
        other_setting = for_site(STG.TestSiteSetting, other_site)
        @test other_setting.title == "other-new"
        @test other_setting.email == "other-other@example.com"
        default_setting = for_site(STG.TestSiteSetting, default_site)
        @test default_setting.title == "default"
        @test default_setting.email == "default@example.com"
        # test_with_no_current_site: the redirect still works
        default_site.is_default_site = false
        save!(default_site)
        r = get(c, start; host = "noneoftheabove.example.com")
        @test r.status == 302
    end
    st_block() do
        default_site = st_default_site()
        other_site = create(StSite; hostname = "example.com", root_page = st_home())
        c = Client(); user = st_login_only_admin(c)
        g = st_grant_default_site_permission(user)
        url = st_edit_url(STG.TestSiteSetting, default_site.id)
        # test_no_switcher_when_only_permission_for_one_site: the site's name instead
        r = get(c, url)
        @test r.status == 200
        @test !occursin("id=\"settings-site-switch\"", st_html(r))
        @test occursin("Site: localhost [default]", st_html(r))
        # test_switcher_when_permission_for_individual_sites: only the sites the user may edit
        third_site = create(StSite; hostname = "third.example.com", root_page = st_home())
        grant_site_permission!(g, third_site, "change_testsitesetting"; model = STG.TestSiteSetting)
        r = get(c, url)
        @test r.status == 200
        @test st_switcher_options(st_html(r)) == ["localhost [default]", "third.example.com"]
        # test_no_switcher_when_only_one_site_exists: neither switcher nor name
        delete!(third_site)
        delete!(other_site)
        r = get(c, url)
        @test r.status == 200
        @test !occursin("id=\"settings-site-switch\"", st_html(r))
        @test !occursin("Site: localhost [default]", st_html(r))
    end
end

# --- TestAdminPermission, TestEditHandlers (site_specific and generic) --------------------------------------------------

@testset "TestAdminPermission" begin
    st_block() do
        # test_registered_permission (site_specific, then generic)
        for (T, code) in ((STG.TestSiteSetting, "change_testsitesetting"), (STG.TestGenericSetting, "change_testgenericsetting"))
            permission = st_perm(code, T)
            @test any(f -> permission in collect(f()), JuangoCMS.get_hooks("register_permissions"))
        end
    end
end

@testset "TestEditHandlers" begin
    for (T, P, Tb) in ((STG.TestSiteSetting, STG.PanelSiteSettings, STG.TabbedSiteSettings),
                       (STG.TestGenericSetting, STG.PanelGenericSettings, STG.TabbedGenericSettings))
        # test_default_model_introspection
        handler = setting_edit_handler(T)
        @test handler.kind === :objectlist                  # (an ObjectList)
        @test length(handler.children) == 2
        @test handler.children[1] isa FieldPanel && handler.children[1].field_name === :title
        @test handler.children[2] isa FieldPanel && handler.children[2].field_name === :email
        # test_with_custom_panels
        handler = setting_edit_handler(P)
        @test handler.kind === :objectlist
        @test length(handler.children) == 1
        @test handler.children[1] isa FieldPanel && handler.children[1].field_name === :title
        # test_with_custom_edit_handler
        handler = setting_edit_handler(Tb)
        @test handler.kind === :tabbed                      # (a TabbedInterface)
        @test length(handler.children) == 2
    end
end
# --- site_specific/test_admin.py and generic/test_admin.py: TestPermissionConfiguration (the group editor's panels) -----

@testset "TestPermissionConfiguration" begin
    st_block() do
        c = Client(); cms_login(c)
        group = create(Juango.Group; name = "cmstest Editors")
        default_site = st_default_site()
        other_site = create(StSite; hostname = "example.com", root_page = st_home())
        perm = get(objects(Juango.Permission); content_type = get_for_model(STG.TestSiteSetting), codename = "change_testsitesetting")
        create(GroupSitePermission; group = group, site = default_site, permission = perm)
        edit = reverse_url("cmsadmin:wagtailusers_groups:edit"; pk = group.id)
        checkbox(html, site) = match(Regex("<input[^>]*name=\"cmstests_testsitesetting_site_permissions-sites\"[^>]*value=\"$(site.id)\"[^>]*>"), html)
        # site_specific: test_get_permissions
        r = get(c, edit)
        @test r.status == 200
        @test occursin("Test site setting permissions", st_html(r))
        @test occursin(" checked", checkbox(st_html(r), default_site).match)
        @test !occursin(" checked", checkbox(st_html(r), other_site).match)
        # generic: test_get_permissions (generic settings get no section of their own)
        @test !occursin("Test generic setting permissions", st_html(r))
        # site_specific: test_set_permissions
        data = Dict{String,Any}("name" => "cmstest test group", "permissions" => String[],
                                "cmstests_testsitesetting_site_permissions-sites" => [string(other_site.id)])
        for p in ("page", "document", "image", "collection")
            data["$(p)_permissions-TOTAL_FORMS"] = "0"; data["$(p)_permissions-MAX_NUM_FORMS"] = "1000"; data["$(p)_permissions-INITIAL_FORMS"] = "0"
        end
        r = post(c, edit, data)
        @test r.status == 302 && Juango.getheader(r, "Location") == reverse_url("cmsadmin:wagtailusers_groups:index")
        @test exists(filter(objects(GroupSitePermission); group_id = group.id, site_id = other_site.id, permission_id = perm.id))
        @test !exists(filter(objects(GroupSitePermission); group_id = group.id, site_id = default_site.id, permission_id = perm.id))
    end
end

# --- generic/test_admin.py: TestGenericSettingMenu ---------------------------------------------------------------------

@testset "TestGenericSettingMenu" begin
    st_block() do
        edit = st_start_url(STG.TestGenericSetting)
        # test_menu_item_in_admin
        c = Client(); cms_login(c)
        r = get(c, ST_HOME)
        @test occursin("Test generic setting", st_html(r))
        @test occursin(edit, st_html(r))
        # test_menu_item_no_permissions
        c = Client(); st_login_only_admin(c)
        r = get(c, ST_HOME)
        @test !occursin("test generic setting", st_html(r))
        @test !occursin(edit, st_html(r))
        # test_menu_item_icon
        item = SettingMenuItem(STG.IconGenericSetting; icon = "tag", classname = "test-class")
        @test item.icon_name == "tag"
        @test item.classname == "test-class"
        # (JuangoCMS: no Settings menu at all for a user who may change none of them)
        @test !occursin("<summary>Settings</summary>", st_html(r))
    end
end

# --- TestGenericSettingCreateView -----------------------------------------------------------------------------------------

st_generic_url(T) = st_edit_url(T, JuangoCMS.first_or_create_setting(T).id)

@testset "TestGenericSettingCreateView" begin
    st_block() do
        c = Client(); user = cms_login(c)
        # test_get_edit
        @test get(c, st_generic_url(STG.TestGenericSetting)).status == 200
        # test_edit_invalid
        r = post(c, st_generic_url(STG.TestGenericSetting), Dict("foo" => "bar"))
        @test occursin("The setting could not be saved due to errors.", st_html(r))
        @test st_count(st_html(r), "This field is required") == 2
        # test_edit
        r = post(c, st_generic_url(STG.TestGenericSetting), Dict("title" => "Edited setting title", "email" => "edited.email@example.com"))
        @test r.status == 302
        setting = first(objects(STG.TestGenericSetting))
        @test setting.title == "Edited setting title"
        @test get_edit_url(AdminURLFinder(user), setting) == "/admin/settings/cmstests/testgenericsetting/$(setting.id)/"
        @test st_redirects(r, "/admin/settings/cmstests/testgenericsetting/$(setting.id)/")
        # test_file_upload_multipart
        @test occursin("enctype=\"multipart/form-data\"", st_html(get(c, st_generic_url(STG.FileGenericSetting))))
        # test_before_edit_setting_hook_get
        delete!(objects(STG.TestGenericSetting))
        h = StHook((req, inst) -> (@test req isa Juango.Request; @test inst.title == ""; @test inst.email == ""))
        r = with_hook("before_edit_setting", h) do
            get(c, st_generic_url(STG.TestGenericSetting))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        # test_before_edit_setting_hook_post
        r = with_hook("before_edit_setting", h) do
            post(c, st_generic_url(STG.TestGenericSetting), Dict("title" => "Setting title", "email" => "email@example.com"))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        @test load_setting(STG.TestGenericSetting).title == ""
        @test load_setting(STG.TestGenericSetting).email == ""
        # test_after_edit_setting_hook
        h = StHook((req, inst) -> (@test req isa Juango.Request; @test inst.id !== nothing; @test inst.title == "Setting title";
                                   @test inst.email == "email@example.com"))
        r = with_hook("after_edit_setting", h) do
            post(c, st_generic_url(STG.TestGenericSetting), Dict("title" => "Setting title", "email" => "email@example.com"))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        @test load_setting(STG.TestGenericSetting).title == "Setting title"
        @test load_setting(STG.TestGenericSetting).email == "email@example.com"
    end
    # test_create_restricted_field_without_any_permission
    st_block() do
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin")])
        @test !exists(objects(STG.TestPermissionedGenericSetting))
        @test st_redirects(get(c, st_generic_url(STG.TestPermissionedGenericSetting)), ST_HOME)
        delete!(objects(STG.TestPermissionedGenericSetting))
        r = post(c, st_generic_url(STG.TestPermissionedGenericSetting), Dict("sensitive_email" => "test@example.com", "title" => "test"))
        @test st_redirects(r, ST_HOME)
        s = load_setting(STG.TestPermissionedGenericSetting)
        @test s.title == ""
        @test s.sensitive_email == ""
    end
    # test_create_restricted_field_without_field_permission
    st_block() do
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedgenericsetting", STG.TestPermissionedGenericSetting)])
        @test !exists(objects(STG.TestPermissionedGenericSetting))
        r = get(c, st_generic_url(STG.TestPermissionedGenericSetting))
        @test r.status == 200
        @test :title in st_field_names(r)
        @test !(:sensitive_email in st_field_names(r))
        delete!(objects(STG.TestPermissionedGenericSetting))
        r = post(c, st_generic_url(STG.TestPermissionedGenericSetting), Dict("sensitive_email" => "test@example.com", "title" => "test"))
        @test r.status == 302
        s = get(objects(STG.TestPermissionedGenericSetting))
        @test s.title == "test"
        @test s.sensitive_email == ""
    end
    # test_create_restricted_field
    st_block() do
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedgenericsetting", STG.TestPermissionedGenericSetting),
                          st_perm("can_edit_sensitive_email_generic_setting", STG.TestPermissionedGenericSetting)])
        @test !exists(objects(STG.TestPermissionedGenericSetting))
        r = get(c, st_generic_url(STG.TestPermissionedGenericSetting))
        @test r.status == 200
        @test :title in st_field_names(r)
        @test :sensitive_email in st_field_names(r)
        delete!(objects(STG.TestPermissionedGenericSetting))
        @test !exists(objects(STG.TestPermissionedGenericSetting))
        r = post(c, st_generic_url(STG.TestPermissionedGenericSetting), Dict("sensitive_email" => "test@example.com", "title" => "test"))
        @test r.status == 302
        s = get(objects(STG.TestPermissionedGenericSetting))
        @test s.title == "test"
        @test s.sensitive_email == "test@example.com"
    end
end

# --- TestGenericSettingEditView -------------------------------------------------------------------------------------------

st_generic_edit_setup() = create(STG.TestGenericSetting; title = "Setting title")

@testset "TestGenericSettingEditView" begin
    st_block() do
        st_generic_edit_setup()
        c = Client(); cms_login(c)
        url = st_generic_url(STG.TestGenericSetting)
        # test_get_edit
        @test get(c, url).status == 200
        # test_non_existent_model
        @test get(c, reverse_url("cmsadmin:settings_edit"; app_name = "test", model_name = "foo", pk = 1)).status == 404
        # test_register_with_icon
        r = get(c, reverse_url("cmsadmin:settings_edit"; app_name = "cmstests", model_name = "IconGenericSetting"); follow = true)
        @test occursin("<use href=\"#icon-tag\">", st_html(r))
        # test_before_edit_setting_hook_get
        h = StHook((req, inst) -> (@test req isa Juango.Request; @test inst.title == "Setting title"; @test inst.email == ""))
        r = with_hook("before_edit_setting", h) do
            get(c, url)
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        # test_before_edit_setting_hook_post
        r = with_hook("before_edit_setting", h) do
            post(c, url, Dict("title" => "Edited setting title", "email" => "different.email@example.com"))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        @test load_setting(STG.TestGenericSetting).title == "Setting title"
        @test load_setting(STG.TestGenericSetting).email == ""
        # test_edit_invalid
        r = post(c, url, Dict("foo" => "bar"))
        @test occursin("The setting could not be saved due to errors.", st_html(r))
        @test st_count(st_html(r), "This field is required") == 2
        # test_for_request: the start URL redirects to the object's
        start = st_start_url(STG.TestGenericSetting)
        @test st_redirects(get(c, start), "$(start)$(first(objects(STG.TestGenericSetting)).id)/")
        # test_after_edit_setting_hook
        h = StHook((req, inst) -> (@test req isa Juango.Request; @test inst.title == "Edited setting title";
                                   @test inst.email == "different.email@example.com"))
        r = with_hook("after_edit_setting", h) do
            post(c, url, Dict("title" => "Edited setting title", "email" => "different.email@example.com"))
        end
        @test r.status == 200 && String(r.body) == "Overridden!"
        @test load_setting(STG.TestGenericSetting).title == "Edited setting title"
        @test load_setting(STG.TestGenericSetting).email == "different.email@example.com"
        # test_edit
        r = post(c, url, Dict("title" => "Edited setting title", "email" => "different.email@example.com"))
        @test r.status == 302
        @test first(objects(STG.TestGenericSetting)).title == "Edited setting title"
    end
    # test_edit_restricted_field
    st_block() do
        st_generic_edit_setup()
        test_setting = create(STG.TestPermissionedGenericSetting; sensitive_email = "test@example.com", title = "Old title")
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedgenericsetting", STG.TestPermissionedGenericSetting),
                          st_perm("can_edit_sensitive_email_generic_setting", STG.TestPermissionedGenericSetting)])
        url = st_generic_url(STG.TestPermissionedGenericSetting)
        r = get(c, url)
        @test r.status == 200
        @test :title in st_field_names(r)
        @test :sensitive_email in st_field_names(r)
        r = post(c, url, Dict("sensitive_email" => "test-updated@example.com", "title" => "New title"))
        @test r.status == 302
        test_setting = st_reload(test_setting)
        @test test_setting.sensitive_email == "test-updated@example.com"
        @test test_setting.title == "New title"
    end
    # test_edit_restricted_field_without_field_permission
    st_block() do
        st_generic_edit_setup()
        test_setting = create(STG.TestPermissionedGenericSetting; sensitive_email = "test@example.com", title = "Old title")
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin"), st_perm("change_testpermissionedgenericsetting", STG.TestPermissionedGenericSetting)])
        url = st_generic_url(STG.TestPermissionedGenericSetting)
        r = get(c, url)
        @test r.status == 200
        @test :title in st_field_names(r)
        @test !(:sensitive_email in st_field_names(r))
        r = post(c, url, Dict("sensitive_email" => "test-updated@example.com", "title" => "New title"))
        @test r.status == 302
        test_setting = st_reload(test_setting)
        @test test_setting.sensitive_email == "test@example.com"
        @test test_setting.title == "New title"
    end
    # test_edit_restricted_field_without_any_permission
    st_block() do
        st_generic_edit_setup()
        test_setting = create(STG.TestPermissionedGenericSetting; sensitive_email = "test@example.com", title = "Old title")
        c = Client(); user = cms_login(c)
        st_demote!(user, [st_perm("access_admin")])
        url = st_generic_url(STG.TestPermissionedGenericSetting)
        @test st_redirects(get(c, url), ST_HOME)
        @test st_redirects(post(c, url, Dict("sensitive_email" => "test-updated@example.com", "title" => "new title")), ST_HOME)
        test_setting = st_reload(test_setting)
        @test test_setting.sensitive_email == "test@example.com"
        @test test_setting.title == "Old title"
    end
end

# --- JuangoCMS: a setting with child objects (an InlinePanel) -------------------------------------------------------------

@testset "cluster setting (InlinePanel)" begin
    st_block() do
        site = st_default_site()
        c = Client(); cms_login(c)
        url = st_edit_url(STG.ClusterSiteSetting, site.id)
        r = get(c, url)
        @test r.status == 200
        @test occursin("Add link", st_html(r)) && occursin("name=\"links-TOTAL_FORMS\"", st_html(r))
        r = post(c, url, Dict("title" => "Links", "links-TOTAL_FORMS" => "2", "links-INITIAL_FORMS" => "0",
                              "links-MIN_NUM_FORMS" => "0", "links-MAX_NUM_FORMS" => "1000",
                              "links-0-id" => "", "links-0-url" => "https://a.example.com/", "links-0-ORDER" => "2", "links-0-DELETE" => "",
                              "links-1-id" => "", "links-1-url" => "https://b.example.com/", "links-1-ORDER" => "1", "links-1-DELETE" => ""))
        @test st_redirects(r, url)
        s = for_site(STG.ClusterSiteSetting, site)
        @test s.title == "Links"
        @test [l.url for l in s.links] == ["https://b.example.com/", "https://a.example.com/"]
        # (an invalid child: the form again, with its error)
        r = post(c, url, Dict("title" => "Links", "links-TOTAL_FORMS" => "1", "links-INITIAL_FORMS" => "0",
                              "links-MIN_NUM_FORMS" => "0", "links-MAX_NUM_FORMS" => "1000",
                              "links-0-id" => "", "links-0-url" => "", "links-0-ORDER" => "1", "links-0-DELETE" => ""))
        @test r.status == 200
        @test "The setting could not be saved due to errors." in cms_messages(c, r)
    end
end
