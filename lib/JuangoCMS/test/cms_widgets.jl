# The editor's chooser widgets for ForeignKeys (src/admin/widgets.jl, #418): AdminPageChooser, AdminImageChooser and
# PageChooserPanel, given automatically by the form builder to ForeignKeys to pages and images (as AdminDocumentChooser
# and AdminSnippetChooser are to documents and snippets), and child relations' names in panel lists standing for their
# InlinePanels. Wagtail's own tests ported: wagtail/admin/tests/test_widgets.py (TestAdminPageChooserWidget) and
# wagtail/admin/tests/test_edit_handlers.py (TestPageChooserPanel). Wagtail's widgets give their JavaScript an
# initialiser (`new PageChooser("id", {...})`); JuangoCMS's script reads the chooser's data attributes, so the options
# are checked with `chooser_js_options(widget, value)` (the same keys and values) and in the markup. Left out: the
# adapters' js_args (Wagtail's telepath), and the other widgets of test_widgets.py (date, time, tag, slug and filtered
# select inputs: JuangoCMS uses Juango's own inputs).
# julia --project=test lib/JuangoCMS/test/cms_widgets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module WdTests
using Juango, JuangoCMS
import ..CT
"A model with a ForeignKey to Page (Wagtail's PageChooserModel)."
@model struct WdPageChooserModel
    page = ForeignKey(Page; help_text = "help text", on_delete = :CASCADE, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_wdpagechoosermodel")
end
"A model with a ForeignKey to EventPage (Wagtail's EventPageChooserModel)."
@model struct WdEventPageChooserModel
    page = ForeignKey(CT.EventPage; help_text = "more help text", on_delete = :CASCADE, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_wdeventpagechoosermodel")
end
"A page with child objects named in its panel list (Wagtail's `content_panels = [\"title\", \"links\"]`)."
@model struct WdLinksPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_wdlinkspage")
end
@model struct WdLink <: JuangoCMS.Orderable
    page = ParentalKey(WdLinksPage; on_delete = :CASCADE, related_name = :links)
    url = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_wdlink")
end
JuangoCMS.content_panels(::Type{WdLinksPage}) = Any[:title, :links]
end # module WdTests

JuangoCMS.register_reference_index_model!(WdTests.WdPageChooserModel)     # (Wagtail indexes every model's references)
redirect_stdout(devnull) do
    ms = Any[WdTests.WdPageChooserModel, WdTests.WdEventPageChooserModel, WdTests.WdLinksPage, WdTests.WdLink]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

# --- helpers (all named wd_: test files share one process) -------------------------------------------------------------

const WD = WdTests
"The panel's form (Wagtail's `ObjectList([panel]).bind_to_model(model).get_form_class()`)."
wd_form(T, panel; data = nothing, instance = nothing) = JuangoCMS.page_form(T; data, instance, handler = ObjectList([panel]))
"The panel's HTML for a form (Wagtail's `get_bound_panel(...).render_html()`)."
wd_render(panel, form; instance = nothing) = JuangoCMS.render_panel(panel, form; instance)
wd_field(form, name) = form.fields[findfirst(f -> f.name === Symbol(name), form.fields)]
"A page under `parent` (Wagtail's SimplePage(title = \"foobarbaz\", content = \"hello\"))."
wd_child_page(parent) = add_child!(parent, CT.SimplePage(; title = "foobarbaz", content = "hello"))

# --- admin/tests/test_widgets.py: TestAdminPageChooserWidget -------------------------------------------------------------

@testset "TestAdminPageChooserWidget" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        child_page = wd_child_page(root_page)
        page_model_name = "cms.page"
        # test_not_hidden
        @test !Juango.is_hidden(AdminPageChooser())
        # test_adapt
        w = AdminPageChooser()
        @test chooser_js_options(w) == Dict{String,Any}("canChooseRoot" => false, "modelNames" => [page_model_name], "userPerms" => nothing,
                                                         "modalUrl" => "/admin/choose-page/")
        html = string(Juango.render(w, "__NAME__", nothing; attrs = Dict("id" => "__ID__")))
        @test occursin("<input type=\"hidden\" name=\"__NAME__\" id=\"__ID__\" value=\"\">", html)
        @test occursin("Choose a page", html)
        # test_adapt_with_target_model
        @test chooser_js_options(AdminPageChooser(; target_models = [CT.SimplePage, CT.EventPage]))["modelNames"] == ["cmstests.simplepage", "cmstests.eventpage"]
        # test_adapt_with_can_choose_root
        @test chooser_js_options(AdminPageChooser(; can_choose_root = true))["canChooseRoot"] === true
        # test_render_html
        html = string(Juango.render(w, "test", nothing))
        @test occursin("<input type=\"hidden\" name=\"test\"", html) && occursin("Choose a page", html)
        # test_render_js_init
        html = string(Juango.render(w, "test", nothing; attrs = Dict("id" => "test-id")))
        @test occursin("id=\"test-id\"", html) && occursin("data-chooser-url=\"/admin/choose-page/\"", html) && !occursin("data-target-models", html)
        # test_render_js_init_with_user_perm
        w2 = AdminPageChooser(; user_perms = "copy_to")
        @test chooser_js_options(w2)["userPerms"] == "copy_to"
        @test occursin("data-user-perms=\"copy_to\"", string(Juango.render(w2, "test", nothing; attrs = Dict("id" => "test-id"))))
        # test_render_with_value (the page's admin display title, and its parent for the chooser to open at)
        html = string(Juango.render(w, "test", child_page; attrs = Dict("id" => "test-id")))
        @test occursin("<input type=\"hidden\" name=\"test\" id=\"test-id\" value=\"$(child_page.id)\">", html)
        @test occursin(JuangoCMS.admin_display_title(child_page), html)
        @test chooser_js_options(w, child_page) == Dict{String,Any}("modelNames" => [page_model_name], "canChooseRoot" => false, "userPerms" => nothing,
                                                                     "modalUrl" => "/admin/choose-page/", "parentId" => root_page.id)
        @test occursin("data-parent-id=\"$(root_page.id)\"", html)
        # test_render_with_target_model
        w3 = AdminPageChooser(; target_models = [CT.SimplePage])
        @test chooser_js_options(w3) == Dict{String,Any}("modelNames" => ["cmstests.simplepage"], "canChooseRoot" => false, "userPerms" => nothing,
                                                          "modalUrl" => "/admin/choose-page/")
        @test occursin("data-target-models=\"cmstests.simplepage\"", string(Juango.render(w3, "test", nothing; attrs = Dict("id" => "test-id"))))
        @test occursin("Choose a page (Simple page)", string(Juango.render(w3, "test", child_page; attrs = Dict("id" => "test-id"))))
        # test_render_with_target_model_as_single_instance
        w4 = AdminPageChooser(; target_models = CT.SimplePage)
        @test chooser_js_options(w4)["modelNames"] == ["cmstests.simplepage"]
        @test occursin("Choose a page (Simple page)", string(Juango.render(w4, "test", child_page; attrs = Dict("id" => "test-id"))))
        # test_render_with_target_model_as_single_string
        w5 = AdminPageChooser(; target_models = "cmstests.SimplePage")
        @test chooser_js_options(w5)["modelNames"] == ["cmstests.simplepage"]
        @test occursin("Choose a page (Simple page)", string(Juango.render(w5, "test", child_page; attrs = Dict("id" => "test-id"))))
        # test_render_with_multiple_target_models
        w6 = AdminPageChooser(; target_models = Any[CT.SimplePage, "cmstests.eventpage"])
        @test chooser_js_options(w6)["modelNames"] == ["cmstests.simplepage", "cmstests.eventpage"]
        html = string(Juango.render(w6, "test", child_page; attrs = Dict("id" => "test-id")))
        @test occursin("Choose a page", html) && !occursin("Choose a page (", html)
        # test_render_js_init_with_can_choose_root
        w7 = AdminPageChooser(; can_choose_root = true)
        @test chooser_js_options(w7, child_page) == Dict{String,Any}("modelNames" => [page_model_name], "canChooseRoot" => true, "userPerms" => nothing,
                                                                      "modalUrl" => "/admin/choose-page/", "parentId" => root_page.id)
        @test occursin("data-can-choose-root", string(Juango.render(w7, "test", child_page; attrs = Dict("id" => "test-id"))))
        # test_get_instance
        @test chooser_instance(w3, nothing) === nothing
        @test chooser_instance(w3, root_page.id) === nothing
        @test chooser_instance(w3, child_page.id + 100) === nothing
        @test chooser_instance(w3, child_page) == child_page && chooser_instance(w3, child_page) isa CT.SimplePage
        @test chooser_instance(w3, child_page.id) == child_page
        # (an unknown model name: ImproperlyConfigured, as Wagtail's)
        @test_throws Juango.ImproperlyConfigured AdminPageChooser(; target_models = "snowman")
    end
end

# --- admin/tests/test_edit_handlers.py: TestPageChooserPanel -------------------------------------------------------------

@testset "TestPageChooserPanel" begin
    cms_block() do
        christmas_page = get(objects(Page); slug = "christmas")
        events_index_page = get(objects(Page); slug = "events")
        test_instance = create(WD.WdPageChooserModel; page = christmas_page)
        panel = PageChooserPanel(:page)
        form = wd_form(WD.WdPageChooserModel, panel; instance = test_instance)
        # test_page_chooser_uses_correct_widget
        @test wd_field(form, :page).widget isa AdminPageChooser
        # test_render_js_init
        result = wd_render(panel, form; instance = test_instance)
        @test chooser_js_options(wd_field(form, :page).widget, christmas_page) ==
              Dict{String,Any}("modelNames" => ["cms.page"], "canChooseRoot" => false, "userPerms" => nothing, "modalUrl" => "/admin/choose-page/",
                               "parentId" => events_index_page.id)
        @test occursin("id=\"id_page\"", result) && occursin("data-parent-id=\"$(events_index_page.id)\"", result)
        # test_render_js_init_with_can_choose_root_true
        panel2 = PageChooserPanel(:page; can_choose_root = true)
        form2 = wd_form(WD.WdPageChooserModel, panel2; instance = test_instance)
        @test chooser_js_options(wd_field(form2, :page).widget, christmas_page)["canChooseRoot"] === true
        @test occursin("data-can-choose-root", wd_render(panel2, form2; instance = test_instance))
        # test_render_html
        @test occursin("<p class=\"help\">help text</p>", result)
        @test occursin("<span class=\"chooser-title\">Christmas</span>", result)
        @test occursin("href=\"/admin/pages/$(christmas_page.id)/edit/\"", result)
        # test_render_as_empty_field
        empty_instance = WD.WdPageChooserModel()
        f = wd_form(WD.WdPageChooserModel, panel; instance = empty_instance)
        result = wd_render(panel, f; instance = empty_instance)
        @test occursin("<p class=\"help\">help text</p>", result)
        @test occursin("<span class=\"chooser-title\"></span>", result)
        @test occursin("Choose a page", result)
        # test_render_error
        f = wd_form(WD.WdPageChooserModel, panel; data = Dict("page" => ""), instance = test_instance)
        @test !Juango.is_valid(f)
        @test occursin("error-message", wd_render(panel, f; instance = test_instance))
        # test_override_page_type (a ForeignKey to Page, the chooser limited to EventPage)
        panel3 = PageChooserPanel(:page, "cmstests.EventPage")
        form3 = wd_form(WD.WdEventPageChooserModel, panel3; instance = test_instance)
        @test chooser_js_options(wd_field(form3, :page).widget, christmas_page) ==
              Dict{String,Any}("modelNames" => ["cmstests.eventpage"], "canChooseRoot" => false, "userPerms" => nothing,
                               "modalUrl" => "/admin/choose-page/", "parentId" => events_index_page.id)
        # test_autodetect_page_type (a ForeignKey to EventPage)
        form4 = wd_form(WD.WdEventPageChooserModel, PageChooserPanel(:page); instance = test_instance)
        @test chooser_js_options(wd_field(form4, :page).widget, christmas_page)["modelNames"] == ["cmstests.eventpage"]
        @test occursin("data-target-models=\"cmstests.eventpage\"", wd_render(PageChooserPanel(:page), form4; instance = test_instance))
        # test_target_models
        @test PageChooserPanel(:page, "cms.site").widget.target_models == Any[JuangoCMS.Site]
        # test_target_models_malformed_type, test_target_models_nonexistent_type (when the panel is made, here)
        @test_throws Juango.ImproperlyConfigured PageChooserPanel(:page, "snowman")
        @test_throws Juango.ImproperlyConfigured PageChooserPanel(:page, "snowman.lorry")
        # (a chosen page is saved)
        f = wd_form(WD.WdPageChooserModel, panel; data = Dict("page" => string(events_index_page.id)), instance = test_instance)
        @test Juango.is_valid(f)
        save!(f)
        @test get(objects(WD.WdPageChooserModel); id = test_instance.id).page_id == events_index_page.id
    end
end

# --- the image chooser, and the editor's page form with both ------------------------------------------------------------

@testset "AdminImageChooser in page forms" begin
    cms_block() do
        img = create(Image; title = "Test image", file = "original_images/test.png", width = 4, height = 3)
        w = AdminImageChooser()
        @test !Juango.is_hidden(w)
        @test chooser_js_options(w) == Dict{String,Any}("modalUrl" => "/admin/images/chooser/")
        html = string(Juango.render(w, "feed_image", nothing; attrs = Dict("id" => "id_feed_image")))
        @test occursin("<input type=\"hidden\" name=\"feed_image\" id=\"id_feed_image\" value=\"\">", html)
        @test occursin("Choose an image", html) && occursin("image-chooser", html)
        # (an EventPage's feed_image: the image chooser in the editor, the chosen image's title shown)
        ep = specific(get(objects(Page); slug = "christmas"))
        ep.feed_image_id = img.id
        save!(ep)
        form = JuangoCMS.page_form(typeof(ep); instance = ep)
        f = JuangoCMS.plain_form(form)
        @test wd_field(f, :feed_image).widget isa AdminImageChooser
        c = Client(); cms_login(c)
        r = get(c, reverse_url("cmsadmin:edit"; page_id = ep.id))
        @test r.status == 200
        @test occursin(Regex("data-chooser=\"image\"[^>]*>\\s*(<img[^>]*>)?\\s*<input type=\"hidden\" name=\"feed_image\" id=\"id_feed_image\" value=\"$(img.id)\""), text(r)) ||
              occursin("name=\"feed_image\" id=\"id_feed_image\" value=\"$(img.id)\"", text(r))
        @test occursin("<span class=\"chooser-title\">Test image</span>", text(r))
        @test occursin("Change image", text(r))
    end
end

# --- relation names in panel lists (#418) ----------------------------------------------------------------------------------

@testset "Child relation names in panel lists" begin
    cms_block() do
        h = JuangoCMS.edit_handler(WD.WdLinksPage)
        ips = JuangoCMS.inline_panels(h)
        @test length(ips) == 1 && ips[1].relation_name === :links
        @test [p.field_name for p in JuangoCMS.field_panels(h)][1] === :title
        home = get(objects(Page); id = 2)
        c = Client(); cms_login(c)
        r = get(c, reverse_url("cmsadmin:add"; app = "cmstests", model = "wdlinkspage", parent_page_id = home.id))
        @test r.status == 200 && occursin("links-TOTAL_FORMS", text(r))
        r = post(c, reverse_url("cmsadmin:add"; app = "cmstests", model = "wdlinkspage", parent_page_id = home.id),
                 Dict("title" => "Links", "slug" => "links", "links-TOTAL_FORMS" => "1", "links-INITIAL_FORMS" => "0",
                      "links-MIN_NUM_FORMS" => "0", "links-MAX_NUM_FORMS" => "1000", "links-0-url" => "https://example.com", "links-0-ORDER" => "1"))
        @test r.status == 302
        p = get(objects(WD.WdLinksPage); slug = "links")
        @test [l.url for l in filter(objects(WD.WdLink); page_id = p.id)] == ["https://example.com"]
    end
end

# --- admin/tests/pages/test_edit_page.py: TestPageEdit.test_usage_count_information_shown (#429) ----------------------------

@testset "TestPageEdit usage count" begin
    cms_block() do
        event_page = get(objects(Page); slug = "christmas")
        ri_capture(() -> create(WD.WdPageChooserModel; page = event_page))     # (Wagtail's captureOnCommitCallbacks(execute=True))
        c = Client(); cms_login(c)
        r = get(c, reverse_url("cmsadmin:edit"; page_id = event_page.id))
        @test r.status == 200
        @test occursin("Referenced 1 time", text(r)) && !occursin("Referenced 1 times", text(r))
        @test occursin(reverse_url("cmsadmin:usage"; page_id = event_page.id), text(r))
    end
end
