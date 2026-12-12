# The redirects (Wagtail's wagtailredirects Redirect).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0001_initial")],
    operations = [
        CreateModel("cmsredirects_redirect"; model = "Redirect", columns = [
            Column("old_path", :string; index = true, max_length = 255),
            Column("site_id", :fk; null = true, index = true, references = "cms_site"),
            Column("is_permanent", :bool; default = true),
            Column("redirect_page_id", :fk; null = true, index = true, references = "cms_page"),
            Column("redirect_page_route_path", :string; default = "", max_length = 255),
            Column("redirect_link", :string; default = "", max_length = 255),
            Column("automatically_created", :bool; default = false),
            Column("created_at", :datetime; null = true),
        ], unique_together = [["old_path", "site_id"]]),
    ],
)
