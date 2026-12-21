# django-filter's tests, ported (#564): tests/test_filtering.py (each filter on the database), test_filterset.py
# (generated filters, filter_overrides, unknown_field_behavior, fields/exclude, filterset_factory), test_widgets.py
# (LinkWidget, BooleanWidget, CSVWidget, RangeWidget, SuffixedMultiWidget), test_utils.py (label_for_filter),
# test_conf.py (the FILTERS_* settings) and test_views.py (FilterView).
# julia --project=test test/django_filter.jl   (see setup.jl)
#
# Juango's FilterSet is a value made of `name => Filter` pairs (django-filter's declared filters) and `fields` (its
# Meta); a range filter is one form field of two inputs (`<name>_after`/`_before`, `_min`/`_max`), as django-filter's. Each test keeps its
# django-filter name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DfBook
    title = CharField(max_length = 100)
    price = DecimalField(max_digits = 6, decimal_places = 2)
    average_rating = FloatField()
    Meta(table = "df_book", ordering = ["id"])
end
Base.show(io::IO, b::DfBook) = print(io, b.title)
const DF_STATUS = [0 => "Regular", 1 => "Manager", 2 => "Admin"]
@model struct DfUser
    username = CharField(max_length = 255, verbose_name = "username")
    first_name = CharField(max_length = 100, default = "")
    last_name = CharField(max_length = 100, default = "")
    status = IntegerField(choices = DF_STATUS, default = 0)
    is_active = BooleanField(default = false)
    is_employed = BooleanField(null = true, default = false)
    favorite_books = ManyToManyField(DfBook; related_name = :lovers)
    Meta(table = "df_user", ordering = ["id"])
end
Base.show(io::IO, u::DfUser) = print(io, u.username)
@model struct DfComment
    text = TextField(default = "")
    author = ForeignKey(DfUser; related_name = :comments)
    date = DateField()
    time = TimeField()
    Meta(table = "df_comment", ordering = ["id"])
end
@model struct DfArticle
    name = CharField(verbose_name = "title", max_length = 200, blank = true, default = "")
    published = DateTimeField()
    author = ForeignKey(DfUser; null = true)
    Meta(table = "df_article", ordering = ["id"])
end
@model struct DfNetworkSetting
    cidr = CharField(max_length = 18, blank = true, verbose_name = "CIDR")
    Meta(table = "df_networksetting")
end
@model struct DfSpacewalk
    astronaut = CharField(max_length = 100)
    duration = DurationField()
    Meta(table = "df_spacewalk", ordering = ["id"])
end
@model struct DfUUIDModel
    uuid = UUIDField()
    Meta(table = "df_uuid", ordering = ["id"])
end
@model struct DfJSONModel
    name = CharField(max_length = 10, default = "")
    data = JSONField(null = true)
    Meta(table = "df_json", ordering = ["id"])
end
redirect_stdout(devnull) do
    ms = [DfBook, DfUser, through(DfUser, :favorite_books), DfComment, DfArticle, DfNetworkSetting, DfSpacewalk, DfUUIDModel, DfJSONModel]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

df_names(fs) = [u.username for u in fs.qs]
df_qd(d) = d isa AbstractString ? QueryDict(d) : QueryDict(d)
df_users() = (create(DfUser; username = "alex", status = 1), create(DfUser; username = "jacob", status = 2),
              create(DfUser; username = "aaron", status = 2), create(DfUser; username = "carl", status = 0))

@testset "django-filter: test_filtering (#564)" begin
    port_block() do       # CharFilterTests, IntegerFilterTest, BooleanFilterTests
        b1 = create(DfBook; title = "Snowcrash", price = Juango.Decimal("10"), average_rating = 4.0)
        create(DfBook; title = "Ender's Game", price = Juango.Decimal("20"), average_rating = 3.0)
        F(d = nothing) = FilterSet(DfBook; fields = [:title], data = d === nothing ? nothing : df_qd(d))
        @test length(collect(F().qs)) == 2
        @test [b.title for b in F("title=Snowcrash").qs] == ["Snowcrash"]
        u1 = create(DfUser; username = "alex", is_active = true); create(DfUser; username = "jacob", is_active = false)
        G(d) = FilterSet(DfUser; fields = [:is_active], data = df_qd(d))
        @test df_names(G("is_active=true")) == ["alex"] && df_names(G("is_active=false")) == ["jacob"]
        @test length(df_names(G("is_active="))) == 2
    end
    port_block() do       # ChoiceFilterTests
        alex, jacob, aaron, carl = df_users()
        for (i, u) in enumerate((alex, jacob, aaron, carl, nothing))
            create(DfArticle; author = u, published = DateTime(2025, 1, i))
        end
        F(d = nothing) = FilterSet(DfUser; fields = [:status], data = d === nothing ? nothing : df_qd(d))
        @test df_names(F()) == ["alex", "jacob", "aaron", "carl"]                         # test_filtering
        @test df_names(F("status=1")) == ["alex"] && df_names(F("status=2")) == ["jacob", "aaron"] && df_names(F("status=0")) == ["carl"]
        E(d) = FilterSet(DfUser, [:status => ChoiceFilter(choices = DF_STATUS)]; fields = [:status], data = df_qd(d))
        @test df_names(E("status=1")) == ["alex"] && df_names(E("status=0")) == ["carl"]      # test_filtering_on_explicitly_defined_field
        @test length(df_names(F("status="))) == 4                                          # test_filtering_on_empty_choice
        # test_filtering_on_null_choice
        choices = [u.id => string(u) for u in objects(DfUser)]
        N(d) = FilterSet(DfArticle, [:author => ChoiceFilter(choices = choices, null_value = "null", null_label = "NULL")];
                         fields = [:author], data = df_qd(d))
        @test [string(a.author) for a in N("author=$(alex.id)").qs] == ["alex"]
        @test [a.author for a in N("author=null").qs] == [nothing]
        html = tr("{{ f.form.author }}", Dict("f" => N("author=null")))
        @test occursin("<option value=\"null\" selected>NULL</option>", html) && occursin("<option value=\"\">---------</option>", html)
    end
    port_block() do       # MultipleChoiceFilterTests, TypedMultipleChoiceFilterTests
        alex, jacob, aaron, carl = df_users()
        qs = order_by(objects(DfUser), "username")
        F(d = nothing) = FilterSet(DfUser, [:status => MultipleChoiceFilter(choices = DF_STATUS)]; fields = [:status], queryset = qs,
                                   data = d === nothing ? nothing : df_qd(d))
        @test df_names(F()) == ["aaron", "alex", "carl", "jacob"]
        @test df_names(F("status=0")) == ["carl"] && df_names(F("status=0&status=1")) == ["alex", "carl"]
        @test df_names(F("status=0&status=1&status=2")) == ["aaron", "alex", "carl", "jacob"]
        T(d) = FilterSet(DfUser, [:status => TypedMultipleChoiceFilter(choices = DF_STATUS, coerce = x -> parse(Int, x))];
                         queryset = qs, data = df_qd(d))
        @test df_names(T("status=0&status=1")) == ["alex", "carl"]
        # test_filtering_on_null_choice
        for (i, u) in enumerate((alex, jacob, aaron, carl, nothing))
            create(DfArticle; author = u, published = DateTime(2025, 1, i))
        end
        choices = [u.id => string(u) for u in objects(DfUser)]
        N(d) = FilterSet(DfArticle, [:author => MultipleChoiceFilter(choices = choices, null_value = "null", null_label = "NULL")];
                         data = df_qd(d))
        @test [string(a.author) for a in N("author=$(alex.id)").qs] == ["alex"]
        @test [a.author for a in N("author=null").qs] == [nothing]
        @test Set(a.author === nothing ? nothing : string(a.author) for a in N("author=$(alex.id)&author=null").qs) == Set(["alex", nothing])
        # conjoined: every value (here no user has two statuses; with one value it's the same)
        C(d) = FilterSet(DfUser, [:status => MultipleChoiceFilter(choices = DF_STATUS, conjoined = true)]; queryset = qs, data = df_qd(d))
        @test df_names(C("status=2")) == ["aaron", "jacob"] && df_names(C("status=1&status=2")) == String[]
    end
    port_block() do       # DateFilterTests, TimeFilterTests, DateTimeFilterTests
        u = create(DfUser; username = "alex")
        today = Date(2025, 6, 15)
        c1 = create(DfComment; author = u, date = today, time = Time(10, 0))
        c2 = create(DfComment; author = u, date = today - Day(7), time = Time(11, 30))
        D(d) = FilterSet(DfComment; fields = [:date, :time], data = df_qd(d))
        @test [c.id for c in D("date=$(today - Day(7))").qs] == [c2.id]
        @test [c.id for c in D("time=11:30").qs] == [c2.id]
        tF(d) = FilterSet(DfComment, [:t => TimeFilter(field_name = :time, lookup = "lt")]; data = df_qd(d))
        @test [c.id for c in tF("t=11:00").qs] == [c1.id]
        a1 = create(DfArticle; published = DateTime(2025, 6, 15, 10)); a2 = create(DfArticle; published = DateTime(2025, 6, 8, 10))
        A(d) = FilterSet(DfArticle; fields = [:published], data = df_qd(d))
        @test [a.id for a in A("published=2025-06-08 10:00").qs] == [a2.id]
        # IsoDateTimeFilter: ISO 8601 with an offset
        I(d) = FilterSet(DfArticle, [:published => IsoDateTimeFilter(lookup = "gt")]; data = df_qd(d))
        off = settings.USE_TZ ? "+00:00" : ""
        @test [a.id for a in I("published=2025-06-10T00:00:00$off").qs] == [a1.id]
    end
    port_block() do       # DurationFilterTests
        rs = [create(DfSpacewalk; astronaut = n, duration = Millisecond(Hour(h)) + Millisecond(Minute(m)))
              for (n, h, m) in [("Anatoly Solovyev", 82, 22), ("Michael Lopez-Alegria", 67, 40), ("Jerry L. Ross", 58, 32),
                                ("John M. Grunsfeld", 58, 30), ("Richard Mastracchio", 53, 4)]]
        ids(fs) = [r.id for r in fs.qs]
        F(d) = FilterSet(DfSpacewalk; fields = [:duration], data = df_qd(d))
        for s in ("3 10:22:00", "P3DT10H22M", "82:22:00", "PT82H22M")          # test_filtering
            @test ids(F("duration=$s")) == [rs[1].id]
        end
        G(d) = FilterSet(DfSpacewalk; fields = Dict(:duration => ["gt", "gte", "lt", "lte"]), data = df_qd(d),
                         queryset = order_by(objects(DfSpacewalk), "-duration"))
        @test ids(G("duration__gt=PT58H30M")) == [r.id for r in rs[1:3]]           # test_filtering_with_single_lookup_expr_dictionary
        @test ids(G("duration__gte=PT58H30M")) == [r.id for r in rs[1:4]]
        @test ids(G("duration__lt=PT58H30M")) == [rs[5].id] && ids(G("duration__lte=PT58H30M")) == [rs[4].id, rs[5].id]
        M(d) = FilterSet(DfSpacewalk, [:min_duration => DurationFilter(field_name = "duration", lookup_expr = "gte"),
                                       :max_duration => DurationFilter(field_name = "duration", lookup_expr = "lte")];
                         fields = "__all__", data = df_qd(d), queryset = order_by(objects(DfSpacewalk), "duration"))
        @test ids(M("min_duration=PT55H&max_duration=PT60H")) == [rs[4].id, rs[3].id]   # test_filtering_with_multiple_lookup_exprs
    end
    port_block() do       # ModelChoiceFilterTests
        alex = create(DfUser; username = "alex"); jacob = create(DfUser; username = "jacob"); aaron = create(DfUser; username = "aaron")
        d = Date(2025, 1, 1); t = Time(9)
        c1 = create(DfComment; author = jacob, date = d, time = t); create(DfComment; author = alex, date = d, time = t)
        c3 = create(DfComment; author = jacob, date = d, time = t)
        F(q) = FilterSet(DfComment; fields = [:author], data = df_qd(q))
        @test [c.id for c in F("author=$(jacob.id)").qs] == [c1.id, c3.id]               # test_filtering
        override_settings(FILTERS_NULL_CHOICE_LABEL = "No Author") do                  # test_filtering_null
            create(DfArticle; published = DateTime(2025)); create(DfArticle; author = alex, published = DateTime(2025))
            N(q) = FilterSet(DfArticle; fields = [:author, :name], data = df_qd(q))
            @test [a.author for a in N("author=null").qs] == [nothing]
            @test occursin("<option value=\"null\">No Author</option>", tr("{{ f.form.author }}", Dict("f" => N(""))))
        end
        # test_callable_queryset: the queryset of the request's user
        users(r) = filter(objects(DfUser); id__lt = r.user.id)
        req1 = (user = jacob,); req2 = (user = aaron,)
        ch(r) = [o.id for o in Juango.choice_queryset(FilterSet(DfComment, [:author => ModelChoiceFilter(users)]; request = r).form.fields[1].related)]
        @test ch(req1) == [alex.id] && ch(req2) == [alex.id, jacob.id]
    end
    port_block() do       # ModelMultipleChoiceFilterTests
        alex = create(DfUser; username = "alex"); create(DfUser; username = "jacob"); aaron = create(DfUser; username = "aaron")
        bs = [create(DfBook; title = t, price = Juango.Decimal("1.00"), average_rating = 3.0)
              for t in ("Ender's Game", "Rainbow Six", "Snowcrash", "Stranger in a Strange Land")]
        add!(alex.favorite_books, bs[1], bs[2]); add!(aaron.favorite_books, bs[1], bs[3])
        qs = order_by(objects(DfUser), "username")
        for fields in ([:favorite_books], Dict(:favorite_books => ["exact"]))           # test_filtering, test_filtering_dictionary
            F(q) = FilterSet(DfUser; fields, queryset = qs, data = df_qd(q))
            @test df_names(F("favorite_books=$(bs[1].id)")) == ["aaron", "alex"]
            @test df_names(F("favorite_books=$(bs[1].id)&favorite_books=$(bs[3].id)")) == ["aaron", "alex"]
            @test df_names(F("favorite_books=$(bs[2].id)")) == ["alex"] && df_names(F("favorite_books=$(bs[4].id)")) == String[]
        end
        override_settings(FILTERS_NULL_CHOICE_LABEL = "No Favorites") do               # test_filtering_null
            @test df_names(FilterSet(DfUser; fields = [:favorite_books], data = df_qd("favorite_books=null"))) == ["jacob"]
        end
        # conjoined: users who like every chosen book
        C(q) = FilterSet(DfUser, [:favorite_books => ModelMultipleChoiceFilter(conjoined = true)]; queryset = qs, data = df_qd(q))
        @test df_names(C("favorite_books=$(bs[1].id)&favorite_books=$(bs[2].id)")) == ["alex"]
        @test df_names(C("favorite_books=$(bs[1].id)")) == ["aaron", "alex"]
        # test_filtering_on_non_required_fields: every author chosen leaves out the anonymous articles
        create(DfArticle; published = DateTime(2025), author = alex); create(DfArticle; published = DateTime(2025), author = alex)
        create(DfArticle; published = DateTime(2025))
        A = FilterSet(DfArticle, [:author => ModelMultipleChoiceFilter(objects(DfUser))];
                      data = QueryDict(["author" => [string(u.id) for u in objects(DfUser)]]))
        @test Set(a.id for a in A.qs) == Set(a.id for a in exclude(objects(DfArticle); author__isnull = true))
    end
    port_block() do       # NumberFilterTests, RangeFilterTests
        for (t, p) in [("Ender's Game", "10.0"), ("Rainbow Six", "15.0"), ("Snowcrash", "20.0"), ("Refund", "-10.0"), ("Free Book", "0.0")]
            create(DfBook; title = t, price = Juango.Decimal(p), average_rating = 1.0)
        end
        qs = order_by(objects(DfBook), "title")
        titles(fs) = [b.title for b in fs.qs]
        @test titles(FilterSet(DfBook; fields = [:price], queryset = qs, data = df_qd("price=10"))) == ["Ender's Game"]
        F(q = nothing) = FilterSet(DfBook, [:price => RangeFilter()]; fields = [:price], queryset = qs, data = q === nothing ? nothing : df_qd(q))
        @test titles(F()) == ["Ender's Game", "Free Book", "Rainbow Six", "Refund", "Snowcrash"]
        @test titles(F("price_min=5&price_max=15")) == ["Ender's Game", "Rainbow Six"]
        @test titles(F("price_min=11")) == ["Rainbow Six", "Snowcrash"]
        @test titles(F("price_max=19")) == ["Ender's Game", "Free Book", "Rainbow Six", "Refund"]
        @test titles(F("price_min=0&price_max=12")) == ["Ender's Game", "Free Book"]
        @test titles(F("price_min=-11&price_max=0")) == ["Free Book", "Refund"]
        @test titles(F("price_min=0&price_max=0")) == ["Free Book"]
        # one form field, a MultiWidget of two inputs (django-filter's RangeField and RangeWidget, #590)
        f = F("price_min=5&price_max=15")
        @test [x.name for x in f.form.fields] == [:price] && is_valid(f.form)
        @test f.form.cleaned_data[:price] == (start = 5.0, stop = 15.0)                  # RangeFieldTests.test_clean
        @test F("price_min=5").form.cleaned_data[:price] == (start = 5.0, stop = nothing)
        @test get(F("").form.cleaned_data, :price, nothing) === nothing
        h = tr("{{ f.form.price }}", Dict("f" => f))
        @test occursin("name=\"price_min\" value=\"5\"", h) && occursin("name=\"price_max\" value=\"15\"", h)
        bad = F("price_min=x&price_max=15")                                              # (a bad input: the field's error, the filter left out)
        @test !is_valid(bad.form) && haskey(bad.form.errors, :price) && length(titles(bad)) == 5
        @test titles(FilterSet(DfBook, [:price => RangeFilter(method = (qs, n, v) -> filter(qs; price__gt = v.start))]; queryset = qs,
                               data = df_qd("price_min=12"))) == ["Rainbow Six", "Snowcrash"]
        R = FilterSet(DfBook, [:price => RangeFilter(required = true)]; queryset = qs, data = df_qd("other=1"))
        @test !is_valid(R.form) && haskey(R.form.errors, :price)
    end
    port_block() do       # DateRangeFilterTests (relative to today: django-filter's mocks now())
        alex = create(DfUser; username = "alex")
        today = Juango.localdate()
        mk(d) = create(DfComment; date = d, author = alex, time = Time(9))
        c1 = mk(today - Day(14)); c2 = mk(today - Day(800)); c3 = mk(today - Day(5)); c4 = mk(today); c5 = mk(today - Day(1)); c6 = mk(today - Day(62))
        all_ = [c1, c2, c3, c4, c5, c6]
        F(v) = Set(c.id for c in FilterSet(DfComment, [:date => DateRangeFilter()]; data = df_qd("date=$v")).qs)
        @test F("today") == Set([c4.id])                                                # test_filtering_for_today
        @test F("yesterday") == Set([c5.id])                                            # test_filtering_for_yesterday
        @test F("week") == Set([c3.id, c4.id, c5.id])                                   # test_filtering_for_week
        @test F("month") == Set(c.id for c in all_ if year(c.date) == year(today) && month(c.date) == month(today))
        @test F("year") == Set(c.id for c in all_ if year(c.date) == year(today))
        @test F("") == Set(c.id for c in all_) && length(F("decade")) == 6              # (not a choice: left out)
        # custom choices and filters; keys must match
        G = FilterSet(DfComment, [:date => DateRangeFilter(choices = ["old" => "Old"], filters = Dict("old" => (qs, n) -> filter(qs, Q(Symbol(n, "__lt") => today - Day(100)))))];
                      data = df_qd("date=old"))
        @test [c.id for c in G.qs] == [c2.id]
        @test_throws ArgumentError DateRangeFilter(choices = ["a" => "A"], filters = Dict("b" => identity))
        @test occursin("<option value=\"week\">Past 7 days</option>", tr("{{ f.form.date }}", Dict("f" => FilterSet(DfComment, [:date => DateRangeFilter()]))))
    end
    port_block() do       # DateFromToRangeFilterTests, DateTimeFromToRangeFilterTests, IsoDateTimeFromToRangeFilterTests, TimeRangeFilterTests
        adam = create(DfUser; username = "adam")
        for d in (Date(2016, 1, 1), Date(2016, 1, 2), Date(2016, 1, 3), Date(2016, 1, 3))
            create(DfComment; date = d, author = adam, time = Time(10))
        end
        F = FilterSet(DfComment, [:published => DateFromToRangeFilter(field_name = "date")]; fields = [:date],
                      data = df_qd("published_after=2016-01-02&published_before=2016-01-03"))
        @test count(F.qs) == 3
        for dt in (DateTime(2016, 1, 1, 10), DateTime(2016, 1, 2, 12, 45), DateTime(2016, 1, 3, 18, 15), DateTime(2016, 1, 3, 19, 30))
            create(DfArticle; published = dt)
        end
        G = FilterSet(DfArticle, [:published => DateTimeFromToRangeFilter()]; data = df_qd("published_after=2016-01-02 10:00&published_before=2016-01-03 19:00"))
        @test count(G.qs) == 2
        off = settings.USE_TZ ? "%2B00:00" : ""
        I = FilterSet(DfArticle, [:published => IsoDateTimeFromToRangeFilter()];
                      data = df_qd("published_after=2016-01-02T10:00:00.000000$off&published_before=2016-01-03T19:00:00.000000$off"))
        @test count(I.qs) == 2
        # test_filtering_ignores_time: a date range on a datetime field takes whole days
        J = FilterSet(DfArticle, [:published => DateFromToRangeFilter()]; data = df_qd("published_after=2016-01-02&published_before=2016-01-03"))
        @test count(J.qs) == 3
        for t in (Time(7, 30), Time(8), Time(9, 30), Time(11))
            create(DfComment; time = t, author = adam, date = Date(2020))
        end
        T = FilterSet(DfComment, [:time => TimeRangeFilter()]; data = df_qd("time_after=8:00&time_before=10:00"), queryset = filter(objects(DfComment); date = Date(2020)))
        @test count(T.qs) == 2
        # one form field each (DateRangeFieldTests, DateTimeRangeFieldTests, TimeRangeFieldTests: their values, #590)
        @test :published in [x.name for x in F.form.fields] && !(:published_after in [x.name for x in F.form.fields]) && F.form.cleaned_data[:published] == (start = Date(2016, 1, 2), stop = Date(2016, 1, 3))
        @test G.form.cleaned_data[:published].start == DateTime(2016, 1, 2, 10) && G.form.cleaned_data[:published].stop == DateTime(2016, 1, 3, 19)
        @test T.form.cleaned_data[:time] == (start = Time(8), stop = Time(10))
        @test occursin("name=\"published_after\"", tr("{{ f.form.published }}", Dict("f" => F))) &&
              occursin("name=\"published_before\"", tr("{{ f.form.published }}", Dict("f" => F)))
    end
    port_block() do       # AllValuesFilterTests, AllValuesMultipleFilterTests
        create(DfUser; username = "alex"); create(DfUser; username = "jacob"); create(DfUser; username = "aaron")
        F(q = nothing) = FilterSet(DfUser, [:username => AllValuesFilter()]; fields = [:username], data = q === nothing ? nothing : df_qd(q))
        @test df_names(F()) == ["alex", "jacob", "aaron"] && df_names(F("username=alex")) == ["alex"]
        @test !is_valid(F("username=jose")) && df_names(F("username=jose")) == ["alex", "jacob", "aaron"]
        @test occursin("<option value=\"aaron\">aaron</option><option value=\"alex\">alex</option>", replace(tr("{{ f.form.username }}", Dict("f" => F())), r">\s+<" => "><"))
        M(q = nothing) = FilterSet(DfUser, [:username => AllValuesMultipleFilter()]; data = q === nothing ? nothing : df_qd(q))
        @test df_names(M("username=alex")) == ["alex"] && Set(df_names(M("username=alex&username=jacob"))) == Set(["alex", "jacob"])
        @test !is_valid(M("username=jose")) && length(df_names(M("username=jose"))) == 3
    end
    port_block() do       # LookupChoiceFilterTests
        for (t, p) in [("Ender's Game", "10.0"), ("Rainbow Six", "15.0"), ("Snowcrash", "20.0")]
            create(DfBook; title = t, price = Juango.Decimal(p), average_rating = 1.0)
        end
        B(q) = FilterSet(DfBook, [:price => LookupChoiceFilter(lookup_choices = ["lt", "gt"], field_class = NumberFilter)]; fields = [:price], data = df_qd(q))
        titles(fs) = sort([b.title for b in fs.qs])
        @test titles(B("price=15&price_lookup=lt")) == ["Ender's Game"]                 # test_filtering
        @test titles(B("price=15&price_lookup=gt")) == ["Snowcrash"]
        f = B("price=&price_lookup=lt"); @test is_valid(f) && length(titles(f)) == 3
        f = B("price=15"); @test !is_valid(f) && length(titles(f)) == 3
        @test B("price=asdf&price_lookup=lt").errors == Dict(:price => ["Enter a number."])    # test_inner_field_class_validation
        @test B("price=1&price_lookup=asdf").errors == Dict(:price => ["Select a valid choice. asdf is not one of the available choices."])
        @test B("price=1").errors == Dict(:price => ["Select a lookup."])                     # test_lookup_omitted
        html = tr("{{ f.form.price }}", Dict("f" => B("price=15&price_lookup=lt")))
        @test occursin("name=\"price\"", html) && occursin("name=\"price_lookup\"", html) && occursin("<option value=\"lt\" selected>Lt</option>", html)
    end
    port_block() do       # CSVFilterTests
        u1, u2, u3, u4 = df_users()
        t = DateTime(2025, 6, 1)
        a1 = create(DfArticle; author = u1, published = t + Hour(18)); a2 = create(DfArticle; author = u2, published = t + Hour(18))
        a3 = create(DfArticle; author = u1, published = t + Hour(16)); a4 = create(DfArticle; author = u2, published = t + Hour(16))
        U(q) = FilterSet(DfUser; fields = Dict(:username => ["in"], :status => ["in"]), queryset = order_by(objects(DfUser), "id"),
                         data = q === nothing ? nothing : q isa QueryDict ? q : QueryDict(q))
        pks(fs) = [o.id for o in fs.qs]
        for (q, exp) in [(nothing, [u1, u2, u3, u4]), (QueryDict("status__in=1&status__in=2"), [u2, u3]), (Dict("status__in" => ""), [u1, u2, u3, u4]),
                         (Dict("status__in" => ","), DfUser[]), (Dict("status__in" => "0"), [u4]), (Dict("status__in" => "0,2"), [u2, u3, u4]),
                         (Dict("status__in" => "0,,1"), [u1, u4]), (Dict("status__in" => "2"), [u2, u3])]        # test_numeric_filtering
            @test pks(U(q)) == [u.id for u in exp]
        end
        for (q, exp) in [(QueryDict("username__in=alex&username__in=aaron"), [u3]), (Dict("username__in" => ""), [u1, u2, u3, u4]),
                         (Dict("username__in" => ","), DfUser[]), (Dict("username__in" => "alex"), [u1]), (Dict("username__in" => "alex,aaron"), [u1, u3]),
                         (Dict("username__in" => "alex,,aaron"), [u1, u3]), (Dict("username__in" => "alex,"), [u1])]   # test_string_filtering
            @test pks(U(q)) == [u.id for u in exp]
        end
        A(q) = FilterSet(DfArticle; fields = Dict(:author => ["in"], :published => ["in"]), queryset = order_by(objects(DfArticle), "id"),
                         data = q isa QueryDict ? q : QueryDict(q))
        after, before = "2025-06-01 18:00:00", "2025-06-01 16:00:00"
        for (q, exp) in [(Dict("published__in" => after), [a1, a2]), (Dict("published__in" => "$after,$before"), [a1, a2, a3, a4]),
                         (Dict("published__in" => ","), DfArticle[]), (Dict("published__in" => "$after,"), [a1, a2])]   # test_datetime_filtering
            @test pks(A(q)) == [a.id for a in exp]
        end
        for (q, exp) in [(QueryDict("author__in=$(u1.id)&author__in=$(u2.id)"), [a2, a4]), (Dict("author__in" => ""), [a1, a2, a3, a4]),
                         (Dict("author__in" => ","), DfArticle[]), (Dict("author__in" => "$(u1.id)"), [a1, a3]),
                         (Dict("author__in" => "$(u1.id),,$(u2.id)"), [a1, a2, a3, a4])]                               # test_related_filtering
            @test pks(A(q)) == [a.id for a in exp]
        end
        @test !is_valid(U(Dict("status__in" => "x"))) && U(Dict("status__in" => "x")).errors[:status__in] == ["Enter a whole number."]
        @test occursin("help", lowercase(tr("{{ f.form.status__in.help_text }}", Dict("f" => U(nothing))))) == false
        @test tr("{{ f.form.status__in.help_text }}", Dict("f" => U(nothing))) == "Multiple values may be separated by commas."
        override_settings(FILTERS_DISABLE_HELP_TEXT = true) do                                                       # test_conf: DISABLE_HELP_TEXT
            @test tr("{{ f.form.status__in.help_text }}", Dict("f" => U(nothing))) == ""
        end
        # declared: BaseInFilter of a NumberFilter
        N = FilterSet(DfUser, [:ids => BaseInFilter(NumberFilter(field_name = "id"))]; data = QueryDict("ids=$(u1.id),$(u3.id)"))
        @test sort(pks(N)) == [u1.id, u3.id]
    end
    port_block() do       # CSVRangeFilterTests
        u1, u2 = df_users()
        t = DateTime(2025, 6, 1)
        create(DfArticle; author = u1, published = t + Hour(18)); create(DfArticle; author = u2, published = t + Hour(17))
        create(DfArticle; author = u1, published = t + Hour(17)); create(DfArticle; author = u2, published = t + Hour(16))
        F(q = nothing) = FilterSet(DfArticle; fields = Dict(:published => ["range"]), data = q === nothing ? nothing : QueryDict(q))
        after, around, before = "2025-06-01 18:00:00", "2025-06-01 17:00:00", "2025-06-01 16:00:00"
        @test count(F().qs) == 4
        f = F(Dict("published__range" => "")); @test is_valid(f) && count(f.qs) == 4      # empty value is a noop
        @test count(F(Dict("published__range" => ",")).qs) == 0
        @test !is_valid(F(Dict("published__range" => before)))
        @test count(F(Dict("published__range" => "$before,$around")).qs) == 3
        @test !is_valid(F(Dict("published__range" => "$before,,$after")))
        @test count(F(Dict("published__range" => "$before,")).qs) == 0
        @test F(Dict("published__range" => before)).errors[:published__range] == ["Range query expects two values."]
    end
    port_block() do       # OrderingFilterTests
        df_users()
        F(q) = FilterSet(DfUser, [:o => OrderingFilter([:username])]; fields = [:username], data = q isa QueryDict ? q : QueryDict(q))
        for q in (Dict("o" => "username"), QueryDict("o=username,"))                    # test_ordering
            @test df_names(F(q)) == ["aaron", "alex", "carl", "jacob"]
        end
        for q in (Dict("o" => ","), QueryDict("o=%2c"), QueryDict("o=,"))                # test_csv_input
            f = F(q); @test is_valid(f) && df_names(f) == ["alex", "jacob", "aaron", "carl"]
        end
    end
    port_block() do       # MiscFilterSetTests: test_filtering_with_multiple_filters, required filters
        create(DfUser; username = "alex", last_name = "johnson", status = 1); create(DfUser; username = "jacob", last_name = "johnson", status = 2)
        create(DfUser; username = "aaron", last_name = "white", status = 2); create(DfUser; username = "carl", last_name = "black", status = 0)
        F(q) = FilterSet(DfUser; fields = [:username, :status], data = QueryDict(q))
        @test df_names(F("username=alex&status=1")) == ["alex"] && df_names(F("username=alex&status=2")) == String[]
        R(q) = FilterSet(DfUser, [:last_name => CharFilter(required = true)]; data = QueryDict(q))
        @test !is_valid(R("")) && R("").errors[:last_name] == ["This field is required."] && is_valid(R("last_name=white"))
        @test df_names(R("last_name=white")) == ["aaron"]
        # exclude
        X(q) = FilterSet(DfUser, [:last_name => CharFilter(exclude = true)]; data = QueryDict(q))
        @test df_names(X("last_name=johnson")) == ["aaron", "carl"]
    end
end

@testset "django-filter: test_filterset (#564)" begin
    # generated filters: kinds, "__all__", exclude, declared filters in their place
    g = FilterSet(DfBook; fields = "__all__")
    @test first.(g.filters) == [:title, :price, :average_rating] && all(p -> p.second.kind in (:char, :number), g.filters)
    @test first.(FilterSet(DfBook; fields = "__all__", exclude = [:price]).filters) == [:title, :average_rating]
    @test first.(FilterSet(DfBook; exclude = [:price]).filters) == [:title, :average_rating]
    u = FilterSet(DfUser; fields = "__all__")
    @test Dict(n => f.kind for (n, f) in u.filters) == Dict(:username => :char, :first_name => :char, :last_name => :char, :status => :choice,
                                                            :is_active => :boolean, :is_employed => :boolean, :favorite_books => :modelmultichoice)
    d = FilterSet(DfBook, [:title => CharFilter(lookup = "icontains"), :extra => CharFilter(field_name = :title)]; fields = [:price, :title])
    @test first.(d.filters) == [:price, :title, :extra] && d.filters[2].second.lookup == "icontains"
    k = FilterSet(DfComment; fields = Dict(:date => ["year", "lt"], :time => ["gte"], :author => ["in", "isnull"]))
    kinds = Dict(n => f.kind for (n, f) in k.filters)
    @test kinds[:date__year] === :number && kinds[:date__lt] === :date && kinds[:time__gte] === :time && kinds[:author__in] === :csv &&
          kinds[:author__isnull] === :boolean
    @test FilterSet(DfUUIDModel; fields = [:uuid]).filters[1].second.kind === :uuid
    # unknown_field_behavior and filter_overrides
    e = try FilterSet(DfJSONModel; fields = [:name, :data]); nothing catch e; e end
    @test e isa ArgumentError && occursin("FilterSet resolved field 'data' with 'exact' lookup to an unrecognized field type json", e.msg) &&
          occursin("filter_overrides", e.msg)
    @test first.(FilterSet(DfJSONModel; fields = [:name, :data], unknown_field_behavior = :ignore).filters) == [:name]
    w = @test_logs (:warn, r"unrecognized field type json") FilterSet(DfJSONModel; fields = [:name, :data], unknown_field_behavior = :warn)
    @test first.(w.filters) == [:name]
    o = FilterSet(DfJSONModel; fields = [:data], filter_overrides = Dict(:json => (filter_class = CharFilter, extra = f -> (lookup_expr = "icontains",))))
    @test o.filters[1].second.kind === :char && o.filters[1].second.lookup == "icontains"
    o2 = FilterSet(DfBook; fields = [:title], filter_overrides = Dict(:char => (filter_class = CharFilter, extra = f -> (lookup = "istartswith",))))
    @test o2.filters[1].second.lookup == "istartswith"
    # filterset_factory
    F = filterset_factory(DfBook; fields = [:title])
    port_block() do
        create(DfBook; title = "Snowcrash", price = Juango.Decimal("1"), average_rating = 1.0); create(DfBook; title = "Other", price = Juango.Decimal("1"), average_rating = 1.0)
        fs = F(QueryDict("title=Snowcrash"))
        @test fs isa FilterSet && [b.title for b in fs.qs] == ["Snowcrash"] && first.(fs.filters) == [:title]
        @test length(collect(filterset_factory(DfBook)().qs)) == 2
        # form: Form options of the filter form (django-filter's Meta.form)
        c = FilterSet(DfBook; fields = [:title], form = (clean = f -> (get(f.cleaned_data, :title, nothing) == "bad" && add_error!(f, :title, "No bad titles.")),),
                      data = QueryDict("title=bad"))
        @test !is_valid(c) && c.errors[:title] == ["No bad titles."]
    end
    # labels: django-filter's (label_for_filter) for filters of model fields
    lbl(fs, n) = Juango.label(fs.form.fields[findfirst(x -> x.name === n, fs.form.fields)])
    l = FilterSet(DfArticle, [:name => CharFilter(lookup = "icontains"), :mine => CharFilter(field_name = "author__first_name", exclude = true),
                              :q => CharFilter(method = (qs, n, v) -> qs)]; fields = Dict(:published => ["gte", "year__lt"]))
    @test lbl(l, :published__gte) == "Published is greater than or equal to" && lbl(l, :published__year__lt) == "Published year is less than"
    @test lbl(l, :name) == "Title contains" && lbl(l, :mine) == "Exclude author first name" && lbl(l, :q) == "Q"
    override_settings(FILTERS_VERBOSE_LOOKUPS = () -> Dict("exact" => "", "icontains" => "has")) do        # test_conf: VERBOSE_LOOKUPS
        @test lbl(FilterSet(DfArticle, [:name => CharFilter(lookup = "icontains")]), :name) == "Title has"
    end
    override_settings(FILTERS_DEFAULT_LOOKUP_EXPR = "icontains") do                                        # test_conf: DEFAULT_LOOKUP_EXPR
        @test CharFilter().lookup == "icontains"
    end
    override_settings(FILTERS_EMPTY_CHOICE_LABEL = "Any", FILTERS_NULL_CHOICE_LABEL = "None", FILTERS_NULL_CHOICE_VALUE = "NONE") do  # test_conf
        html = tr("{{ f.form.status }}", Dict("f" => FilterSet(DfUser; fields = [:status])))
        @test occursin("<option value=\"\" selected>Any</option>", html) && occursin("<option value=\"NONE\">None</option>", html)
    end
end

@testset "django-filter: test_utils, test_widgets (#564)" begin
    # LabelForFilterTests
    @test label_for_filter(DfArticle, "name", "in") == "Title is in"
    @test label_for_filter(DfArticle, "author__first_name", "in") == "Author first name is in"
    @test label_for_filter(DfArticle, "name", "in"; exclude = true) == "Exclude title is in"
    @test label_for_filter(DfArticle, "author__first_name", "in"; exclude = true) == "Exclude author first name is in"
    @test label_for_filter(DfArticle, "name", "exact") == "Title"
    @test label_for_filter(DfNetworkSetting, "cidr", "contains"; exclude = true) == "Exclude CIDR contains"
    @test Juango.verbose_lookup_expr("exact") == "" && Juango.verbose_lookup_expr("year__lt") == "year is less than"

    squash(h) = replace(strip(string(h)), r">\s+<" => "><")
    # LinkWidgetTests
    @test squash(Juango.render(LinkWidget(), "price", "")) == "<ul></ul>"                          # test_widget_without_choices
    w = LinkWidget(choices = ["test-val1" => "test-label1", "test-val2" => "test-label2"])
    plain = "<ul><li><a href=\"?price=test-val1\">test-label1</a></li><li><a href=\"?price=test-val2\">test-label2</a></li></ul>"
    @test squash(Juango.render(w, "price", "")) == plain && squash(Juango.render(w, "price", nothing)) == plain   # test_widget
    @test squash(Juango.render(w, "price", "test-val1")) ==
          "<ul><li><a class=\"selected\" href=\"?price=test-val1\">test-label1</a></li><li><a href=\"?price=test-val2\">test-label2</a></li></ul>"
    w2 = LinkWidget(choices = ["" => "---------", "a" => "A"])                                     # test_widget_with_blank_choice
    @test squash(Juango.render(w2, "price", nothing)) == "<ul><li><a class=\"selected\" href=\"?price=\">All</a></li><li><a href=\"?price=a\">A</a></li></ul>"
    w3 = LinkWidget(choices = ["a" => "A", "b" => "B"])                                            # test_widget_value_from_datadict
    @test Juango.value_from_datadict(w3, QueryDict("price=b&other=1"), nothing, "price") == "b"
    @test squash(Juango.render(w3, "price", "b")) ==
          "<ul><li><a href=\"?price=a&amp;other=1\">A</a></li><li><a class=\"selected\" href=\"?price=b&amp;other=1\">B</a></li></ul>"
    # in a filter's form: the links keep the other parameters
    port_block() do
        create(DfUser; username = "alex", status = 1)
        fs = FilterSet(DfUser, [:status => ChoiceFilter(choices = DF_STATUS, widget = LinkWidget())]; data = QueryDict("status=1&page=2"))
        h = squash(tr("{{ f.form.status }}", Dict("f" => fs)))
        @test occursin("<a class=\"selected\" href=\"?status=1&amp;page=2\">Manager</a>", h) && occursin(">All</a>", h)
        @test df_names(fs) == ["alex"]
    end
    # BooleanWidgetTests
    b = BooleanWidget()
    @test squash(Juango.render(b, "price", true)) ==
          "<select name=\"price\"><option value=\"\">Unknown</option><option value=\"true\" selected>Yes</option><option value=\"false\">No</option></select>"
    @test occursin("<option value=\"false\" selected>No</option>", squash(Juango.render(b, "price", false)))
    @test occursin("<option value=\"\" selected>Unknown</option>", squash(Juango.render(b, "price", "")))
    for (v, exp) in [("1", true), ("0", false), ("true", true), ("True", true), ("false", false), ("False", false), ("", nothing), ("x", nothing)]
        @test Juango.value_from_datadict(b, QueryDict(["price" => v]), nothing, "price") === exp                # test_widget_value_from_datadict
    end
    # CSVWidgetTests
    c = CSVWidget()
    @test squash(Juango.render(c, "price", [1, 2])) == "<input type=\"text\" name=\"price\" value=\"1,2\">"
    @test squash(Juango.render(c, "price", nothing)) == "<input type=\"text\" name=\"price\">"
    @test Juango.value_from_datadict(c, QueryDict("price=1,2"), nothing, "price") == "1,2"
    @test Juango.value_from_datadict(c, QueryDict("other=1"), nothing, "price") === nothing
    # RangeWidgetTests, DateRangeWidgetTests, SuffixedMultiWidgetTests
    r = RangeWidget()
    @test squash(Juango.render(r, "price", (start = 9, stop = 12))) ==
          "<input type=\"text\" name=\"price_min\" value=\"9\"><input type=\"text\" name=\"price_max\" value=\"12\">"
    @test squash(Juango.render(r, "price", nothing)) == "<input type=\"text\" name=\"price_min\"><input type=\"text\" name=\"price_max\">"
    @test Juango.value_from_datadict(r, QueryDict("price_min=1&price_max=5"), nothing, "price") == ["1", "5"]
    @test occursin("name=\"date_after\"", squash(Juango.render(DateRangeWidget(), "date", nothing)))
    s = SuffixedMultiWidget([TextInput(), TextInput()]; suffixes = ["", "lookup"])
    @test Juango.value_from_datadict(s, QueryDict("price=1&price_lookup=gt"), nothing, "price") == ["1", "gt"]
    @test !Juango.value_omitted_from_data(s, QueryDict("price_lookup=gt"), nothing, "price") &&
          Juango.value_omitted_from_data(s, QueryDict("other=1"), nothing, "price")
end

@testset "django-filter: test_views (#564)" begin
    write(joinpath(TPL, "df_books.html"), "{% for b in object_list %}[{{ b.title }}]{% endfor %}|{{ filter.form.title }}|{{ dfbook_list|length }}")
    write(joinpath(TPL, "dfbook_filter.html"), "default:{% for b in object_list %}[{{ b.title }}]{% endfor %}")
    port_block() do
        for t in ("Ender's Game", "Rainbow Six", "Snowcrash")
            create(DfBook; title = t, price = Juango.Decimal("1.00"), average_rating = 3.0)
        end
        rf = RequestFactory()
        bodyof(r) = String(copy(r.body))
        view = FilterView(DfBook; template = "df_books.html")
        r = view(get(rf, "/books/"))                                                              # test_view
        @test r.status == 200 && all(t -> occursin("[" * escape_html(t) * "]", bodyof(r)), ("Ender's Game", "Rainbow Six", "Snowcrash"))
        h = bodyof(view(get(rf, "/books/?title=Snowcrash")))                                      # test_view_filtering_on_title
        @test occursin("[Snowcrash]", h) && !occursin("Rainbow", h)
        @test occursin("name=\"title\" id=\"id_title\" value=\"Snowcrash\"", h)
        @test endswith(h, "|1")
        r = FilterView(DfBook; filterset_class = filterset_factory(DfBook))(get(rf, "/books/"))  # test_view_with_filterset_not_model (default template)
        @test r.status == 200 && startswith(bodyof(r), "default:") && occursin("[Snowcrash]", bodyof(r))
        v2 = FilterView(DfBook; filterset_fields = [:price], template = "df_books.html")         # test_view_with_model_and_fields_no_filterset
        @test count("[", bodyof(v2(get(rf, "/books/?price=1.0")))) == 3 && count("[", bodyof(v2(get(rf, "/books/?title=Snowcrash")))) == 3
        h = bodyof(FilterView(DfBook; template = "df_books.html")(get(rf, "/books/?title=Snowcrash&price=four%20dollars")))   # test_view_with_strict_errors
        @test !occursin("[", h)
        h = bodyof(FilterView(DfBook; template = "df_books.html", strict = false)(get(rf, "/books/?title=Snowcrash&price=four%20dollars")))
        @test occursin("[Snowcrash]", h) && count("[", h) == 1                                    # test_view_with_non_strict_errors
        h = bodyof(FilterView(DfBook; template = "df_books.html", queryset = filter(objects(DfBook); title = "Snowcrash"))(get(rf, "/books/")))
        @test h |> x -> count("[", x) == 1                                                        # test_view_with_unbound_filter_form_returns_initial_queryset
        # a list of filters, paginated
        pv = FilterView(DfBook; filterset_class = [:title => CharFilter(lookup = "icontains")], paginate_by = 2, template = "df_books.html")
        @test count("[", bodyof(pv(get(rf, "/books/")))) == 2 && count("[", bodyof(pv(get(rf, "/books/?page=2")))) == 1
        @test bodyof(pv(get(rf, "/books/?title=SIX"))) |> x -> occursin("[Rainbow Six]", x) && count("[", x) == 1
    end
end
