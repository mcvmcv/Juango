# --- writing ------------------------------------------------------------------------------------

jl(x) = repr(x)
jl(x::AbstractString) = repr(String(x))
jl(x::Dates.CompoundPeriod) = "Dates.CompoundPeriod(" * join(jl.(x.periods), ", ") * ")"
jl(x::Juango.ValueRange) = Juango.value_code(x)
"A column's default in a migration file: a value, or a named callable by its full name (#460)."
function default_code(d)
    Juango.is_callable_default(d) || return jl(d)
    code = Juango.callable_code(d)
    code === nothing && throw(MigrationError("Cannot serialize the default $d: an anonymous function can't be written into a migration; give the field a named function"))
    code
end

function column_code(c::Column)
    kw = String[]
    c.null && push!(kw, "null = true")
    c.default === nothing || push!(kw, "default = " * default_code(c.default))
    c.db_default === nothing || push!(kw, "db_default = " * jl(c.db_default))
    c.unique && push!(kw, "unique = true")
    c.index && push!(kw, "index = true")
    c.max_length === nothing || push!(kw, "max_length = $(c.max_length)")
    c.references === nothing || push!(kw, "references = " * jl(c.references))
    c.of === nothing || push!(kw, "of = " * repr(c.of))            # (Symbol("POINT:4326") for a geometry's: not :POINT:4326)
    c.generated === nothing || push!(kw, "generated = (" * Juango.expr_code(c.generated.expression) * ", $(c.generated.persisted))")
    c.comment === nothing || push!(kw, "comment = " * jl(c.comment))
    c.max_digits === nothing || push!(kw, "max_digits = $(c.max_digits), decimal_places = $(c.decimal_places)")
    c.collation === nothing || push!(kw, "collation = " * jl(c.collation))
    c.ref_column === nothing || push!(kw, "ref_column = " * jl(c.ref_column))
    c.db_on_delete === nothing || push!(kw, "db_on_delete = :" * string(c.db_on_delete))
    c.db_type === nothing || push!(kw, "db_type = " * repr(c.db_type))
    c.blank && push!(kw, "blank = true")          # (a blank NOT NULL text column: "" fills its rows, #465)
    c.auto_now && push!(kw, "auto_now = true")    # (auto_now / auto_now_add: the current time fills its rows, #469)
    c.tablespace === nothing || push!(kw, "tablespace = " * jl(c.tablespace))      # (the field's db_tablespace, #495)
    "Column($(jl(c.name)), :$(c.kind)" * (isempty(kw) ? ")" : "; " * join(kw, ", ") * ")")
end

index_code(i::Index) = "Index($(jl(i.columns)); name = $(jl(i.name))" * (i.unique ? ", unique = true" : "") *
                       (i.method === :btree ? "" : ", method = :$(i.method)") *
                       (isempty(i.expressions) ? "" : ", expressions = [" * join(["($(jl(f)), $(jl(c)))" for (f, c) in i.expressions], ", ") * "]") *
                       (i.condition === nothing ? "" : ", condition = " * Juango.q_code(i.condition)) *
                       (isempty(i.include) ? "" : ", include = $(jl(i.include))") *
                       (isempty(i.opclasses) ? "" : ", opclasses = $(jl(i.opclasses))") *
                       (isempty(i.exprs) ? "" : ", expression_items = Any[" * join(Juango.index_item_code.(i.exprs), ", ") * "]") *
                       (isempty(i.params) ? "" : ", params = Pair{String,Any}[" * join(["$(jl(k)) => $(repr(v))" for (k, v) in i.params], ", ") * "]") *
                       (i.tablespace === nothing ? "" : ", db_tablespace = $(jl(i.tablespace))") *
                       (i.suffix == (i.method === :btree ? "idx" : string(i.method)) ? "" : ", suffix = $(jl(i.suffix))") * ")"
op_code(op::CreateModel) = "CreateModel($(jl(op.table)); model = $(jl(op.model)), columns = [\n" *
    join(["            " * column_code(c) * ",\n" for c in op.columns]) * "        ]" *
    (isempty(op.unique_together) ? "" : ", unique_together = $(jl(op.unique_together))") *
    (op.parent === nothing ? "" : ", parent = $(jl(op.parent))") *
    (op.pk === :auto ? "" : ", pk = :$(op.pk)") *
    (isempty(op.pk_columns) ? "" : ", pk_columns = $(jl(op.pk_columns))") *
    (op.comment === nothing ? "" : ", comment = $(jl(op.comment))") *
    (op.tablespace === nothing ? "" : ", tablespace = $(jl(op.tablespace))") *
    (isempty(op.indexes) ? "" : ", indexes = [" * join(index_code.(op.indexes), ", ") * "]") *
    (isempty(op.constraints) ? "" : ", constraints = [\n" * join(["            " * Juango.constraint_code(c) * ",\n" for c in op.constraints]) * "        ]") * ")"
op_code(op::AlterPrimaryKey) = "AlterPrimaryKey($(jl(op.table)), :$(op.pk)" * (isempty(op.pk_columns) ? "" : "; pk_columns = $(jl(op.pk_columns))") * ")"
op_code(op::AlterModelTableComment) = "AlterModelTableComment($(jl(op.table)), $(jl(op.comment)))"
op_code(op::AddIndex) = "AddIndex($(jl(op.table)), $(index_code(op.index)))"
op_code(op::AddConstraint) = "AddConstraint($(jl(op.table)), $(Juango.constraint_code(op.constraint)))"
op_code(op::RemoveConstraint) = "RemoveConstraint($(jl(op.table)), $(jl(op.name)))"
op_code(op::AddConstraintNotValid) = "AddConstraintNotValid($(jl(op.table)), $(Juango.constraint_code(op.constraint)))"
op_code(op::ValidateConstraint) = "ValidateConstraint($(jl(op.table)), $(jl(op.name)))"
op_code(op::RemoveIndex) = "RemoveIndex($(jl(op.table)), $(jl(op.name)))"
op_code(op::RenameIndex) = "RenameIndex($(jl(op.table)), $(jl(op.old_name)), $(jl(op.new_name)))"
op_code(op::AddIndexConcurrently) = "AddIndexConcurrently($(jl(op.table)), $(index_code(op.index)))"
op_code(op::RemoveIndexConcurrently) = "RemoveIndexConcurrently($(jl(op.table)), $(jl(op.name)))"
op_code(op::AlterUniqueTogether) = "AlterUniqueTogether($(jl(op.table)), $(jl(op.unique_together)))"
op_code(op::DeleteModel) = "DeleteModel($(jl(op.table)))"
op_code(op::RenameModel) = "RenameModel($(jl(op.old)), $(jl(op.new))" * (op.model === nothing ? ")" : "; model = $(jl(op.model)))")
op_code(op::AddField) = "AddField($(jl(op.table)), $(column_code(op.column))" * (op.preserve_default ? ")" : "; preserve_default = false)")
op_code(op::RemoveField) = "RemoveField($(jl(op.table)), $(jl(op.name)))"
op_code(op::AlterField) = "AlterField($(jl(op.table)), $(column_code(op.column))" * (op.preserve_default ? ")" : "; preserve_default = false)")
op_code(op::RenameField) = "RenameField($(jl(op.table)), $(jl(op.old)), $(jl(op.new)))"
op_code(op::SeparateDatabaseAndState) = "SeparateDatabaseAndState(database_operations = [" *
    join(op_code.(op.database_operations), ", ") * "], state_operations = [" * join(op_code.(op.state_operations), ", ") * "])"
function op_code(op::RunSQL)
    kws = String[]
    isempty(op.hints) || push!(kws, "hints = " * repr(op.hints))
    op.elidable && push!(kws, "elidable = true")
    isempty(op.state_operations) || push!(kws, "state_operations = [" * join(op_code.(op.state_operations), ", ") * "]")
    "RunSQL($(jl(op.forward)), $(op.backward === nothing ? "nothing" : jl(op.backward))" * (isempty(kws) ? "" : "; " * join(kws, ", ")) * ")"
end

# an operation of your own: its constructor, by its full name, with its fields
function op_code(op::Operation)
    T = typeof(op)
    mod = join(string.(fullname(parentmodule(T))), ".")
    "$mod.$(nameof(T))(" * join((jl(getfield(op, n)) for n in fieldnames(T)), ", ") * ")"
end
"Built-in schema operations, which the optimizer may fold and move; anything else is a barrier."
is_barrier(op) = op isa Union{RunSQL,RunJulia,SeparateDatabaseAndState} || parentmodule(typeof(op)) !== @__MODULE__

"Whether migration files start with the \"Generated by Juango\" line (makemigrations/squashmigrations `--no-header` turn it off)."
const MIGRATION_HEADER = Base.ScopedValues.ScopedValue(true)
"Where makemigrations and squashmigrations report (nothing: stdout; `--scriptable` sends it to stderr)."
const MIGRATION_LOG_IO = Base.ScopedValues.ScopedValue{Union{Nothing,IO}}(nothing)
migration_log_io() = something(MIGRATION_LOG_IO[], stdout)

function migration_code(m::Migration)
    deps = isempty(m.dependencies) ? "[]" :
           "[" * join(["($(jl(a)), $(jl(n)))" for (a, n) in m.dependencies], ", ") * "]"
    ops = isempty(m.operations) ?
        "        # RunSQL(\"UPDATE ...\", \"UPDATE ...\"),   # forward SQL, reverse SQL\n" *
        "        # RunJulia(() -> ..., () -> ...),         # forward function, reverse function\n" :
        join(["        " * op_code(op) * ",\n" for op in m.operations])
    (MIGRATION_HEADER[] ? "# Generated by Juango $VERSION_STRING on $(Dates.format(now(), "yyyy-mm-dd HH:MM"))\n" : "") * """
    using Juango.Migrations

    Migration(
        dependencies = $deps,$(m.initial ? "\n    initial = true," : "")$(m.atomic ? "" : "\n    atomic = false,")$(isempty(m.replaces) ? "" :
        "\n    replaces = [" * join(["($(jl(a)), $(jl(n)))" for (a, n) in m.replaces], ", ") * "],")
        operations = [
    $ops    ],
    )
    """
end

"""
    suggest_name(ops, initial) -> String

A migration's name from its operations, as Django's `Migration.suggest_name`: "initial", or each
operation's fragment ("person", "delete_person", "person_name", "alter_person_name", ...) joined
until the name would pass 52 characters ("..._and_more"); "auto_<timestamp>" when there are no
operations or one has no fragment (RunSQL, RunJulia, SeparateDatabaseAndState).
"""
function suggest_name(ops, initial)
    initial && return "initial"
    auto() = "auto_" * Dates.format(now(), "yyyymmdd_HHMM")
    frags = String[]
    for op in ops
        f = name_fragment(op)
        f === nothing && return auto()
        push!(frags, replace(lowercase(f), r"\W+" => "_"))
    end
    isempty(frags) && return auto()
    name = frags[1]
    for f in frags[2:end]
        new = name * "_" * f
        length(new) > 52 && return name * "_and_more"
        name = new
    end
    name
end
"An operation's part of a migration name (Django's `migration_name_fragment`), or nothing."
name_fragment(op) = nothing
name_fragment(op::CreateModel) = op.model
name_fragment(op::DeleteModel) = "delete_" * op.table
name_fragment(op::RenameModel) = "rename_" * op.old * "_" * op.new
name_fragment(op::AddField) = op.table * "_" * op.column.name
name_fragment(op::RemoveField) = "remove_" * op.table * "_" * op.name
name_fragment(op::AlterField) = "alter_" * op.table * "_" * op.column.name
name_fragment(op::RenameField) = "rename_" * op.old * "_" * op.table * "_" * op.new
name_fragment(op::AlterUniqueTogether) = "alter_" * op.table * "_unique_together"
name_fragment(op::AlterPrimaryKey) = "alter_" * op.table * "_pk"
name_fragment(op::AlterModelTableComment) = "alter_" * op.table * "_table_comment"
name_fragment(op::Union{AddIndex,AddIndexConcurrently}) = op.table * "_" * something(op.index.name, join(op.index.columns, "_"))
name_fragment(op::Union{RemoveIndex,RemoveIndexConcurrently}) = "remove_" * op.table * "_" * op.name
name_fragment(op::RenameIndex) = "rename_" * op.old_name * "_" * op.new_name
name_fragment(op::AddConstraint) = op.table * "_" * op.constraint.name
name_fragment(op::RemoveConstraint) = "remove_" * op.table * "_" * op.name
name_fragment(op::CreateExtension) = "create_extension_" * op.name
name_fragment(op::CreateCollation) = "create_collation_" * lowercase(op.name)
name_fragment(op::RemoveCollation) = "remove_collation_" * lowercase(op.name)
name_fragment(op::AddConstraintNotValid) = op.table * "_" * op.constraint.name * "_not_valid"
name_fragment(op::ValidateConstraint) = op.table * "_validate_" * lowercase(op.name)

"""
`makemigrations(update = true)`: fold the model changes into the app's latest migration (which
must not be applied yet, nor depended on), optimized, instead of writing a new one.
"""
function update_migration(g::Graph, app, leaves; name, dry_run, questioner, log)
    length(leaves) == 1 || throw(MigrationError("makemigrations --update needs exactly one latest migration in '$app'"))
    k = only(leaves)
    m = g.nodes[k]
    k in applied_migrations() && throw(MigrationError("$(k[2]) has been applied; it can't be updated (write a new migration)"))
    any(o -> k in o.dependencies, values(g.nodes)) && throw(MigrationError("$(k[2]) is a dependency of another migration"))
    any(op -> op isa Union{RunJulia,RunSQL,SeparateDatabaseAndState}, m.operations) &&
        throw(MigrationError("$(k[2]) contains RunSQL, RunJulia or SeparateDatabaseAndState, which can't be rewritten"))
    new = detect_changes(g, app; questioner = questioner)
    if isempty(new)
        log("No changes detected" * (app == "project" ? "" : " in app '$app'"))
        return String[]
    end
    ops = optimize_operations(vcat(m.operations, new), state_before(g, k), app)
    um = Migration(; dependencies = m.dependencies, operations = ops, initial = m.initial, replaces = m.replaces, atomic = m.atomic)
    nm = something(name, k[2][6:end])
    path = write_file(app, parse(Int, k[2][1:4]), nm, um; dry_run = dry_run, log = log)
    !dry_run && path != m.path && rm(m.path)
    [path]
end

"""
    parse_number(name) -> Union{Int,Nothing}

A migration's number from its name, as Django's: a squashed one's is the last it replaces
("0002_squashed_0005" is 5), otherwise the leading digits, or nothing.
"""
function parse_number(name::AbstractString)
    m = match(r".*_squashed_(\d+)", name)
    m === nothing || return parse(Int, m[1])
    m = match(r"^\d+", name)
    m === nothing ? nothing : parse(Int, m.match)
end
next_number(g::Graph, app) = 1 + maximum([something(parse_number(k[2]), 0) for k in keys(g.nodes) if k[1] == app]; init = 0)

function write_file(app, number, name, m::Migration; dry_run = false, log = println)
    dir = migration_dir(app)
    dir === nothing && throw(MigrationError("app '$app' has no migrations directory; set MIGRATION_MODULES[\"$app\"]"))
    fname = lpad(number, 4, '0') * "_" * name * ".jl"
    path = joinpath(dir, fname)
    log("Migrations for '$app':")
    log("  $(relpath_or_abs(path))")
    for op in m.operations
        log("    " * formatted_description(op))
    end
    if !dry_run
        mkpath(dir)
        write(path, migration_code(m))
    end
    path
end
relpath_or_abs(p) = (r = relpath(p); startswith(r, "..") ? p : r)

"Apps whose last `makemigrations` left out foreign keys to tables of apps without migrations yet."
const DEFERRED_APPS = Ref(Set{String}())

"""
    makemigrations_apps(apps; kw...) -> paths

`makemigrations` for several apps: in dependency order, then once more for apps that had to
leave out foreign keys to another of the apps (a cycle), now that those apps have migrations.
"""
function makemigrations_apps(apps; dry_run = false, check = false, named::Bool = false, verbose::Bool = true, kw...)
    DEFERRED_APPS[] = Set{String}()
    order = app_order(apps)
    # (one "No changes detected" for the whole run, as Django's, and only when no app had any: #315)
    paths = reduce(vcat, [makemigrations(; app = a, dry_run = dry_run, check = check, verbose = verbose, report_unchanged = false, kw...)
                          for a in order]; init = String[])
    if isempty(paths) && verbose && !get(kw, :merge, false) && !get(kw, :update, false)
        shown = [string(a) for a in apps if string(a) != "project"]
        println(migration_log_io(), !named || isempty(shown) ? "No changes detected" :
                length(shown) == 1 ? "No changes detected in app '$(only(shown))'" : "No changes detected in apps '$(join(shown, "', '"))'")
    end
    again = [a for a in order if a in DEFERRED_APPS[]]
    (dry_run || check || isempty(again)) && return paths
    DEFERRED_APPS[] = Set{String}()
    vcat(paths, reduce(vcat, [makemigrations(; app = a, kw...) for a in again]; init = String[]))
end

"""
    makemigrations(; app="project", name=nothing, empty=false, merge=false, dry_run=false,
                   check=false, questioner=ask, verbose=true) -> Vector{String}

Write a migration for the changes between `app`'s models and its migrations, and return
the paths written. `check=true` only reports whether a migration is needed (returns the
would-be paths without writing). `merge=true` writes a merge migration for conflicting
branches. `empty=true` writes a migration with no operations, for `RunSQL`/`RunJulia`.
`questioner` answers what can't be told from the models (renames, one-off defaults for a new NOT NULL
column): a `MigrationQuestioner`, `InteractiveMigrationQuestioner` or `NonInteractiveMigrationQuestioner`,
or a function answering the rename questions. The default asks on a terminal (`InteractiveMigrationQuestioner`),
and otherwise answers no and asks for no one-off defaults (`MigrationQuestioner`). `include_header = false` leaves
out the file's "Generated by Juango" line (Django's `--no-header`).
"""
function makemigrations(; include_header::Bool = true, kw...)
    include_header ? makemigrations_(; kw...) : Base.ScopedValues.with(() -> makemigrations_(; kw...), MIGRATION_HEADER => false)
end
function makemigrations_(; app = "project", name = nothing, empty = false, merge = false, dry_run = false,
                        check = false, update = false, questioner = ask, verbose = true, report_unchanged::Bool = true)
    log(msg) = verbose && println(migration_log_io(), msg)
    app = string(app)
    g = build_graph(unique(vcat(migrated_apps(), [app])))
    leaves = leaf_nodes(g, app)
    update && return update_migration(g, app, leaves; name = name, dry_run = dry_run || check, questioner = questioner, log = log)
    if merge
        length(leaves) > 1 || (log("No conflicts detected to merge."); return String[])
        m = Migration(; dependencies = leaves)
        nm = something(name, "merge_" * join([k[2][1:4] for k in leaves], "_"))
        return [write_file(app, next_number(g, app), nm, m; dry_run = dry_run || check, log = log)]
    end
    check_conflicts(g)
    deferred = Tuple{String,String,String,String}[]
    ops = empty ? Operation[] : detect_changes(g, app; questioner = questioner, deferred = deferred)
    for (t, c, r, other) in deferred
        log("  Note: the foreign key $t.$c -> $r is left out until app '$other' has a migration creating $r; " *
            "makemigrations adds it then, in a migration that depends on '$other'.")
    end
    DEFERRED_APPS[] = isempty(deferred) ? DEFERRED_APPS[] : push!(DEFERRED_APPS[], app)
    if isempty(ops) && !empty
        report_unchanged && log("No changes detected" * (app == "project" ? "" : " in app '$app'"))
        return String[]
    end
    initial = isempty(leaves)
    deps = Set{Tuple{String,String}}(leaves)
    tables = Dict(modelmeta(T).table => modelmeta(T).app for T in all_models())
    for op in ops, c in (op isa CreateModel ? op.columns : op isa Union{AddField,AlterField} ? [op.column] : Column[])
        c.references === nothing && continue
        # a FK to USER_MODEL depends on whichever app provides the user model
        c.references == "__user_model__" && (push!(deps, ("__user_model__", "__first__")); continue)
        other = get(tables, c.references, app)
        other == app && continue
        ol = leaf_nodes(g, other)
        isempty(ol) && (log("  Warning: $(c.references) belongs to app '$other', which has no migrations."); continue)
        union!(deps, ol)
    end
    # a renamed table: other apps' migrations name it by its old name, so they must run first (#252);
    # the rename depends on the latest migration of each app with a foreign key to it. A changed primary
    # key too: its SQL alters the foreign keys and children it sees in the state before it (#339)
    if any(op -> op isa Union{RenameModel,AlterPrimaryKey}, ops)
        full = replay(g, keys(g.nodes))
        for op in ops
            op isa Union{RenameModel,AlterPrimaryKey} || continue
            target = op isa RenameModel ? op.old : op.table      # (not `name`: that's makemigrations' own argument)
            for t in values(full)
                t.app == app && continue
                (t.parent == target || any(c -> c.references !== nothing && Juango.ref_table(c.references) == target, t.columns)) || continue
                union!(deps, leaf_nodes(g, t.app))
            end
        end
    end
    for op in ops
        if op isa AddField && !op.column.null && op.column.default === nothing && op.column.db_default === nothing
            bf = backfill_value(op.column)
            log(bf === nothing ?
                "  Warning: $(op.table).$(op.column.name) is NOT NULL with no default; existing rows have no value for it. Give the field a default or null=true." :
                "  Note: existing rows get $(repr(bf)) for the new NOT NULL column $(op.table).$(op.column.name).")
        end
    end
    m = Migration(; dependencies = sort(collect(deps)), operations = ops, initial = initial)
    if !initial && get(Juango.SETTINGS, :MIGRATION_LINT, :warn) !== false      # operations unsafe for a running site
        before = replay(g, reduce(union, (ancestors(g, l) for l in leaves); init = Set{Tuple{String,String}}()))
        m.app = app
        for w in lint_migration(m, before)
            log("  Warning ($(w.id)), operation $(w.op): $(w.msg)\n    $(w.hint)")
        end
    end
    [write_file(app, next_number(g, app), something(name, suggest_name(ops, initial)), m;
                dry_run = dry_run || check, log = log)]
end

"""
    optimize_operations(ops, before, app) -> Vector{Operation}

Fewer operations with the same effect: tables created along the way become one `CreateModel`
with their final definition (and vanish if they're deleted again). On other tables an
`AddField` absorbs later `AlterField`s and `RenameField`s of its column, an `AddField` followed
by a `RemoveField` cancels out, only the last of several `AlterField`s is kept (a `RenameField`
moves before it), renames of a column or a table in a row become one, an `AddIndex` or
`AddConstraint` that's removed again vanishes, and only the last `AlterUniqueTogether` or
`AlterModelTableComment` of a table is kept. `RunSQL`, `RunJulia` and `SeparateDatabaseAndState`
are barriers: nothing is moved or folded across them, so their code sees the tables as
they were at that point.
"""
function optimize_operations(ops::Vector{Operation}, before::SchemaState, app)
    # elidable data migrations reduce away next to any other operation (Django's Operation.reduce)
    length(ops) > 1 && any(is_elidable, ops) &&
        (ops = (kept = filter(!is_elidable, ops); isempty(kept) ? Operation[ops[end]] : kept))
    state = copy_state(before)
    out = Operation[]
    seg = Operation[]
    flush!() = (append!(out, optimize_segment(seg, state, app)); empty!(seg))
    seg_start = copy_state(state)
    for op in ops
        if is_barrier(op)
            flush!()
            state_forwards!(op, state, app)
            push!(out, op)
            seg_start = copy_state(state)
            continue
        end
        # a table created again under a name the segment started with (deleted or renamed away
        # first): the creates move to the front of a segment, so start a new one
        if op isa CreateModel && haskey(seg_start, op.table)
            flush!()
            seg_start = copy_state(state)
        end
        push!(seg, op)
    end
    flush!()
    out
end

"One stretch of operations without barriers, optimized; `state` moves on past them."
function optimize_segment(ops::Vector{Operation}, state::SchemaState, app)
    isempty(ops) && return Operation[]
    after = copy_state(state)
    created = Set{String}()            # tables created by these operations, by their current name
    kept = Operation[]
    for op in ops
        state_forwards!(op, after, app)
        if op isa CreateModel
            push!(created, op.table)
        elseif op isa RenameModel && op.old in created
            delete!(created, op.old); push!(created, op.new)
        elseif op isa DeleteModel && op.table in created
            delete!(created, op.table)
        elseif hasfield(typeof(op), :table) && getfield(op, :table) in created
            # folded into the table's CreateModel
        else
            push!(kept, op)
        end
    end
    creates = Operation[CreateModel(t.name; model = t.model, columns = t.columns, unique_together = t.unique_together,
                                    parent = t.parent, pk = t.pk, indexes = t.indexes, constraints = t.constraints,
                                    pk_columns = t.pk_columns, comment = t.comment, tablespace = t.tablespace)
                        for t in creation_order(Table[after[n] for n in created])]
    for (k, v) in after                # (the caller's state, moved past the segment)
        state[k] = v
    end
    for k in collect(keys(state))
        haskey(after, k) || delete!(state, k)
    end
    vcat(creates, reduce_field_ops(kept))
end

"The table an operation works on (a RenameModel: its new name), or nothing."
op_table(op) = op isa RenameModel ? op.new : hasfield(typeof(op), :table) ? getfield(op, :table) : nothing
op_tables(op) = op isa RenameModel ? (op.old, op.new) : (op_table(op),)

"Merge operations on the same column, index, constraint or table (barriers are handled by the caller)."
function reduce_field_ops(ops::Vector{Operation})
    out = Operation[]
    col(op) = op isa Union{AddField,AlterField} ? (op.table, op.column.name) : op isa RemoveField ? (op.table, op.name) : nothing
    # nothing after out[i] works on `table`
    untouched_after(i, table) = !any(x -> table in op_tables(x), @view out[i+1:end])
    for op in ops
        if op isa RenameField
            i = findlast(x -> x isa Union{AddField,AlterField,RenameField} && x.table == op.table &&
                              (x isa RenameField ? x.new : x.column.name) == op.old, out)
            if i !== nothing && untouched_after(i, op.table)
                prev = out[i]
                if prev isa AddField                                   # added under the new name
                    out[i] = AddField(prev.table, Juango.with_column(prev.column; name = op.new); preserve_default = prev.preserve_default); continue
                elseif prev isa RenameField                            # renamed in one go (or back)
                    prev.old == op.new ? deleteat!(out, i) : (out[i] = RenameField(op.table, prev.old, op.new)); continue
                else                                                   # the rename moves before the AlterField
                    deleteat!(out, i)
                    r = i - 1           # (and joins a rename just before it)
                    if r >= 1 && out[r] isa RenameField && out[r].table == op.table && out[r].new == op.old
                        out[r].old == op.new ? deleteat!(out, r) : (out[r] = RenameField(op.table, out[r].old, op.new))
                    else
                        insert!(out, i, RenameField(op.table, op.old, op.new))
                    end
                    push!(out, AlterField(prev.table, Juango.with_column(prev.column; name = op.new); preserve_default = prev.preserve_default)); continue
                end
            end
        elseif op isa RenameModel
            i = findlast(x -> x isa RenameModel && x.new == op.old, out)
            if i !== nothing && untouched_after(i, op.old)
                prev = out[i]
                prev.old == op.new ? deleteat!(out, i) : (out[i] = RenameModel(prev.old, op.new; model = something(op.model, prev.model, Some(nothing))))
                continue
            end
        elseif op isa RenameIndex
            # an index added or renamed just before takes the new name; renamed back, nothing (Django's reduce)
            i = findlast(x -> (x isa Union{AddIndex,AddIndexConcurrently} && x.table == op.table && x.index.name == op.old_name) ||
                              (x isa RenameIndex && x.table == op.table && x.new_name == op.old_name), out)
            if i !== nothing && !any(x -> x isa Union{RemoveIndex,RemoveIndexConcurrently,AddIndex,AddIndexConcurrently,RenameIndex} &&
                                          x.table == op.table, out[i+1:end])
                prev = out[i]
                if prev isa RenameIndex
                    prev.old_name == op.new_name ? deleteat!(out, i) : (out[i] = RenameIndex(op.table, prev.old_name, op.new_name))
                else
                    out[i] = typeof(prev)(prev.table, renamed_index(prev.index, op.new_name))
                end
                continue
            end
        elseif op isa Union{RemoveIndex,RemoveIndexConcurrently,RemoveConstraint}
            add = op isa RemoveConstraint ? Union{AddConstraint,AddConstraintNotValid} : Union{AddIndex,AddIndexConcurrently}
            i = findlast(x -> x isa add && x.table == op.table && (x isa Union{AddIndex,AddIndexConcurrently} ? x.index.name : x.constraint.name) == op.name, out)
            if i !== nothing
                deleteat!(out, i); continue
            end
        elseif op isa RemoveCollation                                  # (whatever its locale, as Django)
            i = findlast(x -> x isa CreateCollation && x.name == op.name, out)
            if i !== nothing
                deleteat!(out, i); continue
            end
        elseif op isa Union{AlterUniqueTogether,AlterModelTableComment}
            i = findlast(x -> x isa typeof(op) && x.table == op.table, out)
            i === nothing || deleteat!(out, i)
        end
        c = col(op)
        # an earlier op on the same column, with nothing that renames columns of that table in between
        i = c === nothing ? nothing : findlast(x -> col(x) == c, out)
        if i !== nothing && !any(x -> x isa RenameField && x.table == c[1], out[i+1:end])
            prev = out[i]
            if prev isa AddField && op isa AlterField
                # (Django's AddField.reduce: the altered field; a one-off default the AddField had still fills the rows)
                out[i] = !prev.preserve_default && op.preserve_default && op.column.default === nothing ?
                    AddField(prev.table, Juango.with_column(op.column; default = prev.column.default); preserve_default = false) :
                    AddField(prev.table, op.column; preserve_default = op.preserve_default); continue
            elseif prev isa AddField && op isa RemoveField
                deleteat!(out, i); continue
            elseif prev isa AlterField && op isa Union{AlterField,RemoveField}
                deleteat!(out, i)
            end
        end
        push!(out, op)
    end
    out
end

"""
    optimizemigration(app, name; check = false) -> Bool

Rewrite one migration with fewer operations (see `optimize_operations`), keeping its name and
dependencies. Returns whether it changed; `check = true` only reports it. Migrations with
`RunSQL`, `RunJulia` or `SeparateDatabaseAndState` are left alone (their code can't be rewritten).
"""
function optimizemigration(app, name; check = false, verbose = true)
    log(msg) = verbose && println(msg)
    app = string(app)
    g = build_graph(; applied = Set{Tuple{String,String}}())
    k = resolve_name(g, app, string(name))
    m = g.nodes[k]
    any(op -> op isa Union{RunJulia,RunSQL,SeparateDatabaseAndState}, m.operations) &&
        throw(MigrationError("$(k[2]) contains RunSQL, RunJulia or SeparateDatabaseAndState, which optimizemigration can't rewrite"))
    ops = optimize_operations(m.operations, state_before(g, k), app)
    if length(ops) == length(m.operations) && all(((a, b),) -> typeof(a) === typeof(b), zip(ops, m.operations))
        log("No optimizations possible.")
        return false
    end
    log("Optimized from $(length(m.operations)) operations to $(length(ops)) operations.")
    check && return true
    write(m.path, migration_code(Migration(; dependencies = m.dependencies, operations = ops, initial = m.initial, replaces = m.replaces,
                                                    atomic = m.atomic)))
    log("  " * relpath_or_abs(m.path))
    true
end

"""
    squashmigrations(app, stop; start = nothing, name = nothing, dry_run = false, optimize = true, include_header = true) -> path

Write one migration that stands for `app`'s migrations from `start` (default: the first) to
`stop`. Operations on tables that existed before are kept as they were; tables created in
the range become one `CreateModel` with their final definition. The new file lists the
migrations it `replaces`: databases that applied all (or none) of them use it, others keep
using the originals. Once every database has migrated past it, delete the old files and
the `replaces` line. Ranges with `RunSQL` or `RunJulia` (data migrations) are refused, unless they're
`elidable` (then they're left out). `optimize = false` keeps the operations as they are (Django's `--no-optimize`),
`include_header = false` leaves out the "Generated by Juango" line (`--no-header`); `name` is the new file's name after
its number (`--squashed-name`; default `squashed_<stop>`), which mustn't be a migration's already.
"""
function squashmigrations(app, stop; include_header::Bool = true, kw...)
    include_header ? squashmigrations_(app, stop; kw...) :
        Base.ScopedValues.with(() -> squashmigrations_(app, stop; kw...), MIGRATION_HEADER => false)
end
function squashmigrations_(app, stop; start = nothing, name = nothing, dry_run = false, verbose = true, optimize::Bool = true)
    log(msg) = verbose && println(migration_log_io(), msg)
    app = string(app)
    g = build_graph(; applied = Set{Tuple{String,String}}())
    order = [k for k in topo_order(g) if k[1] == app]
    isempty(order) && throw(MigrationError("app '$app' has no migrations"))
    last_k = resolve_name(g, app, string(stop))
    first_k = start === nothing ? order[1] : resolve_name(g, app, string(start))
    i, j = findfirst(==(first_k), order), findfirst(==(last_k), order)
    (i !== nothing && j !== nothing && j > i) || throw(MigrationError("squashmigrations needs at least two migrations, from $(first_k[2]) to $(last_k[2])"))
    range = order[i:j]
    for k in range
        isempty(g.nodes[k].replaces) || throw(MigrationError("$(k[2]) is itself a squashed migration; squash the originals instead"))
        for op in g.nodes[k].operations
            op isa Union{RunSQL,RunJulia,SeparateDatabaseAndState} && !is_elidable(op) && throw(MigrationError(
                "$(k[2]) has a $(nameof(typeof(op))) operation; squashmigrations only combines schema changes " *
                "(squash the migrations before and after it separately)"))
        end
    end
    inrange = Set(range)
    deps = sort(unique([d for k in range for d in g.nodes[k].dependencies if !(d in inrange)]))
    all_ops = Operation[op for k in range for op in g.nodes[k].operations]
    ops = optimize ? optimize_operations(all_ops, state_before(g, first_k), app) : all_ops      # (--no-optimize: as they are)
    # (non-atomic if any of them was)
    m = Migration(; dependencies = deps, operations = ops, initial = g.nodes[first_k].initial, replaces = range,
                  atomic = all(k -> g.nodes[k].atomic, range))
    number = parse(Int, first_k[2][1:4])
    fname = lpad(number, 4, '0') * "_" * something(name, "squashed_" * last_k[2])
    haskey(g.nodes, (app, fname)) && throw(MigrationError("Migration $fname already exists. Use a different name."))
    write_file(app, number, something(name, "squashed_" * last_k[2]), m; dry_run = dry_run, log = log)
end
