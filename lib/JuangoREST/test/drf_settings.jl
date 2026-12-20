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
redirect_stdout(devnull) do
    ms = [DrfsetBook]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
drfset_json(r) = Juango.JSON.parse(text(r))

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
