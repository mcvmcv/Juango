# The search index (Wagtail's wagtailsearch IndexEntry), and the vendor's full-text index of it.
using Juango.Migrations
import JuangoCMS

Migration(
    dependencies = [("contenttypes", "0001_initial")],
    initial = true,
    operations = [
        CreateModel("cmssearch_indexentry"; model = "IndexEntry", columns = [
            Column("content_type_id", :fk; index = true, references = "juango_content_type"),
            Column("object_id", :string; max_length = 50),
            Column("title_norm", :float; default = 1.0),
            Column("autocomplete", :tsvector; null = true),
            Column("title", :tsvector; null = true),
            Column("body", :tsvector; null = true),
        ], unique_together = [["content_type_id", "object_id"]]),
        RunJulia(() -> JuangoCMS.create_vendor_index!(), () -> JuangoCMS.drop_vendor_index!()),
    ],
)
