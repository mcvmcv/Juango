# Who has an object's editor open (Wagtail's wagtailadmin EditingSession).
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("contenttypes", "0001_initial"), ("cms", "0016_formstate")],
    operations = [
        CreateModel("cms_editingsession"; model = "EditingSession", columns = [
            Column("user_id", :fk; index = true, references = "__user_model__"),
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("object_id", :string; max_length = 255),
            Column("last_seen_at", :datetime),
            Column("is_editing", :bool; default = false),
        ], indexes = [Index(["content_type_id", "object_id"]; name = "cms_editingsession_obj_idx")]),
    ],
)
