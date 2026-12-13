# Comments in the page editor (Wagtail's CommentPanel, wagtail/admin/forms/comments.py and the edit view's commenting):
# a page type whose panels have a `CommentPanel` (the default settings panels do, unless WAGTAILADMIN_COMMENTS_ENABLED is
# false) gets the page's comments in its form as a formset named "comments" (`comments-TOTAL_FORMS`, `comments-0-text`,
# `comments-0-contentpath`, `comments-0-position`, `comments-0-resolved`, `comments-0-DELETE`, and each comment's replies,
# `comments-0-replies-0-text`), and a `comment_notifications` box (the user's PageSubscription). Anyone who may edit the
# page may add comments and replies, and resolve a comment or move it within its field; only its author may change its
# text or delete it. A form posted without the comments' management form leaves them as they are.
#
# The edit view logs what changed (`wagtail.comments.create`, `.edit`, `.resolve`, `.delete`, `.create_reply`,
# `.edit_reply`, `.delete_reply`, with the new revision) and emails the page's subscribers and the authors of the threads
# that got replies or were resolved (cms/notifications/updated_comments*.txt). The editor shows the comments in a panel
# of the form, with buttons to add, reply, resolve and delete; `#comments-data` is Wagtail's JSON of them.

"""
    CommentPanel()

The page's comments in its editor form (Wagtail's CommentPanel): the comments formset and the `comment_notifications`
box. The default `settings_panels` have one when `WAGTAILADMIN_COMMENTS_ENABLED` (true); a page type with settings panels
of its own adds `CommentPanel()` to them to have comments.
"""
struct CommentPanel <: Panel end
render_panel(::CommentPanel, form; instance = nothing) = ""          # (the form's comments panel shows them: render_comments_panel)

"Whether a panel has a CommentPanel (Wagtail's `\"comments\" in form.formsets` of its form class)."
has_comment_panel(::CommentPanel) = true
has_comment_panel(p::PanelGroup) = any(has_comment_panel, p.children)
has_comment_panel(::Panel) = false
has_comment_panel(ps::AbstractVector) = any(has_comment_panel, ps)

"`show_comments_toggle(form)`: the page form has the comments (and the `comment_notifications` box), as Wagtail's."
show_comments_toggle(form) = any(f -> f.name === :comment_notifications, plain_form(form).fields)

comment_notifications_fields() = Pair{Symbol,Any}[:comment_notifications => Juango.BooleanField(required = false, label = gettext("Comment notifications"))]

"The `comment_notifications` box's initial value: the user's subscription (a new page's: on, as Wagtail's create view)."
function comment_notifications_initial(@nospecialize(page), user)
    (page === nothing || page.id === nothing) && return true
    user === nothing && return false
    sub = first(filter(objects(PageSubscription); page_id = page.id, user_id = user.pk))
    sub === nothing ? false : sub.comment_notifications === true
end

# --- the comment and reply forms (Wagtail's CommentForm and CommentReplyForm) ------------------------------------------

"A comment form's checks for its user (Wagtail's CommentForm.clean and save): a new comment is the user's; another's may be
resolved and moved, not changed or deleted. Resolving sets `resolved_at` and `resolved_by`."
struct CommentFormClean
    user::Any
end
user_key(u) = u === nothing ? nothing : u.pk
function (c::CommentFormClean)(form)
    inst = form.instance
    cd = form.cleaned_data
    if inst.pk === nothing
        c.user === nothing || (inst.user = c.user)
    elseif inst.user_id != user_key(c.user)
        changed = [n for n in Juango.changed_fields(form) if !(n in (:resolved, :position, :contentpath))]
        cp = get(cd, :contentpath, nothing)
        moved = cp isa AbstractString && split(cp, '.')[1] != split(something(inst.contentpath, ""), '.')[1]
        if !isempty(changed) || moved || get(cd, :DELETE, false) === true
            Juango.add_error!(form, nothing, gettext("You cannot edit another user's comment."))
        end
    end
    if get(cd, :resolved, false) === true
        if inst.resolved_at === nothing
            inst.resolved_at = timezone_now()
            inst.resolved_by = c.user
        end
    else
        inst.resolved_by = nothing
        inst.resolved_at = nothing
    end
    nothing
end
"A reply form's checks for its user (Wagtail's CommentReplyForm.clean): a new reply is the user's; another's can't be changed or deleted."
struct CommentReplyFormClean
    user::Any
end
function (c::CommentReplyFormClean)(form)
    inst = form.instance
    if inst.pk === nothing
        c.user === nothing || (inst.user = c.user)
    elseif inst.user_id != user_key(c.user) && (!isempty(Juango.changed_fields(form)) || get(form.cleaned_data, :DELETE, false) === true)
        Juango.add_error!(form, nothing, gettext("You cannot edit another user's comment."))
    end
    nothing
end
"The user a comment or reply form (a row of the comments formset) checks for (Wagtail's `form.for_user`)."
comment_form_user(row::ClusterForm) = (cl = row.form.clean; cl isa Union{CommentFormClean,CommentReplyFormClean} ? cl.user : nothing)

"""
    comment_formset(user) -> ChildFormSetClass

The comments formset's class for a user (Wagtail's CommentFormSet with CommentForm rows): each row a comment's `text`,
`contentpath`, `position` and `resolved`, with a formset of its replies' `text`; no extra rows (the editor adds them).
"""
comment_formset(user) =
    childformset_factory(Page, Comment; fk_name = :page, fields = [:text, :contentpath, :position], extra = 0,
                         extra_fields = Pair{Symbol,Any}[:resolved => Juango.BooleanField(required = false)], clean = CommentFormClean(user),
                         formsets = Dict(:replies => Dict(:fields => [:text], :extra => 0, :clean => CommentReplyFormClean(user))))

"Whether posted data has the comments' management form (Wagtail drops the formset when it's invalid)."
function comment_management_valid(data)
    for k in ("comments-TOTAL_FORMS", "comments-INITIAL_FORMS")
        v = get(data, k, nothing)
        v isa AbstractVector && (v = isempty(v) ? nothing : first(v))
        (v !== nothing && tryparse(Int, strip(string(v))) !== nothing) || return false
    end
    true
end

"""
    add_comment_formset!(form, data, files, user) -> form

Add the comments formset to a page's ClusterForm (Wagtail's CommentPanel form options): the page's comments whose content
path is valid (Wagtail's CommentFormSet), each row's `resolved` from its comment. Posted data without the comments'
management form gets none (Wagtail's `is_valid`).
"""
function add_comment_formset!(cf::ClusterForm, data, files, user)
    page = cf.instance
    data !== nothing && !comment_management_valid(data) && return cf
    qs = Any[c for c in getproperty(page, COMMENTS_RELATION_NAME) if has_valid_contentpath(c, page)]
    sort!(qs; by = c -> c.pk === nothing ? typemax(Int) : c.pk)
    cfs = comment_formset(user)(data; instance = page, queryset = qs, prefix = "comments", files = files)
    for row in cfs.forms
        row.form.initial[:resolved] = row.instance.resolved_at !== nothing
    end
    cf.formsets["comments"] = cfs
    cf
end
comments_formset(form) = form isa ClusterForm ? get(form.formsets, "comments", nothing) : nothing

# --- the comments' JSON (Wagtail's serialize_comments) ---------------------------------------------------------------

function comment_object_data(@nospecialize(o))
    d = Dict{String,Any}(string(k) => v for (k, v) in serializable_fields(o))
    d["user"] = o.user_id === nothing ? nothing : string(o.user_id)
    d
end
row_deleted(cfs::ChildFormSet, row::ClusterForm) = cfs.formset.data !== nothing && cfs.formset.can_delete && Juango.marked_delete(cfs.formset, row.form)

"""
    serialize_comments(form, user) -> Dict

The editor's comments (Wagtail's `form.serialize_comments`): `comments` (each comment's fields, `deleted`, `resolved` and
its `replies`), `user` (the user's key) and `authors` (the key of each user concerned => their `name` and `avatar_url`).
"""
function serialize_comments(form, user)
    uid = user === nothing ? nothing : string(user.pk)
    cfs = comments_formset(form)
    cfs === nothing && return Dict{String,Any}("comments" => Any[], "user" => uid, "authors" => Dict{String,Any}())
    bound = cfs.formset.data !== nothing
    pks = Set{Any}(user === nothing ? Any[] : Any[user.pk])
    comments = Any[]
    for row in cfs.forms
        c = row.instance
        d = comment_object_data(c)
        d["deleted"] = row_deleted(cfs, row)
        d["resolved"] = bound ? get(row.form.cleaned_data, :resolved, false) === true : c.resolved_at !== nothing
        replies = Any[]
        rfs = get(row.formsets, "replies", nothing)
        for r in (rfs === nothing ? ClusterForm[] : rfs.forms)
            rd = comment_object_data(r.instance)
            rd["deleted"] = row_deleted(rfs, r)
            push!(replies, rd)
            r.instance.user_id === nothing || push!(pks, r.instance.user_id)
        end
        d["replies"] = replies
        c.user_id === nothing || push!(pks, c.user_id)
        push!(comments, d)
    end
    authors = Dict{String,Any}(string(u.pk) => Dict{String,Any}("name" => wf_display_name(u), "avatar_url" => something(user_avatar_url(u), ""))
                               for u in filter(objects(Juango.get_user_model()); pk__in = collect(pks)))
    Dict{String,Any}("comments" => comments, "user" => uid, "authors" => authors)
end
"The comments' JSON for the editor's page, as `json_script` writes it (Wagtail's `#comments-data`)."
comments_json_script(data) =
    "<script id=\"comments-data\" type=\"application/json\">" *
    replace(Juango.JSON.json(data), "<" => "\\u003C", ">" => "\\u003E", "&" => "\\u0026") * "</script>"

# --- the editor's comments panel -------------------------------------------------------------------------------------
#
# Comments go on a field (its add comment button, or the panel's "Add comment" with a choice of the fields that take
# comments: Wagtail's FieldPanel `disable_comments`), on a top-level block of a StreamField (the block's button: the
# content path `body.<block id>`), or on a passage of a rich text (the field's button with text selected in its editor:
# the comment's `position` is JuangoCMS's `[{"start": s, "end": e}]`, character offsets in the rich text's text, where
# Wagtail's Draftail keeps its block keys). The panel shows where each comment is: "Body › Heading", and the passage.

"The value a content path points at: a field's, or a block's below a StreamField; nothing when it's gone."
function comment_target_value(@nospecialize(page), cp)
    page === nothing && return nothing
    parts = split(cp, '.')
    T = typeof(page)
    f = Juango.findfield(modelmeta(T), Symbol(parts[1]))
    f === nothing && return nothing
    v = getproperty(page, Symbol(parts[1]))
    length(parts) == 1 && return v
    f.kind === :streamfield || return nothing
    bb = get_block_by_content_path(stream_block(T, Symbol(parts[1])), v, parts[2:end])
    bb === nothing ? nothing : bb.value
end
"The label of a comment's place: its field's (`labels`), then each block's down its path (\"Body › Heading\")."
function comment_place_label(@nospecialize(page), labels, cp)
    parts = split(cp, '.')
    l = get(labels, parts[1], parts[1])
    (length(parts) == 1 || page === nothing) && return l
    T = typeof(page)
    f = Juango.findfield(modelmeta(T), Symbol(parts[1]))
    (f === nothing || f.kind !== :streamfield) && return l
    sb, v = stream_block(T, Symbol(parts[1])), getproperty(page, Symbol(parts[1]))
    for k in 2:length(parts)
        bb = get_block_by_content_path(sb, v, parts[2:k])
        bb === nothing && break
        l *= " › " * block_label(bb.block)
    end
    l
end
"""
    comment_quote(page, contentpath, position) -> String or nothing

The passage of a rich text a comment's `position` (`[{"start": s, "end": e}]`) marks: characters `s+1:e` of the text of
the field or block at `contentpath` (as the editor's `textContent`); nothing without a position or when it no longer fits.
"""
function comment_quote(@nospecialize(page), cp, position)
    p = strip(something(position, ""))
    isempty(p) && return nothing
    spans = try Juango.JSON.parse(p) catch; nothing end
    (spans isa AbstractVector && !isempty(spans) && spans[1] isa AbstractDict) || return nothing
    s, e = get(spans[1], "start", nothing), get(spans[1], "end", nothing)
    (s isa Integer && e isa Integer && 0 <= s < e) || return nothing
    v = comment_target_value(page, cp)
    (v isa RichText || v isa AbstractString) || return nothing
    chars = collect(Juango.html_unescape(Juango.strip_tags(v isa RichText ? v.source : v)))
    e <= length(chars) || return nothing
    String(chars[s+1:e])
end
"""
A StreamField's blocks as places for a comment, down to the nested ones: `(\"body.<id>\", \"Body › <block label>\")`, then
`(\"body.<id>.price\", \"Body › Product › Price\")` for a struct's child, and a list's or stream's children by id.
"""
function stream_comment_places(@nospecialize(page), name, label)
    out = Tuple{String,String}[]
    page === nothing && return out
    v = getproperty(page, name)
    v isa AbstractVector || return out
    for c in v
        (c isa StreamChild && c.id !== nothing) || continue
        block_comment_places!(out, c.block, c.value, string(name) * "." * c.id, label * " › " * block_label(c.block))
    end
    out
end
function block_comment_places!(out, b, value, path, label)
    push!(out, (path, label))
    if b isa StructBlock
        for (k, c) in b.child_blocks
            v = value isa AbstractDict ? get(value, k, get_default(c)) : get_default(c)
            block_comment_places!(out, c, v, path * "." * string(k), label * " › " * block_label(c))
        end
    elseif b isa ListBlock && value isa ListValue
        for c in value.children
            c.id === nothing || block_comment_places!(out, c.block, c.value, path * "." * c.id, label * " › " * block_label(c.block))
        end
    elseif b isa StreamBlock && value isa AbstractVector
        for c in value
            (c isa StreamChild && c.id !== nothing) && block_comment_places!(out, c.block, c.value, path * "." * c.id, label * " › " * block_label(c.block))
        end
    end
    out
end

function cm_input_value(f::Juango.Form, name::AbstractString)
    if f.data !== nothing
        v = get(f.data, f.prefix * "-" * name, "")
        v isa AbstractVector && (v = isempty(v) ? "" : first(v))
        return v === nothing ? "" : string(v)
    end
    v = get(f.initial, Symbol(name), nothing)
    v === nothing ? "" : string(v)
end
cm_checked(f::Juango.Form, name) = f.data !== nothing ? !(lowercase(cm_input_value(f, name)) in ("", "false", "0", "off")) :
                                                      get(f.initial, Symbol(name), false) === true
cm_hidden(io, f, name; value = cm_input_value(f, name)) =
    print(io, "<input type=\"hidden\" name=\"", hesc(f.prefix), "-", name, "\" id=\"id_", hesc(f.prefix), "-", name, "\" value=\"", hesc(value), "\">")
cm_user_name(id) = id === nothing ? "" : (u = first(filter(objects(Juango.get_user_model()); pk = id)); u === nothing ? "" : wf_display_name(u))
cm_errors(io, f) = (e = Juango.non_field_errors(f); isempty(e) || print(io, "<ul class=\"error-message\">", join("<li>" * hesc(x) * "</li>" for x in e), "</ul>"))

function cm_render_reply(io, rfs::ChildFormSet, r::ClusterForm, user)
    f = r.form
    own = r.instance.pk === nothing || r.instance.user_id == user_key(user)
    print(io, "<li class=\"comment-reply\" data-comment-reply", row_deleted(rfs, r) ? " hidden" : "", ">")
    cm_errors(io, f)
    cm_hidden(io, f, "id")
    cm_hidden(io, f, "DELETE"; value = row_deleted(rfs, r) ? "1" : "")
    print(io, "<p class=\"comment-meta\"><strong>", hesc(r.instance.pk === nothing ? cm_user_name(user_key(user)) : cm_user_name(r.instance.user_id)), "</strong></p>")
    if own
        print(io, "<textarea name=\"", hesc(f.prefix), "-text\" id=\"id_", hesc(f.prefix), "-text\" rows=\"2\" aria-label=\"", hesc(gettext("Reply")), "\">",
              hesc(cm_input_value(f, "text")), "</textarea>")
        r.instance.pk === nothing || print(io, "<button type=\"button\" class=\"button button-small button-secondary\" data-comment-delete>", hesc(gettext("Delete")), "</button>")
    else
        print(io, "<p class=\"comment-text\">", hesc(cm_input_value(f, "text")), "</p>")
        cm_hidden(io, f, "text")
    end
    print(io, "</li>")
end
# A comment of the panel (`row`, or a new one in the template: `fields`, the field choices, for its content path).
function cm_render_comment(io, cfs::ChildFormSet, row::ClusterForm, user, labels, fields; page = nothing)
    f = row.form
    c = row.instance
    new = c.pk === nothing
    own = new || c.user_id == user_key(user)
    deleted = row_deleted(cfs, row)
    resolved = cm_checked(f, "resolved")
    print(io, "<article class=\"comment", resolved ? " resolved" : "", "\" data-comment data-prefix=\"", hesc(f.prefix), "\"", deleted ? " hidden" : "", ">")
    cm_errors(io, f)
    cm_hidden(io, f, "id")
    cm_hidden(io, f, "position")
    cm_hidden(io, f, "DELETE"; value = deleted ? "1" : "")
    cp = cm_input_value(f, "contentpath")
    if new && fields !== nothing
        print(io, "<label class=\"comment-field\">", hesc(gettext("On")), " <select name=\"", hesc(f.prefix), "-contentpath\" id=\"id_", hesc(f.prefix), "-contentpath\">")
        for (n, l) in fields
            print(io, "<option value=\"", hesc(n), "\"", n == cp ? " selected" : "", ">", hesc(l), "</option>")
        end
        print(io, "</select></label>")
    else
        cm_hidden(io, f, "contentpath")
        field = comment_place_label(page, labels, cp)
        print(io, "<p class=\"comment-meta\"><strong>", hesc(new ? cm_user_name(user_key(user)) : cm_user_name(c.user_id)), "</strong> ",
              hesc(gettext("on")), " <em>", hesc(field), "</em>", resolved ? " <span class=\"status\">" * hesc(gettext("Resolved")) * "</span>" : "", "</p>")
        q = comment_quote(page, cp, cm_input_value(f, "position"))
        q === nothing || print(io, "<blockquote class=\"comment-quote\">", hesc(q), "</blockquote>")
    end
    if own
        print(io, "<textarea name=\"", hesc(f.prefix), "-text\" id=\"id_", hesc(f.prefix), "-text\" rows=\"3\" aria-label=\"", hesc(gettext("Comment")), "\">",
              hesc(cm_input_value(f, "text")), "</textarea>")
    else
        print(io, "<p class=\"comment-text\">", hesc(cm_input_value(f, "text")), "</p>")
        cm_hidden(io, f, "text")
    end
    print(io, "<div class=\"comment-actions\">")
    new || print(io, "<label><input type=\"checkbox\" name=\"", hesc(f.prefix), "-resolved\" id=\"id_", hesc(f.prefix), "-resolved\"", resolved ? " checked" : "",
                 "> ", hesc(gettext("Resolved")), "</label>")
    (own && !new) && print(io, " <button type=\"button\" class=\"button button-small button-secondary\" data-comment-delete>", hesc(gettext("Delete")), "</button>")
    new && print(io, " <button type=\"button\" class=\"button button-small button-secondary\" data-comment-delete>", hesc(gettext("Cancel")), "</button>")
    print(io, "</div>")
    rfs = get(row.formsets, "replies", nothing)
    if rfs !== nothing
        print(io, Juango.management_form(rfs).s)
        if !new
            print(io, "<ul class=\"comment-replies\" id=\"id_", hesc(rfs.formset.prefix), "-FORMS\">")
            foreach(r -> cm_render_reply(io, rfs, r, user), rfs.forms)
            print(io, "</ul><template id=\"id_", hesc(rfs.formset.prefix), "-EMPTY_FORM_TEMPLATE\">")
            cm_render_reply(io, rfs, Juango.empty_form(rfs), user)
            print(io, "</template><button type=\"button\" class=\"button button-small button-secondary\" data-comment-reply-add data-formset-prefix=\"",
                  hesc(rfs.formset.prefix), "\">", hesc(gettext("Reply")), "</button>")
        end
    end
    print(io, "</article>")
end

"""
    render_comments_panel(req, form, T) -> String

The editor's comments (Wagtail's comment panel and comments side panel, without React): `#comments-data`, the formset's
management form, each comment (its author, field, text, `Resolved` box, replies and a reply button; its text and a delete
button for the author), a template and button to add a comment on one of the form's fields, and the
`comment_notifications` box. Empty when the form has no comments.
"""
function render_comments_panel(req, form, @nospecialize(T))
    show_comments_toggle(form) || return ""
    user = req.user
    cfs = comments_formset(form)
    pf = plain_form(form)
    page = form isa ClusterForm ? form.instance : nothing
    page !== nothing && page.pk === nothing && (page = nothing)
    fields = Tuple{String,String}[]                        # (the places a new comment can go)
    labels = Dict{String,String}()
    for p in field_panels(edit_handler(T))
        i = findfirst(x -> x.name === p.field_name, pf.fields)
        i === nothing && continue
        label = something(p.heading, string(Juango.label(pf.fields[i])))
        labels[string(p.field_name)] = label
        if pf.fields[i].widget isa BlockWidget
            p.disable_comments === true || append!(fields, stream_comment_places(page, p.field_name, label))
        elseif field_comments_enabled(p, form)
            push!(fields, (string(p.field_name), label))
        end
    end
    io = IOBuffer()
    print(io, "<section class=\"side-panel comments-panel\" id=\"comments-panel\" data-comments-panel aria-labelledby=\"comments-panel-heading\">")
    print(io, "<h2 id=\"comments-panel-heading\">", hesc(gettext("Comments")), "</h2>")
    print(io, comments_json_script(serialize_comments(form, user)))
    if cfs !== nothing
        print(io, Juango.management_form(cfs).s)
        isempty(Juango.non_form_errors(cfs)) || print(io, "<ul class=\"error-message\">", join("<li>" * hesc(e) * "</li>" for e in Juango.non_form_errors(cfs)), "</ul>")
        print(io, "<div class=\"comments-list\" id=\"id_comments-FORMS\">")
        foreach(row -> cm_render_comment(io, cfs, row, user, labels, fields; page = page), cfs.forms)
        print(io, "</div><template id=\"id_comments-EMPTY_FORM_TEMPLATE\">")
        cm_render_comment(io, cfs, Juango.empty_form(cfs), user, labels, fields)
        print(io, "</template><button type=\"button\" class=\"button button-small\" data-comments-add>", hesc(gettext("Add comment")), "</button>")
    end
    i = findfirst(x -> x.name === :comment_notifications, pf.fields)
    bf = Juango.BoundField(pf, pf.fields[i])
    print(io, "<p class=\"comment-notifications\"><label for=\"", hesc(Juango.html_id(pf, pf.fields[i])), "\">", Juango.widget_html(bf), " ",
          hesc(gettext("Email me about comments on this page")), "</label></p>")
    print(io, COMMENTS_SCRIPT, "</section>")
    String(take!(io))
end

# (the panel's buttons: a new comment or reply from its template, `__prefix__` the formset's next index; delete ticks DELETE)
const COMMENTS_SCRIPT = """<script data-comments-script>
(function () {
  function addRow(prefix, box) {
    var total = document.getElementById("id_" + prefix + "-TOTAL_FORMS"), tpl = document.getElementById("id_" + prefix + "-EMPTY_FORM_TEMPLATE");
    if (!total || !tpl || !box) return;
    var n = parseInt(total.value, 10) || 0;
    box.insertAdjacentHTML("beforeend", tpl.innerHTML.replace(/__prefix__/g, n));
    total.value = n + 1;
    var t = box.lastElementChild && box.lastElementChild.querySelector("textarea"); if (t) t.focus();
  }
  // (a field's or block's add comment button: a new comment there, with the rich text's selected passage as its position)
  function textOffset(root, node, offset) {
    var r = document.createRange(); r.selectNodeContents(root); r.setEnd(node, offset); return r.toString().length;
  }
  function addCommentAt(b) {
    var path = b.dataset.contentpath, position = "";
    if (b.hasAttribute("data-comment-richtext")) {
      var field = b.closest(".block-struct-field, .sequence-child, .field"), ed = field && field.querySelector(".richtext-editor [contenteditable]");
      var sel = window.getSelection();
      if (ed && sel.rangeCount && !sel.isCollapsed && ed.contains(sel.getRangeAt(0).commonAncestorContainer)) {
        var rg = sel.getRangeAt(0);
        position = JSON.stringify([{ start: textOffset(ed, rg.startContainer, rg.startOffset), end: textOffset(ed, rg.endContainer, rg.endOffset) }]);
      }
    }
    var box = document.getElementById("id_comments-FORMS");
    addRow("comments", box);
    var row = box && box.lastElementChild; if (!row) return;
    var cp = row.querySelector("[name\$='-contentpath']");
    if (cp && cp.tagName === "SELECT" && !Array.prototype.some.call(cp.options, function (o) { return o.value === path; })) {
      var o = document.createElement("option"); o.value = path; o.textContent = path; cp.appendChild(o);
    }
    if (cp) cp.value = path;
    var pos = row.querySelector("[name\$='-position']"); if (pos) pos.value = position;
  }
  if (document.querySelector("[data-comments-panel]"))
    document.querySelectorAll(".block-comment-button[hidden]").forEach(function (b) { b.hidden = false; });
  document.addEventListener("mousedown", function (e) {
    if (e.target.closest && e.target.closest("[data-comment-richtext]")) e.preventDefault();     // (keep the editor's selection)
  });
  document.addEventListener("click", function (e) {
    var a = e.target.closest && e.target.closest("[data-comment-add]");
    if (a && document.querySelector("[data-comments-panel]")) { e.preventDefault(); addCommentAt(a); return; }
    var b = e.target.closest && e.target.closest("[data-comments-add], [data-comment-reply-add], [data-comment-delete]");
    if (!b || !b.closest("[data-comments-panel]")) return;
    e.preventDefault();
    if (b.hasAttribute("data-comments-add")) {
      addRow("comments", document.getElementById("id_comments-FORMS"));
    } else if (b.hasAttribute("data-comment-reply-add")) {
      addRow(b.dataset.formsetPrefix, document.getElementById("id_" + b.dataset.formsetPrefix + "-FORMS"));
    } else {
      var row = b.closest("[data-comment-reply]") || b.closest("[data-comment]");
      var del = row.querySelector("input[name\$='-DELETE']");
      if (del) del.value = "1";
      row.hidden = true;
    }
    var form = b.closest("form"); if (form) form.dispatchEvent(new Event("change", { bubbles: true }));
  });
})();
</script>"""

"The edit form's comments context: the panel, and whether the form starts the comments (Wagtail's `w-comments:init`)."
comments_context(req, form, @nospecialize(T)) =
    (; comments_enabled = show_comments_toggle(form), comments_panel = SafeString(render_comments_panel(req, form, T)))

# --- the edit and create views: subscriptions, changes, the log and notifications ---------------------------------------

"`page_subscription!(page, user)`: the user's subscription to the page's comments, made (off) if there's none (Wagtail's edit view)."
function page_subscription!(@nospecialize(page), user)
    (user === nothing || !Juango.is_authenticated(user)) && return nothing
    s = first(filter(objects(PageSubscription); page_id = page.id, user_id = user.pk))
    s === nothing ? create(PageSubscription; page_id = page.id, user_id = user.pk, comment_notifications = false) : s
end
"Save the form's `comment_notifications` box as the user's subscription to the page (Wagtail's WagtailAdminPageForm.save)."
function save_comment_subscription!(form, @nospecialize(page), user)
    show_comments_toggle(form) || return nothing
    (user === nothing || page.id === nothing) && return nothing
    on = get(plain_form(form).cleaned_data, :comment_notifications, false) === true
    s = first(filter(objects(PageSubscription); page_id = page.id, user_id = user.pk))
    s === nothing ? create(PageSubscription; page_id = page.id, user_id = user.pk, comment_notifications = on) :
                    (s.comment_notifications = on; save!(s); s)
end

"""
    comment_changes(form) -> NamedTuple

What a saved page form changed in the comments (Wagtail's `get_commenting_changes`): `new_comments`, `deleted_comments`,
`resolved_comments`, `edited_comments` (their text), and `new_replies`, `deleted_replies` and `edited_replies` as
(comment, replies) pairs.
"""
function comment_changes(form)
    cfs = comments_formset(form)
    out = (; new_comments = Any[], deleted_comments = Any[], resolved_comments = Any[], edited_comments = Any[],
             new_replies = Any[], deleted_replies = Any[], edited_replies = Any[])
    cfs === nothing && return out
    append!(out.new_comments, cfs.new_objects)
    append!(out.deleted_comments, cfs.deleted_objects)
    for cf in cfs.saved_forms
        any(o -> o === cf.instance, cfs.changed_objects) || continue
        changed = Juango.changed_fields(cf.form)
        cf.instance.resolved_at !== nothing && :resolved in changed && push!(out.resolved_comments, cf.instance)
        :text in changed && push!(out.edited_comments, cf.instance)
    end
    for cf in cfs.forms
        rfs = get(cf.formsets, "replies", nothing)
        rfs === nothing && continue
        isempty(rfs.new_objects) || push!(out.new_replies, (cf.instance, copy(rfs.new_objects)))
        isempty(rfs.deleted_objects) || push!(out.deleted_replies, (cf.instance, copy(rfs.deleted_objects)))
        edited = Any[r.instance for r in rfs.saved_forms if any(o -> o === r.instance, rfs.changed_objects) && :text in Juango.changed_fields(r.form)]
        isempty(edited) || push!(out.edited_replies, (cf.instance, edited))
    end
    out
end

"Log the comments' changes against the page, with the revision (Wagtail's `log_commenting_changes`)."
function log_comment_changes!(ch, rev, user)
    foreach(c -> log_comment!(c, "create"; user, revision = rev), ch.new_comments)
    foreach(c -> log_comment!(c, "edit"; user, revision = rev), ch.edited_comments)
    foreach(c -> log_comment!(c, "resolve"; user, revision = rev), ch.resolved_comments)
    foreach(c -> log_comment!(c, "delete"; user, revision = rev), ch.deleted_comments)
    for (key, act) in ((:new_replies, "create"), (:edited_replies, "edit"), (:deleted_replies, "delete")), (c, rs) in getproperty(ch, key), r in rs
        r.comment = c
        log_comment!(r, act; user, revision = rev)
    end
    nothing
end

"""
    send_comment_notifications!(ch, page, editor)

Email about the comments' changes (Wagtail's `send_commenting_notifications`, the "updated_comments" notification):
nothing for edits only. The authors of the comments resolved or replied to, and of their replies, hear of those threads
(users with the same threads in one go); then the page's subscribers (`comment_notifications`) hear of everything. The
editor isn't emailed, nor inactive users or those without an email address.
"""
function send_comment_notifications!(ch, @nospecialize(page), editor)
    isempty(ch.new_comments) && isempty(ch.deleted_comments) && isempty(ch.resolved_comments) && isempty(ch.new_replies) && return nothing
    relevant = unique!(Any[Any[c.pk for c in ch.resolved_comments]; Any[c.pk for (c, _) in ch.new_replies]])
    eid = user_key(editor)
    subs = collect(filter(objects(PageSubscription); page_id = page.id, comment_notifications = true))
    sub_ids = Set{Any}(s.user_id for s in subs)
    global_users = Any[s.user for s in subs if s.user_id != eid]
    threads = Dict{Any,Set{Any}}()
    if !isempty(relevant)
        for (uid, cid) in Iterators.flatten((values_list(filter(objects(Comment); id__in = relevant), :user_id, :id),
                                             values_list(filter(objects(CommentReply); comment_id__in = relevant), :user_id, :comment_id)))
            (uid == eid || uid in sub_ids) && continue
            push!(get!(Set{Any}, threads, uid), cid)
        end
    end
    title = admin_display_title(page)
    base(extra) = merge(Dict{String,Any}("settings" => settings, "page" => page, "object" => page, "title" => title, "editor" => editor,
                                         "editor_name" => wf_display_name(editor), "base_url" => wf_base_url()), extra)
    replied(pred) = Any[Dict{String,Any}("comment" => c, "replies" => rs) for (c, rs) in ch.new_replies if pred(c)]
    mailed = Set{Any}()
    users = Dict{Any,Any}(u.pk => u for u in filter(objects(Juango.get_user_model()); pk__in = collect(keys(threads))))
    for uid in sort!(collect(keys(threads)); by = string)
        uid in mailed && continue
        ts = threads[uid]
        group = Any[uid; Any[o for o in sort!(collect(keys(threads)); by = string) if !(o in mailed) && o != uid && threads[o] == ts]]
        union!(mailed, group)
        recipients = wf_valid_recipients(Any[users[g] for g in group if haskey(users, g)], "updated_comments")
        send_workflow_notification("updated_comments", recipients,
            base(Dict{String,Any}("new_comments" => Any[c for c in ch.new_comments if c.pk in ts],
                                  "resolved_comments" => Any[c for c in ch.resolved_comments if c.pk in ts],
                                  "deleted_comments" => Any[], "replied_comments" => replied(c -> c.pk in ts))))
    end
    send_workflow_notification("updated_comments", wf_valid_recipients(global_users, "updated_comments"),
        base(Dict{String,Any}("new_comments" => ch.new_comments, "resolved_comments" => ch.resolved_comments,
                              "deleted_comments" => ch.deleted_comments, "replied_comments" => replied(_ -> true))))
    nothing
end

"""
    process_comment_changes!(req, page, form, rev, has_changes)

After the edit view saved a page form with comments (and made `rev`): log the comments' changes and send the
notifications, when the form changed (Wagtail's `has_content_changes`).
"""
function process_comment_changes!(req, @nospecialize(page), form, rev, has_changes::Bool)
    has_changes && comments_formset(form) !== nothing || return nothing
    ch = comment_changes(form)
    log_comment_changes!(ch, rev, req.user)
    send_comment_notifications!(ch, page, req.user)
    nothing
end
