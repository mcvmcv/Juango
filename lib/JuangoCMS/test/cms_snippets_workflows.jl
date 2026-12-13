# The snippet editor's workflows (src/admin/workflows.jl's viewset_workflow_*: submitting from the create and edit views,
# the task actions, restarting and cancelling, the workflow history and the cancellation's confirmation), with Wagtail's
# own tests ported from wagtail/snippets/tests/test_workflows.py, for FullFeaturedSnippet and (the NotLockable classes)
# ModeratedModel. Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where it
# would be: breadcrumbs' markup and assertNumQueries. freezegun's times are set on the rows afterwards (al_set_times!).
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

"The cells of the table in a tab of the workflow history's detail, as Wagtail's tests read them (each cell's text)."
function al_cells(html, tab)
    sec = match(Regex("<section id=\"$tab\".*?<tbody>(.*?)</tbody>", "s"), html).captures[1]
    [[strip(replace(Juango.html_unescape(replace(td.captures[1], r"<[^>]*>" => " ")), r"\s+" => " ")) for td in eachmatch(r"<td[^>]*>(.*?)</td>"s, tr.captures[1])]
     for tr in eachmatch(r"<tr>(.*?)</tr>"s, sec)]
end
"""
freezegun's times for TestWorkflowHistory (Wagtail's `timestamps`): the revisions', the workflow's start and the task states'
ends set to them in order (the first revision, the start, the first task state's end, the second revision, the second
task state's end); the times as the page shows them.
"""
function al_set_times!(t)
    times = [DateTime(2020, 1, 1, 10), DateTime(2020, 1, 1, 11), DateTime(2020, 1, 2, 12), DateTime(2020, 1, 3, 13), DateTime(2020, 1, 4, 14)]
    revs = collect(order_by(filter(objects(Revision); id__in = Any[s.revision_id for s in filter(objects(TaskState); workflow_state_id = t.workflow_state.id)]), "id"))
    aware = [revs[1].created_at isa Juango.TimeZones.ZonedDateTime ? Juango.TimeZones.ZonedDateTime(x, Juango.UTC_TZ) : x for x in times]
    update!(filter(objects(Revision); id = revs[1].id); created_at = aware[1])
    length(revs) > 1 && update!(filter(objects(Revision); id = revs[2].id); created_at = aware[4])
    update!(filter(objects(WorkflowState); id = t.workflow_state.id); created_at = aware[2])
    states = collect(order_by(filter(objects(TaskState); workflow_state_id = t.workflow_state.id), "id"))
    for (s, k) in zip(states, (3, 5))
        s.finished_at === nothing || update!(filter(objects(TaskState); id = s.id); finished_at = aware[k])
    end
    [string(Juango.render(Juango.Template("{{ t|date:\"j M Y H:i\" }}"), Dict{String,Any}("t" => x))) for x in aware]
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
    # test_get_detail
    cm_history_block() do t
        task_state = specific(t.workflow_state.current_task_state)
        on_action!(specific(task_state.task), task_state, t.moderator, "reject")
        save_revision!((o = sn_reload(t.object); o.text = "Edited!"; o); user = t.user)   # (Wagtail's self.object, still edited)
        resume_workflow!(wf_reload(t.workflow_state); user = t.user)
        ts = al_set_times!(t)
        r = get(t.c, cm_detail_url(t))
        @test r.status == 200
        @test "cms/admin/shared/workflow_history_detail.html" in r.templates
        h = text(r)
        @test occursin(cm_sw_url(t, "edit"), h)
        @test occursin(cm_sw_url(t, "workflow_history"), h)
        @test occursin("data-controller=\"w-tabs\"", h) && occursin("class=\"tab-content\"", h)
        mod, usr = JuangoCMS.wf_display_name(t.moderator), JuangoCMS.wf_display_name(t.user)
        @test al_cells(h, "tab-tasks") == [["Initial Revision", "Rejected by $mod at $(ts[3])"], ["Edited by $usr at $(ts[4])", "In progress"]]
        @test al_cells(h, "tab-timeline") == [[ts[4], "Edited"], [ts[3], "Moderators approval Rejected by $mod"], [ts[2], "Workflow started"], [ts[1], "Edited"]]
        # Should show the currently in progress workflow with the latest revision
        @test occursin("Edited!", h)
        @test occursin("Moderators approval", h)
        @test occursin("In progress", h)
        @test occursin("test@email.com", h)
    end
    # test_get_detail_completed
    cm_history_block() do t
        task_state = specific(t.workflow_state.current_task_state)
        on_action!(specific(task_state.task), task_state, t.moderator, "reject")
        save_revision!((o = sn_reload(t.object); o.text = "Edited!"; o); user = t.user)   # (Wagtail's self.object, still edited)
        resume_workflow!(wf_reload(t.workflow_state); user = t.user)
        task_state = specific(wf_reload(t.workflow_state).current_task_state)
        on_action!(specific(task_state.task), task_state, t.moderator, "approve")
        ts = al_set_times!(t)
        mod, usr = JuangoCMS.wf_display_name(t.moderator), JuangoCMS.wf_display_name(t.user)
        r = get(t.c, cm_detail_url(t))
        @test al_cells(text(r), "tab-tasks") == [["Initial Revision", "Rejected by $mod at $(ts[3])"], ["Edited by $usr at $(ts[4])", "Approved by $mod at $(ts[5])"]]
        @test al_cells(text(r), "tab-timeline") == [[ts[5], "Workflow completed Approved"], [ts[5], "Moderators approval Approved by $mod"], [ts[4], "Edited"],
                                                     [ts[3], "Moderators approval Rejected by $mod"], [ts[2], "Workflow started"], [ts[1], "Edited"]]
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
