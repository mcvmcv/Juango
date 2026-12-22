# --- bulk_create, bulk_update, iterator, select_for_update, set operations ---------------------

struct TransactionManagementError <: Exception
    msg::String
end
Base.showerror(io::IO, e::TransactionManagementError) = print(io, "TransactionManagementError: ", e.msg)

"A feature the database doesn't have (Django's `NotSupportedError`): `select_for_update(no_key = true)` on MySQL."
struct NotSupportedError <: Exception
    msg::String
end
Base.showerror(io::IO, e::NotSupportedError) = print(io, "NotSupportedError: ", e.msg)

"Prepare objects for a bulk insert as `save!` would: timestamps, UUID keys, uploaded files."
function prepare_for_insert!(objs, T)
    ts = timezone_now()
    for o in objs
        data = (getfield(o, :_data)::Dict{Symbol,Any})
        for f in all_fields(T)
            a = attname(f)
            if f.auto_now || (f.auto_now_add && get(data, a, nothing) === nothing)
                v = auto_now_value(f, ts)
                d = descriptor_for(T, a)                 # (DateTimeField.pre_save's setattr: a descriptor's set, #603)
                d === nothing ? (data[a] = v) : descriptor_set!(d, o, v)
            end
            h = field_hook(f, :pre_save)               # (a custom field's, as save!'s: the object is new)
            h === nothing || f.generated !== nothing || (data[a] = h(o, true))
        end
        data[:id] === nothing && pk_kind(T) === :uuid && (data[:id] = uuid4())
        store_uploaded_files!(o, data)
    end
end

"""
    bulk_create(objs; batch_size, ignore_conflicts, update_conflicts, update_fields, unique_fields)

Insert many objects with multi-row INSERTs (no `save!`, no signals) and return them. New
ids are set on SQLite, PostgreSQL and MariaDB (not on MySQL, nor when conflicts are ignored
or updated).

- `ignore_conflicts = true` skips rows that break a unique constraint.
- `update_conflicts = true` updates `update_fields` of the existing row instead; PostgreSQL
  and SQLite also need the `unique_fields` that conflict. Objects with the same
  `unique_fields` values are written once (the last one wins), since PostgreSQL refuses an
  upsert that touches a row twice. `auto_now` fields are updated too, unless
  `touch_auto_now = false`.
"""
bulk_create(objs::AbstractVector{T}; db = nothing, kw...) where {T<:Model} =
    with_db(something(db, routed_db(T, true), Some(nothing))) do
        isempty(objs) || !has_receivers(pre_write, T) ||
            send(pre_write, T; action = :insert, via = :bulk_create, ids = nothing, fields = nothing, instances = collect(objs))
        # (#328: all its batches or none, as Django's atomic(savepoint=False))
        atomic(() -> bulk_create_here(objs; kw...); savepoint = false)
        foreach(set_instance_db!, objs)
        if !isempty(objs) && has_receivers(post_write, T)
            ids = Any[o.pk for o in objs]
            send(post_write, T; action = :insert, via = :bulk_create, ids = any(isnothing, ids) ? nothing : ids, fields = nothing, instances = collect(objs))
        end
        objs
    end
function bulk_create_here(objs::AbstractVector{T}; batch_size = nothing, ignore_conflicts = false,
                     update_conflicts = false, update_fields = nothing, unique_fields = nothing,
                     touch_auto_now::Bool = true) where {T<:Model}
    isempty(objs) && return objs
    table_parent(concrete_model(T)) === nothing ||
        throw(ArgumentError("bulk_create can't be used with multi-table inheritance ($(nameof(T)))"))
    ignore_conflicts && update_conflicts && throw(ArgumentError("bulk_create: pass ignore_conflicts or update_conflicts, not both"))
    b = backend()
    meta = modelmeta(concrete_model(T))
    fieldsof(names) = [let f = findfield(meta, Symbol(n)); f === nothing ? throw(LookupError("$(nameof(T)) has no field '$n'")) : f end
                       for n in names]
    conflict = ""
    if update_conflicts
        update_fields === nothing && throw(ArgumentError("bulk_create(update_conflicts = true) needs update_fields"))
        ufs = fieldsof(update_fields)
        multi_pk(T) && any(f -> any(g -> g === f, pk_fields(T)), ufs) &&
            throw(ArgumentError("bulk_create() cannot be used with primary keys in update_fields."))
        touch_auto_now && append!(ufs, [f for f in meta.fields if f.auto_now && !any(g -> g === f, ufs)])
        ups = [qname(column(f)) for f in ufs]
        if b isa MySQLBackend
            conflict = " ON DUPLICATE KEY UPDATE " * join(["$c = VALUES($c)" for c in ups], ", ")
        else
            unique_fields === nothing && throw(ArgumentError("bulk_create(update_conflicts = true) needs unique_fields on $(vendor(b))"))
            target = [Symbol(n) in (:id, :pk) ? qname("id") : qname(column(fieldsof([n])[1])) for n in unique_fields]
            conflict = " ON CONFLICT (" * join(target, ", ") * ") DO UPDATE SET " * join(["$c = EXCLUDED.$c" for c in ups], ", ")
        end
    elseif ignore_conflicts && !(b isa MySQLBackend)
        conflict = " ON CONFLICT DO NOTHING"
    end
    verb = ignore_conflicts && b isa MySQLBackend ? "INSERT IGNORE INTO" : "INSERT INTO"
    prepare_for_insert!(objs, T)
    number_in_order!(objs, T)
    if ANY_DESCRIPTORS[] && !isempty(descriptor_table(T))
        # each field with a descriptor writes what its get gives, the key too (Django's pre_save and _get_pk_val,
        # getattr); the objects keep their own values (#603)
        swaps = [(o, described_pre_save!(o, nothing)) for o in objs]
        try
            return bulk_insert_rows!(objs, T, meta, conflict, verb, b, batch_size, update_conflicts, unique_fields, fieldsof)
        finally
            for (o, sw) in swaps
                undo_swaps!(getfield(o, :_data)::Dict{Symbol,Any}, sw)
            end
        end
    end
    bulk_insert_rows!(objs, T, meta, conflict, verb, b, batch_size, update_conflicts, unique_fields, fieldsof)
end
# bulk_create's INSERTs, the objects prepared
function bulk_insert_rows!(objs::AbstractVector, ::Type{T}, meta, conflict::String, verb::String, b, batch_size,
                           update_conflicts, unique_fields, fieldsof) where {T<:Model}
    all_objs = objs
    if update_conflicts && unique_fields !== nothing
        objs = dedupe_upsert(objs, [Symbol(n) in (:id, :pk) ? :id : attname(fieldsof([n])[1]) for n in unique_fields])
    end
    fields = [f for f in meta.fields if f.generated === nothing]
    if isempty(fields)                       # nothing to put in VALUES: one row at a time
        foreach(o -> (save_table!(concrete_model(T), (getfield(o, :_data)::Dict{Symbol,Any}), true); refresh_computed!(o)), objs)
        return objs
    end
    tbl = qname(meta.table)
    foreach(o -> fill_julia_defaults!(concrete_model(T), (getfield(o, :_data)::Dict{Symbol,Any})), objs)
    isdef(o, f) = get((getfield(o, :_data)::Dict{Symbol,Any}), attname(f), nothing) === DB_DEFAULT
    # an AutoField(primary_key = true) (#277): the objects without a key are numbered by the database
    af = auto_pk_field(concrete_model(T))
    haskey_(o) = af === nothing ? (getfield(o, :_data)::Dict{Symbol,Any})[:id] !== nothing :
                 get((getfield(o, :_data)::Dict{Symbol,Any}), attname(af), nothing) !== nothing
    for with_id in (true, false)
        group = [o for o in objs if haskey_(o) == with_id]
        isempty(group) && continue
        n = batch_size === nothing ? max(1, 999 ÷ (length(fields) + 1)) : Int(batch_size)
        returning = !with_id && conflict == "" && verb == "INSERT INTO" && supports_insert_returning(b) && (!is_composite(T) || af !== nothing)
        if af !== nothing && !with_id && !returning          # (no RETURNING here: one INSERT each, for its key)
            foreach(o -> save_table!(concrete_model(T), (getfield(o, :_data)::Dict{Symbol,Any}), true), group)
            continue
        end
        for batch in Iterators.partition(group, n)
            # db_default columns left out when no row of the batch sets them; DEFAULT where some do
            bf = [f for f in fields if !all(o -> isdef(o, f), batch) && !(f === af && !with_id)]
            # (SQLite has no DEFAULT in a VALUES row: the db_default itself there, as Django's)
            nodefault = occursin("SQLite", vendor(b))
            cols = vcat(with_id && af === nothing ? [qname("id")] : String[], [qname(column(f)) for f in bf])
            ps, rows_sql = Any[], String[]
            for o in batch
                data = (getfield(o, :_data)::Dict{Symbol,Any})
                marks = String[]
                with_id && af === nothing && (push!(ps, data[:id]); push!(marks, "?"))
                for f in bf
                    if isdef(o, f) && nodefault
                        dv = f.db_default
                        if dv isa Expression
                            m, v = write_values(concrete_model(T), [f], Dict{Symbol,Any}(attname(f) => dv), true)
                            push!(marks, m[1]); append!(ps, v)
                        else
                            push!(ps, to_db_save(f, dv)); push!(marks, "?")
                        end
                    elseif isdef(o, f)
                        push!(marks, "DEFAULT")
                    elseif get(data, attname(f), nothing) isa Expression
                        # Lower(Value("x")), Now(): computed by the database, as save! does (it used to store their text)
                        m, v = write_values(concrete_model(T), [f], data, true)
                        push!(marks, m[1]); append!(ps, v)
                    else
                        push!(ps, to_db_save(f, get(data, attname(f), nothing))); push!(marks, "?")
                    end
                end
                push!(rows_sql, "(" * join(marks, ", ") * ")")
            end
            # (no columns: MySQL has no DEFAULT VALUES; its "() VALUES ()" is the same)
            sql = isempty(cols) ? "$verb $tbl " * (b isa MySQLBackend ? "() VALUES ()" : "DEFAULT VALUES") :
                  "$verb $tbl (" * join(cols, ", ") * ") VALUES " * join(rows_sql, ", ") * conflict
            isempty(cols) && length(batch) > 1 && (foreach(o -> save_table!(concrete_model(T), (getfield(o, :_data)::Dict{Symbol,Any}), true), batch); continue)
            if returning && af !== nothing
                rows = execute(sql * " RETURNING " * qname(column(af)), ps)
                for (o, r) in zip(batch, rows)
                    d = (getfield(o, :_data)::Dict{Symbol,Any})
                    d[attname(af)] = d[:id] = from_db(af, first(values(r)))     # (a custom field's from_db_value: #494)
                end
            elseif returning
                rows = execute(sql * " RETURNING " * qname("id"), ps)
                for (o, r) in zip(batch, rows)
                    (getfield(o, :_data)::Dict{Symbol,Any})[:id] = pk_value(T, r[:id])
                end
            else
                execute_changes(sql, ps)
            end
        end
        with_id && sync_sequence(b, meta.table, af === nothing ? "id" : column(af))
    end
    is_composite(T) && foreach(o -> ((getfield(o, :_data)::Dict{Symbol,Any})[:id] = composite_pk(T, (getfield(o, :_data)::Dict{Symbol,Any}))), objs)
    all_objs
end
"The objects of an upsert with one per key (the last of each), in their order."
function dedupe_upsert(objs, keys_::Vector{Symbol})
    last_ = Dict{Any,Int}()
    for (i, o) in enumerate(objs)
        last_[Tuple(get((getfield(o, :_data)::Dict{Symbol,Any}), k, nothing) for k in keys_)] = i
    end
    length(last_) == length(objs) && return objs
    keep = Set(values(last_))
    [o for (i, o) in enumerate(objs) if i in keep]
end

"""
    bulk_update(objs, [:title, :views]; batch_size) -> Int

Write these fields of many saved objects with a few UPDATE statements (no `save!`, no
signals); returns the number of rows changed. `auto_now` fields (`updated_at`) are stamped and
written too, unless `touch_auto_now = false` (Django leaves them alone).
"""
bulk_update(objs::AbstractVector{T}, fields; db = nothing, kw...) where {T<:Model} =
    with_db(isempty(objs) ? db : write_db(first(objs), db)) do
        signal = !isempty(objs) && (has_receivers(pre_write, T) || has_receivers(post_write, T))
        written = signal ? unique(vcat(Symbol[Symbol(f) for f in fields],
                                       get(kw, :touch_auto_now, true) ? Symbol[f.name for f in all_fields(T) if f.auto_now && f.generated === nothing] : Symbol[])) :
                           Symbol[]
        signal && has_receivers(pre_write, T) &&
            send(pre_write, T; action = :update, via = :bulk_update, ids = Any[o.pk for o in objs], fields = written, instances = collect(objs))
        n = atomic(() -> bulk_update_here(objs, fields; kw...); savepoint = false)      # (#328: all of it or none)
        signal && has_receivers(post_write, T) &&
            send(post_write, T; action = :update, via = :bulk_update, ids = Any[o.pk for o in objs], fields = written, instances = collect(objs))
        n
    end
function bulk_update_here(objs::AbstractVector{T}, fields; batch_size = nothing, touch_auto_now::Bool = true) where {T<:Model}
    isempty(objs) && return 0
    names = Symbol[Symbol(f) for f in fields]
    isempty(names) && throw(ArgumentError("bulk_update needs at least one field"))
    if touch_auto_now
        ts = timezone_now()
        for f in all_fields(T)
            f.auto_now && f.generated === nothing || continue
            f.name in names || attname(f) in names || push!(names, f.name)
            d = descriptor_for(T, attname(f))          # (DateTimeField.pre_save's setattr: a descriptor's set, #603)
            v = auto_now_value(f, ts)
            d === nothing ? foreach(o -> ((getfield(o, :_data)::Dict{Symbol,Any})[attname(f)] = v), objs) :
                            foreach(o -> descriptor_set!(d, o, v), objs)
        end
    end
    flds = Field[]
    for n in names
        n in (:id, :pk) && throw(ArgumentError("bulk_update can't change the primary key"))
        f = findfield(modelmeta(T), n)
        f === nothing && (i = findfirst(g -> g.name === n, all_fields(T)); f = i === nothing ? nothing : all_fields(T)[i])
        (f === nothing || f.kind in (:m2m, :gfk, :grel)) && throw(LookupError("bulk_update: $(nameof(T)) has no concrete field '$n'"))
        f.generated === nothing || throw(ArgumentError("bulk_update: '$n' is generated by the database"))
        is_composite(T) && any(g -> g === f, pk_fields(T)) && throw(ArgumentError("bulk_update() cannot be used with primary key fields."))
        push!(flds, f)
    end
    # (a primary key of its own fields, one or several: no id column, #326)
    is_composite(T) && return bulk_update_composite!(objs, flds, batch_size)
    any(o -> o.id === nothing, objs) && throw(ArgumentError("bulk_update: all objects must be saved first"))
    b = backend()
    cast(f) = b isa PostgresBackend ? "CAST(? AS $(column_type_for(b, column_state(f))))" : "?"
    total = 0
    bytable = Dict{String,Vector{Field}}()
    for f in flds
        push!(get!(bytable, modelmeta(f.model).table, Field[]), f)
    end
    # (a field with a descriptor: what its get gives, as Django's getattr(obj, field.attname), #603)
    descs = ANY_DESCRIPTORS[] ? descriptor_table(T) : NO_DESCRIPTORS.descs
    for (table, tf) in bytable
        n = batch_size === nothing ? max(1, 900 ÷ (2 * length(tf) + 1)) : Int(batch_size)
        for batch in Iterators.partition(objs, n)
            sets, ps = String[], Any[]
            for f in tf
                push!(sets, qname(column(f)) * " = CASE " * qname("id") * join([" WHEN ? THEN " * cast(f) for _ in batch]) * " END")
                d = isempty(descs) ? nothing : get(descs, attname(f), nothing)
                for o in batch
                    push!(ps, o.id, to_db_save(f, d === nothing ? field_data(o, attname(f)) : descriptor_get(d, o)))
                end
            end
            append!(ps, Any[o.id for o in batch])
            sql = "UPDATE $(qname(table)) SET " * join(sets, ", ") * " WHERE " * qname("id") * " IN (" * join(fill("?", length(batch)), ", ") * ")"
            total += execute_changes(sql, ps)
        end
    end
    total
end

"bulk_update for a composite key: each row picked out by all its key's columns."
Base.@nospecializeinfer function bulk_update_composite!(@nospecialize(objs::AbstractVector), flds::Vector{Field}, batch_size)
    T = eltype(objs)
    # (a key field with a descriptor: the key through it, as Django's obj.pk; the other fields' values too, #603)
    descs = ANY_DESCRIPTORS[] ? descriptor_table(T) : NO_DESCRIPTORS.descs
    keys = isempty(descs) || !any(f -> haskey(descs, attname(f)), pk_fields(T)) ? Any[set_pk(o) for o in objs] :
           Any[described_key(o, descs) for o in objs]
    any(isnothing, keys) && throw(ArgumentError("bulk_update: all objects must be saved first"))
    b = backend()
    cast(f) = b isa PostgresBackend ? "CAST(? AS $(column_type_for(b, column_state(f))))" : "?"
    cond = "(" * join([qname(column(g)) * " = ?" for g in pk_fields(T)], " AND ") * ")"
    table = modelmeta(concrete_model(T)).table
    n = batch_size === nothing ? max(1, 900 ÷ ((length(pk_fields(T)) + 1) * length(flds) + length(pk_fields(T)))) : Int(batch_size)
    total = 0
    for batch in Iterators.partition(collect(zip(objs, keys)), n)
        sets, ps = String[], Any[]
        for f in flds
            push!(sets, qname(column(f)) * " = CASE" * join([" WHEN $cond THEN " * cast(f) for _ in batch]) * " END")
            d = isempty(descs) ? nothing : get(descs, attname(f), nothing)
            for (o, k) in batch
                append!(ps, pk_parts(k)); push!(ps, to_db_save(f, d === nothing ? field_data(o, attname(f)) : descriptor_get(d, o)))
            end
        end
        foreach(((_, k),) -> append!(ps, pk_parts(k)), batch)
        sql = "UPDATE $(qname(table)) SET " * join(sets, ", ") * " WHERE " * join(fill(cond, length(batch)), " OR ")
        total += execute_changes(sql, ps)
    end
    total
end

# An object's key through its key fields' descriptors, as Django's obj.pk (_get_pk_val, getattr); nothing when a
# part isn't set (#603)
Base.@nospecializeinfer function described_key(@nospecialize(o::Model), descs::Dict{Symbol,Any})
    vals = Any[]
    for f in pk_fields(typeof(o))
        d = get(descs, attname(f), nothing)
        push!(vals, d === nothing ? field_data(o, attname(f)) : descriptor_get(d, o))
    end
    any(isnothing, vals) ? nothing : length(vals) == 1 ? vals[1] : Tuple(vals)
end

struct QuerySetIterator
    qs::QuerySet
    chunk_size::Int
end

"""
    iterator(qs; chunk_size = nothing)

Iterate over a large queryset without loading it all, as Django's: one query, its rows read `chunk_size` at a
time (2000 when not given) and made into objects as they come. On PostgreSQL that's a server-side cursor (unless the
database's setting has `"DISABLE_SERVER_SIDE_CURSORS" => true`, for a transaction pooler); SQLite steps through the
statement; MySQL's driver buffers the result and the rows are converted a chunk at a time. Nothing is cached on the
queryset. `prefetch_related` runs per chunk, and then `chunk_size` must be given.

Outside a transaction, the PostgreSQL cursor holds a pooled connection until the last row is read (or the iterator is
garbage collected, if a loop leaves early). On SQLite, rows written to the table while it's read may or may not be seen.
"""
Base.@nospecializeinfer function iterator(@nospecialize(qs::QuerySet); chunk_size::Union{Nothing,Integer} = nothing)
    if chunk_size === nothing
        isempty(qs.prefetch) ||
            throw(ArgumentError("chunk_size must be provided when using QuerySet.iterator() after prefetch_related()."))
        chunk_size = 2000
    end
    chunk_size > 0 || throw(ArgumentError("Chunk size must be strictly positive."))
    QuerySetIterator(qs, Int(chunk_size))
end
Base.@nospecializeinfer iterator(@nospecialize(T::Type{<:Model}); kw...) = iterator(objects(T); kw...)
Base.IteratorSize(::Type{QuerySetIterator}) = Base.SizeUnknown()
Base.eltype(it::QuerySetIterator) = it.qs.values_fields === nothing ? model_of(it.qs) :
    it.qs.values_mode === :dict ? Dict{Symbol,Any} : Any
"An iteration of a `QuerySetIterator`: its query's stream, the chunk of objects being handed out."
mutable struct QuerySetIterState
    stream::RowStream
    compiler::Any
    related::Any
    buf::Vector
    i::Int
end
function Base.iterate(it::QuerySetIterator)
    qs = it.qs
    qs.isnone && return nothing
    st = in_db(qs) do
        qs.for_update === nothing || in_atomic() ||
            throw(TransactionManagementError("select_for_update cannot be used outside of a transaction."))
        sql, ps, c, related = build_select(qs)
        QuerySetIterState(open_stream(sql, ps, it.chunk_size), c, related, Any[], 1)
    end
    iterate(it, st)
end
function Base.iterate(it::QuerySetIterator, st::QuerySetIterState)
    while st.i > length(st.buf)
        st.stream.open || return nothing
        rows = next_chunk!(st.stream, it.chunk_size)
        isempty(rows) && return nothing
        qs = it.qs
        st.buf = in_db(() -> qs.values_fields === nothing ? objects_from_rows(qs, rows, st.related) :
                                                         values_from_rows(qs, rows, st.compiler), qs)
        st.i = 1
    end
    x = st.buf[st.i]
    st.i += 1
    x, st
end

"""
    select_for_update(qs; nowait = false, skip_locked = false, of = (), no_key = false)

Lock the selected rows until the end of the transaction (`SELECT ... FOR UPDATE`). Must be
evaluated inside `atomic()`. `nowait` fails instead of waiting for a lock, `skip_locked`
leaves locked rows out, and `of = ("self", "author")` (PostgreSQL) locks only those tables
of a `select_related` query; `no_key` (PostgreSQL) takes the weaker `FOR NO KEY UPDATE` lock,
which doesn't block rows referring to the locked ones. SQLite locks the whole database for a
write transaction, so there it only checks for the transaction.
"""
function select_for_update(qs::QuerySet; nowait = false, skip_locked = false, of = (), no_key = false)
    nowait && skip_locked && throw(ArgumentError("The nowait option cannot be used with skip_locked."))
    chain(qs; for_update = (nowait = nowait, skip_locked = skip_locked, of = collect(of), no_key = no_key))
end
Base.@nospecializeinfer select_for_update(@nospecialize(T::Type{<:Model}); kw...) = select_for_update(objects(T); kw...)

Base.@nospecializeinfer function combine(op, @nospecialize(qs::QuerySet), others; keep_all = false)
    T = model_of(qs)
    isempty(others) && return qs
    parts = QuerySet[]
    values_parts = qs.values_fields !== nothing
    for q in (qs, others...)
        # rows as objects need one model; values/values_list rows only the same number of columns (as Django)
        (q.values_fields !== nothing) == values_parts ||
            throw(ArgumentError("$op: combine querysets of objects with each other, and values/values_list querysets with each other"))
        values_parts || model_of(q) === T || throw(ArgumentError("$op: all querysets must be of $(nameof(T)) (values/values_list querysets of other models can be combined)"))
        (q.limit === nothing && q.offset == 0) || throw(ArgumentError("$op: slice the combined queryset, not its parts"))
        isempty(q.related) || throw(ArgumentError("$op: select_related isn't supported in combined querysets"))
        if q.combinator !== nothing && q.combinator[1] === op && q.combinator[3] == keep_all
            append!(parts, q.combinator[2])          # (a ∪ b) ∪ c is one UNION of three parts
        else
            push!(parts, q)
        end
    end
    vf = first(parts).values_fields
    if vf === nothing
        all(p -> p.values_fields === nothing, parts) || throw(ArgumentError("$op: the querysets must select the same fields"))
    else
        all(p -> p.values_fields !== nothing && length(p.values_fields) == length(vf), parts) ||
            throw(ArgumentError("$op: the querysets must select the same number of columns ($(length(vf)))"))
    end
    vm = first(parts).values_mode
    chain(QuerySet{T}(Q[], String[], nothing, 0, false); prefetch = copy(qs.prefetch), values_fields = vf,
          combinator = (op, parts, keep_all), db = qs.db, values_mode = vm, fetch_mode = qs.fetch_mode)
end

"""
    union(qs, others...; all = false)
    intersection(qs, others...)
    difference(qs, others...)

Combine querysets of the same model with SQL `UNION`, `INTERSECT` or `EXCEPT` (`all = true`
keeps duplicates). The result can be ordered (by field names), sliced, counted and
iterated, but not filtered further. `values` querysets combine too.
"""
Base.union(qs::QuerySet, others::QuerySet...; all = false) = combine(:union, qs, others; keep_all = all)
intersection(qs::QuerySet, others::QuerySet...; all = false) = combine(:intersection, qs, others; keep_all = all)
difference(qs::QuerySet, others::QuerySet...; all = false) = combine(:difference, qs, others; keep_all = all)

struct DoesNotExist <: Exception
    model::Any
    lookup::String
end
Base.showerror(io::IO, e::DoesNotExist) = print(io, nameof(e.model), ".DoesNotExist: no object matches ", e.lookup)
struct MultipleObjectsReturned <: Exception
    model::Any
    lookup::String
end
Base.showerror(io::IO, e::MultipleObjectsReturned) = print(io, nameof(e.model), ".MultipleObjectsReturned: more than one object matches ", e.lookup)
"""
    ObjectNotUpdated(model, msg)

A save that had to UPDATE a row found none: `save!(obj; force_update = true)` ("Forced update did not affect any
rows.") or `save!(obj; update_fields = ...)` ("Save with update_fields did not affect any rows."). Django's
`ObjectNotUpdated` and `Model.NotUpdated` (`NotUpdated` is the same type); `model` is the object's model, so a
handler for a parent model checks `Place in Juango.lineage(e.model)`. (Django's is also a
`DatabaseError`; before #499 Juango threw a plain `DatabaseError`.)
"""
struct ObjectNotUpdated <: Exception
    model::Any
    msg::String
end
const NotUpdated = ObjectNotUpdated
Base.showerror(io::IO, e::ObjectNotUpdated) = print(io, nameof(e.model), ".NotUpdated: ", e.msg)

"""
    get(qs_or_Model; lookups...)

Exactly one matching object. Throws `DoesNotExist` or `MultipleObjectsReturned`.
"""
function Base.get(@nospecialize(qs::QuerySet), qargs::Union{Q,Expression}...; kw...)     # (Exists(...) too, #332)
    T = model_of(qs)
    sliced = qs.limit !== nothing || qs.offset != 0
    # get(qs[1:1]) without lookups: the slice's row (its ordering decides which), as Django's qs[0:1].get()
    q = sliced && isempty(qargs) && isempty(kw) ? qs : filter(qs, qargs...; kw...)
    # one row is wanted: no ORDER BY (as Django), unless DISTINCT ON or a slice needs it
    !sliced && (q.distinct_fields === nothing || isempty(q.distinct_fields)) && (q = chain(q; order = Any[NO_ORDER]))
    v = fetch(chain(q; limit = min(something(q.limit, 2), 2)))
    desc = join(["$k=$(repr(v))" for (k, v) in kw], ", ")
    isempty(v) && throw(DoesNotExist(T, desc))
    length(v) > 1 && throw(MultipleObjectsReturned(T, desc))
    v[1]
end
Base.get(@nospecialize(T::Type{<:Model}), qargs::Union{Q,Expression}...; kw...) = get(objects(T), qargs...; kw...)

"""
    update!(qs; field=value, ...) -> Int

Bulk SQL UPDATE of all matching rows; returns the number of rows changed.
Does not call `save!` or send signals. `auto_now` fields (`updated_at`) are set to now too,
unless the call sets them itself or passes `touch_auto_now = false` (Django leaves them alone).
"""
function update!(qs::QuerySet; touch_auto_now::Bool = true, kw...)
    assert_unsliced(qs, "update")          # Django: "Cannot update a query once a slice has been taken."
    has_distinct_fields(qs) && throw(ArgumentError("Cannot call update() after .distinct(*fields)."))
    vals = touch_auto_now && !isempty(kw) ? with_auto_now(model_of(qs), kw) : kw
    in_db(qs, true) do
        T = model_of(qs)
        (has_receivers(post_write, T) || has_receivers(pre_write, T)) || return update_here!(qs; vals...)
        ids = row_keys(qs)                     # before: the update may change what the filter matches
        isempty(ids) || !has_receivers(pre_write, T) ||
            send(pre_write, T; action = :update, via = :update, ids = ids, fields = Symbol[p.first for p in vals], instances = nothing)
        n = update_here!(qs; vals...)
        isempty(ids) || send(post_write, T; action = :update, via = :update, ids = ids, fields = Symbol[p.first for p in vals], instances = nothing)
        n
    end
end
"`kw` plus now for each `auto_now` field it doesn't set."
Base.@nospecializeinfer function with_auto_now(@nospecialize(T::Type), kw)
    out = Pair{Symbol,Any}[k => v for (k, v) in kw]
    ts = timezone_now()
    for f in all_fields(T)
        f.auto_now && f.generated === nothing || continue
        any(p -> p.first in (f.name, attname(f)), out) || push!(out, f.name => auto_now_value(f, ts))
    end
    out
end
Base.@nospecializeinfer function update_here!(@nospecialize(qs::QuerySet); kw...)
    T = model_of(qs)
    # a composite key, a ForeignObject and F(:pk) of a composite key aren't columns (Django's FieldErrors)
    for (k, v) in kw
        k === :pk && multi_pk(T) && throw(LookupError("Composite primary key fields must be updated individually."))
        any(g -> g.name === k, foreign_objects(T)) &&
            throw(LookupError("Cannot update model field <ForeignObject: $k> (only concrete fields are permitted)"))
        v isa F && v.name == "pk" && multi_pk(T) &&
            throw(LookupError("Composite primary keys expressions are not allowed in this query ($k=F('pk'))."))
    end
    qs.isnone && return 0
    meta = modelmeta(T)
    sets, ps = String[], Any[]
    mytable = modelmeta(T).table
    if any(k -> modelmeta(getfield_meta(T, k).model).table != mytable, keys(kw))
        # fields live in several tables (multi-table inheritance): one UPDATE per table, same ids
        ids = collect(values_list(qs, :id; flat = true))
        return atomic(; savepoint = false) do                    # (#328: every table's UPDATE, or none)
            n = 0
            for M in vcat([concrete_model(T)], ancestors(T))
                mine = [k => v for (k, v) in kw if modelmeta(getfield_meta(T, k).model).table == modelmeta(M).table]
                isempty(mine) && continue
                n = max(n, update!(filter(base_objects(M); id__in = ids); mine...))
            end
            n
        end
    end
    c = SQLCompiler(T)
    for (k, a) in qs.annotations; c.annotations[Symbol(k)] = a; end      # update!(annotate(qs; a = F(:value)); other = F(:a))
    for (k, v) in kw
        f = getfield_meta(T, k)
        if v isa Expression
            contains_window(v) && throw(ArgumentError("Window expressions are not allowed in this query ($k=$(repr(v)))."))
            sql, p = compile_expr(c, v)
            isempty(c.joins) || throw(ArgumentError("Joined field references are not permitted in this query (update!: expressions can only use the model's own fields)"))
            (c.uses_aggregate || contains_aggregate(v)) &&
                throw(ArgumentError("update!: aggregate functions are not allowed in an update ($k = $(repr(v)))"))
            f.kind === :geometry && (sql = geometry_expr_sql(c, f, v, sql))
            push!(sets, qname(column(f)) * " = " * sql)
            append!(ps, p)
        else
            push!(sets, qname(column(f)) * " = " * (extension_kind(f.kind) ? kind_placeholder(Val(f.kind), f, v) : "?"))
            push!(ps, to_db_save(f, v))
        end
    end
    isempty(sets) && return 0
    sub, sps = select_sql(qs; columns = pk_select(meta.table, T), ordered = false)
    target = is_composite(T) ? "(" * join([qname(column(f)) for f in pk_fields(T)], ", ") * ")" : qname("id")
    execute_changes("UPDATE $(qname(meta.table)) SET $(join(sets, ", ")) WHERE $target IN ($(in_subquery(backend(), sub)))", vcat(ps, sps))
end

"""
Deleting was refused because rows still point at the objects through an `on_delete = :PROTECT`
key. `protected_objects` is a queryset of those rows (as Django's), `model` the model being
deleted; `protected_message(e)` is a sentence for users.
"""
struct ProtectedError <: Exception
    msg::String
    protected_objects::Any
    model::Any
end
ProtectedError(msg::AbstractString) = ProtectedError(String(msg), nothing, nothing)
Base.showerror(io::IO, e::ProtectedError) = print(io, "ProtectedError: ", e.msg)
"Deleting would leave rows pointing through an `on_delete = :RESTRICT` key at deleted rows (`restricted_objects`, as Django's)."
struct RestrictedError <: Exception
    msg::String
    restricted_objects::Any
    model::Any
end
RestrictedError(msg::AbstractString) = RestrictedError(String(msg), nothing, nothing)
Base.showerror(io::IO, e::RestrictedError) = print(io, "RestrictedError: ", e.msg)

"""
    protected_message(e::Union{ProtectedError,RestrictedError}; limit = 5) -> String

A sentence for users about a refused delete, naming what blocks it, with plurals that agree:
`Can't delete this author: 1 article still refers to it (“Hello”).`,
`Can't delete this author: 3 articles still refer to it (“A”, “B”, “C”).` Up to `limit`
objects are named, then "and N more". Falls back to the error's own message.
"""
function protected_message(e::Union{ProtectedError,RestrictedError}; limit::Int = 5)
    rows = e isa ProtectedError ? e.protected_objects : e.restricted_objects
    (rows === nothing || e.model === nothing) && return e.msg
    M = model_of(rows)
    n = count(rows)
    n == 0 && return e.msg
    names = ["“" * string(o) * "”" for o in fetch(rows[1:min(n, limit)])]
    n > limit && push!(names, interpolate(gettext("and %(n)d more"), Dict("n" => n - limit)))
    noun = n == 1 ? modelmeta(M).verbose_name : modelmeta(M).verbose_name_plural
    interpolate(ngettext("Can't delete this %(model)s: %(n)d %(noun)s still refers to it (%(names)s).",
                         "Can't delete this %(model)s: %(n)d %(noun)s still refer to it (%(names)s).", n),
                Dict("model" => modelmeta(e.model).verbose_name, "n" => n, "noun" => noun, "names" => join(names, ", ")))
end

"""
Every row a deletion reaches through cascades (model => keys), and the `:RESTRICT` relations it
meets on the way. As in Django, a restricted row may be deleted only when the rows pointing at it
are deleted by the same operation.
"""
Base.@nospecializeinfer function deletion_closure!(seen::IdDict{Any,Set{Any}}, restricts, @nospecialize(T), ids; keep_parents::Bool = false)
    T = concrete_model(T)
    new = setdiff(Set{Any}(ids), get!(Set{Any}, seen, T))
    isempty(new) && return
    union!(seen[T], new)
    v = collect(new)
    for (_, M, f) in reverse_foreign_objects(T)
        rel = fobj_referrers(T, M, f, v)
        rel === nothing && continue
        f.on_delete === :CASCADE ? deletion_closure!(seen, restricts, M, row_keys(rel)) :
            f.on_delete === :RESTRICT && push!(restricts, (T, M, f, rel))
    end
    is_composite(T) && !natural_pk(T) && return          # (a natural key is referred to like an id: #221)
    for g in generic_relations(T)
        grel_is_direct(g) && continue        # (a direct relation's rows: through their foreign key's on_delete)
        M = related_model(g)
        ctf, fkf = g.through
        deletion_closure!(seen, restricts, M, row_keys(filter(base_objects(M), Q(Symbol(ctf, :_id) => generic_ct(T, g).id), Q(Symbol(fkf, "__in") => v))))
    end
    for C in child_models(T)
        deletion_closure!(seen, restricts, C, collect(values_list(filter(base_objects(C); id__in = v), :id; flat = true)))
    end
    for (_, M, f) in deletion_referrers(T)
        rel = filter(base_objects(M), referrers_q(f, v))
        f.on_delete === :CASCADE ? deletion_closure!(seen, restricts, M, row_keys(rel)) :
            f.on_delete === :RESTRICT && push!(restricts, (T, M, f, rel))
    end
    P = table_parent(T)
    P === nothing || keep_parents || deletion_closure!(seen, restricts, P, v)
    nothing
end

"Raise `RestrictedError` if deleting these rows would orphan rows behind a `:RESTRICT` key."
Base.@nospecializeinfer function check_restricted(@nospecialize(T), ids; keep_parents::Bool = false)
    seen, restricts = IdDict{Any,Set{Any}}(), Any[]
    deletion_closure!(seen, restricts, T, ids; keep_parents)
    for (R, M, f, rel) in restricts
        left = setdiff(Set{Any}(row_keys(rel)), get(seen, concrete_model(M), Set{Any}()))
        isempty(left) || throw(RestrictedError("cannot delete some $(nameof(R)) objects because they are referenced through restricted foreign key $(nameof(M)).$(f.name)",
                                               filter(base_objects(M); id__in = collect(left)), R))
    end
end

"The object or queryset whose `delete!` is running: pre_delete and post_delete's `origin`."
const DELETE_ORIGIN = Base.ScopedValues.ScopedValue{Any}(nothing)
"The rows a running `delete!` has deleted, by model label (cascades and multi-table parents included)."
const DELETE_COUNTS = Base.ScopedValues.ScopedValue{Union{Nothing,Dict{String,Int}}}(nothing)
"Count `n` deleted rows of `T` for the running `delete!`; returns `n`."
Base.@nospecializeinfer function count_deleted!(@nospecialize(T::Type), n::Integer)
    c = DELETE_COUNTS[]
    (c === nothing || n == 0) && return n
    k = model_label(concrete_model(T))
    c[k] = get(c, k, 0) + n
    n
end
"""
Run a deletion, counting its rows: `(total = n, counts = Dict("app.Model" => n, ...))`, as Django's delete() returns
`(n, {label: n})`: the total includes the rows removed by cascades (and a multi-table child's parent rows).
"""
function with_delete_counts(f)
    c = Dict{String,Int}()
    Base.ScopedValues.with(f, DELETE_COUNTS => c)
    (total = sum(values(c); init = 0), counts = c)
end

"""
Delete rows by key, with `on_delete` handling: the entry point of `delete!`. `keep_parents` keeps a multi-table
child's parent rows (and what refers to them), as Django's `delete(keep_parents=True)`.
"""
Base.@nospecializeinfer delete_rows!(@nospecialize(T), ids; keep_parents::Bool = false) =
    ((isempty(ids) || !any_restrict()) || check_restricted(T, ids; keep_parents); delete_ids!(T, ids; keep_parents))
"Whether any relation uses `on_delete = :RESTRICT` (otherwise deleting needs no look-ahead)."
any_restrict() = cached_relations(:any_restrict, Model) do _
    any(f -> f.kind in (:fk, :fobj) && f.on_delete === :RESTRICT, (f for M in MODEL_LIST for f in vcat(all_fields(M), foreign_objects(M))))
end

"The value an `on_delete = :SET_DEFAULT` or `SET(...)` key takes."
function on_delete_value(f::Field)
    v = f.on_delete isa OnDeleteSet ? f.on_delete.value : default_value(f)
    v isa Function && (v = v())
    v isa Model ? target_value(f, v) : v
end
"The rows whose foreign key `f` points at the rows with these ids (through the related table with a `to_field`)."
referrers_q(f::Field, ids) = fk_to_field(f) === nothing ? Q(Symbol(attname(f), "__in") => ids) : Q(Symbol(f.name, "__id__in") => ids)

Base.@nospecializeinfer function delete_ids!(@nospecialize(T::Type), ids::Vector; keep_parents::Bool = false)
    isempty(ids) && return 0
    T = concrete_model(T)
    delete_fobj_refs!(T, ids)
    is_composite(T) && !natural_pk(T) && return delete_composite!(T, ids)
    for g in generic_relations(T)    # objects pointing here through a GenericForeignKey
        grel_is_direct(g) && continue        # (a direct relation's rows: through their foreign key's on_delete)
        M = related_model(g)
        ctf, fkf = g.through
        rel = filter(base_objects(M), Q(Symbol(ctf, :_id) => generic_ct(T, g).id), Q(Symbol(fkf, "__in") => ids))
        delete_ids!(M, row_keys(rel))
    end
    for C in child_models(T)        # rows of subclasses that extend these rows
        delete_ids!(C, collect(values_list(filter(base_objects(C); id__in = ids), :id; flat = true)))
    end
    for (_, M, f) in deletion_referrers(T)
        leaves_to_db(f) && continue          # (DO_NOTHING, or the database's own ON DELETE, #228)
        rel = filter(base_objects(M), referrers_q(f, ids))
        if f.on_delete === :CASCADE || f.on_delete === :RESTRICT    # (restricted rows were checked: they go too)
            delete_ids!(M, row_keys(rel))
        elseif f.on_delete === :SET_NULL
            update!(rel; Symbol(attname(f)) => nothing)
        elseif f.on_delete === :SET_DEFAULT || f.on_delete isa OnDeleteSet
            # a callable default is called only when some row needs it (it may create the row it returns)
            lazy = (f.on_delete isa OnDeleteSet ? f.on_delete.value : f.default) isa Function
            (!lazy || exists(rel)) && update!(rel; Symbol(attname(f)) => on_delete_value(f))
        elseif f.on_delete === :PROTECT
            exists(rel) && throw(ProtectedError("cannot delete $(nameof(T)) objects because they are referenced through protected foreign key $(nameof(M)).$(f.name)", rel, T))
        end
    end
    signal = has_receivers(pre_delete, T) || has_receivers(post_delete, T)
    doomed = signal ? fetch(filter(base_objects(T); id__in = ids)) : T[]
    foreach(o -> send(pre_delete, T; instance = o, origin = DELETE_ORIGIN[], database = current_alias()), doomed)
    isempty(ids) || !has_receivers(pre_write, T) ||
        send(pre_write, T; action = :delete, via = :delete, ids = collect(Any, ids), fields = nothing, instances = nothing)
    n = 0
    for chunk in Iterators.partition(ids, 500)
        n += execute_changes("DELETE FROM $(qname(modelmeta(T).table)) WHERE $(qname(natural_pk(T) ? column(pk_fields(T)[1]) : "id")) IN (" *
                             join(fill("?", length(chunk)), ",") * ")", collect(chunk))
    end
    count_deleted!(T, n)
    foreach(o -> send(post_delete, T; instance = o, origin = DELETE_ORIGIN[], database = current_alias()), doomed)
    n > 0 && has_receivers(post_write, T) && send(post_write, T; action = :delete, via = :delete, ids = collect(Any, ids), fields = nothing, instances = nothing)
    P = table_parent(T)
    P === nothing || keep_parents || delete_ids!(P, ids)     # the parent rows these rows extend
    n
end

"The primary keys of a queryset's rows: ids, or tuples for a composite key."
Base.@nospecializeinfer row_keys(@nospecialize(qs::QuerySet)) = is_composite(model_of(qs)) ? Any[o.pk for o in fetch(qs)] : collect(values_list(qs, :id; flat = true))

"Delete rows of a model with a composite primary key (only ForeignObjects can refer to them; see `delete_fobj_refs!`)."
Base.@nospecializeinfer function delete_composite!(@nospecialize(T::Type), keys::Vector)
    signal = has_receivers(pre_delete, T) || has_receivers(post_delete, T)
    doomed = signal ? fetch(filter(base_objects(T); pk__in = keys)) : T[]
    foreach(o -> send(pre_delete, T; instance = o, origin = DELETE_ORIGIN[], database = current_alias()), doomed)
    isempty(keys) || !has_receivers(pre_write, T) ||
        send(pre_write, T; action = :delete, via = :delete, ids = collect(Any, keys), fields = nothing, instances = nothing)
    cond = join([qname(column(f)) * " = ?" for f in pk_fields(T)], " AND ")
    n = 0
    for k in keys
        n += execute_changes("DELETE FROM $(qname(modelmeta(T).table)) WHERE $cond", pk_parts(k))
    end
    count_deleted!(T, n)
    foreach(o -> send(post_delete, T; instance = o, origin = DELETE_ORIGIN[], database = current_alias()), doomed)
    n > 0 && has_receivers(post_write, T) && send(post_write, T; action = :delete, via = :delete, ids = collect(Any, keys), fields = nothing, instances = nothing)
    n
end

"""
Whether deleting `T`'s rows is one DELETE (Django's fast delete): nothing refers to them that needs
handling (keys with any on_delete but DO_NOTHING, generic relations, foreign objects, multi-table
children or parents) and no delete or write signal has receivers.
"""
Base.@nospecializeinfer function fast_deletable(@nospecialize(T::Type))
    C = concrete_model(T)
    is_composite(C) && return false
    table_parent(C) === nothing && isempty(child_models(C)) && isempty(generic_relations(C)) || return false
    isempty(reverse_foreign_objects(C)) || return false
    all(r -> leaves_to_db(r[3]), deletion_referrers(C)) || return false
    !any(s -> has_receivers(s, C), (pre_delete, post_delete, pre_write, post_write))
end

"""
    delete!(qs) -> (total, counts)

Delete all matching rows (with `on_delete` handling for related objects). Returns, as Django's `delete()`, the number
of rows deleted, cascades included, and the count per model: `(total = 3, counts = Dict("shop.Order" => 1,
"shop.Line" => 2))`, so `n, counts = delete!(qs)`, or `delete!(qs).total`.
"""
# (a sliced queryset is refused, as Django: "Cannot use 'limit' or 'offset' with delete()")
Base.@nospecializeinfer function Base.delete!(@nospecialize(qs::QuerySet))
    assert_unsliced(qs, "delete")
    qs.values_fields === nothing || throw(ArgumentError("delete() can't follow values() or values_list()"))
    qs.distinct_fields === nothing || isempty(qs.distinct_fields) || throw(ArgumentError("delete() can't follow distinct(fields...)"))
    in_db(qs, true) do
        T = model_of(qs)
        with_delete_counts() do
            qs.isnone && return nothing
            if fast_deletable(T)                   # one statement: DELETE ... WHERE id IN (the query's ids)
                meta = modelmeta(concrete_model(T))
                sub, sps = select_sql(qs; columns = pk_select(meta.table, T), ordered = false)
                count_deleted!(T, execute_changes("DELETE FROM $(qname(meta.table)) WHERE $(qname("id")) IN ($(in_subquery(backend(), sub)))", sps))
                return nothing
            end
            Base.ScopedValues.with(() -> atomic(() -> delete_rows!(T, row_keys(qs)); savepoint = false), DELETE_ORIGIN => qs)
            nothing
        end
    end
end

Base.show(io::IO, qs::QuerySet{T}) where {T} = print(io, "<QuerySet{", nameof(T), "}>")
Base.@nospecializeinfer function Base.show(io::IO, ::MIME"text/plain", @nospecialize(qs::QuerySet))
    items = fetch(qs[1:min(something(qs.limit, 21), 21)])
    print(io, "<QuerySet [", join([repr(x) for x in first(items, 20)], ", "), length(items) > 20 ? ", ...(remaining elements truncated)..." : "", "]>")
end
tattr(qs::QuerySet, ::Val{:count}) = count(qs)
tattr(qs::QuerySet, ::Val{:all}) = qs
tattr(qs::QuerySet, ::Val{:exists}) = exists(qs)
tattr(qs::QuerySet, ::Val{:first}) = first(qs)
tattr(qs::QuerySet, ::Val{:last}) = last(qs)
