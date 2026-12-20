# Embeds (#479, #548): rich text's media embeds shown as Wagtail's with wagtail.embeds installed: the "cmsembeds" app's
# Embed table, get_embed, the finders (oEmbed and its providers, Embed.ly, Facebook, Instagram), `{% embed %}`,
# EmbedBlock, the editor's embed chooser and its editor HTML, purge_embeds. Wagtail's tests ported:
# wagtail/embeds/tests/test_embeds.py (all of it) and test_rich_text.py (TestEditorHtmlMediaEmbedHandler,
# TestFrontendMediaEmbedHandler, TestEntityFeatureChooserUrls), and test_management_commands.py's TestPurgeEmbeds.
# Wagtail's mocks are a finder of the tests' own (EmDummyFinder) and a stand-in for the finders' HTTP client
# (JuangoCMS.OEMBED_HTTP: nothing here asks the network). Helpers are named em_.
# julia --project=test lib/JuangoCMS/test/cms_embeds.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

const EM_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmsembeds"])

@testset "cmsembeds migrations" begin
    override_settings(; INSTALLED_APPS = EM_APPS) do
        redirect_stdout(devnull) do
            call_command("migrate", "cmsembeds")
        end
        @test Juango.table_exists(Juango.backend(), "cmsembeds_embed")
        redirect_stdout(devnull) do
            call_command("migrate", "cmsembeds", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cmsembeds_embed")
    end
end
redirect_stdout(devnull) do
    ms = Any[JuangoCMS.Embed]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
override_settings(; INSTALLED_APPS = EM_APPS) do
    redirect_stdout(devnull) do
        call_command("migrate", "cmsembeds", "--fake")
    end
end

"A datetime as the database keeps it: aware with USE_TZ (Wagtail's make_aware), else naive."
em_dt(dt) = Juango.settings.USE_TZ ? Juango.make_aware(dt) : dt

"Wagtail's DummyFinder: takes every URL, and asks `f(url, max_width, max_height)` for the embed."
struct EmDummyFinder <: JuangoCMS.EmbedFinder
    f::Function
end
JuangoCMS.finder_accept(::EmDummyFinder, url) = true
JuangoCMS.find_embed(d::EmDummyFinder, url; max_width = nothing, max_height = nothing) = d.f(url, max_width, max_height)

"A block with the embeds app installed (Wagtail's TestCase with wagtail.embeds), `kw` its settings."
em_block(f; kw...) = cms_block(; fixture = false) do
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmsembeds"]), kw...) do
        f()
    end
end
"Run `f` with the oEmbed finder's HTTP answering `(url, headers) -> (status, body)` with `answer`; the URLs asked are pushed to `asked`."
function em_with_http(f, answer; asked = String[])
    old = JuangoCMS.OEMBED_HTTP[]
    JuangoCMS.OEMBED_HTTP[] = (url, headers) -> (push!(asked, url); answer(url, headers))
    try
        f()
    finally
        JuangoCMS.OEMBED_HTTP[] = old
    end
end
"A URL's query parameters."
em_query(url) = Dict(Juango.urlunquote(first(kv)) => Juango.urlunquote(last(kv)) for kv in split.(split(split(url, '?'; limit = 2)[2], '&'), '='; limit = 2))
"An oEmbed endpoint answering `json` (a Dict) when asked about `url` (by the query's url and format, as Wagtail's matchers), else 404."
em_oembed(endpoint, url, json; status = 200) = (u, _) -> begin
    q = em_query(u)
    startswith(u, endpoint * "?") && q == Dict("url" => url, "format" => "json") ? (status, json isa AbstractString ? json : Juango.JSON.json(json)) :
        (404, "not found")
end

@testset "cms embeds: TestGetFinders" begin
    em_block() do
        # test_defaults_to_oembed
        fs = JuangoCMS.embed_finders()
        @test length(fs) == 1 && fs[1] isa OEmbedFinder
        # test_new_find_oembed
        override_settings(; WAGTAILEMBEDS_FINDERS = [Dict("class" => "wagtail.embeds.finders.oembed")]) do
            fs = JuangoCMS.embed_finders()
            @test length(fs) == 1 && fs[1] isa OEmbedFinder
        end
        # test_new_find_oembed_with_options
        override_settings(; WAGTAILEMBEDS_FINDERS = [Dict("class" => "oembed", "options" => Dict("foo" => "bar"))]) do
            fs = JuangoCMS.embed_finders()
            @test length(fs) == 1 && fs[1] isa OEmbedFinder && fs[1].options == Dict{String,Any}("foo" => "bar")
        end
        # (a finder object as it is)
        d = EmDummyFinder((u, w, h) -> Dict())
        override_settings(; WAGTAILEMBEDS_FINDERS = Any[d]) do
            @test JuangoCMS.embed_finders() == Any[d]
        end
    end
end

@testset "cms embeds: TestEmbeds" begin
    hits = Ref(0)
    dummy(url, max_width, max_height) = (hits[] += 1;
        Dict{String,Any}("title" => "Test: " * url, "type" => "video", "width" => something(max_width, 640), "height" => 480, "html" => "<p>Blah blah blah</p>"))
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder(dummy)]) do
        # test_get_embed_responsive
        override_settings(; WAGTAILEMBEDS_RESPONSIVE_HTML = true) do
            e = get_embed("www.test.com/1234"; max_width = 400)
            @test e.title == "Test: www.test.com/1234" && e.type == "video" && e.width == 400 && e.thumbnail_url == ""
            @test JuangoCMS.embed_ratio(e) == 480 / 400 && JuangoCMS.embed_ratio_css(e) == "120.0%" && JuangoCMS.embed_is_responsive(e)
            @test hits[] == 1
            get_embed("www.test.com/1234"; max_width = 400)
            @test hits[] == 1                 # (kept)
            get_embed("www.test.com/4321"; max_width = 400)
            @test hits[] == 2
            get_embed("www.test.com/4321")
            @test hits[] == 3                 # (another width)
        end
        # test_get_embed_nonresponsive
        e = get_embed("www.test.com/9999"; max_width = 400)
        @test e.title == "Test: www.test.com/9999" && e.width == 400 && !JuangoCMS.embed_is_responsive(e) && e.cache_until === nothing
        # test_no_finders_available
        override_settings(; WAGTAILEMBEDS_FINDERS = Any[]) do
            @test_throws EmbedUnsupportedProviderException get_embed("www.test.com/5678"; max_width = 400)
        end
    end
    # test_get_embed_cache_until
    past = em_dt(DateTime(2001, 2, 3))
    hits[] = 0
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> (hits[] += 1; Dict{String,Any}("title" => "Test: " * u, "type" => "video",
                                                                       "width" => 640, "height" => 480, "html" => "<p>Blah</p>", "cache_until" => past)))]) do
        e = get_embed("www.test.com/1234"; max_width = 400)
        @test e.cache_until == past && hits[] == 1
        e2 = get_embed("www.test.com/1234"; max_width = 400)
        @test hits[] == 2                     # (an expired cache_until is ignored)
        future = em_dt(floor(Dates.now(), Dates.Second) + Dates.Minute(10))
        e.cache_until = future; save!(e)
        e3 = get_embed("www.test.com/1234"; max_width = 400)
        @test hits[] == 2 && e.id == e2.id == e3.id && e3.cache_until == future
    end
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> Dict{String,Any}("title" => "T", "type" => "video", "thumbnail_url" => "",
                                                                                         "width" => "100%", "height" => 480, "html" => nothing))]) do
        # test_invalid_width, test_no_html
        e = get_embed("www.test.com/1234"; max_width = 400)
        @test e.width === nothing && e.height == 480 && e.html == ""
    end
end

@testset "cms embeds: TestEmbedHash" begin
    url = "www.test.com/1234"
    @test JuangoCMS.get_embed_hash(url) == "9a4cfc187266026cd68160b5db572629"
    @test JuangoCMS.get_embed_hash(url, 0) == "946fb9597a6c74ab3cef1699eff7fde7"
    @test JuangoCMS.get_embed_hash(url, 1) == "427830227a86093b50417e11dbd2f28e"
end

@testset "cms embeds: TestOembed" begin
    yt = "https://www.youtube.com/oembed"
    # test_oembed_invalid_provider
    @test_throws EmbedNotFoundException JuangoCMS.find_embed(OEmbedFinder(), "foo")
    # test_oembed_invalid_request (the connection fails)
    em_with_http((u, h) -> error("connection refused")) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/")
    end
    # test_oembed_non_json_response
    em_with_http(em_oembed(yt, "https://www.youtube.com/watch?v=ReblZ7o7lu4", "foo")) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch?v=ReblZ7o7lu4")
    end
    # test_oembed_photo_request
    em_with_http(em_oembed(yt, "https://www.youtube.com/watch/", Dict("type" => "photo", "url" => "http://www.example.com/a.jpg?tag=<img>"))) do
        r = JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/")
        @test r["type"] == "photo" && r["html"] == "<img src=\"http://www.example.com/a.jpg?tag=&lt;img&gt;\" alt=\"\">"
    end
    # test_oembed_return_values
    fields = Dict("type" => "something", "url" => "http://www.example.com", "title" => "test_title", "author_name" => "test_author",
                  "provider_name" => "test_provider_name", "thumbnail_url" => "test_thumbail_url", "width" => "test_width",
                  "height" => "test_height", "html" => "test_html")
    expected = Dict{String,Any}(k => v for (k, v) in fields if k != "url")
    asked = String[]
    em_with_http(em_oembed(yt, "https://www.youtube.com/watch/", fields); asked = asked) do
        @test JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/") == expected
    end
    @test only(asked) == yt * "?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%2F&format=json"
    # (the sizes asked for, and the finder's options)
    empty!(asked)
    em_with_http((u, h) -> (200, Juango.JSON.json(fields)); asked = asked) do
        JuangoCMS.find_embed(OEmbedFinder(; options = Dict("scheme" => "https")), "https://www.youtube.com/watch/"; max_width = 400, max_height = 300)
    end
    @test em_query(only(asked)) == Dict("url" => "https://www.youtube.com/watch/", "format" => "json", "maxwidth" => "400", "maxheight" => "300", "scheme" => "https")
    # test_oembed_cache_until, test_oembed_cache_until_as_string
    for age in (3600, "3600")
        em_with_http(em_oembed(yt, "https://www.youtube.com/watch/", merge(fields, Dict("cache_age" => age)))) do
            t0 = timezone_now()
            r = JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/")
            @test Dict(k => v for (k, v) in r if k != "cache_until") == expected
            @test t0 + Dates.Hour(1) <= r["cache_until"] <= timezone_now() + Dates.Hour(1)
        end
    end
    # test_oembed_accepts_known_provider, test_oembed_doesnt_accept_unknown_provider
    @test JuangoCMS.finder_accept(OEmbedFinder(; providers = [JuangoCMS.OEMBED_YOUTUBE]), "https://www.youtube.com/watch/")
    @test !JuangoCMS.finder_accept(OEmbedFinder(; providers = [JuangoCMS.OEMBED_TWITTER]), "https://www.youtube.com/watch/")
    @test length(JuangoCMS.OEMBED_PROVIDERS) == 80
    # (a provider as a Dict, as Wagtail's)
    @test JuangoCMS.finder_accept(OEmbedFinder(; providers = [Dict("endpoint" => "https://ex.com/oembed.{format}", "urls" => [raw"^https?://ex\.com/v/.+$"])]),
                                  "https://ex.com/v/1")
    # test_endpoint_with_format_param
    em_with_http(em_oembed("https://www.vimeo.com/api/oembed.json", "https://vimeo.com/217403396", Dict("type" => "video", "url" => "http://www.example.com"))) do
        @test JuangoCMS.find_embed(OEmbedFinder(), "https://vimeo.com/217403396")["type"] == "video"
    end
    # test_oembed_non_200_response
    em_with_http(em_oembed(yt, "https://www.youtube.com/watch/", Dict("error" => "not found"); status = 403)) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/")
    end
    # test_oembed_missing_type_field
    em_with_http(em_oembed(yt, "https://www.youtube.com/watch/", Dict("title" => "Video without type", "url" => "http://example.com/video"))) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/")
    end
    # test_oembed_field_value_null
    em_with_http(em_oembed(yt, "https://www.youtube.com/watch/", merge(fields, Dict("title" => nothing, "author_name" => nothing, "provider_name" => nothing)))) do
        @test JuangoCMS.find_embed(OEmbedFinder(), "https://www.youtube.com/watch/") ==
              merge(expected, Dict{String,Any}("title" => "", "author_name" => "", "provider_name" => ""))
    end
end

@testset "cms embeds: TestEmbedTag" begin
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> Dict{String,Any}("type" => "video", "html" => "<img src=\"http://www.example.com\" />"))]) do
        # test_direct_call
        @test string(JuangoCMS.embed_tag("http://www.youtube.com/watch/")) == "<img src=\"http://www.example.com\" />"
        # test_call_from_template
        @test render(Template("{% load wagtailembeds_tags %}{% embed \"http://www.youtube.com/watch/\" %}"), Dict{String,Any}()) ==
              "<img src=\"http://www.example.com\" />"
    end
    # test_catches_embed_not_found
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> throw(EmbedNotFoundException()))]) do
        @test render(Template("{% load wagtailembeds_tags %}{% embed \"http://www.youtube.com/watch/\" %}"), Dict{String,Any}()) == ""
    end
end

@testset "cms embeds: TestFrontendMediaEmbedHandler (#479)" begin
    asked = Any[]
    video = (u, w, h) -> (push!(asked, (u, w, h));
        Dict{String,Any}("type" => "video", "html" => "test html", "title" => "test title", "author_name" => "test author name",
                         "provider_name" => "test provider name", "thumbnail_url" => "http://test/thumbnail.url", "width" => 1000, "height" => 1000))
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder(video)]) do
        # test_expand_db_attributes_for_frontend_responsive
        override_settings(; WAGTAILEMBEDS_RESPONSIVE_HTML = true) do
            r = only(JuangoCMS.media_embed_handler([Dict("url" => "http://www.youtube.com/watch/")]))
            @test occursin("test html", r) && occursin("class=\"responsive-object\"", r) && occursin("padding-bottom: 100.0%;", r)
        end
        # test_expand_db_attributes_for_frontend_nonresponsive
        r = only(JuangoCMS.media_embed_handler([Dict("url" => "http://www.youtube.com/watch/")]))
        @test occursin("test html", r) && !occursin("class=\"responsive-object\"", r)
        # test_expand_html_escaping_end_to_end: the stored embed in rich text shows the embed, of the URL unescaped
        empty!(asked)
        r = JuangoCMS.expand_db_html("<p>1 2 <embed embedtype=\"media\" url=\"https://www.youtube.com/watch?v=O7D-1RG-VRk&amp;t=25\" /> 3 4</p>")
        @test occursin("test html", r) && startswith(r, "<p>1 2 <div>") && occursin(r"</div>\s* 3 4</p>$", r)
        @test asked == Any[("https://www.youtube.com/watch?v=O7D-1RG-VRk&t=25", nothing, nothing)]
        # (and through the |richtext filter on a page)
        @test occursin("test html", render(Template("{% load cms_tags %}{{ body|richtext }}"),
                                           Dict{String,Any}("body" => "<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>")))
    end
    # test_expand_db_attributes_for_frontend_catches_embed_not_found
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> throw(EmbedNotFoundException()))]) do
        @test JuangoCMS.media_embed_handler([Dict("url" => "http://www.youtube.com/watch/")]) == [""]
    end
    # without the embeds app: nothing, as Wagtail's without wagtail.embeds
    cms_block(; fixture = false, WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder(video)]) do
        @test JuangoCMS.expand_db_html("<p><embed embedtype=\"media\" url=\"https://youtu.be/abc\"/></p>") == "<p></p>"
    end
end

@testset "cms embeds: the API's Markdown labels a media embed with its title" begin
    # (Wagtail's MediaEmbedElementHandler: the embed's data, its title the Markdown's label; test_media_embed_reference
    # in cms_api_admin.jl is the one without the embeds app)
    conv(html; resolved = false) = JuangoCMS.markdown_from_database_format(html; resolved = resolved)
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> Dict{String,Any}("type" => "video", "html" => "x", "title" => "A video"))]) do
        @test conv("<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>") == "![A video](wagtail://media?url=https%3A%2F%2Fyoutu.be%2Fabc)\n\n"
        @test conv("<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>"; resolved = true) == "[A video](https://youtu.be/abc)\n\n"
    end
    em_block(; WAGTAILEMBEDS_FINDERS = Any[]) do       # (no finder gets it: the URL)
        @test conv("<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>"; resolved = true) == "[https://youtu.be/abc](https://youtu.be/abc)\n\n"
    end
end

"Run `f` with the finders' HTTP answering `(url, headers, unredirected) -> (status, body)`; each request pushed to `asked`."
function em_with_auth_http(f, answer; asked = Any[])
    old = JuangoCMS.OEMBED_HTTP[]
    JuangoCMS.OEMBED_HTTP[] = (url, headers, unredirected = Pair{String,String}[]) -> (push!(asked, (url, headers, unredirected)); answer(url))
    try
        f()
    finally
        JuangoCMS.OEMBED_HTTP[] = old
    end
end

@testset "cms embeds: TestGetFinders (#548: Embed.ly, Instagram, Facebook)" begin
    em_block() do
        # test_new_find_embedly
        override_settings(; WAGTAILEMBEDS_FINDERS = [Dict("class" => "wagtail.embeds.finders.embedly", "key" => "foo")]) do
            fs = JuangoCMS.embed_finders()
            @test length(fs) == 1 && fs[1] isa EmbedlyFinder && JuangoCMS.embedly_key(fs[1]) == "foo"
        end
        # test_find_instagram_oembed_with_options, test_find_facebook_oembed_with_options
        for (cls, T) in (("wagtail.embeds.finders.instagram", InstagramOEmbedFinder), ("facebook", FacebookOEmbedFinder))
            override_settings(; WAGTAILEMBEDS_FINDERS = [Dict("class" => cls, "app_id" => "1234567890", "app_secret" => "abcdefghijklmnop")]) do
                fs = JuangoCMS.embed_finders()
                @test length(fs) == 1 && fs[1] isa T && fs[1].app_id == "1234567890" && fs[1].app_secret == "abcdefghijklmnop"
                @test fs[1].omitscript === false
            end
        end
        override_settings(; WAGTAILEMBEDS_FINDERS = [Dict("class" => "nosuchfinder")]) do
            @test_throws Juango.ImproperlyConfigured JuangoCMS.embed_finders()
        end
    end
end

@testset "cms embeds: TestEmbedly (#548)" begin
    ep = "https://api.embed.ly/1/oembed"
    answer(json; status = 200) = (u, h) -> (status, Juango.JSON.json(json))
    # test_embedly_oembed_called_with_correct_arguments
    asked = String[]
    em_with_http(answer(Dict("type" => "photo", "url" => "http://www.example.com")); asked = asked) do
        JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com")
        JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com"; max_width = 100)
    end
    @test all(startswith(ep * "?"), asked)
    @test em_query(asked[1]) == Dict("key" => "foo", "url" => "http://www.example.com")
    @test em_query(asked[2]) == Dict("key" => "foo", "url" => "http://www.example.com", "maxwidth" => "100")
    # test_embedly_401, test_embedly_403, test_embedly_404, test_embedly_other_error (the client's error_code: the status)
    for (status, E) in ((401, AccessDeniedEmbedlyException), (403, AccessDeniedEmbedlyException), (404, EmbedNotFoundException), (999, EmbedlyException))
        em_with_http(answer(Dict("type" => "photo", "url" => "http://www.example.com"); status = status)) do
            @test_throws E JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com")
        end
    end
    # (an error in the answer, as the client gives it)
    em_with_http(answer(Dict("type" => "photo", "error" => true, "error_code" => 401))) do
        @test_throws AccessDeniedEmbedlyException JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com")
    end
    # test_embedly_html_conversion
    em_with_http(answer(Dict("type" => "photo", "url" => "http://www.example.com"))) do
        @test JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com")["html"] == "<img src=\"http://www.example.com\" alt=\"\">"
    end
    em_with_http(answer(Dict("type" => "something else", "html" => "<foo>bar</foo>"))) do
        @test JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com")["html"] == "<foo>bar</foo>"
        # test_embedly_return_value
        @test JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com") ==
              Dict{String,Any}("title" => "", "author_name" => "", "provider_name" => "", "type" => "something else",
                               "thumbnail_url" => nothing, "width" => nothing, "height" => nothing, "html" => "<foo>bar</foo>")
    end
    full = Dict("type" => "something else", "author_name" => "Alice", "provider_name" => "Bob", "title" => "foo",
                "thumbnail_url" => "http://www.example.com", "width" => 100, "height" => 100, "html" => "<foo>bar</foo>")
    em_with_http(answer(full)) do
        @test JuangoCMS.find_embed(EmbedlyFinder(; key = "foo"), "http://www.example.com") == Dict{String,Any}(full)
    end
    @test JuangoCMS.finder_accept(EmbedlyFinder(), "anything at all")
end

@testset "cms embeds: TestInstagramOEmbed and TestFacebookOEmbed (#548)" begin
    body(provider, cls) = Juango.JSON.json(merge(Dict("type" => "something", "url" => "http://www.example.com", "title" => "test_title",
                                                      "author_name" => "test_author", "provider_name" => provider, "width" => "test_width",
                                                      "height" => "test_height", "html" => "<blockquote class=\"$cls\">Content</blockquote>"),
                                                 provider == "Instagram" ? Dict("thumbnail_url" => "test_thumbail_url") : Dict()))
    # test_instagram_oembed_only_accepts_new_url_patterns
    f = InstagramOEmbedFinder()
    @test JuangoCMS.finder_accept(f, "https://www.instagram.com/p/CHeRxmnDSYe/?utm_source=ig_embed")
    @test JuangoCMS.finder_accept(f, "https://www.instagram.com/tv/CZMkxGaIXk3/?utm_source=ig_embed")
    @test JuangoCMS.finder_accept(f, "https://www.instagram.com/reel/CZMs3O_I22w/?utm_source=ig_embed")
    @test !JuangoCMS.finder_accept(f, "https://instagr.am/p/CHeRxmnDSYe/?utm_source=ig_embed")
    # test_instagram_oembed_return_values: the token sent to the endpoint only (not where it redirects)
    asked = Any[]
    em_with_auth_http(u -> (200, body("Instagram", "instagram-media")); asked = asked) do
        @test JuangoCMS.find_embed(InstagramOEmbedFinder(; app_id = "123", app_secret = "abc"), "https://instagram.com/p/CHeRxmnDSYe/") ==
              Dict{String,Any}("type" => "something", "title" => "test_title", "author_name" => "test_author", "provider_name" => "Instagram",
                               "thumbnail_url" => "test_thumbail_url", "width" => "test_width", "height" => "test_height",
                               "html" => "<blockquote class=\"instagram-media\">Content</blockquote>")
    end
    url, headers, unredirected = only(asked)
    @test url == "https://graph.facebook.com/v11.0/instagram_oembed?url=https%3A%2F%2Finstagram.com%2Fp%2FCHeRxmnDSYe%2F&format=json"
    @test !any(h -> first(h) == "Authorization", headers) && Dict(unredirected)["Authorization"] == "Bearer 123|abc"
    # test_instagram_oembed_photo_embed
    em_with_auth_http(u -> (200, """{"type":"photo","url":"http://example.com/x.jpg?tag=<img>"}""")) do
        @test JuangoCMS.find_embed(InstagramOEmbedFinder(; app_id = "123", app_secret = "abc"), "https://instagram.com/p/CHeRxmnDSYe/")["html"] ==
              "<img src=\"http://example.com/x.jpg?tag=&lt;img&gt;\" alt=\"\">"
    end
    # test_instagram_request_denied_401, test_instagram_request_not_found, test_instagram_failed_request
    em_with_auth_http(u -> (401, "invalid credentials")) do
        @test_throws AccessDeniedInstagramOEmbedException JuangoCMS.find_embed(InstagramOEmbedFinder(), "https://instagram.com/p/CHeRxmnDSYe/")
    end
    em_with_auth_http(u -> (404, "Not Found")) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(InstagramOEmbedFinder(), "https://instagram.com/p/CHeRxmnDSYe/")
    end
    em_with_auth_http(u -> error("Testing error handling")) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(InstagramOEmbedFinder(), "https://instagram.com/p/CHeRxmnDSYe/")
    end
    # (omitscript and the sizes)
    empty!(asked)
    em_with_auth_http(u -> (200, body("Instagram", "x")); asked = asked) do
        JuangoCMS.find_embed(InstagramOEmbedFinder(; omitscript = true), "https://instagram.com/p/CHeRxmnDSYe/"; max_width = 300, max_height = 200)
    end
    @test em_query(first(only(asked))) == Dict("url" => "https://instagram.com/p/CHeRxmnDSYe/", "format" => "json", "maxwidth" => "300",
                                               "maxheight" => "200", "omitscript" => "true")

    # test_facebook_oembed_accepts_various_url_patterns
    f = FacebookOEmbedFinder()
    @test JuangoCMS.finder_accept(f, "https://www.facebook.com/testuser/posts/10157389310497085")
    @test JuangoCMS.finder_accept(f, "https://fb.watch/ABC123eew/")
    # test_facebook_oembed_return_values
    empty!(asked)
    em_with_auth_http(u -> (200, body("Facebook", "facebook-media")); asked = asked) do
        @test JuangoCMS.find_embed(FacebookOEmbedFinder(; app_id = "123", app_secret = "abc"), "https://fb.watch/ABC123eew/") ==
              Dict{String,Any}("type" => "something", "title" => "test_title", "author_name" => "test_author", "provider_name" => "Facebook",
                               "thumbnail_url" => nothing, "width" => "test_width", "height" => "test_height",
                               "html" => "<blockquote class=\"facebook-media\">Content</blockquote>")
    end
    url, headers, unredirected = only(asked)
    @test url == "https://graph.facebook.com/v11.0/oembed_video?url=https%3A%2F%2Ffb.watch%2FABC123eew%2F&format=json"
    @test !any(h -> first(h) == "Authorization", headers) && Dict(unredirected)["Authorization"] == "Bearer 123|abc"
    # test_facebook_request_denied_401, test_facebook_request_not_found, test_facebook_failed_request
    em_with_auth_http(u -> (401, "invalid credentials")) do
        @test_throws AccessDeniedFacebookOEmbedException JuangoCMS.find_embed(FacebookOEmbedFinder(), "https://fb.watch/ABC123eew/")
    end
    em_with_auth_http(u -> (404, "Not Found")) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(FacebookOEmbedFinder(), "https://fb.watch/ABC123eew/")
    end
    em_with_auth_http(u -> error("Testing error handling")) do
        @test_throws EmbedNotFoundException JuangoCMS.find_embed(FacebookOEmbedFinder(), "https://fb.watch/ABC123eew/")
    end
end

@testset "cms embeds: TestEmbedBlock (#548)" begin
    yt_answer = em_oembed("https://www.youtube.com/oembed", "https://www.youtube.com/watch/",
                          Dict("type" => "something", "url" => "http://www.example.com", "title" => "test_title", "width" => "640",
                               "height" => "480", "html" => "<h1>Hello world!</h1>"))
    # test_deserialize
    block = EmbedBlock(; required = false)
    v = JuangoCMS.to_python(block, "http://www.example.com/foo")
    @test v isa EmbedValue && v.url == "http://www.example.com/foo"
    @test JuangoCMS.to_python(block, "") === nothing
    # test_serialize
    @test JuangoCMS.get_prep_value(block, EmbedValue("http://www.example.com/foo")) == "http://www.example.com/foo"
    @test JuangoCMS.get_prep_value(block, nothing) == ""
    em_block() do
        em_with_http(yt_answer) do
            # test_render
            v = JuangoCMS.to_python(EmbedBlock(), "https://www.youtube.com/watch/")
            @test occursin("<h1>Hello world!</h1>", render(Template("embed: {{ embed }}"), Dict{String,Any}("embed" => v)))
            # test_render_within_structblock
            sb = StructBlock([:title => CharBlock(), :embed => EmbedBlock()])
            sv = JuangoCMS.to_python(sb, Dict("title" => "A test", "embed" => "https://www.youtube.com/watch/"))
            @test occursin("<h1>Hello world!</h1>", render(Template("embed: {{ self.embed }}"), Dict{String,Any}("self" => sv)))
            # (the block's own rendering, in a stream)
            @test occursin("<h1>Hello world!</h1>", string(Juango.render(EmbedBlock(), v)))
            # test_clean_required
            b = EmbedBlock()
            c = Juango.clean(b, JuangoCMS.normalize(b, EmbedValue("https://www.youtube.com/watch/")))
            @test c isa EmbedValue && c.url == "https://www.youtube.com/watch/"
            @test_throws ValidationError Juango.clean(b, JuangoCMS.normalize(b, nothing))
            # test_clean_non_required
            c = Juango.clean(block, JuangoCMS.normalize(block, EmbedValue("https://www.youtube.com/watch/")))
            @test c isa EmbedValue && c.url == "https://www.youtube.com/watch/"
            @test Juango.clean(block, JuangoCMS.normalize(block, nothing)) === nothing
            # test_clean_invalid_url (no provider answers it)
            @test_throws ValidationError Juango.clean(block, JuangoCMS.normalize(block, EmbedValue("http://no-oembed-here.com/something")))
            err = try Juango.clean(b, JuangoCMS.normalize(block, EmbedValue("http://no-oembed-here.com/something"))) catch e e end
            @test err isa ValidationError && JuangoCMS.error_messages(err) == ["Cannot find an embed for this URL."]
            # (max_width and max_height: the sizes asked for)
            asked = String[]
            em_with_http(yt_answer; asked = asked) do
                string(JuangoCMS.to_python(EmbedBlock(; max_width = 300, max_height = 200), "https://www.youtube.com/watch/?x"))
            end
            @test em_query(only(asked))["maxwidth"] == "300" && em_query(only(asked))["maxheight"] == "200"
        end
    end
    # test_value_from_form
    v = JuangoCMS.value_from_datadict(block, Dict("myembed" => "http://www.example.com/foo"), Dict(), "myembed")
    @test v isa EmbedValue && v.url == "http://www.example.com/foo"
    @test JuangoCMS.value_from_datadict(block, Dict("myembed" => ""), Dict(), "myembed") === nothing
    # (its form: a URL input showing the URL)
    html = Juango.render_form(block, EmbedValue("http://www.example.com/foo"), "body-0-value")
    @test occursin("block-embed", html) && occursin("value=\"http://www.example.com/foo\"", html) && occursin("name=\"body-0-value\"", html)
    # test_default
    @test JuangoCMS.get_default(EmbedBlock()) === nothing
    @test JuangoCMS.get_default(EmbedBlock(; default = "")) === nothing
    @test JuangoCMS.get_default(EmbedBlock(; default = nothing)) === nothing
    d = JuangoCMS.get_default(EmbedBlock(; default = "http://www.example.com/foo"))
    @test d isa EmbedValue && d.url == "http://www.example.com/foo"
    d = JuangoCMS.get_default(EmbedBlock(; default = EmbedValue("http://www.example.com/foo")))
    @test d isa EmbedValue && d.url == "http://www.example.com/foo"
    d = JuangoCMS.get_default(EmbedBlock(; default = () -> EmbedValue("http://www.example.com/foo")))
    @test d isa EmbedValue && d.url == "http://www.example.com/foo"
    # (in a StreamField's JSON: the URL)
    sb = StreamBlock([:video => EmbedBlock()])
    sv = JuangoCMS.to_python(sb, Any[Dict("type" => "video", "value" => "https://youtu.be/abc", "id" => "1")])
    @test sv[1].value isa EmbedValue && JuangoCMS.get_prep_value(sb, sv)[1]["value"] == "https://youtu.be/abc"
end

@testset "cms embeds: TestChooser (#548)" begin
    found = Dict{String,Any}("type" => "video", "html" => "<img src=\"http://www.example.com\" />", "title" => "An example embed")
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> u == "http://www.example.com/" ? found : throw(EmbedNotFoundException()))]) do
        c = Client()
        cms_login(c)
        # test_chooser
        r = get(c, reverse_url("cmsadmin:embeds_chooser"))
        @test r.status == 200 && Juango.JSON.parse(text(r))["step"] == "chooser"
        # test_chooser_with_edit_params
        r = get(c, reverse_url("cmsadmin:embeds_chooser") * "?url=http://example2.com")
        j = Juango.JSON.parse(text(r))
        @test r.status == 200 && j["step"] == "chooser" && occursin("value=\"http://example2.com\"", j["html"])
        @test occursin("name=\"embed-chooser-url\"", j["html"])
        # test_submit_valid_embed
        r = post(c, reverse_url("cmsadmin:embeds_chooser_upload"), Dict("embed-chooser-url" => "http://www.example.com/"))
        j = Juango.JSON.parse(text(r))
        @test r.status == 200 && j["step"] == "embed_chosen" && j["embed_data"]["title"] == "An example embed"
        @test j["embed_data"]["url"] == "http://www.example.com/" && j["embed_data"]["embedType"] == "video"
        @test occursin("<div class=\"embed-placeholder\" contenteditable=\"false\" data-embedtype=\"media\" data-url=\"http://www.example.com/\">", j["embed_html"])
        # test_submit_unrecognised_embed
        r = post(c, reverse_url("cmsadmin:embeds_chooser_upload"), Dict("embed-chooser-url" => "http://www.example.org/"))
        j = Juango.JSON.parse(text(r))
        @test r.status == 200 && j["step"] == "chooser" && occursin("Cannot find an embed for this URL.", j["html"])
        # (not a URL)
        r = post(c, reverse_url("cmsadmin:embeds_chooser_upload"), Dict("embed-chooser-url" => "not a url"))
        j = Juango.JSON.parse(text(r))
        @test j["step"] == "chooser" && occursin("Please enter a valid URL", j["html"])
        # Embed.ly's errors
        override_settings(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> throw(AccessDeniedEmbedlyException()))]) do
            r = post(c, reverse_url("cmsadmin:embeds_chooser_upload"), Dict("embed-chooser-url" => "http://www.example.net/"))
            @test occursin("There seems to be a problem with your embedly API key. Please check your settings.", Juango.JSON.parse(text(r))["html"])
        end
    end
    # without the embeds app: no chooser
    cms_block(; fixture = false) do
        c = Client()
        cms_login(c)
        @test get(c, reverse_url("cmsadmin:embeds_chooser")).status == 404
    end
end

@testset "cms embeds: TestEditorHtmlMediaEmbedHandler and TestEntityFeatureChooserUrls (#548)" begin
    video = Dict{String,Any}("type" => "video", "html" => "test html", "title" => "test title", "author_name" => "test author name",
                             "provider_name" => "test provider name", "thumbnail_url" => "http://test/thumbnail.url", "width" => 1000, "height" => 1000)
    # test_get_db_attributes
    conv = JuangoCMS.EditorHTMLConverter(["embed"])
    @test JuangoCMS.to_database_format(conv, "<div data-embedtype=\"media\" data-url=\"test-url\">foo</div>") ==
          "<embed embedtype=\"media\" url=\"test-url\"/>"
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> video)]) do
        # test_expand_db_attributes_for_editor
        r = JuangoCMS.media_embed_editor_html(Dict("url" => "http://www.youtube.com/watch/"))
        @test occursin("<div class=\"embed-placeholder\" contenteditable=\"false\" data-embedtype=\"media\" data-url=\"http://www.youtube.com/watch/\">", r)
        @test occursin("<h3>test title</h3>", r) && occursin("<p>URL: http://www.youtube.com/watch/</p>", r)
        @test occursin("<p>Provider: test provider name</p>", r) && occursin("<p>Author: test author name</p>", r)
        @test occursin("<img src=\"http://test/thumbnail.url\" alt=\"test title\">", r)
        # (stored rich text in the editor, and back)
        ed = JuangoCMS.from_database_format(conv, "<p>a</p><embed embedtype=\"media\" url=\"http://www.youtube.com/watch/\"/>")
        @test occursin("<h3>test title</h3>", ed)
        @test strip(JuangoCMS.to_database_format(conv, ed)) == "<p>a</p><embed embedtype=\"media\" url=\"http://www.youtube.com/watch/\"/>"
        # test_chooser_urls_exist: the editor's embed button opens the chooser
        @test occursin("data-command=\"embed\"", JuangoCMS.richtext_editor_html("body", "", ["embed"]))
        @test reverse_url("cmsadmin:embeds_chooser") == "/admin/embeds/chooser/"
    end
    # test_expand_db_attributes_for_editor_catches_embed_not_found
    em_block(; WAGTAILEMBEDS_FINDERS = Any[EmDummyFinder((u, w, h) -> throw(EmbedNotFoundException()))]) do
        @test JuangoCMS.media_embed_editor_html(Dict("url" => "http://www.youtube.com/watch/")) == ""
    end
    # without the embeds app: no embed button
    cms_block(; fixture = false) do
        @test !occursin("data-command=\"embed\"", JuangoCMS.richtext_editor_html("body", "", ["embed"]))
    end
end

@testset "cms embeds: TestPurgeEmbeds (#548)" begin
    em_block() do
        for i in 0:4
            create(Embed; hash = string(i), url = "https://www.youtube.com/watch?v=Js8dIRxwSRY", max_width = nothing, type = "video",
                   html = "test html", title = "test title", author_name = "test author name", provider_name = "test provider name",
                   thumbnail_url = "http://test/thumbnail.url", width = 1000, height = 1000)
        end
        @test Juango.count(objects(Embed)) == 5
        out = IOBuffer()
        call_command("purge_embeds"; stdout = out)
        @test Juango.count(objects(Embed)) == 0
        @test occursin("Successfully deleted 5 embeds", String(take!(out)))
    end
end
