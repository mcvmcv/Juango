# REST framework settings and serializer gaps (#579): COMPACT_JSON, UNICODE_JSON and STRICT_JSON,
# LIST_SERIALIZER_ERRORS_AS_DICT, HTML_SELECT_CUTOFF(_TEXT), extra_kwargs' validators (replacing the model field's) and
# source, and a plain Serializer as a typed route's body. Ported from DRF's tests/test_renderers.py
# (TestJSONIndentationStyles), test_serializer_lists.py (TestListSerializerErrorBehavior), test_relations.py
# (TestRelatedFieldHTMLCutoff) and test_utils.py (NonStrictJsonFloatTests), for what Juango builds.
# julia --project=test lib/JuangoREST/test/drf_settings.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST
using JuangoREST: ErrorDetail

@model struct DrfsetBook
    title = CharField(max_length = 20, validators = [Juango.MinLengthValidator(3)])
    genre = CharField(max_length = 10, choices = ["sf" => "Science fiction", "crime" => "Crime"], default = "sf")
    isbn = CharField(max_length = 13, unique = true)
    Meta(table = "drfset_book", app_label = "drfset", ordering = ["id"])
end
@model struct DrfsetNote
    title = CharField(max_length = 25)
    text = CharField(max_length = 100)
    Meta(table = "drfset_note", app_label = "drfset", ordering = ["id"])
end
@model struct DrfsetLoan
    book = ForeignKey(DrfsetBook, on_delete = :CASCADE, related_name = :loans)
    backup = ForeignKey(DrfsetBook, on_delete = :SET_NULL, null = true, blank = true, related_name = :backup_loans)
    extras = ManyToManyField(DrfsetBook, blank = true, related_name = :extra_loans)
    Meta(table = "drfset_loan", app_label = "drfset", ordering = ["id"])
end
redirect_stdout(devnull) do
    ms = [DrfsetBook, DrfsetNote, DrfsetLoan, through(DrfsetLoan, :extras)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
drfset_json(r) = Juango.JSON.parse(text(r))
struct DrfsetTitleOnly <: BaseFilterBackend end
JuangoREST.filter_queryset(::DrfsetTitleOnly, req, qs, view) = filter(qs; title = get(req.GET, "t", "z"))
struct DrfsetNoFilter <: BaseFilterBackend end

@testset "REST settings: COMPACT_JSON, UNICODE_JSON, STRICT_JSON (#579)" begin
    render = JuangoREST.render
    data = Dict("a" => [1, 2])
    # (TestJSONIndentationStyles: compact by default, the long form with compact = false, indented by the context)
    @test render(JSONRenderer(), data) == "{\"a\":[1,2]}"
    @test render(JSONRenderer(compact = false), data) == "{\"a\": [1, 2]}"
    @test render(JSONRenderer(), Dict("a" => 1), nothing, Dict{Symbol,Any}(:indent => 4)) == "{\n    \"a\": 1\n}"
    override_settings(REST_FRAMEWORK = Dict("COMPACT_JSON" => false)) do
        @test render(JSONRenderer(), Dict("a" => Dict("b" => "c, d: e"))) == "{\"a\": {\"b\": \"c, d: e\"}}"
        @test render(JSONRenderer(compact = true), data) == "{\"a\":[1,2]}"
    end
    # UNICODE_JSON = false escapes non-ASCII (DRF's ensure_ascii = not UNICODE_JSON)
    @test render(JSONRenderer(), Dict("a" => "é")) == "{\"a\":\"é\"}"
    override_settings(REST_FRAMEWORK = Dict("UNICODE_JSON" => false)) do
        @test render(JSONRenderer(), Dict("a" => "é")) == "{\"a\":\"\\u00e9\"}"
        @test render(JSONRenderer(ensure_ascii = false), Dict("a" => "é")) == "{\"a\":\"é\"}"
    end
    # STRICT_JSON: strict JSON has no NaN or infinities (Juango writes them as null); STRICT_JSON = false writes them, as
    # Python's json does, and the JSON parser takes them
    @test render(JSONRenderer(), Dict("a" => NaN)) == "{\"a\":null}"
    body = "{\"a\": NaN, \"b\": Infinity}"
    req = post(RequestFactory(), "/x", body; content_type = "application/json")
    @test_throws ParseError parse_request(JSONParser(), req)
    override_settings(REST_FRAMEWORK = Dict("STRICT_JSON" => false)) do
        @test render(JSONRenderer(), Dict("a" => NaN)) == "{\"a\":NaN}"
        @test render(JSONRenderer(), Dict("a" => -Inf)) == "{\"a\":-Infinity}"
        d = parse_request(JSONParser(), post(RequestFactory(), "/x", body; content_type = "application/json"))
        @test isnan(d["a"]) && d["b"] == Inf
        @test_throws ParseError parse_request(JSONParser(strict = true), post(RequestFactory(), "/x", body; content_type = "application/json"))
        @test render(JSONRenderer(strict = true), Dict("a" => NaN)) == "{\"a\":null}"
    end
end

@testset "REST settings: LIST_SERIALIZER_ERRORS_AS_DICT (DRF's TestListSerializerErrorBehavior, #579)" begin
    Sample = Serializer(num = serializers.BooleanField())
    # (test_listserializer_dict_error_format_by_default)
    ser = Sample(data = [Dict("num" => "1"), Dict("num" => "x"), Dict("num" => "0"), Dict("num" => "hello")]; many = true)
    @test !is_valid(ser)
    e = ser.errors
    @test e isa AbstractDict && Set(keys(e)) == Set([1, 3])
    @test e[1] == Dict("num" => [ErrorDetail("Must be a valid boolean.", "invalid")]) && e[3]["num"][1].code == "invalid"
    # (test_listserializer_explicit_legacy_error_format)
    override_settings(REST_FRAMEWORK = Dict("LIST_SERIALIZER_ERRORS_AS_DICT" => false)) do
        ser = Sample(data = [Dict("num" => "1"), Dict("num" => "wrong"), Dict("num" => "0")]; many = true)
        @test !is_valid(ser)
        @test ser.errors == [Dict(), Dict("num" => [ErrorDetail("Must be a valid boolean.", "invalid")]), Dict()]
    end
    # (test_listserializer_and_listfield_consistency)
    Wrapper = Serializer(list_serializer = Serializer(num = serializers.BooleanField())(many = true),
                         list_field = serializers.ListField(child = serializers.DictField(allow_empty = false)))
    ser = Wrapper(data = Dict("list_serializer" => [Dict("num" => "1"), Dict("num" => "wrong"), Dict("num" => "0"), Dict("num" => "")],
                              "list_field" => [Dict("ok" => "x"), Dict(), Dict("valid" => "y"), Dict()]))
    @test !is_valid(ser)
    e = ser.errors
    @test e["list_serializer"] isa AbstractDict && e["list_field"] isa AbstractDict
    @test Set(keys(e["list_serializer"])) == Set([1, 3]) && Set(keys(e["list_field"])) == Set([1, 3])
    @test e["list_serializer"][1] == Dict("num" => [ErrorDetail("Must be a valid boolean.", "invalid")])
    @test e["list_field"][1] == [ErrorDetail("This dictionary may not be empty.", "empty")]
    # answered as JSON, the indexes are the keys
    @test_throws APIException is_valid(Sample(data = [Dict("num" => "x")]; many = true); raise_exception = true)
end

@testset "REST settings: HTML_SELECT_CUTOFF (DRF's TestRelatedFieldHTMLCutoff, #579)" begin
    for i in 1:12
        create(DrfsetBook; title = "Book $i", isbn = "isbn$i")
    end
    # the browsable API's select for a relation: at most HTML_SELECT_CUTOFF options, then the cutoff text
    f = serializers.PrimaryKeyRelatedField(queryset = objects(DrfsetBook))
    @test length(JuangoREST.select_options(f)) == 12
    override_settings(REST_FRAMEWORK = Dict("HTML_SELECT_CUTOFF" => 2, "HTML_SELECT_CUTOFF_TEXT" => "Cut Off")) do
        for many in (false, true)
            o = JuangoREST.select_options(serializers.PrimaryKeyRelatedField(queryset = objects(DrfsetBook), many = many))
            @test length(o) == 3 && o[end] == ("n/a" => "Cut Off")
            # (test_settings_kwargs_cutoff: the field's own html_cutoff wins)
            o = JuangoREST.select_options(serializers.PrimaryKeyRelatedField(queryset = objects(DrfsetBook), many = many, html_cutoff = 5))
            @test length(o) == 6 && o[end] == ("n/a" => "Cut Off")
        end
    end
    override_settings(REST_FRAMEWORK = Dict("HTML_SELECT_CUTOFF" => nothing)) do
        @test length(JuangoREST.select_options(serializers.PrimaryKeyRelatedField(queryset = objects(DrfsetBook)))) == 12
    end
    # a choice field's own html_cutoff (DRF's ChoiceField: no setting), with its text
    c = serializers.ChoiceField([string(i) for i in 1:10]; html_cutoff = 3)
    o = JuangoREST.select_options(c)
    @test length(o) == 4 && o[end] == ("n/a" => "More than 3 items...")
    # and the form shows them
    Owner = Serializer(book = serializers.PrimaryKeyRelatedField(queryset = objects(DrfsetBook)))
    override_settings(REST_FRAMEWORK = Dict("HTML_SELECT_CUTOFF" => 2)) do
        h = render_form(Owner)
        @test occursin("<option value=\"n/a\" disabled>More than 2 items...</option>", h) && count("<option", h) == 3
    end
end

@testset "REST serializers: extra_kwargs validators replace the model field's; extra_kwargs source (#579)" begin
    # the model's MinLengthValidator(3) is replaced: "ab" passes, the serializer's own validator decides
    nox(v) = occursin('x', v) ? "No x." : nothing
    S = ModelSerializer(DrfsetBook; fields = [:title, :isbn], extra_kwargs = (; title = (; validators = [nox])))
    @test is_valid(S(data = Dict("title" => "ab", "isbn" => "n1")))
    b = S(data = Dict("title" => "axe", "isbn" => "n2"))
    @test !is_valid(b) && b.errors == Dict("title" => ["No x."])
    # (the model's own checks stay: its max_length)
    b = S(data = Dict("title" => "a"^21, "isbn" => "n3"))
    @test !is_valid(b) && haskey(b.errors, "title")
    # without them, the model's validators run
    b = ModelSerializer(DrfsetBook; fields = [:title, :isbn])(data = Dict("title" => "ab", "isbn" => "n4"))
    @test !is_valid(b) && haskey(b.errors, "title")
    # validators = [] drops the unique check too, as DRF's (its UniqueValidator is one of them)
    create(DrfsetBook; title = "Taken", isbn = "dup")
    @test !is_valid(ModelSerializer(DrfsetBook; fields = [:title, :isbn])(data = Dict("title" => "Other", "isbn" => "dup")))
    @test is_valid(ModelSerializer(DrfsetBook; fields = [:title, :isbn], extra_kwargs = (; isbn = (; validators = [])))(data = Dict("title" => "Other", "isbn" => "dup")))
    # choices are still checked
    b = ModelSerializer(DrfsetBook; fields = [:title, :genre, :isbn], extra_kwargs = (; genre = (; validators = [])))(
        data = Dict("title" => "Abc", "genre" => "poetry", "isbn" => "n5"))
    @test !is_valid(b) && haskey(b.errors, "genre")
    # source: a field of the serializer named apart from the model field it reads and writes
    R = ModelSerializer(DrfsetBook; fields = [:id, :name, :isbn], extra_kwargs = (; name = (; source = "title")))
    bk = create(DrfsetBook; title = "Dune", isbn = "src1")
    @test R(bk).data == Dict("id" => bk.id, "name" => "Dune", "isbn" => "src1")
    ser = R(data = Dict("name" => "Emma", "isbn" => "src2"))
    @test is_valid(ser) && save!(ser).title == "Emma"
    ser = R(data = Dict("name" => "ab", "isbn" => "src3"))                  # (the model's validation, under the serializer's name)
    @test !is_valid(ser) && haskey(ser.errors, "name") && !haskey(ser.errors, "title")
    ser = R(data = Dict("isbn" => "src4"))
    @test !is_valid(ser) && ser.errors["name"] == ["This field is required."]
    @test_throws ArgumentError ModelSerializer(DrfsetBook; fields = [:name], extra_kwargs = (; name = (; source = "nope")))
    # a relation as the source (DRF's build_field for a relation): a PrimaryKeyRelatedField by the related model's objects
    L = ModelSerializer(DrfsetLoan; fields = [:id, :item, :spare, :more],
                        extra_kwargs = (; item = (; source = "book"), spare = (; source = "backup"), more = (; source = "extras")))
    f = L.declared
    @test f[:item].kind === :pk_related && f[:item].source == "book" && f[:item].required && !f[:item].allow_null
    @test !f[:spare].required && f[:spare].allow_null && f[:more].opts[:many] && !f[:more].required
    b2 = create(DrfsetBook; title = "Kim", isbn = "src5")
    ser = L(data = Dict("item" => bk.id, "spare" => nothing, "more" => [b2.id]))
    @test is_valid(ser)
    loan = save!(ser)
    @test loan.book_id == bk.id && loan.backup_id === nothing && [x.id for x in loan.extras] == [b2.id]
    @test L(loan).data == Dict("id" => loan.id, "item" => bk.id, "spare" => nothing, "more" => [b2.id])
    ser = L(data = Dict("item" => 999999))
    @test !is_valid(ser) && ser.errors["item"] == ["Invalid pk \"999999\" - object does not exist."]
    @test ModelSerializer(DrfsetLoan; fields = [:id, :item], extra_kwargs = (; item = (; source = "book", read_only = true))).declared[:item].read_only
end

@testset "REST typed routes: a plain Serializer as the body (#579)" begin
    Comment = Serializer(email = serializers.EmailField(), content = serializers.CharField(max_length = 20), component_name = "Comment")
    api = API(title = "Comments")
    post(api, "/comments"; body = Comment, status = 201, response = Comment) do req, ser
        Dict("email" => ser.validated_data[:email], "content" => uppercase(ser.validated_data[:content]))
    end
    route!(api, "PUT", "/comments/{id}"; body = Comment) do req, ser, id::Int
        Dict("id" => id, "content" => ser.validated_data[:content])
    end
    override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
        c = Client()
        r = post(c, "/api/comments", Juango.JSON.json(Dict("email" => "a@b.co", "content" => "hi")); content_type = "application/json")
        @test r.status == 201 && drfset_json(r) == Dict("email" => "a@b.co", "content" => "HI")
        r = post(c, "/api/comments", Juango.JSON.json(Dict("email" => "nope", "content" => "x"^30)); content_type = "application/json")
        @test r.status == 400 && drfset_json(r) == Dict("email" => ["Enter a valid email address."],
                                                        "content" => ["Ensure this field has no more than 20 characters."])
        r = post(c, "/api/comments", Dict("email" => "f@b.co", "content" => "form"))        # (a form, through the parsers)
        @test r.status == 201 && drfset_json(r)["content"] == "FORM"
        r = request(c, "PUT", "/api/comments/7"; data = Juango.JSON.json(Dict("email" => "a@b.co", "content" => "x")), content_type = "application/json")
        @test r.status == 200 && drfset_json(r) == Dict("id" => 7, "content" => "x")
    end
    doc = openapi_schema(api)
    @test doc["paths"]["/comments"]["post"]["requestBody"]["content"]["application/json"]["schema"] == Dict("\$ref" => "#/components/schemas/Comment")
    @test doc["components"]["schemas"]["Comment"]["required"] == ["email", "content"]
    @test doc["paths"]["/comments/{id}"]["put"]["parameters"][1]["name"] == "id"
    @test_throws ArgumentError post(api, "/bad"; body = Comment) do req
        nothing
    end
end

@testset "REST settings: filter backends as DRF's classes, on and off (DRF's test_filters, #579)" begin
    port_block() do
        # (SearchFilterTests' rows: z abc, zz bcd, zzz cde, ...)
        for i in 0:9
            create(DrfsetNote; title = "z"^(i + 1), text = String([Char('a' + i), Char('b' + i), Char('c' + i)]))
        end
        ids = [o.id for o in objects(DrfsetNote)]
        NoteS = ModelSerializer(DrfsetNote; fields = :__all__)
        row(i) = Dict("id" => ids[i], "title" => "z"^i, "text" => String([Char('a' + i - 1), Char('b' + i - 1), Char('c' + i - 1)]))
        listed(r) = (@assert r.status == 200 text(r); drfset_json(r))
        view(; kw...) = ListAPIView(DrfsetNote; serializer = NoteS, kw...)
        views = [
            "search" => view(filter_backends = [filters.SearchFilter], search_fields = ["title", "text"]),
            "nofields" => view(filter_backends = [SearchFilter]),
            "exact" => view(filter_backends = [filters.SearchFilter], search_fields = ["=title", "text"]),
            "starts" => view(filter_backends = [filters.SearchFilter()], search_fields = ["title", "^text"]),
            "param" => view(filter_backends = [SearchFilter(search_param = "q")], search_fields = ["title", "text"]),
            # (no backend named: the built-ins run, as Juango's viewsets always have)
            "implicit" => view(search_fields = ["title", "text"], ordering_fields = [:text], ordering = ["-title"]),
            # a viewset naming only the ordering backend doesn't search (DRF's: search_fields need SearchFilter)
            "orderonly" => view(filter_backends = [filters.OrderingFilter], search_fields = ["title", "text"], ordering_fields = [:text], ordering = ["-title"]),
            "searchonly" => view(filter_backends = [filters.SearchFilter], search_fields = ["title", "text"], ordering_fields = [:text]),
            "oparam" => view(filter_backends = [filters.OrderingFilter(ordering_param = "o")], ordering_fields = [:text], ordering = ["title"]),
            "nofilterset" => view(filter_backends = [SearchFilter], filterset_fields = [:title]),
            "filterset" => view(filter_backends = [DjangoFilterBackend], filterset_fields = [:title]),
            "settings" => view(search_fields = ["title", "text"], filterset_fields = [:title]),
        ]
        override_settings(ROOT_URLCONF = [path(k * "/", v) for (k, v) in views]) do
            c = Client()
            # (test_search, test_search_returns_same_queryset_if_no_search_fields_or_terms_provided, test_exact_search,
            # test_startswith_search)
            @test listed(get(c, "/search/?search=b")) == [row(1), row(2)]
            @test length(listed(get(c, "/nofields/?search=b"))) == 10
            @test listed(get(c, "/exact/?search=zzz")) == [row(3)]
            @test listed(get(c, "/starts/?search=b")) == [row(2)]
            # (test_search_with_nonstandard_search_param: the setting, and the backend's own search_param)
            override_settings(REST_FRAMEWORK = Dict("SEARCH_PARAM" => "query")) do
                @test listed(get(c, "/search/?query=b")) == [row(1), row(2)]
                @test length(listed(get(c, "/search/?search=b"))) == 10
            end
            @test listed(get(c, "/param/?q=b")) == [row(1), row(2)]
            # (OrderingFilterTests: test_ordering, test_default_ordering, test_ordering_with_nonstandard_ordering_param)
            @test listed(get(c, "/implicit/?search=b"))  == [row(2), row(1)]
            @test listed(get(c, "/implicit/?search=b&ordering=text")) == [row(1), row(2)]
            @test listed(get(c, "/orderonly/?search=b"))[1] == row(10)
            @test listed(get(c, "/orderonly/?ordering=text"))[1:2] == [row(1), row(2)]
            @test listed(get(c, "/searchonly/?search=b&ordering=-text")) == [row(1), row(2)]
            @test listed(get(c, "/oparam/?o=-text"))[1] == row(10)
            @test listed(get(c, "/oparam/?ordering=-text"))[1] == row(1)
            override_settings(REST_FRAMEWORK = Dict("ORDERING_PARAM" => "order")) do
                @test listed(get(c, "/implicit/?order=text"))[1] == row(1)
            end
            # DjangoFilterBackend only when named (once a built-in is named)
            @test length(listed(get(c, "/nofilterset/?title=zz"))) == 10
            @test listed(get(c, "/filterset/?title=zz")) == [row(2)]
            # DEFAULT_FILTER_BACKENDS turns them on and off API-wide
            @test listed(get(c, "/settings/?title=zz&search=b")) == [row(2)]
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_FILTER_BACKENDS" => [DjangoFilterBackend])) do
                @test listed(get(c, "/settings/?title=zz&search=c")) == [row(2)]
                @test listed(get(c, "/settings/?search=b")) |> length == 10
            end
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_FILTER_BACKENDS" => [filters.SearchFilter])) do
                @test listed(get(c, "/settings/?title=zz&search=b")) == [row(1), row(2)]
            end
        end
        # a backend of one's own (test_search_with_filter_subclass's shape) and BaseFilterTests
        v = view(filter_backends = [DrfsetTitleOnly, filters.SearchFilter], search_fields = ["text"])
        override_settings(ROOT_URLCONF = [path("own/", v)]) do
            @test listed(get(Client(), "/own/?t=zzz&search=c")) == [row(3)]
            @test listed(get(Client(), "/own/?t=zzz&search=b")) == []
        end
        @test_throws ArgumentError JuangoREST.filter_queryset(DrfsetNoFilter(), nothing, nothing, nothing)
        # the OpenAPI document lists only the active backends' parameters
        api = API(title = "notes")
        add_viewset!(api, "a", ModelViewSet(DrfsetNote; serializer = NoteS, search_fields = ["title"], ordering_fields = [:text]))
        add_viewset!(api, "b", ModelViewSet(DrfsetNote; serializer = NoteS, search_fields = ["title"], ordering_fields = [:text],
                                            filter_backends = [filters.OrderingFilter(ordering_param = "o")], basename = "noteb"))
        doc = openapi_schema(api)
        pnames(p) = Set(x["name"] for x in get(doc["paths"][p]["get"], "parameters", []) if x["in"] == "query")
        @test issubset(Set(["search", "ordering"]), pnames("/a"))
        @test "o" in pnames("/b") && !("search" in pnames("/b")) && !("ordering" in pnames("/b"))
    end
end

# (DRF's tests/test_testing.py views)
drfset_whoami(req) = (u = req.user; Dict{String,Any}("auth" => something(header(req, "authorization", nothing), ""),
                                                      "user" => u isa Juango.AbstractUser && Juango.is_authenticated(u) ? u.username : "",
                                                      "data" => req.method in ("GET", "HEAD") ? nothing : request_data(req)))
function drfset_session_view(req)
    active = get(req.session, "active_session", false)
    req.session["active_session"] = true
    Dict("active_session" => active)
end
const DrfsetBasic = Serializer(flag = serializers.BooleanField(default = () -> true))
function drfset_post_view(req)
    s = DrfsetBasic(data = request_data(req))
    is_valid(s) ? s.validated_data : Response(s.errors; status = 400)
end
drfset_testing_urls() = [
    path("view/", GenericAPIView(; get = drfset_whoami, post = drfset_whoami, put = drfset_whoami, patch = drfset_whoami, delete = drfset_whoami)),
    path("session-view/", GenericAPIView(; get = drfset_session_view, post = drfset_session_view)),
    path("redirect-view/", GenericAPIView(; (m => (req -> redirect("/view/")) for m in (:get, :post, :put, :patch, :delete))...)),
    path("redirect-view/<int:code>/", GenericAPIView(; (m => ((req; code) -> Juango.HttpResponseRedirect("/view/"; status = code)) for m in (:get, :post, :put, :patch, :delete))...)),
    path("post-json-view/", GenericAPIView(; post = req -> request_data(req), parsers = [JSONParser()])),
    path("delete-json-view/", GenericAPIView(; delete = req -> Response(; status = 204), renderers = [JSONRenderer()])),
    path("post-view/", GenericAPIView(; post = drfset_post_view)),
]

@testset "REST testing: APIClient, APIRequestFactory, TEST_REQUEST_* and DEFAULT_MISSING_DATA (DRF's test_testing, #579)" begin
    port_block() do
        override_settings(ROOT_URLCONF = drfset_testing_urls()) do
            # TestAPITestClient
            c = APIClient()
            # (test_credentials)
            credentials!(c; HTTP_AUTHORIZATION = "example")
            @test all(drfset_json(get(c, "/view/"))["auth"] == "example" for _ in 1:3)
            # (test_can_logout)
            logout!(c)
            @test drfset_json(get(c, "/view/"))["auth"] == ""
            credentials!(c, "Authorization" => "other")
            @test drfset_json(get(c, "/view/"))["auth"] == "other"
            credentials!(c)
            @test drfset_json(get(c, "/view/"))["auth"] == ""
            # (test_force_authenticate_with_user)
            u = create_user("drfset_example"; password = "password")
            force_authenticate!(c, u)
            @test drfset_json(get(c, "/view/"))["user"] == "drfset_example"
            # (test_logout_resets_force_authenticate)
            logout!(c)
            @test drfset_json(get(c, "/view/"))["user"] == ""
            # (test_force_authenticate_with_sessions)
            force_authenticate!(c, u)
            @test drfset_json(get(c, "/session-view/"))["active_session"] == false
            @test drfset_json(get(c, "/session-view/"))["active_session"] == true
            force_authenticate!(c, nothing)
            @test drfset_json(get(c, "/session-view/"))["active_session"] == false
            # (test_csrf_exempt_by_default, test_explicitly_enforce_csrf_checks)
            c = APIClient()
            @test login!(c; username = "drfset_example", password = "password")
            @test post(c, "/view/").status == 200
            cc = APIClient(; enforce_csrf_checks = true)
            login!(cc; username = "drfset_example", password = "password")
            r = post(cc, "/view/")
            @test r.status == 403 && drfset_json(r) == Dict("detail" => "CSRF Failed: CSRF cookie not set.")
            # (test_follow_redirect)
            c = APIClient()
            for m in (get, post, put, patch, delete)
                @test m(c, "/redirect-view/").status == 302
                r = m(c, "/redirect-view/"; follow = true)
                @test r.status == 200 && !isempty(Juango.redirect_chain(r))
            end
            # (test_follow_307_308_preserve_kwargs: the method and the encoded body go along)
            for m in (post, put, patch, delete), code in (307, 308)
                r = m(c, "/redirect-view/$code/", Dict("example" => "test"); format = "json", follow = true)
                @test r.status == 200 && !isempty(Juango.redirect_chain(r)) && drfset_json(r)["data"] == Dict("example" => "test")
            end
            # (test_invalid_multipart_data)
            @test_throws ArgumentError post(c, "/view/", Dict("valid" => 123, "invalid" => Dict("a" => 123)))
            # multipart by default (TEST_REQUEST_DEFAULT_FORMAT)
            r = post(c, "/view/", Dict("a" => "1", "b" => ["x", "y"]))
            @test Juango.response_request(r) !== nothing && startswith(header(Juango.response_request(r), "content-type", ""), "multipart/form-data; boundary=BoUnDaRyStRiNg")
            @test drfset_json(r)["data"]["a"] == "1"
            # (test_missing_post_payload_causes_400; DEFAULT_MISSING_DATA)
            r = post(c, "/post-view/", nothing; content_type = "application/json")
            @test r.status == 400 && drfset_json(r)["non_field_errors"] == ["No data provided"]
            r = post(c, "/post-view/")
            @test r.status == 400 && drfset_json(r)["non_field_errors"] == ["No data provided"]
            # (a form without fields is a form: the defaults)
            r = post(c, "/post-view/", nothing; content_type = "application/x-www-form-urlencoded")
            @test r.status == 200 && drfset_json(r) == Dict("flag" => true)
            # (test_missing_post_payload_coerced_dict_uses_default_boolean_value)
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_MISSING_DATA" => Dict{String,Any}())) do
                r = post(c, "/post-view/", nothing; content_type = "application/json")
                @test r.status == 200 && drfset_json(r) == Dict("flag" => true)
            end
            # (test_post_encodes_data_based_on_json_content_type)
            r = post(c, "/post-json-view/", Dict("data" => true); content_type = "application/json")
            @test r.status == 200 && drfset_json(r) == Dict("data" => true)
            # (test_delete_based_on_format)
            r = delete(c, "/delete-json-view/"; format = "json")
            @test r.status == 204 && isempty(r.body)
            @test_throws ArgumentError post(c, "/view/", Dict("a" => 1); format = "json", content_type = "application/json")
            # TEST_REQUEST_DEFAULT_FORMAT = "json": nested data goes
            override_settings(REST_FRAMEWORK = Dict("TEST_REQUEST_DEFAULT_FORMAT" => "json")) do
                r = post(c, "/view/", Dict("a" => Dict("b" => [1, 2])))
                @test r.status == 200 && drfset_json(r)["data"] == Dict("a" => Dict("b" => [1, 2]))
                @test header(Juango.response_request(r), "content-type", "") == "application/json"
            end
            # TEST_REQUEST_RENDERER_CLASSES: the formats there are
            csv = APIRenderer("text/csv", "csv", (data, req) -> join(["$k,$v" for (k, v) in sort!(collect(data); by = first)], "\n"))
            override_settings(REST_FRAMEWORK = Dict("TEST_REQUEST_RENDERER_CLASSES" => [csv, MultiPartRenderer])) do
                rf = APIRequestFactory()
                req = post(rf, "/view/", Dict("a" => 1, "b" => 2); format = "csv")
                @test String(copy(req.body)) == "a,1\nb,2" && header(req, "content-type", "") == "text/csv; charset=utf-8"
                e = try post(rf, "/view/", Dict("a" => 1); format = "json"); nothing catch e; e end
                @test e isa ArgumentError && occursin("Invalid format 'json'. Available formats are 'csv', 'multipart'. Set TEST_REQUEST_RENDERER_CLASSES", e.msg)
            end
        end
        # TestAPIRequestFactory
        view = GenericAPIView(; get = drfset_whoami, post = drfset_whoami)
        u = first(filter(Juango.get_user_model(); username = "drfset_example"))
        rf = APIRequestFactory()
        # (test_csrf_exempt_by_default, test_explicitly_enforce_csrf_checks)
        req = post(rf, "/view/"); req.user = u
        @test view(req).status == 200
        req = post(APIRequestFactory(; enforce_csrf_checks = true), "/view/"); req.user = u
        r = view(req)
        @test r.status == 403 && drfset_json(r) == Dict("detail" => "CSRF Failed: CSRF cookie not set.")
        # (test_invalid_format)
        @test_throws ArgumentError post(rf, "/view/", Dict("example" => 1); format = "xml")
        # (test_force_authenticate)
        req = get(rf, "/view")
        force_authenticate!(req, u)
        @test drfset_json(view(req))["user"] == "drfset_example"
        # (test_transform_factory_django_request_to_drf_request: the data a view reads)
        @test drfset_json(view(post(rf, "/", Dict("example" => "test"))))["data"] == Dict("example" => "test")
        @test drfset_json(view(post(rf, "/", Dict("example" => "test"); format = "json")))["data"] == Dict("example" => "test")
        # (test_upload_file)
        png = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        req = post(rf, "/", Dict("image" => Juango.UploadedFile("test.png", png; content_type = "image/png")))
        d = request_data(req)
        @test d["image"] isa Juango.UploadedFile && d["image"].name == "test.png" && d["image"].data == png
        # (test_request_factory_url_arguments, ..._with_unicode)
        @test get(rf, "/view/?demo=test").GET["demo"] == "test"
        @test get(rf, "/view/", Dict("demo" => "test")).GET["demo"] == "test"
        @test get(rf, "/view/?demo=testé").GET["demo"] == "testé"
        @test get(rf, "/view/", Dict("demo" => "testé")).GET["demo"] == "testé"
        # (test_empty_request_content_type)
        req = post(rf, "/post-view/", nothing; content_type = "application/json")
        @test header(req, "content-type", "") == "application/json" && request_data(req) === nothing
    end
end
