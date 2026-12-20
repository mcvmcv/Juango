# The embeds (Wagtail's wagtailembeds Embed).
using Juango.Migrations

Migration(
    operations = [
        CreateModel("cmsembeds_embed"; model = "Embed", columns = [
            Column("url", :text),
            Column("max_width", :smallint; null = true),
            Column("hash", :string; unique = true, max_length = 32),
            Column("type", :string; max_length = 10),
            Column("html", :text),
            Column("title", :text),
            Column("author_name", :text),
            Column("provider_name", :text),
            Column("thumbnail_url", :text),
            Column("width", :int; null = true),
            Column("height", :int; null = true),
            Column("last_updated", :datetime),
            Column("cache_until", :datetime; null = true, index = true),
        ]),
    ],
)
