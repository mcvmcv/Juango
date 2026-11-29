# --- autodetector -------------------------------------------------------------------------------

"Default questioner: ask on a terminal, otherwise answer no."
function ask(question)
    stdin isa Base.TTY || return false
    print(question, " [y/N] ")
    lowercase(strip(readline())) in ("y", "yes")
end

"""
    detect_changes(g, app; questioner=ask) -> Vector{Operation}

Operations that take `app`'s tables from the state its migrations describe to the state
its models describe. `questioner(question) -> Bool` decides whether a removed plus an
added table or column is really a rename.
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
            push!(ops, AddField(name, defer_missing(name, ncols[c])))
        end
        for c in n.columns
            haskey(ocols, c.name) || continue
            c2 = defer_missing(name, c)
            ocols[c.name] != c2 && push!(ops, AlterField(name, c2))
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
