# JuangoCMS's pages, sites and revisions, with Wagtail's own tests ported (wagtail/tests/test_page_model.py,
# test_page_queryset.py, test_sites.py, test_management_commands.py) on Wagtail's test fixture (fixtures/test.json,
# converted: each page as one object of its own type).
# julia --project=test lib/JuangoCMS/test/cms_pages.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoCMS
using Dates

# --- Wagtail's test page types (wagtail/test/testapp/models.py) -----------------------------------------------

module CmsTests
using Juango, JuangoCMS
@model struct SimplePage <: Page
    content = TextField()
    Meta(app_label = "cmstests", table = "cmstests_simplepage", template = "tests/simple_page.html",
         page_description = "A simple page description")
end
@model struct EventPage <: Page
    date_from = DateField(null = true, verbose_name = "Start date")
    date_to = DateField(null = true, blank = true, verbose_name = "End date", help_text = "Not required if event is on a single day")
    time_from = TimeField(null = true, blank = true, verbose_name = "Start time")
    time_to = TimeField(null = true, blank = true, verbose_name = "End time")
    audience = CharField(max_length = 255, choices = [("public", "Public"), ("private", "Private")])
    location = CharField(max_length = 255)
    body = TextField(blank = true)
    cost = CharField(max_length = 255)
    signup_link = URLField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_eventpage", template = "tests/event_page.html")
end
@model struct SingleEventPage <: EventPage
    excerpt = TextField(max_length = 255, blank = true, null = true, help_text = "Short text to describe what is this action about")
    Meta(app_label = "cmstests", table = "cmstests_singleeventpage", template = "tests/event_page.html")
end
# (a URL scheme of its own: the page answers at <its url>pointless-suffix/)
function JuangoCMS.page_url_parts(p::SingleEventPage, req = nothing)
    parts = default_page_url_parts(p, req)
    parts === nothing || parts[3] === nothing ? parts : (parts[1], parts[2], parts[3] * "pointless-suffix/")
end
JuangoCMS.route(p::SingleEventPage, req, parts) = parts == ["pointless-suffix"] ? default_route(p, req, String[]) : default_route(p, req, parts)

@model struct EventIndex <: Page
    intro = TextField(blank = true, max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_eventindex", template = "tests/event_index.html",
         ajax_template = "tests/includes/event_listing.html", allowed_http_methods = ["GET", "OPTIONS"])
end
events_of(p::EventIndex) = of_type(live(child_of(objects(Page), p)), EventPage)
function JuangoCMS.get_context(p::EventIndex, req, args...; page = 1, kw...)
    ctx = default_context(p, req)
    ctx["events"] = Juango.get_page(Paginator(collect(events_of(p)), 4), page)
    ctx
end
function JuangoCMS.route(p::EventIndex, req, parts)
    if p.live && length(parts) == 1
        n = tryparse(Int, parts[1])
        n === nothing || return serve(p, req; page = n)
    end
    default_route(p, req, parts)
end

@model struct FormPage <: Page
    to_address = CharField(max_length = 255, blank = true)
    from_address = CharField(max_length = 255, blank = true)
    subject = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_formpage")
end
@model struct FormPageWithCustomSubmission <: FormPage
    Meta(app_label = "cmstests", table = "cmstests_formpagewithcustomsubmission")
end
@model struct PageWithOldStyleRouteMethod <: Page
    content = TextField()
    Meta(app_label = "cmstests", table = "cmstests_pagewitholdstyleroutemethod", template = "tests/simple_page.html")
end
JuangoCMS.route(p::PageWithOldStyleRouteMethod, req, parts) = serve(p, req)
@model struct PageWithExcludedCopyField <: Page
    content = TextField()
    special_field = CharField(blank = true, max_length = 255, default = "Very Special")
    Meta(app_label = "cmstests", table = "cmstests_pagewithexcludedcopyfield", exclude_fields_in_copy = [:special_field])
end
@model struct BusinessIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_businessindex", subpage_types = ["cmstests.BusinessChild", "cmstests.BusinessSubIndex"])
end
@model struct BusinessSubIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_businesssubindex", subpage_types = ["cmstests.BusinessChild", "cmstests.BusinessNowherePage"],
         parent_page_types = ["cmstests.BusinessIndex"])
end
@model struct BusinessChild <: Page
    Meta(app_label = "cmstests", table = "cmstests_businesschild", subpage_types = [], parent_page_types = ["cmstests.BusinessIndex", BusinessSubIndex])
end
@model struct BusinessNowherePage <: Page
    Meta(app_label = "cmstests", table = "cmstests_businessnowherepage", parent_page_types = [])
end
@model struct StandardIndex <: Page
    Meta(app_label = "cmstests", table = "cmstests_standardindex", parent_page_types = [Page])
end
@model struct StandardChild <: Page
    Meta(app_label = "cmstests", table = "cmstests_standardchild")
end
@model struct SingletonPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_singletonpage")
end
JuangoCMS.can_create_at(::Type{SingletonPage}, parent) = JuangoCMS.default_can_create_at(SingletonPage, parent) && !exists(objects(SingletonPage))
@model struct SingletonPageViaMaxCount <: Page
    Meta(app_label = "cmstests", table = "cmstests_singletonpageviamaxcount", max_count = 1)
end
@model struct SimpleParentPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_simpleparentpage", subpage_types = ["cmstests.SimpleChildPage"])
end
@model struct SimpleChildPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_simplechildpage", parent_page_types = ["cmstests.SimpleParentPage"], max_count_per_parent = 1)
end
@model struct MTIBasePage <: Page
    Meta(app_label = "cmstests", table = "cmstests_mtibasepage", is_creatable = false)
end
@model struct MTIChildPage <: MTIBasePage
    Meta(app_label = "cmstests", table = "cmstests_mtichildpage")
end
end # module CmsTests

const CT = CmsTests
const CMS_TYPES = [CT.SimplePage, CT.EventPage, CT.SingleEventPage, CT.EventIndex, CT.FormPage, CT.FormPageWithCustomSubmission,
                   CT.PageWithOldStyleRouteMethod, CT.PageWithExcludedCopyField, CT.BusinessIndex, CT.BusinessSubIndex,
                   CT.BusinessChild, CT.BusinessNowherePage, CT.StandardIndex, CT.StandardChild, CT.SingletonPage,
                   CT.SingletonPageViaMaxCount, CT.SimpleParentPage, CT.SimpleChildPage, CT.MTIBasePage, CT.MTIChildPage]
# --- the migrations: the cms tables, the root and home pages and the default site (Wagtail's 0002_initial_data) -----

@testset "cms migrations" begin
    old_apps = collect(Juango.settings.INSTALLED_APPS)
    override_settings(; INSTALLED_APPS = vcat(old_apps, ["cms"]), ROOT_URLCONF = Any[cms_urls()...]) do
        redirect_stdout(devnull) do
            call_command("migrate", "cms")
        end
        @test Juango.table_exists(Juango.backend(), "cms_page") && Juango.table_exists(Juango.backend(), "cms_revision")
        root, home = get(objects(Page); depth = 1), get(objects(Page); depth = 2)
        @test root.title == "Root" && root.url_path == "/" && root.numchild == 1 && specific_class(root) === Page
        @test home.slug == "home" && home.url_path == "/home/" && get_parent(home) == root
        site = get(objects(JuangoCMS.Site))
        @test site.hostname == "localhost" && site.port == 80 && site.is_default_site && site.root_page_id == home.id
        JuangoCMS.clear_site_root_paths_cache!()
        r = get(Client(), "/")
        @test r.status == 200 && occursin("<h1>Welcome to your new JuangoCMS site!</h1>", text(r)) && "cms/page.html" in r.templates
        @test home.url == "/" && home.full_url == "http://localhost/"
        p = add_child!(home, Page(; title = "About"))
        @test p.url == "/about/" && get(Client(), "/about/").status == 200
        redirect_stdout(devnull) do
            call_command("migrate", "cms", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cms_page") && !Juango.table_exists(Juango.backend(), "cms_site")
        JuangoCMS.clear_site_root_paths_cache!()
    end
end

redirect_stdout(devnull) do
    ms = Any[Revision, Page, JuangoCMS.Site, CMS_TYPES...]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

const CMS_URLCONF = Any[cms_urls()...]
const CMS_FIXTURE = read(joinpath(@__DIR__, "fixtures", "test.json"), String)
const CMS_TEMPLATES = joinpath(@__DIR__, "templates")

"A block of Wagtail's TestCase with `fixtures = [\"test.json\"]`: the cms app installed, the fixture loaded, emptied after."
function cms_block(f; fixture::Bool = true, settings_kw...)
    old_apps = collect(Juango.settings.INSTALLED_APPS)
    port_block() do
        override_settings(; INSTALLED_APPS = vcat(old_apps, ["cms"]), ROOT_URLCONF = CMS_URLCONF,
                          TEMPLATE_DIRS = vcat(collect(Juango.settings.TEMPLATE_DIRS), [CMS_TEMPLATES]), settings_kw...) do
            foreach(get_for_model, Any[Page, CMS_TYPES...])
            if fixture
                for o in Juango.deserialize(:json, CMS_FIXTURE; ignorenonexistent = true)
                    save!(o)
                end
            end
            JuangoCMS.clear_site_root_paths_cache!()
            f()
        end
    end
end

"Wagtail's get_dummy_request: a GET for `path` with the site's host (and its port, when it isn't 80)."
function cms_request(path = "/"; site = nothing, host = nothing, headers...)
    h = host !== nothing ? host : site === nothing ? "localhost" : site.port == 80 ? site.hostname : "$(site.hostname):$(site.port)"
    get(RequestFactory(; host = h, headers = Dict{String,String}(string(k) => string(v) for (k, v) in headers)), path)
end

page_at(url_path) = get(objects(Page); url_path = url_path)
default_site() = get(objects(JuangoCMS.Site); is_default_site = true)

# --- test_page_model.py ----------------------------------------------------------------------------------------

@testset "wagtail test_page_model: TestValidation" begin
    cms_block() do
        homepage = page_at("/home/")
        hello = add_child!(homepage, CT.SimplePage(; title = "Hello world", slug = "hello-world", content = "hello"))   # test_can_create
        @test get(objects(Page); id = hello.id).title == "Hello world"
        # test_title_is_required, test_title_is_required_for_draft_page
        @test_throws ValidationError add_child!(homepage, CT.SimplePage(; slug = "hello-world-2", content = "hello"))
        @test_throws ValidationError add_child!(homepage, CT.SimplePage(; title = "", slug = "hello-world-2", content = "hello"))
        @test_throws ValidationError add_child!(homepage, CT.SimplePage(; slug = "hello-world-2", content = "hello", live = false))
        @test_throws ValidationError add_child!(homepage, CT.SimplePage(; title = "", slug = "hello-world-2", content = "hello", live = false))
        # test_slug_is_autogenerated
        p = add_child!(page_at("/home/"), CT.SimplePage(; title = "Hello again", content = "hello"))
        @test get(objects(Page); id = p.id).slug == "hello-again"
        e = add_child!(page_at("/home/"), CT.SimplePage(; title = "Events", content = "hello"))
        @test get(objects(Page); id = e.id).slug == "events-2"
        # test_slug_must_be_unique_within_parent
        @test_throws ValidationError add_child!(page_at("/home/"), CT.SimplePage(; title = "Events", slug = "events", content = "hello"))
        # test_slug_can_duplicate_other_sections
        c = add_child!(page_at("/home/"), CT.SimplePage(; title = "Christmas", slug = "christmas", content = "hello"))
        @test exists(filter(objects(Page); id = c.id))
        # test_draft_title_is_autopopulated
        d = add_child!(page_at("/home/"), CT.SimplePage(; title = "Hello world 3", content = "hello"))
        @test get(objects(Page); id = d.id).draft_title == "Hello world 3"
        d2 = add_child!(page_at("/home/"), CT.SimplePage(; title = "Hello world 4", draft_title = "Hello world edited", content = "hello"))
        @test get(objects(Page); id = d2.id).draft_title == "Hello world edited"
    end
    # test_slug_generation_respects_unicode_setting_true / _false
    cms_block(; CMS_ALLOW_UNICODE_SLUGS = true) do
        p = add_child!(get_first_root_node(Page), Page(; title = "A mööse bit me önce"))
        @test p.slug == "a-mööse-bit-me-önce"
    end
    cms_block(; CMS_ALLOW_UNICODE_SLUGS = false) do
        p = add_child!(get_first_root_node(Page), Page(; title = "A mööse bit me önce"))
        @test p.slug == "a-moose-bit-me-once"
    end
end

@testset "wagtail test_page_model: TestSiteRouting" begin
    cms_block() do
        dsite = default_site()
        events_page, about_page = page_at("/home/events/"), page_at("/home/about-us/")
        events_site = create(JuangoCMS.Site; hostname = "events.example.com", root_page = events_page)
        alt_events_site = create(JuangoCMS.Site; hostname = "events.example.com", root_page = events_page, port = 8765)
        about_site = create(JuangoCMS.Site; hostname = "about.example.com", root_page = about_page)
        alt_default_site = create(JuangoCMS.Site; hostname = dsite.hostname, port = 8765, root_page = dsite.root_page)
        # test_route_for_request_value, test_route_for_request_cached
        req = cms_request(; site = events_site)
        r = route_for_request(req, req.path)
        @test r isa RouteResult && (r.page, r.args, r.kwargs) == (specific(events_site.root_page), Any[], Dict{Symbol,Any}())
        @test route_for_request(req, req.path) === r
        # test_route_for_request_suppresses_404, test_find_for_request
        @test route_for_request(cms_request("does-not-exist"; site = events_site), "does-not-exist") === nothing
        @test find_page_for_request(cms_request(; site = events_site), "/") == specific(events_site.root_page)
        @test find_page_for_request(cms_request("does-not-exist"; site = events_site), "does-not-exist") === nothing
        # test_valid_headers_route_to_specific_site, test_ports_in_request_headers_are_respected
        @test find_site(cms_request(; site = events_site)) == events_site
        @test find_site(cms_request(; site = alt_events_site)) == alt_events_site
        # test_unrecognised_host_header_routes_to_default_site
        @test find_site(cms_request(; host = "unknown.site.com")) == dsite
        # test_unrecognised_port_and_default_host_routes_to_default_site (Juango: the port is the Host header's)
        @test find_site(cms_request(; host = "localhost:8000")) == dsite
        @test find_site(cms_request(; host = "unknown.site.com:8000")) == dsite
        # test_unrecognised_port_on_known_hostname_routes_there_if_no_ambiguity
        @test find_site(cms_request(; host = "about.example.com:8000")) == about_site
        # test_unrecognised_port_on_known_hostname_routes_to_default_site_if_ambiguity
        @test find_site(cms_request(; host = "events.example.com:8000")) == dsite
        # test_site_with_disallowed_host
        @test find_site(cms_request(; host = "disallowed:80")) == dsite
        @test alt_default_site.port == 8765
    end
end

@testset "wagtail test_page_model: TestRouting" begin
    cms_block() do
        dsite = default_site()
        homepage, christmas = page_at("/home/"), page_at("/home/events/christmas/")
        # test_urls: one site, so page.url is the local path
        @test page_url_parts(homepage) == (dsite.id, "http://localhost", "/")
        @test homepage.full_url == "http://localhost/" && homepage.url == "/"
        @test relative_url(homepage, dsite) == "/" && page_site(homepage) == dsite
        @test page_url_parts(christmas) == (dsite.id, "http://localhost", "/events/christmas/")
        @test christmas.full_url == "http://localhost/events/christmas/" && christmas.url == "/events/christmas/"
        @test relative_url(christmas, dsite) == "/events/christmas/" && page_site(christmas) == dsite
        # test_page_with_no_url
        root = page_at("/")
        @test page_url_parts(root) === nothing && root.full_url === nothing && root.url === nothing
        @test relative_url(root, dsite) === nothing && page_site(root) === nothing
        # test_request_routing
        (found, args, kwargs) = (r = route(specific(homepage), cms_request("/events/christmas/"), ["events", "christmas"]); (r.page, r.args, r.kwargs))
        @test found == get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        # test_request_serving
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        resp = Juango.render_response!(serve(ev, cms_request(; site = dsite)))
        @test resp.status == 200 && resp.context["self"] == ev && occursin("<h2>Event</h2>", text(resp))
        # test_route_to_unknown_page_returns_404, test_route_to_unpublished_page_returns_404
        @test_throws Http404 route(specific(homepage), cms_request(), ["events", "quinquagesima"])
        @test_throws Http404 route(specific(homepage), cms_request(), ["events", "tentative-unpublished-event"])
        # test_urls_with_multiple_sites
        events_page = page_at("/home/events/")
        events_site = create(JuangoCMS.Site; hostname = "events.example.com", root_page = events_page)
        second = create(JuangoCMS.Site; hostname = "second-events.example.com", root_page = events_page)
        homepage, christmas = page_at("/home/"), page_at("/home/events/christmas/")
        @test page_url_parts(homepage) == (dsite.id, "http://localhost", "/")
        @test homepage.full_url == "http://localhost/" && homepage.url == "http://localhost/"
        @test relative_url(homepage, dsite) == "/" && relative_url(homepage, events_site) == "http://localhost/"
        @test page_site(homepage) == dsite
        @test page_url_parts(christmas) == (events_site.id, "http://events.example.com", "/christmas/")
        @test christmas.full_url == "http://events.example.com/christmas/" && christmas.url == "http://events.example.com/christmas/"
        @test relative_url(christmas, dsite) == "http://events.example.com/christmas/" && relative_url(christmas, events_site) == "/christmas/"
        @test page_site(christmas) == events_site
        @test page_url_parts(christmas, cms_request(; site = events_site)) == (events_site.id, "http://events.example.com", "/christmas/")
        @test page_url_parts(christmas, cms_request(; site = second)) == (second.id, "http://second-events.example.com", "/christmas/")
    end
    # test_urls_with_non_root_urlconf
    cms_block(; ROOT_URLCONF = Any[path("site/", Juango.include_urls(CMS_URLCONF))]) do
        dsite = default_site()
        homepage, christmas = page_at("/home/"), page_at("/home/events/christmas/")
        @test page_url_parts(homepage) == (dsite.id, "http://localhost", "/site/")
        @test homepage.full_url == "http://localhost/site/" && homepage.url == "/site/"
        @test christmas.url == "/site/events/christmas/" && christmas.full_url == "http://localhost/site/events/christmas/"
    end
    # test_urls_headless: no cms_urls(), so pages aren't routable (but still belong to a site)
    cms_block(; ROOT_URLCONF = Any[path("x/", req -> HttpResponse("x"))]) do
        homepage = page_at("/home/")
        @test page_url_parts(homepage) == (default_site().id, nothing, nothing)
        @test homepage.full_url === nothing && homepage.url === nothing
    end
    # (SingleEventPage's own URL scheme and routing)
    cms_block() do
        sp = get(objects(CT.SingleEventPage); url_path = "/home/events/saint-patrick/")
        @test sp.url == "/events/saint-patrick/pointless-suffix/"
        @test page_at("/home/events/saint-patrick/").url == "/events/saint-patrick/"      # (as a plain Page: the default)
        @test route(specific(page_at("/home/")), cms_request(), ["events", "saint-patrick", "pointless-suffix"]).page == sp
    end
end

@testset "wagtail test_page_model: TestServeView" begin
    cms_block() do
        c = Client()
        r = get(c, "/events/christmas/")                                   # test_serve
        christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        @test r.status == 200 && "tests/event_page.html" in r.templates && r.context["self"] == christmas
        @test occursin("<h1>Christmas</h1>", text(r)) && occursin("<h2>Event</h2>", text(r))
        @test get(c, "/events/quinquagesima/").status == 404                # test_serve_unknown_page_returns_404
        @test get(c, "/events/tentative-unpublished-event/").status == 404  # test_serve_unpublished_page_returns_404
        # test_serve_with_custom_context
        r = get(c, "/events/")
        @test r.status == 200 && occursin("<h1>Events</h1>", text(r)) && occursin("<a href=\"/events/christmas/\">Christmas</a>", text(r))
        # test_ajax_response
        r = get(c, "/events/"; headers = Dict("X-Requested-With" => "XMLHttpRequest"))
        @test r.status == 200 && !occursin("<h1>Events</h1>", text(r)) && occursin("<a href=\"/events/christmas/\">Christmas</a>", text(r))
        # (EventIndex: GET and OPTIONS only)
        @test Juango.post(c, "/events/", Dict{String,Any}()).status == 405
        r = Juango.options(c, "/events/")
        @test r.status == 200 && getheader(r, "Allow") == "GET, OPTIONS"
        # (a route that answers itself: EventIndex's page number, PageWithOldStyleRouteMethod)
        @test get(c, "/events/2/").status == 200
        @test occursin("<h2>Simple page</h2>", text(get(c, "/old-style-route/")))
        # test_before_serve_hook
        hook = (page, req, args, kw) -> get(req.headers, "user-agent", "") == "GoogleBot" ? HttpResponse("<h1>bad googlebot no cookie</h1>") : nothing
        push!(JuangoCMS.BEFORE_SERVE_PAGE, hook)
        try
            @test occursin("bad googlebot no cookie", text(get(c, "/events/"; headers = Dict("User-Agent" => "GoogleBot"))))
            @test !occursin("bad googlebot", text(get(c, "/events/")))
        finally
            filter!(h -> h !== hook, JuangoCMS.BEFORE_SERVE_PAGE)
        end
        # test_serve_with_multiple_sites
        create(JuangoCMS.Site; hostname = "events.example.com", root_page = page_at("/home/events/"))
        r = get(Client(), "/christmas/"; host = "events.example.com")
        @test r.status == 200 && r.context["self"] == christmas && occursin("<h1>Christmas</h1>", text(r))
        @test get(Client(), "/christmas/"; host = "localhost").status == 404
    end
end

@testset "wagtail test_page_model: TestMovePage, TestPrevNextSiblings" begin
    cms_block() do
        about = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        events = get(objects(CT.EventIndex); url_path = "/home/events/")
        move_page!(events, about, "last-child")
        events = get(objects(CT.EventIndex); id = events.id)
        @test events.url_path == "/home/about-us/events/" && events.depth == 4 && get_parent(events).id == about.id
        christmas = get(filter(get_children(events); slug = "christmas"))
        @test christmas.depth == 5 && christmas.url_path == "/home/about-us/events/christmas/"
    end
    cms_block() do
        christmas = page_at("/home/events/christmas/")
        @test exists(filter(next_siblings(christmas); url_path = "/home/events/final-event/"))
        @test first(next_siblings(christmas; inclusive = true)) == christmas
        final = page_at("/home/events/final-event/")
        @test exists(filter(prev_siblings(final); url_path = "/home/events/christmas/"))
        @test first(prev_siblings(final; inclusive = true)) == final
    end
end

@testset "wagtail test_page_model: TestSaveRevision, TestLiveRevision" begin
    cms_block() do
        # test_raises_error_if_non_specific_page_used
        @test_throws "must be called on the specific version of the page" save_revision!(page_at("/home/events/christmas/"))
        # test_validate_on_save_revision, test_validate_on_schedule_revision
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        ev.date_from = nothing
        @test_throws ValidationError save_revision!(ev)
        @test_throws ValidationError save_revision!(ev; approved_go_live_at = timezone_now() + Day(1))
    end
    cms_block() do
        # test_publish_method_will_set_live_revision
        page = get(objects(Page); id = 2)
        first_pub = page.first_published_at
        rev = save_revision!(page)
        before = timezone_now()
        publish!(rev)
        page = get(objects(Page); id = 2)
        @test page.live_revision_id == rev.id && page.last_published_at >= before && page.first_published_at == first_pub
        # test_unpublish_method_will_clean_live_revision
        unpublish!(page)
        page = get(objects(Page); id = 2)
        @test page.live_revision === nothing && page.first_published_at == first_pub && page.last_published_at >= before
        @test !page.live && page.has_unpublished_changes
    end
    cms_block() do
        # test_copy_method_with_keep_live_will_update_live_revision
        about = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        publish!(save_revision!(about))
        about = get(objects(CT.SimplePage); id = about.id)
        new = copy_page!(about; keep_live = true, update_attrs = Dict(:title => "New about us", :slug => "new-about-us"))
        @test new.live_revision_id !== nothing && new.live_revision_id != about.live_revision_id
        @test new.first_published_at !== nothing && new.first_published_at == new.last_published_at
        new = get(objects(CT.SimplePage); id = new.id)
        @test new.title == "New about us" && new.draft_title == "New about us"
        # test_copy_method_without_keep_live_will_not_update_live_revision
        new2 = copy_page!(about; keep_live = false, update_attrs = Dict(:title => "New about us 2", :slug => "new-about-us-2"))
        @test new2.live_revision === nothing && new2.first_published_at === nothing && new2.last_published_at === nothing
        new2 = get(objects(CT.SimplePage); id = new2.id)
        @test new2.title == "New about us 2" && new2.draft_title == "New about us 2" && !new2.live
    end
    cms_block() do
        # test_copy_method_copies_latest_revision
        about = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        about.content = "We are even better than before"
        save_revision!(about)
        about = get(objects(CT.SimplePage); id = about.id)
        @test latest_revision_as_object(about).content == "We are even better than before"
        @test about.content != "We are even better than before"               # (the live page unchanged)
        new = copy_page!(about; keep_live = false, update_attrs = Dict(:title => "New about us", :slug => "new-about-us"))
        @test latest_revision_as_object(new).content == "We are even better than before"
        new = get(objects(CT.SimplePage); id = new.id)
        @test new.title == "New about us" && new.draft_title == "New about us"
    end
    cms_block() do
        # test_publish_with_future_go_live_does_not_set_live_revision
        about = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        first_pub, last_pub = about.first_published_at, about.last_published_at
        about.go_live_at = timezone_now() + Day(365)
        publish!(save_revision!(about))
        about = get(objects(CT.SimplePage); id = about.id)
        @test !about.live && about.live_revision === nothing
        @test about.first_published_at == first_pub && about.last_published_at == last_pub
        @test status_string(about) == "scheduled" && approved_schedule(about)
    end
end

@testset "wagtail test_page_model: TestPageGetSpecific, TestCopyPage" begin
    cms_block() do
        page = page_at("/home/about-us/")
        sp = specific(page)                                                    # TestPageGetSpecific.test_default
        @test sp isa CT.SimplePage && sp.id == page.id && sp.title == page.title && !isempty(sp.content)
        @test specific(page) === sp && page.specific === sp && page.specific_class === CT.SimplePage
        @test specific(sp) === sp                                              # (already its own type)
        @test specific(page_at("/home/")) isa Page && specific_class(page_at("/")) === Page
    end
    cms_block() do
        about = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        new = copy_page!(about; update_attrs = Dict(:title => "New about us", :slug => "new-about-us"))   # test_copy_page_copies
        @test new isa CT.SimplePage && new.title == "New about us" && new.slug == "new-about-us"
        @test new.id != about.id && new.url_path == "/home/new-about-us/" && new.content == about.content
        # test_copy_page_copies_revisions
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        save_revision!(ev)
        newev = copy_page!(ev; update_attrs = Dict(:title => "New christmas event", :slug => "new-christmas-event"))
        @test count(page_revisions(newev)) == 2 && count(page_revisions(ev)) == 1
        latest = latest_revision_as_object(newev)
        @test latest.title == "New christmas event" && latest.slug == "new-christmas-event"
        latest = revision_object(first(page_revisions(newev)))
        @test latest.title == "New christmas event" && latest.slug == "new-christmas-event"
        @test first(page_revisions(newev)).content["pk"] == newev.id
        # test_copy_page_copies_child_objects_with_nonspecific_class
        newev2 = copy_page!(page_at("/home/events/christmas/"); update_attrs = Dict(:title => "New christmas event", :slug => "new-christmas-event-2"))
        @test newev2 isa CT.EventPage && newev2.location == "The North Pole"
    end
    cms_block() do
        # test_copy_page_copies_revisions_and_doesnt_change_created_at
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        rev = save_revision!(ev)
        rev.created_at = DateTime(2014, 1, 1); save!(rev)
        newev = copy_page!(ev; update_attrs = Dict(:title => "New christmas event", :slug => "new-christmas-event"))
        @test first(order_by(page_revisions(ev), "created_at")).created_at == first(order_by(page_revisions(newev), "created_at")).created_at
    end
    cms_block() do
        # test_copy_page_copies_revisions_and_doesnt_schedule
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        save_revision!(ev; approved_go_live_at = DateTime(2014, 9, 16, 9, 12))
        newev = copy_page!(ev; update_attrs = Dict(:title => "New christmas event", :slug => "new-christmas-event"))
        @test first(order_by(page_revisions(ev), "created_at")).approved_go_live_at == DateTime(2014, 9, 16, 9, 12)
        @test first(order_by(page_revisions(newev), "created_at")).approved_go_live_at === nothing
        # test_copy_page_doesnt_copy_revisions_if_told_not_to_do_so
        newev2 = copy_page!(ev; update_attrs = Dict(:title => "New christmas event", :slug => "new-christmas-event-2"), copy_revisions = false)
        @test count(page_revisions(newev2)) == 1 && count(page_revisions(ev)) == 1
    end
    cms_block() do
        # test_copy_page_copies_recursively, test_copy_page_copies_recursively_with_revisions
        events = get(objects(CT.EventIndex); url_path = "/home/events/")
        old_christmas = specific(first(filter(get_children(events); slug = "christmas")))
        save_revision!(old_christmas)
        new_events = copy_page!(events; recursive = true, update_attrs = Dict(:title => "New events index", :slug => "new-events-index"))
        new_christmas = first(filter(get_children(new_events); slug = "christmas"))
        @test new_christmas !== nothing && first(filter(get_children(events); slug = "christmas")) !== nothing
        @test new_christmas.url_path == "/home/new-events-index/christmas/"
        @test count(page_revisions(new_christmas)) == 2 && count(page_revisions(old_christmas)) == 1
        @test count(get_descendants(new_events)) == count(get_descendants(events))
        # test_copy_page_copies_recursively_but_doesnt_copy_revisions_if_told_not_to_do_so
        new_events2 = copy_page!(events; recursive = true, copy_revisions = false,
                                 update_attrs = Dict(:title => "New events index 2", :slug => "new-events-index-2"))
        @test count(page_revisions(first(filter(get_children(new_events2); slug = "christmas")))) == 1
        # test_copy_page_copies_recursively_to_the_same_tree
        @test_throws "You cannot copy a tree branch recursively into itself" copy_page!(events; recursive = true, to = events,
            update_attrs = Dict(:title => "New events index", :slug => "new-events-index-3"))
    end
    cms_block() do
        # test_copy_page_updates_user
        u = Juango.create_user("eventmoderator", "eventmoderator@example.com", "pw")
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        save_revision!(ev)
        newev = copy_page!(ev; update_attrs = Dict(:title => "New christmas event", :slug => "new-christmas-event"), user = u)
        @test newev.owner_id == u.id && first(page_revisions(newev)).user_id == u.id
        delete!(u)
    end
    cms_block() do
        # test_copy_multi_table_inheritance
        sp = get(objects(CT.SingleEventPage); url_path = "/home/events/saint-patrick/")
        new = copy_page!(sp; update_attrs = Dict(:slug => "new-saint-patrick"))
        @test new isa CT.SingleEventPage && new.excerpt == sp.excerpt && new.location == sp.location && new.id != sp.id
        @test exists(filter(objects(CT.EventPage); id = new.id)) && get(objects(CT.EventPage); id = new.id).location == sp.location
        # test_copy_page_with_additional_excluded_fields
        homepage = page_at("/home/")
        page = add_child!(homepage, CT.PageWithExcludedCopyField(; title = "Discovery", slug = "disco", content = "NCC-1031",
                                                                   special_field = "Context is for Kings"))
        save_revision!(page)
        newp = copy_page!(page; to = homepage, update_attrs = Dict(:slug => "disco-2"))
        excluded = get(objects(Revision); id = get(objects(Page); id = newp.id).latest_revision_id).content["special_field"]
        @test page.title == newp.title && page.id != newp.id && page.path != newp.path
        @test page.special_field != newp.special_field && newp.special_field == excluded == "Very Special"
        # test_copy_unsaved_page
        @test_throws ArgumentError copy_page!(CT.SimplePage(; slug = "testpurp", title = "testpurpose"))
    end
    cms_block() do
        # test_copy_published_emits_signal, test_copy_unpublished_not_emits_signal, test_copy_keep_live_false_not_emits_signal
        fired = Any[]
        h(sender; instance, kw...) = push!(fired, instance)
        connect!(page_published, h; dispatch_uid = "cms_test_copy")
        try
            christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
            c = copy_page!(christmas; update_attrs = Dict(:title => "New christmas", :slug => "new-christmas"))
            @test length(fired) == 1 && fired[1] == c
            empty!(fired)
            copy_page!(page_at("/home/"); keep_live = false, update_attrs = Dict(:slug => "new_slug"))
            @test isempty(fired)
            homepage = page_at("/home/"); homepage.live = false; save!(homepage)
            copy_page!(homepage; update_attrs = Dict(:slug => "new_slug2"))
            @test isempty(fired)
        finally
            Juango.disconnect!(page_published; dispatch_uid = "cms_test_copy")
        end
    end
end

@testset "wagtail test_page_model: TestSubpageTypeBusinessRules, TestIsCreatable" begin
    @test CT.SimplePage in allowed_subpage_models(CT.SimplePage) && CT.BusinessIndex in allowed_subpage_models(CT.SimplePage)
    @test !(CT.BusinessSubIndex in allowed_subpage_models(CT.SimplePage))
    @test !(CT.SimplePage in allowed_subpage_models(CT.BusinessChild)) && !(CT.BusinessIndex in allowed_subpage_models(CT.BusinessChild))
    @test !(CT.BusinessSubIndex in allowed_subpage_models(CT.BusinessChild))
    @test !(CT.SimplePage in allowed_subpage_models(CT.BusinessSubIndex)) && CT.BusinessChild in allowed_subpage_models(CT.BusinessSubIndex)
    # test_allowed_parent_page_models
    @test CT.SimplePage in allowed_parent_page_models(CT.SimplePage) && !(CT.BusinessChild in allowed_parent_page_models(CT.SimplePage))
    @test !(CT.SimplePage in allowed_parent_page_models(CT.BusinessNowherePage)) && !(CT.StandardIndex in allowed_parent_page_models(CT.BusinessNowherePage))
    @test !(CT.SimplePage in allowed_parent_page_models(CT.BusinessSubIndex)) && CT.BusinessIndex in allowed_parent_page_models(CT.BusinessSubIndex)
    # test_can_exist_under
    @test can_exist_under(CT.SimplePage, CT.SimplePage()) && can_exist_under(CT.StandardIndex, Page())
    @test !can_exist_under(CT.StandardIndex, CT.SimplePage())
    @test can_exist_under(CT.BusinessSubIndex, CT.BusinessIndex()) && can_exist_under(CT.BusinessChild, CT.BusinessIndex())
    @test can_exist_under(CT.BusinessChild, CT.BusinessSubIndex()) && !can_exist_under(CT.BusinessSubIndex, CT.SimplePage())
    @test !can_exist_under(CT.BusinessSubIndex, CT.BusinessSubIndex()) && !can_exist_under(CT.BusinessChild, CT.SimplePage())
    # test_can_move_to
    @test can_move_to(CT.SimplePage(), CT.SimplePage()) && can_move_to(CT.StandardIndex(), Page()) && !can_move_to(CT.StandardIndex(), CT.SimplePage())
    @test can_move_to(CT.BusinessSubIndex(), CT.BusinessIndex()) && can_move_to(CT.BusinessChild(), CT.BusinessIndex())
    @test can_move_to(CT.BusinessChild(), CT.BusinessSubIndex()) && !can_move_to(CT.BusinessChild(), CT.SimplePage())
    @test !can_move_to(CT.BusinessSubIndex(), CT.SimplePage())
    # TestIsCreatable
    @test is_creatable(CT.SimplePage) && CT.SimplePage in page_models()
    @test !is_creatable(CT.MTIBasePage) && CT.MTIBasePage in page_models()
    @test is_creatable(CT.MTIChildPage) && CT.MTIChildPage in page_models()        # (not inherited)
    @test !is_creatable(Page) && Page in page_models() && !is_page_model(Revision) && !is_page_model(Place)
    cms_block() do
        # test_can_create_at
        @test !can_create_at(Page, Page()) && can_create_at(CT.SimplePage, CT.SimplePage()) && can_create_at(CT.StandardIndex, Page())
        @test !can_create_at(CT.StandardIndex, CT.SimplePage()) && can_create_at(CT.BusinessSubIndex, CT.BusinessIndex())
        @test can_create_at(CT.BusinessChild, CT.BusinessIndex()) && can_create_at(CT.BusinessChild, CT.BusinessSubIndex())
        @test !can_create_at(CT.BusinessChild, CT.SimplePage()) && !can_create_at(CT.BusinessSubIndex, CT.SimplePage())
        # test_can_create_at_with_max_count_per_parent_limited_to_one
        root = page_at("/home/")
        p1 = add_child!(root, CT.SimpleParentPage(; title = "simple parent", slug = "simple-parent"))
        p2 = add_child!(page_at("/home/"), CT.SimpleParentPage(; title = "simple parent", slug = "simple-parent-2"))
        @test can_create_at(CT.SimpleChildPage, p1)
        add_child!(p1, CT.SimpleChildPage(; title = "simple child", slug = "simple-child"))
        @test !can_create_at(CT.SimpleChildPage, p1) && can_create_at(CT.SimpleChildPage, p2)
        # test_singleton_page_creation, and Meta(max_count)
        @test can_create_at(CT.SingletonPage, page_at("/home/"))
        add_child!(page_at("/home/"), CT.SingletonPage(; title = "singleton", slug = "singleton"))
        @test !can_create_at(CT.SingletonPage, page_at("/home/"))
        @test can_create_at(CT.SingletonPageViaMaxCount, page_at("/home/"))
        add_child!(page_at("/home/"), CT.SingletonPageViaMaxCount(; title = "singleton 2", slug = "singleton-2"))
        @test !can_create_at(CT.SingletonPageViaMaxCount, page_at("/home/"))
    end
end

@testset "wagtail test_page_model: TestIssue735, TestIssue756, TestIssue1216, TestPageWithContentJSON, TestUnpublish" begin
    cms_block() do
        # TestIssue735: child urls updated on parent publish
        event_index = specific(page_at("/home/events/"))
        christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        event_index.slug = "old-events"
        publish!(save_revision!(event_index))
        @test get(objects(CT.EventPage); id = christmas.id).url_path == "/home/old-events/christmas/"
        # TestIssue756
        rev = save_revision!(get(objects(Page); id = 1))
        @test get(objects(Page); id = 1).latest_revision_created_at !== nothing
        publish!(rev)
        @test get(objects(Page); id = 1).latest_revision_created_at !== nothing
    end
    cms_block() do
        # TestIssue1216: url paths longer than 255 characters
        event_index = specific(page_at("/home/events/"))
        christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        cslug = "christmas-$("0123456789"^20)-christmas"
        christmas.slug = cslug
        publish!(save_revision!(christmas))
        eslug = "events-$("0123456789"^20)-events"
        event_index = specific(page_at("/home/events/"))
        event_index.slug = eslug
        publish!(save_revision!(event_index))
        @test get(objects(CT.EventPage); id = christmas.id).url_path == "/home/$eslug/$cslug/"
    end
    cms_block() do
        # TestPageWithContentJSON
        original = get(objects(CT.SimplePage); url_path = "/home/about-us/")
        content = page_content(original)
        merge!(content, Dict{String,Any}("title" => "About them", "draft_title" => "About them", "slug" => "about-them",
            "url_path" => "/home/some-section/about-them/", "pk" => original.id + 999, "numchild" => original.numchild + 999,
            "depth" => original.depth + 999, "path" => original.path * "ABCDEF", "content" => "<p>They are not as good</p>",
            "first_published_at" => "2000-01-01T00:00:00", "last_published_at" => "2000-01-01T00:00:00", "live" => !original.live,
            "locked" => true, "locked_at" => "2000-01-01T00:00:00", "has_unpublished_changes" => !original.has_unpublished_changes,
            "content_type" => get_for_model(CT.EventPage).id, "show_in_menus" => !original.show_in_menus))
        updated = with_content_json(original, content)
        for a in (:title, :slug, :content, :url_path, :show_in_menus)
            @test getproperty(original, a) != getproperty(updated, a)
        end
        for a in (:pk, :path, :depth, :numchild, :content_type_id, :draft_title, :live, :has_unpublished_changes, :owner_id,
                  :locked, :locked_by_id, :locked_at, :latest_revision_created_at, :first_published_at)
            @test getproperty(original, a) == getproperty(updated, a)
        end
        @test updated.url_path == "/home/about-them/"
    end
    cms_block() do
        # TestUnpublish.test_unpublish_doesnt_call_full_clean_before_save
        root = get(objects(Page); id = 1)
        home = add_child!(root, CT.SimplePage(; title = "Homepage", slug = "home2", content = "hello"))
        save_page!(home; clean = false)
        unpublish!(home)
        @test !get(objects(Page); id = home.id).live
        # (and a page invalid as it is can still be unpublished)
        ev = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        update!(filter(objects(CT.EventPage); id = ev.id); location = "")
        unpublish!(get(objects(CT.EventPage); id = ev.id))
        @test !get(objects(Page); id = ev.id).live
    end
end

# --- test_page_queryset.py ---------------------------------------------------------------------------------------

@testset "wagtail test_page_queryset: TestPageQuerySet" begin
    cms_block() do
        P = objects(Page)
        ids(qs) = Set(p.id for p in qs)
        homepage, events_index = page_at("/home/"), page_at("/home/events/")
        root = get(objects(Page); id = 1)
        @test all(p -> p.live, live(P)) && exists(filter(live(P); id = homepage.id))                     # test_live
        @test all(p -> !p.live, not_live(P)) && page_at("/home/events/someone-elses-event/").id in ids(not_live(P))
        @test all(p -> p.show_in_menus, in_menu(P)) && events_index.id in ids(in_menu(P))                # test_in_menu
        @test all(p -> !p.show_in_menus, not_in_menu(P)) && 1 in ids(not_in_menu(P))
        @test count(filter(P, page_q(homepage))) == 1 && first(filter(P, page_q(homepage))) == homepage   # test_page
        @test count(not_page(P, homepage)) == count(P) - 1 && !(homepage.id in ids(not_page(P, homepage)))
        # test_descendant_of (and inclusive, not_)
        @test all(p -> exists(filter(get_ancestors(p); id = events_index.id)), descendant_of(P, events_index))
        @test events_index.id in ids(descendant_of(P, events_index; inclusive = true)) && !(events_index.id in ids(descendant_of(P, events_index)))
        @test all(p -> !exists(filter(get_ancestors(p); id = events_index.id)), not_descendant_of(P, events_index))
        @test events_index.id in ids(not_descendant_of(P, events_index)) && !(events_index.id in ids(not_descendant_of(P, events_index; inclusive = true)))
        @test all(p -> get_parent(p) == homepage, child_of(P, homepage))                                 # test_child_of
        @test all(p -> get_parent(p) != events_index, not_child_of(P, events_index))
        # test_ancestor_of (inclusive), not_ancestor_of
        @test collect(ancestor_of(P, events_index)) == [root, homepage]
        @test collect(ancestor_of(P, events_index; inclusive = true)) == [root, homepage, events_index]
        na = ids(not_ancestor_of(P, events_index))
        @test !(1 in na) && !(homepage.id in na) && events_index.id in na
        @test !(events_index.id in ids(not_ancestor_of(P, events_index; inclusive = true)))
        @test collect(parent_of(P, events_index)) == [homepage]                                          # test_parent_of
        @test !(homepage.id in ids(not_parent_of(P, events_index))) && events_index.id in ids(not_parent_of(P, events_index))
        # sibling_of (inclusive by default), not_sibling_of
        event = page_at("/home/events/christmas/")
        @test all(p -> get_parent(p) == events_index, sibling_of(P, event)) && event.id in ids(sibling_of(P, event))
        @test !(event.id in ids(sibling_of(P, event; inclusive = false))) && event.id in ids(sibling_of(P, event; inclusive = true))
        ns = not_sibling_of(P, event)
        @test all(p -> get_parent(p) != events_index, ns) && !(event.id in ids(ns)) && events_index.id in ids(ns)
        @test event.id in ids(not_sibling_of(P, event; inclusive = false))
        # test_type, test_type_with_multiple_models, test_not_type
        t = of_type(P, CT.EventPage)
        @test all(p -> is_subpage_model(specific_class(p), CT.EventPage), t)
        @test page_at("/home/events/someone-elses-event/").id in ids(t) && page_at("/home/events/saint-patrick/").id in ids(t)
        @test page_at("/home/about-us/").id in ids(of_type(P, CT.EventPage, CT.SimplePage))
        nt = not_of_type(P, CT.EventPage)
        @test page_at("/home/about-us/").id in ids(nt) && homepage.id in ids(nt) && !(event.id in ids(nt))
        @test !(page_at("/home/about-us/").id in ids(not_of_type(P, CT.EventPage, CT.SimplePage)))
        # test_exact_type, not_exact_type
        et = exact_type(P, CT.EventPage)
        @test all(p -> specific_class(p) === CT.EventPage, et) && !(page_at("/home/events/saint-patrick/").id in ids(et))
        et2 = exact_type(P, CT.EventPage, Page)
        @test homepage.id in ids(et2) && !(page_at("/home/about-us/").id in ids(et2))
        @test homepage.id in ids(not_exact_type(P, CT.EventPage)) && page_at("/home/events/saint-patrick/").id in ids(not_exact_type(P, CT.EventPage))
        @test page_at("/home/about-us/").id in ids(not_exact_type(P, CT.EventPage, Page)) && !(homepage.id in ids(not_exact_type(P, CT.EventPage, Page)))
        # test_merge_queries
        q = Q(); q |= type_q(CT.EventPage)
        @test exists(filter(P, q))
        # (on a page type's queryset too)
        @test Set(p.id for p in live(child_of(objects(CT.EventPage), events_index))) == ids(of_type(live(child_of(P, events_index)), CT.EventPage))
        # test_delete_queryset
        delete!(objects(Page))
        @test count(objects(Page)) == 0
    end
    cms_block() do
        # TestPageQueryInSite
        s2page = add_child!(get_first_root_node(Page), CT.SimplePage(; title = "Site 2 page", slug = "site_2_page", content = "Hello"))
        s2sub = add_child!(s2page, CT.SimplePage(; title = "Site 2 subpage", slug = "site_2_subpage", content = "Hello again"))
        s2 = create(JuangoCMS.Site; hostname = "example.com", port = 8080, root_page = get(objects(Page); id = s2page.id), is_default_site = false)
        inside = Set(p.id for p in in_site(objects(CT.SimplePage), s2))
        @test s2page.id in inside && s2sub.id in inside && !(page_at("/home/about-us/").id in inside)
    end
end

@testset "wagtail test_page_queryset: TestSpecificQuery, TestFirstCommonAncestor" begin
    cms_block() do
        pages = specific(filter(objects(Page), Q(url_path__in = ["/home/", "/home/events/", "/home/events/christmas/", "/home/events/saint-patrick/", "/home/about-us/"])))
        @test [typeof(p) for p in pages] == [Page, CT.EventIndex, CT.EventPage, CT.SingleEventPage, CT.SimplePage]    # (path order kept)
        @test pages[3].location == "The North Pole" && pages[4].excerpt == "A little tiny excerpt for Saint Patrick."
        @test isempty(specific(none(objects(Page))))
        # TestFirstCommonAncestor
        home = page_at("/home/")
        @test first_common_ancestor(filter(objects(Page), Q(url_path__in = ["/home/events/christmas/", "/home/events/saint-patrick/"]))) == page_at("/home/events/")
        @test first_common_ancestor(filter(objects(Page), Q(url_path__in = ["/home/events/christmas/", "/home/about-us/"]))) == home
        @test first_common_ancestor(filter(objects(Page), Q(url_path__in = ["/home/events/", "/home/events/christmas/"]))) == home
        @test first_common_ancestor(filter(objects(Page), Q(url_path__in = ["/home/events/", "/home/events/christmas/"])); include_self = true) == page_at("/home/events/")
        @test first_common_ancestor(filter(objects(Page), Q(url_path = "/home/events/")); include_self = true) == page_at("/home/events/")
        @test first_common_ancestor(filter(objects(Page), Q(url_path__in = ["/home/", "/does-not-exist/"]))) == get(objects(Page); id = 1)
        @test first_common_ancestor(none(objects(Page))) == get(objects(Page); id = 1)
        @test_throws Juango.DoesNotExist first_common_ancestor(none(objects(Page)); strict = true)
    end
end

# --- test_sites.py ------------------------------------------------------------------------------------------------

@testset "wagtail test_sites" begin
    S = JuangoCMS.Site
    cms_block() do
        # TestSiteNaturalKey
        @test Juango.natural_key(S(; hostname = "example.com", port = 8080)) == ("example.com", 8080)
        site = create(S; hostname = "example.com", port = 8080, root_page = get(objects(Page); id = 2))
        @test Juango.get_by_natural_key(S, "example.com", 8080) == site
        # TestSiteUrl
        @test S(; hostname = "example.com", port = 80).root_url == "http://example.com"
        @test S(; hostname = "example.com", port = 443).root_url == "https://example.com"
        @test S(; hostname = "example.com", port = 8000).root_url == "http://example.com:8000"
        # TestSiteNameDisplay
        @test string(S(; hostname = "example.com", port = 80, site_name = "example dot com")) == "example dot com"
        @test string(S(; hostname = "example.com", port = 80, site_name = "example dot com", is_default_site = true)) == "example dot com [default]"
        @test string(S(; hostname = "example.com", port = 80)) == "example.com"
        @test string(S(; hostname = "example.com", port = 80, is_default_site = true)) == "example.com [default]"
        @test string(S(; hostname = "example.com", port = 8080)) == "example.com:8080"
        @test string(S(; hostname = "example.com", port = 8080, is_default_site = true)) == "example.com:8080 [default]"
    end
    cms_block() do
        # TestSiteOrdering: by hostname, case-insensitively
        root = get(objects(Page); id = 2)
        delete!(objects(S))
        s1 = create(S; hostname = "charly.com", site_name = "X-ray", root_page = root)
        s2 = create(S; hostname = "Bravo.com", site_name = "Yankee", root_page = root)
        s3 = create(S; hostname = "alfa.com", site_name = "Zulu", root_page = root)
        @test collect(values_list(objects(S), :id; flat = true)) == [s3.id, s2.id, s1.id]
    end
    cms_block() do
        # TestFindSiteForRequest
        dsite = get(objects(S))
        site = create(S; hostname = "example.com", port = 80, root_page = get(objects(Page); id = 2))
        @test find_site(cms_request(; site = site)) == site
        @test find_site(cms_request(; host = "example.com")) == site
        @test find_site(cms_request(; host = "unknown.com")) == dsite
        override_settings(USE_X_FORWARDED_HOST = true) do
            @test find_site(cms_request(; host = "other.com", var"X-Forwarded-Host" = "example.com")) == site
        end
        @test find_site(cms_request(; host = "127.0.0.1")) == dsite
        @test find_site(cms_request(; host = "[::1]")) == dsite
        @test find_site(cms_request(; host = "[::1]:8000")) == dsite
    end
    cms_block() do
        # TestDefaultSite
        default = get(objects(S); is_default_site = true)
        default.is_default_site = false
        save!(default)
        create(S; hostname = "test.com", is_default_site = true, root_page = get(objects(Page); id = 2))   # test_change_default_site
        @test exists(filter(objects(S); is_default_site = true))
        # test_there_can_only_be_one
        errs = full_clean(S(; hostname = "test2.com", is_default_site = true, root_page = get(objects(Page); id = 2)))
        @test haskey(errs, :is_default_site) && occursin("is already configured as the default site", only(errs[:is_default_site]))
        # test_oops_there_is_more_than_one
        update!(filter(objects(S); hostname = "localhost"); is_default_site = true)
        @test_throws Juango.MultipleObjectsReturned full_clean(S(; hostname = "test3.com", is_default_site = true, root_page = get(objects(Page); id = 2)))
    end
    cms_block() do
        # TestGetSiteRootPaths: sites sharing a root page, the default first, then by hostname
        default = get(objects(S))
        abc = create(S; hostname = "abc.com", root_page = default.root_page)
        def = create(S; hostname = "def.com", root_page = default.root_page)
        default.hostname = "xyz.com"; save!(default)
        r = JuangoCMS.site_root_paths()
        @test [x[1] for x in r] == [default.id, abc.id, def.id]
    end
end

# --- test_management_commands.py: TestPublishScheduledCommand (on pages) ----------------------------------------

@testset "wagtail test_management_commands: TestPublishScheduledCommand" begin
    cms_block() do
        published, unpublished = Any[], Any[]
        hp(sender; instance, kw...) = push!(published, instance)
        hu(sender; instance, kw...) = push!(unpublished, instance)
        connect!(page_published, hp; dispatch_uid = "cms_test_ps_pub")
        connect!(page_unpublished, hu; dispatch_uid = "cms_test_ps_unpub")
        try
            run_ps() = call_command("publish_scheduled"; stdout = IOBuffer())
            # test_go_live_will_be_published
            p = get(objects(CT.SimplePage); url_path = "/home/about-us/")
            unpublish!(p)
            p = get(objects(CT.SimplePage); id = p.id)
            go = timezone_now() - Day(1)
            p.go_live_at = go
            save_revision!(p; approved_go_live_at = go)
            @test !get(objects(Page); id = p.id).live && exists(filter(page_revisions(p); approved_go_live_at__isnull = false))
            empty!(published)
            run_ps()
            p = get(objects(CT.SimplePage); id = p.id)
            @test p.live && p.first_published_at !== nothing && !p.has_unpublished_changes
            @test !exists(filter(page_revisions(p); approved_go_live_at__isnull = false))
            @test length(published) == 1 && published[1].id == p.id
            # test_go_live_when_newer_revision_exists
            q = get(objects(CT.SimplePage); url_path = "/home/secret-plans/")
            unpublish!(q)
            q = get(objects(CT.SimplePage); id = q.id)
            q.go_live_at = go
            q.content = "Hello world!"
            save_revision!(q; approved_go_live_at = go)
            q.content = "Goodbye world!"
            save_revision!(q)
            run_ps()
            q = get(objects(CT.SimplePage); id = q.id)
            @test q.live && q.has_unpublished_changes && q.content == "Hello world!"
            # test_future_go_live_will_not_be_published
            r = get(objects(CT.SimplePage); url_path = "/home/secret-login-plans/")
            unpublish!(r)
            r = get(objects(CT.SimplePage); id = r.id)
            r.go_live_at = timezone_now() + Day(1)
            save_revision!(r; approved_go_live_at = timezone_now() - Day(1))
            run_ps()
            @test !get(objects(Page); id = r.id).live && exists(filter(page_revisions(r); approved_go_live_at__isnull = false))
            # test_expired_will_be_unpublished
            e = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
            e.expire_at = timezone_now() - Day(1)
            publish!(save_revision!(e))
            @test get(objects(Page); id = e.id).live
            empty!(unpublished)
            run_ps()
            e = get(objects(Page); id = e.id)
            @test !e.live && e.has_unpublished_changes && e.expired && status_string(e) == "expired"
            @test length(unpublished) == 1 && unpublished[1].id == e.id
            # test_future_expired_will_not_be_unpublished
            f = get(objects(CT.EventPage); url_path = "/home/events/final-event/")
            f.expire_at = timezone_now() + Day(1)
            publish!(save_revision!(f))
            run_ps()
            f = get(objects(Page); id = f.id)
            @test f.live && !f.expired
            # (a scheduled revision whose own expiry has passed is dropped, not published)
            g = get(objects(CT.SimplePage); url_path = "/home/secret-event-editor-plans/")
            unpublish!(g)
            g = get(objects(CT.SimplePage); id = g.id)
            g.go_live_at = timezone_now() - Day(2); g.expire_at = timezone_now() - Day(1)
            save_revision!(g; approved_go_live_at = timezone_now() - Day(2))
            run_ps()
            @test !get(objects(Page); id = g.id).live && !exists(filter(page_revisions(g); approved_go_live_at__isnull = false))
            # (--dryrun reports and changes nothing)
            h = get(objects(CT.EventPage); url_path = "/home/events/final-event/")
            update!(filter(objects(Page); id = h.id); expire_at = timezone_now() - Day(1))
            out = IOBuffer()
            call_command("publish_scheduled", "--dryrun"; stdout = out)
            txt = String(take!(out))
            @test occursin("Will do a dry run.", txt) && occursin("final-event", txt) && get(objects(Page); id = h.id).live
        finally
            disconnect!(page_published; dispatch_uid = "cms_test_ps_pub")
            disconnect!(page_unpublished; dispatch_uid = "cms_test_ps_unpub")
        end
    end
end
