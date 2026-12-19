# Wagtail's page search tests (wagtail/tests/test_page_search.py, test_search_fields.py, and test_page_queryset.py's
# TestPageQuerySetSearch and TestSpecificQuerySearch): pages indexed as their specific pages, searched through their
# querysets on the fallback backend and the database's own, and the wagtailsearch.W001 check.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SRCH_BT) || include(joinpath(@__DIR__, "cms_search_setup.jl"))

"""
A cms_block (Wagtail's test.json fixture) with the search app installed and `backend` as the default search backend,
the pages indexed (update_index).
"""
function srch_page_block(f, backend)
    srch_reset_fulltext!()          # (a new full-text index on MySQL: InnoDB's ranks, #463)
    cms_block() do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearch"]),
                          WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => backend))) do
            call_command("update_index", "--backend", "default"; stdout = IOBuffer())
            f()
        end
    end
end
srch_page_at(url_path) = JuangoCMS.specific(get(objects(Page); url_path = url_path))
srch_ids(xs) = sort!([(nameof(typeof(x)), x.id) for x in xs])

struct SrchPageDummyBackend <: JuangoCMS.SearchBackend end
const SRCH_PAGE_ADDED = Any[]
JuangoCMS.add_object!(::SrchPageDummyBackend, obj) = push!(SRCH_PAGE_ADDED, obj)
JuangoCMS.delete_object!(::SrchPageDummyBackend, obj) = nothing

@testset "TestInsertOrUpdateObject (pages)" begin
    cms_block() do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearch"]),
                          WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => params -> SrchPageDummyBackend()))) do
            @testset "test_converts_to_specific_page" begin
                root_page = get(objects(Page); id = 1)
                page = add_child!(root_page, CT.SimplePage(; title = "test", slug = "test", content = "test"))
                unspecific_page = get(objects(Page); id = page.id)
                empty!(SRCH_PAGE_ADDED)
                JuangoCMS.insert_or_update_object(unspecific_page)
                # (turned back into its specific page)
                @test length(SRCH_PAGE_ADDED) == 1
                @test SRCH_PAGE_ADDED[1] isa CT.SimplePage && SRCH_PAGE_ADDED[1].id == page.id
            end
        end
    end
end

# PageSearchTests, for each backend (Wagtail's test settings have the database backend; the fallback too here)
for (label, backend) in [("TestDefaultBackend", "database"), ("TestFallbackBackend", "database.fallback")]
    @testset "$label" begin
        srch_page_block(backend) do
            @testset "test_order_by_title" begin
                @test collect(search(order_by(objects(Page), "title"), "blah"; order_by_relevance = false)) isa Vector
            end
            @testset "test_order_by_last_published_at_with_drafts_first" begin
                # (every JuangoCMS database backend takes ordering expressions: HANDLES_ORDER_BY_EXPRESSIONS)
                qs = order_by(objects(Page), Juango.Asc(F(:last_published_at); nulls_first = true))
                @test collect(Juango.autocomplete(qs, "blah"; order_by_relevance = false)) isa Vector
            end
            @testset "test_search_specific_queryset" begin
                @test JuangoCMS.specific(search(objects(Page), "bread")) isa Vector
            end
            @testset "test_search_specific_queryset_with_fields" begin
                @test JuangoCMS.specific(search(objects(Page), "bread"; fields = ["title"])) isa Vector
            end

            # TestPageQuerySetSearch
            @testset "test_search" begin
                pages = search(objects(CT.EventPage), "moon"; fields = ["location"])
                @test count(pages) == 2
                ids = srch_ids(pages)
                @test (:EventPage, srch_page_at("/home/events/tentative-unpublished-event/").id) in ids
                @test (:EventPage, srch_page_at("/home/events/someone-elses-event/").id) in ids
            end
            @testset "test_operators" begin
                @test srch_ids(search(objects(CT.EventPage), "moon ponies"; operator = "and")) ==
                      srch_ids([srch_page_at("/home/events/tentative-unpublished-event/")])
                @test sort([p.url_path for p in search(objects(CT.EventPage), "moon ponies"; operator = "or")]) ==
                      ["/home/events/someone-elses-event/", "/home/events/tentative-unpublished-event/"]
            end
            @testset "test_custom_order" begin
                @test [p.url_path for p in search(order_by(objects(CT.EventPage), "url_path"), "moon"; fields = ["location"], order_by_relevance = false)] ==
                      ["/home/events/someone-elses-event/", "/home/events/tentative-unpublished-event/"]
                @test [p.url_path for p in search(order_by(objects(CT.EventPage), "-url_path"), "moon"; fields = ["location"], order_by_relevance = false)] ==
                      ["/home/events/tentative-unpublished-event/", "/home/events/someone-elses-event/"]
            end

            # TestSpecificQuerySearch (on test.json: JuangoCMS has no test_specific.json)
            @testset "test_specific_query_with_match_all_search_and_annotation" begin
                results = JuangoCMS.specific(annotate_score(search(live(objects(Page)), MATCH_ALL), "_score"))
                @test length(results) > 0
                @test all(r -> haskey(instance_cache(r), :_score) || hasproperty(r, :_score), results)
            end
            @testset "test_specific_query_with_real_search_and_annotation" begin
                results = JuangoCMS.specific(annotate_score(search(live(objects(Page)), "event"), "_score"))
                @test length(results) > 0
                @test all(r -> haskey(instance_cache(r), :_score) || hasproperty(r, :_score), results)
            end
            @testset "test_specific_query_with_search" begin
                # (wagtail#1276: the results of a specific queryset are specific; every live page below depth 2 here,
                # where Wagtail lists test_specific.json's)
                pages = JuangoCMS.specific(search(filter(live(objects(Page)); depth__gt = 2), MATCH_ALL))
                @test srch_ids(pages) == srch_ids(JuangoCMS.specific(filter(live(objects(Page)); depth__gt = 2)))
                @test all(p -> p isa Model && typeof(p) === JuangoCMS.specific_class(p), pages)
            end
        end
    end
end

@testset "TestBaseSearchResults" begin
    @testset "test_get_item_no_results" begin
        # (no results: the slice doesn't search the whole index)
        r = JuangoCMS.SearchResults(nothing, JuangoCMS.SearchQueryCompiler(false, Juango.none(objects(Page)), PlainText("query"), nothing, true))
        obj = r[1:0]
        @test obj.start == 0
        @test obj.stop == 0
    end
end

@testset "TestSearchFields (wagtailsearch.W001)" begin
    # (Wagtail's TaggedPage, TaggedChildPage and TaggedGrandchildPage declare search fields without Page's; here
    # SimplePage is given them for the test, so no page types are added for the other test files)
    w001() = [(T, m) for (T, m) in JuangoCMS.page_search_fields_issues()]
    @test isempty(w001())
    JuangoCMS.with_search_fields(CT.SimplePage, [SearchField(:tags)]) do
        errors = w001()
        @test [T for (T, _) in errors] == Any[CT.SimplePage]
        for (_, e) in errors
            @test e.msg == "Core Page fields missing in `search_fields`"
            @test occursin("Page model search fields `search_fields = Page.search_fields + [...]`", e.hint)
        end
    end
    JuangoCMS.with_search_fields(CT.SimplePage, vcat(search_fields(Page), [SearchField(:tags)])) do
        @test isempty(w001())
    end
    JuangoCMS.with_search_fields(CT.SimplePage, []) do
        @test isempty(w001())        # (no search at all for the type)
    end
end
