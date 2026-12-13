# Autosave (src/admin/autosave.jl): the page and snippet editors' JSON responses, outdated and overwritten revisions, and
# hydrating a create view, with Wagtail's own tests ported: wagtail/admin/tests/pages/test_create_page.py's and
# test_edit_page.py's JSON, autosave and hydrate tests, and wagtail/snippets/tests/test_edit_view.py's
# (TestSnippetEditView, TestEditRevisionSnippet, TestEditDraftStateSnippet). The rest of those files are in cms_admin.jl
# and cms_snippets_views.jl. Left out, each noted where it would be: editing sessions (JuangoCMS has none), Wagtail's
# workflow status and privacy dialogs (JuangoCMS's are fetched when opened), and the " (simple page)" Wagtail's test
# SimplePage adds to its admin title.
# julia --project=test lib/JuangoCMS/test/cms_autosave.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

const ED_AS_JSON = Dict("Accept" => "application/json")
ed_as_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
ed_as_json(r) = Juango.JSON.parse(text(r))
ed_as_is_json(r) = startswith(something(Juango.getheader(r, "Content-Type"), ""), "application/json")
"The w-teleport templates of some HTML: (target, mode) => their content."
ed_as_templates(html) =
    Dict((m[1], m[2]) => m[3] for m in eachmatch(r"<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"([^\"]*)\" data-w-teleport-mode-value=\"([^\"]*)\">(.*?)</template>"s, html))
"A template's text as the page shows it (its HTML entities decoded)."
ed_as_text(s) = strip(replace(string(s), "&#x27;" => "'", "&#39;" => "'", "&quot;" => "\"", "&lt;" => "<", "&gt;" => ">", "&amp;" => "&"))
ed_as_side_panels(ts) = sort([k[1] for k in keys(ts) if startswith(k[1], "[data-side-panel=") && k[2] == "innerHTML"])
"The editor's form tag (`form[data-edit-form]`), and one of its attributes."
ed_as_form(html) = (m = match(r"<form\b(?:[^>\"]|\"[^\"]*\")*\bdata-edit-form\b(?:[^>\"]|\"[^\"]*\")*>", html); m === nothing ? nothing : m.match)
ed_as_attr(tag, name) = (m = match(Regex("\\s$name=\"([^\"]*)\""), tag); m === nothing ? nothing : m.captures[1])
ed_as_input(html, name) = (m = match(Regex("<input type=\"hidden\" name=\"$name\" value=\"([^\"]*)\""), html); m === nothing ? nothing : m.captures[1])
ed_as_revisions(obj) = collect(order_by(JuangoCMS.object_revisions(obj), "id"))
ed_as_reload_rev(rev) = get(objects(Revision); id = rev.id)
const ED_AS_INVALID = Dict("success" => false, "error_code" => "invalid_revision", "error_message" => "Saving will overwrite a newer version.")
"Wagtail's autosave assertions on the form: `w-autosave` in its controllers and actions, the interval (or none of it)."
function ed_as_autosave_on(html, interval)
    f = ed_as_form(html)
    f === nothing && return false
    "w-autosave" in split(ed_as_attr(f, "data-controller")) &&
        issubset(["w-unsaved:add->w-autosave#save:prevent", "w-autosave:success->w-unsaved#clear"], split(ed_as_attr(f, "data-action"))) &&
        ed_as_attr(f, "data-w-autosave-interval-value") == string(interval)
end
function ed_as_autosave_off(html)
    f = ed_as_form(html)
    f !== nothing && !("w-autosave" in split(ed_as_attr(f, "data-controller"))) && !occursin("w-autosave", ed_as_attr(f, "data-action")) &&
        ed_as_attr(f, "data-w-autosave-interval-value") === nothing
end

# --- test_create_page.py ------------------------------------------------------------------------------------------------

@testset "wagtail test_create_page: TestPageCreation (JSON responses)" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        c = Client(); user = cms_login(c)
        add = ed_as_url("add"; app = "cmstests", model = "simplepage", parent_page_id = root_page.id)
        # (the create view's form: autosave on, Wagtail's default interval)
        @test ed_as_autosave_on(text(get(c, add)), 500)
        # test_create_simplepage_post_invalid_with_json_response
        r = post(c, add, Dict("title" => "", "content" => "Some content", "slug" => "hello-world"); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r)
        @test ed_as_json(r) == Dict("success" => false, "error_code" => "validation_error",
                                    "error_message" => "There are validation errors, click save to highlight them.")
        # test_create_simplepage_post_with_json_response
        r = post(c, add, Dict("title" => "New page", "content" => "hello world", "slug" => "hello-world"); headers = ED_AS_JSON)
        page = specific(get(objects(Page); path__startswith = root_page.path, slug = "hello-world"))
        @test r.status == 200 && ed_as_is_json(r)
        revision = JuangoCMS.latest_revision_of(page)
        j = ed_as_json(r)
        edit_url = ed_as_url("edit"; page_id = page.pk)
        @test j["success"] == true && j["pk"] == page.pk && j["revision_id"] == revision.pk
        @test j["revision_created_at"] == JuangoCMS.revision_created_at_iso(revision)
        @test j["field_updates"] == Dict()
        @test j["comments"] == Dict("comments" => Any[], "user" => string(user.pk), "authors" => Dict())
        @test j["url"] == edit_url && j["hydrate_url"] == "$edit_url?_w_hydrate_create_view=1"
        @test page.title == "New page" && page.draft_title == "New page" && page isa CT.SimplePage
        @test !page.live && page.first_published_at === nothing
        @test all(isempty, Juango.find_problems(Page))
    end
    cms_block() do
        root_page = get(objects(Page); id = 2)
        c = Client(); cms_login(c)
        add = ed_as_url("add"; app = "cmstests", model = "simplepage", parent_page_id = root_page.id)
        post_data = Dict("title" => "New page!", "content" => "Some content", "slug" => "hello-world")
        blocked = Dict("success" => false, "error_code" => "blocked_by_hook", "error_message" => "Request to create page was blocked by hook.")
        check(req, parent_page, page_class) = (@test(req isa Juango.Request); @test(parent_page.id == root_page.id); @test(page_class === CT.SimplePage))
        non_json = (req, p, T) -> (check(req, p, T); HttpResponse("Overridden!"))
        as_json = (req, p, T) -> (check(req, p, T); Juango.JsonResponse(Dict("status" => "purple")))
        # test_before_create_page_hook_with_json_response
        r = with_hook(() -> get(c, add; headers = ED_AS_JSON), "before_create_page", non_json)
        @test r.status == 400 && ed_as_json(r) == blocked
        r = with_hook(() -> get(c, add; headers = ED_AS_JSON), "before_create_page", as_json)
        @test r.status == 200 && ed_as_json(r) == Dict("status" => "purple")
        # test_before_create_page_hook_post_with_json_response
        r = with_hook(() -> post(c, add, post_data; headers = ED_AS_JSON), "before_create_page", non_json)
        @test r.status == 400 && ed_as_json(r) == blocked
        @test !exists(filter(objects(Page); title = "New page!"))
        r = with_hook(() -> post(c, add, post_data; headers = ED_AS_JSON), "before_create_page", as_json)
        @test r.status == 200 && ed_as_json(r) == Dict("status" => "purple")
        @test !exists(filter(objects(Page); title = "New page!"))
        # test_after_create_page_hook_with_json_response
        check2(req, page) = (@test(req isa Juango.Request); @test(page isa CT.SimplePage); @test(page.first_published_at === nothing); @test(page.last_published_at === nothing))
        r = with_hook(() -> post(c, add, post_data; headers = ED_AS_JSON), "after_create_page", (req, p) -> (check2(req, p); HttpResponse("Overridden!")))
        @test r.status == 200 && ed_as_json(r)["success"] == true
        @test exists(filter(objects(Page); title = "New page!"))
        r = with_hook(() -> post(c, add, Dict("title" => "Another new page!", "content" => "Some content", "slug" => "hello-another-world"); headers = ED_AS_JSON),
                      "after_create_page", (req, p) -> (check2(req, p); Juango.JsonResponse(Dict("status" => "purple"))))
        @test r.status == 200 && ed_as_json(r) == Dict("status" => "purple")
        @test exists(filter(objects(Page); title = "Another new page!"))
    end
end

# --- test_edit_page.py --------------------------------------------------------------------------------------------------

"Wagtail's TestPageEdit setUp: a published SimplePage under the home page (its revision the only one), the superuser logged in."
function ed_as_edit_setup()
    root_page = get(objects(Page); id = 2)
    child = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
    publish!(save_revision!(child))
    child_page = specific(get(objects(Page); id = child.id))
    c = Client()
    user = cms_login(c)
    (; c, user, root_page, child_page, edit = ed_as_url("edit"; page_id = child_page.id))
end
ed_as_post_data(title; kw...) = merge(Dict{String,Any}("title" => title, "content" => "Some content", "slug" => "hello-world"),
                                      Dict{String,Any}(string(k) => v for (k, v) in kw))

@testset "wagtail test_edit_page: TestPageEdit (JSON responses, autosave, hydrate)" begin
    cms_block() do
        s = ed_as_edit_setup()
        # test_page_edit (autosave defaults to enabled with a 500 ms interval)
        r = get(s.c, s.edit)
        @test r.status == 200 && ed_as_autosave_on(text(r), 500)
        # test_loaded_revision_id_and_timestamp_included_in_form
        revision = JuangoCMS.latest_revision_of(s.child_page)
        f = text(r)
        @test ed_as_input(f, "loaded_revision_id") == string(revision.pk)
        @test ed_as_input(f, "loaded_revision_created_at") == JuangoCMS.revision_created_at_iso(revision)
        # test_page_edit_post_with_json_response
        @test length(ed_as_revisions(s.child_page)) == 1
        loaded = JuangoCMS.latest_revision_of(s.child_page)
        r = post(s.c, s.edit, ed_as_post_data("I've been edited!"; loaded_revision_id = loaded.pk,
                                              loaded_revision_created_at = JuangoCMS.revision_created_at_iso(loaded)); headers = ED_AS_JSON)
        @test r.status == 200 && ed_as_is_json(r)
        j = ed_as_json(r)
        @test j["success"] == true && j["pk"] == s.child_page.pk && j["field_updates"] == Dict()
        @test length(ed_as_revisions(s.child_page)) == 2
        @test j["revision_id"] != loaded.pk
        revision = get(objects(Revision); id = j["revision_id"])
        @test j["revision_created_at"] == JuangoCMS.revision_created_at_iso(revision)
        @test revision.content["title"] == "I've been edited!"
        @test j["comments"] == Dict("comments" => Any[], "user" => string(s.user.pk), "authors" => Dict())
        ts = ed_as_templates(j["html"])
        @test ed_as_side_panels(ts) == ["[data-side-panel='status']"]           # (only the status side panel)
        # (the workflow status and privacy dialogs: JuangoCMS's aren't in the page, they're fetched when opened)
        @test haskey(ts, ("header [data-w-breadcrumbs]", "outerHTML"))
        @test !occursin("w-slim-header-buttons", ts[("header [data-w-breadcrumbs]", "outerHTML")])      # (already on the page)
        @test !haskey(ts, ("[data-side-panel-toggle]:last-of-type", "afterend"))                       # (the history link: already there)
        @test !haskey(ts, ("#header-title span", "textContent"))               # (for pages the title is the title field)
        @test ed_as_text(ts[("head title", "textContent")]) == "Editing Simple page: I've been edited! - JuangoCMS"
        @test !haskey(ts, ("form[data-edit-form]", "afterbegin"))              # (the form has its loaded revision)
        # (editing sessions: JuangoCMS has none)
        child_page_new = get(objects(CT.SimplePage); id = s.child_page.id)
        @test child_page_new.has_unpublished_changes
        @test child_page_new.title == s.child_page.title && child_page_new.content == s.child_page.content && child_page_new.slug == s.child_page.slug
        @test child_page_new.draft_title == "I've been edited!"
    end
    cms_block() do
        s = ed_as_edit_setup()
        # test_save_outdated_revision_with_json_response
        loaded = JuangoCMS.latest_revision_of(s.child_page)
        s.child_page.title = "Someone else edited after the page is loaded"
        other_revision = save_revision!(s.child_page; user = s.user)
        @test length(ed_as_revisions(s.child_page)) == 2
        r = post(s.c, s.edit, ed_as_post_data("Just another edit submitted after the other edit is done"; loaded_revision_id = loaded.pk); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test get(objects(Page); id = s.child_page.id).title == "Hello world!"
        @test length(ed_as_revisions(s.child_page)) == 2
        @test ed_as_reload_rev(loaded).content["title"] == "Hello world!"
        @test ed_as_reload_rev(other_revision).content["title"] == "Someone else edited after the page is loaded"
        @test JuangoCMS.latest_revision_of(get(objects(Page); id = s.child_page.id)).id == other_revision.id
    end
    cms_block() do
        s = ed_as_edit_setup()
        # test_save_outdated_revision_timestamp_with_json_response
        loaded = JuangoCMS.latest_revision_of(s.child_page)
        loaded_at = JuangoCMS.revision_created_at_iso(loaded)
        sleep(1.1)              # (the databases keep seconds: Wagtail's microseconds tell the overwrite apart)
        s.child_page.title = "Someone else edited after the page is loaded"
        save_revision!(s.child_page; overwrite_revision = loaded)
        @test length(ed_as_revisions(s.child_page)) == 1
        r = post(s.c, s.edit, ed_as_post_data("Just another edit submitted after the other edit is done"; loaded_revision_id = loaded.pk,
                                              loaded_revision_created_at = loaded_at); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test get(objects(Page); id = s.child_page.id).title == "Hello world!"
        @test length(ed_as_revisions(s.child_page)) == 1
        @test ed_as_reload_rev(loaded).content["title"] == "Someone else edited after the page is loaded"
        @test JuangoCMS.latest_revision_of(get(objects(Page); id = s.child_page.id)).id == loaded.id
    end
    cms_block() do
        s = ed_as_edit_setup()
        # test_page_edit_post_with_overwrite_revision_and_json_response
        loaded = JuangoCMS.latest_revision_of(s.child_page)
        s.child_page.title = "A changed title"
        revision = save_revision!(s.child_page; user = s.user)
        @test length(ed_as_revisions(s.child_page)) == 2
        r = post(s.c, s.edit, ed_as_post_data("I've been edited again!"; loaded_revision_id = loaded.pk, overwrite_revision_id = revision.id); headers = ED_AS_JSON)
        @test r.status == 200 && ed_as_is_json(r)
        revision = ed_as_reload_rev(revision)
        j = ed_as_json(r)
        @test j["success"] == true && j["pk"] == s.child_page.pk && j["revision_id"] == revision.pk
        @test j["revision_created_at"] == JuangoCMS.revision_created_at_iso(revision)
        child_page_new = get(objects(CT.SimplePage); id = s.child_page.id)
        @test child_page_new.has_unpublished_changes && child_page_new.title == "Hello world!" && child_page_new.draft_title == "I've been edited again!"
        @test length(ed_as_revisions(s.child_page)) == 2
        @test JuangoCMS.latest_revision_of(child_page_new).id == revision.id
        @test revision.content["title"] == "I've been edited again!"
    end
    cms_block() do
        s = ed_as_edit_setup()
        # test_overwrite_non_latest_revision
        s.child_page.title = "A changed title"
        user_revision = save_revision!(s.child_page; user = s.user)
        s.child_page.title = "Someone else's changed title"
        later_revision = save_revision!(s.child_page)
        @test length(ed_as_revisions(s.child_page)) == 3
        r = post(s.c, s.edit, ed_as_post_data("I've been edited again!"; overwrite_revision_id = user_revision.id); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test get(objects(Page); id = s.child_page.id).title == "Hello world!"
        @test length(ed_as_revisions(s.child_page)) == 3
        @test ed_as_reload_rev(user_revision).content["title"] == "A changed title"
        @test ed_as_reload_rev(later_revision).content["title"] == "Someone else's changed title"
        @test JuangoCMS.latest_revision_of(get(objects(Page); id = s.child_page.id)).id == later_revision.id
        # (an overwrite_revision_id of no revision, without JSON: the editor says so, Wagtail's PermissionDenied message)
        r = post(s.c, s.edit, ed_as_post_data("I've been edited again!"; overwrite_revision_id = 999999))
        @test r.status == 200 && "Cannot overwrite a revision that does not exist." in cms_messages(s.c, r)
        @test length(ed_as_revisions(s.child_page)) == 3
    end
    cms_block() do
        s = ed_as_edit_setup()
        # test_get_hydrate_create_view
        r = get(s.c, s.edit * "?_w_hydrate_create_view=1")
        @test r.status == 200 && "cms/admin/includes/edit_partials.html" in r.templates
        ts = ed_as_templates(text(r))
        # (the status and preview side panels; the preview panel with the edit view's preview URL)
        @test ed_as_side_panels(ts) == ["[data-side-panel='preview']", "[data-side-panel='status']"]
        @test occursin("data-w-preview-url-value=\"$(ed_as_url("preview_on_edit"; page_id = s.child_page.id))\"", ts[("[data-side-panel='preview']", "innerHTML")])
        # (the workflow status and privacy dialogs: JuangoCMS's are fetched when opened)
        @test occursin("<nav id=\"w-slim-header-buttons\">", ts[("header [data-w-breadcrumbs]", "outerHTML")])
        @test occursin("<a class=\"button button-small button-secondary\" href=\"$(ed_as_url("history"; page_id = s.child_page.id))\">",
                       ts[("[data-side-panel-toggle]:last-of-type", "afterend")])
        @test !haskey(ts, ("#header-title span", "textContent"))
        @test ed_as_text(ts[("head title", "textContent")]) == "Editing Simple page: Hello world! - JuangoCMS"
        latest = JuangoCMS.latest_revision_of(s.child_page)
        @test ed_as_input(ts[("form[data-edit-form]", "afterbegin")], "loaded_revision_id") == string(latest.pk)
        @test ed_as_input(ts[("form[data-edit-form]", "afterbegin")], "loaded_revision_created_at") == JuangoCMS.revision_created_at_iso(latest)
        # (the editing sessions module: JuangoCMS has no editing sessions)
        # test_save_with_json_response_does_not_affect_sessions: no editing sessions
    end
    cms_block() do
        s = ed_as_edit_setup()
        # test_page_edit_post_when_locked_with_json_response
        s.child_page.locked = true; save!(s.child_page)
        r = post(s.c, s.edit, ed_as_post_data("I've been edited!"); headers = ED_AS_JSON)
        @test r.status == 400
        @test ed_as_json(r) == Dict("success" => false, "error_code" => "locked", "error_message" => "The page could not be saved as it is locked.")
        @test !get(objects(CT.SimplePage); id = s.child_page.id).has_unpublished_changes
    end
    cms_block() do
        s = ed_as_edit_setup()
        post_data = ed_as_post_data("I've been edited!"; slug = "hello-world-new")
        blocked = Dict("success" => false, "error_code" => "blocked_by_hook", "error_message" => "Request to edit page was blocked by hook.")
        non_json = (req, page) -> HttpResponse("Overridden!")
        as_json = (req, page) -> Juango.JsonResponse(Dict("status" => "purple"))
        draft_title() = latest_revision_as_object(get(objects(Page); id = s.child_page.id)).title
        # test_before_edit_page_hook_with_json_response
        r = with_hook(() -> get(s.c, s.edit; headers = ED_AS_JSON), "before_edit_page", non_json)
        @test r.status == 400 && ed_as_json(r) == blocked
        r = with_hook(() -> get(s.c, s.edit; headers = ED_AS_JSON), "before_edit_page", as_json)
        @test r.status == 200 && ed_as_json(r) == Dict("status" => "purple")
        # test_before_edit_page_hook_post_with_json_response
        r = with_hook(() -> post(s.c, s.edit, post_data; headers = ED_AS_JSON), "before_edit_page", non_json)
        @test r.status == 400 && ed_as_json(r) == blocked
        @test draft_title() == "Hello world!"
        r = with_hook(() -> post(s.c, s.edit, post_data; headers = ED_AS_JSON), "before_edit_page", as_json)
        @test r.status == 200 && ed_as_json(r) == Dict("status" => "purple")
        @test draft_title() == "Hello world!"
        # test_after_edit_page_hook_with_json_response
        r = with_hook(() -> post(s.c, s.edit, post_data; headers = ED_AS_JSON), "after_edit_page", non_json)
        @test r.status == 200 && ed_as_json(r)["success"] == true
        @test draft_title() == "I've been edited!"
        r = with_hook(() -> post(s.c, s.edit, ed_as_post_data("I've been edited again!"; slug = "hello-world-new"); headers = ED_AS_JSON), "after_edit_page", as_json)
        @test r.status == 200 && ed_as_json(r) == Dict("status" => "purple")
        @test draft_title() == "I've been edited again!"
    end
    cms_block(; WAGTAIL_AUTOSAVE_INTERVAL = 0) do
        s = ed_as_edit_setup()
        # test_autosave_disabled
        r = get(s.c, s.edit)
        @test r.status == 200 && ed_as_autosave_off(text(r))
    end
    cms_block(; WAGTAIL_AUTOSAVE_INTERVAL = 2000) do
        s = ed_as_edit_setup()
        # test_autosave_custom_interval
        r = get(s.c, s.edit)
        @test r.status == 200 && ed_as_autosave_on(text(r), 2000)
    end
end

# --- snippets' test_edit_view.py ----------------------------------------------------------------------------------------

"Wagtail's TestEditRevisionSnippet setUp: a RevisableModel with the text \"foo\", the superuser logged in."
function ed_as_snippet_setup(T = ST.RevisableModel; kw...)
    test_snippet = create(T; text = "foo", kw...)
    c, user = sn_login()
    (; c, user, test_snippet, edit = sn_url(T, "edit", test_snippet))
end
ed_as_snippet_text(s) = get(objects(typeof(s.test_snippet)); pk = s.test_snippet.pk).text

@testset "wagtail snippets test_edit_view: TestSnippetEditView, TestEditRevisionSnippet (autosave, hydrate)" begin
    sn_block() do
        # TestSnippetEditView.test_get_hydrate_create_view (an Advert: no revisions)
        advert = create(CT.Advert; text = "test_advert", url = "http://www.example.com/")
        c, _ = sn_login()
        r = get(c, sn_url(CT.Advert, "edit", advert) * "?_w_hydrate_create_view=1")
        @test r.status == 200 && "cms/admin/includes/edit_partials.html" in r.templates
        ts = ed_as_templates(text(r))
        @test ed_as_side_panels(ts) == ["[data-side-panel='status']"]
        @test haskey(ts, ("header [data-w-breadcrumbs]", "outerHTML"))
        @test occursin("<nav id=\"w-slim-header-buttons\">", ts[("header [data-w-breadcrumbs]", "outerHTML")])
        # (a model without revisions: no loaded revision's inputs)
        @test !haskey(ts, ("form[data-edit-form]", "afterbegin"))
    end
    sn_block() do
        s = ed_as_snippet_setup()
        # TestEditRevisionSnippet.test_get_hydrate_create_view
        latest = save_revision!(s.test_snippet; user = s.user)
        r = get(s.c, s.edit * "?_w_hydrate_create_view=1")
        @test r.status == 200 && "cms/admin/includes/edit_partials.html" in r.templates
        ts = ed_as_templates(text(r))
        @test ed_as_side_panels(ts) == ["[data-side-panel='status']"]
        @test occursin("<nav id=\"w-slim-header-buttons\">", ts[("header [data-w-breadcrumbs]", "outerHTML")])
        @test occursin("href=\"$(sn_url(ST.RevisableModel, "history", s.test_snippet))\"", ts[("[data-side-panel-toggle]:last-of-type", "afterend")])
        @test ed_as_text(ts[("#header-title span", "textContent")]) == "foo"
        @test ed_as_input(ts[("form[data-edit-form]", "afterbegin")], "loaded_revision_id") == string(latest.pk)
        @test ed_as_input(ts[("form[data-edit-form]", "afterbegin")], "loaded_revision_created_at") == JuangoCMS.revision_created_at_iso(ed_as_reload_rev(latest))
        # (the edit view's own form: the loaded revision's inputs, autosave on)
        h = text(get(s.c, s.edit))
        @test ed_as_input(h, "loaded_revision_id") == string(latest.pk) && ed_as_autosave_on(h, 500)
    end
    sn_block() do
        s = ed_as_snippet_setup()
        # test_save_outdated_revision_with_json_response
        s.test_snippet.text = "Initial revision"
        revision = save_revision!(s.test_snippet; user = s.user)
        s.test_snippet.text = "Latest revision"
        save_revision!(s.test_snippet)
        @test length(ed_as_revisions(s.test_snippet)) == 2
        r = post(s.c, s.edit, Dict("text" => "Updated revision", "loaded_revision_id" => revision.pk); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test length(ed_as_revisions(s.test_snippet)) == 2
        @test ed_as_reload_rev(revision).content["text"] == "Initial revision"
    end
    sn_block() do
        s = ed_as_snippet_setup()
        # test_save_outdated_revision_timestampwith_json_response
        s.test_snippet.text = "Initial revision"
        revision = save_revision!(s.test_snippet; user = s.user)
        loaded_at = JuangoCMS.revision_created_at_iso(ed_as_reload_rev(revision))
        sleep(1.1)              # (the databases keep seconds: Wagtail's microseconds tell the overwrite apart)
        s.test_snippet.text = "Latest revision"
        save_revision!(s.test_snippet; user = s.user, overwrite_revision = revision)
        @test length(ed_as_revisions(s.test_snippet)) == 1
        r = post(s.c, s.edit, Dict("text" => "Updated revision", "loaded_revision_id" => revision.pk, "loaded_revision_created_at" => loaded_at); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test length(ed_as_revisions(s.test_snippet)) == 1
        @test ed_as_reload_rev(revision).content["text"] == "Latest revision"
    end
    sn_block() do
        s = ed_as_snippet_setup()
        # test_overwrite_revision_with_json_response
        s.test_snippet.text = "Initial revision"
        initial_revision = save_revision!(s.test_snippet)
        s.test_snippet.text = "Changed via a previous autosave"
        revision = save_revision!(s.test_snippet; user = s.user)
        @test length(ed_as_revisions(s.test_snippet)) == 2
        r = post(s.c, s.edit, Dict("text" => "Updated revision", "loaded_revision_id" => initial_revision.pk, "overwrite_revision_id" => revision.pk); headers = ED_AS_JSON)
        @test r.status == 200 && ed_as_is_json(r)
        revision = ed_as_reload_rev(revision)
        j = ed_as_json(r)
        @test j["success"] === true && j["pk"] == s.test_snippet.pk && j["revision_id"] == revision.pk
        @test j["revision_created_at"] == JuangoCMS.revision_created_at_iso(revision)
        @test j["field_updates"] == Dict()
        ts = ed_as_templates(j["html"])
        @test haskey(ts, ("[data-side-panel='status']", "innerHTML"))
        @test haskey(ts, ("header [data-w-breadcrumbs]", "outerHTML"))
        @test ed_as_text(ts[("#header-title span", "textContent")]) == "Updated revision"
        @test ed_as_text(ts[("head title", "textContent")]) == "Editing revisable model: Updated revision - JuangoCMS"
        @test length(ed_as_revisions(s.test_snippet)) == 2
        @test revision.content["text"] == "Updated revision"
    end
    sn_block() do
        s = ed_as_snippet_setup()
        # test_overwrite_non_latest_revision
        s.test_snippet.text = "Initial revision"
        initial_revision = save_revision!(s.test_snippet; user = s.user)
        s.test_snippet.text = "First update via autosave"
        user_revision = save_revision!(s.test_snippet; user = s.user)
        s.test_snippet.text = "Someone else's changed text"
        later_revision = save_revision!(s.test_snippet)
        @test length(ed_as_revisions(s.test_snippet)) == 3
        r = post(s.c, s.edit, Dict("text" => "Updated revision", "loaded_revision_id" => initial_revision.id, "overwrite_revision_id" => user_revision.id); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test ed_as_snippet_text(s) == "foo"
        @test length(ed_as_revisions(s.test_snippet)) == 3
        @test ed_as_reload_rev(user_revision).content["text"] == "First update via autosave"
        @test ed_as_reload_rev(later_revision).content["text"] == "Someone else's changed text"
        @test JuangoCMS.latest_revision_of(get(objects(ST.RevisableModel); pk = s.test_snippet.pk)).id == later_revision.id
    end
    sn_block() do
        s = ed_as_snippet_setup()
        # test_overwrite_nonexistent_revision
        s.test_snippet.text = "Initial revision"
        user_revision = save_revision!(s.test_snippet; user = s.user)
        @test length(ed_as_revisions(s.test_snippet)) == 1
        r = post(s.c, s.edit, Dict("text" => "Updated revision", "overwrite_revision_id" => 999999); headers = ED_AS_JSON)
        @test r.status == 400 && ed_as_is_json(r) && ed_as_json(r) == ED_AS_INVALID
        @test ed_as_snippet_text(s) == "foo"
        @test length(ed_as_revisions(s.test_snippet)) == 1
        latest = JuangoCMS.latest_revision_of(get(objects(ST.RevisableModel); pk = s.test_snippet.pk))
        @test latest.id == user_revision.id && latest.content["text"] == "Initial revision"
        # test_save_with_json_response_does_not_affect_sessions: no editing sessions
    end
end

@testset "wagtail snippets test_edit_view: TestEditDraftStateSnippet (autosave settings)" begin
    sn_block(; WAGTAIL_AUTOSAVE_INTERVAL = 0) do
        s = ed_as_snippet_setup(ST.DraftStateCustomPrimaryKeyModel; custom_id = "custom/1")
        # test_autosave_disabled
        r = get(s.c, s.edit)
        @test r.status == 200 && ed_as_autosave_off(text(r))
    end
    sn_block(; WAGTAIL_AUTOSAVE_INTERVAL = 2000) do
        s = ed_as_snippet_setup(ST.DraftStateCustomPrimaryKeyModel; custom_id = "custom/1")
        # test_autosave_custom_interval
        r = get(s.c, s.edit)
        @test r.status == 200 && ed_as_autosave_on(text(r), 2000)
    end
end
