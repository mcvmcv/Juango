# Model history, as django-simple-history (#318) ----------------------------------------------------------------
#
#     @model struct Sample
#         name = CharField(max_length = 50)
#         status = CharField(max_length = 20)
#         Meta(history = true)                   # or history = (excluded_fields = [:notes],)
#     end
#
#     history(sample)                            # its records, newest first: HistoricalSample rows
#     h = first(history(sample)); h.history_type, h.history_date, h.history_user, h.status
#     history_instance(h)                        # a Sample as it was then
#     diff_against(h, prev_record(h))            # which fields changed, from what to what
#     revert!(h)                                 # save it as it was (a deleted one comes back)
#     as_of(Sample, DateTime(2026, 1, 1))        # the Samples as they were then
#
# `Meta(history = true)` gives the model a historical model, `Historical<Name>` (table <app>_historical<name>), an
# ordinary model the ORM, the admin and migrations treat as any other (run makemigrations). It has a copy of each
# field, without unique, primary-key or foreign-key constraints, so a record outlives what it refers to; the object's
# primary key, as `history_object_id` (Juango keeps `id` for a model's own key); and `history_id` (its key),
# `history_date`, `history_type` ("+" created, "~" changed, "-" deleted), `history_user` and
# `history_change_reason`. A record is written after each save and delete (the post_save and post_delete signals,
# so not by `update!` or `bulk_create`: see `bulk_create_with_history`). The user is the request's, with
# `HistoryRequestMiddleware`, or `with_history_user`'s; a reason comes from `set_change_reason!`. Many-to-many
# changes aren't recorded.

"A model's historical model (`Historical<Name>`): generated, with `Meta(history = true)`, by `register_model!`."
mutable struct HistoricalRecord{N} <: Model
    _data::Dict{Symbol,Any}
    _cache::Dict{Symbol,Any}
    _db::Any
end
(::Type{HistoricalRecord{N}})(d::Dict{Symbol,Any}, c::Dict{Symbol,Any}) where {N} = HistoricalRecord{N}(d, c, nothing)
(::Type{HistoricalRecord{N}})(; kwargs...) where {N} = construct(HistoricalRecord{N}; kwargs...)

const HISTORY_MODELS = IdDict{Any,Any}()          # model => its historical model
const HISTORY_OF = IdDict{Any,Any}()              # historical model => its model
const HISTORY_EXCLUDED = IdDict{Any,Vector{Symbol}}()
const HISTORY_USER = Base.ScopedValues.ScopedValue{Any}(nothing)
const HISTORY_REQUEST = Base.ScopedValues.ScopedValue{Any}(nothing)
const HISTORY_OFF = Base.ScopedValues.ScopedValue(false)

const HISTORY_TYPES = ["+" => "Created", "~" => "Changed", "-" => "Deleted"]

"Whether `T` has a history (`Meta(history = true)`)."
has_history(@nospecialize(T::Type)) = haskey(HISTORY_MODELS, T)

"""
    history_model(Model) -> Historical<Model>

The historical model of a model with `Meta(history = true)`.
"""
function history_model(@nospecialize(T::Type))
    H = get(HISTORY_MODELS, T, nothing)
    H === nothing && throw(ArgumentError("$(nameof(T)) has no history: give it Meta(history = true)"))
    H
end
"The model a historical model records."
history_source(@nospecialize(H::Type)) = HISTORY_OF[H]

"A field of the model, copied for its historical model: no constraints, nothing filled in by the database or on save."
function history_field(f::Field, table::String)
    g = Field((getfield(f, n) for n in fieldnames(Field))...)
    g.validators = copy(f.validators)
    g.db_index = f.db_index || f.unique || f.primary_key || f.kind === :fk
    g.unique = false
    g.primary_key = false
    g.auto_now = false
    g.auto_now_add = false
    g.unique_for = nothing
    g.db_comment = nothing
    g.db_default = nothing
    is_auto_field(f) && (g.related = nothing)
    if f.kind === :fk
        g.db_constraint = false
        g.on_delete = :DO_NOTHING
        g.one_to_one = false
        g.related_name = Symbol("+history_", table, "_", f.name)
        g.related_query_name = nothing
    end
    g
end

"Make `T`'s historical model (`register_model!` does, for `Meta(history = true)`)."
Base.@nospecializeinfer function make_history_model(@nospecialize(T::Type), m::ModelMeta)
    m.proxy && error("$(nameof(T)): a proxy model's history is its concrete model's (give that one Meta(history = true))")
    opts = m.extra[:history]
    opts === false && return nothing
    excluded = Symbol[Symbol(x) for x in (opts isa NamedTuple ? get(opts, :excluded_fields, ()) : ())]
    pk = meta_pk_kind(T)
    pk === :composite && !natural_pk_meta(m) && error("$(nameof(T)): history isn't supported for a composite primary key")
    table = lowercase(m.app * "_historical" * m.name)      # (register_model! names the table so, shortened if long)
    fields = Pair{Symbol,Any}[]
    if pk !== :composite
        push!(fields, :history_object_id => (pk === :uuid ? UUIDField(db_index = true) :
                                             Field(auto_pk_int(pk); db_index = true, blank = true, default = nothing)))
    end
    for f in all_fields(T)
        (f.generated === nothing && !(f.name in excluded)) || continue
        push!(fields, f.name => history_field(f, table))
    end
    push!(fields, :history_id => BigAutoField(primary_key = true),
                  :history_date => DateTimeField(db_index = true),
                  :history_change_reason => CharField(max_length = 100, null = true, blank = true),
                  :history_type => CharField(max_length = 1, choices = HISTORY_TYPES),
                  :history_user => ForeignKey(:__user_model__; null = true, blank = true, on_delete = :SET_NULL,
                                              db_constraint = false, related_name = Symbol("+history_", table, "_user")))
    H = HistoricalRecord{Symbol(m.app, ".", m.name)}
    register_model!(H, fields, (name = "Historical" * m.name, app_label = m.app,
                                ordering = ["-history_date", "-history_id"],
                                verbose_name = "historical " * string(m.verbose_name),
                                verbose_name_plural = "historical " * string(m.verbose_name_plural)))
    HISTORY_MODELS[T] = H
    HISTORY_OF[H] = T
    HISTORY_EXCLUDED[T] = excluded
    connect!(post_save, history_post_save; sender = T)
    connect!(post_delete, history_post_delete; sender = T)
    H
end
natural_pk_meta(m::ModelMeta) = (p = get(m.extra, :pk, nothing); p isa CompositePrimaryKey && length(p.fields) == 1)

"The user a record names: `with_history_user`'s, else the request's (`HistoryRequestMiddleware`), if logged in."
function current_history_user()
    u = HISTORY_USER[]
    if u === nothing
        req = HISTORY_REQUEST[]
        req === nothing && return nothing
        u = req.user
    end
    u isa Model ? u : nothing
end

"""
    create_historical_record!(obj, history_type; date = now, user, reason) -> the record

Write a record of `obj` as it is now (`"+"`, `"~"` or `"-"`). Saves and deletes do it themselves.
"""
Base.@nospecializeinfer function create_historical_record!(@nospecialize(obj::Model), history_type::AbstractString;
                                                          date = nothing, user = current_history_user(),
                                                          reason = get(getfield(obj, :_cache), :_change_reason, nothing))
    T = concrete_model(typeof(obj))
    H = history_model(T)
    data = getfield(obj, :_data)::Dict{Symbol,Any}
    h = H()
    hd = getfield(h, :_data)::Dict{Symbol,Any}
    for f in modelmeta(H).fields
        f.name in (:history_object_id, :history_id, :history_date, :history_change_reason, :history_type, :history_user) && continue
        a = attname(f)
        hd[a] = get(data, a, nothing)
    end
    hasfield_meta(H, :history_object_id) && (hd[:history_object_id] = obj.pk)
    hd[:history_date] = something(date, get(getfield(obj, :_cache), :_history_date, nothing), timezone_now())
    hd[:history_type] = String(history_type)
    hd[:history_change_reason] = reason === nothing ? nothing : string(reason)
    hd[:history_user_id] = user === nothing ? nothing : user.pk
    not_recording(() -> save!(h; db = instance_db(obj)))
    delete!(getfield(obj, :_cache), :_change_reason)
    h
end
hasfield_meta(@nospecialize(T::Type), name::Symbol) = findfield(modelmeta(T), name) !== nothing

function history_post_save(sender; instance = nothing, created = false, raw = false, kw...)
    (raw || HISTORY_OFF[] || instance === nothing) && return
    create_historical_record!(instance, created ? "+" : "~")
    nothing
end
function history_post_delete(sender; instance = nothing, kw...)
    (HISTORY_OFF[] || instance === nothing) && return
    create_historical_record!(instance, "-")
    nothing
end

"""
    HistoryRequestMiddleware

Records written while a request is handled name its user (`history_user`), as django-simple-history's. Put it
after `AuthenticationMiddleware`.
"""
HistoryRequestMiddleware(get_response) = function (req::Request)
    Base.ScopedValues.with(() -> get_response(req), HISTORY_REQUEST => req)
end

"Run `f()` with the records it writes naming `user`."
with_history_user(f, user) = Base.ScopedValues.with(f, HISTORY_USER => user)
"Run `f()` without writing records (simple-history's `skip_history_when_saving`, for everything)."
without_history(f) = Base.ScopedValues.with(f, HISTORY_OFF => true)

"""
    set_change_reason!(obj, reason) -> obj

The reason the next record of `obj` gives (`history_change_reason`): set it, then save or delete.
"""
set_change_reason!(@nospecialize(obj::Model), reason) = (getfield(obj, :_cache)[:_change_reason] = reason; obj)

"""
    history(obj) -> QuerySet      history(Model) -> QuerySet

The records of an object (by its primary key, so a deleted object's too), or of all a model's objects, newest
first.
"""
history(@nospecialize(T::Type{<:Model})) = objects(history_model(concrete_model(T)))
Base.@nospecializeinfer function history(@nospecialize(obj::Model))
    T = concrete_model(typeof(obj))
    H = history_model(T)
    hasfield_meta(H, :history_object_id) ? filter(H; history_object_id = obj.pk) :
        filter(H; (pk_fields(T)[1].name => obj.pk,)...)
end

"The object's primary key, as a record holds it."
Base.@nospecializeinfer record_pk(@nospecialize(h::Model)) =
    hasfield_meta(typeof(h), :history_object_id) ? h.history_object_id : getproperty(h, pk_fields(history_source(typeof(h)))[1].name)

"The records of the same object as `h`."
Base.@nospecializeinfer function sibling_records(@nospecialize(h::Model))
    H = typeof(h)
    hasfield_meta(H, :history_object_id) ? filter(H; history_object_id = h.history_object_id) :
        filter(H; (pk_fields(history_source(H))[1].name => record_pk(h),)...)
end

"The record of the same object before `h` (simple-history's `prev_record`), or nothing."
Base.@nospecializeinfer prev_record(@nospecialize(h::Model)) =
    first(order_by(filter(sibling_records(h), Q(history_date__lt = h.history_date) | Q(history_date = h.history_date, history_id__lt = h.history_id)),
                   "-history_date", "-history_id"))
"The record of the same object after `h` (simple-history's `next_record`), or nothing."
Base.@nospecializeinfer next_record(@nospecialize(h::Model)) =
    first(order_by(filter(sibling_records(h), Q(history_date__gt = h.history_date) | Q(history_date = h.history_date, history_id__gt = h.history_id)),
                   "history_date", "history_id"))

"""
    history_instance(h) -> the object as it was

The model's object as record `h` has it (simple-history's `instance`): not saved by this, with its primary key,
so `save!` puts it back (that's `revert!`). Fields the history leaves out (`excluded_fields`) are the object's
own, or their defaults once it's deleted.
"""
Base.@nospecializeinfer function history_instance(@nospecialize(h::Model))
    H = typeof(h)
    T = history_source(H)
    hd = getfield(h, :_data)::Dict{Symbol,Any}
    obj = T()
    d = getfield(obj, :_data)::Dict{Symbol,Any}
    for f in all_fields(T)
        a = attname(f)
        haskey(hd, a) && (d[a] = hd[a])
    end
    # (the key where a loaded object has it, so save! UPDATEs, or INSERTs if the row has gone)
    d[:id] = hasfield_meta(H, :history_object_id) ? hd[:history_object_id] : composite_pk(T, d)
    ex = HISTORY_EXCLUDED[T]
    if !isempty(ex)                     # (fields the history leaves out: the object's own, if it's still there)
        live = first(filter(T; pk = obj.pk))
        for n in ex
            a = attname(getfield_meta(T, n))
            d[a] = live === nothing ? get(d, a, nothing) : (getfield(live, :_data)::Dict{Symbol,Any})[a]
        end
    end
    getfield(obj, :_cache)[:_history_record] = h
    obj
end

"""
    revert!(h; reason = nothing) -> the object

Put the object back as record `h` has it, and save it (a new record, `"~"`, or `"+"` if it was deleted).
"""
Base.@nospecializeinfer function revert!(@nospecialize(h::Model); reason = nothing)
    obj = history_instance(h)
    delete!(getfield(obj, :_cache), :_history_record)
    reason === nothing || set_change_reason!(obj, reason)
    save!(obj)
    obj
end

"""
    as_of(Model, date) -> Vector

The objects as they were at `date` (simple-history's `Model.history.as_of`): for each object, its last record
up to then, unless that was its deletion. Unsaved instances (`history_instance`), by primary key.
"""
Base.@nospecializeinfer function as_of(@nospecialize(T::Type{<:Model}), date)
    latest = Dict{Any,Any}()
    for h in order_by(filter(history(T); history_date__lte = date), "history_date", "history_id")
        latest[record_pk(h)] = h
    end
    out = Any[history_instance(h) for h in values(latest) if h.history_type != "-"]
    sort!(out; by = o -> o.pk)
    out
end

"One field's change between two records."
struct HistoryChange
    field::Symbol
    old::Any
    new::Any
end
"What changed between two records (`diff_against`): `changes` and `changed_fields`."
struct HistoryDelta
    changes::Vector{HistoryChange}
    changed_fields::Vector{Symbol}
    new_record::Any
    old_record::Any
end

"""
    diff_against(new, old; excluded_fields = [], included_fields = nothing) -> HistoryDelta

What changed from record `old` to record `new` (simple-history's `diff_against`): `delta.changes` (each a
`HistoryChange(field, old, new)`, with foreign keys as their stored keys) and `delta.changed_fields`.
"""
Base.@nospecializeinfer function diff_against(@nospecialize(new::Model), @nospecialize(old::Model); excluded_fields = (), included_fields = nothing)
    typeof(new) === typeof(old) || throw(ArgumentError("diff_against: records of different models"))
    T = history_source(typeof(new))
    ex = Set(Symbol.(collect(excluded_fields)))
    inc = included_fields === nothing ? nothing : Set(Symbol.(collect(included_fields)))
    a, b = getfield(old, :_data)::Dict{Symbol,Any}, getfield(new, :_data)::Dict{Symbol,Any}
    changes = HistoryChange[]
    for f in all_fields(T)
        (f.name in ex || (inc !== nothing && !(f.name in inc)) || f.name in HISTORY_EXCLUDED[T]) && continue
        is_auto_field(f) && continue
        at = attname(f)
        haskey(b, at) || continue
        isequal(get(a, at, nothing), get(b, at, nothing)) || push!(changes, HistoryChange(f.name, get(a, at, nothing), get(b, at, nothing)))
    end
    HistoryDelta(changes, [c.field for c in changes], new, old)
end

"""
    bulk_create_with_history(objs; batch_size = nothing, user, reason) -> objs

`bulk_create`, then a `"+"` record of each object (simple-history's). The objects need their keys back, so not
on MySQL with automatic keys (give them keys yourself there).
"""
function bulk_create_with_history(objs::AbstractVector; batch_size = nothing, user = current_history_user(), reason = nothing)
    isempty(objs) && return objs
    bulk_create(objs; batch_size = batch_size)
    date = timezone_now()
    for o in objs
        o.pk === nothing && throw(ArgumentError("bulk_create_with_history: the database didn't return the new keys"))
        create_historical_record!(o, "+"; date = date, user = user, reason = reason)
    end
    objs
end

"""
After an undo (`undo_recorded!`): a record of each row of a model with a history it changed back (`"~"`) or
brought back (`"+"`), since its `update!` and `bulk_create` send no `post_save`. What it deletes is recorded by
`delete!` itself.
"""
function history_after_undo!(data)
    (isempty(HISTORY_MODELS) || HISTORY_OFF[]) && return
    for (part, kind) in (("changed", "~"), ("deleted", "+"))
        for (label, rows) in data[part]
            T = get_model(label)
            has_history(T) || continue
            for k in keys(rows)
                o = first(filter(base_objects(T); pk = undo_key(T, string(k))))
                o === nothing || create_historical_record!(o, kind)
            end
        end
    end
end
