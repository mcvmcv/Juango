# --- comments on pages (Wagtail's Comment, CommentReply and PageSubscription, wagtail/models/pages.py) -------------
#
#     c = create(Comment; page = page, user = u, text = "Check this", contentpath = "title")   # on a field
#     create(Comment; page = page, user = u, text = "Too dear", contentpath = "body.<block id>.price")   # a block's
#     create(CommentReply; comment = c, user = other, text = "Done")
#     create(PageSubscription; page = page, user = u, comment_notifications = true)
#
# A comment is a child object of its page (a ParentalKey, `page.wagtail_admin_comments`), so the editor's form edits the
# page's comments with its fields, and a revision records them (under "wagtail_admin_comments", with their replies). The
# database's comments are the current ones: a revision's aren't restored when it's loaded or published, and copies,
# aliases and translations don't take them. The editor (admin/comments.jl) logs what's done to them and emails the
# page's subscribers and the threads' authors.

"The name of a page's comments relation (Wagtail's COMMENTS_RELATION_NAME)."
const COMMENTS_RELATION_NAME = :wagtail_admin_comments

"""
A comment on a page's field, or on a field of a StreamField's block (Wagtail's Comment): `contentpath` is the field
(`"title"`) or the path to the block (`"body.<block id>.price"`), `position` where in the field (the editor's to
read), `revision_created` the revision it was made with. `resolved_at` and `resolved_by` are set when it's resolved.
"""
@model struct Comment
    page = ParentalKey(Page; on_delete = :CASCADE, related_name = COMMENTS_RELATION_NAME)
    user = ForeignKey(:__user_model__; on_delete = :CASCADE, related_name = COMMENTS_RELATION_NAME)
    text = TextField()
    contentpath = TextField()
    position = TextField(blank = true, default = "")
    created_at = DateTimeField(auto_now_add = true)
    updated_at = DateTimeField(auto_now = true)
    revision_created = ForeignKey(Revision; on_delete = :CASCADE, related_name = :created_comments, null = true, blank = true)
    resolved_at = DateTimeField(null = true, blank = true)
    resolved_by = ForeignKey(:__user_model__; on_delete = :SET_NULL, related_name = :comments_resolved, null = true, blank = true)
    Meta(table = "cms_comment", app_label = "cms", verbose_name = "comment", verbose_name_plural = "comments")
end
Base.show(io::IO, c::Comment) =
    print(io, "Comment on Page '", c.page_id === nothing ? "" : c.page, "', left by ", c.user_id === nothing ? "" : c.user, ": '", c.text, "'")

"A reply to a comment (Wagtail's CommentReply), a child object of the comment (`comment.replies`)."
@model struct CommentReply
    comment = ParentalKey(Comment; on_delete = :CASCADE, related_name = :replies)
    user = ForeignKey(:__user_model__; on_delete = :CASCADE, related_name = :comment_replies)
    text = TextField()
    created_at = DateTimeField(auto_now_add = true)
    updated_at = DateTimeField(auto_now = true)
    Meta(table = "cms_commentreply", app_label = "cms", verbose_name = "comment reply", verbose_name_plural = "comment replies")
end
Base.show(io::IO, r::CommentReply) = print(io, "CommentReply left by '", r.user_id === nothing ? "" : r.user, "': '", r.text, "'")

"Whether a user is emailed about the comments on a page (Wagtail's PageSubscription): one row for each page and user."
@model struct PageSubscription
    user = ForeignKey(:__user_model__; on_delete = :CASCADE, related_name = :page_subscriptions)
    page = ForeignKey(Page; on_delete = :CASCADE, related_name = :subscribers)
    comment_notifications = BooleanField()
    Meta(table = "cms_pagesubscription", app_label = "cms", unique_together = [(:page, :user)])
end

# --- the log (Wagtail's Comment._log and CommentReply._log) ------------------------------------------------------------

comment_log_data(c::Comment) = Dict{String,Any}("id" => c.pk, "contentpath" => c.contentpath, "text" => c.text)

"""
    log_comment!(comment_or_reply, action; user = nothing, revision = nothing)

Log what was done to a comment (`"create"`, `"edit"`, `"resolve"`, `"delete"`) or a reply (`"create"`, `"edit"`,
`"delete"`) against its page: Wagtail's `log_create`, `log_edit`, ... (`wagtail.comments.create`,
`wagtail.comments.create_reply`, ...), with the comment (and the reply) in the entry's data.
"""
log_comment!(c::Comment, action::AbstractString; user = nothing, revision = nothing) =
    log_action(c.page, "wagtail.comments." * action; user = user, revision = revision, data = Dict{String,Any}("comment" => comment_log_data(c)))
function log_comment!(r::CommentReply, action::AbstractString; user = nothing, revision = nothing)
    c = r.comment
    log_action(c.page, "wagtail.comments." * action * "_reply"; user = user, revision = revision,
               data = Dict{String,Any}("comment" => comment_log_data(c), "reply" => Dict{String,Any}("id" => r.pk, "text" => r.text)))
end

# --- content paths -------------------------------------------------------------------------------------------------------

"""
    get_block_by_content_path(block, value, path_elements) -> BoundBlock or nothing

The block at a content path below a block's value (Wagtail's `get_block_by_content_path`): a stream's and a list's
children by id, a StructBlock's by name; an empty path is the block itself. Nothing when there's no such block.
"""
function get_block_by_content_path(b::Block, @nospecialize(value), path::AbstractVector)
    isempty(path) && return BoundBlock(b, value)
    id, rest = string(path[1]), path[2:end]
    if b isa StreamBlock
        value isa AbstractVector || return nothing
        for c in value
            c isa StreamChild && c.id == id && return get_block_by_content_path(c.block, c.value, rest)
        end
        return nothing
    elseif b isa StructBlock
        c = child_block(b, id)
        c === nothing && return nothing
        v = value isa AbstractDict ? get(value, id, get_default(c)) : get_default(c)
        return get_block_by_content_path(c, v, rest)
    elseif b isa ListBlock
        value isa ListValue || return nothing
        for c in value.children
            c.id == id && return get_block_by_content_path(c.block, c.value, rest)
        end
        return nothing
    end
    nothing
end

"""
    has_valid_contentpath(comment, page) -> Bool

Whether the comment's `contentpath` is a field of the page, or a block of one of its StreamFields (Wagtail's
`Comment.has_valid_contentpath`): the editor only shows those.
"""
Base.@nospecializeinfer function has_valid_contentpath(c::Comment, @nospecialize(page))
    parts = split(c.contentpath, '.')
    name = Symbol(parts[1])
    T = typeof(page)
    f = Juango.findfield(modelmeta(T), name)
    if f === nothing
        known = any(r -> r.name === name, child_relations(T)) || any(g -> g.name === name, modelmeta(Juango.concrete_model(T)).m2m)
        return known && length(parts) == 1
    end
    length(parts) == 1 && return true
    f.kind === :streamfield || return false
    get_block_by_content_path(stream_block(T, name), getproperty(page, name), parts[2:end]) !== nothing
end

# --- revisions ----------------------------------------------------------------------------------------------------------

# Saving a revision (save_revision!): the page's new comments held in memory get their keys first, so the revision
# records them; once it's made, they're its `revision_created`, and the comments in memory are written (Wagtail's).
function save_new_comments!(@nospecialize(page::Model))
    mgr = getproperty(page, COMMENTS_RELATION_NAME)::DeferringRelatedManager
    is_deferring(mgr) || return Comment[]
    new = Comment[c for c in mgr if c.pk === nothing]
    for c in new
        c.page_id = page.id
        save!(c)
    end
    new
end
function commit_revision_comments!(@nospecialize(page::Model), new::Vector{Comment}, rev)
    foreach(c -> c.revision_created = rev, new)
    mgr = getproperty(page, COMMENTS_RELATION_NAME)::DeferringRelatedManager
    is_deferring(mgr) ? commit!(mgr) : foreach(c -> save!(c; update_fields = [:revision_created]), new)
    nothing
end

"""
    delete!(rev::Revision)

Delete a revision (Wagtail's `Revision.delete`): the comments made with it move to the next revision, as they may still
apply; with no next revision they're deleted with it.
"""
function Base.delete!(r::Revision; db = nothing)
    if r.pk !== nothing
        nxt = next_revision(r)
        nxt === nothing || update!(filter(objects(Comment); revision_created_id = r.pk); revision_created_id = nxt.pk)
    end
    invoke(Base.delete!, Tuple{Model}, r; db = db)
end

"`comments_enabled()`: `WAGTAILADMIN_COMMENTS_ENABLED` (true): page types' default settings panels have a CommentPanel."
comments_enabled() = get(settings, :WAGTAILADMIN_COMMENTS_ENABLED, true) !== false
