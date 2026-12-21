# REST framework views (#536): DRF's generic views, GenericViewSet and ViewSet with handlers of their own, the
# GenericAPIView methods (get_object, get_queryset, get_serializer, paginate_queryset ...), request.data, and policies on
# typed routes. Ported from DRF's tests/test_generics.py and tests/test_viewsets.py, for what Juango builds.
# julia --project=test lib/JuangoREST/test/drf_views.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST

@model struct DrfgBasic
    text = CharField(max_length = 100)
    Meta(table = "drfg_basic", app_label = "drfg", ordering = ["id"])
end
@model struct DrfgSlugBased
    text = CharField(max_length = 100)
    slug = SlugField(max_length = 32)
    Meta(table = "drfg_slugbased", app_label = "drfg", ordering = ["id"])
end
@model struct DrfgComment
    email = EmailField()
    content = CharField(max_length = 200)
    created = DateTimeField(auto_now_add = true)
    Meta(table = "drfg_comment", app_label = "drfg")
end
@model struct DrfgTwoField
    field_a = CharField(max_length = 100)
    field_b = CharField(max_length = 100)
    Meta(table = "drfg_twofield", app_label = "drfg")
end
redirect_stdout(devnull) do
    ms = [DrfgBasic, DrfgSlugBased, DrfgComment, DrfgTwoField]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

drfg_json(r) = Juango.JSON.parse(text(r))
drfg_post(c, u, d) = post(c, u, d; content_type = "application/json")
drfg_put(c, u, d) = put(c, u, d; content_type = "application/json")
drfg_patch(c, u, d) = patch(c, u, d; content_type = "application/json")

const DrfgBasicSerializer = ModelSerializer(DrfgBasic; fields = :__all__)

@testset "REST framework views: generic views (DRF's test_generics, #536)" begin
    port_block() do
        for t in ("foo", "bar", "baz", "filtered out")
            create(DrfgBasic; text = t)
        end
        rows() = [Dict("id" => o.id, "text" => o.text) for o in objects(DrfgBasic) if o.text != "filtered out"]
        # (DRF's RootView, InstanceView and SlugBasedInstanceView)
        root = ListCreateAPIView(DrfgBasic; serializer = DrfgBasicSerializer)
        instance = RetrieveUpdateDestroyAPIView(DrfgBasic; queryset = exclude(objects(DrfgBasic); text = "filtered out"),
                                                serializer = DrfgBasicSerializer)
        slugged = RetrieveUpdateDestroyAPIView(DrfgSlugBased; lookup = :slug,
                                               serializer = ModelSerializer(DrfgSlugBased; fields = [:text, :slug],
                                                                            slug = serializers.ReadOnlyField()))
        inclusive = (qs, req, view) -> filter(qs; text = "foo")
        exclusive = (qs, req, view) -> filter(qs; text = "other")
        root_in = ListCreateAPIView(DrfgBasic; serializer = DrfgBasicSerializer, filter_backends = [inclusive])
        root_ex = ListCreateAPIView(DrfgBasic; serializer = DrfgBasicSerializer, filter_backends = [exclusive])
        inst_ex = RetrieveUpdateDestroyAPIView(DrfgBasic; serializer = DrfgBasicSerializer, filter_backends = [exclusive])
        inst_in = RetrieveUpdateDestroyAPIView(DrfgBasic; serializer = DrfgBasicSerializer, filter_backends = [inclusive])
        # (TestOverriddenGetObject: no queryset, the object found by get_object)
        overridden = RetrieveUpdateDestroyAPIView(; serializer = DrfgBasicSerializer,
                                                  get_object = view -> get_object_or_404(objects(DrfgBasic), Q(id = parse(Int, string(view.kwargs[:pk])))))
        # (regression test for DRF's #285: an auto_now_add field left out of the serializer)
        comments = ListCreateAPIView(DrfgComment; serializer = ModelSerializer(DrfgComment; exclude = [:created]))
        # (DynamicSerializerView: get_serializer_class by the request's method)
        dynamic = ListCreateAPIView(DrfgTwoField; get_serializer = (req, action) ->
            req.method == "POST" ? ModelSerializer(DrfgTwoField; fields = [:field_b]) : ModelSerializer(DrfgTwoField; fields = :__all__))
        ids = [o.id for o in objects(DrfgBasic)]
        foo, filtered = ids[1], ids[4]
        override_settings(ROOT_URLCONF = [path("root/", root), path("instance/<str:pk>/", instance), path("slug/<str:slug>/", slugged),
                                          path("rin/", root_in), path("rex/", root_ex), path("iex/<int:pk>/", inst_ex),
                                          path("iin/<int:pk>/", inst_in), path("over/<int:pk>/", overridden), path("comments/", comments),
                                          path("dyn/", dynamic)]) do
            c = Client()
            # TestRootView
            r = get(c, "/root/")
            @test r.status == 200 && drfg_json(r) == vcat(rows(), [Dict("id" => filtered, "text" => "filtered out")])
            @test head(c, "/root/").status == 200
            r = drfg_post(c, "/root/", Dict("text" => "foobar"))
            @test r.status == 201 && drfg_json(r)["text"] == "foobar"
            created = get_object_or_404(objects(DrfgBasic), Q(id = drfg_json(r)["id"]))
            @test created.text == "foobar"
            r = drfg_put(c, "/root/", Dict("text" => "foobar"))
            @test r.status == 405 && drfg_json(r) == Dict("detail" => "Method \"PUT\" not allowed.")
            r = delete(c, "/root/")
            @test r.status == 405 && drfg_json(r) == Dict("detail" => "Method \"DELETE\" not allowed.")
            r = drfg_post(c, "/root/", Dict("id" => 999, "text" => "foobar2"))         # (test_post_cannot_set_id)
            @test r.status == 201 && drfg_json(r)["id"] != 999 && !exists(filter(DrfgBasic; id = 999))
            r = drfg_post(c, "/root/", Dict("text" => "foobar"^100))
            @test r.status == 400 && drfg_json(r)["text"] == ["Ensure this field has no more than 100 characters."]
            # TestInstanceView
            r = get(c, "/instance/$foo/")
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "foo")
            r = drfg_post(c, "/instance/$foo/", Dict("text" => "foobar"))
            @test r.status == 405 && drfg_json(r) == Dict("detail" => "Method \"POST\" not allowed.")
            r = drfg_put(c, "/instance/$foo/", Dict("text" => "foobar"))
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "foobar")
            @test get_object_or_404(objects(DrfgBasic), Q(id = foo)).text == "foobar"
            r = drfg_patch(c, "/instance/$foo/", Dict("text" => "patched"))
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "patched")
            # (a PUT's or PATCH's form, urlencoded or multipart, read by the parsers, though req.POST is only a POST's: #592)
            r = put(c, "/instance/$foo/", Dict("text" => "formput"))
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "formput")
            mp, mct = Juango.multipart_body(Dict("text" => "multipatch"))
            r = patch(c, "/instance/$foo/", mp; content_type = mct)
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "multipatch")
            r = drfg_patch(c, "/instance/$foo/", Dict("text" => "patched"))
            @test r.status == 200
            r = drfg_put(c, "/instance/$foo/", Dict("id" => 999, "text" => "foo"))      # (test_put_cannot_set_id)
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "foo")
            @test get(c, "/instance/a/").status == 404                                   # (an incorrect pk type: 404, not 500)
            r = drfg_put(c, "/instance/$filtered/", Dict("text" => "foo"))               # (filtered out: not found, nothing created)
            @test r.status == 404 && count(filter(DrfgBasic; text = "foo")) == 1
            r = drfg_patch(c, "/instance/999999/", Dict("text" => "foobar"))             # (PATCH doesn't create)
            @test r.status == 404 && !exists(filter(DrfgBasic; id = 999999))
            r = delete(c, "/instance/$(ids[2])/")
            @test r.status == 204 && isempty(r.body) && !exists(filter(DrfgBasic; id = ids[2]))
            r = drfg_put(c, "/instance/$(ids[2])/", Dict("text" => "foobar"))            # (test_put_to_deleted_instance: 404, not created)
            @test r.status == 404 && !exists(filter(DrfgBasic; id = ids[2]))
            # a lookup field of its own
            s = create(DrfgSlugBased; text = "slugged", slug = "the-slug")
            @test drfg_json(get(c, "/slug/the-slug/")) == Dict("text" => "slugged", "slug" => "the-slug")
            @test get(c, "/slug/nope/").status == 404
            # TestOverriddenGetObject
            r = get(c, "/over/$foo/")
            @test r.status == 200 && drfg_json(r) == Dict("id" => foo, "text" => "foo")
            @test get(c, "/over/999999/").status == 404
            # TestCreateModelWithAutoNowAddField
            r = drfg_post(c, "/comments/", Dict("email" => "foobar@example.com", "content" => "foobar"))
            @test r.status == 201 && first(objects(DrfgComment)).content == "foobar"
            # TestFilterBackendAppliedToViews
            @test drfg_json(get(c, "/rin/")) == [Dict("id" => foo, "text" => "foo")]
            @test drfg_json(get(c, "/rex/")) == []
            r = get(c, "/iex/$foo/")
            @test r.status == 404 && drfg_json(r) == Dict("detail" => "No DrfgBasic matches the given query.")
            @test drfg_json(get(c, "/iin/$foo/")) == Dict("id" => foo, "text" => "foo")
            # (the serializer by method: POST writes field_b only, GET shows both)
            r = drfg_post(c, "/dyn/", Dict("field_a" => "a", "field_b" => "b"))
            @test r.status == 201 && drfg_json(r) == Dict("field_b" => "b")
            @test drfg_json(get(c, "/dyn/"))[1] == Dict("id" => first(objects(DrfgTwoField)).id, "field_a" => "", "field_b" => "b")
            # OPTIONS: the serializer's fields for POST, the methods in Allow
            r = options(c, "/root/")
            @test r.status == 200 && haskey(drfg_json(r)["actions"], "POST") && occursin("POST", Juango.getheader(r, "Allow"))
        end
    end
end

@testset "REST framework views: actions and methods of one's own, GenericAPIView's methods (#536)" begin
    port_block() do
        for t in ("a1", "a2", "a3", "b1")
            create(DrfgBasic; text = t)
        end
        calls = Any[]
        # (DRF's ApiViewsTests: the method calls the view's own action)
        mock_create = CreateAPIView(DrfgBasic; create = req -> (push!(calls, (:create, request_data(req))); JsonResponse(Dict("ok" => 1); status = 201)))
        mock_destroy = DestroyAPIView(DrfgBasic; destroy = (req, pk) -> (push!(calls, (:destroy, pk)); HttpResponse(""; status = 204)))
        mock_update = RetrieveUpdateAPIView(DrfgBasic; serializer = DrfgBasicSerializer,
                                            retrieve = (req, pk) -> (push!(calls, (:retrieve, pk, current_view(req).action)); Dict("pk" => pk)),
                                            update = (req, pk) -> (push!(calls, (:update, pk)); Dict("updated" => pk)),
                                            partial_update = (req, pk) -> (push!(calls, (:partial_update, pk)); Dict("patched" => pk)))
        # a list of one's own with the view's queryset, filters, pagination and serializer
        own_list = ListAPIView(DrfgBasic; serializer = DrfgBasicSerializer, pagination = PageNumberPagination(page_size = 2),
                               filter_queryset = (qs, req) -> filter(qs; text__startswith = "a"),
                               list = req -> begin
                                   qs = filter_queryset(req, get_queryset(req))
                                   page = paginate_queryset(req, qs)
                                   get_paginated_response(req, [uppercase(d["text"]) for d in get_serializer(req, page; many = true).data])
                               end)
        # GenericAPIView with methods of its own (and DRF's APIView, without a model)
        echo = GenericAPIView(; get = req -> Dict("q" => get(query_params(req), "q", nothing)),
                              post = req -> JsonResponse(Dict("got" => request_data(req)); status = 201),
                              permissions = [IsAuthenticatedOrReadOnly()])
        withkw = GenericAPIView(DrfgBasic; serializer = DrfgBasicSerializer,
                                get = (req; pk) -> get_serializer(req, get_object(req)).data)
        noser = GenericAPIView(DrfgBasic; get = req -> get_serializer(req).data)
        a1 = first(filter(DrfgBasic; text = "a1"))
        override_settings(ROOT_URLCONF = [path("create/", mock_create), path("destroy/<int:pk>/", mock_destroy),
                                          path("update/<int:pk>/", mock_update), path("own/", own_list), path("echo/", echo),
                                          path("kw/<int:pk>/", withkw), path("noser/", noser)]) do
            c = Client()
            r = drfg_post(c, "/create/", Dict("text" => "x"))
            @test r.status == 201 && calls[end] == (:create, Dict("text" => "x"))
            @test delete(c, "/destroy/7/").status == 204 && calls[end] == (:destroy, "7")
            @test drfg_json(get(c, "/update/8/")) == Dict("pk" => "8") && calls[end] == (:retrieve, "8", :retrieve)
            @test drfg_json(drfg_put(c, "/update/8/", Dict())) == Dict("updated" => "8") && calls[end] == (:update, "8")
            @test drfg_json(drfg_patch(c, "/update/8/", Dict())) == Dict("patched" => "8") && calls[end] == (:partial_update, "8")
            @test delete(c, "/update/8/").status == 405
            pg = drfg_json(get(c, "/own/"))
            @test pg["count"] == 3 && pg["results"] == ["A1", "A2"] && pg["next"] == "http://testserver/own/?page=2"
            @test drfg_json(get(c, "/own/?page=2"))["results"] == ["A3"] && get(c, "/own/?page=3").status == 404
            # request.data and query_params; the view's permissions
            @test drfg_json(get(c, "/echo/?q=hi")) == Dict("q" => "hi")
            r = drfg_post(c, "/echo/", Dict("a" => [1, 2]))
            @test r.status == 403 && drfg_json(r)["detail"] == "Authentication credentials were not provided."
            force_login!(c, root_user())
            r = drfg_post(c, "/echo/", Dict("a" => [1, 2]))
            @test r.status == 201 && drfg_json(r) == Dict("got" => Dict("a" => [1, 2]))
            r = post(c, "/echo/", Dict("name" => "form"))
            @test r.status == 201 && drfg_json(r) == Dict("got" => Dict("name" => "form"))
            r = post(c, "/echo/", "<x/>"; content_type = "application/xml")
            @test r.status == 415
            @test put(c, "/echo/", "").status == 405
            # a method given the URL's arguments
            @test drfg_json(get(c, "/kw/$(a1.id)/")) == Dict("id" => a1.id, "text" => "a1")
            # (TestSerializer.test_serializer_class_not_provided)
            @test_logs (:error, r"Internal Server Error") match_mode = :any (@test get(c, "/noser/").status == 500)
            @test_throws "should either include a `serializer`" JuangoREST.serializer_class(JuangoREST.ViewContext(noser.viewset, :get))
        end
        # what a view needs, said when it's made
        @test_throws "needs a model or a queryset" ListAPIView(; serializer = DrfgBasicSerializer)
        @test_throws "no method to answer" GenericAPIView(DrfgBasic; serializer = DrfgBasicSerializer)
        @test_throws "unknown action" GenericViewSet(DrfgBasic; actions = [:frobnicate])
    end
end

@testset "REST framework views: GenericViewSet and ViewSet (DRF's test_viewsets, #536)" begin
    port_block() do
        for t in ("v1", "v2")
            create(DrfgBasic; text = t)
        end
        v1 = first(filter(DrfgBasic; text = "v1"))
        seen = Any[]
        # (DRF's BasicViewSet and ActionViewSet: GenericViewSet with list and retrieve of its own, and actions)
        basic = GenericViewSet(DrfgBasic; list = req -> Dict("ACTION" => "LIST"))
        actions = GenericViewSet(DrfgBasic; serializer = DrfgBasicSerializer,
                                 list = req -> (push!(seen, current_view(req).action); [d["text"] for d in get_serializer(req, get_queryset(req); many = true).data]),
                                 retrieve = (req, pk) -> (push!(seen, current_view(req).action); get_serializer(req, get_object(req)).data))
        action!(actions, "list_action") do req
            push!(seen, current_view(req).action); Dict("list_action" => true)
        end
        action!(actions, "custom_list_action"; url_name = "list-custom") do req
            Dict("custom" => true)
        end
        action!(actions, "detail_action"; detail = true) do req, obj
            Dict("detail_of" => obj.text)
        end
        # mixins picked: list and retrieve built in, nothing else
        mixed = GenericViewSet(DrfgBasic; serializer = DrfgBasicSerializer, actions = [:list, :retrieve])
        # DRF's ViewSet: no model, handlers of its own
        store = Dict("1" => "one", "2" => "two")
        plain = ViewSet(; list = req -> sort!(collect(values(store))),
                        retrieve = (req, pk) -> haskey(store, pk) ? Dict("pk" => pk, "name" => store[pk]) : throw(NotFound()),
                        create = req -> (d = request_data(req); store[string(d["pk"])] = d["name"]; JsonResponse(d; status = 201)),
                        destroy = (req, pk) -> (delete!(store, pk); HttpResponse(""; status = 204)),
                        permissions = [IsAuthenticatedOrReadOnly()], lookup_value_regex = "[0-9]+")
        action!(plain, "shout"; detail = true) do req, pk
            Dict("shout" => uppercase(store[pk]))
        end
        @test_throws "`basename` argument not specified" add_viewset!(API(), "plain", plain)
        api = API(title = "Views")
        add_viewset!(api, "basic", basic)
        add_viewset!(api, "actions", actions; basename = "actions")
        add_viewset!(api, "mixed", mixed; basename = "mixed")
        add_viewset!(api, "plain", plain; basename = "plain")
        # (one viewset per basename, as DRF's router)
        @test_throws "is already registered" add_viewset!(api, "basic2", basic)
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            c = Client()
            @test drfg_json(get(c, "/api/basic")) == Dict("ACTION" => "LIST")
            @test head(c, "/api/basic").status == 200                          # (test_head_request_against_viewset)
            @test drfg_json(drfg_post(c, "/api/basic", Dict())) == Dict("detail" => "Method \"POST\" not allowed.")
            @test get(c, "/api/basic/1").status == 405 || get(c, "/api/basic/1").status == 404
            @test drfg_json(get(c, "/api/actions")) == ["v1", "v2"] && seen[end] == :list
            @test drfg_json(get(c, "/api/actions/$(v1.id)")) == Dict("id" => v1.id, "text" => "v1") && seen[end] == :retrieve
            @test get(c, "/api/actions/999999").status == 404
            @test drfg_json(get(c, "/api/actions/list_action")) == Dict("list_action" => true) && seen[end] == :list_action
            @test drfg_json(get(c, "/api/actions/custom_list_action")) == Dict("custom" => true)
            @test drfg_json(get(c, "/api/actions/$(v1.id)/detail_action")) == Dict("detail_of" => "v1")
            @test drfg_put(c, "/api/actions/$(v1.id)", Dict("text" => "x")).status == 405
            @test length(drfg_json(get(c, "/api/mixed"))) == 2 && drfg_json(get(c, "/api/mixed/$(v1.id)"))["text"] == "v1"
            @test drfg_post(c, "/api/mixed", Dict("text" => "x")).status == 405
            # the plain ViewSet
            @test drfg_json(get(c, "/api/plain")) == ["one", "two"]
            @test drfg_json(get(c, "/api/plain/2")) == Dict("pk" => "2", "name" => "two")
            @test get(c, "/api/plain/9").status == 404 && get(c, "/api/plain/abc").status == 404     # (lookup_value_regex)
            @test drfg_json(get(c, "/api/plain/1/shout")) == Dict("shout" => "ONE")
            @test drfg_post(c, "/api/plain", Dict("pk" => 3, "name" => "three")).status == 403
            force_login!(c, root_user())
            r = drfg_post(c, "/api/plain", Dict("pk" => 3, "name" => "three"))
            @test r.status == 201 && store["3"] == "three"
            @test delete(c, "/api/plain/3").status == 204 && !haskey(store, "3")
            @test drfg_patch(c, "/api/plain/1", Dict()).status == 405
            # the API root lists them
            root = drfg_json(get(c, "/api/"))
            @test root["plain"] == "http://testserver/api/plain" && root["actions"] == "http://testserver/api/actions"
            @test drfg_json(options(c, "/api/plain"))["name"] == "Plain List"
        end
    end
end

@testset "REST framework views: policies and request data on typed routes (#536)" begin
    port_block() do
        api = API(title = "Typed")
        route!(api, "POST", "/echo"; permissions = [IsAuthenticated()], throttles = [AnonRateThrottle("1/min")]) do req
            Dict("data" => request_data(req), "q" => get(query_params(req), "q", nothing))
        end
        override_settings(ROOT_URLCONF = [path("api/", api_urls(api))]) do
            c = Client()
            r = drfg_post(c, "/api/echo", Dict("a" => 1))
            @test r.status in (401, 403)
            force_login!(c, root_user())
            r = drfg_post(c, "/api/echo?q=z", Dict("a" => 1))
            @test r.status == 200 && drfg_json(r) == Dict("data" => Dict("a" => 1), "q" => "z")
        end
    end
end
