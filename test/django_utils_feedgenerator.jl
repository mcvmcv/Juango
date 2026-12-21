# Django's utils_tests test_feedgenerator.py, ported (#227, #517): get_tag_uri, rfc2822_date, rfc3339_date and the
# feed generators (Rss201rev2Feed, Atom1Feed, Stylesheet).
# julia --project=test test/django_utils_feedgenerator.jl   (see setup.jl; no database needed)
#
# Not translated: the SimpleLazyObject mock (a function as the URL is read when the feed is written instead).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
using Juango.TimeZones

@testset "django utils_tests test_feedgenerator: FeedgeneratorTests" begin
    @test Juango.get_tag_uri("http://example.org/foo/bar#headline", Date(2004, 10, 25)) == "tag:example.org,2004-10-25:/foo/bar/headline"
    @test Juango.get_tag_uri("http://www.example.org:8000/2008/11/14/django#headline", DateTime(2008, 11, 14, 13, 37, 0)) ==
          "tag:www.example.org,2008-11-14:/2008/11/14/django/headline"
    @test Juango.rfc2822_date(DateTime(2008, 11, 14, 13, 37, 0)) == "Fri, 14 Nov 2008 13:37:00 -0000"
    @test Juango.rfc2822_date(ZonedDateTime(DateTime(2008, 11, 14, 13, 37, 0), Juango.fixed_timezone(60))) == "Fri, 14 Nov 2008 13:37:00 +0100"
    @test Juango.rfc2822_date(Date(2008, 11, 14)) == "Fri, 14 Nov 2008 00:00:00 -0000"
    @test Juango.rfc3339_date(DateTime(2008, 11, 14, 13, 37, 0)) == "2008-11-14T13:37:00Z"
    @test Juango.rfc3339_date(ZonedDateTime(DateTime(2008, 11, 14, 13, 37, 0), Juango.fixed_timezone(120))) == "2008-11-14T13:37:00+02:00"
    @test Juango.rfc3339_date(Date(2008, 11, 14)) == "2008-11-14T00:00:00Z"
end

@testset "django utils_tests test_feedgenerator: the feed generators (#517)" begin
    # test_atom1_mime_type, test_rss_mime_type
    @test Juango.feed_content_type(Atom1Feed("title", "link", "description")) == "application/atom+xml; charset=utf-8"
    @test Juango.feed_content_type(Rss201rev2Feed("title", "link", "description")) == "application/rss+xml; charset=utf-8"
    @test DefaultFeed === Rss201rev2Feed && Rss201rev2Feed("t", "l", "d") isa RssFeed
    # test_feed_without_feed_url_gets_rendered_without_atom_link
    feed = Rss201rev2Feed("title", "/link/", "descr")
    @test feed.feed["feed_url"] === nothing
    x = write_string(feed)
    @test !occursin("<atom:link", x) && !occursin("href=\"/feed/\"", x) && !occursin("rel=\"self\"", x)
    # test_feed_with_feed_url_gets_rendered_with_atom_link
    feed = Rss201rev2Feed("title", "/link/", "descr"; feed_url = "/feed/")
    @test feed.feed["feed_url"] == "/feed/"
    x = write_string(feed)
    @test occursin("<atom:link", x) && occursin("href=\"/feed/\"", x) && occursin("rel=\"self\"", x)
    # test_atom_add_item (no optional arguments)
    feed = Atom1Feed("title", "/link/", "descr")
    Juango.add_item!(feed, "item_title", "item_link", "item_description")
    @test Juango.num_items(feed) == 1
    @test occursin("<entry><title>item_title</title><link href=\"item_link\" rel=\"alternate\"/>", write_string(feed))
    # test_deterministic_attribute_order
    @test occursin("href=\"/link/\" rel=\"alternate\"", write_string(Atom1Feed("title", "/link/", "desc")))
    # test_latest_post_date_returns_utc_time
    for tz in (true, false)
        override_settings(USE_TZ = tz) do
            @test Juango.latest_post_date(Rss201rev2Feed("title", "link", "description")).zone == Juango.UTC_TZ
        end
    end
    # test_stylesheet_keeps_lazy_urls (a function: called when the stylesheet is written)
    calls = Ref(0)
    st = Stylesheet(() -> (calls[] += 1; "test.css"))
    @test calls[] == 0
    @test string(st) == "href=\"test.css\" media=\"screen\" type=\"text/css\""
    @test calls[] == 1
    # test_stylesheet_attribute_escaping
    st = Stylesheet("http://example.com/style.css?foo=\"bar\"&baz=<>"; mimetype = "text/css; charset=\"utf-8\"",
                    media = "screen and (max-width: \"600px\")")
    @test string(st) == "href=\"http://example.com/style.css?foo=%22bar%22&amp;baz=%3C%3E\" " *
                        "media=\"screen and (max-width: &quot;600px&quot;)\" type=\"text/css; charset=&quot;utf-8&quot;\""
    # keyword-built generators and extra keywords, kept in the dictionaries
    feed = Atom1Feed(title = "t", link = "http://example.com/", description = "d", feed_guid = "urn:x", spam = "eggs")
    @test feed.feed["id"] == "urn:x" && feed.feed["spam"] == "eggs"
    Juango.add_item!(feed; title = "i", link = "http://example.com/i/", enclosures = [("http://example.com/a.mp3", 10, "audio/mpeg")], ministry = "silly")
    @test feed.items[1]["ministry"] == "silly" && feed.items[1]["enclosures"][1] == Enclosure("http://example.com/a.mp3", "10", "audio/mpeg")
    @test occursin("<id>urn:x</id>", write_string(feed))
    @test occursin("<id>tag:example.com:/i//</id>", write_string(feed))          # (no guid, no date: a TagURI)
end
