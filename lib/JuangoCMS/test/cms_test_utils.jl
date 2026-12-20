# The test helpers for a project's page types (src/testing.jl: Wagtail's WagtailPageTestCase and
# wagtail.test.utils.form_data), with Wagtail's wagtail/tests/test_tests.py's TestWagtailPageTests and
# TestFormDataHelpers ported, and querydict_from_html. Their page assertions on a RoutablePageTest
# (test_page_assertions.py) are in cms_routable.jl. Left out: test_rich_text_with_alternative_editor (JuangoCMS has one
# rich text editor, whose format is HTML: Wagtail's tests compare Draftail's contentstate JSON), and TestAssertTagInHTML,
# TestDummyExternalStorage and TestPatchedNumberFormat (other helpers).
# julia --project=test lib/JuangoCMS/test/cms_test_utils.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsTestUtilsTests
using Juango, JuangoCMS
"Wagtail's StreamPage (tests/testapp), as test_tests.py posts it."
@model struct TuStreamPage <: Page
    body = StreamField([:text => CharBlock(), :rich_text => RichTextBlock(),
                        :product => StructBlock([:name => CharBlock(), :price => CharBlock()])])
    Meta(app_label = "cmstests", table = "cmstests_tustreampage")
end
"Wagtail's SectionedRichTextPage: rich text sections in an InlinePanel."
@model struct TuSectionedRichTextPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_tusectionedrichtextpage")
end
@model struct TuSectionedRichTextPageSection <: Orderable
    page = ParentalKey(TuSectionedRichTextPage; related_name = :sections, on_delete = :CASCADE)
    body = RichTextField()
    Meta(app_label = "cmstests", table = "cmstests_tusectionedrichtextpagesection")
end
JuangoCMS.model_panels(::Type{TuSectionedRichTextPageSection}) = Any[:body]
JuangoCMS.content_panels(::Type{TuSectionedRichTextPage}) = Panel[TitleFieldPanel(:title), InlinePanel(:sections)]
end # module CmsTestUtilsTests
const TU = CmsTestUtilsTests

redirect_stdout(devnull) do
    ms = Any[TU.TuStreamPage, TU.TuSectionedRichTextPage, TU.TuSectionedRichTextPageSection]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms[1:2])
end

"The message of the AssertionError `f()` throws (nothing when it doesn't)."
tu_failure(f) = try
    f(); nothing
catch e
    e isa AssertionError || rethrow()
    e.msg
end

@testset "wagtail test_tests: TestWagtailPageTests" begin
    cms_block() do
        c = Client(; raise_request_exception = true)
        cms_login(c)                                                    # (WagtailPageTests' setUp logs in)
        root = specific(get(objects(JuangoCMS.Site); is_default_site = true).root_page)
        # test_assert_can_create_at
        @test assert_can_create_at(CT.EventIndex, CT.EventPage)
        @test assert_can_create_at(Page, CT.EventIndex)
        @test assert_can_not_create_at(CT.SimplePage, CT.BusinessChild)
        @test_throws AssertionError assert_can_create_at(CT.SimplePage, CT.BusinessChild)
        @test_throws AssertionError assert_can_not_create_at(CT.EventIndex, CT.EventPage)
        @test tu_failure(() -> assert_can_create_at(CT.SimplePage, CT.BusinessChild; msg = "nope")) == "nope"
        # test_assert_can_create (the fixture has an EventIndex already: Wagtail's test has no fixture)
        @test !exists(filter(objects(CT.EventIndex); title = "Event Index"))
        @test assert_can_create(root, CT.EventIndex, Dict("title" => "Event Index", "intro" => "<p>Event intro</p>"); client = c)
        @test get(objects(CT.EventIndex); title = "Event Index").live
        @test assert_can_create(root, TU.TuStreamPage,
                                Dict("title" => "Flierp", "body-0-type" => "text", "body-0-value" => "Dit is onze mooie text",
                                     "body-0-order" => "0", "body-0-deleted" => "",
                                     "body-1-type" => "rich_text", "body-1-value" => "<p>Dit is onze mooie text in een ferrari</p>",
                                     "body-1-order" => "1", "body-1-deleted" => "",
                                     "body-2-type" => "product", "body-2-value-name" => "pegs", "body-2-value-price" => "a pound",
                                     "body-2-order" => "2", "body-2-deleted" => "", "body-count" => "3"); client = c)
        @test assert_can_create(root, TU.TuSectionedRichTextPage,
                                Dict("title" => "Fight Club", "sections-TOTAL_FORMS" => "2", "sections-INITIAL_FORMS" => "0",
                                     "sections-MIN_NUM_FORMS" => "0", "sections-MAX_NUM_FORMS" => "1000",
                                     "sections-0-body" => "<p>Rule 1: You do not talk about Fight Club</p>", "sections-0-ORDER" => "0",
                                     "sections-0-DELETE" => "",
                                     "sections-1-body" => "<p>Rule 2: You DO NOT talk about Fight Club</p>", "sections-1-ORDER" => "0",
                                     "sections-1-DELETE" => ""); client = c)
        fight = get(objects(TU.TuSectionedRichTextPage); title = "Fight Club")
        @test length(collect(filter(objects(TU.TuSectionedRichTextPageSection); page_id = fight.id))) == 2
        # test_assert_can_create_for_page_without_publish
        @test assert_can_create(root, CT.SimplePage, Dict("title" => "Simple Lorem Page", "content" => "Lorem ipsum dolor sit amet");
                                client = c, publish = false)
        @test !get(objects(Page); title = "Simple Lorem Page").live
        # test_assert_can_create_with_form_helpers (the same, with the form data helpers, end to end)
        delete_page!(get(objects(Page); slug = "event-index"))
        @test !exists(filter(objects(CT.EventIndex); title = "Event Index"))
        @test assert_can_create(root, CT.EventIndex,
                                nested_form_data(Dict("title" => "Event Index", "intro" => rich_text("<p>Event intro</p>"))); client = c)
        @test get(objects(CT.EventIndex); title = "Event Index").intro == "<p>Event intro</p>"
        @test assert_can_create(root, TU.TuStreamPage,
                                nested_form_data(Dict("title" => "Flierp 2",
                                                      "body" => streamfield([("text", "Dit is onze mooie text"),
                                                                             ("rich_text", rich_text("<p>Dit is onze mooie text in een ferrari</p>")),
                                                                             ("product", Dict("name" => "pegs", "price" => "a pound"))]))); client = c)
        sp = get(objects(TU.TuStreamPage); title = "Flierp 2")
        @test [JuangoCMS.block_type(b) for b in sp.body] == ["text", "rich_text", "product"]
        @test assert_can_create(root, TU.TuSectionedRichTextPage,
                                nested_form_data(Dict("title" => "Fight Club 2",
                                                      "sections" => inline_formset([Dict("body" => rich_text("<p>Rule 1: You do not talk about Fight Club</p>")),
                                                                                    Dict("body" => rich_text("<p>Rule 2: You DO NOT talk about Fight Club</p>"))]))); client = c)
        # test_assert_can_create_subpage_rules
        simple = add_child!(root, CT.SimplePage(; title = "Simple Page", slug = "simple", content = "hello"))
        m = tu_failure(() -> assert_can_create(simple, CT.BusinessChild, Dict(); client = c))
        @test m !== nothing && occursin("Can not create a cmstests.businesschild under a cmstests.simplepage", m)
        # test_assert_can_create_validation_error (missing title and content, each field's errors listed; JuangoCMS's editor
        # makes a blank slug from the title, so it has no slug error, as Wagtail's has)
        m = tu_failure(() -> assert_can_create(root, CT.SimplePage, Dict(); client = c))
        @test m !== nothing && startswith(m, "Validation errors found when creating a cmstests.simplepage:\n")
        @test occursin(r"\bcontent:\n    This field is required\.\n[\s\S]*\btitle:\n    This field is required\.", something(m, ""))
        # test_assert_allowed_subpage_types
        @test assert_allowed_subpage_types(CT.BusinessIndex, Set([CT.BusinessChild, CT.BusinessSubIndex]))
        @test assert_allowed_subpage_types(CT.BusinessChild, Set())
        # (every page type can go under Page but those with a parent_page_types rule that leaves it out)
        under_page = Set(T for T in page_models() if any(P -> P === Page, JuangoCMS.clean_parent_page_models(T)))
        @test !any(in(under_page), (CT.BusinessSubIndex, CT.BusinessChild, CT.BusinessNowherePage, CT.SimpleChildPage))
        @test CT.SimplePage in under_page && CT.EventIndex in under_page
        @test assert_allowed_subpage_types(Page, under_page)
        @test_throws AssertionError assert_allowed_subpage_types(CT.BusinessSubIndex, Set([CT.BusinessSubIndex, CT.BusinessChild]))
        # test_assert_allowed_parent_page_types
        @test assert_allowed_parent_page_types(CT.BusinessChild, Set([CT.BusinessIndex, CT.BusinessSubIndex]))
        @test assert_allowed_parent_page_types(CT.BusinessSubIndex, Set([CT.BusinessIndex]))
        # (BusinessIndex can go under every page type without a subpage_types rule that leaves it out)
        over_index = Set(P for P in page_models() if any(T -> T === CT.BusinessIndex, JuangoCMS.clean_subpage_models(P)))
        @test !any(in(over_index), (CT.BusinessSubIndex, CT.BusinessChild, CT.BusinessIndex, CT.SimpleParentPage))
        @test assert_allowed_parent_page_types(CT.BusinessIndex, over_index)
        @test_throws AssertionError assert_allowed_parent_page_types(CT.BusinessSubIndex, Set([CT.BusinessSubIndex, CT.BusinessIndex]))
    end
end

@testset "wagtail test_tests: TestFormDataHelpers" begin
    # test_nested_form_data
    @test nested_form_data(Dict("foo" => "bar", "parent" => Dict("child" => "field"))) == Dict("foo" => "bar", "parent-child" => "field")
    # test_streamfield
    @test nested_form_data(Dict("content" => streamfield([("text", "Hello, world"), ("text", "Goodbye, world"),
                                                          ("coffee", Dict("type" => "latte", "milk" => "soya"))]))) ==
          Dict("content-count" => "3",
               "content-0-type" => "text", "content-0-value" => "Hello, world", "content-0-order" => "0", "content-0-deleted" => "",
               "content-1-type" => "text", "content-1-value" => "Goodbye, world", "content-1-order" => "1", "content-1-deleted" => "",
               "content-2-type" => "coffee", "content-2-value-type" => "latte", "content-2-value-milk" => "soya",
               "content-2-order" => "2", "content-2-deleted" => "")
    # test_inline_formset
    @test nested_form_data(Dict("lines" => inline_formset([Dict("text" => "Hello"), Dict("text" => "World")]))) ==
          Dict("lines-TOTAL_FORMS" => "2", "lines-INITIAL_FORMS" => "0", "lines-MIN_NUM_FORMS" => "0", "lines-MAX_NUM_FORMS" => "1000",
               "lines-0-text" => "Hello", "lines-0-ORDER" => "0", "lines-0-DELETE" => "",
               "lines-1-text" => "World", "lines-1-ORDER" => "1", "lines-1-DELETE" => "")
    @test nested_form_data(Dict("a" => ["x", "y"])) == Dict("a-0" => "x", "a-1" => "y")          # (a vector's items, from 0)
    # test_default_rich_text (the editor's format: HTML)
    @test rich_text("<h2>title</h2><p>para</p>") == "<h2>title</h2><p>para</p>"
    @test rich_text("<p onclick=\"x\">para<script>1</script></p>") == "<p>para1</p>"
    # test_rich_text_with_custom_features (no <h2>: its text stays, without the heading)
    @test rich_text("<h2>title</h2><p>para</p>"; features = ["p"]) == "title<p>para</p>"
    # (test_rich_text_with_alternative_editor: one editor)
    @test_throws ArgumentError rich_text("<p>x</p>"; editor = "custom")
end

@testset "querydict_from_html (Wagtail's form_data)" begin
    html = """<form id="other"><input name="x" value="1"></form>
              <form id="f" method="post">
                <input type="hidden" name="csrfmiddlewaretoken" value="tok">
                <input name="title" value="A &amp; B"><input name="novalue">
                <input type="checkbox" name="tags" value="a" checked><input type="checkbox" name="tags" value="b">
                <input type="checkbox" name="tags" value="c" checked="checked">
                <input type="radio" name="r" value="1"><input type="radio" name="r" value="2" checked>
                <textarea name="body">Some text</textarea>
                <select name="s"><option value="1">One</option><option value="2" selected>Two</option></select>
                <select name="first"><option value="a">A</option><option>B</option></select>
                <select name="m" multiple><option selected>x</option><option value="y" selected>Y</option></select>
              </form>"""
    @test querydict_from_html(html; form_id = "f") ==
          Dict{String,Any}("title" => "A & B", "novalue" => "", "tags" => ["a", "c"], "r" => "2", "body" => "Some text", "s" => "2",
                           "first" => "a", "m" => ["x", "y"])
    @test querydict_from_html(html; form_id = "f", exclude_csrf = false)["csrfmiddlewaretoken"] == "tok"
    @test querydict_from_html(html) == Dict{String,Any}("x" => "1")
    @test querydict_from_html(html; form_index = 1)["title"] == "A & B"
    @test_throws ArgumentError querydict_from_html(html; form_id = "nope")
    @test_throws ArgumentError querydict_from_html(html; form_index = 2)
end
