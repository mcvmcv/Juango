# The editor's leftovers from #552 and #559 (#583), with Wagtail's tests ported: TitleFieldPanel's slug sync and
# SlugInput (wagtail/admin/tests/test_edit_handlers.py TestTitleFieldPanel), register_form_field_override (its
# test_get_form_for_model tests), NoFutureDateValidator (wagtail/tests/test_date_validators.py), admin_default_ordering
# (test_explorer_view.py), a customised copy form (test_copy_page.py), the generic UI components: AdminTable and its typed
# columns (wagtail/admin/tests/ui/test_tables.py), {% fragment %}, {% dialog %}, {% dropdown %} (test_templatetags.py).
# Left out: TestTitleFieldPanel's non-page model with a `live` property set on the instance (a Juango model takes no
# attribute that isn't a field) and test_column_media's Media class (a column's `media` here).
# julia --project=test lib/JuangoCMS/test/cms_admin_ui.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsAdminUiTests
using Juango, JuangoCMS
# (Wagtail's CustomCopyFormPage: a copy form whose slug is the next free one)
@model struct UiCopyFormPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_uicopyformpage")
end
function JuangoCMS.copy_form_initial(p::UiCopyFormPage, user)
    vals = default_copy_form_initial(p, user)
    suffix, base = 2, p.slug
    n = tryparse(Int, string(p.slug[end]))
    n === nothing || (suffix = n + 1; base = p.slug[1:end-2])
    cand = base * "-" * string(suffix)
    while !slug_is_available(cand, get_parent(p))
        suffix += 1
        cand = base * "-" * string(suffix)
    end
    vals["new_slug"] = cand
    vals
end
JuangoCMS.clean_copy_form!(p::UiCopyFormPage, values, errors, user) =
    values["new_title"] == "Forbidden" && (errors["new_title"] = ["That title is not allowed."])
# (admin_default_ordering: as an attribute, and as a method)
@model struct UiTitleOrderedIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_uititleorderedindex", admin_default_ordering = "title")
end
@model struct UiMethodOrderedIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_uimethodorderedindex")
end
JuangoCMS.get_admin_default_ordering(p::UiMethodOrderedIndex) = "-title"
@model struct UiDatedThing
    happened = DateField(null = true, validators = [NoFutureDateValidator()])
    Meta(app_label = "cmstests", table = "cmstests_uidatedthing")
end
end # module CmsAdminUiTests
const UI = CmsAdminUiTests

redirect_stdout(devnull) do
    ms = Any[UI.UiCopyFormPage, UI.UiTitleOrderedIndex, UI.UiMethodOrderedIndex, UI.UiDatedThing]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, Any[UI.UiCopyFormPage, UI.UiTitleOrderedIndex, UI.UiMethodOrderedIndex])
end

"HTML with the whitespace between tags taken out (for Wagtail's assertHTMLEqual)."
ui_squash(s) = strip(replace(replace(string(s isa SafeString ? s.s : s), r">\s+<" => "><"), r"\s+" => " "))
ui_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"A panel's HTML for a model's form with the panel as its handler (Wagtail's `get_edit_handler_html`)."
function ui_panel_html(handler, T = CT.EventPage, instance = nothing)
    form = page_form(T; handler = handler, instance = instance, for_user = nothing)
    render_panel(handler, form; instance = instance)
end
ui_unescape(s) = replace(s, "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&#39;" => "'", "&#x27;" => "'", "&amp;" => "&")
"The first `<input>`'s attributes in some HTML."
function ui_input_attrs(html)
    m = match(r"<input([^>]*)>", html)
    m === nothing && return nothing
    Dict{String,String}(String(a[1]) => ui_unescape(String(something(a[2], ""))) for a in eachmatch(r"([\w-]+)(?:=\"([^\"]*)\")?", m.captures[1]))
end
ui_render(src, ctx = Dict{String,Any}()) = ui_squash(Juango.render(Juango.Template(src), Dict{String,Any}(string(k) => v for (k, v) in ctx)))

@testset "wagtail test_edit_handlers: TestTitleFieldPanel" begin
    cms_block() do
        # test_default_page_content_panels_uses_title_field
        @test is_title_field_panel(content_panels(Page)[1])
        # test_default_title_field_panel
        html = ui_panel_html(ObjectList([TitleFieldPanel(:title), FieldPanel(:slug)]))
        @test occursin(r"class=\"field field-title [^\"]* title", html)
        a = ui_input_attrs(html)
        @test a["name"] == "title" && a["placeholder"] == "Page title*" && a["data-controller"] == "w-sync"
        @test a["data-w-sync-target-value"] == "#id_slug"
        @test a["data-action"] == "focus->w-sync#check blur->w-sync#apply change->w-sync#apply keyup->w-sync#apply"
        # (the slug's SlugInput takes the synced value: Wagtail's w-slug controller)
        slug = ui_input_attrs(html[findfirst("name=\"slug\"", html)[1]-20:end])
        @test slug["data-controller"] == "w-slug" && occursin("w-sync:apply->w-slug#urlify:prevent", slug["data-action"]) &&
              slug["data-w-slug-allow-unicode-value"] == "true"
        # test_form_without_slugfield
        @test ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title)])))["data-w-sync-target-value"] == ""
        # test_form_with_readonly_slugfield
        @test ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title), FieldPanel(:slug; read_only = true)]), CT.EventPage,
                                           CT.EventPage()))["data-w-sync-target-value"] == ""
        # test_form_with_readonly_title_field_panel
        ro = ui_panel_html(ObjectList([TitleFieldPanel(:title; read_only = true), FieldPanel(:slug)]), CT.EventPage, CT.EventPage(title = "x"))
        @test occursin("read-only title", ro)
        @test !occursin("data-controller=\"w-sync\"", ro)
        @test !occursin("id=\"id_title\"", ro)
        # test_not_using_apply_actions_if_live
        event_live = spage("/home/events/christmas/")
        @test event_live.live
        @test !haskey(ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title), FieldPanel(:slug)]), CT.EventPage, event_live)), "data-action")
        @test haskey(ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title; apply_if_live = true), FieldPanel(:slug)]), CT.EventPage, event_live)),
                     "data-action")
        # test_using_apply_actions_if_non_page_model
        a = ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:text; targets = [:url]), FieldPanel(:url)]), CT.Advert))
        @test a["data-controller"] == "w-sync" && a["data-w-sync-target-value"] == "#id_url" && haskey(a, "data-action")
        @test a["placeholder"] == "Title*"                                  # (not a page: "Title*")
        # test_targets_override_with_empty, test_targets_override_with_non_slug_field, test_targets_override_with_multiple_fields
        @test ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title; targets = []), FieldPanel(:slug)])))["data-w-sync-target-value"] == ""
        @test ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:location; targets = [:title]), FieldPanel(:title)])))["data-w-sync-target-value"] == "#id_title"
        @test ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title; targets = [:cost, :location]), FieldPanel(:cost), FieldPanel(:location)])))["data-w-sync-target-value"] ==
              "#id_cost, #id_location"
        # test_classname_override
        h = ui_panel_html(ObjectList([TitleFieldPanel(:title; classname = "super-title"), FieldPanel(:slug)]))
        @test occursin("super-title", h) && !occursin(r"field-title [^\"]* title\"", h)
        # test_merging_data_attrs
        w = Juango.TextInput(Dict("data-controller" => "w-clean", "data-action" => "w-clean#clean blur->w-clean#clean",
                                  "data-w-clean-filters-value" => "trim upper", "data-w-sync-target-value" => ".will-be-ignored"))
        a = ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title; widget = w), FieldPanel(:slug)])))
        @test a["data-controller"] == "w-clean w-sync"
        @test a["data-action"] == "w-clean#clean blur->w-clean#clean focus->w-sync#check blur->w-sync#apply change->w-sync#apply keyup->w-sync#apply"
        @test a["data-w-sync-target-value"] == "#id_slug" && a["data-w-clean-filters-value"] == "trim upper"
        @test w.attrs["data-controller"] == "w-clean"                       # (the panel's widget itself is left as it was)
        # test_placeholder_override_false, _none, _empty_string, _via_widget
        for ph in (false, nothing, "")
            a = ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title; placeholder = ph), FieldPanel(:slug)])))
            @test a["name"] == "title" && a["data-controller"] == "w-sync" && !haskey(a, "placeholder")
        end
        a = ui_input_attrs(ui_panel_html(ObjectList([TitleFieldPanel(:title; widget = Juango.TextInput(Dict("placeholder" => "My custom placeholder"))),
                                                     FieldPanel(:slug)])))
        @test a["placeholder"] == "My custom placeholder"
        # (rendered twice, the attributes aren't doubled)
        hh = ObjectList([TitleFieldPanel(:title), FieldPanel(:slug)])
        f = page_form(CT.EventPage; handler = hh, for_user = nothing)
        render_panel(hh, f)
        @test ui_input_attrs(render_panel(hh, f))["data-controller"] == "w-sync"
        # (the editor's add view has the sync, and the w-slug script)
        c = Client(); cms_login(c)
        r = get(c, ui_url("add"; app = "cmstests", model = "simplepage", parent_page_id = page_at("/home/").id))
        @test r.status == 200 && occursin("data-w-sync-target-value=\"#id_slug\"", text(r)) && occursin("window.wagtailSlug", text(r))
    end
end

@testset "SlugInput (wagtail/admin/tests/test_widgets.py TestSlugInput)" begin
    w = SlugInput()
    @test w.attrs["data-controller"] == "w-slug" && w.attrs["data-w-slug-compare-as-param"] == "urlify" && w.attrs["data-w-slug-trim-value"] == "true"
    @test w.attrs["data-action"] == "blur->w-slug#slugify w-sync:check->w-slug#compare w-sync:apply->w-slug#urlify:prevent"
    override_settings(WAGTAIL_ALLOW_UNICODE_SLUGS = false) do
        @test SlugInput().attrs["data-w-slug-allow-unicode-value"] == "false"
    end
    @test SlugInput(; locale = "fr").attrs["data-w-slug-locale-value"] == "fr"
    @test SlugInput(; locale = "").attrs["data-w-slug-locale-value"] == "und"
    @test Juango.JSON.parse(SlugInput(; formatters = [(r"\d", "", "g"), ("^x", "y")]).attrs["data-w-slug-formatters-value"]) ==
          Any[Any[Any["\\d", "g"], ""], Any["^x", "y"]]
    @test SlugInput(Dict("class" => "s")).attrs["class"] == "s"
end

@testset "register_form_field_override (wagtail test_edit_handlers: test_get_form_for_model_*)" begin
    cms_block() do
        n = length(JuangoCMS.FORM_FIELD_OVERRIDES)
        try
            @test_throws Juango.ImproperlyConfigured register_form_field_override(Juango.DateField)
            @test_throws Juango.ImproperlyConfigured register_form_field_override(Juango.DateField; to = Page, override = Dict(:widget => Juango.DateInput))
            register_form_field_override(Juango.DateField; override = Dict(:widget => () -> Juango.DateInput(Dict("class" => "admin-date"))))
            register_form_field_override(Juango.ForeignKey; to = Image, override = Dict(:widget => Juango.TextInput(Dict("class" => "my-image-chooser"))))
            register_form_field_override(:char; override = f -> f.name === :cost ? Dict(:help_text => "In euros") : Dict())
            form = page_form(CT.EventPage; for_user = nothing)
            pf = JuangoCMS.plain_form(form)
            fld(n) = pf.fields[findfirst(f -> f.name === n, pf.fields)]
            @test fld(:date_from).widget isa Juango.DateInput && fld(:date_from).widget.attrs["class"] == "admin-date"
            @test fld(:feed_image).widget isa Juango.TextInput && fld(:feed_image).widget.attrs["class"] == "my-image-chooser"
            @test fld(:cost).help_text == "In euros"
            # (a widget the panel gives is kept)
            f2 = JuangoCMS.plain_form(page_form(CT.EventPage; handler = ObjectList([FieldPanel(:date_from; widget = Juango.TextInput())]), for_user = nothing))
            @test f2.fields[findfirst(f -> f.name === :date_from, f2.fields)].widget isa Juango.TextInput
            # (the slug is a SlugInput, JuangoCMS's own default)
            @test fld(:slug).widget.attrs["data-controller"] == "w-slug"
            # (a page chooser for keys to pages: the `to` override matches page types below it)
            register_form_field_override(Juango.ForeignKey; to = Page, override = Dict(:widget => Juango.TextInput(Dict("class" => "page-key"))))
            @test JuangoCMS.form_override_to_matches(CT.EventPage, Page) && !JuangoCMS.form_override_to_matches(Image, Page)
        finally
            resize!(JuangoCMS.FORM_FIELD_OVERRIDES, n)
        end
    end
end

@testset "wagtail test_date_validators: TestNoFutureDateValidator" begin
    v = NoFutureDateValidator()
    @test v(today() - Day(1)) === nothing                                  # test_validates_past_date
    @test v(today()) === nothing                                           # test_validates_today
    @test Juango.validation_error(v, today() + Day(1)) == ("future_date", "Date cannot be in the future.")   # test_rejects_future_date
    @test v(nothing) === nothing                                           # test_validates_none_value
    @test NoFutureDateValidator(; message = "Custom future date error message")(today() + Day(1)) == "Custom future date error message"   # test_custom_message
    @test v(DateTime(today()) + Day(1)) !== nothing && v(DateTime(today())) === nothing
    # (on a model field, through full_clean)
    e = try; Juango.full_clean(UI.UiDatedThing(happened = today() + Day(3))); nothing; catch x; x; end
    @test e isa ValidationError && occursin("Date cannot be in the future.", sprint(showerror, e))
    @test Juango.full_clean(UI.UiDatedThing(happened = today())) === nothing
end

@testset "wagtail test_explorer_view: test_change_default_child_page_ordering_attribute / _method" begin
    cms_block() do
        c = Client(); cms_login(c)
        home = page_at("/home/")
        for (T, expected) in ((UI.UiTitleOrderedIndex, "title"), (UI.UiMethodOrderedIndex, "-title"))
            idx = add_child!(home, T(; title = "Index " * expected, slug = "index" * replace(expected, "-" => "desc")))
            child = add_child!(idx, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
            old = add_child!(idx, CT.StandardIndex(; title = "Old page", slug = "old-page"))
            new = add_child!(idx, CT.SimplePage(; title = "New page", slug = "new-page", content = "hello"))
            @test get_admin_default_ordering(specific(idx)) == expected
            r = get(c, ui_url("explore"; parent_page_id = idx.id))
            @test r.status == 200 && r.context["ordering"] == expected
            ids = Any[p["id"] for p in r.context["pages"]]
            @test ids == (expected == "title" ? [child.id, new.id, old.id] : [old.id, new.id, child.id])
        end
        @test get_admin_default_ordering(home) == "-latest_revision_created_at"
    end
end

@testset "wagtail test_copy_page: test_page_copy_with_custom_copy_form" begin
    cms_block() do
        c = Client(); cms_login(c)
        root = page_at("/home/")
        p = add_child!(root, UI.UiCopyFormPage(; title = "Hello world!", slug = "copy-form", live = true, has_unpublished_changes = false))
        r = get(c, ui_url("copy"; page_id = p.id))
        @test r.status == 200 && occursin("copy-form-2", text(r))
        # (its own checks)
        r = post(c, ui_url("copy"; page_id = p.id), Dict("new_title" => "Forbidden", "new_slug" => "copy-form-3", "new_parent_page" => string(root.id)))
        @test r.status == 200 && occursin("That title is not allowed.", text(r))
        r = post(c, ui_url("copy"; page_id = p.id), Dict("new_title" => "Fine", "new_slug" => "copy-form-3", "new_parent_page" => string(root.id)))
        @test r.status == 302 && exists(filter(get_children(root); slug = "copy-form-3"))
    end
end

const UI_DATA = [Dict("first_name" => "Paul", "last_name" => "Simon"), Dict("first_name" => "Art", "last_name" => "Garfunkel")]

@testset "wagtail tests/ui/test_tables: TestTable, TestRelatedObjectsColumn" begin
    cms_block() do
        req = get(RequestFactory(), "/")
        comp(obj) = ui_render("{% load wagtailadmin_tags %}{% component obj %}", Dict("request" => req, "obj" => obj))
        # test_table_render
        t = AdminTable([TableColumn("first_name"), TableColumn("last_name")], UI_DATA)
        @test comp(t) == ui_squash("""<table class="listing"><thead><tr><th>First name</th><th>Last name</th></tr></thead>
            <tbody><tr><td>Paul</td><td>Simon</td></tr><tr><td>Art</td><td>Garfunkel</td></tr></tbody></table>""")
        @test ui_squash(render_html(t)) == comp(t) && ui_squash(Juango.__html__(t)) == comp(t)
        # test_table_render_with_caption
        @test occursin("<table class=\"listing\"><caption class=\"w-sr-only\">Test table</caption><thead>",
                       comp(AdminTable([TableColumn("first_name"), TableColumn("last_name")], UI_DATA; caption = "Test table")))
        # test_table_render_with_width
        @test occursin("<table class=\"listing\"><col /><col width=\"75%\" /><thead>",
                       comp(AdminTable([TableColumn("first_name"), TableColumn("last_name"; width = "75%")], UI_DATA)))
        # test_title_column
        root_page = first(filter(objects(Page); depth = 2))
        blog = create(JuangoCMS.Site; hostname = "blog.example.com", site_name = "My blog", root_page = root_page)
        gallery = create(JuangoCMS.Site; hostname = "gallery.example.com", site_name = "My gallery", root_page = root_page)
        t = AdminTable([TitleColumn("hostname"; get_url = s -> "/admin/sites/edit/$(s.pk)/", link_classname = "choose-site",
                                    link_attrs = Dict("data-chooser" => "yes")),
                        TableColumn("site_name"; label = "Site name")], [blog, gallery])
        @test comp(t) == ui_squash("""<table class="listing"><thead><tr><th>Hostname</th><th>Site name</th></tr></thead><tbody>
            <tr><td class="title"><div class="title-wrapper"><a class="choose-site" data-chooser="yes" href="/admin/sites/edit/$(blog.pk)/">blog.example.com</a></div></td><td>My blog</td></tr>
            <tr><td class="title"><div class="title-wrapper"><a class="choose-site" data-chooser="yes" href="/admin/sites/edit/$(gallery.pk)/">gallery.example.com</a></div></td><td>My gallery</td></tr>
            </tbody></table>""")
        # test_column_media
        fancy = TableColumn("first_name"; media = Juango.Media(js = ["js/gradient-fill.js"]))
        @test "js/gradient-fill.js" in JuangoCMS.component_media(AdminTable([fancy, TableColumn("last_name")], UI_DATA)).js
        # test_row_classname, test_row_attrs
        blog.is_default_site = true
        t = AdminTable([TableColumn("hostname"), TableColumn("site_name"; label = "Site name")], [blog, gallery];
                       row_classname = s -> s.is_default_site ? "default-site" : "")
        @test occursin("<tbody><tr class=\"default-site\"><td>blog.example.com</td><td>My blog</td></tr><tr><td>gallery.example.com</td>", comp(t))
        t = AdminTable([TableColumn("hostname"), TableColumn("site_name"; label = "Site name")], [blog, gallery]; row_attrs = s -> Dict("data-id" => s.pk))
        @test occursin("<tr data-id=\"$(blog.pk)\"><td>blog.example.com</td>", comp(t)) && occursin("<tr data-id=\"$(gallery.pk)\">", comp(t))
        # test_table_and_row_in_context
        counter = TableColumn("index"; render_cell = (col, inst, ctx) -> "<td>$(ctx["row"].index + 1) of $(JuangoCMS.table_row_count(ctx["table"]))</td>")
        @test comp(AdminTable([counter, TableColumn("first_name"), TableColumn("last_name")], UI_DATA)) == ui_squash(
            """<table class="listing"><thead><tr><th>Index</th><th>First name</th><th>Last name</th></tr></thead>
            <tbody><tr><td>1 of 2</td><td>Paul</td><td>Simon</td></tr><tr><td>2 of 2</td><td>Art</td><td>Garfunkel</td></tr></tbody></table>""")
        # TestRelatedObjectsColumn.test_table_render (the fixture's pages: Root, and the home page with its default site)
        pages = collect(order_by(filter(objects(Page); depth__lte = 2), "path"))
        html = comp(AdminTable([TableColumn("title"), RelatedObjectsColumn("sites_rooted_here")], pages))
        @test occursin("<tr><td>Root</td><td></td></tr>", html) || (@info "related objects table" html; false)
        @test occursin("<td><ul><li>localhost [default]</li><li>My blog</li><li>My gallery</li></ul></td>", html)   # (with this block's sites)
        # (the typed columns: numbers, flags, tags, ticks, dates, users, sort links)
        u = fixture_user("eventeditor")
        rows = [Dict("n" => 1234567, "flag" => true, "tag" => "live", "ok" => nothing, "when" => nothing, "who" => u, "blank" => "")]
        html = comp(AdminTable([NumberColumn("n"), StatusFlagColumn("flag"; true_label = "Default"), StatusTagColumn("tag"; primary = true),
                                BooleanColumn("ok"), DateColumn("when"), UserColumn("who"), TableColumn("blank"; empty_value_display = "-"),
                                TitleColumn("blank"; sort_key = "blank")], rows; ordering = "blank", base_url = "/x/"))
        @test occursin("<td>1,234,567</td>", html) && occursin("<span class=\"w-status w-status--primary\">Default</span>", html)
        @test occursin("<span class=\"w-status w-status--primary\">live</span>", html) && occursin("icon-help", html)
        @test occursin(">" * JuangoCMS.user_display_name(u) * "</span>", html) && occursin("<td>-</td>", html) && occursin("(blank)", html)
        @test occursin("<a href=\"/x/?ordering=-blank\" title=\"Sort by &#39;Blank&#39; in descending order.\" class=\"icon icon-arrow-up-after teal label\">", html) ||
              occursin("<a href=\"/x/?ordering=-blank\" title=\"Sort by &#x27;Blank&#x27; in descending order.\" class=\"icon icon-arrow-up-after teal label\">", html)
        # (in a viewset's list_display: the typed column's cell)
        lc = JuangoCMS.table_column_list_column(BooleanColumn("is_default_site"))
        @test occursin("icon-check", string(lc.accessor(blog)))
    end
end

@testset "wagtail test_templatetags: fragment, classnames, dialog, dropdown, help_block, panel" begin
    cms_block() do
        # TestFragmentTag
        @test ui_render("{% load wagtailadmin_tags %}{% fragment as my_fragment %}<p>Hello, World</p>{% endfragment %}Text coming after:{{ my_fragment }}") ==
              "Text coming after:<p>Hello, World</p>"
        @test ui_render("{% load wagtailadmin_tags %}{% fragment as my_fragment %}<p>Hello, {{ name }}</p>{% endfragment %}Text coming after:{{ my_fragment }}",
                        Dict("name" => "jonathan wells")) == "Text coming after:<p>Hello, jonathan wells</p>"
        @test Juango.render(Juango.Template("{% load wagtailadmin_tags %}{% fragment stripped as f %}\n  <p>x</p>  \n{% endfragment %}[{{ f }}]"),
                            Dict{String,Any}()) |> x -> occursin("[<p>x</p>]", string(x))
        @test_throws Juango.TemplateSyntaxError Juango.Template("{% load wagtailadmin_tags %}{% fragment %}x{% endfragment %}")
        # TestClassnamesTag
        @test ui_render("{% load wagtailadmin_tags %}<p class=\"{% classnames 'w-header' classname 'w-header--hasform' %}\">Hello!</p>",
                        Dict("classname" => "  w-header--merged ")) == "<p class=\"w-header w-header--merged w-header--hasform\">Hello!</p>"
        @test ui_render("{% load wagtailadmin_tags %}<p class=\"{% classnames 'w-header' classname %}\">x</p>", Dict("classname" => "")) == "<p class=\"w-header\">x</p>"
        # TestDialogTag
        html = ui_render("{% load wagtailadmin_tags %}{% dialog id=\"my-dialog\" title=\"Dialog title\" subtitle=\"Sub\" icon_name=\"doc-full\" %}<p>Content</p>{% enddialog %}")
        @test occursin("id=\"my-dialog\"", html) && occursin("<span id=\"title-text-my-dialog\">Dialog title</span>", html) &&
              occursin("<p class=\"w-dialog__subtitle w-help-text\" id=\"subtitle-my-dialog\">Sub</p>", html) && occursin("<p>Content</p>", html) &&
              occursin("icon-doc-full", html) && occursin("data-controller=\"w-teleport\"", html)
        html = ui_render("{% load wagtailadmin_tags %}{% dialog id=\"d\" title=\"T\" message_status=\"warning\" message_heading=\"Careful\" %}x{% enddialog %}")
        @test occursin("w-dialog--message", html) && occursin("w-dialog__message--warning", html) && occursin("icon-warning", html) && occursin("Careful", html)
        @test_throws ArgumentError ui_render("{% load wagtailadmin_tags %}{% dialog id=\"d\" %}x{% enddialog %}")
        @test_throws ArgumentError ui_render("{% load wagtailadmin_tags %}{% dialog title=\"t\" %}x{% enddialog %}")
        @test ui_render("{% load wagtailadmin_tags %}{% dialog_toggle dialog_id=\"d\" classname=\"button\" text=\"Open\" %}") ==
              "<button type=\"button\" class=\"button\" data-a11y-dialog-show=\"d\">Open</button>"
        # TestDropdownTag
        html = ui_render("{% load wagtailadmin_tags %}{% dropdown toggle_icon=\"arrow-down\" toggle_label=\"Actions\" toggle_aria_label=\"Action\" %}<a href=\"/\">Link</a>{% enddropdown %}")
        @test occursin("data-controller=\"w-dropdown\"", html) && occursin("class=\"w-dropdown\"", html) && occursin("aria-label=\"Action\"", html) &&
              occursin("icon-arrow-down", html) && occursin("<div data-w-dropdown-target=\"content\" class=\"w-dropdown__content\" hidden><a href=\"/\">Link</a></div>", html)
        html = ui_render("{% load wagtailadmin_tags %}{% fragment as b %}<a class=\"button\" href=\"/save\">Save</a>{% endfragment %}{% dropdown_button button=b toggle_icon=\"arrow-up\" %}<button>Publish</button>{% enddropdown_button %}")
        @test occursin("<div class=\"w-dropdown-button\"><a class=\"button\" href=\"/save\">Save</a>", html) && occursin("More actions", html) &&
              occursin("w-dropdown--dropdown-button", html) && occursin("<button>Publish</button>", html)
        # (assigned to a variable)
        @test ui_render("{% load wagtailadmin_tags %}{% help_block status=\"info\" as hb %}Some help{% endhelp_block %}<div>{{ hb }}</div>") |>
              h -> occursin("<div><div class=\"help-block help-info\">", h) && occursin("Some help", h)
        html = ui_render("{% load wagtailadmin_tags %}{% panel id=\"p1\" heading=\"Details\" attrs=a %}<p>In</p>{% endpanel %}", Dict("a" => Dict("data-x" => "1")))
        @test occursin("<section class=\"w-panel\" id=\"p1-section\" aria-labelledby=\"p1-heading\" data-x=\"1\" data-panel>", html) &&
              occursin("<span data-panel-heading-text>Details</span>", html) && occursin("<div id=\"p1-content\" class=\"w-panel__content\"><p>In</p></div>", html)
    end
end
