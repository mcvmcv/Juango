# The text of each search field that isn't a column (a method's), as JSON: a PostgreSQL search narrowed to such a field
# (`fields = [...]`) searches its own text, not the entry's whole body. Entries indexed before it have none until
# they're indexed again (`julia manage.jl update_index`).
using Juango.Migrations

Migration(
    dependencies = [("cmssearch", "0002_text_fields")],
    operations = [
        AddField("cmssearch_indexentry", Column("field_texts", :string; default = "", db_default = "")),
    ],
)
