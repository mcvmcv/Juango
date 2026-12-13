# Comments on pages, their replies and the pages' comment subscriptions (Wagtail's wagtailcore 0057/0058's Comment,
# CommentReply and PageSubscription, with 0059-0062's changes).
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("cms", "0013_default_groups")],
    operations = [
        CreateModel("cms_comment"; model = "Comment", columns = [
            Column("page_id", :fk; index = true, references = "cms_page"),
            Column("user_id", :fk; index = true, references = "__user_model__"),
            Column("text", :string),
            Column("contentpath", :string),
            Column("position", :string; default = ""),
            Column("created_at", :datetime),
            Column("updated_at", :datetime),
            Column("revision_created_id", :fk; null = true, index = true, references = "cms_revision"),
            Column("resolved_at", :datetime; null = true),
            Column("resolved_by_id", :fk; null = true, index = true, references = "__user_model__"),
        ]),
        CreateModel("cms_commentreply"; model = "CommentReply", columns = [
            Column("comment_id", :fk; index = true, references = "cms_comment"),
            Column("user_id", :fk; index = true, references = "__user_model__"),
            Column("text", :string),
            Column("created_at", :datetime),
            Column("updated_at", :datetime),
        ]),
        CreateModel("cms_pagesubscription"; model = "PageSubscription", columns = [
            Column("user_id", :fk; index = true, references = "__user_model__"),
            Column("page_id", :fk; index = true, references = "cms_page"),
            Column("comment_notifications", :bool),
        ], unique_together = [["page_id", "user_id"]]),
    ],
)
