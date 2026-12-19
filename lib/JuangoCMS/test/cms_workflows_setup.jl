# What the workflows' test files share (cms_workflows*.jl): Wagtail's test task and moderated model
# (wagtail/test/testapp/models.py: SimpleTask, UserApprovalTask, ModeratedModel, under the app label "cmstests"), their
# tables, the default workflow Wagtail's migrations make (the "Moderators" and "Editors" groups of 0002_initial_data and
# 0048_add_default_workflows' "Moderators approval"), and the helpers (all named wf_). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

module WfTests
using Juango, JuangoCMS
"Wagtail's SimpleTask: a task with the base task's behaviour."
@model struct SimpleTask <: CMSTask
    Meta(app_label = "cmstests", table = "cmstests_simpletask")
end
"Wagtail's UserApprovalTaskState: a task state model of its own."
@model struct UserApprovalTaskState <: TaskState
    Meta(app_label = "cmstests", table = "cmstests_userapprovaltaskstate")
end
"Wagtail's UserApprovalTask: approved by one user (https://docs.wagtail.org/en/stable/extending/custom_tasks.html)."
@model struct UserApprovalTask <: CMSTask
    user = ForeignKey(:__user_model__; on_delete = :SET_NULL, null = true, blank = false, related_name = Symbol("+"))
    Meta(app_label = "cmstests", table = "cmstests_userapprovaltask")
end
JuangoCMS.task_state_model(::UserApprovalTask) = UserApprovalTaskState
JuangoCMS.user_can_access_editor(t::UserApprovalTask, obj, user) = user !== nothing && t.user_id == user.pk
JuangoCMS.locked_for_user(t::UserApprovalTask, obj, user) = !(user !== nothing && t.user_id == user.pk)
JuangoCMS.get_actions(t::UserApprovalTask, obj, user) =
    user !== nothing && t.user_id == user.pk ?
        Tuple{String,String,Bool}[("approve", "Approve", false), ("approve", "Approve with style", true), ("reject", "Reject", false)] :
        Tuple{String,String,Bool}[]
JuangoCMS.task_description(::Type{UserApprovalTask}) = "Only a specific user can approve this task"
"Wagtail's ModeratedModel: workflows, drafts and revisions, not lockable."
@model struct ModeratedModel <: DraftStateMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_moderatedmodel")
end
Base.show(io::IO, m::ModeratedModel) = print(io, m.text)
JuangoCMS.is_workflow_model(::Type{ModeratedModel}) = true
"Wagtail's CustomWorkflowLock: a workflow lock with its own message."
struct PvCustomWorkflowLock <: JuangoCMS.AbstractWorkflowLock
    object::Any
    task::Any
end
JuangoCMS.lock_message(::PvCustomWorkflowLock, user) = "If there is a door, there must be a key"
"Wagtail's CustomLockTask: its lock_class is PvCustomWorkflowLock, and it locks the object for everyone."
@model struct PvCustomLockTask <: CMSTask
    Meta(app_label = "cmstests", table = "cmstests_pv_customlocktask")
end
"The class a test sets as `lock_class` (test_typeerror_if_custom_lock_class_inherits_basic_locks' mock), nothing for PvCustomWorkflowLock."
const PV_LOCK_CLASS = Ref{Any}(nothing)
JuangoCMS.lock_class(::PvCustomLockTask) = something(PV_LOCK_CLASS[], PvCustomWorkflowLock)
JuangoCMS.locked_for_user(::PvCustomLockTask, obj, user) = true
end # module WfTests

const WT = WfTests
const WF_MODELS = Any[WT.SimpleTask, WT.UserApprovalTaskState, WT.UserApprovalTask, WT.ModeratedModel, WT.PvCustomLockTask]
redirect_stdout(devnull) do
    Juango.sync_models!(WF_MODELS); append!(PORT_MODELS, WF_MODELS)
end
Juango.update_permissions!(WF_MODELS)
register_snippet(WT.ModeratedModel)

# --- helpers --------------------------------------------------------------------------------------------------------------

"""
Wagtail's migrations' rows (0002_initial_data's groups, 0048_add_default_workflows): "Moderators" and "Editors", and the
"Moderators approval" workflow of one group approval task for Moderators, on the root page. (Keys from 9100: cms_block
deletes the groups after.)
"""
function wf_default_data!()
    # (as wf_user: same-named groups another file left, on MySQL whose blocks don't roll back, go first)
    delete!(filter(objects(Juango.Group); name__in = ["Moderators", "Editors"]))
    moderators = create(Juango.Group; id = 9101, name = "Moderators")
    create(Juango.Group; id = 9102, name = "Editors")
    task = create(GroupApprovalTask; name = "Moderators approval")
    Juango.add!(task.groups, moderators)
    wf = create(Workflow; name = "Moderators approval")
    create(WorkflowTask; workflow = wf, task_id = task.id, sort_order = 0)
    root = first(filter(objects(Page); depth = 1))
    root === nothing || create(WorkflowPage; page = root, workflow = wf)
    nothing
end
"A block of Wagtail's workflow TestCase: the snippets' block (`fixture` loads test.json) with the default workflow."
function wf_block(f; fixture::Bool = false, kw...)
    sn_block(; fixture = fixture, kw...) do
        foreach(get_for_model, Any[WF_MODELS..., Workflow, CMSTask, GroupApprovalTask, TaskState, WorkflowState])
        wf_default_data!()
        empty!(Juango.outbox)
        f()
    end
end
const WF_USER_ID = Ref(9500)
"Wagtail's `create_user(username)` / `create_superuser`: a user with a key from 9500 (deleted after the block)."
function wf_user(username; superuser::Bool = false, email = username * "@example.com", password = "password", kw...)
    WF_USER_ID[] += 1
    # (Wagtail's test database has no users yet: a same-named one another file left, setup.jl's "root", goes first;
    # root_user() makes it again when wanted)
    delete!(filter(objects(Juango.User); username = username))
    u = create(Juango.User; id = WF_USER_ID[], username = username, email = email, is_superuser = superuser, is_staff = superuser,
               is_active = true, kw...)
    Juango.set_password!(u, password); save!(u)
    u
end
"Wagtail's `get_user_model().objects.first()` (and `.last()`)."
wf_first_user() = first(order_by(objects(Juango.User), "id"))
wf_last_user() = first(order_by(objects(Juango.User), "-id"))
"Reload an object (Django's refresh_from_db)."
wf_reload(o) = get(objects(typeof(o)); pk = o.pk)
"Whether `t` falls between `t0` and `t1` (Wagtail's freeze_time; databases round to the second)."
wf_during(t, t0, t1) = t !== nothing && t0 - Dates.Second(1) <= t <= t1 + Dates.Second(1)
"Wagtail's `Group.objects.get(name = ...)`."
wf_group(name) = get(objects(Juango.Group); name = name)

const WF_SETUP_DONE = true
