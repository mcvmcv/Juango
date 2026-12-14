# Leftovers of the editor (#439): a RichText value saved in a RichTextField (it failed on MySQL), comments on nested
# blocks and on passages of rich-text blocks, and Gravatar (wagtail/users/tests/test_utils.py's TestGravatar,
# wagtail/admin/tests/test_templatetags.py's TestAvatarTemplateTag). The rest of #439's are tested with their kind:
# a task's own workflow lock (TestCustomWorkflowLockOnTask) in cms_workflows_admin.jl and cms_workflows_snippets.jl, the
# userbar's edit link on previews there too, and the listing buttons' classes and CustomButton in cms_users.jl.
# Helpers are named pv_.
# julia --project=test lib/JuangoCMS/test/cms_editor_extras.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module PvEditorTests
using Juango, JuangoCMS
"A model with a rich text field (the RichText value's bug)."
@model struct PvRichNote
    body = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_pv_richnote")
end
"A page with blocks in blocks: a struct with a rich text, a list, and a stream in the stream."
@model struct PvNestedCommentPage <: Page
    stream = StreamField([:product => StructBlock([:name => CharBlock(), :description => RichTextBlock()]),
                          :tags => ListBlock(CharBlock()),
                          :section => StreamBlock([:heading => CharBlock(), :paragraph => RichTextBlock()])]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_pv_nestedcommentpage", verbose_name = "nested comment page")
end
JuangoCMS.content_panels(::Type{PvNestedCommentPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:stream; disable_comments = false)]
end # module PvEditorTests

redirect_stdout(devnull) do
    ms = Any[PvEditorTests.PvRichNote, PvEditorTests.PvNestedCommentPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
push!(CMS_EXTRA_TYPES, PvEditorTests.PvNestedCommentPage)

@testset "RichTextField takes a RichText value" begin
    cms_block(; fixture = false) do
        T = PvEditorTests.PvRichNote
        # (saved: its stored HTML, not the front-end HTML it shows as)
        n = create(T; body = RichText("<p>Hello <a linktype=\"page\" id=\"1\">world</a></p>"))
        @test get(objects(T); pk = n.pk).body == "<p>Hello <a linktype=\"page\" id=\"1\">world</a></p>"
        n.body = RichText("<p>Changed</p>")
        save!(n)
        @test get(objects(T); pk = n.pk).body == "<p>Changed</p>"
        # (looked up by one)
        @test count(filter(objects(T); body = RichText("<p>Changed</p>"))) == 1
        @test count(filter(objects(T); body__contains = "Changed")) == 1
        # (a string still works)
        n.body = "<p>Plain</p>"
        save!(n)
        @test get(objects(T); pk = n.pk).body == "<p>Plain</p>"
    end
end

"The add comment buttons' content paths, with whether each takes a rich text's passage."
pv_comment_buttons(html) = [(m.captures[1], m.captures[2] !== nothing) for m in eachmatch(r"data-comment-add data-contentpath=\"([^\"]*)\"( data-comment-richtext)?", html)]
"The editor's `#comments-data`."
pv_comments_data(html) = Juango.JSON.parse(match(r"<script id=\"comments-data\" type=\"application/json\">(.*?)</script>"s, html).captures[1])
"The new comment template's place choices: `(value, label)` each."
function pv_place_options(html)
    t = match(r"<template id=\"id_comments-EMPTY_FORM_TEMPLATE\">(.*?)</template>"s, html).captures[1]
    sel = match(r"<select name=\"comments-__prefix__-contentpath\"[^>]*>(.*?)</select>"s, t)
    sel === nothing ? Tuple{String,String}[] : [(m.captures[1], m.captures[2]) for m in eachmatch(r"<option value=\"([^\"]*)\"[^>]*>([^<]*)</option>", sel.captures[1])]
end

@testset "Comments on nested blocks" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        sv = Juango.JSON.json([
            Dict("type" => "product", "id" => "pr", "value" => Dict("name" => "Cuddly toy", "description" => "<p>Soft and warm</p>")),
            Dict("type" => "tags", "id" => "tg", "value" => [Dict("type" => "item", "value" => "red", "id" => "t1"), Dict("type" => "item", "value" => "blue", "id" => "t2")]),
            Dict("type" => "section", "id" => "sc", "value" => [Dict("type" => "heading", "value" => "Intro", "id" => "s1"),
                                                                Dict("type" => "paragraph", "value" => "<p>Some long words</p>", "id" => "s2")])])
        page = add_child!(page_at("/home/"), PvEditorTests.PvNestedCommentPage(; title = "Nested", slug = "nested", stream = sv))
        edit = reverse_url("cmsadmin:edit"; page_id = page.id)
        h = text(get(c, edit))
        # (a button on every block, down to the nested ones; the rich text blocks' take a passage)
        bs = pv_comment_buttons(h)
        for b in [("stream.pr", false), ("stream.pr.name", false), ("stream.pr.description", true), ("stream.tg", false), ("stream.tg.t1", false),
                  ("stream.tg.t2", false), ("stream.sc", false), ("stream.sc.s1", false), ("stream.sc.s2", true)]
            @test b in bs
        end
        # (none in the templates of new blocks: they have no ids yet)
        @test !any(b -> occursin("__", b[1]), bs)
        # (the panel's places)
        opts = pv_place_options(h)
        for o in [("stream.pr", "Stream › Product"), ("stream.pr.description", "Stream › Product › Description"),
                  ("stream.sc.s2", "Stream › Section › Paragraph")]
            @test o in opts
        end
        @test any(o -> o[1] == "stream.tg.t2" && startswith(o[2], "Stream › Tags"), opts)
        # (comments on nested blocks and a rich text block's passage show where they are, and the passage)
        create(Comment; page = page, user = user, text = "Too soft", contentpath = "stream.pr.description", position = "[{\"start\": 0, \"end\": 4}]")
        create(Comment; page = page, user = user, text = "Long?", contentpath = "stream.sc.s2", position = "[{\"start\": 5, \"end\": 9}]")
        create(Comment; page = page, user = user, text = "Blue?", contentpath = "stream.tg.t2")
        create(Comment; page = page, user = user, text = "Gone", contentpath = "stream.tg.t9")
        h = text(get(c, edit))
        @test occursin("<em>Stream › Product › Description</em>", h)
        @test occursin("<blockquote class=\"comment-quote\">Soft</blockquote>", h)
        @test occursin("<blockquote class=\"comment-quote\">long</blockquote>", h)
        @test occursin("<em>Stream › Tags", h)
        @test sort([x["text"] for x in pv_comments_data(h)["comments"]]) == ["Blue?", "Long?", "Too soft"]
    end
end

# --- Gravatar (TestGravatar, TestAvatarTemplateTag) -------------------------------------------------------------------------

@testset "TestGravatar" begin
    h = "76ebd6fecabc982c205dd056e8f0415a"
    e = "something@example.com"
    # test_gravatar_default
    @test get_gravatar_url(e) == "//www.gravatar.com/avatar/$h?d=mp&s=100"
    # test_gravatar_custom_size (the size doubled)
    @test get_gravatar_url(e; size = 100) == "//www.gravatar.com/avatar/$h?d=mp&s=200"
    # (the email's case doesn't matter)
    @test get_gravatar_url("Something@Example.com") == get_gravatar_url(e)
    # test_gravatar_params_that_overlap
    override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = "https://robohash.org/avatar?d=robohash&s=200") do
        @test get_gravatar_url(e; size = 80) == "https://robohash.org/avatar/$h?d=robohash&s=160"
    end
    # test_gravatar_params_that_dont_overlap
    override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = "https://robohash.org/avatar?f=y") do
        @test get_gravatar_url(e) == "https://robohash.org/avatar/$h?d=mp&f=y&s=100"
    end
    # test_gravatar_query_params_override_default_params
    override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = "https://robohash.org/avatar?d=robohash&f=y") do
        @test get_gravatar_url(e; default_params = ["d" => "monsterid"]) == "https://robohash.org/avatar/$h?d=robohash&f=y&s=100"
    end
    # test_gravatar_trailing_slash, test_gravatar_no_trailing_slash, test_gravatar_trailing_question_mark
    for url in ("https://robohash.org/avatar/", "https://robohash.org/avatar", "https://robohash.org/avatar?")
        override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = url) do
            @test get_gravatar_url(e) == "https://robohash.org/avatar/$h?d=mp&s=100"
        end
    end
    # (no email, no provider: none)
    @test get_gravatar_url("") === nothing && get_gravatar_url(nothing) === nothing
    override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = nothing) do
        @test get_gravatar_url(e) === nothing
    end
end

@testset "TestAvatarTemplateTag" begin
    cms_block(; fixture = false) do
        test_user = create(Juango.User; username = "pv_testuser", email = "testuser@email.com", is_active = true)
        # test_use_gravatar_by_default
        @test occursin("www.gravatar.com", user_avatar_url(test_user))
        @test endswith(user_avatar_url(test_user; size = 25), "s=50")
        # test_skip_gravatar_if_no_email
        test_user.email = ""
        @test occursin("default-user-avatar", user_avatar_url(test_user))
        test_user.email = "testuser@email.com"
        # test_custom_gravatar_provider
        override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = "https://robohash.org") do
            @test occursin("robohash.org", user_avatar_url(test_user))
        end
        # test_disable_gravatar
        override_settings(; WAGTAIL_GRAVATAR_PROVIDER_URL = nothing) do
            url = user_avatar_url(test_user)
            @test occursin("default-user-avatar", url) && url == Juango.static_url("juangocms/images/default-user-avatar.png")
        end
        # (the default picture is a static file of the CMS app)
        @test isfile(joinpath(dirname(pathof(JuangoCMS)), "..", "static", "juangocms", "images", "default-user-avatar.png"))
        # (test_uploaded_avatar: cms_account.jl's profile picture test)
        # (the get_avatar_url hook goes first, with the size; a hook returning nothing is passed over)
        with_hook("get_avatar_url", (u, size) -> nothing) do
            with_hook("get_avatar_url", (u, size) -> "/avatars/$(u.username)-$size.png") do
                @test user_avatar_url(test_user; size = 30) == "/avatars/pv_testuser-30.png"
            end
        end
        # (gravatar_only: not the hook's? Wagtail's hooks still go first)
        @test occursin("gravatar", user_avatar_url(test_user; gravatar_only = true))
    end
end
