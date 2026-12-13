# Redirects (src/redirects/), with Wagtail's own tests ported: wagtail/contrib/redirects/tests/test_redirects.py's
# TestRedirects (normalising paths, the middleware, add_redirect), test_signal_handlers.py (redirects made when pages
# move or change their slug) and test_permissions.py. The admin's tests are in cms_redirects_admin.jl. Wagtail's test
# classes are the testsets, their test methods comments (what the frontend cache purges: cms_frontend_cache_setup.jl's
# MockBackend). Left out: the deprecated `wagtail.contrib.redirects.permissions` module.
# julia --project=test lib/JuangoCMS/test/cms_redirects.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(RD_SETUP_DONE) || include(joinpath(@__DIR__, "cms_redirects_setup.jl"))
@isdefined(FC_SETUP_DONE) || include(joinpath(@__DIR__, "cms_frontend_cache_setup.jl"))

const rd_normalise = JuangoCMS.normalise_path

@testset "TestRedirects" begin
    # test_path_normalisation
    path = rd_normalise("/Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")
    @test path == rd_normalise("/Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")                   # the exact same URL
    @test path == rd_normalise("http://mywebsite.com:8000/Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")  # scheme, host, port
    @test path == rd_normalise("Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")                    # no leading slash
    @test path == rd_normalise("Hello/world.html/;fizz=three;buzz=five?foo=Bar&Baz=quux2")                   # trailing slash
    @test path == rd_normalise("/Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2#cool")              # fragment
    @test path == rd_normalise("/Hello/world.html;fizz=three;buzz=five?Baz=quux2&foo=Bar")                   # query order
    @test path == rd_normalise("/Hello/world.html;buzz=five;fizz=three?foo=Bar&Baz=quux2")                   # parameter order
    @test path == rd_normalise("  /Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")                 # leading whitespace
    @test path == rd_normalise("/Hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2  ")                 # trailing whitespace
    @test path != rd_normalise("/hello/world.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")
    @test path != rd_normalise("/Hello/world;fizz=three;buzz=five?foo=Bar&Baz=quux2")
    @test path != rd_normalise("/Hello/world.html;fizz=three;buzz=five?foo=bar&Baz=Quux2")
    @test path != rd_normalise("/Hello/world.html;fizz=three;buzz=five?foo=Bar&baz=quux2")
    @test path != rd_normalise("/Hello/world.html;fizz=three;buzz=Five?foo=Bar&Baz=quux2")
    @test path != rd_normalise("/Hello/world.html;Fizz=three;buzz=five?foo=Bar&Baz=quux2")
    @test path != rd_normalise("/Hello/world.html?foo=Bar&Baz=quux2")
    @test path != rd_normalise("/Hello/WORLD.html;fizz=three;buzz=five?foo=Bar&Baz=quux2")
    @test path != rd_normalise("/Hello/world.htm;fizz=three;buzz=five?foo=Bar&Baz=quux2")
    @test rd_normalise("/") == "/"
    # (rubbish doesn't crash)
    for s in ["This is not a URL", "//////hello/world", "!#@%\$*", "C:\\Program Files (x86)\\Some random program\\file.txt"]
        @test rd_normalise(s) isa String
    end

    # test_unicode_path_normalisation
    @test rd_normalise("/here/tésting-ünicode") == "/here/tésting-ünicode"
    @test rd_normalise("/here/t%C3%A9sting-%C3%BCnicode") == "/here/tésting-ünicode"
    @test rd_normalise("/here/t%c3%a9sting-%c3%bcnicode") == "/here/tésting-ünicode"

    # test_route_path_normalisation
    nr = JuangoCMS.normalise_page_route_path
    @test nr("/") == ""
    @test nr("test/") == "/test/"
    @test nr("/multiple/segment/test") == "/multiple/segment/test"
    @test nr("/multiple/segment/test/") == "/multiple/segment/test/"

    rd_block() do
        c = Client()
        # test_basic_redirect
        create(RdRedirect; old_path = "/redirectme", redirect_link = "/redirectto")
        @test rd_redirects(get(c, "/redirectme/"), "/redirectto"; status = 301)
        delete!(objects(RdRedirect))
        # test_temporary_redirect
        create(RdRedirect; old_path = "/redirectme", redirect_link = "/redirectto", is_permanent = false)
        @test rd_redirects(get(c, "/redirectme/"), "/redirectto"; status = 302)
        delete!(objects(RdRedirect))
        # test_redirect_without_trailing_slash (RedirectMiddleware answers before CommonMiddleware's APPEND_SLASH redirect)
        create(RdRedirect; old_path = "/redirectme", redirect_link = "/redirectto")
        @test Juango.settings.APPEND_SLASH
        @test rd_redirects(get(c, "/redirectme"), "/redirectto"; status = 301)
        delete!(objects(RdRedirect))
        # test_redirect_stripping_query_string
        create(RdRedirect; old_path = "/redirectme?foo=Bar", redirect_link = "/with-query-string-only")
        create(RdRedirect; old_path = "/redirectme", redirect_link = "/without-query-string")
        @test rd_redirects(get(c, "/redirectme/?foo=Bar"), "/with-query-string-only"; status = 301)
        @test rd_redirects(get(c, "/redirectme/?utm_source=irrelevant"), "/without-query-string"; status = 301)
        delete!(objects(RdRedirect))
        # test_redirect_to_page (one site: a local URL)
        christmas = page_at("/home/events/christmas/")
        create(RdRedirect; old_path = "/xmas", redirect_page = christmas)
        @test rd_redirects(get(c, "/xmas/"; host = "test.example.com"), "/events/christmas/"; status = 301)
        delete!(objects(RdRedirect))
    end
    rd_block() do
        c = Client()
        # test_redirect_to_specific_page_route
        home = get(objects(Page); id = 2)
        routable = add_child!(home, RdTests.RdRoutablePage(; title = "Routable Page", live = true))
        contact = page_at("/home/contact-us/")
        add_redirect("/old-path-one", routable; page_route_path = "/render-method-test-custom-template/")
        @test rd_redirects(get(c, "/old-path-one/"; host = "test.example.com"), "/routable-page/render-method-test-custom-template/"; status = 301)
        add_redirect("/old-path-two", routable; page_route_path = "/invalid-route/")
        @test rd_redirects(get(c, "/old-path-two/"; host = "test.example.com"), "/routable-page/"; status = 301)
        add_redirect("/old-path-three", contact; page_route_path = "/route-to-nowhere/")
        @test rd_redirects(get(c, "/old-path-three/"; host = "test.example.com"), "/contact-us/"; status = 301)
    end
    rd_block() do
        c = Client()
        # test_redirect_from_any_site
        contact = page_at("/home/contact-us/")
        create(RdSite; hostname = "other.example.com", port = 80, root_page = contact)
        christmas = page_at("/home/events/christmas/")
        create(RdRedirect; old_path = "/xmas", redirect_page = christmas)
        @test rd_redirects(get(c, "/xmas/"; host = "localhost"), "http://localhost/events/christmas/"; status = 301)
        @test rd_redirects(get(c, "/xmas/"; host = "other.example.com"), "http://localhost/events/christmas/"; status = 301)
    end
    rd_block() do
        c = Client()
        # test_redirect_from_specific_site
        other = create(RdSite; hostname = "other.example.com", port = 80, root_page = page_at("/home/contact-us/"))
        create(RdRedirect; old_path = "/xmas", redirect_page = page_at("/home/events/christmas/"), site = other)
        @test rd_redirects(get(c, "/xmas/"; host = "other.example.com"), "http://localhost/events/christmas/"; status = 301)
        @test get(c, "/xmas/"; host = "localhost").status == 404
        delete!(objects(RdRedirect))
        # test_redirect_without_page_or_link_target
        create(RdRedirect; old_path = "/xmas/", redirect_link = "")
        @test get(c, "/xmas/"; host = "localhost").status == 404
        delete!(objects(RdRedirect))
        # test_redirect_to_page_without_site
        create(RdRedirect; old_path = "/xmas", redirect_page = page_at("/does-not-exist/"))
        @test get(c, "/xmas/"; host = "localhost").status == 404
        delete!(objects(RdRedirect))
    end
    rd_block() do
        c = Client()
        site = create(RdSite; hostname = "other.example.com", port = 80, root_page = page_at("/home/contact-us/"))
        # test_duplicate_redirects_when_match_is_for_generic
        create(RdRedirect; old_path = "/xmas", redirect_link = "/generic")
        create(RdRedirect; site = site, old_path = "/xmas", redirect_link = "/site-specific")
        @test rd_redirects(get(c, "/xmas/"), "/generic"; status = 301)
        # test_duplicate_redirects_when_match_is_for_specific
        @test rd_redirects(get(c, "/xmas/"; host = "other.example.com"), "/site-specific"; status = 301)
        # test_duplicate_redirects_with_query_string_when_match_is_for_generic
        create(RdRedirect; old_path = "/xmas?foo=Bar", redirect_link = "/generic-with-query-string")
        create(RdRedirect; site = site, old_path = "/xmas?foo=Bar", redirect_link = "/site-specific-with-query-string")
        @test rd_redirects(get(c, "/xmas/?foo=Bar"), "/generic-with-query-string"; status = 301)
        @test rd_redirects(get(c, "/xmas/?foo=Baz"), "/generic"; status = 301)
        # test_duplicate_redirects_with_query_string_when_match_is_for_specific_with_qs
        @test rd_redirects(get(c, "/xmas/?foo=Bar"; host = "other.example.com"), "/site-specific-with-query-string"; status = 301)
        @test rd_redirects(get(c, "/xmas/?foo=Baz"; host = "other.example.com"), "/site-specific"; status = 301)
        delete!(objects(RdRedirect))
        # test_duplicate_page_redirects_when_match_is_for_specific
        create(RdRedirect; old_path = "/xmas", redirect_page = page_at("/home/contact-us/"))
        create(RdRedirect; site = site, old_path = "/xmas", redirect_page = page_at("/home/events/christmas/"))
        @test rd_redirects(get(c, "/xmas/"; host = "other.example.com"), "http://localhost/events/christmas/"; status = 301)
    end
    rd_block() do
        c = Client()
        # test_redirect_with_unicode_in_url
        create(RdRedirect; old_path = "/tésting-ünicode", redirect_link = "/redirectto")
        @test rd_redirects(get(c, "/tésting-ünicode/"), "/redirectto"; status = 301)
        @test rd_redirects(get(c, "/t%C3%A9sting-%C3%BCnicode/"), "/redirectto"; status = 301)
        delete!(objects(RdRedirect))
        # test_redirect_with_encoded_url
        create(RdRedirect; old_path = "/t%C3%A9sting-%C3%BCnicode", redirect_link = "/redirectto")
        @test rd_redirects(get(c, "/tésting-ünicode/"), "/redirectto"; status = 301)
        @test rd_redirects(get(c, "/t%C3%A9sting-%C3%BCnicode/"), "/redirectto"; status = 301)
        delete!(objects(RdRedirect))
        # test_encoded_url_case_insensitive
        add_redirect("/games/%eb%a1%9c%ec%8a%a4%ed%8a%b8%ec%95%84%ed%81%ac", "/lost-ark")
        @test rd_redirects(get(c, "/games/로스트아크/"), "/lost-ark"; status = 301)
        @test rd_redirects(get(c, "/games/%EB%A1%9C%EC%8A%A4%ED%8A%B8%EC%95%84%ED%81%AC/"), "/lost-ark"; status = 301)
        # test_reject_null_characters
        @test get(c, "/test%00test/").status == 404
        @test get(c, "/test\0test/").status == 404
        @test get(c, "/test/?foo=%00bar").status == 404
        @test get(c, "/test/?foo=\0bar").status == 404
    end
    rd_block() do
        # test_add_redirect_with_url
        r = add_redirect("/old-path", "/new-path", false)
        @test r.old_path == "/old-path"
        @test r.link == "/new-path"
        @test r.is_permanent === false
        # test_add_redirect_with_page
        christmas = page_at("/home/events/christmas/")
        r = add_redirect("/old-path-2", christmas)
        @test r.old_path == "/old-path-2"
        @test r.link == christmas.url
        @test r.is_permanent === true
    end
end

# --- test_signal_handlers.py --------------------------------------------------------------------------------------

"Wagtail's trigger_page_slug_changed_signal: the slug gets \"-extra\", saved without cleaning (logged as a publication; Wagtail's by its test user)."
function rd_change_slug!(page)
    page.slug *= "-extra"
    JuangoCMS.save_page!(page; clean = false, log_action = "wagtail.publish")
end
"Wagtail's new_page: an EventIndex below the home page."
rd_new_page(home; live = false) = add_child!(home, CT.EventIndex(; title = "Test Page", slug = "test-page", live = live))
"Wagtail's page_path: its URL without the trailing slash."
rd_page_path(page) = rstrip(page_url(page, cms_request()), '/')
"Wagtail's automatic_redirect_exists."
function rd_auto_redirect_exists(old_path; page = nothing)
    qs = filter(objects(RdRedirect); old_path = old_path, automatically_created = true)
    page === nothing || (qs = filter(qs; redirect_page = page.id))
    exists(qs)
end
"""
Wagtail's TestAutocreateRedirects setUp: the default site's root, the event index and another page; the frontend cache
installed with MockBackend (its PURGED_URLS emptied).
"""
function rd_signal_block(f; kw...)
    rd_block(; WAGTAILREDIRECTS_AUTO_CREATE = true, WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS, kw...) do
        fc_installed() do
            site = get(objects(RdSite); is_default_site = true)
            home = site.root_page
            event_index = get(objects(CT.EventIndex))
            other = page_at("/home/about-us/")
            empty!(FcTests.PURGED_URLS)
            f(site, home, event_index, other)
        end
    end
end

@testset "TestAutocreateRedirects" begin
    # test_golden_path
    rd_signal_block() do site, home, event_index, other
        drafts = collect(not_live(descendant_of(objects(Page), event_index)))
        @test length(drafts) == 4
        req = cms_request()
        branch_urls = String[rstrip(page_url(p, req), '/') * rstrip(path, '/')
                             for p in specific(live(descendant_of(objects(Page), event_index; inclusive = true))) for path in get_cached_paths(p)]
        rd_change_slug!(event_index)
        redirects = collect(objects(RdRedirect))
        ids = Set(r.redirect_page_id for r in redirects)
        @test event_index.id in ids
        @test all(d -> d.id in ids, live(descendant_of(objects(Page), event_index)))
        @test all(d -> !(d.id in ids), drafts)
        @test all(r -> r.old_path in branch_urls, redirects)
        @test all(r -> r.automatically_created, redirects)
        @test FcTests.PURGED_URLS == Set(["http://localhost/events/saint-patrick/pointless-suffix", "http://localhost/events/final-event",
                                          "http://localhost/events/christmas", "http://localhost/events", "http://localhost/events/",
                                          "http://localhost/events-extra/", "http://localhost/events-extra/past/", "http://localhost/events/past/"])
    end
    # test_no_redirects_created_when_page_is_root_for_all_sites_it_belongs_to
    rd_signal_block() do site, home, event_index, other
        rd_change_slug!(home)
        @test !exists(objects(RdRedirect))
    end
    # test_handling_of_existing_redirects
    rd_signal_block() do site, home, event_index, other
        descendants = collect(live(descendant_of(objects(Page), event_index)))
        r1 = create(RdRedirect; old_path = rd_normalise(specific(descendants[1]).url), site = site, redirect_link = "/some-place",
                    automatically_created = false)
        r2 = create(RdRedirect; old_path = rd_normalise(specific(descendants[end]).url), site = site, redirect_link = "/some-other-place",
                    automatically_created = true)
        rd_change_slug!(event_index)
        from_db = rd_reload(r1)
        @test (r1.old_path, r1.site_id, r1.is_permanent, r1.redirect_link, r1.redirect_page_id) ==
              (from_db.old_path, from_db.site_id, from_db.is_permanent, from_db.redirect_link, from_db.redirect_page_id)
        @test !exists(filter(objects(RdRedirect); id = r2.id))
        @test exists(filter(objects(RdRedirect); old_path = r2.old_path, site = r2.site_id))
        @test FcTests.PURGED_URLS == Set(["http://localhost/events/saint-patrick/pointless-suffix", "http://localhost/events/final-event",
                                          "http://localhost/events/christmas", "http://localhost/events", "http://localhost/events/",
                                          "http://localhost/events-extra/", "http://localhost/events/past/", "http://localhost/events-extra/past/"])
    end
    # test_redirect_creation_for_custom_route_paths
    rd_signal_block() do site, home, event_index, other
        routable = add_child!(get(objects(Page); id = 2), RdTests.RdRoutablePage(; title = "Routable Page", live = true))
        move_page!(routable, event_index, "last-child")
        @test collect(values_list(order_by(objects(RdRedirect), "redirect_page_route_path"), :old_path, :redirect_page, :redirect_page_route_path)) ==
              [("/routable-page", routable.id, ""), ("/routable-page/not-a-valid-route", routable.id, "/not-a-valid-route"),
               ("/routable-page/render-method-test", routable.id, "/render-method-test/")]
        @test FcTests.PURGED_URLS == Set(["http://localhost/routable-page", "http://localhost/routable-page/", "http://localhost/events/routable-page/",
                                          "http://localhost/routable-page/not-a-valid-route", "http://localhost/routable-page/render-method-test"])
    end
    # test_no_redirects_created_when_pages_are_moved_to_a_different_site
    rd_signal_block() do site, home, event_index, other
        home2 = add_child!(get(objects(Page); depth = 1), Page(; title = "Second home", slug = "second-home"))
        create(RdSite; root_page = home2, hostname = "newsite.com", port = 80)
        move_page!(event_index, home2, "last-child")
        @test !exists(objects(RdRedirect))
    end
    # test_no_redirects_created_if_disabled
    rd_signal_block(; WAGTAILREDIRECTS_AUTO_CREATE = false) do site, home, event_index, other
        rd_change_slug!(event_index)
        @test !exists(objects(RdRedirect))
    end
    # test_no_redirects_created_for_draft_page_slug_change
    rd_signal_block() do site, home, event_index, other
        draft = rd_new_page(home; live = false)
        old = rd_page_path(draft)
        rd_change_slug!(draft)
        @test !rd_auto_redirect_exists(old)
    end
    # test_redirects_created_for_live_page_move
    rd_signal_block() do site, home, event_index, other
        old = rd_page_path(event_index)
        move_page!(event_index, other, "last-child")
        @test rd_auto_redirect_exists(old; page = event_index)
    end
    # test_no_redirects_created_for_draft_page_move
    rd_signal_block() do site, home, event_index, other
        draft = rd_new_page(home; live = false)
        old = rd_page_path(draft)
        move_page!(draft, other, "last-child")
        @test !rd_auto_redirect_exists(old)
    end
    # test_redirects_created_for_draft_page_slug_change_when_always
    rd_signal_block(; WAGTAILREDIRECTS_AUTO_CREATE = "always") do site, home, event_index, other
        draft = rd_new_page(home; live = false)
        old = rd_page_path(draft)
        rd_change_slug!(draft)
        @test rd_auto_redirect_exists(old)
    end
    # test_redirects_created_for_draft_page_move_when_always
    rd_signal_block(; WAGTAILREDIRECTS_AUTO_CREATE = "always") do site, home, event_index, other
        draft = rd_new_page(home; live = false)
        old = rd_page_path(draft)
        move_page!(draft, other, "last-child")
        @test rd_auto_redirect_exists(old)
    end
    # test_pre_process_with_empty_batch_does_not_delete_redirects
    rd_signal_block() do site, home, event_index, other
        r = create(RdRedirect; old_path = "/old-url", site = site, redirect_link = "/new-url", automatically_created = true)
        batch = JuangoCMS.BatchRedirectCreator(; max_size = 2000, ignore_conflicts = true)
        JuangoCMS.batch_process!(batch)
        @test exists(filter(objects(RdRedirect); id = r.id))
        @test !exists(exclude(objects(RdRedirect); id = r.id))
    end
    # test_slug_change_when_url_does_not_depend_on_slug (Wagtail patches SingleEventPage's get_url_parts; here a page type
    # whose URL is its parent's and its id, below the events)
    rd_signal_block() do site, home, event_index, other
        r = create(RdRedirect; old_path = "/events/old-url", site = site, redirect_link = "/events", automatically_created = true)
        p = add_child!(event_index, RdTests.RdSlugIndependentPage(; title = "Slug independent", live = true))
        delete!(exclude(objects(RdRedirect); id = r.id))
        rd_change_slug!(p)
        @test exists(filter(objects(RdRedirect); id = r.id))
        @test !exists(exclude(objects(RdRedirect); id = r.id))
    end
end

# --- test_permissions.py --------------------------------------------------------------------------------------------

@testset "TestRedirectPermissions" begin
    # test_permissions_direct_import_deprecated: left out (no deprecated permissions module)
    # test_get_from_registry
    p = JuangoCMS.redirect_permission_policy()
    @test p isa ModelPermissionPolicy
    @test p.model === RdRedirect
end
