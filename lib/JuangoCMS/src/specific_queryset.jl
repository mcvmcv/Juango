# --- specific querysets (Wagtail's SpecificQuerySetMixin, SpecificIterable and DeferredSpecificIterable) ---------------
# `specific(qs)` is lazy, as Wagtail's `qs.specific()`: a SpecificQuerySet, which can be filtered, ordered and sliced
# further, and is read when first used (then kept). It reads the queryset (one query) and then each specific type's rows
# (one query per type); `defer = true` reads only the queryset and makes each page its own type with the type's own
# fields deferred. `select_related`/`prefetch_related(...; for_specific_subqueries = true)` apply to the per-type queries
# and `defer_streamfields` leaves StreamFields out of them.

"""
    SpecificQuerySet

What `specific(qs)` and `defer_streamfields(qs)` give (Wagtail's PageQuerySet after `.specific()`): a lazy queryset whose
objects are each of its own type. Chain it as a queryset (`filter`, `exclude`, `order_by`, `annotate`, `qs[1:3]`, `live`,
`child_of`, ...); use it as a vector (iterate it, `length`, `sv[1]`, `collect`), which reads it once. `count`, `exists`,
`first` and `get` query as on the queryset.
"""
mutable struct SpecificQuerySet <: AbstractVector{Any}
    qs::QuerySet
    mode::Symbol                         # :specific, :deferred (specific(qs; defer = true)), :generic (defer_streamfields only)
    defer_streamfields::Bool
    select_related::Vector{Any}          # for the specific types' queries
    prefetch_related::Vector{Any}
    result::Union{Nothing,Vector{Any}}
end
SpecificQuerySet(qs::QuerySet, mode::Symbol) = SpecificQuerySet(qs, mode, false, Any[], Any[], nothing)
"The same specific queryset over another queryset (not read yet)."
spec_chain(sq::SpecificQuerySet, qs::QuerySet = sq.qs; mode = sq.mode, defer_streamfields = sq.defer_streamfields,
           select_related = sq.select_related, prefetch_related = sq.prefetch_related) =
    SpecificQuerySet(qs, mode, defer_streamfields, copy(select_related), copy(prefetch_related), nothing)

"""
    specific(qs; defer = false) -> SpecificQuerySet

The queryset's objects each as its own type, lazily (Wagtail's `qs.specific(defer=...)`): reading it takes one query,
then one per specific type among the rows. With `defer = true` only the one query: each object is its own type with its
type's own fields deferred (loaded, one query, when one is read).
"""
specific(@nospecialize(qs::QuerySet); defer::Bool = false) = SpecificQuerySet(qs, defer ? :deferred : :specific)
specific(sq::SpecificQuerySet; defer::Bool = false) = spec_chain(sq; mode = defer ? :deferred : :specific)
"Whether a queryset gives its objects as their own types (Wagtail's `is_specific`)."
is_specific(sq::SpecificQuerySet) = sq.mode !== :generic
is_specific(@nospecialize(qs::QuerySet)) = false

"A model's StreamFields' names (Wagtail's `get_streamfield_names`)."
streamfield_names(@nospecialize(T::Type)) = Symbol[f.name for f in all_fields(T) if f.kind === :streamfield]
defer_streamfields_of(@nospecialize(qs::QuerySet)) = (ns = streamfield_names(Juango.model_of(qs)); isempty(ns) ? qs : Juango.defer(qs, ns...))

"""
    defer_streamfields(qs)

The queryset without its StreamFields' values (loaded when read), and so the specific types' queries after `specific`
(Wagtail's `defer_streamfields`): for listing many pages whose bodies won't be shown.
"""
defer_streamfields(@nospecialize(qs::QuerySet)) = (sq = SpecificQuerySet(defer_streamfields_of(qs), :generic); sq.defer_streamfields = true; sq)
defer_streamfields(sq::SpecificQuerySet) = spec_chain(sq, defer_streamfields_of(sq.qs); defer_streamfields = true)

# --- reading it -------------------------------------------------------------------------------------------------------

"The specific objects of these generic ones, in their order: one query per specific type (Wagtail's SpecificIterable)."
function specific_objects(sq::SpecificQuerySet, rows::Vector)
    sq.mode === :generic && return Any[r for r in rows]
    sq.mode === :deferred && return Any[spec_copy_extra!(specific_deferred(r), r, spec_annotation_names(sq.qs)) for r in rows]
    bytype = Dict{Any,Vector{Any}}()
    for p in rows
        C = something(specific_class(p), typeof(p))
        C === typeof(p) || push!(get!(bytype, C, Any[]), p.id)
    end
    loaded = Dict{Any,Any}()
    for (C, ids) in bytype
        items = filter(base_objects(C); id__in = ids)
        isempty(sq.select_related) || (items = Juango.select_related(items, sq.select_related...))
        isempty(sq.prefetch_related) || (items = Juango.prefetch_related(items, sq.prefetch_related...))
        sq.defer_streamfields && (items = defer_streamfields_of(items))
        for o in items
            loaded[o.id] = o
        end
    end
    missing_rows = [p for p in rows if !(typeof(p) === something(specific_class(p), typeof(p))) && !haskey(loaded, p.id)]
    isempty(missing_rows) ||
        @warn "Specific versions of the following items could not be found. This is most likely because a database migration has removed the relevant table or record since the item was created: $([(id = p.id, title = hasproperty(p, :title) ? p.title : string(p)) for p in missing_rows])"
    out = Any[]
    names = spec_annotation_names(sq.qs)
    for p in rows
        o = get(loaded, p.id, p)
        o === p || spec_copy_extra!(o, p, names)
        push!(out, o)
    end
    out
end
"The names of a queryset's annotations (not its aliases), which its objects carry."
spec_annotation_names(@nospecialize(qs::QuerySet)) = Symbol[k for (k, _) in qs.annotations if !(k in qs.aliases)]
"An object's annotations (`annotate`'s values) given to its specific object."
function spec_copy_extra!(@nospecialize(o::Model), @nospecialize(p::Model), names)
    src, dst = getfield(p, :_data)::Dict{Symbol,Any}, getfield(o, :_data)::Dict{Symbol,Any}     # (where a queryset puts them)
    for k in names
        haskey(src, k) && (dst[k] = src[k])
    end
    o
end

"""
    specific_deferred(page)

The page as its own type without another query (Wagtail's `specific_deferred`): its type's own fields are deferred,
loaded (one query) when one is read. Remembered on the page, as `specific(page)` is.
"""
function specific_deferred(@nospecialize(page::Model))
    C = specific_class(page)
    if C === nothing
        @warn "A specific version of the following object could not be returned because the specific model is not present on the active branch: <$(nameof(typeof(page))) id='$(page.id)'>"
        return page
    end
    typeof(page) === C && return page
    cache = instance_cache(page)
    haskey(cache, :_cms_specific_deferred) && return cache[:_cms_specific_deferred]
    keep = Set{Symbol}(attname(f) for f in all_fields(C))
    data = Dict{Symbol,Any}(k => v for (k, v) in getfield(page, :_data)::Dict{Symbol,Any} if k === :id || k in keep)
    o = C(data, Dict{Symbol,Any}())
    Juango.set_instance_db!(o, Juango.instance_db(page))
    instance_cache(o)[:_cms_specific_class] = C
    cache[:_cms_specific_deferred] = o
end
Juango.tattr(::Type{Page}, page, ::Val{:specific_deferred}) = specific_deferred(page)

function spec_result(sq::SpecificQuerySet)
    r = sq.result
    r === nothing || return r
    r = specific_objects(sq, collect(sq.qs))
    sq.result = r
    r
end
Base.size(sq::SpecificQuerySet) = (length(spec_result(sq)),)
Base.getindex(sq::SpecificQuerySet, i::Int) = spec_result(sq)[i]
Base.IndexStyle(::Type{SpecificQuerySet}) = IndexLinear()
Base.iterate(sq::SpecificQuerySet, i::Int = 1) = (r = spec_result(sq); i > length(r) ? nothing : (r[i], i + 1))
Base.collect(sq::SpecificQuerySet) = copy(spec_result(sq))
Base.isempty(sq::SpecificQuerySet) = sq.result === nothing ? !exists(sq.qs) : isempty(sq.result)
"A slice: a queryset of those rows (one LIMIT/OFFSET query), or of what's read already."
Base.getindex(sq::SpecificQuerySet, r::AbstractUnitRange{<:Integer}) =
    sq.result === nothing ? spec_chain(sq, sq.qs[r]) : sq.result[r]
Base.show(io::IO, sq::SpecificQuerySet) = print(io, "SpecificQuerySet(", sq.result === nothing ? "not read" : "$(length(sq.result)) objects", ")")
Base.show(io::IO, ::MIME"text/plain", sq::SpecificQuerySet) = show(io, sq)

"""
    iterator(sq; chunk_size = nothing)

The specific objects read a chunk at a time (Wagtail's `.specific().iterator(chunk_size)`): each chunk of `chunk_size`
rows (2000 when not given) takes one query per specific type in it.
"""
Juango.iterator(sq::SpecificQuerySet; chunk_size::Union{Nothing,Integer} = nothing) =
    SpecificChunkIterator(sq, Juango.iterator(sq.qs; chunk_size = chunk_size), Int(something(chunk_size, 2000)))
struct SpecificChunkIterator
    sq::SpecificQuerySet
    inner::Any
    chunk_size::Int
end
Base.IteratorSize(::Type{SpecificChunkIterator}) = Base.SizeUnknown()
Base.eltype(::Type{SpecificChunkIterator}) = Any
# (state: the inner iterator's state (nothing before the first row, :done after the last), the chunk, the position in it)
function Base.iterate(it::SpecificChunkIterator, state = (nothing, Any[], 1))
    inner, chunk, i = state
    i <= length(chunk) && return (chunk[i], (inner, chunk, i + 1))
    inner === :done && return nothing
    rows = Any[]
    while length(rows) < it.chunk_size
        r = inner === nothing ? iterate(it.inner) : iterate(it.inner, inner)
        if r === nothing
            inner = :done
            break
        end
        push!(rows, r[1])
        inner = r[2]
    end
    isempty(rows) && return nothing
    chunk = specific_objects(it.sq, rows)
    (chunk[1], (inner, chunk, 2))
end

# --- as a queryset: chained calls apply to the queryset, keeping the specific options ------------------------------------

Base.filter(sq::SpecificQuerySet, qargs::Union{Q,Juango.Expression}...; kw...) = spec_chain(sq, filter(sq.qs, qargs...; kw...))
Juango.exclude(sq::SpecificQuerySet, qargs::Union{Q,Juango.Expression}...; kw...) = spec_chain(sq, exclude(sq.qs, qargs...; kw...))
Juango.order_by(sq::SpecificQuerySet, fields...) = spec_chain(sq, order_by(sq.qs, fields...))
Juango.annotate(sq::SpecificQuerySet, args...; kw...) = spec_chain(sq, Juango.annotate(sq.qs, args...; kw...))
Juango.alias(sq::SpecificQuerySet; kw...) = spec_chain(sq, Juango.alias(sq.qs; kw...))
Juango.defer(sq::SpecificQuerySet, fields...) = spec_chain(sq, Juango.defer(sq.qs, fields...))
Juango.distinct(sq::SpecificQuerySet, fields::Union{Symbol,AbstractString}...) = spec_chain(sq, Juango.distinct(sq.qs, fields...))
Juango.none(sq::SpecificQuerySet) = spec_chain(sq, Juango.none(sq.qs))
Base.reverse(sq::SpecificQuerySet) = spec_chain(sq, reverse(sq.qs))
Juango.using_db(sq::SpecificQuerySet, alias) = spec_chain(sq, Juango.using_db(sq.qs, alias))
Juango.live(sq::SpecificQuerySet) = filter(sq, live_q())
pages_of(sq::SpecificQuerySet) = sq
"""
    select_related(sq, fields...; for_specific_subqueries = false)

On a specific queryset, `for_specific_subqueries = true` follows these foreign keys in each specific type's query (Wagtail's):
they must be on every type among the rows. `select_related(sq, nothing; for_specific_subqueries = true)` clears them.
"""
function Juango.select_related(sq::SpecificQuerySet, fields...; for_specific_subqueries::Bool = false)
    for_specific_subqueries || return spec_chain(sq, Juango.select_related(sq.qs, fields...))
    isempty(fields) && throw(ArgumentError("'fields' must be specified when calling select_related() with for_specific_subqueries=true"))
    fields == (nothing,) && return spec_chain(sq; select_related = Any[])
    spec_chain(sq; select_related = vcat(sq.select_related, Any[fields...]))
end
"""
    prefetch_related(sq, lookups...; for_specific_subqueries = false)

On a specific queryset, `for_specific_subqueries = true` prefetches these with each specific type's query (Wagtail's);
`prefetch_related(sq, nothing; for_specific_subqueries = true)` clears them.
"""
function Juango.prefetch_related(sq::SpecificQuerySet, lookups...; for_specific_subqueries::Bool = false)
    for_specific_subqueries || return spec_chain(sq, Juango.prefetch_related(sq.qs, lookups...))
    isempty(lookups) && throw(ArgumentError("'lookups' must be provided when calling prefetch_related() with for_specific_subqueries=true"))
    lookups == (nothing,) && return spec_chain(sq; prefetch_related = Any[])
    spec_chain(sq; prefetch_related = vcat(sq.prefetch_related, Any[lookups...]))
end

Base.count(sq::SpecificQuerySet) = sq.result === nothing ? count(sq.qs) : length(sq.result)
Juango.exists(sq::SpecificQuerySet) = sq.result === nothing ? exists(sq.qs) : !isempty(sq.result)
"The first object (as its own type), or nothing: one row read, as a queryset's `first`."
function Base.first(sq::SpecificQuerySet)
    sq.result === nothing || return isempty(sq.result) ? nothing : sq.result[1]
    o = first(sq.qs)
    o === nothing ? nothing : specific_objects(sq, Any[o])[1]
end
function Base.last(sq::SpecificQuerySet)
    sq.result === nothing || return isempty(sq.result) ? nothing : sq.result[end]
    o = last(sq.qs)
    o === nothing ? nothing : specific_objects(sq, Any[o])[1]
end
Base.get(sq::SpecificQuerySet, qargs::Union{Q,Juango.Expression}...; kw...) = specific_objects(sq, Any[get(sq.qs, qargs...; kw...)])[1]
Juango.values_list(sq::SpecificQuerySet, args...; kw...) = Juango.values_list(sq.qs, args...; kw...)
Base.values(sq::SpecificQuerySet, fields::Union{Symbol,AbstractString}...) = values(sq.qs, fields...)
Juango.tattr(sq::SpecificQuerySet, ::Val{:all}) = sq
Juango.tattr(sq::SpecificQuerySet, ::Val{:count}) = count(sq)
