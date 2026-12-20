# Embeds (#479): rich text's media embeds shown as Wagtail's with wagtail.embeds installed: the "cmsembeds" app's Embed
# table, get_embed, the oEmbed finder and its providers, `{% embed %}`. Wagtail's tests ported:
# wagtail/embeds/tests/test_embeds.py (TestGetFinders, TestEmbeds, TestEmbedHash, TestOembed, TestEmbedTag) and
# test_rich_text.py (TestFrontendMediaEmbedHandler). Wagtail's mocks are a finder of the tests' own (EmDummyFinder) and
# a stand-in for the oEmbed finder's HTTP client (JuangoCMS.OEMBED_HTTP). Not here (#548): EmbedBlock, the editor's embed
# chooser and its editor HTML, the Embed.ly, Facebook and Instagram finders, purge_embeds. Helpers are named em_.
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
