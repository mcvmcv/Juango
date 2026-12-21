# --- tags on any model (django-taggit) ----------------------------------------------------------------------
#
#     INSTALLED_APPS = [..., "juango.taggit"]                      # then migrate
#     @model struct Post
#         title = CharField(max_length = 100)
#         tags = TaggableManager()
#     end
#     add_tags!(post, "julia", "web"); tag_names(post)             # ["julia", "web"]
#     tagged_with(Post, "julia"); filter(Post; tags__tag__name = "julia")
#
# A tag is a TaggitTag row (Django's taggit.Tag: a unique name and slug); each use of it is a TaggitItem row
# (taggit.TaggedItem: the tag, a content type and an object id), so any model can be tagged. TaggableManager()
# is a GenericRelation to the items: lookups go through `tags__tag__...`, and deleting the object deletes its
# items. TagField is the form field: a string like `julia, "web frameworks"` cleans to a list of names.
#
# A model's tags may be kept in a model of your own, as taggit's `TaggableManager(through = ...)`:
#
#     @model struct TaggedFood <: TaggedItemBase                  # (taggit's TaggedItemBase: tag, a ForeignKey to TaggitTag)
#         content_object = ForeignKey("Food"; on_delete = :CASCADE)
#     end
#     @model struct Food
#         name = CharField(max_length = 50)
#         tags = TaggableManager(through = TaggedFood)
#     end
#
# with its own tag model (`@model struct OfficialTag <: TagBase`, and a `tag = ForeignKey(OfficialTag; ...)` in the through
# model), and a generic key in place of the ForeignKey (`<: GenericTaggedItemBase` or `GenericUUIDTaggedItemBase`: a
# content type and an object id). The functions below act on the model's TaggableManager (`manager = :name` picks one
# of several) and its tag model.

const TAGGIT_SETTINGS = [:TAGGIT_CASE_INSENSITIVE => false, :TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING => false,
                         :TAGGIT_TAGS_FROM_STRING => nothing, :TAGGIT_STRING_FROM_TAGS => nothing]
taggit_setting(k) = get(settings, k, Dict(TAGGIT_SETTINGS)[k])

"""
A tag model's fields (django-taggit's `TagBase`): a unique `name` and `slug` (made from the name when it's saved
without one). `@model struct OfficialTag <: TagBase` makes a tag model of your own; TaggitTag is one.
"""
@abstract_model struct TagBase
    name = CharField(max_length = 100, unique = true, verbose_name = "name")
    slug = SlugField(max_length = 100, unique = true, allow_unicode = true, blank = true, verbose_name = "slug")
end
@model struct TaggitTag <: TagBase
    Meta(name = "Tag", table = "juango_taggit_tag", app_label = "taggit", ordering = ["name"], verbose_name = "tag", verbose_name_plural = "tags")
end
"A tagged item model (django-taggit's `ItemBase`): a `tag` ForeignKey to a tag model and a `content_object`, the tagged object."
@abstract_model struct ItemBase
end
"A tagged item model whose tags are TaggitTags (django-taggit's `TaggedItemBase`): add a `content_object` ForeignKey to the tagged model."
@abstract_model struct TaggedItemBase <: ItemBase
    tag = ForeignKey(TaggitTag; on_delete = :CASCADE, related_name = Symbol("%(app_label)s_%(class)s_items"))
end
"A tagged item model pointing at its object with a content type (django-taggit's `CommonGenericTaggedItemBase`): add an `object_id` and a `tag`."
@abstract_model struct CommonGenericTaggedItemBase <: ItemBase
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("%(app_label)s_%(class)s_tagged_items"),
                              verbose_name = "content type")
    content_object = GenericForeignKey()
end
"A generic tagged item model for objects with integer keys (django-taggit's `GenericTaggedItemBase`): add a `tag`."
@abstract_model struct GenericTaggedItemBase <: CommonGenericTaggedItemBase
    object_id = IntegerField(db_index = true, verbose_name = "object ID")
end
"A generic tagged item model for objects with UUID keys (django-taggit's `GenericUUIDTaggedItemBase`): add a `tag`."
@abstract_model struct GenericUUIDTaggedItemBase <: CommonGenericTaggedItemBase
    object_id = UUIDField(db_index = true, verbose_name = "object ID")
end
@model struct TaggitItem <: GenericTaggedItemBase
    tag = ForeignKey(TaggitTag; on_delete = :CASCADE, related_name = :tagged_items)
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = :taggit_items, verbose_name = "content type")
    object_id = IntegerField(db_index = true, verbose_name = "object ID")
    content_object = GenericForeignKey()
    Meta(name = "TaggedItem", table = "juango_taggit_taggeditem", app_label = "taggit", unique_together = [(:content_type, :object_id, :tag)],
         verbose_name = "tagged item", verbose_name_plural = "tagged items")
end
Base.show(io::IO, t::TagBase) = print(io, t.name)
# ("apple tagged with juicy", as taggit's)
Base.show(io::IO, i::ItemBase) = print(io, i.content_object, " tagged with ", i.tag)
# (tags compare by their names, without case: taggit's TagBase.__lt__ and __gt__)
Base.isless(a::TagBase, b::TagBase) = isless(lowercase(a.name), lowercase(b.name))

"""
    TaggableManager(; through = TaggitItem, related_query_name = nothing, blank = false, editable = true,
                    verbose_name = nothing, help_text = nothing)

A model's tags (django-taggit's field): a GenericRelation to its tagged items (TaggitItem, or the `through` model).
`post.tags` is the post's items, `filter(Post; tags__tag__name = "julia")` works, and deleting a post deletes its items.
The tags themselves: `tags_for(post)`, `tag_names(post)`, `add_tags!`, `remove_tags!`, `set_tags!`, `clear_tags!`. As
taggit's, it's editable (a form of the model's fields may have a TagField for it) and required in a form unless `blank = true`.

`through` (a model, or its name for a model declared later) is a tagged item model of your own (`<: TaggedItemBase`,
`<: GenericTaggedItemBase`, or `<: ItemBase` with a `tag` to a tag model of your own): with a `content_type` field, it
points at the object with a content type and an object id; else its `content_object` is a ForeignKey to this model.
"""
function TaggableManager(; through = nothing, related_query_name = nothing, blank::Bool = false, editable::Bool = true,
                         verbose_name = nothing, help_text = nothing)
    M = through === nothing ? TaggitItem : through
    if M isa AbstractString || M isa Symbol              # ("TaggedFood", "app.TaggedFood": by its name, perhaps declared later)
        name = String(last(split(string(M), ".")))
        i = findfirst(T -> string(nameof(T)) == name, MODEL_LIST)
        M = i === nothing ? name : MODEL_LIST[i]
    end
    generic = M isa Type && findfield(modelmeta(M), :content_type) !== nothing
    f = generic ? GenericRelation(M; related_query_name = related_query_name) :
        Field(:grel; related = M, through = (nothing, :content_object), editable = false, blank = true, related_query_name = related_query_name)
    f.blank = blank
    f.editable = editable
    verbose_name === nothing || (f.verbose_name = string(verbose_name))
    help_text === nothing || (f.help_text = string(help_text))
    # (`prefetch_related(qs, :tags)` loads the items with their tags, in one query: taggit's prefetch of a manager's tags)
    f.form = Dict{Symbol,Any}(:taggit => true, :prefetch_select_related => :tag)
    # (joins match the tags of the model's multi-table subclasses too, as taggit's get_extra_restriction: a Book's tags
    # include those its novels were given, #425)
    generic && (f.form[:ct_subclasses] = true)
    f
end
"Whether a field is a TaggableManager (or a package's: JuangoCMS's ClusterTaggableManager)."
is_taggit_manager(f::Field) = f.kind === :grel && f.form !== nothing && get(f.form, :taggit, false) === true
"A model's TaggableManagers (its multi-table parents' too)."
taggit_managers(@nospecialize(T::Type)) = Field[g for g in generic_relations(T) if is_taggit_manager(g)]
# (what the functions below use for a model without a TaggableManager: TaggitItems, by content type)
const DEFAULT_TAGGIT_MANAGER = let f = TaggableManager()
    f.name = :tags
    f
end
"""
    taggit_manager(Model, name = nothing) -> Field

The model's TaggableManager named `name`, else its first one (a model without one: taggit's TaggitItems by content type).
"""
Base.@nospecializeinfer function taggit_manager(@nospecialize(T::Type), name = nothing)
    for g in generic_relations(T)
        is_taggit_manager(g) && (name === nothing || g.name === Symbol(name)) && return g
    end
    name === nothing || throw(ArgumentError("$(nameof(T)) has no TaggableManager '$name'"))
    DEFAULT_TAGGIT_MANAGER
end
"A TaggableManager's tagged item model (TaggitItem, or its `through`)."
taggit_through(g::Field) = related_model(g)::Type
"A TaggableManager's tag model (TaggitTag, or its through model's `tag`'s)."
taggit_tag_model(g::Field) = related_model(getfield_meta(related_model(g), :tag))::Type
"The tag model of a model's TaggableManager (`manager`, else its first)."
taggit_tag_model(@nospecialize(T::Type); manager = nothing) = taggit_tag_model(taggit_manager(T, manager))

# --- the string form: `julia, "web frameworks"` (taggit.utils) ------------------------------------------------

split_strip(s, delim = ",") = String[strip(w) for w in split(s, delim) if !isempty(strip(w))]

"""
    parse_tags(s) -> Vector{String}

Tag names from a string, as django-taggit's: separated by commas if there are any (outside double quotes),
else by spaces; `"two words"` in double quotes is one tag. Sorted, without duplicates. TAGGIT_TAGS_FROM_STRING,
a function of the string, replaces it.
"""
function parse_tags(s)
    f = taggit_setting(:TAGGIT_TAGS_FROM_STRING)
    f === nothing || return collect(String, f(s))
    s === nothing && return String[]
    s = string(s)
    isempty(s) && return String[]
    (occursin(',', s) || occursin('"', s)) || return sort!(unique(split_strip(s, " ")))
    words = String[]
    buf = Char[]
    to_split = String[]
    loose_comma, open_quote = false, false
    cs = collect(s)
    i = 1
    while i <= length(cs)
        c = cs[i]
        if c == '"'
            isempty(buf) || (push!(to_split, String(buf)); empty!(buf))
            open_quote = true
            i += 1
            while i <= length(cs) && cs[i] != '"'
                push!(buf, cs[i]); i += 1
            end
            if i > length(cs)                           # (no closing quote: the rest is ordinary text)
                break
            end
            w = strip(String(buf))
            isempty(w) || push!(words, w)
            empty!(buf)
            open_quote = false
        else
            !loose_comma && c == ',' && (loose_comma = true)
            push!(buf, c)
        end
        i += 1
    end
    if !isempty(buf)
        open_quote && ',' in buf && (loose_comma = true)
        push!(to_split, String(buf))
    end
    for chunk in to_split
        append!(words, split_strip(chunk, loose_comma ? "," : " "))
    end
    sort!(unique(words))
end

"""
    edit_string_for_tags(tags) -> String

The string that `parse_tags` reads back: names with a comma or a space in double quotes, sorted, joined with
", " (TAGGIT_STRING_FROM_TAGS replaces it). `tags` are tags (of any tag model) or names.
"""
function edit_string_for_tags(tags)
    f = taggit_setting(:TAGGIT_STRING_FROM_TAGS)
    f === nothing || return string(f(tags))
    names = String[]
    for t in tags
        n = t isa Model ? string(t.name) : string(t)
        push!(names, occursin(',', n) || occursin(' ', n) ? "\"$n\"" : n)
    end
    join(sort!(names), ", ")
end

# --- the tags --------------------------------------------------------------------------------------------------

"""
A unique slug for a tag's name among the tags of `tag_model`: slugify'd (`_1`, `_2`, ... when taken; ASCII with
TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING).
"""
function unique_tag_slug(name; except_id = nothing, tag_model = TaggitTag)
    base = slugify(name; allow_unicode = taggit_setting(:TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING) !== true)
    isempty(base) && (base = "tag")
    cand, i = base, 1
    while true
        qs = filter(objects(tag_model); slug = cand)
        except_id === nothing || (qs = exclude(qs; pk = except_id))
        exists(qs) || return cand
        cand = string(base, "_", i); i += 1
    end
end

"""
    get_tag(t; tag_model = TaggitTag, tag_kwargs = nothing)

The tag named `t` (case-insensitively with TAGGIT_CASE_INSENSITIVE), made if there's none (with the fields
`tag_kwargs` gives, as taggit's); a tag as it is. Anything but a name or a tag is an ArgumentError.
"""
function get_tag(@nospecialize(t); tag_model = TaggitTag, tag_kwargs = nothing)
    t isa Model && return t
    t isa Union{AbstractString,Symbol} ||
        throw(ArgumentError("Cannot add $(repr(t)) ($(typeof(t))). Expected $(nameof(tag_model)) or a string."))
    name = strip(string(t))
    isempty(name) && throw(ArgumentError("a tag needs a name"))
    tag = first(filter(objects(tag_model); Dict(taggit_setting(:TAGGIT_CASE_INSENSITIVE) === true ? :name__iexact => name : :name => name)...))
    tag === nothing || return tag
    kw = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(something(tag_kwargs, Dict{Symbol,Any}())))
    create(tag_model; name = name, slug = unique_tag_slug(name; tag_model = tag_model), kw...)
end
tag_lookup(names) = taggit_setting(:TAGGIT_CASE_INSENSITIVE) === true ?
    reduce(|, [Q(tag__name__iexact = n) for n in names]) : Q(tag__name__in = collect(names))
tag_names_of(tags) = String[t isa Model ? string(t.name) : strip(string(t)) for t in tags]

"`tag_items(obj; manager)`: the object's tagged items (TaggitItems, or its TaggableManager's through model's)."
Base.@nospecializeinfer function tag_items(@nospecialize(obj::Model); manager = nothing)
    T = typeof(obj)
    g = taggit_manager(T, manager)
    filter(objects(taggit_through(g)), grel_rows_q(T, g, Any[obj.pk]))
end
"The tagged items of a model's objects (or of a queryset's), for its TaggableManager `g`."
Base.@nospecializeinfer function taggit_model_items(@nospecialize(M::Union{Type,QuerySet}), g::Field)
    T = M isa Type ? M : queryset_model(M)
    I = taggit_through(g)
    M isa QuerySet && return filter(objects(I), grel_rows_q(T, g, collect(Any, values_list(M, :pk; flat = true))))
    grel_is_direct(g) ? objects(I) : filter(objects(I), Q(Symbol(g.through[1], :_id) => generic_ct(T, g).id))
end
"The tag key column attribute of a TaggableManager's items (`tag_id`)."
taggit_tag_attr(g::Field) = attname(getfield_meta(taggit_through(g), :tag))

"""
    tags_for(obj; manager) -> queryset of tags
    tags_for(Model or queryset; manager) -> the tags used on any of them

An object's tags; or the tags of a model's (or a queryset's) objects (django-taggit's `tags_for`).
"""
Base.@nospecializeinfer function tags_for(@nospecialize(obj::Model); manager = nothing)
    g = taggit_manager(typeof(obj), manager)
    filter(objects(taggit_tag_model(g)); pk__in = values_list(tag_items(obj; manager = manager), taggit_tag_attr(g); flat = true))
end
Base.@nospecializeinfer function tags_for(@nospecialize(M::Union{Type,QuerySet}); manager = nothing)
    g = taggit_manager(M isa Type ? M : queryset_model(M), manager)
    filter(objects(taggit_tag_model(g)); pk__in = values_list(taggit_model_items(M, g), taggit_tag_attr(g); flat = true))
end
"""
    prefetched_tag_items(obj; manager) -> Vector or nothing

The object's tagged items a `prefetch_related` of one of its TaggableManagers loaded (with their tags), or nothing.
"""
Base.@nospecializeinfer function prefetched_tag_items(@nospecialize(obj::Model); manager = nothing)
    cache = getfield(obj, :_cache)::Dict{Symbol,Any}
    isempty(cache) && return nothing
    for g in generic_relations(typeof(obj))
        is_taggit_manager(g) && (manager === nothing || g.name === Symbol(manager)) || continue
        c = get(cache, g.name, nothing)
        c isa PrefetchedList && (note_eager_use(typeof(obj), g.name); return c.items)
        manager === nothing || break
    end
    nothing
end
"Forget the tags prefetched on an object (its tags changed)."
Base.@nospecializeinfer function forget_prefetched_tags!(@nospecialize(obj::Model))
    for g in generic_relations(typeof(obj))
        is_taggit_manager(g) && forget_prefetched!(obj, g.name)
    end
    obj
end
"`tag_names(obj; manager)`: its tags' names, sorted (those `prefetch_related(qs, :tags)` loaded, without a query)."
Base.@nospecializeinfer function tag_names(@nospecialize(obj::Model); manager = nothing)
    items = prefetched_tag_items(obj; manager = manager)
    items === nothing || return sort!(String[string(i.tag.name) for i in items])
    sort!(String[string(n) for n in values_list(tags_for(obj; manager = manager), :name; flat = true)])
end
"`tag_slugs(obj; manager)`: its tags' slugs, by name."
Base.@nospecializeinfer tag_slugs(@nospecialize(obj::Model); manager = nothing) =
    String[t.slug for t in sort!(collect(tags_for(obj; manager = manager)); by = t -> t.name)]

"""
    add_tags!(obj, tags...; manager, through_defaults, tag_kwargs)

Tag an object (names or tags; a name that's new makes a tag, with the fields `tag_kwargs` gives). A tag it has already
is left alone. `through_defaults`: the values of the through model's other fields for the new items (as taggit's).
"""
function add_tags!(@nospecialize(obj::Model), @nospecialize(tags...); manager = nothing, through_defaults = nothing, tag_kwargs = nothing)
    require_app("taggit", "add_tags!")
    pk = obj.pk
    pk === nothing && throw(ArgumentError("save the object before tagging it"))
    T = typeof(obj)
    g = taggit_manager(T, manager)
    I, TagM = taggit_through(g), taggit_tag_model(g)
    ctf, fkf = g.through
    target = grel_is_direct(g) ? Pair{Symbol,Any}[attname(getfield_meta(I, fkf)) => pk] :
        Pair{Symbol,Any}[Symbol(ctf, :_id) => generic_ct(T, g).id, fkf => getfield_meta(I, fkf).kind in STRING_KINDS ? string(pk) : pk]
    defaults = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(something(through_defaults, Dict{Symbol,Any}())))
    tattr = taggit_tag_attr(g)
    for t in tags
        tag = get_tag(t; tag_model = TagM, tag_kwargs = tag_kwargs)
        get_or_create(I; defaults = defaults, (tattr => tag.pk), target...)
    end
    forget_prefetched_tags!(obj)
end
"`remove_tags!(obj, tags...; manager)`: untag an object (the tags themselves stay)."
function remove_tags!(@nospecialize(obj::Model), @nospecialize(tags...); manager = nothing)
    isempty(tags) || delete!(filter(tag_items(obj; manager = manager), tag_lookup(tag_names_of(tags))))
    forget_prefetched_tags!(obj)
end
"`clear_tags!(obj; manager)`: remove all its tags."
clear_tags!(@nospecialize(obj::Model); manager = nothing) = (delete!(tag_items(obj; manager = manager)); forget_prefetched_tags!(obj))
"""
    set_tags!(obj, tags; clear = false, manager, through_defaults, tag_kwargs)

Make `tags` (a list of names or tags, or a string for `parse_tags`) the object's tags: the others are
removed, the new ones added (with `clear`, all removed first).
"""
function set_tags!(@nospecialize(obj::Model), tags; clear::Bool = false, manager = nothing, through_defaults = nothing, tag_kwargs = nothing)
    tags isa AbstractString && (tags = parse_tags(tags))
    if clear
        clear_tags!(obj; manager = manager)
        return add_tags!(obj, tags...; manager = manager, through_defaults = through_defaults, tag_kwargs = tag_kwargs)
    end
    want = tag_names_of(tags)
    norm = taggit_setting(:TAGGIT_CASE_INSENSITIVE) === true ? lowercase : identity
    wanted = Set(norm.(want))
    have = tag_names(obj; manager = manager)
    gone = [n for n in have if !(norm(n) in wanted)]
    isempty(gone) || remove_tags!(obj, gone...; manager = manager)
    held = Set(norm.(have))
    add_tags!(obj, [t for (t, n) in zip(tags, want) if !(norm(n) in held)]...; manager = manager, through_defaults = through_defaults,
              tag_kwargs = tag_kwargs)
end

"""
    tagged_with(Model or queryset, tags...; any = false, manager) -> queryset

The objects with all of the tags (`any = true`: any of them).
"""
function tagged_with(@nospecialize(M::Union{Type,QuerySet}), @nospecialize(tags...); any::Bool = false, manager = nothing)
    qs = M isa Type ? objects(M) : M
    T = queryset_model(qs)
    g = taggit_manager(T, manager)
    items = taggit_model_items(T, g)
    key = grel_key_attr(taggit_through(g), g)
    names = tag_names_of(tags)
    isempty(names) && return none(qs)
    ids(q) = unique(Any[generic_key(T, k) for k in values_list(filter(items, q), key; flat = true)])
    any && return filter(qs; pk__in = ids(tag_lookup(names)))
    for n in names
        qs = filter(qs; pk__in = ids(tag_lookup([n])))
    end
    qs
end

"""
    most_common(Model or queryset; min_count = nothing, manager) -> Vector of (tag, num_times)

The tags used on a model's (or a queryset's) objects, the most used first (then by name), with how many
objects each tags; `min_count` leaves out rarer ones (django-taggit's `most_common`).
"""
function most_common(@nospecialize(M::Union{Type,QuerySet}); min_count = nothing, manager = nothing)
    g = taggit_manager(M isa Type ? M : queryset_model(M), manager)
    n = Dict{Any,Int}()
    for tid in values_list(taggit_model_items(M, g), taggit_tag_attr(g); flat = true)
        n[tid] = get(n, tid, 0) + 1
    end
    tags = Dict(t.pk => t for t in filter(objects(taggit_tag_model(g)); pk__in = collect(keys(n))))
    out = [(tag = tags[k], num_times = v) for (k, v) in n if min_count === nothing || v >= min_count]
    sort!(out; by = x -> (-x.num_times, x.tag.name))
end

"""
    similar_objects(obj; manager) -> Vector of (object, similar_tags)

Other objects of the same model sharing tags with `obj`, those sharing the most first (django-taggit's
`similar_objects`).
"""
function similar_objects(@nospecialize(obj::Model); manager = nothing)
    T = typeof(obj)
    g = taggit_manager(T, manager)
    tattr = taggit_tag_attr(g)
    key = grel_key_attr(taggit_through(g), g)
    tids = collect(values_list(tag_items(obj; manager = manager), tattr; flat = true))
    isempty(tids) && return NamedTuple{(:object, :similar_tags),Tuple{T,Int}}[]
    n = Dict{String,Int}()
    own = string(obj.pk)
    for oid in values_list(filter(taggit_model_items(T, g), Q(Symbol(tattr, "__in") => tids)), key; flat = true)
        string(oid) == own && continue
        n[string(oid)] = get(n, string(oid), 0) + 1
    end
    objs = Dict(string(o.pk) => o for o in filter(objects(T); pk__in = Any[generic_key(T, k) for k in keys(n)]))
    out = [(object = objs[k], similar_tags = v) for (k, v) in n if haskey(objs, k)]
    sort!(out; by = x -> (-x.similar_tags, string(x.object.pk)))
end

# --- forms -----------------------------------------------------------------------------------------------------

"`TagWidget()`: a text input showing a list of tags as `edit_string_for_tags` writes them."
struct TagWidget <: AbstractWidget
    base::TextInput
end
TagWidget(; attrs = nothing) = TagWidget(TextInput(attrs = attrs))
format_value(::TagWidget, v) = v === nothing ? nothing : v isa AbstractString ? v : edit_string_for_tags(v)

"""
    TagField(; kw...)

A form field for tags (django-taggit's): its text, as `parse_tags` reads it, cleans to a sorted list of names;
its initial value may be a list of names or TaggitTags (`tags_for(obj)`). Save with `set_tags!(obj, names)`.
"""
TagField(; max_length = nothing, widget = TagWidget(), kw...) = Field(:tags; max_length = max_length, widget = widget, kw...)
"The names a TagField's value holds."
tag_field_value(raw) = raw === nothing ? String[] : raw isa AbstractVector ? sort!(unique(tag_names_of(raw))) : parse_tags(string(raw))
"""
A TagField's names after its own check: the field's `form[:clean_tags]`, a function of the names giving `(names, error
or nothing)` (a package's TagField: JuangoCMS's `AdminTagField` checks their length and drops unknown tags), if it has one.
"""
function tag_form_clean(fld, names)
    h = fld.form === nothing ? nothing : get(fld.form, :clean_tags, nothing)
    h === nothing ? (names, nothing) : h(names)
end

"A tag saved without a slug gets one made from its name (taggit's TagBase.save), for each tag model (`<: TagBase`)."
function tag_slug_receiver(s; instance = nothing, kw...)
    instance isa TagBase && isempty(something(instance.slug, "")) &&
        (instance.slug = unique_tag_slug(instance.name; except_id = instance.pk, tag_model = typeof(instance)))
    nothing
end
Base.@nospecializeinfer function connect_tag_slug!(@nospecialize(T))
    T isa Type && T <: TagBase && !modelmeta(T).proxy || return nothing
    connect!(pre_save, tag_slug_receiver; sender = T, dispatch_uid = "juango.taggit.slug")
    nothing
end

# --- merging tags (taggit's TagAdmin "Merge selected tags" and the deduplicate_tags command) ---------------------------

"""
    merge_tags!(tags, into) -> into

Move every use of `tags` (tags or their ids) to the tag `into` (a tag, or a name: found or made), as taggit's admin
merge and `deduplicate_tags` do: an item whose object has `into` already is deleted, the others point at `into`. The
merged tags are deleted, unless one is `into`; `delete = false` keeps them (taggit's admin action keeps them, unused).
Tags in TaggitTag by default; `tag_model` and `item_model` (a generic item model: a `tag`, `content_type` and
`object_id`) for others.
"""
function merge_tags!(tags, @nospecialize(into); delete::Bool = true, tag_model = TaggitTag, item_model = TaggitItem)
    atomic() do
        into = into isa Model ? into : get_or_create(tag_model; name = string(into))[1]
        for t in tags
            tag = t isa Model ? t : get(tag_model; pk = t)
            tag.pk == into.pk && continue
            for item in collect(filter(item_model; tag = tag))
                if exists(filter(item_model; tag = into, content_type_id = item.content_type_id, object_id = item.object_id))
                    delete!(item)
                else
                    item.tag = into
                    save!(item)
                end
            end
            delete && delete!(tag)
        end
        into
    end
end

"The form of the admin's merge page (taggit's MergeTagsForm)."
merge_tags_form(data = nothing) = Form(Pair{Symbol,Any}[:new_tag_name => CharField(label = "New Tag Name", max_length = 100,
                                                                              help_text = "Enter new or existing tag name")]; data)

"The \"Merge selected tags\" action: keep the selection in the session and go to the merge page (taggit's render_tag_form)."
function taggit_render_tag_form(ma, req, qs)
    selected = Juango.getlist(req.POST, "_selected_action")
    isempty(selected) && (selected = [string(pk) for pk in values_list(qs, :pk; flat = true)])
    if isempty(selected)
        message!(req, :info, "Please select at least one tag.")
        return HttpResponseRedirect(req.path)
    end
    req.session["selected_tag_ids"] = join(selected, ",")
    HttpResponseRedirect(reverse_url("admin:taggit_tag_merge_tags"))
end
"The \"Remove orphaned tags\" action: delete the selected tags that aren't used on anything."
function taggit_remove_orphaned_tags_action(ma, req, qs)
    orphaned = filter(qs; tagged_items__isnull = true)
    n = count(orphaned)
    delete!(orphaned)
    message!(req, :success, "Successfully removed $n orphaned tags.")
    nothing
end
"The admin's merge page (taggit's TagAdmin.merge_tags_view): the selected tags' uses go to the tag named in its form."
function taggit_merge_tags_view(req; kw...)
    ma = Admin.get_admin("taggit", model_name(TaggitTag))
    Admin.can(req, ma, :change) || throw(PermissionDenied())
    ids = [s for s in split(string(get(req.session, "selected_tag_ids", "")), ",") if !isempty(s)]
    form = merge_tags_form()
    if req.method == "POST"
        form = merge_tags_form(req.POST)
        if is_valid(form)
            merge_tags!([parse(Int, i) for i in ids if exists(filter(TaggitTag; pk = parse(Int, i)))], form.cleaned_data[:new_tag_name]; delete = false)
            message!(req, :success, "Tags have been merged")
            delete!(req.session, "selected_tag_ids")
            return HttpResponseRedirect(reverse_url("admin:changelist"; app = "taggit", model = model_name(TaggitTag)))
        end
        message!(req, :error, "Form is invalid.")
    end
    ctx = Admin.base_context(req, "Merge tags")
    merge!(ctx, Dict{String,Any}("form" => form, "opts" => Admin.opts(ma), "selected_tag_ids" => ids,
                                 "selected_tags" => collect(filter(TaggitTag; pk__in = [parse(Int, i) for i in ids if all(isdigit, i)]))))
    render(req, "admin/taggit/merge_tags_form.html", ctx)
end

"""
`deduplicate_tags` (taggit's command): with `TAGGIT_CASE_INSENSITIVE`, merge the tags whose names differ only in case
into the first of them (by id).
"""
function deduplicate_tags_command(opts)
    if taggit_setting(:TAGGIT_CASE_INSENSITIVE) !== true
        cmd_write("TAGGIT_CASE_INSENSITIVE is not enabled."; style = :ERROR)
        return
    end
    seen = Dict{String,Any}()
    for tag in collect(order_by(base_objects(TaggitTag), "pk"))
        key = lowercase(tag.name)
        haskey(seen, key) ? merge_tags!([tag], seen[key]) : (seen[key] = tag)
    end
    cmd_write("Tag deduplication complete."; style = :SUCCESS)
end

const TAGGIT_APP = App("taggit"; name = "juango.taggit", verbose_name = "Taggit", requires = ["contenttypes"], settings = TAGGIT_SETTINGS, ready = function ()
    foreach(connect_tag_slug!, MODEL_LIST)
    # (and the tag models declared later)
    connect!(class_prepared, (s; kw...) -> connect_tag_slug!(s); dispatch_uid = "juango.taggit.tag_models")
    if is_installed("admin")
        Admin.is_registered(TaggitTag) || Admin.register!(TaggitTag; list_display = [:name, :slug], search_fields = [:name], ordering = [:name, :slug],
                                                          prepopulated_fields = Dict(:slug => [:name]),
                                                          inlines = [Admin.StackedInline(TaggitItem; extra = 0)],
                                                          actions = [Admin.action(taggit_render_tag_form; name = "render_tag_form", description = "Merge selected tags"),
                                                                     Admin.action(taggit_remove_orphaned_tags_action; name = "remove_orphaned_tags_action",
                                                                                  description = "Remove orphaned tags")],
                                                          urls = [path("merge-tags/", taggit_merge_tags_view; name = "taggit_tag_merge_tags")])
    end
    register_command!("remove_orphaned_tags"; help = "Remove tags that aren't used on anything") do opts
        qs = filter(TaggitTag; tagged_items__isnull = true)
        n = count(qs)
        delete!(qs)
        println(cmd_stdout(), "Removed $n orphaned tag", n == 1 ? "." : "s.")
    end
    register_command!(deduplicate_tags_command, "deduplicate_tags"; help = "Identify and remove duplicate tags based on case insensitivity")
end)
