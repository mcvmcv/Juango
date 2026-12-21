# The explorer's searching and filtering, and the admin page search, with Wagtail's own tests ported
# (wagtail/admin/tests/pages/test_explorer_view.py's TestPageExplorer search and filter tests, test_page_search.py's
# TestPageSearch). The rest of test_explorer_view.py is in cms_admin.jl. Wagtail's assertions on its own markup (soup
# selectors of its CSS classes, Stimulus attributes, teleported header buttons) are ported as JuangoCMS's markup has the same
# text, or left out where JuangoCMS has no such markup (each commented).
# julia --project=test lib/JuangoCMS/test/cms_explorer.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

ed_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
ed_html(r) = text(r)
"Wagtail's `local_datetime(y, m, d)`: midnight in the current time zone."
ed_local_datetime(y, m, d) = Juango.settings.USE_TZ ? Juango.make_aware(DateTime(y, m, d)) : DateTime(y, m, d)
ed_unescape(s) = replace(string(s), "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&#39;" => "'", "&#x27;" => "'", "&amp;" => "&")
ed_ids(r) = Any[p["id"] for p in r.context["pages"]]
"The text of the first active filter pill, and its clear link (Wagtail's `assertContainsActiveFilter`)."
function ed_active_filter(r)
    h = ed_html(r)
    m = match(r"<div class=\"w-active-filters\">.*?<span class=\"w-pill__content\">(.*?)</span>\s*<a class=\"w-pill__remove\" href=\"([^\"]*)\"[^>]*data-w-swap-reflect-value=\"true\""s, h)
    m === nothing ? nothing : (strip(ed_unescape(m.captures[1])), ed_unescape(m.captures[2]))
end
"Wagtail's `assertContainsActiveFilter(response, text, param)`: the pill's text, and its clear link without the parameter."
function ed_has_active_filter(r, txt, param)
    f = ed_active_filter(r)
    f !== nothing && f[1] == txt && !occursin(param, f[2])
end

"Wagtail's test_empty.json: the root page, the home page under it, and the default site."
function ed_empty_fixture!()
    root = Juango.add_root!(Page; title = "Root", slug = "root", live = true)
    home = add_child!(root, Page(; title = "Welcome to your new Wagtail site!", slug = "home", live = true))
    create(JuangoCMS.Site; hostname = "localhost", port = 80, root_page = home, is_default_site = true)
    JuangoCMS.clear_site_root_paths_cache!()
    (; root, home)
end
"Wagtail's TestPageExplorer's TestCase: no fixture, the migrations' root and home pages (and the default site)."
ed_block(f; kw...) = cms_block(; fixture = false, kw...) do
    ed_empty_fixture!()
    f()
end
"Wagtail's TestPageExplorer setUp: three children of the home page (one old, one new), the superuser logged in."
function ed_explorer_setup()
    root_page = page_at("/home/")
    child_page = add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
    old_page = add_child!(root_page, CT.StandardIndex(; title = "Old page", slug = "old-page", latest_revision_created_at = ed_local_datetime(2010, 1, 1)))
    new_page = add_child!(root_page, CT.SimplePage(; title = "New page", slug = "new-page", content = "hello",
                                                   latest_revision_created_at = ed_local_datetime(2016, 1, 1)))
    c = Client()
    user = cms_login(c)
    (; c, user, root_page, child_page, old_page, new_page)
end
"Wagtail's `create_user` (a user with a full name) for the owner filters (ids from 9000: cms_block deletes them; above
any in use, since other test files' users can have taken ids past 9100 on SQLite)."
ed_named_user(username, first_name, last_name; superuser = false) =
    create(Juango.User; id = max(9100, something(maximum((u.id for u in objects(Juango.User)); init = 0), 0)) + 1, username = username, email = username * "@example.com", password = "!", first_name, last_name,
           is_superuser = superuser, is_staff = superuser)
ed_explore(s; kw...) = get(s.c, ed_url("explore"; parent_page_id = s.root_page.id); data = Dict{String,Any}(string(k) => v for (k, v) in kw))

@testset "wagtail test_explorer_view: TestPageExplorer (searching and filtering)" begin
    ed_block() do
        s = ed_explorer_setup()
        # test_ordering_search_results_by_created_at
        r = ed_explore(s; q = "page", ordering = "latest_revision_created_at")
        @test r.status == 200 && "cms/admin/pages/index.html" in r.templates
        @test ed_ids(r) == [s.old_page.id, s.new_page.id]
        # test_ordering_search_results_by_content_type (not supported while searching: no error, and no link to it)
        r = ed_explore(s; q = "page", ordering = "content_type")
        @test r.status == 200 && "cms/admin/pages/index.html" in r.templates
        @test occursin("<th>Type</th>", ed_html(r))
        # test_reordering_disabled_when_searching_or_filtering
        si_ct = get_for_model(CT.StandardIndex).id
        for query in (Dict("q" => "old"), Dict("content_type" => si_ct), Dict("content_type" => si_ct, "q" => "old"))
            r = get(s.c, ed_url("explore"; parent_page_id = s.root_page.id); data = merge(Dict{String,Any}("ordering" => "ord"), query))
            @test r.status == 200 && "cms/admin/pages/index.html" in r.templates
            @test r.context["ordering"] == "-latest_revision_created_at"
            @test r.context["page_obj"] isa Juango.Page           # (paginated)
        end
        # test_search
        url = ed_url("explore"; parent_page_id = s.root_page.id)
        r = ed_explore(s; q = "old")
        @test r.status == 200 && "cms/admin/pages/index.html" in r.templates
        @test ed_ids(r) == [s.old_page.id]
        @test occursin("<a href=\"$url?q=old&amp;search_all=1\">Search the whole site</a>", ed_html(r))
        @test occursin("1-1 of 1 page in '<span class=\"w-title-ellipsis\">Welcome to your new Wagtail site!</span>'.", ed_html(r))
        # test_search_results
        r = get(s.c, ed_url("explore_results"; parent_page_id = s.root_page.id); data = Dict("q" => "old"))
        @test r.status == 200 && "cms/admin/pages/index_results.html" in r.templates && !("cms/admin/pages/index.html" in r.templates)
        @test ed_ids(r) == [s.old_page.id]
        @test occursin("1-1 of 1", ed_html(r))
        # test_search_searches_descendants (the explorer's root: the superuser's is the tree's root)
        r = get(s.c, ed_url("explore_root"); data = Dict("q" => "old"))
        @test r.status == 200 && ed_ids(r) == [s.old_page.id]
        # (results that aren't children of the page explored show their parent)
        @test occursin("<a href=\"$(ed_url("explore"; parent_page_id = s.root_page.id))\"><svg class=\"icon icon-arrow-right default\" aria-hidden=\"true\"><use href=\"#icon-arrow-right\"></use></svg>Welcome to your new Wagtail site!</a>", ed_html(r))
        r = get(s.c, ed_url("explore"; parent_page_id = s.new_page.id); data = Dict("q" => "old"))
        @test r.status == 200 && isempty(ed_ids(r))
        # test_search_whole_tree
        url = ed_url("explore"; parent_page_id = s.new_page.id)
        r = get(s.c, url; data = Dict("q" => "old", "search_all" => "1"))
        @test r.status == 200 && ed_ids(r) == [s.old_page.id]
        @test occursin("<a href=\"$url?q=old\">Search in '<span class=\"w-title-ellipsis\">New page</span>'</a>", ed_html(r))
        @test occursin("1-1 of 1 page across entire site.", ed_html(r))
    end
    for disable in (false, true)
        # test_search_whole_tree_filter_by_permissions, test_search_whole_tree_disable_filter_by_permissions
        ed_block(; WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS = !disable) do
            s = ed_explorer_setup()
            restricted_page = add_child!(s.root_page, CT.SimplePage(; title = "Restricted old page", slug = "restricted-old-page", content = "hello"))
            g = create(Juango.Group; name = "cmstest Old page editors")
            Juango.add!(g.permissions, get(objects(Juango.Permission); codename = "access_admin"))
            grant_page_permission!(g, s.old_page, "change")
            grant_page_permission!(g, s.new_page, "change")
            u = s.user; u.is_superuser = false; save!(u)
            Juango.add!(u.groups, g)
            force_login!(s.c, reload_user(u))
            r = get(s.c, ed_url("explore"; parent_page_id = s.new_page.id); data = Dict("q" => "old", "search_all" => "1"))
            @test r.status == 200
            @test ed_ids(r) == (disable ? [s.old_page.id, restricted_page.id] : [s.old_page.id])
        end
    end
    ed_block() do
        s = ed_explorer_setup()
        # test_filter_by_page_type
        new_page_child = add_child!(s.new_page, CT.SimplePage(; title = "New page child", slug = "new-page-child", content = "new page child"))
        pt = get_for_model(CT.SimplePage).id
        r = ed_explore(s; content_type = pt)
        @test r.status == 200
        @test Set(ed_ids(r)) == Set([s.child_page.id, s.new_page.id, new_page_child.id])
        @test ed_has_active_filter(r, "Page type: Simple page", "content_type=$pt")
        # ("Page" isn't one of the page types)
        labels = [strip(ed_unescape(m.captures[1])) for m in eachmatch(r"<label><input type=\"checkbox\" name=\"content_type\" value=\"\d+\"[^>]*> ([^<]*)</label>",
                                                                                     match(r"<div id=\"id_content_type\">(.*?)</div>"s, ed_html(r)).captures[1])]
        @test "Simple page" in labels && !("Page" in labels)
    end
    ed_block() do
        s = ed_explorer_setup()
        # test_filter_by_date_updated
        new_page_child = add_child!(s.new_page, CT.SimplePage(; title = "New page child", slug = "new-page-child", content = "new page child",
                                                              latest_revision_created_at = ed_local_datetime(2016, 1, 1)))
        r = ed_explore(s; latest_revision_created_at_from = "2015-01-01")
        @test r.status == 200 && Set(ed_ids(r)) == Set([s.new_page.id, new_page_child.id])
        @test ed_has_active_filter(r, "Date updated: Jan. 1, 2015 - any", "latest_revision_created_at_from=2015-01-01")
        # test_filter_by_date_updated_results (the header buttons Wagtail teleports from the results: JuangoCMS's results
        # don't carry the header)
        r = get(s.c, ed_url("explore_results"; parent_page_id = s.root_page.id); data = Dict("latest_revision_created_at_from" => "2015-01-01"))
        @test r.status == 200 && Set(ed_ids(r)) == Set([s.new_page.id, new_page_child.id])
        @test ed_has_active_filter(r, "Date updated: Jan. 1, 2015 - any", "latest_revision_created_at_from=2015-01-01")
    end
    ed_block() do
        s = ed_explorer_setup()
        # test_filter_by_owner
        barry = ed_named_user("barry", "Barry", "Manilow")
        ed_named_user("larry", "Larry", "King")
        new_page_child = add_child!(s.new_page, CT.SimplePage(; title = "New page child", slug = "new-page-child", content = "new page child", owner = barry))
        r = ed_explore(s)
        @test r.status == 200
        @test occursin("Barry Manilow", ed_html(r)) && !occursin("Larry King", ed_html(r))   # (only users who own pages)
        r = ed_explore(s; owner = barry.pk)
        @test r.status == 200 && Set(ed_ids(r)) == Set([new_page_child.id])
        @test ed_has_active_filter(r, "Owner: Barry Manilow", "owner=$(barry.pk)")
    end
    ed_block() do
        s = ed_explorer_setup()
        # test_filter_by_edited_by_user
        barry = ed_named_user("barry", "Barry", "Manilow"; superuser = true)
        ed_named_user("larry", "Larry", "King")
        force_login!(s.c, barry)
        r = post(s.c, ed_url("edit"; page_id = s.child_page.id), Dict("title" => "Hello world!", "content" => "hello from Barry", "slug" => "hello-world"))
        @test r.status == 302
        r = ed_explore(s; edited_by = barry.pk)
        @test r.status == 200
        @test occursin("Barry Manilow", ed_html(r)) && !occursin("Larry King", ed_html(r))   # (only users who edited pages)
        @test Set(ed_ids(r)) == Set([s.child_page.id])
        @test ed_has_active_filter(r, "Edited by: Barry Manilow", "edited_by=$(barry.pk)")
    end
    ed_block() do
        s = ed_explorer_setup()
        # test_filter_by_site
        new_site = create(JuangoCMS.Site; hostname = "new.example.com", root_page = s.new_page)
        new_page_child = add_child!(s.new_page, CT.SimplePage(; title = "New page child", slug = "new-page-child", content = "new page child"))
        r = ed_explore(s; site = new_site.pk)
        @test r.status == 200 && Set(ed_ids(r)) == Set([s.new_page.id, new_page_child.id])
        @test ed_has_active_filter(r, "Site: new.example.com", "site=$(new_site.pk)")
    end
    ed_block() do
        s = ed_explorer_setup()
        # test_filter_by_has_child_pages
        new_page_child = add_child!(s.new_page, CT.SimplePage(; title = "New page child", slug = "new-page-child", content = "new page child"))
        r = ed_explore(s; has_child_pages = "true")
        @test r.status == 200 && Set(ed_ids(r)) == Set([s.new_page.id])
        @test ed_has_active_filter(r, "Has child pages: Yes", "has_child_pages=true")
        r = ed_explore(s; has_child_pages = "false")
        @test r.status == 200 && Set(ed_ids(r)) == Set([s.child_page.id, s.old_page.id, new_page_child.id])
        @test ed_has_active_filter(r, "Has child pages: No", "has_child_pages=false")
        # test_invalid_filter
        r = ed_explore(s; has_child_pages = "unknown")
        @test r.status == 200
        @test !occursin("w-active-filters", ed_html(r))
        @test occursin("<div class=\"w-field__errors\"><p class=\"error-message\">Select a valid choice. unknown is not one of the available choices.</p></div>", ed_html(r))
    end
    ed_block(; WAGTAIL_I18N_ENABLED = true, WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")],
              LANGUAGES = [("en", "English"), ("fr", "French")]) do
        s = ed_explorer_setup()
        # test_filter_by_locale_and_search
        fr = create(Locale; language_code = "fr")
        copy_for_translation(s.root_page, fr; copy_parents = true)
        r = ed_explore(s; locale = "en", q = "hello")
        @test r.status == 200 && s.child_page.id in ed_ids(r)
        @test ed_has_active_filter(r, "Locale: English", "locale=en")
    end
end

# --- test_page_search.py ------------------------------------------------------------------------------------------------

"Wagtail's TestPageSearch: the empty fixture, the superuser logged in (searched by the fallback backend, as Wagtail's test settings)."
function ed_search_block(f; kw...)
    cms_block(; fixture = false, kw...) do
        fx = ed_empty_fixture!()
        c = Client()
        user = cms_login(c)
        f((; c, user, fx...))
    end
end
ed_search(s, params = Dict{String,Any}(); url_name = "search") = get(s.c, ed_url(url_name); data = params)
ed_lunar(title; date = ed_local_datetime(2016, 1, 1), live = true) =
    CT.SingleEventPage(; title, location = "the moon", audience = "public", cost = "free", date_from = Date(2001, 1, 1),
                       latest_revision_created_at = date, live)
ed_hello(title, slug, content) = CT.SimplePage(; title, slug, content, live = true, has_unpublished_changes = false)
"Wagtail's `user.is_superuser = False` with the editor's access only."
function ed_demote!(s)
    u = s.user; u.is_superuser = false; save!(u)
    Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
    force_login!(s.c, reload_user(u))
    reload_user(u)
end

@testset "wagtail test_page_search: TestPageSearch" begin
    ed_search_block() do s
        # test_view (Wagtail's query count, 22, is its own)
        r = ed_search(s)
        @test r.status == 200 && "cms/admin/pages/search.html" in r.templates
        # test_search
        new_page = add_child!(s.home, ed_hello("Hello from Cauldron Lake", "bright-falls", "It's not a lake, it's an ocean"))
        r = ed_search(s, Dict("q" => "Hello"))
        @test r.status == 200 && "cms/admin/pages/search.html" in r.templates
        @test r.context["query_string"] == "Hello"
        nxt = "next=" * Juango.urlquote(ed_url("search"))
        @test occursin("href=\"$(ed_url("copy"; page_id = new_page.pk))?$nxt\"", ed_html(r))
        # test_ajax
        r = ed_search(s, Dict("q" => "Hello"); url_name = "search_results")
        @test r.status == 200 && !("cms/admin/pages/search.html" in r.templates) && "cms/admin/pages/search_results.html" in r.templates
        @test r.context["query_string"] == "Hello"
        @test occursin("href=\"$(ed_url("copy"; page_id = new_page.pk))?$nxt\"", ed_html(r))
        # test_pagination
        for p in ("0", "1", "-1", "9999", "Not a page")
            r = ed_search(s, Dict("q" => "Hello", "p" => p))
            @test r.status == 200 && "cms/admin/pages/search.html" in r.templates
        end
        # test_root_can_appear_in_search_results
        r = ed_search(s, Dict("q" => "root"))
        @test r.status == 200 && any(p -> p["page"].slug == "root", r.context["pages"])
        # test_bulk_action_rendered (the footer's buttons: `next` is the form's, not in their URLs)
        r = ed_search(s)
        @test occursin("data-bulk-action-button", ed_html(r))
        @test all(m -> !occursin("next=", m.captures[1]), eachmatch(r"formaction=\"([^\"]*)\"[^>]*data-bulk-action-button", ed_html(r)))
    end
    ed_search_block() do s
        # test_search_searchable_fields
        add_child!(s.home, ed_hello("Greetings!", "hello", "good morning"))
        @test !occursin("There is one matching page", ed_html(ed_search(s, Dict("q" => "hello"))))   # (not the slug)
        @test occursin("There is one matching page", ed_html(ed_search(s, Dict("q" => "greetings"))))
        # test_search_uses_admin_display_title_from_specific_class
        add_child!(s.home, ed_lunar("Lunar event"))
        @test occursin("Lunar event (single event)", ed_html(ed_search(s, Dict("q" => "lunar"))))
    end
    ed_search_block() do s
        # test_search_no_perms
        ed_demote!(s)
        @test assert_redirects(ed_search(s), ed_url("home"); fetch_redirect_response = false)
    end
    for disable in (false, true)
        # test_search_filter_by_permissions, test_search_disable_filter_by_permissions
        ed_search_block(; WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS = !disable) do s
            visible_page = add_child!(s.home, ed_hello("Hello from Cauldron Lake", "bright-falls", "It's not a lake, it's an ocean"))
            invisible_page = add_child!(s.home, ed_hello("Hello from Twin Peaks", "twin-peaks", "It's not a town, it's a state of mind"))
            u = ed_demote!(s)
            g = create(Juango.Group; name = "cmstest Cauldron Lake")
            Juango.add!(u.groups, g)
            grant_page_permission!(g, visible_page, "change")
            force_login!(s.c, reload_user(u))
            r = ed_search(s, Dict("q" => "Hello"))
            @test sort([p["id"] for p in r.context["pages"]]) == sort(disable ? [visible_page.id, invisible_page.id] : [visible_page.id])
        end
    end
    ed_search_block() do s
        # test_search_order_by_title
        e1 = add_child!(s.home, ed_lunar("Lunar event"))
        e2 = add_child!(s.home, ed_lunar("A Lunar event"))
        @test [p["id"] for p in ed_search(s, Dict("q" => "Lunar", "ordering" => "title")).context["pages"]] == [e2.id, e1.id]
        @test [p["id"] for p in ed_search(s, Dict("q" => "Lunar", "ordering" => "-title")).context["pages"]] == [e1.id, e2.id]
    end
    ed_search_block() do s
        # test_search_order_by_updated
        e1 = add_child!(s.home, ed_lunar("Lunar event"))
        e2 = add_child!(s.home, ed_lunar("Lunar event 2"; date = ed_local_datetime(2015, 1, 1)))
        @test [p["id"] for p in ed_search(s, Dict("q" => "Lunar", "ordering" => "latest_revision_created_at")).context["pages"]] == [e2.id, e1.id]
        @test [p["id"] for p in ed_search(s, Dict("q" => "Lunar", "ordering" => "-latest_revision_created_at")).context["pages"]] == [e1.id, e2.id]
    end
    ed_search_block() do s
        # test_search_order_by_status
        live_event = add_child!(s.home, ed_lunar("Lunar event"))
        draft_event = add_child!(s.home, ed_lunar("Lunar event"; live = false))
        @test [p["id"] for p in ed_search(s, Dict("q" => "Lunar", "ordering" => "live")).context["pages"]] == [draft_event.id, live_event.id]
        @test [p["id"] for p in ed_search(s, Dict("q" => "Lunar", "ordering" => "-live")).context["pages"]] == [live_event.id, draft_event.id]
    end
    ed_search_block() do s
        # test_search_filter_content_type (Wagtail's demosite.standardpage: a page type of its test settings; here one of JuangoCMS's)
        @test ed_search(s, Dict("content_type" => "cmstests.standardindex")).status == 200
        @test ed_search(s, Dict("content_type" => "cmstests.standardindex.error")).status == 404
        # test_empty_search_renders_content_type_facets
        add_child!(s.home, CT.EventIndex(; title = "ALL THE EVENTS", intro = "It's just a nod to the canon"))
        url = ed_url("search")
        for params in (Dict("q" => ""), Dict{String,Any}())
            r = ed_search(s, params)
            @test r.status == 200 && "cms/admin/pages/search.html" in r.templates
            @test r.context["query_string"] == ""
            h = ed_html(r)
            @test occursin("Page types", h) && occursin("All (3)", h)
            @test occursin("Page (2)", h)                      # (the fixture's root and home pages)
            @test occursin("ALL THE EVENTS", h)
            @test occursin("Event index (1)", h)
            @test occursin("$url?q=&amp;content_type=cmstests.eventindex", h)
            @test occursin("<th>Type</th>", h)                 # (no link to order by type)
        end
    end
    ed_search_block() do s
        # test_empty_search_with_content_type_filter
        add_child!(s.home, CT.EventIndex(; title = "ALL THE EVENTS", intro = "It's just a nod to the canon"))
        add_child!(s.home, ed_lunar("Lunar event"))
        url = ed_url("search")
        for params in (Dict("q" => "", "content_type" => "cmstests.singleeventpage"), Dict("content_type" => "cmstests.singleeventpage"))
            r = ed_search(s, params)
            @test r.status == 200 && "cms/admin/pages/search.html" in r.templates
            @test r.context["query_string"] == ""
            h = ed_html(r)
            @test occursin("Page types", h) && occursin("All (4)", h) && occursin("Page (2)", h) && occursin("Single event page (1)", h)
            @test occursin("Lunar event", h) && !occursin("ALL THE EVENTS", h)
            @test occursin("Event index (1)", h)
            @test occursin("$url?q=&amp;content_type=cmstests.eventindex", h)
        end
    end
end
