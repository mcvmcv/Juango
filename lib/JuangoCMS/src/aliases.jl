# --- page aliases (Wagtail's Page.create_alias, update_aliases and its CreatePageAliasAction, ConvertAliasPageAction) -
#
#     alias = create_alias!(page; parent = other_section, update_slug = "same-page-elsewhere")
#     alias.alias_of_id == page.id            # it has no revisions, and isn't edited itself
#     publish!(save_revision!(page))          # the aliases (and theirs) take the page's new content and go live
#     unpublish!(page)                        # and they're unpublished with it
#     convert_alias!(alias; user = editor)    # an ordinary page again, with a first revision
#
# An alias is a copy of a page that follows it: `publish!` calls `update_aliases!`, which writes the page's content and
# child objects to each alias (keeping the alias's own slug and place in the tree). An alias's view restrictions are
# its original's (`get_view_restrictions`). Deleting the original leaves its aliases as ordinary pages (`alias_of` is
# set to null), as Wagtail's.

"The fields an alias doesn't take from its page (Wagtail's list in CreatePageAliasAction and update_aliases)."
const ALIAS_EXCLUDE_FIELDS = [:id, :path, :depth, :numchild, :url_path, :wagtail_admin_comments]

"""
    create_alias!(page; recursive = false, parent = nothing, update_slug = nothing, update_locale = nothing, user = nothing,
                  reset_translation_key = true, skip_permission_checks = false) -> alias

An alias of the page, of its own type (Wagtail's `create_alias`): a copy beside it (or under `parent`) with `alias_of`
set, the page's title as its draft title, no revisions, live when the page is, its child objects and many-to-many
values. `update_slug` gives it another slug; `user` becomes its owner; `recursive` makes aliases of the subtree too.
The page's own view restrictions are copied, unless the destination has some already. With a `user`, they must be
allowed to copy the page there and publish under the destination (else `PermissionDenied`). `update_locale` puts the
alias (and its translatable child objects) in another locale; it gets a new `translation_key` unless
`reset_translation_key = false` (an alias that is a translation: `copy_for_translation(page, locale; alias = true)`).
"""
function create_alias!(@nospecialize(page::Model); recursive::Bool = false, parent = nothing, update_slug = nothing, user = nothing,
                       skip_permission_checks::Bool = false, update_locale = nothing, reset_translation_key::Bool = true)
    page.id === nothing && throw(ArgumentError("create_alias! called on an unsaved page"))
    dest = parent === nothing ? page_parent(page) : parent
    recursive && dest !== nothing && (dest.id == page.id || is_descendant_of(dest, page)) &&
        throw(ArgumentError("You cannot copy a tree branch recursively into itself"))
    if user !== nothing && !skip_permission_checks && dest !== nothing
        can_copy_to(page_permissions(page, user), dest; recursive = recursive) ||
            throw(Juango.PermissionDenied("You do not have permission to create an alias of this page."))
        can_publish_subpage(page_permissions(dest, user)) ||
            throw(Juango.PermissionDenied("You do not have permission to publish a page at the destination."))
    end
    atomic() do
        create_alias_of!(page, recursive, parent, update_slug, user, update_locale, reset_translation_key)
    end
end

function create_alias_of!(@nospecialize(page::Model), recursive::Bool, parent, update_slug, user, update_locale = nothing,
                          reset_translation_key::Bool = true)
    src = specific(page)
    excl = Set{Symbol}(vcat(ALIAS_EXCLUDE_FIELDS, [:latest_revision]))         # (aliases have no revisions)
    attrs = Dict{Symbol,Any}(:alias_of => get(objects(Page); id = src.id),
                             :draft_title => src.title,                       # (no drafts: the draft title is the title)
                             :has_unpublished_changes => src.live !== true)
    update_slug === nothing || (attrs[:slug] = update_slug)
    user === nothing || (attrs[:owner] = user)
    update_locale === nothing || (attrs[:locale] = update_locale)                    # (translations: i18n.jl)
    reset_translation_key && (attrs[:translation_key] = uuid4())
    alias, child_map = page_copy_object(src, excl, attrs)
    for (_, children) in child_map, c in (children isa AbstractVector ? children : Any[children])
        is_translatable(c) || continue
        update_locale === nothing || (c.locale = update_locale)
        reset_translation_key && (c.translation_key = uuid4())
    end
    alias = parent === nothing ? Juango.add_sibling!(get(objects(Page); id = src.id), "last-sibling", alias) : add_child!(parent, alias)
    copy_m2m_relations!(src, alias, excl)
    log_action(alias, "wagtail.create_alias"; user = user,                     # (audit_log.jl)
               data = Dict{String,Any}("page" => page_ref(alias), "source" => page_ref(src),
                                       "destination" => parent === nothing ? nothing : page_ref(parent)))
    if recursive
        for child in specific(order_by(get_children(get(objects(Page); id = src.id)), "path"))
            create_alias_of!(child, true, alias, nothing, user, update_locale, reset_translation_key)
        end
    end
    copy_page_view_restrictions!(src, alias, parent === nothing ? page_parent(src) : parent)
    alias
end

"""
    update_aliases!(page; revision = nothing, content = nothing)

Publish the page's aliases with its content (Wagtail's `update_aliases`; `publish!` calls it): each takes the
page's field values (`content`, its `page_content` by default), child objects and many-to-many values, but keeps
its own slug and place, is live, and has the page's `last_published_at`. `page_published` is sent for it with
`alias = true`, and its own aliases are updated in turn.
"""
function update_aliases!(@nospecialize(page::Model); revision = nothing, content = nothing, _updated_ids = Set{Int}())
    src = specific(page)
    content === nothing && (content = page_content(src))
    excl = collect(ALIAS_EXCLUDE_FIELDS)
    push!(_updated_ids, src.id)               # (an alias loop can't be made in the editor, but would end here)
    for alias in exclude_ids(filter(objects(typeof(src)); alias_of_id = src.id), _updated_ids)
        updated = with_content_json(alias, content)
        updated.live = true                   # (an alias in draft is published)
        updated.has_unpublished_changes = false
        child_map = copy_all_child_relations(src, updated; exclude = excl)
        # (translatable children take the alias's locale, and new keys unless it's a translation of the page: Wagtail's)
        is_translation = alias.translation_key == src.translation_key
        for (_, children) in child_map, c in (children isa AbstractVector ? children : Any[children])
            is_translatable(c) || continue
            c.locale_id = updated.locale_id
            is_translation || (c.translation_key = uuid4())
        end
        updated.slug = alias.slug             # (an alias may have its own slug, so it can be its original's sibling)
        set_url_path!(updated, page_parent(alias))
        # (no revisions: what saving one would set)
        updated.draft_title = updated.title
        updated.latest_revision_created_at = src.latest_revision_created_at
        updated.last_published_at = src.last_published_at
        save_page!(updated; clean = false)
        copy_m2m_relations!(src, updated, excl)
        send(page_published, typeof(updated); instance = updated, revision = revision, alias = true)
        update_aliases!(updated; revision = revision, content = content, _updated_ids = _updated_ids)
    end
    nothing
end
exclude_ids(qs, ids) = isempty(ids) ? qs : exclude(qs; id__in = collect(ids))

"""
    convert_alias!(page; user = nothing, skip_permission_checks = false) -> page

Make an alias an ordinary page (Wagtail's `ConvertAliasPageAction`): `alias_of` is cleared and its first revision
saved (its live revision too, when it's live). With a `user`, they must be allowed to edit it.
"""
function convert_alias!(@nospecialize(page::Model); user = nothing, skip_permission_checks::Bool = false)
    p = specific(page)
    p.alias_of_id === nothing && throw(ArgumentError("Page must be an alias to be converted."))
    user !== nothing && !skip_permission_checks && !can_edit(page_permissions(p, user)) &&
        throw(Juango.PermissionDenied("You do not have permission to edit this page."))
    atomic() do
        p.alias_of = nothing
        save_page!(p; clean = false, update_fields = [:alias_of])
        rev = save_revision!(p; user = user, changed = false, clean = false)
        if p.live === true
            p.live_revision = rev
            save_page!(p; clean = false, update_fields = [:live_revision])
        end
        log_action(p, "wagtail.convert_alias"; revision = rev, user = user, data = Dict{String,Any}("page" => page_ref(p)))   # (audit_log.jl)
        p
    end
end
