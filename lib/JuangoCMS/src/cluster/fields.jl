# Clusters: a parent object and its child objects edited and kept together in memory until the parent is saved
# (django-modelcluster's fields.py and ClusterableModel.save) ------------------------------------------------------
#
#     @model struct Band
#         name = CharField(max_length = 255)
#     end
#     @model struct BandMember
#         band = ParentalKey(Band; related_name = :members)
#         name = CharField(max_length = 255)
#     end
#
#     beatles = Band(name = "The Beatles", members = [BandMember(name = "John"), BandMember(name = "Paul")])
#     count(beatles.members)                   # 2, no query: a FakeQuerySet over the objects in memory
#     add!(beatles.members, BandMember(name = "George"))     # in memory too (remove!, set!, clear!, create)
#     save!(beatles)                           # the band, then its members: new ones inserted, changed ones updated,
#                                              # ones no longer in the list deleted
#
# Any model can be a cluster's parent (Juango has no ClusterableModel base): `save!` commits the relations held in memory
# through a post_save receiver, and only on a full save or for the relations named in `update_fields`
# (`save!(band; update_fields = [:name, :members])`). An object with nothing in memory saves with no extra query.

"""
    ParentalKey(Parent; related_name = nothing, on_delete = :CASCADE, kw...)

A `ForeignKey` to a cluster's parent (modelcluster's ParentalKey): `parent.<related_name>` keeps its objects in memory
when they're assigned (`parent.members = [...]`, `Parent(; members = [...])`) or changed with `add!`, `remove!`,
`set!`, `clear!` and `create`, until the parent is saved. Its form options (`fld.form`) hold the related manager.
"""
function ParentalKey(to; on_delete = :CASCADE, kw...)
    f = ForeignKey(to; on_delete = on_delete, kw...)
    f.form = merge(something(f.form, Dict{Symbol,Any}()),
                   Dict{Symbol,Any}(:related_manager => cluster_manager, :related_manager_set => cluster_assign!, :parental => true))
    f
end

"""
    ParentalManyToManyField(Other; serialize = true, kw...)

A `ManyToManyField` whose links are kept in memory until the object is saved (modelcluster's
ParentalManyToManyField): `article.authors = [a, b]`, `add!(article.authors, c)`, then `save!(article)` writes them.
`serialize = false` leaves it out of `serializable_data`.
"""
function ParentalManyToManyField(to; serialize::Bool = true, kw...)
    f = ManyToManyField(to; kw...)
    f.form = merge(something(f.form, Dict{Symbol,Any}()),
                   Dict{Symbol,Any}(:related_manager => cluster_manager, :related_manager_set => cluster_assign!, :parental_m2m => true,
                                    :serialize => serialize))
    f
end

"`no_serialize(field)`: the field left out of `serializable_data` and `to_cluster_json` (Django's `serialize = False`)."
no_serialize(f::Juango.Field) = (f.form = something(f.form, Dict{Symbol,Any}()); f.form[:serialize] = false; f)
cluster_serialized(f::Juango.Field) = f.form === nothing || get(f.form, :serialize, true) !== false
is_parental_key(f) = f.form !== nothing && get(f.form, :parental, false) === true
is_parental_m2m(f) = f.form !== nothing && get(f.form, :parental_m2m, false) === true

"""
    @abstract_model struct Orderable

An abstract model for child objects kept in order (Wagtail's Orderable): a `sort_order` field, not editable, and
`Meta(ordering = ["sort_order"], sort_order_field = :sort_order)`. A ClusterForm's formset of such children has an
ORDER field and writes the rows' order into `sort_order`.

    @model struct GalleryImage <: Orderable
        page = ParentalKey(GalleryPage; related_name = :images)
        caption = CharField(max_length = 250, blank = true)
    end
"""
@abstract_model struct Orderable
    sort_order = IntegerField(null = true, blank = true, editable = false)
    Meta(ordering = ["sort_order"], sort_order_field = :sort_order)
end
"The field a model keeps its order in (`Meta(sort_order_field = :sort_order)`, as Orderable has), or nothing."
sort_order_field(@nospecialize(T::Type)) = (v = get(modelmeta(T).extra, :sort_order_field, nothing); v === nothing ? nothing : Symbol(v))

# --- the relations ---------------------------------------------------------------------------------------------------

"""
A child relation of a cluster's parent (modelcluster's RelatedObject for a ParentalKey): `name` is the accessor on the
parent (`:members`), `model` the child model and `field` its ParentalKey.
"""
struct ChildRelation
    name::Symbol
    model::Type
    field::Juango.Field
end
Base.show(io::IO, r::ChildRelation) = print(io, "<ChildRelation: ", r.name, " (", nameof(r.model), ".", r.field.name, ")>")

"""
    child_relations(Model) -> Vector{ChildRelation}

The model's child relations, those of its multi-table parents included (modelcluster's get_all_child_relations).
"""
child_relations(@nospecialize(T::Type)) = Juango.cached_relations(compute_child_relations, :juangocms_child_relations, T)::Vector{ChildRelation}
Base.@nospecializeinfer function compute_child_relations(@nospecialize(T::Type))
    out = ChildRelation[]
    # (a TaggableManager's through model with a ParentalKey, Wagtail's TaggedItemBase subclass: its manager keeps its rows)
    tagged = Any[Juango.related_model(g) for g in Juango.generic_relations(T) if Juango.is_taggit_manager(g) && Juango.grel_is_direct(g)]
    for (rn, M, rf) in Juango.reverse_relations(T)
        is_parental_key(rf) && !any(r -> r.name === rn, out) && !(M in tagged) && push!(out, ChildRelation(rn, M, rf))
    end
    out
end
"""
    child_m2m_relations(Model) -> Vector{Field}

The model's ParentalManyToManyFields, those of its multi-table parents included (modelcluster's get_all_child_m2m_relations).
"""
child_m2m_relations(@nospecialize(T::Type)) = Juango.cached_relations(compute_child_m2m, :juangocms_child_m2m, T)::Vector{Juango.Field}
Base.@nospecializeinfer compute_child_m2m(@nospecialize(T::Type)) =
    Juango.Field[r[2] for r in Juango.m2m_relations(T) if r[3] && is_parental_m2m(r[2])]
has_cluster_relations(@nospecialize(T::Type)) = !isempty(child_relations(T)) || !isempty(child_m2m_relations(T)) || !isempty(cluster_tag_relations(T))

# --- the deferring manager ------------------------------------------------------------------------------------------

"""
What `parent.<relation>` gives for a ParentalKey's reverse side or a ParentalManyToManyField (modelcluster's
DeferringRelatedManager and DeferringManyRelatedManager). `get_queryset(mgr)` is a `FakeQuerySet` over the objects
in memory, or (none in memory, the parent saved) the relation's queryset; `filter`, `get`, `count`, `first`,
iteration and the other queryset functions go to it. `add!`, `remove!`, `set!`, `clear!` and `create` change the
objects in memory only; `commit!(mgr)` (or saving the parent) writes them. `mgr.model` is the related model.
"""
struct DeferringRelatedManager
    instance::Model
    name::Symbol
    model::Type
    field::Juango.Field        # the ParentalKey (reverse side) or the ParentalManyToManyField
    many::Bool
    live::Juango.QuerySet      # the relation's queryset (prefetched rows included)
end
Base.show(io::IO, m::DeferringRelatedManager) = print(io, "<DeferringRelatedManager: ", nameof(typeof(m.instance)), ".", m.name, ">")

"The relation's objects in memory, by name (`instance._cluster_related_objects`), or nothing."
function cluster_pending(@nospecialize(m::Model), create::Bool = false)
    c = getfield(m, :_cache)::Dict{Symbol,Any}
    create ? get!(Dict{Symbol,Vector{Any}}, c, :__cluster)::Dict{Symbol,Vector{Any}} : get(c, :__cluster, nothing)
end

# the related manager hook (Juango.related_manager_hook): obj.members
Base.@nospecializeinfer function cluster_manager(@nospecialize(m::Model), s::Symbol, @nospecialize(qs))
    T = typeof(m)
    r = Juango.find_m2m(T, string(s))
    if r !== nothing && r[3]
        return DeferringRelatedManager(m, s, Juango.related_model(r[2]), r[2], true, qs)
    end
    for (rn, M, rf) in Juango.reverse_relations(T)
        rn === s && return DeferringRelatedManager(m, s, M, rf, false, qs)
    end
    throw(ArgumentError("$(nameof(T)) has no cluster relation '$s'"))
end
# the related assignment hook (Juango.related_assign_hook): obj.members = [...], T(; members = [...])
Base.@nospecializeinfer cluster_assign!(@nospecialize(m::Model), s::Symbol, @nospecialize(v)) = (set!(getproperty(m, s)::DeferringRelatedManager, v); nothing)

"""
    get_queryset(mgr::DeferringRelatedManager)

The relation's objects (modelcluster's `manager.all()`): a FakeQuerySet over those in memory, an empty one for an
unsaved parent with none, else the relation's queryset.
"""
function Juango.get_queryset(mgr::DeferringRelatedManager)
    p = cluster_pending(mgr.instance)
    items = p === nothing ? nothing : get(p, mgr.name, nothing)
    if items === nothing
        mgr.instance.pk === nothing && return FakeQuerySet(mgr.model, Any[])
        return mgr.live
    end
    FakeQuerySet(mgr.model, items)
end
"Whether the relation's objects are held in memory (modelcluster's `is_deferring`)."
function is_deferring(mgr::DeferringRelatedManager)
    p = cluster_pending(mgr.instance)
    p !== nothing && haskey(p, mgr.name)
end

"The mutable list of the relation's objects in memory, made from the database's when there's none yet."
function cluster_object_list(mgr::DeferringRelatedManager)
    p = cluster_pending(mgr.instance, true)
    get!(p, mgr.name) do
        mgr.instance.pk === nothing ? Any[] : collect(Any, mgr.live)
    end
end

function Juango.add!(mgr::DeferringRelatedManager, objs...)
    items = cluster_object_list(mgr)
    for t in objs
        mgr.many && t.pk === nothing &&
            throw(ArgumentError("\"$(repr(t))\" needs to have a primary key value before it can be added to a parental many-to-many relation."))
        j = findfirst(x -> x == t, items)
        j === nothing ? push!(items, t) : (items[j] = t)     # (the same object again: the new one replaces it)
        mgr.many || setproperty!(t, mgr.field.name, mgr.instance)
    end
    sort_by_model_ordering!(mgr.model, items)
    mgr
end
function Juango.remove!(mgr::DeferringRelatedManager, objs...)
    items = cluster_object_list(mgr)
    filter!(x -> !any(o -> o == x, objs), items)
    mgr
end
Juango.clear!(mgr::DeferringRelatedManager) = set!(mgr, Any[])
function Juango.set!(mgr::DeferringRelatedManager, objs; kw...)
    objs isa Union{Number,AbstractString,Symbol,Model,Nothing} &&
        throw(ArgumentError("set!(relation, objs): objs must be a collection of objects, not $(repr(objs))"))
    objs = collect(Any, objs)
    if mgr.many && !isempty(objs) && !(objs[1] isa Model)
        # keys (a fixture's): written at once by the relation's own manager, as modelcluster's
        set!(Juango.chain(mgr.live; owner = mgr.live.owner), objs)
        return mgr
    end
    mgr.many || foreach(o -> setproperty!(o, mgr.field.name, mgr.instance), objs)
    sort_by_model_ordering!(mgr.model, objs)
    cluster_pending(mgr.instance, true)[mgr.name] = objs
    mgr
end
"`create(parent.members; kw...)`: a new child in the relation's list (in memory, not saved)."
function Juango.create(mgr::DeferringRelatedManager; kw...)
    items = cluster_object_list(mgr)
    o = mgr.model(; kw...)
    mgr.many || setproperty!(o, mgr.field.name, mgr.instance)
    push!(items, o)
    o
end

"""
    commit!(parent.members)

Write the relation's objects in memory to the database (modelcluster's `commit()`): children no longer in the list
are deleted and the rest saved with their key set to the parent (their own children with them); a
ParentalManyToManyField's links are added and removed. Afterwards the relation reads the database again. An
`IntegrityError` if the parent isn't saved.
"""
function commit!(mgr::DeferringRelatedManager)
    inst = mgr.instance
    inst.pk === nothing && throw(Juango.IntegrityError("Cannot commit relation '$(mgr.name)' on an unsaved model"))
    p = cluster_pending(inst)
    items = p === nothing ? nothing : get(p, mgr.name, nothing)
    items === nothing && return mgr
    fresh = getproperty(inst, mgr.name)::DeferringRelatedManager        # (the queryset for the parent's key now)
    live = Juango.chain(fresh.live; owner = fresh.live.owner)           # (not its prefetched rows)
    atomic(savepoint = false) do
        have = collect(Any, live)
        if mgr.many
            gone = Any[x for x in have if !any(y -> y == x, items)]
            new = Any[x for x in items if !any(y -> y == x, have)]
            isempty(gone) || remove!(live, gone...)
            isempty(new) || add!(live, new...)
        else
            for x in have
                any(y -> y == x, items) || delete!(x)
            end
            for x in items
                setproperty!(x, mgr.field.name, inst)
                save!(x)
            end
        end
    end
    delete!(p, mgr.name)
    isempty(p) && delete!(getfield(inst, :_cache)::Dict{Symbol,Any}, :__cluster)
    Juango.forget_prefetched!(inst, mgr.name)
    mgr
end

"""
    commit_cluster!(obj, update_fields = nothing)

Commit the relations `obj` holds in memory (all of them, or those named in `update_fields`): what `save!` does through
its post_save receiver. Nothing in memory: nothing done, no query.
"""
function commit_cluster!(@nospecialize(obj::Model), update_fields = nothing)
    cluster_pending(obj) === nothing && return obj
    T = typeof(obj)
    for name in vcat(Symbol[r.name for r in child_relations(T)], Symbol[f.name for f in child_m2m_relations(T)])
        p = cluster_pending(obj)
        (p === nothing || !haskey(p, name)) && continue
        update_fields === nothing || name in update_fields || continue
        commit!(getproperty(obj, name)::DeferringRelatedManager)
    end
    for g in cluster_tag_relations(T)                   # (its ClusterTaggableManagers' tags: cluster/tags.jl)
        p = cluster_pending(obj)
        (p === nothing || !haskey(p, g.name)) && continue
        update_fields === nothing || g.name in update_fields || continue
        commit!(getproperty(obj, g.name)::ClusterTagManager)
    end
    obj
end

"The post_save receiver committing clusters (connected once, active only for models with cluster relations)."
struct ClusterCommitReceiver end
function (::ClusterCommitReceiver)(sender; instance = nothing, update_fields = nothing, kw...)
    instance isa Model && commit_cluster!(instance, update_fields)
    nothing
end
Juango.receiver_active(::ClusterCommitReceiver, @nospecialize(sender)) = sender isa Type && sender <: Model && has_cluster_relations(sender)
connect_cluster_receiver!() = Juango.connect!(Juango.post_save, ClusterCommitReceiver(); dispatch_uid = "cms_cluster_commit")

# --- delegation: the manager reads as its queryset -----------------------------------------------------------------

Base.filter(mgr::DeferringRelatedManager, qargs::Q...; kw...) = filter(get_queryset(mgr), qargs...; kw...)
Juango.exclude(mgr::DeferringRelatedManager, qargs::Q...; kw...) = exclude(get_queryset(mgr), qargs...; kw...)
Base.get(mgr::DeferringRelatedManager, qargs::Q...; kw...) = get(get_queryset(mgr), qargs...; kw...)
Juango.order_by(mgr::DeferringRelatedManager, fields::Union{AbstractString,Symbol}...) = order_by(get_queryset(mgr), fields...)
Base.values(mgr::DeferringRelatedManager, fields::Union{Symbol,AbstractString}...) = values(get_queryset(mgr), fields...)
Juango.values_list(mgr::DeferringRelatedManager, fields::Union{Symbol,AbstractString}...; kw...) = values_list(get_queryset(mgr), fields...; kw...)
Juango.distinct(mgr::DeferringRelatedManager, fields::Union{Symbol,AbstractString}...) = Juango.distinct(get_queryset(mgr), fields...)
Juango.none(mgr::DeferringRelatedManager) = Juango.none(get_queryset(mgr))
Juango.select_related(mgr::DeferringRelatedManager, paths...) = select_related(get_queryset(mgr), paths...)
Juango.prefetch_related(mgr::DeferringRelatedManager, lookups...) = Juango.prefetch_related(get_queryset(mgr), lookups...)
Base.count(mgr::DeferringRelatedManager) = count(get_queryset(mgr))
Base.length(mgr::DeferringRelatedManager) = length(get_queryset(mgr))
Base.isempty(mgr::DeferringRelatedManager) = !exists(get_queryset(mgr))
Juango.exists(mgr::DeferringRelatedManager) = exists(get_queryset(mgr))
Base.first(mgr::DeferringRelatedManager) = first(get_queryset(mgr))
Base.last(mgr::DeferringRelatedManager) = last(get_queryset(mgr))
Base.getindex(mgr::DeferringRelatedManager, i) = get_queryset(mgr)[i]
Base.in(@nospecialize(x), mgr::DeferringRelatedManager) = (q = get_queryset(mgr); q isa FakeQuerySet ? x in q : x isa Model && x.pk !== nothing && x in q)
Base.collect(mgr::DeferringRelatedManager) = collect(get_queryset(mgr))
Base.IteratorSize(::Type{DeferringRelatedManager}) = Base.SizeUnknown()
Base.eltype(::Type{DeferringRelatedManager}) = Any
function Base.iterate(mgr::DeferringRelatedManager)
    v = collect(Any, get_queryset(mgr))
    r = iterate(v)
    r === nothing ? nothing : (r[1], (v, r[2]))
end
Base.iterate(::DeferringRelatedManager, st) = (r = iterate(st[1], st[2]); r === nothing ? nothing : (r[1], (st[1], r[2])))
Juango.to_iterable(mgr::DeferringRelatedManager) = collect(Any, get_queryset(mgr))

Juango.tattr(mgr::DeferringRelatedManager, ::Val{:all}) = get_queryset(mgr)
Juango.tattr(mgr::DeferringRelatedManager, ::Val{:count}) = count(mgr)
Juango.tattr(mgr::DeferringRelatedManager, ::Val{:first}) = first(mgr)
Juango.tattr(mgr::DeferringRelatedManager, ::Val{:last}) = last(mgr)
Juango.tattr(mgr::DeferringRelatedManager, ::Val{:exists}) = exists(mgr)

# --- checks ----------------------------------------------------------------------------------------------------------

"""
    parental_key_issues(Model) -> Vector{CheckMessage}

modelcluster's checks of a model's ParentalKeys: a `related_name` of `+` (no accessor) is modelcluster.E002. (Every
Juango model can be a cluster's parent, so modelcluster.E001 doesn't apply.)
"""
parental_key_issues(@nospecialize(T::Type)) =
    reduce(vcat, (parental_key_field_issues(f) for f in modelmeta(T).fields if is_parental_key(f)); init = Juango.CheckMessage[])
"modelcluster's checks of one ParentalKey (see `parental_key_issues`)."
function parental_key_field_issues(f::Juango.Field)
    out = Juango.CheckMessage[]
    f.related_name !== nothing && startswith(string(f.related_name), "+") &&
        push!(out, Juango.CheckMessage(:error, "related_name='+' is not allowed on ParentalKey fields";
                                       id = "modelcluster.E002", hint = "Either change it to a valid name or remove it"))
    out
end
register_cluster_checks!() = Juango.register_check!(() -> reduce(vcat, (parental_key_issues(T) for T in Juango.all_models() if Juango.in_checked_apps(T)); init = Juango.CheckMessage[]);
                                                    tags = [:models])
