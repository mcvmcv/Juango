# The v3 snippets API (src/api/snippets_v3.jl), with Wagtail's tests ported from wagtail/snippets/tests/test_api_v3
# (test_listing, test_detail, test_create, test_update, test_delete, test_revisions, test_actions, test_workflow) and
# the token's from wagtail/api/v3/tests. Wagtail's test classes are the testsets, their test methods comments. Left
# out: tags (JuangoCMS's Advert has none), StreamFields and child relations in writes, translations (?locale,
# copy_for_translation), the OpenAPI schema and `api_base_form_class`. UUIDSnippetWithRelations is SxV3Tests.SxV3RichSnippet
# (no StreamField). Helpers are named sx_v3_.
# julia --project=test lib/JuangoCMS/test/cms_api_snippets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(WF_SETUP_DONE) || include(joinpath(@__DIR__, "cms_workflows_setup.jl"))

module SxV3Tests
using Juango, JuangoCMS
"Wagtail's UUIDSnippetWithRelations, less its StreamField: a UUID key, a rich text field with few features, an image."
@model struct SxV3RichSnippet
    text = CharField(max_length = 255)
    subtitle = CharField(max_length = 255, blank = true)
    intro = CharField(max_length = 255, blank = true)
    rich_body = RichTextField(blank = true, features = ["image", "italic", "link", "embed"])
    feed_image = ForeignKey(JuangoCMS.Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_sxv3_richsnippet", pk = :uuid, verbose_name = "rich snippet")
end
Juango.tattr(s::SxV3RichSnippet, ::Val{:display_text}) = isempty(s.subtitle) ? s.text : "$(s.text) ($(s.subtitle))"
JuangoCMS.model_panels(::Type{SxV3RichSnippet}) = Any[:text, :subtitle, :intro, :rich_body, :feed_image]
# (`intro` is a field left out of api_fields; `subtitle` is listed but not writable; `display_text` is a property)
JuangoCMS.api_fields(::Type{SxV3RichSnippet}) =
    Any[APIField("text"; writable = true), APIField("subtitle"), APIField("display_text"), APIField("rich_body"; writable = true),
        APIField("feed_image"; writable = true)]
end # module SxV3Tests

redirect_stdout(devnull) do
    ms = Any[SxV3Tests.SxV3RichSnippet]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
register_snippet(SxV3Tests.SxV3RichSnippet)
Juango.update_permissions!(Any[SxV3Tests.SxV3RichSnippet])

# (Wagtail's testapp api_fields)
JuangoCMS.api_fields(::Type{CT.Advert}) = Any[APIField("url"; writable = true), APIField("text"; writable = true)]
JuangoCMS.api_fields(::Type{ST.AdvertWithCustomPrimaryKey}) = Any[APIField("url"; writable = true), APIField("text"; writable = true)]
JuangoCMS.api_fields(::Type{ST.FullFeaturedSnippet}) =
    Any[APIField("text"; writable = true), APIField("country_code"; writable = true), APIField("some_number"; writable = true)]

JuangoCMS.api_fields(::Type{ST.DraftStateCustomPrimaryKeyModel}) = Any[APIField("text"; writable = true)]
sx_v3_image() = create(Image; title = "Test image", file = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (255, 255, 255, 255)));
                                                                       content_type = "image/png"))

const SX_V3_URLCONF = Any[Juango.path("api/v3/", cms_api_v3_urls()), CMS_URLCONF...]
const SX_V3_QUOTABLE_PK = "Q?/x%y"

"A block of the API's tests: the snippets' and workflows' block, with the API mounted."
sx_v3_block(f; kw...) = wf_block(; ROOT_URLCONF = SX_V3_URLCONF, kw...) do
    get_for_model(SxV3Tests.SxV3RichSnippet)
    f()
end
"A client whose requests carry a new token of the user (Wagtail's `authorize`); `nothing`: no token."
sx_v3_client(::Nothing) = Client()
function sx_v3_client(user)
    _, plaintext = create_api_token!(; user = user, name = "test token")
    Client(; headers = Dict("Authorization" => "Bearer " * plaintext))
end
"A superuser's client (Wagtail's `self.login()`)."
sx_v3_superclient() = (u = cms_user("sx-v3-super"; superuser = true); (sx_v3_client(u), u))
"A user with exactly these permissions (codenames of models of the cmstests app), and their client."
function sx_v3_user(username, codenames...)
    u = cms_user(username)
    for code in codenames
        Juango.add!(u.user_permissions, get(objects(Juango.Permission); content_type__app_label = "cmstests", codename = code))
    end
    u
end
sx_v3_label(@nospecialize(T)) = Juango.model_label(T)
sx_v3_url(name; kw...) = reverse_url("cmsapi_v3:" * name; kw...)
sx_v3_list_url(@nospecialize(T)) = sx_v3_url("list_snippets"; type = sx_v3_label(T))
sx_v3_detail_url(@nospecialize(T), pk) = sx_v3_url("detail_snippet"; type = sx_v3_label(T), pk = Juango.Admin.admin_quote(string(pk)))
sx_v3_json(r) = Juango.JSON.parse(text(r))
sx_v3_post(c, url, data = Dict{String,Any}()) = Juango.body_request(c, "POST", url, Juango.JSON.json(data); content_type = "application/json")
sx_v3_patch(c, url, data) = patch(c, url, Juango.JSON.json(data); content_type = "application/json")
sx_v3_reload(o) = get(objects(typeof(o)); pk = o.pk)
"The log entries' actions of an object, oldest first (Wagtail's `assert_log_actions`)."
sx_v3_actions(o; since = nothing) =
    String[e.action for e in order_by(since === nothing ? sx_v3_log_entries(o) : filter(sx_v3_log_entries(o); timestamp__gte = since), "timestamp", "id")]
sx_v3_log_entries(o) = filter(objects(ModelLogEntry); content_type_id = get_for_model(typeof(o); for_concrete_model = false).id,
                            object_id = Juango.pk_string(o))

"""
Wagtail's `assert_problem_response`: the status, the problem+json type, the members; `detail_contains`; each of
`errors` a subset of the response's error at its place. Returns the content.
"""
function sx_v3_problem(r; status, detail_contains = nothing, errors = nothing)
    ok = r.status == status && Juango.getheader(r, "Content-Type") == "application/problem+json"
    ok || println("sx_v3_problem: expected $status, got ", r.status, " ", Juango.getheader(r, "Content-Type"), ": ", first(text(r), 300))
    ok || return (@test r.status == status && Juango.getheader(r, "Content-Type") == "application/problem+json"; nothing)
    d = sx_v3_json(r)
    @test d["status"] == status && haskey(d, "title") && haskey(d, "type") && haskey(d, "detail")
    detail_contains === nothing || @test occursin(detail_contains, d["detail"])
    if errors !== nothing
        @test all(((i, e),) -> i <= length(d["errors"]) && all(((k, v),) -> get(d["errors"][i], k, missing) == v, pairs(e)), enumerate(errors))
    end
    d
end

"""
Wagtail's TestV3SnippetWorkflowBase: submitter (Editors, may change), moderator (Moderators, may change and publish),
a bare approver (in a group of the tasks only), a superuser; a two-task workflow on FullFeaturedSnippet and a draft snippet
with a revision. `f(t)` gets them.
"""
function sx_v3_workflow_block(f; kw...)
    sx_v3_block(; kw...) do
        submitter = cms_user("submitter"; groups = ["Editors"])
        moderator = cms_user("moderator"; groups = ["Moderators"])
        moderator.first_name = "Mod"; moderator.last_name = "Erator"; save!(moderator)
        bare = cms_user("bare-approver")
        bare_group = create(Juango.Group; name = "Bare approvers")
        Juango.add!(bare.groups, bare_group)
        superuser = cms_user("superuser"; superuser = true)
        workflow = create(Workflow; name = "test_workflow")
        tasks = [create(GroupApprovalTask; name = "test_task_$i") for i in 1:2]
        for (i, task) in enumerate(tasks)
            for g in filter(objects(Juango.Group); name__in = ["Moderators", "Bare approvers"])
                Juango.add!(task.groups, g)
            end
            create(WorkflowTask; workflow = workflow, task_id = task.id, sort_order = i)
        end
        T = ST.FullFeaturedSnippet
        create(WorkflowContentType; workflow = workflow, content_type = get_for_model(T; for_concrete_model = false))
        snippet = create(T; text = "Hello world!", live = false)
        save_revision!(snippet; user = submitter)
        for code in ("change_fullfeaturedsnippet",)
            Juango.add!(submitter.user_permissions, get(objects(Juango.Permission); content_type__app_label = "cmstests", codename = code))
        end
        for code in ("change_fullfeaturedsnippet", "publish_fullfeaturedsnippet")
            Juango.add!(moderator.user_permissions, get(objects(Juango.Permission); content_type__app_label = "cmstests", codename = code))
        end
        outsider = cms_user("outsider")
        clients = Dict{Any,Any}(nothing => Client())
        for (k, u) in (:submitter => submitter, :moderator => moderator, :bare => bare, :superuser => superuser, :outsider => outsider)
            clients[k] = sx_v3_client(u)
        end
        f((; submitter, moderator, bare, superuser, outsider, workflow, tasks, snippet, clients, model = T))
    end
end
sx_v3_wf_post(t, who, transition, obj, data = Dict{String,Any}()) =
    sx_v3_post(t.clients[who], sx_v3_url("snippets_actions_workflow_$transition"; type = "cmstests.FullFeaturedSnippet",
                                         pk = Juango.Admin.admin_pk(obj)), data)
sx_v3_wf_snippet(t, text) = (s = create(t.model; text = text, live = false); save_revision!(s; user = t.submitter); s)
sx_v3_wf_state_error(r, msg) = sx_v3_problem(r; status = 422, detail_contains = "Validation failed",
                                              errors = [Dict("type" => "workflow_state_error", "msg" => msg)])

@testset "v3 snippets API" begin

# --- tokens -------------------------------------------------------------------------------------------------------------------

@testset "TestAPIToken" begin
    sx_v3_block() do
        u = cms_user("sx-v3-tokens")
        t, plaintext = create_api_token!(; user = u, name = "CI")
        # (the format: wagtail_ + a secret + a checksum; only a digest and a prefix are kept)
        @test startswith(plaintext, "wagtail_") && length(plaintext) == length("wagtail_") + 27 + 6
        @test validate_api_token_format(plaintext)
        @test !validate_api_token_format(plaintext[1:(end - 1)] * (plaintext[end] == 'a' ? 'b' : 'a'))
        @test !validate_api_token_format("nope_" * plaintext[6:end])
        @test t.key_hash == hash_api_token(plaintext) && t.key_hash != plaintext && t.prefix == plaintext[1:12]
        @test generate_api_token() != generate_api_token()
        url = sx_v3_list_url(CT.Advert)
        c = Client(; headers = Dict("Authorization" => "Bearer " * plaintext))
        @test get(c, url).status == 403                # (authenticated, no permission)
        # (last_used_at is set, at most once a minute)
        @test get(objects(APIToken); pk = t.pk).last_used_at !== nothing
        # a session doesn't authenticate
        c2 = Client(); cms_login(c2)
        sx_v3_problem(get(c2, url); status = 401, detail_contains = "Unauthorized")
        # nor a malformed or unknown token
        sx_v3_problem(get(Client(; headers = Dict("Authorization" => "Bearer wagtail_nope")), url); status = 401)
        sx_v3_problem(get(Client(; headers = Dict("Authorization" => "Token " * plaintext)), url); status = 401)
        # a revoked token, or an inactive user's
        revoke_api_token!(t)
        sx_v3_problem(get(c, url); status = 401)
        t2, p2 = create_api_token!(; user = u, name = "CI 2")
        u.is_active = false; save!(u)
        sx_v3_problem(get(Client(; headers = Dict("Authorization" => "Bearer " * p2)), url); status = 401)
        # a token made under a key now in SECRET_KEY_FALLBACKS still works
        su = cms_user("sx-v3-tokens-su"; superuser = true)
        t3, p3 = create_api_token!(; user = su, name = "old key")
        override_settings(; SECRET_KEY = "a-new-secret-key-for-the-test", SECRET_KEY_FALLBACKS = [Juango.settings.SECRET_KEY]) do
            @test get(Client(; headers = Dict("Authorization" => "Bearer " * p3)), url).status == 200
        end
    end
end

# --- listing (test_listing.py) -------------------------------------------------------------------------------------------------

@testset "TestV3SnippetListing" begin
    sx_v3_block() do
        create(CT.Advert; text = "Advert 1"); create(CT.Advert; text = "Advert 2")
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(CT.Advert)
        # test_anonymous_returns_401
        sx_v3_problem(get(Client(), url); status = 401, detail_contains = "Unauthorized")
        # test_authenticated_returns_200
        r = get(c, url)
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        # test_response_fields
        d = sx_v3_json(r)
        @test haskey(d, "count") && haskey(d, "items")
        @test all(i -> Set(keys(i)) == Set(["id", "url", "text", "meta"]), d["items"])
        @test d["items"][1]["meta"]["type"] == "cmstests.Advert"
        # test_count_matches_database
        @test d["count"] == count(objects(CT.Advert))
        # test_detail_url_resolves_for_quotable_pk
        create(ST.AdvertWithCustomPrimaryKey; advert_id = SX_V3_QUOTABLE_PK, text = "Advert 1")
        r = get(c, sx_v3_list_url(ST.AdvertWithCustomPrimaryKey))
        @test r.status == 200
        detail_url = sx_v3_json(r)["items"][1]["meta"]["detail_url"]
        @test detail_url !== nothing && startswith(detail_url, "http://")
        r = get(c, replace(detail_url, r"^https?://[^/]+" => ""))
        @test r.status == 200 && sx_v3_json(r)["advert_id"] == SX_V3_QUOTABLE_PK
        # test_user_with_any_permission_can_list
        @test get(sx_v3_client(sx_v3_user("viewer", "view_advert")), url).status == 200
        # test_user_without_any_permission_gets_403
        sx_v3_problem(get(sx_v3_client(sx_v3_user("noperms")), url); status = 403, detail_contains = "Permission denied")
        # test_unknown_type_returns_422
        sx_v3_problem(get(c, sx_v3_url("list_snippets"; type = "cmstests.NotASnippet")); status = 422, detail_contains = "Validation failed",
                      errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
        # (a snippet model without api_fields isn't served)
        sx_v3_problem(get(c, sx_v3_list_url(ST.AdvertWithTabbedInterface)); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
    end
end

@testset "TestV3SnippetListingPagination" begin
    sx_v3_block() do
        adverts = [create(CT.Advert; text = "Advert $i") for i in 0:24]
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(CT.Advert)
        ids(d) = [i["id"] for i in d["items"]]
        # test_default_limit_is_20
        d = sx_v3_json(get(c, url))
        @test length(d["items"]) == 20 && d["count"] == 25
        # test_offset_and_limit_return_expected_slice
        @test ids(sx_v3_json(get(c, url; data = Dict("offset" => 3, "limit" => 2)))) == [a.pk for a in adverts][4:5]
        # test_offset_beyond_count_returns_empty_items
        d = sx_v3_json(get(c, url; data = Dict("offset" => 100)))
        @test d["count"] == 25 && isempty(d["items"])
        override_settings(; WAGTAILAPI_LIMIT_MAX = 5) do
            # test_limit_max_enforced
            sx_v3_problem(get(c, url; data = Dict("limit" => 10)); status = 400, detail_contains = "limit cannot be higher than 5")
            # test_limit_within_max
            @test length(sx_v3_json(get(c, url; data = Dict("limit" => 5)))["items"]) <= 5
        end
        # (a limit that isn't a number)
        sx_v3_problem(get(c, url; data = Dict("limit" => "abc")); status = 422, errors = [Dict("type" => "int_parsing", "loc" => ["query", "limit"])])
    end
end

@testset "TestV3SnippetListingFieldFilter" begin
    sx_v3_block() do
        zebra = create(CT.Advert; text = "Zebra", url = "https://a.example.com")
        apple = create(CT.Advert; text = "Apple", url = "https://b.example.com")
        mango = create(CT.Advert; text = "Mango", url = "https://a.example.com")
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(CT.Advert)
        ids(r) = [i["id"] for i in sx_v3_json(r)["items"]]
        # test_filtering_exact_filter
        @test ids(get(c, url; data = Dict("text" => "Apple"))) == [apple.pk]
        # test_filtering_on_pk
        @test ids(get(c, url; data = Dict("id" => apple.pk))) == [apple.pk]
        # test_filtering_multiple_fields
        @test Set(ids(get(c, url; data = Dict("url" => "https://a.example.com")))) == Set([zebra.pk, mango.pk])
        # test_filtering_unknown_field_ignored
        @test sx_v3_json(get(c, url; data = Dict("not_a_field" => "abc")))["count"] == 3
        # test_filtering_id_int_validation
        sx_v3_problem(get(c, url; data = Dict("id" => "abc")); status = 422, detail_contains = "Validation failed",
                      errors = [Dict("type" => "value_error", "loc" => ["id"],
                                     "msg" => "Field filter error, 'abc' is not a valid value for id. (Field 'id' expected a number but got 'abc'.)")])
        # test_text_field_containing_null_bytes_gives_error
        sx_v3_problem(get(c, url; data = Dict("text" => "\0")); status = 422, errors = [Dict("type" => "value_error", "loc" => ["text"])])
    end
end

@testset "TestV3SnippetListingOrdering" begin
    sx_v3_block() do
        zebra = create(CT.Advert; text = "Zebra"); apple = create(CT.Advert; text = "Apple"); mango = create(CT.Advert; text = "Mango")
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(CT.Advert)
        texts(r) = [i["text"] for i in sx_v3_json(r)["items"]]
        # (by the key by default)
        @test texts(get(c, url)) == ["Zebra", "Apple", "Mango"]
        # test_ordering_by_field / descending / multiple
        @test texts(get(c, url; data = Dict("order" => "text"))) == ["Apple", "Mango", "Zebra"]
        @test texts(get(c, url; data = Dict("order" => "-text"))) == ["Zebra", "Mango", "Apple"]
        @test texts(get(c, url; data = Dict("order" => "url,-id"))) == ["Mango", "Apple", "Zebra"]
        # test_ordering_random
        @test Set(texts(get(c, url; data = Dict("order" => "random")))) == Set(["Apple", "Mango", "Zebra"])
        # test_ordering_by_unknown_field_gives_error
        sx_v3_problem(get(c, url; data = Dict("order" => "not_a_field")); status = 422,
                      errors = [Dict("type" => "value_error", "msg" => "Value error, invalid fields for model Advert: ['not_a_field'].")])
        # test_ordering_random_with_offset_gives_error / with other fields
        sx_v3_problem(get(c, url; data = Dict("order" => "random", "offset" => 1)); status = 422,
                      errors = [Dict("msg" => "Value error, random ordering with offset is not supported.")])
        sx_v3_problem(get(c, url; data = Dict("order" => "random,text")); status = 422,
                      errors = [Dict("msg" => "Value error, random ordering cannot be combined with other fields.")])
    end
end

@testset "TestV3SnippetListingSearch" begin
    sx_v3_block() do
        c, _ = sx_v3_superclient()
        # (an unindexed model can't be searched)
        sx_v3_problem(get(c, sx_v3_list_url(CT.Advert); data = Dict("search" => "x")); status = 400, detail_contains = "is not indexed")
        override_settings(; WAGTAILAPI_SEARCH_ENABLED = false) do
            sx_v3_problem(get(c, sx_v3_list_url(CT.Advert); data = Dict("search" => "x")); status = 400, detail_contains = "search is disabled")
        end
    end
end

# --- detail (test_detail.py) ---------------------------------------------------------------------------------------------------

@testset "TestV3SnippetDetail" begin
    sx_v3_block() do
        advert = create(CT.Advert; text = "Advert 1", url = "https://example.com")
        c, _ = sx_v3_superclient()
        url = sx_v3_detail_url(CT.Advert, advert.pk)
        # test_anonymous_returns_401
        sx_v3_problem(get(Client(), url); status = 401)
        # test_detail_returns_correct_fields
        d = sx_v3_json(get(c, url))
        @test d["id"] == advert.pk && d["text"] == "Advert 1" && d["url"] == "https://example.com"
        @test d["meta"]["type"] == "cmstests.Advert" && d["meta"]["detail_url"] == "http://testserver" * url
        @test !haskey(d["meta"], "warnings")
        # test_user_without_any_permission_gets_403
        sx_v3_problem(get(sx_v3_client(sx_v3_user("noperms")), url); status = 403)
        # test_user_with_view_permission_can_view / test_user_with_change_permission_can_view
        @test get(sx_v3_client(sx_v3_user("viewer", "view_advert")), url).status == 200
        @test get(sx_v3_client(sx_v3_user("changer", "change_advert")), url).status == 200
        # test_unknown_pk_returns_404
        sx_v3_problem(get(c, sx_v3_detail_url(CT.Advert, 999999)); status = 404, detail_contains = "No Advert matches the given query.")
        # test_detail_with_quotable_pk
        create(ST.AdvertWithCustomPrimaryKey; advert_id = SX_V3_QUOTABLE_PK, text = "Quoted")
        r = get(c, sx_v3_detail_url(ST.AdvertWithCustomPrimaryKey, SX_V3_QUOTABLE_PK))
        @test r.status == 200 && sx_v3_json(r)["advert_id"] == SX_V3_QUOTABLE_PK
        # test_detail_url_uses_base_url_setting
        override_settings(; WAGTAILAPI_BASE_URL = "https://api.example.com") do
            @test sx_v3_json(get(c, url))["meta"]["detail_url"] == "https://api.example.com" * url
        end
    end
end

@testset "TestV3SnippetDetailWithRichText" begin
    sx_v3_block(; fixture = true) do
        T = SxV3Tests.SxV3RichSnippet
        s = create(T; text = "Hello", subtitle = "There", rich_body = "<p><i>Hi</i> <a linktype=\"page\" id=\"2\">home</a></p>")
        c, _ = sx_v3_superclient()
        url = sx_v3_detail_url(T, s.pk)
        d = sx_v3_json(get(c, url))
        # (the UUID key, the property, the field left out)
        @test d["id"] == string(s.pk) && d["display_text"] == "Hello (There)" && d["subtitle"] == "There" && !haskey(d, "intro")
        @test d["feed_image"] === nothing
        # test_default_output_is_db_html
        @test d["rich_body"] == "<p><i>Hi</i> <a linktype=\"page\" id=\"2\">home</a></p>"
        # test_html_output_expands_references
        @test occursin("<a href=\"/\">home</a>", sx_v3_json(get(c, url; data = Dict("rich_text_format" => "html")))["rich_body"])
        # test_invalid_format_is_422_problem_json
        sx_v3_problem(get(c, url; data = Dict("rich_text_format" => "nope")); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["query", "rich_text_format"])])
        # test_project_wide_default_setting
        override_settings(; WAGTAILAPI_RICH_TEXT_FORMAT = "html") do
            @test occursin("<a href=", sx_v3_json(get(c, url))["rich_body"])
        end
        # test_db_markdown_output_on_detail
        @test sx_v3_json(get(c, url; data = Dict("rich_text_format" => "db_markdown")))["rich_body"] |> strip == "*Hi* [home](wagtail://page?id=2)"
        # test_markdown_output_resolves_reference
        @test sx_v3_json(get(c, url; data = Dict("rich_text_format" => "markdown")))["rich_body"] |> strip == "*Hi* [home](/)"
        # (a foreign key: its key, its api fields, meta.type)
        img = sx_v3_image()
        s.feed_image = img; save!(s)
        @test sx_v3_json(get(c, url))["feed_image"] == Dict("id" => img.pk, "meta" => Dict("type" => "cms.Image"))
    end
end

@testset "TestV3SnippetDetailVersion" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        s = create(T; text = "Live", live = false)
        publish!(save_revision!(s))
        s = sx_v3_reload(s)
        s.text = "Draft"; save_revision!(s)
        c, _ = sx_v3_superclient()
        url = sx_v3_detail_url(T, s.pk)
        # test_version_draft_returns_latest_revision_content / test_version_defaults_to_live
        @test sx_v3_json(get(c, url; data = Dict("version" => "draft")))["text"] == "Draft"
        @test sx_v3_json(get(c, url))["text"] == "Live"
        # test_version_draft_ignored_for_non_draftstate_model
        a = create(CT.Advert; text = "Advert")
        @test sx_v3_json(get(c, sx_v3_detail_url(CT.Advert, a.pk); data = Dict("version" => "draft")))["text"] == "Advert"
        # test_user_with_change_permission_can_view_draft
        @test sx_v3_json(get(sx_v3_client(sx_v3_user("changer", "change_fullfeaturedsnippet")), url; data = Dict("version" => "draft")))["text"] == "Draft"
        # test_user_with_only_view_permission_gets_403
        cv = sx_v3_client(sx_v3_user("viewer", "view_fullfeaturedsnippet"))
        @test get(cv, url).status == 200
        sx_v3_problem(get(cv, url; data = Dict("version" => "draft")); status = 403)
        # test_version_invalid_value_gives_error
        sx_v3_problem(get(c, url; data = Dict("version" => "nope")); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["query", "version"], "msg" => "Input should be 'live' or 'draft'")])
    end
end

# --- create (test_create.py) ---------------------------------------------------------------------------------------------------

@testset "TestV3SnippetCreate" begin
    sx_v3_block() do
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(CT.Advert)
        # test_anonymous_returns_401
        sx_v3_problem(sx_v3_post(Client(), url, Dict("text" => "Hi")); status = 401)
        @test count(objects(CT.Advert)) == 0
        # test_superuser_can_create
        r = sx_v3_post(c, url, Dict("text" => "Hi", "url" => "https://example.com"))
        @test r.status == 201
        d = sx_v3_json(r)
        a = get(objects(CT.Advert); text = "Hi")
        @test d["id"] == a.pk && d["text"] == "Hi" && a.url == "https://example.com" && d["meta"]["type"] == "cmstests.Advert"
        # test_logs_create_action
        @test sx_v3_actions(a) == ["wagtail.create"]
        # test_user_without_add_permission_gets_403
        sx_v3_problem(sx_v3_post(sx_v3_client(sx_v3_user("noperms", "change_advert")), url, Dict("text" => "Nope")); status = 403)
        @test count(filter(objects(CT.Advert); text = "Nope")) == 0
        # test_user_with_add_permission_can_create
        @test sx_v3_post(sx_v3_client(sx_v3_user("adder", "add_advert")), url, Dict("text" => "Added")).status == 201
        # test_missing_required_field_returns_422
        sx_v3_problem(sx_v3_post(c, url, Dict("url" => "https://example.com")); status = 422, detail_contains = "Validation failed",
                      errors = [Dict("type" => "missing", "loc" => ["body", "data", "cmstests.Advert", "text"], "msg" => "Field required")])
        # (a form error: the field's own)
        sx_v3_problem(sx_v3_post(c, url, Dict("text" => "Bad URL", "url" => "not a url")); status = 422,
                      errors = [Dict("type" => "invalid", "loc" => ["url"])])
        # test_create_with_unknown_field_ignores_it
        @test sx_v3_post(c, url, Dict("text" => "Unknown", "not_a_field" => 1)).status == 201
        # test_meta_type_can_be_omitted / given
        @test sx_v3_post(c, url, Dict("text" => "Typed", "meta" => Dict("type" => "cmstests.Advert"))).status == 201
        # test_malformed_meta_type_returns_422
        sx_v3_problem(sx_v3_post(c, url, Dict("text" => "Mistyped", "meta" => Dict("type" => "cmstests.Other"))); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["body", "meta", "type"], "msg" => "Input should be 'cmstests.Advert'")])
        sx_v3_problem(sx_v3_post(c, url, Dict("text" => "Mistyped", "meta" => "cmstests.Advert")); status = 422,
                      errors = [Dict("type" => "dict_type", "loc" => ["body", "meta"])])
        # test_action_is_silently_ignored (not a draft-state model)
        @test sx_v3_post(c, url, Dict("text" => "Action", "meta" => Dict("action" => "publish"))).status == 201
        # (a body that isn't JSON, or isn't an object)
        sx_v3_problem(Juango.body_request(c, "POST", url, "{nope"; content_type = "application/json"); status = 422,
                      errors = [Dict("type" => "json_invalid")])
        sx_v3_problem(Juango.body_request(c, "POST", url, "[1]"; content_type = "application/json"); status = 422,
                      errors = [Dict("type" => "dict_type")])
    end
end

@testset "TestV3SnippetCreateWithRelations" begin
    sx_v3_block(; fixture = true) do
        T = SxV3Tests.SxV3RichSnippet
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(T)
        # test_create_with_uuid_primary_key
        r = sx_v3_post(c, url, Dict("text" => "Hello"))
        @test r.status == 201
        s = get(objects(T); text = "Hello")
        @test sx_v3_json(r)["id"] == string(s.pk)
        # test_create_with_foreign_key_field_omitted_is_null
        @test s.feed_image_id === nothing
        # test_create_with_foreign_key_field
        img = sx_v3_image()
        @test sx_v3_post(c, url, Dict("text" => "With image", "feed_image_id" => img.pk)).status == 201
        @test get(objects(T); text = "With image").feed_image_id == img.pk
        @test sx_v3_post(c, url, Dict("text" => "With image 2", "feed_image" => img.pk)).status == 201
        @test get(objects(T); text = "With image 2").feed_image_id == img.pk
        # test_create_with_unknown_foreign_key_id_returns_422
        sx_v3_problem(sx_v3_post(c, url, Dict("text" => "Bad image", "feed_image_id" => 999999)); status = 422,
                      errors = [Dict("type" => "invalid_choice", "loc" => ["feed_image"],
                                     "msg" => "Select a valid choice. That choice is not one of the available choices.")])
        # TestV3SnippetCreateWithRelationsFieldFiltering: test_create_with_non_writable_api_field_ignores_it,
        # test_create_with_field_not_in_api_fields_ignores_it, test_create_with_non_model_field_in_api_fields_ignores_it
        @test sx_v3_post(c, url, Dict("text" => "Filtered", "subtitle" => "Nope", "intro" => "Nope", "display_text" => "Nope")).status == 201
        s = get(objects(T); text = "Filtered")
        @test s.subtitle == "" && s.intro == ""
    end
end

@testset "TestV3SnippetCreateWithRichText" begin
    sx_v3_block(; fixture = true) do
        T = SxV3Tests.SxV3RichSnippet
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(T)
        create_snippet(value; query = Dict{String,Any}()) =
            Juango.body_request(c, "POST", url, Juango.JSON.json(Dict("text" => "Hello", "rich_body" => value));
                                content_type = "application/json", query_params = query)
        stored() = (o = first(filter(objects(T); text = "Hello")); o === nothing ? nothing : (delete!(o); o.rich_body))
        # test_plain_string_stored_sanitised
        r = create_snippet("<p><i>x</i></p><script>alert(1)</script>")
        @test r.status == 201
        b = stored()
        @test !occursin("<script", b) && occursin("<i>x</i>", b)
        # test_feature_restricted_field_strips_out_of_features
        r = create_snippet("<h2>T</h2><p><b>x</b></p>")
        @test r.status == 201
        @test sx_v3_json(r)["meta"]["warnings"] == [
            Dict("tag" => "h2", "action" => "unwrapped", "reason" => "feature_disabled", "attribute" => nothing, "detail" => "<h2>T</h2>"),
            Dict("tag" => "b", "action" => "unwrapped", "reason" => "feature_disabled", "attribute" => nothing, "detail" => "<b>x</b>")]
        b = stored()
        @test !occursin("<h2>", b) && !occursin("<b>", b)
        # test_envelope_stored_sanitised
        @test create_snippet(Dict("format" => "db_html", "content" => "<p>hi <script>alert(1)</script></p>")).status == 201
        b = stored()
        @test !occursin("<script", b) && occursin("hi", b)
        # test_entity_references_survive
        @test create_snippet("<p><a linktype=\"page\" id=\"2\">home</a></p>").status == 201
        b = stored()
        @test occursin("linktype=\"page\"", b) && occursin("id=\"2\"", b)
        # test_unknown_format_rejected
        sx_v3_problem(create_snippet(Dict("format" => "markdown", "content" => "# Hi")); status = 422)
        @test !exists(objects(T))
        # test_write_response_honours_format
        r = create_snippet("<p><a linktype=\"page\" id=\"2\">home</a></p>"; query = Dict("rich_text_format" => "html"))
        @test r.status == 201 && occursin("<a href=", sx_v3_json(r)["rich_body"])
        stored()
        # test_omitted_blank_rich_body_allowed
        @test sx_v3_post(c, url, Dict("text" => "Hello")).status == 201
        @test occursin(r"^(<p[^>]*></p>)?$", stored())
    end
end

@testset "TestV3SnippetCreateWithRichTextMarkdown" begin
    sx_v3_block(; fixture = true) do
        T = SxV3Tests.SxV3RichSnippet
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(T)
        create_md(content; fmt = "db_markdown") = sx_v3_post(c, url, Dict("text" => "Hello", "rich_body" => Dict("format" => fmt, "content" => content)))
        # test_db_markdown_input_on_create
        r = create_md("# Title\n\n[home](wagtail://page?id=2)")
        @test r.status == 201
        b = get(objects(T); text = "Hello").rich_body
        # (h1 is out of the field's features: unwrapped; the page reference kept by its id)
        @test !occursin("<h1", b) && occursin("Title", b)
        @test occursin("linktype=\"page\"", b) && occursin("id=\"2\"", b)
        delete!(filter(objects(T); text = "Hello"))
        # test_malformed_reference_gives_422_with_field_and_line
        d = sx_v3_problem(create_md("ok\n\n[home](wagtail://page?id=abc)"); status = 422, errors = [Dict("loc" => ["body", "data", "rich_body"])])
        d === nothing || @test occursin("line 3", d["errors"][1]["msg"])
        # test_wagtail_ref_without_id_gives_422
        sx_v3_problem(create_md("[home](wagtail://page)"); status = 422)
        @test !exists(objects(T))
    end
end

@testset "TestV3SnippetCreateWithDraftState" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(T)
        # test_create_with_publish_action_publishes
        r = sx_v3_post(c, url, Dict("text" => "Published", "meta" => Dict("action" => "publish")))
        @test r.status == 201
        s = get(objects(T); text = "Published")
        @test s.live && s.latest_revision_id !== nothing
        # test_user_with_add_but_not_publish_permission_with_publish_action
        cu = sx_v3_client(sx_v3_user("adder", "add_fullfeaturedsnippet"))
        sx_v3_problem(sx_v3_post(cu, url, Dict("text" => "Nope", "meta" => Dict("action" => "publish"))); status = 403,
                      detail_contains = "You do not have permission to publish this full-featured snippet.")
        @test !exists(filter(objects(T); text = "Nope"))
        # test_create_without_action_does_not_publish / test_create_saves_one_revision_and_logs_create
        r = sx_v3_post(cu, url, Dict("text" => "Draft"))
        @test r.status == 201
        s = get(objects(T); text = "Draft")
        @test !s.live && count(object_revisions(s)) == 1 && sx_v3_actions(s) == ["wagtail.create"]
        # test_required_field_can_be_blank_when_saved_as_draft
        @test sx_v3_post(c, url, Dict("text" => "")).status == 201
        # test_missing_required_field_returns_422_on_publish
        sx_v3_problem(sx_v3_post(c, url, Dict("text" => "", "meta" => Dict("action" => "publish"))); status = 422,
                      errors = [Dict("type" => "required", "loc" => ["text"], "msg" => "This field is required.")])
        # test_create_with_invalid_action_returns_422
        sx_v3_problem(sx_v3_post(c, url, Dict("text" => "Bad", "meta" => Dict("action" => "unpublish"))); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["body", "data", "cmstests.FullFeaturedSnippet", "meta", "action"],
                                     "msg" => "Input should be 'publish'")])
    end
end

# --- update (test_update.py) ---------------------------------------------------------------------------------------------------

@testset "TestV3SnippetUpdate" begin
    sx_v3_block() do
        advert = create(CT.Advert; text = "Original", url = "https://example.com")
        c, _ = sx_v3_superclient()
        url = sx_v3_detail_url(CT.Advert, advert.pk)
        # test_anonymous_returns_401
        sx_v3_problem(sx_v3_patch(Client(), url, Dict("text" => "Nope")); status = 401)
        # test_superuser_can_update / test_partial_update_leaves_other_fields_unchanged
        r = sx_v3_patch(c, url, Dict("text" => "Updated"))
        @test r.status == 200 && sx_v3_json(r)["text"] == "Updated"
        advert = sx_v3_reload(advert)
        @test advert.text == "Updated" && advert.url == "https://example.com"
        # test_logs_edit_action
        @test sx_v3_actions(advert) == ["wagtail.edit"]
        # test_user_without_change_permission_gets_403 / test_user_with_change_permission_can_update
        sx_v3_problem(sx_v3_patch(sx_v3_client(sx_v3_user("viewer", "view_advert")), url, Dict("text" => "Nope")); status = 403)
        @test sx_v3_patch(sx_v3_client(sx_v3_user("changer", "change_advert")), url, Dict("text" => "Changed")).status == 200
        # test_unknown_pk_returns_404
        sx_v3_problem(sx_v3_patch(c, sx_v3_detail_url(CT.Advert, 999999), Dict("text" => "x")); status = 404)
        # test_update_with_unknown_field_ignores_it / test_meta_type_can_be_omitted / test_action_is_silently_ignored
        @test sx_v3_patch(c, url, Dict("not_a_field" => 1, "meta" => Dict("type" => "cmstests.Advert", "action" => "publish"))).status == 200
        # test_malformed_meta_type_returns_422
        sx_v3_problem(sx_v3_patch(c, url, Dict("meta" => Dict("type" => "cmstests.Other"))); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["body", "meta", "type"])])
        # test_update_with_quotable_pk
        q = create(ST.AdvertWithCustomPrimaryKey; advert_id = SX_V3_QUOTABLE_PK, text = "Quoted")
        @test sx_v3_patch(c, sx_v3_detail_url(ST.AdvertWithCustomPrimaryKey, SX_V3_QUOTABLE_PK), Dict("text" => "Requoted")).status == 200
        @test sx_v3_reload(q).text == "Requoted"
    end
end

@testset "TestV3SnippetUpdateWithRelations" begin
    sx_v3_block(; fixture = true) do
        T = SxV3Tests.SxV3RichSnippet
        img = sx_v3_image()
        s = create(T; text = "Hello", subtitle = "Sub", intro = "Intro", feed_image = img)
        c, _ = sx_v3_superclient()
        url = sx_v3_detail_url(T, s.pk)
        # test_omitted_non_blank_extra_field_does_not_fail_validation / test_omitted_field_is_left_untouched
        @test sx_v3_patch(c, url, Dict("rich_body" => "<p>x</p>")).status == 200
        s = sx_v3_reload(s)
        @test s.text == "Hello" && s.intro == "Intro" && s.feed_image_id == img.pk
        # test_update_with_non_writable_api_field_ignores_it
        @test sx_v3_patch(c, url, Dict("subtitle" => "Changed")).status == 200
        @test sx_v3_reload(s).subtitle == "Sub"
        # test_update_with_foreign_key_field_set_to_null_clears_it
        @test sx_v3_patch(c, url, Dict("feed_image_id" => nothing)).status == 200
        @test sx_v3_reload(s).feed_image_id === nothing
        # test_update_with_foreign_key_field
        @test sx_v3_patch(c, url, Dict("feed_image_id" => img.pk)).status == 200
        @test sx_v3_reload(s).feed_image_id == img.pk
    end
end

@testset "TestV3SnippetUpdateWithRichText" begin
    sx_v3_block(; fixture = true) do
        T = SxV3Tests.SxV3RichSnippet
        s = create(T; text = "Hello", rich_body = "<p>Original</p>")
        c, _ = sx_v3_superclient()
        url = sx_v3_detail_url(T, s.pk)
        # test_feature_restricted_field_strips_out_of_features
        r = sx_v3_patch(c, url, Dict("rich_body" => "<h2>T</h2><p><b>x</b></p>"))
        @test r.status == 200 && [w["tag"] for w in sx_v3_json(r)["meta"]["warnings"]] == ["h2", "b"]
        # test_rich_body_untouched_when_omitted
        s = sx_v3_reload(s); before = s.rich_body
        @test sx_v3_patch(c, url, Dict("text" => "Renamed")).status == 200
        @test sx_v3_reload(s).rich_body == before
        # test_unknown_format_rejected
        sx_v3_problem(sx_v3_patch(c, url, Dict("rich_body" => Dict("format" => "markdown", "content" => "x"))); status = 422)
        # test_rich_body_cleared_with_empty_string
        @test sx_v3_patch(c, url, Dict("rich_body" => "")).status == 200
        @test !occursin("x", sx_v3_reload(s).rich_body)
        # test_db_markdown_input_on_patch
        @test sx_v3_patch(c, url, Dict("rich_body" => Dict("format" => "db_markdown", "content" => "*hi*"))).status == 200
        @test occursin("<i>hi</i>", sx_v3_reload(s).rich_body)
    end
end

@testset "TestV3SnippetUpdateWithDraftState" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        c, su = sx_v3_superclient()
        s = create(T; text = "Original", live = false)
        url = sx_v3_detail_url(T, s.pk)
        # test_update_without_action_does_not_publish / test_update_saves_one_revision_and_logs_edit
        @test sx_v3_patch(c, url, Dict("text" => "Draft")).status == 200
        s = sx_v3_reload(s)
        @test !s.live && count(object_revisions(s)) == 1 && sx_v3_actions(s) == ["wagtail.edit"]
        # test_update_with_publish_action_publishes
        r = sx_v3_patch(c, url, Dict("text" => "Published", "meta" => Dict("action" => "publish")))
        @test r.status == 200
        s = sx_v3_reload(s)
        @test s.live && s.text == "Published"
        # test_user_with_change_but_not_publish_permission_with_publish_action
        cu = sx_v3_client(sx_v3_user("changer", "change_fullfeaturedsnippet"))
        sx_v3_problem(sx_v3_patch(cu, url, Dict("text" => "Nope", "meta" => Dict("action" => "publish"))); status = 403,
                      detail_contains = "You do not have permission to publish this full-featured snippet.")
        # test_update_with_invalid_action_returns_422
        sx_v3_problem(sx_v3_patch(c, url, Dict("meta" => Dict("action" => "nope"))); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["body", "data", "cmstests.FullFeaturedSnippet", "meta", "action"])])
        # test_update_of_live_snippet_does_not_touch_live_row_until_published
        r = sx_v3_patch(c, url, Dict("text" => "Draft changes"))
        @test r.status == 200 && sx_v3_json(r)["text"] == "Draft changes"
        s = sx_v3_reload(s)
        @test s.text == "Published" && s.has_unpublished_changes
        @test revision_object(JuangoCMS.latest_revision_of(s)).text == "Draft changes"
        # test_update_of_live_snippet_with_draft_keeps_draft_changes
        @test sx_v3_patch(c, url, Dict("country_code" => "ID")).status == 200
        d = revision_object(JuangoCMS.latest_revision_of(sx_v3_reload(s)))
        @test d.text == "Draft changes" && d.country_code == "ID"
    end
end

@testset "TestV3SnippetUpdateWhenLocked" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        c, su = sx_v3_superclient()
        other = cms_user("sx-v3-other")
        s = create(T; text = "Locked", live = false, locked = true, locked_by = other, locked_at = timezone_now())
        url = sx_v3_detail_url(T, s.pk)
        # test_update_when_locked_is_rejected
        sx_v3_problem(sx_v3_patch(c, url, Dict("text" => "Nope")); status = 403, detail_contains = "could not be saved as it is locked.")
        @test sx_v3_reload(s).text == "Locked"
        # test_update_when_locked_by_self_is_allowed
        s = sx_v3_reload(s); s.locked_by = su; save!(s)
        @test sx_v3_patch(c, url, Dict("text" => "Mine")).status == 200
    end
end

# --- delete (test_delete.py, test_actions.py's TestV3SnippetDeleteAction) ------------------------------------------------------

@testset "TestV3SnippetDelete" begin
    sx_v3_block() do
        c, _ = sx_v3_superclient()
        advert = create(CT.Advert; text = "Doomed")
        url = sx_v3_detail_url(CT.Advert, advert.pk)
        # test_anonymous_returns_401
        sx_v3_problem(delete(Client(), url); status = 401)
        # test_user_without_delete_permission_gets_403
        sx_v3_problem(delete(sx_v3_client(sx_v3_user("changer", "change_advert")), url); status = 403)
        @test exists(filter(objects(CT.Advert); pk = advert.pk))
        # test_superuser_can_delete / test_delete_logs_action
        r = delete(c, url)
        @test r.status == 204 && isempty(r.body)
        @test !exists(filter(objects(CT.Advert); pk = advert.pk))
        @test sx_v3_actions(advert) == ["wagtail.delete"]
        # test_user_with_delete_permission_can_delete
        a2 = create(CT.Advert; text = "Doomed 2")
        @test delete(sx_v3_client(sx_v3_user("deleter", "delete_advert")), sx_v3_detail_url(CT.Advert, a2.pk)).status == 204
        # test_unknown_pk_returns_404
        sx_v3_problem(delete(c, sx_v3_detail_url(CT.Advert, 999999)); status = 404)
        # test_delete_with_quotable_pk (the action's too)
        create(ST.AdvertWithCustomPrimaryKey; advert_id = SX_V3_QUOTABLE_PK, text = "Quoted")
        @test delete(c, sx_v3_detail_url(ST.AdvertWithCustomPrimaryKey, SX_V3_QUOTABLE_PK)).status == 204
        create(ST.AdvertWithCustomPrimaryKey; advert_id = SX_V3_QUOTABLE_PK, text = "Quoted")
        @test sx_v3_post(c, sx_v3_url("snippets_actions_delete"; type = "cmstests.AdvertWithCustomPrimaryKey",
                                      pk = Juango.Admin.admin_quote(SX_V3_QUOTABLE_PK))).status == 204
        @test !exists(objects(ST.AdvertWithCustomPrimaryKey))
        # TestV3SnippetDeleteAction.test_permission_matrix
        for (i, (codes, status)) in enumerate([(nothing, 401), (String[], 403), (["delete_fullfeaturedsnippet"], 204)])
            s = create(ST.FullFeaturedSnippet; text = "Delete $i", live = false)
            cl = codes === nothing ? Client() : sx_v3_client(sx_v3_user("user-$i", codes...))
            @test sx_v3_post(cl, sx_v3_url("snippets_actions_delete"; type = "cmstests.FullFeaturedSnippet", pk = s.pk)).status == status
            @test exists(filter(objects(ST.FullFeaturedSnippet); pk = s.pk)) == (status != 204)
        end
    end
end

# --- revisions (test_revisions.py) ---------------------------------------------------------------------------------------------

@testset "TestV3SnippetRevisions" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        c, su = sx_v3_superclient()
        s = create(T; text = "First", live = false)
        r1 = save_revision!(s; user = su)
        s.text = "Second"; r2 = save_revision!(s; user = su); save!(s)
        list_url = sx_v3_url("list_snippet_revisions"; type = "cmstests.FullFeaturedSnippet", pk = s.pk)
        # TestV3SnippetRevisionsList.test_permission_matrix
        for (i, (codes, status)) in enumerate([(nothing, 401), (String[], 403), (["view_fullfeaturedsnippet"], 403), (["change_fullfeaturedsnippet"], 200)])
            cl = codes === nothing ? Client() : sx_v3_client(sx_v3_user("user-$i", codes...))
            @test get(cl, list_url).status == status
        end
        # test_list_revisions
        d = sx_v3_json(get(c, list_url))
        @test d["count"] == 2 && [i["id"] for i in d["items"]] == [r2.id, r1.id]
        @test d["items"][1]["object_str"] == "Second" && d["items"][1]["user_id"] == su.pk && d["items"][1]["meta"]["type"] == "cms.Revision"
        # test_list_revisions_empty
        e = create(T; text = "Empty", live = false)
        @test sx_v3_json(get(c, sx_v3_url("list_snippet_revisions"; type = "cmstests.FullFeaturedSnippet", pk = e.pk)))["count"] == 0
        # test_unknown_snippet_returns_404
        sx_v3_problem(get(c, sx_v3_url("list_snippet_revisions"; type = "cmstests.FullFeaturedSnippet", pk = 999999)); status = 404)
        # test_non_revisable_type_is_rejected
        a = create(CT.Advert; text = "Advert")
        sx_v3_problem(get(c, sx_v3_url("list_snippet_revisions"; type = "cmstests.Advert", pk = a.pk)); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
        # TestV3SnippetRevisionsListFilters
        @test sx_v3_json(get(c, list_url; data = Dict("object_str" => "seco")))["count"] == 1
        @test sx_v3_json(get(c, list_url; data = Dict("user_id" => su.pk)))["count"] == 2
        @test sx_v3_json(get(c, list_url; data = Dict("created_at_from" => "2999-01-01")))["count"] == 0
        @test sx_v3_json(get(c, list_url; data = Dict("created_at_to" => "2999-01-01T00:00:00")))["count"] == 2
        sx_v3_problem(get(c, list_url; data = Dict("created_at_from" => "nope")); status = 422,
                      errors = [Dict("loc" => ["query", "created_at_from"])])
        # TestV3SnippetRevisionsDetail.test_detail
        detail(o, rid) = sx_v3_url("detail_snippet_revision"; type = "cmstests.FullFeaturedSnippet", pk = o.pk, revision_id = rid)
        d = sx_v3_json(get(c, detail(s, r1.id)))
        @test d["id"] == r1.id && d["content_object"]["text"] == "First" && d["content_type"]["name"] == "cmstests.FullFeaturedSnippet"
        @test d["base_content_type"]["label"] == "full-featured snippet"
        # test_unknown_revision_returns_404 / test_revision_belonging_to_another_snippet_returns_404
        sx_v3_problem(get(c, detail(s, 999999)); status = 404)
        other = create(T; text = "Other", live = false); ro = save_revision!(other)
        sx_v3_problem(get(c, detail(s, ro.id)); status = 404)
        # test_detail_with_quotable_pk
        q = create(ST.DraftStateCustomPrimaryKeyModel; custom_id = SX_V3_QUOTABLE_PK, text = "Quoted", live = false)
        rq = save_revision!(q)
        r = get(c, sx_v3_url("detail_snippet_revision"; type = "cmstests.DraftStateCustomPrimaryKeyModel",
                             pk = Juango.Admin.admin_quote(SX_V3_QUOTABLE_PK), revision_id = rq.id))
        @test r.status == 200 && sx_v3_json(r)["content_object"]["custom_id"] == SX_V3_QUOTABLE_PK
    end
end

# --- actions (test_actions.py) ---------------------------------------------------------------------------------------------------

@testset "TestV3SnippetPublish" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        purl(o) = sx_v3_url("snippets_actions_publish"; type = "cmstests.FullFeaturedSnippet", pk = o.pk)
        # test_permission_matrix
        for (i, (codes, status)) in enumerate([(nothing, 401), (String[], 403), (["add_fullfeaturedsnippet"], 403), (["publish_fullfeaturedsnippet"], 200)])
            s = create(T; text = "Draft $i", live = false)
            cl = codes === nothing ? Client() : sx_v3_client(sx_v3_user("user-$i", codes...))
            @test sx_v3_post(cl, purl(s)).status == status
            s = sx_v3_reload(s)
            @test s.live == (status == 200)
            status == 200 && @test sx_v3_actions(s) == ["wagtail.publish"]
        end
        # test_publish_with_no_revision_creates_one
        s = create(T; text = "Draft", live = false)
        @test JuangoCMS.latest_revision_of(s) === nothing
        @test sx_v3_post(sx_v3_client(sx_v3_user("publisher", "publish_fullfeaturedsnippet")), purl(s)).status == 200
        s = sx_v3_reload(s)
        @test s.live && JuangoCMS.latest_revision_of(s) !== nothing
        c, _ = sx_v3_superclient()
        # test_unknown_snippet_returns_404
        sx_v3_problem(sx_v3_post(c, sx_v3_url("snippets_actions_publish"; type = "cmstests.FullFeaturedSnippet", pk = 999999)); status = 404)
        # test_non_draftstate_type_is_rejected
        a = create(CT.Advert; text = "Hi")
        sx_v3_problem(sx_v3_post(c, sx_v3_url("snippets_actions_publish"; type = "cmstests.Advert", pk = a.pk)); status = 422,
                      detail_contains = "Validation failed", errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
    end
end

@testset "TestV3SnippetUnpublish" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        uurl(o) = sx_v3_url("snippets_actions_unpublish"; type = "cmstests.FullFeaturedSnippet", pk = o.pk)
        # test_permission_matrix
        for (i, (codes, status)) in enumerate([(nothing, 401), (String[], 403), (["add_fullfeaturedsnippet"], 403), (["publish_fullfeaturedsnippet"], 200)])
            s = create(T; text = "Live $i", live = false)
            publish!(save_revision!(s)); s = sx_v3_reload(s)
            cl = codes === nothing ? Client() : sx_v3_client(sx_v3_user("user-$i", codes...))
            r = sx_v3_post(cl, uurl(s))
            @test r.status == status
            s = sx_v3_reload(s)
            @test s.live == (status != 200)
            status == 200 && @test "wagtail.unpublish" in sx_v3_actions(s)
        end
        c, _ = sx_v3_superclient()
        # test_unknown_snippet_returns_404
        sx_v3_problem(sx_v3_post(c, sx_v3_url("snippets_actions_unpublish"; type = "cmstests.FullFeaturedSnippet", pk = 999999)); status = 404)
    end
end

@testset "TestV3SnippetRevert" begin
    sx_v3_block() do
        T = ST.FullFeaturedSnippet
        rurl(o) = sx_v3_url("snippets_actions_revert"; type = "cmstests.FullFeaturedSnippet", pk = o.pk)
        function two_revisions(text = "Original")
            o2 = create(T; text = text, live = false)
            rv1 = save_revision!(o2)
            o2.text = "Changed"; rv2 = save_revision!(o2); save!(o2)
            o2, rv1, rv2
        end
        # test_permission_matrix
        for (i, (codes, status)) in enumerate([(nothing, 401), (String[], 403), (["change_fullfeaturedsnippet"], 200)])
            s, r1, _ = two_revisions()
            cl = codes === nothing ? Client() : sx_v3_client(sx_v3_user("user-$i", codes...))
            r = sx_v3_post(cl, rurl(s), Dict("revision_id" => r1.id))
            @test r.status == status
            status == 200 && @test sx_v3_json(r)["text"] == "Original"
        end
        c, su = sx_v3_superclient()
        # test_revert_creates_new_revision_without_publishing
        s, r1, _ = two_revisions()
        since = timezone_now()
        @test sx_v3_post(c, rurl(s), Dict("revision_id" => r1.id)).status == 200
        s = sx_v3_reload(s)
        @test s.text == "Changed" && revision_object(JuangoCMS.latest_revision_of(s)).text == "Original"
        @test sx_v3_actions(s; since = since - Dates.Second(1)) == ["wagtail.revert"]
        # test_revert_snippet_locked_by_another_user_is_rejected
        other = cms_user("sx-v3-other")
        s, r1, r2 = two_revisions()
        s.locked = true; s.locked_by = other; s.locked_at = timezone_now(); save!(s)
        sx_v3_problem(sx_v3_post(c, rurl(s), Dict("revision_id" => r1.id)); status = 403, detail_contains = "could not be saved as it is locked.")
        @test JuangoCMS.latest_revision_of(sx_v3_reload(s)).id == r2.id
        # test_revert_snippet_locked_by_self_is_allowed
        s.locked_by = su; save!(s)
        @test sx_v3_post(c, rurl(s), Dict("revision_id" => r1.id)).status == 200
        @test revision_object(JuangoCMS.latest_revision_of(sx_v3_reload(s))).text == "Original"
        # test_unknown_snippet_returns_404 / test_unknown_revision_returns_404 / another snippet's revision
        sx_v3_problem(sx_v3_post(c, sx_v3_url("snippets_actions_revert"; type = "cmstests.FullFeaturedSnippet", pk = 999999),
                                 Dict("revision_id" => 1)); status = 404)
        s, _, _ = two_revisions()
        sx_v3_problem(sx_v3_post(c, rurl(s), Dict("revision_id" => 999999)); status = 404)
        o, ro, _ = two_revisions("Other")
        sx_v3_problem(sx_v3_post(c, rurl(s), Dict("revision_id" => ro.id)); status = 404)
        # (the body's revision_id)
        sx_v3_problem(sx_v3_post(c, rurl(s), Dict{String,Any}()); status = 422,
                      errors = [Dict("type" => "missing", "loc" => ["body", "data", "revision_id"])])
        # test_non_revisable_type_is_rejected
        a = create(CT.Advert; text = "Hi")
        sx_v3_problem(sx_v3_post(c, sx_v3_url("snippets_actions_revert"; type = "cmstests.Advert", pk = a.pk), Dict("revision_id" => 1));
                      status = 422, errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
    end
end

# --- workflows (test_workflow.py) --------------------------------------------------------------------------------------------------

@testset "TestSnippetWorkflowTransitions" begin
    sx_v3_workflow_block() do t
        # test_submit_returns_workflow_status
        r = sx_v3_wf_post(t, :submitter, "submit", t.snippet)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["workflow"]["name"] == "test_workflow"
        @test d["workflow_state"]["status"] == "in_progress"
        @test d["workflow_state"]["requested_by"]["name"] == "submitter"
        @test d["workflow_state"]["current_task_state"]["status"] == "in_progress"
        tasks = d["workflow_state"]["tasks"]
        @test tasks[1]["task"]["name"] == "test_task_1" && tasks[1]["task_state"]["status"] == "in_progress" && tasks[2]["task_state"] === nothing
        @test d["allowed_actions"] == ["cancel"]
        # test_approve_mid_workflow_moves_to_next_task
        r = sx_v3_wf_post(t, :moderator, "approve", t.snippet)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["workflow_state"]["status"] == "in_progress"
        @test d["workflow_state"]["current_task_state"]["id"] == d["workflow_state"]["tasks"][2]["task_state"]["id"]
        @test d["workflow_state"]["tasks"][2]["task"]["name"] == "test_task_2"
        @test d["allowed_actions"] == ["approve", "reject", "cancel"]
        # test_approve_final_task_publishes_snippet
        r = sx_v3_wf_post(t, :moderator, "approve", t.snippet)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["workflow_state"]["status"] == "approved" && d["allowed_actions"] == ["submit"]
        @test sx_v3_reload(t.snippet).live
    end
    sx_v3_workflow_block() do t
        # test_reject_records_comment_and_requests_changes
        sx_v3_wf_post(t, :submitter, "submit", t.snippet)
        r = sx_v3_wf_post(t, :moderator, "reject", t.snippet, Dict("comment" => "Please fix the intro"))
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["workflow_state"]["status"] == "needs_changes"
        ts = d["workflow_state"]["task_states"]
        @test ts[end]["status"] == "rejected" && ts[end]["comment"] == "Please fix the intro" && ts[end]["finished_by"]["name"] == "Mod Erator"
        @test d["allowed_actions"] == ["resume"]
        # test_resume_returns_workflow_to_in_progress
        r = sx_v3_wf_post(t, :submitter, "resume", t.snippet)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["workflow_state"]["status"] == "in_progress"
        @test d["workflow_state"]["current_task_state"]["id"] == d["workflow_state"]["tasks"][1]["task_state"]["id"]
        @test d["workflow_state"]["current_task_state"]["status"] == "in_progress" && d["allowed_actions"] == ["cancel"]
        # test_cancel_sets_workflow_cancelled
        r = sx_v3_wf_post(t, :submitter, "cancel", t.snippet)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["workflow_state"]["status"] == "cancelled" && d["allowed_actions"] == ["submit"]
        @test d["workflow_state"]["task_states"][end]["status"] == "cancelled"
    end
    sx_v3_workflow_block() do t
        # test_submit_live_unchanged_snippet
        s = sx_v3_reload(t.snippet); s.live = true; save!(s)
        r = sx_v3_wf_post(t, :submitter, "submit", s)
        @test r.status == 200 && sx_v3_json(r)["workflow_state"]["status"] == "in_progress"
        # test_submit_snippet_without_revision
        s = create(t.model; text = "No revision", live = false)
        r = sx_v3_wf_post(t, :submitter, "submit", s)
        @test r.status == 200
        @test sx_v3_json(r)["workflow_state"]["current_task_state"]["revision_id"] == JuangoCMS.latest_revision_of(sx_v3_reload(s)).id
        # test_submit_permission_matrix
        for (i, (who, status)) in enumerate([(nothing, 401), (:outsider, 403), (:moderator, 200), (:superuser, 200)])
            s = sx_v3_wf_snippet(t, "submit-matrix-$i")
            r = sx_v3_wf_post(t, who, "submit", s)
            @test r.status == status
        end
        # test_approve_permission_matrix
        for (i, (who, status)) in enumerate([(nothing, 401), (:outsider, 403), (:submitter, 403), (:bare, 200), (:moderator, 200), (:superuser, 200)])
            s = sx_v3_wf_snippet(t, "approve-matrix-$i")
            sx_v3_wf_post(t, :submitter, "submit", s)
            @test sx_v3_wf_post(t, who, "approve", s).status == status
        end
        # test_reject_permission_matrix
        for (i, (who, status)) in enumerate([(nothing, 401), (:outsider, 403), (:submitter, 403), (:bare, 200), (:moderator, 200)])
            s = sx_v3_wf_snippet(t, "reject-matrix-$i")
            sx_v3_wf_post(t, :submitter, "submit", s)
            @test sx_v3_wf_post(t, who, "reject", s).status == status
        end
        # test_resume_permission_matrix
        for (i, (who, status)) in enumerate([(nothing, 401), (:outsider, 403), (:bare, 403), (:submitter, 200), (:moderator, 200)])
            s = sx_v3_wf_snippet(t, "resume-matrix-$i")
            sx_v3_wf_post(t, :submitter, "submit", s)
            sx_v3_wf_post(t, :moderator, "reject", s)
            @test sx_v3_wf_post(t, who, "resume", s).status == status
        end
        # test_cancel_permission_matrix
        for (i, (who, status)) in enumerate([(nothing, 401), (:outsider, 403), (:submitter, 200), (:bare, 200), (:superuser, 200)])
            s = sx_v3_wf_snippet(t, "cancel-matrix-$i")
            sx_v3_wf_post(t, :submitter, "submit", s)
            @test sx_v3_wf_post(t, who, "cancel", s).status == status
        end
    end
    sx_v3_workflow_block() do t
        # test_final_approval_without_publish_permission_returns_403
        sx_v3_wf_post(t, :submitter, "submit", t.snippet)
        @test sx_v3_wf_post(t, :bare, "approve", t.snippet).status == 200
        sx_v3_problem(sx_v3_wf_post(t, :bare, "approve", t.snippet); status = 403)
        @test current_workflow_state(t.snippet).status == "in_progress"
        @test !sx_v3_reload(t.snippet).live
        # test_submit_while_in_progress_returns_422 (as a reviewer: the workflow's lock keeps the submitter out)
        sx_v3_wf_state_error(sx_v3_wf_post(t, :moderator, "submit", t.snippet), "A workflow is already active on this object.")
        # test_resume_while_in_progress_returns_422
        sx_v3_wf_state_error(sx_v3_wf_post(t, :moderator, "resume", t.snippet), "The workflow on this object is not awaiting changes.")
        # test_approve_with_stale_prior_task_state_id_returns_422
        first_ts = first(order_by(task_states_for(t.snippet), "id"))
        sx_v3_wf_state_error(sx_v3_wf_post(t, :moderator, "approve", t.snippet, Dict("task_state_id" => first_ts.id)),
                             "The provided task_state_id does not match the object's current task state.")
        # (the current one is fine)
        cur = current_workflow_state(t.snippet).current_task_state_id
        @test sx_v3_wf_post(t, :moderator, "approve", t.snippet, Dict("task_state_id" => cur)).status == 200
        # test_approve_on_approved_workflow_returns_422
        sx_v3_wf_state_error(sx_v3_wf_post(t, :moderator, "approve", t.snippet), "This object is not currently awaiting moderation.")
        # test_submit_while_needs_changes_returns_422
        s = sx_v3_wf_snippet(t, "needs-changes")
        sx_v3_wf_post(t, :submitter, "submit", s); sx_v3_wf_post(t, :moderator, "reject", s)
        sx_v3_wf_state_error(sx_v3_wf_post(t, :submitter, "submit", s), "A workflow is already active on this object.")
        # test_approve_and_reject_without_active_state_return_422 / test_cancel_without_active_state_returns_422
        s = sx_v3_wf_snippet(t, "no-state")
        sx_v3_wf_state_error(sx_v3_wf_post(t, :moderator, "approve", s), "This object is not currently awaiting moderation.")
        sx_v3_wf_state_error(sx_v3_wf_post(t, :moderator, "reject", s), "This object is not currently awaiting moderation.")
        sx_v3_wf_state_error(sx_v3_wf_post(t, :submitter, "cancel", s), "There is no active workflow on this object to cancel.")
        # test_transitions_without_active_state_check_permission_first
        @test sx_v3_wf_post(t, :outsider, "cancel", s).status == 403
        # test_submit_without_workflow_returns_422
        delete!(filter(objects(WorkflowContentType); workflow = t.workflow.id))
        sx_v3_wf_state_error(sx_v3_wf_post(t, :submitter, "submit", s), "There is no active workflow assigned to this object.")
    end
    sx_v3_workflow_block() do t
        # test_resume_locked_snippet_returns_403
        sx_v3_wf_post(t, :submitter, "submit", t.snippet); sx_v3_wf_post(t, :moderator, "reject", t.snippet)
        s = sx_v3_reload(t.snippet); s.locked = true; s.locked_by = t.moderator; s.locked_at = timezone_now(); save!(s)
        @test sx_v3_wf_post(t, :submitter, "resume", s).status == 403
        # test_submit_logging / test_reject_logging / test_resume_logging / test_cancel_logging / test_final_approval_logging
        s2 = sx_v3_wf_snippet(t, "logging")
        sx_v3_wf_post(t, :submitter, "submit", s2)
        @test "wagtail.workflow.start" in sx_v3_actions(s2)
        sx_v3_wf_post(t, :moderator, "reject", s2, Dict("comment" => "no"))
        @test "wagtail.workflow.reject" in sx_v3_actions(s2)
        sx_v3_wf_post(t, :submitter, "resume", s2)
        @test "wagtail.workflow.resume" in sx_v3_actions(s2)
        sx_v3_wf_post(t, :submitter, "cancel", s2)
        @test "wagtail.workflow.cancel" in sx_v3_actions(s2)
        s3 = sx_v3_wf_snippet(t, "approval logging")
        sx_v3_wf_post(t, :submitter, "submit", s3)
        sx_v3_wf_post(t, :moderator, "approve", s3); sx_v3_wf_post(t, :moderator, "approve", s3)
        @test count(==("wagtail.workflow.approve"), sx_v3_actions(s3)) == 2 && "wagtail.publish" in sx_v3_actions(s3)
    end
    # test_workflow_disabled_submit_returns_422
    sx_v3_workflow_block(; WAGTAIL_WORKFLOW_ENABLED = false) do t
        sx_v3_wf_state_error(sx_v3_wf_post(t, :submitter, "submit", t.snippet), "There is no active workflow assigned to this object.")
    end
end

@testset "TestSnippetWorkflowReads" begin
    sx_v3_workflow_block() do t
        surl(o) = sx_v3_url("snippets_workflow_status"; type = "cmstests.FullFeaturedSnippet", pk = o.pk)
        hurl(o) = sx_v3_url("snippets_workflow_history"; type = "cmstests.FullFeaturedSnippet", pk = o.pk)
        # test_status_fresh_snippet
        d = sx_v3_json(get(t.clients[:submitter], surl(t.snippet)))
        @test d["workflow"]["name"] == "test_workflow" && d["workflow_state"] === nothing && d["allowed_actions"] == ["submit"]
        # test_status_fresh_snippet_denied_without_edit_permission
        sx_v3_problem(get(t.clients[:bare], surl(t.snippet)); status = 403)
        # test_history_on_fresh_snippet_is_empty
        d = sx_v3_json(get(t.clients[:submitter], hurl(t.snippet)))
        @test d["count"] == 0 && isempty(d["items"])
        # test_status_in_progress_payload_shape_per_caller
        sx_v3_wf_post(t, :submitter, "submit", t.snippet)
        @test sx_v3_json(get(t.clients[:submitter], surl(t.snippet)))["allowed_actions"] == ["cancel"]
        @test sx_v3_json(get(t.clients[:moderator], surl(t.snippet)))["allowed_actions"] == ["approve", "reject", "cancel"]
        @test sx_v3_json(get(t.clients[:bare], surl(t.snippet)))["allowed_actions"] == ["approve", "reject", "cancel"]
        # test_status_read_gate_matrix
        @test get(t.clients[nothing], surl(t.snippet)).status == 401
        @test get(t.clients[:outsider], surl(t.snippet)).status == 403
        # test_status_after_cancel_shows_cancelled_state_and_submit
        sx_v3_wf_post(t, :submitter, "cancel", t.snippet)
        d = sx_v3_json(get(t.clients[:submitter], surl(t.snippet)))
        @test d["workflow_state"]["status"] == "cancelled" && d["allowed_actions"] == ["submit"]
        # test_history_pagination_newest_first_and_scope
        sx_v3_wf_post(t, :submitter, "submit", t.snippet)
        other = sx_v3_wf_snippet(t, "other"); sx_v3_wf_post(t, :submitter, "submit", other)
        d = sx_v3_json(get(t.clients[:submitter], hurl(t.snippet)))
        @test d["count"] == 2 && [i["status"] for i in d["items"]] == ["in_progress", "cancelled"]
        @test length(sx_v3_json(get(t.clients[:submitter], hurl(t.snippet); data = Dict("limit" => 1)))["items"]) == 1
        # test_history_items_are_lean / test_history_task_states_include_task
        @test !haskey(d["items"][1], "tasks") && d["items"][1]["task_states"][1]["task"]["name"] == "test_task_1"
        # test_history_read_gate
        @test get(t.clients[:outsider], hurl(t.snippet)).status == 403
        # test_status_unknown_snippet_returns_404 / test_history_unknown_snippet_returns_404
        sx_v3_problem(get(t.clients[:superuser], sx_v3_url("snippets_workflow_status"; type = "cmstests.FullFeaturedSnippet", pk = 999999)); status = 404)
        sx_v3_problem(get(t.clients[:superuser], sx_v3_url("snippets_workflow_history"; type = "cmstests.FullFeaturedSnippet", pk = 999999)); status = 404)
        # (a model without workflows)
        a = create(CT.Advert; text = "Hi")
        sx_v3_problem(get(t.clients[:superuser], sx_v3_url("snippets_workflow_status"; type = "cmstests.Advert", pk = a.pk)); status = 422,
                      errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
    end
    # test_status_workflow_disabled_reports_nulls
    sx_v3_workflow_block(; WAGTAIL_WORKFLOW_ENABLED = false) do t
        d = sx_v3_json(get(t.clients[:submitter], sx_v3_url("snippets_workflow_status"; type = "cmstests.FullFeaturedSnippet", pk = t.snippet.pk)))
        @test d["workflow"] === nothing && d["workflow_state"] === nothing && d["allowed_actions"] == String[]
    end
end

end # v3 snippets API
