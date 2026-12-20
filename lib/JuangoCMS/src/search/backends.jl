# Search backends (Wagtail's wagtail.search.backends, now django-modelsearch's): `search` and `autocomplete`, their
# checks of the queryset searched, the results, and the backends' choice from the `WAGTAILSEARCH_BACKENDS` setting.
#
#     WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database"))     # the default
#     search(objects(BlogPage), "moon ponies"; operator = "or")                     # SearchResults
#     search(get_search_backend(), "moon", filter(objects(BlogPage); live = true); fields = ["title"])
#     JuangoCMS.autocomplete(objects(BlogPage), "moo")
#
# The "database" backend is the database's own full-text search when the "cmssearch" app (its index table) is
# installed: SQLite's FTS5, PostgreSQL's tsvectors, MySQL's FULLTEXT indexes. Without it, and with "database.fallback",
# it's the fallback backend, which matches the model's own search fields with `icontains`.

"An unknown search backend (Wagtail's `InvalidSearchBackendError`, an ImproperlyConfigured)."
struct InvalidSearchBackendError <: Exception
    msg::String
end
Base.showerror(io::IO, e::InvalidSearchBackendError) = print(io, "InvalidSearchBackendError: ", e.msg)

"A search that names a field its model's search fields don't have (Wagtail's `FieldError`): the supertype of `SearchFieldError`, `FilterFieldError` and `OrderByFieldError`."
abstract type IndexFieldError <: Exception end
"`fields` naming a field that isn't a `SearchField`."
struct SearchFieldError <: IndexFieldError
    msg::String
    field_name::Any
end
"The queryset filtering on a field that isn't a `FilterField` (or through a relation without `RelatedFields`)."
struct FilterFieldError <: IndexFieldError
    msg::String
    field_name::Any
end
"The queryset ordered by a field that isn't a `FilterField`."
struct OrderByFieldError <: IndexFieldError
    msg::String
    field_name::Any
end
"A filter the search can't apply (Wagtail's `FilterError`)."
struct FilterError <: Exception
    msg::String
end
Base.showerror(io::IO, e::IndexFieldError) = print(io, nameof(typeof(e)), ": ", e.msg)
Base.showerror(io::IO, e::FilterError) = print(io, "FilterError: ", e.msg)

"""
The supertype of search backends: `search`, `autocomplete` and the index they keep (`add_object!`, `add_bulk!`,
`delete_object!`, `refresh_indexes!`, `reset_indexes!`). A backend of your own is a subtype with these methods,
named in `WAGTAILSEARCH_BACKENDS` by a function of the params that makes it (`"BACKEND" => params -> MyBackend(params)`).
"""
abstract type SearchBackend end

# --- the setting and the choice of backend ------------------------------------------------------------------------

"`WAGTAILSEARCH_BACKENDS` (else `MODELSEARCH_BACKENDS`), with \"default\" always there (the database backend, unless set)."
function search_backend_config()
    # (WAGTAILSEARCH_BACKENDS, else django-modelsearch's MODELSEARCH_BACKENDS: Wagtail's search is modelsearch's)
    conf = get(Juango.settings, :WAGTAILSEARCH_BACKENDS, nothing)
    conf === nothing && (conf = get(Juango.settings, :MODELSEARCH_BACKENDS, nothing))
    d = Dict{String,Any}()
    conf === nothing || for (k, v) in conf
        d[string(k)] = Dict{String,Any}(string(a) => b for (a, b) in v)
    end
    haskey(d, "default") || (d["default"] = Dict{String,Any}("BACKEND" => "database"))
    d
end

const SEARCH_BACKEND_PREFIXES = ("wagtail.search.backends.", "modelsearch.backends.")

"""
The backend a `BACKEND` names: "database" (the database's own, see above), "database.fallback", "database.sqlite",
"database.postgres", "database.mysql" (Wagtail's dotted paths too: "wagtail.search.backends.database.fallback", ...),
or a function of the params that makes one.
"""
function search_backend_constructor(name)
    name isa AbstractString || return name
    s = String(name)
    for p in SEARCH_BACKEND_PREFIXES
        startswith(s, p) && (s = s[length(p)+1:end])
    end
    s = replace(s, r"\.SearchBackend$" => "", r"\.(sqlite|postgres|mysql)\.(sqlite|postgres|mysql)$" => s".\1")
    s == "database" && return database_search_backend
    s in ("database.fallback", "fallback") && return params -> DatabaseSearchBackend(params)
    s in ("database.sqlite", "sqlite") && return params -> SQLiteSearchBackend(params)
    s in ("database.postgres", "postgres") && return params -> PostgresSearchBackend(params)
    s in ("database.mysql", "mysql") && return params -> MySQLSearchBackend(params)
    nothing
end

"""
The "database" backend for the database in use: PostgreSQL's, MySQL's or SQLite's full-text search when the
"cmssearch" app (the index) is installed, else the fallback (Wagtail's `backends.database.SearchBackend`).
"""
function database_search_backend(params)
    Juango.is_installed("cmssearch") || return DatabaseSearchBackend(params)
    b = Juango.backend()
    b isa Juango.PostgresBackend && return PostgresSearchBackend(params)
    b isa Juango.MySQLBackend && return MySQLSearchBackend(params)
    b isa Juango.SQLiteBackend && return SQLiteSearchBackend(params)
    DatabaseSearchBackend(params)
end

"""
    get_search_backend(backend = "default"; params...)

The search backend of that name in `WAGTAILSEARCH_BACKENDS` (its options, but `BACKEND`, and `params` given to it),
or of that `BACKEND` name itself. An unknown one is an `InvalidSearchBackendError`.
"""
function get_search_backend(backend = "default"; kw...)
    backend isa SearchBackend && return backend
    conf = search_backend_config()
    name = backend isa AbstractString ? String(backend) : backend
    if haskey(conf, name)
        params = copy(conf[name])
        for (k, v) in kw
            params[string(k)] = v
        end
        ctor_name = pop!(params, "BACKEND")
    else
        params = Dict{String,Any}(string(k) => v for (k, v) in kw)
        ctor_name = name
    end
    ctor = search_backend_constructor(ctor_name)
    ctor === nothing && throw(InvalidSearchBackendError("Could not find backend '$ctor_name'"))
    ctor(params)
end

"Each configured backend with its name (those that update automatically, `AUTO_UPDATE` not false, with `with_auto_update`)."
function get_search_backends_with_name(; with_auto_update::Bool = false)
    out = Tuple{String,Any}[]
    for (name, params) in sort!(collect(search_backend_config()); by = p -> (p.first != "default", p.first))
        with_auto_update && get(params, "AUTO_UPDATE", true) === false && continue
        push!(out, (name, get_search_backend(name)))
    end
    out
end
"The configured backends (those that update automatically, with `with_auto_update`)."
get_search_backends(; with_auto_update::Bool = false) = Any[b for (_, b) in get_search_backends_with_name(; with_auto_update)]

# --- the index a backend keeps ------------------------------------------------------------------------------------

"A backend's index (Wagtail's `BaseIndex`): the database backends keep one for every model."
struct SearchIndex
    backend::Any
end
Base.show(io::IO, ::SearchIndex) = print(io, "default")
index_key(::SearchIndex) = "default"

"Whether the backend keeps an index that saves and deletes update (the fallback searches the tables themselves)."
needs_indexing(@nospecialize(b::SearchBackend)) = true
"The backend's index for the model."
get_index_for_model(@nospecialize(b::SearchBackend), @nospecialize(T)) = SearchIndex(b)
"Index the object (`add` in Wagtail)."
add_object!(@nospecialize(b::SearchBackend), @nospecialize(obj)) = add_item!(get_index_for_model(b, typeof(obj)), obj)
"Index these objects of model `T` (`add_bulk`)."
add_bulk!(@nospecialize(b::SearchBackend), @nospecialize(T), objs) = add_items!(get_index_for_model(b, T), T, collect(Any, objs))
"Take the object out of the index (`delete`)."
delete_object!(@nospecialize(b::SearchBackend), @nospecialize(obj)) = delete_item!(get_index_for_model(b, typeof(obj)), obj)
"The backend's indexes (one per index key, over the indexed models)."
function all_indexes(@nospecialize(b::SearchBackend))
    seen = Set{Any}()
    out = Any[]
    for T in get_indexed_models()
        idx = get_index_for_model(b, T)
        index_key(idx) in seen && continue
        push!(seen, index_key(idx))
        push!(out, idx)
    end
    out
end
"Make recent changes visible to searches (a no-op for the database backends)."
refresh_indexes!(@nospecialize(b::SearchBackend)) = foreach(refresh_index!, all_indexes(b))
"Empty the backend's indexes."
reset_indexes!(@nospecialize(b::SearchBackend)) = foreach(reset_index!, all_indexes(b))

add_model!(idx::SearchIndex, @nospecialize(T)) = nothing
refresh_index!(idx::SearchIndex) = nothing
reset_index!(idx::SearchIndex) = index_reset!(idx.backend)
add_item!(idx::SearchIndex, @nospecialize(obj)) = add_items!(idx, typeof(obj), Any[obj])
add_items!(idx::SearchIndex, @nospecialize(T), objs) = index_add_items!(idx.backend, T, objs)
delete_item!(idx::SearchIndex, @nospecialize(obj)) = index_delete_item!(idx.backend, obj)
index_reset!(@nospecialize(b::SearchBackend)) = nothing
index_add_items!(@nospecialize(b::SearchBackend), @nospecialize(T), objs) = nothing
index_delete_item!(@nospecialize(b::SearchBackend), @nospecialize(obj)) = nothing
"Optimize the backend's index after many changes (database.jl's, on MySQL): whether it did."
optimize_index!(@nospecialize(b::SearchBackend); only_if_needed::Bool = false) = false

"""
The rebuilder `update_index` uses for an index (`start_rebuild!` gives the index to fill, `finish_rebuild!` ends it),
or `nothing`: the backend needs no rebuilding.
"""
rebuilder(@nospecialize(b::SearchBackend), idx) = nothing
"Clean up after a rebuild that failed (`start_rebuild!` called, `finish_rebuild!` not reached)."
abort_rebuild!(@nospecialize(r)) = nothing
"Whether `update_index` rebuilds the backend's index in a transaction (`ATOMIC_REBUILD`, default true)."
atomic_rebuild(@nospecialize(b::SearchBackend)) = false

# --- the query and its checks (Wagtail's BaseSearchQueryCompiler) ------------------------------------------------

"A search's query, the queryset it searches, and its options."
struct SearchQueryCompiler
    autocomplete::Bool
    queryset::QuerySet
    query::BaseSearchQuery
    fields::Union{Nothing,Vector{String}}
    order_by_relevance::Bool
end
Base.@nospecializeinfer function SearchQueryCompiler(b, autocomplete::Bool, @nospecialize(qs::QuerySet), query; fields = nothing,
                                                     operator = nothing, order_by_relevance::Bool = true)
    if query === nothing
        @warn "Querying `None` is deprecated, use `MATCH_ALL` instead." _group = :deprecation
        query = MATCH_ALL
    elseif query isa AbstractString
        query = PlainText(query; operator = something(operator, default_operator(b)))
    end
    SearchQueryCompiler(autocomplete, qs, query, fields === nothing ? nothing : String[string(f) for f in fields], order_by_relevance)
end
"The operator between the words of a query given as text (\"and\" for the database backends)."
default_operator(@nospecialize(b)) = "and"
"Whether the backend takes `order_by` expressions (`F(:x)` with nulls first...) on a search's queryset, not only field names."
handles_order_by_expressions(@nospecialize(b)) = true

const SEARCH_DATE_TRANSFORMS = Set(["year", "month", "day", "week_day", "iso_week_day", "week", "quarter", "iso_year",
                                    "hour", "minute", "second", "date", "time"])

"""
    check_search(b, c)

Refuse a search the index can't answer (Wagtail's `check`): `fields` that aren't `SearchField`s (`SearchFieldError`),
the queryset filtering on a field that isn't a `FilterField` or through a relation without `RelatedFields`
(`FilterFieldError`), or ordered by one that isn't a `FilterField` (`OrderByFieldError`).
"""
Base.@nospecializeinfer function check_search(@nospecialize(b), c::SearchQueryCompiler)
    T = Juango.model_of(c.queryset)
    if c.fields !== nothing
        allowed = Set(f.field_name for f in get_searchable_search_fields(T))
        for name in c.fields
            name in allowed || throw(SearchFieldError("Cannot search with field \"$name\". Please add index.SearchField(\"$name\") to $(nameof(T)).search_fields.", name))
        end
    end
    defs = get_search_fields(T)
    for q in c.queryset.where
        check_search_filter(T, defs, q)
    end
    c.order_by_relevance && return nothing
    for o in c.queryset.order
        if !(o isa AbstractString)
            o isa Juango.NoOrder && continue
            handles_order_by_expressions(b) && continue
            throw(OrderByFieldError("Sorting search results with \"$o\" is not supported by this search backend.", o))
        end
        name = startswith(o, "-") ? o[2:end] : o
        filterable_field(T, name) === nothing &&
            throw(OrderByFieldError("Cannot sort search results with field \"$name\". Please add index.FilterField(\"$name\") to $(nameof(T)).search_fields.", name))
    end
    nothing
end
"The model's `FilterField` stored under this name (Wagtail's `_get_filterable_field`), or nothing."
Base.@nospecializeinfer function filterable_field(@nospecialize(T::Type), name::AbstractString)
    for f in get_filterable_search_fields(T)
        def_attname(f, T) == name && return f
    end
    nothing
end

check_search_filter(@nospecialize(T), defs, q::Q) = foreach(ch -> check_search_filter(T, defs, ch), q.children)
check_search_filter(@nospecialize(T), defs, p::Pair) = check_filter_key(T, defs, string(p.first))
check_search_filter(@nospecialize(T), defs, x) = nothing      # (conditions as expressions aren't checked)

Base.@nospecializeinfer search_pk_name(@nospecialize(T::Type)) = Juango.natural_pk(T) ? string(Juango.pk_fields(T)[1].name) : "id"

"""
One filter of the queryset (`"novel__setting__startswith"`) against the search fields: each relation it follows has
its `RelatedFields` (multi-table parents and children need none), and the field it ends at a `FilterField` there.
"""
Base.@nospecializeinfer function check_filter_key(@nospecialize(T::Type), defs, key::AbstractString)
    parts = split(key, "__")
    # the relations the key follows, the column it ends at, and the lookups after it
    steps = Tuple{Symbol,String,Any}[]
    model = T
    final = ""
    lookups = SubString{String}[]
    i = 1
    while i <= length(parts)
        name = parts[i] == "pk" ? search_pk_name(model) : String(parts[i])
        r = search_relation(model, name)
        rest = parts[i+1:end]
        if r === nothing
            final = name; lookups = rest
            break
        end
        kind, f, R = r
        if kind !== :field && !isempty(rest)
            nxt = rest[1] == "pk" ? search_pk_name(R) : String(rest[1])
            # (a key followed by its related model's id: the key's own column, as Django's join trimming)
            if kind in (:fk, :o2o) && nxt == search_pk_name(R) && (length(rest) == 1 || search_relation(R, rest[2]) === nothing)
                final = string(Juango.attname(f)); lookups = rest[2:end]
                break
            end
            if search_relation(R, nxt) !== nothing || (kind === :grel && nxt == "tag")
                push!(steps, (kind, name, R))
                if kind === :grel && nxt == "tag"
                    steps[end] = (kind, name, Juango.is_taggit_manager(f) ? Juango.taggit_tag_model(f) : Juango.TaggitTag)
                    i += 1
                end
                model = steps[end][3]
                i += 1
                continue
            end
        end
        final = kind in (:fk, :o2o) ? string(Juango.attname(f)) : kind === :field ? string(Juango.attname(f)) : name
        lookups = rest
        break
    end
    endswith(final, "_ptr_id") && return nothing
    # (a multi-table child's key is its parent's: Django's `<parent>_ptr_id`)
    final == search_pk_name(model) && Juango.table_parent(model) !== nothing && return nothing
    if !isempty(lookups) && lookups[1] in SEARCH_DATE_TRANSFORMS && lookups[1] != "year"
        throw(FilterError("Cannot apply filter on search results: \"$(lookups[1])\" queries are not supported."))
    end
    # each relation followed has its RelatedFields, and the column its FilterField
    fields = defs
    path = Any[]
    model = T
    for (kind, name, R) in steps
        if !(kind in (:parent, :child))
            j = findfirst(d -> d isa RelatedFields && d.field_name == name, fields)
            j === nothing && throw(FilterFieldError("Cannot filter search results with field \"$final\". Please add a suitable index.RelatedFields definition to $(nameof(T)).search_fields.", final))
            push!(path, fields[j])
            fields = fields[j].fields
        end
        model = R
    end
    any(d -> d isa FilterField && def_attname(d, model) == final, fields) && return nothing
    msg = isempty(path) ?
        "Cannot filter search results with field \"$final\". Please add index.FilterField(\"$final\") to $(nameof(T)).search_fields." :
        "Cannot filter search results with field \"$final\". Please add index.FilterField(\"$final\") to the RelatedFields(\"$(path[end].field_name)\") definition in $(nameof(T)).search_fields."
    throw(FilterFieldError(msg, final))
end

# --- results (Wagtail's BaseSearchResults) ------------------------------------------------------------------------

"""
A search's results, as a queryset: searched when first iterated or counted (`count(r)`), sliced 1-based (`r[1:10]`,
`r[3:end]`, a new SearchResults) or indexed (`r[1]`). `annotate_score(r, :_score)` gives each object its relevance
(`obj._score`), `facet(r, :field)` counts the results per value. `r.model` is the model searched.
"""
mutable struct SearchResults
    backend::Any
    compiler::Union{Nothing,SearchQueryCompiler}
    start::Int                          # (0-based, as Wagtail's)
    stop::Union{Nothing,Int}
    results_cache::Union{Nothing,Vector{Any}}
    count_cache::Union{Nothing,Int}
    score_field::Union{Nothing,Symbol}
    model::Any
end
SearchResults(backend, compiler) = SearchResults(backend, compiler, 0, nothing, nothing, nothing, nothing,
                                                 compiler === nothing ? nothing : Juango.model_of(compiler.queryset))
"No results (Wagtail's `EmptySearchResults`): an unindexed model, an empty query or no fields."
EmptySearchResults() = SearchResults(nothing, nothing)

clone(r::SearchResults) = SearchResults(r.backend, r.compiler, r.start, r.stop, nothing, nothing, r.score_field, r.model)
function set_limits!(r::SearchResults, start, stop)
    if stop !== nothing
        r.stop = r.stop !== nothing ? min(r.stop, r.start + stop) : r.start + stop
    end
    if start !== nothing
        r.start = r.stop !== nothing ? min(r.stop, r.start + start) : r.start + start
    end
    r
end

"The results, searched once."
function results(r::SearchResults)
    if r.results_cache === nothing
        r.results_cache = r.compiler === nothing ? Any[] : collect(Any, do_search(r.backend, r))
    end
    r.results_cache
end
"The number of results, counted once (or from the results already searched)."
function Base.count(r::SearchResults)
    if r.count_cache === nothing
        r.count_cache = r.results_cache !== nothing ? length(r.results_cache) : r.compiler === nothing ? 0 : do_count(r.backend, r)
    end
    r.count_cache
end
Base.length(r::SearchResults) = count(r)
Base.isempty(r::SearchResults) = count(r) == 0
Base.iterate(r::SearchResults, st...) = iterate(results(r), st...)
Base.eltype(::Type{SearchResults}) = Any
Base.collect(r::SearchResults) = copy(results(r))
Base.lastindex(r::SearchResults) = Juango.OPEN_END
Base.firstindex(r::SearchResults) = 1
function Base.getindex(r::SearchResults, rng::AbstractUnitRange{<:Integer})
    new = clone(r)
    open = last(rng) >= Juango.OPEN_END ÷ 2
    set_limits!(new, first(rng) - 1, open ? nothing : max(last(rng), first(rng) - 1))
    if r.results_cache !== nothing
        c = r.results_cache
        new.results_cache = c[min(first(rng), length(c) + 1):min(open ? length(c) : last(rng), length(c))]
    end
    new
end
function Base.getindex(r::SearchResults, i::Integer)
    r.results_cache !== nothing && return r.results_cache[i]
    new = clone(r)
    new.start = r.start + i - 1
    new.stop = r.start + i
    v = results(new)
    isempty(v) && throw(BoundsError(r, i))
    v[1]
end
Base.first(r::SearchResults) = (v = results(r[1:1]); isempty(v) ? nothing : v[1])
function Base.show(io::IO, r::SearchResults)
    data = results(r[1:21])
    print(io, "<SearchResults [", join((sprint(show, x) for x in data[1:min(20, end)]), ", "), length(data) > 20 ? ", ...(remaining elements truncated)..." : "", "]>")
end

"""
    annotate_score(results, name) -> SearchResults

The results with each object's relevance as `obj.<name>` (a Float64; `nothing` from the fallback backend).
"""
function annotate_score(r::SearchResults, name)
    new = clone(r)
    new.start, new.stop = r.start, r.stop
    new.score_field = Symbol(name)
    new
end

"""
    facet(results, field_name) -> OrderedDict

The number of results for each value of a `FilterField` (most first): `facet(search(objects(Book), MATCH_ALL), :tags)`.
"""
function facet(r::SearchResults, field_name)
    name = string(field_name)
    T = r.model
    T === nothing && return ODict{Any,Int}()
    filterable_field(T, name) === nothing &&
        throw(FilterFieldError("Cannot facet search results with field \"$name\". Please add index.FilterField('$name') to $(nameof(T)).search_fields.", name))
    rel = search_relation(T, name)
    col = rel !== nothing && rel[1] === :grel ? name * "__tag" : name
    counts = ODict{Any,Int}()
    with_matching_queryset(r.backend, r.compiler) do mqs
        qs = order_by(mqs)
        rows = values(annotate(values(qs, col); count = Juango.Count("pk")), col, "count")
        for row in order_by(rows, "-count")
            counts[row[Symbol(col)]] = row[:count]
        end
    end
    counts
end

"""
    with_search_queryset(f, backend, compiler, start, stop, score_field)

`f(qs)`, `qs` the queryset of a search's results (`search_queryset`), with what the query needs set up while it runs: the
SQLite and MySQL backends put a Fuzzy search's ranks in a temporary table for it (database.jl's `with_fuzzy_ranks`).
`qs` is only good inside `f`.
"""
with_search_queryset(f, @nospecialize(b), c::SearchQueryCompiler, start::Int, stop, score_field) =
    f(search_queryset(b, c, start, stop, score_field))

"`f(qs)`, `qs` the objects of the queryset searched the search matches, unsliced, unordered by relevance (for `facet`)."
with_matching_queryset(f, @nospecialize(b), c::SearchQueryCompiler) =
    with_search_queryset(f, b, SearchQueryCompiler(c.autocomplete, c.queryset, c.query, c.fields, false), 0, nothing, nothing)

"The results' objects (a backend's method: `search_queryset` for the database backends)."
do_search(@nospecialize(b), r::SearchResults) = with_search_queryset(collect, b, r.compiler, r.start, r.stop, r.score_field)
"The results' number (a backend's method)."
do_count(@nospecialize(b), r::SearchResults) = with_search_queryset(count, b, r.compiler, r.start, r.stop, nothing)

"The queryset's rows `start+1` to `stop` (Python's `qs[start:stop]`)."
Base.@nospecializeinfer function slice_queryset(@nospecialize(qs::QuerySet), start::Int, stop)
    start == 0 && stop === nothing && return qs
    stop === nothing ? qs[start+1:Juango.OPEN_END] : qs[start+1:max(stop, start)]
end
"With no ordering of its own (or `order_by()`), the queryset by descending key, so pages of results don't overlap."
Base.@nospecializeinfer default_search_order(@nospecialize(qs::QuerySet)) =
    isempty(qs.order) || Juango.order_cleared(qs) ? order_by(qs, "-pk") : qs

# --- search and autocomplete --------------------------------------------------------------------------------------

Base.@nospecializeinfer function backend_search(@nospecialize(b::SearchBackend), autocomplete::Bool, query, @nospecialize(model_or_qs);
                                                fields = nothing, operator = nothing, order_by_relevance::Bool = true)
    qs = model_or_qs isa QuerySet ? model_or_qs : objects(model_or_qs)
    class_is_indexed(Juango.model_of(qs)) || return EmptySearchResults()
    query == "" && return EmptySearchResults()
    fields !== nothing && isempty(fields) && return EmptySearchResults()
    c = SearchQueryCompiler(b, autocomplete, qs, query; fields, operator, order_by_relevance)
    check_search(b, c)
    SearchResults(b, c)
end

"""
    search(backend, query, model_or_queryset; fields = nothing, operator = nothing, order_by_relevance = true)
    search(queryset, query; fields, operator, order_by_relevance = true, order_by = nothing, backend = "default")

Search the objects for `query`: text (its words, all of them or any with `operator = "or"`) or a query object
(`PlainText`, `Phrase`, `Boost`, `MATCH_ALL`, combined with `&`, `|`, `~`). `fields` limits it to some `SearchField`s.
The results are ordered by relevance, or with `order_by_relevance = false` (or `order_by = "field"`) as the queryset
is. The queryset may filter and be ordered only on the model's `FilterField`s. Returns `SearchResults`.
"""
search(@nospecialize(b::SearchBackend), query, @nospecialize(model_or_qs); kw...) = backend_search(b, false, query, model_or_qs; kw...)
Base.@nospecializeinfer function search(@nospecialize(qs::QuerySet), query; fields = nothing, operator = nothing, order_by_relevance::Bool = true,
                                        order_by = nothing, backend = "default")
    b = get_search_backend(backend)
    if order_by !== nothing
        qs = Juango.order_by(qs, order_by)
        order_by_relevance = false
    end
    search(b, query, qs; fields, operator, order_by_relevance)
end
search(@nospecialize(T::Type{<:Model}), query; kw...) = search(objects(T), query; kw...)

"""
    autocomplete(backend, query, model_or_queryset; fields, operator, order_by_relevance = true)
    autocomplete(queryset, query; fields, operator, order_by_relevance, order_by, backend = "default")

`search` for words starting with the query's last word, over the model's `AutocompleteField`s (as you type).
"""
Juango.autocomplete(@nospecialize(b::SearchBackend), query, @nospecialize(model_or_qs); kw...) = backend_autocomplete(b, query, model_or_qs; kw...)
backend_autocomplete(@nospecialize(b::SearchBackend), query, @nospecialize(model_or_qs); kw...) = backend_search(b, true, query, model_or_qs; kw...)
Base.@nospecializeinfer function Juango.autocomplete(@nospecialize(qs::QuerySet), query; fields = nothing, operator = nothing,
                                                     order_by_relevance::Bool = true, order_by = nothing, backend = "default")
    b = get_search_backend(backend)
    if order_by !== nothing
        qs = Juango.order_by(qs, order_by)
        order_by_relevance = false
    end
    backend_autocomplete(b, query, qs; fields, operator, order_by_relevance)
end
Juango.autocomplete(@nospecialize(T::Type{<:Model}), query; kw...) = Juango.autocomplete(objects(T), query; kw...)

# --- the fallback backend (Wagtail's backends.database.fallback) ---------------------------------------------------

"""
The fallback database backend: the model's own search fields (those that are its fields) matched with `icontains`,
each word in any of them. No index, ranking, boosting or related fields; `autocomplete` is the same search.
"""
struct DatabaseSearchBackend <: SearchBackend
    params::Dict{String,Any}
end
DatabaseSearchBackend() = DatabaseSearchBackend(Dict{String,Any}())
needs_indexing(::DatabaseSearchBackend) = false

const FALLBACK_MATCH_ALL = :match_all
const FALLBACK_MATCH_NONE = :match_none

"The search fields the fallback backend matches: `fields`, or the SearchFields, that are the model's fields."
Base.@nospecializeinfer function fallback_field_names(c::SearchQueryCompiler)
    T = Juango.model_of(c.queryset)
    names = c.fields !== nothing ? c.fields : String[f.field_name for f in get_searchable_search_fields(T)]
    String[n for n in names if (r = search_relation(T, n); r !== nothing && r[1] === :field)]
end

function fallback_term_q(names, term)
    q = Q()
    for n in names
        q = q | Q(Symbol(n * "__icontains") => term)
    end
    q
end

"The query as a Q of `icontains` lookups (or `:match_all` / `:match_none`); `warn`: about boosts it leaves out."
function fallback_filter(names, q::BaseSearchQuery, boost = 1.0; warn::Bool = true)
    if q isa PlainText
        !warn || q.boost * boost == 1.0 || @warn "Database search backend does not support term boosting." _group = :search
        terms = split(q.query_string)
        isempty(terms) && return Q()
        qs = [fallback_term_q(names, t) for t in terms]
        return q.operator == "or" ? search_or(qs) : search_and(qs)
    elseif q isa Phrase
        return fallback_term_q(names, q.query_string)
    elseif q isa Boost
        return fallback_filter(names, q.subquery, boost * q.boost; warn)
    elseif q isa MatchAll
        return FALLBACK_MATCH_ALL
    elseif q isa Not
        s = fallback_filter(names, q.subquery, boost; warn)
        return s === FALLBACK_MATCH_ALL ? FALLBACK_MATCH_NONE : s === FALLBACK_MATCH_NONE ? FALLBACK_MATCH_ALL : !s
    elseif q isa And
        subs = [fallback_filter(names, s, boost; warn) for s in q.subqueries]
        any(s -> s === FALLBACK_MATCH_NONE, subs) && return FALLBACK_MATCH_NONE
        subs = [s for s in subs if s !== FALLBACK_MATCH_ALL]
        return isempty(subs) ? FALLBACK_MATCH_ALL : search_and(subs)
    elseif q isa Or
        subs = [fallback_filter(names, s, boost; warn) for s in q.subqueries]
        any(s -> s === FALLBACK_MATCH_ALL, subs) && return FALLBACK_MATCH_ALL
        subs = [s for s in subs if s !== FALLBACK_MATCH_NONE]
        return isempty(subs) ? FALLBACK_MATCH_NONE : search_or(subs)
    end
    throw(ArgumentError("`$(nameof(typeof(q)))` is not supported by the database search backend."))
end

Base.@nospecializeinfer function search_queryset(b::DatabaseSearchBackend, c::SearchQueryCompiler, start::Int, stop, score_field)
    qs = c.queryset
    f = fallback_filter(fallback_field_names(c), c.query)
    qs = f === FALLBACK_MATCH_ALL ? qs : f === FALLBACK_MATCH_NONE ? Juango.none(qs) : filter(qs, f)
    c.order_by_relevance || (qs = default_search_order(qs))
    qs = distinct(qs)
    score_field === nothing || (qs = annotate(qs; score_field => RawSQL("NULL"; output = :float)))
    slice_queryset(qs, start, stop)
end
