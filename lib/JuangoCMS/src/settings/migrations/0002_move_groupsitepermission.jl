# The site permissions moved to the cms app (its 0019_groupsitepermission, Wagtail's wagtailcore table): this app's rows
# are copied there and its table dropped. Reversed, the table is made again with the cms table's rows.
using Juango.Migrations

Migration(
    dependencies = [("cmssettings", "0001_initial"), ("cms", "0019_groupsitepermission")],
    operations = [
        RunSQL(["INSERT INTO cms_groupsitepermission (group_id, site_id, permission_id) " *
                "SELECT group_id, site_id, permission_id FROM cmssettings_groupsitepermission"],
               ["INSERT INTO cmssettings_groupsitepermission (group_id, site_id, permission_id) " *
                "SELECT group_id, site_id, permission_id FROM cms_groupsitepermission"]),
        DeleteModel("cmssettings_groupsitepermission"),
    ],
)
