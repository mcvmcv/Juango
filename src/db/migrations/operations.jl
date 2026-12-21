# --- operations ---------------------------------------------------------------------------------

abstract type Operation end

"Create a table. `columns` excludes the automatic `id` primary key."
struct CreateModel <: Operation
    table::String
    model::String
    columns::Vector{Column}
    unique_together::Vector{Vector{String}}
    parent::Union{Nothing,String}     # multi-table inheritance parent table
    pk::Symbol                        # :auto or :uuid
    indexes::Vector{Index}
    constraints::Vector{ConstraintSpec}
    pk_columns::Vector{String}        # pk = :composite
    comment::Union{Nothing,String}    # db_table_comment
    tablespace::Union{Nothing,String} # Meta(db_tablespace) (PostgreSQL, #495)
end
function CreateModel(table; model = table, columns = Column[], unique_together = [], parent = nothing, pk = :auto, indexes = Index[],
                     constraints = ConstraintSpec[], pk_columns = String[], comment = nothing, tablespace = nothing)
    seen = Set{String}()
    for c in columns                   # (as Django's)
        c.name in seen && throw(ArgumentError("Found duplicate value $(c.name) in CreateModel fields argument."))
        push!(seen, c.name)
    end
    CreateModel(string(table), string(model), collect(Column, columns), Juango.normalize_unique(unique_together),
                parent === nothing ? nothing : string(parent), Symbol(pk), collect(Index, indexes), collect(ConstraintSpec, constraints),
                collect(String, pk_columns), comment === nothing ? nothing : string(comment),
                tablespace === nothing || isempty(string(tablespace)) ? nothing : string(tablespace))
end
to_table(op::CreateModel, app) = Table(op.table, app, op.model, copy(op.columns), [copy(u) for u in op.unique_together];
                                       parent = op.parent, pk = op.pk, indexes = copy(op.indexes), constraints = copy(op.constraints),
                                       pk_columns = copy(op.pk_columns), comment = op.comment, tablespace = op.tablespace)

"""
Change the size of a table's automatic integer key (`:auto` 64-bit, `:intauto` 32-bit,
`:smallauto` 16-bit), after `DEFAULT_AUTO_FIELD`, an app's `default_auto_field` or
`Meta(pk = ...)` changed. Foreign keys pointing at the table change with it.
"""
struct AlterPrimaryKey <: Operation
    table::String
    pk::Symbol
    pk_columns::Vector{String}      # a composite key's columns (empty for an automatic id)
    AlterPrimaryKey(table, pk; pk_columns = String[]) = new(string(table), Symbol(pk), String[string(c) for c in pk_columns])
end

"""
    SeparateDatabaseAndState(; database_operations = [], state_operations = [])

Run `database_operations` against the database and apply `state_operations` to the migration
state, separately (Django's operation of the same name): for example to start managing a table
that already exists, or to move a model between apps without touching its table.
"""
struct SeparateDatabaseAndState <: Operation
    database_operations::Vector{Operation}
    state_operations::Vector{Operation}
end
SeparateDatabaseAndState(; database_operations = Operation[], state_operations = Operation[]) =
    SeparateDatabaseAndState(collect(Operation, database_operations), collect(Operation, state_operations))

"Set or remove (`nothing`) a table's comment (`Meta(db_table_comment = ...)`)."
struct AlterModelTableComment <: Operation
    table::String
    comment::Union{Nothing,String}
    AlterModelTableComment(table, comment) = new(string(table), comment === nothing ? nothing : string(comment))
end

"Add a constraint (`ConstraintSpec`, from the model's `Meta(constraints = ...)`) to a table."
struct AddConstraint <: Operation
    table::String
    constraint::ConstraintSpec
end
AddConstraint(table, c::ConstraintSpec) = AddConstraint(string(table), c)

"Drop a constraint by name."
struct RemoveConstraint <: Operation
    table::String
    name::String
end

"Add a named index (`Index(...)` with a name) to a table."
struct AddIndex <: Operation
    table::String
    index::Index
end
AddIndex(table, ix::Index) = AddIndex(string(table), ix)

"Drop a named index."
struct RemoveIndex <: Operation
    table::String
    name::String
end

"""
    RenameIndex(table, old_name, new_name)

Rename an index in place (Django's RenameIndex), so a big table's index isn't rebuilt: `ALTER INDEX ... RENAME`
on PostgreSQL, `RENAME INDEX` on MySQL; SQLite can't rename one, so there it's dropped and created again.
`makemigrations` writes it for an index that keeps its definition under a new name.
"""
struct RenameIndex <: Operation
    table::String
    old_name::String
    new_name::String
    RenameIndex(table, old_name, new_name) = new(string(table), string(old_name), string(new_name))
end
"The index under another name."
renamed_index(ix::Index, name) = Index((f === :name ? String(name) : getfield(ix, f) for f in fieldnames(Index))...)

"""
    AddIndexConcurrently(table, index)    RemoveIndexConcurrently(table, name)

AddIndex / RemoveIndex with PostgreSQL's `CONCURRENTLY`: the table stays writable while the
index builds, which matters on big tables in production. PostgreSQL can't do that inside a
transaction, so a migration with one of these runs without one (as Django's `atomic = False`);
keep such a migration to that one operation. Other databases do a plain AddIndex / RemoveIndex.
"""
struct AddIndexConcurrently <: Operation
    table::String
    index::Index
end
AddIndexConcurrently(table, ix::Index) = AddIndexConcurrently(string(table), ix)
struct RemoveIndexConcurrently <: Operation
    table::String
    name::String
end
"Whether an operation must run outside a transaction on this backend."
needs_no_transaction(op, b) = false
needs_no_transaction(::Union{AddIndexConcurrently,RemoveIndexConcurrently}, b) = b isa Juango.PostgresBackend

"Set the multi-column unique constraints of a table (column names)."
struct AlterUniqueTogether <: Operation
    table::String
    unique_together::Vector{Vector{String}}
    AlterUniqueTogether(table, sets) = new(string(table), Juango.normalize_unique(sets))
end

"Drop a table."
struct DeleteModel <: Operation
    table::String
end

"Rename a table (foreign keys pointing at it follow)."
struct RenameModel <: Operation
    old::String
    new::String
    model::Union{Nothing,String}
end
RenameModel(old, new; model = nothing) = RenameModel(string(old), string(new), model === nothing ? nothing : string(model))

"""
    AddField(table, column; preserve_default = true)

Add a column. With `preserve_default = false` the column's `default` is a one-off (makemigrations asked for it,
or the field's `auto_now`): it fills the rows there, and the state keeps the column without it (Django's).
"""
struct AddField <: Operation
    table::String
    column::Column
    preserve_default::Bool
end
AddField(table, c::Column; preserve_default::Bool = true) = AddField(string(table), c, preserve_default)

"Drop a column."
struct RemoveField <: Operation
    table::String
    name::String
end

"""
    AlterField(table, column; preserve_default = true)

Change a column's definition (type, NULL, default, unique, index, foreign key). With `preserve_default = false`
the column's `default` is a one-off for the NULLs of a column made NOT NULL, and the state keeps the column
without it (Django's).
"""
struct AlterField <: Operation
    table::String
    column::Column
    preserve_default::Bool
end
AlterField(table, c::Column; preserve_default::Bool = true) = AlterField(string(table), c, preserve_default)
"The column an AddField or AlterField leaves in the state: without its one-off default."
state_column(op::Union{AddField,AlterField}) = op.preserve_default ? op.column : with_column(op.column; default = nothing)
"The table as the operation's SQL sees it: with the operation's own column (and its one-off default)."
function with_op_column(t::Table, op::Union{AddField,AlterField})
    op.preserve_default && return t
    t2 = copy(t)
    t2.columns = [c.name == op.column.name ? op.column : c for c in t2.columns]
    t2
end

"Rename a column."
struct RenameField <: Operation
    table::String
    old::String
    new::String
end

"""
    CreateExtension(name; hints = (;))

Install a PostgreSQL extension (`CREATE EXTENSION IF NOT EXISTS`); a no-op on other
databases. Reversing it drops the extension. `hints` go to the routers' `allow_migrate` (see `RunSQL`). `HStoreExtension()`, `TrigramExtension()`,
`UnaccentExtension()`, `BtreeGistExtension()`, `BtreeGinExtension()` and `CITextExtension()`
name the common ones.
"""
struct CreateExtension <: Operation
    name::String
    hints::NamedTuple
    CreateExtension(name; hints = (;)) = new(string(name), (; hints...))
end
HStoreExtension() = CreateExtension("hstore")
TrigramExtension() = CreateExtension("pg_trgm")
UnaccentExtension() = CreateExtension("unaccent")
BtreeGistExtension() = CreateExtension("btree_gist")
BtreeGinExtension() = CreateExtension("btree_gin")
CITextExtension() = CreateExtension("citext")
BloomExtension() = CreateExtension("bloom")
CryptoExtension() = CreateExtension("pgcrypto")
state_forwards!(::CreateExtension, st, app) = st
# (only when it isn't installed yet, as Django: CREATE EXTENSION needs privileges an installed one doesn't)
forwards(op::CreateExtension, b, from, to, deferred) =
    b isa Juango.PostgresBackend ? ["DO \$\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = " * Juango.sql_string_literal(b, op.name) *
                                    ") THEN CREATE EXTENSION IF NOT EXISTS " * quote_name(b, op.name) * "; END IF; END \$\$"] : String[]
backwards(op::CreateExtension, b, from, to, deferred) =
    b isa Juango.PostgresBackend ? ["DROP EXTENSION IF EXISTS " * quote_name(b, op.name)] : String[]
describe(op::CreateExtension) = "Creates extension $(op.name)"
op_code(op::CreateExtension) = "CreateExtension($(jl(op.name))$(hints_code(op.hints, true)))"
"An operation's `hints` keyword in migration code (`first`: the first keyword argument)."
hints_code(h, first) = isempty(h) ? "" : (first ? "; " : ", ") * "hints = " * repr(h)

"""
    CreateCollation(name, locale; provider = "libc", deterministic = true)    RemoveCollation(name, locale; ...)

Create (or drop) a PostgreSQL collation, as Django's: `CreateCollation("case_insensitive",
"und-u-ks-level2"; provider = "icu", deterministic = false)` makes one that compares text
ignoring case, for `CharField(db_collation = "case_insensitive")`. A no-op on other databases.
`hints` go to the routers' `allow_migrate` (see `RunSQL`).
"""
struct CreateCollation <: Operation
    name::String
    locale::String
    provider::String
    deterministic::Bool
    hints::NamedTuple
end
"See `CreateCollation`."
struct RemoveCollation <: Operation
    name::String
    locale::String
    provider::String
    deterministic::Bool
    hints::NamedTuple
end
for C in (:CreateCollation, :RemoveCollation)
    @eval begin
        $C(name, locale; provider = "libc", deterministic = true, hints = (;)) =
            $C(string(name), string(locale), string(provider), Bool(deterministic), (; hints...))
        $C(name; locale, provider = "libc", deterministic = true, hints = (;)) =
            $C(name, locale; provider = provider, deterministic = deterministic, hints = hints)
        state_forwards!(::$C, st, app) = st
        op_code(op::$C) = (kws = [op.provider == "libc" ? String[] : ["provider = " * jl(op.provider)];
                                  op.deterministic ? String[] : ["deterministic = false"]; isempty(op.hints) ? String[] : ["hints = " * repr(op.hints)]];
                           $(string(C)) * "(" * jl(op.name) * ", " * jl(op.locale) * (isempty(kws) ? "" : "; " * join(kws, ", ")) * ")")
    end
end
function create_collation_sql(b, op)
    b isa Juango.PostgresBackend || return String[]
    args = ["locale=" * quote_name(b, op.locale)]
    op.provider == "libc" || push!(args, "provider=" * quote_name(b, op.provider))
    op.deterministic || push!(args, "deterministic=false")
    ["CREATE COLLATION $(quote_name(b, op.name)) ($(join(args, ", ")))"]
end
drop_collation_sql(b, op) = b isa Juango.PostgresBackend ? ["DROP COLLATION $(quote_name(b, op.name))"] : String[]
forwards(op::CreateCollation, b, from, to, deferred) = create_collation_sql(b, op)
backwards(op::CreateCollation, b, from, to, deferred) = drop_collation_sql(b, op)
forwards(op::RemoveCollation, b, from, to, deferred) = drop_collation_sql(b, op)
backwards(op::RemoveCollation, b, from, to, deferred) = create_collation_sql(b, op)
describe(op::CreateCollation) = "Create collation $(op.name)"
describe(op::RemoveCollation) = "Remove collation $(op.name)"

"""
    AddConstraintNotValid(table, constraint)

Add a check constraint with PostgreSQL's `NOT VALID`: new and changed rows are checked, the
rows already there aren't (so it doesn't lock the table while it reads them all). Check them
later with `ValidateConstraint`. Elsewhere it's a plain `AddConstraint`.
"""
struct AddConstraintNotValid <: Operation
    table::String
    constraint::ConstraintSpec
    function AddConstraintNotValid(table, c::ConstraintSpec)
        c.kind === :check || throw(ArgumentError("AddConstraintNotValid.constraint must be a check constraint."))
        new(string(table), c)
    end
end
AddConstraintNotValid(table; constraint) = AddConstraintNotValid(table, constraint)
state_forwards!(op::AddConstraintNotValid, st, app) = state_forwards!(AddConstraint(op.table, op.constraint), st, app)
function forwards(op::AddConstraintNotValid, b, from, to, deferred)
    sql = forwards(AddConstraint(op.table, op.constraint), b, from, to, deferred)
    b isa Juango.PostgresBackend ? [s * " NOT VALID" for s in sql_list(sql)] : sql
end
backwards(op::AddConstraintNotValid, b, from, to, deferred) = backwards(AddConstraint(op.table, op.constraint), b, from, to, deferred)
describe(op::AddConstraintNotValid) = "Create not valid constraint $(op.constraint.name) on $(op.table)"

"""
    ValidateConstraint(table, name)

Check the rows a `NOT VALID` constraint (`AddConstraintNotValid`) skipped (PostgreSQL's
`VALIDATE CONSTRAINT`); fails if one breaks it. Undoing it does nothing. A no-op elsewhere.
"""
struct ValidateConstraint <: Operation
    table::String
    name::String
end
ValidateConstraint(table; name) = ValidateConstraint(string(table), string(name))
state_forwards!(::ValidateConstraint, st, app) = st
forwards(op::ValidateConstraint, b, from, to, deferred) =
    b isa Juango.PostgresBackend ? ["ALTER TABLE $(quote_name(b, op.table)) VALIDATE CONSTRAINT $(quote_name(b, op.name))"] : String[]
backwards(op::ValidateConstraint, b, from, to, deferred) = String[]
describe(op::ValidateConstraint) = "Validate constraint $(op.name) on $(op.table)"

"""
    RunSQL(forward, backward=nothing)

Raw SQL. Each of `forward` and `backward` is a string, which may hold several statements
separated by `;` (they're run one by one), or a vector whose items are statements or
`(sql, params)` pairs with `?` placeholders: `("UPDATE t SET x = ? WHERE id = ?", [1, 2])`
(as Django's). Without `backward` the migration can't be unapplied; pass `\"\"` for a no-op reverse.

`hints = (key = value, ...)` (on RunSQL, RunJulia, CreateExtension and the collations) are passed to the
routers' `allow_migrate(router, db, app_label; model = nothing, kw...)`, which decides whether this operation
runs on the database being migrated (Django's hints): `RunSQL(sql; hints = (analytics = true,))`. A router
whose method takes no such keywords is asked without them. Operations on a model's table ask with
`model = T` (Django's `allow_migrate_model`).

`elidable = true` (on RunSQL and RunJulia) marks a data fix that only matters to databases migrated at the time:
the optimizer drops it, so `squashmigrations` leaves it out (Django's elidable).

`state_operations = [...]` are operations whose changes to the migration state the SQL stands for (they run nothing
on the database), as Django's: `RunSQL("CREATE TABLE legacy (...)", "DROP TABLE legacy"; state_operations =
[CreateModel("legacy"; ...)])` tells later migrations the table is there.
"""
struct RunSQL <: Operation
    forward::Vector{Any}                      # SQL strings and (sql, params) tuples
    backward::Union{Nothing,Vector{Any}}
    hints::NamedTuple
    elidable::Bool
    state_operations::Vector{Operation}
    RunSQL(forward, backward = nothing; hints = (;), elidable = false, state_operations = Operation[]) =
        new(sqllist(forward), backward === nothing ? nothing : sqllist(backward), (; hints...), Bool(elidable),
            collect(Operation, state_operations))
end
sqllist(x::AbstractString) = Any[s for s in split_sql(x)]
sqllist(x) = Any[sql_item(s) for s in x]
sql_item(s::AbstractString) = String(s)
function sql_item(s)
    length(s) == 2 || throw(ArgumentError("Expected a 2-tuple but got $(length(s))"))
    s[2] === nothing ? String(s[1]) : (String(s[1]), collect(Any, s[2]))
end
"The action that runs one RunSQL statement: the SQL, or a function running it with its parameters."
sql_action(s::String) = s
sql_action(s::Tuple) = () -> Juango.execute(s[1], s[2])

"""
    split_sql(s) -> Vector{String}

The statements of a string of SQL, split at the `;`s outside quotes (`'…'`, `"…"`, `` `…` ``),
PostgreSQL dollar quotes (`\$\$…\$\$`, `\$body\$…\$body\$`) and comments; empty ones dropped.
"""
function split_sql(s::AbstractString)
    out = String[]
    buf = IOBuffer()
    i, n = firstindex(s), lastindex(s)
    while i <= n
        c = s[i]
        if c in ('\'', '"', '`')
            j = nextind(s, i)
            while j <= n && !(s[j] == c && !(j < n && s[nextind(s, j)] == c))
                s[j] == c && (j = nextind(s, j))         # a doubled quote inside
                j = nextind(s, j)
            end
            print(buf, SubString(s, i, min(j, n))); i = nextind(s, min(j, n))
        elseif c == '-' && i < n && s[nextind(s, i)] == '-'
            j = something(findnext('\n', s, i), n)
            print(buf, SubString(s, i, j)); i = nextind(s, j)
        elseif c == '/' && i < n && s[nextind(s, i)] == '*'
            r = findnext("*/", s, i)
            j = r === nothing ? n : last(r)
            print(buf, SubString(s, i, j)); i = nextind(s, j)
        elseif c == '$' && (m = match(r"^\$(\w*)\$", SubString(s, i))) !== nothing
            tag = m.match
            r = findnext(tag, s, i + ncodeunits(tag))
            j = r === nothing ? n : last(r)
            print(buf, SubString(s, i, j)); i = nextind(s, j)
        elseif c == ';'
            push!(out, strip(take_string!(buf))); i = nextind(s, i)
        else
            print(buf, c); i = nextind(s, i)
        end
    end
    push!(out, strip(take_string!(buf)))
    filter!(x -> !isempty(x) && !all(l -> isempty(strip(l)) || startswith(strip(l), "--"), split(x, '\n')), out)
end

"""
    RunJulia(forward, backward=nothing)

Run Julia code as part of a migration, typically a data migration. A function of one
argument gets the models as they were at this point in history (use those, not today's
model structs, whose fields may since have changed):

    RunJulia(apps -> for p in objects(get_model(apps, "blog", "Post"))
                         p.slug = lowercase(p.title); save!(p)
                     end)

A function of no arguments just runs (e.g. `Juango.execute` with raw SQL). `hints = (...)` go to the
routers' `allow_migrate`, and `elidable = true` lets `squashmigrations` drop it (see `RunSQL`).

`atomic = true` runs the function in a transaction of its own even in a migration with `atomic = false` (Django's
`RunPython(atomic=True)`); in such a migration a RunJulia without `atomic` runs outside one. In an atomic migration
everything is in the migration's transaction, `atomic = false` too (as Django's on PostgreSQL and SQLite).
"""
struct RunJulia <: Operation
    forward::Function
    backward::Union{Nothing,Function}
    hints::NamedTuple
    elidable::Bool
    atomic::Union{Nothing,Bool}
    RunJulia(forward, backward = nothing; hints = (;), elidable = false, atomic = nothing) =
        new(forward, backward, (; hints...), Bool(elidable), atomic === nothing ? nothing : Bool(atomic))
end
"Whether an operation is an elidable data migration (`RunSQL`/`RunJulia` with `elidable = true`)."
is_elidable(op) = op isa Union{RunSQL,RunJulia} && op.elidable

"""
    Migration(; dependencies=[], operations=[], initial=false, replaces=[], run_before=[], atomic=true)

The value a migration file evaluates to. `dependencies` are `(app, name)` pairs; a name may be
`"__first__"` (the app's first migration, or nothing when the app has none) or `"__latest__"`
(its latest). `run_before` names migrations that must run after this one, as if they depended
on it (Django's `run_before`, for migrations of apps you don't control). The app and name come
from the file's directory and filename.

A migration runs in one transaction, its record included, so a failure leaves nothing half done. `atomic = false` runs
it outside one (Django's `Migration.atomic`): each statement takes effect as it runs, for a long data migration done
in batches, or statements a transaction can't hold (a migration with `AddIndexConcurrently` runs so without being
told). A `RunJulia(...; atomic = true)` in it still gets a transaction of its own.
"""
mutable struct Migration
    app::String
    name::String
    dependencies::Vector{Tuple{String,String}}
    operations::Vector{Operation}
    initial::Bool
    path::String
    replaces::Vector{Tuple{String,String}}   # a squashed migration: the migrations it stands for
    run_before::Vector{Tuple{String,String}} # migrations that must run after this one (they depend on it)
    atomic::Bool                             # run in one transaction (Django's Migration.atomic)
end
Migration(; dependencies = [], operations = [], initial = false, replaces = [], run_before = [], atomic = true) =
    Migration("", "", Tuple{String,String}[(string(a), string(n)) for (a, n) in dependencies],
              collect(Operation, operations), initial, "", Tuple{String,String}[(string(a), string(n)) for (a, n) in replaces],
              Tuple{String,String}[(string(a), string(n)) for (a, n) in run_before], Bool(atomic))

key(m::Migration) = (m.app, m.name)
Base.show(io::IO, m::Migration) = print(io, m.app, ".", m.name)

struct IrreversibleError <: Exception
    msg::String
end
Base.showerror(io::IO, e::IrreversibleError) = print(io, "IrreversibleError: ", e.msg)

struct MigrationError <: Exception
    msg::String
end
Base.showerror(io::IO, e::MigrationError) = print(io, "MigrationError: ", e.msg)

# --- state changes ------------------------------------------------------------------------------

function table!(st::SchemaState, name)
    t = get(st, name, nothing)
    t === nothing && throw(MigrationError("table '$name' does not exist in the migration state"))
    t
end

state_forwards!(op::CreateModel, st, app) = (st[op.table] = to_table(op, app); st)
state_forwards!(op::AlterModelTableComment, st, app) = (table!(st, op.table).comment = op.comment; st)
function state_forwards!(op::AlterPrimaryKey, st, app)
    table!(st, op.table).pk = op.pk
    table!(st, op.table).pk_columns = copy(op.pk_columns)
    of = op.pk === :intauto ? :int : op.pk === :smallauto ? :smallint : nothing
    for t in values(st)
        t.parent == op.table && (t.pk = op.pk)            # multi-table children share the key
        for (i, c) in enumerate(t.columns)
            c.kind === :fk && c.references !== nothing && Juango.ref_table(c.references) == op.table &&
                (t.columns[i] = with_column(c; of = of))
        end
    end
    st
end
state_forwards!(op::AddIndex, st, app) = (push!(table!(st, op.table).indexes, op.index); st)
state_forwards!(op::RemoveIndex, st, app) = (filter!(i -> i.name != op.name, table!(st, op.table).indexes); st)
function state_forwards!(op::RenameIndex, st, app)
    ixs = table!(st, op.table).indexes
    i = findfirst(x -> x.name == op.old_name, ixs)
    i === nothing && throw(MigrationError("RenameIndex: no index named '$(op.old_name)' on $(op.table)"))
    ixs[i] = renamed_index(ixs[i], op.new_name)
    st
end
state_forwards!(op::AddIndexConcurrently, st, app) = state_forwards!(AddIndex(op.table, op.index), st, app)
state_forwards!(op::RemoveIndexConcurrently, st, app) = state_forwards!(RemoveIndex(op.table, op.name), st, app)
function state_forwards!(op::AddConstraint, st, app)
    t = table!(st, op.table)
    t.constraints = sort(vcat(filter(c -> c.name != op.constraint.name, t.constraints), [op.constraint]); by = c -> c.name)
    st
end
state_forwards!(op::RemoveConstraint, st, app) = (filter!(c -> c.name != op.name, table!(st, op.table).constraints); st)
state_forwards!(op::AlterUniqueTogether, st, app) = (table!(st, op.table).unique_together = [copy(u) for u in op.unique_together]; st)
state_forwards!(op::DeleteModel, st, app) = (table!(st, op.table); delete!(st, op.table); st)
function state_forwards!(op::RenameModel, st, app)
    t = table!(st, op.old)
    delete!(st, op.old)
    t.name = op.new
    op.model === nothing || (t.model = op.model)
    st[op.new] = t
    for other in values(st)
        other.columns = [c.references == op.old ? with_column(c; references = op.new) : c for c in other.columns]
        other.parent == op.old && (other.parent = op.new)     # a multi-table child's parent (#336)
    end
    st
end
function state_forwards!(op::AddField, st, app)
    t = table!(st, op.table)
    hascolumn(t, op.column.name) && throw(MigrationError("column $(op.table).$(op.column.name) already exists"))
    push!(t.columns, state_column(op))
    st
end
function state_forwards!(op::RemoveField, st, app)
    t = table!(st, op.table)
    getcolumn(t, op.name)
    filter!(c -> c.name != op.name, t.columns)
    st
end
function state_forwards!(op::AlterField, st, app)
    t = table!(st, op.table)
    getcolumn(t, op.column.name)
    t.columns = [c.name == op.column.name ? state_column(op) : c for c in t.columns]
    st
end
function state_forwards!(op::RenameField, st, app)
    t = table!(st, op.table)
    getcolumn(t, op.old)
    t.columns = [c.name == op.old ? with_column(c; name = op.new) : c for c in t.columns]
    t.unique_together = Juango.normalize_unique([[x == op.old ? op.new : x for x in u] for u in t.unique_together])
    # named indexes and constraints follow the column (the database renames it in them); an unnamed
    # index keeps the name it was created with, so it stays as it is and the autodetector replaces it
    ren(x) = x == op.old ? op.new : x
    t.indexes = [ix.name === nothing ? ix :
                 Juango.Index(ren.(ix.columns), ix.name, ix.unique, ix.method, [(f, ren(c)) for (f, c) in ix.expressions],
                              ix.condition, ren.(ix.include), ix.opclasses, ix.exprs, ix.params, ix.tablespace, ix.suffix) for ix in t.indexes]
    t.constraints = [Juango.ConstraintSpec(c.kind, c.name, ren.(c.columns),
                                           [c.kind === :exclusion ? (ren(f), x) : (f, ren(x)) for (f, x) in c.expressions],
                                           c.condition, c.index_type, c.opclasses, ren.(c.include), c.deferrable, c.nulls_distinct) for c in t.constraints]
    st
end
state_forwards!(::RunJulia, st, app) = st
state_forwards!(op::RunSQL, st, app) = (foreach(o -> state_forwards!(o, st, app), op.state_operations); st)
# An operation of your own (`struct Backfill <: Juango.Operation ... end`, as Django's custom operations) defines
# `forwards(op, backend, from, to, deferred)` (a list of SQL strings or functions to call) and, as it needs,
# `backwards` (else it's irreversible), `state_forwards!(op, state, app)` (else it leaves the models' state alone)
# and `describe(op)`. The optimizer never moves anything across one, and the writer writes it from its fields.
state_forwards!(::Operation, st, app) = st
state_forwards!(op::SeparateDatabaseAndState, st, app) = (foreach(o -> state_forwards!(o, st, app), op.state_operations); st)

# --- database changes ---------------------------------------------------------------------------
# `from`/`to` are the states before and after the operation (in the forward direction).
# Each returns a list of actions: SQL strings or functions to call.

function forwards(op::CreateModel, b, from, to, deferred)
    stmts, fks = create_table_sql(b, to[op.table])
    append!(deferred, fks)
    stmts
end
backwards(op::CreateModel, b, from, to, deferred) = drop_table_sql(b, to[op.table])

forwards(op::DeleteModel, b, from, to, deferred) = drop_table_sql(b, from[op.table])
backwards(op::DeleteModel, b, from, to, deferred) = forwards(CreateModel(op.table), b, to, from, deferred)

forwards(op::AlterPrimaryKey, b, from, to, deferred) = Juango.pk_change_sql(b, from, to, op.table)
backwards(op::AlterPrimaryKey, b, from, to, deferred) = Juango.pk_change_sql(b, to, from, op.table)
forwards(op::AlterModelTableComment, b, from, to, deferred) = Juango.table_comment_sql(b, op.table, op.comment)
backwards(op::AlterModelTableComment, b, from, to, deferred) = Juango.table_comment_sql(b, op.table, from[op.table].comment)
forwards(op::AddIndex, b, from, to, deferred) =
    Juango.index_spec_sql(b, op.table, op.index; default_tablespace = to !== nothing && haskey(to, op.table) ? Juango.index_spec_tablespace(to[op.table], op.index) : nothing)
backwards(op::AddIndex, b, from, to, deferred) = Juango.drop_index_spec_sql(b, op.table, op.index)
forwards(op::RemoveIndex, b, from, to, deferred) =
    Juango.drop_index_spec_sql(b, op.table, only(filter(i -> i.name == op.name, from[op.table].indexes)))
forwards(op::AddConstraint, b, from, to, deferred) = Juango.add_constraint_sql(b, from[op.table], to[op.table], op.constraint)
backwards(op::AddConstraint, b, from, to, deferred) = Juango.remove_constraint_sql(b, to[op.table], from[op.table], op.constraint)
forwards(op::RemoveConstraint, b, from, to, deferred) =
    Juango.remove_constraint_sql(b, from[op.table], to[op.table], only(filter(c -> c.name == op.name, from[op.table].constraints)))
backwards(op::RemoveConstraint, b, from, to, deferred) =
    Juango.add_constraint_sql(b, to[op.table], from[op.table], only(filter(c -> c.name == op.name, from[op.table].constraints)))
backwards(op::RemoveIndex, b, from, to, deferred) =
    (ix = only(filter(i -> i.name == op.name, from[op.table].indexes));
     Juango.index_spec_sql(b, op.table, ix; default_tablespace = Juango.index_spec_tablespace(from[op.table], ix)))
forwards(op::RenameIndex, b, from, to, deferred) = rename_index_sql(b, op.table, from, op.old_name, op.new_name)
backwards(op::RenameIndex, b, from, to, deferred) = rename_index_sql(b, op.table, to, op.new_name, op.old_name)
function rename_index_sql(b, table, st, old, new)
    old == new && return Any[]
    ix = only(filter(i -> i.name == old, st[table].indexes))
    Juango.index_supported(b, ix) || return Any[]
    b isa Juango.PostgresBackend && return Any["ALTER INDEX $(quote_name(b, old)) RENAME TO $(quote_name(b, new))"]
    b isa Juango.MySQLBackend && return Any["ALTER TABLE $(quote_name(b, table)) RENAME INDEX $(quote_name(b, old)) TO $(quote_name(b, new))"]
    vcat(Any[], Juango.drop_index_spec_sql(b, table, ix), Juango.index_spec_sql(b, table, renamed_index(ix, new)))   # (SQLite)
end
# (to the same name: nothing to do, as Django's AlterModelTable)
forwards(op::RenameModel, b, from, to, deferred) = op.old == op.new ? Any[] : rename_table_sql(b, from[op.old], to[op.new])
backwards(op::RenameModel, b, from, to, deferred) = op.old == op.new ? Any[] : rename_table_sql(b, to[op.new], from[op.old])

forwards(op::AddField, b, from, to, deferred) = add_column_sql(b, to[op.table], op.column, deferred)
backwards(op::AddField, b, from, to, deferred) = drop_column_sql(b, to[op.table], from[op.table], op.column.name)

forwards(op::RemoveField, b, from, to, deferred) = drop_column_sql(b, from[op.table], to[op.table], op.name)
backwards(op::RemoveField, b, from, to, deferred) = add_column_sql(b, from[op.table], getcolumn(from[op.table], op.name), deferred)

forwards(op::AlterField, b, from, to, deferred) = alter_column_sql(b, from[op.table], with_op_column(to[op.table], op), op.column.name, deferred)
backwards(op::AlterField, b, from, to, deferred) = alter_column_sql(b, to[op.table], from[op.table], op.column.name, deferred)

forwards(op::RenameField, b, from, to, deferred) = rename_column_sql(b, from[op.table], to[op.table], op.old, op.new)
backwards(op::RenameField, b, from, to, deferred) = rename_column_sql(b, to[op.table], from[op.table], op.new, op.old)

forwards(op::AlterUniqueTogether, b, from, to, deferred) =
    Juango.alter_unique_together_sql(b, op.table, from[op.table].unique_together, to[op.table].unique_together)
backwards(op::AlterUniqueTogether, b, from, to, deferred) =
    Juango.alter_unique_together_sql(b, op.table, to[op.table].unique_together, from[op.table].unique_together)

"The states the database operations of a SeparateDatabaseAndState pass through, from `from`."
function db_states(op::SeparateDatabaseAndState, from)
    states = [copy_state(from)]
    for o in op.database_operations
        push!(states, state_forwards!(o, copy_state(states[end]), "_"))
    end
    states
end
function forwards(op::SeparateDatabaseAndState, b, from, to, deferred)
    states = db_states(op, from)
    Any[a for (i, o) in enumerate(op.database_operations) for a in forwards(o, b, states[i], states[i+1], deferred)]
end
function backwards(op::SeparateDatabaseAndState, b, from, to, deferred)
    states = db_states(op, from)              # `from` is the state before the operation, in both directions
    Any[a for i in length(op.database_operations):-1:1
          for a in backwards(op.database_operations[i], b, states[i], states[i+1], deferred)]
end

forwards(op::RunSQL, b, from, to, deferred) = Any[sql_action(s) for s in op.forward]
function backwards(op::RunSQL, b, from, to, deferred)
    op.backward === nothing && throw(IrreversibleError("RunSQL has no reverse SQL"))
    Any[sql_action(s) for s in op.backward]
end
"A RunJulia function as an action: one that takes an argument gets the historical models."
function julia_action(f, st)
    () -> begin
        apps = Juango.HistoricalApps(st)
        Base.invokelatest(applicable, f, apps) ? Base.invokelatest(f, apps) : Base.invokelatest(f)
    end
end
forwards(op::RunJulia, b, from, to, deferred) = Any[julia_action(op.forward, copy_state(from))]
forwards(op::Operation, b, from, to, deferred) =
    throw(MigrationError("$(nameof(typeof(op))) defines no forwards(op, backend, from, to, deferred)"))
backwards(op::Operation, b, from, to, deferred) = throw(IrreversibleError("$(nameof(typeof(op))) defines no backwards"))
function backwards(op::RunJulia, b, from, to, deferred)
    op.backward === nothing && throw(IrreversibleError("RunJulia has no reverse function"))
    Any[julia_action(op.backward, copy_state(from))]
end

describe(op::CreateModel) = "Create model $(op.model) (table $(op.table))"
describe(op::DeleteModel) = "Delete table $(op.table)"
describe(op::RenameModel) = "Rename table $(op.old) to $(op.new)"
describe(op::AddField) = "Add field $(op.column.name) to $(op.table)"
describe(op::RemoveField) = "Remove field $(op.name) from $(op.table)"
describe(op::AlterField) = "Alter field $(op.column.name) on $(op.table)"
describe(op::RenameField) = "Rename field $(op.old) on $(op.table) to $(op.new)"
describe(op::AlterUniqueTogether) = "Alter unique_together for $(op.table)"
describe(op::AlterPrimaryKey) = "Alter the primary key of $(op.table) to " * (op.pk === :composite ? "($(join(op.pk_columns, ", ")))" : "$(op.pk)")
describe(op::AlterModelTableComment) = "Alter the comment of table $(op.table)"
describe(op::AddIndex) = "Create index $(op.index.name) on $(op.table)"
describe(op::RemoveIndex) = "Remove index $(op.name) from $(op.table)"
describe(op::RenameIndex) = "Rename index $(op.old_name) on $(op.table) to $(op.new_name)"
describe(op::AddIndexConcurrently) = "Concurrently create index $(op.index.name) on $(op.table)"
describe(op::RemoveIndexConcurrently) = "Concurrently remove index $(op.name) from $(op.table)"

# the plain operation's SQL, with CONCURRENTLY on PostgreSQL
sql_list(v) = v isa AbstractString ? [String(v)] : collect(String, v)
create_concurrently(v, b) = b isa Juango.PostgresBackend ?
    [replace(s, r"^CREATE (UNIQUE )?INDEX " => s"CREATE \1INDEX CONCURRENTLY "; count = 1) for s in sql_list(v)] : v
drop_concurrently(v, b) = b isa Juango.PostgresBackend ?
    [replace(s, r"^DROP INDEX " => "DROP INDEX CONCURRENTLY "; count = 1) for s in sql_list(v)] : v
"An action that refuses to run inside a transaction (Django's NotInTransactionMixin): `op` names the operation."
struct NotInTransaction
    op::String
end
not_in_transaction(op, v, b) = b isa Juango.PostgresBackend ? Any[NotInTransaction(string(nameof(typeof(op)))); v...] : v
forwards(op::AddIndexConcurrently, b, from, to, deferred) =
    not_in_transaction(op, create_concurrently(forwards(AddIndex(op.table, op.index), b, from, to, deferred), b), b)
backwards(op::AddIndexConcurrently, b, from, to, deferred) =
    not_in_transaction(op, drop_concurrently(backwards(AddIndex(op.table, op.index), b, from, to, deferred), b), b)
forwards(op::RemoveIndexConcurrently, b, from, to, deferred) =
    not_in_transaction(op, drop_concurrently(forwards(RemoveIndex(op.table, op.name), b, from, to, deferred), b), b)
backwards(op::RemoveIndexConcurrently, b, from, to, deferred) =
    not_in_transaction(op, create_concurrently(backwards(RemoveIndex(op.table, op.name), b, from, to, deferred), b), b)

"""
    formatted_description(op)

`describe(op)` behind Django's category mark, as `makemigrations` lists it: `+` adds, `-`
removes, `~` alters, `s` is SQL, `p` is code (`RunJulia`), `?` is mixed.
"""
formatted_description(op) = op_category(op) * " " * describe(op)
op_category(op) = "?"
op_category(::Union{CreateModel,AddField,AddIndex,AddIndexConcurrently,AddConstraint,AddConstraintNotValid,CreateExtension,CreateCollation}) = "+"
op_category(::Union{DeleteModel,RemoveField,RemoveIndex,RemoveIndexConcurrently,RemoveConstraint,RemoveCollation}) = "-"
op_category(::Union{RenameModel,RenameIndex,AlterField,RenameField,AlterUniqueTogether,AlterPrimaryKey,AlterModelTableComment,ValidateConstraint}) = "~"
op_category(::RunSQL) = "s"
op_category(::RunJulia) = "p"
describe(op::AddConstraint) = "Create constraint $(op.constraint.name) on $(op.table)"
describe(op::RemoveConstraint) = "Remove constraint $(op.name) from $(op.table)"
describe(op::RunSQL) = "Raw SQL operation"
describe(op::SeparateDatabaseAndState) = "Custom state/database change combination"
describe(op::RunJulia) = "Raw Julia operation"
describe(op::Operation) = "Custom operation " * string(nameof(typeof(op)))
