# InlinePanel: a page's child objects (ParentalKey) edited in the page's form, with Wagtail's own tests ported
# (wagtail/admin/tests/test_edit_handlers.py: TestInlinePanel, TestNonOrderableInlinePanel; admin/tests/pages/
# test_create_page.py, test_edit_page.py and test_preview.py: their InlinePanel and ParentalManyToManyField tests).
# Wagtail's markup (w-field classes, Stimulus controllers, its InlinePanel JS class), its comparisons
# (TestInlinePanelGetComparison: JuangoCMS has no revision comparison yet), its panel checks
# (TestInlinePanelRelatedModelPanelConfigChecks: panels are functions here, not class attributes), test_forms.py's
# get_field_updates_for_resave (its autosave JSON is tested by test_post_edit_with_json_response), tags on child models
# (TestInlinePanelWithTags: no ClusterTaggableManager) and documents (no document chooser) are left out.
# julia --project=test lib/JuangoCMS/test/cms_inline.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsInlineTests
using Juango, JuangoCMS
# (Wagtail's FormPage and FormField: JuangoCMS has no forms module, so a page with the form fields as child objects)
@model struct InlineFormPage <: Page
    to_address = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_inlineformpage")
end
@model struct InlineFormField <: Orderable
    page = ParentalKey(InlineFormPage; related_name = :form_fields, on_delete = :CASCADE)
    clean_name = CharField(max_length = 255, blank = true, default = "")
    label = CharField(max_length = 255, help_text = "The label of the form field")
    field_type = CharField(max_length = 16, choices = [("singleline", "Single line text"), ("multiline", "Multi-line text"), ("email", "Email")])
    required = BooleanField(default = true)
    choices = TextField(blank = true)
    default_value = TextField(blank = true)
    help_text = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_inlineformfield")
end
JuangoCMS.content_panels(::Type{InlineFormPage}) = Panel[TitleFieldPanel(:title), InlinePanel(:form_fields; label = "Form fields"),
                                                         FieldPanel(:to_address)]

@model struct PromotionalPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_promotionalpage")
end
JuangoCMS.content_panels(::Type{PromotionalPage}) = Panel[TitleFieldPanel(:title),
                                                          InlinePanel(:advert_placements; heading = "Adverts", label = "advert", min_num = 1)]

@model struct InlineStreamPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_inlinestreampage")
end
@model struct InlineStreamPageSection <: Orderable
    page = ParentalKey(InlineStreamPage; related_name = :sections, on_delete = :CASCADE)
    body = StreamField([:text => CharBlock(), :rich_text => RichTextBlock(), :image => ImageChooserBlock()])
    Meta(app_label = "cmstests", table = "cmstests_inlinestreampagesection")
end
JuangoCMS.model_panels(::Type{InlineStreamPageSection}) = Any[:body]
JuangoCMS.content_panels(::Type{InlineStreamPage}) = Panel[TitleFieldPanel(:title; classname = "title"), InlinePanel(:sections)]

@model struct PersonPage <: Page
    first_name = CharField(max_length = 255, verbose_name = "First Name")
    last_name = CharField(max_length = 255, verbose_name = "Last Name")
    Meta(app_label = "cmstests", table = "cmstests_personpage", verbose_name = "person", verbose_name_plural = "persons")
end
# (without its tags: JuangoCMS has no ClusterTaggableManager)
@model struct PersonAddress <: Orderable
    address = CharField(max_length = 255, verbose_name = "Address")
    person = ParentalKey(PersonPage; related_name = :addresses, verbose_name = "Person", on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_personaddress", verbose_name = "address", verbose_name_plural = "addresses")
end
@model struct PersonSocialLink
    url = URLField()
    kind = CharField(max_length = 30, choices = [("twitter", "Twitter"), ("facebook", "Facebook")])
    person = ParentalKey(PersonPage; related_name = :social_links, verbose_name = "Person", on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_personsociallink", verbose_name = "social link", verbose_name_plural = "social links")
end
JuangoCMS.model_panels(::Type{PersonAddress}) = Any[:address]
JuangoCMS.model_panels(::Type{PersonSocialLink}) = Any[:url, :kind]
# (Wagtail's are strings naming the relations, which it makes InlinePanels)
JuangoCMS.content_panels(::Type{PersonPage}) = Panel[TitleFieldPanel(:title),
                                                     MultiFieldPanel([FieldPanel(:first_name), FieldPanel(:last_name)]; heading = "Person"),
                                                     InlinePanel(:addresses), InlinePanel(:social_links)]

# (Wagtail's demosite HomePage, its carousel items and related links; the links without documents)
@model struct DemoHomePage <: Page
    body = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_demohomepage")
end
@model struct DemoHomePageCarouselItem <: Orderable
    page = ParentalKey(DemoHomePage; related_name = :carousel_items, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    embed_url = URLField(blank = true, verbose_name = "Embed URL")
    caption = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_demohomepagecarouselitem")
end
@model struct DemoHomePageRelatedLink <: Orderable
    page = ParentalKey(DemoHomePage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(app_label = "cmstests", table = "cmstests_demohomepagerelatedlink")
end
function Juango.clean(l::DemoHomePageRelatedLink)
    l.link_page_id === nothing && isempty(something(l.link_external, "")) &&
        throw(ValidationError("You must provide a related page, related document or an external URL"))
    nothing
end
JuangoCMS.content_panels(::Type{DemoHomePage}) = Panel[TitleFieldPanel(:title), FieldPanel(:body),
                                                       InlinePanel(:carousel_items; label = "carousel item"),
                                                       InlinePanel(:related_links; label = "related link")]
end # module CmsInlineTests
const IL = CmsInlineTests

redirect_stdout(devnull) do
    pages = Any[IL.InlineFormPage, IL.PromotionalPage, IL.InlineStreamPage, IL.PersonPage, IL.DemoHomePage]
    ms = Any[pages..., IL.InlineFormField, IL.InlineStreamPageSection, IL.PersonAddress, IL.PersonSocialLink,
             IL.DemoHomePageCarouselItem, IL.DemoHomePageRelatedLink]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, pages)
end

il_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
il_login() = (c = Client(); cms_login(c); c)
"Wagtail's `inline_formset(items; initial, min, max)`: a formset's rows (each with ORDER and DELETE) and management form, for `il_form_data`."
function il_formset(items; initial = 0, min = 0, max = 1000)
    d = Dict{String,Any}("$(i - 1)" => merge(Dict{String,Any}("ORDER" => string(i - 1), "DELETE" => ""), Dict{String,Any}(string(k) => v for (k, v) in it))
                         for (i, it) in enumerate(items))
    merge!(d, Dict{String,Any}("TOTAL_FORMS" => string(length(items)), "INITIAL_FORMS" => string(initial),
                               "MIN_NUM_FORMS" => string(min), "MAX_NUM_FORMS" => string(max)))
end
"Wagtail's `nested_form_data`: nested dicts flattened to POST data, keys joined with \"-\"."
function il_form_data(d::AbstractDict, prefix = "", out = Dict{String,Any}())
    for (k, v) in d
        key = isempty(prefix) ? string(k) : prefix * "-" * string(k)
        if v isa AbstractDict
            il_form_data(v, key, out)
        else
            out[key] = v isa AbstractVector ? String[string(x) for x in v] : string(v)
        end
    end
    out
end
"An EventPage's empty formsets, as Wagtail's tests post them (with `head_counts`, a relation JuangoCMS's EventPage hasn't)."
const IL_EVENT_FORMSETS = Dict{String,Any}("$n-$k" => "0" for n in ("carousel_items", "speakers", "related_links", "head_counts")
                                           for k in ("TOTAL_FORMS", "INITIAL_FORMS", "MIN_NUM_FORMS", "MAX_NUM_FORMS"))
"The tags `<tag ...>` in the HTML, as their attributes."
function il_tags(html, tag)
    out = Dict{String,String}[]
    for m in eachmatch(Regex("<" * tag * "\\b([^>]*)>"), html)
        a = Dict{String,String}()
        for am in eachmatch(r"([\w:-]+)(?:=\"([^\"]*)\")?", m.captures[1])
            a[am.captures[1]] = something(am.captures[2], "")
        end
        push!(out, a)
    end
    out
end
"How many `<tag>`s have these attributes (others allowed: Wagtail's `assertTagInHTML(...; allow_extra_attrs = True)`)."
il_tag_count(html, tag, attrs::AbstractDict) = count(t -> all(get(t, k, nothing) == v for (k, v) in attrs), il_tags(html, tag))
il_count(html, s) = length(findall(s, html))
"The HTML without its `<template>`s (nested ones too): what the editor shows."
function il_strip_templates(html)
    out = IOBuffer(); depth = 0; i = 1
    while i <= lastindex(html)
        if startswith(SubString(html, i), "<template")
            depth += 1; i = nextind(html, i)
        elseif startswith(SubString(html, i), "</template>")
            depth -= 1; i += length("</template>")
        else
            depth == 0 && print(out, html[i])
            i = nextind(html, i)
        end
    end
    String(take!(out))
end

# --- test_edit_handlers.py --------------------------------------------------------------------------------------------

@testset "wagtail test_edit_handlers: TestInlinePanel, TestNonOrderableInlinePanel" begin
    cms_block() do
        event_page = get(objects(CT.EventPage); slug = "christmas")
        # test_render
        speaker_object_list = ObjectList([InlinePanel(:speakers; label = "speaker", classname = "classname-for-speakers")])
        form = page_form(CT.EventPage; instance = event_page, handler = speaker_object_list)
        @test form isa ClusterForm && collect(keys(form.formsets)) == ["speakers"]
        result = render_panel(speaker_object_list, form; instance = event_page)
        @test occursin("<label for=\"id_speakers-0-first_name\">", result)
        @test occursin("value=\"Father\"", result)
        @test occursin("<label for=\"id_speakers-0-last_name\">", result)
        @test occursin("<label for=\"id_speakers-0-image\">", result)
        # ("Choose an image": a ForeignKey to an image is a select in JuangoCMS's page forms, not a chooser)
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-id", "name" => "speakers-0-id", "type" => "hidden")) == 1
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-DELETE", "name" => "speakers-0-DELETE", "type" => "hidden")) == 1
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-ORDER", "name" => "speakers-0-ORDER", "type" => "hidden")) == 1
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-TOTAL_FORMS", "name" => "speakers-TOTAL_FORMS", "type" => "hidden")) == 1
        # (Wagtail's "new InlinePanel(" initialiser: JuangoCMS's editor script finds the panel by its data-inline-panel)
        @test occursin("data-inline-panel data-formset-prefix=\"speakers\"", result)
        @test occursin("data-contentpath-disabled", result)
        @test occursin("classname-for-speakers", result)     # (Wagtail's `attrs` option isn't in JuangoCMS: its classname instead)
        @test occursin("data-inline-panel-child-move-up", result) && occursin("data-inline-panel-child-move-down", result)
        # (data-inline-panel-child-drag: JuangoCMS's editor has no dragging)

        # test_render_with_panel_overrides
        speaker_object_list = ObjectList([InlinePanel(:speakers; label = "speaker",
                                                      panels = [FieldPanel(:first_name; widget = Juango.Textarea()), FieldPanel(:image)])])
        speaker_inline_panel = speaker_object_list.children[1]
        form = page_form(CT.EventPage; instance = event_page, handler = speaker_object_list)
        @test collect(keys(form.formsets)) == ["speakers"]
        result = render_panel(speaker_inline_panel, form; instance = event_page)
        @test occursin("<label for=\"id_speakers-0-first_name\">", result)
        @test occursin("Father</textarea>", result)
        @test !occursin("<label for=\"id_speakers-0-last_name\">", result)
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-last_name")) == 0      # (#338: no stray last_name input)
        @test occursin("<label for=\"id_speakers-0-image\">", result)
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-id", "name" => "speakers-0-id", "type" => "hidden")) == 1
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-DELETE", "name" => "speakers-0-DELETE", "type" => "hidden")) == 1
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-0-ORDER", "name" => "speakers-0-ORDER", "type" => "hidden")) == 1
        @test il_tag_count(result, "input", Dict("id" => "id_speakers-TOTAL_FORMS", "name" => "speakers-TOTAL_FORMS", "type" => "hidden")) == 1

        # test_no_thousand_separators_in_js (the editor's script reads the maximum from data-max-forms)
        override_settings(; USE_THOUSAND_SEPARATOR = true) do
            form = page_form(CT.EventPage; instance = event_page, handler = speaker_object_list)
            @test occursin("data-max-forms=\"1000\"", render_panel(speaker_inline_panel, form; instance = event_page))
        end

        # test_invalid_inlinepanel_declaration
        @test_throws MethodError InlinePanel(; label = "speaker")
        @test_throws MethodError InlinePanel(CT.EventPage, "speakers"; label = "speaker", bacon = "chunky")

        # test_get_heading_and_label_from_field
        panel = InlinePanel(:social_links)
        @test panel.heading == "Social links"
        @test JuangoCMS.inline_label(panel, JuangoCMS.inline_relation(IL.PersonPage, panel)) == "social link"

        # test_inline_panel_order_with_min_num
        speaker_object_list = ObjectList([InlinePanel(:speakers; label = "speaker", min_num = 2)])
        form = page_form(CT.EventPage; instance = event_page, handler = speaker_object_list)
        result = render_panel(speaker_object_list, form; instance = event_page)
        rows = form.formsets["speakers"].forms
        @test length(rows) == 2
        for (index, row) in enumerate(rows)
            @test il_tag_count(result, "input", Dict("name" => row.form.prefix * "-ORDER", "value" => string(index))) == 1
        end
    end
    cms_block() do
        # TestNonOrderableInlinePanel.test_render
        social_link_object_list = ObjectList([InlinePanel(:social_links; label = "social link")])
        person_page = IL.PersonPage()
        form = page_form(IL.PersonPage; instance = person_page, handler = social_link_object_list)
        result = render_panel(social_link_object_list, form; instance = person_page)
        @test !occursin("id=\"id_social_links-__prefix__-ORDER\"", result)
        @test !occursin("data-inline-panel-child-move-up", result)
    end
end

# --- test_create_page.py ----------------------------------------------------------------------------------------------

@testset "wagtail test_create_page: inline panels" begin
    cms_block() do
        c = il_login()
        root = page_at("/home/")
        rows = [Dict("label" => "some field", "help_text" => "", "required" => "required", "field_type" => "singleline",
                     "choices" => "", "default_value" => ""),
                Dict("label" => "", "help_text" => "haven't decided on a label yet", "required" => "required",
                     "field_type" => "singleline", "choices" => "", "default_value" => "")]
        url = il_url("add"; app = "cmstests", model = "inlineformpage", parent_page_id = root.id)
        # test_can_create_form_page_with_blank_fields_in_inline_children
        r = post(c, url, il_form_data(Dict("title" => "Form page", "slug" => "form-page", "form_fields" => il_formset(rows))))
        page = specific(get(filter(objects(Page); path__startswith = root.path); slug = "form-page"))
        @test assert_redirects(r, il_url("edit"; page_id = page.id))
        @test count(page.form_fields) == 2
        @test !page.live
        # test_cannot_publish_form_page_with_blank_fields_in_inline_children
        r = post(c, url, il_form_data(Dict("title" => "Form page", "slug" => "form-page-2", "form_fields" => il_formset(rows),
                                           "action-publish" => "Publish")))
        @test r.status == 200
        @test occursin("This field is required.", text(r))

        url = il_url("add"; app = "cmstests", model = "promotionalpage", parent_page_id = root.id)
        # test_can_create_page_with_less_than_min_inline_panels
        r = post(c, url, il_form_data(Dict("title" => "Promotional page", "slug" => "promotional-page", "advert_placements" => il_formset([]))))
        page = specific(get(filter(objects(Page); path__startswith = root.path); slug = "promotional-page"))
        @test assert_redirects(r, il_url("edit"; page_id = page.id))
        @test count(page.advert_placements) == 0
        @test !page.live
        # test_cannot_publish_page_with_less_than_min_inline_panels
        r = post(c, url, il_form_data(Dict("title" => "Promotional page", "slug" => "promotional-page-2", "advert_placements" => il_formset([]),
                                           "action-publish" => "Publish")))
        @test r.status == 200
        @test occursin("Please submit at least 1 form.", text(r))
        # test_can_publish_page_with_enough_inline_panels
        advert = create(CT.Advert; text = "Red Bull gives you wings")
        r = post(c, url, il_form_data(Dict("title" => "Promotional page", "slug" => "promotional-page-3",
                                           "advert_placements" => il_formset([Dict("advert" => advert.id, "colour" => "red")]),
                                           "action-publish" => "Publish")))
        @test assert_redirects(r, il_url("explore"; parent_page_id = root.id))
    end
    # (TestInlinePanelMedia: JuangoCMS's editor script is on every editor page; widgets bring no media of their own)
    cms_block() do
        # TestInlineStreamField.test_inline_streamfield
        homepage = get(objects(Page); id = 2)
        c = il_login()
        r = get(c, il_url("add"; app = "cmstests", model = "inlinestreampage", parent_page_id = homepage.id))
        @test r.status == 200
        # (the stream of a child the editor adds: its blocks' templates, with the child's prefix to fill in)
        @test occursin("data-prefix=\"sections-__prefix__-body\"", text(r))
        @test occursin("data-child-template=\"rich_text\"", text(r))
        # (and one added and saved: the stream inside the child is read back)
        url = il_url("add"; app = "cmstests", model = "inlinestreampage", parent_page_id = homepage.id)
        data = il_form_data(Dict("title" => "Stream inline", "slug" => "stream-inline", "action-publish" => "Publish",
                                 "sections" => il_formset([Dict("body-count" => "1", "body-0-type" => "text", "body-0-deleted" => "",
                                                                "body-0-order" => "0", "body-0-value" => "hello world")])))
        r = post(c, url, data)
        @test r.status == 302
        page = get(objects(IL.InlineStreamPage); slug = "stream-inline")
        @test first(page.sections).body[1].value == "hello world"
    end
    cms_block() do
        root = get(objects(Page); id = 2)
        c = il_login()
        # TestNonOrderableInlinePanel.test_create
        data = Dict("title" => "Mr Benn", "slug" => "mr-benn", "first_name" => "William", "last_name" => "Benn",
                    "addresses-TOTAL_FORMS" => "0", "addresses-INITIAL_FORMS" => "0", "addresses-MIN_NUM_FORMS" => "0", "addresses-MAX_NUM_FORMS" => "1000",
                    "action-publish" => "Publish",
                    "comments-TOTAL_FORMS" => "0", "comments-INITIAL_FORMS" => "0", "comments-MIN_NUM_FORMS" => "0", "comments-MAX_NUM_FORMS" => "1000",
                    "social_links-TOTAL_FORMS" => "1", "social_links-INITIAL_FORMS" => "0", "social_links-MIN_NUM_FORMS" => "0",
                    "social_links-MAX_NUM_FORMS" => "1000", "social_links-0-url" => "https://twitter.com/mrbenn", "social_links-0-kind" => "twitter")
        r = post(c, il_url("add"; app = "cmstests", model = "personpage", parent_page_id = root.id), data)
        @test assert_redirects(r, il_url("explore"; parent_page_id = root.id))
        new_page = get(objects(IL.PersonPage); slug = "mr-benn")
        @test count(new_page.social_links) == 1
    end
    cms_block() do
        # TestInlinePanelNonFieldErrors.test_create (Wagtail's demosite fixture: only its home page's type is needed)
        root = get(objects(Page); id = 2)
        c = il_login()
        data = Dict("title" => "Issue 3890 test", "slug" => "issue-3890-test",
                    "related_links-TOTAL_FORMS" => "1", "related_links-INITIAL_FORMS" => "0", "related_links-MIN_NUM_FORMS" => "0",
                    "related_links-MAX_NUM_FORMS" => "1000", "related_links-0-id" => "0", "related_links-0-ORDER" => "1",
                    "related_links-0-link_page" => "", "related_links-0-link_document" => "", "related_links-0-link_external" => "",
                    "carousel_items-INITIAL_FORMS" => "0", "carousel_items-MAX_NUM_FORMS" => "1000", "carousel_items-TOTAL_FORMS" => "0",
                    "action-publish" => "Publish",
                    "comments-TOTAL_FORMS" => "0", "comments-INITIAL_FORMS" => "0", "comments-MIN_NUM_FORMS" => "0", "comments-MAX_NUM_FORMS" => "1000")
        r = post(c, il_url("add"; app = "cmstests", model = "demohomepage", parent_page_id = root.id), data)
        @test r.status == 200
        @test any(m -> occursin("The page could not be created due to validation errors", string(m)), r.context["messages"])
        @test il_count(text(r), "You must provide a related page, related document or an external URL") == 1
        # (the tab with the error is marked)
        @test occursin("class=\"tab-link active errors\"", text(r))
    end
end

# --- test_edit_page.py ------------------------------------------------------------------------------------------------

"Wagtail's TestPageEdit/TestPageEditReordering setUp: an event page under the homepage."
function il_event_page(; kw...)
    root = get(objects(Page); id = 2)
    add_child!(root, CT.EventPage(; title = "Event page", slug = "event-page", location = "the moon", audience = "public", cost = "free",
                                  date_from = Date(2001, 1, 1), kw...))
end

@testset "wagtail test_edit_page: TestPageEdit (inline panels), TestPageEditReordering" begin
    cms_block() do
        c = il_login()
        event_page = il_event_page()
        # TestPageEdit.test_page_edit
        r = get(c, il_url("edit"; page_id = event_page.id))
        @test r.status == 200
        @test occursin("Who this event is for", text(r))                       # (help text defined on FieldPanel)
        @test occursin("<label for=\"id_speakers-__prefix__-last_name\">", text(r))   # (InlinePanel labels/headings/help text)
        @test occursin("Add speaker", text(r))
        @test occursin("Put the keynote speaker first", text(r))
        @test occursin("For SEO nerds only", text(r))                          # (MultiFieldPanel help text)
    end
    il_order(r) = [m.captures[1] for m in eachmatch(r"name=\"carousel_items-\d+-caption\"[^>]*?value=\"([^\"]*)\"", il_strip_templates(text(r)))]
    function il_reordering_setup()
        event_page = CT.EventPage(; title = "Event page", slug = "event-page", location = "the moon", audience = "public", cost = "free",
                                  date_from = Date(2001, 1, 1))
        event_page.carousel_items = [CT.EventPageCarouselItem(; caption = "1234567", sort_order = 1),
                                     CT.EventPageCarouselItem(; caption = "7654321", sort_order = 2),
                                     CT.EventPageCarouselItem(; caption = "abcdefg", sort_order = 3)]
        add_child!(get(objects(Page); id = 2), event_page)
    end
    function il_reorder_data(event_page, title)
        items = collect(event_page.carousel_items)
        Dict("title" => title, "slug" => "event-page", "date_from" => "01/01/2014", "cost" => "\$10", "audience" => "public", "location" => "somewhere",
             "related_links-INITIAL_FORMS" => "0", "related_links-MAX_NUM_FORMS" => "1000", "related_links-TOTAL_FORMS" => "0",
             "speakers-INITIAL_FORMS" => "0", "speakers-MAX_NUM_FORMS" => "1000", "speakers-TOTAL_FORMS" => "0",
             "head_counts-INITIAL_FORMS" => "0", "head_counts-MAX_NUM_FORMS" => "1000", "head_counts-TOTAL_FORMS" => "0",
             "carousel_items-INITIAL_FORMS" => "3", "carousel_items-MAX_NUM_FORMS" => "1000", "carousel_items-TOTAL_FORMS" => "3",
             "carousel_items-0-id" => string(items[1].id), "carousel_items-0-caption" => items[1].caption, "carousel_items-0-ORDER" => "2",
             "carousel_items-1-id" => string(items[2].id), "carousel_items-1-caption" => items[2].caption, "carousel_items-1-ORDER" => "3",
             "carousel_items-2-id" => string(items[3].id), "carousel_items-2-caption" => items[3].caption, "carousel_items-2-ORDER" => "1")
    end
    cms_block() do
        c = il_login()
        event_page = il_reordering_setup()
        # test_order
        r = get(c, il_url("edit"; page_id = event_page.id))
        @test r.status == 200
        @test il_order(r) == ["1234567", "7654321", "abcdefg"]
        # test_reorder
        r = post(c, il_url("edit"; page_id = event_page.id), il_reorder_data(event_page, "Event page"))
        @test assert_redirects(r, il_url("edit"; page_id = event_page.id))
        r = get(c, il_url("edit"; page_id = event_page.id))
        @test r.status == 200
        @test il_order(r) == ["abcdefg", "1234567", "7654321"]
    end
    cms_block() do
        c = il_login()
        event_page = il_reordering_setup()
        # test_reorder_with_validation_error
        r = post(c, il_url("edit"; page_id = event_page.id), il_reorder_data(event_page, ""))
        @test r.status == 200
        @test il_order(r) == ["abcdefg", "1234567", "7654321"]
    end
end

@testset "wagtail test_edit_page: TestChildRelationsOnSuperclass" begin
    function il_superclass_setup()
        root = get(objects(Page); id = 2)
        advert = get(objects(CT.Advert); id = 1)
        index = CT.StandardIndex(; title = "My lovely index", slug = "my-lovely-index", advert_placements = [CT.AdvertPlacement(; advert = advert)])
        root, add_child!(root, index)
    end
    cms_block() do
        root, index_page = il_superclass_setup()
        c = il_login()
        # test_get_create_form
        r = get(c, il_url("add"; app = "cmstests", model = "standardindex", parent_page_id = root.id))
        @test r.status == 200
        @test occursin("Adverts", text(r))
        @test occursin("id_advert_placements-TOTAL_FORMS", text(r))
        @test occursin("Add advert", text(r))
        # test_post_create_form
        r = post(c, il_url("add"; app = "cmstests", model = "standardindex", parent_page_id = root.id),
                 Dict("title" => "New index!", "slug" => "new-index", "advert_placements-TOTAL_FORMS" => "1",
                      "advert_placements-INITIAL_FORMS" => "0", "advert_placements-MAX_NUM_FORMS" => "1000",
                      "advert_placements-0-advert" => "1", "advert_placements-0-colour" => "yellow", "advert_placements-0-id" => ""))
        page = specific(get(filter(objects(Page); path__startswith = root.path); slug = "new-index"))
        @test assert_redirects(r, il_url("edit"; page_id = page.id))
        @test count(page.advert_placements) == 1
        @test first(page.advert_placements).advert.text == "test_advert"
        # test_post_create_form_with_validation_error_in_formset
        r = post(c, il_url("add"; app = "cmstests", model = "standardindex", parent_page_id = root.id),
                 Dict("title" => "New index!", "slug" => "new-index-2", "advert_placements-TOTAL_FORMS" => "1",
                      "advert_placements-INITIAL_FORMS" => "0", "advert_placements-MAX_NUM_FORMS" => "1000",
                      "advert_placements-0-advert" => "1", "advert_placements-0-colour" => "", "advert_placements-0-id" => "",
                      "action-publish" => "Publish"))
        @test r.status == 200
        @test occursin("This field is required.", text(r))
        @test r.context["has_unsaved_changes"] === true             # (Wagtail's data-w-unsaved-force-value="true")
        # test_get_edit_form
        r = get(c, il_url("edit"; page_id = index_page.id))
        @test r.status == 200
        @test occursin("Adverts", text(r))
        @test occursin("id_advert_placements-TOTAL_FORMS", text(r))
        # (the advert chosen: a snippet chooser's hidden input once Advert is registered as a snippet, as in Wagtail's
        # test app, which cms_snippets*.jl do in this process; else a select's chosen option)
        @test occursin(r"<select name=\"advert_placements-0-advert\" id=\"id_advert_placements-0-advert\"[^>]*>.*?<option value=\"1\" selected>test_advert</option>", text(r)) ||
              occursin(r"<input type=\"hidden\" name=\"advert_placements-0-advert\"[^>]*value=\"1\">", text(r))
        @test occursin("Add advert", text(r))
    end
    cms_block() do
        root, index_page = il_superclass_setup()
        c = il_login()
        # test_post_edit_form
        r = post(c, il_url("edit"; page_id = index_page.id),
                 Dict("title" => "My lovely index", "slug" => "my-lovely-index", "advert_placements-TOTAL_FORMS" => "2",
                      "advert_placements-INITIAL_FORMS" => "1", "advert_placements-MAX_NUM_FORMS" => "1000",
                      "advert_placements-0-advert" => "1", "advert_placements-0-colour" => "yellow",
                      "advert_placements-0-id" => string(first(index_page.advert_placements).id),
                      "advert_placements-1-advert" => "1", "advert_placements-1-colour" => "purple", "advert_placements-1-id" => "",
                      "action-publish" => "Publish"))
        @test assert_redirects(r, il_url("explore"; parent_page_id = root.id))
        page = specific(get(objects(Page); id = index_page.id))
        @test count(page.advert_placements) == 2
        @test collect(page.advert_placements)[1].advert.text == "test_advert"
        @test collect(page.advert_placements)[2].advert.text == "test_advert"
        # test_post_edit_form_with_validation_error_in_formset
        r = post(c, il_url("edit"; page_id = index_page.id),
                 Dict("title" => "My lovely index", "slug" => "my-lovely-index", "advert_placements-TOTAL_FORMS" => "1",
                      "advert_placements-INITIAL_FORMS" => "1", "advert_placements-MAX_NUM_FORMS" => "1000",
                      "advert_placements-0-advert" => "1", "advert_placements-0-colour" => "",
                      "advert_placements-0-id" => string(first(index_page.advert_placements).id), "action-publish" => "Publish"))
        @test r.status == 200
        @test occursin("This field is required.", text(r))
        @test r.context["has_unsaved_changes"] === true
    end
end

@testset "wagtail test_edit_page: TestParentalM2M" begin
    function il_m2m_data(title, date_from, slug, location, cost, cats; publish = false)
        d = merge(Dict{String,Any}("title" => title, "date_from" => date_from, "slug" => slug, "audience" => "public",
                                   "location" => location, "cost" => cost, "categories" => String[string(x.id) for x in cats]), IL_EVENT_FORMSETS)
        publish && (d["action-publish"] = "Publish")
        d
    end
    cms_block() do
        events_index = page_at("/home/events/")
        c = il_login()
        holiday = create(CT.EventCategory; name = "Holiday")
        beards = create(CT.EventCategory; name = "Men with beards")
        # test_create_and_save
        r = post(c, il_url("add"; app = "cmstests", model = "eventpage", parent_page_id = events_index.id),
                 il_m2m_data("Presidents' Day", "2017-02-20", "presidents-day", "America", "\$1", [holiday, beards]))
        created_page = get(objects(CT.EventPage); url_path = "/home/events/presidents-day/")
        @test assert_redirects(r, il_url("edit"; page_id = created_page.id))
        created_revision = latest_revision_as_object(created_page)
        @test holiday in created_revision.categories
        @test beards in created_revision.categories
        # test_create_and_publish
        r = post(c, il_url("add"; app = "cmstests", model = "eventpage", parent_page_id = events_index.id),
                 il_m2m_data("Presidents' Day", "2017-02-20", "presidents-day-2", "America", "\$1", [holiday, beards]; publish = true))
        @test assert_redirects(r, il_url("explore"; parent_page_id = events_index.id))
        created_page = get(objects(CT.EventPage); url_path = "/home/events/presidents-day-2/")
        @test holiday in created_page.categories
        @test beards in created_page.categories
    end
    cms_block() do
        events_index = page_at("/home/events/")
        christmas_page = page_at("/home/events/christmas/")
        c = il_login()
        holiday = create(CT.EventCategory; name = "Holiday")
        beards = create(CT.EventCategory; name = "Men with beards")
        # test_edit_and_save
        r = post(c, il_url("edit"; page_id = christmas_page.id),
                 il_m2m_data("Christmas", "2017-12-25", "christmas", "The North Pole", "Free", [holiday, beards]))
        @test assert_redirects(r, il_url("edit"; page_id = christmas_page.id))
        updated_page = get(objects(CT.EventPage); id = christmas_page.id)
        created_revision = latest_revision_as_object(updated_page)
        @test holiday in created_revision.categories
        @test beards in created_revision.categories
        @test count(updated_page.categories) == 0                 # (no change to live page record yet)
        # test_edit_and_publish
        r = post(c, il_url("edit"; page_id = christmas_page.id),
                 il_m2m_data("Christmas", "2017-12-25", "christmas", "The North Pole", "Free", [holiday, beards]; publish = true))
        @test assert_redirects(r, il_url("explore"; parent_page_id = events_index.id))
        updated_page = get(objects(CT.EventPage); id = christmas_page.id)
        @test count(updated_page.categories) == 2
        @test holiday in updated_page.categories
        @test beards in updated_page.categories
    end
end

@testset "wagtail test_edit_page: TestNestedInlinePanel, TestPublishUnpublishPublish" begin
    function il_nested_setup()
        christmas_page = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        speaker = first(christmas_page.speakers)
        create(speaker.awards; name = "Beard Of The Year", date_awarded = Date(1997, 12, 25))
        save!(speaker)
        christmas_page, speaker
    end
    cms_block() do
        christmas_page, speaker = il_nested_setup()
        c = il_login()
        # test_get_edit_form
        r = get(c, il_url("edit"; page_id = christmas_page.id))
        @test r.status == 200
        @test il_tag_count(text(r), "input", Dict("type" => "text", "name" => "speakers-0-awards-0-name", "value" => "Beard Of The Year",
                                                 "maxlength" => "255", "id" => "id_speakers-0-awards-0-name")) == 1
        # (no "extra" forms: the nested formset has none either)
        @test il_tag_count(text(r), "input", Dict("type" => "hidden", "name" => "speakers-0-awards-TOTAL_FORMS", "value" => "1",
                                                 "id" => "id_speakers-0-awards-TOTAL_FORMS")) == 1
        @test il_tag_count(text(r), "input", Dict("name" => "speakers-0-awards-1-name")) == 0
        # (the date field: a date input, where Wagtail's is its AdminDatePicker)
        @test il_tag_count(text(r), "input", Dict("name" => "speakers-0-awards-0-date_awarded", "value" => "1997-12-25",
                                                 "id" => "id_speakers-0-awards-0-date_awarded")) == 1
    end
    cms_block() do
        christmas_page, speaker = il_nested_setup()
        events_index = page_at("/home/events/")
        c = il_login()
        # test_post_edit
        data = il_form_data(Dict(
            "title" => "Christmas", "date_from" => "2017-12-25", "date_to" => "2017-12-25", "slug" => "christmas", "audience" => "public",
            "location" => "The North Pole", "cost" => "Free", "carousel_items" => il_formset([]),
            "speakers" => il_formset([Dict("id" => speaker.id, "first_name" => "Jeff", "last_name" => "Christmas",
                                           "awards" => il_formset([Dict("id" => first(speaker.awards).id, "name" => "Beard Of The Century",
                                                                        "date_awarded" => "1997-12-25"),
                                                                   Dict("name" => "Bobsleigh Olympic gold medallist", "date_awarded" => "2018-02-01")];
                                                                  initial = 1))]; initial = 1),
            "related_links" => il_formset([]), "head_counts" => il_formset([]), "action-publish" => "Publish"))
        r = post(c, il_url("edit"; page_id = christmas_page.id), data)
        @test assert_redirects(r, il_url("explore"; parent_page_id = events_index.id))
        new_christmas_page = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        @test first(new_christmas_page.speakers).first_name == "Jeff"
        awards = collect(first(new_christmas_page.speakers).awards)
        @test length(awards) == 2
        @test awards[1].name == "Beard Of The Century"
        @test awards[2].name == "Bobsleigh Olympic gold medallist"
    end
    cms_block() do
        christmas_page, speaker = il_nested_setup()
        c = il_login()
        # test_post_edit_with_json_response
        unpublish!(christmas_page)          # (so that draft changes are applied to the database record)
        data = il_form_data(Dict(
            "title" => "Christmas", "date_from" => "2017-12-25", "date_to" => "2017-12-25", "slug" => "christmas", "audience" => "public",
            "location" => "The North Pole", "cost" => "Free", "carousel_items" => il_formset([]),
            "speakers" => il_formset([Dict("id" => speaker.id, "first_name" => "Jeff", "last_name" => "Christmas",
                                           "awards" => il_formset([Dict("id" => first(speaker.awards).id, "name" => "Beard Of The Century",
                                                                        "date_awarded" => "1997-12-25"),
                                                                   Dict("name" => "Bobsleigh Olympic gold medallist", "date_awarded" => "2018-02-01")];
                                                                  initial = 1))]; initial = 1),
            "related_links" => il_formset([]), "head_counts" => il_formset([])))
        r = post(c, il_url("edit"; page_id = christmas_page.id), data; headers = Dict("Accept" => "application/json"))
        @test r.status == 200
        j = Juango.JSON.parse(text(r))
        @test j["success"] == true && j["pk"] == christmas_page.id
        christmas_page = get(objects(CT.EventPage); id = christmas_page.id)
        @test j["revision_id"] == christmas_page.latest_revision_id
        new_award = only(filter(a -> a.name == "Bobsleigh Olympic gold medallist", collect(first(christmas_page.speakers).awards)))
        @test j["field_updates"] == Dict("speakers-0-awards-INITIAL_FORMS" => "2", "speakers-0-awards-1-id" => string(new_award.id))
    end
    cms_block() do
        # TestPublishUnpublishPublish.test_publish_unpublish_republish_with_inlines
        root = get(objects(Page); id = 2)
        page = add_child!(root, CT.StandardIndex(; title = "Test page for issue 13332", slug = "issue-13332", live = false))
        publish!(save_revision!(page))
        c = il_login()
        advert = create(CT.Advert; text = "Hello World")
        data = Dict("title" => page.title, "slug" => page.slug, "advert_placements-TOTAL_FORMS" => "1", "advert_placements-INITIAL_FORMS" => "0",
                    "advert_placements-MIN_NUM_FORMS" => "0", "advert_placements-MAX_NUM_FORMS" => "1000", "advert_placements-0-id" => "",
                    "advert_placements-0-advert" => string(advert.id), "advert_placements-0-colour" => "Red", "action-publish" => "Publish")
        r = post(c, il_url("edit"; page_id = page.id), data)
        @test assert_redirects(r, il_url("explore"; parent_page_id = root.id))
        page = specific(get(objects(Page); id = page.id))
        @test page.live
        @test collect(values_list(page.advert_placements, :colour; flat = true)) == ["Red"]
        r = post(c, il_url("unpublish"; page_id = page.id))
        @test assert_redirects(r, il_url("explore"; parent_page_id = root.id))
        page = specific(get(objects(Page); id = page.id))
        @test !page.live
        # (advert_placements-0-id empty on purpose: #13332)
        data["advert_placements-INITIAL_FORMS"] = "1"
        r = post(c, il_url("edit"; page_id = page.id), data)
        @test assert_redirects(r, il_url("explore"; parent_page_id = root.id))
        page = specific(get(objects(Page); id = page.id))
        @test page.live
        @test collect(values_list(page.advert_placements, :colour; flat = true)) == ["Red"]
    end
end

# --- test_preview.py --------------------------------------------------------------------------------------------------

@testset "wagtail test_preview: TestPreview (m2m and inline formsets)" begin
    cms_block() do
        parties = create(CT.EventCategory; name = "Parties")
        holidays = create(CT.EventCategory; name = "Holidays")
        create(CT.EventCategory; name = "Meetings")
        home_page = page_at("/home/")
        c = il_login()
        post_data = merge(Dict{String,Any}("title" => "Beach party", "slug" => "beach-party", "body" => "<p>party on wayne</p>",
                                           "date_from" => "2017-08-01", "audience" => "public", "location" => "the beach", "cost" => "six squid",
                                           "categories" => [string(parties.id), string(holidays.id)],
                                           "comments-TOTAL_FORMS" => "0", "comments-INITIAL_FORMS" => "0", "comments-MIN_NUM_FORMS" => "0",
                                           "comments-MAX_NUM_FORMS" => "1000"), IL_EVENT_FORMSETS)
        preview_url = il_url("preview_on_add"; app = "cmstests", model = "eventpage", parent_page_id = home_page.id)
        # test_preview_on_create_with_no_form_data
        r = get(c, preview_url)
        @test r.status == 200 && "cms/admin/pages/preview_error.html" in r.templates
        @test occursin("Preview not available", text(r))
        # test_preview_on_create_with_invalid_data
        r = post(c, preview_url, merge(post_data, Dict{String,Any}("date_from" => "2025-02-31")))
        @test r.status == 200 && Juango.JSON.parse(text(r)) == Dict("is_valid" => false, "is_available" => false)
        r = get(c, preview_url)
        @test r.status == 200 && "cms/admin/pages/preview_error.html" in r.templates
        # test_preview_on_create_with_m2m_field
        r = post(c, preview_url, post_data)
        @test r.status == 200 && Juango.JSON.parse(text(r)) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, preview_url)
        @test r.status == 200
        @test "tests/event_page.html" in r.templates
        @test occursin("Beach party", text(r))
        @test occursin("<li>Parties</li>", text(r))
        # (and the page's child objects in the preview: in memory, nothing saved)
        r = post(c, preview_url, merge(post_data, il_form_data(Dict("speakers" => il_formset([Dict("first_name" => "Father", "last_name" => "Christmas", "awards" => il_formset([]))])))))
        @test Juango.JSON.parse(text(r))["is_valid"] == true
        @test !exists(filter(objects(CT.EventPageSpeaker); first_name = "Father", page__slug = "beach-party"))
    end
end

# --- revisions and the editor: child objects kept in drafts -----------------------------------------------------------

@testset "cms editor: child objects in drafts" begin
    cms_block() do
        c = il_login()
        christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        speaker = first(christmas.speakers)
        base = Dict("title" => "Christmas", "date_from" => "2014-12-25", "slug" => "christmas", "audience" => "public",
                    "location" => "The North Pole", "cost" => "Free", "carousel_items" => il_formset([]), "related_links" => il_formset([]))
        # a draft of a live page: a speaker added and the old one deleted, in the revision only
        data = il_form_data(merge(base, Dict("speakers" => il_formset([Dict("id" => speaker.id, "first_name" => "Father", "last_name" => "Christmas",
                                                                            "DELETE" => "1", "awards" => il_formset([])),
                                                                       Dict("first_name" => "Rudolph", "last_name" => "Reindeer",
                                                                            "awards" => il_formset([]))]; initial = 1))))
        r = post(c, il_url("edit"; page_id = christmas.id), data)
        @test assert_redirects(r, il_url("edit"; page_id = christmas.id))
        @test collect(values_list(get(objects(CT.EventPage); id = christmas.id).speakers, :first_name; flat = true)) == ["Father"]
        draft = latest_revision_as_object(get(objects(CT.EventPage); id = christmas.id))
        @test [s.first_name for s in draft.speakers] == ["Rudolph"]
        # the editor shows the draft's children
        r = get(c, il_url("edit"; page_id = christmas.id))
        @test il_tag_count(il_strip_templates(text(r)), "input", Dict("name" => "speakers-0-first_name", "value" => "Rudolph")) == 1
        @test il_tag_count(il_strip_templates(text(r)), "input", Dict("name" => "speakers-1-first_name")) == 0
        # publishing the draft: Father deleted, Rudolph saved
        publish!(first(page_revisions(christmas)))
        @test collect(values_list(get(objects(CT.EventPage); id = christmas.id).speakers, :first_name; flat = true)) == ["Rudolph"]
        @test !exists(filter(objects(CT.EventPageSpeaker); id = speaker.id))
    end
end
