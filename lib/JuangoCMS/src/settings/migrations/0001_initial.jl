# The site permissions (Wagtail's GroupSitePermission, wagtailcore 0095_groupsitepermission).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0001_initial")],
    operations = [
        CreateModel("cmssettings_groupsitepermission"; model = "GroupSitePermission", columns = [
            Column("group_id", :fk; index = true, references = "auth_group"),
            Column("site_id", :fk; index = true, references = "cms_site"),
            Column("permission_id", :fk; index = true, references = "auth_permission"),
        ], unique_together = [["group_id", "site_id", "permission_id"]]),
    ],
)
