# The migration state made the model's (Juango #464): the target route and link have no default, only blank = true,
# as Wagtail's Redirect (the rows a migration adds them to get "", as Django's for a blank text field). Only the state
# changes: the columns' SQL is the same.
using Juango.Migrations

Migration(
    dependencies = [("cmsredirects", "0001_initial")],
    operations = [
        AlterField("cmsredirects_redirect", Column("redirect_page_route_path", :string; max_length = 255, blank = true)),
        AlterField("cmsredirects_redirect", Column("redirect_link", :string; max_length = 255, blank = true)),
    ],
)
