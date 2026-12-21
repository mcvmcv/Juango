# --- executing ----------------------------------------------------------------------------------

run_action(a::AbstractString) = Juango.execute_schema(a)
run_action(f::Function) = Base.invokelatest(f)   # defined in a migration file loaded after this code was compiled
run_action(a::NotInTransaction) = Juango.in_atomic() &&
    throw(Juango.NotSupportedError("The $(a.op) operation cannot be executed inside a transaction (set atomic = False on the migration)."))

"""
Tables of Juango's `User` (and its many-to-many join tables) when `AUTH_USER_MODEL` names
another model: migrations keep them in their state but don't touch the database, as Django
does for swappable models.
"""
function swapped_tables()
    U = Juango.User
    Juango.get_user_model() === U && return Set{String}()
    t = Juango.modelmeta(U).table
    Set{String}([t; [t * "_" * string(f.name) for f in Juango.modelmeta(U).m2m]])
end
skips_database(op::Operation, swapped) = !isempty(swapped) && hasfield(typeof(op), :table) && getfield(op, :table) in swapped

"""
The SQL (and functions) a migration runs, without running it. With `each`, each operation's actions are given to
`each` as soon as they're made instead (and nothing is returned), so the next operation's are made after they've
run: an operation that looks at the database (a foreign key's constraint names) sees the table a rename before it
made, as Django's executor runs each operation's `database_forwards` in turn (#338).
"""
function migration_actions(g::Graph, k; backwards = false, each = nothing)
    m = g.nodes[k]
    b = backend()
    states = [state_before(g, k)]
    for op in m.operations
        push!(states, state_forwards!(op, copy_state(states[end]), m.app))
    end
    deferred = String[]
    actions = Any[]
    swapped = swapped_tables()
    whole = runs_in_transaction(m, b)
    # a RunJulia that wants a transaction, in a migration that runs outside one, gets its own (Django's atomic operation)
    own(op, acts) = !whole && op isa RunJulia && (op.atomic === true || (m.atomic && op.atomic !== false)) ?
        Any[a isa Function ? (() -> Juango.atomic(a)) : a for a in acts] : acts
    if backwards
        for i in length(m.operations):-1:1
            skips_database(m.operations[i], swapped) && continue
            Base.ScopedValues.with(Juango.STATE_USER_TABLE => Juango.state_user_table(states[i+1])) do
                acts = own(m.operations[i], op_actions(m.operations[i], b, states[i], states[i+1], deferred; back = true, app = m.app))
                each === nothing ? append!(actions, acts) : each(acts)
            end
        end
    else
        for (i, op) in enumerate(m.operations)
            skips_database(op, swapped) && continue
            # (a reference to the user model is to its table as this point in history names it, #252)
            Base.ScopedValues.with(Juango.STATE_USER_TABLE => Juango.state_user_table(states[i])) do
                acts = own(op, op_actions(op, b, states[i], states[i+1], deferred; app = m.app))
                each === nothing ? append!(actions, acts) : each(acts)
            end
        end
    end
    each === nothing || (each(copy(deferred)); return nothing)
    append!(actions, deferred)
    b isa Juango.PostgresBackend ? settle_deferred_triggers(actions) : actions
end

"""
An operation's actions (`back`: undoing it) on the current database, or none when the routers' `allow_migrate`
keeps it off or its model is for another database (`Meta(required_db_vendor)`, `Meta(required_db_features)`): asked with its `hints`, and `model = T` for an operation on a model's table (Django's
`allow_migrate` with hints, `allow_migrate_model`).
"""
function op_actions(op, b, before, after, deferred; back = false, app = "")
    op_allowed(op, app) || return Any[]
    # a model for another database (Meta(required_db_vendor/required_db_features)): kept in the state only, as Django's
    # allow_migrate_model (#497)
    (T = op_model(op, app)) === nothing || Juango.db_requirements_met(T, b) || return Any[]
    (back ? Migrations.backwards : forwards)(op, b, before, after, deferred)
end
op_hints(op) = hasfield(typeof(op), :hints) ? getfield(op, :hints) : (;)
function op_allowed(op, app)
    isempty(Juango.routers()) && return true
    Juango.migrate_allowed(Juango.current_alias(), app; model = op_model(op, app), op_hints(op)...)
end
"The model whose table an operation works on (one in use today), or `nothing`."
function op_model(op, app)
    t = op isa RenameModel ? op.new : hasfield(typeof(op), :table) ? getfield(op, :table) : nothing
    t isa AbstractString || return nothing
    i = findfirst(T -> modelmeta(T).table == t && modelmeta(T).app == app, all_models())
    i === nothing ? nothing : all_models()[i]
end

"""
PostgreSQL refuses `ALTER TABLE` on a table with pending trigger events ("cannot ALTER TABLE
... because it has pending trigger events"): rows written earlier in the same transaction
queue checks of its deferred foreign keys. That happens only when there is data, so it passes
tests on empty tables and fails in production: a backfill or RunPython step, then a column
change. After a data write, the next `ALTER TABLE` gets `SET CONSTRAINTS ALL IMMEDIATE` (run the
checks now) before it and `SET CONSTRAINTS ALL DEFERRED` after.
"""
function settle_deferred_triggers(actions, written = Ref(false))      # (written: carried from one batch to the next)
    out = Any[]
    dirty = written[]
    for a in actions
        if a isa AbstractString
            if dirty && occursin(r"^\s*ALTER\s+TABLE\b"i, a)
                append!(out, ["SET CONSTRAINTS ALL IMMEDIATE", a, "SET CONSTRAINTS ALL DEFERRED"])
                dirty = false
                continue
            end
            occursin(r"^\s*(UPDATE|INSERT|DELETE)\b"i, a) && (dirty = true)
        elseif !(a isa NotInTransaction)
            dirty = true                       # RunPython and other functions can write rows
        end
        push!(out, a)
    end
    written[] = dirty
    out
end

"An initial migration whose tables and columns all exist already (database created before migrations)."
function already_in_database(m::Migration)
    m.initial || return false
    b = backend()
    swapped = swapped_tables()
    # (a model for another database has no table here, as Django's detect_soft_applied skips it)
    elsewhere(op) = (T = op_model(op, m.app)) !== nothing && !Juango.db_requirements_met(T, b)
    tables = [op.table for op in m.operations if op isa CreateModel && !(op.table in swapped) && !elsewhere(op)]
    isempty(tables) && return false
    all(t -> table_exists(b, t), tables) || return false
    for op in m.operations
        (skips_database(op, swapped) || elsewhere(op)) && continue
        if op isa CreateModel
            cols = Set(table_columns(b, op.table))
            all(c -> c.name in cols, op.columns) || return false
        elseif op isa AddField
            op.column.name in Set(table_columns(b, op.table)) || return false
        end
    end
    true
end

"Whether the migration runs in one transaction: `atomic = true` (the default) and no operation that refuses one."
runs_in_transaction(m::Migration, b) = m.atomic && !any(op -> needs_no_transaction(op, b), m.operations)

function apply!(g::Graph, k; backwards = false, fake = false, fake_initial = true, log = println)
    m = g.nodes[k]
    label = backwards ? "  Unapplying $(m)..." : "  Applying $(m)..."
    if !backwards && !fake && fake_initial && already_in_database(m)
        record_applied_all!(m)
        log(label * " FAKED (tables already exist)")
        return
    end
    run = () -> begin
        if !fake
            pg, written = Juango.backend() isa Juango.PostgresBackend, Ref(false)
            migration_actions(g, k; backwards = backwards,
                              each = acts -> foreach(run_action, pg ? settle_deferred_triggers(acts, written) : acts))
        end
        backwards ? record_unapplied_all!(m) : record_applied_all!(m)
    end
    # Migration(atomic = false), and CREATE INDEX CONCURRENTLY & co., which can't run in a transaction
    if !runs_in_transaction(m, Juango.backend())
        Juango.schema_nonatomic(run)
    else
        Juango.schema_atomic(run)
    end
    log(label * (fake ? " FAKED" : " OK"))
end

"""
`migrate(app = ..., prune = true)`: forget migrations recorded as applied whose files no longer
exist, e.g. after deleting the migrations a squashed one replaced (Django's `migrate --prune`).
"""
function prune_migrations(app; log = println)
    app === nothing && throw(MigrationError("migrations can be pruned only for an app: migrate(app = \"...\", prune = true)"))
    g = build_graph(; applied = Set{Tuple{String,String}}())
    gone = sort([k for k in applied_migrations() if k[1] == app && !haskey(g.nodes, k)])
    still_replaced = Set(r for m in values(g.nodes) if m.app == app for r in m.replaces)
    log("Pruning migrations:")
    isempty(gone) && log("  No migrations to prune.")
    for k in gone
        if k in still_replaced
            log("  Skipping $(k[1]).$(k[2]): a squashed migration still lists it in `replaces`; remove that line first.")
        else
            record_unapplied!(k)
            log("  Pruning $(k[1]).$(k[2]) OK")
        end
    end
    nothing
end

function resolve_name(g::Graph, app, name)
    ks = sort([k for k in keys(g.nodes) if k[1] == app && (k[2] == name || startswith(k[2], name))])
    exact = filter(k -> k[2] == name, ks)
    length(exact) == 1 && return exact[1]
    isempty(ks) && throw(MigrationError("no migration in app '$app' matches '$name'"))
    length(ks) > 1 && throw(MigrationError("more than one migration in app '$app' matches '$name': " * join(last.(ks), ", ")))
    ks[1]
end

"""
    migration_plan(g, applied; app=nothing, target=nothing) -> Vector{Pair{key,Bool}}

Steps to run, as `key => backwards`. No `target` applies everything pending. A target of
`\"zero\"` unapplies all of `app`; any other target migrates `app` to exactly that point,
unapplying later migrations (and migrations elsewhere that depend on them).
"""
function migration_plan(g::Graph, applied; app = nothing, target = nothing)
    order = topo_order(g)
    target === nothing && return [k => false for k in order if !(k in applied)]
    app === nothing && throw(ArgumentError("a target needs an app"))
    keep = target == "zero" ? Set{Tuple{String,String}}() : ancestors(g, resolve_name(g, app, target))
    undo = Set{Tuple{String,String}}()
    for k in applied
        haskey(g.nodes, k) || continue
        if k[1] == app && !(k in keep)
            push!(undo, k)
            union!(undo, filter(in(applied), descendants(g, k)))
        end
    end
    plan = [k => true for k in reverse(order) if k in undo]
    append!(plan, [k => false for k in order if k in keep && !(k in applied)])
    plan
end

"""
    migrate(; app=nothing, target=nothing, fake=false, sync=false, verbose=true)

Apply migrations. With no arguments, applies every pending migration and then
synchronises apps that have no migration files. `target` (with `app`, default
`\"project\"`) migrates forwards or backwards to that migration; `\"zero\"` unapplies all.
`fake=true` records migrations without running them. `check=true` only returns whether nothing
is left to apply (Django's `migrate --check`). `sync=true` skips migration files and
only synchronises tables for every model; `run_syncdb=true` with it also sends pre_migrate and post_migrate (content
types, permissions), as Django's migrate with every app's migrations turned off (a test database's TEST MIGRATE = false). `database` picks one of `DATABASES` (default
"default"); the routers' `allow_migrate` decides which apps' migrations really run there
(the others are only recorded).
"""
function migrate(; database = nothing, kw...)
    Threads.atomic_add!(MIGRATING, 1)
    try
        Juango.with_db(() -> migrate_here(; kw...), database)
    finally
        Threads.atomic_sub!(MIGRATING, 1)
    end
end
"How many `migrate` calls are running (nested ones count too): see `is_migrating`."
const MIGRATING = Threads.Atomic{Int}(0)
"""
    is_migrating() -> Bool

Whether `migrate` is running. Unlike the time between `pre_migrate` and `post_migrate`, it ends when a migration fails
too (in Django the failed command's process ends; Juango's `migrate` often runs in a long-lived one, such as a test run).
"""
is_migrating() = MIGRATING[] > 0

function migrate_here(; app = nothing, target = nothing, fake = false, fake_initial = true, sync = false, prune = false,
                      verbose = true, plan_only::Bool = false, check::Bool = false, run_syncdb::Bool = false)
    log(msg) = verbose && println(msg)
    prune && return prune_migrations(app; log = log)
    db = Juango.current_alias()
    allowed(T) = Juango.migrate_allowed(db, modelmeta(T).app; model = T)
    if sync
        log("Synchronizing all models (migration files ignored):")
        labels0 = run_syncdb ? migrate_labels(String[]) : String[]
        emit0(sig) = for a in labels0
            Juango.send(sig, a; app_label = a, database = db, plan = Pair{Tuple{String,String},Bool}[], apps = Juango.HistoricalApps(SchemaState()),
                        verbosity = verbose ? 1 : 0)
        end
        emit0(Juango.pre_migrate)
        sync_models!(filter(T -> Juango.model_in_use(T) && allowed(T), all_models()); verbose = verbose) || log("  No changes.")
        emit0(Juango.post_migrate)
        return nothing
    end
    target !== nothing && app === nothing && (app = "project")
    applied = applied_migrations()
    g = build_graph(; applied = applied)
    check_conflicts(g)
    for m in values(g.nodes)       # a squashed migration whose originals all ran counts as applied
        if !isempty(m.replaces) && !(key(m) in applied) && all(in(applied), m.replaces)
            record_applied!(key(m)); push!(applied, key(m))
        end
    end
    check_consistent_history(g, applied, db)
    plan = migration_plan(g, applied; app = app, target = target)
    check && return isempty(plan)                      # migrate --check: whether nothing is left to apply
    if plan_only                                       # migrate --plan: what would run, and nothing else
        println("Planned operations:")
        isempty(plan) && println("  No planned migration operations.")
        for (k, back) in plan
            println("$(k[1]).$(k[2])", back ? " (unapply)" : "")
            ops = g.nodes[k].operations
            for op in (back ? reverse(ops) : ops)
                println("    ", back ? "Undo " : "", describe(op))
            end
        end
        return plan
    end
    unmigrated = [T for T in all_models() if Juango.model_in_use(T) && !(modelmeta(T).app in migrated_apps()) && allowed(T)]
    log("Operations to perform:")
    isempty(g.nodes) || log("  Apply all migrations: " * join(sort(unique(first.(collect(keys(g.nodes))))), ", "))
    isempty(unmigrated) || target !== nothing ||
        log("  Synchronize unmigrated apps: " * join(sort(unique([modelmeta(T).app for T in unmigrated])), ", "))
    labels = migrate_labels(g)
    emit(sig, st) = for a in labels
        Juango.send(sig, a; app_label = a, database = db, plan = plan, apps = Juango.HistoricalApps(st), verbosity = verbose ? 1 : 0)
    end
    emit(Juango.pre_migrate, replay(g, filter(in(applied), keys(g.nodes))))
    log("Running migrations:")
    isempty(plan) && log("  No migrations to apply.")
    for (k, back) in plan
        apply!(g, k; backwards = back, fake = fake || !Juango.migrate_allowed(db, k[1]), fake_initial = fake_initial, log = log)
    end
    if target === nothing && !isempty(unmigrated)
        log("Synchronizing apps without migrations:")
        sync_models!(unmigrated; verbose = verbose) || log("  No changes.")
    end
    emit(Juango.post_migrate, replay(g, filter(in(applied_migrations()), keys(g.nodes))))
    if verbose && target === nothing
        for a in migrated_apps()
            isempty(detect_changes(g, a; questioner = _ -> false)) && continue
            log("  Your models in app '$a' have changes that are not yet reflected in a migration. " *
                "Run 'manage.jl makemigrations' and then 'manage.jl migrate'.")
        end
    end
    nothing
end

"""
The app labels `pre_migrate`/`post_migrate` are sent for: apps with models in use or
migrations, with contenttypes, auth and sites first (their receivers set up what other
apps' receivers may need).
"""
migrate_labels(g::Graph) = migrate_labels(first.(collect(keys(g.nodes))))
function migrate_labels(migrated::AbstractVector)
    s = Set{String}(modelmeta(T).app for T in all_models() if Juango.model_in_use(T))
    union!(s, migrated)
    union!(s, ("contenttypes", "auth", "sites"))
    firsts = [a for a in ("contenttypes", "auth", "sites") if a in s]
    vcat(firsts, sort!([a for a in s if !(a in firsts)]))
end

# Juango's own post_migrate receivers
function builtin_post_migrate(label; database, kw...)
    label == "contenttypes" && Juango.migrate_allowed(database, "contenttypes") && Juango.update_contenttypes!()
    label == "auth" && Juango.migrate_allowed(database, "auth") && Juango.update_permissions!()
    label == "sites" && Juango.migrate_allowed(database, "sites") && Juango.create_default_site!(; verbosity = something(get(kw, :verbosity, nothing), 1))
    nothing
end
Juango.connect!(Juango.post_migrate, builtin_post_migrate; dispatch_uid = :juango_builtin_post_migrate)

"""
An applied migration whose dependency isn't applied (a migration added to the history after
later ones ran, or a dependency recorded as unapplied by hand) is an error, as Django's
`InconsistentMigrationHistory`: migrating on would run things in the wrong order.
"""
function check_consistent_history(g::Graph, applied, db = "default")
    for k in sort(collect(applied))
        haskey(g.nodes, k) || continue
        for d in g.nodes[k].dependencies
            (haskey(g.nodes, d) && !(d in applied)) &&
                throw(MigrationError("Migration $(k[1]).$(k[2]) is applied before its dependency $(d[1]).$(d[2]) on database '$db'."))
        end
    end
end

function check_conflicts(g::Graph)
    for a in unique(first.(collect(keys(g.nodes))))
        leaves = leaf_nodes(g, a)
        length(leaves) > 1 && throw(MigrationError("conflicting migrations in app '$a': " * join(last.(leaves), ", ") *
                                                   ". Run 'manage.jl makemigrations --merge' to merge them."))
    end
end

"""
    showmigrations(apps...; plan=false, io=stdout) -> Vector{Tuple{String,String,Bool}}

List the migrations of each app (or only of `apps`), with `[X]` when applied (Django's
showmigrations). `plan = true` lists them all in the order `migrate` would apply them, as
`[X]  app.name`. An app that isn't known is an error.
"""
function showmigrations(apps...; plan = false, io = stdout)
    g = build_graph()
    applied = applied_migrations()
    known = known_apps()
    for a in apps
        string(a) in known || throw(MigrationError("No installed app with label '$a'."))
    end
    wanted = isempty(apps) ? known : String[string(a) for a in apps]
    rows = Tuple{String,String,Bool}[]
    if plan
        for k in topo_order(g)
            k[1] in wanted || continue
            push!(rows, (k[1], k[2], k in applied))
            println(io, "[", k in applied ? "X" : " ", "]  ", k[1], ".", k[2])
        end
        return rows
    end
    for a in wanted
        println(io, a)
        ks = [k for k in topo_order(g) if k[1] == a]
        isempty(ks) && println(io, " (no migrations)")
        for k in ks
            push!(rows, (k[1], k[2], k in applied))
            n = length(g.nodes[k].replaces)
            println(io, " [", k in applied ? "X" : " ", "] ", k[2], n > 0 ? " ($n squashed migrations)" : "")
        end
    end
    rows
end

"""
    sqlmigrate(app, name; backwards=false) -> String

The SQL a migration would run on the current database backend.
"""
function sqlmigrate(app, name; backwards = false)
    g = build_graph()
    k = resolve_name(g, app, name)
    parts = String[]
    for a in migration_actions(g, k; backwards = backwards)
        a isa NotInTransaction && continue
        push!(parts, a isa AbstractString ? a * ";" : "-- (Julia function $(a))")
    end
    join(parts, "\n")
end
