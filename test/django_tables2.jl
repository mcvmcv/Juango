# django-tables2's tests, ported (#572): test_pinned_rows.py, test_paginators.py (LazyPaginator), test_views.py
# (SingleTableView, MultiTableView, ExportMixin), test_config.py (per_page from the query string), test_extra_columns.py,
# test_footer.py/test_core.py (show_header, show_footer, hide/show), test_ordering.py (initial_sort_descending,
# order_<column>), test_templates.py (the themes; {% export_url %}) and columns/test_filecolumn.py, test_jsoncolumn.py.
# julia --project=test test/django_tables2.jl   (see setup.jl)
#
# Juango's Table is a value built with options (django-tables2's Meta) and columns as `name => Column(...)` pairs;
# its themes are django-tables2's templates (django_tables2/*.html), with their blocks. Each test keeps its name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct TbPerson
    first_name = CharField(max_length = 100)
    last_name = CharField(max_length = 100, default = "")
    age = IntegerField(default = 0)
    data = JSONField(null = true)
    Meta(table = "tb_person", ordering = ["id"])
end
redirect_stdout(devnull) do
    Juango.sync_models!([TbPerson]); push!(PORT_MODELS, TbPerson)
end

const T2 = Juango.Tables
tb_req(q = "") = Request("GET", "/people/" * (isempty(q) ? "" : "?" * q))
tb_squash(h) = replace(strip(string(h)), r">\s+<" => "><")
"A table's HTML with the templates' layout taken out: no space around tags, nor before a tag's `>`."
tb_norm(h) = replace(replace(strip(h), r"(<\w+)\s+" => s"\1 "), r"\s+>" => ">", r">\s+" => ">", r"\s+<" => "<")
tb_render(t) = tb_norm(T2.render_table(t).s)
tb_tds(html) = [m.captures[1] for m in eachmatch(r"<td[^>]*>(.*?)</td>", html)]

struct TbPinned
    name::String
    age::Int
end
@testset "django-tables2: test_pinned_rows (#572)" begin
    cols = [:name, :occupation, :age]
    top(t) = [TbPinned("Ron", 90), TbPinned("Jon", 10)]
    bottom(t) = [Dict("occupation" => "Sum age", "age" => 130)]
    mk(rows; kw...) = T2.Table(rows, tb_req(); columns = cols, pinned_rows_top = top, pinned_rows_bottom = bottom, kw...)
    t = mk([Dict("name" => "Grzegorz", "age" => 30, "occupation" => "programmer")])
    html = tb_render(t)                                                          # test_as_html
    @test count("<thead><tr>", html) == 1 && count(r"<th[ >]", html) == 3
    @test count("<tr", html) == 5 && length(tb_tds(html)) == 12
    @test tb_tds(html) == ["Ron", "—", "90", "Jon", "—", "10", "Grzegorz", "programmer", "30", "—", "Sum age", "130"]
    @test count("class=\"pinned-row\"", html) == 3
    h2 = tb_render(mk([Dict("name" => "G", "age" => 30, "occupation" => "p")]; pinned_row_attrs = Dict("class" => "super-mega-row", "data-foo" => "bar")))
    @test occursin("pinned-row super-mega-row", h2) && occursin("data-foo=\"bar\"", h2)   # test_pinned_row_attrs
    recs = [Dict("name" => "Alex", "age" => 42, "occupation" => "programmer"), Dict("name" => "Greg", "age" => 30, "occupation" => "programmer")]
    ages(t) = tb_tds(tb_render(t))[3:3:end]                                      # test_ordering: pinned rows stay put
    @test ages(mk(recs; order_by = "age")) == ["90", "10", "30", "42", "130"]
    @test ages(mk(recs; order_by = "-age")) == ["90", "10", "42", "30", "130"]
    # pinned rows on every page, and in a template's rows
    many = [Dict("name" => "n$i", "age" => i, "occupation" => "o") for i in 1:5]
    p2 = T2.Table(many, tb_req("page=2"); columns = cols, pinned_rows_top = top, per_page = 2)
    @test tb_tds(tb_render(p2))[1:6] == ["Ron", "—", "90", "Jon", "—", "10"] && tb_tds(tb_render(p2))[7] == "n3"
    @test tr("{% for row in t.paginated_rows %}{{ row.is_pinned|yesno:'P,R' }}{% endfor %}", Dict("t" => p2)) == "PPRR"
    # test_uniterable_pinned_data
    @test_throws ArgumentError tb_render(T2.Table([1, 2, 3], nothing; columns = [:col], pinned_rows_top = t -> 1))
end

@testset "django-tables2: test_paginators, test_config (#572)" begin
    objects_ = collect(1:999)
    p = Paginator(objects_, 10); lp = T2.LazyPaginator(objects_, 10)
    for n in (1, 10, 100)                                                                # test_compare_to_default_paginator
        @test page(p, n).object_list == page(lp, n).object_list
    end
    lz = T2.LazyPaginator(1:(10^6 - 1), 10)                                              # test_no_count_call
    @test lz.num_pages === nothing
    page(lz, 1); @test lz.num_pages == 2
    page(lz, 3); @test lz.num_pages == 4
    page(lz, 1.0); @test lz.num_pages == 2
    e = try page(lz, 1.5) catch e; e end; @test e isa PageNotAnInteger && e.msg == "That page number is not an integer"
    e = try page(lz, -1) catch e; e end; @test e isa EmptyPage && e.msg == "That page number is less than 1"
    page(lz, 10^5)
    e = try page(lz, 10^5 + 1) catch e; e end; @test e isa EmptyPage && e.msg == "That page contains no results"
    la = T2.LazyPaginator(objects_, 10; look_ahead = 3)                                  # test_lookahead
    @test la.look_ahead == 3 && page(la, 1).object_list == collect(1:10) && la.num_pages == 4
    @test page(la, 98).object_list == collect(971:980) && la.num_pages == 100
    @test page(T2.LazyPaginator(objects_, 10; look_ahead = 3), nothing).object_list == collect(1:10)   # test_number_is_none
    # in a table: no count; the pages it knows
    rows = [(n = i,) for i in 1:30]
    lt = T2.Table(rows, tb_req("page=2"); columns = [:n], per_page = 10, paginator_class = T2.LazyPaginator)
    @test [r.n for r in lt.page.object_list] == collect(11:20) && lt.page.has_next && lt.page.has_previous
    # test_config: per_page from the query string; page_field/order_by_field/per_page_field; paginate = false
    @test length(T2.Table(rows, tb_req("per_page=5"); columns = [:n]).page.object_list) == 5
    @test length(T2.Table(rows, tb_req("per_page=x"); columns = [:n], per_page = 7).page.object_list) == 7
    @test length(T2.Table(rows, tb_req("per_page=0"); columns = [:n], per_page = 7).page.object_list) == 7
    @test length(T2.Table(rows, tb_req("t1-per_page=4"); columns = [:n], prefix = "t1-").page.object_list) == 4
    f = T2.Table(rows, tb_req("p=2&size=5&o=-n"); columns = [:n], page_field = "p", per_page_field = "size", order_by_field = "o")
    @test [r.n for r in f.page.object_list] == collect(25:-1:21)
    h = tb_render(f)
    @test occursin("href=\"?p=2&amp;size=5&amp;o=n\"", h) && occursin("p=3", h) && !occursin("page=", h)   # (the page kept, as django-tables2's)
    np = T2.Table(rows, tb_req("page=2"); columns = [:n], paginate = false)
    @test length(np.page.object_list) == 30 && !occursin("pagination", tb_render(np))
end

@testset "django-tables2: columns, headers, footers (#572)" begin
    rows = [(name = "b", age = 2, score = 1234.5), (name = "a", age = 3, score = 2.0), (name = "c", age = 1, score = 7.25)]
    # test_extra_columns: added after the others, or in a column's place
    t = T2.Table(rows, tb_req(); columns = [:name, :age], extra_columns = [:score => T2.Column(label = "Points"), :age => T2.Column(label = "Years")])
    @test [c.first for c in t.columns] == [:name, :age, :score] && t.columns[2].second.label == "Years" && t.columns[3].second.label == "Points"
    # show_header, show_footer
    ft = T2.Table(rows, tb_req(); columns = [:name, :age => T2.Column(footer = "Total")])
    @test occursin("<tfoot>", tb_render(ft)) && occursin("<thead>", tb_render(ft))
    nf = T2.Table(rows, tb_req(); columns = [:name, :age => T2.Column(footer = "Total")], show_footer = false, show_header = false)
    @test !occursin("<tfoot>", tb_render(nf)) && !occursin("<thead>", tb_render(nf))
    # hide and show columns at run time (table.columns.hide/show)
    hidden = T2.hide_column!(T2.Table(rows, tb_req(); columns = [:name, :age]), :age)
    @test !occursin("Age", tb_render(hidden)) && length(tb_tds(tb_render(hidden))) == 3
    @test occursin("Age", tb_render(T2.show_column!(hidden, :age)))
    # initial_sort_descending: the first click sorts descending
    sd = T2.Table(rows, tb_req(); columns = [:name, :age => T2.Column(initial_sort_descending = true)])
    hs = tb_render(sd)
    @test occursin("href=\"?sort=-age\"", hs) && occursin("href=\"?sort=name\"", hs)
    @test occursin("href=\"?sort=age\"", tb_render(T2.Table(rows, tb_req("sort=-age"); columns = [:name, :age => T2.Column(initial_sort_descending = true)])))
    # localize
    override_settings(USE_THOUSAND_SEPARATOR = true, LANGUAGE_CODE = "en") do
        lc = T2.Table(rows, tb_req(); columns = [:score => T2.Column(localize = true)], order_by = "name")
        @test tb_tds(tb_render(lc))[2] == "1,234.5"
    end
    port_block() do                                                                       # test_ordering: order_<column>
        for (f, l, a) in (("Jan", "Pieter", 30), ("Bert", "Smit", 40), ("Ann", "Zee", 20))
            create(TbPerson; first_name = f, last_name = l, age = a)
        end
        byfull(qs, desc) = (order_by(qs, desc ? "-last_name" : "last_name"), true)
        mk(q) = T2.Table(TbPerson, tb_req(q); columns = [:first_name, :full => T2.Column(accessor = "last_name", order = byfull)])
        @test [p.first_name for p in mk("sort=full").page.object_list] == ["Jan", "Bert", "Ann"]
        @test [p.first_name for p in mk("sort=-full").page.object_list] == ["Ann", "Bert", "Jan"]
        # (modified = false: the default sort)
        keep(qs, desc) = (qs, false)
        k = T2.Table(TbPerson, tb_req("sort=-age"); columns = [:first_name, :age => T2.Column(order = keep)])
        @test [p.first_name for p in k.page.object_list] == ["Bert", "Jan", "Ann"]
        # JSONColumn from a JSON field (Column.from_field)
        update!(filter(TbPerson; first_name = "Jan"); data = Dict("species" => "Falcon"))
        jt = T2.Table(filter(objects(TbPerson); first_name = "Jan"), tb_req(); columns = nothing, exclude = [:id])
        @test jt.columns[end].second.kind === :json
        @test occursin("<pre>{\n  &quot;species&quot;: &quot;Falcon&quot;\n}</pre>", tb_render(jt))
    end
    # columns/test_jsoncolumn.py
    jc(v; kw...) = T2.cell_html(T2.Table([(j = v,)], nothing; columns = [:j => T2.JSONColumn(; kw...)]), (j = v,), :j, T2.JSONColumn(; kw...))
    @test jc("foo"; attrs = Dict("pre" => Dict("class" => "json"))) == "<pre class=\"json\">&quot;foo&quot;</pre>"   # test_jsoncolumn_attrs
    @test jc(Dict("species" => "Falcon")) == "<pre>{\n  &quot;species&quot;: &quot;Falcon&quot;\n}</pre>"          # test_jsoncolumn_dict
    @test jc("really?") == "<pre>&quot;really?&quot;</pre>" && jc(3.1415) == "<pre>3.1415</pre>"
    # columns/test_filecolumn.py
    st = Juango.InMemoryStorage(base_url = "/baseurl/")
    Juango.save_file(st, "child/foo.html", "x")
    fc(v; kw...) = (c = T2.FileColumn(; attrs = Dict("a" => Dict("class" => "a"), "span" => Dict("class" => "span")), kw...);
                    T2.cell_html(T2.Table([(f = v,)], nothing; columns = [:f => c]), (f = v,), :f, c))
    h = fc(Juango.FieldFile("child/foo.html", st))                                       # test_filecolumn_supports_fieldfile
    @test h == "<a class=\"a\" href=\"/baseurl/child/foo.html\"><span class=\"span exists\" title=\"child/foo.html\">foo.html</span></a>"
    @test occursin("class=\"span missing\"", fc(Juango.FieldFile("does_not_exist.html", st)))  # test_filecolumn_supports_fieldfile (missing)
    @test fc(Juango.FieldFile("child/foo.html", st); text = "Download") |> x -> occursin(">Download</span>", x)    # test_filecolumn_text_custom_value
    @test fc(Juango.FieldFile("child/foo.html", st); verify_exists = false) |> x -> occursin("<span class=\"span\" title=", x)
end

@testset "django-tables2: themes and the template API (#572)" begin
    rows = [(n = i, name = "r$i") for i in 1:5]
    for (theme, wrap, tcls, pag) in [("django_tables2/bootstrap5.html", "table-container", "table", "pagination justify-content-center"),
                                     (:bootstrap4, "table-container", "table", "pagination justify-content-center"),
                                     (:bootstrap, "table-container", "table", "<ul class=\"pagination\">"),
                                     (:bootstrap5_responsive, "table-container table-responsive", "table", "page-link"),
                                     (:semantic, "ui container table-container", "ui celled table", "ui right floated pagination menu")]
        t = T2.Table(rows, tb_req(); columns = [:n, :name], per_page = 2, attrs = Dict("id" => "t"), theme)
        h = tb_render(t)
        @test startswith(h, "<div class=\"$wrap\"><table class=\"$tcls\" id=\"t\">") && occursin(pag, h) && endswith(h, "</div>")
    end
    override_settings(DJANGO_TABLES2_TEMPLATE = "django_tables2/semantic.html") do        # the setting picks the default
        @test occursin("ui celled table", tb_render(T2.Table(rows, tb_req(); columns = [:n])))
    end
    @test_throws ArgumentError T2.Table(rows, nothing; columns = [:n], theme = :nope)
    # a template of one's own, with the template API (columns, paginated_rows, items, prefixed fields)
    write(joinpath(TPL, "tb_own.html"), "{% for c in table.columns %}<{{ c.header }}{% if c.orderable %}:{{ c.order_by_alias.next }}{% endif %}>{% endfor %}" *
                                        "{% for row in table.paginated_rows %}[{% for column, cell in row.items %}{{ column.name }}={{ cell }};{% endfor %}]{% endfor %}" *
                                        "{{ table.prefixed_page_field }}")
    own = T2.Table(rows, tb_req("x-sort=n"); columns = [:n, :name], per_page = 2, template_name = "tb_own.html", prefix = "x-")
    @test tb_render(own) == "<N:-n><Name:name>[n=1;name=r1;][n=2;name=r2;]x-page"
    # {% export_url %}
    req = tb_req("q=1&page=2")
    @test Juango.render(Template("{% export_url 'csv' %}"), Dict{String,Any}(); request = req) == "?q=1&amp;page=2&amp;_export=csv"
    @test Juango.render(Template("{% export_url 'xlsx' 'fmt' %}"), Dict{String,Any}(); request = req) == "?q=1&amp;page=2&amp;fmt=xlsx"
end

@model struct TbKinds                                     # (a field of each kind with a column of its own)
    active = BooleanField(default = true)
    born = DateField(null = true)
    seen = DateTimeField(null = true)
    email = EmailField(default = "")
    site = URLField(default = "")
    name = CharField(max_length = 20, default = "")
    Meta(table = "tb_kinds")
end
redirect_stdout(devnull) do
    Juango.sync_models!([TbKinds]); push!(PORT_MODELS, TbKinds)
end

# django-tables2's templates and their blocks, its template tags (test_templates.py, test_templatetags.py) and
# Column.from_field's column types (#590)
@testset "django-tables2: templates, blocks, template tags, column types (#590)" begin
    countries = [Dict("name" => "Germany", "capital" => "Berlin", "population" => 83, "cc" => 49),
                 Dict("name" => "France", "population" => 64, "cc" => 33),
                 Dict("name" => "Netherlands", "capital" => "Amsterdam", "cc" => "31"),
                 Dict("name" => "Austria", "cc" => 43, "population" => 8)]
    ccols = [:name, :capital => T2.Column(orderable = false), :population => T2.Column(label = "Population Size"),
             :calling_code => T2.Column(accessor = "cc", label = "Phone Ext.")]
    country(; kw...) = T2.Table(countries, tb_req(); columns = ccols, kw...)
    h = tb_render(country())                                                              # TemplateTest.test_as_html
    @test count("<thead><tr>", h) == 1 && count(r"<th[ >]", h) == 4 && length(tb_tds(h)) == 16
    @test occursin("<table >", T2.render_table(country()).s)                              # (no attrs by default, as django-tables2's)
    @test occursin("<table class=\"x\" id=\"t\">", T2.render_table(country(; attrs = Dict("class" => "x", "id" => "t"))).s)
    e = tb_render(T2.Table(Dict{String,Any}[], tb_req(); columns = ccols, empty_text = "this table is empty"))
    @test occursin("<tbody><tr><td colspan=\"4\">this table is empty</td></tr></tbody>", e)
    @test !occursin("<td", tb_render(T2.Table(Dict{String,Any}[], tb_req(); columns = ccols, empty_text = "")))
    @test !occursin("<thead", tb_render(country(; show_header = false)))
    # BootstrapTemplateTest: a prefix, two a page
    b = tb_render(country(; theme = "django_tables2/bootstrap.html", prefix = "bootstrap-", per_page = 2))
    @test occursin("<table class=\"table\">", b) && length(tb_tds(b)) == 8
    @test occursin("<li class=\"active\"><a href=\"?bootstrap-page=1\">1</a></li><li><a href=\"?bootstrap-page=2\">2</a></li>", b)
    @test occursin("<li class=\"next\"><a href=\"?bootstrap-page=2\">next<span aria-hidden=\"true\">&raquo;</span></a></li>", b)
    @test occursin("<div class=\"table-container table-responsive\">", tb_render(country(; theme = :bootstrap_responsive, per_page = 2)))
    # SemanticTemplateTest: the pagination in the footer
    sm = tb_render(country(; theme = :semantic, prefix = "semantic-", per_page = 2))
    @test occursin("<tfoot><tr><th colspan=\"4\"><div class=\"ui right floated pagination menu\"><a href=\"?semantic-page=1\" class=\"item active\">1</a>", sm)
    # the header's classes (orderable, asc/desc) and scope (bootstrap 5's)
    s5 = tb_render(T2.Table(countries, tb_req("sort=-name"); columns = ccols, theme = :bootstrap5))
    @test occursin("<th class=\"desc orderable\" scope=\"col\"><a href=\"?sort=name\">Name</a></th>", s5)
    @test occursin("<th scope=\"col\">Capital</th>", s5)
    # a template of one's own extending a theme and overriding its blocks
    write(joinpath(TPL, "tb_blocks.html"), "{% extends \"django_tables2/bootstrap5.html\" %}" *
          "{% block table.thead %}<thead><tr><th>own</th></tr></thead>{% endblock table.thead %}" *
          "{% block table.tbody.row %}<tr class=\"mine\">{% for column, cell in row.items %}<td>{{ cell }}!</td>{% endfor %}</tr>{% endblock table.tbody.row %}" *
          "{% block pagination %}<p>no pages</p>{% endblock pagination %}")
    ob = tb_render(country(; template_name = "tb_blocks.html", per_page = 2))
    @test occursin("<thead><tr><th>own</th></tr></thead>", ob) && occursin("<tr class=\"mine\"><td>Germany!</td>", ob)
    @test occursin("<p>no pages</p>", ob) && !occursin("pagination", ob) && startswith(ob, "<div class=\"table-container\"><table class=\"table\">")   # (bootstrap 5's class)
    override_settings(DJANGO_TABLES2_TEMPLATE = "tb_blocks.html") do                     # test_template_override_in_settings
        t = T2.Table(countries, nothing; columns = ccols)
        @test tr("{{ t.template_name }}", Dict("t" => t)) == "tb_blocks.html" && occursin("<th>own</th>", tb_render(t))
    end
    # {% render_table table "template" %}, a list of templates, and a queryset (test_should_support_template_argument ...)
    req = tb_req()
    rt(code, ctx) = tb_norm(Juango.render(Template(code), Dict{String,Any}(ctx); request = req))
    @test occursin("ui celled table", rt("{% load django_tables2 %}{% render_table t \"django_tables2/semantic.html\" %}", ("t" => country(),)))
    @test occursin("ui celled table", rt("{% load django_tables2 %}{% render_table t names %}", ("t" => country(), "names" => ["tb_nope.html", "django_tables2/semantic.html"])))
    @test_throws Exception rt("{% load django_tables2 %}{% render_table t %}", ("t" => Dict(),))           # test_invalid_type
    port_block() do                                                                       # test_render_table_supports_queryset
        create(TbPerson; first_name = "Queryset", age = 7)
        q = rt("{% load django_tables2 %}{% render_table people %}", ("people" => objects(TbPerson),))
        @test occursin(">Queryset<", q) && occursin(">First name</a>", q)
    end
    # {% querystring_replace %} (QuerystringReplaceTagTest)
    qreq = tb_req("a=b&name=dog&c=5")
    qs(code, ctx = ()) = Juango.render(Template("{% load django_tables2 %}" * code), Dict{String,Any}(ctx); request = qreq)
    @test qs("{% querystring_replace \"name\"=\"Brad\" foo.bar=value %}", ("foo" => Dict("bar" => "age"), "value" => 21)) == "?a=b&amp;name=Brad&amp;c=5&amp;age=21"
    @test qs("{% querystring_replace \"name\"=\"Brad\" without a_var %}", ("a_var" => "a",)) == "?name=Brad&amp;c=5"
    @test qs("{% querystring_replace without \"a\" \"name\" %}") == "?c=5"
    @test qs("<b>{% querystring_replace as=varname \"name\"=\"Brad\" without \"a\" %}</b>{{ varname }}") == "<b></b>?name=Brad&amp;c=5"
    @test_throws Juango.TemplateSyntaxError Template("{% load django_tables2 %}{% querystring_replace foo= %}")
    # {% render_attrs %} (test_render_attributes_test)
    @test qs("{% render_attrs attrs class=\"table\" %}") == "class=\"table\""
    @test qs("{% render_attrs attrs class=\"table\" %}", ("attrs" => Dict("class" => "table table-striped"),)) == "class=\"table table-striped\""
    # table_page_range (TablePageRangeTest)
    p = Paginator(1:999, 10)
    @test T2.table_page_range(page(p, 1), p) == [1, 2, 3, 4, 5, 6, 7, 8, "...", 100]
    @test T2.table_page_range(page(p, 10), p) == [1, "...", 7, 8, 9, 10, 11, 12, "...", 100]
    @test T2.table_page_range(page(p, 100), p) == [1, "...", 93, 94, 95, 96, 97, 98, 99, 100]
    p11 = Paginator(1:109, 10)
    @test T2.table_page_range(page(p11, 6), p11) == [1, 2, 3, 4, 5, 6, 7, 8, "...", 11]
    @test T2.table_page_range(page(p11, 7), p11) == [1, "...", 4, 5, 6, 7, 8, 9, 10, 11]
    lp = T2.LazyPaginator(1:999, 10)
    @test T2.table_page_range(page(lp, 1), lp) == [1, 2]
    lp = T2.LazyPaginator(1:999, 10)
    @test T2.table_page_range(page(lp, 10), lp) == [1, "...", 4, 5, 6, 7, 8, 9, 10, 11, "..."]
    lp = T2.LazyPaginator(1:999, 10)
    @test T2.table_page_range(page(lp, 100), lp) == [1, "...", 93, 94, 95, 96, 97, 98, 99, 100]
    # Column.from_field: booleans, dates, email addresses and URLs get their columns, named alone or from the model
    t = T2.Table(TbKinds, nothing)
    kinds = Dict(n => c.kind for (n, c) in t.columns)
    @test kinds[:active] === :boolean && kinds[:born] === :date && kinds[:seen] === :date && kinds[:email] === :email &&
          kinds[:site] === :url && kinds[:name] === :plain
    @test T2.Table(TbKinds, nothing; columns = [:active, :email]).columns[2].second.kind === :email
    port_block() do
        create(TbKinds; active = false, born = Date(2020, 1, 2), email = "a@b.c", site = "https://x.org/", name = "k")
        h = tb_render(T2.Table(TbKinds, nothing; columns = [:active, :born, :email, :site]))
        @test tb_tds(h) == ["✘", "Jan. 2, 2020", "<a href=\"mailto:a@b.c\">a@b.c</a>", "<a href=\"https://x.org/\">https://x.org/</a>"]
    end
end

@testset "django-tables2: test_views (#572)" begin
    write(joinpath(TPL, "tb_people.html"), "{% render_table table %}")
    write(joinpath(TPL, "tb_multi.html"), "{% for t in tables %}{% render_table t %}{% endfor %}")
    port_block() do
        for i in 1:12
            create(TbPerson; first_name = "p$(lpad(i, 2, '0'))", age = i)
        end
        rf = RequestFactory()
        bodyof(r) = String(copy(r.body))
        trs(h) = count("<tr>", h) + count("<tr ", h) - 1                                     # (the header row)
        cols = (columns = [:first_name, :age],)
        v = T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols)
        h = bodyof(v(get(rf, "/")))                                                           # test_should_support_default_pagination
        @test trs(h) == 12 && occursin("p01", h)
        h = bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols, table_pagination = (per_page = 5,))(get(rf, "/")))
        @test trs(h) == 5                                                                     # test_should_support_pagination_options
        @test trs(bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols, paginate_by = 4)(get(rf, "/")))) == 4   # test_paginate_by_on_view_class
        h = bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = (columns = [:first_name], per_page = 3), table_pagination = false)(get(rf, "/")))
        @test trs(h) == 12                                                                    # test_should_support_disabling_pagination_options
        h = bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols, table_data = [(first_name = "x", age = 1)])(get(rf, "/")))
        @test trs(h) == 1 && occursin(">x<", h)                                               # test_should_support_explicit_table_data
        h = bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols, queryset = filter(objects(TbPerson); age__lt = 3))(get(rf, "/")))
        @test trs(h) == 2                                                                     # test_data_from_get_queryset
        tc(data, req) = T2.Table(data, req; columns = [:age], per_page = 2)
        h = bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_class = tc)(get(rf, "/")))
        @test trs(h) == 2 && !occursin("p01", h)                                              # table_class
        h = bodyof(T2.SingleTableView(TbPerson; template = "tb_people.html", table_class = tc, table_pagination = (per_page = 3, paginator_class = T2.LazyPaginator))(get(rf, "/?page=2")))
        @test trs(h) == 3                                                                     # test_with_custom_paginator
        # ExportMixin
        ev = T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols, export_formats = [:csv], export_name = "people")
        r = ev(get(rf, "/?_export=csv"))
        @test occursin("text/csv", getheader(r, "Content-Type")) && occursin("people.csv", getheader(r, "Content-Disposition"))
        @test split(bodyof(r), '\n')[1:2] == ["First name,Age", "p01,1"]
        @test occursin("<table", bodyof(ev(get(rf, "/?_export=xlsx"))))                       # (not one of its formats)
        r2 = T2.SingleTableView(TbPerson; template = "tb_people.html", table_options = cols, export_formats = [:csv], export_trigger_param = "fmt")(get(rf, "/?fmt=csv"))
        @test occursin("text/csv", getheader(r2, "Content-Type"))
        # MultiTableView: prefixes table_0-, table_1-
        mv = T2.MultiTableView(; template = "tb_multi.html",
                               tables = [req -> T2.Table(filter(objects(TbPerson); age__lt = 4), req; columns = [:first_name], per_page = 2),
                                         T2.Table(filter(objects(TbPerson); age__gt = 10), nothing; columns = [:first_name], per_page = 1)])
        h = bodyof(mv(get(rf, "/?table_0-page=2&table_1-sort=-first_name")))
        @test occursin("p03", h) && !occursin("p01", h) && occursin("p12", h) && !occursin("p11", h)     # test_table_prefix
        @test occursin("table_0-sort=first_name", h) && occursin("table_1-page=2", h)
        md = T2.MultiTableView(; template = "tb_multi.html", tables = [(d, r) -> T2.Table(d, r; columns = [:n]), (d, r) -> T2.Table(d, r; columns = [:n])],
                               tables_data = [[(n = 1,)], [(n = 2,), (n = 3,)]])
        @test count(r"<td[ >]", bodyof(md(get(rf, "/")))) == 3                                    # test_get_tables_data
        bad = T2.MultiTableView(; template = "tb_multi.html", tables = [(d, r) -> T2.Table(d, r; columns = [:n])], tables_data = [[1], [2]])
        @test_throws ArgumentError bad(get(rf, "/"))                                          # test_length_mismatch
    end
end
