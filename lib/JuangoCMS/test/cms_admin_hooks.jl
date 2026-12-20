# The admin's extension hooks (src/admin/admin_hooks.jl): the page editor's action menu, the dashboard's panels, the page
# chooser's queryset, the explorer's row buttons, the admin's search areas, the account page's "More actions", HTML put
# in admin pages and editors, the branding and sign-in template blocks and the custom sign-in and password reset forms,
# with Wagtail's tests ported: admin/tests/pages/test_edit_page.py and test_create_page.py (the action menu hooks, with
# testapp's PanicMenuItem and RelaxMenuItem registered for the test), admin/tests/tests.py (test_dashboard_panels with
# testapp's ClippyPanel, TestEditorHooks), admin/tests/test_page_chooser.py (the construct_page_chooser_queryset tests),
# admin/tests/test_buttons_hooks.py and pages/test_explorer_view.py (the listing button hooks), admin/tests/test_admin_search.py,
# admin/tests/test_views.py (the custom login and password reset forms). Wagtail registers testapp's hooks for every test;
# here each test registers its own (`with_hook`).
# julia --project=test lib/JuangoCMS/test/cms_admin_hooks.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

append!(CMS_TEST_USERNAMES, ["ah-test", "ah-noperms"])
ah_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"Run `body()` with each `name => f` hook registered."
function ah_with_hooks(body, hooks::Pair...)
    isempty(hooks) && return body()
    (name, f) = first(hooks)
    with_hook(() -> ah_with_hooks(body, Base.tail(hooks)...), name, f)
end
"The page editor's footer: what's in `<div class=\"footer-actions\">`."
function ah_footer(html)
    i = findfirst("<div class=\"footer-actions\">", html)
    i === nothing && return ""
    j = findnext("</form>", html, last(i))
    html[last(i)+1:first(j)-1]
end
ah_buttons(footer) = [m.match for m in eachmatch(r"<button[^>]*>.*?</button>"s, footer)]

# testapp's PanicMenuItem (with its media) and RelaxMenuItem, and the construct hook's check that every item has a name
ah_panic() = ActionMenuItem("Panic!", "action-panic"; js = ["testapp/js/siren.js"])
function ah_relax!(items, req, ctx)
    all(it -> length(it.name) > 1, items) || error("all core sub-classes of ActionMenuItems must have a name attribute")
    push!(items, ActionMenuItem("Relax.", "action-relax"))
end
const AH_PANIC_HTML = "<button type=\"submit\" name=\"action-panic\" value=\"Panic!\" class=\"button\">Panic!</button>"
const AH_RELAX_HTML = "<button type=\"submit\" name=\"action-relax\" value=\"Relax.\" class=\"button\">Relax.</button>"

@testset "wagtail test_edit_page / test_create_page: the page action menu hooks" begin
    cms_block() do
        c = Client(); cms_login(c)
        event_page = page_at("/home/events/christmas/")
        edit_url = ah_url("edit"; page_id = event_page.id)
        add_url = ah_url("add"; app = "cmstests", model = "eventpage", parent_page_id = page_at("/home/events/").id)
        # test_page_edit / test_create_simplepage: register_page_action_menu_item (and one that gives nothing) and
        # construct_page_action_menu
        for url in (edit_url, add_url)
            r = ah_with_hooks(() -> get(c, url), "register_page_action_menu_item" => ah_panic, "register_page_action_menu_item" => () -> nothing,
                              "construct_page_action_menu" => ah_relax!)
            html = text(r)
            @test r.status == 200
            @test occursin(AH_PANIC_HTML, html)
            @test occursin("testapp/js/siren.js", html)
            @test occursin(AH_RELAX_HTML, html)
            # (the built-in items stay, the default first)
            bs = ah_buttons(ah_footer(html))
            @test occursin("name=\"action-save\"", bs[1]) && occursin("Save draft", bs[1])
            @test any(b -> occursin("name=\"action-publish\"", b), bs)
        end
        # (without the hooks, the footer is the editor's own)
        @test !occursin("action-panic", text(get(c, edit_url)))
        # (the context: the view, the page or its parent, the request)
        seen = Any[]
        ah_with_hooks("construct_page_action_menu" => (items, req, ctx) -> push!(seen, (ctx["view"], get(ctx, "page", nothing) === nothing ? nothing : ctx["page"].id,
                                                                                      ctx["parent_page"].id, req isa Juango.Request, ctx["locked_for_user"]))) do
            get(c, edit_url); get(c, add_url)
        end
        @test seen == [("edit", event_page.id, page_at("/home/events/").id, true, false), ("create", nothing, page_at("/home/events/").id, true, false)]
        # test_construct_page_action_menu_hook_with_custom_default_button
        custom_default = ActionMenuItem("Custom button", "custom-default"; classname = "custom-class", icon_name = "check",
                                        js = ["js/custom-default.js"], css = ["css/custom-default.css"])
        r = with_hook(() -> get(c, edit_url), "construct_page_action_menu", (items, req, ctx) -> pushfirst!(items, custom_default))
        @test r.status == 200
        html = text(r)
        bs = ah_buttons(ah_footer(html))
        @test bs[1] == "<button type=\"submit\" name=\"custom-default\" value=\"Custom button\" class=\"button custom-class\">" *
                       "<svg class=\"icon icon-check icon\" aria-hidden=\"true\"><use href=\"#icon-check\"></use></svg>Custom button</button>"
        @test occursin("<script src=\"/static/js/custom-default.js\"></script>", html)
        @test occursin("<link rel=\"stylesheet\" href=\"/static/css/custom-default.css\">", html)
        @test occursin("name=\"action-save\"", bs[2])                 # (the save button is no longer the default)
        # test_construct_page_action_menu_hook_removes_all_buttons
        r = with_hook(() -> get(c, edit_url), "construct_page_action_menu", (items, req, ctx) -> empty!(items))
        @test r.status == 200 && isempty(ah_buttons(ah_footer(text(r))))
        # test_override_default_action_menu_item: publish first
        function publish_first!(items, req, ctx)
            i = findfirst(it -> it.name == "action-publish", items)
            i === nothing || pushfirst!(items, popat!(items, i))
        end
        bs = ah_buttons(ah_footer(text(with_hook(() -> get(c, edit_url), "construct_page_action_menu", publish_first!))))
        @test occursin("name=\"action-publish\"", bs[1]) && occursin("name=\"action-save\"", bs[2])
        # test_override_publish_action_menu_item_label
        relabel!(items, req, ctx) = map!(it -> it.name == "action-publish" ? ActionMenuItem("Foobar", "action-publish") : it, items, items)
        r = with_hook(() -> get(c, edit_url), "construct_page_action_menu", relabel!)
        @test occursin("<button type=\"submit\" name=\"action-publish\" value=\"Foobar\" class=\"button\">Foobar</button>", text(r))
        # (a hook's item with a URL is a link; one with is_shown false isn't there; by default none on a page locked for the user)
        link = ActionMenuItem("Guacamole", "action-guacamole"; url = ctx -> "https://example.com/" * ctx["view"], order = 10)
        hidden = ActionMenuItem("Hidden", "action-hidden"; is_shown = ctx -> false)
        html = text(ah_with_hooks(() -> get(c, edit_url), "register_page_action_menu_item" => () -> link, "register_page_action_menu_item" => () -> hidden))
        @test occursin("<a href=\"https://example.com/edit\" class=\"button\">Guacamole</a>", html) && !occursin("action-hidden", html)
        other = cms_user("cmstest-other"; superuser = true)
        update!(filter(objects(Page); id = event_page.id); locked = true, locked_by = other)
        html = text(with_hook(() -> get(c, edit_url), "register_page_action_menu_item", ah_panic))
        @test !occursin("action-panic", html) && occursin("This page is locked", ah_footer(html))
    end
end

@testset "wagtail admin tests: test_dashboard_panels (construct_homepage_panels)" begin
    cms_block() do
        c = Client(); cms_login(c)
        clippy = HomepagePanel("clippy"; order = 50, html = "<p>It looks like you're making a website. Would you like some help?</p>",
                               js = ["testapp/js/clippy.js"])
        names = Any[]
        r = with_hook(() -> get(c, ah_url("home")), "construct_homepage_panels", (req, panels) -> (append!(names, [p.name for p in panels]); push!(panels, clippy)))
        @test r.status == 200
        @test occursin("<p>It looks like you're making a website. Would you like some help?</p>", text(r))
        @test occursin("<script src=\"/static/testapp/js/clippy.js\"></script>", text(r))
        @test sort(names) == ["locked_pages", "recent_edits", "user_objects_in_workflow_moderation", "workflow_objects_to_moderate"]
        @test [p.name for p in JuangoCMS.homepage_panels(Juango.get(RequestFactory(), "/"))] ==
              ["user_objects_in_workflow_moderation", "workflow_objects_to_moderate", "recent_edits", "locked_pages"]
        # (a panel of a template of your own sees the dashboard's context; the built-in ones can be taken away)
        page = page_at("/home/events/christmas/")
        u = get(objects(Juango.User); username = "test@email.com")
        update!(filter(objects(Page); id = page.id); locked = true, locked_by = u)
        @test occursin("Your locked pages", text(get(c, ah_url("home"))))
        r = with_hook(() -> get(c, ah_url("home")), "construct_homepage_panels", (req, panels) -> filter!(p -> p.name != "locked_pages", panels))
        @test !occursin("Your locked pages", text(r))
        r = with_hook(() -> get(c, ah_url("home")), "construct_homepage_panels",
                      (req, panels) -> push!(panels, HomepagePanel("mine"; order = 10, template = "tests/homepage_panel.html")))
        @test occursin("<section id=\"mine-panel\">mine: 1 locked</section>", text(r))
        @test findfirst("mine-panel", text(r)) < findfirst("Your locked pages", text(r))      # (order 10: first)
    end
end

@testset "wagtail TestEditorHooks: insert_global_admin_css, insert_global_admin_js, insert_editor_js" begin
    cms_block() do
        c = Client(); cms_login(c)
        css = () -> "<link rel=\"stylesheet\" href=\"/path/to/my/custom.css\">"
        js = () -> "<script src=\"/path/to/my/custom.js\"></script>"
        gjs = () -> "<script src=\"/path/to/my/global.js\"></script>"
        home = page_at("/home/")
        hooks = ("insert_global_admin_css" => css, "insert_editor_js" => js, "insert_global_admin_js" => gjs)
        # test_editor_css_hooks_on_add, test_editor_js_hooks_on_add, ..._on_edit
        for url in (ah_url("add"; app = "cmstests", model = "simplepage", parent_page_id = home.id), ah_url("edit"; page_id = home.id))
            html = text(ah_with_hooks(() -> get(c, url), hooks...))
            @test occursin(css(), html) && occursin(js(), html) && occursin(gjs(), html)
        end
        # (every admin page has the global ones, only editors the editor's)
        html = text(ah_with_hooks(() -> get(c, ah_url("home")), hooks...))
        @test occursin(css(), html) && occursin(gjs(), html) && !occursin(js(), html)
        @test occursin(css(), split(html, "</head>")[1])
        # (the page copy view and the snippet and viewset editors are editors too)
        @test occursin(js(), text(ah_with_hooks(() -> get(c, ah_url("copy"; page_id = page_at("/home/events/christmas/").id)), hooks...)))
        @test occursin(js(), text(ah_with_hooks(() -> get(c, sn_url(CT.Advert, "add")), hooks...)))
        # ({% hook_output %} itself)
        t = Juango.Template("{% load wagtailadmin_tags %}[{% hook_output \"insert_editor_js\" %}]")
        @test string(Juango.render(t, Dict{String,Any}())) == "[]"
        @test with_hook(() -> string(Juango.render(t, Dict{String,Any}())), "insert_editor_js", js) == "[" * js() * "]"
    end
end

@testset "wagtail test_page_chooser: construct_page_chooser_queryset" begin
    cms_block() do
        c = Client(); cms_login(c)
        page = page_at("/home/events/christmas/")
        filter_pages(pages, request) = (@assert request isa Juango.Request; filter(pages; id = page.id))
        # TestChooserBrowseChild: test_construct_queryset_hook_browse (the parent's children, filtered)
        r = with_hook(() -> get(c, ah_url("choose_page"); data = Dict("parent" => string(page_at("/home/events/").id))),
                      "construct_page_chooser_queryset", filter_pages)
        @test r.status == 200 && [p["id"] for p in r.context["pages"]] == [page.id]
        r = get(c, ah_url("choose_page"); data = Dict("parent" => string(page_at("/home/events/").id)))
        @test length(r.context["pages"]) > 1
        # TestChooserSearch: test_construct_queryset_hook_search
        r = with_hook(() -> get(c, ah_url("choose_page"); data = Dict("q" => "Christmas")), "construct_page_chooser_queryset", filter_pages)
        @test [p["id"] for p in r.context["pages"]] == [page.id]
    end
end

@testset "wagtail test_buttons_hooks and test_explorer_view: the page listing button hooks" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        root_page = page_at("/home/")
        explore = () -> get(c, ah_url("explore"; parent_page_id = root_page.id))
        # TestPageListingButtonsHooks.test_register_page_listing_buttons_new_signature
        function listing_buttons(page, user, next_url = nothing)
            user isa Juango.AbstractUser || throw(ArgumentError("expected a user instance"))
            Any[ListingButton("Another useless page listing button", "/custom-url"; priority = 10)]
        end
        r = with_hook(explore, "register_page_listing_buttons", listing_buttons)
        @test r.status == 200 && occursin("Another useless page listing button", text(r))
        @test occursin("<a href=\"/custom-url\" class=\"button button-small button-secondary\">Another useless page listing button</a>", text(r))
        # TestPageListingMoreButtonsHooks.test_register_page_listing_more_buttons_with_new_signature (in a "More" menu)
        more_buttons(page, user, next_url = nothing) = Any[JuangoCMS.Button("Another useless button in default \"More\" dropdown", "/custom-url"; priority = 10)]
        r = with_hook(explore, "register_page_listing_more_buttons", more_buttons)
        @test occursin("Another useless button in default &quot;More&quot; dropdown", text(r))
        @test occursin("aria-label=\"More options for &#x27;Events&#x27;\"", text(r))
        # test_custom_button_with_dropdown_with_new_signature
        custom(page, user, next_url = nothing) =
            Any[ButtonWithDropdownFromHook("One more more button"; hook_name = "register_page_listing_one_more_more_buttons", page, user, next_url,
                                           attrs = Dict("target" => "_blank", "rel" => "noreferrer"), priority = 50)]
        custom_more(page, user, next_url = nothing) =
            (user isa Juango.AbstractUser || throw(ArgumentError("expected a user instance"));
             Any[JuangoCMS.Button("Another useless dropdown button in \"One more more button\" dropdown", "/custom-url"; priority = 10)])
        r = ah_with_hooks(explore, "register_page_listing_buttons" => custom, "register_page_listing_one_more_more_buttons" => custom_more)
        @test occursin("One more more button", text(r))
        @test occursin("Another useless dropdown button in &quot;One more more button&quot; dropdown", text(r))
        # (the hook's next_url is the explorer's own URL; a two-argument hook still works)
        seen = Any[]
        ah_with_hooks(explore, "register_page_listing_buttons" => (p, u, n) -> (push!(seen, n); Any[]),
                      "register_page_listing_more_buttons" => (p, u) -> Any[])
        @test !isempty(seen) && all(==(ah_url("explore"; parent_page_id = root_page.id)), seen)
        # TestPageExplorer.test_construct_page_listing_buttons_hook_with_new_signature
        function add_dummy_button(buttons, page, user, context = nothing)
            user isa Juango.AbstractUser || throw(ArgumentError("expected a user instance"))
            push!(buttons, JuangoCMS.Button("Dummy Button", "/dummy-button"; priority = 10))
        end
        r = with_hook(explore, "construct_page_listing_buttons", add_dummy_button)
        @test r.status == 200 && occursin("Dummy Button", text(r)) && occursin("/dummy-button", text(r))
    end
end

@testset "wagtail test_admin_search: the admin's search areas" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        # testapp's MyCustomSearchArea
        custom_area() = SearchArea("My Search", "/customsearch/"; classname = "search--custom-class", icon_name = "custom",
                                   attrs = Dict("is-custom" => "true"), order = 10000,
                                   is_shown = r -> isempty(get(r.GET, "hide-option", "")),
                                   is_active = (r, current) -> !isempty(get(r.GET, "active-option", "")))
        link(cls) = "<a href=\"/customsearch/?q=Hello\" class=\"$cls\" is-custom=\"true\"><svg class=\"icon icon-custom filter-options__icon\" " *
                    "aria-hidden=\"true\"><use href=\"#icon-custom\"></use></svg>My Search</a>"
        search(data) = with_hook(() -> get(c, ah_url("search"); data), "register_admin_search_area", custom_area)
        # TestSearchAreas.test_other_searches
        r = search(Dict("q" => "Hello"))
        @test r.status == 200 && occursin(link("search--custom-class"), text(r)) && occursin("Other searches", text(r))
        # (is_shown)
        @test !occursin("My Search", text(search(Dict("q" => "Hello", "hide-option" => "true"))))
        # (is_active)
        @test occursin(link("search--custom-class nolink"), text(search(Dict("q" => "Hello", "active-option" => "true"))))
        # (the built-in areas: the pages search is the active one there)
        @test occursin("<a href=\"$(ah_url("search"))?q=Hello\" class=\" nolink\">", text(r))
        @test occursin("<a href=\"$(ah_url("images_index"))?q=Hello\" class=\"\">", text(r))
        # test_search_other: {% search_other %}
        t = Juango.Template("{% load wagtailadmin_tags %}{% search_other %}")
        function search_other(u, path = "/admin/")
            req = Juango.get(RequestFactory(), path); req.user = u
            with_hook(() -> string(Juango.render(t, Dict{String,Any}("request" => req); request = req)), "register_admin_search_area", custom_area)
        end
        rendered = search_other(user)
        @test occursin(ah_url("search"), rendered) && occursin("/customsearch/", rendered)
        @test occursin("Pages", rendered) && occursin("My Search", rendered)
        # TestSearchAreaNoPagePermissions.test_search_other: the pages search isn't there for a user without page permissions
        noperms = cms_user("ah-noperms"; access_admin = true)
        rendered = search_other(reload_user(noperms))
        @test !occursin(ah_url("search"), rendered) && occursin("/customsearch/", rendered)
        @test !occursin("Pages", rendered) && occursin("My Search", rendered)
        # (construct_search changes the list)
        rendered = with_hook(() -> search_other(user), "construct_search", (req, areas) -> filter!(a -> a.name != "my-search", areas))
        @test !occursin("My Search", rendered) && occursin("Pages", rendered)
        # SearchAreaComparisonTestCase
        a1, a2, a3, a4 = SearchArea("Label 1", "/url1"; order = 100), SearchArea("Label 2", "/url2"; order = 200),
                         SearchArea("Label 1", "/url3"; order = 300), SearchArea("Label 1", "/url1"; order = 100)
        @test a1 == a4 && a1 != a2                           # test_eq
        @test a1 < a2 && a1 < a3 && !(a2 < a1)               # test_lt
        @test a1 <= a2 && a1 <= a3 && a1 <= a1 && a1 <= a4 && !(a2 <= a1)    # test_le
        @test a2 > a1 && a3 > a1 && !(a1 > a2)               # test_gt
        @test a2 >= a1 && a3 >= a1 && a1 >= a1 && a1 >= a4 && !(a1 >= a2)    # test_ge
        @test SearchArea("My Search", "/x").name == "my-search"
    end
end

@testset "register_account_menu_item: the account page's More actions" begin
    cms_block() do
        c = Client(); cms_login(c)
        @test !occursin("More actions", text(get(c, ah_url("account"))))
        item = req -> Dict("url" => "/delete-account/", "label" => "Delete account", "help_text" => "This permanently deletes your account.")
        r = ah_with_hooks(() -> get(c, ah_url("account")), "register_account_menu_item" => item, "register_account_menu_item" => req -> nothing)
        @test r.status == 200
        @test occursin("<a id=\"tab-label-actions\" href=\"#tab-actions\" role=\"tab\" class=\"w-tabs__tab\">More actions</a>", text(r))
        @test occursin("<a href=\"/delete-account/\" class=\"button button-primary\">Delete account</a></div><small class=\"col6\">This permanently deletes your account.</small>", text(r))
    end
end

# --- the branding and sign-in template blocks (Wagtail's admin_templates.md) --------------------------------------------------

@testset "custom branding: branding_title, branding_favicon, branding_logo, branding_welcome, branding_login, the login blocks" begin
    cms_block() do
        c = Client(); cms_login(c)
        html = Juango.render_to_string("tests/branded_home.html", Dict{String,Any}("title" => "Dashboard", "homepage_panels" => Any[], "admin_home_url" => "/admin/",
                                                                                   "user" => get(objects(Juango.User); username = "test@email.com")))
        @test occursin("<title>Dashboard - Frank's CMS</title>", html)
        @test occursin("<link rel=\"shortcut icon\" href=\"/static/images/favicon.ico\">", html)
        @test occursin("<p>Welcome to Frank's Site</p>", html)
        @test occursin("<a class=\"brand\" href=\"/admin/\"><img src=\"/static/images/frank.svg\" alt=\"Frank\"></a>", html)
        html = Juango.render_to_string("tests/branded_login.html", Dict{String,Any}("form" => Juango.AuthenticationForm(nothing), "title" => "Sign in"))
        @test occursin("<h1>Sign in to Frank's Site</h1>", html)
        @test occursin("If you are not Frank you should not be here!", html)
        @test occursin("<p>below</p>", html)
        @test occursin("<div class=\"field\"><label for=\"id_username\">Username</label>", html) && occursin("<input type=\"text\" name=\"two_factor\">", html)
        @test occursin("<button type=\"submit\" class=\"button\">Sign in</button><a href=\"/sso/\">SSO</a>", html)
        # (the defaults)
        r = get(Client(), ah_url("login"))
        @test occursin("<h1>Sign in to JuangoCMS</h1>", text(r))
        @test occursin("<title>Sign in - JuangoCMS</title>", text(r))
    end
end

module AdminHooksForms
using Juango
"wagtail.admin.tests.test_forms.CustomLoginForm: a captcha after the username and password."
@form AhCaptchaLoginForm begin
    username = CharField(max_length = 150)
    password = CharField(widget = :password, max_length = 4096, strip = false)
    captcha = CharField(label = "Captcha", help_text = "should be in extra_fields()")
end
function Juango.clean_form(f::Juango.Form, ::Val{:AhCaptchaLoginForm})
    Juango.clean_form(f, Val(:AuthenticationForm))
    get(f.cleaned_data, :captcha, nothing) == "solved" || Juango.add_error!(f, nothing, "Captcha is invalid")
end
"wagtail.admin.tests.test_forms.CustomPasswordResetForm."
@form AhCaptchaPasswordResetForm begin
    email = EmailField(label = "Email", max_length = 254)
    captcha = CharField(label = "Captcha", help_text = "should be in extra_fields()")
end
end

@testset "wagtail test_views: WAGTAILADMIN_USER_LOGIN_FORM, WAGTAILADMIN_USER_PASSWORD_RESET_FORM" begin
    cms_block(; WAGTAILADMIN_USER_LOGIN_FORM = AdminHooksForms.AhCaptchaLoginForm,
                WAGTAILADMIN_USER_PASSWORD_RESET_FORM = AdminHooksForms.AhCaptchaPasswordResetForm) do
        u = cms_user("ah-test"; superuser = true)
        Juango.set_password!(u, "password"); save!(u)
        c = Client()
        # test_login_page_renders_extra_fields
        r = get(c, ah_url("login"))
        @test occursin(r"<input type=\"text\" name=\"captcha\"[^>]* required[^>]*id=\"id_captcha\"|<input type=\"text\" name=\"captcha\"[^>]*id=\"id_captcha\"[^>]* required", text(r))
        @test occursin("<p class=\"help\" id=\"id_captcha-helptext\">should be in extra_fields()</p>", text(r))
        # test_login_page_renders_custom_form_non_field_errors
        r = post(c, ah_url("login"), Dict("username" => "ah-test", "password" => "password", "captcha" => "unsolved"))
        @test r.status == 200 && occursin("Captcha is invalid", text(r))
        # test_login_page_renders_custom_form_login_error
        r = post(c, ah_url("login"), Dict("username" => "ah-test", "password" => "bad-password", "captcha" => "solved"))
        @test r.status == 200 && occursin("Please enter a correct username and password", text(r))
        r = post(c, ah_url("login"), Dict("username" => "ah-test", "password" => "password", "captcha" => "solved"))
        @test r.status == 302
        # test_password_reset_view_uses_correct_form, test_password_reset_page_renders_extra_fields
        r = get(Client(), ah_url("password_reset"))
        @test r.context["form"].name == "AhCaptchaPasswordResetForm"
        @test occursin("name=\"captcha\"", text(r)) && occursin("<p class=\"help\" id=\"id_captcha-helptext\">should be in extra_fields()</p>", text(r))
    end
    cms_block() do
        r = get(Client(), ah_url("password_reset"))
        @test r.context["form"].name == "PasswordResetForm"
    end
end
