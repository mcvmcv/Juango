# Moderation workflows (Wagtail's 0047_add_workflow_models ... 0083_workflowcontenttype): workflows, their tasks (CMSTask,
# polymorphic, and GroupApprovalTask), their pages and content types, workflow states and task states. Then the default
# workflow (Wagtail's 0048_add_default_workflows, with the "Moderators" group of 0002_initial_data when it's missing): a
# "Moderators approval" workflow of one "Moderators approval" group approval task for Moderators, on the root page.
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("auth", "0001_initial"), ("cms", "0009_audit_log"), ("contenttypes", "0001_initial")],
    operations = [
        CreateModel("cms_task"; model = "CMSTask", columns = [
            Column("name", :string; max_length = 255),
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("active", :bool; default = true),
        ]),
        CreateModel("cms_groupapprovaltask"; model = "GroupApprovalTask", columns = [
        ], parent = "cms_task"),
        CreateModel("cms_groupapprovaltask_groups"; model = "GroupApprovalTask_groups", columns = [
            Column("groupapprovaltask_id", :fk; index = true, references = "cms_groupapprovaltask"),
            Column("group_id", :fk; index = true, references = "auth_group"),
        ], unique_together = [["groupapprovaltask_id", "group_id"]]),
        CreateModel("cms_workflow"; model = "Workflow", columns = [
            Column("name", :string; max_length = 255),
            Column("active", :bool; default = true),
        ]),
        CreateModel("cms_workflowstate"; model = "WorkflowState", columns = [
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("base_content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("object_id", :string; max_length = 255),
            Column("workflow_id", :fk; index = true, references = "cms_workflow"),
            Column("status", :string; default = "in_progress", max_length = 50),
            Column("created_at", :datetime),
            Column("requested_by_id", :fk; null = true, index = true, references = "__user_model__"),
        ], indexes = [Index(["base_content_type_id", "object_id"]; name = "workflowstate_base_ct_id_idx"), Index(["content_type_id", "object_id"]; name = "workflowstate_ct_id_idx")], constraints = [
            ConstraintSpec(:unique, "unique_in_progress_workflow"; columns = ["base_content_type_id", "object_id"], condition = Q(:AND, Any[:status__in => Any["in_progress", "needs_changes"]], false)),
        ]),
        CreateModel("cms_taskstate"; model = "TaskState", columns = [
            Column("workflow_state_id", :fk; index = true, references = "cms_workflowstate"),
            Column("revision_id", :fk; index = true, references = "cms_revision"),
            Column("task_id", :fk; index = true, references = "cms_task"),
            Column("status", :string; default = "in_progress", max_length = 50),
            Column("started_at", :datetime),
            Column("finished_at", :datetime; null = true),
            Column("finished_by_id", :fk; null = true, index = true, references = "__user_model__"),
            Column("comment", :string; default = ""),
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
        ]),
        # (added once cms_taskstate exists, as Wagtail's: the two tables point at each other, so the reversal drops
        # this column before either table)
        AddField("cms_workflowstate", Column("current_task_state_id", :fk; null = true, unique = true, references = "cms_taskstate")),
        CreateModel("cms_workflowcontenttype"; model = "WorkflowContentType", columns = [
            Column("content_type_id", :fk; unique = true, references = "juango_content_type"),
            Column("workflow_id", :fk; index = true, references = "cms_workflow"),
        ], pk = :composite, pk_columns = ["content_type_id"]),
        CreateModel("cms_workflowpage"; model = "WorkflowPage", columns = [
            Column("page_id", :fk; unique = true, references = "cms_page"),
            Column("workflow_id", :fk; index = true, references = "cms_workflow"),
        ], pk = :composite, pk_columns = ["page_id"]),
        CreateModel("cms_workflowtask"; model = "WorkflowTask", columns = [
            Column("sort_order", :int; null = true),
            Column("workflow_id", :fk; index = true, references = "cms_workflow"),
            Column("task_id", :fk; index = true, references = "cms_task"),
        ], unique_together = [["workflow_id", "task_id"]]),
        RunJulia(apps -> begin
                     CT = get_model(apps, "contenttypes", "ContentType")
                     G = get_model(apps, "auth", "Group")
                     T = get_model(apps, "cms", "CMSTask")
                     GATG = get_model(apps, "cms", "GroupApprovalTask_groups")
                     W = get_model(apps, "cms", "Workflow")
                     WT = get_model(apps, "cms", "WorkflowTask")
                     P = get_model(apps, "cms", "Page")
                     cts = collect(filter(CT; app_label = "cms", model = "groupapprovaltask"))
                     ct = isempty(cts) ? create(CT; app_label = "cms", model = "groupapprovaltask") : cts[1]
                     gs = collect(filter(G; name = "Moderators"))
                     moderators = isempty(gs) ? create(G; name = "Moderators") : gs[1]
                     task = create(T; name = "Moderators approval", content_type_id = ct.id, active = true)
                     # (rows without an id of their own, which historical models don't insert: the child row shares
                     # its parent's key, a WorkflowPage's key is its page)
                     q = Juango.qname
                     Juango.execute_changes("INSERT INTO " * q("cms_groupapprovaltask") * " (" * q("id") * ") VALUES (?)", Any[task.id])
                     create(GATG; groupapprovaltask_id = task.id, group_id = moderators.id)
                     wf = create(W; name = "Moderators approval", active = true)
                     create(WT; workflow_id = wf.id, task_id = task.id, sort_order = 0)
                     roots = collect(filter(P; depth = 1))
                     isempty(roots) || Juango.execute_changes("INSERT INTO " * q("cms_workflowpage") * " (" * q("page_id") * ", " * q("workflow_id") *
                                                              ") VALUES (?, ?)", Any[roots[1].id, wf.id])
                 end,
                 apps -> begin
                     # (the tables go with the reversal of the operations above; the group stays, as Wagtail's)
                     nothing
                 end),
    ],
)
