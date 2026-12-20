# The database backends with an index (Wagtail's backends.database.sqlite, .postgres and .mysql, now
# django-modelsearch's): the "cmssearch" app's IndexEntry rows, kept up to date as indexed objects are saved and
# deleted, and searched with the database's own full-text search.
#
#   - SQLite: FTS5 (an fts5 table over the entries, triggers keep it in step), ranked by bm25. No stemming.
#   - PostgreSQL: tsvectors weighted by the fields' boosts (A to D), tsqueries, ranked by ts_rank (the title's times
#     its title_norm). `SEARCH_CONFIG` names the text search configuration (else the database's default);
#     autocomplete uses "simple". `Fuzzy` queries compare the title and body as plain text by pg_trgm's word similarity
#     (or, with `FUZZY_ALGORITHM = "levenshtein"`, fuzzystrmatch's Levenshtein distance per word), over
#     `FUZZY_SIMILARITY_THRESHOLD` (0.3), titles starting with the query boosted by `FUZZY_PREFIX_BOOST` (0):
#     `julia manage.jl enable_trigram` (and `enable_fuzzystrmatch`, `enable_unaccent`) installs the extensions.
#   - MySQL: FULLTEXT indexes searched IN BOOLEAN MODE, ranked by MATCH's relevance. InnoDB's full-text indexes see only
#     committed rows, and leave out stopwords and words shorter than innodb_ft_min_token_size (3).
#   - `Fuzzy` on SQLite and MySQL: the same similarities (pg_trgm's word similarity, or the word Levenshtein one),
#     the same settings, computed in Julia over the entries of the model's types that share enough trigrams or
#     words with the query (the IndexEntryTerm side table; see fuzzy_entry_ranks and fuzzy_candidate_rows), the
#     matches' ranks given to the query in a temporary table (with_fuzzy_ranks).
#
# A search is a filter on the queryset searched (its key among the entries of its model and its multi-table children
# that match), and its relevance an annotation the results are ordered by. `fields` narrows it to those fields: on
# PostgreSQL the fields' own text is searched (Wagtail's; a method's as the entry keeps it, `field_texts`), on SQLite and
# MySQL the index's matches whose fields have the words (`icontains` when the fields are all columns, else the fields'
# text, methods' too, read from the matches).

"The database backends that keep an index (the `cmssearch` app's IndexEntry)."
abstract type IndexedSearchBackend <: SearchBackend end

"SQLite's full-text search (FTS5) over the index (Wagtail's `backends.database.sqlite`)."
struct SQLiteSearchBackend <: IndexedSearchBackend
    params::Dict{String,Any}
end
"PostgreSQL's full-text search over the index (Wagtail's `backends.database.postgres`)."
struct PostgresSearchBackend <: IndexedSearchBackend
    params::Dict{String,Any}
end
"MySQL's FULLTEXT search over the index (Wagtail's `backends.database.mysql`)."
struct MySQLSearchBackend <: IndexedSearchBackend
    params::Dict{String,Any}
end
SQLiteSearchBackend() = SQLiteSearchBackend(Dict{String,Any}())
PostgresSearchBackend() = PostgresSearchBackend(Dict{String,Any}())
MySQLSearchBackend() = MySQLSearchBackend(Dict{String,Any}())

"""
The update_index rebuilder of a database index: stale entries out first (and the fuzzy side table emptied: the entries
indexed again get their terms as they go), every title_norm refreshed last, and the terms of the entries that weren't
indexed again (an object `get_indexed_objects` leaves out) filled in from their text, which makes the side table whole.
Outside a transaction the side table's lookup index is dropped while it fills, and made again at the end, or when the
rebuild fails (`abort_rebuild!`; #467).
"""
struct IndexRebuilder
    index::Any
end
rebuilder(b::IndexedSearchBackend, idx) = IndexRebuilder(idx)
atomic_rebuild(b::IndexedSearchBackend) = get(b.params, "ATOMIC_REBUILD", false) === true
function start_rebuild!(r::IndexRebuilder)
    b = r.index.backend
    if fuzzy_terms_ready(b)
        # (MySQL deletes row by row: outside a transaction, TRUNCATE, which would commit one, empties it at once)
        Juango.execute((b isa MySQLSearchBackend && !Juango.in_atomic() ? "TRUNCATE TABLE " : "DELETE FROM ") * Juango.qname(INDEX_TERM_TABLE))
        kinds = fuzzy_kept_kinds(b)
        begin_entry_terms_rebuild!(kinds)
        # (the rows go in faster without the lookup index, made again at the end from them all at once: until then no search
        # reads the table, its markers pending; the entry index stays, for the writes of other processes meanwhile)
        isempty(kinds) || term_index_ddl_ok() && drop_term_lookup_index!()
    end
    delete_stale_entries!(b)
    r.index
end
function finish_rebuild!(r::IndexRebuilder)
    b = r.index.backend
    refresh_title_norms!(b; full = true)
    # (and the lookup index made again: rebuild_entry_terms!)
    fuzzy_terms_ready(b) && rebuild_entry_terms!(fuzzy_kept_kinds(b); only_missing = true, begun = true)
    nothing
end
"A failed rebuild: the side table's lookup index made again, if it dropped it."
function abort_rebuild!(r::IndexRebuilder)
    b = r.index.backend
    fuzzy_terms_ready(b) && term_index_ddl_ok() && ensure_term_lookup_index!()
    nothing
end

pg_config(b::PostgresSearchBackend) = get(b.params, "SEARCH_CONFIG", nothing)
"`to_tsvector`'s / `to_tsquery`'s config argument (`'english', `), or none: the database's default."
pg_config_arg(b::PostgresSearchBackend, autocomplete::Bool = false) =
    autocomplete ? "'simple'::regconfig, " : (c = pg_config(b); c === nothing ? "" : "'" * replace(string(c), "'" => "''") * "'::regconfig, ")

# --- the weights of boosts (PostgreSQL) ---------------------------------------------------------------------------

const SEARCH_WEIGHTS = "ABCD"

"The boosts of every indexed model's search fields."
function get_boosts()
    boosts = Set{Float64}()
    for T in get_indexed_models()
        collect_boosts!(boosts, get_search_fields(T))
    end
    boosts
end
function collect_boosts!(boosts, defs)
    for d in defs
        d isa SearchField && d.boost !== nothing && push!(boosts, d.boost)
        d isa RelatedFields && collect_boosts!(boosts, d.fields)
    end
    boosts
end

"""
    determine_boosts_weights(boosts = get_boosts()) -> [(boost, weight letter), ...]

The boost at and over which a field's text gets each of PostgreSQL's weights, A to D (Wagtail's).
"""
function determine_boosts_weights(boosts = ())
    isempty(boosts) && (boosts = get_boosts())
    isempty(boosts) && return Tuple{Float64,Char}[(1.0, 'A'), (0.4, 'B'), (0.2, 'C'), (0.1, 'D')]
    bs = sort!(Float64[b for b in boosts]; rev = true)
    min_boost = bs[end]
    if length(bs) <= 4
        return Tuple{Float64,Char}[(i <= length(bs) ? bs[i] : min(min_boost, 0.0), SEARCH_WEIGHTS[i]) for i in 1:4]
    end
    step = (bs[1] - min_boost) / 3
    Tuple{Float64,Char}[(bs[1] - (i - 1) * step, SEARCH_WEIGHTS[i]) for i in 1:4]
end

const BOOSTS_WEIGHTS = Tuple{Float64,Char}[]
const WEIGHTS_VALUES = Float64[]
push!(Juango.SETTINGS_CHANGED_HOOKS, () -> (empty!(BOOSTS_WEIGHTS); empty!(WEIGHTS_VALUES)))

"Fill `BOOSTS_WEIGHTS` and `WEIGHTS_VALUES` (the ts_rank weights of D, C, B and A), once."
function set_weights!()
    isempty(BOOSTS_WEIGHTS) || return nothing
    append!(BOOSTS_WEIGHTS, determine_boosts_weights())
    ws = Float64[w for (w, _) in BOOSTS_WEIGHTS]
    m = minimum(ws)
    if m <= 0
        m == 0 && (m = -0.1)
        ws = ws .- m
    end
    mx = maximum(ws)
    append!(WEIGHTS_VALUES, [w / mx for w in reverse(ws)])
    nothing
end
"The weight letter of a boost (D for none)."
function get_weight(boost)
    set_weights!()
    boost === nothing && return SEARCH_WEIGHTS[end]
    w = 'D'
    for (max_boost, weight) in BOOSTS_WEIGHTS
        w = weight
        boost >= max_boost && return weight
    end
    w
end
get_sql_weights() = (set_weights!(); "{" * join(WEIGHTS_VALUES, ",") * "}")

# --- writing the index --------------------------------------------------------------------------------------------

needs_index_table() = Juango.table_exists(Juango.backend(), INDEX_TABLE)

"The SQL and parameters of one entry's title, body or autocomplete value."
function entry_value_sql(b::IndexedSearchBackend, parts::Vector{Tuple{String,Any}}, autocomplete::Bool)
    texts = [(strip(t), boost) for (t, boost) in parts if !isempty(strip(t))]
    if b isa PostgresSearchBackend
        isempty(texts) && return "''::tsvector", Any[]
        cfg = pg_config_arg(b, autocomplete)
        sqls = String[]
        for (_, boost) in texts
            push!(sqls, autocomplete ? "to_tsvector($cfg?)" : "setweight(to_tsvector($cfg?), '$(get_weight(boost))')")
        end
        return "(" * join(sqls, " || ") * ")", Any[String(t) for (t, _) in texts]
    end
    "?", Any[join((t for (t, _) in texts), " ")]
end

"An entry's title or body as plain text (django-modelsearch's `title_text` and `body_text`)."
entry_plain_text(parts) = join((strip(t) for (t, _) in parts if !isempty(strip(t))), " ")

function entry_parts(vals, part::Symbol)
    out = Tuple{String,Any}[]
    for (d, v) in vals
        keep = part === :title ? d isa SearchField && d.field_name == "title" :
               part === :body ? d isa SearchField && d.field_name != "title" : d isa AutocompleteField
        keep && push!(out, (v, d isa SearchField ? d.boost : nothing))
    end
    out
end

"""
The text of each of an object's own search fields that isn't a column (a method's, a property's, a relation's), as JSON
(`""` for none): what a PostgreSQL search narrowed to such a field (`fields = [...]`) searches.
"""
function entry_field_texts(@nospecialize(obj))
    T = typeof(obj)
    d = Dict{String,String}()
    for f in get_search_fields(T)
        f isa Union{SearchField,AutocompleteField} || continue
        haskey(d, f.field_name) && continue
        r = search_relation(T, f.field_name)
        (r !== nothing && r[1] === :field) && continue
        t = String(strip(prepare_search_value(field_value(f, obj))))
        isempty(t) || (d[f.field_name] = t)
    end
    isempty(d) ? "" : Juango.JSON.json(d)
end

function index_add_items!(b::IndexedSearchBackend, @nospecialize(T), objs)
    isempty(objs) && return nothing
    isempty(get_search_fields(T)) && return nothing
    ct = Juango.get_for_model(T).id
    t = Juango.qname(INDEX_TABLE)
    ids = String[]
    table = fuzzy_terms_ready(b)
    kinds = table ? fuzzy_kept_kinds(b) : String[]
    upserts = Tuple{String,Vector{Any}}[]
    for obj in objs
        vals = index_values(obj)
        id = Juango.pk_string(obj)
        push!(ids, id)
        tsql, tps = entry_value_sql(b, entry_parts(vals, :title), false)
        bsql, bps = entry_value_sql(b, entry_parts(vals, :body), false)
        asql, aps = entry_value_sql(b, entry_parts(vals, :autocomplete), true)
        if b isa PostgresSearchBackend          # (and the plain text Fuzzy compares)
            Juango.execute("INSERT INTO $t (content_type_id, object_id, title_norm, title, body, autocomplete, title_text, body_text, field_texts) VALUES (?, ?, 1.0, $tsql, $bsql, $asql, ?, ?, ?)" *
                           " ON CONFLICT (content_type_id, object_id) DO UPDATE SET title = excluded.title, body = excluded.body, autocomplete = excluded.autocomplete," *
                           " title_text = excluded.title_text, body_text = excluded.body_text, field_texts = excluded.field_texts",
                           Any[ct, id, tps..., bps..., aps..., entry_plain_text(entry_parts(vals, :title)), entry_plain_text(entry_parts(vals, :body)),
                               entry_field_texts(obj)])
            continue
        end
        conflict = b isa MySQLSearchBackend ?
            " ON DUPLICATE KEY UPDATE title = VALUES(title), body = VALUES(body), autocomplete = VALUES(autocomplete)" :
            " ON CONFLICT (content_type_id, object_id) DO UPDATE SET title = excluded.title, body = excluded.body, autocomplete = excluded.autocomplete"
        # (the plain-text columns only PostgreSQL's Fuzzy reads: empty here, as their field defaults; the columns have no DB default)
        push!(upserts, ("INSERT INTO $t (content_type_id, object_id, title_norm, title, body, autocomplete, title_text, body_text, field_texts) VALUES (?, ?, 1.0, $tsql, $bsql, $asql, '', '', '')" * conflict,
                        Any[ct, id, tps..., bps..., aps...]))
    end
    if !isempty(kinds)
        # (the entries and their fuzzy terms together: the trigrams or words of the title and body as stored)
        Juango.atomic() do
            run_entry_upserts!(b, upserts)
            for part in Iterators.partition(ids, 1000)
                write_entry_terms!(Juango.execute("SELECT id, content_type_id, title, body FROM $t WHERE content_type_id = ? AND object_id IN (" *
                                                  join(fill("?", length(part)), ", ") * ")", Any[ct, part...]), kinds)
            end
        end
    else
        run_entry_upserts!(b, upserts)
        # (no backend keeps the side table's terms: they no longer follow the entries)
        table && set_fuzzy_terms_complete!(String[])
    end
    refresh_title_norms!(b; ct = ct, ids = ids)
    nothing
end

"""
Run the index entries' upserts (`(sql, params)`). On MySQL (`params` the content type, the object id, the title, body
and autocomplete text) not as upserts: an INSERT ... ON DUPLICATE KEY UPDATE that finds the row takes one off InnoDB's
estimate of the table's rows, which its full-text relevance divides by (MariaDB 11.8: an `update_index` of every entry
left it at 0, the relevances 0 or infinite, until OPTIMIZE TABLE or ANALYZE TABLE counted them again, #472). The
entries there are read, 500 at a time: the new ones inserted, those whose text differs updated (noted,
`note_fulltext_changes!`), the others left alone; if another process inserted one meanwhile, the part's as upserts.
"""
function run_entry_upserts!(b::IndexedSearchBackend, upserts)
    if !(b isa MySQLSearchBackend && Juango.backend() isa Juango.MySQLBackend)
        foreach(((sql, ps),) -> Juango.execute(sql, ps), upserts)
        return nothing
    end
    t = Juango.qname(INDEX_TABLE)
    changed = 0
    for part in Iterators.partition(upserts, 500)
        ct = part[1][2][1]
        have = Dict{String,Vector{Any}}()
        for r in Juango.execute("SELECT object_id, title, body, autocomplete FROM $t WHERE content_type_id = ? AND object_id IN (" *
                                join(fill("?", length(part)), ", ") * ")", Any[ct, (ps[2] for (_, ps) in part)...])
            have[String(r[:object_id])] = Any[r[:title], r[:body], r[:autocomplete]]
        end
        new = Any[]
        for (_, ps) in part
            old = get(have, ps[2], nothing)
            if old === nothing
                push!(new, ps)
            elseif !all(i -> old[i] isa AbstractString && String(old[i]) == ps[2 + i], 1:3)
                Juango.execute("UPDATE $t SET title = ?, body = ?, autocomplete = ? WHERE content_type_id = ? AND object_id = ?",
                               Any[ps[3], ps[4], ps[5], ps[1], ps[2]])
                changed += 1
            end
        end
        isempty(new) && continue
        try
            Juango.execute("INSERT INTO $t (content_type_id, object_id, title_norm, title, body, autocomplete, title_text, body_text, field_texts) VALUES " *
                           join(fill("(?, ?, 1.0, ?, ?, ?, '', '', '')", length(new)), ", "), Any[x for ps in new for x in ps])
        catch e
            e isa Juango.IntegrityError || rethrow()
            # (the statement undone: one by one, as upserts, which report 2 for a row they changed)
            for (sql, ps) in part
                ps in new && Juango.execute_changes(sql, ps) == 2 && (changed += 1)
            end
        end
    end
    note_fulltext_changes!(b, changed)
    nothing
end

title_length_sql(b::IndexedSearchBackend) = b isa PostgresSearchBackend ? "length(title)" : b isa MySQLSearchBackend ? "CHAR_LENGTH(title)" : "length(title)"

"""
Set the entries' `title_norm` to the average title's length over theirs (Wagtail's `_refresh_title_norms`): of all the
entries (`full`), or of these objects'.
"""
function refresh_title_norms!(b::IndexedSearchBackend; full::Bool = false, ct = nothing, ids = String[])
    t = Juango.qname(INDEX_TABLE)
    len = title_length_sql(b)
    rows = Juango.execute("SELECT AVG($len) AS lavg FROM $t WHERE title IS NOT NULL AND $len > 0")
    lavg = isempty(rows) ? nothing : rows[1][:lavg]
    (lavg === nothing || lavg === missing) && return nothing
    lavg = Float64(lavg)
    where = full ? "" : " AND content_type_id = ? AND object_id IN (" * join(fill("?", length(ids)), ", ") * ")"
    full || !isempty(ids) || return nothing
    # (the average as a literal: a parameter divided by an integer is an integer to PostgreSQL)
    Juango.execute("UPDATE $t SET title_norm = $(repr(lavg)) / $len WHERE title IS NOT NULL AND $len > 0" * where,
                   full ? Any[] : Any[ct, ids...])
    nothing
end

function index_delete_item!(b::IndexedSearchBackend, @nospecialize(obj))
    ct = Juango.get_for_model(typeof(obj)).id
    fuzzy_terms_ready(b) &&
        Juango.execute("DELETE FROM $(Juango.qname(INDEX_TERM_TABLE)) WHERE entry IN (SELECT id FROM $(Juango.qname(INDEX_TABLE)) WHERE content_type_id = ? AND object_id = ?)",
                       Any[ct, Juango.pk_string(obj)])
    note_fulltext_changes!(b, Juango.execute_changes("DELETE FROM $(Juango.qname(INDEX_TABLE)) WHERE content_type_id = ? AND object_id = ?",
                                                     Any[ct, Juango.pk_string(obj)]))
    nothing
end
function index_reset!(b::IndexedSearchBackend)
    # (no entries, no terms: the side table stays complete for the kinds it was)
    fuzzy_terms_ready(b) && Juango.execute("DELETE FROM $(Juango.qname(INDEX_TERM_TABLE)) WHERE entry <> 0")
    note_fulltext_changes!(b, Juango.execute_changes("DELETE FROM $(Juango.qname(INDEX_TABLE))"))
    nothing
end

# --- MySQL: the FULLTEXT indexes rebuilt when the entries deleted or changed since are many (#467, #472) -------------
#
# (InnoDB's relevance counts in the documents deleted since the full-text index was last rebuilt, and an update of an
# indexed column deletes one and adds another. OPTIMIZE TABLE rebuilds the index, but as a copy of the table, which
# blocks writes to it meanwhile (ALTER TABLE ... LOCK=NONE isn't supported with FULLTEXT indexes, and the server's
# innodb_optimize_fulltext_only is global). The writes here note how many entries they deleted or changed
# (IndexEntryChange), so that update_index optimizes only when they're FULLTEXT_OPTIMIZE_RATIO of the entries or more:
# with deleted documents D <= r N, a word's weight log10(N / (n + d)) can go below zero only for words nearly every
# entry has (n > (1 - r) N), and then by log10(1 + r) at most: 0.0017 squared for r = 0.1, as little as such a word
# weighs anyway. Entries deleted some other way (raw SQL, a content type's cascade) aren't noted.)

const DEFAULT_FULLTEXT_OPTIMIZE_RATIO = 0.1
"`FULLTEXT_OPTIMIZE_RATIO` (MySQL): the entries deleted or changed, over the entries, past which `update_index` optimizes (0.1)."
fulltext_optimize_ratio(b::IndexedSearchBackend) = Float64(get(b.params, "FULLTEXT_OPTIMIZE_RATIO", DEFAULT_FULLTEXT_OPTIMIZE_RATIO))

"Whether the entries' FULLTEXT changes are noted: MySQL's backend, on MySQL, the table there (cmssearch migration 0006)."
fulltext_changes_noted(b::IndexedSearchBackend) =
    b isa MySQLSearchBackend && Juango.backend() isa Juango.MySQLBackend && Juango.table_exists(Juango.backend(), INDEX_CHANGE_TABLE)

"Note `n` index entries deleted or changed (MySQL; nothing elsewhere, or for none)."
function note_fulltext_changes!(b::IndexedSearchBackend, n::Integer)
    n > 0 && fulltext_changes_noted(b) || return nothing
    Juango.execute("INSERT INTO $(Juango.qname(INDEX_CHANGE_TABLE)) (entries) VALUES (?)", Any[Int(n)])
    nothing
end

"""
    fulltext_changes() -> (entries, last)

The index entries deleted or changed since the FULLTEXT indexes were last rebuilt, as noted, and the last note's id.
"""
function fulltext_changes()
    r = Juango.execute("SELECT COALESCE(SUM(entries), 0) AS n, COALESCE(MAX(id), 0) AS m FROM $(Juango.qname(INDEX_CHANGE_TABLE))")[1]
    (Int(r[:n]), Int(r[:m]))
end

"The changes made before cmssearch migration 0006 (MySQL): taken to be every entry, so that the next update_index optimizes."
function seed_fulltext_changes!()
    Juango.backend() isa Juango.MySQLBackend || return nothing
    n = Int(Juango.execute("SELECT COUNT(*) AS n FROM $(Juango.qname(INDEX_TABLE))")[1][:n])
    n > 0 && Juango.execute("INSERT INTO $(Juango.qname(INDEX_CHANGE_TABLE)) (entries) VALUES (?)", Any[n])
    nothing
end

"""
    optimize_index!(b; only_if_needed = false) -> Bool

On MySQL, rebuild the index table and its FULLTEXT indexes (`OPTIMIZE TABLE`), which InnoDB does as a copy of the table:
whether it ran (not on other databases, nor in a transaction, which the statement would commit). InnoDB's relevance
weighs a word by log10(the rows / the rows with the word), and counts in the rows deleted or updated (an update of an
indexed column is a delete and an insert) since the index was last rebuilt or optimized. On an index with many such
changes the weights of common words go negative, and squared, rank them above rare ones (#467). With
`only_if_needed`, only when the entries deleted or changed since (`fulltext_changes`) are `FULLTEXT_OPTIMIZE_RATIO` of
the entries or more (#472): `update_index` runs it so at its end, and `julia manage.jl optimize_search_index` always
(`--if-needed` as update_index). (Not `innodb_optimize_fulltext_only`: a global server setting, and it purges only
`innodb_ft_num_word_optimize` words a run.) The copy blocks writes to the table while it runs, about a second for 20,000
entries.
"""
function optimize_index!(b::IndexedSearchBackend; only_if_needed::Bool = false)
    b isa MySQLSearchBackend && Juango.backend() isa Juango.MySQLBackend || return false
    Juango.in_atomic() && return false
    needs_index_table() || return false
    noted = fulltext_changes_noted(b)
    n, last = noted ? fulltext_changes() : (0, 0)
    if only_if_needed && noted
        entries = Int(Juango.execute("SELECT COUNT(*) AS n FROM $(Juango.qname(INDEX_TABLE))")[1][:n])
        (n == 0 || n < fulltext_optimize_ratio(b) * entries) && return false
    end
    for row in Juango.execute("OPTIMIZE TABLE " * Juango.qname(INDEX_TABLE))
        # (its errors are rows: "Table does not support optimize, doing recreate + analyze instead" is a note)
        lowercase(string(get(row, :Msg_type, ""))) == "error" && error("OPTIMIZE TABLE $INDEX_TABLE: " * string(get(row, :Msg_text, "")))
    end
    # (the changes noted before it, rebuilt away: writes waited for the copy, so later ones are noted after `last`)
    noted && Juango.execute("DELETE FROM $(Juango.qname(INDEX_CHANGE_TABLE)) WHERE id <= ?", Any[last])
    true
end

"The content type ids of the model and its multi-table descendants (Wagtail's `get_descendants_content_types_pks`)."
Base.@nospecializeinfer function descendant_content_type_ids(@nospecialize(T::Type))
    ids = Int[]
    todo = Any[Juango.concrete_model(T)]
    while !isempty(todo)
        M = pop!(todo)
        id = Juango.get_for_model(M).id
        id in ids || push!(ids, id)
        append!(todo, Juango.child_models(M))
    end
    sort!(ids)
end

"Take out the entries of objects that are gone, for every indexed model without a multi-table parent."
function delete_stale_entries!(b::IndexedSearchBackend)
    t = Juango.qname(INDEX_TABLE)
    terms = fuzzy_terms_ready(b)
    for T in get_indexed_models()
        Juango.table_parent(T) === nothing || continue
        cts = descendant_content_type_ids(T)
        existing = Set(Juango.pk_string(o) for o in objects(T))
        gone = 0
        for row in Juango.execute("SELECT id, object_id FROM $t WHERE content_type_id IN (" * join(cts, ", ") * ")")
            String(row[:object_id]) in existing && continue
            terms && Juango.execute("DELETE FROM $(Juango.qname(INDEX_TERM_TABLE)) WHERE entry = ?", Any[row[:id]])
            gone += Juango.execute_changes("DELETE FROM $t WHERE id = ?", Any[row[:id]])
        end
        note_fulltext_changes!(b, gone)
    end
    # (and the terms of entries gone some other way: a content type's deleted with its entries)
    terms && Juango.execute("DELETE FROM $(Juango.qname(INDEX_TERM_TABLE)) WHERE entry <> 0 AND entry NOT IN (SELECT id FROM $t)")
    nothing
end

# --- searching ----------------------------------------------------------------------------------------------------

"The index columns a search looks in: the autocomplete text, or the title and body (only the title with `fields = [\"title\"]`)."
function search_columns(c::SearchQueryCompiler)
    c.autocomplete && return ["autocomplete"]
    c.fields === nothing && return ["title", "body"]
    cols = String[]
    for f in c.fields
        col = f == "title" ? "title" : "body"
        col in cols || push!(cols, col)
    end
    sort!(cols; by = x -> x == "title" ? 0 : 1)
end

"""
The query as SQL over the index entries (`ie`): `(match, match params, score, score params)`. `nothing` for match is
every entry (MATCH_ALL), `false` none.
"""
function compile_search(b::IndexedSearchBackend, c::SearchQueryCompiler, q::BaseSearchQuery, cols, boost::Float64 = 1.0)
    if q isa MatchAll
        return "1=1", Any[], "0", Any[]
    elseif q isa Not
        m, mp, _, _ = compile_search(b, c, q.subquery, cols, boost)
        return "NOT ($m)", mp, "0", Any[]
    elseif q isa And || q isa Or
        isempty(q.subqueries) && return (q isa And ? "1=1" : "1=0"), Any[], "0", Any[]
        parts = [compile_search(b, c, s, cols, boost) for s in q.subqueries]
        op = q isa And ? " AND " : " OR "
        return "(" * join(("($(p[1]))" for p in parts), op) * ")", reduce(vcat, (p[2] for p in parts)),
               "(" * join(("($(p[3]))" for p in parts), " + ") * ")", reduce(vcat, (p[4] for p in parts))
    elseif q isa Boost
        return compile_search(b, c, q.subquery, cols, boost * q.boost)
    elseif q isa PlainText
        terms = split(q.query_string)
        isempty(terms) && return "1=0", Any[], "0", Any[]
        return compile_leaf(b, c, String.(terms), q.operator, false, cols, boost * q.boost)
    elseif q isa Phrase
        isempty(strip(q.query_string)) && return "1=0", Any[], "0", Any[]
        return compile_leaf(b, c, [q.query_string], "and", true, cols, boost)
    end
    throw(ArgumentError("`$(nameof(typeof(q)))` is not supported by the $(nameof(typeof(b)))."))
end

fts5_quote(s) = "\"" * replace(s, "\"" => "\"\"") * "\""

function compile_leaf(b::SQLiteSearchBackend, c, terms, operator, phrase::Bool, cols, boost)
    expr = phrase ? fts5_quote(terms[1]) :
           join((fts5_quote(t) * (c.autocomplete ? "*" : "") for t in terms), operator == "or" ? " OR " : " AND ")
    match = "{" * join(cols, " ") * "} : (" * expr * ")"
    fts = INDEX_FTS_TABLE
    # (bm25 is lower for better matches; its columns are autocomplete, body, title)
    "ie.id IN (SELECT rowid FROM $fts WHERE $fts MATCH ?)", Any[match],
    "COALESCE((SELECT -bm25($fts, 1.0, 1.0, 2.0) FROM $fts WHERE $fts MATCH ? AND rowid = ie.id), 0) * $(repr(Float64(boost)))", Any[match]
end

"""
The vectors a PostgreSQL search looks in, with what each one's rank is multiplied by: the index's columns (`"title"`,
its rank times the entry's title_norm, `"body"`, `"autocomplete"`), or a field's (`(sql, mult)`, from `pg_field_vectors`).
"""
pg_vectors(cols) = Tuple{String,String}[c isa AbstractString ? ("COALESCE(ie.$c, ''::tsvector)", c == "title" ? " * ie.title_norm" : "") : c
                                        for c in cols]

pg_lexeme(t, prefix::Bool) = "'" * replace(t, "'" => "''", "\\" => "\\\\") * "'" * (prefix ? ":*" : "")

function compile_leaf(b::PostgresSearchBackend, c, terms, operator, phrase::Bool, cols, boost)
    cfg = pg_config_arg(b, c.autocomplete)
    tsq, tps = if phrase
        "phraseto_tsquery($cfg?)", Any[terms[1]]
    else
        # (each word of each term a lexeme: a hyphenated term's quoted as one would be a phrase of its parts)
        words = [w for t in terms for w in split(t, r"[^\w']+"; keepempty = false)]
        isempty(words) && return "1=0", Any[], "0", Any[]
        "to_tsquery($cfg?)", Any[join((pg_lexeme(w, c.autocomplete) for w in words), operator == "or" ? " | " : " & ")]
    end
    vecs = pg_vectors(cols)
    vec = join((v for (v, _) in vecs), " || ")
    score = join(("ts_rank(CAST(? AS float4[]), $v, $tsq)$mult" for (v, mult) in vecs), " + ")
    sps = reduce(vcat, (Any[get_sql_weights(), tps...] for _ in vecs))
    "($vec) @@ $tsq", tps, "($score) * $(repr(Float64(boost)))", Any[sps...]
end

"A word as MySQL's boolean mode takes it: without its operators."
mysql_word(t) = replace(t, r"[+\-<>()~*\"@]" => " ")

function compile_leaf(b::MySQLSearchBackend, c, terms, operator, phrase::Bool, cols, boost)
    expr = if phrase
        "\"" * strip(mysql_word(terms[1])) * "\""
    else
        words = String[]
        for t in terms, w in split(mysql_word(t))
            push!(words, (operator == "or" ? "" : "+") * w * (c.autocomplete ? "*" : ""))
        end
        isempty(words) && return "1=0", Any[], "0", Any[]
        join(words, " ")
    end
    m = "MATCH(" * join(("ie.$col" for col in cols), ", ") * ") AGAINST (? IN BOOLEAN MODE)"
    m, Any[expr], "($m) * $(repr(Float64(boost)))", Any[expr]
end

"The key of the queryset's model as text, as the index's object_id has it."
Base.@nospecializeinfer function indexed_key_sql(b::IndexedSearchBackend, @nospecialize(T::Type))
    col = Juango.qname(Juango.modelmeta(T).table) * "." * Juango.qname(Juango.pk_colname(T))
    "CAST($col AS " * (b isa MySQLSearchBackend ? "CHAR" : "TEXT") * ")"
end

const SEARCH_SCORE = :_search_score

Base.@nospecializeinfer function search_queryset(b::IndexedSearchBackend, c::SearchQueryCompiler, start::Int, stop, score_field;
                                                 fuzzy_ranks::Union{Nothing,Int} = nothing, pg_operators::Bool = false)
    qs = c.queryset
    T = Juango.model_of(qs)
    q = c.query
    match_all = q isa MatchAll
    if q isa Not && q.subquery isa MatchAll
        qs = Juango.none(qs)
        match_all = true
    end
    cts = join(descendant_content_type_ids(T), ", ")
    key = indexed_key_sql(b, T)
    t = Juango.qname(INDEX_TABLE)
    score_sql, score_ps = "0", Any[]
    direct = false          # (the match and score are of the row itself, not of its index entry)
    if match_all
    elseif q isa Fuzzy
        if b isa PostgresSearchBackend
            m, m_ps, score_sql, score_ps = pg_fuzzy_sql(b, q; operators = pg_operators)
            qs = filter(qs, RawSQL("$key IN (SELECT ie.object_id FROM $t ie WHERE ie.content_type_id IN ($cts) AND $m)", m_ps; output = :bool))
        else
            # (SQLite, MySQL: the entries scored here, their keys and ranks put in a temporary table for the query, its
            # search `fuzzy_ranks`: with_search_queryset's)
            fuzzy_ranks === nothing &&
                throw(ArgumentError("A Fuzzy search's queryset on $(nameof(typeof(b))) is made by with_search_queryset, which ranks the entries first."))
            if fuzzy_ranks == 0
                qs = Juango.none(qs)
            else
                # (an integer key as itself: the query reads the matches by it, not every row's key as text, #467)
                int_key = fuzzy_int_key(T)
                mt, rt = fuzzy_rank_tables(b, fuzzy_ranks, int_key)
                k = int_key ? Juango.qname(Juango.modelmeta(T).table) * "." * Juango.qname(Juango.pk_colname(T)) : key
                qs = filter(qs, RawSQL("$k IN (SELECT object_id FROM $mt WHERE search = ?)", Any[fuzzy_ranks]; output = :bool))
                score_sql = "(SELECT MAX(score) FROM $rt WHERE search = ? AND object_id = $k)"
                score_ps = Any[fuzzy_ranks]
            end
            direct = true
        end
    elseif b isa PostgresSearchBackend && c.fields !== nothing
        # (the fields' own text, as Wagtail's get_fields_vectors)
        m, mps, score_sql, score_ps = compile_search(b, c, q, pg_field_vectors(b, c, T, key, cts))
        qs = filter(qs, RawSQL(m, mps; output = :bool))
        direct = true
    else
        m, mps, score_sql, score_ps = compile_search(b, c, q, search_columns(c))
        qs = filter(qs, RawSQL("$key IN (SELECT ie.object_id FROM $t ie WHERE ie.content_type_id IN ($cts) AND ($m))", mps; output = :bool))
        if c.fields !== nothing
            # (SQLite, MySQL: the matches whose fields have the words: by `icontains` when the fields are all columns,
            # else by the fields' text, methods' too, read from the matching objects)
            names = fallback_field_names(c)
            if length(names) == length(c.fields)
                f = fallback_filter(names, q; warn = false)
                f isa Q && (qs = filter(qs, f))
            else
                qs = narrow_by_field_text(qs, c.fields, q)
            end
        end
    end
    score_name = something(score_field, SEARCH_SCORE)
    if c.order_by_relevance || score_field !== nothing
        expr = match_all ? RawSQL("0.0"; output = :float) :
            direct ? RawSQL("COALESCE($score_sql, 0)", score_ps; output = :float) :
            RawSQL("COALESCE((SELECT $score_sql FROM $t ie WHERE ie.content_type_id IN ($cts) AND ie.object_id = $key), 0)", score_ps; output = :float)
        qs = annotate(qs; score_name => expr)
    end
    if c.order_by_relevance
        qs = order_by(qs, "-" * string(score_name), "-pk")
    else
        qs = default_search_order(qs)
    end
    slice_queryset(qs, start, stop)
end

# --- a Fuzzy search's ranks in the query, on SQLite and MySQL (#454, #467) -----------------------------------------
#
# (The ranks are computed here, so the query is given them: once as `CASE key WHEN ? THEN ? ...` and `key IN (...)`,
# which with thousands of matches took more than a second, as each row went through the CASE, and two parameters a match
# would pass the databases' limits. Now they go into a temporary table, under a number of the search's own, and the query
# reads them from it by the key: an integer key as an integer, so that the query reads the matching rows by their key
# rather than every row's key as text. On SQLite a table for every search (one with integer keys, one with text: a key
# column of no type, compared with an integer column, can't be looked up by its index), its rows taken out after; on
# MySQL tables of the search's own, made for it and dropped after (taking its rows out of InnoDB's table cost more than
# the rest), and as MySQL can't read a temporary table twice in a query, the keys go in a second one, but for MariaDB,
# which can.)

const FUZZY_RANK_TABLE = "cmssearch_fuzzy_rank"
const FUZZY_MATCH_TABLE = "cmssearch_fuzzy_match"
const FUZZY_RANK_SEARCHES = Threads.Atomic{Int}(0)
# (whether a temporary table may be read twice in a query on MySQL: `nothing`, as the server says (MariaDB's can); the
# tests set it false, to try MySQL's way on MariaDB)
const FUZZY_REREAD_TEMPORARY = Ref{Union{Nothing,Bool}}(nothing)

"Whether a model's key is an integer, which a Fuzzy search's temporary tables keep as one."
Base.@nospecializeinfer fuzzy_int_key(@nospecialize(T::Type)) = (k = Juango.pk_kind(T); k in Juango.AUTO_PK_KINDS || k in Juango.INT_KINDS)

"""
The temporary tables a Fuzzy search's query reads (the matches' keys, their ranks): on SQLite one, of integer keys or of
text; on MySQL the search's own.
"""
function fuzzy_rank_tables(b::IndexedSearchBackend, search::Int, int_key::Bool)
    b isa MySQLSearchBackend || return (t = int_key ? FUZZY_RANK_TABLE * "_int" : FUZZY_RANK_TABLE; (t, t))
    rt = "$(FUZZY_RANK_TABLE)_$search"
    twice = something(FUZZY_REREAD_TEMPORARY[], Juango.is_mariadb(Juango.backend()))
    (twice ? rt : "$(FUZZY_MATCH_TABLE)_$search", rt)
end

"Make the temporary tables of a Fuzzy search (`fuzzy_rank_tables`), its keys integers or text."
function create_fuzzy_rank_tables!(b::IndexedSearchBackend, mt, rt, int_key::Bool)
    if b isa MySQLSearchBackend
        key = int_key ? "BIGINT" : "VARCHAR(255)"
        Juango.execute("CREATE TEMPORARY TABLE $rt (search BIGINT NOT NULL, object_id $key NOT NULL, score DOUBLE NOT NULL, PRIMARY KEY (search, object_id))")
        mt == rt || Juango.execute("CREATE TEMPORARY TABLE $mt (search BIGINT NOT NULL, object_id $key NOT NULL, PRIMARY KEY (search, object_id))")
    else
        Juango.execute("CREATE TEMP TABLE IF NOT EXISTS $rt (search INTEGER NOT NULL, object_id $(int_key ? "INTEGER" : "TEXT") NOT NULL, score REAL NOT NULL)")
        Juango.execute("CREATE INDEX IF NOT EXISTS temp.$(rt)_key ON $rt (search, object_id)")
    end
    nothing
end
"Take a Fuzzy search's rows out of the temporary tables, or on MySQL the tables."
function drop_fuzzy_rank_tables!(b::IndexedSearchBackend, mt, rt, search::Int)
    if b isa MySQLSearchBackend
        Juango.execute("DROP TEMPORARY TABLE IF EXISTS " * (mt == rt ? rt : "$rt, $mt"))
    else
        Juango.execute("DELETE FROM $rt WHERE search = ?", Any[search])
    end
    nothing
end

"""
    with_fuzzy_ranks(f, b, ranks; int_key = false)

`f(search)` with the ranks (object id => rank) in the temporary table(s) under `search`, a number of this search's own (0
for no ranks: nothing matches), taken out after; the keys as integers with `int_key` (`fuzzy_int_key`: the query compares
them with the model's key column). In a transaction, so that on MySQL, whose connections are lent a statement at a time,
the tables and the query share one.
"""
function with_fuzzy_ranks(f, b::IndexedSearchBackend, ranks::Dict{String,Float64}; int_key::Bool = false)
    isempty(ranks) && return f(0)
    search = Threads.atomic_add!(FUZZY_RANK_SEARCHES, 1) + 1
    mt, rt = fuzzy_rank_tables(b, search, int_key)
    # (an integer key that isn't one can't match: left out)
    rows = int_key ? Tuple{Any,Float64}[(k, r) for (id, r) in ranks for k in (tryparse(Int, id),) if k !== nothing] :
                     Tuple{Any,Float64}[(id, r) for (id, r) in ranks]
    Juango.atomic() do
        create_fuzzy_rank_tables!(b, mt, rt, int_key)
        out = try
            if b isa MySQLSearchBackend
                # (MySQL: in one statement, as JSON that JSON_TABLE takes apart (a parameter per value took twice as long), the
                # keys copied from it into the second table. A rank prints as the shortest decimal that reads back as it.)
                io = IOBuffer()
                print(io, '[')
                for (k, (id, r)) in enumerate(rows)
                    k > 1 && print(io, ',')
                    print(io, '[')
                    id isa Int ? print(io, id) : write_json_string(io, id)
                    print(io, ',', r, ']')
                end
                print(io, ']')
                Juango.execute("INSERT INTO $rt (search, object_id, score) SELECT ?, j.object_id, j.score FROM JSON_TABLE(?, '\$[*]' COLUMNS(" *
                               "object_id $(int_key ? "BIGINT" : "VARCHAR(255)") PATH '\$[0]', score DOUBLE PATH '\$[1]')) AS j", Any[search, String(take!(io))])
                mt == rt || Juango.execute("INSERT INTO $mt (search, object_id) SELECT search, object_id FROM $rt")
            else
                for part in Iterators.partition(rows, 500)
                    Juango.execute("INSERT INTO $rt (search, object_id, score) VALUES " * join(fill("(?, ?, ?)", length(part)), ", "),
                                   Any[x for (id, r) in part for x in (search, id, r)])
                end
            end
            f(search)
        catch
            # (SQLite: the rows go with the transaction; MySQL's temporary tables don't, nor their rows)
            b isa MySQLSearchBackend && try drop_fuzzy_rank_tables!(b, mt, rt, search) catch end
            rethrow()
        end
        drop_fuzzy_rank_tables!(b, mt, rt, search)
        out
    end
end

Base.@nospecializeinfer function with_search_queryset(f, b::IndexedSearchBackend, c::SearchQueryCompiler, start::Int, stop, score_field)
    q = c.query
    if q isa Fuzzy && b isa PostgresSearchBackend && pg_trgm_operators(b)
        # (pg_trgm's operators, the threshold set for them while the query runs, #472)
        return with_pg_trgm_threshold(() -> f(search_queryset(b, c, start, stop, score_field; pg_operators = true)), b)
    end
    (q isa Fuzzy && !(b isa PostgresSearchBackend)) || return f(search_queryset(b, c, start, stop, score_field))
    cts = join(descendant_content_type_ids(Juango.model_of(c.queryset)), ", ")
    with_fuzzy_ranks(b, fuzzy_entry_ranks(b, q, cts); int_key = fuzzy_int_key(Juango.model_of(c.queryset))) do search
        f(search_queryset(b, c, start, stop, score_field; fuzzy_ranks = search))
    end
end

# --- field narrowing on SQLite and MySQL, with methods among the fields ---------------------------------------------

"""
The search's matches narrowed to those whose `fields` have the query's words (as `icontains`: a field's text holds the
word), the fields' text being each one's indexed value (`field_value`: a column's, or a method's result). It reads the
matching objects, so it's only for a narrowing with methods, which SQL can't look in.
"""
Base.@nospecializeinfer function narrow_by_field_text(@nospecialize(qs::QuerySet), fields, q)
    defs = IndexDef[SearchField(n) for n in fields]
    keep = Any[]
    for o in qs
        texts = String[lowercase(prepare_search_value(field_value(d, o))) for d in defs]
        query_matches_text(q, texts) && push!(keep, o.pk)
    end
    filter(qs; pk__in = keep)
end
"Whether the fields' texts (lowercased) match a search query as the fallback's `icontains` lookups would."
function query_matches_text(q, texts::Vector{String})
    has(term) = (t = lowercase(term); any(x -> occursin(t, x), texts))
    q isa PlainText && (terms = split(q.query_string); return isempty(terms) || (q.operator == "or" ? any(has, terms) : all(has, terms)))
    q isa Phrase && return has(q.query_string)
    q isa Boost && return query_matches_text(q.subquery, texts)
    q isa MatchAll && return true
    q isa Not && return !query_matches_text(q.subquery, texts)
    q isa And && return all(s -> query_matches_text(s, texts), q.subqueries)
    q isa Or && return any(s -> query_matches_text(s, texts), q.subqueries)
    true                    # (others, as the fallback's: not narrowed)
end

# --- field narrowing on PostgreSQL --------------------------------------------------------------------------------

"The model of `T`'s multi-table lineage whose table has the field's column."
Base.@nospecializeinfer function search_field_owner(@nospecialize(T::Type), f)
    for M in vcat(Any[Juango.concrete_model(T)], Juango.ancestors(T))
        any(g -> g === f, Juango.modelmeta(M).fields) && return M
    end
    Juango.concrete_model(T)
end
"The field's column in the searched queryset's row (through its multi-table parent's row when it's the parent's)."
Base.@nospecializeinfer function search_column_sql(@nospecialize(T::Type), f)
    M = search_field_owner(T, f)
    C = Juango.concrete_model(T)
    col = Juango.qname(Juango.column(f))
    M === C && return Juango.qname(Juango.modelmeta(C).table) * "." * col
    own = Juango.qname(Juango.modelmeta(C).table) * "." * Juango.qname(Juango.pk_colname(C))
    "(SELECT x.$col FROM $(Juango.qname(Juango.modelmeta(M).table)) x WHERE x.$(Juango.qname(Juango.pk_colname(M))) = $own)"
end

"""
The vectors of the fields a PostgreSQL search is narrowed to (django-modelsearch's `get_fields_vectors`): each column's
text (in the search's configuration, ranked times its boost), and for a field that isn't a column (a method) its own text
as the index entry keeps it (`field_texts`: entries indexed before it was kept have none until they're indexed again).
"""
Base.@nospecializeinfer function pg_field_vectors(b::PostgresSearchBackend, c::SearchQueryCompiler, @nospecialize(T::Type), key, cts)
    cfg = pg_config_arg(b, c.autocomplete)
    defs = c.autocomplete ? get_autocomplete_search_fields(T) : get_searchable_search_fields(T)
    out = Tuple{String,String}[]
    for name in something(c.fields, String[])
        r = search_relation(T, name)
        d = findfirst(x -> x.field_name == name, defs)
        boost = d === nothing || c.autocomplete ? nothing : defs[d].boost
        mult = boost === nothing || boost == 1 ? "" : " * $(repr(Float64(boost)))"
        if r !== nothing && r[1] === :field
            push!(out, ("to_tsvector($(cfg)COALESCE(CAST($(search_column_sql(T, r[2])) AS TEXT), ''))", mult))
        else
            lit = "'" * replace(name, "'" => "''") * "'"
            text = "(SELECT NULLIF(ie.field_texts, '')::jsonb ->> $lit FROM $(Juango.qname(INDEX_TABLE)) ie WHERE ie.content_type_id IN ($cts) AND ie.object_id = $key)"
            push!(out, ("to_tsvector($(cfg)COALESCE($text, ''))", mult))
        end
    end
    out
end

# --- fuzzy search on SQLite and MySQL: pg_trgm's word similarity and the word Levenshtein one, computed here --------
#
# (The index entries' title and body are plain text on these databases. A Fuzzy search scores entries of the model's
# content types in Julia, as PostgreSQL's would: the matches' keys and ranks go back into the query. Only the entries
# that can reach the threshold are read and scored: those sharing enough trigrams (or a close enough word) with the
# query in the IndexEntryTerm side table, kept with the entries. See fuzzy_candidate_rows.)

"A text's words for trigrams (pg_trgm's): runs of letters and digits, lowercased."
fuzzy_trgm_words(s::AbstractString) = String[lowercase(m.match) for m in eachmatch(r"[\p{L}\p{N}]+", s)]
"The trigrams of a word, padded as pg_trgm pads it (two spaces before, one after)."
function fuzzy_word_trigrams(w::AbstractString)
    cs = collect("  " * w * " ")
    String[String(cs[i:(i + 2)]) for i in 1:(length(cs) - 2)]
end
"The set of a text's trigrams (pg_trgm's `show_trgm`)."
fuzzy_trigram_set(s::AbstractString) = Set{String}(t for w in fuzzy_trgm_words(s) for t in fuzzy_word_trigrams(w))

# (The similarities below read a text's trigrams and words without making strings: a trigram is a number, its three
# characters' code points 21 bits each, and an ASCII text's words are found byte by byte, any other's by the regexes
# above. The query's trigrams or characters are worked out once per search: fuzzy_entry_ranks scores thousands of
# texts. They give exactly what the string versions did: cms_search_fuzzy.jl checks them against those.)

const FUZZY_TRGM_WORD_RE = r"[\p{L}\p{N}]+"
const FUZZY_LEVENSHTEIN_SPLIT_RE = r"[\s\-]+"
"A trigram's three characters as a number."
fuzzy_trigram_code(a::Char, b::Char, c::Char) = (UInt64(UInt32(a)) << 42) | (UInt64(UInt32(b)) << 21) | UInt64(UInt32(c))
"A trigram's number's three characters."
fuzzy_trigram_chars(code::UInt64) = (Char(UInt32(code >> 42)), Char(UInt32((code >> 21) & 0x1fffff)), Char(UInt32(code & 0x1fffff)))
"Whether an ASCII byte is a letter or a digit (`[\\p{L}\\p{N}]` in ASCII)."
fuzzy_ascii_word_byte(u::UInt8) = (0x61 <= u <= 0x7a) | (0x41 <= u <= 0x5a) | (0x30 <= u <= 0x39)
"Whether an ASCII byte is whitespace or a hyphen (`[\\s\\-]` in ASCII)."
fuzzy_ascii_split_byte(u::UInt8) = (0x09 <= u <= 0x0d) | (u == 0x20) | (u == 0x2d)
fuzzy_ascii_lower(u::UInt8) = 0x41 <= u <= 0x5a ? u + 0x20 : u

"""
`fuzzy_trigram_codes!(seq, text)`: the text's trigrams in order, word after word (as `fuzzy_trgm_words` and
`fuzzy_word_trigrams` give them), as numbers, appended to `seq`.
"""
function fuzzy_trigram_codes!(seq::Vector{UInt64}, text::AbstractString)
    if text isa String && isascii(text)
        a, b, inword = ' ', ' ', false
        for u in codeunits(text)
            if fuzzy_ascii_word_byte(u)
                c = Char(fuzzy_ascii_lower(u))
                push!(seq, fuzzy_trigram_code(a, b, c))
                a, b, inword = b, c, true
            elseif inword
                push!(seq, fuzzy_trigram_code(a, b, ' '))
                a, b, inword = ' ', ' ', false
            end
        end
        inword && push!(seq, fuzzy_trigram_code(a, b, ' '))
    else
        for m in eachmatch(FUZZY_TRGM_WORD_RE, text)
            a, b = ' ', ' '
            for c in m.match
                c = lowercase(c)
                push!(seq, fuzzy_trigram_code(a, b, c))
                a, b = b, c
            end
            push!(seq, fuzzy_trigram_code(a, b, ' '))
        end
    end
    seq
end

"A Fuzzy query's trigrams, distinct and sorted, as numbers (for `fuzzy_word_similarity`), and buffers its scoring reuses."
struct FuzzyTrigramQuery
    codes::Vector{UInt64}
    seq::Vector{UInt64}
    hits::Vector{Int}
    hitq::Vector{Int}
    mark::Vector{Int}
end
function FuzzyTrigramQuery(query::AbstractString)
    codes = sort!(unique!(fuzzy_trigram_codes!(UInt64[], query)))
    FuzzyTrigramQuery(codes, UInt64[], Int[], Int[], zeros(Int, length(codes)))
end

"""
`fuzzy_word_similarity(query, text)`: pg_trgm's `word_similarity`: the greatest similarity of the query's trigrams to those
of a run of the text's (shared over all of both), 0 to 1. `query` a string or a FuzzyTrigramQuery.
"""
fuzzy_word_similarity(query::AbstractString, text::AbstractString) = fuzzy_word_similarity(FuzzyTrigramQuery(query), text)
function fuzzy_word_similarity(q::FuzzyTrigramQuery, text::AbstractString)
    na = length(q.codes)
    na == 0 && return 0.0
    seq = fuzzy_trigram_codes!(empty!(q.seq), text)
    hits, hitq = empty!(q.hits), empty!(q.hitq)
    for (i, c) in pairs(seq)
        k = searchsortedfirst(q.codes, c)
        if k <= na && q.codes[k] == c
            push!(hits, i)
            push!(hitq, k)
        end
    end
    isempty(hits) && return 0.0
    # (the others in a run: few, as a run with more than the query's count of them stops, so a vector unless there can be many)
    na <= 64 ? fuzzy_best_run(q, seq, na, UInt64[]) : fuzzy_best_run(q, seq, na, Set{UInt64}())
end
function fuzzy_best_run(q::FuzzyTrigramQuery, seq::Vector{UInt64}, na::Int, other)
    hits, hitq, mark = q.hits, q.hitq, fill!(q.mark, 0)
    best = 0.0
    # (a best run starts and ends on a shared trigram; one with more than the query's count of others can't win. The
    # query's trigrams shared in the run starting at the k-th hit are those marked k.)
    for k in eachindex(hits)
        empty!(other)
        nshared = 0
        last = hits[k]
        for jj in k:length(hits)
            j = hits[jj]
            for p in (last + 1):(j - 1)
                c = seq[p]
                c in other || push!(other, c)
                length(other) > na && break
            end
            length(other) > na && break
            if mark[hitq[jj]] != k
                mark[hitq[jj]] = k
                nshared += 1
            end
            last = j
            best = max(best, nshared / (na + length(other)))
        end
        best == 1.0 && break
    end
    best
end

"The Levenshtein distance of two strings, by characters."
function fuzzy_levenshtein(a::AbstractString, b::AbstractString)
    x, y = collect(a), collect(b)
    fuzzy_levenshtein!(Vector{Int}(undef, length(y) + 1), Vector{Int}(undef, length(y) + 1), x, length(x), y)
end
"The Levenshtein distance of the first `m` characters of `x` and `y`, in the buffers `prev` and `cur` (at least `length(y) + 1` long)."
function fuzzy_levenshtein!(prev::Vector{Int}, cur::Vector{Int}, x::Vector{Char}, m::Int, y::Vector{Char})
    n = length(y)
    for j in 0:n
        prev[j + 1] = j
    end
    for i in 1:m
        cur[1] = i
        xi = x[i]
        for j in 1:n
            cur[j + 1] = min(prev[j + 1] + 1, cur[j] + 1, prev[j] + (xi == y[j] ? 0 : 1))
        end
        prev, cur = cur, prev
    end
    prev[n + 1]
end

"A Fuzzy query lowercased, as characters, and its length (for the Levenshtein similarity), and buffers its scoring reuses."
struct FuzzyLevenshteinQuery
    chars::Vector{Char}
    len::Int
    word::Vector{Char}
    prev::Vector{Int}
    cur::Vector{Int}
end
function FuzzyLevenshteinQuery(query::AbstractString)
    chars = collect(lowercase(query))
    FuzzyLevenshteinQuery(chars, length(query), Char[], Vector{Int}(undef, length(chars) + 1), Vector{Int}(undef, length(chars) + 1))
end
"The distance of the query to the word in `q.word` (its first `m` characters), or `typemax(Int)` when it can't be under `below`."
function fuzzy_word_distance(q::FuzzyLevenshteinQuery, m::Int, below::Int)
    # (a distance is at least the difference of the lengths)
    abs(m - length(q.chars)) >= below && return typemax(Int)
    fuzzy_levenshtein!(q.prev, q.cur, q.word, m, q.chars)
end

"""
`fuzzy_word_levenshtein_similarity(query, text)`: django-modelsearch's WordLevenshteinSimilarity: one less the least
distance of the (lowercased) query to a word of the text (split at whitespace and hyphens), over the longer of that word
and the query. `query` a string or a FuzzyLevenshteinQuery.
"""
fuzzy_word_levenshtein_similarity(query::AbstractString, text::AbstractString) =
    fuzzy_word_levenshtein_similarity(FuzzyLevenshteinQuery(query), text)
function fuzzy_word_levenshtein_similarity(q::FuzzyLevenshteinQuery, text::AbstractString)
    best, bestlen = typemax(Int), 0
    word = q.word
    if text isa String && isascii(text)
        cu = codeunits(text)
        i, n = 1, length(cu)
        while i <= n
            fuzzy_ascii_split_byte(cu[i]) && (i += 1; continue)
            j = i
            while j <= n && !fuzzy_ascii_split_byte(cu[j])
                j += 1
            end
            wlen = j - i                # (the word is cu[i:j-1]; its first 255 characters lowercased are compared)
            m = min(wlen, 255)
            length(word) < m && resize!(word, m)
            for k in 1:m
                word[k] = Char(fuzzy_ascii_lower(cu[i + k - 1]))
            end
            d = fuzzy_word_distance(q, m, best)
            d < best && (best = d; bestlen = wlen)
            best == 0 && break
            i = j
        end
    else
        for w in split(text, FUZZY_LEVENSHTEIN_SPLIT_RE; keepempty = false)
            m = 0
            for c in w
                m == 255 && break
                m += 1
                length(word) < m && resize!(word, m)
                word[m] = lowercase(c)
            end
            d = fuzzy_word_distance(q, m, best)
            d < best && (best = d; bestlen = length(w))
            best == 0 && break
        end
    end
    best == typemax(Int) && return 0.0
    1.0 - best / max(bestlen, q.len, 1)
end
"The words of a text for the Levenshtein similarity: split at whitespace and hyphens."
fuzzy_levenshtein_words(text::AbstractString) = split(text, FUZZY_LEVENSHTEIN_SPLIT_RE; keepempty = false)
fuzzy_unaccent(s::AbstractString) = Base.Unicode.normalize(s; stripmark = true)

"""
The ranks of the entries (of these content types) a Fuzzy query matches on SQLite or MySQL, by object id: the title's or
the body's similarity at least the threshold; ranked by the title's (times the entry's title_norm) or the body's, the
greater, boosted for a title starting with the query (PostgreSQL's `pg_fuzzy_sql`, here).
"""
function fuzzy_entry_ranks(b::IndexedSearchBackend, q::Fuzzy, cts)
    s = q.unaccent ? fuzzy_unaccent(q.query_string) : q.query_string
    sq = fuzzy_algorithm(b) == "levenshtein" ? FuzzyLevenshteinQuery(s) : FuzzyTrigramQuery(s)
    rows = fuzzy_candidate_rows(b, q, cts)
    rows === nothing &&
        (rows = Juango.execute("SELECT object_id, title, body, title_norm FROM $(Juango.qname(INDEX_TABLE)) WHERE content_type_id IN ($cts)"))
    fuzzy_rank_rows(b, q, s, sq, rows)
end
"The ranks of these candidate entries (`fuzzy_entry_ranks`), `sq` the query as the similarity takes it."
function fuzzy_rank_rows(b::IndexedSearchBackend, q::Fuzzy, s::AbstractString, sq::S, rows) where {S<:Union{FuzzyTrigramQuery,FuzzyLevenshteinQuery}}
    sim = sq isa FuzzyLevenshteinQuery ? fuzzy_word_levenshtein_similarity : fuzzy_word_similarity
    threshold, pb = fuzzy_threshold(b), fuzzy_prefix_boost(b)
    out = Dict{String,Float64}()
    for row in rows
        title = row[:title] isa AbstractString ? String(row[:title]) : ""
        body = row[:body] isa AbstractString ? String(row[:body]) : ""
        if q.unaccent
            title, body = fuzzy_unaccent(title), fuzzy_unaccent(body)
        end
        ts, bs = sim(sq, title), sim(sq, body)
        max(ts, bs) >= threshold || continue
        norm = row[:title_norm] isa Real ? Float64(row[:title_norm]) : 1.0
        rank = max(ts * norm, bs)
        pb > 0 && startswith(lowercase(title), lowercase(s)) && (rank *= 1.0 + pb)
        out[String(row[:object_id])] = rank
    end
    out
end

# --- the side table of trigrams and words that narrows a fuzzy search on SQLite and MySQL (#447) ----------------------
#
# Each entry's title and body give their distinct trigrams (as fuzzy_word_similarity sees them) and their distinct
# Levenshtein words (as fuzzy_word_levenshtein_similarity sees them: lowercased, cut at 255 characters, with the word's
# own length), of the text as it is and unaccented, one IndexEntryTerm row each with flags saying which (and for a
# trigram, whether of the title, of the body or both). A search asks the table for the entries that could reach the
# threshold, and scores only those, exactly as before:
#
#   - trigrams: fuzzy_word_similarity is |shared| / (|query's trigrams| + |others in the run|), the shared ones being
#     query trigrams that occur in the text. pg_trgm's word similarity takes the best run of the text's trigrams, of any
#     extent and across words (a run over the end of one word and the start of the next can beat either word), so no
#     single word bounds it; but every run's shared trigrams are some of the whole text's. So a similarity of at least
#     the threshold needs |shared| / |query's trigrams| >= threshold, so at least k distinct query trigrams in the
#     title, or k in the body (the entry's similarity is the greater of the two fields', each its own text), k the least
#     count for which k / |query's trigrams| >= threshold in the same floating point division (dividing by a larger
#     number never gives more, so |others| > 0 can only lower it). The table counts each field's distinct query
#     trigrams exactly: an entry it leaves out can't pass. (pg_trgm's GIN index narrows `%>` the same way.)
#   - Levenshtein: an entry's similarity is that of one of its words (the closest), so an entry that passes has a word
#     that passes on its own. The distinct (word, length) pairs of the searched types are scored in Julia, and the
#     entries with a passing word fetched.
#
# (A word's term is at most 255 characters: Julia lowercases a character to one character.) With a threshold of 0 or
# less (everything passes), a query with no trigrams, `FUZZY_PREFILTER = false` in the backend's params, or no side
# table (before its migration), or one that doesn't hold the query's kind of terms whole, every entry is scored as before.
#
# Which terms the table keeps (#454): the trigrams if a backend searches by trigrams, the words if one searches by
# Levenshtein, of every backend configured (WAGTAILSEARCH_BACKENDS) and the one writing, leaving out those with
# `FUZZY_PREFILTER = false`; none at all, and indexing costs what it did without the table, when none of them uses it.
# Every write keeps the same kinds, so the backends of one database agree. A marker row per kind (entry 0, the kind's
# name as its term, word_length -1) says the table holds that kind whole: a write that keeps fewer kinds takes the
# others' markers out (a kind turned on later isn't trusted until `update_index` or `rebuild_entry_terms!` puts it
# back), and only a rebuild puts them in, if no such write came while it ran (begin_entry_terms_rebuild!). A search reads
# the table only when its kind's marker is there.

# Why not fewer rows (#472): the table is an inverted index, a row per distinct (entry, trigram) or (entry, word), the
# title's and the body's, as they are and unaccented, already one row with flags. Fewer rows means packing them:
#   - an entry's terms left out when they're common ("the", "ing"), counted as present in every entry: the results stay
#     (the count only grows), but k shrinks by every common trigram of the query, and short queries (k of 1 to 3) would
#     barely narrow at all ("histroy": 8 trigrams, k = 3, and "  h", "his", "ist", "sto", "tor" are common); and which
#     are common depends on the language;
#   - a row per (term, block of entries) holding a bitmap of them: a save then rewrites a hundred rows it shares with
#     its neighbours (new pages have neighbouring ids), so saves of neighbouring entries wait for each other's
#     transactions, or deadlock, and a delete is a read-modify-write; counting k of n per entry moves into Julia;
#   - a row per term holding its entries: a save of any entry with "the" rewrites the list of every entry with it.
# What would cut the cost without fewer rows: the rows clustered by (entry, term, word_length), as their primary key,
# instead of an id and a secondary index on the entry (an index fewer to fill), which needs a composite primary key.
const FUZZY_TERM_TITLE = 1                  # (a trigram of the title)
const FUZZY_TERM_TITLE_UNACCENT = 2         # (of the title unaccented)
const FUZZY_TERM_BODY = 4
const FUZZY_TERM_BODY_UNACCENT = 8
const FUZZY_TERM_WORD = 16                  # (a word of the title or body, for Levenshtein)
const FUZZY_TERM_WORD_UNACCENT = 32
# (more matching words than this, and the search scores every entry: the list goes into the query as parameters)
const FUZZY_PREFILTER_MAX_TERMS = 5000
# (the kinds of terms, as their markers name them)
const FUZZY_TERMS_TRIGRAMS = "trigrams"
const FUZZY_TERMS_WORDS = "words"

"Whether a backend has the fuzzy side table: SQLite's and MySQL's, once the table is there."
fuzzy_terms_ready(b::IndexedSearchBackend) = !(b isa PostgresSearchBackend) && Juango.table_exists(Juango.backend(), INDEX_TERM_TABLE)

"""
The kind of terms a backend's Fuzzy searches read from the side table: `"trigrams"`, `"words"` (`FUZZY_ALGORITHM =
"levenshtein"`), or `nothing` (`FUZZY_PREFILTER = false`, PostgreSQL).
"""
fuzzy_term_kind(@nospecialize(b)) =
    !(b isa IndexedSearchBackend) || b isa PostgresSearchBackend || get(b.params, "FUZZY_PREFILTER", true) === false ? nothing :
    fuzzy_algorithm(b) == "levenshtein" ? FUZZY_TERMS_WORDS : FUZZY_TERMS_TRIGRAMS

"""
    fuzzy_kept_kinds(b = nothing) -> ["trigrams", "words"] or fewer

The kinds of terms the side table keeps: those of the configured backends (WAGTAILSEARCH_BACKENDS) and of `b`, the
backend writing, that read it.
"""
function fuzzy_kept_kinds(@nospecialize(b) = nothing)
    kinds = String[]
    k = fuzzy_term_kind(b)
    k === nothing || push!(kinds, k)
    for name in keys(search_backend_config())
        # (a backend that can't be made reads nothing)
        c = try get_search_backend(name) catch e; e isa InterruptException && rethrow(); nothing end
        k = fuzzy_term_kind(c)
        k === nothing || k in kinds || push!(kinds, k)
    end
    sort!(kinds)
end

"Whether the side table holds this kind of terms of every entry (its marker is there)."
fuzzy_terms_complete(kind::AbstractString) =
    !isempty(Juango.execute("SELECT 1 AS x FROM $(Juango.qname(INDEX_TERM_TABLE)) WHERE entry = 0 AND term = ? AND word_length = -1", Any[String(kind)]))

"""
Leave only these kinds' markers, and pending markers (`String[]`: none). A write that keeps fewer kinds takes the
others' out, once its terms are written (so that a rebuild that started before sees it: below).
"""
function set_fuzzy_terms_complete!(kinds::Vector{String})
    tt = Juango.qname(INDEX_TERM_TABLE)
    if isempty(kinds)
        Juango.execute("DELETE FROM $tt WHERE entry = 0")
    else
        Juango.execute("DELETE FROM $tt WHERE entry = 0 AND term NOT IN (" * join(fill("?", length(kinds)), ", ") * ")", Any[kinds...])
    end
    nothing
end

# (Only a rebuild of the whole table may mark a kind whole, and only if no write keeping fewer kinds came while it ran:
# such a write, from a process with other backends configured, leaves its entry without the other kinds' terms, which a
# rebuild filling in only the entries without any terms (update_index's) doesn't see. So a rebuild starts by putting a
# pending marker per kind in (`word_length` -2), which such a write takes out with the markers, and at its end makes the
# pending markers still there whole ones. #462)

"Start a rebuild of the side table keeping these kinds: every marker out, a pending one per kind in."
function begin_entry_terms_rebuild!(kinds::Vector{String})
    tt = Juango.qname(INDEX_TERM_TABLE)
    Juango.execute("DELETE FROM $tt WHERE entry = 0")
    for k in kinds
        Juango.execute("INSERT INTO $tt (entry, ctype, term, word_length, flags) VALUES (0, 0, ?, -2, 0)", Any[k])
    end
    nothing
end
"End a rebuild of the side table: the pending markers of these kinds still there made whole, the others taken out."
function finish_entry_terms_rebuild!(kinds::Vector{String})
    tt = Juango.qname(INDEX_TERM_TABLE)
    for k in kinds
        # (an UPDATE reads the row as committed, waiting for a write that's taking it out)
        Juango.execute("UPDATE $tt SET word_length = -1 WHERE entry = 0 AND term = ? AND word_length = -2", Any[k])
    end
    Juango.execute("DELETE FROM $tt WHERE entry = 0 AND word_length = -2")
    nothing
end

"""
`fuzzy_entry_terms(title, body; trigrams = true, words = true)`: an entry's fuzzy terms, `(term, word_length) => flags`:
its trigrams (length 0) and Levenshtein words (their own length), of the text as it is and unaccented.
"""
function fuzzy_entry_terms(title::AbstractString, body::AbstractString; trigrams::Bool = true, words::Bool = true)
    tri, out = fuzzy_entry_term_codes!(Dict{UInt64,Int}(), Dict{Tuple{String,Int},Int}(), UInt64[], title, body; trigrams, words)
    for (code, flags) in tri
        out[(String(collect(fuzzy_trigram_chars(code))), 0)] = flags
    end
    out
end
"""
`fuzzy_entry_terms`'s terms into `tri` (trigrams as numbers => flags) and `wds` (`(word, word_length) => flags`), emptied
first; `seq` a buffer.
"""
function fuzzy_entry_term_codes!(tri::Dict{UInt64,Int}, wds::Dict{Tuple{String,Int},Int}, seq::Vector{UInt64},
                                 title::AbstractString, body::AbstractString; trigrams::Bool = true, words::Bool = true)
    empty!(tri)
    empty!(wds)
    for (text, tflag, uflag) in ((title, FUZZY_TERM_TITLE, FUZZY_TERM_TITLE_UNACCENT), (body, FUZZY_TERM_BODY, FUZZY_TERM_BODY_UNACCENT))
        text = String(text)
        u = isascii(text) ? text : fuzzy_unaccent(text)
        # (a text with nothing to unaccent gives both its terms at once)
        both = u == text
        for (t, tf, wf) in (both ? ((text, tflag | uflag, FUZZY_TERM_WORD | FUZZY_TERM_WORD_UNACCENT),) :
                                   ((text, tflag, FUZZY_TERM_WORD), (u, uflag, FUZZY_TERM_WORD_UNACCENT)))
            if trigrams
                for c in fuzzy_trigram_codes!(empty!(seq), t)
                    tri[c] = get(tri, c, 0) | tf
                end
            end
            if words
                for w in fuzzy_levenshtein_words(t)
                    k = (lowercase(first(w, 255)), length(w))
                    wds[k] = get(wds, k, 0) | wf
                end
            end
        end
    end
    tri, wds
end

"""
Replace the fuzzy side table's rows of these index entries (rows of `id, content_type_id, title, body`) with the terms
of their title and body, of these kinds, and take the markers of the other kinds out.
"""
function write_entry_terms!(entries, kinds::Vector{String}; delete::Bool = true)
    tt = Juango.qname(INDEX_TERM_TABLE)
    if delete
        for part in Iterators.partition(entries, 500)
            Juango.execute("DELETE FROM $tt WHERE entry IN (" * join(fill("?", length(part)), ", ") * ")", Any[e[:id] for e in part])
        end
    end
    isempty(kinds) && return set_fuzzy_terms_complete!(kinds)
    trigrams, words = FUZZY_TERMS_TRIGRAMS in kinds, FUZZY_TERMS_WORDS in kinds
    # (MySQL: a JSON array, which JSON_TABLE takes apart; SQLite: the rows' values in the statement, which SQLite reads
    # faster than json_each takes them apart, #467)
    json = Juango.backend() isa Juango.MySQLBackend
    io = IOBuffer()
    ps = Any[]
    n = 0
    tri, wds, seq = Dict{UInt64,Int}(), Dict{Tuple{String,Int},Int}(), UInt64[]
    for e in entries
        title, body = e[:title], e[:body]
        fuzzy_entry_term_codes!(tri, wds, seq, title isa AbstractString ? title : "", body isa AbstractString ? body : ""; trigrams, words)
        for (code, flags) in tri
            # (a trigram's characters are letters and digits, lowercased, and spaces: nothing to escape in JSON or SQL)
            a, b, c = fuzzy_trigram_chars(code)
            if json
                print(io, n == 0 ? '[' : ',', '[', e[:id], ',', e[:content_type_id], ",\"", a, b, c, "\",0,", flags, ']')
            else
                print(io, n == 0 ? '(' : ",(", e[:id], ',', e[:content_type_id], ",'", a, b, c, "',0,", flags, ')')
            end
            n += 1
        end
        for ((term, len), flags) in wds
            if json
                print(io, n == 0 ? '[' : ',', '[', e[:id], ',', e[:content_type_id], ',')
                write_json_string(io, term)
                print(io, ',', len, ',', flags, ']')
            else
                print(io, n == 0 ? '(' : ",(", e[:id], ',', e[:content_type_id], ',')
                # (a word with a quote, a backslash, a control character or bytes that aren't UTF-8 as a parameter)
                if all(c -> c >= ' ' && c != '\'' && c != '\\' && isvalid(c), term)
                    print(io, '\'', term, '\'')
                else
                    print(io, '?')
                    push!(ps, term)
                end
                print(io, ',', len, ',', flags, ')')
            end
            n += 1
            # (at most 500 parameters a statement)
            length(ps) >= 500 && (insert_term_rows!(tt, io, ps, json); n = 0)
        end
        # (a megabyte of rows at a time)
        position(io) > 1_000_000 && (insert_term_rows!(tt, io, ps, json); n = 0)
    end
    n > 0 && insert_term_rows!(tt, io, ps, json)
    # (the other kinds' markers out after the terms: a rebuild's pending marker put in meanwhile goes too)
    set_fuzzy_terms_complete!(kinds)
end

"A string as JSON text."
function write_json_string(io::IO, s::AbstractString)
    print(io, '"')
    for c in s
        if c == '"' || c == '\\'
            print(io, '\\', c)
        elseif c < ' '
            print(io, "\\u", string(UInt32(c); base = 16, pad = 4))
        else
            print(io, c)
        end
    end
    print(io, '"')
end

"""
Insert the rows written to `io` into the fuzzy side table, and empty it (and `ps`). On MySQL (`json`) a JSON array, its
closing bracket still to come, of `[entry, ctype, term, word_length, flags]`: one parameter, the JSON, that JSON_TABLE
takes apart (with a parameter per value, binding them took most of the indexing's time). On SQLite the rows' VALUES,
with `ps` the parameters of the words that couldn't be written as they are.
"""
function insert_term_rows!(tt, io::IOBuffer, ps::Vector{Any}, json::Bool)
    if json
        print(io, ']')
        Juango.execute("INSERT INTO $tt (entry, ctype, term, word_length, flags) SELECT j.entry, j.ctype, j.term, j.word_length, j.flags FROM " *
                       "JSON_TABLE(?, '\$[*]' COLUMNS(entry BIGINT PATH '\$[0]', ctype INT PATH '\$[1]', term VARCHAR(255) PATH '\$[2]', " *
                       "word_length INT PATH '\$[3]', flags INT PATH '\$[4]')) AS j", Any[String(take!(io))])
    else
        Juango.execute("INSERT INTO $tt (entry, ctype, term, word_length, flags) VALUES " * String(take!(io)), copy(ps))
        empty!(ps)
    end
    nothing
end

# (The side table's lookup index, the model's `cmssearch_term_lookup`: a full rebuild drops it while it fills the table,
# and makes it again from the rows, sorted at once, which costs less than keeping it up to date row by row. #467)
const TERM_LOOKUP_INDEX = "cmssearch_term_lookup"
const TERM_LOOKUP_COLUMNS = ("word_length", "term", "ctype", "flags", "entry")

"""
Whether the side table's lookup index may be dropped and made here: on SQLite, whose DDL is transactional (a rebuild
in a transaction that fails gets it back with the rollback), and on MySQL outside a transaction (DDL would commit it).
"""
term_index_ddl_ok() = !(Juango.backend() isa Juango.MySQLBackend && Juango.in_atomic())

"Whether the side table's lookup index is there."
function term_lookup_index_exists()
    rows = if Juango.backend() isa Juango.MySQLBackend
        Juango.execute("SELECT 1 AS x FROM information_schema.statistics WHERE table_schema = DATABASE() AND table_name = ? AND index_name = ? LIMIT 1",
                       Any[INDEX_TERM_TABLE, TERM_LOOKUP_INDEX])
    else
        Juango.execute("SELECT 1 AS x FROM sqlite_master WHERE type = 'index' AND name = ?", Any[TERM_LOOKUP_INDEX])
    end
    !isempty(rows)
end
"Drop the side table's lookup index (SQLite, MySQL), if it's there."
function drop_term_lookup_index!()
    term_lookup_index_exists() || return nothing
    Juango.execute("DROP INDEX " * Juango.qname(TERM_LOOKUP_INDEX) *
                   (Juango.backend() isa Juango.MySQLBackend ? " ON " * Juango.qname(INDEX_TERM_TABLE) : ""))
    nothing
end
"Make the side table's lookup index (SQLite, MySQL) if it isn't there: after a rebuild, or one that failed or was killed."
function ensure_term_lookup_index!()
    Juango.backend() isa Juango.PostgresBackend && return nothing
    term_lookup_index_exists() && return nothing
    Juango.execute("CREATE INDEX " * Juango.qname(TERM_LOOKUP_INDEX) * " ON " * Juango.qname(INDEX_TERM_TABLE) * " (" *
                   join((Juango.qname(c) for c in TERM_LOOKUP_COLUMNS), ", ") * ")")
    nothing
end

"""
    rebuild_entry_terms!(kinds = fuzzy_kept_kinds(); only_missing = false, begun = false)

Rebuild the fuzzy side table from the index entries there, keeping these kinds of terms, and mark it whole (on SQLite
and MySQL; the side table's migration runs it, and `update_index` fills in, `only_missing`, the entries it didn't
index again, its rebuild `begun` by `begin_entry_terms_rebuild!` when it started).
"""
function rebuild_entry_terms!(kinds::Vector{String} = fuzzy_kept_kinds(); only_missing::Bool = false, begun::Bool = false)
    Juango.backend() isa Juango.PostgresBackend && return nothing
    Juango.table_exists(Juango.backend(), INDEX_TERM_TABLE) || return nothing
    tt = Juango.qname(INDEX_TERM_TABLE)
    t = Juango.qname(INDEX_TABLE)
    if !only_missing
        # (MySQL deletes row by row: outside a transaction, TRUNCATE, which would commit one, empties it at once, the
        # markers too, which begin_entry_terms_rebuild! puts back)
        Juango.execute(Juango.backend() isa Juango.MySQLBackend && !Juango.in_atomic() && !begun ? "TRUNCATE TABLE $tt" :
                       "DELETE FROM $tt WHERE entry <> 0")
    end
    begun || begin_entry_terms_rebuild!(kinds)
    # (filling the whole table: without the lookup index, made at the end, as update_index's rebuild)
    only_missing || isempty(kinds) || term_index_ddl_ok() && drop_term_lookup_index!()
    if !isempty(kinds)
        last = 0
        missing_sql = only_missing ? " AND NOT EXISTS (SELECT 1 FROM $tt x WHERE x.entry = ie.id)" : ""
        while true          # (a thousand entries at a time)
            rows = Juango.execute("SELECT ie.id, ie.content_type_id, ie.title, ie.body FROM $t ie WHERE ie.id > ?$missing_sql ORDER BY ie.id LIMIT 1000", Any[last])
            isempty(rows) && break
            # (not in a transaction of its own: on MySQL the migration's DDL has ended the one it runs in)
            write_entry_terms!(rows, kinds; delete = only_missing)
            last = rows[end][:id]
        end
    end
    # (the lookup index there before a search may read the table: update_index's rebuild dropped it)
    term_index_ddl_ok() && ensure_term_lookup_index!()
    finish_entry_terms_rebuild!(kinds)
end

"""
`fuzzy_candidate_rows(b, q, cts)`: the index entries (of these content types) a Fuzzy query could match, as rows of
`object_id, title, body, title_norm`, by the side table (the reasoning is above); `nothing` when it can't narrow them,
or narrowing them costs more than it saves (`fuzzy_prefilter_pays`), and every entry is scored.
"""
function fuzzy_candidate_rows(b::IndexedSearchBackend, q::Fuzzy, cts)
    get(b.params, "FUZZY_PREFILTER", true) === false && return nothing
    threshold = fuzzy_threshold(b)
    threshold > 0 || return nothing
    # (the table there, holding the terms of the search's kind whole)
    fuzzy_terms_ready(b) && fuzzy_terms_complete(fuzzy_term_kind(b)) || return nothing
    s = q.unaccent ? fuzzy_unaccent(q.query_string) : q.query_string
    tt = Juango.qname(INDEX_TERM_TABLE)
    few = false             # (whether the candidates are known to be few: below)
    if fuzzy_algorithm(b) == "levenshtein"
        flag = q.unaccent ? FUZZY_TERM_WORD_UNACCENT : FUZZY_TERM_WORD
        lq, qlen = FuzzyLevenshteinQuery(s), length(s)
        words, lengths = Set{String}(), Set{Int}()
        for row in Juango.execute("SELECT DISTINCT term, word_length FROM $tt WHERE word_length > 0 AND ctype IN ($cts) AND (flags & $flag) <> 0")
            term, len = String(row[:term]), Int(row[:word_length])
            # (as fuzzy_word_levenshtein_similarity scores the word; one that can't pass by its length alone isn't compared)
            m = 0
            for c in term
                m += 1
                length(lq.word) < m && resize!(lq.word, m)
                lq.word[m] = c
            end
            denom = max(len, qlen, 1)
            1.0 - abs(m - length(lq.chars)) / denom >= threshold || continue
            if 1.0 - fuzzy_levenshtein!(lq.prev, lq.cur, lq.word, m, lq.chars) / denom >= threshold
                push!(words, term)
                push!(lengths, len)
            end
        end
        length(words) > FUZZY_PREFILTER_MAX_TERMS && return nothing
        isempty(words) && return Any[]
        # (the entries with one of the words at one of the lengths: those with a passing pair among them)
        ps = Any[words...]
        sub = "SELECT DISTINCT entry FROM $tt WHERE word_length IN (" * join(sort!(collect(lengths)), ", ") * ") AND term IN (" *
              join(fill("?", length(ps)), ", ") * ") AND ctype IN ($cts) AND (flags & $flag) <> 0"
    else
        tf, bf = q.unaccent ? (FUZZY_TERM_TITLE_UNACCENT, FUZZY_TERM_BODY_UNACCENT) : (FUZZY_TERM_TITLE, FUZZY_TERM_BODY)
        a = collect(fuzzy_trigram_set(s))
        na = length(a)
        k = findfirst(i -> i / na >= threshold, 1:na)
        (na == 0 || k === nothing) && return nothing
        ps = Any[a...]
        terms = "word_length = 0 AND term IN (" * join(fill("?", na), ", ") * ") AND ctype IN ($cts) AND (flags & $(tf | bf)) <> 0"
        if FUZZY_PREFILTER_PROBE[]
            # (a query whose trigrams most entries have, "the": counting them per entry costs more than it saves, #472)
            S, N = fuzzy_term_rows(tt, terms, ps, cts)
            fuzzy_prefilter_pays(S, N, na, k) || return nothing
            # (at most S / k candidates)
            few = S / k < N / 2
        end
        sub = "SELECT entry FROM $tt WHERE $terms GROUP BY entry HAVING SUM(CASE WHEN (flags & $tf) <> 0 THEN 1 ELSE 0 END) >= $k" *
              " OR SUM(CASE WHEN (flags & $bf) <> 0 THEN 1 ELSE 0 END) >= $k"
    end
    t = Juango.qname(INDEX_TABLE)
    # (MariaDB, with `id IN (...)` or a join, reads every entry of the types and looks each up among the candidates,
    # which costs less than looking them up by key when they're many, more when few: the candidates first, then their
    # entries by key (STRAIGHT_JOIN) when there are at most half as many, #472)
    Juango.backend() isa Juango.MySQLBackend && !few &&
        return Juango.execute("SELECT object_id, title, body, title_norm FROM $t WHERE content_type_id IN ($cts) AND id IN ($sub)", ps)
    # (SQLite's CROSS JOIN keeps the order too)
    order = Juango.backend() isa Juango.MySQLBackend ? "STRAIGHT_JOIN" : "CROSS JOIN"
    Juango.execute("SELECT ie.object_id, ie.title, ie.body, ie.title_norm FROM ($sub) c $order $t ie WHERE ie.id = c.entry AND ie.content_type_id IN ($cts)", ps)
end

# (whether fuzzy_candidate_rows weighs counting the query's trigrams per entry against scoring every entry: the tests turn
# it off, to compare the two ways)
const FUZZY_PREFILTER_PROBE = Ref(true)

"""
    fuzzy_prefilter_pays(S, N, na, k) -> Bool

Whether narrowing a trigram Fuzzy search by the side table pays (#472): it reads the side table's rows of the query's
trigrams, `S` of them (`fuzzy_term_rows`), and counts them per entry, then fetches and scores the candidates;
without it every entry (`N` of the searched types) is fetched and scored. At least `C = (S - (k - 1) N) / (na - k + 1)`
entries have `k` of the `na` trigrams (each entry has each trigram once, at most), so the candidates are many when `S`
is: it doesn't pay when `S / 25 + C >= N` (counting a row of the side table per entry costs a 25th of fetching and
scoring an entry, or less: 0.13 against 5 µs on SQLite, 0.3 against 6 on MariaDB). On SQLite `S` is counted (a fifth of
the cost of counting per entry); on MySQL, where that costs more, estimated by the optimizer (EXPLAIN: InnoDB looks the
ranges up in the index: exactly for a few pages, and for more MariaDB's estimate is twice the rows, so an estimate over
10,000 is halved; one too low only narrows as before). Either way only which entries are scored differs, not the
results.
"""
fuzzy_prefilter_pays(S::Real, N::Real, na::Int, k::Int) = S / 25 + (S - (k - 1) * N) / (na - k + 1) < N

"""
    fuzzy_term_rows(tt, terms, ps, cts) -> (S, N)

The side table's rows of a query's trigrams (`terms`, its parameters `ps`), and the index entries of the searched types:
counted on SQLite, estimated on MySQL (`fuzzy_prefilter_pays`).
"""
function fuzzy_term_rows(tt, terms, ps, cts)
    t = Juango.qname(INDEX_TABLE)
    if Juango.backend() isa Juango.MySQLBackend
        # (the driver gives EXPLAIN's rows as text)
        rows(v) = v isa Real ? Float64(v) : v isa AbstractString ? something(tryparse(Float64, v), 0.0) : 0.0
        est(sql, p) = sum((rows(r[:rows]) for r in Juango.execute("EXPLAIN " * sql, p)); init = 0.0)
        s = est("SELECT COUNT(*) FROM $tt WHERE $terms", ps)
        s > 10_000 && (s /= 2)
        n = est("SELECT COUNT(*) FROM $t WHERE content_type_id IN ($cts)", Any[])
    else
        r = Juango.execute("SELECT (SELECT COUNT(*) FROM $tt WHERE $terms) AS s, (SELECT COUNT(*) FROM $t WHERE content_type_id IN ($cts)) AS n", ps)[1]
        s, n = Float64(r[:s]), Float64(r[:n])
    end
    (s, n)
end

# --- fuzzy search on PostgreSQL (django-modelsearch's _build_fuzzy_queryset) -----------------------------------------

const DEFAULT_FUZZY_SIMILARITY_THRESHOLD = 0.3
const DEFAULT_FUZZY_PREFIX_BOOST = 0.0
const DEFAULT_FUZZY_ALGORITHM = "trigram"

"`FUZZY_SIMILARITY_THRESHOLD`: how similar (0 to 1) a Fuzzy match must be (0.3)."
fuzzy_threshold(b::IndexedSearchBackend) = Float64(get(b.params, "FUZZY_SIMILARITY_THRESHOLD", DEFAULT_FUZZY_SIMILARITY_THRESHOLD))
"`FUZZY_PREFIX_BOOST`: how much more (`1 + boost` times) a title starting with the query ranks (0)."
fuzzy_prefix_boost(b::IndexedSearchBackend) = Float64(get(b.params, "FUZZY_PREFIX_BOOST", DEFAULT_FUZZY_PREFIX_BOOST))
"`FUZZY_ALGORITHM`: \"trigram\" (pg_trgm's word similarity) or \"levenshtein\" (fuzzystrmatch's distance per word)."
fuzzy_algorithm(b::IndexedSearchBackend) = string(get(b.params, "FUZZY_ALGORITHM", DEFAULT_FUZZY_ALGORITHM))

# (the words of a text: split at whitespace and hyphens, so "lave-vaisselle" is two)
const FUZZY_WORD_SPLIT = raw"E'[\\s\\-]+'"

"""
The similarity of the query to the closest word of a text column (django-modelsearch's WordLevenshteinSimilarity): one
less the words' least Levenshtein distance over the longer of that word's and the query's lengths. It takes the query
twice as parameters.
"""
function pg_word_levenshtein_sql(field, q, qlen)
    words = "unnest(regexp_split_to_array($field::text, $FUZZY_WORD_SPLIT)) AS word"
    dist = "levenshtein(SUBSTR(LOWER(word)::varchar(255), 1, 255), $q)"
    "(1.0 - (SELECT MIN($dist)::double precision FROM $words WHERE LENGTH(word) > 0) / " *
    "GREATEST((SELECT LENGTH(word) FROM $words WHERE LENGTH(word) > 0 ORDER BY $dist ASC LIMIT 1)::double precision, $(repr(Float64(qlen))), 1.0))"
end

"""
    pg_fuzzy_sql(b, q; operators = false) -> (match, its parameters, rank, its parameters)

A Fuzzy query as SQL over an index entry (`ie`). The match: the title's or the body's similarity at least the threshold,
the title's first (short, so the body's often isn't computed); with `operators`, by trigrams, as pg_trgm's `<%`
(`word_similarity(a, b) >= pg_trgm.word_similarity_threshold`), which its GIN indexes narrow, the setting the threshold
(`with_search_queryset`'s, #472: it compared `GREATEST` of both, computing both for every entry of the types). The rank
weights the title's by the entry's title_norm and boosts titles starting with the query.
"""
function pg_fuzzy_sql(b::PostgresSearchBackend, q::Fuzzy; operators::Bool = false)
    s = q.query_string
    title, body = q.unaccent ? ("f_unaccent(ie.title_text)", "f_unaccent(ie.body_text)") : ("ie.title_text", "ie.body_text")
    if fuzzy_algorithm(b) == "levenshtein"
        qv = q.unaccent ? "LOWER(f_unaccent(CAST(? AS TEXT)))" : "CAST(? AS TEXT)"
        qp = q.unaccent ? s : lowercase(s)
        tsim, bsim = pg_word_levenshtein_sql(title, qv, length(s)), pg_word_levenshtein_sql(body, qv, length(s))
        tps, bps = Any[qp, qp], Any[qp, qp]
    else
        qv = q.unaccent ? "f_unaccent(CAST(? AS TEXT))" : "CAST(? AS TEXT)"
        tsim, bsim = "word_similarity($qv, $title)", "word_similarity($qv, $body)"
        tps, bps = Any[s], Any[s]
    end
    thr = repr(fuzzy_threshold(b))
    m = operators && fuzzy_algorithm(b) != "levenshtein" ? "($qv <% $title OR $qv <% $body)" : "(($tsim) >= $thr OR ($bsim) >= $thr)"
    rank = "GREATEST(($tsim) * ie.title_norm, $bsim)"
    rank_ps = Any[tps..., bps...]
    pb = fuzzy_prefix_boost(b)
    if pb > 0
        rank = "($rank) * (CASE WHEN ie.title_text ILIKE ? THEN $(repr(1.0 + pb)) ELSE 1.0 END)"
        push!(rank_ps, Juango.escape_like(s) * "%")
    end
    m, Any[tps..., bps...], rank, rank_ps
end

"""
Whether a Fuzzy search on PostgreSQL matches by pg_trgm's operators (`pg_fuzzy_sql`): by trigrams, its threshold one
`pg_trgm.word_similarity_threshold` takes (0 to 1).
"""
pg_trgm_operators(b::PostgresSearchBackend) = fuzzy_algorithm(b) != "levenshtein" && 0.0 < fuzzy_threshold(b) <= 1.0

const PG_TRGM_THRESHOLD = "pg_trgm.word_similarity_threshold"

"""
`f()` with pg_trgm's word similarity threshold set to the backend's, in a transaction (`set_config(..., true)`, as SET
LOCAL), for `pg_fuzzy_sql`'s operators; set back after, in an enclosing transaction. (A query that fails rolls the
setting back with the savepoint.)
"""
function with_pg_trgm_threshold(f, b::PostgresSearchBackend)
    Juango.atomic() do
        old = Juango.execute("SELECT current_setting('$PG_TRGM_THRESHOLD', true) AS v, set_config('$PG_TRGM_THRESHOLD', ?, true) AS x",
                             Any[repr(fuzzy_threshold(b))])[1][:v]
        out = f()
        if old isa AbstractString && !isempty(old)
            Juango.execute("SELECT set_config('$PG_TRGM_THRESHOLD', ?, true) AS x", Any[String(old)])
        else
            # (not set before: pg_trgm's default, now that it's loaded)
            Juango.execute("SELECT set_config('$PG_TRGM_THRESHOLD', COALESCE((SELECT boot_val FROM pg_settings WHERE name = '$PG_TRGM_THRESHOLD'), '0.6'), true) AS x")
        end
        out
    end
end

"""
A PostgreSQL error from a Fuzzy search as a NotSupportedError saying which extension is missing (django-modelsearch's
`_handle_missing_postgres_extension`); anything else rethrown.
"""
function pg_missing_extension_error(e)
    msg = lowercase(sprint(showerror, e))
    if occursin("does not exist", msg)
        (occursin("similarity", msg) || occursin("<%", msg)) &&
            throw(Juango.NotSupportedError("Fuzzy search requires the PostgreSQL pg_trgm extension. Enable it by running: julia manage.jl enable_trigram"))
        occursin("levenshtein", msg) &&
            throw(Juango.NotSupportedError("Levenshtein fuzzy search requires the PostgreSQL fuzzystrmatch extension. Enable it by running: julia manage.jl enable_fuzzystrmatch"))
        occursin("unaccent", msg) &&
            throw(Juango.NotSupportedError("Accent-insensitive fuzzy search requires the unaccent extension and f_unaccent() function. Run: julia manage.jl enable_unaccent"))
    end
    throw(e)
end
function do_search(b::PostgresSearchBackend, r::SearchResults)
    try
        with_search_queryset(collect, b, r.compiler, r.start, r.stop, r.score_field)
    catch e
        e isa InterruptException && rethrow()
        pg_missing_extension_error(e)
    end
end
function do_count(b::PostgresSearchBackend, r::SearchResults)
    try
        with_search_queryset(count, b, r.compiler, r.start, r.stop, nothing)
    catch e
        e isa InterruptException && rethrow()
        pg_missing_extension_error(e)
    end
end

# --- the extensions' commands (django-modelsearch's enable_trigram, enable_fuzzystrmatch, enable_unaccent) -----------

function require_postgres_for_extension()
    b = Juango.backend()
    b isa Juango.PostgresBackend ||
        throw(Juango.CommandError("This command only works with PostgreSQL databases. Current database vendor: $(Juango.vendor(b))"))
    nothing
end
function create_pg_extension!(name, io)
    if !isempty(Juango.execute("SELECT 1 AS x FROM pg_extension WHERE extname = ?", Any[name]))
        println(io, "$name extension is already enabled.")
        return nothing
    end
    try
        Juango.execute("CREATE EXTENSION IF NOT EXISTS $name")
    catch e
        e isa InterruptException && rethrow()
        throw(Juango.CommandError("Failed to enable $name extension: $(sprint(showerror, e))\nYou may need superuser privileges to create " *
                                  "extensions. Try running as a database superuser or ask your DBA to run:\n  CREATE EXTENSION IF NOT EXISTS $name;"))
    end
    println(io, "Enabled $name extension.")
    nothing
end

"""
    enable_trigram!(; io = stdout)

Install PostgreSQL's pg_trgm extension and the index's GIN trigram indexes, for `Fuzzy` searches (django-modelsearch's
`enable_trigram` command; the indexes of the unaccented text too, when `f_unaccent` is there).
"""
function enable_trigram!(; io::IO = stdout)
    require_postgres_for_extension()
    create_pg_extension!("pg_trgm", io)
    t = Juango.qname(INDEX_TABLE)
    Juango.execute("CREATE INDEX IF NOT EXISTS cmssearch_title_text_trgm ON $t USING gin (title_text gin_trgm_ops)")
    Juango.execute("CREATE INDEX IF NOT EXISTS cmssearch_body_text_trgm ON $t USING gin (body_text gin_trgm_ops)")
    println(io, "Created accent-sensitive GIN trigram indexes.")
    if !isempty(Juango.execute("SELECT 1 AS x FROM pg_proc WHERE proname = 'f_unaccent'"))
        Juango.execute("CREATE INDEX IF NOT EXISTS cmssearch_title_text_unaccent_trgm ON $t USING gin (f_unaccent(title_text) gin_trgm_ops)")
        Juango.execute("CREATE INDEX IF NOT EXISTS cmssearch_body_text_unaccent_trgm ON $t USING gin (f_unaccent(body_text) gin_trgm_ops)")
        println(io, "Created accent-insensitive GIN trigram indexes.")
    end
    println(io, "\nSetup complete. Fuzzy search is ready.")
    nothing
end
"Install PostgreSQL's fuzzystrmatch extension, for `FUZZY_ALGORITHM = \"levenshtein\"` (django-modelsearch's `enable_fuzzystrmatch`)."
function enable_fuzzystrmatch!(; io::IO = stdout)
    require_postgres_for_extension()
    create_pg_extension!("fuzzystrmatch", io)
    nothing
end
"""
Install PostgreSQL's unaccent extension and the immutable `f_unaccent()` function, for `Fuzzy(q; unaccent = true)`
(django-modelsearch's `enable_unaccent`).
"""
function enable_unaccent!(; io::IO = stdout)
    require_postgres_for_extension()
    create_pg_extension!("unaccent", io)
    Juango.execute(raw"""CREATE OR REPLACE FUNCTION f_unaccent(text) RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS
                         $func$ SELECT public.unaccent('public.unaccent', $1) $func$""")
    println(io, "Created f_unaccent() immutable wrapper function.")
    nothing
end
"The trigram indexes `enable_trigram!` made, dropped (the text fields' migration's reverse)."
function drop_trigram_indexes!()
    Juango.backend() isa Juango.PostgresBackend || return nothing
    for n in ("title_text_trgm", "body_text_trgm", "title_text_unaccent_trgm", "body_text_unaccent_trgm")
        Juango.execute("DROP INDEX IF EXISTS cmssearch_$n")
    end
    nothing
end
