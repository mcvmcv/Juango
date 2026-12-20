# REST framework URLs (#537): route names as DRF's routers give them, trailing slashes, lookup_url_kwarg and
# lookup_value_regex, format suffixes, hyperlinked serializers, NamespaceVersioning and HostNameVersioning, and
# version-aware reversing. Ported from DRF's tests/test_routers.py, test_relations_hyperlink.py and test_versioning.py,
# for what Juango builds.
# julia --project=test lib/JuangoREST/test/drf_routers.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST

@model struct DrfhNote
    text = CharField(max_length = 100)
    slug = SlugField(max_length = 32, blank = true)
    Meta(table = "drfh_note", app_label = "drfh", ordering = ["id"])
end
@model struct DrfhM2MTarget
    name = CharField(max_length = 100)
    Meta(table = "drfh_m2mtarget", app_label = "drfh", ordering = ["id"])
end
@model struct DrfhM2MSource
    name = CharField(max_length = 100)
    targets = ManyToManyField(DrfhM2MTarget, related_name = :sources)
    Meta(table = "drfh_m2msource", app_label = "drfh", ordering = ["id"])
end
@model struct DrfhFKTarget
    name = CharField(max_length = 100)
    Meta(table = "drfh_fktarget", app_label = "drfh", ordering = ["id"])
end
@model struct DrfhFKSource
    name = CharField(max_length = 100)
    target = ForeignKey(DrfhFKTarget, on_delete = :CASCADE, related_name = :sources)
    Meta(table = "drfh_fksource", app_label = "drfh", ordering = ["id"])
end
@model struct DrfhNullFKSource
    name = CharField(max_length = 100)
    target = ForeignKey(DrfhFKTarget, on_delete = :CASCADE, null = true, blank = true, related_name = :nullable_sources)
    Meta(table = "drfh_nullfksource", app_label = "drfh", ordering = ["id"])
end
redirect_stdout(devnull) do
    ms = [DrfhNote, DrfhM2MTarget, DrfhM2MSource, through(DrfhM2MSource, :targets), DrfhFKTarget, DrfhFKSource, DrfhNullFKSource]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

drfh_json(r) = Juango.JSON.parse(text(r))
drfh_post(c, u, d) = post(c, u, d; content_type = "application/json")
drfh_dummy(req; kw...) = HttpResponse("")

@testset "REST framework URLs: route names, trailing slashes, lookups (DRF's test_routers, #537)" begin
    port_block() do
        n1 = create(DrfhNote; text = "one", slug = "a-b")
        S = ModelSerializer(DrfhNote; fields = :__all__)
        notes = ModelViewSet(DrfhNote; serializer = S)
        action!(notes, "list_action") do req
            Dict("url" => reverse_action(req, "list-action"), "list" => reverse_action(req, "list"),
                 "detail" => reverse_action(req, "detail"; pk = 1))
        end
        action!(notes, "custom_list_action"; url_name = "list-custom") do req
            Dict("ok" => true)
        end
        action!(notes, "detail_action"; detail = true) do req, obj
            Dict("text" => obj.text)
        end
        byslug = ModelViewSet(DrfhNote; serializer = S, lookup = :slug, lookup_url_kwarg = :note_slug, lookup_value_regex = "[a-z-]+",
                              basename = "byslug")
        action!(byslug, "kwargs"; detail = true) do req, obj
            Dict("kwargs" => Dict(string(k) => v for (k, v) in current_view(req).kwargs), "text" => obj.text)
        end
        api = API(title = "Routes")
        add_viewset!(api, "notes", notes)
        add_viewset!(api, "slugs", byslug)
        api2 = API(title = "Slashed"; trailing_slash = true)
        add_viewset!(api2, "notes", notes; basename = "note-alt")
        typed = API(title = "Typed")
        get(typed, "/hello/{who}"; name = "hello") do req, who::String
            Dict("hi" => who)
        end
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("slashed/", api_urls(api2; namespace = "example")),
                                          path("typed/", api_urls(typed))]) do
            c = Client()
            # the names DRF's routers give: <basename>-list, -detail, -<url_name>; the model's name as the basename
            @test reverse_url("drfhnote-list") == "/api/notes"
            @test reverse_url("drfhnote-detail"; pk = n1.id) == "/api/notes/$(n1.id)"
            @test reverse_url("drfhnote-list-action") == "/api/notes/list_action"
            @test reverse_url("drfhnote-list-custom") == "/api/notes/custom_list_action"
            @test reverse_url("drfhnote-detail-action"; pk = 1) == "/api/notes/1/detail_action"
            @test reverse_url("api-root") == "/api/"
            @test reverse_url("hello"; who = "you") == "/typed/hello/you"
            # (DRF's ReverseActionTests: in the viewset, absolute with the request)
            d = drfh_json(get(c, "/api/notes/list_action"))
            @test d == Dict("url" => "http://testserver/api/notes/list_action", "list" => "http://testserver/api/notes",
                            "detail" => "http://testserver/api/notes/1")
            # a trailing slash (DRF's default), a basename of one's own, a namespace
            @test reverse_url("example:note-alt-list") == "/slashed/notes/"
            @test reverse_url("example:note-alt-detail"; pk = 1) == "/slashed/notes/1/"
            @test reverse_url("example:api-root") == "/slashed/"
            @test drfh_json(get(c, "/slashed/notes/$(n1.id)/"))["text"] == "one"
            @test drfh_json(get(c, "/slashed/"))["notes"] == "http://testserver/slashed/notes/"
            d = drfh_json(get(c, "/slashed/notes/list_action/"))
            @test d["url"] == "http://testserver/slashed/notes/list_action/" && d["detail"] == "http://testserver/slashed/notes/1/"
            # lookup_field, lookup_url_kwarg and lookup_value_regex
            @test reverse_url("byslug-detail"; note_slug = "a-b") == "/api/slugs/a-b"
            @test drfh_json(get(c, "/api/slugs/a-b"))["text"] == "one"
            d = drfh_json(get(c, "/api/slugs/a-b/kwargs"))
            @test d["text"] == "one" && d["kwargs"]["note_slug"] == "a-b"
            @test get(c, "/api/slugs/A1").status == 404                         # (not matched by the regex: no such URL)
            @test_throws Juango.NoReverseMatch reverse_url("byslug-detail"; note_slug = "A1")
        end
    end
end

@testset "REST framework URLs: format suffixes (#537)" begin
    port_block() do
        n1 = create(DrfhNote; text = "one")
        notes = ModelViewSet(DrfhNote; serializer = ModelSerializer(DrfhNote; fields = [:id, :text]))
        api = API(title = "Formats"; renderers = [JSONRenderer(), BrowsableAPIRenderer()])
        add_viewset!(api, "notes", notes)
        plain = API(title = "Plain")
        add_viewset!(plain, "notes", notes; basename = "pnote")
        seen = Ref{Any}(nothing)
        fmtview(req; format = nothing, kw...) = (seen[] = format; HttpResponse("ok"))
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api)), path("plain/", api_urls(plain; format_suffixes = false)),
                                          format_suffix_patterns([path("thing/<int:pk>/", fmtview; name = "thing")]; allowed = ["json", "html"])...]) do
            c = Client()
            r = get(c, "/api/notes.json")
            @test r.status == 200 && startswith(Juango.getheader(r, "Content-Type"), "application/json") && drfh_json(r)[1]["text"] == "one"
            r = get(c, "/api/notes/$(n1.id).json")
            @test r.status == 200 && drfh_json(r)["text"] == "one"
            r = get(c, "/api/notes/$(n1.id).api")
            @test r.status == 200 && startswith(Juango.getheader(r, "Content-Type"), "text/html")
            @test get(c, "/api/notes/$(n1.id).xml").status == 404
            @test drfh_json(get(c, "/api/.json")) |> d -> haskey(d, "notes")
            @test reverse_url("drfhnote-detail"; pk = n1.id, format = "json") == "/api/notes/$(n1.id).json"
            @test reverse_url("drfhnote-list"; format = "json") == "/api/notes.json"
            # (an API without them)
            @test get(c, "/plain/notes.json").status == 404 && get(c, "/plain/notes").status == 200
            # format_suffix_patterns on a project's own patterns
            @test get(c, "/thing/3.json").status == 200 && seen[] == "json"
            @test get(c, "/thing/3/").status == 200 && seen[] === nothing
            @test get(c, "/thing/3.xml").status == 404
            @test reverse_url("thing"; pk = 3, format = "html") == "/thing/3.html"
        end
    end
end

@testset "REST framework URLs: hyperlinked serializers (DRF's test_relations_hyperlink, #537)" begin
    port_block() do
        M2MSourceS = HyperlinkedModelSerializer(DrfhM2MSource; fields = [:url, :name, :targets])
        M2MTargetS = HyperlinkedModelSerializer(DrfhM2MTarget; fields = [:url, :name, :sources])
        FKSourceS = HyperlinkedModelSerializer(DrfhFKSource; fields = [:url, :name, :target])
        FKTargetS = HyperlinkedModelSerializer(DrfhFKTarget; fields = [:url, :name, :sources])
        NullFKS = HyperlinkedModelSerializer(DrfhNullFKSource; fields = [:url, :name, :target])
        @test_throws "without either the `fields` or the `exclude` option" HyperlinkedModelSerializer(DrfhFKSource)
        @test :url in HyperlinkedModelSerializer(DrfhFKSource; fields = :__all__).fields &&
              !(:id in HyperlinkedModelSerializer(DrfhFKSource; fields = :__all__).fields)
        urls = [path("drfhm2msource/<int:pk>/", drfh_dummy; name = "drfhm2msource-detail"),
                path("drfhm2mtarget/<int:pk>/", drfh_dummy; name = "drfhm2mtarget-detail"),
                path("drfhfksource/<int:pk>/", drfh_dummy; name = "drfhfksource-detail"),
                path("drfhfktarget/<int:pk>/", drfh_dummy; name = "drfhfktarget-detail"),
                path("drfhnullfksource/<int:pk>/", drfh_dummy; name = "drfhnullfksource-detail"),
                path("dummyurl/<int:pk>/", drfh_dummy; name = "dummy-url")]
        override_settings(ROOT_URLCONF = urls) do
            req = get(RequestFactory(), "/")
            ts = [create(DrfhM2MTarget; name = "target-$i") for i in 1:3]
            ss = [create(DrfhM2MSource; name = "source-$i") for i in 1:3]
            for (i, s) in enumerate(ss), t in ts[1:i]
                add!(s.targets, t)
            end
            su(s) = "http://testserver/drfhm2msource/$(s.id)/"
            tu(t) = "http://testserver/drfhm2mtarget/$(t.id)/"
            # test_relative_hyperlinks (no request: relative URLs)
            d = M2MSourceS(objects(DrfhM2MSource); many = true).data
            @test d[1] == Dict("url" => "/drfhm2msource/$(ss[1].id)/", "name" => "source-1", "targets" => ["/drfhm2mtarget/$(ts[1].id)/"])
            # test_many_to_many_retrieve
            d = M2MSourceS(objects(DrfhM2MSource); many = true, context = Dict(:request => req)).data
            @test d == [Dict("url" => su(ss[i]), "name" => "source-$i", "targets" => [tu(t) for t in ts[1:i]]) for i in 1:3]
            # test_reverse_many_to_many_retrieve
            d = M2MTargetS(objects(DrfhM2MTarget); many = true, context = Dict(:request => req)).data
            @test d[3] == Dict("url" => tu(ts[3]), "name" => "target-3", "sources" => [su(ss[3])])
            @test sort(d[1]["sources"]) == sort([su(s) for s in ss])
            # test_many_to_many_update
            data = Dict("url" => su(ss[1]), "name" => "source-1", "targets" => [tu(t) for t in ts])
            ser = M2MSourceS(ss[1]; data, context = Dict(:request => req))
            @test is_valid(ser)
            save!(ser)
            @test ser.data == data
            # test_many_to_many_create
            data = Dict("name" => "source-4", "targets" => [tu(ts[1]), tu(ts[3])])
            ser = M2MSourceS(; data, context = Dict(:request => req))
            @test is_valid(ser)
            obj = save!(ser)
            @test ser.data == merge(data, Dict("url" => su(obj))) && obj.name == "source-4"
            # foreign keys: retrieve, update, create, bad input
            ft = [create(DrfhFKTarget; name = "target-$i") for i in 1:2]
            fs = [create(DrfhFKSource; name = "source-$i", target = ft[1]) for i in 1:3]
            fsu(s) = "http://testserver/drfhfksource/$(s.id)/"
            ftu(t) = "http://testserver/drfhfktarget/$(t.id)/"
            d = FKSourceS(objects(DrfhFKSource); many = true, context = Dict(:request => req)).data
            @test d == [Dict("url" => fsu(fs[i]), "name" => "source-$i", "target" => ftu(ft[1])) for i in 1:3]
            d = FKTargetS(objects(DrfhFKTarget); many = true, context = Dict(:request => req)).data
            @test d[1] == Dict("url" => ftu(ft[1]), "name" => "target-1", "sources" => [fsu(s) for s in fs]) && d[2]["sources"] == []
            data = Dict("url" => fsu(fs[1]), "name" => "source-1", "target" => ftu(ft[2]))
            ser = FKSourceS(fs[1]; data, context = Dict(:request => req))
            @test is_valid(ser)
            save!(ser)
            @test ser.data == data && (refresh!(fs[1]); fs[1].target_id == ft[2].id)
            # test_foreign_key_update_incorrect_type and the other hyperlink errors
            bad(x) = (s = FKSourceS(fs[1]; data = Dict("url" => fsu(fs[1]), "name" => "source-1", "target" => x), context = Dict(:request => req));
                      is_valid(s) ? nothing : s.errors["target"])
            @test bad(2) == ["Incorrect type. Expected URL string, received int."]
            @test bad("http://testserver/nowhere/") == ["Invalid hyperlink - No URL match."]
            @test bad("http://testserver/dummyurl/1/") == ["Invalid hyperlink - Incorrect URL match."]
            @test bad("http://testserver/drfhfktarget/999999/") == ["Invalid hyperlink - Object does not exist."]
            @test bad(nothing) == ["This field may not be null."]
            @test bad("/drfhfktarget/$(ft[1].id)/") === nothing                 # (a path is a hyperlink too)
            @test get_codes(FKSourceS(; data = Dict("name" => "x", "target" => 1), context = Dict(:request => req)) |>
                            (s -> (is_valid(s); s.errors)))["target"] == ["incorrect_type"]
            r = FKSourceS(; data = Dict("name" => "x"), context = Dict(:request => req))
            @test !is_valid(r) && r.errors["target"] == ["This field is required."]
            # a nullable foreign key: null both ways
            ser = NullFKS(; data = Dict("name" => "n1", "target" => nothing), context = Dict(:request => req))
            @test is_valid(ser)
            o = save!(ser)
            @test o.target_id === nothing && ser.data["target"] === nothing
            ser = NullFKS(; data = Dict("name" => "n2"), context = Dict(:request => req))       # (not required: blank)
            @test is_valid(ser)
            # the lookup field and view name of one's own (extra_kwargs)
            S2 = HyperlinkedModelSerializer(DrfhFKSource; fields = [:url, :name],
                                            extra_kwargs = (; url = (; view_name = "dummy-url")))
            @test S2(fs[2]; context = Dict(:request => req)).data["url"] == "http://testserver/dummyurl/$(fs[2].id)/"
            # a view name that doesn't reverse says so (DRF's ImproperlyConfigured)
            S3 = HyperlinkedModelSerializer(DrfhFKSource; fields = [:url], extra_kwargs = (; url = (; view_name = "nope-detail")))
            @test_throws "Could not resolve URL for hyperlinked relationship using view name \"nope-detail\"" S3(fs[1]).data
            # serializers.HyperlinkedRelatedField declared on a plain serializer
            P = Serializer(target = serializers.HyperlinkedRelatedField(view_name = "drfhfktarget-detail", queryset = objects(DrfhFKTarget)))
            p = P(; data = Dict("target" => ftu(ft[2])), context = Dict(:request => req))
            @test is_valid(p) && p.validated_data[:target].id == ft[2].id
            @test_throws "Relational field must provide a `queryset`" serializers.HyperlinkedRelatedField(view_name = "x")
        end
    end
end

@testset "REST framework URLs: hyperlinks through a viewset, NamespaceVersioning, HostNameVersioning (DRF's test_versioning, #537)" begin
    port_block() do
        t = create(DrfhFKTarget; name = "t")
        s = create(DrfhFKSource; name = "s", target = t)
        sources = ModelViewSet(DrfhFKSource; serializer = HyperlinkedModelSerializer(DrfhFKSource; fields = [:url, :name, :target]))
        targets = ModelViewSet(DrfhFKTarget; serializer = HyperlinkedModelSerializer(DrfhFKTarget; fields = [:url, :name]))
        ver(req) = Dict("version" => api_version(req), "url" => api_reverse("another", req))
        mk(versioning) = (a = API(title = "V"; versioning); add_viewset!(a, "sources", sources); add_viewset!(a, "targets", targets);
                          get(ver, a, "/endpoint"); a)
        nsapi = mk(NamespaceVersioning(allowed = ["v1", "v2"]))
        hostapi = mk(HostNameVersioning(allowed = ["v1", "v2"]))
        pathapi = mk(URLPathVersioning(allowed = ["v1", "v2"]))
        qapi = mk(QueryParameterVersioning(allowed = ["v1", "v2"]))
        plainapi = mk(nothing)
        another = [path("another/", drfh_dummy; name = "another")]
        override_settings(ALLOWED_HOSTS = ["*"],
                          ROOT_URLCONF = [path("v1/", include_urls(vcat(api_urls(nsapi).patterns, another); namespace = "v1")),
                                          path("v3/", include_urls(vcat(api_urls(nsapi).patterns, another); namespace = "v3")),
                                          path("ns/", api_urls(nsapi; namespace = "unused")), path("nons/", api_urls(nsapi)),
                                          path("host/", api_urls(hostapi)), path("p/<str:version>/", include_urls(vcat(api_urls(pathapi).patterns, another))),
                                          path("q/", api_urls(qapi)), path("plain/", api_urls(plainapi)), another...]) do
            c = Client()
            # NamespaceVersioning: the version is the namespace; reversing in it
            @test drfh_json(get(c, "/v1/endpoint")) == Dict("version" => "v1", "url" => "http://testserver/v1/another/")
            r = get(c, "/v3/endpoint")
            @test r.status == 404 && drfh_json(r)["detail"] == "Invalid version in URL path. Does not match any version namespace."
            @test get(c, "/ns/endpoint").status == 404                             # (a namespace that isn't an allowed version)
            @test drfh_json(get(c, "/nons/endpoint")) == Dict("version" => nothing, "url" => "http://testserver/another/")   # (none: the default)
            # hyperlinks in the namespace, written back by them
            d = drfh_json(get(c, "/v1/sources/$(s.id)"))
            @test d == Dict("url" => "http://testserver/v1/sources/$(s.id)", "name" => "s", "target" => "http://testserver/v1/targets/$(t.id)")
            r = drfh_post(c, "/v1/sources", Dict("name" => "s2", "target" => "http://testserver/v1/targets/$(t.id)"))
            @test r.status == 201 && drfh_json(r)["target"] == "http://testserver/v1/targets/$(t.id)"
            r = drfh_post(c, "/v1/sources", Dict("name" => "s3", "target" => "http://testserver/plain/targets/$(t.id)"))
            @test r.status == 400 && drfh_json(r)["target"] == ["Invalid hyperlink - Incorrect URL match."]
            # HostNameVersioning
            @test drfh_json(get(c, "/host/endpoint"; host = "v1.example.org")) == Dict("version" => "v1", "url" => "http://v1.example.org/another/")
            @test drfh_json(get(c, "/host/endpoint")) == Dict("version" => nothing, "url" => "http://testserver/another/")
            r = get(c, "/host/endpoint"; host = "v3.example.org")
            @test r.status == 404 && drfh_json(r)["detail"] == "Invalid version in hostname."
            # URLPathVersioning and QueryParameterVersioning reverse in the version too; unversioned plainly
            @test drfh_json(get(c, "/p/v1/endpoint")) == Dict("version" => "v1", "url" => "http://testserver/p/v1/another/")
            @test drfh_json(get(c, "/q/endpoint?version=v2"))["url"] == "http://testserver/another/?version=v2"
            @test drfh_json(get(c, "/plain/endpoint")) == Dict("version" => nothing, "url" => "http://testserver/another/")
            # (DRF's preserve_builtin_query_params: ?format= kept)
            @test drfh_json(get(c, "/plain/endpoint?format=json"))["url"] == "http://testserver/another/?format=json"
            # hyperlinks in a URL path version
            @test drfh_json(get(c, "/p/v2/sources/$(s.id)"))["target"] == "http://testserver/p/v2/targets/$(t.id)"
        end
    end
end
