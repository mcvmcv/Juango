# REST framework renderers, parsers, content negotiation and metadata (#543): renderers of one's own, JSON's indent,
# TemplateHTMLRenderer, StaticHTMLRenderer, AdminRenderer, Response, the browsable API's forms, FileUploadParser,
# DEFAULT_CONTENT_NEGOTIATION_CLASS and DEFAULT_METADATA_CLASS. Ported from DRF's tests/test_renderers.py,
# test_htmlrenderer.py, test_parsers.py, test_negotiation.py and test_metadata.py, for what Juango builds.
# julia --project=test lib/JuangoREST/test/drf_renderers.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST

@model struct DrfrChild
    name = CharField(max_length = 100)
    Meta(table = "drfr_child", app_label = "drfr", ordering = ["id"])
end
Base.show(io::IO, c::DrfrChild) = print(io, c.name)
@model struct DrfrParent
    integer_field = IntegerField(validators = [MinValueValidator(1), MaxValueValidator(1000)])
    children = ManyToManyField(DrfrChild, blank = true)
    name = CharField(max_length = 100, blank = true, null = true)
    Meta(table = "drfr_parent", app_label = "drfr", ordering = ["id"])
end
redirect_stdout(devnull) do
    ms = [DrfrChild, DrfrParent, through(DrfrParent, :children)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

drfr_json(r) = Juango.JSON.parse(text(r))
drfr_req(url; headers = Dict{String,String}()) = get(RequestFactory(; headers), url)

# (DRF's RendererA and RendererB, and the negotiation tests' mock renderers)
struct DrfrRendererA <: BaseRenderer
    media_type::String
    format::String
end
DrfrRendererA() = DrfrRendererA("mock/renderera", "formata")
JuangoREST.render(::DrfrRendererA, data, media_type = nothing, ctx = Dict{Symbol,Any}()) = "Renderer A: $(data)"
struct DrfrRendererB <: BaseRenderer
    media_type::String
    format::String
end
DrfrRendererB() = DrfrRendererB("mock/rendererb", "formatb")
JuangoREST.render(::DrfrRendererB, data, media_type = nothing, ctx = Dict{Symbol,Any}()) = "Renderer B: $(data)"
struct DrfrMock <: BaseRenderer
    media_type::String
    format::Union{Nothing,String}
end
"A parser of one's own: plain text."
struct DrfrTextParser <: BaseParser end
JuangoREST.parser_media_type(::DrfrTextParser) = "text/plain"
JuangoREST.parse_request(::DrfrTextParser, req) = Dict("text" => String(copy(req.body)))
"DRF's docs' IgnoreClientContentNegotiation: the first parser and renderer, whatever the request says."
struct DrfrIgnoreClient <: BaseContentNegotiation end
JuangoREST.select_parser(::DrfrIgnoreClient, req, parsers) = first(parsers)
JuangoREST.select_renderer(::DrfrIgnoreClient, req, renderers, format_suffix = nothing) = (first(renderers), renderer_media_type(first(renderers)))
struct DrfrBareNegotiation <: BaseContentNegotiation end
struct DrfrBareMetadata <: BaseMetadata end
"A metadata class of one's own (DRF's docs' MinimalMetadata)."
struct DrfrMinimalMetadata <: BaseMetadata end
JuangoREST.determine_metadata(::DrfrMinimalMetadata, req, view) = Dict("name" => view.name, "description" => view.description)
struct DrfrNoPost <: BasePermission end
JuangoREST.has_permission(::DrfrNoPost, req, view) = req.method != "POST"

@testset "REST content negotiation (DRF's test_negotiation, #543)" begin
    js, html, oapi = DrfrMock("application/json", nothing), DrfrMock("text/html", nothing), DrfrMock("application/openapi+json;version=2.0", "swagger")
    renderers = [js, html, oapi]
    n = DefaultContentNegotiation()
    sel(accept = nothing) = select_renderer(n, drfr_req("/"; headers = accept === nothing ? Dict{String,String}() : Dict("Accept" => accept)), renderers)
    @test sel()[2] == "application/json"                                   # (test_client_without_accept_use_renderer)
    @test sel("*/*")[2] == "application/json"                              # (test_client_underspecifies_accept_use_renderer)
    @test sel("application/json; indent=8")[2] == "application/json; indent=8"     # (test_client_overspecifies_accept_use_client)
    r, mt = sel("application/openapi+json;version=2.0")                    # (test_client_specifies_parameter)
    @test mt == "application/openapi+json;version=2.0" && r.format == "swagger"
    M = JuangoREST.NegotiatedType
    m(s) = M(s).mt
    @test !JuangoREST.mt_match(m("test_1"), m("test_2"))                   # (test_match_is_false_if_main_types_not_match)
    @test !JuangoREST.mt_match(m(";test_param=foo"), m(";test_param=bar")) # (test_mediatype_match_is_false_if_keys_not_match)
    @test JuangoREST.mt_precedence(m("test/*")) == 1                       # (test_mediatype_precedence_with_wildcard_subtype)
    @test_throws NotFound JuangoREST.filter_renderers(n, [DrfrMock("text/xml", "xml")], "json")   # (test_raise_error_if_no_suitable_renderers_found)
    # (test_accept_header_length_limit, test_accept_header_without_separator)
    limit = n.max_accept_header_length
    hdr = "text/plain," * " "^(limit - length("text/plain,") - length("application/json")) * "application/json"
    @test JuangoREST.get_accept_list(n, drfr_req("/"; headers = Dict("Accept" => hdr))) == ["text/plain", "application/json"]
    @test JuangoREST.get_accept_list(n, drfr_req("/"; headers = Dict("Accept" => hdr * "x"))) == ["text/plain"]
    long = "x"^(limit + 1)
    @test JuangoREST.get_accept_list(n, drfr_req("/"; headers = Dict("Accept" => long))) == []
    @test_throws NotAcceptable sel(long)
    # (test_accept_token_length_limit)
    token = "application/json; padding=" * "x"^(n.max_media_type_length - length("application/json; padding="))
    r, mt = sel(token)
    @test r === js && mt == token
    @test JuangoREST.get_accept_list(n, drfr_req("/"; headers = Dict("Accept" => token * "x, text/html"))) == ["text/html"]
    @test sel(token * "x, text/html")[1] === html
    # (test_accept_token_count_limit)
    toks = ["text/x$i" for i in 0:n.max_accept_tokens-2]
    @test sel(join([toks; "application/json"], ", "))[1] === js
    @test_throws NotAcceptable sel(join([toks; "text/plain"; "application/json"], ", "))
    # (test_parsed_media_type_precedence)
    groups = JuangoREST.by_precedence([M("*/*"), M("application/json"), M("application/*"), M("application/json; indent=4"), M("application/json")])
    @test [[t.orig for t in g] for g in groups] == [["application/json; indent=4"], ["application/json"], ["application/*"], ["*/*"]]
    # (BaseContentNegotiationTests)
    @test_throws ArgumentError select_parser(DrfrBareNegotiation(), nothing, nothing)
    @test_throws ArgumentError select_renderer(DrfrBareNegotiation(), nothing, nothing)
end

@testset "REST renderers end to end (DRF's RendererEndToEndTests, #543)" begin
    api = API(title = "Renderers", renderers = [DrfrRendererA(), DrfrRendererB()])
    route!(req -> Response("dummycontent"), api, "GET", "/mock")
    route!(req -> Response(nothing; status = 204), api, "GET", "/empty")
    route!(req -> Response(Dict("a" => 1); headers = Dict("X-Extra" => "yes")), api, "GET", "/headers")
    override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
        c = Client()
        g(u; accept = nothing) = get(c, u; headers = accept === nothing ? Dict{String,String}() : Dict("Accept" => accept))
        r = g("/api/mock")                                                     # (test_default_renderer_serializes_content)
        @test r.status == 200 && text(r) == "Renderer A: dummycontent" && getheader(r, "Content-Type") == "mock/renderera; charset=utf-8"
        @test text(g("/api/mock"; accept = "*/*")) == "Renderer A: dummycontent"  # (_on_accept_any)
        @test text(g("/api/mock"; accept = "mock/renderera")) == "Renderer A: dummycontent"
        r = g("/api/mock"; accept = "mock/rendererb")                          # (test_specified_renderer_serializes_content_non_default_case)
        @test text(r) == "Renderer B: dummycontent" && getheader(r, "Content-Type") == "mock/rendererb; charset=utf-8"
        @test g("/api/mock"; accept = "foo/bar").status == 406                 # (test_unsatisfiable_accept_header_on_request_returns_406_status)
        @test text(g("/api/mock?format=formatb")) == "Renderer B: dummycontent"     # (_on_format_query)
        @test text(g("/api/mock.formatb")) == "Renderer B: dummycontent"            # (_on_format_kwargs)
        @test text(g("/api/mock?format=formatb"; accept = "mock/rendererb")) == "Renderer B: dummycontent"
        r = g("/api/empty")                                                    # (test_204_no_content_responses_have_no_content_type_set)
        @test r.status == 204 && isempty(r.body)
        r = g("/api/headers")                                                  # (test_contains_headers_of_api_response)
        @test getheader(r, "X-Extra") == "yes" && startswith(text(r), "Renderer A: ")
    end
    # (BaseRendererTests: render must be defined)
    @test_throws ArgumentError JuangoREST.render(DrfrMock("x/y", nothing), Dict())
    # (JSONRendererTests, TestJSONIndentationStyles, UnicodeJSONRendererTests, AsciiJSONRendererTests)
    j = JSONRenderer()
    @test JuangoREST.render(j, Dict("a" => [1, 2])) == "{\"a\":[1,2]}"
    @test occursin("\n  ", JuangoREST.render(j, Dict("a" => [1, 2]), "application/json; indent=2"))
    @test JuangoREST.render(j, Dict("a" => "  ")) == "{\"a\":\"\\u2028\\u2029\"}"
    @test JuangoREST.render(j, Dict("countries" => ["United Kingdom", "France", "España"])) == "{\"countries\":[\"United Kingdom\",\"France\",\"España\"]}"
    @test JuangoREST.render(JSONRenderer(ensure_ascii = true), Dict("countries" => ["España"])) == "{\"countries\":[\"Espa\\u00f1a\"]}"
    @test JuangoREST.render(j, nothing) == ""
    api2 = API(title = "JSON")
    route!(req -> Dict("a" => 1), api2, "GET", "/j")
    override_settings(ROOT_URLCONF = [path("api/", api_urls(api2))]) do
        r = get(Client(), "/api/j"; headers = Dict("Accept" => "application/json; indent=4"))
        @test occursin("\n    \"a\": 1", text(r)) && getheader(r, "Content-Type") == "application/json"
        @test text(get(Client(), "/api/j")) == "{\"a\":1}"
    end
end

@testset "REST renderers: TemplateHTMLRenderer, StaticHTMLRenderer, AdminRenderer (DRF's test_htmlrenderer, #543)" begin
    port_block() do
        override_settings(TEMPLATES = Any[Juango.LocMemTemplates(Dict("example.html" => "example: {{ object }}",
                                                                       "403.html" => "403: {{ detail }}", "404.html" => "404: {{ detail }}"))]) do
            api = API(title = "HTML", renderers = [TemplateHTMLRenderer()])
            route!(req -> Response(Dict("object" => "foobar"); template_name = "example.html"), api, "GET", "/")
            route!(req -> throw(NotFound()), api, "GET", "/not_found")
            route!(req -> throw(PermissionDenied()), api, "GET", "/permission_denied")
            route!(req -> Response(Dict("object" => "x")), api, "GET", "/no_template")
            override_settings(ROOT_URLCONF = [path("html/", api_urls(api))]) do
                c = Client()
                r = get(c, "/html/")                                           # (test_simple_html_view)
                @test r.status == 200 && text(r) == "example: foobar" && getheader(r, "Content-Type") == "text/html; charset=utf-8"
                r = get(c, "/html/not_found")                                  # (test_not_found_html_view_with_template)
                @test r.status == 404 && text(r) == "404: Not found."
                r = get(c, "/html/permission_denied")
                @test r.status == 403 && text(r) == "403: You do not have permission to perform this action."
                @test (@test_logs (:error,) match_mode = :any get(c, "/html/no_template")).status == 500   # (ImproperlyConfigured)
            end
            # the renderer's own template_name; exceptions without their templates (TemplateHTMLRendererExceptionTests)
            api2 = API(title = "HTML2", renderers = [TemplateHTMLRenderer(template_name = "example.html", exception_template_names = ["missing.html"])])
            route!(req -> Dict("object" => "own"), api2, "GET", "/")
            route!(req -> throw(NotFound()), api2, "GET", "/nf")
            override_settings(ROOT_URLCONF = [path("h2/", api_urls(api2))]) do
                @test text(get(Client(), "/h2/")) == "example: own"
                r = get(Client(), "/h2/nf")
                @test r.status == 404 && text(r) == "404 Not Found"
            end
        end
        # (StaticHTMLRendererTests)
        s = StaticHTMLRenderer()
        ok = HttpResponse(""; status = 200)
        @test JuangoREST.render(s, "<html><body>text</body></html>", nothing, Dict{Symbol,Any}(:response => ok)) == "<html><body>text</body></html>"
        @test JuangoREST.render(s, nothing, nothing, Dict{Symbol,Any}(:response => HttpResponse(""; status = 500), :request => drfr_req("/"))) ==
              "500 Internal Server Error"
        api3 = API(title = "Static", renderers = [StaticHTMLRenderer()])
        route!(req -> Response("<p>hi</p>"), api3, "GET", "/")
        override_settings(ROOT_URLCONF = [path("s/", api_urls(api3))]) do
            r = get(Client(), "/s/")
            @test text(r) == "<p>hi</p>" && getheader(r, "Content-Type") == "text/html; charset=utf-8"
        end
        # (AdminRendererTests: a list's rows in a table, each linking to its url; an object's fields)
        for n in ("ann", "bob")
            create(DrfrChild; name = n)
        end
        S = HyperlinkedModelSerializer(DrfrChild; fields = [:url, :id, :name])
        api4 = API(title = "Admin", renderers = [JSONRenderer(), AdminRenderer()])
        add_viewset!(api4, "children", ModelViewSet(DrfrChild; serializer = S))
        override_settings(ROOT_URLCONF = [path("adm/", api_urls(api4))]) do
            c = Client()
            h = text(get(c, "/adm/children?format=admin"))
            ann = first(filter(DrfrChild; name = "ann"))
            write("/tmp/claude-1000/s/847956000387/scratchpad/rest-541-543/admin.html", h)
            @test occursin("<table class=\"admin\">", h)
            @test occursin("<td>ann</td>", h)
            @test occursin("href=\"http://testserver/adm/children/$(ann.id)?format=admin\">View</a>", h)   # (links keep the format, as DRF's)
            @test occursin("<label for=\"id_name\">Name</label>", h)
            h = text(get(c, "/adm/children/$(ann.id)?format=admin"))
            @test occursin("<th>Name</th><td>ann</td>", h)
            @test getheader(get(c, "/adm/children/$(ann.id)?format=admin"), "Content-Type") == "text/html; charset=utf-8"
        end
    end
end

@testset "REST parsers (DRF's test_parsers, #543)" begin
    # (TestFormParser)
    req = post(RequestFactory(), "/", Dict("field1" => "abc", "field2" => "defghijk"))
    @test parse_request(FormParser(), req) == Dict("field1" => "abc", "field2" => "defghijk")
    # (TestFileUploadParser)
    up(disposition; kwargs = Dict{Symbol,Any}()) = begin
        r = Juango.make_test_request("POST", "/upload"; body = Vector{UInt8}(codeunits("Test text file")),
                                             content_type = "text/plain", headers = Dict("Content-Disposition" => disposition))
        r.meta[:drf_kwargs] = kwargs
        r
    end
    d = parse_request(FileUploadParser(), up("Content-Disposition: inline; filename=file.txt"))
    @test d["file"].name == "file.txt" && d["file"].filesize == 14 && String(copy(d["file"].bytes)) == "Test text file"
    e = try parse_request(FileUploadParser(), up("")); nothing catch e; e end                # (test_parse_missing_filename)
    @test e isa ParseError && e.detail == "Missing filename. Request should include a Content-Disposition header with a filename parameter."
    @test get_filename(FileUploadParser(), up("inline; filename=file.txt")) == "file.txt"   # (test_get_filename)
    enc = "%C3%80%C4%A5%C6%A6.txt"                                                         # (test_get_encoded_filename)
    @test get_filename(FileUploadParser(), up("inline; filename*=utf-8''$enc")) == "ÀĥƦ.txt"
    @test get_filename(FileUploadParser(), up("inline; filename=fallback.txt; filename*=utf-8''$enc")) == "ÀĥƦ.txt"
    @test get_filename(FileUploadParser(), up("inline; filename=fallback.txt; filename*=utf-8'en-us'$enc")) == "ÀĥƦ.txt"
    @test get_filename(FileUploadParser(), up(""; kwargs = Dict{Symbol,Any}(:filename => "from-url.txt"))) == "from-url.txt"
    # (TestJSONParser.test_float_strictness)
    jreq(s) = Juango.make_test_request("POST", "/"; body = Vector{UInt8}(codeunits(s)), content_type = "application/json")
    for v in ("Infinity", "-Infinity", "NaN")
        @test_throws ParseError parse_request(JSONParser(), jreq(v))
    end
    @test parse_request(JSONParser(strict = false), jreq("Infinity")) == Inf
    @test isnan(parse_request(JSONParser(strict = false), jreq("NaN")))
    # an API with FileUploadParser and a parser of one's own; the negotiation picks them by Content-Type
    port_block() do
        got = Any[]
        api = API(title = "Uploads", parsers = [FileUploadParser()])
        route!((req, filename::String) -> (push!(got, request_data(req)); Dict("ok" => true)), api, "PUT", "/upload/{filename}")
        api2 = API(title = "Text", parsers = [JSONParser(), DrfrTextParser()])
        route!(req -> request_data(req), api2, "POST", "/t")
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("api2/", api_urls(api2))]) do
            c = Client()
            r = put(c, "/api/upload/notes.txt", "some bytes"; content_type = "application/octet-stream")
            @test r.status == 200 && got[end]["file"].name == "notes.txt" && String(copy(got[end]["file"].bytes)) == "some bytes"
            @test drfr_json(post(c, "/api2/t", "plain words"; content_type = "text/plain")) == Dict("text" => "plain words")
            @test drfr_json(post(c, "/api2/t", "{\"a\": 1}"; content_type = "application/json")) == Dict("a" => 1)
            @test post(c, "/api2/t", "<a/>"; content_type = "application/xml").status == 415
            # DEFAULT_CONTENT_NEGOTIATION_CLASS: one of one's own (DRF's docs' IgnoreClientContentNegotiation)
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_CONTENT_NEGOTIATION_CLASS" => DrfrIgnoreClient)) do
                @test drfr_json(post(c, "/api2/t", "{\"a\": 2}"; content_type = "application/xml")) == Dict("a" => 2)
                @test get(c, "/api2/t"; headers = Dict("Accept" => "foo/bar")).status == 405
            end
        end
        # API(...; content_negotiation)
        api3 = API(title = "Neg", renderers = [JSONRenderer(), DrfrRendererA()], content_negotiation = DrfrIgnoreClient())
        route!(req -> "x", api3, "GET", "/")
        override_settings(ROOT_URLCONF = [path("n/", api_urls(api3))]) do
            @test text(get(Client(), "/n/"; headers = Dict("Accept" => "mock/renderera"))) == "\"x\""
        end
    end
end

@testset "REST metadata (DRF's test_metadata, #543)" begin
    port_block() do
        Nested = Serializer(a = serializers.IntegerField(), b = serializers.IntegerField())
        Example = Serializer(choice_field = serializers.ChoiceField(["red", "green", "blue"]),
                             integer_field = serializers.IntegerField(min_value = 1, max_value = 1000),
                             char_field = serializers.CharField(required = false, min_length = 3, max_length = 40),
                             list_field = serializers.ListField(child = serializers.ListField(child = serializers.IntegerField())),
                             nested_field = Nested, uuid_field = serializers.UUIDField(label = "UUID field"),
                             hidden_field = serializers.HiddenField(default = 1))
        view = GenericAPIView(; post = req -> nothing, serializer = Example, renderers = [JSONRenderer(), BrowsableAPIRenderer()])
        both = GenericAPIView(; post = req -> nothing, put = req -> nothing, serializer = Example, permissions = [DrfrNoPost()])
        nometa = GenericAPIView(; post = req -> nothing, serializer = Example, metadata = false)
        minimal = GenericAPIView(; post = req -> nothing, serializer = Example, metadata = DrfrMinimalMetadata())
        PS = ModelSerializer(DrfrParent; fields = :__all__, children = serializers.PrimaryKeyRelatedField(read_only = true, many = true))
        parent = GenericAPIView(DrfrParent; post = req -> nothing, serializer = PS)
        override_settings(ROOT_URLCONF = [path("m/", view), path("both/", both), path("nometa/", nometa), path("minimal/", minimal),
                                          path("parent/", parent)]) do
            c = Client()
            d = drfr_json(Juango.options(c, "/m/"))                # (test_metadata, test_actions)
            @test d["renders"] == ["application/json", "text/html"]
            @test d["parses"] == ["application/json", "application/x-www-form-urlencoded", "multipart/form-data"]
            @test d["actions"] == Dict("POST" => Dict(
                "choice_field" => Dict("type" => "choice", "required" => true, "read_only" => false, "label" => "Choice field",
                                       "choices" => [Dict("display_name" => "red", "value" => "red"), Dict("display_name" => "green", "value" => "green"),
                                                     Dict("display_name" => "blue", "value" => "blue")]),
                "integer_field" => Dict("type" => "integer", "required" => true, "read_only" => false, "label" => "Integer field",
                                        "min_value" => 1, "max_value" => 1000),
                "char_field" => Dict("type" => "string", "required" => false, "read_only" => false, "label" => "Char field",
                                     "min_length" => 3, "max_length" => 40),
                "list_field" => Dict("type" => "list", "required" => true, "read_only" => false, "label" => "List field",
                                     "child" => Dict("type" => "list", "required" => true, "read_only" => false,
                                                     "child" => Dict("type" => "integer", "required" => true, "read_only" => false))),
                "nested_field" => Dict("type" => "nested object", "required" => true, "read_only" => false, "label" => "Nested field",
                                       "children" => Dict("a" => Dict("type" => "integer", "required" => true, "read_only" => false, "label" => "A"),
                                                          "b" => Dict("type" => "integer", "required" => true, "read_only" => false, "label" => "B"))),
                "uuid_field" => Dict("type" => "string", "required" => true, "read_only" => false, "label" => "UUID field")))
            # (test_global_permissions: no POST for a user who may not)
            @test collect(keys(drfr_json(Juango.options(c, "/both/"))["actions"])) == ["PUT"]
            # (test_none_metadata)
            r = Juango.options(c, "/nometa/")
            @test r.status == 405 && drfr_json(r) == Dict("detail" => "Method \"OPTIONS\" not allowed.")
            @test sort(collect(keys(drfr_json(Juango.options(c, "/minimal/"))))) == ["description", "name"]
            # DEFAULT_METADATA_CLASS
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_METADATA_CLASS" => DrfrMinimalMetadata)) do
                @test !haskey(drfr_json(Juango.options(c, "/m/")), "actions")
            end
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_METADATA_CLASS" => nothing)) do
                @test Juango.options(c, "/m/").status == 405
            end
            # (TestModelSerializerMetadata.test_read_only_primary_key_related_field: min/max from the model's validators)
            a = drfr_json(Juango.options(c, "/parent/"))["actions"]["POST"]
            @test a["integer_field"] == Dict("type" => "integer", "required" => true, "read_only" => false, "label" => "Integer field",
                                             "min_value" => 1, "max_value" => 1000)
            @test a["children"] == Dict("type" => "field", "required" => false, "read_only" => true, "label" => "Children")
            @test a["name"] == Dict("type" => "string", "required" => false, "read_only" => false, "label" => "Name", "max_length" => 100)
            @test a["id"] == Dict("type" => "integer", "required" => false, "read_only" => true, "label" => "ID")
        end
        # (TestSimpleMetadataFieldInfo)
        m = SimpleMetadata()
        @test get_field_info(m, serializers.BooleanField(allow_null = true))["type"] == "boolean"
        fi = get_field_info(m, serializers.DecimalField(max_digits = 18, decimal_places = 4))
        @test fi["type"] == "decimal" && fi["max_digits"] == 18 && fi["decimal_places"] == 4
        @test_throws ArgumentError determine_metadata(DrfrBareMetadata(), nothing, nothing)
    end
end

@testset "REST browsable API: forms, breadcrumbs, extra actions, login (DRF's BrowsableAPIRendererTests, #543)" begin
    port_block() do
        kids = [create(DrfrChild; name = n) for n in ("ann", "bob")]
        p = create(DrfrParent; integer_field = 5, name = "p1")
        add!(p.children, kids[1])
        S = ModelSerializer(DrfrParent; fields = [:id, :integer_field, :children, :name])
        api = API(title = "Browse", renderers = [JSONRenderer(), BrowsableAPIRenderer()])
        vs = ModelViewSet(DrfrParent; serializer = S)
        action!(req -> Dict("n" => 1), vs, "summary")
        action!((req, obj) -> Dict("id" => obj.id), vs, "extra"; detail = true)
        add_viewset!(api, "parents", vs)
        add_viewset!(api, "noposts", ModelViewSet(DrfrParent; basename = "noposts", serializer = S, permissions = [DrfrNoPost()]))
        login_view(req) = HttpResponse("login")
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("accounts/login/", login_view; name = "login")]) do
            c = Client()
            html(u) = text(get(c, u; headers = Dict("Accept" => "text/html")))
            h = html("/api/parents")
            # (test_render_form_for_serializer: a field-by-field form for POST, and the raw data form)
            @test occursin("<form class=\"html-form\"", h) && occursin("name=\"integer_field\"", h) && occursin("<select id=\"id_children\" name=\"children\" multiple>", h)
            @test occursin("<option value=\"$(kids[2].id)\">bob</option>", h) && occursin("name=\"_content\"", h)
            @test occursin("<ul class=\"breadcrumb\">", h) && occursin(">Browse</a>", h)
            @test occursin("<div class=\"extra-actions\">", h) && occursin("href=\"/api/parents/summary\"", h)       # (test_extra_actions_dropdown)
            @test occursin("href=\"/accounts/login/?next=/api/parents\">Log in</a>", h)
            # the object's page: PUT's form with its values, the object's extra actions, the list in the breadcrumbs
            h = html("/api/parents/$(p.id)")
            @test occursin("<input type=\"hidden\" name=\"_method\" value=\"PUT\">", h) && occursin("value=\"p1\"", h)
            @test occursin("<option value=\"$(kids[1].id)\" selected>ann</option>", h) && occursin("href=\"/api/parents/$(p.id)/extra\"", h)
            @test occursin("href=\"/api/parents\">Drfr Parent List</a>", h) || occursin("href=\"/api/parents\">", h)
            # (DocumentingRendererTests.test_only_permitted_forms_are_displayed)
            h = html("/api/noposts")
            @test !occursin("<form class=\"html-form\"", h) && !occursin("value=\"POST\"", h)
            # the HTML form's POST, and its PUT through _method (multipart, as a browser sends it)
            r = post(c, "/api/parents", Dict("integer_field" => "7", "name" => "p2", "children" => string(kids[2].id)); headers = Dict("Accept" => "text/html"))
            @test r.status == 201
            p2 = first(filter(DrfrParent; name = "p2"))
            @test p2.integer_field == 7 && [k.name for k in p2.children] == ["bob"]
            r = post(c, "/api/parents/$(p2.id)", Dict("_method" => "PUT", "integer_field" => "8", "name" => "p2b", "children" => string(kids[1].id)))
            @test r.status == 200 && drfr_json(r)["name"] == "p2b"
        end
        # (TestChoiceFieldHTMLFormRenderer, TestMultipleChoiceFieldHTMLFormRenderer: render_form)
        CS = Serializer(test_field = serializers.ChoiceField([(1, "Option1"), (2, "Option2"), (12, "Option12")]))
        h = render_form(CS; data = Dict("test_field" => 12))
        @test occursin("<option value=\"12\" selected>Option12</option>", h) && occursin("<option value=\"1\">Option1</option>", h)
        MS = Serializer(test_field = serializers.MultipleChoiceField([("1", "Option1"), ("2", "Option2"), ("12", "Option12")]))
        h = render_form(MS; data = Dict("test_field" => ["1", "12"]))
        @test occursin("multiple", h) && occursin("<option value=\"12\" selected>", h) && occursin("<option value=\"1\" selected>", h) &&
              occursin("<option value=\"2\">", h)
        # (TestHiddenFieldHTMLFormRenderer: a HiddenField isn't an input)
        @test !occursin("published", render_form(Serializer(published = serializers.HiddenField(default = true))))
    end
end

@testset "REST view decorators on routes, viewsets and actions (DRF's method_decorator(cache_page(...)), #543)" begin
    port_block() do
        create(DrfrChild; name = "kid")
        calls = Ref(0)
        api = API(title = "Decorated")
        route!(req -> (calls[] += 1; Dict("n" => calls[])), api, "GET", "/cached"; decorators = [v -> cache_page(v; timeout = 60)])
        vs = ModelViewSet(DrfrChild; serializer = ModelSerializer(DrfrChild; fields = [:id, :name]), actions = [:list])
        action!(req -> Dict("ok" => 1), vs, "flagged"; decorators = [vary_on_headers("X-Flag")])
        add_viewset!(api, "kids", vs; decorators = [vary_on_headers("X-Kids")])
        override_settings(ROOT_URLCONF = [path("dec/", api_urls(api))]) do
            c = Client()
            @test drfr_json(get(c, "/dec/cached")) == Dict("n" => 1)
            @test drfr_json(get(c, "/dec/cached")) == Dict("n" => 1) && calls[] == 1          # (from the cache)
            @test occursin("X-Kids", something(getheader(get(c, "/dec/kids"), "Vary"), ""))
            v = something(getheader(get(c, "/dec/kids/flagged"), "Vary"), "")
            @test occursin("X-Kids", v) && occursin("X-Flag", v)
        end
    end
end
