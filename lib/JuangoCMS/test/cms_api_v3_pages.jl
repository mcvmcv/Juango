# The v3 pages endpoints (src/api/pages_v3.jl): Wagtail's tests from wagtail/api/v3/tests (test_pages, test_page_create,
# test_page_update, test_page_actions, test_page_revisions, test_page_workflow), on the demosite fixture (cms_api_setup.jl)
# for the listings and Wagtail's test.json for the writes, as Wagtail's. Ported: the listing and its filters, detail,
# find, create, update, delete, each action's permission matrix and main cases, revisions and the workflow endpoints.
# Left out (each class's remaining edge cases are covered by the snippets' versions of the same code in
# cms_api_snippets.jl and cms_api_v3_writes.jl): the comment notification subscriptions, the frontend cache and sites
# tests. Helpers are named v3_pg_.
# julia --project=test lib/JuangoCMS/test/cms_api_v3_pages.jl   (from Juango's root; see test/setup.jl)
@isdefined(V3_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_v3_setup.jl"))
@isdefined(AP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

# (the demosite EventPage's api_base_form_class: a signup link is required to publish through the API)
JuangoCMS.api_base_form_class(::Type{AP.ApEventPage}) = function (form)
    pf = JuangoCMS.plain_form(form)
    JuangoCMS.is_deferred_form(form) && return nothing
    isempty(something(get(pf.cleaned_data, :signup_link, ""), "")) &&
        Juango.add_error!(pf, :signup_link, "This field is required when publishing events via the API.")
    nothing
end

# (Wagtail's testapp EventPage: its speakers, each with awards, an InlinePanel within an InlinePanel)
JuangoCMS.api_fields(::Type{CT.EventPage}) = Any[
    APIField("date_from"; writable = true), APIField("audience"; writable = true), APIField("location"; writable = true),
    APIField("cost"; writable = true), APIField("speakers"; writable = true)]
JuangoCMS.api_fields(::Type{CT.EventPageSpeaker}) =
    Any[APIField("first_name"; writable = true), APIField("last_name"; writable = true), APIField("awards"; writable = true)]
JuangoCMS.api_fields(::Type{CT.EventPageSpeakerAward}) = Any[APIField("name"; writable = true), APIField("date_awarded"; writable = true)]
"Wagtail's `create_speaker_event_page`: a draft EventPage, Ada with two awards and Grace with one."
function v3_pg_speaker_event_page()
    page = add_child!(get(objects(Page); id = 2), CT.EventPage(; title = "Event", slug = "event", date_from = Date(2026, 1, 1),
                                                                audience = "public", location = "Bristol", cost = "Free", live = false))
    ada = create(CT.EventPageSpeaker; page_id = page.id, first_name = "Ada", last_name = "Lovelace", sort_order = 0)
    create(CT.EventPageSpeakerAward; speaker_id = ada.id, name = "First programmer", sort_order = 0)
    create(CT.EventPageSpeakerAward; speaker_id = ada.id, name = "Analytical engine", sort_order = 1)
    grace = create(CT.EventPageSpeaker; page_id = page.id, first_name = "Grace", last_name = "Hopper", sort_order = 1)
    create(CT.EventPageSpeakerAward; speaker_id = grace.id, name = "Compiler", sort_order = 0)
    (page, ada, grace)
end
"Wagtail's `get_speakers_state`: each speaker's key, first name and awards (key, name), in order."
v3_pg_speakers_state(page) =
    [(s.id, s.first_name, [(a.id, a.name) for a in order_by(filter(objects(CT.EventPageSpeakerAward); speaker_id = s.id), "sort_order", "id")])
     for s in order_by(filter(objects(CT.EventPageSpeaker); page_id = page.id), "sort_order", "id")]

"A v3 pages block: the demosite fixture (or Wagtail's test.json, `demosite = false`) and the API mounted."
function v3_pg_block(f; demosite::Bool = true, kw...)
    cms_block(; fixture = !demosite, ROOT_URLCONF = SX_V3_URLCONF, kw...) do
        demosite && ap_load_demosite()
        try
            f()
        finally
            delete!(filter(objects(Juango.TaggitItem); content_type__in = [get_for_model(T) for T in Any[AP.ApBlogEntryPage, Image, Document]]))
            delete!(objects(Juango.TaggitTag))
        end
    end
end
v3_pg_list(c = Client(); kw...) =
    get(c, sx_v3_url("list_pages") * (isempty(kw) ? "" : "?" * Juango.urlencode([string(k) => string(v) for (k, v) in kw])))
v3_pg_ids(r) = Any[x["id"] for x in sx_v3_json(r)["items"]]
v3_pg_detail(c, id) = get(c, sx_v3_url("detail_page"; page_id = string(id)))
v3_pg_create(c, data) = sx_v3_post(c, sx_v3_url("create_page"), data)
v3_pg_patch(c, id, data) = sx_v3_patch(c, sx_v3_url("update_page"; page_id = string(id)), data)
v3_pg_action(c, a, page, data = nothing) = data === nothing ?
    Juango.body_request(c, "POST", sx_v3_url("pages_actions_$a"; page_id = string(page isa Integer ? page : page.id)), "") :
    sx_v3_post(c, sx_v3_url("pages_actions_$a"; page_id = string(page isa Integer ? page : page.id)), data)
v3_pg_delete(c, id) = Juango.body_request(c, "DELETE", sx_v3_url("delete_page"; page_id = string(id)), "")
v3_pg_reload(p) = specific(get(objects(Page); id = p.id))
v3_pg_parent_id(p) = get_parent(get(objects(Page); id = p.id)).id
v3_pg_total() = ap_total_page_count()
v3_pg_logs(p; since = nothing) =
    String[e.action for e in order_by(since === nothing ? filter(objects(PageLogEntry); page_id = p.id) :
                                      filter(objects(PageLogEntry); page_id = p.id, timestamp__gte = since), "timestamp", "id")]
"Wagtail's `login_with_permissions`: a user with these page permissions on `scope` (the root), and their client; `nothing`: anonymous."
function v3_pg_client(codenames, i; scope = get(objects(Page); depth = 1))
    codenames === nothing && return (Client(), nothing)
    u = cms_user("v3-pg-user-$i")
    if !isempty(codenames)
        g = create(Juango.Group; name = "Test group (v3-pg-user-$i)")
        Juango.add!(u.groups, g)
        for code in codenames
            create(GroupPagePermission; group = g, page_id = scope.id, permission = get(objects(Juango.Permission); codename = code))
        end
    end
    (sx_v3_client(u), u)
end
v3_pg_simple(parent, title, slug; kw...) = add_child!(parent, CT.SimplePage(; title = title, slug = slug, content = "some content", kw...))
v3_pg_home() = specific(get(objects(Page); id = 2))

@testset "v3 pages API" begin

@testset "TestV3PageListing" begin
    v3_pg_block() do
        # test_basic
        r = v3_pg_list()
        @test r.status == 200 && startswith(Juango.getheader(r, "Content-Type"), "application/json")
        d = sx_v3_json(r)
        @test d["count"] == v3_pg_total()
        @test all(p -> Set(keys(p["meta"])) == Set(["type", "detail_url", "html_url", "slug", "first_published_at", "locale"]), d["items"])
        # test_listing_meta_values_for_homepage
        override_settings(; WAGTAILAPI_BASE_URL = "https://api.example.com") do
            pj = only(x for x in sx_v3_json(v3_pg_list())["items"] if x["id"] == 2)
            home = get(objects(Page); id = 2)
            @test pj["title"] == home.title && pj["meta"]["slug"] == home.slug && pj["meta"]["type"] == "demosite.HomePage"
            @test startswith(pj["meta"]["detail_url"], "https://api.example.com") && occursin("/api/v3/pages/2/", pj["meta"]["detail_url"])
            @test pj["meta"]["html_url"] !== nothing
        end
        # test_listing_meta_type_uses_specific_class
        all_items = override_settings(() -> sx_v3_json(v3_pg_list(; limit = 1000))["items"]; WAGTAILAPI_LIMIT_MAX = nothing)
        @test only(x for x in all_items if x["id"] == 16)["meta"]["type"] == "demosite.BlogEntryPage"
        # test_default_limit_is_20
        @test length(d["items"]) == min(20, v3_pg_total())
        # test_offset_and_limit_return_expected_slice
        all_ids = Any[x["id"] for x in all_items]
        @test v3_pg_ids(v3_pg_list(; offset = 3, limit = 2)) == all_ids[4:5]
        # test_offset_beyond_count_returns_empty_items
        d = sx_v3_json(v3_pg_list(; offset = v3_pg_total() + 100))
        @test d["count"] == v3_pg_total() && isempty(d["items"])
        # test_offset_does_not_change_count
        @test sx_v3_json(v3_pg_list(; offset = 10))["count"] == v3_pg_total()
        # test_unpublished_pages_excluded
        total = v3_pg_total()
        unpublish!(get(objects(AP.ApBlogEntryPage); id = 16))
        @test sx_v3_json(v3_pg_list())["count"] == total - 1
        # test_unpublished_pages_included_when_logged_in
        sc, _ = sx_v3_superclient()
        @test 16 in override_settings(() -> v3_pg_ids(v3_pg_list(sc; limit = 1000)); WAGTAILAPI_LIMIT_MAX = nothing)
        # test_private_pages_excluded
        create(PageViewRestriction; page_id = 5, restriction_type = "password", password = "test")
        @test sx_v3_json(v3_pg_list())["count"] == v3_pg_total() && v3_pg_total() < total - 1
    end
end

@testset "TestV3PageListingFilters" begin
    v3_pg_block() do
        ids(; kw...) = override_settings(() -> v3_pg_ids(v3_pg_list(; limit = 1000, kw...)); WAGTAILAPI_LIMIT_MAX = nothing)
        # test_type_filter_items_are_all_blog_entries, test_type_filter_total_count
        r = v3_pg_list(; type = "demosite.BlogEntryPage")
        @test r.status == 200 && all(p -> p["meta"]["type"] == "demosite.BlogEntryPage", sx_v3_json(r)["items"])
        @test sx_v3_json(r)["count"] == count(public(Juango.live(objects(AP.ApBlogEntryPage))))
        # test_type_filter_multiple
        r = get(Client(), sx_v3_url("list_pages") * "?type=demosite.BlogEntryPage&type=demosite.EventPage&limit=20")
        @test sx_v3_json(r)["count"] == count(public(Juango.live(objects(AP.ApBlogEntryPage)))) + count(public(Juango.live(objects(AP.ApEventPage))))
        @test Set(p["meta"]["type"] for p in sx_v3_json(r)["items"]) == Set(["demosite.BlogEntryPage", "demosite.EventPage"])
        # test_type_filter_base_page_type_matches_everything
        @test sx_v3_json(v3_pg_list(; type = "cms.Page"))["count"] == v3_pg_total()
        # test_non_existent_type_gives_error, test_non_page_type_gives_error
        for t in ("demosite.IDontExist", "auth.User")
            sx_v3_problem(v3_pg_list(; type = t); status = 422, detail_contains = "Validation failed",
                          errors = [Dict("type" => "literal_error", "loc" => ["query", "filters", "type", 0])])
        end
        # test_ancestor_of_filter, test_ancestor_of_with_type, test_ancestor_of_unknown_page, test_ancestor_of_home_page_ignores_root
        @test ids(ancestor_of = 10) == [2, 6]
        @test ids(type = "demosite.EventIndexPage", ancestor_of = 8) == [4]
        @test ids(ancestor_of = 1000) == []
        @test ids(ancestor_of = 2) == []
        # test_ancestor_of_not_positive_integer_gives_error
        sx_v3_problem(v3_pg_list(; ancestor_of = "abc"); status = 422,
                      errors = [Dict("type" => "int_parsing", "loc" => ["query", "ancestor_of"],
                                     "msg" => "Input should be a valid integer, unable to parse string as an integer")])
        # test_child_of_filter, test_child_of_root
        @test ids(child_of = 5) == [16, 18, 19]
        @test ids(child_of = "root") == [4, 5, 6, 20, 12]
        # test_descendant_of_filter
        @test ids(descendant_of = 6) == [10, 15, 17, 21, 22, 23]
        # test_descendant_of_when_filtering_by_child_of_gives_error
        sx_v3_problem(v3_pg_list(; child_of = 5, descendant_of = 6); status = 422, detail_contains = "Validation failed",
                      errors = [Dict("type" => "value_error", "msg" => "Value error, filtering by descendant_of with child_of is not supported.")])
        # test_ordering_by_title
        titles = [p["title"] for p in sx_v3_json(v3_pg_list(; order = "title"))["items"]]
        @test titles == sort(titles)
        # test_ordering_by_unknown_field_gives_error
        sx_v3_problem(v3_pg_list(; order = "not_a_field"); status = 422)
        # test_filtering_exact_filter
        @test ids(title = "Home page") == [2]
        # test_filtering_unknown_field_gives_error (v3 ignores an unknown parameter, unlike v2)
        r = v3_pg_list(; not_a_field = "abc")
        @test r.status == 200 && sx_v3_json(r)["count"] == v3_pg_total()
        # test_filtering_doesnt_work_on_specific_fields_without_type (ignored too)
        r = v3_pg_list(; date = "2013-12-02")
        @test r.status == 200 && sx_v3_json(r)["count"] == v3_pg_total()
        # test_filtering_tags
        @test Set(ids(type = "demosite.BlogEntryPage", tags = "wagtail")) == Set([16, 18])
        # test_filtering_multiple_tags (a parameter a tag: the pages with all of them)
        r = get(Client(), sx_v3_url("list_pages") * "?type=demosite.BlogEntryPage&tags=wagtail&tags=bird")
        @test r.status == 200 && Set(v3_pg_ids(r)) == Set([16])
    end
end

@testset "the v3 pages listing's tags (#450)" begin
    v3_pg_block() do
        # (the listing's items are Wagtail's BasePageSchema, without the type's fields: no tags, no tag queries; the
        # detail has them)
        r = v3_pg_list(; type = "demosite.BlogEntryPage", limit = 20)
        items = sx_v3_json(r)["items"]
        @test !isempty(items) && !any(p -> haskey(p, "tags"), items)
        @test sx_v3_tag_queries(() -> v3_pg_list(; type = "demosite.BlogEntryPage", limit = 20)) == 0
        @test Set(sx_v3_json(v3_pg_detail(Client(), 16))["tags"]) ⊇ Set(["wagtail", "bird"])
    end
end

@testset "TestV3PageDetailAndFind" begin
    v3_pg_block() do
        # test_basic (detail)
        r = v3_pg_detail(Client(), 16)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["id"] == 16 && d["meta"]["type"] == "demosite.BlogEntryPage"
        @test d["meta"]["parent"]["id"] == 5
        # test_unpublished_page_returns_404 (anonymously), but a token holder who may edit it sees it
        unpublish!(get(objects(AP.ApBlogEntryPage); id = 16))
        @test v3_pg_detail(Client(), 16).status == 404
        sc, _ = sx_v3_superclient()
        @test v3_pg_detail(sc, 16).status == 200
        # test_unknown_id_returns_404
        sx_v3_problem(v3_pg_detail(Client(), 999999); status = 404)
        # find: by html_path, redirecting to the detail
        r = get(Client(), sx_v3_url("find_page") * "?html_path=/events-index/")
        @test r.status == 302 && occursin(sx_v3_url("detail_page"; page_id = "4"), Juango.getheader(r, "Location"))
        @test get(Client(), sx_v3_url("find_page") * "?html_path=/nope/").status == 404
    end
end

@testset "TestV3PageCreate" begin
    v3_pg_block(; demosite = false) do
        root = get(objects(Page); depth = 1)
        c, user = sx_v3_superclient()
        meta(t = "demosite.BlogIndexPage"; kw...) = Dict{String,Any}("parent_id" => root.id, "type" => t, (string(k) => v for (k, v) in kw)...)
        # test_anonymous_returns_401
        sx_v3_problem(v3_pg_create(Client(), Dict("meta" => meta(), "title" => "New page", "slug" => "new-page")); status = 401)
        # test_superuser_can_create_page
        r = v3_pg_create(c, Dict("meta" => meta(), "title" => "New page", "slug" => "new-page"))
        r.status == 201 || println(text(r))
        @test r.status == 201
        page = get(objects(AP.ApBlogIndexPage); slug = "new-page")
        @test page.title == "New page" && v3_pg_parent_id(page) == root.id && !page.live
        @test page.live_revision_id === nothing && page.first_published_at === nothing && page.owner_id !== nothing
        d = sx_v3_json(r)
        @test d["title"] == "New page" && d["meta"]["type"] == "demosite.BlogIndexPage" && d["meta"]["slug"] == "new-page"
        # test_create_saves_one_revision_and_matches_admin_log_entries
        # (as the admin's create view: wagtail.create from the save, wagtail.edit from the revision)
        @test count(page_revisions(page)) == 1 && v3_pg_logs(page) == ["wagtail.create", "wagtail.edit"]
        # test_create_page_with_publish_action_publishes_page
        @test v3_pg_create(c, Dict("meta" => meta(; action = "publish"), "title" => "Published page", "slug" => "published-page")).status == 201
        page = get(objects(AP.ApBlogIndexPage); slug = "published-page")
        @test page.live && page.live_revision_id !== nothing && page.first_published_at !== nothing && page.live_revision_id == page.latest_revision_id
        # test_create_page_with_invalid_action_returns_422
        d = sx_v3_problem(v3_pg_create(c, Dict("meta" => meta(; action = "not_a_real_action"), "title" => "New page", "slug" => "bad-action")); status = 422)
        @test d["errors"][1]["type"] == "literal_error" && d["errors"][1]["loc"] == ["body", "data", "demosite.BlogIndexPage", "meta", "action"]
        @test first(filter(objects(Page); slug = "bad-action")) === nothing
        # test_slug_is_auto_generated_from_title_when_omitted
        @test v3_pg_create(c, Dict("meta" => meta(), "title" => "Auto Slug Page")).status == 201
        @test get(objects(AP.ApBlogIndexPage); title = "Auto Slug Page").slug == "auto-slug-page"
        # test_duplicate_slug_returns_422
        add_child!(root, AP.ApBlogIndexPage(; title = "Existing", slug = "existing"))
        d = sx_v3_problem(v3_pg_create(c, Dict("meta" => meta(), "title" => "Another", "slug" => "existing")); status = 422)
        @test d["errors"] == [Dict("type" => "invalid", "loc" => ["slug"], "msg" => "The slug 'existing' is already in use within the parent page.")]
        # test_missing_required_field_returns_422
        d = sx_v3_problem(v3_pg_create(c, Dict("meta" => meta(), "slug" => "no-title")); status = 422)
        @test d["errors"] == [Dict("type" => "missing", "loc" => ["body", "data", "demosite.BlogIndexPage", "title"], "msg" => "Field required")]
        # test_page_type_with_required_field_can_be_saved_as_draft
        event = Dict{String,Any}("title" => "New page", "slug" => "new-event", "date_from" => "2026-07-21", "audience" => "public",
                                 "location" => "", "cost" => "")
        r = v3_pg_create(c, merge(event, Dict("meta" => meta("demosite.EventPage"))))
        r.status == 201 || println(text(r))
        @test r.status == 201 && !get(objects(AP.ApEventPage); slug = "new-event").live
        # test_page_type_with_missing_required_field_returns_422_on_publish
        d = sx_v3_problem(v3_pg_create(c, merge(event, Dict("slug" => "new-event-2", "signup_link" => "http://example.com/signup",
                                                            "meta" => meta("demosite.EventPage"; action = "publish")))); status = 422)
        @test d["errors"] == [Dict("type" => "required", "loc" => ["location"], "msg" => "This field is required."),
                              Dict("type" => "required", "loc" => ["cost"], "msg" => "This field is required.")]
        # test_api_base_form_class
        ev = merge(event, Dict("location" => "Somewhere", "cost" => "Free"))
        @test v3_pg_create(c, merge(ev, Dict("slug" => "as-draft", "meta" => meta("demosite.EventPage")))).status == 201
        @test get(objects(AP.ApEventPage); slug = "as-draft").signup_link == ""
        d = sx_v3_problem(v3_pg_create(c, merge(ev, Dict("slug" => "to-publish", "meta" => meta("demosite.EventPage"; action = "publish")))); status = 422)
        @test d["errors"] == [Dict("type" => "invalid", "loc" => ["signup_link"], "msg" => "This field is required when publishing events via the API.")]
        # test_unknown_parent_returns_404
        sx_v3_problem(v3_pg_create(c, Dict("meta" => Dict("parent_id" => 999999, "type" => "demosite.BlogIndexPage"), "title" => "x", "slug" => "x")); status = 404)
        # test_malformed_meta_type_returns_422
        for (m, extracted) in ((123, "123"), ("not a dict", "not a dict"), (Dict("type" => 123), "123"),
                               (Dict("parent_id" => root.id), ""), (Dict("parent_id" => root.id, "type" => "not.AType"), "not.AType"),
                               (Dict("parent_id" => root.id, "type" => "auth.User"), "auth.User"),
                               (Dict("parent_id" => root.id, "type" => "cms.Page"), "cms.Page"))
            d = sx_v3_problem(v3_pg_create(c, Dict("meta" => m, "title" => "New page", "slug" => "new-page-m")); status = 422,
                              detail_contains = "Validation failed", errors = [Dict("type" => "union_tag_invalid", "loc" => ["body", "data"])])
            d === nothing && continue
            @test length(d["errors"]) == 1
            @test occursin("Input tag '$extracted' found using discriminate_meta_type() does not match any of the expected tags: ", d["errors"][1]["msg"])
        end
        # test_user_without_add_permission_gets_403
        nc, _ = v3_pg_client(String[], 1)
        sx_v3_problem(v3_pg_create(nc, Dict("meta" => meta(), "title" => "New page", "slug" => "np")); status = 403)
        # test_user_with_add_permission_on_branch_can_create
        ac, _ = v3_pg_client(["add_page"], 2)
        @test v3_pg_create(ac, Dict("meta" => meta(), "title" => "New page", "slug" => "by-adder")).status == 201
        # test_user_with_add_but_not_publish_permission_with_publish_action
        logs_before = count(objects(PageLogEntry))
        sx_v3_problem(v3_pg_create(ac, Dict("meta" => meta(; action = "publish"), "title" => "New page", "slug" => "by-adder-2")); status = 403,
                      detail_contains = "You do not have permission to publish this page.")
        @test first(filter(objects(Page); slug = "by-adder-2")) === nothing && count(objects(PageLogEntry)) == logs_before
        # test_disallowed_subpage_type_returns_403
        parent = add_child!(root, CT.SimpleParentPage(; title = "Parent", slug = "parent-page"))
        sx_v3_problem(v3_pg_create(c, Dict("meta" => Dict("parent_id" => parent.id, "type" => "demosite.HomePage"), "title" => "x", "slug" => "x")); status = 403)
        # test_create_page_with_child_relations
        r = v3_pg_create(c, Dict("meta" => meta("demosite.HomePage"), "title" => "Home", "slug" => "home-with-children", "body" => "<p>hi</p>",
                                 "carousel_items" => [Dict("caption" => "First", "embed_url" => "http://example.com/1", "link_external" => "http://example.com/1"),
                                                      Dict("caption" => "Second", "embed_url" => "http://example.com/2", "link_external" => "http://example.com/2")]))
        r.status == 201 || println(text(r))
        @test r.status == 201
        p = get(objects(AP.ApHomePage); slug = "home-with-children")
        items = collect(order_by(filter(objects(AP.ApHomePageCarouselItem); page_id = p.id), "sort_order"))
        @test [i.caption for i in items] == ["First", "Second"] && [i.sort_order for i in items] == [0, 1]
    end
end

@testset "TestV3PageUpdate" begin
    v3_pg_block(; demosite = false) do
        home = v3_pg_home()
        c, _ = sx_v3_superclient()
        page = v3_pg_simple(home, "Original", "original")
        # test_anonymous_returns_401
        sx_v3_problem(v3_pg_patch(Client(), page.id, Dict("title" => "Changed")); status = 401)
        # test_superuser_can_update_page (a draft: the live title stays)
        # (SimplePage's `content` isn't one of its api_fields: ignored)
        r = v3_pg_patch(c, page.id, Dict("title" => "Changed", "content" => "new content"))
        r.status == 200 || println(text(r))
        @test r.status == 200
        p = v3_pg_reload(page)
        @test p.draft_title == "Changed" && p.title == "Original" && p.has_unpublished_changes
        @test latest_revision_as_object(p).content == "some content"
        # (with meta.action publish, it's published)
        r = v3_pg_patch(c, page.id, Dict("title" => "Published title", "meta" => Dict("action" => "publish")))
        @test r.status == 200
        p = v3_pg_reload(page)
        (p.title == "Published title" && p.live && !p.has_unpublished_changes) || println("publish: ", (p.title, p.live, p.has_unpublished_changes), " ", text(r))
        @test p.title == "Published title" && p.live && !p.has_unpublished_changes
        # test_meta_type_mismatch_returns_422
        sx_v3_problem(v3_pg_patch(c, page.id, Dict("title" => "x", "meta" => Dict("type" => "demosite.BlogIndexPage"))); status = 422)
        # test_unknown_page_returns_404
        sx_v3_problem(v3_pg_patch(c, 999999, Dict("title" => "x")); status = 404)
        # test_user_without_change_permission_gets_403
        nc, _ = v3_pg_client(["add_page"], 1)
        sx_v3_problem(v3_pg_patch(nc, page.id, Dict("title" => "x")); status = 403)
        # test_duplicate_slug_returns_422
        v3_pg_simple(home, "Other", "other")
        sx_v3_problem(v3_pg_patch(c, page.id, Dict("slug" => "other")); status = 422,
                      errors = [Dict("loc" => ["slug"], "msg" => "The slug 'other' is already in use within the parent page.")])
    end
end

@testset "TestV3PageCreate and TestV3PageUpdate: tags (#457)" begin
    v3_pg_block(; demosite = false) do
        root = v3_pg_home()
        c, _ = sx_v3_superclient()
        entry(slug) = add_child!(root, AP.ApBlogEntryPage(; title = "Entry", slug = slug, body = "<p>body</p>", date = Date(2020, 1, 1), live = false))
        blog = Dict("type" => "demosite.BlogEntryPage")
        # test_create_page_with_tags
        r = v3_pg_create(c, Dict("meta" => Dict("parent_id" => root.id, "type" => "demosite.BlogEntryPage"), "title" => "Tagged", "slug" => "tagged",
                                 "body" => "<p>body</p>", "date" => "2020-01-01", "tags" => ["Shakespeare, William", "Poetry", "Sonnets and odes"]))
        r.status == 201 || println(text(r))
        @test r.status == 201
        page = get(objects(AP.ApBlogEntryPage); slug = "tagged")
        @test tag_names(page) == ["Poetry", "Shakespeare, William", "Sonnets and odes"]
        @test sort(sx_v3_json(r)["tags"]) == ["Poetry", "Shakespeare, William", "Sonnets and odes"]
        # test_create_page_with_tag_containing_double_quote (as the admin's edit string, which has no escape for one: split)
        r = v3_pg_create(c, Dict("meta" => Dict("parent_id" => root.id, "type" => "demosite.BlogEntryPage"), "title" => "Tagged", "slug" => "tagged-2",
                                 "body" => "<p>body</p>", "date" => "2020-01-01", "tags" => ["O\"Brien"]))
        @test r.status == 201
        @test tag_names(get(objects(AP.ApBlogEntryPage); slug = "tagged-2")) == ["Brien", "O"]
        # test_update_page_tags_replaces_them
        page = entry("entry")
        add_tags!(page, "Old")
        r = v3_pg_patch(c, page.id, Dict("meta" => blog, "tags" => ["Shakespeare, William", "Poetry"]))
        r.status == 200 || println(text(r))
        @test r.status == 200
        @test tag_names(get(objects(AP.ApBlogEntryPage); id = page.id)) == ["Poetry", "Shakespeare, William"]
        # test_update_page_tags_omitted_is_untouched
        page = entry("entry-2")
        add_tags!(page, "Kept")
        r = v3_pg_patch(c, page.id, Dict("meta" => blog, "title" => "Entry renamed"))
        @test r.status == 200
        @test tag_names(get(objects(AP.ApBlogEntryPage); id = page.id)) == ["Kept"]
        # test_update_page_tags_empty_list_clears_them
        page = entry("entry-3")
        add_tags!(page, "Old")
        r = v3_pg_patch(c, page.id, Dict("meta" => blog, "tags" => []))
        @test r.status == 200
        @test tag_names(get(objects(AP.ApBlogEntryPage); id = page.id)) == String[]
        # (null: none too; not a list: a 422)
        add_tags!(page, "Again")
        @test v3_pg_patch(c, page.id, Dict("meta" => blog, "tags" => nothing)).status == 200
        @test tag_names(get(objects(AP.ApBlogEntryPage); id = page.id)) == String[]
        sx_v3_problem(v3_pg_patch(c, page.id, Dict("meta" => blog, "tags" => "Poetry")); status = 422)
    end
end

@testset "TestV3PageUpdate: nested child relations" begin
    v3_pg_block(; demosite = false) do
        c, _ = sx_v3_superclient()
        meta = Dict("type" => "cmstests.EventPage")
        speakers_page() = (delete!(filter(objects(Page); slug = "event")); v3_pg_speaker_event_page())
        # test_patch_nested_child_relation_replaces_it
        page, ada, grace = speakers_page()
        first_award, second_award = order_by(filter(objects(CT.EventPageSpeakerAward); speaker_id = ada.id), "sort_order")
        r = v3_pg_patch(c, page.id, Dict("meta" => meta, "speakers" => [
            Dict("id" => ada.id, "first_name" => "Augusta Ada",
                 "awards" => [Dict("id" => first_award.id, "name" => "First programmer (updated)"), Dict("name" => "New award")]),
            Dict("first_name" => "New", "awards" => [Dict("name" => "Nested new")])]))
        r.status == 200 || println(text(r))
        @test r.status == 200
        state = v3_pg_speakers_state(page)
        @test length(state) == 2
        @test state[1][1:2] == (ada.id, "Augusta Ada")
        @test [a[2] for a in state[1][3]] == ["First programmer (updated)", "New award"]
        @test state[1][3][1][1] == first_award.id && !(second_award.id in [a[1] for a in state[1][3]])
        @test !(grace.id in [s[1] for s in state])
        @test state[2][2] == "New" && [a[2] for a in state[2][3]] == ["Nested new"]
        # test_patch_nested_child_relation_omitted_is_untouched
        page, ada, grace = speakers_page()
        before = v3_pg_speakers_state(page)
        r = v3_pg_patch(c, page.id, Dict("meta" => meta, "speakers" => [Dict("id" => ada.id, "first_name" => "Augusta Ada"),
                                                                        Dict("id" => grace.id, "first_name" => "Grace")]))
        r.status == 200 || println(text(r))
        @test r.status == 200
        after = v3_pg_speakers_state(page)
        @test after[1][2] == "Augusta Ada"
        @test [s[3] for s in after] == [s[3] for s in before]
        # test_patch_nested_child_relation_empty_list_clears_it
        page, ada, grace = speakers_page()
        before = v3_pg_speakers_state(page)
        r = v3_pg_patch(c, page.id, Dict("meta" => meta, "speakers" => [Dict("id" => ada.id, "first_name" => "Ada", "awards" => []),
                                                                        Dict("id" => grace.id, "first_name" => "Grace")]))
        @test r.status == 200
        after = v3_pg_speakers_state(page)
        @test after[1][3] == [] && after[2][3] == before[2][3]
        # test_patch_top_level_relation_omitted_leaves_nested_untouched
        page, ada, grace = speakers_page()
        before = v3_pg_speakers_state(page)
        @test v3_pg_patch(c, page.id, Dict("meta" => meta, "title" => "Renamed")).status == 200
        @test v3_pg_speakers_state(page) == before
    end
end

@testset "TestV3PageDelete" begin
    v3_pg_block(; demosite = false) do
        home = v3_pg_home()
        # test_permission_matrix
        # (a leaf, non-live page of the user's own only needs "add", as can_delete's non-bulk branch)
        for (i, (codes, status)) in enumerate(((nothing, 401), (String[], 403), (["add_page"], 204)))
            c, owner = v3_pg_client(codes, i)
            page = v3_pg_simple(home, "Doomed", "doomed-$i"; live = false, owner_id = owner === nothing ? nothing : owner.id)
            r = v3_pg_delete(c, page.id)
            @test r.status == status
            @test (first(filter(objects(Page); id = page.id)) === nothing) == (status == 204)
        end
        c, _ = sx_v3_superclient()
        # test_delete_logs_action, test_delete_removes_descendants
        page = v3_pg_simple(home, "Parent", "parent")
        child = v3_pg_simple(page, "Child", "child")
        @test v3_pg_delete(c, page.id).status == 204
        @test first(filter(objects(Page); id = child.id)) === nothing
        @test "wagtail.delete" in v3_pg_logs(page)
        # test_cannot_delete_root_page
        sx_v3_problem(v3_pg_delete(c, get(objects(Page); depth = 1).id); status = 403)
        # test_unknown_page_returns_404
        sx_v3_problem(v3_pg_delete(c, 999999); status = 404)
        # TestV3PageDeleteAction: the same through actions/delete/
        page = v3_pg_simple(home, "Doomed", "doomed-action")
        r = Juango.body_request(c, "DELETE", sx_v3_url("pages_actions_delete"; page_id = string(page.id)), "")
        @test r.status == 204 && first(filter(objects(Page); id = page.id)) === nothing
    end
end

@testset "TestV3PageActions" begin
    v3_pg_block(; demosite = false) do
        home = v3_pg_home()
        # TestV3PagePublish: test_permission_matrix
        for (i, (codes, status)) in enumerate(((nothing, 401), (String[], 403), (["add_page"], 403), (["publish_page"], 200)))
            page = v3_pg_simple(home, "Draft", "draft-$i"; live = false)
            c, _ = v3_pg_client(codes, 10 + i)
            before = length(v3_pg_logs(page))
            r = v3_pg_action(c, "publish", page)
            @test r.status == status
            @test v3_pg_reload(page).live == (status == 200)
            status == 200 && @test v3_pg_logs(page)[(before + 1):end] == ["wagtail.publish"]
        end
        sc, _ = sx_v3_superclient()
        # test_publish_page_with_no_revision_creates_one
        page = v3_pg_simple(home, "Draft", "draft-norev"; live = false)
        @test count(page_revisions(page)) == 0
        @test v3_pg_action(sc, "publish", page).status == 200
        @test v3_pg_reload(page).live && count(page_revisions(page)) == 1
        # test_unknown_page_returns_404
        sx_v3_problem(v3_pg_action(sc, "publish", 999999); status = 404)

        # TestV3PageUnpublish: test_recursive_unpublishes_descendants, test_non_recursive_keeps_descendants_live, test_non_live_page_returns_403
        parent = v3_pg_simple(home, "Parent", "unpub-parent")
        child = v3_pg_simple(parent, "Child", "unpub-child")
        @test v3_pg_action(sc, "unpublish", parent, Dict("recursive" => false)).status == 200
        @test !v3_pg_reload(parent).live && v3_pg_reload(child).live
        publish!(save_revision!(v3_pg_reload(parent)))
        @test v3_pg_action(sc, "unpublish", parent, Dict("recursive" => true)).status == 200
        @test !v3_pg_reload(parent).live && !v3_pg_reload(child).live
        sx_v3_problem(v3_pg_action(sc, "unpublish", parent); status = 403)
        # (the permission: publish)
        live = v3_pg_simple(home, "Live", "unpub-live")
        c, _ = v3_pg_client(["change_page"], 20)
        sx_v3_problem(v3_pg_action(c, "unpublish", live); status = 403)

        # TestV3PageCopy: test_permission_matrix
        for (i, (codes, extra, status)) in enumerate(((nothing, Dict(), 401), (String[], Dict(), 403), (["add_page"], Dict(), 403),
                                                      (["add_page"], Dict("keep_live" => false), 201), (["add_page", "publish_page"], Dict(), 201)))
            c, owner = v3_pg_client(codes, 30 + i)
            dest = v3_pg_simple(home, "Destination", "destination-$i"; owner_id = owner === nothing ? nothing : owner.id)
            src = v3_pg_simple(home, "Src", "src-$i"; owner_id = owner === nothing ? nothing : owner.id)
            r = v3_pg_action(c, "copy", src, merge(Dict{String,Any}("destination_id" => dest.id), extra))
            r.status == status || println("copy $i: ", text(r))
            @test r.status == status
            if status == 201
                new = get(objects(Page); id = sx_v3_json(r)["id"])
                @test v3_pg_parent_id(new) == dest.id && new.live == get(extra, "keep_live", true)
            end
        end
        # test_copy_recursive_includes_descendants, test_duplicate_slug_finds_available_slug, test_defaults_destination_to_parent
        src = v3_pg_simple(home, "Tree", "tree")
        leaf = v3_pg_simple(src, "Leaf", "leaf")
        r = v3_pg_action(sc, "copy", src, Dict("recursive" => true))
        @test r.status == 201
        new = get(objects(Page); id = sx_v3_json(r)["id"])
        @test v3_pg_parent_id(new) == home.id && new.slug != "tree" && startswith(new.slug, "tree") && new.numchild == 1
        # test_slug_override, test_title_override
        r = v3_pg_action(sc, "copy", src, Dict("slug" => "tree-copy", "title" => "Tree copy"))
        @test r.status == 201 && get(objects(Page); id = sx_v3_json(r)["id"]).slug == "tree-copy" &&
              get(objects(Page); id = sx_v3_json(r)["id"]).title == "Tree copy"
        # test_invalid_slug_returns_422
        sx_v3_problem(v3_pg_action(sc, "copy", src, Dict("slug" => "not a slug!")); status = 422)
        # test_unknown_destination_returns_404
        sx_v3_problem(v3_pg_action(sc, "copy", src, Dict("destination_id" => 999999)); status = 404)
        # test_recursive_copy_into_own_descendant_returns_422
        sx_v3_problem(v3_pg_action(sc, "copy", src, Dict("destination_id" => leaf.id, "recursive" => true)); status = 422)

        # TestV3PageMove: test_permission_matrix
        for (i, (codes, status)) in enumerate(((nothing, 401), (String[], 403), (["add_page"], 200)))
            c, owner = v3_pg_client(codes, 40 + i)
            section = v3_pg_simple(home, "Section", "section-$i"; owner_id = owner === nothing ? nothing : owner.id)
            page = v3_pg_simple(home, "Movable", "movable-$i"; live = false, owner_id = owner === nothing ? nothing : owner.id)
            before = length(v3_pg_logs(page))
            r = v3_pg_action(c, "move", page, Dict("destination_id" => section.id, "position" => "last-child"))
            r.status == status || println("move $i: ", text(r))
            @test r.status == status
            @test v3_pg_parent_id(page) == (status == 200 ? section.id : home.id)
            status == 200 && @test v3_pg_logs(page)[(before + 1):end] == ["wagtail.move"]
        end
        # test_move_first_child
        section = v3_pg_simple(home, "Section", "section-x")
        v3_pg_simple(section, "Existing", "existing")
        page = v3_pg_simple(home, "Movable", "movable-x")
        @test v3_pg_action(sc, "move", page, Dict("destination_id" => section.id, "position" => "first-child")).status == 200
        @test first(order_by(filter(objects(Page); depth = section.depth + 1, path__startswith = v3_pg_reload(section).path), "path")).id == page.id
        # test_invalid_position_returns_422, test_unknown_destination_returns_404, test_moving_into_own_descendant_returns_403
        sx_v3_problem(v3_pg_action(sc, "move", page, Dict("destination_id" => section.id, "position" => "sideways")); status = 422)
        sx_v3_problem(v3_pg_action(sc, "move", page, Dict("destination_id" => 999999)); status = 404)
        sx_v3_problem(v3_pg_action(sc, "move", section, Dict("destination_id" => page.id)); status = 403)

        # TestV3PageRevert: test_revert_creates_new_revision_without_publishing
        page = v3_pg_simple(home, "First", "revertable")
        first_rev = save_revision!(v3_pg_reload(page))
        p = v3_pg_reload(page); p.title = "Second"; save_revision!(p)
        r = v3_pg_action(sc, "revert", page, Dict("revision_id" => first_rev.id))
        r.status == 200 || println(text(r))
        @test r.status == 200
        p = v3_pg_reload(page)
        @test p.draft_title == "First" && count(page_revisions(p)) == 3
        # test_unknown_revision_returns_404, test_revision_belonging_to_another_page_returns_404
        sx_v3_problem(v3_pg_action(sc, "revert", page, Dict("revision_id" => 999999)); status = 404)
        other_rev = save_revision!(v3_pg_simple(home, "Other", "other-rev"))
        sx_v3_problem(v3_pg_action(sc, "revert", page, Dict("revision_id" => other_rev.id)); status = 404)

        # TestV3PageCreateAlias and TestV3PageConvertAlias
        src = v3_pg_simple(home, "Aliased", "aliased")
        r = v3_pg_action(sc, "create_alias", src, Dict{String,Any}())
        r.status == 201 || println(text(r))
        @test r.status == 201
        alias = get(objects(Page); id = sx_v3_json(r)["id"])
        @test alias.alias_of_id == src.id && v3_pg_parent_id(alias) == home.id && alias.slug != "aliased"
        r = v3_pg_action(sc, "create_alias", src, Dict("slug" => "aliased-2", "destination_id" => section.id))
        @test r.status == 201 && get(objects(Page); id = sx_v3_json(r)["id"]).slug == "aliased-2"
        sx_v3_problem(v3_pg_action(sc, "create_alias", src, Dict("slug" => "bad slug!")); status = 422)
        # test_non_alias_page_returns_422
        sx_v3_problem(v3_pg_action(sc, "convert_alias", src); status = 422)
        # test_convert_alias_logs_action
        @test v3_pg_action(sc, "convert_alias", alias).status == 200
        @test v3_pg_reload(alias).alias_of_id === nothing && "wagtail.convert_alias" in v3_pg_logs(alias)
    end
end

@testset "TestV3PageCopyForTranslation" begin
    v3_pg_block(; demosite = false, WAGTAIL_I18N_ENABLED = true, WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")]) do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmslocales", "cmssimpletranslation"])) do
            home = v3_pg_home()
            fr = tr_locale("fr")
            page = v3_pg_simple(home, "English page", "english-page")
            sc, _ = sx_v3_superclient()
            # test_missing_translated_parent_returns_422
            sx_v3_problem(v3_pg_action(sc, "copy_for_translation", page, Dict("locale" => "fr")); status = 422,
                          errors = [Dict("type" => "parent_not_translated_error")])
            # test_copy_parents_creates_missing_translated_parents
            r = v3_pg_action(sc, "copy_for_translation", page, Dict("locale" => "fr", "copy_parents" => true))
            r.status == 201 || println(text(r))
            @test r.status == 201
            new = get(objects(Page); id = sx_v3_json(r)["id"])
            @test new.locale_id == fr.id && new.translation_key == page.translation_key
            # test_requires_submit_translation_permission
            c, _ = v3_pg_client(["add_page", "change_page"], 60)
            other = v3_pg_simple(home, "Other", "other-page")
            sx_v3_problem(v3_pg_action(c, "copy_for_translation", other, Dict("locale" => "fr")); status = 403)
            # test_unknown_locale_returns_404, test_unknown_page_returns_404
            sx_v3_problem(v3_pg_action(sc, "copy_for_translation", other, Dict("locale" => "de")); status = 404)
            sx_v3_problem(v3_pg_action(sc, "copy_for_translation", 999999, Dict("locale" => "fr")); status = 404)
            # test_disabled_when_i18n_disabled
            override_settings(; WAGTAIL_I18N_ENABLED = false) do
                sx_v3_problem(v3_pg_action(sc, "copy_for_translation", other, Dict("locale" => "fr")); status = 404,
                              detail_contains = "Internationalization is not enabled.")
            end
            # (the listing's locale and translation_of filters: test_locale_filter, test_translation_of_filter)
            @test v3_pg_ids(v3_pg_list(sc; locale = "fr")) == Any[x.id for x in order_by(filter(objects(Page); locale_id = fr.id), "path")] ||
                  Set(v3_pg_ids(v3_pg_list(sc; locale = "fr"))) == Set(x.id for x in filter(objects(Page); locale_id = fr.id))
            @test v3_pg_ids(v3_pg_list(sc; translation_of = page.id)) == [new.id]
        end
    end
end

@testset "TestV3PageRevisions" begin
    v3_pg_block(; demosite = false) do
        home = v3_pg_home()
        page = v3_pg_simple(home, "Revised", "revised")
        p = v3_pg_reload(page); p.title = "Revised 1"; r1 = save_revision!(p)
        p = v3_pg_reload(page); p.title = "Revised 2"; r2 = save_revision!(p)
        sc, _ = sx_v3_superclient()
        url = sx_v3_url("list_page_revisions"; page_id = string(page.id))
        # test_list_revisions (the latest first)
        r = get(sc, url)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["count"] == 2 && [x["id"] for x in d["items"]] == [r2.id, r1.id]
        # test_revision_detail
        r = get(sc, sx_v3_url("detail_page_revision"; page_id = string(page.id), revision_id = string(r1.id)))
        @test r.status == 200 && sx_v3_json(r)["id"] == r1.id
        # test_revision_of_another_page_returns_404
        other = save_revision!(v3_pg_simple(home, "Other", "other-r"))
        sx_v3_problem(get(sc, sx_v3_url("detail_page_revision"; page_id = string(page.id), revision_id = string(other.id))); status = 404)
        # test_anonymous_returns_401, test_user_without_permission_gets_403
        sx_v3_problem(get(Client(), url); status = 401)
        c, _ = v3_pg_client(String[], 70)
        sx_v3_problem(get(c, url); status = 403)
    end
end

@testset "TestV3PageWorkflow" begin
    v3_pg_block(; demosite = false) do
        home = v3_pg_home()
        page = v3_pg_simple(home, "Moderated", "moderated"; live = false)
        save_revision!(v3_pg_reload(page))
        sc, _ = sx_v3_superclient()
        # (a workflow on the home page's tree, as the migrations' default one)
        g = create(Juango.Group; name = "V3 moderators")
        task = create(GroupApprovalTask; name = "V3 approval")
        Juango.add!(task.groups, g)
        wf = create(Workflow; name = "V3 workflow")
        create(WorkflowTask; workflow = wf, task_id = task.id, sort_order = 0)
        create(WorkflowPage; page = home, workflow = wf)
        # test_status_without_workflow_in_progress
        r = get(sc, sx_v3_url("get_page_workflow"; page_id = string(page.id)))
        r.status == 200 || println(text(r))
        @test r.status == 200
        # test_submit
        r = v3_pg_action(sc, "workflow_submit", page)
        r.status == 200 || println(text(r))
        @test r.status == 200
        @test workflow_in_progress(v3_pg_reload(page))
        # test_history
        r = get(sc, sx_v3_url("list_page_workflow_history"; page_id = string(page.id)))
        @test r.status == 200 && sx_v3_json(r)["count"] == 1
        # test_cancel
        @test v3_pg_action(sc, "workflow_cancel", page).status == 200
        @test !workflow_in_progress(v3_pg_reload(page))
        # test_anonymous_returns_401
        sx_v3_problem(get(Client(), sx_v3_url("get_page_workflow"; page_id = string(page.id))); status = 401)
    end
end

end # testset
