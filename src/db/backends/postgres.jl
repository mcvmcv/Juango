# PostgreSQL backend -----------------------------------------------------------------------------
#
# The SQL dialect. The driver (libpq through ccall) is in libpq.jl.

"""
    PostgresBackend(url)

PostgreSQL, through libpq. Selected by `settings.DATABASE = \"postgresql://user:pass@host:5432/dbname\"`
(or `postgres://`; libpq query parameters such as `?host=/var/run/postgresql` work).

A Dict setting's `"OPTIONS"` are Django's: `isolation_level` (`"read committed"`, `"repeatable read"`,
`"serializable"` or `"read uncommitted"`; the server's default, read committed, without it), `assume_role` (a role
each connection `SET ROLE`s to), `pool` (`Dict("max_size" => 20, "timeout" => 10)`: this database's pool, else
DATABASE_POOL_SIZE and DATABASE_POOL_TIMEOUT), `server_side_binding` (accepted: Juango always sends parameters
apart from the SQL), and any libpq connection parameter: `sslmode`, `sslrootcert`, `sslcert`, `sslkey`, `passfile`,
`service`, `connect_timeout`, `application_name`, `options`, ... (`client_encoding` stays UTF8).
"""
struct PostgresBackend <: DatabaseBackend
    url::String
    params::Vector{Pair{String,String}}        # libpq connection parameters from OPTIONS
    isolation_level::Union{Nothing,String}
    assume_role::Union{Nothing,String}
end
PostgresBackend(url::AbstractString) = PostgresBackend(String(url), Pair{String,String}[], nothing, nothing)
Base.:(==)(a::PostgresBackend, b::PostgresBackend) =
    a.url == b.url && a.params == b.params && a.isolation_level == b.isolation_level && a.assume_role == b.assume_role
Base.hash(b::PostgresBackend, h::UInt) = hash((b.url, b.params, b.isolation_level, b.assume_role), h)

vendor(::PostgresBackend) = "PostgreSQL"

# The server's version number (170004 for 17.4), asked once per database URL.
const PG_SERVER_VERSION = Dict{String,Int}()
const PG_SERVER_VERSION_LOCK = ReentrantLock()
"PostgreSQL's `server_version_num` (`170004`), as Django's `connection.pg_version`."
pg_server_version(b::PostgresBackend) = lock(PG_SERVER_VERSION_LOCK) do
    get!(() -> parse(Int, string(execute("SHOW server_version_num")[1][:server_version_num])), PG_SERVER_VERSION, b.url)
end

"The transaction isolation levels a database setting's OPTIONS may name (Django's)."
const ISOLATION_LEVELS = ("read committed", "read uncommitted", "repeatable read", "serializable")
function isolation_level_option(v, alias, hint)
    v === nothing && return nothing
    l = v isa Union{AbstractString,Symbol} ? replace(lowercase(string(v)), r"[_-]" => " ") : nothing
    l in ISOLATION_LEVELS && return l
    throw(ImproperlyConfigured("Invalid transaction isolation level $(v isa AbstractString ? "'$v'" : v) specified.\n" *
                               "Use one of $(join(("'$l'" for l in ISOLATION_LEVELS), ", ")), or $hint."))
end
"Django's OPTIONS `pool`: `true`, `false`, or a Dict of `max_size` and `timeout`."
function check_pool_option(v, alias)
    v isa Bool && return nothing
    v isa AbstractDict || throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']['pool'] must be true, false or a Dict, not $(typeof(v))"))
    for (k, x) in pairs(v)
        string(k) in ("max_size", "timeout") ||
            throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']['pool'] has an unknown option '$k' (it takes max_size and timeout)"))
        (string(k) == "max_size" ? x isa Integer : x isa Real) && x > 0 || throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']['pool']['$k'] must be a number > 0, not $(repr(x))"))
    end
    nothing
end

function backend_with_options(b::PostgresBackend, opts::AbstractDict; alias = "default")
    params = copy(b.params)
    level, role = b.isolation_level, b.assume_role
    known = pg_connection_keywords()
    for (k, v) in pairs(opts)
        key = string(k)
        if key == "isolation_level"
            level = isolation_level_option(v, alias, "nothing")
        elseif key == "assume_role"
            role = v === nothing || v == "" ? nothing : string(v)
        elseif key == "pool"
            check_pool_option(v, alias)
        elseif key == "server_side_binding"
            v isa Bool || throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS']['server_side_binding'] must be true or false"))
        elseif isempty(known) || key in known
            v === nothing || push!(params, key => string(v))
        else
            throw(ImproperlyConfigured("settings.DATABASES['$alias']['OPTIONS'] has an unknown option '$key' for PostgreSQL (it takes isolation_level, " *
                                       "assume_role, pool, server_side_binding and libpq's connection parameters: $(join(sort!(collect(known)), ", ")))"))
        end
    end
    PostgresBackend(b.url, params, level, role)
end

# The driver (libpq.jl):
#   pg_connect(url) -> PGConn
#   pg_close(conn)
#   pg_exec(conn, sql, params) -> (rows::Vector{Dict{Symbol,Any}}, affected::Int)
# pg_exec throws IntegrityError for constraint violations and DatabaseError for other errors.
function open_connection(b::PostgresBackend)
    params = b.params
    if b.isolation_level !== nothing                 # (sent with the connection: no round trip)
        params = vcat(params, ["options" => "-c default_transaction_isolation=" * replace(b.isolation_level, " " => "\\ ")])
    end
    conn = pg_connect(b.url, params)
    if b.assume_role !== nothing
        try
            pg_exec(conn, "SET ROLE " * quote_name(b, b.assume_role), Any[])
        catch
            pg_close(conn)
            rethrow()
        end
    end
    conn
end
close_connection(::PostgresBackend, conn) = pg_close(conn)
supports_pooling(::PostgresBackend) = true
connection_usable(::PostgresBackend, conn) = pg_usable(conn)
ping(::PostgresBackend, conn) = pg_ping(conn)

driver_rows(::PostgresBackend, conn, sql, params) = pg_exec(conn, sql, params)[1]
driver_rowcount(::PostgresBackend, conn, sql, params) = pg_exec(conn, sql, params)[2]
# iterator(): a server-side cursor, as Django's (WITH HOLD outside a transaction, so it outlives the DECLARE's own;
# the stream keeps its connection until it's closed); DISABLE_SERVER_SIDE_CURSORS reads the rows in one go
struct PGCursor
    name::String
end
const PG_CURSOR_SEQ = Threads.Atomic{Int}(0)
function open_row_stream(::PostgresBackend, conn, sql, params; hold::Bool = false, server_side::Bool = true)
    server_side || return BufferedRows(pg_exec(conn, sql, params)[1], 0)
    name = "_juango_curs_$(Threads.atomic_add!(PG_CURSOR_SEQ, 1) + 1)"
    pg_exec(conn, "DECLARE $name NO SCROLL CURSOR $(hold ? "WITH HOLD " : "")FOR $sql", params)
    PGCursor(name)
end
keeps_connection(::PostgresBackend, ::PGCursor) = true
next_rows!(::PostgresBackend, conn, h::PGCursor, n::Int) = pg_exec(conn, "FETCH FORWARD $n FROM $(h.name)", Any[])[1]
close_row_stream!(::PostgresBackend, conn, h::PGCursor) = (pg_exec(conn, "CLOSE $(h.name)", Any[]); nothing)
driver_insert_id(::PostgresBackend, conn, sql, params) = Int(only(values(only(pg_exec(conn, sql, params)[1]))))   # (the RETURNING column: id, or an AutoField's own)

placeholder(::PostgresBackend, i::Int) = "\$$i"

insert_sql(b::PostgresBackend, table, cols::Vector{String}; returning = "id") =
    invoke(insert_sql, Tuple{DatabaseBackend,Any,Vector{String}}, b, table, cols) * " RETURNING " * quote_name(b, returning)

# After inserting an explicit id, move the identity sequence past it so later inserts don't collide.
function sync_sequence(b::PostgresBackend, table, col = "id")
    t, c = quote_name(b, table), quote_name(b, col)
    # (a sequence can't go below 1: explicit ids of 0 or less, as Django's tests use, leave it where it starts;
    #  and it never goes back below its own last value, so ids of deleted rows aren't handed out again: #451)
    execute("SELECT setval(s.seq, GREATEST(COALESCE(m.mx, 1), 1, COALESCE(pg_sequence_last_value(s.seq), 1)), " *
            "COALESCE(m.mx >= 1, false) OR pg_sequence_last_value(s.seq) IS NOT NULL) " *
            "FROM (SELECT pg_get_serial_sequence(?, ?)::regclass AS seq) s, (SELECT MAX($c) AS mx FROM $t) m", [t, col])
    nothing
end

text_cast(::PostgresBackend, col) = "($col)::text"
# (an inet's text has its mask, 192.0.2.100/32: a text lookup compares HOST(), its address, as Django's)
text_cast(b::PostgresBackend, col, kind::Symbol) = kind === :ipaddress ? "HOST($col)" : text_cast(b, col)
# a Decimal parameter is typed from the other operand (bigint for F(:integer) / Value(Decimal("3.0")))
value_sql(::PostgresBackend, v::Decimal) = ("CAST(? AS NUMERIC)", Any[v])
# typed literals (a Case's then, an update's Value): an untyped parameter in a CASE resolves to text
value_sql(::PostgresBackend, v::Date) = ("CAST(? AS date)", Any[v])
value_sql(::PostgresBackend, v::DateTime) = ("CAST(? AS timestamp)", Any[v])
value_sql(::PostgresBackend, v::TimeZones.ZonedDateTime) = ("CAST(? AS timestamptz)", Any[v])
value_sql(::PostgresBackend, v::Time) = ("CAST(? AS time)", Any[v])
value_sql(::PostgresBackend, v::UUID) = ("CAST(? AS uuid)", Any[v])
value_sql(::PostgresBackend, v::Vector{UInt8}) = ("CAST(? AS bytea)", Any[v])

# Postgres has ILIKE, which can use trigram indexes. LOWER(...) LIKE would also work.
for (L, pre, post) in ((:icontains, "%", "%"), (:istartswith, "", "%"), (:iendswith, "%", ""))
    @eval lookup_sql(::PostgresBackend, ::Val{$(QuoteNode(L))}, col, v) =
        ("$col ILIKE ? ESCAPE '\\'", Any[$pre * escape_like(string(v)) * $post])
end

function alter_column_type_sql(b::PostgresBackend, table, col, ty)
    c = quote_name(b, col)
    # a PostGIS column changing dimension (PointField(dim = 3)): its values forced to the new one, as the typmod
    # refuses 2D values in a POINTZ column (Django's test_alter_geom_field_dim)
    m = match(r"^(geometry|geography)\((\w+?)(Z?), *-?[0-9]+\)$", ty)
    expr = m === nothing ? c :
        (isempty(m[3]) ? "ST_Force2D" : "ST_Force3D") * "(" * c * (m[1] == "geography" ? "::geometry" : "") * ")"
    "ALTER TABLE $(quote_name(b, table)) ALTER COLUMN $c TYPE $ty USING $expr::$(replace(ty, r" COLLATE .*$" => ""))"
end

foreign_key_names(::PostgresBackend, table, col) =
    [String(r[:conname]) for r in execute("""
        SELECT con.conname FROM pg_constraint con
        JOIN pg_class rel ON rel.oid = con.conrelid
        JOIN pg_namespace ns ON ns.oid = rel.relnamespace
        JOIN pg_attribute att ON att.attrelid = rel.oid AND att.attnum = ANY(con.conkey)
        WHERE con.contype = 'f' AND ns.nspname = current_schema() AND rel.relname = ? AND att.attname = ?""", [table, col])]

column_prereqs(::PostgresBackend, kind::Symbol) = kind === :citext ? ["CREATE EXTENSION IF NOT EXISTS citext"] :
    kind === :hstore ? ["CREATE EXTENSION IF NOT EXISTS hstore"] :
    kind === :geometry ? ["CREATE EXTENSION IF NOT EXISTS postgis"] :
    kind === :raster ? ["CREATE EXTENSION IF NOT EXISTS postgis", "CREATE EXTENSION IF NOT EXISTS postgis_raster"] : String[]

table_exists(::PostgresBackend, table) =
    !isempty(execute("SELECT 1 FROM information_schema.tables WHERE table_schema = current_schema() AND table_name = ?", [table]))
table_columns(::PostgresBackend, table) =
    [String(r[:column_name]) for r in execute("SELECT column_name FROM information_schema.columns " *
                                              "WHERE table_schema = current_schema() AND table_name = ? ORDER BY ordinal_position", [table])]

register_backend!("postgresql", PostgresBackend)
register_backend!("postgres", PostgresBackend)

supports_insert_returning(::PostgresBackend) = true

# advisory locks: held until the transaction ends (advisory_lock runs inside atomic)
function advisory_acquire(::PostgresBackend, name::String, timeout)
    timeout === nothing || execute("SET LOCAL lock_timeout = '$(round(Int, 1000 * timeout))ms'", Any[])
    try
        execute("SELECT 1 AS ok FROM (SELECT pg_advisory_xact_lock(CAST(? AS BIGINT))) AS juango_lock", Any[advisory_key(name)])
    catch e
        e isa DatabaseError && e.sqlstate == "55P03" && throw(DatabaseError("advisory_lock: timed out waiting for '$name'", "lock"))
        rethrow()
    end
    timeout === nothing || execute("SET LOCAL lock_timeout = 0", Any[])
end
advisory_release(::PostgresBackend, name::String) = nothing

bitwise_sql(::PostgresBackend, op, a, b) = "($a $op $b)"     # # is XOR here (#217)

# (#344) PostgreSQL keeps a CHECK's name when its column or table is renamed: the CHECK (col >= 0) is found by what it says
# about the column now, whatever its name, and dropped
function drop_positive_check_sql(b::PostgresBackend, table, col, cname)
    lit_(s) = sql_string_literal(b, s)
    """DO \$\$ DECLARE r record; BEGIN
         FOR r IN SELECT conname FROM pg_constraint
                  WHERE conrelid = $(lit_(quote_name(b, table)))::regclass AND contype = 'c'
                    AND pg_get_constraintdef(oid) = $(lit_("CHECK ((" * quote_name_if_needed(col) * " >= 0))")) LOOP
           EXECUTE format('ALTER TABLE %I DROP CONSTRAINT %I', $(lit_(table)), r.conname);
         END LOOP; END \$\$"""
end
# (how pg_get_constraintdef writes a column: bare when it's a plain lower-case name, else quoted)
quote_name_if_needed(c) = occursin(r"^[a-z_][a-z0-9_]*$", c) ? c : "\"" * replace(c, "\"" => "\"\"") * "\""
