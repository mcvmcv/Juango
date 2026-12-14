# Page viewsets (src/admin/page_viewsets.jl), with Wagtail's tests ported: wagtail/admin/tests/pages/test_page_viewset.py
# (TestPageViewSet, TestPageViewSetRegistry, TestCustomExplorableIndexView, TestCustomViews), the EventPage PageViewSet
# tests of test_content_type_use_view.py's TestContentTypeUse (skipped in cms_choose_parent.jl), test_custom_listing.py's
# TestCustomListing and test_parent_page_chooser_view.py's "event_pages" chooser. Wagtail's test app registers its
# EventPageViewSet and CustomPageViewSet for every test; here each block registers them and takes them out after (other
# test files share the process). Wagtail's views are marked with an X-Wagtail-ViewSet header by an overridden
# get_view_by_name: here the viewsets' `get_view_by_name`. Differences, each noted where it is: the listing template is
# JuangoCMS's (its rows' cells are checked through the context), keys are looked up by title rather than hard-coded, and
# PageViewSetRegistry.as_view's kwargs checks have no counterpart (each URL says how its viewset is found).
# Helpers are named pv_.
# julia --project=test lib/JuangoCMS/test/cms_page_viewsets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module PvViewSetTests
using Juango, JuangoCMS
# (test_multiple_default_parent_models' models: no page may be made under the parents, so other files don't see them)
@model struct PvBaseChild <: Page
    Meta(app_label = "cmstests", table = "cmstests_pv_basechild", parent_page_types = ["cmstests.PvBaseParent", "cmstests.PvBaseAndSpecificParent"])
end
@model struct PvSpecificChild <: PvBaseChild
    Meta(app_label = "cmstests", table = "cmstests_pv_specificchild", parent_page_types = ["cmstests.PvSpecificParent", "cmstests.PvBaseAndSpecificParent"])
end
@model struct PvBaseParent <: Page
    Meta(app_label = "cmstests", table = "cmstests_pv_baseparent", subpage_types = [PvBaseChild], parent_page_types = [])
end
@model struct PvBaseAndSpecificParent <: Page
    Meta(app_label = "cmstests", table = "cmstests_pv_baseandspecificparent", subpage_types = [PvBaseChild, PvSpecificChild], parent_page_types = [])
end
@model struct PvSpecificParent <: Page
    Meta(app_label = "cmstests", table = "cmstests_pv_specificparent", subpage_types = [PvSpecificChild], parent_page_types = [])
end
end # module PvViewSetTests
const PVT = PvViewSetTests

redirect_stdout(devnull) do
    ms = Any[PVT.PvBaseChild, PVT.PvSpecificChild, PVT.PvBaseParent, PVT.PvBaseAndSpecificParent, PVT.PvSpecificParent]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

"A view wrapper marking its responses with the viewset's name (Wagtail's test app's get_view_by_name_override)."
pv_marker(label) = (vs, name, view) -> function (req; kw...)
    r = view(req; kw...)
    Juango.setheader!(r, "X-Wagtail-ViewSet", label)
    r
end
"Wagtail's test app's EventPageViewSet."
pv_event_viewset() = PageViewSet(; model = CT.EventPage, parent_models = [CT.EventIndex], icon = "calendar",
                                 list_display = [page_listing_columns()..., "audience"], list_filter = ["audience"],
                                 list_export = ["pk", "title", "audience", "date_from"], list_per_page = 10, ordering = ("date_from", "title"),
                                 get_view_by_name = pv_marker("EventPageViewSet"))
"A block with Wagtail's test app's EventPageViewSet and CustomPageViewSet registered."
function pv_with_viewsets(f)
    evs, cvs = pv_event_viewset(), PageViewSet(; get_view_by_name = pv_marker("CustomPageViewSet"))
    register_page_viewset!(evs); register_page_viewset!(cvs)
    try
        f()
    finally
        unregister_page_viewset!(evs); unregister_page_viewset!(cvs)
    end
end
"Wagtail's test app's EventPageListingViewSet (\"event_pages\"), registered once: its URLs stay."
const PV_EVENT_PAGES = register_page_viewset!(PageListingViewSet("event_pages"; model = CT.EventPage, icon = "calendar", menu_label = "Event pages",
    list_display = [page_listing_columns()..., JuangoCMS.ListColumn("audience"; label = "Audience", sort_key = "audience")],
    list_filter = ["audience"], list_export = ["pk", "title", "audience", "date_from"]))

pv_html(r) = replace(text(r), "&amp;" => "&")
pv_vsname(r) = Juango.getheader(r, "X-Wagtail-ViewSet")
pv_audiences(r) = [p.audience for p in r.context["object_list"]]
pv_eid(title) = get(objects(CT.EventPage); title = title).pk
"The title column's header (Wagtail's `main table th.title`)."
pv_title_th(h) = (m = match(r"<th class=\"title\">(.*?)</th>"s, h); m === nothing ? nothing : m.captures[1])
"The links of a dropdown's content (`[data-w-dropdown-target=\"content\"] a`): (href, label) each."
pv_dropdown_links(h) = [(m[1], m[2]) for m in eachmatch(r"<a href=\"([^\"]*)\" download>([^<]*)</a>", h)]
"The results' header buttons teleport template's contents."
function pv_teleport(h)
    m = match(r"<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#w-slim-header-buttons\" data-w-teleport-mode-value=\"innerHTML\">(.*?)</template>"s, h)
    m === nothing ? nothing : m.captures[1]
end
pv_csv_lines(r) = split(strip(String(copy(r.body))), "\r\n")
"An XLSX download's cells: numbers as Ints, date cells (the 4th column) as Dates."
function pv_xlsx(r)
    rows = Juango.read_xlsx(Vector{UInt8}(r.body))
    [i == 1 ? Any[string(x) for x in row] : Any[Int(row[1]), row[2], row[3], Juango.excel_date(row[4])] for (i, row) in enumerate(rows)]
end
pv_disposition(r) = Juango.getheader(r, "Content-Disposition")
"Add an event page under `parent` (Wagtail's EventPage(...) and add_child)."
pv_event!(parent, title, date; audience = "public") =
    add_child!(parent, CT.EventPage(; title = title, date_from = date, audience = audience, location = "Somewhere", cost = "free"))

# --- TestPageViewSet ----------------------------------------------------------------------------------------------------

@testset "TestPageViewSet" begin
    # test_default_parent_models_with_type_restrictions (test_default_parent_models: SimplePage's parents are those of
    # every file's page types here, so its emptiness isn't checked)
    @test JuangoCMS.viewset_parent_models(PageViewSet(; model = CT.SimpleChildPage)) == [CT.SimpleParentPage]
    @test JuangoCMS.viewset_parent_models(PageViewSet(; model = CT.BusinessChild)) == [CT.BusinessSubIndex]
    @test JuangoCMS.viewset_parent_models(PageViewSet()) == [Page]
    # test_multiple_default_parent_models
    @test JuangoCMS.viewset_parent_models(PageViewSet(; model = PVT.PvBaseChild)) == [PVT.PvBaseParent, PVT.PvBaseAndSpecificParent]
    @test JuangoCMS.viewset_parent_models(PageViewSet(; model = PVT.PvSpecificChild)) == [PVT.PvSpecificParent]
    # (given ones are kept)
    @test JuangoCMS.viewset_parent_models(pv_event_viewset()) == [CT.EventIndex]
end

# --- TestPageViewSetRegistry --------------------------------------------------------------------------------------------

@testset "TestPageViewSetRegistry" begin
    cms_block() do
        pv_with_viewsets() do
            c = Client(); cms_login(c)
            # test_as_view (by the page, the parent page, the type, and the default viewset)
            event_page = first(order_by(objects(CT.EventPage), "pk"))
            event_index = first(objects(CT.EventIndex))
            for (url, name) in ((reverse_url("cmsadmin:edit"; page_id = event_page.pk), "EventPageViewSet"),
                                (reverse_url("cmsadmin:explore"; parent_page_id = event_index.pk), "EventPageViewSet"),
                                (reverse_url("cmsadmin:type_use"; app = "cmstests", model = "eventpage"), "EventPageViewSet"),
                                (reverse_url("cmsadmin:explore_root"), "CustomPageViewSet"))
                r = get(c, url)
                @test r.status == 200
                @test pv_vsname(r) == name
            end
            # (a subtype's pages are its parent type's: SingleEventPage's)
            st_patrick = get(objects(Page); url_path = "/home/events/saint-patrick/")
            @test pv_vsname(get(c, reverse_url("cmsadmin:edit"; page_id = st_patrick.pk))) == "EventPageViewSet"
            # (another type's: the default viewset's)
            @test pv_vsname(get(c, reverse_url("cmsadmin:edit"; page_id = page_at("/home/").pk))) == "CustomPageViewSet"
            # test_as_view_with_nonexistent_view_name: (no counterpart: a page that doesn't exist is a 404)
            @test_throws Juango.Http404 JuangoCMS.routed_page_viewset(:page_id, (; page_id = 999999))
            @test get(c, reverse_url("cmsadmin:edit"; page_id = 999999)).status == 404
        end
        # (taken out: the default viewset again)
        @test JuangoCMS.page_viewset_for_type(CT.EventPage) === JuangoCMS.default_page_viewset()
    end
end

# --- TestCustomExplorableIndexView --------------------------------------------------------------------------------------

@testset "TestCustomExplorableIndexView" begin
    cms_block() do
        pv_with_viewsets() do
            c = Client(); cms_login(c)
            event_index_page = first(objects(CT.EventIndex))
            parent = get_parent(event_index_page)
            url = reverse_url("cmsadmin:explore"; parent_page_id = event_index_page.id)
            results_url = reverse_url("cmsadmin:explore_results"; parent_page_id = event_index_page.id)
            # test_get
            r = get(c, url)
            @test r.status == 200
            @test "cms/admin/pages/index.html" in r.templates
            @test [(b["url"], b["title"]) for b in r.context["breadcrumbs"]][end-1:end] ==
                  [(reverse_url("cmsadmin:explore"; parent_page_id = parent.pk), JuangoCMS.admin_display_title(specific(parent))), (url, "Events")]
            h = pv_html(r)
            @test occursin("<svg class=\"icon icon-calendar w-breadcrumbs__icon\" aria-hidden=\"true\"><use href=\"#icon-calendar\"></use></svg>", h)
            @test occursin("<th class=\"audience\"><a href=\"?ordering=audience\">Audience</a></th>", h)
            # (JuangoCMS's type column is the verbose name; Saint Patrick's title is its type's admin display title, as Wagtail's)
            @test [(row["title"], row["type"], row["status"], row["cells"]) for row in r.context["pages"]] == [
                ("Christmas", "event page", "live", ["Public"]), ("Saint Patrick (single event)", "single event page", "live", ["Private"]),
                ("Ameristralia Day", "event page", "live", ["Public"]), ("Someone Else's Event", "event page", "draft", ["Private"]),
                ("Tentative Unpublished Event", "event page", "draft", ["Public"])]
            # test_order_by_audience
            r = get(c, url; data = Dict("ordering" => "audience"))
            @test r.status == 200 && pv_audiences(r) == ["private", "private", "public", "public", "public"]
            # test_filter
            r = get(c, url; data = Dict("audience" => "private"))
            @test r.status == 200 && pv_audiences(r) == ["private", "private"]
            th = pv_title_th(pv_html(r))
            @test occursin("<a href=\"$url?audience=private&search_all=1\">Search the whole site</a>", th)
            @test occursin("1-2 of 2 event pages in '<span class=\"w-title-ellipsis\">Events</span>'.", th)
            # test_filter_results (the export links keep the filters; JuangoCMS's teleported header holds only those)
            r = get(c, results_url; data = Dict("audience" => "private"))
            @test r.status == 200 && "cms/admin/pages/index_results.html" in r.templates
            @test pv_audiences(r) == ["private", "private"]
            @test pv_dropdown_links(something(pv_teleport(pv_html(r)), "")) ==
                  [("$results_url?audience=private&export=xlsx", "Download XLSX"), ("$results_url?audience=private&export=csv", "Download CSV")]
            # test_search_filter
            r = get(c, url; data = Dict("q" => "event", "audience" => "private"))
            @test r.status == 200
            @test Set(p.title for p in r.context["object_list"]) == Set(["Someone Else's Event"]) && pv_audiences(r) == ["private"]
            th = pv_title_th(pv_html(r))
            @test occursin(r"<a href=\"[^\"]*\?(q=event&audience=private|audience=private&q=event)&search_all=1\">Search the whole site</a>", th)
            @test occursin("1-1 of 1 event page in '<span class=\"w-title-ellipsis\">Events</span>'.", th)
            # test_render_export_buttons
            h = pv_html(get(c, url))
            m = match(r"<nav id=\"w-slim-header-buttons\">(.*?)</nav>"s, h)
            @test m !== nothing && occursin("data-controller=\"w-dropdown\"", m.captures[1])
            @test Set(pv_dropdown_links(m.captures[1])) == Set([("$url?export=csv", "Download CSV"), ("$url?export=xlsx", "Download XLSX")])
            # test_csv_export
            ids = Dict(t => pv_eid(t) for t in ("Ameristralia Day", "Christmas", "Saint Patrick", "Someone Else's Event", "Tentative Unpublished Event"))
            r = get(c, url; data = Dict("export" => "csv", "ordering" => "title"))
            @test r.status == 200 && pv_disposition(r) == "attachment; filename=\"cmstests_eventpage.csv\""
            @test pv_csv_lines(r) == ["Pk,Title,Audience,Start date", "$(ids["Ameristralia Day"]),Ameristralia Day,public,2015-04-22",
                                      "$(ids["Christmas"]),Christmas,public,2014-12-25", "$(ids["Saint Patrick"]),Saint Patrick,private,2014-12-25",
                                      "$(ids["Someone Else's Event"]),Someone Else's Event,private,2015-07-04",
                                      "$(ids["Tentative Unpublished Event"]),Tentative Unpublished Event,public,2015-07-04"]
            r = get(c, url; data = Dict("export" => "csv", "audience" => "private", "ordering" => "title"))
            @test pv_csv_lines(r) == ["Pk,Title,Audience,Start date", "$(ids["Saint Patrick"]),Saint Patrick,private,2014-12-25",
                                      "$(ids["Someone Else's Event"]),Someone Else's Event,private,2015-07-04"]
            # test_xlsx_export
            r = get(c, url; data = Dict("export" => "xlsx", "audience" => "private", "ordering" => "title"))
            @test r.status == 200 && pv_disposition(r) == "attachment; filename=\"cmstests_eventpage.xlsx\""
            @test pv_xlsx(r) == [Any["Pk", "Title", "Audience", "Start date"],
                                 Any[ids["Saint Patrick"], "Saint Patrick", "private", Date(2014, 12, 25)],
                                 Any[ids["Someone Else's Event"], "Someone Else's Event", "private", Date(2015, 7, 4)]]
            r = get(c, url; data = Dict("export" => "xlsx", "ordering" => "title"))
            @test length(pv_xlsx(r)) == 6 && pv_xlsx(r)[2] == Any[ids["Ameristralia Day"], "Ameristralia Day", "public", Date(2015, 4, 22)]
        end
    end
    cms_block() do
        pv_with_viewsets() do
            c = Client(); cms_login(c)
            event_index_page = first(objects(CT.EventIndex))
            url = reverse_url("cmsadmin:explore"; parent_page_id = event_index_page.id)
            # test_search_filter_whole_tree
            pv_event!(page_at("/home/"), "Nice private event", Date(2026, 4, 1); audience = "private")
            r = get(c, url; data = Dict("q" => "event", "audience" => "private", "search_all" => "1"))
            @test r.status == 200
            @test Set(p.title for p in r.context["object_list"]) == Set(["Nice private event", "Someone Else's Event"])
            @test pv_audiences(r) == ["private", "private"]
            th = pv_title_th(pv_html(r))
            @test occursin(r"<a href=\"[^\"]*\?(q=event&audience=private|audience=private&q=event)\">Search in '<span class=\"w-title-ellipsis\">Events</span>'</a>", th)
            @test occursin("1-2 of 2 event pages across entire site.", th)
            # test_default_order_by_date_from
            pv_event!(event_index_page, "New Years 2025", Date(2015, 1, 1))
            r = get(c, url)
            @test [string(p.date_from) for p in r.context["object_list"]] ==
                  ["2014-12-25", "2014-12-25", "2015-01-01", "2015-04-22", "2015-07-04", "2015-07-04"]
            # test_list_per_page (19 more: 25 event pages)
            for i in 1:19
                pv_event!(event_index_page, "Event $i", Date(2015, 1, i))
            end
            r = get(c, url)
            @test length(r.context["object_list"]) == 10
            @test r.context["page_obj"].paginator.num_pages == 3
            @test occursin("Page 1 of 3</span> <span class=\"w-pagination__count\">25 event pages</span>", text(r))
        end
    end
end

# --- TestContentTypeUse's EventPageViewSet tests --------------------------------------------------------------------------

@testset "TestContentTypeUse (EventPageViewSet)" begin
    cms_block() do
        pv_with_viewsets() do
            c = Client(); cms_login(c)
            url = reverse_url("cmsadmin:type_use"; app = "cmstests", model = "eventpage")
            results_url = reverse_url("cmsadmin:type_use_results"; app = "cmstests", model = "eventpage")
            # test_order_by_audience
            r = get(c, url; data = Dict("ordering" => "audience"))
            @test r.status == 200 && pv_audiences(r) == ["private", "private", "private", "public", "public", "public"]
            # test_filter (not the explorable view: no link to search the whole tree)
            r = get(c, url; data = Dict("audience" => "private"))
            @test pv_audiences(r) == ["private", "private", "private"]
            th = pv_title_th(pv_html(r))
            @test th !== nothing && !occursin("search_all=1", th)
            # test_filter_results
            r = get(c, results_url; data = Dict("audience" => "private"))
            @test r.status == 200 && "cms/admin/pages/index_results.html" in r.templates
            @test pv_audiences(r) == ["private", "private", "private"]
            @test pv_dropdown_links(something(pv_teleport(pv_html(r)), "")) ==
                  [("$results_url?audience=private&export=xlsx", "Download XLSX"), ("$results_url?audience=private&export=csv", "Download CSV")]
            # test_search_filter
            r = get(c, url; data = Dict("q" => "event", "audience" => "private"))
            @test Set(p.title for p in r.context["object_list"]) == Set(["Someone Else's Event"]) && pv_audiences(r) == ["private"]
            @test !occursin("search_all=1", pv_title_th(pv_html(r)))
            # test_default_order_by_date_from
            r = get(c, url)
            @test [string(p.date_from) for p in r.context["object_list"]] ==
                  ["2014-12-25", "2014-12-25", "2015-04-22", "2015-07-04", "2015-07-04", "2015-07-04"]
            # test_render_export_buttons (with the add button, as JuangoCMS's type_use header has it)
            m = match(r"<div id=\"w-slim-header-buttons\">(.*?)</div></div></div>"s, pv_html(r))
            @test m !== nothing && occursin("data-controller=\"w-dropdown\"", m.captures[1])
            @test Set(pv_dropdown_links(m.captures[1])) == Set([("$url?export=csv", "Download CSV"), ("$url?export=xlsx", "Download XLSX")])
            # test_csv_export
            ids = Dict(t => pv_eid(t) for t in ("Ameristralia Day", "Christmas", "Saint Patrick", "Someone Else's Event", "Steal underpants",
                                                "Tentative Unpublished Event"))
            r = get(c, url; data = Dict("export" => "csv", "ordering" => "title"))
            @test r.status == 200 && pv_disposition(r) == "attachment; filename=\"cmstests_eventpage.csv\""
            @test pv_csv_lines(r) == ["Pk,Title,Audience,Start date", "$(ids["Ameristralia Day"]),Ameristralia Day,public,2015-04-22",
                                      "$(ids["Christmas"]),Christmas,public,2014-12-25", "$(ids["Saint Patrick"]),Saint Patrick,private,2014-12-25",
                                      "$(ids["Someone Else's Event"]),Someone Else's Event,private,2015-07-04",
                                      "$(ids["Steal underpants"]),Steal underpants,private,2015-07-04",
                                      "$(ids["Tentative Unpublished Event"]),Tentative Unpublished Event,public,2015-07-04"]
            r = get(c, url; data = Dict("export" => "csv", "audience" => "private", "ordering" => "title"))
            @test pv_csv_lines(r) == ["Pk,Title,Audience,Start date", "$(ids["Saint Patrick"]),Saint Patrick,private,2014-12-25",
                                      "$(ids["Someone Else's Event"]),Someone Else's Event,private,2015-07-04",
                                      "$(ids["Steal underpants"]),Steal underpants,private,2015-07-04"]
            # test_xlsx_export
            r = get(c, url; data = Dict("export" => "xlsx", "audience" => "private", "ordering" => "title"))
            @test pv_disposition(r) == "attachment; filename=\"cmstests_eventpage.xlsx\""
            @test pv_xlsx(r) == [Any["Pk", "Title", "Audience", "Start date"],
                                 Any[ids["Saint Patrick"], "Saint Patrick", "private", Date(2014, 12, 25)],
                                 Any[ids["Someone Else's Event"], "Someone Else's Event", "private", Date(2015, 7, 4)],
                                 Any[ids["Steal underpants"], "Steal underpants", "private", Date(2015, 7, 4)]]
            # test_list_per_page
            home = page_at("/home/")
            for i in 1:20
                pv_event!(home, "Event $i", Date(2015, 1, i))
            end
            r = get(c, url)
            @test length(r.context["object_list"]) == 10
            @test occursin("Page 1 of 3</span> <span class=\"w-pagination__count\">26 event pages</span>", text(r))
        end
    end
end

# --- TestCustomListing (the "event_pages" PageListingViewSet) -------------------------------------------------------------

@testset "TestCustomListing" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        index = reverse_url("cmsadmin:event_pages:index")
        # test_get
        r = get(c, index)
        @test r.status == 200 && "cms/admin/pages/type_use.html" in r.templates
        h = text(r)
        @test occursin("Event pages", h) && occursin("Christmas", h) && occursin("Saint Patrick", h)
        @test !occursin("Welcome to the Wagtail test site!", h)
        @test [(b["url"], b["title"]) for b in r.context["breadcrumbs"]] == [("", "Event pages")]
        @test occursin("<use href=\"#icon-calendar\"></use></svg>", h) && occursin("w-breadcrumbs__icon", h)
        @test occursin("<th class=\"audience\">", h)
        # test_filter
        r = get(c, index; data = Dict("audience" => "private"))
        @test r.status == 200
        tb = match(r"<tbody>(.*)</tbody>"s, text(r)).captures[1]
        @test !occursin("Christmas", tb) && occursin("Saint Patrick", tb)
        bulk = [m.match for m in eachmatch(r"<[^>]*data-bulk-action-button[^>]*>", text(r))]
        @test !isempty(bulk) && all(b -> !occursin("next=", b), bulk)
        # test_filter_index_results
        results_url = reverse_url("cmsadmin:event_pages:index_results")
        r = get(c, results_url; data = Dict("audience" => "private"))
        @test r.status == 200 && "cms/admin/pages/index_results.html" in r.templates
        h = pv_html(r)
        tb = match(r"<tbody>(.*)</tbody>"s, h).captures[1]
        @test occursin("Saint Patrick", tb) && !occursin("Christmas", tb)
        @test [f["label"] for f in r.context["active_filters"]] == ["Audience: Private"]
        @test Set(pv_dropdown_links(something(pv_teleport(h), ""))) ==
              Set([("$results_url?audience=private&export=xlsx", "Download XLSX"), ("$results_url?audience=private&export=csv", "Download CSV")])
        # (its exports, and the sidebar item)
        r = get(c, index; data = Dict("export" => "csv", "audience" => "private", "ordering" => "title"))
        @test pv_csv_lines(r)[1] == "Pk,Title,Audience,Start date" && length(pv_csv_lines(r)) == 4
        item = JuangoCMS.PageListingMenuItem(PV_EVENT_PAGES)(cms_request(index))
        @test item === nothing             # (an anonymous request)
        req = cms_request(index); req.user = user
        item = JuangoCMS.PageListingMenuItem(PV_EVENT_PAGES)(req)
        @test item["label"] == "Event pages" && item["url"] == index && item["icon_name"] == "calendar"
    end
    for (filter_by_permission, superuser) in ((true, true), (true, false), (false, false))
        cms_block() do
            # test_search, test_search_filter_by_permission, test_search_disable_filter_by_permission
            c = Client(); user = cms_login(c)
            independence_day = add_child!(page_at("/home/"), CT.EventPage(; title = "Christmas Island Independence Day", slug = "independence-day",
                                          audience = "public", date_from = Date(2024, 12, 1), location = "Christmas Island", cost = "Free", live = true))
            if !superuser
                user.is_superuser = false; save!(user)
                Juango.add!(user.groups, get(objects(Juango.Group); name = "Event editors"))
                force_login!(c, reload_user(user))
            end
            override_settings(; WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS = filter_by_permission) do
                r = get(c, reverse_url("cmsadmin:event_pages:index"); data = Dict("q" => "Christmas"))
                @test r.status == 200 && "cms/admin/pages/type_use.html" in r.templates
                expected = superuser || !filter_by_permission ? Set([independence_day.pk, pv_eid("Christmas")]) : Set([pv_eid("Christmas")])
                @test Set(row["id"] for row in r.context["pages"]) == expected
            end
        end
    end
end

@testset "TestParentPageChooserView (event_pages)" begin
    cms_block() do
        c = Client(); cms_login(c)
        view_url = reverse_url("cmsadmin:event_pages:choose_parent")
        # test_get_page_parent_chooser
        r = get(c, view_url)
        @test r.status == 200 && "cms/admin/pages/choose_parent.html" in r.templates
        @test [(b["url"], b["title"], get(b, "sublabel", nothing)) for b in r.context["breadcrumbs"]] ==
              [(reverse_url("cmsadmin:event_pages:index"), "Event pages", nothing), ("", "Choose parent", "Event page")]
        # test_parent_chooser_redirect
        parent_page = first(order_by(objects(Page), "path"))
        r = post(c, view_url; data = Dict("parent_page" => string(parent_page.pk)))
        @test r.status == 302 &&
              Juango.getheader(r, "Location") == reverse_url("cmsadmin:add"; app = "cmstests", model = "eventpage", parent_page_id = parent_page.pk)
    end
end

# --- TestCustomViews --------------------------------------------------------------------------------------------------------

@testset "TestCustomViews" begin
    cms_block() do
        pv_with_viewsets() do
            c = Client(); user = cms_login(c)
            event_index_page = first(objects(CT.EventIndex))
            event_page = specific(first(order_by(objects(CT.EventPage), "pk")))
            alias = create_alias!(event_page; update_slug = "aliased-event")
            old_revision = save_revision!(event_page)
            new_revision = save_revision!(event_page)
            # (Wagtail's migrations' workflow: one group approval task for Moderators, which the superuser may act on)
            moderators = create(Juango.Group; name = "cmstest Moderators")
            task = create(GroupApprovalTask; name = "pv approval")
            Juango.add!(task.groups, moderators)
            workflow = create(Workflow; name = "pv workflow")
            create(WorkflowTask; workflow = workflow, task_id = task.id, sort_order = 0)
            workflow_state = start_workflow!(workflow, event_page, user)
            task_state = workflow_state.current_task_state
            u(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
            id, eid = event_page.id, event_index_page.id
            urls = [u("explore"; parent_page_id = eid), u("explore_results"; parent_page_id = eid),
                    u("add"; app = "cmstests", model = "eventpage", parent_page_id = eid), u("add_subpage"; parent_page_id = eid),
                    u("choose_parent"; app = "cmstests", model = "eventpage"),
                    u("collect_workflow_action_data"; page_id = id, action_name = "approve", task_state_id = task_state.id),
                    u("confirm_workflow_cancellation"; page_id = id), u("convert_alias"; page_id = alias.id), u("copy"; page_id = id),
                    u("delete"; page_id = id), u("edit"; page_id = id), u("history"; page_id = id), u("history_results"; page_id = id),
                    u("move"; page_id = id), u("move_confirm"; page_to_move_id = id, destination_id = eid),
                    u("preview_on_add"; app = "cmstests", model = "eventpage", parent_page_id = eid), u("preview_on_edit"; page_id = id),
                    u("revisions_compare"; page_id = id, revision_id_a = string(old_revision.id), revision_id_b = string(new_revision.id)),
                    u("revisions_revert"; page_id = id, revision_id = old_revision.id), u("revisions_unschedule"; page_id = id, revision_id = old_revision.id),
                    u("revisions_view"; page_id = id, revision_id = old_revision.id), u("set_privacy"; page_id = id),
                    u("type_use"; app = "cmstests", model = "eventpage"), u("type_use_results"; app = "cmstests", model = "eventpage"),
                    u("unpublish"; page_id = id), u("usage"; page_id = id), u("view_draft"; page_id = id),
                    u("workflow_action"; page_id = id, action_name = "approve", task_state_id = task_state.id),
                    u("workflow_history"; page_id = id), u("workflow_history_detail"; page_id = id, workflow_state_id = workflow_state.id),
                    u("workflow_preview"; page_id = id, task_id = task.id)]
            # test_specific_views
            for url in urls
                r = get(c, url)
                @test (url, r.status) == (url, 200)
                @test (url, pv_vsname(r)) == (url, "EventPageViewSet")
            end
            r = post(c, u("set_page_position"; page_to_move_id = id) * "?position=0")
            @test r.status == 200 && pv_vsname(r) == "EventPageViewSet"
            for url in (u("lock"; page_id = id), u("unlock"; page_id = id))
                r = post(c, url)
                @test (url, r.status, pv_vsname(r)) == (url, 302, "EventPageViewSet")
            end
            # test_base_page_views
            for url in (u("explore_root"), u("search"), u("search_results"))
                r = get(c, url)
                @test (url, r.status, pv_vsname(r)) == (url, 200, "CustomPageViewSet")
            end
            # (a viewset's own view replaces the editor's)
            vs = JuangoCMS.page_viewset_for_type(CT.EventPage)
            vs.views["usage"] = (req; page_id) -> HttpResponse("custom usage of $page_id")
            r = get(c, u("usage"; page_id = id))
            @test text(r) == "custom usage of $id" && pv_vsname(r) == "EventPageViewSet"
        end
    end
end
