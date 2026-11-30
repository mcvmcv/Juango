# REST framework parity (#314): model serializers, viewsets, permissions and pagination, as Django REST
# framework's (its serializers, viewsets, routers, permissions and pagination tests, for what Juango builds).
# julia --project=test test/django_restframework.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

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
redirect_stdout(devnull) do
    ms = [DrfPlate, DrfTag, DrfSample, through(DrfSample, :tags)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end

drf_json(r) = Juango.JSON.parse(text(r))
"An object permission of one's own: only the user named in the note may change it."
struct DrfOwnNotes <: BasePermission end
Juango.has_object_permission(::DrfOwnNotes, req, view, obj) = req.method == "GET" || obj.note == req.user.username
jpost(c, u, d) = post(c, u, d; content_type = "application/json")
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
        @test !is_valid(long) && occursin("at most 10 characters", only(long.errors["name"]))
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
        @test !is_valid(bn) && haskey(bn.errors["samples"][1], "name") && haskey(bn.errors["samples"][2], "id")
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
        plates = ReadOnlyModelViewSet(DrfPlate; lookup = :slug, permissions = [DjangoModelPermissionsOrAnonReadOnly()])
        api = API(title = "Lab")
        add_viewset!(api, "samples", samples)
        add_viewset!(api, "plates", plates)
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
        add_viewset!(api2, "samples", guarded)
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
        add_viewset!(api3, "samples", ModelViewSet(DrfSample; serializer = S, permissions = [IsAuthenticated()],
                                                   pagination = LimitOffsetPagination(default_limit = 1)))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api3))]) do
            @test get(Client(), "/api/samples").status == 401
            r = get(Client(), "/api/samples?limit=1&offset=1"; headers = Dict("X-API-Key" => "sekret"))
            pg = drf_json(r)
            @test r.status == 200 && length(pg["results"]) == 1 && occursin("offset=2", pg["next"]) && pg["previous"] == "http://testserver/api/samples?limit=1"
        end
    end
end
