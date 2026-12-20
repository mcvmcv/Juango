# Panels' options and the client-side panels API (#559): `attrs`, `icon`, "collapsed", HelpPanel's `template`, panels of
# your own adding fields (`get_form_options`), MultipleChooserPanel (with the image and document choosers' multiple
# choice) and what the editor's script reads (`data-w-panel`). Ported from wagtail/admin/tests/test_edit_handlers.py:
# TestPanelAttributes, TestPanelIcons, TestMultipleChooserPanel(GetComparison), TestFieldPanel's get_form_options tests.
# Left out: the telepath adapters (JuangoCMS's panels are server-rendered HTML; the script's API is tested in a browser,
# cms_browser.jl) and FormSubmissionsPanel's icon (it takes none). The default icons are by the heading; a chooser here
# has no icon of its own, so the image icon shows once for feed_image, not twice.
# julia --project=test lib/JuangoCMS/test/cms_panels_ui.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsPanelsUiTests
using Juango, JuangoCMS
# (Wagtail's GalleryPage and GalleryPageImage: a MultipleChooserPanel of images)
@model struct PnGalleryPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_pngallerypage")
end
@model struct PnGalleryImage <: Orderable
    page = ParentalKey(PnGalleryPage; related_name = :gallery_images, on_delete = :CASCADE)
    image = ForeignKey(Image; on_delete = :CASCADE, related_name = "+")
    caption = CharField(max_length = 250, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_pngalleryimage")
end
JuangoCMS.model_panels(::Type{PnGalleryImage}) = Any[:image, :caption]
JuangoCMS.content_panels(::Type{PnGalleryPage}) = Panel[TitleFieldPanel(:title),
    MultipleChooserPanel(:gallery_images; label = "Gallery images", chooser_field_name = :image)]
"A panel of its own: the event's dates, side by side (fields it adds with get_form_options)."
struct PnDateRangePanel <: Panel
    heading::String
end
JuangoCMS.get_form_options(p::PnDateRangePanel) =
    Dict{String,Any}("fields" => [:date_from, :date_to], "widgets" => Dict(:date_to => Juango.TextInput(Dict("class" => "pn-date-to"))))
JuangoCMS.render_panel(p::PnDateRangePanel, form; instance = nothing) =
    "<div class=\"pn-date-range\"><h3>" * p.heading * "</h3>" *
    join(JuangoCMS.render_panel(FieldPanel(n), form; instance) for n in (:date_from, :date_to)) * "</div>"
end # module CmsPanelsUiTests
const PN = CmsPanelsUiTests

redirect_stdout(devnull) do
    ms = Any[PN.PnGalleryPage, PN.PnGalleryImage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); push!(CMS_EXTRA_TYPES, PN.PnGalleryPage)
end

pn_count(s, sub) = length(findall(sub, s))
pn_html(handler, T, instance = nothing) =
    (form = page_form(T; handler = handler, instance = instance, for_user = nothing); (render_panel(handler, form; instance = instance), form))
pn_login() = (c = Client(); cms_login(c); c)
pn_image(title) = create(Image; title = title, file = UploadedFile(title * ".png",
    JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (200, 100, 50, 255))); content_type = "image/png"))

@testset "wagtail test_edit_handlers: TestPanelAttributes" begin
    cms_block() do
        h = TabbedInterface([
            ObjectList([HelpPanel("Double-check event details before submit."; attrs = Dict("data-panel-type" => "help")),
                        FieldPanel(:title; widget = Juango.Textarea()),
                        FieldRowPanel([FieldPanel(:date_from), FieldPanel(:date_to; attrs = Dict("data-panel-type" => "field"))];
                                      attrs = Dict("data-panel-type" => "field-row"))];
                       heading = "Event details", classname = "shiny", attrs = Dict("data-panel-type" => "object-list")),
            ObjectList([InlinePanel(:speakers; label = "speaker", attrs = Dict("data-panel-type" => "inline"))]; heading = "Speakers"),
            ObjectList([MultiFieldPanel([HelpPanel("Double-check cost details before submit."; attrs = Dict("data-panel-type" => "help-cost")),
                                         FieldPanel(:cost),
                                         FieldRowPanel([FieldPanel(:cost),
                                                        FieldPanel(:cost; attrs = Dict("data-panel-type" => "nested-object_list-multi_field-field_row-field"))];
                                                       attrs = Dict("data-panel-type" => "nested-object_list-multi_field-field_row"))];
                                        attrs = Dict("data-panel-type" => "multi-field"))]; heading = "Secret")];
            attrs = Dict("data-panel-type" => "tabs"))
        event = CT.EventPage(; title = "Abergavenny sheepdog trials")
        result, _ = pn_html(h, CT.EventPage, event)
        # (each custom attribute once)
        for v in ("tabs", "multi-field", "nested-object_list-multi_field-field_row", "nested-object_list-multi_field-field_row-field",
                  "help-cost", "inline", "object-list", "field-row", "field", "help")
            @test (v, pn_count(result, "data-panel-type=\"$v\"")) == (v, 1)
        end
        # (true: a bare attribute; false and nothing: none, as Django's widget attrs)
        html, _ = pn_html(ObjectList([FieldPanel(:cost; attrs = Dict("data-on" => true, "data-off" => false))]), CT.EventPage)
        @test occursin(" data-on", html) && !occursin("data-off", html)
    end
end

@testset "wagtail test_edit_handlers: TestPanelIcons" begin
    cms_block() do
        # test_default_fieldpanel_icon: (panel, its icon, the icon rendered, how often)
        cases = [(FieldPanel(:signup_link), "link-external", "link-external", 1),
                 (FieldPanel(:audience), nothing, "placeholder", 0),
                 (FieldPanel(:body), "pilcrow", "pilcrow", 1),
                 (FieldPanel(:feed_image), "image", "image", 1),
                 (FieldPanel(:date_from), "date", "date", 1)]
        h = ObjectList([c[1] for c in cases])
        html, form = pn_html(h, CT.EventPage)
        for (p, expected, rendered, n) in cases
            @test (p.field_name, panel_icon(p, form)) == (p.field_name, expected)
            @test (p.field_name, pn_count(html, "#icon-$rendered\"")) == (p.field_name, n)
        end
        # test_override_fieldpanel_icon
        cases = [(FieldPanel(:signup_link; icon = "cog"), "cog", "link-external"), (FieldPanel(:audience; icon = "check"), "check", "placeholder"),
                 (FieldPanel(:body; icon = "cut"), "cut", "pilcrow"), (FieldPanel(:feed_image; icon = "snippet"), "snippet", "image")]
        html, form = pn_html(ObjectList([c[1] for c in cases]), CT.EventPage)
        for (p, expected, default) in cases
            @test panel_icon(p, form) == expected
            @test occursin("#icon-$expected\"", html) && !occursin("#icon-$default\"", html)
        end
        # test_override_panelgroup_icon
        cases = [(MultiFieldPanel([FieldPanel(:date_from), FieldPanel(:date_to)]; heading = "Dateys", icon = "calendar-alt"), "calendar-alt"),
                 (FieldRowPanel([FieldPanel(:time_from), FieldPanel(:time_to)]; heading = "Timeys", icon = "history"), "history")]
        html, form = pn_html(ObjectList([c[1] for c in cases]), CT.EventPage)
        for (p, expected) in cases
            @test panel_icon(p, form) == expected && occursin("#icon-$expected\"", html)
        end
        # test_override_inlinepanel_icon
        cases = [(InlinePanel(:carousel_items; label = "carousey", icon = "cogs"), "cogs"),
                 (MultipleChooserPanel(:related_links; label = "Linky", chooser_field_name = :link_page, icon = "pick"), "pick")]
        html, form = pn_html(ObjectList([c[1] for c in cases]), CT.EventPage)
        for (p, expected) in cases
            @test panel_icon(p, form) == expected && occursin("#icon-$expected\"", html)
        end
        # (a HelpPanel's, by its heading)
        html, _ = pn_html(ObjectList([HelpPanel("<p>Hi</p>"; heading = "Note", icon = "help")]), CT.EventPage)
        @test occursin("#icon-help\"", html)
    end
end

@testset "panels: \"collapsed\" and the toggles (Wagtail's panel collapsing)" begin
    cms_block() do
        h = ObjectList([MultiFieldPanel([FieldPanel(:date_from), FieldPanel(:date_to)]; heading = "Dates", classname = "collapsed"),
                        MultiFieldPanel([FieldPanel(:cost)]; heading = "Cost"), FieldPanel(:location; classname = "collapsed"),
                        InlinePanel(:speakers; label = "speaker", classname = "collapsed")])
        html, _ = pn_html(h, CT.EventPage)
        @test occursin(r"<fieldset class=\"panel multi-field collapsed\" data-w-panel=\"MultiFieldPanel\"><legend>Dates<button type=\"button\" class=\"panel-toggle\" data-panel-toggle aria-expanded=\"false\"", html)
        @test occursin(r"<legend>Cost<button type=\"button\" class=\"panel-toggle\" data-panel-toggle aria-expanded=\"true\"", html)
        @test occursin(r"class=\"field field-location char collapsed required\"[^>]*>.*?<button type=\"button\" class=\"panel-toggle\" data-panel-toggle aria-expanded=\"false\""s, html)
        @test occursin(r"class=\"panel inline-panel collapsed\"", html)
        # (an error inside opens it: Wagtail expands the panels with errors)
        form = page_form(CT.EventPage; handler = h, data = Dict("title" => "x", "slug" => "x", "date_from" => "nonsense", "speakers-TOTAL_FORMS" => "0",
                                                               "speakers-INITIAL_FORMS" => "0"), for_user = nothing)
        @test !Juango.is_valid(form)
        html = render_panel(h, form)
        @test occursin("<fieldset class=\"panel multi-field \" data-w-panel=\"MultiFieldPanel\"><legend>Dates<button type=\"button\" class=\"panel-toggle\" data-panel-toggle aria-expanded=\"true\"", html)
        @test occursin(r"class=\"field field-location char required error\"", html)
    end
end

@testset "HelpPanel's template" begin
    cms_block() do
        html, _ = pn_html(ObjectList([HelpPanel("<p>Mind the <b>dates</b></p>"; heading = "Careful", classname = "warning",
                                                template = "tests/custom_help_panel.html", attrs = Dict("data-x" => "1"))]), CT.EventPage)
        @test occursin("<aside class=\"my-help-panel warning\" data-x=\"1\"><h4>Careful</h4><p>Mind the <b>dates</b></p></aside>", html)
        html, _ = pn_html(ObjectList([HelpPanel("<p>Plain</p>"; heading = "Note")]), CT.EventPage)
        @test occursin("<div class=\"help-panel \" data-w-panel=\"HelpPanel\"><h3>Note</h3><p>Plain</p></div>", html)
    end
end

@testset "wagtail test_edit_handlers: get_form_options (and panels of your own adding fields)" begin
    cms_block() do
        # TestFieldPanel.test_get_form_options_includes_non_read_only_fields / test_get_form_options_does_not_include_read_only_fields
        @test get_form_options(FieldPanel(:date_from))["fields"] == [:date_from]
        @test !haskey(get_form_options(FieldPanel(:date_from; read_only = true)), "fields")
        ta = Juango.Textarea()
        o = get_form_options(MultiFieldPanel([:title, FieldPanel(:cost; widget = ta), FieldPanel(:location; read_only = true)]))
        @test o["fields"] == [:title, :cost] && collect(keys(o["widgets"])) == [:cost] && o["widgets"][:cost] === ta
        # a panel of its own: its fields are the form's, with its widget, and it renders them
        h = ObjectList([TitleFieldPanel(:title), PN.PnDateRangePanel("When")])
        html, form = pn_html(h, CT.EventPage)
        @test Set(f.name for f in JuangoCMS.plain_form(form).fields) ⊇ Set([:title, :date_from, :date_to])
        @test occursin("<div class=\"pn-date-range\"><h3>When</h3>", html) && occursin("class=\"pn-date-to\"", html) &&
              occursin("name=\"date_from\"", html)
        home = page_at("/home/")
        form = page_form(CT.EventPage; handler = h, parent_page = home, for_user = nothing,
                         data = Dict("title" => "Range", "slug" => "range", "date_from" => "2026-01-02", "date_to" => "2026-01-05"))
        @test Juango.is_valid(form)
        @test JuangoCMS.plain_form(form).cleaned_data[:date_to] == Juango.Date(2026, 1, 5)
    end
end

@testset "wagtail test_edit_handlers: TestMultipleChooserPanel" begin
    cms_block() do
        c = pn_login()
        home = page_at("/home/")
        # test_can_render_panel
        r = get(c, reverse_url("cmsadmin:add"; app = "cmstests", model = "pngallerypage", parent_page_id = home.id))
        @test r.status == 200
        body = text(r)
        @test occursin("name=\"gallery_images-TOTAL_FORMS\"", body)
        @test occursin("data-w-panel=\"MultipleChooserPanel\" data-field-name=\"gallery_images\" data-chooser-field-name=\"image\"", body)
        # test_add_button_preserves_label_case
        for label in ("NASA image", "iPhone image", "gallery image")
            p = MultipleChooserPanel(:gallery_images; chooser_field_name = :image, label = label)
            html, _ = pn_html(ObjectList([p]), PN.PnGalleryPage)
            m = match(r"<button type=\"button\" class=\"button button-small button-secondary chooser__choose-button\" id=\"id_gallery_images-OPEN_MODAL\" data-multiple-chooser-open>(.*?)</button>"s, html)
            @test m !== nothing && replace(m.captures[1], r"<[^>]*>" => "") == "Add $label"
            @test occursin("id=\"id_gallery_images-ADD\" hidden>", html)
        end
        @test_throws UndefKeywordError MultipleChooserPanel(:gallery_images)
        @test_throws ArgumentError MultipleChooserPanel(:gallery_images; chooser_field_name = nothing)
        # (its children are an InlinePanel's: two images chosen, saved with the page)
        a, b = pn_image("Pn A"), pn_image("Pn B")
        r = post(c, reverse_url("cmsadmin:add"; app = "cmstests", model = "pngallerypage", parent_page_id = home.id);
                 data = Dict("title" => "Gallery", "slug" => "gallery", "gallery_images-TOTAL_FORMS" => "2", "gallery_images-INITIAL_FORMS" => "0",
                             "gallery_images-MIN_NUM_FORMS" => "0", "gallery_images-MAX_NUM_FORMS" => "1000",
                             "gallery_images-0-image" => string(a.id), "gallery_images-0-ORDER" => "1",
                             "gallery_images-1-image" => string(b.id), "gallery_images-1-ORDER" => "2", "gallery_images-1-caption" => "Bee"))
        @test r.status == 302
        page = get(objects(PN.PnGalleryPage); slug = "gallery")
        rev = latest_revision_as_object(page)
        @test [(g.image_id, g.caption) for g in rev.gallery_images] == [(a.id, ""), (b.id, "Bee")]
    end
end

@testset "wagtail test_edit_handlers: TestMultipleChooserPanelGetComparison" begin
    cms_block() do
        page = add_child!(page_at("/home/"), PN.PnGalleryPage(; title = "Test page"))
        comps = JuangoCMS.panel_comparisons(edit_handler(PN.PnGalleryPage), PN.PnGalleryPage)
        labels = [JuangoCMS.field_label(comp(page, page)) for comp in comps]
        @test "Gallery images" in labels
    end
end

@testset "the image and document choosers' multiple choice (MultipleChooserPanel's)" begin
    cms_block() do
        c = pn_login()
        a, b = pn_image("Pn multi A"), pn_image("Pn multi B")
        j = Juango.JSON.parse(text(get(c, reverse_url("cmsadmin:image_chooser"); data = Dict("multiple" => "1"))))
        @test occursin("data-multiple-choice-form action=\"$(reverse_url("cmsadmin:image_chosen_multiple"))\"", j["html"])
        @test occursin("<input type=\"checkbox\" name=\"id\" value=\"$(a.id)\" data-multiple-choice", j["html"])
        @test occursin("Confirm selection", j["html"])
        # (without ?multiple: no boxes)
        j = Juango.JSON.parse(text(get(c, reverse_url("cmsadmin:image_chooser"))))
        @test !occursin("data-multiple-choice", j["html"])
        j = Juango.JSON.parse(text(get(c, reverse_url("cmsadmin:image_chosen_multiple") * "?id=$(a.id)&id=$(b.id)")))
        @test j["step"] == "chosen" && sort([r["title"] for r in j["result"]]) == ["Pn multi A", "Pn multi B"]
        d = create(Document; title = "Pn doc", file = UploadedFile("pn.pdf", Vector{UInt8}("%PDF-1.4"); content_type = "application/pdf"))
        j = Juango.JSON.parse(text(get(c, reverse_url("cmsadmin:document_chooser"); data = Dict("multiple" => "1"))))
        @test occursin("<input type=\"checkbox\" name=\"id\" value=\"$(d.id)\" data-multiple-choice", j["html"])
        @test occursin("data-multiple-choice-form action=\"$(reverse_url("cmsadmin:document_chosen_multiple"))\"", j["html"])
    end
end

@testset "the panels in the editor's HTML, for window.wagtail.editHandler" begin
    cms_block() do
        c = pn_login()
        page = get(objects(CT.EventPage); slug = "christmas")
        body = text(get(c, reverse_url("cmsadmin:edit"; page_id = page.id)))
        @test occursin("data-tabs data-w-panel=\"TabbedInterface\"", body)
        @test occursin("data-w-panel=\"ObjectList\"", body)
        @test occursin("data-w-panel=\"FieldPanel\" data-field-name=\"date_from\"", body)
        @test occursin("data-w-panel=\"InlinePanel\" data-field-name=\"speakers\"", body)
        @test occursin("window.wagtail.editHandler", body) && occursin("w-formset:", body)
    end
end
