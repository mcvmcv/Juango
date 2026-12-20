# Wagtail's search backend tests (django-modelsearch's tests/test_backends.py BackendTests, test_db_backend.py,
# test_sqlite_backend.py, test_postgres_backend.py, test_mysql_backend.py): BackendTests against the fallback backend
# and against the database's own (SQLite's FTS5, PostgreSQL's or MySQL's full-text search, whichever the tests run on).
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SRCH_BT) || include(joinpath(@__DIR__, "cms_search_setup.jl"))

# test_db_backend.py: TestDBBackend (the fallback). Its expectedFailure tests, left out:
const SRCH_FALLBACK_SKIPS = Dict(
    "test_ranking" => "doesn't support ranking", "test_annotate_score" => "doesn't support ranking",
    "test_annotate_score_with_slice" => "doesn't support ranking",
    "test_search_boosting_on_related_fields" => "doesn't support ranking",
    "test_search_child_class_field_from_parent" => "doesn't support searching specific fields",
    "test_search_on_related_fields" => "doesn't support searching related fields",
    "test_search_on_related_fields_reverse_one_to_one" => "doesn't support searching related fields",
    "test_search_on_nested_related_fields" => "doesn't support searching nested related fields",
    "test_search_callable_field" => "doesn't support searching callable fields",
    "test_incomplete_plain_text" => "always icontains, so always autocomplete",
    "test_boost" => "doesn't support Boost()")
srch_run_backend_tests("TestDBBackend", "database.fallback"; skips = SRCH_FALLBACK_SKIPS)

# test_sqlite_backend.py / test_postgres_backend.py / test_mysql_backend.py: BackendTests against the database's own
const SRCH_VENDOR_SKIPS = IS_POSTGRES || IS_MYSQL ? Dict{String,String}() : Dict(
    # (TestSQLiteSearchBackend's skips)
    "test_search_boosting_on_related_fields" => "the SQLite backend doesn't support boosting",
    "test_boost" => "the SQLite backend doesn't support boosting")
srch_run_backend_tests(IS_POSTGRES ? "TestPostgresSearchBackend" : IS_MYSQL ? "TestMySQLSearchBackend" : "TestSQLiteSearchBackend",
                       SRCH_VENDOR_BACKEND; skips = SRCH_VENDOR_SKIPS)

# --- the backend's own tests (test_sqlite_backend.py, test_postgres_backend.py, test_mysql_backend.py) -------------

srch_block(; backends = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND))) do
    srch_rebuild("default")
    b = get_search_backend("default")
    @testset "test_index_entry_model" begin
        book = get(objects(SrchTests.Book); title = "Programming Rust")
        ct = get_for_model(SrchTests.Book)
        index_entry = get(objects(JuangoCMS.IndexEntry); object_id = string(book.id), content_type = ct)
        @test index_entry.model == "book"
        @test sprint(show, index_entry) == "book: Programming Rust"
        # (its SQLiteFTSIndexEntry part isn't ported: JuangoCMS's FTS5 table isn't a model)
    end
    # (test_get_search_field_for_related_fields: an expectedFailure of a compiler method JuangoCMS doesn't have)
    if IS_POSTGRES
        @testset "test_search_tsquery_chars" begin
            # (tsquery's characters are escaped, so no syntax error)
            for q in ["L'amour piqué par une abeille", "'starting quote", "ending quote'", "double quo''te", "triple quo'''te",
                      "Something:B", "Something:*", "Something:A*BCD", "first & second", "first | second", "first & !second",
                      "first <-> second"]
                @test srch_titles(search(b, q, SrchTests.Book)) == String[]
            end
        end
        @testset "test_autocomplete_tsquery_chars" begin
            for q in ["L'amour piqué par une abeille", "'starting quote", "ending quote'", "double quo''te", "triple quo'''te",
                      "backslash\\", "Something:B", "Something:*", "Something:A*BCD", "first & second", "first | second",
                      "first & !second", "first <-> second"]
                @test srch_titles(Juango.autocomplete(b, q, SrchTests.Book)) == String[]
            end
        end
        # (test_fuzzy_*, TestPostgresFuzzyThreshold, TestPostgresFuzzyPrefixBoost, TestPostgresFuzzyLevenshtein*: in
        # cms_search_fuzzy.jl, on every database)
    end
    if IS_MYSQL
        @testset "test_empty_search" begin
            for q in ["", " ", "*"]
                @test srch_titles(search(b, q, objects(SrchTests.Book))) == String[]
            end
        end
        @testset "test_empty_autocomplete" begin
            for q in ["", " ", "*"]
                @test srch_titles(Juango.autocomplete(b, q, objects(SrchTests.Book))) == String[]
            end
        end
        @testset "test_symbols_in_search_term" begin
            # (symbols as words of their own are left out)
            for q in ["javascript @ parts", "javascript parts @", "@ javascript parts"]
                @test srch_titles(search(b, q, objects(SrchTests.Book))) == ["JavaScript: The good parts"]
            end
            # (words with symbols aren't the same words without them)
            @test srch_titles(search(b, "java@script parts", objects(SrchTests.Book))) == String[]
        end
        @testset "test_autocomplete_with_symbols" begin
            @test srch_titles(Juango.autocomplete(b, "parts javasc*", objects(SrchTests.Book))) == ["JavaScript: The good parts"]
        end
        # (test_lexeme_validation: JuangoCMS's MySQL backend has no Lexeme class)
    end
    @testset "test_reset_indexes" begin
        # (after reset_indexes!, nothing is found)
        JuangoCMS.reset_indexes!(b)
        @test count(search(b, "JavaScript", SrchTests.Book)) == 0
    end
end

# (#467: InnoDB's relevance counts in the entries deleted since its full-text index was last optimized, so a word many
# deleted entries had weighs less than nothing, and squared, ranks above a rarer one. optimize_search_index rebuilds it.)
srch_block(; fixture = false, backends = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND))) do
    @testset "ranking after many deletes, the index optimized (#467)" begin
        b = get_search_backend("default")
        book(t, i) = SrchTests.Book(; title = t, publication_date = Date(2020, 1, 1), number_of_pages = i)
        Juango.bulk_create([book("alpha filler$i", i) for i in 1:400]; batch_size = 200)
        srch_rebuild("default")
        # (the books saved and deleted one by one: their entries taken out as they go)
        for o in collect(objects(SrchTests.Book))
            delete!(o)
        end
        @test count(objects(JuangoCMS.IndexEntry)) == 0
        for (i, t) in enumerate(["alpha one", "alpha two", "alpha six", "beta ten", ("gamma$i" for i in 1:4)...])
            save!(book(t, i))
        end
        top() = string(first(search(b, "alpha beta", SrchTests.Book; operator = "or")).title)
        # (on MySQL, before: an alpha book first, its word's weight log10(8 / 403) squared, beta's log10(8) squared)
        IS_MYSQL && @test top() != "beta ten"
        out = IOBuffer()
        call_command("optimize_search_index"; stdout = out)
        @test occursin(IS_MYSQL ? "default: Optimized the full-text index" : "No index to optimize", String(take!(out)))
        # (the rarer word ranks the book with it first)
        @test top() == "beta ten"
        @test count(search(b, "alpha beta", SrchTests.Book; operator = "or")) == 4
        # (update_index optimizes it at its end when entries were deleted or changed since, #472: none were)
        out = IOBuffer()
        call_command("update_index", "--backend", "default"; stdout = out)
        @test !occursin("Optimized the full-text index", String(take!(out)))
        # (and its writes leave InnoDB's count of the rows, which the relevance divides by: upserts took one off a row;
        # MySQL 8's information_schema caches it)
        IS_MYSQL && Juango.is_mariadb(Juango.backend()) && @test Int(Juango.execute("SELECT TABLE_ROWS AS n FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?",
                                             Any[JuangoCMS.INDEX_TABLE])[1][:n]) == 8
        @test top() == "beta ten"
        # (not in a transaction, which OPTIMIZE TABLE would commit)
        @test Juango.atomic(() -> JuangoCMS.optimize_index!(b)) == false
    end
end

# (#472: OPTIMIZE TABLE blocks writes to the index table while it copies it, so update_index runs it only when the
# entries deleted or changed since are FULLTEXT_OPTIMIZE_RATIO of them or more, as the writes note them)
srch_block(; fixture = false, backends = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND))) do
    @testset "update_index optimizes only after many deletes and changes (#472)" begin
        b = get_search_backend("default")
        changes() = JuangoCMS.fulltext_changes()[1]
        optimized(args...) = (out = IOBuffer(); call_command(args...; stdout = out); occursin("Optimized the full-text index", String(take!(out))))
        book(t, i) = SrchTests.Book(; title = t, publication_date = Date(2020, 1, 1), number_of_pages = i)
        Juango.bulk_create([book("alpha filler$i", i) for i in 1:400]; batch_size = 200)
        srch_rebuild("default")
        # (indexed for the first time: nothing deleted, nothing to optimize)
        @test changes() == 0
        @test !optimized("update_index", "--backend", "default")
        for o in collect(objects(SrchTests.Book))
            delete!(o)
        end
        @test changes() == (IS_MYSQL ? 400 : 0)
        for (i, t) in enumerate(["alpha one", "alpha two", "alpha six", "beta ten", ("gamma$i" for i in 1:6)...])
            save!(book(t, i))
        end
        top() = string(first(search(b, "alpha beta", SrchTests.Book; operator = "or")).title)
        IS_MYSQL && @test top() != "beta ten"
        # (many: optimized, the notes gone with what they noted)
        @test optimized("update_index", "--backend", "default") == IS_MYSQL
        @test top() == "beta ten"
        @test changes() == 0
        # (an update_index that changes no text, and saves that change none, note nothing)
        @test !optimized("update_index", "--backend", "default")
        foreach(save!, collect(objects(SrchTests.Book)))
        @test changes() == 0
        # (a delete and a changed title: 2 of 9 entries, past 0.1)
        delete!(first(filter(objects(SrchTests.Book); title = "gamma6")))
        g = first(filter(objects(SrchTests.Book); title = "gamma5"))
        g.title = "gamma five"
        save!(g)
        @test changes() == (IS_MYSQL ? 2 : 0)
        # (a ratio they don't reach: not optimized; the command's --if-needed as update_index, without it always)
        override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND, "FULLTEXT_OPTIMIZE_RATIO" => 0.5))) do
            @test !optimized("update_index", "--backend", "default")
            @test !optimized("optimize_search_index", "--if-needed")
            @test changes() == (IS_MYSQL ? 2 : 0)
        end
        @test optimized("optimize_search_index", "--if-needed") == IS_MYSQL
        @test changes() == 0
        @test !optimized("optimize_search_index", "--if-needed")
        @test optimized("optimize_search_index") == IS_MYSQL
        # (update_index's own deletes, of entries whose objects are gone, are noted)
        Juango.execute("DELETE FROM searchtests_book WHERE title = ?", Any["gamma1"])
        override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND, "FULLTEXT_OPTIMIZE_RATIO" => 0.5))) do
            @test !optimized("update_index", "--backend", "default")
        end
        @test changes() == (IS_MYSQL ? 1 : 0)
        # (and the migration takes the changes made before it to be every entry: the next update_index optimizes)
        Juango.execute("DELETE FROM cmssearch_indexentrychange")
        JuangoCMS.seed_fulltext_changes!()
        @test changes() == (IS_MYSQL ? 8 : 0)
        @test optimized("update_index", "--backend", "default") == IS_MYSQL
        @test changes() == 0
    end
end

srch_block(; backends = Dict("default" => Dict("BACKEND" => "database.fallback"))) do
    @testset "TestDBBackend.test_reset_indexes" begin
        # (no index to reset: the search still finds them)
        b = get_search_backend("default")
        JuangoCMS.reset_indexes!(b)
        @test count(search(b, "JavaScript", SrchTests.Book)) == 2
    end
end

@testset "test_weights" begin
    # (Wagtail runs it on PostgreSQL; the weights are worked out the same everywhere. The boosts are the indexed
    # models': Book's, Novel's, Page's, Image's and Document's, the same set as Wagtail's test project)
    JuangoCMS.set_weights!()
    @test JuangoCMS.BOOSTS_WEIGHTS == [(10, 'A'), (2, 'B'), (0.5, 'C'), (0.25, 'D')]
    @test JuangoCMS.WEIGHTS_VALUES == [0.025, 0.05, 0.2, 1.0]
    gw = JuangoCMS.get_weight
    @test gw(15) == 'A'
    @test gw(10) == 'A'
    @test gw(9.9) == 'B'
    @test gw(2) == 'B'
    @test gw(1.9) == 'C'
    @test gw(0) == 'D'
    @test gw(-1) == 'D'
    dbw = JuangoCMS.determine_boosts_weights
    @test dbw([1]) == [(1, 'A'), (0, 'B'), (0, 'C'), (0, 'D')]
    @test dbw([-1]) == [(-1, 'A'), (-1, 'B'), (-1, 'C'), (-1, 'D')]
    @test dbw([-1, 1, 2]) == [(2, 'A'), (1, 'B'), (-1, 'C'), (-1, 'D')]
    @test dbw([0, 1, 2, 3]) == [(3, 'A'), (2, 'B'), (1, 'C'), (0, 'D')]
    @test dbw([0, 0.25, 0.75, 1, 1.5]) == [(1.5, 'A'), (1, 'B'), (0.5, 'C'), (0, 'D')]
    @test dbw([0, 1, 2, 3, 4, 5, 6]) == [(6, 'A'), (4, 'B'), (2, 'C'), (0, 'D')]
    @test dbw([-2, -1, 0, 1, 2, 3, 4]) == [(4, 'A'), (2, 'B'), (0, 'C'), (-2, 'D')]
end

# --- TestBackendLoader --------------------------------------------------------------------------------------------

override_settings(; INSTALLED_APPS = SRCH_APPS, WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "wagtail.search.backends.database"))) do
    # (test_import_by_*_unknown_db_vendor mock the connection's vendor; the fallback without the cmssearch app is tested below)
    VT = IS_POSTGRES ? JuangoCMS.PostgresSearchBackend : IS_MYSQL ? JuangoCMS.MySQLSearchBackend : JuangoCMS.SQLiteSearchBackend
    @testset "test_import_by_name_$(nameof(VT))" begin
        @test get_search_backend("default") isa VT
    end
    @testset "test_import_by_path_$(nameof(VT))" begin
        @test get_search_backend("wagtail.search.backends.database") isa VT
        @test get_search_backend("modelsearch.backends.database") isa VT
    end
    @testset "test_import_by_full_path_$(nameof(VT))" begin
        @test get_search_backend("modelsearch.backends.database.SearchBackend") isa VT
    end
    @testset "test_nonexistent_backend_import" begin
        @test_throws JuangoCMS.InvalidSearchBackendError get_search_backend("modelsearch.backends.doesntexist")
    end
    @testset "test_nonexistent_backend_import_from_config" begin
        override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "modelsearch.backends.database"),
                                                          "nonexistent" => Dict("BACKEND" => "modelsearch.backends.doesnotexist"))) do
            @test_throws JuangoCMS.InvalidSearchBackendError get_search_backend("nonexistent")
        end
    end
    @testset "test_invalid_backend_import" begin
        @test_throws JuangoCMS.InvalidSearchBackendError get_search_backend("I'm not a backend!")
    end
    @testset "test_get_search_backends" begin
        backends = JuangoCMS.get_search_backends()
        @test length(backends) == 1
        @test backends[1] isa JuangoCMS.SearchBackend
    end
    @testset "test_get_search_backends_with_no_default_defined" begin
        override_settings(; WAGTAILSEARCH_BACKENDS = Dict()) do
            backends = JuangoCMS.get_search_backends()
            @test length(backends) == 1
            @test backends[1] isa JuangoCMS.SearchBackend
        end
    end
    @testset "test_get_search_backends_multiple" begin
        override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "modelsearch.backends.database"),
                                                          "another-backend" => Dict("BACKEND" => "modelsearch.backends.database"))) do
            @test length(JuangoCMS.get_search_backends()) == 2
        end
    end
    @testset "test_get_search_backends_with_auto_update" begin
        @test length(JuangoCMS.get_search_backends(; with_auto_update = true)) == 1     # (auto update is the default)
    end
    override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "modelsearch.backends.database", "AUTO_UPDATE" => false))) do
        @testset "test_get_search_backends_with_auto_update_disabled" begin
            @test length(JuangoCMS.get_search_backends(; with_auto_update = true)) == 0
        end
        @testset "test_get_search_backends_without_auto_update_disabled" begin
            @test length(JuangoCMS.get_search_backends()) == 1
        end
    end
end
@testset "the database backend without the cmssearch app is the fallback" begin
    override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database"))) do
        @test get_search_backend("default") isa JuangoCMS.DatabaseSearchBackend
    end
end
