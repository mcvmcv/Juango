# Precompile workload --------------------------------------------------------------------------------
# Runs a small project while Juango precompiles, so the code for templates, the ORM, forms, request
# handling, the admin and the server's response writing is compiled once and kept in the package
# image instead of being compiled again in every process that loads Juango.

"""
    precompile_workload()

Exercise the main code paths on an in-memory SQLite database, then put every piece of global
state back as it was. Runs at precompile time; harmless (if slow) to call by hand.
"""
function precompile_workload()
    tdir = mktempdir()
    write(joinpath(tdir, "base.html"),
          "<html><title>{% block title %}Site{% endblock %}</title>{% block content %}{% endblock %}</html>")
    write(joinpath(tdir, "page.html"), """
        {% extends "base.html" %}{% load i18n static %}
        {% block title %}{{ title|title }}{% endblock %}
        {% block content %}{% csrf_token %}{% url "home" %} {% static "x.css" %} {% trans "Hello" %}
        {% for u in users %}<p class="{% cycle 'a' 'b' %}">{{ forloop.counter }} {{ u.username|upper }}
          {{ u.date_joined|date:"Y-m-d" }}{% if u.is_staff %} staff{% else %} user{% endif %}</p>
        {% empty %}none{% endfor %}
        {% with n=users|length %}{{ n|add:1 }} {{ n|pluralize }}{% endwith %}
        {{ tags|join:", " }} {{ html }} {{ html|safe }} {{ title|default:"x"|truncatechars:5|lower }} {{ 3.14159|floatformat:2 }}
        {% include "part.html" %}{% endblock %}""")
    write(joinpath(tdir, "part.html"), "{{ title|slugify }}")
    # a paginated list of model instances with a foreign key, as most list pages are
    write(joinpath(tdir, "list.html"), """
        {% extends "base.html" %}{% block content %}<ul>{% for p in page_obj %}
        <li><a href="{% url 'perm' p.id %}">{{ p.name|truncatewords:3 }}</a> {{ p.content_type.app_label }} {{ p.codename|default:"-" }}</li>
        {% endfor %}</ul>{% if page_obj.has_next %}<a href="?page={{ page_obj.next_page_number }}">next</a>{% endif %}
        {{ page_obj.number }} / {{ page_obj.paginator.num_pages }}{% endblock %}""")
    write(joinpath(tdir, "form.html"), """
        {% extends "base.html" %}{% block content %}<form method="post">{% csrf_token %}{{ form }}{{ form.as_div }}
        {% for f in form %}{{ f.label_tag }}{{ f }}{{ f.errors }}{% endfor %}</form>{% endblock %}""")
    home(req) = render(req, "page.html", Dict{String,Any}("title" => "hello world", "html" => "<b>", "tags" => ["a", "b<"],
                                                          "users" => collect(objects(User))))
    json_view(req) = JsonResponse(Dict("ok" => true, "n" => count(objects(User)), "ints" => collect(1:3), "names" => ["a", "b"],
                                       "mixed" => Any[1, "x", nothing, 1.5, false], "nested" => Dict("k" => "v"),
                                       "rows" => [Dict("name" => "a", "score" => 1)], "any" => Dict{String,Any}("t" => now())))
    stream(req) = StreamingHttpResponse(("row $i\n" for i in 1:3))
    function perms(req)
        qs = order_by(select_related(objects(Permission), :content_type), "id")
        render(req, "list.html", Dict("page_obj" => page(Paginator(qs, 5), get(req.GET, "page", "1"))))
    end
    perm(req; id) = JsonResponse(Dict("name" => Juango.get(objects(Permission); id = id).name))
    function signup(req)
        form = UserCreationForm(req.method == "POST" ? req.POST : nothing)
        req.method == "POST" && is_valid(form) && (save!(form); return redirect("/"))
        render(req, "form.html", Dict("form" => form); status = req.method == "POST" ? 422 : 200)
    end
    # a second admin site, so registering models doesn't touch the default one
    site = Admin.AdminSite("precompile")
    Admin.register!(Permission; site = site, list_display = [:name, :content_type, :codename],
                    list_filter = [:content_type], search_fields = [:name, :codename])
    Admin.register!(User; site = site, list_display = [:username, :email, :is_staff], list_filter = [:is_staff, :is_active],
                    search_fields = [:username, :email])
    urls = [path("", home; name = "home"), path("api/<int:id>/", (req; id) -> json_view(req); name = "api"),
            path("stream/", stream), path("admin/", Admin.urls()), path("perms/", perms),
            path("perms/<int:id>/", perm; name = "perm"), path("signup/", signup), path("site/", Admin.urls(site))]
    old_stdout = stdout
    try
        configure!(DATABASE = ":memory:", ROOT_URLCONF = urls, TEMPLATE_DIRS = [tdir], DEBUG = false, TEMPLATE_COMPILE = :eager,
                   PASSWORD_ITERATIONS = 1, ALLOWED_HOSTS = ["testserver", "127.0.0.1"], SECRET_KEY = "precompile")
        Admin.register_builtin!()                 # done by __init__ at load time
        migrate(verbose = false)
        root = create_superuser("root"; password = "precompile-pw")
        create_user("ann"; password = "precompile-pw", email = "ann@example.com")

        # ORM
        auto_pk_kind(:BigAutoField)
        qs = order_by(filter(objects(User); username__startswith = "a", is_active = true), "-id")
        collect(qs); count(qs); exists(qs); first(collect(values_list(objects(User), :username)))
        collect(annotate(objects(Group), n = Count("user")))
        get_or_create(Group; name = "editors")
        u = Juango.get(objects(User); username = "ann")
        u.first_name = "Ann"; save!(u)
        atomic(() -> update!(filter(objects(User); username = "ann"); last_name = "Lee"))
        g = Juango.get(objects(Group); name = "editors")
        add!(g.permissions, first(objects(Permission)))
        collect(prefetch_related(objects(Group), :permissions)); collect(prefetch_related(objects(User), :groups))
        for p in select_related(filter(objects(Permission); content_type__app_label = "auth"), :content_type)[1:3]
            p.content_type.model; p.name
        end
        exists(exclude(objects(User); is_staff = true)); last(objects(User)); count(u.groups)
        collect(values(objects(User), :username, :email)); Dict(get_or_create(Group; name = "x")[1] => 1)

        # templates directly
        render(Template("{{ a }}{% for x in xs %}{{ x|add:2 }},{% endfor %}{{ d.k|default:'-' }}"),
               Dict{String,Any}("a" => "<i>", "xs" => [1, 2], "d" => Dict("k" => nothing)))

        # requests through the middleware, as a browser would: templates interpreted (as on their
        # first renders, while they're compiled in the background), then compiled
        c = Client()
        COMPILE_TEMPLATES[] = :interpret
        get(c, "/"); get(c, "/perms/"); get(c, "/signup/")
        post(c, "/signup/", Dict("username" => "carl", "password1" => "x", "password2" => "y"))
        COMPILE_TEMPLATES[] = :eager
        get(c, "/"); get(c, "/api/1/"); text(get(c, "/stream/")); get(c, "/missing/")
        get(c, "/admin/login/")
        post(c, "/admin/login/?next=/admin/", Dict("username" => "root", "password" => "precompile-pw"))
        get(c, "/admin/"); get(c, "/admin/auth/user/"); get(c, "/admin/auth/user/?q=ann"); get(c, "/admin/auth/")
        get(c, "/admin/auth/user/$(root.id)/change/"); get(c, "/admin/auth/group/add/")
        post(c, "/admin/auth/group/add/", Dict("name" => "writers"))
        get(c, "/perms/"); get(c, "/perms/?page=2"); get(c, "/perms/1/")
        get(c, "/signup/"); post(c, "/signup/", Dict("username" => "bob", "password1" => "x", "password2" => "y"))
        post(c, "/signup/", Dict("username" => "bob", "password1" => "precompile-pw-9", "password2" => "precompile-pw-9"))
        get(c, "/site/"); get(c, "/site/permission/"); get(c, "/site/permission/?content_type__id__exact=1&q=add&o=1")
        get(c, "/site/permission/1/change/"); get(c, "/site/user/?is_staff__exact=1&q=a")
        post(c, "/site/user/$(root.id)/change/", Dict("username" => "root", "email" => "r@example.com", "is_staff" => "on",
                                                      "is_active" => "on", "is_superuser" => "on"))

        # the server's side of a response
        hreq = HTTP.Request("GET", "/api/1/", ["Host" => "testserver", "Cookie" => "a=1"], UInt8[])
        to_http(consume_stream!(handle_request(from_http(hreq))))       # http_handler without the log line

        # what runserver does before its first response (#407): the system checks and the migrations
        # lint, then the server itself, a request each way over a socket (its connection loop is
        # specialized on Juango's handler, so only Juango's image can keep it)
        run_checks()
        Migrations.unapplied_migrations_message()
        srv = runserver("127.0.0.1", 0; block = false, quiet = true, reload = false)
        try
            base = "http://127.0.0.1:$(HTTP.port(srv))"
            redirect_stdio(stderr = devnull) do                  # (the access log's lines)
                HTTP.get(base * "/api/1/"; status_exception = false, retry = false)
                HTTP.post(base * "/signup/", ["Content-Type" => "application/x-www-form-urlencoded"], "username=x";
                          status_exception = false, retry = false)
            end
        finally
            close(srv)
        end
        # the file formats packages read and write (XLSX.jl, YAML.jl, EzXML.jl, ZipArchives.jl: #601), compiled
        # here rather than on a project's first export or import
        read_xlsx(xlsx_bytes(Any[Any["a", "b", "c"], Any[1, 2.5, Date(2020, 1, 2)], Any[true, nothing, "x"]]))
        parse_yaml("- model: a.b\n  pk: 1\n  fields:\n    name: x\n    when: 2020-01-02 03:04:05\n    tags: [1, 2]\n")
        yaml_dump([Dict{String,Any}("model" => "a.b", "pk" => 1, "fields" => Dict{String,Any}("name" => "x", "tags" => Any[1, 2]))])
        parse_xml("<django-objects version=\"1.0\"><object model=\"a.b\" pk=\"1\"><field name=\"x\">y</field></object></django-objects>")
        unzip_entries(zip_bytes(["a.txt" => UInt8[0x61]]; deflate = true))
    catch e
        @warn "Juango precompile workload failed (please report this)" exception = (e, catch_backtrace())
    finally
        close_connection!()
        for a in values(APP_DEFS)
            a.is_ready = false
        end
        reset_settings!()
        lock(() -> empty!(CT_CACHE), CT_LOCK)
        lock(() -> empty!(CACHE_INSTANCES), CACHE_INSTANCES_LOCK)
        lock(() -> empty!(REVERSE_CACHE), REVERSE_LOCK)
        lock(() -> empty!(COMPILED_NODES), COMPILED_LOCK)  # compiled templates (the generators stay precompiled)
        rm(tdir; recursive = true, force = true)
    end
    nothing
end

# the background compiler (the workload compiles templates eagerly)
precompile(put!, (Channel{Tuple{Vector{Node},UInt}}, Tuple{Vector{Node},UInt}))
precompile(compile_worker, (Channel{Tuple{Vector{Node},UInt}},))
precompile(compile_queue, ())

# the PostgreSQL driver (no server to run it against here)
for f in (pg_bool, pg_int, pg_float, pg_numeric, pg_bytea, pg_bpchar, pg_date, pg_timestamp, pg_timestamptz,
          pg_int_array, pg_float_array, pg_numeric_array, pg_string)
    precompile(read_pg_column!, (Vector{Dict{Symbol,Any}}, Symbol, Ptr{Cvoid}, Int, typeof(f)))
end
precompile(pg_connect, (String,)); precompile(pg_exec, (PGConn, String, Vector{Any})); precompile(pg_connect, (String, Vector{Pair{String,String}}))
precompile(pg_read_result, (Ptr{Cvoid},)); precompile(pg_usable, (PGConn,)); precompile(pg_close, (PGConn,))
precompile(open_connection, (PostgresBackend,)); precompile(driver_rows, (PostgresBackend, PGConn, String, Vector{Any}))
precompile(driver_rowcount, (PostgresBackend, PGConn, String, Vector{Any}))
precompile(driver_insert_id, (PostgresBackend, PGConn, String, Vector{Any}))

@setup_workload begin
    @compile_workload begin
        OWN_PRECOMPILE[] = true          # (Juango's own: its modules may be evaluated into; false again in the image)
        try
            precompile_workload()
        finally
            OWN_PRECOMPILE[] = false
        end
    end
end
