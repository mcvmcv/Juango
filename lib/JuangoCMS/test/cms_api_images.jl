# The REST API's images endpoint (src/api/, Wagtail's wagtail.images.api.v2), with Wagtail's wagtail/api/v2/tests/
# test_images.py ported on the demosite fixture (cms_api_setup.jl), and its tests.py (the base URL, ?fields= and
# boolean parsers) and test_renderer_classes.py. The image type is "cms.Image" (Wagtail's "wagtailimages.Image").
# Not ported: test_renderer_classes.py's BrowsableAPIRenderer tests (the API answers JSON only: JuangoCMS doesn't
# depend on JuangoREST, whose browsable API Wagtail's uses).
# julia --project=test lib/JuangoCMS/test/cms_api_images.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(AP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_setup.jl"))

ap_images(; kw...) = ap_get("images"; kw...)
ap_image(id; kw...) = ap_get("images", "detail", id; kw...)
const AP_IMAGE_META = Set(["type", "detail_url", "tags", "download_url"])
"Restrict a collection to logged-in users, and put the first image in it (or `under` it, in a child of it)."
function ap_restrict_first_image(; descendant::Bool = false)
    img = first(order_by(objects(Image), "id"))
    restricted = ap_collection("Restricted")
    img.collection_id = descendant ? ap_collection("Restricted child"; parent = restricted).id : restricted.id
    save!(img)
    create(CollectionViewRestriction; collection_id = restricted.id, restriction_type = "login")
    img
end

@testset "TestImageListing" begin
    ap_block() do
        # BASIC TESTS
        @testset "test_basic" begin
            r = ap_images()
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["total_count"] isa Integer && content["meta"]["total_count"] == count(objects(Image))
            @test content["items"] isa AbstractVector
            for image in content["items"]
                @test ap_keys(image["meta"]) == AP_IMAGE_META
                @test image["meta"]["type"] == "cms.Image"
                @test image["meta"]["detail_url"] == "http://localhost/api/main/images/$(image["id"])/"
            end
        end
        # FIELDS
        @testset "test_fields_default" begin
            for image in ap_json(ap_images())["items"]
                @test ap_keys(image) == Set(["id", "meta", "title"]) && ap_keys(image["meta"]) == AP_IMAGE_META
            end
        end
        @testset "test_fields" begin
            for image in ap_json(ap_images(fields = "width,height"))["items"]
                @test ap_keys(image) == Set(["id", "meta", "title", "width", "height"]) && ap_keys(image["meta"]) == AP_IMAGE_META
            end
        end
        @testset "test_remove_fields" begin
            @test all(i -> ap_keys(i) == Set(["id", "meta"]), ap_json(ap_images(fields = "-title"))["items"])
        end
        @testset "test_remove_meta_fields" begin
            for image in ap_json(ap_images(fields = "-tags"))["items"]
                @test ap_keys(image) == Set(["id", "meta", "title"]) && ap_keys(image["meta"]) == Set(["type", "detail_url", "download_url"])
            end
        end
        @testset "test_remove_all_meta_fields" begin
            # (download_url is still there)
            @test all(i -> ap_keys(i) == Set(["id", "title", "meta"]), ap_json(ap_images(fields = "-type,-detail_url,-tags"))["items"])
        end
        @testset "test_remove_id_field" begin
            @test all(i -> ap_keys(i) == Set(["meta", "title"]), ap_json(ap_images(fields = "-id"))["items"])
        end
        @testset "test_all_fields" begin
            for image in ap_json(ap_images(fields = "*"))["items"]
                @test ap_keys(image) == Set(["id", "meta", "title", "width", "height"]) && ap_keys(image["meta"]) == AP_IMAGE_META
            end
        end
        @testset "test_all_fields_then_remove_something" begin
            for image in ap_json(ap_images(fields = "*,-title,-tags"))["items"]
                @test ap_keys(image) == Set(["id", "meta", "width", "height"]) && ap_keys(image["meta"]) == Set(["type", "detail_url", "download_url"])
            end
        end
        @testset "test_fields_tags" begin
            for image in ap_json(ap_images(fields = "tags"))["items"]
                @test ap_keys(image) == Set(["id", "meta", "title"]) && ap_keys(image["meta"]) == AP_IMAGE_META
                @test image["meta"]["tags"] isa AbstractVector
            end
        end
        @testset "test_star_in_wrong_position_gives_error" begin
            @test ap_err(ap_images(fields = "title,*")) == (400, Dict("message" => "fields error: '*' must be in the first position"))
        end
        @testset "test_fields_which_are_not_in_api_fields_gives_error" begin
            @test ap_err(ap_images(fields = "uploaded_by_user")) == (400, Dict("message" => "unknown fields: uploaded_by_user"))
        end
        @testset "test_fields_unknown_field_gives_error" begin
            @test ap_err(ap_images(fields = "123,title,abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_remove_unknown_field_gives_error" begin
            @test ap_err(ap_images(fields = "-123,-title,-abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        # FILTERING
        @testset "test_filtering_exact_filter" begin
            @test ap_ids(ap_json(ap_images(title = "James Joyce"))) == [5]
        end
        @testset "test_filtering_on_id" begin
            @test ap_ids(ap_json(ap_images(id = 10))) == [10]
        end
        @testset "test_filtering_unknown_field_gives_error" begin
            @test ap_err(ap_images(not_a_field = "abc")) ==
                  (400, Dict("message" => "query parameter is not an operation or a recognised field: not_a_field"))
        end
        # ORDERING
        @testset "test_ordering_by_title" begin
            @test ap_ids(ap_json(ap_images(order = "title"))) == [6, 15, 13, 5, 10, 11, 8, 7, 4, 14, 12, 9]
        end
        @testset "test_ordering_by_title_backwards" begin
            @test ap_ids(ap_json(ap_images(order = "-title"))) == [9, 12, 14, 4, 7, 8, 11, 10, 5, 13, 15, 6]
        end
        @testset "test_ordering_by_random" begin
            @test ap_ids(ap_json(ap_images(order = "random"))) != ap_ids(ap_json(ap_images(order = "random")))
        end
        @testset "test_ordering_by_random_backwards_gives_error" begin
            @test ap_err(ap_images(order = "-random")) == (400, Dict("message" => "cannot order by '-random' (unknown field)"))
        end
        @testset "test_ordering_by_random_with_offset_gives_error" begin
            @test ap_err(ap_images(order = "random", offset = 10)) == (400, Dict("message" => "random ordering with offset is not supported"))
        end
        @testset "test_ordering_by_unknown_field_gives_error" begin
            @test ap_err(ap_images(order = "not_a_field")) == (400, Dict("message" => "cannot order by 'not_a_field' (unknown field)"))
        end
        # LIMIT
        @testset "test_limit_only_two_items_returned" begin
            @test length(ap_json(ap_images(limit = 2))["items"]) == 2
        end
        @testset "test_limit_total_count" begin
            @test ap_json(ap_images(limit = 2))["meta"]["total_count"] == count(objects(Image))
        end
        @testset "test_limit_not_integer_gives_error" begin
            @test ap_err(ap_images(limit = "abc")) == (400, Dict("message" => "limit must be a positive integer"))
        end
        @testset "test_limit_too_high_gives_error" begin
            @test ap_err(ap_images(limit = 1000)) == (400, Dict("message" => "limit cannot be higher than 20"))
        end
        @testset "test_limit_max_none_gives_no_errors" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = nothing) do
                r = ap_images(limit = 1000000)
                @test r.status == 200 && length(ap_json(r)["items"]) == count(objects(Image))
            end
        end
        @testset "test_limit_maximum_can_be_changed" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = 10) do
                @test ap_err(ap_images(limit = 20)) == (400, Dict("message" => "limit cannot be higher than 10"))
            end
        end
        @testset "test_limit_default_changes_with_max" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = 2) do
                @test length(ap_json(ap_images())["items"]) == 2
            end
        end
        # OFFSET
        @testset "test_offset_10_usually_appears_7th_in_list" begin
            @test findfirst(==(10), ap_ids(ap_json(ap_images()))) == 7
        end
        @testset "test_offset_10_moves_after_offset" begin
            @test findfirst(==(10), ap_ids(ap_json(ap_images(offset = 4)))) == 3
        end
        @testset "test_offset_total_count" begin
            @test ap_json(ap_images(offset = 10))["meta"]["total_count"] == count(objects(Image))
        end
        @testset "test_offset_not_integer_gives_error" begin
            @test ap_err(ap_images(offset = "abc")) == (400, Dict("message" => "offset must be a positive integer"))
        end
    end
    @testset "test_excludes_restricted_image" begin
        ap_block() do
            img = ap_restrict_first_image()
            content = ap_json(ap_images())
            @test !(img.id in ap_ids(content)) && content["meta"]["total_count"] == count(objects(Image)) - 1
        end
    end
    @testset "test_excludes_restricted_image_in_descendant_collection" begin
        ap_block() do
            img = ap_restrict_first_image(; descendant = true)
            content = ap_json(ap_images())
            @test !(img.id in ap_ids(content)) && content["meta"]["total_count"] == count(objects(Image)) - 1
        end
    end
    @testset "test_filtering_tags" begin
        ap_block() do
            Juango.add_tags!(get(objects(Image); id = 6), "test")
            @test ap_ids(ap_json(ap_images(tags = "test"))) == [6]
        end
    end
end

@testset "TestImageListingSearch" begin
    ap_block() do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearch"]),
                          WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database"))) do
            call_command("update_index", "--backend", "default", "--chunk_size", "50"; stdout = IOBuffer())
            @testset "test_search_for_james_joyce" begin
                @test Set(ap_ids(ap_json(ap_images(search = "james")))) == Set([5])
            end
            @testset "test_search_with_order" begin
                @test ap_ids(ap_json(ap_images(search = "james", order = "title"))) == [5]
            end
            @testset "test_search_when_disabled_gives_error" begin
                override_settings(; WAGTAILAPI_SEARCH_ENABLED = false) do
                    @test ap_err(ap_images(search = "james")) == (400, Dict("message" => "search is disabled"))
                end
            end
            @testset "test_search_when_filtering_by_tag_gives_error" begin
                @test ap_err(ap_images(search = "james", tags = "wagtail")) ==
                      (400, Dict("message" => "filtering by tag with a search query is not supported"))
            end
        end
    end
end

@testset "TestImageDetail" begin
    ap_block() do
        @testset "test_basic" begin
            r = ap_image(5)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == 5 && content["meta"] isa AbstractDict
            @test content["meta"]["type"] == "cms.Image"
            @test content["meta"]["detail_url"] == "http://localhost/api/main/images/5/"
            @test content["title"] == "James Joyce"
            @test content["width"] == 500 && content["height"] == 392
            @test content["meta"]["tags"] == []
        end
        @testset "test_remove_fields" begin
            content = ap_json(ap_image(5; fields = "-title"))
            @test "id" in ap_keys(content) && !("title" in ap_keys(content))
        end
        @testset "test_remove_meta_fields" begin
            content = ap_json(ap_image(5; fields = "-type"))
            @test "detail_url" in ap_keys(content["meta"]) && !("type" in ap_keys(content["meta"]))
        end
        @testset "test_remove_id_field" begin
            content = ap_json(ap_image(5; fields = "-id"))
            @test "title" in ap_keys(content) && !("id" in ap_keys(content))
        end
        @testset "test_remove_all_fields" begin
            content = ap_json(ap_image(5; fields = "_,id,type"))
            @test ap_keys(content) == Set(["id", "meta"]) && ap_keys(content["meta"]) == Set(["type"])
        end
        @testset "test_star_in_wrong_position_gives_error" begin
            @test ap_err(ap_image(5; fields = "title,*")) == (400, Dict("message" => "fields error: '*' must be in the first position"))
        end
        @testset "test_fields_which_are_not_in_api_fields_gives_error" begin
            @test ap_err(ap_image(5; fields = "path")) == (400, Dict("message" => "unknown fields: path"))
        end
        @testset "test_fields_unknown_field_gives_error" begin
            @test ap_err(ap_image(5; fields = "123,title,abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_remove_unknown_field_gives_error" begin
            @test ap_err(ap_image(5; fields = "-123,-title,-abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_nested_fields_on_non_relational_field_gives_error" begin
            @test ap_err(ap_image(5; fields = "title(foo,bar)")) == (400, Dict("message" => "'title' does not support nested fields"))
        end
    end
    @testset "test_tags" begin
        ap_block() do
            img = get(objects(Image); id = 5)
            Juango.add_tags!(img, "hello")
            Juango.add_tags!(img, "world")
            @test ap_json(ap_image(5))["meta"]["tags"] == ["hello", "world"]
        end
    end
    @testset "test_excludes_restricted_image" begin
        ap_block() do
            @test ap_image(ap_restrict_first_image().id).status == 404
        end
    end
    @testset "test_excludes_restricted_image_in_descendant_collection" begin
        ap_block() do
            @test ap_image(ap_restrict_first_image(; descendant = true).id).status == 404
        end
    end
end

@testset "TestImageFind" begin
    ap_block() do
        @testset "test_without_parameters" begin
            r = ap_get("images", "find")
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
        @testset "test_find_by_id" begin
            @test ap_redirects(ap_get("images", "find"; id = 5), "http://localhost" * reverse_url("wagtailapi_v2:images:detail"; pk = 5))
        end
        @testset "test_find_by_id_nonexistent" begin
            r = ap_get("images", "find"; id = 1234)
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
    end
end

@testset "TestImageCacheInvalidation" begin
    @testset "test_resave_image_purges" begin
        ap_block() do
            purged = ap_purges() do
                save!(get(objects(Image); id = 5))
            end
            @test "http://api.example.com/api/main/images/5/" in purged
        end
    end
    @testset "test_delete_image_purges" begin
        ap_block() do
            purged = ap_purges() do
                delete!(get(objects(Image); id = 5))
            end
            @test "http://api.example.com/api/main/images/5/" in purged
        end
    end
    @testset "unregister_signal_handlers (not in Wagtail's tests): nothing is left connected" begin
        @test !any(r -> r[1] in ("cmsapi_image_saved", "cmsapi_document_saved"), Juango.post_save.receivers)
        @test !any(r -> r[1] in ("cmsapi_image_deleted", "cmsapi_document_deleted"), Juango.post_delete.receivers)
        @test !any(r -> r[1] == "cmsapi_page_published", JuangoCMS.page_published.receivers)
    end
end

# --- wagtail/api/v2/tests/test_renderer_classes.py ---------------------------------------------------------------------

@testset "TestBaseAPIViewSetRendererClasses" begin
    ap_block() do
        # (test_renderer_classes_with_rest_framework_installed, ..._without_rest_framework and the two HTML tests aren't
        # ported: the API answers JSON only, with no browsable HTML renderer)
        @testset "test_api_response_returns_json_by_default" begin
            r = ap_pages()
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test haskey(content, "meta") && haskey(content, "items")
        end
        @testset "test_api_response_returns_json_with_json_accept_header" begin
            r = ap_get("pages"; headers = Dict("Accept" => "application/json"))
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test haskey(content, "meta") && haskey(content, "items")
        end
    end
end

# --- wagtail/api/v2/tests/tests.py -----------------------------------------------------------------------------------

"Wagtail's DynamicBaseUrl: an object whose text is the base URL."
struct ApDynamicBaseUrl end
Base.print(io::IO, ::ApDynamicBaseUrl) = print(io, "https://www.example.com")

@testset "TestGetBaseUrl" begin
    cms_block() do
        delete!(objects(JuangoCMS.Site))
        JuangoCMS.clear_site_root_paths_cache!()
        prepare_site() = (s = create(JuangoCMS.Site; hostname = "other.example.com", port = 8080, root_page_id = 1, is_default_site = true);
                          JuangoCMS.clear_site_root_paths_cache!(); s)
        clear_cached_site(req) = delete!(req.meta, :cms_site)
        @testset "test_get_base_url_unset" begin
            @test get_base_url() === nothing
        end
        @testset "test_get_base_url_from_request" begin
            # (a request without a site has no base URL)
            req = get(RequestFactory(), "/")
            @test JuangoCMS.find_site(req) === nothing && get_base_url(req) === nothing
            # (with a site, the site's)
            site = prepare_site()
            clear_cached_site(req)
            @test JuangoCMS.find_site(req) == site && get_base_url(req) == "http://other.example.com:8080"
            # (port 443 is https without a port, 80 http without one)
            site.port = 443; save!(site); clear_cached_site(req)
            @test get_base_url(req) == "https://other.example.com"
            site.port = 80; save!(site); clear_cached_site(req)
            @test get_base_url(req) == "http://other.example.com"
            delete!(site)
        end
        @testset "test_get_base_url_prefers_setting" begin
            req = get(RequestFactory(), "/")
            site = prepare_site()
            override_settings(; WAGTAILAPI_BASE_URL = "https://bar.example.com") do
                @test JuangoCMS.find_site(req) == site && get_base_url(req) == "https://bar.example.com"
                override_settings(; WAGTAILAPI_BASE_URL = nothing) do
                    @test get_base_url(req) == "http://other.example.com:8080"
                end
            end
            delete!(site)
        end
        @testset "test_get_base_url_from_setting_string" begin
            override_settings(; WAGTAILAPI_BASE_URL = "https://bar.example.com") do
                @test get_base_url() == "https://bar.example.com"
            end
        end
        @testset "test_get_base_url_from_setting_bytes" begin
            override_settings(; WAGTAILAPI_BASE_URL = Vector{UInt8}("https://baz.example.com")) do
                @test get_base_url() == "https://baz.example.com"
            end
        end
        @testset "test_get_base_url_from_setting_object" begin
            override_settings(; WAGTAILAPI_BASE_URL = ApDynamicBaseUrl()) do
                @test get_base_url() == "https://www.example.com"
            end
        end
    end
end

"Wagtail's assertRaises(FieldsParameterParseError) with its message."
ap_parse_error(s) = try
    parse_fields_parameter(s)
    nothing
catch e
    e isa JuangoCMS.FieldsParameterParseError ? e.msg : rethrow()
end

@testset "TestParseFieldsParameter" begin
    # GOOD STUFF
    @test parse_fields_parameter("test") == [("test", false, nothing)]                                     # test_valid_single_field
    @test parse_fields_parameter("test,another_test") == [("test", false, nothing), ("another_test", false, nothing)]   # test_valid_multiple_fields
    @test parse_fields_parameter("-test") == [("test", true, nothing)]                                     # test_valid_negated_field
    @test parse_fields_parameter("test(foo,bar)") == [("test", false, [("foo", false, nothing), ("bar", false, nothing)])]  # test_valid_nested_fields
    @test parse_fields_parameter("*,-test") == [("*", false, nothing), ("test", true, nothing)]            # test_valid_star_field
    # test_valid_star_with_additional_field ('*,test' isn't allowed but '*,test(foo)' is)
    @test parse_fields_parameter("*,test(foo)") == [("*", false, nothing), ("test", false, [("foo", false, nothing)])]
    @test parse_fields_parameter("_,test") == [("_", false, nothing), ("test", false, nothing)]            # test_valid_underscore_field
    @test parse_fields_parameter("a_test") == [("a_test", false, nothing)]                                 # test_valid_field_with_underscore_in_middle
    @test parse_fields_parameter("-a_test") == [("a_test", true, nothing)]                                 # test_valid_negated_field_with_underscore_in_middle
    @test parse_fields_parameter("_test") == [("_test", false, nothing)]                                   # test_valid_field_with_underscore_at_beginning
    @test parse_fields_parameter("test_") == [("test_", false, nothing)]                                   # test_valid_field_with_underscore_at_end
    # BAD STUFF
    @test ap_parse_error("test#") == "unexpected char '#' at position 4"                                   # test_invalid_char
    @test ap_parse_error(" test") == "unexpected whitespace at position 0"                                 # test_invalid_whitespace_before_identifier
    @test ap_parse_error("test ") == "unexpected whitespace at position 4"                                 # test_invalid_whitespace_after_identifier
    @test ap_parse_error("test, test") == "unexpected whitespace at position 5"                            # test_invalid_whitespace_after_comma
    @test ap_parse_error("test ,test") == "unexpected whitespace at position 4"                            # test_invalid_whitespace_before_comma
    @test ap_parse_error("test-") == "unexpected char '-' at position 4"                                   # test_invalid_unexpected_negation_operator
    @test ap_parse_error("test,(foo)") == "unexpected char '(' at position 5"                              # test_invalid_unexpected_open_bracket
    @test ap_parse_error("test)") == "unexpected char ')' at position 4"                                   # test_invalid_unexpected_close_bracket
    @test ap_parse_error("test,,foo") == "unexpected char ',' at position 5"                               # test_invalid_unexpected_comma_in_middle
    @test ap_parse_error("test,foo,") == "unexpected char ',' at position 9"                               # test_invalid_unexpected_comma_at_end
    @test ap_parse_error("test(foo") == "unexpected end of input (did you miss out a close bracket?)"      # test_invalid_unclosed_bracket
    @test ap_parse_error("-test(foo)") == "unexpected char '(' at position 5"                              # test_invalid_subfields_on_negated_field
    @test ap_parse_error("test,*") == "'*' must be in the first position"                                  # test_invalid_star_field_in_wrong_position
    @test ap_parse_error("-*") == "'*' cannot be negated"                                                  # test_invalid_negated_star
    @test ap_parse_error("*(foo,bar)") == "unexpected char '(' at position 1"                              # test_invalid_star_with_nesting
    @test ap_parse_error("*foo") == "unexpected char 'f' at position 1"                                    # test_invalid_star_with_chars_after
    @test ap_parse_error("foo*") == "unexpected char '*' at position 3"                                    # test_invalid_star_with_chars_before
    @test ap_parse_error("*,foo") == "additional fields with '*' doesn't make sense"                       # test_invalid_star_with_additional_field
    @test ap_parse_error("test,_") == "'_' must be in the first position"                                  # test_invalid_underscore_in_wrong_position
    @test ap_parse_error("-_") == "'_' cannot be negated"                                                  # test_invalid_negated_underscore
    @test ap_parse_error("_(foo,bar)") == "unexpected char '(' at position 1"                              # test_invalid_underscore_with_nesting
    @test ap_parse_error("_,-foo") == "negated fields with '_' doesn't make sense"                         # test_invalid_underscore_with_negated_field
    @test ap_parse_error("*,_") == "'_' must be in the first position"                                     # test_invalid_star_and_underscore
end

@testset "TestParseBoolean" begin
    @test parse_boolean("true") === true                                       # test_valid_true
    @test parse_boolean("false") === false                                     # test_valid_false
    @test parse_boolean("1") === true                                          # test_valid_1
    @test parse_boolean("0") === false                                         # test_valid_0
    msg(s) = try parse_boolean(s); nothing catch e; e.msg end
    @test msg("foo") == "expected 'true' or 'false', got 'foo'"               # test_invalid
    @test msg("2") == "expected 'true' or 'false', got '2'"                   # test_invalid_integer
end
