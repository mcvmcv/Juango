# The groups' permissions at collections (Wagtail's wagtailcore GroupCollectionPermission): the image library's
# permissions, given at a collection for it and the ones below.
using Juango.Migrations

Migration(
    dependencies = [("auth", "0001_initial"), ("cms", "0005_group_page_permissions")],
    operations = [
        CreateModel("cms_groupcollectionpermission"; model = "GroupCollectionPermission", columns = [
            Column("group_id", :fk; index = true, references = "auth_group"),
            Column("collection_id", :fk; index = true, references = "cms_collection"),
            Column("permission_id", :fk; index = true, references = "auth_permission"),
        ], unique_together = [["group_id", "collection_id", "permission_id"]]),
    ],
)
