# The snippet variants of wagtail/admin/tests/test_workflows.py (BaseSnippetWorkflowTests: the page classes run on a
# snippet's viewset): FullFeaturedSnippet (lockable) and, for the NotLockable / NonLockable classes, ModeratedModel (not
# lockable). Wagtail's test classes are the testsets, their test methods comments; each method runs in a block of its own.
# Ported: TestSubmitSnippetToWorkflow (+NotLockable), TestApproveRejectSnippetWorkflow (+NotLockable),
# TestSnippetWorkflowReport (+Results and the NonLockable variants), TestSnippetNotificationPreferences (+HTML),
# TestDisableViewsWithSnippetWorkflows, TestSnippetWorkflowPreview, TestSnippetWorkflowStatus (+NotLockable),
# TestDashboardWithSnippets (+NonLockable).
# Left out, each noted where it would be: what cms_workflows_admin.jl leaves out of the page classes (Wagtail's markup:
# the status side panel's and the status modal's exact HTML, the disabled save button, the reports' header buttons and
# filter drilldown, which don't depend on the object's model and are tested there; mock.patch). Also
# TestCustomWorkflowLockOnTaskWithSnippets (a task's own `lock_class`).
# julia --project=test lib/JuangoCMS/test/cms_workflows_snippets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(WF_SETUP_DONE) || include(joinpath(@__DIR__, "cms_workflows_setup.jl"))

# --- helpers (al_sw_: cms_workflows_admin.jl's wf_ helpers are in that test file, not the setup) ----------------------------

"Wagtail's `delete_existing_workflows()`."
function al_sw_delete_workflows()
    delete!(objects(WorkflowPage)); delete!(objects(WorkflowContentType)); delete!(objects(WorkflowState))
    delete!(objects(WorkflowTask)); delete!(objects(Workflow))
    for T in Any[GroupApprovalTask, WT.SimpleTask, WT.UserApprovalTask]
        delete!(objects(T))
    end
    delete!(objects(CMSTask))
end
"Wagtail's initial pages and group permissions (as cms_workflows_admin.jl's wf_initial_pages_and_permissions!)."
function al_sw_initial!()
    root = first(filter(objects(Page); depth = 1))
    root === nothing && (root = Juango.add_root!(Page; title = "Root", slug = "root", live = true))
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
al_sw_login!(c, u) = (force_login!(c, u); u)
al_sw_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
al_sw_rjson(r) = Juango.JSON.parse(text(r))
al_sw_mails(words...) = [m for m in Juango.outbox if all(w -> occursin(w, m.subject), words)]
al_sw_addresses(ms) = [a for m in ms for a in m.to]
al_sw_final_url(r) = (ch = r.context isa AbstractDict ? get(r.context, "__redirect_chain__", nothing) : nothing;
                      ch === nothing || isempty(ch) ? nothing : first(last(ch)))
"Whether the HTML has the text with its quotes escaped (`&#x27;` or `&#39;`)."
al_sw_has(h, s) = occursin(replace(s, "'" => "&#x27;"), h) || occursin(replace(s, "'" => "&#39;"), h)
const AL_SW_XHR = Dict("X-Requested-With" => "XMLHttpRequest")
const AL_SW_MODELS = Any[ST.FullFeaturedSnippet, WT.ModeratedModel]
al_sw_suffix(@nospecialize(T), s = "NotLockable") = T === WT.ModeratedModel ? s : ""

"""
A block of Wagtail's BaseSnippetWorkflowTests: users "submitter" (an editor, with change_<model>), "moderator" (a moderator,
with change, publish and lock), "superuser"; a workflow "test_workflow" of group approval tasks (`groups`: the tasks' groups,
"test_task_1", ...) assigned to the model; and the object "Hello world!" of `T`, a draft. The client is logged in as the
submitter. `f(t)` gets them (`model_name` is the model's verbose name).
"""
function al_sw_block(f, @nospecialize(T); groups = ("Moderators", "Moderators"), kw...)
    wf_block(; kw...) do
        al_sw_delete_workflows()
        pages = al_sw_initial!()
        submitter = wf_user("submitter"; email = "submitter@email.com")
        Juango.add!(submitter.groups, wf_group("Editors"))
        moderator = wf_user("moderator"; email = "moderator@email.com")
        Juango.add!(moderator.groups, wf_group("Moderators"))
        superuser = wf_user("superuser"; email = "superuser@email.com", superuser = true)
        c = Client()
        al_sw_login!(c, submitter)
        workflow = create(Workflow; name = "test_workflow")
        ts = Any[]
        for (i, g) in enumerate(groups)
            task = create(GroupApprovalTask; name = "test_task_$i")
            Juango.set!(task.groups, collect(filter(objects(Juango.Group); name = g)))
            create(WorkflowTask; workflow = workflow, task_id = task.id, sort_order = i)
            push!(ts, task)
        end
        object = create(T; text = "Hello world!", live = false, has_unpublished_changes = true)
        create(WorkflowContentType; workflow = workflow, content_type = get_for_model(T; for_concrete_model = false))
        # (the publish and lock permissions: the post-migrate hook's, which cms_snippets_setup.jl ran before
        # cms_workflows_setup.jl registered ModeratedModel)
        create_snippet_permissions!(Any[T])
        name = lowercase(string(nameof(T)))
        perm(code) = first(filter(objects(Juango.Permission); content_type = get_for_model(T), codename = code * "_" * name))
        edit_permission, publish_permission, lock_permission = perm("change"), perm("publish"), perm("lock")
        Juango.add!(submitter.user_permissions, edit_permission)
        Juango.add!(moderator.user_permissions, edit_permission); Juango.add!(moderator.user_permissions, publish_permission)
        lock_permission === nothing || Juango.add!(moderator.user_permissions, lock_permission)
        f((; c, T, model_name = string(Juango.modelmeta(T).verbose_name), submitter, moderator, superuser, workflow, tasks = ts,
             task_1 = ts[1], task_2 = length(ts) > 1 ? ts[2] : nothing, object, home = pages.home, edit_permission, publish_permission))
    end
end
"Wagtail's `get_url(view)`: the snippet viewset's view of the object."
al_sw_obj_url(t, view; kw...) = sn_url(t.T, view, t.object; kw...)
"An alternate object (Wagtail's `setup_object(alternate=True)`)."
al_sw_alternate(t) = create(t.T; text = "Goodbye world!", live = false, has_unpublished_changes = true)
"Wagtail's `self.post(action, data)`: the snippet's edit form posted with `action-<action>`."
function al_sw_post(t, action, data = Dict{String,String}(); kw...)
    o = wf_reload(t.object)
    d = Dict{String,String}("text" => o.text, "action-$action" => "True")
    merge!(d, data)
    post(t.c, al_sw_obj_url(t, "edit"), d; kw...)
end
"Wagtail's `self.workflow_action(action, data)` (and `approve`, `reject`): the viewset's task action view posted (followed)."
function al_sw_action(t, action, data = Dict{String,String}(); headers = Dict{String,String}(), follow = true)
    ts = current_workflow_task_state(wf_reload(t.object))
    post(t.c, al_sw_obj_url(t, "workflow_action"; action_name = action, task_state_id = ts.id), data; headers = headers, follow = follow)
end
al_sw_approve(t, data = Dict{String,String}(); kw...) = al_sw_action(t, "approve", data; kw...)
al_sw_reject(t, data = Dict{String,String}(); kw...) = al_sw_action(t, "reject", data; kw...)

# --- TestSubmitSnippetToWorkflow ------------------------------------------------------------------------------------------

for T in AL_SW_MODELS
    lockable = T === ST.FullFeaturedSnippet
    @testset "TestSubmitSnippetToWorkflow$(al_sw_suffix(T))" begin
        block(f; kw...) = al_sw_block(T; kw...) do t
            save_revision!(t.object)                 # (Ensure a revision exists)
            f(t)
        end
        # test_submit_for_approval_creates_states
        block() do t
            al_sw_post(t, "submit")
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
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin(">draft<", h)
            al_sw_post(t, "submit")
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("(" * current_workflow_task(wf_reload(t.object)).name * ")", h)       # (the task it was sent to)
            @test occursin(">in moderation<", h) && !occursin(">draft<", h)
        end
        if lockable
            # test_submit_for_approval_changes_lock_status ("\"<lock url>": the lock URL is in the unlock one too)
            block() do t
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test count("Unlocked", h) == 1
                @test count("Anyone can edit this $(t.model_name)", h) == 1
                @test !occursin("Locked by workflow", h)
                @test !occursin("Only reviewers can edit and approve the $(t.model_name)", h)
                @test !occursin("\"" * al_sw_obj_url(t, "lock"), h)
                al_sw_post(t, "submit")
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test count("Locked by workflow", h) == 1
                @test count("Only reviewers can edit and approve the $(t.model_name)", h) == 1
                @test !occursin("Unlocked", h) && !occursin("Anyone can edit this $(t.model_name)", h)
                @test !occursin(al_sw_obj_url(t, "unlock"), h)
            end
            # test_can_manual_lock_while_in_workflow
            block() do t
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.moderator)
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test count("Unlocked", h) == 1
                @test count("Reviewers can edit this $(t.model_name) – lock it to prevent other reviewers from editing", h) == 1
                @test count("\"" * al_sw_obj_url(t, "lock"), h) == 1
                @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the $(t.model_name)", h)
                @test !occursin(al_sw_obj_url(t, "unlock"), h)
            end
            # test_can_unlock_manual_lock_while_in_workflow (Wagtail's unlock link is in its message banner too: here once)
            block() do t
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.moderator)
                post(t.c, al_sw_obj_url(t, "lock"))
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test count("Locked by you", h) == 1
                @test count("Only you can make changes while the $(t.model_name) is locked", h) == 1
                @test count(al_sw_obj_url(t, "unlock"), h) == 1
                @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the $(t.model_name)", h)
                @test !occursin("\"" * al_sw_obj_url(t, "lock"), h)
            end
            # test_can_unlock_other_users_manual_lock_while_in_workflow
            block() do t
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.moderator)
                post(t.c, al_sw_obj_url(t, "lock"))
                al_sw_login!(t.c, t.superuser)
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test count("Locked by another user", h) == 1
                @test count("Only moderator can make changes while the $(t.model_name) is locked", h) == 1
                @test count(al_sw_obj_url(t, "unlock"), h) == 1
                @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the $(t.model_name)", h)
                @test !occursin("\"" * al_sw_obj_url(t, "lock"), h)
            end
            # test_cannot_unlock_other_users_manual_lock_while_in_workflow
            block() do t
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.superuser)
                post(t.c, al_sw_obj_url(t, "lock"))
                al_sw_login!(t.c, t.moderator)
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test count("Locked by another user", h) == 1
                @test count("Only superuser can make changes while the $(t.model_name) is locked", h) == 1
                @test !occursin(al_sw_obj_url(t, "unlock"), h)
                @test !occursin("Locked by workflow", h) && !occursin("Only reviewers can edit and approve the $(t.model_name)", h)
                @test !occursin("\"" * al_sw_obj_url(t, "lock"), h)
            end
        else
            # test_submit_for_approval_changes_lock_status (the NotLockable class's: no lock information)
            block() do t
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.moderator)
                h = text(get(t.c, al_sw_obj_url(t, "edit")))
                @test !occursin("Unlocked", h)
                @test !occursin("Anyone can edit this $(t.model_name)", h)
                @test !occursin("Reviewers can edit this $(t.model_name) – lock it to prevent other reviewers from editing", h)
                @test !occursin("Locked by workflow", h)
                @test !occursin("Only reviewers can edit and approve the $(t.model_name)", h)
                @test !occursin("Locked by another user", h)
            end
            # test_can_manual_lock_while_in_workflow, test_can_unlock_manual_lock_while_in_workflow,
            # test_can_unlock_other_users_manual_lock_while_in_workflow, test_cannot_unlock_other_users_manual_lock_while_in_workflow:
            # (skipped by Wagtail: the model is not lockable)
        end
        # test_workflow_action_menu_items (Wagtail's disabled save button: here the lock's note and no save button; the
        # NotLockable class's: the save button stays)
        block() do t
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("Save draft", h) && occursin("Submit to test_workflow", h)
            @test !occursin("Cancel workflow", h) && !occursin("Restart workflow", h)
            @test !occursin("Approve", h) && !occursin("Request changes", h)
            al_sw_post(t, "submit")
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("Save draft", h) == !lockable
            @test !occursin("Submit to test_workflow", h)
            @test occursin("Cancel workflow", h) && !occursin("Restart workflow", h)
            @test !occursin("Approve", h) && !occursin("Request changes", h)
            al_sw_login!(t.c, t.moderator)
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("Save draft", h) && occursin("Cancel workflow", h)
            @test !occursin("Submit to test_workflow", h) && !occursin("Restart workflow", h)
            @test occursin("Approve", h) && occursin("Request changes", h)
            al_sw_reject(t)
            al_sw_login!(t.c, t.submitter)
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("Save draft", h) && !occursin("Submit to test_workflow", h)
            @test occursin("Cancel workflow", h) && occursin("Restart workflow", h)
            @test !occursin("Approve", h) && !occursin("Request changes", h)
            if lockable                                   # (the NotLockable class's test stops here)
                h = text(al_sw_post(t, "cancel-workflow"; follow = true))
                @test occursin("Save draft", h) && occursin("Submit to test_workflow", h)
                @test !occursin("Cancel workflow", h) && !occursin("Restart workflow", h)
                @test !occursin("Approve", h) && !occursin("Request changes", h)
            end
        end
        # test_workflow_action_menu_items_when_reverting (the NotLockable class's: the submitter may still replace the draft)
        block() do t
            old_revision = get(objects(Revision); id = wf_reload(t.object).latest_revision_id)
            revert_url = al_sw_obj_url(t, "revisions_revert"; revision_id = old_revision.id)
            none_of(h) = !occursin("Submit to test_workflow", h) && !occursin("Cancel workflow", h) && !occursin("Restart workflow", h) &&
                         !occursin("Approve", h) && !occursin("Request changes", h)
            h = text(get(t.c, revert_url))
            @test occursin("Replace current draft", h) && none_of(h)
            al_sw_post(t, "submit")
            h = text(get(t.c, revert_url))
            @test occursin("Replace current draft", h) == !lockable && none_of(h)
            al_sw_login!(t.c, t.moderator)
            h = text(get(t.c, revert_url))
            @test occursin("Replace current draft", h) && none_of(h)
            al_sw_reject(t)
            al_sw_login!(t.c, t.submitter)
            h = text(get(t.c, revert_url))
            @test occursin("Replace current draft", h) && none_of(h)
            if lockable
                al_sw_post(t, "cancel-workflow")
                h = text(get(t.c, revert_url))
                @test occursin("Replace current draft", h) && none_of(h)
            end
        end
        # test_submit_sends_mail, test_submit_sends_html_mail, ..._without_base_url
        for (base_url, use_html) in ((true, false), (true, true), (false, false), (false, true))
            block(; WAGTAILADMIN_BASE_URL = base_url ? "http://admin.example.com" : nothing, WAGTAILADMIN_NOTIFICATION_USE_HTML = use_html) do t
                al_sw_post(t, "submit")
                @test length(Juango.outbox) == 3
                subject = "The $(t.model_name) \"Hello world!\" has been submitted to workflow \"test_workflow\""
                ms = [m for m in Juango.outbox if m.subject == subject]
                @test !isempty(ms)
                @test !isempty(ms) && occursin("The $(t.model_name) \"Hello world!\" has been submitted for moderation to workflow \"test_workflow\" by submitter", ms[1].body)
                base_url && @test !isempty(ms) && occursin("http://admin.example.com/admin/", ms[1].body)
            end
        end
        # test_email_send_error: (mock.patch of the email backend: left out)
        # test_resume_rejected_workflow
        block() do t
            start_workflow!(t.workflow, wf_reload(t.object), t.submitter)
            workflow_state = current_workflow_state(wf_reload(t.object))
            approve_task!(workflow_state.current_task_state; user = t.superuser)
            workflow_state = wf_reload(workflow_state)
            reject_task!(workflow_state.current_task_state; user = t.superuser)
            workflow_state = wf_reload(workflow_state)
            @test specific(workflow_state.current_task_state.task).id == t.task_2.id
            @test workflow_state.status == "needs_changes"
            al_sw_post(t, "submit")
            workflow_state = wf_reload(workflow_state)
            @test workflow_state.status == "in_progress"
            @test specific(workflow_state.current_task_state.task).id == t.task_2.id
        end
        # test_restart_rejected_workflow
        block() do t
            start_workflow!(t.workflow, wf_reload(t.object), t.submitter)
            workflow_state = current_workflow_state(wf_reload(t.object))
            approve_task!(workflow_state.current_task_state; user = t.superuser)
            workflow_state = wf_reload(workflow_state)
            reject_task!(workflow_state.current_task_state; user = t.superuser)
            workflow_state = wf_reload(workflow_state)
            @test specific(workflow_state.current_task_state.task).id == t.task_2.id
            @test workflow_state.status == "needs_changes"
            al_sw_post(t, "restart-workflow")
            workflow_state = wf_reload(workflow_state)
            @test workflow_state.status == "cancelled"
            new_workflow_state = current_workflow_state(wf_reload(t.object))
            @test new_workflow_state.status == "in_progress"
            @test specific(new_workflow_state.current_task_state.task).id == t.task_1.id
        end
        # test_cancel_workflow
        block() do t
            start_workflow!(t.workflow, wf_reload(t.object), t.submitter)
            workflow_state = current_workflow_state(wf_reload(t.object))
            @test specific(workflow_state.current_task_state.task).id == t.task_1.id
            @test workflow_state.status == "in_progress"
            r = al_sw_post(t, "cancel-workflow"; follow = true)
            workflow_state = wf_reload(workflow_state)
            @test workflow_state.status == "cancelled"
            @test workflow_state.current_task_state.status == "cancelled"
            h = text(r)
            @test !occursin("This $(t.model_name) is locked", h)
            @test !occursin("The $(t.model_name) could not be saved as it is locked", h)
            @test !occursin("The $(t.model_name) could not be saved due to validation errors", h)
            @test !occursin("The $(t.model_name) could not be saved due to errors", h)
        end
        # test_email_headers, test_html_email_headers
        for use_html in (false, true)
            block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = use_html) do t
                al_sw_post(t, "submit")
                m = Juango.outbox[1]
                @test get(m.headers, "Auto-Submitted", nothing) == "auto-generated"
                @test isempty(m.alternatives) == !use_html          # (multipart: the HTML too)
            end
        end
    end
end

# --- TestApproveRejectSnippetWorkflow -------------------------------------------------------------------------------------

for T in AL_SW_MODELS
    @testset "TestApproveRejectSnippetWorkflow$(al_sw_suffix(T))" begin
        block(f; kw...) = al_sw_block(T; groups = ("Moderators",), kw...) do t
            t.submitter.first_name = "Sebastian"; t.submitter.last_name = "Mitter"; save!(t.submitter)
            al_sw_post(t, "submit")
            al_sw_login!(t.c, t.moderator)
            f(t)
        end
        ws_of(t) = get(filter(workflow_states(wf_reload(t.object))); requested_by_id = t.submitter.id)
        # test_approve_task_and_workflow (WAGTAIL_FINISH_WORKFLOW_ACTION unset: publishing; the published signal)
        block() do t
            calls = sn_signal_calls(JuangoCMS.published) do
                r = al_sw_approve(t, Dict("comment" => "my comment"))
                @test al_sw_final_url(r) == al_sw_obj_url(t, "edit")
            end
            workflow_state = ws_of(t)
            @test workflow_state.status == "approved"
            task_state = workflow_state.current_task_state
            @test task_state.status == "approved"
            @test task_state.comment == "my comment"
            object = wf_reload(t.object)
            @test object.live
            @test !object.has_unpublished_changes
            @test length(calls) == 1
            @test !isempty(calls) && calls[1][1] == T
            @test !isempty(calls) && calls[1][2] isa T && calls[1][2].pk == object.pk
        end
        # test_approve_task_and_workflow_with_ajax
        block() do t
            r = al_sw_approve(t, Dict("comment" => "my comment"); headers = AL_SW_XHR, follow = false)
            @test al_sw_rjson(r) == Dict("step" => "success", "redirect" => al_sw_obj_url(t, "edit"))
            workflow_state = ws_of(t)
            @test workflow_state.status == "approved"
            @test workflow_state.current_task_state.status == "approved"
            @test workflow_state.current_task_state.comment == "my comment"
            object = wf_reload(t.object)
            @test object.live && !object.has_unpublished_changes
        end
        # test_workflow_dashboard_panel (Wagtail's workflow-action.js script left out)
        block() do t
            @test occursin("Awaiting your review", text(get(t.c, al_sw_url("home"))))
        end
        # test_workflow_action_script_included, test_workflow_action_script_included_without_cancel_confirmation: (Wagtail's scripts)
        # test_workflow_action_get (Wagtail's modal: JSON with the form's HTML)
        block() do t
            ts = current_workflow_task_state(wf_reload(t.object))
            url = al_sw_obj_url(t, "workflow_action"; action_name = "approve", task_state_id = ts.id)
            r = get(t.c, url)
            @test r.status == 200
            @test "cms/admin/shared/workflow_action_modal.html" in r.templates
            html = al_sw_rjson(r)["html"]
            @test occursin("<form action=\"$url\" method=\"POST\" novalidate>", html)
            @test occursin("Comment", html)
        end
        # test_workflow_action_get_custom_template: (as cms_workflows_admin.jl's: a test task overriding get_template_for_action)
        # test_workflow_action_view_bad_id
        block() do t
            ts = current_workflow_task_state(wf_reload(t.object))
            r = post(t.c, sn_url(T, "workflow_action"; pk = "127777777777", action_name = "approve", task_state_id = ts.id))
            @test r.status == 404
        end
        # test_workflow_action_view_not_in_group
        block() do t
            al_sw_login!(t.c, t.submitter)
            @test al_sw_final_url(al_sw_approve(t)) == "/admin/"
        end
        # test_workflow_action_view_not_in_moderation
        block() do t
            al_sw_login!(t.c, t.submitter)
            ts = current_workflow_task_state(wf_reload(t.object))
            post(t.c, al_sw_obj_url(t, "edit"), Dict("action-cancel-workflow" => "True"))
            al_sw_login!(t.c, t.moderator)
            r = post(t.c, al_sw_obj_url(t, "workflow_action"; action_name = "approve", task_state_id = ts.id); follow = true)
            @test al_sw_final_url(r) == al_sw_obj_url(t, "edit")
            @test al_sw_has(text(r), "The $(t.model_name) 'Hello world!' is not currently awaiting moderation.")
        end
        # test_edit_view_workflow_cancellation_not_in_group
        block() do t
            al_sw_login!(t.c, t.submitter)
            r = post(t.c, al_sw_obj_url(t, "edit"), Dict("action-cancel-workflow" => "True"))
            @test r.status == 200
            @test ws_of(t).status == "cancelled"
        end
        # test_reject_task_and_workflow
        block() do t
            al_sw_reject(t)
            workflow_state = ws_of(t)
            @test workflow_state.status == "needs_changes"
            @test workflow_state.current_task_state.status == "rejected"
            @test !wf_reload(t.object).live
        end
        # test_reject_task_and_workflow_without_form, test_reject_task_and_workflow_with_invalid_form_ajax: (mock.patch)
        # test_workflow_action_view_rejection_not_in_group
        block() do t
            al_sw_login!(t.c, t.submitter)
            @test al_sw_final_url(al_sw_reject(t)) == "/admin/"
        end
        # test_collect_workflow_action_data_get
        block() do t
            ts = current_workflow_task_state(wf_reload(t.object))
            url = al_sw_obj_url(t, "collect_workflow_action_data"; action_name = "approve", task_state_id = ts.id)
            r = get(t.c, url)
            @test r.status == 200 && "cms/admin/shared/workflow_action_modal.html" in r.templates
            html = al_sw_rjson(r)["html"]
            @test occursin("<form action=\"$url\" method=\"POST\" novalidate>", html)
            @test occursin("Comment", html)
        end
        # test_collect_workflow_action_data_get_custom_template: (as test_workflow_action_get_custom_template)
        # test_collect_workflow_action_data_post
        block() do t
            ts = current_workflow_task_state(wf_reload(t.object))
            r = post(t.c, al_sw_obj_url(t, "collect_workflow_action_data"; action_name = "approve", task_state_id = ts.id),
                     Dict("comment" => "This is my comment"))
            @test r.status == 200
            @test al_sw_rjson(r) == Dict("step" => "success", "cleaned_data" => Dict("comment" => "This is my comment"))
        end
        # test_collect_workflow_action_data_post_invalid_form, ..._ajax: (mock.patch of the form)
        # test_workflow_action_via_edit_view (the title field: the snippet's "text")
        block() do t
            al_sw_post(t, "workflow-action", Dict("text" => "This title was edited while approving", "workflow-action-name" => "approve",
                                                  "workflow-action-extra-data" => "{\"comment\": \"my comment\"}"))
            workflow_state = ws_of(t)
            @test workflow_state.status == "approved"
            @test workflow_state.current_task_state.status == "approved"
            @test workflow_state.current_task_state.comment == "my comment"
            @test latest_revision_as_object(wf_reload(t.object)).text == "This title was edited while approving"
        end
        # test_workflow_action_valid_with_cancelled_workflow
        block() do t
            cancel_workflow!(current_workflow_state(wf_reload(t.object)); user = t.superuser)
            revisions_before = count(object_revisions(wf_reload(t.object)))
            r = al_sw_post(t, "workflow-action", Dict("text" => "Edited Title", "workflow-action-name" => "approve"))
            @test r.status == 200
            @test occursin("Edited Title", text(r))
            @test "The workflow action could not be performed as the workflow state has changed." in cms_messages(t.c, r)
            @test !wf_reload(t.object).live
            @test count(object_revisions(wf_reload(t.object))) == revisions_before
        end
        # test_duplicate_workflow_action_after_workflow_finished
        block() do t
            approve_task!(current_workflow_state(wf_reload(t.object)).current_task_state; user = t.moderator)
            revisions_before = count(object_revisions(wf_reload(t.object)))
            r = al_sw_post(t, "workflow-action", Dict("workflow-action-name" => "approve"))
            @test r.status == 200
            @test "The workflow action could not be performed as the workflow state has changed." in cms_messages(t.c, r)
            @test wf_reload(t.object).live
            @test count(object_revisions(wf_reload(t.object))) == revisions_before
        end
        add_second_task(t) = (task_2 = create(GroupApprovalTask; name = "test_task_2");
                              Juango.set!(task_2.groups, collect(filter(objects(Juango.Group); name = "Moderators")));
                              create(WorkflowTask; workflow = t.workflow, task_id = task_2.id, sort_order = 2); task_2)
        # test_workflow_action_buttons_include_task_state_id
        block() do t
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            ids = [m.captures[1] for m in eachmatch(r"data-workflow-action-name=\"[^\"]*\" data-workflow-task-state-id=\"(\d+)\"", h)]
            @test !isempty(ids)
            @test all(==(string(current_workflow_task_state(wf_reload(t.object)).pk)), ids)
        end
        # test_workflow_action_with_current_task_state
        block() do t
            task_2 = add_second_task(t)
            task_state = current_workflow_task_state(wf_reload(t.object))
            r = al_sw_post(t, "workflow-action", Dict("workflow-action-name" => "approve", "workflow-task-state-id" => string(task_state.pk)))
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
            r = al_sw_post(t, "workflow-action", Dict("workflow-action-name" => "approve", "workflow-task-state-id" => string(stale.pk)))
            @test r.status == 200
            @test "The workflow action could not be performed as the workflow state has changed." in cms_messages(t.c, r)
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
                al_sw_post(t, "workflow-action", data)
                @test wf_reload(cts).status == "in_progress"
                @test !wf_reload(t.object).live
            end
        end
        # test_approve_workflow_for_incorrect_object
        block() do t
            other = al_sw_alternate(t)
            task_state = current_workflow_task_state(wf_reload(t.object))
            r = post(t.c, sn_url(T, "workflow_action", other; action_name = "approve", task_state_id = task_state.id))
            @test r.status == 404
            @test wf_reload(task_state).status == "in_progress"
        end
    end
end

# --- TestSnippetWorkflowReport --------------------------------------------------------------------------------------------

for T in AL_SW_MODELS
    # (and TestSnippetWorkflowReportResults, TestNonLockableSnippetWorkflowReport and ...Results: ModeratedModel's
    # workflow states and revisions have no relation on the model, which mustn't break the report, wagtail#11300)
    @testset "TestSnippetWorkflowReport$(al_sw_suffix(T, "NonLockable"))" begin
        block(f) = al_sw_block(T) do t
            t.submitter.first_name = "Sebastian"; t.submitter.last_name = "Mitter"; save!(t.submitter)
            al_sw_post(t, "submit")
            al_sw_login!(t.c, t.moderator)
            ws = get(objects(WorkflowState); object_id = string(t.object.pk))
            # (Wagtail freezes the time at 2020-03-31: here the state's own date, as the listing and the files show it)
            local_day = Date(ws.created_at isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(ws.created_at) : ws.created_at)
            f((; t..., listing_date = Dates.format(local_day, "U d, yyyy"), file_date = string(local_day)))
        end
        variant(name, results) = results ? name * "_results" : name
        params(results, ps...) = (q = [string(k) * "=" * string(v) for (k, v) in vcat(collect(ps), results ? ["_w_filter_fragment" => "true"] : [])];
                                  isempty(q) ? "" : "?" * join(q, "&"))
        for results in (false, true)
            # test_workflow_report (the header buttons' and breadcrumbs' markup: cms_workflows_admin.jl's)
            block() do t
                r = get(t.c, al_sw_url(variant("workflows_report", results)) * params(results))
                @test r.status == 200
                h = text(r)
                @test occursin("Hello world!", h) && occursin("test_workflow", h)
                @test occursin("Sebastian Mitter", h)
                @test occursin(t.listing_date, h)
                @test !occursin("w-active-filters", h)
                r = get(t.c, al_sw_url(variant("workflow_tasks_report", results)) * params(results))
                @test r.status == 200
                @test occursin("Hello world!", text(r))
                @test !occursin("w-active-filters", text(r))
            end
            # test_workflow_report_filtered (the filters' markup: cms_workflows_admin.jl's)
            block() do t
                h = text(get(t.c, al_sw_url(variant("workflows_report", results)) * params(results, "reviewable" => "true")))
                @test occursin("Hello world!", h) && occursin("test_workflow", h) && occursin("Sebastian Mitter", h) && occursin(t.listing_date, h)
                @test occursin("w-active-filters", h)
                h = text(get(t.c, al_sw_url(variant("workflow_tasks_report", results)) * params(results, "reviewable" => "true")))
                @test occursin("Hello world!", h)
                # (the submitter can't review the task: filtered by reviewable, the state isn't there)
                al_sw_login!(t.c, t.submitter)
                h = text(get(t.c, al_sw_url(variant("workflows_report", results)) * params(results, "reviewable" => "true")))
                @test !occursin("Hello world!", h) && !occursin("Sebastian Mitter", h) && !occursin(t.listing_date, h)
                h = text(get(t.c, al_sw_url(variant("workflow_tasks_report", results)) * params(results, "reviewable" => "true")))
                @test !occursin("Hello world!", h)
            end
            # test_workflow_report_deleted
            block() do t
                delete!(wf_reload(t.object))
                r = get(t.c, al_sw_url(variant("workflows_report", results)) * params(results))
                @test r.status == 200
                h = text(r)
                @test !occursin("Hello world!", h)
                @test count("test_workflow", h) == 1                  # (only in the filter, not the results)
                @test !occursin("Sebastian Mitter", h) && !occursin(t.listing_date, h)
                r = get(t.c, al_sw_url(variant("workflow_tasks_report", results)) * params(results))
                @test r.status == 200 && !occursin("Hello world!", text(r))
            end
        end
        file_content(r, format) = format == "xlsx" ?
            (cells = Juango.read_xlsx(Vector{UInt8}(r.body)); join(string(row[j]) for j in 1:maximum(length, cells) for row in cells if j <= length(row))) :
            String(copy(r.body))
        xlsx_dates(r, format) = format == "xlsx" ? join(string(Date(Juango.excel_date(v))) for row in Juango.read_xlsx(Vector{UInt8}(r.body))[2:end] for v in row if v isa Union{Number,Date,DateTime} && !(v isa Bool)) : ""
        # test_workflow_report_export
        block() do t
            for format in ("xlsx", "csv")
                r = post(t.c, al_sw_url("workflows_report") * "?export=$format")
                content = file_content(r, format)
                @test r.status == 200
                @test occursin("Hello world!", content) && occursin("test_workflow", content) && occursin("submitter", content)
                @test occursin(t.file_date, content * xlsx_dates(r, format))
                r = post(t.c, al_sw_url("workflow_tasks_report") * "?export=$format")
                @test r.status == 200 && occursin("Hello world!", file_content(r, format))
            end
        end
        # test_workflow_report_filtered_export
        block() do t
            for format in ("xlsx", "csv")
                al_sw_login!(t.c, t.moderator)
                r = post(t.c, al_sw_url("workflows_report") * "?reviewable=true&export=$format")
                content = file_content(r, format)
                @test r.status == 200
                @test occursin("Hello world!", content) && occursin("test_workflow", content) && occursin("submitter", content)
                @test occursin(t.file_date, content * xlsx_dates(r, format))
                r = post(t.c, al_sw_url("workflow_tasks_report") * "?reviewable=true&export=$format")
                @test r.status == 200 && occursin("Hello world!", file_content(r, format))
                al_sw_login!(t.c, t.submitter)
                r = post(t.c, al_sw_url("workflows_report") * "?reviewable=true&export=$format")
                content = file_content(r, format)
                @test r.status == 200
                @test !occursin("Hello world!", content) && !occursin("submitter", content) && !occursin(t.file_date, content * xlsx_dates(r, format))
                r = post(t.c, al_sw_url("workflow_tasks_report") * "?reviewable=true&export=$format")
                @test r.status == 200 && !occursin("Hello world!", file_content(r, format))
            end
        end
    end
end

# --- TestSnippetNotificationPreferences -----------------------------------------------------------------------------------

@testset "TestSnippetNotificationPreferences" begin
    T = ST.FullFeaturedSnippet
    block(f; kw...) = al_sw_block(T; groups = ("Moderators",), kw...) do t
        moderator2 = wf_user("moderator2"; email = "moderator2@email.com")
        Juango.add!(moderator2.groups, wf_group("Moderators"))
        Juango.add!(moderator2.user_permissions, t.edit_permission); Juango.add!(moderator2.user_permissions, t.publish_permission)
        f((; t..., moderator2))
    end
    for html in (false, true)                         # (and TestSnippetNotificationPreferencesHTML)
        # test_vanilla_profile
        block() do t
            p = get_user_profile(t.submitter)
            @test p.rejected_notifications === true && p.approved_notifications === true
        end
        # test_submitted_email_notifications_sent
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = true, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            al_sw_post(t, "submit")
            @test length(Juango.outbox) == 4
            task_emails = al_sw_mails("task"); task_addresses = al_sw_addresses(task_emails)
            workflow_emails = al_sw_mails("workflow"); workflow_addresses = al_sw_addresses(workflow_emails)
            @test length(task_emails) == 3
            @test t.moderator.email in task_addresses && t.moderator2.email in task_addresses
            @test t.superuser.email in task_addresses
            @test !(t.submitter.email in task_addresses)
            @test length(workflow_emails) == 1
            @test !(t.moderator.email in workflow_addresses) && !(t.moderator2.email in workflow_addresses)
            @test t.superuser.email in workflow_addresses
            @test !(t.submitter.email in workflow_addresses)
            account_notifications_url = JuangoCMS.wf_base_url() * al_sw_url("account") * "#tab-notifications"
            @test !isempty(workflow_emails) && occursin("Edit your notification preferences here: " * account_notifications_url, workflow_emails[1].body)
        end
        # test_submitted_email_notifications_superuser_settings
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = false, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            al_sw_post(t, "submit")
            @test !(t.superuser.email in al_sw_addresses(al_sw_mails("task")))
            @test !(t.superuser.email in al_sw_addresses(al_sw_mails("workflow")))
        end
        # test_submit_notification_active_users_only
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = true, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            t.moderator2.is_active = false; save!(t.moderator2)
            t.superuser.is_active = false; save!(t.superuser)
            al_sw_post(t, "submit")
            @test !(t.moderator2.email in al_sw_addresses(al_sw_mails("task")))
            @test !(t.superuser.email in al_sw_addresses(al_sw_mails("task")))
            @test !(t.superuser.email in al_sw_addresses(al_sw_mails("workflow")))
        end
        # test_submit_notification_preferences_respected
        block(; WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS = true, WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
            for u in (t.moderator2, t.superuser)
                p = get_user_profile(u); p.submitted_notifications = false; save!(p)
            end
            al_sw_post(t, "submit")
            workflow_addresses = al_sw_addresses(al_sw_mails("workflow"))
            task_addresses = al_sw_addresses(al_sw_mails("task"))
            @test t.moderator.email in task_addresses && !(t.moderator2.email in task_addresses)
            @test !(t.superuser.email in task_addresses) && !(t.superuser.email in workflow_addresses)
        end
        # test_approved_notifications, test_approved_notifications_preferences_respected
        for wants in (true, false)
            block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
                wants || (p = get_user_profile(t.submitter); p.approved_notifications = false; save!(p))
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.moderator)
                al_sw_approve(t)
                ms = al_sw_mails("workflow", "approved")
                @test length(ms) == (wants ? 1 : 0)
                wants && @test !isempty(ms) && t.submitter.email in ms[1].to
            end
        end
        # test_rejected_notifications, test_rejected_notification_preferences_respected
        for wants in (true, false)
            block(; WAGTAILADMIN_NOTIFICATION_USE_HTML = html) do t
                wants || (p = get_user_profile(t.submitter); p.rejected_notifications = false; save!(p))
                al_sw_post(t, "submit")
                al_sw_login!(t.c, t.moderator)
                al_sw_reject(t)
                ms = al_sw_mails("workflow", "rejected")
                @test length(ms) == (wants ? 1 : 0)
                wants && @test !isempty(ms) && t.submitter.email in ms[1].to
            end
        end
    end
end

# --- TestDisableViewsWithSnippetWorkflows ---------------------------------------------------------------------------------

@testset "TestDisableViewsWithSnippetWorkflows" begin
    T = ST.FullFeaturedSnippet
    # test_disable_workflow
    al_sw_block(T) do t
        al_sw_post(t, "submit")
        al_sw_login!(t.c, t.superuser)
        al_sw_approve(t)
        r = post(t.c, al_sw_url("workflows_disable"; pk = t.workflow.id))
        @test r.status == 302
        @test wf_reload(t.workflow).active === false
        states = filter(workflow_states(wf_reload(t.object)); workflow_id = t.workflow.id)
        @test count(filter(states; status = "in_progress")) == 0
        @test count(filter(states; status = "cancelled")) == 1
        @test count(filter(objects(TaskState); workflow_state__workflow_id = t.workflow.id, status = "in_progress")) == 0
    end
    # test_get_disable_workflow_shows_warning
    al_sw_block(T) do t
        al_sw_post(t, "submit")
        al_sw_login!(t.c, t.superuser)
        al_sw_approve(t)
        r = get(t.c, al_sw_url("workflows_disable"; pk = t.workflow.id))
        @test r.status == 200 && "cms/admin/workflows/confirm_disable.html" in r.templates
        @test occursin("This workflow is in progress on 1 page/snippet. Disabling this workflow will cancel moderation on this page/snippet.", text(r))
    end
    # test_get_disable_workflow_no_warning
    al_sw_block(T) do t
        al_sw_login!(t.c, t.superuser)
        r = get(t.c, al_sw_url("workflows_disable"; pk = t.workflow.id))
        @test r.status == 200 && "cms/admin/workflows/confirm_disable.html" in r.templates
        @test !occursin("This workflow is in progress", text(r))
    end
    # test_disable_task_view
    al_sw_block(T) do t
        al_sw_post(t, "submit")
        al_sw_login!(t.c, t.superuser)
        r = get(t.c, al_sw_url("workflows_disable_task"; pk = t.task_1.id))
        @test "cms/admin/workflows/confirm_disable_task.html" in r.templates
        msg = "This task is in progress on 1 page/snippet. Disabling this task will cause it to be skipped in the moderation workflow and not be listed for selection when editing a workflow."
        @test r.context["warning_message"] == msg
        @test occursin(msg, text(r))
        unused_task = create(GroupApprovalTask; name = "unused_task_3")
        Juango.set!(unused_task.groups, collect(filter(objects(Juango.Group); name = "Moderators")))
        r = get(t.c, al_sw_url("workflows_disable_task"; pk = unused_task.id))
        @test r.context["warning_message"] === nothing
        @test !occursin("This task is in progress", text(r))
    end
    # test_disable_task
    al_sw_block(T) do t
        al_sw_post(t, "submit")
        al_sw_login!(t.c, t.superuser)
        r = post(t.c, al_sw_url("workflows_disable_task"; pk = t.task_1.id))
        @test r.status == 302
        @test get(objects(GroupApprovalTask); id = t.task_1.id).active === false
        states = filter(task_states_for(wf_reload(t.object)); task_id = t.task_1.id)
        @test count(filter(states; status = "in_progress")) == 0
        @test count(filter(states; status = "cancelled")) == 1
        @test specific(current_workflow_state(wf_reload(t.object)).current_task_state.task).id == t.task_2.id
    end
    # test_enable_workflow
    al_sw_block(T) do t
        al_sw_login!(t.c, t.superuser)
        t.workflow.active = false; save!(t.workflow)
        r = post(t.c, al_sw_url("workflows_enable"; pk = t.workflow.id))
        @test r.status == 302
        @test wf_reload(t.workflow).active === true
    end
    for (codenames, ok) in ((("access_admin", "add_workflow"), true), (("access_admin", "change_workflow"), false))
        # test_enable_workflow_minimal_permissions, test_enable_workflow_no_permissions
        al_sw_block(T) do t
            t.superuser.is_superuser = false; save!(t.superuser)
            for p in codenames
                Juango.add!(t.superuser.user_permissions, get(objects(Juango.Permission); codename = p))
            end
            al_sw_login!(t.c, t.superuser)
            t.workflow.active = false; save!(t.workflow)
            r = post(t.c, al_sw_url("workflows_enable"; pk = t.workflow.id))
            @test r.status == 302
            @test wf_reload(t.workflow).active === ok
        end
    end
    # test_enable_task
    al_sw_block(T) do t
        al_sw_login!(t.c, t.superuser)
        t.task_1.active = false; save!(t.task_1)
        r = post(t.c, al_sw_url("workflows_enable_task"; pk = t.task_1.id))
        @test r.status == 302
        @test get(objects(GroupApprovalTask); id = t.task_1.id).active === true
    end
    for (codenames, ok) in ((("access_admin", "add_cmstask"), true), (("access_admin", "change_cmstask"), false))
        # test_enable_task_minimal_permissions, test_enable_task_no_permissions
        al_sw_block(T) do t
            t.superuser.is_superuser = false; save!(t.superuser)
            for p in codenames
                Juango.add!(t.superuser.user_permissions, get(objects(Juango.Permission); codename = p))
            end
            al_sw_login!(t.c, t.superuser)
            t.task_1.active = false; save!(t.task_1)
            r = post(t.c, al_sw_url("workflows_enable_task"; pk = t.task_1.id))
            @test r.status == 302
            @test get(objects(GroupApprovalTask); id = t.task_1.id).active === ok
        end
    end
end

# --- TestSnippetWorkflowPreview -------------------------------------------------------------------------------------------

@testset "TestSnippetWorkflowPreview" begin
    T = ST.FullFeaturedSnippet                       # (ModeratedModel isn't previewable)
    block(f) = al_sw_block(T) do t
        o = wf_reload(t.object)
        o.text = "Not-so-simple object"             # (edit_object)
        save_revision!(o)
        start_workflow!(t.workflow, wf_reload(t.object), t.submitter)
        al_sw_login!(t.c, t.moderator)
        f(t)
    end
    preview_url(t, task_id) = al_sw_obj_url(t, "workflow_preview"; task_id = task_id)
    # test_preview_workflow
    block() do t
        r = get(t.c, preview_url(t, current_workflow_task(wf_reload(t.object)).id))
        @test r.status == 200
        @test "tests/previewable_model.html" in r.templates
        @test occursin("Not-so-simple object (Default Preview)", text(r))
    end
    # test_preview_workflow_show_edit_link_in_userbar (an expected failure in Wagtail, which has no edit link on snippet
    # previews yet: JuangoCMS's userbar has one, "Edit this <model>")
    block() do t
        r = get(t.c, preview_url(t, current_workflow_task(wf_reload(t.object)).id))
        @test occursin("Edit this $(t.model_name)", text(r))
        @test occursin(al_sw_obj_url(t, "edit"), text(r))
    end
    # test_preview_workflow_by_submitter
    block() do t
        al_sw_login!(t.c, t.submitter)
        r = get(t.c, preview_url(t, current_workflow_task(wf_reload(t.object)).id))
        @test r.status == 302 && Juango.getheader(r, "Location") == al_sw_url("home")
    end
    # test_preview_workflow_bad_task_id
    block() do t
        r = get(t.c, preview_url(t, t.task_2.id); follow = true)
        @test al_sw_final_url(r) == al_sw_url("home")
        h = text(r)
        @test al_sw_has(h, "The $(t.model_name) 'Not-so-simple object' is not currently awaiting moderation in task 'test_task_2'.")
        @test occursin("Not-so-simple object", h)
    end
    # test_preview_workflow_nonexistent_ids
    block() do t
        @test get(t.c, preview_url(t, 123)).status == 404
        @test get(t.c, sn_url(T, "workflow_preview"; pk = "123", task_id = t.task_1.id)).status == 404
    end
end

# --- TestSnippetWorkflowStatus --------------------------------------------------------------------------------------------

for T in AL_SW_MODELS
    lockable = T === ST.FullFeaturedSnippet
    @testset "TestSnippetWorkflowStatus$(al_sw_suffix(T))" begin
        # (task_2 is the Editors'; the superuser logged in)
        block(f) = al_sw_block(T; groups = ("Moderators", "Editors")) do t
            al_sw_login!(t.c, t.superuser)
            f(t)
        end
        action(t, name) = al_sw_action(t, name, Dict("action" => name, "comment" => name == "approve" ? "good work" : "needs some changes",
                                                     "next" => al_sw_obj_url(t, "edit")))
        # test_workflow_status_modal (Wagtail's status modal: here the editor's side panel and the workflow history views)
        block() do t
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test !occursin("class=\"workflow-status\"", h)
            al_sw_post(t, "submit")
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("test_workflow", h) && occursin("test_task_1: In progress", h) && occursin("test_task_2: Not started", h)
            @test occursin(al_sw_obj_url(t, "workflow_history"), h)
            h = text(action(t, "approve"))
            @test occursin("test_task_1: Approved", h) && occursin("test_task_2: In progress", h)
            @test occursin("(test_task_2)", h)                     # ("Sent to test_task_2")
            action(t, "reject")
            al_sw_post(t, "restart-workflow")
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test occursin("(test_task_1)", h)
            r = get(t.c, al_sw_obj_url(t, "workflow_history"))
            @test r.status == 200 && occursin("test_workflow", text(r))
            ws = current_workflow_state(wf_reload(t.object))
            r = get(t.c, al_sw_obj_url(t, "workflow_history_detail"; workflow_state_id = ws.id))
            # (the detail's tasks tab: the task states there are; the side panel above lists the tasks not started)
            @test r.status == 200 && occursin("test_task_1", text(r)) && occursin("In progress", text(r))
        end
        # test_workflow_status_modal_task_comments (the comments in the workflow history's detail)
        block() do t
            al_sw_post(t, "submit")
            action(t, "reject")
            ws = first(order_by(workflow_states(wf_reload(t.object)), "-id"))
            h = text(get(t.c, al_sw_obj_url(t, "workflow_history_detail"; workflow_state_id = ws.id)))
            @test occursin("needs some changes", h)
            al_sw_post(t, "submit")
            action(t, "approve")
            h = text(get(t.c, al_sw_obj_url(t, "workflow_history_detail"; workflow_state_id = ws.id)))
            @test occursin("good work", h)
        end
        # test_workflow_edit_locked_message (the NotLockable class's: no lock, the save button for both)
        block() do t
            al_sw_post(t, "submit")
            al_sw_login!(t.c, t.submitter)
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            needle = "This $(t.model_name) is awaiting <b>&#39;test_task_1&#39;</b> in the <b>&#39;test_workflow&#39;</b> workflow. Only reviewers for this task can edit the $(t.model_name)."
            has_needle(h) = occursin(needle, h) || occursin(replace(needle, "&#39;" => "'"), h) || occursin(replace(needle, "&#39;" => "&#x27;"), h)
            @test has_needle(h) == lockable
            @test occursin("Only reviewers for this task can edit", h) == lockable
            @test occursin("Save draft", h) == !lockable
            al_sw_login!(t.c, t.moderator)
            h = text(get(t.c, al_sw_obj_url(t, "edit")))
            @test !occursin("Only reviewers for this task can edit", h)
            @test occursin("Save draft", h)
        end
        # test_status_through_workflow_cycle, test_status_after_cancel, test_status_after_restart: (Wagtail's status markup)
    end
end

# --- TestDashboardWithSnippets --------------------------------------------------------------------------------------------

for T in AL_SW_MODELS
    @testset "TestDashboardWithSnippets$(al_sw_suffix(T, "NonLockable"))" begin
        block(f) = al_sw_block(T) do t
            # (private pages don't break the dashboard: wagtail#10819)
            create(PageViewRestriction; page = t.home, restriction_type = "login")
            f(t)
        end
        # test_dashboard_for_submitter
        block() do t
            al_sw_post(t, "submit")
            r = get(t.c, al_sw_url("home"))
            @test r.status == 200 && occursin("Your pages and snippets in a workflow", text(r))
        end
        # test_dashboard_for_moderator
        block() do t
            al_sw_post(t, "submit")
            al_sw_login!(t.c, t.moderator)
            r = get(t.c, al_sw_url("home"))
            h = text(r)
            @test r.status == 200 && occursin("Awaiting your review", h)
            @test !occursin("Compare with live version", h)
            @test !occursin("Compare with previous version", h)
        end
        # test_dashboard_for_moderator_with_previous_revisions
        block() do t
            live_revision = save_revision!(wf_reload(t.object))
            publish!(live_revision)
            previous_revision = save_revision!(wf_reload(t.object))
            al_sw_post(t, "submit")
            latest_id = wf_reload(t.object).latest_revision_id
            al_sw_login!(t.c, t.moderator)
            r = get(t.c, al_sw_url("home"))
            h = text(r)
            @test r.status == 200 && occursin("Awaiting your review", h)
            live_url = al_sw_obj_url(t, "revisions_compare"; revision_id_a = "live", revision_id_b = string(latest_id))
            prev_url = al_sw_obj_url(t, "revisions_compare"; revision_id_a = string(previous_revision.id), revision_id_b = string(latest_id))
            @test occursin("<a href=\"$live_url\">Compare with live version</a>", h)
            @test occursin("<a href=\"$prev_url\">Compare with previous version</a>", h)
        end
        # test_dashboard_after_deleting_object_in_moderation (the workflow state's object is gone: wagtail#11300)
        block() do t
            al_sw_post(t, "submit")
            delete!(wf_reload(t.object))
            r = get(t.c, al_sw_url("home"))
            @test r.status == 200 && !occursin("Your pages and snippets in a workflow", text(r))
            al_sw_login!(t.c, t.moderator)
            r = get(t.c, al_sw_url("home"))
            @test r.status == 200 && !occursin("Awaiting your review", text(r))
        end
    end
end

# --- TestCustomWorkflowLockOnTaskWithSnippets ------------------------------------------------------------------------------

for T in AL_SW_MODELS
    T === ST.FullFeaturedSnippet || continue        # (only a lockable model's objects have a lock: Wagtail's get_lock)
    @testset "TestCustomWorkflowLockOnTaskWithSnippets$(al_sw_suffix(T))" begin
        block(f) = al_sw_block(T) do t
            delete!(filter(objects(WorkflowTask); workflow_id = t.workflow.id))
            task_1 = create(WT.PvCustomLockTask; name = "test_task_1")
            create(WorkflowTask; workflow = t.workflow, task_id = task_1.id, sort_order = 1)
            f(t)
        end
        # test_custom_lock_class
        block() do t
            al_sw_post(t, "submit")
            r = get(t.c, al_sw_obj_url(t, "edit"))
            @test occursin("If there is a door, there must be a key", text(r))
            @test workflow_lock(wf_reload(t.object), t.submitter).lock isa WT.PvCustomWorkflowLock
        end
        # test_typeerror_if_custom_lock_class_inherits_basic_locks (a type that isn't an AbstractWorkflowLock)
        block() do t
            al_sw_post(t, "submit")
            WT.PV_LOCK_CLASS[] = Dict{String,Any}
            try
                # (the view's error: a 500, the test client not raising it; the lock itself raises)
                @test_throws TypeError workflow_lock(wf_reload(t.object), t.submitter)
                @test get(t.c, al_sw_obj_url(t, "edit")).status == 500
            finally
                WT.PV_LOCK_CLASS[] = nothing
            end
        end
    end
end
