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

const TAGGIT_SETTINGS = [:TAGGIT_CASE_INSENSITIVE => false, :TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING => false,
                         :TAGGIT_TAGS_FROM_STRING => nothing, :TAGGIT_STRING_FROM_TAGS => nothing]
taggit_setting(k) = get(settings, k, Dict(TAGGIT_SETTINGS)[k])

@model struct TaggitTag
    name = CharField(max_length = 100, unique = true, verbose_name = "name")
    slug = SlugField(max_length = 100, unique = true, allow_unicode = true, blank = true, verbose_name = "slug")
    Meta(name = "Tag", table = "juango_taggit_tag", app_label = "taggit", ordering = ["name"], verbose_name = "tag", verbose_name_plural = "tags")
end
@model struct TaggitItem
    tag = ForeignKey(TaggitTag; on_delete = :CASCADE, related_name = :tagged_items)
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = :taggit_items, verbose_name = "content type")
    object_id = IntegerField(db_index = true, verbose_name = "object ID")
    content_object = GenericForeignKey()
    Meta(name = "TaggedItem", table = "juango_taggit_taggeditem", app_label = "taggit", unique_together = [(:content_type, :object_id, :tag)],
         verbose_name = "tagged item", verbose_name_plural = "tagged items")
end
Base.show(io::IO, t::TaggitTag) = print(io, t.name)
Base.show(io::IO, i::TaggitItem) = print(io, i.content_type_id, ":", i.object_id, " tagged with ", i.tag)

"""
    TaggableManager(; related_query_name = nothing, blank = false, editable = true)

A model's tags (django-taggit's field): a GenericRelation to TaggitItem. `post.tags` is the post's items,
`filter(Post; tags__tag__name = "julia")` works, and deleting a post deletes its items. The tags themselves:
`tags_for(post)`, `tag_names(post)`, `add_tags!`, `remove_tags!`, `set_tags!`, `clear_tags!`. As taggit's, it's
editable (a form of the model's fields may have a TagField for it) and required in a form unless `blank = true`.
"""
function TaggableManager(; related_query_name = nothing, blank::Bool = false, editable::Bool = true)
    f = GenericRelation(TaggitItem; related_query_name = related_query_name)
    f.blank = blank
    f.editable = editable
    # (joins match the tags of the model's multi-table subclasses too, as taggit's get_extra_restriction: a Book's tags
    # include those its novels were given, #425)
    # (`prefetch_related(qs, :tags)` loads the items with their tags, in one query: taggit's prefetch of a manager's tags)
    f.form = Dict{Symbol,Any}(:ct_subclasses => true, :prefetch_select_related => :tag)
    f
end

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
", " (TAGGIT_STRING_FROM_TAGS replaces it). `tags` are TaggitTags or names.
"""
function edit_string_for_tags(tags)
    f = taggit_setting(:TAGGIT_STRING_FROM_TAGS)
    f === nothing || return string(f(tags))
    names = String[]
    for t in tags
        n = t isa TaggitTag ? t.name : string(t)
        push!(names, occursin(',', n) || occursin(' ', n) ? "\"$n\"" : n)
    end
    join(sort!(names), ", ")
end

# --- the tags --------------------------------------------------------------------------------------------------

"A unique slug for a tag's name: slugify'd (`_1`, `_2`, ... when taken; ASCII with TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING)."
function unique_tag_slug(name; except_id = nothing)
    base = slugify(name; allow_unicode = taggit_setting(:TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING) !== true)
    isempty(base) && (base = "tag")
    cand, i = base, 1
    while true
        qs = filter(TaggitTag; slug = cand)
        except_id === nothing || (qs = exclude(qs; id = except_id))
        exists(qs) || return cand
        cand = string(base, "_", i); i += 1
    end
end

"`get_tag(t)`: the TaggitTag named `t` (case-insensitively with TAGGIT_CASE_INSENSITIVE), made if there's none; a TaggitTag as it is."
function get_tag(t)
    t isa TaggitTag && return t
    name = strip(string(t))
    isempty(name) && throw(ArgumentError("a tag needs a name"))
    tag = first(filter(TaggitTag; Dict(taggit_setting(:TAGGIT_CASE_INSENSITIVE) === true ? :name__iexact => name : :name => name)...))
    tag === nothing ? create(TaggitTag; name = name, slug = unique_tag_slug(name)) : tag
end
tag_lookup(names) = taggit_setting(:TAGGIT_CASE_INSENSITIVE) === true ?
    reduce(|, [Q(tag__name__iexact = n) for n in names]) : Q(tag__name__in = collect(names))
tag_names_of(tags) = String[t isa TaggitTag ? t.name : strip(string(t)) for t in tags]

"`tag_items(obj)`: the object's TaggitItem rows."
tag_items(@nospecialize(obj::Model)) = filter(TaggitItem; content_type = get_for_model(typeof(obj)), object_id = obj.id)

"""
    tags_for(obj) -> queryset of TaggitTag
    tags_for(Model or queryset) -> the tags used on any of them

An object's tags, by name; or the tags of a model's (or a queryset's) objects (django-taggit's `tags_for`).
"""
tags_for(@nospecialize(obj::Model)) = filter(TaggitTag; tagged_items__content_type = get_for_model(typeof(obj)), tagged_items__object_id = obj.id)
function tags_for(@nospecialize(M::Union{Type,QuerySet}))
    T = M isa Type ? M : queryset_model(M)
    qs = filter(TaggitTag; tagged_items__content_type = get_for_model(T))
    M isa QuerySet && (qs = filter(qs; tagged_items__object_id__in = collect(values_list(M, :id; flat = true))))
    distinct(qs)
end
"""
    prefetched_tag_items(obj) -> Vector or nothing

The object's tagged items a `prefetch_related` of one of its TaggableManagers loaded (with their tags), or nothing.
"""
function prefetched_tag_items(@nospecialize(obj::Model))
    cache = getfield(obj, :_cache)::Dict{Symbol,Any}
    isempty(cache) && return nothing
    for g in generic_relations(typeof(obj))
        g.related === TaggitItem || continue
        c = get(cache, g.name, nothing)
        c isa PrefetchedList && (note_eager_use(typeof(obj), g.name); return c.items)
    end
    nothing
end
"Forget the tags prefetched on an object (its tags changed)."
function forget_prefetched_tags!(@nospecialize(obj::Model))
    for g in generic_relations(typeof(obj))
        g.related === TaggitItem && forget_prefetched!(obj, g.name)
    end
    obj
end
"`tag_names(obj)`: its tags' names, sorted (those `prefetch_related(qs, :tags)` loaded, without a query)."
function tag_names(@nospecialize(obj::Model))
    items = prefetched_tag_items(obj)
    items === nothing || return sort!(String[i.tag.name for i in items])
    String[t.name for t in tags_for(obj)]
end
"`tag_slugs(obj)`: its tags' slugs, by name."
tag_slugs(@nospecialize(obj::Model)) = String[t.slug for t in tags_for(obj)]

"""
    add_tags!(obj, tags...)

Tag an object (names or TaggitTags; a name that's new makes a tag). A tag it has already is left alone.
"""
function add_tags!(@nospecialize(obj::Model), @nospecialize(tags...))
    require_app("taggit", "add_tags!")
    obj.id === nothing && throw(ArgumentError("save the object before tagging it"))
    ct = get_for_model(typeof(obj))
    for t in tags
        get_or_create(TaggitItem; tag = get_tag(t), content_type = ct, object_id = obj.id)
    end
    forget_prefetched_tags!(obj)
end
"`remove_tags!(obj, tags...)`: untag an object (the tags themselves stay)."
function remove_tags!(@nospecialize(obj::Model), @nospecialize(tags...))
    isempty(tags) || delete!(filter(tag_items(obj), tag_lookup(tag_names_of(tags))))
    forget_prefetched_tags!(obj)
end
"`clear_tags!(obj)`: remove all its tags."
clear_tags!(@nospecialize(obj::Model)) = (delete!(tag_items(obj)); forget_prefetched_tags!(obj))
"""
    set_tags!(obj, tags; clear = false)

Make `tags` (a list of names or TaggitTags, or a string for `parse_tags`) the object's tags: the others are
removed, the new ones added (with `clear`, all removed first).
"""
function set_tags!(@nospecialize(obj::Model), tags; clear::Bool = false)
    tags isa AbstractString && (tags = parse_tags(tags))
    if clear
        clear_tags!(obj)
        return add_tags!(obj, tags...)
    end
    want = tag_names_of(tags)
    norm = taggit_setting(:TAGGIT_CASE_INSENSITIVE) === true ? lowercase : identity
    wanted = Set(norm.(want))
    have = tag_names(obj)
    gone = [n for n in have if !(norm(n) in wanted)]
    isempty(gone) || remove_tags!(obj, gone...)
    held = Set(norm.(have))
    add_tags!(obj, [t for (t, n) in zip(tags, want) if !(norm(n) in held)]...)
end

"""
    tagged_with(Model or queryset, tags...; any = false) -> queryset

The objects with all of the tags (`any = true`: any of them).
"""
function tagged_with(@nospecialize(M::Union{Type,QuerySet}), @nospecialize(tags...); any::Bool = false)
    qs = M isa Type ? objects(M) : M
    items = filter(TaggitItem; content_type = get_for_model(queryset_model(qs)))
    names = tag_names_of(tags)
    isempty(names) && return none(qs)
    if any
        return filter(qs; id__in = unique(collect(values_list(filter(items, tag_lookup(names)), :object_id; flat = true))))
    end
    for n in names
        qs = filter(qs; id__in = collect(values_list(filter(items, tag_lookup([n])), :object_id; flat = true)))
    end
    qs
end

"""
    most_common(Model or queryset; min_count = nothing) -> Vector of (tag, num_times)

The tags used on a model's (or a queryset's) objects, the most used first (then by name), with how many
objects each tags; `min_count` leaves out rarer ones (django-taggit's `most_common`).
"""
function most_common(@nospecialize(M::Union{Type,QuerySet}); min_count = nothing)
    T = M isa Type ? M : queryset_model(M)
    items = filter(TaggitItem; content_type = get_for_model(T))
    M isa QuerySet && (items = filter(items; object_id__in = collect(values_list(M, :id; flat = true))))
    n = Dict{Int,Int}()
    for tid in values_list(items, :tag_id; flat = true)
        n[tid] = get(n, tid, 0) + 1
    end
    tags = Dict(t.id => t for t in filter(TaggitTag; id__in = collect(keys(n))))
    out = [(tag = tags[k], num_times = v) for (k, v) in n if min_count === nothing || v >= min_count]
    sort!(out; by = x -> (-x.num_times, x.tag.name))
end

"""
    similar_objects(obj) -> Vector of (object, similar_tags)

Other objects of the same model sharing tags with `obj`, those sharing the most first (django-taggit's
`similar_objects`).
"""
function similar_objects(@nospecialize(obj::Model))
    T = typeof(obj)
    ct = get_for_model(T)
    tids = collect(values_list(tag_items(obj), :tag_id; flat = true))
    isempty(tids) && return NamedTuple{(:object, :similar_tags),Tuple{T,Int}}[]
    n = Dict{Int,Int}()
    for oid in values_list(exclude(filter(TaggitItem; content_type = ct, tag_id__in = tids); object_id = obj.id), :object_id; flat = true)
        n[oid] = get(n, oid, 0) + 1
    end
    objs = Dict(o.id => o for o in filter(T; id__in = collect(keys(n))))
    out = [(object = objs[k], similar_tags = v) for (k, v) in n if haskey(objs, k)]
    sort!(out; by = x -> (-x.similar_tags, x.object.id))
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

const TAGGIT_APP = App("taggit"; name = "juango.taggit", verbose_name = "Taggit", requires = ["contenttypes"], settings = TAGGIT_SETTINGS, ready = function ()
    connect!(pre_save, (s; instance = nothing, kw...) -> (instance isa TaggitTag && isempty(something(instance.slug, "")) &&
                                                         (instance.slug = unique_tag_slug(instance.name; except_id = instance.id)); nothing);
             sender = TaggitTag, dispatch_uid = "juango.taggit.slug")
    if is_installed("admin")
        Admin.is_registered(TaggitTag) || Admin.register!(TaggitTag; list_display = [:name, :slug], search_fields = [:name], ordering = [:name],
                                                          inlines = [Admin.TabularInline(TaggitItem; extra = 0)])
    end
    register_command!("remove_orphaned_tags"; help = "Remove tags that aren't used on anything") do opts
        qs = filter(TaggitTag; tagged_items__isnull = true)
        n = count(qs)
        delete!(qs)
        println(cmd_stdout(), "Removed $n orphaned tag", n == 1 ? "." : "s.")
    end
end)
