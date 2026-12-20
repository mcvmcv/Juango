# The sidebar's menus (src/admin/menu.jl), with Wagtail's own tests ported: wagtail/admin/tests/test_menu.py,
# test_dismissibles.py (#429), and the menu items' permissions (Wagtail's ExplorerMenuItem, ImagesMenuItem and
# DocumentsMenuItem `is_shown`, #419). Wagtail's test classes are the testsets, their test methods comments. Left out,
# each noted where it would be: the Help menu's "What's new" and "Shortcuts" items (JuangoCMS has no release notes nor
# keyboard shortcuts dialog), and the submenu items Wagtail's test app adds (sites, the styleguide, search promotions,
# aging pages, locked pages: JuangoCMS has none of them yet).
# julia --project=test lib/JuangoCMS/test/cms_menu.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))      # (the snippets and settings menus' models)
@isdefined(ST_SETUP_DONE) || include(joinpath(@__DIR__, "cms_settings_setup.jl"))

"Wagtail's menu_item_hook: a hook function giving a new menu item."
mn_hook(args...; cls = MenuItem, kw...) = () -> cls(args...; kw...)
"Wagtail's sidebar.LinkMenuItem(name, label, url), as a menu's rendered item gives them."
mn_link(d) = (d["name"], d["label"], d["url"])
"A fake request for `user` (Wagtail's RequestFactory().get(\"/admin\"))."
mn_request(user) = (r = get(RequestFactory(), "/admin"); r.user = user; r)
"The sidebar's links in a response: (data-menu or label, href) of the nav's items."
mn_sidebar(r) = (h = String(copy(r.body)); m = match(r"<nav>(.*?)</nav>"s, h); m === nothing ? "" : m.captures[1])

@testset "test_menu: TestMenuRendering" begin
    cms_block() do
        c = Client(); admin = cms_login(c)
        req = mn_request(admin)
        # test_remember_collapsed
        c.cookies["wagtail_sidebar_collapsed"] = "0"
        @test !occursin("sidebar-collapsed", String(copy(get(c, reverse_url("cmsadmin:home")).body)))
        c.cookies["wagtail_sidebar_collapsed"] = "1"
        @test occursin("sidebar-collapsed", String(copy(get(c, reverse_url("cmsadmin:home")).body)))
        # test_simple_menu
        menu = Menu("register_menu_item")
        rendered = with_hook("register_menu_item", mn_hook("Pages", "/pages/")) do
            with_hook("register_menu_item", mn_hook("Images", "/images/")) do
                menu_items_for_request(menu, req)
            end
        end
        @test rendered isa Vector
        @test map(mn_link, rendered) == [("pages", "Pages", "/pages/"), ("images", "Images", "/images/")]
        # test_menu_with_construct_hook
        menu = Menu("register_menu_item"; construct_hook_name = "construct_menu")
        remove_images = (request, items) -> filter!(item -> item["name"] != "images", items)
        rendered = with_hook("register_menu_item", mn_hook("Pages", "/pages/")) do
            with_hook("register_menu_item", mn_hook("Images", "/images/")) do
                with_hook(() -> menu_items_for_request(menu, req), "construct_menu", remove_images)
            end
        end
        @test map(mn_link, rendered) == [("pages", "Pages", "/pages/")]
        # test_submenu
        menu = Menu("register_menu_item")
        submenu = Menu("register_submenu_item")
        rendered = with_hook("register_menu_item", mn_hook("My lovely submenu", submenu; cls = SubmenuMenuItem)) do
            with_hook(() -> menu_items_for_request(menu, req), "register_submenu_item", mn_hook("Pages", "/pages/"))
        end
        @test rendered isa Vector && length(rendered) == 1
        @test haskey(rendered[1], "children")
        @test rendered[1]["name"] == "my-lovely-submenu" && rendered[1]["label"] == "My lovely submenu"
        @test map(mn_link, rendered[1]["children"]) == [("pages", "Pages", "/pages/")]
        # test_dismissible_initial
        al_dismissible_menu() = with_hook("register_menu_item", mn_hook("My dismissible submenu", submenu; cls = DismissibleSubmenuMenuItem,
                                                                         name = "dismissible-submenu-menu-item")) do
            with_hook(() -> menu_items_for_request(menu, req), "register_submenu_item",
                      mn_hook("Pages", "/pages/"; cls = DismissibleMenuItem, name = "dismissible-menu-item"))
        end
        al_attrs(name) = Dict{String,Any}("data-controller" => "w-dismissible", "data-w-dismissible-dismissed-class" => "w-dismissible--dismissed",
                                          "data-w-dismissible-id-value" => name)
        profile = get_user_profile(admin)
        rendered = al_dismissible_menu()
        @test length(rendered) == 1 && haskey(rendered[1], "children")
        @test rendered[1]["name"] == "dismissible-submenu-menu-item" && rendered[1]["label"] == "My dismissible submenu"
        @test rendered[1]["attrs"] == al_attrs("dismissible-submenu-menu-item")            # (not dismissed)
        @test map(mn_link, rendered[1]["children"]) == [("dismissible-menu-item", "Pages", "/pages/")]
        @test rendered[1]["children"][1]["attrs"] == al_attrs("dismissible-menu-item")
        # test_dismissible_dismissed
        profile.dismissibles = Dict{String,Any}("dismissible-submenu-menu-item" => true, "dismissible-menu-item" => true)
        save!(profile)
        rendered = al_dismissible_menu()
        @test rendered[1]["attrs"] == merge(al_attrs("dismissible-submenu-menu-item"), Dict{String,Any}("data-w-dismissible-dismissed-value" => "true"))
        @test rendered[1]["children"][1]["attrs"] == merge(al_attrs("dismissible-menu-item"), Dict{String,Any}("data-w-dismissible-dismissed-value" => "true"))
        # (the sidebar's markup: the dismissed submenu)
        @test occursin("data-w-dismissible-dismissed-value=\"true\"", with_hook("register_admin_menu_item", mn_hook("My dismissible submenu", submenu; cls = DismissibleSubmenuMenuItem,
                                                                                    name = "dismissible-submenu-menu-item")) do
            with_hook(() -> mn_sidebar(get(c, reverse_url("cmsadmin:home"))), "register_submenu_item", mn_hook("Pages", "/pages/"))
        end)
        # test_dismissible_no_userprofile
        delete!(profile)
        rendered = al_dismissible_menu()
        @test rendered[1]["attrs"] == al_attrs("dismissible-submenu-menu-item")
        @test rendered[1]["children"][1]["attrs"] == al_attrs("dismissible-menu-item")
        # test_admin_only_menuitem
        menu = Menu("register_menu_item")
        non_admin = cms_user("cmstest-other")
        rendered, rendered_non_admin = with_hook("register_menu_item", mn_hook("Pages", "/pages/")) do
            with_hook("register_menu_item", mn_hook("Secret pages", "/pages/secret/"; cls = AdminOnlyMenuItem)) do
                menu_items_for_request(menu, req), menu_items_for_request(menu, mn_request(non_admin))
            end
        end
        @test map(mn_link, rendered) == [("pages", "Pages", "/pages/"), ("secret-pages", "Secret pages", "/pages/secret/")]
        @test map(mn_link, rendered_non_admin) == [("pages", "Pages", "/pages/")]
        # test_menu_items_have_names (the names don't follow the labels' language)
        names = override_settings(; LANGUAGE_CODE = "fr", INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssettings"])) do
            Set(d["name"] for d in menu_items_for_request(JuangoCMS.ADMIN_MENU, req))
        end
        @test isempty(setdiff(Set(["explorer", "images", "documents", "snippets", "reports", "settings", "help"]), names))
        # test_submenu_items_have_names (those of JuangoCMS's submenus)
        subnames = Set(c["name"] for d in menu_items_for_request(JuangoCMS.ADMIN_MENU, req) if haskey(d, "children") for c in d["children"])
        @test isempty(setdiff(Set(["site-history", "workflows", "workflow-tasks", "users", "groups", "collections", "editor-guide"]), subnames))
    end
end

# --- the menu items' permissions (#419) ------------------------------------------------------------------------------------

@testset "menu items' permissions (Wagtail's MenuItem.is_shown)" begin
    cms_block() do
        # a superuser sees them all
        c = Client(); cms_login(c)
        nav = mn_sidebar(get(c, reverse_url("cmsadmin:home")))
        for label in ("Pages", "Images", "Documents", "Snippets", "Reports")
            @test (label, occursin(">$label<", nav)) == (label, true)
        end
        # an editor with only access to the admin sees none of Images, Documents, Snippets, Workflows or Settings
        u = cms_user("cmstest-other"; access_admin = true)
        c2 = Client(); force_login!(c2, u)
        nav = mn_sidebar(get(c2, reverse_url("cmsadmin:home")))
        for label in ("Pages", "Images", "Documents", "Snippets", "Workflows", "Settings", "Redirects", "Locales")
            @test (label, occursin(">$label<", nav)) == (label, false)
        end
        @test !occursin(">Reports<", nav)            # (no site history without pages to explore, nor workflow reports)
        # an image adder sees Images; a page editor (the fixture's Event editors group) sees Pages and Reports
        g = create(Juango.Group; name = "cmstest Image adders")
        grant_collection_permission!(g, get(objects(Collection); depth = 1), "add_image")
        Juango.add!(u.groups, g)
        nav = mn_sidebar(get(c2, reverse_url("cmsadmin:home")))
        @test occursin(">Images<", nav) && !occursin(">Documents<", nav) && !occursin(">Pages<", nav)
        Juango.add!(u.groups, get(objects(Juango.Group); name = "Event editors"))
        nav = mn_sidebar(get(c2, reverse_url("cmsadmin:home")))
        @test occursin(">Pages<", nav) && occursin(">Reports<", nav)
    end
end

# --- the submenus' construct hooks (Wagtail's construct_reports_menu, construct_help_menu; #429) ----------------------------

@testset "construct_*_menu hooks" begin
    cms_block() do
        c = Client(); admin = cms_login(c)
        req = mn_request(admin)
        sub(name) = (i = findfirst(d -> d["name"] == name, menu_items_for_request(JuangoCMS.ADMIN_MENU, req)); i === nothing ? nothing :
                     [x["name"] for x in menu_items_for_request(JuangoCMS.ADMIN_MENU, req)[i]["children"]])
        # (the Reports menu, in Wagtail's order: locked pages, the workflow reports, the site history, aging pages, page types usage)
        @test sub("reports") == ["locked-pages", "workflows", "workflow-tasks", "site-history", "aging-pages", "page-types-usage"]
        # construct_reports_menu removes or reorders the Reports menu's items
        no_history = (request, items) -> filter!(i -> i["name"] != "site-history", items)
        @test with_hook(() -> sub("reports"), "construct_reports_menu", no_history) == ["locked-pages", "workflows", "workflow-tasks", "aging-pages", "page-types-usage"]
        @test with_hook(() -> sub("reports"), "construct_reports_menu", (request, items) -> reverse!(items)) ==
              ["page-types-usage", "aging-pages", "site-history", "workflow-tasks", "workflows", "locked-pages"]
        # (a report of a project's own, from register_reports_menu_item)
        @test with_hook(() -> sub("reports"), "register_reports_menu_item", mn_hook("My report", "/my-report/"; order = 1)) ==
              ["my-report", "locked-pages", "workflows", "workflow-tasks", "site-history", "aging-pages", "page-types-usage"]
        # construct_help_menu changes the Help menu; without items it's gone
        @test sub("help") == ["editor-guide"]
        @test with_hook(() -> sub("help"), "register_help_menu_item", mn_hook("Our guide", "/our-guide/")) == ["our-guide", "editor-guide"]
        @test with_hook(() -> sub("help"), "construct_help_menu", (request, items) -> empty!(items)) === nothing
        # (the Editor Guide is dismissible and opens in a new tab)
        h = mn_sidebar(get(c, reverse_url("cmsadmin:home")))
        @test occursin(r"<details class=\"submenu\" data-menu=\"help\"[^>]*data-controller=\"w-dismissible\"", h)
        @test occursin(r"<a href=\"https://guide.wagtail.org/\"[^>]*data-w-dismissible-id-value=\"editor-guide\"[^>]*target=\"_blank\"", h)
    end
end

# --- test_dismissibles.py: TestDismissiblesView ------------------------------------------------------------------------------

@testset "test_dismissibles: TestDismissiblesView" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        url = reverse_url("cmsadmin:dismissibles")
        reload(p) = get(objects(UserProfile); id = p.id)
        rjson(r) = Juango.JSON.parse(text(r))
        # test_get_initial
        profile = get_user_profile(user)
        r = get(c, url)
        @test r.status == 200 && rjson(r) == Dict()
        @test reload(profile).dismissibles == Dict()
        # test_patch_valid
        r = patch(c, url, "{\"foo\": \"bar\"}"; content_type = "application/json")
        @test r.status == 200 && rjson(r) == Dict("foo" => "bar")
        @test reload(profile).dismissibles == Dict("foo" => "bar")
        # test_patch_invalid
        profile.dismissibles = Dict{String,Any}(); save!(profile)
        r = patch(c, url, "invalid"; content_type = "application/json")
        @test r.status == 400
        @test reload(profile).dismissibles == Dict()
        # test_post (only GET and PATCH)
        r = post(c, url, Dict("foo" => "bar"))
        @test r.status == 405
        @test reload(profile).dismissibles == Dict()
        # test_get_without_userprofile (no profile made)
        delete!(profile)
        r = get(c, url)
        @test r.status == 200 && rjson(r) == Dict()
        @test !exists(filter(objects(UserProfile); user_id = user.id))
        # test_patch_without_userprofile (one is made)
        r = patch(c, url, "{\"foo\": \"bar\"}"; content_type = "application/json")
        @test r.status == 200 && rjson(r) == Dict("foo" => "bar")
        @test get(objects(UserProfile); user_id = user.id).dismissibles == Dict("foo" => "bar")
    end
end
