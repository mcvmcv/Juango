# The migration state made the models' (Juango #464): FormState's data is a TextField and its object keys have no
# default, as Wagtail's FormState; a profile picture has no default, only blank = true (its rows got "" when it was added,
# as Django's for a blank text field). Only the state changes: the columns' SQL is the same.
using Juango.Migrations

Migration(
    dependencies = [("cms", "0021_callable_defaults")],
    operations = [
        # (:text and :string without a length are the same column: no SQL, nor a remade table on SQLite)
        SeparateDatabaseAndState(database_operations = [], state_operations = [AlterField("cms_formstate", Column("data", :string))]),
        AlterField("cms_formstate", Column("object_id", :string; max_length = 255)),
        AlterField("cms_formstate", Column("parent_object_id", :string; max_length = 255)),
        AlterField("cms_userprofile", Column("avatar", :string; max_length = 100, blank = true)),
    ],
)
