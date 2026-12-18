# A cluster as data and back, and copies of clusters (django-modelcluster's models.py: serializable_data,
# from_serializable_data, to_json, from_json, copy_child_relation, copy_all_child_relations, copy_cluster) -----------
#
#     data = serializable_data(band)   # Dict: "pk", the fields, "members" => [Dict(...), ...], parental m2m keys
#     band2 = from_serializable_data(Band, data)       # unsaved, its members in memory
#     json = to_cluster_json(band); band3 = from_cluster_json(Band, json)
#
# Values are written as JSON holds them (Juango's serializer's `serial_value`: dates as text, a foreign key as its
# key); with USE_TZ, datetimes as UTC ("2014-08-01T16:01:42Z") and read back in the default time zone.

"A field's value as modelcluster's `get_field_value` writes it: a datetime made UTC with USE_TZ, a file stored first."
function cluster_field_value(@nospecialize(obj::Model), f::Juango.Field)
    v = Juango.field_data(obj, attname(f))
    if f.kind === :fk
        return Juango.serial_value(f, v)
    end
    if f.kind === :datetime && v !== nothing && settings.USE_TZ
        z = v isa DateTime ? Juango.make_aware(v, Juango.default_timezone()) : v
        z isa Juango.TimeZones.ZonedDateTime && (v = Juango.TimeZones.astimezone(z, Juango.UTC_TZ))
    end
    Juango.serial_value(f, v)
end

"""
    serializable_fields(obj) -> JSON.Object

The object's own fields as data (modelcluster's get_serializable_data_for_fields): `"pk"` and every field that's
serialized (not `no_serialize`), a foreign key as its key; no relations. A file just uploaded is stored first.
"""
function serializable_fields(@nospecialize(obj::Model))
    T = typeof(obj)
    data = getfield(obj, :_data)::Dict{Symbol,Any}
    any(f -> f.kind in Juango.FILE_KINDS && get(data, attname(f), nothing) isa Juango.UploadedFile, all_fields(T)) &&
        Juango.store_uploaded_files!(obj, data)
    pk = obj.pk
    d = Juango.JSON.Object{String,Any}("pk" => pk isa Juango.UUID ? string(pk) : pk)
    for f in all_fields(T)
        (f.primary_key && f.name === :id) && continue
        f.generated === nothing || continue
        cluster_serialized(f) || continue
        d[string(f.name)] = cluster_field_value(obj, f)
    end
    d
end

"""
    serializable_data(obj) -> JSON.Object

The object and its cluster as data (modelcluster's `serializable_data`): its fields (see `serializable_fields`), each
child relation as a list of its children's data (theirs nested), each ParentalManyToManyField as a list of keys.
The children are those in memory, else the saved ones. `from_serializable_data` reads it back.
"""
function serializable_data(@nospecialize(obj::Model))
    d = serializable_fields(obj)
    T = typeof(obj)
    for rel in child_relations(T)
        d[string(rel.name)] = Any[serializable_data(c) for c in getproperty(obj, rel.name)]
    end
    for f in child_m2m_relations(T)
        cluster_serialized(f) || continue
        d[string(f.name)] = Any[c.pk for c in getproperty(obj, f.name)]
    end
    cluster_tags_data!(d, obj)
    d
end
"A ClusterTaggableManager's tags in data: a list of their names (those in memory, else the saved ones), sorted."
function cluster_tags_data!(d::AbstractDict, @nospecialize(obj::Model))
    for g in cluster_tag_relations(typeof(obj))
        d[string(g.name)] = sort!(String[t.name for t in getproperty(obj, g.name)::ClusterTagManager])
    end
    d
end
"The tags data names, held in memory on `obj` (for a relation the data has)."
function cluster_tags_from_data!(@nospecialize(obj::Model), data::AbstractDict)
    for g in cluster_tag_relations(typeof(obj))
        names = get(data, string(g.name), nothing)
        names isa AbstractVector || continue
        set!(getproperty(obj, g.name)::ClusterTagManager, String[string(n) for n in names])
    end
    obj
end
"`to_cluster_json(obj)`: `serializable_data(obj)` as JSON text (modelcluster's `to_json`)."
to_cluster_json(@nospecialize(obj::Model)) = Juango.JSON.json(serializable_data(obj))

"A field's value from data (modelcluster's `field.to_python`); datetimes in the default time zone with USE_TZ."
function cluster_from_data(f::Juango.Field, @nospecialize(v))
    v === nothing && return nothing
    # (a datetime without an offset is a local time, as Django's to_python: not one stored in UTC, as a column's)
    x = f.kind === :datetime && v isa AbstractString && Juango.parse_aware_datetime(v) === nothing ?
        something(Juango.todatetime(v), Some(Juango.deserial_value(f, v))) : Juango.deserial_value(f, v)
    if f.kind === :datetime && settings.USE_TZ && x !== nothing
        tz = Juango.default_timezone()
        x = x isa Juango.TimeZones.ZonedDateTime ? Juango.TimeZones.astimezone(x, tz) : Juango.make_aware(x, tz)
    end
    x
end

"""
    model_from_serializable_data(Model, data; check_fks = true, strict_fks = false) -> obj or nothing

An unsaved object from its fields' data (modelcluster's function of the name), relations left aside but parental
many-to-many keys, which become objects. With `check_fks`, a foreign key whose object is gone follows its
`on_delete`: DO_NOTHING keeps it, SET_NULL clears it, CASCADE clears it, or with `strict_fks` gives `nothing` for
the whole object.
"""
function model_from_serializable_data(@nospecialize(T::Type), data::AbstractDict; check_fks::Bool = true, strict_fks::Bool = false)
    kw = Dict{Symbol,Any}()
    pk = get(data, "pk", nothing)
    kw[:pk] = Juango.pk_value(T, pk)
    m2m = Pair{Symbol,Any}[]
    for (k, v) in data
        k == "pk" && continue
        s = Symbol(k)
        f = cluster_find_field(T, s)
        if f === nothing
            # (a ClusterTaggableManager's names: set once the object is made)
            any(g -> g.name === s, cluster_tag_relations(T)) && v isa AbstractVector && (push!(m2m, s => String[string(n) for n in v]); continue)
            r = Juango.find_m2m(T, string(k))
            if r !== nothing && r[3]
                R = Juango.related_model(r[2])
                push!(m2m, s => (isempty(v) ? Any[] : collect(Any, filter(base_objects(R); id__in = collect(v)))))
            end
            continue
        end
        f.name === s || continue
        if f.kind === :fk
            if v === nothing
                kw[attname(f)] = nothing
                continue
            end
            R = Juango.related_model(f)
            to = something(Juango.fk_to_field(f), :id)
            cv = Juango.deserial_value(f, v)
            kw[attname(f)] = cv
            if check_fks && !exists(filter(base_objects(R); Dict(to => cv)...))
                od = f.on_delete
                if od === :DO_NOTHING
                elseif od === :CASCADE
                    strict_fks && return nothing
                    kw[attname(f)] = nothing
                elseif od === :SET_NULL
                    kw[attname(f)] = nothing
                else
                    throw(ArgumentError("can't currently handle on_delete types other than CASCADE, SET_NULL and DO_NOTHING"))
                end
            end
        else
            kw[f.name] = cluster_from_data(f, v)
        end
    end
    obj = T(; kw...)
    # (a key of the model's own fields, such as AutoField(primary_key = true) named custom_id: the object stands for the
    # stored row, as a row read from the database does, and as `pk` gives an `id` model's. Without it the object
    # doesn't equal its row, and publishing a revision would delete and re-insert the children it keeps.)
    if Juango.is_composite(T) && pk !== nothing
        d = getfield(obj, :_data)::Dict{Symbol,Any}
        d[:id] = Juango.composite_pk(T, d)
    end
    for (s, objs) in m2m
        setproperty!(obj, s, objs)
    end
    obj
end

"""
    from_serializable_data(Model, data; check_fks = true, strict_fks = false) -> obj or nothing

An unsaved object and its cluster from `serializable_data`'s data (modelcluster's `from_serializable_data`): children
in memory (theirs nested), parental many-to-many objects; saving it writes them all. Dangling foreign keys as
`model_from_serializable_data` (children are read with `strict_fks`, so a child whose CASCADE key is gone is dropped).
"""
function from_serializable_data(@nospecialize(T::Type), data::AbstractDict; check_fks::Bool = true, strict_fks::Bool = false)
    obj = model_from_serializable_data(T, data; check_fks = check_fks, strict_fks = strict_fks)
    obj === nothing && return nothing
    for rel in child_relations(T)
        list = get(data, string(rel.name), nothing)
        list === nothing && continue
        children = Any[]
        for cd in list
            c = from_serializable_data(rel.model, cd; check_fks = check_fks, strict_fks = true)
            c === nothing || push!(children, c)
        end
        setproperty!(obj, rel.name, children)
    end
    obj
end
"`from_cluster_json(Model, json; check_fks, strict_fks)`: `from_serializable_data` from JSON text (modelcluster's `from_json`)."
from_cluster_json(@nospecialize(T::Type), json::AbstractString; kw...) = from_serializable_data(T, Juango.JSON.parse(json); kw...)

# --- copies ----------------------------------------------------------------------------------------------------------

cluster_relation(@nospecialize(T::Type), r::ChildRelation) = r
function cluster_relation(@nospecialize(T::Type), name::Union{Symbol,AbstractString})
    for r in child_relations(T)
        r.name === Symbol(name) && return r
    end
    throw(ArgumentError("copy_child_relation can only be used for relationships defined with a ParentalKey ($(nameof(T)) has none named '$name')"))
end

"""
    copy_child_relation(source, relation, target; commit = false, append = false) -> Dict

Copy the children of one relation (a `ChildRelation` or its name) from `source` to `target` (modelcluster's
`copy_child_relation`): each child is copied with `copy_cluster` (its own children too), unsaved, into the target's
relation in memory, replacing what it held unless `append`. `commit = true` writes them at once (an `IntegrityError`
for an unsaved target). The result maps `(relation, old_pk) => new_child`, and `(relation, nothing) => [new_children...]`
for children that weren't saved.
"""
function copy_child_relation(@nospecialize(source::Model), rel, @nospecialize(target::Model); commit::Bool = false, append::Bool = false)
    rel = cluster_relation(typeof(source), rel)
    map = Dict{Any,Any}()
    tm = getproperty(target, rel.name)::DeferringRelatedManager
    atomic() do
        append || clear!(tm)
        for child in order_by(getproperty(source, rel.name)::DeferringRelatedManager, "pk")
            old = child.pk
            c, _ = copy_cluster(child)
            add!(tm, c)
            if old === nothing
                push!(get!(Vector{Any}, map, (rel, nothing)), c)
            else
                map[(rel, old)] = c
            end
        end
        commit && commit!(tm)
    end
    map
end

"""
    copy_all_child_relations(source, target; exclude = [], commit = false, append = false) -> Dict

`copy_child_relation` for every child relation of `source` but those named in `exclude`; the maps merged. Its
ClusterTaggableManagers' tags are copied too.
"""
function copy_all_child_relations(@nospecialize(source::Model), @nospecialize(target::Model); exclude = Symbol[], commit::Bool = false, append::Bool = false)
    ex = Set{Symbol}(Symbol(x) for x in something(exclude, Symbol[]))
    map = Dict{Any,Any}()
    for rel in child_relations(typeof(source))
        rel.name in ex && continue
        merge!(map, copy_child_relation(source, rel, target; commit = commit, append = append))
    end
    # (its ClusterTaggableManagers' tags: in Wagtail's a ClusterTaggableManager's tagged items are a child relation)
    for g in cluster_tag_relations(typeof(source))
        g.name in ex && continue
        tm = getproperty(target, g.name)::ClusterTagManager
        tags = collect(Any, getproperty(source, g.name)::ClusterTagManager)
        append ? add!(tm, tags...) : set!(tm, tags)
        commit && commit!(tm)
    end
    map
end

"""
    copy_cluster(obj; exclude_fields = []) -> (copy, child_object_map)

An unsaved copy of the object and its cluster (modelcluster's `copy_cluster`): its fields (foreign keys by key; the
primary key left out), its ParentalManyToManyField objects, and copies of its children (theirs too, as
`copy_all_child_relations`, whose map it returns). Ordinary many-to-many fields aren't copied; `exclude_fields` names
fields and relations to leave out.
"""
function copy_cluster(@nospecialize(obj::Model); exclude_fields = Symbol[])
    T = typeof(obj)
    ex = Set{Symbol}(Symbol(x) for x in something(exclude_fields, Symbol[]))
    kw = Dict{Symbol,Any}()
    for f in all_fields(T)
        (f.primary_key || f.name in ex) && continue
        f.generated === nothing || continue
        kw[attname(f)] = copy_field_value(Juango.field_data(obj, attname(f)))
    end
    c = T(; kw...)
    for f in child_m2m_relations(T)
        f.name in ex && continue
        vals = collect(Any, getproperty(obj, f.name))
        isempty(vals) || setproperty!(c, f.name, vals)
    end
    c, copy_all_child_relations(obj, c; exclude = ex)
end
copy_field_value(@nospecialize(v)) = v isa Union{AbstractDict,AbstractVector} ? deepcopy(v) : v
