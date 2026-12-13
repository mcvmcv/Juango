# The REST API's pages endpoint (src/api/, Wagtail's wagtail.api.v2), with Wagtail's wagtail/api/v2/tests/test_pages.py
# ported: its test classes are the testsets, their test methods the inner ones, on the demosite fixture (cms_api_setup.jl).
# Tests that don't change the data share one block. Differences, each noted where it is: the image type is "cms.Image"
# (Wagtail's "wagtailimages.Image"); Markdown rich text formats aren't there (JuangoCMS has no Markdown converter);
# TestAPIDetailQueryCount isn't ported (Juango's queries aren't Django's: no fixed count to compare).
# TestPageDetail, TestPageFind, the StreamField and cache tests are in cms_api_pages_detail.jl; the parsers' tests
# (tests.py) in cms_api_images.jl.
# julia --project=test lib/JuangoCMS/test/cms_api_pages.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(AP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_setup.jl"))

const AP_LISTING_META = Set(["type", "detail_url", "html_url", "slug", "first_published_at"])

@testset "TestPageListing" begin
    ap_block() do
        # BASIC TESTS
        @testset "test_basic" begin
            r = ap_pages()
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"] isa AbstractDict
            @test content["meta"]["total_count"] isa Integer && content["meta"]["total_count"] == ap_total_page_count()
            @test content["items"] isa AbstractVector
            @test all(p -> p["meta"] isa AbstractDict && ap_keys(p["meta"]) == AP_LISTING_META, content["items"])
        end
        @testset "test_page_listing_with_missing_page_model" begin
            # (a content type of no model, then the page given it: rolled back after)
            Juango.atomic() do
                ct = create(Juango.ContentType; app_label = "tests", model = "missingpage")
                Juango.update!(filter(objects(Page); id = 16); content_type_id = ct.id)
                @test ap_pages().status == 200
                Juango.set_rollback!(true)
            end
        end
        # TYPE FILTER
        @testset "test_type_filter_items_are_all_blog_entries" begin
            content = ap_json(ap_pages(type = "demosite.BlogEntryPage"))
            for page in content["items"]
                @test page["meta"]["type"] == "demosite.BlogEntryPage"
                @test ap_keys(page) == Set(["id", "meta", "title"])           # (no specific fields by default)
            end
        end
        @testset "test_type_filter_total_count" begin
            @test ap_json(ap_pages(type = "demosite.BlogEntryPage"))["meta"]["total_count"] == 3
        end
        @testset "test_type_filter_multiple" begin
            content = ap_json(ap_pages(type = "demosite.BlogEntryPage,demosite.EventPage"))
            types = [p["meta"]["type"] for p in content["items"]]
            @test all(t -> t in ("demosite.BlogEntryPage", "demosite.EventPage"), types)
            @test all(p -> ap_keys(p) == Set(["id", "meta", "title"]), content["items"])
            @test "demosite.BlogEntryPage" in types && "demosite.EventPage" in types
        end
        @testset "test_non_existent_type_gives_error" begin
            @test ap_err(ap_pages(type = "demosite.IDontExist")) == (400, Dict("message" => "type doesn't exist"))
        end
        @testset "test_non_page_type_gives_error" begin
            # (Juango's user model is juango.User)
            @test ap_err(ap_pages(type = Juango.model_label(Juango.get_user_model()))) == (400, Dict("message" => "type doesn't exist"))
        end
        # FIELDS
        @testset "test_fields_default" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title"]) && ap_keys(page["meta"]) == AP_LISTING_META
            end
        end
        @testset "test_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "title,date,feed_image"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "date", "feed_image"])
            end
        end
        @testset "test_remove_fields" begin
            @test all(p -> ap_keys(p) == Set(["id", "meta"]), ap_json(ap_pages(fields = "-title"))["items"])
        end
        @testset "test_remove_meta_fields" begin
            for page in ap_json(ap_pages(fields = "-html_url"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title"])
                @test ap_keys(page["meta"]) == Set(["type", "detail_url", "slug", "first_published_at"])
            end
        end
        @testset "test_remove_all_meta_fields" begin
            items = ap_json(ap_pages(fields = "-type,-detail_url,-slug,-first_published_at,-html_url"))["items"]
            @test all(p -> ap_keys(p) == Set(["id", "title"]), items)
        end
        @testset "test_remove_id_field" begin
            @test all(p -> ap_keys(p) == Set(["meta", "title"]), ap_json(ap_pages(fields = "-id"))["items"])
        end
        @testset "test_all_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "*"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "date", "related_links", "tags", "carousel_items", "body", "feed_image",
                                            "feed_image_thumbnail"])
                @test ap_keys(page["meta"]) == Set(["type", "detail_url", "show_in_menus", "first_published_at", "alias_of", "seo_title", "slug",
                                                    "html_url", "search_description", "locale"])
            end
        end
        @testset "test_all_fields_then_remove_something" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "*,-title,-date,-seo_title"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "related_links", "tags", "carousel_items", "body", "feed_image", "feed_image_thumbnail"])
                @test ap_keys(page["meta"]) == Set(["type", "detail_url", "show_in_menus", "first_published_at", "alias_of", "slug", "html_url",
                                                    "search_description", "locale"])
            end
        end
        @testset "test_remove_all_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "_,id,type"))["items"]
                @test ap_keys(page) == Set(["id", "meta"]) && ap_keys(page["meta"]) == Set(["type"])
            end
        end
        @testset "test_nested_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "feed_image(width,height)"))["items"]
                @test ap_keys(page["feed_image"]) == Set(["id", "meta", "title", "width", "height"])
            end
        end
        @testset "test_remove_nested_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "feed_image(-title)"))["items"]
                @test ap_keys(page["feed_image"]) == Set(["id", "meta"])
            end
        end
        @testset "test_all_nested_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "feed_image(*)"))["items"]
                @test ap_keys(page["feed_image"]) == Set(["id", "meta", "title", "width", "height"])
            end
        end
        @testset "test_remove_all_nested_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "feed_image(_,id)"))["items"]
                @test ap_keys(page["feed_image"]) == Set(["id"])
            end
        end
        @testset "test_nested_nested_fields" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "carousel_items(image(width,height))"))["items"]
                for item in page["carousel_items"]
                    # (inline objects show all their fields by default)
                    @test ap_keys(item) == AP_CAROUSEL_KEYS
                    @test ap_keys(item["image"]) == Set(["id", "meta", "title", "width", "height"])
                end
            end
        end
        @testset "test_fields_child_relation" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "title,related_links"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "title", "related_links"]) && page["related_links"] isa AbstractVector
            end
        end
        @testset "test_fields_foreign_key" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "title,date,feed_image"))["items"]
                fi = page["feed_image"]
                fi === nothing && continue
                @test fi isa AbstractDict && ap_keys(fi) == Set(["id", "meta", "title"]) && fi["id"] isa Integer
                @test ap_keys(fi["meta"]) == Set(["type", "detail_url", "download_url"])
                @test fi["meta"]["type"] == "cms.Image"                       # (Wagtail's wagtailimages.Image)
                @test fi["meta"]["detail_url"] == "http://localhost/api/main/images/$(fi["id"])/"
            end
        end
        @testset "test_fields_tags" begin
            for page in ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "tags"))["items"]
                @test ap_keys(page) == Set(["id", "meta", "tags", "title"]) && page["tags"] isa AbstractVector
            end
        end
        @testset "test_fields_ordering" begin
            content = ap_json(ap_pages(type = "demosite.BlogEntryPage", fields = "date,title,feed_image,related_links"))
            @test collect(keys(content["items"][1])) == ["id", "meta", "title", "date", "feed_image", "related_links"]
        end
        @testset "test_star_in_wrong_position_gives_error" begin
            @test ap_err(ap_pages(fields = "title,*")) == (400, Dict("message" => "fields error: '*' must be in the first position"))
        end
        @testset "test_unknown_nested_fields_give_error" begin
            @test ap_err(ap_pages(type = "demosite.BlogEntryPage", fields = "feed_image(123,title,abc)")) ==
                  (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_parent_field_gives_error" begin
            # (parent isn't allowed in listings)
            @test ap_err(ap_pages(fields = "parent")) == (400, Dict("message" => "unknown fields: parent"))
        end
        @testset "test_fields_without_type_gives_error" begin
            @test ap_err(ap_pages(fields = "title,related_links")) == (400, Dict("message" => "unknown fields: related_links"))
        end
        @testset "test_fields_which_are_not_in_api_fields_gives_error" begin
            @test ap_err(ap_pages(fields = "path")) == (400, Dict("message" => "unknown fields: path"))
        end
        @testset "test_fields_unknown_field_gives_error" begin
            @test ap_err(ap_pages(fields = "123,title,abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_remove_unknown_field_gives_error" begin
            @test ap_err(ap_pages(fields = "-123,-title,-abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_nested_fields_on_non_relational_field_gives_error" begin
            @test ap_err(ap_pages(type = "demosite.BlogEntryPage", fields = "title(foo,bar)")) ==
                  (400, Dict("message" => "'title' does not support nested fields"))
        end
        # FILTERING
        @testset "test_filtering_exact_filter" begin
            @test ap_ids(ap_json(ap_pages(title = "Home page"))) == [2]
        end
        @testset "test_filtering_exact_filter_on_specific_field" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", date = "2013-12-02"))) == [16]
        end
        @testset "test_filtering_on_id" begin
            @test ap_ids(ap_json(ap_pages(id = 16))) == [16]
        end
        @testset "test_filtering_on_foreign_key" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.contactpage", feed_image = 7))) == [12]
        end
        @testset "test_filtering_on_boolean" begin
            @test ap_ids(ap_json(ap_pages(show_in_menus = "false"))) == [8, 9, 16, 18, 19, 17]
        end
        @testset "test_filtering_doesnt_work_on_specific_fields_without_type" begin
            @test ap_err(ap_pages(date = "2013-12-02")) == (400, Dict("message" => "query parameter is not an operation or a recognised field: date"))
        end
        @testset "test_filtering_tags" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", tags = "wagtail"))) == [16, 18]
        end
        @testset "test_filtering_multiple_tags" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", tags = "wagtail,bird"))) == [16]
        end
        @testset "test_filtering_unknown_field_gives_error" begin
            @test ap_err(ap_pages(not_a_field = "abc")) ==
                  (400, Dict("message" => "query parameter is not an operation or a recognised field: not_a_field"))
        end
        @testset "test_filtering_id_int_validation" begin
            @test ap_err(ap_pages(id = "abc")) ==
                  (400, Dict("message" => "field filter error. 'abc' is not a valid value for id (invalid literal for int() with base 10: 'abc')"))
        end
        @testset "test_filtering_foreign_key_int_validation" begin
            s, c = ap_err(ap_pages(type = "demosite.contactpage", feed_image = "abc"))
            @test s == 400 && c["message"][1:61] == "field filter error. 'abc' is not a valid value for feed_image"
        end
        @testset "test_filtering_boolean_validation" begin
            @test ap_err(ap_pages(show_in_menus = "abc")) ==
                  (400, Dict("message" => "field filter error. 'abc' is not a valid value for show_in_menus (expected 'true' or 'false', got 'abc')"))
        end
        @testset "test_slug_field_containing_null_bytes_gives_error" begin
            @test ap_err(ap_pages(slug = "\0")) == (400, Dict("message" => "field filter error. null characters are not allowed for slug"))
        end
        # CHILD OF FILTER
        @testset "test_child_of_filter" begin
            @test ap_ids(ap_json(ap_pages(child_of = 5))) == [16, 18, 19]
        end
        @testset "test_child_of_root" begin
            # ("root" is the children of the current site's home page)
            @test ap_ids(ap_json(ap_pages(child_of = "root"))) == [4, 5, 6, 20, 12]
        end
        @testset "test_child_of_with_type" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.EventPage", child_of = 5))) == []
        end
        @testset "test_child_of_unknown_page_gives_error" begin
            @test ap_err(ap_pages(child_of = 1000)) == (400, Dict("message" => "parent page doesn't exist"))
        end
        @testset "test_child_of_not_integer_gives_error" begin
            @test ap_err(ap_pages(child_of = "abc")) == (400, Dict("message" => "child_of must be a positive integer"))
        end
        @testset "test_child_of_page_thats_not_in_same_site_gives_error" begin
            # (the root page is in no site, so it's as if it weren't there)
            @test ap_err(ap_pages(child_of = 1)) == (400, Dict("message" => "parent page doesn't exist"))
        end
        # ANCESTOR OF FILTER
        @testset "test_ancestor_of_filter" begin
            @test ap_ids(ap_json(ap_pages(ancestor_of = 10))) == [2, 6]
        end
        @testset "test_ancestor_of_with_type" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.eventindexpage", ancestor_of = 8))) == [4]
        end
        @testset "test_ancestor_of_unknown_page_gives_error" begin
            @test ap_err(ap_pages(ancestor_of = 1000)) == (400, Dict("message" => "descendant page doesn't exist"))
        end
        @testset "test_ancestor_of_not_integer_gives_error" begin
            @test ap_err(ap_pages(ancestor_of = "abc")) == (400, Dict("message" => "ancestor_of must be a positive integer"))
        end
        @testset "test_ancestor_of_home_page_ignores_root" begin
            @test ap_ids(ap_json(ap_pages(ancestor_of = 2))) == []
        end
        # DESCENDANT OF FILTER
        @testset "test_descendant_of_filter" begin
            @test ap_ids(ap_json(ap_pages(descendant_of = 6))) == [10, 15, 17, 21, 22, 23]
        end
        @testset "test_descendant_of_root" begin
            # ("root" is the descendants of the current site's home page: every page but the home page)
            @test ap_ids(ap_json(ap_pages(descendant_of = "root"))) == [4, 8, 9, 5, 16, 18, 19, 6, 10, 15, 17, 21, 22, 23, 20, 13, 14, 12]
        end
        @testset "test_descendant_of_with_type" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.eventindexpage", descendant_of = 2))) == [4]
        end
        @testset "test_descendant_of_unknown_page_gives_error" begin
            @test ap_err(ap_pages(descendant_of = 1000)) == (400, Dict("message" => "ancestor page doesn't exist"))
        end
        @testset "test_descendant_of_not_integer_gives_error" begin
            @test ap_err(ap_pages(descendant_of = "abc")) == (400, Dict("message" => "descendant_of must be a positive integer"))
        end
        @testset "test_descendant_of_page_thats_not_in_same_site_gives_error" begin
            @test ap_err(ap_pages(descendant_of = 1)) == (400, Dict("message" => "ancestor page doesn't exist"))
        end
        @testset "test_descendant_of_when_filtering_by_child_of_gives_error" begin
            @test ap_err(ap_pages(descendant_of = 6, child_of = 5)) ==
                  (400, Dict("message" => "filtering by descendant_of with child_of is not supported"))
        end
        # SITE FILTER
        @testset "test_site_filter_nonexistent_site_gives_error" begin
            @test ap_err(ap_pages(site = "not-a-site")) == (404, Dict("message" => "No Site matches the given query."))
        end
        @testset "test_site_filter_same_hostname_returns_error" begin
            @test ap_json(ap_pages(site = "localhost")) ==
                  Dict("message" => "Your query returned multiple sites. Try adding a port number to your site filter.")
        end
        @testset "test_site_filter" begin
            @test ap_ids(ap_json(ap_pages(site = "localhost:8001"))) == [24, 25]
        end
        # ORDERING
        @testset "test_ordering_default" begin
            @test ap_ids(ap_json(ap_pages())) == [2, 4, 8, 9, 5, 16, 18, 19, 6, 10, 15, 17, 21, 22, 23, 20, 13, 14, 12]
        end
        @testset "test_ordering_by_title" begin
            @test ap_ids(ap_json(ap_pages(order = "title"))) == [21, 22, 19, 23, 5, 16, 18, 12, 14, 8, 9, 4, 2, 13, 20, 17, 6, 10, 15]
        end
        @testset "test_ordering_by_title_backwards" begin
            @test ap_ids(ap_json(ap_pages(order = "-title"))) == [15, 10, 6, 17, 20, 13, 2, 4, 9, 8, 14, 12, 18, 16, 5, 23, 19, 22, 21]
        end
        @testset "test_ordering_by_random" begin
            # (two random orders of 19 pages: the same by chance once in 19!, as Wagtail's)
            @test ap_ids(ap_json(ap_pages(order = "random"))) != ap_ids(ap_json(ap_pages(order = "random")))
        end
        @testset "test_ordering_by_random_backwards_gives_error" begin
            @test ap_err(ap_pages(order = "-random")) == (400, Dict("message" => "cannot order by '-random' (unknown field)"))
        end
        @testset "test_ordering_by_random_with_offset_gives_error" begin
            @test ap_err(ap_pages(order = "random", offset = 10)) == (400, Dict("message" => "random ordering with offset is not supported"))
        end
        @testset "test_ordering_default_with_type" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage"))) == [16, 18, 19]
        end
        @testset "test_ordering_by_title_with_type" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", order = "title"))) == [19, 16, 18]
        end
        @testset "test_ordering_by_specific_field_with_type" begin
            @test ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", order = "date"))) == [16, 18, 19]
        end
        @testset "test_ordering_by_unknown_field_gives_error" begin
            @test ap_err(ap_pages(order = "not_a_field")) == (400, Dict("message" => "cannot order by 'not_a_field' (unknown field)"))
        end
        @testset "test_random_ordering_with_unknown_field_gives_error" begin
            @test ap_err(ap_pages(order = "random,id")) == (400, Dict("message" => "random ordering cannot be combined with other fields"))
        end
        @testset "test_ordering_by_id_and_slug" begin
            @test ap_ids(ap_json(ap_pages(order = "id,slug")))[1:15] == [2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 15, 16, 17, 18, 19]
        end
        @testset "test_ordering_by_title_and_id_backwards" begin
            @test ap_ids(ap_json(ap_pages(order = "title,-id")))[1:5] == [21, 22, 19, 23, 5]
        end
        # LIMIT
        @testset "test_limit_only_two_items_returned" begin
            @test length(ap_json(ap_pages(limit = 2))["items"]) == 2
        end
        @testset "test_limit_total_count" begin
            @test ap_json(ap_pages(limit = 2))["meta"]["total_count"] == ap_total_page_count()
        end
        @testset "test_limit_not_integer_gives_error" begin
            @test ap_err(ap_pages(limit = "abc")) == (400, Dict("message" => "limit must be a positive integer"))
        end
        @testset "test_limit_too_high_gives_error" begin
            @test ap_err(ap_pages(limit = 1000)) == (400, Dict("message" => "limit cannot be higher than 20"))
        end
        @testset "test_limit_max_none_gives_no_errors" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = nothing) do
                r = ap_pages(limit = 1000000)
                @test r.status == 200 && length(ap_json(r)["items"]) == ap_total_page_count()
            end
        end
        @testset "test_limit_maximum_can_be_changed" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = 10) do
                @test ap_err(ap_pages(limit = 20)) == (400, Dict("message" => "limit cannot be higher than 10"))
            end
        end
        @testset "test_limit_default_changes_with_max" begin
            # (the default limit is 20; a lower WAGTAILAPI_LIMIT_MAX lowers it)
            override_settings(; WAGTAILAPI_LIMIT_MAX = 2) do
                @test length(ap_json(ap_pages())["items"]) == 2
            end
        end
        # OFFSET
        @testset "test_offset_5_usually_appears_5th_in_list" begin
            @test findfirst(==(5), ap_ids(ap_json(ap_pages()))) == 5
        end
        @testset "test_offset_5_moves_after_offset" begin
            @test findfirst(==(5), ap_ids(ap_json(ap_pages(offset = 4)))) == 1
        end
        @testset "test_offset_total_count" begin
            @test ap_json(ap_pages(offset = 10))["meta"]["total_count"] == ap_total_page_count()
        end
        @testset "test_offset_not_integer_gives_error" begin
            @test ap_err(ap_pages(offset = "abc")) == (400, Dict("message" => "offset must be a positive integer"))
        end
        # REGRESSION TESTS
        @testset "test_issue_10411" begin
            # (removing the meta fields from an endpoint)
            @test get(Client(), reverse_url("wagtailapi_v2:issue_10411:listing")).status == 200
        end
    end
    @testset "test_unpublished_pages_dont_appear_in_list" begin
        ap_block() do
            total_count = ap_total_page_count()
            unpublish!(get(objects(AP.ApBlogEntryPage); id = 16))
            @test ap_json(ap_pages())["meta"]["total_count"] == total_count - 1
        end
    end
    @testset "test_private_pages_dont_appear_in_list" begin
        ap_block() do
            total_count = ap_total_page_count()
            create(PageViewRestriction; page_id = 5, restriction_type = "password", password = "test")
            new_total_count = ap_total_page_count()
            @test total_count != new_total_count
            @test ap_json(ap_pages())["meta"]["total_count"] == new_total_count
        end
    end
    @testset "test_private_pages_with_user_login" begin
        ap_block() do
            c = Client()
            user = cms_user("cmstest-other")
            old_total_count = ap_total_page_count()
            create(PageViewRestriction; page_id = 5, restriction_type = "login")
            force_login!(c, user)
            @test ap_json(ap_get("pages"; client = c))["meta"]["total_count"] == old_total_count
        end
    end
    @testset "test_private_pages_with_user_groups" begin
        ap_block() do
            c = Client()
            user = cms_user("cmstest-other")
            old_total_count = ap_total_page_count()
            editors = create(Juango.Group; name = "cmstest Editors")       # (Wagtail's Editors, of its migrations)
            r = create(PageViewRestriction; page_id = 5, restriction_type = "groups")
            Juango.add!(r.groups, editors)
            Juango.add!(user.groups, editors)
            force_login!(c, user)
            @test ap_json(ap_get("pages"; client = c))["meta"]["total_count"] == old_total_count
        end
    end
    @testset "test_locale_filter" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            french = create(Locale; language_code = "fr")
            french_homepage = copy_for_translation(specific(ap_homepage()), french)
            publish!(french_homepage.latest_revision)
            content = ap_json(ap_pages(locale = "fr"))
            @test length(content["items"]) == 1 && content["items"][1]["id"] == french_homepage.id
        end
    end
    @testset "test_translation_of_filter" begin
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            french = create(Locale; language_code = "fr")
            homepage = ap_homepage()
            french_homepage = copy_for_translation(specific(homepage), french)
            publish!(french_homepage.latest_revision)
            content = ap_json(ap_pages(translation_of = homepage.id))
            @test length(content["items"]) == 1 && content["items"][1]["id"] == french_homepage.id
        end
    end
    @testset "test_fields_default_with_i18n_enabled" begin
        # ('locale' is a default field with i18n)
        ap_block(; WAGTAIL_I18N_ENABLED = true) do
            @test all(p -> "locale" in ap_keys(p["meta"]), ap_json(ap_pages(type = "demosite.BlogEntryPage"))["items"])
        end
    end
    @testset "test_issue_3967" begin
        # (the API crashed when listing without a site)
        ap_block() do
            delete!(objects(JuangoCMS.Site))
            JuangoCMS.clear_site_root_paths_cache!()
            @test ap_pages().status == 200
        end
    end
end

@testset "TestPageListingSearch" begin
    # (the search app installed, the pages indexed: Wagtail's update_index in setUp)
    ap_search_block(f; kw...) = ap_block(; kw...) do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearch"]),
                          WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database"))) do
            call_command("update_index", "--backend", "default", "--chunk_size", "50"; stdout = IOBuffer())
            f()
        end
    end
    ap_search_block() do
        @testset "test_search_for_blog" begin
            # (the blog index and its three blog pages)
            @test Set(ap_ids(ap_json(ap_pages(search = "blog")))) == Set([5, 16, 18, 19])
        end
        @testset "test_search_with_type" begin
            @test Set(ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", search = "blog")))) == Set([16, 18, 19])
        end
        @testset "test_search_with_invalid_type" begin
            @test ap_err(ap_pages(type = "demosite.InvalidPageType", search = "blog")) == (400, Dict("message" => "type doesn't exist"))
        end
        @testset "test_search_with_filter" begin
            @test ap_ids(ap_json(ap_pages(title = "Another blog post", search = "blog", order = "title"))) == [19]
        end
        @testset "test_search_with_filter_on_non_filterable_field" begin
            @test ap_err(ap_pages(type = "demosite.BlogEntryPage", body = "foo", search = "blog", order = "title")) ==
                  (400, Dict("message" => "cannot filter by 'body' while searching (field is not indexed)"))
        end
        @testset "test_search_with_order" begin
            @test ap_ids(ap_json(ap_pages(search = "blog", order = "title"))) == [19, 5, 16, 18]
        end
        @testset "test_search_with_order_on_non_filterable_field" begin
            @test ap_err(ap_pages(type = "demosite.BlogEntryPage", search = "blog", order = "body")) ==
                  (400, Dict("message" => "cannot order by 'body' while searching (field is not indexed)"))
        end
        @testset "test_search_when_disabled_gives_error" begin
            override_settings(; WAGTAILAPI_SEARCH_ENABLED = false) do
                @test ap_err(ap_pages(search = "blog")) == (400, Dict("message" => "search is disabled"))
            end
        end
        @testset "test_search_when_filtering_by_tag_gives_error" begin
            @test ap_err(ap_pages(type = "demosite.BlogEntryPage", search = "blog", tags = "wagtail")) ==
                  (400, Dict("message" => "filtering by tag with a search query is not supported"))
        end
        @testset "test_search_operator_and" begin
            @test Set(ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", search = "blog elephants", search_operator = "and")))) == Set([18])
        end
        @testset "test_search_operator_or" begin
            @test Set(ap_ids(ap_json(ap_pages(type = "demosite.BlogEntryPage", search = "blog elephants", search_operator = "or")))) ==
                  Set([16, 18, 19])
        end
        @testset "test_empty_searches_work" begin
            r = ap_pages(search = "")
            @test r.status == 200 && ap_ctype(r) == "application/json" && ap_json(r)["meta"]["total_count"] == 0
        end
    end
    @testset "test_locale_filter_with_search" begin
        ap_search_block(; WAGTAIL_I18N_ENABLED = true) do
            french = create(Locale; language_code = "fr")
            publish!(copy_for_translation(specific(ap_homepage()), french).latest_revision)
            french_events_index = copy_for_translation(specific(get(objects(Page); url_path = "/home-page/events-index/")), french)
            publish!(french_events_index.latest_revision)
            content = ap_json(ap_pages(locale = "fr", search = "events"))
            @test length(content["items"]) == 1 && content["items"][1]["id"] == french_events_index.id
        end
    end
    @testset "test_translation_of_filter_with_search" begin
        ap_search_block(; WAGTAIL_I18N_ENABLED = true) do
            french = create(Locale; language_code = "fr")
            homepage = ap_homepage()
            french_homepage = copy_for_translation(specific(homepage), french)
            publish!(french_homepage.latest_revision)
            content = ap_json(ap_pages(translation_of = homepage.id, search = "home"))
            @test length(content["items"]) == 1 && content["items"][1]["id"] == french_homepage.id
            @test length(ap_json(ap_pages(translation_of = homepage.id, search = "gnome"))["items"]) == 0
        end
    end
end

