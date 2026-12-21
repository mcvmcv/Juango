# REST framework parity (#314): model serializers, viewsets, permissions and pagination, as Django REST
# framework's (its serializers, viewsets, routers, permissions and pagination tests, for what Juango builds).
# julia --project=test lib/JuangoREST/test/django_restframework.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST

@model struct DrfPlate
    name = CharField(max_length = 20, unique = true)
    slug = SlugField(unique = true)
    Meta(table = "drf_plate", app_label = "drf")
end
Base.show(io::IO, p::DrfPlate) = print(io, p.name)
@model struct DrfTag
    label = CharField(max_length = 20)
    Meta(table = "drf_tag", app_label = "drf")
end
@model struct DrfSample
    name = CharField(max_length = 10)
    volume = DecimalField(max_digits = 6, decimal_places = 2, default = dec"0")
    plate = ForeignKey(DrfPlate, on_delete = :CASCADE, related_name = :samples)
    tags = ManyToManyField(DrfTag, blank = true)
    note = TextField(blank = true)
    secret = CharField(max_length = 20, blank = true, default = "")
    created = DateTimeField(auto_now_add = true)
    Meta(table = "drf_sample", app_label = "drf", unique_together = [(:plate, :name)], ordering = ["id"])
end
"Files through a serializer (#477): a FileField and an ImageField with its size fields."
@model struct DrfDoc
    title = CharField(max_length = 20)
    attachment = FileField(upload_to = "drfdocs/", max_length = 30)
    picture = ImageField(upload_to = "drfpics/", blank = true, width_field = :pic_w, height_field = :pic_h)
    pic_w = IntegerField(null = true, blank = true)
    pic_h = IntegerField(null = true, blank = true)
    Meta(table = "drf_doc", app_label = "drf")
end
redirect_stdout(devnull) do
    ms = [DrfPlate, DrfTag, DrfSample, through(DrfSample, :tags), DrfDoc]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end

drf_json(r) = Juango.JSON.parse(text(r))
"An object permission of one's own: only the user named in the note may change it."
struct DrfOwnNotes <: BasePermission end
JuangoREST.has_object_permission(::DrfOwnNotes, req, view, obj) = req.method == "GET" || obj.note == req.user.username
jpost(c, u, d; kw...) = post(c, u, d; content_type = "application/json", kw...)
jput(c, u, d) = put(c, u, d; content_type = "application/json")
jpatch(c, u, d) = patch(c, u, d; content_type = "application/json")

@testset "REST framework: ModelSerializer" begin
    port_block() do
        p1 = create(DrfPlate; name = "Plate 1", slug = "p1"); p2 = create(DrfPlate; name = "Plate 2", slug = "p2")
        red = create(DrfTag; label = "red"); blue = create(DrfTag; label = "blue")
        S = ModelSerializer(DrfSample; fields = [:id, :name, :volume, :plate, :tags, :note, :secret, :created],
                            write_only = [:secret], computed = (; shout = s -> uppercase(s.name)))
        @test :created in S.read_only && :id in S.read_only
        # reading: keys as their ids, decimals as text, write-only fields left out, computed ones added
        s = create(DrfSample; name = "s1", volume = dec"1.50", plate = p1, secret = "x")
        add!(s.tags, red)
        d = S(s).data
        @test d["name"] == "s1" && d["volume"] == "1.50" && d["plate"] == p1.id && d["tags"] == [red.id] && !haskey(d, "secret")
        @test d["shout"] == "S1" && d["created"] isa String && d["id"] == s.id
        @test [x["name"] for x in S(filter(DrfSample; plate = p1); many = true).data] == ["s1"]
        # creating, many-to-many by ids
        ser = S(data = Dict("name" => "s2", "volume" => "2.25", "plate" => p1.id, "tags" => [red.id, blue.id], "secret" => "hidden"))
        @test is_valid(ser)
        obj = save!(ser)
        @test obj.secret == "hidden" && obj.volume == dec"2.25" && sort([t.label for t in obj.tags]) == ["blue", "red"]
        @test ser.data["id"] == obj.id && !haskey(ser.data, "secret")
        # errors, DRF's way: every field's at once
        bad = S(data = Dict("volume" => "lots", "plate" => 999999, "tags" => [red.id, 424242], "note" => Dict("a" => 1)))
        @test !is_valid(bad)
        e = bad.errors
        @test e["name"] == ["This field is required."] && e["volume"] == ["A valid number is required."]
        @test e["plate"] == ["Invalid pk \"999999\" - object does not exist."] && e["tags"] == ["Invalid pk \"424242\" - object does not exist."]
        @test e["note"] == ["Not a valid string."]
        @test S(data = Dict("name" => nothing, "plate" => p1.id)) |> (b -> (!is_valid(b) && b.errors["name"] == ["This field may not be null."]))
        @test S(data = Dict("name" => "", "plate" => p1.id)) |> (b -> (!is_valid(b) && b.errors["name"] == ["This field may not be blank."]))
        @test S(data = [1]) |> (b -> (!is_valid(b) && haskey(b.errors, "non_field_errors")))
        # the model's own validation: max_length, unique_together
        long = S(data = Dict("name" => "much too long", "plate" => p1.id))
        @test !is_valid(long) && long.errors["name"] == ["Ensure this field has no more than 10 characters."]       # (DRF's CharField message, #538)
        dup = S(data = Dict("name" => "s1", "plate" => p1.id))
        @test !is_valid(dup) && haskey(dup.errors, "non_field_errors")
        @test is_valid(S(data = Dict("name" => "s1", "plate" => p2.id)))               # (another plate: fine)
        @test_throws ValidationError is_valid(S(data = Dict("plate" => p1.id)); raise_exception = true)
        @test_throws ArgumentError save!(bad)
        # read-only fields are ignored when written
        ro = S(data = Dict("name" => "s3", "plate" => p1.id, "created" => "2000-01-01T00:00:00", "id" => 12345))
        @test is_valid(ro) && save!(ro).id != 12345
        # updating: a full update needs the required fields; partial doesn't; the instance is untouched until saved
        @test !is_valid(S(s; data = Dict("volume" => "3")))
        up = S(s; data = Dict("volume" => "3"), partial = true)
        @test is_valid(up) && get(DrfSample; id = s.id).volume == dec"1.50"
        save!(up)
        @test get(DrfSample; id = s.id).volume == dec"3" && get(DrfSample; id = s.id).name == "s1"
        badup = S(s; data = Dict("name" => "much too long indeed"), partial = true)
        @test !is_valid(badup) && s.name == "s1"                                        # (put back)
        @test [t.label for t in S(s; data = Dict("tags" => Int[]), partial = true) |> (b -> (is_valid(b); save!(b))) |> (o -> o.tags)] == String[]
        # save!(ser; attrs...) sets more fields (DRF's serializer.save(owner=...))
        o = save!(S(data = Dict("name" => "s4", "plate" => p1.id)) |> (b -> (is_valid(b); b)); secret = "server side")
        @test o.secret == "server side"
        # related by a slug, read and written; :str read-only
        SS = ModelSerializer(DrfSample; fields = [:id, :name, :plate], related = (; plate = :slug))
        @test SS(s).data["plate"] == "p1"
        b = SS(data = Dict("name" => "s5", "plate" => "p2"))
        @test is_valid(b) && save!(b).plate.id == p2.id
        b = SS(data = Dict("name" => "s6", "plate" => "nope"))
        @test !is_valid(b) && b.errors["plate"] == ["Object with slug=nope does not exist."]
        @test ModelSerializer(DrfSample; fields = [:name, :plate], related = (; plate = :str))(s).data["plate"] == "Plate 1"
        # a validate hook across fields
        SV = ModelSerializer(DrfSample; fields = [:name, :plate, :note],
                             validate = (a, inst) -> get(a, :note, "") == get(a, :name, "") ? Dict(:__all__ => ["note can't repeat the name"]) : nothing)
        v = SV(data = Dict("name" => "same", "note" => "same", "plate" => p1.id))
        @test !is_valid(v) && v.errors["non_field_errors"] == ["note can't repeat the name"]
        # nested: a foreign key shown with its serializer (read-only); children written in one go
        PS = ModelSerializer(DrfPlate; fields = [:id, :name])
        SN = ModelSerializer(DrfSample; fields = [:id, :name, :plate], nested = (; plate = PS))
        @test SN(s).data["plate"] == Dict("id" => p1.id, "name" => "Plate 1")
        CS = ModelSerializer(DrfSample; fields = [:id, :name, :volume])
        PN = ModelSerializer(DrfPlate; fields = [:id, :name, :slug, :samples], nested = (; samples = CS))
        np = PN(data = Dict("name" => "Plate 3", "slug" => "p3", "samples" => [Dict("name" => "a"), Dict("name" => "b", "volume" => 1)]))
        @test is_valid(np)
        p3 = save!(np)
        @test [x.name for x in filter(DrfSample; plate = p3)] == ["a", "b"] && length(np.data["samples"]) == 2
        a = get(DrfSample; plate = p3, name = "a")
        ed = PN(p3; data = Dict("name" => "Plate 3", "slug" => "p3", "samples" => [Dict("id" => a.id, "name" => "a2"), Dict("name" => "c")]))
        @test is_valid(ed)
        save!(ed)
        @test [x.name for x in filter(DrfSample; plate = p3)] == ["a2", "c"]            # a renamed, b deleted, c added
        bn = PN(p3; data = Dict("name" => "Plate 3", "slug" => "p3", "samples" => [Dict("name" => "far too long a name"), Dict("id" => 999999, "name" => "z")]))
        @test !is_valid(bn) && haskey(bn.errors["samples"][0], "name") && haskey(bn.errors["samples"][1], "id")
        @test [x.name for x in filter(DrfSample; plate = p3)] == ["a2", "c"]
    end
end

@testset "REST framework: ModelViewSet, permissions, pagination" begin
    port_block() do
        p1 = create(DrfPlate; name = "VS Plate", slug = "vsp")
        S = ModelSerializer(DrfSample; fields = [:id, :name, :volume, :plate])
        samples = ModelViewSet(DrfSample; serializer = S, permissions = [IsAuthenticatedOrReadOnly()],
                               pagination = PageNumberPagination(page_size = 2), filter_queryset = (qs, req) ->
                                   (n = get(req.GET, "name", nothing); n === nothing ? qs : filter(qs; name__startswith = n)))
        action!(samples, "double"; detail = true, methods = ["POST"]) do req, s
            s.volume = s.volume * 2; save!(s); Dict("volume" => string(s.volume))
        end
        action!(samples, "total") do req
            (; total = string(sum((s.volume for s in objects(DrfSample)); init = dec"0")))
        end
        plates = ReadOnlyModelViewSet(DrfPlate; serializer = ModelSerializer(DrfPlate; fields = :__all__), lookup = :slug,
                                      permissions = [DjangoModelPermissionsOrAnonReadOnly()])
        # (#394) a serializer names its fields, as DRF's; a viewset has one
        @test_throws "without either the `fields` or the `exclude` option" ModelSerializer(DrfSample)
        @test_throws "needs a serializer" ModelViewSet(DrfSample)
        @test :name in ModelSerializer(DrfSample; exclude = [:note]).fields
        # (#392) an integer past the range is the field's error, not an InexactError
        idf = IntegerField()
        @test JuangoREST.decode_field_value(idf, 1e30)[1] === nothing && JuangoREST.decode_field_value(idf, big(10)^30)[1] === nothing
        @test JuangoREST.decode_field_value(idf, 12.0) == (12, nothing)
        errs = JuangoREST.APIError[]
        @test JuangoREST.decode_value(Int8, 300, Any["q"], errs) === nothing && length(errs) == 1
        @test JuangoREST.decode_value(Int8, 1e30, Any["q"], errs) === nothing && JuangoREST.decode_value(Int8, 12, Any["q"], errs) === Int8(12)
        api = API(title = "Lab")
        add_viewset!(api, "samples", samples; basename = "samples")
        add_viewset!(api, "plates", plates; basename = "plates")
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            anon = Client()
            c = Client(); force_login!(c, root_user())
            # the API root, as DRF's router
            root = drf_json(get(anon, "/api/"))
            @test root["samples"] == "http://testserver/api/samples" && root["plates"] == "http://testserver/api/plates"
            # create: 201 with the object; 400 with errors; read-only for the anonymous
            r = jpost(c, "/api/samples", Dict("name" => "v1", "plate" => p1.id, "volume" => "1.25"))
            @test r.status == 201 && drf_json(r)["name"] == "v1"
            id1 = drf_json(r)["id"]
            r = jpost(c, "/api/samples", Dict("plate" => p1.id))
            @test r.status == 400 && drf_json(r)["name"] == ["This field is required."]
            # (#386) an unsafe request the session authenticates passes the CSRF check, as DRF's SessionAuthentication
            cs = Client(; enforce_csrf = true); force_login!(cs, root_user())
            r = jpost(cs, "/api/samples", Dict("name" => "csrf", "plate" => p1.id, "volume" => "1"))
            @test r.status == 403 && startswith(drf_json(r)["detail"], "CSRF Failed: ")
            r = post(cs, "/api/samples", Dict("_method" => "DELETE", "_content" => "{}"))           # (before a browser form's override)
            @test r.status == 403
            @test get(cs, "/api/samples").status == 200 && !exists(filter(DrfSample; name = "csrf"))
            r = jpost(anon, "/api/samples", Dict("name" => "v9", "plate" => p1.id))
            @test r.status == 403 && drf_json(r)["detail"] == "Authentication credentials were not provided."
            for n in ("v2", "v3", "w1")
                jpost(c, "/api/samples", Dict("name" => n, "plate" => p1.id))
            end
            # list: pages with absolute links; the filter hook
            pg = drf_json(get(anon, "/api/samples"))
            @test pg["count"] == 4 && [x["name"] for x in pg["results"]] == ["v1", "v2"] && pg["previous"] === nothing
            @test pg["next"] == "http://testserver/api/samples?page=2"
            pg2 = drf_json(get(anon, "/api/samples?page=2"))
            @test [x["name"] for x in pg2["results"]] == ["v3", "w1"] && pg2["next"] === nothing && pg2["previous"] == "http://testserver/api/samples"
            @test get(anon, "/api/samples?page=9").status == 404
            @test drf_json(get(anon, "/api/samples?name=w"))["count"] == 1
            # retrieve, update, partial update, destroy
            @test drf_json(get(anon, "/api/samples/$id1"))["volume"] == "1.25"
            @test get(anon, "/api/samples/999999").status == 404 && get(anon, "/api/samples/abc").status == 404
            r = jput(c, "/api/samples/$id1", Dict("name" => "v1b", "plate" => p1.id, "volume" => "2"))
            @test r.status == 200 && get(DrfSample; id = id1).name == "v1b"
            @test jput(c, "/api/samples/$id1", Dict("volume" => "2")).status == 400              # (PUT needs every required field)
            @test put(c, "/api/samples/$id1", "{not json"; content_type = "application/json").status == 400
            r = jpatch(c, "/api/samples/$id1", Dict("volume" => "4.5"))
            @test r.status == 200 && drf_json(r)["volume"] == "4.50" && get(DrfSample; id = id1).name == "v1b"
            @test jpatch(anon, "/api/samples/$id1", Dict("volume" => "1")).status == 403
            # extra actions
            r = post(c, "/api/samples/$id1/double")
            @test r.status == 200 && drf_json(r)["volume"] == "9.00"
            @test drf_json(get(anon, "/api/samples/total"))["total"] == "9.00"
            @test post(anon, "/api/samples/$id1/double").status == 403
            r = delete(c, "/api/samples/$id1")
            @test r.status == 204 && !exists(filter(DrfSample; id = id1))
            # a read-only viewset by slug; model permissions to write (none here: 405 for writes anyway)
            @test drf_json(get(anon, "/api/plates/vsp"))["name"] == "VS Plate" && get(anon, "/api/plates/nope").status == 404
            @test jpost(c, "/api/plates", Dict("name" => "x", "slug" => "x")).status == 405
            # the OpenAPI document has the routes
            doc = drf_json(get(anon, "/api/openapi.json"))
            ks = collect(keys(doc["paths"]))
            k = findfirst(x -> endswith(x, "samples/{pk}"), ks)
            @test any(x -> endswith(x, "samples"), ks) && k !== nothing && haskey(doc["paths"][ks[k]], "patch")
        end
        # DjangoModelPermissions and an object permission of one's own
        guarded = ModelViewSet(DrfSample; serializer = S, permissions = [DjangoModelPermissions(), DrfOwnNotes()])
        api2 = API(title = "Guarded")
        add_viewset!(api2, "samples", guarded; basename = "samples")
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api2))]) do
            u = create_user("drf_plain"; password = "pw12345")
            c = Client(); force_login!(c, get(User; id = u.id))
            @test get(c, "/api/samples").status == 200                                        # (reading needs no permission)
            r = jpost(c, "/api/samples", Dict("name" => "g1", "plate" => p1.id))
            @test r.status == 403 && drf_json(r)["detail"] == "You do not have permission to perform this action."
            add!(u.user_permissions, get(Permission; codename = "add_drfsample"), get(Permission; codename = "change_drfsample"))
            c = Client(); force_login!(c, get(User; id = u.id))
            @test jpost(c, "/api/samples", Dict("name" => "g1", "plate" => p1.id)).status == 201
            mine = create(DrfSample; name = "mine", plate = p1, note = "drf_plain")
            theirs = create(DrfSample; name = "theirs", plate = p1, note = "someone")
            @test jpatch(c, "/api/samples/$(mine.id)", Dict("volume" => "1")).status == 200
            @test jpatch(c, "/api/samples/$(theirs.id)", Dict("volume" => "1")).status == 403
        end
        # an API with its own authentication: not logged in is 401
        api3 = API(title = "Keys"; auth = api_key_auth(k -> k == "sekret" ? root_user() : nothing))
        add_viewset!(api3, "samples", ModelViewSet(DrfSample; basename = "samples", serializer = S, permissions = [IsAuthenticated()],
                                                   pagination = LimitOffsetPagination(default_limit = 1)))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api3))]) do
            @test get(Client(), "/api/samples").status == 401
            r = get(Client(), "/api/samples?limit=1&offset=1"; headers = Dict("X-API-Key" => "sekret"))
            pg = drf_json(r)
            @test r.status == 200 && length(pg["results"]) == 1 && occursin("offset=2", pg["next"]) && pg["previous"] == "http://testserver/api/samples?limit=1"
        end
    end
end

"A throttle of one's own: only requests with a header get through."
struct DrfNeedsHeader <: BaseThrottle end
JuangoREST.throttle_wait(::DrfNeedsHeader, req, view) = Juango.header(req, "x-pass", nothing) === nothing ? 7 : nothing

@testset "REST framework: filters, throttles, cursor pagination, exceptions, parsers" begin
    port_block() do
        pa = create(DrfPlate; name = "Alpha", slug = "fa"); pb = create(DrfPlate; name = "Beta", slug = "fb")
        for (n, p, v, note) in (("s1", pa, "3", "red apple"), ("s2", pa, "1", "green pear"), ("s3", pb, "2", "red cherry"), ("s4", pb, "5", "yellow"))
            create(DrfSample; name = n, plate = p, volume = Decimal(v), note = note)
        end
        S = ModelSerializer(DrfSample; fields = [:id, :name, :volume, :plate, :note])
        vs = ModelViewSet(DrfSample; serializer = S, search_fields = [:note, "plate__name", "=name"],
                          ordering_fields = [:name, :volume], ordering = "-name", filterset_fields = [:plate])
        action!(vs, "boom") do req
            throw(APIException(409, "Busy."; headers = ["X-Why" => "busy"]))
        end
        action!(vs, "check"; methods = ["POST"]) do req
            ser = S(; data = JuangoREST.drf_body(req, S), request = req)
            is_valid(ser; raise_exception = true)
            Dict("ok" => true)
        end
        action!(vs, "gated"; throttles = [DrfNeedsHeader()]) do req
            Dict("ok" => true)
        end
        thr = ModelViewSet(DrfSample; serializer = S, actions = [:list],
                           throttles = [AnonRateThrottle("2/min"), UserRateThrottle("3/min")])
        cur = ModelViewSet(DrfSample; serializer = S, actions = [:list], pagination = CursorPagination(page_size = 2, ordering = "-volume"))
        curid = ModelViewSet(DrfSample; serializer = S, actions = [:list], pagination = CursorPagination(page_size = 3, ordering = "id"))
        # filter_backends = []: no backends at all, not search, ordering or filterset (#590)
        nofilt = ModelViewSet(DrfSample; serializer = S, actions = [:list], search_fields = [:note], ordering_fields = [:name],
                              ordering = "-name", filterset_fields = [:plate], filter_backends = [], queryset = order_by(objects(DrfSample), "name"))
        api = API(title = "Filters")
        add_viewset!(api, "nofilt", nofilt; basename = "nofilt")
        add_viewset!(api, "samples", vs; basename = "samples"); add_viewset!(api, "thr", thr; basename = "thr"); add_viewset!(api, "cur", cur; basename = "cur"); add_viewset!(api, "curid", curid; basename = "curid")
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            c = Client()
            names(u) = [d["name"] for d in drf_json(get(c, u))]
            @test names("/api/nofilt?search=red&ordering=-name&plate=$(pa.id)") == ["s1", "s2", "s3", "s4"]
            @test !occursin("search", Juango.JSON.json(JuangoREST.openapi_schema(api)["paths"]["/nofilt"]))
            # SearchFilter: every term matches some field; "=" exact
            @test sort(names("/api/samples?search=red")) == ["s1", "s3"]
            @test names("/api/samples?search=red+alpha") == ["s1"]
            @test sort(names("/api/samples?search=beta")) == ["s3", "s4"]
            @test names("/api/samples?search=s2") == ["s2"] && isempty(names("/api/samples?search=s"))
            # OrderingFilter: the default, a chosen field, several, and fields not allowed ignored
            @test names("/api/samples") == ["s4", "s3", "s2", "s1"]
            @test names("/api/samples?ordering=volume") == ["s2", "s3", "s1", "s4"]
            @test names("/api/samples?ordering=-volume,name") == ["s4", "s1", "s3", "s2"]
            @test names("/api/samples?ordering=note") == ["s4", "s3", "s2", "s1"]
            # DjangoFilterBackend: exact matches, and a bad value is 400
            @test names("/api/samples?plate=$(pa.id)&ordering=name") == ["s1", "s2"]
            r = get(c, "/api/samples?plate=999999")
            @test r.status == 400 && haskey(drf_json(r), "plate")
            # the filters narrow the object routes too
            s1 = get(DrfSample; name = "s1")
            @test get(c, "/api/samples/$(s1.id)?plate=$(pb.id)").status == 404
            @test get(c, "/api/samples/$(s1.id)?plate=$(pa.id)").status == 200
            # exceptions: APIException with its headers, a ValidationError as 400, a parse error, an unsupported type
            r = get(c, "/api/samples/boom")
            @test r.status == 409 && drf_json(r) == Dict("detail" => "Busy.") && getheader(r, "X-Why") == "busy"
            r = jpost(c, "/api/samples/check", Dict("name" => "x"))
            @test r.status == 400 && drf_json(r)["plate"] == ["This field is required."]
            r = post(c, "/api/samples", "{nope"; content_type = "application/json")
            @test r.status == 400 && startswith(drf_json(r)["detail"], "JSON parse error - ")      # (DRF's ParseError)
            r = post(c, "/api/samples", "name=x"; content_type = "text/plain")
            @test r.status == 415 && drf_json(r)["detail"] == "Unsupported media type \"text/plain\" in request."
            # a form body (FormParser) creates as JSON does
            r = post(c, "/api/samples", Dict("name" => "s5", "plate" => string(pb.id), "volume" => "4.5"))
            @test r.status == 201 && drf_json(r)["volume"] == "4.50" && drf_json(r)["plate"] == pb.id
            delete!(get(DrfSample; name = "s5"))
            # throttles: anonymous by address (behind one proxy: the address it saw), users by id; Retry-After; one of one's own
            override_settings(NUM_PROXIES = 1) do
                h = Dict("X-Forwarded-For" => "10.9.$(rand(1:250)).$(rand(1:250))")
                @test get(c, "/api/thr"; headers = h).status == 200 && get(c, "/api/thr"; headers = h).status == 200
                r = get(c, "/api/thr"; headers = h)
                @test r.status == 429 && parse(Int, getheader(r, "Retry-After")) in 59:60 &&
                      occursin(r"^Request was throttled. Expected available in \d+ seconds.$", drf_json(r)["detail"])
                # (#387) the client's own entries to the left of the proxy's don't make it someone else
                @test get(c, "/api/thr"; headers = Dict("X-Forwarded-For" => "1.2.3.4, " * h["X-Forwarded-For"])).status == 429
                u = create_user("drf_thr_$(rand(1000:9999))"; password = "pw12345")
                cu = Client(); force_login!(cu, get(User; id = u.id))
                @test [get(cu, "/api/thr"; headers = h).status for _ in 1:4] == [200, 200, 200, 429]
            end
            r = get(c, "/api/samples/gated")
            @test r.status == 429 && getheader(r, "Retry-After") == "7" && drf_json(r)["detail"] == "Request was throttled. Expected available in 7 seconds."
            @test get(c, "/api/samples/gated"; headers = Dict("X-Pass" => "1")).status == 200
            # CursorPagination: no count, next and previous cursors, and pages that stay put
            p1 = drf_json(get(c, "/api/cur"))
            @test !haskey(p1, "count") && [d["name"] for d in p1["results"]] == ["s4", "s1"] && p1["previous"] === nothing
            nxt = p1["next"]
            @test startswith(nxt, "http://testserver/api/cur?cursor=")
            create(DrfSample; name = "s9", plate = pa, volume = dec"9")                    # (added before the page we're on)
            p2 = drf_json(get(c, replace(nxt, "http://testserver" => "")))
            @test [d["name"] for d in p2["results"]] == ["s3", "s2"] && p2["next"] === nothing && p2["previous"] !== nothing
            back = drf_json(get(c, replace(p2["previous"], "http://testserver" => "")))
            @test [d["name"] for d in back["results"]] == ["s4", "s1"] && back["previous"] !== nothing && back["next"] !== nothing
            @test get(c, "/api/cur?cursor=bogus").status == 404 && drf_json(get(c, "/api/cur?cursor=bogus"))["detail"] == "Invalid cursor"
            q1 = drf_json(get(c, "/api/curid"))
            @test [d["name"] for d in q1["results"]] == ["s1", "s2", "s3"]
            q2 = drf_json(get(c, replace(q1["next"], "http://testserver" => "")))
            @test [d["name"] for d in q2["results"]] == ["s4", "s9"] && q2["next"] === nothing
        end
        # force_authenticate!: the API's own authentication is skipped
        api2 = API(title = "Keys"; auth = api_key_auth(k -> nothing))
        add_viewset!(api2, "samples", ModelViewSet(DrfSample; basename = "samples", serializer = S, permissions = [IsAdminUser()], actions = [:list]))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api2))]) do
            c = Client()
            @test get(c, "/api/samples").status == 401
            force_authenticate!(c, root_user())
            @test get(c, "/api/samples").status == 200
            force_authenticate!(c, nothing)
            @test get(c, "/api/samples").status == 401
        end
        # force_authenticate! with a token (DRF's test_force_authenticate_with_token / _with_user_and_token, #590)
        api3 = API(title = "Tokens"; auth = api_key_auth(k -> nothing))
        add_viewset!(api3, "who", ModelViewSet(DrfSample; basename = "who", serializer = S, actions = [:list], permissions = [IsAuthenticated()],
            list = req -> Dict("token" => string(something(request_auth(req), "")),
                               "user" => req.user isa Juango.AbstractBaseUser ? req.user.username : "")))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api3))]) do
            c = Client()
            force_authenticate!(c; token = "xyz")
            d = drf_json(get(c, "/api/who"))
            @test d["token"] == "xyz" && d["user"] == ""
            force_authenticate!(c, root_user(); token = "xyz")
            d = drf_json(get(c, "/api/who"))
            @test d["token"] == "xyz" && d["user"] == root_user().username
            force_authenticate!(c, root_user())
            d = drf_json(get(c, "/api/who"))
            @test d["token"] == "" && d["user"] == root_user().username
            force_authenticate!(c, nothing)
            @test get(c, "/api/who").status == 401
        end
    end
end

@testset "REST framework: token authentication (authtoken)" begin
    old_apps = settings.INSTALLED_APPS
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juangorest.authtoken"]))
    try
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "authtoken", dry_run = true, verbose = false))     # (the migrations match the models, Juango #469)
        u = create_user("drf_tok"; password = "tok-pass-1")
        S = ModelSerializer(DrfPlate; fields = [:id, :name])
        api = API(title = "Tokens"; auth = token_auth)
        add_viewset!(api, "plates", ReadOnlyModelViewSet(DrfPlate; basename = "plates", serializer = S, permissions = [IsAuthenticated()]))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("api-token-auth/", obtain_auth_token)]) do
            c = Client(; enforce_csrf = true)
            r = jpost(c, "/api-token-auth/", Dict("username" => "drf_tok", "password" => "wrong"))
            @test r.status == 400 && drf_json(r)["non_field_errors"] == ["Unable to log in with provided credentials."]
            r = jpost(c, "/api-token-auth/", Dict("username" => "drf_tok"))
            @test r.status == 400 && drf_json(r)["password"] == ["This field is required."]
            r = post(c, "/api-token-auth/", Dict("username" => "drf_tok", "password" => "tok-pass-1"))     # (a form, CSRF-exempt)
            @test r.status == 200
            key = drf_json(r)["token"]
            @test occursin(r"^[0-9a-f]{40}$", key) && get_or_create_token(get(User; id = u.id)).key == key
            @test drf_json(jpost(c, "/api-token-auth/", Dict("username" => "drf_tok", "password" => "tok-pass-1")))["token"] == key
            # (its POST is sensitive: a non-DEBUG error report leaves the password out; built, so no source excerpt holds it)
            pw = join(["tok", "secret", "9"], "-")
            req = Juango.post(Juango.RequestFactory(), "/api-token-auth/", Dict{String,Any}("username" => "drf_tok", "password" => pw))
            obtain_auth_token(req)
            override_settings(DEBUG = false) do
                report = Juango.get_traceback_text(Juango.ExceptionReporter(req, ErrorException("boom"), backtrace(); is_email = true))
                @test occursin("password", report)    # (the name, its value masked)
                @test !occursin(pw, report)
            end
            @test get(c, "/api/plates").status == 401
            @test get(c, "/api/plates"; headers = Dict("Authorization" => "Token $key")).status == 200
            @test get(c, "/api/plates"; headers = Dict("Authorization" => "Token nope")).status == 401
            @test get(c, "/api/plates"; headers = Dict("Authorization" => "Bearer $key")).status == 401
            api_b = API(title = "Bearer"; auth = token_auth("Bearer"))
            add_viewset!(api_b, "plates", ReadOnlyModelViewSet(DrfPlate; basename = "plates", serializer = S))
            override_settings(ROOT_URLCONF = [path("b/", api_urls(api_b))]) do
                @test get(c, "/b/plates"; headers = Dict("Authorization" => "Bearer $key")).status == 200
            end
            uu = get(User; id = u.id); uu.is_active = false; save!(uu)
            @test get(c, "/api/plates"; headers = Dict("Authorization" => "Token $key")).status == 401
            # manage.jl drf_create_token, and --reset
            io = IOBuffer(); call_command("drf_create_token", "drf_tok"; stdout = io)
            @test occursin("Generated token $key for user drf_tok", String(take!(io)))
            call_command("drf_create_token", "drf_tok", "--reset"; stdout = io)
            out = String(take!(io))
            @test occursin("Generated token", out) && !occursin(key, out) && count(objects(AuthToken)) == 1
            @test_throws CommandError call_command("drf_create_token", "nobody_here")
        end
    finally
        delete!(objects(AuthToken))
        configure!(INSTALLED_APPS = old_apps)
    end
end

@testset "REST framework: versioning, renderers, browsable API, OPTIONS" begin
    port_block() do
        p = create(DrfPlate; name = "VR Plate", slug = "vrp")
        S = ModelSerializer(DrfSample; fields = [:id, :name, :volume, :plate, :note])
        vs = ModelViewSet(DrfSample; serializer = S, permissions = [IsAuthenticatedOrReadOnly()])
        action!(vs, "ver") do req
            Dict("version" => api_version(req))
        end
        # URLPathVersioning
        apiu = API(title = "V"; versioning = URLPathVersioning(allowed = ["v1", "v2"]))
        add_viewset!(apiu, "samples", vs; basename = "samples")
        # AcceptHeaderVersioning and QueryParameterVersioning
        apia = API(title = "A"; versioning = AcceptHeaderVersioning(allowed = ["1.0", "2.0"], default = "1.0"))
        add_viewset!(apia, "samples", vs; basename = "samples")
        apiq = API(title = "Q"; versioning = QueryParameterVersioning(allowed = ["1", "2"]))
        add_viewset!(apiq, "samples", vs; basename = "samples")
        csv = APIRenderer("text/csv", "csv", (data, req) -> join([d["name"] for d in data], "\n"))
        apib = API(title = "Lab API"; renderers = [JSONRenderer(), BrowsableAPIRenderer(), csv])
        add_viewset!(apib, "samples", vs; basename = "samples")
        s = create(DrfSample; name = "vr1", plate = p, note = "http://example.com/x")
        override_settings(ROOT_URLCONF = [path("u/<str:version>/", api_urls(apiu)), path("a/", api_urls(apia)),
                                          path("q/", api_urls(apiq)), path("b/", api_urls(apib))]) do
            c = Client()
            @test drf_json(get(c, "/u/v2/samples/ver")) == Dict("version" => "v2")
            r = get(c, "/u/v3/samples/ver")
            @test r.status == 404 && drf_json(r)["detail"] == "Invalid version in URL path."
            @test get(c, "/u/v1/samples").status == 200 && get(c, "/u/v1/samples/$(s.id)").status == 200
            @test haskey(drf_json(get(c, "/u/v1/")), "samples")
            @test drf_json(get(c, "/a/samples/ver"))["version"] == "1.0"
            @test drf_json(get(c, "/a/samples/ver"; headers = Dict("Accept" => "application/json; version=2.0")))["version"] == "2.0"
            r = get(c, "/a/samples/ver"; headers = Dict("Accept" => "application/json; version=9"))
            @test r.status == 406 && drf_json(r)["detail"] == "Invalid version in \"Accept\" header."
            @test drf_json(get(c, "/q/samples/ver?version=2"))["version"] == "2" && drf_json(get(c, "/q/samples/ver"))["version"] === nothing
            @test get(c, "/q/samples/ver?version=7").status == 404
            # renderers: JSON by default, the browsable page for browsers, ?format=, 406 and 404
            r = get(c, "/b/samples")
            @test startswith(getheader(r, "Content-Type"), "application/json") && occursin("Accept", getheader(r, "Vary"))
            browser = Dict("Accept" => "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
            r = get(c, "/b/samples"; headers = browser)
            h = text(r)
            @test r.status == 200 && startswith(getheader(r, "Content-Type"), "text/html")
            @test occursin("Sample List</h1>", h)
            @test occursin("HTTP 200 OK", h) && occursin("<b>Allow:</b> GET, POST, HEAD, OPTIONS", h) && occursin("&quot;vr1&quot;", h)
            @test occursin("<a href=\"http://example.com/x\">http://example.com/x</a>", h)
            # (no forms for methods the user may not use: DRF's show_form_for_method, #543)
            @test !occursin("name=\"_method\"", h)
            force_login!(c, root_user())
            h = text(get(c, "/b/samples"; headers = browser))
            @test occursin("name=\"_method\" value=\"POST\"", h) && !occursin("value=\"DELETE\"", h)
            hd = text(get(c, "/b/samples/$(s.id)"; headers = browser))
            @test occursin("value=\"PUT\"", hd) && occursin("value=\"PATCH\"", hd) && occursin("value=\"DELETE\"", hd) && occursin("Instance</h1>", hd)
            logout!(c)
            @test occursin("Api Root</h1>", text(get(c, "/b/"; headers = browser)))
            @test startswith(getheader(get(c, "/b/samples?format=json"; headers = browser), "Content-Type"), "application/json")
            r = get(c, "/b/samples?format=csv")
            @test startswith(getheader(r, "Content-Type"), "text/csv") && text(r) == "vr1"
            @test get(c, "/b/samples?format=xml").status == 404
            r = get(c, "/b/samples"; headers = Dict("Accept" => "application/xml"))
            @test r.status == 406 && drf_json(r)["detail"] == "Could not satisfy the request Accept header."
            # a JSON-only API refuses an Accept header it can't satisfy, as DRF's (#543)
            @test get(c, "/q/samples"; headers = Dict("Accept" => "application/xml")).status == 406
            @test get(c, "/q/samples"; headers = Dict("Accept" => "application/xml, */*;q=0.1")).status == 200
            # the browsable API's forms: _method, _content and _content_type
            force_login!(c, root_user())
            r = post(c, "/b/samples/$(s.id)", Dict("_method" => "PATCH", "_content_type" => "application/json", "_content" => "{\"note\": \"edited\"}");
                     headers = browser)
            @test r.status == 200 && startswith(getheader(r, "Content-Type"), "text/html") && get(DrfSample; id = s.id).note == "edited"
            r = post(c, "/b/samples", Dict("_content_type" => "application/json", "_content" => "{\"name\": \"vr2\", \"plate\": $(p.id)}"))
            @test r.status == 201 && drf_json(r)["name"] == "vr2"
            # OPTIONS: DRF's metadata, with the actions the user may take
            r = options(c, "/b/samples")
            m = drf_json(r)
            @test r.status == 200 && getheader(r, "Allow") == "GET, POST, HEAD, OPTIONS" && occursin("List", m["name"])
            @test m["renders"] == ["application/json", "text/html", "text/csv"] && "multipart/form-data" in m["parses"]
            post_ = m["actions"]["POST"]
            @test post_["name"]["type"] == "string" && post_["name"]["required"] == true && post_["name"]["max_length"] == 10
            @test post_["id"]["read_only"] == true && post_["volume"]["type"] == "decimal" && post_["volume"]["required"] == false
            @test post_["plate"]["type"] == "field" && post_["plate"]["required"] == true && post_["note"]["required"] == false
            @test haskey(drf_json(options(c, "/b/samples/$(s.id)"))["actions"], "PUT")
            m = drf_json(options(Client(), "/b/samples"))                  # (not logged in: no POST for them)
            @test !haskey(m, "actions")
            r = delete(c, "/b/samples/ver")
            @test r.status == 405 && occursin("OPTIONS", getheader(r, "Allow"))
        end
    end
end

# --- authentication (#476): DRF's authentication classes (tests/authentication/test_authentication.py) ---------

"A scheme of one's own that always fails, with no WWW-Authenticate header (DRF's IncorrectCredentialsAuth)."
struct DrfBadCredentials <: BaseAuthentication end
JuangoREST.authenticate_request(::DrfBadCredentials, req) = throw(AuthenticationFailed("Bad credentials"))
"A permission that always says no, with its own message (DRF's DummyPermission)."
struct DrfDummyPermission <: BasePermission end
JuangoREST.has_permission(::DrfDummyPermission, req, view) = false
JuangoREST.permission_message(::DrfDummyPermission) = "Dummy permission message"
drf_basic(u, p) = "Basic " * Juango.Base64.base64encode("$u:$p")

@testset "REST framework: authentication schemes (#476)" begin
    old_apps = settings.INSTALLED_APPS
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juangorest.authtoken"]))
    try
        migrate(verbose = false)
        port_block() do
            u = create_user("drf_john"; password = "password")
            tok = create(AuthToken; key = "abcd1234", user = u)
            p = create(DrfPlate; name = "Auth Plate", slug = "authp")
            S = ModelSerializer(DrfPlate; fields = [:id, :name, :slug])
            # a token API: anonymous requests are anonymous, and the permissions decide (DRF's "How authentication is determined")
            api = API(title = "Tokens"; auth = token_auth)
            ro = ModelViewSet(DrfPlate; serializer = S, permissions = [IsAuthenticatedOrReadOnly()])
            action!(ro, "whoami") do req
                Dict("user" => string(req.user.username), "auth" => request_auth(req) isa AuthToken ? request_auth(req).key : nothing)
            end
            add_viewset!(api, "plates", ro; basename = "plates")
            add_viewset!(api, "open", ReadOnlyModelViewSet(DrfPlate; basename = "open", serializer = S, permissions = [AllowAny()]))
            add_viewset!(api, "anonread", ModelViewSet(DrfPlate; basename = "anonread", serializer = S, permissions = [DjangoModelPermissionsOrAnonReadOnly()]))
            add_viewset!(api, "sess", ModelViewSet(DrfPlate; basename = "sess", serializer = S, permissions = [IsAuthenticated()],
                                                   authentication = [SessionAuthentication()]))
            add_viewset!(api, "badcreds", ReadOnlyModelViewSet(DrfPlate; basename = "badcreds", serializer = S, permissions = [], authentication = [DrfBadCredentials()]))
            add_viewset!(api, "noauth", ReadOnlyModelViewSet(DrfPlate; basename = "noauth", serializer = S, permissions = [DrfDummyPermission()], authentication = []))
            get(api, "/typed") do req
                Dict("who" => string(req.user.username))
            end
            basic = API(title = "Basic"; auth = [BasicAuthentication(), TokenAuthentication()])
            add_viewset!(basic, "plates", ModelViewSet(DrfPlate; basename = "plates", serializer = S, permissions = [IsAuthenticated()]))
            dflt = API(title = "Default")          # (DRF's default: SessionAuthentication, then BasicAuthentication)
            add_viewset!(dflt, "plates", ModelViewSet(DrfPlate; basename = "plates", serializer = S, permissions = [IsAuthenticated()]))
            override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("basic/", api_urls(basic)), path("dflt/", api_urls(dflt))]) do
                c = Client(; enforce_csrf = true)
                tokh(k) = Dict("Authorization" => "Token " * k)
                # anonymous reads: IsAuthenticatedOrReadOnly, AllowAny and DjangoModelPermissionsOrAnonReadOnly let them in
                @test get(c, "/api/plates").status == 200
                @test get(c, "/api/plates/$(p.id)").status == 200
                @test get(c, "/api/open").status == 200 && get(c, "/api/anonread").status == 200
                # anonymous writes: NotAuthenticated, 401 with the first scheme's WWW-Authenticate
                r = jpost(c, "/api/plates", Dict("name" => "x", "slug" => "x"))
                @test r.status == 401 && drf_json(r)["detail"] == "Authentication credentials were not provided."
                @test getheader(r, "WWW-Authenticate") == "Token"
                # good credentials: req.user is the token's user, request_auth(req) the token (DRF's request.user, request.auth)
                r = jpost(c, "/api/plates", Dict("name" => "tk", "slug" => "tk"); headers = tokh("abcd1234"))
                @test r.status == 201                                           # (no CSRF check: not the session's)
                w = drf_json(get(c, "/api/plates/whoami"; headers = tokh("abcd1234")))
                @test w["user"] == "drf_john" && w["auth"] == "abcd1234"
                @test drf_json(get(c, "/api/plates/whoami"))["auth"] === nothing
                # bad credentials fail even where no permission is needed (BaseTokenAuthTests)
                for (h, msg) in (("Token wxyz6789", "Invalid token."), ("Token ", "Invalid token header. No credentials provided."),
                                 ("Token foo bar", "Invalid token header. Token string should not contain spaces."),
                                 ("Token abcd1234¸", "Invalid token header. Token string should not contain invalid characters."))
                    r = get(c, "/api/open"; headers = Dict("Authorization" => h))
                    @test r.status == 401 && drf_json(r)["detail"] == msg && getheader(r, "WWW-Authenticate") == "Token"
                end
                @test get(c, "/api/open"; headers = Dict("Authorization" => "Bearer abcd1234")).status == 200     # (another keyword: not ours)
                v = create_user("drf_foo"; password = "baz"); v.is_active = false; save!(v)
                create(AuthToken; key = "foobar_token", user = v)
                r = get(c, "/api/open"; headers = tokh("foobar_token"))
                @test r.status == 401 && drf_json(r)["detail"] == "User inactive or deleted."
                # a viewset's own schemes: the session alone, no header, so 403; a logged-in session is used, CSRF checked
                r = jpost(c, "/api/sess", Dict("name" => "s", "slug" => "s"))
                @test r.status == 403 && drf_json(r)["detail"] == "Authentication credentials were not provided."
                @test getheader(r, "WWW-Authenticate") === nothing
                cs = Client(; enforce_csrf = true); force_login!(cs, get(User; id = u.id))
                @test get(cs, "/api/sess").status == 200
                r = jpost(cs, "/api/sess", Dict("name" => "s", "slug" => "s"))
                @test r.status == 403 && startswith(drf_json(r)["detail"], "CSRF Failed")
                ns = Client(); force_login!(ns, get(User; id = u.id))
                @test jpost(ns, "/api/sess", Dict("name" => "s", "slug" => "s")).status == 201
                # ...but the token API's own routes don't know the session (only its schemes authenticate)
                @test jpost(ns, "/api/plates", Dict("name" => "s2", "slug" => "s2")).status == 401
                # a failing scheme without a header: 403 with its message, permissions or not (IncorrectCredentialsTests)
                r = get(c, "/api/badcreds")
                @test r.status == 403 && drf_json(r) == Dict("detail" => "Bad credentials")
                # no schemes at all: the permission's own message (NoAuthenticationClassesTests)
                r = get(c, "/api/noauth")
                @test r.status == 403 && drf_json(r) == Dict("detail" => "Dummy permission message")
                # a typed route (django-ninja's way) still needs the credentials: 401
                @test get(c, "/api/typed").status == 401
                r = get(c, "/api/typed"; headers = tokh("nope"))
                @test r.status == 401 && drf_json(r)["detail"] == "Invalid token."
                @test drf_json(get(c, "/api/typed"; headers = tokh("abcd1234")))["who"] == "drf_john"
                # several schemes in order (BasicAuthTests): Basic first, so its header on a 401
                r = jpost(c, "/basic/plates", Dict("name" => "b", "slug" => "b"))
                @test r.status == 401 && getheader(r, "WWW-Authenticate") == "Basic realm=\"api\""
                @test jpost(c, "/basic/plates", Dict("name" => "b1", "slug" => "b1"); headers = Dict("Authorization" => drf_basic("drf_john", "password"))).status == 201
                @test post(c, "/basic/plates", Dict("name" => "b2", "slug" => "b2"); headers = Dict("Authorization" => drf_basic("drf_john", "password"))).status == 201
                @test jpost(c, "/basic/plates", Dict("name" => "b3", "slug" => "b3"); headers = tokh("abcd1234")).status == 201
                for (h, msg) in ((drf_basic("drf_john", "wrong"), "Invalid username/password."),
                                 ("Basic " * Juango.Base64.base64encode("drf_john"), "Invalid basic header. Credentials not correctly base64 encoded."),
                                 ("Basic =a=", "Invalid basic header. Credentials not correctly base64 encoded."),
                                 ("Basic ", "Invalid basic header. No credentials provided."),
                                 ("Basic foo bar", "Invalid basic header. Credentials string should not contain spaces."),
                                 (drf_basic("drf_foo", "baz"), "Invalid username/password."))
                    r = jpost(c, "/basic/plates", Dict("name" => "bx", "slug" => "bx"); headers = Dict("Authorization" => h))
                    @test r.status == 401 && drf_json(r)["detail"] == msg
                end
                create_user("walterwhité"; password = "pässwörd")
                @test get(c, "/basic/plates"; headers = Dict("Authorization" => drf_basic("walterwhité", "pässwörd"))).status == 200
                # the default schemes: the session (no header: 403), then Basic
                r = get(c, "/dflt/plates")
                @test r.status == 403 && getheader(r, "WWW-Authenticate") === nothing
                @test get(c, "/dflt/plates"; headers = Dict("Authorization" => drf_basic("drf_john", "password"))).status == 200
                @test get(cs, "/dflt/plates").status == 200
                # OPTIONS sees the token's user too
                @test haskey(drf_json(options(c, "/api/plates"; headers = tokh("abcd1234"))), "actions")
                @test !haskey(drf_json(options(c, "/api/plates")), "actions")
            end
        end
    finally
        delete!(objects(AuthToken))
        configure!(INSTALLED_APPS = old_apps)
    end
end

# --- files (#477): DRF's FileField and ImageField (tests/test_fields.py TestFileField, TestValidImageField) ----

const DRF_PNG = vcat(UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13], Vector{UInt8}("IHDR"),
                     UInt8[0, 0, 0, 3, 0, 0, 0, 2, 8, 6, 0, 0, 0], zeros(UInt8, 8))

@testset "REST framework: file and image fields (#477)" begin
    media = mktempdir()
    old_media = settings.MEDIA_ROOT
    configure!(MEDIA_ROOT = media)
    try
        port_block() do
            S = ModelSerializer(DrfDoc; fields = [:id, :title, :attachment, :picture, :pic_w, :pic_h])
            # the upload is stored, an image's size fields filled in
            ser = S(data = Dict("title" => "t1", "attachment" => UploadedFile("notes.txt", "hello"), "picture" => UploadedFile("p.png", DRF_PNG)))
            @test is_valid(ser)
            d = save!(ser)
            d = get(DrfDoc; id = d.id)
            @test startswith(d.attachment.name, "drfdocs/notes") && String(read(d.attachment)) == "hello"
            @test startswith(d.picture.name, "drfpics/p") && d.pic_w == 3 && d.pic_h == 2
            # shown as its URL (UPLOADED_FILES_USE_URL), absolute with a request; no file is null
            @test S(d).data["attachment"] == "/media/" * d.attachment.name
            plain = save!(S(data = Dict("title" => "t2", "attachment" => UploadedFile("a.txt", "a"))) |> (b -> (@test is_valid(b); b)))
            @test S(plain).data["picture"] === nothing
            @test ModelSerializer(DrfDoc; fields = [:attachment], use_url = false)(d).data["attachment"] == d.attachment.name
            override_settings(UPLOADED_FILES_USE_URL = false) do
                @test S(d).data["attachment"] == d.attachment.name
            end
            # DRF's messages
            bad(x; k = "attachment") = (b = S(data = Dict("title" => "t", "attachment" => UploadedFile("ok.txt", "x"), k => x)); is_valid(b) ? nothing : b.errors[k])
            @test bad("invalid") == ["The submitted data was not a file. Check the encoding type on the form."]
            @test bad(UploadedFile("example.txt", "")) == ["The submitted file is empty."]
            @test bad(UploadedFile("", "data")) == ["No filename could be determined."]
            @test bad(UploadedFile("x"^100, "data")) == ["Ensure this filename has at most 30 characters (it has 100)."]
            @test bad(UploadedFile("badimage.png", "not an image"); k = "picture") ==
                  ["Upload a valid image. The file you uploaded was either not an image or a corrupted image."]
            b = S(data = Dict("title" => "t"))
            @test !is_valid(b) && b.errors["attachment"] == ["No file was submitted."]
            # a partial update leaves the file alone; a new upload replaces it
            b = S(d; data = Dict("title" => "t1b"), partial = true)
            @test is_valid(b) && save!(b).attachment.name == d.attachment.name
            b = S(d; data = Dict("attachment" => UploadedFile("new.txt", "new")), partial = true)
            @test is_valid(b)
            save!(b)
            @test String(read(get(DrfDoc; id = d.id).attachment)) == "new"
            # through a viewset: multipart in, absolute URLs out
            api = API(title = "Docs")
            add_viewset!(api, "docs", ModelViewSet(DrfDoc; basename = "docs", serializer = S))
            override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
                c = Client()
                r = post(c, "/api/docs", Dict("title" => "up", "attachment" => UploadedFile("up.txt", "uploaded"), "picture" => ""))
                @test r.status == 201
                j = drf_json(r)
                o = get(DrfDoc; id = j["id"])
                @test String(read(o.attachment)) == "uploaded" && j["attachment"] == "http://testserver/media/" * o.attachment.name
                @test j["picture"] === nothing && isempty(o.picture)
                @test drf_json(get(c, "/api/docs/$(o.id)"))["attachment"] == "http://testserver/media/" * o.attachment.name
                r = jpost(c, "/api/docs", Dict("title" => "js", "attachment" => "evil.txt"))
                @test r.status == 400 && drf_json(r)["attachment"] == ["The submitted data was not a file. Check the encoding type on the form."]
            end
        end
    finally
        configure!(MEDIA_ROOT = old_media)
    end
end

# --- related fields' queryset (#478): DRF's `queryset` argument (tests/test_relations.py) ----------------------

@testset "REST framework: related fields' queryset (#478)" begin
    port_block() do
        mine = create(DrfPlate; name = "qs-mine", slug = "qs-mine")
        theirs = create(DrfPlate; name = "qs-theirs", slug = "qs-theirs")
        red = create(DrfTag; label = "red")
        blue = create(DrfTag; label = "blue")
        # without a queryset any row may be linked
        S0 = ModelSerializer(DrfSample; fields = [:name, :plate])
        @test is_valid(S0(data = Dict("name" => "a", "plate" => theirs.id)))
        # a fixed queryset (PrimaryKeyRelatedField(queryset=...)), by pk and by slug, and for many-to-many
        S = ModelSerializer(DrfSample; fields = [:name, :plate, :tags],
                            querysets = (; plate = filter(DrfPlate; name__startswith = "qs-mine"), tags = filter(DrfTag; label = "red")))
        b = S(data = Dict("name" => "a", "plate" => theirs.id, "tags" => [red.id, blue.id]))
        @test !is_valid(b) && b.errors["plate"] == ["Invalid pk \"$(theirs.id)\" - object does not exist."]
        @test b.errors["tags"] == ["Invalid pk \"$(blue.id)\" - object does not exist."]
        b = S(data = Dict("name" => "a", "plate" => mine.id, "tags" => [red.id]))
        @test is_valid(b) && save!(b).plate_id == mine.id
        SS = ModelSerializer(DrfSample; fields = [:name, :plate], related = (; plate = :slug), querysets = (; plate = filter(DrfPlate; slug = "qs-mine")))
        b = SS(data = Dict("name" => "b", "plate" => "qs-theirs"))
        @test !is_valid(b) && b.errors["plate"] == ["Object with slug=qs-theirs does not exist."]
        @test is_valid(SS(data = Dict("name" => "b", "plate" => "qs-mine")))
        # per request (DRF's get_queryset with the request in the context)
        SR = ModelSerializer(DrfSample; fields = [:name, :plate],
                             querysets = (; plate = req -> filter(DrfPlate; name = req === nothing ? "" : "qs-" * get(req.GET, "who", ""))))
        rq = Juango.Request("GET", "/?who=theirs")
        @test is_valid(SR(data = Dict("name" => "c", "plate" => theirs.id); request = rq))
        @test !is_valid(SR(data = Dict("name" => "c", "plate" => mine.id); request = rq))
        @test !is_valid(SR(data = Dict("name" => "c", "plate" => mine.id)))
        @test_throws ArgumentError ModelSerializer(DrfSample; fields = [:name], querysets = (; name = objects(DrfPlate)))
        # through a viewset
        api = API(title = "QS")
        add_viewset!(api, "samples", ModelViewSet(DrfSample; basename = "samples", serializer = SR))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            r = jpost(Client(), "/api/samples?who=mine", Dict("name" => "d", "plate" => theirs.id))
            @test r.status == 400 && drf_json(r)["plate"] == ["Invalid pk \"$(theirs.id)\" - object does not exist."]
            @test jpost(Client(), "/api/samples?who=mine", Dict("name" => "d", "plate" => mine.id)).status == 201
        end
    end
end

# --- API-wide settings (#540): DRF's tests/test_settings.py, test_views.py (TestCustomExceptionHandler,
# TestCustomSettings), test_exceptions.py, and the settings' effects on viewsets, typed routes and serializers ----

"DRF's TestCustomExceptionHandler handler: 'Error!' with 400, whatever the exception."
drf540_error_handler(exc, context) = JsonResponse("Error!"; status = 400)
"DRF's OverriddenSettingsView handler: {'error': 'SyntaxError'}."
drf540_syntax_handler(exc, context) = JsonResponse(Dict("error" => "SyntaxError"); status = 400)
"A handler of one's own that starts from the default's answer and adds the status to the body (the docs' example)."
function drf540_status_handler(exc, context)
    r = exception_handler(exc, context)
    r === nothing && return nothing
    d = drf_json(r); d["status_code"] = r.status
    JsonResponse(d; status = r.status)
end

@testset "REST framework: API-wide settings, exception handler and exceptions (#540)" begin
    # TestSettings / TestSettingTypes
    @test api_setting(:PAGE_SIZE) === nothing
    override_settings(REST_FRAMEWORK = Dict("PAGE_SIZE" => 10)) do
        @test api_setting(:PAGE_SIZE) == 10                                         # (test_compatibility_with_override_settings)
    end
    @test api_setting(:PAGE_SIZE) === nothing
    override_settings(REST_FRAMEWORK = Dict("MAX_PAGINATE_BY" => 100)) do
        @test_throws Juango.ImproperlyConfigured api_setting(:PAGE_SIZE)           # (test_warning_raised_on_removed_setting)
    end
    @test_throws ArgumentError api_setting(:NOT_A_SETTING)
    override_settings(REST_FRAMEWORK = Dict("DEFAULT_THROTTLE_CLASSES" => (DrfNeedsHeader,))) do
        @test api_setting(:DEFAULT_THROTTLE_CLASSES) isa Vector                    # (test_settings_consistently_coerced_to_list)
    end
    override_settings(REST_FRAMEWORK = (DEFAULT_THROTTLE_CLASSES = (),)) do
        @test api_setting(:DEFAULT_THROTTLE_CLASSES) == Any[]
    end
    w001() = filter(m -> m.id == "rest_framework.W001", JuangoREST.rest_pagination_check())
    @test isempty(w001())                                                           # (test_pagination_settings)
    override_settings(REST_FRAMEWORK = Dict("PAGE_SIZE" => 10)) do
        @test length(w001()) == 1
        @test any(m -> m.id == "rest_framework.W001", Juango.run_checks())
    end
    override_settings(REST_FRAMEWORK = Dict("PAGE_SIZE" => 10, "DEFAULT_PAGINATION_CLASS" => PageNumberPagination)) do
        @test isempty(w001())
    end
    # the exceptions (DRF's test_exceptions.py): status, detail, code
    @test NotFound().status == 404 && NotFound().detail == "Not found." && NotFound().code == "not_found"
    @test MethodNotAllowed("PUT").detail == "Method \"PUT\" not allowed." && MethodNotAllowed("PUT").status == 405
    @test UnsupportedMediaType("text/csv").detail == "Unsupported media type \"text/csv\" in request."
    @test ParseError().detail == "Malformed request." && NotAcceptable().status == 406 && NotAuthenticated().status == 401
    @test Throttled().detail == "Request was throttled." && Throttled(1).detail == "Request was throttled. Expected available in 1 second."
    @test Throttled(2.2).detail == "Request was throttled. Expected available in 3 seconds." && Throttled(2.2).wait == 3
    @test Throttled(5; detail = "Slow down.").detail == "Slow down. Expected available in 5 seconds."
    @test AuthenticationFailed() isa APIException && APIException(409, "Busy.").status == 409 && APIException(409).code == "error"
    port_block() do
        p = create(DrfPlate; name = "Settings Plate", slug = "setp")
        for i in 1:5
            create(DrfSample; name = "z$i", plate = p, volume = Decimal(i), note = i == 3 ? "needle" : "hay")
        end
        S = ModelSerializer(DrfSample; fields = [:id, :name, :volume, :note, :created])
        PS = ModelSerializer(DrfPlate; fields = [:id, :name, :slug])
        vs = ModelViewSet(DrfSample; serializer = S, search_fields = [:note], ordering_fields = [:name])
        for (name, exc) in (("parse", ParseError()), ("notfound", NotFound()), ("gone", NotFound("Gone.")),
                            ("method", MethodNotAllowed("PUT")), ("media", UnsupportedMediaType("text/csv")),
                            ("throttled", Throttled(30)), ("denied", PermissionDenied("Members only.")), ("http404", Http404()),
                            ("plain", ErrorException("kaboom")), ("listdetail", APIException(400, ["one", "two"])))
            action!(vs, name) do req
                throw(exc)
            end
        end
        api = API(title = "Settings")
        add_viewset!(api, "samples", vs; basename = "samples")
        add_viewset!(api, "plates", ModelViewSet(DrfPlate; basename = "plates", serializer = PS))
        add_viewset!(api, "nopage", ModelViewSet(DrfSample; basename = "nopage", serializer = S, actions = [:list], pagination = false))
        add_viewset!(api, "scoped", ModelViewSet(DrfSample; basename = "scoped", serializer = S, actions = [:list], throttle_scope = "burst",
                                                 throttles = [ScopedRateThrottle]))
        get(api, "/typed") do req
            Dict("ok" => true)
        end
        get(api, "/typed-open"; permissions = [AllowAny()]) do req
            Dict("ok" => true)
        end
        get(api, "/when") do req
            Dict("ok" => true)
        end
        own = API(title = "Own handler"; exception_handler = drf540_syntax_handler, permissions = [IsAuthenticated])
        add_viewset!(own, "plates", ReadOnlyModelViewSet(DrfPlate; basename = "plates", serializer = PS))
        get(own, "/boom") do req
            error("SyntaxError")
        end
        jsononly = API(title = "JSON only"; parsers = [JSONParser])
        add_viewset!(jsononly, "plates", ModelViewSet(DrfPlate; basename = "plates", serializer = PS))
        urls = [path("api/", api_urls(api)), path("own/", api_urls(own)), path("json/", api_urls(jsononly))]
        override_settings(ROOT_URLCONF = urls) do
            c = Client()
            # the exceptions through DRF's default handler
            for (u, st, body) in (("parse", 400, Dict("detail" => "Malformed request.")), ("notfound", 404, Dict("detail" => "Not found.")),
                                  ("gone", 404, Dict("detail" => "Gone.")), ("method", 405, Dict("detail" => "Method \"PUT\" not allowed.")),
                                  ("media", 415, Dict("detail" => "Unsupported media type \"text/csv\" in request.")),
                                  ("throttled", 429, Dict("detail" => "Request was throttled. Expected available in 30 seconds.")),
                                  ("denied", 403, Dict("detail" => "Members only.")), ("http404", 404, Dict("detail" => "Not found.")))
                r = get(c, "/api/samples/$u")
                @test r.status == st && drf_json(r) == body
            end
            @test getheader(get(c, "/api/samples/throttled"), "Retry-After") == "30"
            @test drf_json(get(c, "/api/samples/listdetail")) == ["one", "two"]
            @test get(c, "/api/samples/plain").status == 500                         # (not an API exception: a server error)
            @test_throws ErrorException get(Client(; raise_request_exception = true), "/api/samples/plain")
            # a method the URL hasn't got: DRF's MethodNotAllowed, with Allow
            r = Juango.request(c, "PATCH", "/api/samples")
            @test r.status == 405 && drf_json(r) == Dict("detail" => "Method \"PATCH\" not allowed.") && occursin("GET", getheader(r, "Allow"))
            # TestCustomExceptionHandler: the EXCEPTION_HANDLER setting answers every exception
            override_settings(REST_FRAMEWORK = Dict("EXCEPTION_HANDLER" => drf540_error_handler)) do
                r = get(c, "/api/samples/plain")
                @test r.status == 400 && drf_json(r) == "Error!"
                @test get(c, "/api/samples/notfound").status == 400
            end
            override_settings(REST_FRAMEWORK = Dict("EXCEPTION_HANDLER" => drf540_status_handler)) do
                @test drf_json(get(c, "/api/samples/gone")) == Dict("detail" => "Gone.", "status_code" => 404)
            end
            # TestCustomSettings: an API's own handler (DRF's get_exception_handler); its permissions for its viewsets
            r = get(c, "/own/boom")
            @test r.status == 400 && drf_json(r) == Dict("error" => "SyntaxError")
            @test get(c, "/own/plates").status == 400                                   # (NotAuthenticated, through its handler)
            # DEFAULT_PERMISSION_CLASSES: viewsets and typed routes without permissions of their own
            @test get(c, "/api/plates").status == 200 && get(c, "/api/typed").status == 200
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_PERMISSION_CLASSES" => [IsAuthenticated])) do
                r = get(c, "/api/plates")
                @test r.status == 403 && drf_json(r)["detail"] == "Authentication credentials were not provided."
                @test get(c, "/api/typed").status == 403 && get(c, "/api/typed-open").status == 200
                @test get(c, "/api/").status == 403                                     # (the API root too, as DRF's APIRootView)
                cs = Client(); force_login!(cs, root_user())
                @test get(cs, "/api/plates").status == 200 && get(cs, "/api/typed").status == 200
            end
            # DEFAULT_AUTHENTICATION_CLASSES: Basic first, so its header on a 401
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_AUTHENTICATION_CLASSES" => [BasicAuthentication],
                                                    "DEFAULT_PERMISSION_CLASSES" => [IsAuthenticated])) do
                r = get(c, "/api/plates")
                @test r.status == 401 && getheader(r, "WWW-Authenticate") == "Basic realm=\"api\""
            end
            # DEFAULT_PAGINATION_CLASS and PAGE_SIZE (a viewset's `pagination = false` keeps its list whole)
            @test drf_json(get(c, "/api/samples")) isa Vector
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_PAGINATION_CLASS" => PageNumberPagination, "PAGE_SIZE" => 2)) do
                d = drf_json(get(c, "/api/samples?ordering=name"))
                @test d["count"] == 5 && [x["name"] for x in d["results"]] == ["z1", "z2"] && endswith(d["next"], "page=2")
                @test drf_json(get(c, "/api/nopage")) isa Vector
            end
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_PAGINATION_CLASS" => LimitOffsetPagination(), "PAGE_SIZE" => 3)) do
                @test length(drf_json(get(c, "/api/samples"))["results"]) == 3
            end
            # PAGE_SIZE for a viewset's own pagination without a page size; neither: not paged, as DRF's
            pv = ModelViewSet(DrfSample; serializer = S, actions = [:list], pagination = PageNumberPagination())
            pa = API(title = "Paged"); add_viewset!(pa, "s", pv; basename = "s")
            override_settings(ROOT_URLCONF = [path("p/", api_urls(pa))]) do
                @test drf_json(get(c, "/p/s")) isa Vector
                @test length(drf_json(get(c, "/p/s?page_size=2"))) == 5                 # (no page_size_query_param)
                override_settings(REST_FRAMEWORK = Dict("PAGE_SIZE" => 4)) do
                    @test length(drf_json(get(c, "/p/s"))["results"]) == 4
                end
            end
            # SEARCH_PARAM, ORDERING_PARAM
            @test [x["name"] for x in drf_json(get(c, "/api/samples?search=needle"))] == ["z3"]
            override_settings(REST_FRAMEWORK = Dict("SEARCH_PARAM" => "q", "ORDERING_PARAM" => "sort")) do
                @test [x["name"] for x in drf_json(get(c, "/api/samples?q=needle"))] == ["z3"]
                @test length(drf_json(get(c, "/api/samples?search=needle"))) == 5
                @test first(drf_json(get(c, "/api/samples?sort=-name")))["name"] == "z5"
            end
            # DEFAULT_THROTTLE_CLASSES and DEFAULT_THROTTLE_RATES (a scope's rate; anon without a rate: not throttled)
            ip = Dict("X-Forwarded-For" => "10.54.$(rand(1:250)).$(rand(1:250))")
            override_settings(NUM_PROXIES = 1, REST_FRAMEWORK = Dict("DEFAULT_THROTTLE_CLASSES" => [AnonRateThrottle],
                                                                     "DEFAULT_THROTTLE_RATES" => Dict("anon" => "2/min", "burst" => "1/min"))) do
                @test [get(c, "/api/plates"; headers = ip).status for _ in 1:3] == [200, 200, 429]
                ip2 = Dict("X-Forwarded-For" => "10.55.$(rand(1:250)).$(rand(1:250))")
                @test [get(c, "/api/scoped"; headers = ip2).status for _ in 1:2] == [200, 429]
            end
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_THROTTLE_CLASSES" => [AnonRateThrottle])) do
                @test all(_ -> get(c, "/api/plates"; headers = ip).status == 200, 1:3)
            end
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_THROTTLE_RATES" => Dict("anon" => nothing))) do
                @test_throws Juango.ImproperlyConfigured get(Client(; raise_request_exception = true), "/api/scoped")   # (no rate for its scope)
            end
            # NON_FIELD_ERRORS_KEY
            US = ModelSerializer(DrfSample; fields = [:name, :plate])
            override_settings(REST_FRAMEWORK = Dict("NON_FIELD_ERRORS_KEY" => "__all__")) do
                b = US(data = [1])
                @test !is_valid(b) && haskey(b.errors, "__all__")
                b = US(data = Dict("name" => "z1", "plate" => p.id))
                @test !is_valid(b) && haskey(b.errors, "__all__")                       # (unique_together)
            end
            # COERCE_DECIMAL_TO_STRING, DATETIME_FORMAT, DATE/DATETIME input formats
            z1 = get(DrfSample; name = "z1")
            @test S(z1).data["volume"] == "1.00"
            override_settings(REST_FRAMEWORK = Dict("COERCE_DECIMAL_TO_STRING" => false, "DATETIME_FORMAT" => "dd/mm/yyyy")) do
                d = S(z1).data
                @test d["volume"] === 1.0 && occursin(r"^\d\d/\d\d/\d{4}$", d["created"])
            end
            override_settings(REST_FRAMEWORK = Dict("DATETIME_FORMAT" => nothing)) do
                @test S(z1).data["created"] == Juango.value_to_json(Juango.findfield(Juango.modelmeta(DrfSample), :created), z1.created)
            end
            # VERSIONING: DEFAULT_VERSIONING_CLASS, DEFAULT_VERSION, ALLOWED_VERSIONS, VERSION_PARAM
            vapi = API(title = "Versions")
            get(vapi, "/v") do req
                Dict("version" => api_version(req))
            end
            override_settings(ROOT_URLCONF = [path("v/", api_urls(vapi))],
                              REST_FRAMEWORK = Dict("DEFAULT_VERSIONING_CLASS" => QueryParameterVersioning, "DEFAULT_VERSION" => "1",
                                                    "ALLOWED_VERSIONS" => ["1", "2"], "VERSION_PARAM" => "v")) do
                @test drf_json(get(c, "/v/v"))["version"] == "1" && drf_json(get(c, "/v/v?v=2"))["version"] == "2"
                r = get(c, "/v/v?v=3")
                @test r.status == 404 && drf_json(r)["detail"] == "Invalid version in query parameter."
            end
            # DEFAULT_PARSER_CLASSES and an API's parsers; the OPTIONS "parses" list
            @test post(c, "/api/plates", Dict("name" => "Form", "slug" => "form")).status == 201
            r = post(c, "/json/plates", Dict("name" => "Form2", "slug" => "form2"))
            @test r.status == 415 && drf_json(r)["detail"] == "Unsupported media type \"application/x-www-form-urlencoded\" in request."
            @test jpost(c, "/json/plates", Dict("name" => "Json2", "slug" => "json2")).status == 201
            @test drf_json(options(c, "/json/plates"))["parses"] == ["application/json"]
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_PARSER_CLASSES" => [JSONParser])) do
                @test post(c, "/api/plates", Dict("name" => "Form3", "slug" => "form3")).status == 415
            end
            # DEFAULT_RENDERER_CLASSES and URL_FORMAT_OVERRIDE
            override_settings(REST_FRAMEWORK = Dict("DEFAULT_RENDERER_CLASSES" => [JSONRenderer(), BrowsableAPIRenderer()])) do
                r = get(c, "/api/plates"; headers = Dict("Accept" => "text/html"))
                @test startswith(getheader(r, "Content-Type"), "text/html")
                @test drf_json(options(c, "/api/plates"))["renders"] == ["application/json", "text/html"]
            end
            override_settings(REST_FRAMEWORK = Dict("URL_FORMAT_OVERRIDE" => "fmt")) do
                @test get(c, "/api/plates?fmt=xml").status == 404 && get(c, "/api/plates?format=xml").status == 200
            end
            # VIEW_NAME_FUNCTION, VIEW_DESCRIPTION_FUNCTION
            @test drf_json(options(c, "/api/plates"))["name"] == "Drf Plate List"
            override_settings(REST_FRAMEWORK = Dict("VIEW_NAME_FUNCTION" => v -> uppercase(v.name),
                                                    "VIEW_DESCRIPTION_FUNCTION" => v -> v.viewset === nothing ? "" : "About $(nameof(v.viewset.model))")) do
                d = drf_json(options(c, "/api/plates"))
                @test d["name"] == "DRF PLATE LIST" && d["description"] == "About DrfPlate"
            end
            # UNAUTHENTICATED_USER and UNAUTHENTICATED_TOKEN
            wapi = API(title = "Who")
            wvs = ReadOnlyModelViewSet(DrfPlate; serializer = PS)
            action!(wvs, "who") do req
                Dict("user" => req.user === nothing ? nothing : string(nameof(typeof(req.user))), "auth" => request_auth(req))
            end
            add_viewset!(wapi, "p", wvs; basename = "p")
            override_settings(ROOT_URLCONF = [path("w/", api_urls(wapi))]) do
                @test drf_json(get(c, "/w/p/who")) == Dict("user" => "AnonymousUser", "auth" => nothing)
                override_settings(REST_FRAMEWORK = Dict("UNAUTHENTICATED_USER" => nothing, "UNAUTHENTICATED_TOKEN" => "none")) do
                    @test drf_json(get(c, "/w/p/who")) == Dict("user" => nothing, "auth" => "none")
                end
            end
        end
        # DRF's server_error and bad_request views
        r = server_error(Juango.Request("GET", "/"))
        @test r.status == 500 && drf_json(r) == Dict("error" => "Server Error (500)")
        r = bad_request(Juango.Request("GET", "/"), ErrorException("x"))
        @test r.status == 400 && drf_json(r) == Dict("error" => "Bad Request (400)")
    end
end

# --- #535: permission composition (DRF's PermissionsCompositionTests), DjangoObjectPermissions
# (ObjectPermissionsIntegrationTests, with Juango's guardian), RemoteUserAuthentication (RemoteUserAuthenticationUnitTests) ---

"Calls to the counting permissions below (DRF's mock.patch call counts)."
const DRF535_CALLS = Dict{Symbol,Int}()
struct Drf535Yes <: BasePermission end
struct Drf535No <: BasePermission end
JuangoREST.has_permission(::Drf535Yes, req, view) = (DRF535_CALLS[:yes] = get(DRF535_CALLS, :yes, 0) + 1; true)
JuangoREST.has_permission(::Drf535No, req, view) = (DRF535_CALLS[:no] = get(DRF535_CALLS, :no, 0) + 1; false)
JuangoREST.has_object_permission(::Drf535Yes, req, view, obj) = (DRF535_CALLS[:oyes] = get(DRF535_CALLS, :oyes, 0) + 1; true)
JuangoREST.has_object_permission(::Drf535No, req, view, obj) = (DRF535_CALLS[:ono] = get(DRF535_CALLS, :ono, 0) + 1; false)
"DRF's IsAuthenticatedUserOwner (issue 6402): authenticated, and says yes to every object."
struct Drf535Owner <: BasePermission end
"DRF's docs' ReadOnly permission: safe methods only."
struct Drf535ReadOnly <: BasePermission end
JuangoREST.has_permission(::Drf535ReadOnly, req, view) = req.method in ("GET", "HEAD", "OPTIONS")
JuangoREST.has_permission(::Drf535Owner, req, view) = has_permission(IsAuthenticated(), req, view)
JuangoREST.has_object_permission(::Drf535Owner, req, view, obj) = true

@testset "REST framework: permission composition, DjangoObjectPermissions, RemoteUserAuthentication (#535)" begin
    port_block() do
        john = create_user("drf535_john"; password = "password")
        rf = RequestFactory()
        anon_req() = (r = get(rf, "/1"); r.user = Juango.AnonymousUser(); r)
        john_req() = (r = get(rf, "/1"); r.user = john; r)
        # PermissionsCompositionTests: &, |, ~ on the classes (types) or on instances
        @test has_permission(IsAuthenticated & AllowAny, anon_req(), nothing) === false            # test_and_false
        @test has_permission(IsAuthenticated & AllowAny, john_req(), nothing) === true             # test_and_true
        @test has_permission(IsAuthenticated | AllowAny, anon_req(), nothing) === true             # test_or_false
        @test has_permission(IsAuthenticated() | AllowAny(), john_req(), nothing) === true         # test_or_true
        @test has_permission(~IsAuthenticated, anon_req(), nothing) === true                       # test_not_false
        @test has_permission(~AllowAny(), john_req(), nothing) === false                           # test_not_true
        @test has_permission(IsAuthenticated & IsAuthenticated & IsAuthenticated & IsAuthenticated, john_req(), nothing)
        @test has_permission(IsAuthenticated & ~IsAdminUser & IsAuthenticated & ~(IsAdminUser & IsAdminUser), john_req(), nothing)
        @test has_permission(IsAuthenticated & IsAuthenticated | IsAuthenticated & IsAuthenticated, john_req(), nothing)
        @test (IsAuthenticated & IsAuthenticated | IsAdminUser) isa JuangoREST.OrPermission     # (& binds tighter than |, as Python's)
        # laziness (test_or_laziness, test_object_or_laziness, test_and_laziness, test_object_and_laziness)
        calls(f) = (empty!(DRF535_CALLS); r = f(); (r, get(DRF535_CALLS, :yes, 0), get(DRF535_CALLS, :no, 0),
                                                    get(DRF535_CALLS, :oyes, 0), get(DRF535_CALLS, :ono, 0)))
        req = anon_req()
        @test calls(() -> has_permission(Drf535Yes | Drf535No, req, nothing)) == (true, 1, 0, 0, 0)
        @test calls(() -> has_permission(Drf535No | Drf535Yes, req, nothing)) == (true, 1, 1, 0, 0)
        @test calls(() -> has_object_permission(Drf535Yes | Drf535No, req, nothing, nothing)) == (true, 1, 0, 1, 0)
        @test calls(() -> has_object_permission(Drf535No | Drf535Yes, req, nothing, nothing)) == (true, 1, 1, 1, 0)
        @test calls(() -> has_permission(Drf535Yes & Drf535No, req, nothing)) == (false, 1, 1, 0, 0)
        @test calls(() -> has_permission(Drf535No & Drf535Yes, req, nothing)) == (false, 0, 1, 0, 0)
        @test calls(() -> has_object_permission(Drf535Yes & Drf535No, req, nothing, nothing)) == (false, 0, 0, 1, 1)
        @test calls(() -> has_object_permission(Drf535No & Drf535Yes, req, nothing, nothing)) == (false, 0, 0, 0, 1)
        @test calls(() -> has_object_permission(~Drf535No, req, nothing, nothing)) == (true, 0, 0, 0, 1)
        # test_unimplemented_has_object_permission: OR checks each side's has_permission with its object permission
        @test has_object_permission(Drf535Owner | IsAdminUser, anon_req(), nothing, nothing) === false
        @test has_object_permission(Drf535Owner | IsAdminUser, john_req(), nothing, nothing) === true
        # the operand holders compare and hash by their operator and operands (test_operand_holder_hash_*, test_filtering_permissions)
        @test IsAuthenticated & IsAdminUser == IsAuthenticated() & IsAdminUser() && hash(IsAuthenticated & IsAdminUser) == hash(IsAuthenticated & IsAdminUser)
        @test hash(IsAuthenticated & IsAdminUser) != hash(IsAuthenticated & AllowAny) && IsAuthenticated & IsAdminUser != IsAuthenticated | IsAdminUser
        @test unique(Any[IsAuthenticated & IsAdminUser, IsAuthenticated & IsAdminUser, AllowAny()]) == Any[IsAuthenticated & IsAdminUser, AllowAny()]
        # composed permissions on a viewset: staff may write, others read; denied with the default message
        S = ModelSerializer(DrfPlate; fields = [:id, :name, :slug])
        api = API(title = "Composed")
        add_viewset!(api, "plates", ModelViewSet(DrfPlate; basename = "plates", serializer = S, permissions = [IsAdminUser | (IsAuthenticated & Drf535ReadOnly())],
                                                 authentication = [BasicAuthentication()]))
        add_viewset!(api, "notanon", ReadOnlyModelViewSet(DrfPlate; basename = "notanon", serializer = S, permissions = [~IsAuthenticated],
                                                          authentication = [BasicAuthentication()]))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            c = Client()
            jh = Dict("Authorization" => drf_basic("drf535_john", "password"))
            @test get(c, "/api/plates"; headers = jh).status == 200
            r = jpost(c, "/api/plates", Dict("name" => "c1", "slug" => "c1"); headers = jh)
            @test r.status == 403 && drf_json(r)["detail"] == "You do not have permission to perform this action."
            r = get(c, "/api/plates")
            @test r.status == 401 && getheader(r, "WWW-Authenticate") == "Basic realm=\"api\""
            staff = create_user("drf535_staff"; password = "password"); staff.is_staff = true; save!(staff)
            @test jpost(c, "/api/plates", Dict("name" => "c1", "slug" => "c1"); headers = Dict("Authorization" => drf_basic("drf535_staff", "password"))).status == 201
            @test get(c, "/api/notanon").status == 200 && get(c, "/api/notanon"; headers = jh).status == 403
        end
    end
    # ObjectPermissionsIntegrationTests: DjangoObjectPermissions with "view" permissions (DRF's ViewObjectPermissions)
    old_apps, old_backends = settings.INSTALLED_APPS, get(settings, :AUTHENTICATION_BACKENDS, Any[ModelBackend()])
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.guardian"]),
               AUTHENTICATION_BACKENDS = Any[ModelBackend(), ObjectPermissionBackend()])
    try
        migrate(verbose = false)
        port_block() do
            users = Dict(n => create_user("drf535_$n"; password = "password") for n in ("fullaccess", "readonly", "writeonly", "deleteonly"))
            everyone = create(Group; name = "drf535_everyone")
            for perm in ("view", "change", "delete")
                assign_perm("drf.$(perm)_drfplate", everyone)
            end
            for u in values(users)
                add!(u.groups, everyone)
            end
            readers, writers, deleters = (create(Group; name = "drf535_$n") for n in ("readers", "writers", "deleters"))
            plate = create(DrfPlate; name = "foo", slug = "foo")
            assign_perm("view_drfplate", readers, plate); assign_perm("change_drfplate", writers, plate)
            assign_perm("delete_drfplate", deleters, plate)
            for (g, ns) in ((readers, ("fullaccess", "readonly")), (writers, ("fullaccess", "writeonly")), (deleters, ("fullaccess", "deleteonly")))
                for n in ns
                    add!(users[n].groups, g)
                end
            end
            view_map = Dict(m => ["%(app_label)s.view_%(model_name)s"] for m in ("GET", "OPTIONS", "HEAD"))
            merge!(view_map, Dict("POST" => ["%(app_label)s.add_%(model_name)s"], "PUT" => ["%(app_label)s.change_%(model_name)s"],
                                  "PATCH" => ["%(app_label)s.change_%(model_name)s"], "DELETE" => ["%(app_label)s.delete_%(model_name)s"]))
            S = ModelSerializer(DrfPlate; fields = [:id, :name, :slug])
            api = API(title = "Objects")
            add_viewset!(api, "plates", ModelViewSet(DrfPlate; basename = "plates", serializer = S, authentication = [BasicAuthentication()],
                                                     permissions = [DjangoObjectPermissions(perms_map = view_map)]))
            add_viewset!(api, "qsplates", ModelViewSet(DrfPlate; basename = "qsplates", serializer = S, queryset = req -> objects(DrfPlate),
                                                       authentication = [BasicAuthentication()],
                                                       permissions = [DjangoObjectPermissions(perms_map = view_map)]))
            add_viewset!(api, "plain", ReadOnlyModelViewSet(DrfPlate; basename = "plain", serializer = S, authentication = [BasicAuthentication()],
                                                            permissions = [DjangoObjectPermissions()]))
            override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
                c = Client()
                cred(n) = Dict("Authorization" => drf_basic("drf535_$n", "password"))
                u = "/api/plates/$(plate.id)"
                @test Juango.delete(c, u; headers = cred("readonly")).status == 403                  # test_cannot_delete_permissions
                r = patch(c, u, Juango.JSON.json(Dict("name" => "foobar")); content_type = "application/json", headers = cred("writeonly"))
                @test r.status == 200 && drf_json(r)["name"] == "foobar"                              # test_can_update_permissions
                r = patch(c, u, Juango.JSON.json(Dict("name" => "x")); content_type = "application/json", headers = cred("deleteonly"))
                @test r.status == 404                                                                 # test_cannot_update_permissions
                r = patch(c, "/api/plates/999999", Juango.JSON.json(Dict("name" => "x")); content_type = "application/json", headers = cred("deleteonly"))
                @test r.status == 404                                                                 # test_cannot_update_permissions_non_existing
                @test get(c, u; headers = cred("readonly")).status == 200                             # test_can_read_permissions
                @test get(c, u; headers = cred("writeonly")).status == 404                            # test_cannot_read_permissions
                @test get(c, "/api/qsplates/$(plate.id)"; headers = cred("readonly")).status == 200   # test_can_read_get_queryset_permissions
                r = get(c, "/api/plates"; headers = cred("readonly"))
                @test r.status == 200 && drf_json(r)[1]["id"] == plate.id                             # test_can_read_list_permissions
                r = Juango.request(c, "TRACE", "/api/plates"; headers = cred("readonly"))
                @test r.status == 405                                                                 # test_cannot_method_not_allowed
                @test Juango.delete(c, u; headers = cred("deleteonly")).status == 204                 # test_can_delete_permissions
                # the default perms_map: reading needs no permission; anonymous requests aren't let in (as DjangoModelPermissions)
                p2 = create(DrfPlate; name = "bar", slug = "bar")
                @test get(c, "/api/plain/$(p2.id)"; headers = cred("writeonly")).status == 200
                @test get(c, "/api/plain/$(p2.id)").status == 401
            end
            # DjangoModelPermissions' perms_map too: reading needs the view permission
            mp = API(title = "Model perms")
            add_viewset!(mp, "plates", ReadOnlyModelViewSet(DrfPlate; basename = "plates", serializer = S, authentication = [BasicAuthentication()],
                                                            permissions = [DjangoModelPermissions(perms_map = view_map)]))
            outsider = create_user("drf535_outsider"; password = "password")
            override_settings(ROOT_URLCONF = [path("api/", api_urls(mp))]) do
                c = Client()
                @test get(c, "/api/plates"; headers = Dict("Authorization" => drf_basic("drf535_outsider", "password"))).status == 403
                @test get(c, "/api/plates"; headers = Dict("Authorization" => drf_basic("drf535_readonly", "password"))).status == 200
            end
        end
    finally
        # the users, groups and object permissions aren't port models: remove them, or later files' group deletes fail
        delete!(objects(Juango.UserObjectPermission)); delete!(objects(Juango.GroupObjectPermission))
        delete!(filter(User; username__startswith = "drf535_")); delete!(filter(Group; name__startswith = "drf535_"))
        configure!(INSTALLED_APPS = old_apps, AUTHENTICATION_BACKENDS = old_backends)
    end
    # RemoteUserAuthenticationUnitTests: the user a front-end server names, through RemoteUserBackend
    port_block() do
        create_user("drf535_remote"; password = "password")
        api = API(title = "Remote")
        vs = ReadOnlyModelViewSet(DrfPlate; serializer = ModelSerializer(DrfPlate; fields = [:id]), permissions = [IsAuthenticated],
                                  authentication = [RemoteUserAuthentication()])
        action!(vs, "who"; methods = ["POST"]) do req
            Dict("user" => string(req.user.username))
        end
        add_viewset!(api, "r", vs; basename = "r")
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))], AUTHENTICATION_BACKENDS = Any[RemoteUserBackend()]) do
            c = Client()
            r = post(c, "/api/r/who", Dict{String,Any}(); headers = Dict("Remote-User" => "drf535_remote"))   # test_remote_user_works
            @test r.status == 200 && drf_json(r)["user"] == "drf535_remote"
            r = post(c, "/api/r/who", Dict{String,Any}())
            @test r.status == 403 && drf_json(r)["detail"] == "Authentication credentials were not provided."
            # an unknown name makes the user (RemoteUserBackend's create_unknown_user); an inactive one is anonymous
            @test drf_json(post(c, "/api/r/who", Dict{String,Any}(); headers = Dict("Remote-User" => "drf535_new")))["user"] == "drf535_new"
            v = get(User; username = "drf535_new"); v.is_active = false; save!(v)
            @test post(c, "/api/r/who", Dict{String,Any}(); headers = Dict("Remote-User" => "drf535_new")).status == 403
            # another header
            api2 = API(title = "Remote2"; auth = RemoteUserAuthentication(header = "X-Proxy-User"), permissions = [IsAuthenticated])
            get(api2, "/me") do req
                Dict("user" => string(req.user.username))
            end
            add_viewset!(api2, "r", ReadOnlyModelViewSet(DrfPlate; basename = "r", serializer = ModelSerializer(DrfPlate; fields = [:id])))
            override_settings(ROOT_URLCONF = [path("api/", api_urls(api2))]) do
                @test get(c, "/api/r"; headers = Dict("X-Proxy-User" => "drf535_remote")).status == 200
                @test get(c, "/api/r"; headers = Dict("Remote-User" => "drf535_remote")).status == 403
                @test drf_json(get(c, "/api/me"; headers = Dict("X-Proxy-User" => "drf535_remote")))["user"] == "drf535_remote"
            end
        end
    end
end
