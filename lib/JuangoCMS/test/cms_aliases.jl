# JuangoCMS's page aliases (#412), with Wagtail's own tests ported: wagtail/tests/test_page_model.py (TestCreateAlias,
# TestUpdateAliases), wagtail/admin/tests/pages/test_convert_alias.py, and the alias tests of test_edit_page.py and
# test_copy_page.py, on Wagtail's test fixture. Left out: tagged pages, ManyToManyBlogPage, GenericSnippetPage and OneToOnePage (test
# models JuangoCMS's tests don't have; test_create_alias_copies_tags, _with_m2m_relations, _with_generic_foreign_key,
# _with_o2o_relation), and translations: aliases made for locales, and deleting or moving a page's aliases with it
# (Wagtail does those only with WAGTAIL_I18N_ENABLED: in cms_translations.jl and cms_translations_admin.jl). test_copy_alias_page and TestUnpublish's
# test_unpublish_also_unpublishes_aliases are in cms_pages.jl; serving aliases of private pages in cms_privacy.jl.
# julia --project=test lib/JuangoCMS/test/cms_aliases.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- helpers (all named al_: test files share one process) -----------------------------------------------------------

al_aurl(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
al_reload(p) = get(objects(typeof(p)); id = p.id)
"Wagtail's `self.user.is_superuser = False; self.user.groups.add(...)`: a client logged in as an editor in these groups."
function al_editor_client(groups...)
    c = Client()
    u = cms_user("cmstest-al-editor"; access_admin = true, groups = collect(String, groups))
    force_login!(c, u)
    c, u
end
"Wagtail's Editors and Moderators groups (made by its migrations): add and change, and publish too, at the root."
function al_group(name, perms...)
    g = create(Juango.Group; name = "cmstest " * name)
    foreach(p -> grant_page_permission!(g, get(objects(Page); depth = 1), p), perms)
    g
end

# --- wagtail/tests/test_page_model.py: TestCreateAlias --------------------------------------------------------------

@testset "wagtail test_page_model: TestCreateAlias" begin
    cms_block() do
        # test_create_alias
        about_us = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        # (set a different draft title: aliases are not supposed to have a different draft_title because they don't
        # have revisions; this should be corrected when copying)
        about_us.draft_title = "Draft title"
        save!(about_us; update_fields = [:draft_title])
        new_about_us = create_alias!(about_us; update_slug = "new-about-us")
        @test new_about_us isa CT.SimplePage
        @test new_about_us.slug == "new-about-us"
        @test new_about_us.draft_title == "About us"
        @test about_us.id != new_about_us.id
        @test new_about_us.url_path == "/home/new-about-us/"
        @test new_about_us.alias_of_id == about_us.id
        @test get(objects(Page); id = new_about_us.id).alias_of == get(objects(Page); id = about_us.id)
    end
    cms_block() do
        # test_create_alias_copies_child_objects
        christmas_event = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        new_christmas_event = create_alias!(christmas_event; update_slug = "new-christmas-event")
        @test count(al_reload(new_christmas_event).speakers) == 1          # (Child objects weren't copied)
        @test count(christmas_event.speakers) == 1                         # (Child objects were removed from the original page)
        @test count(al_reload(new_christmas_event).advert_placements) == 1 # (Child objects defined on the superclass weren't copied)
        @test count(christmas_event.advert_placements) == 1
    end
    cms_block() do
        # test_create_alias_copies_parental_relations
        christmas_event = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        summer_category = create(CT.EventCategory; name = "Summer")
        holiday_category = create(CT.EventCategory; name = "Holidays")
        christmas_event.categories = [summer_category, holiday_category]
        save!(christmas_event)
        new_christmas_event = create_alias!(christmas_event; update_slug = "new-christmas-event")
        @test count(al_reload(christmas_event).categories) == 2
        @test count(al_reload(new_christmas_event).categories) == 2
        @test Set(values_list(al_reload(new_christmas_event).categories, :id; flat = true)) ==
              Set(values_list(al_reload(christmas_event).categories, :id; flat = true))
    end
    cms_block() do
        # test_create_alias_doesnt_copy_revisions
        christmas_event = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        save_revision!(christmas_event)
        new_christmas_event = create_alias!(christmas_event; update_slug = "new-christmas-event")
        @test count(page_revisions(new_christmas_event)) == 0
        # test_create_alias_copies_child_objects_with_nonspecific_class
        christmas_page = page_at("/home/events/christmas/")
        new2 = create_alias!(christmas_page; update_slug = "new-christmas-event-2")
        @test new2 isa CT.EventPage
        @test count(al_reload(new2).speakers) == 1
    end
    cms_block() do
        # test_create_alias_copies_recursively, test_create_alias_copies_recursively_with_child_objects
        events_index = get(objects(CT.EventIndex); url_path = "/home/events/")
        new_events_index = create_alias!(events_index; recursive = true, update_slug = "new-events-index")
        old_christmas_event = first(filter(get_children(events_index); slug = "christmas"))
        new_christmas_event = first(filter(get_children(new_events_index); slug = "christmas"))
        @test new_christmas_event !== nothing      # (Child pages weren't copied)
        @test old_christmas_event !== nothing      # (Child pages were removed from original page)
        @test new_christmas_event.url_path == "/home/new-events-index/christmas/"
        @test new_christmas_event.alias_of_id == old_christmas_event.id
        @test count(specific(new_christmas_event).speakers) == 1
        @test count(specific(old_christmas_event).speakers) == 1
        @test count(get_children(new_events_index)) == count(get_children(events_index))
        @test all(isempty, Juango.find_problems(Page))
    end
    cms_block() do
        # test_create_alias_doesnt_copy_recursively_to_the_same_tree
        events_index = get(objects(CT.EventIndex); url_path = "/home/events/")
        save_revision!(specific(first(filter(get_children(events_index); slug = "christmas"))))
        err = try
            create_alias!(events_index; recursive = true, parent = events_index)
            nothing
        catch e
            e
        end
        @test err !== nothing && occursin("You cannot copy a tree branch recursively into itself", sprint(showerror, err))
    end
    cms_block() do
        # test_create_alias_updates_user
        event_moderator = get(objects(Juango.User); email = "eventmoderator@example.com")
        christmas_event = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        save_revision!(christmas_event)
        new_christmas_event = create_alias!(christmas_event; update_slug = "new-christmas-event", user = event_moderator,
                                            skip_permission_checks = true)
        @test new_christmas_event.owner_id == event_moderator.id
        # (JuangoCMS: with a user, the permission checks Wagtail's CreatePageAliasAction makes: the event moderator
        # may publish under the events index, not under the home page)
        @test_throws Juango.PermissionDenied create_alias!(christmas_event; parent = page_at("/home/"), update_slug = "x", user = event_moderator)
        @test create_alias!(christmas_event; update_slug = "new-christmas-event-2", user = event_moderator).owner_id == event_moderator.id
    end
    cms_block() do
        # test_create_alias_multi_table_inheritance
        saint_patrick_event = get(objects(CT.SingleEventPage); url_path = "/home/events/saint-patrick/")
        new_saint_patrick_event = create_alias!(saint_patrick_event; update_slug = "new-saint-patrick")
        @test new_saint_patrick_event isa CT.SingleEventPage
        @test new_saint_patrick_event.excerpt == saint_patrick_event.excerpt
        @test saint_patrick_event.id != new_saint_patrick_event.id
        @test new_saint_patrick_event.url_path == "/home/events/new-saint-patrick/"
        @test get(objects(CT.EventPage); id = new_saint_patrick_event.id) isa CT.EventPage
        @test get(objects(Page); id = new_saint_patrick_event.id) isa Page
    end
    # (test_create_alias_copies_tags, _with_m2m_relations, _with_generic_foreign_key, _with_o2o_relation: test models
    # JuangoCMS's tests don't have)
    cms_block() do
        # test_create_alias_with_additional_excluded_fields (an expected failure in Wagtail: aliases copy every field)
        homepage = page_at("/home/")
        page = add_child!(homepage, CT.PageWithExcludedCopyField(; title = "Discovery", slug = "disco", content = "NCC-1031",
                                                                   special_field = "Context is for Kings"))
        new_page = create_alias!(page; parent = homepage, update_slug = "disco-2")
        @test page.title == new_page.title
        @test page.id != new_page.id
        @test page.path != new_page.path
        @test_broken page.special_field != new_page.special_field
    end
    cms_block() do
        # test_create_alias_with_excluded_parental_and_child_relations (an expected failure in Wagtail too)
        extra = Juango.modelmeta(CT.EventPage).extra
        try
            extra[:exclude_fields_in_copy] = [:advert_placements, :categories, :signup_link]
            christmas_event = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
            summer_category = create(CT.EventCategory; name = "Summer")
            holiday_category = create(CT.EventCategory; name = "Holidays")
            christmas_event.signup_link = "https://christmas-is-awesome.com/rsvp"
            christmas_event.categories = [summer_category, holiday_category]
            save!(christmas_event)
            new_christmas_event = create_alias!(christmas_event; update_slug = "new-christmas-event")
            @test christmas_event.signup_link == "https://christmas-is-awesome.com/rsvp"
            @test_broken new_christmas_event.signup_link == ""
            @test count(christmas_event.categories) == 2
            @test_broken count(al_reload(new_christmas_event).categories) == 0
            @test count(christmas_event.advert_placements) == 1
            @test_broken count(al_reload(new_christmas_event).advert_placements) == 0
        finally
            delete!(extra, :exclude_fields_in_copy)
        end
    end
    cms_block() do
        # test_alias_page_copies_restriction
        homepage = page_at("/home/")
        child_page_1 = add_child!(homepage, CT.SimplePage(; title = "Child Page 1", slug = "child-page-1", content = "hello child page 1"))
        group = create(Juango.Group; name = "cmstest Test Group")
        restriction = create(PageViewRestriction; page = child_page_1, restriction_type = "groups")
        Juango.add!(restriction.groups, group)
        child_page_2 = create_alias!(child_page_1; update_slug = "child-page-2")
        copied_restriction = get(objects(PageViewRestriction); page_id = child_page_2.id)
        @test collect(values_list(copied_restriction.groups, :id; flat = true)) == [group.id]
    end
    cms_block() do
        # test_alias_page_does_not_copy_restrictions_from_parent
        homepage = page_at("/home/")
        origin_parent = add_child!(homepage, CT.SimplePage(; title = "Parent 1", slug = "parent-1", content = "hello parent 1"))
        create(PageViewRestriction; page = origin_parent, password = "hello")
        destination_parent = add_child!(page_at("/home/"), CT.SimplePage(; title = "Parent 2", slug = "parent-2", content = "hello parent 2"))
        child_page_1 = add_child!(get(objects(Page); id = origin_parent.id), CT.SimplePage(; title = "Child Page 1", slug = "child-page-1", content = "hello child page 1"))
        child_page_2 = create_alias!(child_page_1; parent = destination_parent, update_slug = "child-page-2")
        @test !exists(filter(objects(PageViewRestriction); page_id = child_page_2.id))
    end
    cms_block() do
        # test_alias_page_does_not_copy_restrictions_when_new_parent_has_one_already
        homepage = page_at("/home/")
        origin_parent = add_child!(homepage, CT.SimplePage(; title = "Parent 1", slug = "parent-1", content = "hello parent 1"))
        destination_parent = add_child!(page_at("/home/"), CT.SimplePage(; title = "Parent 2", slug = "parent-2", content = "hello parent 2"))
        create(PageViewRestriction; page = destination_parent, password = "hello")
        child_page_1 = add_child!(get(objects(Page); id = origin_parent.id), CT.SimplePage(; title = "Child Page 1", slug = "child-page-1", content = "hello child page 1"))
        create(PageViewRestriction; page = child_page_1, password = "hello")
        child_page_2 = create_alias!(child_page_1; parent = destination_parent, update_slug = "child-page-2")
        @test !exists(filter(objects(PageViewRestriction); page_id = child_page_2.id))
    end
    cms_block() do
        # (JuangoCMS: an alias has no revisions of its own (Wagtail's save_revision raises the same); deleting a page leaves
        # its aliases as ordinary pages (Wagtail's alias_of is on_delete = SET_NULL); an alias serves its own URL)
        about_us = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        alias = create_alias!(about_us; update_slug = "about-us-alias")
        @test_throws ArgumentError save_revision!(al_reload(alias))
        r = get(Client(), "/about-us-alias/")
        @test r.status == 200 && "tests/simple_page.html" in r.templates
        @test exists(filter(objects(Page); alias_of_id = about_us.id))
        delete!(get(objects(Page); id = about_us.id))
        @test get(objects(Page); id = alias.id).alias_of_id === nothing
    end
end

# --- wagtail/tests/test_page_model.py: TestUpdateAliases ------------------------------------------------------------

@testset "wagtail test_page_model: TestUpdateAliases" begin
    cms_block() do
        # test_update_aliases
        event_page = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        alias = create_alias!(event_page; update_slug = "new-event-page")
        alias_alias = create_alias!(alias; update_slug = "new-event-page-2")
        # (update the title and add a speaker)
        event_page.title = "Updated title"
        event_page.draft_title = "A different draft title"
        event_page.speakers = [collect(event_page.speakers)..., CT.EventPageSpeaker(; first_name = "Ted", last_name = "Crilly", sort_order = 1)]
        save_page!(event_page)
        # (nothing should've happened yet)
        alias, alias_alias = al_reload(alias), al_reload(alias_alias)
        @test alias.title == "Christmas"
        @test alias_alias.title == "Christmas"
        @test count(alias.speakers) == 1
        @test count(alias_alias.speakers) == 1
        delete!(objects(PageLogEntry))
        update_aliases!(event_page)
        alias, alias_alias = al_reload(alias), al_reload(alias_alias)
        @test alias.title == "Updated title"
        @test alias_alias.title == "Updated title"
        @test count(alias.speakers) == 2
        @test count(alias_alias.speakers) == 2
        # (draft titles shouldn't update as alias pages do not have drafts)
        @test alias.draft_title == "Updated title"
        @test alias_alias.draft_title == "Updated title"
        # (and they keep their own slugs and URLs)
        @test alias.url_path == "/home/events/new-event-page/" && alias_alias.url_path == "/home/events/new-event-page-2/"
        # (no log entries for the aliases)
        @test !exists(filter(objects(PageLogEntry); page_id = alias.id, action = "wagtail.publish"))
        @test !exists(filter(objects(PageLogEntry); page_id = alias_alias.id, action = "wagtail.publish"))
    end
    cms_block() do
        # test_update_aliases_publishes_drafts
        event_page = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        # (unpublish the event page so that the aliases will be created in draft)
        event_page.live = false
        event_page.has_unpublished_changes = true
        save_page!(event_page; clean = false)
        alias = create_alias!(event_page; update_slug = "new-event-page")
        alias_alias = create_alias!(alias; update_slug = "new-event-page-2")
        @test !alias.live
        @test !alias_alias.live
        # (publish the event page)
        event_page.live = true
        event_page.has_unpublished_changes = false
        save_page!(event_page; clean = false)
        # (nothing should've happened yet)
        @test !al_reload(alias).live
        @test !al_reload(alias_alias).live
        delete!(objects(PageLogEntry))
        update_aliases!(event_page)
        @test al_reload(alias).live
        @test al_reload(alias_alias).live
        # (no log entries for the aliases)
        @test !exists(filter(objects(PageLogEntry); page_id = alias.id, action = "wagtail.publish"))
        @test !exists(filter(objects(PageLogEntry); page_id = alias_alias.id, action = "wagtail.publish"))
    end
    cms_block() do
        # test_update_aliases_sets_last_published_at
        event_page = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        # (simulate the page having been saved as a draft before first publish)
        event_page.live = false
        event_page.last_published_at = nothing
        save_page!(event_page; clean = false)
        alias = create_alias!(event_page; update_slug = "new-event-page")
        @test alias.last_published_at === nothing
        publish!(save_revision!(event_page))
        event_page = al_reload(event_page)
        alias = al_reload(alias)
        @test alias.last_published_at !== nothing
        @test alias.last_published_at == event_page.last_published_at
    end
    cms_block() do
        # test_scheduled_publish_does_not_publish_aliases (Wagtail freezes the time; here the revision's go_live_at is
        # moved into the past before it's published again, as publish_scheduled would publish it later)
        event_page = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        # (unpublish the page so that alias will be in draft)
        event_page.live = false
        event_page.has_unpublished_changes = true
        save_page!(event_page; clean = false)
        alias = create_alias!(event_page; update_slug = "new-event-page")
        alias_alias = create_alias!(alias; update_slug = "new-event-page-2")
        @test !alias.live
        @test !alias_alias.live
        # (schedule the event page to be published in the future)
        event_page.title = "Updated title"
        event_page.go_live_at = timezone_now() + Day(1)
        revision = save_revision!(event_page)
        publish!(revision)
        event_page, alias, alias_alias = al_reload(event_page), al_reload(alias), al_reload(alias_alias)
        @test !event_page.live
        # (the aliases should not have been published or updated)
        @test !alias.live
        @test !alias_alias.live
        @test alias.title == "Christmas"
        @test alias_alias.title == "Christmas"
        # (check the aliases are updated when the page is made live)
        obj = revision_object(revision)
        obj.go_live_at = timezone_now() - Second(1)
        revision.content = page_content(obj)
        save!(revision)
        publish!(revision)
        event_page, alias, alias_alias = al_reload(event_page), al_reload(alias), al_reload(alias_alias)
        @test event_page.live
        @test alias.live
        @test alias_alias.live
        @test alias.title == "Updated title"
        @test alias_alias.title == "Updated title"
    end
    cms_block() do
        # (JuangoCMS: publishing a revision updates the aliases, and page_published is sent for each with alias = true)
        fired = Any[]
        h(sender; instance, kw...) = push!(fired, (instance.id, get(kw, :alias, false)))
        Juango.connect!(page_published, h; dispatch_uid = "al_test_published")
        try
            about_us = get(objects(CT.SimplePage); url_path = "/home/about-us/")
            alias = create_alias!(about_us; update_slug = "about-us-alias")
            about_us.content = "<p>Updated</p>"
            empty!(fired)
            publish!(save_revision!(about_us))
            @test al_reload(alias).content == "<p>Updated</p>"
            @test (about_us.id, false) in fired && (alias.id, true) in fired
        finally
            Juango.disconnect!(page_published; dispatch_uid = "al_test_published")
        end
    end
end

# --- wagtail/admin/tests/pages/test_convert_alias.py ---------------------------------------------------------------

@testset "wagtail admin test_convert_alias: TestConvertAlias" begin
    function al_convert_setup()
        root_page = get(objects(Page); id = 2)
        child_page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        alias_page = create_alias!(child_page; update_slug = "alias-page")
        child_page, alias_page
    end
    cms_block() do
        c = Client(); user = cms_login(c)
        child_page, alias_page = al_convert_setup()
        # test_convert_alias
        @test get(c, al_aurl("convert_alias"; page_id = alias_page.id)).status == 200
        # test_convert_alias_not_alias
        @test get(c, al_aurl("convert_alias"; page_id = child_page.id)).status == 404
        # test_convert_alias_bad_permission
        cn = Client(); force_login!(cn, cms_user("cmstest-admin"; access_admin = true))
        @test assert_redirects(get(cn, al_aurl("convert_alias"; page_id = alias_page.id)), al_aurl("home"); fetch_redirect_response = false)
        # test_post_convert_alias
        r = post(c, al_aurl("convert_alias"; page_id = alias_page.id))
        @test assert_redirects(r, al_aurl("edit"; page_id = alias_page.id); fetch_redirect_response = false)
        alias_page = al_reload(alias_page)
        @test alias_page.alias_of_id === nothing
        revision = only(collect(page_revisions(alias_page)))
        @test revision.user_id == user.id
        @test alias_page.live_revision_id == revision.id
        # (the audit log)
        e = get(objects(PageLogEntry); action = "wagtail.convert_alias")
        @test !e.content_changed
        @test e.data == Dict("page" => Dict("id" => alias_page.id, "title" => JuangoCMS.admin_display_title(alias_page)))
        @test e.page_id == alias_page.id && e.revision_id == revision.id && e.user_id == user.id
        # (JuangoCMS: the message, and the convert_alias hooks)
        @test cms_messages(c, r) == ["Page 'Hello world!' has been converted into an ordinary page."]
        a2 = create_alias!(child_page; update_slug = "alias-page-2")
        with_hook("before_convert_alias_page", (req, page) -> HttpResponse("Overridden!")) do
            @test text(post(c, al_aurl("convert_alias"; page_id = a2.id))) == "Overridden!"
        end
        @test al_reload(a2).alias_of_id == child_page.id
    end
end

# --- wagtail/admin/tests/pages/test_edit_page.py: the alias tests ---------------------------------------------------

@testset "wagtail admin test_edit_page: TestPageEdit (aliases)" begin
    cms_block() do
        c = Client(); cms_login(c)
        root_page = get(objects(Page); id = 2)
        child_page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        publish!(save_revision!(child_page))
        event_page = add_child!(get(objects(Page); id = 2), CT.EventPage(; title = "Event page", slug = "event-page", location = "the moon",
                                                                     audience = "public", cost = "free", date_from = Date(2001, 1, 1)))
        unpublished_page = add_child!(get(objects(Page); id = 2), CT.SimplePage(; title = "Hello unpublished world!", slug = "hello-unpublished-world",
                                                                            content = "hello", live = false, has_unpublished_changes = true))
        # test_edit_alias_page
        alias_page = create_alias!(event_page; update_slug = "new-event-page")
        r = get(c, al_aurl("edit"; page_id = alias_page.id))
        @test r.status == 200
        @test Juango.getheader(r, "Content-Type") == "text/html; charset=utf-8"
        @test assert_contains(r, "id=\"status-sidebar-live\"")
        @test assert_template_used(r, "cms/admin/pages/edit_alias.html")
        original_page_edit_url = al_aurl("edit"; page_id = event_page.id)
        @test assert_contains(r, "<a class=\"button button-secondary\" href=\"$original_page_edit_url\">Edit original page</a>"; html = true)
        # test_edit_alias_page_from_draft_page
        save_revision!(unpublished_page)
        alias_page2 = create_alias!(unpublished_page; update_slug = "an-alias-page")
        r = get(c, al_aurl("edit"; page_id = alias_page2.id))
        @test r.status == 200
        @test Juango.getheader(r, "Content-Type") == "text/html; charset=utf-8"
        @test assert_not_contains(r, "id=\"status-sidebar-live\"")
        @test assert_template_used(r, "cms/admin/pages/edit_alias.html")
        original_page_edit_url = al_aurl("edit"; page_id = unpublished_page.id)
        @test assert_contains(r, "<a class=\"button button-secondary\" href=\"$original_page_edit_url\">Edit original page</a>"; html = true)
        # test_post_edit_alias_page
        alias_page3 = create_alias!(child_page; update_slug = "new-child-page")
        r = post(c, al_aurl("edit"; page_id = alias_page3.id), Dict("title" => "I've been edited!", "content" => "Some content", "slug" => "hello-world"))
        @test r.status == 405
        # (JuangoCMS: the explorer marks aliases)
        @test occursin("alias</span>", text(get(c, al_aurl("explore"; parent_page_id = 2))))
    end
end

# --- wagtail/admin/tests/pages/test_copy_page.py: the alias tests ---------------------------------------------------

@testset "wagtail admin test_copy_page: TestPageCopy (aliases)" begin
    function al_copy_setup()
        root_page = get(objects(Page); id = 2)
        test_page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello", live = true, has_unpublished_changes = false))
        test_child_page = add_child!(test_page, CT.SimplePage(; title = "Child page", slug = "child-page", content = "hello", live = true, has_unpublished_changes = true))
        test_unpublished_child_page = add_child!(get(objects(Page); id = test_page.id), CT.SimplePage(; title = "Unpublished Child page", slug = "unpublished-child-page",
                                                                                                     content = "hello", live = false, has_unpublished_changes = true))
        sibling_page = add_child!(get(objects(Page); id = 2), CT.SimplePage(; title = "Sibling page", slug = "sibling-page", content = "hello", live = true, has_unpublished_changes = false))
        (; root_page = get(objects(Page); id = 2), test_page, test_child_page, test_unpublished_child_page, sibling_page)
    end
    cms_block() do
        c = Client(); user = cms_login(c)
        s = al_copy_setup()
        # (the copy form has the alias option)
        @test occursin("name=\"alias\"", text(get(c, al_aurl("copy"; page_id = s.test_page.id))))
        # test_page_copy_alias_post
        post_data = Dict("new_title" => "Hello world 2", "new_slug" => "hello-world-2", "new_parent_page" => string(s.root_page.id),
                         "copy_subpages" => "", "publish_copies" => "", "alias" => "on")
        r = post(c, al_aurl("copy"; page_id = s.test_page.id), post_data)
        @test assert_redirects(r, al_aurl("explore"; parent_page_id = s.root_page.id); fetch_redirect_response = false)
        page_copy = get(get_children(get(objects(Page); id = 2)); slug = "hello-world-2")
        @test page_copy.alias_of_id == s.test_page.id
        # (note: publish_copies is ignored; alias pages always keep the same state as their original)
        @test page_copy.live
        @test !page_copy.has_unpublished_changes
        @test page_copy.owner_id == user.id
        @test count(get_children(page_copy)) == 0
        @test all(isempty, Juango.find_problems(Page))
        # test_page_copy_alias_post_copy_subpages
        post_data = merge(post_data, Dict("new_title" => "Hello world 3", "new_slug" => "hello-world-3", "copy_subpages" => "on"))
        r = post(c, al_aurl("copy"; page_id = s.test_page.id), post_data)
        @test assert_redirects(r, al_aurl("explore"; parent_page_id = s.root_page.id); fetch_redirect_response = false)
        page_copy = get(get_children(get(objects(Page); id = 2)); slug = "hello-world-3")
        @test page_copy.alias_of_id == s.test_page.id
        @test page_copy.live
        @test !page_copy.has_unpublished_changes
        @test page_copy.owner_id == user.id
        @test count(get_children(page_copy)) == 2
        child_copy = first(filter(get_children(page_copy); slug = "child-page"))
        @test child_copy !== nothing
        @test child_copy.alias_of_id == s.test_child_page.id
        @test child_copy.live
        @test !child_copy.has_unpublished_changes
        unpublished_child_copy = first(filter(get_children(page_copy); slug = "unpublished-child-page"))
        @test unpublished_child_copy !== nothing
        @test unpublished_child_copy.alias_of_id == s.test_unpublished_child_page.id
        @test !unpublished_child_copy.live
        @test unpublished_child_copy.has_unpublished_changes
        @test all(isempty, Juango.find_problems(Page))
    end
    cms_block() do
        s = al_copy_setup()
        # test_page_create_alias_no_publish_permission_post (publish permission on a page we are not copying to: the
        # permission is checked at the destination, not just anywhere)
        al_group("Editors", "add", "change")
        grant_page_permission!(get(objects(Juango.Group); name = "cmstest Editors"), s.sibling_page, "publish")
        c, user = al_editor_client("cmstest Editors")
        post_data = Dict("new_title" => "Hello world 2", "new_slug" => "hello-world-2", "new_parent_page" => string(s.root_page.id),
                         "copy_subpages" => "on", "publish_copies" => "", "alias" => "on")
        r = post(c, al_aurl("copy"; page_id = s.test_page.id), post_data)
        @test r.status == 200
        @test r.context["errors"]["new_parent_page"] == ["You do not have permission to publish pages at \"$(s.root_page.title)\""]
        @test !exists(filter(get_children(s.root_page); slug = "hello-world-2"))
        # test_create_alias_as_editor_with_publishing_permission_at_destination
        post_data = merge(post_data, Dict("new_parent_page" => string(s.sibling_page.id)))
        r = post(c, al_aurl("copy"; page_id = s.test_page.id), post_data)
        @test assert_redirects(r, al_aurl("explore"; parent_page_id = s.sibling_page.id); fetch_redirect_response = false)
        page_copy = first(filter(get_children(get(objects(Page); id = s.sibling_page.id)); slug = "hello-world-2"))
        @test page_copy !== nothing
        @test page_copy.live
        @test !page_copy.has_unpublished_changes
        @test page_copy.alias_of_id == s.test_page.id
        @test page_copy.owner_id == user.id
        @test all(isempty, Juango.find_problems(Page))
    end
    cms_block() do
        s = al_copy_setup()
        # test_page_copy_alias_post_without_source_publish_permission (Wagtail's #7293: publish permission at the
        # destination but not the source; we only need to check that it didn't crash)
        destination_page = add_child!(get(objects(Page); id = 2), CT.SimplePage(; title = "Destination page", slug = "destination-page",
                                                                            content = "hello", live = true, has_unpublished_changes = false))
        g = al_group("Moderators", "add", "change", "publish", "lock", "unlock")
        update!(filter(objects(GroupPagePermission); group_id = g.id, permission__codename = "publish_page"); page_id = destination_page.id)
        c, _ = al_editor_client("cmstest Moderators")
        r = post(c, al_aurl("copy"; page_id = s.test_child_page.id),
                 Dict("new_title" => s.test_child_page.title, "new_slug" => s.test_child_page.slug, "new_parent_page" => string(destination_page.id),
                      "copy_subpages" => "", "publish_copies" => "", "alias" => ""))
        @test r.status == 302
    end
end
