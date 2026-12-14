# The editor's views, with Wagtail's own tests ported (wagtail/admin/tests/pages/: test_create_page.py, test_edit_page.py,
# test_explorer_view.py, test_delete_page.py, test_unpublish_page.py, test_page_locking.py, test_move_page.py,
# test_reorder_page.py, test_copy_page.py, test_revisions.py, test_view_draft.py, test_preview.py), on Wagtail's test
# fixture. Wagtail's tests of its own markup (CSS classes, Stimulus attributes) and of what isn't in the editor yet
# (workflows, comments, file fields, InlinePanel) are left out, autosave's JSON responses are in cms_autosave.jl; the locale ones are in cms_translations_admin.jl. The alias tests
# (test_convert_alias.py, and those of test_edit_page.py and test_copy_page.py) are in cms_aliases.jl, the privacy ones
# (test_privacy.py, and test_create_page.py's default privacy) in cms_privacy.jl.
# julia --project=test lib/JuangoCMS/test/cms_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsAdminTests
using Juango, JuangoCMS
@model struct RequiredDatePage <: Page
    deadline = DateField()
    Meta(app_label = "cmstests", table = "cmstests_requireddatepage")
end
const ADMIN_STREAM_BLOCKS = [:text => CharBlock(), :rich_text => RichTextBlock(),
                             :product => StructBlock([:name => CharBlock(), :price => CharBlock()]), :raw_html => RawHTMLBlock(),
                             :books => StreamBlock([:title => CharBlock(), :author => CharBlock()]),
                             :title_list => ListBlock(CharBlock()), :image_with_alt => ImageBlock()]
@model struct AdminStreamPage <: Page
    body = StreamField(ADMIN_STREAM_BLOCKS)
    Meta(app_label = "cmstests", table = "cmstests_adminstreampage")
end
end # module CmsAdminTests
const AT = CmsAdminTests

redirect_stdout(devnull) do
    ms = Any[AT.RequiredDatePage, AT.AdminStreamPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

aurl(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
body_of(r) = text(r)
"A logged-in client (Wagtail's `self.login()`): the test superuser, or one of the fixture's users."
function admin_login(; username = nothing)
    c = Client()
    u = cms_login(c; username = username)
    c, u
end
"Wagtail's `self.user.is_superuser = False; user_permissions.add(access_admin)`: a client whose user may use the editor but has no page permissions."
function no_perms_client()
    c = Client()
    force_login!(c, cms_user("cmstest-admin"; access_admin = true))
    c
end
"Wagtail's `nested_form_data({... \"body\": streamfield([...])})`: the editor's POST data of a stream."
function stream_post(prefix, children)
    d = Dict{String,String}("$prefix-count" => string(length(children)))
    for (i, (t, v)) in enumerate(children)
        p = "$prefix-$(i - 1)"
        d["$p-type"] = t
        d["$p-deleted"] = ""
        d["$p-order"] = string(i - 1)
        flatten_into!(d, "$p-value", v)
    end
    d
end
flatten_into!(d, k, v::AbstractString) = (d[k] = v; d)
flatten_into!(d, k, v::AbstractDict) = (for (kk, vv) in v; flatten_into!(d, "$k-$kk", vv); end; d)
flatten_into!(d, k, v::AbstractVector) = merge!(d, stream_post(k, v))
"Whether treebeard finds nothing wrong with the page tree."
tree_ok() = all(isempty, Juango.find_problems(Page))
"The child pages' slugs in tree order."
child_slugs(p) = collect(values_list(order_by(get_children(p), "path"), :slug; flat = true))
reloaded(p) = specific(get(objects(Page); id = p.id))
"Count a signal's sends during `f()` (with the instances sent)."
function signal_calls(f, sig)
    calls = Any[]
    rec = (sender; kw...) -> (push!(calls, (sender, get(kw, :instance, nothing))); nothing)
    connect!(sig, rec)
    try
        f()
    finally
        disconnect!(sig, rec)
    end
    calls
end
"Lock a page as `user` (Wagtail's tests set the fields and save)."
function lock_as!(p, user)
    p.locked = true
    p.locked_by = user
    p.locked_at = timezone_now()
    save!(p)
    p
end
form_errors(r, field) = (f = JuangoCMS.plain_form(r.context["form"]); String[string(e) for e in get(f.errors, field, String[])])
"An EventPage's empty InlinePanel formsets, as Wagtail's tests post them (`head_counts` too, a relation JuangoCMS's EventPage hasn't)."
const EVENT_FORMSETS = Dict{String,String}("$n-$k" => "0" for n in ("carousel_items", "speakers", "related_links", "head_counts")
                                           for k in ("TOTAL_FORMS", "INITIAL_FORMS", "MIN_NUM_FORMS", "MAX_NUM_FORMS"))

# --- test_create_page.py ---------------------------------------------------------------------------------------------

@testset "wagtail test_create_page: TestPageCreation" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        r = get(c, aurl("add_subpage"; parent_page_id = root.id))                          # test_add_subpage
        @test r.status == 200
        @test occursin("Simple page", body_of(r))
        target = aurl("add"; app = "cmstests", model = "simplepage", parent_page_id = root.id)
        @test occursin("href=\"$target\"", body_of(r))
        @test occursin("A simple page description", body_of(r))
        @test !occursin("Mti base page", body_of(r))                   # (is_creatable = false)
        @test !occursin("Business child", body_of(r))                  # (its parent_page_types forbid it)
        r = get(c, aurl("add_subpage"; parent_page_id = root.id); data = Dict("next" => "/admin/users/"))   # test_add_subpage_with_next_param
        @test occursin("href=\"$target?next=/admin/users/\"", body_of(r))
        @test get(c, aurl("add_subpage"; parent_page_id = 100000)).status == 404           # test_add_subpage_nonexistantparent

        bi = add_child!(root, CT.BusinessIndex(; title = "Hello world!", slug = "hello-world"))   # test_add_subpage_with_subpage_types
        r = get(c, aurl("add_subpage"; parent_page_id = bi.id))
        @test r.status == 200 && occursin("Business child", body_of(r)) && !occursin("Simple page", body_of(r))
        bsi = add_child!(bi, CT.BusinessSubIndex(; title = "Hello world!", slug = "hello-world"))  # test_add_subpage_with_one_valid_subpage_type
        @test assert_redirects(get(c, aurl("add_subpage"; parent_page_id = bsi.id)),
                               aurl("add"; app = "cmstests", model = "businesschild", parent_page_id = bsi.id))
        r = get(c, aurl("add"; app = "cmstests", model = "simplepage", parent_page_id = bi.id))   # test_cannot_create_page_with_wrong_subpage_types
        @test assert_redirects(r, aurl("home"); fetch_redirect_response = false)

        spp = add_child!(root, CT.SimpleParentPage(; title = "Hello World!", slug = "hello-world-2"))   # test_no_subpage_type_available_to_create
        add_child!(spp, CT.SimpleChildPage(; title = "Hello World!", slug = "hello-world"))
        r = get(c, aurl("add_subpage"; parent_page_id = spp.id))
        @test assert_redirects(r, aurl("home"); fetch_redirect_response = false)
        @test unique(cms_messages(c, r)) == ["Sorry, you do not have permission to access this area."]   # (and the earlier refusals')

        calls = signal_calls(init_new_page) do                                             # test_create_simplepage
            r = get(c, target)
            @test r.status == 200 && startswith(Juango.getheader(r, "Content-Type"), "text/html; charset=utf-8")
            @test occursin("href=\"#tab-content\"", body_of(r)) && occursin("href=\"#tab-promote\"", body_of(r))
            @test "cms/admin/pages/create.html" in r.templates
            @test !occursin("enctype=\"multipart/form-data\"", body_of(r))               # test_create_multipart (SimplePage: no file field)
        end
        @test length(calls) == 1
        calls = signal_calls(init_new_page) do                                             # test_cannot_create_page_with_is_creatable_false
            @test assert_redirects(get(c, aurl("add"; app = "cmstests", model = "mtibasepage", parent_page_id = root.id)), aurl("home");
                                   fetch_redirect_response = false)
            @test assert_redirects(get(c, aurl("add"; app = "cmstests", model = "businesschild", parent_page_id = root.id)), aurl("home");
                                   fetch_redirect_response = false)                        # test_cannot_create_page_with_wrong_parent_page_types
        end
        @test isempty(calls)
        r = get(no_perms_client(), target)                                                 # test_create_simplepage_bad_permissions
        @test r.status == 302
        r = get(no_perms_client(), aurl("add_subpage"; parent_page_id = root.id))           # test_add_subpage_bad_permissions
        @test r.status == 302

        url = aurl("add"; app = "cmstests", model = "singletonpage", parent_page_id = root.id)   # test_cannot_create_page_when_can_create_at_returns_false
        @test can_create_at(CT.SingletonPage, root) && get(c, url).status == 200
        add_child!(root, CT.SingletonPage(; title = "singleton", slug = "singleton"))
        @test !can_create_at(CT.SingletonPage, root)
        @test assert_redirects(get(c, url), aurl("home"); fetch_redirect_response = false)
        url = aurl("add"; app = "cmstests", model = "singletonpageviamaxcount", parent_page_id = root.id)   # test_cannot_create_singleton_page_with_max_count
        @test get(c, url).status == 200
        add_child!(root, CT.SingletonPageViaMaxCount(; title = "singleton", slug = "singleton-2"))
        @test assert_redirects(get(c, url), aurl("home"); fetch_redirect_response = false)
    end
    cms_block() do                                                                          # test_create_simplepage_post
        c, user = admin_login()
        root = page_at("/home/")
        url = aurl("add"; app = "cmstests", model = "simplepage", parent_page_id = root.id)
        r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world"))
        page = specific(get(filter(objects(Page); path__startswith = root.path); slug = "hello-world"))
        @test assert_redirects(r, aurl("edit"; page_id = page.id))
        @test page.title == "New page!" && page.draft_title == "New page!" && page isa CT.SimplePage
        @test !page.live && page.first_published_at === nothing && tree_ok()
        @test page.owner_id == user.id

        r = post(c, url, Dict("title" => "", "content" => "Some content", "slug" => "hello-world-2"))   # test_create_simplepage_post_with_blank_title
        @test r.status == 200
        @test any(m -> occursin("The page could not be created due to validation errors", m), String[string(m) for m in r.context["messages"]])
        @test form_errors(r, :title) == ["This field is required."]
        @test r.context["has_unsaved_changes"] === true

        r = post(c, url, Dict("title" => "New page", "content" => "", "slug" => "blank-content"))   # test_create_simplepage_post_with_blank_content
        page = specific(get(objects(Page); slug = "blank-content"))
        @test assert_redirects(r, aurl("edit"; page_id = page.id))
        @test page.title == "New page" && page isa CT.SimplePage && !page.live && tree_ok()

        r = post(c, url, Dict("title" => "New page", "content" => "", "slug" => "publish-blank", "action-publish" => "Publish"))   # test_publish_simplepage_post_with_blank_content
        @test r.status == 200 && form_errors(r, :content) == ["This field is required."]
        @test !exists(filter(objects(Page); slug = "publish-blank"))

        ev = aurl("add"; app = "cmstests", model = "eventpage", parent_page_id = root.id)
        data = merge(Dict("title" => "Event page", "date_from" => "", "slug" => "event-page", "audience" => "public", "location" => "London", "cost" => "Free"),
                     EVENT_FORMSETS)
        r = post(c, ev, data)                                                              # test_create_eventpage_post_with_blank_start_date
        @test r.status == 302 && exists(filter(objects(Page); slug = "event-page"))
        r = post(c, ev, merge(data, Dict("slug" => "event-page-2", "action-publish" => "Publish")))   # test_cannot_publish_eventpage_post_with_blank_start_date
        @test r.status == 200 && form_errors(r, :date_from) == ["This field is required."]
        @test !exists(filter(objects(Page); slug = "event-page-2"))

        r = post(c, aurl("add"; app = "cmstests", model = "requireddatepage", parent_page_id = root.id),   # test_cannot_create_page_with_blank_required_date
                 Dict("title" => "Page with missing date", "deadline" => "", "slug" => "missing-date"))
        @test r.status == 200 && form_errors(r, :deadline) == ["This field is required."]
        @test !exists(filter(objects(Page); slug = "missing-date"))
    end
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        url = aurl("add"; app = "cmstests", model = "simplepage", parent_page_id = root.id)
        fmt_dt(d) = Dates.format(d, "yyyy-mm-dd HH:MM")
        go_live, expire = timezone_now() + Day(1), timezone_now() + Day(2)
        r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world",   # test_create_simplepage_scheduled
                              "go_live_at" => fmt_dt(go_live), "expire_at" => fmt_dt(expire)))
        @test r.status == 302
        page = specific(get(objects(Page); slug = "hello-world"))
        @test Date(page.go_live_at) == Date(go_live) && Date(page.expire_at) == Date(expire)
        @test !page.expired && status_string(page) == "draft"
        @test !exists(exclude(page_revisions(page); approved_go_live_at__isnull = true))

        r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world-2",   # test_create_simplepage_scheduled_go_live_before_expiry
                              "go_live_at" => fmt_dt(timezone_now() + Day(2)), "expire_at" => fmt_dt(timezone_now() + Day(1))))
        @test r.status == 200
        @test form_errors(r, :go_live_at) == ["Go live date/time must be before expiry date/time"]
        @test form_errors(r, :expire_at) == ["Go live date/time must be before expiry date/time"]
        r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world-3",   # test_create_simplepage_scheduled_expire_in_the_past
                              "expire_at" => fmt_dt(timezone_now() - Day(1))))
        @test r.status == 200 && form_errors(r, :expire_at) == ["Expiry date/time must be in the future."]

        calls = signal_calls(page_published) do                                            # test_create_simplepage_post_publish
            r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "published", "action-publish" => "Publish"))
        end
        page = specific(get(objects(Page); slug = "published"))
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id))
        @test page.title == "New page!" && page.draft_title == "New page!" && page isa CT.SimplePage
        @test page.live && page.first_published_at !== nothing
        @test length(calls) == 1 && calls[1][1] === CT.SimplePage && calls[1][2].id == page.id && tree_ok()

        r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "scheduled", "action-publish" => "Publish",   # test_create_simplepage_post_publish_scheduled
                              "go_live_at" => fmt_dt(go_live), "expire_at" => fmt_dt(expire)))
        @test r.status == 302
        page = specific(get(objects(Page); slug = "scheduled"))
        @test Date(page.go_live_at) == Date(go_live) && Date(page.expire_at) == Date(expire) && !page.expired
        @test exists(exclude(page_revisions(page); approved_go_live_at__isnull = true))
        @test !page.live && page.first_published_at === nothing && status_string(page) == "scheduled"

        add_child!(root, CT.SimplePage(; title = "Existing", slug = "existing", content = "x"))   # test_create_simplepage_post_existing_slug
        r = post(c, url, Dict("title" => "New page!", "content" => "Some content", "slug" => "existing"))
        @test r.status == 200 && form_errors(r, :slug) == ["The slug 'existing' is already in use within the parent page."]

        page = specific(get(objects(Page); slug = "hello-world"))                         # test_create_simplepage_post_with_next_param / edit redirect keeps next
        r = post(c, url * "?next=/admin/users/", Dict("title" => "With next", "content" => "x", "slug" => "with-next"))
        page = specific(get(objects(Page); slug = "with-next"))
        @test assert_redirects(r, aurl("edit"; page_id = page.id) * "?next=/admin/users/"; fetch_redirect_response = false)
    end
    cms_block() do                                                                          # test_create_streampage_post_with_blank_body / _with_empty_blocks_in_body
        c, user = admin_login()
        root = page_at("/home/")
        url = aurl("add"; app = "cmstests", model = "adminstreampage", parent_page_id = root.id)
        r = post(c, url, merge(Dict("title" => "Stream page", "slug" => "stream-page"), stream_post("body", [])))
        page = specific(get(objects(Page); slug = "stream-page"))
        @test assert_redirects(r, aurl("edit"; page_id = page.id))
        @test length(page.body) == 0 && !page.live
        empty_blocks = [("text", ""), ("rich_text", Dict{String,Any}()), ("product", Dict("name" => "", "price" => "")), ("raw_html", ""),
                        ("books", [("title", ""), ("author", "")]), ("title_list", [("title", "")]),
                        ("image_with_alt", Dict("image" => "", "decorative" => "", "alt_text" => ""))]
        r = post(c, url, merge(Dict("title" => "Stream page", "slug" => "stream-page-2"), stream_post("body", empty_blocks)))
        page = specific(get(objects(Page); slug = "stream-page-2"))
        @test assert_redirects(r, aurl("edit"; page_id = page.id))
        @test length(page.body) == 7 && !page.live
        r = post(c, url, merge(Dict("title" => "Stream page", "slug" => "stream-page-3", "action-publish" => "Publish"),   # (publishing checks the blocks)
                               stream_post("body", empty_blocks)))
        @test r.status == 200 && !exists(filter(objects(Page); slug = "stream-page-3"))
        r = post(c, url, merge(Dict("title" => "Stream page", "slug" => "stream-page-4", "action-publish" => "Publish"),
                               stream_post("body", [("text", "Hello"), ("product", Dict("name" => "Shoes", "price" => "£10")),
                                                    ("books", [("title", "Dune"), ("author", "Frank Herbert")]),
                                                    ("rich_text", "<p>Some <b class=\"x\">rich</b> text<script>alert(1)</script></p>")])))
        page = specific(get(objects(Page); slug = "stream-page-4"))
        @test r.status == 302 && page.live && length(page.body) == 4
        @test page.body[1].value == "Hello" && page.body[2].value["name"] == "Shoes"
        @test [ch.value for ch in page.body[3].value] == ["Dune", "Frank Herbert"]
        @test page.body[4].value.source == "<p>Some <b>rich</b> textalert(1)</p>"
        r = get(c, aurl("edit"; page_id = page.id))                                       # (the editor shows the stream back)
        @test r.status == 200 && occursin("name=\"body-count\" value=\"4\"", body_of(r)) && occursin("value=\"Shoes\"", body_of(r))
    end
end

# --- test_edit_page.py -----------------------------------------------------------------------------------------------

"Wagtail's TestPageEdit.setUp: a published simple page, an event page and an unpublished simple page under the homepage."
function edit_setup()
    root = page_at("/home/")
    child = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
    publish!(save_revision!(child))
    event = add_child!(root, CT.EventPage(; title = "Event page", slug = "event-page", location = "the moon", audience = "public",
                                          cost = "free", date_from = Date(2001, 1, 1)))
    unpub = add_child!(root, CT.SimplePage(; title = "Hello unpublished world!", slug = "hello-unpublished-world", content = "hello",
                                           live = false, has_unpublished_changes = true))
    root, reloaded(child), event, unpub
end

@testset "wagtail test_edit_page: TestPageEdit" begin
    cms_block() do
        c, user = admin_login()
        root, child, event, unpub = edit_setup()
        r = get(c, aurl("edit"; page_id = event.id))                                      # test_page_edit
        @test r.status == 200 && startswith(Juango.getheader(r, "Content-Type"), "text/html; charset=utf-8")
        @test occursin("Editing Event page: Event page", body_of(r)) && "cms/admin/pages/edit.html" in r.templates
        @test occursin("name=\"location\"", body_of(r)) && occursin("value=\"the moon\"", body_of(r))
        @test get_edit_url(AdminURLFinder(user), event) == "/admin/pages/$(event.id)/edit/"   # (test_page_edit: AdminURLFinder)
        # (test_page_edit: the usage info in the status side panel)
        @test occursin("Referenced 0 times", body_of(r)) && occursin(aurl("usage"; page_id = event.id), body_of(r))
        @test get(c, aurl("edit"; page_id = unpub.id)).status == 200                       # test_edit_draft_page_with_no_revisions
        @test get(no_perms_client(), aurl("edit"; page_id = child.id)).status == 302       # test_page_edit_bad_permissions

        r = post(c, aurl("edit"; page_id = child.id), Dict("title" => "I've been edited!", "content" => "Some content", "slug" => "hello-world"))
        @test assert_redirects(r, aurl("edit"; page_id = child.id); fetch_redirect_response = false)   # test_page_edit_post
        new = reloaded(child)
        @test new.has_unpublished_changes && new.title == child.title && new.content == child.content && new.slug == child.slug
        @test new.draft_title == "I've been edited!"
        @test cms_messages(c, r) == ["Page 'I've been edited!' has been updated."]

        data = Dict("title" => "Hello unpublished world! edited", "content" => "hello edited", "slug" => "hello-unpublished-world-edited")
        r = post(c, aurl("edit"; page_id = unpub.id), data)                                # test_page_edit_post_unpublished_page
        @test assert_redirects(r, aurl("edit"; page_id = unpub.id))
        new = reloaded(unpub)
        @test new.has_unpublished_changes && !new.live
        @test new.title == "Hello unpublished world! edited" && new.content == "hello edited" && new.slug == "hello-unpublished-world-edited"
        @test new.draft_title == data["title"]
        r = post(c, aurl("edit"; page_id = unpub.id), merge(data, Dict("action-publish" => "Publish",
                                                                       "go_live_at" => Dates.format(timezone_now(), "yyyy-mm-dd HH:MM"))))
        @test r.status == 302 && reloaded(unpub).live
        data2 = Dict("title" => "Hello unpublished world! edited 2", "content" => "hello edited 2", "slug" => "hello-unpublished-world-edited-2")
        r = post(c, aurl("edit"; page_id = unpub.id), data2)
        @test assert_redirects(r, aurl("edit"; page_id = unpub.id))
        new = reloaded(unpub)
        @test new.has_unpublished_changes && new.title == "Hello unpublished world! edited" && new.content == "hello edited"
        @test new.slug == "hello-unpublished-world-edited" && new.draft_title == data2["title"]
        @test latest_revision_as_object(new).content == "hello edited 2"
        r = get(c, aurl("edit"; page_id = unpub.id))                                       # (the editor shows the draft, not the live page)
        @test occursin("hello edited 2", body_of(r))
    end
    cms_block() do
        c, user = admin_login()
        root, child, event, unpub = edit_setup()
        r = post(c, aurl("edit"; page_id = unpub.id), Dict("title" => "Hello unpublished world! edited", "content" => "",   # test_required_field_validation_skipped_when_saving_draft
                                                           "slug" => "hello-unpublished-world-edited"))
        @test assert_redirects(r, aurl("edit"; page_id = unpub.id))
        @test reloaded(unpub).content == ""
        r = post(c, aurl("edit"; page_id = unpub.id), Dict("title" => "Hello unpublished world! edited", "content" => "",   # test_required_field_validation_enforced_on_publish
                                                           "slug" => "hello-unpublished-world-edited", "action-publish" => "Publish"))
        @test r.status == 200 && occursin("This field is required.", body_of(r))

        sp = add_child!(root, AT.AdminStreamPage(; title = "Stream page", live = false))   # test_save_draft_streampage_with_empty_blocks_in_body
        save_revision!(sp)
        empty_blocks = [("text", ""), ("rich_text", Dict{String,Any}()), ("product", Dict("name" => "", "price" => "")), ("raw_html", ""),
                        ("books", [("title", ""), ("author", "")]), ("title_list", [("title", "")]),
                        ("image_with_alt", Dict("image" => "", "decorative" => "", "alt_text" => ""))]
        r = post(c, aurl("edit"; page_id = sp.id), merge(Dict("title" => "Stream page edited", "slug" => "stream-page-edited"), stream_post("body", empty_blocks)))
        sp = reloaded(sp)
        @test r.status == 302 && sp.title == "Stream page edited" && length(sp.body) == 7 && !sp.live
        r = post(c, aurl("edit"; page_id = sp.id), merge(Dict("title" => "Stream page edited", "slug" => "stream-page-edited",   # test_publish_streampage_with_empty_blocks_in_body
                                                              "action-publish" => "Publish"), stream_post("body", empty_blocks)))
        @test r.status == 200 && !reloaded(sp).live

        child.locked = true                                                                # test_page_edit_post_when_locked
        save!(child)
        r = post(c, aurl("edit"; page_id = child.id), Dict("title" => "I've been edited!", "content" => "Some content", "slug" => "hello-world"))
        @test occursin("The page could not be saved as it is locked", body_of(r))
        @test !reloaded(child).has_unpublished_changes
        child.locked = false
        save!(child)

        add_child!(root, CT.SimplePage(; title = "Hello world 2", slug = "hello-world2", content = "hello"))   # test_page_edit_post_existing_slug
        hw2 = page_at("/home/hello-world2/")
        r = post(c, aurl("edit"; page_id = hw2.id), Dict("title" => "Hello world 2", "slug" => "hello-world", "content" => "x"))
        @test r.status == 200 && form_errors(r, :slug) == ["The slug 'hello-world' is already in use within the parent page."]
    end
    cms_block() do
        c, user = admin_login()
        root, child, event, unpub = edit_setup()
        child.has_unpublished_changes = true                                               # test_page_edit_post_publish
        save!(child)
        first_published = reloaded(child).first_published_at
        r = nothing
        calls = signal_calls(page_published) do
            r = post(c, aurl("edit"; page_id = child.id), Dict("title" => "I've been edited!", "content" => "Some content",
                                                              "slug" => "hello-world-new", "action-publish" => "Publish"))
        end
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id); fetch_redirect_response = false)
        new = reloaded(child)
        @test new.title == "I've been edited!" && new.draft_title == "I've been edited!" && new.slug == "hello-world-new"
        @test length(calls) == 1 && calls[1][1] === CT.SimplePage && calls[1][2].id == child.id
        @test !new.has_unpublished_changes && new.first_published_at == first_published
        @test cms_messages(c, r) == ["Page 'I've been edited!' has been published."]

        go_live = timezone_now() + Day(1)                                                  # test_edit_post_publish_scheduled_published_page
        r = post(c, aurl("edit"; page_id = child.id), Dict("title" => "I've been edited!", "content" => "Scheduled content", "slug" => "hello-world-new",
                                                           "action-publish" => "Publish", "go_live_at" => Dates.format(go_live, "yyyy-mm-dd HH:MM")))
        @test r.status == 302
        new = reloaded(child)
        @test new.live && new.content == "Some content"           # (still the old version, live, until it goes live)
        @test exists(exclude(page_revisions(new); approved_go_live_at__isnull = true))
        @test status_string(new) == "live + scheduled"
        r = get(c, aurl("edit"; page_id = child.id))
        @test occursin("Scheduled to go live at", body_of(r))

        r = post(c, aurl("edit"; page_id = event.id), Dict("title" => "Event page", "slug" => "event-page", "location" => "the moon",   # test_edit_scheduled_go_live_before_expiry
                                                           "audience" => "public", "cost" => "free", "date_from" => "2001-01-01",
                                                           "go_live_at" => Dates.format(timezone_now() + Day(2), "yyyy-mm-dd HH:MM"),
                                                           "expire_at" => Dates.format(timezone_now() + Day(1), "yyyy-mm-dd HH:MM"), EVENT_FORMSETS...))
        @test r.status == 200 && form_errors(r, :go_live_at) == ["Go live date/time must be before expiry date/time"]
        r = post(c, aurl("edit"; page_id = event.id), Dict("title" => "Event page", "slug" => "event-page", "location" => "the moon",   # test_edit_scheduled_expire_in_the_past
                                                           "audience" => "public", "cost" => "free", "date_from" => "2001-01-01",
                                                           "expire_at" => Dates.format(timezone_now() - Day(1), "yyyy-mm-dd HH:MM"), EVENT_FORMSETS...))
        @test r.status == 200 && form_errors(r, :expire_at) == ["Expiry date/time must be in the future."]
    end
    cms_block() do                                                                          # test_preview_on_edit, test_preview_on_edit_no_session_key
        c, user = admin_login()
        root, child, event, unpub = edit_setup()
        url = aurl("preview_on_edit"; page_id = child.id)
        r = get(c, url)
        @test r.status == 200 && occursin("Preview not available", body_of(r))
        r = post(c, url, Dict("title" => "I've been edited!", "content" => "Some content", "slug" => "hello-world"))
        @test r.status == 200 && Juango.JSON.parse(body_of(r)) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, url)
        @test r.status == 200 && "tests/simple_page.html" in r.templates
        @test occursin("I&#x27;ve been edited!", body_of(r)) || occursin("I&#39;ve been edited!", body_of(r))
        @test reloaded(child).title == "Hello world!"              # (a preview saves nothing)
        # (test_preview_on_edit_with_valid_then_invalid_data and the rest of test_preview.py: cms_previews.jl)
        url = aurl("preview_on_add"; app = "cmstests", model = "simplepage", parent_page_id = root.id)   # TestPreview.test_preview_on_create_with_deferred_required_fields
        r = post(c, url, Dict("title" => "New page", "slug" => "new-page", "content" => ""))
        @test Juango.JSON.parse(body_of(r))["is_valid"] === true
        r = get(c, url)
        @test r.status == 200 && occursin("New page", body_of(r))
        @test get(no_perms_client(), aurl("preview_on_edit"; page_id = child.id)).status == 302   # test_preview_on_edit_without_permissions
    end
end

# --- test_explorer_view.py -------------------------------------------------------------------------------------------

@testset "wagtail test_explorer_view: TestPageExplorer" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        child = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        r = get(c, aurl("explore"; parent_page_id = root.id))                              # test_explore
        @test r.status == 200 && "cms/admin/pages/index.html" in r.templates
        @test r.context["parent_page"].id == root.id
        ids = [row["id"] for row in r.context["pages"]]
        @test child.id in ids
        @test occursin(aurl("edit"; page_id = child.id), body_of(r))
        r = get(c, aurl("explore_root"))                                                   # test_explore_root
        @test r.status == 200 && r.context["parent_page"].depth == 1
        @test [row["id"] for row in r.context["pages"]] == collect(values_list(order_by(get_children(get(objects(Page); depth = 1)), "path"), :id; flat = true))
        for (o, by) in (("title", p -> lowercase(p["title"])),)                            # test_ordering
            r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("ordering" => o))
            @test r.context["ordering"] == o
            ts = [row["title"] for row in r.context["pages"]]
            @test ts == sort(ts; by = lowercase) || ts == sort(ts)
        end
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("ordering" => "-title"))   # test_reverse_ordering
        ts = [row["title"] for row in r.context["pages"]]
        @test ts == reverse(sort(ts))
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("ordering" => "invalid_order"))   # test_invalid_ordering
        @test r.status == 200 && r.context["ordering"] == "-latest_revision_created_at"
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("ordering" => "ord"))   # test_reordering
        @test r.context["ordering"] == "ord" && r.context["can_reorder"] === true
        @test [row["id"] for row in r.context["pages"]] == collect(values_list(order_by(get_children(root), "path"), :id; flat = true))
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("q" => "hello"))   # test_search / test_search_results
        @test [row["title"] for row in r.context["pages"]] == ["Hello world!"]
        with_hook("construct_explorer_page_queryset", (parent, pages, req) -> filter(pages; title__icontains = "about")) do   # test_construct_explorer_page_queryset_hook
            r = get(c, aurl("explore"; parent_page_id = root.id))
            @test [row["title"] for row in r.context["pages"]] == ["About us"]
        end
        r = get(no_perms_client(), aurl("explore_root"))                                   # test_explorer_no_perms
        @test assert_redirects(r, aurl("home"); fetch_redirect_response = false)
        r = get(c, aurl("explore"; parent_page_id = 99999))
        @test r.status == 404
    end
    cms_block() do                                                                          # test_pagination, test_pagination_invalid, test_pagination_out_of_range
        c, user = admin_login()
        root = page_at("/home/")
        for i in 1:120
            add_child!(root, CT.SimplePage(; title = "Page $i", slug = "page-$i", content = "hello"))
        end
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("p" => "2"))
        @test r.status == 200 && r.context["page_obj"].number == 2
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("p" => "Hello World!"))
        @test r.status == 200 && r.context["page_obj"].number == 1
        r = get(c, aurl("explore"; parent_page_id = root.id); data = Dict("p" => "99999"))
        @test r.status == 200 && r.context["page_obj"].number == r.context["page_obj"].paginator.num_pages
    end
    cms_block() do                                                                          # TestExplorablePageVisibility (the explorer starts at what the user may see)
        c, user = admin_login(; username = "eventeditor")
        force_login!(c, cms_user("cmstest-editor"; access_admin = true, groups = ["Event editors"]))
        events = page_at("/home/events/")
        r = get(c, aurl("explore_root"))
        @test r.status == 200 && r.context["parent_page"].id == events.id
        r = get(c, aurl("explore"; parent_page_id = page_at("/home/").id))                 # (above their root: sent to it)
        @test assert_redirects(r, aurl("explore"; parent_page_id = events.id); fetch_redirect_response = false)
        r = get(c, aurl("explore"; parent_page_id = events.id))
        @test any(row -> row["title"] == "Christmas", r.context["pages"])
        @test r.context["breadcrumbs"][1]["id"] == events.id         # (breadcrumbs start at their root)
    end
end

# --- page types' own admin display titles (Wagtail's testapp SingleEventPage.get_admin_display_title) -----------------

@testset "admin display titles of page types" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        rz_event(i) = add_child!(root, CT.SingleEventPage(; title = "New event $i", location = "the moon", audience = "public", cost = "free",
                                                         date_from = Date(2001, 1, 1)))
        new_event = rz_event(0)
        # test_explorer_view.py's test_exploring_uses_specific_page_with_custom_display_title
        @test occursin("New event 0 (single event)", body_of(get(c, aurl("explore"; parent_page_id = root.id))))
        @test occursin("New event 0 (single event)", body_of(get(c, aurl("explore"; parent_page_id = new_event.id))))
        # test_page_chooser.py's TestChooserSearch.test_result_uses_custom_admin_display_title
        add_child!(root, CT.SingleEventPage(; title = "Lunar event", location = "the moon", audience = "public", cost = "free", date_from = Date(2001, 1, 1)))
        r = get(c, aurl("choose_page"); data = Dict("q" => "lunar"))
        @test r.status == 200 && occursin("Lunar event (single event)", body_of(r))
        # (a page read as a plain Page shows its type's title; one without its own keeps its draft title)
        @test JuangoCMS.admin_display_title(get(objects(Page); id = new_event.id)) == "New event 0 (single event)"
        @test JuangoCMS.admin_display_title(root) == root.title && JuangoCMS.admin_display_title(get(objects(Page); depth = 1)) == "Root"
        @test JuangoCMS.default_admin_display_title(new_event) == "New event 0"
        # (test.json's single event, among the events)
        @test occursin("Saint Patrick (single event)", body_of(get(c, aurl("explore"; parent_page_id = page_at("/home/events/").id))))
    end
end

# --- test_delete_page.py, test_unpublish_page.py ---------------------------------------------------------------------

@testset "wagtail test_delete_page: TestPageDelete" begin
    function delete_setup()
        root = page_at("/home/")
        child = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        index = add_child!(root, CT.StandardIndex(; title = "Hello index", slug = "hello-index"))
        grandchild = add_child!(index, CT.StandardChild(; title = "Hello Kitty", slug = "hello-kitty"))
        root, child, index, grandchild
    end
    cms_block() do
        c, user = admin_login()
        root, child, index, grandchild = delete_setup()
        r = get(c, aurl("delete"; page_id = child.id))                                    # test_page_delete, test_page_delete_specific_admin_title
        @test r.status == 200 && exists(filter(objects(CT.SimplePage); id = child.id)) && occursin("Hello world!", body_of(r))
        r = get(no_perms_client(), aurl("delete"; page_id = child.id))                     # test_page_delete_bad_permissions
        @test r.status == 302 && exists(filter(objects(CT.SimplePage); id = child.id))
        del_r = del_r2 = nothing
        calls = signal_calls(page_unpublished) do                                          # test_page_delete_post
            del_r = post(c, aurl("delete"; page_id = child.id))
        end
        @test assert_redirects(del_r, aurl("explore"; parent_page_id = root.id); fetch_redirect_response = false)
        @test tree_ok() && count(filter(objects(Page); path__startswith = root.path, slug = "hello-world")) == 0
        @test length(calls) == 1 && calls[1][1] === CT.SimplePage && calls[1][2].id == child.id
        @test cms_messages(c, del_r) == ["Page 'Hello world!' deleted."]
        unpublished = signal_calls(page_unpublished) do                                    # test_subpage_deletion
            pre = signal_calls(Juango.pre_delete) do
                del_r2 = post(c, aurl("delete"; page_id = index.id))
            end
            @test (CT.StandardIndex, index.id) in [(s, i.id) for (s, i) in pre] && (CT.StandardChild, grandchild.id) in [(s, i.id) for (s, i) in pre]
        end
        @test assert_redirects(del_r2, aurl("explore"; parent_page_id = root.id))
        @test tree_ok() && !exists(filter(objects(Page); id = index.id)) && !exists(filter(objects(Page); id = grandchild.id))
        @test (CT.StandardIndex, index.id) in [(s, i.id) for (s, i) in unpublished] && (CT.StandardChild, grandchild.id) in [(s, i.id) for (s, i) in unpublished]
    end
    cms_block() do                                                                          # test_page_delete_notlive_post
        c, user = admin_login()
        root, child, index, grandchild = delete_setup()
        child.live = false
        save!(child)
        calls = signal_calls(page_unpublished) do
            @test assert_redirects(post(c, aurl("delete"; page_id = child.id)), aurl("explore"; parent_page_id = root.id))
        end
        @test isempty(calls) && tree_ok() && !exists(filter(objects(Page); id = child.id))
    end
    cms_block() do
        c, user = admin_login()
        root, child, index, grandchild = delete_setup()
        c1 = add_child!(child, CT.SimplePage(; title = "child 1", slug = "child-1", content = "hello"))
        c2 = add_child!(child, CT.SimplePage(; title = "child 2", slug = "child-2", content = "hello"))
        override_settings(; WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT = 10) do                # test_confirm_delete_scenario_1
            @test !occursin("name=\"confirm_site_name\"", body_of(get(c, aurl("delete"; page_id = child.id))))
        end
        override_settings(; WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT = 3, WAGTAIL_SITE_NAME = "mysite") do
            r = get(c, aurl("delete"; page_id = child.id))                                # test_confirm_delete_scenario_2
            @test r.status == 200 && occursin("This action will delete <b>3</b> pages in total.", body_of(r))
            @test occursin("Please type <b>mysite</b> to confirm.", body_of(r)) && occursin("<input type=\"text\" name=\"confirm_site_name\"", body_of(r))
            r = post(c, aurl("delete"; page_id = child.id), Dict("confirm_site_name" => "random"))   # test_confirm_delete_scenario_3
            @test r.status == 200 && length(r.context["messages"]) == 1
            @test occursin("This action will delete <b>3</b> pages in total.", body_of(r)) && exists(filter(objects(Page); id = child.id))
            r = post(c, aurl("delete"; page_id = child.id), Dict("confirm_site_name" => "mysite"))   # test_confirm_delete_scenario_4
            @test assert_redirects(r, aurl("explore"; parent_page_id = root.id))
            @test !any(p -> exists(filter(objects(Page); id = p.id)), (child, c1, c2))
        end
    end
    cms_block() do                                                                          # test_before_delete_page_hook(_post), test_after_delete_page_hook
        c, user = admin_login()
        root, child, index, grandchild = delete_setup()
        with_hook("before_delete_page", (req, page) -> (@test(page.id == child.id); HttpResponse("Overridden!"))) do
            r = get(c, aurl("delete"; page_id = child.id))
            @test r.status == 200 && body_of(r) == "Overridden!"
            r = post(c, aurl("delete"; page_id = child.id))
            @test body_of(r) == "Overridden!" && exists(filter(objects(Page); id = child.id))
        end
        with_hook("after_delete_page", (req, page) -> HttpResponse("Overridden!")) do
            r = post(c, aurl("delete"; page_id = child.id))
            @test body_of(r) == "Overridden!" && !exists(filter(objects(Page); id = child.id))
        end
    end
end

@testset "wagtail test_unpublish_page: TestPageUnpublish" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        page = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = true))
        r = get(c, aurl("unpublish"; page_id = page.id))                                  # test_unpublish_view
        @test r.status == 200 && "cms/admin/pages/confirm_unpublish.html" in r.templates
        @test !occursin("name=\"include_descendants\"", body_of(r))                        # test_unpublish_descendants_view
        @test get(c, aurl("unpublish"; page_id = 12345)).status == 404                    # test_unpublish_view_invalid_page_id
        @test get(no_perms_client(), aurl("unpublish"; page_id = page.id)).status == 302   # test_unpublish_view_bad_permissions
        with_hook("before_unpublish_page", (req, p) -> HttpResponse("Overridden!")) do      # test_before_unpublish_page
            r = post(c, aurl("unpublish"; page_id = page.id))
            @test r.status == 200 && body_of(r) == "Overridden!" && status_string(reloaded(page)) == "live"
        end
        calls = signal_calls(page_unpublished) do                                          # test_unpublish_view_post
            @test assert_redirects(post(c, aurl("unpublish"; page_id = page.id)), aurl("explore"; parent_page_id = root.id))
        end
        @test !reloaded(page).live && length(calls) == 1 && calls[1][1] === CT.SimplePage && calls[1][2].id == page.id
        publish!(save_revision!(reloaded(page)))
        with_hook("after_unpublish_page", (req, p) -> HttpResponse("Overridden!")) do       # test_after_unpublish_page
            r = post(c, aurl("unpublish"; page_id = page.id))
            @test r.status == 200 && body_of(r) == "Overridden!" && status_string(reloaded(page)) == "draft"
        end
    end
    cms_block() do                                                                          # TestPageUnpublishIncludingDescendants
        c, user = admin_login()
        root = page_at("/home/")
        page = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = true, has_unpublished_changes = false))
        k1 = add_child!(page, CT.SimplePage(; title = "Child page", slug = "child-page", content = "hello", live = true, has_unpublished_changes = true))
        k2 = add_child!(page, CT.SimplePage(; title = "Another Child page", slug = "another-child-page", content = "hello", live = true, has_unpublished_changes = true))
        r = get(c, aurl("unpublish"; page_id = page.id))
        @test occursin("name=\"include_descendants\"", body_of(r))
        r = post(c, aurl("unpublish"; page_id = page.id), Dict("include_descendants" => "on"))   # test_unpublish_include_children_view_post
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id))
        @test !reloaded(page).live && !reloaded(k1).live && !reloaded(k2).live
    end
    cms_block() do                                                                          # test_unpublish_not_include_children_view_post
        c, user = admin_login()
        root = page_at("/home/")
        page = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = true))
        k1 = add_child!(page, CT.SimplePage(; title = "Child page", slug = "child-page", content = "hello", live = true))
        @test assert_redirects(post(c, aurl("unpublish"; page_id = page.id)), aurl("explore"; parent_page_id = root.id))
        @test !reloaded(page).live && reloaded(k1).live
    end
end

# --- test_page_locking.py --------------------------------------------------------------------------------------------

@testset "wagtail test_page_locking: TestLocking" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        child = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = false))
        unlocked(p) = (q = reloaded(p); !q.locked && q.locked_by_id === nothing && q.locked_at === nothing)
        locked_by_user(p) = (q = reloaded(p); q.locked && q.locked_by_id == user.id && q.locked_at !== nothing)
        @test get(c, aurl("lock"; page_id = child.id)).status == 405 && unlocked(child)    # test_lock_get
        @test post(c, aurl("lock"; page_id = 9999)).status == 404 && unlocked(child)        # test_lock_post_bad_page
        @test post(no_perms_client(), aurl("lock"; page_id = child.id)).status == 302 && unlocked(child)   # test_lock_post_bad_permissions
        @test assert_redirects(post(c, aurl("lock"; page_id = child.id)), aurl("explore"; parent_page_id = root.id))   # test_lock_post
        @test locked_by_user(child)
        @test assert_redirects(post(c, aurl("lock"; page_id = child.id)), aurl("explore"; parent_page_id = root.id))   # test_lock_post_already_locked
        @test locked_by_user(child)
        r = get(c, aurl("home"))                                                           # test_locked_pages_dashboard_panel
        @test occursin("Your locked pages", body_of(r)) && occursin("Unlock", body_of(r))
        @test get(c, aurl("unlock"; page_id = child.id)).status == 405 && locked_by_user(child)   # test_unlock_get
        @test post(c, aurl("unlock"; page_id = 9999)).status == 404 && locked_by_user(child)       # test_unlock_post_bad_page
        r = post(c, aurl("unlock"; page_id = child.id), Dict("next" => aurl("edit"; page_id = child.id)))   # test_unlock_post_with_good_redirect
        @test assert_redirects(r, aurl("edit"; page_id = child.id); fetch_redirect_response = false)
        @test cms_messages(c, r) == ["Page 'Hello world!' is now unlocked."]
        @test unlocked(child)
        @test assert_redirects(post(c, aurl("unlock"; page_id = child.id)), aurl("explore"; parent_page_id = root.id))   # test_unlock_post_already_unlocked
        @test unlocked(child)
        r = post(c, aurl("lock"; page_id = child.id), Dict("next" => aurl("edit"; page_id = child.id)))   # test_lock_post_with_good_redirect
        @test assert_redirects(r, aurl("edit"; page_id = child.id); fetch_redirect_response = false) && locked_by_user(child)
        r = post(c, aurl("unlock"; page_id = child.id), Dict("next" => "http://www.google.co.uk"))   # test_unlock_post_with_bad_redirect
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id)) && unlocked(child)
        r = post(c, aurl("lock"; page_id = child.id), Dict("next" => "http://www.google.co.uk"))   # test_lock_post_with_bad_redirect
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id)) && locked_by_user(child)

        # (Wagtail's "Editors" group: add and change at the root, and the editor)
        g = create(Juango.Group; name = "cmstest Editors")
        grant_page_permission!(g, get(objects(Page); depth = 1), "add")
        grant_page_permission!(g, get(objects(Page); depth = 1), "change")
        editor = cms_user("cmstest-editor"; access_admin = true, groups = ["cmstest Editors"])
        ce = Client()
        force_login!(ce, editor)
        r = post(ce, aurl("unlock"; page_id = child.id))                                   # test_unlock_post_bad_permissions
        @test r.status == 302 && reloaded(child).locked
        lock_as!(reloaded(child), editor)                                                  # test_unlock_post_own_page_with_bad_permissions
        r = post(ce, aurl("unlock"; page_id = child.id), Dict("next" => aurl("edit"; page_id = child.id)))
        @test assert_redirects(r, aurl("edit"; page_id = child.id); fetch_redirect_response = false) && !reloaded(child).locked
    end
end

# --- test_move_page.py, test_reorder_page.py -------------------------------------------------------------------------

@testset "wagtail test_move_page: TestPageMove" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        section_a = add_child!(root, CT.SimplePage(; title = "Section A", slug = "section-a", content = "hello"))
        section_b = add_child!(root, CT.SimplePage(; title = "Section B", slug = "section-b", content = "hello"))
        section_c = add_child!(root, CT.SimplePage(; title = "Section C", slug = "section-c", content = "hello"))
        page_a = add_child!(section_a, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        page_b = add_child!(section_c, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        unpublished = add_child!(root, CT.SimplePage(; title = "Unpublished", slug = "unpublished", content = "hello"))
        sub = add_child!(unpublished, CT.SimplePage(; title = "Sub Page", slug = "sub-page", content = "child"))
        with_children = add_child!(section_a, CT.SimpleParentPage(; title = "Parent Page With Children", slug = "parent-page-with-children"))
        at_capacity = add_child!(section_a, CT.SimpleParentPage(; title = "Parent Page At Capacity", slug = "parent-page-at-capacity"))
        no_children = add_child!(section_a, CT.SimpleParentPage(; title = "Parent Page With No Children", slug = "parent-page-with-no-children"))
        child_1 = add_child!(with_children, CT.SimpleChildPage(; title = "Child Page 1", slug = "child-page-1"))
        add_child!(at_capacity, CT.SimpleChildPage(; title = "Child Page 2", slug = "child-page-2"))
        unpublish!(reloaded(unpublished)); unpublish!(reloaded(sub))

        r = get(c, aurl("move"; page_id = page_a.id))                                     # test_page_move
        @test r.status == 200 && occursin("Section A", body_of(r))
        @test get(no_perms_client(), aurl("move"; page_id = page_a.id)).status == 302      # test_page_move_bad_permissions
        site_editor = fixture_user("siteeditor")                                           # test_user_without_bulk_delete_permission_can_move
        @test !can_delete(page_permissions(page_b, site_editor))
        cs = Client()
        force_login!(cs, cms_user("cmstest-other"; access_admin = true, groups = ["Site-wide editors"]))
        @test get(cs, aurl("move"; page_id = unpublished.id)).status == 200
        @test get(c, aurl("move_confirm"; page_to_move_id = page_a.id, destination_id = section_b.id)).status == 200   # test_page_move_confirm
        r = get(c, aurl("move_confirm"; page_to_move_id = page_b.id, destination_id = section_a.id))
        @test r.status == 302
        ms = cms_messages(c, r)
        @test length(ms) == 1 && occursin(page_b.slug, ms[1])
        r = post(c, aurl("move"; page_id = page_a.id), Dict("new_parent_page" => string(section_b.id)))   # (the move form goes to the confirmation)
        @test assert_redirects(r, aurl("move_confirm"; page_to_move_id = page_a.id, destination_id = section_b.id); fetch_redirect_response = false)

        # test_move_triggers_signals: pre_page_move before the move, page_moved (Wagtail's post_page_move) after it
        sp20_pre, sp20_post = Any[], Any[]
        sp20_pre_rec = (sender; kw...) -> (push!(sp20_pre, (sender, Dict(kw))); nothing)
        sp20_post_rec = (sender; kw...) -> (push!(sp20_post, (sender, Dict(kw), get_parent(reloaded(page_a)).id)); nothing)
        connect!(JuangoCMS.pre_page_move, sp20_pre_rec); connect!(page_moved, sp20_post_rec)
        moved = try
            signal_calls(Juango.pre_save) do                                               # (the move saves the page)
                r = post(c, aurl("move_confirm"; page_to_move_id = page_a.id, destination_id = section_b.id))
            end
        finally
            disconnect!(JuangoCMS.pre_page_move, sp20_pre_rec); disconnect!(page_moved, sp20_post_rec)
        end
        @test length(sp20_pre) == 1 && length(sp20_post) == 1
        let (sender, kw) = sp20_pre[1]
            @test sender === CT.SimplePage && kw[:instance].id == page_a.id
            @test kw[:parent_page_before].id == section_a.id && kw[:parent_page_after].id == section_b.id
            @test kw[:url_path_before] == "/home/section-a/hello-world/" && kw[:url_path_after] == "/home/section-b/hello-world/"
        end
        let (sender, kw, parent_then) = sp20_post[1]
            @test sender === CT.SimplePage && kw[:instance].id == page_a.id && parent_then == section_b.id
            @test kw[:parent_page_before].id == section_a.id && kw[:parent_page_after].id == section_b.id
            @test kw[:url_path_before] == "/home/section-a/hello-world/" && kw[:url_path_after] == "/home/section-b/hello-world/"
            @test kw[:instance_before] isa CT.SimplePage && kw[:instance_before].id == page_a.id
        end
        @test assert_redirects(r, aurl("explore"; parent_page_id = section_b.id))
        @test get_parent(reloaded(page_a)).id == section_b.id && reloaded(page_a).url_path == "/home/section-b/hello-world/" && tree_ok()
        with_hook("before_move_page", (req, page, dest) -> HttpResponse("Overridden!")) do   # test_before_move_page_hook(_post)
            @test body_of(get(c, aurl("move_confirm"; page_to_move_id = page_a.id, destination_id = root.id))) == "Overridden!"
            @test body_of(post(c, aurl("move_confirm"; page_to_move_id = page_a.id, destination_id = section_a.id))) == "Overridden!"
        end
        @test get_parent(reloaded(page_a)).id == section_b.id
        with_hook("after_move_page", (req, page) -> HttpResponse("Overridden!")) do          # test_after_move_page_hook
            @test body_of(post(c, aurl("move_confirm"; page_to_move_id = page_a.id, destination_id = section_a.id))) == "Overridden!"
        end
        @test get_parent(reloaded(page_a)).id == section_a.id
        @test get(c, aurl("move_confirm"; page_to_move_id = child_1.id, destination_id = no_children.id)).status == 200   # test_max_count_per_parent_child_can_move_to_parent_with_no_children
        r = post(c, aurl("move_confirm"; page_to_move_id = child_1.id, destination_id = no_children.id))
        @test r.status == 302
        ms = cms_messages(c, r)
        @test length(ms) == 1 && occursin(child_1.title, ms[1]) && get_parent(reloaded(child_1)).id == no_children.id
        @test get(c, aurl("move_confirm"; page_to_move_id = child_1.id, destination_id = at_capacity.id)).status == 200   # test_max_count_per_parent_prevents_move_to_parent_with_existing_child
        r = post(c, aurl("move_confirm"; page_to_move_id = child_1.id, destination_id = at_capacity.id))
        @test r.status == 302 && length(cms_messages(c, r)) == 1 && get_parent(reloaded(child_1)).id == no_children.id
    end
end

@testset "wagtail test_reorder_page: TestPageReorder" begin
    cms_block() do
        c, user = admin_login()
        index = add_child!(page_at("/home/"), CT.SimplePage(; title = "Simple", slug = "simple", content = "hello"))
        kids = [add_child!(index, CT.SimplePage(; title = "Child $i of SimplePage", slug = "child-$i", content = "hello")) for i in 1:3]
        reset!() = for (i, k) in enumerate(kids); move_page!(reloaded(k), reloaded(index), "last-child"); end
        pos(k, q = "") = post(c, aurl("set_page_position"; page_to_move_id = k.id) * q)
        @test get(c, aurl("set_page_position"; page_to_move_id = kids[1].id)).status == 405   # test_page_set_page_position_get_request_with_simple_page
        @test child_slugs(index) == ["child-1", "child-2", "child-3"]
        @test pos(kids[1]).status == 200 && child_slugs(index) == ["child-2", "child-3", "child-1"]   # test_..._without_position_argument_moves_it_to_the_end
        reset!()
        @test pos(kids[1], "?position=good").status == 200 && child_slugs(index) == ["child-2", "child-3", "child-1"]   # test_..._non_integer_position_moves_it_to_the_end
        reset!()
        @test pos(kids[3], "?position=0").status == 200 && child_slugs(index) == ["child-3", "child-1", "child-2"]   # test_page_move_page_position_up
        reset!()
        @test pos(kids[1], "?position=1").status == 200 && child_slugs(index) == ["child-2", "child-1", "child-3"]   # test_page_move_page_position_down
        reset!()
        @test pos(kids[1], "?position=0").status == 200 && child_slugs(index) == ["child-1", "child-2", "child-3"]   # test_page_move_page_position_to_the_same_position
        @test pos(kids[3], "?position=99").status == 200 && child_slugs(index) == ["child-1", "child-2", "child-3"]   # test_page_set_page_position_with_invalid_target_position
        cn = no_perms_client()
        @test post(cn, aurl("set_page_position"; page_to_move_id = kids[3].id) * "?position=0").status == 302
        @test child_slugs(index) == ["child-1", "child-2", "child-3"]
    end
end

# --- test_copy_page.py -----------------------------------------------------------------------------------------------

@testset "wagtail test_copy_page: TestPageCopy" begin
    function copy_setup()
        root = page_at("/home/")
        test_page = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = true, has_unpublished_changes = false))
        child = add_child!(test_page, CT.SimplePage(; title = "Child page", slug = "child-page", content = "hello", live = true, has_unpublished_changes = true))
        unpub = add_child!(test_page, CT.SimplePage(; title = "Unpublished Child page", slug = "unpublished-child-page", content = "hello", live = false, has_unpublished_changes = true))
        root, test_page, child, unpub
    end
    cms_block() do
        c, user = admin_login()
        root, test_page, child, unpub = copy_setup()
        r = get(c, aurl("copy"; page_id = test_page.id))                                  # test_page_copy
        @test r.status == 200 && "cms/admin/pages/copy.html" in r.templates
        @test occursin("name=\"copy_subpages\"", body_of(r)) && occursin("name=\"publish_copies\"", body_of(r))
        @test occursin("value=\"Hello world!\"", body_of(r)) && occursin("value=\"hello-world\"", body_of(r))
        @test get(c, aurl("copy"; page_id = 1000)).status == 404                          # test_page_copy_bad_id
        @test get(no_perms_client(), aurl("copy"; page_id = test_page.id)).status == 302   # test_page_copy_bad_permissions

        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello-world-2",   # test_page_copy_post
                                                              "new_parent_page" => string(root.id), "copy_subpages" => "", "publish_copies" => ""))
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id); fetch_redirect_response = false)
        copy = specific(get(objects(Page); path__startswith = root.path, slug = "hello-world-2"))
        @test copy isa CT.SimplePage && !copy.live && copy.has_unpublished_changes && isempty(get_children(copy)) && tree_ok()
        @test cms_messages(c, r) == ["Page 'Hello world 2' copied."]
        @test copy.owner_id == user.id

        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 3", "new_slug" => "hello-world-3",   # test_page_copy_post_copy_subpages
                                                              "new_parent_page" => string(root.id), "copy_subpages" => "on", "publish_copies" => ""))
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id); fetch_redirect_response = false)
        copy = specific(get(objects(Page); slug = "hello-world-3"))
        @test !copy.live && count(get_children(copy)) == 2
        kc = specific(first(filter(get_children(copy); slug = "child-page")))
        @test kc !== nothing && !kc.live && kc.has_unpublished_changes
        @test cms_messages(c, r) == ["Page 'Hello world 3' and 2 subpages copied."]

        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 4", "new_slug" => "hello-world-4",   # test_page_copy_post_copy_subpages_publish_copies
                                                              "new_parent_page" => string(root.id), "copy_subpages" => "on", "publish_copies" => "on"))
        copy = specific(get(objects(Page); slug = "hello-world-4"))
        @test copy.live && !copy.has_unpublished_changes
        @test specific(first(filter(get_children(copy); slug = "child-page"))).live
        @test !specific(first(filter(get_children(copy); slug = "unpublished-child-page"))).live
        @test tree_ok()

        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello-world-2",   # test_page_copy_post_new_parent
                                                              "new_parent_page" => string(test_page.id), "copy_subpages" => "", "publish_copies" => ""))
        @test assert_redirects(r, aurl("explore"; parent_page_id = test_page.id))
        @test exists(filter(objects(Page); slug = "hello-world-2", path__startswith = test_page.path, depth = test_page.depth + 1))

        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello-world",   # test_page_copy_post_existing_slug_within_same_parent_page
                                                              "new_parent_page" => string(root.id), "copy_subpages" => ""))
        @test r.status == 200
        @test r.context["errors"]["new_slug"] == ["This slug is already in use within the context of its parent page \"Welcome to the Wagtail test site!\""]
        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello-world",   # test_page_copy_post_and_subpages_to_same_tree_branch
                                                              "new_parent_page" => string(child.id), "copy_subpages" => "on"))
        @test r.status == 200 && r.context["errors"]["new_parent_page"] == ["You cannot copy a page into itself when copying subpages"]
        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello-world",   # test_page_copy_post_existing_slug_to_another_parent_page
                                                              "new_parent_page" => string(child.id), "copy_subpages" => ""))
        @test assert_redirects(r, aurl("explore"; parent_page_id = child.id))
        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello world!",   # test_page_copy_post_invalid_slug
                                                              "new_parent_page" => string(root.id), "copy_subpages" => ""))
        @test r.status == 200 && occursin("slug", lowercase(only(r.context["errors"]["new_slug"])))
        r = post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello wɜːld", "new_slug" => "hello-wɜːld",   # test_page_copy_post_valid_unicode_slug
                                                              "new_parent_page" => string(root.id), "copy_subpages" => ""))
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id))
        @test exists(filter(objects(Page); slug = "hello-wɜːld"))
    end
    cms_block() do                                                                          # test_page_copy_no_publish_permission_get / _post, test_page_copy_as_editor_*
        c, user = admin_login()
        root, test_page, child, unpub = copy_setup()
        g = create(Juango.Group; name = "cmstest Editors")
        grant_page_permission!(g, get(objects(Page); depth = 1), "add")
        grant_page_permission!(g, get(objects(Page); depth = 1), "change")
        ce = Client()
        force_login!(ce, cms_user("cmstest-editor"; access_admin = true, groups = ["cmstest Editors"]))
        r = get(ce, aurl("copy"; page_id = test_page.id))
        @test r.status == 200 && !occursin("name=\"publish_copies\"", body_of(r))
        r = post(ce, aurl("copy"; page_id = test_page.id), Dict("new_title" => "Hello world 2", "new_slug" => "hello-world-2",
                                                               "new_parent_page" => string(root.id), "copy_subpages" => "on", "publish_copies" => "on"))
        @test assert_redirects(r, aurl("explore"; parent_page_id = root.id))
        copy = specific(get(objects(Page); slug = "hello-world-2"))
        @test !copy.live && !specific(first(filter(get_children(copy); slug = "child-page"))).live   # (they may not publish: the copies aren't)
        with_hook("before_copy_page", (req, page) -> HttpResponse("Overridden!")) do        # test_before_copy_page_hook(_post)
            @test body_of(get(c, aurl("copy"; page_id = test_page.id))) == "Overridden!"
            @test body_of(post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "x", "new_slug" => "x", "new_parent_page" => string(root.id)))) == "Overridden!"
        end
        @test !exists(filter(objects(Page); slug = "x"))
        with_hook("after_copy_page", (req, page, new) -> (@test(new.slug == "y"); HttpResponse("Overridden!"))) do   # test_after_copy_page_hook
            @test body_of(post(c, aurl("copy"; page_id = test_page.id), Dict("new_title" => "y", "new_slug" => "y", "new_parent_page" => string(root.id)))) == "Overridden!"
        end
        @test exists(filter(objects(Page); slug = "y"))
    end
end

# --- test_revisions.py, test_view_draft.py ---------------------------------------------------------------------------

@testset "wagtail test_revisions: TestRevisions" begin
    cms_block() do
        c, user = admin_login()
        christmas = spage("/home/events/christmas/")
        christmas.title = "Last Christmas"
        christmas.date_from = Date(2013, 12, 25)
        christmas.body = "<p>Last Christmas I gave you my heart, but the very next day you gave it away</p>"
        last = save_revision!(christmas)
        last.created_at = DateTime(2013, 12, 25)
        save!(last)
        christmas.title = "This Christmas"
        christmas.date_from = Date(2014, 12, 25)
        christmas.body = "<p>This year, to save me from tears, I'll give it to someone special</p>"
        this = save_revision!(christmas)
        this.created_at = DateTime(2014, 12, 25)
        save!(this)
        r = get(c, aurl("revisions_index"; page_id = christmas.id))                       # (the history: Wagtail's moved to its history view)
        @test r.status == 200 && length(r.context["revisions"]) == 2
        @test occursin(aurl("revisions_view"; page_id = christmas.id, revision_id = last.id), body_of(r))
        r = get(c, aurl("revisions_view"; page_id = christmas.id, revision_id = last.id))  # test_preview_revision
        @test r.status == 200 && occursin("Last Christmas I gave you my heart", body_of(r))
        r = get(no_perms_client(), aurl("revisions_view"; page_id = christmas.id, revision_id = last.id))   # test_preview_revision_with_no_page_permissions_redirects_to_admin
        @test assert_redirects(r, aurl("home"); fetch_redirect_response = false)
        st = page_at("/home/events/saint-patrick/")                                        # test_preview_revision_forbidden_without_permission
        update!(filter(objects(GroupPagePermission); group__name = "Site-wide editors"); page_id = st.id)
        cs = Client()
        force_login!(cs, cms_user("cmstest-other"; access_admin = true, groups = ["Site-wide editors"]))
        @test get(cs, aurl("revisions_view"; page_id = christmas.id, revision_id = last.id)).status == 302
        r = get(c, aurl("revisions_revert"; page_id = christmas.id, revision_id = last.id))   # test_revert_revision
        @test r.status == 200 && occursin("Editing Event page", body_of(r))
        @test occursin("You are viewing a previous version of this page", join(String[string(m) for m in r.context["messages"]]))
        @test occursin("Last Christmas I gave you my heart", body_of(r))
        @test occursin("action=\"$(aurl("revisions_revert"; page_id = christmas.id, revision_id = last.id))", body_of(r))
        @test occursin("Replace current draft", body_of(r)) && occursin("Publish this version", body_of(r))
        r = post(c, aurl("revisions_revert"; page_id = christmas.id, revision_id = last.id),   # (replacing the draft with it)
                 Dict("title" => "Last Christmas", "slug" => "christmas", "date_from" => "2013-12-25", "audience" => "public",
                      "location" => "The North Pole", "cost" => "Free", "body" => "<p>Last Christmas I gave you my heart, but the very next day you gave it away</p>",
                      EVENT_FORMSETS...))
        @test assert_redirects(r, aurl("edit"; page_id = christmas.id); fetch_redirect_response = false)
        @test occursin("has been replaced with version from", only(cms_messages(c, r)))
        @test latest_revision_as_object(reloaded(christmas)).title == "Last Christmas"
    end
end

@testset "wagtail test_view_draft: TestDraftAccess" begin
    cms_block() do
        c, user = admin_login()
        root = page_at("/home/")
        child = add_child!(root, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        child.content = "Draft content"
        save_revision!(child)
        r = get(c, aurl("view_draft"; page_id = child.id))                                # test_draft_access_admin
        @test r.status == 200 && "tests/simple_page.html" in r.templates && r.context["page"].content == "Draft content"
        r = get(Client(), aurl("view_draft"; page_id = child.id))                         # test_draft_access_unauthorised (not logged in: the login page)
        @test r.status == 302 && occursin(aurl("login"), something(Juango.getheader(r, "Location"), ""))
        @test get(no_perms_client(), aurl("view_draft"; page_id = child.id)).status == 302
        ce = Client()                                                                      # test_draft_access_authorised (an editor of the page)
        g = create(Juango.Group; name = "cmstest Editors")
        grant_page_permission!(g, root, "change")
        force_login!(ce, cms_user("cmstest-editor"; access_admin = true, groups = ["cmstest Editors"]))
        r = get(ce, aurl("view_draft"; page_id = child.id))
        @test r.status == 200 && r.context["page"].content == "Draft content"
    end
end

# --- the dashboard, logging in and the page chooser ------------------------------------------------------------------

@testset "cms admin: dashboard, login and page chooser" begin
    cms_block() do
        r = get(Client(), aurl("home"))                                                    # (not logged in: the login page, with next)
        @test r.status == 302 && startswith(Juango.getheader(r, "Location"), aurl("login"))
        cms_user("cmstest-admin"; superuser = true)
        u = get(objects(Juango.User); username = "cmstest-admin")
        Juango.set_password!(u, "password"); save!(u)
        c = Client()
        @test get(c, aurl("login")).status == 200
        r = post(c, aurl("login"), Dict("username" => "cmstest-admin", "password" => "wrong"))
        @test r.status == 200 && occursin("Please enter a correct username and password", body_of(r))
        r = post(c, aurl("login"), Dict("username" => "cmstest-admin", "password" => "password"))
        @test assert_redirects(r, aurl("home"))
        @test assert_redirects(get(c, aurl("login")), aurl("home"); fetch_redirect_response = false)   # (logged in already)
        r = get(c, aurl("home"))
        @test r.status == 200 && occursin("Dashboard", body_of(r))
        r = post(c, aurl("logout"))
        @test assert_redirects(r, aurl("login"))
        @test get(c, aurl("home")).status == 302

        nc = Client()                                                                      # (a user without access_admin is refused)
        force_login!(nc, cms_user("cmstest-other"))
        r = get(nc, aurl("home"))
        @test r.status == 302 && startswith(Juango.getheader(r, "Location"), aurl("login"))
        @test "You do not have permission to access the admin" in cms_messages(nc, r)

        c, user = admin_login()
        r = get(c, aurl("choose_page"))                                                    # (the chooser: the root's children)
        @test r.status == 200 && any(p -> p["title"] == "Welcome to the Wagtail test site!", r.context["pages"])
        home = page_at("/home/")
        r = get(c, aurl("choose_page"); data = Dict("parent" => string(home.id), "target_models" => "cmstests.eventindex"))
        rows = r.context["pages"]
        @test any(p -> p["title"] == "Events" && p["choosable"], rows) && all(p -> p["title"] == "Events" || !p["choosable"], rows)
        r = get(c, aurl("choose_page"); data = Dict("q" => "christmas"))
        @test [p["title"] for p in r.context["pages"]] == ["Christmas"]
        @test occursin("data-page=", body_of(r))
    end
end
