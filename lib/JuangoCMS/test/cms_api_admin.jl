# The admin API (src/api/admin.jl: Wagtail's wagtail.admin.api, with the images' and documents' admin endpoints and the
# v3 explorer endpoint) and Markdown rich text (src/api/markdown.jl), with Wagtail's tests ported:
# wagtail/admin/tests/api/test_pages.py, test_images.py and test_documents.py (Wagtail 6.3, the last with the v2-based admin
# API), wagtail/admin/tests/api/test_explorer.py (Wagtail's main branch: the v3 explorer endpoint),
# wagtail/admin/tests/test_rich_text_markdown.py's TestMarkdownToDbHtml, TestDbHtmlToMarkdown and TestDbHtmlToMarkdownFormatting and
# wagtail/api/tests/test_rich_text_format.py's output tests. Their test classes are the testsets, their methods the inner
# ones. Differences, each noted where it is: the types are "cms.Page", "cms.Image" and "cms.Document" (Wagtail's
# "wagtailcore.Page", ...); the admin API is at /admin/api/main/ in the "cmsadmin:api" namespace; the test classes that
# inherit the public API's tests (TestAdminPageListing from TestPageListing, ...) port only the tests they override or
# add, the inherited ones being cms_api_pages.jl's; tests of the v3 API's writes (rich text input over the API) aren't
# ported (JuangoCMS has no v3 write API). Markdown input (TestMarkdownToDbHtml) is.
# julia --project=test lib/JuangoCMS/test/cms_api_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(AP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_setup.jl"))

# --- helpers (sa_: test files share one process) ---------------------------------------------------------------------

"A GET of an admin API view (`reverse(\"wagtailadmin_api:<endpoint>:<view>\")`) with query parameters."
function sa_get(c, endpoint, view = "listing", id = nothing; params...)
    url = id === nothing ? reverse_url("cmsadmin:api:$endpoint:$view") : reverse_url("cmsadmin:api:$endpoint:$view"; pk = id)
    q = [Juango.quote_plus(string(k)) * "=" * Juango.quote_plus(string(v)) for (k, v) in params]
    isempty(q) || (url *= "?" * join(q, "&"))
    get(c, url)
end
"A POST of a page action (`reverse(\"wagtailadmin_api:pages:action\", args=[id, name])`) with form data."
sa_action(c, id, name, data = Dict{String,Any}()) =
    post(c, reverse_url("cmsadmin:api:pages:action"; pk = id, action_name = name), Dict{String,Any}(string(k) => string(v) for (k, v) in data))
"The explorer endpoint (`reverse(\"wagtailadmin_api:explorer\", kwargs={\"page_id\": ...})`)."
function sa_explorer(c, page_id; params...)
    url = reverse_url("cmsadmin:api_explorer"; page_id = page_id)
    q = [string(k) * "=" * string(v) for (k, v) in params]
    isempty(q) || (url *= "?" * join(q, "&"))
    get(c, url)
end
sa_page_ids(content) = Any[p["id"] for p in content["items"]]
sa_child_ids(content) = Any[p["id"] for p in content["children"]["items"]]
"Wagtail's get_total_page_count: every page but the root."
sa_total_page_count() = count(objects(Page)) - 1
"Take the superuser's powers away (`user.is_superuser = False` and the editor's access), in `groups` too."
function sa_demote!(u; groups = String[])
    Juango.update!(filter(objects(Juango.User); id = u.id); is_superuser = false)
    Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
    for g in groups
        Juango.add!(u.groups, get(objects(Juango.Group); name = g))
    end
    reload_user(u)
end
"""
Wagtail's Editors group (its migrations'), the editor's access; its page permissions at the root are lost in Wagtail's
tests (test.json's GroupPagePermissions take their keys), so it has none.
"""
function sa_editors_group()
    g = create(Juango.Group; name = "cmstest Editors")
    Juango.add!(g.permissions, get(objects(Juango.Permission); codename = "access_admin"))
    g
end
"A PNG for an image (Wagtail's get_test_image_file): 640×480, white."
sa_image_file() = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(640, 480, (255, 255, 255, 255)));
                               content_type = "image/png")
sa_simple_page(parent, title; kw...) = add_child!(parent, CT.SimplePage(; title = title, content = "Simple page", kw...))

# (Wagtail's testapp SingleEventPage.get_admin_display_title, on a page type of this file's: cms_setup's SingleEventPage is
# other files' too)
module SaTests
using Juango, JuangoCMS
@model struct SaEventPage <: Page
    Meta(app_label = "cmsapitests", table = "cmsapitests_saeventpage")
end
JuangoCMS.admin_display_title(p::SaEventPage) = p.draft_title * " (single event)"
end
redirect_stdout(devnull) do
    Juango.sync_models!(Any[SaTests.SaEventPage]); push!(PORT_MODELS, SaTests.SaEventPage)
end
push!(CMS_EXTRA_TYPES, SaTests.SaEventPage)

const SA_LISTING_META = Set(["type", "detail_url", "html_url", "status", "children", "slug", "first_published_at", "latest_revision_created_at"])
const SA_DEMOSITE_TYPES = Set(["demosite.EventPage", "demosite.StandardIndexPage", "demosite.PersonPage", "demosite.HomePage",
                               "demosite.StandardPage", "demosite.EventIndexPage", "demosite.ContactPage", "demosite.BlogEntryPage",
                               "demosite.BlogIndexPage"])

@testset "TestAdminPageListing" begin
    ap_block() do
        c = Client(); cms_login(c)
        pages(; kw...) = sa_get(c, "pages"; kw...)
        # BASIC TESTS
        @testset "test_basic" begin
            r = pages()
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["total_count"] == sa_total_page_count()
            @test content["items"] isa AbstractVector
            @test all(p -> ap_keys(p["meta"]) == SA_LISTING_META, content["items"])
            # (the type info)
            @test content["__types"] isa AbstractDict && ap_keys(content["__types"]) == SA_DEMOSITE_TYPES
            @test ap_keys(content["__types"]["demosite.EventPage"]) == Set(["verbose_name", "verbose_name_plural"])
            @test content["__types"]["demosite.EventPage"]["verbose_name"] == "event page"
            @test content["__types"]["demosite.EventPage"]["verbose_name_plural"] == "event pages"
        end
        @testset "test_get_in_non_content_language" begin
            u = get(objects(Juango.User); username = "test@email.com")
            p = get_user_profile(u); p.preferred_language = "se"; save!(p)
            r = pages()
            @test r.status == 200 && ap_ctype(r) == "application/json" && haskey(ap_json(r), "meta")
            p.preferred_language = ""; save!(p)
        end
        # FIELDS
        @testset "test_fields" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "title,date,feed_image"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "admin_display_title", "date", "feed_image"])
            end
        end
        @testset "test_fields_default" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "admin_display_title"])
                @test ap_keys(page["meta"]) == SA_LISTING_META
            end
        end
        @testset "test_remove_meta_fields" begin
            for page in ap_json(pages(fields = "-html_url"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "admin_display_title"])
                @test ap_keys(page["meta"]) == setdiff(SA_LISTING_META, Set(["html_url"]))
            end
        end
        @testset "test_remove_all_meta_fields" begin
            r = pages(fields = "-type,-detail_url,-slug,-first_published_at,-html_url,-latest_revision_created_at,-status,-children")
            @test all(p -> ap_keys(p) == Set(["id", "title", "admin_display_title"]), ap_json(r)["items"])
        end
        @testset "test_remove_fields" begin
            @test all(p -> ap_keys(p) == Set(["id", "meta"]), ap_json(pages(fields = "-title,-admin_display_title"))["items"])
        end
        @testset "test_remove_id_field" begin
            @test all(p -> ap_keys(p) == Set(["meta", "title", "admin_display_title"]), ap_json(pages(fields = "-id"))["items"])
        end
        all_meta = Set(["type", "detail_url", "show_in_menus", "first_published_at", "seo_title", "slug", "parent", "html_url",
                        "search_description", "locale", "alias_of", "children", "descendants", "ancestors", "translations", "status",
                        "latest_revision_created_at"])
        @testset "test_all_fields" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "*"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "admin_display_title", "date", "related_links", "tags", "carousel_items", "body",
                                            "feed_image", "feed_image_thumbnail"])
                @test ap_keys(page["meta"]) == all_meta
            end
        end
        @testset "test_all_fields_then_remove_something" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "*,-title,-admin_display_title,-date,-seo_title,-status"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "related_links", "tags", "carousel_items", "body", "feed_image", "feed_image_thumbnail"])
                @test ap_keys(page["meta"]) == setdiff(all_meta, Set(["seo_title", "status"]))
            end
        end
        @testset "test_all_nested_fields" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "feed_image(*)"))["items"]
                @test ap_keys(page["feed_image"]) == Set(["id", "meta", "title", "width", "height", "thumbnail"])
            end
        end
        @testset "test_fields_foreign_key" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "title,date,feed_image"))["items"]
                fi = page["feed_image"]
                fi === nothing && continue
                @test ap_keys(fi) == Set(["id", "meta", "title"]) && fi["id"] isa Integer
                @test ap_keys(fi["meta"]) == Set(["type", "detail_url", "download_url"])
                @test fi["meta"]["type"] == "cms.Image"                       # (Wagtail's "wagtailimages.Image")
                @test fi["meta"]["detail_url"] == "http://localhost/admin/api/main/images/$(fi["id"])/"
            end
        end
        @testset "test_fields_parent" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "parent"))["items"]
                @test page["meta"]["parent"] == Dict("id" => 5, "meta" => Dict("type" => "demosite.BlogIndexPage",
                                                                              "detail_url" => "http://localhost/admin/api/main/pages/5/",
                                                                              "html_url" => "http://localhost/blog-index/"), "title" => "Blog index")
            end
        end
        @testset "test_fields_descendants" begin
            for page in ap_json(pages(fields = "descendants"))["items"]
                d = page["meta"]["descendants"]
                @test ap_keys(d) == Set(["count", "listing_url"]) && d["count"] isa Integer
                @test d["listing_url"] == "http://localhost/admin/api/main/pages/?descendant_of=$(page["id"])"
            end
        end
        @testset "test_fields_child_relation" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "title,related_links"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "admin_display_title", "related_links"]) && page["related_links"] isa AbstractVector
            end
        end
        @testset "test_fields_ordering" begin
            content = ap_json(pages(type = "demosite.BlogEntryPage", fields = "date,title,feed_image,related_links"))
            @test collect(keys(content["items"][1])) == ["id", "meta", "title", "admin_display_title", "date", "feed_image", "related_links"]
        end
        @testset "test_fields_tags" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage", fields = "tags"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "tags", "title", "admin_display_title"]) && page["tags"] isa AbstractVector
            end
        end
        # CHILD OF FILTER
        @testset "test_child_of_root" begin
            # (the root's children, not the site's homepage's: the admin API lists every page)
            @test sa_page_ids(ap_json(pages(child_of = "root"))) == [2, 24]
        end
        @testset "test_child_of_page_1" begin
            r = pages(child_of = 1)
            @test r.status == 200
        end
        # DESCENDANT OF FILTER
        @testset "test_descendant_of_root" begin
            @test sa_page_ids(ap_json(pages(descendant_of = "root"))) == [2, 4, 8, 9, 5, 16, 18, 19, 6, 10, 15, 17, 21, 22, 23, 20, 13, 14, 12, 24]
        end
        @testset "test_descendant_of_root_doesnt_give_error" begin
            @test pages(descendant_of = 1).status == 200
        end
        # FOR EXPLORER FILTER
        @testset "test_for_explorer_no_child_of" begin
            @test ap_err(pages(for_explorer = 1)) == (400, Dict("message" => "filtering by for_explorer without child_of is not supported"))
        end
        @testset "test_for_explorer_construct_explorer_page_queryset_ordering" begin
            ids = with_hook("construct_explorer_page_queryset", (parent, ps, req) -> order_by(ps, "-title")) do
                sa_page_ids(ap_json(pages(for_explorer = "True", child_of = 2)))
            end
            @test ids == [6, 20, 4, 12, 5]
        end
        # HAS CHILDREN FILTER
        @testset "test_has_children_filter" begin
            @test sa_page_ids(ap_json(pages(has_children = "true"))) == [2, 4, 5, 6, 21, 20, 24]
        end
        @testset "test_has_children_filter_off" begin
            @test sa_page_ids(ap_json(pages(has_children = "false"))) == [8, 9, 16, 18, 19, 10, 15, 17, 22, 23, 13, 14, 12, 25]
        end
        @testset "test_has_children_filter_int" begin
            @test sa_page_ids(ap_json(pages(has_children = 1))) == [2, 4, 5, 6, 21, 20, 24]
        end
        @testset "test_has_children_filter_int_off" begin
            @test sa_page_ids(ap_json(pages(has_children = 0))) == [8, 9, 16, 18, 19, 10, 15, 17, 22, 23, 13, 14, 12, 25]
        end
        @testset "test_has_children_filter_invalid_integer" begin
            @test ap_err(pages(has_children = 3)) == (400, Dict("message" => "has_children must be 'true' or 'false'"))
        end
        @testset "test_has_children_filter_invalid_value" begin
            @test ap_err(pages(has_children = "yes")) == (400, Dict("message" => "has_children must be 'true' or 'false'"))
        end
        # TYPE FILTER
        @testset "test_type_filter_items_are_all_blog_entries" begin
            for page in ap_json(pages(type = "demosite.BlogEntryPage"))["items"]
                @test page["meta"]["type"] == "demosite.BlogEntryPage" && ap_keys(page) == Set(["id", "meta", "title", "admin_display_title"])
            end
        end
        @testset "test_type_filter_multiple" begin
            items = ap_json(pages(type = "demosite.BlogEntryPage,demosite.EventPage"))["items"]
            types = [p["meta"]["type"] for p in items]
            @test all(t -> t in ("demosite.BlogEntryPage", "demosite.EventPage"), types)
            @test all(p -> ap_keys(p) == Set(["id", "meta", "title", "admin_display_title"]), items)
            @test "demosite.BlogEntryPage" in types && "demosite.EventPage" in types
        end
        # ORDERING (every page, whatever its site)
        @testset "test_ordering_default" begin
            @test sa_page_ids(ap_json(pages())) == [2, 4, 8, 9, 5, 16, 18, 19, 6, 10, 15, 17, 21, 22, 23, 20, 13, 14, 12, 24]
        end
        @testset "test_ordering_by_title" begin
            @test sa_page_ids(ap_json(pages(order = "title"))) == [21, 22, 19, 23, 5, 16, 18, 12, 14, 8, 9, 4, 25, 2, 24, 13, 20, 17, 6, 10]
        end
        @testset "test_ordering_by_title_backwards" begin
            @test sa_page_ids(ap_json(pages(order = "-title"))) == [15, 10, 6, 17, 20, 13, 24, 2, 25, 4, 9, 8, 14, 12, 18, 16, 5, 23, 19, 22]
        end
        @testset "test_limit_total_count" begin
            @test ap_json(pages(limit = 2))["meta"]["total_count"] == sa_total_page_count()
        end
        @testset "test_offset_total_count" begin
            @test ap_json(pages(offset = 10))["meta"]["total_count"] == sa_total_page_count()
        end
        @testset "test_limit_max_none_gives_no_errors" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = nothing) do
                r = pages(limit = 1000000)
                @test r.status == 200 && length(ap_json(r)["items"]) == sa_total_page_count()
            end
        end
    end
    # (the tests that change the data, each in a block of its own)
    @testset "test_unpublished_pages_appear_in_list" begin
        ap_block() do
            c = Client(); cms_login(c)
            total_count = sa_total_page_count()
            unpublish!(get(objects(AP.ApBlogEntryPage); id = 16))
            @test ap_json(sa_get(c, "pages"))["meta"]["total_count"] == total_count
        end
    end
    @testset "test_private_pages_appear_in_list" begin
        ap_block() do
            c = Client(); cms_login(c)
            total_count = sa_total_page_count()
            create(PageViewRestriction; page_id = 5, restriction_type = "password", password = "test")
            @test ap_json(sa_get(c, "pages"))["meta"]["total_count"] == total_count
        end
    end
    @testset "test_fields_translations" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            french = create(Locale; language_code = "fr")
            homepage = ap_homepage()
            french_homepage = copy_for_translation(specific(homepage), french)
            for page in ap_json(sa_get(c, "pages"; fields = "translations"))["items"]
                translations = page["meta"]["translations"]
                if page["id"] == homepage.id
                    @test length(translations) == 1 && translations[1]["id"] == french_homepage.id && translations[1]["meta"]["locale"] == "fr"
                elseif page["id"] == french_homepage.id
                    @test length(translations) == 1 && translations[1]["id"] == homepage.id && translations[1]["meta"]["locale"] == "en"
                else
                    @test translations == []
                end
            end
        end
    end
    @testset "test_for_explorer_filter" begin
        ap_block() do
            c = Client(); cms_login(c)
            movies = sa_simple_page(get(objects(Page); id = 1), "Movies")
            visible = [sa_simple_page(movies, "The Way of the Dragon"), sa_simple_page(movies, "Enter the Dragon"), sa_simple_page(movies, "Dragons Forever")]
            hidden = [sa_simple_page(movies, "The Hidden Fortress"), sa_simple_page(movies, "Crouching Tiger, Hidden Dragon"),
                      sa_simple_page(movies, "Crouching Tiger, Hidden Dragon: Sword of Destiny")]
            # (Wagtail's testapp hook hide_hidden_pages)
            with_hook("construct_explorer_page_queryset", (parent, ps, req) -> exclude(ps; title__icontains = "hidden")) do
                @test sa_page_ids(ap_json(sa_get(c, "pages"; child_of = movies.id, for_explorer = 1))) == [p.id for p in visible]
                @test sa_page_ids(ap_json(sa_get(c, "pages"; child_of = movies.id))) == [p.id for p in vcat(visible, hidden)]
            end
        end
    end
    @testset "TestAdminPageListingSearch (inherited: search_for_blog)" begin
        ap_block() do
            override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearch"])) do
                redirect_stdout(devnull) do
                    call_command("update_index")
                end
                c = Client(); cms_login(c)
                @test Set(sa_page_ids(ap_json(sa_get(c, "pages"; search = "blog")))) == Set([5, 16, 18, 19])
            end
        end
    end
    @testset "not logged in: the editor's login" begin
        ap_block() do
            r = sa_get(Client(), "pages")
            @test r.status == 302 && startswith(Juango.getheader(r, "Location"), "/admin/login/")
        end
    end
end

@testset "TestAdminPageDetail" begin
    ap_block() do
        c = Client(); cms_login(c)
        page(id; kw...) = sa_get(c, "pages", "detail", id; kw...)
        @testset "test_basic" begin
            r = page(16)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == 16
            @test content["meta"]["type"] == "demosite.BlogEntryPage"
            @test content["meta"]["detail_url"] == "http://localhost/admin/api/main/pages/16/"
            @test content["meta"]["html_url"] == "http://localhost/blog-index/blog-post/"
            @test content["meta"]["status"] == Dict("status" => "live", "live" => true, "has_unpublished_changes" => false)
            @test content["meta"]["children"] == Dict("count" => 0, "listing_url" => "http://localhost/admin/api/main/pages/?child_of=16")
            parent = content["meta"]["parent"]
            @test ap_keys(parent) == Set(["id", "meta", "title"]) && parent["id"] == 5
            @test ap_keys(parent["meta"]) == Set(["type", "detail_url", "html_url"])
            @test parent["meta"]["type"] == "demosite.BlogIndexPage"
            @test parent["meta"]["detail_url"] == "http://localhost/admin/api/main/pages/5/"
            @test parent["meta"]["html_url"] == "http://localhost/blog-index/"
            @test haskey(content["meta"], "alias_of") && content["meta"]["alias_of"] === nothing
            @test all(k -> haskey(content, k), ["date", "body", "tags", "feed_image", "related_links", "carousel_items"])
            @test content["date"] == "2013-12-02"
            @test content["tags"] == ["bird", "wagtail"]
            fi = content["feed_image"]
            @test ap_keys(fi) == Set(["id", "meta", "title"]) && fi["id"] == 7
            @test ap_keys(fi["meta"]) == Set(["type", "detail_url", "download_url"])
            @test fi["meta"]["type"] == "cms.Image" && fi["meta"]["detail_url"] == "http://localhost/admin/api/main/images/7/"
            @test content["related_links"] == []
            for item in content["carousel_items"]
                @test ap_keys(item) == AP_CAROUSEL_KEYS && ap_keys(item["meta"]) == Set(["type"])
            end
            # (the type info: Wagtail's "wagtailcore.Page" and "wagtailimages.Image")
            @test ap_keys(content["__types"]) == Set(["cms.Page", "demosite.HomePage", "demosite.BlogIndexPage", "demosite.BlogEntryPageCarouselItem",
                                                      "demosite.BlogEntryPage", "cms.Image"])
            @test content["__types"]["demosite.BlogIndexPage"] == Dict("verbose_name" => "blog index page", "verbose_name_plural" => "blog index pages")
        end
        @testset "test_meta_parent_id_doesnt_show_root_page" begin
            # (the root page is visible in the admin API)
            @test ap_json(page(2))["meta"]["parent"] !== nothing
        end
        @testset "test_field_ordering" begin
            @test collect(keys(ap_json(page(16)))) == ["id", "meta", "title", "admin_display_title", "body", "tags", "date", "feed_image",
                                                         "feed_image_thumbnail", "carousel_items", "related_links", "__types"]
        end
        @testset "test_meta_children_for_parent" begin
            @test ap_json(page(2))["meta"]["children"] == Dict("count" => 5, "listing_url" => "http://localhost/admin/api/main/pages/?child_of=2")
        end
        @testset "test_meta_descendants" begin
            @test ap_json(page(2))["meta"]["descendants"] == Dict("count" => 18, "listing_url" => "http://localhost/admin/api/main/pages/?descendant_of=2")
        end
        @testset "test_meta_ancestors" begin
            a = ap_json(page(16))["meta"]["ancestors"]
            @test a isa AbstractVector && length(a) == 3
            @test ap_keys(a[1]) == Set(["id", "meta", "title", "admin_display_title"])
            @test [x["title"] for x in a] == ["Root", "Home page", "Blog index"]
        end
        @testset "test_remove_all_meta_fields" begin
            content = ap_json(page(16; fields = "-type,-detail_url,-slug,-first_published_at,-html_url,-descendants,-latest_revision_created_at,-alias_of," *
                                                 "-children,-ancestors,-show_in_menus,-seo_title,-parent,-status,-search_description"))
            @test !haskey(content, "meta") && haskey(content, "id")
        end
        @testset "test_remove_all_fields" begin
            content = ap_json(page(16; fields = "_,id,type"))
            @test ap_keys(content) == Set(["id", "meta", "__types"]) && ap_keys(content["meta"]) == Set(["type"])
        end
        @testset "test_all_nested_fields" begin
            @test ap_keys(ap_json(page(16; fields = "feed_image(*)"))["feed_image"]) == Set(["id", "meta", "title", "width", "height", "thumbnail"])
        end
        @testset "test_fields_foreign_key" begin
            fi = ap_json(page(16))["feed_image"]
            @test ap_keys(fi) == Set(["id", "meta", "title"]) && fi["id"] isa Integer
            @test ap_keys(fi["meta"]) == Set(["type", "detail_url", "download_url"]) && fi["meta"]["type"] == "cms.Image"
            @test fi["meta"]["detail_url"] == "http://localhost/admin/api/main/images/$(fi["id"])/"
        end
        @testset "markdown rich text over the admin API" begin
            Juango.update!(filter(objects(AP.ApBlogEntryPage); id = 16); body = "<p>Read more on the <a linktype=\"page\" id=\"5\">blog index</a>.</p>")
            @test ap_json(page(16; fields = "body", rich_text_format = "db_markdown"))["body"] == "Read more on the [blog index](wagtail://page?id=5).\n\n"
            # (the page's url: the demosite has two sites, so it's the absolute one)
            @test ap_json(page(16; fields = "body", rich_text_format = "markdown"))["body"] == "Read more on the [blog index](http://localhost/blog-index/).\n\n"
        end
    end
    for (name, change!, status) in (
            ("test_meta_status_draft", () -> unpublish!(get(objects(Page); id = 16)), Dict("status" => "draft", "live" => false, "has_unpublished_changes" => true)),
            ("test_meta_status_live_draft", () -> save_revision!(specific(get(objects(Page); id = 16))),
             Dict("status" => "live + draft", "live" => true, "has_unpublished_changes" => true)),
            ("test_meta_status_scheduled", () -> (unpublish!(get(objects(Page); id = 16));
                                                  save_revision!(specific(get(objects(Page); id = 16)); approved_go_live_at = timezone_now() + Day(1))),
             Dict("status" => "scheduled", "live" => false, "has_unpublished_changes" => true)),
            ("test_meta_status_expired", () -> (unpublish!(get(objects(Page); id = 16)); Juango.update!(filter(objects(Page); id = 16); expired = true)),
             Dict("status" => "expired", "live" => false, "has_unpublished_changes" => true)))
        @testset "$name" begin
            ap_block() do
                c = Client(); cms_login(c)
                change!()
                @test ap_json(sa_get(c, "pages", "detail", 16))["meta"]["status"] == status
            end
        end
    end
    @testset "test_alias_page" begin
        ap_block() do
            c = Client(); cms_login(c)
            alias = create_alias!(specific(get(objects(Page); id = 16)); update_slug = "new-slug")
            r = sa_get(c, "pages", "detail", alias.id)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["type"] == "demosite.BlogEntryPage"
            @test content["meta"]["html_url"] == "http://localhost/blog-index/new-slug/"
            a = content["meta"]["alias_of"]
            @test ap_keys(a) == Set(["id", "meta", "title"]) && a["id"] == 16
            @test a["meta"] == Dict("type" => "demosite.BlogEntryPage", "detail_url" => "http://localhost/admin/api/main/pages/16/",
                                    "html_url" => "http://localhost/blog-index/blog-post/")
        end
    end
end

@testset "TestAdminPageDetailWithStreamField" begin
    ap_block(; demosite = false) do
        c = Client(); cms_login(c)
        homepage = page_at("/home/")
        make(body) = add_child!(homepage, AP.ApStreamPage(; title = "stream page", slug = "stream-page", body = body))
        @testset "test_can_fetch_streamfield_content" begin
            sp = make("[{\"type\": \"text\", \"value\": \"foo\"}]")
            r = sa_get(c, "pages", "detail", sp.id)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == sp.id && length(content["body"]) == 1
            @test content["body"][1]["type"] == "text" && content["body"][1]["value"] == "foo" && !isempty(content["body"][1]["id"])
            delete_page!(sp)
        end
        @testset "test_image_block" begin
            sp = make("[{\"type\": \"image\", \"value\": 1}]")
            content = ap_json(sa_get(c, "pages", "detail", sp.id))
            # (ForeignKeys in a StreamField aren't turned into dicts)
            @test content["body"][1]["type"] == "image" && content["body"][1]["value"] == 1
            delete_page!(sp)
        end
        @testset "a RichTextBlock in the request's rich text format" begin
            sp = make("[{\"type\": \"rich_text\", \"value\": \"<p><a linktype=\\\"page\\\" id=\\\"3\\\">Events</a></p>\"}]")
            @test ap_json(sa_get(c, "pages", "detail", sp.id))["body"][1]["value"] == "<p><a linktype=\"page\" id=\"3\">Events</a></p>"
            @test ap_json(sa_get(c, "pages", "detail", sp.id; rich_text_format = "db_markdown"))["body"][1]["value"] == "[Events](wagtail://page?id=3)\n\n"
            @test ap_json(sa_get(c, "pages", "detail", sp.id; rich_text_format = "markdown"))["body"][1]["value"] == "[Events](/events/)\n\n"
            delete_page!(sp)
        end
    end
end

@testset "TestCustomAdminDisplayTitle" begin
    ap_block(; demosite = false) do
        c = Client(); cms_login(c)
        # (a page whose type has its own admin_display_title: Wagtail's saint-patrick SingleEventPage)
        event_page = add_child!(page_at("/home/events/"), SaTests.SaEventPage(; title = "Saint Patrick", slug = "saint-patrick-2"))
        @testset "test_custom_admin_display_title_shown_on_detail_page" begin
            content = ap_json(sa_get(c, "pages", "detail", event_page.id))
            @test content["title"] == "Saint Patrick" && content["admin_display_title"] == "Saint Patrick (single event)"
        end
        @testset "test_custom_admin_display_title_shown_on_listing" begin
            content = ap_json(sa_get(c, "pages"; limit = 20, child_of = page_at("/home/events/").id))
            matching = [i for i in content["items"] if i["id"] == event_page.id]
            @test length(matching) == 1 && matching[1]["title"] == "Saint Patrick" && matching[1]["admin_display_title"] == "Saint Patrick (single event)"
        end
    end
end

@testset "TestAdminImageListing" begin
    ap_block() do
        c = Client(); cms_login(c)
        images(; kw...) = sa_get(c, "images"; kw...)
        dflt = Set(["id", "meta", "title", "width", "height", "thumbnail"])
        meta = Set(["type", "detail_url", "tags", "download_url"])
        @testset "test_basic" begin
            r = images()
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["total_count"] == count(objects(Image))
            for image in content["items"]
                @test ap_keys(image["meta"]) == meta && image["meta"]["type"] == "cms.Image"
                @test image["meta"]["detail_url"] == "http://localhost/admin/api/main/images/$(image["id"])/"
            end
        end
        @testset "test_fields_default" begin
            @test all(i -> ap_keys(i) == dflt && ap_keys(i["meta"]) == meta, ap_json(images())["items"])
        end
        @testset "test_fields" begin
            @test all(i -> ap_keys(i) == dflt && ap_keys(i["meta"]) == meta, ap_json(images(fields = "width,height"))["items"])
        end
        @testset "test_remove_fields" begin
            @test all(i -> ap_keys(i) == Set(["id", "meta", "width", "height", "thumbnail"]), ap_json(images(fields = "-title"))["items"])
        end
        @testset "test_remove_meta_fields" begin
            @test all(i -> ap_keys(i) == dflt && ap_keys(i["meta"]) == Set(["type", "detail_url", "download_url"]), ap_json(images(fields = "-tags"))["items"])
        end
        @testset "test_remove_all_meta_fields" begin
            @test all(i -> ap_keys(i) == dflt, ap_json(images(fields = "-type,-detail_url,-tags"))["items"])
        end
        @testset "test_remove_id_field" begin
            @test all(i -> ap_keys(i) == Set(["meta", "title", "width", "height", "thumbnail"]), ap_json(images(fields = "-id"))["items"])
        end
        @testset "test_all_fields" begin
            @test all(i -> ap_keys(i) == dflt && ap_keys(i["meta"]) == meta, ap_json(images(fields = "*"))["items"])
        end
        @testset "test_all_fields_then_remove_something" begin
            @test all(i -> ap_keys(i) == Set(["id", "meta", "width", "height", "thumbnail"]) && ap_keys(i["meta"]) == Set(["type", "detail_url", "download_url"]),
                      ap_json(images(fields = "*,-title,-tags"))["items"])
        end
        @testset "test_fields_tags" begin
            @test all(i -> ap_keys(i) == dflt && i["meta"]["tags"] isa AbstractVector, ap_json(images(fields = "tags"))["items"])
        end
    end
end

@testset "TestAdminImageDetail" begin
    ap_block() do
        c = Client(); cms_login(c)
        @testset "test_basic" begin
            r = sa_get(c, "images", "detail", 5)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == 5 && content["meta"]["type"] == "cms.Image"
            @test content["meta"]["detail_url"] == "http://localhost/admin/api/main/images/5/"
            # (the source image doesn't exist)
            @test content["thumbnail"] == Dict("error" => "SourceImageIOError")
            @test content["title"] == "James Joyce" && content["width"] == 500 && content["height"] == 392
            @test content["meta"]["tags"] == []
        end
        @testset "test_thumbnail" begin
            image = create(Image; title = "Test image", file = sa_image_file())
            content = ap_json(sa_get(c, "images", "detail", image.id))
            @test content["thumbnail"]["width"] == 165 && content["thumbnail"]["height"] == 123
            @test startswith(content["thumbnail"]["url"], "/media/images/test")
            @test !haskey(content["meta"], "source_image_error")
        end
    end
end

@testset "TestAdminDocumentListing and TestAdminDocumentDetail" begin
    ap_block() do
        c = Client(); cms_login(c)
        @testset "test_basic (listing)" begin
            r = sa_get(c, "documents")
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["total_count"] == count(objects(Document))
            for doc in content["items"]
                @test ap_keys(doc["meta"]) == Set(["type", "detail_url", "download_url", "tags"]) && doc["meta"]["type"] == "cms.Document"
                @test doc["meta"]["detail_url"] == "http://localhost/admin/api/main/documents/$(doc["id"])/"
                @test startswith(doc["meta"]["download_url"], "http://localhost/documents/$(doc["id"])/")
            end
        end
        @testset "test_fields_default" begin
            @test all(d -> ap_keys(d) == Set(["id", "meta", "title"]) && ap_keys(d["meta"]) == Set(["type", "detail_url", "download_url", "tags"]),
                      ap_json(sa_get(c, "documents"))["items"])
        end
        @testset "test_basic (detail)" begin
            r = sa_get(c, "documents", "detail", 1)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == 1 && content["meta"]["type"] == "cms.Document"
            @test content["meta"]["detail_url"] == "http://localhost/admin/api/main/documents/1/"
            @test content["meta"]["download_url"] == "http://localhost/documents/1/wagtail_by_markyharky.jpg"
            @test content["title"] == "Wagtail by mark Harkin" && content["meta"]["tags"] == []
        end
    end
end

# --- the actions (test.json) ---------------------------------------------------------------------------------------------

@testset "TestCopyPageAction" begin
    for (name, f) in (
            ("test_copy_page", c -> begin
                r = sa_action(c, 3, "copy")
                @test r.status == 201
                new = get(objects(Page); id = ap_json(r)["id"])
                @test new.title == "Events" && new.slug == "events-1" && new.live && !exists(get_children(new))
            end),
            ("test_copy_page_change_title", c -> begin
                r = sa_action(c, 3, "copy", Dict("title" => "New title"))
                @test r.status == 201
                new = get(objects(Page); id = ap_json(r)["id"])
                @test new.title == "New title" && new.slug == "events-1"
            end),
            ("test_copy_page_change_slug", c -> begin
                r = sa_action(c, 3, "copy", Dict("slug" => "new-slug"))
                @test r.status == 201 && get(objects(Page); id = ap_json(r)["id"]).slug == "new-slug"
            end),
            ("test_copy_page_with_exclude_fields_in_copy", c -> begin
                r = sa_action(c, 21, "copy")
                @test r.status == 201
                original = get(objects(CT.PageWithExcludedCopyField); id = 21)
                new = get(objects(CT.PageWithExcludedCopyField); id = ap_json(r)["id"])
                @test new.content == original.content && new.special_field != original.special_field
                @test new.special_field == Juango.findfield(Juango.modelmeta(CT.PageWithExcludedCopyField), :special_field).default
            end),
            ("test_copy_page_destination", c -> begin
                r = sa_action(c, 3, "copy", Dict("destination_page_id" => 3))
                @test r.status == 201
                new = get(objects(Page); id = ap_json(r)["id"])
                @test new.title == "Events" && new.live && !exists(get_children(new))
            end),
            ("test_copy_page_recursive", c -> begin
                r = sa_action(c, 3, "copy", Dict("recursive" => true))
                @test r.status == 201
                new = get(objects(Page); id = ap_json(r)["id"])
                @test new.title == "Events" && exists(get_children(new))
            end),
            ("test_copy_page_in_draft", c -> begin
                r = sa_action(c, 3, "copy", Dict("keep_live" => false))
                @test r.status == 201
                new = get(objects(Page); id = ap_json(r)["id"])
                @test new.title == "Events" && !new.live
            end),
            ("test_recursively_copy_into_self", c -> begin
                @test ap_err(sa_action(c, 3, "copy", Dict("destination_page_id" => 3, "recursive" => true))) ==
                      (400, Dict("message" => "You cannot copy a tree branch recursively into itself"))
            end),
            ("test_respects_page_creation_rules", c -> begin
                # (only one homepage may exist)
                @test ap_err(sa_action(c, 2, "copy")) == (403, Dict("detail" => "You do not have permission to copy this page"))
            end),
            ("test_copy_page_slug_in_use", c -> begin
                @test ap_err(sa_action(c, 3, "copy", Dict("slug" => "events"))) ==
                      (400, Dict("slug" => ["The slug 'events' is already in use within the parent page at '/'"]))
            end))
        @testset "$name" begin
            cms_block() do
                c = Client(); cms_login(c)
                f(c)
            end
        end
    end
    @testset "test_without_publish_permissions_at_destination_with_keep_live_false" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_editors_group()
            sa_demote!(u; groups = ["cmstest Editors"])
            @test ap_err(sa_action(c, 3, "copy", Dict("destination_page_id" => 1, "keep_live" => false))) ==
                  (403, Dict("detail" => "You do not have permission to copy this page"))
        end
    end
    @testset "test_without_create_permissions_at_destination" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_demote!(u)
            @test ap_err(sa_action(c, 3, "copy", Dict("destination_page_id" => 2))) == (403, Dict("detail" => "You do not have permission to copy this page"))
        end
    end
    @testset "test_without_publish_permissions_at_destination_with_keep_live" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            g = sa_editors_group()
            sa_demote!(u; groups = ["cmstest Editors"])
            create(GroupPagePermission; group = g, page_id = 2, permission = get(objects(Juango.Permission); codename = "add_page"))
            # (and change: Wagtail 6.3's can_copy was only "not the root"; its main branch's, and JuangoCMS's, is can_edit)
            create(GroupPagePermission; group = g, page_id = 3, permission = get(objects(Juango.Permission); codename = "change_page"))
            @test ap_err(sa_action(c, 3, "copy", Dict("destination_page_id" => 2))) ==
                  (403, Dict("detail" => "You do not have permission to publish a page at the destination"))
        end
    end
end

@testset "TestConvertAliasPageAction" begin
    function setup()
        child = add_child!(page_at("/home/"), CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        alias = create_alias!(child; update_slug = "alias-page")
        child, alias
    end
    @testset "test_convert_alias" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            child, alias = setup()
            @test sa_action(c, alias.id, "convert_alias").status == 200
            alias = specific(get(objects(Page); id = alias.id))
            @test alias.alias_of_id === nothing
            revision = only(collect(page_revisions(alias)))
            @test revision.user_id == u.id && alias.live_revision_id == revision.id
            log = get(objects(PageLogEntry); action = "wagtail.convert_alias")
            @test !log.content_changed
            @test log.data == Dict("page" => Dict("id" => alias.id, "title" => JuangoCMS.admin_display_title(alias)))
            @test log.page_id == alias.id && log.revision_id == revision.id && log.user_id == u.id
        end
    end
    @testset "test_convert_alias_not_alias" begin
        cms_block() do
            c = Client(); cms_login(c)
            child, alias = setup()
            @test ap_err(sa_action(c, child.id, "convert_alias")) == (400, Dict("message" => "Page must be an alias to be converted."))
        end
    end
    @testset "test_convert_alias_bad_permission" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            child, alias = setup()
            sa_demote!(u)
            @test sa_action(c, alias.id, "convert_alias").status == 403
        end
    end
end

@testset "TestDeletePageAction" begin
    @testset "test_delete_page" begin
        cms_block() do
            c = Client(); cms_login(c)
            r = sa_action(c, 4, "delete")
            @test r.status == 204 && !exists(filter(objects(Page); id = 4))
        end
    end
    @testset "test_delete_page_bad_permissions" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_demote!(u)
            @test ap_err(sa_action(c, 4, "delete")) == (403, Dict("detail" => "You do not have permission to delete this page"))
            @test exists(filter(objects(Page); id = 4))
        end
    end
end

@testset "TestPublishPageAction" begin
    @testset "test_publish_page" begin
        cms_block() do
            c = Client(); cms_login(c)
            unpublished = get(objects(Page); slug = "tentative-unpublished-event")
            @test unpublished.first_published_at === nothing && unpublished.first_published_at == unpublished.last_published_at && !unpublished.live
            @test sa_action(c, unpublished.id, "publish").status == 200
            unpublished = get(objects(Page); id = unpublished.id)
            @test unpublished.first_published_at !== nothing && unpublished.first_published_at == unpublished.last_published_at && unpublished.live
        end
    end
    @testset "test_publish_insufficient_permissions" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_editors_group()
            sa_demote!(u; groups = ["cmstest Editors"])
            @test ap_err(sa_action(c, 4, "publish")) == (403, Dict("detail" => "You do not have permission to publish this page"))
        end
    end
    @testset "test_publish_alias_page" begin
        cms_block() do
            c = Client(); cms_login(c)
            alias = create_alias!(get(objects(Page); slug = "home"); update_slug = "new-home-page")
            @test ap_err(sa_action(c, alias.id, "publish")) ==
                  (400, Dict("message" => "page.save_revision() was called on an alias page. " *
                                          "Revisions are not required for alias pages as they are an exact copy of another page."))
        end
    end
end

@testset "TestUnpublishPageAction" begin
    @testset "test_unpublish_page" begin
        cms_block() do
            c = Client(); cms_login(c)
            @test get(objects(Page); id = 3).live
            @test sa_action(c, 3, "unpublish").status == 200
            @test !get(objects(Page); id = 3).live
        end
    end
    @testset "test_unpublish_page_include_descendants" begin
        cms_block() do
            c = Client(); cms_login(c)
            page = get(objects(Page); slug = "home")
            @test exists(filter(live(get_descendants(page)); locked = false))
            @test sa_action(c, page.id, "unpublish", Dict("recursive" => true)).status == 200
            @test !get(objects(Page); id = page.id).live
            ds = collect(filter(get_descendants(page); locked = false))
            @test !isempty(ds) && all(d -> !d.live, ds)
        end
    end
    @testset "test_unpublish_page_without_including_descendants" begin
        cms_block() do
            c = Client(); cms_login(c)
            page = get(objects(Page); slug = "secret-plans")
            @test exists(filter(live(get_descendants(page)); locked = false))
            @test sa_action(c, page.id, "unpublish", Dict("recursive" => false)).status == 200
            @test !get(objects(Page); id = page.id).live
            @test exists(filter(live(get_descendants(page)); locked = false))
        end
    end
    @testset "test_unpublish_invalid_page_id" begin
        cms_block() do
            c = Client(); cms_login(c)
            @test sa_action(c, 12345, "unpublish").status == 404
        end
    end
    @testset "test_unpublish_page_insufficient_permission" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_demote!(u)
            @test ap_err(sa_action(c, 3, "unpublish")) == (403, Dict("detail" => "You do not have permission to unpublish this page"))
        end
    end
end

@testset "TestMovePageAction" begin
    @testset "test_move_page" begin
        cms_block() do
            c = Client(); cms_login(c)
            @test sa_action(c, 4, "move", Dict("destination_page_id" => 3)).status == 200
        end
    end
    @testset "test_move_page_bad_permissions" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_demote!(u)
            @test ap_err(sa_action(c, 4, "move", Dict("destination_page_id" => 3))) ==
                  (403, Dict("detail" => "You do not have permission to move the page to the target specified."))
        end
    end
    @testset "test_move_page_without_destination_page_id" begin
        cms_block() do
            c = Client(); cms_login(c)
            @test ap_err(sa_action(c, 4, "move")) == (400, Dict("destination_page_id" => ["This field is required."]))
        end
    end
    @testset "an unknown action" begin
        cms_block() do
            c = Client(); cms_login(c)
            @test ap_err(sa_action(c, 4, "frobnicate")) == (404, Dict("message" => "unrecognised action 'frobnicate'"))
            @test get(c, reverse_url("cmsadmin:api:pages:action"; pk = 4, action_name = "move")).status == 405
        end
    end
end

@testset "TestCopyForTranslationAction" begin
    function setup()
        fr = create(Locale; language_code = "fr")
        (specific(page_at("/home/")), spage("/home/events/"), spage("/home/events/christmas/"), fr)
    end
    @testset "test_copy_homepage_for_translation" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            en_homepage, _, _, fr = setup()
            r = sa_action(c, en_homepage.id, "copy_for_translation", Dict("locale" => "fr"))
            @test r.status == 201
            fr_homepage = get(objects(Page); id = ap_json(r)["id"])
            @test fr_homepage.id != en_homepage.id && fr_homepage.locale_id == fr.id && fr_homepage.translation_key == en_homepage.translation_key
            # (at the top level, the language code is added to the slug)
            @test fr_homepage.slug == "home-fr"
            # (a translation is a draft)
            @test !fr_homepage.live && fr_homepage.has_unpublished_changes
        end
    end
    @testset "test_copy_childpage_without_parent" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            _, en_eventindex, _, _ = setup()
            # (the message names the parent, as Wagtail's main branch's CopyPageForTranslationAction; 6.3's didn't)
            @test ap_err(sa_action(c, en_eventindex.id, "copy_for_translation", Dict("locale" => "fr"))) ==
                  (400, Dict("message" => "Parent page 'Welcome to the Wagtail test site!' is not translated."))
        end
    end
    @testset "test_copy_childpage_with_copy_parents" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            en_homepage, en_eventindex, _, fr = setup()
            r = sa_action(c, en_eventindex.id, "copy_for_translation", Dict("locale" => "fr", "copy_parents" => true))
            @test r.status == 201
            fr_eventindex = get(objects(Page); id = ap_json(r)["id"])
            @test fr_eventindex.id != en_eventindex.id && fr_eventindex.locale_id == fr.id
            @test fr_eventindex.translation_key == en_eventindex.translation_key && fr_eventindex.slug == en_eventindex.slug
            # (the homepage is made too)
            fr_homepage = get_parent(fr_eventindex)
            @test fr_homepage.id != en_homepage.id && fr_homepage.locale_id == fr.id
            @test fr_homepage.translation_key == en_homepage.translation_key && fr_homepage.slug == "home-fr"
        end
    end
    @testset "test_copy_for_translation_no_locale" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            en_homepage, _, _, _ = setup()
            @test ap_err(sa_action(c, en_homepage.id, "copy_for_translation")) == (400, Dict("locale" => ["This field is required."]))
        end
    end
    @testset "test_copy_for_translation_unknown_locale" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            en_homepage, _, _, _ = setup()
            @test ap_err(sa_action(c, en_homepage.id, "copy_for_translation", Dict("locale" => "de"))) == (404, Dict("message" => "No Locale matches the given query."))
        end
    end
    @testset "test_translating_latest_non_draft_page_revision" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            _, en_eventindex, en_eventpage, _ = setup()
            old_index_title, old_post_title = en_eventindex.title, en_eventpage.title
            en_eventindex.title = old_index_title * "-77777"
            save_revision!(en_eventindex; log_action = true)
            en_eventpage.title = old_post_title * "-77777"
            save_revision!(en_eventpage; log_action = true)
            r = sa_action(c, en_eventindex.id, "copy_for_translation", Dict("locale" => "fr", "copy_parents" => true, "recursive" => true))
            @test r.status == 201
            fr_of(p) = only(t for t in get_translations(p) if t.locale.language_code == "fr")
            @test fr_of(en_eventindex).title == old_index_title
            @test fr_of(en_eventpage).title == old_post_title
        end
    end
    @testset "test_translating_latest_draft_page_revision" begin
        cms_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            en_homepage, _, _, _ = setup()
            draft_index = add_child!(en_homepage, CT.SimplePage(; title = "Draft Blog", slug = "draft_blog", content = "x", live = false))
            draft_post = add_child!(draft_index, CT.SimplePage(; title = "Draft Blog post", slug = "draft_blog-post", content = "x", live = false))
            new_index_title = draft_index.title * "-77777"
            draft_index.title = new_index_title
            save_revision!(draft_index; log_action = true)
            new_post_title = draft_post.title * "-77777"
            draft_post.title = new_post_title
            save_revision!(draft_post; log_action = true)
            r = sa_action(c, draft_index.id, "copy_for_translation", Dict("locale" => "fr", "copy_parents" => true, "recursive" => true))
            @test r.status == 201
            fr_of(p) = only(t for t in get_translations(p) if t.locale.language_code == "fr")
            @test fr_of(draft_index).title == new_index_title
            @test fr_of(draft_post).title == new_post_title
        end
    end
end

@testset "TestCreatePageAliasAction" begin
    @testset "test_create_alias" begin
        cms_block() do
            c = Client(); cms_login(c)
            about_us = spage("/home/about-us/")
            # (a draft title of its own, which an alias doesn't keep: it has no revisions)
            about_us.draft_title = "Draft title"
            save_page!(about_us; clean = false, update_fields = [:draft_title])
            r = sa_action(c, about_us.id, "create_alias", Dict("update_slug" => "new-about-us"))
            @test r.status == 201
            new = get(objects(Page); id = ap_json(r)["id"])
            @test specific(new) isa CT.SimplePage && new.slug == "new-about-us" && new.draft_title == "About us"
            @test new.id != about_us.id && new.url_path == "/home/new-about-us/" && new.alias_of_id == about_us.id
        end
    end
    @testset "test_create_alias_recursive" begin
        cms_block() do
            c = Client(); cms_login(c)
            events_index = page_at("/home/events/")
            r = sa_action(c, events_index.id, "create_alias", Dict("recursive" => true, "update_slug" => "new-events-index"))
            @test r.status == 201
            new_index = get(objects(Page); id = ap_json(r)["id"])
            old_xmas = first(filter(get_children(events_index); slug = "christmas"))
            new_xmas = first(filter(get_children(new_index); slug = "christmas"))
            @test new_xmas !== nothing && old_xmas !== nothing
            @test new_xmas.url_path == "/home/new-events-index/christmas/" && new_xmas.alias_of_id == old_xmas.id
        end
    end
    @testset "test_create_alias_doesnt_copy_recursively_to_the_same_tree" begin
        cms_block() do
            c = Client(); cms_login(c)
            events_index = page_at("/home/events/")
            @test ap_err(sa_action(c, events_index.id, "create_alias", Dict("recursive" => true, "destination_page_id" => events_index.id))) ==
                  (400, Dict("message" => "You cannot copy a tree branch recursively into itself"))
        end
    end
    @testset "test_create_alias_without_publish_permissions" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            sa_demote!(u)
            @test ap_err(sa_action(c, page_at("/home/events/").id, "create_alias", Dict("recursive" => true, "update_slug" => "new-events-index"))) ==
                  (403, Dict("detail" => "You do not have permission to publish a page at the destination"))
        end
    end
end

@testset "TestRevertToPageRevisionAction" begin
    function setup()
        events = spage("/home/events/")
        first_revision = save_revision!(events)
        events.title = "Evenements"
        publish!(save_revision!(events))
        events, first_revision
    end
    @testset "test_revert_to_page_revision" begin
        cms_block() do
            c = Client(); cms_login(c)
            events, first_revision = setup()
            @test events.title == "Evenements"
            @test sa_action(c, events.id, "revert_to_page_revision", Dict("revision_id" => first_revision.id)).status == 200
            publish!(get(objects(Revision); id = get(objects(Page); id = events.id).latest_revision_id))
            @test get(objects(Page); id = events.id).title == "Events"
        end
    end
    @testset "test_revert_to_page_revision_bad_permissions" begin
        cms_block() do
            c = Client(); u = cms_login(c)
            events, first_revision = setup()
            sa_demote!(u)
            @test ap_err(sa_action(c, events.id, "revert_to_page_revision", Dict("revision_id" => first_revision.id))) ==
                  (403, Dict("detail" => "You do not have permission to edit this page"))
        end
    end
    @testset "test_revert_to_page_revision_without_revision_id" begin
        cms_block() do
            c = Client(); cms_login(c)
            events, _ = setup()
            @test ap_err(sa_action(c, events.id, "revert_to_page_revision")) == (400, Dict("revision_id" => ["This field is required."]))
        end
    end
    @testset "test_revert_to_page_revision_bad_revision_id" begin
        cms_block() do
            c = Client(); cms_login(c)
            events, _ = setup()
            @test events.title == "Evenements"
            @test ap_err(sa_action(c, events.id, "revert_to_page_revision", Dict("revision_id" => 999))) ==
                  (404, Dict("message" => "No Revision matches the given query."))
        end
    end
end

# --- the explorer endpoint (Wagtail's admin API v3, test_explorer.py) ------------------------------------------------------

const SA_EXPLORER_META = Set(["type", "locale", "depth", "status", "live", "has_unpublished_changes", "has_children"])

@testset "TestExplorerPage" begin
    ap_block() do
        c = Client(); cms_login(c)
        @testset "test_basic" begin
            r = sa_explorer(c, 4)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test ap_keys(content) == Set(["page", "translations", "children"])
            page = content["page"]
            @test ap_keys(page) == Set(["id", "title", "admin_display_title", "meta"])
            @test ap_keys(page["meta"]) == union(SA_EXPLORER_META, Set(["parent"]))
            @test page["id"] == 4 && page["title"] == "Events index" && page["admin_display_title"] == "Events index"
            @test page["meta"]["type"] == "demosite.EventIndexPage" && page["meta"]["locale"] == "en" && page["meta"]["depth"] == 3
            @test page["meta"]["status"] == "live" && page["meta"]["live"] === true && page["meta"]["has_unpublished_changes"] === false
            @test page["meta"]["has_children"] === true
            @test page["meta"]["parent"]["id"] == 2 && page["meta"]["parent"]["title"] == "Home page"
            @test page["meta"]["parent"]["meta"] == Dict("type" => "demosite.HomePage")
            @test content["translations"] == []
        end
        @testset "test_top_level_page_has_root_as_parent" begin
            page = ap_json(sa_explorer(c, 2))["page"]
            @test page["meta"]["depth"] == 2 && page["meta"]["parent"]["id"] == 1
        end
        @testset "test_root_page" begin
            r = sa_explorer(c, 1)
            @test r.status == 200
            content = ap_json(r)
            @test content["page"]["id"] == 1 && content["page"]["meta"]["depth"] == 1 && content["page"]["meta"]["parent"] === nothing
            @test content["page"]["meta"]["has_children"] === true && sa_child_ids(content) == [2, 24]
        end
        @testset "test_nonexistent_page" begin
            @test sa_explorer(c, 999).status == 404
        end
        @testset "test_not_logged_in" begin
            url = reverse_url("cmsadmin:api_explorer"; page_id = 2)
            r = get(Client(), url)
            @test r.status == 302 && startswith(Juango.getheader(r, "Location"), "/admin/login/?next=")
        end
    end
end

@testset "TestExplorerChildren" begin
    ap_block() do
        c = Client(); cms_login(c)
        @testset "test_children" begin
            children = ap_json(sa_explorer(c, 2))["children"]
            @test children["count"] == 5 && [p["id"] for p in children["items"]] == [4, 5, 6, 20, 12]
        end
        @testset "test_child_shape" begin
            item = ap_json(sa_explorer(c, 2))["children"]["items"][1]
            @test ap_keys(item) == Set(["id", "title", "admin_display_title", "meta"])
            # (the parent is the explorer's page's only)
            @test ap_keys(item["meta"]) == SA_EXPLORER_META
            @test item["id"] == 4 && item["admin_display_title"] == "Events index" && item["meta"]["depth"] == 3
        end
        @testset "test_has_children" begin
            hc = Dict(i["id"] => i["meta"]["has_children"] for i in ap_json(sa_explorer(c, 2))["children"]["items"])
            @test hc == Dict(4 => true, 5 => true, 6 => true, 20 => true, 12 => false)
        end
        @testset "test_no_children" begin
            @test ap_json(sa_explorer(c, 12))["children"] == Dict("count" => 0, "items" => [])
        end
        @testset "test_construct_explorer_page_queryset_hooks_receive_parent_page" begin
            received = Any[]
            r = with_hook("construct_explorer_page_queryset", (parent, ps, req) -> (push!(received, parent); order_by(ps, "-title"))) do
                sa_explorer(c, 2)
            end
            # (the specific page, as the page listing's)
            @test length(received) == 1 && received[1] isa AP.ApHomePage && received[1].id == 2
            @test sa_child_ids(ap_json(r)) == [6, 20, 4, 12, 5]
        end
        @testset "test_limit_max" begin
            @test sa_explorer(c, 2; limit = 51).status == 422
        end
        @testset "test_not_affected_by_public_api_limit_max" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = 2) do
                r = sa_explorer(c, 2)
                @test r.status == 200 && sa_child_ids(ap_json(r)) == [4, 5, 6, 20, 12]
            end
        end
        @testset "test_invalid_offset" begin
            @test sa_explorer(c, 2; offset = -1).status == 422
        end
    end
    @testset "test_status" begin
        ap_block() do
            c = Client(); cms_login(c)
            save_revision!(specific(get(objects(Page); id = 4)))
            unpublish!(get(objects(Page); id = 5))
            unpublish!(get(objects(Page); id = 6))
            save_revision!(specific(get(objects(Page); id = 6)); approved_go_live_at = timezone_now() + Day(1))
            unpublish!(get(objects(Page); id = 20))
            Juango.update!(filter(objects(Page); id = 20); expired = true)
            st = Dict(i["id"] => (i["meta"]["status"], i["meta"]["live"], i["meta"]["has_unpublished_changes"]) for i in ap_json(sa_explorer(c, 2))["children"]["items"])
            @test st == Dict(4 => ("live + draft", true, true), 5 => ("draft", false, true), 6 => ("scheduled", false, true),
                             20 => ("expired", false, true), 12 => ("live", true, false))
        end
    end
    @testset "test_query_count_does_not_grow_with_children" begin
        ap_block() do
            c = Client(); cms_login(c)
            parent = sa_simple_page(get(objects(Page); id = 2), "Parent")
            for i in 0:1
                sa_simple_page(parent, "Child $i"; live = false)
            end
            function count_q()
                r, n = count_queries(() -> sa_explorer(c, parent.id))
                @test r.status == 200
                n
            end
            count_q()                     # (warm up caches, e.g. site root paths)
            num_queries = count_q()
            for i in 2:9
                sa_simple_page(parent, "Child $i"; live = false)
            end
            @test count_q() == num_queries
        end
    end
    @testset "test_unpublished_and_private_pages_are_included" begin
        ap_block() do
            c = Client(); cms_login(c)
            unpublish!(get(objects(Page); id = 16))
            create(PageViewRestriction; page_id = 18, restriction_type = "password", password = "test")
            @test sa_child_ids(ap_json(sa_explorer(c, 5))) == [16, 18, 19]
        end
    end
    @testset "test_construct_explorer_page_queryset_hooks" begin
        ap_block() do
            c = Client(); cms_login(c)
            movies = sa_simple_page(get(objects(Page); id = 1), "Movies")
            visible = [sa_simple_page(movies, "The Way of the Dragon"), sa_simple_page(movies, "Enter the Dragon"), sa_simple_page(movies, "Dragons Forever")]
            sa_simple_page(movies, "The Hidden Fortress")
            sa_simple_page(movies, "Crouching Tiger, Hidden Dragon")
            content = with_hook("construct_explorer_page_queryset", (parent, ps, req) -> exclude(ps; title__icontains = "hidden")) do
                ap_json(sa_explorer(c, movies.id))
            end
            @test content["children"]["count"] == 3 && sa_child_ids(content) == [p.id for p in visible]
        end
    end
    @testset "test_construct_explorer_page_queryset_hooks_ordering and test_pagination" begin
        ap_block() do
            c = Client(); cms_login(c)
            parent = sa_simple_page(get(objects(Page); id = 2), "Parent")
            children = [sa_simple_page(parent, "Child " * lpad(i, 2, '0')).id for i in 0:54]
            # (test_pagination: 50 by default, as the page listing's)
            content = ap_json(sa_explorer(c, parent.id))
            @test content["children"]["count"] == 55 && sa_child_ids(content) == children[1:50]
            @test sa_child_ids(ap_json(sa_explorer(c, parent.id; offset = 50))) == children[51:end]
            @test sa_child_ids(ap_json(sa_explorer(c, parent.id; limit = 5, offset = 5))) == children[6:10]
            # (the hook's ordering is kept, across pages too)
            first_ids, second_ids = with_hook("construct_explorer_page_queryset", (p, ps, req) -> order_by(ps, "-title")) do
                sa_child_ids(ap_json(sa_explorer(c, parent.id))), sa_child_ids(ap_json(sa_explorer(c, parent.id; offset = 50)))
            end
            rev = reverse(children)
            @test first_ids == rev[1:50] && second_ids == rev[51:end]
        end
    end
end

@testset "TestExplorerTranslations" begin
    function setup()
        french = create(Locale; language_code = "fr")
        homepage = get(objects(Page); id = 2)
        homepage, copy_for_translation(specific(homepage), french)
    end
    @testset "test_translations" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            homepage, french_homepage = setup()
            # (copy_for_translation doesn't copy the children: one for the explorer to go to)
            sa_simple_page(french_homepage, "Accueil enfant")
            @test ap_json(sa_explorer(c, homepage.id))["translations"] == [Dict("id" => french_homepage.id, "locale" => "fr")]
            @test ap_json(sa_explorer(c, french_homepage.id))["translations"] == [Dict("id" => homepage.id, "locale" => "en")]
        end
    end
    @testset "test_translations_without_children_are_excluded and test_root_page_has_no_translations" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            homepage, _ = setup()
            @test ap_json(sa_explorer(c, homepage.id))["translations"] == []
            @test ap_json(sa_explorer(c, 1))["translations"] == []
        end
    end
    @testset "test_i18n_disabled" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            c = Client(); cms_login(c)
            homepage, french_homepage = setup()
            sa_simple_page(french_homepage, "Accueil enfant")
            override_settings(; WAGTAIL_I18N_ENABLED = false) do
                @test ap_json(sa_explorer(c, homepage.id))["translations"] == []
            end
        end
    end
end

@testset "TestExplorerPermissions" begin
    @testset "test_without_page_permissions" begin
        ap_block() do
            c = Client()
            force_login!(c, cms_user("cmstest-other"; access_admin = true))
            @test sa_explorer(c, 2).status == 404
        end
    end
    @testset "test_with_page_permission" begin
        ap_block() do
            c = Client()
            u = cms_user("cmstest-other"; access_admin = true)
            g = create(Juango.Group; name = "cmstest Blog index change_page")
            create(GroupPagePermission; group = g, page_id = 5, permission = get(objects(Juango.Permission); codename = "change_page"))
            Juango.add!(u.groups, g)
            force_login!(c, u)
            # (only the pages below the first common ancestor of those with permissions are explorable)
            @test sa_explorer(c, 1).status == 404
            # (not the page's siblings)
            r = ap_json(sa_explorer(c, 2))
            @test sa_child_ids(r) == [5]
            # (the parent of the explorable root page isn't explorable)
            @test r["page"]["meta"]["parent"] === nothing
            r = ap_json(sa_explorer(c, 5))
            @test r["page"]["meta"]["parent"]["id"] == 2 && sa_child_ids(r) == [16, 18, 19]
            @test sa_explorer(c, 4).status == 404
        end
    end
end

@testset "TestCustomAdminDisplayTitle (explorer)" begin
    ap_block(; demosite = false) do
        c = Client(); cms_login(c)
        events = page_at("/home/events/")
        event_page = add_child!(events, SaTests.SaEventPage(; title = "Saint Patrick", slug = "saint-patrick-2"))
        content = ap_json(sa_explorer(c, event_page.id))
        @test content["page"]["title"] == "Saint Patrick" && content["page"]["admin_display_title"] == "Saint Patrick (single event)"
        items = [i for i in ap_json(sa_explorer(c, events.id))["children"]["items"] if i["id"] == event_page.id]
        @test length(items) == 1 && items[1]["title"] == "Saint Patrick" && items[1]["admin_display_title"] == "Saint Patrick (single event)"
    end
end

# --- Markdown rich text (test_rich_text_markdown.py, test_rich_text_format.py) ---------------------------------------------

@testset "TestDbHtmlToMarkdown" begin
    cms_block() do
        conv(html; resolved = false, features = nothing) = markdown_from_database_format(html; resolved = resolved, features = features)
        image = create(Image; title = "Test image", file = sa_image_file())
        document = create(Document; title = "Test doc", file = UploadedFile("test.txt", Vector{UInt8}("doc-contents")))
        @testset "test_paragraph_blocks_and_styles" begin
            @test conv("<p>Hello <b>bold</b> and <i>italic</i></p><h2>T</h2>") == "Hello **bold** and *italic*\n\n## T\n\n"
        end
        @testset "test_hr" begin
            @test conv("<hr/>") == "---\n\n"
        end
        @testset "test_sup_sub_fall_through_to_inline_html" begin
            # (sup and sub aren't default features: the field must declare them)
            @test occursin("<sup>2</sup>", conv("<p>E = mc<sup>2</sup></p>"; features = ["superscript", "subscript"]))
        end
        @testset "test_sup_sub_dropped_without_feature" begin
            @test conv("<p>E = mc<sup>2</sup></p>") == "E = mc2\n\n"
        end
        @testset "test_external_link" begin
            @test conv("<p><a href=\"https://example.com/\">x</a></p>") == "[x](https://example.com/)\n\n"
        end
        @testset "test_page_link_reference_preserved" begin
            @test conv("<p><a linktype=\"page\" id=\"2\">home</a></p>") == "[home](wagtail://page?id=2)\n\n"
        end
        @testset "test_page_link_dangling_id_preserved_in_db_markdown" begin
            @test conv("<p><a linktype=\"page\" id=\"99999\">gone</a></p>") == "[gone](wagtail://page?id=99999)\n\n"
        end
        @testset "test_page_link_dangling_id_plain_text_in_resolved" begin
            @test conv("<p><a linktype=\"page\" id=\"99999\">gone</a></p>"; resolved = true) == "gone\n\n"
        end
        @testset "test_page_link_resolved_uses_url" begin
            page = get(objects(Page); id = 2)
            @test conv("<p><a linktype=\"page\" id=\"2\">home</a></p>"; resolved = true) == "[home]($(something(page_url(specific(page)), "/")))\n\n"
        end
        @testset "test_document_reference" begin
            html = "<p><a id=\"$(document.id)\" linktype=\"document\">doc</a></p>"
            @test conv(html) == "[doc](wagtail://document?id=$(document.id))\n\n"
        end
        @testset "test_document_reference_resolved_uses_url" begin
            html = "<p><a id=\"$(document.id)\" linktype=\"document\">doc</a></p>"
            @test conv(html; resolved = true) == "[doc]($(JuangoCMS.document_url(document)))\n\n"
        end
        @testset "test_image_reference" begin
            html = "<embed alt=\"pic\" embedtype=\"image\" format=\"left\" id=\"$(image.id)\"/>"
            @test conv(html) == "![pic](wagtail://image?id=$(image.id)&format=left)\n\n"
        end
        @testset "test_image_reference_resolved_uses_rendition_url" begin
            html = "<embed alt=\"pic\" embedtype=\"image\" format=\"left\" id=\"$(image.id)\"/>"
            result = conv(html; resolved = true)
            @test occursin(r"!\[pic\]\(/media/images/.*\)", result) && !occursin("wagtail://", result)
        end
        @testset "test_media_embed_reference" begin
            # (JuangoCMS has no embed finders: an embed's title is never known, as Wagtail's with get_embed failing)
            @test conv("<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>") ==
                  "![https://youtu.be/abc](wagtail://media?url=https%3A%2F%2Fyoutu.be%2Fabc)\n\n"
        end
        @testset "test_media_embed_resolved_is_block_link" begin
            @test conv("<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>"; resolved = true) == "[https://youtu.be/abc](https://youtu.be/abc)\n\n"
        end
        @testset "test_round_trip_db_markdown_stable_after_first_normalisation" begin
            md = "## Hi\n\n- a\n- b\n\n[home](wagtail://page?id=2)\n\n![pic](wagtail://image?id=$(image.id)&format=fullwidth)\n"
            c = MarkdownConverter()
            once = from_database_format(c, to_database_format(c, md); resolved = false)
            twice = from_database_format(c, to_database_format(c, once); resolved = false)
            @test once == twice
        end
        @testset "test_round_trip_db_html_entity_references_exact" begin
            md = "[home](wagtail://page?id=2) and [doc](wagtail://document?id=$(document.id))\n\n![pic](wagtail://image?id=$(image.id)&format=fullwidth)\n"
            c = MarkdownConverter()
            again = to_database_format(c, from_database_format(c, to_database_format(c, md); resolved = false))
            for ref in ("linktype=\"page\" id=\"2\"", "linktype=\"document\" id=\"$(document.id)\"", "embedtype=\"image\"", "id=\"$(image.id)\"")
                @test occursin(ref, again)
            end
        end
        @testset "lists, a list after a paragraph, and quotes without the feature" begin
            @test conv("<ul><li>a</li><li>b</li></ul><ol><li>c</li><li>d</li></ol><p>e</p>") == "- a\n- b\n\n1. c\n2. d\n\ne\n\n"
            @test conv("<blockquote>q</blockquote>") == "q\n\n"
            @test conv("") == ""
        end
    end
end

@testset "TestDbHtmlToMarkdownFormatting" begin
    features = ["bold", "italic", "strikethrough", "link", "h2", "ul", "ol", "blockquote"]
    conv(html; resolved = true) = markdown_from_database_format(html; resolved = resolved, features = features)
    @testset "test_nested_styles" begin
        @test conv("<p><b>bold <i>both</i></b></p>") == "**bold** ***both***\n\n"
    end
    @testset "test_trailing_line_break_dropped" begin
        @test conv("<p><b>a<br/></b><br/></p><p>b</p>") == "**a**\n\nb\n\n"
    end
    round_trip(html) = (c = MarkdownConverter(features); to_database_format(c, from_database_format(c, html; resolved = false)))
    @testset "test_db_markdown_keeps_line_breaks_round_trippable" begin
        @test conv("<p>a<br/>b</p><h2>one<br/>two</h2>"; resolved = false) == "a\nb\n\n## one\ntwo\n\n"
        @test round_trip("<p>a<br/>b</p>") == "<p>a<br/>b</p>"
    end
    @testset "test_consecutive_blockquotes_form_one_quote" begin
        html = "<blockquote>one</blockquote><blockquote>two</blockquote><p>after</p><blockquote>three</blockquote>"
        @test conv(html) == "> one\n>\n> two\n\nafter\n\n> three\n\n"
        @test round_trip(html) == html
    end
end

@testset "TestMarkdownToDbHtml" begin
    conv(md) = to_database_format(MarkdownConverter(), md)
    @testset "test_paragraph_and_basic_blocks" begin
        @test conv("Hello, world!") == "<p>Hello, world!</p>"
        @test conv("# T") == "<h1>T</h1>"
        @test conv("###### T") == "<h6>T</h6>"
        @test conv("##### T") == "<h5>T</h5>"
        @test conv("> quoted") == "<blockquote>quoted</blockquote>"
    end
    @testset "test_inline_styles" begin
        @test conv("**bold** _it_ `c`") == "<p><b>bold</b> <i>it</i> <code>c</code></p>"
        @test conv("E = mc<sup>2</sup> and x<sub>1</sub>") == "<p>E = mc<sup>2</sup> and x<sub>1</sub></p>"
    end
    @testset "test_fenced_code_becomes_pre" begin
        @test conv("```\nimport os\n```") == "<pre>import os</pre>"
    end
    @testset "test_lists" begin
        @test conv("- a\n- b\n\n1. c\n2. d") == "<ul><li>a</li><li>b</li></ul><ol><li>c</li><li>d</li></ol>"
    end
    @testset "test_thematic_break" begin
        @test conv("---") == "<hr/>"
    end
    @testset "test_external_link" begin
        @test conv("[x](https://example.com/)") == "<p><a href=\"https://example.com/\">x</a></p>"
    end
    @testset "test_page_link_reference" begin
        @test conv("[home](wagtail://page?id=3)") == "<p><a linktype=\"page\" id=\"3\">home</a></p>"
    end
    @testset "test_document_link_reference" begin
        @test conv("[pdf](wagtail://document?id=5)") == "<p><a linktype=\"document\" id=\"5\">pdf</a></p>"
    end
    @testset "test_image_reference_standalone" begin
        @test conv("![cute](wagtail://image?id=42&format=left)") == "<embed embedtype=\"image\" format=\"left\" id=\"42\" alt=\"cute\"/>"
    end
    @testset "test_media_embed_reference" begin
        @test conv("![vid](wagtail://media?url=https%3A%2F%2Fyoutu.be%2Fabc)") == "<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>"
    end
    @testset "test_raw_html_is_not_interpreted" begin
        result = conv("<div onclick='x()'>hi</div>")
        @test occursin("hi", result) && occursin("onclick", result)
    end
    @testset "test_unknown_wagtail_kind_degrades_to_dead_link" begin
        result = conv("[x](wagtail://unknown?id=1)")
        @test occursin("<a", result) && !occursin("wagtail://unknown", result)
    end
    @testset "test_malformed_id_raises_parse_error" begin
        e = try conv("[x](wagtail://page?id=notanint)"); nothing catch err; err end
        @test e isa MarkdownParseError && e.line !== nothing && occursin("notanint", sprint(showerror, e))
    end
    @testset "test_wagtail_ref_without_id_raises_parse_error" begin
        @test_throws MarkdownParseError conv("[x](wagtail://page)")
        @test_throws MarkdownParseError conv("[x](wagtail://page?foo=bar)")
        @test_throws MarkdownParseError conv("[x](wagtail://document)")
    end
    @testset "test_empty_url_external_link_still_tolerated" begin
        @test conv("[x]()") == "<p><a href=\"\">x</a></p>"
    end
    # (test_empty_image_format_dropped_and_reported and test_empty_media_url_dropped_and_reported: the empty value is
    # dropped here; the removal reports are tested in cms_richtext_input.jl)
    @testset "test_empty_image_format_dropped" begin
        html = conv("![a](wagtail://image?id=42&format=)")
        @test !occursin("format=\"\"", html) && occursin("embedtype=\"image\"", html)
    end
    @testset "test_empty_media_url_dropped" begin
        @test !occursin("url=\"\"", conv("![a](wagtail://media?url=)"))
    end
    @testset "test_valid_references_still_convert" begin
        @test conv("[home](wagtail://page?id=3)") == "<p><a linktype=\"page\" id=\"3\">home</a></p>"
        @test conv("[pdf](wagtail://document?id=5)") == "<p><a linktype=\"document\" id=\"5\">pdf</a></p>"
        @test conv("![cute](wagtail://image?id=42&format=left)") == "<embed embedtype=\"image\" format=\"left\" id=\"42\" alt=\"cute\"/>"
        @test conv("![vid](wagtail://media?url=https%3A%2F%2Fyoutu.be%2Fabc)") == "<embed embedtype=\"media\" url=\"https://youtu.be/abc\"/>"
    end
    @testset "test_fenced_code_block_newlines" begin
        result = conv("```\nimport os\nprint(1)\n```")
        @test occursin("import os\nprint(1)", result) && occursin("<pre>", result)
    end
    @testset "test_unsupported_constructs_become_text" begin
        @test occursin("[text][ref]", conv("[text][ref]"))
        @test occursin("| a | b |", conv("| a | b |"))
        @test conv("Title\n=====") == "<p>Title<br/>=====</p>"
    end
    @testset "nested lists, strikethrough, escapes and an image in a paragraph (Juango's)" begin
        @test conv("- a\n  - b\n- c") == "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>"
        @test conv("~~gone~~ and \\*not\\*") == "<p><s>gone</s> and *not*</p>"
        @test conv("***both***") == "<p><b><i>both</i></b></p>"
        @test conv("before ![p](wagtail://image?id=1&format=left) after") ==
              "<p>before</p><embed embedtype=\"image\" format=\"left\" id=\"1\" alt=\"p\"/><p>after</p>"
    end
end

@testset "TestMarkdownFormats" begin
    cms_block() do
        resolve = JuangoCMS.resolve_rich_text_format
        @testset "test_resolve_db_markdown_output and test_resolve_markdown_output" begin
            @test resolve("db_markdown") == "db_markdown" && resolve("markdown") == "markdown"
        end
        @testset "test_serialize_db_markdown" begin
            @test serialize_rich_text("<p><a linktype=\"page\" id=\"2\">home</a></p>", "db_markdown") == "[home](wagtail://page?id=2)\n\n"
        end
        @testset "test_serialize_markdown_resolved" begin
            @test serialize_rich_text("<p><a href=\"https://example.com/\">x</a></p>", "markdown") == "[x](https://example.com/)\n\n"
        end
        @testset "test_serialize_none_passthrough" begin
            @test serialize_rich_text(nothing, "markdown"; features = ["h2"]) === nothing
        end
        @testset "test_features_forwarded_to_serializer" begin
            @test occursin("## T", serialize_rich_text("<h2>T</h2>", "db_markdown"; features = ["h2"]))
            @test serialize_rich_text("<h2>T</h2>", "db_markdown"; features = String[]) == "T\n\n"
        end
        @testset "a copied RichTextField's features (field.widget.features, #446)" begin
            f = JuangoCMS.RichTextField(; features = String[])
            g = deepcopy(f)                                              # (as a model copies its fields)
            @test !haskey(JuangoCMS.RICHTEXT_FEATURES, g)
            for fld in (f, g)
                @test JuangoCMS.api_to_representation(JuangoCMS.RichTextFieldSerializer(fld), "<h2>T</h2>",
                                                      (; rich_text_format = "db_markdown")) == "T\n\n"
            end
        end
        @testset "test_setting_validation_accepts_new_formats" begin
            override_settings(; WAGTAILAPI_RICH_TEXT_FORMAT = "markdown") do
                @test JuangoCMS.cms_api_ready() === nothing
            end
        end
        @testset "test_html_expands_entity_references and test_db_html_returns_value_unchanged" begin
            value = "<p><a linktype=\"page\" id=\"3\">Events</a></p>"
            @test serialize_rich_text(value, "db_html") == value
            @test serialize_rich_text(value, "html") == "<p><a href=\"/events/\">Events</a></p>"
        end
    end
end

# --- Juango's own: the listings' queries don't grow with their items (Page.locale, statuses, children, renditions) ------

@testset "listing query counts don't grow with the items" begin
    ap_block() do
        c = Client(); cms_login(c)
        image = create(Image; title = "rz image", file = sa_image_file())
        index = get(objects(Page); id = 5)
        sa_entry(i) = add_child!(index, AP.ApBlogEntryPage(; title = "rz entry $i", slug = "rz-entry-$i", date = Juango.Dates.Date(2026, 1, 1), body = "<p>Entry</p>",
                                                           feed_image_id = image.id))
        sa_entry(0); sa_entry(1)
        function sa_count(f)
            r, n = count_queries(f)
            @test r.status == 200
            n
        end
        public() = ap_get("pages"; type = "demosite.BlogEntryPage", fields = "locale,feed_image,feed_image_thumbnail")
        admin() = sa_get(c, "pages"; type = "demosite.BlogEntryPage", fields = "locale,feed_image_thumbnail")
        thumbs() = sa_get(c, "images")
        for f in (public, admin, thumbs)
            f()                           # (warm up: the renditions are made, the caches filled)
        end
        n_public, n_admin = sa_count(public), sa_count(admin)
        create(Image; title = "rz image 2", file = sa_image_file())
        thumbs()
        n_thumbs = sa_count(thumbs)
        for i in 2:6
            sa_entry(i)
        end
        create(Image; title = "rz image 3", file = sa_image_file()); create(Image; title = "rz image 4", file = sa_image_file())
        for f in (public, admin, thumbs)
            f()
        end
        @testset "the public pages listing (locale, renditions)" begin
            @test sa_count(public) == n_public
            items = ap_json(public())["items"]
            @test all(p -> p["meta"]["locale"] == "en", items)
            @test all(p -> haskey(p["feed_image_thumbnail"], "url"), filter(p -> startswith(p["title"], "rz entry"), items))
        end
        @testset "the admin pages listing (status, children, admin display titles)" begin
            @test sa_count(admin) == n_admin
            items = ap_json(admin())["items"]
            @test all(p -> p["meta"]["status"]["status"] == "live" && p["meta"]["children"]["count"] == 0, filter(p -> startswith(p["title"], "rz entry"), items))
            @test all(p -> p["admin_display_title"] == p["title"], items)
        end
        @testset "the admin images listing (thumbnails)" begin
            @test sa_count(thumbs) == n_thumbs
            @test all(i -> haskey(i["thumbnail"], "url"), filter(i -> startswith(i["title"], "rz image"), ap_json(thumbs())["items"]))
        end
        @testset "the admin listing's children counts" begin
            content = ap_json(sa_get(c, "pages"; child_of = 2, fields = "children"))
            for p in content["items"]
                @test p["meta"]["children"]["count"] == count(child_of(objects(Page), get(objects(Page); id = p["id"])))
            end
        end
    end
end
