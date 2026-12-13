# What the REST API's test files share (cms_api_pages.jl, cms_api_images.jl, cms_api_documents.jl): Wagtail's demosite
# (wagtail/test/demosite/models.py and fixtures/demosite.json, here fixtures/demosite.json in Juango's form: a multi-table
# page's row holds its Page fields too), testapp's StreamPage, the test router (wagtail/test/urls.py's api_router at
# api/main/) and the helpers. Every name is ap_/Ap: test files share one process. Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(FC_SETUP_DONE) || include(joinpath(@__DIR__, "cms_frontend_cache_setup.jl"))
@isdefined(SRCH_BT) || include(joinpath(@__DIR__, "cms_search_setup.jl"))        # (the search app's table, for ?search=)

module ApTests
using Juango, JuangoCMS
using Dates

# --- Wagtail's demosite (its models named as Wagtail's, "demosite.BlogEntryPage", for the API's types) ------------------

# (each with Wagtail's AbstractLinkFields: link_external, link_page, link_document, and the `link` property below)
const AP_LINK_API_FIELDS = Any["link", APIField("link_external"; writable = true), APIField("link_page"; writable = true),
                               APIField("link_document"; writable = true)]
const AP_RELATED_LINK_API_FIELDS = vcat(Any[APIField("title"; writable = true)], AP_LINK_API_FIELDS)
const AP_CAROUSEL_API_FIELDS = vcat(Any[APIField("image"; writable = true), APIField("embed_url"; writable = true),
                                        APIField("caption"; writable = true)], AP_LINK_API_FIELDS)
const AP_CONTACT_API_FIELDS = Any["telephone", "email", "address_1", "address_2", "city", "country", "post_code"]

@model struct ApHomePage <: Page
    body = RichTextField(blank = true)
    Meta(name = "HomePage", app_label = "demosite", table = "demosite_homepage", verbose_name = "homepage")
end
@model struct ApHomePageCarouselItem <: Orderable
    page = ParentalKey(ApHomePage; related_name = :carousel_items, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    embed_url = URLField(blank = true, verbose_name = "Embed URL")
    caption = CharField(max_length = 255, blank = true)
    Meta(name = "HomePageCarouselItem", app_label = "demosite", table = "demosite_homepagecarouselitem")
end
@model struct ApHomePageRelatedLink <: Orderable
    page = ParentalKey(ApHomePage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "HomePageRelatedLink", app_label = "demosite", table = "demosite_homepagerelatedlink")
end

@model struct ApStandardPage <: Page
    intro = RichTextField(blank = true)
    body = RichTextField(blank = true)
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "StandardPage", app_label = "demosite", table = "demosite_standardpage")
end
@model struct ApStandardPageCarouselItem <: Orderable
    page = ParentalKey(ApStandardPage; related_name = :carousel_items, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    embed_url = URLField(blank = true, verbose_name = "Embed URL")
    caption = CharField(max_length = 255, blank = true)
    Meta(name = "StandardPageCarouselItem", app_label = "demosite", table = "demosite_standardpagecarouselitem")
end
@model struct ApStandardPageRelatedLink <: Orderable
    page = ParentalKey(ApStandardPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "StandardPageRelatedLink", app_label = "demosite", table = "demosite_standardpagerelatedlink")
end

@model struct ApStandardIndexPage <: Page
    intro = RichTextField(blank = true)
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "StandardIndexPage", app_label = "demosite", table = "demosite_standardindexpage")
end
@model struct ApStandardIndexPageRelatedLink <: Orderable
    page = ParentalKey(ApStandardIndexPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "StandardIndexPageRelatedLink", app_label = "demosite", table = "demosite_standardindexpagerelatedlink")
end

# (its tags: Juango's TaggableManager, the tags' rows taggit's TaggedItems, where Wagtail's are a ClusterTaggableManager
# through BlogEntryPageTag)
@model struct ApBlogEntryPage <: Page
    body = RichTextField()
    tags = TaggableManager()
    date = DateField(verbose_name = "Post date")
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "BlogEntryPage", app_label = "demosite", table = "demosite_blogentrypage")
end
@model struct ApBlogEntryPageCarouselItem <: Orderable
    page = ParentalKey(ApBlogEntryPage; related_name = :carousel_items, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    embed_url = URLField(blank = true, verbose_name = "Embed URL")
    caption = CharField(max_length = 255, blank = true)
    Meta(name = "BlogEntryPageCarouselItem", app_label = "demosite", table = "demosite_blogentrypagecarouselitem")
end
@model struct ApBlogEntryPageRelatedLink <: Orderable
    page = ParentalKey(ApBlogEntryPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "BlogEntryPageRelatedLink", app_label = "demosite", table = "demosite_blogentrypagerelatedlink")
end

@model struct ApBlogIndexPage <: Page
    intro = RichTextField(blank = true)
    Meta(name = "BlogIndexPage", app_label = "demosite", table = "demosite_blogindexpage")
end
@model struct ApBlogIndexPageRelatedLink <: Orderable
    page = ParentalKey(ApBlogIndexPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "BlogIndexPageRelatedLink", app_label = "demosite", table = "demosite_blogindexpagerelatedlink")
end

@model struct ApEventPage <: Page
    date_from = DateField(verbose_name = "Start date")
    date_to = DateField(null = true, blank = true, verbose_name = "End date", help_text = "Not required if event is on a single day")
    time_from = TimeField(null = true, blank = true, verbose_name = "Start time")
    time_to = TimeField(null = true, blank = true, verbose_name = "End time")
    audience = CharField(max_length = 255, choices = [("public", "Public"), ("private", "Private")])
    location = CharField(max_length = 255)
    body = RichTextField(blank = true)
    cost = CharField(max_length = 255)
    signup_link = URLField(blank = true)
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "EventPage", app_label = "demosite", table = "demosite_eventpage")
end
@model struct ApEventPageCarouselItem <: Orderable
    page = ParentalKey(ApEventPage; related_name = :carousel_items, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    embed_url = URLField(blank = true, verbose_name = "Embed URL")
    caption = CharField(max_length = 255, blank = true)
    Meta(name = "EventPageCarouselItem", app_label = "demosite", table = "demosite_eventpagecarouselitem")
end
@model struct ApEventPageRelatedLink <: Orderable
    page = ParentalKey(ApEventPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "EventPageRelatedLink", app_label = "demosite", table = "demosite_eventpagerelatedlink")
end
@model struct ApEventPageSpeaker <: Orderable
    page = ParentalKey(ApEventPage; related_name = :speakers, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    first_name = CharField(max_length = 255, blank = true, verbose_name = "Name")
    last_name = CharField(max_length = 255, blank = true, verbose_name = "Surname")
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "EventPageSpeaker", app_label = "demosite", table = "demosite_eventpagespeaker")
end

@model struct ApEventIndexPage <: Page
    intro = RichTextField(blank = true)
    Meta(name = "EventIndexPage", app_label = "demosite", table = "demosite_eventindexpage")
end
@model struct ApEventIndexPageRelatedLink <: Orderable
    page = ParentalKey(ApEventIndexPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "EventIndexPageRelatedLink", app_label = "demosite", table = "demosite_eventindexpagerelatedlink")
end

# (Wagtail's ContactFieldsMixin's fields, in both)
@model struct ApPersonPage <: Page
    telephone = CharField(max_length = 20, blank = true)
    email = EmailField(blank = true)
    address_1 = CharField(max_length = 255, blank = true)
    address_2 = CharField(max_length = 255, blank = true)
    city = CharField(max_length = 255, blank = true)
    country = CharField(max_length = 255, blank = true)
    post_code = CharField(max_length = 10, blank = true)
    first_name = CharField(max_length = 255)
    last_name = CharField(max_length = 255)
    intro = RichTextField(blank = true)
    biography = RichTextField(blank = true)
    image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "PersonPage", app_label = "demosite", table = "demosite_personpage")
end
@model struct ApPersonPageRelatedLink <: Orderable
    page = ParentalKey(ApPersonPage; related_name = :related_links, on_delete = :CASCADE)
    link_external = URLField(blank = true, verbose_name = "External link")
    link_page = ForeignKey(Page; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    link_document = ForeignKey(Document; null = true, blank = true, related_name = "+", on_delete = :CASCADE)
    title = CharField(max_length = 255, help_text = "Link title")
    Meta(name = "PersonPageRelatedLink", app_label = "demosite", table = "demosite_personpagerelatedlink")
end

@model struct ApContactPage <: Page
    telephone = CharField(max_length = 20, blank = true)
    email = EmailField(blank = true)
    address_1 = CharField(max_length = 255, blank = true)
    address_2 = CharField(max_length = 255, blank = true)
    city = CharField(max_length = 255, blank = true)
    country = CharField(max_length = 255, blank = true)
    post_code = CharField(max_length = 10, blank = true)
    body = RichTextField(blank = true)
    feed_image = ForeignKey(Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(name = "ContactPage", app_label = "demosite", table = "demosite_contactpage")
end

# (FormMixin's page: AbstractForm, without email)
@model struct ApFormPage <: AbstractForm
    Meta(name = "FormPage", app_label = "demosite", table = "demosite_formpage")
end
@model struct ApFormField <: AbstractFormField
    page = ParentalKey(ApFormPage; related_name = :form_fields, on_delete = :CASCADE)
    Meta(name = "FormField", app_label = "demosite", table = "demosite_formfield")
end

const AP_CAROUSEL_MODELS = Union{ApHomePageCarouselItem,ApStandardPageCarouselItem,ApBlogEntryPageCarouselItem,ApEventPageCarouselItem}
const AP_RELATED_LINK_MODELS = Union{ApHomePageRelatedLink,ApStandardPageRelatedLink,ApStandardIndexPageRelatedLink,ApBlogEntryPageRelatedLink,
                                     ApBlogIndexPageRelatedLink,ApEventPageRelatedLink,ApEventIndexPageRelatedLink,ApPersonPageRelatedLink}
const AP_LINK_MODELS = Union{AP_CAROUSEL_MODELS,AP_RELATED_LINK_MODELS,ApEventPageSpeaker}
# (AbstractLinkFields.link: the page's URL, else the document's, else the external link)
function Juango.tattr(o::AP_LINK_MODELS, ::Val{:link})
    o.link_page !== nothing && return JuangoCMS.page_url(o.link_page)
    o.link_document !== nothing && return JuangoCMS.document_url(o.link_document)
    o.link_external
end

# (their api_fields)
JuangoCMS.api_fields(::Type{ApHomePage}) = Any[APIField("body"; writable = true), APIField("carousel_items"; writable = true),
                                              APIField("related_links"; writable = true)]
JuangoCMS.api_fields(::Type{<:AP_CAROUSEL_MODELS}) = AP_CAROUSEL_API_FIELDS
JuangoCMS.api_fields(::Type{<:AP_RELATED_LINK_MODELS}) = AP_RELATED_LINK_API_FIELDS
JuangoCMS.api_fields(::Type{ApStandardPage}) = Any["intro", "body", "feed_image", "carousel_items", "related_links"]
JuangoCMS.api_fields(::Type{ApStandardIndexPage}) = Any["intro", "feed_image", "related_links"]
# (without Wagtail's feed_image_thumbnail_serializer: an API v3 field, which v2 leaves out)
JuangoCMS.api_fields(::Type{ApBlogEntryPage}) = Any[
    APIField("body"; writable = true), APIField("tags"; writable = true), APIField("date"; writable = true), APIField("feed_image"; writable = true),
    APIField("feed_image_thumbnail"; serializer = ImageRenditionField("fill-300x300"; source = "feed_image")),
    APIField("carousel_items"; writable = true), APIField("related_links"; writable = true)]
JuangoCMS.api_fields(::Type{ApBlogIndexPage}) = Any["intro", "related_links"]
JuangoCMS.api_fields(::Type{ApEventPage}) = Any[
    APIField("date_from"; writable = true), APIField("date_to"; writable = true), APIField("time_from"; writable = true),
    APIField("time_to"; writable = true), APIField("audience"; writable = true), APIField("location"; writable = true),
    APIField("body"; writable = true), APIField("cost"; writable = true), APIField("signup_link"; writable = true),
    APIField("feed_image"; writable = true), APIField("carousel_items"; writable = true), APIField("related_links"; writable = true),
    APIField("speakers"; writable = true)]
JuangoCMS.api_fields(::Type{ApEventPageSpeaker}) = Any[
    APIField("first_name"; writable = true), APIField("last_name"; writable = true), APIField("image"; writable = true), "link",
    APIField("link_external"; writable = true), APIField("link_page"; writable = true), "link_document"]
JuangoCMS.api_fields(::Type{ApEventIndexPage}) = Any["intro", "related_links"]
JuangoCMS.api_fields(::Type{ApPersonPage}) = vcat(Any["first_name", "last_name", "intro", "biography", "image", "feed_image", "related_links"],
                                                 AP_CONTACT_API_FIELDS)
JuangoCMS.api_fields(::Type{ApContactPage}) = vcat(Any["body", "feed_image"], AP_CONTACT_API_FIELDS)
JuangoCMS.api_fields(::Type{ApFormPage}) = Any[APIField("form_fields")]

# (their search_fields)
JuangoCMS.search_fields(::Type{ApHomePage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:body)])
JuangoCMS.search_fields(::Type{ApStandardPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:intro), JuangoCMS.SearchField(:body)])
JuangoCMS.search_fields(::Type{ApStandardIndexPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:intro)])
JuangoCMS.search_fields(::Type{ApBlogEntryPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:body)])
JuangoCMS.search_fields(::Type{ApBlogIndexPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:intro)])
JuangoCMS.search_fields(::Type{ApEventPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:get_audience_display),
                                                                                   JuangoCMS.SearchField(:location), JuangoCMS.SearchField(:body)])
JuangoCMS.search_fields(::Type{ApEventIndexPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:intro)])
JuangoCMS.search_fields(::Type{ApPersonPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:first_name), JuangoCMS.SearchField(:last_name),
                                                                                    JuangoCMS.SearchField(:intro), JuangoCMS.SearchField(:biography)])
JuangoCMS.search_fields(::Type{ApContactPage}) = vcat(JuangoCMS.search_fields(Page), [JuangoCMS.SearchField(:body)])

# --- testapp's StreamPage (TestPageDetailWithStreamField), its image block ExtendedImageChooserBlock -----------------

"Wagtail's ExtendedImageChooserBlock: the image's id, or with `?extended=1` its id and title."
struct ApExtendedImageChooserBlock <: JuangoCMS.Block
    meta::JuangoCMS.BlockMeta
end
ApExtendedImageChooserBlock(; kw...) = ApExtendedImageChooserBlock(ImageChooserBlock(; kw...).meta)
ap_plain(b::ApExtendedImageChooserBlock) = ImageChooserBlock(b.meta)
JuangoCMS.to_python(b::ApExtendedImageChooserBlock, v) = JuangoCMS.to_python(ap_plain(b), v)
JuangoCMS.bulk_to_python(b::ApExtendedImageChooserBlock, vs) = JuangoCMS.bulk_to_python(ap_plain(b), vs)
JuangoCMS.get_prep_value(b::ApExtendedImageChooserBlock, v) = JuangoCMS.get_prep_value(ap_plain(b), v)
JuangoCMS.normalize(b::ApExtendedImageChooserBlock, v) = JuangoCMS.normalize(ap_plain(b), v)
function JuangoCMS.get_api_representation(b::ApExtendedImageChooserBlock, v; context = nothing)
    image_id = JuangoCMS.get_api_representation(ap_plain(b), v; context = context)
    if context isa APIView && !isempty(get(context.request.GET, "extended", ""))
        return Dict{String,Any}("id" => image_id, "title" => v.title)
    end
    image_id
end

@model struct ApStreamPage <: Page
    body = StreamField([:text => CharBlock(), :rich_text => RichTextBlock(), :image => ApExtendedImageChooserBlock(),
                        :raw_html => RawHTMLBlock(), :title_list => ListBlock(CharBlock()), :image_with_alt => ImageBlock()])
    Meta(name = "StreamPage", app_label = "cmsapitests", table = "cmsapitests_streampage")
end
JuangoCMS.api_fields(::Type{ApStreamPage}) = Any["body"]

# --- the test router's endpoints (wagtail/test/urls.py, test_pages.py) -------------------------------------------------

"Wagtail's Test10411APIViewSet: a pages endpoint without meta fields."
abstract type ApTest10411APIViewSet <: PagesAPIViewSet end
JuangoCMS.meta_fields(::Type{ApTest10411APIViewSet}) = Any[]
"Wagtail's TestPageViewSetSubclassing: a pages endpoint of blog entries."
abstract type ApBlogEntryPagesAPIViewSet <: PagesAPIViewSet end
JuangoCMS.endpoint_model(::Type{ApBlogEntryPagesAPIViewSet}) = ApBlogEntryPage
end # module ApTests

const AP = ApTests
const AP_PAGE_TYPES = Any[AP.ApHomePage, AP.ApStandardPage, AP.ApStandardIndexPage, AP.ApBlogEntryPage, AP.ApBlogIndexPage, AP.ApEventPage,
                          AP.ApEventIndexPage, AP.ApPersonPage, AP.ApContactPage, AP.ApFormPage, AP.ApStreamPage]
const AP_CHILD_MODELS = Any[AP.ApHomePageCarouselItem, AP.ApHomePageRelatedLink, AP.ApStandardPageCarouselItem, AP.ApStandardPageRelatedLink,
                            AP.ApStandardIndexPageRelatedLink, AP.ApBlogEntryPageCarouselItem, AP.ApBlogEntryPageRelatedLink,
                            AP.ApBlogIndexPageRelatedLink, AP.ApEventPageCarouselItem, AP.ApEventPageRelatedLink, AP.ApEventPageSpeaker,
                            AP.ApEventIndexPageRelatedLink, AP.ApPersonPageRelatedLink, AP.ApFormField]
redirect_stdout(devnull) do
    ms = Any[AP_PAGE_TYPES..., AP_CHILD_MODELS...]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
append!(CMS_EXTRA_TYPES, AP_PAGE_TYPES)

"Wagtail's test api_router (wagtail/test/urls.py), at api/main/ (without its redirects endpoint)."
const AP_ROUTER = let r = WagtailAPIRouter("wagtailapi_v2")
    register_endpoint!(r, "pages", PagesAPIViewSet)
    register_endpoint!(r, "images", ImagesAPIViewSet)
    register_endpoint!(r, "documents", DocumentsAPIViewSet)
    register_endpoint!(r, "issue_10411", AP.ApTest10411APIViewSet)
    r
end
const AP_URLCONF = Any[Juango.path("api/main/", api_router_urls(AP_ROUTER)), CMS_URLCONF...]
const AP_FIXTURE = read(joinpath(@__DIR__, "fixtures", "demosite.json"), String)

"Load the demosite fixture: each object saved before the next is read (as loaddata), the blog entries' tags as taggit's items."
function ap_load_demosite()
    delete!(objects(Locale))                     # (cms_block's default locale: the fixture has its own, pk 1)
    tags = Tuple{Int,Int}[]
    for d in Juango.serial_items(:json, AP_FIXTURE; ignorenonexistent = true)
        if d["model"] == "demosite.blogentrypagetag"
            push!(tags, (d["fields"]["content_object"], d["fields"]["tag"]))
            continue
        end
        o = Juango.deserialize_one(d; ignorenonexistent = true)
        o === nothing || save!(o)
    end
    ct = get_for_model(AP.ApBlogEntryPage)
    for (oid, tid) in tags
        create(Juango.TaggitItem; tag_id = tid, content_type_id = ct.id, object_id = oid)
    end
    JuangoCMS.clear_site_root_paths_cache!()
end

"""
A block of Wagtail's API TestCase with `fixtures = [\"demosite.json\"]`: the cms app, the demosite loaded, the test
router's URLs; `fixture = false` for Wagtail's test.json (TestPageDetailWithStreamField) instead.
"""
function ap_block(f; demosite::Bool = true, settings_kw...)
    cms_block(; fixture = !demosite, ROOT_URLCONF = AP_URLCONF, settings_kw...) do
        demosite && ap_load_demosite()
        try
            f()
        finally
            delete!(filter(objects(Juango.TaggitItem); content_type__in = [get_for_model(T) for T in Any[AP.ApBlogEntryPage, Image, Document]]))
            delete!(objects(Juango.TaggitTag))
        end
    end
end

"`self.client.get(reverse(\"wagtailapi_v2:<endpoint>:<view>\"), params)`: a GET of the endpoint's view with query parameters."
function ap_get(endpoint, view = "listing", id = nothing; client = Client(), headers = Dict{String,String}(), params...)
    url = id === nothing ? reverse_url("wagtailapi_v2:$endpoint:$view") : reverse_url("wagtailapi_v2:$endpoint:$view"; pk = id)
    q = Pair{String,String}[]
    for (k, v) in params
        if v isa AbstractVector
            append!(q, [string(k) => string(x) for x in v])
        else
            push!(q, string(k) => string(v))
        end
    end
    isempty(q) || (url *= "?" * join([Juango.quote_plus(k) * "=" * Juango.quote_plus(v) for (k, v) in q], "&"))
    get(client, url; headers = headers)
end
"The JSON of a response, its objects' keys in order (Python's json.loads with object_pairs_hook=OrderedDict)."
ap_json(r) = Juango.JSON.parse(text(r))
"The ids of a listing's items."
ap_ids(content) = Any[x["id"] for x in content["items"]]
"The keys of a JSON object, as a set."
ap_keys(d) = Set(String.(collect(keys(d))))
"A response's content type."
ap_ctype(r) = Juango.getheader(r, "Content-Type")
"""
Django's assertRedirects(response, url, fetch_redirect_response=False): a 302 to `url`, compared as assertURLEqual does
(the query parameters parsed and sorted, so `?` alone and `?fields=_,id,type` match their encodings).
"""
function ap_redirects(r, url)
    r.status == 302 || return false
    norm(u) = (p = split(u, '?'; limit = 2); (p[1], length(p) == 1 ? Pair{String,String}[] : sort!(collect(Juango.QueryDict(p[2])))))
    norm(Juango.getheader(r, "Location")) == norm(url)
end
"Wagtail's get_total_page_count: the live public pages of the default site's tree."
ap_total_page_count() = count(public(Juango.live(descendant_of(objects(Page), get(objects(JuangoCMS.Site); is_default_site = true).root_page; inclusive = true))))
"Wagtail's mock of HTTPBackend.purge: the URLs purged (WAGTAILFRONTENDCACHE of MockBackend's, WAGTAILAPI_BASE_URL set)."
function ap_purges(f)
    fc_installed(; WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS, WAGTAILAPI_BASE_URL = "http://api.example.com") do
        empty!(FcTests.PURGED_URLS)
        JuangoCMS.register_api_signal_handlers()
        try
            f()
        finally
            JuangoCMS.unregister_api_signal_handlers()
        end
    end
    collect(FcTests.PURGED_URLS)
end

ap_pages(; kw...) = ap_get("pages"; kw...)
ap_page(id; kw...) = ap_get("pages", "detail", id; kw...)
ap_find(; kw...) = ap_get("pages", "find"; kw...)
ap_homepage() = get(objects(Page); slug = "home-page")
"A response's status and JSON."
ap_err(r) = (r.status, ap_json(r))
const AP_CAROUSEL_KEYS = Set(["id", "meta", "image", "embed_url", "caption", "link", "link_page", "link_document", "link_external"])

"Wagtail's CollectionFactory.create(parent = ...): a collection under the root (or `parent`)."
ap_collection(name; parent = get(objects(Collection); depth = 1)) = add_child!(parent, Collection(; name = name))

const AP_SETUP_DONE = true
