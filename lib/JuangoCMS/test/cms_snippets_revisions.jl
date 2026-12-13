# Snippets: the chooser's views, unpublishing, reverting to a revision, unscheduling, locking, previews and the history
# (src/admin/viewsets.jl, snippets.jl, src/mixins.jl), with Wagtail's own tests ported:
# wagtail/snippets/tests/test_chooser_views.py, test_unpublish_view.py, test_revert_view.py, test_unschedule_view.py,
# test_locking.py, test_preview.py and test_history_view.py (the history: the audit log's entries, src/admin/history.jl).
# Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where it would be:
# FormState's own tests (in cms_previews.jl: the snippets' preview data is kept the same way), Wagtail's markup (Stimulus controllers, side panels, the
# userbar, versioned static files, its dates' format), the history's results view (JuangoCMS's filters reload the page),
# and locales (in cms_translations_snippets.jl).
# julia --project=test lib/JuangoCMS/test/cms_snippets_revisions.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

"The latest ModelLogEntry with these fields (Wagtail's `ModelLogEntry.objects.filter(...).first()`: the latest first)."
sn_first_log(; kw...) = first(order_by(filter(objects(ModelLogEntry); kw...), "-timestamp", "-id"))

# --- test_chooser_views.py --------------------------------------------------------------------------------------------------

@testset "TestSnippetChoose" begin
    sn_block(; fixture = true) do
        c, _ = sn_login()
        choose = sn_rev("wagtailsnippetchoosers_tests_advert:choose")
        # test_simple
        r = get(c, choose)
        @test r.status == 200 && "cms/admin/generic/chooser/chooser.html" in r.templates
        @test sn_json(r)["step"] == "choose"
        # test_no_results
        delete!(objects(CT.Advert))
        @test occursin("href=\"/admin/snippets/cmstests/advert/add/\"", sn_json(get(c, choose))["html"])
        # test_ordering
        for i in 10:-1:1
            create(CT.Advert; id = i, text = "advert $i")
        end
        r = get(c, choose)
        @test r.status == 200 && r.context["results"].object_list[1].text == "advert 1"
        # test_simple_pagination
        @test get(c, choose; data = Dict("p" => "1")).status == 200
        @test get(c, choose; data = Dict("p" => "9999")).status == 404
        # test_not_searchable
        @test !any(f -> f.name === :q, get(c, choose).context["filter_form"].fields)
        # (test_locale_filter_requires_i18n_enabled, test_filter_by_locale: in cms_translations_snippets.jl)
    end
end

@testset "TestSnippetChooseResults" begin
    sn_block(; fixture = true) do
        c, _ = sn_login()
        url = sn_rev("wagtailsnippetchoosers_tests_advert:choose_results")
        # test_simple
        r = get(c, url)
        @test r.status == 200 && "cms/admin/snippets/chooser/results.html" in r.templates
        # test_no_results
        delete!(objects(CT.Advert))
        @test occursin("href=\"/admin/snippets/cmstests/advert/add/\"", sn_html(get(c, url)))
    end
end

@testset "TestSnippetChooseStatus" begin
    sn_block() do
        c, _ = sn_login()
        create(ST.DraftStateModel; text = "foo", live = false)
        create(ST.DraftStateModel; text = "bar", live = true)
        live_draft = create(ST.DraftStateModel; text = "baz", live = true)
        save_revision!(live_draft)
        for (view, h) in (("choose", x -> sn_json(x)["html"]), ("choose_results", sn_html))
            # test_choose_view_shows_status_column, test_choose_results_view_shows_status_column
            html = h(get(c, sn_rev("wagtailsnippetchoosers_tests_draftstatemodel:$view")))
            @test occursin("<th>Status</th>", html)
            @test occursin("<span class=\"w-status\">draft</span>", html)
            @test occursin("<span class=\"w-status w-status--primary\">live</span>", html)
            @test occursin("<span class=\"w-status w-status--primary\">live + draft</span>", html)
        end
    end
end

@testset "TestSnippetChooseWithSearchableSnippet" begin
    sn_block() do
        c, _ = sn_login()
        a = create(ST.SearchableSnippet; text = "Hello")
        b = create(ST.SearchableSnippet; text = "World")
        cc = create(ST.SearchableSnippet; text = "Hello World")
        url = sn_rev("wagtailsnippetchoosers_snippetstests_searchablesnippet:choose")
        items(params = Dict()) = collect(get(c, url; data = params).context["results"].object_list)
        # test_simple
        @test all(in(items()), [a, b, cc])
        # test_is_searchable
        @test any(f -> f.name === :q, get(c, url).context["filter_form"].fields)
        # test_search_hello
        it = items(Dict("q" => "Hello"))
        @test a in it && !(b in it) && cc in it
        # test_search_world
        it = items(Dict("q" => "World"))
        @test !(a in it) && b in it && cc in it
        # test_partial_match
        it = items(Dict("q" => "hello wo"))
        @test !(a in it) && !(b in it) && cc in it
    end
end
# (TestSnippetChooseWithNonAutocompleteSearchableSnippet: the search backends' autocomplete warning)

@testset "TestSnippetChosen (and with custom primary keys)" begin
    sn_block(; fixture = true) do
        c, _ = sn_login()
        # TestSnippetChosen: test_choose_a_page, test_choose_a_non_existing_page
        advert = first(collect(objects(CT.Advert)))
        r = get(c, sn_rev("wagtailsnippetchoosers_tests_advert:chosen"; pk = sn_quote(advert)))
        @test sn_json(r)["step"] == "chosen"
        @test sn_json(r)["result"] == Dict("id" => string(advert.pk), "string" => "test_advert", "edit_url" => sn_url(CT.Advert, "edit", advert))
        @test get(c, sn_rev("wagtailsnippetchoosers_tests_advert:chosen"; pk = "999999")).status == 404
        # TestSnippetChooseWithCustomPrimaryKey: test_simple
        r = get(c, sn_rev("wagtailsnippetchoosers_tests_advertwithcustomprimarykey:choose"))
        @test r.context["header_icon"] == "snippet" && r.context["icon"] == "snippet"
        # test_ordering
        delete!(objects(ST.AdvertWithCustomPrimaryKey))
        for i in 10:-1:1
            create(ST.AdvertWithCustomPrimaryKey; advert_id = string(i), text = "advert $i")
        end
        r = get(c, sn_rev("wagtailsnippetchoosers_tests_advertwithcustomprimarykey:choose"))
        @test r.status == 200 && r.context["results"].object_list[1].text == "advert 1"
        # TestSnippetChosenWithCustomPrimaryKey: test_choose_a_page
        o = first(collect(objects(ST.AdvertWithCustomPrimaryKey)))
        @test sn_json(get(c, sn_rev("wagtailsnippetchoosers_tests_advertwithcustomprimarykey:chosen"; pk = sn_quote(o))))["step"] == "chosen"
        # TestSnippetChosenWithCustomUUIDPrimaryKey: test_choose_a_page
        o = first(collect(objects(ST.AdvertWithCustomUUIDPrimaryKey)))
        @test sn_json(get(c, sn_rev("wagtailsnippetchoosers_tests_advertwithcustomuuidprimarykey:chosen"; pk = sn_quote(o))))["step"] == "chosen"
    end
end

# --- test_unpublish_view.py ---------------------------------------------------------------------------------------------------

@testset "TestSnippetUnpublish" begin
    sn_block() do
        c, u = sn_login()
        snippet = create(ST.DraftStateCustomPrimaryKeyModel; custom_id = "custom/1", text = "to be unpublished")
        url = sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:unpublish"; pk = sn_quote(snippet))
        list = sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:list")
        live() = sn_reload(snippet).live
        # test_unpublish_view
        r = get(c, url)
        @test r.status == 200 && "cms/admin/generic/confirm_unpublish.html" in r.templates
        # test_unpublish_view_invalid_pk
        @test get(c, sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:unpublish"; pk = "12345")).status == 404
        # test_before_unpublish
        hook = (req, s) -> (@test(req isa Juango.Request); @test(s.pk == snippet.pk); HttpResponse("Overridden!"))
        r = with_hook(() -> post(c, url), "before_unpublish", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        @test JuangoCMS.object_status_string(sn_reload(snippet)) == "live"
        # test_unpublish_view_post
        calls = sn_signal_calls(JuangoCMS.unpublished) do
            r = post(c, url)
        end
        @test sn_redirects(r, list) && live() == false
        @test length(calls) == 1 && calls[1][1] === ST.DraftStateCustomPrimaryKeyModel && calls[1][2] == snippet
        @test calls[1][2] isa ST.DraftStateCustomPrimaryKeyModel
        # test_after_unpublish_hook
        s = sn_reload(snippet); s.live = true; save!(s)
        r = with_hook(() -> post(c, url), "after_unpublish", hook)
        @test r.status == 200 && sn_html(r) == "Overridden!"
        @test JuangoCMS.object_status_string(sn_reload(snippet)) == "draft"
        s = sn_reload(snippet); s.live = true; save!(s)
        # test_unpublish_view_get_bad_permissions, test_unpublish_view_post_bad_permissions
        u = sn_demote!(u)
        @test get(c, url).status == 302
        calls = sn_signal_calls(JuangoCMS.unpublished) do
            r = post(c, url)
        end
        @test sn_redirects(r, reverse_url("cmsadmin:home")) && live() == true && isempty(calls)
        # test_unpublish_view_post_with_publish_permission
        u = sn_demote!(u, (ST.DraftStateCustomPrimaryKeyModel, "change_draftstatecustomprimarykeymodel"),
                       (ST.DraftStateCustomPrimaryKeyModel, "publish_draftstatecustomprimarykeymodel"))
        calls = sn_signal_calls(JuangoCMS.unpublished) do
            r = post(c, url)
        end
        @test sn_redirects(r, list) && live() == false && length(calls) == 1
    end
end

# --- test_revert_view.py --------------------------------------------------------------------------------------------------------

@testset "TestSnippetRevisions" begin
    sn_block() do
        c, u = sn_login()
        snippet = create(ST.RevisableModel; text = "The original text")
        initial_revision = save_revision!(snippet; user = u)
        snippet.text = "The edited text"
        save!(snippet)
        save_revision!(snippet; user = u)
        revert_url(s, rev) = sn_url(typeof(s), "revisions_revert", s; revision_id = string(rev.id))
        url = revert_url(snippet, initial_revision)
        # test_get_revert_revision (the date as JuangoCMS shows it)
        r = get(c, url)
        @test r.status == 200
        @test count("You are viewing a previous version of this Revisable model from <b>", sn_html(r)) == 1
        @test occursin(r"<textarea name=\"text\"[^>]*>\s*The original text</textarea>", sn_html(r))
        @test count("<form method=\"post\" action=\"$url\"", sn_html(r)) == 1
        @test count("Replace current revision", sn_html(r)) == 1
        # test_get_revert_revision_with_non_revisable_snippet
        a = create(CT.Advert; text = "foo")
        @test get(c, "/admin/snippets/cmstests/advert/history/$(a.pk)/revisions/1/revert/").status == 404
        # test_replace_revision
        text_from_revision = get(c, url).context["form"].initial[:text]
        r = post(c, url, Dict("text" => text_from_revision * " reverted", "revision" => string(initial_revision.id)))
        @test sn_redirects(r, sn_url(ST.RevisableModel, "list"))
        s = sn_reload(snippet)
        @test s.text == "The original text reverted" && count(object_revisions(s)) == 3
        @test first(collect(sn_revisions(s))).content["text"] == "The original text reverted"
        log_entry = sn_first_log(revision_id = s.latest_revision_id)
        @test log_entry !== nothing && log_entry.action == "wagtail.revert"     # (a new "wagtail.revert" entry)
        # test_get_with_limited_permissions, test_replace_with_limited_permissions
        u = sn_demote!(u)
        @test get(c, url).status == 302
        r = post(c, url, Dict("text" => "test text", "revision" => string(initial_revision.id)))
        @test r.status == 302 && sn_reload(snippet).text != "test text" && count(object_revisions(snippet)) == 3
    end
    sn_block() do
        c, u = sn_login()
        revert_url(s, rev) = sn_url(typeof(s), "revisions_revert", s; revision_id = string(rev.id))
        # test_get_with_draft_state_snippet
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo")
        initial_revision = save_revision!(snippet)
        r = get(c, revert_url(snippet, initial_revision))
        @test r.status == 200
        @test occursin(r"<button type=\"submit\" class=\"button\">Replace current draft</button>", sn_html(r))
        @test occursin(r"<button type=\"submit\" class=\"button\" name=\"action-publish\" value=\"action-publish\">Publish this version</button>", sn_html(r))
        @test !occursin(sn_rev("wagtailsnippets_tests_draftstatemodel:unpublish"; pk = sn_quote(snippet)), sn_html(r))
        # test_get_with_previewable_snippet
        p = create(ST.MultiPreviewModesModel; text = "Preview-enabled foo")
        prev = save_revision!(p)
        p.text = "Preview-enabled bar"
        save_revision!(p)
        url = revert_url(p, prev)
        r = get(c, url)
        @test r.status == 200 && count("You are viewing a previous version of this", sn_html(r)) == 1
        @test occursin("Preview-enabled foo", sn_html(r)) && count("Replace current revision", sn_html(r)) == 1
        @test occursin("data-preview-url=\"$(sn_url(ST.MultiPreviewModesModel, "preview_on_edit", p))\"", sn_html(r))
        # test_replace_draft
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo", live = false)
        initial_revision = save_revision!(snippet)
        snippet.text = "Draft-enabled Foo edited"
        save_revision!(snippet)
        url = revert_url(snippet, initial_revision)
        text_from_revision = get(c, url).context["form"].initial[:text]
        r = post(c, url, Dict("text" => text_from_revision * " reverted", "revision" => string(initial_revision.id)))
        @test sn_redirects(r, sn_url(ST.DraftStateModel, "edit", snippet))
        s = sn_reload(snippet)
        @test s.text == "Draft-enabled Foo reverted" && count(object_revisions(s)) == 3
        @test first(collect(sn_revisions(s))).content["text"] == "Draft-enabled Foo reverted"
        log_entry = sn_first_log(revision_id = s.latest_revision_id)
        @test log_entry !== nothing && log_entry.action == "wagtail.revert"
        @test count(filter(objects(ModelLogEntry); content_type_id = get_for_model(ST.DraftStateModel).id, action = "wagtail.publish",
                           object_id = string(s.pk))) == 0                     # (no entries of publishing)
        @test s.live == false && s.has_unpublished_changes == true
        @test s.first_published_at === nothing && s.last_published_at === nothing && s.live_revision_id === nothing
        # test_replace_publish
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo")
        initial_revision = save_revision!(snippet)
        snippet.text = "Draft-enabled Foo edited"
        save_revision!(snippet)
        url = revert_url(snippet, initial_revision)
        text_from_revision = get(c, url).context["form"].initial[:text]
        t0 = timezone_now()
        r = post(c, url, Dict("text" => text_from_revision * " reverted", "revision" => string(initial_revision.id), "action-publish" => "action-publish"))
        t1 = timezone_now()
        @test sn_redirects(r, sn_url(ST.DraftStateModel, "list"))
        s = sn_reload(snippet)
        @test s.text == "Draft-enabled Foo reverted" && count(object_revisions(s)) == 3
        @test first(collect(sn_revisions(s))).content["text"] == "Draft-enabled Foo reverted"
        log_entry = sn_first_log(revision_id = s.latest_revision_id)
        @test log_entry !== nothing && log_entry.action == "wagtail.publish"    # (the latest entry is the publication's)
        @test count(filter(objects(ModelLogEntry); content_type_id = get_for_model(ST.DraftStateModel).id, action = "wagtail.revert",
                           object_id = string(s.pk))) == 1                     # (and one of reverting)
        @test s.live == true && s.has_unpublished_changes == false
        @test sn_during(s.first_published_at, t0, t1) && sn_during(s.last_published_at, t0, t1)
        @test s.live_revision_id == s.latest_revision_id
    end
end

# --- test_unschedule_view.py -----------------------------------------------------------------------------------------------------

@testset "TestSnippetUnschedule" begin
    sn_block() do
        c, u = sn_login()
        snippet = create(ST.DraftStateCustomPrimaryKeyModel; custom_id = "custom/1", text = "Draft-enabled Foo", live = false)
        go_live_at = timezone_now() + Dates.Day(1)
        snippet.text = "I've been edited!"
        snippet.go_live_at = go_live_at
        latest_revision = save_revision!(snippet)
        publish!(latest_revision)
        url = sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:revisions_unschedule"; pk = sn_quote(snippet), revision_id = string(latest_revision.id))
        scheduled() = exists(exclude(object_revisions(snippet); approved_go_live_at__isnull = true))
        @test scheduled()
        # test_get_unschedule_view_bad_permissions, test_post_unschedule_view_bad_permissions
        u = sn_demote!(u, (ST.DraftStateCustomPrimaryKeyModel, "change_draftstatecustomprimarykeymodel"))
        @test sn_redirects(get(c, url), reverse_url("cmsadmin:home"))
        @test sn_redirects(post(c, url), reverse_url("cmsadmin:home")) && scheduled()
        # test_get_unschedule_view_with_publish_permissions
        Juango.add!(u.user_permissions, sn_perm(ST.DraftStateCustomPrimaryKeyModel, "publish_draftstatecustomprimarykeymodel"))
        r = get(c, url)
        @test r.status == 200 && "cms/admin/generic/confirm_unschedule.html" in r.templates
        # test_post_unschedule_view_with_next_url
        edit_url = sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:edit"; pk = sn_quote(snippet))
        @test sn_redirects(post(c, url * "?next=$edit_url"), edit_url)
        @test !scheduled()
        # test_post_unschedule_view_with_publish_permissions
        latest_revision.approved_go_live_at = go_live_at
        save!(latest_revision)
        r = post(c, url)
        @test sn_redirects(r, sn_rev("wagtailsnippets_tests_draftstatecustomprimarykeymodel:history"; pk = sn_quote(snippet)))
        @test get(objects(JuangoCMS.Revision); id = latest_revision.id).approved_go_live_at === nothing && !scheduled()
        log_entry = first(order_by(filter(get_logs_for_instance(sn_reload(snippet)); action = "wagtail.schedule.cancel"), "-timestamp", "-id"))
        @test log_entry !== nothing
        @test log_entry_message(log_entry) ==
              "Draft state custom primary key model unscheduled for publishing at $(JuangoCMS.render_timestamp(go_live_at))"
    end
end

# --- test_locking.py --------------------------------------------------------------------------------------------------------------

"Wagtail's BaseLockingTestCase.lock_snippet."
function sn_lock!(s, user)
    s.locked = true
    s.locked_by = user
    s.locked_at = timezone_now()
    save!(s)
    s
end
"Wagtail's set_permissions: access_admin and the model's permissions by action (`change`, `lock`, `unlock`)."
function sn_lock_perms!(u, @nospecialize(T), actions)
    Juango.clear!(u.user_permissions)                     # (Wagtail's `user_permissions.set`)
    sn_demote!(u, ((T, "$(a)_$(lowercase(string(nameof(T))))") for a in actions)...)
end

for T in (ST.LockableModel, ST.DraftStateModel)       # (TestLocking, TestLockingWithDraftState)
    @testset "TestLocking ($(nameof(T)))" begin
        sn_block() do
            c, u = sn_login()
            snippet = create(T; text = "I'm a lockable snippet!")
            url(name, s = snippet) = sn_url(T, name, s)
            refresh() = (o = sn_reload(snippet); is_draftstate_model(T) ? latest_revision_as_object(o) : o)
            locked_by_me(o) = o.locked == true && o.locked_by_id == u.id && o.locked_at !== nothing
            unlocked(o) = o.locked == false && o.locked_by_id === nothing && o.locked_at === nothing
            # test_lock_get
            @test get(c, url("lock")).status == 405 && unlocked(refresh())
            # test_lock_post
            @test sn_redirects(post(c, url("lock")), url("edit")) && locked_by_me(refresh())
            # test_lock_post_already_locked
            @test sn_redirects(post(c, url("lock")), url("edit")) && locked_by_me(refresh())
            # test_unlock_get
            @test get(c, url("unlock")).status == 405 && locked_by_me(refresh())
            # test_unlock_post
            @test sn_redirects(post(c, url("unlock")), url("edit")) && unlocked(refresh())
            # test_unlock_post_already_unlocked
            @test sn_redirects(post(c, url("unlock")), url("edit")) && unlocked(refresh())
            # test_lock_post_with_good_redirect
            list = sn_url(T, "list")
            @test sn_redirects(post(c, url("lock"), Dict("next" => list)), list) && locked_by_me(refresh())
            # test_unlock_post_with_good_redirect
            @test sn_redirects(post(c, url("unlock"), Dict("next" => list)), list) && unlocked(refresh())
            # test_lock_post_with_bad_redirect
            @test sn_redirects(post(c, url("lock"), Dict("next" => "http://www.google.co.uk")), url("edit")) && locked_by_me(refresh())
            # test_unlock_post_with_bad_redirect
            @test sn_redirects(post(c, url("unlock"), Dict("next" => "http://www.google.co.uk")), url("edit")) && unlocked(refresh())
            # test_lock_post_bad_snippet
            @test post(c, sn_rev("wagtailsnippets_tests_$(lowercase(string(nameof(T)))):lock"; pk = "9999999")).status == 404 && unlocked(refresh())
            # test_unlock_post_bad_snippet
            sn_lock!(sn_reload(snippet), u)
            @test post(c, sn_rev("wagtailsnippets_tests_$(lowercase(string(nameof(T)))):unlock"; pk = "9999999")).status == 404
            @test refresh().locked == true
            s = sn_reload(snippet); s.locked = false; s.locked_by = nothing; s.locked_at = nothing; save!(s)
            # test_lock_post_not_enabled_snippet, test_unlock_post_not_enabled_snippet
            a = create(CT.Advert; text = "I'm a non-lockable snippet!")
            @test_throws Juango.NoReverseMatch sn_url(CT.Advert, "lock", a)
            @test_throws Juango.NoReverseMatch sn_url(CT.Advert, "unlock", a)
            # test_unlock_post_own_snippet_with_bad_permissions (the fixture's Editors can't unlock: change only)
            u = sn_lock_perms!(u, T, ["change"])
            sn_lock!(sn_reload(snippet), u)
            home = reverse_url("cmsadmin:home")
            @test sn_redirects(post(c, url("unlock"), Dict("next" => home)), home) && unlocked(refresh())
            # test_unlock_post_bad_permissions
            sn_lock!(sn_reload(snippet), cms_user("cmstest-other"))
            @test post(c, url("unlock")).status == 302 && refresh().locked == true
            s = sn_reload(snippet); s.locked = false; s.locked_by = nothing; s.locked_at = nothing; save!(s)
            # test_lock_post_bad_permissions
            u = sn_lock_perms!(u, T, String[])
            @test sn_redirects(post(c, url("lock")), home) && unlocked(refresh())
        end
    end
end

for T in (ST.LockableModel, ST.DraftStateModel)       # (TestEditLockedSnippet, TestEditLockedDraftStateSnippet)
    @testset "TestEditLockedSnippet ($(nameof(T)))" begin
        sn_block() do
            c, u = sn_login()
            snippet = create(T; text = "I'm a lockable snippet!")
            name = string(Juango.modelmeta(T).verbose_name)
            edit = sn_url(T, "edit", snippet)
            current_text() = (o = sn_reload(snippet); is_draftstate_model(T) ? latest_revision_as_object(o).text : o.text)
            other = cms_user("cmstest-other")
            # test_edit_post_locked_by_another_user
            sn_lock!(sn_reload(snippet), other)
            r = post(c, edit, Dict("text" => "Edited while locked"))
            @test occursin("The $name could not be saved as it is locked", sn_html(r))
            @test sn_reload(snippet).locked == true && current_text() == "I'm a lockable snippet!"
            # test_edit_post_locked_with_json_response
            r = post(c, edit, Dict("text" => "Edited while locked"); headers = SN_JSON)
            @test r.status == 400
            @test sn_json(r) == Dict("success" => false, "error_code" => "locked", "error_message" => "The $name could not be saved as it is locked")
            @test current_text() == "I'm a lockable snippet!"
            # test_edit_get_locked_by_another_user_has_unlock_permission
            u = sn_lock_perms!(u, T, ["change", "unlock"])
            r = get(c, edit)
            h = sn_html(r)
            @test occursin("<b>'I&#39;m a lockable snippet!' was locked</b> by <b>cmstest-other</b> on", h) ||
                  occursin("<b>'I&#x27;m a lockable snippet!' was locked</b> by <b>cmstest-other</b> on", h)
            @test occursin("action=\"$(sn_url(T, "unlock", snippet))\"", h)            # (an Unlock button)
            @test !occursin(r"<button type=\"submit\" class=\"button\">(Save|Save draft)</button>", h)
            # test_edit_get_locked_by_another_user_no_unlock_permission
            u = sn_lock_perms!(u, T, ["change"])
            h = sn_html(get(c, edit))
            @test occursin("was locked</b> by <b>cmstest-other</b> on", h)
            @test !occursin("action=\"$(sn_url(T, "unlock", snippet))\"", h)
            # test_edit_get_unlocked_no_lock_permission
            s = sn_reload(snippet); s.locked = false; s.locked_by = nothing; s.locked_at = nothing; save!(s)
            h = sn_html(get(c, edit))
            @test !occursin("action=\"$(sn_url(T, "lock", snippet))\"", h) && !occursin("was locked", h)
            # test_edit_get_unlocked_has_lock_permission
            u = sn_lock_perms!(u, T, ["change", "lock"])
            h = sn_html(get(c, edit))
            @test occursin("action=\"$(sn_url(T, "lock", snippet))\"", h)
            # test_edit_get_locked_by_self
            for perms in (["change", "unlock"], ["change"])            # (can unlock even without unlock permission)
                sn_lock!(sn_reload(snippet), u)
                u = sn_lock_perms!(u, T, perms)
                h = sn_html(get(c, edit))
                @test occursin("was locked</b> by <b>you</b> on", h)
                @test occursin(r"<button type=\"submit\" class=\"button\">(Save|Save draft)</button>", h)
                @test occursin("action=\"$(sn_url(T, "unlock", snippet))\"", h)
            end
            # test_edit_post_locked_by_self
            r = post(c, edit, Dict("text" => "Edited while locked"))
            @test r.status == 302 && sn_reload(snippet).locked == true && current_text() == "Edited while locked"
            # test_edit_post_locked_by_self_with_global_lock_enabled
            override_settings(; WAGTAILADMIN_GLOBAL_EDIT_LOCK = true) do
                r = post(c, edit, Dict("text" => "Edited again while locked"))
                @test occursin("The $name could not be saved as it is locked", sn_html(r))
                @test current_text() == "Edited while locked"
            end
        end
    end
end
# (TestWorkflowLock: in cms_workflows.jl, which has the workflows' test setup)

# --- test_preview.py ------------------------------------------------------------------------------------------------------------

@testset "TestPreview" begin
    sn_block() do
        c, u = sn_login()
        meetings = create(CT.EventCategory; name = "Meetings")
        parties = create(CT.EventCategory; name = "Parties")
        holidays = create(CT.EventCategory; name = "Holidays")
        snippet = create(ST.PreviewableModel; text = "A previewable snippet")
        add_url = sn_rev("wagtailsnippets_tests_previewablemodel:preview_on_add")
        edit_url = sn_rev("wagtailsnippets_tests_previewablemodel:preview_on_edit"; pk = sn_quote(snippet))
        post_data = Dict("text" => "An edited previewable snippet", "categories" => [string(parties.id), string(holidays.id)])
        not_available(r) = r.status == 200 && occursin("<title>Preview not available - JuangoCMS</title>", sn_html(r)) &&
                           occursin("<h1 class=\"preview-error__title\">Preview not available</h1>", sn_html(r))
        # test_preview_on_create_with_no_form_data
        @test not_available(get(c, add_url))
        # test_preview_on_create_with_invalid_data
        r = post(c, add_url, Dict("categories" => ["999999"]))
        @test r.status == 200 && sn_json(r) == Dict("is_valid" => false, "is_available" => false)
        @test not_available(get(c, add_url))
        # test_preview_on_create_with_m2m_field
        r = post(c, add_url, post_data)
        @test sn_json(r) == Dict("is_valid" => true, "is_available" => true)
        h = sn_html(get(c, add_url))
        @test occursin("An edited previewable snippet", h) && occursin("<li>Parties</li>", h) && occursin("<li>Holidays</li>", h)
        # test_preview_on_create_with_deferred_required_fields
        r = post(c, add_url, Dict("categories" => [string(holidays.id)]))
        @test sn_json(r) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, add_url)
        h = sn_html(r)
        @test assert_contains(r, "<title>(Default Preview)</title>"; html = true) && assert_contains(r, "<h1></h1>"; html = true)
        @test !occursin("<li>Parties</li>", h) && occursin("<li>Holidays</li>", h)
        # test_preview_on_create_with_uuid_as_pk
        url = sn_rev("wagtailsnippets_tests_advertwithcustomuuidprimarykey:preview_on_add")
        r = post(c, url, Dict("text" => "A new advert", "url" => ""))
        @test sn_json(r) == Dict("is_valid" => true, "is_available" => true)
        @test occursin("<h1>A new advert</h1>", sn_html(get(c, url)))
        # test_preview_on_edit_with_m2m_field
        r = post(c, edit_url, post_data)
        @test sn_json(r) == Dict("is_valid" => true, "is_available" => true)
        h = sn_html(get(c, edit_url))
        @test occursin("An edited previewable snippet", h) && occursin("<li>Parties</li>", h) && occursin("<li>Holidays</li>", h)
        # test_preview_on_edit_with_valid_then_invalid_data
        r = post(c, edit_url, merge(post_data, Dict("categories" => ["999999"])))
        @test sn_json(r) == Dict("is_valid" => false, "is_available" => true)
        h = sn_html(get(c, edit_url))
        @test occursin("An edited previewable snippet", h) && occursin("<li>Parties</li>", h) && occursin("<li>Holidays</li>", h)
        # test_preview_on_edit_with_deferred_required_fields
        r = post(c, edit_url, Dict("categories" => [string(holidays.id)]))
        @test sn_json(r) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, edit_url)
        @test assert_contains(r, "<title>(Default Preview)</title>"; html = true) && assert_contains(r, "<h1></h1>"; html = true)
        @test occursin("<li>Holidays</li>", sn_html(r))
        # test_preview_on_edit_with_multiple_modes
        m = create(ST.MultiPreviewModesModel; text = "Multiple preview modes")
        save_revision!(m)
        murl = sn_rev("wagtailsnippets_tests_multipreviewmodesmodel:preview_on_edit"; pk = sn_quote(m)) * "?mode=alt%231"
        r = post(c, murl, Dict("text" => "Multiple modes with alternate mode"))
        @test sn_json(r) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, murl)
        @test r.status == 200 && "tests/previewable_model_alt.html" in r.templates
        @test occursin("<title>Multiple modes with alternate mode (Alternate Preview)</title>", sn_html(r))
        @test occursin("<h1>Multiple modes with alternate mode</h1>", sn_html(r))
        # (test_preview_on_edit_expiry, test_big_preview_with_signed_cookies, test_preview_on_*_clear_preview_data: FormState, see cms_previews.jl;
        # test_userbar_in_preview: no userbar)
        # test_preview_revision
        rs = create(ST.MultiPreviewModesModel; text = "Revision 1")
        rev1 = save_revision!(rs)
        rs.text = "Revision 2"
        save_revision!(rs)
        r = get(c, sn_url(ST.MultiPreviewModesModel, "revisions_view", rs; revision_id = string(rev1.id)))
        @test r.status == 200 && occursin("Revision 1", sn_html(r)) && !occursin("Revision 2", sn_html(r))
        # test_preview_on_create_without_permissions, test_preview_on_create_get_without_permissions,
        # test_preview_on_edit_without_permissions, test_preview_on_edit_get_without_permissions
        u = sn_demote!(u)
        home = reverse_url("cmsadmin:home")
        @test sn_redirects(post(c, add_url, post_data), home) && sn_redirects(get(c, add_url), home)
        @test sn_redirects(post(c, edit_url, post_data), home) && sn_redirects(get(c, edit_url), home)
    end
end

@testset "TestEnablePreview / TestDisablePreviewWithEmptyModes / TestDisablePreviewWithoutMixin" begin
    sn_block() do
        c, _ = sn_login()
        single = create(ST.PreviewableModel; text = "Single preview mode")
        multiple = create(ST.MultiPreviewModesModel; text = "Multiple preview modes")
        # test_show_preview_panel_on_create_with_single_mode, ..._with_multiple_modes, ..._on_edit_*
        for (T, o) in ((ST.PreviewableModel, single), (ST.MultiPreviewModesModel, multiple))
            @test occursin("data-preview-url=\"$(sn_url(T, "preview_on_add"))\"", sn_html(get(c, sn_url(T, "add"))))
            @test occursin("data-preview-url=\"$(sn_url(T, "preview_on_edit", o))\"", sn_html(get(c, sn_url(T, "edit", o))))
        end
        r = get(c, sn_url(ST.MultiPreviewModesModel, "edit", multiple))
        @test r.context["preview_modes"] == [Dict("name" => "", "label" => "Normal"), Dict("name" => "alt#1", "label" => "Alternate")]
        # TestDisablePreviewWithEmptyModes: test_disable_preview_on_create, test_disable_preview_on_edit
        np = create(ST.NonPreviewableModel; text = "Preview-disabled snippet")
        @test !occursin("data-preview-url", sn_html(get(c, sn_url(ST.NonPreviewableModel, "add"))))
        @test !occursin("data-preview-url", sn_html(get(c, sn_url(ST.NonPreviewableModel, "edit", np))))
        # TestDisablePreviewWithoutMixin (RevisableModel: no preview views)
        rm = create(ST.RevisableModel; text = "Preview-disabled snippet")
        @test !occursin("data-preview-url", sn_html(get(c, sn_url(ST.RevisableModel, "add"))))
        @test !occursin("data-preview-url", sn_html(get(c, sn_url(ST.RevisableModel, "edit", rm))))
        @test_throws Juango.NoReverseMatch sn_url(ST.RevisableModel, "preview_on_add")
        # (test_show_preview_on_revisions_list, test_disable_preview_on_revisions_list: below, in the history)
    end
end

# --- test_history_view.py -----------------------------------------------------------------------------------------------------

"A time of Wagtail's tests' entries (`make_aware(datetime(...))`)."
sn_aware(t) = Juango.settings.USE_TZ ? Juango.make_aware(t) : t
"TestSnippetHistory's setUp: the fixture's Advert with two entries, and a FullFeaturedSnippet with a created and an edited one."
function sn_history_setup(u)
    non_revisable_snippet = get(objects(CT.Advert); pk = 1)
    create(ModelLogEntry; content_type_id = get_for_model(CT.Advert).id, label = "Test Advert", action = "wagtail.create",
           timestamp = sn_aware(DateTime(2021, 9, 30, 10, 1, 0)), object_id = "1")
    create(ModelLogEntry; content_type_id = get_for_model(CT.Advert).id, label = "Test Advert Updated", action = "wagtail.edit",
           timestamp = sn_aware(DateTime(2022, 5, 10, 12, 34, 0)), object_id = "1")
    revisable_snippet = create(ST.FullFeaturedSnippet; text = "Foo")
    initial_revision = save_revision!(revisable_snippet; user = u)
    create(ModelLogEntry; content_type_id = get_for_model(ST.FullFeaturedSnippet).id, label = "Foo", action = "wagtail.create",
           timestamp = sn_aware(DateTime(2022, 5, 10, 20, 22, 0)), object_id = string(revisable_snippet.pk),
           revision_id = initial_revision.id, content_changed = true)
    revisable_snippet.text = "Bar"
    edit_revision = save_revision!(revisable_snippet; user = u, log_action = true)
    (; non_revisable_snippet, revisable_snippet, initial_revision, edit_revision)
end

@testset "TestSnippetHistory" begin
    sn_block(; fixture = true) do
        c, u = sn_login()
        (; non_revisable_snippet, revisable_snippet, initial_revision) = sn_history_setup(u)
        history(s, params = "") = get(c, sn_url(typeof(s), "history", s) * params)
        # test_simple (the time as JuangoCMS shows it: Wagtail's tooltip has "Sept. 30, 2021, 10:01 a.m.")
        r = history(non_revisable_snippet)
        @test r.status == 200
        @test assert_contains(r, "<td>Created</td>"; html = true)
        @test occursin(JuangoCMS.render_timestamp(sn_aware(DateTime(2021, 9, 30, 10, 1, 0))), sn_html(r))

        # test_filters (on both non-revisable and revisable snippets)
        for snippet in (non_revisable_snippet, revisable_snippet)
            r = history(snippet, "?action=wagtail.edit")
            @test r.status == 200
            @test assert_contains(r, "Edited"; count = 1)
            @test !occursin("Created", sn_html(r))
            m = match(r"<div class=\"w-active-filters\"><span class=\"w-pill\"[^>]*><span class=\"w-pill__content\">(.*?)</span> <a class=\"w-pill__remove\"[^>]* data-w-swap-src-value=\"([^\"]*)\"", sn_html(r))
            @test m !== nothing
            @test strip(m[1]) == "Action: Edit"
            url, params = occursin('?', m[2]) ? split(m[2], '?'; limit = 2) : (m[2], "")
            @test url == sn_url(typeof(snippet), "history_results", snippet)
            @test !occursin("action=wagtail.edit", params)
        end

        # test_should_not_show_actions_on_non_revisable_snippet
        r = history(non_revisable_snippet)
        @test !occursin("<a href=\"$(sn_url(CT.Advert, "edit", non_revisable_snippet))\">Edit</a>", sn_html(r))

        # test_should_show_actions_on_revisable_snippet (Wagtail's assertNotContains of "Current draft" never matches its
        # markup, which lays the tag out over lines: its get_status, as JuangoCMS's, shows it on the latest edit of this
        # draft-state snippet; there's no publication, so no "Live version")
        h = sn_html(history(revisable_snippet))
        edit_url = sn_url(ST.FullFeaturedSnippet, "edit", revisable_snippet)
        revert_url = sn_url(ST.FullFeaturedSnippet, "revisions_revert", revisable_snippet; revision_id = string(initial_revision.id))
        @test !occursin("Live version", h)
        @test count("<a href=\"$edit_url\">Edit</a>", h) == 1                       # (the latest revision: Edit)
        @test count("<a href=\"$revert_url\">Review this version</a>", h) == 1      # (any other: Review)

        # test_with_live_and_draft_status
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo, Published")
        publish!(save_revision!(snippet))
        snippet = sn_reload(snippet)
        snippet.text = "Draft-enabled Bar, In Draft"
        save_revision!(snippet; log_action = true)
        r = history(snippet)
        @test assert_contains(r, "<span class=\"status live\">Live version</span>"; count = 1, html = true)
        @test assert_contains(r, "<span class=\"status\">Current draft</span>"; count = 1, html = true)
        @test r.context["breadcrumbs"][end]["sublabel"] == "Draft-enabled Bar, In Draft"   # (the latest draft's title)

        # test_history_group_by_uuid_and_action
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo, Published")
        for _ in 1:3                                                 # (edits without a uuid)
            save_revision!(snippet; user = u, log_action = true)
        end
        context_1 = with_log_context(; user = u) do ctx
            for _ in 1:3                                             # (new revisions sharing the context's uuid)
                save_revision!(snippet; user = u, log_action = true)
            end
            log_action(snippet, "wagtail.publish"; user = u)         # (another action with the same uuid)
            ctx
        end
        revision = nothing
        context_2 = with_log_context(; user = u) do ctx              # (a new revision in a context of its own)
            revision = save_revision!(snippet; user = u, log_action = true)
            ctx
        end
        loop_contexts = Any[]
        for _ in 1:3                                                 # (a context each: several requests)
            with_log_context(; user = u) do loop_context
                push!(loop_contexts, loop_context)
                # (overwriting a revision logs with the last uuid of that user, revision and action, not the context's)
                save_revision!(snippet; overwrite_revision = revision, user = u, log_action = true)
                for _ in 1:2                                         # (another action, logged twice, with the context's)
                    log_action(snippet, "wagtail.reorder"; user = u, revision = revision)
                end
            end
        end
        edit_logs = filter(log_entries_for_instance(ModelLogEntry, snippet); action = "wagtail.edit")
        @test count(edit_logs) == 10
        uuids = values_list(filter(edit_logs; uuid__isnull = false), :uuid; flat = true)
        @test length(Set(uuids)) == 2
        actions = collect(values_list(order_by(log_entries_for_instance(ModelLogEntry, snippet), "timestamp", "id"), :action, :uuid))
        @test [(a, u_) for (a, u_) in actions] ==
              vcat(fill(("wagtail.edit", nothing), 3),                                  # (3 edits without a uuid)
                   fill(("wagtail.edit", context_1.uuid), 3), [("wagtail.publish", context_1.uuid)],
                   [("wagtail.edit", context_2.uuid)],
                   reduce(vcat, [[("wagtail.edit", context_2.uuid), ("wagtail.reorder", loop_contexts[i].uuid),
                                  ("wagtail.reorder", loop_contexts[i].uuid)] for i in 1:3]))
        r = history(snippet)
        @test r.status == 200
        # (each row's first cell: its message and status, Wagtail's text without the dropdowns)
        @test [row["status"] === nothing ? row["message"] : row["message"] * " | " * row["status"] for row in r.context["rows"]] == [
            "Reordered",                    # (two reorders as one, iteration 3)
            "Edited | Current draft",       # (the edits of one revision and user share a uuid, across contexts: the last here)
            "Reordered",                    # (iteration 2)
            "Reordered",                    # (iteration 1)
            "Published | Live version",     # (the publication in the first context)
            "Edited",                       # (the 3 edits of the first context, as one)
            "Edited", "Edited", "Edited"]   # (the 3 edits without a uuid, each)

        # (test_get_with_i18n_enabled: JuangoCMS has no locales)

        # test_num_queries (the same number of queries with many more entries, no N+1: Wagtail's 14 is its own)
        get(c, sn_url(ST.FullFeaturedSnippet, "history", revisable_snippet))           # (warm up the cache)
        n = nq(() -> get(c, sn_url(ST.FullFeaturedSnippet, "history", revisable_snippet)))
        for i in 0:19
            rev = save_revision!(revisable_snippet; user = u, log_action = true)
            i % 5 == 0 && publish!(rev; user = u, log_action = true)
        end
        @test nq(() -> get(c, sn_url(ST.FullFeaturedSnippet, "history", revisable_snippet))) == n
    end
    sn_block() do
        c, u = sn_login()
        # test_show_preview_on_revisions_list (TestEnablePreview)
        m = create(ST.MultiPreviewModesModel; text = "Multiple preview modes")
        rev = save_revision!(m; log_action = true)
        r = get(c, sn_url(ST.MultiPreviewModesModel, "history", m))
        @test assert_contains(r, "Preview")
        @test occursin(sn_url(ST.MultiPreviewModesModel, "revisions_view", m; revision_id = string(rev.id)), sn_html(r))
        # test_disable_preview_on_revisions_list (TestDisablePreviewWithEmptyModes, TestDisablePreviewWithoutMixin)
        for T in (ST.NonPreviewableModel, ST.RevisableModel)
            s = create(T; text = "Preview-disabled snippet")
            rev = save_revision!(s; log_action = true)
            h = sn_html(get(c, sn_url(T, "history", s)))
            @test !occursin("/revisions/$(rev.id)/view/", h)
        end
    end
end
