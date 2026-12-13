# The editors' preview data (Wagtail's wagtailadmin FormState): the last valid data of a form a user previewed.
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("contenttypes", "0001_initial"), ("cms", "0015_userprofile")],
    operations = [
        CreateModel("cms_formstate"; model = "FormState", columns = [
            Column("data", :text),
            Column("user_id", :fk; index = true, references = "__user_model__"),
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("object_id", :string; default = "", max_length = 255),
            Column("parent_object_id", :string; default = "", max_length = 255),
            Column("last_updated_at", :datetime),
        ], indexes = [Index(["user_id", "content_type_id", "object_id", "parent_object_id"]; name = "cms_formstate_user_idx")]),
    ],
)
