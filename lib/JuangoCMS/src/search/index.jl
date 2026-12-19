# What a model indexes for searching (Wagtail's wagtail.search.index, now django-modelsearch's): its search fields,
# the objects it indexes, and keeping the search index up to date when objects are saved and deleted.
#
#     JuangoCMS.search_fields(::Type{BlogPage}) = vcat(search_fields(Page), [
#         SearchField(:body), FilterField(:date), RelatedFields(:authors, [SearchField(:name)])])
#
# A model is indexed when it has search fields (Wagtail's `index.Indexed` with `search_fields`). A multi-table child
# has its parent's unless it declares its own (as a Python subclass inherits the attribute), so page types index
# Page's fields: the title, and the fields searches filter on.

"The supertype of a model's search field declarations (Wagtail's `BaseField` and `RelatedFields`)."
abstract type IndexDef end

"""
    SearchField(name; boost = nothing)

Text searched by `search` (a field, or a method's name: `get_<field>_display`, a computed attribute). Its matches count
`boost` times as much (PostgreSQL). (`partial_match`, Wagtail's old option, is accepted and ignored, as Wagtail's.)
"""
struct SearchField <: IndexDef
    field_name::String
    boost::Union{Nothing,Float64}
    kwargs::Dict{Symbol,Any}
end
SearchField(name; boost = nothing, kw...) = SearchField(string(name), boost === nothing ? nothing : Float64(boost), Dict{Symbol,Any}(kw))
"`AutocompleteField(name)`: text `autocomplete` matches by the start of its words."
struct AutocompleteField <: IndexDef
    field_name::String
    kwargs::Dict{Symbol,Any}
end
AutocompleteField(name; kw...) = AutocompleteField(string(name), Dict{Symbol,Any}(kw))
"`FilterField(name)`: a field the queryset of a search may filter and order on."
struct FilterField <: IndexDef
    field_name::String
    kwargs::Dict{Symbol,Any}
end
FilterField(name; kw...) = FilterField(string(name), Dict{Symbol,Any}(kw))
"""
    RelatedFields(name, fields)

Search fields of related objects (a foreign key's, a many-to-many's, a reverse relation's, the tags'): their text is
indexed with the object, and the queryset of a search may filter through the relation on their `FilterField`s.
"""
struct RelatedFields <: IndexDef
    field_name::String
    fields::Vector{IndexDef}
    RelatedFields(name, fields) = new(string(name), IndexDef[f for f in fields])
end

Base.:(==)(a::T, b::T) where {T<:IndexDef} = all(getfield(a, n) == getfield(b, n) for n in fieldnames(T))
Base.hash(a::IndexDef, h::UInt) = hash(a.field_name, hash(typeof(a), h))
Base.show(io::IO, f::IndexDef) = print(io, "<", nameof(typeof(f)), ": ", f.field_name, ">")

"""
    search_fields(::Type{T}) -> Vector

A model's search field declarations (Wagtail's `search_fields`): define a method for your model. The default is its
multi-table parent's, else none (not indexed).
"""
Base.@nospecializeinfer function search_fields(@nospecialize(T::Type))
    T <: Model || return IndexDef[]
    m = Juango.modelmeta_or_nothing(T)
    (m === nothing || m.parent === nothing || m.proxy) && return IndexDef[]
    declared_search_fields(m.parent)
end

"Search fields some tests put in place of a model's own (`with_search_fields`)."
const SEARCH_FIELDS_PATCHES = Dict{Any,Vector{Any}}()

"""
    with_search_fields(f, T, fields)

Run `f()` with `fields` as `T`'s search fields (Wagtail's tests' `patch_search_fields`).
"""
function with_search_fields(f, @nospecialize(T), fields)
    had = haskey(SEARCH_FIELDS_PATCHES, T)
    old = get(SEARCH_FIELDS_PATCHES, T, nothing)
    SEARCH_FIELDS_PATCHES[T] = collect(Any, fields)
    try
        f()
    finally
        had ? (SEARCH_FIELDS_PATCHES[T] = old) : delete!(SEARCH_FIELDS_PATCHES, T)
    end
end

Base.@nospecializeinfer declared_search_fields(@nospecialize(T)) =
    haskey(SEARCH_FIELDS_PATCHES, T) ? SEARCH_FIELDS_PATCHES[T] : collect(Any, search_fields(T))

"""
    get_search_fields(T) -> Vector

The model's search field declarations without duplicates: of two of one kind with the same name, the later wins (so
`vcat(search_fields(Page), [...])` overrides Page's). `T` may also be a list of declarations.
"""
Base.@nospecializeinfer function get_search_fields(@nospecialize(T))
    fields = T isa AbstractVector ? T : declared_search_fields(T)
    seen = Dict{Tuple{Any,String},Int}()
    out = Any[]
    for f in fields
        k = (typeof(f), f.field_name)
        if haskey(seen, k)
            out[seen[k]] = f
        else
            push!(out, f)
            seen[k] = length(out)
        end
    end
    out
end
"The `SearchField`s of the model (or list), without duplicates."
get_searchable_search_fields(@nospecialize(T)) = Any[f for f in get_search_fields(T) if f isa SearchField]
"The `AutocompleteField`s of the model (or list), without duplicates."
get_autocomplete_search_fields(@nospecialize(T)) = Any[f for f in get_search_fields(T) if f isa AutocompleteField]
"The `FilterField`s of the model (or list), without duplicates."
get_filterable_search_fields(@nospecialize(T)) = Any[f for f in get_search_fields(T) if f isa FilterField]

"""
    class_is_indexed(T) -> Bool

Whether the model is indexed for searching: a concrete model with search fields.
"""
Base.@nospecializeinfer function class_is_indexed(@nospecialize(T))
    T isa Type && T <: Model && !isabstracttype(T) || return false
    Juango.modelmeta_or_nothing(T) === nothing && return false
    !isempty(declared_search_fields(T))
end

"The indexed models (of the installed apps)."
get_indexed_models() = Any[T for T in Juango.all_models() if !(T <: Juango.AutoThrough) && Juango.model_in_use(T) && class_is_indexed(T)]

"""
    indexed_get_content_type(T) -> String

The model's name in the index's terms: `"app_model"`, after its multi-table parents' (`"searchtests_book_searchtests_novel"`).
"""
Base.@nospecializeinfer function indexed_get_content_type(@nospecialize(T::Type))
    own = lowercase(Juango.modelmeta(T).app * "_" * string(nameof(T)))
    P = indexed_parent(T)
    P === nothing ? own : indexed_get_content_type(P) * "_" * own
end
"The model's top indexed ancestor's name in the index's terms (Wagtail's `indexed_get_toplevel_content_type`)."
Base.@nospecializeinfer function indexed_get_toplevel_content_type(@nospecialize(T::Type))
    P = indexed_parent(T)
    P === nothing ? lowercase(Juango.modelmeta(T).app * "_" * string(nameof(T))) : indexed_get_content_type(P)
end
Base.@nospecializeinfer indexed_parent(@nospecialize(T::Type)) = (P = Juango.table_parent(T); P !== nothing && class_is_indexed(P) ? P : nothing)

# --- the objects indexed ------------------------------------------------------------------------------------------

"""
    get_indexed_objects(T) -> QuerySet

The objects of the model the index holds: all of them (with their related search fields' objects selected or
prefetched), unless the model has a method of its own (`default_indexed_objects(T)` is the default's queryset).
"""
Base.@nospecializeinfer get_indexed_objects(@nospecialize(T::Type)) = is_page_model(T) ? page_indexed_objects(T) : default_indexed_objects(T)
Base.@nospecializeinfer function default_indexed_objects(@nospecialize(T::Type))
    qs = objects(T)
    for f in get_search_fields(T)
        f isa RelatedFields && (qs = select_on_queryset(f, qs))
    end
    qs
end

"""
    indexed_instance(obj)

The object as it's indexed (Wagtail's `get_indexed_instance` method): the object, unless its model has a method of its
own (a multi-table parent's object as its child's, so it's indexed with the child's fields), or `nothing` (not yet).
"""
indexed_instance(@nospecialize(obj)) = obj

"""
    get_indexed_instance(obj; check_exists = true)

The object as it's indexed, or `nothing`: `indexed_instance(obj)`, when its model's indexed objects have it.
"""
function get_indexed_instance(@nospecialize(obj); check_exists::Bool = true)
    inst = indexed_instance(obj)
    inst === nothing && return nothing
    if check_exists
        pk = inst.pk
        (pk === nothing || !exists(filter(get_indexed_objects(typeof(inst)); pk = pk))) && return nothing
    end
    inst
end

"""
    insert_or_update_object(obj)

Index the object (as `get_indexed_instance` gives it) in each search backend that updates automatically. An error is
logged, not raised (as Wagtail's: a save doesn't fail because the index can't be updated).
"""
function insert_or_update_object(@nospecialize(obj))
    backends = get_search_backends_with_name(; with_auto_update = true)
    any(b -> needs_indexing(b[2]), backends) || return nothing
    inst = get_indexed_instance(obj)
    inst === nothing && return nothing
    for (name, b) in backends
        try
            add_object!(b, inst)
        catch e
            @error "Exception raised while adding $(index_repr(inst)) into the '$name' search backend" exception = (e, catch_backtrace()) _group = :modelsearch_index
        end
    end
    nothing
end

"`remove_object(obj)`: take the object out of each search backend that updates automatically."
function remove_object(@nospecialize(obj))
    backends = get_search_backends_with_name(; with_auto_update = true)
    any(b -> needs_indexing(b[2]), backends) || return nothing
    inst = get_indexed_instance(obj; check_exists = false)
    inst === nothing && return nothing
    for (name, b) in backends
        try
            delete_object!(b, inst)
        catch e
            @error "Exception raised while deleting $(index_repr(inst)) from the '$name' search backend" exception = (e, catch_backtrace()) _group = :modelsearch_index
        end
    end
    nothing
end
index_repr(@nospecialize(obj)) = "<$(nameof(typeof(obj))): $(sprint(show, obj))>"

# --- fields and their values --------------------------------------------------------------------------------------

"""
A relation or field of a model by name, as search fields name them: `(kind, field, related model)`, kind one of :field,
:fk, :o2o, :m2m, :grel (tags), :reverse_fk, :reverse_o2o, :reverse_m2m, :parent (`book_ptr`), :child (`novel`), or nothing.
"""
Base.@nospecializeinfer function search_relation(@nospecialize(T::Type), name::AbstractString)
    s = Symbol(name)
    for f in Juango.all_fields(T)
        (f.name === s || Juango.attname(f) === s) || continue
        f.kind === :fk && return (f.one_to_one ? :o2o : :fk, f, Juango.related_model(f))
        f.kind === :grel && return (:grel, f, Juango.related_model(f))
        return (:field, f, nothing)
    end
    for f in Juango.many_to_many(T)
        f.name === s && return (:m2m, f, Juango.related_model(f))
    end
    for M in Juango.lineage(T), f in get(Juango.modelmeta(M).extra, :generic_relations, Juango.Field[])
        f.name === s && return (:grel, f, Juango.related_model(f))      # (a GenericRelation: the tags)
    end
    for r in Juango.related_objects(T)
        (r.name === s || r.accessor === s) || continue
        return (r.many_to_many ? :reverse_m2m : r.one_to_one ? :reverse_o2o : :reverse_fk, r.field, r.related_model)
    end
    for C in Juango.child_models(T)
        Juango.child_accessor(C) === s && return (:child, nothing, C)
    end
    P = Juango.table_parent(T)
    P !== nothing && Juango.parent_accessor(T) === s && return (:parent, nothing, P)
    nothing
end

"The name a field is stored under (a foreign key's `name_id`; the name itself for others and for methods)."
Base.@nospecializeinfer function def_attname(@nospecialize(d::IndexDef), @nospecialize(T::Type))
    r = search_relation(T, d.field_name)
    r === nothing && return d.field_name
    r[1] in (:fk, :o2o) ? string(Juango.attname(r[2])) : d.field_name
end

"""
    select_on_queryset(f::RelatedFields, qs)

The queryset with the relation's objects loaded with it: `select_related` for a single object (a foreign key, one to
one), `prefetch_related` for several (many to many, reverse foreign keys, tags). A ParentalManyToManyField is left alone.
"""
Base.@nospecializeinfer function select_on_queryset(f::RelatedFields, @nospecialize(qs::QuerySet))
    T = Juango.model_of(qs)
    r = search_relation(T, f.field_name)
    r === nothing && return qs
    kind = r[1]
    kind === :m2m && is_parental_m2m(r[2]) && return qs
    kind === :parent && return qs          # (a multi-table child's rows are loaded with its parents')
    kind in (:fk, :o2o, :reverse_o2o, :child) && return select_related(qs, Symbol(f.field_name))
    kind in (:m2m, :reverse_fk, :reverse_m2m, :grel) && return prefetch_related(qs, Symbol(f.field_name))
    qs
end

"""
    field_value(def, obj)

The value a search field indexes: the field's (a foreign key's id, a many-to-many's objects, the tags, a StreamField's
or rich text's searchable text), else the attribute or method of that name (its value, called if it's a function).
"""
function field_value(@nospecialize(d::IndexDef), @nospecialize(obj))
    T = typeof(obj)
    r = search_relation(T, d.field_name)
    if r === nothing || r[1] in (:reverse_fk, :reverse_o2o, :reverse_m2m, :parent, :child)
        v = try
            getproperty(obj, Symbol(d.field_name))
        catch e
            (e isa ArgumentError || e isa DoesNotExist) || rethrow()
            nothing
        end
        v isa Function && (v = v(obj))
        v isa QuerySet && (v = collect(v))
        return v
    end
    kind, f, _ = r
    kind === :grel && return collect(Juango.tags_for(obj; manager = Juango.is_taggit_manager(f) ? f.name : nothing))
    kind === :m2m && return collect(getproperty(obj, f.name))
    kind in (:fk, :o2o) && return getproperty(obj, Juango.attname(f))
    v = getproperty(obj, f.name)
    f.kind === :streamfield && return get_searchable_content(stream_block(f), v)
    f.widget isa RichTextArea && v !== nothing && return [text_for_indexing(string(v))]
    v
end

"The related objects a `RelatedFields` indexes: none, one, or a list."
function related_value(d::RelatedFields, @nospecialize(obj))
    r = search_relation(typeof(obj), d.field_name)
    r !== nothing && r[1] === :grel && return collect(Juango.tags_for(obj; manager = Juango.is_taggit_manager(r[2]) ? r[2].name : nothing))
    v = try
        getproperty(obj, Symbol(d.field_name))
    catch e
        (e isa ArgumentError || e isa DoesNotExist) || rethrow()
        nothing
    end
    v isa Function && (v = v(obj))
    v === nothing && return Any[]
    v isa Model && return Any[v]
    collect(Any, v)
end

"A value as the index's text (lists and dicts joined with commas)."
prepare_search_value(v::AbstractString) = String(v)
prepare_search_value(v::AbstractVector) = join((prepare_search_value(x) for x in v), ", ")
prepare_search_value(v::AbstractDict) = join((prepare_search_value(x) for x in values(v)), ", ")
prepare_search_value(::Nothing) = ""
prepare_search_value(v) = sprint(print, v)

"""
    index_values(obj) -> Vector{Tuple{IndexDef,String}}

Each search and autocomplete field of the object with its text, through its related fields (Wagtail's ObjectIndexer's
`prepare_field`).
"""
function index_values(@nospecialize(obj))
    out = Tuple{IndexDef,String}[]
    collect_index_values!(out, obj, get_search_fields(typeof(obj)))
    out
end
function collect_index_values!(out, @nospecialize(obj), defs)
    for d in defs
        if d isa SearchField || d isa AutocompleteField
            push!(out, (d, prepare_search_value(field_value(d, obj))))
        elseif d isa RelatedFields
            for sub in related_value(d, obj)
                collect_index_values!(out, sub, d.fields)
            end
        end
    end
    out
end

"The object's index text: its `title` search fields' (`:title`), the other search fields' (`:body`) or its autocomplete fields' (`:autocomplete`)."
function index_text(vals, part::Symbol)
    texts = String[]
    for (d, v) in vals
        keep = part === :title ? d isa SearchField && d.field_name == "title" :
               part === :body ? d isa SearchField && d.field_name != "title" : d isa AutocompleteField
        keep && push!(texts, v)
    end
    join(texts, " ")
end

# --- checks -------------------------------------------------------------------------------------------------------

"Whether the model has a field, a relation or an attribute of this name (Wagtail's `_has_field`)."
Base.@nospecializeinfer function search_model_has_field(@nospecialize(T::Type), name::AbstractString)
    search_relation(T, name) === nothing || return true
    s = Symbol(name)
    Juango.display_field(T, s) === nothing || return true
    has_own_tattr(Tuple{T,Val{s}}, Val{s}) && return true
    any(P -> has_own_tattr(Tuple{Type{P},T,Val{s}}, Val{s}), Juango.lineage(T))
end
"Whether a computed attribute (`Juango.tattr`) of that name has a method of its own (not the catch-all)."
function has_own_tattr(@nospecialize(sig), @nospecialize(V))
    hasmethod(Juango.tattr, sig) || return false
    msig = Base.unwrap_unionall(which(Juango.tattr, sig).sig)
    msig.parameters[end] === V
end

"""
    search_field_issues(T) -> Vector{CheckMessage}

modelsearch.W004: a search field naming a field the model doesn't have (Wagtail's `Indexed._check_search_fields`).
"""
Base.@nospecializeinfer function search_field_issues(@nospecialize(T::Type))
    out = Juango.CheckMessage[]
    for f in get_search_fields(T)
        search_model_has_field(T, f.field_name) ||
            push!(out, Juango.CheckMessage(:warning, "$(nameof(T)).search_fields contains non-existent field '$(f.field_name)'"; id = "modelsearch.W004"))
    end
    out
end

"""
wagtailsearch.W001: a page type with search fields that leave out Page's first ten (`vcat(search_fields(Page), [...])`).
Returns `(model, message)` pairs.
"""
function page_search_fields_issues()
    out = Tuple{Any,Juango.CheckMessage}[]
    core = get_search_fields(Page)[1:min(10, end)]
    for T in page_models()
        T === Page && continue
        fields = declared_search_fields(T)
        isempty(fields) && continue
        all(f -> f in fields, core) && continue
        push!(out, (T, Juango.CheckMessage(:warning, "Core Page fields missing in `search_fields`";
                                           id = "wagtailsearch.W001",
                                           hint = "Ensure that $(nameof(T)) extends the Page model search fields `search_fields = Page.search_fields + [...]`")))
    end
    out
end

function register_search_checks!()
    Juango.register_check!(() -> reduce(vcat, (search_field_issues(T) for T in get_indexed_models() if Juango.in_checked_apps(T)); init = Juango.CheckMessage[]); tags = [:models])
    Juango.register_check!(() -> Juango.CheckMessage[m for (_, m) in page_search_fields_issues()]; tags = [:search])
    nothing
end
