# Wagtail's search tests that aren't a backend's (django-modelsearch's tests/test_queries.py, test_indexed_class.py,
# test_index_functions.py, test_related_fields.py; Wagtail's update_index tests): query parsing, search field
# declarations, indexing objects as they're saved and deleted, the related objects loaded for indexing, update_index.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SRCH_BT) || include(joinpath(@__DIR__, "cms_search_setup.jl"))

# --- test_queries.py ----------------------------------------------------------------------------------------------

srch_dict(q::Juango.QueryDict) = Dict(k => v for (k, v) in q)

@testset "TestQueryStringNormalisation" begin
    @test length(JuangoCMS.normalise_query_string("a"^1000)) == 255
    @test length(JuangoCMS.normalise_query_string("a"^10)) == 10
end

@testset "TestSeparateFiltersFromQuery" begin
    sep = JuangoCMS.separate_filters_from_query
    @testset "test_only_query" begin
        f, q = sep("hello world"); @test srch_dict(f) == Dict(); @test q == "hello world"
    end
    @testset "test_filter" begin
        f, q = sep("author:foo"); @test srch_dict(f) == Dict("author" => "foo"); @test q == ""
    end
    @testset "test_filter_with_quotation_mark" begin
        f, q = sep("author:\"foo bar\""); @test srch_dict(f) == Dict("author" => "foo bar"); @test q == ""
    end
    @testset "test_filter_and_query" begin
        f, q = sep("author:foo hello world"); @test srch_dict(f) == Dict("author" => "foo"); @test q == "hello world"
    end
    @testset "test_filter_with_quotation_mark_and_query" begin
        f, q = sep("author:\"foo bar\" hello world"); @test srch_dict(f) == Dict("author" => "foo bar"); @test q == "hello world"
    end
    @testset "test_filter_with_unclosed_quotation_mark_and_query" begin
        f, q = sep("author:\"foo bar hello world"); @test srch_dict(f) == Dict(); @test q == "author:\"foo bar hello world"
    end
    @testset "test_filter_with_hyphen_in_value" begin
        f, q = sep("slug:hello-world"); @test srch_dict(f) == Dict("slug" => "hello-world"); @test q == ""
    end
    @testset "test_two_filters_and_query" begin
        f, q = sep("author:\"foo bar\" hello world bar:beer")
        @test srch_dict(f) == Dict("author" => "foo bar", "bar" => "beer"); @test q == "hello world"
    end
    @testset "test_two_filters_with_quotation_marks_and_query" begin
        f, q = sep("author:\"foo bar\" hello world bar:\"two beers\"")
        @test srch_dict(f) == Dict("author" => "foo bar", "bar" => "two beers"); @test q == "hello world"
        f, q = sep("author:'foo bar' hello world bar:'two beers'")
        @test srch_dict(f) == Dict("author" => "foo bar", "bar" => "two beers"); @test q == "hello world"
    end
    @testset "test_return_list_of_multiple_instances_for_same_filter_key" begin
        f, q = sep("foo:test1 hello world foo:test2 foo:\"test3\" foo2:test4")
        @test srch_dict(f) == Dict("foo" => "test3", "foo2" => "test4")
        @test Juango.getlist(f, "foo") == ["test1", "test2", "test3"]
        @test q == "hello world"
    end
end

@testset "TestParseQueryString" begin
    pqs = parse_query_string
    @testset "test_simple_query" begin
        f, q = pqs("hello world"); @test srch_dict(f) == Dict(); @test repr(q) == repr(PlainText("hello world"))
    end
    @testset "test_with_phrase" begin
        for s in ["\"hello world\"", "'hello world'"]
            f, q = pqs(s); @test srch_dict(f) == Dict(); @test repr(q) == repr(Phrase("hello world"))
        end
    end
    @testset "test_with_simple_and_phrase" begin
        for s in ["this is simple \"hello world\"", "this is simple 'hello world'"]
            f, q = pqs(s); @test srch_dict(f) == Dict()
            @test repr(q) == repr(JuangoCMS.And([PlainText("this is simple"), Phrase("hello world")]))
        end
    end
    @testset "test_operator" begin
        for s in ["this is simple \"hello world\"", "this is simple 'hello world'"]
            f, q = pqs(s; operator = "or"); @test srch_dict(f) == Dict()
            @test repr(q) == repr(JuangoCMS.Or([PlainText("this is simple"; operator = "or"), Phrase("hello world")]))
        end
    end
    @testset "test_with_phrase_unclosed" begin
        for s in ["\"hello world", "'hello world"]
            f, q = pqs(s); @test srch_dict(f) == Dict(); @test repr(q) == repr(Phrase("hello world"))
        end
    end
    @testset "test_phrase_with_filter" begin
        for s in ["\"hello world\" author:\"foo bar\" bar:beer", "'hello world' author:'foo bar' bar:beer"]
            f, q = pqs(s); @test srch_dict(f) == Dict("author" => "foo bar", "bar" => "beer"); @test repr(q) == repr(Phrase("hello world"))
        end
    end
    @testset "test_long_queries" begin
        f, q = pqs("0"^60_000); @test srch_dict(f) == Dict(); @test repr(q) == repr(PlainText("0"^60_000))
        f, _ = pqs("a"^60_000 * ":\"foo bar\""); @test srch_dict(f) == Dict("a"^60_000 => "foo bar")
    end
    @testset "test_long_filter_value" begin
        f, _ = pqs("foo:ba" * "r"^60_000); @test srch_dict(f) == Dict("foo" => "ba" * "r"^60_000)
    end
    @testset "test_joined_filters" begin
        f, q = pqs("foo:bar:baz"); @test srch_dict(f) == Dict("foo" => "bar"); @test repr(q) == repr(PlainText(":baz"))
        f, q = pqs("foo:'bar':baz"); @test srch_dict(f) == Dict("foo" => "bar"); @test repr(q) == repr(PlainText(":baz"))
        f, q = pqs("foo:'bar:baz'"); @test srch_dict(f) == Dict("foo" => "bar:baz")
    end
    @testset "test_multiple_phrases" begin
        for s in ["\"hello world\" \"hi earth\"", "'hello world' 'hi earth'"]
            f, q = pqs(s); @test repr(q) == repr(JuangoCMS.And([Phrase("hello world"), Phrase("hi earth")]))
        end
    end
    @testset "test_mixed_phrases_with_filters" begin
        f, q = pqs("\"lord of the rings\" army_1:\"elves\" army_2:'humans'")
        @test srch_dict(f) == Dict("army_1" => "elves", "army_2" => "humans")
        @test repr(q) == repr(Phrase("lord of the rings"))
    end
    @testset "test_apostrophe_in_word" begin
        f, q = pqs("it's"); @test srch_dict(f) == Dict(); @test repr(q) == repr(PlainText("it's"))
    end
    @testset "test_apostrophe_as_phrase_delimiter" begin
        f, q = pqs("'hot cross bun'"); @test srch_dict(f) == Dict(); @test repr(q) == repr(Phrase("hot cross bun"))
    end
    @testset "test_apostrophe_phrase_with_plain_text" begin
        f, q = pqs("recipe 'hot cross bun'"); @test srch_dict(f) == Dict()
        @test repr(q) == repr(JuangoCMS.And([PlainText("recipe"), Phrase("hot cross bun")]))
    end
    @testset "test_multiple_apostrophes_in_words" begin
        f, q = pqs("it's don't"); @test srch_dict(f) == Dict(); @test repr(q) == repr(PlainText("it's don't"))
    end
end

# A pair that shows how balanced_reduce combined things (test_is_balanced's CombinedNode)
struct SrchNode
    a::Any
    b::Any
end
Base.show(io::IO, n::SrchNode) = print(io, "(", n.a isa SrchNode ? repr(n.a) : n.a, " ", n.b isa SrchNode ? repr(n.b) : n.b, ")")

@testset "TestBalancedReduce" begin
    br = JuangoCMS.balanced_reduce
    @testset "test_reduce" begin
        # (Python's reduce tests, as far as they're about values: the ones about Python's iteration protocol and its
        # TypeErrors for wrong arguments don't apply)
        @test br(*, ["a", "b", "c"], "") == "abc"
        @test br(vcat, [["a", "c"], String[], ["d", "w"]], String[]) == ["a", "c", "d", "w"]
        @test br(*, 2:7, 1) == 5040
        @test br(*, 2:20, 1) == 2432902008176640000
        @test br(+, [n * n for n in 0:9]) == 285
        @test br(+, [n * n for n in 0:9], 0) == 285
        @test br(+, Int[], 0) == 0
        @test br(42, ["1"]) == "1"           # (never called with one item)
        @test br(42, String[], "1") == "1"
        @test_throws ArgumentError br(+, [])
        @test br(+, [], nothing) === nothing
        @test br(+, [], 42) == 42
    end
    @testset "test_iterator_usage" begin
        @test br(+, 0:4) == 10
        @test br(+, 0:4, 42) == 52
        @test_throws ArgumentError br(+, 0:-1)
        @test br(+, 0:-1, 42) == 42
        @test br(+, 0:0) == 0
        @test br(+, 0:0, 42) == 42
    end
    @testset "test_is_balanced" begin
        @test repr(br(SrchNode, ["A", "B", "C", "D", "E", "F", "G", "H"])) == "(((A B) (C D)) ((E F) (G H)))"
    end
end

# --- test_indexed_class.py ----------------------------------------------------------------------------------------

@testset "TestContentTypeNames" begin
    @test JuangoCMS.indexed_get_toplevel_content_type(SrchTests.Novel) == "searchtests_book"
    @test JuangoCMS.indexed_get_content_type(SrchTests.Novel) == "searchtests_book_searchtests_novel"
end

@testset "TestSearchFields" begin
    @testset "test_basic" begin
        fields = [SearchField("test"; boost = 100), FilterField("filter_test")]
        @test length(JuangoCMS.get_search_fields(fields)) == 2
        @test length(JuangoCMS.get_searchable_search_fields(fields)) == 1
        @test length(JuangoCMS.get_filterable_search_fields(fields)) == 1
    end
    @testset "test_overriding" begin
        # (of two of one kind with the same name, the last wins: `vcat(search_fields(Page), [...])` overrides Page's)
        fields = [SearchField("test"; boost = 100), SearchField("test")]
        @test length(JuangoCMS.get_search_fields(fields)) == 1
        @test length(JuangoCMS.get_searchable_search_fields(fields)) == 1
        @test length(JuangoCMS.get_filterable_search_fields(fields)) == 0
        field = JuangoCMS.get_search_fields(fields)[1]
        @test field isa SearchField
        @test field.boost === nothing        # (the boost is the override's)
    end
    @testset "test_different_field_types_dont_override" begin
        fields = [SearchField("test"; boost = 100), FilterField("test")]
        @test length(JuangoCMS.get_search_fields(fields)) == 2
        @test length(JuangoCMS.get_searchable_search_fields(fields)) == 1
        @test length(JuangoCMS.get_filterable_search_fields(fields)) == 1
    end
    @testset "test_checking_search_fields" begin
        @test isempty(JuangoCMS.search_field_issues(SrchTests.Book))
        JuangoCMS.with_search_fields(SrchTests.Book, vcat(search_fields(SrchTests.Book), [SearchField("foo")])) do
            errors = JuangoCMS.search_field_issues(SrchTests.Book)
            @test length(errors) == 1
            @test errors[1].level === :warning
            @test errors[1].msg == "Book.search_fields contains non-existent field 'foo'"
            @test errors[1].id == "modelsearch.W004"
        end
    end
end

# --- test_index_functions.py --------------------------------------------------------------------------------------

"A search backend that records what it's asked to index and delete (the tests' DummySearchBackend mock)."
struct SrchDummyBackend <: JuangoCMS.SearchBackend end
const SRCH_DUMMY = Dict{Symbol,Any}(:add => Any[], :delete => Any[], :fail => false)
srch_dummy_reset!() = (empty!(SRCH_DUMMY[:add]); empty!(SRCH_DUMMY[:delete]); SRCH_DUMMY[:fail] = false)
function JuangoCMS.add_object!(::SrchDummyBackend, obj)
    SRCH_DUMMY[:fail] && throw(ArgumentError("Test"))
    push!(SRCH_DUMMY[:add], obj)
end
function JuangoCMS.delete_object!(::SrchDummyBackend, obj)
    SRCH_DUMMY[:fail] && throw(ArgumentError("Test"))
    push!(SRCH_DUMMY[:delete], obj)
end
const SRCH_DUMMY_BACKENDS = Dict("default" => Dict("BACKEND" => params -> SrchDummyBackend()))
srch_test_book() = create(SrchTests.Book; title = "Test", publication_date = Date(2017, 10, 18), number_of_pages = 100)

@testset "TestGetIndexedInstance" begin
    srch_block() do
        @testset "test_gets_instance" begin
            obj = get(objects(SrchTests.Author); id = 1)
            @test JuangoCMS.get_indexed_instance(obj) == obj
        end
        @testset "test_gets_specific_class" begin
            obj = get(objects(SrchTests.Novel); id = 1)
            # (the parent's object gives the specific one)
            inst = JuangoCMS.get_indexed_instance(obj.book_ptr)
            @test inst isa SrchTests.Novel && inst.pk == obj.pk
        end
        @testset "test_blocks_not_in_indexed_objects" begin
            obj = create(SrchTests.Novel; title = "Don't index me!", publication_date = Date(2017, 10, 18), number_of_pages = 100)
            @test JuangoCMS.get_indexed_instance(obj.book_ptr) === nothing
        end
    end
end

@testset "TestInsertOrUpdateObject" begin
    srch_block(; fixture = false, backends = SRCH_DUMMY_BACKENDS) do
        @testset "test_inserts_object" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            JuangoCMS.insert_or_update_object(obj)
            @test last(SRCH_DUMMY[:add]).pk == obj.pk
        end
        @testset "test_doesnt_insert_unsaved_object" begin
            obj = SrchTests.Book(title = "Test", publication_date = Date(2017, 10, 18), number_of_pages = 100)
            srch_dummy_reset!()
            JuangoCMS.insert_or_update_object(obj)
            @test isempty(SRCH_DUMMY[:add])
        end
        @testset "test_catches_index_error" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            SRCH_DUMMY[:fail] = true
            # (the log's Python traceback isn't ported: Julia logs the exception with its backtrace)
            @test_logs (:error, r"Exception raised while adding <Book: Test> into the 'default' search backend") JuangoCMS.insert_or_update_object(obj)
            srch_dummy_reset!()
        end
    end
end

@testset "TestRemoveObject" begin
    srch_block(; fixture = false, backends = SRCH_DUMMY_BACKENDS) do
        @testset "test_removes_object" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            JuangoCMS.remove_object(obj)
            @test last(SRCH_DUMMY[:delete]) === obj
        end
        @testset "test_removes_unsaved_object" begin
            obj = SrchTests.Book(title = "Test", publication_date = Date(2017, 10, 18), number_of_pages = 100)
            srch_dummy_reset!()
            JuangoCMS.remove_object(obj)
            @test last(SRCH_DUMMY[:delete]) === obj
        end
        @testset "test_catches_index_error" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            SRCH_DUMMY[:fail] = true
            @test_logs (:error, r"Exception raised while deleting <Book: Test> from the 'default' search backend") JuangoCMS.remove_object(obj)
            srch_dummy_reset!()
        end
    end
end

@testset "TestSignalHandlers" begin
    # (Wagtail's handlers index on commit, captureOnCommitCallbacks; JuangoCMS's index as the object is saved)
    srch_block(; fixture = false, backends = SRCH_DUMMY_BACKENDS) do
        @testset "test_index_on_create" begin
            srch_dummy_reset!()
            obj = srch_test_book()
            @test last(SRCH_DUMMY[:add]).pk == obj.pk
        end
        @testset "test_index_on_create_with_uuid_primary_key" begin
            srch_dummy_reset!()
            obj = create(SrchTests.AdvertWithCustomUUIDPrimaryKey; text = "Test")
            @test last(SRCH_DUMMY[:add]).pk == obj.pk
        end
        @testset "test_index_on_update" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            obj.title = "Updated test"
            save!(obj)
            @test length(SRCH_DUMMY[:add]) == 1
            @test SRCH_DUMMY[:add][1].title == "Updated test"
        end
        @testset "test_index_on_update_with_uuid_primary_key" begin
            obj = create(SrchTests.AdvertWithCustomUUIDPrimaryKey; text = "Test")
            srch_dummy_reset!()
            obj.text = "Updated test"
            save!(obj)
            @test length(SRCH_DUMMY[:add]) == 1
            @test SRCH_DUMMY[:add][1].text == "Updated test"
        end
        @testset "test_index_on_delete" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            delete!(obj)
            @test last(SRCH_DUMMY[:delete]).title == "Test"
        end
        @testset "test_index_on_delete_with_uuid_primary_key" begin
            obj = create(SrchTests.AdvertWithCustomUUIDPrimaryKey; text = "Test")
            srch_dummy_reset!()
            delete!(obj)
            @test last(SRCH_DUMMY[:delete]).text == "Test"
        end
        @testset "test_do_not_index_fields_omitted_from_update_fields" begin
            obj = srch_test_book()
            srch_dummy_reset!()
            obj.title = "Updated test"
            obj.publication_date = Date(2001, 10, 19)
            save!(obj; update_fields = [:title])
            @test length(SRCH_DUMMY[:add]) == 1
            @test SRCH_DUMMY[:add][1].title == "Updated test"
            @test SRCH_DUMMY[:add][1].publication_date == Date(2017, 10, 18)
        end
    end
end

@testset "TestSignalHandlersSearchDisabled" begin
    srch_block(; fixture = false, backends = SRCH_DUMMY_BACKENDS) do
        srch_dummy_reset!()
        obj = create(SrchTests.UnindexedBook; title = "Test", publication_date = Date(2017, 10, 18), number_of_pages = 100)
        @test isempty(SRCH_DUMMY[:add])
        obj.title = "Updated test"
        save!(obj)
        @test isempty(SRCH_DUMMY[:add])
    end
end

# --- test_related_fields.py ---------------------------------------------------------------------------------------

srch_prefetches(qs) = [p.path for p in qs.prefetch]
srch_selects(qs) = [join(string.(p), "__") for p in qs.related]

@testset "TestSelectOnQuerySet" begin
    sel = JuangoCMS.select_on_queryset
    @testset "test_select_on_queryset_with_foreign_key" begin
        qs = sel(RelatedFields("protagonist", [SearchField("name")]), objects(SrchTests.Novel))
        @test isempty(srch_prefetches(qs))       # (a foreign key is select_related)
        @test "protagonist" in srch_selects(qs)
    end
    @testset "test_select_on_queryset_with_one_to_one" begin
        qs = sel(RelatedFields("book_ptr", [SearchField("title")]), objects(SrchTests.Novel))
        @test isempty(srch_prefetches(qs))
        # (not `"book_ptr" in srch_selects(qs)`: Juango loads a multi-table child with its parent's row, so there's
        # nothing to select_related)
        @test isempty(srch_selects(qs))
    end
    @testset "test_select_on_queryset_with_many_to_many" begin
        qs = sel(RelatedFields("adverts", [SearchField("title")]), objects(SrchTests.ManyToManyBlogPage))
        @test "adverts" in srch_prefetches(qs)   # (a many to many is prefetch_related)
        @test isempty(srch_selects(qs))
    end
    @testset "test_select_on_queryset_with_reverse_foreign_key" begin
        qs = sel(RelatedFields("categories", [RelatedFields("category", [SearchField("name")])]), objects(SrchTests.ManyToManyBlogPage))
        @test "categories" in srch_prefetches(qs)
        @test isempty(srch_selects(qs))
    end
    @testset "test_select_on_queryset_with_reverse_one_to_one" begin
        qs = sel(RelatedFields("novel", [SearchField("subtitle")]), objects(SrchTests.Book))
        @test isempty(srch_prefetches(qs))
        @test "novel" in srch_selects(qs)
    end
    @testset "test_select_on_queryset_with_reverse_many_to_many" begin
        acc = string(only(r.name for r in Juango.related_objects(SrchTests.Advert) if r.related_model === SrchTests.ManyToManyBlogPage))
        @test acc == "manytomanyblogpage"
        qs = sel(RelatedFields(acc, [SearchField("title")]), objects(SrchTests.Advert))
        @test acc in srch_prefetches(qs)
        @test isempty(srch_selects(qs))
    end
    @testset "test_select_on_queryset_with_taggable_manager" begin
        qs = sel(RelatedFields("tags", [SearchField("name")]), objects(SrchTests.Novel))
        @test "tags" in srch_prefetches(qs)
        @test isempty(srch_selects(qs))
    end
end

# --- update_index (Wagtail's TestUpdateIndex in wagtail/search/tests and wagtailcore's test_page_queryset) ----------

@testset "update_index" begin
    srch_block() do
        out = IOBuffer()
        call_command("update_index", "--chunk_size", "5"; stdout = out)
        s = String(take!(out))
        @test occursin("Updating backend: default", s)
        @test occursin("default: Rebuilding index default", s)
        @test occursin("default: indexed ", s)
        b = get_search_backend()
        @test srch_titles(search(b, "JavaScript", SrchTests.Book)) == ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
        # (stale entries go: an object deleted without its post_delete)
        n = count(objects(JuangoCMS.IndexEntry))
        Juango.execute("DELETE FROM searchtests_speaker")
        Juango.execute("DELETE FROM searchtests_agendaitem")
        Juango.execute("DELETE FROM searchtests_meeting WHERE name = ?", Any["Breakfast yoga"])
        call_command("update_index", "--schema-only"; stdout = out)
        @test count(objects(JuangoCMS.IndexEntry)) == n - 1
        @test isempty(collect(search(b, "breakfast", SrchTests.Meeting)))
        call_command("update_index", "--backend", "default"; stdout = out)
        @test count(objects(JuangoCMS.IndexEntry)) == n - 1
    end
    override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database.fallback"))) do
        out = IOBuffer()
        call_command("update_index"; stdout = out)
        @test occursin("Backend 'default' doesn't require rebuilding", String(take!(out)))
    end
end
