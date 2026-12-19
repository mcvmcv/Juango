# Searching some fields only, and fuzzy searches: django-modelsearch's test_postgres_backend.py fuzzy tests
# (test_fuzzy_*, TestPostgresFuzzyThreshold, TestPostgresFuzzyPrefixBoost, TestPostgresFuzzyLevenshtein,
# TestPostgresFuzzyLevenshteinRanking, TestPostgresFuzzyUnaccent) on every database (SQLite's and MySQL's Fuzzy is
# computed in Julia), TestPostgresLanguageTextSearch on PostgreSQL, and the narrowing of `fields` (test_backends.py's test_search_on_individual_field and its neighbours, extended) on
# every database's backend. Helpers are named sp_fz_ (test files share one process).
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SRCH_BT) || include(joinpath(@__DIR__, "cms_search_setup.jl"))

"A book made and indexed (the tests' `_create_and_index`)."
sp_fz_book(title; pages = 100) = create(SrchTests.Book; title = title, publication_date = Date(2020, 1, 1), number_of_pages = pages)
"The titles of the results, in their order."
sp_fz_order(rs) = [string(r.title) for r in rs]

# --- fields: the search narrowed to some fields ----------------------------------------------------------------------

@testset "fields narrowing ($(SRCH_VENDOR_BACKEND))" begin
    srch_block(; backends = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND))) do
        srch_rebuild("default")
        b = get_search_backend("default")
        WESTEROS = sort(["A Game of Thrones", "A Clash of Kings", "A Storm of Swords"])
        @testset "test_search_on_individual_field" begin
            @test srch_titles(search(b, "Westeros Hobbit", SrchTests.Book; fields = ["title"], operator = "or")) == ["The Hobbit"]
        end
        @testset "a field of the model's own table" begin
            @test srch_titles(search(b, "Westeros", SrchTests.Novel; fields = ["setting"])) == WESTEROS
            @test srch_titles(search(b, "Westeros", SrchTests.Novel; fields = ["title"])) == String[]
            @test srch_titles(search(b, "Westeros", SrchTests.Novel; fields = ["title", "setting"])) == WESTEROS
            @test srch_titles(search(b, "Middle Earth", SrchTests.Novel; fields = ["setting"])) ==
                  sort(["The Fellowship of the Ring", "The Two Towers", "The Return of the King", "The Hobbit"])
        end
        @testset "a field of the multi-table parent's table" begin
            @test srch_titles(search(b, "Hobbit", SrchTests.Novel; fields = ["title"])) == ["The Hobbit"]
            @test srch_titles(search(b, "Hobbit", SrchTests.Novel; fields = ["setting"])) == String[]
        end
        @testset "related fields aren't searched" begin
            # (Bilbo Baggins is the hobbit's protagonist, in its index entry's body, but not its setting)
            @test !isempty(collect(search(b, "Bilbo", SrchTests.Novel)))
            @test srch_titles(search(b, "Bilbo", SrchTests.Novel; fields = ["setting"])) == String[]
            @test srch_titles(search(b, "Bilbo", SrchTests.Novel; fields = ["title"])) == String[]
        end
        @testset "or, and, phrase and not in fields" begin
            @test srch_titles(search(b, "Westeros Hobbit", SrchTests.Novel; fields = ["setting"], operator = "or")) == WESTEROS
            @test srch_titles(search(b, "Westeros Hobbit", SrchTests.Novel; fields = ["setting"], operator = "and")) == String[]
            @test srch_titles(search(b, Phrase("middle earth"), SrchTests.Novel; fields = ["setting"])) ==
                  sort(["The Fellowship of the Ring", "The Two Towers", "The Return of the King", "The Hobbit"])
            @test srch_titles(search(b, PlainText("Middle") & ~PlainText("Hobbit"), SrchTests.Novel; fields = ["setting", "title"])) ==
                  sort(["The Fellowship of the Ring", "The Two Towers", "The Return of the King"])
        end
        @testset "a method's field" begin
            # (get_programming_language_display isn't a column: its text is the index's)
            @test srch_titles(search(b, "Python", SrchTests.ProgrammingGuide; fields = ["get_programming_language_display"])) ==
                  sort(["Learning Python", "Two Scoops of Django 1.11"])
            # (narrowed to it: a word of the title isn't found in it, on every database; with a column, either's words are)
            @test srch_titles(search(b, "Learning", SrchTests.ProgrammingGuide; fields = ["get_programming_language_display"])) == String[]
            @test srch_titles(search(b, "Learning", SrchTests.ProgrammingGuide; fields = ["title", "get_programming_language_display"])) ==
                  ["Learning Python"]
            @test srch_titles(search(b, PlainText("Python") & ~PlainText("Learning"), SrchTests.ProgrammingGuide;
                                     fields = ["title", "get_programming_language_display"])) == ["Two Scoops of Django 1.11"]
        end
        @testset "ranking within fields" begin
            rs = collect(search(b, "Westeros", SrchTests.Novel; fields = ["setting"]))
            @test length(rs) == 3
            scored = collect(annotate_score(search(b, "Westeros", SrchTests.Novel; fields = ["setting"]), :_score))
            @test all(r -> r._score isa Real, scored)
            @test srch_titles(search(b, "Westeros", SrchTests.Novel; fields = ["setting"], order_by_relevance = false)) == WESTEROS
        end
        @testset "autocomplete in fields" begin
            @test srch_names(Juango.autocomplete(b, "Georg", SrchTests.Author; fields = ["name"])) == ["George R.R. Martin"]
            @test srch_titles(Juango.autocomplete(b, "Wester", SrchTests.Novel; fields = ["setting"])) == WESTEROS
            @test srch_titles(Juango.autocomplete(b, "Wester", SrchTests.Novel; fields = ["title"])) == String[]
        end
    end
end

# --- Fuzzy: on every database (PostgreSQL's extensions; SQLite's and MySQL's computed in Julia) -------------------------

"""
A block with the database's backend (these params), on PostgreSQL its extensions enabled, the fixture loaded and
indexed or not.
"""
function sp_fz_block(f; params = Dict{String,Any}(), fixture::Bool = true)
    srch_block(; fixture, backends = Dict("default" => merge(Dict{String,Any}("BACKEND" => SRCH_VENDOR_BACKEND), params))) do
        if IS_POSTGRES
            redirect_stdout(devnull) do
                call_command("enable_unaccent")
                call_command("enable_trigram")
                call_command("enable_fuzzystrmatch")
            end
        end
        fixture && srch_rebuild("default")
        f(get_search_backend("default"))
    end
end

let
    @testset "TestPostgresSearchBackend fuzzy ($(SRCH_VENDOR_BACKEND))" begin
        sp_fz_block() do b
            @testset "test_fuzzy_search" begin
                # ("Javascrip" is a typo for "JavaScript")
                @test srch_titles(search(b, Fuzzy("Javascrip"), SrchTests.Book)) == SRCH_JS
            end
            @testset "test_fuzzy_search_single_word" begin
                # ("Pythn": the body's "Python", get_programming_language_display's, matches too)
                titles = srch_titles(search(b, Fuzzy("Pythn"), SrchTests.Book))
                @test "Learning Python" in titles
                @test "Two Scoops of Django 1.11" in titles
            end
            @testset "test_fuzzy_search_no_match" begin
                @test srch_titles(search(b, Fuzzy("xyznonexistent"), SrchTests.Book)) == String[]
            end
            @testset "test_fuzzy_search_exact_match" begin
                @test srch_titles(search(b, Fuzzy("JavaScript"), SrchTests.Book)) == SRCH_JS
            end
            @testset "test_fuzzy_search_with_operator" begin
                @test length(collect(search(b, Fuzzy("Rust Programming"), SrchTests.Book))) > 0
            end
            @testset "test_fuzzy_autocomplete" begin
                @test srch_titles(Juango.autocomplete(b, Fuzzy("Learnin"), SrchTests.Book)) == ["Learning Python"]
            end
            @testset "test_fuzzy_search_without_trigram_extension" begin
                # (Wagtail mocks the error; JuangoCMS's translation of it is tested directly)
                err = ErrorException("function similarity(character varying, unknown) does not exist")
                e = try JuangoCMS.pg_missing_extension_error(err) catch x x end
                @test e isa Juango.NotSupportedError
                @test occursin("pg_trgm", sprint(showerror, e)) && occursin("enable_trigram", sprint(showerror, e))
                other = ErrorException("syntax error")
                @test (try JuangoCMS.pg_missing_extension_error(other) catch x x end) === other
            end
            @testset "the score of a fuzzy match, and its count" begin
                rs = search(b, Fuzzy("Javascrip"), SrchTests.Book)
                @test count(rs) == 2
                @test all(r -> r._score > 0, collect(annotate_score(rs, :_score)))
            end
        end
    end

    @testset "TestPostgresFuzzyThreshold" begin
        sp_fz_block(; params = Dict{String,Any}("FUZZY_SIMILARITY_THRESHOLD" => 0.5)) do b
            @testset "test_fuzzy_threshold_from_settings" begin
                # ("Javsrip" is about 0.375 like "JavaScript": under 0.5)
                @test collect(search(b, Fuzzy("Javsrip"), SrchTests.Book)) == Any[]
            end
            @testset "test_backend_has_threshold_attribute" begin
                @test JuangoCMS.fuzzy_threshold(b) == 0.5
            end
        end
    end

    @testset "TestPostgresFuzzyPrefixBoost" begin
        sp_fz_block(; params = Dict{String,Any}("FUZZY_PREFIX_BOOST" => 0.5)) do b
            @testset "test_backend_has_prefix_boost_attribute" begin
                @test JuangoCMS.fuzzy_prefix_boost(b) == 0.5
            end
            @testset "test_fuzzy_prefix_boost_ranking" begin
                Juango.delete!(filter(objects(SrchTests.Book); title__icontains = "Python"))
                sp_fz_book("Python Programming Guide"; pages = 300)
                sp_fz_book("Learning Python Today"; pages = 300)
                titles = sp_fz_order(search(b, Fuzzy("Python"), SrchTests.Book))
                @test "Python Programming Guide" in titles
                @test "Learning Python Today" in titles
                @test titles[1] == "Python Programming Guide"
            end
        end
    end

    @testset "TestPostgresFuzzyLevenshtein" begin
        sp_fz_block(; params = Dict{String,Any}("FUZZY_ALGORITHM" => "levenshtein")) do b
            @testset "test_backend_has_algorithm_attribute" begin
                @test JuangoCMS.fuzzy_algorithm(b) == "levenshtein"
            end
            @testset "test_levenshtein_fuzzy_search" begin
                @test "Learning Python" in sp_fz_order(search(b, Fuzzy("Pythn"), SrchTests.Book))
            end
            @testset "test_levenshtein_fuzzy_search_no_match" begin
                @test srch_titles(search(b, Fuzzy("xyznonexistent"), SrchTests.Book)) == String[]
            end
            @testset "test_levenshtein_fuzzy_search_exact_match" begin
                @test "Learning Python" in sp_fz_order(search(b, Fuzzy("Python"), SrchTests.Book))
            end
            @testset "test_levenshtein_without_extension" begin
                e = try JuangoCMS.pg_missing_extension_error(ErrorException("function levenshtein(character varying, unknown) does not exist")) catch x x end
                @test e isa Juango.NotSupportedError
                @test occursin("fuzzystrmatch", sprint(showerror, e)) && occursin("enable_fuzzystrmatch", sprint(showerror, e))
            end
        end
    end

    @testset "TestPostgresFuzzyLevenshteinRanking" begin
        params = Dict{String,Any}("FUZZY_ALGORITHM" => "levenshtein", "FUZZY_SIMILARITY_THRESHOLD" => 0.2, "FUZZY_PREFIX_BOOST" => 0.5)
        for (name, run) in [
            "test_verre_prefix_match_ranks_first" => b -> begin
                foreach(sp_fz_book, ["Ampoule de médicament en verre (vide)", "Cloison en verre", "Verre à boire", "Saladier en verre",
                                     "Verre plat (Bâtiment / BTP)"])
                titles = sp_fz_order(search(b, Fuzzy("verre"), SrchTests.Book))
                @test length(titles) == 5
                @test titles[1] in ["Verre à boire", "Verre plat (Bâtiment / BTP)"]
            end,
            "test_hyphenated_word_splitting" => b -> begin
                foreach(sp_fz_book, ["Façade de lave-vaisselle", "Lave-vaisselle", "Lave-linge"])
                titles = sp_fz_order(search(b, Fuzzy("lave"), SrchTests.Book))
                @test length(titles) == 3
                @test titles[1] in ["Lave-vaisselle", "Lave-linge"]
                @test titles[2] in ["Lave-vaisselle", "Lave-linge"]
                @test titles[3] == "Façade de lave-vaisselle"
            end,
            "test_case_insensitive_matching" => b -> begin
                foreach(sp_fz_book, ["Verre à boire", "Foundation"])
                titles = sp_fz_order(search(b, Fuzzy("verre"), SrchTests.Book))
                @test "Verre à boire" in titles
                @test !("Foundation" in titles)
            end]
            @testset "$name" begin
                sp_fz_block(; params, fixture = false) do b
                    run(b)
                end
            end
        end
    end

    @testset "TestPostgresFuzzyUnaccent" begin
        for (name, run) in [
            "test_unaccented_query_matches_accented_title" => b -> begin
                foreach(sp_fz_book, ["École de musique", "Foundation"])
                titles = sp_fz_order(search(b, Fuzzy("ecole"; unaccent = true), SrchTests.Book))
                @test "École de musique" in titles
                @test !("Foundation" in titles)
            end,
            "test_accented_query_matches_accented_title" => b -> begin
                foreach(sp_fz_book, ["École de musique", "Foundation"])
                @test "École de musique" in sp_fz_order(search(b, Fuzzy("école"; unaccent = true), SrchTests.Book))
            end]
            @testset "$name" begin
                sp_fz_block(; fixture = false) do b
                    run(b)
                end
            end
        end
        @testset "test_unaccent_without_extension_raises_helpful_error" begin
            e = try JuangoCMS.pg_missing_extension_error(ErrorException("function f_unaccent(text) does not exist")) catch x x end
            @test e isa Juango.NotSupportedError
            @test occursin("unaccent", sprint(showerror, e)) && occursin("enable_unaccent", sprint(showerror, e))
        end
    end

    IS_POSTGRES && @testset "TestPostgresLanguageTextSearch" begin
        sp_fz_block(; params = Dict{String,Any}("SEARCH_CONFIG" => "dutch"), fixture = false) do b
            book = sp_fz_book("Nu is beter dan nooit"; pages = 333)
            @testset "test_search_language_plain_text" begin
                for q in ["Nu is beter dan nooit", "is beter", "zijn beter", "zij beter dan"]
                    @test [r.pk for r in search(b, q, SrchTests.Book)] == [book.pk]
                end
            end
            @testset "test_search_language_phrase_text" begin
                @test [r.pk for r in search(b, Phrase("Nu is beter"), SrchTests.Book)] == [book.pk]
                @test [r.pk for r in search(b, Phrase("Nu zijn beter"), SrchTests.Book)] == [book.pk]
            end
        end
    end

    if IS_POSTGRES
        @testset "the extension commands" begin
            srch_block(; fixture = false) do
                out = sprint(io -> JuangoCMS.enable_trigram!(; io))
                @test occursin("pg_trgm extension is already enabled.", out)
                @test occursin("Setup complete.", out)
            end
        end
    else
        @testset "the extension commands are PostgreSQL's" begin
            srch_block(; fixture = false) do
                @test_throws Juango.CommandError JuangoCMS.enable_trigram!(; io = devnull)
            end
        end
    end

    # (the similarities computed in Julia, on SQLite and MySQL: pg_trgm's documented values)
    @testset "the in-process similarities" begin
        @test JuangoCMS.fuzzy_word_similarity("word", "two words") ≈ 0.8
        @test JuangoCMS.fuzzy_word_similarity("Javsrip", "JavaScript") ≈ 0.375
        @test JuangoCMS.fuzzy_word_similarity("Javascrip", "JavaScript: The Good Parts") ≈ 0.9
        @test JuangoCMS.fuzzy_word_similarity("xyz", "") == 0.0 && JuangoCMS.fuzzy_word_similarity("", "abc") == 0.0
        @test JuangoCMS.fuzzy_trigram_set("cat") == Set(["  c", " ca", "cat", "at "])
        @test JuangoCMS.fuzzy_levenshtein("kitten", "sitting") == 3 && JuangoCMS.fuzzy_levenshtein("", "abc") == 3
        @test JuangoCMS.fuzzy_word_levenshtein_similarity("pythn", "Learning Python") ≈ 1 - 1 / 6
        @test JuangoCMS.fuzzy_word_levenshtein_similarity("lave", "Façade de lave-vaisselle") == 1.0
        @test JuangoCMS.fuzzy_unaccent("École") == "Ecole"
    end
    # (#462: the similarities read texts without making strings; the string versions they replaced, here, give the same
    # values, on ASCII texts and others, and a query scored against many texts gives each one what it gives alone)
    @testset "the similarities' fast paths agree with the string versions" begin
        let
            words(s) = String[lowercase(m.match) for m in eachmatch(r"[\p{L}\p{N}]+", s)]
            trigrams(w) = (cs = collect("  " * w * " "); String[String(cs[i:(i + 2)]) for i in 1:(length(cs) - 2)])
            function word_similarity(query, text)
                a = Set{String}(t for w in words(query) for t in trigrams(w))
                isempty(a) && return 0.0
                seq = String[t for w in words(text) for t in trigrams(w)]
                hits = Int[i for (i, t) in pairs(seq) if t in a]
                isempty(hits) && return 0.0
                best = 0.0
                for (k, i) in pairs(hits)
                    shared, other, last = Set{String}(), Set{String}(), i
                    for j in hits[k:end]
                        for p in (last + 1):(j - 1)
                            seq[p] in a || push!(other, seq[p])
                        end
                        length(other) > length(a) && break
                        push!(shared, seq[j])
                        last = j
                        best = max(best, length(shared) / (length(a) + length(other)))
                    end
                    best == 1.0 && break
                end
                best
            end
            function levenshtein_similarity(query, text)
                q = lowercase(query)
                best, bestlen = typemax(Int), 0
                for w in split(text, r"[\s\-]+"; keepempty = false)
                    d = JuangoCMS.fuzzy_levenshtein(lowercase(first(w, 255)), q)
                    d < best && (best = d; bestlen = length(w))
                end
                best == typemax(Int) ? 0.0 : 1.0 - best / max(bestlen, length(query), 1)
            end
            alphabet = collect("aabcdeeeghilmnoprstuyAEPT0179 -,.:'\t\nçéÉßøΩжЖ日本ǅﬁ́")
            x = Ref(UInt64(462))          # (an LCG: the same texts on every run)
            next(n) = (x[] = x[] * 6364136223846793005 + 1442695040888963407; Int((x[] >> 33) % UInt64(n)) + 1)
            texts = String[String([alphabet[next(length(alphabet))] for _ in 1:(next(61) - 1)]) for _ in 1:400]
            append!(texts, ["JavaScript: The Good Parts", "two words", "Façade de lave-vaisselle", "the the then other the",
                            "a" ^ 300 * " b", "x-y-z", "  ", ""])
            queries = ["the", "word", "Javsrip", "pythn", "ée", "Ω", "日本", "abc def", "a" ^ 70, "ǅe", "xyz", ""]
            for query in queries
                tq, lq = JuangoCMS.FuzzyTrigramQuery(query), JuangoCMS.FuzzyLevenshteinQuery(query)
                @test all(JuangoCMS.fuzzy_word_similarity(tq, t) === word_similarity(query, t) for t in texts)
                @test all(JuangoCMS.fuzzy_word_levenshtein_similarity(lq, t) === levenshtein_similarity(query, t) for t in texts)
            end
            @test all(JuangoCMS.fuzzy_word_similarity(t[1:min(end, 9)], u) === word_similarity(t[1:min(end, 9)], u)
                      for t in texts[1:40] if isascii(t) for u in texts[1:40])
            # (and the side table's terms of an entry, #447)
            function entry_terms(title, body)
                out = Dict{Tuple{String,Int},Int}()
                for (text, tflag, uflag) in ((title, 1, 2), (body, 4, 8))
                    u = JuangoCMS.fuzzy_unaccent(text)
                    for (t, tf, wf) in (u == text ? ((text, tflag | uflag, 16 | 32),) : ((text, tflag, 16), (u, uflag, 32)))
                        for tg in Set{String}(x for w in words(t) for x in trigrams(w))
                            out[(tg, 0)] = get(out, (tg, 0), 0) | tf
                        end
                        for w in split(t, r"[\s\-]+"; keepempty = false)
                            k = (lowercase(first(w, 255)), length(w))
                            out[k] = get(out, k, 0) | wf
                        end
                    end
                end
                out
            end
            @test all(JuangoCMS.fuzzy_entry_terms(texts[i], texts[i + 1]) == entry_terms(texts[i], texts[i + 1]) for i in 1:(length(texts) - 1))
        end
    end
end

# --- the admin listings' autocomplete warning (Wagtail's TestSnippetListViewWithNonAutocompleteSearchableSnippet and
# TestSnippetChooseWithNonAutocompleteSearchableSnippet) ----------------------------------------------------------------

module SpNacTests
using Juango, JuangoCMS
"(Wagtail's NonAutocompleteSearchableSnippet: indexed, with no AutocompleteField)"
@model struct NonAutocompleteSearchableSnippet
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_nonautocompletesearchablesnippet")
end
JuangoCMS.search_fields(::Type{NonAutocompleteSearchableSnippet}) = [JuangoCMS.SearchField(:text)]
Base.show(io::IO, s::NonAutocompleteSearchableSnippet) = print(io, s.text)
end
redirect_stdout(devnull) do
    Juango.sync_models!(Any[SpNacTests.NonAutocompleteSearchableSnippet]); push!(PORT_MODELS, SpNacTests.NonAutocompleteSearchableSnippet)
end
register_snippet(SpNacTests.NonAutocompleteSearchableSnippet)

@testset "the autocomplete warning on admin listings" begin
    cms_block(; fixture = false) do
        c = Client(); cms_login(c)
        a = create(SpNacTests.NonAutocompleteSearchableSnippet; text = "Hello")
        b = create(SpNacTests.NonAutocompleteSearchableSnippet; text = "World")
        cc = create(SpNacTests.NonAutocompleteSearchableSnippet; text = "Hello World")
        warning = (:warn, r"does not specify any AutocompleteFields")
        # TestSnippetListViewWithNonAutocompleteSearchableSnippet: test_search_hello
        r = @test_logs warning match_mode = :any get(c, reverse_url("cmsadmin:wagtailsnippets_snippetstests_nonautocompletesearchablesnippet:list"); data = Dict("q" => "Hello"))
        items = collect(r.context["page_obj"].object_list)
        @test a in items && !(b in items) && cc in items
        # TestSnippetChooseWithNonAutocompleteSearchableSnippet: test_search_hello
        r = @test_logs warning match_mode = :any get(c, reverse_url("cmsadmin:wagtailsnippetchoosers_snippetstests_nonautocompletesearchablesnippet:choose"); data = Dict("q" => "Hello"))
        items = collect(r.context["results"].object_list)
        @test a in items && !(b in items) && cc in items
    end
end
