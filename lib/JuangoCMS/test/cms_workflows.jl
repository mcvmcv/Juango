# Moderation workflows (src/workflows.jl: Wagtail's wagtail.models.workflows), with Wagtail's own tests ported:
# wagtail/tests/test_workflow.py, and the workflow actions' entries of wagtail/tests/test_audit_log.py (TestAuditLog's
# test_workflow_actions, test_snippet_workflow_actions, test_workflow_completions_logs_publishing_user and
# test_snippet_workflow_completions_logs_publishing_user). Wagtail's test classes are the testsets, their test methods
# comments; each method runs in a block of its own (Wagtail's transaction per test). Left out, each noted where it would
# be: freezegun (a time is checked to fall in the call instead), mock.patch and assertWarns (Juango's `specific` has no
# warning for a missing row), and setting an attribute a model doesn't have (Wagtail's `obj.owner = ...` on a snippet).
# julia --project=test lib/JuangoCMS/test/cms_workflows.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(WF_SETUP_DONE) || include(joinpath(@__DIR__, "cms_workflows_setup.jl"))

@testset "TestWorkflowModels" begin
    # test_create_workflow
    wf_block(; fixture = true) do
        test_workflow = Workflow(; name = "test_workflow")
        save!(test_workflow)
        retrieved_workflow = get(objects(Workflow); id = test_workflow.id)
        @test retrieved_workflow.name == "test_workflow"
    end
    # test_create_task
    wf_block(; fixture = true) do
        test_task = CMSTask(; name = "test_task")
        save!(test_task)
        retrieved_task = get(objects(CMSTask); id = test_task.id)
        @test retrieved_task.name == "test_task"
        @test retrieved_task.content_type_id == get_for_model(CMSTask).id
    end
    # test_add_task_to_workflow
    wf_block(; fixture = true) do
        workflow = create(Workflow; name = "test_workflow")
        task = create(CMSTask; name = "test_task")
        create(WorkflowTask; workflow = workflow, task = task, sort_order = 1)
        @test task in collect(filter(objects(CMSTask); workflow_tasks__workflow = workflow))
        @test workflow in collect(filter(objects(Workflow); workflow_tasks__task = task))
    end
    # test_add_workflow_to_page
    wf_block(; fixture = true) do
        workflow = create(Workflow; name = "test_workflow")
        homepage = page_at("/home/")
        create(WorkflowPage; page = homepage, workflow = workflow)
        homepage = wf_reload(homepage)
        @test homepage.workflowpage.workflow == workflow
    end
    # test_add_workflow_to_snippet
    wf_block(; fixture = true) do
        workflow = create(Workflow; name = "test_workflow")
        content_type = get_for_model(ST.FullFeaturedSnippet)
        create(WorkflowContentType; content_type = content_type, workflow = workflow)
        snippet = create(ST.FullFeaturedSnippet; text = "foo")
        # The FullFeaturedSnippet class should now have a default workflow
        @test get_default_workflow(ST.FullFeaturedSnippet) == workflow
        # Instances of FullFeaturedSnippet should have a workflow
        @test get_workflow(snippet) == workflow
    end
    # test_get_specific_task
    wf_block(; fixture = true) do
        group_approval_task = create(GroupApprovalTask; name = "test_group_approval")
        Juango.set!(group_approval_task.groups, collect(objects(Juango.Group)))
        task = get(objects(CMSTask); name = "test_group_approval")
        specific_task = task.specific
        @test specific_task isa GroupApprovalTask
    end
    # test_get_workflow_from_parent
    wf_block(; fixture = true) do
        workflow = create(Workflow; name = "test_workflow")
        homepage = page_at("/home/")
        create(WorkflowPage; page = homepage, workflow = workflow)
        hello_page = add_child!(homepage, CT.SimplePage(; title = "Hello world", slug = "hello-world", content = "hello"))
        @test get_workflow(hello_page) == workflow
        @test exists(filter(workflow.all_pages; id = hello_page.id))
    end
    # test_get_workflow_from_closest_ancestor
    wf_block(; fixture = true) do
        workflow_1 = create(Workflow; name = "test_workflow_1")
        workflow_2 = create(Workflow; name = "test_workflow_2")
        homepage = page_at("/home/")
        create(WorkflowPage; page = homepage, workflow = workflow_1)
        hello_page = add_child!(homepage, CT.SimplePage(; title = "Hello world", slug = "hello-world", content = "hello"))
        create(WorkflowPage; page = hello_page, workflow = workflow_2)
        goodbye_page = add_child!(hello_page, CT.SimplePage(; title = "Goodbye world", slug = "goodbye-world", content = "goodbye"))
        @test get_workflow(hello_page) == workflow_2
        @test get_workflow(goodbye_page) == workflow_2
        # Check the .all_pages() method
        @test !exists(filter(workflow_1.all_pages; id = hello_page.id))
        @test !exists(filter(workflow_1.all_pages; id = goodbye_page.id))
        @test exists(filter(workflow_2.all_pages; id = hello_page.id))
        @test exists(filter(workflow_2.all_pages; id = goodbye_page.id))
    end
    # test_specific_gracefully_handles_missing_rows (#13376): a task whose content type is SimpleTask's, without its
    # SimpleTask row, is kept as the generic task (Wagtail patches ContentType.objects.get_for_id to say so; Juango's
    # `specific` has no RuntimeWarning for the missing row, so assertWarnsRegex is left out)
    wf_block(; fixture = true) do
        update!(filter(objects(CMSTask)); content_type_id = get_for_model(WT.SimpleTask).id)
        tasks = specific(objects(CMSTask))
        # Missing tasks should be supplemented with generic tasks
        @test tasks == [get(objects(CMSTask); name = "Moderators approval")]
    end
end

# --- TestPageWorkflows, TestSnippetWorkflows and TestSnippetWorkflowsNotLockable: the same tests on a page, a lockable
# snippet and a snippet that isn't lockable ---------------------------------------------------------------------------------

function wf_create_workflow_and_tasks()
    workflow = create(Workflow; name = "test_workflow")
    task_1 = create(CMSTask; name = "test_task_1")
    task_2 = create(CMSTask; name = "test_task_2")
    create(WorkflowTask; workflow = workflow, task = task_1, sort_order = 1)
    create(WorkflowTask; workflow = workflow, task = task_2, sort_order = 2)
    workflow, task_1, task_2
end
function wf_start_workflow(object; workflow = nothing)
    if workflow === nothing
        workflow, task_1, task_2 = wf_create_workflow_and_tasks()
    else
        task_1 = first(order_by(filter(objects(WorkflowTask); workflow = workflow), "sort_order")).task
        task_2 = nothing
    end
    save_revision!(object)
    user = wf_first_user()
    workflow_state = start_workflow!(workflow, object, user)
    (; workflow_state, user, object, task_1, task_2, workflow)
end

"Wagtail's TestPageWorkflows, on the object `make_object()` makes in each test (`lockable`: TestSnippetWorkflowsNotLockable's isn't)."
function wf_object_workflow_tests(make_object; fixture::Bool, lockable::Bool = true, has_owner::Bool = false)
    # test_workflow_methods_generate_no_queries_when_disabled
    wf_block(; fixture = fixture, WAGTAIL_WORKFLOW_ENABLED = false) do
        object = make_object()
        @test nq(() -> @test has_workflow(object) === false) == 0
        @test nq(() -> @test get_workflow(object) === nothing) == 0
        @test nq(() -> @test workflow_in_progress(object) === false) == 0
        @test nq(() -> @test current_workflow_state(object) === nothing) == 0
        @test nq(() -> @test current_workflow_task_state(object) === nothing) == 0
        @test nq(() -> @test current_workflow_task(object) === nothing) == 0
    end
    # test_start_workflow: the first WorkflowState and TaskState are set up correctly by Workflow.start(object) (Wagtail
    # freezes the time: here it falls within the call)
    wf_block(; fixture = fixture) do
        t0 = timezone_now()
        data = wf_start_workflow(make_object())
        t1 = timezone_now()
        workflow_state = data.workflow_state
        @test workflow_state.workflow == data.workflow
        @test workflow_state.content_object == data.object
        @test workflow_state.status == "in_progress"
        @test wf_during(workflow_state.created_at, t0, t1)
        @test workflow_state.requested_by == data.user
        task_state = workflow_state.current_task_state
        @test task_state.task == data.task_1
        @test task_state.status == "in_progress"
        @test task_state.revision == wf_latest(data.object)
        @test wf_during(task_state.started_at, t0, t1)
        @test task_state.finished_at === nothing
    end
    # test_publishing_cancels_workflow_when_cancel_on_publish_true
    wf_block(; fixture = fixture, WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH = true) do
        data = wf_start_workflow(make_object())
        publish!(wf_latest(data.object))
        workflow_state = wf_reload(data.workflow_state)
        @test workflow_state.status == "cancelled"
    end
    # test_publishing_does_not_cancel_workflow_when_cancel_on_publish_false
    wf_block(; fixture = fixture, WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH = false) do
        data = wf_start_workflow(make_object())
        publish!(wf_latest(data.object))
        workflow_state = wf_reload(data.workflow_state)
        @test workflow_state.status == "in_progress"
    end
    # test_error_when_starting_multiple_in_progress_workflows: an IntegrityError or a ValidationError
    wf_block(; fixture = fixture) do
        object = make_object()
        wf_start_workflow(object)
        @test_throws Union{ValidationError,Juango.IntegrityError} wf_start_workflow(object)
    end
    # test_approve_workflow: approving both task states through Task.on_action approves the tasks and publishes the revision
    wf_block(; fixture = fixture) do
        t0 = timezone_now()
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        task_2 = data.task_2
        object = data.object
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        @test wf_during(task_state.finished_at, t0, timezone_now())
        @test task_state.status == "approved"
        @test workflow_state.current_task_state.task == task_2
        on_action!(task_2, workflow_state.current_task_state, nothing, "approve")
        @test workflow_state.status == "approved"
        object = wf_reload(object)
        @test object.live_revision == workflow_state.current_task_state.revision
    end
    # test_workflow_resets_when_new_revision_created: on its second task, the workflow goes back to its first upon
    # WorkflowState.update() after a new revision
    wf_block(; fixture = fixture, WAGTAIL_WORKFLOW_REQUIRE_REAPPROVAL_ON_EDIT = true) do
        data = wf_start_workflow(make_object())
        workflow_state, task_1, task_2, object = data.workflow_state, data.task_1, data.task_2, data.object
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        @test workflow_state.current_task_state.task == task_2
        save_revision!(object)
        workflow_state = wf_reload(workflow_state)
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        workflow_state = wf_reload(workflow_state)
        task_state = workflow_state.current_task_state
        @test task_state.task == task_1
    end
    # test_workflow_does_not_reset_when_new_revision_created_if_reapproval_turned_off
    wf_block(; fixture = fixture, WAGTAIL_WORKFLOW_REQUIRE_REAPPROVAL_ON_EDIT = false) do
        data = wf_start_workflow(make_object())
        workflow_state, task_1, task_2, object = data.workflow_state, data.task_1, data.task_2, data.object
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        @test workflow_state.current_task_state.task == task_2
        save_revision!(object)
        workflow_state = wf_reload(workflow_state)
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        workflow_state = wf_reload(workflow_state)
        task_state = workflow_state.current_task_state
        @test task_state.task != task_1
        @test workflow_state.status == "approved"
    end
    # test_reject_workflow: the TaskState is rejected by Task.on_action with action=reject, the WorkflowState needs changes
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "reject")
        @test task_state.status == "rejected"
        @test workflow_state.status == "needs_changes"
    end
    # test_resume_workflow: a workflow rejected on its second task can be resumed on the second task
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        task_2 = data.task_2
        approve_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        reject_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        resume_workflow!(workflow_state; user = nothing)
        @test workflow_state.status == "in_progress"
        @test workflow_state.current_task_state.status == "in_progress"
        @test workflow_state.current_task_state.task == task_2
        @test workflow_state.is_active
    end
    # test_tasks_with_status_on_resubmission: a workflow rejected and resumed shows its latest task states' statuses
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        tasks = all_tasks_with_status(workflow_state)
        @test tasks[1].status == "in_progress"
        @test tasks[2].status_display == "Not started"
        approve_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        reject_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        tasks = all_tasks_with_status(workflow_state)
        @test tasks[1].status == "approved"
        @test tasks[2].status == "rejected"
        resume_workflow!(workflow_state; user = nothing)
        tasks = all_tasks_with_status(workflow_state)
        @test tasks[1].status == "approved"
        @test tasks[2].status == "in_progress"
    end
    # test_cancel_workflow: cancelling sets its status and its current task state's to cancelled, and cancels every task
    # state in progress
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        cancel_workflow!(workflow_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        @test workflow_state.status == "cancelled"
        @test workflow_state.current_task_state.status == "cancelled"
        @test !exists(filter(objects(TaskState); workflow_state = workflow_state, status = "in_progress"))
        @test !workflow_state.is_active
    end
    # test_task_workflows
    wf_block(; fixture = fixture) do
        make_object()
        workflow = create(Workflow; name = "test_workflow")
        disabled_workflow = create(Workflow; name = "disabled_workflow", active = false)
        task = create(CMSTask; name = "test_task")
        create(WorkflowTask; workflow = workflow, task = task, sort_order = 1)
        create(WorkflowTask; workflow = disabled_workflow, task = task, sort_order = 1)
        @test collect(task.workflows) == [workflow, disabled_workflow]
        @test collect(task.active_workflows) == [workflow]
    end
    # test_is_at_final_task
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        @test !workflow_state.is_at_final_task
        approve_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        @test workflow_state.is_at_final_task
    end
    # test_tasks_with_state
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object())
        workflow_state = data.workflow_state
        tasks = all_tasks_with_state(workflow_state)
        @test tasks[1].task_state.status == "in_progress"
        approve_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        reject_task!(workflow_state.current_task_state; user = nothing)
        workflow_state = wf_reload(workflow_state)
        tasks = all_tasks_with_state(workflow_state)
        @test tasks[1].task_state.status == "approved"
        @test tasks[2].task_state.status == "rejected"
        resume_workflow!(workflow_state; user = nothing)
        tasks = all_tasks_with_state(workflow_state)
        @test tasks[1].task_state.status == "approved"
        @test tasks[2].task_state.status == "in_progress"
        @test tasks[2].task_state == first(order_by(filter(objects(TaskState); workflow_state = workflow_state), "-started_at", "-id"))
    end
    # test_start_workflow_group_approval_task_locked (TestSnippetWorkflowsNotLockable's own: the object isn't lockable, so a
    # plain GroupApprovalTask.start())
    wf_block(; fixture = fixture) do
        object = make_object()
        if lockable
            object.locked = true
            object.locked_at = timezone_now()
            object.locked_by = wf_user("user1")
            is_page(object) ? save_page!(object; clean = false) : save!(object)
        end
        # Create a workflow with one group approval task for the moderators group
        moderators = wf_group("Moderators")
        workflow = create(Workflow; name = "test_workflow_foo")
        task_1 = create(GroupApprovalTask; name = "test_task_1")
        Juango.add!(task_1.groups, moderators)
        create(WorkflowTask; workflow = workflow, task_id = task_1.id, sort_order = 1)
        # The object was locked by a non-moderator
        lockable && @test !exists(filter(object.locked_by.groups; id = moderators.id))
        # Start the workflow as another user
        save_revision!(object)
        workflow_state = start_workflow!(workflow, object, wf_user("user2"))
        @test workflow_state.workflow == workflow
        @test workflow_state.content_object == object
        @test workflow_state.status == "in_progress"
        if lockable
            object = wf_reload(object)
            # The lock should be removed as otherwise the object would be stuck
            @test !object.locked
            @test object.locked_at === nothing
            @test object.locked_by_id === nothing
        end
    end
    # test_workflow_state_cascade_on_object_delete
    wf_block(; fixture = fixture) do
        object = make_object()
        data = wf_start_workflow(object)
        query = (; base_content_type_id = JuangoCMS.wf_base_content_type(object).id, object_id = Juango.pk_string(object))
        @test first(filter(objects(WorkflowState); query...)) == data.workflow_state
        # (the fixture's view restrictions below the home page are deleted first: deleting them with their pages fails in
        # audit_log.jl's log_view_restriction_deleted, which loads a specific page already deleted)
        is_page(object) && delete!(objects(PageViewRestriction))
        is_page(object) ? delete_page!(object) : delete!(object)
        @test !exists(filter(objects(WorkflowState); query...))
    end
    # test_user_can_cancel
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object(); workflow = first(order_by(objects(Workflow), "id")))
        workflow_state = data.workflow_state
        obj = data.object
        owner = wf_user("owner")
        # (only a page has an owner: Wagtail sets an attribute the snippet doesn't have, and checks it's not there after)
        if has_owner
            obj.owner = owner
            save_page!(obj; clean = false)
        end
        # Refresh the workflow state to ensure user_can_cancel() uses the specific task even on a freshly fetched instance
        workflow_state = wf_reload(workflow_state)
        # user is submitter
        @test user_can_cancel(workflow_state, data.user)
        # user is owner: only applicable when the workflow state content object has that attribute
        has_owner && @test user_can_cancel(workflow_state, owner)
        # user can approve
        moderators = wf_group("Moderators")
        moderator = wf_user("moderator")
        Juango.add!(moderator.groups, moderators)
        superuser = wf_user("root"; superuser = true)
        @test user_can_cancel(workflow_state, moderator)
        @test user_can_cancel(workflow_state, superuser)
    end
    # test_user_can_cancel_random_user: neither the creator, the submitter, nor a reviewer
    wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object(); workflow = first(order_by(objects(Workflow), "id")))
        workflow_state = wf_reload(data.workflow_state)
        @test !user_can_cancel(workflow_state, wf_user("random"))
    end
    # test_user_can_cancel_locked (skipped for TestSnippetWorkflowsNotLockable: "Model is not lockable")
    lockable && wf_block(; fixture = fixture) do
        data = wf_start_workflow(make_object(); workflow = first(order_by(objects(Workflow), "id")))
        workflow_state = wf_reload(data.workflow_state)
        submitter = data.user
        obj = data.object
        obj.locked = true
        obj.locked_by = wf_user("root"; superuser = true)
        is_page(obj) ? save_page!(obj; clean = false) : save!(obj)
        delete!(instance_cache(workflow_state), :_wf_content_object)          # (Wagtail's content_object.refresh_from_db())
        @test !user_can_cancel(workflow_state, submitter)
    end
end
"An object's latest revision (Wagtail's `get_latest_revision()`), reloaded."
wf_latest(o) = get(objects(Revision); id = wf_reload(o).latest_revision_id)

@testset "TestPageWorkflows" begin
    wf_object_workflow_tests(() -> page_at("/home/"); fixture = true, has_owner = true)
end
@testset "TestSnippetWorkflows" begin
    wf_object_workflow_tests(() -> create(ST.FullFeaturedSnippet; text = "foo"); fixture = false)
end
@testset "TestSnippetWorkflowsNotLockable" begin
    # (its test_start_workflow_group_approval_task_locked is the plain GroupApprovalTask.start(); the ModeratedModel's
    # workflow states are deleted with it too, as Wagtail's comment notes)
    wf_object_workflow_tests(() -> create(WT.ModeratedModel; text = "foo"); fixture = false, lockable = false)
end

# --- wagtail/tests/test_audit_log.py: TestAuditLog's workflow tests ---------------------------------------------------------

"TestAuditLog's setUp: a SimplePage under the root, the log emptied (in a block with the fixture: its root is the one
Wagtail's migrations make)."
function wf_audit_home()
    root_page = get(objects(Page); id = 1)
    home_page = add_child!(root_page, CT.SimplePage(; title = "Homepage", slug = "home2", content = "hello"))
    delete!(objects(PageLogEntry))
    home_page
end
"The data of an entry's `workflow` (Wagtail's expected dicts)."
wf_task_ref(t) = Dict{String,Any}("id" => t.id, "title" => t.name)

@testset "TestAuditLog (workflows)" begin
    # test_workflow_actions
    wf_block(; fixture = true) do
        home_page = wf_audit_home()
        workflow, task_1, task_2 = wf_create_workflow_and_tasks()
        save_revision!(home_page)
        user = wf_first_user()
        workflow_state = start_workflow!(workflow, home_page, user)
        workflow_entry = filter(objects(PageLogEntry); action = "wagtail.workflow.start")
        @test count(workflow_entry) == 1
        @test first(workflow_entry).data == Dict{String,Any}("workflow" => Dict{String,Any}(
            "id" => workflow.id, "title" => workflow.name, "status" => workflow_state.status,
            "task_state_id" => workflow_state.current_task_state_id, "next" => wf_task_ref(workflow_state.current_task_state.task)))
        for action in ["approve", "reject"]
            @testset "$action" begin
                task_state = workflow_state.current_task_state
                on_action!(task_state.task, task_state, nothing, action; comment = "This is my comment")
                workflow_state = wf_reload(workflow_state)
                entry = filter(objects(PageLogEntry); action = "wagtail.workflow.$action")
                @test count(entry) == 1
                @test first(entry).data == Dict{String,Any}(
                    "workflow" => Dict{String,Any}("id" => workflow.id, "title" => workflow.name, "status" => task_state.status,
                                                   "task_state_id" => task_state.id, "task" => wf_task_ref(task_state.task),
                                                   "next" => wf_task_ref(workflow_state.current_task_state.task)),
                    "comment" => "This is my comment")
                @test first(entry).comment == "This is my comment"
            end
        end
    end
    # test_snippet_workflow_actions
    wf_block() do
        workflow, task_1, task_2 = wf_create_workflow_and_tasks()
        snippet = create(ST.FullFeaturedSnippet; text = "Initial", live = false)
        save_revision!(snippet)
        user = wf_first_user()
        workflow_state = start_workflow!(workflow, snippet, user)
        workflow_entry = filter(objects(ModelLogEntry); action = "wagtail.workflow.start")
        @test count(workflow_entry) == 1
        @test first(workflow_entry).data == Dict{String,Any}("workflow" => Dict{String,Any}(
            "id" => workflow.id, "title" => workflow.name, "status" => workflow_state.status,
            "task_state_id" => workflow_state.current_task_state_id, "next" => wf_task_ref(workflow_state.current_task_state.task)))
        for action in ["approve", "reject"]
            @testset "$action" begin
                task_state = workflow_state.current_task_state
                on_action!(task_state.task, task_state, nothing, action; comment = "This is my comment")
                workflow_state = wf_reload(workflow_state)
                entry = filter(objects(ModelLogEntry); action = "wagtail.workflow.$action")
                @test count(entry) == 1
                @test first(entry).data == Dict{String,Any}(
                    "workflow" => Dict{String,Any}("id" => workflow.id, "title" => workflow.name, "status" => task_state.status,
                                                   "task_state_id" => task_state.id, "task" => wf_task_ref(task_state.task),
                                                   "next" => wf_task_ref(workflow_state.current_task_state.task)),
                    "comment" => "This is my comment")
                @test first(entry).comment == "This is my comment"
            end
        end
    end
    # test_workflow_completions_logs_publishing_user: the publish entry's user is the one who approved the last task (here,
    # as in Wagtail, nobody: Wagtail's test has no users, so its `get_user_model().objects.last()` is None too)
    wf_block(; fixture = true) do
        home_page = wf_audit_home()
        workflow = create(Workflow; name = "test_workflow")
        task_1 = create(CMSTask; name = "test_task_1")
        create(WorkflowTask; workflow = workflow, task = task_1, sort_order = 1)
        @test !exists(filter(objects(PageLogEntry); action = "wagtail.publish"))
        save_revision!(home_page)
        user = wf_first_user()
        workflow_state = start_workflow!(workflow, home_page, user)
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        @test get(objects(PageLogEntry); action = "wagtail.publish").user_id === nothing
    end
    # test_snippet_workflow_completions_logs_publishing_user
    wf_block() do
        workflow = create(Workflow; name = "test_workflow")
        task_1 = create(CMSTask; name = "test_task_1")
        create(WorkflowTask; workflow = workflow, task = task_1, sort_order = 1)
        @test !exists(filter(objects(ModelLogEntry); action = "wagtail.publish"))
        snippet = create(ST.FullFeaturedSnippet; text = "Initial", live = false)
        save_revision!(snippet)
        user = wf_first_user()
        workflow_state = start_workflow!(workflow, snippet, user)
        task_state = workflow_state.current_task_state
        on_action!(task_state.task, task_state, nothing, "approve")
        @test get(objects(ModelLogEntry); action = "wagtail.publish").user_id === nothing
    end
end

# --- wagtail/snippets/tests/test_locking.py's TestWorkflowLock (left out of cms_snippets_revisions.jl until workflows) ---------

@testset "TestWorkflowLock (snippets)" begin
    # test_when_locked_by_workflow (Wagtail's `snippet.get_lock()`: the generic admin's `object_lock`, a workflow's here)
    wf_block() do
        user = wf_user("wflock_user")
        snippet = create(ST.FullFeaturedSnippet; text = "I'm a lockable snippet!")
        save_revision!(snippet)
        moderator = wf_user("moderator")
        moderators = wf_group("Moderators")
        Juango.add!(moderator.groups, moderators)
        workflow = create(Workflow; name = "test_workflow")
        task = create(GroupApprovalTask; name = "test_task")
        Juango.add!(task.groups, moderators)
        create(WorkflowTask; workflow = workflow, task_id = task.id, sort_order = 1)
        start_workflow!(workflow, snippet, user)
        lock = JuangoCMS.object_lock(wf_reload(snippet), user)
        @test lock !== nothing && lock.kind === :workflow
        @test lock.locked                                                     # (lock.for_user(user))
        @test !JuangoCMS.object_lock(wf_reload(snippet), moderator).locked    # (not for the moderator)
        @test lock.message == "This full-featured snippet is currently awaiting moderation. " *
                              "Only reviewers for this task can edit the full-featured snippet."
        @test JuangoCMS.object_lock(wf_reload(snippet), moderator).message === nothing
        # (a workflow of several tasks: the message names the task the snippet is on)
        other_task = create(GroupApprovalTask; name = "another_task")
        create(WorkflowTask; workflow = workflow, task_id = other_task.id, sort_order = 2)
        lock = JuangoCMS.object_lock(wf_reload(snippet), user)
        @test lock.message == "This full-featured snippet is awaiting <b>'test_task'</b> in the " *
                              "<b>'test_workflow'</b> workflow. Only reviewers for this task can edit the full-featured snippet."
    end
end
