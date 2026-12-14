# Editing sessions (src/admin/editing_sessions.jl) and the content checker (src/admin/content_checker.jl), with Wagtail's
# own tests ported: wagtail/admin/tests/test_editing_sessions.py (TestPingView, TestCleanup, TestReleaseView,
# TestModuleInEditView and its snippet subclasses) and test_userbar.py's TestContentCheckerConfig and
# TestUserbarHooksForChecksPanel. Juango has no freeze_time: the times are set relative to now (Wagtail's TIMESTAMP_1..4 are
# seconds ago, TIMESTAMP_IDLE 15 minutes ago, TIMESTAMP_PAST 90 minutes ago) and the sessions' times are compared with what
# the database kept. Left out: test_ping_with_multiple_revisions_since_own_revision, test_ping_with_new_revision_that_has_no_user,
# test_ping_new_session_with_revision (their parts are in test_ping_with_revision and test_ping_session_ordering), the
# userbar's icon sprite (JuangoCMS's userbar has no icons), test_deprecated_accessibility_item (no AccessibilityItem
# alias), and the checker's browser side (axe-core isn't shipped). The sessions' script runs in cms_browser.jl.
# julia --project=test lib/JuangoCMS/test/cms_editing_sessions.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

module Sp20EsTests
using Juango, JuangoCMS
"Wagtail's FeatureCompleteToy: a model with a ModelViewSet, neither a page nor a snippet."
@model struct Sp20Toy
    name = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_sp20_toy")
end
"A model registered nowhere in the admin (Wagtail's test pings a PageLogEntry)."
@model struct Sp20Unregistered
    name = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_sp20_unregistered")
end
end # module Sp20EsTests
const SP20ES = Sp20EsTests

redirect_stdout(devnull) do
    ms = Any[SP20ES.Sp20Toy, SP20ES.Sp20Unregistered]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end
const SP20_TOY_VIEWSET = JuangoCMS.register_viewset!(JuangoCMS.ModelViewSet(SP20ES.Sp20Toy; name = "sp20_toy", icon = "media"))
append!(CMS_TEST_USERNAMES, ["sp20-bob", "sp20-vic", "sp20-gordon"])

sp20_ago(; seconds = 0, minutes = 0) = Juango.timezone_now() - Dates.Second(seconds) - Dates.Minute(minutes)
sp20_es_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
sp20_ping_url(app, model, oid, sid) = sp20_es_url("editing_sessions_ping"; app_label = app, model_name = model, object_id = string(oid), session_id = sid)
sp20_page_ping(page, sid) = sp20_ping_url("cms", "page", page.id, sid)
sp20_es_json(r) = Juango.JSON.parse(String(copy(r.body)))
sp20_reload(s) = first(filter(objects(EditingSession); id = s.id))
sp20_session(user, T, oid, at; is_editing = false) =
    create(EditingSession; user_id = user.pk, content_type_id = get_for_model(T).id, object_id = string(oid), last_seen_at = at, is_editing = is_editing)
"The other session's entry as the ping answers it."
sp20_entry(s; user, revision_id = nothing, last_seen_at = sp20_reload(s).last_seen_at, is_editing = false, is_idle = false) =
    Dict{String,Any}("session_id" => s === nothing ? nothing : s.id, "user" => user, "last_seen_at" => JuangoCMS.editing_session_isoformat(last_seen_at),
                     "is_editing" => is_editing, "is_idle" => is_idle, "revision_id" => revision_id)
"The text of the list's items."
sp20_items(html) = [strip(replace(m[1], r"<[^>]*>" => " ", r"\s+" => " ")) for m in eachmatch(r"<li>(.*?)</li>"s, html)]
"The text of a `<template>` with this teleport target, or nothing."
function sp20_teleport(html, target)
    m = match(Regex("<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"" * replace(target, "#" => "\\#") *
                    "\" data-w-teleport-mode-value=\"textContent\">(.*?)</template>", "s"), html)
    m === nothing ? nothing : strip(replace(m[1], r"<[^>]*>" => "", r"\s+" => " "))
end
sp20_set_created!(rev, t) = (update!(filter(objects(Revision); id = rev.id); created_at = t); first(filter(objects(Revision); id = rev.id)))

"TestPingView's setUp: bob (a superuser, logged in), vic and gordon; a page with revisions by vic then bob; three sessions."
function sp20_ping_setup()
    c = Client()
    bob = cms_user("sp20-bob"; superuser = true)
    update!(filter(objects(Juango.User); id = bob.id); first_name = "Bob", last_name = "Testuser")
    vic = cms_user("sp20-vic"; access_admin = true)
    update!(filter(objects(Juango.User); id = vic.id); first_name = "Vic", last_name = "Otheruser")
    gordon = cms_user("sp20-gordon"; access_admin = true)
    update!(filter(objects(Juango.User); id = gordon.id); first_name = "Gordon", last_name = "Thirduser")
    bob = reload_user(bob)
    force_login!(c, bob)
    root = get(objects(Page); depth = 1)
    page = add_child!(root, CT.SimplePage(; title = "Test page", slug = "sp20-test-page", content = "test page"))
    sp20_set_created!(save_revision!(page; user = vic), sp20_ago(minutes = 120))
    original = sp20_set_created!(save_revision!(page; user = bob), sp20_ago(minutes = 90))
    other_page = add_child!(root, CT.SimplePage(; title = "Other page", slug = "sp20-other-page", content = "other page"))
    session = sp20_session(bob, Page, page.id, sp20_ago(seconds = 9))
    other_session = sp20_session(vic, Page, page.id, sp20_ago(seconds = 8))
    old_session = sp20_session(vic, Page, page.id, sp20_ago(minutes = 90))
    (; c, bob, vic, gordon, page, other_page, original, session, other_session, old_session)
end

@testset "wagtail test_editing_sessions: TestPingView" begin
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_invalid_model
        @test post(s.c, sp20_ping_url("cmstests", "invalidmodel", s.page.id, s.session.id), Dict{String,String}()).status == 404
        # test_ping_non_page_non_snippet_registered_model
        toy = create(SP20ES.Sp20Toy; name = "Buzz Lightyear")
        toy_session = sp20_session(s.bob, SP20ES.Sp20Toy, toy.pk, sp20_ago(seconds = 9))
        r = post(s.c, sp20_ping_url("cmstests", "sp20toy", toy.pk, toy_session.id), Dict{String,String}())
        @test r.status == 200
        j = sp20_es_json(r)
        @test j["session_id"] == toy_session.id && j["other_sessions"] == Any[]
        # test_ping_non_registered_model
        thing = create(SP20ES.Sp20Unregistered; name = "log entry")
        un_session = sp20_session(s.bob, SP20ES.Sp20Unregistered, thing.pk, sp20_ago(seconds = 9))
        @test post(s.c, sp20_ping_url("cmstests", "sp20unregistered", thing.pk, un_session.id), Dict{String,String}()).status == 404
        # test_ping_non_existent_object
        @test post(s.c, sp20_ping_url("cms", "page", 999999, s.session.id), Dict{String,String}()).status == 404
        # test_ping_must_post
        n = count(objects(EditingSession))
        @test get(s.c, sp20_page_ping(s.page, 999999)).status == 405
        @test count(objects(EditingSession)) == n
        # test_invalid_data
        r = post(s.c, sp20_page_ping(s.page, s.session.id), Dict("is_editing" => "invalid"))
        @test r.status == 400 && sp20_es_json(r) == Dict("error" => "Invalid data")
        @test count(objects(EditingSession)) == n
        delete!(filter(objects(EditingSession); id__in = [toy_session.id, un_session.id]))
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_existing_session
        r = post(s.c, sp20_page_ping(s.page, s.session.id), Dict{String,String}())
        @test r.status == 200
        j = sp20_es_json(r)
        @test j["session_id"] == s.session.id
        @test j["ping_url"] == sp20_page_ping(s.page, s.session.id) && j["release_url"] == sp20_es_url("editing_sessions_release"; session_id = s.session.id)
        @test j["other_sessions"] == Any[sp20_entry(s.other_session; user = "Vic Otheruser")]
        items = sp20_items(j["html"])
        @test length(items) == 1 && occursin("Vic Otheruser", items[1]) && occursin("Currently viewing", items[1])
        me = sp20_reload(s.session)
        @test me.last_seen_at > sp20_ago(seconds = 5) && !me.is_editing
        # test_ping_existing_session_with_editing_flag
        r = post(s.c, sp20_page_ping(s.page, s.session.id), Dict("is_editing" => "1"))
        j = sp20_es_json(r)
        @test r.status == 200 && j["other_sessions"] == Any[sp20_entry(s.other_session; user = "Vic Otheruser")]
        @test occursin("Currently viewing", only(sp20_items(j["html"])))
        @test sp20_reload(s.session).is_editing
        # test_ping_with_other_idle_session
        idle = sp20_session(s.gordon, Page, s.page.id, sp20_ago(minutes = 15))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), Dict{String,String}()))
        @test j["other_sessions"] == Any[sp20_entry(s.other_session; user = "Vic Otheruser"), sp20_entry(idle; user = "Gordon Thirduser", is_idle = true)]
        items = sp20_items(j["html"])
        @test length(items) == 2 && occursin("Gordon Thirduser", items[2]) && occursin("Currently idle", items[2])
        @test !sp20_reload(s.session).is_editing
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_with_revision
        data = Dict("revision_id" => string(s.original.id))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), data))
        @test j["other_sessions"] == Any[sp20_entry(s.other_session; user = "Vic Otheruser")]   # (no revision since the original)
        @test !occursin("saved a new version", j["html"])
        new_revision = sp20_set_created!(save_revision!(s.page; user = s.vic), sp20_ago(seconds = 7))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), data))
        # (the new revision is shown, and the session's last_seen_at is the revision's)
        @test j["other_sessions"] == Any[sp20_entry(s.other_session; user = "Vic Otheruser", last_seen_at = new_revision.created_at, revision_id = new_revision.id)]
        item = only(sp20_items(j["html"]))
        @test occursin("Vic Otheruser saved a new version", item) && !occursin("Currently viewing", item)
        @test occursin("Vic Otheruser saved a new version", something(sp20_teleport(j["html"], "#title-text-w-save-confirmation-dialog"), ""))
        @test occursin("Proceeding will overwrite the changes made by Vic Otheruser. Alternatively, you can view the latest version in a new tab.",
                       something(sp20_teleport(j["html"], "#subtitle-w-save-confirmation-dialog"), ""))
        # (the revision is still shown when the other session has gone)
        delete!(filter(objects(EditingSession); id = s.other_session.id))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), data))
        @test j["other_sessions"] == Any[sp20_entry(nothing; user = "Vic Otheruser", last_seen_at = new_revision.created_at, revision_id = new_revision.id)]
        @test occursin("Vic Otheruser saved a new version", only(sp20_items(j["html"])))
        # (an invalid revision id: 404)
        @test post(s.c, sp20_page_ping(s.page, s.session.id), Dict("revision_id" => "999999")).status == 404
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_with_overwritten_revision: a revision loaded at its created_at, then overwritten by an autosave
        loaded = sp20_set_created!(save_revision!(s.page; user = s.vic), sp20_ago(seconds = 9))
        data = Dict("revision_id" => string(loaded.id), "revision_created_at" => JuangoCMS.revision_created_at_iso(loaded))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), data))
        @test all(e -> e["revision_id"] === nothing, j["other_sessions"])
        updated = sp20_set_created!(loaded, sp20_ago(seconds = 6))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), data))
        @test j["other_sessions"][1]["revision_id"] == loaded.id && j["other_sessions"][1]["user"] == "Vic Otheruser"
        # (the user's own other window: shown only when it saved the newest revision, or is editing)
        own = sp20_session(s.bob, Page, s.page.id, sp20_ago(seconds = 5))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), Dict{String,String}()))
        @test !any(e -> e["session_id"] == own.id, j["other_sessions"])
        update!(filter(objects(EditingSession); id = own.id); is_editing = true)
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), Dict{String,String}()))
        @test any(e -> e["session_id"] == own.id && e["is_editing"], j["other_sessions"])
        @test occursin("You have unsaved changes in another window", j["html"])
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_session_ordering: the newest revision's first, then the editing ones, then by session id
        third = sp20_session(s.gordon, Page, s.page.id, sp20_ago(seconds = 7))
        update!(filter(objects(EditingSession); id = third.id); is_editing = true)
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), Dict("revision_id" => string(s.original.id))))
        @test [e["session_id"] for e in j["other_sessions"]] == [third.id, s.other_session.id]
        rev = sp20_set_created!(save_revision!(s.page; user = s.vic), sp20_ago(seconds = 6))
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), Dict("revision_id" => string(s.original.id))))
        @test [e["session_id"] for e in j["other_sessions"]] == [s.other_session.id, third.id]
        @test j["other_sessions"][1]["revision_id"] == rev.id
        # (a user's sessions are merged: the latest seen, editing when any of them is)
        update!(filter(objects(EditingSession); id = s.other_session.id); is_editing = false)
        sp20_session(s.vic, Page, s.page.id, sp20_ago(seconds = 2000); is_editing = true)   # (seen 33 minutes ago: not available)
        j = sp20_es_json(post(s.c, sp20_page_ping(s.page, s.session.id), Dict{String,String}()))
        @test count(e -> e["user"] == "Vic Otheruser", j["other_sessions"]) == 1
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_new_session, test_ping_new_session_with_editing_flag
        r = post(s.c, sp20_page_ping(s.page, 999999), Dict("is_editing" => "1"))
        @test r.status == 200
        j = sp20_es_json(r)
        new = first(filter(objects(EditingSession); id = j["session_id"]))
        @test new !== nothing && new.id ∉ (s.session.id, s.other_session.id, s.old_session.id) && new.user_id == s.bob.id && new.is_editing
        @test j["ping_url"] == sp20_page_ping(s.page, new.id)
        # (the user's own session that isn't editing isn't shown)
        @test j["other_sessions"] == Any[sp20_entry(s.other_session; user = "Vic Otheruser")]
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_user_must_have_edit_permission_on_page
        update!(filter(objects(Juango.User); id = s.bob.id); is_superuser = false)
        g = create(Juango.Group; name = "cmstest Editors")
        Juango.add!(reload_user(s.bob).groups, g)
        Juango.add!(reload_user(s.bob).user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
        grant_page_permission!(g, s.other_page, "change")
        @test post(s.c, sp20_page_ping(s.page, 999999), Dict{String,String}()).status == 404
        @test post(s.c, sp20_page_ping(s.other_page, 999999), Dict{String,String}()).status == 200
        # test_locked_page (a locked page may still be pinged by someone who may edit it)
        update!(filter(objects(Page); id = s.other_page.id); locked = true, locked_by_id = s.vic.id, locked_at = sp20_ago(minutes = 90))
        @test post(s.c, sp20_page_ping(s.other_page, 999999), Dict{String,String}()).status == 200
        # test_ping_non_page_non_snippet_registered_model_no_permissions
        toy = create(SP20ES.Sp20Toy; name = "Buzz Lightyear")
        @test post(s.c, sp20_ping_url("cmstests", "sp20toy", toy.pk, 999999), Dict{String,String}()).status == 404
    end
    cms_block() do
        s = sp20_ping_setup()
        # test_ping_snippet_model, test_ping_snippet_model_without_permission, test_locked_snippet
        snippet = create(ST.FullFeaturedSnippet; text = "Test snippet")
        sn = sp20_session(s.bob, ST.FullFeaturedSnippet, snippet.pk, sp20_ago(seconds = 9))
        other = sp20_session(s.vic, ST.FullFeaturedSnippet, snippet.pk, sp20_ago(seconds = 8))
        url = sp20_ping_url("cmstests", "fullfeaturedsnippet", snippet.pk, sn.id)
        r = post(s.c, url, Dict{String,String}())
        @test r.status == 200
        j = sp20_es_json(r)
        @test j["session_id"] == sn.id && j["other_sessions"] == Any[sp20_entry(other; user = "Vic Otheruser")]
        update!(filter(objects(ST.FullFeaturedSnippet); pk = snippet.pk); locked = true, locked_by_id = s.vic.id, locked_at = sp20_ago(minutes = 90))
        @test post(s.c, url, Dict{String,String}()).status == 200
        cv = Client(); force_login!(cv, s.vic)          # (vic may use the editor, not edit snippets)
        @test post(cv, sp20_ping_url("cmstests", "fullfeaturedsnippet", snippet.pk, other.id), Dict{String,String}()).status == 404
    end
end

@testset "wagtail test_editing_sessions: TestCleanup, TestReleaseView" begin
    cms_block() do
        s = sp20_ping_setup()
        # TestCleanup.test_cleanup
        idle = sp20_session(s.bob, Page, s.page.id, sp20_ago(minutes = 15); is_editing = true)
        JuangoCMS.cleanup_editing_sessions!()
        @test exists(filter(objects(EditingSession); id = s.session.id)) && exists(filter(objects(EditingSession); id = idle.id))
        @test !exists(filter(objects(EditingSession); id = s.old_session.id))
        # TestReleaseView: test_release, test_must_post, test_cannot_release_other_users_session
        rel(id) = sp20_es_url("editing_sessions_release"; session_id = id)
        @test get(s.c, rel(s.session.id)).status == 405 && exists(filter(objects(EditingSession); id = s.session.id))
        r = post(s.c, rel(s.other_session.id), Dict{String,String}())
        @test r.status == 200 && exists(filter(objects(EditingSession); id = s.other_session.id))
        r = post(s.c, rel(s.session.id), Dict{String,String}())
        @test r.status == 200 && sp20_es_json(r) == Dict{String,Any}()
        @test !exists(filter(objects(EditingSession); id = s.session.id)) && exists(filter(objects(EditingSession); id = s.other_session.id))
    end
end

"The sessions module's `<form>` tag in an edit view's HTML, or nothing."
sp20_module(html) = (m = match(r"<form\b(?:[^>\"]|\"[^\"]*\")*data-controller=\"w-swap w-action w-session\"(?:[^>\"]|\"[^\"]*\")*>", html); m === nothing ? nothing : m.match)
sp20_form_attr(tag, name) = (m = match(Regex("\\s" * name * "=\"([^\"]*)\""), tag); m === nothing ? nothing : m[1])
sp20_hidden(html, name) = (m = match(Regex("<input type=\"hidden\" name=\"" * name * "\" value=\"([^\"]*)\""), html); m === nothing ? nothing : m[1])

@testset "wagtail test_editing_sessions: TestModuleInEditView (pages, revisable and non-revisable snippets)" begin
    for kind in (:page, :revisable_snippet, :snippet), interval in (nothing, 30000)
        cms_block(; (interval === nothing ? (;) : (; WAGTAIL_EDITING_SESSION_PING_INTERVAL = interval))...) do
            c = Client()
            bob = cms_user("sp20-bob"; superuser = true)
            force_login!(c, bob)
            obj, T, edit_url, app, model = if kind === :page
                p = add_child!(get(objects(Page); depth = 1), CT.SimplePage(; title = "Foo", slug = "sp20-foo", content = "bar"))
                save_revision!(p)
                p, Page, sp20_es_url("edit"; page_id = p.id), "cms", "page"
            elseif kind === :revisable_snippet
                o = create(ST.FullFeaturedSnippet; text = "Shodan")
                save_revision!(o)
                o, ST.FullFeaturedSnippet, viewset_url(snippet_viewset(ST.FullFeaturedSnippet), "edit", o), "cmstests", "fullfeaturedsnippet"
            else
                o = create(ST.AdvertWithCustomPrimaryKey; text = "GLaDOS", advert_id = "m0n5t3r!/#")
                o, ST.AdvertWithCustomPrimaryKey, viewset_url(snippet_viewset(ST.AdvertWithCustomPrimaryKey), "edit", o), "cmstests", "advertwithcustomprimarykey"
            end
            oid = Juango.pk_string(obj)
            session = sp20_session(bob, T, oid, sp20_ago(seconds = 9))
            old = sp20_session(bob, T, oid, sp20_ago(minutes = 90))
            @test count(objects(EditingSession)) == 2
            r = get(c, edit_url)
            @test r.status == 200
            html = String(copy(r.body))
            # (the stale session is deleted, and a new one made for the user)
            @test exists(filter(objects(EditingSession); id = session.id)) && !exists(filter(objects(EditingSession); id = old.id))
            @test count(objects(EditingSession)) == 2
            new = only(collect(exclude(filter(objects(EditingSession); content_type_id = get_for_model(T).id, object_id = oid); id = session.id)))
            @test new.user_id == bob.id
            tag = sp20_module(html)
            @test tag !== nothing
            # (the script that pings follows the form: cms_browser.jl runs it)
            @test occursin(r"</form>\s*(\{#[^#]*#\}\s*)?<script>\s*\(function \(\) \{\s*var form = document.currentScript", html)
            @test sp20_form_attr(tag, "data-w-session-interval-value") == string(something(interval, 10000))
            @test Juango.html_unescape(sp20_form_attr(tag, "data-w-swap-src-value")) ==
                  sp20_ping_url(app, model, Juango.Admin.admin_quote(oid), new.id)
            @test sp20_form_attr(tag, "data-w-action-url-value") == sp20_es_url("editing_sessions_release"; session_id = new.id)
            actions = Set(split(sp20_form_attr(tag, "data-action")))
            @test issubset(Set(["beforeunload@window->w-session#pause", "pagehide@window->w-action#sendBeacon",
                                "w-autosave:save@document->w-session#pause", "w-autosave:success@document->w-session#resume",
                                "w-autosave:error@document->w-session#resume"]), actions)
            # (assertRevisionInput: the revision being edited, for a model with revisions)
            if kind === :snippet
                @test sp20_hidden(html, "revision_id") === nothing
            else
                latest = JuangoCMS.latest_revision_of(kind === :page ? get(objects(Page); id = obj.id) : obj)
                @test sp20_hidden(html, "revision_id") == string(latest.id)
                @test Juango.html_unescape(something(sp20_hidden(html, "revision_created_at"), "")) == JuangoCMS.revision_created_at_iso(latest)
            end
        end
    end
end

# --- test_userbar.py: TestContentCheckerConfig, TestUserbarHooksForChecksPanel -------------------------------------------

"The userbar for a request of the user (Wagtail's TestContentCheckerConfig.get_content)."
function sp20_userbar(user; position = "bottom-right")
    req = JuangoCMS.get_dummy_request()
    req.user = user
    string(Juango.render(Juango.Template("{% load wagtailuserbar %}{% wagtailuserbar '" * position * "' %}"), Dict{String,Any}(); request = req))
end
sp20_config_script(html) = (m = match(r"<script id=\"checker-axe-configuration\" type=\"application/json\">(.*?)</script>"s, html); m === nothing ? nothing : m[1])
sp20_config(user) = Juango.JSON.parse(sp20_config_script(sp20_userbar(user)))
"A construct_wagtail_userbar hook putting `item` in place of the checker (Wagtail's get_hook)."
sp20_checker_hook(item) = (req, items, page) -> (for i in eachindex(items); items[i] isa AbstractContentCheckerItem && (items[i] = item); end; nothing)

"A checker with method overrides (Wagtail's CustomMessageContentCheckerItem's get_axe_messages)."
struct Sp20MessageChecker <: AbstractContentCheckerItem end
JuangoCMS.axe_messages(::Sp20MessageChecker, req) = Dict{String,Any}(
    "empty-heading" => Dict("error_name" => "Headings should not be empty!", "help_text" => "Use meaningful text!"),
    "color-contrast-enhanced" => Dict("error_name" => "Insufficient colour contrast!", "help_text" => "Ensure contrast ratio of at least 4.5:1"))
"Wagtail's CustomContextContentCheckerItem: a method adding to the exclusions."
struct Sp20ContextChecker <: AbstractContentCheckerItem end
JuangoCMS.axe_include(::Sp20ContextChecker, req) = Any["article", "section"]
JuangoCMS.axe_exclude(::Sp20ContextChecker, req) = vcat(Any[".sr-only"], JuangoCMS.axe_default_exclude(), Any["[data-please-ignore]"])
"Wagtail's CustomRunOnlyContentCheckerItem: rules turned off except for superusers."
struct Sp20RunOnlyChecker <: AbstractContentCheckerItem end
const SP20_RUN_ONLY = Any["wcag2a", "wcag2aa", "wcag2aaa", "wcag21a", "wcag21aa", "wcag22aa", "best-practice"]
JuangoCMS.axe_run_only(::Sp20RunOnlyChecker, req) = SP20_RUN_ONLY
JuangoCMS.axe_rules(::Sp20RunOnlyChecker, req) =
    req.user.is_superuser ? Dict{String,Any}() : Dict{String,Any}("color-contrast-enhanced" => Dict("enabled" => false))
"Wagtail's CustomRulesAndChecksContentCheckerItem."
struct Sp20RulesChecker <: AbstractContentCheckerItem end
JuangoCMS.axe_custom_checks(::Sp20RulesChecker, req) = Any[Dict("id" => "check-image-alt-text", "options" => Dict("pattern" => "\\.[a-z]{1,4}\$|_")),
                                                         Dict("id" => "check-link-text", "options" => Dict("pattern" => "learn more\$"))]
JuangoCMS.axe_custom_rules(::Sp20RulesChecker, req) = vcat(JuangoCMS.default_axe_custom_rules(),
    Any[Dict("id" => "link-text-quality", "impact" => "serious", "selector" => "a", "tags" => ["best-practice"], "any" => ["check-link-text"], "enabled" => true)])

@testset "wagtail test_userbar: TestContentCheckerConfig, TestUserbarHooksForChecksPanel" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        # test_position
        html = sp20_userbar(user; position = "top-left")
        @test occursin(r"<div class=\"w-userbar w-userbar--top-left\" data-wagtail-userbar", html)
        m = match(r"<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"\[data-wagtail-userbar\]\">\s*<div id=\"checker-results\""s, html)
        @test m !== nothing
        # test_config_json
        script = sp20_config_script(sp20_userbar(user))
        @test script !== nothing && !isempty(strip(script))
        config = Juango.JSON.parse(script)
        @test config isa AbstractDict && !isempty(config)
        @test occursin("<script id=\"checker-axe-configuration\" type=\"application/json\">", html)
        @test Set(keys(config)) == Set(["context", "options", "messages", "spec"])
        @test config["options"]["runOnly"] == JuangoCMS.DEFAULT_AXE_RUN_ONLY
        # test_userbar_dialog_renders_metrics_and_metadata
        for s in ("data-metric-value=\"word-count\"", "data-content-metrics-explainer", "data-metadata-section", "data-metadata-tags-disclosure")
            @test occursin(s, html)
        end
        @test occursin("<h2 id=\"title-text-checker-results\" class=\"w-dialog__title\">Checks</h2>", html)
        @test occursin(r"<button type=\"button\" id=\"checker-trigger\" role=\"menuitem\">.*Checks</button>"s, html)
        # test_checks_panel_renders_metric_slots_and_disclosure, test_checks_panel_renders_metadata_section
        edit = String(copy(get(c, sp20_es_url("edit"; page_id = 2)).body))
        for s in ("data-metric-value=\"word-count\"", "data-metric-value=\"reading-time\"", "data-metric-value=\"readability-score\"", "data-metric-list",
                  "data-content-metrics-explainer", "This data explained", "data-metadata-section", "data-metadata-title", "data-metadata-title-length",
                  "data-metadata-description-field", "data-metadata-description-chars", "data-metadata-tags-disclosure", "View more meta tags",
                  "data-side-panel=\"checks\"", "aria-label=\"Toggle checks\"")
            @test occursin(s, edit)
        end
        @test !occursin("metrics-explainer-dialog", edit)
        # test_messages
        config = sp20_config(user)
        @test config["messages"]["empty-heading"] == Dict("error_name" => "Empty heading found", "help_text" => "Use meaningful text for screen reader users")
        @test config["messages"]["empty-meta-description"]["error_name"] == "Meta description is empty"
        # test_custom_message (a method), and the class-attribute form (keyword arguments)
        with_hook("construct_wagtail_userbar", sp20_checker_hook(Sp20MessageChecker())) do
            @test sp20_config(user)["messages"] == Dict(
                "empty-heading" => Dict("error_name" => "Headings should not be empty!", "help_text" => "Use meaningful text!"),
                "color-contrast-enhanced" => Dict("error_name" => "Insufficient colour contrast!", "help_text" => "Ensure contrast ratio of at least 4.5:1"))
        end
        only_heading = Dict{String,Any}("empty-heading" => Dict{String,Any}("error_name" => "Headings should not be empty!", "help_text" => "Use meaningful text!"))
        with_hook("construct_wagtail_userbar", sp20_checker_hook(ContentCheckerItem(; axe_messages = only_heading))) do
            @test sp20_config(user)["messages"] == only_heading
            # test_checks_side_panel_respects_custom_config
            req = JuangoCMS.get_dummy_request(); req.user = user
            @test JuangoCMS.checks_axe_configuration(req, specific(get(objects(Page); id = 2)))["messages"] == only_heading
        end
        # test_unset_run_only
        with_hook("construct_wagtail_userbar", sp20_checker_hook(ContentCheckerItem(; axe_run_only = nothing,
                                                                 axe_rules = Dict{String,Any}("focus-order-semantics" => Dict("enabled" => true))))) do
            @test sp20_config(user)["options"] == Dict("rules" => Dict("focus-order-semantics" => Dict("enabled" => true)))
        end
        # test_custom_context (class attributes, then a method)
        default_exclude = Dict("fromShadowDom" => ["wagtail-userbar", "wagtail-inline-userbar"])
        with_hook("construct_wagtail_userbar", sp20_checker_hook(ContentCheckerItem(; axe_include = Any["article", "section"], axe_exclude = Any[".sr-only"]))) do
            @test sp20_config(user)["context"] == Dict("include" => ["article", "section"], "exclude" => Any[".sr-only", default_exclude])
        end
        with_hook("construct_wagtail_userbar", sp20_checker_hook(Sp20ContextChecker())) do
            @test sp20_config(user)["context"] == Dict("include" => ["article", "section"], "exclude" => Any[".sr-only", default_exclude, "[data-please-ignore]"])
        end
        # test_custom_run_only_and_rules_per_request
        with_hook("construct_wagtail_userbar", sp20_checker_hook(Sp20RunOnlyChecker())) do
            @test sp20_config(user)["options"] == Dict("runOnly" => SP20_RUN_ONLY, "rules" => Dict())
            editor = cms_user("cmstest-editor"; access_admin = true)
            @test sp20_config(editor)["options"] == Dict("runOnly" => SP20_RUN_ONLY, "rules" => Dict("color-contrast-enhanced" => Dict("enabled" => false)))
        end
        # test_custom_rules_and_checks
        with_hook("construct_wagtail_userbar", sp20_checker_hook(Sp20RulesChecker())) do
            spec = sp20_config(user)["spec"]
            @test [r["id"] for r in spec["rules"]] == ["alt-text-quality", "empty-meta-description", "link-text-quality"]
            @test spec["rules"][3] == Dict("id" => "link-text-quality", "impact" => "serious", "selector" => "a", "tags" => ["best-practice"],
                                           "any" => ["check-link-text"], "enabled" => true)
            @test spec["checks"] == Any[Dict("id" => "check-image-alt-text", "options" => Dict("pattern" => "\\.[a-z]{1,4}\$|_")),
                                        Dict("id" => "check-link-text", "options" => Dict("pattern" => "learn more\$"))]
        end
        # TestUserbarHooksForChecksPanel.test_construct_wagtail_userbar_hook_passes_page
        called = Ref(false)
        r = with_hook("construct_wagtail_userbar", (req, items, page) -> (called[] = true; nothing)) do
            get(c, sp20_es_url("edit"; page_id = 2))
        end
        @test r.status == 200 && called[]
    end
end
