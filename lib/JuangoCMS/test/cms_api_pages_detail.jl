# The REST API's pages endpoint, its detail and find views (src/api/, Wagtail's wagtail.api.v2), with the rest of Wagtail's
# wagtail/api/v2/tests/test_pages.py ported (TestPageListing is in cms_api_pages.jl): TestPageDetail, TestPageFind,
# TestPageDetailWithStreamField (on Wagtail's test.json, with testapp's StreamPage), TestPageCacheInvalidation and
# TestPageViewSetSubclassing. Differences, each noted where it is: the image type is "cms.Image"; the Markdown rich
# text formats aren't there (JuangoCMS has no Markdown converter: their names are still in the error message, as
# Wagtail's, and asking for one is a 400); TestAPIDetailQueryCount isn't ported (Juango's queries aren't Django's).
# julia --project=test lib/JuangoCMS/test/cms_api_pages_detail.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(AP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_setup.jl"))

const AP_DETAIL_BODY_HTML = "<p>Read more on the <a linktype=\"page\" id=\"5\">blog index</a>.</p>"

@testset "TestPageDetail" begin
    ap_block() do
        @testset "test_basic" begin
            r = ap_page(16)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == 16
            @test content["meta"] isa AbstractDict
            @test content["meta"]["type"] == "demosite.BlogEntryPage"
            @test content["meta"]["detail_url"] == "http://localhost/api/main/pages/16/"
            @test content["meta"]["html_url"] == "http://localhost/blog-index/blog-post/"
            # (the parent)
            parent = content["meta"]["parent"]
            @test parent isa AbstractDict && ap_keys(parent) == Set(["id", "meta", "title"]) && parent["id"] == 5
            @test ap_keys(parent["meta"]) == Set(["type", "detail_url", "html_url"])
            @test parent["meta"]["type"] == "demosite.BlogIndexPage"
            @test parent["meta"]["detail_url"] == "http://localhost/api/main/pages/5/"
            @test parent["meta"]["html_url"] == "http://localhost/blog-index/"
            # (alias_of: see test_alias_page for an alias)
            @test haskey(content["meta"], "alias_of") && content["meta"]["alias_of"] === nothing
            # (the custom fields)
            @test all(k -> haskey(content, k), ["date", "body", "tags", "feed_image", "related_links", "carousel_items"])
            @test content["date"] == "2013-12-02"
            @test content["tags"] == ["bird", "wagtail"]
            fi = content["feed_image"]
            @test fi isa AbstractDict && ap_keys(fi) == Set(["id", "meta", "title"]) && fi["id"] == 7
            @test ap_keys(fi["meta"]) == Set(["type", "detail_url", "download_url"])
            @test fi["meta"]["type"] == "cms.Image"                          # (Wagtail's wagtailimages.Image)
            @test fi["meta"]["detail_url"] == "http://localhost/api/main/images/7/"
            # (the feed image's thumbnail: ImageRenditionField, its file missing)
            @test content["feed_image_thumbnail"] == Dict("error" => "SourceImageIOError")
            # (the child relations)
            @test content["related_links"] == []
            for item in content["carousel_items"]
                @test ap_keys(item) == AP_CAROUSEL_KEYS
                @test ap_keys(item["meta"]) == Set(["type"])
            end
        end
        @testset "test_meta_parent_id_doesnt_show_root_page" begin
            # (the root page isn't in the site: the home page has no parent)
            @test ap_json(ap_page(2))["meta"]["parent"] === nothing
        end
        @testset "test_field_ordering" begin
            content = ap_json(ap_page(16))
            @test collect(keys(content)) == ["id", "meta", "title", "body", "tags", "date", "feed_image", "feed_image_thumbnail", "carousel_items",
                                             "related_links"]
            @test collect(keys(content["meta"])) == ["type", "detail_url", "html_url", "slug", "show_in_menus", "seo_title", "search_description",
                                                     "first_published_at", "alias_of", "parent"]
        end
        # FIELDS
        @testset "test_remove_fields" begin
            content = ap_json(ap_page(16; fields = "-title"))
            @test "id" in ap_keys(content) && !("title" in ap_keys(content))
        end
        @testset "test_remove_meta_fields" begin
            content = ap_json(ap_page(16; fields = "-html_url"))
            @test "detail_url" in ap_keys(content["meta"]) && !("html_url" in ap_keys(content["meta"]))
        end
        @testset "test_remove_all_meta_fields" begin
            content = ap_json(ap_page(16; fields = "-type,-detail_url,-slug,-first_published_at,-alias_of,-html_url,-search_description,-show_in_menus,-parent,-seo_title"))
            @test "id" in ap_keys(content) && !("meta" in ap_keys(content))
        end
        @testset "test_remove_id_field" begin
            content = ap_json(ap_page(16; fields = "-id"))
            @test "title" in ap_keys(content) && !("id" in ap_keys(content))
        end
        @testset "test_remove_all_fields" begin
            content = ap_json(ap_page(16; fields = "_,id,type"))
            @test ap_keys(content) == Set(["id", "meta"]) && ap_keys(content["meta"]) == Set(["type"])
        end
        @testset "test_nested_fields" begin
            @test ap_keys(ap_json(ap_page(16; fields = "feed_image(width,height)"))["feed_image"]) == Set(["id", "meta", "title", "width", "height"])
        end
        @testset "test_remove_nested_fields" begin
            @test ap_keys(ap_json(ap_page(16; fields = "feed_image(-title)"))["feed_image"]) == Set(["id", "meta"])
        end
        @testset "test_all_nested_fields" begin
            @test ap_keys(ap_json(ap_page(16; fields = "feed_image(*)"))["feed_image"]) == Set(["id", "meta", "title", "width", "height"])
        end
        @testset "test_remove_all_nested_fields" begin
            @test ap_keys(ap_json(ap_page(16; fields = "feed_image(_,id)"))["feed_image"]) == Set(["id"])
        end
        @testset "test_nested_nested_fields" begin
            for item in ap_json(ap_page(16; fields = "carousel_items(image(width,height))"))["carousel_items"]
                # (inline objects show all their fields by default)
                @test ap_keys(item) == AP_CAROUSEL_KEYS
                @test ap_keys(item["image"]) == Set(["id", "meta", "title", "width", "height"])
            end
        end
        @testset "test_fields_child_relation_is_list" begin
            @test ap_json(ap_page(16))["related_links"] isa AbstractVector
        end
        @testset "test_fields_foreign_key" begin
            fi = ap_json(ap_page(16))["feed_image"]
            @test fi isa AbstractDict && ap_keys(fi) == Set(["id", "meta", "title"]) && fi["id"] isa Integer
            @test ap_keys(fi["meta"]) == Set(["type", "detail_url", "download_url"])
            @test fi["meta"]["type"] == "cms.Image"
            @test fi["meta"]["detail_url"] == "http://localhost/api/main/images/$(fi["id"])/"
        end
        @testset "test_star_in_wrong_position_gives_error" begin
            @test ap_err(ap_page(16; fields = "title,*")) == (400, Dict("message" => "fields error: '*' must be in the first position"))
        end
        @testset "test_unknown_nested_fields_give_error" begin
            @test ap_err(ap_page(16; fields = "feed_image(123,title,abc)")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_which_are_not_in_api_fields_gives_error" begin
            @test ap_err(ap_page(16; fields = "path")) == (400, Dict("message" => "unknown fields: path"))
        end
        @testset "test_fields_unknown_field_gives_error" begin
            @test ap_err(ap_page(16; fields = "123,title,abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_remove_unknown_field_gives_error" begin
            @test ap_err(ap_page(16; fields = "-123,-title,-abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_nested_fields_on_non_relational_field_gives_error" begin
            @test ap_err(ap_page(16; fields = "title(foo,bar)")) == (400, Dict("message" => "'title' does not support nested fields"))
        end
        @testset "test_invalid_rich_text_format_gives_error" begin
            @test ap_err(ap_page(16; rich_text_format = "invalid")) ==
                  (400, Dict("message" => "rich_text_format must be one of 'db_html', 'db_markdown', 'html', 'markdown', got 'invalid'"))
        end
        @testset "rich_text_format markdown (not in Wagtail's tests: JuangoCMS has no Markdown converter)" begin
            s, c = ap_err(ap_page(16; fields = "body", rich_text_format = "markdown"))
            @test s == 400 && occursin("markdown", c["message"])
        end
    end
    @testset "test_null_foreign_key" begin
        ap_block() do
            Juango.update!(filter(objects(AP.ApBlogEntryPage); id = 16); feed_image_id = nothing)
            content = ap_json(ap_page(16))
            @test haskey(content, "related_links") && content["feed_image"] === nothing
        end
    end
    @testset "test_page_with_missing_page_model" begin
        ap_block() do
            # (a content type of no model, given to a BlogEntryPage)
            ct = create(Juango.ContentType; app_label = "tests", model = "missingpage")
            Juango.update!(filter(objects(Page); id = 16); content_type_id = ct.id)
            @test ap_page(16).status == 200
        end
    end
    @testset "test_alias_page" begin
        ap_block() do
            original = specific(get(objects(Page); id = 16))
            alias = create_alias!(original; update_slug = "new-slug")
            r = ap_page(alias.id)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["type"] == "demosite.BlogEntryPage"
            @test content["meta"]["html_url"] == "http://localhost/blog-index/new-slug/"
            a = content["meta"]["alias_of"]
            @test a isa AbstractDict && ap_keys(a) == Set(["id", "meta", "title"]) && a["id"] == 16
            @test ap_keys(a["meta"]) == Set(["type", "detail_url", "html_url"])
            @test a["meta"]["type"] == "demosite.BlogEntryPage"
            @test a["meta"]["detail_url"] == "http://localhost/api/main/pages/16/"
            @test a["meta"]["html_url"] == "http://localhost/blog-index/blog-post/"
        end
    end
    @testset "test_default_fields_with_i18n_enabled" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            @test "locale" in ap_keys(ap_json(ap_page(16))["meta"])
        end
    end
    @testset "test_form_fields_on_form_page" begin
        # (form_fields, declared in the page type's api_fields, show its form fields; the form page type is cms_setup.jl's,
        # so the type is "cmstests.FormField", not Wagtail's "demosite.FormField")
        ap_block() do
            form_page = add_child!(ap_homepage(), CT.FormPage(; title = "Contact us"))
            field_1 = create(CT.FormField; page_id = form_page.id, sort_order = 1, label = "email", field_type = "email")
            field_2 = create(CT.FormField; page_id = form_page.id, sort_order = 2, label = "message", field_type = "multiline", required = true,
                             help_text = "<em>please</em> be polite")
            content = ap_json(ap_page(form_page.id; fields = "form_fields"))
            @test content["form_fields"] == [
                Dict("id" => field_1.id, "clean_name" => "email", "meta" => Dict("type" => "cmstests.FormField"), "label" => "email",
                     "help_text" => "", "required" => true, "field_type" => "email", "choices" => "", "default_value" => ""),
                Dict("id" => field_2.id, "clean_name" => "message", "meta" => Dict("type" => "cmstests.FormField"), "label" => "message",
                     "help_text" => "<em>please</em> be polite", "required" => true, "field_type" => "multiline", "choices" => "",
                     "default_value" => "")]
        end
    end
    @testset "rich text formats" begin
        ap_block() do
            Juango.update!(filter(objects(AP.ApBlogEntryPage); id = 16); body = AP_DETAIL_BODY_HTML)
            @testset "test_rich_text_format_defaults_to_db_html" begin
                @test ap_json(ap_page(16; fields = "body"))["body"] == AP_DETAIL_BODY_HTML
            end
            @testset "test_rich_text_format_html_expands_entity_references" begin
                body = ap_json(ap_page(16; fields = "body", rich_text_format = "html"))["body"]
                @test occursin("/blog-index/", body) && !occursin("linktype=", body)
            end
            @testset "test_rich_text_format_project_setting" begin
                override_settings(; WAGTAILAPI_RICH_TEXT_FORMAT = "html") do
                    @test occursin("/blog-index/", ap_json(ap_page(16; fields = "body"))["body"])
                end
            end
            @testset "test_rich_text_format_query_parameter_overrides_setting" begin
                override_settings(; WAGTAILAPI_RICH_TEXT_FORMAT = "html") do
                    @test ap_json(ap_page(16; fields = "body", rich_text_format = "db_html"))["body"] == AP_DETAIL_BODY_HTML
                end
            end
        end
    end
end

@testset "TestPageFind" begin
    ap_block() do
        detail(id) = "http://localhost" * reverse_url("wagtailapi_v2:pages:detail"; pk = id)
        @testset "test_without_parameters" begin
            r = ap_find()
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
        @testset "test_find_by_id" begin
            @test ap_redirects(ap_find(id = 5), detail(5))
        end
        @testset "test_find_by_id_nonexistent" begin
            r = ap_find(id = 1234)
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
        @testset "test_find_by_html_path" begin
            @test ap_redirects(ap_find(html_path = "/events-index/event-1/"), detail(8))
        end
        @testset "test_find_by_html_path_with_start_and_end_slashes_removed" begin
            @test ap_redirects(ap_find(html_path = "events-index/event-1"), detail(8))
        end
        @testset "test_find_by_html_path_with_fields" begin
            @test ap_redirects(ap_find(html_path = "/events-index/event-1/", fields = "_,id,type"), detail(8) * "?fields=_,id,type")
        end
        @testset "test_find_by_html_path_nonexistent" begin
            r = ap_find(html_path = "/foo")
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
        @testset "test_find_by_html_path_takes_precedence_over_id" begin
            @test ap_redirects(ap_find(id = 1234, html_path = "/events-index/event-1/"), detail(8))
        end
        @testset "test_find_by_id_with_page_in_default_site" begin
            # (id 8 is in the default site's tree: found without ?site= and with the default site's, not with another's)
            @test ap_redirects(ap_find(id = 8), detail(8))
            @test ap_redirects(ap_find(id = 8, site = "localhost:80"), detail(8) * "?site=localhost%3A80")
            r = ap_find(id = 8, site = "localhost:8001")
            @test r.status == 404 && ap_json(r) == Dict("message" => "not found")
        end
        @testset "test_find_by_id_with_page_in_non_default_site" begin
            # (id 24 is in another site's tree: not found from the request's site, found with ?site=)
            r = ap_find(id = 24)
            @test r.status == 404 && ap_json(r) == Dict("message" => "not found")
            @test ap_redirects(ap_find(id = 24, site = "localhost:8001"), detail(24) * "?site=localhost%3A8001")
        end
        @testset "test_find_by_html_path_with_page_in_default_site" begin
            @test ap_redirects(ap_find(html_path = "/events-index/event-1/"), detail(8))
            @test ap_redirects(ap_find(html_path = "/events-index/event-1/", site = "localhost:80"), detail(8) * "?site=localhost%3A80")
            r = ap_find(html_path = "/events-index/event-1/", site = "localhost:8001")
            @test r.status == 404 && ap_json(r) == Dict("message" => "not found")
        end
    end
    @testset "test_find_by_html_path_matching_only_in_site_param_tree" begin
        ap_block() do
            # (a site and a page whose html_path is only in its tree, not in the tree of the request's site)
            root = get(objects(Page); id = 1)
            new_site_root = add_child!(root, AP.ApHomePage(; title = "New site root", slug = "new-site-root"))
            new_site = create(JuangoCMS.Site; hostname = "othersite.new", port = 80, root_page_id = new_site_root.id)
            JuangoCMS.clear_site_root_paths_cache!()
            add_child!(new_site_root, AP.ApStandardIndexPage(; title = "Only on new site", slug = "only-on-new-site", live = true))
            r = ap_find(html_path = "/only-on-new-site/")
            @test r.status == 404 && ap_json(r) == Dict("message" => "not found")
            # (as Wagtail's: the path is routed through the request's site only, so ?site= doesn't find it either)
            r = ap_find(html_path = "/only-on-new-site/", site = new_site.hostname)
            @test r.status == 404 && ap_json(r) == Dict("message" => "not found")
        end
    end
end

@testset "TestPageDetailWithStreamField" begin
    # (Wagtail's test.json: cms_block's fixture, its home page /home/)
    ap_block(; demosite = false) do
        homepage = get(objects(Page); url_path = "/home/")
        make_stream_page(body) = add_child!(homepage, AP.ApStreamPage(; title = "stream page", slug = "stream-page", body = body))
        @testset "test_can_fetch_streamfield_content" begin
            stream_page = make_stream_page("[{\"type\": \"text\", \"value\": \"foo\"}]")
            r = get(Client(), reverse_url("wagtailapi_v2:pages:detail"; pk = stream_page.id))
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == stream_page.id
            @test length(content["body"]) == 1
            @test content["body"][1]["type"] == "text" && content["body"][1]["value"] == "foo"
            @test !isempty(something(content["body"][1]["id"], ""))
            delete_page!(stream_page)
        end
        @testset "test_image_chooser_block" begin
            stream_page = make_stream_page("[{\"type\": \"image\", \"value\": 1}]")
            content = ap_json(get(Client(), reverse_url("wagtailapi_v2:pages:detail"; pk = stream_page.id)))
            # (a foreign key in a StreamField isn't made a dictionary)
            @test content["body"][1]["type"] == "image" && content["body"][1]["value"] == 1
            delete_page!(stream_page)
        end
        @testset "test_image_chooser_block_with_custom_get_api_representation" begin
            stream_page = make_stream_page("[{\"type\": \"image\", \"value\": 1}]")
            content = ap_json(get(Client(), reverse_url("wagtailapi_v2:pages:detail"; pk = stream_page.id) * "?extended=1"))
            # (the custom get_api_representation gives the image's id and title)
            @test content["body"][1]["type"] == "image"
            @test content["body"][1]["value"] == Dict("id" => 1, "title" => "A missing image")
            delete_page!(stream_page)
        end
        @testset "test_image_block" begin
            stream_page = make_stream_page("[{\"type\": \"image_with_alt\", \"value\": {\"image\": 1, \"alt_text\": \"Some alt text\", \"decorative\": false}}]")
            content = ap_json(get(Client(), reverse_url("wagtailapi_v2:pages:detail"; pk = stream_page.id)))
            @test content["body"][1]["type"] == "image_with_alt"
            @test content["body"][1]["value"]["image"] == 1 && content["body"][1]["value"]["alt_text"] == "Some alt text"
            delete_page!(stream_page)
        end
    end
end

@testset "TestPageCacheInvalidation" begin
    # (Wagtail mocks HTTPBackend.purge; here MockBackend's PURGED_URLS, the API's signal handlers registered)
    @testset "test_republish_page_purges" begin
        ap_block() do
            purged = ap_purges() do
                publish!(save_revision!(specific(get(objects(Page); id = 2))))
            end
            @test "http://api.example.com/api/main/pages/2/" in purged
        end
    end
    @testset "test_unpublish_page_purges" begin
        ap_block() do
            purged = ap_purges() do
                unpublish!(get(objects(Page); id = 2))
            end
            @test "http://api.example.com/api/main/pages/2/" in purged
        end
    end
    @testset "test_delete_page_purges" begin
        ap_block() do
            purged = ap_purges() do
                delete_page!(get(objects(Page); id = 16))
            end
            @test "http://api.example.com/api/main/pages/16/" in purged
        end
    end
    @testset "test_save_draft_doesnt_purge" begin
        ap_block() do
            purged = ap_purges() do
                save_revision!(specific(get(objects(Page); id = 2)))
            end
            @test isempty(purged)
        end
    end
end

@testset "TestPageViewSetSubclassing" begin
    # (an endpoint of another page model: its queryset is of that model)
    ap_block() do
        view = APIView{AP.ApBlogEntryPagesAPIViewSet}(cms_request("/"), AP_ROUTER, :listing_view)
        @test Juango.model_of(Juango.get_queryset(view)) === AP.ApBlogEntryPage
    end
end
