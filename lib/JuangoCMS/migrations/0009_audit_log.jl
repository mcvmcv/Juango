# The audit log: pages' and other models' log entries (Wagtail's PageLogEntry and ModelLogEntry). Their users,
# revisions and pages are keys without constraints: entries outlive what they're about.
using Juango.Migrations

Migration(
    dependencies = [("cms", "0008_view_restrictions_and_aliases")],
    operations = [
        CreateModel("cms_modellogentry"; model = "ModelLogEntry", columns = [
            Column("content_type_id", :fk; null = true, index = true, references = "juango_content_type"),
            Column("label", :string),
            Column("action", :string; index = true, max_length = 255),
            Column("data", :json),
            Column("timestamp", :datetime; index = true),
            Column("uuid", :uuid; null = true),
            Column("user_id", :fk; null = true, index = true),
            Column("revision_id", :fk; null = true, index = true),
            Column("content_changed", :bool; default = false, index = true),
            Column("deleted", :bool; default = false),
            Column("object_id", :string; index = true, max_length = 255),
        ], indexes = [Index(["uuid", "action", "timestamp"]; name = "cms_modellogentry_uuid_idx")]),
        CreateModel("cms_pagelogentry"; model = "PageLogEntry", columns = [
            Column("content_type_id", :fk; null = true, index = true, references = "juango_content_type"),
            Column("label", :string),
            Column("action", :string; index = true, max_length = 255),
            Column("data", :json),
            Column("timestamp", :datetime; index = true),
            Column("uuid", :uuid; null = true),
            Column("user_id", :fk; null = true, index = true),
            Column("revision_id", :fk; null = true, index = true),
            Column("content_changed", :bool; default = false, index = true),
            Column("deleted", :bool; default = false),
            Column("page_id", :fk; index = true),
        ], indexes = [Index(["uuid", "action", "timestamp"]; name = "cms_pagelogentry_uuid_idx")]),
    ],
)
