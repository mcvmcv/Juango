# Model history, as django-simple-history (#318, #566) -------------------------------------------------------
#
#     @model struct Sample
#         name = CharField(max_length = 50)
#         status = CharField(max_length = 20)
#         tags = ManyToManyField(Tag)
#         Meta(history = true)                   # or history = (excluded_fields = [:notes], m2m_fields = [:tags])
#     end
#
#     history(sample)                            # its records, newest first: HistoricalSample rows
#     h = first(history(sample)); h.history_type, h.history_date, h.history_user, h.status
#     history_instance(h)                        # a Sample as it was then
#     diff_against(h, prev_record(h))            # which fields changed, from what to what
#     revert!(h)                                 # save it as it was (a deleted one comes back)
#     as_of(Sample, DateTime(2026, 1, 1))        # the Samples as they were then (as_of(sample, date): one)
#
# `Meta(history = true)` gives the model a historical model, `Historical<Name>` (table <app>_historical<name>), an
# ordinary model the ORM, the admin and migrations treat as any other (run makemigrations). It has a copy of each
# field, without unique, primary-key or foreign-key constraints, so a record outlives what it refers to (a file
# field becomes a TextField holding the file's name, a CharField with SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD); the
# object's primary key, as `history_object_id` (Juango keeps `id` for a model's own key); and `history_id` (its
# key), `history_date`, `history_type` ("+" created, "~" changed, "-" deleted), `history_user` and
# `history_change_reason`. A record is written after each save and delete (the post_save and post_delete signals,
# so not by `update!` or `bulk_create`: see `bulk_create_with_history` and `bulk_update_with_history`), and after a
# change to a many-to-many field named in `m2m_fields` (whose rows each record copies, into
# `Historical<Model>_<field>`: `h.tags` are the record's rows). The user is the request's, with
# `HistoryRequestMiddleware`, or `with_history_user`'s; a reason comes from `set_change_reason!`.
#
# The history options, simple-history's HistoricalRecords arguments: `excluded_fields`, `m2m_fields`,
# `custom_model_name` (a name, or a function of the model's name), `table_name`, `app`, `history_id_field` (a
# field: `UUIDField(default = uuid4)`), `history_change_reason_field` (`TextField(null = true)`), `user_model`,
# `history_user_id_field` (a plain field instead of a foreign key to the user, with `history_user_getter(h)` and
# `history_user_setter(h, user)`) and `bases` (abstract models whose fields the historical model gets too, to fill
# in a `pre_create_historical_record` receiver) and `inherit` (the models below an abstract model, or a concrete
# model's multi-table children, get histories of their own). `HistoricForeignKey`/`HistoricOneToOneField` cross time
# from an object as it was. Settings: SIMPLE_HISTORY_ENABLED (false: no records),
# SIMPLE_HISTORY_HISTORY_ID_USE_UUID, SIMPLE_HISTORY_DATE_INDEX (true, false or "composite"),
# SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD, and for the admin SIMPLE_HISTORY_REVERT_DISABLED and
# SIMPLE_HISTORY_ENFORCE_HISTORY_MODEL_PERMISSIONS. The commands `populate_history`, `clean_duplicate_history` and
# `clean_old_history` are simple-history's.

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
const HISTORY_M2M = IdDict{Any,Vector{Any}}()     # model => [(field name, through model, historical m2m model, the through's key to the model)]
const HISTORY_THROUGH = IdDict{Any,Any}()         # a recorded many-to-many's through model => the model
const HISTORY_USER_HOOKS = IdDict{Any,Any}()      # historical model => (getter, setter), either nothing

"A many-to-many field's historical model (`Historical<Model>_<field>`): a record's copies of the field's rows."
mutable struct HistoricalM2M{N} <: Model
    _data::Dict{Symbol,Any}
    _cache::Dict{Symbol,Any}
    _db::Any
end
(::Type{HistoricalM2M{N}})(d::Dict{Symbol,Any}, c::Dict{Symbol,Any}) where {N} = HistoricalM2M{N}(d, c, nothing)
(::Type{HistoricalM2M{N}})(; kwargs...) where {N} = construct(HistoricalM2M{N}; kwargs...)

"""
Sent before a record is saved (simple-history's): `instance`, `history_instance` (unsaved: set extra fields of the
`bases` here), `history_date`, `history_user`, `history_change_reason` and `database` (the alias; simple-history's `using`); the sender is the historical
model.
"""
const pre_create_historical_record = Signal("pre_create_historical_record")
"Sent after a record is saved (and its many-to-many rows): as `pre_create_historical_record`."
const post_create_historical_record = Signal("post_create_historical_record")
"Sent before a record's many-to-many rows are saved: `rows`, `history_instance`, `instance` and `field`; the sender is the historical m2m model."
const pre_create_historical_m2m_records = Signal("pre_create_historical_m2m_records")
"Sent after a record's many-to-many rows are saved: `created_rows`, `history_instance`, `instance` and `field`."
const post_create_historical_m2m_records = Signal("post_create_historical_m2m_records")

"""
    HistoricForeignKey(Model; kw...)        HistoricOneToOneField(Model; kw...)

A `ForeignKey` (`OneToOneField`) that, from an object as it was (`as_of`, `history_instance`), gives the related
object as it was at the same time, when both models have a history (simple-history's): `as_of(Sample, t)[1].plate`
is the plate as it was at `t`, and the reverse side, `as_of(Plate, t)[1].samples`, the samples that pointed at it
then (a `Vector` of objects as they were; a one-to-one's: one, or nothing). The time is `as_of`'s date, or the
record's for `history_instance`. Otherwise it's an ordinary foreign key. A related object that hadn't been created
yet or had been deleted then raises `DoesNotExist`.
"""
HistoricForeignKey(to; kw...) = mark_historic!(ForeignKey(to; kw...))
"A `OneToOneField` that crosses time from an object as it was: see `HistoricForeignKey`."
HistoricOneToOneField(to; kw...) = mark_historic!(OneToOneField(to; kw...))
mark_historic!(f::Field) = (f.form = something(f.form, Dict{Symbol,Any}()); f.form[:historic] = true; f)

"The latest record up to `date` of the object of `T` whose `key` field is `v` (its primary key: `:pk`)."
Base.@nospecializeinfer function record_as_of(@nospecialize(T::Type), key::Symbol, v, date)
    H = history_model(T)
    k = key === :pk ? (hasfield_meta(H, :history_object_id) ? :history_object_id : pk_fields(T)[1].name) : key
    first(order_by(filter(H; (k => v,)..., history_date__lte = date), "-history_date", "-history_id"))
end

"`obj.<key>` for a historic object's `HistoricForeignKey` `f` (stored value `v`): the related object as it was then, or NOTFOUND."
Base.@nospecializeinfer function historic_forward(@nospecialize(m::Model), f::Field, v)
    is_historic(m) || return NOTFOUND
    R = concrete_model(related_model(f))
    has_history(R) || return NOTFOUND
    date = historic_date(m)
    h = record_as_of(R, something(fk_to_field(f), :pk), v, date)
    (h === nothing || h.history_type == "-") && throw(DoesNotExist(R, "$(nameof(R)) matching query does not exist (as of $date)"))
    o = history_instance(h)
    getfield(o, :_cache)[:_history_as_of] = date
    o
end

"The reverse side of a `HistoricForeignKey` `rf` (on `M`) from a historic object `m`: the objects of `M` pointing at it then, or NOTFOUND."
Base.@nospecializeinfer function historic_reverse(@nospecialize(m::Model), rf::Field, @nospecialize(M::Type))
    is_historic(m) || return NOTFOUND
    C = concrete_model(M)
    has_history(C) || return NOTFOUND
    date = historic_date(m)
    v = target_value(rf, m)
    a = attname(rf)
    H = history_model(C)
    out = Any[]
    if v !== nothing
        pkk = hasfield_meta(H, :history_object_id) ? :history_object_id : pk_fields(C)[1].name
        # (the objects that pointed at it at some time up to then: each one's last record up to then decides)
        for pk in unique(Any[r for r in values_list(filter(H; (a => v,)..., history_date__lte = date), pkk; flat = true)])
            h = record_as_of(C, :pk, pk, date)
            (h === nothing || h.history_type == "-" || !isequal((getfield(h, :_data)::Dict{Symbol,Any})[a], v)) && continue
            o = history_instance(h)
            getfield(o, :_cache)[:_history_as_of] = date
            push!(out, o)
        end
        sort!(out; by = o -> o.pk)
    end
    rf.one_to_one ? (isempty(out) ? nothing : out[1]) : out
end

"Whether records are written: the SIMPLE_HISTORY_ENABLED setting (default true)."
history_enabled() = get(settings, :SIMPLE_HISTORY_ENABLED, true) !== false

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

"A copy of a field definition (its own validators), to give another model."
function clone_field(f::Field)
    g = Field((getfield(f, n) for n in fieldnames(Field))...)
    g.validators = copy(f.validators)
    g
end

"A field of the model, copied for its historical model: no constraints, nothing filled in by the database or on save."
function history_field(f::Field, table::String)
    g = clone_field(f)
    if f.kind in FILE_KINDS              # (the file's name, not the file: simple-history's transform_field)
        g.kind = get(settings, :SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD, false) === true ? :char : :text
        g.kind === :text && (g.max_length = nothing)
        g.related = nothing
        empty!(g.validators)
        g.default isa AbstractString || g.default isa NoDefault || (g.default = NO_DEFAULT)
    end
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
        historic_fk(f) && (g.form = (d = copy(g.form); delete!(d, :historic); isempty(d) ? nothing : d))   # (a record's own key is a plain one)
        g.db_constraint = false
        g.on_delete = :DO_NOTHING
        g.one_to_one = false
        g.related_name = Symbol("+history_", table, "_", f.name)
        g.related_query_name = nothing
    end
    g
end

"The history options (`Meta(history = (...))`), simple-history's HistoricalRecords arguments."
const HISTORY_OPTIONS = (:excluded_fields, :m2m_fields, :custom_model_name, :table_name, :app, :history_id_field,
                         :history_change_reason_field, :user_model, :history_user_id_field, :history_user_getter,
                         :history_user_setter, :bases, :inherit)

"Make `T`'s historical model (`register_model!` does, for `Meta(history = true)`)."
Base.@nospecializeinfer function make_history_model(@nospecialize(T::Type), m::ModelMeta)
    m.proxy && error("$(nameof(T)): a proxy model's history is its concrete model's (give that one Meta(history = true))")
    opts = m.extra[:history]
    opts === false && return nothing
    o = opts isa NamedTuple ? opts : NamedTuple()
    for k in keys(o)
        k in HISTORY_OPTIONS || throw(ArgumentError("$(nameof(T)): unknown history option '$k' (one of $(join(HISTORY_OPTIONS, ", ")))"))
    end
    excluded = Symbol[Symbol(x) for x in get(o, :excluded_fields, ())]
    m2m_names = Symbol[Symbol(x) for x in get(o, :m2m_fields, ())]
    for n in m2m_names
        any(f -> f.name === n, m.m2m) || throw(ArgumentError("$(nameof(T)): history m2m_fields names '$n', which isn't one of its many-to-many fields"))
    end
    pk = meta_pk_kind(T)
    pk === :composite && !natural_pk_meta(m) && error("$(nameof(T)): history isn't supported for a composite primary key")
    app = string(get(o, :app, m.app))
    cname = get(o, :custom_model_name, nothing)
    hname = cname === nothing ? "Historical" * m.name : cname isa Function ? string(cname(m.name)) : string(cname)
    hname == m.name && throw(ArgumentError("$(nameof(T)): the historical model's name (custom_model_name) must differ from the model's"))
    tname = get(o, :table_name, nothing)
    table = tname === nothing ? lowercase(app * "_" * hname) : string(tname)  # (register_model! names the table so, shortened if long)
    di = get(settings, :SIMPLE_HISTORY_DATE_INDEX, true)
    di isa AbstractString && lowercase(di) == "composite" && (di = :composite)
    di isa Bool || di === :composite ||
        throw(ImproperlyConfigured("SIMPLE_HISTORY_DATE_INDEX must be one of (false, true, \"composite\")"))
    fields = Pair{Symbol,Any}[]
    if pk !== :composite
        push!(fields, :history_object_id => (pk === :uuid ? UUIDField(db_index = true) :
                                             Field(auto_pk_int(pk); db_index = true, blank = true, default = nothing)))
    end
    for f in all_fields(T)
        (f.generated === nothing && !(f.name in excluded)) || continue
        push!(fields, f.name => history_field(f, table))
    end
    idf = get(o, :history_id_field, nothing)
    hid = idf isa Field ? (g = clone_field(idf); g.primary_key = true; g.editable = false; g) :
          get(settings, :SIMPLE_HISTORY_HISTORY_ID_USE_UUID, false) === true ? UUIDField(primary_key = true, default = uuid4, editable = false) :
          BigAutoField(primary_key = true)
    rf = get(o, :history_change_reason_field, nothing)
    uidf = get(o, :history_user_id_field, nothing)
    push!(fields, :history_id => hid,
                  :history_date => DateTimeField(db_index = di === true),
                  :history_change_reason => rf isa Field ? clone_field(rf) : CharField(max_length = 100, null = true, blank = true),
                  :history_type => CharField(max_length = 1, choices = HISTORY_TYPES))
    push!(fields, uidf isa Field ? (:history_user_id => clone_field(uidf)) :
                  (:history_user => ForeignKey(get(o, :user_model, :__user_model__); null = true, blank = true, on_delete = :SET_NULL,
                                               db_constraint = false, related_name = Symbol("+history_", table, "_user"))))
    for B in get(o, :bases, ())          # (abstract models: their fields too, as simple-history's bases)
        haskey(ABSTRACT_MODELS, B) || throw(ArgumentError("$(nameof(T)): history bases: $B isn't an abstract model (@abstract_model)"))
        for (n, f) in ABSTRACT_MODELS[B][1]
            push!(fields, Symbol(n) => (f isa Field ? clone_field(f) : f))
        end
    end
    H = HistoricalRecord{Symbol(m.app, ".", m.name)}
    meta = (name = hname, app_label = app, ordering = ["-history_date", "-history_id"],
            verbose_name = "historical " * string(m.verbose_name), verbose_name_plural = "historical " * string(m.verbose_name_plural))
    tname === nothing || (meta = merge(meta, (table = table,)))
    di === :composite && (meta = merge(meta, (indexes = [Index("history_date", pk === :composite ? string(pk_fields(T)[1].name) : "history_object_id")],)))
    register_model!(H, fields, meta)
    HISTORY_MODELS[T] = H
    HISTORY_OF[H] = T
    HISTORY_EXCLUDED[T] = excluded
    HISTORY_USER_HOOKS[H] = (get(o, :history_user_getter, nothing), get(o, :history_user_setter, nothing))
    # the many-to-many fields recorded: a model of each one's rows, as a record has them
    m2ms = Any[]
    for n in m2m_names
        f = m.m2m[findfirst(g -> g.name === n, m.m2m)]
        Th = through_model(f)
        tm = modelmeta(Th)
        mname = "Historical" * tm.name
        mtable = lowercase(app * "_" * mname)
        mf = Pair{Symbol,Any}[:m2m_history_id => (hid.kind === :uuid ? UUIDField(primary_key = true, default = uuid4, editable = false) :
                                                   BigAutoField(primary_key = true)),
                              :history => ForeignKey(H; db_constraint = false, on_delete = :DO_NOTHING, related_name = n)]
        for g in tm.fields
            is_auto_field(g) && continue
            push!(mf, g.name => history_field(g, mtable))
        end
        HM = HistoricalM2M{Symbol(app, ".", mname)}
        register_model!(HM, mf, (name = mname, app_label = app, ordering = ["m2m_history_id"],
                                 verbose_name = "historical " * string(tm.verbose_name),
                                 verbose_name_plural = "historical " * string(tm.verbose_name_plural)))
        push!(m2ms, (n, Th, HM, attname(through_fks(f)[1]), through_fks(f)[2]))
        HISTORY_THROUGH[Th] = T
        connect!(m2m_changed, history_m2m_changed; sender = Th)
    end
    HISTORY_M2M[T] = m2ms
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
    history_user_of(h) -> the user or nothing

The user record `h` names: its `history_user`, or with `history_user_id_field` the model's `history_user_getter(h)`
(default: the user with that id).
"""
Base.@nospecializeinfer function history_user_of(@nospecialize(h::Model))
    H = typeof(h)
    getter = get(HISTORY_USER_HOOKS, H, (nothing, nothing))[1]
    getter === nothing || return getter(h)
    f = findfield(modelmeta(H), :history_user)
    f === nothing || return h.history_user
    id = (getfield(h, :_data)::Dict{Symbol,Any})[:history_user_id]
    id === nothing ? nothing : first(filter(base_objects(get_user_model()); pk = id))
end

"A file field's value as a record keeps it: the file's name."
history_value(v) = v isa FieldFile ? v.name : v

"An unsaved record of `obj` as it is now (`create_historical_record!` saves one)."
Base.@nospecializeinfer function build_historical_record(@nospecialize(obj::Model), history_type::AbstractString; date = nothing,
                                                         user = current_history_user(), reason = nothing)
    T = concrete_model(typeof(obj))
    H = history_model(T)
    data = getfield(obj, :_data)::Dict{Symbol,Any}
    cache = getfield(obj, :_cache)::Dict{Symbol,Any}
    h = H()
    hd = getfield(h, :_data)::Dict{Symbol,Any}
    src = modelmeta(T)
    for f in modelmeta(H).fields
        f.name in (:history_object_id, :history_id, :history_date, :history_change_reason, :history_type, :history_user) && continue
        a = attname(f)
        haskey(data, a) || continue                # (the bases' own fields keep their defaults)
        hd[a] = history_value(data[a])
    end
    hasfield_meta(H, :history_object_id) && (hd[:history_object_id] = obj.pk)
    hd[:history_date] = something(date, get(cache, :_history_date, nothing), timezone_now())
    hd[:history_type] = String(history_type)
    reason = something(reason, get(cache, :_change_reason, nothing), Some(nothing))
    hd[:history_change_reason] = reason === nothing ? nothing : string(reason)
    user = something(get(cache, :_history_user, nothing), Some(user))
    setter = get(HISTORY_USER_HOOKS, H, (nothing, nothing))[2]
    setter === nothing ? (hd[:history_user_id] = user === nothing ? nothing : user.pk) : setter(h, user)
    getfield(h, :_cache)[:_record_user] = user
    h
end

"""
    create_historical_record!(obj, history_type; date = now, user, reason) -> the record

Write a record of `obj` as it is now (`"+"`, `"~"` or `"-"`). Saves and deletes do it themselves. It sends
`pre_create_historical_record` before saving the record and `post_create_historical_record` after.
"""
Base.@nospecializeinfer function create_historical_record!(@nospecialize(obj::Model), history_type::AbstractString;
                                                          date = nothing, user = current_history_user(), reason = nothing)
    T = concrete_model(typeof(obj))
    h = build_historical_record(obj, history_type; date, user, reason)
    H = typeof(h)
    hd = getfield(h, :_data)::Dict{Symbol,Any}
    db = instance_db(obj)
    using_ = db === nothing ? current_alias() : db
    sig(s) = send(s, H; instance = obj, history_instance = h, history_date = hd[:history_date],
                  history_user = getfield(h, :_cache)[:_record_user], history_change_reason = hd[:history_change_reason], database = using_)
    has_receivers(pre_create_historical_record, H) && sig(pre_create_historical_record)
    not_recording(() -> save!(h; db = db))
    create_historical_m2m_records!(h, obj, T)
    has_receivers(post_create_historical_record, H) && sig(post_create_historical_record)
    delete!(getfield(obj, :_cache), :_change_reason)
    h
end
hasfield_meta(@nospecialize(T::Type), name::Symbol) = findfield(modelmeta(T), name) !== nothing

"Copy the rows of `obj`'s recorded many-to-many fields for its new record `h`."
Base.@nospecializeinfer function create_historical_m2m_records!(@nospecialize(h::Model), @nospecialize(obj::Model), @nospecialize(T::Type))
    for (n, Th, HM, ofk) in get(HISTORY_M2M, T, Any[])
        rows = obj.pk === nothing ? Any[] : collect(filter(base_objects(Th), Q(ofk => obj.pk)))
        ins = Vector{HM}()
        for r in rows
            x = HM()
            xd = getfield(x, :_data)::Dict{Symbol,Any}
            rd = getfield(r, :_data)::Dict{Symbol,Any}
            for g in modelmeta(HM).fields
                g.name in (:m2m_history_id, :history) && continue
                a = attname(g)
                xd[a] = get(rd, a, nothing)
            end
            xd[:history_id] = h.pk
            push!(ins, x)
        end
        has_receivers(pre_create_historical_m2m_records, HM) &&
            send(pre_create_historical_m2m_records, HM; rows = ins, history_instance = h, instance = obj, field = n)
        isempty(ins) || not_recording(() -> bulk_create(ins; db = instance_db(h)))
        has_receivers(post_create_historical_m2m_records, HM) &&
            send(post_create_historical_m2m_records, HM; created_rows = ins, history_instance = h, instance = obj, field = n)
    end
    nothing
end

"Whether saving `obj` writes no record: `skip_history_when_saving!(obj)` (simple-history's `skip_history_when_saving`)."
skips_history(@nospecialize(obj)) = get(getfield(obj, :_cache)::Dict{Symbol,Any}, :skip_history_when_saving, false) === true

function history_post_save(sender; instance = nothing, created = false, raw = false, kw...)
    (raw || HISTORY_OFF[] || instance === nothing || !history_enabled() || skips_history(instance)) && return
    create_historical_record!(instance, created ? "+" : "~")
    nothing
end
function history_post_delete(sender; instance = nothing, kw...)
    (HISTORY_OFF[] || instance === nothing || !history_enabled()) && return
    create_historical_record!(instance, "-")
    nothing
end
function history_m2m_changed(sender; action = nothing, instance = nothing, reverse = false, pk_set = nothing, raw = false, kw...)
    (raw || HISTORY_OFF[] || instance === nothing || !history_enabled()) && return
    action in (:post_add, :post_remove, :post_clear) || return
    T = get(HISTORY_THROUGH, sender, nothing)
    T === nothing && return
    if !reverse
        skips_history(instance) || create_historical_record!(instance, "~")
    elseif pk_set !== nothing && !isempty(pk_set)          # (changed from the other side: a record of each object it touched)
        for o in filter(base_objects(T); pk__in = collect(pk_set))
            create_historical_record!(o, "~")
        end
    end
    nothing
end

"""
    skip_history_when_saving!(obj, skip = true) -> obj

Saves of `obj` (and changes to its recorded many-to-many fields) write no record until it's set back
(simple-history's `obj.skip_history_when_saving = True`).
"""
function skip_history_when_saving!(@nospecialize(obj::Model), skip::Bool = true)
    c = getfield(obj, :_cache)::Dict{Symbol,Any}
    skip ? (c[:skip_history_when_saving] = true) : delete!(c, :skip_history_when_saving)
    obj
end

"""
    save_without_historical_record!(obj; kw...) -> obj

`save!(obj; kw...)` without writing a record (simple-history's `save_without_historical_record`).
"""
function save_without_historical_record!(@nospecialize(obj::Model); kw...)
    had = skips_history(obj)
    skip_history_when_saving!(obj)
    try
        save!(obj; kw...)
    finally
        had || skip_history_when_saving!(obj, false)
    end
    obj
end

"""
    set_history_user!(obj, user) -> obj

The user the next records of `obj` name (simple-history's `obj._history_user`), whatever the request's.
"""
set_history_user!(@nospecialize(obj::Model), user) = (getfield(obj, :_cache)[:_history_user] = user; obj)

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
    update_change_reason!(obj, reason) -> the record

Give the latest record of `obj` as it is now (its fields' values) the reason `reason` (simple-history's
`update_change_reason`, for after the save).
"""
Base.@nospecializeinfer function update_change_reason!(@nospecialize(obj::Model), reason)
    T = concrete_model(typeof(obj))
    H = history_model(T)
    data = getfield(obj, :_data)::Dict{Symbol,Any}
    qs = history(obj)
    for f in modelmeta(H).fields
        f.name in (:history_object_id, :history_id, :history_date, :history_change_reason, :history_type, :history_user) && continue
        a = attname(f)
        (haskey(data, a) && findfield(modelmeta(T), f.name) !== nothing) || continue
        v = history_value(data[a])
        f.kind in (:float, :json) && continue          # (not compared: a float's rounding, a JSON value's form)
        qs = v === nothing ? filter(qs; (Symbol(a, "__isnull") => true,)...) : filter(qs; (a => v,)...)
    end
    h = first(order_by(qs, "-history_date", "-history_id"))
    h === nothing && throw(DoesNotExist(H, "no record of $(repr(obj)) as it is now"))
    h.history_change_reason = reason === nothing ? nothing : string(reason)
    not_recording(() -> save!(h; update_fields = [:history_change_reason]))
    h
end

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
own, or their defaults once it's deleted. `is_historic(obj)` is true for it, and `to_historic(obj)` is `h`. Its
recorded many-to-many fields (`m2m_fields`) are the record's rows: `obj.tags` lists the objects the record names
(those that still exist), without a query; its `HistoricForeignKey`s and their reverse sides are as they were
then too.
"""
Base.@nospecializeinfer function history_instance(@nospecialize(h::Model))
    obj = history_instance_bare(h)
    attach_m2m_history!(Any[obj], Any[h])
    obj
end
"The object as record `h` has it, without its many-to-many rows."
Base.@nospecializeinfer function history_instance_bare(@nospecialize(h::Model))
    H = typeof(h)
    T = history_source(H)
    hd = getfield(h, :_data)::Dict{Symbol,Any}
    obj = T()
    d = getfield(obj, :_data)::Dict{Symbol,Any}
    for f in all_fields(T)
        a = attname(f)
        haskey(hd, a) || continue
        v = hd[a]
        d[a] = f.kind in FILE_KINDS ? (v === nothing || v == "" ? empty_file(f) : file_from_db(f, string(v))) : v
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
Give the objects as their records `recs` have them (`history_instance`) their recorded many-to-many fields: each
field's objects, as the records' rows name them, prefetched (one query per field for them all).
"""
function attach_m2m_history!(objs::Vector{Any}, recs::Vector{Any})
    isempty(objs) && return objs
    T = history_source(typeof(recs[1]))
    for (n, _, HM, ofk, tf) in get(HISTORY_M2M, T, Any[])
        ta = attname(tf)
        rows = Dict{Any,Vector{Any}}()
        for x in order_by(filter(HM; history_id__in = Any[r.pk for r in recs]), "m2m_history_id")
            xd = getfield(x, :_data)::Dict{Symbol,Any}
            push!(get!(() -> Any[], rows, xd[:history_id]), xd[ta])
        end
        R = related_model(tf)
        ids = unique(Any[v for vs in values(rows) for v in vs if v !== nothing])
        key = something(fk_to_field(tf), :pk)
        found = isempty(ids) ? Dict{Any,Any}() :
                Dict{Any,Any}(getproperty(o, key) => o for o in filter(base_objects(R); (Symbol(key, "__in") => ids,)...))
        for (o, r) in zip(objs, recs)
            items = Any[found[v] for v in get(rows, r.pk, Any[]) if haskey(found, v)]
            getfield(o, :_cache)[n] = PrefetchedList(items)
        end
    end
    objs
end

"The time an object as it was is of: `as_of`'s date, else its record's (simple-history's `_as_of`)."
Base.@nospecializeinfer function historic_date(@nospecialize(obj::Model))
    c = getfield(obj, :_cache)::Dict{Symbol,Any}
    d = get(c, :_history_as_of, nothing)
    d === nothing ? c[:_history_record].history_date : d
end

"Whether `obj` is an object as a record had it (`history_instance`, `as_of`), not as it is (simple-history's `is_historic`)."
is_historic(@nospecialize(obj::Model)) = haskey(getfield(obj, :_cache)::Dict{Symbol,Any}, :_history_record)
"The record an object as it was (`history_instance`, `as_of`) comes from, or nothing (simple-history's `to_historic`)."
to_historic(@nospecialize(obj::Model)) = get(getfield(obj, :_cache)::Dict{Symbol,Any}, :_history_record, nothing)

"""
    revert!(h; reason = nothing) -> the object

Put the object back as record `h` has it, and save it (a new record, `"~"`, or `"+"` if it was deleted). Its
recorded many-to-many fields (`m2m_fields`) get the record's rows back too (rows naming an object that no
longer exists are left out), before the new record is written, so it has them.
"""
Base.@nospecializeinfer function revert!(@nospecialize(h::Model); reason = nothing)
    obj = history_instance_bare(h)
    c = getfield(obj, :_cache)::Dict{Symbol,Any}
    delete!(c, :_history_record)
    reason === nothing || set_change_reason!(obj, reason)
    T = concrete_model(typeof(obj))
    m2ms = get(HISTORY_M2M, T, Any[])
    isempty(m2ms) && (save!(obj); return obj)
    atomic() do
        existed = exists(filter(base_objects(T); pk = obj.pk))
        had = skips_history(obj)
        skip_history_when_saving!(obj)
        try
            save!(obj)
        finally
            had || skip_history_when_saving!(obj, false)
        end
        for (n, Th, HM, ofk, tf) in m2ms
            restore_m2m_rows!(obj, h, Th, HM, ofk)
            delete!(c, n)
        end
        had || (HISTORY_OFF[] || !history_enabled() || create_historical_record!(obj, existed ? "~" : "+"))
    end
    obj
end

"Replace `obj`'s rows of a recorded many-to-many field (through model `Th`) by record `h`'s copies (`HM` rows)."
Base.@nospecializeinfer function restore_m2m_rows!(@nospecialize(obj::Model), @nospecialize(h::Model), @nospecialize(Th::Type),
                                                   @nospecialize(HM::Type), ofk::Symbol)
    tm = modelmeta(Th)
    fks = [g for g in tm.fields if g.kind === :fk]
    rows = Any[]
    for x in order_by(filter(HM; history_id = h.pk), "m2m_history_id")
        xd = getfield(x, :_data)::Dict{Symbol,Any}
        r = Th()
        rd = getfield(r, :_data)::Dict{Symbol,Any}
        for g in tm.fields
            is_auto_field(g) && continue
            a = attname(g)
            haskey(xd, a) && (rd[a] = xd[a])
        end
        rd[ofk] = obj.pk
        # (a row naming an object deleted since can't come back)
        all(g -> (v = rd[attname(g)]; v === nothing || attname(g) === ofk ||
                  exists(filter(base_objects(related_model(g)); (something(fk_to_field(g), :pk) => v,)...))), fks) || continue
        push!(rows, r)
    end
    not_recording() do
        delete!(filter(base_objects(Th), Q(ofk => obj.pk)))
        isempty(rows) || bulk_create(Vector{Th}(rows); db = instance_db(obj))
    end
    nothing
end

"""
    as_of(Model, date) -> Vector       as_of(obj, date) -> the object as it was

The objects as they were at `date` (simple-history's `Model.history.as_of`): for each object, its last record
up to then, unless that was its deletion. Unsaved instances (`history_instance`), by primary key. For one object,
its last record up to then (`DoesNotExist` if it hadn't been created yet, or had been deleted).
"""
Base.@nospecializeinfer function as_of(@nospecialize(T::Type{<:Model}), date)
    latest = Dict{Any,Any}()
    for h in order_by(filter(history(T); history_date__lte = date), "history_date", "history_id")
        latest[record_pk(h)] = h
    end
    recs = Any[h for h in values(latest) if h.history_type != "-"]
    out = Any[history_instance_bare(h) for h in recs]
    attach_m2m_history!(out, recs)
    foreach(o -> getfield(o, :_cache)[:_history_as_of] = date, out)
    p = sortperm(out; by = o -> o.pk)
    out[p]
end
Base.@nospecializeinfer function as_of(@nospecialize(obj::Model), date)
    h = first(order_by(filter(history(obj); history_date__lte = date), "-history_date", "-history_id"))
    T = concrete_model(typeof(obj))
    h === nothing && throw(DoesNotExist(T, "$(repr(obj)): it had not yet been created"))
    h.history_type == "-" && throw(DoesNotExist(T, "$(repr(obj)): it had already been deleted"))
    o = history_instance(h)
    getfield(o, :_cache)[:_history_as_of] = date
    o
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
"A related object a record names that no longer exists (simple-history's `DeletedObject`), from `diff_against(...; foreign_keys_are_objs = true)`."
struct DeletedObject
    model::Any
    pk::Any
end
Base.show(io::IO, d::DeletedObject) = print(io, "Deleted '", modelmeta(d.model).verbose_name, "' (", d.pk, ")")
Base.:(==)(a::DeletedObject, b::DeletedObject) = a.model === b.model && isequal(a.pk, b.pk)

Base.@nospecializeinfer function related_or_deleted(@nospecialize(R::Type), id)
    id === nothing && return nothing
    o = first(filter(base_objects(R); pk = id))
    o === nothing ? DeletedObject(R, id) : o
end

"A record's copies of a recorded many-to-many field's rows: a `Dict` per row (the through model's fields), sorted."
Base.@nospecializeinfer function m2m_history_rows(@nospecialize(h::Model), @nospecialize(HM::Type), objs::Bool)
    rows = Dict{Symbol,Any}[]
    fs = [g for g in modelmeta(HM).fields if !(g.name in (:m2m_history_id, :history))]
    for x in filter(HM; history_id = h.pk)
        xd = getfield(x, :_data)::Dict{Symbol,Any}
        push!(rows, Dict{Symbol,Any}(g.name => (g.kind === :fk && objs ? related_or_deleted(related_model(g), xd[attname(g)]) : xd[attname(g)])
                                     for g in fs))
    end
    key(r) = [string(r[g.name] isa Model ? r[g.name].pk : r[g.name] isa DeletedObject ? r[g.name].pk : r[g.name]) for g in fs]
    sort!(rows; by = key)
end

"""
    diff_against(new, old; excluded_fields = [], included_fields = nothing, foreign_keys_are_objs = false) -> HistoryDelta

What changed from record `old` to record `new` (simple-history's `diff_against`): `delta.changes` (each a
`HistoryChange(field, old, new)`, with foreign keys as their stored keys, or with `foreign_keys_are_objs` their
objects, a `DeletedObject` for one that's gone) and `delta.changed_fields`. A recorded many-to-many field's change
is its rows, before and after: a vector of `Dict`s of the through model's fields.
"""
Base.@nospecializeinfer function diff_against(@nospecialize(new::Model), @nospecialize(old::Model); excluded_fields = (), included_fields = nothing,
                                              foreign_keys_are_objs::Bool = false)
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
        x, y = get(a, at, nothing), get(b, at, nothing)
        isequal(x, y) && continue
        if foreign_keys_are_objs && f.kind === :fk
            R = related_model(f)
            x, y = related_or_deleted(R, x), related_or_deleted(R, y)
        end
        push!(changes, HistoryChange(f.name, x, y))
    end
    for (n, _, HM, _) in get(HISTORY_M2M, T, Any[])
        (n in ex || (inc !== nothing && !(n in inc))) && continue
        x, y = m2m_history_rows(old, HM, false), m2m_history_rows(new, HM, false)
        x == y && continue
        foreign_keys_are_objs && (x = m2m_history_rows(old, HM, true); y = m2m_history_rows(new, HM, true))
        push!(changes, HistoryChange(n, x, y))
    end
    HistoryDelta(changes, [c.field for c in changes], new, old)
end

"""
    bulk_history_create(objs; history_type = "+", batch_size = nothing, user, reason, date) -> the records

A record of each object, inserted together (simple-history's `bulk_history_create`): no signals, no many-to-many
rows. An object's own `set_change_reason!` and `set_history_user!` come before `reason` and `user`.
"""
function bulk_history_create(objs::AbstractVector; history_type::AbstractString = "+", batch_size = nothing,
                             user = current_history_user(), reason = nothing, date = nothing)
    isempty(objs) && return Any[]
    d = something(date, timezone_now())
    recs = [build_historical_record(o, history_type; date = something(get(getfield(o, :_cache), :_history_date, nothing), d), user = user,
                                    reason = something(get(getfield(o, :_cache), :_change_reason, nothing), Some(reason))) for o in objs]
    H = typeof(recs[1])
    not_recording(() -> bulk_create(Vector{H}(recs); batch_size = batch_size))
    recs
end

"""
    bulk_create_with_history(objs; batch_size = nothing, user, reason, date) -> objs

`bulk_create`, then a `"+"` record of each object (simple-history's), in one transaction. The objects need their
keys back, so not on MySQL with automatic keys (give them keys yourself there). An object's own
`set_change_reason!` comes before `reason` (simple-history's `default_change_reason`).
"""
function bulk_create_with_history(objs::AbstractVector; batch_size = nothing, user = current_history_user(), reason = nothing, date = nothing)
    isempty(objs) && return objs
    atomic() do
        bulk_create(objs; batch_size = batch_size)
        any(o -> o.pk === nothing, objs) && throw(ArgumentError("bulk_create_with_history: the database didn't return the new keys"))
        history_enabled() && bulk_history_create(objs; history_type = "+", batch_size, user, reason, date)
    end
    objs
end

"""
    bulk_update_with_history(objs, fields; batch_size = nothing, user, reason, date) -> rows updated

`bulk_update(objs, fields)`, then a `"~"` record of each object (simple-history's), in one transaction. With no
`fields`, only the records.
"""
function bulk_update_with_history(objs::AbstractVector, fields; batch_size = nothing, user = current_history_user(), reason = nothing, date = nothing)
    isempty(objs) && return 0
    atomic() do
        n = isempty(fields) ? 0 : bulk_update(objs, fields; batch_size = batch_size)
        history_enabled() && bulk_history_create(objs; history_type = "~", batch_size, user, reason, date)
        n
    end
end

"""
After an undo (`undo_recorded!`): a record of each row of a model with a history it changed back (`"~"`) or
brought back (`"+"`), since its `update!` and `bulk_create` send no `post_save`. What it deletes is recorded by
`delete!` itself.
"""
function history_after_undo!(data)
    (isempty(HISTORY_MODELS) || HISTORY_OFF[] || !history_enabled()) && return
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
