# The database backends with an index (Wagtail's backends.database.sqlite, .postgres and .mysql, now
# django-modelsearch's): the "cmssearch" app's IndexEntry rows, kept up to date as indexed objects are saved and
# deleted, and searched with the database's own full-text search.
#
#   - SQLite: FTS5 (an fts5 table over the entries, triggers keep it in step), ranked by bm25. No stemming.
#   - PostgreSQL: tsvectors weighted by the fields' boosts (A to D), tsqueries, ranked by ts_rank (the title's times
#     its title_norm). `SEARCH_CONFIG` names the text search configuration (else the database's default);
#     autocomplete uses "simple".
#   - MySQL: FULLTEXT indexes searched IN BOOLEAN MODE, ranked by MATCH's relevance. InnoDB's full-text indexes see only
#     committed rows, and leave out stopwords and words shorter than innodb_ft_min_token_size (3).
#
# A search is a filter on the queryset searched (its key among the entries of its model and its multi-table children
# that match), and its relevance an annotation the results are ordered by.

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

"The update_index rebuilder of a database index: stale entries out first, every title_norm refreshed last."
struct IndexRebuilder
    index::Any
end
rebuilder(b::IndexedSearchBackend, idx) = IndexRebuilder(idx)
atomic_rebuild(b::IndexedSearchBackend) = get(b.params, "ATOMIC_REBUILD", false) === true
start_rebuild!(r::IndexRebuilder) = (delete_stale_entries!(r.index.backend); r.index)
finish_rebuild!(r::IndexRebuilder) = refresh_title_norms!(r.index.backend; full = true)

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

function entry_parts(vals, part::Symbol)
    out = Tuple{String,Any}[]
    for (d, v) in vals
        keep = part === :title ? d isa SearchField && d.field_name == "title" :
               part === :body ? d isa SearchField && d.field_name != "title" : d isa AutocompleteField
        keep && push!(out, (v, d isa SearchField ? d.boost : nothing))
    end
    out
end

function index_add_items!(b::IndexedSearchBackend, @nospecialize(T), objs)
    isempty(objs) && return nothing
    isempty(get_search_fields(T)) && return nothing
    ct = Juango.get_for_model(T).id
    t = Juango.qname(INDEX_TABLE)
    ids = String[]
    for obj in objs
        vals = index_values(obj)
        id = Juango.pk_string(obj)
        push!(ids, id)
        tsql, tps = entry_value_sql(b, entry_parts(vals, :title), false)
        bsql, bps = entry_value_sql(b, entry_parts(vals, :body), false)
        asql, aps = entry_value_sql(b, entry_parts(vals, :autocomplete), true)
        conflict = b isa MySQLSearchBackend ?
            " ON DUPLICATE KEY UPDATE title = VALUES(title), body = VALUES(body), autocomplete = VALUES(autocomplete)" :
            " ON CONFLICT (content_type_id, object_id) DO UPDATE SET title = excluded.title, body = excluded.body, autocomplete = excluded.autocomplete"
        Juango.execute("INSERT INTO $t (content_type_id, object_id, title_norm, title, body, autocomplete) VALUES (?, ?, 1.0, $tsql, $bsql, $asql)" * conflict,
                       Any[ct, id, tps..., bps..., aps...])
    end
    refresh_title_norms!(b; ct = ct, ids = ids)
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
    Juango.execute("DELETE FROM $(Juango.qname(INDEX_TABLE)) WHERE content_type_id = ? AND object_id = ?", Any[ct, Juango.pk_string(obj)])
    nothing
end
index_reset!(b::IndexedSearchBackend) = (Juango.execute("DELETE FROM $(Juango.qname(INDEX_TABLE))"); nothing)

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
    for T in get_indexed_models()
        Juango.table_parent(T) === nothing || continue
        cts = descendant_content_type_ids(T)
        existing = Set(Juango.pk_string(o) for o in objects(T))
        for row in Juango.execute("SELECT id, object_id FROM $t WHERE content_type_id IN (" * join(cts, ", ") * ")")
            String(row[:object_id]) in existing || Juango.execute("DELETE FROM $t WHERE id = ?", Any[row[:id]])
        end
    end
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
    vec = join(("COALESCE(ie.$col, ''::tsvector)" for col in cols), " || ")
    score = join(("ts_rank(CAST(? AS float4[]), COALESCE(ie.$col, ''::tsvector), $tsq)" * (col == "title" ? " * ie.title_norm" : "") for col in cols), " + ")
    sps = reduce(vcat, (Any[get_sql_weights(), tps...] for _ in cols))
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

Base.@nospecializeinfer function search_queryset(b::IndexedSearchBackend, c::SearchQueryCompiler, start::Int, stop, score_field)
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
    if !match_all
        m, mps, score_sql, score_ps = compile_search(b, c, q, search_columns(c))
        qs = filter(qs, RawSQL("$key IN (SELECT ie.object_id FROM $t ie WHERE ie.content_type_id IN ($cts) AND ($m))", mps; output = :bool))
    end
    score_name = something(score_field, SEARCH_SCORE)
    if c.order_by_relevance || score_field !== nothing
        expr = match_all ? RawSQL("0.0"; output = :float) :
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
