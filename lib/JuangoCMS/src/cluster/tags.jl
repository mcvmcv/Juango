# Tags kept with a cluster (django-modelcluster's contrib.taggit: ClusterTaggableManager) -----------------------------
#
#     @model struct Place
#         name = CharField(max_length = 100)
#         tags = ClusterTaggableManager(blank = true)
#     end
#     place = Place(name = "Mission Burrito")
#     add!(place.tags, "mexican", "burrito")      # in memory (the tags themselves are made at once, as taggit's)
#     count(place.tags)                           # 2, no query for the place's tagged items
#     save!(place)                                # writes the place's tagged items
#
# A ClusterTaggableManager is Juango's TaggableManager (a GenericRelation to taggit's tagged items) whose changes are
# kept in memory until its object is saved, as a child relation's: so a child object of a page (an InlinePanel's row)
# can have tags, and a page's or child's tags go into its revisions (`serializable_data` and `page_content` write
# them as a list of names) and are written when the revision is published.

"""
    ClusterTaggableManager(; through = TaggitItem, blank = false, verbose_name = "tags", help_text = "A comma-separated list of tags.",
                           related_query_name = nothing)

Tags on a model, kept in memory with its object until it's saved (modelcluster's `ClusterTaggableManager`):
`obj.tags` is a `ClusterTagManager` over the tags (taggit's `TaggitTag`s, or the `through` model's tag model's) with
`add!`, `remove!`, `set!` and `clear!`; `obj.tags = ["a", "b"]` and `Model(; tags = [...])` set them. Saving the object
writes them (`save!(obj; update_fields = [:tags])` too). Lookups go through `tags__tag__name` as a TaggableManager's. In
a page's or a ClusterForm's fields (`FieldPanel(:tags)`) it's a `TagField`. `through` is a tagged item model of your own,
as a TaggableManager's (Wagtail's `TaggedItemBase` subclass with `content_object = ParentalKey(...)`: its rows aren't
one of the page's child relations, the manager keeps them).
"""
function ClusterTaggableManager(; through = nothing, blank::Bool = false, verbose_name = "tags", help_text = "A comma-separated list of tags.",
                                related_query_name = nothing)
    f = Juango.TaggableManager(; through = through, related_query_name = related_query_name)
    f.blank = blank
    f.verbose_name = string(verbose_name)
    f.help_text = string(help_text)
    f.form[:related_manager] = cluster_tag_manager
    f.form[:related_manager_set] = cluster_tags_assign!
    f.form[:cluster_tags] = true
    f
end
"Whether a field is a ClusterTaggableManager."
is_cluster_tags(f) = f.form !== nothing && get(f.form, :cluster_tags, false) === true
"Whether a field is a TaggableManager (a GenericRelation to taggit's tagged items), a ClusterTaggableManager or not."
is_taggable_manager(f) = Juango.is_taggit_manager(f)

"""
    cluster_tag_relations(Model) -> Vector{Field}

The model's ClusterTaggableManagers, those of its multi-table parents included.
"""
cluster_tag_relations(@nospecialize(T::Type)) = Juango.cached_relations(compute_cluster_tags, :juangocms_cluster_tags, T)::Vector{Juango.Field}
Base.@nospecializeinfer compute_cluster_tags(@nospecialize(T::Type)) = Juango.Field[g for g in Juango.generic_relations(T) if is_cluster_tags(g)]
"The model's TaggableManagers (ClusterTaggableManagers among them)."
taggable_managers(@nospecialize(T::Type)) = Juango.Field[g for g in Juango.generic_relations(T) if is_taggable_manager(g)]

"""
What `obj.tags` gives for a ClusterTaggableManager (modelcluster's `_ClusterTaggableManager`). `get_queryset(mgr)` is a
`FakeQuerySet` of the `TaggitTag`s held in memory, or (none in memory, the object saved) the object's tags in the
database; `count`, `first`, `filter`, iteration and the other queryset functions go to it. `add!`, `remove!`, `set!`
and `clear!` change the tags in memory; `commit!(mgr)` (or saving the object) writes them.
"""
struct ClusterTagManager
    instance::Model
    name::Symbol
    field::Juango.Field
end
Base.show(io::IO, m::ClusterTagManager) = print(io, "<ClusterTagManager: ", nameof(typeof(m.instance)), ".", m.name, ">")

# the related manager hook (Juango.related_manager_hook): obj.tags
Base.@nospecializeinfer function cluster_tag_manager(@nospecialize(m::Model), s::Symbol, @nospecialize(qs))
    g = Juango.find_generic(Juango.generic_relations(typeof(m)), s)
    g === nothing && throw(ArgumentError("$(nameof(typeof(m))) has no ClusterTaggableManager '$s'"))
    ClusterTagManager(m, s, g)
end
# the related assignment hook: obj.tags = [...], T(; tags = [...])
Base.@nospecializeinfer cluster_tags_assign!(@nospecialize(m::Model), s::Symbol, @nospecialize(v)) =
    (set!(getproperty(m, s)::ClusterTagManager, v); nothing)

"The object's tags in the database, by name."
cluster_saved_tags(mgr::ClusterTagManager) = mgr.instance.pk === nothing ? Any[] :
    collect(Any, order_by(Juango.tags_for(mgr.instance; manager = mgr.name), "name"))
"The tag model of a ClusterTagManager (taggit's TaggitTag, or its through model's)."
cluster_tag_model(mgr::ClusterTagManager) = Juango.taggit_tag_model(mgr.field)

function Juango.get_queryset(mgr::ClusterTagManager)
    p = cluster_pending(mgr.instance)
    items = p === nothing ? nothing : get(p, mgr.name, nothing)
    TagM = cluster_tag_model(mgr)
    items === nothing || return FakeQuerySet(TagM, items)
    mgr.instance.pk === nothing && return FakeQuerySet(TagM, Any[])
    # (tags a `prefetch_related(qs, :tags)` loaded with their items: no query, modelcluster's prefetch of the tags)
    pre = get(getfield(mgr.instance, :_cache)::Dict{Symbol,Any}, mgr.name, nothing)
    if pre isa Juango.PrefetchedList
        Juango.note_eager_use(typeof(mgr.instance), mgr.name)
        return FakeQuerySet(TagM, sort!(Any[i.tag for i in pre.items]; by = t -> t.name))
    end
    Juango.tags_for(mgr.instance; manager = mgr.name)
end
"Whether the object's tags are held in memory (modelcluster's `tagged_item_manager.is_deferring`)."
function is_deferring(mgr::ClusterTagManager)
    p = cluster_pending(mgr.instance)
    p !== nothing && haskey(p, mgr.name)
end
"The mutable list of the tags in memory, made from the database's when there's none yet."
cluster_tag_list(mgr::ClusterTagManager) = get!(() -> cluster_saved_tags(mgr), cluster_pending(mgr.instance, true), mgr.name)

function cluster_tag_object(@nospecialize(t), @nospecialize(TagM::Type))
    t isa TagM && return t
    t isa AbstractString || throw(ArgumentError("Cannot add $(repr(t)) ($(typeof(t))). Expected $(nameof(TagM)) or a string."))
    Juango.get_tag(t; tag_model = TagM)
end

"`add!(obj.tags, tags...)`: add tags (names or tags of its tag model; a new name makes a tag) in memory; one it has is left alone."
function Juango.add!(mgr::ClusterTagManager, @nospecialize(tags...))
    items = cluster_tag_list(mgr)
    TagM = cluster_tag_model(mgr)
    for t in tags
        tag = cluster_tag_object(t, TagM)
        any(x -> x.pk == tag.pk, items) || push!(items, tag)
    end
    mgr
end
"`remove!(obj.tags, tags...)`: remove tags (names or TaggitTags) in memory."
function Juango.remove!(mgr::ClusterTagManager, @nospecialize(tags...))
    names = Set(Juango.tag_names_of(tags))
    filter!(x -> !(x.name in names), cluster_tag_list(mgr))
    mgr
end
"`clear!(obj.tags)`: no tags (in memory)."
Juango.clear!(mgr::ClusterTagManager) = (cluster_pending(mgr.instance, true)[mgr.name] = Any[]; mgr)
"`set!(obj.tags, tags)`: these tags only (names, TaggitTags, or a string `parse_tags` reads), in memory."
function Juango.set!(mgr::ClusterTagManager, @nospecialize(tags); kw...)
    tags isa AbstractString && (tags = Juango.parse_tags(tags))
    tags isa Union{Number,Symbol,Model,Nothing} && throw(ArgumentError("set!(obj.tags, tags): tags must be a collection, not $(repr(tags))"))
    clear!(mgr)
    add!(mgr, tags...)
end

"""
    commit!(obj.tags)

Write the tags in memory to the database (the object's tagged items: those no longer there deleted, new ones added).
An `IntegrityError` if the object isn't saved.
"""
function commit!(mgr::ClusterTagManager)
    inst = mgr.instance
    inst.pk === nothing && throw(Juango.IntegrityError("Cannot commit relation '$(mgr.name)' on an unsaved model"))
    p = cluster_pending(inst)
    items = p === nothing ? nothing : get(p, mgr.name, nothing)
    items === nothing && return mgr
    Juango.set_tags!(inst, collect(Any, items); manager = mgr.name)
    delete!(p, mgr.name)
    isempty(p) && delete!(getfield(inst, :_cache)::Dict{Symbol,Any}, :__cluster)
    Juango.forget_prefetched!(inst, mgr.name)
    mgr
end

"The tags' names (sorted)."
Juango.tag_names(mgr::ClusterTagManager) = sort!(String[t.name for t in get_queryset(mgr)])

# --- delegation: the manager reads as its queryset -------------------------------------------------------------------

Base.filter(mgr::ClusterTagManager, qargs::Q...; kw...) = filter(get_queryset(mgr), qargs...; kw...)
Juango.exclude(mgr::ClusterTagManager, qargs::Q...; kw...) = exclude(get_queryset(mgr), qargs...; kw...)
Base.get(mgr::ClusterTagManager, qargs::Q...; kw...) = get(get_queryset(mgr), qargs...; kw...)
Juango.order_by(mgr::ClusterTagManager, fields::Union{AbstractString,Symbol}...) = order_by(get_queryset(mgr), fields...)
Juango.values_list(mgr::ClusterTagManager, fields::Union{Symbol,AbstractString}...; kw...) = values_list(get_queryset(mgr), fields...; kw...)
Base.count(mgr::ClusterTagManager) = count(get_queryset(mgr))
Base.length(mgr::ClusterTagManager) = length(get_queryset(mgr))
Base.isempty(mgr::ClusterTagManager) = !exists(get_queryset(mgr))
Juango.exists(mgr::ClusterTagManager) = exists(get_queryset(mgr))
Base.first(mgr::ClusterTagManager) = first(get_queryset(mgr))
Base.getindex(mgr::ClusterTagManager, i) = get_queryset(mgr)[i]
Base.in(@nospecialize(x), mgr::ClusterTagManager) = x isa cluster_tag_model(mgr) && any(t -> t.pk == x.pk, collect(Any, get_queryset(mgr)))
Base.collect(mgr::ClusterTagManager) = collect(get_queryset(mgr))
Base.IteratorSize(::Type{ClusterTagManager}) = Base.SizeUnknown()
Base.eltype(::Type{ClusterTagManager}) = Any
function Base.iterate(mgr::ClusterTagManager)
    v = collect(Any, get_queryset(mgr))
    r = iterate(v)
    r === nothing ? nothing : (r[1], (v, r[2]))
end
Base.iterate(::ClusterTagManager, st) = (r = iterate(st[1], st[2]); r === nothing ? nothing : (r[1], (st[1], r[2])))
Juango.to_iterable(mgr::ClusterTagManager) = collect(Any, get_queryset(mgr))

Juango.tattr(mgr::ClusterTagManager, ::Val{:all}) = get_queryset(mgr)
Juango.tattr(mgr::ClusterTagManager, ::Val{:count}) = count(mgr)
Juango.tattr(mgr::ClusterTagManager, ::Val{:first}) = first(mgr)
Juango.tattr(mgr::ClusterTagManager, ::Val{:exists}) = exists(mgr)

# --- in forms -------------------------------------------------------------------------------------------------------

"A TaggableManager's form field (taggit's `TaggableManager.formfield`): a `TagField`, required unless the manager is `blank`."
function taggable_form_field(g::Juango.Field)
    f = Juango.TagField(; blank = g.blank, verbose_name = isempty(g.verbose_name) ? "Tags" : uppercasefirst(String(g.verbose_name)),
                        help_text = g.help_text)
    f.name = g.name
    # (its tag model: the editor's tag field autocompletes it, and keeps to its tags when they aren't free, admin/tags.jl)
    f.form === nothing && (f.form = Dict{Symbol,Any}())
    f.form[:tag_model] = Juango.taggit_tag_model(g)
    f
end
"An object's tags as a TagField shows them: its tags (those in memory for a ClusterTaggableManager)."
taggable_initial(@nospecialize(obj::Model), g::Juango.Field) =
    is_cluster_tags(g) ? collect(Any, getproperty(obj, g.name)::ClusterTagManager) :
    obj.pk === nothing ? Any[] : collect(Any, Juango.tags_for(obj; manager = g.name))
