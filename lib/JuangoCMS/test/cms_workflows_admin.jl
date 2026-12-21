# The workflows' admin (src/admin/workflows.jl: Wagtail's wagtail.admin.views.workflows, the page editor's workflow
# actions, the task action views, the dashboard's panels and the workflow reports), with Wagtail's own tests ported from
# wagtail/admin/tests/test_workflows.py, for pages. Wagtail's test classes are the testsets, their test methods comments;
# each method runs in a block of its own. Left out, each noted where it would be: Wagtail's markup (breadcrumbs, Stimulus
# controllers and data attributes, the status side panel's exact HTML: JuangoCMS's editor shows the same texts in its own
# markup), the snippet variants of the classes (BaseSnippetWorkflowTests: cms_snippets_workflows.jl has
# wagtail/snippets/tests/test_workflows.py's),
# ordering, search and pagination of the listings, and mock.patch.
# julia --project=test lib/JuangoCMS/test/cms_workflows_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(WF_SETUP_DONE) || include(joinpath(@__DIR__, "cms_workflows_setup.jl"))

# --- helpers --------------------------------------------------------------------------------------------------------------

"Wagtail's `delete_existing_workflows()`."
function wf_delete_existing_workflows()
    delete!(objects(WorkflowPage)); delete!(objects(WorkflowContentType)); delete!(objects(WorkflowState))
    delete!(objects(WorkflowTask)); delete!(objects(Workflow))
    for T in Any[GroupApprovalTask, WT.SimpleTask, WT.UserApprovalTask]
        delete!(objects(T))
    end
    delete!(objects(CMSTask))
end

"""
Wagtail's initial data (0001_initial's root and home pages; 0002_initial_data's and later migrations' page permissions of
"Moderators" (add, change, publish, lock, unlock) and "Editors" (add, change) on the root, and both groups' admin access).
"""
function wf_initial_pages_and_permissions!()
    root = first(filter(objects(Page); depth = 1))
    if root === nothing
        root = Juango.add_root!(Page; title = "Root", slug = "root", live = true)
    end
    home = first(filter(objects(Page); depth = 2))
    home === nothing && (home = add_child!(root, Page(; title = "Welcome to your new Wagtail site!", slug = "home", live = true)))
    mods, eds = wf_group("Moderators"), wf_group("Editors")
    for pt in ("add", "change", "publish", "lock", "unlock")
        grant_page_permission!(mods, root, pt)
    end
    for pt in ("add", "change")
        grant_page_permission!(eds, root, pt)
    end
    access = get(objects(Juango.Permission); codename = "access_admin")
    Juango.add!(mods.permissions, access); Juango.add!(eds.permissions, access)
    (; root, home)
end

"Log a user in (Wagtail's `self.login(user)`)."
wf_login!(c, u) = (force_login!(c, u); u)
wf_html(r) = text(r)
wf_rjson(r) = Juango.JSON.parse(text(r))
wf_location(r) = Juango.getheader(r, "Location")
wf_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"The messages of a request (after following its redirects, the page it went to)."
wf_messages(c, r) = cms_messages(c, r)
"The mail outbox's messages whose subject has all the words."
wf_mails(words...) = [m for m in Juango.outbox if all(w -> occursin(w, m.subject), words)]
wf_addresses(ms) = [a for m in ms for a in m.to]

"""
A block of Wagtail's BasePageWorkflowTests: users "submitter" (an editor), "moderator" (a moderator) and "superuser"; a
workflow "test_workflow" of group approval tasks for Moderators (`tasks` of them, "test_task_1", ...); and the page
"Hello world!" under the home page, assigned to the workflow. `f(t)` gets them; the client is logged in as the submitter.
"""
function wf_page_workflow_block(f; tasks::Int = 2, kw...)
    wf_block(; kw...) do
        wf_delete_existing_workflows()
        pages = wf_initial_pages_and_permissions!()
        submitter = wf_user("submitter"; email = "submitter@email.com")
        Juango.add!(submitter.groups, wf_group("Editors"))
        moderator = wf_user("moderator"; email = "moderator@email.com")
        Juango.add!(moderator.groups, wf_group("Moderators"))
        superuser = wf_user("superuser"; email = "superuser@email.com", superuser = true)
        c = Client()
        wf_login!(c, submitter)
        workflow = create(Workflow; name = "test_workflow")
        ts = Any[]
        for i in 1:tasks
            t = create(GroupApprovalTask; name = "test_task_$i")
            Juango.set!(t.groups, collect(filter(objects(Juango.Group); name = "Moderators")))
            create(WorkflowTask; workflow = workflow, task_id = t.id, sort_order = i)
            push!(ts, t)
        end
        object = add_child!(pages.home, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = false,
                                                    has_unpublished_changes = true))
        create(WorkflowPage; workflow = workflow, page = object)
        f((; c, submitter, moderator, superuser, workflow, tasks = ts, task_1 = ts[1], task_2 = tasks > 1 ? ts[2] : nothing,
             object, root = pages.root, home = pages.home))
    end
end
"An alternate page (Wagtail's `setup_object(alternate=True)`), assigned to the workflow."
function wf_alternate_object(t)
    o = add_child!(t.home, CT.SimplePage(; title = "Goodbye world!", slug = "goodbye-world", content = "hello", live = false,
                                        has_unpublished_changes = true))
    create(WorkflowPage; workflow = t.workflow, page = o)
    o
end
"Wagtail's `self.post(action, data)`: the edit form posted with `action-<action>`."
function wf_post(t, action, data = Dict{String,String}(); object = t.object, kw...)
    o = wf_reload(object)
    d = Dict{String,String}("title" => o.title, "slug" => o.slug, "content" => something(o.content, ""), "action-$action" => "True")
    merge!(d, data)
    post(t.c, wf_url("edit"; page_id = o.id), d; kw...)
end
"Wagtail's `self.workflow_action(action, data)` (and `approve`, `reject`): the task action view posted (followed)."
function wf_workflow_action(t, action, data = Dict{String,String}(); headers = Dict{String,String}(), follow = true)
    ts = current_workflow_task_state(wf_reload(t.object))
    post(t.c, wf_url("workflow_action"; page_id = t.object.id, action_name = action, task_state_id = ts.id), data; headers = headers, follow = follow)
end
wf_approve(t, data = Dict{String,String}(); kw...) = wf_workflow_action(t, "approve", data; kw...)
wf_reject(t, data = Dict{String,String}(); kw...) = wf_workflow_action(t, "reject", data; kw...)
const WF_XHR = Dict("X-Requested-With" => "XMLHttpRequest")
"The final URL of a followed response (Wagtail's assertRedirects with follow=True)."
wf_final_url(r) = (ch = r.context isa AbstractDict ? get(r.context, "__redirect_chain__", nothing) : nothing; ch === nothing || isempty(ch) ? nothing : first(last(ch)))
wf_page_edit_url(t) = wf_url("edit"; page_id = t.object.id)

# --- TestWorkflowMenus ----------------------------------------------------------------------------------------------------

@testset "TestWorkflowMenus" begin
    function menus(f; kw...)
        wf_block(; kw...) do
            wf_initial_pages_and_permissions!()
            c = Client(); admin = wf_user("admin"; superuser = true); wf_login!(c, admin)
            editor = wf_user("editor"); Juango.add!(editor.groups, wf_group("Editors"))
            f(c, editor)
        end
    end
    # test_workflow_settings_and_reports_menus_are_shown_to_admin (Wagtail's menu is JSON: here the sidebar's links)
    menus() do c, editor
        h = wf_html(get(c, "/admin/"))
        @test occursin("href=\"/admin/workflows/list/\"", h)
        @test occursin("href=\"/admin/workflows/tasks/index/\"", h)
        @test occursin("href=\"/admin/reports/workflow/\"", h)
        @test occursin("href=\"/admin/reports/workflow_tasks/\"", h)
    end
    # test_workflow_settings_menus_are_not_shown_to_editor
    menus() do c, editor
        wf_login!(c, editor)
        h = wf_html(get(c, "/admin/"))
        @test !occursin("href=\"/admin/workflows/list/\"", h)
        @test !occursin("href=\"/admin/workflows/tasks/index/\"", h)
        @test occursin("href=\"/admin/reports/workflow/\"", h)
        @test occursin("href=\"/admin/reports/workflow_tasks/\"", h)
    end
    # test_workflow_menus_are_hidden_when_workflows_are_disabled
    menus(; WAGTAIL_WORKFLOW_ENABLED = false) do c, editor
        h = wf_html(get(c, "/admin/"))
        @test !occursin("href=\"/admin/workflows/list/\"", h)
        @test !occursin("href=\"/admin/workflows/tasks/index/\"", h)
        @test !occursin("href=\"/admin/reports/workflow/\"", h)
        @test !occursin("href=\"/admin/reports/workflow_tasks/\"", h)
    end
end

# --- the workflows' and tasks' views --------------------------------------------------------------------------------------

"The setUp of the workflow and task views' tests: a superuser logged in, an editor, and a moderator with `perms` (codenames)."
function wf_views_block(f; perms = String[], kw...)
    wf_block(; kw...) do
        wf_delete_existing_workflows()
        pages = wf_initial_pages_and_permissions!()
        c = Client(); user = wf_user("admin"; superuser = true); wf_login!(c, user)
        editor = wf_user("editor"; email = "editor@email.com"); Juango.add!(editor.groups, wf_group("Editors"))
        moderator = wf_user("moderator"; email = "moderator@email.com")
        mods = wf_group("Moderators"); Juango.add!(moderator.groups, mods)
        for p in perms
            Juango.add!(mods.permissions, get(objects(Juango.Permission); codename = p))
        end
        f((; c, user, editor, moderator, root = pages.root, home = pages.home))
    end
end
const WF_DENIED = "Sorry, you do not have permission to access this area."

@testset "TestWorkflowsIndexView" begin
    # test_simple
    wf_views_block(; perms = ["add_workflow"]) do t
        r = get(t.c, wf_url("workflows_index"))
        @test r.status == 200 && "cms/admin/workflows/index.html" in r.templates
        @test occursin("There are no enabled workflows.", wf_html(r))
        create(Workflow; name = "test_workflow", active = true)
        r = get(t.c, wf_url("workflows_index"))
        @test r.status == 200 && "cms/admin/workflows/index.html" in r.templates
        @test !occursin("There are no enabled workflows.", wf_html(r))
        @test occursin("test_workflow", wf_html(r))
    end
    # test_multiple_snippets_assigned_to_workflow: (the listing's "Used by" column counts snippet types)
    wf_views_block(; perms = ["add_workflow"]) do t
        w = create(Workflow; name = "test_workflow", active = true)
        create(WorkflowContentType; workflow = w, content_type = get_for_model(ST.FullFeaturedSnippet))
        create(WorkflowContentType; workflow = w, content_type = get_for_model(WT.ModeratedModel))
        r = get(t.c, wf_url("workflows_index"))
        @test occursin("2 snippet types", wf_html(r))
    end
    # test_deactivated (Wagtail's active filter markup left out)
    wf_views_block(; perms = ["add_workflow"]) do t
        create(Workflow; name = "test_workflow", active = false)
        r = get(t.c, wf_url("workflows_index") * "?show_disabled=true")
        @test r.status == 200
        @test !occursin("No workflows have been created.", wf_html(r))
        @test occursin("test_workflow", wf_html(r))
        @test occursin("<span class=\"status\">Disabled</span>", wf_html(r))
        @test occursin("name=\"show_disabled\" value=\"true\" checked", wf_html(r))
        r = get(t.c, wf_url("workflows_index"))
        @test r.status == 200
        @test occursin("There are no enabled workflows.", wf_html(r))
    end
    # test_permissions
    wf_views_block(; perms = ["add_workflow"]) do t
        wf_login!(t.c, t.editor)
        r = get(t.c, wf_url("workflows_index"))
        @test r.status == 302
        @test WF_DENIED in wf_messages(t.c, r)
        wf_login!(t.c, t.moderator)
        @test get(t.c, wf_url("workflows_index")).status == 200
    end
    # test_num_queries, test_ordering, test_search, test_search_results, test_pagination: (left out: listing features)
end

"The workflow form's POST (Wagtail's: the tasks formset, the pages formset and the content types)."
function wf_workflow_post_data(name, task_ids, page_ids; content_types = Int[], extra_page::Bool = true)
    d = Dict{String,Any}("name" => name, "active" => "on", "workflow_tasks-TOTAL_FORMS" => string(length(task_ids)),
                         "workflow_tasks-INITIAL_FORMS" => "0", "pages-TOTAL_FORMS" => string(length(page_ids) + extra_page),
                         "pages-INITIAL_FORMS" => "0")
    for (i, tid) in enumerate(task_ids)
        d["workflow_tasks-$(i-1)-task"] = string(tid); d["workflow_tasks-$(i-1)-id"] = ""
        d["workflow_tasks-$(i-1)-ORDER"] = string(i); d["workflow_tasks-$(i-1)-DELETE"] = ""
    end
    for (i, pid) in enumerate(page_ids)
        d["pages-$(i-1)-page"] = string(pid); d["pages-$(i-1)-DELETE"] = ""
    end
    extra_page && (d["pages-$(length(page_ids))-page"] = ""; d["pages-$(length(page_ids))-DELETE"] = "")
    isempty(content_types) || (d["content_types"] = [string(x) for x in content_types])
    d
end

@testset "TestWorkflowsCreateView" begin
    function setup(f)
        wf_views_block(; perms = ["add_workflow"]) do t
            task_1 = create(WT.SimpleTask; name = "first_task")
            task_2 = create(WT.SimpleTask; name = "second_task")
            snippet = create(ST.FullFeaturedSnippet; text = "foo")
            f((; t..., task_1, task_2, snippet, snippet_ct = get_for_model(ST.FullFeaturedSnippet)))
        end
    end
    # test_get (Wagtail's template is create.html, with formset markup: here form.html, the formsets' inputs)
    setup() do t
        r = get(t.c, wf_url("workflows_add"))
        @test r.status == 200 && "cms/admin/workflows/form.html" in r.templates
        @test occursin("name=\"pages-TOTAL_FORMS\"", wf_html(r))
    end
    # test_post
    setup() do t
        r = post(t.c, wf_url("workflows_add"), wf_workflow_post_data("test_workflow", [t.task_1.id, t.task_2.id], [t.root.id];
                                                                     content_types = [t.snippet_ct.id]))
        @test r.status == 302 && wf_location(r) == wf_url("workflows_index")
        workflows = filter(objects(Workflow); name = "test_workflow", active = true)
        @test count(workflows) == 1
        workflow = first(workflows)
        @test [x.id for x in workflow_tasks_list(workflow)] == [t.task_1.id, t.task_2.id]
        @test get(objects(WorkflowTask); workflow_id = workflow.id, task_id = t.task_1.id).sort_order == 0
        @test get(objects(WorkflowTask); workflow_id = workflow.id, task_id = t.task_2.id).sort_order == 1
        @test get_workflow(wf_reload(t.root)).id == workflow.id
        @test get_default_workflow(ST.FullFeaturedSnippet).id == workflow.id
        @test get_workflow(t.snippet).id == workflow.id
    end
    # test_permissions
    setup() do t
        wf_login!(t.c, t.editor)
        r = get(t.c, wf_url("workflows_add"))
        @test r.status == 302 && WF_DENIED in wf_messages(t.c, r)
        wf_login!(t.c, t.moderator)
        @test get(t.c, wf_url("workflows_add")).status == 200
    end
    # test_page_already_has_workflow_check
    setup() do t
        workflow = create(Workflow; name = "existing_workflow")
        create(WorkflowPage; workflow = workflow, page = t.root)
        r = post(t.c, wf_url("workflows_add"), wf_workflow_post_data("test_workflow", [t.task_1.id, t.task_2.id], [t.root.id]))
        @test r.status == 200
        @test r.context["errors"]["pages"] == ["This page already has workflow 'existing_workflow' assigned."]
    end
    # test_snippet_already_has_workflow_check
    setup() do t
        workflow = create(Workflow; name = "existing_workflow")
        create(WorkflowContentType; workflow = workflow, content_type = t.snippet_ct)
        r = post(t.c, wf_url("workflows_add"), wf_workflow_post_data("test_workflow", [t.task_1.id, t.task_2.id], [t.root.id];
                                                                     content_types = [t.snippet_ct.id]))
        @test r.status == 200
        @test r.context["errors"]["content_types"] == ["Snippet 'Full-featured snippet' already has workflow 'existing_workflow' assigned."]
    end
end

@testset "TestWorkflowsEditView" begin
    function setup(f)
        wf_views_block(; perms = ["change_workflow"]) do t
            workflow = create(Workflow; name = "workflow_to_edit")
            task_1 = create(WT.SimpleTask; name = "first_task")
            task_2 = create(WT.SimpleTask; name = "second_task")
            inactive_task = create(WT.SimpleTask; name = "inactive_task", active = false)
            workflow_task = create(WorkflowTask; workflow = workflow, task_id = task_1.id, sort_order = 0)
            page = first(order_by(objects(Page), "path"))
            snippet_ct = get_for_model(ST.FullFeaturedSnippet)
            create(WorkflowPage; workflow = workflow, page = page)
            create(WorkflowContentType; workflow = workflow, content_type = snippet_ct)
            f((; t..., workflow, task_1, task_2, inactive_task, workflow_task, page, snippet_ct,
                 get = () -> get(t.c, wf_url("workflows_edit"; pk = workflow.id)),
                 post = d -> post(t.c, wf_url("workflows_edit"; pk = workflow.id), d)))
        end
    end
    # test_get
    setup() do t
        r = t.get()
        @test r.status == 200 && "cms/admin/workflows/form.html" in r.templates
        h = wf_html(r)
        # (the tasks are Wagtail's AdminTaskChooser: the chosen task's id in a hidden input, its name, an edit link and the
        # chooser's button, with no clear link; then a blank one for a new task)
        @test occursin("<div class=\"chooser task-chooser\" data-chooser=\"task\" data-chooser-url=\"" * wf_url("workflows_task_chooser") * "\"", h)
        @test occursin("<input type=\"hidden\" name=\"workflow_tasks-0-task\" id=\"id_workflow_tasks-0-task\" value=\"$(t.task_1.id)\">", h)
        @test occursin("<span class=\"chooser-title\">first_task</span>", h)
        @test occursin("href=\"" * wf_url("workflows_edit_task"; pk = t.task_1.id) * "\" target=\"_blank\">Edit this task</a>", h)
        @test occursin(">Choose another task</button>", h) && occursin(">Choose a task</button>", h)
        @test occursin("<div class=\"chooser task-chooser blank\"", h) && occursin("name=\"workflow_tasks-1-task\" id=\"id_workflow_tasks-1-task\" value=\"\"", h)
        @test !occursin("button-secondary chooser-clear", h) && !occursin("second_task", h) && !occursin("inactive_task", h)
    end
    # test_post
    setup() do t
        r = t.post(wf_workflow_post_data("Edited workflow", [t.task_1.id, t.task_2.id], [t.page.id]; content_types = [t.snippet_ct.id]))
        @test r.status == 302 && wf_location(r) == wf_url("workflows_index")
        workflows = filter(objects(Workflow); name = "Edited workflow", active = true)
        @test count(workflows) == 1
        workflow = first(workflows)
        @test [x.id for x in workflow_tasks_list(workflow)] == [t.task_1.id, t.task_2.id]
        @test get(objects(WorkflowTask); workflow_id = workflow.id, task_id = t.task_1.id).sort_order == 0
        @test get(objects(WorkflowTask); workflow_id = workflow.id, task_id = t.task_2.id).sort_order == 1
        @test get_workflow(wf_reload(t.page)).id == workflow.id
        @test get_default_workflow(ST.FullFeaturedSnippet).id == workflow.id
        @test get_workflow(create(ST.FullFeaturedSnippet; text = "foo")).id == workflow.id
    end
    # test_permissions
    setup() do t
        wf_login!(t.c, t.editor)
        r = t.get()
        @test r.status == 302 && WF_DENIED in wf_messages(t.c, r)
        wf_login!(t.c, t.moderator)
        @test t.get().status == 200
    end
    # test_admin_url_finder
    setup() do t
        @test get_edit_url(AdminURLFinder(t.editor), t.workflow) === nothing
        @test get_edit_url(AdminURLFinder(t.moderator), t.workflow) == "/admin/workflows/edit/$(t.workflow.pk)/"
    end
    # test_duplicate_page_check
    setup() do t
        d = wf_workflow_post_data("Edited workflow", [t.task_1.id], [t.page.id, t.page.id])
        r = t.post(d)
        @test r.status == 200
        @test "You cannot assign this workflow to the same page multiple times." in r.context["errors"]["pages"]
    end
    # test_snippet_already_has_workflow_check (another workflow's snippet type)
    setup() do t
        other = create(Workflow; name = "existing_workflow")
        ct2 = get_for_model(WT.ModeratedModel)
        create(WorkflowContentType; workflow = other, content_type = ct2)
        r = t.post(wf_workflow_post_data("Edited workflow", [t.task_1.id], [t.page.id]; content_types = [t.snippet_ct.id, ct2.id]))
        @test r.status == 200
        @test r.context["errors"]["content_types"] == ["Snippet 'Moderated model' already has workflow 'existing_workflow' assigned."]
    end
    # test_render_enable_button_if_workflow_disabled (Wagtail's button with data-w-action-url-value: here a form posting to it)
    setup() do t
        t.workflow.active = false; save!(t.workflow)
        @test occursin("action=\"$(wf_url("workflows_enable"; pk = t.workflow.id))\"", wf_html(t.get()))
    end
    # test_render_enable_button_if_workflow_disabled_minimal_permissions
    setup() do t
        t.user.is_superuser = false; save!(t.user)
        for p in ("access_admin", "add_workflow", "change_workflow")
            Juango.add!(t.user.user_permissions, get(objects(Juango.Permission); codename = p))
        end
        t.workflow.active = false; save!(t.workflow)
        @test occursin("action=\"$(wf_url("workflows_enable"; pk = t.workflow.id))\"", wf_html(t.get()))
    end
    # test_render_enable_button_if_workflow_disabled_no_permissions
    setup() do t
        t.user.is_superuser = false; save!(t.user)
        for p in ("access_admin", "change_workflow")
            Juango.add!(t.user.user_permissions, get(objects(Juango.Permission); codename = p))
        end
        t.workflow.active = false; save!(t.workflow)
        @test !occursin("action=\"$(wf_url("workflows_enable"; pk = t.workflow.id))\"", wf_html(t.get()))
    end
    # test_pages_and_content_types_ignored_if_workflow_disabled
    setup() do t
        t.workflow.active = false; save!(t.workflow)
        delete!(filter(objects(WorkflowPage); workflow_id = t.workflow.id))
        delete!(filter(objects(WorkflowContentType); workflow_id = t.workflow.id))
        r = t.post(wf_workflow_post_data(t.workflow.name, [t.task_1.id, t.task_2.id], [t.page.id]; content_types = [t.snippet_ct.id]))
        @test r.status == 302 && wf_location(r) == wf_url("workflows_index")
        @test !exists(filter(objects(WorkflowPage); workflow_id = t.workflow.id))
        @test !exists(filter(objects(WorkflowContentType); workflow_id = t.workflow.id))
    end
end

@testset "TestRemoveWorkflow" begin
    function setup(f)
        wf_views_block(; perms = ["change_workflow"]) do t
            workflow = create(Workflow; name = "workflow")
            page = first(order_by(objects(Page), "path"))
            create(WorkflowPage; workflow = workflow, page = page)
            f((; t..., workflow, page, post = () -> post(t.c, wf_url("workflows_remove_workflow"; page_pk = page.id, workflow_pk = string(workflow.id)))))
        end
    end
    # test_post
    setup() do t
        t.post()
        @test count(filter(objects(WorkflowPage); workflow_id = t.workflow.id, page_id = t.page.id)) == 0
    end
    # test_no_permissions
    setup() do t
        wf_login!(t.c, t.editor)
        r = t.post()
        @test count(filter(objects(WorkflowPage); workflow_id = t.workflow.id, page_id = t.page.id)) == 1
        @test r.status == 302
    end
    # test_post_with_permission
    setup() do t
        wf_login!(t.c, t.moderator)
        @test t.post().status == 302
    end
end

@testset "TestTaskIndexView" begin
    # test_simple
    wf_views_block(; perms = ["add_cmstask"]) do t
        r = get(t.c, wf_url("workflows_task_index"))
        @test r.status == 200 && "cms/admin/workflows/task_index.html" in r.templates
        @test occursin("There are no enabled tasks.", wf_html(r))
        create(WT.SimpleTask; name = "test_task", active = true)
        r = get(t.c, wf_url("workflows_task_index"))
        @test r.status == 200
        @test !occursin("There are no enabled tasks.", wf_html(r))
        @test occursin("test_task", wf_html(r))
    end
    # test_deactivated
    wf_views_block(; perms = ["add_cmstask"]) do t
        create(CMSTask; name = "test_task", active = false)
        r = get(t.c, wf_url("workflows_task_index") * "?show_disabled=true")
        @test r.status == 200
        @test occursin("test_task", wf_html(r)) && occursin("<span class=\"status\">Disabled</span>", wf_html(r))
        r = get(t.c, wf_url("workflows_task_index"))
        @test occursin("There are no enabled tasks.", wf_html(r))
    end
    # test_permissions
    wf_views_block(; perms = ["add_cmstask"]) do t
        wf_login!(t.c, t.editor)
        r = get(t.c, wf_url("workflows_task_index"))
        @test r.status == 302 && WF_DENIED in wf_messages(t.c, r)
        wf_login!(t.c, t.moderator)
        @test get(t.c, wf_url("workflows_task_index")).status == 200
    end
    # test_task_type_filter_hidden_if_single_task_type: (the test app has three task types: shown)
    wf_views_block(; perms = ["add_cmstask"]) do t
        @test occursin("All types", wf_html(get(t.c, wf_url("workflows_task_index"))))
    end
    # test_ordering, test_search, test_search_results, test_task_type_filter, test_pagination, test_num_queries: (left out)
end

@testset "TestCreateTaskView" begin
    add_url(app, model) = wf_url("workflows_add_task"; app_label = app, model_name = model)
    # test_get
    wf_views_block(; perms = ["add_cmstask"]) do t
        r = get(t.c, add_url("cmstests", "simpletask"))
        @test r.status == 200 && "cms/admin/workflows/task_form.html" in r.templates
    end
    # test_get_with_non_task_model
    wf_views_block(; perms = ["add_cmstask"]) do t
        @test get(t.c, add_url("cmstests", "fullfeaturedsnippet")).status == 404
    end
    # test_get_with_base_task_model
    wf_views_block(; perms = ["add_cmstask"]) do t
        @test get(t.c, add_url("cms", "cmstask")).status == 404
    end
    # test_post
    wf_views_block(; perms = ["add_cmstask"]) do t
        r = post(t.c, add_url("cmstests", "simpletask"), Dict("name" => "test_task", "active" => "on"))
        @test r.status == 302 && wf_location(r) == wf_url("workflows_task_index")
        tasks = filter(objects(CMSTask); name = "test_task", active = true)
        @test count(tasks) == 1
        @test typeof(specific(first(tasks))) == WT.SimpleTask
    end
    # test_permissions
    wf_views_block(; perms = ["add_cmstask"]) do t
        wf_login!(t.c, t.editor)
        r = get(t.c, add_url("cmstests", "simpletask"))
        @test r.status == 302 && WF_DENIED in wf_messages(t.c, r)
        wf_login!(t.c, t.moderator)
        @test get(t.c, add_url("cmstests", "simpletask")).status == 200
    end
end

@testset "TestSelectTaskTypeView" begin
    # test_get
    wf_views_block() do t
        r = get(t.c, wf_url("workflows_select_task_type"))
        @test r.status == 200 && "cms/admin/workflows/select_task_type.html" in r.templates
        h = wf_html(r)
        @test occursin("Group approval task", h) && occursin("Simple task", h)
        @test occursin(wf_url("workflows_add_task"; app_label = "cms", model_name = "groupapprovaltask"), h)
        @test occursin(wf_url("workflows_add_task"; app_label = "cmstests", model_name = "simpletask"), h)
        # (the task types' descriptions)
        @test occursin("Members of the chosen Wagtail Groups can approve this task", h)
    end
    # test_get_single_task_type: (mock.patch of get_task_types: left out)
end

@testset "TestTaskChooserView" begin
    tc_templates = "cms/admin/workflows/task_chooser/"
    function setup(f)
        wf_block() do
            c = Client(); wf_login!(c, wf_user("hl-tc-admin"; superuser = true))
            create(GroupApprovalTask; name = "Enabled foo")
            create(GroupApprovalTask; name = "Disabled foo", active = false)
            f(c)
        end
    end
    post_data() = Dict("create-task-name" => "Editor approval task", "create-task-groups" => string(wf_group("Editors").id))
    setup() do c
        # test_get
        r = get(c, wf_url("workflows_task_chooser"))
        @test r.status == 200
        @test tc_templates * "chooser.html" in r.templates
        # (the "select task type" view in the "new" tab)
        @test tc_templates * "includes/select_task_type.html" in r.templates
        @test tc_templates * "includes/results.html" in r.templates
        @test !(tc_templates * "includes/create_form.html" in r.templates)
        @test !r.context["search_form"]["is_searching"]
        # (only the active tasks)
        @test [t.name for t in r.context["tasks"].object_list] == ["Enabled foo", "Moderators approval"]

        # test_search
        r = get(c, wf_url("workflows_task_chooser_results") * "?q=foo")
        @test r.status == 200
        @test tc_templates * "includes/results.html" in r.templates && !(tc_templates * "chooser.html" in r.templates)
        @test r.context["search_form"]["is_searching"]
        @test r.context["query_string"] == "foo"
        @test [t.name for t in r.context["tasks"].object_list] == ["Enabled foo"]

        # test_pagination (only the results template)
        r = get(c, wf_url("workflows_task_chooser_results") * "?p=2")
        @test r.status == 200
        @test tc_templates * "includes/results.html" in r.templates && !(tc_templates * "chooser.html" in r.templates)
        @test !r.context["search_form"]["is_searching"]

        # test_get_with_create_model_selected
        r = get(c, wf_url("workflows_task_chooser_create") * "?create_model=cms.GroupApprovalTask")
        @test r.status == 200
        @test tc_templates * "includes/create_form.html" in r.templates
        @test !(tc_templates * "includes/select_task_type.html" in r.templates)
        # test_get_with_non_task_create_model_selected
        @test get(c, wf_url("workflows_task_chooser_create") * "?create_model=cms.Page").status == 404
        # test_get_with_base_task_create_model_selected (CMSTask is a subclass of itself)
        @test get(c, wf_url("workflows_task_chooser_create") * "?create_model=cms.CMSTask").status == 404
        # test_get_with_single_task_model, test_post_with_single_task_model: (mock.patch of get_task_types: the test app
        # has three task types)
    end
    setup() do c
        # test_post_with_create_model_selected
        r = post(c, wf_url("workflows_task_chooser_create") * "?create_model=cms.GroupApprovalTask", post_data())
        @test r.status == 200
        task = get(objects(CMSTask); name = "Editor approval task", active = true)
        @test wf_rjson(r) == Dict("step" => "task_chosen",
                                  "result" => Dict("id" => task.id, "name" => "Editor approval task", "edit_url" => wf_url("workflows_edit_task"; pk = task.id)))
    end
    setup() do c
        # test_post_without_create_model_selected
        r = post(c, wf_url("workflows_task_chooser_create"), post_data())
        @test r.status == 400
        @test !Juango.exists(filter(objects(CMSTask); name = "Editor approval task", active = true))
        # test_post_with_non_task_create_model_selected
        r = post(c, wf_url("workflows_task_chooser_create") * "?create_model=cms.Page", post_data())
        @test r.status == 404
        @test !Juango.exists(filter(objects(CMSTask); name = "Editor approval task", active = true))
        # test_post_with_base_task_create_model_selected
        r = post(c, wf_url("workflows_task_chooser_create") * "?create_model=cms.CMSTask", post_data())
        @test r.status == 404
        @test !Juango.exists(filter(objects(CMSTask); name = "Editor approval task", active = true))
    end
end

@testset "TestTaskChooserChosenView" begin
    wf_block() do
        wf_delete_existing_workflows()
        c = Client(); wf_login!(c, wf_user("hl-tc-admin"; superuser = true))
        task = create(WT.SimpleTask; name = "test_task")
        # test_get
        r = get(c, wf_url("workflows_task_chosen"; task_id = task.id))
        @test r.status == 200
        @test startswith(Juango.getheader(r, "Content-Type"), "application/json")
        @test wf_rjson(r) == Dict("result" => Dict("edit_url" => wf_url("workflows_edit_task"; pk = task.id), "id" => task.id, "name" => "test_task"),
                                  "step" => "task_chosen")
    end
end

@testset "TestEditTaskView" begin
    function setup(f)
        wf_views_block(; perms = ["change_cmstask"]) do t
            task = create(GroupApprovalTask; name = "test_task")
            f((; t..., task, get = () -> get(t.c, wf_url("workflows_edit_task"; pk = task.id)),
                 post = d -> post(t.c, wf_url("workflows_edit_task"; pk = task.id), d)))
        end
    end
    # test_get
    setup() do t
        r = t.get()
        @test r.status == 200 && "cms/admin/workflows/task_form.html" in r.templates
        # (the name is read-only when editing: Wagtail's admin_form_readonly_on_edit_fields)
        @test !occursin("name=\"name\"", wf_html(r)) && occursin("name=\"groups\"", wf_html(r))
    end
    # test_post
    setup() do t
        mods = wf_group("Moderators")
        r = t.post(Dict("groups" => [string(mods.id)], "name" => "Edited task", "active" => "on"))
        @test r.status == 302 && wf_location(r) == wf_url("workflows_task_index")
        task = get(objects(GroupApprovalTask); id = t.task.id)
        @test task.name == "test_task"           # (the name doesn't change)
        @test collect(values_list(task.groups, :id; flat = true)) == [mods.id]
    end
    # test_permissions
    setup() do t
        wf_login!(t.c, t.editor)
        r = t.get()
        @test r.status == 302 && WF_DENIED in wf_messages(t.c, r)
        wf_login!(t.c, t.moderator)
        @test t.get().status == 200
    end
    # test_render_enable_button_if_task_disabled
    setup() do t
        t.task.active = false; save!(t.task)
        @test occursin("action=\"$(wf_url("workflows_enable_task"; pk = t.task.id))\"", wf_html(t.get()))
    end
    # test_render_enable_button_if_task_disabled_minimal_permissions
    setup() do t
        t.user.is_superuser = false; save!(t.user)
        for p in ("access_admin", "add_cmstask", "change_cmstask")
            Juango.add!(t.user.user_permissions, get(objects(Juango.Permission); codename = p))
        end
        t.task.active = false; save!(t.task)
        @test occursin("action=\"$(wf_url("workflows_enable_task"; pk = t.task.id))\"", wf_html(t.get()))
    end
    # test_render_enable_button_if_task_disabled_no_permissions
    setup() do t
        t.user.is_superuser = false; save!(t.user)
        for p in ("access_admin", "change_cmstask")
            Juango.add!(t.user.user_permissions, get(objects(Juango.Permission); codename = p))
        end
        t.task.active = false; save!(t.task)
        @test !occursin("action=\"$(wf_url("workflows_enable_task"; pk = t.task.id))\"", wf_html(t.get()))
    end
    # test_admin_url_finder
    setup() do t
        @test get_edit_url(AdminURLFinder(t.editor), t.task) === nothing
        @test get_edit_url(AdminURLFinder(t.moderator), t.task) == "/admin/workflows/tasks/edit/$(t.task.pk)/"
    end
end

# --- the page editor's workflow actions -----------------------------------------------------------------------------------

# --- wagtail/admin/tests/pages/test_create_page.py's workflow tests (TestPageCreation) -----------------------------------

@testset "TestPageCreation workflows" begin
    # (Wagtail's TestPageCreation: its fixture, the superuser logged in, the home page as `root_page`)
    block(f; kw...) = wf_block(; fixture = true, kw...) do
        c = Client(); cms_login(c)
        f(c, get(objects(Page); id = 2), wf_url("add"; app = "cmstests", model = "simplepage", parent_page_id = 2))
    end
    # test_workflow_buttons_not_shown_when_workflow_disabled
    block(; WAGTAIL_WORKFLOW_ENABLED = false) do c, root_page, add_url
        r = get(c, add_url)
        @test r.status == 200
        @test !occursin("value=\"Submit to Moderators approval\"", wf_html(r))
    end
    # test_create_simplepage_post_submit
    block() do c, root_page, add_url
        wf_user("cm-moderator"; email = "moderator@email.com", superuser = true)     # (a moderator user for testing email)
        r = post(c, add_url, Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world", "action-submit" => "Submit"))
        page = specific(get(filter(objects(Page); path__startswith = root_page.path); slug = "hello-world"))
        # Should be redirected to explorer
        @test r.status == 302 && wf_location(r) == wf_url("explore"; parent_page_id = root_page.id)
        @test page.title == "New page!"
        @test page isa CT.SimplePage
        @test page.live == false
        @test page.first_published_at === nothing
        # The page should now be in moderation
        @test current_workflow_state(page).status == "in_progress"
    end
    # test_display_moderation_button_by_default (Wagtail's icon in the button left out)
    block() do c, root_page, add_url
        r = get(c, add_url)
        @test occursin("<button type=\"submit\" name=\"action-submit\" value=\"Submit to Moderators approval\" class=\"button\">Submit to Moderators approval</button>", wf_html(r))
    end
    # test_hide_moderation_button
    block(; WAGTAIL_WORKFLOW_ENABLED = false) do c, root_page, add_url
        r = get(c, add_url)
        @test !occursin("Submit to Moderators approval</button>", wf_html(r))
    end
end

@testset "TestSubmitPageToWorkflow" begin
    block(f; kw...) = wf_page_workflow_block(; kw...) do t
        save_revision!(t.object)                     # (Ensure a revision exists)
        f(t)
    end
    # test_submit_for_approval_creates_states
    block() do t
        wf_post(t, "submit")
        workflow_state = current_workflow_state(wf_reload(t.object))
        @test typeof(workflow_state) == WorkflowState
        @test workflow_state.workflow_id == t.workflow.id
        @test workflow_state.status == "in_progress"
        @test workflow_state.requested_by_id == t.submitter.id
        task_state = workflow_state.current_task_state
        @test typeof(task_state) == TaskState
        @test specific(task_state.task).id == t.task_1.id
        @test task_state.status == "in_progress"
    end
    # test_submit_for_approval_changes_status_in_status_side_panel_meta (JuangoCMS's status: "draft", "in moderation")
    block() do t
        r = get(t.c, wf_page_edit_url(t))
        @test occursin(">draft<", wf_html(r))
        wf_post(t, "submit")
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test occursin("(" * current_workflow_task(wf_reload(t.object)).name * ")", h)       # (the task it was sent to)
        @test occursin(">in moderation<", h) && !occursin(">draft<", h)
    end
    # test_submit_for_approval_changes_lock_status
    block() do t
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test count("Unlocked", h) == 1
        @test count("Anyone can edit this page", h) == 1
        @test !occursin("Locked by workflow", h)
        @test !occursin("Only reviewers can edit and approve the page", h)
        @test !occursin(wf_url("lock"; page_id = t.object.id), h)
        wf_post(t, "submit")
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test count("Locked by workflow", h) == 1
        @test count("Only reviewers can edit and approve the page", h) == 1
        @test !occursin("Unlocked", h) && !occursin("Anyone can edit this page", h)
        @test !occursin(wf_url("unlock"; page_id = t.object.id), h)
    end
    # test_can_manual_lock_while_in_workflow
    block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.moderator)
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test count("Unlocked", h) == 1
        @test count("Reviewers can edit this page – lock it to prevent other reviewers from editing", h) == 1
        @test count(wf_url("lock"; page_id = t.object.id), h) == 1
        @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the page", h)
        @test !occursin(wf_url("unlock"; page_id = t.object.id), h)
    end
    # test_can_unlock_manual_lock_while_in_workflow (Wagtail's unlock link is in its message banner too: here once)
    block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.moderator)
        post(t.c, wf_url("lock"; page_id = t.object.id))
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test count("Only you can make changes while the page is locked", h) == 1
        @test count(wf_url("unlock"; page_id = t.object.id), h) == 1
        @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the page", h)
        @test !occursin(wf_url("lock"; page_id = t.object.id) * "\"", h)
    end
    # test_can_unlock_other_users_manual_lock_while_in_workflow
    block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.moderator)
        post(t.c, wf_url("lock"; page_id = t.object.id))
        wf_login!(t.c, t.superuser)
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test count("Locked by another user", h) == 1
        @test count("Only moderator can make changes while the page is locked", h) == 1
        @test count(wf_url("unlock"; page_id = t.object.id), h) == 1
        @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the page", h)
    end
    # test_cannot_unlock_other_users_manual_lock_while_in_workflow
    block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.superuser)
        post(t.c, wf_url("lock"; page_id = t.object.id))
        wf_login!(t.c, t.moderator)
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test count("Locked by another user", h) == 1
        @test count("Only superuser can make changes while the page is locked", h) == 1
        @test !occursin(wf_url("unlock"; page_id = t.object.id), h)
        @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the page", h)
    end
    # test_workflow_action_menu_items (Wagtail's disabled save button: here the "is locked" note and no save button)
    block() do t
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test occursin("Save draft", h) && occursin("Submit to test_workflow", h)
        @test !occursin("Cancel workflow", h) && !occursin("Restart workflow", h)
        @test !occursin("Approve", h) && !occursin("Request changes", h)
        wf_post(t, "submit")
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test !occursin("Save draft", h) && !occursin("Submit to test_workflow", h)
        @test occursin("Cancel workflow", h) && !occursin("Restart workflow", h)
        @test !occursin("Approve", h) && !occursin("Request changes", h)
        @test occursin("This page is locked", h)
        wf_login!(t.c, t.moderator)
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test occursin("Save draft", h) && occursin("Cancel workflow", h)
        @test !occursin("Submit to test_workflow", h) && !occursin("Restart workflow", h)
        @test occursin("Approve", h) && occursin("Request changes", h)
        @test !occursin("This page is locked", h)
        wf_reject(t)
        wf_login!(t.c, t.submitter)
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test occursin("Save draft", h) && !occursin("Submit to test_workflow", h)
        @test occursin("Cancel workflow", h) && occursin("Restart workflow", h)
        @test !occursin("Approve", h) && !occursin("Request changes", h)
        r = wf_post(t, "cancel-workflow"; follow = true)
        h = wf_html(r)
        @test occursin("Save draft", h) && occursin("Submit to test_workflow", h)
        @test !occursin("Cancel workflow", h) && !occursin("Restart workflow", h)
        @test !occursin("Approve", h) && !occursin("Request changes", h)
    end
    # test_workflow_action_menu_items_when_reverting (Wagtail's disabled save button: here the "is locked" note)
    block() do t
        old_revision = JuangoCMS.wf_latest_revision(wf_reload(t.object))
        revert_url = wf_url("revisions_revert"; page_id = t.object.id, revision_id = old_revision.id)
        none_of(h) = !occursin("Submit to test_workflow", h) && !occursin("Cancel workflow", h) && !occursin("Restart workflow", h) &&
                     !occursin("Approve", h) && !occursin("Request changes", h)
        # Initial view as the submitter, should only see save button
        h = wf_html(get(t.c, revert_url))
        @test occursin("Replace current draft", h) && none_of(h) && !occursin("This page is locked", h)
        wf_post(t, "submit")                      # (submit for approval)
        # After submit, as a submitter, should only see locked button
        h = wf_html(get(t.c, revert_url))
        @test !occursin("Replace current draft", h) && none_of(h) && occursin("This page is locked", h)
        # After submit, as a moderator, should only see save button
        wf_login!(t.c, t.moderator)
        h = wf_html(get(t.c, revert_url))
        @test occursin("Replace current draft", h) && none_of(h) && !occursin("This page is locked", h)
        wf_reject(t)
        # After reject, as a submitter, should only see save button
        wf_login!(t.c, t.submitter)
        h = wf_html(get(t.c, revert_url))
        @test occursin("Replace current draft", h) && none_of(h) && !occursin("This page is locked", h)
        # After cancel, as a submitter, should only see save button
        wf_post(t, "cancel-workflow")
        h = wf_html(get(t.c, revert_url))
        @test occursin("Replace current draft", h) && none_of(h) && !occursin("This page is locked", h)
    end
    # test_submit_sends_mail
    function sends_mail(t; base_url::Bool = true)
        wf_post(t, "submit")
        @test length(Juango.outbox) == 3
        subject = "The page \"Hello world!\" has been submitted to workflow \"test_workflow\""
        ms = [m for m in Juango.outbox if m.subject == subject]
        @test !isempty(ms)
        @test occursin("The page \"Hello world!\" has been submitted for moderation to workflow \"test_workflow\" by submitter", ms[1].body)
        base_url && @test occursin("http://admin.example.com/admin/", ms[1].body)
    end
    block(; WAGTAILADMIN_BASE_URL = "http://admin.example.com") do t
        sends_mail(t)
    end
    # test_submit_sends_html_mail
    block(; WAGTAILADMIN_BASE_URL = "http://admin.example.com", WAGTAILADMIN_NOTIFICATION_USE_HTML = true) do t
        sends_mail(t)
    end
    # test_submit_sends_mail_without_base_url
    block(; WAGTAILADMIN_BASE_URL = nothing) do t
        sends_mail(t; base_url = false)
    end
    # test_submit_sends_html_mail_without_base_url
    block(; WAGTAILADMIN_BASE_URL = nothing, WAGTAILADMIN_NOTIFICATION_USE_HTML = true) do t
        sends_mail(t; base_url = false)
    end
    # test_email_send_error: (mock.patch of the email backend: left out)
    # test_resume_rejected_workflow
    block() do t
        start_workflow!(t.workflow, t.object, t.submitter)
        workflow_state = current_workflow_state(wf_reload(t.object))
        approve_task!(workflow_state.current_task_state; user = t.superuser)
        workflow_state = wf_reload(workflow_state)
        reject_task!(workflow_state.current_task_state; user = t.superuser)
        workflow_state = wf_reload(workflow_state)
        @test specific(workflow_state.current_task_state.task).id == t.task_2.id
        @test workflow_state.status == "needs_changes"
        wf_post(t, "submit")
        workflow_state = wf_reload(workflow_state)
        @test workflow_state.status == "in_progress"
        @test specific(workflow_state.current_task_state.task).id == t.task_2.id
    end
    # test_restart_rejected_workflow
    block() do t
        start_workflow!(t.workflow, t.object, t.submitter)
        workflow_state = current_workflow_state(wf_reload(t.object))
        approve_task!(workflow_state.current_task_state; user = t.superuser)
        workflow_state = wf_reload(workflow_state)
        reject_task!(workflow_state.current_task_state; user = t.superuser)
        workflow_state = wf_reload(workflow_state)
        @test specific(workflow_state.current_task_state.task).id == t.task_2.id
        @test workflow_state.status == "needs_changes"
        wf_post(t, "restart-workflow")
        workflow_state = wf_reload(workflow_state)
        @test workflow_state.status == "cancelled"
        new_workflow_state = current_workflow_state(wf_reload(t.object))
        @test new_workflow_state.status == "in_progress"
        @test specific(new_workflow_state.current_task_state.task).id == t.task_1.id
    end
    # test_cancel_workflow
    block() do t
        start_workflow!(t.workflow, t.object, t.submitter)
        workflow_state = current_workflow_state(wf_reload(t.object))
        @test specific(workflow_state.current_task_state.task).id == t.task_1.id
        @test workflow_state.status == "in_progress"
        r = wf_post(t, "cancel-workflow"; follow = true)
        workflow_state = wf_reload(workflow_state)
        @test workflow_state.status == "cancelled"
        @test workflow_state.current_task_state.status == "cancelled"
        h = wf_html(r)
        @test !occursin("This page is locked", h)
        @test !occursin("The page could not be saved as it is locked", h)
        @test !occursin("The page could not be saved due to validation errors", h)
        @test !occursin("The page could not be saved due to errors", h)
    end
    # test_email_headers
    block() do t
        wf_post(t, "submit")
        m = Juango.outbox[1]
        @test get(m.headers, "Auto-Submitted", nothing) == "auto-generated"
        @test isempty(m.alternatives)                 # (not multipart)
    end
    # test_html_email_headers
    block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = true) do t
        wf_post(t, "submit")
        m = Juango.outbox[1]
        @test get(m.headers, "Auto-Submitted", nothing) == "auto-generated"
        @test !isempty(m.alternatives)                # (multipart: the HTML too)
    end
end

@testset "TestApproveRejectPageWorkflow" begin
    block(f; tasks = 1, kw...) = wf_page_workflow_block(; tasks = tasks, kw...) do t
        t.submitter.first_name = "Sebastian"; t.submitter.last_name = "Mitter"; save!(t.submitter)
        wf_post(t, "submit")
        wf_login!(t.c, t.moderator)
        f(t)
    end
    wf_state(t) = get(filter(workflow_states(wf_reload(t.object))); requested_by_id = t.submitter.id)
    # test_approve_task_and_workflow (WAGTAIL_FINISH_WORKFLOW_ACTION unset: publishing)
    block() do t
        calls = sn_signal_calls(page_published) do
            r = wf_approve(t, Dict("comment" => "my comment"))
            @test wf_final_url(r) == wf_page_edit_url(t)
        end
        workflow_state = wf_state(t)
        @test workflow_state.status == "approved"
        task_state = workflow_state.current_task_state
        @test task_state.status == "approved"
        @test task_state.comment == "my comment"
        object = wf_reload(t.object)
        @test object.live
        @test !object.has_unpublished_changes
        @test length(calls) == 1
        @test calls[1][1] == CT.SimplePage
        @test calls[1][2].id == object.id && calls[1][2] isa CT.SimplePage
    end
    # test_approve_task_and_workflow_with_ajax
    block() do t
        r = wf_approve(t, Dict("comment" => "my comment"); headers = WF_XHR, follow = false)
        @test wf_rjson(r) == Dict("step" => "success", "redirect" => wf_page_edit_url(t))
        workflow_state = wf_state(t)
        @test workflow_state.status == "approved"
        @test workflow_state.current_task_state.status == "approved"
        @test workflow_state.current_task_state.comment == "my comment"
        object = wf_reload(t.object)
        @test object.live && !object.has_unpublished_changes
    end
    # test_workflow_dashboard_panel (Wagtail's workflow-action.js script left out)
    block() do t
        @test occursin("Awaiting your review", wf_html(get(t.c, wf_url("home"))))
    end
    # test_workflow_action_script_included, test_workflow_action_script_included_without_cancel_confirmation: (Wagtail's scripts)
    # test_workflow_action_get (Wagtail's modal: JSON with the form's HTML)
    block() do t
        ts = current_workflow_task_state(wf_reload(t.object))
        url = wf_url("workflow_action"; page_id = t.object.id, action_name = "approve", task_state_id = ts.id)
        r = get(t.c, url)
        @test r.status == 200
        @test "cms/admin/shared/workflow_action_modal.html" in r.templates
        html = wf_rjson(r)["html"]
        @test occursin("<form action=\"$url\" method=\"POST\" novalidate>", html)
        @test occursin("Comment", html)
    end
    # test_workflow_action_get_custom_template: (get_template_for_action is a method a custom task adds: the hook is there,
    # but a test task overriding it would replace a method for all of the file's tasks)
    # test_workflow_action_view_bad_id
    block() do t
        ts = current_workflow_task_state(wf_reload(t.object))
        r = post(t.c, wf_url("workflow_action"; page_id = 127777777777, action_name = "approve", task_state_id = ts.id))
        @test r.status == 404
    end
    # test_workflow_action_view_not_in_group
    block() do t
        wf_login!(t.c, t.submitter)
        r = wf_approve(t)
        @test wf_final_url(r) == "/admin/"
    end
    # test_workflow_action_view_not_in_moderation
    block() do t
        wf_login!(t.c, t.submitter)
        ts = current_workflow_task_state(wf_reload(t.object))
        post(t.c, wf_page_edit_url(t), Dict("action-cancel-workflow" => "True"))
        wf_login!(t.c, t.moderator)
        r = post(t.c, wf_url("workflow_action"; page_id = t.object.id, action_name = "approve", task_state_id = ts.id); follow = true)
        @test wf_final_url(r) == wf_page_edit_url(t)
        @test occursin("The page &#x27;Hello world!&#x27; is not currently awaiting moderation.", wf_html(r)) ||
              occursin("The page &#39;Hello world!&#39; is not currently awaiting moderation.", wf_html(r))
    end
    # test_edit_view_workflow_cancellation_not_in_group
    block() do t
        wf_login!(t.c, t.submitter)
        r = post(t.c, wf_page_edit_url(t), Dict("action-cancel-workflow" => "True"))
        @test r.status == 200
        @test wf_state(t).status == "cancelled"
    end
    # test_reject_task_and_workflow
    block() do t
        wf_reject(t)
        workflow_state = wf_state(t)
        @test workflow_state.status == "needs_changes"
        @test workflow_state.current_task_state.status == "rejected"
        @test !wf_reload(t.object).live
    end
    # test_reject_task_and_workflow_without_form, test_reject_task_and_workflow_with_invalid_form_ajax: (mock.patch)
    # test_workflow_action_view_rejection_not_in_group
    block() do t
        wf_login!(t.c, t.submitter)
        @test wf_final_url(wf_reject(t)) == "/admin/"
    end
    # test_collect_workflow_action_data_get
    block() do t
        ts = current_workflow_task_state(wf_reload(t.object))
        url = wf_url("collect_workflow_action_data"; page_id = t.object.id, action_name = "approve", task_state_id = ts.id)
        r = get(t.c, url)
        @test r.status == 200 && "cms/admin/shared/workflow_action_modal.html" in r.templates
        html = wf_rjson(r)["html"]
        @test occursin("<form action=\"$url\" method=\"POST\" novalidate>", html)
        @test occursin("Comment", html)
    end
    # test_collect_workflow_action_data_get_custom_template: (as test_workflow_action_get_custom_template)
    # test_collect_workflow_action_data_post
    block() do t
        ts = current_workflow_task_state(wf_reload(t.object))
        r = post(t.c, wf_url("collect_workflow_action_data"; page_id = t.object.id, action_name = "approve", task_state_id = ts.id),
                 Dict("comment" => "This is my comment"))
        @test r.status == 200
        @test wf_rjson(r) == Dict("step" => "success", "cleaned_data" => Dict("comment" => "This is my comment"))
    end
    # test_collect_workflow_action_data_post_invalid_form, ..._ajax: (mock.patch of the form)
    # test_workflow_action_via_edit_view
    block() do t
        wf_post(t, "workflow-action", Dict("title" => "This title was edited while approving", "workflow-action-name" => "approve",
                                           "workflow-action-extra-data" => "{\"comment\": \"my comment\"}"))
        workflow_state = wf_state(t)
        @test workflow_state.status == "approved"
        @test workflow_state.current_task_state.status == "approved"
        @test workflow_state.current_task_state.comment == "my comment"
        @test latest_revision_as_object(wf_reload(t.object)).title == "This title was edited while approving"
    end
    # test_workflow_action_valid_with_cancelled_workflow
    block() do t
        cancel_workflow!(current_workflow_state(wf_reload(t.object)); user = t.superuser)
        revisions_before = count(object_revisions(wf_reload(t.object)))
        r = wf_post(t, "workflow-action", Dict("title" => "Edited Title", "workflow-action-name" => "approve"))
        @test r.status == 200
        @test occursin("Edited Title", wf_html(r))
        @test "The workflow action could not be performed as the workflow state has changed." in wf_messages(t.c, r)
        @test !wf_reload(t.object).live
        @test count(object_revisions(wf_reload(t.object))) == revisions_before
    end
    # test_duplicate_workflow_action_after_workflow_finished
    block() do t
        approve_task!(current_workflow_state(wf_reload(t.object)).current_task_state; user = t.moderator)
        revisions_before = count(object_revisions(wf_reload(t.object)))
        r = wf_post(t, "workflow-action", Dict("workflow-action-name" => "approve"))
        @test r.status == 200
        @test "The workflow action could not be performed as the workflow state has changed." in wf_messages(t.c, r)
        @test wf_reload(t.object).live
        @test count(object_revisions(wf_reload(t.object))) == revisions_before
    end
    function add_second_task(t)
        task_2 = create(GroupApprovalTask; name = "test_task_2")
        Juango.set!(task_2.groups, collect(filter(objects(Juango.Group); name = "Moderators")))
        create(WorkflowTask; workflow = t.workflow, task_id = task_2.id, sort_order = 2)
        task_2
    end
    # test_workflow_action_buttons_include_task_state_id
    block() do t
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        ids = [m.captures[1] for m in eachmatch(r"data-workflow-action-name=\"[^\"]*\" data-workflow-task-state-id=\"(\d+)\"", h)]
        @test !isempty(ids)
        @test all(==(string(current_workflow_task_state(wf_reload(t.object)).pk)), ids)
    end
    # test_workflow_action_with_current_task_state
    block() do t
        task_2 = add_second_task(t)
        task_state = current_workflow_task_state(wf_reload(t.object))
        r = wf_post(t, "workflow-action", Dict("workflow-action-name" => "approve", "workflow-task-state-id" => string(task_state.pk)))
        @test r.status == 302
        @test wf_reload(task_state).status == "approved"
        @test current_workflow_task(wf_reload(t.object)).id == task_2.id
    end
    # test_duplicate_workflow_action_after_task_changed
    block() do t
        task_2 = add_second_task(t)
        stale = current_workflow_task_state(wf_reload(t.object))
        approve_task!(stale; user = t.moderator)
        @test current_workflow_task(wf_reload(t.object)).id == task_2.id
        revisions_before = count(object_revisions(wf_reload(t.object)))
        r = wf_post(t, "workflow-action", Dict("workflow-action-name" => "approve", "workflow-task-state-id" => string(stale.pk)))
        @test r.status == 200
        @test "The workflow action could not be performed as the workflow state has changed." in wf_messages(t.c, r)
        cts = current_workflow_task_state(wf_reload(t.object))
        @test specific(cts.task).id == task_2.id && cts.status == "in_progress"
        @test !wf_reload(t.object).live
        @test count(object_revisions(wf_reload(t.object))) == revisions_before
    end
    # test_workflow_action_on_task_user_cannot_act_on
    block() do t
        other_group = create(Juango.Group; id = 9150, name = "Other reviewers")
        task_2 = create(GroupApprovalTask; name = "test_task_2")
        Juango.set!(task_2.groups, [other_group])
        create(WorkflowTask; workflow = t.workflow, task_id = task_2.id, sort_order = 2)
        stale = current_workflow_task_state(wf_reload(t.object))
        approve_task!(stale; user = t.moderator)
        cts = current_workflow_task_state(wf_reload(t.object))
        @test specific(cts.task).id == task_2.id
        @test isempty(get_actions(task_2, wf_reload(t.object), t.moderator))
        for task_state_id in (nothing, stale.pk, cts.pk)
            data = Dict("workflow-action-name" => "approve")
            task_state_id === nothing || (data["workflow-task-state-id"] = string(task_state_id))
            wf_post(t, "workflow-action", data)
            @test wf_reload(cts).status == "in_progress"
            @test !wf_reload(t.object).live
        end
    end
    # test_approve_workflow_for_incorrect_object
    block() do t
        original = t.object
        other = wf_alternate_object(t)
        task_state = current_workflow_task_state(wf_reload(original))
        r = post(t.c, wf_url("workflow_action"; page_id = other.id, action_name = "approve", task_state_id = task_state.id))
        @test r.status == 404
        @test wf_reload(task_state).status == "in_progress"
    end
end

@testset "TestPageWorkflowReport" begin
    # (and TestPageWorkflowReportResults: the results views, with the header buttons and filters as w-teleport templates)
    function block(f)
        wf_page_workflow_block() do t
            t.submitter.first_name = "Sebastian"; t.submitter.last_name = "Mitter"; save!(t.submitter)
            wf_post(t, "submit")
            wf_login!(t.c, t.moderator)
            ws = get(objects(WorkflowState); object_id = string(t.object.id))
            # (Wagtail freezes the time at 2020-03-31: here the state's own date, as the listing and the files show it)
            local_day = Date(ws.created_at isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(ws.created_at) : ws.created_at)
            f((; t..., listing_date = Dates.format(local_day, "U d, yyyy"), file_date = string(local_day)))
        end
    end
    results_variant(name, results) = results ? name * "_results" : name
    "The header buttons (the page's #w-slim-header-buttons, or the results' teleport template)."
    function header_buttons(h, results)
        sel = results ? "<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#w-slim-header-buttons\" data-w-teleport-mode-value=\"innerHTML\">" :
                        "<div id=\"w-slim-header-buttons\">"
        i = findfirst(sel, h)
        i === nothing ? "" : h[last(i):something(findnext(results ? "</template>" : "</div>\n", h, last(i)), (length(h):length(h)))[1]]
    end
    function drilldown(h, results)
        sel = results ? "<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#filters-drilldown\" data-w-teleport-mode-value=\"innerHTML\">" :
                      "class=\"w-drilldown\""
        i = findfirst(sel, h)
        i === nothing ? "" : h[last(i):end]
    end
    export_links(hb) = [replace(m[1], "&amp;" => "&") for m in eachmatch(r"\.w-dropdown|data-w-action-url-value=\"([^\"]*)\"", hb) if m[1] !== nothing]
    params(results, ps...) = (q = [string(k) * "=" * string(v) for (k, v) in vcat(collect(ps), results ? ["_w_filter_fragment" => "true"] : [])];
                              isempty(q) ? "" : "?" * join(q, "&"))
    for results in (false, true)
        # test_workflow_report
        block() do t
            r = get(t.c, wf_url(results_variant("workflows_report", results)) * params(results))
            @test r.status == 200
            h = wf_html(r)
            @test occursin("Hello world!", h) && occursin("test_workflow", h)
            @test occursin("Sebastian Mitter", h)
            @test occursin(t.listing_date, h)
            # (the breadcrumbs: the page's; Wagtail's results view renders none)
            @test [(b["url"], b["title"]) for b in r.context["breadcrumbs"]] == [("", "Workflows")]
            @test occursin("data-w-breadcrumbs", h) == !results
            hb = header_buttons(h, results)
            m = match(r"<a class=\"[^\"]*w-header-button[^\"]*\" href=\"([^\"]*)\">(?:<svg.*?</svg>)?([^<]*)</a>", hb)
            @test m !== nothing && m[1] == wf_url("workflow_tasks_report") && strip(m[2]) == "By task"
            @test !occursin("w-active-filters", h)
            # (assertPageTitle: Wagtail's "Workflows - Wagtail" title: JuangoCMS's own branding)

            r = get(t.c, wf_url(results_variant("workflow_tasks_report", results)) * params(results))
            @test r.status == 200
            h = wf_html(r)
            @test occursin("Hello world!", h)
            @test [(b["url"], b["title"]) for b in r.context["breadcrumbs"]] == [("", "Workflow tasks")]
            hb = header_buttons(h, results)
            m = match(r"<a class=\"[^\"]*w-header-button[^\"]*\" href=\"([^\"]*)\">(?:<svg.*?</svg>)?([^<]*)</a>", hb)
            @test m !== nothing && m[1] == wf_url("workflows_report") && strip(m[2]) == "By workflow"
            @test !occursin("w-active-filters", h)
        end
        # test_workflow_report_filtered
        block() do t
            for (name, by_other) in (("workflows_report", true), ("workflow_tasks_report", false))
                url = wf_url(results_variant(name, results))
                r = get(t.c, url * params(results, "reviewable" => "true"))
                @test r.status == 200
                h = wf_html(r)
                @test occursin("Hello world!", h)
                if by_other
                    @test occursin("test_workflow", h) && occursin("Sebastian Mitter", h) && occursin(t.listing_date, h)
                end
                # (the export links in the header's dropdown, with the filtered URL)
                filtered_url = url * "?reviewable=true" * (results ? "&_w_filter_fragment=true" : "")
                @test export_links(header_buttons(h, results)) == [filtered_url * "&export=xlsx", filtered_url * "&export=csv"]
                # (the active filter's pill)
                @test occursin(r"<div class=\"w-active-filters\">.*class=\"w-pill__content\""s, h)
                rm = match(r"class=\"w-pill__remove\"[^>]*data-w-swap-src-value=\"([^\"]*)\" data-w-swap-reflect-value=\"([^\"]*)\"", h)
                @test rm !== nothing && !occursin("reviewable", rm[1]) && rm[2] == "true"
                # (the filter in the drilldown)
                dd = drilldown(h, results)
                inputs = [(m[1], m[2] !== nothing) for m in eachmatch(r"<input type=\"radio\" name=\"reviewable\" value=\"([^\"]*)\"( checked)?", dd)]
                @test inputs == [("", false), ("true", true)]
            end
            # (the submitter can't review the task: filtered by reviewable, the state isn't there)
            wf_login!(t.c, t.submitter)
            h = wf_html(get(t.c, wf_url(results_variant("workflows_report", results)) * params(results, "reviewable" => "true")))
            @test !occursin("Hello world!", h) && !occursin("Sebastian Mitter", h) && !occursin(t.listing_date, h)
            h = wf_html(get(t.c, wf_url(results_variant("workflow_tasks_report", results)) * params(results, "reviewable" => "true")))
            @test !occursin("Hello world!", h)
        end
        # test_workflow_report_deleted
        block() do t
            delete!(wf_reload(t.object))
            r = get(t.c, wf_url(results_variant("workflows_report", results)) * params(results))
            @test r.status == 200
            h = wf_html(r)
            @test !occursin("Hello world!", h)
            # (test_workflow is only in the filter, not the results)
            @test count("test_workflow", h) == 1
            @test !occursin("Sebastian Mitter", h) && !occursin(t.listing_date, h)
            r = get(t.c, wf_url(results_variant("workflow_tasks_report", results)) * params(results))
            @test r.status == 200 && !occursin("Hello world!", wf_html(r))
        end
    end
    "A report file's text: the XLSX's cells column by column (as Wagtail's get_file_content), or the CSV."
    file_content(r, format) = format == "xlsx" ?
        (cells = Juango.read_xlsx(Vector{UInt8}(r.body)); join(string(row[j]) for j in 1:maximum(length, cells) for row in cells if j <= length(row))) :
        String(copy(r.body))
    xlsx_dates(r, format) = format == "xlsx" ? join(string(Date(Juango.excel_date(v))) for row in Juango.read_xlsx(Vector{UInt8}(r.body))[2:end] for v in row if v isa Union{Number,Date,DateTime} && !(v isa Bool)) : ""
    # test_workflow_report_export
    block() do t
        for format in ("xlsx", "csv")
            r = post(t.c, wf_url("workflows_report") * "?export=$format")
            content = file_content(r, format)
            @test r.status == 200
            @test occursin("Hello world!", content) && occursin("test_workflow", content) && occursin("submitter", content)
            # (the time: an XLSX date number, a CSV time)
            @test occursin(t.file_date, content * xlsx_dates(r, format))
            r = post(t.c, wf_url("workflow_tasks_report") * "?export=$format")
            @test r.status == 200 && occursin("Hello world!", file_content(r, format))
        end
    end
    # test_workflow_report_filtered_export
    block() do t
        for format in ("xlsx", "csv")
            wf_login!(t.c, t.moderator)
            r = post(t.c, wf_url("workflows_report") * "?reviewable=true&export=$format")
            content = file_content(r, format)
            @test r.status == 200
            @test occursin("Hello world!", content) && occursin("test_workflow", content) && occursin("submitter", content)
            @test occursin(t.file_date, content * xlsx_dates(r, format))
            r = post(t.c, wf_url("workflow_tasks_report") * "?reviewable=true&export=$format")
            @test r.status == 200 && occursin("Hello world!", file_content(r, format))
            # (the submitter can't review the task)
            wf_login!(t.c, t.submitter)
            r = post(t.c, wf_url("workflows_report") * "?reviewable=true&export=$format")
            content = file_content(r, format)
            @test r.status == 200
            @test !occursin("Hello world!", content) && !occursin("submitter", content) && !occursin(t.file_date, content * xlsx_dates(r, format))
            r = post(t.c, wf_url("workflow_tasks_report") * "?reviewable=true&export=$format")
            @test r.status == 200 && !occursin("Hello world!", file_content(r, format))
        end
    end
    # (TestSnippetWorkflowReport and the non-lockable variants: cms_snippets_workflows.jl's snippet workflow tests)
    # (a user who may not edit the page doesn't see it: JuangoCMS's own check)
    block() do t
        other = wf_user("other"); Juango.add!(other.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
        wf_login!(t.c, other)
        r = get(t.c, wf_url("workflows_report"))
        @test !occursin("Hello world!", wf_html(r))
        @test occursin("No pages/snippets have been submitted for moderation yet", wf_html(r))
    end
end

@testset "TestPageNotificationPreferences" begin
    function block(f; kw...)
        wf_page_workflow_block(; tasks = 1, kw...) do t
            moderator2 = wf_user("moderator2"; email = "moderator2@email.com")
            Juango.add!(moderator2.groups, wf_group("Moderators"))
            f((; t..., moderator2))
        end
    end
    for html in (false, true)                         # (and TestPageNotificationPreferencesHTML)
        # test_vanilla_profile
        block() do t
            submitter_profile = get_user_profile(t.submitter)
            @test submitter_profile.rejected_notifications === true && submitter_profile.approved_notifications === true
        end
        # test_submitted_email_notifications_sent
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = true, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            wf_post(t, "submit")
            @test length(Juango.outbox) == 4
            task_emails = wf_mails("task"); task_addresses = wf_addresses(task_emails)
            workflow_emails = wf_mails("workflow"); workflow_addresses = wf_addresses(workflow_emails)
            @test length(task_emails) == 3
            @test t.moderator.email in task_addresses && t.moderator2.email in task_addresses
            @test t.superuser.email in task_addresses
            @test !(t.submitter.email in task_addresses)
            @test length(workflow_emails) == 1
            @test !(t.moderator.email in workflow_addresses) && !(t.moderator2.email in workflow_addresses)
            @test t.superuser.email in workflow_addresses
            @test !(t.submitter.email in workflow_addresses)
            # (the link to the notifications tab of the account page)
            account_notifications_url = JuangoCMS.wf_base_url() * wf_url("account") * "#tab-notifications"
            @test occursin("Edit your notification preferences here: " * account_notifications_url, workflow_emails[1].body)
        end
        # test_submitted_email_notifications_superuser_settings
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = false, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            wf_post(t, "submit")
            @test !(t.superuser.email in wf_addresses(wf_mails("task")))
            @test !(t.superuser.email in wf_addresses(wf_mails("workflow")))
        end
        # test_submit_notification_active_users_only
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = true, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            t.moderator2.is_active = false; save!(t.moderator2)
            t.superuser.is_active = false; save!(t.superuser)
            wf_post(t, "submit")
            @test !(t.moderator2.email in wf_addresses(wf_mails("task")))
            @test !(t.superuser.email in wf_addresses(wf_mails("task")))
            @test !(t.superuser.email in wf_addresses(wf_mails("workflow")))
        end
        # test_submit_notification_preferences_respected
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = true, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            # (moderator2 and the superuser don't want the emails)
            for u in (t.moderator2, t.superuser)
                p = get_user_profile(u); p.submitted_notifications = false; save!(p)
            end
            wf_post(t, "submit")
            workflow_addresses = wf_addresses(wf_mails("workflow"))
            task_addresses = wf_addresses(wf_mails("task"))
            # (only one moderator got a task submitted email)
            @test t.moderator.email in task_addresses && !(t.moderator2.email in task_addresses)
            # (the superuser got neither)
            @test !(t.superuser.email in task_addresses) && !(t.superuser.email in workflow_addresses)
        end
        # test_approved_notifications
        block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            wf_post(t, "submit")
            wf_login!(t.c, t.moderator)
            wf_approve(t)
            ms = wf_mails("workflow", "approved")
            @test length(ms) == 1
            @test t.submitter.email in ms[1].to
        end
        # test_approved_notifications_preferences_respected
        block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            p = get_user_profile(t.submitter); p.approved_notifications = false; save!(p)
            wf_post(t, "submit")
            wf_login!(t.c, t.moderator)
            wf_approve(t)
            @test isempty(wf_mails("workflow", "approved"))
        end
        # test_rejected_notifications
        block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            wf_post(t, "submit")
            wf_login!(t.c, t.moderator)
            wf_reject(t)
            ms = wf_mails("workflow", "rejected")
            @test length(ms) == 1
            @test t.submitter.email in ms[1].to
        end
        # test_rejected_notification_preferences_respected
        block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            p = get_user_profile(t.submitter); p.rejected_notifications = false; save!(p)
            wf_post(t, "submit")
            wf_login!(t.c, t.moderator)
            wf_reject(t)
            @test isempty(wf_mails("workflow", "rejected"))
        end
    end
end

@testset "TestDisableViews" begin
    # test_disable_workflow
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.superuser)
        wf_approve(t)
        r = post(t.c, wf_url("workflows_disable"; pk = t.workflow.id))
        @test r.status == 302
        @test wf_reload(t.workflow).active === false
        states = filter(workflow_states(wf_reload(t.object)); workflow_id = t.workflow.id)
        @test count(filter(states; status = "in_progress")) == 0
        @test count(filter(states; status = "cancelled")) == 1
        @test count(filter(objects(TaskState); workflow_state__workflow_id = t.workflow.id, status = "in_progress")) == 0
    end
    # test_get_disable_workflow_shows_warning
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.superuser)
        wf_approve(t)
        r = get(t.c, wf_url("workflows_disable"; pk = t.workflow.id))
        @test r.status == 200 && "cms/admin/workflows/confirm_disable.html" in r.templates
        @test occursin("This workflow is in progress on 1 page/snippet. Disabling this workflow will cancel moderation on this page/snippet.", wf_html(r))
    end
    # test_get_disable_workflow_no_warning
    wf_page_workflow_block() do t
        wf_login!(t.c, t.superuser)
        r = get(t.c, wf_url("workflows_disable"; pk = t.workflow.id))
        @test r.status == 200 && "cms/admin/workflows/confirm_disable.html" in r.templates
        @test !occursin("This workflow is in progress", wf_html(r))
        @test !occursin("Disabling this workflow will cancel moderation on this page/snippet.", wf_html(r))
    end
    # test_disable_task_view
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.superuser)
        r = get(t.c, wf_url("workflows_disable_task"; pk = t.task_1.id))
        @test "cms/admin/workflows/confirm_disable_task.html" in r.templates
        msg = "This task is in progress on 1 page/snippet. Disabling this task will cause it to be skipped in the moderation workflow and not be listed for selection when editing a workflow."
        @test r.context["warning_message"] == msg
        @test occursin(msg, wf_html(r))
        unused_task = create(GroupApprovalTask; name = "unused_task_3")
        Juango.set!(unused_task.groups, collect(filter(objects(Juango.Group); name = "Moderators")))
        r = get(t.c, wf_url("workflows_disable_task"; pk = unused_task.id))
        @test r.context["warning_message"] === nothing
        @test !occursin("This task is in progress", wf_html(r))
    end
    # test_disable_task
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.superuser)
        r = post(t.c, wf_url("workflows_disable_task"; pk = t.task_1.id))
        @test r.status == 302
        @test get(objects(GroupApprovalTask); id = t.task_1.id).active === false
        states = filter(task_states_for(wf_reload(t.object)); task_id = t.task_1.id)
        @test count(filter(states; status = "in_progress")) == 0
        @test count(filter(states; status = "cancelled")) == 1
        @test specific(current_workflow_state(wf_reload(t.object)).current_task_state.task).id == t.task_2.id
    end
    # test_enable_workflow
    wf_page_workflow_block() do t
        wf_login!(t.c, t.superuser)
        t.workflow.active = false; save!(t.workflow)
        r = post(t.c, wf_url("workflows_enable"; pk = t.workflow.id))
        @test r.status == 302
        @test wf_reload(t.workflow).active === true
    end
    for (codenames, ok) in ((("access_admin", "add_workflow"), true), (("access_admin", "change_workflow"), false))
        # test_enable_workflow_minimal_permissions, test_enable_workflow_no_permissions
        wf_page_workflow_block() do t
            t.superuser.is_superuser = false; save!(t.superuser)
            for p in codenames
                Juango.add!(t.superuser.user_permissions, get(objects(Juango.Permission); codename = p))
            end
            wf_login!(t.c, t.superuser)
            t.workflow.active = false; save!(t.workflow)
            r = post(t.c, wf_url("workflows_enable"; pk = t.workflow.id))
            @test r.status == 302
            @test wf_reload(t.workflow).active === ok
        end
    end
    # test_enable_task
    wf_page_workflow_block() do t
        wf_login!(t.c, t.superuser)
        t.task_1.active = false; save!(t.task_1)
        r = post(t.c, wf_url("workflows_enable_task"; pk = t.task_1.id))
        @test r.status == 302
        @test get(objects(GroupApprovalTask); id = t.task_1.id).active === true
    end
    for (codenames, ok) in ((("access_admin", "add_cmstask"), true), (("access_admin", "change_cmstask"), false))
        # test_enable_task_minimal_permissions, test_enable_task_no_permissions
        wf_page_workflow_block() do t
            t.superuser.is_superuser = false; save!(t.superuser)
            for p in codenames
                Juango.add!(t.superuser.user_permissions, get(objects(Juango.Permission); codename = p))
            end
            wf_login!(t.c, t.superuser)
            t.task_1.active = false; save!(t.task_1)
            r = post(t.c, wf_url("workflows_enable_task"; pk = t.task_1.id))
            @test r.status == 302
            @test get(objects(GroupApprovalTask); id = t.task_1.id).active === ok
        end
    end
end

@testset "TestPageWorkflowPreview" begin
    block(f) = wf_page_workflow_block() do t
        o = wf_reload(t.object)
        o.title = "Not-so-simple object"
        save_revision!(o)
        start_workflow!(t.workflow, wf_reload(t.object), t.submitter)
        wf_login!(t.c, t.moderator)
        f(t)
    end
    preview_url(t, task_id) = wf_url("workflow_preview"; page_id = t.object.id, task_id = task_id)
    # test_preview_workflow
    block() do t
        r = get(t.c, preview_url(t, current_workflow_task(wf_reload(t.object)).id))
        @test r.status == 200
        @test "tests/simple_page.html" in r.templates || any(n -> endswith(n, "simple_page.html"), r.templates)
        @test occursin("Not-so-simple object", wf_html(r))
    end
    # test_preview_workflow_show_edit_link_in_userbar
    block() do t
        r = get(t.c, preview_url(t, current_workflow_task(wf_reload(t.object)).id))
        @test occursin("Edit this page", text(r))
        @test occursin(wf_url("edit"; page_id = t.object.id), text(r))
    end
    # test_preview_workflow_by_submitter
    block() do t
        wf_login!(t.c, t.submitter)
        r = get(t.c, preview_url(t, current_workflow_task(wf_reload(t.object)).id))
        @test r.status == 302 && wf_location(r) == wf_url("home")
    end
    # test_preview_workflow_bad_task_id
    block() do t
        r = get(t.c, preview_url(t, t.task_2.id); follow = true)
        @test wf_final_url(r) == wf_url("home")
        h = wf_html(r)
        @test occursin("is not currently awaiting moderation in task", h) && occursin("test_task_2", h)
        @test occursin("Not-so-simple object", h)
    end
    # test_preview_workflow_nonexistent_ids
    block() do t
        @test get(t.c, preview_url(t, 123)).status == 404
        @test get(t.c, wf_url("workflow_preview"; page_id = 123, task_id = t.task_1.id)).status == 404
    end
end

@testset "TestDashboardWithPages" begin
    block(f) = wf_page_workflow_block() do t
        # (private pages don't break the dashboard: wagtail#10819)
        create(PageViewRestriction; page = t.home, restriction_type = "login")
        f(t)
    end
    # test_dashboard_for_submitter
    block() do t
        wf_post(t, "submit")
        r = get(t.c, wf_url("home"))
        @test r.status == 200 && occursin("Your pages and snippets in a workflow", wf_html(r))
    end
    # test_dashboard_for_moderator
    block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.moderator)
        r = get(t.c, wf_url("home"))
        @test r.status == 200 && occursin("Awaiting your review", wf_html(r))
        @test !occursin("Compare with live version", wf_html(r))
        @test !occursin("Compare with previous version", wf_html(r))
    end
    # test_dashboard_for_moderator_with_previous_revisions
    block() do t
        live_revision = save_revision!(wf_reload(t.object))
        publish!(live_revision)
        previous_revision = save_revision!(wf_reload(t.object))
        wf_post(t, "submit")
        latest = wf_reload(t.object).latest_revision
        wf_login!(t.c, t.moderator)
        r = get(t.c, wf_url("home"))
        @test r.status == 200 && occursin("Awaiting your review", wf_html(r))
        h = wf_html(r)
        live_url = wf_url("revisions_compare"; page_id = t.object.id, revision_id_a = "live", revision_id_b = string(latest.id))
        prev_url = wf_url("revisions_compare"; page_id = t.object.id, revision_id_a = string(previous_revision.id), revision_id_b = string(latest.id))
        @test occursin("<a href=\"$live_url\">Compare with live version</a>", h)
        @test occursin("<a href=\"$prev_url\">Compare with previous version</a>", h)
    end
    # test_dashboard_after_deleting_object_in_moderation
    block() do t
        wf_post(t, "submit")
        delete!(objects(PageViewRestriction))      # (the audit log's view restriction entry fails for a deleted page: see cms_workflows.jl)
        delete!(wf_reload(t.object))
        r = get(t.c, wf_url("home"))
        @test r.status == 200 && !occursin("Your pages and snippets in a workflow", wf_html(r))
        wf_login!(t.c, t.moderator)
        r = get(t.c, wf_url("home"))
        @test r.status == 200 && !occursin("Awaiting your review", wf_html(r))
    end
end

@testset "TestPageWorkflowStatus" begin
    # test_workflow_status_modal: (Wagtail's status modal: here the editor's side panel and the workflow history views)
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test occursin("test_workflow", h) && occursin("test_task_1", h) && occursin("test_task_2", h)
        @test occursin(wf_url("workflow_history"; page_id = t.object.id), h)
        r = get(t.c, wf_url("workflow_history"; page_id = t.object.id))
        @test r.status == 200 && occursin("test_workflow", wf_html(r))
        ws = current_workflow_state(wf_reload(t.object))
        r = get(t.c, wf_url("workflow_history_detail"; page_id = t.object.id, workflow_state_id = ws.id))
        # (the "Tasks" tab: a column for each task, the first one in progress)
        @test r.status == 200 && occursin("<th>test_task_1</th><th>test_task_2</th>", wf_html(r)) && occursin("In progress", wf_html(r))
    end
    # test_workflow_status_modal_task_comments
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        wf_login!(t.c, t.moderator)
        wf_reject(t, Dict("comment" => "This is a test comment."))
        ws = first(workflow_states(wf_reload(t.object)))
        r = get(t.c, wf_url("workflow_history_detail"; page_id = t.object.id, workflow_state_id = ws.id))
        @test occursin("This is a test comment.", wf_html(r))
    end
    # test_workflow_edit_locked_message
    wf_page_workflow_block() do t
        wf_post(t, "submit")
        other = wf_user("someone_else"); Juango.add!(other.groups, wf_group("Editors"))
        wf_login!(t.c, other)
        h = wf_html(get(t.c, wf_page_edit_url(t)))
        @test occursin("This page is awaiting <b>&#39;test_task_1&#39;</b> in the <b>&#39;test_workflow&#39;</b> workflow. Only reviewers for this task can edit the page.", h) ||
              occursin("This page is awaiting <b>'test_task_1'</b> in the <b>'test_workflow'</b> workflow. Only reviewers for this task can edit the page.", h)
    end
    # test_status_through_workflow_cycle, test_status_after_cancel, test_status_after_restart: (Wagtail's status markup)
end

# --- TestCustomWorkflowLockOnTask ------------------------------------------------------------------------------------------

@testset "TestCustomWorkflowLockOnTask" begin
    # (Wagtail's setup_workflow_and_tasks: the workflow's one task is a CustomLockTask)
    block(f) = wf_page_workflow_block() do t
        delete!(filter(objects(WorkflowTask); workflow_id = t.workflow.id))
        task_1 = create(WT.PvCustomLockTask; name = "test_task_1")
        create(WorkflowTask; workflow = t.workflow, task_id = task_1.id, sort_order = 1)
        f(t)
    end
    # test_custom_lock_class
    block() do t
        wf_post(t, "submit")
        r = get(t.c, wf_page_edit_url(t))
        @test occursin("If there is a door, there must be a key", text(r))
        @test workflow_lock(wf_reload(t.object), t.submitter).lock isa WT.PvCustomWorkflowLock
    end
    # test_typeerror_if_custom_lock_class_inherits_basic_locks (JuangoCMS has no BasicLock class: a type that isn't an
    # AbstractWorkflowLock; set after the submission, which Wagtail's mock didn't reach)
    block() do t
        wf_post(t, "submit")
        WT.PV_LOCK_CLASS[] = Dict{String,Any}
        try
            # (the view's error: a 500, the test client not raising it; the lock itself raises)
            @test_throws TypeError workflow_lock(wf_reload(t.object), t.submitter)
            @test get(t.c, wf_page_edit_url(t)).status == 500
        finally
            WT.PV_LOCK_CLASS[] = nothing
        end
    end
end
