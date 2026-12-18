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
tg_trgm_count() = Int(Juango.execute("SELECT COUNT(*) AS n FROM cmssearch_indexentryterm")[1][:n])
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
    srch_block(; fixture = false, backends = Dict("default" => Dict("BACKEND" => SRCH_VENDOR_BACKEND))) do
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
