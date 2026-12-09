# The editor's parts below its views, with Wagtail's own tests ported: the rich text editor's HTML cleaning
# (wagtail/tests/test_whitelist.py, wagtail/admin/tests/test_dbwhitelister.py) and page permissions
# (wagtail/tests/test_page_permissions.py), on Wagtail's test fixture with its users and groups.
# julia --project=test lib/JuangoCMS/test/cms_editor.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsEditorTests
using Juango, JuangoCMS
import ..CmsTests: MTIBasePage
@model struct NoCreatableSubpageTypesPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_nocreatablesubpagetypespage", subpage_types = [MTIBasePage])
end
@model struct NoSubpageTypesPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_nosubpagetypespage", subpage_types = [])
end
end # module CmsEditorTests
const ET = CmsEditorTests

redirect_stdout(devnull) do
    ms = Any[ET.NoCreatableSubpageTypesPage, ET.NoSubpageTypesPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

const JC = JuangoCMS
"A fresh parse of `html` and the first tag named `name` in it (Wagtail's `soup.<name>`)."
function soup_tag(html, name)
    doc = JC.parse_html_tree(html)
    find(n) = n isa JC.HTag && n.name == name ? n :
              n isa JC.HTag ? (for c in n.children; r = find(c); r === nothing || return r; end; nothing) : nothing
    doc, find(doc)
end
"Two HTML strings with the same tree, as Wagtail's assertHtmlEqual: attributes in any order."
function html_equal(a, b)
    norm(n::JC.HText) = n.text
    norm(n::JC.HTag) = (n.name, sort(n.attrs; by = first), [norm(c) for c in n.children])
    norm(JC.parse_html_tree(a)) == norm(JC.parse_html_tree(b))
end

# --- test_whitelist.py ---------------------------------------------------------------------------------------------

@testset "wagtail test_whitelist: TestCheckUrl" begin
    for scheme in ["", "http", "https", "ftp", "mailto", "tel"]                          # test_allowed_url_schemes
        @test JC.check_url(scheme * "://www.example.com") !== nothing
    end
    @test JC.check_url("invalid://url") === nothing                                       # test_disallowed_url_scheme
    @test JC.check_url("jav\tascript:alert('XSS')") === nothing                          # test_crafty_disallowed_url_scheme
end

@testset "wagtail test_whitelist: TestAttributeRule" begin
    rule_of(d) = (t = soup_tag("<b foo=\"bar\">baz</b>", "b")[2]; JC.attribute_rule(Dict{String,Any}(d))(t); JC.node_html(t))
    @test rule_of(["snowman" => "barbecue"]) == "<b>baz</b>"                              # test_no_rule_for_attr
    @test rule_of(["foo" => true]) == "<b foo=\"bar\">baz</b>"                           # test_rule_true_for_attr
    @test rule_of(["foo" => false]) == "<b>baz</b>"                                       # test_rule_false_for_attr
    @test rule_of(["foo" => length]) == "<b foo=\"3\">baz</b>"                           # test_callable_called_on_attr
    @test rule_of(["foo" => x -> nothing]) == "<b>baz</b>"                                # test_callable_returns_None
    t = soup_tag("<b foo=\"bar\" baz=\"quux\" snowman=\"barbecue\"></b>", "b")[2]          # test_allow_without_attributes
    JC.allow_without_attributes(t)
    @test JC.node_html(t) == "<b></b>"
end

@testset "wagtail test_whitelist: TestWhitelister" begin
    w = JC.Whitelister()
    doc, foo = soup_tag("<foo><bar>baz</bar>quux</foo>", "foo")                            # test_clean_unknown_node
    JC.clean_unknown_node!(w, doc, foo.children[1])
    @test JC.node_html(foo) == "<foo>quux</foo>"
    doc, b = soup_tag("<b><b class=\"delete me\">foo</b></b>", "b")                        # test_clean_tag_node_cleans_nested_recognised_node
    JC.clean_tag_node!(w, b, b)
    @test JC.node_html(b) == "<b><b>foo</b></b>"
    doc, b = soup_tag("<b><foo>bar</foo></b>", "b")                                        # test_clean_tag_node_disallows_nested_unrecognised_node
    JC.clean_tag_node!(w, b, b)
    @test JC.node_html(b) == "<b>bar</b>"
    doc, b = soup_tag("<b>bar</b>", "b")                                                   # test_clean_string_node_does_nothing
    s = b.children[1]
    JC.clean_string_node!(w, s, s)
    @test JC.node_html(s) == "bar"
    JC.clean_node!(w, s, s)                                                                # test_clean_node_does_not_change_navigable_strings
    @test JC.node_html(s) == "bar"
    @test JC.clean_html(w, "<b foo=\"bar\">snowman <barbecue>Yorkshire</barbecue></b>") == "<b>snowman Yorkshire</b>"   # test_clean
    @test JC.clean_html(w, "<b>snowman Yorkshire<!--[if gte mso 10]>MS word junk<![endif]--></b>") == "<b>snowman Yorkshire</b>"   # test_clean_comments
    @test JC.clean_html(w, "<img alt=\"Arthur &quot;two sheds&quot; Jackson\" sheds=\"2\">") ==                      # test_quoting
          "<img alt=\"Arthur &quot;two sheds&quot; Jackson\"/>"
end

# --- test_dbwhitelister.py -----------------------------------------------------------------------------------------

@testset "wagtail test_dbwhitelister: TestDbWhitelisterMethods" begin
    w = JC.EditorHTMLConverter().whitelister
    doc, div = soup_tag("<div>foo</div>", "div")                                           # test_clean_tag_node_div
    @test div.name == "div"
    JC.clean_tag_node!(w, doc, div)
    @test div.name == "p"
    doc, p = soup_tag("<p><a data-embedtype=\"image\" data-id=1 data-format=\"left\" data-alt=\"bar\" irrelevant=\"baz\">foo</a></p>", "p")
    JC.clean_tag_node!(w, doc, p)                                                          # test_clean_tag_node_with_data_embedtype
    @test JC.node_html(p) == "<p><embed alt=\"bar\" embedtype=\"image\" format=\"left\" id=\"1\"/></p>"
    doc, a = soup_tag("<a data-linktype=\"document\" data-id=\"1\" irrelevant=\"baz\">foo</a>", "a")
    JC.clean_tag_node!(w, doc, a)                                                          # test_clean_tag_node_with_data_linktype
    @test JC.node_html(a) == "<a id=\"1\" linktype=\"document\">foo</a>"
    doc, a = soup_tag("<a irrelevant=\"baz\">foo</a>", "a")                                 # test_clean_tag_node
    JC.clean_tag_node!(w, doc, a)
    @test JC.node_html(a) == "<a>foo</a>"
end

@testset "wagtail test_dbwhitelister: TestDbWhitelister" begin
    w = JC.EditorHTMLConverter().whitelister
    clean(h) = JC.clean_html(w, h)
    @test html_equal(clean("<p>Look at the <a data-linktype=\"page\" data-id=\"2\" href=\"/\">lovely homepage</a> of my <a href=\"http://wagtail.org/\">Wagtail</a> site</p>"),
                     "<p>Look at the <a linktype=\"page\" id=\"2\">lovely homepage</a> of my <a href=\"http://wagtail.org/\">Wagtail</a> site</p>")   # test_page_link_is_rewritten
    @test html_equal(clean("<p>Nothing to <!-- x --><img src=\"x\" onerror=\"alert(document.domain)\"> see here</p>"),
                     "<p>Nothing to  see here</p>")                                                                           # test_clean_disallowed_tag
    @test html_equal(clean("<p><a data-linktype=\"page\" data-id=\"2\" href=\"/\">Nothing to <!-- x --><img src=\"x\" onerror=\"alert(document.domain)\"> see here</a></p>"),
                     "<p><a linktype=\"page\" id=\"2\">Nothing to  see here</a></p>")                                        # test_clean_disallowed_tag_inside_link
    @test html_equal(clean("<p>Look at our <a data-linktype=\"document\" data-id=\"1\" href=\"/documents/1/brochure.pdf\">horribly oversized brochure</a></p>"),
                     "<p>Look at our <a linktype=\"document\" id=\"1\">horribly oversized brochure</a></p>")                  # test_document_link_is_rewritten
    @test html_equal(clean("<p>OMG look at this picture of a kitten:</p><figure data-embedtype=\"image\" data-id=\"5\" data-format=\"image-with-caption\" data-alt=\"A cute kitten\" class=\"fancy-image\"><img src=\"/media/images/kitten.jpg\" width=\"320\" height=\"200\" alt=\"A cute kitten\" /><figcaption>A kitten, yesterday.</figcaption></figure>"),
                     "<p>OMG look at this picture of a kitten:</p><embed embedtype=\"image\" id=\"5\" format=\"image-with-caption\" alt=\"A cute kitten\" />")   # test_image_embed_is_rewritten
    @test html_equal(clean("<p>OMG look at this video of a kitten: <iframe data-embedtype=\"media\" data-url=\"https://www.youtube.com/watch?v=dQw4w9WgXcQ\" width=\"640\" height=\"480\" src=\"//www.youtube.com/embed/dQw4w9WgXcQ\" frameborder=\"0\" allowfullscreen></iframe></p>"),
                     "<p>OMG look at this video of a kitten: <embed embedtype=\"media\" url=\"https://www.youtube.com/watch?v=dQw4w9WgXcQ\" /></p>")   # test_media_embed_is_rewritten
    @test html_equal(clean("<p>before</p><div class=\"shiny\">OMG <b>look</b> at this <blink>video</blink> of a kitten: <iframe data-embedtype=\"media\" data-url=\"https://www.youtube.com/watch?v=dQw4w9WgXcQ\" width=\"640\" height=\"480\" src=\"//www.youtube.com/embed/dQw4w9WgXcQ\" frameborder=\"0\" allowfullscreen></iframe></div><p>after</p>"),
                     "<p>before</p><p>OMG <b>look</b> at this video of a kitten: <embed embedtype=\"media\" url=\"https://www.youtube.com/watch?v=dQw4w9WgXcQ\" /></p><p>after</p>")   # test_div_conversion
    c = JC.EditorHTMLConverter(["h1", "bold", "link", "something_i_just_made_up"])        # test_whitelist_with_feature_list
    @test html_equal(JC.to_database_format(c, "<h1>this heading is allowed</h1> <h2>but not this one</h2> <p><b>bold</b> <i>italic</i></p><p><a href=\"http://torchbox.com\">external link</a> <a data-linktype=\"page\" data-id=\"2\" href=\"/\">internal link</a></p>"),
                     "<h1>this heading is allowed</h1> but not this one <p><b>bold</b> italic</p><p><a href=\"http://torchbox.com\">external link</a> <a linktype=\"page\" id=\"2\">internal link</a></p>")
end

# --- test_page_permissions.py --------------------------------------------------------------------------------------

pp(page, user) = page_permissions(page, user)
in_qs(qs, page) = exists(filter(qs; id = page.id))
"Wagtail's `GroupPagePermission.objects.filter(group__name = g, permission__codename = c).delete()`."
revoke!(group, codename) = delete!(filter(objects(GroupPagePermission); group__name = group, permission__codename = codename))
"The two pages of test_nonpublisher_page_permissions and others, under the homepage."
function no_subpage_pages()
    home = page_at("/home/")
    (add_child!(home, ET.NoCreatableSubpageTypesPage(; title = "No creatable subpages", slug = "no-creatable-subpages")),
     add_child!(home, ET.NoSubpageTypesPage(; title = "No subpages", slug = "no-subpages")))
end

@testset "wagtail test_page_permissions: TestPagePermission" begin
    cms_block() do                                                                          # test_nonpublisher_page_permissions
        editor = fixture_user("eventeditor")
        homepage = page_at("/home/")
        ncs, ns = no_subpage_pages()
        christmas = spage("/home/events/christmas/")
        unpub = spage("/home/events/tentative-unpublished-event/")
        someone_elses = spage("/home/events/someone-elses-event/")
        board = spage("/home/events/businessy-events/board-meetings/")
        h, n1, n2, c, u, s, b = (pp(p, editor) for p in (homepage, ncs, ns, christmas, unpub, someone_elses, board))
        @test (can_add_subpage(h), can_add_subpage(n1), can_add_subpage(n2)) == (false, false, false)
        @test can_add_subpage(c) && can_add_subpage(u) && can_add_subpage(s)
        @test (can_edit(h), can_edit(n1), can_edit(n2)) == (false, false, false)
        @test can_edit(c) && can_edit(u)
        @test !can_edit(s)                       # (basic 'add' permission doesn't allow editing pages owned by someone else)
        @test (can_delete(h), can_delete(n1), can_delete(n2)) == (false, false, false)
        @test !can_delete(c)                     # (published)
        @test can_delete(u) && !can_delete(s)
        @test !any(can_publish, (h, n1, n2, c, u)) && !any(can_unpublish, (h, n1, n2, c, u))
        @test !any(can_publish_subpage, (h, n1, n2, c, u)) && !any(can_reorder_children, (h, n1, n2, c, u))
        @test (can_move(h), can_move(n1), can_move(n2)) == (false, false, false)
        @test !can_move(c)                       # (that would unpublish it from where it is)
        @test can_move(u) && !can_move(s)
        @test !can_move_to(c, unpub)
        @test can_move_to(u, christmas)
        @test !can_move_to(u, homepage)          # (no permission to create pages there)
        @test !can_move_to(u, unpub)             # (not a child of itself)
        @test !can_move_to(u, board)             # (BusinessSubIndex's subpage_types forbid EventPage)
        @test can_move(b)
        @test !can_move_to(b, christmas)         # (its parent_page_types forbid EventPage)
    end
    cms_block() do                                                                          # test_publisher_page_permissions
        moderator = fixture_user("eventmoderator")
        homepage = page_at("/home/")
        ncs, ns = no_subpage_pages()
        christmas = spage("/home/events/christmas/")
        unpub = spage("/home/events/tentative-unpublished-event/")
        board = spage("/home/events/businessy-events/board-meetings/")
        h, n1, n2, c, u, b = (pp(p, moderator) for p in (homepage, ncs, ns, christmas, unpub, board))
        @test !any(can_add_subpage, (h, n1, n2)) && can_add_subpage(c) && can_add_subpage(u)
        @test !any(can_edit, (h, n1, n2)) && can_edit(c) && can_edit(u)
        @test !any(can_delete, (h, n1, n2))
        @test can_delete(c) && can_delete(u)     # (a published page too: they may publish)
        @test !any(can_publish, (h, n1, n2)) && can_publish(c) && can_publish(u)
        @test !any(can_unpublish, (h, n1)) && can_unpublish(c)
        @test !can_unpublish(u)                  # (it isn't published)
        @test !any(can_publish_subpage, (h, n1, n2)) && can_publish_subpage(c) && can_publish_subpage(u)
        @test !any(can_reorder_children, (h, n1, n2)) && can_reorder_children(c) && can_reorder_children(u)
        @test !any(can_move, (h, n1, n2)) && can_move(c) && can_move(u)
        @test can_move_to(c, unpub) && can_move_to(u, christmas)
        @test !can_move_to(u, homepage) && !can_move_to(u, unpub) && !can_move_to(u, board)
        @test can_move(b) && !can_move_to(b, christmas)
    end
    cms_block() do                                                                          # test_can_add_subpage_if_subpage_max_counts_not_reached
        user = fixture_user("superuser")
        parent = add_child!(page_at("/home/"), CT.SimpleParentPage(; title = "Parent", slug = "parent"))
        @test can_add_subpage(pp(parent, user))
        add_child!(parent, CT.SimpleChildPage(; title = "Child", slug = "child"))           # test_cannot_add_subpage_if_subpage_max_counts_reached
        @test !can_add_subpage(pp(parent, user))
    end
    cms_block() do                                                                          # test_publish_page_permissions_without_edit
        moderator = fixture_user("eventmoderator")
        revoke!("Event moderators", "change_page")
        homepage = page_at("/home/")
        christmas = spage("/home/events/christmas/")
        unpub = spage("/home/events/tentative-unpublished-event/")
        mine = spage("/home/events/someone-elses-event/")                                  # (owned by eventmoderator)
        h, c, u, m = (pp(p, moderator) for p in (homepage, christmas, unpub, mine))
        @test !can_add_subpage(h) && can_add_subpage(c)
        @test !can_edit(c) && can_edit(m)        # (add permission lets them edit their own event)
        @test can_delete(m)                      # (add + publish: their own published page)
        @test !can_delete(c) && !can_delete(u)   # (but not someone else's, even unpublished)
        @test !can_publish(h) && can_publish(c) && can_publish(u)
        @test !can_unpublish(h) && can_unpublish(c) && !can_unpublish(u)
        @test !can_publish_subpage(h) && can_publish_subpage(c) && can_publish_subpage(u)
        @test !can_reorder_children(h) && can_reorder_children(c) && can_reorder_children(u)   # (as publishing: on pages they can't edit too)
        @test !can_move(h) && !can_move(c) && can_move(m)
        @test !can_move_to(m, homepage) && can_move_to(m, unpub)
    end
    cms_block() do                                                                          # test_cannot_bulk_delete_without_permissions
        moderator = fixture_user("eventmoderator")
        events = spage("/home/events/")
        @test !can_delete(pp(events, moderator))
        grant_page_permission!(get(objects(Juango.Group); name = "Event moderators"), events, "bulk_delete")   # test_can_bulk_delete_with_permissions
        @test can_delete(pp(events, reload_user(moderator)))
    end
    cms_block() do                                                                          # test_need_delete_permission_to_bulk_delete
        editor = fixture_user("eventeditor")
        events = spage("/home/events/")
        grant_page_permission!(get(objects(Juango.Group); name = "Event editors"), events, "bulk_delete")
        @test !can_delete(pp(events, editor))
    end
    cms_block() do                                                                          # test_inactive_user_has_no_permissions
        user = fixture_user("inactiveuser")
        christmas = spage("/home/events/christmas/")
        u = pp(spage("/home/events/tentative-unpublished-event/"), user)
        @test !can_add_subpage(u) && !can_edit(u) && !can_delete(u) && !can_publish(u) && !can_unpublish(pp(christmas, user))
        @test !can_publish_subpage(u) && !can_reorder_children(u) && !can_move(u) && !can_move_to(u, christmas)
    end
    cms_block() do                                                                          # test_superuser_has_full_permissions
        user = fixture_user("superuser")
        homepage = spage("/home/")
        ncs, ns = no_subpage_pages()
        root = spage("/")
        unpub = spage("/home/events/tentative-unpublished-event/")
        board = spage("/home/events/businessy-events/board-meetings/")
        h, n1, n2, r, u, b = (pp(p, user) for p in (homepage, ncs, ns, root, unpub, board))
        @test can_add_subpage(h)
        @test !can_add_subpage(n1) && !can_add_subpage(n2)       # (no creatable subpage types; none at all)
        @test can_add_subpage(r)
        @test can_edit(h) && can_edit(n1) && can_edit(n2)
        @test !can_edit(r)                                       # (the root isn't a real page, even to superusers)
        @test can_delete(h) && can_delete(n1) && can_delete(n2) && !can_delete(r)
        @test can_publish(h) && can_publish(n1) && can_publish(n2) && !can_publish(r)
        @test can_unpublish(h) && can_unpublish(n1) && can_unpublish(n2) && !can_unpublish(r) && !can_unpublish(u)
        @test can_publish_subpage(h) && !can_publish_subpage(n1) && !can_publish_subpage(n2) && can_publish_subpage(r)
        @test can_reorder_children(h) && can_reorder_children(n1) && can_reorder_children(n2) && can_reorder_children(r)
        @test can_move(h) && can_move(n1) && can_move(n2) && !can_move(r)
        @test can_move_to(h, root) && !can_move_to(h, unpub)
        @test !can_move_to(u, board)
        @test can_move(b) && !can_move_to(b, unpub)
    end
    cms_block() do
        homepage = page_at("/home/")
        christmas = page_at("/home/events/christmas/")
        unpub = page_at("/home/events/tentative-unpublished-event/")
        someone_elses = page_at("/home/events/someone-elses-event/")
        about = page_at("/home/about-us/")
        editor = fixture_user("eventeditor")                                               # test_editable_pages_for_user_with_add_permission
        editable = pages_user_has_any_permission_for(editor, ["change"])
        publishable = pages_user_has_any_permission_for(editor, ["publish"])
        @test !in_qs(editable, homepage) && in_qs(editable, christmas) && in_qs(editable, unpub) && !in_qs(editable, someone_elses)
        @test user_has_any_page_permission(editor, ["change"])
        @test !any(p -> in_qs(publishable, p), (homepage, christmas, unpub, someone_elses))
        @test !user_has_any_page_permission(editor, ["publish"])
        ex = explorable_pages(editor)                                                      # test_explorable_pages
        @test in_qs(ex, christmas) && in_qs(ex, unpub) && in_qs(ex, someone_elses)
        @test !in_qs(ex, about)
        corporate = fixture_user("corporateeditor")                                        # test_explorable_pages_with_permission_gap_in_hierarchy
        ex = explorable_pages(corporate)
        @test all(p -> in_qs(ex, p), (about, page_at("/home/events/businessy-events/"), page_at("/home/events/")))
        moderator = fixture_user("eventmoderator")                                         # test_editable_pages_for_user_with_edit_permission
        editable = pages_user_has_any_permission_for(moderator, ["change"])
        publishable = pages_user_has_any_permission_for(moderator, ["publish"])
        @test !in_qs(editable, homepage) && all(p -> in_qs(editable, p), (christmas, unpub, someone_elses))
        @test user_has_any_page_permission(moderator, ["change"])
        @test !in_qs(publishable, homepage) && all(p -> in_qs(publishable, p), (christmas, unpub, someone_elses))
        @test user_has_any_page_permission(moderator, ["publish"])
        for name in ("inactiveuser", "admin_only_user")                                    # test_editable_pages_for_inactive_user, _for_non_editing_user
            u = fixture_user(name)
            editable = pages_user_has_any_permission_for(u, ["change"])
            publishable = pages_user_has_any_permission_for(u, ["publish"])
            @test !any(p -> in_qs(editable, p) || in_qs(publishable, p), (homepage, christmas, unpub, someone_elses))
            @test !user_has_any_page_permission(u, ["change"]) && !user_has_any_page_permission(u, ["publish"])
        end
        su = fixture_user("superuser")                                                     # test_editable_pages_for_superuser
        editable = pages_user_has_any_permission_for(su, ["change"])
        publishable = pages_user_has_any_permission_for(su, ["publish"])
        @test all(p -> in_qs(editable, p) && in_qs(publishable, p), (homepage, christmas, unpub, someone_elses))
        @test user_has_any_page_permission(su, ["change"]) && user_has_any_page_permission(su, ["publish"])
    end
    cms_block() do
        christmas = spage("/home/events/christmas/")
        locked = spage("/home/my-locked-page/")
        su = fixture_user("superuser")                                                     # test_lock_page_for_superuser
        @test can_lock(pp(christmas, su)) && can_unlock(pp(christmas, su))
        @test !can_unpublish(pp(locked, su))                     # (locked pages can't be unpublished)
        moderator = fixture_user("eventmoderator")                                         # test_lock_page_for_moderator
        @test can_lock(pp(christmas, moderator)) && can_unlock(pp(christmas, moderator))
        for name in ("eventeditor", "admin_only_user")                                     # test_lock_page_for_editor, _for_non_editing_user
            u = fixture_user(name)
            @test !can_lock(pp(christmas, u)) && !can_unlock(pp(christmas, u))
        end
        @test !page_locked(pp(christmas, moderator))                                       # test_page_locked_for_unlocked_page
        grant_page_permission!(get(objects(Juango.Group); name = "Event editors"), christmas, "lock")   # test_lock_page_for_editor_with_lock_permission
        editor = fixture_user("eventeditor")
        @test can_lock(pp(christmas, editor)) && !can_unlock(pp(christmas, editor))
        revoke!("Event moderators", "unlock_page")                                         # test_lock_page_for_moderator_without_unlock_permission
        moderator = reload_user(moderator)
        @test can_lock(pp(christmas, moderator)) && !can_unlock(pp(christmas, moderator))
        christmas.locked = true                                                            # test_lock_page_for_moderator_whole_locked_page_without_unlock_permission
        christmas.locked_by = moderator
        christmas.locked_at = timezone_now()
        save!(christmas)
        @test can_lock(pp(christmas, moderator)) && can_unlock(pp(christmas, moderator))  # (they locked it themselves)
        @test !page_locked(pp(christmas, moderator))                                       # test_page_locked_for_locked_page
        @test page_locked(pp(christmas, fixture_user("eventeditor")))
        override_settings(; WAGTAILADMIN_GLOBAL_EDIT_LOCK = true) do                       # test_page_locked_for_locked_page_with_global_lock_enabled
            @test page_locked(pp(christmas, moderator))
            @test page_locked(pp(christmas, fixture_user("eventeditor")))
        end
    end
end

@testset "wagtail test_page_permissions: TestPagePermissionTesterCanCopyTo" begin
    cms_block() do
        board = spage("/home/events/businessy-events/board-meetings/")
        event = spage("/home/events/christmas/")
        singleton = add_child!(page_at("/home/"), CT.SingletonPageViaMaxCount(; title = "there can be only one"))
        copyable(u) = Tuple(can_copy_to(pp(p, u), get_parent(p)) for p in (event, board, singleton))
        @test copyable(fixture_user("inactiveuser")) == (false, false, false)             # test_inactive_user_cannot_copy_any_pages
        @test copyable(fixture_user("admin_only_user")) == (false, false, false)          # test_no_permissions_admin_cannot_copy_any_pages
        @test copyable(fixture_user("eventmoderator")) == (true, true, false)             # test_event_moderator_cannot_copy_a_singleton_page
        @test copyable(fixture_user("superuser")) == (true, true, false)                  # test_not_even_a_superuser_can_copy_a_singleton_page
    end
end

# --- the blocks' form data (test_blocks.py's value_from_datadict and value_omitted_from_data tests) -----------------

"Wagtail's ListBlock/StreamBlock test post data: `n` children, `order(i)`, with `kw(i)` more fields each."
function seq_post(prefix, n; order = i -> i, kw = i -> Dict{String,String}())
    d = Dict{String,String}("$prefix-count" => string(n))
    for i in 0:(n - 1)
        d["$prefix-$i-deleted"] = ""
        d["$prefix-$i-order"] = string(order(i))
        for (k, v) in kw(i)
            d["$prefix-$i-$k"] = v
        end
    end
    d
end

@testset "wagtail test_blocks: form data" begin
    b = RawHTMLBlock()                                                                      # TestRawHTMLBlock.test_form_response
    r = value_from_datadict(b, Dict("rawhtml" => "<blink>BÖÖM</blink>"), Dict(), "rawhtml")
    @test r isa SafeString && r.s == "<blink>BÖÖM</blink>"
    @test !value_omitted_from_data(b, Dict("rawhtml" => "ohai"), Dict(), "rawhtml")       # test_value_omitted_from_data
    @test !value_omitted_from_data(b, Dict("rawhtml" => ""), Dict(), "rawhtml")
    @test value_omitted_from_data(b, Dict("nothing-here" => "nope"), Dict(), "rawhtml")

    b = StructBlock([:title => CharBlock(), :link => URLBlock()])                         # TestStructBlock.test_value_from_datadict
    sv = value_from_datadict(b, Dict("mylink-title" => "Torchbox", "mylink-link" => "http://www.torchbox.com"), Dict(), "mylink")
    @test sv isa StructValue && sv["title"] == "Torchbox" && sv["link"] == "http://www.torchbox.com"
    @test !value_omitted_from_data(b, Dict("mylink-title" => "Torchbox"), Dict(), "mylink")   # test_value_omitted_from_data
    @test value_omitted_from_data(b, Dict("nothing-here" => "nope"), Dict(), "mylink")

    b = ListBlock(CharBlock())                                                             # TestListBlock.test_value_omitted_from_data
    @test !value_omitted_from_data(b, Dict("mylist-count" => "0"), Dict(), "mylist")
    @test !value_omitted_from_data(b, Dict("mylist-count" => "1", "mylist-0-value" => "hello", "mylist-0-deleted" => "", "mylist-0-order" => "0"), Dict(), "mylist")
    @test value_omitted_from_data(b, Dict("nothing-here" => "nope"), Dict(), "mylist")
    items(i) = Dict("value" => "item $i", "id" => "0000000$i")
    lv = value_from_datadict(b, seq_post("shoppinglist", 3; kw = items), Dict(), "shoppinglist")   # test_id_from_form_submission_is_preserved
    @test bound_blocks(lv)[2].value == "item 1" && bound_blocks(lv)[2].id == "00000001"
    lv = value_from_datadict(b, seq_post("shoppinglist", 3; order = i -> 2 - i, kw = items), Dict(), "shoppinglist")   # test_ordering_in_form_submission_uses_order_field
    @test lv[3] == "item 0"
    lv = value_from_datadict(b, seq_post("shoppinglist", 12; kw = items), Dict(), "shoppinglist")  # test_ordering_in_form_submission_is_numeric
    @test lv[3] == "item 2"

    b = StreamBlock([:heading => CharBlock()])                                             # TestStreamBlock.test_value_omitted_from_data
    @test !value_omitted_from_data(b, Dict("mystream-count" => "0"), Dict(), "mystream")
    @test !value_omitted_from_data(b, Dict("mystream-count" => "1", "mystream-0-type" => "heading", "mystream-0-value" => "hello",
                                           "mystream-0-deleted" => "", "mystream-0-order" => "0"), Dict(), "mystream")
    @test value_omitted_from_data(b, Dict("nothing-here" => "nope"), Dict(), "mystream")
    article = StreamBlock([:heading => CharBlock(), :paragraph => CharBlock()])
    v = value_from_datadict(article, seq_post("article", 3; order = i -> 2 - i, kw = i -> Dict("type" => "heading", "value" => "heading $i", "id" => "000$i")),
                            Dict(), "article")                                             # test_ordering_in_form_submission_uses_order_field
    @test v[3].value == "heading 0" && v[3].id == "0000"
    v = value_from_datadict(article, seq_post("article", 12; kw = i -> Dict("type" => "heading", "value" => "heading $i")), Dict(), "article")
    @test v[3].value == "heading 2"                                                       # test_ordering_in_form_submission_is_numeric
    v = value_from_datadict(article, Dict("foo-count" => "3",                             # test_value_from_datadict
        "foo-0-deleted" => "", "foo-0-order" => "2", "foo-0-type" => "heading", "foo-0-id" => "0000", "foo-0-value" => "this is my heading",
        "foo-1-deleted" => "1", "foo-1-order" => "1", "foo-1-type" => "heading", "foo-1-id" => "0001", "foo-1-value" => "a deleted heading",
        "foo-2-deleted" => "", "foo-2-order" => "0", "foo-2-type" => "paragraph", "foo-2-id" => "", "foo-2-value" => "<p>this is a paragraph</p>"),
        Dict(), "foo")
    @test length(v) == 2
    # (an empty id is `nothing` here, Wagtail's ""; a new id is given when the stream is saved, as Wagtail's)
    @test block_type(v[1]) == "paragraph" && something(v[1].id, "") == "" && v[1].value == "<p>this is a paragraph</p>"
    @test block_type(v[2]) == "heading" && v[2].id == "0000" && v[2].value == "this is my heading"

    cms_block() do                                                                          # TestPageChooserBlock.test_form_response
        b = PageChooserBlock()
        christmas = get(objects(Page); slug = "christmas")
        @test value_from_datadict(b, Dict("page" => string(christmas.id)), Dict(), "page") == christmas
        @test value_from_datadict(b, Dict("page" => ""), Dict(), "page") === nothing
    end

    # (rich text from the editor: its HTML cleaned for the database, as Wagtail's DraftailRichTextArea/HalloRichTextArea)
    rt = value_from_datadict(RichTextBlock(), Dict("body" => "<p>Hello <b onclick=\"x\">there</b> <a data-linktype=\"page\" data-id=\"3\" href=\"/x/\">link</a><script>bad()</script></p>"),
                             Dict(), "body")
    @test rt isa RichText && rt.source == "<p>Hello <b>there</b> <a id=\"3\" linktype=\"page\">link</a>bad()</p>"
end
