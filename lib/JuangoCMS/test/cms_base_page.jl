# The base page model (#553): Wagtail's WAGTAIL_PAGE_MODEL, swapper.load_model("wagtailcore", "Page") and a base page of
# the project's own (docs/advanced_topics/customization/custom_base_page_models.md, extending/reusable_app_base_page.md).
# JuangoCMS's Page can't be swapped; the fields every page type shares go in an abstract model below Page.
# julia --project=test lib/JuangoCMS/test/cms_base_page.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsBasePageTests
using Juango, JuangoCMS
"A base page of the project's own (Wagtail's `class BasePage(AbstractPage)` with category and review_date)."
@abstract_model struct BpBasePage <: Page
    category = CharField(max_length = 100, blank = true, default = "")
    review_date = DateField(null = true, blank = true)
end
@model struct BpHomePage <: BpBasePage
    Meta(app_label = "cmstests", table = "cmstests_bphomepage")
end
@model struct BpArticlePage <: BpBasePage
    body = TextField(blank = true, default = "")
    Meta(app_label = "cmstests", table = "cmstests_bparticlepage")
end
"(the base page's promote panels: Wagtail's `promote_panels = AbstractPage.promote_panels + [\"category\", \"review_date\"]`)"
JuangoCMS.promote_panels(T::Type{<:BpBasePage}) = vcat(invoke(JuangoCMS.promote_panels, Tuple{Any}, T), Panel[FieldPanel(:category), FieldPanel(:review_date)])
"A method of the base page, which every page type below it has."
bp_summary(p::BpBasePage) = p.title * " (" * p.category * ")"
end # module CmsBasePageTests
const BP = CmsBasePageTests

redirect_stdout(devnull) do
    ms = Any[BP.BpHomePage, BP.BpArticlePage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

@testset "cms base page model: WAGTAIL_PAGE_MODEL" begin
    @test get_page_model() === Page
    @test get_page_model_string() == "cms.Page"
    override_settings(WAGTAIL_PAGE_MODEL = "cms.Page") do
        @test get_page_model() === Page && isempty(JuangoCMS.page_model_check_errors())
    end
    override_settings(WAGTAIL_PAGE_MODEL = "basepage.BasePage") do
        @test get_page_model_string() == "basepage.BasePage"
        @test_throws Juango.ImproperlyConfigured get_page_model()
        errs = JuangoCMS.page_model_check_errors()
        @test length(errs) == 1 && errs[1].id == "cms.E001" && errs[1].level == :error
        @test "cms.E001" in [m.id for m in Juango.run_checks()]
    end
    @test !("cms.E001" in [m.id for m in Juango.run_checks()])
end

@testset "cms base page model: an abstract base page below Page" begin
    cms_block() do
        @test is_page_model(BP.BpHomePage) && is_page_model(BP.BpArticlePage) && !is_page_model(BP.BpBasePage)
        @test BP.BpArticlePage <: BP.BpBasePage
        root = get(objects(Page); id = 1)
        home = add_child!(root, BP.BpHomePage(; title = "Home", slug = "bp-home", category = "landing"))
        art = add_child!(home, BP.BpArticlePage(; title = "News", slug = "bp-news", category = "news", review_date = Date(2026, 1, 2), body = "x"))
        # (the shared fields are in each page type's table, and specific() gives them back)
        a = specific(get(objects(Page); id = art.id))
        @test a isa BP.BpArticlePage && a.category == "news" && a.review_date == Date(2026, 1, 2)
        @test BP.bp_summary(a) == "News (news)" && BP.bp_summary(specific(get(objects(Page); id = home.id))) == "Home (landing)"
        # (queryable on each type, and across the types below the base through their own querysets)
        @test [p.title for p in filter(objects(BP.BpArticlePage); category = "news")] == ["News"]
        @test sort([p.title for p in vcat(collect(filter(objects(BP.BpHomePage); category__in = ["landing", "news"])),
                                          collect(filter(objects(BP.BpArticlePage); category__in = ["landing", "news"])))]) == ["Home", "News"]
        @test Set([p.field_name for p in field_panels(promote_panels(BP.BpArticlePage))]) ⊇ Set([:slug, :category, :review_date])
        rev = save_revision!(a)
        @test revision_object(rev).category == "news"
    end
end
