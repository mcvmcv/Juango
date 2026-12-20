# What JuangoCMS's test files share (cms_pages.jl, cms_blocks.jl): Wagtail's test page types, the cms tables (after
# testing the migrations that make them), Wagtail's test fixture and the helpers. Included once.
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoCMS
using Dates
# (saving doesn't update the reference index unless a test asks, as in Wagtail's TestCase, where on-commit callbacks only
# run in captureOnCommitCallbacks(execute=True), as ri_capture: see cms_references.jl)
JuangoCMS.REFERENCE_INDEX_UPDATE_ON_SAVE[] = false
"Wagtail's `captureOnCommitCallbacks(execute=True)`: saves in `f` update the reference index, when it ends."
function ri_capture(f)
    old = JuangoCMS.REFERENCE_INDEX_UPDATE_ON_SAVE[]
    JuangoCMS.REFERENCE_INDEX_UPDATE_ON_SAVE[] = true
    try
        atomic(f)
    finally
        JuangoCMS.REFERENCE_INDEX_UPDATE_ON_SAVE[] = old
    end
end

# --- Wagtail's test page types (wagtail/test/testapp/models.py) -----------------------------------------------

module CmsTests
using Juango, JuangoCMS
@model struct SimplePage <: Page
    content = TextField()
    Meta(app_label = "cmstests", table = "cmstests_simplepage", template = "tests/simple_page.html",
         page_description = "A simple page description")
end
@model struct EventCategory
    name = CharField(max_length = 255, verbose_name = "Name")
    Meta(app_label = "cmstests", table = "cmstests_eventcategory")
end
Base.show(io::IO, c::EventCategory) = print(io, c.name)
@model struct EventPage <: Page
    date_from = DateField(null = true, verbose_name = "Start date")
    date_to = DateField(null = true, blank = true, verbose_name = "End date", help_text = "Not required if event is on a single day")
    time_from = TimeField(null = true, blank = true, verbose_name = "Start time")
    time_to = TimeField(null = true, blank = true, verbose_name = "End time")
    audience = CharField(max_length = 255, choices = [("public", "Public"), ("private", "Private")])
    location = CharField(max_length = 255)
    body = RichTextField(blank = true)                     # (Wagtail's: rich text)
    cost = CharField(max_length = 255)
    signup_link = URLField(blank = true)
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    categories = ParentalManyToManyField(EventCategory; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_eventpage", template = "tests/event_page.html",
         password_required_template = "tests/event_page_password_required.html")
end
# (Wagtail's EventPageForm, its base_form_class: the event must start before it ends, a non-field error)
JuangoCMS.base_form_class(::Type{EventPage}) = AdminFormClass(; name = "EventPageForm", clean = function (form)
    a, b = get(form.cleaned_data, :date_from, nothing), get(form.cleaned_data, :date_to, nothing)
    a !== nothing && b !== nothing && a > b && throw(ValidationError("The end date must be after the start date"))
end)
# (Wagtail's LinkFields and CarouselItem; link_document isn't in the panels)
@model struct EventPageCarouselItem <: Orderable
    page = ParentalKey(EventPage; related_name = :carousel_items, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    embed_url = URLField(blank = true, verbose_name = "Embed URL")
    caption = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_eventpagecarouselitem")
end
@model struct EventPageRelatedLink <: Orderable
    page = ParentalKey(EventPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(app_label = "cmstests", table = "cmstests_eventpagerelatedlink")
end
@model struct EventPageSpeaker <: Orderable
    page = ParentalKey(EventPage; related_name = :speakers, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    first_name = CharField(max_length = 255, blank = true, verbose_name = "Name")
    last_name = CharField(max_length = 255, blank = true, verbose_name = "Surname")
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_eventpagespeaker")
end
name_display(s::EventPageSpeaker) = s.first_name * " " * s.last_name
# (its `certificate` isn't in the panels)
@model struct EventPageSpeakerAward <: Orderable
    speaker = ParentalKey(EventPageSpeaker; related_name = :awards, on_delete = :CASCADE)
    name = CharField(max_length = 255, verbose_name = "Award name")
    date_awarded = DateField(null = true, blank = true)
    certificate = ForeignKey(Document; on_delete = :SET_NULL, null = true, blank = true, related_name = :event_speaker_awards)
    Meta(app_label = "cmstests", table = "cmstests_eventpagespeakeraward")
end
const LINK_PANELS = [FieldPanel(:link_external), FieldPanel(:link_page)]
JuangoCMS.model_panels(::Type{EventPageCarouselItem}) = Any[:image, :embed_url, :caption, MultiFieldPanel(LINK_PANELS; heading = "Link")]
JuangoCMS.model_panels(::Type{EventPageRelatedLink}) = Any[:title, MultiFieldPanel(LINK_PANELS; heading = "Link")]
JuangoCMS.model_panels(::Type{EventPageSpeakerAward}) = Any[:name, :date_awarded]
JuangoCMS.model_panels(::Type{EventPageSpeaker}) = Any[:first_name, :last_name, :image, MultiFieldPanel(LINK_PANELS; heading = "Link"),
                                                      InlinePanel(:awards; label = "award")]
# (without `head_counts`, Wagtail's InlinePanel of a model whose primary key isn't `id`)
JuangoCMS.content_panels(::Type{EventPage}) = Panel[
    TitleFieldPanel(:title; classname = "title"), FieldPanel(:date_from), FieldPanel(:date_to), FieldPanel(:time_from), FieldPanel(:time_to),
    FieldPanel(:location), FieldPanel(:audience; help_text = "Who this event is for"), FieldPanel(:cost), FieldPanel(:signup_link),
    InlinePanel(:carousel_items; label = "carousel item"), FieldPanel(:body),
    InlinePanel(:speakers; label = "speaker", heading = "Speaker lineup", help_text = "Put the keynote speaker first"),
    InlinePanel(:related_links; label = "related link"), FieldPanel(:categories)]
JuangoCMS.promote_panels(::Type{EventPage}) = Panel[
    MultiFieldPanel([FieldPanel(:slug), FieldPanel(:seo_title), FieldPanel(:show_in_menus), FieldPanel(:search_description)];
                    heading = "Common page configuration", help_text = "For SEO nerds only"),
    FieldPanel(:feed_image)]
@model struct SingleEventPage <: EventPage
    excerpt = TextField(max_length = 255, blank = true, null = true, help_text = "Short text to describe what is this action about")
    Meta(app_label = "cmstests", table = "cmstests_singleeventpage", template = "tests/event_page.html")
end
# (a URL scheme of its own: the page answers at <its url>pointless-suffix/)
function JuangoCMS.page_url_parts(p::SingleEventPage, req = nothing)
    parts = default_page_url_parts(p, req)
    parts === nothing || parts[3] === nothing ? parts : (parts[1], parts[2], parts[3] * "pointless-suffix/")
end
JuangoCMS.route(p::SingleEventPage, req, parts) = parts == ["pointless-suffix"] ? default_route(p, req, String[]) : default_route(p, req, parts)
# (Wagtail's testapp SingleEventPage.get_admin_display_title)
JuangoCMS.admin_display_title(p::SingleEventPage) = JuangoCMS.default_admin_display_title(p) * " (single event)"

@model struct EventIndex <: Page
    intro = TextField(blank = true, max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_eventindex", template = "tests/event_index.html",
         ajax_template = "tests/includes/event_listing.html", allowed_http_methods = ["GET", "OPTIONS"],
         # (HTML by default, or Markdown when the client asks for it, as Wagtail's docs/advanced_topics/varying_page_responses.md)
         response_media_types = ["text/html", "text/markdown"])
end
function JuangoCMS.serve(p::EventIndex, req, args...; kw...)
    get_response_media_type(p, req) == "text/markdown" &&
        return TemplateResponse(req, "tests/event_index.md", get_context(p, req, args...; kw...); content_type = "text/markdown; charset=utf-8")
    default_serve(p, req, args...; kw...)
end
events_of(p::EventIndex) = of_type(live(child_of(objects(Page), p)), EventPage)
# (Wagtail's EventPage.search_fields)
JuangoCMS.search_fields(::Type{EventPage}) = vcat(JuangoCMS.search_fields(Page), [
    JuangoCMS.SearchField(:get_audience_display), JuangoCMS.SearchField(:location), JuangoCMS.SearchField(:body),
    JuangoCMS.FilterField(:url_path), JuangoCMS.FilterField(:audience)])
function JuangoCMS.get_context(p::EventIndex, req, args...; page = 1, kw...)
    ctx = default_context(p, req)
    ctx["events"] = Juango.get_page(Paginator(collect(events_of(p)), 4), page)
    ctx
end
function JuangoCMS.route(p::EventIndex, req, parts)
    if p.live && length(parts) == 1
        n = tryparse(Int, parts[1])
        n === nothing || return serve(p, req; page = n)
    end
    default_route(p, req, parts)
end

# (Wagtail's form pages, their form fields and custom submissions: their methods and panels are in cms_forms_setup.jl)
@model struct FormPage <: AbstractEmailForm
    Meta(app_label = "cmstests", table = "cmstests_formpage", template = "tests/form_page.html")
end
@model struct FormField <: AbstractFormField
    page = ParentalKey(FormPage; related_name = :form_fields, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_formfield")
end
@model struct FormPageWithCustomSubmission <: AbstractEmailForm
    intro = RichTextField(blank = true)
    thank_you_text = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_formpagewithcustomsubmission", template = "tests/form_page_with_custom_submission.html")
end
@model struct FormFieldWithCustomSubmission <: AbstractFormField
    page = ParentalKey(FormPageWithCustomSubmission; related_name = :custom_form_fields, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_formfieldwithcustomsubmission")
end
@model struct CustomFormPageSubmission <: AbstractFormSubmission
    user = ForeignKey(:__user_model__; on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_customformpagesubmission")
end
@model struct PageWithOldStyleRouteMethod <: Page
    content = TextField()
    Meta(app_label = "cmstests", table = "cmstests_pagewitholdstyleroutemethod", template = "tests/simple_page.html")
end
JuangoCMS.route(p::PageWithOldStyleRouteMethod, req, parts) = serve(p, req)
@model struct PageWithExcludedCopyField <: Page
    content = TextField()
    special_field = CharField(blank = true, max_length = 255, default = "Very Special")
    Meta(app_label = "cmstests", table = "cmstests_pagewithexcludedcopyfield", exclude_fields_in_copy = [:special_field])
end
@model struct BusinessIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_businessindex", subpage_types = ["cmstests.BusinessChild", "cmstests.BusinessSubIndex"])
end
@model struct BusinessSubIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_businesssubindex", subpage_types = ["cmstests.BusinessChild", "cmstests.BusinessNowherePage"],
         parent_page_types = ["cmstests.BusinessIndex"])
end
@model struct BusinessChild <: Page
    Meta(app_label = "cmstests", table = "cmstests_businesschild", subpage_types = [], parent_page_types = ["cmstests.BusinessIndex", BusinessSubIndex])
end
@model struct BusinessNowherePage <: Page
    Meta(app_label = "cmstests", table = "cmstests_businessnowherepage", parent_page_types = [])
end
@model struct StandardIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_standardindex", parent_page_types = [Page])
end
# (the promote fields in the Content tab, and the Promote tab left out)
JuangoCMS.content_panels(::Type{StandardIndex}) = Panel[TitleFieldPanel(:title; classname = "title"), FieldPanel(:seo_title), FieldPanel(:slug),
                                                        InlinePanel(:advert_placements; heading = "Adverts", label = "advert")]
JuangoCMS.promote_panels(::Type{StandardIndex}) = Panel[]
@model struct StandardChild <: Page
    Meta(app_label = "cmstests", table = "cmstests_standardchild")
end
@model struct SingletonPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_singletonpage")
end
JuangoCMS.can_create_at(::Type{SingletonPage}, parent) = JuangoCMS.default_can_create_at(SingletonPage, parent) && !exists(objects(SingletonPage))
@model struct SingletonPageViaMaxCount <: Page
    Meta(app_label = "cmstests", table = "cmstests_singletonpageviamaxcount", max_count = 1)
end
@model struct SimpleParentPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_simpleparentpage", subpage_types = ["cmstests.SimpleChildPage"])
end
@model struct SimpleChildPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_simplechildpage", parent_page_types = ["cmstests.SimpleParentPage"], max_count_per_parent = 1)
end
@model struct MTIBasePage <: Page
    Meta(app_label = "cmstests", table = "cmstests_mtibasepage", is_creatable = false)
end
@model struct MTIChildPage <: MTIBasePage
    Meta(app_label = "cmstests", table = "cmstests_mtichildpage")
end
# (a snippet in Wagtail's tests, its tags left out; its placements a child relation of every page)
@model struct Advert
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_advert")
end
Base.show(io::IO, a::Advert) = print(io, a.text)
@model struct AdvertPlacement
    page = ParentalKey(Page; related_name = :advert_placements, on_delete = :CASCADE)
    advert = ForeignKey(Advert; related_name = "+", on_delete = :CASCADE)
    colour = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_advertplacement")
end
cms_default_advert() = first(objects(Advert))
# (Wagtail's VariousOnDeleteModel, for the reference index and protected deletes; without its cascading_toy)
@model struct VariousOnDeleteModel
    text = TextField()
    on_delete_cascade = ForeignKey(Advert; on_delete = :CASCADE, null = true, blank = true, related_name = "+")
    on_delete_protect = ForeignKey(Advert; on_delete = :PROTECT, null = true, blank = true, related_name = "+")
    on_delete_restrict = ForeignKey(Advert; on_delete = :RESTRICT, null = true, blank = true, related_name = "+")
    on_delete_set_null = ForeignKey(Advert; on_delete = :SET_NULL, null = true, blank = true, related_name = "+")
    on_delete_set_default = ForeignKey(Advert; on_delete = :SET_DEFAULT, null = true, blank = true, default = cms_default_advert, related_name = "+")
    on_delete_set = ForeignKey(Advert; on_delete = Juango.SET(cms_default_advert), null = true, blank = true, related_name = "+")
    on_delete_do_nothing = ForeignKey(Advert; on_delete = :DO_NOTHING, null = true, blank = true, related_name = "+")
    protected_image = ForeignKey(Image; on_delete = :PROTECT, null = true, blank = true, related_name = "+")
    protected_document = ForeignKey(Document; on_delete = :PROTECT, null = true, blank = true, related_name = "+")
    protected_page = ForeignKey(Page; on_delete = :PROTECT, null = true, blank = true, related_name = "+")
    protected_user = ForeignKey(:__user_model__; on_delete = :PROTECT, null = true, blank = true, related_name = "+")
    content_type = ForeignKey(Juango.ContentType; on_delete = :CASCADE, null = true, blank = true)
    object_id = UUIDField(null = true, blank = true)
    content_object = GenericForeignKey(:content_type, :object_id)
    stream_field = StreamField([
        :advertisement_content => StreamBlock([
            :captioned_advert => StructBlock([:advert => SnippetChooserBlock(Advert), :caption => CharBlock()]),
            :rich_text => RichTextBlock()]),
        :image => ImageChooserBlock(),
        :document => DocumentChooserBlock()]; blank = true)
    rich_text = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_variousondeletemodel")
end
end # module CmsTests

const CT = CmsTests
const CMS_TYPES = [CT.SimplePage, CT.EventPage, CT.SingleEventPage, CT.EventIndex, CT.FormPage, CT.FormPageWithCustomSubmission,
                   CT.PageWithOldStyleRouteMethod, CT.PageWithExcludedCopyField, CT.BusinessIndex, CT.BusinessSubIndex,
                   CT.BusinessChild, CT.BusinessNowherePage, CT.StandardIndex, CT.StandardChild, CT.SingletonPage,
                   CT.SingletonPageViaMaxCount, CT.SimpleParentPage, CT.SimpleChildPage, CT.MTIBasePage, CT.MTIChildPage]
"The test models that aren't pages: categories, child objects and adverts (made with the page types' tables)."
const CMS_CHILD_MODELS = Any[CT.EventCategory, CT.EventPageCarouselItem, CT.EventPageRelatedLink, CT.EventPageSpeaker,
                             CT.EventPageSpeakerAward, Juango.through(CT.EventPage, :categories), CT.Advert, CT.AdvertPlacement, CT.VariousOnDeleteModel,
                             CT.FormField, CT.FormFieldWithCustomSubmission, CT.CustomFormPageSubmission]
# --- the migrations: the cms tables, the root and home pages and the default site (Wagtail's 0002_initial_data) -----

@testset "cms migrations" begin
    old_apps = collect(Juango.settings.INSTALLED_APPS)
    override_settings(; INSTALLED_APPS = vcat(old_apps, ["taggit", "cms"]), ROOT_URLCONF = Any[cms_urls()...]) do
        redirect_stdout(devnull) do
            call_command("migrate", "cms")
        end
        @test Juango.table_exists(Juango.backend(), "cms_page") && Juango.table_exists(Juango.backend(), "cms_revision")
        @test all(t -> Juango.table_exists(Juango.backend(), t), ["cms_collection", "cms_image", "cms_rendition", "cms_grouppagepermission", "cms_groupcollectionpermission"])
        @test Juango.table_exists(Juango.backend(), "cms_document")
        @test all(t -> Juango.table_exists(Juango.backend(), t), ["cms_pageviewrestriction", "cms_pageviewrestriction_groups",
                                                                 "cms_collectionviewrestriction", "cms_collectionviewrestriction_groups"])
        @test Juango.table_exists(Juango.backend(), "cms_pagelogentry") && Juango.table_exists(Juango.backend(), "cms_modellogentry")
        @test Juango.table_exists(Juango.backend(), "cms_referenceindex")
        @test all(t -> Juango.table_exists(Juango.backend(), t), ["cms_comment", "cms_commentreply", "cms_pagesubscription"])   # (0014_comments)
        @test Juango.table_exists(Juango.backend(), "cms_userprofile")                    # (0015_userprofile)
        @test Juango.table_exists(Juango.backend(), "cms_formstate")                      # (0016_formstate)
        @test Juango.table_exists(Juango.backend(), "cms_editingsession")                 # (0017_editingsession)
        @test Juango.table_exists(Juango.backend(), "cms_groupsitepermission")            # (0019_groupsitepermission)
        @test Juango.table_exists(Juango.backend(), "cms_apitoken")                       # (0020_apitoken)
        # (the workflows' tables, and the default workflow on the root, with the Moderators group if it wasn't there)
        @test all(t -> Juango.table_exists(Juango.backend(), t), ["cms_workflow", "cms_task", "cms_groupapprovaltask", "cms_workflowtask",
                                                                 "cms_workflowpage", "cms_workflowcontenttype", "cms_workflowstate", "cms_taskstate"])
        wf_default = only(collect(objects(Workflow)))
        @test wf_default.name == "Moderators approval" && wf_default.active
        @test [t.name for t in wf_default.tasks] == ["Moderators approval"] && specific(only(wf_default.tasks)) isa GroupApprovalTask
        @test [g.name for g in specific(only(wf_default.tasks)).groups] == ["Moderators"]
        @test get(objects(WorkflowPage); workflow = wf_default).page_id == get(objects(Page); depth = 1).id
        # (0013_default_groups: Wagtail's Moderators and Editors, their page permissions at the root, the editor's access, and
        # the image and document permissions, at the root collection too)
        let gpp(g) = sort!([r.permission.codename for r in filter(objects(GroupPagePermission); group = g, page = get(objects(Page); depth = 1))]),
            mods = get(objects(Juango.Group); name = "Moderators"), eds = get(objects(Juango.Group); name = "Editors")
            @test gpp(mods) == ["add_page", "change_page", "lock_page", "publish_page", "unlock_page"]
            @test gpp(eds) == ["add_page", "change_page"]
            for g in (mods, eds)
                @test sort!(collect(values_list(g.permissions, :codename; flat = true))) ==
                      ["access_admin", "add_document", "add_image", "change_document", "change_image", "choose_document", "choose_image",
                       "delete_document", "delete_image"]
                gcp = collect(filter(objects(GroupCollectionPermission); group = g))
                @test all(r -> r.collection_id == get(objects(Collection); depth = 1).id, gcp)
                @test sort!([r.permission.codename for r in gcp]) == ["add_document", "add_image", "change_document", "change_image", "choose_document", "choose_image"]
            end
        end
        rc = get(objects(Collection); depth = 1)
        @test rc.name == "Root" && rc.path == "0001" && get_root_collection_id() == rc.id
        root, home = get(objects(Page); depth = 1), get(objects(Page); depth = 2)
        @test root.title == "Root" && root.url_path == "/" && root.numchild == 1 && specific_class(root) === Page
        @test home.slug == "home" && home.url_path == "/home/" && get_parent(home) == root
        # (0011_locales: the default locale, every page in it with a translation key of its own)
        @test Juango.table_exists(Juango.backend(), "cms_locale")
        @test get(objects(Locale)).language_code == "en" && root.locale_id == home.locale_id == get(objects(Locale)).id
        @test root.translation_key !== nothing && root.translation_key != home.translation_key
        site = get(objects(JuangoCMS.Site))
        @test site.hostname == "localhost" && site.port == 80 && site.is_default_site && site.root_page_id == home.id
        JuangoCMS.clear_site_root_paths_cache!()
        r = get(Client(), "/")
        @test r.status == 200 && occursin("<h1>Welcome to your new JuangoCMS site!</h1>", text(r)) && "cms/page.html" in r.templates
        @test home.url == "/" && home.full_url == "http://localhost/"
        p = add_child!(home, Page(; title = "About"))
        @test p.url == "/about/" && get(Client(), "/about/").status == 200 && p.locale_id == home.locale_id
        redirect_stdout(devnull) do
            call_command("migrate", "cms", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cms_page") && !Juango.table_exists(Juango.backend(), "cms_site")
        @test !Juango.table_exists(Juango.backend(), "cms_image") && !Juango.table_exists(Juango.backend(), "cms_collection")
        @test !Juango.table_exists(Juango.backend(), "cms_grouppagepermission")
        @test !Juango.table_exists(Juango.backend(), "cms_groupcollectionpermission")
        @test !Juango.table_exists(Juango.backend(), "cms_document")
        @test !Juango.table_exists(Juango.backend(), "cms_pageviewrestriction") && !Juango.table_exists(Juango.backend(), "cms_collectionviewrestriction")
        @test !Juango.table_exists(Juango.backend(), "cms_locale") && !Juango.table_exists(Juango.backend(), "cms_referenceindex")
        @test !Juango.table_exists(Juango.backend(), "cms_pagelogentry") && !Juango.table_exists(Juango.backend(), "cms_modellogentry")
        @test !Juango.table_exists(Juango.backend(), "cms_workflow") && !Juango.table_exists(Juango.backend(), "cms_taskstate")
        @test !Juango.table_exists(Juango.backend(), "cms_comment") && !Juango.table_exists(Juango.backend(), "cms_pagesubscription")
        @test !Juango.table_exists(Juango.backend(), "cms_groupsitepermission")
        # (the migrations' groups, which their reversal keeps: in SQL, their page and collection permissions' tables are gone)
        for g in ("Moderators", "Editors")
            Juango.execute("DELETE FROM " * Juango.qname("auth_group_permissions") * " WHERE " * Juango.qname("group_id") * " IN (SELECT " *
                           Juango.qname("id") * " FROM " * Juango.qname("auth_group") * " WHERE " * Juango.qname("name") * " = ?)", Any[g])
            Juango.execute("DELETE FROM " * Juango.qname("auth_group") * " WHERE " * Juango.qname("name") * " = ?", Any[g])
        end
        JuangoCMS.clear_site_root_paths_cache!()
    end
end

# (Juango #464: each app's migrations make its models' state, as `makemigrations --check` finds)
@testset "cms migrations match the models" begin
    apps = ["cms", "cmsforms", "cmsredirects", "cmssearch", "cmssearchpromotions", "cmssettings", "cmssimpletranslation"]
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit"], apps)) do
        for a in apps
            @test isempty(Juango.makemigrations(app = a, dry_run = true, verbose = false))
        end
    end
end

redirect_stdout(devnull) do
    ms = Any[Juango.TaggitTag, Juango.TaggitItem, Collection, Image, Rendition, Document, Revision, Locale, Page, JuangoCMS.Site, GroupPagePermission, GroupCollectionPermission,
             PageViewRestriction, Juango.through(PageViewRestriction, :groups), CollectionViewRestriction,
             Juango.through(CollectionViewRestriction, :groups), ModelLogEntry, PageLogEntry, Workflow, CMSTask, GroupApprovalTask, Juango.through(GroupApprovalTask, :groups), WorkflowTask,
             WorkflowPage, WorkflowContentType, WorkflowState, TaskState, ReferenceIndex, Comment, CommentReply, PageSubscription, UserProfile, FormState, EditingSession,
             GroupSitePermission, APIToken, CMS_TYPES..., CMS_CHILD_MODELS...]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
# (the tables were made from the models: the cms migrations are recorded as applied, so a later migrate() in this
# process, from another test file, doesn't try to make them again)
override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms"])) do
    redirect_stdout(devnull) do
        call_command("migrate", "cms", "--fake")
    end
end

# (the page permissions and the editor's: Page's Meta permissions, which the fixture's groups have)
Juango.update_permissions!(Any[Page, Image, Collection, Rendition, GroupPagePermission, GroupCollectionPermission, Document, Locale,
                                PageViewRestriction, CollectionViewRestriction])

# (Wagtail's tests register VariousOnDeleteModel as a snippet, which indexes it: here only indexed)
register_reference_index_model!(CT.VariousOnDeleteModel)

const CMS_URLCONF = Any[Juango.path("admin/", cms_admin_urls()), image_serve_urls()..., document_serve_urls()..., cms_urls()...]
const CMS_MEDIA = mktempdir()
const CMS_FIXTURE = read(joinpath(@__DIR__, "fixtures", "test.json"), String)
const CMS_TEMPLATES = joinpath(@__DIR__, "templates")

"The page types other test files add (their content types are made for each block, as CMS_TYPES')."
const CMS_EXTRA_TYPES = Any[]

"A block of Wagtail's TestCase with `fixtures = [\"test.json\"]`: the cms app installed, the fixture loaded, emptied after."
function cms_block(f; fixture::Bool = true, settings_kw...)
    old_apps = collect(Juango.settings.INSTALLED_APPS)
    port_block() do
        override_settings(; INSTALLED_APPS = vcat(old_apps, ["taggit", "cms"]), ROOT_URLCONF = CMS_URLCONF,
                          MEDIA_ROOT = CMS_MEDIA, MEDIA_URL = "/media/", TEMPLATE_DIRS = vcat(collect(Juango.settings.TEMPLATE_DIRS), [CMS_TEMPLATES]), settings_kw...) do
            foreach(get_for_model, Any[Page, Image, Document, CMS_TYPES..., CMS_EXTRA_TYPES...])
            # (the default locale, which the cms migrations make: the fixture has it, as Wagtail's)
            fixture || create(Locale; language_code = "en")
            if fixture
                # (each saved before the next is read, as loaddata: the page permissions name the groups by natural key)
                for d in Juango.serial_items(:json, CMS_FIXTURE; ignorenonexistent = true)
                    o = Juango.deserialize_one(d; ignorenonexistent = true)
                    o === nothing || save!(o)
                end
            end
            JuangoCMS.clear_site_root_paths_cache!()
            ok = false
            try
                f()
                ok = true
            finally
                # (the fixture's users and groups, and the ones the tests made: other test files share the tables;
                # if the block threw, its error is the one reported: a failed cleanup is logged)
                try
                    delete!(filter(objects(Juango.User); id__gte = 9000))
                    delete!(filter(objects(Juango.User); username__in = CMS_TEST_USERNAMES))
                    delete!(filter(objects(Juango.Group); id__gte = 9000))
                    delete!(filter(objects(Juango.Group); name__startswith = "cmstest "))
                catch e
                    ok && rethrow()
                    @error "cms_block: deleting the test users and groups failed after the block threw" exception = e
                end
            end
        end
    end
end
"The users the tests make (`cms_login`, `cms_user`), deleted after each block."
const CMS_TEST_USERNAMES = String["test@email.com", "cmstest-editor", "cmstest-moderator", "cmstest-other", "cmstest-admin"]

"""
Wagtail's `self.login()`: a superuser ("test@email.com") logged in with the client; `username` logs in one of the fixture's users
("eventeditor", "eventmoderator", "siteeditor", ...) instead.
"""
function cms_login(c::Client; username = nothing)
    u = username === nothing ? cms_user("test@email.com"; superuser = true) : get(objects(Juango.User); username = username)
    force_login!(c, u)
    u
end
"A user of the tests (made once per block): `superuser`, `access_admin` (the editor's permission), in `groups` (names)."
function cms_user(username; superuser::Bool = false, access_admin::Bool = false, groups = String[], is_active::Bool = true)
    # (deleted after the block, as the fixture's: other test files in this process make users of the same names)
    username in CMS_TEST_USERNAMES || push!(CMS_TEST_USERNAMES, username)
    u = first(filter(objects(Juango.User); username = username))
    if u === nothing
        u = create(Juango.User; username = username, email = occursin('@', username) ? username : username * "@example.com",
                   password = "!", is_superuser = superuser, is_staff = superuser, is_active = is_active)
    end
    access_admin && Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
    for g in groups
        Juango.add!(u.groups, get(objects(Juango.Group); name = g))
    end
    u
end
"Reload a user (their permissions are cached on the object)."
reload_user(u) = get(objects(Juango.User); id = u.id)

"The messages a response's page shows (after following a redirect, the page it went to)."
function cms_messages(c, r)
    if r.status in (301, 302)
        r = get(c, Juango.getheader(r, "Location"))
    end
    ms = r.context isa AbstractDict ? get(r.context, "messages", nothing) : nothing
    ms === nothing ? String[] : String[string(m) for m in ms]
end

"Wagtail's get_dummy_request: a GET for `path` with the site's host (and its port, when it isn't 80)."
function cms_request(path = "/"; site = nothing, host = nothing, headers...)
    h = host !== nothing ? host : site === nothing ? "localhost" : site.port == 80 ? site.hostname : "$(site.hostname):$(site.port)"
    get(RequestFactory(; host = h, headers = Dict{String,String}(string(k) => string(v) for (k, v) in headers)), path)
end

"The number of SQL statements `f()` runs."
nq(f) = Juango.count_queries(f)[2]
page_at(url_path) = get(objects(Page); url_path = url_path)
"A page of the fixture, as its own type (Wagtail's `EventPage.objects.get(url_path = ...)`)."
spage(url_path) = specific(page_at(url_path))
"One of the fixture's users, by username (Wagtail's tests get them by email)."
fixture_user(name) = get(objects(Juango.User); username = name)
default_site() = get(objects(JuangoCMS.Site); is_default_site = true)

const CMS_SETUP_DONE = true
