# The search index of the database backends (Wagtail's wagtailsearch IndexEntry, now django-modelsearch's): a row
# per indexed object, with the text of its title, its other search fields and its autocomplete fields. An app of its
# own, "cmssearch" (Wagtail's wagtailsearch), with its table and migrations (search/migrations/).
#
# On PostgreSQL the columns are tsvectors (the lexemes weighted by their fields' boosts); on SQLite they're text,
# searched through an FTS5 table (cmssearch_indexentry_fts) that triggers keep in step; on MySQL text with FULLTEXT
# indexes.

"""
An indexed object's entry in the search index (Wagtail's IndexEntry): its content type and key, its title, body and
autocomplete text (and on PostgreSQL the title and body as plain text too, for `Fuzzy`), and `title_norm` (the average title's length over this one's, which ranks short titles up).
"""
@model struct IndexEntry
    content_type = ForeignKey(Juango.ContentType; on_delete = :CASCADE)
    object_id = CharField(max_length = 50)
    title_norm = FloatField(default = 1.0)
    autocomplete = Juango.SearchVectorField(null = true, blank = true)
    title = Juango.SearchVectorField(null = true, blank = true)
    body = Juango.SearchVectorField(null = true, blank = true)
    # (a DB default too: on SQLite, adding a NOT NULL column without one remakes the table, losing the FTS triggers)
    title_text = TextField(blank = true, default = "", db_default = "")       # (the title and body as plain text: PostgreSQL's Fuzzy searches them)
    body_text = TextField(blank = true, default = "", db_default = "")
    field_texts = TextField(blank = true, default = "", db_default = "")      # (the text of each field that isn't a column, as JSON: fields= on PostgreSQL)
    Meta(table = "cmssearch_indexentry", app_label = "cmssearch", unique_together = [(:content_type, :object_id)],
         verbose_name = "index entry", verbose_name_plural = "index entries")
end
"The model name of the object the entry indexes (Wagtail's `IndexEntry.model`)."
index_entry_model(e::IndexEntry) = get(objects(Juango.ContentType); id = e.content_type_id).model
Juango.tattr(e::IndexEntry, ::Val{:model}) = index_entry_model(e)
Juango.tattr(e::IndexEntry, ::Val{:content_object}) = index_entry_object(e)
Base.show(io::IO, e::IndexEntry) = print(io, index_entry_model(e), ": ", something(index_entry_object(e), e.object_id))

"The object an index entry indexes, or nothing (Wagtail's `IndexEntry.content_object`)."
function index_entry_object(e::IndexEntry)
    T = Juango.model_class(get(objects(Juango.ContentType); id = e.content_type_id))
    T === nothing && return nothing
    for o in objects(T)
        Juango.pk_string(o) == e.object_id && return o
    end
    nothing
end

const INDEX_TABLE = "cmssearch_indexentry"
const INDEX_FTS_TABLE = "cmssearch_indexentry_fts"

"""
A term of an index entry's title or body for `Fuzzy` searches on SQLite and MySQL (#447; no Wagtail counterpart:
PostgreSQL's pg_trgm indexes do this there): a pg_trgm trigram (`word_length` 0) or a word as the Levenshtein
similarity compares it (lowercased, its first 255 characters; `word_length` the word's own length). `flags` says
which text it comes from: a trigram of the title as it is (1) or unaccented (2), of the body (4, 8), a word of either
as it is (16) or unaccented (32). Kept with the entry (database.jl's `write_entry_terms!`), rebuilt by `update_index`. Not a foreign key: the rows go with their entry by hand.
Only the kinds of terms the backends search by are kept (#454: the trigrams, or the words for Levenshtein, or none),
and a marker row per kind (`entry` 0, the kind's name as its `term`, `word_length` -1) says the table holds it whole
(-2 while a rebuild that will mark it runs, #462).
"""
@model struct IndexEntryTerm
    entry = BigIntegerField()
    ctype = IntegerField()
    term = CharField(max_length = 255, db_type = Dict("mysql" => "VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin"))
    word_length = IntegerField(default = 0)
    flags = IntegerField(default = 0)
    Meta(table = "cmssearch_indexentryterm", app_label = "cmssearch", verbose_name = "index entry term",
         verbose_name_plural = "index entry terms",
         # (a search's lookups, of trigrams or of words by their length, read the index alone)
         indexes = [Index(fields = ["word_length", "term", "ctype", "flags", "entry"], name = "cmssearch_term_lookup"),
                    Index(fields = ["entry"], name = "cmssearch_term_entry")])
end
const INDEX_TERM_TABLE = "cmssearch_indexentryterm"

"""
Index entries deleted, or whose text changed, since MySQL's FULLTEXT indexes were last rebuilt (#472; no Wagtail
counterpart): InnoDB's relevance still counts them, so `update_index` rebuilds the indexes (`OPTIMIZE TABLE`, which
blocks writes to the table meanwhile) only when they're many (database.jl's `fulltext_changes`). A row per write that
changed some (`entries` of them), taken out by the optimizing; none on other databases.
"""
@model struct IndexEntryChange
    entries = IntegerField(default = 1)
    Meta(table = "cmssearch_indexentrychange", app_label = "cmssearch", verbose_name = "index entry change",
         verbose_name_plural = "index entry changes")
end
const INDEX_CHANGE_TABLE = "cmssearch_indexentrychange"

"The vendor's part of the index (the migration's): SQLite's FTS5 table and its triggers, MySQL's FULLTEXT indexes, PostgreSQL's GIN indexes."
function create_vendor_index!()
    b = Juango.backend()
    if b isa Juango.SQLiteBackend
        Juango.execute("CREATE VIRTUAL TABLE $INDEX_FTS_TABLE USING fts5(autocomplete, body, title)")
        Juango.execute("""CREATE TRIGGER cmssearch_indexentry_ai AFTER INSERT ON $INDEX_TABLE BEGIN
            INSERT INTO $INDEX_FTS_TABLE(rowid, autocomplete, body, title) VALUES (new.id, new.autocomplete, new.body, new.title); END""")
        Juango.execute("""CREATE TRIGGER cmssearch_indexentry_ad AFTER DELETE ON $INDEX_TABLE BEGIN
            DELETE FROM $INDEX_FTS_TABLE WHERE rowid = old.id; END""")
        Juango.execute("""CREATE TRIGGER cmssearch_indexentry_au AFTER UPDATE ON $INDEX_TABLE BEGIN
            DELETE FROM $INDEX_FTS_TABLE WHERE rowid = old.id;
            INSERT INTO $INDEX_FTS_TABLE(rowid, autocomplete, body, title) VALUES (new.id, new.autocomplete, new.body, new.title); END""")
    elseif b isa Juango.MySQLBackend
        for (name, cols) in (("title", "title"), ("body", "body"), ("title_body", "title, body"), ("autocomplete", "autocomplete"))
            Juango.execute("CREATE FULLTEXT INDEX cmssearch_indexentry_ft_$name ON $INDEX_TABLE ($cols)")
        end
    elseif b isa Juango.PostgresBackend
        for col in ("title", "body", "autocomplete")
            Juango.execute("CREATE INDEX cmssearch_indexentry_$(col)_gin ON $INDEX_TABLE USING GIN ($col)")
        end
    end
    nothing
end
"Undo `create_vendor_index!` (the migration's reverse: the table's own indexes and triggers go with the table)."
function drop_vendor_index!()
    Juango.backend() isa Juango.SQLiteBackend && Juango.execute("DROP TABLE IF EXISTS $INDEX_FTS_TABLE")
    nothing
end
