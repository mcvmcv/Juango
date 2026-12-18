# What the v3 API's test files share (cms_api_snippets.jl, cms_api_v3_*.jl): SxV3RichSnippet, the testapp's api_fields, the
# API mounted at api/v3/, token clients and Wagtail's `assert_problem_response` (helpers named sx_v3_). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(WF_SETUP_DONE) || include(joinpath(@__DIR__, "cms_workflows_setup.jl"))

module SxV3Tests
using Juango, JuangoCMS
"Wagtail's UUIDSnippetWithRelations, less its StreamField: a UUID key, a rich text field with few features, an image."
@model struct SxV3RichSnippet
    uuid = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    text = CharField(max_length = 255)
    subtitle = CharField(max_length = 255, blank = true)
    intro = CharField(max_length = 255, blank = true)
    rich_body = RichTextField(blank = true, features = ["image", "italic", "link", "embed"])
    feed_image = ForeignKey(JuangoCMS.Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_sxv3_richsnippet", verbose_name = "rich snippet")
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
"How many SQL statements `f()` runs on taggit's items table (a listing's tags: one query, whatever its length)."
function sx_v3_tag_queries(f)
    n = Ref(0)
    Juango.execute_wrapper(f, (ex, sql, params, ctx) -> (occursin("taggit_taggeditem", string(sql)) && (n[] += 1); ex(sql, params)))
    n[]
end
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
        ok = all(((i, e),) -> i <= length(d["errors"]) && all(((k, v),) -> get(d["errors"][i], k, missing) == v, pairs(e)), enumerate(errors))
        ok || println("sx_v3_problem: errors ", Juango.JSON.json(d["errors"]))
        @test ok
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

const V3_SETUP_DONE = true
