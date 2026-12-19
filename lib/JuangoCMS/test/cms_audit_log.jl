# The audit log (src/audit_log.jl: Wagtail's ModelLogEntry, PageLogEntry, wagtail.log_actions), with Wagtail's own tests
# ported: wagtail/tests/test_audit_log.py. Wagtail's test classes are the testsets, their test methods comments. Left out,
# each noted where it would be: freezegun (JuangoCMS has no freeze_time: a time is checked to fall in the call), the
# workflow actions' entries (in cms_workflows.jl, with workflows), and Wagtail's test SimplePage's admin title (it adds
# " (simple page)"; cms_setup's SimplePage keeps the title).
# julia --project=test lib/JuangoCMS/test/cms_audit_log.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

"The time now, and whether `t` falls between `t0` and now (Wagtail's freeze_time; databases round to the second)."
al_log_within(t, t0) = t !== nothing && t0 - Dates.Second(1) <= t <= timezone_now() + Dates.Second(1)
"The actions of a queryset of entries, in its order."
al_log_actions(qs) = String[e.action for e in qs]
"A time as Wagtail's DjangoJSONEncoder writes it, in UTC (`json.dumps(dt, cls=DjangoJSONEncoder)[1:-1]`)."
function al_log_json_time(t)
    t isa Juango.TimeZones.ZonedDateTime || return Dates.format(t, dateformat"yyyy-mm-ddTHH:MM:SS.sss")
    Dates.format(Juango.TimeZones.DateTime(Juango.TimeZones.astimezone(t, Juango.TimeZones.tz"UTC")), dateformat"yyyy-mm-ddTHH:MM:SS.sss") * "Z"
end

@testset "TestAuditLogManager" begin
    sn_block(; fixture = true) do
        user = cms_user("administrator"; superuser = true)
        page = specific(get(objects(Page); id = 1))
        simple_page = add_child!(page, CT.SimplePage(; title = "Simple page", slug = "simple", content = "Hello", owner = user))
        snippet_1 = create(ST.FullFeaturedSnippet; text = "snippet 1")
        snippet_2 = create(ST.FullFeaturedSnippet; text = "snippet 2")
        snippet_ct = get_for_model(ST.FullFeaturedSnippet)
        # test_log_action_for_page
        t0 = timezone_now()
        entry = log_entry!(PageLogEntry, page, "wagtail.edit"; user = user)
        @test entry.content_type_id == page.content_type_id && entry.user_id == user.id && al_log_within(entry.timestamp, t0)
        # test_log_action_for_snippet
        t0 = timezone_now()
        entry = log_entry!(ModelLogEntry, snippet_1, "wagtail.edit"; user = user)
        @test entry.content_type_id == snippet_ct.id && entry.user_id == user.id && al_log_within(entry.timestamp, t0)
        delete!(objects(PageLogEntry)); delete!(objects(ModelLogEntry))
        log_entry!(PageLogEntry, simple_page, "wagtail.create"; user = user)          # (setUp's: the page's creation)
        # test_get_for_page_model
        log_entry!(PageLogEntry, page, "wagtail.edit")
        log_entry!(PageLogEntry, simple_page, "wagtail.edit")
        entries = log_entries_for_model(PageLogEntry, CT.SimplePage)
        @test count(entries) == 2
        @test collect(entries) == collect(filter(objects(PageLogEntry); page_id = simple_page.id))
        # test_get_for_snippet_model
        log_entry!(ModelLogEntry, snippet_1, "wagtail.edit")
        log_entry!(ModelLogEntry, snippet_2, "wagtail.edit")
        entries = log_entries_for_model(ModelLogEntry, ST.FullFeaturedSnippet)
        @test count(entries) == 2
        @test collect(entries) == collect(filter(objects(ModelLogEntry); content_type_id = snippet_ct.id))
        # test_get_for_user
        @test count(log_entries_for_user(PageLogEntry, user)) == 1          # the create from setUp
        # test_get_for_page_instance
        other = add_child!(page, CT.SimplePage(; title = "Simple page 2", slug = "simple2", content = "Hello", owner = user))
        log_entry!(PageLogEntry, other, "wagtail.edit")
        entries = log_entries_for_instance(PageLogEntry, simple_page)
        expected = collect(filter(objects(PageLogEntry); page_id = simple_page.id))
        @test count(entries) == 2 && collect(entries) == expected
        # (through the registry: no need to know PageLogEntry is the log model)
        entries = get_logs_for_instance(simple_page)
        @test count(entries) == 2 && collect(entries) == expected
        # test_get_for_snippet_instance
        entries = log_entries_for_instance(ModelLogEntry, snippet_1)
        expected = collect(filter(objects(ModelLogEntry); content_type_id = snippet_ct.id, object_id = string(snippet_1.pk)))
        @test count(entries) == 1 && collect(entries) == expected
        entries = get_logs_for_instance(snippet_1)
        @test count(entries) == 1 && collect(entries) == expected
    end
end

"TestAuditLog's setUp: a home page under the root, its entries deleted."
function al_log_home()
    root_page = specific(get(objects(Page); id = 1))
    home_page = add_child!(root_page, CT.SimplePage(; title = "Homepage", slug = "home2", content = "hello"))
    delete!(objects(PageLogEntry))
    root_page, home_page
end

@testset "TestAuditLog" begin
    sn_block(; fixture = true) do
        # test_page_create
        root_page, home_page = al_log_home()
        @test count(objects(PageLogEntry)) == 0
        page = add_child!(home_page, CT.SimplePage(; title = "Hello", slug = "my-page", content = "world"))
        @test count(objects(PageLogEntry)) == 1
        e = last(collect(order_by(objects(PageLogEntry), "pk")))
        @test e.action == "wagtail.create" && e.page_id == page.id && e.content_type_id == page.content_type_id
        @test e.label == JuangoCMS.admin_display_title(page)
    end
    sn_block(; fixture = true) do
        # test_alias_create_from_published_page_doesnt_log_publish_action
        _, home_page = al_log_home()
        home_page.live = true
        save_page!(home_page)
        alias = create_alias!(home_page; update_slug = "the-alias")
        @test alias.live
        @test count(filter(objects(PageLogEntry); action = "wagtail.publish")) == 0
    end
    sn_block(; fixture = true) do
        # test_page_edit
        _, home_page = al_log_home()
        save_revision!(home_page)                     # (saving a revision directly isn't logged)
        @test count(objects(PageLogEntry)) == 0
        save_revision!(home_page; log_action = true)  # (unless asked to)
        @test count(objects(PageLogEntry)) == 1
        @test count(filter(objects(PageLogEntry); action = "wagtail.edit")) == 1
        save_revision!(home_page; log_action = "wagtail.revert")       # (an action's name logs that)
        @test count(filter(objects(PageLogEntry); action = "wagtail.revert")) == 1
    end
    sn_block(; fixture = true) do
        # test_page_publish
        _, home_page = al_log_home()
        publish!(save_revision!(home_page))
        @test count(objects(PageLogEntry)) == 1
        @test count(filter(objects(PageLogEntry); action = "wagtail.publish")) == 1
    end
    sn_block(; fixture = true) do
        # test_page_publish_doesnt_log_for_aliases
        _, home_page = al_log_home()
        create_alias!(home_page; update_slug = "the-alias")
        publish!(save_revision!(home_page))
        @test count(filter(objects(PageLogEntry); action = "wagtail.publish")) == 1
    end
    sn_block(; fixture = true) do
        # test_page_rename
        _, home_page = al_log_home()
        revision = save_revision!(home_page)
        home_page.title = "Old title"
        save_page!(home_page)
        publish!(revision)             # (the first revision: no rename)
        @test count(filter(objects(PageLogEntry); action = "wagtail.publish")) == 1
        @test count(filter(objects(PageLogEntry); action = "wagtail.rename")) == 0
        revision = save_revision!(home_page)
        home_page.title = "New title"
        save_page!(home_page)
        publish!(revision)
        @test count(objects(PageLogEntry)) == 3
        @test count(filter(objects(PageLogEntry); action = "wagtail.publish")) == 2
        @test count(filter(objects(PageLogEntry); action = "wagtail.rename")) == 1
    end
    sn_block(; fixture = true) do
        # test_page_unpublish
        _, home_page = al_log_home()
        unpublish!(home_page)
        @test count(objects(PageLogEntry)) == 1
        @test count(filter(objects(PageLogEntry); action = "wagtail.unpublish")) == 1
    end
    sn_block(; fixture = true) do
        # test_page_unpublish_doesnt_log_for_aliases
        _, home_page = al_log_home()
        create_alias!(home_page; update_slug = "the-alias")
        unpublish!(home_page)
        @test count(filter(objects(PageLogEntry); action = "wagtail.unpublish")) == 1
    end
    sn_block(; fixture = true) do
        # test_revision_revert
        _, home_page = al_log_home()
        revision1 = save_revision!(home_page)
        save_revision!(home_page)
        save_revision!(home_page; log_action = true, previous_revision = revision1)
        @test count(filter(objects(PageLogEntry); action = "wagtail.revert")) == 1
    end
    sn_block(; fixture = true) do
        # test_revision_schedule_publish
        _, home_page = al_log_home()
        go_live_at = timezone_now() + Day(1)
        home_page.go_live_at = go_live_at
        revision = save_revision!(home_page)           # (no live revision)
        publish!(revision)
        es = collect(filter(objects(PageLogEntry); action = "wagtail.publish.schedule"))
        @test length(es) == 1
        @test es[1].data["revision"]["id"] == revision.id
        @test es[1].data["revision"]["go_live_at"] == al_log_json_time(go_live_at)
    end
    sn_block(; fixture = true) do
        # test_revision_schedule_revert
        _, home_page = al_log_home()
        revision1 = save_revision!(home_page)
        revision2 = save_revision!(home_page)
        home_page.go_live_at = timezone_now() + Day(1)
        schedule_revision = save_revision!(home_page; log_action = true, previous_revision = revision2)
        publish!(schedule_revision; previous_revision = revision1)
        @test al_log_actions(objects(PageLogEntry)) == ["wagtail.publish.schedule", "wagtail.revert"]   # (-timestamp, by default)
    end
    sn_block(; fixture = true) do
        # test_revision_cancel_schedule
        _, home_page = al_log_home()
        go_live_at = timezone_now() + Day(1)
        home_page.go_live_at = go_live_at
        revision = save_revision!(home_page)
        publish!(revision)
        revision.approved_go_live_at = nothing
        save!(revision; update_fields = [:approved_go_live_at])
        es = collect(filter(objects(PageLogEntry); action = "wagtail.schedule.cancel"))
        @test length(es) == 1
        @test es[1].data["revision"]["id"] == revision.id
        @test es[1].data["revision"]["go_live_at"] == al_log_json_time(go_live_at)
        # (the home page was live already, and only this revision's publication was cancelled)
        @test es[1].data["revision"]["has_live_version"] === true
    end
    sn_block(; fixture = true) do
        # test_page_lock_unlock
        _, home_page = al_log_home()
        save_page!(home_page; log_action = "wagtail.lock")
        save_page!(home_page; log_action = "wagtail.unlock")
        @test count(filter(objects(PageLogEntry); action__in = ["wagtail.lock", "wagtail.unlock"])) == 2
    end
    sn_block(; fixture = true) do
        # test_page_copy
        _, home_page = al_log_home()
        copy_page!(home_page; update_attrs = Dict(:title => "About us", :slug => "about-us"))
        @test al_log_actions(objects(PageLogEntry)) == ["wagtail.publish", "wagtail.copy", "wagtail.create"]
        e = get(objects(PageLogEntry); action = "wagtail.copy")
        source_title = JuangoCMS.admin_display_title(home_page)
        # ("source" is the page copied, not its parent)
        @test e.data["source"]["id"] == home_page.id && e.data["source"]["title"] == source_title
        @test log_entry_message(e) == "Copied from $source_title"
    end
    sn_block(; fixture = true) do
        # test_page_create_alias
        _, home_page = al_log_home()
        create_alias!(home_page; update_slug = "the-alias")
        e = get(objects(PageLogEntry); action = "wagtail.create_alias")
        source_title = JuangoCMS.admin_display_title(home_page)
        @test e.data["source"]["id"] == home_page.id && e.data["source"]["title"] == source_title
        @test log_entry_message(e) == "Created an alias of $source_title"
    end
    sn_block(; fixture = true) do
        # test_page_reorder
        root_page, _ = al_log_home()
        section_1 = add_child!(root_page, CT.SimplePage(; title = "Child 1", slug = "child-1", content = "hello"))
        add_child!(root_page, CT.SimplePage(; title = "Child 2", slug = "child-2", content = "hello"))
        user = cms_user("cmstest-editor")
        # (last under the same parent: a reorder)
        move_page!(section_1, root_page, "last-child"; user = user)
        @test count(filter(objects(PageLogEntry); action = "wagtail.reorder", user_id = user.id)) == 1
        @test count(filter(objects(PageLogEntry); action = "wagtail.move", user_id = user.id)) == 0
    end
    sn_block(; fixture = true) do
        # test_page_move
        root_page, home_page = al_log_home()
        section = add_child!(root_page, CT.SimplePage(; title = "About us", slug = "about", content = "hello"))
        user = cms_user("cmstest-editor")
        move_page!(section, home_page, "last-child"; user = user)
        @test count(filter(objects(PageLogEntry); action = "wagtail.move", user_id = user.id)) == 1
        @test count(filter(objects(PageLogEntry); action = "wagtail.reorder", user_id = user.id)) == 0
    end
    sn_block(; fixture = true) do
        # test_page_delete
        _, home_page = al_log_home()
        add_child!(home_page, CT.SimplePage(; title = "Child", slug = "child-page", content = "hello"))
        child = add_child!(home_page, CT.SimplePage(; title = "Another child", slug = "child-page-2", content = "hello"))
        add_child!(child, CT.SimplePage(; title = "Grandchild", slug = "grandchild-page", content = "hello"))
        delete_page!(get(objects(Page); id = home_page.id))       # (a parent's deletion logs its descendants')
        @test count(filter(objects(PageLogEntry); action = "wagtail.delete")) == 4
        # (Wagtail's labels end in " (simple page)": its test SimplePage's admin title)
        @test Set(values_list(filter(objects(PageLogEntry); action = "wagtail.delete"), :label; flat = true)) ==
              Set(["Homepage", "Grandchild", "Child", "Another child"])
        @test all(e -> e.deleted, filter(objects(PageLogEntry); action = "wagtail.delete"))
    end
    # (test_workflow_actions, test_snippet_workflow_actions, test_workflow_completions_logs_publishing_user,
    # test_snippet_workflow_completions_logs_publishing_user: in cms_workflows.jl)
    sn_block(; fixture = true) do
        # test_page_privacy
        _, home_page = al_log_home()
        restriction = create(PageViewRestriction; page = home_page, restriction_type = "")
        @test count(filter(objects(PageLogEntry); action = "wagtail.view_restriction.create")) == 1
        restriction.restriction_type = "password"
        save!(restriction)
        @test count(filter(objects(PageLogEntry); action = "wagtail.view_restriction.edit")) == 1
    end
end

"Wagtail's test_hook: registers \"test.custom_action\"."
al_log_test_hook(reg) = register_log_action!(reg, "test.custom_action", "Custom action", "Tested!")

@testset "TestAuditLogHooks" begin
    cms_block() do
        root_page = specific(get(objects(Page); id = 2))
        # test_register_log_actions_hook
        @test log_action_exists(LogActionRegistry(), "wagtail.create")
        # test_action_must_be_registered (to catch a forgotten registration or a misspelling, not as a constraint)
        e = try log_entry!(PageLogEntry, root_page, "test.custom_action"); nothing catch err; err end
        @test e isa ValidationError && e.errors == Dict(:action => ["The log action 'test.custom_action' has not been registered."])
        # test_action_format_message (older or bulk-added entries may have actions no longer registered)
        entry = log_entry!(PageLogEntry, root_page, "wagtail.create")
        update!(objects(PageLogEntry); action = "test.custom_action")
        entry = get(objects(PageLogEntry); id = entry.id)
        reg = LogActionRegistry()
        @test log_entry_message(entry; registry = reg) == "Unknown test.custom_action"
        @test !log_action_exists(reg, "test.custom_action")
        with_hook("register_log_actions", al_log_test_hook) do
            reg = LogActionRegistry()
            @test log_action_exists(reg, "test.custom_action")
            @test format_log_message(log_formatter(reg, entry), entry) == "Tested!"
            @test log_action_label(reg, "test.custom_action") == "Custom action"
        end
    end
end

# --- wagtail/admin/tests/test_audit_log.py: the page history and the site history ------------------------------------------
# (Wagtail's counts of a name in the whole page include its sidebar's and filters' ("the_editor", 9: "7 entries by editor
# + 1 in sidebar menu + 1 in filter"): here they are counted in the listing, `al_log_listing`. test_num_queries: Wagtail's
# query counts are its own; here the count is checked not to grow with the entries (no N+1 queries).)

al_log_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"The listing's part of a history page (from `<div id=\"listing-results\">`)."
al_log_listing(r) = (h = text(r); i = findfirst("<div id=\"listing-results\">", h); i === nothing ? h : h[first(i):end])
"How many times `s` is in `h`."
al_log_count(h, s) = count(s, h)
"The text of each row's first cell, the actions' dropdown left out, its pieces joined by \" | \" (Wagtail's soup.select(\"main td:first-of-type\"))."
function al_log_first_cells(r)
    h = al_log_listing(r)
    out = String[]
    for m in eachmatch(r"<tr>\s*<td>(.*?)</td>"s, h)
        cell = replace(m.captures[1], r"<div data-controller=\"w-dropdown\".*?</div>"s => "")
        pieces = [strip(Juango.html_unescape(p)) for p in split(cell, r"<[^>]*>")]
        push!(out, join(filter(!isempty, pieces), " | "))
    end
    out
end

"TestAuditLogAdmin's setUp: the pages, the administrator and the editor (in \"Sub editors\", with permissions on the hello page)."
function al_log_admin_setup()
    root_page = specific(get(objects(Page); id = 2))
    hello_page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = false))
    about_page = add_child!(root_page, CT.SimplePage(; title = "About", slug = "about", content = "hello"))
    administrator = cms_user("cmstest-admin"; superuser = true)
    editor = cms_user("cmstest-editor"; access_admin = true)
    sub_editors = create(Juango.Group; name = "cmstest Sub editors")
    Juango.add!(sub_editors.permissions, get(objects(Juango.Permission); codename = "access_admin"))
    Juango.add!(editor.groups, sub_editors)
    for t in ("add", "change", "publish")
        grant_page_permission!(sub_editors, hello_page, t)
    end
    (; root_page, hello_page, about_page, administrator, editor = reload_user(editor))
end
"TestAuditLogAdmin's `_update_page` (Wagtail's freeze_time two seconds on: a wait of a little over the seconds to go live; three, so a loaded machine's pause before the publish doesn't make it immediate)."
function al_log_update_page(page, editor, administrator)
    save_revision!(page; user = editor, log_action = true)
    page.go_live_at = timezone_now() + Dates.Second(3)
    revision = save_revision!(page; user = editor, log_action = true)
    publish!(revision; user = editor)
    sleep(3.2)
    publish!(get(objects(Revision); id = revision.id); user = editor)
    save_page!(page; user = editor, log_action = "wagtail.lock")
    save_page!(page; user = editor, log_action = "wagtail.unlock")
    # (Wagtail's restriction.save(user=...): here the log context's user)
    restriction = with_log_context(_ -> create(PageViewRestriction; page = page, restriction_type = JuangoCMS.RESTRICTION_LOGIN); user = editor)
    restriction.restriction_type = JuangoCMS.RESTRICTION_PASSWORD
    with_log_context(_ -> save!(restriction); user = administrator)
    Juango.delete!(restriction)
    page
end

@testset "TestAuditLogAdmin" begin
    cms_block() do
        # test_simple
        s = al_log_admin_setup()
        c = Client(); force_login!(c, s.administrator)
        r = get(c, al_log_url("history"; page_id = s.hello_page.id))
        @test r.status == 200
        @test occursin("History", text(r)) && occursin("Hello world!", text(r))
        # (the breadcrumbs: Root, the site's root page, the page, History)
        @test occursin(al_log_url("explore_root"), text(r)) && occursin(al_log_url("explore"; parent_page_id = s.root_page.id), text(r))
    end
    cms_block() do
        # test_page_history
        s = al_log_admin_setup()
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        c = Client(); force_login!(c, s.editor)
        r = get(c, al_log_url("history"; page_id = s.hello_page.id))
        @test r.status == 200
        h = al_log_listing(r)
        @test al_log_count(h, "Created") == 1
        @test al_log_count(h, "Draft saved") == 2
        @test al_log_count(h, "Locked") == 1
        @test al_log_count(h, "Unlocked") == 1
        @test al_log_count(h, "Page scheduled for publishing") == 1
        @test al_log_count(h, "Published") == 1
        q = JuangoCMS.hesc("'")
        @test occursin("Added the $(q)Private, accessible to any logged-in users$(q) view restriction", h)
        @test occursin("Updated the view restriction to $(q)Private, accessible with a shared password$(q)", h)
        @test occursin("Removed the $(q)Private, accessible with a shared password$(q) view restriction", h)
        @test al_log_count(h, "system") == 2                 # (create without a user + remove restriction)
        @test al_log_count(h, "cmstest-editor") == 7         # (7 entries by the editor)
        @test al_log_count(h, "cmstest-admin") == 1          # (the final restriction change)
    end
    cms_block() do
        # test_history_group_by_uuid_and_action
        s = al_log_admin_setup()
        hello, editor = s.hello_page, s.editor
        for _ in 1:3
            save_revision!(hello; user = editor, log_action = true)
        end
        context_1 = with_log_context(; user = editor) do ctx
            for _ in 1:3
                save_revision!(hello; user = editor, log_action = true)
            end
            log_action(hello, "wagtail.publish"; user = editor)
            ctx
        end
        revision = nothing
        context_2 = with_log_context(; user = editor) do ctx
            revision = save_revision!(hello; user = editor, log_action = true)
            ctx
        end
        loop_contexts = Any[]
        for _ in 1:3
            with_log_context(; user = editor) do ctx
                push!(loop_contexts, ctx)
                save_revision!(hello; overwrite_revision = revision, user = editor, log_action = true)
                for _ in 1:2
                    log_action(hello, "wagtail.reorder"; user = editor, revision = revision)
                end
            end
        end
        edit_logs = filter(log_entries_for_instance(PageLogEntry, hello); action = "wagtail.edit")
        @test count(edit_logs) == 10
        @test length(Set(values_list(filter(edit_logs; uuid__isnull = false), :uuid; flat = true))) == 2
        actions = [(a, u === nothing ? nothing : string(u)) for (a, u) in values_list(order_by(log_entries_for_instance(PageLogEntry, hello), "timestamp", "id"), :action, :uuid)]
        u1, u2 = string(context_1.uuid), string(context_2.uuid)
        expected = vcat([("wagtail.create", nothing)], fill(("wagtail.edit", nothing), 3), fill(("wagtail.edit", u1), 3), [("wagtail.publish", u1)],
                        [("wagtail.edit", u2)],
                        reduce(vcat, [[("wagtail.edit", u2), ("wagtail.reorder", string(loop_contexts[i].uuid)), ("wagtail.reorder", string(loop_contexts[i].uuid))] for i in 1:3]))
        @test actions == expected
        c = Client(); force_login!(c, editor)
        r = get(c, al_log_url("history"; page_id = hello.id))
        @test r.status == 200
        @test al_log_first_cells(r) == ["Reordered", "Draft saved | Current draft", "Reordered", "Reordered", "Published | Live version",
                                        "Draft saved", "Draft saved", "Draft saved", "Draft saved", "Created"]
    end
    cms_block() do
        # test_page_history_filters
        s = al_log_admin_setup()
        c = Client(); force_login!(c, s.editor)
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        url = al_log_url("history"; page_id = s.hello_page.id)
        r = get(c, url * "?action=wagtail.edit&action=wagtail.lock")
        @test r.status == 200
        h = al_log_listing(r)
        @test al_log_count(h, "Draft saved") == 2
        @test occursin("Locked", h)
        @test !occursin("Unlocked", h)
        @test !occursin("Page scheduled for publishing", h)
        @test !occursin("Published", h)
        pills = [strip(Juango.html_unescape(m.captures[1])) for m in eachmatch(r"<span class=\"w-pill\" data-w-active-filter-id=\"id_action\"><span class=\"w-pill__content\">(.*?)</span>"s, text(r))]
        @test sort(pills) == ["Action: Edit", "Action: Lock"]
    end
    cms_block() do
        # test_is_commenting_action_filters
        s = al_log_admin_setup()
        c = Client(); force_login!(c, s.editor)
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        url = al_log_url("history"; page_id = s.hello_page.id)
        hello = get(objects(Page); id = s.hello_page.id)
        for (a, t) in (("wagtail.comments.create", "A comment that was added"), ("wagtail.comments.edit", "A comment that was edited"))
            log_action(hello, a; user = s.editor, revision = hello.latest_revision,
                       data = Dict("comment" => Dict("id" => 123, "contentpath" => "content", "text" => t)))
        end
        h = al_log_listing(get(c, url))
        @test all(x -> occursin(x, h), ["Locked", "Unlocked", "Page scheduled for publishing", "Published"]) && al_log_count(h, "Draft saved") == 2
        h = al_log_listing(get(c, url * "?is_commenting_action=true"))
        @test occursin("A comment that was added", h) && occursin("A comment that was edited", h)
        @test !any(x -> occursin(x, h), ["Draft saved", "Locked", "Unlocked", "Page scheduled for publishing", "Published"])
        h = al_log_listing(get(c, url * "?is_commenting_action=false"))
        @test !occursin("A comment that was added", h) && !occursin("A comment that was edited", h)
        @test all(x -> occursin(x, h), ["Draft saved", "Locked", "Unlocked", "Page scheduled for publishing", "Published"])
    end
    cms_block() do
        # test_site_history
        s = al_log_admin_setup()
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        save_revision!(s.about_page; user = s.administrator, log_action = true)
        delete_page!(s.about_page; user = s.administrator)
        url = al_log_url("site_history")
        c = Client(); force_login!(c, s.editor)
        r = get(c, url)
        @test r.status == 200
        h = al_log_listing(r)
        @test !occursin("About", h)
        @test al_log_count(h, "Draft saved") == 2
        @test !occursin("Deleted", h)
        # (once a page is deleted, its entries are only for superusers and users with permissions on the root page)
        delete_page!(get(objects(Page); id = s.hello_page.id); user = s.administrator)
        @test occursin("No log entries found", text(get(c, url)))
        # (Wagtail's "Editors" group, as its migrations give it permissions on the root page: the tests' tables are made without 0013_default_groups)
        editors = create(Juango.Group; name = "cmstest Editors")
        for t in ("add", "change", "publish")
            grant_page_permission!(editors, get(objects(Page); id = 1), t)
        end
        Juango.add!(s.editor.groups, editors)
        force_login!(c, reload_user(s.editor))
        h = al_log_listing(get(c, url))
        @test al_log_count(h, "About") == 3                # (create, save draft, delete)
        @test al_log_count(h, "Created") == 2
        @test al_log_count(h, "Deleted") == 2
        force_login!(c, s.administrator)
        h = al_log_listing(get(c, url))
        @test al_log_count(h, "About") == 3
        @test al_log_count(h, "Deleted") == 2
    end
    cms_block() do
        # test_history_with_deleted_user
        s = al_log_admin_setup()
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        expected = "user $(s.editor.pk) (deleted)"
        Juango.delete!(s.editor)
        c = Client(); force_login!(c, s.administrator)
        @test occursin(expected, text(get(c, al_log_url("history"; page_id = s.hello_page.id))))
        @test occursin(expected, text(get(c, al_log_url("site_history"))))
    end
    cms_block() do
        # test_page_history_after_revision_purge
        s = al_log_admin_setup()
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        call_command("purge_revisions"; days = 0, stdout = IOBuffer())
        c = Client(); force_login!(c, s.editor)
        r = get(c, al_log_url("history"; page_id = s.hello_page.id))
        @test r.status == 200
        h = al_log_listing(r)
        @test al_log_count(h, "Created") == 1
        @test al_log_count(h, "Draft saved") == 2
        @test al_log_count(h, "Locked") == 1
        @test al_log_count(h, "Unlocked") == 1
        @test al_log_count(h, "Page scheduled for publishing") == 1
        @test al_log_count(h, "Published") == 1
    end
    cms_block() do
        # test_edit_form_has_history_link
        s = al_log_admin_setup()
        save_revision!(s.hello_page)
        c = Client(); force_login!(c, s.editor)
        r = get(c, al_log_url("edit"; page_id = s.hello_page.id))
        @test r.status == 200
        @test occursin(al_log_url("history"; page_id = s.hello_page.id), text(r))
    end
    cms_block() do
        # test_create_and_publish_logs_revision_save
        s = al_log_admin_setup()
        c = Client(); force_login!(c, s.administrator)
        r = post(c, al_log_url("add"; app = "cmstests", model = "simplepage", parent_page_id = s.root_page.id),
                 Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world-redux", "action-publish" => "action-publish"))
        @test r.status in (200, 302)
        page_id = get(objects(Page); path__startswith = s.root_page.path, slug = "hello-world-redux").id
        @test sort(collect(values_list(filter(objects(PageLogEntry); page_id = page_id), :action; flat = true))) ==
              ["wagtail.create", "wagtail.edit", "wagtail.publish"]
    end
    cms_block() do
        # test_revert_and_publish_logs_reversion_and_publish
        s = al_log_admin_setup()
        revision = save_revision!(s.hello_page; user = s.editor)
        save_revision!(s.hello_page; user = s.editor)
        c = Client(); force_login!(c, s.administrator)
        r = post(c, al_log_url("revisions_revert"; page_id = s.hello_page.id, revision_id = revision.id),
                 Dict("title" => "Hello World!", "content" => "another hello", "slug" => "hello-world", "action-publish" => "action-publish"))
        @test r.status in (200, 302)
        @test sort(collect(values_list(filter(objects(PageLogEntry); page_id = s.hello_page.id), :action; flat = true))) ==
              ["wagtail.create", "wagtail.publish", "wagtail.rename", "wagtail.revert"]
    end
    cms_block() do
        # test_page_history_after_unscheduled_publication
        s = al_log_admin_setup()
        go_live_at = timezone_now() + Dates.Minute(30)
        s.hello_page.go_live_at = go_live_at
        revision = save_revision!(s.hello_page; log_action = true)
        publish!(revision)
        c = Client(); force_login!(c, s.editor)
        r = post(c, al_log_url("revisions_unschedule"; page_id = s.hello_page.id, revision_id = revision.id), Dict{String,String}())
        url = al_log_url("history"; page_id = s.hello_page.id)
        @test r.status == 302 && Juango.getheader(r, "Location") == url
        r = get(c, url)
        @test r.status == 200
        @test occursin(JuangoCMS.hesc("Page unscheduled for publishing at $(render_timestamp(go_live_at))"), text(r))
    end
    cms_block() do
        # test_page_history_after_unscheduled_revision
        s = al_log_admin_setup()
        test_page = add_child!(s.hello_page, CT.SimplePage(; title = "About", slug = "about", content = "hello"))
        publish!(save_revision!(test_page; log_action = true))
        test_page = specific(get(objects(Page); id = test_page.id))
        go_live_at = timezone_now() + Dates.Minute(30)
        test_page.go_live_at = go_live_at
        revision = save_revision!(test_page; log_action = true)
        publish!(revision)
        c = Client(); force_login!(c, s.editor)
        r = post(c, al_log_url("revisions_unschedule"; page_id = test_page.id, revision_id = revision.id), Dict{String,String}())
        url = al_log_url("history"; page_id = test_page.id)
        @test r.status == 302 && Juango.getheader(r, "Location") == url
        r = get(c, url)
        @test r.status == 200
        @test occursin(JuangoCMS.hesc("Revision $(revision.id) from $(render_timestamp(revision.created_at)) unscheduled from publishing at $(render_timestamp(go_live_at))."), text(r))
    end
    cms_block() do
        # test_page_history_requires_edit_permission_for_access
        s = al_log_admin_setup()
        c = Client(); force_login!(c, s.editor)
        r = get(c, al_log_url("history"; page_id = s.about_page.id))
        @test r.status == 302
        @test "Sorry, you do not have permission to access this area." in cms_messages(c, r)
        @test get(c, al_log_url("history"; page_id = s.hello_page.id)).status == 200
    end
    cms_block() do
        # test_num_queries (here: the count stays the same with more entries, no N+1 queries)
        s = al_log_admin_setup()
        c = Client(); force_login!(c, s.editor)
        url = al_log_url("history"; page_id = s.hello_page.id)
        get(c, url)
        al_log_update_page(s.hello_page, s.editor, s.administrator)
        n1 = nq(() -> get(c, url))
        hello = get(objects(Page); id = s.hello_page.id)
        for (a, t) in (("wagtail.comments.create", "A comment that was added"), ("wagtail.comments.edit", "A comment that was edited"))
            log_action(hello, a; user = s.editor, revision = hello.latest_revision,
                       data = Dict("comment" => Dict("id" => 123, "contentpath" => "content", "text" => t)))
        end
        al_log_update_page(specific(get(objects(Page); id = s.hello_page.id)), s.editor, s.administrator)
        @test nq(() -> get(c, url)) == n1
    end
end
