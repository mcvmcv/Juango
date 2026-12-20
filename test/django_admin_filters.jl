# Django's admin list filter tests, ported (#529): tests/admin_filters (a filter class given with a field, several
# values of a parameter, a FieldListFilter of one's own with list_separator, has_output, SimpleListFilter parameter
# names) and admin_views' test_filter_with_custom_template. The rest of tests/admin_filters is in django_admin.jl.
# julia --project=test test/django_admin_filters.jl   (see setup.jl)
#
# Django's tests build a ChangeList and read its filter specs; these read `Admin.filter_specs` (the sidebar) and
# the rows the change list page shows. Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DlfPerson
    username = CharField(max_length = 30)
    email = CharField(max_length = 60, blank = true)
    Meta(table = "dlf_person")
end
Base.show(io::IO, p::DlfPerson) = print(io, p.username)
@model struct DlfDepartment
    code = CharField(max_length = 4, unique = true)
    description = CharField(max_length = 50, blank = true, null = true)
    Meta(table = "dlf_department")
end
Base.show(io::IO, d::DlfDepartment) = print(io, something(d.description, d.code))
@model struct DlfEmployee
    department = ForeignKey(DlfDepartment, on_delete = :CASCADE)
    name = CharField(max_length = 100)
    Meta(table = "dlf_employee", ordering = ["name"])
end
Base.show(io::IO, e::DlfEmployee) = print(io, e.name)
@model struct DlfBook
    title = CharField(max_length = 50)
    year = PositiveIntegerField(null = true, blank = true)
    author = ForeignKey(DlfPerson, on_delete = :SET_NULL, related_name = :books_authored, blank = true, null = true)
    is_best_seller = BooleanField(default = false, null = true)
    category = CharField(max_length = 20, blank = true, null = true,
                         choices = [("non-fiction", "Non-Fictional"), ("fiction", "Fictional"), (nothing, "Not categorized")])
    Meta(table = "dlf_book", ordering = ["-id"])
end
Base.show(io::IO, b::DlfBook) = print(io, b.title)

redirect_stdout(devnull) do
    ms = [DlfPerson, DlfDepartment, DlfEmployee, DlfBook]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
dlf_client(name) = (u = create_superuser(name; password = "secret"); c = Client(); force_login!(c, get(User; id = u.id)); c)
"The primary keys of the rows a change list page shows, sorted."
dlf_listed(r) = sort([parse(Int, m[1]) for m in eachmatch(r"name=\"_selected_action\" value=\"([^\"]+)\"", text(r))])
dlf_req(q = "") = Request("GET", "/" * (isempty(q) ? "" : "?" * q))
dlf_specs(T, q = "") = Admin.filter_specs(dlf_req(q), Admin.get_model_admin(T))
dlf_choices(spec) = [(c["display"], c["selected"], c["query_string"]) for c in spec["choices"]]
"Register a model's admin for one block."
function dlf_admin(f, T; kw...)
    Admin.register!(T; kw...)
    try
        f()
    finally
        Admin.unregister!(T)
    end
end

@testset "django admin_filters: filter classes, several values, own filters, has_output (#529)" begin
    port_block() do
        c = dlf_client("dlf_super1")
        alfred = create(DlfPerson; username = "alfred", email = "alfred@example.com")
        bob = create(DlfPerson; username = "bob", email = "bob@example.com")
        lisa = create(DlfPerson; username = "lisa", email = "lisa@example.com")
        bio = create(DlfBook; title = "Julius Caesar", year = 1993, author = alfred, is_best_seller = false, category = "non-fiction")
        django = create(DlfBook; title = "The Django Book", year = nothing, author = bob, is_best_seller = nothing, category = "fiction")
        guitar = create(DlfBook; title = "Gipsy guitar for dummies", year = 2002, is_best_seller = true, category = nothing)
        djangonaut = create(DlfBook; title = "Djangonaut: an art of living", year = 2009, author = alfred, is_best_seller = true,
                            category = "non-fiction")
        books(q) = dlf_listed(get(c, "/admin/project/dlfbook/?" * q))
        # test_booleanfieldlistfilter_tuple (the filter class given with the field)
        dlf_admin(DlfBook; list_filter = [:is_best_seller => Admin.BooleanFieldListFilter]) do
            @test books("is_best_seller__exact=0") == [bio.id]
            spec = only(dlf_specs(DlfBook, "is_best_seller__exact=0"))
            @test spec["title"] == "Is best seller" && ("No", true, "?is_best_seller__exact=0") in dlf_choices(spec)
            @test books("is_best_seller__exact=1") == sort([guitar.id, djangonaut.id])
            @test ("Yes", true, "?is_best_seller__exact=1") in dlf_choices(only(dlf_specs(DlfBook, "is_best_seller__exact=1")))
            @test books("is_best_seller__isnull=True") == [django.id]
            @test ("Unknown", true, "?is_best_seller__isnull=True") in dlf_choices(only(dlf_specs(DlfBook, "is_best_seller__isnull=True")))
        end
        # (a filter class of another kind than the field's: AllValuesFieldListFilter for a foreign key, its key values)
        dlf_admin(DlfBook; list_filter = [:author => Admin.AllValuesFieldListFilter]) do
            ch = dlf_choices(only(dlf_specs(DlfBook)))
            @test ("$(alfred.id)", false, "?author=$(alfred.id)") in ch && !any(x -> x[1] == "lisa", ch)
            @test books("author=$(alfred.id)") == sort([bio.id, djangonaut.id])
        end
        @test_throws ArgumentError Admin.list_filters(dlf_req(), (Admin.register!(DlfBook; list_filter = [:title => Admin.RelatedFieldListFilter]);
                                                                  Admin.get_model_admin(DlfBook)))
        Admin.unregister!(DlfBook)
        dlf_admin(DlfBook; list_filter = [:author, :category, :author__email]) do
            # test_multi_related_field_filter
            @test books("author__id__exact=$(alfred.id)&author__id__exact=$(bob.id)") == sort([bio.id, django.id, djangonaut.id])
            specs = dlf_specs(DlfBook, "author__id__exact=$(alfred.id)&author__id__exact=$(bob.id)")
            @test dlf_choices(specs[1])[1:4] == [("All", false, "?"), ("alfred", true, "?author__id__exact=$(alfred.id)"),
                                                 ("bob", true, "?author__id__exact=$(bob.id)"), ("lisa", false, "?author__id__exact=$(lisa.id)")]
            # test_multi_choice_field_filter
            @test books("category__exact=non-fiction&category__exact=fiction") == sort([bio.id, django.id, djangonaut.id])
            @test dlf_choices(dlf_specs(DlfBook, "category__exact=non-fiction&category__exact=fiction")[2]) ==
                  [("All", false, "?"), ("Non-Fictional", true, "?category__exact=non-fiction"), ("Fictional", true, "?category__exact=fiction"),
                   ("Not categorized", false, "?category__isnull=True")]
            # test_multi_all_values_field_filter
            @test books("author__email=bob%40example.com&author__email=lisa%40example.com") == [django.id]
            @test dlf_choices(dlf_specs(DlfBook, "author__email=bob%40example.com&author__email=lisa%40example.com")[3]) ==
                  [("All", false, "?"), ("alfred@example.com", false, "?author__email=alfred%40example.com"),
                   ("bob@example.com", true, "?author__email=bob%40example.com"), ("-", false, "?author__email__isnull=True")]
            # test_fieldlistfilter_multiple_invalid_lookup_parameters (not a key: the filters are dropped, ?e=1)
            r = get(c, "/admin/project/dlfbook/?author__id__exact=$(alfred.id),$(bob.id)")
            @test r.status == 302 && endswith(getheader(r, "Location"), "?e=1")
            # (a lookup no filter uses, given twice: any of its values, as Django's build_q_object_from_lookup_parameters)
            @test books("year=1993&year=2002") == sort([bio.id, guitar.id])
            @test books("year__in=1993,2009") == sort([bio.id, djangonaut.id])
        end
        # test_simplelistfilter_with_none_returning_lookups (no lookups: the filter isn't shown)
        none = Admin.ListFilter("publication decade", "publication-decade"; lookups = (req, ma) -> nothing, queryset = (req, qs, v) -> qs)
        dlf_admin(DlfBook; list_filter = [none]) do
            @test isempty(dlf_specs(DlfBook))
            @test !occursin("publication decade", text(get(c, "/admin/project/dlfbook/")))
        end
        # test_parameter_ends_with__in__or__isnull (a SimpleListFilter's parameter isn't taken for a field lookup)
        decade_lookups(req, ma) = [("the 80s", "the 1980's"), ("the 90s", "the 1990's"), ("the 00s", "the 2000's")]
        decade_qs(req, qs, v) = v == "the 90s" ? filter(qs; year__gte = 1990, year__lte = 1999) :
                                v == "the 00s" ? filter(qs; year__gte = 2000, year__lte = 2009) : qs
        for param in ("decade__in", "decade__isnull")
            dec = Admin.ListFilter("publication decade", param; lookups = decade_lookups, queryset = decade_qs)
            dlf_admin(DlfBook; list_filter = [dec]) do
                @test books("$param=the+90s") == [bio.id]
                spec = only(dlf_specs(DlfBook, "$param=the+90s"))
                @test spec["title"] == "publication decade" && dlf_choices(spec)[3] == ("the 1990's", true, "?$param=the+90s")
            end
        end
        # test_filter_with_custom_template (admin_views: a filter class with a template of its own)
        tpl = mktempdir()
        write(joinpath(tpl, "dlf_custom_filter_template.html"), "<h3>By {{ title }} (custom)</h3><ul>{% for choice in choices %}<li><a href=\"{{ choice.query_string }}\">{{ choice.display }}</a></li>{% endfor %}</ul>")
        try
            override_settings(; TEMPLATE_DIRS = vcat([tpl], collect(settings.TEMPLATE_DIRS))) do
                own = Admin.FieldListFilter(base = Admin.BooleanFieldListFilter, template = "dlf_custom_filter_template.html")
                dlf_admin(DlfBook; list_filter = [:is_best_seller => own]) do
                    r = get(c, "/admin/project/dlfbook/")
                    @test assert_template_used(r, "dlf_custom_filter_template.html") && occursin("By Is best seller (custom)", text(r))
                end
                # (an Admin.ListFilter's template)
                dec = Admin.ListFilter("publication decade", "decade"; lookups = decade_lookups, queryset = decade_qs,
                                       template = "dlf_custom_filter_template.html")
                dlf_admin(DlfBook; list_filter = [dec]) do
                    @test occursin("By publication decade (custom)", text(get(c, "/admin/project/dlfbook/")))
                end
            end
        finally
            rm(tpl; recursive = true)
        end
        # (a FieldListFilter of one's own: its choices and queryset)
        decade = Admin.FieldListFilter(expected_parameters = p -> [p * "__decade"],
                                       choices = (req, ma, p) -> ["1990s" => Dict(p * "__decade" => "199"), "2000s" => Dict(p * "__decade" => "200")],
                                       queryset = (req, qs, vals) -> (d = parse(Int, last(vals["year__decade"])); filter(qs; year__gte = d * 10, year__lt = d * 10 + 10)),
                                       title = "decade")
        dlf_admin(DlfBook; list_filter = [:year => decade]) do
            @test books("year__decade=200") == sort([guitar.id, djangonaut.id])
            spec = only(dlf_specs(DlfBook, "year__decade=199"))
            @test spec["title"] == "decade" && dlf_choices(spec) == [("All", false, "?"), ("1990s", true, "?year__decade=199"), ("2000s", false, "?year__decade=200")]
        end
        # (has_output = false: not shown, and its parameter isn't used)
        dlf_admin(DlfBook; list_filter = [:year => Admin.FieldListFilter(has_output = false)]) do
            @test isempty(dlf_specs(DlfBook)) && books("year=1993") == sort([bio.id, django.id, guitar.id, djangonaut.id])
        end
    end
end

@testset "django admin_filters: test_lookup_using_custom_divider, has_output of a relation (#529)" begin
    port_block() do
        c = dlf_client("dlf_super2")
        design = create(DlfDepartment; code = "DSN", description = "Design")
        jack = create(DlfEmployee; department = design, name = "Jack Red")
        john = create(DlfEmployee; department = design, name = "John Blue")
        jane = create(DlfEmployee; department = design, name = "Jane,Green")
        emps(q) = dlf_listed(get(c, "/admin/project/dlfemployee/?" * q))
        divider = Admin.FieldListFilter(expected_parameters = p -> [p * "__in"], list_separator = "|")
        dlf_admin(DlfEmployee; list_filter = [:name => divider]) do
            # test for lookup with custom divider
            @test emps("name__in=" * Juango.urlquote("Jane,Green|Jack Red")) == sort([jane.id, jack.id])
            # test for lookup with comma in the lookup string
            @test emps("name=" * Juango.urlquote("Jane,Green")) == [jane.id]
        end
        # a related filter with a single choice (one department, a key that can't be empty) has no output: not shown, not used
        dlf_admin(DlfEmployee; list_filter = [:department]) do
            @test isempty(dlf_specs(DlfEmployee))
            dev = create(DlfDepartment; code = "DEV", description = "Development")
            spec = only(dlf_specs(DlfEmployee))
            @test [x[1] for x in dlf_choices(spec)] == ["All", "Design", "Development"]
            @test emps("department__id__exact=$(dev.id)") == Int[]
        end
    end
end

let us = filter(User; username__startswith = "dlf_")
    delete!(filter(through(User, :user_permissions); user__in = us))
    delete!(filter(through(User, :groups); user__in = us))
    delete!(us)
end
