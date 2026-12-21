# Database layer -------------------------------------------------------------------------------
#
# Everything above this file (the ORM, sessions, auth, admin) talks to the database
# through a `DatabaseBackend`. A backend owns three things:
#
#   1. the driver: opening connections and running statements,
#   2. the SQL dialect: quoting, column types, lookups, LIMIT, inserts that return ids,
#   3. introspection used by `migrate()`.
#
# SQL is written by hand. The ORM builds statements with `?` placeholders. Before a
# statement runs, the backend rewrites them with `placeholder(b, i)`, skipping
# placeholders inside quoted strings and identifiers. Raw `execute(sql, params)` works
# the same way, so `?` is portable across backends.
#
# To add a backend, subtype `DatabaseBackend`, implement the "driver" methods, override
# whatever dialect methods differ from the defaults, and register a URL scheme:
#
#     register_backend!("postgresql", url -> PostgresBackend(url))
#
# After that, `configure!(DATABASE = "postgresql://user@host/db")` selects it.

"Supertype of all database backends. See `src/db.jl` for the interface."
abstract type DatabaseBackend end

"Raised for constraint violations (unique, foreign key, not null) on every backend."
struct IntegrityError <: Exception
    msg::String
end
Base.showerror(io::IO, e::IntegrityError) = print(io, "IntegrityError: ", e.msg)

"Raised when `settings.DATABASE` cannot be mapped to a backend."
struct ImproperlyConfigured <: Exception
    msg::String
end
Base.showerror(io::IO, e::ImproperlyConfigured) = print(io, "ImproperlyConfigured: ", e.msg)

# --- backend registry ---------------------------------------------------------------------

const BACKEND_SCHEMES = Dict{String,Any}()

"""
    register_backend!(scheme, constructor)

Map a URL scheme (`\"postgresql\"`) to a function `url::String -> DatabaseBackend`.
"""
register_backend!(scheme::AbstractString, f) = (BACKEND_SCHEMES[lowercase(scheme)] = f; nothing)

const PLANNED_BACKENDS = Dict(
    "postgres" => "PostgreSQL support is planned (https://github.com/mcvmcv/Juango/issues/2)",
    "postgresql" => "PostgreSQL support is planned (https://github.com/mcvmcv/Juango/issues/2)",
)

"""
    backend_from_setting(x) -> DatabaseBackend

Interpret `settings.DATABASE`: a backend instance is used as-is, a string with a
`scheme://` prefix is looked up with `register_backend!`, and any other string is a
SQLite file path (or `\":memory:\"`).
"""
backend_from_setting(b::DatabaseBackend) = b
# A database setting may also be a Dict, as Django's DATABASES entries: "URL" (a path, URL or backend, as above),
# "TIME_ZONE" (with USE_TZ, the time zone a database without time zone support keeps its datetimes in) and
# "OPTIONS" (the backend's: SQLite's timeout, transaction_mode and init_command; PostgreSQL's and MySQL's isolation_level,
# SSL, socket, init_command, pool, ...: see SQLiteBackend, PostgresBackend, MySQLBackend), "CONN_MAX_AGE" and
# "CONN_HEALTH_CHECKS" (this database's, else the global settings) and "DISABLE_SERVER_SIDE_CURSORS".
function backend_from_setting(d::AbstractDict; alias = "default")
    b = backend_from_setting(db_setting_url(d))
    opts = db_setting_option(d, :OPTIONS)
    opts === nothing || isempty(opts) ? b : backend_with_options(b, opts; alias = alias)
end
"The backend with a Dict setting's \"OPTIONS\" applied (a backend that takes none refuses them)."
backend_with_options(b::DatabaseBackend, opts; alias = "default") =
    opts isa AbstractDict ? throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']: $(vendor(b)) takes no OPTIONS (give them in its URL)")) :
                            throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS'] must be a Dict, not $(typeof(opts))"))

"A database setting's path, URL or backend (a Dict setting's \"URL\")."
db_setting_url(s) = s
function db_setting_url(d::AbstractDict)
    u = db_setting_option(d, :URL)
    u === nothing && throw(ImproperlyConfigured("a database setting given as a Dict needs a \"URL\" (a path, a URL or a DatabaseBackend)"))
    u
end
"Whether two database settings name the same database (only a Dict setting's options differ)."
same_database(a, b) = (a isa AbstractDict || b isa AbstractDict) &&
    (try isequal(db_setting_url(a), db_setting_url(b)) catch; false end) &&
    isequal(something(db_setting_option(a, :OPTIONS), Dict()), something(db_setting_option(b, :OPTIONS), Dict()))
"An option of a database setting given as a Dict (`nothing` when it isn't one, or doesn't give it)."
db_setting_option(s, key) = nothing
db_setting_option(d::AbstractDict, key) = get(d, string(key), get(d, Symbol(key), nothing))
"The setting with another URL (a Dict setting's other options kept)."
db_setting_with_url(s, url) = url
function db_setting_with_url(d::AbstractDict, url)
    c = Dict{Any,Any}(k => v for (k, v) in pairs(d) if string(k) != "URL")
    c["URL"] = url
    c
end
function backend_from_setting(s::AbstractString)
    m = match(r"^([A-Za-z][A-Za-z0-9+.-]*)://", s)
    m === nothing && return SQLiteBackend(String(s))
    scheme = lowercase(m.captures[1])
    f = get(BACKEND_SCHEMES, scheme, nothing)
    if f === nothing
        hint = get(PLANNED_BACKENDS, scheme, "Registered schemes: " * join(sort(collect(keys(BACKEND_SCHEMES))), ", "))
        throw(ImproperlyConfigured("no database backend for '$scheme://'. $hint"))
    end
    f(String(s))
end
backend_from_setting(x) = throw(ImproperlyConfigured("settings.DATABASE must be a path, a URL or a DatabaseBackend, got $(typeof(x))"))
# (for the settings check: what's wrong with a DATABASE value, without connecting)
database_setting_issue(::DatabaseBackend) = nothing
function database_setting_issue(s::AbstractString)
    isempty(strip(s)) && return "empty; give a file path, a URL (postgresql://...) or a backend"
    m = match(r"^([A-Za-z][A-Za-z0-9+.-]*)://", s)
    m === nothing && return nothing
    scheme = lowercase(m.captures[1])
    haskey(BACKEND_SCHEMES, scheme) ? nothing : "no database backend for '$scheme://'. " *
        get(PLANNED_BACKENDS, scheme, "Registered schemes: " * join(sort(collect(keys(BACKEND_SCHEMES))), ", "))
end
function database_setting_issue(d::AbstractDict)
    u = db_setting_option(d, :URL)
    u === nothing && return "a Dict setting needs a \"URL\" (a path, a URL or a DatabaseBackend)"
    bad = [string(k) for k in keys(d) if !(string(k) in DB_SETTING_KEYS)]
    isempty(bad) || return "unknown option$(length(bad) > 1 ? "s" : "") $(join(repr.(bad), ", ")) (a Dict setting takes $(join(("\"$k\"" for k in DB_SETTING_KEYS), ", ")))"
    age = db_setting_option(d, :CONN_MAX_AGE)
    age === nothing || (age isa Real && age >= 0) || return "CONN_MAX_AGE must be a number of seconds >= 0 (or nothing), not $(repr(age))"
    hc = db_setting_option(d, :CONN_HEALTH_CHECKS)
    hc === nothing || hc isa Bool || return "CONN_HEALTH_CHECKS must be true or false, not $(repr(hc))"
    t = db_setting_option(d, :TEST)
    if t !== nothing
        t isa AbstractDict || return "TEST must be a Dict, not $(typeof(t))"
        badt = [string(k) for k in keys(t) if !(string(k) in DB_TEST_KEYS)]
        isempty(badt) || return "unknown TEST option$(length(badt) > 1 ? "s" : "") $(join(repr.(badt), ", ")) (TEST takes $(join(DB_TEST_KEYS, ", ")))"
        m = get(t, "MIGRATE", get(t, :MIGRATE, true))
        m isa Bool || return "TEST MIGRATE must be true or false, not $(repr(m))"
        deps = get(t, "DEPENDENCIES", get(t, :DEPENDENCIES, String[]))
        deps isa Union{AbstractVector,Tuple} || return "TEST DEPENDENCIES must be a list of database aliases, not $(typeof(deps))"
    end
    opts = db_setting_option(d, :OPTIONS)
    if opts !== nothing && !(opts isa AbstractDict && isempty(opts))
        u isa AbstractString && database_setting_issue(u) !== nothing && return database_setting_issue(u)
        e = try
            backend_from_setting(d); nothing
        catch err
            err isa ImproperlyConfigured || rethrow()
            err
        end
        e === nothing || return e.msg
    end
    tz = db_setting_option(d, :TIME_ZONE)
    tz === nothing || (tz isa AbstractString && TimeZones.istimezone(tz)) || return "TIME_ZONE $(repr(tz)) is not a time zone"
    database_setting_issue(u)
end
"The keys a database setting given as a Dict may have."
const DB_SETTING_KEYS = ("URL", "TIME_ZONE", "OPTIONS", "CONN_MAX_AGE", "CONN_HEALTH_CHECKS", "DISABLE_SERVER_SIDE_CURSORS", "TEST")
"The keys of a database setting's \"TEST\" (Django's; see `setup_test_database`)."
const DB_TEST_KEYS = ("NAME", "MIGRATE", "TEMPLATE", "CHARSET", "COLLATION", "MIRROR", "DEPENDENCIES")
database_setting_issue(x) = "must be a path, a URL or a DatabaseBackend, not $(typeof(x))"

# --- driver interface (every backend implements these) -----------------------------------

"Open and return a new driver connection."
function open_connection end
"Close a driver connection."
function close_connection end
"Run a statement whose SQL already uses this backend's placeholders; return rows as `Vector{Dict{Symbol,Any}}` with `NULL` as `nothing`."
function driver_rows end
"Run a statement and return the number of rows it changed."
function driver_rowcount end
"Run an INSERT (built with `insert_sql`) and return the new primary key."
function driver_insert_id end

"Convert driver exceptions to Juango ones (`IntegrityError`). Return `e` unchanged if unknown."
translate_error(::DatabaseBackend, e) = e

# --- dialect (defaults follow standard SQL; override where a database differs) ------------

"Name for logs and error messages."
vendor(b::DatabaseBackend) = string(nameof(typeof(b)))

"The `i`-th (1-based) parameter placeholder."
placeholder(::DatabaseBackend, i::Int) = "?"

"Quote an identifier."
quote_name(::DatabaseBackend, s) = "\"" * replace(string(s), "\"" => "\"\"") * "\""

"Convert a Julia value to something the driver can bind."
adapt_param(::DatabaseBackend, ::Nothing) = missing
adapt_param(::DatabaseBackend, x::SafeString) = x.s
adapt_param(::DatabaseBackend, x::Symbol) = string(x)
adapt_param(::DatabaseBackend, x::AbstractString) = String(x)
adapt_param(::DatabaseBackend, x::UUID) = string(x)
adapt_param(::DatabaseBackend, x::Decimal) = string(x)
adapt_param(::DatabaseBackend, x::Dates.Time) = time_string(x)
adapt_param(::DatabaseBackend, x::Vector{UInt8}) = "\\x" * bytes2hex(x)      # bytea's hex input (SQLite and MySQL bind bytes)
adapt_param(b::DatabaseBackend, x::Duration) = encode_duration(b, duration_us(x))
"A duration as a parameter: an interval literal (PostgreSQL), else microseconds."
encode_duration(::DatabaseBackend, us::Integer) = "$us microseconds"
"SQL for a duration parameter, cast so the database knows its type."
duration_param_sql(::DatabaseBackend) = "CAST(? AS INTERVAL)"
adapt_param(::DatabaseBackend, x) = x

"Column type for an ORM field kind (`:int`, `:bool`, `:fk`, `:float`, `:datetime`, `:date`, `:char`, `:text`, ...)."
function column_type(::DatabaseBackend, kind::Symbol, max_length)
    kind in (:int, :posint) && return "INTEGER"
    kind in (:bigint, :posbigint, :fk) && return "BIGINT"
    kind in (:smallint, :possmallint) && return "SMALLINT"
    kind === :bool && return "BOOLEAN"
    kind === :float && return "DOUBLE PRECISION"
    kind === :datetime && return settings.USE_TZ ? "TIMESTAMP WITH TIME ZONE" : "TIMESTAMP"
    kind === :date && return "DATE"
    kind === :json && return "JSONB"
    kind === :hstore && return "HSTORE"
    kind === :uuid && return "UUID"
    kind === :citext && return "CITEXT"
    kind === :tsvector && return "TSVECTOR"
    kind === :intrange && return "INT8RANGE"
    kind === :daterange && return "DATERANGE"
    kind === :datetimerange && return "TSRANGE"
    kind === :decimalrange && return "NUMRANGE"
    kind === :decimal && return "NUMERIC"
    kind === :time && return "TIME"
    kind === :binary && return "BYTEA"
    kind === :ipaddress && return "INET"
    kind === :duration && return "INTERVAL"
    max_length === nothing ? "TEXT" : "VARCHAR($max_length)"
end
"Column type of a decimal (NUMERIC(p, s) by default; a plain NUMERIC, of any precision, without them)."
decimal_column_type(::DatabaseBackend, max_digits, decimal_places) =
    max_digits === nothing ? "NUMERIC" : "NUMERIC($max_digits, $decimal_places)"
"Whether a DecimalField may leave out max_digits and decimal_places (Django's `supports_no_precision_decimalfield`)."
supports_no_precision_decimalfield(::DatabaseBackend) = true

"Column type of an array of `of` values."
array_column_type(b::DatabaseBackend, of, max_length) = column_type(b, of === :string ? :char : of, max_length) * "[]"

"Statements a column needs before it can be created (e.g. `CREATE EXTENSION citext`)."
column_prereqs(::DatabaseBackend, kind::Symbol) = String[]

"Definition of the auto-incrementing `id` primary key column."
autoincrement_pk(b::DatabaseBackend, int = :bigint; name = "id") = quote_name(b, name) * " " * column_type(b, int, nothing) * " GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY"
"Whether positive integer fields get `CHECK (col >= 0)` (MySQL uses UNSIGNED columns instead)."
positive_check(::DatabaseBackend) = true
"Drop the CHECK (col >= 0) of a positive integer column, named `cname` when it was made (PostgreSQL's: found by its column, #344)."
drop_positive_check_sql(b::DatabaseBackend, table, col, cname) = "ALTER TABLE $(quote_name(b, table)) DROP CONSTRAINT IF EXISTS $cname"
"PostgreSQL's name for an inline `CHECK` on one column."
positive_check_name(table, col) = first(string(table, "_", col, "_check"), 63)

"SQL literal for a value that has already been through `adapt_param` (used in DEFAULT clauses)."
function sql_literal(b::DatabaseBackend, p)
    (p === missing || p === nothing) && return "NULL"
    p isa Bool && return p ? "TRUE" : "FALSE"
    p isa Number && return string(p)
    sql_string_literal(b, string(p))
end

"""
A string as an SQL literal, quotes doubled. (MySQL/MariaDB would also treat a backslash as an escape
character, but Juango's connections set NO_BACKSLASH_ESCAPES.) Prefer parameters: this is for SQL
that can't take them (DDL, keys written into a query).
"""
sql_string_literal(::DatabaseBackend, s::AbstractString) = "'" * replace(s, "'" => "''") * "'"
sql_string_literal(s::AbstractString) = sql_string_literal(backend(), s)

"An INSERT statement; `cols` are already quoted. An empty `cols` inserts a row of defaults."
function insert_sql(b::DatabaseBackend, table, cols::Vector{String}; returning = "id")
    isempty(cols) && return "INSERT INTO $table DEFAULT VALUES"
    "INSERT INTO $table (" * join(cols, ", ") * ") VALUES (" * join(fill("?", length(cols)), ", ") * ")"
end

"Whether `INSERT ... RETURNING` works (bulk_create uses it to learn the new ids)."
supports_insert_returning(::DatabaseBackend) = false

"Called after an INSERT with an explicit id, so the id generator moves past it."
sync_sequence(::DatabaseBackend, table, col = "id") = nothing

"""
Whether foreign keys are declared inside CREATE TABLE (`true`, SQLite) or added afterwards
with `foreign_key_sql` once every table exists (`false`, the default). Adding them afterwards
lets tables reference each other in any order.
"""
inline_foreign_keys(::DatabaseBackend) = false

"ALTER TABLE statement adding a foreign key constraint. Arguments are unquoted names."
function foreign_key_sql(b::DatabaseBackend, table, col, reftable, refcol = "id"; on_delete = nothing)
    name = constraint_name(table, col, "fk", reftable, refcol)
    "ALTER TABLE $(quote_name(b, table)) ADD CONSTRAINT $(quote_name(b, name)) FOREIGN KEY ($(quote_name(b, col))) " *
    "REFERENCES $(quote_name(b, reftable)) ($(quote_name(b, refcol)))" * on_delete_clause(b, on_delete) * " DEFERRABLE INITIALLY DEFERRED"
end
"A foreign key's ` ON DELETE ...` clause for a database-side on_delete (`:CASCADE`, `:SET_NULL`, `:SET_DEFAULT`), else nothing (#228)."
on_delete_clause(b::DatabaseBackend, d) = d === nothing ? "" : " ON DELETE " * replace(string(d), "_" => " ")

"A constraint or index name of at most 63 bytes (Postgres's limit), stable across runs."
function constraint_name(parts...)
    s = join(string.(parts), "_")
    ncodeunits(s) <= 63 && return s
    h = bytes2hex(SHA.sha256(s))[1:8]
    first(s, 54) * "_" * h
end

"""
Whether `ALTER TABLE` can drop and alter columns. When `false` (SQLite), migrations rebuild
the table instead (create a copy, move the rows, swap).
"""
can_alter_table(::DatabaseBackend) = true

"Change a column's type."
alter_column_type_sql(b::DatabaseBackend, table, col, ty) =
    "ALTER TABLE $(quote_name(b, table)) ALTER COLUMN $(quote_name(b, col)) TYPE $ty"

"Names of the foreign key constraints on a column (needed to drop them)."
foreign_key_names(::DatabaseBackend, table, col) = String[]

"LIMIT/OFFSET clause (with leading space), or an empty string."
function limit_offset_sql(::DatabaseBackend, limit, offset)
    s = limit === nothing ? "" : " LIMIT $limit"
    offset > 0 && (s *= " OFFSET $offset")
    s
end


"Whether the database supports an index method (`:btree`, `:gin`)."
supports_index_method(::DatabaseBackend, m::Symbol) = m in (:btree, :gin, :gist, :brin, :spgist, :hash, :bloom)

"Wrap a subquery used as `x IN (subquery)` (MySQL needs a derived table)."
in_subquery(::DatabaseBackend, sql) = sql
"Type name for CAST(x AS ...)."
cast_type(b::DatabaseBackend, kind::Symbol) = column_type(b, kind, nothing)
"SQL function for the length of text in characters."
length_function(::DatabaseBackend) = "LENGTH"
"A column inside CREATE INDEX (MySQL needs a prefix length for text)."
index_column(b::DatabaseBackend, c) = quote_name(b, c.name)
"DROP INDEX statement."
drop_index_stmt(b::DatabaseBackend, table, name) = "DROP INDEX IF EXISTS " * quote_name(b, name)

"Expression for random ordering."
random_function(::DatabaseBackend) = "RANDOM()"

"Always-false and always-true conditions."
sql_false(::DatabaseBackend) = "1 = 0"
sql_true(::DatabaseBackend) = "1 = 1"

"""
    lookup_sql(b, Val(lookup), col, value) -> (sql, params)

SQL for the string and date lookups whose spelling differs between databases:
`iexact contains icontains startswith istartswith endswith iendswith` (date parts: datefunctions.jl).
`col` is the qualified, quoted column. The comparison lookups (`exact`, `gt`, `in`, ...)
are standard SQL and are built by the ORM directly.
"""
lookup_sql(b::DatabaseBackend, ::Val{:iexact}, col, v) = ("LOWER($col) = LOWER(?)", Any[string(v)])
lookup_sql(b::DatabaseBackend, ::Val{:contains}, col, v) = (like_sensitive_sql(b, col, "?"), Any["%" * escape_like(string(v)) * "%"])
lookup_sql(b::DatabaseBackend, ::Val{:icontains}, col, v) = ("LOWER($col) LIKE ? ESCAPE '\\'", Any["%" * escape_like(lowercase(string(v))) * "%"])
lookup_sql(b::DatabaseBackend, ::Val{:startswith}, col, v) = (like_sensitive_sql(b, col, "?"), Any[escape_like(string(v)) * "%"])
lookup_sql(b::DatabaseBackend, ::Val{:istartswith}, col, v) = ("LOWER($col) LIKE ? ESCAPE '\\'", Any[escape_like(lowercase(string(v))) * "%"])
lookup_sql(b::DatabaseBackend, ::Val{:endswith}, col, v) = (like_sensitive_sql(b, col, "?"), Any["%" * escape_like(string(v))])
lookup_sql(b::DatabaseBackend, ::Val{:iendswith}, col, v) = ("LOWER($col) LIKE ? ESCAPE '\\'", Any["%" * escape_like(lowercase(string(v)))])

escape_like(s) = replace(s, "\\" => "\\\\", "%" => "\\%", "_" => "\\_")

"""
    expr_lookup_sql(b, lookup, col, e) -> (sql, uses)

A string lookup (`contains`, `istartswith`, ...) whose value is an expression `e` (compiled SQL)
rather than a string: `uses` is how many times `e` appears (after `col`), so its parameters can be
repeated. LIKE's wildcards in `e`'s value are escaped in SQL, as Django does (#198).
"""
function expr_lookup_sql(b::DatabaseBackend, lookup::String, col, e)
    esc = "REPLACE(REPLACE(REPLACE($e, '\\', '\\\\'), '%', '\\%'), '_', '\\_')"
    pre, post = lookup in ("contains", "icontains") ? ("'%' || ", " || '%'") :
                lookup in ("startswith", "istartswith") ? ("", " || '%'") : ("'%' || ", "")
    pat = "($pre$esc$post)"
    insensitive = startswith(lookup, "i")
    insensitive ? (like_insensitive_sql(b, col, pat), 1) : (like_sensitive_sql(b, col, pat), 1)
end
like_sensitive_sql(::DatabaseBackend, col, pat) = "$col LIKE $pat ESCAPE '\\'"
like_insensitive_sql(::DatabaseBackend, col, pat) = "LOWER($col) LIKE LOWER($pat) ESCAPE '\\'"

"A column as text, for a text lookup on a column that isn't (PostgreSQL needs the cast; the others convert)."
text_cast(::DatabaseBackend, col) = col
text_cast(b::DatabaseBackend, col, kind::Symbol) = text_cast(b, col)

"The `regex` / `iregex` lookups (PostgreSQL's `~` and `~*`)."
regex_sql(::DatabaseBackend, col, pattern, icase::Bool) = ("$col $(icase ? "~*" : "~") ?", Any[pattern])
"The regex lookups with an expression (compiled SQL `e`) for the pattern (#198)."
regex_expr_sql(::DatabaseBackend, col, e, icase::Bool) = "$col $(icase ? "~*" : "~") $e"

# transactions
begin_sql(::DatabaseBackend) = "BEGIN"
commit_sql(::DatabaseBackend) = "COMMIT"
rollback_sql(::DatabaseBackend) = "ROLLBACK"
savepoint_sql(b::DatabaseBackend, name) = "SAVEPOINT " * quote_name(b, name)
release_savepoint_sql(b::DatabaseBackend, name) = "RELEASE SAVEPOINT " * quote_name(b, name)
rollback_savepoint_sql(b::DatabaseBackend, name) = "ROLLBACK TO SAVEPOINT " * quote_name(b, name)
"""
    schema_atomic(f)

Run schema changes in a transaction. On SQLite, which alters a table by rebuilding it (dropping
the old one, which its foreign keys object to), the keys are off for it and checked before it
commits, as Django's schema editor does: an `IntegrityError` names a row left pointing at nothing.
"""
schema_atomic(f) = schema_atomic(f, backend())
schema_atomic(f, ::DatabaseBackend) = atomic(f)
"""
    schema_nonatomic(f)

Run schema changes outside a transaction (a migration with `atomic = false`): on SQLite the foreign keys are still off
for it and checked at the end, as Django's schema editor with `atomic=False`.
"""
schema_nonatomic(f) = schema_nonatomic(f, backend())
schema_nonatomic(f, ::DatabaseBackend) = f()

"Run after a transaction begins, on its connection and not counted as a query (SQLite: defer its foreign key checks to the commit)."
after_begin!(::DatabaseBackend) = nothing

# introspection (used by `migrate`)
"Whether a table exists."
function table_exists end
"Column names of an existing table."
function table_columns end

"""
Rewrite `?` placeholders as `placeholder(b, i)`, leaving `?` inside '…' strings,
\"…\" / `…` identifiers, `--` comments and `/* */` comments untouched.
"""
function rewrite_placeholders(b::DatabaseBackend, sql::AbstractString)
    placeholder(b, 1) == "?" && return String(sql)
    n = Ref(0)
    replace_placeholders(() -> placeholder(b, n[] += 1), sql)
end
"`sql` with each `?` placeholder (outside quotes and comments) replaced by `next()`."
function replace_placeholders(next, sql::AbstractString)
    s = String(sql)
    occursin('?', s) || return s
    # The characters that matter (quotes, comments, ?) are ASCII, so scan bytes and copy runs.
    cu = codeunits(s)
    len = length(cu)
    io = IOBuffer(; sizehint = len + 16)
    start = 1                       # first byte not yet copied
    i = 1
    @inbounds while i <= len
        c = cu[i]
        if c == UInt8('\'') || c == UInt8('"') || c == UInt8('`')
            j = i + 1                # skip to the closing quote (a doubled quote re-enters next round)
            while j <= len && cu[j] != c
                j += 1
            end
            i = j + 1
        elseif c == UInt8('-') && i < len && cu[i+1] == UInt8('-')
            j = i + 2
            while j <= len && cu[j] != UInt8('\n')
                j += 1
            end
            i = j + 1
        elseif c == UInt8('/') && i < len && cu[i+1] == UInt8('*')
            j = i + 2
            while j < len && !(cu[j] == UInt8('*') && cu[j+1] == UInt8('/'))
                j += 1
            end
            i = j + 2
        elseif c == UInt8('?')
            write(io, view(cu, start:i-1))
            print(io, next())
            i += 1
            start = i
        else
            i += 1
        end
    end
    start <= len && write(io, view(cu, start:len))
    take_string!(io)
end

# --- connection state ---------------------------------------------------------------------
#
# Backends that support pooling (PostgreSQL, MySQL) keep a pool of connections: a statement
# borrows one and gives it back, and a transaction keeps one for its whole duration, so tasks
# run queries in parallel and one task's transaction is invisible to the others until it
# commits. SQLite keeps a single connection behind a lock (one writer at a time anyway).

const DB_LOCK = ReentrantLock()

"Whether the backend uses a connection pool (otherwise one shared connection)."
supports_pooling(::DatabaseBackend) = false
"Cheap local check that a connection is still open (no round trip)."
connection_usable(::DatabaseBackend, conn) = true
"A round trip to check a connection works (before reusing one that sat idle)."
ping(::DatabaseBackend, conn) = true

mutable struct PooledConnection
    conn::Any
    created::Float64
    last_used::Float64
end

mutable struct ConnectionPool
    backend::DatabaseBackend
    idle::Vector{PooledConnection}
    total::Int
    lock::ReentrantLock
    freed::Threads.Condition       # (on `lock`) notified when a connection is returned or closed
end
ConnectionPool(b::DatabaseBackend, idle::Vector{PooledConnection}, total::Int, lk::ReentrantLock) =
    ConnectionPool(b, idle, total, lk, Threads.Condition(lk))

struct PoolTimeout <: Exception
    msg::String
end
Base.showerror(io::IO, e::PoolTimeout) = print(io, "PoolTimeout: ", e.msg)

# --- databases by alias -------------------------------------------------------------------------
#
# `DATABASES = Dict("default" => ..., "replica" => ...)` names several databases; without it,
# `DATABASE` is the "default" one. Each alias has its own backend, connection (or pool) and
# transaction depth. Queries go to the task's current alias: `using_db("replica") do ... end`,
# a queryset's `using_db(qs, "replica")`, the database an object was loaded from, or the
# DATABASE_ROUTERS' choice, else "default".

"A callback registered with `on_commit`, at transaction depth `level`."
struct CommitHook
    level::Int
    f::Any
    robust::Bool
end

"Connection state of one database alias."
mutable struct DatabaseState
    alias::String
    setting::Any
    backend::DatabaseBackend
    conn::Any                                  # the single connection of non-pooled backends
    depth::Int                                 # transaction depth of non-pooled backends
    pool::Union{Nothing,ConnectionPool}
    hooks::Vector{CommitHook}                  # on_commit callbacks of non-pooled backends
    manual::Bool                               # set_autocommit(false): a transaction open outside atomic blocks
end
DatabaseState(alias, setting, backend, conn, depth, pool) =
    DatabaseState(alias, setting, backend, conn, depth, pool, CommitHook[], false)
const DB_STATES = Dict{String,DatabaseState}()
# A copy of DB_STATES that's replaced, never changed, whenever DB_STATES changes: every query looks
# its database up here without taking DB_LOCK (or building the settings again).
const DB_STATES_SNAPSHOT = Ref(Dict{String,DatabaseState}())
publish_db_states!() = (DB_STATES_SNAPSHOT[] = copy(DB_STATES); nothing)

"The configured databases: alias => setting (`DATABASES`, with `DATABASE` as \"default\")."
function database_settings()
    out = Dict{String,Any}()
    d = get(settings, :DATABASES, nothing)
    d === nothing || for (k, v) in pairs(d)
        out[string(k)] = v
    end
    haskey(out, "default") || (out["default"] = settings.DATABASE)
    out
end

"The task's current database alias."
current_alias() = get(task_local_storage(), :juango_db_alias, "default")::String
"Whether a `using_db(alias) do ... end` block chose the database for this task."
db_pinned() = haskey(task_local_storage(), :juango_db_alias)

"Run `f()` with `alias` as the current database (`nothing` leaves it as it is)."
function with_db(f, alias)
    alias === nothing && return f()
    a = string(alias)
    a == current_alias() && db_pinned() && return f()
    task_local_storage(f, :juango_db_alias, a)
end

"""
    using_db(alias) do ... end

Run the block against database `alias` (a key of `DATABASES`): every query, save and
transaction in it, unless a queryset or object says otherwise.
"""
using_db(f::Function, alias) = with_db(f, string(alias))

# --- routers ---------------------------------------------------------------------------------

"""
Database routers, listed in `DATABASE_ROUTERS`, decide where queries go. A router is any
value; define methods of these functions for its type, returning an alias, or `nothing` to
leave the decision to the next router (and finally to "default"):

    struct PrimaryReplica end
    Juango.db_for_read(::PrimaryReplica, ::Type) = "replica"
    Juango.db_for_write(::PrimaryReplica, ::Type) = "default"
    Juango.allow_relation(::PrimaryReplica, a, b) = true
    Juango.allow_migrate(::PrimaryReplica, db, app_label; model = nothing) = db == "default"

    configure!(DATABASES = Dict("default" => "postgresql://...", "replica" => "postgresql://..."),
               DATABASE_ROUTERS = [PrimaryReplica()])

A router that needs the object at hand (Django's hints) defines the three-argument form instead:
`hints` is a NamedTuple, `(instance = obj,)` when an object is saved, deleted, or related to another,
else empty. With no router's answer, an object's operations stay on the database it came from.

    Juango.db_for_write(::Sharding, T, hints) = haskey(hints, :instance) ? shard_of(hints.instance) : nothing
"""
db_for_read(router, model) = nothing
db_for_read(router, model, hints) = db_for_read(router, model)
"See `db_for_read`."
db_for_write(router, model) = nothing
db_for_write(router, model, hints) = db_for_write(router, model)
"Whether objects `a` and `b` may be related (`nothing`: no opinion). See `db_for_read`."
allow_relation(router, a, b) = nothing
"""
Whether migrations of `app_label` (or `model`) run on database `db` (`nothing`: no opinion). See `db_for_read`.
A migration operation's `hints` (`RunSQL(sql; hints = (...))`) come as more keywords, to a method that takes them:
`Juango.allow_migrate(::R, db, app; model = nothing, kw...) = get(kw, :analytics, false) ? db == "analytics" : nothing`.
"""
allow_migrate(router, db, app_label; model = nothing) = nothing

routers() = get(settings, :DATABASE_ROUTERS, Any[])
function ask_routers(f, args...; kw...)
    for r in routers()
        a = f(r, args...; kw...)
        a === nothing || return a
    end
    nothing
end
"The routers' database for reading (`route_read`) or writing (`route_write`) model `T`; `instance`: the object at hand (Django's hint), whose database is the fallback."
route_read(T; instance = nothing) = route_with(db_for_read, T, instance)
route_write(T; instance = nothing) = route_with(db_for_write, T, instance)
function route_with(f, T, instance)
    hints = instance === nothing ? (;) : (instance = instance,)
    string(something(ask_routers(f, T, hints), instance === nothing ? nothing : instance_db(instance), "default"))
end
function migrate_allowed(db, app; model = nothing, hints...)
    isempty(hints) && return something(ask_routers(allow_migrate, db, app; model = model), true)
    for r in routers()       # (an operation's hints, to the routers whose allow_migrate takes them)
        a = hasmethod(allow_migrate, Tuple{typeof(r),Any,Any}, Tuple(keys(hints))) ?
            allow_migrate(r, db, app; model = model, hints...) : allow_migrate(r, db, app; model = model)
        a === nothing || return a
    end
    true
end

"""
The database for an operation on model `T` when nothing more specific says: the enclosing
`using_db` block, else the routers. `nothing` means "stay on the current database".
"""
routed_db(T, write::Bool) = db_pinned() || isempty(routers()) ? nothing : write ? route_write(T) : route_read(T)

"The state of database `alias`, set up (no connection opened) on first use or after its setting changed."
function db_state(alias::AbstractString = current_alias())
    st = get(DB_STATES_SNAPSHOT[], alias, nothing)      # settings changes drop changed states (below)
    st === nothing ? db_state_slow(alias) : st
end
"""
The test mirrors (Django's TEST MIRROR) while `setup_test_database` has them set up: alias => the alias it mirrors,
whose database state (its connection or pool, and on SQLite its transaction) the mirror shares.
"""
const TEST_MIRRORS = Dict{String,String}()

function db_state_slow(alias::AbstractString)
    lock(DB_LOCK) do
        target = get(TEST_MIRRORS, alias, nothing)
        if target !== nothing && target != alias
            st = db_state_slow(target)
            DB_STATES[alias] = st
            publish_db_states!()
            return st
        end
        confs = database_settings()
        haskey(confs, alias) || throw(ImproperlyConfigured("no database '$alias' in DATABASES (have: $(join(sort(collect(keys(confs))), ", ")))"))
        s = confs[alias]
        st = get(DB_STATES, alias, nothing)
        if st !== nothing && !isequal(st.setting, s) && same_database(s, st.setting)
            st.setting = s                      # only a Dict setting's options (TIME_ZONE) changed
        elseif st === nothing || !isequal(st.setting, s)
            st === nothing || close_state!(st)
            st = DB_STATES[alias] = DatabaseState(alias, s, s isa AbstractDict ? backend_from_setting(s; alias) : backend_from_setting(s), nothing, 0, nothing)
            publish_db_states!()
        end
        st
    end
end

"The backend of the current database (no connection is opened)."
backend() = db_state().backend

"""
    db_timezone(alias = current_alias()) -> TimeZone or nothing

The time zone database `alias` keeps datetimes in, with USE_TZ, when its setting gives a "TIME_ZONE"
(Django's `DATABASES[alias]["TIME_ZONE"]`) and the database has no time zone support of its own (SQLite,
MySQL); `nothing`: UTC. PostgreSQL converts aware values itself, so there it changes nothing stored. A
TIME_ZONE without USE_TZ is refused, as Django's.
"""
function db_timezone(alias::AbstractString = current_alias())
    st = db_state(alias)
    tz = db_setting_option(st.setting, :TIME_ZONE)
    tz === nothing && return nothing
    settings.USE_TZ || throw(ImproperlyConfigured("Connection '$alias' cannot set TIME_ZONE because USE_TZ is False."))
    st.backend isa PostgresBackend && return nothing
    tz_named(string(tz))
end
"The time zone datetimes are stored in: the database's TIME_ZONE, else UTC."
stored_timezone() = something(db_timezone(), UTC_TZ)

"Per-task database state for pooled backends: the connection a transaction holds, and its depth."
mutable struct TaskDB
    conn::Union{Nothing,PooledConnection}
    depth::Int
    hooks::Vector{CommitHook}
    manual::Bool                               # set_autocommit(false): a transaction open outside atomic blocks
    txn::Int                                   # which transaction this is (#578: an iterator's cursor belongs to one)
end
TaskDB(conn, depth) = TaskDB(conn, depth, CommitHook[], false, 0)
TaskDB(conn, depth, hooks, manual) = TaskDB(conn, depth, hooks, manual, 0)
const TXN_SEQ = Threads.Atomic{Int}(0)
"A new transaction began on the task's connection (an outer atomic block, autocommit off, commit() or rollback() in it)."
next_txn!(h::TaskDB) = (h.txn = Threads.atomic_add!(TXN_SEQ, 1) + 1; nothing)
next_txn!(h) = nothing
function task_db(alias::AbstractString = current_alias())
    d = get!(() -> Dict{String,TaskDB}(), task_local_storage(), :juango_db)::Dict{String,TaskDB}
    get!(() -> TaskDB(nothing, 0), d, alias)
end

function pool(b::DatabaseBackend)
    st = db_state()
    lock(DB_LOCK) do
        (st.pool === nothing || st.pool.backend !== b) && (st.pool = ConnectionPool(b, PooledConnection[], 0, ReentrantLock()))
        st.pool
    end
end

"""
A database's own setting (a Dict setting's `CONN_MAX_AGE` or `CONN_HEALTH_CHECKS`, as Django's per-database ones),
else the global one of that name.
"""
function alias_setting(st::DatabaseState, key::Symbol)
    d = st.setting
    if d isa AbstractDict                      # (CONN_MAX_AGE => nothing: this database's connections are kept)
        haskey(d, string(key)) && return d[string(key)]
        haskey(d, key) && return d[key]
    end
    getproperty(settings, key)
end
"A database's pool size and wait (its OPTIONS' `pool` `max_size` and `timeout`), else DATABASE_POOL_SIZE and DATABASE_POOL_TIMEOUT."
function pool_option(st::DatabaseState, key::String, default)
    o = db_setting_option(st.setting, :OPTIONS)
    p = o isa AbstractDict ? get(o, "pool", get(o, :pool, nothing)) : nothing
    p isa AbstractDict || return default
    v = get(p, key, get(p, Symbol(key), nothing))
    v === nothing ? default : v
end
pool_size(st::DatabaseState) = pool_option(st, "max_size", settings.DATABASE_POOL_SIZE)::Integer
pool_timeout(st::DatabaseState) = pool_option(st, "timeout", settings.DATABASE_POOL_TIMEOUT)

expired(pc::PooledConnection, age) = age !== nothing && time() - pc.last_used > age
discard(p::ConnectionPool, pc::PooledConnection) =
    (try close_connection(p.backend, pc.conn) catch end; lock(() -> (p.total -= 1; notify(p.freed)), p.lock); nothing)

"Borrow a connection, waiting up to DATABASE_POOL_TIMEOUT seconds for one to be free."
function checkout(b::DatabaseBackend)
    p = pool(b)
    st = db_state()
    size, wait_s, age, health = pool_size(st), pool_timeout(st), alias_setting(st, :CONN_MAX_AGE), alias_setting(st, :CONN_HEALTH_CHECKS)
    deadline = time() + wait_s
    gc_tried = false
    while true
        pc = nothing
        create = false
        lock(p.lock) do
            while !isempty(p.idle) && p.total > size     # the pool was made smaller
                try close_connection(b, popfirst!(p.idle).conn) catch end
                p.total -= 1
            end
            while pc === nothing && !isempty(p.idle)
                c = pop!(p.idle)
                if expired(c, age)
                    try close_connection(b, c.conn) catch end
                    p.total -= 1
                else
                    pc = c
                end
            end
            if pc === nothing && p.total < size
                p.total += 1
                create = true
            end
        end
        if pc !== nothing
            # health check: a connection idle for a while may have been dropped by the server
            healthy = connection_usable(b, pc.conn) &&
                      (!health || time() - pc.last_used < 1 || ping(b, pc.conn))
            healthy && return pc
            discard(p, pc)                     # broken (server restarted?): drop it and try again
            continue
        end
        if create
            try
                pc = PooledConnection(open_connection(b), time(), time())
                if any_receivers(connection_created)       # receivers' execute() runs on this new connection
                    tdb = task_db()
                    saved = tdb.conn
                    tdb.conn = pc
                    try
                        send(connection_created, b; connection = pc.conn, alias = current_alias())
                    finally
                        tdb.conn = saved
                    end
                end
                return pc
            catch
                pc === nothing || (try close_connection(b, pc.conn) catch end)    # a receiver failed
                lock(() -> (p.total -= 1; notify(p.freed)), p.lock)
                rethrow()
            end
        end
        # (iterators left before their end may hold connections until they're collected: collect them, once)
        if OPEN_STREAMS[] > 0 && !gc_tried
            gc_tried = true
            GC.gc(); yield()
            continue
        end
        time() > deadline && throw(PoolTimeout("no database connection became free within $wait_s seconds " *
                                               "(DATABASE_POOL_SIZE = $size); is a transaction being held open?"))
        wait_for_connection(p, deadline, size)
    end
end

"Wait (until `deadline` at most) for a connection to be returned to the pool or closed."
function wait_for_connection(p::ConnectionPool, deadline::Float64, size::Integer = settings.DATABASE_POOL_SIZE)
    lock(p.lock)
    try
        (isempty(p.idle) && p.total >= size) || return   # one came back meanwhile
        t = Timer(max(0.0, deadline - time())) do _
            lock(() -> notify(p.freed), p.lock)
        end
        try
            wait(p.freed)
        finally
            close(t)
        end
    finally
        unlock(p.lock)
    end
end

"Return a borrowed connection (closing it if CONN_MAX_AGE is 0 or it no longer works)."
function checkin(b::DatabaseBackend, pc::PooledConnection)
    p = pool(b)
    st = db_state()
    pc.last_used = time()
    if alias_setting(st, :CONN_MAX_AGE) == 0 || p.total > pool_size(st) || !connection_usable(b, pc.conn)
        discard(p, pc)
    else
        lock(() -> (push!(p.idle, pc); notify(p.freed)), p.lock)
    end
    nothing
end

function close_state!(st::DatabaseState)
    if st.conn !== nothing
        try close_connection(st.backend, st.conn) catch end
    end
    st.conn = nothing
    st.depth = 0
    if st.pool !== nothing
        p = st.pool
        lock(p.lock) do
            foreach(pc -> (try close_connection(p.backend, pc.conn) catch end), p.idle)
            p.total -= length(p.idle)
            empty!(p.idle)
        end
        st.pool = nothing
    end
end

"Close every connection, of every database (a new one opens on the next query)."
close_connection!() = lock(() -> foreach(close_state!, values(DB_STATES)), DB_LOCK)
"Close the connections of one database alias."
close_connection!(alias::AbstractString) = lock(() -> (st = get(DB_STATES, alias, nothing); st === nothing || close_state!(st)), DB_LOCK)

push!(SETTINGS_CHANGED_HOOKS, function ()
    lock(DB_LOCK) do
        confs = database_settings()
        for (a, st) in collect(DB_STATES)
            # (a test mirror's entry is its target's state: dropped, the target's connections left alone)
            st.alias == a || (delete!(DB_STATES, a); continue)
            s = get(confs, a, nothing)
            isequal(s, st.setting) && continue
            # only a Dict setting's options (TIME_ZONE) changed: the same database, its connection kept
            s !== nothing && same_database(s, st.setting) && (st.setting = s; continue)
            close_state!(st)
            delete!(DB_STATES, a)
        end
        publish_db_states!()
    end
end)

"Connection pool statistics of the current database: `(size, in_use, idle)`."
function pool_status()
    st = get(DB_STATES, current_alias(), nothing)
    p = st === nothing ? nothing : st.pool
    size = st === nothing ? settings.DATABASE_POOL_SIZE : pool_size(st)
    p === nothing ? (size = size, in_use = 0, idle = 0) :
        lock(() -> (size = size, in_use = p.total - length(p.idle), idle = length(p.idle)), p.lock)
end

"The shared driver connection of a non-pooled backend (SQLite), opened on first use."
function connection()
    st = db_state()
    lock(DB_LOCK) do
        supports_pooling(st.backend) && error("connection() is for single-connection backends; pooled backends lend connections per statement")
        if st.conn === nothing
            st.conn = open_connection(st.backend)
            any_receivers(connection_created) && send(connection_created, st.backend; connection = st.conn, alias = current_alias())
        end
        st.conn
    end
end

const QUERY_COUNT = Threads.Atomic{Int}(0)

"""
    count_queries(f) -> (result, n)

Run `f()` and count the SQL statements it executed (useful for catching N+1 queries in tests).
"""
function count_queries(f)
    n0 = QUERY_COUNT[]
    r = f()
    r, QUERY_COUNT[] - n0
end

"""
    execute_wrapper(wrapper) do ... end

Call `wrapper(execute, sql, params, context)` around every SQL statement the block runs on this
task (and the tasks it starts with `run_async`), as Django's `connection.execute_wrapper`.
`execute(sql, params)` runs it (the wrapper may change them, time it, retry, or not run it and
throw); `context` has `:alias` and `:backend`. Wrappers nest, the outer one outermost.

    blocker(execute, sql, params, context) = error("no queries in templates")
    execute_wrapper(blocker) do
        render_to_string("page.html", ctx)
    end
"""
function execute_wrapper(f, wrapper)
    tls = task_local_storage()
    old = get(tls, :juango_execute_wrappers, nothing)
    tls[:juango_execute_wrappers] = old === nothing ? Any[wrapper] : vcat(old, Any[wrapper])
    try
        f()
    finally
        old === nothing ? delete!(tls, :juango_execute_wrappers) : (tls[:juango_execute_wrappers] = old)
    end
end

# Django's connection.queries: under DEBUG, the queries this task has run since its request started (the last 9000)
const QUERIES_LOG_MAX = 9000
const QueryLogEntry = NamedTuple{(:sql, :params, :time),Tuple{String,Vector{Any},String}}
"""
    connection_queries() -> Vector{(sql, params, time)}

Under `DEBUG`, the queries run so far in this task (a request's, since it started), the last 9000, as Django's
`connection.queries` (`time` is in seconds, as text). Empty when DEBUG is off. `reset_queries!()` empties it.
"""
connection_queries() = get(task_local_storage(), :juango_queries, QueryLogEntry[])::Vector{QueryLogEntry}
reset_queries!() = (delete!(task_local_storage(), :juango_queries); nothing)
# capture_queries: the captures open on this task (shared with the tasks it starts with run_async, so a lock each)
struct QueryCapture
    alias::Union{Nothing,String}          # only this database's queries; nothing: every database's
    queries::Vector{QueryLogEntry}
    lock::ReentrantLock
end
"""
    capture_queries(f; db = "default") -> Vector{(sql, params, time)}

Run `f()` and return the SQL statements it executed on database `db` (Django's `using`; `nothing`: on every database), as Django's
`CaptureQueriesContext`: each has its `sql`, its `params` and its `time` (seconds, as text). DEBUG needn't be on.
Captures nest (an inner one's queries are the outer one's too); the queries of tasks `f` starts with `run_async`
are captured, and a transaction's BEGIN, COMMIT and ROLLBACK aren't, as `count_queries`. If `f` throws, so does this.

    qs = capture_queries(() -> get(Client(), "/people/1/"))
    @test length(qs) == 1 && occursin("person", qs[1].sql)
"""
function capture_queries(f; db::Union{Nothing,AbstractString} = "default")
    c = QueryCapture(db === nothing ? nothing : String(db), QueryLogEntry[], ReentrantLock())
    tls = task_local_storage()
    old = get(tls, :juango_query_captures, nothing)
    tls[:juango_query_captures] = old === nothing ? QueryCapture[c] : vcat(old, QueryCapture[c])
    try
        f()
    finally
        old === nothing ? delete!(tls, :juango_query_captures) : (tls[:juango_query_captures] = old)
    end
    c.queries
end
function capture_query!(caps, sql, @nospecialize(params), seconds)
    alias = current_alias()
    e = (sql = String(sql), params = Any[p for p in params], time = string(round(seconds; digits = 3)))
    for c in caps::Vector{QueryCapture}
        (c.alias === nothing || c.alias == alias) && lock(() -> push!(c.queries, e), c.lock)
    end
    nothing
end

function log_query!(sql, @nospecialize(params), seconds)
    log = get!(() -> QueryLogEntry[], task_local_storage(), :juango_queries)::Vector{QueryLogEntry}
    push!(log, (sql = String(sql), params = Any[p for p in params], time = string(round(seconds; digits = 3))))
    length(log) > QUERIES_LOG_MAX && popfirst!(log)
    nothing
end

Base.@nospecializeinfer function run_on(@nospecialize(f), b, conn, sql, @nospecialize(params))
    ws = get(task_local_storage(), :juango_execute_wrappers, nothing)
    ws === nothing || return run_wrapped(f, b, conn, sql, params, ws, 1)
    # (a transaction's BEGIN, COMMIT and ROLLBACK aren't counted, as Django's query log leaves them out: count_queries
    # gives Django's assertNumQueries numbers whether or not the code opens a transaction; savepoints count, as in Django)
    # (SQLite's transaction_mode: BEGIN IMMEDIATE)
    txsql = sql == "BEGIN" || sql == "COMMIT" || sql == "ROLLBACK" || startswith(sql, "BEGIN ")
    txsql || Threads.atomic_add!(QUERY_COUNT, 1)
    settings.SQL_DEBUG && @info "SQL" sql params
    ps = Any[adapt_param(b, p) for p in params]
    logged = log_enabled("juango.db.backends", 10)
    rec = current_debug_record()
    dbg = settings.DEBUG === true
    caps = txsql ? nothing : get(task_local_storage(), :juango_query_captures, nothing)
    t0 = logged || dbg || rec !== nothing || caps !== nothing ? time() : 0.0
    try
        r = f(b, conn, rewrite_placeholders(b, sql), ps)
        caps === nothing || capture_query!(caps, sql, params, time() - t0)
        dbg && log_query!(sql, params, time() - t0)
        logged && log!("juango.db.backends", :debug, "($(round((time() - t0) * 1000; digits = 3)) ms) $sql; args=$(repr(params))";
                       sql = sql, params = params, duration = time() - t0, alias = current_alias())
        rec === nothing || record_query!(rec, sql, params, time() - t0, nothing)
        r
    catch e
        e2 = translate_error(b, e)
        caps === nothing || capture_query!(caps, sql, params, time() - t0)        # (as Django's, which logs failed ones too)
        rec === nothing || record_query!(rec, sql, params, time() - t0, sprint(showerror, e2))
        e2 === e ? rethrow() : throw(e2)
    end
end

Base.@nospecializeinfer function run_wrapped(@nospecialize(f), b, conn, sql, @nospecialize(params), ws, i::Int)
    inner = if i == length(ws)
        (s, p) -> with_execute_wrappers_off(() -> run_on(f, b, conn, s, p))
    else
        (s, p) -> run_wrapped(f, b, conn, s, p, ws, i + 1)
    end
    ws[i](inner, sql, params, Dict{Symbol,Any}(:alias => current_alias(), :backend => b))
end
function with_execute_wrappers_off(g)
    tls = task_local_storage()
    ws = pop!(tls, :juango_execute_wrappers, nothing)
    try
        g()
    finally
        ws === nothing || (tls[:juango_execute_wrappers] = ws)
    end
end

function run_driver(f, sql, params)
    check_not_broken()
    b = backend()
    supports_pooling(b) || return lock(() -> run_on(f, b, connection(), sql, params), DB_LOCK)
    st = task_db()
    st.conn === nothing || return run_on(f, b, st.conn.conn, sql, params)      # inside this task's transaction
    pc = checkout(b)
    try
        run_on(f, b, pc.conn, sql, params)
    finally
        checkin(b, pc)
    end
end

"""
    execute(sql, params=[]) -> Vector{Dict{Symbol,Any}}

Run raw SQL with `?` placeholders (portable across backends). SQL `NULL` comes back
as `nothing`.
"""
execute(sql::AbstractString, params = Any[]) = run_driver(driver_rows, sql, params)::Vector{Dict{Symbol,Any}}

"Whether the current task is inside a transaction: `atomic()`, or after `set_autocommit(false)`."
in_atomic() = commit_holder().depth > 0
"How many atomic blocks the current task is inside (a manual transaction doesn't count)."
atomic_depth(h = commit_holder()) = h.depth - h.manual

"Run a statement and return the number of rows changed."
execute_changes(sql::AbstractString, params = Any[]) = run_driver(driver_rowcount, sql, params)::Int

# --- streaming a query's rows (QuerySet iterator(), #485) ---------------------------------------------------------
#
# One statement, read `chunk` rows at a time, as Django's iterator(): a server-side cursor on PostgreSQL (DECLARE ...
# FETCH), the statement stepped on SQLite, the driver's buffered result read a chunk at a time on MySQL. A backend
# without a method of its own runs the query and hands its rows out in chunks.

"Rows read in full, handed out a chunk at a time (a backend's stream without a method of its own)."
mutable struct BufferedRows
    rows::Vector{Dict{Symbol,Any}}
    pos::Int
end
"""
    open_row_stream(backend, conn, sql, params; hold, server_side) -> handle

Start the statement on driver connection `conn`; `next_rows!` reads from the handle. `hold`: outside a transaction
(a PostgreSQL cursor must then outlive the statement's own); `server_side`: false when the database's setting says
DISABLE_SERVER_SIDE_CURSORS.
"""
open_row_stream(b::DatabaseBackend, conn, sql, params; hold::Bool = false, server_side::Bool = true) =
    BufferedRows(driver_rows(b, conn, sql, params), 0)
"The next `n` rows at most (fewer: the last of them)."
function next_rows!(::DatabaseBackend, conn, h::BufferedRows, n::Int)
    lo = h.pos + 1
    hi = min(length(h.rows), h.pos + n)
    h.pos = max(h.pos, hi)
    out = h.rows[lo:hi]
    hi == length(h.rows) && (h.rows = Dict{Symbol,Any}[])       # (handed out: not kept)
    out
end
"Finish the statement (rows left unread are dropped)."
close_row_stream!(::DatabaseBackend, conn, h::BufferedRows) = (h.rows = Dict{Symbol,Any}[]; nothing)
"Whether the handle still needs its connection after it opened (a server-side cursor), so the stream keeps it."
keeps_connection(::DatabaseBackend, h) = false

"""
A query's rows being read (`open_stream`): the statement's handle, the connection it's on (a pooled connection it
borrowed, returned when it closes), and the database it belongs to.
"""
mutable struct RowStream
    alias::String
    backend::DatabaseBackend
    conn::Any
    pc::Union{Nothing,PooledConnection}     # borrowed from the pool for this stream (outside a transaction)
    handle::Any
    open::Bool
    txn::Int                                # the transaction it was opened in (0: none), whose end ends it (#578)
end
"How many streams are open (a pool that runs dry collects garbage first: an abandoned iterator's stream gives its connection back)."
const OPEN_STREAMS = Threads.Atomic{Int}(0)

"Whether the database's setting turns server-side cursors off (Django's DISABLE_SERVER_SIDE_CURSORS: a transaction pooler)."
server_side_cursors_allowed(alias::AbstractString = current_alias()) =
    db_setting_option(db_state(alias).setting, :DISABLE_SERVER_SIDE_CURSORS) !== true

"""
    open_stream(sql, params, chunk) -> RowStream

Start `sql` on the current database and return its stream: `next_chunk!` reads it, `close_stream!` ends it (also
done when the last rows are read, or when an abandoned stream is garbage collected). Counted and logged as one query.
"""
function open_stream(sql::AbstractString, params, chunk::Int)
    check_not_broken()
    b = backend()
    alias = current_alias()
    ss = server_side_cursors_allowed(alias)
    opener = (b_, c_, s_, p_) -> open_row_stream(b_, c_, s_, p_; hold = false, server_side = ss)
    if !supports_pooling(b)
        return lock(DB_LOCK) do
            conn = connection()
            new_stream(alias, b, conn, nothing, run_on(opener, b, conn, sql, params))
        end
    end
    st = task_db()
    if st.conn !== nothing                  # inside this task's transaction: on its connection, ending with it
        return new_stream(alias, b, st.conn.conn, nothing, run_on(opener, b, st.conn.conn, sql, params), st.txn)
    end
    pc = checkout(b)
    h = try
        run_on((b_, c_, s_, p_) -> open_row_stream(b_, c_, s_, p_; hold = true, server_side = ss), b, pc.conn, sql, params)
    catch
        checkin(b, pc)
        rethrow()
    end
    keeps_connection(b, h) || (checkin(b, pc); return new_stream(alias, b, nothing, nothing, h))
    new_stream(alias, b, pc.conn, pc, h)
end
function new_stream(alias, b, conn, pc, h, txn::Int = 0)
    s = RowStream(alias, b, conn, pc, h, true, txn)
    Threads.atomic_add!(OPEN_STREAMS, 1)
    # (an iterator left before its end: its statement closed, its connection returned, outside the finalizer)
    finalizer(x -> (x.open && (@async close_stream_quietly(x)); nothing), s)
end
function close_stream_quietly(s::RowStream)
    try
        close_stream!(s)
    catch e
        log!("juango.db.backends", :warning, "closing an abandoned iterator's statement failed: " * sprint(showerror, e))
    end
end

"Whether the stream's connection is still the one it was opened on (a transaction's may have ended, SQLite's closed)."
function stream_conn_current(s::RowStream)
    s.pc !== nothing && return true
    s.conn === nothing && return true                    # (buffered: needs none)
    supports_pooling(s.backend) || return db_state(s.alias).conn === s.conn
    h = task_db(s.alias)
    # (#578) the same transaction, not only the same connection: a pooled connection is reused by the next one, where a
    # cursor of the last one has gone (a FETCH of it would abort the new transaction, as psycopg's named cursors')
    h.conn !== nothing && h.conn.conn === s.conn && h.txn == s.txn
end

"The stream's next `n` rows at most; fewer (or none) at the end, when it closes."
function next_chunk!(s::RowStream, n::Int)
    s.open || return Dict{Symbol,Any}[]
    rows = try
        f = () -> begin
            stream_conn_current(s) ||
                throw(TransactionManagementError("the transaction (or connection) this iterator was reading in has ended"))
            next_rows!(s.backend, s.conn, s.handle, n)
        end
        supports_pooling(s.backend) ? f() : lock(f, DB_LOCK)
    catch e
        try close_stream!(s) catch end
        e2 = translate_error(s.backend, e)
        e2 === e ? rethrow() : throw(e2)
    end
    length(rows) < n && close_stream!(s)
    rows
end

"End the stream: its statement closed, a connection it borrowed returned to the pool."
function close_stream!(s::RowStream)
    s.open || return nothing
    s.open = false
    Threads.atomic_sub!(OPEN_STREAMS, 1)
    try
        if stream_conn_current(s)
            supports_pooling(s.backend) ? close_row_stream!(s.backend, s.conn, s.handle) :
                lock(() -> close_row_stream!(s.backend, s.conn, s.handle), DB_LOCK)
        end
    finally
        pc = s.pc
        s.pc = nothing
        pc === nothing || with_db(() -> checkin(s.backend, pc), s.alias)
    end
    nothing
end

"Run an INSERT built with `insert_sql` and return the new row id."
execute_insert(sql::AbstractString, params = Any[]) = run_driver(driver_insert_id, sql, params)

"""
    advisory_lock(f, key...; timeout = nothing, db = nothing)

Run `f()` in a transaction while holding a lock named by `key` (`advisory_lock("plates", 2026) do
... end`), so two requests can't run that part at once: for example both reading the last label
number and making the same next one. Other work isn't blocked.
- PostgreSQL: `pg_advisory_xact_lock`, released when the transaction ends.
- MySQL/MariaDB: `GET_LOCK` / `RELEASE_LOCK`.
- SQLite: a lock inside this process (SQLite apps run in one), around the transaction.

`timeout` (seconds) gives up with a `DatabaseError` instead of waiting forever.
"""
function advisory_lock(f, key...; timeout = nothing, db = nothing)
    name = join(string.(key), ":")
    atomic(; db = db) do
        b = backend()
        advisory_acquire(b, name, timeout)
        try
            f()
        finally
            advisory_release(b, name)
        end
    end
end
"A lock name databases accept (MySQL: at most 64 characters): readable when short, hashed when long."
advisory_name(name::String) = ncodeunits(name) <= 48 && all(c -> isascii(c) && (isletter(c) || isdigit(c) || c in ":_-."), name) ?
    "juango:" * name : "juango:" * string(advisory_key(name); base = 16)
"A stable 64-bit key for a lock name (FNV-1a), the same in every process."
function advisory_key(name::String)
    h = 0xcbf29ce484222325
    for b in codeunits(name)
        h = (h ⊻ b) * 0x100000001b3
    end
    reinterpret(Int64, h)
end
# SQLite (and any backend without its own): a lock per name in this process
const PROCESS_LOCKS = Dict{String,ReentrantLock}()
const PROCESS_LOCKS_GUARD = ReentrantLock()
function advisory_acquire(::DatabaseBackend, name::String, timeout)
    l = lock(() -> get!(ReentrantLock, PROCESS_LOCKS, name), PROCESS_LOCKS_GUARD)
    if timeout === nothing
        lock(l)
    else
        deadline = time() + timeout
        while !trylock(l)
            time() > deadline && throw(DatabaseError("advisory_lock: timed out waiting for '$name'", "lock"))
            sleep(0.01)
        end
    end
end
advisory_release(::DatabaseBackend, name::String) = unlock(PROCESS_LOCKS[name])

"""
    atomic(f)

Run `f()` inside a transaction (nested calls use savepoints) on the current database, or on
`db` (an alias of `DATABASES`). Any exception rolls
back the changes and is rethrown. On pooled backends the transaction keeps one
connection for the current task; other tasks don't see its changes until it commits.

    atomic() do
        save!(order); save!(invoice)
    end

`durable = true` refuses to run inside another atomic block (Django 3.2), so when it returns
the work is committed, not just part of an outer transaction that may still roll back. (The
transactions `rollback_after` opens for tests don't count.)

`savepoint = false` (Django's `atomic(savepoint=False)`): inside another atomic block, run `f`
without a savepoint of its own. An exception from it marks the enclosing block for rollback
(`set_rollback!`), so that block can't commit part of `f`'s work. Outside one it's an ordinary
transaction.
"""
function atomic(f; db = nothing, durable::Bool = false, savepoint::Bool = true)
    db === nothing || return with_db(() -> atomic(f; durable = durable, savepoint = savepoint), db)
    !savepoint && !durable && atomic_depth() > 0 && return mark_for_rollback_on_error(f)
    st0 = db_state()
    b = st0.backend
    supports_pooling(b) || return lock(DB_LOCK) do         # (the depth is shared: check it holding the lock)
        durable && check_durable(st0.depth - st0.manual)
        r = transaction(f, b, st0)
        st0.depth == 0 && run_commit_hooks!(st0)
        r
    end
    st = task_db()
    durable && check_durable(st.depth - st.manual)
    outer = st.depth == 0
    outer && (st.conn = checkout(b); next_txn!(st))
    r = try
        transaction(f, b, st)
    finally
        if outer
            pc = st.conn
            st.conn = nothing
            st.depth = 0
            pc === nothing || checkin(b, pc)
        end
    end
    outer && run_commit_hooks!(st)
    r
end

"Whether the transaction `h` holds has failed in the database (PostgreSQL's, a statement's error caught): see `transaction`."
transaction_failed(b, h) = false          # (PostgreSQL's: libpq.jl)
check_durable(depth::Int) = depth > get(task_local_storage(), :juango_test_atomic_depth, 0)::Int &&
    throw(TransactionManagementError("A durable atomic block cannot be nested within another atomic block."))

# `h` is the DatabaseState (non-pooled) or TaskDB (pooled) holding the depth and hooks.
Base.@nospecializeinfer function transaction(@nospecialize(f), b, h::Union{DatabaseState,TaskDB})
    depth = h.depth
    sp = "juango_sp_$(depth)"
    execute(depth == 0 ? begin_sql(b) : savepoint_sql(b, sp))
    depth == 0 && after_begin!(b)
    h.depth = depth + 1
    try
        r = f()
        h.depth = depth
        broken = take_broken!(depth + 1)                   # (a failed write: rolled back like set_rollback!(true))
        if take_rollback_mark!(depth + 1) | broken          # set_rollback!(true): undo without an exception
            filter!(k -> k.level <= depth, h.hooks)
            execute(depth == 0 ? rollback_sql(b) : rollback_savepoint_sql(b, sp))
            depth == 0 || execute(release_savepoint_sql(b, sp))
        else
            # (#337) PostgreSQL answers COMMIT in a failed transaction (a statement's error caught inside the block) with a
            # rollback: nothing was stored, so its on_commit callbacks mustn't run. An error, and the block's rollback, instead
            depth == 0 && transaction_failed(b, h) && throw(DatabaseError(
                "The transaction was rolled back: a statement in it failed and the error was caught inside the atomic() block. " *
                "Wrap that statement in an atomic() block of its own to go on after its failure.", "25P02"))
            execute(depth == 0 ? commit_sql(b) : release_savepoint_sql(b, sp))
            # a released savepoint's callbacks now belong to the enclosing block: a later sibling block's
            # rollback mustn't drop them
            depth > 0 && map!(k -> k.level > depth ? CommitHook(depth, k.f, k.robust) : k, h.hooks, h.hooks)
        end
        r
    catch
        take_rollback_mark!(depth + 1)
        take_broken!(depth + 1)
        h.depth = depth
        filter!(k -> k.level <= depth, h.hooks)            # callbacks of the rolled-back block
        try
            execute(depth == 0 ? rollback_sql(b) : rollback_savepoint_sql(b, sp))
            depth == 0 || execute(release_savepoint_sql(b, sp))
        catch
        end
        rethrow()
    end
end

"""
What holds the current task's transaction depth and `on_commit` hooks: its own `TaskDB` on a pooled backend. On SQLite
the one connection's `DatabaseState`, but an atomic block there is the task's holding `DB_LOCK` (`atomic` keeps it to
the end): another task sees no transaction (a fresh, empty holder), so its `on_commit` runs at once instead of joining
that block's hooks, and its errors don't mark that block (#335). A `set_autocommit(false)` transaction is the
connection's, shared by every task (documented there).
"""
function commit_holder()
    supports_pooling(backend()) && return task_db()
    st = db_state()
    (st.depth == 0 || st.manual || holds_db_lock()) ? st : TaskDB(nothing, 0)
end
holds_db_lock() = DB_LOCK.locked_by === current_task()
# (set_autocommit, commit and rollback on SQLite: the state checked and changed holding DB_LOCK, as atomic does)
with_state_lock(f) = supports_pooling(backend()) ? f() : lock(f, DB_LOCK)

# set_rollback!: the atomic levels (per database) marked to roll back when they end
rollback_marks() = get!(() -> Dict{String,Set{Int}}(), task_local_storage(), :juango_rollback_marks)::Dict{String,Set{Int}}
function take_rollback_mark!(level::Int)
    marks = get(task_local_storage(), :juango_rollback_marks, nothing)
    marks === nothing && return false
    s = get(marks, current_alias(), nothing)
    s === nothing ? false : level in s ? (delete!(s, level); true) : false
end

# A write that failed inside an atomic block (mark_for_rollback_on_error) breaks it: no more queries in that
# block until it ends (rolled back) or set_rollback!(false), as Django's needs_rollback after an error.
broken_levels() = get!(() -> Dict{String,Int}(), task_local_storage(), :juango_broken_levels)::Dict{String,Int}
function take_broken!(level::Int)
    bl = get(task_local_storage(), :juango_broken_levels, nothing)
    bl === nothing && return false
    get(bl, current_alias(), 0) == level ? (delete!(bl, current_alias()); true) : false
end
function check_not_broken()
    bl = get(task_local_storage(), :juango_broken_levels, nothing)
    (bl === nothing || isempty(bl)) && return
    l = get(bl, current_alias(), 0)
    l > 0 && l <= commit_holder().depth &&
        throw(TransactionManagementError("An error occurred in the current transaction. You can't execute queries until the end of the 'atomic' block."))
end

"""
    mark_for_rollback_on_error(f; db = nothing)

Run `f()`; if it throws inside an atomic block, mark that block to roll back and refuse further
queries in it until it ends (Django's `transaction.mark_for_rollback_on_error`). `save!` runs its
write this way, so an `IntegrityError` caught inside a block doesn't let the block go on as if
nothing happened; `set_rollback!(false)` takes the mark off where the database allows it.
"""
function mark_for_rollback_on_error(f; db = nothing)
    db === nothing || return with_db(() -> mark_for_rollback_on_error(f), db)
    try
        f()
    catch
        h = commit_holder(); d = h.depth
        if atomic_depth(h) > 0                             # (not a manual transaction: rollback() is up to its owner)
            set_rollback!(true)
            bl = broken_levels()
            haskey(bl, current_alias()) || (bl[current_alias()] = d)
        end
        rethrow()
    end
end

"""
    set_rollback!(flag = true; db = nothing)    get_rollback(; db = nothing) -> Bool

Mark the innermost atomic block to roll back when it ends, without raising (Django's
`transaction.set_rollback`): for a view that catches an error and still returns a response.
`set_rollback!(false)` takes the mark off. Outside an atomic block it's an error.
"""
function set_rollback!(flag::Bool = true; db = nothing)
    db === nothing || return with_db(() -> set_rollback!(flag), db)
    h = commit_holder(); d = h.depth
    atomic_depth(h) == 0 && throw(TransactionManagementError("The rollback flag doesn't work outside of an atomic block."))
    s = get!(() -> Set{Int}(), rollback_marks(), current_alias())
    flag ? push!(s, d) : delete!(s, d)
    flag || take_broken!(d)
    nothing
end
function get_rollback(; db = nothing)
    db === nothing || return with_db(() -> get_rollback(), db)
    h = commit_holder(); d = h.depth
    atomic_depth(h) == 0 && throw(TransactionManagementError("The rollback flag doesn't work outside of an atomic block."))
    marks = get(task_local_storage(), :juango_rollback_marks, nothing)
    marks !== nothing && d in get(marks, current_alias(), Set{Int}())
end

"Whether statements commit on their own: outside atomic blocks, unless `set_autocommit(false)`."
get_autocommit(; db = nothing) = db === nothing ? commit_holder().depth == 0 : with_db(() -> get_autocommit(), db)

"""
    set_autocommit(false; db = nothing)    commit(; db = nothing)    rollback(; db = nothing)    set_autocommit(true)

Manage a transaction by hand (Django's `transaction.set_autocommit`, `commit` and `rollback`):
`set_autocommit(false)` opens a transaction that stays open, on one connection for the current task,
until `set_autocommit(true)`. `commit()` and `rollback()` end the work so far and start again.
`atomic()` blocks inside use savepoints and leave the transaction open; their `on_commit` callbacks
run when autocommit is turned back on, unless `rollback()` drops them. All three are refused inside an atomic block
(`TransactionManagementError`), as is `on_commit` outside one while autocommit is off. Turning
autocommit back on commits what's pending. (On SQLite the one connection is shared by every task.)
"""
function set_autocommit(flag::Bool; db = nothing)
    db === nothing || return with_db(() -> set_autocommit(flag), db)
    with_state_lock(() -> set_autocommit_here(flag))
end
function set_autocommit_here(flag::Bool)
    h = commit_holder()
    validate_no_atomic_block(h)
    flag == !h.manual && return nothing
    b = backend()
    if !flag
        supports_pooling(b) && (h.conn = checkout(b); next_txn!(h))
        h.depth = 1; h.manual = true
        try
            execute(begin_sql(b)); after_begin!(b)
        catch
            end_manual!(h, b); rethrow()
        end
    else
        try
            execute(commit_sql(b))
        finally
            end_manual!(h, b)
        end
        run_commit_hooks!(h)
    end
    nothing
end
function end_manual!(h, b)
    h.depth = 0; h.manual = false
    clear_transaction_flags!()
    if h isa TaskDB
        pc = h.conn; h.conn = nothing
        pc === nothing || checkin(b, pc)
    end
end
validate_no_atomic_block(h) = atomic_depth(h) > 0 &&
    throw(TransactionManagementError("This is forbidden when an 'atomic' block is active."))
function clear_transaction_flags!()
    for k in (:juango_rollback_marks, :juango_broken_levels)
        d = get(task_local_storage(), k, nothing)
        d === nothing || delete!(d, current_alias())
    end
end
function commit(; db = nothing)
    db === nothing || return with_db(() -> commit(), db)
    with_state_lock(commit_here)
end
function commit_here()
    h = commit_holder()
    validate_no_atomic_block(h)
    h.manual || return nothing                             # (autocommit: nothing pending)
    b = backend()
    execute(commit_sql(b)); clear_transaction_flags!()
    next_txn!(h)
    execute(begin_sql(b)); after_begin!(b)
    nothing
end
function rollback(; db = nothing)
    db === nothing || return with_db(() -> rollback(), db)
    with_state_lock(rollback_here)
end
function rollback_here()
    h = commit_holder()
    validate_no_atomic_block(h)
    h.manual || return nothing
    b = backend()
    execute(rollback_sql(b)); clear_transaction_flags!()
    next_txn!(h)
    empty!(h.hooks)
    execute(begin_sql(b)); after_begin!(b)
    nothing
end

"""
    sid = savepoint()    savepoint_commit(sid)    savepoint_rollback(sid)

Django's explicit savepoints, inside an atomic block: `savepoint_rollback` undoes what was done
since `savepoint()` (and drops the `on_commit` callbacks registered since), `savepoint_commit`
keeps it. Nested `atomic()` blocks are usually simpler.
"""
function savepoint(; db = nothing)
    db === nothing || return with_db(() -> savepoint(), db)
    h = commit_holder()
    h.depth == 0 && throw(TransactionManagementError("savepoint() needs an atomic block"))
    n = (get(task_local_storage(), :juango_savepoint_n, 0)::Int) + 1
    task_local_storage(:juango_savepoint_n, n)
    sid = "juango_usp_$n"
    execute(savepoint_sql(backend(), sid))
    get!(() -> Dict{String,Int}(), task_local_storage(), :juango_savepoint_hooks)[sid] = length(h.hooks)
    sid
end
function savepoint_commit(sid::AbstractString; db = nothing)
    db === nothing || return with_db(() -> savepoint_commit(sid), db)
    execute(release_savepoint_sql(backend(), sid))
    delete!(get(task_local_storage(), :juango_savepoint_hooks, Dict{String,Int}()), sid)
    nothing
end
function savepoint_rollback(sid::AbstractString; db = nothing)
    db === nothing || return with_db(() -> savepoint_rollback(sid), db)
    b = backend()
    execute(rollback_savepoint_sql(b, sid))
    execute(release_savepoint_sql(b, sid))
    n = pop!(get(task_local_storage(), :juango_savepoint_hooks, Dict{String,Int}()), sid, nothing)
    n === nothing || (h = commit_holder(); length(h.hooks) > n && resize!(h.hooks, n))
    nothing
end

function run_commit_hooks!(h)
    isempty(h.hooks) && return nothing
    hooks = copy(h.hooks)
    empty!(h.hooks)
    foreach(run_hook, hooks)
    nothing
end

function run_hook(k::CommitHook)
    k.robust || return k.f()
    try
        k.f()
    catch e
        # (Django's message: "Error calling f in on_commit() [during transaction] (robust callback).")
        log!("juango.db.backends", :error, "Error calling $(k.f) in on_commit()$(k.level > 0 ? " during transaction" : "") (robust callback). " *
                                           sprint(showerror, e); exception = (e, catch_backtrace()))
    end
end

"""
    on_commit(f; robust = false, db = nothing)

Run `f()` after the current transaction commits, like Django's `transaction.on_commit`:
send mail or enqueue a task only once the data it depends on is saved. If the transaction
(or the savepoint `f` was registered in) rolls back, `f` is dropped. Outside a transaction
`f()` runs at once. With `robust = true` an exception from `f` is logged instead of
propagating (and the remaining callbacks still run).

    atomic() do
        save!(order)
        on_commit(() -> send_mail("Order received", ...))
    end
"""
function on_commit(f; robust::Bool = false, db = nothing)
    applicable(f) || throw(ArgumentError("on_commit()'s callback must be a callable."))   # (a function of no arguments)
    db === nothing || return with_db(() -> on_commit(f; robust = robust), db)
    h = commit_holder()
    h.manual && h.depth == 1 &&
        throw(TransactionManagementError("on_commit() cannot be used in manual transaction management"))
    if h.depth == 0
        robust ? run_hook(CommitHook(0, f, true)) : f()
    else
        push!(h.hooks, CommitHook(h.depth, f, robust))
    end
    nothing
end

"Quote an identifier for the current backend."
qname(s) = quote_name(backend(), s)
"Adapt a value for the current backend."
dbparam(x) = adapt_param(backend(), x)
