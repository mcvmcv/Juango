# The fields' callable and JSON/UUID defaults in the migration state (Juango #460): only the state changes, no SQL
# (a field's default is the ORM's, never the column's).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0020_apitoken")],
    operations = [
        AlterField("cms_document", Column("collection_id", :fk; default = callable_ref("JuangoCMS.get_root_collection_id"), index = true, references = "cms_collection")),
        AlterField("cms_image", Column("collection_id", :fk; default = callable_ref("JuangoCMS.get_root_collection_id"), index = true, references = "cms_collection")),
        AlterField("cms_modellogentry", Column("data", :json; default = Dict)),
        AlterField("cms_page", Column("translation_key", :uuid; default = Juango.UUIDs.uuid4)),
        AlterField("cms_pagelogentry", Column("data", :json; default = Dict)),
        AlterField("cms_userprofile", Column("dismissibles", :json; default = Dict)),
    ],
)
