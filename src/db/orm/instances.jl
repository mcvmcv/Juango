# --- instance operations ----------------------------------------------------------------

"""
    save!(obj; db = nothing, update_fields = nothing) -> obj

INSERT (when `obj.id === nothing`) or UPDATE the object. Sets `auto_now` /
`auto_now_add` timestamps.

`update_fields = [:status, :approved_at]` writes only those columns (Django's
`save(update_fields=...)`), so concurrent changes to other fields aren't overwritten:
`auto_now` fields are written with them (unlike Django; `touch_auto_now = false` leaves them
out unless listed), an empty list saves nothing (and sends no signals),
an unknown name is an error, and so is a row that no longer exists. `pre_save` and
`post_save` receive `update_fields` (a `Set{Symbol}`, or `nothing`).

`force_insert = true` INSERTs even when the object has a primary key (an IntegrityError if the row
exists); `force_update = true` UPDATEs, and it's an `ObjectNotUpdated` ("Forced update did not affect any
rows."; Django's `Model.NotUpdated`, also what `update_fields` throws for a missing row) if no row was there to update (Django's `save(force_insert=..., force_update=...)`). For a
multi-table child, as Django: `force_insert = true` INSERTs the child's own table, and a parent's only
when a table above it was inserted (else UPDATE, then INSERT if there was no row); a tuple of parents
(`force_insert = (Counter,)`, or `(Juango.Model,)` for all) INSERTs into those tables without trying an
UPDATE first.
"""
Base.@nospecializeinfer function save!(@nospecialize(obj::Model); db = nothing, update_fields = nothing, touch_auto_now::Bool = true,
                                      force_insert = false, force_update::Bool = false)
    T = typeof(obj)
    force_insert = validate_force_insert(T, force_insert)
    !isempty(force_insert) && force_update && throw(ArgumentError("Cannot force both insert and updating in model saving."))
    !isempty(force_insert) && update_fields !== nothing && throw(ArgumentError("Cannot force an insert with update_fields."))
    keyed = false               # a natural or composite key given by hand, on an object not saved before
    if force_update
        d = getfield(obj, :_data)::Dict{Symbol,Any}
        key = d[:id] === nothing && is_composite(T) ? composite_pk(T, d) : d[:id]
        key === nothing && throw(ArgumentError("Cannot force an update in save() with no primary key."))
        d[:id] === nothing && (d[:id] = key; keyed = true)
        update_fields === nothing && (update_fields = [attname(f) for f in all_fields(T) if haskey(d, attname(f)) && f.generated === nothing &&
                                                       !(multi_pk(T) && any(g -> g === f, pk_fields(T)))])
    end
    only = update_fields === nothing ? nothing : update_field_set(T, update_fields)
    only !== nothing && isempty(only) && return obj
    alias = write_db(obj, db)
    # an object loaded with only()/defer() saves the fields it has (loaded or set since), as Django's
    # save(update_fields = <loaded fields>): tables with none of them aren't written. Saved to another database, it
    # loads the rest (from its own) and writes them all, as Django's.
    if only === nothing && (getfield(obj, :_data)::Dict{Symbol,Any})[:id] !== nothing && !is_composite(T)
        data_ = getfield(obj, :_data)::Dict{Symbol,Any}
        if instance_db(obj) !== nothing && something(alias, current_alias()) != instance_db(obj)
            foreach(f -> haskey(data_, attname(f)) || getproperty(obj, attname(f)), all_fields(T))
        end
        if any(f -> !haskey(data_, attname(f)), all_fields(T))
            only = Set{Symbol}(attname(f) for f in all_fields(T) if haskey(data_, attname(f)))
            isempty(only) && return obj
        end
    end
    if only !== nothing && touch_auto_now          # updated_at is stamped with the listed fields
        foreach(f -> f.auto_now && f.generated === nothing && push!(only, attname(f)), all_fields(T))
    end
    only !== nothing && (getfield(obj, :_data)::Dict{Symbol,Any})[:id] === nothing &&
        throw(ArgumentError("save!(::$(nameof(T)); update_fields) needs an object that's already saved"))
    with_db(alias) do
        check_relations_db(obj)
        number_in_order!(obj)
        try
            Base.ScopedValues.with(() -> save_here!(obj, only; force_insert = force_insert), FORCED_UPDATE => force_update,
                                   SELECT_ON_SAVE => get(modelmeta(T).extra, :select_on_save, false) === true)
        catch
            keyed && ((getfield(obj, :_data)::Dict{Symbol,Any})[:id] = nothing)       # (still not saved)
            rethrow()
        end
        set_instance_db!(obj)
    end
end

# --- Meta(order_with_respect_to = :parent) ------------------------------------------------------------

"The foreign key a model is ordered with respect to (`Meta(order_with_respect_to = ...)`), or nothing."
Base.@nospecializeinfer function order_wrt_field(@nospecialize(T::Type))
    k = get(modelmeta(concrete_model(T)).extra, :order_with_respect_to, nothing)
    k === nothing ? nothing : getfield_meta(T, Symbol(k))
end

"The next `_order` among the objects with `pv` as their order_with_respect_to field's value (Django's Max(_order) + 1, else 0)."
Base.@nospecializeinfer function next_in_order(@nospecialize(T::Type), f::Field, pv)
    m = aggregate(filter(base_objects(T), Q(attname(f) => pv)); m = Max(:_order))[:m]
    m === nothing ? 0 : Int(m) + 1
end

"A new object of an ordered model goes last among its parent's (one past the highest `_order`, as Django's)."
Base.@nospecializeinfer function number_in_order!(@nospecialize(obj::Model))
    T = typeof(obj)
    f = order_wrt_field(T)
    f === nothing && return
    data = getfield(obj, :_data)::Dict{Symbol,Any}
    data[:id] === nothing || return
    data[:_order] = next_in_order(T, f, get(data, attname(f), nothing))
    nothing
end

"bulk_create's numbering: the objects without an `_order` go last among their parent's, in the order given (one query per parent)."
Base.@nospecializeinfer function number_in_order!(@nospecialize(objs::AbstractVector), @nospecialize(T::Type))
    f = order_wrt_field(T)
    f === nothing && return
    next = Dict{Any,Int}()
    for o in objs
        data = getfield(o, :_data)::Dict{Symbol,Any}
        get(data, :_order, nothing) === nothing || continue
        pv = get(data, attname(f), nothing)
        n = get!(() -> next_in_order(T, f, pv), next, pv)
        data[:_order] = n
        next[pv] = n + 1
    end
    nothing
end

"""
    get_order(parent, Child) -> Vector of ids

The ids of `parent`'s `Child` objects in their order (Django's `parent.get_child_order()`), for a
model with `Meta(order_with_respect_to = :parent_field)`.
"""
Base.@nospecializeinfer function get_order(@nospecialize(parent::Model), @nospecialize(T::Type{<:Model}))
    f = order_wrt_field(T)
    f === nothing && throw(ArgumentError("$(nameof(T)) has no Meta(order_with_respect_to = ...)"))
    collect(values_list(order_by(filter(base_objects(T), Q(attname(f) => target_value(f, parent))), "_order", "id"), :id; flat = true))
end

"""
    set_order!(parent, Child, ids)

Put `parent`'s `Child` objects in this order (Django's `parent.set_child_order(ids)`): the `i`th id's
`_order` becomes `i - 1`, in one UPDATE. Ids of other parents' objects are ignored.
"""
Base.@nospecializeinfer function set_order!(@nospecialize(parent::Model), @nospecialize(T::Type{<:Model}), ids)
    f = order_wrt_field(T)
    f === nothing && throw(ArgumentError("$(nameof(T)) has no Meta(order_with_respect_to = ...)"))
    want = collect(ids)
    isempty(want) && return nothing
    # one UPDATE of this parent's objects, as Django's bulk_update: an id that isn't one of them is left alone
    update!(filter(base_objects(T), Q(attname(f) => target_value(f, parent)), Q(id__in = want));
            _order = Case((When(Q(id = id); then = Value(i - 1)) for (i, id) in enumerate(want))...; output_field = IntegerField()))
    nothing
end

"The next object in its parent's order (`get_previous_in_order` the previous one), or nothing."
Base.@nospecializeinfer get_next_in_order(@nospecialize(obj::Model)) = neighbour_in_order(obj, 1)
Base.@nospecializeinfer get_previous_in_order(@nospecialize(obj::Model)) = neighbour_in_order(obj, -1)
Base.@nospecializeinfer function neighbour_in_order(@nospecialize(obj::Model), step::Int)
    T = typeof(obj)
    f = order_wrt_field(T)
    f === nothing && throw(ArgumentError("$(nameof(T)) has no Meta(order_with_respect_to = ...)"))
    o = getproperty(obj, :_order)
    sibs = filter(base_objects(T), Q(attname(f) => getproperty(obj, attname(f))))
    step > 0 ? first(order_by(filter(sibs; _order__gt = o), "_order", "id")) :
               first(order_by(filter(sibs; _order__lt = o), "-_order", "-id"))
end

"The attribute names (`author_id` for `author`) of the fields in `update_fields`, checked."
Base.@nospecializeinfer function update_field_set(@nospecialize(T::Type), names)
    out = Set{Symbol}()
    for n in names
        s = Symbol(n)
        f = findfirst(f -> f.name === s || attname(f) === s, all_fields(T))
        # a package's relation kept in memory (JuangoCMS's ParentalKey): named for post_save, which commits it
        f === nothing && related_assign_hook(T, s) !== nothing && (push!(out, s); continue)
        f === nothing && throw(ArgumentError("$(nameof(T)) has no field '$s' (in update_fields)"))
        # a composite key's parts aren't updated (the row is found by them), as Django's message
        multi_pk(T) && any(g -> g === all_fields(T)[f], pk_fields(T)) &&
            throw(ArgumentError("The following fields do not exist in this model, are m2m fields, primary keys, or are non-concrete fields: $s"))
        push!(out, attname(all_fields(T)[f]))
    end
    out
end

# Where to write an object: `db`, else the enclosing `using_db` block, else the routers (told the object, as Django's
# instance hint), else where it came from.
Base.@nospecializeinfer function write_db(@nospecialize(obj::Model), db)
    db !== nothing && return db
    db_pinned() && return nothing
    isempty(routers()) ? instance_db(obj) : route_write(typeof(obj); instance = obj)
end

"Refuse to save an object whose related objects (already loaded) live in another database."
Base.@nospecializeinfer function check_relations_db(@nospecialize(obj::Model))
    me = current_alias()
    for (k, v) in (getfield(obj, :_cache)::Dict{Symbol,Any})
        v isa Model || continue
        other = instance_db(v)
        (other === nothing || other == me) && continue
        ok = ask_routers(allow_relation, obj, v)
        ok === true && continue
        throw(ArgumentError("$(nameof(typeof(obj))).$k is an object from database '$other'; this one is saved to '$me' " *
                            "(a router's allow_relation can permit it)"))
    end
end

"""
Before a save, the keys of related objects assigned while they were unsaved: one saved since gives its key
now (Child(parent = p); save!(p); save!(child)), one still unsaved refuses the save, as Django ("save()
prohibited to prevent data loss due to unsaved related object"), instead of writing NULL.
"""
Base.@nospecializeinfer function sync_related_keys!(@nospecialize(obj::Model), only)
    cache = (getfield(obj, :_cache)::Dict{Symbol,Any})
    isempty(cache) && return
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    for f in all_fields(typeof(obj))
        f.kind === :fk || continue
        (only === nothing || attname(f) in only) || continue
        rel = get(cache, f.name, nothing)
        rel isa Model || continue
        get(data, attname(f), nothing) === nothing || continue          # (a key given directly stands)
        (getfield(rel, :_data)::Dict{Symbol,Any})[:id] === nothing &&
            throw(ArgumentError("save!() prohibited to prevent data loss due to unsaved related object '$(f.name)'"))
        data[attname(f)] = target_value(f, rel)
    end
    # a generic key assigned an object that wasn't saved then: refused now, or its id picked up if it's saved since
    for g in generic_fks(typeof(obj))
        rel = get(cache, g.name, nothing)
        rel isa Model || continue
        ctf, fkf = g.related
        (only === nothing || fkf in only) || continue
        get(data, fkf, nothing) === nothing || continue
        rel.id === nothing && throw(ArgumentError("save!() prohibited to prevent data loss due to unsaved related object '$(g.name)'"))
        data[fkf] = getfield_meta(typeof(obj), fkf).kind in STRING_KINDS ? string(rel.id) : rel.id
    end
end

"Whether the object is being saved as loaded from a fixture: pre_save and post_save's `raw` (Django's)."
const SAVE_RAW = Base.ScopedValues.ScopedValue(false)

"save!'s force_insert as Django's: false is (), true the model itself, else a tuple of the model's bases (or Model) whose tables to INSERT into."
function validate_force_insert(@nospecialize(T::Type), x)
    x === false && return ()
    x === true && return (T,)
    x isa Tuple || throw(TypeError(Symbol("save!"), "force_insert must be a bool or tuple.", Union{Bool,Tuple}, x))
    for m in x
        (m isa Type && m <: Model) || throw(TypeError(Symbol("save!"), "Invalid force_insert member. $(repr(m)) must be a model subclass.", Type{<:Model}, m))
        (m === Model || T <: m || m in ancestors(T)) ||
            throw(TypeError(Symbol("save!"), "Invalid force_insert member. $(nameof(m)) must be a base of $(nameof(T)).", Type{<:Model}, m))
    end
    x
end
"Is table `M` one force_insert names (itself, a subtype of a member, or with Model, every table)?"
forced_table(@nospecialize(M::Type), fi::Tuple) = any(m -> m === Model || M <: m || m in ancestors(M) || M === concrete_model(m), fi)
const FORCED_UPDATE = Base.ScopedValues.ScopedValue(false)
"Saving a model with `Meta(select_on_save = true)`: a SELECT finds whether the row is there before the UPDATE (#497)."
const SELECT_ON_SAVE = Base.ScopedValues.ScopedValue(false)

Base.@nospecializeinfer function save_here!(@nospecialize(obj::Model), only::Union{Nothing,Set{Symbol}} = nothing; force_insert = ())
    force_insert isa Bool && (force_insert = validate_force_insert(typeof(obj), force_insert))
    T = typeof(obj)
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    sync_related_keys!(obj, only)
    ts = timezone_now()
    created = data[:id] === nothing
    for f in all_fields(T)
        a = attname(f)
        only === nothing || a in only || continue
        if f.auto_now || (f.auto_now_add && (data[:id] === nothing || get(data, a, missing) === nothing))
            v = auto_now_value(f, ts)
            d = descriptor_for(T, a)                     # (DateTimeField.pre_save's setattr: a descriptor's set, #595)
            d === nothing ? (data[a] = v) : descriptor_set!(d, obj, v)
        end
        # a custom field's pre_save(obj, add): the value saved, kept on the object (not for a fixture's raw save, as Django's)
        h = field_hook(f, :pre_save)
        h === nothing || SAVE_RAW[] || f.generated !== nothing || (data[a] = h(obj, created))
    end
    has_receivers(pre_save, T) && send(pre_save, T; instance = obj, created = created, update_fields = only, raw = SAVE_RAW[], database = current_alias())
    has_receivers(pre_write, T) && send(pre_write, T; action = created ? :insert : :update, via = :save, ids = Any[data[:id]],
                                        fields = only === nothing ? nothing : collect(only), instances = [obj])
    store_uploaded_files!(obj, data)
    if ANY_DESCRIPTORS[]
        # a field with a descriptor saves what its get gives (Django's Field.pre_save, getattr), the object keeps its own (#595)
        swaps = described_pre_save!(obj, only)
        if !isempty(swaps)
            exprs = try
                write_rows!(obj, data, only, force_insert, created)
            finally
                undo_swaps!(data, swaps)
            end
            return saved!(obj, exprs, only, created)
        end
    end
    saved!(obj, write_rows!(obj, data, only, force_insert, created), only, created)
end

# save! and bulk_create: each field with a descriptor (not one with a pre_save of its own or auto_now) gets its
# descriptor's value for the write, a key field's too (Django's _get_pk_val, getattr, #603); the values swapped in,
# (attname, the stored value, the saved one)
Base.@nospecializeinfer function described_pre_save!(@nospecialize(obj::Model), only::Union{Nothing,Set{Symbol}})
    swaps = Tuple{Symbol,Any,Any}[]
    T = typeof(obj)
    tbl = descriptor_table(T)
    isempty(tbl) && return swaps
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    for f in all_fields(T)
        a = attname(f)
        d = get(tbl, a, nothing)
        (d === nothing || !haskey(data, a) || (only !== nothing && !(a in only))) && continue
        (f.generated !== nothing || f.auto_now || f.auto_now_add || field_hook(f, :pre_save) !== nothing) && continue
        old = data[a]
        v = descriptor_get(d, obj)
        v === old && continue
        push!(swaps, (a, old, v))
        data[a] = v
    end
    swaps
end

# described_pre_save!'s values put back: each stored value, unless the write changed it (a key the database gave)
function undo_swaps!(data::Dict{Symbol,Any}, swaps::Vector{Tuple{Symbol,Any,Any}})
    for (a, old, new) in swaps
        get(data, a, NOTFOUND) === new && (data[a] = old)
    end
end

# save!'s writes: the rows of each table (the object's data as it is now); the fields written as expressions
Base.@nospecializeinfer function write_rows!(@nospecialize(obj::Model), data::Dict{Symbol,Any}, only::Union{Nothing,Set{Symbol}},
                                             force_insert, created::Bool)
    T = typeof(obj)
    exprs = [f for f in all_fields(T) if get(data, attname(f), nothing) isa Expression && (only === nothing || attname(f) in only)]
    chain_ = reverse(vcat([concrete_model(T)], ancestors(T)))     # root table first
    fresh = !isempty(force_insert) && data[:id] !== nothing      # save!(...; force_insert): INSERT with the key given
    if data[:id] === nothing && pk_kind(T) === :uuid
        data[:id] = uuid4()           # UUID keys are made here, so the row is inserted directly
        fresh = true
    end
    if only !== nothing
        # only the tables with a listed field; the row must be there
        tables = [M for M in chain_ if any(f -> attname(f) in only, modelmeta(M).fields)]
        # one table: one UPDATE, no transaction around it (as Django)
        length(tables) == 1 ? mark_for_rollback_on_error(() -> update_columns!(tables[1], data, only, T)) :
            atomic(() -> foreach(M -> update_columns!(M, data, only, T), tables); savepoint = false)
    else
        if length(chain_) == 1
            mark_for_rollback_on_error(() -> save_table!(chain_[1], data, true, fresh))
        else
            # a new object: its parent row is inserted first, then each child table's row straight after (an
            # INSERT, not an UPDATE that finds nothing, as Django). With a key and force_insert, as Django's
            # _save_parents: a parent's table is INSERTed when force_insert names it or a table above was inserted,
            # else UPDATEd (and INSERTed if no row); the model's own table is INSERTed.
            atomic(savepoint = false) do
                inserted = false
                for M in chain_
                    own = M === chain_[end]
                    force = created ? fresh || M !== chain_[1] :
                            own ? fresh || inserted : inserted || (fresh && forced_table(M, force_insert))
                    ins = save_table!(M, data, M === chain_[1], force)
                    inserted = inserted || ins === true
                end
            end
        end
    end
    exprs
end

# save!'s last steps: the values the database computed read back, post_save and post_write
Base.@nospecializeinfer function saved!(@nospecialize(obj::Model), exprs, only::Union{Nothing,Set{Symbol}}, created::Bool)
    T = typeof(obj)
    refresh_computed!(obj, exprs)
    has_receivers(post_save, T) && send(post_save, T; instance = obj, created = created, update_fields = only, raw = SAVE_RAW[], database = current_alias())
    has_receivers(post_write, T) && send(post_write, T; action = created ? :insert : :update, via = :save, ids = Any[obj.pk],
                                         fields = only === nothing ? nothing : collect(only), instances = [obj])
    obj
end

"""
Read back the values the database computed: generated fields, db_default fields just filled in, and
`exprs`, the fields a save wrote as expressions (`F(:views) + 1`).
"""
Base.@nospecializeinfer function refresh_computed!(@nospecialize(obj::Model), exprs = Field[])
    T = typeof(obj)
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    fs = Field[f for f in all_fields(T) if f.generated !== nothing || get(data, attname(f), nothing) === DB_DEFAULT]
    foreach(f -> any(g -> g === f, fs) || push!(fs, f), exprs)
    isempty(fs) && return obj
    for tbl in unique(modelmeta(f.model).table for f in fs)
        mine = [f for f in fs if modelmeta(f.model).table == tbl]
        w = row_where(mine[1].model, data[:id])
        w === nothing && continue
        row = execute("SELECT " * join([qname(column(f)) for f in mine], ", ") * " FROM $(qname(tbl)) WHERE $(w[1])", w[2])
        isempty(row) && continue
        for f in mine
            data[attname(f)] = from_db(f, row[1][Symbol(column(f))])
        end
    end
    obj
end

# --- expressions as field values: obj.views = F(:views) + 1; save!(obj) (#214) ---

"""
The placeholders and parameters for writing `fields` of a row of `M`: `?` and the value, or, for an
expression (`F(:views) + 1`, `Lower(Value("X"))`), its SQL and parameters, as Django compiles one
into the UPDATE or INSERT. Refused, as in Django: aggregates, references through a join, and a
column reference in an INSERT.
"""
Base.@nospecializeinfer function write_values(@nospecialize(M::Type), fields, data, insert::Bool)
    phs, vals = String[], Any[]
    for f in fields
        v = data[attname(f)]
        if v isa Expression
            contains_aggregate(v) && throw(ArgumentError("Aggregate functions are not allowed in this query ($(f.name) = $(repr(v)))"))
            contains_window(v) && throw(ArgumentError("Window expressions are not allowed in this query ($(f.name)=$(repr(v)))."))
            insert && refs_columns(v) && throw(ArgumentError(
                "$(nameof(M)).$(f.name) = $(repr(v)): F() expressions can only be used to update, not to insert"))
            c = SQLCompiler(M)
            sql, ps = compile_expr(c, v)
            isempty(c.joins) || throw(ArgumentError("Joined field references are not permitted in this query ($(f.name) = $(repr(v)))"))
            push!(phs, "($sql)"); append!(vals, ps)
        else
            push!(phs, extension_kind(f.kind) ? kind_placeholder(Val(f.kind), f, v) : "?"); push!(vals, to_db_save(f, v))
        end
    end
    phs, vals
end
"A geometry value's placeholder (JuangoGIS: in another SRID, transformed to the column's, as Django's)."
function geometry_placeholder end
"An INSERT's `?` placeholders, in order, replaced by `phs` (expressions' SQL, or `?`)."
function fill_placeholders(sql::AbstractString, phs::Vector{String})
    all(==("?"), phs) && return String(sql)
    i = 0
    replace(sql, "?" => _ -> (i += 1; i <= length(phs) ? phs[i] : "?"))
end
"""
The WHERE clause and parameters for an object's row of `M`'s table: by id, or by the parts of a natural or
composite key. `nothing` while the key isn't known (a key part left to an expression db_default).
"""
Base.@nospecializeinfer function row_where(@nospecialize(M::Type), id)
    is_composite(M) || return (qname("id") * " = ?", Any[id])
    parts = pk_parts(id)
    any(p -> p === nothing || p === DB_DEFAULT, parts) && return nothing
    (join([qname(column(f)) * " = ?" for f in pk_fields(M)], " AND "), parts)
end

"UPDATE some columns of one table's row for `save!(...; update_fields)`; the row must exist."
Base.@nospecializeinfer function update_columns!(@nospecialize(M::Type), data, only::Set{Symbol}, @nospecialize(O::Type) = M)
    keyparts = is_composite(M) ? pk_fields(M) : Field[]          # (the row is found by a composite key's parts: not SET)
    fields = [f for f in modelmeta(M).fields if attname(f) in only && haskey(data, attname(f)) &&     # (not deferred)
                                               f.generated === nothing && data[attname(f)] !== DB_DEFAULT &&
                                               !any(g -> g === f, keyparts)]
    isempty(fields) && return
    phs, vals = write_values(M, fields, data, false)
    sets = join(["$(qname(column(f))) = $ph" for (f, ph) in zip(fields, phs)], ", ")
    if is_composite(M)
        cond = join([qname(column(f)) * " = ?" for f in pk_fields(M)], " AND ")
        n = execute_changes("UPDATE $(qname(modelmeta(M).table)) SET $sets WHERE $cond", vcat(vals, pk_parts(data[:id])))
    else
        n = execute_changes("UPDATE $(qname(modelmeta(M).table)) SET $sets WHERE $(qname("id")) = ?", vcat(vals, data[:id]))
    end
    # (Django's NotUpdated and messages)
    n == 0 && throw(ObjectNotUpdated(O, FORCED_UPDATE[] ? "Forced update did not affect any rows." : "Save with update_fields did not affect any rows."))
    nothing
end

"Write the columns of one table (`M`'s own fields) for an object's data; true if it INSERTed the row."
Base.@nospecializeinfer function save_table!(@nospecialize(M::Type), data, root::Bool, fresh::Bool = false)
    meta = modelmeta(M)
    fill_julia_defaults!(M, data)
    # a key part left to a plain db_default ("en"): that's its value, so the object knows its key (Django reads
    # it back with RETURNING); an expression db_default stays the database's
    if is_composite(M) && data[:id] === nothing
        for f in pk_fields(M)
            get(data, attname(f), nothing) === DB_DEFAULT && !(f.db_default isa Expression) && (data[attname(f)] = f.db_default)
        end
    end
    # deferred fields keep their stored values; generated and not-yet-filled db_default ones are the database's
    fields = [f for f in meta.fields if haskey(data, attname(f)) && f.generated === nothing && data[attname(f)] !== DB_DEFAULT]
    cols = [qname(column(f)) for f in fields]
    tbl = qname(meta.table)
    # an UPDATE (Django's blind overwrite, save!(M(id = 1))) sets a db_default field left unset to its db_default
    dbd = [f for f in meta.fields if f.generated === nothing && get(data, attname(f), nothing) === DB_DEFAULT]
    function upd()
        ufs = vcat(fields, dbd)
        is_composite(M) && (ufs = [f for f in ufs if !any(g -> g === f, pk_fields(M))])   # (the key is the WHERE)
        d = isempty(dbd) ? data : merge(data, Dict{Symbol,Any}(attname(f) => f.db_default for f in dbd))
        w = write_values(M, ufs, d, false)
        (join(["$(qname(column(f))) = $ph" for (f, ph) in zip(ufs, w[1])], ", "), w[2])
    end
    ins() = write_values(M, fields, data, true)
    af = is_composite(M) ? auto_pk_field(M) : nothing
    if af !== nothing && get(data, attname(af), nothing) === nothing
        # AutoField(primary_key = true) not given (#277): the database numbers the row
        ifs = [f for f in fields if f !== af]
        phs, vals = write_values(M, ifs, data, true)
        newid = execute_insert(fill_placeholders(insert_sql(backend(), tbl, [qname(column(f)) for f in ifs]; returning = column(af)), phs), vals)
        newid = from_db(af, newid)          # (through a custom field's from_db_value, as Django's returning fields: #494)
        data[attname(af)] = newid
        data[:id] = newid
        return true
    end
    if is_composite(M)
        # Like a changed primary key elsewhere: saving under a new key writes a new row.
        key = composite_pk(M, data)
        key === nothing && throw(ArgumentError("$(nameof(M)): every part of the composite primary key needs a value"))
        if data[:id] !== nothing && !fresh    # loaded or saved before: UPDATE, else (no such row) INSERT; create() INSERTs
            cond = join([qname(column(f)) * " = ?" for f in pk_fields(M)], " AND ")
            sets, vals = upd()
            n = isempty(sets) ? length(execute("SELECT 1 FROM $tbl WHERE $cond", pk_parts(key))) :   # (nothing but the key)
                execute_changes("UPDATE $tbl SET $sets WHERE $cond", vcat(vals, pk_parts(key)))
            n > 0 && (data[:id] = key; return false)
        end
        phs, vals = ins()
        execute_changes(fill_placeholders(insert_sql(backend(), tbl, cols), phs) |> s -> replace(s, r" RETURNING .*$" => ""), vals)
        data[:id] = composite_pk(M, data)
        af === nothing || sync_sequence(backend(), meta.table, column(af))      # (a key given by hand: the sequence moves past it)
        return true
    end
    if fresh
        phs, vals = ins()
        execute(fill_placeholders(insert_sql(backend(), tbl, vcat(qname("id"), cols)), vcat("?", phs)) |> s -> replace(s, r" RETURNING .*$" => ""),
                vcat(data[:id], vals))
        root && pk_kind(M) !== :uuid && sync_sequence(backend(), meta.table)        # (an id given by hand: as below)
        return true
    end
    if data[:id] !== nothing
        there() = length(execute("SELECT 1 FROM $tbl WHERE $(qname("id")) = ?", [data[:id]]))
        n = if isempty(cols) && isempty(dbd)
            there()
        elseif SELECT_ON_SAVE[]
            # Meta(select_on_save = true), as Django's: SELECT, then UPDATE a row that's there; an UPDATE that says it
            # changed nothing (as MySQL's, for unchanged values) is believed only when the row is gone
            if there() == 0
                0
            else
                sets, vals = upd()
                changed = execute_changes("UPDATE $tbl SET $sets WHERE $(qname("id")) = ?", vcat(vals, data[:id]))
                changed > 0 || there() > 0 ? 1 : 0
            end
        else
            sets, vals = upd()
            execute_changes("UPDATE $tbl SET $sets WHERE $(qname("id")) = ?", vcat(vals, data[:id]))
        end
        n > 0 && return false
        phs, vals = ins()
        execute_insert(fill_placeholders(insert_sql(backend(), tbl, vcat(qname("id"), cols)), vcat("?", phs)), vcat(data[:id], vals))
        root && sync_sequence(backend(), meta.table)
        return true
    end
    root || error("internal: child table saved before its parent")
    phs, vals = ins()
    data[:id] = execute_insert(fill_placeholders(insert_sql(backend(), tbl, cols), phs), vals)
    true
end

"""
    delete!(obj; db = nothing, keep_parents = false)

Delete the object (and cascade to related objects). `keep_parents = true` deletes only a multi-table child's own
row, keeping its parents' rows and what refers to them (Django's `delete(keep_parents=True)`).
"""
Base.@nospecializeinfer function Base.delete!(@nospecialize(obj::Model); db = nothing, keep_parents::Bool = false)
    T = typeof(obj)
    id = set_pk(obj)
    # (as Django's ValueError; a composite key needs all its parts)
    id === nothing && throw(ArgumentError("$(nameof(T)) object can't be deleted because its $(multi_pk(T) ? "pk" : "id") attribute is set to None."))
    # nothing to cascade to: one DELETE, no transaction (Django's fast delete)
    r = with_delete_counts() do
        with_db(() -> fast_deletable(T) ? delete_ids!(T, [id]) :
                      Base.ScopedValues.with(() -> atomic(() -> delete_rows!(T, [id]; keep_parents); savepoint = false), DELETE_ORIGIN => obj),
                write_db(obj, db))
    end
    (getfield(obj, :_data)::Dict{Symbol,Any})[:id] = nothing
    r                                         # (as Django's: the rows deleted, cascades included, and per model)
end

"""
    refresh!(obj; fields = nothing, db = nothing, from_queryset = nothing)

Reload field values from the database: the object's own (where it was loaded from or saved to), or `db`'s, which
it then belongs to (Django's `refresh_from_db(using=...)`). Fields left deferred (`only`/`defer`) stay deferred;
`fields` reloads just those (a reverse or many-to-many relation's name forgets its cached rows).

`from_queryset` reloads through that queryset (Django's `refresh_from_db(from_queryset=...)`): under
`select_for_update` to lock the row, with `select_related` to load related objects in the same query, or with
`only` to leave fields as they are. `fields` and `db` override the queryset's `only` and database.
"""
Base.@nospecializeinfer function refresh!(@nospecialize(obj::Model); fields = nothing, db = nothing, @nospecialize(from_queryset = nothing))
    T = typeof(obj)
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    cache = (getfield(obj, :_cache)::Dict{Symbol,Any})
    if from_queryset === nothing
        qs = base_objects(T)
        db = something(db, Some(instance_db(obj)))
    else
        from_queryset isa QuerySet || throw(ArgumentError("refresh!: from_queryset must be a QuerySet"))
        qs = from_queryset
        db === nothing || (qs = using_db(qs, db))        # (db overrides the queryset's own, as Django's using)
        db = db !== nothing ? db : from_queryset.db !== nothing ? from_queryset.db : instance_db(obj)
    end
    qs = filter(qs; id = obj.id)
    if fields !== nothing                     # only these fields (Django's refresh_from_db(fields=...))
        names = Symbol.(collect(fields))
        any(n -> occursin("__", string(n)), names) &&
            throw(ArgumentError("Found \"__\" in fields argument. Relations and transforms are not allowed in fields."))
        # a relation that isn't a column (reverse keys, many-to-many, a reverse one-to-one): its cached rows go
        rels = [n for n in names if findfield(modelmeta(T), n) === nothing]
        foreach(n -> forget_prefetched!(obj, n), rels)
        names = setdiff(names, rels)
        isempty(names) && return obj
        fs = [getfield_meta(T, n) for n in names]
        # (a field with a descriptor is set through it from a copy's get, as Django's, #595: the copy is read whole)
        described = ANY_DESCRIPTORS[] && any(f -> descriptor_for(T, attname(f)) !== nothing, fs)
        if from_queryset === nothing && !described      # (a plain SELECT of the columns)
            atts = [attname(f) for f in fs]
            row = with_db(() -> only(values(qs, String.(atts)...)), db)
            for (n, a) in zip(names, atts)
                data[a] = row[a]
                delete!(cache, n)             # a related object loaded through this field
            end
        else
            fresh = with_db(() -> get(only(qs, names[1], names[2:end]...)), db)
            fdata = getfield(fresh, :_data)::Dict{Symbol,Any}
            for f in fs
                haskey(fdata, attname(f)) || continue
                d = described ? descriptor_for(T, attname(f)) : nothing
                d === nothing ? (data[attname(f)] = fdata[attname(f)]) : descriptor_set!(d, obj, descriptor_get(d, fresh))
            end
            copy_related_cache!(T, cache, getfield(fresh, :_cache)::Dict{Symbol,Any}, names)
        end
        return obj
    end
    # fields left deferred stay so (Django reloads only the loaded ones)
    deferred = Set(deferred_fields(obj))
    if !isempty(deferred)
        keep = Symbol[f.name for f in all_fields(T) if !(attname(f) in deferred)]
        isempty(keep) || (qs = only(qs, keep[1], keep[2:end]...))
    end
    fresh = with_db(() -> get(qs), db)
    fdata = getfield(fresh, :_data)::Dict{Symbol,Any}
    fcache = getfield(fresh, :_cache)::Dict{Symbol,Any}
    descs = ANY_DESCRIPTORS[] ? descriptor_table(T) : NO_DESCRIPTORS.descs
    if isempty(descs)
        merge!(data, fdata)
    else                                             # (a field's descriptor: setattr(obj, a, getattr(fresh, a)), #595)
        for (k, v) in fdata
            d = get(descs, k, nothing)
            d === nothing ? (data[k] = v) : descriptor_set!(d, obj, descriptor_get(d, fresh))
        end
    end
    mode = get(cache, :__fetch_mode, nothing)        # (the object's own fetch mode stays, as Django's _state)
    extra = get(cache, :__extra, nothing)            # (and its instance_cache: Django's other attributes, #595)
    empty!(cache)
    mode === nothing || (cache[:__fetch_mode] = mode)
    extra === nothing || (cache[:__extra] = extra)
    copy_related_cache!(T, cache, fcache)
    set_instance_db!(obj, db)
    obj
end
"Related objects the reloaded copy holds (a `select_related` of `refresh!`'s `from_queryset`): the object takes them."
Base.@nospecializeinfer function copy_related_cache!(@nospecialize(T::Type), cache::Dict{Symbol,Any}, fcache::Dict{Symbol,Any}, only_names = nothing)
    for f in all_fields(T)
        only_names === nothing || f.name in only_names || continue
        if haskey(fcache, f.name) && f.kind in (:fk, :fobj)
            cache[f.name] = fcache[f.name]
        else
            only_names === nothing || delete!(cache, f.name)
        end
    end
    nothing
end

"""
    create(T; kw...)

Create and save a new object, with an INSERT (`save!(...; force_insert = true)`, as Django's): with a primary key
given that's already taken, an `IntegrityError`, not an overwritten row (#276).
"""
Base.@nospecializeinfer create(@nospecialize(T::Type{<:Model}); kw...) = save!(T(; kw...); force_insert = true)

"""
What get_or_create/update_or_create create an object with, as Django's `_extract_model_params`: the
lookups that aren't lookups through a relation or a transform (`name__exact` is left out; spell it
in `defaults`), then `defaults`, a callable default called. Names that aren't fields, attnames, `pk`
or a `tattr!` setter are refused, all of them in one message.
"""
Base.@nospecializeinfer function create_params(@nospecialize(T::Type{<:Model}), kw, defaults)
    ps = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(kw) if !occursin("__", string(k)))
    for (k, v) in pairs_of(defaults)
        ps[Symbol(k)] = v isa Base.Callable && !(v isa Type) ? v() : v
    end
    bad = String[]
    for k in keys(ps)
        k in (:pk, :id) && continue
        any(f -> f.name === k || attname(f) === k, all_fields(T)) && continue
        any(g -> g.name === k, generic_fks(T)) && continue            # content_object = obj
        which(tattr!, Tuple{concrete_model(T),Val{k},Any}).sig !== Tuple{typeof(tattr!),Any,Val,Any} && continue
        push!(bad, "'$k'")
    end
    isempty(bad) || throw(LookupError("Invalid field name(s) for model $(nameof(T)): $(join(sort(bad), ", "))."))
    ps
end

"""
Create under a savepoint; if that breaks a unique constraint because another request created the row
meanwhile, return that row instead (Django's get_or_create race handling). Any other IntegrityError,
or one with no row to find, is rethrown.
"""
function create_or_find(make, find)
    try
        (atomic(make), true)
    catch err
        err isa IntegrityError || rethrow()
        o = try find() catch; nothing end
        o === nothing && rethrow()
        (o, false)
    end
end

"`(obj, created::Bool)` — fetch by lookups or create with lookups + `defaults`."
# (both look on the write database, as Django's: a router's read database may not have the row yet)
Base.@nospecializeinfer function get_or_create(@nospecialize(T::Type{<:Model}); kw...)
    with_db(() -> get_or_create_here(T; kw...), routed_db(T, true))
end
Base.@nospecializeinfer function get_or_create_here(@nospecialize(T::Type{<:Model}); defaults = Dict{Symbol,Any}(), kw...)
    atomic() do
        o = first(filter(objects(T); kw...))
        o === nothing || return (o, false)
        ps = create_params(T, kw, defaults)
        create_or_find(() -> create(T; ps...), () -> first(filter(objects(T); kw...)))
    end
end

"`select_for_update` of the query's own table (on PostgreSQL `of = self`: it can't lock the nullable side of an outer join)."
lock_own_rows(@nospecialize(qs)) = backend() isa PostgresBackend ? select_for_update(qs; of = ("self",)) : select_for_update(qs)

"`(obj, created::Bool)` — update the object matching lookups with `defaults`, or create it."
Base.@nospecializeinfer function update_or_create(@nospecialize(T::Type{<:Model}); kw...)
    with_db(() -> update_or_create_here(T; kw...), routed_db(T, true))
end
Base.@nospecializeinfer function update_or_create_here(@nospecialize(T::Type{<:Model}); defaults = Dict{Symbol,Any}(), create_defaults = nothing, kw...)
    atomic() do
        # (the row locked while it's updated, as Django's: two at once don't lose one's changes, #333)
        # (of its own table only: PostgreSQL can't lock the nullable side of an outer join a lookup makes)
        o = first(lock_own_rows(filter(objects(T); kw...)))
        # create_defaults (Django 5.0): what a new object gets instead of defaults
        if o === nothing
            ps = create_params(T, kw, something(create_defaults, defaults))
            return create_or_find(() -> create(T; ps...), () -> first(filter(objects(T); kw...)))
        end
        for (k, v) in create_params(T, (;), defaults)
            setproperty!(o, k, v)
        end
        (save!(o), false)
    end
end

# --- validation --------------------------------------------------------------------------

const SLUG_RE = r"^[-a-zA-Z0-9_]+$"
const UNICODE_SLUG_RE = r"^[-\p{L}\p{N}_]+$"

# eight groups of up to four hex digits (the last two may be a dotted IPv4 address), or fewer with one "::"
function ipv6_shape(t)
    gs = split(t, ':')
    v4 = occursin('.', gs[end])
    all(g -> isempty(g) || (length(g) <= 4 && all(isxdigit, g)), v4 ? gs[1:end-1] : gs) || return false
    n = count(!isempty, v4 ? gs[1:end-1] : gs) + (v4 ? 2 : 0)
    occursin("::", t) ? count("::", t) == 1 && n <= 7 : n == 8
end
"""
    clean_ip(s, protocol = "both", unpack_ipv4 = false) -> String or (error,)

An IP address in its normal form (`2001:DB8::0:1` → `2001:db8::1`), or a one-element tuple
holding Django's error message.
"""
function clean_ip(s::AbstractString, protocol = "both", unpack_ipv4 = false)
    p = lowercase(string(protocol))
    msg = p == "ipv4" ? gettext("Enter a valid IPv4 address.") : p == "ipv6" ? gettext("Enter a valid IPv6 address.") :
          gettext("Enter a valid IPv4 or IPv6 address.")
    t = strip(s)
    # IPv4 must be a full dotted quad (the parser also takes the BSD shorthand "1.2.3")
    occursin(':', t) || occursin(r"^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$", t) || return (msg,)
    # text with a colon that isn't an IPv6 address gets Django's own message
    bad6 = occursin(':', t) && p != "ipv4" ? (gettext("This is not a valid IPv6 address."),) : (msg,)
    occursin(':', t) && !ipv6_shape(t) && return bad6
    ip = try
        parse(Sockets.IPAddr, t)
    catch
        return bad6
    end
    ip isa Sockets.IPv4 && p == "ipv6" && return (msg,)
    ip isa Sockets.IPv6 && p == "ipv4" && return (msg,)
    if ip isa Sockets.IPv6 && unpack_ipv4 && (ip.host >> 32) == 0xffff
        ip = Sockets.IPv4(UInt32(ip.host & 0xffffffff))
    end
    string(ip)
end

"The value an `auto_now` field gets: the timestamp, or its date or time in the current time zone."
function auto_now_value(f::Field, ts)
    f.kind in (:date, :time) || return ts
    local_ = ts isa TimeZones.ZonedDateTime ? make_naive(ts) : ts
    f.kind === :date ? Date(local_) : Dates.Time(local_)
end

"The `step` of a number input for a decimal with `places` digits after the point (\"0.01\")."
# (written as Python writes Decimal(1).scaleb(-places), as Django's: 0.01, then 1e-7 from seven places)
decimal_step(places) = places === nothing ? "any" : places == 0 ? "1" : places <= 6 ? "0." * "0"^(places - 1) * "1" : "1e-$places"

"""
An array's items checked as its base field checks a value (Django's ArrayField.validate / run_validators):
"Item 2 in the array did not validate: ...", a missing item where the base field isn't nullable, and nested
arrays of different lengths. A form's array (SimpleArrayField) also has a fewest number of items.
"""
function array_item_errors(f::Field, v)
    errs = String[]
    mn = f.form === nothing ? nothing : get(f.form, :array_min_length, nothing)
    if mn !== nothing && length(v) < mn
        push!(errs, field_message(f, "min_length", ngettext("List contains %(show_value)d item, it should contain no fewer than %(limit_value)d.",
                                                            "List contains %(show_value)d items, it should contain no fewer than %(limit_value)d.", length(v)),
                                  Dict("limit_value" => mn, "show_value" => length(v), "value" => v)))
    end
    base = array_base(f)
    base === nothing && return errs
    if base.kind === :array && length(unique(length(x) for x in v if x isa Union{AbstractVector,Tuple})) > 1
        push!(errs, field_message(f, "nested_array_mismatch", gettext("Nested arrays must have the same length.")))
    end
    for (i, x) in enumerate(v)
        item = if x === nothing
            base.null || base.kind === :array ? String[] : [field_message(base, "null", gettext("This field cannot be null."))]
        else
            validate_field(base, x)
        end
        for m in item
            push!(errs, field_message(f, "item_invalid", gettext("Item %(nth)s in the array did not validate:"), Dict("nth" => i)) * " " * m)
        end
    end
    errs
end

"""
Run per-field validation on a cleaned (typed) value; returns a vector of messages.
Validators are functions `v -> true/nothing` (ok) or an error message `String` / `false`.
"""
function validate_field(f::Field, v)
    errs = AbstractString[]                 # (coded messages: a form keeps their codes, #234)
    isempty_val = v === nothing || (v isa AbstractString && isempty(v)) ||
                  (f.kind in (:hstore, :array) && v isa Union{AbstractDict,AbstractVector} && isempty(v))    # (Django's empty values: {} and [])
    if isempty_val
        (!f.blank && f.kind !== :bool) && push!(errs, field_message(f, "required", gettext("This field is required.")))
        # a BooleanField that isn't nullable must be true or false
        f.kind === :bool && v === nothing && !f.null && push!(errs, field_message(f, "null", gettext("This field cannot be null.")))
        return errs
    end
    if f.kind === :json && (p = json_nonfinite_path(v)) !== nothing
        push!(errs, field_message(f, "invalid", gettext("JSON can't hold NaN or infinity (at %(path)s)."), Dict("path" => p)))
    elseif f.kind === :json && json_encoder(f) !== nothing && !(try json_text(f, v); true catch; false end)
        push!(errs, field_message(f, "invalid", gettext("Value must be valid JSON.")))      # (the encoder refused it, as Django's)
    end
    if f.kind === :ipaddress
        r = clean_ip(string(v), f.related.protocol, f.related.unpack_ipv4)
        r isa Tuple && return [field_message(f, "invalid", r[1], Dict("value" => v))]
    end
    if f.kind === :binary && f.max_length !== nothing && v isa AbstractVector{UInt8} && length(v) > f.max_length
        push!(errs, field_message(f, "max_length", gettext("Ensure this value has at most %(max)d bytes (it has %(len)d)."),
                                  Dict("max" => f.max_length, "len" => length(v), "limit_value" => f.max_length, "show_value" => length(v), "value" => v)))
    end
    if f.kind === :array && v isa AbstractVector && array_size(f) !== nothing && length(v) > array_size(f)     # (Django's ArrayMaxLengthValidator)
        push!(errs, field_message(f, "max_length", ngettext("List contains %(show_value)d item, it should contain no more than %(limit_value)d.",
                                                            "List contains %(show_value)d items, it should contain no more than %(limit_value)d.", length(v)),
                                  Dict("limit_value" => array_size(f), "show_value" => length(v), "value" => v)))
    end
    if f.kind === :array && v isa Union{AbstractVector,Tuple}
        append!(errs, array_item_errors(f, v))
    end
    if f.kind === :hstore && v isa AbstractDict           # (Django's HStoreField.validate)
        for (k, x) in v
            x === nothing || x isa AbstractString ||
                push!(errs, field_message(f, "not_a_string", gettext("The value of “%(key)s” is not a string or null."), Dict("key" => string(k))))
        end
    end
    if f.max_length !== nothing && v isa AbstractString && f.kind !== :ipaddress && length(v) > f.max_length
        push!(errs, field_message(f, "max_length", gettext("Ensure this value has at most %(max)d characters (it has %(len)d)."),
                                  Dict("max" => f.max_length, "len" => length(v), "limit_value" => f.max_length, "show_value" => length(v), "value" => v)))
    end
    f.kind === :email && validation_error(EmailValidator(), string(v)) !== nothing &&
        push!(errs, field_message(f, "invalid", gettext("Enter a valid email address."), Dict("value" => v)))
    if f.kind === :slug
        uni = f.related isa NamedTuple && get(f.related, :allow_unicode, false)
        occursin(uni ? UNICODE_SLUG_RE : SLUG_RE, string(v)) ||
            push!(errs, field_message(f, "invalid", uni ? gettext("Enter a valid “slug” consisting of Unicode letters, numbers, underscores, or hyphens.") :
                                                         gettext("Enter a valid “slug” consisting of letters, numbers, underscores or hyphens."), Dict("value" => v)))
    end
    f.kind === :url && validation_error(URLValidator(), string(v)) !== nothing && push!(errs, field_message(f, "invalid", gettext("Enter a valid URL."), Dict("value" => v)))
    if f.kind === :decimal
        r = validation_error(DecimalValidator(f.max_digits, f.decimal_places), v)
        r === nothing || push!(errs, field_message(f, r[1], r[2], validator_params(DecimalValidator(f.max_digits, f.decimal_places), v)))
    end
    if f.kind in INT_KINDS && v isa Integer
        lo, hi = INT_RANGES[f.kind]
        v < lo && push!(errs, field_message(f, "min_value", gettext("Ensure this value is greater than or equal to %(limit_value)s."), Dict("limit_value" => lo)))
        v > hi && push!(errs, field_message(f, "max_value", gettext("Ensure this value is less than or equal to %(limit_value)s."), Dict("limit_value" => hi)))
    end
    cs = f.kind === :typedchoice ? nothing : field_choices(f)    # (a typed choice was checked before it was coerced)
    if cs !== nothing && !any(c -> value_eq(c.first, v) || string(c.first) == string(v), cs)
        push!(errs, field_message(f, "invalid_choice", gettext("Select a valid choice. %(value)s is not one of the available choices."), Dict("value" => v)))
    end
    append!(errs, validator_errors(f, v))
    errs
end

"""
    ValidationError(msg; code = nothing, params = nothing)
    ValidationError([msg, ...])
    ValidationError(Dict(:field => ["msg", ...], ...))

Raised by validation hooks such as a model's `Juango.clean` (and accepted from form `clean`
functions). A message on its own belongs to the whole object (`:__all__`); a Dict names fields.
From a validator, `code` lets a field's `error_messages` replace the message, and `params` fill
in its `%(name)s` placeholders. Each message keeps its template, code and params (`e.details`, Django's
`error_list`/`error_dict`), nested ones too: a field's `error_messages` replace them by code, and two errors
are equal when those are, in any order.
"""
struct ValidationError <: Exception
    errors::Dict{Symbol,Vector{String}}
    code::Union{Nothing,String}       # for one message: a field's error_messages can replace it by this code
    details::Dict{Symbol,Vector{Any}} # field => ErrorDetail per message (template, code, params), as Django's error_list
end
"One message of a ValidationError as Django keeps it: the template, its code and its params."
struct ErrorDetail
    message::String
    code::Union{Nothing,String}
    params::Any
end
detail_key(d::ErrorDetail) = (d.message, something(d.code, ""), params_key(d.params))
Base.:(==)(a::ErrorDetail, b::ErrorDetail) = detail_key(a) == detail_key(b)
Base.hash(d::ErrorDetail, h::UInt) = hash(detail_key(d), hash(:ErrorDetail, h))
error_text(d::ErrorDetail) = d.params === nothing ? d.message : interpolate(d.message, d.params)
function ValidationError(errors::Dict{Symbol,Vector{String}}, code = nothing)
    c = code === nothing ? nothing : string(code)
    ValidationError(errors, c, Dict{Symbol,Vector{Any}}(k => Any[ErrorDetail(m, c, nothing) for m in v] for (k, v) in errors))
end
"A ValidationError made of details: field => ErrorDetails."
function error_from_details(details::Dict{Symbol,Vector{Any}}; code = nothing)
    # (one message: the error has its code, as Django's ValidationError(message, code))
    code === nothing && sum(length, values(details); init = 0) == 1 && (code = only(d for v in values(details) for d in v).code)
    ValidationError(Dict{Symbol,Vector{String}}(k => String[error_text(d) for d in v] for (k, v) in details), code, details)
end
function ValidationError(msg::AbstractString; code = nothing, params = nothing)
    c = code === nothing ? nothing : string(code)
    error_from_details(Dict{Symbol,Vector{Any}}(:__all__ => Any[ErrorDetail(String(msg), c, params)]); code = c)
end
"A ValidationError's messages as details, all of its fields' together (Django's error_list of an error_dict)."
error_details(e::ValidationError) = Any[d for k in sort!(collect(keys(e.details))) for d in validation_details(e)[k]]
"The details of `e`, kept in step with its messages (a message added to `e.errors` afterwards has no template of its own)."
function validation_details(e::ValidationError)
    ds, es = getfield(e, :details), getfield(e, :errors)
    Dict{Symbol,Vector{Any}}(k => (haskey(ds, k) && String[error_text(d) for d in ds[k]] == v ? ds[k] : Any[ErrorDetail(m, getfield(e, :code), nothing) for m in v])
                             for (k, v) in es)
end
# (a dict in the list adds its messages, as Django's)
# (a coded message, as a field's error_messages and validators give them, keeps its code and params: #580)
item_details(m) = m isa ValidationError ? error_details(m) : m isa AbstractDict ? error_details(ValidationError(m)) :
    m isa CodedMessage ? Any[m.params === nothing ? ErrorDetail(m.text, m.code, nothing) : ErrorDetail(m.template, m.code, m.params)] :
    Any[ErrorDetail(string(m), nothing, nothing)]
ValidationError(msgs::AbstractVector) = error_from_details(Dict{Symbol,Vector{Any}}(:__all__ => Any[d for m in msgs for d in item_details(m)]))
# (a field's messages: a string, a ValidationError, or a list of them, as Django's)
field_details(v) = v isa AbstractString || v isa ValidationError ? item_details(v) : Any[d for x in v for d in item_details(x)]
# (an error of an error: the same messages, as Django's ValidationError(error))
ValidationError(e::ValidationError) = error_from_details(validation_details(e); code = getfield(e, :code))
ValidationError(d::AbstractDict) = error_from_details(Dict{Symbol,Vector{Any}}(Symbol(k) => field_details(v) for (k, v) in d))
"One message of `e` as a ValidationError of its own: its template, code and params."
detail_error(d::ErrorDetail) = ValidationError(d.message; code = d.code, params = d.params)
"Django's `error_list`: each message as a ValidationError of its own (with its code and params), every field's together."
validation_error_list(e::ValidationError) = ValidationError[detail_error(d) for d in error_details(e)]
"Django's `error_dict`: field => its messages as ValidationErrors; `nothing` for an error that is only a list (`:__all__`)."
validation_error_dict(e::ValidationError) = all(==(:__all__), keys(getfield(e, :errors))) ? nothing :
    Dict{Symbol,Vector{ValidationError}}(k => ValidationError[detail_error(d) for d in v] for (k, v) in validation_details(e))
"The one message's detail (Django's `message`/`params` are an error of one message's)."
function single_detail(e::ValidationError)
    ds = error_details(e)
    length(ds) == 1 || throw(ArgumentError("this ValidationError has $(length(ds)) messages: use error_list or error_dict"))
    ds[1]
end
# e.messages: all the messages, as Django's ValidationError.messages; error_list, error_dict, message_dict, and the one
# message's message (its template) and params, as Django's (#580)
Base.getproperty(e::ValidationError, s::Symbol) =
    s === :messages ? String[m for k in sort!(collect(keys(getfield(e, :errors)))) for m in getfield(e, :errors)[k]] :
    s === :details ? validation_details(e) : s === :error_list ? validation_error_list(e) : s === :error_dict ? validation_error_dict(e) :
    s === :message_dict ? getfield(e, :errors) : s === :message ? single_detail(e).message : s === :params ? single_detail(e).params : getfield(e, s)
Base.propertynames(::ValidationError) = (:errors, :code, :messages, :details, :error_list, :error_dict, :message_dict, :message, :params)
# (equal when each field's messages are, with their templates, codes and params, in any order, as Django's)
params_key(p) = p === nothing ? "" : p isa AbstractDict ? repr(sort!([string(k) => v for (k, v) in p]; by = first)) : repr(p)
validation_key(e::ValidationError) =
    sort!([k => sort!([detail_key(d) for d in v]) for (k, v) in validation_details(e) if !isempty(v)]; by = first)
Base.:(==)(a::ValidationError, b::ValidationError) = validation_key(a) == validation_key(b)
Base.hash(e::ValidationError, h::UInt) = hash(validation_key(e), hash(:ValidationError, h))
Base.showerror(io::IO, e::ValidationError) =
    print(io, "ValidationError: ", join([k === :__all__ ? join(v, " ") : "$k: " * join(v, " ") for (k, v) in e.errors], "; "))

"""
    clean_value(field, value) -> value

A value for one field, converted and validated as Django's `Field.clean(value, instance)`: text
that is a number for a numeric field becomes the number, then the field's checks (required,
choices, range, length, validators) run. Throws `ValidationError` with the field's messages.

    clean_value(IntegerField(), "2")     # 2
    clean_value(IntegerField(), "a")     # ValidationError
"""
tryparse_date(m) = (y = parse(Int, m[1]); mo = parse(Int, m[2]); d = parse(Int, m[3]);
                    1 <= mo <= 12 && 1 <= d <= daysinmonth(y, mo) ? Date(y, mo, d) : nothing)
function clean_value(f::Field, v)
    x = v
    if v isa AbstractString && !isempty(v)
        t = strip(v)
        # Django's messages, by the field's type (Field.to_python's)
        bad(msg, code = "invalid") = throw(ValidationError(Dict(something(f.name === :_ ? nothing : f.name, :value) =>
                                           [field_message(f, code, gettext(msg), Dict("value" => v))])))
        if f.kind in INT_KINDS || f.kind in (:auto, :bigauto, :smallauto)
            x = something(tryparse(Int, t), Some(nothing)); x === nothing && bad("“%(value)s” value must be an integer.")
        elseif f.kind === :float
            x = something(tryparse(Float64, t), Some(nothing)); x === nothing && bad("“%(value)s” value must be a float.")
        elseif f.kind === :decimal
            x = try Decimal(t) catch; bad("“%(value)s” value must be a decimal number.") end
        elseif f.kind === :bool
            l = lowercase(t)
            x = l in ("true", "1", "t", "yes") ? true : l in ("false", "0", "f", "no") ? false :
                f.null && l == "none" ? nothing :
                bad(f.null ? "“%(value)s” value must be either True, False, or None." : "“%(value)s” value must be either True or False.")
        elseif f.kind === :date
            m = match(r"^(\d{4})-(\d{1,2})-(\d{1,2})$", t)
            m === nothing && bad("“%(value)s” value has an invalid date format. It must be in YYYY-MM-DD format.")
            x = something(tryparse_date(m), Some(nothing))
            x === nothing && bad("“%(value)s” value has the correct format (YYYY-MM-DD) but it is an invalid date.", "invalid_date")
        elseif f.kind === :datetime
            m = match(r"^(\d{4})-(\d{1,2})-(\d{1,2})[T ](\d{1,2}):(\d{1,2})(?::(\d{1,2})(?:\.(\d{1,6}))?)?\s*(Z|[+-]\d{2}(?::?\d{2})?)?$", t)
            if m !== nothing
                d = tryparse_date(m)
                ok = d !== nothing && parse(Int, m[4]) < 24 && parse(Int, m[5]) < 60 && (m[6] === nothing || parse(Int, m[6]) < 60)
                ok || bad("“%(value)s” value has the correct format (YYYY-MM-DD HH:MM[:ss[.uuuuuu]][TZ]) but it is an invalid date/time.",
                          "invalid_datetime")
                x = DateTime(d) + Hour(parse(Int, m[4])) + Minute(parse(Int, m[5])) + Second(something(tryparse(Int, something(m[6], "0")), 0)) +
                    Millisecond(m[7] === nothing ? 0 : parse(Int, rpad(m[7], 6, '0')) ÷ 1000)
                # (#330) with a UTC offset: that instant, aware (in UTC), as Django's parse_datetime gives it
                if m[8] !== nothing
                    off = uppercase(m[8])
                    mins = off == "Z" ? 0 : (dg = replace(off[2:end], ":" => "");
                                             (parse(Int, dg[1:2]) * 60 + (length(dg) >= 4 ? parse(Int, dg[3:4]) : 0)) * (off[1] == '-' ? -1 : 1))
                    x = TimeZones.ZonedDateTime(x - Minute(mins), UTC_TZ)
                end
            else
                m = match(r"^(\d{4})-(\d{1,2})-(\d{1,2})$", t)
                m === nothing && bad("“%(value)s” value has an invalid format. It must be in YYYY-MM-DD HH:MM[:ss[.uuuuuu]][TZ] format.")
                d = tryparse_date(m)
                d === nothing && bad("“%(value)s” value has the correct format (YYYY-MM-DD) but it is an invalid date.", "invalid_date")
                x = DateTime(d)
            end
        elseif f.kind === :time
            m = match(r"^(\d{1,2}):(\d{1,2})(?::(\d{1,2})(?:\.(\d{1,6}))?)?$", t)
            m === nothing && bad("“%(value)s” value has an invalid format. It must be in HH:MM[:ss[.uuuuuu]] format.")
            h, mi, se = parse(Int, m[1]), parse(Int, m[2]), something(tryparse(Int, something(m[3], "0")), 0)
            (h < 24 && mi < 60 && se < 60) ||
                bad("“%(value)s” value has the correct format (HH:MM[:ss[.uuuuuu]]) but it is an invalid time.", "invalid_time")
            x = Time(h, mi, se)
        end
    end
    errs = validate_field(f, x)
    isempty(errs) || throw(ValidationError(Dict(something(f.name === :_ ? nothing : f.name, :value) => errs)))
    x
end

"""
    Juango.clean(obj)

A model's own validation, for rules across fields or rows (Django's `Model.clean`). Define it
for your model and `throw(ValidationError(...))`; it may also adjust the object's values.
`full_clean` calls it after checking each field (even when some have errors), and ModelForms
call it, so the admin and generic edit views apply it too. A shared rule on an abstract model
runs for its subtypes; a subtype can add its own and call the shared one with
`invoke(Juango.clean, Tuple{MyBase}, obj)`.

    function Juango.clean(b::NumberBlock)
        b.first > b.last && throw(ValidationError("The first number comes after the last."))
    end
"""
clean(@nospecialize(obj::Model)) = nothing

"The errors of `clean(obj)`: a Dict, empty when it passes."
Base.@nospecializeinfer function model_clean_errors(@nospecialize(obj::Model))
    try
        clean(obj)
        Dict{Symbol,Vector{AbstractString}}()
    catch e
        e isa ValidationError || rethrow()
        coded_messages(e)          # (each message with its code, #580)
    end
end

"""
    full_clean(obj; exclude = Symbol[], validate_unique = true, validate_constraints = true) -> nothing

Validate an instance as Django's `Model.full_clean()`: each field (required, max_length, choices, email/slug/url
format, custom validators), then the model's `clean`, then uniqueness and constraints. Raises a `ValidationError`
holding every error (`e.errors`, field => messages) if anything fails; returns `nothing` when the object is valid.
`model_errors` gives the same errors as a dict without raising.
"""
Base.@nospecializeinfer function full_clean(@nospecialize(obj::Model); exclude = Symbol[], validate_unique::Bool = true, validate_constraints::Bool = true)
    errors = model_errors(obj; exclude = exclude, validate_unique = validate_unique, validate_constraints = validate_constraints)
    isempty(errors) || throw(ValidationError(errors))
    nothing
end

"""
    model_errors(obj; exclude = Symbol[], validate_unique = true, validate_constraints = true) -> Dict{Symbol,Vector{AbstractString}}

The errors `full_clean` would raise, as a dict of field => messages (`:__all__` for the model's own), without
raising. An empty dict means the object is valid. Each message keeps its code (`Juango.message_code(m)`: "required",
"max_length", "unique"...), and so does `full_clean`'s ValidationError (`e.error_dict[:name][1].code`).
"""
Base.@nospecializeinfer function model_errors(@nospecialize(obj::Model); exclude = Symbol[], validate_unique::Bool = true, validate_constraints::Bool = true)
    T = typeof(obj)
    errors = clean_fields(obj; exclude = exclude)
    merge_errors!(errors, model_clean_errors(obj))
    # uniqueness and constraints only for fields that are clean and not excluded
    skip = union(Symbol.(exclude), keys(errors))
    merge_errors!(errors, validate_unique ? Juango.validate_unique(obj; exclude = skip) : Dict{Symbol,Vector{AbstractString}}())
    merge_errors!(errors, validate_constraints ? Juango.validate_constraints(obj; exclude = skip) : Dict{Symbol,Vector{AbstractString}}())
    errors
end
merge_errors!(a, b) = (foreach(((k, v),) -> append!(get!(a, k, AbstractString[]), v), b); a)

"""
    clean_fields(obj; exclude = Symbol[]) -> Dict{Symbol,Vector{AbstractString}}

Check each editable field's value on its own: required, length, format, choices, ranges and the
field's validators (the first step of `full_clean`).
"""
Base.@nospecializeinfer function clean_fields(@nospecialize(obj::Model); exclude = Symbol[])
    T = typeof(obj)
    errors = Dict{Symbol,Vector{AbstractString}}()     # (each message keeps its code: full_clean's ValidationError has them, #580)
    for f in all_fields(T)
        # (a BinaryField isn't editable by default but is checked, as Django checks every field)
        (f.name in exclude || (!f.editable && f.kind !== :binary)) && continue
        v = getproperty(obj, attname(f))
        !f.editable && (v === nothing || isempty(v)) && continue      # (a non-editable BinaryField: only its length)
        v === DB_DEFAULT && continue                  # the database supplies it
        # a custom field's to_python: the value as the field keeps it, set on the object (Django's Field.clean); a
        # ValidationError it throws is the field's
        h = field_hook(f, :to_python)
        if h !== nothing
            v = try
                h(v)
            catch err
                err isa ValidationError || rethrow()
                errors[f.name] = err.messages
                continue
            end
            (getfield(obj, :_data)::Dict{Symbol,Any})[attname(f)] = v
        end
        # a blank field left empty isn't validated, as Django's clean_fields (clean() may fill it)
        f.blank && (v === nothing || ((v isa AbstractString || v isa AbstractVector || v isa AbstractDict || v isa Tuple || v isa FieldFile) && isempty(v))) && continue
        # (the model's own messages, as Django's Field.validate: a form says "This field is required.")
        if v === nothing && !f.null
            errors[f.name] = [field_message(f, "null", gettext("This field cannot be null."))]
            continue
        elseif (v isa AbstractString || v isa FieldFile) && isempty(v) && !f.blank
            errors[f.name] = [field_message(f, "blank", gettext("This field cannot be blank."))]
            continue
        end
        errs = validate_field(f, v)
        isempty(errs) && f.kind === :fk && (e = with_db(() -> fk_invalid(f, v), instance_db(obj))) !== nothing && push!(errs, e)
        isempty(errs) || (errors[f.name] = errs)
    end
    errors
end

"""
A foreign key's value that no related row has (through the base manager, within its `limit_choices_to`): Django's
`ForeignKey.validate` message for it, else `nothing`.
"""
function fk_invalid(f::Field, v)
    R = related_model(f)
    tf = something(fk_to_field(f), natural_pk(R) ? pk_fields(R)[1].name : :id)
    qs = filter(base_objects(R), Q(tf => v))
    l = f.form === nothing ? nothing : get(f.form, :limit_choices_to, nothing)
    l isa Function && (l = l())
    l === nothing || (qs = complex_filter(qs, l))
    exists(qs) && return nothing
    field_message(f, "invalid", gettext("%(model)s instance with %(field)s %(value)r is not a valid choice."),
                  Dict("model" => string(modelmeta(R).verbose_name), "field" => string(tf), "value" => v, "pk" => v))
end

"""
    validate_unique(obj; exclude = Symbol[]) -> Dict{Symbol,Vector{AbstractString}}

Check `unique` fields, `unique_together` and `unique_for_date` / `_month` / `_year` against the
other rows (Django's `Model.validate_unique`). Errors of whole-row checks are under `:__all__`.
A field's messages can be replaced by code ("unique", "unique_for_date") through its
`error_messages`, with Django's parameters (%(model_name)s, %(field_label)s,
%(date_field_label)s, %(lookup_type)s); `message_fields` gives other fields' `error_messages` to
use (a ModelForm's), and `unique_together_message` replaces the `unique_together` one
(%(model_name)s, %(field_labels)s).
"""
Base.@nospecializeinfer function validate_unique(@nospecialize(obj::Model); exclude = Symbol[], message_fields = nothing,
                                                 unique_together_message = nothing)
    T = typeof(obj)
    errors = Dict{Symbol,Vector{AbstractString}}()      # (coded messages: "unique", "unique_together"..., #580)
    # the row itself is left out when the object is saved and its key complete (Django: not adding, pk set)
    self_ = (getfield(obj, :_data)::Dict{Symbol,Any})[:id] === nothing ? nothing : set_pk(obj)
    others(q) = self_ === nothing ? q : filter(q, !Q(pk = self_))
    msgf(f) = message_fields !== nothing && haskey(message_fields, f.name) ? message_fields[f.name] : f
    for f in all_fields(T)
        f.name in exclude && continue
        v = field_data(obj, attname(f))
        # a constant db_default is the value the row will get, so it's checked too (as Django; an expression isn't known yet)
        v = db_default_known(f, v)
        v === nothing && continue
        vname = uppercasefirst(string(modelmeta(something(f.model, T)).verbose_name))     # (the model with the field: a parent's)
        # (a natural primary key is unique too)
        if (f.unique || f.primary_key) && exists(others(filter(base_objects(f.model), Q(attname(f) => v))))
            push!(get!(errors, f.name, AbstractString[]), field_message(msgf(f), "unique", gettext("%(model_name)s with this %(field_label)s already exists."),
                Dict("model_name" => vname, "field_label" => uppercasefirst(label(f)), "model" => vname, "field" => uppercasefirst(label(f)))))
        end
        if f.unique_for !== nothing
            kind, dname = f.unique_for
            dname in exclude && continue
            df = getfield_meta(T, dname)
            d = field_data(obj, attname(df))
            d === nothing && continue
            d isa TimeZones.ZonedDateTime && (d = make_naive(d))
            parts = Any[Symbol(dname, "__year") => Dates.year(d)]
            kind in (:date, :month) && push!(parts, Symbol(dname, "__month") => Dates.month(d))
            kind === :date && push!(parts, Symbol(dname, "__day") => Dates.day(d))
            if exists(others(filter(base_objects(f.model), Q(attname(f) => v), Q(:AND, parts, false))))
                push!(get!(errors, f.name, AbstractString[]), field_message(msgf(f), "unique_for_date", gettext("%(field_label)s must be unique for %(date_field_label)s %(lookup_type)s."),
                    Dict("model_name" => vname, "field_label" => label(f), "date_field_label" => label(df), "lookup_type" => string(kind))))
            end
        end
    end
    # (a database default: its constant, or nothing for an expression, whose check is then skipped, as Django's)
    values = Dict{Symbol,Any}(f.name => db_default_known(f, field_data(obj, attname(f))) for f in all_fields(T) if !(f.name in exclude))
    errs = unique_together_errors(T, values, self_; message = unique_together_message)
    isempty(errs) || append!(get!(errors, :__all__, AbstractString[]), errs)
    errors
end

"""
    validate_constraints(obj; exclude = Symbol[]) -> Dict{Symbol,Vector{AbstractString}}

Check `Meta(constraints = ...)` (`UniqueConstraint`, `CheckConstraint`, `ExclusionConstraint`
where it can be checked) for the object's values, under `:__all__` (Django's `Model.validate_constraints`).
Constraints that use an excluded field are skipped.
"""
Base.@nospecializeinfer function validate_constraints(@nospecialize(obj::Model); exclude = Symbol[])
    T = typeof(obj)
    values = Dict{Symbol,Any}(f.name => field_data(obj, attname(f)) for f in all_fields(T) if !(f.name in exclude))
    errors = Dict{Symbol,Vector{AbstractString}}()
    for (msg, code, c) in constraint_violations(T, values, obj.id)
        # a one-field unique constraint's error is that field's, as Django's
        key = code == "unique" && c isa UniqueConstraint && length(c.fields) == 1 ? Symbol(c.fields[1]) : :__all__
        push!(get!(errors, key, AbstractString[]), msg isa CodedMessage || isempty(something(code, "")) ? msg : CodedMessage(string(code), string(msg), string(msg), nothing))
    end
    errors
end

"""
    get_next_by(obj, :field; filters...)
    get_previous_by(obj, :field; filters...)

The next (or previous) object by a date or datetime field, among the rows matching `filters`;
ties are broken by primary key (Django's `get_next_by_FOO`). Throws `DoesNotExist` at the end.
Also `obj.get_next_by_created` and `obj.get_previous_by_created`.
"""
Base.@nospecializeinfer get_next_by(@nospecialize(obj::Model), field::Symbol; kw...) = adjacent_by(obj, field, true; kw...)
Base.@nospecializeinfer get_previous_by(@nospecialize(obj::Model), field::Symbol; kw...) = adjacent_by(obj, field, false; kw...)
Base.@nospecializeinfer function adjacent_by(@nospecialize(obj::Model), field::Symbol, next::Bool; kw...)
    T = typeof(obj)
    f = getfield_meta(T, field)
    f.kind in (:date, :datetime) || throw(ArgumentError("get_next_by: $field isn't a date or datetime field"))
    k = set_pk(obj)
    k === nothing && throw(ArgumentError("get_next/get_previous cannot be used on unsaved objects."))
    v = field_data(obj, attname(f))
    v === nothing && throw(ArgumentError("get_next_by: $field is NULL"))
    op = next ? "gt" : "lt"
    q = Q(Symbol(field, "__", op) => v) | Q(:AND, Any[field => v, Symbol("pk__", op) => k], false)
    qs = filter(filter(base_objects(T), q); kw...) |> order_by(next ? string(field) : "-" * string(field), next ? "pk" : "-pk")
    o = with_db(() -> first(qs), instance_db(obj))            # (on the object's database)
    o === nothing && throw(DoesNotExist(T, "$(next ? "next" : "previous") by $field"))
    o
end

"A field's value for a unique check: a DB_DEFAULT is its constant db_default, or nothing for an expression (not known yet)."
db_default_known(f, v) = v === DB_DEFAULT ? (f.db_default isa Value ? f.db_default.value : f.db_default isa Expression ? nothing : f.db_default) : v
"Messages for `Meta(unique_together = ...)` sets that `values` would duplicate."
Base.@nospecializeinfer function unique_together_errors(@nospecialize(T::Type{<:Model}), values, id; message = nothing)
    errs = String[]
    # a multi-table child is checked against its parents' sets too (in their tables), as Django
    # (a composite primary key's fields are unique together too, as Django checks them)
    sets(M) = multi_pk(M) && table_parent(M) === nothing ?
        vcat(modelmeta(M).unique_together, [Symbol[g.name for g in pk_fields(M)]]) : modelmeta(M).unique_together
    for M in unique!(Any[concrete_model(T); ancestors(T)]), u in unique(sets(M))
        all(n -> haskey(values, n), u) || continue
        vals = [values[n] isa Model ? values[n].id : values[n] for n in u]
        any(isnothing, vals) && continue
        qs = filter(base_objects(M), Q(:AND, Any[n => v for (n, v) in zip(u, vals)], false))
        id === nothing || (qs = filter(qs, !Q(pk = id)))
        if exists(qs)
            mname, labels = uppercasefirst(string(modelmeta(M).verbose_name)), join([label(findfield(modelmeta(M), n)) for n in u], " and ")
            push!(errs, interpolate(something(message, gettext("%(model_name)s with this %(field_labels)s already exists.")),
                                    Dict("model_name" => mname, "field_labels" => labels, "model" => mname, "fields" => labels)))
        end
    end
    unique!(errs)
end
