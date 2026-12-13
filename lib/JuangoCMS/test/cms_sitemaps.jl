# The sitemaps app, "cmssitemaps" (src/sitemaps/sitemaps.jl, on Juango's sitemaps), with Wagtail's tests ported:
# wagtail/contrib/sitemaps/tests.py. Wagtail's `sitemap.get_urls(1, site, protocol)` is Juango's `sitemap_entries` (entries
# with `loc` and `lastmod`), and its `latest_lastmod` the view's Last-Modified header. Left out, each where it would be:
# the query counts (Wagtail's numbers count its own queries) and Django's CurrentSiteMiddleware variant. Helpers are named sm_.
# julia --project=test lib/JuangoCMS/test/cms_sitemaps.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

# (Wagtail's EventIndex.get_sitemap_urls: its past events' URL too)
JuangoCMS.get_sitemap_urls(p::CT.EventIndex, req = nothing) =
    vcat(default_sitemap_urls(p, req), Any[Dict{String,Any}("location" => page_full_url(p, req) * "past/", "lastmod" => p.latest_revision_created_at)])

# (Wagtail's test URLs: sitemap.xml, sitemap-simple.xml without alternates, sitemap-index.xml with two sections)
const SM_SECTIONS = Dict("pages" => cms_sitemap(), "events" => cms_sitemap())
const SM_URLCONF = Any[
    Juango.path("sitemap.xml", Juango.sitemap_view(Dict("wagtail" => cms_sitemap()))),
    Juango.path("sitemap-simple.xml", Juango.sitemap_view(Dict("wagtail" => cms_sitemap(; alternates = false)))),
    Juango.path("sitemap-index.xml", Juango.sitemap_index_view(SM_SECTIONS)),
    Juango.path("sitemap-<str:section>.xml", Juango.sitemap_view(SM_SECTIONS); name = "sitemap"),
    cms_urls()...]
sm_block(f; kw...) = tr_block(; fixture = false, ROOT_URLCONF = SM_URLCONF, kw...) do
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssitemaps"])) do
        tr_initial_pages()
        f()
    end
end
"A time in UTC: aware with USE_TZ, else naive (Wagtail's assertDatesEqual makes the expected one naive then)."
sm_utc(y, m, d, h) = Juango.settings.USE_TZ ? Juango.TimeZones.ZonedDateTime(DateTime(y, m, d, h), Juango.TimeZones.tz"UTC") : DateTime(y, m, d, h)
sm_dates_equal(actual, expected) = actual == expected
sm_request(path = "/sitemap.xml"; host = "localhost") = cms_request(path; host = host)
"Wagtail's `sitemap.get_urls(1, django_site, protocol)`: the entries of the first page."
sm_urls(s, req) = Juango.sitemap_entries(req, s, Juango.sitemap_items(s, req), 1)
sm_content_type_ok(r) = startswith(something(Juango.getheader(r, "Content-Type"), ""), "application/xml")   # (Juango's: with "; charset=utf-8")

"TestSitemapGenerator's setUp."
function sm_generator_setup()
    home_page = get(objects(Page); depth = 2)
    child_page = add_child!(home_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = true,
                                                     last_published_at = sm_utc(2017, 1, 1, 12), latest_revision_created_at = sm_utc(2017, 2, 1, 12)))
    unpublished_child_page = add_child!(home_page, CT.SimplePage(; title = "Unpublished", slug = "unpublished", content = "hello", live = false))
    protected_child_page = add_child!(home_page, CT.SimplePage(; title = "Protected", slug = "protected", content = "hello", live = true))
    create(PageViewRestriction; page = protected_child_page, restriction_type = "password", password = "hello")
    page_with_no_last_publish_date = add_child!(home_page, CT.SimplePage(; title = "I have no last publish date :-(", slug = "no-last-publish-date",
                                                                         content = "hello", live = true, latest_revision_created_at = sm_utc(2017, 2, 1, 12)))
    root_page = get(objects(Page); depth = 1)
    other_site_homepage = add_child!(root_page, CT.SimplePage(; title = "Another site", slug = "another-site", content = "bonjour", live = true))
    create(JuangoCMS.Site; hostname = "other.example.com", port = 80, root_page = other_site_homepage)
    JuangoCMS.clear_site_root_paths_cache!()
    (; home_page, child_page, unpublished_child_page, protected_child_page, page_with_no_last_publish_date, other_site_homepage)
end
sm_ids(pages) = Set(p.id for p in pages)

@testset "TestSitemapGenerator" begin
    sm_block() do
        s = sm_generator_setup()
        # test_items
        req = sm_request()
        pages = sm_ids(Juango.sitemap_items(cms_sitemap(), req))
        @test s.child_page.id in pages
        @test !(s.unpublished_child_page.id in pages)
        @test !(s.protected_child_page.id in pages)

        # test_get_urls_without_request, test_get_urls_with_request_site_cache (and their _with_i18n variants; Wagtail's query
        # counts left out)
        for i18n in (false, true)
            override_settings(; WAGTAIL_I18N_ENABLED = i18n) do
                urls = [u.loc for u in sm_urls(cms_sitemap(), sm_request())]
                @test "http://localhost/" in urls                # (the homepage)
                @test "http://localhost/hello-world/" in urls    # (the child page)
            end
        end

        # test_lastmod_uses_last_published_date
        urls = sm_urls(cms_sitemap(), sm_request())
        lm(loc) = only([u.lastmod for u in urls if u.loc == loc])
        @test sm_dates_equal(lm("http://localhost/hello-world/"), sm_utc(2017, 1, 1, 12))
        # (no last_published_at: the latest revision's time)
        @test sm_dates_equal(lm("http://localhost/no-last-publish-date/"), sm_utc(2017, 2, 1, 12))

        # test_latest_lastmod_missing (the homepage has none: no Last-Modified)
        @test Juango.getheader(get(Client(), "/sitemap.xml"), "Last-Modified") === nothing
        # test_latest_lastmod
        home = get(objects(Page); id = s.home_page.id)
        home.last_published_at = sm_utc(2017, 3, 1, 12)
        save_page!(home)
        @test Juango.getheader(get(Client(), "/sitemap.xml"), "Last-Modified") == "Wed, 01 Mar 2017 12:00:00 GMT"

        # test_non_default_site
        pages = sm_ids(Juango.sitemap_items(cms_sitemap(), sm_request(; host = "other.example.com")))
        @test s.other_site_homepage.id in pages
        @test !(s.child_page.id in pages)

        # test_get_urls_uses_specific (an event index has an extra URL)
        add_child!(get(objects(Page); id = s.home_page.id), CT.EventIndex(; title = "Events", slug = "events", live = true))
        urls = [u.loc for u in sm_urls(cms_sitemap(), sm_request())]
        @test "http://localhost/events/" in urls          # (its own)
        @test "http://localhost/events/past/" in urls     # (its sub view's)

        # test_sitemap_view_returns_404_for_unrecognized_host
        Juango.update!(objects(JuangoCMS.Site); is_default_site = false)
        JuangoCMS.clear_site_root_paths_cache!()
        @test get(Client(; host = "127.0.0.1"), "/sitemap.xml").status == 404
    end
end

@testset "TestIndexView, TestSitemapView" begin
    sm_block() do
        # test_index_view
        r = get(Client(), "/sitemap-index.xml")
        @test r.status == 200 && sm_content_type_ok(r)
        @test occursin("/sitemap-pages.xml</loc>", text(r)) && occursin("/sitemap-events.xml</loc>", text(r))     # (the sections)
        @test occursin("<loc>http://localhost/</loc>", text(get(Client(), "/sitemap-pages.xml")))
        # test_sitemap_view
        r = get(Client(), "/sitemap.xml")
        @test r.status == 200 && sm_content_type_ok(r)
        # (test_sitemap_view_with_current_site_middleware: Django's middleware setting variant, left out)
    end
end

const SM_LANGS = [("en", "English"), ("fr", "French"), ("de", "German")]
"TestMultiLanguageSitemapView's setUp."
function sm_multilang_setup()
    en_locale = first(order_by(objects(Locale), "id"))
    fr_locale = create(Locale; language_code = "fr")
    de_locale = create(Locale; language_code = "de")
    en_homepage = get(objects(Page); depth = 2)
    fr_homepage = copy_for_translation(en_homepage, fr_locale)
    publish!(save_revision!(fr_homepage))
    publish!(save_revision!(copy_for_translation(en_homepage, de_locale)))
    en_blog_index = add_child!(en_homepage, TR.TestPage(; title = "Blog", slug = "blog"))
    publish!(save_revision!(copy_for_translation(en_blog_index, fr_locale)))
    save_revision!(copy_for_translation(en_blog_index, de_locale))
    en_blog_post = add_child!(en_blog_index, TR.TestPage(; title = "Blog post", slug = "blog-post"))
    (; en_locale, fr_locale, de_locale, en_homepage = get(objects(Page); id = en_homepage.id), fr_homepage, en_blog_index, en_blog_post)
end
sm_ml_block(f) = sm_block(; LANGUAGES = SM_LANGS, WAGTAIL_CONTENT_LANGUAGES = SM_LANGS, WAGTAIL_I18N_ENABLED = true) do
    f(sm_multilang_setup())
end
sm_count(h, s) = count(s, h)
"A published translation of a page, under another slug (Wagtail's copy_for_translation, slug change, save_revision().publish())."
function sm_translate(page, locale, slug)
    t = copy_for_translation(page, locale)
    t.slug = slug
    publish!(save_revision!(t))
    t
end

@testset "TestMultiLanguageSitemapView" begin
    sm_ml_block() do s
        # test_sitemap_view_with_alternates
        r = get(Client(), "/sitemap.xml")
        @test r.status == 200 && sm_content_type_ok(r)
        h = text(r)
        @test occursin("rel=\"alternate\" hreflang=\"en\" href=\"http://localhost/\"", h)
        @test occursin("rel=\"alternate\" hreflang=\"fr\" href=\"http://localhost/\"", h)
        @test occursin("rel=\"alternate\" hreflang=\"de\" href=\"http://localhost/\"", h)
        @test occursin("rel=\"alternate\" hreflang=\"en\" href=\"http://localhost/blog/\"", h)
        @test occursin("rel=\"alternate\" hreflang=\"fr\" href=\"http://localhost/blog/\"", h)
        @test !occursin("rel=\"alternate\" hreflang=\"de\" href=\"http://localhost/blog/\"", h)
        @test occursin("<loc>http://localhost/blog/blog-post/</loc>", h)
        @test !occursin("rel=\"alternate\" hreflang=\"en\" href=\"http://localhost/blog/blog-post/\"", h)

        # test_sitemap_view_without_alternates
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            r = get(Client(), "/sitemap.xml")
            @test r.status == 200 && sm_content_type_ok(r)
            @test occursin("<loc>http://localhost/</loc>", text(r)) && !occursin("rel=\"alternate\"", text(r))
        end
        r = get(Client(), "/sitemap-simple.xml")
        @test r.status == 200 && sm_content_type_ok(r)
        @test occursin("<loc>http://localhost/</loc>", text(r)) && !occursin("rel=\"alternate\"", text(r))

        # test_sitemap_lists_one_url_per_page
        sm = cms_sitemap(; alternates = true)
        req = sm_request()
        @test length(sm_urls(sm, req)) == length(Juango.sitemap_items(sm, req))
    end
    sm_ml_block() do s
        # test_sitemap_lists_each_translation_once
        en_page = add_child!(s.en_homepage, TR.TestPage(; title = "About", slug = "about"))
        sm_translate(en_page, s.fr_locale, "a-propos")
        for url in ("/sitemap.xml", "/sitemap-simple.xml")
            h = text(get(Client(), url))
            @test sm_count(h, "<loc>http://localhost/about/</loc>") == 1
            @test sm_count(h, "<loc>http://localhost/a-propos/</loc>") == 1
        end
    end
    sm_ml_block() do s
        # test_sitemap_includes_page_only_in_other_locale
        add_child!(get(objects(Page); id = s.fr_homepage.id), TR.TestPage(; title = "French only", slug = "french-only"))
        for url in ("/sitemap.xml", "/sitemap-simple.xml")
            @test sm_count(text(get(Client(), url)), "<loc>http://localhost/french-only/</loc>") == 1
        end
        # test_sitemap_excludes_other_locales_when_i18n_disabled
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            @test !occursin("french-only", text(get(Client(), "/sitemap.xml")))
        end
    end
    sm_ml_block() do s
        # test_sitemap_includes_translation_of_unpublished_page
        en_page = add_child!(s.en_homepage, TR.TestPage(; title = "Draft in English", slug = "draft-in-english"))
        sm_translate(en_page, s.fr_locale, "published-in-french")
        sm_translate(en_page, s.de_locale, "published-in-german")
        unpublish!(get(objects(TR.TestPage); id = en_page.id))
        for url in ("/sitemap.xml", "/sitemap-simple.xml")
            h = text(get(Client(), url))
            @test sm_count(h, "<loc>http://localhost/published-in-french/</loc>") == 1
            @test sm_count(h, "<loc>http://localhost/published-in-german/</loc>") == 1
            @test !occursin("draft-in-english", h)
        end
        # (the alternates still link the translations when the default locale's page isn't live)
        h = text(get(Client(), "/sitemap.xml"))
        @test sm_count(h, "rel=\"alternate\" hreflang=\"de\" href=\"http://localhost/published-in-german/\"") == 2
        @test !occursin("hreflang=\"en\" href=\"http://localhost/draft-in-english/\"", h)
    end
    sm_ml_block() do s
        # test_sitemap_includes_public_translation_of_private_page
        en_page = add_child!(s.en_homepage, TR.TestPage(; title = "Private in English", slug = "private-in-english"))
        sm_translate(en_page, s.fr_locale, "public-in-french")
        create(PageViewRestriction; page = en_page, restriction_type = "password", password = "hello")
        for url in ("/sitemap.xml", "/sitemap-simple.xml")
            h = text(get(Client(), url))
            @test sm_count(h, "<loc>http://localhost/public-in-french/</loc>") == 1
            @test !occursin("private-in-english", h)
        end
    end
end
