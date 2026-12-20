# Database tools: flush, dbshell, inspectdb -------------------------------------------------------------

"The tables Juango manages (models in use, their join tables), without the migration records."
managed_tables() = unique([modelmeta(T).table for T in all_models()
                           if !modelmeta(T).proxy && model_in_use(T) && is_managed(T)])

"""
    flush_sql(; reset_sequences = true) -> Vector{String}

The statements `flush!` runs (`manage.jl sqlflush` prints them): empty every managed table, and
restart the ids where the database allows.
"""
function flush_sql(; reset_sequences = true)
    b = backend()
    tables = [t for t in managed_tables() if table_exists(b, t)]
    isempty(tables) && return String[]
    q(t) = quote_name(b, t)
    b isa PostgresBackend && return ["TRUNCATE " * join(q.(tables), ", ") * (reset_sequences ? " RESTART IDENTITY" : "") * " CASCADE"]
    if b isa MySQLBackend
        return vcat(["SET FOREIGN_KEY_CHECKS = 0"], [reset_sequences ? "TRUNCATE TABLE $(q(t))" : "DELETE FROM $(q(t))" for t in tables],
                    ["SET FOREIGN_KEY_CHECKS = 1"])
    end
    # SQLite: also the tables that reference these (transitively), as PostgreSQL's TRUNCATE ... CASCADE and Django's
    # sql_flush(allow_cascade): a row left pointing at a deleted one would fail the deferred foreign key check
    seen = Set(lowercase.(tables))
    refs = Dict(t => Set(lowercase(String(r[:table])) for r in execute("PRAGMA foreign_key_list($(q(t)))"))
                for t in introspect_tables())
    grew = true
    while grew
        grew = false
        for (t, to) in refs
            if !(lowercase(t) in seen) && !isempty(intersect(to, seen))
                push!(tables, t); push!(seen, lowercase(t)); grew = true
            end
        end
    end
    out = ["DELETE FROM $(q(t))" for t in tables]
    if reset_sequences && table_exists(b, "sqlite_sequence")
        push!(out, "DELETE FROM sqlite_sequence WHERE name IN (" * join([sql_string_literal(b, t) for t in tables], ", ") * ")")
    end
    out
end

"""
    sequence_reset_sql(apps = nothing) -> Vector{String}

PostgreSQL: statements that move each table's id sequence past its largest id (after rows were
loaded with explicit ids; `manage.jl sqlsequencereset app`). Other databases keep their counters
right themselves, so there are none.
"""
function sequence_reset_sql(apps = nothing; models = nothing)
    b = backend()
    b isa PostgresBackend || return String[]
    out = String[]
    for T in something(models, all_models())
        m = modelmeta(T)
        af = auto_pk_field(T)                        # (an AutoField(primary_key = true) of its own: its column, #277)
        (m.proxy || !model_in_use(T) || (is_composite(T) && af === nothing) || pk_kind(T) === :uuid) && continue
        apps === nothing || m.app in apps || continue
        t = quote_name(b, m.table)
        col = af === nothing ? "id" : column(af)
        c = quote_name(b, col)
        push!(out, "SELECT setval(pg_get_serial_sequence($(sql_string_literal(b, t)), $(sql_string_literal(b, col))), GREATEST(COALESCE(MAX($c), 1), 1), COALESCE(MAX($c) >= 1, false)) FROM $t")
    end
    out
end

"""
    flush!(; reset_sequences = true, inhibit_post_migrate = false) -> Int

Delete every row of every table Juango manages (not the record of applied migrations), then
recreate content types and permissions (not with `inhibit_post_migrate = true`, as Django's: when the
data that comes back next has its own); returns the number of tables emptied. Ids start
from 1 again where the database allows.
"""
function flush!(; reset_sequences = true, inhibit_post_migrate::Bool = false)
    b = backend()
    stmts = flush_sql(; reset_sequences = reset_sequences)
    isempty(stmts) && return 0
    if b isa MySQLBackend                                 # one connection, so SET FOREIGN_KEY_CHECKS applies
        atomic() do
            try
                foreach(execute, stmts[1:end-1])
            finally
                execute(stmts[end])                       # SET FOREIGN_KEY_CHECKS = 1
            end
        end
    else
        atomic(() -> foreach(execute, stmts))
    end
    tables = [t for t in managed_tables() if table_exists(b, t)]
    lock(() -> empty!(CT_CACHE), CT_LOCK)
    if !inhibit_post_migrate
        update_contenttypes!()
        update_permissions!()
    end
    length(tables)
end

"The parts of a database URL (percent-decoded; `nothing` where absent) and its query options."
function db_url_parts(url::AbstractString)
    m = match(r"^[A-Za-z][A-Za-z0-9+.-]*://(?:([^:@/]*)(?::([^@/]*))?@)?(\[[^\]]*\]|[^:/?]*)?(?::(\d+))?(?:/([^?]*))?(?:\?(.*))?$", url)
    m === nothing && throw(ImproperlyConfigured("can't parse the database URL"))
    dec(x) = x === nothing || isempty(x) ? nothing : URIs.unescapeuri(String(x))
    query = Dict{String,String}()
    m[6] === nothing || for kv in split(m[6], '&'; keepempty = false)
        k, v = occursin('=', kv) ? split(kv, '='; limit = 2) : (kv, "")
        query[URIs.unescapeuri(String(k))] = URIs.unescapeuri(String(v))
    end
    host = dec(m[3])
    host === nothing || (host = strip(host, ['[', ']']))
    (user = dec(m[1]), password = dec(m[2]), host = host, port = dec(m[4]), db = dec(m[5]), query = query)
end

"""
    dbshell_args(backend, parameters = String[]) -> (args, env)

The command line of the database's client (`psql`, `mysql`, `sqlite3`) and the environment variables it
needs, as Django's `DatabaseClient.settings_to_cmd_args_env`: the password goes in the environment
(`PGPASSWORD`, `MYSQL_PWD`), never in the arguments other users can see with `ps`. `parameters` are
passed to the client (`manage.jl dbshell -- --help`). `env` is `nothing` when there's nothing to set.
"""
function dbshell_args(b::PostgresBackend, parameters = String[])
    p = db_url_parts(b.url)
    q = merge(p.query, Dict(b.params))        # (the URL's libpq parameters, then OPTIONS')
    args = ["psql"]
    host = something(get(q, "host", nothing), p.host, Some(nothing))
    user = something(get(q, "user", nothing), p.user, Some(nothing))
    port = something(get(q, "port", nothing), p.port, Some(nothing))
    user === nothing || append!(args, ["-U", user])
    host === nothing || append!(args, ["-h", host])
    port === nothing || append!(args, ["-p", port])
    append!(args, parameters)
    p.db === nothing || push!(args, p.db)
    env = Dict{String,String}()
    password = something(get(q, "password", nothing), p.password, Some(nothing))
    password === nothing || (env["PGPASSWORD"] = password)
    for (opt, var) in ("sslmode" => "PGSSLMODE", "sslrootcert" => "PGSSLROOTCERT", "sslcert" => "PGSSLCERT", "sslkey" => "PGSSLKEY",
                       "service" => "PGSERVICE", "passfile" => "PGPASSFILE")
        haskey(q, opt) && (env[var] = q[opt])
    end
    args, isempty(env) ? nothing : env
end
function dbshell_args(b::MySQLBackend, parameters = String[])
    p = mysql_params(b.url)                    # (the user, host and port Juango connects with)
    o = mysql_options(b)                       # (the URL query's socket, charset and ssl, then OPTIONS')
    args = ["mysql"]
    haskey(o, "read_default_file") && push!(args, "--defaults-file=$(o["read_default_file"])")
    push!(args, "--user=$(p.user)")
    socket = get(o, "unix_socket", nothing)
    if socket !== nothing
        push!(args, "--socket=$socket")
    else
        append!(args, ["--host=$(p.host)", "--port=$(p.port)"])
    end
    haskey(o, "charset") && push!(args, "--default-character-set=$(o["charset"])")
    for k in ("ca", "cert", "key")
        v = get(get(o, "ssl", Dict{String,Any}()), k, nothing)
        v === nothing || push!(args, "--ssl-$k=$v")
    end
    isempty(p.db) || push!(args, p.db)
    append!(args, parameters)
    args, isempty(p.password) ? nothing : Dict("MYSQL_PWD" => p.password)
end
dbshell_args(b::SQLiteBackend, parameters = String[]) = (vcat(["sqlite3", b.path], parameters), nothing)
dbshell_args(b::DatabaseBackend, parameters = String[]) = throw(ArgumentError("dbshell doesn't know the client for $(vendor(b))"))

"""
    dbshell_cmd(parameters = String[]) -> Cmd

The command-line client for the current database (`sqlite3`, `psql` or `mysql`), as
`manage.jl dbshell` runs it: its password, if any, is in the command's environment.
"""
function dbshell_cmd(parameters = String[])
    args, env = dbshell_args(backend(), collect(String, parameters))
    c = Cmd(args)
    env === nothing ? c : addenv(c, env)
end

"""
    dbshell(parameters = String[])

Run the database's client (`manage.jl dbshell [-- parameters]`). Ctrl-C goes to the client (to cancel
a query) rather than to Julia. A client that isn't installed, or that exits with an error, is a
`CommandError` (which doesn't show the password).
"""
function dbshell(parameters = String[])
    c = dbshell_cmd(parameters)
    exe = first(c.exec)
    Sys.which(exe) === nothing && throw(CommandError("You appear not to have the '$exe' program installed or on your path."))
    p = disable_sigint(() -> run(ignorestatus(c)))      # (ignorestatus: Julia's ProcessFailedException would show the environment)
    p.exitcode == 0 || throw(CommandError(dbshell_failure(c, p)))
    nothing
end
"dbshell's message for a client that failed: its arguments, not its environment (which holds the password)."
dbshell_failure(c::Cmd, p) = "\"$(join(c.exec, ' '))\" returned non-zero exit status $(p.exitcode)."

# --- inspectdb ------------------------------------------------------------------------------------------

"Tables of the current database (not Juango's migration records), sorted; views too with `include_views`."
function introspect_tables(; include_views::Bool = false, include_partitions::Bool = true)
    b = backend()
    types = include_views ? "('BASE TABLE', 'VIEW')" : "('BASE TABLE')"
    # (PostgreSQL: a table's partitions only with include_partitions, as Django's get_table_list)
    rows = b isa PostgresBackend ?
        execute("SELECT table_name AS name FROM information_schema.tables WHERE table_schema = current_schema() AND table_type IN $types" *
                (include_partitions ? "" : " AND table_name NOT IN (SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace " *
                                           "WHERE c.relispartition AND n.nspname = current_schema())")) :
        b isa MySQLBackend ?
        execute("SELECT table_name AS name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_type IN $types") :
        execute("SELECT name FROM sqlite_master WHERE type IN ($(include_views ? "'table', 'view'" : "'table'")) AND name NOT LIKE 'sqlite_%'")
    sort([String(r[:name]) for r in rows if String(r[:name]) != "juango_migrations"])
end

"""
    django_table_names(; only_existing = false) -> Vector{String}

The tables of the installed models Juango manages, join tables too (Django's `introspection.django_table_names`),
sorted; with `only_existing`, only those the database has.
"""
function django_table_names(; only_existing::Bool = false)
    ts = sort(managed_tables())
    only_existing || return ts
    have = Set(introspect_tables())
    [t for t in ts if t in have]
end

"The installed models whose tables are among `tables` (Django's `introspection.installed_models`)."
installed_models(tables) = Set{Any}(T for T in all_models()
                                    if !(T <: AutoThrough) && !modelmeta(T).proxy && model_in_use(T) && modelmeta(T).table in tables)

"A table's primary key column (the first, for a composite key), or `nothing` (Django's `get_primary_key_column`)."
function introspect_primary_key_column(table)
    cols = introspect_primary_key_columns(table)
    isempty(cols) ? nothing : cols[1]
end

"""
Whether a table's column is numbered by the database: a PostgreSQL identity or serial, MySQL's AUTO_INCREMENT, or
SQLite's INTEGER PRIMARY KEY (inspectdb writes an `AutoField` for it, as Django's).
"""
function introspect_autoincrement(table, col)
    b = backend()
    if b isa PostgresBackend
        r = execute("SELECT pg_get_serial_sequence(?, ?) AS s", [quote_name(b, table), col])
        return !isempty(r) && only(r)[:s] !== nothing && only(r)[:s] !== missing
    elseif b isa MySQLBackend
        r = execute("SELECT EXTRA AS e FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?", [table, col])
        return !isempty(r) && occursin("auto_increment", lowercase(string(only(r)[:e])))
    else
        info = execute("PRAGMA table_info($(quote_name(b, table)))")
        pks = [r for r in info if r[:pk] > 0]
        return length(pks) == 1 && pks[1][:name] == col && uppercase(string(pks[1][:type])) == "INTEGER"
    end
end

"A table's primary key columns, in the key's order (Django's `get_primary_key_columns`); empty without one."
function introspect_primary_key_columns(table)
    for c in values(introspect_constraints(table))
        c.primary_key && !isempty(c.columns) && return collect(String, c.columns)
    end
    String[]
end

"A table's foreign keys: column => `(referenced column, referenced table)` (Django's `get_relations`)."
function introspect_relations(table)
    Dict(c.columns[1] => (c.foreign_key[2], c.foreign_key[1]) for c in values(introspect_constraints(table))
         if c.foreign_key !== nothing && length(c.columns) == 1)
end

"""
    introspect_comments(table) -> (table = comment or nothing, columns = Dict(column => comment))

The table's and its columns' comments (`Meta(db_table_comment)`, `db_comment`) in the database. SQLite keeps none.
"""
function introspect_comments(table)
    b = backend()
    cols = Dict{String,String}()
    tc = nothing
    if b isa PostgresBackend
        for r in execute("SELECT a.attname AS c, col_description(a.attrelid, a.attnum) AS d FROM pg_attribute a " *
                         "JOIN pg_class cl ON cl.oid = a.attrelid JOIN pg_namespace n ON n.oid = cl.relnamespace " *
                         "WHERE cl.relname = ? AND n.nspname = current_schema() AND a.attnum > 0 AND NOT a.attisdropped", [table])
            r[:d] === nothing || r[:d] === missing || (cols[String(r[:c])] = String(r[:d]))
        end
        rows = execute("SELECT obj_description(cl.oid, 'pg_class') AS d FROM pg_class cl JOIN pg_namespace n ON n.oid = cl.relnamespace " *
                       "WHERE cl.relname = ? AND n.nspname = current_schema()", [table])
        isempty(rows) || rows[1][:d] === nothing || rows[1][:d] === missing || (tc = String(rows[1][:d]))
    elseif b isa MySQLBackend
        for r in execute("SELECT column_name AS c, column_comment AS d FROM information_schema.columns " *
                         "WHERE table_schema = DATABASE() AND table_name = ?", [table])
            isempty(String(r[:d])) || (cols[String(r[:c])] = String(r[:d]))
        end
        rows = execute("SELECT table_comment AS d FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?", [table])
        isempty(rows) || isempty(String(rows[1][:d])) || (tc = String(rows[1][:d]))
    end
    (table = tc, columns = cols)
end

"""
    introspect_column_defaults(table) -> Dict{String,String}

The DEFAULT of each of a table's columns that has one, as the database shows it (`"0"`, `"'x'::character varying"`,
`"CURRENT_TIMESTAMP"`). A sequence's `nextval(...)` is left out.
"""
function introspect_column_defaults(table)
    b = backend()
    out = Dict{String,String}()
    rows = b isa SQLiteBackend ? [(c = r[:name], d = r[:dflt_value]) for r in execute("PRAGMA table_info($(quote_name(b, table)))")] :
        [(c = r[:c], d = r[:d]) for r in execute("SELECT column_name AS c, column_default AS d FROM information_schema.columns " *
                                                  "WHERE table_schema = $(b isa PostgresBackend ? "current_schema()" : "DATABASE()") AND table_name = ?", [table])]
    for r in rows
        (r.d === nothing || r.d === missing) && continue
        d = string(r.d)
        b isa MySQLBackend && uppercase(d) == "NULL" && continue          # (MariaDB shows a nullable column's no-default as NULL)
        b isa PostgresBackend && startswith(d, "nextval(") && continue
        out[string(r.c)] = d
    end
    out
end

"""
    remove_stale_defaults(; dry_run = false, verbose = true, models = all_models(), database = nothing) -> Vector{String}

Drop the column DEFAULTs that Juango before #455 wrote for a field's `default` (only `db_default` is a column
DEFAULT now, as Django's: a field's `default` is filled in by the ORM). Every column of the models' tables that has
a DEFAULT in the database but no `db_default` loses it; returns the statements (`dry_run`: only returns them).
Run it after `migrate`, once per database (`database`: an alias of `DATABASES`, else the current one; only the models
the routers migrate there, as `migrate --database`; `models`: only their tables). Django has no counterpart (it never
wrote such defaults).

PostgreSQL and MySQL: `ALTER TABLE ... ALTER COLUMN ... DROP DEFAULT`. SQLite can't drop a default, so the table
is made again from its own stored definition with those DEFAULT clauses taken out (`sqlite_remake_without_defaults_sql`):
it keeps the columns its model doesn't know, its constraints, indexes and triggers, and its AUTOINCREMENT counter
(#469). A table whose stored definition can't be read that way is left alone, with a note. (The stored definition
is never edited in place: no `PRAGMA writable_schema`.)
"""
remove_stale_defaults(; database = nothing, kw...) = with_db(() -> remove_stale_defaults_here(; kw...), database)
function remove_stale_defaults_here(; dry_run::Bool = false, verbose::Bool = true, models = all_models())
    b = backend()
    db = current_alias()
    models = [T for T in models if migrate_allowed(db, modelmeta(T).app; model = T)]
    log(msg) = verbose && println(cmd_stdout(), msg)
    stmts = String[]
    for (name, t) in sort(collect(models_state(models)); by = first)
        table_exists(b, name) || continue
        defaults = introspect_column_defaults(name)
        stale = [c.name for c in t.columns if c.generated === nothing && c.db_default === nothing && c.of !== :identity && haskey(defaults, c.name)]
        isempty(stale) && continue
        if can_alter_table(b)
            for c in stale
                push!(stmts, "ALTER TABLE $(quote_name(b, name)) ALTER COLUMN $(quote_name(b, c)) DROP DEFAULT")
                log("  Dropping the default of $name.$c ($(defaults[c]))")
            end
        else
            remake = sqlite_remake_without_defaults_sql(b, name, stale)
            if remake === nothing
                log("  Note: $name's stored definition can't be read to make it again: its defaults stay ($(join(stale, ", ")))")
                continue
            end
            append!(stmts, remake)
            log("  Making $name again without the defaults of $(join(stale, ", "))")
        end
    end
    isempty(stmts) && log("No stale column defaults.")
    # (SQLite: the foreign keys are off while the tables are made again, as a migration's, #341)
    dry_run || isempty(stmts) || schema_atomic() do
        foreach(execute, stmts)
    end
    stmts
end

# --- SQLite: a table made again from its stored definition (remove_stale_defaults, #469) ---

"The index of the closing quote of the quoted name or string that starts at `i` (`'`, `\"`, `` ` `` or `[`), or `nothing`."
function sqlite_quoted_end(s::AbstractString, i::Int)
    q = s[i] == '[' ? ']' : s[i]
    j = i
    while true
        j = findnext(q, s, nextind(s, j))
        j === nothing && return nothing
        # (a doubled quote is one quote character inside it)
        q != ']' && j < lastindex(s) && s[nextind(s, j)] == q ? (j = nextind(s, j)) : return j
    end
end

"""
    sqlite_table_parts(sql) -> (items, tail) or nothing

A stored `CREATE TABLE` statement's column definitions and table constraints, split at the commas between them, and
what follows their closing parenthesis (`WITHOUT ROWID`, `STRICT`). Quoted names and strings, and parentheses, are
skipped over; `nothing` for SQL that has comments, or isn't a table definition.
"""
function sqlite_table_parts(sql::AbstractString)
    items, depth, start, i = String[], 0, 0, firstindex(sql)
    while i <= lastindex(sql)
        ch = sql[i]
        if ch in ('\'', '"', '`', '[')
            i = sqlite_quoted_end(sql, i)
            i === nothing && return nothing
        elseif ch in ('-', '/') && i < lastindex(sql) && sql[nextind(sql, i)] == (ch == '-' ? '-' : '*')
            return nothing
        elseif ch == '('
            depth += 1
            depth == 1 && start == 0 && (start = nextind(sql, i))
        elseif ch == ')'
            depth -= 1
            depth < 0 && return nothing
            if depth == 0 && start != 0
                push!(items, strip(sql[start:prevind(sql, i)]))
                return items, sql[nextind(sql, i):end]
            end
        elseif ch == ',' && depth == 1
            push!(items, strip(sql[start:prevind(sql, i)]))
            start = nextind(sql, i)
        end
        i = nextind(sql, i)
    end
    nothing
end

"The column an item of a table definition defines (unquoted), or `nothing` for a table constraint."
function sqlite_item_column(item::AbstractString)
    isempty(item) && return nothing
    if item[1] in ('"', '`', '[')
        j = sqlite_quoted_end(item, 1)
        j === nothing && return nothing
        inner = item[nextind(item, 1):prevind(item, j)]
        return item[1] == '[' ? inner : replace(inner, item[1] ^ 2 => string(item[1]))
    end
    m = match(r"^([A-Za-z_][A-Za-z0-9_$]*)", item)
    m === nothing && return nothing
    uppercase(m[1]) in ("CONSTRAINT", "PRIMARY", "UNIQUE", "CHECK", "FOREIGN") ? nothing : String(m[1])
end

"""
A column definition without its `DEFAULT` clause (a literal, a signed number, a keyword such as `CURRENT_TIMESTAMP`, or
an expression in parentheses), or `nothing` when it has none or it can't be found.
"""
function sqlite_strip_default(item::AbstractString)
    word(c) = isletter(c) || isdigit(c) || c == '_' || c == '$'
    n = lastindex(item)
    i, depth = firstindex(item), 0
    while i <= n
        ch = item[i]
        if ch in ('\'', '"', '`', '[')
            i = sqlite_quoted_end(item, i)
            i === nothing && return nothing
        elseif ch == '('
            depth += 1
        elseif ch == ')'
            depth -= 1
        elseif depth == 0 && (i == firstindex(item) || !word(item[prevind(item, i)])) &&
               startswith(SubString(item, i), r"default(?![A-Za-z0-9_$])"i)
            j = i + 7                                           # ("DEFAULT" is 7 bytes)
            while j <= n && isspace(item[j])
                j = nextind(item, j)
            end
            j > n && return nothing
            e = nothing
            if item[j] == '('                                   # an expression
                d, k = 0, j
                while k <= n
                    c = item[k]
                    if c in ('\'', '"', '`', '[')
                        k = sqlite_quoted_end(item, k)
                        k === nothing && return nothing
                    elseif c == '('
                        d += 1
                    elseif c == ')'
                        d -= 1
                        d == 0 && (e = k; break)
                    end
                    k = nextind(item, k)
                end
            elseif item[j] == '\''                             # a string
                e = sqlite_quoted_end(item, j)
            elseif item[j] in ('x', 'X') && j < n && item[nextind(item, j)] == '\''      # a blob
                e = sqlite_quoted_end(item, nextind(item, j))
            else                                                # a (signed) number or a keyword
                k, prev = j, ' '
                item[k] in ('+', '-') && (prev = item[k]; k = nextind(item, k))
                while k <= n && (word(item[k]) || item[k] == '.' || item[k] in ('+', '-') && prev in ('e', 'E'))
                    prev = item[k]
                    e = k
                    k = nextind(item, k)
                end
            end
            e === nothing && return nothing
            before, after = rstrip(item[firstindex(item):prevind(item, i)]), lstrip(item[nextind(item, e):end])
            return isempty(after) ? String(before) : before * " " * after
        end
        i = nextind(item, i)
    end
    nothing
end

"""
    sqlite_remake_without_defaults_sql(b, table, columns) -> Vector{String} or nothing

The statements that make a SQLite table again without the DEFAULT of `columns`: its stored definition with those
DEFAULT clauses taken out, as `new__<table>`; the rows copied (the generated columns are computed again); the old table
dropped and the new one renamed; its indexes and triggers made again from their stored SQL; and its AUTOINCREMENT
counter kept. Every other column (those its model doesn't know too), constraint, index and trigger stays as it was.
`nothing` when the stored definition can't be read that way (a column's DEFAULT isn't found). Run them with the
foreign keys off (`schema_atomic`), as a migration's table remakes.
"""
function sqlite_remake_without_defaults_sql(b::SQLiteBackend, table::AbstractString, columns)
    rows = execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", Any[table])
    isempty(rows) && return nothing
    parts = sqlite_table_parts(string(rows[1][:sql]))
    parts === nothing && return nothing
    items, tail = parts
    want, done = Set{String}(columns), Set{String}()
    for (k, it) in enumerate(items)
        c = sqlite_item_column(it)
        (c === nothing || !(c in want)) && continue
        stripped = sqlite_strip_default(it)
        stripped === nothing && return nothing
        items[k] = stripped
        push!(done, c)
    end
    done == want || return nothing
    q(s) = quote_name(b, s)
    tmp = "new__" * table
    cols = [q(string(r[:name])) for r in execute("PRAGMA table_xinfo($(q(table)))") if r[:hidden] == 0]
    extra = [string(r[:sql]) for r in execute("SELECT sql FROM sqlite_master WHERE tbl_name = ? AND type IN ('index', 'trigger') " *
                                              "AND sql IS NOT NULL ORDER BY type = 'trigger', name", Any[table])]
    seq = table_exists(b, "sqlite_sequence") ? execute("SELECT seq FROM sqlite_sequence WHERE name = ?", Any[table]) : []
    stmts = ["CREATE TABLE $(q(tmp)) (" * join(items, ", ") * ")" * tail,
             "INSERT INTO $(q(tmp)) ($(join(cols, ", "))) SELECT $(join(cols, ", ")) FROM $(q(table))",
             "DROP TABLE $(q(table))",
             "ALTER TABLE $(q(tmp)) RENAME TO $(q(table))"]
    append!(stmts, extra)
    if !isempty(seq)            # (the counter, not the rows' largest id: ids of deleted rows aren't used again)
        push!(stmts, "DELETE FROM sqlite_sequence WHERE name = $(lit(b, String(table)))",
              "INSERT INTO sqlite_sequence (name, seq) VALUES ($(lit(b, String(table))), $(Int(seq[1][:seq])))")
    end
    stmts
end

"Columns of a table: `(name, type, max_length, null, pk, precision, scale)`."
function introspect_columns(table)
    b = backend()
    if b isa SQLiteBackend
        return [(name = String(r[:name]), type = lowercase(String(r[:type])), max_length = nothing,
                 null = r[:notnull] == 0 && r[:pk] == 0, pk = r[:pk] != 0, precision = nothing, scale = nothing)   # (a key is never NULL)
                for r in execute("PRAGMA table_info($(quote_name(b, table)))")]
    end
    schema = b isa PostgresBackend ? "current_schema()" : "DATABASE()"
    pks = Set(String(r[:c]) for r in execute(
        "SELECT kcu.column_name AS c FROM information_schema.table_constraints tc JOIN information_schema.key_column_usage kcu " *
        "ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema AND tc.table_name = kcu.table_name " *
        "WHERE tc.constraint_type = 'PRIMARY KEY' AND tc.table_schema = $schema AND tc.table_name = ?", [table]))
    rows = execute("SELECT column_name AS c, data_type AS t, character_maximum_length AS l, is_nullable AS n, " *
                   "numeric_precision AS np, numeric_scale AS ns" *
                   (b isa MySQLBackend ? ", column_type AS ct" : b isa PostgresBackend ? ", udt_name AS u" : "") *
                   " FROM information_schema.columns WHERE table_schema = $schema AND table_name = ? ORDER BY ordinal_position", [table])
    # (an extension's type, hstore or citext, is PostgreSQL's "USER-DEFINED": its own name instead)
    [(name = String(r[:c]), type = lowercase(String(b isa MySQLBackend ? r[:ct] : b isa PostgresBackend && r[:t] == "USER-DEFINED" ? r[:u] : r[:t])),
      max_length = r[:l] === nothing ? nothing : Int(r[:l]), null = String(r[:n]) == "YES", pk = String(r[:c]) in pks,
      precision = r[:np] === nothing ? nothing : Int(r[:np]), scale = r[:ns] === nothing ? nothing : Int(r[:ns])) for r in rows]
end

"""
    introspect_constraints(table) -> Dict{String,NamedTuple}

A table's constraints and indexes in the database, by name (Django's
`connection.introspection.get_constraints`): each has `columns` (column names; an expression is
`""`), `primary_key`, `unique`, `foreign_key` (`(table, column)` or `nothing`), `check`, `index`,
`type` (the index method as Django names it: `"idx"` for a B-tree index, else e.g. "gin", "hash"; or `nothing`),
`orders` (an index's `"ASC"`/`"DESC"` per key column; empty for other constraints, and on PostgreSQL for methods
without an order) and `options` (PostgreSQL: an index's storage parameters, `["fillfactor=80"]`, or `nothing`). A primary key with no name of its own
(SQLite) is `"__primary__"`; SQLite's unnamed foreign keys are `"fk_<n>"`.
"""
index_type(method) = (m = lowercase(method); m == "btree" ? "idx" : m)      # (Django's Index.suffix for a B-tree)
function introspect_constraints(table)
    b = backend()
    out = Dict{String,NamedTuple{(:columns, :primary_key, :unique, :foreign_key, :check, :index, :type, :orders, :options),
                                 Tuple{Vector{String},Bool,Bool,Union{Nothing,Tuple{String,String}},Bool,Bool,Union{Nothing,String},
                                       Vector{String},Union{Nothing,Vector{String}}}}}()
    entry(cols; pk = false, unique = false, fk = nothing, check = false, index = false, type = nothing, orders = String[], options = nothing) =
        (columns = collect(String, cols), primary_key = pk, unique = unique, foreign_key = fk, check = check, index = index, type = type,
         orders = collect(String, orders), options = options)
    splitcols(x) = x === nothing || x === missing ? String[] : String.(split(String(x), ','; keepempty = true))
    if b isa SQLiteBackend
        q = quote_name(b, table)
        pk = [String(r[:name]) for r in sort(execute("PRAGMA table_info($q)"); by = r -> r[:pk]) if r[:pk] != 0]
        isempty(pk) || (out["__primary__"] = entry(pk; pk = true, unique = true))
        for r in execute("PRAGMA index_list($q)")
            name = String(r[:name])
            cols = [r2[:name] === nothing || r2[:name] === missing ? "" : String(r2[:name]) for r2 in execute("PRAGMA index_info($(quote_name(b, name)))")]
            if String(r[:origin]) == "pk"
                out["__primary__"] = entry(cols; pk = true, unique = true); continue
            end
            orders = [r2[:desc] == 1 ? "DESC" : "ASC" for r2 in execute("PRAGMA index_xinfo($(quote_name(b, name)))") if r2[:key] == 1]
            out[name] = entry(cols; unique = r[:unique] != 0, index = true, type = "idx", orders = orders)
        end
        for r in execute("PRAGMA foreign_key_list($q)")
            name = "fk_$(r[:id])"
            prev = get(out, name, nothing)
            cols = prev === nothing ? String[String(r[:from])] : [prev.columns; String(r[:from])]
            out[name] = entry(cols; fk = (String(r[:table]), r[:to] === nothing || r[:to] === missing ? "id" : String(r[:to])))
        end
        # named CHECK and UNIQUE constraints, from the CREATE TABLE statement
        rows = execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", [table])
        if !isempty(rows) && rows[1][:sql] !== nothing
            sql = String(rows[1][:sql])
            for m in eachmatch(r"CONSTRAINT\s+[\"`]?(\w+)[\"`]?\s+(CHECK|UNIQUE)\s*\(((?:[^()]|\((?:[^()]|\([^()]*\))*\))*)\)"i, sql)
                if uppercase(m[2]) == "CHECK"
                    out[m[1]] = entry(String[]; check = true)
                else
                    out[m[1]] = entry([strip(c, ['"', '`', ' ']) for c in split(m[3], ',')]; unique = true)
                end
            end
        end
    elseif b isa PostgresBackend
        for r in execute("SELECT con.conname AS name, con.contype AS type, ft.relname AS ftable, " *
                         "(SELECT string_agg(a.attname, ',' ORDER BY u.ord) FROM unnest(con.conkey) WITH ORDINALITY u(attnum, ord) " *
                         " JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = u.attnum) AS cols, " *
                         "(SELECT string_agg(a.attname, ',' ORDER BY u.ord) FROM unnest(con.confkey) WITH ORDINALITY u(attnum, ord) " *
                         " JOIN pg_attribute a ON a.attrelid = con.confrelid AND a.attnum = u.attnum) AS fcols " *
                         "FROM pg_constraint con JOIN pg_class cl ON cl.oid = con.conrelid JOIN pg_namespace n ON n.oid = cl.relnamespace " *
                         "LEFT JOIN pg_class ft ON ft.oid = con.confrelid WHERE cl.relname = ? AND n.nspname = current_schema()", [table])
            t = String(r[:type])
            out[String(r[:name])] = entry(splitcols(r[:cols]); pk = t == "p", unique = t in ("p", "u"), check = t == "c",
                                          fk = t == "f" ? (String(r[:ftable]), first(splitcols(r[:fcols]))) : nothing)
        end
        for r in execute("SELECT ic.relname AS name, ix.indisunique AS uniq, ix.indisprimary AS pk, am.amname AS method, " *
                         "(SELECT string_agg(COALESCE(a.attname, ''), ',' ORDER BY u.ord) FROM unnest(ix.indkey::int2[]) WITH ORDINALITY u(attnum, ord) " *
                         " LEFT JOIN pg_attribute a ON a.attrelid = ix.indrelid AND a.attnum = u.attnum) AS cols, " *
                         "(SELECT string_agg(CASE WHEN o & 1 = 1 THEN 'DESC' ELSE 'ASC' END, ',' ORDER BY u.ord) " *
                         " FROM unnest(ix.indoption::int2[]) WITH ORDINALITY u(o, ord)) AS orders, " *
                         "array_to_string(ic.reloptions, '\x1f') AS options " *
                         "FROM pg_index ix JOIN pg_class ic ON ic.oid = ix.indexrelid JOIN pg_class t ON t.oid = ix.indrelid " *
                         "JOIN pg_namespace n ON n.oid = t.relnamespace JOIN pg_am am ON am.oid = ic.relam " *
                         "WHERE t.relname = ? AND n.nspname = current_schema()", [table])
            name = String(r[:name])
            prev = get(out, name, nothing)
            method = String(r[:method])
            opts = r[:options] === nothing || r[:options] === missing ? nothing : String.(split(String(r[:options]), '\x1f'))
            # a B-tree index is Django's plain "idx", unless it's a BTreeIndex (named ..._btree, or with storage parameters)
            type = method == "btree" && (endswith(name, "_btree") || opts !== nothing) ? "btree" : index_type(method)
            orders = method == "btree" ? splitcols(r[:orders]) : String[]
            if prev === nothing
                out[name] = entry(splitcols(r[:cols]); pk = r[:pk] == true, unique = r[:uniq] == true, index = true, type = type,
                                  orders = orders, options = opts)
            else                                       # the index behind a primary key or unique constraint
                out[name] = merge(prev, (index = true, type = type, orders = orders, options = opts))
            end
        end
    else
        for r in execute("SELECT tc.constraint_name AS name, tc.constraint_type AS type, kcu.column_name AS col, " *
                         "kcu.referenced_table_name AS ftable, kcu.referenced_column_name AS fcol " *
                         "FROM information_schema.table_constraints tc LEFT JOIN information_schema.key_column_usage kcu " *
                         "ON kcu.constraint_name = tc.constraint_name AND kcu.table_schema = tc.table_schema AND kcu.table_name = tc.table_name " *
                         "WHERE tc.table_schema = DATABASE() AND tc.table_name = ? ORDER BY tc.constraint_name, kcu.ordinal_position", [table])
            name, t = String(r[:name]), uppercase(String(r[:type]))
            prev = get(out, name, nothing)
            col = r[:col] === nothing || r[:col] === missing ? String[] : String[String(r[:col])]
            cols = prev === nothing ? col : [prev.columns; col]
            out[name] = entry(cols; pk = t == "PRIMARY KEY", unique = t in ("PRIMARY KEY", "UNIQUE"), check = t == "CHECK",
                              fk = t == "FOREIGN KEY" ? (String(r[:ftable]), String(r[:fcol])) : nothing)
        end
        keyed = Set(keys(out))                         # constraints whose columns are known already
        for r in execute("SELECT index_name AS name, non_unique AS nu, column_name AS col, index_type AS method, collation AS coll " *
                         "FROM information_schema.statistics WHERE table_schema = DATABASE() AND table_name = ? " *
                         "ORDER BY index_name, seq_in_index", [table])
            name = String(r[:name])
            col = r[:col] === nothing || r[:col] === missing ? "" : String(r[:col])
            prev = get(out, name, nothing)
            ord = r[:coll] == "D" ? "DESC" : "ASC"
            if name in keyed                           # the index behind a key constraint
                out[name] = merge(prev, (index = true, type = index_type(String(r[:method])), orders = [prev.orders; ord]))
            elseif prev === nothing
                out[name] = entry([col]; pk = name == "PRIMARY", unique = r[:nu] == 0, index = true, type = index_type(String(r[:method])),
                                  orders = [ord])
            else
                out[name] = merge(prev, (columns = [prev.columns; col], orders = [prev.orders; ord]))
            end
        end
    end
    out
end

model_name_for(table) = join(uppercasefirst.(split(replace(table, r"[^A-Za-z0-9]+" => "_"), '_'; keepempty = false)))

"PostgreSQL's range types and their fields (Django's inspectdb)."
const PG_RANGE_FIELDS = Dict("int4range" => "IntegerRangeField", "int8range" => "BigIntegerRangeField", "numrange" => "DecimalRangeField",
                             "tstzrange" => "DateTimeRangeField", "tsrange" => "DateTimeRangeField", "daterange" => "DateRangeField")
"The field definition for an introspected column (and a note when the type is a guess)."
function field_for(col; table = nothing)
    t = col.type
    t in ("geometry", "geography") && table !== nothing && return geometry_field_for(table, col.name, t == "geography")
    t == "raster" && return "RasterField()", ""
    m = match(r"^(?:character varying|varchar|nvarchar|char|character)\s*(?:\((\d+)\))?", t)
    m !== nothing && return "CharField(max_length = $(something(col.max_length, m[1] === nothing ? nothing : parse(Int, m[1]), 255)))", ""
    occursin(r"^tinyint\(1\)|^bool", t) && return "BooleanField()", ""
    t == "interval" && return "DurationField()", ""               # before "int"
    haskey(PG_RANGE_FIELDS, t) && return PG_RANGE_FIELDS[t] * "()", ""   # (int4range: before "int" too)
    t == "hstore" && return "HStoreField()", ""
    if occursin(r"int|serial", t)
        pos = occursin("unsigned", t)                       # MySQL
        occursin(r"^(smallint|int2|smallserial|tinyint|mediumint)", t) && return (pos ? "PositiveSmallIntegerField()" : "SmallIntegerField()"), ""
        occursin(r"^(bigint|int8|bigserial)", t) && return (pos ? "PositiveBigIntegerField()" : "BigIntegerField()"), ""
        return (pos ? "PositiveIntegerField()" : "IntegerField()"), ""
    end
    occursin(r"^(text|clob|longtext|mediumtext|tinytext|citext)", t) && return "TextField()", ""
    if occursin(r"^(numeric|decimal)", t)
        m = match(r"\((\d+)\s*,\s*(\d+)\)", t)          # SQLite and MySQL spell it out in the type
        p, s = m !== nothing ? (parse(Int, m[1]), parse(Int, m[2])) : (col.precision, col.scale)
        p === nothing ? (return "DecimalField()", "") :           # an unconstrained NUMERIC (PostgreSQL, SQLite)
                        (return "DecimalField(max_digits = $p, decimal_places = $(something(s, 0)))", "")
    end
    occursin(r"real|double|float|numeric|decimal", t) && return "FloatField()", ""
    occursin(r"^timestamp|^datetime", t) && return "DateTimeField()", ""
    t == "date" && return "DateField()", ""
    occursin(r"^time(\(\d\))?( without time zone)?$", t) && return "TimeField()", ""
    occursin(r"^json", t) && return "JSONField()", ""
    t == "uuid" && return "UUIDField()", ""
    occursin(r"^(bytea|blob|longblob|mediumblob|tinyblob|binary|varbinary)", t) && return "BinaryField()", ""
    t == "inet" && return "GenericIPAddressField()", ""
    "TextField()", "  # TODO: check the type (was $(t))"
end

"""
A PostGIS column's field, from geometry_columns / geography_columns (Django's PostGIS introspection):
`PointField()`, `PolygonField(srid = 2276)`, `PointField(geography = true)`, `PointField(dim = 3)` for Z coordinates;
`GeometryField()` when the type isn't known.
"""
function geometry_field_for(table, column, geography::Bool)
    view, col = geography ? ("geography_columns", "f_geography_column") : ("geometry_columns", "f_geometry_column")
    rows = collect(execute("SELECT type, srid, coord_dimension FROM $view WHERE f_table_schema = current_schema() AND f_table_name = ? AND $col = ?",
                           Any[table, column]))
    isempty(rows) && return "GeometryField()", ""
    typ, srid, ndim = uppercase(String(rows[1][:type])), Int(rows[1][:srid]), Int(rows[1][:coord_dimension])
    endswith(typ, "ZM") ? (typ = typ[1:end-2]) : endswith(typ, "Z") || endswith(typ, "M") ? (typ = typ[1:end-1]) : nothing
    cls = Dict("POINT" => "PointField", "LINESTRING" => "LineStringField", "POLYGON" => "PolygonField", "MULTIPOINT" => "MultiPointField",
               "MULTILINESTRING" => "MultiLineStringField", "MULTIPOLYGON" => "MultiPolygonField",
               "GEOMETRYCOLLECTION" => "GeometryCollectionField")
    opts = String[]
    srid == 4326 || srid == 0 || push!(opts, "srid = $srid")
    ndim >= 3 && push!(opts, "dim = 3")
    geography && push!(opts, "geography = true")
    get(cls, typ, "GeometryField") * "(" * join(opts, ", ") * ")", ""
end

const JULIA_KEYWORDS = Set(["baremodule", "begin", "break", "catch", "const", "continue", "do", "else", "elseif", "end", "export",
    "false", "finally", "for", "function", "global", "if", "import", "let", "local", "macro", "module", "quote", "return",
    "struct", "true", "try", "using", "while", "public", "abstract", "primitive", "mutable", "type"])

"""
    normalize_col_name(col, used, is_relation) -> (name, db_column or nothing, notes)

A column's field name, as Django's inspectdb makes it: lowercased; a key's `_id` dropped (else its column is
kept as db_column); characters that can't be in a name, runs of `_`, a leading or trailing `_`, a Julia keyword
and a leading digit fixed; a name already used numbered. When the name isn't the column, `db_column` keeps it.
"""
function normalize_col_name(col::AbstractString, used, is_relation::Bool)
    notes = String[]
    dbcol = nothing
    name = lowercase(col)
    name != col && push!(notes, "Field name made lowercase.")
    if is_relation
        endswith(name, "_id") ? (name = name[1:end-3]) : (dbcol = String(col))
    end
    n2 = replace(name, r"\W" => "_")
    n2 != name && push!(notes, "Field renamed to remove unsuitable characters.")
    name = n2
    if occursin("__", name)
        while occursin("__", name)
            name = replace(name, "__" => "_")
        end
        occursin("__", lowercase(col)) && push!(notes, "Field renamed because it contained more than one '_' in a row.")
    end
    startswith(name, "_") && (name = "field" * name; push!(notes, "Field renamed because it started with '_'."))
    endswith(name, "_") && (name = name * "field"; push!(notes, "Field renamed because it ended with '_'."))
    (name in JULIA_KEYWORDS || name in ("pk", "objects")) &&
        (name *= "_field"; push!(notes, "Field renamed because it was a Julia reserved word."))
    isdigit(first(name)) && (name = "number_" * name; push!(notes, "Field renamed because it wasn't a valid Julia identifier."))
    if name in used
        k = 0
        while "$(name)_$k" in used
            k += 1
        end
        name = "$(name)_$k"; push!(notes, "Field renamed because of name conflict.")
    end
    col != name && !isempty(notes) && (dbcol = String(col))
    name, dbcol, notes
end

"""
    inspectdb(tables = nothing; app_label = "project", table_name_filter = nothing, include_views = false) -> String

Write `@model` definitions for existing tables (all of them, or the ones named; `table_name_filter = t -> Bool`
picks them, `include_views` adds views, and `include_partitions` PostgreSQL's partitions of
tables), for working with a database Juango didn't create. They get
`Meta(managed = false)`, so migrations leave the tables alone; review the generated fields before use. As
Django's: field names are made valid (the column kept as `db_column`), a foreign key that's unique or the
primary key is a OneToOneField, one to a column other than the key gets `to_field`, one to its own table is
`:self`, unique columns get `unique = true` and unique sets of columns `unique_together`.
"""
function inspectdb(tables = nothing; app_label = "project", table_name_filter = nothing, include_views::Bool = false,
                   include_partitions::Bool = false)
    known = introspect_tables(; include_views, include_partitions)
    names = tables === nothing ? (table_name_filter === nothing ? known : filter(table_name_filter, known)) : collect(String, tables)
    io = IOBuffer()
    println(io, "# Generated by `manage.jl inspectdb`. Check the field types, then remove `managed = false`")
    println(io, "# from models whose tables Juango should create and migrate.\nusing Juango\n")
    for t in names
        t in known || throw(ArgumentError("no table '$t' in the database"))
        cols = introspect_columns(t)
        rels = introspect_relations(t)
        cons = introspect_constraints(t)
        pkcols = [c.name for c in cols if c.pk]
        unique_cols = Set(only(c.columns) for c in values(cons) if c.unique && !c.primary_key && length(c.columns) == 1)
        println(io, "@model struct ", model_name_for(t))
        used = Set{String}()
        names_of = Dict{String,String}()
        for c in cols
            is_rel = haskey(rels, c.name)
            name, dbcol, notes = normalize_col_name(c.name, used, is_rel)
            push!(used, name); names_of[c.name] = name
            (c.pk && c.name == "id" && !is_rel) && continue
            opts = String[]
            dbcol === nothing || push!(opts, "db_column = $(repr(dbcol))")
            if is_rel
                refcol, reftable = rels[c.name]
                target = reftable == t ? ":self" : ":" * model_name_for(reftable)
                refpk = introspect_primary_key_column(reftable)
                kind = c.pk || c.name in unique_cols ? "OneToOneField" : "ForeignKey"
                c.pk && push!(opts, "primary_key = true")
                refpk === nothing || refcol == refpk || push!(opts, "to_field = :$refcol")
                c.null && push!(opts, "blank = true", "null = true")
                println(io, "    ", name, " = ", kind, "(", target, "; on_delete = :DO_NOTHING",
                        isempty(opts) ? "" : ", " * join(opts, ", "), ")", isempty(notes) ? "" : "  # " * join(notes, " "))
            else
                def, note = field_for(c; table = t)
                # an auto-incrementing key under another name: AutoField(primary_key = true) (#277)
                c.pk && length(pkcols) == 1 && introspect_autoincrement(t, c.name) &&
                    (def = replace(def, r"^(Big|Small)?IntegerField\(" => s"\1AutoField("))
                c.pk && length(pkcols) == 1 && push!(opts, "primary_key = true")
                c.name in unique_cols && push!(opts, "unique = true")
                c.null && push!(opts, "blank = true", "null = true")
                if !isempty(opts)
                    def = endswith(def, "()") ? def[1:end-1] * join(opts, ", ") * ")" : def[1:end-1] * ", " * join(opts, ", ") * ")"
                end
                allnotes = vcat(notes, isempty(note) ? String[] : [strip(lstrip(strip(note), '#'))])
                println(io, "    ", name, " = ", def, isempty(allnotes) ? "" : "  # " * join(allnotes, " "))
            end
        end
        meta = "table = $(repr(t)), app_label = $(repr(app_label)), managed = false"
        ut = [c.columns for c in values(cons) if c.unique && !c.primary_key && length(c.columns) > 1 && all(x -> haskey(names_of, x), c.columns)]
        isempty(ut) || (meta *= ", unique_together = [" * join(["(" * join([":" * names_of[x] for x in u], ", ") * ")" for u in sort(ut)], ", ") * "]")
        if pkcols != ["id"] && length(pkcols) != 1
            meta *= isempty(pkcols) ? "  # TODO: the table has no primary key; Juango needs an id column" :
                    ", pk = CompositePrimaryKey(" * join([":" * names_of[x] for x in pkcols], ", ") * ")"
        end
        println(io, "    Meta(", meta, ")")
        println(io, "end\n")
    end
    out = take_string!(io)
    # (GIS fields: JuangoGIS's)
    occursin(r"= (Geometry|Point|LineString|Polygon|MultiPoint|MultiLineString|MultiPolygon|GeometryCollection)Field\(", out) &&
        (out = replace(out, "using Juango\n" => "using Juango, JuangoGIS\n"; count = 1))
    out
end
