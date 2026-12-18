# The index entries' trigrams and words (#447): on SQLite and MySQL a Fuzzy search scores only the entries that share
# enough of them with the query, not every entry. The entries already there get theirs here (`update_index` rebuilds
# them too). PostgreSQL keeps its pg_trgm indexes and leaves the table empty.
using Juango.Migrations
import JuangoCMS

Migration(
    dependencies = [("cmssearch", "0003_field_texts")],
    operations = [
        CreateModel("cmssearch_indexentryterm"; model = "IndexEntryTerm", columns = [
            Column("entry", :bigint),
            Column("ctype", :int),
            Column("term", :string; max_length = 255, db_type = Dict("mysql" => "VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin")),
            Column("word_length", :int; default = 0),
            Column("flags", :int; default = 0),
        ], indexes = [Index(["word_length", "term", "ctype", "flags", "entry"]; name = "cmssearch_term_lookup"), Index(["entry"]; name = "cmssearch_term_entry")]),
        RunJulia(() -> JuangoCMS.rebuild_entry_terms!(), () -> nothing),
    ],
)
