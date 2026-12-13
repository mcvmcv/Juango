# The reference index (Wagtail's wagtailcore 0078_referenceindex and later changes to it): which objects refer to which,
# for the usage views and counts. `manage.jl rebuild_references_index` fills it for objects that were there before.
using Juango.Migrations

Migration(
    dependencies = [("cms", "0011_locales")],
    operations = [
        CreateModel("cms_referenceindex"; model = "ReferenceIndex", columns = [
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("base_content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("object_id", :string; max_length = 255),
            Column("to_content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("to_object_id", :string; max_length = 255),
            Column("model_path", :string),
            Column("content_path", :string),
            Column("content_path_hash", :uuid),
        ], unique_together = [["base_content_type_id", "object_id", "to_content_type_id", "to_object_id", "content_path_hash"]],
           indexes = [Index(["base_content_type_id", "object_id"]; name = "referenceindex_source_object"),
                      Index(["to_content_type_id", "to_object_id"]; name = "referenceindex_target_object")]),
    ],
)
