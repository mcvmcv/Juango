# Routable pages (src/routable_page/, the "cmsroutablepage" app), with Wagtail's wagtail/contrib/routable_page/tests.py
# ported: its test classes are the testsets, their test methods comments, with Wagtail's test models
# (wagtail/test/routablepage/models.py) in module RpTests. Left out, each noted where it would be:
# test_routable_page_can_have_instance_bound_descriptors (Python descriptors on the class). Wagtail's
# test_page_response_variants.py's TestRoutablePageVaryHeaders and test_page_assertions.py's TestCustomPageAssertions (the
# page test helpers, on a RoutablePageTest) are here too: the latter's mocked Client.get/post/force_login are real requests.
# julia --project=test lib/JuangoCMS/test/cms_routable.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module RpTests
using Juango, JuangoCMS
"Wagtail's RoutablePageTest."
@model struct RoutablePageTest <: Page
    # (HTML by default, or Markdown when the client asks for it, so that Vary can be tried on routable pages)
    Meta(app_label = "cmstests", table = "cmstests_rproutablepagetest", template = "routablepagetests/routable_page_test.html",
         response_media_types = ["text/html", "text/markdown"])
end
# (Wagtail's preview modes of RoutablePageTest, for TestCustomPageAssertions: "broken" raises)
JuangoCMS.preview_modes(::RoutablePageTest) = Tuple{String,String}[("", "Default"), ("extra", "Extra"), ("broken", "Broken")]
function JuangoCMS.serve_preview(p::RoutablePageTest, req, mode)
    mode == "broken" && error("Something is broken!")
    invoke(JuangoCMS.serve_preview, Tuple{Any,Any,Any}, p, req, mode)
end
"For TestRoutablePageVaryHeaders' test_opt_out_for_a_route (Wagtail patches get_vary_headers for it): Accept left out of routes but the index."
const RP_VARY_OPT_OUT = Ref(false)
function JuangoCMS.get_vary_headers(p::RoutablePageTest, req)
    headers = default_vary_headers(p, req)
    m = routable_resolver_match(req)
    RP_VARY_OPT_OUT[] && m !== nothing && m.url_name != "index_route" && filter!(!=("Accept"), headers)
    headers
end
"Wagtail's RoutablePageWithOverriddenIndexRouteTest: a route at r\"^\$\" in place of index_route."
@model struct RoutablePageWithOverriddenIndexRouteTest <: Page
    Meta(app_label = "cmstests", table = "cmstests_rproutablepageoverriddenindex")
end

routable_page_external_view(req, arg = "ARG NOT SET") = HttpResponse("EXTERNAL VIEW: " * arg)

archive_for_1984(page, req) = HttpResponse("we were always at war with eastasia")
archive_by_year(page, req, year) = HttpResponse("ARCHIVE BY YEAR: " * string(year))
archive_by_author(page, req; author_slug) = HttpResponse("ARCHIVE BY AUTHOR: " * author_slug)
archive_by_title(page, req; title) = HttpResponse("ARCHIVE BY TITLE: " * title)
archive_by_category(page, req; category_slug) = HttpResponse("ARCHIVE BY CATEGORY: " * category_slug)
permanent_homepage_redirect(page, req) = Juango.HttpResponsePermanentRedirect("/")
temporary_homepage_redirect(page, req) = Juango.HttpResponseRedirect("/")
external_view(page, args...; kwargs...) = routable_page_external_view(args...; kwargs...)
override_name_test(page, req) = nothing
render_method_test(page, req) = routable_render(page, req; context_overrides = Dict("self" => nothing, "foo" => "bar"))
render_method_test_custom_template(page, req) =
    routable_render(page, req; context_overrides = Dict("self" => 1, "foo" => "fighters"),
                    template = "routablepagetests/routable_page_test_alternate.html")
render_method_test_with_arg(page, req; slug) = routable_render(page, req)

JuangoCMS.routable_routes(::Type{RoutablePageTest}) = Any[
    re_path(raw"^archive/year/1984/$", archive_for_1984),
    re_path(raw"^archive/year/(\d+)/$", archive_by_year),
    re_path(raw"^archive/author/(?P<author_slug>.+)/$", archive_by_author),
    Juango.path("archive/title/<slug:title>/", archive_by_title),
    re_path(raw"^archive/category/(?P<category_slug>.+)/$", archive_by_category),
    re_path(raw"^permanant-homepage-redirect/$", permanent_homepage_redirect),
    re_path(raw"^temporary-homepage-redirect/$", temporary_homepage_redirect),
    # (Wagtail's two decorators on one method: the inner one, external-no-arg, is registered first)
    re_path(raw"^external-no-arg/$", external_view),
    re_path(raw"^external/(.+)/$", external_view),
    re_path(raw"^override-name-test/$", override_name_test; name = "name_overridden"),
    re_path(raw"^render-method-test/$", render_method_test),
    re_path(raw"^render-method-test-custom-template/$", render_method_test_custom_template),
    re_path(raw"^render-method-with-arg/(?P<slug>.+)/$", render_method_test_with_arg),
]
JuangoCMS.page_route_paths(p::RoutablePageTest) = ["/", "/render-method-test/", "not-a-valid-route"]

main(page, req) = HttpResponse("OVERRIDDEN INDEX ROUTE")
JuangoCMS.routable_routes(::Type{RoutablePageWithOverriddenIndexRouteTest}) = Any[re_path(raw"^$", main)]
end # module RpTests

const RP_TYPES = Any[RpTests.RoutablePageTest, RpTests.RoutablePageWithOverriddenIndexRouteTest]
append!(CMS_EXTRA_TYPES, RP_TYPES)
redirect_stdout(devnull) do
    Juango.sync_models!(RP_TYPES); append!(PORT_MODELS, RP_TYPES)
end

const RP_HOSTS = ["testserver", "localhost", "development.local", "events.local"]
"Wagtail's setUp: a live RoutablePageTest below the home page."
rp_add_routable(T = RpTests.RoutablePageTest; title = "Routable Page") = add_child!(get(objects(Page); id = 2), T(; title = title, live = true))
rp_text(r) = String(Juango.render_response!(Juango.to_response(r)).body)
"Wagtail's routablepageurl(context, page, name, args...; kwargs...)."
rp_url(req, page, name, args...; kwargs...) = JuangoCMS.routablepageurl_tag(Dict{String,Any}("request" => req), page, name, args...; kwargs...)
rp_full_url(req, page, name, args...; kwargs...) = JuangoCMS.routablefullpageurl_tag(Dict{String,Any}("request" => req), page, name, args...; kwargs...)

@testset "TestRoutablePage" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        page = rp_add_routable()
        c = Client()
        # test_resolve_index_route_view
        view, args, kwargs = resolve_subpage(page, "/")
        @test view == JuangoCMS.BoundSubpageView(page, JuangoCMS.index_route)
        @test isempty(args) && isempty(kwargs)
        # test_resolve_archive_by_year_view
        view, args, kwargs = resolve_subpage(page, "/archive/year/2014/")
        @test view == JuangoCMS.BoundSubpageView(page, RpTests.archive_by_year)
        @test args == ["2014"] && isempty(kwargs)
        # test_resolve_archive_by_author_view
        view, args, kwargs = resolve_subpage(page, "/archive/author/joe-bloggs/")
        @test view == JuangoCMS.BoundSubpageView(page, RpTests.archive_by_author)
        @test isempty(args) && kwargs == Dict(:author_slug => "joe-bloggs")
        # test_resolve_archive_by_title_view
        view, args, kwargs = resolve_subpage(page, "/archive/title/some-title/")
        @test view == JuangoCMS.BoundSubpageView(page, RpTests.archive_by_title)
        @test isempty(args) && kwargs == Dict(:title => "some-title")
        # test_resolve_archive_by_category_view
        view, args, kwargs = resolve_subpage(page, "/archive/category/some-category/")
        @test view == JuangoCMS.BoundSubpageView(page, RpTests.archive_by_category)
        @test isempty(args) && kwargs == Dict(:category_slug => "some-category")
        # test_resolve_external_view
        view, args, kwargs = resolve_subpage(page, "/external/joe-bloggs/")
        @test view == JuangoCMS.BoundSubpageView(page, RpTests.external_view)
        @test args == ["joe-bloggs"] && isempty(kwargs)
        # test_resolve_external_view_other_route
        view, args, kwargs = resolve_subpage(page, "/external-no-arg/")
        @test view == JuangoCMS.BoundSubpageView(page, RpTests.external_view)
        @test isempty(args) && isempty(kwargs)
        # (a path no route answers, and a page that isn't routable: Http404, Wagtail's Resolver404 and AttributeError)
        @test_throws Http404 resolve_subpage(page, "/not-a-route/")
        @test_throws Http404 resolve_subpage(get(objects(Page); id = 2), "/")

        # test_reverse_index_route_view
        @test reverse_subpage(page, "index_route") == ""
        # test_reverse_archive_by_year_view
        @test reverse_subpage(page, "archive_by_year"; args = ("2014",)) == "archive/year/2014/"
        # test_reverse_archive_by_author_view
        @test reverse_subpage(page, "archive_by_author"; kwargs = Dict("author_slug" => "joe-bloggs")) == "archive/author/joe-bloggs/"
        # test_reverse_archive_by_title_view
        @test reverse_subpage(page, "archive_by_title"; kwargs = Dict("title" => "some-title")) == "archive/title/some-title/"
        # test_reverse_overridden_name
        @test reverse_subpage(page, "name_overridden") == "override-name-test/"
        # test_reverse_overridden_name_default_doesnt_work
        @test_throws Juango.NoReverseMatch reverse_subpage(page, "override_name_test")
        # test_reverse_external_view
        @test reverse_subpage(page, "external_view"; args = ("joe-bloggs",)) == "external/joe-bloggs/"
        # test_reverse_external_view_other_route
        @test reverse_subpage(page, "external_view") == "external-no-arg/"

        # test_get_index_route_view
        r = get(c, page_url(page))
        @test "routablepagetests/routable_page_test.html" in r.templates
        ctx = r.context
        @test (ctx["page"], ctx["self"], get(ctx, "foo", nothing)) == (page, page, nothing)
        @test routable_resolver_match(ctx["request"]).url_name == "index_route"
        # test_get_render_method_route_view
        r = get(c, page_url(page) * "render-method-test/")
        @test "routablepagetests/routable_page_test.html" in r.templates
        ctx = r.context
        @test (ctx["page"], ctx["self"], ctx["foo"]) == (page, nothing, "bar")
        # test_get_render_method_route_view_with_custom_template
        r = get(c, page_url(page) * "render-method-test-custom-template/")
        @test "routablepagetests/routable_page_test_alternate.html" in r.templates
        ctx = r.context
        @test (ctx["page"], ctx["self"], ctx["foo"]) == (page, 1, "fighters")
        # test_get_render_method_route_view_with_arg
        r = get(c, page_url(page) * "render-method-with-arg/foo/")
        m = routable_resolver_match(r.context["request"])
        @test m.url_name == "render_method_test_with_arg"
        @test m.kwargs == Dict(:slug => "foo")
        # test_get_routable_page_with_overridden_index_route
        page2 = rp_add_routable(RpTests.RoutablePageWithOverriddenIndexRouteTest; title = "Routable Page with overridden index")
        r = get(c, page_url(page2))
        @test r.status == 200 && occursin("OVERRIDDEN INDEX ROUTE", rp_text(r))
        @test !occursin("DEFAULT PAGE TEMPLATE", rp_text(r))
        # test_get_archive_by_year_view
        r = get(c, page_url(page) * "archive/year/2014/")
        @test r.status == 200 && occursin("ARCHIVE BY YEAR: 2014", rp_text(r))
        # test_earlier_view_takes_precedence
        r = get(c, page_url(page) * "archive/year/1984/")
        @test r.status == 200 && occursin("we were always at war with eastasia", rp_text(r))
        # test_get_archive_by_author_view
        r = get(c, page_url(page) * "archive/author/joe-bloggs/")
        @test r.status == 200 && occursin("ARCHIVE BY AUTHOR: joe-bloggs", rp_text(r))
        # test_get_archive_by_title_view
        r = get(c, page_url(page) * "archive/title/some-title/")
        @test r.status == 200 && occursin("ARCHIVE BY TITLE: some-title", rp_text(r))
        # test_get_archive_by_category_view
        r = get(c, page_url(page) * "archive/category/some-category/")
        @test r.status == 200 && occursin("ARCHIVE BY CATEGORY: some-category", rp_text(r))
        # test_get_external_view
        r = get(c, page_url(page) * "external/joe-bloggs/")
        @test r.status == 200 && occursin("EXTERNAL VIEW: joe-bloggs", rp_text(r))
        # test_get_external_view_other_route
        r = get(c, page_url(page) * "external-no-arg/")
        @test r.status == 200 && occursin("EXTERNAL VIEW: ARG NOT SET", rp_text(r))
        # (a route answering with a redirect; a path no route answers is a child page, or a 404)
        r = get(c, page_url(page) * "permanant-homepage-redirect/")
        @test r.status == 301 && Juango.getheader(r, "Location") == "/"
        @test get(c, page_url(page) * "not-a-route/").status == 404
        child = add_child!(page, RpTests.RoutablePageTest(; title = "Child", live = true))
        @test occursin("DEFAULT PAGE TEMPLATE", rp_text(get(c, page_url(child))))
        # (a page that isn't live answers none of its routes)
        page.live = false
        save!(page)
        @test get(c, "/routable-page/archive/year/2014/").status == 404
        @test get(c, "/routable-page/").status == 404

        # test_routable_page_can_have_instance_bound_descriptors: left out (Python descriptors on the class)

        # test_warning_path_with_regex
        route = Juango.path(raw"^foo/$", (req -> nothing); name = "path_with_regex")
        warning = Juango.CheckMessage(:warning, "Your URL pattern path_with_regex has a route that contains '(?P<', begins with a '^', or ends with a '\$'.";
                                      hint = "Decorate your view with re_path if you want to use regexp.", id = "wagtailroutablepage.W001")
        @test JuangoCMS.routable_page_check_errors(RpTests.RoutablePageTest, Any[route]) == [warning]
        # (the test models' own routes: no warnings; re_path's regexes are fine)
        @test isempty(JuangoCMS.routable_page_check_errors(RpTests.RoutablePageTest))
        @test !any(m -> m.id == "wagtailroutablepage.W001", Juango.run_checks())
    end
end

@testset "TestRoutablePage: serve_preview and the template tags in a template" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        page = rp_add_routable()
        page2 = rp_add_routable(RpTests.RoutablePageWithOverriddenIndexRouteTest; title = "Overridden")
        # (Wagtail's RoutablePageMixin.serve_preview: the route at "/", index_route unless it's overridden)
        r = Juango.render_response!(JuangoCMS.serve_preview(page, cms_request(page_url(page))))
        @test occursin("DEFAULT PAGE TEMPLATE", String(r.body))
        r = Juango.render_response!(JuangoCMS.serve_preview(page2, cms_request(page_url(page2))))
        @test occursin("OVERRIDDEN INDEX ROUTE", String(r.body))
        # ({% routablepageurl %} and {% routablefullpageurl %} with positional and keyword arguments)
        out = render_to_string("routablepagetests/routable_page_tags.html", Dict{String,Any}("page" => page); request = cms_request(page_url(page)))
        @test strip(out) == "/routable-page/archive/year/2014/|/routable-page/archive/author/joe-bloggs/|http://localhost/routable-page/"
    end
end

@testset "TestRoutablePageTemplateTag" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        page = rp_add_routable()
        req = cms_request(page_url(page))
        # test_templatetag_reverse_index_route
        @test rp_url(req, page, "index_route") == "/$(page.slug)/"
        # test_templatetag_reverse_archive_by_year_view
        @test rp_url(req, page, "archive_by_year", "2014") == "/$(page.slug)/archive/year/2014/"
        # test_templatetag_reverse_archive_by_author_view
        @test rp_url(req, page, "archive_by_author"; author_slug = "joe-bloggs") == "/$(page.slug)/archive/author/joe-bloggs/"
        # test_templatetag_reverse_archive_by_title_view
        @test rp_url(req, page, "archive_by_title"; title = "some-title") == "/$(page.slug)/archive/title/some-title/"
        # test_templatetag_reverse_archive_by_category_view
        @test rp_url(req, page, "archive_by_category"; category_slug = "some-category") == "/$(page.slug)/archive/category/some-category/"
        # test_templatetag_reverse_external_view
        @test rp_url(req, page, "external_view", "joe-bloggs") == "/$(page.slug)/external/joe-bloggs/"
        # test_templatetag_reverse_external_view_without_append_slash (WAGTAIL_APPEND_SLASH: CMS_APPEND_SLASH)
        override_settings(; CMS_APPEND_SLASH = false) do
            @test rp_url(req, page, "external_view", "joe-bloggs") == "/" * page.slug * "/" * "external/joe-bloggs/"
        end
    end
end

@testset "TestRoutablePageTemplateTagForSecondSiteAtSameRoot" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        ds = get(objects(JuangoCMS.Site); is_default_site = true)
        second_site = create(JuangoCMS.Site; hostname = "development.local", port = ds.port, root_page_id = ds.root_page_id)
        page = rp_add_routable()
        req = cms_request(page_url(page); host = second_site.hostname)
        # test_templatetag_reverse_index_route
        @test rp_url(req, page, "index_route") == "/$(page.slug)/"
        # test_templatetag_reverse_archive_by_year_view
        @test rp_url(req, page, "archive_by_year", "2014") == "/$(page.slug)/archive/year/2014/"
        # test_templatetag_reverse_archive_by_author_view
        @test rp_url(req, page, "archive_by_author"; author_slug = "joe-bloggs") == "/$(page.slug)/archive/author/joe-bloggs/"
        # test_templatetag_reverse_archive_by_title_view
        @test rp_url(req, page, "archive_by_title"; title = "some-title") == "/$(page.slug)/archive/title/some-title/"
        # test_templatetag_reverse_archive_by_category_view
        @test rp_url(req, page, "archive_by_category"; category_slug = "some-category") == "/$(page.slug)/archive/category/some-category/"
        # test_templatetag_reverse_external_view
        @test rp_url(req, page, "external_view", "joe-bloggs") == "/$(page.slug)/external/joe-bloggs/"
        # test_templatetag_reverse_external_view_without_append_slash
        override_settings(; CMS_APPEND_SLASH = false) do
            @test rp_url(req, page, "external_view", "joe-bloggs") == "/" * page.slug * "/" * "external/joe-bloggs/"
        end
    end
end

@testset "TestRoutablePageTemplateTagForSecondSiteAtDifferentRoot" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        home = get(objects(Page); id = 2)
        events_page = add_child!(home, Page(; title = "Events", live = true))
        second_site = create(JuangoCMS.Site; hostname = "events.local", port = 80, root_page_id = events_page.id)
        page = rp_add_routable()
        req = cms_request(page_url(page); host = second_site.hostname)
        # test_templatetag_reverse_index_route
        @test rp_url(req, page, "index_route") == "http://localhost/$(page.slug)/"
        # test_templatetag_reverse_archive_by_year_view
        @test rp_url(req, page, "archive_by_year", "2014") == "http://localhost/$(page.slug)/archive/year/2014/"
        # test_templatetag_reverse_archive_by_author_view
        @test rp_url(req, page, "archive_by_author"; author_slug = "joe-bloggs") == "http://localhost/$(page.slug)/archive/author/joe-bloggs/"
        # test_templatetag_reverse_archive_by_title_view
        @test rp_url(req, page, "archive_by_title"; title = "some-title") == "http://localhost/$(page.slug)/archive/title/some-title/"
        # test_templatetag_reverse_archive_by_category_view
        @test rp_url(req, page, "archive_by_category"; category_slug = "some-category") == "http://localhost/$(page.slug)/archive/category/some-category/"
        # test_templatetag_reverse_external_view
        @test rp_url(req, page, "external_view", "joe-bloggs") == "http://localhost/$(page.slug)/external/joe-bloggs/"
        # test_templatetag_reverse_external_view_without_append_slash
        override_settings(; CMS_APPEND_SLASH = false) do
            @test rp_url(req, page, "external_view", "joe-bloggs") == "http://localhost/" * page.slug * "/" * "external/joe-bloggs/"
        end
    end
end

@testset "TestRoutableFullPageURLTemplateTag" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        page = rp_add_routable()
        req = cms_request(page_url(page))
        # test_templatetag_reverse_index_route
        @test rp_full_url(req, page, "index_route") == "http://localhost/$(page.slug)/"
        # test_templatetag_reverse_archive_by_year_view
        @test rp_full_url(req, page, "archive_by_year", "2014") == "http://localhost/$(page.slug)/archive/year/2014/"
        # test_templatetag_reverse_external_view_without_append_slash
        override_settings(; CMS_APPEND_SLASH = false) do
            @test rp_full_url(req, page, "external_view", "joe-bloggs") == "http://localhost/" * page.slug * "/" * "external/joe-bloggs/"
        end
    end
end

# --- wagtail/tests/test_page_response_variants.py: TestRoutablePageVaryHeaders ---------------------------------------

@testset "wagtail test_page_response_variants: TestRoutablePageVaryHeaders" begin
    # (TestGetVaryHeaders' test_media_types_without_ajax_template)
    @test get_vary_headers(RpTests.RoutablePageTest(), cms_request("/")) == ["Accept"]
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        page = rp_add_routable()
        c = Client()
        # test_index_route_and_subroutes_vary
        for path in ("", "archive/year/2014/", "render-method-test/")
            r = get(c, page.url * path)
            @test r.status == 200 && has_vary_header(r, "Accept")
        end
        # test_opt_out_for_a_route (the pattern documented for routes that always serve one format)
        RpTests.RP_VARY_OPT_OUT[] = true
        try
            @test has_vary_header(get(c, page.url), "Accept")
            @test !has_vary_header(get(c, page.url * "archive/year/2014/"), "Accept")
        finally
            RpTests.RP_VARY_OPT_OUT[] = false
        end
    end
end

# --- wagtail/tests/test_page_assertions.py: TestCustomPageAssertions ---------------------------------------------------

append!(CMS_TEST_USERNAMES, ["super", "bob", "assertpageiseditable", "assertpageispreviewable"])

@testset "wagtail test_page_assertions: TestCustomPageAssertions" begin
    cms_block(; ALLOWED_HOSTS = RP_HOSTS) do
        superuser = cms_user("super"; superuser = true)
        page = add_child!(get(objects(Page); id = 2), RpTests.RoutablePageTest(; title = "Hello world!", slug = "hello-world"))
        @test assert_page_is_routable(page)                                         # test_is_routable
        @test assert_page_is_routable(page, "archive/year/1984/")                   # test_is_routable_with_alternative_route
        @test_throws AssertionError assert_page_is_routable(page, "invalid-route-path/")   # test_is_routable_fails_for_invalid_route_path
        # test_is_renderable, test_is_renderable_for_alternative_route
        @test assert_page_is_renderable(page)
        @test assert_page_is_renderable(page, "archive/year/1984/")
        # test_is_renderable_for_user (logged in for the request, out again after)
        c = Client()
        @test assert_page_is_renderable(page; user = superuser, client = c)
        @test !haskey(c.cookies, Juango.settings.SESSION_COOKIE_NAME) || isempty(c.cookies[Juango.settings.SESSION_COOKIE_NAME])
        # test_is_renderable_with_query_data, test_is_renderable_with_query_and_post_data
        @test assert_page_is_renderable(page; query_data = Dict("p" => 1, "q" => "test"))
        @test assert_page_is_renderable(page; query_data = Dict("p" => 1, "q" => "test"), post_data = Dict("subscribe" => true))
        # test_is_renderable_for_invalid_route_path (a 404 passes with accept_404)
        @test_throws AssertionError assert_page_is_renderable(page, "invalid-route-path/")
        @test assert_page_is_renderable(page, "invalid-route-path/"; accept_404 = true)
        # test_is_rendereable_accept_redirect
        for route_path in ("permanant-homepage-redirect/", "temporary-homepage-redirect/")
            @test_throws AssertionError assert_page_is_renderable(page, route_path)
            @test assert_page_is_renderable(page, route_path; accept_redirect = true)
        end
        # test_is_editable, test_is_editable_always_authenticates (each logs its user in)
        @test assert_page_is_editable(page)
        @test assert_page_is_editable(page; user = superuser)
        # test_is_editable_with_permission_lacking_user (no request is made)
        bob = cms_user("bob")
        e = try
            assert_page_is_editable(page; user = bob); nothing
        catch err
            err
        end
        @test e isa AssertionError && occursin("insufficient permissions", e.msg)
        # test_is_editable_with_post_data
        @test assert_page_is_editable(page; post_data = Dict("title" => "Goodbye world?", "slug" => "goodbye-world", "content" => "goodbye"))
        # test_is_previewable, test_is_previewable_with_post_data, test_is_previewable_with_custom_user,
        # test_is_previewable_for_alternative_mode, test_is_previewable_for_broken_mode
        @test assert_page_is_previewable(page)
        @test assert_page_is_previewable(page; post_data = Dict("title" => "test", "slug" => "test"))
        @test assert_page_is_previewable(page; user = superuser)
        @test assert_page_is_previewable(page; mode = "extra")
        @test_throws AssertionError assert_page_is_previewable(page; mode = "broken")
        # test_is_routable_fails_for_draft_page, test_is_renderable_for_draft_page (a 404 passes with accept_404)
        page.live = false
        save!(page)
        @test_throws AssertionError assert_page_is_routable(page)
        @test_throws AssertionError assert_page_is_renderable(page)
        @test assert_page_is_renderable(page; accept_404 = true)
    end
end
