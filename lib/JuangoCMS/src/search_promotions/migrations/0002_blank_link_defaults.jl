# The migration state made the model's (Juango #464): a promotion's external link URL and description have no default,
# only blank = true, as Wagtail's SearchPromotion. Only the state changes: the columns' SQL is the same.
using Juango.Migrations

Migration(
    dependencies = [("cmssearchpromotions", "0001_initial")],
    operations = [
        AlterField("cmssearchpromotions_searchpromotion", Column("external_link_url", :string; max_length = 200, blank = true)),
        AlterField("cmssearchpromotions_searchpromotion", Column("description", :string; blank = true)),
    ],
)
