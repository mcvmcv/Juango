# REST framework OpenAPI schemas (#542): AutoSchema's field, serializer and operation mapping, SchemaGenerator over URL
# patterns, viewsets' complete operations (bodies, filters, pagination, errors, security, extra actions, versioning) and
# the generateschema command. Ported from DRF's tests/schemas/test_openapi.py and test_managementcommand.py, for what
# Juango builds (the document is OpenAPI 3.1: a nullable field has "null" among its types instead of 3.0's `nullable`).
# julia --project=test lib/JuangoREST/test/drf_schemas.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST
using JuangoREST: SchemaView, ViewInspector, map_field, map_serializer, get_operation, get_components, get_responses,
                  get_request_body, get_operation_id, get_component_name, get_tags

@model struct DrfsPlate
    name = CharField(max_length = 30)
    Meta(table = "drfs_plate", app_label = "drfs")
end
@model struct DrfsSample
    name = CharField(max_length = 40, help_text = "What it's called")
    note = CharField(max_length = 100, null = true, blank = true)
    status = CharField(max_length = 10, choices = ["new" => "New", "done" => "Done"], default = "new")
    volume = DecimalField(max_digits = 6, decimal_places = 2)
    created = DateTimeField(null = true, blank = true)
    plate = ForeignKey(DrfsPlate; on_delete = :CASCADE, null = true, blank = true)
    Meta(table = "drfs_sample", app_label = "drfs")
end
redirect_stdout(devnull) do
    ms = [DrfsPlate, DrfsSample]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

"DRF's create_view: the inspector's view for one of a generic view's methods."
function drfs_view(v::GenericAPIView, method::AbstractString)
    rt = v.routes[findfirst(r -> r.method == method, v.routes)]
    SchemaView(v.api, rt, v.viewset, rt.view[2], nothing, v.kind, nothing)
end
drfs_ops(doc, p) = doc["paths"][p]

const DrfsItem = Serializer(text = serializers.CharField(), component_name = "Item")
const DrfsExample = Serializer(date = serializers.DateField(), datetime = serializers.DateTimeField(), hstore = serializers.HStoreField(),
                               uuid_field = serializers.UUIDField(default = () -> Juango.UUIDs.uuid4()), component_name = "Example")

struct DrfsCustomSchema <: ViewInspector end
JuangoREST.get_field_name(::DrfsCustomSchema, name) = "custom_" * string(name)
struct DrfsSchemaPagination <: BasePagination end
JuangoREST.get_paginated_response_schema(::DrfsSchemaPagination, schema) = Dict("type" => "object", "item" => schema)
struct DrfsOpIdSchema <: ViewInspector end
JuangoREST.get_operation_id(::DrfsOpIdSchema, view::SchemaView, path, method) = "myCustomOperationId"
struct DrfsOpBaseSchema <: ViewInspector end
JuangoREST.get_operation_id_base(::DrfsOpBaseSchema, view::SchemaView, path, method, action) = "Item"
struct DrfsReqRespSchema <: ViewInspector end
JuangoREST.get_request_serializer(::DrfsReqRespSchema, view::SchemaView, path, method) =
    Serializer(text = serializers.CharField(), component_name = "Request")
JuangoREST.get_response_serializer(::DrfsReqRespSchema, view::SchemaView, path, method) =
    Serializer(text = serializers.BooleanField(), component_name = "Response")
struct DrfsTagSchema <: ViewInspector end
JuangoREST.get_tags(::DrfsTagSchema, view::SchemaView, path, method) = ["everything"]

@testset "REST schemas: field mapping (DRF's TestFieldMapping, #542)" begin
    s = AutoSchema()
    u1, u2 = Juango.UUIDs.uuid4(), Juango.UUIDs.uuid4()
    cases = [
        (serializers.ListField(), Dict("items" => Dict(), "type" => "array")),
        (serializers.ListField(child = serializers.BooleanField()), Dict("items" => Dict("type" => "boolean"), "type" => "array")),
        (serializers.ListField(child = serializers.FloatField()), Dict("items" => Dict("type" => "number"), "type" => "array")),
        (serializers.ListField(child = serializers.FloatField(min_value = 0.0)), Dict("items" => Dict("type" => "number", "minimum" => 0.0), "type" => "array")),
        (serializers.ListField(child = serializers.FloatField(max_value = 0.0)), Dict("items" => Dict("type" => "number", "maximum" => 0.0), "type" => "array")),
        (serializers.ListField(child = serializers.CharField()), Dict("items" => Dict("type" => "string"), "type" => "array")),
        (serializers.ListField(child = serializers.IntegerField(min_value = 0)), Dict("items" => Dict("type" => "integer", "minimum" => 0), "type" => "array")),
        (serializers.ListField(child = serializers.IntegerField(max_value = 0)), Dict("items" => Dict("type" => "integer", "maximum" => 0), "type" => "array")),
        (serializers.ListField(child = serializers.IntegerField(max_value = 4294967295)),
         Dict("items" => Dict("type" => "integer", "maximum" => 4294967295, "format" => "int64"), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([("a", "Choice A"), ("b", "Choice B")])),
         Dict("items" => Dict("enum" => ["a", "b"], "type" => "string"), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(1, "One"), (2, "Two")])),
         Dict("items" => Dict("enum" => [1, 2], "type" => "integer"), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(1.1, "First"), (2.2, "Second")])),
         Dict("items" => Dict("enum" => [1.1, 2.2], "type" => "number"), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(true, "true"), (false, "false")])),
         Dict("items" => Dict("enum" => [true, false], "type" => "boolean"), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(u1, "uuid1"), (u2, "uuid2")])),
         Dict("items" => Dict("enum" => [string(u1), string(u2)]), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(1, "One"), ("a", "Choice A")])),
         Dict("items" => Dict("enum" => [1, "a"]), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(1, "One"), ("a", "Choice A"), (1.1, "First"), (1.1, "First"),
                                                                          (1, "One"), ("a", "Choice A"), (1, "One")])),
         Dict("items" => Dict("enum" => [1, "a", 1.1]), "type" => "array")),
        (serializers.ListField(child = serializers.ChoiceField([(1, "One"), (2, "Two"), (3, "Three"), (2, "Two"), (3, "Three"), (1, "One")])),
         Dict("items" => Dict("enum" => [1, 2, 3], "type" => "integer"), "type" => "array")),
        (serializers.IntegerField(min_value = 2147483648), Dict("type" => "integer", "minimum" => 2147483648, "format" => "int64")),
    ]
    for (f, m) in cases
        @test map_field(s, f) == m
    end
    # (test_integer_field_int64_boundary_mapping)
    for (f, m) in [(serializers.IntegerField(min_value = -2147483649), Dict("type" => "integer", "minimum" => -2147483649, "format" => "int64")),
                   (serializers.IntegerField(max_value = -2147483649), Dict("type" => "integer", "maximum" => -2147483649, "format" => "int64")),
                   (serializers.IntegerField(min_value = -2147483648), Dict("type" => "integer", "minimum" => -2147483648)),
                   (serializers.IntegerField(max_value = 2147483648), Dict("type" => "integer", "maximum" => 2147483648, "format" => "int64")),
                   (serializers.IntegerField(max_value = 2147483647), Dict("type" => "integer", "maximum" => 2147483647))]
        @test map_field(s, f) == m
    end
    # (test_lazy_string_field, test_boolean_default_field)
    @test map_serializer(s, Serializer(text = serializers.CharField(help_text = "lazy string")))["properties"]["text"]["description"] isa String
    d = map_serializer(s, Serializer(default_true = serializers.BooleanField(default = true), default_false = serializers.BooleanField(default = false),
                                     without_default = serializers.BooleanField()))
    @test d["properties"]["default_true"]["default"] === true && d["properties"]["default_false"]["default"] === false
    @test !haskey(d["properties"]["without_default"], "default")
    # (test_custom_field_name)
    d = map_serializer(DrfsCustomSchema(), Serializer(text_field = serializers.CharField()))
    @test haskey(d["properties"], "custom_text_field") && !haskey(d["properties"], "text_field")
    # (test_nullable_fields: OpenAPI 3.1's "null" type)
    d = map_serializer(s, ModelSerializer(DrfsSample; fields = [:note, :created], read_only_fields = [:created]))
    @test d["properties"]["note"]["type"] == ["string", "null"] && d["properties"]["created"]["type"] == ["string", "null"]
    @test d["properties"]["created"]["readOnly"] === true && !haskey(d["properties"]["note"], "readOnly")
    # (test_primary_key_related_field)
    d = map_serializer(s, Serializer(basic = serializers.PrimaryKeyRelatedField(queryset = objects(DrfsPlate)),
                                     uuid = serializers.PrimaryKeyRelatedField(queryset = objects(DrfsPlate), pk_field = serializers.UUIDField()),
                                     char = serializers.PrimaryKeyRelatedField(queryset = objects(DrfsPlate), pk_field = serializers.CharField())))
    @test d["properties"]["basic"]["type"] == "integer" && d["properties"]["uuid"]["format"] == "uuid" && d["properties"]["char"]["type"] == "string"
    # (test_serializer_validators: ExampleValidatedSerializer)
    V = Serializer(integer = serializers.IntegerField(validators = [Juango.MaxValueValidator(99), Juango.MinValueValidator(-11)]),
                   string = serializers.CharField(validators = [Juango.MaxLengthValidator(10), Juango.MinLengthValidator(2)]),
                   regex = serializers.CharField(validators = [Juango.RegexValidator(r"[ABC]12{3}")], help_text = "must have an A, B, or C followed by 1222"),
                   lst = serializers.ListField(validators = [Juango.MaxLengthValidator(10), Juango.MinLengthValidator(2)]),
                   decimal1 = serializers.DecimalField(max_digits = 6, decimal_places = 2, coerce_to_string = false),
                   decimal2 = serializers.DecimalField(max_digits = 5, decimal_places = 0, coerce_to_string = false,
                                                       validators = [Juango.DecimalValidator(17, 4)]),
                   decimal3 = serializers.DecimalField(max_digits = 8, decimal_places = 2, coerce_to_string = true),
                   decimal4 = serializers.DecimalField(max_digits = 8, decimal_places = 2, coerce_to_string = true,
                                                       validators = [Juango.DecimalValidator(17, 4)]),
                   decimal5 = serializers.DecimalField(max_digits = 6, decimal_places = 2),
                   email = serializers.EmailField(default = "foo@bar.com"),
                   url = serializers.URLField(default = "http://www.example.com", allow_null = true),
                   uuid = serializers.UUIDField(), ip4 = serializers.IPAddressField(protocol = "ipv4"),
                   ip6 = serializers.IPAddressField(protocol = "ipv6"), ip = serializers.IPAddressField())
    p = map_serializer(s, V)["properties"]
    @test p["integer"]["type"] == "integer" && p["integer"]["maximum"] == 99 && p["integer"]["minimum"] == -11
    @test p["string"]["minLength"] == 2 && p["string"]["maxLength"] == 10
    @test p["lst"]["minItems"] == 2 && p["lst"]["maxItems"] == 10
    @test p["regex"]["pattern"] == "[ABC]12{3}" && p["regex"]["description"] == "must have an A, B, or C followed by 1222"
    @test p["decimal1"]["type"] == "number" && p["decimal1"]["multipleOf"] == 0.01 && p["decimal1"]["maximum"] == 10000 && p["decimal1"]["minimum"] == -10000
    @test p["decimal2"]["type"] == "number" && p["decimal2"]["multipleOf"] == 0.0001
    @test p["decimal3"] == Dict("type" => "string", "format" => "decimal", "maximum" => 1000000, "minimum" => -1000000, "multipleOf" => 0.01)
    @test p["decimal4"] == Dict("type" => "string", "format" => "decimal", "maximum" => 1000000, "minimum" => -1000000, "multipleOf" => 0.01)
    @test p["decimal5"] == Dict("type" => "string", "format" => "decimal", "maximum" => 10000, "minimum" => -10000, "multipleOf" => 0.01)
    @test p["email"]["type"] == "string" && p["email"]["format"] == "email" && p["email"]["default"] == "foo@bar.com"
    @test p["url"]["type"] == ["string", "null"] && p["url"]["format"] == "uri" && p["url"]["default"] == "http://www.example.com"
    @test p["uuid"]["format"] == "uuid" && p["ip4"]["format"] == "ipv4" && p["ip6"]["format"] == "ipv6" && !haskey(p["ip"], "format")
    # (test_serializer_datefield, _hstorefield, _callable_default, _filefield)
    p = map_serializer(s, DrfsExample)["properties"]
    @test p["date"] == Dict("type" => "string", "format" => "date") && p["datetime"]["format"] == "date-time"
    @test p["hstore"]["type"] == "object" && !haskey(p["uuid_field"], "default")
    @test map_serializer(s, Serializer(attachment = serializers.FileField()))["properties"]["attachment"]["format"] == "binary"
    # (TestBasics.test_pagination)
    for pg in (PageNumberPagination(), LimitOffsetPagination(), CursorPagination())
        @test !isempty(get_schema_operation_parameters(pg, nothing))
    end
end

@testset "REST schemas: operation introspection (DRF's TestOperationIntrospection, #542)" begin
    s = AutoSchema()
    # (test_path_without_parameters)
    v = GenericAPIView(; get = req -> nothing, schema = AutoSchema(operation_id_base = "DocStringExample"))
    op = get_operation(v.viewset.schema, drfs_view(v, "GET"), "/example/", "GET")
    @test op == Dict("operationId" => "listDocStringExamples", "description" => "", "parameters" => [], "tags" => ["example"],
                     "responses" => Dict("200" => Dict("description" => "", "content" => Dict("application/json" =>
                         Dict("schema" => Dict("type" => "array", "items" => Dict()))))))
    # (test_path_with_id_parameter)
    v = GenericAPIView(; get = req -> nothing, detail = true, schema = AutoSchema(operation_id_base = "DocStringExampleDetail"))
    op = get_operation(v.viewset.schema, drfs_view(v, "GET"), "/example/{id}/", "GET")
    @test op["operationId"] == "retrieveDocStringExampleDetail" && op["tags"] == ["example"]
    @test op["parameters"] == [Dict("description" => "", "in" => "path", "name" => "id", "required" => true, "schema" => Dict("type" => "string"))]
    @test op["responses"]["200"]["content"]["application/json"]["schema"] == Dict()
    # (test_request_body)
    ItemS = Serializer(text = serializers.CharField(), read_only = serializers.CharField(read_only = true), component_name = "Item")
    v = GenericAPIView(; serializer = ItemS, post = req -> nothing)
    vw = drfs_view(v, "POST")
    @test get_request_body(s, vw, "/", "POST")["content"]["application/json"]["schema"]["\$ref"] == "#/components/schemas/Item"
    c = get_components(s, vw, "/", "POST")
    @test c["Item"]["required"] == ["text"] && sort(collect(keys(c["Item"]["properties"]))) == ["read_only", "text"]
    # (test_invalid_serializer_class_name: a serializer with no name, on a view with none to lend it)
    v = GenericAPIView(; serializer = Serializer(text = serializers.CharField()), post = req -> nothing)
    err = try get_component_name(s, drfs_view(v, "POST"), v.viewset.serializer); nothing catch e; e end
    @test err isa ArgumentError && occursin("is an invalid class name for schema generation", err.msg)
    # (test_empty_required, _with_patch_method)
    E = Serializer(read_only = serializers.CharField(read_only = true), write_only = serializers.CharField(write_only = true, required = false),
                   component_name = "Item")
    for m in ("POST", "PATCH")
        v = GenericAPIView(; serializer = E, post = req -> nothing, patch = req -> nothing)
        @test !haskey(get_components(s, drfs_view(v, m), "/", m)["Item"], "required")
    end
    # (test_response_body_generation)
    R = Serializer(text = serializers.CharField(), write_only = serializers.CharField(write_only = true), component_name = "Item")
    v = GenericAPIView(; serializer = R, post = req -> nothing)
    rs = get_responses(s, drfs_view(v, "POST"), "/", "POST")
    @test rs["201"]["content"]["application/json"]["schema"]["\$ref"] == "#/components/schemas/Item" && haskey(rs["201"], "description")
    c = get_components(s, drfs_view(v, "POST"), "/", "POST")
    @test sort(c["Item"]["required"]) == ["text", "write_only"] && c["Item"]["properties"]["write_only"]["writeOnly"] === true
    # (test_response_body_nested_serializer)
    N = Serializer(text = serializers.CharField(), nested = Serializer(number = serializers.IntegerField()), component_name = "Item")
    v = GenericAPIView(; serializer = N, post = req -> nothing)
    sch = get_components(s, drfs_view(v, "POST"), "/", "POST")["Item"]
    @test sort(sch["required"]) == ["nested", "text"] && sch["properties"]["nested"]["type"] == "object"
    @test collect(keys(sch["properties"]["nested"]["properties"])) == ["number"] && sch["properties"]["nested"]["required"] == ["number"]
    # (test_list_response_body_generation)
    v = GenericAPIView(; serializer = DrfsItem, get = req -> nothing)
    @test get_responses(s, drfs_view(v, "GET"), "/", "GET") ==
          Dict("200" => Dict("description" => "", "content" => Dict("application/json" =>
              Dict("schema" => Dict("type" => "array", "items" => Dict("\$ref" => "#/components/schemas/Item"))))))
    @test get_components(s, drfs_view(v, "GET"), "/", "GET") ==
          Dict("Item" => Dict("type" => "object", "properties" => Dict("text" => Dict("type" => "string")), "required" => ["text"]))
    # (test_paginated_list_response_body_generation, test_retrieve_response_body_generation)
    v = GenericAPIView(; serializer = DrfsItem, get = req -> nothing, pagination = DrfsSchemaPagination())
    @test get_responses(s, drfs_view(v, "GET"), "/", "GET")["200"]["content"]["application/json"]["schema"] ==
          Dict("type" => "object", "item" => Dict("type" => "array", "items" => Dict("\$ref" => "#/components/schemas/Item")))
    @test get_responses(s, drfs_view(v, "GET"), "/{id}/", "GET")["200"]["content"]["application/json"]["schema"] ==
          Dict("\$ref" => "#/components/schemas/Item")
    # (test_delete_response_body_generation)
    v = DestroyAPIView(; queryset = objects(DrfsSample), serializer = DrfsExample)
    @test get_responses(s, drfs_view(v, "DELETE"), "/{id}/", "DELETE") == Dict("204" => Dict("description" => ""))
    # (test_parser_mapping, test_renderer_mapping)
    v = CreateAPIView(DrfsSample; serializer = DrfsExample, parsers = [JSONParser(), MultiPartParser()])
    rb = get_request_body(s, drfs_view(v, "POST"), "/{id}/", "POST")
    @test Set(keys(rb["content"])) == Set(["application/json", "multipart/form-data"])
    v = CreateAPIView(DrfsSample; serializer = DrfsExample,
                      renderers = [JSONRenderer(), APIRenderer("text/plain", "text", (d, r) -> ""), BrowsableAPIRenderer()])
    @test Set(keys(get_responses(s, drfs_view(v, "POST"), "/{id}/", "POST")["201"]["content"])) == Set(["application/json", "text/plain"])
    # (test_operation_id_generation, _custom_operation_id_base, _plural, _override_get, _override_base)
    v = GenericAPIView(; serializer = DrfsExample, get = req -> nothing)
    @test get_operation_id(s, drfs_view(v, "GET"), "/", "GET") == "listExamples"
    @test get_operation_id(AutoSchema(operation_id_base = "Ulysse"), drfs_view(v, "GET"), "/", "GET") == "listUlysses"
    @test get_operation_id(AutoSchema(operation_id_base = "City"), drfs_view(v, "GET"), "/", "GET") == "listCities"
    @test get_operation_id(DrfsOpIdSchema(), drfs_view(v, "GET"), "/", "GET") == "myCustomOperationId"
    @test get_operation_id(DrfsOpBaseSchema(), drfs_view(v, "GET"), "/", "GET") == "listItem"
    # (test_different_request_response_objects)
    v = GenericAPIView(; serializer = DrfsExample, post = req -> nothing)
    c = get_components(DrfsReqRespSchema(), drfs_view(v, "POST"), "/", "POST")
    @test c == Dict("Request" => Dict("properties" => Dict("text" => Dict("type" => "string")), "required" => ["text"], "type" => "object"),
                    "Response" => Dict("properties" => Dict("text" => Dict("type" => "boolean")), "required" => ["text"], "type" => "object"))
    op = get_operation(DrfsReqRespSchema(), drfs_view(v, "POST"), "/", "POST")
    @test op["operationId"] == "createExample" && op["responses"]["201"]["content"]["application/json"]["schema"]["\$ref"] == "#/components/schemas/Response"
    @test Set(keys(op["requestBody"]["content"])) == Set(["application/json", "application/x-www-form-urlencoded", "multipart/form-data"])
    @test op["requestBody"]["content"]["multipart/form-data"]["schema"]["\$ref"] == "#/components/schemas/Request"
    @test op["responses"]["400"]["description"] == "Invalid input."             # (Juango's: the errors it may answer)
end

@testset "REST schemas: the generator (DRF's TestGenerator, #542)" begin
    gen(pats; kw...) = get_schema(SchemaGenerator(; patterns = pats, kw...))
    lst = ListCreateAPIView(DrfsSample; serializer = ModelSerializer(DrfsSample; fields = [:id, :name]), permissions = [IsAuthenticatedOrReadOnly()])
    det = RetrieveUpdateDestroyAPIView(DrfsSample; serializer = ModelSerializer(DrfsSample; fields = [:id, :name]))
    # (test_paths_construction, test_prefixed_paths_construction, test_mount_url_prefixed_to_paths)
    paths = gen([path("example/", lst)])["paths"]
    @test haskey(paths, "/example/") && Set(keys(paths["/example/"])) == Set(["get", "post"])
    paths = gen([path("v1/example/", lst), path("v1/example/<int:pk>/", det)])["paths"]
    @test haskey(paths, "/v1/example/") && haskey(paths, "/v1/example/{pk}/")
    paths = gen([path("example/", lst), path("example/<int:pk>/", det)]; url = "/api")["paths"]
    @test haskey(paths, "/api/example/") && haskey(paths, "/api/example/{pk}/")
    # (test_schema_construction, test_schema_with_no_paths, test_schema_information, _empty)
    d = gen([path("example/", lst)])
    @test haskey(d, "openapi") && haskey(d, "paths")
    @test gen([])["paths"] == Dict()
    d = gen([path("example/", lst)]; title = "My title", version = "1.2.3", description = "My description")
    @test d["info"] == Dict("title" => "My title", "version" => "1.2.3", "description" => "My description")
    d = gen([path("example/", lst)])
    @test d["info"]["title"] == "" && d["info"]["version"] == ""
    # (test_serializer_model, test_component_name)
    @test haskey(gen([path("example/", lst)])["components"]["schemas"], "DrfsSample")
    v = GenericAPIView(; serializer = DrfsExample, get = req -> nothing, schema = AutoSchema(component_name = "Ulysses"))
    @test haskey(gen([path("example/", v)])["components"]["schemas"], "Ulysses")
    # (test_duplicate_component_name, test_duplicate_operation_id: warnings)
    d1 = GenericAPIView(; serializer = DrfsItem, get = req -> nothing, schema = AutoSchema(component_name = "Duplicate"))
    d2 = GenericAPIView(; serializer = DrfsExample, get = req -> nothing, schema = AutoSchema(component_name = "Duplicate"))
    d = @test_logs (:warn, r"has been overridden with a different value") match_mode = :any gen([path("duplicate1/", d1), path("duplicate2/", d2)])
    @test haskey(d["components"]["schemas"], "Duplicate")
    o1 = GenericAPIView(; serializer = DrfsExample, get = req -> nothing)
    o2 = GenericAPIView(; serializer = DrfsExample, get = req -> nothing)
    @test_logs (:warn, r"You have a duplicated operationId in your OpenAPI schema: listExamples") match_mode = :any gen(
        [path("duplicate1/", o1), path("duplicate2/", o2)])
    # (test_overridden_tags, test_auto_generated_apiview_tags)
    v = GenericAPIView(; serializer = DrfsExample, get = req -> nothing, schema = AutoSchema(tags = ["example1", "example2"]))
    @test gen([path("test/", v)])["paths"]["/test/"]["get"]["tags"] == ["example1", "example2"]
    @test_throws ArgumentError AutoSchema(tags = [1])
    a = GenericAPIView(; serializer = DrfsExample, get = req -> nothing, schema = AutoSchema(operation_id_base = "restaurant"))
    b = GenericAPIView(; serializer = DrfsExample, get = req -> nothing)
    d = gen([path("any-dash_underscore/", a), path("restaurants/branches/", b)])
    @test d["paths"]["/any-dash_underscore/"]["get"]["tags"] == ["any-dash-underscore"]
    @test d["paths"]["/restaurants/branches/"]["get"]["tags"] == ["restaurants"]
    # (test_component_should_not_be_generated_for_delete_method)
    d = gen([path("example/", DestroyAPIView(; queryset = objects(DrfsSample), schema = AutoSchema(operation_id_base = "example")))])
    @test !haskey(get(d, "components", Dict()), "schemas") && !haskey(d["paths"]["/example/"]["delete"]["responses"]["204"], "content")
    # (test_authtoken_serializer)
    d = gen([path("api-token-auth/", obtain_auth_token)])
    @test d["paths"]["/api-token-auth/"]["post"]["requestBody"]["content"]["application/json"]["schema"] == Dict("\$ref" => "#/components/schemas/AuthToken")
    @test d["components"]["schemas"]["AuthToken"] == Dict("type" => "object", "required" => ["username", "password"], "properties" => Dict(
        "username" => Dict("type" => "string", "writeOnly" => true), "password" => Dict("type" => "string", "writeOnly" => true),
        "token" => Dict("type" => "string", "readOnly" => true)))
    # (test_schema_rendering_to_yaml)
    y = openapi_yaml(gen([path("example/", lst)]))
    @test startswith(y, "openapi: 3.1.0\ninfo:\n") && occursin("\npaths:\n  /example/:\n", y)
end

@testset "REST schemas: a viewset's complete operations (#542)" begin
    PlateS = ModelSerializer(DrfsPlate; fields = [:id, :name])
    S = ModelSerializer(DrfsSample; fields = [:id, :name, :note, :status, :volume, :created, :plate], computed = (; label = o -> uppercase(o.name)),
                        extra_kwargs = (; name = (; min_length = 2)))
    vs = ModelViewSet(DrfsSample; serializer = S, search_fields = [:name], ordering_fields = [:name], filterset_fields = [:status],
                      pagination = PageNumberPagination(page_size = 10), permissions = [IsAuthenticatedOrReadOnly()],
                      throttles = [UserRateThrottle("10/minute")], authentication = [TokenAuthentication(), SessionAuthentication()])
    action!(vs, "archive"; detail = true, methods = ["POST"]) do req, obj
        Dict("ok" => true)
    end
    action!(vs, "recent") do req
        []
    end
    nested = ModelSerializer(DrfsPlate; fields = [:id, :name, :drfssample_set], nested = (; drfssample_set = S), component_name = "PlateWithSamples")
    plates = ReadOnlyModelViewSet(DrfsPlate; serializer = nested)
    api = API(title = "Lab", version = "2", versioning = QueryParameterVersioning(allowed = ["1", "2"]))
    add_viewset!(api, "samples", vs)
    add_viewset!(api, "plates", plates)
    doc = openapi_schema(api)
    P = doc["paths"]
    # every route, extra actions too, with DRF's operation ids
    @test Set(keys(P)) == Set(["/samples", "/samples/{pk}", "/samples/{pk}/archive", "/samples/recent", "/plates", "/plates/{pk}"])
    @test [P["/samples"][m]["operationId"] for m in ("get", "post")] == ["listDrfsSamples", "createDrfsSample"]
    @test [P["/samples/{pk}"][m]["operationId"] for m in ("get", "put", "patch", "delete")] ==
          ["retrieveDrfsSample", "updateDrfsSample", "partialUpdateDrfsSample", "destroyDrfsSample"]
    @test P["/samples/{pk}/archive"]["post"]["operationId"] == "archiveDrfsSample" && P["/samples/recent"]["get"]["operationId"] == "recentDrfsSample"
    # the list: pagination, search, ordering, filterset and version parameters; the paged answer
    ps = [(p["name"], p["in"]) for p in P["/samples"]["get"]["parameters"]]
    @test ps == [("page", "query"), ("status", "query"), ("search", "query"), ("ordering", "query"), ("version", "query")]
    @test P["/samples"]["get"]["parameters"][end]["schema"]["enum"] == ["1", "2"]
    lr = P["/samples"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
    @test lr["required"] == ["count", "results"] && lr["properties"]["results"]["items"] == Dict("\$ref" => "#/components/schemas/DrfsSample")
    # create, update and partial update take the serializer as their body
    for (p, m) in (("/samples", "post"), ("/samples/{pk}", "put"), ("/samples/{pk}", "patch"))
        @test P[p][m]["requestBody"]["content"]["application/json"]["schema"] == Dict("\$ref" => "#/components/schemas/DrfsSample")
        @test haskey(P[p][m]["responses"], "400")
    end
    @test haskey(P["/samples"]["post"]["responses"], "201")
    # the object routes: the path parameter, 404; errors by permissions and throttles
    pk = P["/samples/{pk}"]["get"]["parameters"][1]
    @test pk["name"] == "pk" && pk["in"] == "path" && pk["required"] && pk["schema"]["type"] == "integer" &&
          pk["description"] == "A unique integer value identifying this drfs sample."
    @test haskey(P["/samples/{pk}"]["get"]["responses"], "404") && !haskey(P["/samples"]["get"]["responses"], "404")
    @test !haskey(P["/samples"]["get"]["responses"], "403") && haskey(P["/samples"]["post"]["responses"], "403") &&
          haskey(P["/samples"]["post"]["responses"], "401")
    @test haskey(P["/samples"]["get"]["responses"], "429")
    @test haskey(P["/samples/{pk}"]["delete"]["responses"], "204")
    # authentication: the schemes, and the anonymous reads IsAuthenticatedOrReadOnly allows
    @test doc["components"]["securitySchemes"]["tokenAuth"]["in"] == "header" && doc["components"]["securitySchemes"]["cookieAuth"]["in"] == "cookie"
    @test P["/samples"]["get"]["security"] == [Dict("tokenAuth" => []), Dict("cookieAuth" => []), Dict()]
    @test P["/samples"]["post"]["security"] == [Dict("tokenAuth" => []), Dict("cookieAuth" => [])]
    # the serializer's component: types, required, read-only, nullable, enum, format, computed and nested fields
    c = doc["components"]["schemas"]["DrfsSample"]
    @test sort(c["required"]) == ["name", "volume"]
    p = c["properties"]
    @test p["id"] == Dict("type" => "integer", "readOnly" => true)
    @test p["name"] == Dict("type" => "string", "maxLength" => 40, "minLength" => 2, "description" => "What it's called")
    @test p["note"]["type"] == ["string", "null"]
    @test p["status"]["enum"] == ["new", "done"] && p["status"]["type"] == "string" && p["status"]["default"] == "new"
    @test p["volume"] == Dict("type" => "string", "format" => "decimal", "multipleOf" => 0.01, "maximum" => 10000, "minimum" => -10000)
    @test p["created"]["format"] == "date-time" && p["plate"]["type"] == ["integer", "null"]
    @test p["label"] == Dict("type" => "string", "readOnly" => true)
    pc = doc["components"]["schemas"]["PlateWithSamples"]["properties"]
    @test pc["drfssample_set"]["type"] == "array" && pc["drfssample_set"]["items"]["properties"]["name"]["type"] == "string"
    @test !haskey(pc["drfssample_set"], "readOnly")                    # (writable nested children)
    # schema = false leaves a viewset out (DRF's schema = None); DEFAULT_SCHEMA_CLASS replaces AutoSchema
    hidden = ReadOnlyModelViewSet(DrfsPlate; serializer = PlateS, schema = false)
    api2 = API(title = "x")
    add_viewset!(api2, "hidden", hidden)
    @test isempty(openapi_schema(api2)["paths"])
    override_settings(REST_FRAMEWORK = Dict("DEFAULT_SCHEMA_CLASS" => DrfsTagSchema)) do
        @test openapi_schema(api)["paths"]["/plates"]["get"]["tags"] == ["everything"]
    end
    # served at openapi.json, and from ROOT_URLCONF by the generator and generateschema (with URLPathVersioning's path)
    vapi = API(title = "V", versioning = URLPathVersioning(allowed = ["v1", "v2"]))
    add_viewset!(vapi, "plates", ReadOnlyModelViewSet(DrfsPlate; serializer = PlateS))
    override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("vapi/<str:version>/", api_urls(vapi)),
                                      path("token/", obtain_auth_token)]) do
        served = Juango.JSON.parse(text(get(Client(), "/api/openapi.json")))
        @test haskey(served["paths"], "/api/samples/{pk}/archive")
        d = get_schema(SchemaGenerator(title = "All"))
        @test haskey(d["paths"], "/api/samples") && haskey(d["paths"], "/token/")
        vp = d["paths"]["/vapi/{version}/plates/{pk}"]["get"]["parameters"]
        @test vp[1]["name"] == "version" && vp[1]["schema"]["enum"] == ["v1", "v2"] && vp[2]["name"] == "pk"
        io = IOBuffer()
        call_command("generateschema", "--format", "openapi-json", "--title", "Lab"; stdout = io)
        j = Juango.JSON.parse(String(take!(io)))
        @test j["info"]["title"] == "Lab" && haskey(j["paths"], "/api/samples")
        io = IOBuffer()
        call_command("generateschema"; stdout = io)
        y = String(take!(io))
        @test startswith(y, "openapi: 3.1.0\n") && occursin("  /api/samples:\n", y)
        f = tempname()
        call_command("generateschema", "--file", f, "--format", "openapi-json")
        @test Juango.JSON.parse(read(f, String))["openapi"] == "3.1.0"
        rm(f)
    end
end

@testset "REST schemas: typed routes keep their schemas, with security (#542)" begin
    api = API(title = "T", auth = api_key_auth(k -> k == "s" ? "robot" : nothing))
    get(api, "/who"; response = Dict{String,String}) do req
        Dict("who" => "x")
    end
    d = openapi_schema(api)
    @test d["paths"]["/who"]["get"]["security"] == [Dict("apiKeyAuth" => [])]
    @test d["components"]["securitySchemes"]["apiKeyAuth"] == Dict("type" => "apiKey", "in" => "header", "name" => "X-API-Key")
end
