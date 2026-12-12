# FakeQuerySet: a queryset over objects held in memory (django-modelcluster's queryset.py and utils.py) ----------------
#
# What a ParentalKey relation gives while its objects are in memory (`band.members` after `band.members = [...]`, or on
# an unsaved band): filter/exclude with the usual lookups (exact, iexact, contains, icontains, in, lt, lte, gt, gte,
# startswith, istartswith, endswith, iendswith, range, isnull, regex, iregex), `__` through foreign keys, the date
# parts (year, month, day, week, week_day, iso_week_day, iso_year, quarter, hour, minute, second, date, time), Q
# objects (&, |, ~, xor), order_by ("-field", "?", across foreign keys), get, first, last, count, exists, values,
# values_list, distinct, none, indexing (1-based, as Juango's querysets) and iteration.
#
#     fq = FakeQuerySet(Log, [Log(data = "a"), Log(data = "b")])
#     get(fq; data__startswith = "b")

"A lookup through a many-to-many relation, which a FakeQuerySet can't follow (modelcluster's ManyToManyTraversalError)."
struct ManyToManyTraversalError <: Exception
    msg::String
end
Base.showerror(io::IO, e::ManyToManyTraversalError) = print(io, "ManyToManyTraversalError: ", e.msg)
"A lookup reached a NULL relation before its last part (modelcluster's NullRelationshipValueEncountered)."
struct NullRelationshipValueEncountered <: Exception
    msg::String
end
Base.showerror(io::IO, e::NullRelationshipValueEncountered) = print(io, "NullRelationshipValueEncountered: ", e.msg)

const CLUSTER_TIME_PARTS = ("hour", "minute", "second")
const CLUSTER_DATE_PARTS = ("year", "iso_year", "month", "day", "week", "week_day", "iso_week_day", "quarter")
const CLUSTER_DATETIME_PARTS = ("date", "time", CLUSTER_TIME_PARTS..., CLUSTER_DATE_PARTS...)

"What one part of a lookup path names (modelcluster's get_model_field): a field, the key, a relation or a date part."
struct ClusterPathField
    kind::Symbol            # :id, :field, :fkid, :fk, :m2m, :reverse, :transform
    field::Any              # the Field (nothing for :id, :reverse, :transform)
    target::Any             # the related model (:fk, :m2m, :reverse)
    part::String            # the date part (:transform)
end

cluster_parts_for(@nospecialize(f)) = f isa Juango.Field ? (f.kind === :datetime ? CLUSTER_DATETIME_PARTS : f.kind === :date ? CLUSTER_DATE_PARTS :
                                                             f.kind === :time ? CLUSTER_TIME_PARTS : ()) : ()

"A field of the model or of its multi-table parents, by name or by column name (`band_id`)."
Base.@nospecializeinfer function cluster_find_field(@nospecialize(T::Type), s::Symbol)
    for f in all_fields(T)
        (f.name === s || attname(f) === s) && return f
    end
    nothing
end

Base.@nospecializeinfer function cluster_segment(@nospecialize(T::Type), seg::AbstractString)
    s = Symbol(seg)
    f = cluster_find_field(T, s)
    if f !== nothing
        f.kind === :fk && return s === attname(f) && s !== f.name ? ClusterPathField(:fkid, f, nothing, "") :
                                 ClusterPathField(:fk, f, Juango.related_model(f), "")
        return ClusterPathField(:field, f, nothing, "")
    end
    seg in ("id", "pk") && return ClusterPathField(:id, nothing, nothing, "")
    r = Juango.find_m2m(T, seg)
    r === nothing || return ClusterPathField(:m2m, r[2], r[3] ? Juango.related_model(r[2]) : r[2].model, "")
    for (rn, M, rf) in Juango.reverse_relations(T)
        (rn === s || Juango.reverse_query_name(rf, M) === s) && return ClusterPathField(rf.one_to_one ? :fk : :reverse, rf, M, "")
    end
    throw(Juango.FieldDoesNotExist("$(nameof(T)) has no field named '$seg'"))
end

"""
    cluster_model_field(Model, "a__b__c") -> ClusterPathField

The field a lookup path names, following foreign keys (and one-to-one relations) and ending perhaps in a date part.
A many-to-many on the way is a `ManyToManyTraversalError`; an unknown name a `FieldDoesNotExist`.
"""
Base.@nospecializeinfer function cluster_model_field(@nospecialize(T::Type), name::AbstractString)
    subject = T
    pf = nothing
    for seg in split(name, "__")
        if pf !== nothing
            if pf.kind === :m2m
                throw(ManyToManyTraversalError("The lookup '$name' from $(nameof(T)) cannot be replicated by modelcluster, because the " *
                    "'$seg' relationship from $(nameof(subject)) is a many-to-many, and traversal is only supported for one-to-one or many-to-one relationships."))
            elseif pf.kind in (:fk, :reverse)
                subject = pf.target
            elseif seg in cluster_parts_for(pf.field)
                return ClusterPathField(:transform, nothing, nothing, String(seg))
            else
                throw(Juango.FieldDoesNotExist("Failed attempting to traverse from $(nameof(subject)).$(pf.field === nothing ? "id" : pf.field.name) to '$seg'."))
            end
        end
        pf = cluster_segment(subject, seg)
    end
    pf
end

# --- values of in-memory objects --------------------------------------------------------------------------------

cluster_iso_year(d::Date) = Dates.year(d + Day(4 - Dates.dayofweek(d)))
function cluster_date_part(v, part::AbstractString)
    if v isa Juango.TimeZones.ZonedDateTime
        v = DateTime(v)
    end
    if v isa DateTime
        part == "date" && return Date(v)
        part == "time" && return Time(v)
    end
    if part in CLUSTER_TIME_PARTS
        part == "hour" && return Dates.hour(v)
        part == "minute" && return Dates.minute(v)
        return Dates.second(v)
    end
    d = Date(v)
    part == "year" && return Dates.year(d)
    part == "iso_year" && return cluster_iso_year(d)
    part == "month" && return Dates.month(d)
    part == "day" && return Dates.day(d)
    part == "week" && return Dates.week(d)
    part == "week_day" && return (w = Dates.dayofweek(d); w == 7 ? 1 : w + 1)
    part == "iso_week_day" && return Dates.dayofweek(d)
    part == "quarter" && return (Dates.month(d) - 1) ÷ 3 + 1
    throw(ArgumentError("Expression '$part' is not supported for $(repr(v))"))
end
cluster_date_parts(v) = v isa Union{DateTime,Juango.TimeZones.ZonedDateTime} ? CLUSTER_DATETIME_PARTS : v isa Date ? CLUSTER_DATE_PARTS :
                        v isa Time ? CLUSTER_TIME_PARTS : ()

"""
    cluster_value(obj, "a__b__c"; pk_only = false, missing_ok = false, null_ok = false)

A value reached from an object (modelcluster's extract_field_value): fields, related objects through foreign keys,
date parts. `pk_only` gives a related object's key; `missing_ok` gives `nothing` for an unknown name (else
`FieldDoesNotExist`); `null_ok` gives `nothing` when a relation on the way is NULL (else
`NullRelationshipValueEncountered`).
"""
function cluster_value(@nospecialize(obj), key::AbstractString; pk_only::Bool = false, missing_ok::Bool = false, null_ok::Bool = false)
    source = obj
    value = nothing
    segs = split(key, "__")
    for (i, seg) in enumerate(segs)
        s = Symbol(seg)
        if seg in cluster_date_parts(source)
            source = value = cluster_date_part(source, seg)
        elseif source isa Model && cluster_has_attr(typeof(source), s)
            f = s === :pk ? nothing : cluster_find_field(typeof(source), s)
            if pk_only && i == length(segs) && f !== nothing && f.kind === :fk && f.name === s
                # (a key's value without loading the object; an unsaved object assigned has none yet)
                value = getproperty(source, attname(f))
                return value
            end
            value = getproperty(source, s)
            if value === nothing && i < length(segs)
                null_ok && return nothing
                throw(NullRelationshipValueEncountered("'$key' cannot be reached for $(repr(obj)) because $(nameof(typeof(source))).$seg is null."))
            end
            source = value
        elseif missing_ok
            return nothing
        else
            throw(Juango.FieldDoesNotExist("'$seg' is not a valid field name for $(typeof(source))"))
        end
    end
    pk_only && value isa Model ? value.pk : value
end

"Whether `obj.name` is a field, the key or a relation of the model."
function cluster_has_attr(@nospecialize(T::Type), s::Symbol)
    (s === :pk || s === :id || cluster_find_field(T, s) !== nothing) && return true
    Juango.find_m2m(T, string(s)) !== nothing && return true
    any(r -> r[1] === s, Juango.reverse_relations(T))
end

"A value given to a lookup, as the field holds it (modelcluster's `field.to_python`): text made a number or a date."
function cluster_to_python(pf::ClusterPathField, @nospecialize(v))
    (v === nothing || v isa Model || !(v isa AbstractString)) && return v
    if pf.kind === :transform
        pf.part == "date" && return Date(v)
        pf.part == "time" && return Time(v)
        return parse(Int, strip(v))
    end
    k = pf.kind in (:id, :fkid, :fk) ? :int : pf.field === nothing ? :char : pf.field.kind
    t = strip(v)
    k in Juango.INT_KINDS && return something(tryparse(Int, t), v)
    k === :float && return something(tryparse(Float64, t), v)
    k === :decimal && return Juango.to_decimal(t)
    k === :bool && return lowercase(t) in ("true", "1", "t", "yes")
    k === :date && return Date(t)
    k === :datetime && return something(Juango.parse_aware_datetime(t), Some(DateTime(replace(t, ' ' => 'T'))))
    k === :time && return Time(t)
    v
end

# --- lookups ----------------------------------------------------------------------------------------------------

function cluster_get(obj, name)
    try
        return cluster_value(obj, name), true
    catch e
        e isa NullRelationshipValueEncountered || rethrow()
        return nothing, false
    end
end
cluster_upper(v) = uppercase(string(v))

function cluster_test(@nospecialize(T::Type), token::AbstractString, name::AbstractString, @nospecialize(value))
    if token == "exact"
        if value isa Model
            if value.pk === nothing        # an unsaved object: the same object
                return obj -> (x = cluster_get(obj, name); x[2] && x[1] === value)
            end
            return obj -> (x = cluster_get(obj, name); x[2] && x[1] isa Model && x[1].pk == value.pk &&
                                                       Juango.in_lineage(typeof(value), typeof(x[1])))
        end
        pf = cluster_model_field(T, name)
        tv = cluster_to_python(pf, value)
        if pf.kind === :fk && !(tv === nothing)        # a key's value given for a relation
            return obj -> (x = cluster_get(obj, name); x[2] && (x[1] isa Model ? x[1].pk == tv : isequal(x[1], tv)))
        end
        return obj -> (x = cluster_get(obj, name); x[2] && isequal(x[1], tv))
    elseif token in ("isnull", "regex", "iregex")
        if token == "isnull"
            return obj -> (x = cluster_get(obj, name); x[2] && (value ? x[1] === nothing : x[1] !== nothing))
        end
        re = token == "regex" ? Regex(value) : Regex(value, "i")
        return obj -> (x = cluster_get(obj, name); x[2] && x[1] !== nothing && occursin(re, string(x[1])))
    end
    pf = cluster_model_field(T, name)
    conv(v) = cluster_to_python(pf, v)
    if token == "iexact"
        m = conv(value)
        m === nothing && return obj -> (x = cluster_get(obj, name); x[2] && x[1] === nothing)
        mu = cluster_upper(m)
        return obj -> (x = cluster_get(obj, name); x[2] && x[1] !== nothing && cluster_upper(x[1]) == mu)
    elseif token == "in"
        vs = Set{Any}(conv(v) for v in value)
        return obj -> (x = cluster_get(obj, name); x[2] && (x[1] isa Model ? any(v -> v isa Model ? v == x[1] : v == x[1].pk, vs) : x[1] in vs))
    elseif token == "range"
        lo, hi = conv(value[1]), conv(value[2])
        return obj -> (x = cluster_get(obj, name); x[2] && x[1] !== nothing && x[1] >= lo && x[1] <= hi)
    end
    m = conv(value)
    op = token == "contains" ? ((v, m) -> occursin(m, v)) :
         token == "icontains" ? ((v, m) -> occursin(cluster_upper(m), cluster_upper(v))) :
         token == "lt" ? ((v, m) -> v < m) : token == "lte" ? ((v, m) -> v <= m) :
         token == "gt" ? ((v, m) -> v > m) : token == "gte" ? ((v, m) -> v >= m) :
         token == "startswith" ? ((v, m) -> startswith(v, m)) :
         token == "istartswith" ? ((v, m) -> startswith(cluster_upper(v), cluster_upper(m))) :
         token == "endswith" ? ((v, m) -> endswith(v, m)) :
         token == "iendswith" ? ((v, m) -> endswith(cluster_upper(v), cluster_upper(m))) :
         throw(ArgumentError("unsupported lookup '$token'"))
    obj -> (x = cluster_get(obj, name); x[2] && x[1] !== nothing && op(x[1], m))
end

const CLUSTER_LOOKUPS = ("exact", "iexact", "contains", "icontains", "lt", "lte", "gt", "gte", "in", "startswith", "istartswith",
                         "endswith", "iendswith", "range", "isnull", "regex", "iregex")

"A test for one lookup (`name__icontains = \"x\"`): the last part is a lookup only when the whole path isn't a field (`label__range`)."
function cluster_filter_test(@nospecialize(T::Type), key::AbstractString, @nospecialize(value))
    clauses = String.(split(key, "__"))
    found = try
        cluster_model_field(T, key)
        true
    catch e
        e isa Juango.FieldDoesNotExist || rethrow()
        false
    end
    token = !found && clauses[end] in CLUSTER_LOOKUPS ? pop!(clauses) : "exact"
    cluster_test(T, token, join(clauses, "__"), value)
end

function cluster_q_test(@nospecialize(T::Type), q::Q)
    tests = Any[]
    for ch in q.children
        if ch isa Q
            push!(tests, cluster_q_test(T, ch))
        elseif ch isa Pair
            push!(tests, cluster_filter_test(T, string(ch.first), ch.second))
        else
            throw(ArgumentError("a FakeQuerySet can't evaluate $(repr(ch))"))
        end
    end
    conn, neg = q.connector, q.negated
    function (obj)
        r = conn === :OR ? any(t -> t(obj), tests) : conn === :XOR ? isodd(count(t -> t(obj), tests)) : all(t -> t(obj), tests)
        neg ? !r : r
    end
end
function cluster_tests(@nospecialize(T::Type), qargs, kw)
    tests = Any[cluster_q_test(T, q) for q in qargs]
    for (k, v) in kw
        push!(tests, cluster_filter_test(T, string(k), v))
    end
    tests
end

# --- ordering -------------------------------------------------------------------------------------------------

cluster_lt(a, b) = a === nothing ? b !== nothing : b === nothing ? false : isless(a, b)

"""
    sort_by_fields!(items, fields)

Sort objects in place as `order_by(fields...)` would (modelcluster's sort_by_fields): `"name"`, `"-name"`, across
foreign keys (`"band__name"`), `"?"` for a random order; NULLs first, the sort stable.
"""
function sort_by_fields!(items::AbstractVector, fields)
    for key in Iterators.reverse(collect(fields))
        key = string(key)
        if key == "?"
            for i in length(items):-1:2          # (Fisher-Yates)
                j = rand(1:i)
                items[i], items[j] = items[j], items[i]
            end
            continue
        end
        rev = startswith(key, "-")
        k = rev ? key[2:end] : key
        ks = Any[cluster_value(x, k; pk_only = true, missing_ok = true, null_ok = true) for x in items]
        p = sortperm(ks; lt = cluster_lt, rev = rev, alg = MergeSort)
        items .= items[p]
    end
    items
end
"A model's Meta ordering, as field names."
cluster_ordering(@nospecialize(T::Type)) = String[string(o) for o in modelmeta(T).ordering if o isa AbstractString]
function sort_by_model_ordering!(@nospecialize(T::Type), items::AbstractVector)
    o = cluster_ordering(T)
    isempty(o) || length(items) < 2 || sort_by_fields!(items, o)
    items
end

# --- the queryset ----------------------------------------------------------------------------------------------

"""
    FakeQuerySet(Model, objects)

A queryset over objects in memory (modelcluster's FakeQuerySet), what a ParentalKey or ParentalManyToManyField
relation gives while it holds objects not saved yet. It answers `filter`, `exclude`, `get`, `order_by`, `first`,
`last`, `count`, `exists`, `values`, `values_list`, `distinct`, `none`, `prefetch_related`, indexing and iteration
without a query; `fq.model` is the model and `fq.results` the objects.
"""
struct FakeQuerySet
    model::Type
    results::Vector{Any}
    fields::Vector{String}     # values()/values_list() fields
    mode::Symbol               # :model, :dict (values), :tuple (values_list), :flat
end
Base.@nospecializeinfer FakeQuerySet(@nospecialize(T::Type), results) = FakeQuerySet(T, collect(Any, results), String[], :model)
cluster_clone(fq::FakeQuerySet, results = fq.results) = FakeQuerySet(fq.model, collect(Any, results), fq.fields, fq.mode)

function cluster_default_fields(@nospecialize(T::Type))
    out = Juango.natural_pk(T) ? String[] : ["id"]
    append!(out, [string(f.name) for f in Juango.all_fields(T)])
end
function cluster_row(fq::FakeQuerySet, @nospecialize(obj))
    fq.mode === :model && return obj
    names = isempty(fq.fields) ? cluster_default_fields(fq.model) : fq.fields
    val(n) = cluster_value(obj, n; pk_only = true, missing_ok = true, null_ok = true)
    fq.mode === :dict && return Dict{Symbol,Any}(Symbol(n) => val(n) for n in names)
    fq.mode === :flat && return val(names[1])
    Tuple(val(n) for n in names)
end

Base.length(fq::FakeQuerySet) = length(fq.results)
Base.isempty(fq::FakeQuerySet) = isempty(fq.results)
Base.count(fq::FakeQuerySet) = length(fq.results)
Juango.exists(fq::FakeQuerySet) = !isempty(fq.results)
Base.iterate(fq::FakeQuerySet, i = 1) = i > length(fq.results) ? nothing : (cluster_row(fq, fq.results[i]), i + 1)
Base.eltype(::Type{FakeQuerySet}) = Any
Base.getindex(fq::FakeQuerySet, i::Integer) = cluster_row(fq, fq.results[i])
Base.getindex(fq::FakeQuerySet, r::AbstractVector{<:Integer}) = Any[cluster_row(fq, x) for x in fq.results[r]]
Base.firstindex(fq::FakeQuerySet) = 1
Base.lastindex(fq::FakeQuerySet) = length(fq.results)
Base.first(fq::FakeQuerySet) = isempty(fq.results) ? nothing : cluster_row(fq, fq.results[1])
Base.last(fq::FakeQuerySet) = isempty(fq.results) ? nothing : cluster_row(fq, fq.results[end])
Base.in(@nospecialize(x), fq::FakeQuerySet) = any(r -> r == x, fq)
Base.contains(fq::FakeQuerySet, @nospecialize(x::Model)) = x in fq
Base.reverse(fq::FakeQuerySet) = cluster_clone(fq, reverse(fq.results))
Juango.to_iterable(fq::FakeQuerySet) = collect(fq)

Base.filter(fq::FakeQuerySet, qargs::Q...; kw...) =
    (ts = cluster_tests(fq.model, qargs, kw); cluster_clone(fq, Any[x for x in fq.results if all(t -> t(x), ts)]))
Juango.exclude(fq::FakeQuerySet, qargs::Q...; kw...) =
    (ts = cluster_tests(fq.model, qargs, kw); cluster_clone(fq, Any[x for x in fq.results if !all(t -> t(x), ts)]))
function Base.get(fq::FakeQuerySet, qargs::Q...; kw...)
    c = filter(fq, qargs...; kw...)
    desc = join(["$k=$(repr(v))" for (k, v) in kw], ", ")
    n = length(c.results)
    n == 0 && throw(DoesNotExist(fq.model, desc))
    n > 1 && throw(Juango.MultipleObjectsReturned(fq.model, desc))
    first(c)
end
Juango.order_by(fq::FakeQuerySet, fields::Union{AbstractString,Symbol}...) = cluster_clone(fq, sort_by_fields!(copy(fq.results), fields))
Juango.none(fq::FakeQuerySet) = cluster_clone(fq, Any[])
Juango.select_related(fq::FakeQuerySet, paths...) = fq
Base.only(fq::FakeQuerySet, f::Union{Symbol,AbstractString,Nothing}, fields::Union{Symbol,AbstractString,Nothing}...) = fq
Juango.defer(fq::FakeQuerySet, fields...) = fq
"Load relations of the objects in memory (`prefetch_related(person.houses, \"main_room\")`), as a queryset's would."
function Juango.prefetch_related(fq::FakeQuerySet, lookups...)
    isempty(fq.results) || Juango.prefetch_related_objects(fq.results, lookups...)
    fq
end
function Base.values(fq::FakeQuerySet, fields::Union{Symbol,AbstractString}...)
    fs = String[string(f) for f in fields]
    foreach(f -> cluster_model_field(fq.model, f), fs)          # (unknown names refused now, as modelcluster)
    FakeQuerySet(fq.model, fq.results, fs, :dict)
end
function Juango.values_list(fq::FakeQuerySet, fields::Union{Symbol,AbstractString}...; flat::Bool = false, named::Bool = false)
    fs = String[string(f) for f in fields]
    foreach(f -> cluster_model_field(fq.model, f), fs)
    flat && length(fs) > 1 && throw(ArgumentError("'flat' is not valid when values_list is called with more than one field."))
    flat && isempty(fs) && (fs = ["id"])
    FakeQuerySet(fq.model, fq.results, fs, flat ? :flat : :tuple)
end
function Juango.distinct(fq::FakeQuerySet, fields::Union{Symbol,AbstractString}...)
    fs = isempty(fields) ? String[string(f.name) for f in Juango.all_fields(fq.model) if !f.primary_key] : String[string(f) for f in fields]
    seen = Set{Any}()
    out = Any[]
    for x in fq.results
        k = Tuple(string(cluster_value(x, f)) for f in fs)
        k in seen && continue
        push!(seen, k)
        push!(out, x)
    end
    cluster_clone(fq, out)
end
Juango.get_queryset(fq::FakeQuerySet) = fq

Juango.tattr(fq::FakeQuerySet, ::Val{:all}) = fq
Juango.tattr(fq::FakeQuerySet, ::Val{:count}) = count(fq)
Juango.tattr(fq::FakeQuerySet, ::Val{:first}) = first(fq)
Juango.tattr(fq::FakeQuerySet, ::Val{:last}) = last(fq)
Juango.tattr(fq::FakeQuerySet, ::Val{:exists}) = exists(fq)
Juango.tattr(fq::FakeQuerySet, ::Val{:length}) = length(fq)

Base.show(io::IO, fq::FakeQuerySet) = print(io, "<FakeQuerySet{", nameof(fq.model), "} ", repr(collect(fq)), ">")
