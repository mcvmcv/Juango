# The reference index (Wagtail's wagtail.models.reference_index): which objects refer to which, so an image, a document,
# a snippet or a page can say where it's used. References come from foreign keys, generic foreign keys, rich text (its
# links' and embeds' `extract_references`), StreamFields (each block's `extract_references`: choosers, and structs,
# lists and streams of them) and child objects (ParentalKey relations, recorded against their parent).
#
#     get_references_to(image)                     # a queryset of ReferenceIndex rows pointing at the image
#     groups = get_grouped_references_to(image)    # ReferenceGroups: (source object, its references) for each object
#     length(groups); groups.is_protected          # how many objects use it; whether one of them PROTECTs it
#     describe_source_field(ref); describe_on_delete(ref)   # "Stream field → Image", "will unset the reference"
#
# Saving an object updates its rows (when the transaction commits, as Wagtail's task), deleting one removes its rows and
# those pointing at it; `manage.jl rebuild_references_index` rebuilds them all.

"""
    ReferenceIndex

A reference from one object to another (Wagtail's ReferenceIndex). The source is `content_type` (its own model),
`base_content_type` (the topmost multi-table parent's, which lookups use) and `object_id`; the target `to_content_type`
(its base model's) and `to_object_id`. `model_path` is the dotted path to the field on the source's model (`body.image`,
`carousel_items.item.image`), `content_path` the path to the value in this object (`body.<block id>`,
`carousel_items.<child id>.image`).
"""
@model struct ReferenceIndex
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"))
    base_content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"))
    object_id = CharField(max_length = 255, verbose_name = "object id")
    to_content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"))
    to_object_id = CharField(max_length = 255, verbose_name = "object id")
    model_path = TextField()
    content_path = TextField()
    content_path_hash = UUIDField()
    Meta(table = "cms_referenceindex", app_label = "cms", verbose_name = "reference index", verbose_name_plural = "reference indexes",
         unique_together = [(:base_content_type, :object_id, :to_content_type, :to_object_id, :content_path_hash)],
         indexes = [Index(fields = ["base_content_type", "object_id"], name = "referenceindex_source_object"),
                    Index(fields = ["to_content_type", "to_object_id"], name = "referenceindex_target_object")])
end
Base.show(io::IO, r::ReferenceIndex) =
    print(io, "ReferenceIndex ", r.object_id, " (", r.content_type_id, ") -> ", r.to_object_id, " (", r.to_content_type_id, ") at ", r.content_path)

# --- which models and fields are indexed --------------------------------------------------------------------------------

"""
    reference_index_ignore(::Type{MyModel}) = true

Leave a model out of the reference index, as the source of references and as their target (Wagtail's
`wagtail_reference_index_ignore = True` on a model). Revisions, renditions, log entries, tagged items and the index
itself are left out.
"""
reference_index_ignore(@nospecialize(T::Type)) = false
reference_index_ignore(::Type{ReferenceIndex}) = true
reference_index_ignore(::Type{Revision}) = true
reference_index_ignore(::Type{<:AbstractRendition}) = true
reference_index_ignore(::Type{<:BaseLogEntry}) = true
reference_index_ignore(::Type{<:Juango.ItemBase}) = true          # (tagged items: taggit's, or a through model's)

"""
    reference_index_ignore!(field) -> field

Leave a field out of the reference index (Wagtail's `field.wagtail_reference_index_ignore = True`):
`snippet_type = reference_index_ignore!(ForeignKey(ContentType; null = true))`.
"""
function reference_index_ignore!(f::Juango.Field)
    f.form = something(f.form, Dict{Symbol,Any}())
    f.form[:reference_index_ignore] = true
    f
end
# (the fields Wagtail marks: a page's type, owner, alias and lock, the locale of translatable models, who uploaded an
# image or a document)
const REFIDX_IGNORED_FIELDS = Any[(Page, :content_type), (Page, :owner), (Page, :alias_of), (Page, :locked_by), (Page, :locale),
                                  (TranslatableMixin, :locale), (BootstrapTranslatableMixin, :locale), (LockableMixin, :locked_by),
                                  (LockableRevisionMixin, :locked_by), (LockableDraftStateMixin, :locked_by),
                                  (AbstractImage, :uploaded_by_user), (AbstractDocument, :uploaded_by_user)]
function refidx_field_ignored(f::Juango.Field)
    f.form !== nothing && get(f.form, :reference_index_ignore, false) === true && return true
    M = f.model
    M isa Type || return false
    for (S, n) in REFIDX_IGNORED_FIELDS
        f.name === n && M <: S && return true
    end
    false
end
# (a ForeignKey: Django's many_to_one; a OneToOneField isn't one)
refidx_many_to_one(f::Juango.Field) = f.kind === :fk && !f.one_to_one
"Whether a field has an `extract_references` of its own: a StreamField or a rich text field."
refidx_has_extractor(f::Juango.Field) = f.kind === :streamfield || f.widget isa RichTextArea
refidx_fk_ignored(f::Juango.Field) = refidx_field_ignored(f) || is_parental_key(f) || reference_index_ignore(Juango.related_model(f))

"""
    model_is_indexable(Model; allow_child_models = false) -> Bool

Whether a model may have references worth recording (Wagtail's `ReferenceIndex.model_is_indexable`): a foreign key or
generic foreign key that isn't ignored, a StreamField or rich text field, or a child relation whose model is indexable.
A model with a ParentalKey isn't (its references are recorded against its parent) unless `allow_child_models`.
"""
Base.@nospecializeinfer function model_is_indexable(@nospecialize(T::Type); allow_child_models::Bool = false)
    reference_index_ignore(T) && return false
    fields = all_fields(T)
    !allow_child_models && any(is_parental_key, fields) && return false
    for f in fields
        if refidx_many_to_one(f)
            refidx_fk_ignored(f) && continue
            return true
        end
        refidx_has_extractor(f) && return true
    end
    for g in Juango.generic_fks(T)
        refidx_field_ignored(g) || return true
    end
    for r in child_relations(T)
        model_is_indexable(r.model; allow_child_models = true) && return true
    end
    false
end

"The models registered for the reference index (Wagtail's `ReferenceIndex.register_model`)."
const REFERENCE_INDEX_MODELS = IdDict{Any,Bool}()
"""
    register_reference_index_model!(Model)

Index a model's references (Wagtail's `ReferenceIndex.register_model`), if it's indexable. Page types, the image and
document models and the models of registered viewsets (snippets included) are indexed without it.
"""
function register_reference_index_model!(@nospecialize(T::Type))
    haskey(REFERENCE_INDEX_MODELS, T) && return nothing
    REFERENCE_INDEX_MODELS[T] = true
    Juango.invalidate_relations!()
    nothing
end
refidx_compute_indexed(@nospecialize(T::Type)) =
    !(T <: Juango.AutoThrough) && (is_page_model(T) || T === get_image_model() || T === get_document_model() ||
                                   haskey(REFERENCE_INDEX_MODELS, T)) && model_is_indexable(T)
"""
    is_indexed(Model) -> Bool

Whether the model's objects are sources in the reference index (Wagtail's `ReferenceIndex.is_indexed`): a page type, the
image or document model, or a model registered (`register_reference_index_model!`, a viewset's), that's indexable.
"""
is_indexed(@nospecialize(T::Type)) = Juango.cached_relations(refidx_compute_indexed, :juangocms_refidx_indexed, T)::Bool

Base.@nospecializeinfer function refidx_compute_tracked(@nospecialize(T::Type))
    is_indexed(T) && return true
    model_is_indexable(T; allow_child_models = true) || return false
    any(f -> is_parental_key(f) && refidx_parent_tracked(Juango.related_model(f)), all_fields(T))
end
# (a child relation of the model or of one of its multi-table children, which have its relations too)
Base.@nospecializeinfer refidx_parent_tracked(@nospecialize(P::Type)) =
    is_reference_tracked(P) || any(refidx_parent_tracked, Juango.child_models(P))
"""
    is_reference_tracked(Model) -> Bool

Whether saving and deleting the model's objects updates the reference index (Wagtail's `ReferenceIndex.tracked_models`):
the indexed models and the indexable child models of their child relations.
"""
is_reference_tracked(@nospecialize(T::Type)) = Juango.cached_relations(refidx_compute_tracked, :juangocms_refidx_tracked, T)::Bool

# --- extracting references ----------------------------------------------------------------------------------------------

"""
The base content type of a model or object (Wagtail's `ReferenceIndex._get_base_content_type`): its topmost multi-table
parent's, which references are looked up by.
"""
Base.@nospecializeinfer function refidx_base_ct(@nospecialize(T::Type))
    as = Juango.ancestors(T)
    get_for_model(isempty(as) ? Juango.concrete_model(T) : last(as); for_concrete_model = false)
end
refidx_base_ct(@nospecialize(obj::Model)) = refidx_base_ct(typeof(obj))

const RICH_TEXT_LINK_REFERENCES = Dict{String,Function}()
const RICH_TEXT_EMBED_REFERENCES = Dict{String,Function}()
"""
    register_rich_text_reference_extractor!(:link, linktype, f)
    register_rich_text_reference_extractor!(:embed, embedtype, f)

What a rich text link (`<a linktype="page" id="3">`) or embed refers to, for the reference index (Wagtail's link and embed
handlers' `extract_references`): `f(attrs)` gets the tag's attributes and returns `(model, id, model_path,
content_path)` tuples. Page links, document links and image embeds are built in.
"""
function register_rich_text_reference_extractor!(kind::Symbol, tagtype::AbstractString, f::Function)
    kind in (:link, :embed) || throw(ArgumentError("kind must be :link or :embed, not $(repr(kind))"))
    (kind === :link ? RICH_TEXT_LINK_REFERENCES : RICH_TEXT_EMBED_REFERENCES)[String(tagtype)] = f
    nothing
end
refidx_id_reference(M) = attrs -> haskey(attrs, "id") ? Any[(M isa Function ? M() : M, attrs["id"], "", "")] : Any[]
function register_default_reference_extractors!()
    register_rich_text_reference_extractor!(:link, "page", refidx_id_reference(Page))
    register_rich_text_reference_extractor!(:link, "document", refidx_id_reference(get_document_model))
    register_rich_text_reference_extractor!(:embed, "image", refidx_id_reference(get_image_model))
end

"""
    extract_references_from_rich_text(html) -> Vector

The objects rich text (as stored) refers to: `(model, id, "", "")` for each link and embed whose type has a reference
extractor (Wagtail's `extract_references_from_rich_text`).
"""
function extract_references_from_rich_text(html::AbstractString)
    out = Any[]
    for m in eachmatch(FIND_A_TAG, html)
        attrs = extract_attrs(m.captures[1])
        t = link_type(attrs)
        f = t === nothing ? nothing : get(RICH_TEXT_LINK_REFERENCES, t, nothing)
        f === nothing || append!(out, f(attrs))
    end
    for m in eachmatch(FIND_EMBED_TAG, html)
        attrs = extract_attrs(m.captures[1])
        f = get(RICH_TEXT_EMBED_REFERENCES, get(attrs, "embedtype", ""), nothing)
        f === nothing || append!(out, f(attrs))
    end
    out
end
extract_references_from_rich_text(::Nothing) = Any[]

# Blocks' extract_references (Wagtail's Block.extract_references): (model, id, model path, content path) for each object a
# value refers to. The choosers' are with their blocks (images/blocks.jl, documents/models.jl, admin/snippets.jl).
extract_references(b::Block, v) = Any[]
extract_references(b::FieldBlock, v) =
    b.kind === :richtext && v !== nothing ? extract_references_from_rich_text(v isa RichText ? v.source : string(v)) : Any[]
extract_references(b::PageChooserBlock, v) = v === nothing ? Any[] : Any[(chooser_model(b), string(v.id), "", "")]
function extract_references(b::StructBlock, v)
    out = Any[]
    for (name, c) in b.child_blocks
        cv = v === nothing ? get_default(c) : get(v, name, get_default(c))
        for (M, id, mp, cp) in extract_references(c, cv)
            push!(out, (M, id, isempty(mp) ? name : name * "." * mp, isempty(cp) ? name : name * "." * cp))
        end
    end
    out
end
function extract_references(b::ListBlock, v)
    out = Any[]
    v === nothing && return out
    for c in bound_blocks(normalize(b, v))
        cid = something(c.id, "None")
        for (M, id, mp, cp) in extract_references(c.block, c.value)
            push!(out, (M, id, isempty(mp) ? "item" : "item." * mp, isempty(cp) ? cid : cid * "." * cp))
        end
    end
    out
end
function extract_references(b::StreamBlock, v)
    out = Any[]
    v === nothing && return out
    for c in normalize(b, v)
        t, cid = block_type(c), something(c.id, "None")
        for (M, id, mp, cp) in extract_references(c.block, c.value)
            push!(out, (M, id, isempty(mp) ? t : t * "." * mp, isempty(cp) ? cid : cid * "." * cp))
        end
    end
    out
end
"A field's references (Wagtail's StreamField's and RichTextField's `extract_references`)."
refidx_field_references(f::Juango.Field, v) =
    f.kind === :streamfield ? extract_references(stream_block(f), v) : extract_references_from_rich_text(string(v))

"""
    extract_references_from_object(obj) -> Vector{Tuple{Int,String,String,String}}

The references an object has (Wagtail's `ReferenceIndex._extract_references_from_object`): `(to content type id,
object id, model path, content path)` for each, from its foreign keys, generic foreign keys, StreamFields, rich text
fields and child objects.
"""
Base.@nospecializeinfer function extract_references_from_object(@nospecialize(obj::Model))
    out = Tuple{Int,String,String,String}[]
    T = typeof(obj)
    for f in all_fields(T)
        if refidx_many_to_one(f)
            refidx_fk_ignored(f) && continue
            v = getproperty(obj, attname(f))
            v === nothing || push!(out, (refidx_base_ct(Juango.related_model(f)).id, string(v), string(f.name), string(f.name)))
        elseif refidx_has_extractor(f)
            v = getproperty(obj, f.name)
            v === nothing && continue
            n = string(f.name)
            for (M, id, mp, cp) in refidx_field_references(f, v)
                push!(out, (refidx_base_ct(M).id, string(id), n * "." * mp, n * "." * cp))
            end
        end
    end
    for g in Juango.generic_fks(T)
        refidx_field_ignored(g) && continue
        ctf, fkf = g.related
        ctv = getproperty(obj, attname(Juango.getfield_meta(T, ctf)))
        fkv = getproperty(obj, fkf)
        (ctv === nothing || fkv === nothing) && continue
        M = model_class(Juango.get_for_id(ctv))
        M === nothing && continue
        push!(out, (refidx_base_ct(M).id, string(fkv), string(g.name), string(g.name)))
    end
    for r in child_relations(T)
        n = string(r.name)
        for child in getproperty(obj, r.name)
            cid = Juango.pk_string(child)
            for (ct, id, mp, cp) in extract_references_from_object(child)
                push!(out, (ct, id, n * ".item." * mp, n * "." * cid * "." * cp))
            end
        end
    end
    out
end

const REFIDX_NAMESPACE = Juango.UUIDs.UUID("bdc70d8b-e7a2-4c2a-bf43-2a3e3fcbbe86")
"The UUID of a content path, for the unique key (Wagtail's `ReferenceIndex._get_content_path_hash`)."
content_path_hash(content_path::AbstractString) = string(Juango.UUIDs.uuid5(REFIDX_NAMESPACE, String(content_path)))

# --- keeping it up to date ----------------------------------------------------------------------------------------------

refidx_queryset() = objects(ReferenceIndex)

"""
    create_or_update_for_object(obj)

Record an object's references, adding the new ones and deleting those it no longer has (Wagtail's
`ReferenceIndex.create_or_update_for_object`). References recorded under a more specific type than `obj`'s (an
EventPage's, when `obj` is the Page) are kept.
"""
Base.@nospecializeinfer function create_or_update_for_object(@nospecialize(obj::Model))
    refs = Set(extract_references_from_object(obj))
    cts = [get_for_model(M; for_concrete_model = false) for M in Juango.lineage(typeof(obj))]
    ct, base = first(cts), last(cts)
    known = Set(c.id for c in cts)
    oid = Juango.pk_string(obj)
    existing = Dict{Tuple{Int,String,String,String},Tuple{Int,Int}}()
    for (id, ctid, toct, toid, mp, cp) in values_list(filter(refidx_queryset(); base_content_type = base.id, object_id = oid),
                                                       :id, :content_type_id, :to_content_type_id, :to_object_id, :model_path, :content_path)
        existing[(Int(toct), string(toid), string(mp), string(cp))] = (Int(ctid), Int(id))
    end
    new = [r for r in refs if !haskey(existing, r)]
    isempty(new) || Juango.bulk_create([ReferenceIndex(; content_type_id = ct.id, base_content_type_id = base.id, object_id = oid,
                                                       to_content_type_id = a, to_object_id = b, model_path = c, content_path = d,
                                                       content_path_hash = content_path_hash(d)) for (a, b, c, d) in new];
                                       ignore_conflicts = true)
    gone = Int[id for (k, (ctid, id)) in existing if !(k in refs) && ctid in known]
    isempty(gone) || delete!(filter(refidx_queryset(); id__in = gone))
    nothing
end

"Delete an object's own references (Wagtail's `ReferenceIndex.remove_for_object`)."
remove_for_object(@nospecialize(obj::Model)) =
    (delete!(filter(refidx_queryset(); base_content_type = refidx_base_ct(obj).id, object_id = Juango.pk_string(obj))); nothing)
"Delete the references to an object (Wagtail's `ReferenceIndex.remove_references_to`)."
remove_references_to(@nospecialize(obj::Model)) =
    (delete!(filter(refidx_queryset(); to_content_type = refidx_base_ct(obj).id, to_object_id = Juango.pk_string(obj))); nothing)

"Whether saves and deletes update the index (`disable_reference_index_auto_update` turns it off)."
const REFERENCE_INDEX_AUTO_UPDATE = Ref(true)
"""
Whether saving updates the index (when the transaction commits). Tests set it false to do as Wagtail's TestCase, whose
on-commit callbacks (and so the index's updates) only run inside `captureOnCommitCallbacks(execute=True)`.
"""
const REFERENCE_INDEX_UPDATE_ON_SAVE = Ref(true)
const REFERENCE_INDEX_MIGRATING = Ref(false)

"""
    disable_reference_index_auto_update(f)

Run `f()` without updating the reference index on saves and deletes (Wagtail's `disable_reference_index_auto_update`).
"""
function disable_reference_index_auto_update(f)
    old = REFERENCE_INDEX_AUTO_UPDATE[]
    REFERENCE_INDEX_AUTO_UPDATE[] = false
    try
        f()
    finally
        REFERENCE_INDEX_AUTO_UPDATE[] = old
    end
end
refidx_active() = REFERENCE_INDEX_AUTO_UPDATE[] && !REFERENCE_INDEX_MIGRATING[] && Juango.is_installed("cms")

"""
Update the references of an object saved (Wagtail's `update_reference_index_task`): read again, a child object is
followed up its ParentalKeys to the object its references are recorded against.
"""
Base.@nospecializeinfer function update_reference_index_for(@nospecialize(T::Type), pk)
    inst = first(filter(objects(T); pk = pk))
    inst === nothing && return nothing
    while true
        fs = all_fields(typeof(inst))
        i = findfirst(is_parental_key, fs)
        i === nothing && break
        getproperty(inst, attname(fs[i])) === nothing && return nothing
        inst = getproperty(inst, fs[i].name)
        inst === nothing && return nothing
    end
    is_indexed(typeof(inst)) && atomic(() -> create_or_update_for_object(inst))
    nothing
end

struct ReferenceIndexSaveReceiver end
function (::ReferenceIndexSaveReceiver)(sender; instance = nothing, raw = false, kw...)
    (raw !== true && instance isa Model && REFERENCE_INDEX_UPDATE_ON_SAVE[] && refidx_active()) || return nothing
    T, pk = typeof(instance), instance.pk
    pk === nothing && return nothing
    Juango.on_commit(() -> update_reference_index_for(T, pk))
    nothing
end
struct ReferenceIndexDeleteReceiver end
function (::ReferenceIndexDeleteReceiver)(sender; instance = nothing, kw...)
    (instance isa Model && refidx_active()) || return nothing
    atomic() do
        remove_for_object(instance)
        remove_references_to(instance)
    end
    nothing
end
Juango.receiver_active(::Union{ReferenceIndexSaveReceiver,ReferenceIndexDeleteReceiver}, @nospecialize(sender)) =
    sender isa Type && sender <: Model && is_reference_tracked(sender) && refidx_active()
refidx_pre_migrate(sender; kw...) = (REFERENCE_INDEX_MIGRATING[] = true; nothing)
refidx_post_migrate(sender; kw...) = (REFERENCE_INDEX_MIGRATING[] = false; nothing)

function connect_reference_index_receivers!()
    Juango.connect!(Juango.post_save, ReferenceIndexSaveReceiver(); dispatch_uid = "cms_reference_index_save")
    Juango.connect!(Juango.post_delete, ReferenceIndexDeleteReceiver(); dispatch_uid = "cms_reference_index_delete")
    Juango.connect!(Juango.pre_migrate, refidx_pre_migrate; dispatch_uid = "cms_reference_index_pre_migrate")
    Juango.connect!(Juango.post_migrate, refidx_post_migrate; dispatch_uid = "cms_reference_index_post_migrate")
    nothing
end

# --- looking references up ----------------------------------------------------------------------------------------------

"An object's own references (Wagtail's `ReferenceIndex.get_references_for_object`): a queryset."
get_references_for_object(@nospecialize(obj::Model)) =
    filter(refidx_queryset(); base_content_type_id = refidx_base_ct(obj).id, object_id = Juango.pk_string(obj))
"The references to an object (Wagtail's `ReferenceIndex.get_references_to`): a queryset."
get_references_to(@nospecialize(obj::Model)) =
    filter(refidx_queryset(); to_content_type_id = refidx_base_ct(obj).id, to_object_id = Juango.pk_string(obj))

"""
    get_references_to_in_bulk(objects) -> QuerySet

The references to several objects, of any models (Wagtail's `ReferenceIndex.get_references_to_in_bulk`): a queryset of
one model's objects is used as a subquery.
"""
refidx_is_none(qs::QuerySet) = getfield(qs, :isnone)
refidx_qs_model(::QuerySet{T}) where {T} = T
function get_references_to_in_bulk(objs)
    if objs isa QuerySet
        refidx_is_none(objs) && return Juango.none(refidx_queryset())
        M = refidx_qs_model(objs)
        pks = values_list(annotate(objs; refidx_pk = Juango.Cast(F(:pk), CharField(max_length = 255))), :refidx_pk; flat = true)
        return filter(refidx_queryset(); to_content_type_id = refidx_base_ct(M).id, to_object_id__in = pks)
    end
    objs = collect(Any, objs)
    isempty(objs) && return Juango.none(refidx_queryset())
    byct = Dict{Int,Vector{String}}()
    for o in objs
        push!(get!(byct, refidx_base_ct(o).id, String[]), Juango.pk_string(o))
    end
    cond = reduce(|, (Q(; to_content_type_id = ct, to_object_id__in = ids) for (ct, ids) in sort!(collect(byct); by = first)))
    filter(refidx_queryset(), cond)
end

"""
    get_count_references_to_in_bulk(objects) -> Dict

How many references point at each object (Wagtail's `ReferenceIndex.get_count_references_to_in_bulk`).
"""
function get_count_references_to_in_bulk(objs)
    objs = collect(Any, objs)
    counts = Dict{Tuple{Int,String},Int}()
    if !isempty(objs)
        for r in values(annotate(values(get_references_to_in_bulk(objs), :to_content_type_id, :to_object_id); count = Count(:id)))
            counts[(Int(r[:to_content_type_id]), string(r[:to_object_id]))] = Int(r[:count])
        end
    end
    Dict{Any,Int}(o => get(counts, (refidx_base_ct(o).id, Juango.pk_string(o)), 0) for o in objs)
end

"""
    ReferenceGroups

References grouped by the object they're on (Wagtail's ReferenceGroups): iterating gives `(source object, references)`
for each object (read from the database as it's reached), `length` the number of objects (and `count`, for a
paginator), `groups[i]` one of them; `groups.is_protected` says whether a reference's `on_delete` is `:PROTECT`.
"""
struct ReferenceGroups
    keys::Vector{Tuple{Int,String}}
    refs::Vector{Vector{ReferenceIndex}}
    is_protected::Bool
end
function ReferenceGroups(rs::AbstractVector)
    rs = sort(collect(ReferenceIndex, rs); by = r -> (r.base_content_type_id, r.object_id))
    ks, gs = Tuple{Int,String}[], Vector{ReferenceIndex}[]
    for r in rs
        k = (Int(r.base_content_type_id), string(r.object_id))
        if isempty(ks) || ks[end] != k
            push!(ks, k); push!(gs, ReferenceIndex[])
        end
        push!(gs[end], r)
    end
    ReferenceGroups(ks, gs, any(r -> refidx_protects(r), rs))
end
function refidx_protects(r::ReferenceIndex)
    try
        reference_on_delete(r) === :PROTECT
    catch e
        e isa Juango.FieldDoesNotExist || rethrow()
        false
    end
end
"References grouped by their source object (Wagtail's `ReferenceIndexQuerySet.group_by_source_object`)."
group_by_source_object(qs) = ReferenceGroups(collect(order_by(qs, "base_content_type", "object_id")))
"""
`(to content type id, to object id) => ReferenceGroups` for each object a queryset's references point at (Wagtail's
`group_by_source_object_in_bulk`).
"""
function group_by_source_object_in_bulk(qs)
    out = Dict{Tuple{Int,String},Vector{ReferenceIndex}}()
    for r in qs
        push!(get!(out, (Int(r.to_content_type_id), string(r.to_object_id)), ReferenceIndex[]), r)
    end
    Dict{Tuple{Int,String},ReferenceGroups}(k => ReferenceGroups(v) for (k, v) in out)
end
function refidx_source_object(k::Tuple{Int,String})
    M = model_class(Juango.get_for_id(k[1]))
    get(objects(M); pk = k[2])
end
Base.length(g::ReferenceGroups) = length(g.keys)
Base.count(g::ReferenceGroups) = length(g.keys)
Base.isempty(g::ReferenceGroups) = isempty(g.keys)
Base.getindex(g::ReferenceGroups, i::Integer) = (refidx_source_object(g.keys[i]), g.refs[i])
Base.getindex(g::ReferenceGroups, r::AbstractRange) = [g[i] for i in r]
Base.iterate(g::ReferenceGroups, i = 1) = i > length(g) ? nothing : (g[i], i + 1)
Base.eltype(::Type{ReferenceGroups}) = Tuple{Any,Vector{ReferenceIndex}}
Base.lastindex(g::ReferenceGroups) = length(g)

"The references to an object grouped by the objects they're on (Wagtail's `ReferenceIndex.get_grouped_references_to`)."
get_grouped_references_to(@nospecialize(obj::Model)) = group_by_source_object(get_references_to(obj))
"""
    get_grouped_references_to_in_bulk(objects) -> Dict

`object => ReferenceGroups` for each object (Wagtail's `ReferenceIndex.get_grouped_references_to_in_bulk`).
"""
function get_grouped_references_to_in_bulk(objs)
    if objs isa QuerySet
        refidx_is_none(objs) && return Dict{Any,ReferenceGroups}()
    else
        objs = collect(Any, objs)
        isempty(objs) && return Dict{Any,ReferenceGroups}()
    end
    grouped = group_by_source_object_in_bulk(get_references_to_in_bulk(objs))
    Dict{Any,ReferenceGroups}(o => get(grouped, (refidx_base_ct(o).id, Juango.pk_string(o)), ReferenceGroups(ReferenceIndex[])) for o in objs)
end

"""
    usage_count(obj) -> Int

How many objects refer to `obj` (Wagtail's `get_usage().count()`).
"""
usage_count(@nospecialize(obj::Model)) =
    Juango.count(Juango.distinct(values(get_references_to(obj), :base_content_type_id, :object_id)))

"""
    usage_count_annotation(Model)

An expression for a queryset of `Model`'s objects: how many objects refer to each (Wagtail's
`ReferenceIndex.usage_count_subquery`), for `annotate(qs; usage_count = usage_count_annotation(Image))`.
"""
Base.@nospecializeinfer function usage_count_annotation(@nospecialize(M::Type))
    sub = filter(refidx_queryset(); to_content_type_id = refidx_base_ct(M).id,
                 to_object_id = Juango.Cast(Juango.OuterRef(:pk), CharField(max_length = 255)))
    sub = values(annotate(values(sub, :to_object_id); refidx_count = Count(:object_id; distinct = true)), :refidx_count)
    Juango.Coalesce(Juango.Subquery(sub), Value(0))
end

# --- describing a reference ---------------------------------------------------------------------------------------------

refidx_content_type(r::ReferenceIndex) = Juango.get_for_id(r.content_type_id)
"The model name of the object the reference was found on (Wagtail's `ReferenceIndex.model_name`): its verbose name."
reference_model_name(r::ReferenceIndex) = string(modelmeta(model_class(refidx_content_type(r))).verbose_name)
refidx_path_components(r::ReferenceIndex) = split(r.model_path, ".")

# (a field of a model by name: its field, generic foreign key or child relation)
Base.@nospecializeinfer function refidx_lookup_field(@nospecialize(M::Type), name::AbstractString)
    s = Symbol(name)
    for f in all_fields(M)
        f.name === s && return f
    end
    for g in Juango.generic_fks(M)
        g.name === s && return g
    end
    for r in child_relations(M)
        r.name === s && return r
    end
    throw(Juango.FieldDoesNotExist("$(nameof(M)) has no field named '$name'"))
end
"The field the reference was found in (Wagtail's `ReferenceIndex.source_field`): a field or a child relation."
reference_source_field(r::ReferenceIndex) = refidx_lookup_field(model_class(refidx_content_type(r)), refidx_path_components(r)[1])
"The field the reference is in, through child relations (Wagtail's `ReferenceIndex.related_field`)."
function reference_related_field(r::ReferenceIndex)
    f, comps, i = reference_source_field(r), refidx_path_components(r), 3
    while f isa ChildRelation
        f = refidx_lookup_field(f.model, comps[i])
        i += 2
    end
    f
end
"What deleting the target does to the reference (Wagtail's `ReferenceIndex.on_delete`): a foreign key's `on_delete`, else `:SET_NULL`."
function reference_on_delete(r::ReferenceIndex)
    f = reference_related_field(r)
    f isa Juango.Field && f.kind === :fk ? f.on_delete : :SET_NULL
end
refidx_capfirst(s) = uppercasefirst(string(s))
refidx_verbose_name(f::Juango.Field) = (v = string(f.verbose_name); isempty(v) ? replace(string(f.name), "_" => " ") : v)

"""
    describe_source_field(ref) -> String

The field a reference was found in, for people (Wagtail's `describe_source_field`): a field's verbose name, a child
object's (`"Advert placement → Advert"`) or a StreamField's block labels (`"Body → Gallery → Image"`).
"""
function describe_source_field(r::ReferenceIndex)
    f, comps = reference_source_field(r), refidx_path_components(r)
    if f isa ChildRelation
        labels, i, child = String[], 1, f
        while child isa ChildRelation
            push!(labels, refidx_capfirst(modelmeta(child.model).verbose_name))
            i += 2
            child = refidx_lookup_field(child.model, comps[i])
        end
        push!(labels, refidx_capfirst(refidx_verbose_name(child)))
        return join(labels, " → ")
    elseif f.kind === :streamfield
        label = refidx_capfirst(refidx_verbose_name(f))
        b, i = stream_block(f), 2
        while b isa StreamBlock && i <= length(comps)
            b = child_block(b, comps[i])
            b === nothing && break
            label *= " → " * refidx_capfirst(block_label(b))
            i += 1
        end
        return label
    end
    refidx_capfirst(refidx_verbose_name(f))
end
"The verbose name of the model the reference is stored on (Wagtail's `related_field_model_name`)."
function reference_related_field_model_name(r::ReferenceIndex)
    f = reference_related_field(r)
    f isa Juango.Field && f.model isa Type ? string(modelmeta(f.model).verbose_name) : reference_model_name(r)
end
"""
    describe_on_delete(ref) -> String

What deleting the target does to the reference, for people (Wagtail's `describe_on_delete`): "prevents deletion", "the
advert placement will also be deleted", "will unset the reference", ...
"""
function describe_on_delete(r::ReferenceIndex)
    od = reference_on_delete(r)
    name = () -> reference_related_field_model_name(r)
    od in (:CASCADE, :DB_CASCADE) && return Juango.interpolate(gettext("the %(model_name)s will also be deleted"), Dict("model_name" => name()))
    od === :PROTECT && return gettext("prevents deletion")
    od in (:SET_DEFAULT, :DB_SET_DEFAULT) && return Juango.interpolate(gettext("will be set to the default %(model_name)s"), Dict("model_name" => name()))
    od === :DO_NOTHING && return gettext("will do nothing")
    od === :RESTRICT && return gettext("may prevent deletion")
    od isa Juango.OnDeleteSet && return Juango.interpolate(gettext("will be set to a %(model_name)s specified by the system"), Dict("model_name" => name()))
    gettext("will unset the reference")
end
Juango.tattr(r::ReferenceIndex, ::Val{:describe_source_field}) = describe_source_field(r)
Juango.tattr(r::ReferenceIndex, ::Val{:describe_on_delete}) = describe_on_delete(r)
Juango.tattr(r::ReferenceIndex, ::Val{:model_name}) = reference_model_name(r)

# --- the management commands --------------------------------------------------------------------------------------------

refidx_model_name(@nospecialize(T::Type)) = string(parentmodule(T)) * "." * string(nameof(T))
"The indexed models whose tables exist, in the order they were defined (Wagtail's `apps.get_models()` filtered by `is_indexed`)."
function refidx_indexed_models()
    b = Juango.backend()
    Any[T for T in all_models() if Juango.model_in_use(T) && !modelmeta(T).proxy && is_indexed(T) &&
        Juango.table_exists(b, modelmeta(Juango.concrete_model(T)).table)]
end

"""
    rebuild_references_index(; verbosity = 1, chunk_size = 1000, io = stdout)

Empty the reference index and record every indexed object's references again (Wagtail's `rebuild_references_index`
command): `manage.jl rebuild_references_index`.
"""
function rebuild_references_index(; verbosity::Integer = 1, chunk_size::Integer = 1000, io::IO = stdout)
    say(s = ""; ending = "\n") = verbosity == 0 || print(io, s, ending)
    n = 0
    say("Rebuilding reference index")
    atomic() do
        disable_reference_index_auto_update() do
            delete!(refidx_queryset())
        end
        for T in refidx_indexed_models()
            say(refidx_model_name(T))
            qs = order_by(objects(T), "pk")
            i, k = 0, 0
            while true
                chunk = collect(qs[(i * chunk_size + 1):((i + 1) * chunk_size)])
                isempty(chunk) && break
                for inst in chunk
                    create_or_update_for_object(inst)
                    k += 1
                    say("."; ending = "")
                    k % 40 == 0 ? (say(); say(" "^35; ending = "")) : k % 10 == 0 && say(" "; ending = "")
                end
                n += length(chunk)
                i += 1
            end
            say()
        end
    end
    say("Indexed $n objects")
    say()
    nothing
end

"""
    show_references_index(; io = stdout)

How many references each indexed model's objects have (Wagtail's `show_references_index` command).
"""
function show_references_index(; io::IO = stdout)
    println(io, "Reference index entries:")
    total = 0
    for T in sort(refidx_indexed_models(); by = refidx_model_name)
        cts = [get_for_model(M; for_concrete_model = false) for M in Juango.lineage(T)]
        c = Juango.count(filter(refidx_queryset(); content_type = first(cts).id, base_content_type = last(cts).id))
        println(io, lpad(string(c), 6), "  ", refidx_model_name(T))
        total += c
    end
    println(io, "Total entries: ", total)
    nothing
end

function register_reference_index_commands!()
    Juango.register_command!("rebuild_references_index"; help = "Rebuild the reference index",
                             arguments = [Juango.arg("--chunk_size"; type = Int, default = 1000,
                                                     help = "Set number of records to be fetched at once for inserting into the index")]) do opts
        rebuild_references_index(; verbosity = opts.verbosity, chunk_size = opts.chunk_size, io = Juango.cmd_stdout())
    end
    Juango.register_command!("show_references_index"; help = "Show the reference index's entries by model") do opts
        show_references_index(; io = Juango.cmd_stdout())
    end
    nothing
end
