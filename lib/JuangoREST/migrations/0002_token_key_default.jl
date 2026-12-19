# The token key's callable default in the migration state (Juango #460): only the state changes, no SQL (a
# field's default is the ORM's, never the column's).
using Juango.Migrations

Migration(
    dependencies = [("authtoken", "0001_initial")],
    operations = [
        AlterField("juango_authtoken_token", Column("key", :string; default = callable_ref("JuangoREST.generate_token_key"), unique = true, max_length = 40)),
    ],
)
