# View restrictions on pages and collections, and page aliases (Wagtail's PageViewRestriction, CollectionViewRestriction and Page.alias_of; #412).
using Juango.Migrations

Migration(
    dependencies = [("auth", "0001_initial"), ("cms", "0007_documents")],
    operations = [
        CreateModel("cms_collectionviewrestriction"; model = "CollectionViewRestriction", columns = [
            Column("restriction_type", :string; max_length = 20),
            Column("password", :string; default = "", max_length = 255),
            Column("collection_id", :fk; index = true, references = "cms_collection"),
        ]),
        CreateModel("cms_collectionviewrestriction_groups"; model = "CollectionViewRestriction_groups", columns = [
            Column("collectionviewrestriction_id", :fk; index = true, references = "cms_collectionviewrestriction"),
            Column("group_id", :fk; index = true, references = "auth_group"),
        ], unique_together = [["collectionviewrestriction_id", "group_id"]]),
        CreateModel("cms_pageviewrestriction"; model = "PageViewRestriction", columns = [
            Column("restriction_type", :string; max_length = 20),
            Column("password", :string; default = "", max_length = 255),
            Column("page_id", :fk; index = true, references = "cms_page"),
        ]),
        CreateModel("cms_pageviewrestriction_groups"; model = "PageViewRestriction_groups", columns = [
            Column("pageviewrestriction_id", :fk; index = true, references = "cms_pageviewrestriction"),
            Column("group_id", :fk; index = true, references = "auth_group"),
        ], unique_together = [["pageviewrestriction_id", "group_id"]]),
        AddField("cms_page", Column("alias_of_id", :fk; null = true, index = true, references = "cms_page")),
    ],
)
