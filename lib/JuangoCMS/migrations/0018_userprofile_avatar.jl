# Users' profile pictures (Wagtail's UserProfile.avatar, its 0011_userprofile_avatar migration).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0017_editingsession")],
    operations = [
        AddField("cms_userprofile", Column("avatar", :string; default = "", max_length = 100)),
    ],
)
