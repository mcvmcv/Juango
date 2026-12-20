# Snippets: the create, edit, copy, delete and bulk delete views (src/admin/viewsets.jl, snippets.jl), with Wagtail's
# own tests ported: wagtail/snippets/tests/test_create_view.py, test_edit_view.py, test_copy_view.py,
# test_delete_view.py and test_bulk_actions/test_bulk_delete.py. Wagtail's test classes are the testsets, their test
# methods comments. Left out, each noted where it would be: Wagtail's markup (Stimulus controllers, side panels, dialogs), autosave (`_w_hydrate_create_view`, outdated and overwritten revisions over JSON: in cms_autosave.jl), tags, locales (in cms_translations_snippets.jl),
# the action menu hooks (in cms_viewset_features.jl). (test_usage.py is in cms_references.jl.) JuangoCMS has no freeze_time: timestamps are checked to fall in the request.
# julia --project=test lib/JuangoCMS/test/cms_snippets_views.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

"An object's ModelLogEntries with these fields (Wagtail's `ModelLogEntry.objects.for_instance(obj).filter(...)`)."
sn_logs(@nospecialize(obj); kw...) = filter(log_entries_for_instance(ModelLogEntry, obj); kw...)

# --- test_create_view.py --------------------------------------------------------------------------------------------------

@testset "TestSnippetCreateView" begin
    sn_block() do
        c, u = sn_login()
        add = sn_url(CT.Advert, "add")
        # test_simple
        r = get(c, add)
        @test r.status == 200 && "cms/admin/snippets/create.html" in r.templates
        @test !occursin("role=\"tablist\"", sn_html(r))
        @test occursin("id=\"w-editor-form\"", sn_html(r))
        # test_snippet_with_tabbed_interface
        r = get(c, sn_rev("wagtailsnippets_tests_advertwithtabbedinterface:add"))
        @test r.status == 200 && occursin("role=\"tablist\"", sn_html(r))
        @test occursin("href=\"#tab-advert\"", sn_html(r)) && occursin("href=\"#tab-other\"", sn_html(r))
        @test occursin("Other panels help text", sn_html(r)) && occursin("Top-level help text", sn_html(r))
        # test_create_invalid
        r = post(c, add, Dict("foo" => "bar"))
        @test r.status == 200
        @test occursin("The advert could not be created due to errors.", sn_html(r))
        @test count("This field is required", sn_html(r)) == 1
        # test_create_invalid_with_json_response
        r = post(c, add, Dict("foo" => "bar"); headers = SN_JSON)
        @test r.status == 400 && sn_is_json(r)
        @test sn_json(r) == Dict("success" => false, "error_code" => "validation_error",
                                 "error_message" => "There are validation errors, click save to highlight them.")
        # test_create
        r = post(c, add, Dict("text" => "test_advert", "url" => "http://www.example.com/"))
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_advert:list"))
        snippets = filter(objects(CT.Advert); text = "test_advert")
        @test count(snippets) == 1 && first(snippets).url == "http://www.example.com/"
        delete!(objects(CT.Advert))
        # test_create_with_json_response
        r = post(c, add, Dict("text" => "test_advert", "url" => "http://www.example.com/"); headers = SN_JSON)
        @test r.status == 200 && sn_is_json(r)
        snippet = only(collect(filter(objects(CT.Advert); text = "test_advert")))
        @test snippet.url == "http://www.example.com/"
        j = sn_json(r)
        edit_url = sn_url(CT.Advert, "edit", snippet)
        @test j["success"] == true && j["pk"] == snippet.pk && j["field_updates"] == Dict()
        @test j["url"] == edit_url && j["hydrate_url"] == "$edit_url?_w_hydrate_create_view=1"
        delete!(objects(CT.Advert))
        # test_create_with_inline_models_and_json_response
        r = post(c, sn_url(ST.RevisableCluster, "add"),
                 Dict("text" => "Created with one child", "children-TOTAL_FORMS" => "1", "children-INITIAL_FORMS" => "0",
                      "children-MIN_NUM_FORMS" => "0", "children-MAX_NUM_FORMS" => "1000", "children-0-id" => "", "children-0-text" => "Child 1");
                 headers = SN_JSON)
        @test r.status == 200 && sn_is_json(r)
        snippet = only(collect(filter(objects(ST.RevisableCluster); text = "Created with one child")))
        children = collect(objects(ST.RevisableClusterChild))
        @test length(children) == 1 && children[1].text == "Child 1"
        j = sn_json(r)
        @test j["success"] == true && j["pk"] == snippet.pk
        @test j["field_updates"] == Dict("children-INITIAL_FORMS" => "1", "children-0-id" => string(children[1].pk))
        # (test_create_with_tags: JuangoCMS's Advert has no tags)
        # test_create_file_upload_multipart
        r = get(c, sn_url(ST.FileUploadSnippet, "add"))
        @test occursin("enctype=\"multipart/form-data\"", sn_html(r))
        r = post(c, sn_url(ST.FileUploadSnippet, "add"),
                 Dict("file" => Juango.UploadedFile("test.txt", Vector{UInt8}("Uploaded file"); content_type = "text/plain")))
        @test sn_redirects(r, sn_rev("wagtailsnippets_snippetstests_fileuploadsnippet:list"))
        snippet = only(collect(objects(ST.FileUploadSnippet)))
        @test String(read(snippet.file)) == "Uploaded file"
        # test_create_with_revision
        r = post(c, sn_url(ST.RevisableModel, "add"), Dict("text" => "create_revisable"))
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_revisablemodel:list"))
        snippets = filter(objects(ST.RevisableModel); text = "create_revisable")
        @test count(snippets) == 1
        revs = collect(sn_revisions(first(snippets)))
        @test length(revs) == 1 && revs[1].content["text"] == "create_revisable"
        log_entries = sn_logs(first(snippets); action = "wagtail.create")           # (the entry has the revision)
        @test count(log_entries) == 1 && first(log_entries).revision_id == revs[1].id
        # test_before_create_snippet_hook_get
        hook = (req, model) -> (@test(req isa Juango.Request); @test(model === CT.Advert); HttpResponse("Overridden!"))
        r = with_hook(() -> get(c, add), "before_create_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        # test_before_create_snippet_hook_get_with_json_response
        blocked = Dict("success" => false, "error_code" => "blocked_by_hook", "error_message" => "Request to create advert was blocked by hook.")
        json_hook = (req, model) -> Juango.JsonResponse(Dict("status" => "purple"))
        @test sn_json(with_hook(() -> get(c, add; headers = SN_JSON), "before_create_snippet", hook)) == blocked
        @test sn_json(with_hook(() -> get(c, add; headers = SN_JSON), "before_create_snippet", json_hook)) == Dict("status" => "purple")
        # test_before_create_snippet_hook_post
        delete!(objects(CT.Advert))
        r = with_hook(() -> post(c, add, Dict("text" => "Hook test", "url" => "http://www.example.com/")), "before_create_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!" && !exists(objects(CT.Advert))
        # test_before_create_snippet_hook_post_with_json_response
        r = with_hook(() -> post(c, add, Dict("text" => "Hook test", "url" => "http://www.example.com/"); headers = SN_JSON), "before_create_snippet", hook)
        @test r.status == 400 && sn_json(r) == blocked && !exists(objects(CT.Advert))
        r = with_hook(() -> post(c, add, Dict("text" => "Hook test", "url" => "http://www.example.com/"); headers = SN_JSON), "before_create_snippet", json_hook)
        @test sn_json(r) == Dict("status" => "purple") && !exists(objects(CT.Advert))
        # test_after_create_snippet_hook
        hook2 = (req, inst) -> (@test(inst.text == "Hook test" && inst.url == "http://www.example.com/"); HttpResponse("Overridden!"))
        r = with_hook(() -> post(c, add, Dict("text" => "Hook test", "url" => "http://www.example.com/")), "after_create_snippet", hook2)
        @test r.status == 200 && sn_html(r) == "Overridden!" && count(objects(CT.Advert)) == 1
        delete!(objects(CT.Advert))
        # test_after_create_snippet_hook_with_json_response
        r = with_hook(() -> post(c, add, Dict("text" => "Hook test", "url" => "http://www.example.com/"); headers = SN_JSON), "after_create_snippet", hook2)
        @test r.status == 200 && sn_json(r)["success"] == true && count(objects(CT.Advert)) == 1
        delete!(objects(CT.Advert))
        r = with_hook(() -> post(c, add, Dict("text" => "Hook test", "url" => "http://www.example.com/"); headers = SN_JSON), "after_create_snippet",
                      (req, inst) -> Juango.JsonResponse(Dict("status" => "purple")))
        @test sn_json(r) == Dict("status" => "purple") && count(objects(CT.Advert)) == 1
        # test_get_with_limited_permissions / test_create_with_limited_permissions
        u = sn_demote!(u)
        @test get(c, add).status == 302
        @test post(c, add, Dict("text" => "test text", "url" => "http://www.example.com/")).status == 302
    end
end

@testset "TestCreateDraftStateSnippet" begin
    sn_block() do
        c, u = sn_login()
        add = sn_rev("wagtailsnippets_tests_draftstatemodel:add")
        # test_get
        r = get(c, add)
        @test r.status == 200 && "cms/admin/snippets/create.html" in r.templates
        h = sn_html(r)
        @test occursin("Save draft", h) && occursin("Publish", h) && occursin("name=\"action-publish\"", h)
        @test occursin("No publishing schedule set", h)
        @test occursin("<form method=\"post\" action=\"$add\"", h)
        @test !occursin("/unpublish/", h) && !occursin("Unpublish", h)
        # test_save_draft
        r = post(c, add, Dict("text" => "Draft-enabled Foo"))
        snippet = get(objects(ST.DraftStateModel); text = "Draft-enabled Foo")
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet)))
        @test snippet.live == false && snippet.has_unpublished_changes == true
        @test snippet.first_published_at === nothing && snippet.last_published_at === nothing && snippet.live_revision_id === nothing
        @test snippet.latest_revision_id !== nothing && snippet.latest_revision.content["text"] == "Draft-enabled Foo"
        log_entry = get(sn_logs(snippet; action = "wagtail.create"))
        @test log_entry.revision_id == snippet.latest_revision_id && log_entry.label == "Draft-enabled Foo"
        # test_create_skips_validation_when_saving_draft
        r = post(c, add, Dict("text" => ""))
        snippet = get(objects(ST.DraftStateModel); text = "")
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet)))
        @test snippet.live == false
        @test latest_str(snippet) == "DraftStateModel object ($(snippet.pk))"
        log_entry = get(sn_logs(snippet; action = "wagtail.create"))                 # (with a fallback label)
        @test log_entry.revision_id == snippet.latest_revision_id && log_entry.label == "DraftStateModel object ($(snippet.pk))"
        delete!(objects(ST.DraftStateModel))
        # test_required_asterisk_on_reshowing_form
        r = post(c, reverse_url("cmsadmin:some_namespace:add"), Dict("text" => "", "country_code" => "UK", "some_number" => "meef"))
        @test r.status == 200
        @test !occursin("This field is required.", sn_html(r))
        @test count("Enter a whole number.", sn_html(r)) == 1
        @test occursin(r"<label for=\"id_text\">[^<]* <span class=\"required\">\*</span>", sn_html(r))
        # test_create_will_not_publish_invalid_snippet
        r = post(c, add, Dict("text" => "", "action-publish" => "Publish"))
        @test r.status == 200
        @test occursin("The draft state model could not be created due to errors.", sn_html(r))
        @test !exists(filter(objects(ST.DraftStateModel); text = ""))
        # test_publish
        t0 = timezone_now()
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, add, Dict("text" => "Draft-enabled Foo, Published", "action-publish" => "action-publish"))
        end
        t1 = timezone_now()
        snippet = get(objects(ST.DraftStateModel); text = "Draft-enabled Foo, Published")
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatemodel:list"))
        @test snippet.live == true && snippet.has_unpublished_changes == false
        @test sn_during(snippet.first_published_at, t0, t1) && sn_during(snippet.last_published_at, t0, t1)
        @test snippet.live_revision_id !== nothing && snippet.live_revision_id == snippet.latest_revision_id
        @test snippet.live_revision.content["text"] == "Draft-enabled Foo, Published"
        @test length(calls) == 1 && calls[1][1] === ST.DraftStateModel && calls[1][2] == snippet && calls[1][2] isa ST.DraftStateModel
        delete!(objects(ST.DraftStateModel))
        # test_create_scheduled
        go_live_at, expire_at = timezone_now() + Dates.Day(1), timezone_now() + Dates.Day(2)
        fmt_dt(d) = Dates.format(d, "yyyy-mm-dd HH:MM")
        r = post(c, add, Dict("text" => "Some content", "go_live_at" => fmt_dt(go_live_at), "expire_at" => fmt_dt(expire_at)))
        snippet = get(objects(ST.DraftStateModel); text = "Some content")
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet)))
        @test Dates.Date(snippet.go_live_at) == Dates.Date(go_live_at) && Dates.Date(snippet.expire_at) == Dates.Date(expire_at)
        @test snippet.expired == false && JuangoCMS.object_status_string(snippet) == "draft"
        @test !exists(exclude(object_revisions(snippet); approved_go_live_at__isnull = true))
        # test_create_scheduled_go_live_before_expiry
        r = post(c, add, Dict("text" => "Some content", "go_live_at" => fmt_dt(timezone_now() + Dates.Day(2)), "expire_at" => fmt_dt(timezone_now() + Dates.Day(1))))
        @test r.status == 200
        @test occursin("Go live date/time must be before expiry date/time", sn_html(r))
        # test_create_scheduled_expire_in_the_past
        r = post(c, add, Dict("text" => "Some content", "expire_at" => fmt_dt(timezone_now() - Dates.Day(1))))
        @test r.status == 200
        @test occursin("Expiry date/time must be in the future.", sn_html(r))
        # test_publish_bad_permissions
        delete!(objects(ST.DraftStateModel))
        u = sn_demote!(u, (ST.DraftStateModel, "add_draftstatemodel"), (ST.DraftStateModel, "change_draftstatemodel"))
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, add, Dict("text" => "Draft-enabled Foo", "action-publish" => "action-publish"))
        end
        snippet = get(objects(ST.DraftStateModel); text = "Draft-enabled Foo")
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet)))
        @test snippet.live == false && snippet.has_unpublished_changes == true
        @test snippet.latest_revision_id !== nothing && snippet.live_revision_id === nothing
        @test snippet.latest_revision.content["text"] == "Draft-enabled Foo" && isempty(calls)
        # test_publish_with_publish_permission
        Juango.add!(u.user_permissions, sn_perm(ST.DraftStateModel, "publish_draftstatemodel"))
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, add, Dict("text" => "Draft-enabled Foo, Published", "action-publish" => "action-publish"))
        end
        snippet = get(objects(ST.DraftStateModel); text = "Draft-enabled Foo, Published")
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatemodel:list"))
        @test snippet.live == true && snippet.has_unpublished_changes == false
        @test snippet.live_revision_id == snippet.latest_revision_id && length(calls) == 1
    end
end

@testset "TestSnippetViewWithCustomPrimaryKey" begin
    # (test_edit_view.py)
    sn_block(; fixture = true) do
        c, _ = sn_login()
        T = ST.StandardSnippetWithCustomPrimaryKey
        a = create(T; snippet_id = "snippet/01", text = "Hello")
        b = create(T; snippet_id = "abc_407269_1", text = "Goodbye")
        list = sn_rev("wagtailsnippets_snippetstests_standardsnippetwithcustomprimarykey:list")
        # test_show_edit_view
        for s in (a, b)
            r = get(c, sn_url(T, "edit", s))
            @test r.status == 200 && "cms/admin/snippets/edit.html" in r.templates
        end
        # test_edit_invalid
        r = post(c, sn_url(T, "edit", a), Dict("foo" => "bar"))
        @test occursin("The standard snippet with custom primary key could not be saved due to errors.", sn_html(r))
        @test count("<ul class=\"error-message\">", sn_html(r)) == 2
        @test occursin(r"field-snippet_id[^>]*>.*?<ul class=\"error-message\"><li>This field is required", sn_html(r))
        # test_get_delete
        for s in (a, b)
            r = get(c, sn_rev("wagtailsnippets_snippetstests_standardsnippetwithcustomprimarykey:delete"; pk = sn_quote(s)))
            @test r.status == 200 && "cms/admin/generic/confirm_delete.html" in r.templates
        end
        # test_usage_link
        for s in (a, b)
            r = get(c, sn_rev("wagtailsnippets_snippetstests_standardsnippetwithcustomprimarykey:delete"; pk = sn_quote(s)))
            @test r.status == 200 && "cms/admin/generic/confirm_delete.html" in r.templates
            @test occursin("This standard snippet with custom primary key is referenced 0 times", sn_html(r))
            @test occursin(sn_rev("wagtailsnippets_snippetstests_standardsnippetwithcustomprimarykey:usage"; pk = sn_quote(s)) *
                           "?describe_on_delete=1", sn_html(r))
        end
        # test_edit
        r = post(c, sn_url(T, "edit", a), Dict("text" => "Edited snippet", "snippet_id" => "snippet_id_edited"))
        @test sn_redirects(r, list)
        @test count(objects(T)) == 3                       # (saving with a new primary key creates a new instance)
        @test exists(filter(objects(T); pk = "snippet_id_edited")) && exists(filter(objects(T); pk = "snippet/01"))
        delete!(filter(objects(T); pk = "snippet_id_edited"))
        # test_create
        r = post(c, sn_url(T, "add"), Dict("text" => "test snippet", "snippet_id" => "snippet/02"))
        @test sn_redirects(r, list)
        @test count(objects(T)) == 3
        @test last(collect(order_by(objects(T), "snippet_id"))).text == "test snippet"
    end
end

# --- test_edit_view.py ---------------------------------------------------------------------------------------------------

@testset "TestSnippetEditView" begin
    sn_block(; fixture = true) do
        c, u = sn_login()
        snippet = get(objects(CT.Advert); pk = 1)
        edit = sn_url(CT.Advert, "edit", snippet)
        # test_simple
        r = get(c, edit)
        @test r.status == 200 && "cms/admin/snippets/edit.html" in r.templates
        @test !occursin("role=\"tablist\"", sn_html(r))
        @test occursin(sn_url(CT.Advert, "delete", snippet), sn_html(r))
        @test get_edit_url(AdminURLFinder(u), snippet) == "/admin/snippets/cmstests/advert/edit/$(snippet.pk)/"
        # test_non_existent_model
        @test get(c, "/admin/snippets/cmstests/foo/edit/$(sn_quote(snippet))/").status == 404
        # test_nonexistent_id
        @test get(c, sn_rev("wagtailsnippets_tests_advert:edit"; pk = "999999")).status == 404
        # test_edit_invalid
        r = post(c, edit, Dict("foo" => "bar"))
        @test r.status == 200 && occursin("The advert could not be saved due to errors.", sn_html(r))
        @test count("This field is required", sn_html(r)) == 1
        # test_edit_invalid_with_json_response
        r = post(c, edit, Dict("foo" => "bar"); headers = SN_JSON)
        @test r.status == 400 && sn_is_json(r)
        @test sn_json(r) == Dict("success" => false, "error_code" => "validation_error",
                                 "error_message" => "There are validation errors, click save to highlight them.")
        # test_edit
        r = post(c, edit, Dict("text" => "edited_test_advert", "url" => "http://www.example.com/edited"))
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_advert:list"))
        snippets = filter(objects(CT.Advert); text = "edited_test_advert")
        @test count(snippets) == 1 && first(snippets).url == "http://www.example.com/edited"
        # test_edit_with_json_response
        r = post(c, edit, Dict("text" => "edited_test_advert 2", "url" => "http://www.example.com/edited"); headers = SN_JSON)
        @test r.status == 200 && sn_is_json(r)
        j = sn_json(r)
        @test j["success"] == true && j["pk"] == snippet.pk && j["field_updates"] == Dict()
        @test sn_reload(snippet).text == "edited_test_advert 2"
        # (test_edit_with_tags: no tags)
        # test_before_edit_snippet_hook_get
        hook = (req, inst) -> (@test(req isa Juango.Request); @test(inst.text == "edited_test_advert 2"); HttpResponse("Overridden!"))
        r = with_hook(() -> get(c, edit), "before_edit_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        # test_before_edit_snippet_hook_get_with_json_response
        blocked = Dict("success" => false, "error_code" => "blocked_by_hook", "error_message" => "Request to edit advert was blocked by hook.")
        @test sn_json(with_hook(() -> get(c, edit; headers = SN_JSON), "before_edit_snippet", hook)) == blocked
        @test sn_json(with_hook(() -> get(c, edit; headers = SN_JSON), "before_edit_snippet",
                                (req, inst) -> Juango.JsonResponse(Dict("status" => "purple")))) == Dict("status" => "purple")
        # test_before_edit_snippet_hook_post
        data = Dict("text" => "Edited and runs hook", "url" => "http://www.example.com/hook-enabled-edited")
        r = with_hook(() -> post(c, edit, data), "before_edit_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!" && sn_reload(snippet).text == "edited_test_advert 2"
        # test_before_edit_snippet_hook_post_with_json_response
        r = with_hook(() -> post(c, edit, data; headers = SN_JSON), "before_edit_snippet", hook)
        @test r.status == 400 && sn_json(r) == blocked && sn_reload(snippet).text == "edited_test_advert 2"
        # test_after_edit_snippet_hook
        hook2 = (req, inst) -> (@test(inst.text == "Edited and runs hook" && inst.url == "http://www.example.com/hook-enabled-edited"); HttpResponse("Overridden!"))
        r = with_hook(() -> post(c, edit, data), "after_edit_snippet", hook2)
        @test r.status == 200 && sn_html(r) == "Overridden!" && sn_reload(snippet).text == "Edited and runs hook"
        # test_after_edit_snippet_hook_with_json_response
        r = with_hook(() -> post(c, edit, data; headers = SN_JSON), "after_edit_snippet", hook2)
        @test r.status == 200 && sn_json(r)["success"] == true
        r = with_hook(() -> post(c, edit, data; headers = SN_JSON), "after_edit_snippet", (req, inst) -> Juango.JsonResponse(Dict("status" => "purple")))
        @test sn_json(r) == Dict("status" => "purple")
        # (test_register_snippet_action_menu_item, test_construct_snippet_action_menu: in cms_viewset_features.jl)
        # test_previewable_snippet
        item = create(ST.PreviewableModel; text = "Preview-enabled snippet")
        r = get(c, sn_url(ST.PreviewableModel, "edit", item))
        @test r.status == 200
        @test occursin("data-preview-url=\"$(sn_url(ST.PreviewableModel, "preview_on_edit", item))\"", sn_html(r))
        # test_get_with_limited_permissions / test_edit_with_limited_permissions
        u = sn_demote!(u)
        @test get(c, edit).status == 302
        @test post(c, edit, Dict("text" => "test text", "url" => "http://www.example.com/")).status == 302
        @test get_edit_url(AdminURLFinder(u), snippet) === nothing
    end
end

@testset "TestEditTabbedSnippet / TestEditFileUploadSnippet" begin
    sn_block(; fixture = true) do
        c, _ = sn_login()
        # test_snippet_with_tabbed_interface
        snippet = get(objects(ST.AdvertWithTabbedInterface); pk = 1)
        r = get(c, sn_url(ST.AdvertWithTabbedInterface, "edit", snippet))
        @test r.status == 200 && "cms/admin/snippets/edit.html" in r.templates
        @test occursin("role=\"tablist\"", sn_html(r))
        @test occursin("href=\"#tab-advert\"", sn_html(r)) && occursin("href=\"#tab-other\"", sn_html(r))
        # test_edit_file_upload_multipart
        f = create(ST.FileUploadSnippet; file = Juango.UploadedFile("test.txt", Vector{UInt8}("Initial file"); content_type = "text/plain"))
        edit = sn_url(ST.FileUploadSnippet, "edit", f)
        @test occursin("enctype=\"multipart/form-data\"", sn_html(get(c, edit)))
        r = post(c, edit, Dict("file" => Juango.UploadedFile("replacement.txt", Vector{UInt8}("Replacement"); content_type = "text/plain")))
        @test sn_redirects(r, sn_rev("wagtailsnippets_snippetstests_fileuploadsnippet:list"))
        @test String(read(sn_reload(f).file)) == "Replacement"
    end
end

@testset "TestEditRevisionSnippet" begin
    sn_block() do
        c, _ = sn_login()
        snippet = create(ST.RevisableModel; text = "foo")
        edit = sn_url(ST.RevisableModel, "edit", snippet)
        # test_edit_snippet_with_revision
        r = post(c, edit, Dict("text" => "bar"))
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_revisablemodel:list"))
        @test count(filter(objects(ST.RevisableModel); text = "bar")) == 1
        revs = collect(sn_revisions(snippet))
        @test length(revs) == 1 && revs[1].content["text"] == "bar"
        log_entries = sn_logs(snippet; action = "wagtail.edit")                       # (the entry has the revision)
        @test count(log_entries) == 1 && first(log_entries).revision_id == revs[1].id
        # test_edit_snippet_with_revision_and_json_response
        r = post(c, edit, Dict("text" => "baz"); headers = SN_JSON)
        @test r.status == 200 && sn_is_json(r)
        revs = collect(sn_revisions(snippet))
        @test length(revs) == 2 && revs[1].content["text"] == "baz"
        j = sn_json(r)
        @test j["success"] == true && j["pk"] == snippet.pk && j["field_updates"] == Dict()
        @test j["revision_id"] == revs[1].id
        # (the entry has the revision: one more edit's, after the test before's)
        @test count(sn_logs(snippet; action = "wagtail.edit")) == 2
        @test count(sn_logs(snippet; action = "wagtail.edit", revision_id = revs[1].id)) == 1
        # test_edit_with_inline_models_and_json_response
        cl = create(ST.RevisableCluster; text = "With children")
        r = post(c, sn_url(ST.RevisableCluster, "edit", cl),
                 Dict("text" => "Edited with one child", "children-TOTAL_FORMS" => "1", "children-INITIAL_FORMS" => "0",
                      "children-MIN_NUM_FORMS" => "0", "children-MAX_NUM_FORMS" => "1000", "children-0-id" => "", "children-0-text" => "Child 1");
                 headers = SN_JSON)
        @test r.status == 200
        child = only(collect(objects(ST.RevisableClusterChild)))
        @test child.text == "Child 1" && sn_reload(cl).text == "Edited with one child"
        @test sn_json(r)["field_updates"] == Dict("children-INITIAL_FORMS" => "1", "children-0-id" => string(child.pk))
        # (test_get_hydrate_create_view, test_save_outdated_revision*, test_overwrite_*: in cms_autosave.jl)
    end
end

@testset "TestEditDraftStateSnippet" begin
    sn_block() do
        c, u = sn_login()
        snippet = create(ST.DraftStateCustomPrimaryKeyModel; custom_id = "custom/1", text = "Draft-enabled Foo", live = false)
        edit = sn_url(ST.DraftStateCustomPrimaryKeyModel, "edit", snippet)
        list = sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:list")
        revs() = collect(order_by(object_revisions(snippet), "pk"))
        # test_get
        save_revision!(snippet)
        r = get(c, edit)
        @test r.status == 200 && "cms/admin/snippets/edit.html" in r.templates
        @test occursin("Save draft", sn_html(r)) && occursin("name=\"action-publish\"", sn_html(r))
        @test !occursin("Unpublish", sn_html(r))
        delete!(object_revisions(snippet))
        snippet = sn_reload(snippet)
        # test_save_draft
        r = post(c, edit, Dict("text" => "Draft-enabled Bar"))
        s = sn_reload(snippet)
        @test sn_redirects(r, edit)
        @test s.text == "Draft-enabled Bar" && s.live == false && s.has_unpublished_changes == true
        @test s.first_published_at === nothing && s.last_published_at === nothing && s.live_revision_id === nothing
        @test length(revs()) == 1 && s.latest_revision_id == revs()[1].id && revs()[1].content["text"] == "Draft-enabled Bar"
        log_entry = first(order_by(sn_logs(s; action = "wagtail.edit"), "-timestamp", "-id"))
        @test log_entry.revision_id == s.latest_revision_id && log_entry.label == "Draft-enabled Bar"
        # test_skip_validation_on_save_draft
        r = post(c, edit, Dict("text" => ""))
        s = sn_reload(snippet)
        @test sn_redirects(r, edit) && s.text == "" && length(revs()) == 2 && revs()[end].content["text"] == ""
        log_entry = first(order_by(sn_logs(s; action = "wagtail.edit"), "-timestamp", "-id"))     # (with a fallback label)
        @test log_entry.revision_id == s.latest_revision_id && log_entry.label == "DraftStateCustomPrimaryKeyModel object (custom/1)"
        # test_required_asterisk_on_reshowing_form
        r = post(c, edit, Dict("text" => "", "first_published_at" => "meef"))
        @test r.status == 200 && !occursin("This field is required.", sn_html(r))
        @test occursin(r"<label for=\"id_text\">[^<]* <span class=\"required\">\*</span>", sn_html(r))
        # test_cannot_publish_invalid
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, edit, Dict("text" => "", "action-publish" => "action-publish"))
        end
        @test r.status == 200
        @test occursin("The draft state custom primary key model could not be saved due to errors.", sn_html(r))
        @test sn_reload(snippet).live == false && isempty(calls)
        delete!(object_revisions(snippet))
        # test_publish
        t0 = timezone_now()
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, edit, Dict("text" => "Draft-enabled Bar, Published", "action-publish" => "action-publish"))
        end
        t1 = timezone_now()
        s = sn_reload(snippet)
        @test sn_redirects(r, list)
        @test s.text == "Draft-enabled Bar, Published" && s.live == true && s.has_unpublished_changes == false
        @test sn_during(s.first_published_at, t0, t1) && sn_during(s.last_published_at, t0, t1)
        @test s.live_revision_id == s.latest_revision_id && length(revs()) == 1
        @test revs()[1].content["text"] == "Draft-enabled Bar, Published"
        log_entries = filter(objects(ModelLogEntry); content_type_id = get_for_model(ST.DraftStateCustomPrimaryKeyModel).id,
                             action = "wagtail.publish", object_id = string(s.pk))
        @test count(log_entries) == 1 && sn_during(first(log_entries).timestamp, t0, t1)   # (a "wagtail.publish" entry)
        @test length(calls) == 1 && calls[1][1] === ST.DraftStateCustomPrimaryKeyModel && calls[1][2] == s
        # test_get_after_publish
        r = get(c, edit)
        unpublish_url = sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:unpublish"; pk = sn_quote(snippet))
        @test r.status == 200 && occursin("<a href=\"$unpublish_url\">", sn_html(r)) && occursin("Unpublish", sn_html(r))
        @test r.context["object_status"] == "live"
        # test_publish_then_save_draft
        first_pub = s.first_published_at
        r = post(c, edit, Dict("text" => "Draft-enabled Bar, Published and In Draft"))
        s = sn_reload(snippet)
        @test sn_redirects(r, edit)
        @test s.text == "Draft-enabled Bar, Published" && s.live == true && s.has_unpublished_changes == true
        @test s.first_published_at == first_pub && s.live_revision_id == revs()[1].id
        @test length(revs()) == 2 && s.latest_revision_id == revs()[end].id
        @test revs()[end].content["text"] == "Draft-enabled Bar, Published and In Draft"
        # test_get_after_publish_and_save_draft
        r = get(c, edit)
        @test r.context["object_status"] == "live + draft"
        @test occursin("Unpublish", sn_html(r))
        @test occursin("Draft-enabled Bar, Published and In Draft", sn_html(r))            # (the form shows the draft)
        # test_publish_twice / test_save_draft_then_publish
        t0 = timezone_now()
        r = post(c, edit, Dict("text" => "Draft-enabled Bar, Published Twice", "action-publish" => "action-publish"))
        t1 = timezone_now()
        s = sn_reload(snippet)
        @test sn_redirects(r, list)
        @test s.text == "Draft-enabled Bar, Published Twice" && s.live == true && s.has_unpublished_changes == false
        @test s.first_published_at == first_pub && sn_during(s.last_published_at, t0, t1)
        @test s.live_revision_id == revs()[end].id && length(revs()) == 3
        # test_edit_post_scheduled
        fmt_dt(d) = Dates.format(d, "yyyy-mm-dd HH:MM")
        go_live_at, expire_at = timezone_now() + Dates.Day(1), timezone_now() + Dates.Day(2)
        r = post(c, edit, Dict("text" => "Some content", "go_live_at" => fmt_dt(go_live_at), "expire_at" => fmt_dt(expire_at)))
        @test sn_redirects(r, edit)
        s = sn_reload(snippet)
        @test s.go_live_at === nothing                                   # (the live object isn't changed: the draft has the dates)
        @test Dates.Date(latest_revision_as_object(s).go_live_at) == Dates.Date(go_live_at)
        @test !exists(exclude(object_revisions(snippet); approved_go_live_at__isnull = true))
        # test_edit_post_publish_scheduled_published
        r = post(c, edit, Dict("text" => "Some content", "action-publish" => "Publish", "go_live_at" => fmt_dt(go_live_at), "expire_at" => fmt_dt(expire_at)))
        @test sn_redirects(r, list)
        s = sn_reload(snippet)
        @test s.live == true && s.text == "Draft-enabled Bar, Published Twice"          # (still live, the old content)
        @test exists(exclude(object_revisions(snippet); approved_go_live_at__isnull = true))
        @test s.has_unpublished_changes == true
        r = get(c, edit)
        @test r.context["object_status"] == "live + scheduled"
        @test occursin("Scheduled to go live at", sn_html(r))
        # test_edit_scheduled_go_live_before_expiry
        r = post(c, edit, Dict("text" => "Some content", "go_live_at" => fmt_dt(timezone_now() + Dates.Day(2)), "expire_at" => fmt_dt(timezone_now() + Dates.Day(1))))
        @test r.status == 200 && occursin("Go live date/time must be before expiry date/time", sn_html(r))
        # test_edit_scheduled_expire_in_the_past
        r = post(c, edit, Dict("text" => "Some content", "expire_at" => fmt_dt(timezone_now() - Dates.Day(1))))
        @test r.status == 200 && occursin("Expiry date/time must be in the future.", sn_html(r))
        # test_edit_post_publish_now_an_already_scheduled_published
        r = post(c, edit, Dict("text" => "Published now", "action-publish" => "Publish"))
        @test sn_redirects(r, list)
        s = sn_reload(snippet)
        @test s.text == "Published now" && s.live == true && s.has_unpublished_changes == false
        @test !exists(exclude(object_revisions(snippet); approved_go_live_at__isnull = true))   # (the schedule is cancelled)
        # test_first_published_at_editable
        r = post(c, edit, Dict("text" => "Published now", "first_published_at" => "2020-01-01 00:00", "action-publish" => "Publish"))
        @test sn_redirects(r, list)
        @test Dates.Date(sn_reload(snippet).first_published_at) == Dates.Date(2020, 1, 1)
        # test_publish_bad_permissions
        u = sn_demote!(u, (ST.DraftStateCustomPrimaryKeyModel, "change_draftstatecustomprimarykeymodel"))
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, edit, Dict("text" => "Edited without publish", "action-publish" => "action-publish"))
        end
        @test sn_redirects(r, edit) && isempty(calls)
        s = sn_reload(snippet)
        @test s.text == "Published now" && s.has_unpublished_changes == true
        # test_publish_with_publish_permission
        Juango.add!(u.user_permissions, sn_perm(ST.DraftStateCustomPrimaryKeyModel, "publish_draftstatecustomprimarykeymodel"))
        n_published = count(sn_logs(snippet; action = "wagtail.publish"))
        t0 = timezone_now()
        calls = sn_signal_calls(JuangoCMS.published) do
            r = post(c, edit, Dict("text" => "Edited and published", "action-publish" => "action-publish"))
        end
        t1 = timezone_now()
        @test sn_redirects(r, list) && length(calls) == 1 && sn_reload(snippet).text == "Edited and published"
        # (a "wagtail.publish" entry: one more than the tests before made)
        @test count(sn_logs(snippet; action = "wagtail.publish")) == n_published + 1
        @test sn_during(first(order_by(sn_logs(snippet; action = "wagtail.publish"), "-timestamp", "-id")).timestamp, t0, t1)
    end
    sn_block() do
        c, _ = sn_login()
        # test_edit_post_publish_scheduled_unpublished (without Wagtail's markup of the schedule)
        snippet = create(ST.DraftStateCustomPrimaryKeyModel; custom_id = "custom/1", text = "Draft-enabled Foo", live = false)
        # (Wagtail's submittable_timestamp: the local time)
        fmt_dt(d) = Dates.format(d isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(d) : d, "yyyy-mm-dd HH:MM")
        go_live_at, expire_at = timezone_now() + Dates.Day(1), timezone_now() + Dates.Day(2)
        r = post(c, sn_url(ST.DraftStateCustomPrimaryKeyModel, "edit", snippet),
                 Dict("text" => "Some content", "action-publish" => "Publish", "go_live_at" => fmt_dt(go_live_at), "expire_at" => fmt_dt(expire_at)))
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:list"))
        s = sn_reload(snippet)
        @test s.live == false
        @test exists(exclude(object_revisions(s); approved_go_live_at__isnull = true))
        log_entry = first(order_by(filter(get_logs_for_instance(s); action = "wagtail.publish.schedule"), "-timestamp", "-id"))
        @test log_entry !== nothing
        @test log_entry_message(log_entry) ==
              "Draft state custom primary key model scheduled for publishing at $(JuangoCMS.render_timestamp(go_live_at))"
        @test s.has_unpublished_changes == true
        @test JuangoCMS.object_status_string(s) == "scheduled"
    end
    sn_block() do
        c, _ = sn_login()
        # test_use_fallback_for_blank_string_representation
        snippet = create(ST.DraftStateModel; text = "", live = false)
        r = get(c, sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet)))
        @test occursin("Editing draft state model: DraftStateModel object ($(snippet.pk))", sn_html(r))
    end
end

@testset "TestScheduledForPublishLock" begin
    sn_block() do
        c, u = sn_login()
        snippet = create(ST.FullFeaturedSnippet; text = "Some content")
        publish!(save_revision!(snippet))
        snippet = sn_reload(snippet)
        snippet.text = "Some new content"
        snippet.go_live_at = timezone_now() + Dates.Day(1)
        rev = save_revision!(snippet; approved_go_live_at = snippet.go_live_at)
        edit = reverse_url("cmsadmin:some_namespace:edit"; pk = sn_quote(snippet))
        # test_edit_get_scheduled_for_publishing_with_publish_permission
        r = get(c, edit)
        h = sn_html(r)
        @test r.status == 200
        @test occursin("Scheduled to go live at", h)
        @test occursin("Unschedule", h) || occursin(reverse_url("cmsadmin:some_namespace:revisions_unschedule"; pk = sn_quote(snippet), revision_id = string(rev.id)), h)
        @test occursin("locked", lowercase(h))
        # test_edit_post_scheduled_for_publishing
        r = post(c, edit, Dict("text" => "Edited while locked", "country_code" => "UK", "some_number" => "0"))
        @test r.status == 200
        @test occursin("The full-featured snippet could not be saved as it is locked", sn_html(r))
        @test sn_reload(snippet).text == "Some content"
        # test_edit_get_scheduled_for_publishing_without_publish_permission
        u = sn_demote!(u, (ST.FullFeaturedSnippet, "change_fullfeaturedsnippet"))
        r = get(c, edit)
        @test r.status == 200 && occursin("Scheduled to go live at", sn_html(r))
        @test !occursin(reverse_url("cmsadmin:some_namespace:revisions_unschedule"; pk = sn_quote(snippet), revision_id = string(rev.id)), sn_html(r))
    end
end

# --- test_copy_view.py ------------------------------------------------------------------------------------------------------

@testset "TestSnippetCopyView" begin
    sn_block() do
        c, u = sn_login()
        snippet = create(ST.StandardSnippet; text = "Test snippet")
        url = sn_url(ST.StandardSnippet, "copy", snippet)
        home = reverse_url("cmsadmin:home")
        # test_form_is_prefilled
        r = get(c, url)
        @test r.status == 200 && "cms/admin/snippets/create.html" in r.templates
        @test occursin(r"<input[^>]*name=\"text\"[^>]*value=\"Test snippet\"", sn_html(r))
        # test_without_permission
        u = sn_demote!(u)
        @test sn_redirects(get(c, url), home)
        # test_with_only_add_permission
        u = sn_demote!(u, (ST.StandardSnippet, "add_standardsnippet"))
        @test sn_redirects(get(c, url), home)
        # test_with_add_and_change_permission
        Juango.add!(u.user_permissions, sn_perm(ST.StandardSnippet, "change_standardsnippet"))
        r = get(c, url)
        @test r.status == 200 && "cms/admin/snippets/create.html" in r.templates
        # test_with_add_and_view_permission
        Juango.remove!(u.user_permissions, sn_perm(ST.StandardSnippet, "change_standardsnippet"))
        Juango.add!(u.user_permissions, sn_perm(ST.StandardSnippet, "view_standardsnippet"))
        r = get(c, url)
        @test r.status == 200 && "cms/admin/snippets/create.html" in r.templates
        # test_without_add_permission
        Juango.remove!(u.user_permissions, sn_perm(ST.StandardSnippet, "add_standardsnippet"))
        Juango.add!(u.user_permissions, sn_perm(ST.StandardSnippet, "change_standardsnippet"))
        @test sn_redirects(get(c, url), home)
    end
end

# --- test_delete_view.py ----------------------------------------------------------------------------------------------------

@testset "TestSnippetDelete" begin
    sn_block(; fixture = true) do
        c, u = sn_login()
        snippet = get(objects(CT.Advert); pk = 1)
        delete_url = sn_url(CT.Advert, "delete", snippet)
        # test_delete_get
        r = get(c, delete_url)
        @test r.status == 200 && occursin("Yes, delete", sn_html(r)) && occursin(delete_url, sn_html(r))
        @test "cms/admin/generic/confirm_delete.html" in r.templates
        # (test_delete_get_with_i18n_enabled: in cms_translations_snippets.jl)
        # test_usage_link (its rebuild_references_index: the fixture's two advert placements)
        call_command("rebuild_references_index"; stdout = IOBuffer())
        r = get(c, delete_url)
        @test r.status == 200 && "cms/admin/generic/confirm_delete.html" in r.templates
        @test occursin("This advert is referenced 2 times", sn_html(r))
        @test occursin(sn_url(CT.Advert, "usage", snippet) * "?describe_on_delete=1", sn_html(r))
        # test_before_delete_snippet_hook_get
        advert = create(CT.Advert; url = "http://www.example.com/", text = "Test hook")
        hook = (req, instances) -> (@test(req isa Juango.Request); @test(map(string, collect(instances)) == ["Test hook"]); HttpResponse("Overridden!"))
        r = with_hook(() -> get(c, sn_url(CT.Advert, "delete", advert)), "before_delete_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        # test_before_delete_snippet_hook_post
        r = with_hook(() -> post(c, sn_url(CT.Advert, "delete", advert)), "before_delete_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!" && exists(filter(objects(CT.Advert); pk = advert.pk))
        # test_after_delete_snippet_hook
        r = with_hook(() -> post(c, sn_url(CT.Advert, "delete", advert)), "after_delete_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!" && !exists(filter(objects(CT.Advert); pk = advert.pk))
        # test_delete_post
        r = post(c, delete_url)
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_advert:list"))
        @test count(filter(objects(CT.Advert); text = "test_advert")) == 0
    end
    sn_block(; fixture = true) do
        c, u = sn_login()
        snippet = get(objects(CT.Advert); pk = 1)
        delete_url = sn_url(CT.Advert, "delete", snippet)
        ri_capture(() -> create(CT.VariousOnDeleteModel; text = "Undeletable", on_delete_protect = snippet))
        # test_delete_get_with_protected_reference
        r = get(c, delete_url)
        @test r.status == 200
        @test occursin("This advert is referenced 1 time.", sn_html(r))
        @test occursin("One or more references to this advert prevent it from being deleted.", sn_html(r))
        @test occursin(sn_url(CT.Advert, "usage", snippet) * "?describe_on_delete=1", sn_html(r))
        @test !occursin("Yes, delete", sn_html(r)) && !occursin(delete_url, sn_html(r))
        # test_delete_post_with_protected_reference
        r = post(c, delete_url)
        @test sn_redirects(r, sn_rev("home"))
        @test exists(filter(objects(CT.Advert); pk = snippet.pk))
    end
    sn_block(; fixture = true) do
        c, u = sn_login()
        snippet = get(objects(CT.Advert); pk = 1)
        # test_delete_get_with_limited_permissions / test_delete_post_with_limited_permissions
        u = sn_demote!(u)
        @test get(c, sn_url(CT.Advert, "delete", snippet)).status == 302
        @test post(c, sn_url(CT.Advert, "delete", snippet)).status == 302
        @test exists(filter(objects(CT.Advert); pk = 1))
    end
end

# --- test_bulk_actions/test_bulk_delete.py ----------------------------------------------------------------------------------

@testset "TestSnippetDeleteView (bulk)" begin
    sn_block() do
        c, u = sn_login()
        snippets = [create(ST.FullFeaturedSnippet; text = "Title-$i") for i in 1:5]
        base = JuangoCMS.admin_url("wagtail_bulk_action"; app_label = "cmstests", model_name = "fullfeaturedsnippet", action = "delete") * "?"
        get_url(items = snippets) = base * join(("id=$(sn_quote(i))" for i in items), "&")
        # test_simple
        r = get(c, get_url())
        @test r.status == 200 && "cms/admin/snippets/bulk_actions/confirm_bulk_delete.html" in r.templates
        @test r.context["header_icon"] == "cog"
        # Wagtail's sidebar is drawn by JavaScript; JuangoCMS draws its icons into the page, so count past the sidebar
        @test count("icon icon-cog", split(sn_html(r), "</aside>"; limit = 2)[end]) == 1
        # test_get_single_delete
        r = get(c, get_url(snippets[1:1]))
        @test r.status == 200 && occursin("<title>Delete full-featured snippet - Title-1 - JuangoCMS</title>", sn_html(r))
        @test occursin(sn_url(ST.FullFeaturedSnippet, "usage", snippets[1]), sn_html(r))
        @test occursin("This full-featured snippet is referenced 0 times.", sn_html(r))
        # test_delete_with_limited_permissions
        u = sn_demote!(u)
        r = get(c, get_url())
        @test r.status == 200
        @test occursin("<p>You don't have permission to delete these full-featured snippets</p>", replace(sn_html(r), "&#39;" => "'"))
        for s in snippets
            @test occursin("<li>$(s.text)</li>", sn_html(r))
        end
        r = post(c, get_url())
        @test r.status in (302, 403)
        @test all(s -> exists(filter(objects(ST.FullFeaturedSnippet); pk = s.pk)), snippets)
        # test_delete_with_permission
        Juango.add!(u.user_permissions, sn_perm(ST.FullFeaturedSnippet, "delete_fullfeaturedsnippet"))
        r = get(c, get_url())
        @test r.status == 200 && occursin("Yes, delete", sn_html(r))
        # test_bulk_delete
        r = post(c, get_url())
        @test r.status == 302
        @test !any(s -> exists(filter(objects(ST.FullFeaturedSnippet); pk = s.pk)), snippets)
    end
    sn_block() do
        c, _ = sn_login()
        snippets = [create(ST.FullFeaturedSnippet; text = "Title-$i") for i in 1:5]
        base = JuangoCMS.admin_url("wagtail_bulk_action"; app_label = "cmstests", model_name = "fullfeaturedsnippet", action = "delete") * "?"
        url = base * join(("id=$(sn_quote(i))" for i in snippets), "&")
        # test_before_delete_snippet_hook
        hook = (req, instances) -> (@test(sort([i.text for i in instances]) == sort([s.text for s in snippets])); HttpResponse("Overridden!"))
        r = with_hook(() -> post(c, url), "before_delete_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        @test all(s -> exists(filter(objects(ST.FullFeaturedSnippet); pk = s.pk)), snippets)
        # test_after_delete_snippet_hook
        r = with_hook(() -> post(c, url), "after_delete_snippet", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        @test !any(s -> exists(filter(objects(ST.FullFeaturedSnippet); pk = s.pk)), snippets)
    end
end

@testset "TestProtectedBulkDeleteView" begin
    sn_block(; fixture = true) do          # (the dashboard the denied POST goes to needs the pages)
        c, _ = sn_login()
        snippets = [create(CT.Advert; text = "Title-$i") for i in 1:5]
        list = sn_rev("wagtailsnippets_tests_advert:list")
        url = JuangoCMS.admin_url("wagtail_bulk_action"; app_label = "cmstests", model_name = "advert", action = "delete") * "?" *
              Juango.urlencode(vcat(["next" => list], ["id" => string(s.pk) for s in snippets]))
        protected = snippets[1]
        ri_capture(() -> create(CT.VariousOnDeleteModel; text = "Undeletable", on_delete_protect = protected))
        # test_delete_get_with_protected_reference
        r = get(c, url)
        @test r.status == 200
        usage_href = sn_url(CT.Advert, "usage", protected) * "?describe_on_delete=1"
        @test occursin("<a href=\"$usage_href\">This advert is referenced 1 time.</a>", sn_html(r))
        @test occursin("One or more references to this advert prevent it from being deleted.", sn_html(r))
        @test !occursin("Yes, delete", sn_html(r))           # (no submit button in the form)
        @test occursin("<a class=\"button button-secondary\" href=\"$list\">Go back</a>", sn_html(r))
        # test_delete_post_with_protected_reference
        r = post(c, url)
        @test sn_redirects(r, sn_rev("home"))
        @test "Sorry, you do not have permission to access this area." in cms_messages(c, r)
        @test exists(filter(objects(CT.Advert); pk = protected.pk))
    end
end
