# MySQL / MariaDB backend --------------------------------------------------------------------------
#
#     using MySQL                     # loads the driver (ext/JuangoMySQLExt.jl); Pkg.add("MySQL") first
#     configure!(DATABASE = "mysql://user:password@localhost:3306/mydb")
#
# Each connection sets sql_mode to ANSI_QUOTES, PIPES_AS_CONCAT, NO_BACKSLASH_ESCAPES and
# STRICT_TRANS_TABLES, so the standard SQL Juango writes ("double-quoted" names, ||, LIKE ...
# ESCAPE '\') means the same as elsewhere. Things that still differ:
#
# * String comparisons follow the column collation, which is case-insensitive by default:
#   `exact` ignores case (as in Django on MySQL). `contains`/`startswith`/`endswith` are
#   case-sensitive (LIKE BINARY).
# * DDL is not transactional: a migration that fails halfway leaves the finished steps applied.
# * Arrays and ranges are stored as JSON; full-text search falls back to word matching.
# Tested with MariaDB 11; MySQL 8 should work but `DROP INDEX IF EXISTS` is MariaDB-only.

struct MySQLBackend <: DatabaseBackend
    url::String
end
vendor(::MySQLBackend) = "MySQL"

function mysql_params(url)
    m = match(r"^(?:mysql|mariadb)://(?:([^:@/]*)(?::([^@/]*))?@)?([^:/?]+)?(?::(\d+))?(?:/([^?]*))?"i, url)
    m === nothing && throw(ImproperlyConfigured("can't parse MySQL URL '$url'"))
    dec(s) = s === nothing ? nothing : URIs.unescapeuri(s)
    (user = something(dec(m[1]), "root"), password = something(dec(m[2]), ""), host = something(m[3], "127.0.0.1"),
     port = m[4] === nothing ? 3306 : parse(Int, m[4]), db = something(dec(m[5]), ""))
end

# Implemented by the MySQL package extension.
function mysql_connect end
function mysql_close end
function mysql_exec end       # (conn, sql, params) -> (rows, affected, last_insert_id)

function open_connection(b::MySQLBackend)
    isempty(methods(mysql_connect)) &&
        throw(ImproperlyConfigured("the MySQL backend needs MySQL.jl: Pkg.add(\"MySQL\") and `using MySQL` next to `using Juango`."))
    mysql_connect(mysql_params(b.url))
end
close_connection(::MySQLBackend, conn) = mysql_close(conn)
supports_pooling(::MySQLBackend) = true
connection_usable(::MySQLBackend, conn) = mysql_usable(conn)
ping(::MySQLBackend, conn) = mysql_ping(conn)
function mysql_usable end
function mysql_ping end
driver_rows(::MySQLBackend, conn, sql, params) = mysql_exec(conn, sql, params)[1]
driver_rowcount(::MySQLBackend, conn, sql, params) = mysql_exec(conn, sql, params)[2]
driver_insert_id(::MySQLBackend, conn, sql, params) = Int(mysql_exec(conn, sql, params)[3])
# iterator(): one statement whose result the driver buffers (MySQL doesn't stream it, as Django's notes), turned into
# rows a chunk at a time; the connection goes back to the pool at once
function mysql_open_rows end    # (conn, sql, params) -> the driver's buffered cursor
function mysql_next_rows end    # (cursor, pos, n) -> rows pos+1 .. pos+n
mutable struct MySQLRowStream
    cur::Any
    pos::Int
end
open_row_stream(::MySQLBackend, conn, sql, params; hold::Bool = false, server_side::Bool = true) =
    MySQLRowStream(mysql_open_rows(conn, sql, params), 0)
function next_rows!(::MySQLBackend, conn, h::MySQLRowStream, n::Int)
    h.cur === nothing && return Dict{Symbol,Any}[]
    rows = mysql_next_rows(h.cur, h.pos, n)::Vector{Dict{Symbol,Any}}
    h.pos += length(rows)
    rows
end
close_row_stream!(::MySQLBackend, conn, h::MySQLRowStream) = (h.cur = nothing; nothing)

quote_name(::MySQLBackend, s) = "`" * replace(string(s), "`" => "``") * "`"
adapt_param(::MySQLBackend, x::Bool) = Int(x)
adapt_param(::MySQLBackend, x::Vector{UInt8}) = x

function column_type(::MySQLBackend, kind::Symbol, max_length)
    kind === :int && return "INT"
    kind === :posint && return "INT UNSIGNED"
    kind in (:bigint, :fk) && return "BIGINT"
    kind === :posbigint && return "BIGINT UNSIGNED"
    kind === :smallint && return "SMALLINT"
    kind === :possmallint && return "SMALLINT UNSIGNED"
    kind === :bool && return "BOOLEAN"
    kind === :float && return "DOUBLE"
    kind === :datetime && return "DATETIME(6)"
    kind === :date && return "DATE"
    kind in (:json, :hstore, :array, :intrange, :daterange, :datetimerange, :decimalrange) && return "JSON"
    kind === :uuid && return "CHAR(36)"
    kind === :citext && return "VARCHAR($(something(max_length, 255)))"
    kind === :tsvector && return "LONGTEXT"          # (full-text search vectors are PostgreSQL's: the column holds text)
    kind === :decimal && return "DECIMAL(65, 30)"
    kind === :time && return "TIME(6)"
    kind === :binary && return "LONGBLOB"
    kind === :ipaddress && return "CHAR(39)"
    kind === :duration && return "BIGINT"
    max_length === nothing ? "LONGTEXT" : "VARCHAR($max_length)"
end
array_column_type(::MySQLBackend, of, max_length) = "JSON"
encode_duration(::MySQLBackend, us::Integer) = us
duration_param_sql(::MySQLBackend) = "?"
function decimal_column_type(::MySQLBackend, max_digits, decimal_places)
    max_digits === nothing &&
        throw(ArgumentError("DecimalFields must define 'max_digits' and 'decimal_places' on MySQL, which has no numeric columns without a precision (fields.E130, E132)"))
    "DECIMAL($max_digits, $decimal_places)"
end
supports_no_precision_decimalfield(::MySQLBackend) = false
autoincrement_pk(b::MySQLBackend, int = :bigint; name = "id") = quote_name(b, name) * " " * column_type(b, int, nothing) * " NOT NULL AUTO_INCREMENT PRIMARY KEY"
positive_check(::MySQLBackend) = false
# PCRE (MariaDB) and ICU (MySQL) take the (?i) / (?-i) flags, whatever the column's collation
regex_sql(::MySQLBackend, col, pattern, icase::Bool) = ("$col REGEXP ?", Any[(icase ? "(?i)" : "(?-i)") * pattern])
regex_expr_sql(::MySQLBackend, col, e, icase::Bool) = "$col REGEXP ('$(icase ? "(?i)" : "(?-i)")' || $e)"
"Type names CAST accepts."
cast_type(b::MySQLBackend, kind::Symbol) = kind in INT_KINDS || kind === :fk ? "SIGNED" : kind === :float ? "DOUBLE" :
    kind === :date ? "DATE" : kind === :datetime ? "DATETIME(6)" : "CHAR"
length_function(::MySQLBackend) = "CHAR_LENGTH"
random_function(::MySQLBackend) = "RAND()"
supports_index_method(::MySQLBackend, m::Symbol) = m === :btree
supports_full_text(::MySQLBackend) = false

insert_sql(b::MySQLBackend, table, cols::Vector{String}; returning = "id") =
    isempty(cols) ? "INSERT INTO $table () VALUES ()" : invoke(insert_sql, Tuple{DatabaseBackend,Any,Vector{String}}, b, table, cols)

function limit_offset_sql(::MySQLBackend, limit, offset)
    (limit === nothing && offset == 0) && return ""
    " LIMIT $(something(limit, "18446744073709551615")) OFFSET $offset"    # MySQL can't OFFSET without LIMIT
end

"MySQL refuses `IN (SELECT ... FROM same_table)` in UPDATE/DELETE and `LIMIT` in IN-subqueries; a derived table avoids both."
# MySQL refuses LIMIT in an IN subquery, so a sliced one is wrapped in a derived table; only a sliced
# one, since a derived table can't see the outer query's columns (a correlated subquery)
in_subquery(::MySQLBackend, sql) = occursin(r"\bLIMIT\b", sql) ? "SELECT * FROM ($sql) AS juango_in" : sql
# a Decimal parameter would arrive as text, which MySQL's arithmetic turns into a double
value_sql(::MySQLBackend, v::Decimal) = ("CAST(? AS DECIMAL(65, 30))", Any[v])

foreign_key_sql(b::MySQLBackend, table, col, reftable, refcol = "id"; on_delete = nothing) =
    "ALTER TABLE $(quote_name(b, table)) ADD CONSTRAINT $(quote_name(b, constraint_name(table, col, "fk", reftable, refcol))) " *
    "FOREIGN KEY ($(quote_name(b, col))) REFERENCES $(quote_name(b, reftable)) ($(quote_name(b, refcol)))" * on_delete_clause(b, on_delete)
# (InnoDB parses ON DELETE SET DEFAULT but refuses the table: Django's supports_on_delete_db_default is false here)
on_delete_clause(b::MySQLBackend, d) = d === :SET_DEFAULT ?
    throw(ArgumentError("MySQL and MariaDB don't support on_delete = :DB_SET_DEFAULT")) : invoke(on_delete_clause, Tuple{DatabaseBackend,Any}, b, d)

int_div_sql(::MySQLBackend, a, b) = "($a DIV $b)"
like_sensitive_sql(::MySQLBackend, col, pat) = "$col LIKE BINARY $pat ESCAPE '\\'"
supports_partial_indexes(::MySQLBackend) = false
supports_expression_indexes(::MySQLBackend) = false

table_exists(::MySQLBackend, table) =
    !isempty(execute("SELECT 1 FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?", [table]))
table_columns(::MySQLBackend, table) =
    [String(r[:column_name]) for r in execute("SELECT column_name AS column_name FROM information_schema.columns " *
                                              "WHERE table_schema = DATABASE() AND table_name = ? ORDER BY ordinal_position", [table])]
foreign_key_names(::MySQLBackend, table, col) =
    [String(r[:n]) for r in execute("SELECT constraint_name AS n FROM information_schema.key_column_usage WHERE table_schema = DATABASE() " *
                                    "AND table_name = ? AND column_name = ? AND referenced_table_name IS NOT NULL", [table, col])]

register_backend!("mysql", MySQLBackend)
register_backend!("mariadb", MySQLBackend)

# The server's version text (MariaDB's has "MariaDB" in it). Asked once per database URL.
const MYSQL_VERSION = Dict{String,String}()
const MARIADB_LOCK = ReentrantLock()
mysql_version(b::MySQLBackend) = lock(() -> get!(() -> string(execute("SELECT VERSION() AS v")[1][:v]), MYSQL_VERSION, b.url), MARIADB_LOCK)
"Whether the server is MariaDB (`vendor` says MySQL for both)."
is_mariadb(b::MySQLBackend) = occursin("MariaDB", mysql_version(b))
is_mariadb(::DatabaseBackend) = false
"The server's version numbers, `(8, 0, 36)` (MariaDB's own: `(11, 8, 2)`)."
function mysql_version_tuple(b::MySQLBackend)
    m = match(r"^(\d+)\.(\d+)(?:\.(\d+))?", mysql_version(b))
    m === nothing ? (0, 0, 0) : (parse(Int, m[1]), parse(Int, m[2]), m[3] === nothing ? 0 : parse(Int, m[3]))
end
# MariaDB 10.5+ has INSERT ... RETURNING; MySQL doesn't.
function supports_insert_returning(b::MySQLBackend)
    v = mysql_version(b)
    m = match(r"^(\d+)\.(\d+)", v)
    occursin("MariaDB", v) && m !== nothing && (parse(Int, m[1]), parse(Int, m[2])) >= (10, 5)
end

# Literals need only their quotes doubled here too: every connection sets NO_BACKSLASH_ESCAPES (above),
# so a backslash in a literal is an ordinary character and can't end it early. (Without that mode,
# `x\'` would.) Keep it in SQL_MODE.
# Bitwise results are unsigned on MySQL: made signed, and >> as a division, as Django does (#217)
bitwise_sql(::MySQLBackend, op, a, b) = op == ">>" ? "FLOOR($a / POW(2, $b))" :
    "CONVERT(($a $(op == "#" ? "^" : op) $b), SIGNED)"
