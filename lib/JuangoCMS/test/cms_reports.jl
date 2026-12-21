# The reports (src/admin/reports.jl): ReportView and the locked pages, aging pages and page types usage reports, with
# Wagtail's tests ported: wagtail/admin/tests/test_reports_views.py's TestLockedPagesView, TestFilteredLockedPagesView,
# TestAgingPagesView, TestAgingPagesViewPermissions, TestFilteredAgingPagesView, PageTypesUsageReportViewTest,
# PageTypesUsageReportViewQuerysetTests, PageTypesReportFiltersTests and TestPageTypesUsageReportViewPermissions (each
# filtered one also on its results view, as Wagtail's *ResultsView subclasses), and the custom report of
# docs/extending/adding_reports.md. Differences, each noted where it is: Wagtail's test.json pages are found by URL path; the
# superuser's username is "test@email.com"; HTML is checked with regexes, not BeautifulSoup; a queryset's annotations are
# `PageTypeUsage` fields.
# julia --project=test lib/JuangoCMS/test/cms_reports.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

rpt_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"Wagtail's test_empty.json (the migrations' pages): the root, the home page under it, and the default site."
function rpt_empty_fixture!()
    root = Juango.add_root!(Page; title = "Root", slug = "root", live = true)
    home = add_child!(root, Page(; title = "Welcome to your new Wagtail site!", slug = "home", live = true))
    create(JuangoCMS.Site; hostname = "localhost", port = 80, root_page = home, is_default_site = true)
    JuangoCMS.clear_site_root_paths_cache!()
    (; root = get(objects(Page); id = root.id), home = get(objects(Page); id = home.id))
end
"A TestCase without fixtures: the migrations' pages."
rpt_block(f; kw...) = cms_block(; fixture = false, kw...) do
    f(rpt_empty_fixture!())
end
rpt_utc(y, m, d, h) = Juango.settings.USE_TZ === true ? Juango.make_aware(Juango.Dates.DateTime(y, m, d, h), Juango.UTC_TZ) : Juango.Dates.DateTime(y, m, d, h)
"A CSV time as Wagtail's tests expect it: with the offset when USE_TZ."
rpt_csv_time(s) = Juango.settings.USE_TZ === true ? s * "+00:00" : s
"BaseReportViewTestCase's get: the report, or its results view (`results_only`), with `params`."
rpt_get(c, name, params = Dict{String,Any}(); results_only = false) =
    get(c, rpt_url(results_only ? name * "_results" : name); data = Dict{String,Any}(string(k) => v for (k, v) in params))
rpt_post(c, name, params) = post(c, rpt_url(name) * "?" * join(["$k=$v" for (k, v) in params], "&"))
"The user, no longer a superuser, with the editor's access (and in a new group, given `perm` at the root)."
function rpt_demote!(user; perm = nothing, page = nothing)
    user.is_superuser = false
    save!(user)
    Juango.add!(user.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
    g = create(Juango.Group; name = "cmstest reports")
    Juango.add!(user.groups, g)
    perm === nothing || JuangoCMS.grant_page_permission!(g, something(page, first(order_by(objects(Page), "path"))), perm)
    g
end
"assertActiveFilter: the export buttons of the filtered URL (xlsx, then csv), and the active filter's pill."
function rpt_active_filter(html, path, name, value; results_only = false)
    filtered = path * "?" * name * "=" * string(value)
    links = [m.captures[1] for m in eachmatch(r"data-w-action-url-value=\"([^\"]*)\"", html)]
    ok = links == [filtered * "&amp;export=xlsx", filtered * "&amp;export=csv"]
    pill = match(r"<div class=\"w-active-filters\">.*?<span class=\"w-pill__content\">[^<]+</span> <a class=\"w-pill__remove\" href=\"[^\"]*\" data-w-swap-src-value=\"([^\"]*)\" data-w-swap-reflect-value=\"true\""s, html)
    ok && pill !== nothing && !occursin(name, pill.captures[1])
end
"The `<select name=...>`'s options: (value, text) pairs."
function rpt_options(html, name)
    m = match(Regex("<select name=\"$name\"[^>]*>(.*?)</select>", "s"), html)
    m === nothing && return nothing
    [(x.captures[1], x.captures[2]) for x in eachmatch(r"<option value=\"([^\"]*)\"[^>]*>([^<]*)</option>", m.captures[1])]
end
rpt_selected(html, name) = (m = match(Regex("<select name=\"$name\"[^>]*>.*?<option value=\"([^\"]*)\" selected", "s"), html); m === nothing ? nothing : m.captures[1])
rpt_csv(r) = split(String(copy(r.body)), "\n")

@testset "TestLockedPagesView" begin
    @testset "test_simple" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            r = rpt_get(c, "locked_pages")
            @test r.status == 200
            @test !("cms/admin/reports/base_page_report.html" in r.templates)
            @test "cms/admin/reports/base_report.html" in r.templates && "cms/admin/reports/locked_pages_results.html" in r.templates
            @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Locked pages")]
            # (initially there are no locked pages)
            @test occursin("No locked pages found.", text(r))
            # (the filter in the drilldown: no user locked anything, so "Anyone" only)
            html = text(r)
            @test occursin(r"<div id=\"filters-drilldown\" class=\"w-drilldown\"", html)
            @test occursin(r"<label class=\"w-field__label\" for=\"id_locked_by\"[^>]*>Locked by</label>", html)
            @test rpt_options(html, "locked_by") == [("", "Anyone")]
            @test !occursin("w-active-filters", html)
            @test occursin("<title>Locked pages - JuangoCMS</title>", html)
            for t in ("First locked page", "Second locked page")
                add_child!(s.root, Page(; title = t, locked = true, locked_by = user, locked_at = Juango.timezone_now()))
            end
            r = rpt_get(c, "locked_pages")
            @test r.status == 200 && "cms/admin/reports/locked_pages_results.html" in r.templates
            html = text(r)
            @test !occursin("No locked pages found.", html)
            @test occursin("First locked page", html) && occursin("Second locked page", html)
            # (the options are the users who locked pages)
            @test rpt_options(html, "locked_by") == [("", "Anyone"), (string(user.pk), string(user))]
            @test !occursin("w-active-filters", html)
            # (locked by the current user: shown in the indicator)
            @test !occursin("indicator--is-dimmed", html)
            @test occursin("title=\"This page is locked, by you, to further editing\"", html)
            # (and in the Reports menu)
            @test occursin("href=\"$(rpt_url("locked_pages"))\"", text(get(c, rpt_url("home"))))
        end
    end
    @testset "test_get_with_minimal_permissions" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            rpt_demote!(user; perm = "unlock")
            r = rpt_get(c, "locked_pages")
            @test r.status == 200
            @test "cms/admin/reports/base_report.html" in r.templates && "cms/admin/reports/locked_pages_results.html" in r.templates
            @test occursin("No locked pages found.", text(r))
        end
    end
    @testset "test_get_with_no_permissions" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            user.is_superuser = false; save!(user)
            Juango.add!(user.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
            @test assert_redirects(rpt_get(c, "locked_pages"), rpt_url("home"))
            @test !occursin("href=\"$(rpt_url("locked_pages"))\"", text(get(c, rpt_url("home"))))
        end
    end
    @testset "test_csv_export and test_xlsx_export" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            update!(filter(objects(Page); id = s.root.id); locked = true, locked_by_id = user.pk, locked_at = rpt_utc(2013, 2, 1, 12),
                    latest_revision_created_at = rpt_utc(2013, 1, 1, 12))
            # (a GET doesn't export: export_requires_post)
            r = rpt_get(c, "locked_pages", Dict("export" => "csv"))
            @test r.status == 200 && "cms/admin/reports/base_report.html" in r.templates
            r = rpt_post(c, "locked_pages", Dict("export" => "csv"))
            @test r.status == 200
            lines = rpt_csv(r)
            @test lines[1] == "Title,Updated,Status,Type,Locked at,Locked by\r"
            @test lines[2] == "Root,$(rpt_csv_time("2013-01-01 12:00:00")),live,Page,$(rpt_csv_time("2013-02-01 12:00:00")),test@email.com\r"
            @test occursin("attachment; filename=\"locked-pages-report-" * Juango.Dates.format(Juango.Dates.today(), "yyyy-mm-dd") * ".csv\"",
                           Juango.getheader(r, "Content-Disposition"))
            r = rpt_post(c, "locked_pages", Dict("export" => "xlsx"))
            @test r.status == 200
            cells = Juango.read_xlsx(Vector{UInt8}(r.body))
            @test cells[1] == ["Title", "Updated", "Status", "Type", "Locked at", "Locked by"]
            @test cells[2] == Any["Root", Juango.Dates.DateTime(2013, 1, 1, 12), "live", "Page", Juango.Dates.DateTime(2013, 2, 1, 12), "test@email.com"]   # (as openpyxl reads them: #601)
            @test Juango.excel_date(cells[2][2]) == Juango.Dates.DateTime(2013, 1, 1, 12)
            @test length(cells) == 2
            # (a POST that isn't an export: back to the listing)
            r = post(c, rpt_url("locked_pages") * "?live=true")
            @test r.status == 302 && Juango.getheader(r, "Location") == rpt_url("locked_pages") * "?live=true"
        end
    end
end

for results_only in (false, true)
    @testset "TestFilteredLockedPages$(results_only ? "Results" : "")View" begin
        cms_block() do
            c = Client(); user = cms_login(c)
            for u in ("/home/events/tentative-unpublished-event/", "/home/events/christmas/")
                update!(filter(objects(Page); url_path = u); locked = true, locked_by_id = user.pk, locked_at = Juango.timezone_now())
            end
            # test_filter_by_live
            r = rpt_get(c, "locked_pages", Dict("live" => "true"); results_only)
            @test r.status == 200
            html = text(r)
            @test !occursin("Tentative Unpublished Event", html) && occursin("My locked page", html) && occursin("Christmas", html)
            r = rpt_get(c, "locked_pages", Dict("live" => "false"); results_only)
            @test r.status == 200
            html = text(r)
            @test occursin("Tentative Unpublished Event", html) && !occursin("My locked page", html) && !occursin("Christmas", html)
            @test rpt_active_filter(html, rpt_url(results_only ? "locked_pages_results" : "locked_pages"), "live", "false"; results_only)
            if results_only
                # (the header buttons and the filters, teleported into the page's skeleton; no title, no breadcrumbs)
                @test occursin("<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#w-slim-header-buttons\" data-w-teleport-mode-value=\"innerHTML\">", html)
                @test occursin("<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#filters-drilldown\" data-w-teleport-mode-value=\"innerHTML\">", html)
                @test !occursin("<title>", html) && !haskey(r.context, "breadcrumbs")
            end
            # test_filter_by_user
            r = rpt_get(c, "locked_pages", Dict("locked_by" => user.pk); results_only)
            @test r.status == 200
            html = text(r)
            @test occursin("Tentative Unpublished Event", html) && occursin("Christmas", html) && !occursin("My locked page", html)
        end
    end
end

@testset "TestAgingPagesView" begin
    publish_home(s, user) = publish!(save_revision!(specific(s.home); user = user); user = user)
    @testset "test_simple" begin
        rpt_block() do s
            c = Client(); cms_login(c)
            r = rpt_get(c, "aging_pages")
            @test r.status == 200
            @test "cms/admin/reports/base_report.html" in r.templates && "cms/admin/reports/aging_pages_results.html" in r.templates
            @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Aging pages")]
            @test !occursin("w-active-filters", text(r))
            @test occursin("<title>Aging pages - JuangoCMS</title>", text(r))
        end
    end
    @testset "test_displays_only_published_pages" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            # (Wagtail's root and home pages have never been published: the migrations make them)
            update!(objects(Page); last_published_at = nothing)
            @test occursin("No pages found.", text(rpt_get(c, "aging_pages")))
            publish_home(s, user)
            html = text(rpt_get(c, "aging_pages"))
            @test occursin(s.home.title, html)
            @test occursin(Juango.get_username(user), html)       # (last published by)
            @test !occursin(">Root<", html)
            @test !occursin("No pages found.", html)
        end
    end
    @testset "test_permissions" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            publish_home(s, user)
            user.is_superuser = false; save!(user)
            Juango.add!(user.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
            @test rpt_get(c, "aging_pages").status == 302
        end
    end
    @testset "test_csv_export and test_xlsx_export" begin
        rpt_block() do s
            c = Client(); user = cms_login(c)
            update!(objects(Page); last_published_at = nothing)
            publish_home(s, user)
            update!(filter(objects(Page); id = s.home.id); last_published_at = rpt_utc(2013, 1, 1, 12))
            r = rpt_post(c, "aging_pages", Dict("export" => "csv"))
            @test r.status == 200
            lines = rpt_csv(r)
            @test lines[1] == "Title,Status,Last published at,Last published by,Type\r"
            # (live + draft: Wagtail's test saves the home page after publishing it, which leaves unpublished changes)
            @test lines[2] == "Welcome to your new Wagtail site!,live,$(rpt_csv_time("2013-01-01 12:00:00")),test@email.com,Page\r"
            r = rpt_post(c, "aging_pages", Dict("export" => "xlsx"))
            cells = Juango.read_xlsx(Vector{UInt8}(r.body))
            @test cells[1] == ["Title", "Status", "Last published at", "Last published by", "Type"]
            @test cells[2] == Any["Welcome to your new Wagtail site!", "live", Juango.Dates.DateTime(2013, 1, 1, 12), "test@email.com", "Page"]   # (as openpyxl reads it: #601)
            @test Juango.excel_date(cells[2][3]) == Juango.Dates.DateTime(2013, 1, 1, 12)
            @test length(cells) == 2
        end
    end
    @testset "test_xlsx_export_without_published_by" begin
        rpt_block() do s
            c = Client(); cms_login(c)
            update!(objects(Page); last_published_at = nothing)
            publish!(save_revision!(specific(s.home)))        # (no user)
            update!(filter(objects(Page); id = s.home.id); last_published_at = rpt_utc(2013, 1, 1, 12))
            r = rpt_post(c, "aging_pages", Dict("export" => "xlsx"))
            @test r.status == 200
            cells = Juango.read_xlsx(Vector{UInt8}(r.body))
            @test cells[1] == ["Title", "Status", "Last published at", "Last published by", "Type"]
            @test cells[2][[1, 2, 3, 5]] == Any["Welcome to your new Wagtail site!", "live", Juango.Dates.DateTime(2013, 1, 1, 12), "Page"]
            @test cells[2][4] in (nothing, "", missing)
            @test length(cells) == 2
        end
    end
    @testset "test_report_renders_when_page_publisher_deleted" begin
        rpt_block() do s
            c = Client(); cms_login(c)
            temp = cms_user("cmstest-other"; superuser = true)
            publish_home(s, temp)
            id = temp.pk
            delete!(temp)
            @test occursin("user $id (deleted)", text(rpt_get(c, "aging_pages")))
        end
    end
end

@testset "TestAgingPagesViewPermissions" begin
    rpt_block() do s
        c = Client(); user = cms_login(c)
        # test_simple
        @test rpt_get(c, "aging_pages").status == 200
        # test_get_with_no_permission (no GroupPagePermission)
        g = rpt_demote!(user)
        @test assert_redirects(rpt_get(c, "aging_pages"), rpt_url("home"))
        @test !occursin("href=\"$(rpt_url("aging_pages"))\"", text(get(c, rpt_url("home"))))
        # test_get_with_minimal_permissions
        JuangoCMS.grant_page_permission!(g, first(order_by(objects(Page), "path")), "add")
        @test rpt_get(c, "aging_pages").status == 200
        @test occursin("href=\"$(rpt_url("aging_pages"))\"", text(get(c, rpt_url("home"))))
        # (WAGTAIL_AGING_PAGES_ENABLED = false hides the menu item)
        override_settings(; WAGTAIL_AGING_PAGES_ENABLED = false) do
            @test !occursin("href=\"$(rpt_url("aging_pages"))\"", text(get(c, rpt_url("home"))))
        end
    end
end

for results_only in (false, true)
    @testset "TestFilteredAgingPages$(results_only ? "Results" : "")View" begin
        cms_block() do
            c = Client(); cms_login(c)
            home, aboutus = page_at("/home/"), page_at("/home/about-us/")
            # (Wagtail's test.json has them published on 2014-02-01; Juango's copy has no last_published_at)
            update!(filter(objects(Page); id__in = [home.id, aboutus.id]); last_published_at = rpt_utc(2014, 2, 1, 12))
            # test_filter_by_live
            r = rpt_get(c, "aging_pages", Dict("live" => "true"); results_only)
            @test r.status == 200 && occursin(home.title, text(r)) && occursin(aboutus.title, text(r))
            r = rpt_get(c, "aging_pages", Dict("live" => "false"); results_only)
            @test r.status == 200 && !occursin(">" * home.title * "<", text(r)) && !occursin(aboutus.title, text(r))
            # test_filter_by_content_type
            ct_pk = specific(aboutus).content_type_id
            r = rpt_get(c, "aging_pages", Dict("content_type" => ct_pk); results_only)
            @test r.status == 200
            html = text(r)
            @test occursin(aboutus.title, html) && !occursin(">" * home.title * "<", html)
            @test rpt_active_filter(html, rpt_url(results_only ? "aging_pages_results" : "aging_pages"), "content_type", ct_pk; results_only)
            @test rpt_selected(html, "content_type") == string(ct_pk)
            # test_filter_by_last_published_at
            update!(filter(objects(Page); id = home.id); last_published_at = Juango.timezone_now())
            r = rpt_get(c, "aging_pages", Dict("last_published_at" => "2015-01-01"); results_only)
            @test r.status == 200 && occursin(aboutus.title, text(r)) && !occursin(">" * home.title * "<", text(r))
        end
    end
end

"Wagtail's display_name: `app_label.model`."
rpt_display_name(ct) = "$(ct.app_label).$(ct.model)"

@testset "PageTypesUsageReportViewTest" begin
    cms_block() do
        c = Client(); cms_login(c)
        # test_simple
        r = rpt_get(c, "page_types_usage")
        @test r.status == 200
        @test "cms/admin/reports/base_report.html" in r.templates && "cms/admin/reports/page_types_usage_results.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Page types usage")]
        @test !occursin("w-active-filters", text(r))
        @test occursin("<title>Page types usage - JuangoCMS</title>", text(r))
        # test_displays_only_page_types
        html = text(r)
        @test occursin(rpt_display_name(get_for_model(CT.EventPage)), html)
        @test occursin(rpt_display_name(get_for_model(CT.SimplePage)), html)
        @test !occursin(rpt_display_name(get_for_model(CT.EventPageSpeaker)), html)
        # test_displays_wagtailcore_page_if_has_instances
        page_ct = get_for_model(Page)
        for p in collect(filter(objects(Page); depth__gt = 1, content_type_id = page_ct.id))
            first(filter(objects(Page); id = p.id)) === nothing || delete_page!(p)
        end
        @test !occursin(rpt_display_name(page_ct), text(rpt_get(c, "page_types_usage")))
        add_child!(first(order_by(objects(Page), "path")), Page(; title = "Page"))
        @test occursin(rpt_display_name(page_ct), text(rpt_get(c, "page_types_usage")))
        # (the Reports menu)
        @test occursin("href=\"$(rpt_url("page_types_usage"))\"", text(get(c, rpt_url("home"))))
    end
end

@testset "PageTypesUsageReportViewQuerysetTests" begin
    rpt_block() do s
        c = Client(); cms_login(c)
        root = s.root
        simple = [add_child!(root, CT.SimplePage(; title = "Simple page $x", content = "hello")) for x in ("A", "B", "C")]
        foreach(p -> publish!(save_revision!(p)), simple)
        add_child!(root, CT.EventPage(; title = "Event Page", audience = "public", location = "foo", cost = "bar", date_from = Juango.Dates.today()))
        rows() = rpt_get(c, "page_types_usage").context["object_list"]
        # test_queryset_ordering
        ids = [u.content_type.id for u in rows()]
        simple_ct, event_ct = get_for_model(CT.SimplePage), get_for_model(CT.EventPage)
        @test findfirst(==(simple_ct.id), ids) < findfirst(==(event_ct.id), ids)
        @test only(u for u in rows() if u.content_type.id == simple_ct.id).count == 3
        @test only(u for u in rows() if u.content_type.id == event_ct.id).count == 1
        # test_queryset_last_edited_page (each published again, the first last)
        for p in (simple[1], simple[2], simple[3], simple[1])
            sleep(0.002)
            publish!(save_revision!(specific(get(objects(Page); id = p.id))))
        end
        @test first(rows()).last_edited_page.id == simple[1].id
    end
end

for results_only in (false, true)
    @testset "PageTypesReportFilters$(results_only ? "Results" : "")Tests" begin
        @testset "test_locale_filtering" begin
            rpt_block(; LANGUAGE_CODE = "en", WAGTAIL_I18N_ENABLED = true, LANGUAGES = [("en", "English"), ("fr", "French")],
                      WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")]) do s
                c = Client(); cms_login(c)
                default_locale = get(objects(Locale); language_code = "en")
                fr = create(Locale; language_code = "fr")
                event = add_child!(s.root, CT.EventPage(; title = "Event Page", audience = "public", location = "foo", cost = "bar", date_from = Juango.Dates.today()))
                simple = add_child!(s.root, CT.SimplePage(; title = "Simple Page", content = "hello"))
                publish!(save_revision!(event)); publish!(save_revision!(simple))
                sleep(0.002)
                copy_for_translation(specific(get(objects(Page); id = event.id)), fr)
                copy_for_translation(specific(get(objects(Page); id = simple.id)), fr)
                sleep(0.002)
                simple = specific(get(objects(Page); id = simple.id))
                simple.title = "Updated Simple Page English title"
                publish!(save_revision!(simple))
                by_ct(r) = Dict(u.content_type.id => u for u in r.context["object_list"])
                ev_ct, si_ct = get_for_model(CT.EventPage).id, get_for_model(CT.SimplePage).id
                r = rpt_get(c, "page_types_usage"; results_only)
                d = by_ct(r)
                @test d[ev_ct].count == 2 && d[si_ct].count == 2
                @test d[ev_ct].last_edited_page.locale_id == fr.id            # (the French copy is the latest)
                @test d[si_ct].last_edited_page.locale_id == default_locale.id
                r = rpt_get(c, "page_types_usage", Dict("page_locale" => "fr"); results_only)
                d = by_ct(r)
                @test d[ev_ct].count == 1 && d[si_ct].count == 1
                @test d[ev_ct].last_edited_page.locale_id == fr.id && d[si_ct].last_edited_page.locale_id == fr.id
                @test rpt_selected(text(r), "page_locale") == "fr"
            end
        end
        @testset "test_site_filtering_with_single_site" begin
            rpt_block() do s
                c = Client(); cms_login(c)
                @test count(objects(JuangoCMS.Site)) == 1
                fs = rpt_get(c, "page_types_usage"; results_only).context["filters"]
                @test !any(f -> f.name === :site, fs.form.fields)
                @test !any(p -> p.first === :site, fs.filters)
                @test !JuangoCMS.page_types_sites_filter_enabled(fs)
            end
        end
        @testset "test_site_filtering_with_multiple_sites" begin
            rpt_block() do s
                c = Client(); cms_login(c)
                event = add_child!(s.root, CT.EventPage(; title = "Event Page", audience = "public", location = "foo", cost = "bar", date_from = Juango.Dates.today()))
                simple = add_child!(s.root, CT.SimplePage(; title = "Simple Page", content = "hello"))
                site = create(JuangoCMS.Site; hostname = "example.com", root_page = simple, is_default_site = false)
                @test count(objects(JuangoCMS.Site)) == 2
                by_ct(r) = Dict(u.content_type.id => u for u in r.context["object_list"])
                ev_ct, si_ct = get_for_model(CT.EventPage).id, get_for_model(CT.SimplePage).id
                d = by_ct(rpt_get(c, "page_types_usage"; results_only))
                @test d[ev_ct].count == 1 && d[si_ct].count == 1
                d = by_ct(rpt_get(c, "page_types_usage", Dict("site" => get(objects(Page); id = simple.id).path); results_only))
                @test d[si_ct].count == 1
                @test !haskey(d, ev_ct)
            end
        end
        @testset "test_get_locale_choices" begin
            override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("de", "German"), ("fr", "French")],
                              LANGUAGES = [("en", "English"), ("de", "German"), ("fr", "French")], LANGUAGE_CODE = "en") do
                @test sort(JuangoCMS.content_language_list()) == sort([("en", "English"), ("de", "German"), ("fr", "French")])
            end
        end
    end
end

@testset "TestPageTypesUsageReportViewPermissions" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        # test_simple
        @test rpt_get(c, "page_types_usage").status == 200
        # test_get_with_no_permission
        g = rpt_demote!(user)
        @test assert_redirects(rpt_get(c, "page_types_usage"), rpt_url("home"))
        # test_get_with_page_specific_permissions
        latest(T) = first(order_by(objects(T), Juango.Desc(Juango.F(:latest_revision_created_at); nulls_last = true), "title", "-id"))
        ev, si = latest(CT.EventPage), latest(CT.SimplePage)
        JuangoCMS.grant_page_permission!(g, ev, "change")
        r = rpt_get(c, "page_types_usage")
        @test r.status == 200
        html = text(r)
        # (a page the user can edit: its title links to its editor; one they can't: the title alone)
        @test occursin("<a href=\"$(rpt_url("edit"; page_id = ev.id))\">$(JuangoCMS.admin_display_title(ev))</a>", html)
        @test occursin("<p>$(JuangoCMS.admin_display_title(si))</p>", html)
        @test !occursin("<a href=\"$(rpt_url("edit"; page_id = si.id))\">", html)
        # test_get_with_minimal_permissions
        delete!(filter(objects(GroupPagePermission); group_id = g.id))
        JuangoCMS.grant_page_permission!(g, first(order_by(objects(Page), "path")), "add")
        @test rpt_get(c, "page_types_usage").status == 200
    end
end

# --- a report of one's own (docs/extending/adding_reports.md) ------------------------------------------------------------------

const RPT_UNPUBLISHED = PageReportView(; page_title = "Pages with unpublished changes", header_icon = "doc-empty-inverse",
    index_url_name = "cmsadmin:unpublished_changes_report", index_results_url_name = "cmsadmin:unpublished_changes_report_results",
    results_template_name = "tests/unpublished_changes_report_results.html",
    queryset = req -> order_by(filter(objects(Page); has_unpublished_changes = true), "path"),
    list_export = vcat(PAGE_REPORT_LIST_EXPORT, Any["last_published_at"]),
    export_headings = Dict("last_published_at" => "Last Published"),
    has_permission = u -> JuangoCMS.is_superuser(u))
const RPT_ADVERTS = ReportView(; page_title = "Adverts", queryset = req -> order_by(objects(CT.Advert), "id"),
    columns = Any["url", "Text" => a -> a.text], list_export = Any["url", "text"], export_filename = "adverts",
    custom_field_preprocess = Dict("url" => Dict{String,Any}("csv" => v -> uppercase(string(v)))))
rpt_report_urls() = vcat(report_urls(RPT_UNPUBLISHED, "reports/unpublished-changes/"; name = "unpublished_changes_report"),
                         report_urls(RPT_ADVERTS, "reports/adverts/"; name = "adverts_report"))

@testset "A report of one's own (adding_reports.md)" begin
    with_hook("register_admin_urls", rpt_report_urls) do
        urlconf = Any[Juango.path("admin/", cms_admin_urls()), cms_urls()...]
        cms_block(; ROOT_URLCONF = urlconf) do
            c = Client(); user = cms_login(c)
            JuangoCMS.save_revision!(spage("/home/about-us/"))
            r = rpt_get(c, "unpublished_changes_report")
            @test r.status == 200
            html = text(r)
            @test occursin("<title>Pages with unpublished changes - JuangoCMS</title>", html)
            @test occursin("<th>Last Published</th>", html) && occursin("About us", html)
            # (exported without a POST: export_requires_post is false by default)
            r = rpt_get(c, "unpublished_changes_report", Dict("export" => "csv"))
            @test r.status == 200 && startswith(String(copy(r.body)), "Title,Updated,Status,Type,Last Published\r\n")
            @test occursin("attachment; filename=\"spreadsheet-export.csv\"", Juango.getheader(r, "Content-Disposition"))
            # (the results view, and the permission check)
            @test rpt_get(c, "unpublished_changes_report"; results_only = true).status == 200
            user.is_superuser = false; save!(user)
            Juango.add!(user.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
            @test assert_redirects(rpt_get(c, "unpublished_changes_report"), rpt_url("home"))
            # (a ReportView of a model: its columns, and its export with a column's own preprocessing)
            r = rpt_get(c, "adverts_report")
            @test r.status == 200
            @test occursin(r"<th>Url</th><th>Text</th>", text(r))
            r = rpt_get(c, "adverts_report", Dict("export" => "csv"))
            ads = collect(order_by(objects(CT.Advert), "id"))
            @test rpt_csv(r)[1] == "Url,Text\r"
            @test rpt_csv(r)[2] == uppercase(string(ads[1].url)) * "," * Juango.csv_field(ads[1].text) * "\r"
            # (anonymous: the editor's login)
            @test get(Client(), rpt_url("adverts_report")).status == 302
        end
    end
end
