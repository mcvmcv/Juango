# --- autodetector -------------------------------------------------------------------------------

"Default questioner: ask on a terminal, otherwise answer no."
function ask(question)
    stdin isa Base.TTY || return false
    print(question, " [y/N] ")
    lowercase(strip(readline())) in ("y", "yes")
end

# --- questioners (Django's django.db.migrations.questioner, #460) ---------------------------------------

"""
Thrown where Django's questioner calls `sys.exit(code)` (the user quit, or a non-interactive makemigrations can't
go on); the command line exits with `code`.
"""
struct QuestionerExit <: Exception
    code::Int
end
Base.showerror(io::IO, e::QuestionerExit) = print(io, "QuestionerExit: makemigrations stopped (exit status $(e.code))")

"The questioners' supertype: `MigrationQuestioner`, `InteractiveMigrationQuestioner`, `NonInteractiveMigrationQuestioner`."
abstract type AbstractMigrationQuestioner end
"""
    MigrationQuestioner(rename = false)

What `makemigrations` asks when it can't tell (Django's `MigrationQuestioner`): `ask_rename(q, question)` whether
a table or column was renamed (`rename`: a Bool, or a function of the question, as `questioner = q -> ...`
always was); `ask_not_null_addition`, `ask_not_null_alteration` and `ask_auto_now_add_addition` a one-off default
for a new NOT NULL column or a column made NOT NULL (`nothing`: none); `ask_unique_callable_default_addition`
whether to go on with a unique column whose callable default gives every row the same value. This one asks
nobody: renames as `rename` says, no one-off defaults (existing rows get the type's zero value when a column
is added; a column made NOT NULL is refused by the database while it has NULLs). See
`InteractiveMigrationQuestioner` and `NonInteractiveMigrationQuestioner`.
"""
struct MigrationQuestioner <: AbstractMigrationQuestioner
    rename::Any
end
MigrationQuestioner(; rename = false) = MigrationQuestioner(rename)

"""
    InteractiveMigrationQuestioner(; input = stdin, output = stdout, dry_run = false)

Asks on `input`/`output` (Django's): renames as yes/no questions, and for a new NOT NULL column without a default,
a column made NOT NULL, or a new `auto_now_add` column, a one-off default typed as Julia (`Dates`, `Juango`,
`UUID` are in scope: `Juango.timezone_now` is a callable default), or quit. With `dry_run`, it asks nothing.
"""
Base.@kwdef struct InteractiveMigrationQuestioner <: AbstractMigrationQuestioner
    input::IO = stdin
    output::IO = stdout
    dry_run::Bool = false
end

"""
    NonInteractiveMigrationQuestioner(; verbosity = 1, log = println, dry_run = false)

Asks nobody (Django's, for `makemigrations --noinput`): no renames; a new NOT NULL or `auto_now_add` column without a
default stops makemigrations (`QuestionerExit(3)`) with Django's message; a column made NOT NULL without one is
written so and logged ("... must be corrected").
"""
Base.@kwdef struct NonInteractiveMigrationQuestioner <: AbstractMigrationQuestioner
    verbosity::Int = 1
    log::Any = println
    dry_run::Bool = false
end

"A questioner from `makemigrations`' `questioner` argument: a questioner, or a function answering the rename questions."
as_questioner(q::AbstractMigrationQuestioner) = q
as_questioner(::typeof(ask)) = stdin isa Base.TTY ? InteractiveMigrationQuestioner() : MigrationQuestioner(ask)
as_questioner(q) = MigrationQuestioner(q)

ask_rename(q::MigrationQuestioner, question) = q.rename isa Bool ? q.rename : q.rename(question)
ask_rename(q::NonInteractiveMigrationQuestioner, question) = false
ask_rename(q::InteractiveMigrationQuestioner, question) = boolean_input(q, question * " [y/N]", false)
for f in (:ask_not_null_addition, :ask_not_null_alteration, :ask_auto_now_add_addition, :ask_unique_callable_default_addition)
    @eval $f(::MigrationQuestioner, field, model) = nothing
end

function log_lack_of_migration(q::NonInteractiveMigrationQuestioner, field, model, reason)
    q.verbosity > 0 && q.log("Field '$field' on model '$model' not migrated: $reason.")
end
function ask_not_null_addition(q::NonInteractiveMigrationQuestioner, field, model)
    # (we can't ask the user, so act like the user aborted)
    log_lack_of_migration(q, field, model, "it is impossible to add a non-nullable field without specifying a default")
    throw(QuestionerExit(3))
end
function ask_not_null_alteration(q::NonInteractiveMigrationQuestioner, field, model)
    q.log("Field '$field' on model '$model' given a default of NOT PROVIDED and must be corrected.")
    nothing
end
function ask_auto_now_add_addition(q::NonInteractiveMigrationQuestioner, field, model)
    log_lack_of_migration(q, field, model, "it is impossible to add a field with 'auto_now_add=True' without specifying a default")
    throw(QuestionerExit(3))
end
ask_unique_callable_default_addition(::NonInteractiveMigrationQuestioner, field, model) = nothing

function read_answer(q::InteractiveMigrationQuestioner)
    eof(q.input) && (println(q.output, "\nCancelled."); throw(QuestionerExit(1)))
    readline(q.input)
end
function boolean_input(q::InteractiveMigrationQuestioner, question, default = nothing)
    print(q.output, question, " ")
    eof(q.input) && default !== nothing && (println(q.output); return default)      # (no more answers: the default)
    result = read_answer(q)
    isempty(result) && default !== nothing && return default
    while isempty(result) || !(lowercase(result[1]) in ('y', 'n'))
        print(q.output, "Please answer yes or no: ")
        result = read_answer(q)
    end
    lowercase(result[1]) == 'y'
end
function choice_input(q::InteractiveMigrationQuestioner, question, choices)
    println(q.output, question)
    for (i, c) in enumerate(choices)
        println(q.output, " $i) $c")
    end
    print(q.output, "Select an option: ")
    result = read_answer(q)
    while true
        v = tryparse(Int, strip(result))
        v !== nothing && 0 < v <= length(choices) && return v
        print(q.output, "Please select a valid option: ")
        result = read_answer(q)
    end
end
"The one-off default, typed as Julia (Django's `_ask_default`); `exit` quits."
function ask_default(q::InteractiveMigrationQuestioner; default = "")
    println(q.output, "Please enter the default value as valid Julia.")
    isempty(default) || println(q.output, "Accept the default '$default' by pressing 'Enter' or provide another value.")
    println(q.output, "Dates, Juango and UUID are available, so it is possible to provide e.g. Juango.timezone_now as a value.")
    println(q.output, "Type 'exit' to exit this prompt")
    while true
        print(q.output, isempty(default) ? ">>> " : "[default: $default] >>> ")
        code = strip(read_answer(q))
        isempty(code) && !isempty(default) && (code = default)
        if isempty(code)
            println(q.output, "Please enter some code, or 'exit' (without quotes) to exit.")
        elseif code == "exit"
            throw(QuestionerExit(1))
        else
            try
                m = Module(:JuangoQuestioner)
                Core.eval(m, :(const Juango = $Juango))
                bind_value_types!(m)
                v = Core.eval(m, Meta.parse(code))
                Juango.is_callable_default(v) && Juango.callable_code(v) === nothing &&
                    throw(ArgumentError("an anonymous function can't be written into a migration; give a named one"))
                return v
            catch e
                println(q.output, "$(nameof(typeof(e))): ", sprint(showerror, e))
            end
        end
    end
end
const ONE_OFF_CHOICE = "Provide a one-off default now (will be set on all existing rows with a null value for this column)"
function ask_not_null_addition(q::InteractiveMigrationQuestioner, field, model)
    q.dry_run && return nothing
    choice = choice_input(q, "It is impossible to add a non-nullable field '$field' to $model without specifying a default. " *
                             "This is because the database needs something to populate existing rows.\nPlease select a fix:",
                          [ONE_OFF_CHOICE, "Quit and manually define a default value in the model."])
    choice == 2 && throw(QuestionerExit(3))
    ask_default(q)
end
function ask_not_null_alteration(q::InteractiveMigrationQuestioner, field, model)
    q.dry_run && return nothing
    choice = choice_input(q, "It is impossible to change a nullable field '$field' on $model to non-nullable without providing a default. " *
                             "This is because the database needs something to populate existing rows.\nPlease select a fix:",
                          [ONE_OFF_CHOICE,
                           "Ignore for now. Existing rows that contain NULL values will have to be handled manually, for example with a RunJulia or RunSQL operation.",
                           "Quit and manually define a default value in the model."])
    choice == 2 && return nothing
    choice == 3 && throw(QuestionerExit(3))
    ask_default(q)
end
function ask_auto_now_add_addition(q::InteractiveMigrationQuestioner, field, model)
    q.dry_run && return nothing
    choice = choice_input(q, "It is impossible to add the field '$field' with 'auto_now_add=True' to $model without providing a default. " *
                             "This is because the database needs something to populate existing rows.\n",
                          ["Provide a one-off default now which will be set on all existing rows",
                           "Quit and manually define a default value in the model."])
    choice == 2 && throw(QuestionerExit(3))
    ask_default(q; default = "Juango.timezone_now")
end
function ask_unique_callable_default_addition(q::InteractiveMigrationQuestioner, field, model)
    q.dry_run && return nothing
    choice = choice_input(q, "Callable default on unique field $model.$field will not generate unique values upon migrating.\n" *
                             "Please choose how to proceed:\n",
                          ["Continue making this migration as the first step in writing a manual migration to generate unique values " *
                           "(add the column with null = true, fill it with a RunJulia operation, then make it unique and NOT NULL).",
                           "Quit and edit field options in the model."])
    choice == 2 && throw(QuestionerExit(3))
    nothing
end

"The model field whose column `table.column` is, or nothing (a state that isn't the models')."
function column_field(table, colname)
    for T in all_models()
        m = modelmeta(T)
        (m.table == table && !m.proxy) || continue
        for f in m.fields
            f.kind === :m2m && continue
            Juango.column(f) == colname && return f
        end
    end
    nothing
end

"""
The AddField for a new column (Django's `_generate_added_field`): the column's own default is kept when it is
nullable, has a default or db_default, is generated, is a blank text column (`""` fills the rows) or `auto_now`
(the current time does); otherwise the questioner is asked for a one-off default (`auto_now_add`: its own
question), and an anonymous function default is called once for one.
"""
function added_field_op(q, table, model, c::Column)
    f = column_field(table, c.name)
    fname = f === nothing ? c.name : string(f.name)
    mname = lowercase(something(model, table))
    keep = c.null || c.default !== nothing || c.db_default !== nothing || c.generated !== nothing ||
           (f !== nothing && f.blank && c.kind in (:string, :citext, :binary)) || (f !== nothing && f.auto_now)
    col, preserve = c, true
    if f !== nothing && (f.auto_now || f.auto_now_add && keep) && c.default === nothing && c.db_default === nothing
        # (the current time, as Django's effective_default for auto_now, and for a nullable auto_now_add)
        col, preserve = Juango.with_column(c; default = auto_now_callable(c.kind)), false
    elseif !keep && f !== nothing && Juango.is_callable_default(f.default)
        # (an anonymous function default stays out of the state; called once now for the rows there)
        col, preserve = Juango.with_column(c; default = f.default()), false
    elseif !keep
        d = f !== nothing && f.auto_now_add ? ask_auto_now_add_addition(q, fname, mname) : ask_not_null_addition(q, fname, mname)
        d === nothing || ((col, preserve) = (Juango.with_column(c; default = d), false))
    end
    col.unique && Juango.is_callable_default(col.default) && ask_unique_callable_default_addition(q, fname, mname)
    AddField(table, col; preserve_default = preserve)
end
"What fills the rows of an `auto_now` column when it is added: the current time, as the field's own (Django's effective_default)."
auto_now_callable(kind) = kind === :date ? Juango.auto_now_date : kind === :time ? Juango.auto_now_time : Juango.timezone_now

"""
The AlterField for a changed column (Django's `generate_altered_fields`): a column made NOT NULL without a default
or db_default asks the questioner for a one-off default for its NULLs.
"""
function altered_field_op(q, table, model, old::Column, c::Column)
    if old.null && !c.null && c.default === nothing && c.db_default === nothing && c.generated === nothing
        f = column_field(table, c.name)
        if f !== nothing && Juango.is_callable_default(f.default)      # (an anonymous function default: called once)
            return AlterField(table, Juango.with_column(c; default = f.default()); preserve_default = false)
        end
        d = ask_not_null_alteration(q, f === nothing ? c.name : string(f.name), lowercase(something(model, table)))
        d === nothing || return AlterField(table, Juango.with_column(c; default = d); preserve_default = false)
    end
    AlterField(table, c)
end

"""
    detect_changes(g, app; questioner=ask) -> Vector{Operation}

Operations that take `app`'s tables from the state its migrations describe to the state
its models describe. `questioner` is a `MigrationQuestioner` (or `InteractiveMigrationQuestioner`,
`NonInteractiveMigrationQuestioner`), or a function `questioner(question) -> Bool` that decides whether a
removed plus an added table or column is really a rename (and asks nothing else, as `MigrationQuestioner`).
"""
function detect_changes(g::Graph, app; questioner = ask, deferred = nothing)
    diff_states(replay(g, keys(g.nodes)), models_state(), app; questioner = questioner, deferred = deferred)
end

"""
    diff_states(from, to, app; questioner = ask, deferred = nothing) -> Vector{Operation}

The operations that take `app`'s tables in the migration state `from` to those in `to` (Django's
`MigrationAutodetector(from_state, to_state).changes()`, for one app). `detect_changes` calls it
with the state the migrations build and the models' state.
"""
function diff_states(from::SchemaState, to::SchemaState, app; questioner = ask, deferred = nothing)
    qr = as_questioner(questioner)
    questioner = question -> ask_rename(qr, question)
    # a swapped-out User and its join tables are in neither state's comparison (as in Django)
    sw = swapped_tables()
    old = Dict(k => v for (k, v) in from if v.app == app && !(k in sw))
    new = Dict(k => v for (k, v) in to if v.app == app && !(k in sw))
    ops = Operation[]
    # A foreign key to another app's table that no migration creates yet is left out (the column
    # is created without its constraint) and added by a later migration that depends on that
    # app's, as Django does: otherwise two apps that point at each other can't be migrated.
    # `deferred` collects them, as (table, column, referenced table).
    function defer_missing(table, c::Column)
        (c.references === nothing || c.references == "__user_model__") && return c
        r = Juango.ref_table(c.references)
        t = get(to, r, nothing)
        (t === nothing || t.app == app || haskey(from, r)) && return c
        deferred === nothing || push!(deferred, (table, c.name, r, t.app))
        Juango.with_column(c; references = nothing, ref_column = nothing)
    end

    # renamed tables: a model whose table name changed (Meta(table = ...), or the default name) is
    # renamed without asking, as Django's AlterModelTable; then tables with the same columns, asked
    removed = sort(setdiff(collect(keys(old)), keys(new)))
    added = sort(setdiff(collect(keys(new)), keys(old)))
    work = copy_state(from)
    for t in copy(added)
        new[t].model === nothing && continue
        i = findfirst(r -> old[r].model == new[t].model, removed)
        i === nothing && continue
        r = removed[i]
        op = RenameModel(r, t; model = new[t].model)
        push!(ops, op)
        state_forwards!(op, work, app)
        deleteat!(removed, i)
        filter!(!=(t), added)
    end
    for t in copy(added)
        for r in removed
            # the same column definitions, names aside (a renamed column is asked about later), as Django's
            defs(tb) = sort([repr(Juango.with_column(c; name = "")) for c in tb.columns])
            same = defs(old[r]) == defs(new[t]) && old[r].parent == new[t].parent && old[r].pk == new[t].pk
            if same && questioner("Was the table $(r) renamed to $(t) (model $(new[t].model))?")
                op = RenameModel(r, t; model = new[t].model)
                push!(ops, op)
                state_forwards!(op, work, app)
                filter!(!=(r), removed)
                filter!(!=(t), added)
                break
            end
        end
    end
    old = Dict(k => v for (k, v) in work if v.app == app && !(k in sw))

    # new tables, created so that referenced tables come first
    for t in creation_order(Table[new[t] for t in added])
        push!(ops, CreateModel(t.name; model = t.model, columns = Column[defer_missing(t.name, c) for c in t.columns], unique_together = t.unique_together,
                               parent = t.parent, pk = t.pk, indexes = t.indexes, constraints = t.constraints,
                               pk_columns = t.pk_columns, comment = t.comment))
    end

    # the size of automatic keys first, so foreign keys follow
    for name in sort(collect(intersect(keys(old), keys(new))))
        o, n = old[name], new[name]
        (o.pk != n.pk && Juango.is_auto_pk(o.pk) && Juango.is_auto_pk(n.pk)) && push!(ops, AlterPrimaryKey(name, n.pk))
    end

    # columns of tables that exist in both
    for name in sort(collect(intersect(keys(old), keys(new))))
        o, n = old[name], new[name]
        o.parent != n.parent && throw(MigrationError("changing the parent model of table '$name' isn't supported; create a new model and move the data"))
        # the automatic id to a composite key, back, or another composite key (#259)
        pk_change = (o.pk != n.pk || o.pk_columns != n.pk_columns) && !(Juango.is_auto_pk(o.pk) && Juango.is_auto_pk(n.pk))
        pk_change && !all(p -> Juango.is_auto_pk(p) || p === :composite, (o.pk, n.pk)) &&
            throw(MigrationError("changing the primary key of table '$name' from $(o.pk) to $(n.pk) isn't supported; create a new model and move the data"))
        ocols = Dict(c.name => c for c in o.columns)
        ncols = Dict(c.name => c for c in n.columns)
        gone = sort(setdiff(collect(keys(ocols)), keys(ncols)))
        fresh = [c.name for c in n.columns if !haskey(ocols, c.name)]
        for c in copy(fresh)
            for r in gone
                if same_definition(ocols[r], ncols[c]) && questioner("Was $(name).$(r) renamed to $(name).$(c)?")
                    push!(ops, RenameField(name, r, c))
                    filter!(!=(r), gone)
                    filter!(!=(c), fresh)
                    break
                end
            end
        end
        for c in fresh
            push!(ops, added_field_op(qr, name, n.model, defer_missing(name, ncols[c])))
        end
        for c in n.columns
            haskey(ocols, c.name) || continue
            c2 = defer_missing(name, c)
            ocols[c.name] != c2 && push!(ops, altered_field_op(qr, name, n.model, ocols[c.name], c2))
        end
        pk_change && push!(ops, AlterPrimaryKey(name, n.pk; pk_columns = n.pk_columns))     # (the key's new columns exist by now)
        # unique sets after renames; changed before columns are removed
        renamed = Dict(op.old => op.new for op in ops if op isa RenameField && op.table == name)
        ou = Juango.normalize_unique([[get(renamed, x, x) for x in u] for u in o.unique_together])
        ou == n.unique_together || push!(ops, AlterUniqueTogether(name, n.unique_together))
        o.comment == n.comment || push!(ops, AlterModelTableComment(name, n.comment))
        oix = Dict(i.name => i for i in o.indexes)
        nix = Dict(i.name => i for i in n.indexes)
        # an index that keeps its definition under a new name is renamed in place (Django's RenameIndex)
        ix_gone = [k for k in sort(collect(keys(oix))) if get(nix, k, nothing) != oix[k]]
        ix_new = [k for k in sort(collect(keys(nix))) if get(oix, k, nothing) != nix[k]]
        ix_renames = Tuple{String,String}[]
        for k in ix_gone
            haskey(nix, k) && continue
            j = findfirst(k2 -> !haskey(oix, k2) && !any(r -> r[2] == k2, ix_renames) && renamed_index(oix[k], k2) == nix[k2], ix_new)
            j === nothing || push!(ix_renames, (k, ix_new[j]))
        end
        for k in ix_gone
            any(r -> r[1] == k, ix_renames) || push!(ops, RemoveIndex(name, k))
        end
        for (k, k2) in ix_renames
            push!(ops, RenameIndex(name, k, k2))
        end
        for k in ix_new
            any(r -> r[2] == k, ix_renames) || push!(ops, AddIndex(name, nix[k]))
        end
        ocs = Dict(c.name => c for c in o.constraints)
        ncs = Dict(c.name => c for c in n.constraints)
        for (k, c) in sort(collect(ocs); by = first)
            get(ncs, k, nothing) == c || push!(ops, RemoveConstraint(name, k))
        end
        for (k, c) in sort(collect(ncs); by = first)
            get(ocs, k, nothing) == c || push!(ops, AddConstraint(name, c))
        end
        for r in gone
            push!(ops, RemoveField(name, r))
        end
    end

    # dropped tables, referencing tables first
    for t in reverse(creation_order(Table[old[r] for r in removed]))
        push!(ops, DeleteModel(t.name))
    end
    ops
end

"Tables ordered so that tables referenced by others (within the list) come first."
function creation_order(tables::Vector{Table})
    names = Set(t.name for t in tables)
    byname = Dict(t.name => t for t in tables)
    out = Table[]
    seen = Set{String}()
    visit(t, path) = begin
        t.name in seen && return
        push!(path, t.name)
        for r in vcat([c.references === nothing ? nothing : Juango.ref_table(c.references) for c in t.columns], [t.parent])
            (r !== nothing && r in names && !(r in path)) && visit(byname[r], path)
        end
        pop!(path)
        t.name in seen || (push!(seen, t.name); push!(out, t))
    end
    for t in sort(tables; by = t -> t.name)
        visit(t, String[])
    end
    out
end

"""
    app_order(apps) -> Vector

`apps` ordered so that an app comes after the apps whose new tables its new tables point at
(apps that point at each other stay in the given order; their foreign keys are deferred).
"""
function app_order(apps)
    g = build_graph(unique(vcat(migrated_apps(), collect(apps))))
    from = replay(g, keys(g.nodes))
    to = models_state()
    needs = Dict(a => Set{String}() for a in apps)
    for (name, t) in to
        (haskey(from, name) || !haskey(needs, t.app)) && continue
        for c in t.columns
            (c.references === nothing || c.references == "__user_model__") && continue
            u = get(to, Juango.ref_table(c.references), nothing)
            (u === nothing || u.app == t.app || haskey(from, u.name) || !haskey(needs, u.app)) && continue
            push!(needs[t.app], u.app)
        end
    end
    out = String[]
    visiting = Set{String}()
    visit(a) = begin
        (a in out || a in visiting) && return           # done, or a cycle: leave it to deferral
        push!(visiting, a)
        foreach(visit, sort(collect(needs[a])))
        delete!(visiting, a)
        a in out || push!(out, a)
    end
    foreach(visit, apps)
    out
end
