# REST framework pagination (#541): PageNumberPagination, LimitOffsetPagination and CursorPagination with DRF's
# options, custom paginations, the browsable API's page controls and the paged OpenAPI schema. Ported from DRF's
# tests/test_pagination.py, for what Juango builds.
# julia --project=test lib/JuangoREST/test/drf_pagination.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST

@model struct DrfpCursorRow
    created = IntegerField()
    Meta(table = "drfp_cursorrow", app_label = "drfp")
end
@model struct DrfpItem
    name = CharField(max_length = 20)
    rank = IntegerField()
    Meta(table = "drfp_item", app_label = "drfp", ordering = ["id"])
end
redirect_stdout(devnull) do
    ms = [DrfpCursorRow, DrfpItem]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

drfp_json(r) = Juango.JSON.parse(text(r))
drfp_req(url) = get(RequestFactory(), url)
"A pagination's page and its answer's data, as DRF's tests take them."
function drfp_page(p, qs, url)
    page = paginate_queryset(p, qs, drfp_req(url))
    page, page === nothing ? nothing : drfp_json(get_paginated_response(p, page))
end

"DRF's LinkHeaderPagination (the docs' header-based pagination): a PageNumberPagination inside, the links in a header."
struct DrfpLinkHeaderPagination <: BasePagination
    pages::PageNumberPagination
end
DrfpLinkHeaderPagination() = DrfpLinkHeaderPagination(PageNumberPagination(page_size = 2))
JuangoREST.paginate_queryset(p::DrfpLinkHeaderPagination, qs, req, view = nothing) = paginate_queryset(p.pages, qs, req, view)
function JuangoREST.get_paginated_response(p::DrfpLinkHeaderPagination, data)
    links = String[]
    (u = get_next_link(p.pages)) === nothing || push!(links, "<$u>; rel=\"next\"")
    (u = get_previous_link(p.pages)) === nothing || push!(links, "<$u>; rel=\"prev\"")
    r = JsonResponse(data)
    isempty(links) || setheader!(r, "Link", join(links, ", "))
    r
end

@testset "REST pagination: integration (DRF's TestPaginationIntegration, #541)" begin
    basic = PageNumberPagination(page_size = 5, page_size_query_param = "page_size", max_page_size = 20)
    evens = (qs, req, view) -> filter(iseven, qs)
    listed = req -> begin
        qs = filter_queryset(req, get_queryset(req))
        page = paginate_queryset(req, qs)
        page === nothing ? collect(qs) : get_paginated_response(req, page)
    end
    view = ListAPIView(; queryset = 1:100, filter_backends = [evens], pagination = basic, list = listed)
    unpaged = ListAPIView(; queryset = 1:100, pagination = false, list = listed)
    override_settings(ROOT_URLCONF = [path("", view), path("unpaged/", unpaged)]) do
        c = Client()
        d(u) = drfp_json(get(c, u))
        @test d("/?page=2") == Dict("results" => [12, 14, 16, 18, 20], "previous" => "http://testserver/",
                                    "next" => "http://testserver/?page=3", "count" => 50)
        # (test_setting_page_size, _over_maximum, _to_zero)
        @test d("/?page_size=10") == Dict("results" => collect(2:2:20), "previous" => nothing,
                                          "next" => "http://testserver/?page=2&page_size=10", "count" => 50)
        @test d("/?page_size=1000") == Dict("results" => collect(2:2:40), "previous" => nothing,
                                            "next" => "http://testserver/?page=2&page_size=1000", "count" => 50)
        @test d("/?page_size=0") == Dict("results" => [2, 4, 6, 8, 10], "previous" => nothing,
                                         "next" => "http://testserver/?page=2&page_size=0", "count" => 50)
        # (test_additional_query_params_are_preserved, test_empty_query_params_are_preserved)
        @test d("/?page=2&filter=even") == Dict("results" => [12, 14, 16, 18, 20], "previous" => "http://testserver/?filter=even",
                                                "next" => "http://testserver/?filter=even&page=3", "count" => 50)
        @test d("/?page=2&filter=") == Dict("results" => [12, 14, 16, 18, 20], "previous" => "http://testserver/?filter=",
                                            "next" => "http://testserver/?filter=&page=3", "count" => 50)
        # (test_404_not_found_for_zero_page, _for_invalid_page)
        for pg in ("0", "invalid")
            r = get(c, "/?page=$pg")
            @test r.status == 404 && drfp_json(r) == Dict("detail" => "Invalid page.")
        end
        # (TestPaginationDisabledIntegration)
        @test d("/unpaged/?page=2") == collect(1:100)
    end
end

@testset "REST pagination: PageNumberPagination (DRF's TestPageNumberPagination, #541)" begin
    p = PageNumberPagination(page_size = 5)
    qs = 1:100
    for url in ("/", "/?page=")                                    # (test_no_page_number)
        page, content = drfp_page(p, qs, url)
        @test page == [1, 2, 3, 4, 5]
        @test content == Dict("results" => [1, 2, 3, 4, 5], "previous" => nothing, "next" => "http://testserver/?page=2", "count" => 100)
        @test get_html_context(p) == Dict("previous_url" => nothing, "next_url" => "http://testserver/?page=2",
            "page_links" => [PageLink("http://testserver/", 1, true, false), PageLink("http://testserver/?page=2", 2, false, false),
                             PageLink("http://testserver/?page=3", 3, false, false), PAGE_BREAK,
                             PageLink("http://testserver/?page=20", 20, false, false)])
        @test p.display_page_controls && to_html(p) isa String
    end
    page, content = drfp_page(p, qs, "/?page=2")                  # (test_second_page)
    @test page == collect(6:10) && content["previous"] == "http://testserver/" && content["next"] == "http://testserver/?page=3"
    @test get_html_context(p)["page_links"] == [PageLink("http://testserver/", 1, false, false), PageLink("http://testserver/?page=2", 2, true, false),
                                                PageLink("http://testserver/?page=3", 3, false, false), PAGE_BREAK,
                                                PageLink("http://testserver/?page=20", 20, false, false)]
    page, content = drfp_page(p, qs, "/?page=last")               # (test_last_page)
    @test page == collect(96:100) && content == Dict("results" => collect(96:100), "previous" => "http://testserver/?page=19",
                                                     "next" => nothing, "count" => 100)
    @test get_html_context(p)["page_links"] == [PageLink("http://testserver/", 1, false, false), PAGE_BREAK,
                                                PageLink("http://testserver/?page=18", 18, false, false),
                                                PageLink("http://testserver/?page=19", 19, false, false),
                                                PageLink("http://testserver/?page=20", 20, true, false)]
    @test_throws NotFound paginate_queryset(p, qs, drfp_req("/?page=invalid"))    # (test_invalid_page)
    # (test_get_paginated_response_schema)
    unpaged = Dict("type" => "object", "item" => Dict("properties" => Dict("test-property" => Dict("type" => "integer"))))
    @test get_paginated_response_schema(p, unpaged) == Dict("type" => "object", "required" => ["count", "results"], "properties" => Dict(
        "count" => Dict("type" => "integer", "example" => 123),
        "next" => Dict("type" => "string", "nullable" => true, "format" => "uri", "example" => "http://api.example.org/accounts/?page=4"),
        "previous" => Dict("type" => "string", "nullable" => true, "format" => "uri", "example" => "http://api.example.org/accounts/?page=2"),
        "results" => unpaged))
    # (TestPageNumberPaginationOverride: django_paginator_class, here one whose count is 1)
    one = PageNumberPagination(page_size = 5, django_paginator_class = (items, n) -> Juango.Paginator(items, n, 1, 1))
    page, content = drfp_page(one, qs, "/")
    @test page == [1] && content == Dict("results" => [1], "previous" => nothing, "next" => nothing, "count" => 1)
    @test get_html_context(one) == Dict("previous_url" => nothing, "next_url" => nothing,
                                        "page_links" => [PageLink("http://testserver/", 1, true, false)])
    @test !one.display_page_controls && to_html(one) isa String
    @test_throws NotFound paginate_queryset(one, qs, drfp_req("/?page=invalid"))
    # page_query_param, last_page_strings, invalid_page_message (DRF's class attributes)
    q = PageNumberPagination(page_size = 10, page_query_param = "p", last_page_strings = ("end", "final"),
                             invalid_page_message = "No page {page_number}: {message}")
    page, content = drfp_page(q, qs, "/?p=final&x=1")
    @test page == collect(91:100) && content["previous"] == "http://testserver/?p=9&x=1"
    @test drfp_page(q, qs, "/?p=end")[1] == collect(91:100)
    e = try paginate_queryset(q, qs, drfp_req("/?p=last")); nothing catch e; e end          # ("last" isn't one of them)
    @test e isa NotFound && e.detail == "No page last: That page number is not an integer"
    e = try paginate_queryset(q, qs, drfp_req("/?p=99")); nothing catch e; e end
    @test e isa NotFound && e.detail == "No page 99: That page contains no results"
    # template: nothing shows no controls; a template's name draws them from get_html_context
    nt = PageNumberPagination(page_size = 5, template = nothing); paginate_queryset(nt, qs, drfp_req("/"))
    @test !nt.display_page_controls && to_html(nt) == ""
    paginate_queryset(p, qs, drfp_req("/?page=last"))
    html = to_html(p)
    @test occursin("href=\"http://testserver/?page=19\"", html) && occursin("class=\"active\"", html) && occursin("&hellip;", html)
end

@testset "REST pagination: LimitOffsetPagination (DRF's TestLimitOffset, #541)" begin
    p = LimitOffsetPagination(default_limit = 10, max_limit = 15)
    qs = 1:100
    L(url, n) = PageLink(url, n, false, false)
    A(url, n) = PageLink(url, n, true, false)
    page, content = drfp_page(p, qs, "/?limit=5")                   # (test_no_offset)
    @test page == collect(1:5) && content == Dict("results" => collect(1:5), "previous" => nothing,
                                                  "next" => "http://testserver/?limit=5&offset=5", "count" => 100)
    @test get_html_context(p) == Dict("previous_url" => nothing, "next_url" => "http://testserver/?limit=5&offset=5",
        "page_links" => [A("http://testserver/?limit=5", 1), L("http://testserver/?limit=5&offset=5", 2),
                         L("http://testserver/?limit=5&offset=10", 3), PAGE_BREAK, L("http://testserver/?limit=5&offset=95", 20)])
    @test p.display_page_controls && to_html(p) isa String
    # (test_pagination_not_applied_if_limit_or_default_limit_not_set)
    @test paginate_queryset(LimitOffsetPagination(default_limit = nothing), qs, drfp_req("/")) === nothing
    page, content = drfp_page(p, qs, "/?limit=5&offset=1")          # (test_single_offset)
    @test page == collect(2:6) && content["previous"] == "http://testserver/?limit=5" && content["next"] == "http://testserver/?limit=5&offset=6"
    @test get_html_context(p)["page_links"] == [L("http://testserver/?limit=5", 1), A("http://testserver/?limit=5&offset=1", 2),
                                                L("http://testserver/?limit=5&offset=6", 3), PAGE_BREAK, L("http://testserver/?limit=5&offset=96", 21)]
    page, content = drfp_page(p, qs, "/?limit=5&offset=5")          # (test_first_offset)
    @test page == collect(6:10) && content["previous"] == "http://testserver/?limit=5" && content["next"] == "http://testserver/?limit=5&offset=10"
    page, content = drfp_page(p, qs, "/?limit=5&offset=10")         # (test_middle_offset)
    @test page == collect(11:15) && content["previous"] == "http://testserver/?limit=5&offset=5"
    @test get_html_context(p)["page_links"] == [L("http://testserver/?limit=5", 1), L("http://testserver/?limit=5&offset=5", 2),
                                                A("http://testserver/?limit=5&offset=10", 3), L("http://testserver/?limit=5&offset=15", 4),
                                                PAGE_BREAK, L("http://testserver/?limit=5&offset=95", 20)]
    page, content = drfp_page(p, qs, "/?limit=5&offset=95")         # (test_ending_offset)
    @test page == collect(96:100) && content["previous"] == "http://testserver/?limit=5&offset=90" && content["next"] === nothing
    @test get_html_context(p)["page_links"] == [L("http://testserver/?limit=5", 1), PAGE_BREAK, L("http://testserver/?limit=5&offset=85", 18),
                                                L("http://testserver/?limit=5&offset=90", 19), A("http://testserver/?limit=5&offset=95", 20)]
    page, content = drfp_page(p, qs, "/?limit=5&offset=1000")       # (test_erroneous_offset)
    @test page == [] && get_html_context(p) isa Dict
    @test drfp_page(p, qs, "/?limit=5&offset=invalid")[1] == collect(1:5)          # (test_invalid_offset)
    for url in ("/?limit=invalid&offset=0", "/?limit=0&offset=0")                # (test_invalid_limit, test_zero_limit)
        page, content = drfp_page(p, qs, url)
        @test page == collect(1:10) && content["next"] == "http://testserver/?limit=10&offset=10"
    end
    page, content = drfp_page(p, qs, "/?limit=11235&offset=50")     # (test_max_limit)
    @test page == collect(51:65) && content["next"] == "http://testserver/?limit=15&offset=65" &&
          content["previous"] == "http://testserver/?limit=15&offset=35"
    unpaged = Dict("type" => "object")
    s = get_paginated_response_schema(p, unpaged)                   # (test_get_paginated_response_schema)
    @test s["required"] == ["count", "results"] && s["properties"]["results"] == unpaged &&
          s["properties"]["next"]["example"] == "http://api.example.org/accounts/?offset=400&limit=100" &&
          s["properties"]["previous"]["example"] == "http://api.example.org/accounts/?offset=200&limit=100"
    # its query parameters' names (DRF's limit_query_param, offset_query_param)
    q = LimitOffsetPagination(default_limit = 3, limit_query_param = "n", offset_query_param = "from")
    page, content = drfp_page(q, qs, "/?n=4&from=8")
    @test page == collect(9:12) && content["next"] == "http://testserver/?from=12&n=4" && content["previous"] == "http://testserver/?from=4&n=4"
end

@testset "REST pagination: displayed page numbers (DRF's test_get_displayed_page_numbers, #541)" begin
    dp(a, b) = JuangoREST.displayed_page_numbers(a, b)
    for i in 1:5
        @test dp(i, 5) == [1, 2, 3, 4, 5]
    end
    N = nothing
    @test [dp(i, 6) for i in 1:6] == [[1, 2, 3, N, 6], [1, 2, 3, N, 6], [1, 2, 3, 4, 5, 6], [1, 2, 3, 4, 5, 6], [1, N, 4, 5, 6], [1, N, 4, 5, 6]]
    @test [dp(i, 7) for i in 1:7] == [[1, 2, 3, N, 7], [1, 2, 3, N, 7], [1, 2, 3, 4, N, 7], [1, 2, 3, 4, 5, 6, 7], [1, N, 4, 5, 6, 7],
                                      [1, N, 5, 6, 7], [1, N, 5, 6, 7]]
    @test [dp(i, 8) for i in 1:8] == [[1, 2, 3, N, 8], [1, 2, 3, N, 8], [1, 2, 3, 4, N, 8], [1, 2, 3, 4, 5, N, 8], [1, N, 4, 5, 6, 7, 8],
                                      [1, N, 5, 6, 7, 8], [1, N, 6, 7, 8], [1, N, 6, 7, 8]]
    @test [dp(i, 9) for i in 1:9] == [[1, 2, 3, N, 9], [1, 2, 3, N, 9], [1, 2, 3, 4, N, 9], [1, 2, 3, 4, 5, N, 9], [1, N, 4, 5, 6, N, 9],
                                      [1, N, 5, 6, 7, 8, 9], [1, N, 6, 7, 8, 9], [1, N, 7, 8, 9], [1, N, 7, 8, 9]]
end

@testset "REST pagination: CursorPagination (DRF's TestCursorPaginationWithValueQueryset, #541)" begin
    port_block() do
        for i in [1, 1, 1, 1, 1, 1, 2, 3, 4, 4, 4, 4, 5, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 9, 9, 9, 9, 9, 9]
            create(DrfpCursorRow; created = i)
        end
        p = CursorPagination(page_size = 5, page_size_query_param = "page_size", max_page_size = 20, ordering = "created")
        for (label, qs, val) in (("models", objects(DrfpCursorRow), o -> o.created), ("values()", values(objects(DrfpCursorRow)), o -> JuangoREST.cursor_value(o, "created")))
            vals(url) = (pg = paginate_queryset(p, qs, drfp_req(url)); [val(o) for o in pg])
            # (DRF's get_pages: the page, the pages its links lead to, and the links)
            function pages(url)
                cur = vals(url)
                nxt, prv = get_next_link(p), get_previous_link(p)
                (prv === nothing ? nothing : vals(prv), cur, nxt === nothing ? nothing : vals(nxt), prv, nxt)
            end
            # (test_invalid_cursor)
            @test_throws NotFound paginate_queryset(p, qs, drfp_req("/?cursor=123"))
            # (test_cursor_pagination: the same pages as DRF's, without its "paging artifacts": the primary key breaks
            # ties, so a page's previous page is the one before it)
            for start in ("/", "/?page_size=0", "/?page_size=-5")      # (_with_page_size_zero, _negative: the default size)
                prev, cur, nxt, purl, nurl = pages(start)
                @test prev === nothing && cur == [1, 1, 1, 1, 1] && nxt == [1, 2, 3, 4, 4]
                expected = [[1, 1, 1, 1, 1], [1, 2, 3, 4, 4], [4, 4, 5, 6, 7], [7, 7, 7, 7, 7], [7, 7, 7, 8, 9], [9, 9, 9, 9, 9]]
                for i in 2:6
                    prev, cur, nxt, purl, nurl = pages(nurl)
                    @test (label, prev, cur, nxt) == (label, expected[i-1], expected[i], i == 6 ? nothing : expected[i+1])
                end
                for i in 5:-1:1
                    prev, cur, nxt, purl, nurl = pages(purl)
                    @test (label, prev, cur, nxt) == (label, i == 1 ? nothing : expected[i-1], expected[i], expected[i+1])
                end
            end
            @test to_html(p) isa String
            # (test_cursor_pagination_with_page_size, _over_limit)
            for url in ("/?page_size=20", "/?page_size=30")
                prev, cur, nxt, purl, nurl = pages(url)
                @test prev === nothing && cur == [1, 1, 1, 1, 1, 1, 2, 3, 4, 4, 4, 4, 5, 6, 7, 7, 7, 7, 7, 7] && nxt == [7, 7, 7, 8, 9, 9, 9, 9, 9, 9]
                prev, cur, nxt, purl, nurl = pages(nurl)
                @test prev == [1, 1, 1, 1, 1, 1, 2, 3, 4, 4, 4, 4, 5, 6, 7, 7, 7, 7, 7, 7] && cur == [7, 7, 7, 8, 9, 9, 9, 9, 9, 9] && nxt === nothing
            end
            # (test_cursor_pagination_current_page_empty_forward: a cursor past the last row, as left by deleted rows)
            paginate_queryset(p, qs, drfp_req("/"))
            url = JuangoREST.cursor_link(p, false, [100])
            prev, cur, nxt, purl, nurl = pages(url)
            @test cur == [] && purl !== nothing
            prev, cur, nxt, purl, nurl = pages(purl)
            @test prev == [7, 7, 7, 8, 9] && cur == [9, 9, 9, 9, 9] && nxt == [] && purl !== nothing && nurl !== nothing
            # (test_cursor_pagination_current_page_empty_reverse; DRF's previous page is [7, 7, 7, 7, 8], an artifact)
            url = JuangoREST.cursor_link(p, true, [100])
            prev, cur, nxt, purl, nurl = pages(url)
            prev, cur, nxt, purl, nurl = pages(nurl)
            @test prev == [9, 9, 9, 9, 9] && cur == [] && nxt === nothing && purl !== nothing && nurl === nothing
        end
        # (test_get_paginated_response_schema)
        s = get_paginated_response_schema(p, Dict("type" => "object"))
        @test s == Dict("type" => "object", "required" => ["results"], "properties" => Dict(
            "next" => Dict("type" => "string", "nullable" => true, "format" => "uri", "example" => "http://api.example.org/accounts/?cursor=cD00ODY%3D"),
            "previous" => Dict("type" => "string", "nullable" => true, "format" => "uri", "example" => "http://api.example.org/accounts/?cursor=cj0xJnA9NDg3"),
            "results" => Dict("type" => "object")))
        # (test_use_with_ordering_filter, _without_ordering_default_value: the view's OrderingFilter gives the ordering)
        vs = GenericViewSet(DrfpCursorRow; ordering_fields = [:username, :created], ordering = ["created"])
        o(url, v) = get_ordering(CursorPagination(ordering = "-created"), drfp_req(url), [], v)
        @test o("/?ordering=username", vs) == ["username"] && o("/?ordering=-username", vs) == ["-username"] && o("/?ordering=invalid", vs) == ["created"]
        vs2 = GenericViewSet(DrfpCursorRow; ordering_fields = [:username, :created])
        o2(url) = get_ordering(CursorPagination(ordering = "created"), drfp_req(url), [], vs2)
        @test o2("/") == ["created"] && o2("/?ordering=username") == ["username"] && o2("/?ordering=invalid") == ["created"]
        @test_throws ArgumentError get_ordering(CursorPagination(ordering = "plate__name"), drfp_req("/"), [], nothing)
    end
end

@testset "REST pagination: viewsets, custom paginations, OpenAPI and the browsable API (#541)" begin
    port_block() do
        for (n, r) in (("a", 3), ("b", 1), ("c", 2), ("d", 1), ("e", 3), ("f", 2), ("g", 1))
            create(DrfpItem; name = n, rank = r)
        end
        S = ModelSerializer(DrfpItem; fields = [:id, :name, :rank])
        api = API(title = "Pages", renderers = [JSONRenderer(), BrowsableAPIRenderer()])
        # a cursor over two fields (and the primary key)
        add_viewset!(api, "bycursor", ModelViewSet(DrfpItem; serializer = S, actions = [:list],
                                                    pagination = CursorPagination(page_size = 3, ordering = ["-rank", "name"])))
        # the cursor follows the viewset's OrderingFilter
        add_viewset!(api, "ordered", ModelViewSet(DrfpItem; basename = "ordered", serializer = S, actions = [:list], ordering_fields = [:name, :rank],
                                                   pagination = CursorPagination(page_size = 4, ordering = "rank")))
        # a pagination of one's own (DRF's header-based pagination), given as a type
        add_viewset!(api, "linked", ModelViewSet(DrfpItem; basename = "linked", serializer = S, actions = [:list], pagination = DrfpLinkHeaderPagination))
        # an action paging a list of its own (DRF's paginate_queryset / get_paginated_response in an @action)
        vs = ModelViewSet(DrfpItem; basename = "act", serializer = S, actions = [:list], pagination = LimitOffsetPagination(default_limit = 2))
        action!(vs, "ranked") do req
            page = paginate_queryset(req, filter(DrfpItem; rank = 1))
            get_paginated_response(req, [x["name"] for x in get_serializer(req, page; many = true).data])
        end
        add_viewset!(api, "act", vs)
        add_viewset!(api, "numbers", ModelViewSet(DrfpItem; basename = "numbers", serializer = S, actions = [:list],
                                                   pagination = PageNumberPagination(page_size = 2)))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            c = Client()
            d(u) = drfp_json(get(c, replace(u, "http://testserver" => "")))
            names(x) = [r["name"] for r in x["results"]]
            p1 = d("/api/bycursor")
            @test names(p1) == ["a", "e", "c"] && !haskey(p1, "count")
            p2 = d(p1["next"]); p3 = d(p2["next"])
            @test names(p2) == ["f", "b", "d"] && names(p3) == ["g"] && p3["next"] === nothing
            @test names(d(p3["previous"])) == ["f", "b", "d"] && names(d(d(p3["previous"])["previous"])) == ["a", "e", "c"]
            o1 = d("/api/ordered?ordering=-name")
            @test names(o1) == ["g", "f", "e", "d"] && occursin("ordering=-name", o1["next"]) && names(d(o1["next"])) == ["c", "b", "a"]
            @test names(d("/api/ordered")) == ["b", "d", "g", "c"]
            r = get(c, "/api/linked?page=2")
            @test [x["name"] for x in drfp_json(r)] == ["c", "d"]
            @test getheader(r, "Link") == "<http://testserver/api/linked?page=3>; rel=\"next\", <http://testserver/api/linked>; rel=\"prev\""
            a = d("/api/act/ranked?limit=2")
            @test a["count"] == 3 && a["results"] == ["b", "d"] && a["next"] == "http://testserver/api/act/ranked?limit=2&offset=2"
            # DEFAULT_PAGINATION_CLASS takes a pagination of one's own too
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_PAGINATION_CLASS" => DrfpLinkHeaderPagination)) do
                api2 = API(title = "Default")
                add_viewset!(api2, "items", ModelViewSet(DrfpItem; serializer = S, actions = [:list]))
                override_settings(ROOT_URLCONF = [path("api2/", api_urls(api2))]) do
                    r2 = get(Client(), "/api2/items")
                    @test length(drfp_json(r2)) == 2 && occursin("rel=\"next\"", getheader(r2, "Link"))
                end
            end
            # the browsable API shows the page controls
            h = text(get(c, "/api/numbers?page=2"; headers = Dict("Accept" => "text/html")))
            @test occursin("<nav class=\"pagination\">", h) && occursin("href=\"http://testserver/api/numbers?page=3\"", h)
            hc = text(get(c, "/api/bycursor"; headers = Dict("Accept" => "text/html")))
            @test occursin("class=\"pager\"", hc) && occursin("Next &raquo;", hc)
            # OpenAPI: a paged list's answer is the pagination's shape (DRF's get_paginated_response_schema)
            sch = openapi_schema(api)["paths"]
            nums = sch["/numbers"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
            @test nums["required"] == ["count", "results"] && nums["properties"]["results"]["type"] == "array"
            cur = sch["/bycursor"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
            @test cur["required"] == ["results"] && !haskey(cur["properties"], "count")
        end
    end
end
