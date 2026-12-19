# The index entries' title and body as plain text (django-modelsearch's 0003_add_text_fields): PostgreSQL's Fuzzy
# queries compare them by trigrams or Levenshtein distance. (The GIN trigram indexes are the `enable_trigram`
# command's.)
using Juango.Migrations
import JuangoCMS

Migration(
    dependencies = [("cmssearch", "0001_initial")],
    operations = [
        AddField("cmssearch_indexentry", Column("title_text", :string; default = "", db_default = "")),
        AddField("cmssearch_indexentry", Column("body_text", :string; default = "", db_default = "")),
        RunJulia(() -> nothing, () -> JuangoCMS.drop_trigram_indexes!()),
    ],
)
