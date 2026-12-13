# What the redirects' test files share (cms_redirects.jl, cms_redirects_admin.jl): the "cmsredirects" app's table
# (after testing its migration), Wagtail's routable test page, and the helpers (all named rd_: test files share one
# process). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- test page types ----------------------------------------------------------------------------------------------

module RdTests
using Juango, JuangoCMS
"Wagtail's RoutablePageTest, as far as redirects use it: its routes (cmsroutablepage), and its route paths."
@model struct RdRoutablePage <: Page
    Meta(app_label = "cmstests", table = "cmstests_rdroutablepage")
end
rd_route_view(page, req, args...; kwargs...) = HttpResponse("ROUTE")
JuangoCMS.routable_routes(::Type{RdRoutablePage}) =
    Any[re_path(raw"^archive/year/1984/$", rd_route_view; name = "archive_for_1984"),
        re_path(raw"^archive/year/(\d+)/$", rd_route_view; name = "archive_by_year"),
        re_path(raw"^render-method-test/$", rd_route_view; name = "render_method_test"),
        re_path(raw"^render-method-test-custom-template/$", rd_route_view; name = "render_method_test_custom_template"),
        re_path(raw"^override-name-test/$", rd_route_view; name = "name_overridden")]
JuangoCMS.page_route_paths(p::RdRoutablePage) = ["/", "/render-method-test/", "not-a-valid-route"]
"A page whose URL doesn't use its slug: its parent's URL and its id (Wagtail's test patches SingleEventPage so)."
@model struct RdSlugIndependentPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_rdslugindependentpage")
end
function JuangoCMS.page_url_parts(p::RdSlugIndependentPage, req = nothing)
    site_id, root_url, page_path = JuangoCMS.page_url_parts(JuangoCMS.specific(get(objects(Page); path = Juango.mp_parent_path(p.path))), req)
    (site_id, root_url, "$(page_path)$(p.id)/")
end
end # module RdTests

const RD_TYPES = Any[RdTests.RdRoutablePage, RdTests.RdSlugIndependentPage]
append!(CMS_EXTRA_TYPES, RD_TYPES)

# --- the migration, then the table made from the model ------------------------------------------------------------

const RD_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmsredirects"])

@testset "cmsredirects migrations" begin
    override_settings(; INSTALLED_APPS = RD_APPS) do
        redirect_stdout(devnull) do
            call_command("migrate", "cmsredirects")
        end
        @test Juango.table_exists(Juango.backend(), "cmsredirects_redirect")
        redirect_stdout(devnull) do
            call_command("migrate", "cmsredirects", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cmsredirects_redirect")
    end
end

redirect_stdout(devnull) do
    ms = Any[RD_TYPES..., JuangoCMS.Redirect]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
override_settings(; INSTALLED_APPS = RD_APPS) do
    redirect_stdout(devnull) do
        call_command("migrate", "cmsredirects", "--fake")
    end
    Juango.update_permissions!(Any[JuangoCMS.Redirect, RD_TYPES...])     # (the app's models count while it's installed)
end

# --- helpers ------------------------------------------------------------------------------------------------------

const RD_FILES = joinpath(@__DIR__, "fixtures", "redirects")
const RD_HOSTS = ["testserver", "localhost", "test.example.com", "other.example.com", "hello.dev", "random.test", "newsite.com"]
const RdRedirect = JuangoCMS.Redirect
const RdSite = JuangoCMS.Site

"Wagtail's TestCase for redirects: the cms app and the redirects app installed, RedirectMiddleware last, the fixture."
function rd_block(f; fixture::Bool = true, kw...)
    cms_block(; fixture = fixture, ALLOWED_HOSTS = RD_HOSTS, MIDDLEWARE = vcat(collect(Juango.settings.MIDDLEWARE), Any[RedirectMiddleware]), kw...) do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmsredirects"])) do
            fixture || rd_initial_pages()
            JuangoCMS.clear_site_root_paths_cache!()
            f()
        end
    end
end
"What the cms migrations make (Wagtail's TestCase without a fixture): the root and home pages and the default site."
function rd_initial_pages()
    ct = get_for_model(Page)
    create(Page; title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id, path = "0001", depth = 1,
           numchild = 1, url_path = "/")
    home = create(Page; title = "Welcome to your new JuangoCMS site!", draft_title = "Welcome to your new JuangoCMS site!",
                  slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0, url_path = "/home/")
    create(RdSite; hostname = "localhost", root_page_id = home.id, is_default_site = true)
    nothing
end
"Django's assertRedirects(..., fetch_redirect_response=False)."
rd_redirects(r, url; status = 302) = r.status == status && Juango.getheader(r, "Location") == url
rd_url(name; kw...) = reverse_url("cmsadmin:redirects_" * name; kw...)
rd_count() = count(objects(RdRedirect))
rd_reload(r) = get(objects(RdRedirect); id = r.id)
rd_upload(name) = UploadedFile(name, read(joinpath(RD_FILES, name)); content_type = "application/octet-stream")
"A model permission (`access_admin` or the redirects' `add_redirect`, `change_redirect`, `delete_redirect`)."
rd_perm(code) = code == "access_admin" ? get(objects(Juango.Permission); codename = "access_admin") :
                get(objects(Juango.Permission); content_type = get_for_model(RdRedirect), codename = code)
"Wagtail's `self.user.is_superuser = False` and `user_permissions.add(...)`."
function rd_demote!(u, perms)
    u.is_superuser = false
    save!(u)
    foreach(p -> Juango.add!(u.user_permissions, rd_perm(p)), perms)
    u
end
"A temporary file with this text (Wagtail's NamedTemporaryFile), removed after `f(path)`."
function rd_with_file(f, text; ext = "")
    path = tempname() * ext
    write(path, text)
    try
        f(path)
    finally
        rm(path; force = true)
    end
end

const RD_SETUP_DONE = true
