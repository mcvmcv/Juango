# Specific querysets (src/specific_queryset.jl): Wagtail's TestSpecificQuery (wagtail/tests/test_page_queryset.py), its
# defer_streamfields tests, and test_page_model.py's specific / specific_deferred cached property tests. Wagtail's
# test_specific.json fixture is built here under its own page, /spec/ (with the same types and the same live pages), so
# the query counts are Wagtail's. Left out: test_specific_query_with_alias's subscriber annotation (here an annotation
# of the pages' own key) and the search tests (cms_search_pages.jl).
# julia --project=test lib/JuangoCMS/test/cms_specific.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsSpecificTests
using Juango, JuangoCMS
@model struct SpecStreamPage <: Page
    body = StreamField([:text => CharBlock(), :rich_text => RichTextBlock()])
    Meta(app_label = "cmstests", table = "cmstests_specstreampage")
end
end # module CmsSpecificTests
const SPT = CmsSpecificTests

redirect_stdout(devnull) do
    ms = Any[SPT.SpecStreamPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

"""
Wagtail's test_specific.json, under /spec/ instead of /home/ (a Page): about-us and other (SimplePages), events (an
EventIndex) with christmas (live), someone-elses-event and tentative-unpublished-event (EventPages), and special-event
(an EventPage) under other. Every EventPage has the fixture's image as its feed image.
"""
function spec_tree()
    img = get(objects(JuangoCMS.Image); id = 1)
    spec = add_child!(get(objects(Page); id = 1), Page(; title = "Spec", slug = "spec"))
    ev(t, s, live) = CmsTests.EventPage(; title = t, slug = s, live = live, date_from = Date(2014, 12, 25), audience = "public",
                                        location = "The North Pole", cost = "Free", feed_image = img)
    add_child!(spec, CmsTests.SimplePage(; title = "About us", slug = "about-us", content = "About"))
    events = add_child!(spec, CmsTests.EventIndex(; title = "Events", slug = "events"))
    add_child!(events, ev("Christmas", "christmas", true))
    add_child!(events, ev("Someone else's event", "someone-elses-event", false))
    add_child!(events, ev("Tentative Unpublished Event", "tentative-unpublished-event", false))
    other = add_child!(spec, CmsTests.SimplePage(; title = "Other", slug = "other", content = "Other"))
    add_child!(other, ev("Special event", "special-event", true))
    spec
end
spec_pages(spec) = descendant_of(objects(Page), spec; inclusive = true)
spec_at(p) = get(objects(Page); url_path = "/spec/" * p)

@testset "wagtail test_page_queryset: TestSpecificQuery" begin
    cms_block() do
        spec = spec_tree()
        root = spec_at("")
        live_pages = specific(live(spec_pages(spec)))
        live_annotated = Juango.annotate(specific(live(spec_pages(spec))); count = Juango.Count("id"))

        local qs, pages                                                                              # test_specific
        @test nq(() -> (qs = specific(get_descendants(root)))) == 0                                  # (lazy)
        @test nq(() -> (pages = collect(qs))) == 4          # (the pages, then each type's: EventIndex, EventPage, SimplePage)
        @test pages isa Vector && length(pages) == 7
        for p in pages
            @test typeof(p) === specific_class(p)
            @test nq(() -> @test specific(p) === p) == 0
        end

        expected = [specific(spec_at("other/special-event/")), specific(spec_at("other/")), specific(spec_at("events/christmas/"))]
        @test nq(() -> (qs = specific(order_by(live(objects(Page)), "-url_path"))[1:3])) == 0      # test_filtering_before_specific
        # (Wagtail's whole fixture ordered by url_path: /spec/'s pages here)
        qs = specific(order_by(live(spec_pages(spec)), "-url_path")[1:3])
        @test nq(() -> (pages = collect(qs))) == 3                                                   # (EventPage, SimplePage)
        @test pages == expected && [typeof(p) for p in pages] == [CmsTests.EventPage, CmsTests.SimplePage, CmsTests.EventPage]
        @test nq(() -> (qs = order_by(live(specific(spec_pages(spec))), "-url_path")[1:3])) == 0    # test_filtering_after_specific
        @test nq(() -> (pages = collect(qs))) == 3
        @test pages == expected

        @test nq(() -> @test length(collect(live_pages)) == 6) == 4                                  # test_specific_query_with_annotations_performs_no_additional_queries
        @test nq(() -> @test length(collect(live_annotated)) == 6) == 4
        @test all(p -> p.count == 1, collect(live_annotated))                                       # test_specific_query_with_annotation
        @test first(live_annotated).count == 1 && last(live_annotated).count == 1
        @test typeof(first(order_by(live_annotated, "-url_path"))) === CmsTests.EventPage

        evq = of_type(spec_pages(spec), CmsTests.EventPage)                                         # test_specific_subquery_select_related
        @test nq(() -> (pages = collect(Juango.select_related(specific(evq), "feed_image"; for_specific_subqueries = true)))) == 2
        @test length(pages) == 4
        @test nq(() -> foreach(p -> @test(p.feed_image !== nothing), pages)) == 0
        @test_throws ArgumentError Juango.select_related(specific(objects(Page)); for_specific_subqueries = true)   # ..._without_fields
        q = Juango.select_related(Juango.select_related(specific(evq), "feed_image"; for_specific_subqueries = true), nothing;   # ..._negation
                                  for_specific_subqueries = true)
        @test nq(() -> (pages = collect(q))) == 2
        @test nq(() -> foreach(p -> @test(p.feed_image !== nothing), pages)) == 4

        @test nq(() -> (pages = collect(Juango.prefetch_related(specific(evq), "categories"; for_specific_subqueries = true)))) == 3   # test_specific_subquery_prefetch_related
        @test length(pages) == 4
        @test nq(() -> foreach(p -> @test(isempty(collect(p.categories))), pages)) == 0
        @test_throws ArgumentError Juango.prefetch_related(specific(objects(Page)); for_specific_subqueries = true)  # ..._without_lookups
        q = Juango.prefetch_related(Juango.prefetch_related(specific(evq), "categories"; for_specific_subqueries = true), nothing;   # ..._negation
                                    for_specific_subqueries = true)
        @test nq(() -> (pages = collect(q))) == 2
        @test nq(() -> foreach(p -> @test(isempty(collect(p.categories))), pages)) == 4

        q = Juango.prefetch_related(Juango.select_related(specific(evq), "feed_image"; for_specific_subqueries = true),   # test_specific_subquery_select_related_and_prefetch_related
                                    "feed_image__renditions"; for_specific_subqueries = true)
        @test nq(() -> (pages = collect(q))) == 3
        @test nq(() -> foreach(p -> @test(p.feed_image !== nothing && isempty(collect(p.feed_image.renditions))), pages)) == 0

        # test_specific_query_with_alias (an alias ordered by: the query runs)
        @test length(collect(order_by(Juango.alias(specific(live(spec_pages(spec))); n = Juango.Count("id")), "n"))) == 6

        # test_specific_query_with_iterator: the same pages in chunks, a query per type in each chunk
        # (in tree order, as Wagtail's pages come by treebeard's default ordering: an iterator adds no ORDER BY of its own)
        in_order = order_by(live_annotated, "path")
        bench = collect(in_order)
        @test nq(() -> @test(collect(Juango.iterator(in_order)) == bench)) == 4
        @test nq(() -> @test(collect(Juango.iterator(in_order; chunk_size = 5)) == bench)) == 5   # (the rows, then [Page, Simple, EventIndex, Event, Simple]: 3, [Event]: 1)
        @test nq(() -> @test(collect(Juango.iterator(in_order; chunk_size = 2)) == bench)) == 6  # (the rows, then [Page, Simple]: 1, [EventIndex, Event]: 2, [Simple, Event]: 2)
        sliced = Juango.annotate(specific(live(spec_pages(spec))); count = Juango.Count("id"))[3:6]   # (a slice of one not read yet: a query)
        @test sliced isa SpecificQuerySet
        @test live_annotated[3:6] isa Vector                                                            # (of one read already: its objects)                                                                 # test_top_and_bottom_sliced_specific_query_with_iterator
        bench = collect(sliced)
        @test length(bench) == 4 && collect(Juango.iterator(sliced; chunk_size = 3)) == bench

        # (the queryset's other uses: count, exists, get, values_list; read once, then kept)
        q = specific(spec_pages(spec))
        @test count(q) == 8 && exists(q) && !isempty(q)
        @test typeof(get(q; url_path = "/spec/events/")) === CmsTests.EventIndex
        @test Set(values_list(q, :url_path; flat = true)) == Set(values_list(spec_pages(spec), :url_path; flat = true))
        collect(q)
        @test nq(() -> (length(q); q[2]; count(q))) == 0
        @test is_specific(q) && !is_specific(defer_streamfields(spec_pages(spec)))

        # test_specific_gracefully_handles_missing_models: a page whose type is gone stays a Page
        missing_ct = create(Juango.ContentType; app_label = "cmstests", model = "missingpage")
        update!(filter(objects(Page); url_path = "/spec/events/"); content_type = missing_ct)
        pages = collect(specific(get_children(spec_at(""))))
        @test [(p.url_path, typeof(p)) for p in pages] == [("/spec/about-us/", CmsTests.SimplePage), ("/spec/events/", Page), ("/spec/other/", CmsTests.SimplePage)]
    end
    cms_block() do
        # test_specific_gracefully_handles_missing_rows: a page whose type's row is gone stays a Page (with a warning)
        spec = spec_tree()
        Juango.execute("DELETE FROM cmstests_simplepage WHERE id = ?", Any[spec_at("about-us/").id])
        pages = @test_logs (:warn, r"Specific versions of the following items could not be found") match_mode = :any collect(specific(get_children(spec_at(""))))
        @test [typeof(p) for p in pages] == [Page, CmsTests.EventIndex, CmsTests.SimplePage]
    end
    cms_block() do
        # test_deferred_specific_query
        spec = spec_tree()
        root = spec_at("")
        add_child!(root, SPT.SpecStreamPage(; title = "stream page", slug = "stream-page", body = """[{"type": "text", "value": "foo"}]"""))
        local qs, pages
        @test nq(() -> (qs = specific(get_descendants(root); defer = true))) == 0
        @test nq(() -> (pages = collect(qs))) == 1
        @test pages isa Vector && length(pages) == 8
        for p in pages
            @test typeof(p) === specific_class(p)
            @test nq(() -> @test specific(p) === p) == 0
        end
        christmas = only(p for p in pages if p.slug == "christmas")
        stream = pages[end]
        @test typeof(stream) === SPT.SpecStreamPage
        @test nq(() -> (christmas.location; stream.body)) == 2                                       # (their own fields are deferred)
        @test christmas.location == "The North Pole" && stream.body[1].value == "foo"
    end
end

@testset "wagtail: defer_streamfields, specific and specific_deferred cached properties" begin
    cms_block() do
        root = get(objects(Page); id = 2)
        add_child!(root, SPT.SpecStreamPage(; title = "stream page", slug = "stream-page", body = """[{"type": "text", "value": "foo"}]"""))
        for page in defer_streamfields(objects(SPT.SpecStreamPage))                                  # test_defer_streamfields_without_specific
            @test !haskey(getfield(page, :_data), :body)
            @test nq(() -> page.body) == 1
        end
        for page in specific(defer_streamfields(exact_type(objects(Page), SPT.SpecStreamPage)))      # test_defer_streamfields_with_specific
            @test typeof(page) === SPT.SpecStreamPage
            @test !haskey(getfield(page, :_data), :body)
            @test nq(() -> page.body) == 1
        end
        for page in defer_streamfields(specific(exact_type(objects(Page), SPT.SpecStreamPage)))      # (either order)
            @test typeof(page) === SPT.SpecStreamPage && !haskey(getfield(page, :_data), :body)
        end

        # test_page_model.py: test_specific_cached_property
        page = get(objects(Page); url_path = "/home/about-us/")
        local r1, r2, r3
        @test nq(() -> (r1 = specific(page); r2 = specific(page); r3 = specific(page))) == 1
        @test r1 === r2 === r3 && r1 isa CmsTests.SimplePage
        @test nq(() -> @test !isempty(r1.content)) == 0
        # test_specific_deferred_cached_property
        page = get(objects(Page); url_path = "/home/about-us/")
        @test nq(() -> (r1 = JuangoCMS.specific_deferred(page); r2 = page.specific_deferred; r3 = JuangoCMS.specific_deferred(page))) == 0
        @test r1 === r2 === r3 && r1 isa CmsTests.SimplePage
        @test nq(() -> @test !isempty(r1.content)) == 1

        # (a specific queryset in a template: iterated, counted)
        out = string(Juango.render(Juango.Template("{% for p in pages %}{{ p.title }};{% endfor %}{{ pages.count }}"),
                                   Dict{String,Any}("pages" => specific(order_by(child_of(objects(Page), get(objects(Page); id = 3)), "path")))))
        @test startswith(out, "Christmas;") && endswith(out, "6")
    end
end
