# --- moderation workflows (Wagtail's wagtail.models.workflows, wagtail.workflows, admin/mail.py) -------------------------
#
#     wf = create(Workflow; name = "Moderators approval")
#     task = create(GroupApprovalTask; name = "Moderators approval"); Juango.add!(task.groups, moderators)
#     create(WorkflowTask; workflow = wf, task = task, sort_order = 0)
#     create(WorkflowPage; page = root, workflow = wf)           # pages below use it (a snippet model: WorkflowContentType)
#
#     save_revision!(page; user = editor)
#     state = start_workflow!(wf, page, editor)                  # "Submit for moderation": a WorkflowState, its first TaskState
#     on_action!(state.current_task_state.task, state.current_task_state, moderator, "approve"; comment = "Fine")
#     # the last task approved: the latest revision is published (WAGTAIL_FINISH_WORKFLOW_ACTION)
#
# A workflow is an ordered list of tasks (WorkflowTask). Starting it on an object (a page, or a snippet model that
# `is_workflow_model`) makes a WorkflowState, which starts the first task not yet approved: a TaskState on the object's
# latest revision. Approving a task state moves the state on to the next task, or finishes it (publishing the latest
# revision); rejecting it marks the state "needs changes", to be resumed (resubmitted) or cancelled. Tasks are
# polymorphic as pages are: CMSTask (Wagtail's Task: `Base.Task` is Julia's) is the base, GroupApprovalTask and your own
# task models are multi-table children of it, `specific(task)` loads one as its own type, and its behaviour comes from
# methods on that type (`get_actions`, `user_can_access_editor`, `locked_for_user`, `user_can_lock`, `user_can_unlock`,
# `on_action!`, `start_task!`, `get_task_states_user_can_moderate`, `task_description`, `task_state_model`).
#
# Settings: WAGTAIL_WORKFLOW_ENABLED (true), WAGTAIL_WORKFLOW_REQUIRE_REAPPROVAL_ON_EDIT (false),
# WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH (true), WAGTAIL_FINISH_WORKFLOW_ACTION (a function `(state; user)`, by default
# `publish_workflow_state`), and for the notifications WAGTAILADMIN_NOTIFICATION_USE_HTML (false),
# WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS (true), WAGTAILADMIN_NOTIFICATION_FROM_EMAIL, WAGTAILADMIN_BASE_URL.

const WF_IN_PROGRESS = "in_progress"
const WF_APPROVED = "approved"
const WF_NEEDS_CHANGES = "needs_changes"
const WF_CANCELLED = "cancelled"
const TS_REJECTED = "rejected"
const TS_SKIPPED = "skipped"
"A WorkflowState's statuses (Wagtail's `WorkflowState.STATUS_CHOICES`)."
const WORKFLOW_STATUS_CHOICES = [WF_IN_PROGRESS => "In progress", WF_APPROVED => "Approved", WF_NEEDS_CHANGES => "Needs changes",
                                 WF_CANCELLED => "Cancelled"]
"A TaskState's statuses (Wagtail's `TaskState.STATUS_CHOICES`)."
const TASK_STATUS_CHOICES = [WF_IN_PROGRESS => "In progress", WF_APPROVED => "Approved", TS_REJECTED => "Rejected",
                             TS_SKIPPED => "Skipped", WF_CANCELLED => "Cancelled"]

# --- the models ------------------------------------------------------------------------------------------------------

"A moderation workflow: an ordered list of tasks (Wagtail's Workflow)."
@model struct Workflow
    name = CharField(max_length = 255, verbose_name = "name")
    active = BooleanField(default = true, verbose_name = "active",
                          help_text = "Active workflows can be added to pages/snippets. Deactivating a workflow does not remove it from existing pages/snippets.")
    Meta(table = "cms_workflow", app_label = "cms", verbose_name = "workflow", verbose_name_plural = "workflows")
end
Base.show(io::IO, w::Workflow) = print(io, w.name)

"""
A step of a workflow (Wagtail's Task; `Base.Task` is Julia's own). Polymorphic as pages are: its `content_type` is the
task model it was created as (GroupApprovalTask or a task model of yours, a multi-table child of CMSTask), and
`specific(task)` loads it as that.
"""
@model struct CMSTask
    name = CharField(max_length = 255, verbose_name = "name")
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = :cms_tasks, verbose_name = "content type")
    active = BooleanField(default = true, verbose_name = "active",
                          help_text = "Active tasks can be added to workflows. Deactivating a task does not remove it from existing workflows.")
    Meta(table = "cms_task", app_label = "cms", verbose_name = "task", verbose_name_plural = "tasks")
end
Base.show(io::IO, t::CMSTask) = print(io, t.name)

"A task approved by the members of its groups (Wagtail's GroupApprovalTask)."
@model struct GroupApprovalTask <: CMSTask
    groups = Juango.ManyToManyField(Juango.Group; verbose_name = "groups", related_name = :cms_group_approval_tasks,
                                    help_text = "Pages/snippets at this step in a workflow will be moderated or approved by these groups of users")
    Meta(table = "cms_groupapprovaltask", app_label = "cms", verbose_name = "Group approval task", verbose_name_plural = "Group approval tasks")
end

"A task's place in a workflow (Wagtail's WorkflowTask: the ordered link)."
@model struct WorkflowTask <: Orderable
    workflow = ParentalKey(Workflow; on_delete = :CASCADE, related_name = :workflow_tasks, verbose_name = "workflow_tasks")
    task = ForeignKey(CMSTask; on_delete = :CASCADE, related_name = :workflow_tasks, verbose_name = "task",
                      limit_choices_to = Dict(:active => true))
    Meta(table = "cms_workflowtask", app_label = "cms", unique_together = [(:workflow, :task)], verbose_name = "workflow task order",
         verbose_name_plural = "workflow task orders")
end

"The workflow of a page and the pages below it (Wagtail's WorkflowPage): `page.workflowpage`."
@model struct WorkflowPage
    page = Juango.OneToOneField(Page; primary_key = true, on_delete = :CASCADE, verbose_name = "page", related_name = :workflowpage)
    workflow = ForeignKey(Workflow; on_delete = :CASCADE, related_name = :workflow_pages, verbose_name = "workflow")
    Meta(table = "cms_workflowpage", app_label = "cms", verbose_name = "workflow page", verbose_name_plural = "workflow pages")
end

"The workflow of a (snippet) model's objects (Wagtail's WorkflowContentType)."
@model struct WorkflowContentType
    content_type = Juango.OneToOneField(ContentType; primary_key = true, on_delete = :CASCADE, verbose_name = "content type",
                                        related_name = :cms_workflow_content_type)
    workflow = ForeignKey(Workflow; on_delete = :CASCADE, related_name = :workflow_content_types, verbose_name = "workflow")
    Meta(table = "cms_workflowcontenttype", app_label = "cms", verbose_name = "workflow content type",
         verbose_name_plural = "workflow content types")
end

"A workflow started on an object (Wagtail's WorkflowState): its status and the task state it's at."
@model struct WorkflowState
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"), verbose_name = "content type")
    base_content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"), verbose_name = "base content type")
    object_id = CharField(max_length = 255, verbose_name = "object id")
    workflow = ForeignKey(Workflow; on_delete = :CASCADE, verbose_name = "workflow", related_name = :workflow_states)
    status = CharField(max_length = 50, choices = WORKFLOW_STATUS_CHOICES, default = WF_IN_PROGRESS, verbose_name = "status")
    created_at = DateTimeField(auto_now_add = true, verbose_name = "created at")
    requested_by = ForeignKey(:__user_model__; null = true, blank = true, on_delete = :SET_NULL, related_name = :requested_workflows,
                              verbose_name = "requested by")
    current_task_state = Juango.OneToOneField(:TaskState; on_delete = :SET_NULL, null = true, blank = true, related_name = Symbol("+"),
                                              verbose_name = "current task state")
    Meta(table = "cms_workflowstate", app_label = "cms", verbose_name = "Workflow state", verbose_name_plural = "Workflow states",
         constraints = [Juango.UniqueConstraint(; fields = [:base_content_type, :object_id], name = "unique_in_progress_workflow",
                                                condition = Q(status__in = [WF_IN_PROGRESS, WF_NEEDS_CHANGES]))],
         indexes = [Index(fields = ["content_type", "object_id"], name = "workflowstate_ct_id_idx"),
                    Index(fields = ["base_content_type", "object_id"], name = "workflowstate_base_ct_id_idx")])
end

"A task started on a revision, in a workflow state (Wagtail's TaskState; polymorphic as CMSTask)."
@model struct TaskState
    workflow_state = ForeignKey(WorkflowState; on_delete = :CASCADE, verbose_name = "workflow state", related_name = :task_states)
    revision = ForeignKey(Revision; on_delete = :CASCADE, verbose_name = "revision", related_name = :task_states)
    task = ForeignKey(CMSTask; on_delete = :CASCADE, verbose_name = "task", related_name = :task_states)
    status = CharField(max_length = 50, choices = TASK_STATUS_CHOICES, default = WF_IN_PROGRESS, verbose_name = "status")
    started_at = DateTimeField(auto_now_add = true, verbose_name = "started at")
    finished_at = DateTimeField(null = true, blank = true, verbose_name = "finished at")
    finished_by = ForeignKey(:__user_model__; null = true, blank = true, on_delete = :SET_NULL, related_name = :finished_task_states,
                             verbose_name = "finished by")
    comment = TextField(blank = true, default = "")
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = :cms_task_states, verbose_name = "content type")
    Meta(table = "cms_taskstate", app_label = "cms", verbose_name = "Task state", verbose_name_plural = "Task states")
end

# --- small helpers ------------------------------------------------------------------------------------------------------

wf_setting(k::Symbol, default) = get(settings, k, default)
"`workflows_enabled()`: WAGTAIL_WORKFLOW_ENABLED (true by default)."
workflows_enabled() = wf_setting(:WAGTAIL_WORKFLOW_ENABLED, true) !== false
wf_reapproval() = wf_setting(:WAGTAIL_WORKFLOW_REQUIRE_REAPPROVAL_ON_EDIT, false) === true
wf_pk(x) = x === nothing ? nothing : x isa Model ? x.pk : x
wf_user_pk(u) = u === nothing || !(u isa Model) ? nothing : u.pk
"Wagtail's `user == other` (two missing users are the same)."
wf_same_user(a, b) = wf_user_pk(a) == wf_user_pk(b) && (wf_user_pk(a) !== nothing || (a === nothing && b === nothing))
wf_is_superuser(u) = u isa Model && u.is_superuser === true
wf_has_field(@nospecialize(T), name::Symbol) = any(f -> f.name === name, all_fields(T))
wf_choice_label(choices, v) = (i = findfirst(p -> p.first == v, choices); i === nothing ? string(v) : gettext(choices[i].second))

"The content type of an object's workflow states (its own: a page's specific type)."
wf_content_type(@nospecialize(obj)) = is_page(obj) ? get_for_model(something(specific_class(obj), typeof(obj))) :
                                                     get_for_model(typeof(obj); for_concrete_model = false)
"The base content type of an object's workflow states and revisions (Page for pages)."
wf_base_content_type(@nospecialize(obj)) = is_page(obj) ? get_for_model(Page) : base_content_type(typeof(obj))
"An object's latest revision (Wagtail's `get_latest_revision`), or nothing."
wf_latest_revision(@nospecialize(obj)) =
    obj.latest_revision_id === nothing ? nothing : first(filter(objects(Revision); id = obj.latest_revision_id))
wf_get(@nospecialize(T), id) = id === nothing ? nothing : first(filter(objects(T); pk = id))

# --- which models have workflows (Wagtail's WorkflowMixin) ---------------------------------------------------------------

"""
    is_workflow_model(T) -> Bool

Whether a model's objects go through workflows (Wagtail's WorkflowMixin): pages do; another model says so with a
method, `JuangoCMS.is_workflow_model(::Type{Banner}) = true` (it must be a DraftStateMixin, as Wagtail requires). Its
workflow is the one assigned to its content type (WorkflowContentType), unless `get_workflow` has a method for it.
"""
is_workflow_model(@nospecialize(T)) = false
is_workflow_model(::Type{Page}) = true
"Whether an object's model (or a multi-table parent of it) has workflows."
uses_workflows(@nospecialize(T)) = T isa Type && T <: Model && (is_page_model(T) || (is_draftstate_model(T) && any(is_workflow_model, Juango.lineage(T))))

"`get_default_workflow(T)`: the active workflow assigned to a (non-page) model's content type, or nothing."
function get_default_workflow(@nospecialize(T))
    workflows_enabled() || return nothing
    ct = get_for_model(T; for_concrete_model = false)
    wct = first(select_related(filter(objects(WorkflowContentType); content_type_id = ct.id, workflow__active = true), :workflow))
    wct === nothing ? nothing : wct.workflow
end

"""
    get_workflow(obj) -> Workflow or nothing

The active workflow of an object (Wagtail's `get_workflow`): a page's own (WorkflowPage) or its nearest ancestor's; another
model's, its content type's (`get_default_workflow`). Define a method for a model of yours for something else.
"""
function get_workflow(@nospecialize(obj))
    workflows_enabled() || return nothing
    is_page(obj) || return get_default_workflow(typeof(obj))
    paths = wf_ancestor_paths(obj; inclusive = true)
    isempty(paths) && return nothing
    best = nothing
    bestdepth = -1
    for wp in select_related(filter(objects(WorkflowPage); page__path__in = paths, workflow__active = true), :workflow, :page)
        d = wp.page.depth
        d > bestdepth && (best = wp.workflow; bestdepth = d)
    end
    best
end
wf_ancestor_paths(@nospecialize(page); inclusive::Bool) =
    page.path === nothing ? String[] : String[page.path[1:i] for i in MP_STEPLEN:MP_STEPLEN:length(page.path) if inclusive || i < length(page.path)]

"`has_workflow(obj)`: the object has an active workflow (Wagtail's `has_workflow`)."
function has_workflow(@nospecialize(obj))
    workflows_enabled() || return false
    if is_page(obj)
        paths = wf_ancestor_paths(obj; inclusive = true)
        return !isempty(paths) && exists(filter(objects(WorkflowPage); page__path__in = paths, workflow__active = true))
    end
    get_workflow(obj) !== nothing
end

"`workflow_states(obj)`: the workflow states of an object (Wagtail's `workflow_states`), a QuerySet."
workflow_states(@nospecialize(obj)) =
    filter(objects(WorkflowState); base_content_type_id = wf_base_content_type(obj).id, object_id = Juango.pk_string(obj))
"`active_workflow_states(qs)`: those in progress or needing changes (Wagtail's `WorkflowState.objects.active()`)."
active_workflow_states(qs = objects(WorkflowState)) = filter(qs, Q(status = WF_IN_PROGRESS) | Q(status = WF_NEEDS_CHANGES))
"`task_states_for(obj)`: the task states of an object's workflows (Wagtail's `TaskState.objects.for_instance`)."
task_states_for(@nospecialize(obj)) =
    filter(objects(TaskState); workflow_state__base_content_type_id = wf_base_content_type(obj).id,
           workflow_state__object_id = Juango.pk_string(obj))

"`workflow_in_progress(obj)`: a workflow is in progress on the object (not one needing changes)."
function workflow_in_progress(@nospecialize(obj))
    workflows_enabled() || return false
    obj.pk === nothing && return false
    exists(filter(workflow_states(obj); status = WF_IN_PROGRESS))
end
"`current_workflow_state(obj)`: the object's workflow state in progress or needing changes, or nothing."
function current_workflow_state(@nospecialize(obj))
    workflows_enabled() || return nothing
    obj.pk === nothing && return nothing
    first(select_related(active_workflow_states(workflow_states(obj)), :current_task_state))
end
"`current_workflow_task_state(obj)`: the task state (as its own type) of the object's workflow in progress, or nothing."
function current_workflow_task_state(@nospecialize(obj))
    ws = current_workflow_state(obj)
    (ws === nothing || ws.status != WF_IN_PROGRESS || ws.current_task_state_id === nothing) && return nothing
    specific(ws.current_task_state)
end
"`current_workflow_task(obj)`: the task (as its own type) the object's workflow in progress is at, or nothing."
function current_workflow_task(@nospecialize(obj))
    ts = current_workflow_task_state(obj)
    ts === nothing ? nothing : specific(ts.task)
end

"""
    AbstractWorkflowLock

A workflow lock's type (Wagtail's WorkflowLock, and a task's `lock_class`): made as `L(object, task)`; `lock_for_user(lock,
user)` says whether it locks the object against the user (the task's `locked_for_user`) and `lock_message(lock, user)`
what the editor shows. Give a task type its own: `JuangoCMS.lock_class(::MyTask) = MyLock`, with
`struct MyLock <: JuangoCMS.AbstractWorkflowLock; object; task; end` and its own `lock_message`.
"""
abstract type AbstractWorkflowLock end
"The default workflow lock (Wagtail's WorkflowLock)."
struct WorkflowLock <: AbstractWorkflowLock
    object::Any
    task::Any
end
"`lock_class(task)`: the type of the workflow lock an object at this task has (Wagtail's `Task.lock_class`): WorkflowLock by default."
lock_class(@nospecialize(task)) = WorkflowLock
"`lock_for_user(lock, user)`: the lock holds the object against the user's edits (its task's `locked_for_user`)."
lock_for_user(l::AbstractWorkflowLock, user) = locked_for_user(l.task, l.object, user) === true
"""
`lock_message(lock, user)`: the message the editor shows of a workflow lock that holds for the user (Wagtail's
`WorkflowLock.get_message`): the object awaits moderation (at which task of which workflow), and only the task's reviewers
may edit it.
"""
function lock_message(l::AbstractWorkflowLock, user)
    obj, task = l.object, l.task
    ws = current_workflow_state(obj)
    model_name = string(modelmeta(is_page(obj) ? Page : typeof(obj)).verbose_name)
    info = if ws !== nothing && length(wf_ordered_task_ids(ws.workflow_id; active_only = false)) == 1
        uppercasefirst(fmt("This %(model_name)s is currently awaiting moderation.", (; model_name)))
    else
        uppercasefirst(fmt("This %(model_name)s is awaiting <b>'%(task_name)s'</b> in the <b>'%(workflow_name)s'</b> workflow.",
                           (; model_name, task_name = hesc(task.name), workflow_name = hesc(ws === nothing ? "" : ws.workflow.name))))
    end
    info * " " * uppercasefirst(fmt("Only reviewers for this task can edit the %(model_name)s.", (; model_name)))
end

"""
    workflow_lock(obj, user) -> NamedTuple or nothing

The workflow lock on an object (Wagtail's `get_lock` with a workflow in progress): its task's `lock_class` (a subtype of
AbstractWorkflowLock, else a TypeError, as Wagtail's) made for the object, which says whether it's locked for the user and
the message. `(; locked, message, kind = :workflow, task, lock)`.
"""
function workflow_lock(@nospecialize(obj), user)
    uses_workflows(typeof(obj)) || return nothing
    task = current_workflow_task(obj)
    task === nothing && return nothing
    L = lock_class(task)
    (L isa Type && L <: AbstractWorkflowLock) ||
        throw(TypeError(:workflow_lock, "the lock class of a task", Type{<:AbstractWorkflowLock}, L))
    l = L(obj, task)
    locked = lock_for_user(l, user)
    (; locked = locked, message = locked ? lock_message(l, user) : nothing, kind = :workflow, task = task, lock = l)
end

# --- workflows ---------------------------------------------------------------------------------------------------------

"The ids of a workflow's tasks in order (the active ones only with `active_only`)."
function wf_ordered_task_ids(workflow_id; active_only::Bool = false)
    rows = values_list(order_by(filter(objects(WorkflowTask); workflow_id = workflow_id), "sort_order", "id"), :task_id; flat = true)
    ids = collect(Any, rows)
    if active_only && !isempty(ids)
        act = Set{Any}(values_list(filter(objects(CMSTask); id__in = ids, active = true), :id; flat = true))
        filter!(in(act), ids)
    end
    ids
end
wf_tasks_in_order(ids) = isempty(ids) ? Any[] : (byid = Dict{Any,Any}(t.id => t for t in filter(objects(CMSTask); id__in = ids)); Any[byid[i] for i in ids if haskey(byid, i)])

"`workflow_tasks_list(workflow)`: the workflow's tasks (CMSTask), in order (Wagtail's `workflow.tasks`; also `workflow.tasks`)."
workflow_tasks_list(w::Workflow) = wf_tasks_in_order(wf_ordered_task_ids(w.id))
"`task_workflows(task)`: the workflows that use a task (Wagtail's `task.workflows`; also `task.workflows`)."
task_workflows(@nospecialize(task)) =
    order_by(filter(objects(Workflow); id__in = collect(Any, values_list(filter(objects(WorkflowTask); task_id = task.id), :workflow_id; flat = true))), "id")
"`task_active_workflows(task)`: the active workflows that use a task (`task.active_workflows`)."
task_active_workflows(@nospecialize(task)) = filter(task_workflows(task); active = true)

"""
    start_workflow!(workflow, obj, user) -> WorkflowState

Submit an object to a workflow (Wagtail's `Workflow.start`): a WorkflowState in progress, requested by `user`, at the
first task (its TaskState on the object's latest revision). Sends `workflow_submitted`; logs "wagtail.workflow.start".
"""
function start_workflow!(w::Workflow, @nospecialize(obj::Model), user)
    atomic() do
        state = WorkflowState(; content_type_id = wf_content_type(obj).id, base_content_type_id = wf_base_content_type(obj).id,
                              object_id = Juango.pk_string(obj), workflow = w, status = WF_IN_PROGRESS, requested_by = wf_user_or_nothing(user))
        save!(state)
        update_workflow!(state; user = user)
        send(workflow_submitted, WorkflowState; instance = state, user = user)
        cts = state.current_task_state_id === nothing ? nothing : state.current_task_state
        next_task_data = cts === nothing ? nothing : Dict{String,Any}("id" => cts.task.id, "title" => cts.task.name)
        log_action(obj, "wagtail.workflow.start";
                   data = Dict{String,Any}("workflow" => Dict{String,Any}("id" => w.id, "title" => w.name, "status" => state.status,
                                                                          "next" => next_task_data,
                                                                          "task_state_id" => cts === nothing ? nothing : cts.id)),
                   revision = wf_latest_revision(obj), user = user)
        state
    end
end
wf_user_or_nothing(u) = u isa Model && u.pk !== nothing ? u : nothing

"""
    deactivate_workflow!(workflow; user = nothing)

Make a workflow inactive (Wagtail's `Workflow.deactivate`): its states in progress are cancelled and its page and content
type assignments removed.
"""
function deactivate_workflow!(w::Workflow; user = nothing)
    atomic() do
        w.active = false
        for state in filter(objects(WorkflowState); workflow_id = w.id, status = WF_IN_PROGRESS)
            cancel_workflow!(state; user = user)
        end
        delete!(filter(objects(WorkflowPage); workflow_id = w.id))
        delete!(filter(objects(WorkflowContentType); workflow_id = w.id))
        save!(w)
    end
    w
end

"`workflow_page_pages(wp)`: the pages a WorkflowPage applies to: its page and those below it without one of their own (Wagtail's `get_pages`)."
function workflow_page_pages(wp::WorkflowPage)
    page = wp.page
    qs = filter(objects(Page); path__startswith = page.path)
    for (path, depth) in values_list(exclude(filter(objects(WorkflowPage); page__path__startswith = page.path), page_id = page.id),
                                     :page__path, :page__depth)
        qs = exclude(qs; path__startswith = path, depth__gte = depth)
    end
    qs
end
"`all_workflow_pages(workflow)`: the pages a workflow applies to (Wagtail's `all_pages`; also `workflow.all_pages`)."
function all_workflow_pages(w::Workflow)
    qs = Juango.none(objects(Page))
    for wp in filter(objects(WorkflowPage); workflow_id = w.id)
        qs = qs | workflow_page_pages(wp)
    end
    qs
end

# --- workflow states -------------------------------------------------------------------------------------------------------

"""The object a workflow state is about (Wagtail's `content_object`): a page as Page, another object as its base model."""
function workflow_state_object(ws::WorkflowState)
    get!(instance_cache(ws), :_wf_content_object) do
        T = model_class(Juango.get_for_id(ws.base_content_type_id))
        T === nothing ? nothing : first(filter(objects(T); pk = Juango.pk_value(T, ws.object_id)))
    end
end
wf_specific_object(ws::WorkflowState) = (o = workflow_state_object(ws); o !== nothing && is_page(o) ? specific(o) : o)

function Juango.clean(ws::WorkflowState)
    if ws.status in (WF_IN_PROGRESS, WF_NEEDS_CHANGES)
        # (the constraint is conditional, which MySQL doesn't have: checked here too, as Wagtail's)
        qs = filter(active_workflow_states(); base_content_type_id = ws.base_content_type_id, object_id = ws.object_id)
        ws.pk === nothing || (qs = exclude(qs; pk = ws.pk))
        exists(qs) && throw(ValidationError(Dict(:__all__ => [gettext("There may only be one in progress or needs changes workflow state per page/snippet.")])))
    end
    nothing
end
function Base.show(io::IO, ws::WorkflowState)
    o = workflow_state_object(ws)
    print(io, fmt("Workflow '%(workflow_name)s' on %(model_name)s '%(title)s': %(status)s",
                  (; workflow_name = string(ws.workflow), model_name = o === nothing ? "" : string(modelmeta(typeof(o)).verbose_name),
                   title = o === nothing ? "" : string(o), status = ws.status)))
end

wf_workflow_data(ws::WorkflowState, ts) = Dict{String,Any}("id" => ws.workflow_id, "title" => ws.workflow.name, "status" => ws.status,
                                                         "task_state_id" => ts === nothing ? nothing : ts.id,
                                                         "task" => ts === nothing ? nothing : Dict{String,Any}("id" => ts.task.id, "title" => ts.task.name))

"""
    resume_workflow!(state; user = nothing)

Put a state needing changes back in progress and restart its current task (Wagtail's `resume`: "Resubmit"). Logs
"wagtail.workflow.resume".
"""
function resume_workflow!(ws::WorkflowState; user = nothing)
    ws.status == WF_NEEDS_CHANGES || throw(Juango.PermissionDenied())
    cts = ws.current_task_state
    revision = cts.revision
    ws.current_task_state = nothing
    ws.status = WF_IN_PROGRESS
    save!(ws)
    log_action(wf_specific_object(ws), "wagtail.workflow.resume"; data = Dict{String,Any}("workflow" => wf_workflow_data(ws, cts)),
               revision = revision, user = user)
    update_workflow!(ws; user = user, next_task = cts.task)
end

"`user_can_cancel(state, user)`: the user may cancel the workflow: its requester, the object's owner, or a reviewer of its task."
function user_can_cancel(ws::WorkflowState, user)
    o = workflow_state_object(ws)
    if o !== nothing && (is_page(o) || is_lockable_model(typeof(o))) && o.locked === true && !wf_same_user(o.locked_by_id === nothing ? nothing : o.locked_by, user)
        return false
    end
    wf_same_user(user, ws.requested_by_id === nothing ? nothing : ws.requested_by) && return true
    if o !== nothing && wf_has_field(typeof(o), :owner)
        wf_same_user(user, o.owner_id === nothing ? nothing : o.owner) && return true
    end
    ws.current_task_state_id === nothing && return false
    cts = ws.current_task_state
    cts.status == WF_IN_PROGRESS && any(a -> a[1] == "approve", get_actions(specific(cts.task), o, user))
end

"""
    update_workflow!(state; user = nothing, next_task = nothing)

Move a workflow state on (Wagtail's `update`): needing changes when its current task state was rejected; else on to
`next_task` or the next task not yet approved (started if the current one isn't in progress), or finished.
"""
function update_workflow!(ws::WorkflowState; user = nothing, next_task = nothing)
    ws.status == WF_IN_PROGRESS || return nothing          # (a finished or cancelled workflow doesn't move)
    cts = ws.current_task_state_id === nothing ? nothing : ws.current_task_state
    current_status = cts === nothing ? nothing : cts.status
    if current_status == TS_REJECTED
        ws.status = WF_NEEDS_CHANGES
        save!(ws)
        send(workflow_rejected, WorkflowState; instance = ws, user = user)
    else
        next_task === nothing && (next_task = get_next_task(ws))
        if next_task !== nothing
            if cts === nothing || cts.status != WF_IN_PROGRESS
                ts = start_task!(specific(next_task), ws; user = user)
                ws.current_task_state = ts
                save!(ws)
                ts.status != WF_IN_PROGRESS && update_workflow!(ws; user = user)        # (a task that approved itself)
            end
        else
            finish_workflow!(ws; user = user)
        end
    end
    nothing
end

"`successful_task_states(state)`: its approved and skipped task states (on the latest revision only, with WAGTAIL_WORKFLOW_REQUIRE_REAPPROVAL_ON_EDIT)."
function successful_task_states(ws::WorkflowState)
    qs = filter(objects(TaskState), Q(workflow_state_id = ws.id) & (Q(status = WF_APPROVED) | Q(status = TS_SKIPPED)))
    if wf_reapproval()
        o = workflow_state_object(ws)
        qs = filter(qs; revision_id = o === nothing ? nothing : o.latest_revision_id)
    end
    qs
end
wf_remaining_task_ids(ws::WorkflowState) =
    (done = Set{Any}(values_list(successful_task_states(ws), :task_id; flat = true));
     filter(i -> !(i in done), wf_ordered_task_ids(ws.workflow_id; active_only = true)))
"`get_next_task(state)`: the next active task not yet approved or skipped (Wagtail's), a CMSTask, or nothing."
get_next_task(ws::WorkflowState) = (ids = wf_remaining_task_ids(ws); isempty(ids) ? nothing : wf_get(CMSTask, first(ids)))
"`is_at_final_task(state)`: the next task is the last left (Wagtail's)."
is_at_final_task(ws::WorkflowState) = (ids = wf_remaining_task_ids(ws); isempty(ids) || first(ids) == last(ids))
"`workflow_state_is_active(state)`: in progress or needing changes (Wagtail's `is_active`; also `state.is_active`)."
workflow_state_is_active(ws::WorkflowState) = !(ws.status in (WF_APPROVED, WF_CANCELLED))

"""
    cancel_workflow!(state; user = nothing)

Cancel a workflow in progress or needing changes (Wagtail's `cancel`): its task states in progress are cancelled. Logs
"wagtail.workflow.cancel"; sends `workflow_cancelled`.
"""
function cancel_workflow!(ws::WorkflowState; user = nothing)
    ws.status in (WF_IN_PROGRESS, WF_NEEDS_CHANGES) || throw(Juango.PermissionDenied())
    ws.status = WF_CANCELLED
    save!(ws)
    cts = ws.current_task_state_id === nothing ? nothing : ws.current_task_state
    log_action(wf_specific_object(ws), "wagtail.workflow.cancel"; data = Dict{String,Any}("workflow" => wf_workflow_data(ws, cts)),
               revision = cts === nothing ? nothing : cts.revision_id, user = user)
    for state in filter(objects(TaskState); workflow_state_id = ws.id, status = WF_IN_PROGRESS)
        cancel_task!(specific(state); user = user)
    end
    send(workflow_cancelled, WorkflowState; instance = ws, user = user)
    nothing
end

"""
    finish_workflow!(state; user = nothing)

Finish a workflow whose tasks are all approved (Wagtail's `finish`): approved, then its finish action
(WAGTAIL_FINISH_WORKFLOW_ACTION, `publish_workflow_state` by default). Sends `workflow_approved`.
"""
function finish_workflow!(ws::WorkflowState; user = nothing)
    ws.status == WF_IN_PROGRESS || throw(Juango.PermissionDenied())
    atomic() do
        ws.status = WF_APPROVED
        save!(ws)
        on_finish = wf_setting(:WAGTAIL_FINISH_WORKFLOW_ACTION, publish_workflow_state)
        on_finish isa AbstractString && (on_finish = wf_resolve_function(on_finish))
        on_finish(ws; user = user)
        send(workflow_approved, WorkflowState; instance = ws, user = user)
    end
    nothing
end
function wf_resolve_function(s::AbstractString)
    parts = split(s, '.')
    m = Main
    for p in parts[1:end-1]
        m = getfield(m, Symbol(p))
    end
    getfield(m, Symbol(parts[end]))
end

"The default finish action (Wagtail's `publish_workflow_state`): publish the object's latest revision, by `user`."
function publish_workflow_state(ws::WorkflowState; user = nothing)
    o = workflow_state_object(ws)
    rev = wf_latest_revision(o)
    rev === nothing || publish!(rev; user = user)
    nothing
end

"`copy_approved_task_states_to_revision!(state, revision)`: copies of its approved task states, on another revision."
function copy_approved_task_states_to_revision!(ws::WorkflowState, revision)
    for state in filter(objects(TaskState); workflow_state_id = ws.id, status = WF_APPROVED)
        copy_task_state(state; update_attrs = Dict{Symbol,Any}(:revision => revision))
    end
    nothing
end

"`workflow_state_revisions(state)`: the revisions its task states were on (Wagtail's `revisions()`)."
workflow_state_revisions(ws::WorkflowState) =
    filter(objects(Revision); base_content_type_id = ws.base_content_type_id, object_id = ws.object_id,
           id__in = collect(Any, values_list(filter(objects(TaskState); workflow_state_id = ws.id), :revision_id; flat = true)))

function wf_applicable_task_states(ws::WorkflowState)
    qs = filter(objects(TaskState); workflow_state_id = ws.id)
    if wf_reapproval()
        latest = first(values_list(order_by(workflow_state_revisions(ws), "-created_at", "-id"), :id; flat = true))
        qs = filter(qs; revision_id = latest)
    end
    qs
end
function wf_latest_state_by_task(ws::WorkflowState)
    latest = Dict{Any,Any}()
    for ts in order_by(wf_applicable_task_states(ws), "started_at", "id")       # (the latest wins)
        latest[ts.task_id] = ts
    end
    latest
end

"""
    all_tasks_with_status(state) -> Vector

The workflow's tasks, each with the status of its latest task state in this workflow state (`task.status`, nothing for one
not started) and its label (`task.status_display`, "Not started") (Wagtail's).
"""
function all_tasks_with_status(ws::WorkflowState)
    latest = wf_latest_state_by_task(ws)
    tasks = workflow_tasks_list(ws.workflow)
    for t in tasks
        ts = get(latest, t.id, nothing)
        instance_cache(t)[:_wf_status] = ts === nothing ? nothing : ts.status
        instance_cache(t)[:_wf_status_display] = ts === nothing ? gettext("Not started") : wf_choice_label(TASK_STATUS_CHOICES, ts.status)
    end
    tasks
end
"`all_tasks_with_state(state)`: the workflow's tasks, each with its latest task state here (`task.task_state`, or nothing) (Wagtail's)."
function all_tasks_with_state(ws::WorkflowState)
    latest = wf_latest_state_by_task(ws)
    tasks = workflow_tasks_list(ws.workflow)
    for t in tasks
        ts = get(latest, t.id, nothing)
        instance_cache(t)[:_wf_task_state] = ts
        instance_cache(t)[:_wf_task_state_id] = ts === nothing ? nothing : ts.id
    end
    tasks
end

# --- tasks -------------------------------------------------------------------------------------------------------------------

"Whether a task (of any task model) is a GroupApprovalTask or a multi-table child of one."
is_group_approval_task(@nospecialize(task)) = task isa Model && any(L -> L === GroupApprovalTask, Juango.lineage(typeof(task)))
"`task_state_model(task)`: the TaskState model its task states are (Wagtail's `task_state_class`): define it for a task model with its own."
task_state_model(@nospecialize(task)) = TaskState
"`task_description(T)`: a task model's description in the editor (Wagtail's `get_description`)."
task_description(@nospecialize(T)) = T === GroupApprovalTask ? gettext("Members of the chosen Wagtail Groups can approve this task") : ""
"`task_verbose_name(T)`: a task model's name (Wagtail's `get_verbose_name`)."
task_verbose_name(@nospecialize(T)) = (s = string(modelmeta(T).verbose_name); isempty(s) ? s : uppercasefirst(s))
"`task_models()`: the task models (Wagtail's `get_task_types`): GroupApprovalTask and the other multi-table children of CMSTask."
task_models() = Any[T for T in all_models() if T !== CMSTask && !isabstracttype(T) && !modelmeta(T).proxy && any(L -> L === CMSTask, Juango.lineage(T))]

# Each of these takes the task as its own type (`specific`): a base CMSTask that's really a GroupApprovalTask (or one of
# yours) is loaded as that first, so a method for your task model is the one called.
wf_dispatch(f, @nospecialize(task), args...; kw...) = (s = specific(task); s === task ? nothing : Some(f(s, args...; kw...)))

"""
    start_task!(task, workflow_state; user = nothing) -> TaskState

Start a task on a workflow state (Wagtail's `Task.start`): a task state in progress on the object's latest revision. Sends
`task_submitted`. A GroupApprovalTask first unlocks an object locked by someone outside its groups.
"""
function start_task!(@nospecialize(task::Model), ws::WorkflowState; user = nothing)
    r = wf_dispatch(start_task!, task, ws; user = user)
    r === nothing || return something(r)
    is_group_approval_task(task) && wf_group_unlock!(task, ws)
    default_start_task!(task, ws; user = user)
end
"Wagtail's `Task.start` itself (for a task model's own `start_task!` method to call)."
function default_start_task!(@nospecialize(task::Model), ws::WorkflowState; user = nothing)
    M = task_state_model(task)
    o = workflow_state_object(ws)
    ts = M(; workflow_state = ws, status = WF_IN_PROGRESS, revision = wf_latest_revision(o), task_id = task.pk)
    save!(ts)
    s = specific(ts)
    send(task_submitted, typeof(s); instance = s, user = user)
    ts
end
function wf_group_unlock!(@nospecialize(task), ws::WorkflowState)
    o = workflow_state_object(ws)
    (o !== nothing && (is_page(o) || is_lockable_model(typeof(o))) && o.locked_by_id !== nothing) || return nothing
    # (the object locked by someone who can't review it: unlocked, or it would be stuck)
    mine = Set{Any}(values_list(o.locked_by.groups, :id; flat = true))
    any(in(mine), values_list(task.groups, :id; flat = true)) && return nothing
    o.locked = false; o.locked_by = nothing; o.locked_at = nothing
    save_lock_fields!(o)
    nothing
end

"""
    on_action!(task, task_state, user, action_name; kw...)

Act on a task state (Wagtail's `Task.on_action`): "approve" approves it, "reject" rejects it (`comment` among `kw`).
"""
function on_action!(@nospecialize(task::Model), ts, user, action_name; kw...)
    r = wf_dispatch(on_action!, task, ts, user, action_name; kw...)
    r === nothing || return something(r)
    atomic() do
        if action_name == "approve"
            approve_task!(ts; user = user, kw...)
        elseif action_name == "reject"
            reject_task!(ts; user = user, kw...)
        end
    end
    nothing
end

"Whether the user is in one of a group approval task's groups (cached on the user, as Wagtail's)."
function wf_user_in_groups(@nospecialize(task), user)
    user isa Model && user.pk !== nothing || return false
    cache = get!(instance_cache(user), :_group_approval_task_checks) do
        Dict{Any,Bool}()
    end::Dict{Any,Bool}
    get!(cache, task.pk) do
        mine = Set{Any}(values_list(user.groups, :id; flat = true))
        any(in(mine), values_list(task.groups, :id; flat = true))
    end
end

"`user_can_access_editor(task, obj, user)`: a user without edit permission may edit the object at this task (a group approval task's reviewers)."
function user_can_access_editor(@nospecialize(task::Model), obj, user)
    r = wf_dispatch(user_can_access_editor, task, obj, user)
    r === nothing || return something(r)
    is_group_approval_task(task) ? (wf_is_superuser(user) || wf_user_in_groups(task, user)) : false
end
"`locked_for_user(task, obj, user)`: the object at this task is locked against the user's edits (all but a group approval task's reviewers)."
function locked_for_user(@nospecialize(task::Model), obj, user)
    r = wf_dispatch(locked_for_user, task, obj, user)
    r === nothing || return something(r)
    is_group_approval_task(task) ? !(wf_is_superuser(user) || wf_user_in_groups(task, user)) : false
end
"`user_can_lock(task, obj, user)`: a user without the lock permission may lock the object at this task."
function user_can_lock(@nospecialize(task::Model), obj, user)
    r = wf_dispatch(user_can_lock, task, obj, user)
    r === nothing || return something(r)
    is_group_approval_task(task) ? wf_user_in_groups(task, user) : false
end
"`user_can_unlock(task, obj, user)`: a user without the unlock permission may unlock the object at this task."
function user_can_unlock(@nospecialize(task::Model), obj, user)
    r = wf_dispatch(user_can_unlock, task, obj, user)
    r === nothing || return something(r)
    false
end
"""
    get_actions(task, obj, user) -> Vector of (name, label, needs_comment)

The actions the user can take on the object at this task (Wagtail's `get_actions`): a group approval task's reviewers
"Request changes" (reject, with a comment), "Approve", "Approve with comment".
"""
function get_actions(@nospecialize(task::Model), obj, user)
    r = wf_dispatch(get_actions, task, obj, user)
    r === nothing || return something(r)
    if is_group_approval_task(task) && (wf_is_superuser(user) || wf_user_in_groups(task, user))
        return Tuple{String,String,Bool}[("reject", gettext("Request changes"), true), ("approve", gettext("Approve"), false),
                                         ("approve", gettext("Approve with comment"), true)]
    end
    Tuple{String,String,Bool}[]
end
"""
    get_form_for_action(task, action) -> a form maker, or nothing

The form an action asks for (Wagtail's `Task.get_form_for_action`): a function `(; data = nothing) -> Form`, by default
the comment form (`task_state_comment_form`). Its cleaned data are passed to `on_action!` as keywords; `nothing` for an
action that asks for nothing (`on_action!` gets no data). A task type's own:

    JuangoCMS.get_form_for_action(t::ReviewTask, action) =
        action == "approve" ? (; data = nothing) -> Form([:comment => CharField(required = false), :rating => IntegerField()]; data) :
                              task_state_comment_form
"""
function get_form_for_action(@nospecialize(task::Model), action)
    r = wf_dispatch(get_form_for_action, task, action)
    r === nothing ? task_state_comment_form : something(r)
end
"`get_template_for_action(task, action)`: the template of the action's dialog (Wagtail's; \"\" for the default)."
function get_template_for_action(@nospecialize(task::Model), action)
    r = wf_dispatch(get_template_for_action, task, action)
    r === nothing ? "" : something(r)
end
"`get_task_states_user_can_moderate(task, user)`: the task's states in progress the user can review, a QuerySet."
function get_task_states_user_can_moderate(@nospecialize(task::Model), user)
    r = wf_dispatch(get_task_states_user_can_moderate, task, user)
    r === nothing || return something(r)
    if is_group_approval_task(task) && (wf_is_superuser(user) || wf_user_in_groups(task, user))
        return filter(objects(TaskState); task_id = task.pk, status = WF_IN_PROGRESS)
    end
    Juango.none(objects(TaskState))
end
"`task_states_reviewable_by(user)`: the task states in progress the user can review, of every active task (Wagtail's `reviewable_by`)."
function task_states_reviewable_by(user)
    qs = Juango.none(objects(TaskState))
    for t in specific(filter(objects(CMSTask); active = true))
        qs = qs | get_task_states_user_can_moderate(t, user)
    end
    qs
end

"""
    deactivate_task!(task; user = nothing)

Make a task inactive (Wagtail's `Task.deactivate`): its task states in progress are cancelled (their workflows move on).
"""
function deactivate_task!(@nospecialize(task::Model); user = nothing)
    atomic() do
        task.active = false
        save!(task)
        for state in filter(objects(TaskState); task_id = task.pk, status = WF_IN_PROGRESS)
            cancel_task!(specific(state); user = user)
        end
    end
    task
end

# --- task states -------------------------------------------------------------------------------------------------------------

function Base.show(io::IO, ts::TaskState)
    print(io, fmt("Task '%(task_name)s' on Revision '%(revision_info)s': %(status)s",
                  (; task_name = string(ts.task), revision_info = sprint(show, ts.revision), status = ts.status)))
end

"""
    approve_task!(task_state; user = nothing, update = true, comment = "")

Approve a task state in progress (Wagtail's `TaskState.approve`) and move its workflow on. Logs "wagtail.workflow.approve";
sends `task_approved`.
"""
function approve_task!(@nospecialize(ts::Model); user = nothing, update::Bool = true, comment = "")
    wf_finish_task!(ts, WF_APPROVED, "approve", task_approved; user, update, comment)
end
"""
    reject_task!(task_state; user = nothing, update = true, comment = "")

Reject a task state in progress (Wagtail's `TaskState.reject`): its workflow needs changes. Logs "wagtail.workflow.reject";
sends `task_rejected`.
"""
function reject_task!(@nospecialize(ts::Model); user = nothing, update::Bool = true, comment = "")
    wf_finish_task!(ts, TS_REJECTED, "reject", task_rejected; user, update, comment)
end
function wf_finish_task!(@nospecialize(ts::Model), status, action, sig; user, update, comment)
    ts.status == WF_IN_PROGRESS || throw(Juango.PermissionDenied())
    atomic() do
        ts.status = status
        ts.finished_at = timezone_now()
        ts.finished_by = wf_user_or_nothing(user)
        ts.comment = something(comment, "")
        save!(ts)
        log_state_change_action(ts, user, action)
        update && update_workflow!(ts.workflow_state; user = user)
        s = specific(ts)
        send(sig, typeof(s); instance = s, user = user)
    end
    ts
end

"""
    cancel_task!(task_state; user = nothing, resume = false, comment = "")

Cancel a task state (Wagtail's `TaskState.cancel`) and update its workflow; with `resume`, the workflow starts the same
task again.
"""
function cancel_task!(@nospecialize(ts::Model); user = nothing, resume::Bool = false, comment = "")
    atomic() do
        ts.status = WF_CANCELLED
        ts.finished_at = timezone_now()
        ts.comment = something(comment, "")
        ts.finished_by = wf_user_or_nothing(user)
        save!(ts)
        ws = ts.workflow_state
        resume ? update_workflow!(ws; user = user, next_task = specific(ts.task)) : update_workflow!(ws; user = user)
        s = specific(ts)
        send(task_cancelled, typeof(s); instance = s, user = user)
    end
    ts
end

"`task_type_started_at(task_state)`: when its task was first started in a run of task states of the same task (Wagtail's)."
function task_type_started_at(@nospecialize(ts::Model))
    started_at = nothing
    for s in order_by(filter(objects(TaskState); workflow_state_id = ts.workflow_state_id), "-started_at", "-id")
        if s.task_id == ts.task_id
            started_at = s.started_at
        elseif started_at !== nothing
            break
        end
    end
    started_at
end

"`copy_task_state(task_state; update_attrs, exclude_fields)`: a saved copy of a task state (as its own type) (Wagtail's `copy`)."
function copy_task_state(@nospecialize(ts::Model); update_attrs = Dict{Symbol,Any}(), exclude_fields = Symbol[])
    s = specific(ts)
    c = copy(s)
    for f in all_fields(typeof(c))
        (f.primary_key || f.name in exclude_fields) && setproperty!(c, f.name, nothing)
    end
    d = getfield(c, :_data)::Dict{Symbol,Any}
    haskey(d, :id) && (d[:id] = nothing)
    for (k, v) in update_attrs
        setproperty!(c, k, v)
    end
    save!(c)
    c
end

"`get_comment(task_state)`: the text the workflow history shows for it: the reviewer's comment (Wagtail's)."
get_comment(@nospecialize(ts::Model)) = something(ts.comment, "")

"Log an approval or rejection (Wagtail's `log_state_change_action`): on the object as its revision has it."
function log_state_change_action(@nospecialize(ts::Model), user, action)
    rev = ts.revision
    obj = revision_object(rev)
    ws = ts.workflow_state
    next_task = get_next_task(ws)
    log_action(obj, "wagtail.workflow." * action; user = user, revision = rev,
               data = Dict{String,Any}("workflow" => Dict{String,Any}("id" => ws.workflow_id, "title" => ws.workflow.name, "status" => ts.status,
                                                                      "task_state_id" => ts.id,
                                                                      "task" => Dict{String,Any}("id" => ts.task.id, "title" => ts.task.name),
                                                                      "next" => next_task === nothing ? nothing :
                                                                                Dict{String,Any}("id" => next_task.id, "title" => next_task.name)),
                                       "comment" => get_comment(ts)))
end

# --- computed attributes: `workflow.tasks`, `task.specific`, `state.content_object`, `page.workflow_in_progress`, ... -------

Juango.tattr(w::Workflow, ::Val{:tasks}) = workflow_tasks_list(w)
Juango.tattr(w::Workflow, ::Val{:all_pages}) = all_workflow_pages(w)
Juango.tattr(::Type{CMSTask}, t, ::Val{:specific}) = specific(t)
Juango.tattr(::Type{CMSTask}, t, ::Val{:workflows}) = task_workflows(t)
Juango.tattr(::Type{CMSTask}, t, ::Val{:active_workflows}) = task_active_workflows(t)
Juango.tattr(::Type{CMSTask}, t, ::Val{:status}) = get(instance_cache(t), :_wf_status, Juango.NOTFOUND)
Juango.tattr(::Type{CMSTask}, t, ::Val{:status_display}) = get(instance_cache(t), :_wf_status_display, Juango.NOTFOUND)
Juango.tattr(::Type{CMSTask}, t, ::Val{:task_state}) = get(instance_cache(t), :_wf_task_state, Juango.NOTFOUND)
Juango.tattr(::Type{CMSTask}, t, ::Val{:task_state_id}) = get(instance_cache(t), :_wf_task_state_id, Juango.NOTFOUND)
Juango.tattr(::Type{CMSTask}, t, ::Val{:description}) = task_description(typeof(specific(t)))
Juango.tattr(::Type{TaskState}, t, ::Val{:specific}) = specific(t)
Juango.tattr(::Type{TaskState}, t, ::Val{:comment_text}) = get_comment(t)
Juango.tattr(::Type{TaskState}, t, ::Val{:status_display}) = wf_choice_label(TASK_STATUS_CHOICES, t.status)
Juango.tattr(ws::WorkflowState, ::Val{:content_object}) = workflow_state_object(ws)
Juango.tattr(ws::WorkflowState, ::Val{:is_active}) = workflow_state_is_active(ws)
Juango.tattr(ws::WorkflowState, ::Val{:is_at_final_task}) = is_at_final_task(ws)
Juango.tattr(ws::WorkflowState, ::Val{:successful_task_states}) = successful_task_states(ws)
Juango.tattr(ws::WorkflowState, ::Val{:status_display}) = wf_choice_label(WORKFLOW_STATUS_CHOICES, ws.status)
Base.@nospecializeinfer Juango.tattr(@nospecialize(m::Model), ::Val{:has_workflow}) =
    uses_workflows(typeof(m)) ? has_workflow(m) : Juango.NOTFOUND
Base.@nospecializeinfer Juango.tattr(@nospecialize(m::Model), ::Val{:workflow_in_progress}) =
    uses_workflows(typeof(m)) ? workflow_in_progress(m) : Juango.NOTFOUND
Base.@nospecializeinfer Juango.tattr(@nospecialize(m::Model), ::Val{:current_workflow_state}) =
    uses_workflows(typeof(m)) ? current_workflow_state(m) : Juango.NOTFOUND
Base.@nospecializeinfer Juango.tattr(@nospecialize(m::Model), ::Val{:current_workflow_task_state}) =
    uses_workflows(typeof(m)) ? current_workflow_task_state(m) : Juango.NOTFOUND
Base.@nospecializeinfer Juango.tattr(@nospecialize(m::Model), ::Val{:current_workflow_task}) =
    uses_workflows(typeof(m)) ? current_workflow_task(m) : Juango.NOTFOUND
Base.@nospecializeinfer Juango.tattr(@nospecialize(m::Model), ::Val{:workflow_states}) =
    uses_workflows(typeof(m)) ? workflow_states(m) : Juango.NOTFOUND

# --- publishing cancels the workflow, deleting deletes its states, new tasks get their content type -------------------------

"After an object is published: its workflow in progress is cancelled (`WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH`, Wagtail's `_after_publish`)."
function after_publish_workflow!(@nospecialize(obj), user)
    uses_workflows(typeof(obj)) || return nothing
    wf_setting(:WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH, true) === false && return nothing
    Juango.table_exists(Juango.backend(), modelmeta(WorkflowState).table) || return nothing
    ws = current_workflow_state(obj)
    ws === nothing || cancel_workflow!(ws; user = user)
    nothing
end

# (Wagtail's Task and TaskState __init__: a new one's content type is the model it's created as)
function wf_pre_save(sender; instance = nothing, raw = false, kw...)
    instance isa Model || return nothing
    raw === true && return nothing
    T = typeof(instance)
    if any(L -> L === CMSTask || L === TaskState, Juango.lineage(T))
        instance.content_type_id === nothing && (instance.content_type = get_for_model(T))
    elseif T === WorkflowState
        full_clean(instance)          # (Wagtail's WorkflowState.save)
    end
    nothing
end
# (Wagtail's WorkflowMixin `_workflow_states` relation: deleting an object deletes its workflow states)
function wf_post_delete(sender; instance = nothing, kw...)
    instance isa Model || return nothing
    T = typeof(instance)
    uses_workflows(T) || return nothing
    Juango.table_exists(Juango.backend(), modelmeta(WorkflowState).table) || return nothing
    delete!(filter(objects(WorkflowState); base_content_type_id = wf_base_content_type(instance).id, object_id = Juango.pk_string(instance)))
    nothing
end

# --- signals (Wagtail's wagtail.signals) ---------------------------------------------------------------------------------------

"Sent after a workflow is approved (finished): `instance` (the WorkflowState) and `user`."
const workflow_approved = Signal("workflow_approved")
"Sent after a workflow is rejected (needs changes): `instance`, `user`."
const workflow_rejected = Signal("workflow_rejected")
"Sent after a workflow is cancelled: `instance`, `user`."
const workflow_cancelled = Signal("workflow_cancelled")
"Sent after an object is submitted to a workflow: `instance`, `user`."
const workflow_submitted = Signal("workflow_submitted")
"Sent after a task state is approved, with the task state's own model as sender: `instance` (the TaskState), `user`."
const task_approved = Signal("task_approved")
"Sent after a task state is rejected: `instance`, `user`."
const task_rejected = Signal("task_rejected")
"Sent after a task is started (a task state made): `instance`, `user`."
const task_submitted = Signal("task_submitted")
"Sent after a task state is cancelled: `instance`, `user`."
const task_cancelled = Signal("task_cancelled")

# --- email notifications (Wagtail's admin/mail.py notifiers) ---------------------------------------------------------------------

"""
    notification_enabled(user, notification) -> Bool

Whether a user wants a kind of notification ("submitted", "approved", "rejected", "updated_comments"): their profile's
`<notification>_notifications` (Wagtail's UserProfile preferences; user_profile.jl). Other kinds: yes.
"""
notification_enabled(user, notification) =
    string(notification) in ("submitted", "approved", "rejected", "updated_comments") ?
        getproperty(get_user_profile(user), Symbol(string(notification) * "_notifications")) === true : true

wf_display_name(u) = u === nothing ? "" : (n = strip(string(something(Juango.get_full_name(u), ""))); isempty(n) ? string(u.username) : n)
wf_short_name(u) = (n = strip(string(something(u.first_name, ""))); isempty(n) ? string(u.username) : n)

"The users of a notification who get it: active, with an email address, wanting it (Wagtail's `get_valid_recipients`)."
wf_valid_recipients(users, notification) =
    Any[u for u in unique(users) if u !== nothing && u.is_active === true && !isempty(something(u.email, "")) && notification_enabled(u, notification)]

"""
    send_workflow_notification(template_base, recipients, context) -> Bool

Email each recipient (Wagtail's `EmailNotificationMixin.send_emails`): the subject and text of
`cms/notifications/<template_base>_subject.txt` and `.txt` (and `.html` with WAGTAILADMIN_NOTIFICATION_USE_HTML), with
`user` the recipient. True when every message was sent.
"""
function send_workflow_notification(template_base, recipients, context)
    isempty(recipients) && return true
    sent = 0
    for u in recipients
        ctx = merge(context, Dict{String,Any}("user" => u, "user_short_name" => wf_short_name(u)))
        ctx["edit_url"] = wf_edit_url(get(ctx, "object", nothing), u)
        subject = strip(replace(render_to_string("cms/notifications/" * template_base * "_subject.txt", ctx), r"\s+" => " "))
        text = wf_strip_lines(render_to_string("cms/notifications/" * template_base * ".txt", ctx))
        html = wf_setting(:WAGTAILADMIN_NOTIFICATION_USE_HTML, false) === true ?
               render_to_string("cms/notifications/" * template_base * ".html", ctx) : nothing
        try
            admin_send_mail(subject, text, [u.email]; html_message = html)
            sent += 1
        catch err
            @error "Failed to send notification email '$subject' to $(u.email)" exception = err
        end
    end
    sent == length(recipients)
end
wf_strip_lines(s) = strip(replace(join([rstrip(l) for l in split(s, '\n')], "\n"), r"\n{3,}" => "\n\n"))
wf_base_url() = rstrip(string(something(wf_setting(:WAGTAILADMIN_BASE_URL, nothing), "")), '/')
function wf_edit_url(@nospecialize(obj), user)
    obj === nothing && return nothing
    u = try
        is_page(obj) ? reverse_url("cmsadmin:edit"; page_id = obj.id) : admin_edit_url(obj, user)
    catch err
        err isa NoReverseMatch || rethrow()
        nothing
    end
    u === nothing ? nothing : wf_base_url() * u
end

function wf_state_context(ws::WorkflowState)
    o = workflow_state_object(ws)
    ctx = Dict{String,Any}("settings" => settings, "workflow" => ws.workflow, "object" => o,
                           "model_name" => o === nothing ? "" : string(modelmeta(typeof(o)).verbose_name), "base_url" => wf_base_url())
    if o !== nothing && is_page(o)
        p = specific(o)
        ctx["page"] = p
        ctx["title"] = admin_display_title(p)
        ctx["page_url"] = something(page_full_url(p), "")
    else
        ctx["title"] = o === nothing ? "" : latest_str(o)
    end
    ctx
end
wf_superusers() = collect(filter(user_queryset(); is_superuser = true))
wf_include_superusers() = wf_setting(:WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS, true) !== false
wf_without(users, trigger) = (k = wf_user_pk(trigger); k === nothing ? users : filter(u -> u.pk != k, users))

"Notify superusers that an object was submitted to a workflow (Wagtail's WorkflowStateSubmissionEmailNotifier)."
function notify_workflow_submitted(sender; instance = nothing, user = nothing, kw...)
    instance isa WorkflowState || return false
    users = wf_without(wf_include_superusers() ? wf_superusers() : Any[], user)
    recipients = wf_valid_recipients(users, "submitted")
    isempty(recipients) && return true
    ctx = wf_state_context(instance)
    ctx["requested_by"] = instance.requested_by_id === nothing ? nothing : instance.requested_by
    ctx["requester"] = wf_display_name(ctx["requested_by"])
    send_workflow_notification("workflow_state_submitted", recipients, ctx)
end
"Notify the requester that their workflow was approved (Wagtail's WorkflowStateApprovalEmailNotifier)."
function notify_workflow_approved(sender; instance = nothing, user = nothing, kw...)
    instance isa WorkflowState || return false
    rb = instance.requested_by_id === nothing ? nothing : instance.requested_by
    recipients = wf_valid_recipients(rb === nothing || wf_same_user(rb, user) ? Any[] : Any[rb], "approved")
    isempty(recipients) && return true
    send_workflow_notification("workflow_state_approved", recipients, wf_state_context(instance))
end
"Notify the requester that their workflow was rejected (Wagtail's WorkflowStateRejectionEmailNotifier)."
function notify_workflow_rejected(sender; instance = nothing, user = nothing, kw...)
    instance isa WorkflowState || return false
    rb = instance.requested_by_id === nothing ? nothing : instance.requested_by
    recipients = wf_valid_recipients(rb === nothing || wf_same_user(rb, user) ? Any[] : Any[rb], "rejected")
    isempty(recipients) && return true
    ctx = wf_state_context(instance)
    ts = specific(instance.current_task_state)
    ctx["task"] = ts.task
    ctx["task_state"] = ts
    ctx["comment"] = get_comment(ts)
    ctx["rejector"] = ts.finished_by_id === nothing ? "" : wf_display_name(ts.finished_by)
    send_workflow_notification("workflow_state_rejected", recipients, ctx)
end
"Notify a group approval task's reviewers (and superusers) that an object awaits them (Wagtail's GroupApprovalTaskStateSubmissionEmailNotifier)."
function notify_task_submitted(sender; instance = nothing, user = nothing, kw...)
    instance isa TaskState || return false
    task = specific(instance.task)
    is_group_approval_task(task) || return false
    gids = collect(Any, values_list(task.groups, :id; flat = true))
    users = isempty(gids) ? Any[] : collect(Any, Juango.distinct(filter(user_queryset(); groups__id__in = gids)))
    wf_include_superusers() && append!(users, wf_superusers())
    recipients = wf_valid_recipients(wf_without(users, user), "submitted")
    isempty(recipients) && return true
    ctx = wf_state_context(instance.workflow_state)
    ctx["task"] = task
    o = ctx["object"]
    ctx["preview_url"] = nothing
    if o !== nothing && is_page(o)
        ctx["preview_url"] = try
            wf_base_url() * reverse_url("cmsadmin:workflow_preview"; page_id = o.id, task_id = task.id)
        catch err
            err isa NoReverseMatch || rethrow()
            nothing
        end
    end
    send_workflow_notification("task_state_submitted", recipients, ctx)
end

function connect_workflow_receivers!()
    Juango.connect!(Juango.pre_save, wf_pre_save; dispatch_uid = "cms_workflow_pre_save")
    Juango.connect!(Juango.post_delete, wf_post_delete; dispatch_uid = "cms_workflow_states_deleted")
    # (the notifications: Wagtail's admin signal handlers, for the base models only, as Wagtail connects them)
    Juango.connect!(task_submitted, notify_task_submitted; sender = TaskState, dispatch_uid = "group_approval_task_submitted_email_notification")
    Juango.connect!(workflow_submitted, notify_workflow_submitted; sender = WorkflowState, dispatch_uid = "workflow_state_submitted_email_notification")
    Juango.connect!(workflow_rejected, notify_workflow_rejected; sender = WorkflowState, dispatch_uid = "workflow_state_rejected_email_notification")
    Juango.connect!(workflow_approved, notify_workflow_approved; sender = WorkflowState, dispatch_uid = "workflow_state_approved_email_notification")
    nothing
end

"""
The Reports menu's workflow reports (Wagtail's "Workflows" and "Workflow tasks" report menu items, admin/workflows.jl's
views): for those who may add, change or publish pages (Wagtail's WorkflowReportMenuItem.is_shown), when
WAGTAIL_WORKFLOW_ENABLED.
"""
workflow_report_shown(req) = workflows_enabled() && user_has_any_page_permission(req.user, ["add", "change", "publish"])
workflows_report_menu_item(req) = MenuItem(gettext("Workflows"), () -> reverse_url("cmsadmin:workflows_report"); name = "workflows",
                                           icon_name = "tasks", order = 800, is_shown = workflow_report_shown)
workflow_tasks_report_menu_item(req) = MenuItem(gettext("Workflow tasks"), () -> reverse_url("cmsadmin:workflow_tasks_report"); name = "workflow-tasks",
                                                icon_name = "thumbtack", order = 900, is_shown = workflow_report_shown)
