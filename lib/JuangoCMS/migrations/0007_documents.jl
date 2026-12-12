# The document library (Wagtail's wagtaildocs Document).
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("cms", "0006_group_collection_permissions")],
    operations = [
        CreateModel("cms_document"; model = "Document", columns = [
            Column("title", :string; max_length = 255),
            Column("file", :string; max_length = 100),
            Column("created_at", :datetime),
            Column("uploaded_by_user_id", :fk; null = true, index = true, references = "__user_model__"),
            Column("collection_id", :fk; index = true, references = "cms_collection"),
            Column("file_size", :posbigint; null = true),
            Column("file_hash", :string; default = "", max_length = 40),
        ]),
    ],
)
