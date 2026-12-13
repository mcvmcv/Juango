# The snippet editor's workflows (src/admin/workflows.jl's viewset_workflow_*: submitting from the create and edit views,
# the task actions, restarting and cancelling, the workflow history and the cancellation's confirmation), with Wagtail's
# own tests ported from wagtail/snippets/tests/test_workflows.py, for FullFeaturedSnippet and (the NotLockable classes)
# ModeratedModel. Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where it
# would be: freezegun (the history's timestamps are checked to be there, not to the second), the history detail's tabs and
# timeline (JuangoCMS's detail is one table of the task states: their revisions, statuses and who finished them),
# breadcrumbs' markup and assertNumQueries.
# julia --project=test lib/JuangoCMS/test/cms_snippets_workflows.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(WF_SETUP_DONE) || include(joinpath(@__DIR__, "cms_workflows_setup.jl"))

"""
Wagtail's BaseWorkflowsTestCase: the superuser logged in, a published object of `T` ("I'm a full-featured snippet!"), and
the first workflow assigned to the model. `f(t)` gets them.
"""
function cm_snippet_workflow_block(f, @nospecialize(T); kw...)
    wf_block(; kw...) do
        c = Client(); user = cms_login(c)
        object = create(T; text = "I'm a full-featured snippet!", live = false)
        publish!(save_revision!(object))
        object = sn_reload(object)
        workflow = first(order_by(objects(Workflow), "id"))
        create(WorkflowContentType; content_type = get_for_model(T; for_concrete_model = false), workflow = workflow)
        f((; c, user, object, workflow, model = T))
    end
end
"Wagtail's `get_url(name, args)`: the object's view, or (`args = ()`) the model's."
cm_sw_url(t, name) = sn_url(t.model, name, t.object)
cm_sw_url(t, name, ::Tuple{}) = sn_url(t.model, name)

const CM_SUBMIT_BUTTON = "<button type=\"submit\" name=\"action-submit\" value=\"Submit to Moderators approval\" class=\"button\">"

for T in Any[ST.FullFeaturedSnippet, WT.ModeratedModel]
    @testset "TestCreateView$(T === WT.ModeratedModel ? "NotLockable" : "")" begin
        # test_get_workflow_buttons_shown
        cm_snippet_workflow_block(T) do t
            r = get(t.c, cm_sw_url(t, "add", ()))
            @test r.status == 200
            @test count(CM_SUBMIT_BUTTON, text(r)) == 1
        end
        # test_get_workflow_buttons_not_shown_when_workflow_disabled
        cm_snippet_workflow_block(T; WAGTAIL_WORKFLOW_ENABLED = false) do t
            r = get(t.c, cm_sw_url(t, "add", ()))
            @test r.status == 200
            @test !occursin("name=\"action-submit\"", text(r))
        end
        # test_post_submit_for_moderation
        cm_snippet_workflow_block(T) do t
            r = post(t.c, cm_sw_url(t, "add", ()), Dict("text" => "Newly created", "action-submit" => "Submit"))
            object = get(objects(T); text = "Newly created")
            @test sn_redirects(r, cm_sw_url(t, "list", ()))
            @test object isa T
            # The object should be created, but not live
            @test object.text == "Newly created"
            @test object.live == false
            @test object.first_published_at === nothing
            # The object should now be in moderation
            @test current_workflow_state(object).status == "in_progress"
            # There should be a draft revision with the data
            latest = get(objects(Revision); id = object.latest_revision_id)
            @test latest.object_str == "Newly created"
            # The current task state should point to the latest revision
            @test current_workflow_task_state(object).revision_id == latest.id
        end
    end

    @testset "TestEditView$(T === WT.ModeratedModel ? "NotLockable" : "")" begin
        # test_get_workflow_buttons_shown
        cm_snippet_workflow_block(T) do t
            r = get(t.c, cm_sw_url(t, "edit"))
            @test r.status == 200
            @test count(CM_SUBMIT_BUTTON, text(r)) == 1
        end
        # test_get_workflow_buttons_not_shown_when_workflow_disabled
        cm_snippet_workflow_block(T; WAGTAIL_WORKFLOW_ENABLED = false) do t
            r = get(t.c, cm_sw_url(t, "edit"))
            @test r.status == 200
            @test !occursin("name=\"action-submit\"", text(r))
        end
        # test_post_submit_for_moderation
        cm_snippet_workflow_block(T) do t
            r = post(t.c, cm_sw_url(t, "edit"), Dict("text" => "Edited!", "action-submit" => "Submit"))
            object = sn_reload(t.object)
            @test sn_redirects(r, cm_sw_url(t, "list", ()))
            @test object isa T
            # The live instance should still be live and should not be updated
            @test object.text == "I'm a full-featured snippet!"
            @test object.live == true
            @test object.first_published_at !== nothing
            @test object.has_unpublished_changes == true
            # The object should now be in moderation
            @test current_workflow_state(object).status == "in_progress"
            # There should be a draft revision with the changes
            latest = get(objects(Revision); id = object.latest_revision_id)
            @test latest.object_str == "Edited!"
            # The current task state should point to the latest revision
            @test current_workflow_task_state(object).revision_id == latest.id
        end
    end
end

@testset "TestWorkflowHistory" begin
    # (TestWorkflowHistory's setUp: a moderator, the object edited ("Edited!") and a revision saved, and the workflow started)
    function cm_history_block(f; kw...)
        cm_snippet_workflow_block(ST.FullFeaturedSnippet; kw...) do t
            # (Wagtail's `create_superuser("moderator")`: a key of its own, as the logged-in user's is the next free one)
            delete!(filter(objects(Juango.User); username = "cm-sw-moderator"))
            moderator = create(Juango.User; id = 9890, username = "cm-sw-moderator", email = "cm-sw-moderator@example.com", is_superuser = true,
                               is_staff = true, is_active = true)
            object = t.object
            object.text = "Edited!"
            save_revision!(object)
            workflow_state = start_workflow!(t.workflow, object, t.user)
            f((; t..., object, moderator, workflow_state))
        end
    end
    cm_detail_url(t) = sn_url(t.model, "workflow_history_detail", t.object; workflow_state_id = t.workflow_state.id)
    # test_get_index
    cm_history_block() do t
        r = get(t.c, cm_sw_url(t, "workflow_history"))
        @test r.status == 200
        @test "cms/admin/shared/workflow_history.html" in r.templates
        h = text(r)
        @test occursin(cm_sw_url(t, "edit"), h)
        @test occursin(cm_detail_url(t), h)
        # Should show the currently in progress workflow
        @test occursin("Moderators approval", h)
        @test occursin("In progress", h)
        @test occursin("test@email.com", h)
    end
    # test_get_index_with_bad_permissions
    cm_history_block() do t
        sn_demote!(t.user)                     # (Remove privileges from user)
        r = get(t.c, cm_sw_url(t, "workflow_history"))
        @test sn_redirects(r, reverse_url("cmsadmin:home"))
    end
    # test_get_detail (the task states' table: JuangoCMS's detail has no timeline tab)
    cm_history_block() do t
        task_state = specific(t.workflow_state.current_task_state)
        on_action!(specific(task_state.task), task_state, t.moderator, "reject")
        save_revision!(sn_reload(t.object); user = t.user)
        resume_workflow!(wf_reload(t.workflow_state); user = t.user)
        r = get(t.c, cm_detail_url(t))
        @test r.status == 200
        @test "cms/admin/shared/workflow_history_detail.html" in r.templates
        h = text(r)
        @test occursin(cm_sw_url(t, "edit"), h)
        @test occursin(cm_sw_url(t, "workflow_history"), h)
        @test occursin("Rejected", h) && occursin(string(t.moderator), h)
        # Should show the currently in progress workflow with the latest revision
        @test occursin("Edited!", h)
        @test occursin("Moderators approval", h)
        @test occursin("In progress", h)
        @test occursin("test@email.com", h)
    end
    # test_get_detail_completed ("Workflow completed" is the timeline's: here the workflow's status, Approved)
    cm_history_block() do t
        task_state = specific(t.workflow_state.current_task_state)
        on_action!(specific(task_state.task), task_state, t.moderator, "reject")
        save_revision!(sn_reload(t.object); user = t.user)
        resume_workflow!(wf_reload(t.workflow_state); user = t.user)
        task_state = specific(wf_reload(t.workflow_state).current_task_state)
        on_action!(specific(task_state.task), task_state, t.moderator, "approve")
        r = get(t.c, cm_detail_url(t))
        @test r.status == 200
        @test "cms/admin/shared/workflow_history_detail.html" in r.templates
        h = text(r)
        @test occursin(cm_sw_url(t, "edit"), h)
        @test occursin(cm_sw_url(t, "workflow_history"), h)
        @test occursin("Rejected", h) && occursin("Approved", h)
        # Should show the completed workflow with the latest revision
        @test occursin("Edited!", h)
        @test occursin("Moderators approval", h)
        @test occursin("test@email.com", h)
        @test !occursin("In progress", h)
    end
    # test_get_detail_with_bad_permissions
    cm_history_block() do t
        sn_demote!(t.user)                     # (Remove privileges from user)
        r = get(t.c, cm_detail_url(t))
        @test sn_redirects(r, reverse_url("cmsadmin:home"))
    end
    # test_get_history_renders_comment
    cm_history_block() do t
        reject_task!(specific(wf_reload(t.workflow_state).current_task_state); comment = "Can be better")
        # (the comment in the log entry, in the History view: the main one, not the Workflow History view)
        r = get(t.c, cm_sw_url(t, "history"))
        @test occursin("Comment: <em>Can be better</em>", text(r))
    end
end

@testset "TestConfirmWorkflowCancellation" begin
    function cm_cancellation_block(f; kw...)
        cm_snippet_workflow_block(ST.FullFeaturedSnippet; kw...) do t
            object = t.object
            object.text = "Edited!"
            save_revision!(object)
            start_workflow!(t.workflow, object, t.user)
            f(t)
        end
    end
    # test_get_confirm_workflow_cancellation
    cm_cancellation_block() do t
        r = get(t.c, cm_sw_url(t, "confirm_workflow_cancellation"))
        @test r.status == 200
        @test "cms/admin/shared/confirm_workflow_cancellation.html" in r.templates
        h = sn_json(r)["html"]
        @test occursin("Publishing this full-featured snippet will cancel the current workflow.", h)
        @test occursin("Would you still like to publish this full-featured snippet?", h)
    end
    # test_get_confirm_workflow_cancellation_with_disabled_setting
    cm_cancellation_block(; WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH = false) do t
        r = get(t.c, cm_sw_url(t, "confirm_workflow_cancellation"))
        @test r.status == 200
        @test !("cms/admin/shared/confirm_workflow_cancellation.html" in r.templates)
        @test sn_json(r) == Dict("step" => "no_confirmation_needed")
    end
end
