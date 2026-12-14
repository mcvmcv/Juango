# The v3 API's bearer tokens (Wagtail's wagtailapi APIToken): a digest of each token, never the token itself.
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("cms", "0019_groupsitepermission")],
    operations = [
        CreateModel("cms_apitoken"; model = "APIToken", columns = [
            Column("user_id", :fk; index = true, references = "__user_model__"),
            Column("name", :string; max_length = 255),
            Column("key_hash", :string; unique = true, max_length = 64),
            Column("prefix", :string; max_length = 16),
            Column("created", :datetime),
            Column("revoked_at", :datetime; null = true),
            Column("last_used_at", :datetime; null = true),
        ]),
    ],
)
