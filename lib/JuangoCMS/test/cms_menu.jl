# The sidebar's menus (src/admin/menu.jl), with Wagtail's own tests ported: wagtail/admin/tests/test_menu.py, and the
# menu items' permissions (Wagtail's ExplorerMenuItem, ImagesMenuItem and DocumentsMenuItem `is_shown`, #419). Wagtail's
# test classes are the testsets, their test methods comments. Left out, each noted where it would be: the dismissible
# menu items (they need UserProfile's dismissibles), the help menu (JuangoCMS has none), and the submenu items Wagtail's
# test app adds (users, groups, sites, the styleguide, search promotions: JuangoCMS has none of them yet).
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
        # test_dismissible_initial, test_dismissible_dismissed, test_dismissible_no_userprofile: no dismissible menu items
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
        # test_menu_items_have_names (the names don't follow the labels' language; without "help": JuangoCMS has no help menu)
        names = override_settings(; LANGUAGE_CODE = "fr", INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssettings"])) do
            Set(d["name"] for d in menu_items_for_request(JuangoCMS.ADMIN_MENU, req))
        end
        @test isempty(setdiff(Set(["explorer", "images", "documents", "snippets", "reports", "settings"]), names))
        # test_submenu_items_have_names (those of JuangoCMS's submenus)
        subnames = Set(c["name"] for d in menu_items_for_request(JuangoCMS.ADMIN_MENU, req) if haskey(d, "children") for c in d["children"])
        @test isempty(setdiff(Set(["site-history", "workflows", "workflow-tasks"]), subnames))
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
