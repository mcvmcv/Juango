# Users' profiles (Wagtail's wagtailusers UserProfile, with its later fields: the time zone, the avatar left out, the
# dismissibles, the theme, density, contrast and keyboard shortcuts).
using Juango.Migrations

Migration(
    dependencies = [("__user_model__", "__first__"), ("cms", "0014_comments")],
    operations = [
        CreateModel("cms_userprofile"; model = "UserProfile", columns = [
            Column("user_id", :fk; unique = true, references = "__user_model__"),
            Column("submitted_notifications", :bool; default = true),
            Column("approved_notifications", :bool; default = true),
            Column("rejected_notifications", :bool; default = true),
            Column("updated_comments_notifications", :bool; default = true),
            Column("preferred_language", :string; default = "", max_length = 10),
            Column("current_time_zone", :string; default = "", max_length = 40),
            Column("dismissibles", :json),
            Column("theme", :string; default = "system", max_length = 40),
            Column("contrast", :string; default = "system", max_length = 40),
            Column("density", :string; default = "default", max_length = 40),
            Column("keyboard_shortcuts", :bool; default = true),
        ]),
    ],
)
