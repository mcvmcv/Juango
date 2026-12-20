# The dashboard's "Your most recent edits" panel (src/admin/views.jl's recent_edits, Wagtail's RecentEditsPanel), with
# Wagtail's tests ported: wagtail/admin/tests/test_dashboard.py's TestRecentEditsPanel and TestRecentEditsQueryCount.
# Their test classes are the testsets, their methods the inner ones. Differences, each noted where it is: `recent_edits(user)`
# is the panel's `get_context_data(...)["last_edits"]`; alice and bob are "cmstest-editor" and "cmstest-other" (cms_block
# deletes them); the fixture's pages are found by URL path, not id; the query count is JuangoCMS's own (Wagtail's is 5).
# julia --project=test lib/JuangoCMS/test/cms_dashboard.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

sx_aurl(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"TestRecentEditsPanel's setUp: a published SimplePage under the home page, and the superusers alice and bob (logged-in clients)."
function sx_recent_edits_setup()
    root_page = page_at("/home/")
    child_page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "Some content here"))
    publish!(save_revision!(child_page))
    alice = cms_user("cmstest-editor"; superuser = true)
    bob = cms_user("cmstest-other"; superuser = true)
    (; root_page, child_page = get(objects(CT.SimplePage); id = child_page.id), alice, bob)
end
sx_client_for(u) = (c = Client(); force_login!(c, u); c)
"TestRecentEditsPanel.change_something: the page's edit form posted (a draft saved), back to the editor."
function sx_change_something(c, page, title)
    r = post(c, sx_aurl("edit"; page_id = page.id), Dict("title" => title, "content" => "Some content", "slug" => "hello-world"))
    ok = assert_redirects(r, sx_aurl("edit"; page_id = page.id))
    ok && get(objects(CT.SimplePage); id = page.id).has_unpublished_changes
end
sx_dashboard(c) = get(c, sx_aurl("home"))

@testset "TestRecentEditsPanel" begin
    @testset "test_your_recent_edits" begin
        cms_block() do
            s = sx_recent_edits_setup()
            bob, alice = sx_client_for(s.bob), sx_client_for(s.alice)
            # (Bob hasn't edited anything yet)
            @test !occursin("Your most recent edits", text(sx_dashboard(bob)))
            # (Alice changes something: it shows on her dashboard)
            @test sx_change_something(alice, s.child_page, "Alice's edit")
            r = sx_dashboard(alice)
            @test r.status == 200 && occursin("Your most recent edits", text(r))
            # (Bob changes something: it shows on his)
            @test sx_change_something(bob, s.child_page, "Bob's edit")
            r = sx_dashboard(bob)
            @test r.status == 200 && occursin("Your most recent edits", text(r))
            # (Alice's dashboard still lists her first edit)
            r = sx_dashboard(alice)
            @test r.status == 200 && occursin("Your most recent edits", text(r))
        end
    end
    @testset "test_missing_page_record" begin
        cms_block() do
            s = sx_recent_edits_setup()
            alice = sx_client_for(s.alice)
            @test sx_change_something(alice, s.child_page, "Alice's edit")
            delete_page!(s.child_page)
            # (the log entries stay after the page is deleted: the panel leaves it out)
            @test sx_dashboard(alice).status == 200
            @test isempty(recent_edits(s.alice))
        end
    end
    @testset "test_panel" begin
        cms_block() do
            s = sx_recent_edits_setup()
            bob = sx_client_for(s.bob)
            before = Juango.timezone_now()
            @test sx_change_something(bob, s.child_page, "Bob's edit")
            # (freeze_time: the edit's timestamp is its log entry's)
            edit_timestamp = get(objects(PageLogEntry); page = s.child_page.id, action = "wagtail.edit", user = s.bob.id).timestamp
            @test edit_timestamp >= before - Second(1)
            last_edits = recent_edits(get(objects(Juango.User); username = "cmstest-other"))
            page = specific(get(objects(Page); id = s.child_page.id))
            @test last_edits[1][1] == edit_timestamp
            @test last_edits[1][2] isa CT.SimplePage && last_edits[1][2].id == page.id
        end
    end
    @testset "test_copying_does_not_count_as_an_edit" begin
        cms_block() do
            s = sx_recent_edits_setup()
            bob = sx_client_for(s.bob)
            @test sx_change_something(bob, s.child_page, "Bob was ere")
            post_data = Dict("new_title" => "Goodbye world!", "new_slug" => "goodbye-world", "new_parent_page" => string(s.root_page.id),
                             "copy_subpages" => "", "alias" => "")
            r = post(bob, sx_aurl("copy"; page_id = s.child_page.id), post_data)
            get(bob, Juango.getheader(r, "Location"))           # (the client follows the redirect: its message is shown there)
            @test exists(filter(objects(Page); title = "Goodbye world!"))
            r = sx_dashboard(bob)
            @test r.status == 200
            @test occursin("Your most recent edits", text(r))
            @test occursin("Bob was ere", text(r))
            @test !occursin("Goodbye world!", text(r))
        end
    end
    @testset "the limit and the order (Juango's)" begin
        cms_block() do
            s = sx_recent_edits_setup()
            urls = ["/home/events/christmas/", "/home/events/final-event/", "/home/events/saint-patrick/",
                    "/home/secret-plans/steal-underpants/", "/home/about-us/"]
            for u in urls
                save_revision!(spage(u); user = s.alice, log_action = true)
                sleep(0.01)
            end
            # (publishing isn't editing)
            publish!(save_revision!(s.child_page; user = s.alice); user = s.alice)
            edits = recent_edits(s.alice)
            @test [p.url_path for (_, p) in edits] == reverse(urls)
            override_settings(; WAGTAILADMIN_RECENT_EDITS_LIMIT = 2) do
                @test [p.url_path for (_, p) in recent_edits(s.alice)] == reverse(urls)[1:2]
            end
            @test isempty(recent_edits(s.bob))
        end
    end
end

@testset "TestRecentEditsQueryCount" begin
    @testset "test_panel_query_count" begin
        cms_block() do
            bob = cms_user("cmstest-other"; superuser = true)
            task = create(GroupApprovalTask; name = "cmstest dashboard approval")
            workflow = create(Workflow; name = "cmstest dashboard workflow")
            create(WorkflowTask; workflow = workflow, task_id = task.id, sort_order = 0)
            # (Wagtail's pages 4, 5, 6, 9, 12 and 13, in that order: 5 and 6 in the workflow, 6 and 9 locked, 9 and 12 scheduled)
            urls = ["/home/events/christmas/", "/home/events/tentative-unpublished-event/", "/home/events/someone-elses-event/",
                    "/home/events/final-event/", "/home/secret-plans/steal-underpants/", "/home/events/saint-patrick/"]
            workflow_pages = Set(urls[[2, 3]]); locked_pages = Set(urls[[3, 4]]); scheduled_pages = Set(urls[[4, 5]])
            for u in urls
                page = spage(u)
                revision = save_revision!(page; user = bob, log_action = true)
                u in workflow_pages && start_workflow!(workflow, page, bob)
                if u in locked_pages
                    page = spage(u)
                    page.locked = true; page.locked_by = bob; page.locked_at = Juango.timezone_now()
                    save!(page)
                end
                if u in scheduled_pages
                    revision.approved_go_live_at = Juango.timezone_now()
                    save!(revision)
                end
                sleep(0.01)
            end
            req = cms_request("/admin/")
            req.user = bob
            panel_html() = text(JuangoCMS.render_admin(req, "home.html", "Dashboard"; JuangoCMS.homepage_panels_context(req)...,
                                                                 last_edits = JuangoCMS.recent_edit_rows(req, recent_edits(bob))))
            html = panel_html()                     # (warm up the caches)
            n = nq(panel_html)
            # (Wagtail's: 5 queries. JuangoCMS's: the log entries, the pages and their types, the schedules, the workflow states,
            # the view restrictions, then the page's own chrome; it doesn't grow with the edits)
            n_two = override_settings(; WAGTAILADMIN_RECENT_EDITS_LIMIT = 2) do
                nq(panel_html)
            end
            @test n <= n_two + 2               # (one more page type among five pages than among two)
            @test occursin("Ameristralia Day", html)
            @test count("<use href=\"#icon-lock\">", split(html, "</aside>"; limit = 2)[end]) == 2   # (past the sidebar's Locked pages report)
            statuses = [strip(join(m.captures[1])) for m in eachmatch(r"<span class=\"w-sr-only\">Current page status:</span>([^<]*)<", html)]
            @test statuses == ["live + draft", "live + scheduled", "live + scheduled", "in moderation", "in moderation"]
        end
    end
end
