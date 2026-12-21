# --- pages: the tree, page types, sites, URLs and serving (Wagtail's wagtail.models.Page and Site) ---------------
#
#     @model struct BlogPage <: Page                          # a page type: a multi-table child of Page
#         intro = TextField(blank = true)
#         Meta(template = "blog/blog_page.html", parent_page_types = [:BlogIndexPage])
#     end
#     JuangoCMS.get_context(p::BlogPage, req) = merge(default_context(p, req), Dict("recent" => recent_posts()))
#
#     home = root_page_of(default_site())
#     post = add_child!(home, BlogPage(; title = "Hello", intro = "..."))   # slug "hello", url_path "/home/hello/"
#     publish!(save_revision!(post))
#     post.url                                                # "/hello/"
#
# Every page is a row of `Page` (the tree: path, depth, numchild, from treebeard's MPNode) and of its own type's
# table; `content_type` says which type, and `specific(page)` loads it. Page types aren't Julia subtypes of Page
# (multi-table children never are), so the functions here take any model and the page-wide attributes
# (`page.url`, `page.specific`, ...) come from `tattr(::Type{Page}, ...)`, which every page type inherits.

@model struct Page <: MPNode
    title = CharField(max_length = 255, verbose_name = "title", help_text = "The page title as you'd like it to be seen by the public")
    draft_title = CharField(max_length = 255, editable = false, default = "")
    slug = SlugField(max_length = 255, allow_unicode = true, verbose_name = "slug",
                     help_text = "The name of the page as it will appear in URLs e.g http://domain.com/blog/[my-slug]/")
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = :pages, verbose_name = "content type")
    url_path = TextField(blank = true, editable = false, default = "", verbose_name = "URL path")
    owner = ForeignKey(:__user_model__; null = true, blank = true, on_delete = :SET_NULL, editable = true,
                       related_name = :owned_pages, verbose_name = "owner")
    seo_title = CharField(max_length = 255, blank = true, default = "", verbose_name = "title tag",
                          help_text = "The name of the page displayed on search engine results as the clickable headline.")
    show_in_menus = BooleanField(default = false, verbose_name = "show in menus",
                                 help_text = "Whether a link to this page will appear in automatically generated menus")
    search_description = TextField(blank = true, default = "", verbose_name = "meta description",
                                   help_text = "The descriptive text displayed underneath a headline in search engine results.")
    # (drafts and publishing: Wagtail's DraftStateMixin)
    live = BooleanField(default = true, editable = false, verbose_name = "live")
    has_unpublished_changes = BooleanField(default = false, editable = false, verbose_name = "has unpublished changes")
    first_published_at = DateTimeField(null = true, blank = true, db_index = true, verbose_name = "first published at")
    last_published_at = DateTimeField(null = true, editable = false, verbose_name = "last published at")
    live_revision = ForeignKey(:Revision; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                               related_name = Symbol("+"), verbose_name = "live revision")
    go_live_at = DateTimeField(null = true, blank = true, verbose_name = "go live date/time")
    expire_at = DateTimeField(null = true, blank = true, verbose_name = "expiry date/time")
    expired = BooleanField(default = false, editable = false, verbose_name = "expired")
    # (revisions: Wagtail's RevisionMixin)
    latest_revision = ForeignKey(:Revision; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                                 related_name = Symbol("+"), verbose_name = "latest revision")
    latest_revision_created_at = DateTimeField(null = true, editable = false, verbose_name = "latest revision created at")
    # (locking: Wagtail's LockableMixin)
    locked = BooleanField(default = false, editable = false, verbose_name = "locked")
    locked_at = DateTimeField(null = true, editable = false, verbose_name = "locked at")
    locked_by = ForeignKey(:__user_model__; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                           related_name = :locked_pages, verbose_name = "locked by")
    # (an alias of this page, kept in sync with it when it's published: aliases.jl)
    alias_of = ForeignKey(:Page; null = true, blank = true, editable = false, on_delete = :SET_NULL, related_name = :aliases)
    # (its translations share its translation_key: Wagtail's TranslatableMixin, i18n.jl)
    translation_key = Juango.UUIDField(default = uuid4, editable = false)
    locale = ForeignKey(:Locale; on_delete = :PROTECT, related_name = Symbol("+"), editable = false, verbose_name = "locale")
    Meta(table = "cms_page", app_label = "cms", verbose_name = "page", template = "cms/page.html", is_creatable = false,
         unique_together = [(:translation_key, :locale)],
         permissions = [("bulk_delete_page", "Delete pages with children"), ("lock_page", "Lock/unlock pages you've locked"),
                        ("publish_page", "Publish any page"), ("unlock_page", "Unlock any page"),
                        ("access_admin", "Can access the CMS editor")])
end
Base.show(io::IO, p::Page) = print(io, p.title)

# --- page types ------------------------------------------------------------------------------------------------------

const PAGE_MODEL_CACHE = Dict{Any,Bool}()
const PAGE_MODEL_LOCK = ReentrantLock()

"`is_page_model(T)`: `T` is `Page` or a page type (a multi-table descendant of Page)."
function is_page_model(@nospecialize(T))
    T isa Type && T <: Model || return false
    T === Page && return true
    isabstracttype(T) && return false              # (an abstract model below Page, a base of page types: not one itself)
    lock(PAGE_MODEL_LOCK) do
        get!(PAGE_MODEL_CACHE, T) do
            P = modelmeta(T).parent
            P !== nothing && !modelmeta(T).proxy && is_page_model(P)
        end
    end
end
"`is_page(obj)`: a page, of any type."
is_page(@nospecialize(obj)) = obj isa Model && is_page_model(typeof(obj))

"`page_models()`: `Page` and every page type, in the order they were defined (Wagtail's get_page_models)."
page_models() = Any[T for T in all_models() if is_page_model(T)]

# --- the base page model (Wagtail's WAGTAIL_PAGE_MODEL and swapper.load_model("wagtailcore", "Page")) ------------------

"""
    get_page_model_string() -> String

The label of the base page model (Wagtail's `swapper.get_model_name("wagtailcore", "Page")`): the `WAGTAIL_PAGE_MODEL`
setting, `"cms.Page"` by default.
"""
get_page_model_string() = string(something(get(settings, :WAGTAIL_PAGE_MODEL, nothing), "cms.Page"))

"""
    get_page_model() -> Page

The base page model (Wagtail's `swapper.load_model("wagtailcore", "Page")`), for code that shouldn't name `Page`: always
JuangoCMS's `Page`. Wagtail 8 lets a project put a model of its own in its place (`WAGTAIL_PAGE_MODEL`, a subclass of
`AbstractPage`); JuangoCMS can't (its models refer to `Page`'s table, and Julia types are fixed when the package is
compiled), so a `WAGTAIL_PAGE_MODEL` naming another model is an `ImproperlyConfigured` error (and the `cms.E001` check's).
Fields every page type shares go in an abstract model below `Page` (`@abstract_model struct BasePage <: Page`).
"""
function get_page_model()
    label = get_page_model_string()
    page_model_label_ok(label) || throw(ImproperlyConfigured(page_model_swap_message(label)))
    Page
end
page_model_label_ok(label) = lowercase(label) == "cms.page"
page_model_swap_message(label) =
    "WAGTAIL_PAGE_MODEL = \"$label\": JuangoCMS's base page model can't be swapped; it must be \"cms.Page\" (or unset)."
"The `cms.E001` check: `WAGTAIL_PAGE_MODEL` names a model other than `cms.Page`."
function page_model_check_errors()
    label = get_page_model_string()
    page_model_label_ok(label) && return Juango.CheckMessage[]
    Juango.CheckMessage[Juango.CheckMessage(:error, page_model_swap_message(label); id = "cms.E001",
        hint = "Give the fields every page type shares to an abstract model below Page (@abstract_model struct BasePage <: Page ... end) and declare the page types below it.")]
end
register_page_model_check!() = Juango.register_check!(page_model_check_errors)

"`page_option(T, name, default)`: a page type's own option from its `Meta(...)` (template, subpage_types, max_count, ...)."
page_option(@nospecialize(T), k::Symbol, default) = get(modelmeta(T).extra, k, default)

"""
    is_subpage_model(T, P)

`T` is `P` or one of `P`'s page types below it (Wagtail's `issubclass` on page classes).
"""
function is_subpage_model(@nospecialize(T), @nospecialize(P))
    R = T
    while R !== nothing
        R === P && return true
        R = modelmeta(R).parent
    end
    false
end

"The page types a `subpage_types` / `parent_page_types` list names: types, `:Name`, `\"Name\"` or `\"app.Name\"`."
function resolve_page_models(@nospecialize(T), list)
    out = Any[]
    for x in list
        M = x isa Type ? x : resolve_page_name(T, string(x))
        is_page_model(M) || throw(ImproperlyConfigured("$(nameof(T)): $(x) in subpage_types/parent_page_types is not a page type"))
        push!(out, M)
    end
    out
end
function resolve_page_name(@nospecialize(T), s::AbstractString)
    if occursin('.', s)
        app, name = split(s, '.'; limit = 2)
        for M in page_models()
            lowercase(modelmeta(M).app) == lowercase(app) && lowercase(string(nameof(M))) == lowercase(name) && return M
        end
    else
        app = modelmeta(T).app
        ms = page_models()
        for M in ms                          # (the same app first, as Django's "Model" in a lazy reference)
            modelmeta(M).app == app && string(nameof(M)) == s && return M
        end
        for M in ms
            string(nameof(M)) == s && return M
        end
    end
    throw(ImproperlyConfigured("$(nameof(T)): no page type named '$s' (in subpage_types / parent_page_types)"))
end

"`clean_subpage_models(T)`: the page types its `subpage_types` names (all of them when it names none)."
clean_subpage_models(@nospecialize(T)) =
    (st = page_option(T, :subpage_types, nothing); st === nothing ? page_models() : resolve_page_models(T, st))
"`clean_parent_page_models(T)`: the page types its `parent_page_types` names (all of them when it names none)."
clean_parent_page_models(@nospecialize(T)) =
    (pt = page_option(T, :parent_page_types, nothing); pt === nothing ? page_models() : resolve_page_models(T, pt))

"`allowed_subpage_models(T)`: page types that may go under a `T`: in its subpage_types, and with `T` in their parent_page_types."
allowed_subpage_models(@nospecialize(T)) = Any[M for M in clean_subpage_models(T) if any(P -> P === T, clean_parent_page_models(M))]
"`allowed_parent_page_models(T)`: page types a `T` may go under."
allowed_parent_page_models(@nospecialize(T)) = Any[P for P in clean_parent_page_models(T) if any(M -> M === T, clean_subpage_models(P))]

"`is_creatable(T)`: editors can create pages of this type (`Meta(is_creatable = false)` says no; Page itself isn't)."
is_creatable(@nospecialize(T)) = T === Page ? false : page_option(T, :is_creatable, true) === true
"`creatable_subpage_models(T)`: the allowed subpage types editors can create."
creatable_subpage_models(@nospecialize(T)) = Any[M for M in allowed_subpage_models(T) if is_creatable(M)]

"`can_exist_under(T, parent)`: a `T` is allowed under this page (by the parent's specific type)."
can_exist_under(@nospecialize(T), @nospecialize(parent)) = any(P -> P === specific_class(parent), allowed_parent_page_models(T))

"""
    can_create_at(T, parent)

A new `T` can be created under `parent`: creatable, allowed there, and within `Meta(max_count = n)` (pages of the
type in all) and `Meta(max_count_per_parent = n)` (under one parent).
"""
can_create_at(@nospecialize(T), @nospecialize(parent)) = default_can_create_at(T, parent)
"`default_can_create_at(T, parent)`: `can_create_at`'s default, for a page type's own (`JuangoCMS.can_create_at(::Type{MyPage}, parent)`)."
function default_can_create_at(@nospecialize(T), @nospecialize(parent))
    is_creatable(T) && can_exist_under(T, parent) || return false
    mc = page_option(T, :max_count, nothing)
    mc === nothing || count(objects(T)) < mc || return false
    mcp = page_option(T, :max_count_per_parent, nothing)
    mcp === nothing || count(filter(objects(Page), child_of_q(parent) & Q(content_type = get_for_model(T)))) < mcp || return false
    true
end

"""
`can_move_to(page, parent)`: the page's type may go under `parent`, and there's room for it there (`Meta(max_count_per_parent)`,
not counting the page itself), as Wagtail's. Its slug is checked when it moves.
"""
function can_move_to(@nospecialize(page), @nospecialize(parent))
    # (not into another locale's tree: only the root has children of several locales, as Wagtail's)
    parent.depth == 1 || parent.locale_id == page.locale_id || return false
    T = specific_class(page)
    can_exist_under(T, parent) || return false
    mcp = page_option(T, :max_count_per_parent, nothing)
    mcp === nothing || count(exclude(filter(objects(Page), child_of_q(parent) & Q(content_type = get_for_model(T))); id = page.id)) < mcp
end

"`page_template(page, req = nothing)`: the template its `serve` renders: `Meta(template)`, or `Meta(ajax_template)` for XHR requests; by default \"<app>/<model_name>.html\" (\"blog/blog_page.html\")."
function page_template(@nospecialize(page), req = nothing)
    T = typeof(page)
    if req isa Request && get(req.headers, "x-requested-with", "") == "XMLHttpRequest"
        t = page_option(T, :ajax_template, nothing)
        t === nothing || return t
    end
    page_option(T, :template, "$(modelmeta(T).app)/$(camelcase_to_underscore(string(nameof(T)))).html")
end

"\"BlogPage\" -> \"blog_page\" (Wagtail's camelcase_to_underscore)."
camelcase_to_underscore(s::AbstractString) = lowercase(replace(s, r"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])" => "_"))

"`page_type_display_name(page)`: the verbose name of its type (\"\" for the root)."
page_type_display_name(@nospecialize(page)) =
    (C = specific_class(page); C === nothing || page.depth == 1 ? "" : modelmeta(C).verbose_name)

# --- specific: the page as its own type ---------------------------------------------------------------------------

"`specific_class(page)`: the page's own type (from its content type), or `nothing` if that model is gone."
function specific_class(@nospecialize(page))
    ctid = page.content_type_id
    ctid === nothing && return typeof(page)
    C = get!(instance_cache(page), :_cms_specific_class) do
        model_class(Juango.get_for_id(ctid))           # (cached, as Django's ContentType.objects.get_for_id)
    end
    C
end

"""
    specific(page) -> page of its own type
    specific(qs; defer = false) -> SpecificQuerySet

The page as an instance of its own type (a `BlogPage` for a page created as one), loaded with one query and
remembered on the page. For a queryset, a lazy `SpecificQuerySet` of every page so (one query, then one per type, in
the queryset's order: see specific_queryset.jl).
"""
function specific(@nospecialize(page::Model))
    C = specific_class(page)
    (C === nothing || typeof(page) === C) && return page
    get!(instance_cache(page), :_cms_specific) do
        get(base_objects(C); id = page.id)
    end
end

# --- defaults on save: content type, slug, draft title, url_path (Wagtail's Page.save) -----------------------------

"Saves inside this skip the page's validation (Wagtail's `save(clean=False)`)."
const PAGE_SAVE_CLEAN = Base.ScopedValues.ScopedValue(true)

"""
    save_page!(page; clean = true, update_fields = nothing, user = nothing, log_action = false)

`save!` for a page, as Wagtail's `page.save(clean=...)`: a live page is validated in full (`full_clean`) and a draft
only in its title and slug; `clean = false` skips that. (A plain `save!` cleans too.) A new page logs "wagtail.create";
`log_action = "wagtail.lock"` (an action) logs it for a page that was saved already, by `user` (Wagtail's `log_action`).
"""
function save_page!(@nospecialize(page::Model); clean::Bool = true, update_fields = nothing, user = nothing, log_action = false)
    is_new = page.id === nothing
    r = Base.ScopedValues.with(PAGE_SAVE_CLEAN => clean, LOG_PAGE_CREATE => log_action !== nothing) do
        update_fields === nothing ? save!(page) : save!(page; update_fields = update_fields)
    end
    !is_new && log_action isa AbstractString && JuangoCMS.log_action(page, log_action; user = user)    # (audit_log.jl)
    r
end

"Wagtail's `_slug_is_available`: no other child of `parent` has this slug."
function slug_is_available(slug, @nospecialize(parent), @nospecialize(page = nothing))
    parent === nothing && return true
    qs = filter(objects(Page), child_of_q(parent) & Q(slug = slug))
    page === nothing || page.id === nothing || (qs = exclude(qs; id = page.id))
    !exists(qs)
end

function autogenerated_slug(@nospecialize(page), base)
    parent = page_parent(page)
    candidate, n = base, 1
    while !slug_is_available(candidate, parent, page)
        n += 1
        candidate = "$base-$n"
    end
    candidate
end

"The page's parent, from its path (it may not be saved yet: add_child! sets the path first); nothing for a root."
page_parent(@nospecialize(page)) =
    (page.depth === nothing || page.depth <= 1 || page.path === nothing) ? nothing : first(filter(objects(Page); path = mp_parent_path(page.path)))

"Slug and draft title from the title, when they're empty (Wagtail's `_set_core_field_defaults`)."
function set_core_field_defaults!(@nospecialize(page))
    if isempty(something(page.slug, ""))
        base = slugify(something(page.title, ""); allow_unicode = get(settings, :CMS_ALLOW_UNICODE_SLUGS, true) === true)
        isempty(base) || (page.slug = autogenerated_slug(page, base))
    end
    isempty(something(page.draft_title, "")) && (page.draft_title = something(page.title, ""))
    set_default_locale!(page)                                 # (its parent's: i18n.jl)
    page
end

"The slug's uniqueness among its siblings, as a field error (Wagtail's `_check_slug_is_unique`)."
function slug_errors(@nospecialize(page))
    errs = Dict{Symbol,Vector{String}}()
    parent = page_parent(page)
    if !slug_is_available(page.slug, parent, page)
        errs[:slug] = ["The slug '$(page.slug)' is already in use within the parent page at '$(something(page_url(parent), parent.url_path))'"]
    end
    errs
end

"""
    clean_page(page; full = page.live) -> Dict of errors

A page's validation, as Wagtail's: the defaults (slug, draft title) are filled in, then a full `full_clean` (with
the slug unique among its siblings) for a live page, or the title and slug only for a draft.
"""
function clean_page(@nospecialize(page::Model); full::Bool = page.live === true)
    set_core_field_defaults!(page)
    errs = full ? model_errors(page) : Dict{Symbol,Vector{String}}()
    if !full
        isempty(something(page.title, "")) && (errs[:title] = ["This field cannot be blank."])
    end
    for (k, v) in slug_errors(page)
        append!(get!(errs, k, String[]), v)
    end
    errs
end

function page_pre_save(sender; instance, raw = false, update_fields = nothing, kw...)
    is_page_model(sender) || return
    raw === true && return
    page = instance
    page.content_type_id === nothing && (page.content_type = get_for_model(typeof(page)))
    if PAGE_SAVE_CLEAN[]
        errs = clean_page(page)
        isempty(errs) || throw(ValidationError(errs))
    else
        set_core_field_defaults!(page)
    end
    if page.id === nothing
        set_url_path!(page, page_parent(page))
    elseif update_fields === nothing || :slug in update_fields || "slug" in update_fields
        old = first(values_list(filter(objects(Page); id = page.id), :slug, :url_path))
        if old !== nothing && old[1] != page.slug
            # (the page as it was, as its own type, for page_slug_changed's `instance_before`, as Wagtail's)
            C = something(specific_class(page), typeof(page))
            instance_cache(page)[:_cms_old_record] = first(filter(objects(C); id = page.id))
            set_url_path!(page, page_parent(page))
            instance_cache(page)[:_cms_old_url_path] = old[2]
        end
    end
    nothing
end

function page_post_save(sender; instance, raw = false, created = false, kw...)
    is_page_model(sender) || return
    raw === true && return
    page = instance
    old = pop!(instance_cache(page), :_cms_old_url_path, nothing)
    if old !== nothing
        update_descendant_url_paths!(page, old, page.url_path)
        send(page_slug_changed, typeof(page); instance = page, instance_before = pop!(instance_cache(page), :_cms_old_record, nothing))
    end
    (created || old !== nothing) && is_site_root(page) && clear_site_root_paths_cache!()
    nothing
end

"`set_url_path!(page, parent)`: `url_path` from the parent's and the slug (\"/\" for a root), as Wagtail's `set_url_path`."
set_url_path!(@nospecialize(page), @nospecialize(parent)) =
    (page.url_path = parent === nothing ? "/" : parent.url_path * page.slug * "/")

function update_descendant_url_paths!(@nospecialize(page), old::AbstractString, new::AbstractString)
    update!(exclude(filter(objects(Page); path__startswith = page.path); id = page.id);
            url_path = Concat(Value(new), Substr(F(:url_path), length(old) + 1)))
end

# --- moving, copying and deleting ----------------------------------------------------------------------------------

"""
    move_page!(page, target, pos = "last-child"; user = nothing)

Move the page (with its subtree) as treebeard's `move_node!` does, then fix the `url_path`s under its new parent
(Wagtail's `page.move`). Raises if its slug is taken there. Logs "wagtail.move", or "wagtail.reorder" when its URL
stays the same (a move among its siblings), by `user`.
"""
function move_page!(@nospecialize(page::Model), @nospecialize(target::Model), pos::AbstractString = "last-child"; user = nothing)
    atomic() do
        newparent = pos in ("first-child", "last-child", "sorted-child") ? target : page_parent(target)
        parent_before = page_parent(page)
        if newparent !== nothing && !slug_is_available(page.slug, newparent, page)
            throw(ValidationError(Dict(:slug => ["The slug '$(page.slug)' is already in use at the selected parent page. Make sure the slug is unique and try again"])))
        end
        old = page.url_path
        new = newparent === nothing ? "/" : get(objects(Page); id = newparent.id).url_path * page.slug * "/"
        send(pre_page_move, specific_class(page); instance = page, parent_page_before = parent_before, parent_page_after = newparent,
             url_path_before = old, url_path_after = new)
        instance_before = specific(get(objects(Page); id = page.id))
        move_node!(page, target, pos)
        moved = get(objects(Page); id = page.id)
        if new != old
            update!(filter(objects(Page); path__startswith = moved.path);
                    url_path = Concat(Value(new), Substr(F(:url_path), length(old) + 1)))
        end
        page.path, page.depth, page.url_path = moved.path, moved.depth, new
        clear_site_root_paths_cache!()
        send(page_moved, specific_class(page); instance = page, parent_page_before = parent_before, parent_page_after = newparent,
             url_path_before = old, url_path_after = new, instance_before = instance_before)
        log_action(specific_or_self(page), new != old ? "wagtail.move" : "wagtail.reorder"; user = user,      # (audit_log.jl)
                   data = Dict{String,Any}("source" => page_ref(parent_before), "destination" => page_ref(newparent)))
        page
    end
end

"`delete_page!(page; user = nothing)`: delete the page and its subtree (Wagtail's `page.delete()`), logging \"wagtail.delete\" for each."
function delete_page!(@nospecialize(page::Model); user = nothing)
    atomic() do
        # (each page's deletion is logged, its descendants' first: Wagtail's DeletePageAction)
        for d in specific(order_by(get_descendants(page), "path"))
            log_action(d, "wagtail.delete"; user = user, deleted = true)
        end
        log_action(specific_or_self(page), "wagtail.delete"; user = user, deleted = true)
        # (live pages are unpublished first, as Wagtail's pre_delete handler: page_unpublished is sent for each)
        for p in specific(live(descendant_of(objects(Page), page; inclusive = true)))
            p.live = false
            send(page_unpublished, typeof(p); instance = p)
        end
        delete_node!(page)
        clear_site_root_paths_cache!()
    end
end

"Fields never copied (Wagtail's `default_exclude_fields_in_copy`); a page type adds its own with `Meta(exclude_fields_in_copy = [...])`."
const DEFAULT_EXCLUDE_FIELDS_IN_COPY = [:id, :depth, :numchild, :url_path, :path, :latest_revision, :wagtail_admin_comments]

"""
    copy_page!(page; to = nothing, recursive = false, update_attrs = Dict(), exclude_fields = [], copy_revisions = true,
               keep_live = true, user = nothing) -> copy

A copy of the page, of its own type (Wagtail's `page.copy`): under `to`, or beside the page. `update_attrs` sets
fields of the copy (a slug that's free there, at least); `Meta(exclude_fields_in_copy)` and `exclude_fields` keep
their defaults. Its revisions are copied too, and its latest draft saved as the copy's latest revision. With
`keep_live = false` the copy is a draft; `recursive = true` copies the subtree.

Its child objects (ParentalKey relations, nested ones too) and ParentalManyToManyField values are copied with it, but
those whose accessor's name is in `exclude_fields`. `process_child_object(source, copy, relation, child)` is called for
each copied child before the copy is saved (`relation` a `ChildRelation`). In the copied revisions each child's key
points to the copy and its `pk` to its copy's (`nothing` for a child that's gone).

A copy is never an alias (copying an alias makes an ordinary page). Each copied page's own view restriction is copied
with it, unless the new parent is private already. The copy (and each translatable child object) gets a new
`translation_key`, unless `reset_translation_key = false` (`copy_for_translation`: the copy is a translation).
"""
function copy_page!(@nospecialize(page::Model); to = nothing, recursive::Bool = false, update_attrs = Dict{Symbol,Any}(),
                    exclude_fields = Symbol[], copy_revisions::Bool = true, keep_live::Bool = true, user = nothing,
                    process_child_object = nothing, reset_translation_key::Bool = true, _place = nothing,
                    _uuid_mapping = Dict{Any,Any}(), log_action = "wagtail.copy")
    page.id === nothing && throw(ArgumentError("copy_page! called on an unsaved page"))
    recursive && to !== nothing && (to.id == page.id || is_descendant_of(to, page)) &&
        throw(ArgumentError("You cannot copy a tree branch recursively into itself"))
    src = specific(page)
    C = typeof(src)
    atomic() do
        exclude = Set{Symbol}(vcat(DEFAULT_EXCLUDE_FIELDS_IN_COPY, Symbol.(page_option(C, :exclude_fields_in_copy, Symbol[])),
                                   Symbol.(collect(exclude_fields))))
        base = Dict{Symbol,Any}(:alias_of => nothing)            # (a copy of an alias is an ordinary page)
        keep_live || merge!(base, Dict{Symbol,Any}(:live => false, :has_unpublished_changes => true, :live_revision => nothing,
                                                   :first_published_at => nothing, :last_published_at => nothing))
        user === nothing || (base[:owner] = user)
        reset_translation_key && (base[:translation_key] = uuid4())      # (not a translation of the page: i18n.jl)
        for (k, v) in update_attrs
            base[Symbol(k)] = v
        end
        copy_, child_map = page_copy_object(src, exclude, base)
        # (a new key for each translatable child, the same for a child and its translations: Wagtail's generate_translation_key)
        new_key(k) = get!(uuid4, _uuid_mapping, string(k))
        for ((rel, _), obj) in child_map
            for o in (obj isa AbstractVector ? obj : Any[obj])
                process_child_object === nothing || process_child_object(src, copy_, rel, o)
                reset_translation_key && is_translatable(o) && (o.translation_key = new_key(o.translation_key))
            end
        end
        copy_ = to === nothing ? Juango.add_sibling!(get(objects(Page); id = src.id), "last-sibling", copy_) : add_child!(to, copy_)
        copy_m2m_relations!(src, copy_, exclude)
        if copy_revisions
            rels = child_relations(C)
            copy_data = nothing
            for rev in order_by(page_revisions(src), "created_at", "id")
                content = deepcopy(Dict{String,Any}(rev.content))
                content["pk"] = copy_.id
                for rel in rels
                    list = get(content, string(rel.name), nothing)    # (none: a revision made before the relation was)
                    list isa AbstractVector || continue
                    for cd in list
                        cd isa AbstractDict || continue
                        cd[string(rel.field.name)] = copy_.id
                        new = get(child_map, (rel, get(cd, "pk", nothing)), nothing)
                        cd["pk"] = new isa Model ? new.pk : nothing
                        reset_translation_key && haskey(cd, "translation_key") && cd["translation_key"] !== nothing &&
                            (cd["translation_key"] = string(new_key(cd["translation_key"])))
                    end
                end
                # (what isn't copied: the copy's values, as Wagtail's)
                for k in exclude
                    haskey(content, string(k)) || continue
                    copy_data === nothing && (copy_data = page_content(copy_))
                    content[string(k)] = get(copy_data, string(k), nothing)
                end
                new = create(Revision; content_type_id = rev.content_type_id, base_content_type_id = rev.base_content_type_id,
                             object_id = string(copy_.id), created_at = rev.created_at, user_id = rev.user_id, object_str = rev.object_str,
                             content = content, approved_go_live_at = nothing)
                rev.id == src.latest_revision_id && (copy_.latest_revision = new)
            end
        end
        latest = latest_revision_as_object(copy_)
        for (k, v) in update_attrs
            setproperty!(latest, Symbol(k), v)
        end
        rev = save_revision!(latest; user = user, changed = false, clean = false)
        copy_.latest_revision = rev
        copy_.latest_revision_created_at = rev.created_at
        copy_.draft_title = latest.title
        if keep_live && copy_.live === true
            copy_.live_revision = rev
            copy_.last_published_at = rev.created_at
            copy_.first_published_at = rev.created_at
            save_page!(copy_; clean = false, update_fields = [:live_revision, :last_published_at, :first_published_at])
        end
        copy_.live === true && send(page_published, C; instance = copy_, revision = rev)
        if log_action isa AbstractString                                       # (audit_log.jl)
            dest = to === nothing ? page_parent(src) : to
            # (Wagtail's: the copy's locale and the source's, for "wagtail.copy_for_translation"'s message)
            JuangoCMS.log_action(copy_, log_action; user = user,
                                 data = Dict{String,Any}("page" => merge(page_ref(copy_), Dict{String,Any}("locale" => locale_ref(copy_.locale_id))),
                                                         "source" => page_ref(src), "destination" => to === nothing ? nothing : page_ref(to),
                                                         "keep_live" => copy_.live === true && keep_live,
                                                         "source_locale" => locale_ref(src.locale_id)))
            copy_.live === true && keep_live && JuangoCMS.log_action(copy_, "wagtail.publish"; user = user, revision = rev)
        end
        # (its own view restrictions, unless the destination has some already: privacy.jl)
        copy_page_view_restrictions!(src, copy_, to === nothing ? page_parent(src) : to)
        if recursive
            for child in get_children(get(objects(Page); id = src.id))
                copy_page!(child; to = copy_, recursive = true, keep_live = keep_live, user = user, copy_revisions = copy_revisions,
                           process_child_object = process_child_object, reset_translation_key = reset_translation_key,
                           _uuid_mapping = _uuid_mapping, log_action = log_action)
            end
        end
        send(page_copied, C; instance = copy_, source = src)
        copy_
    end
end

"""
An unsaved copy of a page (of its own type) with its field values but those in `exclude`, then `attrs` set (only on
fields that are copied), and its ParentalManyToManyField values and child objects in memory (Wagtail's `_copy`).
Returns the copy and `copy_all_child_relations`' map of the copied children.
"""
function page_copy_object(@nospecialize(src::Model), exclude, attrs)
    C = typeof(src)
    kw = Dict{Symbol,Any}()
    names = Set{Symbol}()
    for f in all_fields(C)
        (f.primary_key || f.name in exclude || f.kind === :o2o && f.name === parent_accessor(C)) && continue
        push!(names, f.name)
        kw[attname(f)] = Juango.field_data(src, attname(f))
    end
    copy_ = C(; kw...)
    for (k, v) in attrs
        k in names && setproperty!(copy_, k, v)            # (as Wagtail's _copy: only fields that are copied)
    end
    # (its ParentalManyToManyField values and child objects, in memory: saved with the copy, as Wagtail's _copy)
    for f in child_m2m_relations(C)
        f.name in exclude && continue
        vals = collect(Any, getproperty(src, f.name))
        isempty(vals) || setproperty!(copy_, f.name, vals)
    end
    copy_, copy_all_child_relations(src, copy_; exclude = collect(exclude))
end

"A page's many-to-many values (but ParentalManyToManyFields and those in `exclude`) set on its saved copy (Wagtail's `_copy_m2m_relations`)."
function copy_m2m_relations!(@nospecialize(src::Model), @nospecialize(target::Model), exclude)
    for f in modelmeta(typeof(src)).m2m
        (f.name in exclude || is_parental_m2m(f)) && continue
        Juango.set!(getproperty(target, f.name), collect(getproperty(src, f.name)))
    end
    nothing
end


"`next_siblings(page; inclusive = false)`, `prev_siblings(page; inclusive = false)`: its siblings after (before) it, nearest first."
next_siblings(@nospecialize(page); inclusive::Bool = false) =
    order_by(filter(objects(Page), sibling_of_q(page; inclusive) & Q(path__gte = page.path)), "path")
prev_siblings(@nospecialize(page); inclusive::Bool = false) =
    order_by(filter(objects(Page), sibling_of_q(page; inclusive) & Q(path__lte = page.path)), "-path")

# --- querying (Wagtail's PageQuerySet) -------------------------------------------------------------------------------

pages_of(x) = x isa QuerySet ? x : objects(x)

"Q objects of the tree filters, for combining: `filter(Page, child_of_q(home) | page_q(home))`."
descendant_of_q(@nospecialize(other); inclusive::Bool = false) =
    (q = Q(path__startswith = other.path) & Q(depth__gte = other.depth); inclusive ? q : q & ~Q(id = other.id))
child_of_q(@nospecialize(other)) = descendant_of_q(other) & Q(depth = other.depth + 1)
function ancestor_of_q(@nospecialize(other); inclusive::Bool = false)
    paths = String[other.path[1:i*MP_STEPLEN] for i in 1:(length(other.path) ÷ MP_STEPLEN)]
    q = Q(path__in = paths)
    inclusive ? q : q & ~Q(id = other.id)
end
parent_of_q(@nospecialize(other)) = Q(path = mp_parent_path(other.path))
function sibling_of_q(@nospecialize(other); inclusive::Bool = true)
    q = Q(path__startswith = mp_parent_path(other.path)) & Q(depth = other.depth)
    inclusive ? q : q & ~Q(id = other.id)
end
page_q(@nospecialize(other)) = Q(id = other.id)
"Pages of these types or their subtypes (`of_type(qs, BlogPage)` takes `BlogPage` and page types under it)."
type_q(types...) = Q(content_type__in = [get_for_model(M) for M in page_models() if any(T -> is_subpage_model(M, T), types)])
exact_type_q(types...) = Q(content_type__in = [get_for_model(T) for T in types])
live_q() = Q(live = true)
in_menu_q() = Q(show_in_menus = true)

"Tree filters on a queryset of pages (or a page type): `child_of(objects(Page), home)`, `descendant_of(BlogPage, blog)`."
descendant_of(qs, @nospecialize(other); inclusive::Bool = false) = filter(pages_of(qs), descendant_of_q(other; inclusive))
not_descendant_of(qs, @nospecialize(other); inclusive::Bool = false) = exclude(pages_of(qs), descendant_of_q(other; inclusive))
child_of(qs, @nospecialize(other)) = filter(pages_of(qs), child_of_q(other))
not_child_of(qs, @nospecialize(other)) = exclude(pages_of(qs), child_of_q(other))
ancestor_of(qs, @nospecialize(other); inclusive::Bool = false) = filter(pages_of(qs), ancestor_of_q(other; inclusive))
not_ancestor_of(qs, @nospecialize(other); inclusive::Bool = false) = exclude(pages_of(qs), ancestor_of_q(other; inclusive))
parent_of(qs, @nospecialize(other)) = filter(pages_of(qs), parent_of_q(other))
not_parent_of(qs, @nospecialize(other)) = exclude(pages_of(qs), parent_of_q(other))
sibling_of(qs, @nospecialize(other); inclusive::Bool = true) = filter(pages_of(qs), sibling_of_q(other; inclusive))
not_sibling_of(qs, @nospecialize(other); inclusive::Bool = true) = exclude(pages_of(qs), sibling_of_q(other; inclusive))
not_page(qs, @nospecialize(other)) = exclude(pages_of(qs), page_q(other))
of_type(qs, types...) = filter(pages_of(qs), type_q(types...))
not_of_type(qs, types...) = exclude(pages_of(qs), type_q(types...))
exact_type(qs, types...) = filter(pages_of(qs), exact_type_q(types...))
not_exact_type(qs, types...) = exclude(pages_of(qs), exact_type_q(types...))
"`live(qs)`: the published pages (Wagtail's `.live()`); `not_live(qs)` the others."
Juango.live(@nospecialize(qs::QuerySet)) = filter(qs, live_q())
not_live(qs) = exclude(pages_of(qs), live_q())
in_menu(qs) = filter(pages_of(qs), in_menu_q())
not_in_menu(qs) = exclude(pages_of(qs), in_menu_q())
"`in_site(qs, site)`: the pages of a site (its root page and below)."
in_site(qs, site) = descendant_of(qs, root_page_of(site); inclusive = true)

"""
    first_common_ancestor(qs; include_self = false, strict = false)

The deepest page that is an ancestor of every page in `qs` (Wagtail's). Without `include_self` a page of `qs`
isn't its own ancestor; with `strict`, no pages raise instead of giving the root.
"""
function first_common_ancestor(qs; include_self::Bool = false, strict::Bool = false)
    paths = collect(String, values_list(pages_of(qs), :path; flat = true))
    if isempty(paths)
        strict && throw(DoesNotExist(Page, "No common ancestor: the queryset is empty"))
        return get(objects(Page); depth = 1)
    end
    common = reduce(paths) do a, b
        n = 0
        while n < min(length(a), length(b)) && a[n+1] == b[n+1]
            n += 1
        end
        a[1:n]
    end
    common = common[1:(length(common) ÷ MP_STEPLEN)*MP_STEPLEN]
    include_self || !(common in paths) || (common = mp_parent_path(common))
    if isempty(common)
        strict && throw(DoesNotExist(Page, "No common ancestor found!"))
        return get(objects(Page); depth = 1)
    end
    get(objects(Page); path = common)
end

# --- sites (Wagtail's Site) ------------------------------------------------------------------------------------------

@model struct Site
    hostname = CharField(max_length = 255, db_index = true, verbose_name = "hostname")
    port = IntegerField(default = 80, verbose_name = "port",
                        help_text = "Set this to something other than 80 if you need a specific port number to appear in URLs (e.g. development on port 8000). Does not affect request handling (so port forwarding still works).")
    site_name = CharField(max_length = 255, blank = true, default = "", verbose_name = "site name", help_text = "Human-readable name for the site.")
    root_page = ForeignKey(Page; on_delete = :CASCADE, related_name = :sites_rooted_here, verbose_name = "root page")
    is_default_site = BooleanField(default = false, verbose_name = "is default site",
                                   help_text = "If true, this site will handle requests for all other hostnames that do not have a site entry of their own")
    # (by name, else hostname, then hostname, case-insensitively: Wagtail's SiteManager)
    Meta(table = "cms_site", app_label = "cms", unique_together = [(:hostname, :port)],
         ordering = [Juango.Case(Juango.When(; site_name = "", then = Lower(:hostname)); default = Lower(:site_name)), Lower(:hostname)],
         verbose_name = "site")
end
function Base.show(io::IO, s::Site)
    suffix = s.is_default_site ? " [default]" : ""
    print(io, isempty(s.site_name) ? s.hostname * (s.port == 80 ? "" : ":$(s.port)") * suffix : s.site_name * suffix)
end
Juango.natural_key(s::Site) = (s.hostname, s.port)
Juango.get_by_natural_key(::Type{Site}, hostname, port) = get(objects(Site); hostname = hostname, port = port)
Juango.tattr(s::Site, ::Val{:root_url}) = site_root_url(s)

"`site_root_url(site)`: \"http://host\", \"https://host\" for port 443, or \"http://host:port\"."
site_root_url(s::Site) = s.port == 80 ? "http://$(s.hostname)" : s.port == 443 ? "https://$(s.hostname)" : "http://$(s.hostname):$(s.port)"

"`root_page_of(site)`: the site's root page, as its own type."
root_page_of(s::Site) = specific(s.root_page)

"`default_site()`: the site with `is_default_site`, or nothing."
default_site() = first(filter(objects(Site); is_default_site = true))

function site_clean_errors(s::Site)
    errs = Dict{Symbol,Vector{String}}()
    d = try                                     # (two default sites already: MultipleObjectsReturned, as Wagtail's)
        get(objects(Site); is_default_site = true)
    catch e
        e isa DoesNotExist || rethrow()
        nothing
    end
    if s.is_default_site && d !== nothing && d.id != s.id
        errs[:is_default_site] = ["$(d.hostname) is already configured as the default site. You must unset that before you can save this site as default."]
    end
    errs
end
function Juango.clean(s::Site)
    s.hostname = lowercase(s.hostname)
    errs = site_clean_errors(s)
    isempty(errs) || throw(ValidationError(errs))
    nothing
end

"The request's host without validation against ALLOWED_HOSTS (Wagtail's `_get_raw_host`), and its port."
function request_host_port(req::Request)
    host = if get(settings, :USE_X_FORWARDED_HOST, false) && haskey(req.headers, "x-forwarded-host")
        strip(String(first(split(req.headers["x-forwarded-host"], ','))))
    else
        get(req.headers, "host", get(req.meta, :server_name, "localhost"))
    end
    m = match(r"^(\[[^\]]+\]|[^:]+)(?::(\d+))?$", lowercase(host))
    hostname = m === nothing ? lowercase(host) : m.captures[1]
    port = try
        parse(Int, string(get_port(req)))
    catch
        m !== nothing && m.captures[2] !== nothing ? parse(Int, m.captures[2]) : 80
    end
    hostname, port
end

"""
    find_site(req) -> Site or nothing

The site answering this request (Wagtail's `Site.find_for_request`): its hostname and port, else the hostname's
only site, else the default site. Remembered on the request.
"""
function find_site(req)
    req === nothing && return nothing
    get!(req.meta, :cms_site) do
        hostname, port = request_host_port(req)
        site_for_hostname(hostname, port)
    end
end

function site_for_hostname(hostname, port)
    # (Wagtail's get_site_for_hostname: 0 hostname and port, 1 hostname of the default site, 2 the default site,
    # 3 the hostname on another port)
    sites = collect(filter(objects(Site), Q(hostname = hostname) | Q(is_default_site = true)))
    match_of(s) = s.hostname == hostname && s.port == port ? 0 : s.hostname == hostname && s.is_default_site ? 1 :
                  s.is_default_site ? 2 : 3
    sort!(sites; by = match_of)
    isempty(sites) && return nothing
    (length(sites) == 1 || match_of(sites[1]) in (0, 1)) && return sites[1]
    # (the default site, unless the hostname has exactly one site on another port)
    match_of(sites[1]) == 2 && return sites[length(sites) == 2 ? 2 : 1]
    nothing
end

const SITE_ROOT_PATHS_CACHE_KEY = "cms_site_root_paths"
"""
`(site_id, root_path, root_url, language_code)` of every site, the deepest root first (Wagtail's
`Site.get_site_root_paths`); with `WAGTAIL_I18N_ENABLED`, one for each translation of each site's root page. Cached
(and kept in the store of `with_site_root_paths_store`, while it runs).
"""
function site_root_paths()
    store = SITE_ROOT_PATHS_STORE[]
    store === nothing && return load_site_root_paths()
    r = get(store, :cms_site_root_paths, nothing)
    r === nothing || return r
    store[:cms_site_root_paths] = load_site_root_paths()
end
"""
    with_site_root_paths_store(f, store::AbstractDict)

Run `f()` with `site_root_paths` read once and kept in `store` (Wagtail's `cache_object`, whose attribute keeps them):
a page's `instance_cache`, say, so URLs of many pages cost one query even without a cache.
"""
with_site_root_paths_store(f, store::AbstractDict) = Base.ScopedValues.with(f, SITE_ROOT_PATHS_STORE => store)
const SITE_ROOT_PATHS_STORE = Base.ScopedValues.ScopedValue{Any}(nothing)
function load_site_root_paths()
    r = cache_get(SITE_ROOT_PATHS_CACHE_KEY, nothing)
    r === nothing || return r
    rows = Tuple{Int,String,String,String}[]
    sites = collect(select_related(objects(Site), :root_page, :root_page__locale))
    if i18n_enabled()
        byid = Dict(s.id => s for s in sites)
        keys_ = unique([s.root_page.translation_key for s in sites])
        roots = Dict{Any,Vector{Tuple{String,String}}}()
        for (k, up, lc) in values_list(filter(objects(Page); translation_key__in = keys_), :translation_key, :url_path, :locale__language_code)
            push!(get!(roots, string(k), Tuple{String,String}[]), (up, lc))
        end
        for s in sites, (up, lc) in get(roots, string(s.root_page.translation_key), Tuple{String,String}[])
            push!(rows, (s.id, up, site_root_url(s), lc))
        end
    else
        for s in sites
            l = s.root_page.locale
            push!(rows, (s.id, s.root_page.url_path, site_root_url(s), l === nothing ? "" : string(l.language_code)))
        end
    end
    sitemap = Dict(s.id => s for s in sites)
    sort!(rows; lt = (a, b) -> a[2] != b[2] ? a[2] > b[2] :
                    sitemap[a[1]].is_default_site != sitemap[b[1]].is_default_site ? sitemap[a[1]].is_default_site :
                    sitemap[a[1]].hostname < sitemap[b[1]].hostname, alg = MergeSort)
    cache_set(SITE_ROOT_PATHS_CACHE_KEY, rows; timeout = nothing)
    rows
end
clear_site_root_paths_cache!() = (cache_delete(SITE_ROOT_PATHS_CACHE_KEY); nothing)

"`is_site_root(page)`: the root page of a site, or a translation of one (Wagtail's)."
is_site_root(@nospecialize(page)) = page.id !== nothing && exists(filter(objects(Site); root_page__translation_key = page.translation_key))

# --- URLs -----------------------------------------------------------------------------------------------------------

"""
    page_url_parts(page, req = nothing) -> (site_id, root_url, page_path), or nothing

Which site the page belongs to and its path there (Wagtail's `get_url_parts`): nothing if no site's root is it or
above it; `(site_id, nothing, nothing)` without `cms_urls()` in the URLconf.
"""
page_url_parts(@nospecialize(page), req = nothing) = default_page_url_parts(page, req)
"`default_page_url_parts(page, req = nothing)`: `page_url_parts`' default, for a page type's own (Wagtail's `super().get_url_parts(...)`)."
function default_page_url_parts(@nospecialize(page), req = nothing)
    srps = site_root_paths()
    possible = [r for r in srps if startswith(page.url_path, r[2])]
    isempty(possible) && return nothing
    site_id, root_path, root_url, language_code = possible[1]
    if length(unique(r[1] for r in possible)) > 1 && req isa Request
        site = find_site(req)
        if site !== nothing
            for r in possible
                r[1] == site.id && ((site_id, root_path, root_url, language_code) = r; break)
            end
        end
    end
    rest = page.url_path[length(root_path)+1:end]
    use_i18n = i18n_enabled()
    # (with translations: the URL in the page's tree's language, or the active one when it's a variant of that)
    use_i18n && content_variant_or_nothing(Juango.get_language()) == language_code && (language_code = Juango.get_language())
    page_path = try
        use_i18n ? Juango.with_language(() -> reverse_url("cms_serve"; path = rest), language_code) : reverse_url("cms_serve"; path = rest)
    catch e
        e isa NoReverseMatch || rethrow()
        return (site_id, nothing, nothing)
    end
    (get(settings, :CMS_APPEND_SLASH, true) === true || page_path == "/") || (page_path = rstrip(page_path, '/'))
    (site_id, root_url, String(page_path))
end

"`page_full_url(page, req = nothing)`: \"http://example.com/blog/hello/\", or nothing if it isn't routable."
function page_full_url(@nospecialize(page), req = nothing)
    parts = page_url_parts(page, req)
    (parts === nothing || parts[2] === nothing) && return nothing
    parts[2] * parts[3]
end

"""
    page_url(page, req = nothing; current_site = nothing)

The URL to link to the page with (Wagtail's `page.url` / `get_url`): its path on the current site (or when there's
only one site), else the full URL. Nothing if it isn't routable.
"""
function page_url(@nospecialize(page), req = nothing; current_site = nothing)
    page === nothing && return nothing
    current_site === nothing && req isa Request && (current_site = find_site(req))
    parts = page_url_parts(page, req)
    (parts === nothing || parts[2] === nothing && parts[3] === nothing) && return nothing
    site_id, root_url, page_path = parts
    nsites = length(unique(r[1] for r in site_root_paths()))
    (current_site !== nothing && site_id == current_site.id) || nsites == 1 ? page_path : root_url * page_path
end

"`relative_url(page, current_site, req = nothing)`: the page's path if it's on `current_site`, else its full URL (Wagtail's)."
relative_url(@nospecialize(page), current_site, req = nothing) = page_url(page, req; current_site = current_site)

"`page_site(page)`: the site the page belongs to, or nothing."
page_site(@nospecialize(page)) = (parts = page_url_parts(page); parts === nothing ? nothing : get(objects(Site); id = parts[1]))

# --- routing and serving -------------------------------------------------------------------------------------------

"""
What `route` finds: the page to serve and the arguments its `serve` gets (Wagtail's RouteResult). A page type's
`route` may return one with arguments for its own `serve(page, req, args...; kwargs...)`.
"""
struct RouteResult
    page::Any
    args::Vector{Any}
    kwargs::Dict{Symbol,Any}
end
RouteResult(page; args = Any[], kwargs = Dict{Symbol,Any}()) = RouteResult(page, collect(Any, args), Dict{Symbol,Any}(kwargs))

"""
    route(page, req, path_components) -> RouteResult

Find the page for the rest of the URL (Wagtail's `Page.route`): the child with the first component as its slug
routes the rest; no components left means this page, if it's live. Raise `Http404` otherwise. Override it for a
page type to answer URLs below its pages (`JuangoCMS.route(p::EventIndex, req, parts) = ...`); a routable page type's
routes (`routable_routes`, routable_page/models.jl) answer them first.
"""
route(@nospecialize(page), req, path_components) =
    is_routable_page(page) ? routable_route(page, req, path_components) : default_route(page, req, path_components)
"`default_route(page, req, path_components)`: `route`'s default, for a page type's own `route` to fall back on (Wagtail's `super().route(...)`)."
function default_route(@nospecialize(page), req, path_components)
    if !isempty(path_components)
        child = first(filter(objects(Page), child_of_q(page) & Q(slug = path_components[1])))
        child === nothing && throw(Http404("no page here"))
        return route(specific(child), req, path_components[2:end])
    end
    page.live === true || throw(Http404("this page isn't live"))
    RouteResult(page)
end

"`default_context(page, req)`: what `get_context` gives by default: page, self and request (and `Meta(context_object_name)`)."
function default_context(@nospecialize(page), req)
    ctx = Dict{String,Any}("page" => page, "self" => page, "request" => req)
    n = page_option(typeof(page), :context_object_name, nothing)
    n === nothing || (ctx[string(n)] = page)
    ctx
end

"""
    get_context(page, req, args...; kwargs...) -> Dict

The template context `serve` renders the page with (Wagtail's `get_context`). Override it for a page type, starting
from `default_context(page, req)`.
"""
get_context(@nospecialize(page), req, args...; kwargs...) = default_context(page, req)

"`allowed_http_methods(T)`: `Meta(allowed_http_methods = [...])`, all of them by default (Wagtail's)."
allowed_http_methods(@nospecialize(T)) =
    String[uppercase(string(m)) for m in page_option(T, :allowed_http_methods, ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"])]

"""
    serve(page, req, args...; kwargs...) -> response

Respond with the page (Wagtail's `serve`): its template (`page_template`) rendered with `get_context`. Override it
for a page type that answers forms or other requests itself. A routable page's route (a `SubpageMatch`, the first
argument) calls the route's handler (`serve_subpage`). A page type's own `serve` can fall back on `default_serve`
(Wagtail's `super().serve(request)`), for example to answer one of its `response_media_types` itself.
"""
serve(@nospecialize(page), req, args...; kwargs...) = default_serve(page, req, args...; kwargs...)
"`serve`'s default, for a page type's own `serve` to fall back on."
function default_serve(@nospecialize(page), req, args...; kwargs...)
    !isempty(args) && args[1] isa SubpageMatch && return serve_subpage(page, req, args[1])
    TemplateResponse(req, page_template(page, req), get_context(page, req, args...; kwargs...))
end

"""
    route_for_request(req, path) -> RouteResult or nothing

The route of a URL path on the request's site (Wagtail's `Page.route_for_request`): the site's root page routes
the path's components. Nothing without a site, or when `route` raises `Http404`. Remembered on the request.
"""
function route_for_request(req::Request, path)
    get!(req.meta, :cms_route) do
        site = find_site(req)
        site === nothing && return nothing
        parts = String[c for c in split(String(path), '/') if !isempty(c)]
        try
            # (the root page's translation in the active language: localized, i18n.jl)
            as_route_result(route(specific(localized(site.root_page)), req, parts))
        catch e
            e isa Http404 || rethrow()
            nothing
        end
    end
end
"`find_page_for_request(req, path)`: the page a URL path routes to on the request's site, or nothing."
find_page_for_request(req::Request, path) = (r = route_for_request(req, path); r isa RouteResult ? r.page : nothing)

# (a page type's route may return a RouteResult, a page, (page, args, kwargs), or a response to send as it is)
as_route_result(r::RouteResult) = r
as_route_result(r::Tuple) = RouteResult(r[1], collect(Any, get(r, 2, ())), Dict{Symbol,Any}(get(r, 3, Dict{Symbol,Any}())))
as_route_result(r) = r isa Model ? RouteResult(r) : r

"""
    response_media_types(page or T) -> Vector{String}

The media types a page type can respond with (Wagtail's `response_media_types`): `Meta(response_media_types = [...])`,
`["text/html"]` by default. The first is the default; `get_response_media_type` picks one for a request.
"""
response_media_types(@nospecialize(T::Type)) = String[string(m) for m in page_option(T, :response_media_types, ["text/html"])]
response_media_types(@nospecialize(page::Model)) = response_media_types(typeof(page))

"""
    get_response_media_type(page, req) -> String

The item of the page's `response_media_types` that best matches the request's `Accept` header (Wagtail's): the first
one when the client has no preference between them (`*/*`, `text/*`, a browser's header, no header) or accepts none.
"""
function get_response_media_type(@nospecialize(page), req)
    types = response_media_types(page)
    length(types) == 1 && return types[1]
    something(req isa Request ? Juango.get_preferred_type(req, types) : nothing, types[1])
end

"""
    get_vary_headers(page, req) -> Vector{String}

The request headers the page's responses depend on, added to their `Vary` header by `serve_view` (Wagtail's):
`X-Requested-With` for a type with an `ajax_template`, `Accept` for one with more than one of `response_media_types`.
Override it for a page type that varies on others: `[default_vary_headers(p, req); "Cookie"]`.
"""
get_vary_headers(@nospecialize(page), req) = default_vary_headers(page, req)
"`get_vary_headers`'s default, for a page type's own method to start from (Wagtail's `super().get_vary_headers(request)`)."
function default_vary_headers(@nospecialize(page), req)
    headers = String[]
    page_option(typeof(page), :ajax_template, nothing) === nothing || push!(headers, "X-Requested-With")
    length(response_media_types(page)) > 1 && push!(headers, "Accept")
    headers
end

"""
`response_media_types_check_errors(T)`: Wagtail's check of a page type's `response_media_types` (wagtailcore.E008): a
non-empty list of media types without wildcards.
"""
function response_media_types_check_errors(@nospecialize(T))
    out = Juango.CheckMessage[]
    mts = page_option(T, :response_media_types, ["text/html"])
    ok = (mts isa AbstractVector || mts isa Tuple) && !isempty(mts) &&
         all(m -> m isa AbstractString && occursin('/', m) && !occursin('*', m), mts)
    ok || push!(out, Juango.CheckMessage(:error, "Invalid response_media_types setting for $(modelmeta(T).app).$(nameof(T))";
                                         hint = "response_media_types must be a non-empty list of media types without wildcards, such as [\"text/html\", \"text/markdown\"].",
                                         id = "wagtailcore.E008"))
    out
end
register_response_media_types_check!() =
    Juango.register_check!(() -> reduce(vcat, (response_media_types_check_errors(T) for T in page_models() if Juango.in_checked_apps(T)); init = Juango.CheckMessage[]);
                           tags = [:models])

"The serve chain's last link (Wagtail's `serve_chain`): the page's own `serve`."
serve_chain(@nospecialize(page), req, args, kwargs) = serve(page, req, args...; kwargs...)

"""
    serve_view(req, path)

The view of `cms_urls()` (Wagtail's `wagtail.views.serve`): the page the path routes to on the request's site; the
`before_serve_page` hooks (`(page, req, args, kwargs) -> response or nothing`: the first response is sent as it is);
then the page's `serve`, wrapped by the `on_serve_page` hooks (`next -> (page, req, args, kwargs) -> response`, the
first registered outermost; view restrictions are checked by one), and the page's `get_vary_headers` added to the
response's `Vary`. A page type's `Meta(allowed_http_methods = [...])` answers other methods with 405, and OPTIONS
with the list.
"""
serve_view(req::Request; path = "") = serve_view(req, path)
function serve_view(req::Request, path)
    result = route_for_request(req, path)
    result === nothing && throw(Http404("no page here"))
    result isa RouteResult || return result
    page = result.page
    methods_ = allowed_http_methods(typeof(page))
    req.method in methods_ || return HttpResponseNotAllowed(methods_)
    req.method == "OPTIONS" && return HttpResponse(""; headers = ["Allow" => join(methods_, ", ")])
    chain = serve_chain
    for f in reverse(get_hooks("on_serve_page"))
        chain = f(chain)
    end
    r = run_hook("before_serve_page", page, req, result.args, result.kwargs)
    r === nothing || return r
    resp = Juango.to_response(chain(page, req, result.args, result.kwargs))
    # (here rather than in serve, so that an overridden serve or an on_serve_page hook's response varies too)
    vary = get_vary_headers(page, req)
    isempty(vary) || Juango.patch_vary_headers!(resp, vary)
    resp
end

"""
    cms_urls() -> patterns

The URL patterns that serve pages, for the end of a URLconf (Wagtail's `wagtail_urls`):
`urlpatterns = [path("admin/", ...), cms_urls()...]`.
"""
cms_urls() = Any[Juango.path("_util/authenticate_with_password/<int:page_view_restriction_id>/<int:page_id>/",
                             Juango.sensitive_post_parameters(authenticate_with_password_view); name = "cms_authenticate_with_password"),   # (privacy.jl)
                 Juango.path("_util/login/", Juango.sensitive_post_parameters(frontend_login_view); name = "cms_login"),
                 re_path(raw"^(?P<path>(?:[\w\-]+/)*)$", serve_view; name = "cms_serve")]

# --- page attributes in templates and in Julia (page.url, page.specific, ...) -----------------------------------

Juango.tattr(::Type{Page}, page, ::Val{:specific}) = specific(page)
Juango.tattr(::Type{Page}, page, ::Val{:specific_class}) = specific_class(page)
Juango.tattr(::Type{Page}, page, ::Val{:url}) = page_url(page)
Juango.tattr(::Type{Page}, page, ::Val{:full_url}) = page_full_url(page)
Juango.tattr(::Type{Page}, page, ::Val{:status_string}) = status_string(page)
Juango.tattr(::Type{Page}, page, ::Val{:page_type_display_name}) = page_type_display_name(page)
Juango.tattr(::Type{Page}, page, ::Val{:approved_schedule}) = approved_schedule(page)
Juango.tattr(::Type{Page}, page, ::Val{:revisions}) = page_revisions(page)
Juango.tattr(::Type{Page}, page, ::Val{:is_site_root}) = is_site_root(page)
Juango.tattr(::Type{Page}, page, ::Val{:cache_key}) = page_cache_key(page)

"""
    get_cache_key_components(page) -> Vector

What a page's `page_cache_key` is made of (Wagtail's `get_cache_key_components`): its id, URL path and when it was last
published. Any change to a page should change one of them; a page type's own method may add others.
"""
get_cache_key_components(@nospecialize(page)) =
    Any[page.id, page.url_path, page.last_published_at === nothing ? nothing : Dates.format(page.last_published_at, dateformat"yyyy-mm-ddTHH:MM:SS.sss")]

"""
    page_cache_key(page) -> String

A key that identifies the page in its present state (Wagtail's `Page.cache_key`, also `page.cache_key` in templates):
the MD5 of its `get_cache_key_components`, so it changes when the page does. `{% wagtailpagecache %}` varies on it.
"""
page_cache_key(@nospecialize(page)) =
    Juango.md5_hex(Vector{UInt8}(codeunits(join((c === nothing ? "None" : string(c) for c in get_cache_key_components(page)), ""))))
