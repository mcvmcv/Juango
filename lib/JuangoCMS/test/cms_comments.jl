# Comments on pages (src/comments.jl, src/admin/comments.jl), with Wagtail's own tests ported:
# wagtail/admin/tests/pages/test_edit_page.py's TestCommenting and TestCommentOutput, wagtail/admin/tests/test_edit_handlers.py's
# TestCommentPanel, and wagtail/tests/test_comments.py's TestRevisionDeletion (test_page_model.py's
# test_copy_page_does_not_copy_comments is in cms_pages.jl). Wagtail's test classes are the testsets, their test methods comments. Left out, each
# noted where it would be: custom fields with content
# paths of their own (Wagtail's CommentableJSONPage), Wagtail's React comments app (its script: JuangoCMS's panel has a
# script of its own), freezegun (a time is checked to fall in the call), and the " (simple page)" Wagtail's test SimplePage
# adds to its admin title. Wagtail's test users' keys are text (its custom user model), as the comments' JSON gives
# JuangoCMS's: those assertions compare with `string(pk)`. Wagtail's test forms take numbers as data; here they're text,
# with "" for a 0 (Django's CheckboxInput reads the number 0 as false).
# julia --project=test lib/JuangoCMS/test/cms_comments.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmCommentTests
using Juango, JuangoCMS
"Wagtail's StreamPage, with its `product` block (TestCommentOutput comments on it)."
@model struct CmStreamPage <: Page
    body = StreamField([:text => CharBlock(), :product => StructBlock([:name => CharBlock(), :price => CharBlock()])])
    Meta(app_label = "cmstests", table = "cmstests_cmstreampage", template = "tests/simple_page.html")
end
end # module CmCommentTests
const CM = CmCommentTests

module AlInlineCommentTests
using Juango, JuangoCMS
"A page with comments on its fields, its rich text's passages and its stream's blocks, and a field without (`disable_comments`)."
@model struct AlCommentPage <: Page
    intro = TextField(blank = true)
    body = RichTextField(blank = true)
    secret = TextField(blank = true)
    stream = StreamField([:heading => CharBlock(), :paragraph => RichTextBlock()]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_al_commentpage", verbose_name = "comment page")
end
JuangoCMS.content_panels(::Type{AlCommentPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:intro), FieldPanel(:body),
                                                        FieldPanel(:secret; disable_comments = true), FieldPanel(:stream)]
end # module AlInlineCommentTests

redirect_stdout(devnull) do
    ms = Any[CM.CmStreamPage, AlInlineCommentTests.AlCommentPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

cm_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
cm_json(r) = Juango.JSON.parse(text(r))
"Whether `t` falls between `t0` and now (Wagtail's freeze_time; databases round to the second)."
cm_within(t, t0) = t !== nothing && t0 - Dates.Second(1) <= t <= timezone_now() + Dates.Second(1)
"The editor's form tag (`form[data-edit-form]`), and one of its attributes."
cm_form_tag(html) = (m = match(r"<form\b(?:[^>\"]|\"[^\"]*\")*\bdata-edit-form\b(?:[^>\"]|\"[^\"]*\")*>", html); m === nothing ? nothing : m.match)
cm_attr(tag, name) = (m = match(Regex("\\s$name=\"([^\"]*)\""), tag); m === nothing ? nothing : m.captures[1])
"The page's `#comments-data` (Wagtail's `json.loads(soup.select_one(\"#comments-data\").string)`)."
cm_comments_data(html) = Juango.JSON.parse(match(r"<script id=\"comments-data\" type=\"application/json\">(.*?)</script>"s, html).captures[1])
"The mail outbox's recipients, a list for each message."
cm_recipients() = [m.to for m in Juango.outbox]

"TestCommenting's post: the page's fields and the comments formset's management form, then `extra`."
function cm_post_data(extra...; total = "1", initial = "0")
    d = Dict{String,Any}("title" => "I've been edited!", "content" => "Some content", "slug" => "hello-world",
                         "comments-TOTAL_FORMS" => total, "comments-INITIAL_FORMS" => initial, "comments-MIN_NUM_FORMS" => "0",
                         "comments-MAX_NUM_FORMS" => "")
    for (k, v) in extra
        d[k] = v
    end
    d
end
"One comment of TestCommenting's posts (`comments-0-...`), without replies unless `replies` gives their keys."
cm_comment_row(; id = "", text = "A test comment", resolved = "", delete = "", replies = Pair{String,String}[]) = Pair{String,String}[
    "comments-0-DELETE" => delete, "comments-0-resolved" => resolved, "comments-0-id" => id, "comments-0-contentpath" => "title",
    "comments-0-text" => text, "comments-0-position" => "", "comments-0-replies-TOTAL_FORMS" => "0", "comments-0-replies-INITIAL_FORMS" => "0",
    "comments-0-replies-MIN_NUM_FORMS" => "0", "comments-0-replies-MAX_NUM_FORMS" => "0", replies...]

"A user id from 9000 that no user has (cms_block deletes those users), whatever other test files left in the table."
al_free_user_id() = max(9000, maximum(collect(values_list(objects(Juango.User), :id; flat = true)); init = 0)) + 1

"""
TestCommenting's setUp: a published SimplePage under the home page, the superuser logged in, four more users, the user's and
the subscriber's subscriptions, and a comment and reply on another page by a user who's never emailed.
"""
function cm_commenting_setup(c::Client)
    root_page = get(objects(Page); id = 2)
    child = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
    publish!(save_revision!(child))
    child = get(objects(CT.SimplePage); id = child.id)
    user = cms_login(c)
    mk(n) = (delete!(filter(objects(Juango.User); username = n)); create(Juango.User; username = n, email = n * "@example.com", password = "!", id = al_free_user_id()))
    subscriber, non_subscriber, non_subscriber_2, never_emailed = mk("cm-subscriber"), mk("cm-non-subscriber"), mk("cm-non-subscriber-2x"), mk("cm-never-emailed-user")
    create(PageSubscription; page = child, user = user, comment_notifications = true)
    create(PageSubscription; page = child, user = subscriber, comment_notifications = true)
    other = create(Comment; page = root_page, user = never_emailed, text = "a comment", contentpath = "title")
    create(CommentReply; user = never_emailed, comment = other, text = "a reply")
    empty!(Juango.outbox)
    (; root_page, child, user, subscriber, non_subscriber, non_subscriber_2, never_emailed)
end
cm_never_emailed_wrong_user(t) = !(t.never_emailed.email in [to for m in Juango.outbox for to in m.to])
const CM_SUBJECT = "test@email.com has updated comments on \"I've been edited!\""
"The page's comments (Wagtail's `page.wagtail_admin_comments`)."
cm_comments(p) = collect(filter(objects(Comment); page_id = p.id))
cm_log(action) = get(objects(PageLogEntry); action = action)
cm_latest_revision(p) = get(objects(Revision); id = get(objects(Page); id = p.id).latest_revision_id)
"An object read again from the database."
cm_reload(o) = get(objects(typeof(o)); id = o.id)

@testset "TestCommenting" begin
    cms_block() do
        c = Client(); t = cm_commenting_setup(c)
        edit = cm_url("edit"; page_id = t.child.id)
        # test_comments_enabled_by_default
        r = get(c, edit)
        @test r.status == 200
        form = cm_form_tag(text(r))
        @test cm_attr(form, "id") == "page-edit-form"
        @test "w-init" in split(cm_attr(form, "data-controller"))
        @test cm_attr(form, "data-w-init-event-value") == "w-comments:init"
    end
    cms_block(; WAGTAILADMIN_COMMENTS_ENABLED = false) do
        # test_comments_disabled
        c = Client(); t = cm_commenting_setup(c)
        r = get(c, cm_url("edit"; page_id = t.child.id))
        @test r.status == 200
        form = cm_form_tag(text(r))
        @test cm_attr(form, "id") == "page-edit-form"
        @test "w-init" in split(cm_attr(form, "data-controller"))
        @test cm_attr(form, "data-w-init-event-value") == ""
    end
    cms_block() do
        # test_new_comment
        c = Client(); t = cm_commenting_setup(c)
        edit = cm_url("edit"; page_id = t.child.id)
        r = post(c, edit, cm_post_data(cm_comment_row()...))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        comment = only(cm_comments(t.child))
        @test comment.text == "A test comment"
        @test length(Juango.outbox) == 1
        @test cm_never_emailed_wrong_user(t)
        @test Juango.outbox[1].to == [t.subscriber.email]
        @test Juango.outbox[1].subject == CM_SUBJECT
        @test occursin("New comments:\n - \"A test comment\"\n\n", Juango.outbox[1].body)
        e = cm_log("wagtail.comments.create")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
    end
    cms_block() do
        # test_new_comment_json
        c = Client(); t = cm_commenting_setup(c)
        r = post(c, cm_url("edit"; page_id = t.child.id), cm_post_data(cm_comment_row()...); headers = Dict("Accept" => "application/json"))
        @test r.status == 200
        comment = only(cm_comments(t.child))
        @test comment.text == "A test comment"
        j = cm_json(r)
        @test j["success"] == true && j["pk"] == t.child.id
        cj = j["comments"]
        @test length(cj["comments"]) == 1
        c1 = cj["comments"][1]
        @test c1["pk"] == comment.pk && c1["page"] == t.child.pk && c1["user"] == string(t.user.pk)
        @test c1["text"] == "A test comment" && c1["contentpath"] == "title"
        @test cj["user"] == string(t.user.pk) && haskey(cj["authors"], string(t.user.pk))
        @test length(Juango.outbox) == 1 && cm_never_emailed_wrong_user(t)
        @test Juango.outbox[1].to == [t.subscriber.email] && Juango.outbox[1].subject == CM_SUBJECT
        @test occursin("New comments:\n - \"A test comment\"\n\n", Juango.outbox[1].body)
        e = cm_log("wagtail.comments.create")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
    end
    cms_block() do
        # test_edit_comment
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.user, text = "A test comment", contentpath = "title")
        edit = cm_url("edit"; page_id = t.child.id)
        r = post(c, edit, cm_post_data(cm_comment_row(; id = string(comment.id), text = "Edited")...; initial = "1"))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        comment = cm_reload(comment)
        @test comment.text == "Edited"
        @test isempty(Juango.outbox)                        # (no emails for edited comments)
        e = cm_log("wagtail.comments.edit")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
    end
    cms_block() do
        # test_edit_another_users_comment
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.subscriber, text = "A test comment", contentpath = "title")
        r = post(c, cm_url("edit"; page_id = t.child.id), cm_post_data(cm_comment_row(; id = string(comment.id), text = "Edited")...; initial = "1"))
        @test Juango.errors(r.context["form"].formsets["comments"]) == [Dict(:__all__ => ["You cannot edit another user's comment."])]
        @test cm_reload(comment).text != "Edited"
        @test !exists(filter(objects(PageLogEntry); action = "wagtail.comments.edit"))
    end
    cms_block() do
        # test_resolve_comment
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.non_subscriber, text = "A test comment", contentpath = "title")
        edit = cm_url("edit"; page_id = t.child.id)
        t0 = timezone_now()
        r = post(c, edit, cm_post_data(cm_comment_row(; id = string(comment.id), resolved = "on")...; initial = "1"))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        comment = cm_reload(comment)
        @test cm_within(comment.resolved_at, t0) && comment.resolved_by_id == t.user.id
        @test length(Juango.outbox) == 2 && cm_never_emailed_wrong_user(t)
        # (the non subscriber made the comment, so is emailed too)
        @test Juango.outbox[1].to == [t.non_subscriber.email] && Juango.outbox[1].subject == CM_SUBJECT
        @test occursin("Resolved comments:\n - \"A test comment\"\n\n", Juango.outbox[1].body)
        @test Juango.outbox[2].to == [t.subscriber.email] && Juango.outbox[2].subject == CM_SUBJECT
        @test occursin("Resolved comments:\n - \"A test comment\"\n\n", Juango.outbox[2].body)
        e = cm_log("wagtail.comments.resolve")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
    end
    cms_block() do
        # test_delete_comment
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.user, text = "A test comment", contentpath = "title")
        edit = cm_url("edit"; page_id = t.child.id)
        r = post(c, edit, cm_post_data(cm_comment_row(; id = string(comment.id), delete = "on")...; initial = "1"))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        @test isempty(cm_comments(t.child))
        @test length(Juango.outbox) == 1 && cm_never_emailed_wrong_user(t)
        @test Juango.outbox[1].to == [t.subscriber.email] && Juango.outbox[1].subject == CM_SUBJECT
        @test occursin("Deleted comments:\n - \"A test comment\"\n\n", Juango.outbox[1].body)
        e = cm_log("wagtail.comments.delete")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
    end
    cms_block() do
        # test_new_reply
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.non_subscriber, text = "A test comment", contentpath = "title")
        reply = create(CommentReply; comment = comment, user = t.non_subscriber_2, text = "an old reply")
        edit = cm_url("edit"; page_id = t.child.id)
        row = cm_comment_row(; id = string(comment.id))
        filter!(p -> !startswith(p.first, "comments-0-replies-"), row)
        append!(row, ["comments-0-replies-TOTAL_FORMS" => "2", "comments-0-replies-INITIAL_FORMS" => "1", "comments-0-replies-MIN_NUM_FORMS" => "0",
                      "comments-0-replies-MAX_NUM_FORMS" => "", "comments-0-replies-0-id" => string(reply.id), "comments-0-replies-0-text" => "an old reply",
                      "comments-0-replies-1-id" => "", "comments-0-replies-1-text" => "a new reply"])
        r = post(c, edit, cm_post_data(row...; initial = "1"))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        @test last(order_by(filter(objects(CommentReply); comment_id = comment.id), "id")).text == "a new reply"
        @test length(Juango.outbox) == 3 && cm_never_emailed_wrong_user(t)
        recipients = cm_recipients()
        @test [t.non_subscriber_2.email] in recipients            # (they replied in the thread)
        @test [t.non_subscriber.email] in recipients              # (they made the comment)
        @test [t.subscriber.email] in recipients
        @test Juango.outbox[3].subject == CM_SUBJECT
        @test occursin("  New replies to: \"A test comment\"\n   - \"a new reply\"", Juango.outbox[3].body)
        e = cm_log("wagtail.comments.create_reply")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
        @test e.data["reply"]["id"] != reply.id && e.data["reply"]["text"] == "a new reply"
    end
    cms_block() do
        # test_edit_reply
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.non_subscriber, text = "A test comment", contentpath = "title")
        reply = create(CommentReply; comment = comment, user = t.user, text = "an old reply")
        edit = cm_url("edit"; page_id = t.child.id)
        row = filter!(p -> !startswith(p.first, "comments-0-replies-"), cm_comment_row(; id = string(comment.id)))
        append!(row, ["comments-0-replies-TOTAL_FORMS" => "1", "comments-0-replies-INITIAL_FORMS" => "1", "comments-0-replies-MIN_NUM_FORMS" => "0",
                      "comments-0-replies-MAX_NUM_FORMS" => "", "comments-0-replies-0-id" => string(reply.id), "comments-0-replies-0-text" => "an edited reply"])
        r = post(c, edit, cm_post_data(row...; initial = "1"))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        reply = cm_reload(reply)
        @test reply.text == "an edited reply"
        @test isempty(Juango.outbox)
        e = cm_log("wagtail.comments.edit_reply")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
        @test e.data["reply"]["id"] == reply.id && e.data["reply"]["text"] == "an edited reply"
    end
    cms_block() do
        # test_delete_reply
        c = Client(); t = cm_commenting_setup(c)
        comment = create(Comment; page = t.child, user = t.non_subscriber, text = "A test comment", contentpath = "title")
        reply = create(CommentReply; comment = comment, user = t.user, text = "an old reply")
        edit = cm_url("edit"; page_id = t.child.id)
        row = filter!(p -> !startswith(p.first, "comments-0-replies-"), cm_comment_row(; id = string(comment.id)))
        append!(row, ["comments-0-replies-TOTAL_FORMS" => "1", "comments-0-replies-INITIAL_FORMS" => "1", "comments-0-replies-MIN_NUM_FORMS" => "0",
                      "comments-0-replies-MAX_NUM_FORMS" => "", "comments-0-replies-0-id" => string(reply.id), "comments-0-replies-0-text" => "an old reply",
                      "comments-0-replies-0-DELETE" => "on"])
        r = post(c, edit, cm_post_data(row...; initial = "1"))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        @test !exists(filter(objects(CommentReply); comment_id = comment.id))
        @test isempty(Juango.outbox)
        e = cm_log("wagtail.comments.delete_reply")
        @test e.page_id == t.child.id && e.user_id == t.user.id && e.revision_id == cm_latest_revision(t.child).id
        @test e.data["comment"]["id"] == comment.id && e.data["comment"]["contentpath"] == comment.contentpath && e.data["comment"]["text"] == comment.text
        @test e.data["reply"]["id"] == reply.id && e.data["reply"]["text"] == reply.text
    end
    cms_block() do
        # test_updated_comments_notifications_profile_setting (the subscriber has turned the emails off in their profile)
        c = Client(); t = cm_commenting_setup(c)
        profile = get_user_profile(t.subscriber); profile.updated_comments_notifications = false; save!(profile)
        edit = cm_url("edit"; page_id = t.child.id)
        r = post(c, edit, cm_post_data(cm_comment_row()...))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        @test only(cm_comments(t.child)).text == "A test comment"
        @test isempty(Juango.outbox)                        # (the only subscriber doesn't want them)
    end
    cms_block() do
        # test_updated_comments_notifications_active_users_only
        c = Client(); t = cm_commenting_setup(c)
        t.subscriber.is_active = false; save!(t.subscriber)
        edit = cm_url("edit"; page_id = t.child.id)
        r = post(c, edit, cm_post_data(cm_comment_row()...))
        @test r.status == 302 && Juango.getheader(r, "Location") == edit
        @test only(cm_comments(t.child)).text == "A test comment"
        @test isempty(Juango.outbox)                        # (the subscriber is inactive)
    end
end

@testset "TestCommentOutput" begin
    # (TestCommentOutput's setUp: a published StreamPage with a product block (id 234) under the home page, the superuser logged in.)
    function cm_output_setup(c)
        root_page = get(objects(Page); id = 2)
        p = add_child!(root_page, CM.CmStreamPage(; title = "Hello world!", body = [("product", Dict("name" => "Cuddly toy", "price" => "\$9.95"), "234")]))
        publish!(save_revision!(p))
        (; root_page, child = p, user = cms_login(c))
    end
    cms_block() do
        # test_only_comments_with_valid_paths_are_shown
        c = Client(); t = cm_output_setup(c)
        for (txt, path) in (("A test comment", "title"), ("A comment on a field that doesn't exist", "sillytitle"),
                            ("This is quite expensive", "body.234.price"), ("A comment on a block that doesn't exist", "body.234.colour"))
            create(Comment; user = t.user, page = t.child, text = txt, contentpath = path)
        end
        r = get(c, cm_url("edit"; page_id = t.child.id))
        data = cm_comments_data(text(r))
        @test sort([x["text"] for x in data["comments"]]) == ["A test comment", "This is quite expensive"]
    end
    # (test_comments_with_deep_contentpath_on_custom_fields: Wagtail's CommentableJSONPage has a JSONField subclass with a
    # get_block_by_content_path of its own; Juango's fields aren't subclassed, so only StreamFields have deep content paths)
end

@testset "TestCommentPanel" begin
    # (TestCommentPanel's setUp: two of the fixture's users (Wagtail's 7 and 6), the form of an ObjectList of a CommentPanel for EventPage, and a comment with two replies on the Christmas event.)
    function cm_panel_setup()
        commenting_user, other_user = get(objects(Juango.User); id = 9007), get(objects(Juango.User); id = 9006)
        event_page = specific(get(objects(Page); slug = "christmas"))
        comment = create(Comment; page = event_page, text = "test", user = other_user, contentpath = "location")
        reply_1 = create(CommentReply; comment = comment, text = "reply_1", user = other_user)
        reply_2 = create(CommentReply; comment = comment, text = "reply_2", user = commenting_user)
        object_list = ObjectList([CommentPanel()])
        form(data = nothing) = page_form(CT.EventPage; data = data, instance = event_page, handler = object_list, for_user = commenting_user)
        (; commenting_user, other_user, event_page, comment, reply_1, reply_2, object_list, form)
    end
    mgmt(prefix, total, initial) = Pair{String,String}["$prefix-TOTAL_FORMS" => string(total), "$prefix-INITIAL_FORMS" => string(initial),
                                                       "$prefix-MIN_NUM_FORMS" => "0", "$prefix-MAX_NUM_FORMS" => "1000"]
    cms_block() do
        # test_comments_toggle_enabled
        t = cm_panel_setup()
        @test show_comments_toggle(page_form(CT.EventPage; handler = TabbedInterface([t.object_list]), for_user = t.commenting_user))
        @test !show_comments_toggle(page_form(CT.EventPage; handler = TabbedInterface([ObjectList(JuangoCMS.content_panels(CT.EventPage))]),
                                              for_user = t.commenting_user))
    end
    cms_block(; WAGTAILADMIN_COMMENTS_ENABLED = false) do
        # test_comments_disabled_setting
        @test !any(p -> p isa CommentPanel, JuangoCMS.settings_panels(Page))
        c = Client(); cms_login(c)
        r = get(c, cm_url("edit"; page_id = 3))
        @test r.status == 200
        @test !occursin("data-comments-script", text(r))          # (Wagtail's comments.js)
        @test !show_comments_toggle(page_form(Page))
    end
    cms_block() do
        # test_comments_enabled_setting
        @test any(p -> p isa CommentPanel, JuangoCMS.settings_panels(Page))
        c = Client(); cms_login(c)
        r = get(c, cm_url("edit"; page_id = 3))
        @test r.status == 200
        @test count("data-comments-script", text(r)) == 1
        @test show_comments_toggle(page_form(Page))
    end
    cms_block() do
        # test_context
        t = cm_panel_setup()
        data = serialize_comments(t.form(), t.commenting_user)
        @test data["user"] == string(t.commenting_user.pk)
        @test length(data["comments"]) == 1
        @test data["comments"][1]["user"] == string(t.comment.user_id)
        @test length(data["comments"][1]["replies"]) == 2
        @test data["comments"][1]["replies"][1]["user"] == string(t.reply_1.user_id)
        @test data["comments"][1]["replies"][2]["user"] == string(t.reply_2.user_id)
        @test haskey(data["authors"], string(t.commenting_user.pk)) && haskey(data["authors"], string(t.other_user.pk))
        @test JuangoCMS.comments_json_script(data) isa String     # (json_script doesn't fail)
    end
    cms_block() do
        # test_form
        t = cm_panel_setup()
        form = t.form()
        @test haskey(form.formsets, "comments")
        comments_formset = form.formsets["comments"]
        @test length(comments_formset.forms) == 1
        @test JuangoCMS.comment_form_user(comments_formset.forms[1]) == t.commenting_user
        replies_formset = comments_formset.forms[1].formsets["replies"]
        @test length(replies_formset.forms) == 2
        @test JuangoCMS.comment_form_user(replies_formset.forms[1]) == t.commenting_user
    end
    cms_block() do
        # test_comment_form_validation
        t = cm_panel_setup()
        form = t.form(Dict{String,Any}(mgmt("comments", 2, 1)..., "comments-0-id" => string(t.comment.pk),
                                       "comments-0-text" => "edited text",     # (editing another user's comment)
                                       "comments-0-contentpath" => t.comment.contentpath, mgmt("comments-0-replies", 0, 0)...,
                                       "comments-1-id" => "", "comments-1-text" => "new comment", "comments-1-contentpath" => "new.path",
                                       mgmt("comments-1-replies", 0, 0)...))
        @test !Juango.is_valid(form.formsets["comments"].forms[1])     # (another user's comment can't be edited)
        cf = form.formsets["comments"].forms[2]
        @test Juango.is_valid(cf) && cf.instance.user_id == t.commenting_user.id    # (a new comment is the user's)
        form = t.form(Dict{String,Any}(mgmt("comments", 1, 1)..., "comments-0-id" => string(t.comment.pk), "comments-0-text" => t.comment.text,
                                       "comments-0-contentpath" => t.comment.contentpath, "comments-0-DELETE" => "1",   # (deleting another user's)
                                       mgmt("comments-0-replies", 0, 0)...))
        @test !Juango.is_valid(form.formsets["comments"].forms[1])     # (another user's comment can't be deleted)
    end
    cms_block() do
        # test_users_can_edit_comment_positions
        t = cm_panel_setup()
        form = t.form(Dict{String,Any}(mgmt("comments", 1, 1)..., "comments-0-id" => string(t.comment.pk), "comments-0-text" => t.comment.text,
                                       "comments-0-contentpath" => t.comment.contentpath, "comments-0-position" => "a_new_position",
                                       "comments-0-DELETE" => "", mgmt("comments-0-replies", 0, 0)...))
        @test Juango.is_valid(form.formsets["comments"].forms[1])      # (anyone may move a comment within its field)
    end
    cms_block() do
        # test_comment_resolve
        t = cm_panel_setup()
        form = t.form(Dict{String,Any}(mgmt("comments", 1, 1)..., "comments-0-id" => string(t.comment.pk), "comments-0-text" => t.comment.text,
                                       "comments-0-contentpath" => t.comment.contentpath, "comments-0-resolved" => "1",
                                       mgmt("comments-0-replies", 0, 0)...))
        comment_form = form.formsets["comments"].forms[1]
        t0 = timezone_now()
        @test Juango.is_valid(comment_form)
        save!(comment_form)
        resolved = get(objects(Comment); pk = t.comment.pk)
        @test resolved.resolved_by_id == t.commenting_user.id
        @test cm_within(resolved.resolved_at, t0)
    end
    cms_block() do
        # test_comment_reply_form_validation
        t = cm_panel_setup()
        base = Pair{String,String}[mgmt("comments", 1, 1)..., "comments-0-id" => string(t.comment.pk), "comments-0-text" => t.comment.text,
                                   "comments-0-contentpath" => t.comment.contentpath]
        form = t.form(Dict{String,Any}(base..., mgmt("comments-0-replies", 3, 2)...,
                                       "comments-0-replies-0-id" => string(t.reply_1.pk), "comments-0-replies-0-text" => "edited_text",   # (someone else's)
                                       "comments-0-replies-1-id" => string(t.reply_2.pk), "comments-0-replies-1-text" => "Edited text 2", # (their own)
                                       "comments-0-replies-2-id" => "", "comments-0-replies-2-text" => "New reply"))
        reply_forms = form.formsets["comments"].forms[1].formsets["replies"].forms
        @test !Juango.is_valid(reply_forms[1])          # (another user's reply can't be edited)
        @test Juango.is_valid(reply_forms[2])           # (the user's own can)
        @test Juango.is_valid(reply_forms[3]) && reply_forms[3].instance.user_id == t.commenting_user.id    # (a new reply is the user's)
        form = t.form(Dict{String,Any}(base..., mgmt("comments-0-replies", 2, 2)...,
                                       "comments-0-replies-0-id" => string(t.reply_1.pk), "comments-0-replies-0-text" => t.reply_1.text,
                                       "comments-0-replies-0-DELETE" => "1",       # (deleting someone else's)
                                       "comments-0-replies-1-id" => string(t.reply_2.pk), "comments-0-replies-1-text" => "Edited text 2",
                                       "comments-0-replies-1-DELETE" => "1"))      # (deleting their own)
        reply_forms = form.formsets["comments"].forms[1].formsets["replies"].forms
        @test !Juango.is_valid(reply_forms[1])          # (another user's reply can't be deleted)
        @test Juango.is_valid(reply_forms[2])           # (the user's own can)
    end
end

@testset "TestRevisionDeletion" begin
    # (CommentTestingUtils' and TestRevisionDeletion's setUp: three revisions of the welcome page, a comment made with the first and the third.)
    function cm_revisions_setup()
        page = get(objects(Page); title = "Welcome to the Wagtail test site!")
        page = specific(page)
        revs = [save_revision!(page) for _ in 1:3]
        mk(rev) = create(Comment; page = page, user = first(order_by(objects(Juango.User), "id")), text = "test", contentpath = "title", revision_created = rev)
        (; page, revision_1 = revs[1], revision_2 = revs[2], revision_3 = revs[3], old_comment = mk(revs[1]), new_comment = mk(revs[3]))
    end
    cms_block() do
        # test_deleting_old_revision_moves_comment_revision_created_forwards
        t = cm_revisions_setup()
        delete!(t.revision_1)
        @test cm_reload(t.old_comment).revision_created_id == t.revision_2.id
    end
    cms_block() do
        # test_deleting_most_recent_revision_deletes_created_comments
        t = cm_revisions_setup()
        delete!(t.revision_3)
        @test !exists(filter(objects(Comment); id = t.new_comment.id))
    end
end

# --- inline comments and FieldPanel(disable_comments = true) (#433; Wagtail's comments app has no server tests of them) ----

"The add comment buttons' content paths in a page (fields' and blocks')."
al_comment_buttons(html) = [m.captures[1] for m in eachmatch(r"data-comment-add(?: data-contentpath=\"([^\"]*)\")", html)]
"The new comment template's place choices: `(value, label)` each."
function al_place_options(html)
    t = match(r"<template id=\"id_comments-EMPTY_FORM_TEMPLATE\">(.*?)</template>"s, html).captures[1]
    sel = match(r"<select name=\"comments-__prefix__-contentpath\"[^>]*>(.*?)</select>"s, t)
    sel === nothing ? Tuple{String,String}[] : [(m.captures[1], m.captures[2]) for m in eachmatch(r"<option value=\"([^\"]*)\"[^>]*>([^<]*)</option>", sel.captures[1])]
end

@testset "Inline comments" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        home = get(objects(Page); id = 2)
        sv = Juango.JSON.json([Dict("type" => "heading", "value" => "Big news", "id" => "h1"),
                               Dict("type" => "paragraph", "value" => "<p>Some words</p>", "id" => "p1")])
        page = add_child!(home, AlInlineCommentTests.AlCommentPage(; title = "Commentable", slug = "commentable", intro = "Intro",
                                                                   body = "<p>Hello brave new world</p>", secret = "s", stream = sv))
        edit = cm_url("edit"; page_id = page.id)
        h = text(get(c, edit))
        # (the fields' and the stream's top-level blocks' add comment buttons: not the field with disable_comments, nor the
        # stream as a whole; the rich text's button takes the selected passage)
        # (then the promote and settings tabs' fields)
        @test al_comment_buttons(h)[1:5] == ["title", "intro", "body", "stream.h1", "stream.p1"]
        @test "slug" in al_comment_buttons(h) && !("secret" in al_comment_buttons(h)) && !("stream" in al_comment_buttons(h))
        @test occursin("data-comment-add data-contentpath=\"body\" data-comment-richtext", h)
        @test !occursin("data-contentpath=\"intro\" data-comment-richtext", h)
        @test occursin("class=\"button button-small button-secondary block-comment-button\" data-comment-add data-contentpath=\"stream.h1\"", h)
        # (the panel's choices of a place for a new comment: the same)
        @test al_place_options(h)[1:5] == [("title", "Title"), ("intro", "Intro"), ("body", "Body"), ("stream.h1", "Stream › Heading"), ("stream.p1", "Stream › Paragraph")]
        @test !any(o -> o[1] in ("secret", "stream"), al_place_options(h))

        # (comments on a block and on a rich text's passage show where they are)
        create(Comment; page = page, user = user, text = "On the heading", contentpath = "stream.h1")
        create(Comment; page = page, user = user, text = "On a passage", contentpath = "body", position = "[{\"start\": 6, \"end\": 11}]")
        create(Comment; page = page, user = user, text = "Passage gone", contentpath = "body", position = "[{\"start\": 60, \"end\": 70}]")
        create(Comment; page = page, user = user, text = "On a gone block", contentpath = "stream.gone")
        h = text(get(c, edit))
        @test occursin("<em>Stream › Heading</em>", h)
        @test occursin("<blockquote class=\"comment-quote\">brave</blockquote>", h)
        @test count("comment-quote", h) == 1
        @test sort([x["text"] for x in cm_comments_data(h)["comments"]]) == ["On a passage", "On the heading", "Passage gone"]
        # (the helpers)
        p = get(objects(AlInlineCommentTests.AlCommentPage); id = page.id)
        @test JuangoCMS.comment_quote(p, "body", "[{\"start\": 0, \"end\": 5}]") == "Hello"
        @test JuangoCMS.comment_quote(p, "stream.p1", "[{\"start\": 5, \"end\": 10}]") == "words"
        @test JuangoCMS.comment_quote(p, "body", "") === nothing && JuangoCMS.comment_quote(p, "body", "not json") === nothing
        @test JuangoCMS.comment_place_label(p, Dict("stream" => "Stream"), "stream.p1") == "Stream › Paragraph"

        # (a new comment on a passage, posted as the editor's button makes it)
        d = Dict{String,Any}("title" => "Commentable", "slug" => "commentable", "intro" => "Intro", "body" => "<p>Hello brave new world</p>",
                             "secret" => "s", "stream-count" => "2",
                             "stream-0-type" => "heading", "stream-0-deleted" => "", "stream-0-order" => "0", "stream-0-id" => "h1", "stream-0-value" => "Big news",
                             "stream-1-type" => "paragraph", "stream-1-deleted" => "", "stream-1-order" => "1", "stream-1-id" => "p1", "stream-1-value" => "<p>Some words</p>",
                             "comments-TOTAL_FORMS" => "5", "comments-INITIAL_FORMS" => "4", "comments-MIN_NUM_FORMS" => "0", "comments-MAX_NUM_FORMS" => "")
        for (i, cm) in enumerate(sort(cm_comments(page); by = x -> x.pk)[1:3])
            k = "comments-$(i - 1)"
            merge!(d, Dict(k * "-id" => string(cm.pk), k * "-contentpath" => cm.contentpath, k * "-text" => cm.text, k * "-position" => cm.position,
                           k * "-replies-TOTAL_FORMS" => "0", k * "-replies-INITIAL_FORMS" => "0", k * "-replies-MIN_NUM_FORMS" => "0", k * "-replies-MAX_NUM_FORMS" => ""))
        end
        d["comments-INITIAL_FORMS"] = "3"; d["comments-TOTAL_FORMS"] = "4"
        merge!(d, Dict("comments-3-id" => "", "comments-3-contentpath" => "body", "comments-3-text" => "Brave?", "comments-3-position" => "[{\"start\":6,\"end\":11}]",
                       "comments-3-replies-TOTAL_FORMS" => "0", "comments-3-replies-INITIAL_FORMS" => "0", "comments-3-replies-MIN_NUM_FORMS" => "0", "comments-3-replies-MAX_NUM_FORMS" => ""))
        r = post(c, edit, d)
        @test r.status == 302
        new = get(objects(Comment); text = "Brave?")
        @test new.contentpath == "body" && new.position == "[{\"start\":6,\"end\":11}]"
    end
    # (FieldPanel's disable_comments, as Wagtail's comments_enabled: a stream's off unless asked; read-only fields' on)
    cms_block() do
        f = JuangoCMS.page_form(AlInlineCommentTests.AlCommentPage)
        @test JuangoCMS.field_comments_enabled(FieldPanel(:intro), f)
        @test !JuangoCMS.field_comments_enabled(FieldPanel(:intro; disable_comments = true), f)
        @test !JuangoCMS.field_comments_enabled(FieldPanel(:stream), f)
        @test JuangoCMS.field_comments_enabled(FieldPanel(:stream; disable_comments = false), f)
        @test JuangoCMS.field_comments_enabled(FieldPanel(:intro; read_only = true), f)
    end
end
