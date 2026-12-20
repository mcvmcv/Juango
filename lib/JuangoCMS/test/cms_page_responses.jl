# Serving pages: response media types and the Vary header, the on_serve_page and before_serve_page hooks, the page's
# cache_key and the fragment caching tags ({% wagtailcache %}, {% wagtailpagecache %}), with Wagtail's
# wagtail/tests/test_page_response_variants.py, test_hooks.py's TestServeHooks, test_page_model.py's TestPageCacheKey
# and tests.py's TestWagtailSiteTag, TestWagtailCacheTag and TestWagtailPageCacheTag ported. The routable pages' Vary
# tests are in cms_routable.jl. Left out, each noted where it would be: tests that mock.patch a page type's `serve` or
# `get_vary_headers` (Julia methods can't be patched for a block: an on_serve_page hook stands in for `serve`), and
# test_existing_vary_headers_are_kept's LocaleMiddleware (the test settings have none: a hook's Vary stands in).
# julia --project=test lib/JuangoCMS/test/cms_page_responses.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

"Wagtail's vary_values: the names in a response's Vary header."
pr_vary_values(r) = [String(strip(h)) for h in split(something(getheader(r, "Vary"), ""), ',') if !isempty(strip(h))]
"A GET of / with this Accept header (none for `nothing`), as Wagtail's RequestFactory().get(\"/\", headers=...)."
pr_request(accept) = accept === nothing ? cms_request("/") : cms_request("/"; Accept = accept)
"Run `f` with EventIndex's response_media_types set to `mts` (Wagtail's mock.patch.object(EventIndex, \"response_media_types\", ...))."
function pr_with_media_types(f, mts)
    extra = Juango.modelmeta(CT.EventIndex).extra
    old = extra[:response_media_types]
    extra[:response_media_types] = mts
    try
        f()
    finally
        extra[:response_media_types] = old
    end
end
const PR_MARKDOWN_TYPES = ["text/html", "text/markdown"]

@testset "wagtail test_page_response_variants: TestGetResponseMediaType" begin
    page = CT.EventIndex(; title = "Test")
    media_type(accept, p = page) = get_response_media_type(p, pr_request(accept))
    # test_default_is_html, test_event_index_varies
    @test response_media_types(Page) == ["text/html"]
    @test response_media_types(CT.EventIndex) == PR_MARKDOWN_TYPES
    # test_single_media_type_ignores_accept
    for accept in (nothing, "text/markdown", "application/json")
        @test media_type(accept, CT.SimplePage(; title = "Test")) == "text/html"
    end
    # test_prefers_markdown (the client's order breaks quality ties)
    for accept in ("text/markdown", "text/markdown, text/html;q=0.9", "text/html;q=0.5, text/markdown", "text/markdown, text/html",
                   "text/markdown, */*;q=0.1")
        @test media_type(accept) == "text/markdown"
    end
    # test_prefers_html (a typical browser Accept header among them)
    for accept in (nothing, "", "*/*", "text/*", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                   "text/html, text/markdown;q=0.5", "text/markdown;q=0, */*")
        @test media_type(accept) == "text/html"
    end
    # test_falls_back_to_default_when_nothing_matches
    for accept in ("application/json", "image/*", "text/markdown;q=0")
        @test media_type(accept) == "text/html"
    end
    # test_first_media_type_is_the_default
    pr_with_media_types(["text/markdown", "text/html"]) do
        for accept in (nothing, "*/*", "text/*", "application/json")
            @test media_type(accept) == "text/markdown"
        end
        @test media_type("text/html") == "text/html"
    end
    # test_more_than_two_media_types
    pr_with_media_types(["text/html", "text/markdown", "application/json"]) do
        @test media_type("application/json") == "application/json"
        @test media_type("application/json;q=0.5, text/markdown") == "text/markdown"
    end
end

@testset "wagtail test_page_response_variants: TestGetVaryHeaders" begin
    req = cms_request("/")
    @test get_vary_headers(CT.SimplePage(), req) == String[]                               # test_default
    @test get_vary_headers(CT.EventIndex(), req) == ["X-Requested-With", "Accept"]        # test_ajax_template_and_media_types
    # (test_media_types_without_ajax_template: RoutablePageTest, in cms_routable.jl)
end

@testset "wagtail test_page_response_variants: TestServeVaryHeaders" begin
    cms_block() do
        c = Client()
        # test_default_page_has_no_extra_vary_headers
        r = get(c, "/events/christmas/")
        @test r.status == 200 && !has_vary_header(r, "Accept") && !has_vary_header(r, "X-Requested-With")
        # test_default_page_ignores_accept
        r = get(c, "/events/christmas/"; headers = Dict("Accept" => "text/markdown"))
        @test r.status == 200 && startswith(getheader(r, "Content-Type"), "text/html") && !has_vary_header(r, "Accept")
        # test_negotiated_markdown
        r = get(c, "/events/"; headers = Dict("Accept" => "text/markdown"))
        @test r.status == 200 && getheader(r, "Content-Type") == "text/markdown; charset=utf-8"
        @test text(r) == "# Events\n\nLook at our lovely events."
        @test has_vary_header(r, "Accept") && has_vary_header(r, "X-Requested-With")
        # test_negotiated_html (the HTML variant varies too, or a cache would serve it to clients that asked for Markdown)
        for accept in (nothing, "*/*", "text/html")
            r = get(c, "/events/"; headers = accept === nothing ? Dict{String,String}() : Dict("Accept" => accept))
            @test r.status == 200 && startswith(getheader(r, "Content-Type"), "text/html") && occursin("<h1>Events</h1>", text(r))
            @test has_vary_header(r, "Accept") && has_vary_header(r, "X-Requested-With")
        end
        # test_ajax_fragment_varies (the fragment template, not the full page)
        r = get(c, "/events/"; headers = Dict("X-Requested-With" => "XMLHttpRequest"))
        @test r.status == 200 && !occursin("<h1>Events</h1>", text(r))
        @test has_vary_header(r, "X-Requested-With") && has_vary_header(r, "Accept")
        # test_existing_vary_headers_are_kept, test_headers_are_not_duplicated (a hook's response standing in for serve's)
        custom = next -> (page, req, args, kwargs) -> patch_vary_headers!(HttpResponse("custom"), ["Accept-Language", "Accept", "X-Requested-With"])
        with_hook("on_serve_page", custom) do
            r = get(c, "/events/")
            @test text(r) == "custom" && has_vary_header(r, "Accept-Language") && has_vary_header(r, "X-Requested-With")
            values = lowercase.(pr_vary_values(r))
            @test count(==("accept"), values) == 1 && count(==("x-requested-with"), values) == 1
        end
        # test_get_vary_headers_receives_the_request
        seen = Any[]
        spy = next -> (page, req, args, kwargs) -> (push!(seen, (page, req)); next(page, req, args, kwargs))
        with_hook("on_serve_page", spy) do
            get(c, "/events/"; headers = Dict("Accept" => "text/markdown"))
        end
        @test only(seen)[1].url_path == "/home/events/" && get(only(seen)[2].headers, "accept", "") == "text/markdown"
        # test_vary_added_to_on_serve_page_response
        with_hook("on_serve_page", next -> (page, req, args, kwargs) -> HttpResponse("from hook")) do
            r = get(c, "/events/")
            @test text(r) == "from hook" && has_vary_header(r, "Accept")
        end
        # test_before_serve_page_response_is_left_alone (not the page's own response)
        with_hook("before_serve_page", (page, req, args, kwargs) -> HttpResponse("from hook")) do
            r = get(c, "/events/")
            @test text(r) == "from hook" && !has_vary_header(r, "Accept")
        end
        # test_status_code_from_serve_still_varies (EventPage has one media type: no Accept)
        with_hook("on_serve_page", next -> (page, req, args, kwargs) -> HttpResponse(""; status = 410)) do
            r = get(c, "/events/christmas/")
            @test r.status == 410 && !has_vary_header(r, "Accept")
        end
        # test_unknown_page_is_unaffected
        r = get(c, "/events/quinquagesima/"; headers = Dict("Accept" => "text/markdown"))
        @test r.status == 404 && !has_vary_header(r, "Accept")
        # test_private_page: view restrictions are checked in an on_serve_page hook, so the password prompt varies too
        page = page_at("/home/events/")
        restriction = create(PageViewRestriction; page = page, restriction_type = "password", password = "secret")
        prompt = get(c, "/events/"; headers = Dict("Accept" => "text/markdown"))
        @test prompt.status == 200 && startswith(getheader(prompt, "Content-Type"), "text/html")
        @test occursin("name=\"password\"", text(prompt)) && has_vary_header(prompt, "Accept")
        @test occursin("no-cache", getheader(prompt, "Cache-Control"))
        post(c, "/_util/authenticate_with_password/$(restriction.id)/$(page.id)/", Dict("password" => "secret", "return_url" => "/events/"))
        markdown = get(c, "/events/"; headers = Dict("Accept" => "text/markdown"))
        @test getheader(markdown, "Content-Type") == "text/markdown; charset=utf-8" && has_vary_header(markdown, "Accept")
    end
end

@testset "wagtail test_page_response_variants: TestServeVaryHeadersWithCacheMiddleware" begin
    cms_block(; CACHE_MIDDLEWARE_SECONDS = 60) do
        cache_clear()
        mw = vcat([Juango.UpdateCacheMiddleware], collect(Juango.settings.MIDDLEWARE), [Juango.FetchFromCacheMiddleware])
        c = Client()
        cached_get(path; headers = Dict{String,String}()) = get(c, path; headers)
        # (the middleware for the whole block: a settings change empties the caches)
        override_settings(; MIDDLEWARE = mw) do
        try
            # test_markdown_is_not_served_to_browsers
            markdown = cached_get("/events/"; headers = Dict("Accept" => "text/markdown"))
            @test getheader(markdown, "Content-Type") == "text/markdown; charset=utf-8"
            html = cached_get("/events/"; headers = Dict("Accept" => "text/html,*/*;q=0.8"))
            @test startswith(getheader(html, "Content-Type"), "text/html") && occursin("<h1>Events</h1>", text(html))
            again = cached_get("/events/"; headers = Dict("Accept" => "text/markdown"))
            @test getheader(again, "Content-Type") == "text/markdown; charset=utf-8" && text(again) == "# Events\n\nLook at our lovely events."
            # test_cache_is_active (guards against the tests above passing because nothing was cached)
            cache_clear()
            cached_get("/events/"; headers = Dict("Accept" => "text/html"))
            local r
            @test nq(() -> (r = cached_get("/events/"; headers = Dict("Accept" => "text/html")))) == 0
            @test occursin("<h1>Events</h1>", text(r))
            # test_ajax_fragment_is_not_served_as_the_full_page
            cache_clear()
            fragment = cached_get("/events/"; headers = Dict("X-Requested-With" => "XMLHttpRequest"))
            @test !occursin("<h1>Events</h1>", text(fragment))
            @test occursin("<h1>Events</h1>", text(cached_get("/events/")))
        finally
            cache_clear()
        end
        end
    end
end

@testset "wagtail test_page_response_variants: TestResponseMediaTypesCheck" begin
    errors(mts) = pr_with_media_types(mts) do
        filter(e -> occursin("response_media_types", e.msg), JuangoCMS.response_media_types_check_errors(CT.EventIndex))
    end
    for mts in (["text/html"], ["text/html", "text/markdown"], ("text/markdown", "text/html"))      # test_valid
        @test isempty(errors(mts))
    end
    for mts in (String[], "text/html", ["text/*"], ["*/*", "text/html"], nothing, ["html"], [nothing], [b"text/html"])   # test_invalid
        es = errors(mts)
        @test length(es) == 1 && es[1].id == "wagtailcore.E008"
    end
end

# --- wagtail/tests/test_hooks.py: TestServeHooks ----------------------------------------------------------------------

@testset "wagtail test_hooks: TestServeHooks" begin
    cms_block() do
        page = get(objects(Page); id = 2)
        req() = cms_request("/")
        # (Wagtail's hook_1, hook_2, hook_3: each notes its number, then serves with the next)
        noting(calls, n) = next -> (page, req, args, kwargs) -> (push!(calls, n); next(page, req, args, kwargs))
        # test_serve_chain_order (the first registered is the outermost), test_serve_always_called_last
        calls = Int[]
        with_hook("on_serve_page", noting(calls, 1)) do
            with_hook("on_serve_page", noting(calls, 2)) do
                with_hook("on_serve_page", noting(calls, 3)) do
                    r = Juango.render_response!(serve_view(req(), "/"))
                    @test calls == [1, 2, 3] && r.status == 200 && occursin("Welcome", String(r.body))
                end
            end
        end
        # test_serve_chain_modification
        modifier = next -> function (page, req, args, kwargs)
            r = Juango.render_response!(Juango.to_response(next(page, req, args, kwargs)))
            r.body = Vector{UInt8}("Modified content")
            r
        end
        with_hook("on_serve_page", modifier) do
            @test String(serve_view(req(), "/").body) == "Modified content"
        end
        # test_serve_chain_halt_execution
        with_hook("on_serve_page", next -> (page, req, args, kwargs) -> HttpResponse("Halted")) do
            @test String(serve_view(req(), "/").body) == "Halted"
        end
        # test_serve_chain_view_restriction (JuangoCMS registers the check as an on_serve_page hook, as Wagtail)
        @test view_restrictions_on_serve in get_hooks("on_serve_page")
        restriction = create(PageViewRestriction; page = page, restriction_type = "password", password = "password")
        r = get(Client(), "/")
        @test r.status == 200 && "cms/password_required.html" in r.templates
        delete!(restriction)
        # test_check_view_restrictions_receives_correct_parameters
        received = Any[]
        spy = next -> (page, req, args, kwargs) -> (push!(received, (page, req, args, kwargs)); next(page, req, args, kwargs))
        with_hook("on_serve_page", spy) do
            rq = req()
            serve_view(rq, "/")
            @test length(received) == 1
            p, rr, args, kwargs = received[1]
            @test p == page && rr === rq && isempty(args) && isempty(kwargs)
        end
    end
end

# --- wagtail/tests/test_page_model.py: TestPageCacheKey ---------------------------------------------------------------

@testset "wagtail test_page_model: TestPageCacheKey" begin
    cms_block() do
        page = last(collect(order_by(objects(Page), :id)))
        other = first(order_by(objects(Page), :id))
        # test_cache_key_consistent
        @test page.cache_key == page.cache_key && other.cache_key == other.cache_key
        @test page.cache_key != other.cache_key
        # test_no_queries
        @test nq(() -> (page.cache_key; other.cache_key)) == 0
        # test_changes_when_slug_changes (its url_path changes with it)
        original = page.cache_key
        page.slug = "something-else"
        save!(page)
        @test page.cache_key != original
        @test Juango.render(Juango.Template("{{ page.cache_key }}"), Dict{String,Any}("page" => page)) == page_cache_key(page)
    end
end

# --- wagtail/tests/tests.py: the site and cache tags ------------------------------------------------------------------

pr_render(src, ctx) = string(Juango.render(Juango.Template(src), ctx))

@testset "wagtail tests: TestWagtailSiteTag" begin
    cms_block() do
        # test_wagtail_site_tag
        req = cms_request("/"; site = first(objects(JuangoCMS.Site)))
        @test pr_render("{% load cms_tags %}{% wagtail_site as current_site %}{{ current_site.hostname }}", Dict{String,Any}("request" => req)) == "localhost"
        # test_wagtail_site_tag_with_missing_request_context (fails silently)
        @test pr_render("{% load cms_tags %}{% wagtail_site as current_site %}{{ current_site.hostname }}", Dict{String,Any}()) == ""
    end
end

@testset "wagtail tests: TestWagtailCacheTag" begin
    cms_block() do
        src = "{% load wagtail_cache %}{% wagtailcache 100 test %}{{ foo.bar }}{% endwagtailcache %}"
        ctx(req, bar) = (d = Dict{String,Any}("foo" => Dict("bar" => bar)); req === nothing || (d["request"] = req); d)
        # test_caches
        cache_clear()
        req = cms_request("/")
        @test pr_render(src, ctx(req, "foobar")) == "foobar"
        @test pr_render(src, ctx(req, "baz")) == "foobar"
        @test cache_get(Juango.make_template_fragment_key("test")) == "foobar"
        # test_caches_on_additional_parameters
        cache_clear()
        src2 = "{% load wagtail_cache %}{% wagtailcache 100 test foo %}{{ foo.bar }}{% endwagtailcache %}"
        @test pr_render(src2, ctx(req, "foobar")) == "foobar"
        @test pr_render(src2, ctx(req, "baz")) == "baz"
        @test cache_get(Juango.make_template_fragment_key("test", [Dict("bar" => "foobar")])) == "foobar"
        @test cache_get(Juango.make_template_fragment_key("test", [Dict("bar" => "baz")])) == "baz"
        # test_skips_cache_in_preview
        cache_clear()
        preq = cms_request("/")
        preq.meta[:cms_is_preview] = true
        @test pr_render(src, ctx(preq, "foobar")) == "foobar"
        @test pr_render(src, ctx(preq, "baz")) == "baz"
        @test cache_get(Juango.make_template_fragment_key("test")) === nothing
        # test_no_request
        cache_clear()
        @test pr_render(src, ctx(nothing, "foobar")) == "foobar"
        @test pr_render(src, ctx(nothing, "baz")) == "baz"
        @test cache_get(Juango.make_template_fragment_key("test")) === nothing
        # test_invalid_usage
        e = try
            Juango.Template("{% load wagtail_cache %}{% wagtailcache 100 %}{{ foo.bar }}{% endwagtailcache %}"); nothing
        catch err
            err
        end
        @test e isa Juango.TemplateSyntaxError && startswith(e.msg, "'wagtailcache' tag requires at least 2 arguments.")
        # (using= picks the cache, as {% cache %})
        @test_throws Juango.TemplateSyntaxError pr_render("{% load wagtail_cache %}{% wagtailcache 100 test using=\"nope\" %}x{% endwagtailcache %}", ctx(req, "x"))
    end
end

@testset "wagtail tests: TestWagtailPageCacheTag" begin
    cms_block() do
        page_1 = first(order_by(objects(Page), :id))
        site = get(objects(JuangoCMS.Site); hostname = "localhost", port = 80)
        src = "{% load wagtail_cache %}{% wagtailpagecache 100 test %}{{ foo.bar }}{% endwagtailpagecache %}"
        ctx(req, bar; page = page_1) = (d = Dict{String,Any}("foo" => Dict("bar" => bar)); req === nothing || (d["request"] = req);
                                        page === nothing || (d["page"] = page); d)
        req = cms_request("/"; site = site)
        # test_caches
        cache_clear()
        @test pr_render(src, ctx(req, "foobar")) == "foobar"
        @test pr_render(src, ctx(req, "baz")) == "foobar"
        @test cache_get(make_wagtail_template_fragment_key("test", page_1, site)) == "foobar"
        # test_caches_additional_parameters
        cache_clear()
        src2 = "{% load wagtail_cache %}{% wagtailpagecache 100 test foo %}{{ foo.bar }}{% endwagtailpagecache %}"
        @test pr_render(src2, ctx(req, "foobar")) == "foobar"
        @test pr_render(src2, ctx(req, "baz")) == "baz"
        @test cache_get(make_wagtail_template_fragment_key("test", page_1, site, [Dict("bar" => "foobar")])) == "foobar"
        @test cache_get(make_wagtail_template_fragment_key("test", page_1, site, [Dict("bar" => "baz")])) == "baz"
        # test_doesnt_pollute_cache
        cache_clear()
        d = ctx(req, "foobar")
        @test pr_render(src, d) == "foobar"
        @test !haskey(d, JuangoCMS.CACHE_SITE_TEMPLATE_VAR)
        # test_skips_cache_in_preview
        cache_clear()
        preq = cms_request("/"; site = site)
        preq.meta[:cms_is_preview] = true
        @test pr_render(src, ctx(preq, "foobar")) == "foobar"
        @test pr_render(src, ctx(preq, "baz")) == "baz"
        @test cache_get(make_wagtail_template_fragment_key("test", page_1, site)) === nothing
        # test_no_request
        cache_clear()
        @test pr_render(src, ctx(nothing, "foobar")) == "foobar"
        @test pr_render(src, ctx(nothing, "baz")) == "baz"
        @test cache_get(make_wagtail_template_fragment_key("test", page_1, site)) === nothing
        # test_no_page (Wagtail's VariableDoesNotExist for "page": a KeyError)
        e = try
            pr_render(src, ctx(cms_request("/"), "foobar"; page = nothing)); nothing
        catch err
            err
        end
        @test e isa KeyError && e.key == "page"
        # test_cache_key
        @test make_wagtail_template_fragment_key("test", page_1, site) == Juango.make_template_fragment_key("test", [page_1.cache_key, site.id])
        # test_invalid_usage
        e = try
            Juango.Template("{% load wagtail_cache %}{% wagtailpagecache 100 %}{{ foo.bar }}{% endwagtailpagecache %}"); nothing
        catch err
            err
        end
        @test e isa Juango.TemplateSyntaxError && startswith(e.msg, "'wagtailpagecache' tag requires at least 2 arguments.")
    end
end
