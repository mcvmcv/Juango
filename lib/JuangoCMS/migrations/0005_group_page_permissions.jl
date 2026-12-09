# The groups' page permissions (Wagtail's wagtailcore GroupPagePermission), and the editor's access permission.
using Juango.Migrations

Migration(
    dependencies = [("auth", "0001_initial"), ("cms", "0004_root_collection")],
    operations = [
        CreateModel("cms_grouppagepermission"; model = "GroupPagePermission", columns = [
            Column("group_id", :fk; index = true, references = "auth_group"),
            Column("page_id", :fk; index = true, references = "cms_page"),
            Column("permission_id", :fk; index = true, references = "auth_permission"),
        ], unique_together = [["group_id", "page_id", "permission_id"]]),
    ],
)
