# The workflows' admin (Wagtail's wagtail.admin.views.workflows, the page editor's workflow actions and
# views/generic/workflow.py): the workflows and their tasks (listed, created, edited, disabled and enabled, a workflow
# taken off a page), and in the page editor "Submit for moderation", "Restart workflow", "Cancel workflow" and the task's
# actions (Approve, Request changes, ...), the action views (`workflow_action`, `collect_workflow_action_data`), the
# preview of a task's revision and the workflow history of a page. The models and actions are in workflows.jl.

workflow_permission_policy() = ModelPermissionPolicy(Workflow)
task_permission_policy() = ModelPermissionPolicy(CMSTask)
wf_can(policy, req, actions...) = any(a -> user_has_permission(policy, req.user, a), actions)
wf_require(policy, req, actions...) = wf_can(policy, req, actions...) || throw(Juango.PermissionDenied())
wf_msg_success(req, s) = Juango.Messages.success!(req, s; fail_silently = true)
wf_msg_error(req, s) = Juango.Messages.error!(req, s; fail_silently = true)

# --- the page editor: which workflow action a POST asks for, and doing it -------------------------------------------------

"The workflow state the page editor shows (Wagtail's EditView `workflow_state`): the current one, else the latest."
editor_workflow_state(@nospecialize(obj)) = obj.pk === nothing ? nothing :
    something(current_workflow_state(obj), Some(first(order_by(workflow_states(obj), "-created_at", "-id"))))

"""
The workflow action an editor POST asks for (Wagtail's EditView `action_name_and_method`): `name` is "submit",
"restart_workflow", "perform_workflow_action", "cancel_workflow" or nothing; `task_action` the task's action;
`unavailable` a task action that can't be done any more (the workflow moved on since the page was loaded).
"""
function editor_workflow_post(req, @nospecialize(obj), can_submit::Bool)
    post = req.POST
    has(k) = !isempty(something(get(post, k, nothing), ""))
    ws = editor_workflow_state(obj)
    can_cancel = ws !== nothing && user_can_cancel(ws, req.user)
    task_action = nothing
    valid_action = false
    if has("action-workflow-action")
        task = current_workflow_task(obj)
        if task !== nothing
            ts_id = get(post, "workflow-task-state-id", "")
            cts = current_workflow_task_state(obj)
            if isempty(ts_id) || (cts !== nothing && string(cts.pk) == ts_id)
                v = get(post, "workflow-action-name", "")
                isempty(v) && (v = get(post, "action-workflow-action", ""))
                task_action = String(v)
                valid_action = any(a -> a[1] == task_action, get_actions(task, obj, req.user))
            end
        end
    end
    name = if has("action-submit") && can_submit
        "submit"
    elseif has("action-restart-workflow") && can_submit && can_cancel
        "restart_workflow"
    elseif has("action-workflow-action") && valid_action
        "perform_workflow_action"
    elseif has("action-cancel-workflow") && can_cancel
        "cancel_workflow"
    else
        nothing
    end
    (; name, task_action, state = ws, unavailable = has("action-workflow-action") && !valid_action)
end
editor_workflow_post(req, @nospecialize(page), perms::PagePermissionTester) = editor_workflow_post(req, page, can_submit_for_moderation(perms))

"The extra data of a task action from the editor (Wagtail's `workflow-action-extra-data`, JSON): keyword arguments."
function workflow_action_extra_data(req)
    s = get(req.POST, "workflow-action-extra-data", "")
    isempty(s) && return Pair{Symbol,Any}[]
    d = try
        Juango.JSON.parse(s)
    catch
        Dict{String,Any}()
    end
    d isa AbstractDict ? Pair{Symbol,Any}[Symbol(k) => v for (k, v) in d] : Pair{Symbol,Any}[]
end

"Cancel the editor's workflow (Wagtail's `cancel_workflow_action` / `form_invalid`), with its message."
function editor_cancel_workflow!(req, @nospecialize(obj), wf, title_message)
    cancel_workflow!(wf.state; user = req.user)
    wf_msg_success(req, title_message)
end

"""
Do a page editor's workflow action after its form is saved (Wagtail's EditView `submit_action`, `restart_workflow_action`,
`perform_workflow_action`, `cancel_workflow_action`): the response.
"""
function page_workflow_action!(req, real, page, form, wf, prev, nxt; has_changes::Bool = false)
    title = admin_display_title(page)
    comments!(rev) = process_comment_changes!(req, page, form, rev, has_changes)      # (admin/comments.jl)
    away() = redirect_to(something(nxt, explore_url_of_parent(page)))
    after() = run_hook("after_edit_page", req, page)
    if wf.name == "submit"
        comments!(save_revision!(page; user = req.user, log_action = true, previous_revision = prev))
        if wf.state !== nothing && wf.state.status == WF_NEEDS_CHANGES
            resume_workflow!(wf.state; user = req.user)          # (resubmitting: the workflow goes on where it stopped)
        else
            start_workflow!(get_workflow(page), page, req.user)
        end
        wf_msg_success(req, fmt("Page '%(page_title)s' has been submitted for moderation.", (; page_title = title)))
        r = after(); r === nothing || return r
        return away()
    elseif wf.name == "restart_workflow"
        comments!(save_revision!(page; user = req.user, log_action = true, previous_revision = prev))
        cancel_workflow!(wf.state; user = req.user)
        start_workflow!(get_workflow(page), page, req.user)
        wf_msg_success(req, fmt("Workflow on page '%(page_title)s' has been restarted.", (; page_title = title)))
        r = after(); r === nothing || return r
        return away()
    elseif wf.name == "perform_workflow_action"
        Juango.has_changed(form) && comments!(save_revision!(page; user = req.user, log_action = true, previous_revision = prev))
        on_action!(current_workflow_task(real), current_workflow_task_state(real), req.user, wf.task_action; workflow_action_extra_data(req)...)
        msg = prev === nothing ? "Page '%(page_title)s' has been updated." : "Page '%(page_title)s' has been replaced with version from %(timestamp)s."
        wf_msg_success(req, fmt(msg, (; page_title = title, timestamp = prev === nothing ? "" : revision_timestamp(prev))))
        r = after(); r === nothing || return r
        return away()
    else                                               # cancel_workflow: the edit saved, and back to the editor
        cancel_workflow!(wf.state; user = req.user)
        comments!(save_revision!(page; user = req.user, log_action = true, previous_revision = prev))
        wf_msg_success(req, fmt("Workflow on page '%(page_title)s' has been cancelled.", (; page_title = title)))
        r = after(); r === nothing || return r
        return redirect_to(admin_url("edit"; page_id = page.id) * (nxt === nothing ? "" : "?next=" * next_quote(nxt)))
    end
end

"The editor's workflow context without workflows."
no_workflow_extras() = (; workflow_state = nothing, workflow_actions = Any[], can_submit_for_moderation = false, can_restart_workflow = false,
                        can_cancel_workflow = false, workflow_tasks = Any[], current_task_state = nothing, workflow_lock_message = nothing,
                        publishing_will_cancel_workflow = false, submit_label = "")
"The editor's workflow context for an object (Wagtail's EditView context and its action menu's workflow items)."
function editor_workflow_extras(req, @nospecialize(obj), can_submit::Bool, action_url_name::Function)
    workflows_enabled() || return no_workflow_extras()
    ws = editor_workflow_state(obj)
    active = ws !== nothing && workflow_state_is_active(ws)
    cts = current_workflow_task_state(obj)
    task = cts === nothing ? nothing : specific(cts.task)
    actions = Any[]
    if task !== nothing
        for (name, label, modal) in get_actions(task, obj, req.user)
            push!(actions, Dict{String,Any}("name" => name, "label" => label, "modal" => modal, "task_state_id" => cts.id,
                                            "url" => action_url_name(name, cts.id)))
        end
    end
    can_cancel = active && user_can_cancel(ws, req.user)
    wl = workflow_lock(obj, req.user)
    tasks = active ? all_tasks_with_status(ws) : Any[]
    # (Wagtail's SubmitForModerationMenuItem label: "Resubmit to <task>" after changes were asked for, else "Submit to <workflow>")
    submit_label = if active && ws.status == WF_NEEDS_CHANGES && ws.current_task_state_id !== nothing
        fmt("Resubmit to %(task_name)s", (; task_name = ws.current_task_state.task.name))
    else
        w = can_submit ? get_workflow(obj) : nothing
        w === nothing ? gettext("Submit for moderation") : fmt("Submit to %(workflow_name)s", (; workflow_name = w.name))
    end
    (; workflow_state = active ? ws : nothing, workflow_actions = actions, can_submit_for_moderation = can_submit,
       can_restart_workflow = can_submit && can_cancel, can_cancel_workflow = can_cancel, workflow_tasks = tasks,
       current_task_state = cts, workflow_lock_message = wl !== nothing && wl.locked ? SafeString(wl.message) : nothing,
       publishing_will_cancel_workflow = !isempty(tasks) && wf_setting(:WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH, true) !== false,
       submit_label = submit_label)
end
"Whether a page create view's POST submits the new page for moderation (Wagtail's `action-submit` with the parent's `has_workflow`)."
page_create_submits(req, @nospecialize(parent)) = !isempty(something(get(req.POST, "action-submit", nothing), "")) && has_workflow(parent)
"The page create view's workflow context (Wagtail's SubmitForModerationMenuItem for `create`: the parent's workflow)."
function page_create_workflow_extras(@nospecialize(parent))
    w = has_workflow(parent) ? get_workflow(parent) : nothing
    (; no_workflow_extras()..., can_submit_for_moderation = w !== nothing,
       submit_label = w === nothing ? "" : fmt("Submit to %(workflow_name)s", (; workflow_name = w.name)))
end
page_workflow_extras(req, real, perms) =
    (; editor_workflow_extras(req, real, can_submit_for_moderation(perms),
                              (name, tsid) -> admin_url("workflow_action"; page_id = real.id, action_name = name, task_state_id = tsid))...,
       editor_lock_status(req, real, can_lock(perms))...)

"""
The editor's lock status (Wagtail's status side panel: the lock's `get_locked_by` and `get_description`): a basic lock
("Locked by you"), else the workflow's ("Locked by workflow", or "Unlocked" for a reviewer who may lock), else "Unlocked".
"""
function editor_lock_status(req, @nospecialize(obj), user_can_lock::Bool)
    model_name = string(modelmeta(is_page(obj) ? Page : typeof(obj)).verbose_name)
    if (is_page(obj) || is_lockable_model(typeof(obj))) && obj.locked === true
        mine = req.user !== nothing && obj.locked_by_id == req.user.pk
        return (; lock_locked_by = mine ? gettext("Locked by you") : gettext("Locked by another user"),
                  lock_description = mine ? fmt("Only you can make changes while the %(model_name)s is locked", (; model_name)) :
                                            fmt("Only %(user)s can make changes while the %(model_name)s is locked",
                                                (; user = user_display_name(obj.locked_by), model_name)))
    end
    if workflows_enabled() && uses_workflows(typeof(obj)) && current_workflow_task(obj) !== nothing
        return user_can_lock ?
            (; lock_locked_by = gettext("Unlocked"),
               lock_description = uppercasefirst(fmt("Reviewers can edit this %(model_name)s – lock it to prevent other reviewers from editing", (; model_name)))) :
            (; lock_locked_by = gettext("Locked by workflow"),
               lock_description = uppercasefirst(fmt("Only reviewers can edit and approve the %(model_name)s", (; model_name))))
    end
    (; lock_locked_by = gettext("Unlocked"), lock_description = uppercasefirst(fmt("Anyone can edit this %(model_name)s", (; model_name))))
end

# --- the task action views (Wagtail's WorkflowAction, CollectWorkflowActionData, ConfirmWorkflowCancellation) ------------

"The comment form of a task action (Wagtail's TaskStateCommentForm)."
task_state_comment_form(; data = nothing) =
    Juango.Form([:comment => Juango.CharField(required = false, label = gettext("Comment"), widget = Juango.Textarea())]; data = data,
                name = "TaskStateCommentForm")

is_xhr(req) = something(Juango.header(req, "X-Requested-With"), "") == "XMLHttpRequest"
wf_json(d) = HttpResponse(Juango.JSON.json(d); content_type = "application/json")

"The task state and task of an action on an object, checked (Wagtail's BaseWorkflowFormView): `(ts, task, modal, verbose)` or a response."
function workflow_action_target(req, @nospecialize(obj), action_name, task_state_id, redirect_url, not_in_moderation)
    # (the object's task state first, a 404 otherwise, as Wagtail's `setup`; then whether it's in moderation, its `dispatch`)
    ts = first(filter(task_states_for(obj); id = task_state_id))
    ts === nothing && throw(Http404("No task state $task_state_id"))
    if !workflow_in_progress(obj)
        wf_msg_error(req, not_in_moderation)
        return redirect_to(redirect_url)
    end
    ts = specific(ts)
    task = specific(ts.task)
    available = false; modal = false; verbose = ""
    for (name, label, m) in get_actions(task, obj, req.user)
        name == action_name || continue
        available = true
        m && (modal = true; verbose = label)
    end
    available || throw(Juango.PermissionDenied())
    (ts, task, modal, verbose)
end

"The action's form, in a modal (Wagtail's `render_modal_workflow`: JSON, `{\"step\": \"action\", \"html\": ...}`)."
function render_workflow_action_form(req, @nospecialize(obj), task, action_name, verbose, ts, form, submit_url)
    tpl = get_template_for_action(task, action_name)
    tpl = isempty(tpl) ? ADMIN_TEMPLATES * "shared/workflow_action_modal.html" : tpl
    ctx = admin_context(req, isempty(verbose) ? action_name : verbose; object = obj, action = action_name, action_verbose = verbose,
                        task_state = ts, submit_url = submit_url, form = form)
    wf_json_with_html(req, tpl, ctx, Dict{String,Any}("step" => "action"))
end
"A JSON response with a template's HTML (`html`)."
function wf_json_with_html(req, tpl, ctx, d)
    d["html"] = String(copy(render(req, tpl, ctx).body))
    wf_json(d)
end

"""
A task action on an object (Wagtail's WorkflowAction view): GET, the action's form (a comment); POST, the action done
(`on_action!`), then back to the editor (JSON `{"step": "success", "redirect": url}` for an XMLHttpRequest).
"""
function object_workflow_action(req, @nospecialize(obj), action_name, task_state_id, redirect_url, submit_url, not_in_moderation)
    t = workflow_action_target(req, obj, action_name, task_state_id, redirect_url, not_in_moderation)
    t isa HttpResponse && return t
    ts, task, modal, verbose = t
    form_class = get_form_for_action(task, action_name)
    if req.method == "POST"
        if form_class === nothing
            r = on_action!(task, ts, req.user, action_name)
            r isa AbstractString && (redirect_url = r)
        else
            form = form_class(; data = req.POST)
            if Juango.is_valid(form)
                r = on_action!(task, ts, req.user, action_name; task_action_form_data(form)...)
                r isa AbstractString && (redirect_url = r)
            elseif modal && is_xhr(req)
                return render_workflow_action_form(req, obj, task, action_name, verbose, ts, form, submit_url)
            end
        end
        is_xhr(req) && return wf_json(Dict{String,Any}("step" => "success", "redirect" => redirect_url))
        return redirect_to(redirect_url)
    end
    render_workflow_action_form(req, obj, task, action_name, verbose, ts, form_class === nothing ? nothing : form_class(), submit_url)
end
"A task action form's cleaned data as `on_action!`'s keywords (the comment \"\" when empty)."
function task_action_form_data(form)
    d = Pair{Symbol,Any}[k => v for (k, v) in form.cleaned_data]
    i = findfirst(p -> p.first === :comment, d)
    i === nothing || (d[i] = :comment => something(d[i].second, ""))
    d
end
"The data of a task action, checked and given back as JSON for the editor to do it as it saves (Wagtail's CollectWorkflowActionData)."
function object_collect_workflow_action_data(req, @nospecialize(obj), action_name, task_state_id, redirect_url, submit_url, not_in_moderation)
    t = workflow_action_target(req, obj, action_name, task_state_id, redirect_url, not_in_moderation)
    t isa HttpResponse && return t
    ts, task, modal, verbose = t
    form_class = get_form_for_action(task, action_name)
    if req.method == "POST"
        form_class === nothing && return wf_json(Dict{String,Any}("step" => "success", "cleaned_data" => Dict{String,Any}()))
        form = form_class(; data = req.POST)
        if Juango.is_valid(form)
            return wf_json(Dict{String,Any}("step" => "success",
                                            "cleaned_data" => Dict{String,Any}(string(k) => v for (k, v) in task_action_form_data(form))))
        elseif modal && is_xhr(req)
            return render_workflow_action_form(req, obj, task, action_name, verbose, ts, form, submit_url)
        end
        return redirect_to(redirect_url)
    end
    render_workflow_action_form(req, obj, task, action_name, verbose, ts, form_class === nothing ? nothing : form_class(), submit_url)
end
"Whether publishing needs the workflow cancelled first (Wagtail's ConfirmWorkflowCancellation): JSON steps."
function object_confirm_workflow_cancellation(req, @nospecialize(obj); model_name = "page")
    ws = current_workflow_state(obj)
    (ws === nothing || wf_setting(:WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH, true) === false) &&
        return wf_json(Dict{String,Any}("step" => "no_confirmation_needed"))
    ctx = admin_context(req, gettext("Publish"); needs_changes = ws.status == WF_NEEDS_CHANGES, model_name = model_name,
                        task = ws.current_task_state_id === nothing ? "" : ws.current_task_state.task.name, workflow = ws.workflow.name)
    wf_json_with_html(req, ADMIN_TEMPLATES * "shared/confirm_workflow_cancellation.html", ctx, Dict{String,Any}("step" => "confirm"))
end

function page_for_workflow_view(req, page_id)
    page = admin_page(page_id)
    can_edit(page_permissions(page, req.user)) || current_workflow_task(page) !== nothing || throw(Juango.PermissionDenied())
    page
end
page_not_in_moderation(page) = fmt("The page '%(page_title)s' is not currently awaiting moderation.", (; page_title = latest_str(page)))

function page_workflow_action_view(req::Request; page_id, action_name, task_state_id)
    page = admin_page(page_id)
    redirect_url = something(next_url(req), admin_url("edit"; page_id = page.id))
    object_workflow_action(req, page, action_name, task_state_id, redirect_url,
                           admin_url("workflow_action"; page_id = page.id, action_name = action_name, task_state_id = task_state_id),
                           page_not_in_moderation(page))
end
function page_collect_workflow_action_data_view(req::Request; page_id, action_name, task_state_id)
    page = admin_page(page_id)
    redirect_url = something(next_url(req), admin_url("edit"; page_id = page.id))
    object_collect_workflow_action_data(req, page, action_name, task_state_id, redirect_url,
                                        admin_url("collect_workflow_action_data"; page_id = page.id, action_name = action_name,
                                                  task_state_id = task_state_id), page_not_in_moderation(page))
end
page_confirm_workflow_cancellation_view(req::Request; page_id) = object_confirm_workflow_cancellation(req, admin_page(page_id))

"The revision a task is reviewing, previewed (Wagtail's PreviewRevisionForTask)."
function page_workflow_preview_view(req::Request; page_id, task_id)
    page = admin_page(page_id)
    task = first(filter(objects(CMSTask); id = task_id))
    task === nothing && throw(Http404("No task $task_id"))
    task = specific(task)
    ts = first(filter(objects(TaskState); revision__base_content_type_id = get_for_model(Page).id, revision__object_id = string(page.id),
                      task_id = task.id, status = WF_IN_PROGRESS))
    if ts === nothing
        wf_msg_error(req, fmt("The page '%(page_title)s' is not currently awaiting moderation in task '%(task_name)s'.",
                              (; page_title = latest_str(page), task_name = task.name)))
        return redirect_to(admin_url("home"))
    end
    isempty(get_actions(task, page, req.user)) && throw(Juango.PermissionDenied())     # (only its reviewers: Wagtail's check)
    serve_preview(revision_object(ts.revision), req)
end

"A page's workflow history (Wagtail's WorkflowHistoryView): its workflow states, the latest first."
function page_workflow_history_view(req::Request; page_id)
    page = admin_page(page_id)
    can_edit(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    states = collect(order_by(workflow_states(page), "-created_at", "-id"))
    render_admin(req, "pages/workflow_history.html", fmt("Workflow history for %(title)s", (; title = admin_display_title(page)));
                 page = page, object = page, workflow_states = states,
                 detail_url = ws -> admin_url("workflow_history_detail"; page_id = page.id, workflow_state_id = ws.id))
end
"""
    workflow_history_detail_context(workflow_state) -> NamedTuple

What a workflow state's history page shows (Wagtail's WorkflowHistoryDetailView): `rows` (each task's task states),
`tasks`, `task_states_by_revision` (the "Tasks" tab: each revision a task state was for, oldest first, with the task
state of each task, or nothing) and `timeline` (the "Timeline" tab: the workflow's start and end, the revisions and the
finished task states, the latest first).
"""
function workflow_history_detail_context(ws)
    tasks = workflow_tasks_list(ws.workflow)
    task_states = collect(order_by(filter(objects(TaskState); workflow_state_id = ws.id), "started_at", "id"))
    rows = Any[Dict{String,Any}("task" => t, "task_states" => [s for s in task_states if s.task_id == t.id]) for t in tasks]
    rev_ids = unique(Any[s.revision_id for s in task_states if s.revision_id !== nothing])
    revisions = isempty(rev_ids) ? Any[] : collect(order_by(filter(objects(Revision); id__in = rev_ids), "created_at", "id"))
    user_name(id) = id === nothing ? nothing : (u = first(filter(objects(Juango.get_user_model()); pk = id)); u === nothing ? nothing : wf_display_name(u))
    by_revision = Any[]
    for (i, r) in enumerate(revisions)
        cells = Any[]
        for t in tasks
            k = findlast(s -> s.revision_id == r.id && s.task_id == t.id, task_states)
            ts = k === nothing ? nothing : task_states[k]
            push!(cells, ts === nothing ? nothing :
                  Dict{String,Any}("task_state" => ts, "finished" => ts.status in ("approved", "rejected"), "finished_by" => user_name(ts.finished_by_id),
                                   "comment" => something(ts.comment, "")))
        end
        push!(by_revision, Dict{String,Any}("revision" => r, "first" => i == 1, "user" => user_name(r.user_id), "cells" => cells))
    end
    timeline = Any[Dict{String,Any}("time" => ws.created_at, "action" => "workflow_started", "workflow_state" => ws)]
    completed = Any[s for s in task_states if s.finished_at !== nothing && s.status != "cancelled"]
    if !(ws.status in (WF_IN_PROGRESS, WF_NEEDS_CHANGES)) && !isempty(completed)
        last_ts = completed[argmax([s.finished_at for s in completed])]
        push!(timeline, Dict{String,Any}("time" => last_ts.finished_at + Dates.Millisecond(1), "action" => "workflow_completed", "workflow_state" => ws))
    end
    for r in revisions
        # (no "by": Wagtail's template asks the revision's user of a variable that isn't there, and its tests expect that)
        push!(timeline, Dict{String,Any}("time" => r.created_at, "action" => "edited", "revision" => r))
    end
    for s in completed
        push!(timeline, Dict{String,Any}("time" => s.finished_at, "action" => "task_completed", "task_state" => s, "task_name" => specific(s.task).name,
                                         "finished_by" => user_name(s.finished_by_id), "comment" => something(s.comment, "")))
    end
    sort!(timeline; by = t -> t["time"], rev = true)
    (; rows, task_states, tasks, task_states_by_revision = by_revision, timeline)
end

"One workflow state's history (Wagtail's WorkflowHistoryDetailView): its tasks and their task states, by revision and as a timeline."
function page_workflow_history_detail_view(req::Request; page_id, workflow_state_id)
    page = admin_page(page_id)
    can_edit(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    ws = first(filter(workflow_states(page); id = workflow_state_id))
    ws === nothing && throw(Http404("No workflow state $workflow_state_id"))
    render_admin(req, "shared/workflow_history_detail.html", fmt("Workflow progress for %(title)s", (; title = admin_display_title(page)));
                 object = page, workflow_state = ws, workflow_history_detail_context(ws)...,
                 edit_url = admin_url("edit"; page_id = page.id), workflow_history_url = admin_url("workflow_history"; page_id = page.id),
                 header_subtitle = latest_str(page))
end

# --- the snippet editor's workflows (Wagtail's CreateEditViewOptionalFeaturesMixin and the snippets' workflow views) ------

"Whether a viewset's model goes through workflows (Wagtail's snippet viewset `workflow_enabled`: a WorkflowMixin; not pages)."
viewset_uses_workflows(vs::ModelViewSet) = !is_page_model(vs.model) && uses_workflows(vs.model)
"The editor's workflow (Wagtail's `workflow`): the object's, or for a new one its model's default."
viewset_workflow(vs::ModelViewSet, @nospecialize(obj)) = obj === nothing || obj.pk === nothing ? get_default_workflow(vs.model) : get_workflow(obj)

"""
The workflow action a snippet editor POST asks for (Wagtail's `get_available_actions` and `get_action`), as
`editor_workflow_post`'s: a new object may only be submitted (when its model has a default workflow).
"""
function viewset_workflow_post(vs::ModelViewSet, req, @nospecialize(live_obj))
    none = (; name = nothing, task_action = nothing, state = nothing, unavailable = false)
    (viewset_uses_workflows(vs) && workflows_enabled()) || return none
    w = viewset_workflow(vs, live_obj)
    live_obj === nothing && return w !== nothing && !isempty(something(get(req.POST, "action-submit", nothing), "")) ? (; none..., name = "submit") : none
    wf = editor_workflow_post(req, live_obj, w !== nothing)
    # (a workflow in progress can't be restarted, only one that needs changes: Wagtail's `not workflow_in_progress`)
    wf.name == "restart_workflow" && workflow_in_progress(live_obj) ? (; wf..., name = nothing) : wf
end

"""
The snippet editor's workflow context (Wagtail's action menu items: SubmitForModerationMenuItem, the task's actions,
RestartWorkflowMenuItem, CancelWorkflowMenuItem; and the views' `workflow_history_url`, `confirm_workflow_cancellation_url`).
"""
function viewset_workflow_context(vs::ModelViewSet, req, @nospecialize(obj), creating::Bool, locked::Bool)
    off = (; no_workflow_extras()..., workflow_enabled = false, workflow_history_url = nothing, confirm_workflow_cancellation_url = nothing)
    (viewset_uses_workflows(vs) && workflows_enabled()) || return off
    w = viewset_workflow(vs, creating ? nothing : obj)
    w === nothing && creating && return off
    can_submit = !locked && w !== nothing && (creating || !workflow_in_progress(obj))
    ex = editor_workflow_extras(req, obj, can_submit, (name, tsid) -> viewset_url(vs, "workflow_action", obj; action_name = name, task_state_id = tsid))
    (; ex..., workflow_actions = creating || locked ? Any[] : ex.workflow_actions, workflow_enabled = w !== nothing,
       workflow_history_url = creating ? nothing : viewset_url(vs, "workflow_history", obj),
       confirm_workflow_cancellation_url = creating ? nothing : viewset_url(vs, "confirm_workflow_cancellation", obj))
end

"""
Do a snippet editor's workflow action after its object is saved (Wagtail's `submit_action`, `restart_workflow_action`,
`cancel_workflow_action`, `workflow_action_action`), with the success message (Wagtail's `get_success_message`).
"""
function viewset_workflow_action!(vs::ModelViewSet, req, @nospecialize(obj), wf; creating::Bool = false)
    name = (; model_name = viewset_title_name(vs), object = latest_str(obj))
    if wf.name == "submit"
        if wf.state !== nothing && wf.state.status == WF_NEEDS_CHANGES
            resume_workflow!(wf.state; user = req.user)          # (resubmitting: the workflow goes on where it stopped)
        else
            start_workflow!(viewset_workflow(vs, obj), obj, req.user)
        end
        wf_msg_success(req, fmt(creating ? "%(model_name)s '%(object)s' created and submitted for moderation." :
                                           "%(model_name)s '%(object)s' has been submitted for moderation.", name))
    elseif wf.name == "restart_workflow"
        cancel_workflow!(wf.state; user = req.user)
        start_workflow!(viewset_workflow(vs, obj), obj, req.user)
        wf_msg_success(req, fmt("Workflow on %(model_name)s '%(object)s' has been restarted.", name))
    elseif wf.name == "perform_workflow_action"
        on_action!(current_workflow_task(obj), current_workflow_task_state(obj), req.user, wf.task_action; workflow_action_extra_data(req)...)
        wf_msg_success(req, fmt("%(model_name)s '%(object)s' updated.", name))
    else                                               # cancel_workflow
        cancel_workflow!(wf.state; user = req.user)
        wf_msg_success(req, fmt("Workflow on %(model_name)s '%(object)s' has been cancelled.", name))
    end
    nothing
end

viewset_not_in_moderation(vs::ModelViewSet, @nospecialize(obj)) =
    fmt("The %(model_name)s '%(title)s' is not currently awaiting moderation.", (; model_name = viewset_model_name(vs), title = latest_str(obj)))
"A snippet's workflow view's object: the user may edit it, or review it (Wagtail's `user_has_permission` with the task's access)."
function viewset_workflow_object(vs::ModelViewSet, req, pk)
    obj = viewset_object(vs, req, pk)
    vs_can(vs, req, "change") || current_workflow_task(obj) !== nothing || throw(Juango.PermissionDenied())
    obj
end
function viewset_workflow_action_view(vs::ModelViewSet, req::Request; pk, action_name, task_state_id)
    obj = viewset_workflow_object(vs, req, pk)
    object_workflow_action(req, obj, action_name, task_state_id, something(next_url(req), viewset_url(vs, "edit", obj)),
                           viewset_url(vs, "workflow_action", obj; action_name = action_name, task_state_id = task_state_id),
                           viewset_not_in_moderation(vs, obj))
end
function viewset_collect_workflow_action_data_view(vs::ModelViewSet, req::Request; pk, action_name, task_state_id)
    obj = viewset_workflow_object(vs, req, pk)
    object_collect_workflow_action_data(req, obj, action_name, task_state_id, something(next_url(req), viewset_url(vs, "edit", obj)),
                                        viewset_url(vs, "collect_workflow_action_data", obj; action_name = action_name, task_state_id = task_state_id),
                                        viewset_not_in_moderation(vs, obj))
end
viewset_confirm_workflow_cancellation_view(vs::ModelViewSet, req::Request; pk) =
    object_confirm_workflow_cancellation(req, viewset_workflow_object(vs, req, pk); model_name = viewset_model_name(vs))
"The revision a task is reviewing, previewed (Wagtail's PreviewRevisionForTask, for a snippet)."
function viewset_workflow_preview_view(vs::ModelViewSet, req::Request; pk, task_id)
    obj = viewset_workflow_object(vs, req, pk)
    task = first(filter(objects(CMSTask); id = task_id))
    task === nothing && throw(Http404("No task $task_id"))
    task = specific(task)
    ts = first(filter(task_states_for(obj); task_id = task.id, status = WF_IN_PROGRESS))
    if ts === nothing
        wf_msg_error(req, fmt("The %(model_name)s '%(title)s' is not currently awaiting moderation in task '%(task_name)s'.",
                              (; model_name = viewset_model_name(vs), title = latest_str(obj), task_name = task.name)))
        return redirect_to(admin_url("home"))
    end
    isempty(get_actions(task, obj, req.user)) && throw(Juango.PermissionDenied())
    # (a snippet's preview: its preview template in its default mode, as Wagtail's PreviewRevision)
    o = revision_object(ts.revision)
    userbar_preview_object!(req, obj)                     # (userbar.jl: the userbar's edit link)
    serve_object_preview(o, req, get(req.GET, "mode", default_preview_mode(o)))
end
"A snippet's workflow history (Wagtail's WorkflowHistoryView): its workflow states, the latest first."
function viewset_workflow_history_view(vs::ModelViewSet, req::Request; pk)
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "change")
    rows = Any[Dict{String,Any}("state" => ws, "url" => viewset_url(vs, "workflow_history_detail", obj; workflow_state_id = ws.id))
               for ws in order_by(workflow_states(obj), "-created_at", "-id")]
    render_admin(req, "shared/workflow_history.html", gettext("Workflow history"); object = obj, rows = rows, model_name = viewset_model_name(vs),
                 edit_url = viewset_url(vs, "edit", obj), header_subtitle = latest_str(obj),
                 breadcrumbs = viewset_breadcrumbs(vs, gettext("Workflow history")))
end
"One workflow state of a snippet (Wagtail's WorkflowHistoryDetailView): its tasks and their task states."
function viewset_workflow_history_detail_view(vs::ModelViewSet, req::Request; pk, workflow_state_id)
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "change")
    ws = first(filter(workflow_states(obj); id = workflow_state_id))
    ws === nothing && throw(Http404("No workflow state $workflow_state_id"))
    render_admin(req, "shared/workflow_history_detail.html", gettext("Workflow progress"); object = obj, workflow_state = ws,
                 workflow_history_detail_context(ws)...,
                 edit_url = viewset_url(vs, "edit", obj), workflow_history_url = viewset_url(vs, "workflow_history", obj),
                 header_subtitle = latest_str(obj), breadcrumbs = viewset_breadcrumbs(vs, gettext("Workflow progress")))
end
"A workflow model's viewset URLs (Wagtail's snippet viewset's, `workflow_enabled`)."
function viewset_workflow_patterns(vs::ModelViewSet, v)
    viewset_uses_workflows(vs) || return Any[]
    ps = Any[Juango.path("workflow/action/<str:pk>/<slug:action_name>/<int:task_state_id>/", v(viewset_workflow_action_view); name = "workflow_action"),
             Juango.path("workflow/collect_action_data/<str:pk>/<slug:action_name>/<int:task_state_id>/", v(viewset_collect_workflow_action_data_view);
                         name = "collect_workflow_action_data"),
             Juango.path("workflow/confirm_cancellation/<str:pk>/", v(viewset_confirm_workflow_cancellation_view); name = "confirm_workflow_cancellation"),
             Juango.path("workflow_history/<str:pk>/", v(viewset_workflow_history_view); name = "workflow_history"),
             Juango.path("workflow_history/<str:pk>/detail/<int:workflow_state_id>/", v(viewset_workflow_history_detail_view); name = "workflow_history_detail")]
    previewable_model(vs.model) && push!(ps, Juango.path("workflow/preview/<str:pk>/<int:task_id>/", v(viewset_workflow_preview_view); name = "workflow_preview"))
    ps
end

# --- the workflows (Wagtail's workflows views: Index, Create, Edit, Disable, Enable, remove_workflow) -------------------------

"The workflows a user may manage (Wagtail's `get_queryset` of the index): active ones, the disabled too with `show_disabled`."
function workflows_index_view(req::Request)
    wf_require(workflow_permission_policy(), req, "add", "change", "delete")
    show_disabled = get(req.GET, "show_disabled", "") == "true"
    q = strip(get(req.GET, "q", ""))
    qs = objects(Workflow)
    show_disabled || (qs = filter(qs; active = true))
    isempty(q) || (qs = filter(qs; name__icontains = q))
    ordering = get(req.GET, "ordering", "name")
    ordering in ("name", "-name") || (ordering = "name")
    rows = Any[]
    for w in order_by(qs, ordering, "id")
        npages = count(filter(objects(WorkflowPage); workflow_id = w.id))
        cts = collect(filter(objects(WorkflowContentType); workflow_id = w.id))
        push!(rows, Dict{String,Any}("workflow" => w, "edit_url" => admin_url("workflows_edit"; pk = w.id), "tasks" => workflow_tasks_list(w),
                                     "pages" => npages, "snippets" => length(cts),
                                     "usage_url" => admin_url("workflows_usage"; pk = w.id)))
    end
    render_admin(req, "workflows/index.html", gettext("Workflows"); rows = rows, show_disabled = show_disabled, query_string = q,
                 can_add = wf_can(workflow_permission_policy(), req, "add"), add_url = admin_url("workflows_add"), ordering = ordering)
end

"A workflow form's values from a POST (Wagtail's WorkflowForm with its tasks formset, pages formset and content types)."
function workflow_form_data(post)
    name = strip(get(post, "name", ""))
    active = get(post, "active", "") in ("on", "true", "True", "1")
    tasks = Tuple{Int,Any}[]
    n = something(tryparse(Int, get(post, "workflow_tasks-TOTAL_FORMS", "0")), 0)
    for i in 0:n-1
        p = "workflow_tasks-$i-"
        get(post, p * "DELETE", "") in ("on", "true", "True", "1") && continue
        tid = tryparse(Int, get(post, p * "task", ""))
        tid === nothing && continue
        push!(tasks, (something(tryparse(Int, get(post, p * "ORDER", "")), i + 1), tid))
    end
    sort!(tasks; by = first, alg = MergeSort)
    pages = Int[]
    n = something(tryparse(Int, get(post, "pages-TOTAL_FORMS", "0")), 0)
    for i in 0:n-1
        p = "pages-$i-"
        get(post, p * "DELETE", "") in ("on", "true", "True", "1") && continue
        pid = tryparse(Int, get(post, p * "page", ""))
        pid === nothing || push!(pages, pid)
    end
    cts = Int[x for x in (tryparse(Int, v) for v in Juango.getlist(post, "content_types")) if x !== nothing]
    (; name, active, task_ids = Any[t[2] for t in tasks], page_ids = pages, content_type_ids = cts)
end

"The errors of a workflow form (Wagtail's WorkflowForm, WorkflowPagesFormSet and content types checks)."
function workflow_form_errors(d, @nospecialize(instance))
    errs = Dict{String,Vector{String}}()
    add(k, m) = push!(get!(errs, k, String[]), m)
    isempty(d.name) && add("name", gettext("This field is required."))
    for tid in d.task_ids
        t = first(filter(objects(CMSTask); id = tid))
        (t === nothing || (t.active !== true && !(instance !== nothing && exists(filter(objects(WorkflowTask); workflow_id = instance.id, task_id = tid))))) &&
            add("tasks", gettext("Select a valid choice. That choice is not one of the available choices."))
    end
    length(unique(d.page_ids)) == length(d.page_ids) || add("pages", gettext("You cannot assign this workflow to the same page multiple times."))
    if d.active
        for pid in unique(d.page_ids)
            wp = first(filter(objects(WorkflowPage); page_id = pid))            # (its workflow read for the error only)
            (wp === nothing || (instance !== nothing && wp.workflow_id == instance.id)) && continue
            add("pages", fmt("This page already has workflow '%(workflow_name)s' assigned.", (; workflow_name = wp.workflow.name)))
        end
        for ctid in d.content_type_ids
            wct = first(filter(objects(WorkflowContentType); content_type_id = ctid))
            (wct === nothing || (instance !== nothing && wct.workflow_id == instance.id)) && continue
            T = model_class(Juango.get_for_id(ctid))
            add("content_types", fmt("Snippet '%(content_type)s' already has workflow '%(workflow_name)s' assigned.",
                                     (; content_type = T === nothing ? string(ctid) : uppercasefirst(string(modelmeta(T).verbose_name)),
                                      workflow_name = wct.workflow.name)))
        end
    end
    errs
end

"Save a workflow form's values: its fields, its tasks in order, its pages and snippet models (when it's active)."
function save_workflow_form!(d, w::Workflow)
    atomic() do
        w.name = d.name
        save!(w)
        delete!(filter(objects(WorkflowTask); workflow_id = w.id))
        for (i, tid) in enumerate(d.task_ids)
            create(WorkflowTask; workflow = w, task_id = tid, sort_order = i - 1)
        end
        if w.active
            delete!(exclude(filter(objects(WorkflowPage); workflow_id = w.id); page_id__in = d.page_ids))
            for pid in d.page_ids
                exists(filter(objects(WorkflowPage); page_id = pid, workflow_id = w.id)) || create(WorkflowPage; page_id = pid, workflow = w)
            end
            delete!(exclude(filter(objects(WorkflowContentType); workflow_id = w.id); content_type_id__in = d.content_type_ids))
            for ctid in d.content_type_ids
                exists(filter(objects(WorkflowContentType); content_type_id = ctid)) || create(WorkflowContentType; content_type_id = ctid, workflow = w)
            end
        end
    end
    w
end

"The snippet models a workflow can be assigned to (Wagtail's `get_workflow_enabled_models`)."
workflow_enabled_models() = Any[T for T in snippet_models() if uses_workflows(T)]

"""
    task_chooser_html(name, task) -> String

The workflow form's task input (Wagtail's AdminTaskChooser, without its clear link): the chosen task's id in a hidden input,
its name, a link to edit it and a button that opens the task chooser ("Choose a task", "Choose another task").
"""
function task_chooser_html(name, task)
    choose, another = gettext("Choose a task"), gettext("Choose another task")
    "<div class=\"chooser task-chooser" * (task === nothing ? " blank" : "") * "\" data-chooser=\"task\" data-chooser-url=\"" *
        hesc(admin_url("workflows_task_chooser")) * "\" data-choose-label=\"" * hesc(choose) * "\" data-change-label=\"" * hesc(another) * "\">" *
        "<svg class=\"icon icon-thumbtack icon\" aria-hidden=\"true\"><use href=\"#icon-thumbtack\"></use></svg>" *
        "<input type=\"hidden\" name=\"" * hesc(name) * "\" id=\"id_" * hesc(name) * "\" value=\"" * hesc(task === nothing ? "" : task.id) * "\">" *
        "<span class=\"chooser-title\">" * hesc(task === nothing ? "" : task.name) * "</span> " *
        (task === nothing ? "" : "<a class=\"edit-link\" href=\"" * hesc(admin_url("workflows_edit_task"; pk = task.id)) * "\" target=\"_blank\">" *
                                 hesc(gettext("Edit this task")) * "</a> ") *
        "<button type=\"button\" class=\"button button-small chooser-choose\">" * hesc(task === nothing ? choose : another) * "</button></div>"
end

function workflow_form_context(req, w, d, errs)
    tasks = d === nothing ? (w === nothing ? Any[] : workflow_tasks_list(w)) : wf_tasks_in_order(d.task_ids)
    page_ids = d === nothing ? (w === nothing ? Int[] : collect(Int, values_list(filter(objects(WorkflowPage); workflow_id = w.id), :page_id; flat = true))) : d.page_ids
    ct_ids = d === nothing ? (w === nothing ? Int[] : collect(Int, values_list(filter(objects(WorkflowContentType); workflow_id = w.id), :content_type_id; flat = true))) : d.content_type_ids
    pages = Any[p for p in (first(filter(objects(Page); id = i)) for i in page_ids) if p !== nothing]
    models = Any[Dict{String,Any}("id" => get_for_model(T).id, "label" => uppercasefirst(string(modelmeta(T).verbose_name)),
                                  "checked" => get_for_model(T).id in ct_ids) for T in workflow_enabled_models()]
    task_rows = Any[Dict{String,Any}("chooser" => SafeString(task_chooser_html("workflow_tasks-$(i - 1)-task", t)), "index" => i - 1, "order" => i)
                    for (i, t) in enumerate(tasks)]
    (; workflow = w, name = d === nothing ? (w === nothing ? "" : w.name) : d.name, tasks = tasks, task_rows = task_rows,
       new_task_chooser = SafeString(task_chooser_html("workflow_tasks-$(length(tasks))-task", nothing)), pages = pages, snippet_models = models,
       errors = errs)
end

function workflows_create_view(req::Request)
    wf_require(workflow_permission_policy(), req, "add")
    if req.method == "POST"
        d = workflow_form_data(req.POST)
        errs = workflow_form_errors(d, nothing)
        if isempty(errs)
            w = save_workflow_form!(d, Workflow(; name = d.name, active = true))
            wf_msg_success(req, fmt("Workflow '%(object)s' created.", (; object = w.name)))
            return redirect_to(admin_url("workflows_index"))
        end
        wf_msg_error(req, gettext("The workflow could not be created due to errors."))
        return render_admin(req, "workflows/form.html", gettext("New workflow"); action_url = admin_url("workflows_add"),
                            workflow_form_context(req, nothing, d, errs)...)
    end
    render_admin(req, "workflows/form.html", gettext("New workflow"); action_url = admin_url("workflows_add"),
                 workflow_form_context(req, nothing, nothing, Dict{String,Vector{String}}())...)
end

function workflow_or_404(pk)
    w = first(filter(objects(Workflow); id = something(tryparse(Int, string(pk)), 0)))
    w === nothing && throw(Http404("No workflow $pk"))
    w
end

function workflows_edit_view(req::Request; pk)
    wf_require(workflow_permission_policy(), req, "change")
    w = workflow_or_404(pk)
    title = gettext("Editing workflow")
    extra = (; action_url = admin_url("workflows_edit"; pk = w.id),
               disable_url = w.active && wf_can(workflow_permission_policy(), req, "delete") ? admin_url("workflows_disable"; pk = w.id) : nothing,
               enable_url = !w.active && wf_can(workflow_permission_policy(), req, "add") ? admin_url("workflows_enable"; pk = w.id) : nothing)
    if req.method == "POST"
        d = workflow_form_data(req.POST)
        d = (; d..., active = w.active)            # (the active field isn't on the edit form: disabling has its own view)
        errs = workflow_form_errors(d, w)
        if isempty(errs)
            save_workflow_form!(d, w)
            wf_msg_success(req, fmt("Workflow '%(object)s' updated.", (; object = w.name)))
            return redirect_to(admin_url("workflows_index"))
        end
        wf_msg_error(req, gettext("The workflow could not be saved due to errors."))
        return render_admin(req, "workflows/form.html", title; extra..., workflow_form_context(req, w, d, errs)...)
    end
    render_admin(req, "workflows/form.html", title; extra..., workflow_form_context(req, w, nothing, Dict{String,Vector{String}}())...)
end

function workflows_disable_view(req::Request; pk)
    wf_require(workflow_permission_policy(), req, "delete")
    w = workflow_or_404(pk)
    if req.method == "POST"
        deactivate_workflow!(w; user = req.user)
        wf_msg_success(req, fmt("Workflow '%(object)s' disabled.", (; object = w.name)))
        return redirect_to(admin_url("workflows_index"))
    end
    n = count(filter(objects(WorkflowState); workflow_id = w.id, status = WF_IN_PROGRESS))
    warning = n == 0 ? nothing : n == 1 ?
        fmt("This workflow is in progress on %(states_in_progress)d page/snippet. Disabling this workflow will cancel moderation on this page/snippet.", (; states_in_progress = n)) :
        fmt("This workflow is in progress on %(states_in_progress)d pages/snippets. Disabling this workflow will cancel moderation on these pages/snippets.", (; states_in_progress = n))
    render_admin(req, "workflows/confirm_disable.html", gettext("Disable workflow"); object = w, warning_message = warning,
                 action_url = admin_url("workflows_disable"; pk = w.id))
end

function workflows_enable_view(req::Request; pk)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    w = workflow_or_404(pk)
    wf_require(workflow_permission_policy(), req, "add")
    if !w.active
        w.active = true
        save!(w)
        wf_msg_success(req, fmt("Workflow '%(workflow_name)s' enabled.", (; workflow_name = w.name)))
    end
    redirect_to(something(next_url(req), admin_url("workflows_edit"; pk = w.id)))
end

"Take a workflow off a page (Wagtail's `remove_workflow`): the page's own, or only `workflow_pk`'s; then `next` or the page's listing."
function workflows_remove_view(req::Request; page_pk, workflow_pk = nothing)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    page = admin_page(page_pk)
    wf_require(workflow_permission_policy(), req, "change")
    wp = first(filter(objects(WorkflowPage); page_id = page.id))
    if wp !== nothing && (workflow_pk === nothing || string(wp.workflow_id) == string(workflow_pk))
        delete!(wp)
        wf_msg_success(req, fmt("Workflow removed from Page '%(page_title)s'.", (; page_title = admin_display_title(page))))
    end
    redirect_to(something(next_url(req), admin_url("explore"; parent_page_id = page.id)))
end

"The pages a workflow is used on (Wagtail's WorkflowUsageView)."
function workflows_usage_view(req::Request; pk)
    wf_require(workflow_permission_policy(), req, "change")
    w = workflow_or_404(pk)
    pages = specific(order_by(all_workflow_pages(w), "path"))
    render_admin(req, "workflows/usage.html", gettext("Usage"); workflow = w, pages = pages)
end

# --- the tasks (Wagtail's TaskIndex, SelectTaskType, CreateTask, EditTask, DisableTask, EnableTask) ---------------------------

function task_or_404(pk)
    t = first(filter(objects(CMSTask); id = something(tryparse(Int, string(pk)), 0)))
    t === nothing && throw(Http404("No task $pk"))
    specific(t)
end

function workflow_tasks_index_view(req::Request)
    wf_require(task_permission_policy(), req, "add", "change", "delete")
    show_disabled = get(req.GET, "show_disabled", "") == "true"
    q = strip(get(req.GET, "q", ""))
    qs = objects(CMSTask)
    show_disabled || (qs = filter(qs; active = true))
    isempty(q) || (qs = filter(qs; name__icontains = q))
    ct = tryparse(Int, get(req.GET, "content_type", ""))
    ct === nothing || (qs = filter(qs; content_type_id = ct))
    rows = Any[Dict{String,Any}("task" => t, "type" => task_verbose_name(typeof(t)), "edit_url" => admin_url("workflows_edit_task"; pk = t.id),
                                "workflows" => collect(task_active_workflows(t))) for t in specific(order_by(qs, "name", "id"))]
    types = task_models()
    render_admin(req, "workflows/task_index.html", gettext("Workflow tasks"); rows = rows, show_disabled = show_disabled, query_string = q,
                 task_types = Any[Dict{String,Any}("id" => get_for_model(T).id, "label" => task_verbose_name(T)) for T in types],
                 show_type_filter = length(types) > 1, can_add = wf_can(task_permission_policy(), req, "add"),
                 add_url = admin_url("workflows_select_task_type"))
end

"The task model of a create view's URL (`app_label`, `model_name`), or a 404 (the base CMSTask and other models aren't tasks)."
function task_model_or_404(app_label, model_name)
    for T in task_models()
        modelmeta(T).app == app_label && lowercase(string(nameof(T))) == lowercase(model_name) && return T
    end
    throw(Http404("No task model $app_label.$model_name"))
end

function workflows_select_task_type_view(req::Request)
    wf_require(task_permission_policy(), req, "add")
    types = task_models()
    add_url(T) = admin_url("workflows_add_task"; app_label = modelmeta(T).app, model_name = lowercase(string(nameof(T))))
    length(types) == 1 && return redirect_to(add_url(only(types)))
    render_admin(req, "workflows/select_task_type.html", gettext("What type of task would you like to create?");
                 task_types = Any[Dict{String,Any}("label" => task_verbose_name(T), "description" => task_description(T), "url" => add_url(T))
                                  for T in types])
end

"The fields of a task model's admin form (Wagtail's `admin_form_fields`): `name`, and `groups` for a group approval task, or its own."
task_admin_form_fields(@nospecialize(T)) = any(L -> L === GroupApprovalTask, Juango.lineage(T)) ? [:name, :groups] :
    vcat([:name], Symbol[f.name for f in all_fields(T) if f.editable && !f.primary_key && !(f.name in (:name, :content_type, :active)) &&
                                                            !(f.kind === :o2o && f.name === parent_accessor(T))])
"The fields a task's edit form shows but doesn't change (Wagtail's `admin_form_readonly_on_edit_fields`)."
task_readonly_on_edit_fields(@nospecialize(T)) = [:name]

function task_form(@nospecialize(T); data = nothing, instance = nothing, editing::Bool = false, prefix = "")
    fields = task_admin_form_fields(T)
    editing && (fields = Symbol[f for f in fields if !(f in task_readonly_on_edit_fields(T))])   # (shown, not changed)
    widgets = Dict{Symbol,Any}()
    :groups in fields && (widgets[:groups] = Juango.CheckboxSelectMultiple())
    Juango.ModelForm(T; data = data, instance = something(instance, T()), fields = fields, widgets = widgets, prefix = prefix)
end

function workflows_add_task_view(req::Request; app_label, model_name)
    wf_require(task_permission_policy(), req, "add")
    T = task_model_or_404(app_label, model_name)
    title = fmt("New workflow task", (;))
    if req.method == "POST"
        form = task_form(T; data = req.POST)
        if Juango.is_valid(form)
            t = save!(form)
            wf_msg_success(req, fmt("Task '%(object)s' created.", (; object = t.name)))
            return redirect_to(admin_url("workflows_task_index"))
        end
        wf_msg_error(req, gettext("The workflow task could not be created due to errors."))
        return render_admin(req, "workflows/task_form.html", title; form = form, form_html = SafeString(image_form_html(form)), task_type = task_verbose_name(T), action_url = req.path)
    end
    render_admin(req, "workflows/task_form.html", title; form = (f = task_form(T)), form_html = SafeString(image_form_html(f)), task_type = task_verbose_name(T), action_url = req.path)
end

function workflows_edit_task_view(req::Request; pk)
    wf_require(task_permission_policy(), req, "change")
    t = task_or_404(pk)
    T = typeof(t)
    title = fmt("Editing %(task_type)s", (; task_type = task_verbose_name(T)))
    extra = (; task = t, task_type = task_verbose_name(T), action_url = req.path,
               disable_url = t.active && wf_can(task_permission_policy(), req, "delete") ? admin_url("workflows_disable_task"; pk = t.id) : nothing,
               enable_url = !t.active && wf_can(task_permission_policy(), req, "add") ? admin_url("workflows_enable_task"; pk = t.id) : nothing)
    if req.method == "POST"
        form = task_form(T; data = req.POST, instance = t, editing = true)
        if Juango.is_valid(form)
            t = save!(form)
            wf_msg_success(req, fmt("Task '%(object)s' updated.", (; object = t.name)))
            return redirect_to(admin_url("workflows_task_index"))
        end
        wf_msg_error(req, gettext("The workflow task could not be saved due to errors."))
        return render_admin(req, "workflows/task_form.html", title; form = form, form_html = SafeString(image_form_html(form)), extra...)
    end
    render_admin(req, "workflows/task_form.html", title; form = (f = task_form(T; instance = t, editing = true)), form_html = SafeString(image_form_html(f)), extra...)
end

function workflows_disable_task_view(req::Request; pk)
    wf_require(task_permission_policy(), req, "delete")
    t = task_or_404(pk)
    if req.method == "POST"
        deactivate_task!(t; user = req.user)
        wf_msg_success(req, fmt("Task '%(object)s' disabled.", (; object = t.name)))
        return redirect_to(admin_url("workflows_task_index"))
    end
    n = count(filter(objects(TaskState); task_id = t.id, status = WF_IN_PROGRESS))
    warning = n == 0 ? nothing : fmt(n == 1 ?
        "This task is in progress on %(states_in_progress)d page/snippet. Disabling this task will cause it to be skipped in the moderation workflow and not be listed for selection when editing a workflow." :
        "This task is in progress on %(states_in_progress)d pages/snippets. Disabling this task will cause it to be skipped in the moderation workflow and not be listed for selection when editing a workflow.",
        (; states_in_progress = n))
    render_admin(req, "workflows/confirm_disable_task.html", gettext("Disable task"); object = t, warning_message = warning,
                 action_url = admin_url("workflows_disable_task"; pk = t.id))
end

function workflows_enable_task_view(req::Request; pk)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    t = task_or_404(pk)
    wf_require(task_permission_policy(), req, "add")
    if !t.active
        t.active = true
        save!(t)
        wf_msg_success(req, fmt("Task '%(task_name)s' enabled.", (; task_name = t.name)))
    end
    redirect_to(something(next_url(req), admin_url("workflows_edit_task"; pk = t.id)))
end

# --- the dashboard (Wagtail's WorkflowObjectsToModeratePanel and UserObjectsInWorkflowModerationPanel) ---------------------

"""
The dashboard's workflow panels: `objects_to_moderate` (the task states in progress the user may review: "Awaiting your
review", with the task's actions and links comparing the revision with the live version and the previous one) and
`objects_in_workflow` (the user's own objects in a workflow). Objects deleted since are left out.
"""
function workflow_dashboard_panels(req)
    workflows_enabled() || return (; objects_to_moderate = Any[], objects_in_workflow = Any[])
    user = req.user
    to_moderate = Any[]
    for ts in order_by(filter(task_states_reviewable_by(user); status = WF_IN_PROGRESS), "-started_at", "-id")
        ws = ts.workflow_state
        obj = wf_specific_object(ws)
        obj === nothing && continue
        rev = ts.revision
        task = specific(ts.task)
        vs = is_page(obj) ? nothing : get(SNIPPET_VIEWSETS, typeof(obj), nothing)      # (a snippet's viewset: its URLs)
        row = Dict{String,Any}("object" => obj, "title" => latest_str(obj), "edit_url" => admin_edit_url(obj, user), "task" => task,
                               "task_state" => ts, "workflow_state" => ws, "revision" => rev, "is_page" => is_page(obj),
                               "actions" => Any[Dict{String,Any}("name" => n, "label" => l, "modal" => m,
                                                                 "url" => is_page(obj) ? admin_url("workflow_action"; page_id = obj.id, action_name = n, task_state_id = ts.id) :
                                                                          vs === nothing ? nothing : viewset_url(vs, "workflow_action", obj; action_name = n, task_state_id = ts.id))
                                                for (n, l, m) in get_actions(task, obj, user)])
        if is_page(obj) && rev !== nothing
            row["compare_live_url"] = obj.live ? admin_url("revisions_compare"; page_id = obj.id, revision_id_a = "live", revision_id_b = string(rev.id)) : nothing
            prev = first(order_by(filter(objects(Revision); base_content_type_id = rev.base_content_type_id, object_id = rev.object_id,
                                         created_at__lte = rev.created_at, id__lt = rev.id), "-created_at", "-id"))
            row["compare_previous_url"] = prev === nothing ? nothing :
                admin_url("revisions_compare"; page_id = obj.id, revision_id_a = string(prev.id), revision_id_b = string(rev.id))
            row["preview_url"] = admin_url("workflow_preview"; page_id = obj.id, task_id = task.id)
        elseif vs !== nothing && rev !== nothing
            # (a snippet's: its viewset's compare and preview views, as Wagtail's panel for any WorkflowMixin model)
            compare = a -> viewset_url(vs, "revisions_compare", obj; revision_id_a = a, revision_id_b = string(rev.id))
            row["compare_live_url"] = obj.live === true ? compare("live") : nothing
            prev = first(order_by(filter(objects(Revision); base_content_type_id = rev.base_content_type_id, object_id = rev.object_id,
                                         created_at__lte = rev.created_at, id__lt = rev.id), "-created_at", "-id"))
            row["compare_previous_url"] = prev === nothing ? nothing : compare(string(prev.id))
            row["preview_url"] = previewable_model(typeof(obj)) ? viewset_url(vs, "workflow_preview", obj; task_id = task.id) : nothing
        end
        push!(to_moderate, row)
    end
    in_workflow = Any[]
    if user !== nothing && user.pk !== nothing
        for ws in order_by(filter(active_workflow_states(); requested_by_id = user.pk), "-created_at", "-id")
            obj = wf_specific_object(ws)
            obj === nothing && continue
            push!(in_workflow, Dict{String,Any}("object" => obj, "title" => latest_str(obj), "edit_url" => admin_edit_url(obj, user),
                                                "workflow_state" => ws, "status" => ws.status_display,
                                                "task" => ws.current_task_state_id === nothing ? nothing : ws.current_task_state.task))
        end
    end
    (; objects_to_moderate = to_moderate, objects_in_workflow = in_workflow)
end

# --- the reports (Wagtail's WorkflowView and WorkflowTasksView reports) ----------------------------------------------------

"The objects a user may see in the workflow reports: pages they may edit or publish, and snippets they may change (or a superuser's all)."
function wf_report_visible(user, @nospecialize(obj))
    obj === nothing && return false
    is_superuser(user) && return true
    is_page(obj) ? (p = page_permissions(obj, user); can_edit(p) || can_publish(p)) : admin_edit_url(obj, user) !== nothing
end

"The `<key>_after` / `<key>_before` dates of a report's range filter (django-filter's DateFromToRangeFilter)."
wf_report_date(g, key) = history_date(get(g, key, nothing))
"""
A workflow report's filters (Wagtail's WorkflowReportFilterSet and WorkflowTasksReportFilterSet): `reviewable` ("Awaiting
my review"), `workflow`, `task` (the tasks report's), `status`, `requested_by` (the workflows report's) and the date ranges
(`created_at`, or `started_at` and `finished_at`). Returns the filtered queryset and the template's filters (with pills).
"""
function wf_report_filters(req, qs; tasks::Bool, results_url)
    g = req.GET
    pills = Any[]
    pill(id, label, value, key) = push!(pills, Dict{String,Any}("id" => id, "label" => label, "value" => value, "remove_url" => history_query_without(req, key, nothing)))
    reviewable = get(g, "reviewable", "") == "true"
    if reviewable
        ids = collect(values_list(task_states_reviewable_by(req.user), :id; flat = true))
        qs = tasks ? filter(qs; id__in = ids) : filter(qs; current_task_state_id__in = ids)
        pill("id_reviewable", gettext("Show"), gettext("Awaiting my review"), "reviewable")
    end
    prefix = tasks ? "workflow_state__" : ""
    workflows = collect(order_by(objects(Workflow), "name", "id"))
    wid = tryparse(Int, get(g, "workflow", ""))
    if wid !== nothing
        qs = filter(qs; Symbol(prefix * "workflow_id") => wid)
        w = findfirst(x -> x.id == wid, workflows)
        pill("id_workflow", gettext("Workflow"), w === nothing ? string(wid) : workflows[w].name, "workflow")
    end
    task_choices = Any[]
    if tasks
        # (with a workflow chosen, its tasks: Wagtail's FilteredModelChoiceFilter)
        task_qs = order_by(objects(CMSTask), "name", "id")
        task_choices = collect(task_qs)
        tid = tryparse(Int, get(g, "task", ""))
        if tid !== nothing
            qs = filter(qs; task_id = tid)
            t = findfirst(x -> x.id == tid, task_choices)
            pill("id_task", gettext("Task"), t === nothing ? string(tid) : task_choices[t].name, "task")
        end
    end
    choices = tasks ? TASK_STATUS_CHOICES : WORKFLOW_STATUS_CHOICES
    status = get(g, "status", "")
    if !isempty(status)
        qs = filter(qs; status = status)
        pill("id_status", gettext("Status"), wf_choice_label(choices, status), "status")
    end
    requesters = Any[]
    if !tasks
        ids = unique(Any[i for i in values_list(objects(WorkflowState), :requested_by_id; flat = true) if i !== nothing])
        requesters = isempty(ids) ? Any[] : sort!(collect(filter(user_queryset(); pk__in = ids)); by = string)
        rid = tryparse(Int, get(g, "requested_by", ""))
        if rid !== nothing
            qs = filter(qs; requested_by_id = rid)
            u = findfirst(x -> x.pk == rid, requesters)
            pill("id_requested_by", gettext("Requested by"), u === nothing ? string(rid) : string(requesters[u]), "requested_by")
        end
    end
    ranges = Any[]
    for (field, label) in (tasks ? (("started_at", gettext("Started at")), ("finished_at", gettext("Completed at"))) : (("created_at", gettext("Started at")),))
        from, to = wf_report_date(g, field * "_after"), wf_report_date(g, field * "_before")
        from === nothing || (qs = filter(qs; Symbol(field * "__gte") => day_start(from)))
        to === nothing || (qs = filter(qs; Symbol(field * "__lt") => day_start(to + Day(1))))
        from === nothing || pill("id_" * field, label, string(from), field * "_after")
        to === nothing || pill("id_" * field, label, string(to), field * "_before")
        push!(ranges, Dict{String,Any}("name" => field, "label" => label, "after" => from === nothing ? "" : string(from),
                                       "before" => to === nothing ? "" : string(to)))
    end
    for f in pills
        f["swap_url"] = swap_results_url(f["remove_url"], results_url)
    end
    filters = Dict{String,Any}(
        "active" => pills, "results_url" => results_url, "reviewable" => reviewable,
        "workflows" => Any[Dict{String,Any}("value" => string(w.id), "label" => w.name, "selected" => w.id == wid) for w in workflows],
        "tasks" => Any[Dict{String,Any}("value" => string(t.id), "label" => t.name, "selected" => string(t.id) == get(g, "task", "")) for t in task_choices],
        "show_tasks" => tasks,
        "statuses" => Any[Dict{String,Any}("value" => k, "label" => v, "selected" => k == status) for (k, v) in choices],
        # (the requesters by username, as Django's ModelChoiceFilter)
        "requesters" => Any[Dict{String,Any}("value" => string(u.pk), "label" => string(u), "selected" => string(u.pk) == get(g, "requested_by", ""))
                            for u in requesters],
        "show_requesters" => !tasks, "ranges" => ranges)
    qs, filters
end

"A report's export URL: the listing's URL (filters kept) with `export=<format>`."
function wf_export_url(req, format)
    q = String[Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, vs) in req.GET.data for v in vs if !(k in ("export", "p"))]
    req.path * "?" * join(vcat(q, ["export=" * format]), "&")
end
"A report's rows as a CSV or XLSX download (Wagtail's ReportView export)."
function wf_report_export(headings, rows, format, filename)
    format == "xlsx" && return Juango.XlsxResponse(vcat(Any[headings], rows); filename = filename * ".xlsx")
    io = IOBuffer()
    for row in vcat(Any[headings], rows)
        print(io, join((Juango.csv_field(v === nothing ? "" : string(v)) for v in row), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv; charset=utf-8")
    Juango.setheader!(r, "Content-Disposition", Juango.content_disposition(filename * ".csv"; attachment = true))
    r
end
"A time as an export cell: the local time (XLSX), or its text (CSV)."
wf_export_time(t, format) = t === nothing ? nothing : format == "xlsx" ? DateTime(t isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(t) : t) :
                            Dates.format(DateTime(t isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(t) : t), "yyyy-mm-dd HH:MM:SS")
wf_user_str(u) = u === nothing ? "" : string(u)   # (the username)

"The context of both reports' pages and results: the header button, the export links and the filters."
function wf_report_page(req, title, template, results_only, filters, rows, other_label, other_url, other_icon)
    render_admin(req, results_only ? replace(template, ".html" => "_results.html") : template, title;
                 rows = rows, filters = filters, results_only = results_only, breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => title)],
                 export_csv_url = wf_export_url(req, "csv"), export_xlsx_url = wf_export_url(req, "xlsx"),
                 header_button = Dict{String,Any}("label" => other_label, "url" => other_url, "icon_name" => other_icon))
end

"The workflows report (Wagtail's WorkflowView): every workflow state the user may see, the latest first, filtered, exported."
function workflows_report_view(req::Request; results_only::Bool = false)
    workflows_enabled() || throw(Http404("Workflows are disabled"))
    qs, filters = wf_report_filters(req, objects(WorkflowState); tasks = false, results_url = admin_url("workflows_report_results"))
    format = get(req.GET, "export", "")
    rows = Any[]
    for ws in order_by(qs, "-created_at", "-id")
        obj = wf_specific_object(ws)
        wf_report_visible(req.user, obj) || continue
        push!(rows, Dict{String,Any}("state" => ws, "object" => obj, "title" => latest_str(obj), "edit_url" => admin_edit_url(obj, req.user),
                                     "requested_by" => ws.requested_by_id === nothing ? "" : user_display_name(ws.requested_by),
                                     "history_url" => is_page(obj) ? admin_url("workflow_history_detail"; page_id = obj.id, workflow_state_id = ws.id) : nothing))
    end
    if format in ("csv", "xlsx")
        # (Wagtail's list_export: workflow, Page/Snippet ID, Type, Title, Status, requested by, Started at)
        headings = Any[gettext("Workflow"), gettext("Page/Snippet ID"), gettext("Page/Snippet Type"), gettext("Page/Snippet Title"), gettext("Status"),
                       gettext("Requested by"), gettext("Started at")]
        data = Any[Any[r["state"].workflow.name, string(r["object"].pk), content_type_label(get_for_model(typeof(r["object"]))), r["title"],
                       wf_choice_label(WORKFLOW_STATUS_CHOICES, r["state"].status), wf_user_str(r["state"].requested_by_id === nothing ? nothing : r["state"].requested_by),
                       wf_export_time(r["state"].created_at, format)] for r in rows]
        return wf_report_export(headings, data, format, "workflow-report-" * Dates.format(Dates.today(), "yyyy-mm-dd"))
    end
    wf_report_page(req, gettext("Workflows"), "reports/workflow.html", results_only, filters, rows,
                   gettext("By task"), admin_url("workflow_tasks_report"), "thumbtack")
end
workflows_report_results_view(req::Request) = workflows_report_view(req; results_only = true)

"The workflow tasks report (Wagtail's WorkflowTasksView): every task state the user may see, the latest first, filtered, exported."
function workflow_tasks_report_view(req::Request; results_only::Bool = false)
    workflows_enabled() || throw(Http404("Workflows are disabled"))
    qs, filters = wf_report_filters(req, objects(TaskState); tasks = true, results_url = admin_url("workflow_tasks_report_results"))
    format = get(req.GET, "export", "")
    rows = Any[]
    for ts in order_by(qs, "-started_at", "-id")
        obj = wf_specific_object(ts.workflow_state)
        wf_report_visible(req.user, obj) || continue
        push!(rows, Dict{String,Any}("task_state" => ts, "object" => obj, "title" => latest_str(obj), "edit_url" => admin_edit_url(obj, req.user)))
    end
    if format in ("csv", "xlsx")
        # (Wagtail's list_export: task, Page/Snippet ID, Type, Title, Status, Requested By, started, finished, finished by)
        headings = Any[gettext("Task"), gettext("Page/Snippet ID"), gettext("Page/Snippet Type"), gettext("Page/Snippet Title"), gettext("Status"),
                       gettext("Requested By"), gettext("Started at"), gettext("Finished at"), gettext("Finished by")]
        data = Any[]
        for r in rows
            ts = r["task_state"]; ws = ts.workflow_state
            push!(data, Any[ts.task.name, string(r["object"].pk), content_type_label(get_for_model(typeof(r["object"]))), string(r["object"]),
                            wf_choice_label(TASK_STATUS_CHOICES, ts.status), wf_user_str(ws.requested_by_id === nothing ? nothing : ws.requested_by),
                            wf_export_time(ts.started_at, format), wf_export_time(ts.finished_at, format),
                            wf_user_str(ts.finished_by_id === nothing ? nothing : ts.finished_by)])
        end
        return wf_report_export(headings, data, format, "workflow-tasks-" * Dates.format(Dates.today(), "yyyy-mm-dd"))
    end
    wf_report_page(req, gettext("Workflow tasks"), "reports/workflow_tasks.html", results_only, filters, rows,
                   gettext("By workflow"), admin_url("workflows_report"), "tasks")
end
workflow_tasks_report_results_view(req::Request) = workflow_tasks_report_view(req; results_only = true)

# --- the menu and the URLs ----------------------------------------------------------------------------------------------

"""
The Settings menu's "Workflows" and "Workflow tasks" items (Wagtail's WorkflowsMenuItem and WorkflowTasksMenuItem): for
users who may manage workflows, or tasks, when WAGTAIL_WORKFLOW_ENABLED.
"""
workflows_menu_item(req) =
    MenuItem(gettext("Workflows"), () -> admin_url("workflows_index"); name = "workflows", icon_name = "tasks", order = 100,
             is_shown = r -> workflows_enabled() && wf_can(workflow_permission_policy(), r, "add", "change", "delete"))
workflow_tasks_menu_item(req) =
    MenuItem(gettext("Workflow tasks"), () -> admin_url("workflows_task_index"); name = "workflow-tasks", icon_name = "thumbtack", order = 150,
             is_shown = r -> workflows_enabled() && wf_can(task_permission_policy(), r, "add", "change", "delete"))

# --- the task chooser (Wagtail's TaskChooserView, TaskChooserCreateView, TaskChooserResultsView and task_chosen) ---------

const TASK_CHOOSER_TEMPLATES = "workflows/task_chooser/"
"Whether the user may create tasks from the chooser (Wagtail's BaseTaskChooserView.can_create)."
task_chooser_can_create(req) = wf_can(task_permission_policy(), req, "add") && !isempty(task_models())
task_model_string(@nospecialize(T)) = modelmeta(T).app * "." * lowercase(string(nameof(T)))
"The task model a new task is made of: the only one, or `?create_model=app.Model` (a 404 for one that isn't a task model)."
function task_chooser_create_model(req)
    task_chooser_can_create(req) || return nothing
    types = task_models()
    length(types) == 1 && return only(types)
    haskey(req.GET, "create_model") || return nothing
    want = lowercase(string(req.GET["create_model"]))
    for T in types
        task_model_string(T) == want && return T
    end
    throw(Http404("No task model $(req.GET["create_model"])"))
end
"The chooser's task type options (verbose name, app label, model name, description), by name."
task_chooser_type_options() =
    sort(Any[(task_verbose_name(T), modelmeta(T).app, lowercase(string(nameof(T))), task_description(T)) for T in task_models()];
         by = t -> lowercase(t[1]))
"""
The chooser's search form (Wagtail's TaskChooserSearchForm): `q`, and with several task types `task_type` ("All types"
or `app.model`); `is_searching`, and the model to list (`task_model`).
"""
function task_chooser_search_form(req)
    types = sort(Any[T for T in task_models()]; by = T -> lowercase(task_verbose_name(T)))
    q = strip(string(get(req.GET, "q", "")))
    tt = lowercase(string(get(req.GET, "task_type", "")))
    model = length(types) == 1 ? only(types) : CMSTask
    for T in types
        tt == task_model_string(T) && (model = T)
    end
    Dict{String,Any}("q" => q, "is_searching" => !isempty(q), "task_model" => model, "specific_task_model_selected" => model !== CMSTask,
                     "task_type_choices" => length(types) > 1 ?
                         Any[Dict{String,Any}("value" => task_model_string(T), "label" => task_verbose_name(T), "selected" => tt == task_model_string(T))
                             for T in types] : nothing)
end
"The chooser's listing: the active tasks of the chosen type by name, filtered by `q`, 10 a page."
function task_chooser_listing_context(req)
    sf = task_chooser_search_form(req)
    all_tasks = order_by(filter(objects(sf["task_model"]); active = true), Juango.Lower("name"))
    tasks = sf["is_searching"] ? filter(all_tasks; name__icontains = sf["q"]) : all_tasks
    page = Juango.get_page(Juango.Paginator(tasks, 10), get(req.GET, "p", "1"))   # (Django's get_page: out of range, the last)
    rows = Any[]
    for t in page.object_list
        ws = collect(task_active_workflows(t))
        push!(rows, Dict{String,Any}("task" => t, "name" => t.name, "type" => task_verbose_name(typeof(specific(t))),
                                     "chosen_url" => admin_url("workflows_task_chosen"; task_id = t.id),
                                     "workflows" => ws[1:min(5, end)], "more" => max(0, length(ws) - 5)))
    end
    base = admin_url("workflows_task_chooser_results")
    keep = Pair{String,String}[string(k) => string(v) for (k, v) in pairs(req.GET) if k in ("q", "task_type")]
    page_url(n) = base * "?" * join([Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in vcat(keep, ["p" => string(n)])], "&")
    Dict{String,Any}("search_form" => sf, "tasks" => page, "rows" => rows, "all_tasks_exist" => Juango.exists(all_tasks),
                     "query_string" => sf["q"], "can_create" => task_chooser_can_create(req), "results_url" => base,
                     "prev_url" => page.has_previous ? page_url(page.number - 1) : nothing,
                     "next_page_url" => page.has_next ? page_url(page.number + 1) : nothing)
end
"The chooser's create tab: a blank or bound form for the chosen task model, or the task types to choose from."
function task_chooser_create_context(req; form = nothing)
    T = task_chooser_create_model(req)
    form === nothing && T !== nothing && (form = task_form(T; prefix = "create-task"))
    qs = join([Juango.urlquote(string(k)) * "=" * Juango.urlquote(string(v)) for (k, v) in pairs(req.GET)], "&")
    Dict{String,Any}("create_form" => form, "create_form_html" => form === nothing ? nothing : SafeString(image_form_html(form)),
                     "add_url" => T === nothing ? nothing : admin_url("workflows_task_chooser_create") * (isempty(qs) ? "" : "?" * qs),
                     "create_url" => admin_url("workflows_task_chooser_create"),
                     "task_types" => Any[Dict{String,Any}("label" => l, "description" => d,
                                                          "url" => admin_url("workflows_task_chooser_create") * "?create_model=" * Juango.urlquote(a * "." * m))
                                         for (l, a, m, d) in task_chooser_type_options()])
end
"The chosen step (Wagtail's get_task_chosen_response): the task's id, name and edit URL."
task_chosen_response(t) =
    Juango.JsonResponse(Dict{String,Any}("step" => "task_chosen",
                                         "result" => Dict{String,Any}("id" => t.id, "name" => t.name, "edit_url" => admin_url("workflows_edit_task"; pk = t.id))))

function task_chooser_view(req::Request)
    workflows_enabled() || throw(Http404("Workflows are disabled"))
    ctx = merge(Dict{String,Any}("can_create" => task_chooser_can_create(req)), task_chooser_listing_context(req), task_chooser_create_context(req))
    modal_response(req, TASK_CHOOSER_TEMPLATES * "chooser.html", ctx; json_data = Dict{String,Any}("step" => "chooser"))
end
function task_chooser_results_view(req::Request)
    workflows_enabled() || throw(Http404("Workflows are disabled"))
    render_admin(req, TASK_CHOOSER_TEMPLATES * "includes/results.html", ""; (Symbol(k) => v for (k, v) in task_chooser_listing_context(req))...)
end
function task_chooser_create_view(req::Request)
    workflows_enabled() || throw(Http404("Workflows are disabled"))
    form = nothing
    if req.method == "POST"
        T = task_chooser_create_model(req)
        T === nothing && return Juango.HttpResponseBadRequest()
        form = task_form(T; data = req.POST, prefix = "create-task")
        Juango.is_valid(form) && return task_chosen_response(save!(form))
    end
    modal_response(req, TASK_CHOOSER_TEMPLATES * "includes/create_tab.html", task_chooser_create_context(req; form = form);
                   json_data = Dict{String,Any}("step" => "reshow_create_tab"))
end
task_chosen_view(req::Request; task_id) = task_chosen_response(task_or_404(task_id))

"The workflows' URLs in the editor's (Wagtail's wagtailadmin_workflows and the page workflow views)."
cms_workflow_admin_urls(v) = Any[
    Juango.path("pages/workflow/action/<int:page_id>/<str:action_name>/<int:task_state_id>/", v(page_workflow_action_view); name = "workflow_action"),
    Juango.path("pages/workflow/collect_action_data/<int:page_id>/<str:action_name>/<int:task_state_id>/", v(page_collect_workflow_action_data_view);
                name = "collect_workflow_action_data"),
    Juango.path("pages/workflow/confirm_cancellation/<int:page_id>/", v(page_confirm_workflow_cancellation_view); name = "confirm_workflow_cancellation"),
    Juango.path("pages/workflow/preview/<int:page_id>/<int:task_id>/", v(page_workflow_preview_view); name = "workflow_preview"),
    Juango.path("pages/<int:page_id>/workflow_history/", v(page_workflow_history_view); name = "workflow_history"),
    Juango.path("pages/<int:page_id>/workflow_history/detail/<int:workflow_state_id>/", v(page_workflow_history_detail_view);
                name = "workflow_history_detail"),
    Juango.path("reports/workflow/", v(workflows_report_view); name = "workflows_report"),
    Juango.path("reports/workflow_tasks/", v(workflow_tasks_report_view); name = "workflow_tasks_report"),
    Juango.path("reports/workflow/results/", v(workflows_report_results_view); name = "workflows_report_results"),
    Juango.path("reports/workflow_tasks/results/", v(workflow_tasks_report_results_view); name = "workflow_tasks_report_results"),
    Juango.path("workflows/list/", v(workflows_index_view); name = "workflows_index"),
    Juango.path("workflows/add/", v(workflows_create_view); name = "workflows_add"),
    Juango.path("workflows/edit/<str:pk>/", v(workflows_edit_view); name = "workflows_edit"),
    Juango.path("workflows/disable/<str:pk>/", v(workflows_disable_view); name = "workflows_disable"),
    Juango.path("workflows/enable/<str:pk>/", v(workflows_enable_view); name = "workflows_enable"),
    Juango.path("workflows/usage/<str:pk>/", v(workflows_usage_view); name = "workflows_usage"),
    Juango.path("workflows/remove/<int:page_pk>/", v(workflows_remove_view); name = "workflows_remove"),
    Juango.path("workflows/remove/<int:page_pk>/<str:workflow_pk>/", v(workflows_remove_view); name = "workflows_remove_workflow"),
    Juango.path("workflows/tasks/index/", v(workflow_tasks_index_view); name = "workflows_task_index"),
    Juango.path("workflows/tasks/add/", v(workflows_select_task_type_view); name = "workflows_select_task_type"),
    Juango.path("workflows/tasks/add/<str:app_label>/<str:model_name>/", v(workflows_add_task_view); name = "workflows_add_task"),
    Juango.path("workflows/tasks/edit/<str:pk>/", v(workflows_edit_task_view); name = "workflows_edit_task"),
    Juango.path("workflows/tasks/disable/<str:pk>/", v(workflows_disable_task_view); name = "workflows_disable_task"),
    Juango.path("workflows/tasks/enable/<str:pk>/", v(workflows_enable_task_view); name = "workflows_enable_task"),
    Juango.path("workflows/task_chooser/", v(task_chooser_view); name = "workflows_task_chooser"),
    Juango.path("workflows/task_chooser/results/", v(task_chooser_results_view); name = "workflows_task_chooser_results"),
    Juango.path("workflows/task_chooser/create/", v(task_chooser_create_view); name = "workflows_task_chooser_create"),
    Juango.path("workflows/task_chooser/<int:task_id>/", v(task_chosen_view); name = "workflows_task_chosen"),
]
