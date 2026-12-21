# Django's sitemap tests, ported (#227): tests/sitemaps_tests (HTTPSitemapTests, HTTPSSitemapTests,
# GenericViewsSitemapTests' equivalent, the flatpages sitemap).
# julia --project=test test/django_sitemaps.jl   (see setup.jl)
#
# Juango's sitemaps are values (`Sitemap(items; location, lastmod, ...)`) served by sitemap_urls, not
# classes with methods. Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DsmTestModel
    name = CharField(max_length = 100)
    lastmod = DateTimeField(null = true)
    Meta(table = "dsm_testmodel", ordering = ["id"])
end
@model struct DsmI18nTestModel
    name = CharField(max_length = 100)
    Meta(table = "dsm_i18ntestmodel", ordering = ["id"])
end
Juango.get_absolute_url(o::DsmI18nTestModel) = reverse_url("dsm_i18n_testmodel"; id = o.id)
redirect_stdout(devnull) do
    Juango.sync_models!([DsmTestModel, DsmI18nTestModel]); append!(PORT_MODELS, [DsmTestModel, DsmI18nTestModel])
end

const DSM_NS = """<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">"""
dsm_urlset(body) = """<?xml version="1.0" encoding="UTF-8"?>\n$DSM_NS\n$body</urlset>\n"""
dsm_index(body) = """<?xml version="1.0" encoding="UTF-8"?>\n<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n$body</sitemapindex>\n"""

@testset "django sitemaps" begin
    port_block() do
        save!(DsmTestModel(name = "Test Object", lastmod = DateTime(2013, 3, 13, 10)))
        # SimpleSitemap: one location, changefreq "never", priority 0.5, lastmod now (here: a fixed day)
        simple = Sitemap(["/location/"]; changefreq = "never", priority = 0.5, lastmod = DateTime(2013, 3, 13, 10))
        simple_paged = Sitemap(["/location/", "/location2/"]; limit = 1)
        empty_ = Sitemap(String[])
        fixed = Sitemap(["/location/"]; lastmod = DateTime(2013, 3, 13, 10))
        fixed_date = Sitemap(["/location/"]; lastmod = Date(2013, 3, 13))
        fixed_tz = Sitemap(["/location/"]; lastmod = Juango.TimeZones.ZonedDateTime(DateTime(2013, 3, 13, 10), Juango.TimeZones.TimeZone("Asia/Bangkok")))
        mixed = Sitemap([(u = "/a/", m = DateTime(2013, 3, 13, 10)), (u = "/b/", m = nothing)]; location = x -> x.u, lastmod = x -> x.m)
        asc = Sitemap([(u = "/a/", m = DateTime(2013, 3, 12)), (u = "/b/", m = DateTime(2013, 3, 13))]; location = x -> x.u, lastmod = x -> x.m)
        desc = Sitemap([(u = "/b/", m = DateTime(2013, 3, 13)), (u = "/a/", m = DateTime(2013, 3, 12))]; location = x -> x.u, lastmod = x -> x.m)
        model_sm = Sitemap(() -> objects(DsmTestModel); location = o -> "/testmodel/$(o.id)/", lastmod = :lastmod)
        https_sm = Sitemap(["/location/"]; protocol = "https", changefreq = "never", priority = 0.5)
        old = settings.ROOT_URLCONF
        mk(prefix, d; kw...) = path(prefix, include_urls(sitemap_urls(d; kw...)))
        configure!(ROOT_URLCONF = vcat(old, [
            mk("simple/", Dict("simple" => simple); index = true), mk("single/", Dict("simple" => simple)),
            mk("paged/", Dict("simple" => simple_paged)), mk("empty/", Dict("empty" => empty_)),
            mk("lastmod/", Dict("fixed" => fixed)), mk("lastmod-date/", Dict("fixed" => fixed_date)),
            mk("lastmod-tz/", Dict("fixed" => fixed_tz)), mk("lastmod-mixed/", Dict("mixed" => mixed)),
            mk("lastmod-asc/", Dict("s" => asc)), mk("lastmod-desc/", Dict("s" => desc)),
            mk("models/", Dict("m" => model_sm)), mk("https/", Dict("simple" => https_sm); index = true),
            mk("two/", Dict("simple" => simple, "fixed" => fixed)),
            mk("idx-mixed/", Dict("mixed" => mixed); index = true), mk("idx-asc/", Dict("asc" => asc, "simple" => simple); index = true),
            mk("idx-none/", Dict("simple" => simple, "paged" => simple_paged); index = true),
            mk("idx-paged/", Dict("p" => Sitemap(["/a/", "/b/"]; limit = 1, lastmod = DateTime(2014, 3, 13, 10))); index = true)]))
        try
            c = Client()
            r = get(c, "/simple/sitemap.xml")                                             # test_simple_sitemap_index
            @test text(r) == dsm_index("<sitemap><loc>http://testserver/simple/sitemap-simple.xml</loc><lastmod>2013-03-13T10:00:00</lastmod></sitemap>\n")
            @test getheader(r, "Last-Modified") == "Wed, 13 Mar 2013 10:00:00 GMT"         # (the index's Last-Modified, #590)
            r = get(c, "/idx-mixed/sitemap.xml")                                          # test_callable_sitemod_partial (index)
            @test getheader(r, "Last-Modified") === nothing && !occursin("<lastmod>", text(r))
            r = get(c, "/idx-asc/sitemap.xml")                                            # test_sitemaps_lastmod_ascending (index: the latest section's)
            @test getheader(r, "Last-Modified") == "Wed, 13 Mar 2013 10:00:00 GMT"
            @test occursin("sitemap-asc.xml</loc><lastmod>2013-03-13T00:00:00</lastmod>", text(r))
            @test getheader(get(c, "/idx-none/sitemap.xml"), "Last-Modified") === nothing   # test_sitemaps_lastmod_mixed (a section without lastmod)
            r = get(c, "/idx-paged/sitemap.xml")                                          # (every page of a section has its lastmod, as Django's)
            @test count("<lastmod>2014-03-13T10:00:00</lastmod>", text(r)) == 2
            @test getheader(r, "Last-Modified") == "Thu, 13 Mar 2014 10:00:00 GMT"
            r = get(c, "/simple/sitemap-simple.xml")                                      # test_simple_sitemap_section
            want = dsm_urlset("<url><loc>http://testserver/location/</loc><lastmod>2013-03-13</lastmod><changefreq>never</changefreq><priority>0.5</priority></url>\n")
            @test text(r) == want
            @test text(get(c, "/single/sitemap.xml")) == want                             # test_simple_sitemap
            r = get(c, "/simple/sitemap-simple2.xml")                                     # test_no_section
            @test r.status == 404
            @test get(c, "/single/sitemap.xml?p=0").status == 404                         # test_empty_page
            @test get(c, "/single/sitemap.xml?p=test").status == 404                      # test_page_not_int
            @test_throws Http404 Juango.page_param(Request("GET", "/x/?p=test"))
            e = try Juango.page_param(Request("GET", "/x/?p=test")) catch e; e end
            @test occursin("No page 'test'", sprint(showerror, e))
            e = try Juango.page_param(Request("GET", "/x/?p=0")) catch e; e end
            @test occursin("Page 0 empty", sprint(showerror, e))
            x = text(get(c, "/paged/sitemap.xml?p=2"))                                    # test_paged_sitemap
            @test occursin("<loc>http://testserver/location2/</loc>", x) && !occursin("/location/<", x)
            @test get(c, "/paged/sitemap.xml?p=3").status == 404
            @test text(get(c, "/empty/sitemap.xml")) == dsm_urlset("")                     # test_empty_sitemap
            r = get(c, "/single/sitemap.xml")                                              # test_x_robots_sitemap
            @test getheader(r, "X-Robots-Tag") == "noindex, noodp, noarchive"
            @test getheader(get(c, "/lastmod/sitemap.xml"), "Last-Modified") == "Wed, 13 Mar 2013 10:00:00 GMT"   # test_sitemap_last_modified
            @test getheader(get(c, "/lastmod-date/sitemap.xml"), "Last-Modified") == "Wed, 13 Mar 2013 00:00:00 GMT"   # test_sitemap_last_modified_date
            @test getheader(get(c, "/lastmod-tz/sitemap.xml"), "Last-Modified") == "Wed, 13 Mar 2013 03:00:00 GMT"     # test_sitemap_last_modified_tz
            @test getheader(get(c, "/empty/sitemap.xml"), "Last-Modified") === nothing   # test_sitemap_last_modified_missing
            @test getheader(get(c, "/lastmod-mixed/sitemap.xml"), "Last-Modified") === nothing   # test_sitemap_last_modified_mixed
            @test getheader(get(c, "/lastmod-asc/sitemap.xml"), "Last-Modified") == "Wed, 13 Mar 2013 00:00:00 GMT"   # test_sitemaps_lastmod_ascending
            @test getheader(get(c, "/lastmod-desc/sitemap.xml"), "Last-Modified") == "Wed, 13 Mar 2013 00:00:00 GMT"  # test_sitemaps_lastmod_descending
            x = text(get(c, "/models/sitemap.xml"))                                        # test_sitemap_item (model items, lastmod field)
            id = only(objects(DsmTestModel)).id
            @test occursin("<url><loc>http://testserver/testmodel/$id/</loc><lastmod>2013-03-13</lastmod></url>", x)
            x = text(get(c, "/two/sitemap.xml"))                                           # test_sitemap_index_with_two_sections (sorted)
            @test findfirst("sitemap-fixed.xml", x)[1] < findfirst("sitemap-simple.xml", x)[1]
            x = text(get(c, "/https/sitemap.xml"))                                         # HTTPSSitemapTests: test_sitemap_index
            @test occursin("<loc>https://testserver/https/sitemap-simple.xml</loc>", x)
            @test occursin("<loc>https://testserver/location/</loc>", text(get(c, "/https/sitemap-simple.xml")))   # test_sitemap_section
            r = get(c, "/single/sitemap.xml"; secure = true)                              # HTTPSDetectionSitemapTests
            @test occursin("<loc>https://testserver/location/</loc>", text(r))
            mixed_tz = Sitemap(["/x/"]; lastmod = Juango.TimeZones.ZonedDateTime(DateTime(2013, 3, 13, 10), Juango.TimeZones.TimeZone("Asia/Bangkok")))
            x = text(Juango.sitemap_index_view(Dict("s" => mixed_tz))(Request("GET", "/sitemap.xml"; headers = Dict("host" => "testserver"))))
            @test occursin("<lastmod>2013-03-13T10:00:00+07:00</lastmod>", x)             # (an index lastmod keeps its offset: Django's date:"c")
        finally
            configure!(ROOT_URLCONF = old)
        end
    end
    # not translated: Sitemap.get_urls(site=...),
    # the sites framework's domain (Juango uses the request's host unless SITE_DOMAIN is set), ping_google
    # (removed in Django 5), cached index views
end

@testset "django sitemaps: i18n and templates (#532)" begin
    port_block() do
        save!(DsmTestModel(name = "Test Object", lastmod = DateTime(2013, 3, 13, 10)))
        i18n_obj = save!(DsmI18nTestModel(name = "Test Object"))
        simple = Sitemap(["/location/"]; changefreq = "never", priority = 0.5, lastmod = DateTime(2013, 3, 13, 10))
        i18n_items = () -> objects(DsmI18nTestModel)
        i18n_simple = Sitemap(i18n_items; changefreq = "never", priority = 0.5, i18n = true)
        i18n_alt = Sitemap(i18n_simple; alternates = true)
        i18n_limited = Sitemap(i18n_alt; languages = ["en", "es"])
        i18n_xdefault = Sitemap(i18n_alt; x_default = true)
        only_pt(o) = o.name == "Only for PT" ? ["pt"] : Juango.sitemap_languages(i18n_simple)
        by_lang = Sitemap(i18n_simple; get_languages_for_item = only_pt)
        by_lang_alt = Sitemap(i18n_xdefault; get_languages_for_item = only_pt)
        write(joinpath(TPL, "dsm_custom_sitemap.xml"), """<?xml version="1.0" encoding="UTF-8"?>
<!-- This is a customized template -->
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
{% spaceless %}
{% for url in urlset %}
  <url>
    <loc>{{ url.location }}</loc>
    {% if url.lastmod %}<lastmod>{{ url.lastmod|date:"Y-m-d" }}</lastmod>{% endif %}
    {% if url.changefreq %}<changefreq>{{ url.changefreq }}</changefreq>{% endif %}
    {% if url.priority %}<priority>{{ url.priority }}</priority>{% endif %}
  </url>
{% endfor %}
{% endspaceless %}
</urlset>
""")
        write(joinpath(TPL, "dsm_custom_sitemap_lastmod_index.xml"), """<?xml version="1.0" encoding="UTF-8"?>
<!-- This is a customized template -->
<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
{% spaceless %}
{% for site in sitemaps %}
    <sitemap>
        <loc>{{ site.location }}</loc>
        {% if site.last_mod %}
        <lastmod>{{ site.last_mod|date:"c" }}</lastmod>
        {% endif %}
    </sitemap>
{% endfor %}
{% endspaceless %}
</sitemapindex>
""")
        old = settings.ROOT_URLCONF
        single(d) = Juango.sitemap_view(d)
        configure!(ROOT_URLCONF = vcat(old, [
            path("simple/i18n.xml", single(Dict("i18n" => i18n_simple))),
            path("alternates/i18n.xml", single(Dict("i18n-alternates" => i18n_alt))),
            path("limited/i18n.xml", single(Dict("i18n-limited" => i18n_limited))),
            path("x-default/i18n.xml", single(Dict("i18n-xdefault" => i18n_xdefault))),
            path("item-by-lang/i18n.xml", single(Dict("i18n-item-by-lang" => by_lang))),
            path("item-by-lang-alternates/i18n.xml", single(Dict("i18n-item-by-lang-alternates" => by_lang_alt))),
            path("simple/custom-sitemap.xml", Juango.sitemap_view(Dict("simple" => simple); template_name = "dsm_custom_sitemap.xml")),
            path("simple/custom-lastmod-index.xml", Juango.sitemap_index_view(Dict("simple" => simple);
                 template_name = "dsm_custom_sitemap_lastmod_index.xml", sitemap_url_name = "dsm_sitemap_section")),
            path("simple/sitemap-<str:section>.xml", Juango.sitemap_view(Dict("simple" => simple)); name = "dsm_sitemap_section"),
            path("simple/text.xml", Juango.sitemap_view(Dict("simple" => simple); content_type = "text/xml")),
            i18n_patterns(path("i18n/testmodel/<int:id>/", req -> HttpResponse(""); name = "dsm_i18n_testmodel"))]))
        try
            c = Client()
            base, pk = "http://testserver", i18n_obj.id
            u(lang, id = pk) = "<url><loc>$base/$lang/i18n/testmodel/$id/</loc><changefreq>never</changefreq><priority>0.5</priority>"
            alt(lang, id = pk) = "<xhtml:link rel=\"alternate\" hreflang=\"$lang\" href=\"$base/$lang/i18n/testmodel/$id/\"/>"
            xdef(id = pk) = "<xhtml:link rel=\"alternate\" hreflang=\"x-default\" href=\"$base/i18n/testmodel/$id/\"/>"
            body(x) = replace(x, r"^.*?<urlset[^>]*>\n"s => "", r"</urlset>\n$" => "", "\n" => "")
            override_settings(LANGUAGES = [("en", "English"), ("pt", "Portuguese")]) do
                x = text(get(c, "/simple/i18n.xml"))                                       # test_simple_i18n_sitemap_index
                @test body(x) == u("en") * "</url>" * u("pt") * "</url>"
                x = text(get(c, "/alternates/i18n.xml"))                                   # test_alternate_i18n_sitemap_index
                @test body(x) == u("en") * alt("en") * alt("pt") * "</url>" * u("pt") * alt("en") * alt("pt") * "</url>"
                x = text(get(c, "/x-default/i18n.xml"))                                    # test_alternate_i18n_sitemap_xdefault
                @test body(x) == u("en") * alt("en") * alt("pt") * xdef() * "</url>" * u("pt") * alt("en") * alt("pt") * xdef() * "</url>"
                only = save!(DsmI18nTestModel(name = "Only for PT"))
                x = text(get(c, "/item-by-lang/i18n.xml"))                                 # test_language_for_item_i18n_sitemap
                @test body(x) == u("en") * "</url>" * u("pt") * "</url>" * u("pt", only.id) * "</url>"
                x = text(get(c, "/item-by-lang-alternates/i18n.xml"))                      # test_alternate_language_for_item_i18n_sitemap
                @test body(x) == u("en") * alt("en") * alt("pt") * xdef() * "</url>" * u("pt") * alt("en") * alt("pt") * xdef() * "</url>" *
                                 u("pt", only.id) * alt("pt", only.id) * "</url>"
                delete!(only)
            end
            override_settings(LANGUAGES = [("en", "English"), ("pt", "Portuguese"), ("es", "Spanish")]) do
                x = text(get(c, "/limited/i18n.xml"))                                      # test_alternate_i18n_sitemap_limited
                @test body(x) == u("en") * alt("en") * alt("es") * "</url>" * u("es") * alt("en") * alt("es") * "</url>"
            end
            # (pages count every (item, language): a limit of 1 gives a page per language)
            @test Juango.num_pages(Sitemap(i18n_simple; limit = 1), Juango.sitemap_items(i18n_simple)) == length(settings.LANGUAGES)

            x = text(get(c, "/simple/custom-sitemap.xml"))                                 # test_simple_custom_sitemap
            @test occursin("<!-- This is a customized template -->", x)
            @test occursin("<url><loc>$base/location/</loc><lastmod>2013-03-13</lastmod><changefreq>never</changefreq><priority>0.5</priority></url>", x)
            x = text(get(c, "/simple/custom-lastmod-index.xml"))                           # test_simple_sitemap_custom_lastmod_index
            @test occursin("<!-- This is a customized template -->", x)
            @test occursin("<sitemap><loc>$base/simple/sitemap-simple.xml</loc><lastmod>2013-03-13T10:00:00</lastmod></sitemap>", x)
            r = get(c, "/simple/text.xml")                                                 # (content_type)
            @test getheader(r, "Content-Type") == "text/xml"
            r = get(c, "/simple/custom-sitemap.xml")
            @test startswith(getheader(r, "Content-Type"), "application/xml") && getheader(r, "X-Robots-Tag") == "noindex, noodp, noarchive"
        finally
            configure!(ROOT_URLCONF = old)
        end
    end
end
