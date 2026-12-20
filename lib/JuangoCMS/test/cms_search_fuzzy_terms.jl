# The fuzzy side table (#447): on SQLite and MySQL a Fuzzy search scores only the index entries that share enough
# trigrams (or a close enough word) with the query, found in IndexEntryTerm, kept with the index. Its results and scores
# are those of scoring every entry; the side table follows saves, deletes, rebuilds and its migration. PostgreSQL
# keeps pg_trgm and leaves the table empty. Helpers are named tg_trgm_ (test files share one process).
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SRCH_BT) || include(joinpath(@__DIR__, "cms_search_setup.jl"))

const TG_TRGM_WORDS = ["garden", "kitchen", "window", "history", "river", "mountain", "letter", "winter", "summer",
    "music", "school", "market", "harbour", "forest", "village", "castle", "silver", "golden", "travel", "journey",
    "dinner", "morning", "evening", "station", "bridge", "island", "number", "story", "simple", "modern", "ancient",
    "quiet", "bright", "little", "great", "second", "family", "friend", "stone", "water", "light", "paper", "table"]
const TG_TRGM_RARE = ["python", "javascript", "école", "café", "lave-vaisselle", "über", "naïve", "programming",
    "kitten", "sitting", "Verre", "Façade", "rust", "Björk", "crème", "brûlée"]

"A deterministic pseudo-random sequence (an LCG): the corpus is the same on every run and every database."
mutable struct TgTrgmRng
    x::UInt64
end
tg_trgm_next!(r::TgTrgmRng, n::Int) = (r.x = r.x * 6364136223846793005 + 1442695040888963407; Int((r.x >> 33) % UInt64(n)) + 1)
"A word with a typo now and then: one letter dropped, doubled or swapped for another."
function tg_trgm_word(r::TgTrgmRng)
    w = tg_trgm_next!(r, 25) == 1 ? TG_TRGM_RARE[tg_trgm_next!(r, length(TG_TRGM_RARE))] : TG_TRGM_WORDS[tg_trgm_next!(r, length(TG_TRGM_WORDS))]
    cs = collect(w)
    k = tg_trgm_next!(r, 8)
    i = tg_trgm_next!(r, length(cs))
    k == 1 && length(cs) > 3 && deleteat!(cs, i)
    k == 2 && insert!(cs, i, cs[i])
    k == 3 && (cs[i] = "aeioutrsn"[tg_trgm_next!(r, 9)])
    w = String(cs)
    tg_trgm_next!(r, 6) == 1 ? uppercasefirst(w) : w
end
tg_trgm_text(r::TgTrgmRng, n::Int) = join((tg_trgm_word(r) for _ in 1:n), tg_trgm_next!(r, 10) == 1 ? " - " : " ")

"Index `n` books with titles and summaries of the corpus's words."
function tg_trgm_corpus!(n::Int)
    r = TgTrgmRng(447)
    for i in 1:n
        create(SrchTests.Book; title = tg_trgm_text(r, 1 + tg_trgm_next!(r, 4)), summary = tg_trgm_text(r, 4 + tg_trgm_next!(r, 16)),
               publication_date = Date(2020, 1, 1), number_of_pages = i)
    end
end
"The content type ids a search of books looks in, as the backend puts them in SQL."
tg_trgm_cts() = join(JuangoCMS.descendant_content_type_ids(SrchTests.Book), ", ")
"The side table's rows, by the object id of their entry: `(object_id, ctype, term, word_length, flags)`."
function tg_trgm_rows()
    Set{Tuple{String,Int,String,Int,Int}}(
        (String(r[:object_id]), Int(r[:ctype]), String(r[:term]), Int(r[:word_length]), Int(r[:flags]))
        for r in Juango.execute("SELECT e.object_id, t.ctype, t.term, t.word_length, t.flags FROM cmssearch_indexentryterm t " *
                                "JOIN cmssearch_indexentry e ON e.id = t.entry"))
end
tg_trgm_count() = Int(Juango.execute("SELECT COUNT(*) AS n FROM cmssearch_indexentryterm WHERE entry <> 0")[1][:n])
"The kinds of terms the side table says it holds whole (its markers)."
sp_tm_marks() = sort!([String(r[:term]) for r in Juango.execute("SELECT term FROM cmssearch_indexentryterm WHERE entry = 0")])
"The rows an entry's title and body as stored should give."
function tg_trgm_expected()
    out = Set{Tuple{String,Int,String,Int,Int}}()
    for r in Juango.execute("SELECT object_id, content_type_id, title, body FROM cmssearch_indexentry")
        title = r[:title] isa AbstractString ? String(r[:title]) : ""
        body = r[:body] isa AbstractString ? String(r[:body]) : ""
        for ((term, len), flags) in JuangoCMS.fuzzy_entry_terms(title, body)
            push!(out, (String(r[:object_id]), Int(r[:content_type_id]), term, len, flags))
        end
    end
    out
end
"The backend of the database with these params."
tg_trgm_backend(params) =
    (IS_POSTGRES ? JuangoCMS.PostgresSearchBackend : IS_MYSQL ? JuangoCMS.MySQLSearchBackend : JuangoCMS.SQLiteSearchBackend)(Dict{String,Any}(params))
"A search's results as (title, score) pairs, sorted, and whether the scores come in order."
function tg_trgm_results(b, q)
    rs = collect(annotate_score(search(b, q, SrchTests.Book), :_score))
    scores = [Float64(r._score) for r in rs]
    sort!([(string(r.title), Float64(r._score)) for r in rs]), issorted(scores; rev = true)
end

const TG_TRGM_QUERIES = ["pythn", "javascrip", "Javascript", "ecole", "école", "cafe", "lave", "vaisselle", "gardn",
    "progrmming", "xyz", "a", "über", "uber", "naive", "kiten", "the garden", "silver river", "Verre", "facade",
    "bjork", "creme brulee", "zzzz", "mountain", "histroy", "wnter", "ab"]

@testset "the fuzzy side table ($(SRCH_VENDOR_BACKEND))" begin
    # (a second backend searching by Levenshtein: the table keeps the words as well as the trigrams)
    srch_block(; fixture = false, backends = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND),
                                                  "lev" => Dict("BACKEND" => SRCH_VENDOR_BACKEND, "FUZZY_ALGORITHM" => "levenshtein", "AUTO_UPDATE" => false))) do
        # (the table whole and empty, as its migration leaves a new database's: the saves keep it whole)
        JuangoCMS.rebuild_entry_terms!()
        tg_trgm_corpus!(300)
        n_entries = Int(Juango.execute("SELECT COUNT(*) AS n FROM cmssearch_indexentry")[1][:n])
        @test n_entries == 300
        cts = tg_trgm_cts()

        if IS_POSTGRES
            @testset "PostgreSQL leaves it empty (pg_trgm)" begin
                @test tg_trgm_count() == 0
                @test JuangoCMS.fuzzy_candidate_rows(tg_trgm_backend(Dict()), Fuzzy("pythn"), cts) === nothing
            end
        else
            @testset "kept with the index entries" begin
                @test tg_trgm_count() > 0
                @test tg_trgm_rows() == tg_trgm_expected()
                @test sp_tm_marks() == ["trigrams", "words"]
            end

            @testset "identical results with and without the prefilter" begin
                n = 0
                for algorithm in ["trigram", "levenshtein"], threshold in [0.3, 0.2, 0.5, 0.75, 1.0, 0.0],
                    pb in [0.0, 0.5], unaccent in [false, true]
                    params = Dict("FUZZY_ALGORITHM" => algorithm, "FUZZY_SIMILARITY_THRESHOLD" => threshold, "FUZZY_PREFIX_BOOST" => pb)
                    on = tg_trgm_backend(params)
                    off = tg_trgm_backend(merge(params, Dict("FUZZY_PREFILTER" => false)))
                    for s in TG_TRGM_QUERIES
                        q = Fuzzy(s; unaccent)
                        a, b = JuangoCMS.fuzzy_entry_ranks(on, q, cts), JuangoCMS.fuzzy_entry_ranks(off, q, cts)
                        a == b || @info "differs" algorithm threshold pb unaccent s setdiff(keys(b), keys(a))
                        @test a == b
                        n += length(b)
                    end
                end
                @test n > 1000          # (the queries match plenty)
                # (and through search(): the same objects, the same scores, in order)
                for (params, q) in [(Dict(), Fuzzy("pythn")), (Dict(), Fuzzy("ecole"; unaccent = true)),
                                    (Dict("FUZZY_PREFIX_BOOST" => 0.5), Fuzzy("garden")),
                                    (Dict("FUZZY_ALGORITHM" => "levenshtein", "FUZZY_SIMILARITY_THRESHOLD" => 0.5), Fuzzy("kiten")),
                                    (Dict("FUZZY_ALGORITHM" => "levenshtein"), Fuzzy("cafe"; unaccent = true))]
                    ron, okon = tg_trgm_results(tg_trgm_backend(params), q)
                    roff, okoff = tg_trgm_results(tg_trgm_backend(merge(params, Dict("FUZZY_PREFILTER" => false))), q)
                    @test ron == roff && okon && okoff
                    @test !isempty(ron)
                end
                # (the scores the query reads are the ranks, to the bit: on MySQL they go in as JSON, #462)
                for (params, s) in [(Dict(), "garden"), (Dict("FUZZY_PREFIX_BOOST" => 0.5), "the garden"), (Dict("FUZZY_ALGORITHM" => "levenshtein"), "kiten")]
                    b = tg_trgm_backend(params)
                    ranks = JuangoCMS.fuzzy_entry_ranks(b, Fuzzy(s), cts)
                    @test length(ranks) > 10
                    @test Dict(string(r.pk) => Float64(r._score) for r in annotate_score(search(b, Fuzzy(s), SrchTests.Book), :_score)) == ranks
                end
            end

            @testset "the rows scored fall well below the corpus" begin
                b = tg_trgm_backend(Dict())
                for s in ["pythn", "javascrip", "progrmming"]
                    rows = JuangoCMS.fuzzy_candidate_rows(b, Fuzzy(s; unaccent = true), cts)
                    matches = JuangoCMS.fuzzy_entry_ranks(b, Fuzzy(s; unaccent = true), cts)
                    @test rows !== nothing && length(matches) <= length(rows) < n_entries ÷ 5
                    @test !isempty(matches)
                end
                # (Levenshtein: the entries with a close enough word, which at a low threshold are most of them, as they match)
                lb = tg_trgm_backend(Dict("FUZZY_ALGORITHM" => "levenshtein", "FUZZY_SIMILARITY_THRESHOLD" => 0.7))
                for s in ["javascrip", "progrmming"]
                    rows = JuangoCMS.fuzzy_candidate_rows(lb, Fuzzy(s), cts)
                    @test rows !== nothing && length(rows) < n_entries ÷ 5
                    @test !isempty(JuangoCMS.fuzzy_entry_ranks(lb, Fuzzy(s), cts))
                end
                # (when it can't narrow them: every entry)
                @test JuangoCMS.fuzzy_candidate_rows(tg_trgm_backend(Dict("FUZZY_SIMILARITY_THRESHOLD" => 0.0)), Fuzzy("pythn"), cts) === nothing
                @test JuangoCMS.fuzzy_candidate_rows(tg_trgm_backend(Dict("FUZZY_PREFILTER" => false)), Fuzzy("pythn"), cts) === nothing
                @test JuangoCMS.fuzzy_candidate_rows(b, Fuzzy("!!"), cts) === nothing
            end

            @testset "saves and deletes" begin
                book = create(SrchTests.Book; title = "Ünïcode Gärtner", summary = "lave-vaisselle", publication_date = Date(2020, 1, 1), number_of_pages = 1)
                oid = string(book.pk)
                mine() = Set(x for x in tg_trgm_rows() if x[1] == oid)
                rows = mine()
                ct = Juango.get_for_model(SrchTests.Book).id
                @test (oid, ct, "ünïcode", 7, JuangoCMS.FUZZY_TERM_WORD) in rows
                @test (oid, ct, "unicode", 7, JuangoCMS.FUZZY_TERM_WORD_UNACCENT) in rows
                @test (oid, ct, "gär", 0, JuangoCMS.FUZZY_TERM_TITLE) in rows
                @test (oid, ct, "gar", 0, JuangoCMS.FUZZY_TERM_TITLE_UNACCENT) in rows
                @test (oid, ct, "vai", 0, JuangoCMS.FUZZY_TERM_BODY | JuangoCMS.FUZZY_TERM_BODY_UNACCENT) in rows
                @test (oid, ct, "lave", 4, JuangoCMS.FUZZY_TERM_WORD | JuangoCMS.FUZZY_TERM_WORD_UNACCENT) in rows
                @test tg_trgm_rows() == tg_trgm_expected()
                @test oid in keys(JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(Dict()), Fuzzy("gartner"; unaccent = true), cts))

                book.title = "Zwiebelkuchen"
                Juango.save!(book)
                rows = mine()
                @test !any(x -> x[3] == "gär", rows) && any(x -> x[3] == "zwi", rows)
                @test tg_trgm_rows() == tg_trgm_expected()
                @test !(oid in keys(JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(Dict()), Fuzzy("gartner"; unaccent = true), cts)))
                @test oid in keys(JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(Dict()), Fuzzy("zwiebelkuchn"), cts))

                # (a word over 255 characters: its first 255, lowercased, and its own length, as the Levenshtein similarity
                # compares it)
                w = "X" * repeat("ab", 150)
                long = create(SrchTests.Book; title = "Long", summary = w, publication_date = Date(2020, 1, 1), number_of_pages = 1)
                @test (string(long.pk), ct, lowercase(first(w, 255)), 301, JuangoCMS.FUZZY_TERM_WORD | JuangoCMS.FUZZY_TERM_WORD_UNACCENT) in tg_trgm_rows()
                lq = Fuzzy(repeat("ab", 120))
                lon = JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(Dict("FUZZY_ALGORITHM" => "levenshtein")), lq, cts)
                @test string(long.pk) in keys(lon)
                @test lon == JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(Dict("FUZZY_ALGORITHM" => "levenshtein", "FUZZY_PREFILTER" => false)), lq, cts)
                Juango.delete!(long)

                Juango.delete!(book)
                @test isempty(mine())
                @test tg_trgm_rows() == tg_trgm_expected()
                @test tg_trgm_count() == length(tg_trgm_rows())      # (no rows of entries that are gone)
            end

            @testset "rebuilt by update_index" begin
                before = tg_trgm_rows()
                Juango.execute("DELETE FROM cmssearch_indexentryterm")
                Juango.execute("INSERT INTO cmssearch_indexentryterm (entry, ctype, term, word_length, flags) VALUES (?, ?, ?, ?, ?)",
                               Any[987654321, 1, "zzz", 0, 1])
                @test tg_trgm_count() == 1
                srch_rebuild("default")
                @test tg_trgm_rows() == before
                @test tg_trgm_count() == length(before)
                # (and from the entries alone, as the migration does)
                Juango.execute("DELETE FROM cmssearch_indexentryterm")
                JuangoCMS.rebuild_entry_terms!()
                @test tg_trgm_rows() == before && tg_trgm_count() == length(before)
            end

            @testset "its lookup index dropped while update_index fills it, and made again (#467)" begin
                # (words with quotes and backslashes, which SQLite's inserts pass as parameters, more than a statement takes)
                odd = create(SrchTests.Book; title = "O'Brien's back\\slash", summary = join(("w'$i" for i in 1:1200), " "),
                             publication_date = Date(2020, 1, 1), number_of_pages = 1)
                @test tg_trgm_rows() == tg_trgm_expected()
                @test any(x -> x[3] == "o'brien's", tg_trgm_rows()) && any(x -> x[3] == "back\\slash", tg_trgm_rows())
                before = tg_trgm_rows()
                @test JuangoCMS.term_lookup_index_exists()
                r = JuangoCMS.IndexRebuilder(JuangoCMS.get_index_for_model(get_search_backend("default"), SrchTests.Book))
                JuangoCMS.start_rebuild!(r)
                @test !JuangoCMS.term_lookup_index_exists()
                # (no search reads the table meanwhile: its markers are pending)
                @test JuangoCMS.fuzzy_candidate_rows(tg_trgm_backend(Dict()), Fuzzy("pythn"), cts) === nothing
                # (a rebuild that fails makes it again)
                JuangoCMS.abort_rebuild!(r)
                @test JuangoCMS.term_lookup_index_exists()
                # (one killed midway leaves it out, and the next update_index makes it again)
                JuangoCMS.start_rebuild!(r)
                @test !JuangoCMS.term_lookup_index_exists()
                srch_rebuild("default")
                @test JuangoCMS.term_lookup_index_exists()
                @test tg_trgm_rows() == before && tg_trgm_count() == length(before)
                @test sp_tm_marks() == ["trigrams", "words"]
                @test JuangoCMS.fuzzy_candidate_rows(tg_trgm_backend(Dict()), Fuzzy("pythn"), cts) !== nothing
                # (as does rebuild_entry_terms!, which the migration runs)
                JuangoCMS.drop_term_lookup_index!()
                JuangoCMS.rebuild_entry_terms!()
                @test JuangoCMS.term_lookup_index_exists()
                # (in a transaction: on MySQL, where DDL would commit it, the rebuild leaves it be)
                Juango.atomic() do
                    JuangoCMS.start_rebuild!(r)
                    @test JuangoCMS.term_lookup_index_exists() == IS_MYSQL
                    JuangoCMS.finish_rebuild!(r)
                end
                @test JuangoCMS.term_lookup_index_exists()
                srch_rebuild("default")
                @test tg_trgm_rows() == before
                delete!(odd)
                @test tg_trgm_rows() == tg_trgm_expected()
            end
        end

        @testset "its migration" begin
            before = tg_trgm_rows()
            redirect_stdout(devnull) do
                # (the tables are all there; another test file in this process may have cleared the migration records)
                call_command("migrate", "cmssearch", "--fake")
                call_command("migrate", "cmssearch", "0003_field_texts")
            end
            @test !Juango.table_exists(Juango.backend(), "cmssearch_indexentryterm")
            @test Juango.table_exists(Juango.backend(), "cmssearch_indexentry")
            # (without it, Fuzzy scores every entry, as before)
            b = tg_trgm_backend(Dict())
            @test JuangoCMS.fuzzy_candidate_rows(b, Fuzzy("pythn"), cts) === nothing
            IS_POSTGRES || @test !isempty(JuangoCMS.fuzzy_entry_ranks(b, Fuzzy("pythn"), cts))
            redirect_stdout(devnull) do
                call_command("migrate", "cmssearch")
            end
            @test Juango.table_exists(Juango.backend(), "cmssearch_indexentryterm")
            # (the entries there get their terms)
            @test tg_trgm_rows() == before
            IS_POSTGRES || @test !isempty(before)
        end
    end
end

# --- which terms the side table keeps (#454) ---------------------------------------------------------------------------

"The rows the entries' title and body as stored should give, of these kinds."
function sp_tm_expected(; trigrams::Bool = true, words::Bool = true)
    out = Set{Tuple{String,Int,String,Int,Int}}()
    for r in Juango.execute("SELECT object_id, content_type_id, title, body FROM cmssearch_indexentry")
        title = r[:title] isa AbstractString ? String(r[:title]) : ""
        body = r[:body] isa AbstractString ? String(r[:body]) : ""
        for ((term, len), flags) in JuangoCMS.fuzzy_entry_terms(title, body; trigrams, words)
            push!(out, (String(r[:object_id]), Int(r[:content_type_id]), term, len, flags))
        end
    end
    out
end
"WAGTAILSEARCH_BACKENDS of the database's backend with these params."
sp_tm_backends(params...) = Dict("default" => Dict{String,Any}("BACKEND" => SRCH_VENDOR_BACKEND, params...))
"Whether a Fuzzy query's ranks with the side table are those of scoring every entry."
sp_tm_same(b, q, cts) = JuangoCMS.fuzzy_entry_ranks(b, q, cts) ==
    JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(merge(b.params, Dict("FUZZY_PREFILTER" => false))), q, cts)

@testset "the side table's kinds of terms ($(SRCH_VENDOR_BACKEND))" begin
    IS_POSTGRES || srch_block(; fixture = false, backends = sp_tm_backends()) do
        JuangoCMS.rebuild_entry_terms!()
        @test sp_tm_marks() == ["trigrams"]
        tg_trgm_corpus!(150)
        cts = tg_trgm_cts()
        trg = tg_trgm_backend(Dict())
        lev = tg_trgm_backend(Dict("FUZZY_ALGORITHM" => "levenshtein"))

        @testset "the trigrams, for a backend searching by trigrams" begin
            @test tg_trgm_count() > 0
            @test tg_trgm_rows() == sp_tm_expected(; words = false)
            @test sp_tm_marks() == ["trigrams"]
            @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("pythn"), cts) !== nothing
            @test sp_tm_same(trg, Fuzzy("pythn"), cts) && !isempty(JuangoCMS.fuzzy_entry_ranks(trg, Fuzzy("pythn"), cts))
            # (a Levenshtein search can't use it: it scores every entry)
            @test JuangoCMS.fuzzy_candidate_rows(lev, Fuzzy("kiten"), cts) === nothing
            @test sp_tm_same(lev, Fuzzy("kiten"), cts) && !isempty(JuangoCMS.fuzzy_entry_ranks(lev, Fuzzy("kiten"), cts))
        end

        book = first(order_by(objects(SrchTests.Book), "pk"))
        oid = string(book.pk)
        @testset "none with FUZZY_PREFILTER = false" begin
            override_settings(; WAGTAILSEARCH_BACKENDS = sp_tm_backends("FUZZY_PREFILTER" => false)) do
                book.title = "Zwiebelkuchen"
                Juango.save!(book)
                # (not kept: its old terms are left, and the table isn't whole any more)
                @test sp_tm_marks() == String[]
                @test !any(x -> x[1] == oid && x[3] == "zwi", tg_trgm_rows())
                @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("zwiebelkuchn"), cts) === nothing
                @test oid in keys(JuangoCMS.fuzzy_entry_ranks(trg, Fuzzy("zwiebelkuchn"), cts))
                srch_rebuild("default")
                @test tg_trgm_count() == 0 && sp_tm_marks() == String[]
                cake = create(SrchTests.Book; title = "Pflaumenkuchen", summary = "", publication_date = Date(2020, 1, 1), number_of_pages = 1)
                @test tg_trgm_count() == 0
                @test string(cake.pk) in keys(JuangoCMS.fuzzy_entry_ranks(trg, Fuzzy("pflaumenkuchn"), cts))
            end
        end

        @testset "turned on again: not read until it's rebuilt" begin
            book.title = "Zwiebelkuchen Pythonista"
            Juango.save!(book)
            # (this entry's terms are kept again, but not the others')
            @test any(x -> x[1] == oid && x[3] == "zwi", tg_trgm_rows())
            @test sp_tm_marks() == String[]
            @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("pythn"), cts) === nothing
            @test sp_tm_same(trg, Fuzzy("pflaumenkuchn"), cts) && length(JuangoCMS.fuzzy_entry_ranks(trg, Fuzzy("pflaumenkuchn"), cts)) == 1
            srch_rebuild("default")
            @test sp_tm_marks() == ["trigrams"]
            @test tg_trgm_rows() == sp_tm_expected(; words = false)
            @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("pythn"), cts) !== nothing
            for s in ["pythn", "pflaumenkuchn", "zwiebelkuchn", "kuchen", "gardn", "ecole"]
                @test sp_tm_same(trg, Fuzzy(s), cts)
            end
        end

        @testset "the words, for a backend searching by Levenshtein" begin
            override_settings(; WAGTAILSEARCH_BACKENDS = sp_tm_backends("FUZZY_ALGORITHM" => "levenshtein")) do
                # (a save keeps the words: the trigrams aren't whole any more, and the words not yet)
                Juango.save!(book)
                @test sp_tm_marks() == String[]
                @test any(x -> x[1] == oid && x[4] > 0, tg_trgm_rows()) && !any(x -> x[1] == oid && x[4] == 0, tg_trgm_rows())
                @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("pythn"), cts) === nothing
                @test sp_tm_same(trg, Fuzzy("pythn"), cts)
                srch_rebuild("default")
                @test sp_tm_marks() == ["words"]
                @test tg_trgm_rows() == sp_tm_expected(; trigrams = false)
                @test JuangoCMS.fuzzy_candidate_rows(lev, Fuzzy("kiten"), cts) !== nothing
                @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("pythn"), cts) === nothing
                for s in ["kiten", "pythn", "zwiebelkuchn"]
                    @test sp_tm_same(lev, Fuzzy(s), cts) && sp_tm_same(trg, Fuzzy(s), cts)
                end
            end
        end

        @testset "both kinds for two backends, and a write keeping fewer" begin
            override_settings(; WAGTAILSEARCH_BACKENDS = merge(sp_tm_backends(),
                    Dict("lev" => Dict{String,Any}("BACKEND" => SRCH_VENDOR_BACKEND, "FUZZY_ALGORITHM" => "levenshtein")))) do
                @test JuangoCMS.fuzzy_kept_kinds() == ["trigrams", "words"]
                srch_rebuild("default")
                @test sp_tm_marks() == ["trigrams", "words"]
                @test tg_trgm_rows() == sp_tm_expected()
                # (the two backends index a save the same)
                Juango.save!(book)
                @test sp_tm_marks() == ["trigrams", "words"]
                @test tg_trgm_rows() == sp_tm_expected()
            end
            Juango.save!(book)
            @test sp_tm_marks() == ["trigrams"]
        end

        @testset "update_index fills in the entries it doesn't index again" begin
            srch_rebuild("default")
            # (an entry left behind: its object is no longer among those indexed, get_indexed_objects)
            left = create(SrchTests.Book; title = "Holunderblüte", summary = "", publication_date = Date(2020, 1, 1), number_of_pages = 1)
            Juango.execute("UPDATE searchtests_book SET title = ? WHERE id = ?", Any["Don't index me!", left.pk])
            srch_rebuild("default")
            @test sp_tm_marks() == ["trigrams"]
            @test any(x -> x[1] == string(left.pk) && x[3] == "hol", tg_trgm_rows())
            @test tg_trgm_rows() == sp_tm_expected(; words = false)
            # (and rebuild_entry_terms! fills in those missing)
            Juango.execute("DELETE FROM cmssearch_indexentryterm WHERE entry IN (SELECT id FROM cmssearch_indexentry WHERE object_id = ?)", Any[oid])
            JuangoCMS.rebuild_entry_terms!(["trigrams"]; only_missing = true)
            @test tg_trgm_rows() == sp_tm_expected(; words = false)
            @test sp_tm_marks() == ["trigrams"]
        end

        @testset "a write keeping fewer kinds while update_index runs leaves no marker (#462)" begin
            # (update_index starts; another process, whose backends search by Levenshtein only, saves the book, its
            # entry keeping the words alone; update_index fills in the entries without terms, which this one isn't)
            JuangoCMS.begin_entry_terms_rebuild!(["trigrams"])
            @test !JuangoCMS.fuzzy_terms_complete("trigrams")
            JuangoCMS.write_entry_terms!(Juango.execute("SELECT id, content_type_id, title, body FROM cmssearch_indexentry WHERE object_id = ?", Any[oid]), ["words"])
            JuangoCMS.rebuild_entry_terms!(["trigrams"]; only_missing = true, begun = true)
            @test sp_tm_marks() == String[]
            @test JuangoCMS.fuzzy_candidate_rows(trg, Fuzzy("pythn"), cts) === nothing
            @test sp_tm_same(trg, Fuzzy("pythn"), cts)
            # (with no such write, the rebuild marks the trigrams whole)
            srch_rebuild("default")
            @test sp_tm_marks() == ["trigrams"]
            @test tg_trgm_rows() == sp_tm_expected(; words = false)
            JuangoCMS.begin_entry_terms_rebuild!(["trigrams"])
            JuangoCMS.rebuild_entry_terms!(["trigrams"]; only_missing = true, begun = true)
            @test sp_tm_marks() == ["trigrams"]
        end
    end
end

# --- many matches: SQLite's and MySQL's ranks in a temporary table, PostgreSQL's in SQL (#454) ---------------------------

"`n` books, made in bulk and indexed by update_index: titles and summaries of the corpus's words."
function sp_mm_corpus!(n::Int)
    r = TgTrgmRng(454)
    Juango.bulk_create([SrchTests.Book(; title = tg_trgm_text(r, 1 + tg_trgm_next!(r, 4)), summary = tg_trgm_text(r, 4 + tg_trgm_next!(r, 16)),
                                       publication_date = Date(2020, 1, 1 + i % 28), number_of_pages = i) for i in 1:n]; batch_size = 500)
    srch_rebuild("default")
end

@testset "Fuzzy with many matches ($(SRCH_VENDOR_BACKEND))" begin
    srch_block(; fixture = false, backends = sp_tm_backends("FUZZY_SIMILARITY_THRESHOLD" => 0.2)) do
        IS_POSTGRES && redirect_stdout(devnull) do
            call_command("enable_trigram")
        end
        sp_mm_corpus!(1500)
        b = get_search_backend("default")
        cts = tg_trgm_cts()
        for q in [Fuzzy("gardn river"), Fuzzy("histroy")]
            rs = collect(annotate_score(search(b, q, SrchTests.Book), :_score))
            n = length(rs)
            @test n > 300
            scores = [Float64(r._score) for r in rs]
            # (by score, then by key, down)
            @test all(i -> scores[i] > scores[i + 1] || (scores[i] == scores[i + 1] && rs[i].pk > rs[i + 1].pk), 1:(n - 1))
            if !IS_POSTGRES
                # (the ranks computed here, in their order)
                ranks = JuangoCMS.fuzzy_entry_ranks(b, q, cts)
                @test length(ranks) == n
                expected = sort!([(r, parse(Int, id)) for (id, r) in ranks]; rev = true)
                @test [(Float64(r._score), Int(r.pk)) for r in rs] == expected
            end
            @test count(search(b, q, SrchTests.Book)) == n
            @test [r.pk for r in search(b, q, SrchTests.Book)[1:20]] == [r.pk for r in rs[1:20]]
            @test [r.pk for r in search(b, q, SrchTests.Book)[201:230]] == [r.pk for r in rs[201:230]]
            @test count(search(b, q, SrchTests.Book)[101:Juango.OPEN_END]) == n - 100
            # (the queryset searched filters; and unordered by relevance, by key)
            few = search(b, q, filter(objects(SrchTests.Book); number_of_pages__lte = 700))
            @test [r.pk for r in few] == [r.pk for r in rs if r.number_of_pages <= 700]
            @test [r.pk for r in search(b, q, SrchTests.Book; order_by_relevance = false)] == sort!([r.pk for r in rs]; rev = true)
            @test sum(values(JuangoCMS.facet(search(b, q, SrchTests.Book), :publication_date))) == n
        end
        @test isempty(collect(search(b, Fuzzy("xvxvxvxv"), SrchTests.Book))) && count(search(b, Fuzzy("xvxvxvxv"), SrchTests.Book)) == 0
        if IS_MYSQL
            # (MySQL's way, the keys in a second temporary table, which MariaDB doesn't need, #467)
            two = Juango.is_mariadb(Juango.backend())
            @test JuangoCMS.fuzzy_rank_tables(b, 7, true) == (two ? "cmssearch_fuzzy_rank_7" : "cmssearch_fuzzy_match_7", "cmssearch_fuzzy_rank_7")
            JuangoCMS.FUZZY_REREAD_TEMPORARY[] = false
            try
                @test JuangoCMS.fuzzy_rank_tables(b, 7, true) == ("cmssearch_fuzzy_match_7", "cmssearch_fuzzy_rank_7")
                q = Fuzzy("histroy")
                rs = collect(annotate_score(search(b, q, SrchTests.Book), :_score))
                expected = sort!([(r, parse(Int, id)) for (id, r) in JuangoCMS.fuzzy_entry_ranks(b, q, cts)]; rev = true)
                @test length(rs) > 300
                @test [(Float64(r._score), Int(r.pk)) for r in rs] == expected
                @test count(search(b, q, SrchTests.Book)) == length(expected)
                @test [r.pk for r in search(b, q, SrchTests.Book)[201:230]] == [r.pk for r in rs[201:230]]
            finally
                JuangoCMS.FUZZY_REREAD_TEMPORARY[] = nothing
            end
        end
        # (a key that isn't an integer: kept and compared as text)
        @test JuangoCMS.fuzzy_int_key(SrchTests.Book) && !JuangoCMS.fuzzy_int_key(SrchTests.AdvertWithCustomUUIDPrimaryKey)
        ads = [create(SrchTests.AdvertWithCustomUUIDPrimaryKey; text = t) for t in ["garden river", "gardens", "the gardener's history", "nothing alike"]]
        rs = collect(annotate_score(search(b, Fuzzy("gardn"), SrchTests.AdvertWithCustomUUIDPrimaryKey), :_score))
        @test "garden river" in [string(r.text) for r in rs] && !("nothing alike" in [string(r.text) for r in rs])
        if !IS_POSTGRES
            ranks = JuangoCMS.fuzzy_entry_ranks(b, Fuzzy("gardn"), join(JuangoCMS.descendant_content_type_ids(SrchTests.AdvertWithCustomUUIDPrimaryKey), ", "))
            @test Dict(string(r.pk) => Float64(r._score) for r in rs) == ranks
            @test issorted([Float64(r._score) for r in rs]; rev = true)
        end
        @test count(search(b, Fuzzy("gardn"), SrchTests.AdvertWithCustomUUIDPrimaryKey)) == length(rs)
        foreach(delete!, ads)
        if !IS_POSTGRES
            # (the temporary table emptied after each search; on SQLite, the one connection's)
            IS_MYSQL || @test all(t -> Int(Juango.execute("SELECT COUNT(*) AS n FROM $t")[1][:n]) == 0, ["cmssearch_fuzzy_rank", "cmssearch_fuzzy_rank_int"])
            # (a failing query's ranks go with its transaction)
            @test_throws Exception JuangoCMS.with_search_queryset(qs -> error("boom"), b,
                JuangoCMS.SearchQueryCompiler(b, false, objects(SrchTests.Book), Fuzzy("histroy")), 0, nothing, nothing)
            @test count(search(b, Fuzzy("histroy"), SrchTests.Book)) > 300
            IS_MYSQL || @test all(t -> Int(Juango.execute("SELECT COUNT(*) AS n FROM $t")[1][:n]) == 0, ["cmssearch_fuzzy_rank", "cmssearch_fuzzy_rank_int"])
            # (made only by with_search_queryset)
            @test_throws ArgumentError JuangoCMS.search_queryset(b, JuangoCMS.SearchQueryCompiler(b, false, objects(SrchTests.Book), Fuzzy("histroy")),
                                                                 0, nothing, nothing)
        end
    end
end

# --- #472: fetching a Fuzzy search's candidates faster, with the same results ----------------------------------------
# (helpers named sp_fc_)

"Index `n` books, every one with \"the\" in its summary (a query most entries match) and now and then a rare word."
function sp_fc_corpus!(n::Int)
    r = TgTrgmRng(472)
    Juango.bulk_create([SrchTests.Book(; title = tg_trgm_text(r, 1 + tg_trgm_next!(r, 3)),
                                       summary = "the " * tg_trgm_text(r, 3 + tg_trgm_next!(r, 10)) * (i % 50 == 0 ? " xylophone" : ""),
                                       publication_date = Date(2020, 1, 1), number_of_pages = i) for i in 1:n]; batch_size = 500)
    srch_rebuild("default")
end
"A search's results in order, as `(key, score)`."
sp_fc_results(b, q) = [(string(r.pk), Float64(r._score)) for r in annotate_score(search(b, q, SrchTests.Book), :_score)]
"Whether `(key, score)` results come by score, then by key, down (integer keys)."
sp_fc_ordered(rs) = all(i -> rs[i][2] > rs[i + 1][2] || (rs[i][2] == rs[i + 1][2] && parse(Int, rs[i][1]) > parse(Int, rs[i + 1][1])), 1:(length(rs) - 1))

const SP_FC_QUERIES = ["the", "th", "xylophon", "pythn", "gardn river", "ecole", "histroy", "zzzq", "the garden"]

@testset "Fuzzy candidates: the same results, fetched faster (#472, $(SRCH_VENDOR_BACKEND))" begin
    srch_block(; fixture = false, backends = sp_tm_backends()) do
        IS_POSTGRES && redirect_stdout(devnull) do
            call_command("enable_unaccent")
            call_command("enable_trigram")
            call_command("enable_fuzzystrmatch")
        end
        sp_fc_corpus!(600)
        cts = tg_trgm_cts()
        if !IS_POSTGRES
            @testset "a query most entries match isn't narrowed by the side table; a rare one is" begin
                # ("the" over 20,000 entries: 76,409 rows of its 4 trigrams; "pythn", 6 of them: 47,687; "qqqzzz": 9,917)
                @test !JuangoCMS.fuzzy_prefilter_pays(76_409, 20_000, 4, 2)
                @test JuangoCMS.fuzzy_prefilter_pays(47_687, 20_000, 6, 2)
                @test JuangoCMS.fuzzy_prefilter_pays(9_917, 20_000, 7, 3) && JuangoCMS.fuzzy_prefilter_pays(0, 0, 1, 1) == false
                b = tg_trgm_backend(Dict())
                @test JuangoCMS.fuzzy_candidate_rows(b, Fuzzy("the"), cts) === nothing
                rows = JuangoCMS.fuzzy_candidate_rows(b, Fuzzy("xylophon"), cts)
                @test rows !== nothing && 0 < length(rows) < 60
                # (counted per entry anyway, it gives nearly every entry)
                JuangoCMS.FUZZY_PREFILTER_PROBE[] = false
                try
                    @test length(JuangoCMS.fuzzy_candidate_rows(b, Fuzzy("the"), cts)) > 550
                finally
                    JuangoCMS.FUZZY_PREFILTER_PROBE[] = true
                end
            end
            @testset "the same ranks, narrowed or not, whichever way it's decided" begin
                n = 0
                for algorithm in ["trigram", "levenshtein"], threshold in [0.3, 0.2, 0.6, 1.0], unaccent in [false, true]
                    params = Dict("FUZZY_ALGORITHM" => algorithm, "FUZZY_SIMILARITY_THRESHOLD" => threshold)
                    on, off = tg_trgm_backend(params), tg_trgm_backend(merge(params, Dict("FUZZY_PREFILTER" => false)))
                    for s in SP_FC_QUERIES
                        q = Fuzzy(s; unaccent)
                        expected = JuangoCMS.fuzzy_entry_ranks(off, q, cts)
                        @test JuangoCMS.fuzzy_entry_ranks(on, q, cts) == expected
                        JuangoCMS.FUZZY_PREFILTER_PROBE[] = false
                        try
                            @test JuangoCMS.fuzzy_entry_ranks(on, q, cts) == expected
                        finally
                            JuangoCMS.FUZZY_PREFILTER_PROBE[] = true
                        end
                        n += length(expected)
                    end
                end
                @test n > 5000
            end
        end
        @testset "the results in order, as the query before #472 gives them" begin
            for (params, s, unaccent) in [(Dict(), "the", false), (Dict(), "xylophon", false), (Dict(), "gardn river", false),
                                          (Dict(), "ecole", true), (Dict("FUZZY_SIMILARITY_THRESHOLD" => 0.6), "histroy", false),
                                          (Dict("FUZZY_PREFIX_BOOST" => 0.5), "the garden", false),
                                          (Dict("FUZZY_ALGORITHM" => "levenshtein"), "kiten", false),
                                          (Dict("FUZZY_ALGORITHM" => "levenshtein", "FUZZY_SIMILARITY_THRESHOLD" => 0.5), "cafe", true)]
                b = tg_trgm_backend(params)
                q = Fuzzy(s; unaccent)
                rs = sp_fc_results(b, q)
                @test sp_fc_ordered(rs)
                if IS_POSTGRES
                    # (the matches and ranks of the old match, GREATEST of the two similarities, computed for every entry)
                    sim, sim_ps, rank, rank_ps = JuangoCMS.pg_fuzzy_sql(b, q)
                    tsim, bsim = if get(params, "FUZZY_ALGORITHM", "") == "levenshtein"
                        qv = unaccent ? "LOWER(f_unaccent(CAST(? AS TEXT)))" : "CAST(? AS TEXT)"
                        tf, bf = unaccent ? ("f_unaccent(ie.title_text)", "f_unaccent(ie.body_text)") : ("ie.title_text", "ie.body_text")
                        JuangoCMS.pg_word_levenshtein_sql(tf, qv, length(s)), JuangoCMS.pg_word_levenshtein_sql(bf, qv, length(s))
                    else
                        qv = unaccent ? "f_unaccent(CAST(? AS TEXT))" : "CAST(? AS TEXT)"
                        tf, bf = unaccent ? ("f_unaccent(ie.title_text)", "f_unaccent(ie.body_text)") : ("ie.title_text", "ie.body_text")
                        "word_similarity($qv, $tf)", "word_similarity($qv, $bf)"
                    end
                    old = Juango.execute("SELECT ie.object_id, $rank AS r FROM cmssearch_indexentry ie WHERE ie.content_type_id IN ($cts) AND " *
                                         "GREATEST($tsim, $bsim) >= $(repr(JuangoCMS.fuzzy_threshold(b)))", Any[rank_ps..., sim_ps...])
                    expected = sort!([(String(r[:object_id]), Float64(r[:r])) for r in old]; by = x -> (x[2], parse(Int, x[1])), rev = true)
                else
                    expected = sort!([(id, r) for (id, r) in JuangoCMS.fuzzy_entry_ranks(tg_trgm_backend(merge(params, Dict("FUZZY_PREFILTER" => false))), q, cts)];
                                     by = x -> (x[2], parse(Int, x[1])), rev = true)
                end
                @test rs == expected
                @test !isempty(rs)
                @test count(search(b, q, SrchTests.Book)) == length(expected)
                @test [string(r.pk) for r in search(b, q, SrchTests.Book)[11:30]] == [k for (k, _) in expected[11:min(30, end)]]
            end
        end
        if IS_POSTGRES
            @testset "pg_trgm's threshold set for the query, and back after" begin
                b = tg_trgm_backend(Dict("FUZZY_SIMILARITY_THRESHOLD" => 0.25))
                setting() = String(Juango.execute("SELECT current_setting('pg_trgm.word_similarity_threshold') AS v")[1][:v])
                before = setting()
                @test !isempty(collect(search(b, Fuzzy("xylophon"), SrchTests.Book)))
                @test setting() == before
                Juango.atomic() do
                    Juango.execute("SELECT set_config('pg_trgm.word_similarity_threshold', '0.45', true) AS x")
                    @test !isempty(collect(search(b, Fuzzy("xylophon"), SrchTests.Book)))
                    @test setting() == "0.45"
                end
                @test setting() == before
                # (a threshold the setting can't take: the similarities compared as they are)
                @test !JuangoCMS.pg_trgm_operators(tg_trgm_backend(Dict("FUZZY_SIMILARITY_THRESHOLD" => 1.5)))
                @test isempty(collect(search(tg_trgm_backend(Dict("FUZZY_SIMILARITY_THRESHOLD" => 1.5)), Fuzzy("xylophon"), SrchTests.Book)))
                @test JuangoCMS.pg_fuzzy_sql(b, Fuzzy("x"); operators = true)[1] == "(CAST(? AS TEXT) <% ie.title_text OR CAST(? AS TEXT) <% ie.body_text)"
                # (pg_trgm missing: the operator's error says so)
                e = try JuangoCMS.pg_missing_extension_error(ErrorException("operator does not exist: text <% text")) catch x x end
                @test e isa Juango.NotSupportedError && occursin("enable_trigram", sprint(showerror, e))
            end
        end
    end
end
