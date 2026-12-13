# History leftovers (#428), with Wagtail's tests ported: the purge_revisions command (src/revisions.jl:
# wagtail/tests/test_management_commands.py's TestPurgeRevisionsCommand* classes), the history view of every ModelViewSet
# (src/admin/history.jl: wagtail/admin/tests/viewsets/test_model_viewset.py's TestHistoryView and the history parts of
# TestBreadcrumbs), the history results views of pages, viewsets and the site history (Wagtail's partial results views:
# wagtail/admin/tests/test_reports_views.py's TestFilteredLogEntriesView and TestFilteredLogEntriesResultsView).
# Wagtail's test classes are the testsets, their test methods comments; its soup selectors are matched in JuangoCMS's
# markup, which has the same structure where the tests look (each difference commented). Helpers are named hl_.
# julia --project=test lib/JuangoCMS/test/cms_history.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

# --- Wagtail's test models these tests need (wagtail/test/testapp/models.py) -----------------------------------------------

module HlTests
using Juango, JuangoCMS
# (Wagtail's FeatureCompleteToy, the model of its ModelViewSet tests: a plain model, no mixins)
@model struct HlToy
    name = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_hl_toy", verbose_name = "feature complete toy")
end
Base.show(io::IO, t::HlToy) = print(io, t.name)
# (Wagtail's PurgeRevisionsProtectedTestModel: a protected reference to a revision)
@model struct HlProtectedRevisionRef
    revision = ForeignKey(Revision; on_delete = :PROTECT, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_hl_protectedrevisionref")
end
end # module HlTests

const HL_MODELS = Any[HlTests.HlToy, HlTests.HlProtectedRevisionRef]
redirect_stdout(devnull) do
    Juango.sync_models!(HL_MODELS); append!(PORT_MODELS, HL_MODELS)
end
Juango.update_permissions!(HL_MODELS)
# (Wagtail's ToyViewSet, registered as "feature_complete_toy")
const HL_TOY_VIEWSET = JuangoCMS.register_viewset!(JuangoCMS.ModelViewSet(HlTests.HlToy; name = "hl_feature_complete_toy", icon = "media"))
append!(CMS_TEST_USERNAMES, ["hl-no_power", "hl-has_power", "hl-previously_has_power", "hl-to_be_deleted", "hl-the_editor"])

hl_url(view, obj = nothing; kw...) = obj === nothing ? viewset_url(HL_TOY_VIEWSET, view; kw...) : viewset_url(HL_TOY_VIEWSET, view, obj; kw...)
hl_aware(t) = Juango.settings.USE_TZ ? Juango.make_aware(t) : t
"A query string of pairs (a key repeated for several values), as Django's test client builds it."
hl_query(pairs...) = isempty(pairs) ? "" : "?" * join((Juango.urlquote(string(k)) * "=" * Juango.urlquote(string(v)) for (k, v) in pairs), "&")
"The rows of `#listing-results tbody tr`, each its cells' HTML."
function hl_rows(h)
    i = findfirst("<div id=\"listing-results\">", h)
    i === nothing && return nothing
    seg = h[first(i):end]
    tb = match(r"<tbody>(.*?)</tbody>"s, seg)
    tb === nothing ? Vector{Vector{String}}() :
        [[c.captures[1] for c in eachmatch(r"<td[^>]*>(.*?)</td>"s, r.captures[1])] for r in eachmatch(r"<tr>(.*?)</tr>"s, tb.captures[1])]
end
"An element's text: its tags left out, entities unescaped, stripped."
hl_text(s) = strip(Juango.html_unescape(replace(s, r"<[^>]*>" => "")))
"The values of the inputs named `name` of type checkbox."
hl_checkboxes(h, name) = Set(m.captures[1] for m in eachmatch(Regex("<input type=\"checkbox\" name=\"$name\" value=\"([^\"]*)\""), h))
"The `#listing-results` element's HTML, or nothing."
function hl_results(h)
    i = findfirst("<div id=\"listing-results\">", h)
    i === nothing && return nothing
    k = findnext("\n</div>", h, last(i))     # (the listing's closing tag, on a line of its own)
    h[first(i):last(k)]
end

# --- wagtail/tests/test_management_commands.py ----------------------------------------------------------------------------

"Wagtail's TestPurgeRevisionsCommandForPages (and its subclasses): `get_object`, the command's `base_options`, and whether this
object's revisions are purged with them (`purged`: false where Wagtail's assertRevisionNotExists asserts that it exists)."
function hl_purge_tests(get_object, base_options, purged::Bool)
    hl_exists(r) = exists(filter(objects(Revision); id = r.id))
    hl_not_exists(r) = purged ? !hl_exists(r) : hl_exists(r)
    run_command(; kw...) = call_command("purge_revisions"; stdout = IOBuffer(), base_options..., kw...)
    cms_block() do
        # test_latest_revision_not_purged
        obj = get_object()
        revision_1 = save_revision!(obj)
        revision_2 = save_revision!(obj)
        run_command()
        @test hl_not_exists(revision_1)
        @test hl_exists(revision_2)
    end
    cms_block() do
        # test_revisions_in_moderation_or_workflow_not_purged
        obj = get_object()
        workflow = create(Workflow; name = "test_workflow")
        task_1 = create(CMSTask; name = "test_task_1")
        user = first(order_by(objects(Juango.User), "id"))
        create(WorkflowTask; workflow = workflow, task = task_1, sort_order = 1)
        revision = save_revision!(obj)
        start_workflow!(workflow, obj, user)
        # (a new revision, so the workflow's isn't the latest)
        save_revision!(obj)
        run_command()
        @test hl_exists(revision)
        # (with workflows disabled afterwards, it's deleted)
        override_settings(; WAGTAIL_WORKFLOW_ENABLED = false) do
            run_command()
            @test hl_not_exists(revision)
        end
    end
    cms_block() do
        # test_revisions_with_approve_go_live_not_purged
        obj = get_object()
        revision = save_revision!(obj; approved_go_live_at = timezone_now() + Day(1))
        save_revision!(obj)
        run_command()
        @test hl_exists(revision)
    end
    cms_block() do
        # test_purge_revisions_with_date_cutoff
        obj = get_object()
        old_revision = save_revision!(obj)
        save_revision!(obj)
        run_command(; days = 30)
        @test hl_exists(old_revision)          # (younger than 30 days)
        old_revision.created_at = timezone_now() - Day(31)
        save!(old_revision)
        run_command(; days = 30)
        @test hl_not_exists(old_revision)      # (older now)
    end
    cms_block() do
        # test_purge_revisions_protected_error
        obj = get_object()
        revision_old = save_revision!(obj)
        create(HlTests.HlProtectedRevisionRef; revision = revision_old)
        revision_purged = save_revision!(obj)
        save_revision!(obj)
        run_command()
        @test hl_exists(revision_old)          # (protected)
        @test hl_not_exists(revision_purged)
    end
end
"Wagtail's TestPurgeRevisionsCommandForPages.get_object: a draft SimplePage under the home page."
function hl_purge_page()
    root_page = get(objects(Page); id = 2)
    page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = false))
    get(objects(CT.SimplePage); id = page.id)
end
"TestPurgeRevisionsCommandForSnippets.get_object."
hl_purge_snippet() = create(ST.FullFeaturedSnippet; text = "Hello world!")

@testset "TestPurgeRevisionsCommandForPages" begin
    hl_purge_tests(hl_purge_page, (;), true)
end
@testset "TestPurgeRevisionsCommandForSnippets" begin
    hl_purge_tests(hl_purge_snippet, (;), true)
end
@testset "TestPurgeRevisionsCommandForPagesWithPagesOnly" begin
    hl_purge_tests(hl_purge_page, (; pages = true), true)
end
@testset "TestPurgeRevisionsCommandForPagesWithNonPagesOnly" begin
    hl_purge_tests(hl_purge_page, (; non_pages = true), false)       # (page revisions stay with --non-pages)
end
@testset "TestPurgeRevisionsCommandForSnippetsWithNonPagesOnly" begin
    hl_purge_tests(hl_purge_snippet, (; non_pages = true), true)
end
@testset "TestPurgeRevisionsCommandForSnippetsWithPagesOnly" begin
    hl_purge_tests(hl_purge_snippet, (; pages = true), false)        # (snippet revisions stay with --pages)
end
@testset "purge_revisions output" begin
    cms_block() do
        out = IOBuffer()
        call_command("purge_revisions"; stdout = out)
        @test strip(String(take!(out))) == "No revisions deleted"
        obj = hl_purge_snippet()
        save_revision!(obj); save_revision!(obj)
        call_command("purge_revisions"; stdout = out)
        @test split(strip(String(take!(out))), "\n") == ["Successfully deleted 1 revisions",
                                                         "Ignored 0 revisions because one or more protected relations exist that prevent deletion."]
    end
end

# --- wagtail/admin/tests/viewsets/test_model_viewset.py ---------------------------------------------------------------------

"TestHistoryView's setUpTestData: the user (logged in), the toy and its two entries."
function hl_history_setup()
    c = Client()
    user = cms_login(c)
    object = create(HlTests.HlToy; name = "Buzz")
    url = hl_url("history", object)
    ct = get_for_model(HlTests.HlToy)
    timestamp_1, timestamp_2 = hl_aware(DateTime(2021, 9, 30, 10, 1, 0)), hl_aware(DateTime(2022, 5, 10, 12, 34, 0))
    create(ModelLogEntry; content_type_id = ct.id, label = "Test Buzz", action = "wagtail.create", user_id = user.pk, timestamp = timestamp_1,
           object_id = string(object.pk))
    create(ModelLogEntry; content_type_id = ct.id, label = "Test Buzz Updated", action = "wagtail.edit", user_id = user.pk, timestamp = timestamp_2,
           object_id = string(object.pk))
    (; c, user, object, url, timestamp_1, timestamp_2)
end

@testset "TestHistoryView" begin
    cms_block() do
        (; c, user, object, url, timestamp_1, timestamp_2) = hl_history_setup()
        # test_simple
        expected = (("Edited", JuangoCMS.user_display_name(user), Juango.format_date(Juango.localtime(timestamp_2), "c")),
                    ("Created", JuangoCMS.user_display_name(user), Juango.format_date(Juango.localtime(timestamp_1), "c")))
        r = get(c, url)
        @test r.status == 200
        rows = hl_rows(text(r))
        @test length(rows) == 2
        for (row, exp) in zip(rows, expected)
            @test length(row) == 3
            @test hl_text(row[1]) == exp[1]
            @test hl_text(row[2]) == exp[2]
            m = match(r"<time datetime=\"([^\"]*)\"", row[3])
            @test m !== nothing && m.captures[1] == exp[3]
        end
        # (the history view isn't searchable)
        @test !occursin("id=\"id_q\"", text(r))
        @test !haskey(r.context, "search_form") || isempty(r.context["search_form"])

        # test_action_filter (only the created and edited options; no heading when not filtering)
        h = text(r)
        @test hl_checkboxes(h, "action") == Set(["wagtail.create", "wagtail.edit"])
        @test !occursin("<h2 role=\"alert\"", h)
        h = text(get(c, url * hl_query("action" => "wagtail.edit")))
        rows = hl_rows(h)
        @test length(rows) == 1 && hl_text(rows[1][1]) == "Edited"
        h = text(get(c, url * hl_query("action" => "wagtail.create")))
        rows = hl_rows(h)
        m = match(r"<h2 role=\"alert\"[^>]*>(.*?)</h2>"s, h)
        @test m !== nothing && strip(m.captures[1]) == "There is 1 match"
        @test length(rows) == 1 && hl_text(rows[1][1]) == "Created"
        r = get(c, url * hl_query("action" => "wagtail.create", "action" => "wagtail.edit"))
        @test r.status == 200 && length(r.context["object_list"]) == 2

        # test_user_filter
        cms_user("hl-no_power")                                   # (no permissions on the model)
        has_power = cms_user("hl-has_power"; superuser = true)    # (permissions, but entries of another object only)
        other_obj = create(HlTests.HlToy; name = "Woody")
        log_action(other_obj, "wagtail.create"; content_changed = true, user = has_power)
        previously_has_power = cms_user("hl-previously_has_power")   # (no permissions, but entries of the object)
        log_action(object, "wagtail.edit"; content_changed = true, user = previously_has_power)
        r = get(c, url)
        @test r.status == 200
        @test hl_checkboxes(text(r), "user") == Set([string(user.pk), string(previously_has_power.pk)])
        @test length(get(c, url * hl_query("user" => user.pk)).context["object_list"]) == 2
        @test length(get(c, url * hl_query("user" => previously_has_power.pk)).context["object_list"]) == 1
        @test length(get(c, url * hl_query("user" => user.pk, "user" => previously_has_power.pk)).context["object_list"]) == 3

        # test_filtered_no_results
        r = get(c, url * hl_query("timestamp_to" => "2020-01-01"))
        @test r.status == 200
        res = hl_results(text(r))
        @test res !== nothing
        @test !occursin("<table", res)
        m = match(r"<p>(.*?)</p>"s, res)
        @test m !== nothing && strip(m.captures[1]) == "No log entries match your query."

        # test_edit_view_links_to_history_view
        @test occursin("<a href=\"$url\">", text(get(c, hl_url("edit", object))))

        # test_deleted_user
        to_be_deleted = cms_user("hl-to_be_deleted")
        user_id = to_be_deleted.pk
        log_action(object, "wagtail.edit"; content_changed = true, user = to_be_deleted)
        Juango.delete!(to_be_deleted)
        @test occursin("user $user_id (deleted)", text(get(c, url)))

        # test_empty (the action and user filters hidden, having no choices; the dates always there)
        delete!(objects(ModelLogEntry))
        r = get(c, url)
        @test r.status == 200
        res = hl_results(text(r))
        @test res !== nothing && !occursin("<table", res)
        @test hl_text(res) == "There are no log entries to display."
        @test !occursin("name=\"action\"", text(r)) && !occursin("name=\"user\"", text(r))
        @test occursin("name=\"timestamp_to\"", text(r)) && occursin("name=\"timestamp_from\"", text(r))
    end
end

@testset "TestBreadcrumbs (history)" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        object = create(HlTests.HlToy; name = "Buzz")
        # test_history_view
        r = get(c, hl_url("history", object))
        crumbs = r.context["breadcrumbs"]
        @test [(b["url"], b["title"]) for b in crumbs] == [(hl_url("index"), "Feature complete toys"), (hl_url("edit", object), "Buzz"), ("", "History")]
        @test crumbs[end]["sublabel"] == "Buzz"
        # test_history_view_pagination
        for i in 1:25
            log_action(object, "wagtail.edit"; user = user)
        end
        h = text(get(c, hl_url("history", object)))
        @test occursin("Page 1 of 2", h)
        @test occursin("<a href=\"$(hl_url("history", object))?p=2\">", h)
        # (the results view: its pagination links to the history itself, and it has the listing alone)
        r = get(c, hl_url("history_results", object))
        @test r.status == 200
        @test occursin("<a href=\"$(hl_url("history", object))?p=2\">", text(r))
        @test !occursin("<html", text(r)) && startswith(strip(text(r)), "<div id=\"listing-results\">")
    end
end

# --- wagtail/admin/tests/test_reports_views.py --------------------------------------------------------------------------------

"TestFilteredLogEntriesView's setUp: the superuser, an editor with change permission on the home page, and the entries."
function hl_site_history_setup()
    c = Client()
    user = cms_login(c)
    home_page = get(objects(Page); url_path = "/home/")
    custom_model = get(objects(CT.Advert); pk = 1)
    editor = cms_user("hl-the_editor")
    editors = create(Juango.Group; name = "cmstest Editors")
    Juango.add!(editors.permissions, get(objects(Juango.Permission); codename = "access_admin"))
    grant_page_permission!(editors, home_page, "change")
    Juango.add!(editor.groups, editors)
    # (Wagtail freezes the time at noon, Tokyo time: noon today here, in the current time zone)
    today = hl_aware(DateTime(Date(Juango.settings.USE_TZ ? Juango.TimeZones.DateTime(Juango.localtime(timezone_now())) : timezone_now())) + Hour(12))
    L = (instance, action; kw...) -> log_action(instance, action; kw...)
    create_log = L(home_page, "wagtail.create"; timestamp = today - Day(4), user = user)
    edit_log_1 = L(home_page, "wagtail.edit"; timestamp = today - Day(3))
    edit_log_2 = L(home_page, "wagtail.edit"; timestamp = today - Day(2), user = editor)
    edit_log_3 = L(home_page, "wagtail.edit"; timestamp = today - Day(1), title = "The FINAL cut")
    comment(t) = Dict("comment" => Dict("contentpath" => "title", "text" => t))
    create_comment_log = L(home_page, "wagtail.comments.create"; data = comment("Foo"))
    edit_comment_log = L(home_page, "wagtail.comments.edit"; data = comment("Edited"))
    create_reply_log = L(home_page, "wagtail.comments.create_reply"; data = comment("Foo"))
    create_custom_log = L(custom_model, "wagtail.create"; timestamp = today - Day(3))
    edit_custom_log = L(custom_model, "wagtail.edit"; timestamp = today - Day(2), title = "the final CUT")
    (; c, user, editor, today, create_log, edit_log_1, edit_log_2, edit_log_3, create_comment_log, edit_comment_log, create_reply_log,
     create_custom_log, edit_custom_log)
end
hl_entry_keys(es) = Set((typeof(e), e.id) for e in es)

"TestFilteredLogEntriesView (`results_only`: TestFilteredLogEntriesResultsView, the results view with Wagtail's `_w_filter_fragment`)."
function hl_filtered_log_entries_tests(results_only::Bool)
    url_name = results_only ? "site_history_results" : "site_history"
    hl_get(c, pairs...) = get(c, reverse_url("cmsadmin:" * url_name) * hl_query(pairs..., (results_only ? ("_w_filter_fragment" => "true",) : ())...))
    function assert_log_entries(r, expected)
        @test hl_entry_keys(r.context["object_list"]) == hl_entry_keys(expected)
    end
    # (the filters' drilldown: teleported from the results view)
    function assert_filter_actions(r, expected)
        h = text(r)
        i = findfirst(results_only ? "data-w-teleport-target-value=\"#filters-drilldown\"" : "<div id=\"filters-drilldown\" class=\"w-drilldown\">", h)
        @test i !== nothing
        seg = h[first(i):first(findnext("</form>", h, last(i)))]
        @test hl_checkboxes(seg, "action") == Set(expected)
    end
    function assert_active_filter(r, name, value)
        h = text(r)
        # (the export buttons, with the filtered URL: in the header, teleported there from the results view)
        i = findfirst(results_only ? "data-w-teleport-target-value=\"#w-slim-header-buttons\"" : "<div id=\"w-slim-header-buttons\">", h)
        @test i !== nothing
        seg = h[first(i):first(findnext("</div>", h, last(i)))]
        links = [Juango.html_unescape(m.captures[1]) for m in eachmatch(r"data-w-action-url-value=\"([^\"]*)\"", seg)]
        filtered_url = reverse_url("cmsadmin:" * url_name) * "?$name=$value" * (results_only ? "&_w_filter_fragment=true" : "")
        @test links == [filtered_url * "&export=xlsx", filtered_url * "&export=csv"]
        # (the active filter's pill, its remove link without the filter)
        m = match(r"<div class=\"w-active-filters\">.*?<span class=\"w-pill__content\">.*?</span>.*?data-w-swap-src-value=\"([^\"]*)\" data-w-swap-reflect-value=\"true\""s, h)
        @test m !== nothing && !occursin(name, m.captures[1])
    end
    assert_active_filter_not_rendered(r) = @test !occursin("w-active-filters", text(r))
    function assert_page_title(r, title)
        m = match(r"<title>(.*?)</title>"s, text(r))
        results_only ? (@test m === nothing) : (@test m !== nothing && strip(m.captures[1]) == title)
    end
    cms_block() do
        s = hl_site_history_setup()
        c = s.c
        # test_unfiltered
        r = hl_get(c)
        @test r.status == 200
        if results_only
            @test !occursin("class=\"breadcrumbs\"", text(r))     # (Wagtail's assertBreadcrumbsNotRendered)
        else
            @test [(b["url"], b["title"]) for b in r.context["breadcrumbs"]] == [("", "Site history")]
        end
        all_page = [s.create_log, s.edit_log_1, s.edit_log_2, s.edit_log_3, s.create_comment_log, s.edit_comment_log, s.create_reply_log]
        assert_log_entries(r, vcat(all_page, [s.create_custom_log, s.edit_custom_log]))
        all_actions = ["wagtail.create", "wagtail.edit", "wagtail.comments.create", "wagtail.comments.edit", "wagtail.comments.create_reply"]
        assert_filter_actions(r, all_actions)
        assert_active_filter_not_rendered(r)
        assert_page_title(r, "Site history - JuangoCMS")      # (Wagtail's "Site history - Wagtail")
        # (the editor doesn't see the Advert's entries)
        force_login!(c, reload_user(s.editor))
        r = hl_get(c)
        @test r.status == 200
        assert_log_entries(r, all_page)
        assert_filter_actions(r, all_actions)
        assert_active_filter_not_rendered(r)

        # test_filter_by_action
        force_login!(c, s.user)
        r = hl_get(c, "action" => "wagtail.edit")
        @test r.status == 200
        assert_log_entries(r, [s.edit_log_1, s.edit_log_2, s.edit_log_3, s.edit_custom_log])
        force_login!(c, reload_user(s.editor))
        r = hl_get(c, "action" => "wagtail.edit")
        assert_log_entries(r, [s.edit_log_1, s.edit_log_2, s.edit_log_3])
        assert_active_filter(r, "action", "wagtail.edit")

        # test_filter_by_action_multiple
        force_login!(c, s.user)
        r = hl_get(c, "action" => "wagtail.edit", "action" => "wagtail.create")
        assert_log_entries(r, [s.create_log, s.create_custom_log, s.edit_log_1, s.edit_log_2, s.edit_log_3, s.edit_custom_log])
        force_login!(c, reload_user(s.editor))
        r = hl_get(c, "action" => "wagtail.edit", "action" => "wagtail.create")
        assert_log_entries(r, [s.create_log, s.edit_log_1, s.edit_log_2, s.edit_log_3])

        # test_filter_by_timestamp
        force_login!(c, s.user)
        today = Date(Juango.settings.USE_TZ ? Juango.TimeZones.DateTime(Juango.localtime(s.today)) : s.today)
        r = hl_get(c, "timestamp_from" => today - Day(3))
        assert_log_entries(r, [s.edit_log_1, s.edit_log_2, s.edit_log_3, s.create_comment_log, s.edit_comment_log, s.create_reply_log,
                               s.create_custom_log, s.edit_custom_log])
        r = hl_get(c, "timestamp_to" => today - Day(2))
        assert_log_entries(r, [s.create_log, s.edit_log_1, s.edit_log_2, s.create_custom_log, s.edit_custom_log])
        r = hl_get(c, "timestamp_from" => today - Day(3), "timestamp_to" => today - Day(2))
        assert_log_entries(r, [s.edit_log_1, s.edit_log_2, s.create_custom_log, s.edit_custom_log])

        # test_filter_by_user
        assert_log_entries(hl_get(c, "user" => s.editor.pk), [s.edit_log_2])
        assert_log_entries(hl_get(c, "user" => s.user.pk, "user" => s.editor.pk), [s.create_log, s.edit_log_2])

        # test_filter_by_label
        assert_log_entries(hl_get(c, "label" => "final cut"), [s.edit_log_3, s.edit_custom_log])

        # test_filter_by_object_type
        assert_log_entries(hl_get(c, "object_type" => get_for_model(Page).pk), all_page)
        assert_log_entries(hl_get(c, "object_type" => get_for_model(CT.Advert).pk), [s.create_custom_log, s.edit_custom_log])

        # test_is_commenting_action
        not_commenting = [s.create_log, s.edit_log_1, s.edit_log_2, s.edit_log_3, s.create_custom_log, s.edit_custom_log]
        commenting = [s.create_comment_log, s.edit_comment_log, s.create_reply_log]
        r = hl_get(c, "is_commenting_action" => "false")
        assert_log_entries(r, not_commenting)
        assert_active_filter(r, "is_commenting_action", "false")
        r = hl_get(c, "is_commenting_action" => "true")
        assert_log_entries(r, commenting)
        assert_active_filter(r, "is_commenting_action", "true")
        force_login!(c, reload_user(s.editor))
        r = hl_get(c, "is_commenting_action" => "false")
        assert_log_entries(r, not_commenting[1:4])
        assert_active_filter(r, "is_commenting_action", "false")
        r = hl_get(c, "is_commenting_action" => "true")
        assert_log_entries(r, commenting)
        assert_active_filter(r, "is_commenting_action", "true")

        # test_log_entry_with_stale_content_type
        force_login!(c, s.user)
        stale_content_type = create(Juango.ContentType; app_label = "fake_app", model = "deleted model")
        create(ModelLogEntry; object_id = "123", content_type_id = stale_content_type.id,
               label = "This instance's model was deleted, but its content type was not", action = "wagtail.create", timestamp = timezone_now())
        @test occursin("Deleted model", text(hl_get(c)))
        # test_log_entry_with_null_content_type
        create(ModelLogEntry; object_id = "123", content_type_id = nothing,
               label = "This instance's model was deleted, and so was its content type", action = "wagtail.create", timestamp = timezone_now())
        @test occursin("Unknown content type", text(hl_get(c)))
        delete!(filter(objects(Juango.ContentType); app_label = "fake_app"))
        # (test_decorated_queryset: mocks the view's decorate_paginated_queryset; JuangoCMS reads the instances of the page's
        # entries only, in site_history_entries, which has no hook to mock)
    end
end

@testset "TestFilteredLogEntriesView" begin
    hl_filtered_log_entries_tests(false)
end
@testset "TestFilteredLogEntriesResultsView" begin
    hl_filtered_log_entries_tests(true)
end

# --- the page history's results view (Wagtail's wagtailadmin_pages:history_results) -----------------------------------------

@testset "page history results" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        home = get(objects(Page); url_path = "/home/")
        log_action(home, "wagtail.edit"; user = user)
        log_action(home, "wagtail.lock"; user = user)
        url = reverse_url("cmsadmin:history"; page_id = home.id)
        results_url = reverse_url("cmsadmin:history_results"; page_id = home.id)
        @test results_url == url * "results/"
        r = get(c, url * "?action=wagtail.edit")
        m = match(r"<span class=\"w-pill__content\">(.*?)</span>.*?data-w-swap-src-value=\"([^\"]*)\""s, text(r))
        @test m !== nothing && strip(m.captures[1]) == "Action: Edit"
        @test split(Juango.html_unescape(m.captures[2]), '?')[1] == results_url && !occursin("action=wagtail.edit", m.captures[2])
        r = get(c, results_url * "?action=wagtail.edit")
        @test r.status == 200
        @test startswith(strip(text(r)), "<div id=\"listing-results\">") && !occursin("<html", text(r))
        rows = hl_rows(text(r))
        @test length(rows) == 1 && startswith(hl_text(rows[1][1]), "Draft saved")      # (a page's wagtail.edit)
        # (the results view needs the history's permission)
        c2 = Client(); force_login!(c2, fixture_user("admin_only_user"))
        @test get(c2, results_url).status in (302, 403)
    end
end
