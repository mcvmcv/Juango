# The REST API's documents endpoint (src/api/, Wagtail's wagtail.documents.api.v2), with Wagtail's wagtail/api/v2/tests/
# test_documents.py ported on the demosite fixture (cms_api_setup.jl). The document type is "cms.Document" (Wagtail's
# "wagtaildocs.Document").
# julia --project=test lib/JuangoCMS/test/cms_api_documents.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(AP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_setup.jl"))

ap_documents(; kw...) = ap_get("documents"; kw...)
ap_document(id; kw...) = ap_get("documents", "detail", id; kw...)
const AP_DOCUMENT_META = Set(["type", "detail_url", "download_url", "tags"])
"Restrict a collection to logged-in users, and put the first document in it (or in a child of it)."
function ap_restrict_first_document(; descendant::Bool = false)
    doc = first(order_by(objects(Document), "id"))
    restricted = ap_collection("Restricted")
    doc.collection_id = descendant ? ap_collection("Restricted child"; parent = restricted).id : restricted.id
    save!(doc)
    create(CollectionViewRestriction; collection_id = restricted.id, restriction_type = "login")
    doc
end

@testset "TestDocumentListing" begin
    ap_block() do
        # BASIC TESTS
        @testset "test_basic" begin
            r = ap_documents()
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["meta"]["total_count"] isa Integer && content["meta"]["total_count"] == count(objects(Document))
            @test content["items"] isa AbstractVector
            for doc in content["items"]
                @test ap_keys(doc["meta"]) == AP_DOCUMENT_META
                @test doc["meta"]["type"] == "cms.Document"
                @test doc["meta"]["detail_url"] == "http://localhost/api/main/documents/$(doc["id"])/"
                @test startswith(doc["meta"]["download_url"], "http://localhost/documents/$(doc["id"])/")
            end
        end
        # FIELDS
        @testset "test_fields_default" begin
            for doc in ap_json(ap_documents())["items"]
                @test ap_keys(doc) == Set(["id", "meta", "title"]) && ap_keys(doc["meta"]) == AP_DOCUMENT_META
            end
        end
        @testset "test_fields" begin
            for doc in ap_json(ap_documents(fields = "title"))["items"]
                @test ap_keys(doc) == Set(["id", "meta", "title"]) && ap_keys(doc["meta"]) == AP_DOCUMENT_META
            end
        end
        @testset "test_remove_fields" begin
            @test all(i -> ap_keys(i) == Set(["id", "meta"]), ap_json(ap_documents(fields = "-title"))["items"])
        end
        @testset "test_remove_meta_fields" begin
            for doc in ap_json(ap_documents(fields = "-download_url"))["items"]
                @test ap_keys(doc) == Set(["id", "meta", "title"]) && ap_keys(doc["meta"]) == Set(["type", "detail_url", "tags"])
            end
        end
        @testset "test_remove_all_meta_fields" begin
            @test all(i -> ap_keys(i) == Set(["id", "title"]), ap_json(ap_documents(fields = "-type,-detail_url,-tags,-download_url"))["items"])
        end
        @testset "test_remove_id_field" begin
            @test all(i -> ap_keys(i) == Set(["meta", "title"]), ap_json(ap_documents(fields = "-id"))["items"])
        end
        @testset "test_all_fields" begin
            for doc in ap_json(ap_documents(fields = "*"))["items"]
                @test ap_keys(doc) == Set(["id", "meta", "title"]) && ap_keys(doc["meta"]) == AP_DOCUMENT_META
            end
        end
        @testset "test_all_fields_then_remove_something" begin
            for doc in ap_json(ap_documents(fields = "*,-title,-download_url"))["items"]
                @test ap_keys(doc) == Set(["id", "meta"]) && ap_keys(doc["meta"]) == Set(["type", "detail_url", "tags"])
            end
        end
        @testset "test_fields_tags" begin
            for doc in ap_json(ap_documents(fields = "tags"))["items"]
                @test ap_keys(doc) == Set(["id", "meta", "title"]) && ap_keys(doc["meta"]) == AP_DOCUMENT_META
                @test doc["meta"]["tags"] isa AbstractVector
            end
        end
        @testset "test_star_in_wrong_position_gives_error" begin
            @test ap_err(ap_documents(fields = "title,*")) == (400, Dict("message" => "fields error: '*' must be in the first position"))
        end
        @testset "test_fields_which_are_not_in_api_fields_gives_error" begin
            @test ap_err(ap_documents(fields = "uploaded_by_user")) == (400, Dict("message" => "unknown fields: uploaded_by_user"))
        end
        @testset "test_fields_unknown_field_gives_error" begin
            @test ap_err(ap_documents(fields = "123,title,abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_remove_unknown_field_gives_error" begin
            @test ap_err(ap_documents(fields = "-123,-title,-abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        # FILTERING
        @testset "test_filtering_exact_filter" begin
            @test ap_ids(ap_json(ap_documents(title = "James Joyce"))) == [2]
        end
        @testset "test_filtering_on_id" begin
            @test ap_ids(ap_json(ap_documents(id = 10))) == [10]
        end
        @testset "test_filtering_unknown_field_gives_error" begin
            @test ap_err(ap_documents(not_a_field = "abc")) ==
                  (400, Dict("message" => "query parameter is not an operation or a recognised field: not_a_field"))
        end
        # ORDERING
        @testset "test_ordering_by_title" begin
            @test ap_ids(ap_json(ap_documents(order = "title"))) == [3, 12, 10, 2, 7, 8, 5, 4, 1, 11, 9, 6]
        end
        @testset "test_ordering_by_title_backwards" begin
            @test ap_ids(ap_json(ap_documents(order = "-title"))) == [6, 9, 11, 1, 4, 5, 8, 7, 2, 10, 12, 3]
        end
        @testset "test_ordering_by_random" begin
            @test ap_ids(ap_json(ap_documents(order = "random"))) != ap_ids(ap_json(ap_documents(order = "random")))
        end
        @testset "test_ordering_by_random_backwards_gives_error" begin
            @test ap_err(ap_documents(order = "-random")) == (400, Dict("message" => "cannot order by '-random' (unknown field)"))
        end
        @testset "test_ordering_by_random_with_offset_gives_error" begin
            @test ap_err(ap_documents(order = "random", offset = 10)) == (400, Dict("message" => "random ordering with offset is not supported"))
        end
        @testset "test_ordering_by_unknown_field_gives_error" begin
            @test ap_err(ap_documents(order = "not_a_field")) == (400, Dict("message" => "cannot order by 'not_a_field' (unknown field)"))
        end
        # LIMIT
        @testset "test_limit_only_two_items_returned" begin
            @test length(ap_json(ap_documents(limit = 2))["items"]) == 2
        end
        @testset "test_limit_total_count" begin
            @test ap_json(ap_documents(limit = 2))["meta"]["total_count"] == count(objects(Document))
        end
        @testset "test_limit_not_integer_gives_error" begin
            @test ap_err(ap_documents(limit = "abc")) == (400, Dict("message" => "limit must be a positive integer"))
        end
        @testset "test_limit_too_high_gives_error" begin
            @test ap_err(ap_documents(limit = 1000)) == (400, Dict("message" => "limit cannot be higher than 20"))
        end
        @testset "test_limit_max_none_gives_no_errors" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = nothing) do
                r = ap_documents(limit = 1000000)
                @test r.status == 200 && length(ap_json(r)["items"]) == count(objects(Document))
            end
        end
        @testset "test_limit_maximum_can_be_changed" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = 10) do
                @test ap_err(ap_documents(limit = 20)) == (400, Dict("message" => "limit cannot be higher than 10"))
            end
        end
        @testset "test_limit_default_changes_with_max" begin
            override_settings(; WAGTAILAPI_LIMIT_MAX = 2) do
                @test length(ap_json(ap_documents())["items"]) == 2
            end
        end
        # OFFSET
        @testset "test_offset_5_usually_appears_5th_in_list" begin
            @test findfirst(==(5), ap_ids(ap_json(ap_documents()))) == 5
        end
        @testset "test_offset_5_moves_after_offset" begin
            @test findfirst(==(5), ap_ids(ap_json(ap_documents(offset = 4)))) == 1
        end
        @testset "test_offset_total_count" begin
            @test ap_json(ap_documents(offset = 10))["meta"]["total_count"] == count(objects(Document))
        end
        @testset "test_offset_not_integer_gives_error" begin
            @test ap_err(ap_documents(offset = "abc")) == (400, Dict("message" => "offset must be a positive integer"))
        end
    end
    @testset "test_excludes_restricted_document" begin
        ap_block() do
            img = ap_restrict_first_document()
            content = ap_json(ap_documents())
            @test !(img.id in ap_ids(content)) && content["meta"]["total_count"] == count(objects(Document)) - 1
        end
    end
    @testset "test_excludes_restricted_document_in_descendant_collection" begin
        ap_block() do
            img = ap_restrict_first_document(; descendant = true)
            content = ap_json(ap_documents())
            @test !(img.id in ap_ids(content)) && content["meta"]["total_count"] == count(objects(Document)) - 1
        end
    end
    @testset "test_filtering_tags" begin
        ap_block() do
            Juango.add_tags!(get(objects(Document); id = 3), "test")
            @test ap_ids(ap_json(ap_documents(tags = "test"))) == [3]
        end
    end
end

@testset "TestDocumentListingSearch" begin
    ap_block() do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearch"]),
                          WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database"))) do
            call_command("update_index", "--backend", "default", "--chunk_size", "50"; stdout = IOBuffer())
            @testset "test_search_for_james_joyce" begin
                @test Set(ap_ids(ap_json(ap_documents(search = "james")))) == Set([2])
            end
            @testset "test_search_with_order" begin
                @test ap_ids(ap_json(ap_documents(search = "james", order = "title"))) == [2]
            end
            @testset "test_search_when_disabled_gives_error" begin
                override_settings(; WAGTAILAPI_SEARCH_ENABLED = false) do
                    @test ap_err(ap_documents(search = "james")) == (400, Dict("message" => "search is disabled"))
                end
            end
            @testset "test_search_when_filtering_by_tag_gives_error" begin
                @test ap_err(ap_documents(search = "james", tags = "wagtail")) ==
                      (400, Dict("message" => "filtering by tag with a search query is not supported"))
            end
        end
    end
end

@testset "TestDocumentDetail" begin
    ap_block() do
        @testset "test_basic" begin
            r = ap_document(1)
            @test r.status == 200 && ap_ctype(r) == "application/json"
            content = ap_json(r)
            @test content["id"] == 1 && content["meta"] isa AbstractDict
            @test content["meta"]["type"] == "cms.Document"                  # (Wagtail's wagtaildocs.Document)
            @test content["meta"]["detail_url"] == "http://localhost/api/main/documents/1/"
            @test content["meta"]["download_url"] == "http://localhost/documents/1/wagtail_by_markyharky.jpg"
            @test content["title"] == "Wagtail by mark Harkin"
            @test content["meta"]["tags"] == []
        end
        @testset "test_download_url_with_custom_base_url" begin
            override_settings(; WAGTAILAPI_BASE_URL = "http://api.example.com/") do
                @test ap_json(ap_document(1))["meta"]["download_url"] == "http://api.example.com/documents/1/wagtail_by_markyharky.jpg"
            end
        end
        @testset "test_remove_fields" begin
            content = ap_json(ap_document(2; fields = "-title"))
            @test "id" in ap_keys(content) && !("title" in ap_keys(content))
        end
        @testset "test_remove_meta_fields" begin
            content = ap_json(ap_document(2; fields = "-type"))
            @test "detail_url" in ap_keys(content["meta"]) && !("type" in ap_keys(content["meta"]))
        end
        @testset "test_remove_id_field" begin
            content = ap_json(ap_document(2; fields = "-id"))
            @test "title" in ap_keys(content) && !("id" in ap_keys(content))
        end
        @testset "test_remove_all_fields" begin
            content = ap_json(ap_document(2; fields = "_,id,type"))
            @test ap_keys(content) == Set(["id", "meta"]) && ap_keys(content["meta"]) == Set(["type"])
        end
        @testset "test_star_in_wrong_position_gives_error" begin
            @test ap_err(ap_document(2; fields = "title,*")) == (400, Dict("message" => "fields error: '*' must be in the first position"))
        end
        @testset "test_fields_which_are_not_in_api_fields_gives_error" begin
            @test ap_err(ap_document(2; fields = "path")) == (400, Dict("message" => "unknown fields: path"))
        end
        @testset "test_fields_unknown_field_gives_error" begin
            @test ap_err(ap_document(2; fields = "123,title,abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_fields_remove_unknown_field_gives_error" begin
            @test ap_err(ap_document(2; fields = "-123,-title,-abc")) == (400, Dict("message" => "unknown fields: 123, abc"))
        end
        @testset "test_nested_fields_on_non_relational_field_gives_error" begin
            @test ap_err(ap_document(2; fields = "title(foo,bar)")) == (400, Dict("message" => "'title' does not support nested fields"))
        end
    end
    @testset "test_tags" begin
        ap_block() do
            doc = get(objects(Document); id = 1)
            Juango.add_tags!(doc, "hello")
            Juango.add_tags!(doc, "world")
            @test ap_json(ap_document(1))["meta"]["tags"] == ["hello", "world"]
        end
    end
    @testset "test_excludes_restricted_document" begin
        ap_block() do
            @test ap_document(ap_restrict_first_document().id).status == 404
        end
    end
    @testset "test_excludes_restricted_document_in_descendant_collection" begin
        ap_block() do
            @test ap_document(ap_restrict_first_document(; descendant = true).id).status == 404
        end
    end
end

@testset "TestDocumentFind" begin
    ap_block() do
        @testset "test_without_parameters" begin
            r = ap_get("documents", "find")
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
        @testset "test_find_by_id" begin
            @test ap_redirects(ap_get("documents", "find"; id = 5), "http://localhost" * reverse_url("wagtailapi_v2:documents:detail"; pk = 5))
        end
        @testset "test_find_by_id_nonexistent" begin
            r = ap_get("documents", "find"; id = 1234)
            @test r.status == 404 && ap_ctype(r) == "application/json" && ap_json(r) == Dict("message" => "not found")
        end
    end
end

@testset "TestDocumentCacheInvalidation" begin
    @testset "test_resave_document_purges" begin
        ap_block() do
            purged = ap_purges() do
                save!(get(objects(Document); id = 5))
            end
            @test "http://api.example.com/api/main/documents/5/" in purged
        end
    end
    @testset "test_delete_document_purges" begin
        ap_block() do
            purged = ap_purges() do
                delete!(get(objects(Document); id = 5))
            end
            @test "http://api.example.com/api/main/documents/5/" in purged
        end
    end
end

