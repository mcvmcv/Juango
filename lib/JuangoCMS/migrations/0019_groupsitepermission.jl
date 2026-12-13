# The site permissions in the cms app, as Wagtail's (wagtailcore 0095_groupsitepermission): the settings app's table's
# rows are moved here by its 0002_move_groupsitepermission, when that app is installed.
using Juango.Migrations

Migration(
    dependencies = [("auth", "0001_initial"), ("cms", "0018_userprofile_avatar")],
    operations = [
        CreateModel("cms_groupsitepermission"; model = "GroupSitePermission", columns = [
            Column("group_id", :fk; index = true, references = "auth_group"),
            Column("site_id", :fk; index = true, references = "cms_site"),
            Column("permission_id", :fk; index = true, references = "auth_permission"),
        ], unique_together = [["group_id", "site_id", "permission_id"]]),
    ],
)
