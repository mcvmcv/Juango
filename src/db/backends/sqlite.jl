# SQLite backend ---------------------------------------------------------------------------------

"""
    SQLiteBackend(path; timeout = 5, transaction_mode = nothing, init_command = "")

The default backend. `path` is a file or `\":memory:\"`. Selected by any
`settings.DATABASE` string without a `scheme://` prefix, or by `sqlite:///path`.

The options are Django's SQLite `OPTIONS` (a Dict setting's `"OPTIONS"`): `timeout`, the seconds a statement waits for
another connection's lock before it fails with "database is locked" (5, as Python's sqlite3); `transaction_mode`,
how a transaction begins (`"DEFERRED"`, `"IMMEDIATE"` or `"EXCLUSIVE"`; `nothing`: a plain `BEGIN`, deferred);
`init_command`, statements run on each new connection (`"PRAGMA synchronous=3; PRAGMA cache_size=2000;"`).
"""
struct SQLiteBackend <: DatabaseBackend
    path::String
    timeout::Float64
    transaction_mode::Union{Nothing,String}
    init_command::String
    function SQLiteBackend(path::AbstractString; timeout::Real = 5, transaction_mode = nothing, init_command = "", alias = "default")
        mode = transaction_mode === nothing || transaction_mode === false || transaction_mode == "" ? nothing : uppercase(string(transaction_mode))
        mode === nothing || mode in SQLITE_TRANSACTION_MODES ||
            throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']['transaction_mode'] is improperly configured to " *
                                       "'$transaction_mode'. Use one of $(join(("'$m'" for m in SQLITE_TRANSACTION_MODES), ", ")), or None."))
        timeout >= 0 || throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']['timeout'] must be a number of seconds >= 0, not $timeout"))
        new(String(path), Float64(timeout), mode, init_command === nothing ? "" : String(init_command))
    end
end
const SQLITE_TRANSACTION_MODES = ("DEFERRED", "EXCLUSIVE", "IMMEDIATE")
"The OPTIONS a SQLite database setting takes (Django's)."
const SQLITE_OPTIONS = ("timeout", "transaction_mode", "init_command")

function backend_with_options(b::SQLiteBackend, opts::AbstractDict; alias = "default")
    kw = Dict{Symbol,Any}()
    for (k, v) in pairs(opts)
        string(k) in SQLITE_OPTIONS ||
            throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS'] has an unknown option '$k' for SQLite (it takes $(join(SQLITE_OPTIONS, ", ")))"))
        kw[Symbol(k)] = v
    end
    SQLiteBackend(b.path; timeout = get(kw, :timeout, b.timeout), transaction_mode = get(kw, :transaction_mode, b.transaction_mode),
                  init_command = get(kw, :init_command, b.init_command), alias = alias)
end

vendor(::SQLiteBackend) = "SQLite"

function open_connection(b::SQLiteBackend)
    db = b.path == ":memory:" ? SQLite.DB() : SQLite.DB(b.path)
    # a lock held by another connection (a second process, manage.jl, db_worker) is waited for, as Django's timeout
    SQLite.busy_timeout(db, round(Int, b.timeout * 1000))
    if b.path != ":memory:"
        SQLite.execute(db, "PRAGMA journal_mode=WAL")
    end
    # foreign keys are enforced, as Django's (#260); the ORM does the on_delete cascades itself, and the
    # keys are checked when a transaction commits (DEFERRABLE INITIALLY DEFERRED, defer_foreign_keys)
    SQLite.execute(db, "PRAGMA foreign_keys=ON")
    register_sqlite_functions!(db)                  # juango_datepart, juango_trunc (datefunctions.jl)
    register_sqlite_extras!(db)                     # LPAD, MD5, math, REGEXP, STDDEV ... (functions.jl)
    for cmd in split(b.init_command, ';')           # (Django's init_command: pragmas, say)
        cmd = strip(cmd)
        isempty(cmd) || SQLite.execute(db, cmd)
    end
    db
end

begin_sql(b::SQLiteBackend) = b.transaction_mode === nothing ? "BEGIN" : "BEGIN " * b.transaction_mode

close_connection(::SQLiteBackend, db) = (forget_sqlite_stmts!(db); DBInterface.close!(db))

# Prepared statements kept per connection, by their SQL: preparing (parsing and planning) took about a third of a small
# query's time. One is taken out while it runs, so a query run inside another (or on another task) prepares its own;
# it goes back reset (its read lock released), and one that failed is closed. SQLite re-prepares a kept statement
# itself after a schema change. A connection keeps at most SQLITE_STMTS_MAX (SQL with values in it would fill it).
const SQLITE_STMTS = IdDict{Any,Dict{String,Any}}()
const SQLITE_STMTS_LOCK = ReentrantLock()
const SQLITE_STMTS_MAX = 256

function take_sqlite_stmt(db, sql::String)
    st = lock(SQLITE_STMTS_LOCK) do
        c = get(SQLITE_STMTS, db, nothing)
        c === nothing ? nothing : pop!(c, sql, nothing)
    end
    st === nothing ? DBInterface.prepare(db, sql) : st
end

function give_sqlite_stmt(db, sql::String, st)
    full = lock(SQLITE_STMTS_LOCK) do
        c = get!(() -> Dict{String,Any}(), SQLITE_STMTS, db)
        length(c) >= SQLITE_STMTS_MAX && return true
        haskey(c, sql) && return true            # (one prepared meanwhile is kept)
        c[sql] = st
        false
    end
    full && DBInterface.close!(st)
    nothing
end

function forget_sqlite_stmts!(db)
    c = lock(() -> pop!(SQLITE_STMTS, db, nothing), SQLITE_STMTS_LOCK)
    c === nothing || foreach(st -> (try DBInterface.close!(st) catch end), values(c))
    nothing
end

function sqlite_run(db, sql, params, collect_rows::Bool)
    s = String(sql)
    stmt = take_sqlite_stmt(db, s)
    rows = Dict{Symbol,Any}[]
    ok = false
    try
        q = DBInterface.execute(stmt, params)
        collect_rows && sqlite_collect!(rows, q)
        DBInterface.close!(q)                    # (resets the statement: done with, or not read to the end)
        ok = true
    finally
        ok ? give_sqlite_stmt(db, s, stmt) : DBInterface.close!(stmt)
    end
    rows
end

# (a function barrier: the query's type isn't known where it's made, and iterating it there boxed each row)
function sqlite_collect!(rows::Vector{Dict{Symbol,Any}}, q::Q) where {Q}
    for r in q
        d = Dict{Symbol,Any}()
        for n in propertynames(r)
            v = getproperty(r, n)
            d[n] = v === missing ? nothing : v
        end
        push!(rows, d)
    end
    rows
end

# iterator(): the statement stepped a chunk at a time, as Django's fetchmany (its own statement, not a cached one; SQLite
# doesn't isolate it from writes on the same connection meanwhile)
mutable struct SQLiteRowStream
    stmt::Any
    q::Any
    state::Any              # nothing before the first row, then iterate's state; :done after the last
end
function open_row_stream(::SQLiteBackend, db, sql, params; hold::Bool = false, server_side::Bool = true)
    stmt = DBInterface.prepare(db, String(sql))
    q = try
        DBInterface.execute(stmt, params)
    catch
        DBInterface.close!(stmt)
        rethrow()
    end
    SQLiteRowStream(stmt, q, nothing)
end
keeps_connection(::SQLiteBackend, ::SQLiteRowStream) = true
function next_rows!(::SQLiteBackend, db, h::SQLiteRowStream, n::Int)
    rows = Dict{Symbol,Any}[]
    h.state === :done && return rows
    h.state = sqlite_collect_n!(rows, h.q, h.state, n)
    rows
end
# (a function barrier, as sqlite_collect!)
function sqlite_collect_n!(rows::Vector{Dict{Symbol,Any}}, q::Q, st, n::Int) where {Q}
    while length(rows) < n
        it = st === nothing ? iterate(q) : iterate(q, st)
        it === nothing && return :done
        r, st = it
        d = Dict{Symbol,Any}()
        for nm in propertynames(r)
            v = getproperty(r, nm)
            d[nm] = v === missing ? nothing : v
        end
        push!(rows, d)
    end
    st
end
function close_row_stream!(::SQLiteBackend, db, h::SQLiteRowStream)
    try
        DBInterface.close!(h.q)
    finally
        DBInterface.close!(h.stmt)
    end
    nothing
end

driver_rows(::SQLiteBackend, db, sql, params) = sqlite_run(db, sql, params, true)
driver_rowcount(::SQLiteBackend, db, sql, params) =
    (sqlite_run(db, sql, params, false); Int(SQLite.C.sqlite3_changes(db.handle)))
driver_insert_id(::SQLiteBackend, db, sql, params) =
    (sqlite_run(db, sql, params, false); Int(SQLite.last_insert_rowid(db)))

function translate_error(::SQLiteBackend, e)
    e isa SQLite.SQLiteException || return e
    m = e.msg
    occursin(r"UNIQUE constraint failed|NOT NULL constraint failed|FOREIGN KEY constraint failed|CHECK constraint failed", m) ?
        IntegrityError(m) : e
end

# SQLite has no native bool/date types: store 0/1 and ISO-8601 text.
adapt_param(::SQLiteBackend, x::Bool) = Int(x)
adapt_param(::SQLiteBackend, x::Vector{UInt8}) = x
adapt_param(::SQLiteBackend, x::DateTime) = Dates.format(x, "yyyy-mm-ddTHH:MM:SS.sss")
adapt_param(::SQLiteBackend, x::Date) = string(x)

function column_type(::SQLiteBackend, kind::Symbol, max_length)
    (kind in INT_KINDS || kind in (:bool, :fk, :duration)) && return "INTEGER"
    kind === :float && return "REAL"
    kind === :citext && return "TEXT COLLATE NOCASE"
    kind === :tsvector && return "TEXT"              # (full-text search vectors are PostgreSQL's: the column holds text)
    kind === :binary && return "BLOB"
    kind === :decimal && return "DECIMAL"      # NUMERIC affinity: compares as numbers
    "TEXT"
end

encode_duration(::SQLiteBackend, us::Integer) = us
regex_sql(::SQLiteBackend, col, pattern, icase::Bool) = ("$col REGEXP ?", Any[(icase ? "(?i)" : "") * pattern])   # regexp() is registered
regex_expr_sql(::SQLiteBackend, col, e, icase::Bool) = icase ? "$col REGEXP ('(?i)' || $e)" : "$col REGEXP $e"
duration_param_sql(::SQLiteBackend) = "?"

autoincrement_pk(b::SQLiteBackend, int = :bigint; name = "id") = quote_name(b, name) * " INTEGER PRIMARY KEY AUTOINCREMENT"

sql_literal(::SQLiteBackend, p::Bool) = p ? "1" : "0"
inline_foreign_keys(::SQLiteBackend) = true   # SQLite can't add constraints to an existing table
# (keys of tables created before #260 aren't DEFERRABLE: deferred in each transaction instead)
schema_atomic(f, b::SQLiteBackend) = lock(() -> sqlite_schema_atomic(f), DB_LOCK)    # (whether a transaction is open: #335)
function sqlite_schema_atomic(f)
    outside = commit_holder().depth == 0        # (PRAGMA foreign_keys can't change inside a transaction)
    # (#341, as Django's: inside a transaction with the keys enforced, a table rebuild's DROP TABLE would run the foreign
    # keys' ON DELETE actions on the rows that point at it)
    !outside && only(values(first(execute("PRAGMA foreign_keys")))) == 1 && throw(NotSupportedError(
        "SQLite schema editor cannot be used while foreign key constraint checks are enabled. Make sure to disable them " *
        "before entering a transaction.atomic() context because SQLite does not support disabling them in the middle of " *
        "a multi-statement transaction."))
    outside && execute("PRAGMA foreign_keys = OFF")
    try
        atomic(() -> (r = f(); check_foreign_keys(); r))
    finally
        outside && execute("PRAGMA foreign_keys = ON")
    end
end
function schema_nonatomic(f, ::SQLiteBackend)
    commit_holder().depth == 0 || return f()        # (in a transaction already: the keys can't change)
    execute("PRAGMA foreign_keys = OFF")
    try
        r = f(); check_foreign_keys(); r
    finally
        execute("PRAGMA foreign_keys = ON")
    end
end
"Raise `IntegrityError` for rows whose foreign key points at nothing (SQLite's `PRAGMA foreign_key_check`)."
function check_foreign_keys()
    bad = execute("PRAGMA foreign_key_check")
    isempty(bad) && return
    r = bad[1]
    throw(IntegrityError("The row in table '$(r[:table])' with primary key '$(r[:rowid])' has an invalid foreign key: it refers to " *
                         "table '$(r[:parent])', which has no such row ($(length(bad)) row$(length(bad) == 1 ? "" : "s") in all)."))
end
after_begin!(::SQLiteBackend) = (SQLite.execute(connection(), "PRAGMA defer_foreign_keys = ON"); nothing)
can_alter_table(::SQLiteBackend) = false      # no ALTER COLUMN; migrations rebuild the table

function limit_offset_sql(::SQLiteBackend, limit, offset)
    (limit === nothing && offset == 0) && return ""
    " LIMIT $(something(limit, -1)) OFFSET $offset"     # SQLite needs LIMIT before OFFSET
end

# LIKE is case-insensitive for ASCII in SQLite, so case-sensitive lookups use instr/substr.
lookup_sql(::SQLiteBackend, ::Val{:contains}, col, v) = ("instr($col, ?) > 0", Any[string(v)])
lookup_sql(::SQLiteBackend, ::Val{:startswith}, col, v) = ("substr($col, 1, ?) = ?", Any[length(string(v)), string(v)])
function lookup_sql(b::SQLiteBackend, ::Val{:endswith}, col, v)
    s = string(v)
    isempty(s) ? (sql_true(b), Any[]) : ("substr($col, -?) = ?", Any[length(s), s])
end

# ... and so, with an expression for the value, do the case-sensitive ones (the column comes first,
# then the expression as many times as it appears)
function expr_lookup_sql(b::SQLiteBackend, lookup::String, col, e)
    lookup == "contains" && return ("instr($col, $e) > 0", 1)
    lookup == "startswith" && return ("substr($col, 1, length($e)) = $e", 2)
    lookup == "endswith" && return ("(substr($col, -length($e)) = $e OR length($e) = 0)", 3)
    invoke(expr_lookup_sql, Tuple{DatabaseBackend,String,Any,Any}, b, lookup, col, e)
end

supports_index_method(::SQLiteBackend, m::Symbol) = m === :btree

table_exists(::SQLiteBackend, table) =
    !isempty(execute("SELECT name FROM sqlite_master WHERE type='table' AND name=?", [table]))
table_columns(b::SQLiteBackend, table) =
    # (table_xinfo: generated columns too, which table_info leaves out; hidden = 1 is a virtual table's hidden column)
    [String(r[:name]) for r in execute("PRAGMA table_xinfo($(quote_name(b, table)))") if r[:hidden] != 1]

# SQLAlchemy-style URLs: sqlite:///relative.db, sqlite:////absolute/path.db, sqlite:///:memory:
function sqlite_from_url(url)
    m = match(r"^sqlite:///(.+)$"i, url)
    m === nothing && throw(ImproperlyConfigured("SQLite URLs look like sqlite:///relative.db or sqlite:////absolute/path.db, got '$url'"))
    SQLiteBackend(String(m.captures[1]))
end
register_backend!("sqlite", sqlite_from_url)

supports_insert_returning(::SQLiteBackend) = true            # SQLite 3.35+

# A Decimal literal (Value, a Case's then) as a number: bound as text, it would compare as text.
# (REAL, not NUMERIC: CAST('3.0' AS NUMERIC) is the integer 3, and F(:integer) / 3 would divide as integers)
value_sql(::SQLiteBackend, v::Decimal) = ("CAST(? AS REAL)", Any[v])
