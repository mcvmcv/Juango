# Bulk actions (src/admin/bulk_actions.jl), with Wagtail's own tests ported: wagtail/admin/tests/pages/test_bulk_actions/
# (the dispatcher, and pages' delete, move, publish and unpublish), wagtail/images/tests/test_bulk_actions/ and
# wagtail/documents/tests/test_bulk_actions/ (delete, add tags, add to collection), and wagtail/snippets/tests/
# test_bulk_actions/ (the rest of test_bulk_delete.py, whose first tests are in cms_snippets_views.jl, and
# test_custom_models.py). Left out, each noted where it would be: usage counts and protected references (the reference
# index), and the " (simple page)" Wagtail's test SimplePage adds to its admin title (JuangoCMS's keeps the title).
# julia --project=test lib/JuangoCMS/test/cms_bulk_actions.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

bk_url(@nospecialize(T), action; ids = Any[], next = nothing) =
    JuangoCMS.bulk_url(T, action) * "?" * join(vcat(next === nothing ? String[] : ["next=" * Juango.urlquote(next)], ["id=$i" for i in ids]), "&")
bk_page_url(action, pages; kw...) = bk_url(Page, action; ids = [p.id for p in pages], kw...)
bk_html(r) = replace(text(r), "&#39;" => "'", "&#x27;" => "'")
bk_exists(@nospecialize(T), id) = exists(filter(objects(T); id = id))
bk_reload(p) = specific(get(objects(Page); id = p.id))
bk_tree_ok() = all(isempty, Juango.find_problems(Page))
"A signal's sends during `f()`: (sender, instance) for each."
function bk_signal_calls(f, sig)
    calls = Any[]
    rec = (sender; kw...) -> (push!(calls, (sender, get(kw, :instance, nothing))); nothing)
    connect!(sig, rec)
    try
        f()
    finally
        disconnect!(sig, rec)
    end
    calls
end
"Wagtail's `user.is_superuser = False` with `access_admin` only."
function bk_demote!(c, u)
    u.is_superuser = false
    save!(u)
    Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
    force_login!(c, reload_user(u))
    reload_user(u)
end
"A before/after_bulk_action hook that checks its arguments (as Wagtail's `hook_func`) and overrides the response."
bk_hook(action_type, expected_ids) = function (req, at, objs, v)
    @test at == action_type
    @test req isa Juango.Request
    @test v isa BulkActionView
    @test [o.id for o in objs] == expected_ids
    HttpResponse("Overridden!")
end
bk_simple(title, slug, content; kw...) = CT.SimplePage(; title, slug, content, kw...)

# --- test_bulk_action.py ------------------------------------------------------------------------------------------------

@testset "wagtail test_bulk_action: TestBulkActionDispatcher" begin
    cms_block() do
        c = Client(; raise_request_exception = true); cms_login(c)
        # test_bulk_action_invalid_action
        @test get(c, JuangoCMS.admin_url("wagtail_bulk_action"; app_label = "cms", model_name = "page", action = "ships")).status == 404
        # test_bulk_action_invalid_model
        @test get(c, JuangoCMS.admin_url("wagtail_bulk_action"; app_label = "doesnotexist", model_name = "doesnotexist", action = "doesnotexist")).status == 404
    end
end

# --- test_bulk_delete.py ------------------------------------------------------------------------------------------------

"Wagtail's TestBulkDelete setUp: four children of the home page, the first three to delete, with grandchildren under two."
function bk_delete_setup()
    root_page = get(objects(Page); id = 2)
    child_pages = [add_child!(root_page, bk_simple("Hello world!-$i", "hello-world-$i", "hello-$i")) for i in 1:4]
    to_delete, not_deleted = child_pages[1:3], child_pages[4:4]
    grandchildren = Dict(to_delete[1].id => [add_child!(to_delete[1], bk_simple("Hello world!-a", "hello-world-a", "hello-a"))],
                         to_delete[2].id => [add_child!(to_delete[2], bk_simple("Hello world!-b", "hello-world-b", "hello-b")),
                                             add_child!(to_delete[2], bk_simple("Hello world!-c", "hello-world-c", "hello-c"))])
    explore_url = JuangoCMS.admin_url("explore"; parent_page_id = root_page.id)
    c = Client()
    user = cms_login(c)
    (; c, user, root_page, child_pages, to_delete, not_deleted, grandchildren, explore_url,
     url = bk_page_url("delete", to_delete; next = explore_url))
end

@testset "wagtail test_bulk_delete: TestBulkDelete" begin
    cms_block() do
        s = bk_delete_setup()
        # test_bulk_delete_get (each page's usage link: no reference index)
        r = get(s.c, s.url)
        @test r.status == 200
        @test all(p -> bk_exists(Page, p.id), s.child_pages)
        h = bk_html(r)
        for p in s.to_delete
            m = match(Regex("<li><a href=\"$(JuangoCMS.admin_url("edit"; page_id = p.id))\"[^>]*>([^<]*)</a>(.*?)</li>", "s"), h)
            @test m !== nothing && strip(m.captures[1]) == p.title
            n = length(get(s.grandchildren, p.id, []))
            if n > 0
                txt = n == 1 ? "This will also delete one more subpage." : "This will also delete $n more subpages."
                @test occursin("<p>$txt</p>", m.captures[2])
            end
        end
        # test_page_delete_specific_admin_title
        @test occursin("Delete 3 pages", h)
    end
    cms_block() do
        s = bk_delete_setup()
        # test_page_delete_bad_permissions
        bk_demote!(s.c, s.user)
        r = get(s.c, s.url)
        @test r.status == 200
        @test all(p -> bk_exists(Page, p.id), s.child_pages)
        h = bk_html(r)
        @test occursin("<p>You don't have permission to delete these pages</p>", h)
        @test all(p -> occursin("<li>$(p.title)</li>", h), s.to_delete)
        @test !occursin("method=\"POST\"", h)
    end
    cms_block() do
        s = bk_delete_setup()
        # test_bulk_delete_post
        calls = bk_signal_calls(page_unpublished) do
            r = post(s.c, s.url)
            @test r.status == 302
        end
        @test bk_tree_ok()
        @test !any(p -> bk_exists(Page, p.id), s.to_delete)
        @test all(p -> bk_exists(Page, p.id), s.not_deleted)
        @test length(calls) == 3 + 3
        expected = Any[]
        for p in s.to_delete
            push!(expected, p.id)
            append!(expected, [g.id for g in get(s.grandchildren, p.id, [])])
        end
        # (each page before its descendants, as Wagtail's; JuangoCMS unpublishes the descendants in tree order too)
        @test Set(x[2].id for x in calls) == Set(expected)
        @test all(x -> x[1] === CT.SimplePage && x[2] isa CT.SimplePage, calls)
    end
    cms_block() do
        s = bk_delete_setup()
        # test_bulk_delete_notlive_post
        unpublish!(s.to_delete[1]; user = s.user)
        calls = bk_signal_calls(page_unpublished) do
            @test post(s.c, s.url).status == 302
        end
        @test bk_tree_ok()
        @test !any(p -> bk_exists(Page, p.id), s.to_delete)
        @test all(p -> bk_exists(Page, p.id), s.not_deleted)
        @test length(calls) == 3 + 3 - 1
        @test !(s.to_delete[1].id in [x[2].id for x in calls])
    end
    cms_block() do
        s = bk_delete_setup()
        # test_subpage_deletion
        unpublished, pre, postd = Any[], Any[], Any[]
        r1 = (sender; instance, kw...) -> (push!(unpublished, (sender, instance.pk)); nothing)
        r2 = (sender; instance, kw...) -> (push!(pre, (sender, instance.pk)); nothing)
        r3 = (sender; instance, kw...) -> (push!(postd, (sender, instance.pk)); nothing)
        connect!(page_unpublished, r1); connect!(Juango.pre_delete, r2); connect!(Juango.post_delete, r3)
        try
            @test post(s.c, s.url).status == 302
        finally
            disconnect!(page_unpublished, r1); disconnect!(Juango.pre_delete, r2); disconnect!(Juango.post_delete, r3)
        end
        @test bk_tree_ok()
        @test !any(p -> bk_exists(Page, p.id), s.to_delete)
        @test all(p -> bk_exists(Page, p.id), s.not_deleted)
        @test !any(g -> bk_exists(Page, g.id), vcat(values(s.grandchildren)...))
        for (pid, gs) in s.grandchildren
            for id in vcat([pid], [g.id for g in gs])
                @test (CT.SimplePage, id) in unpublished && (CT.SimplePage, id) in pre && (CT.SimplePage, id) in postd
            end
        end
    end
    cms_block() do
        s = bk_delete_setup()
        # test_before_delete_page_hook
        r = with_hook(() -> post(s.c, s.url), "before_bulk_action", bk_hook("delete", [p.id for p in s.to_delete]))
        @test r.status == 200 && text(r) == "Overridden!"
        @test all(p -> bk_exists(Page, p.id), s.child_pages)
        # test_after_delete_page_hook
        r = with_hook(() -> post(s.c, s.url), "after_bulk_action", bk_hook("delete", [p.id for p in s.to_delete]))
        @test r.status == 200 && text(r) == "Overridden!"
        @test !any(p -> bk_exists(Page, p.id), s.to_delete)
        @test all(p -> bk_exists(Page, p.id), s.not_deleted)
    end
    # test_delete_get_with_protected_reference, test_delete_post_with_protected_reference: no reference index (protected
    # references aren't checked before deleting)
    cms_block(; WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT = 10) do
        s = bk_delete_setup()
        # test_confirm_delete_scenario_1
        url = bk_page_url("delete", s.to_delete[1:2]; next = s.explore_url)
        r = get(s.c, url)
        @test r.status == 200 && !occursin("<input type=\"text\" name=\"confirm_site_name\"", text(r))
        @test all(p -> bk_exists(Page, p.id), s.to_delete[1:2])
        @test post(s.c, url).status == 302
        @test !any(p -> bk_exists(Page, p.id), s.to_delete[1:2])
    end
    cms_block(; WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT = 1, WAGTAIL_SITE_NAME = "mysite") do
        s = bk_delete_setup()
        # test_confirm_delete_scenario_2
        total = 3 + sum(p -> count(get_descendants(p)), s.to_delete)
        r = get(s.c, s.url)
        @test r.status == 200
        @test occursin("This action will delete <b>$total</b> pages in total.", text(r))
        @test occursin("Please type <b>mysite</b> to confirm.", text(r))
        @test occursin("<input type=\"text\" name=\"confirm_site_name\"", text(r))
        @test all(p -> bk_exists(Page, p.id), s.to_delete)
        @test all(g -> bk_exists(Page, g.id), vcat(values(s.grandchildren)...))
    end
    cms_block(; WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT = 3, WAGTAIL_SITE_NAME = "mysite") do
        s = bk_delete_setup()
        # test_confirm_delete_scenario_3
        total = 3 + sum(p -> count(get_descendants(p)), s.to_delete)
        r = post(s.c, s.url, Dict("confirm_site_name" => "random"))
        @test r.status == 200
        @test length(cms_messages(s.c, r)) == 1
        @test occursin("This action will delete <b>$total</b> pages in total.", text(r))
        @test occursin("Please type <b>mysite</b> to confirm.", text(r))
        @test occursin("<input type=\"text\" name=\"confirm_site_name\"", text(r))
        @test all(p -> bk_exists(Page, p.id), s.to_delete)
        @test all(g -> bk_exists(Page, g.id), vcat(values(s.grandchildren)...))
        # test_confirm_delete_scenario_4
        r = post(s.c, s.url, Dict("confirm_site_name" => "mysite"))
        @test r.status == 302 && Juango.getheader(r, "Location") == s.explore_url
        @test !any(p -> bk_exists(Page, p.id), s.to_delete)
        @test !any(g -> bk_exists(Page, g.id), vcat(values(s.grandchildren)...))
    end
end

# --- test_bulk_move.py --------------------------------------------------------------------------------------------------

"Wagtail's TestBulkMove setUp: sections A, B and C, two pages to move in C, and an unpublished page with a child."
function bk_move_setup()
    root_page = get(objects(Page); id = 2)
    section_a = add_child!(root_page, bk_simple("Section A", "section-a", "hello"))
    section_b = add_child!(root_page, bk_simple("Section B", "section-b", "hello"))
    section_c = add_child!(root_page, bk_simple("Section C", "section-c", "hello"))
    test_page_a = add_child!(section_a, bk_simple("Hello world!", "hello-world-a", "hello"))
    test_page_b = add_child!(section_c, bk_simple("Hello world!", "hello-world-b", "hello"))
    test_page_b_1 = add_child!(section_c, bk_simple("Hello world!", "hello-world-b-1", "hello"))
    test_page_a_1 = add_child!(section_c, bk_simple("Hello world!", "hello-world-a", "hello"))
    unpublished_page = add_child!(root_page, bk_simple("Unpublished", "unpublished", "hello"))
    sub_page = add_child!(unpublished_page, bk_simple("Sub Page", "sub-page", "child"))
    unpublish!(unpublished_page); unpublish!(sub_page)
    to_move = [test_page_b, test_page_b_1]
    c = Client()
    user = cms_login(c)
    (; c, user, root_page, section_a, section_b, section_c, test_page_a, test_page_b, test_page_b_1, test_page_a_1,
     unpublished_page, to_move, url = bk_page_url("move", to_move))
end
bk_edit_link(p, title = p.title) = "<li><a href=\"$(JuangoCMS.admin_url("edit"; page_id = p.id))\" target=\"_blank\" rel=\"noreferrer\">$title</a>"

@testset "wagtail test_bulk_move: TestBulkMove" begin
    cms_block() do
        s = bk_move_setup()
        # test_bulk_move
        r = get(s.c, s.url)
        @test r.status == 200
        @test occursin("<p>Are you sure you want to move these pages?</p>", bk_html(r))
        @test occursin(bk_edit_link(s.test_page_b, "Hello world!"), bk_html(r))
        # test_bulk_move_destination_not_allowed
        page = add_child!(s.root_page, CT.BusinessChild(; title = "Section no child", slug = "section-no-child"))
        r = post(s.c, s.url, Dict("chooser" => string(page.id)))
        @test occursin("<p>The following pages cannot be moved to $(page.title)</p>", bk_html(r))
        @test all(p -> occursin(bk_edit_link(p), bk_html(r)), s.to_move)
        # test_bulk_move_slug_already_taken
        add_child!(s.section_b, bk_simple("Hello world!", "hello-world-b", "hello"))
        add_child!(s.section_b, bk_simple("Hello world!", "hello-world-b-1", "hello"))
        r = post(s.c, s.url, Dict("chooser" => string(s.section_b.id)))
        @test occursin("<p>The following pages cannot be moved due to duplicate slugs</p>", bk_html(r))
        @test all(p -> occursin(bk_edit_link(p), bk_html(r)), s.to_move)
    end
    cms_block() do
        s = bk_move_setup()
        # test_bulk_move_bad_permissions
        bk_demote!(s.c, s.user)
        r = get(s.c, s.url)
        @test r.status == 200
        @test occursin("<p>You don't have permission to move these pages</p>", bk_html(r))
        @test all(p -> occursin("<li>$(p.title)</li>", bk_html(r)), s.to_move)
        @test !occursin("<form action=\"$(s.url)\" method=\"POST\"", bk_html(r))
    end
    cms_block() do
        s = bk_move_setup()
        # test_user_without_bulk_delete_permission_can_move
        user = fixture_user("siteeditor")
        force_login!(s.c, user)
        @test !can_delete(page_permissions(s.test_page_b, user))
        @test get(s.c, bk_page_url("move", [s.unpublished_page])).status == 200
    end
    cms_block() do
        s = bk_move_setup()
        # test_bulk_move_triggers_signals (Wagtail's mock `called_with` assertions are always true: they check the handlers ran;
        # page_moved is Wagtail's post_page_move)
        calls, pre_calls = Any[], Any[]
        rec = (sender; instance, url_path_before, url_path_after, kw...) -> (push!(calls, (sender, instance.id, url_path_before, url_path_after)); nothing)
        pre_rec = (sender; instance, url_path_before, url_path_after, kw...) -> (push!(pre_calls, (sender, instance.id, url_path_before, url_path_after)); nothing)
        connect!(page_moved, rec); connect!(JuangoCMS.pre_page_move, pre_rec)
        try
            post(s.c, s.url, Dict("chooser" => string(s.section_b.id)))
        finally
            disconnect!(page_moved, rec); disconnect!(JuangoCMS.pre_page_move, pre_rec)
        end
        @test (CT.SimplePage, s.test_page_b.id, "/home/section-c/hello-world-b/", "/home/section-b/hello-world-b/") in pre_calls
        @test (CT.SimplePage, s.test_page_b_1.id, "/home/section-c/hello-world-b-1/", "/home/section-b/hello-world-b-1/") in pre_calls
        @test (CT.SimplePage, s.test_page_b.id, "/home/section-c/hello-world-b/", "/home/section-b/hello-world-b/") in calls
        @test (CT.SimplePage, s.test_page_b_1.id, "/home/section-c/hello-world-b-1/", "/home/section-b/hello-world-b-1/") in calls
    end
    cms_block() do
        s = bk_move_setup()
        # test_before_bulk_move_hook
        r = with_hook(() -> post(s.c, s.url, Dict("chooser" => string(s.section_b.id))), "before_bulk_action", bk_hook("move", [p.id for p in s.to_move]))
        @test r.status == 200 && text(r) == "Overridden!"
        @test all(p -> get_parent(bk_reload(p)).id == s.section_c.id, s.to_move)
        # test_after_bulk_move_hook
        r = with_hook(() -> post(s.c, s.url, Dict("chooser" => string(s.section_b.id))), "after_bulk_action", bk_hook("move", [p.id for p in s.to_move]))
        @test r.status == 200 && text(r) == "Overridden!"
        @test all(p -> get_parent(bk_reload(p)).id == s.section_b.id, s.to_move)
    end
    cms_block() do
        s = bk_move_setup()
        # test_bulk_move_with_restricted_parent_page_types
        board_meetings = page_at("/home/events/businessy-events/board-meetings/")
        r = get(s.c, bk_page_url("move", [board_meetings]))
        @test r.status == 200
        @test occursin("<p>Are you sure you want to move these pages?</p>", bk_html(r))
        @test occursin(bk_edit_link(board_meetings, "Board meetings"), bk_html(r))
    end
end

# --- test_bulk_publish.py -----------------------------------------------------------------------------------------------

"Wagtail's TestBulkPublish setUp: four draft children with revisions (the first three to publish), and a draft without one."
function bk_publish_setup()
    root_page = get(objects(Page); id = 2)
    child_pages = Any[add_child!(root_page, bk_simple("Hello world!-$i", "hello-world-$i", "Hello world $(i)!"; live = false)) for i in 1:4]
    to_publish, not_published = child_pages[1:3], child_pages[4:4]
    for (i, p) in enumerate(child_pages)
        p.content = "Hello published world $(i - 1)!"
        save_revision!(p)
    end
    draft = add_child!(root_page, bk_simple("Hello world!-5", "hello-world-5", "Hello published world 5!"; live = false))
    push!(child_pages, draft); push!(to_publish, draft)
    c = Client()
    user = cms_login(c)
    (; c, user, root_page, child_pages, to_publish, not_published, url = bk_page_url("publish", to_publish))
end

@testset "wagtail test_bulk_publish: TestBulkPublish" begin
    cms_block() do
        s = bk_publish_setup()
        # test_publish_view
        r = get(s.c, s.url)
        @test r.status == 200 && "cms/admin/pages/bulk_actions/confirm_bulk_publish.html" in r.templates
        @test occursin("Hello world!-1", text(r))
        # test_publish_descendants_view
        @test !occursin("name=\"include_descendants\"", text(r))
        # test_publish_view_invalid_page_id
        @test get(s.c, JuangoCMS.bulk_url(Page, "publish")).status == 404
        # test_before_publish_page
        r = with_hook(() -> post(s.c, s.url), "before_bulk_action", bk_hook("publish", [p.id for p in s.to_publish]))
        @test r.status == 200 && text(r) == "Overridden!"
        # test_after_publish_page
        r = with_hook(() -> post(s.c, s.url), "after_bulk_action", bk_hook("publish", [p.id for p in s.to_publish]))
        @test r.status == 200 && text(r) == "Overridden!"
        @test all(p -> status_string(bk_reload(p)) == "live", s.to_publish)
    end
    cms_block() do
        s = bk_publish_setup()
        # test_publish_view_bad_permissions
        bk_demote!(s.c, s.user)
        r = get(s.c, s.url)
        @test r.status == 200
        @test occursin("<p>You don't have permission to publish these pages</p>", bk_html(r))
        @test all(p -> occursin("<li>$(p.title)</li>", bk_html(r)), s.to_publish)
    end
    cms_block() do
        s = bk_publish_setup()
        # test_publish_view_post
        calls = bk_signal_calls(page_published) do
            @test post(s.c, s.url).status == 302
        end
        for p in s.to_publish
            pp = bk_reload(p)
            @test pp.live && occursin("Hello published", pp.content)
        end
        @test all(p -> !bk_reload(p).live, s.not_published)
        @test length(calls) == length(s.to_publish)
        for (i, p) in enumerate(s.to_publish)
            @test calls[i][1] === CT.SimplePage && calls[i][2].id == p.id && calls[i][2] isa CT.SimplePage
        end
    end
end

"Wagtail's TestBulkPublishIncludingDescendants setUp: grandchildren with revisions under two of the three to publish."
function bk_publish_desc_setup()
    root_page = get(objects(Page); id = 2)
    child_pages = Any[add_child!(root_page, bk_simple("Hello world!-$i", "hello-world-$i", "Hello world $(i)!"; live = false)) for i in 1:4]
    to_publish, not_published = child_pages[1:3], child_pages[4:4]
    for (i, p) in enumerate(child_pages)
        p.content = "Hello updated world $(i - 1)!"
        save_revision!(p)
    end
    grandchildren = Any[add_child!(to_publish[1], bk_simple("Hello world!-a", "hello-world-a", "Hello world a!"; live = false)),
                        add_child!(to_publish[2], bk_simple("Hello world!-b", "hello-world-b", "Hello world b!"; live = false)),
                        add_child!(to_publish[2], bk_simple("Hello world!-c", "hello-world-c", "Hello world c!"; live = false))]
    for g in grandchildren
        g.content = replace(g.content, "Hello world" => "Hello grandchild")
        save_revision!(g)
    end
    push!(grandchildren, add_child!(to_publish[2], bk_simple("Hello world!-d", "hello-world-d", "Hello grandchild d!"; live = false)))
    c = Client()
    user = cms_login(c)
    (; c, user, to_publish, not_published, grandchildren, url = bk_page_url("publish", to_publish))
end

@testset "wagtail test_bulk_publish: TestBulkPublishIncludingDescendants" begin
    cms_block() do
        s = bk_publish_desc_setup()
        # test_publish_descendants_view
        r = get(s.c, s.url)
        @test r.status == 200 && "cms/admin/pages/bulk_actions/confirm_bulk_publish.html" in r.templates
        @test occursin("name=\"include_descendants\"", text(r))
        # test_publish_include_children_view_post
        @test post(s.c, s.url, Dict("include_descendants" => "on")).status == 302
        for p in s.to_publish
            pp = bk_reload(p)
            @test pp.live && occursin("Hello updated", pp.content)
        end
        @test all(p -> !bk_reload(p).live, s.not_published)
        for g in s.grandchildren
            gg = bk_reload(g)
            @test gg.live && occursin("Hello grandchild", gg.content)
        end
    end
    cms_block() do
        s = bk_publish_desc_setup()
        # test_publish_not_include_children_view_post
        @test post(s.c, s.url, Dict{String,Any}()).status == 302
        for p in s.to_publish
            pp = bk_reload(p)
            @test pp.live && occursin("Hello updated", pp.content)
        end
        @test all(g -> !bk_reload(g).live, s.grandchildren)
    end
end

# --- test_bulk_unpublish.py ---------------------------------------------------------------------------------------------

"Wagtail's TestBulkUnpublish setUp: four live children, the first three to unpublish (grandchildren under two when `descendants`)."
function bk_unpublish_setup(; descendants = false)
    root_page = get(objects(Page); id = 2)
    child_pages = Any[add_child!(root_page, bk_simple("Hello world!-$i", "hello-world-$i", "hello-$i")) for i in 1:4]
    to_unpublish, not_unpublished = child_pages[1:3], child_pages[4:4]
    grandchildren = descendants ? Any[add_child!(to_unpublish[1], bk_simple("Hello world!-a", "hello-world-a", "hello-a")),
                                      add_child!(to_unpublish[2], bk_simple("Hello world!-b", "hello-world-b", "hello-b")),
                                      add_child!(to_unpublish[2], bk_simple("Hello world!-c", "hello-world-c", "hello-c"))] : Any[]
    c = Client()
    user = cms_login(c)
    (; c, user, to_unpublish, not_unpublished, grandchildren, url = bk_page_url("unpublish", to_unpublish))
end

@testset "wagtail test_bulk_unpublish: TestBulkUnpublish" begin
    cms_block() do
        s = bk_unpublish_setup()
        # test_unpublish_view
        r = get(s.c, s.url)
        @test r.status == 200 && "cms/admin/pages/bulk_actions/confirm_bulk_unpublish.html" in r.templates
        # test_unpublish_descendants_view
        @test !occursin("name=\"include_descendants\"", text(r))
        # test_unpublish_view_invalid_page_id
        @test get(s.c, JuangoCMS.bulk_url(Page, "unpublish")).status == 404
        # test_before_unpublish_page
        r = with_hook(() -> post(s.c, s.url), "before_bulk_action", bk_hook("unpublish", [p.id for p in s.to_unpublish]))
        @test r.status == 200 && text(r) == "Overridden!"
        # test_after_unpublish_page
        r = with_hook(() -> post(s.c, s.url), "after_bulk_action", bk_hook("unpublish", [p.id for p in s.to_unpublish]))
        @test r.status == 200 && text(r) == "Overridden!"
        @test all(p -> status_string(bk_reload(p)) == "draft", s.to_unpublish)
    end
    cms_block() do
        s = bk_unpublish_setup()
        # test_unpublish_view_bad_permissions
        bk_demote!(s.c, s.user)
        r = get(s.c, s.url)
        @test r.status == 200
        @test occursin("<p>You don't have permission to unpublish these pages</p>", bk_html(r))
        @test all(p -> occursin("<li>$(p.title)</li>", bk_html(r)), s.to_unpublish)
    end
    cms_block() do
        s = bk_unpublish_setup()
        # test_unpublish_view_post
        calls = bk_signal_calls(page_unpublished) do
            @test post(s.c, s.url).status == 302
        end
        @test all(p -> !bk_reload(p).live, s.to_unpublish)
        @test all(p -> bk_reload(p).live, s.not_unpublished)
        @test length(calls) == length(s.to_unpublish)
        for (i, p) in enumerate(s.to_unpublish)
            @test calls[i][1] === CT.SimplePage && calls[i][2].id == p.id && calls[i][2] isa CT.SimplePage
        end
    end
end

@testset "wagtail test_bulk_unpublish: TestBulkUnpublishIncludingDescendants" begin
    cms_block() do
        s = bk_unpublish_setup(; descendants = true)
        # test_unpublish_descendants_view
        r = get(s.c, s.url)
        @test r.status == 200 && "cms/admin/pages/bulk_actions/confirm_bulk_unpublish.html" in r.templates
        @test occursin("name=\"include_descendants\"", text(r))
        # test_unpublish_include_children_view_post
        @test post(s.c, s.url, Dict("include_descendants" => "on")).status == 302
        @test all(p -> !bk_reload(p).live, s.to_unpublish)
        @test all(p -> bk_reload(p).live, s.not_unpublished)
        @test all(g -> !bk_reload(g).live, s.grandchildren)
    end
    cms_block() do
        s = bk_unpublish_setup(; descendants = true)
        # test_unpublish_not_include_children_view_post
        @test post(s.c, s.url, Dict{String,Any}()).status == 302
        @test all(p -> !bk_reload(p).live, s.to_unpublish)
        @test all(g -> bk_reload(g).live, s.grandchildren)
    end
end

# --- images' and documents' test_bulk_actions/ ----------------------------------------------------------------------------

"Wagtail's get_test_image_file: a white 640×480 PNG."
bk_image_file() = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(640, 480, (255, 255, 255, 255))); content_type = "image/png")
"Wagtail's TestCase without the page fixture: the root collection (made by the migrations there), the superuser logged in."
bk_media_block(f; kw...) = cms_block(; fixture = false, kw...) do
    root = Juango.add_root!(Collection; name = "Root")
    c = Client()
    user = cms_login(c)
    f(c, user, root)
end
"Five images or documents, as Wagtail's setUps (`Image.objects.create(title = ..., file = test_file)`)."
bk_items(@nospecialize(T); collection = nothing) =
    [T === Image ? create(Image; title = "Test image - $i", file = bk_image_file(), (collection === nothing ? (;) : (; collection))...) :
                   create(T; title = "Test document - $i", (collection === nothing ? (;) : (; collection))...) for i in 1:5]
bk_tags(o) = sort([t.name for t in Juango.tags_for(o)])

for (T, noun, nouns, dir, index) in ((Image, "image", "images", "images", "images_index"), (Document, "document", "documents", "documents", "documents_index"))
    @testset "wagtail $(dir) test_bulk_delete: Test$(nameof(T))BulkDeleteView" begin
        bk_media_block() do c, user, root
            items = bk_items(T)
            url = bk_url(T, "delete"; ids = [i.pk for i in items], next = JuangoCMS.admin_url(index))
            # test_simple
            r = get(c, url)
            @test r.status == 200 && "cms/admin/$dir/bulk_actions/confirm_bulk_delete.html" in r.templates
            # test_usage_link: no usage counts (the reference index)
            # test_delete_get_with_protected_reference, test_delete_post_with_protected_reference: no reference index
            # test_delete_with_limited_permissions
            bk_demote!(c, user)
            r = get(c, url)
            @test r.status == 200
            @test occursin("<p>You don't have permission to delete these $nouns</p>", bk_html(r))
            @test all(i -> occursin("<li>$(i.title)</li>", bk_html(r)), items)
            @test post(c, url).status == 302
            @test all(i -> bk_exists(T, i.id), items)
        end
        bk_media_block() do c, user, root
            items = bk_items(T)
            url = bk_url(T, "delete"; ids = [i.pk for i in items], next = JuangoCMS.admin_url(index))
            # test_delete
            @test post(c, url).status == 302
            @test !any(i -> bk_exists(T, i.id), items)
        end
    end
    @testset "wagtail $(dir) test_bulk_add_tags: TestBulkAddTags" begin
        bk_media_block() do c, user, root
            items = bk_items(T)
            url = bk_url(T, "add_tags"; ids = [i.id for i in items])
            post_data = Dict("tags" => "first,second")
            # test_simple
            r = get(c, url)
            @test r.status == 200 && "cms/admin/$dir/bulk_actions/confirm_bulk_add_tags.html" in r.templates
            # test_add_tags_with_limited_permissions
            u = bk_demote!(c, user)
            r = get(c, url)
            @test r.status == 200
            @test occursin("<p>You don't have permission to add tags to these $nouns</p>", bk_html(r))
            @test all(i -> occursin("<li>$(i.title)</li>", bk_html(r)), items)
            post(c, url, post_data)
            @test all(i -> isempty(bk_tags(get(objects(T); id = i.id))), items)
            # test_add_tags
            u.is_superuser = true; save!(u); force_login!(c, reload_user(u))
            @test post(c, url, post_data).status == 302
            @test all(i -> bk_tags(get(objects(T); id = i.id)) == ["first", "second"], items)
        end
    end
    @testset "wagtail $(dir) test_bulk_add_to_collection: TestBulkAdd$(titlecase(nouns))ToCollection" begin
        bk_media_block() do c, user, root
            dest = add_child!(root; name = "Destination")
            items = bk_items(T)
            url = bk_url(T, "add_to_collection"; ids = [i.id for i in items])
            post_data = Dict("collection" => string(dest.id))
            # test_simple
            r = get(c, url)
            @test r.status == 200 && "cms/admin/$dir/bulk_actions/confirm_bulk_add_to_collection.html" in r.templates
            # test_add_to_collection_with_limited_permissions
            u = bk_demote!(c, user)
            r = get(c, url)
            @test r.status == 200
            @test occursin("<p>You don't have permission to add these $nouns to a collection</p>", bk_html(r))
            @test all(i -> occursin("<li>$(i.title)</li>", bk_html(r)), items)
            post(c, url, post_data)
            @test all(i -> get(objects(T); id = i.id).collection_id == root.id, items)
            # test_add_to_collection
            u.is_superuser = true; save!(u); force_login!(c, reload_user(u))
            @test post(c, url, post_data).status == 302
            @test all(i -> get(objects(T); id = i.id).collection_id == dest.id, items)
        end
    end
    @testset "wagtail $(dir) test_bulk_add_to_collection: TestBulkAddAll$(titlecase(nouns))ToCollection" begin
        bk_media_block() do c, user, root
            dest = add_child!(root; name = "Destination")
            items = bk_items(T)
            url = bk_url(T, "add_to_collection"; ids = ["all"])
            post_data = Dict("collection" => string(dest.id))
            # test_simple
            r = get(c, url)
            @test r.status == 200 && "cms/admin/$dir/bulk_actions/confirm_bulk_add_to_collection.html" in r.templates
            # test_add_all_to_collection
            @test post(c, url, post_data).status == 302
            @test all(i -> get(objects(T); id = i.id).collection_id == dest.id, items)
        end
        bk_media_block() do c, user, root
            dest = add_child!(root; name = "Destination")
            items = bk_items(T)
            url = bk_url(T, "add_to_collection"; ids = ["all"])
            # test_add_all_to_collection_with_limited_permissions
            other = add_child!(root; name = "Other")
            g = create(Juango.Group; name = "cmstest Other Collection Editors")
            create(GroupCollectionPermission; group = g, collection = other,
                   permission = get(objects(Juango.Permission); content_type = get_for_model(T), codename = "change_$noun"))
            u = bk_demote!(c, user)
            Juango.add!(u.groups, g)
            force_login!(c, reload_user(u))
            other_item = T === Image ? create(Image; title = "Test image - other", file = bk_image_file(), collection = other) :
                                       create(T; title = "Test document - other", collection = other)
            r = get(c, url)
            @test r.status == 200
            @test occursin(other_item.title, bk_html(r))
            @test !any(i -> occursin("<li>$(i.title)</li>", bk_html(r)), items)
            post(c, url, Dict("collection" => string(dest.id)))
            @test all(i -> get(objects(T); id = i.id).collection_id == root.id, items)
        end
    end
end

# The listings' footers (images' and documents' test_admin_views.py)
@testset "wagtail images/documents test_admin_views: test_bulk_action_rendered, TestBulkActionsColumn" begin
    bk_media_block() do c, user, root
        bk_items(Image); bk_items(Document)
        for index in ("images_index", "documents_index")
            # test_bulk_action_rendered (Wagtail's bulk-actions.js: JuangoCMS's listing script is inline in the page)
            h = text(get(c, JuangoCMS.admin_url(index)))
            buttons = collect(eachmatch(r"<button[^>]*formaction=\"([^\"]*)\"[^>]*data-bulk-action-button", h))
            @test !isempty(buttons)
            @test all(m -> !occursin("next=", m.captures[1]), buttons)
        end
        # TestBulkActionsColumn (the footer's `childOf`, the current collection's, which "Select all" acts on)
        test_collection = add_child!(root; name = "Test Collection")
        # test_get_header_context_data_with_current_collection
        r = get(c, JuangoCMS.admin_url("images_index"); data = Dict("collection_id" => test_collection.id))
        @test any(e -> e["name"] == "childOf" && string(e["value"]) == string(test_collection.id), r.context["bulk_actions_extra"])
        # test_get_header_context_data_without_current_collection
        r = get(c, JuangoCMS.admin_url("images_index"))
        @test !any(e -> e["name"] == "childOf", r.context["bulk_actions_extra"])
    end
end

# --- snippets' test_bulk_actions/ -----------------------------------------------------------------------------------------

"Wagtail's TestSnippetDeleteView setUp: five full-featured snippets, the superuser logged in."
function bk_snippet_setup()
    snippets = [create(ST.FullFeaturedSnippet; text = "Title-$i") for i in 1:5]
    c, u = sn_login()
    (; c, u, snippets, url = bk_url(ST.FullFeaturedSnippet, "delete"; ids = [sn_quote(s) for s in snippets]))
end
bk_snippets_left(s) = sort(collect(values_list(filter(objects(ST.FullFeaturedSnippet); pk__in = [x.pk for x in s.snippets]), :pk; flat = true)))
bk_snippet_hook(s) = function (req, at, instances, v)
    @test req isa Juango.Request
    @test at == "delete"
    @test Set(i.pk for i in instances) == Set(x.pk for x in s.snippets)
    @test v isa BulkActionView && v.action.action_type == "delete"
    HttpResponse("Overridden!")
end
bk_delete_snippet_hook(s) = function (req, instances)
    @test req isa Juango.Request
    @test Set(i.pk for i in instances) == Set(x.pk for x in s.snippets)
    HttpResponse("Overridden!")
end

@testset "wagtail snippets test_bulk_delete: TestSnippetDeleteView (hooks, custom permissions)" begin
    sn_block() do
        s = bk_snippet_setup()
        all_pks = sort([x.pk for x in s.snippets])
        # test_delete_with_custom_permissions
        s.u.first_name = "[FORBIDDEN]"; s.u.last_name = "Joe"; save!(s.u)
        force_login!(s.c, reload_user(s.u))
        r = get(s.c, s.url)
        @test r.status == 200
        @test occursin("<p>You don't have permission to delete these full-featured snippets</p>", bk_html(r))
        @test all(x -> occursin("<li>$(x.text)</li>", bk_html(r)), s.snippets)
        @test post(s.c, s.url).status == 302
        @test bk_snippets_left(s) == all_pks
        s.u.first_name = ""; s.u.last_name = ""; save!(s.u)
        force_login!(s.c, reload_user(s.u))
        # test_before_bulk_action_hook_get
        r = with_hook(() -> get(s.c, s.url), "before_bulk_action", (args...) -> HttpResponse("Overridden!"))
        @test r.status == 200 && text(r) != "Overridden!"
        @test bk_snippets_left(s) == all_pks
        # test_before_bulk_action_hook_post
        r = with_hook(() -> post(s.c, s.url), "before_bulk_action", bk_snippet_hook(s))
        @test r.status == 200 && text(r) == "Overridden!"
        @test bk_snippets_left(s) == all_pks
        # test_before_delete_snippet_hook_get
        r = with_hook(() -> get(s.c, s.url), "before_delete_snippet", bk_delete_snippet_hook(s))
        @test r.status == 200 && text(r) == "Overridden!"
        @test bk_snippets_left(s) == all_pks
        # test_before_delete_snippet_hook_post
        r = with_hook(() -> post(s.c, s.url), "before_delete_snippet", bk_delete_snippet_hook(s))
        @test r.status == 200 && text(r) == "Overridden!"
        @test bk_snippets_left(s) == all_pks
        # test_after_bulk_action_hook
        r = with_hook(() -> post(s.c, s.url), "after_bulk_action", bk_snippet_hook(s))
        @test r.status == 200 && text(r) == "Overridden!"
        @test isempty(bk_snippets_left(s))
    end
    sn_block() do
        s = bk_snippet_setup()
        # test_after_delete_snippet_hook
        r = with_hook(() -> post(s.c, s.url), "after_delete_snippet", bk_delete_snippet_hook(s))
        @test r.status == 200 && text(r) == "Overridden!"
        @test isempty(bk_snippets_left(s))
    end
    # TestProtectedBulkDeleteView: no reference index (protected references aren't checked before deleting)
end

"Wagtail's testapp DisableBulkAction (registered by its wagtail_hooks for FullFeaturedSnippet only)."
const BK_DISABLE_ACTION = BulkAction("disable"; display_name = "Disable", aria_label = "Disable selected full-featured snippets",
                                     models = Any[ST.FullFeaturedSnippet], execute = (v, objs) -> (length(objs), 0))

@testset "wagtail snippets test_custom_models: TestCustomModels" begin
    sn_block() do
        with_hook("register_bulk_action", BK_DISABLE_ACTION) do
            c, _ = sn_login()
            ffs = [create(ST.FullFeaturedSnippet; text = "Title-$i") for i in 1:5]
            adverts = [create(CT.Advert; text = "Title-$i") for i in 1:5]
            # test_action_shown_for_custom_models
            r = get(c, sn_url(ST.FullFeaturedSnippet, "list"))
            @test r.status == 200 && occursin("Disable selected full-featured snippets", text(r))
            # test_action_confirmation_accessible_for_custom_models
            r = get(c, bk_url(ST.FullFeaturedSnippet, "disable"; ids = [x.pk for x in ffs]))
            @test r.status == 200 && "cms/admin/bulk_actions/confirmation/base.html" in r.templates
            # test_action_not_shown_for_other_models
            r = get(c, sn_url(CT.Advert, "list"))
            @test r.status == 200 && !occursin("Disable selected full-featured snippets", text(r))
            # test_action_confirmation_inaccessible_for_other_models
            r = get(c, bk_url(CT.Advert, "disable"; ids = [x.pk for x in adverts]))
            @test r.status == 404
        end
    end
end
