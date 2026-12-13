# The search terms, their daily hits and their promotions (Wagtail's wagtailsearchpromotions Query, QueryDailyHits and
# SearchPromotion).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0001_initial")],
    initial = true,
    operations = [
        CreateModel("cmssearchpromotions_query"; model = "Query", columns = [
            Column("query_string", :string; unique = true, max_length = 255),
        ]),
        CreateModel("cmssearchpromotions_querydailyhits"; model = "QueryDailyHits", columns = [
            Column("query_id", :fk; index = true, references = "cmssearchpromotions_query"),
            Column("date", :date),
            Column("hits", :int; default = 0),
        ], unique_together = [["query_id", "date"]]),
        CreateModel("cmssearchpromotions_searchpromotion"; model = "SearchPromotion", columns = [
            Column("query_id", :fk; index = true, references = "cmssearchpromotions_query"),
            Column("page_id", :fk; null = true, index = true, references = "cms_page"),
            Column("external_link_url", :string; default = "", max_length = 200),
            Column("external_link_text", :string; null = true, max_length = 200),
            Column("description", :string; default = ""),
            Column("sort_order", :int; null = true),
        ]),
    ],
)
