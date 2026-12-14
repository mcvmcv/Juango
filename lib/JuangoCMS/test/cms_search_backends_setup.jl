# Wagtail's BackendTests (django-modelsearch's tests/test_backends.py), as a list of tests the backend test files
# (cms_search_backends*.jl) run against each database backend: `srch_bt(name) do b, bname ... end` adds one, run with
# the search fixture loaded and the backend's index rebuilt (`b` is the backend, `bname` its WAGTAILSEARCH_BACKENDS
# name). Tests that change the data (`mutates = true`) run with a fixture of their own. Included once, by cms_search_setup.jl.
const SRCH_BT = Tuple{String,Bool,Function}[]
srch_bt(f, name; mutates::Bool = false) = push!(SRCH_BT, (name, mutates, f))


const SRCH_JS = ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
srch_set(rs) = Set(Any[r.pk for r in rs])

# --- search -------------------------------------------------------------------------------------------------------

srch_bt("test_search_simple") do b, bname
    results = search(b, "JavaScript", SrchTests.Book)
    @test srch_titles(results) == SRCH_JS
    @test results.model === SrchTests.Book
end
srch_bt("test_search_via_queryset") do b, bname
    @test srch_titles(search(objects(SrchTests.Book), "JavaScript"; backend = bname)) == SRCH_JS
end
srch_bt("test_search_via_queryset_with_filter") do b, bname
    @test srch_titles(search(filter(objects(SrchTests.Book); number_of_pages__gt = 500), "JavaScript"; backend = bname)) == ["JavaScript: The Definitive Guide"]
end
srch_bt("test_search_via_queryset_with_order_by_param") do b, bname
    @test [r.title for r in search(objects(SrchTests.Book), "JavaScript"; backend = bname, order_by = "number_of_pages")] ==
          ["JavaScript: The good parts", "JavaScript: The Definitive Guide"]
    @test [r.title for r in search(objects(SrchTests.Book), "JavaScript"; backend = bname, order_by = "-number_of_pages")] ==
          ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
end
srch_bt("test_search_count") do b, bname
    @test count(search(b, "JavaScript", SrchTests.Book)) == 2
end
srch_bt("test_search_blank") do b, bname
    @test isempty(collect(search(b, "", SrchTests.Book)))      # blank searches never return anything
end
srch_bt("test_search_all") do b, bname
    @test srch_set(search(b, MATCH_ALL, SrchTests.Book)) == srch_set(objects(SrchTests.Book))
end
srch_bt("test_search_match_none") do b, bname
    @test isempty(collect(search(b, MATCH_NONE, SrchTests.Book)))
end
srch_bt("test_search_not_match_none") do b, bname
    @test srch_set(search(b, JuangoCMS.Not(MATCH_NONE), SrchTests.Book)) == srch_set(objects(SrchTests.Book))
end
srch_bt("test_search_not_match_all") do b, bname
    @test isempty(collect(search(b, JuangoCMS.Not(MATCH_ALL), SrchTests.Book)))
end
srch_bt("test_search_or_match_none") do b, bname
    @test srch_titles(search(b, PlainText("javascript") | MATCH_NONE, SrchTests.Book)) == SRCH_JS
end
srch_bt("test_search_or_match_all") do b, bname
    @test srch_set(search(b, PlainText("javascript") | MATCH_ALL, SrchTests.Book)) == srch_set(objects(SrchTests.Book))
end
srch_bt("test_search_and_match_all") do b, bname
    @test srch_titles(search(b, PlainText("javascript") & MATCH_ALL, SrchTests.Book)) == SRCH_JS
end
srch_bt("test_search_and_match_none") do b, bname
    @test isempty(collect(search(b, PlainText("javascript") & MATCH_NONE, SrchTests.Book)))
end
srch_bt("test_search_does_not_return_results_from_wrong_model") do b, bname
    # (wagtail#10188: a term matching another model's object mustn't return the object with the same id)
    @test isempty(collect(search(b, "thrones", SrchTests.Author)))
end
srch_bt("test_ranking") do b, bname
    # (also tests the "or" operator)
    results = collect(search(b, "JavaScript Definitive", SrchTests.Book; operator = "or"))
    @test [r.title for r in results] == ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
    @test results[1].title == "JavaScript: The Definitive Guide"
    results = collect(search(b, "JavaScript good", SrchTests.Book; operator = "or"))
    @test [r.title for r in results] == ["JavaScript: The good parts", "JavaScript: The Definitive Guide"]
end
srch_bt("test_annotate_score") do b, bname
    for r in annotate_score(search(b, "JavaScript", SrchTests.Book), "_score")
        @test r._score isa Float64
    end
end
srch_bt("test_annotate_score_with_slice") do b, bname
    # (wagtail#3431: the score wasn't passed on to the sliced results)
    for r in annotate_score(search(b, "JavaScript", SrchTests.Book), "_score")[1:10]
        @test r._score isa Float64
    end
end
srch_bt("test_multiple_slice") do b, bname
    @test length(search(b, MATCH_ALL, SrchTests.Book)[1:3][1:6]) == 3
end
srch_bt("test_count_should_respect_slicing") do b, bname
    @test count(search(b, MATCH_ALL, SrchTests.Book)[3:5]) == 3
end
srch_bt("test_count_cache") do b, bname
    results = search(b, "JavaScript", SrchTests.Book)
    @test count(results) == 2
    n, q = Juango.count_queries(() -> count(results))
    @test n == 2
    @test q == 0
end
srch_bt("test_results_cache") do b, bname
    results = search(b, "JavaScript", SrchTests.Book)
    @test length(collect(results)) == 2
    (n, m), q = Juango.count_queries(() -> (count(results), length(collect(results))))
    @test n == 2 && m == 2
    @test q == 0
end
srch_bt("test_search_and_operator") do b, bname
    # (not "JavaScript: The good parts": it doesn't have "Definitive")
    @test srch_titles(search(b, "JavaScript Definitive", SrchTests.Book; operator = "and")) == ["JavaScript: The Definitive Guide"]
end
srch_bt("test_search_on_child_class") do b, bname
    results = collect(search(b, MATCH_ALL, SrchTests.Novel))
    @test srch_set(results) == srch_set(objects(SrchTests.Novel))
    @test all(r -> r isa SrchTests.Novel, results)
end
srch_bt("test_search_child_class_field_from_parent") do b, bname
    # ("Westeros" is only in SrchTests.Novel.setting; the results are Books)
    results = search(b, "Westeros", SrchTests.Book)
    @test srch_titles(results) == sort(["A Game of Thrones", "A Clash of Kings", "A Storm of Swords"])
    @test results[1] isa SrchTests.Book
end
srch_bt("test_search_on_individual_field") do b, bname
    # (doesn't search SrchTests.Novel.setting, so none of the novels set in "Westeros")
    @test srch_titles(search(b, "Westeros Hobbit", SrchTests.Book; fields = ["title"], operator = "or")) == ["The Hobbit"]
end
srch_bt("test_search_on_no_fields") do b, bname
    @test srch_titles(search(b, "hobbit", SrchTests.Book; fields = String[])) == String[]
end
srch_bt("test_search_on_unknown_field") do b, bname
    @test_throws JuangoCMS.IndexFieldError collect(search(b, "Westeros Hobbit", SrchTests.Book; fields = ["unknown"], operator = "or"))
end
srch_bt("test_search_on_non_searchable_field") do b, bname
    @test_throws JuangoCMS.IndexFieldError collect(search(b, "Westeros Hobbit", SrchTests.Book; fields = ["number_of_pages"], operator = "or"))
end
srch_bt("a search narrowed to a method field searches its own text (Juango's)") do b, bname
    # (get_programming_language_display: "JavaScript" is the JavaScript guides' language; not the fallback backend's, which
    # doesn't narrow by methods)
    b isa JuangoCMS.IndexedSearchBackend || return
    @test srch_titles(search(b, "JavaScript", SrchTests.ProgrammingGuide; fields = ["get_programming_language_display"])) == SRCH_JS
    if b isa JuangoCMS.PostgresSearchBackend
        # (on PostgreSQL the method's own text, not the entry's body: "Flanagan" is an author's, in the body)
        @test isempty(srch_titles(search(b, "Flanagan", SrchTests.ProgrammingGuide; fields = ["get_programming_language_display"])))
        @test !isempty(srch_titles(search(b, "Flanagan", SrchTests.ProgrammingGuide)))
    end
end
srch_bt("test_search_on_related_fields") do b, bname
    @test srch_titles(search(b, "Bilbo Baggins", SrchTests.Novel)) ==
          sort(["The Hobbit", "The Fellowship of the Ring", "The Two Towers", "The Return of the King"])
end
srch_bt("test_search_on_related_fields_reverse_one_to_one") do b, bname
    # ("hobbit" is in Bilbo Baggins's entry through RelatedFields("novel_as_protagonist"))
    @test srch_names(search(b, "hobbit", SrchTests.Character)) == ["Bilbo Baggins"]
end
srch_bt("test_search_boosting_on_related_fields") do b, bname
    # (Bilbo Baggins is the protagonist of "The Hobbit", and the protagonist is boosted more than other characters)
    results = collect(search(b, "Bilbo Baggins", SrchTests.Novel))
    @test results[1].title == "The Hobbit"
    @test srch_titles(results[2:end]) == sort(["The Fellowship of the Ring", "The Two Towers", "The Return of the King"])
end
srch_bt("test_search_on_nested_related_fields") do b, bname
    @test srch_names(search(b, "Doyle", SrchTests.Meeting)) == ["Stand-up meeting"]
end
srch_bt("test_search_callable_field") do b, bname
    # ("Two Scoops of Django" mentions "Python" only in get_programming_language_display)
    @test srch_titles(search(b, "Python", SrchTests.Book)) == ["Learning Python", "Two Scoops of Django 1.11"]
end
srch_bt("test_search_all_unindexed"; mutates = true) do b, bname
    JuangoCMS.add_bulk!(b, SrchTests.UnindexedBook, objects(SrchTests.UnindexedBook))
    JuangoCMS.refresh_indexes!(b)
    results = search(b, MATCH_ALL, SrchTests.UnindexedBook)
    @test count(results) == 0
    @test length(results) == 0
    @test count(results[1:10]) == 0
end

# --- autocomplete -------------------------------------------------------------------------------------------------

srch_bt("test_autocomplete") do b, bname
    # (not "Two Scoops of Django": get_programming_language_display isn't an autocomplete field)
    @test srch_titles(Juango.autocomplete(b, "Py", SrchTests.Book)) == ["Learning Python"]
end
srch_bt("test_autocomplete_via_queryset") do b, bname
    @test srch_titles(Juango.autocomplete(objects(SrchTests.Book), "Py"; backend = bname)) == ["Learning Python"]
end
srch_bt("test_autocomplete_via_queryset_with_filter") do b, bname
    @test srch_titles(Juango.autocomplete(filter(objects(SrchTests.Book); number_of_pages__gt = 500), "Javasc"; backend = bname)) ==
          ["JavaScript: The Definitive Guide"]
end
srch_bt("test_autocomplete_via_queryset_with_order_by_param") do b, bname
    @test [r.title for r in Juango.autocomplete(objects(SrchTests.Book), "JavaSc"; backend = bname, order_by = "number_of_pages")] ==
          ["JavaScript: The good parts", "JavaScript: The Definitive Guide"]
    @test [r.title for r in Juango.autocomplete(objects(SrchTests.Book), "JavaSc"; backend = bname, order_by = "-number_of_pages")] ==
          ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
end
srch_bt("test_autocomplete_uses_autocompletefield") do b, bname
    @test srch_names(Juango.autocomplete(b, "Georg", SrchTests.Author)) == ["George R.R. Martin"]
end
srch_bt("test_autocomplete_with_fields_arg") do b, bname
    @test srch_names(Juango.autocomplete(b, "Georg", SrchTests.Author; fields = ["name"])) == ["George R.R. Martin"]
end
srch_bt("test_autocomplete_not_affected_by_stemming") do b, bname
    @test srch_titles(Juango.autocomplete(b, "Learni", SrchTests.Book)) == ["Learning Python"]
end
srch_bt("test_autocomplete_hyphenated_term"; mutates = true) do b, bname
    create(SrchTests.Book; title = "Poseidon-1234ABC", number_of_pages = 350, publication_date = Date(1961, 11, 10))
    JuangoCMS.refresh_index!(JuangoCMS.get_index_for_model(b, SrchTests.Book))
    @test srch_titles(Juango.autocomplete(b, "poseidon-1234", SrchTests.Book)) == ["Poseidon-1234ABC"]
end
srch_bt("test_autocomplete_trailing_hyphen"; mutates = true) do b, bname
    create(SrchTests.Book; title = "Poseidon-1234ABC", number_of_pages = 350, publication_date = Date(1961, 11, 10))
    JuangoCMS.refresh_index!(JuangoCMS.get_index_for_model(b, SrchTests.Book))
    @test srch_titles(Juango.autocomplete(b, "poseidon-", SrchTests.Book)) == ["Poseidon-1234ABC"]
end

# --- filtering ----------------------------------------------------------------------------------------------------

srch_bt("test_filter_exact_value") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages = 440))) == ["The Return of the King", "The Rust Programming Language"]
end
srch_bt("test_filter_exact_value_on_parent_model_field") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Novel); number_of_pages = 440))) == ["The Return of the King"]
end
srch_bt("test_filter_exact_values_list_subquery") do b, bname
    protagonist = values_list(order_by(filter(objects(SrchTests.Character); name = "Frodo Baggins"), "novel_id"), :pk; flat = true)[1:1]
    for (case, sub) in ("implicit" => protagonist, "explicit" => Subquery(protagonist))
        @testset "$case" begin
            @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Novel); protagonist_id = sub))) == ["The Fellowship of the Ring"]
        end
    end
end
const SRCH_LT_440 = sort(["The Hobbit", "JavaScript: The good parts", "The Fellowship of the Ring", "Foundation", "The Two Towers"])
const SRCH_GT_440 = sort(["JavaScript: The Definitive Guide", "Learning Python", "A Clash of Kings", "A Game of Thrones",
                          "Two Scoops of Django 1.11", "A Storm of Swords", "Programming Rust"])
const SRCH_440 = ["The Return of the King", "The Rust Programming Language"]
srch_bt("test_filter_lt") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__lt = 440))) == SRCH_LT_440
end
srch_bt("test_filter_lte") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__lte = 440))) == sort(vcat(SRCH_440, SRCH_LT_440))
end
srch_bt("test_filter_gt") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__gt = 440))) == SRCH_GT_440
end
srch_bt("test_filter_gte") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__gte = 440))) == sort(vcat(SRCH_440, SRCH_GT_440))
end
const SRCH_440_1160 = sort(["The Return of the King", "The Rust Programming Language", "Learning Python"])
srch_bt("test_filter_or") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book), Q(number_of_pages = 440) | Q(number_of_pages = 1160)))) == SRCH_440_1160
end
srch_bt("test_filter_not") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book), !Q(number_of_pages__gt = 200)))) == ["JavaScript: The good parts"]
end
srch_bt("test_filter_in_list") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__in = [440, 1160]))) == SRCH_440_1160
end
srch_bt("test_filter_in_iterable") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__in = (x for x in [440, 1160])))) == SRCH_440_1160
end
srch_bt("test_filter_in_values_list_subquery") do b, bname
    vals = values_list(filter(objects(SrchTests.Book); number_of_pages__lt = 440), :number_of_pages; flat = true)
    for (case, sub) in ("implicit" => vals, "explicit" => Subquery(vals))
        @testset "$case" begin
            @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); number_of_pages__in = sub))) == SRCH_LT_440
        end
    end
end
srch_bt("test_filter_isnull_true") do b, bname
    # (the programming guides' authors' birth dates aren't known)
    @test srch_names(search(b, MATCH_ALL, filter(objects(SrchTests.Author); date_of_birth__isnull = true))) ==
          sort(["David Ascher", "Mark Lutz", "David Flanagan", "Douglas Crockford", "Daniel Roy Greenfeld", "Audrey Roy Greenfeld",
                "Carol Nichols", "Steve Klabnik", "Jim Blandy", "Jason Orendorff"])
end
srch_bt("test_filter_isnull_false") do b, bname
    @test srch_names(search(b, MATCH_ALL, filter(objects(SrchTests.Author); date_of_birth__isnull = false))) ==
          sort(["Isaac Asimov", "George R.R. Martin", "J. R. R. Tolkien"])
end
srch_bt("test_filter_prefix") do b, bname
    @test srch_titles(search(b, MATCH_ALL, filter(objects(SrchTests.Book); title__startswith = "Th"))) ==
          sort(["The Hobbit", "The Fellowship of the Ring", "The Two Towers", "The Return of the King", "The Rust Programming Language"])
end
srch_bt("test_filter_and_operator") do b, bname
    qs = filter(objects(SrchTests.Book); number_of_pages = 440) & filter(objects(SrchTests.Book); publication_date = Date(1955, 10, 20))
    @test srch_titles(search(b, MATCH_ALL, qs)) == ["The Return of the King"]
end
srch_bt("test_filter_or_operator") do b, bname
    qs = filter(objects(SrchTests.Book); number_of_pages = 440) | filter(objects(SrchTests.Book); number_of_pages = 1160)
    @test srch_titles(search(b, MATCH_ALL, qs)) == SRCH_440_1160
end
srch_bt("test_filter_on_non_filterable_field") do b, bname
    @test_throws JuangoCMS.IndexFieldError collect(search(b, MATCH_ALL, filter(objects(SrchTests.Author); name__startswith = "Issac")))
end
srch_bt("test_search_with_date_filter") do b, bname
    @test length(search(b, MATCH_ALL, filter(objects(SrchTests.Book); publication_date__gt = Date(2000, 6, 1)))) == 4
    @test length(search(b, MATCH_ALL, filter(objects(SrchTests.Book); publication_date__year__gte = 2000))) == 5
    @test length(search(b, MATCH_ALL, filter(objects(SrchTests.Book); publication_date__year__gt = 2000))) == 4
    @test length(search(b, MATCH_ALL, filter(objects(SrchTests.Book); publication_date__year__lte = 1954))) == 4
    @test length(search(b, MATCH_ALL, filter(objects(SrchTests.Book); publication_date__year__lt = 1954))) == 2
    @test length(search(b, MATCH_ALL, filter(objects(SrchTests.Book); publication_date__year = 1954))) == 2
end
srch_bt("test_search_with_time_filter") do b, bname
    @test length(search(b, "yoga", filter(objects(SrchTests.Meeting); start_time = Time(8, 0)))) == 1
end
srch_bt("test_search_with_time_lt_filter") do b, bname
    @test length(search(b, "yoga", filter(objects(SrchTests.Meeting); start_time__lt = Time(12, 0)))) == 1
end
srch_bt("test_search_with_time_range_filter") do b, bname
    @test length(search(b, "yoga", filter(objects(SrchTests.Meeting); start_time__range = (Time(7, 0), Time(9, 0))))) == 1
end
srch_bt("test_search_with_time_in_filter") do b, bname
    @test length(search(b, "yoga", filter(objects(SrchTests.Meeting); start_time__in = (Time(7, 0), Time(8, 0))))) == 1
end
srch_bt("test_child_model_with_id_filter") do b, bname
    learning_python = get(objects(SrchTests.ProgrammingGuide); title = "Learning Python")
    @test srch_set(search(b, "Python", filter(objects(SrchTests.ProgrammingGuide); id = learning_python.id))) == Set([learning_python.pk])
end
srch_bt("test_filter_on_related_fields_one_to_many") do b, bname
    @test srch_titles(search(b, "king", filter(objects(SrchTests.Novel); characters__name = "Frodo Baggins"))) == ["The Return of the King"]
    @test srch_titles(search(b, "thrones", filter(objects(SrchTests.Novel); characters__name = "Frodo Baggins"))) == String[]
end
srch_bt("test_filter_on_related_fields_foreign_key") do b, bname
    @test srch_names(search(b, "thorin", filter(objects(SrchTests.Character); novel__setting = "Middle Earth"))) == ["Thorin Oakenshield"]
    @test srch_names(search(b, "thorin", filter(objects(SrchTests.Character); novel__setting = "Westeros"))) == String[]
end
srch_bt("test_filter_on_related_fields_one_to_one") do b, bname
    @test srch_titles(search(b, "hobbit", filter(objects(SrchTests.Novel); protagonist__name = "Bilbo Baggins"))) == ["The Hobbit"]
    @test srch_titles(search(b, "hobbit", filter(objects(SrchTests.Novel); protagonist__name = "Frodo Baggins"))) == String[]
end
srch_bt("test_filter_on_related_fields_reverse_one_to_one") do b, bname
    @test srch_names(search(b, "baggins", filter(objects(SrchTests.Character); novel_as_protagonist__title = "The Hobbit"))) == ["Bilbo Baggins"]
end
srch_bt("test_filter_on_related_fields_forward_many_to_many") do b, bname
    @test srch_titles(search(b, "hobbit", filter(objects(SrchTests.Book); authors__date_of_birth = Date(1892, 1, 3)))) == ["The Hobbit"]
    @test srch_titles(search(b, "hobbit", filter(objects(SrchTests.Book); authors__date_of_birth = Date(1920, 1, 2)))) == String[]
end
srch_bt("test_filter_on_related_fields_reverse_many_to_many") do b, bname
    @test srch_names(search(b, "tolkien", filter(objects(SrchTests.Author); books__publication_date = Date(1954, 7, 29)))) == ["J. R. R. Tolkien"]
    @test srch_names(search(b, "tolkien", filter(objects(SrchTests.Author); books__publication_date = Date(2000, 1, 1)))) == String[]
end
srch_bt("test_multiple_filters_on_related_fields") do b, bname
    @test srch_names(search(b, "tolkien", filter(objects(SrchTests.Author); books__publication_date = Date(1954, 7, 29), books__number_of_pages__gt = 400))) ==
          ["J. R. R. Tolkien"]
    # (no single book matches both, so no results, though there are matches for each)
    @test srch_names(search(b, "tolkien", filter(objects(SrchTests.Author); books__publication_date = Date(1954, 7, 29), books__number_of_pages__lt = 400))) ==
          String[]
end
srch_bt("test_missing_filter_field") do b, bname
    e = try collect(search(b, MATCH_ALL, filter(objects(SrchTests.Author); name = "Isaac Asimov"))); nothing catch e; e end
    @test e isa JuangoCMS.FilterFieldError
    @test occursin("Cannot filter search results with field \"name\". Please add index.FilterField(\"name\") to Author.search_fields.", e.msg)
end
srch_bt("test_missing_filter_field_in_related_fields") do b, bname
    e = try collect(search(b, MATCH_ALL, filter(objects(SrchTests.Character); novel_as_protagonist__publication_date = Date(1937, 9, 21)))); nothing catch e; e end
    @test e isa JuangoCMS.FilterFieldError
    @test occursin("Cannot filter search results with field \"publication_date\". Please add index.FilterField(\"publication_date\") to the RelatedFields(\"novel_as_protagonist\") definition in Character.search_fields.", e.msg)
end
srch_bt("test_missing_related_fields") do b, bname
    e = try collect(search(b, MATCH_ALL, filter(objects(SrchTests.Character); novel__authors__name = "J. R. R. Tolkien"))); nothing catch e; e end
    @test e isa JuangoCMS.FilterFieldError
    @test occursin("Cannot filter search results with field \"name\". Please add a suitable index.RelatedFields definition to Character.search_fields.", e.msg)
end

# --- treebeard filtering (MPAnimal; NSAnimal isn't ported: Juango has no nested set trees) -------------------------

srch_bt("test_get_ancestors_filter") do b, bname
    dog = get(objects(SrchTests.MPAnimal); name = "Dog")
    @test srch_names(search(b, "mammal", Juango.get_ancestors(dog))) == ["Mammal"]
    @test srch_names(search(b, "reptile", Juango.get_ancestors(dog))) == String[]
end
srch_bt("test_get_children_filter") do b, bname
    animal = get(objects(SrchTests.MPAnimal); name = "Animal")
    @test srch_names(search(b, "mammal", Juango.get_children(animal))) == ["Mammal"]
    @test srch_names(search(b, "dog", Juango.get_children(animal))) == String[]     # (a grandchild, not a child)
end
srch_bt("test_get_descendants_filter") do b, bname
    animal = get(objects(SrchTests.MPAnimal); name = "Animal")
    @test srch_names(search(b, "dog", Juango.get_descendants(animal))) == ["Dog"]
    reptile = get(objects(SrchTests.MPAnimal); name = "Reptile")
    @test srch_names(search(b, "dog", Juango.get_descendants(reptile))) == String[]
end
srch_bt("test_get_descendants_filter_after_move"; mutates = true) do b, bname
    index = JuangoCMS.get_index_for_model(b, SrchTests.MPAnimal)
    animal = get(objects(SrchTests.MPAnimal); name = "Animal")
    labradoodle = Juango.add_child!(animal; name = "Labradoodle")
    dog = get(objects(SrchTests.MPAnimal); name = "Dog")
    Juango.move_node!(labradoodle, dog, "first-child")
    JuangoCMS.refresh_index!(index)
    @test srch_names(search(b, "labradoodle", Juango.get_descendants(dog))) == ["Labradoodle"]
end
srch_bt("test_get_descendants_filter_after_move_nonleaf"; mutates = true) do b, bname
    index = JuangoCMS.get_index_for_model(b, SrchTests.MPAnimal)
    animal = get(objects(SrchTests.MPAnimal); name = "Animal")
    labradoodle = Juango.add_child!(animal; name = "Labradoodle")
    Juango.add_child!(labradoodle; name = "Mini Labradoodle")
    dog = get(objects(SrchTests.MPAnimal); name = "Dog")
    Juango.move_node!(get(objects(SrchTests.MPAnimal); pk = labradoodle.pk), dog, "first-child")
    JuangoCMS.refresh_index!(index)
    @test srch_names(search(b, "labradoodle", Juango.get_descendants(dog))) == ["Labradoodle", "Mini Labradoodle"]
end
srch_bt("test_get_descendants_filter_after_move_to_root"; mutates = true) do b, bname
    index = JuangoCMS.get_index_for_model(b, SrchTests.MPAnimal)
    animal = get(objects(SrchTests.MPAnimal); name = "Animal")
    mushroom = Juango.add_child!(animal; name = "Mushroom")
    Juango.move_node!(mushroom, get(objects(SrchTests.MPAnimal); name = "Animal"), "first-sibling")
    JuangoCMS.refresh_index!(index)
    animal = get(objects(SrchTests.MPAnimal); name = "Animal")
    @test srch_names(search(b, "dog", Juango.get_descendants(animal))) == ["Dog"]
end
srch_bt("test_get_siblings_filter") do b, bname
    dog = get(objects(SrchTests.MPAnimal); name = "Dog")
    @test srch_names(search(b, "cat", Juango.get_siblings(dog))) == ["Cat"]
    @test srch_names(search(b, "mammal", Juango.get_siblings(dog))) == String[]
end
srch_bt("test_get_root_nodes_filter") do b, bname
    @test srch_names(search(b, "animal", Juango.get_root_nodes(SrchTests.MPAnimal))) == ["Animal"]
    @test srch_names(search(b, "mammal", Juango.get_root_nodes(SrchTests.MPAnimal))) == String[]
end
srch_bt("test_search_after_delete_subtree"; mutates = true) do b, bname
    index = JuangoCMS.get_index_for_model(b, SrchTests.MPAnimal)
    @test count(search(b, "dog", SrchTests.MPAnimal)) == 1
    Juango.delete_node!(get(objects(SrchTests.MPAnimal); name = "Mammal"))      # (the Mammal subtree)
    JuangoCMS.refresh_index!(index)
    @test count(search(b, "dog", SrchTests.MPAnimal)) == 0
end

# --- order by relevance -------------------------------------------------------------------------------------------

const SRCH_NOVELS_BY_PAGES = ["Foundation", "The Hobbit", "The Two Towers", "The Fellowship of the Ring", "The Return of the King",
                              "A Game of Thrones", "A Clash of Kings", "A Storm of Swords"]
srch_bt("test_order_by_relevance_match_all") do b, bname
    results = search(b, MATCH_ALL, order_by(objects(SrchTests.Novel), "number_of_pages"); order_by_relevance = false)
    @test [r.title for r in results] == SRCH_NOVELS_BY_PAGES
end
srch_bt("test_order_by_relevance_false_with_real_search") do b, bname
    # (MATCH_ALL often short-circuits the search, so a real query too)
    @test [r.title for r in search(b, "javascript", order_by(objects(SrchTests.Book), "number_of_pages"); order_by_relevance = false)] ==
          ["JavaScript: The good parts", "JavaScript: The Definitive Guide"]
    @test [r.title for r in search(b, "javascript", order_by(objects(SrchTests.Book), "-number_of_pages"); order_by_relevance = false)] ==
          ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
end
srch_bt("test_order_by_relevance_sliced") do b, bname
    @test [r.title for r in search(b, "javascript", order_by(objects(SrchTests.Book), "number_of_pages"); order_by_relevance = false)[1:1]] ==
          ["JavaScript: The good parts"]
    @test [r.title for r in search(b, "javascript", order_by(objects(SrchTests.Book), "-number_of_pages"); order_by_relevance = false)[1:1]] ==
          ["JavaScript: The Definitive Guide"]
end
srch_bt("test_order_by_relevance_false_with_no_ordering_set") do b, bname
    # (no ordering on the queryset: by descending key)
    @test [r.title for r in search(b, "javascript", order_by(objects(SrchTests.Book)); order_by_relevance = false)] ==
          ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
end
srch_bt("test_order_by_time") do b, bname
    @test [r.name for r in search(b, "yoga", order_by(objects(SrchTests.Meeting), "start_time"); order_by_relevance = false)] ==
          ["Breakfast yoga", "Evening yoga"]
end
srch_bt("test_order_by_non_filterable_field") do b, bname
    @test_throws JuangoCMS.IndexFieldError collect(search(b, MATCH_ALL, order_by(objects(SrchTests.Author), "name"); order_by_relevance = false))
end
srch_bt("test_order_by_expression") do b, bname
    @test [r.title for r in search(b, "javascript", order_by(objects(SrchTests.Book), Juango.Asc(F(:title); nulls_first = true)); order_by_relevance = false)] ==
          ["JavaScript: The Definitive Guide", "JavaScript: The good parts"]
end

# --- slicing ------------------------------------------------------------------------------------------------------

srch_novels_by_pages(b) = search(b, MATCH_ALL, order_by(objects(SrchTests.Novel), "number_of_pages"); order_by_relevance = false)
srch_bt("test_single_result") do b, bname
    results = srch_novels_by_pages(b)
    @test results[1].title == "Foundation"
    @test results[2].title == "The Hobbit"
end
srch_bt("test_limit") do b, bname
    @test [r.title for r in srch_novels_by_pages(b)[1:3]] == ["Foundation", "The Hobbit", "The Two Towers"]
end
srch_bt("test_offset") do b, bname
    @test [r.title for r in srch_novels_by_pages(b)[4:end]] ==
          ["The Fellowship of the Ring", "The Return of the King", "A Game of Thrones", "A Clash of Kings", "A Storm of Swords"]
end
srch_bt("test_offset_and_limit") do b, bname
    @test [r.title for r in srch_novels_by_pages(b)[4:6]] == ["The Fellowship of the Ring", "The Return of the King", "A Game of Thrones"]
end
srch_bt("test_filter_none") do b, bname
    @test isempty(collect(search(b, MATCH_ALL, Juango.none(objects(SrchTests.Book)))))
    @test isempty(collect(search(b, "JavaScript", Juango.none(objects(SrchTests.Book)))))
end

# --- facets -------------------------------------------------------------------------------------------------------

srch_bt("test_facet") do b, bname
    # (two values have the same count, so their order isn't tested: test_facet_tags does)
    @test Dict(JuangoCMS.facet(search(b, MATCH_ALL, SrchTests.ProgrammingGuide), "programming_language")) == Dict("js" => 2, "py" => 2, "rs" => 1)
end
srch_bt("test_facet_tags"; mutates = true) do b, bname
    fantasy_books = [1, 2, 3, 4, 5, 6, 7]
    scifi_books = [10]
    for book in filter(objects(SrchTests.Book); id__in = vcat(fantasy_books, scifi_books))
        book = JuangoCMS.get_indexed_instance(book)
        book.id in fantasy_books && Juango.add_tags!(book, "Fantasy")
        book.id in scifi_books && Juango.add_tags!(book, "Science Fiction")
        # (adding a related object doesn't save the book, so it's indexed here)
        JuangoCMS.add_object!(b, book)
    end
    JuangoCMS.refresh_index!(JuangoCMS.get_index_for_model(b, SrchTests.Book))
    fantasy_tag = get(objects(Juango.TaggitTag); name = "Fantasy")
    scifi_tag = get(objects(Juango.TaggitTag); name = "Science Fiction")
    results = JuangoCMS.facet(search(b, MATCH_ALL, SrchTests.Book), "tags")
    @test collect(results) == [fantasy_tag.id => 7, nothing => 6, scifi_tag.id => 1]
end
srch_bt("test_facet_with_nonexistent_field") do b, bname
    @test_throws JuangoCMS.FilterFieldError JuangoCMS.facet(search(b, MATCH_ALL, SrchTests.ProgrammingGuide), "foo")
end

# --- misc ---------------------------------------------------------------------------------------------------------

srch_bt("test_same_rank_pages"; mutates = true) do b, bname
    # (results with the same rank can't be found on more than one page: wagtail#3729)
    same_rank = Set{Any}()
    for i in 0:9
        push!(same_rank, create(SrchTests.Book; title = "Rank $i", publication_date = Date(2017, 10, 18), number_of_pages = 100).pk)
    end
    JuangoCMS.refresh_index!(JuangoCMS.get_index_for_model(b, SrchTests.Book))
    results = search(b, "Rank", SrchTests.Book)
    across = Set{Any}()
    for i in 1:length(same_rank)
        push!(across, results[i:i][1].pk)
    end
    @test across == same_rank
end
srch_bt("test_delete"; mutates = true) do b, bname
    foundation = first(filter(objects(SrchTests.Novel); title = "Foundation"))
    delete!(foundation)
    JuangoCMS.refresh_index!(JuangoCMS.get_index_for_model(b, SrchTests.Novel))
    # ("Foundation" was the first result: three results without it shows it's out of the index too)
    @test [r.title for r in srch_novels_by_pages(b)[1:3]] == ["The Hobbit", "The Two Towers", "The Fellowship of the Ring"]
end

# --- query classes ------------------------------------------------------------------------------------------------

srch_allbooks() = objects(SrchTests.Book)
srch_bt("test_plain_text_single_word") do b, bname
    @test srch_titles(search(b, PlainText("JavaScript"), srch_allbooks())) == SRCH_JS
end
srch_bt("test_incomplete_plain_text") do b, bname
    @test srch_titles(search(b, PlainText("pro"), srch_allbooks())) == String[]
end
srch_bt("test_plain_text_multiple_words_or") do b, bname
    @test srch_titles(search(b, PlainText("JavaScript Definitive"; operator = "or"), srch_allbooks())) == SRCH_JS
end
srch_bt("test_plain_text_multiple_words_and") do b, bname
    @test srch_titles(search(b, PlainText("JavaScript Definitive Guide"; operator = "and"), srch_allbooks())) == ["JavaScript: The Definitive Guide"]
end
srch_bt("test_plain_text_operator_case") do b, bname
    @test srch_titles(search(b, PlainText("Guide"; operator = "AND"), srch_allbooks())) == ["JavaScript: The Definitive Guide"]
    @test srch_titles(search(b, PlainText("Guide"; operator = "aNd"), srch_allbooks())) == ["JavaScript: The Definitive Guide"]
    @test srch_titles(search(b, "Guide", srch_allbooks(); operator = "AND")) == ["JavaScript: The Definitive Guide"]
    @test srch_titles(search(b, "Guide", srch_allbooks(); operator = "aNd")) == ["JavaScript: The Definitive Guide"]
end
srch_bt("test_plain_text_invalid_operator") do b, bname
    @test_throws ArgumentError search(b, PlainText("Guide"; operator = "xor"), srch_allbooks())
    @test_throws ArgumentError search(b, "Guide", srch_allbooks(); operator = "xor")
end
srch_bt("test_boost") do b, bname
    # (both, Python first)
    @test [r.title for r in search(b, PlainText("JavaScript Definitive") | Boost(PlainText("Learning Python"), 2.0), srch_allbooks())] ==
          ["Learning Python", "JavaScript: The Definitive Guide"]
    # (now swapped)
    @test [r.title for r in search(b, PlainText("JavaScript Definitive") | Boost(PlainText("Learning Python"), 0.5), srch_allbooks())] ==
          ["JavaScript: The Definitive Guide", "Learning Python"]
end
srch_bt("test_match_all") do b, bname
    @test length(search(b, MATCH_ALL, srch_allbooks())) == 14
end
srch_bt("test_search_none") do b, bname
    # (nothing is MATCH_ALL, with a deprecation warning)
    results = @test_logs (:warn, "Querying `None` is deprecated, use `MATCH_ALL` instead.") match_mode = :any search(b, nothing, srch_allbooks())
    @test length(results) == 14
end
srch_bt("test_and") do b, bname
    @test srch_titles(search(b, JuangoCMS.And([PlainText("javascript"), PlainText("definitive")]), srch_allbooks())) == ["JavaScript: The Definitive Guide"]
    @test srch_titles(search(b, PlainText("javascript") & PlainText("definitive"), srch_allbooks())) == ["JavaScript: The Definitive Guide"]
end
srch_bt("test_or") do b, bname
    @test srch_titles(search(b, JuangoCMS.Or([PlainText("hobbit"), PlainText("towers")]), srch_allbooks())) == ["The Hobbit", "The Two Towers"]
    @test srch_titles(search(b, PlainText("hobbit") | PlainText("towers"), srch_allbooks())) == ["The Hobbit", "The Two Towers"]
end
srch_bt("test_not") do b, bname
    others = sort(["A Clash of Kings", "A Game of Thrones", "A Storm of Swords", "Foundation", "Learning Python", "The Hobbit",
                   "The Two Towers", "The Fellowship of the Ring", "The Return of the King", "The Rust Programming Language",
                   "Two Scoops of Django 1.11", "Programming Rust"])
    @test srch_titles(search(b, JuangoCMS.Not(PlainText("javascript")), srch_allbooks())) == others
    @test srch_titles(search(b, ~PlainText("javascript"), srch_allbooks())) == others
    if b isa JuangoCMS.MySQLSearchBackend
        # (TestMySQLSearchBackend.test_not: MySQL's FULLTEXT indexes leave out stopwords, so the JavaScript books don't
        # match "javascript the" and are returned)
        @test srch_titles(search(b, ~PlainText("javascript the"), srch_allbooks())) == sort(vcat(others, SRCH_JS))
        @test srch_titles(search(b, ~PlainText("javascript parts"), srch_allbooks())) == sort(vcat(others, ["JavaScript: The Definitive Guide"]))
    else
        @test srch_titles(search(b, ~PlainText("javascript the"), srch_allbooks())) == others      # (several words)
    end
end
srch_bt("test_operators_combination") do b, bname
    q = ((PlainText("javascript") & ~PlainText("definitive")) | PlainText("python") | PlainText("rust")) | PlainText("two")
    @test srch_titles(search(b, q, srch_allbooks())) ==
          sort(["JavaScript: The good parts", "Learning Python", "The Two Towers", "The Rust Programming Language", "Two Scoops of Django 1.11", "Programming Rust"])
end
srch_bt("test_negated_and") do b, bname
    @test srch_titles(search(b, PlainText("rust") & ~(PlainText("programming") & PlainText("language")), srch_allbooks())) == ["Programming Rust"]
end
srch_bt("test_negated_or") do b, bname
    @test srch_titles(search(b, PlainText("rust") & ~(PlainText("language") | PlainText("crabs")), srch_allbooks())) == ["Programming Rust"]
end
srch_bt("test_phrase") do b, bname
    @test srch_titles(search(b, Phrase("rust programming"), srch_allbooks())) == ["The Rust Programming Language"]
    @test srch_titles(search(b, Phrase("programming rust"), srch_allbooks())) == ["Programming Rust"]
end
srch_bt("test_rebuild_modelsearch_index_no_verbosity") do b, bname
    out = IOBuffer()
    call_command("update_index", "--verbosity", "0", "--backend", bname; stdout = out)
    @test isempty(String(take!(out)))
end
srch_bt("test_refresh_all_indexes"; mutates = true) do b, bname
    # (refresh_indexes! may do nothing, but searches see recent changes after it)
    book = create(SrchTests.Book; title = "To Kill A Mockingbird", publication_date = Date(2017, 10, 18), number_of_pages = 100)
    JuangoCMS.add_object!(b, book)
    author = create(SrchTests.Author; name = "Harper Lee")
    JuangoCMS.add_object!(b, author)
    JuangoCMS.refresh_indexes!(b)
    @test count(search(b, "mockingbird", SrchTests.Book)) == 1
    @test count(search(b, "harper", SrchTests.Author)) == 1
end
srch_bt("test_add_bulk"; mutates = true) do b, bname
    # (bulk_create doesn't send post_save, so they're indexed by add_bulk! alone)
    Juango.bulk_create([SrchTests.Book(title = "Fifty Shades of Grey", publication_date = Date(2020, 1, 1), number_of_pages = 100),
                                        SrchTests.Book(title = "Fifty Shades Darker", publication_date = Date(2020, 2, 1), number_of_pages = 200),
                                        SrchTests.Book(title = "Fifty Shades Freed", publication_date = Date(2020, 3, 1), number_of_pages = 300)])
    JuangoCMS.add_bulk!(b, SrchTests.Book, filter(objects(SrchTests.Book); title__startswith = "Fifty Shades"))
    JuangoCMS.refresh_index!(JuangoCMS.get_index_for_model(b, SrchTests.Book))
    @test count(search(b, "Fifty Shades", SrchTests.Book)) == 3
end
srch_bt("test_add_bulk_empty_list") do b, bname
    @test JuangoCMS.add_bulk!(b, SrchTests.Book, []) === nothing
end
