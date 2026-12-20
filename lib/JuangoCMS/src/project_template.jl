# A CMS project's skeleton (Wagtail's `wagtail start` and its project template): Juango's startproject with the CMS's
# apps, URLs, a page type, its templates and a search page.

const CMS_PROJECT_FILES = Dict(
    "settings.jl" => raw"""
    # Settings, with what changes between deployments read from the environment or a .env file
    # (kept out of version control): DEBUG=false, SECRET_KEY=..., DATABASE_URL=postgresql://...
    using Juango.Environ
    read_env(joinpath(BASE_DIR, ".env"))

    debug = env("DEBUG", Bool; default = true)
    configure!(
        DEBUG = debug,
        SECRET_KEY = debug ? env("SECRET_KEY"; default = "juango-insecure-$(SECRET_SUFFIX)") : env("SECRET_KEY"),
        ALLOWED_HOSTS = env("ALLOWED_HOSTS", Vector{String}; default = ["localhost", "127.0.0.1"]),
        DATABASE = env_db(; default = "sqlite:///" * joinpath(BASE_DIR, "db.sqlite3")),
        INSTALLED_APPS = ["juango.admin", "juango.auth", "juango.contenttypes", "juango.sessions", "juango.messages",
                          "taggit", "cms", "cmssearch", "cmsredirects", "cmsembeds", "cmsforms"],
        MIDDLEWARE = [Juango.default_settings()[:MIDDLEWARE]..., RedirectMiddleware],
        MIGRATIONS_DIR = joinpath(BASE_DIR, "migrations"),
        ROOT_URLCONF = urlpatterns,
        TEMPLATE_DIRS = [joinpath(BASE_DIR, "templates")],
        STATIC_DIRS = [joinpath(BASE_DIR, "static")],
        MEDIA_ROOT = joinpath(BASE_DIR, "media"),
        MEDIA_URL = "/media/",
        USE_TZ = true,
        TIME_ZONE = "UTC",
        WAGTAIL_SITE_NAME = "PROJECT_NAME",
        WAGTAILADMIN_BASE_URL = env("WAGTAILADMIN_BASE_URL"; default = "http://localhost:8000"),
        WAGTAILDOCS_EXTENSIONS = ["csv", "docx", "key", "odt", "pdf", "pptx", "rtf", "txt", "xlsx", "zip"],
    )
    """,
    "project.jl" => raw"""
    # Loads the whole project (settings, models, views, urls).
    using Juango, JuangoCMS
    using Dates

    const BASE_DIR = @__DIR__
    const SECRET_SUFFIX = "SECRET_VALUE"

    Juango.project_include(joinpath(BASE_DIR, "models.jl"))
    Juango.project_include(joinpath(BASE_DIR, "admin.jl"))
    Juango.project_include(joinpath(BASE_DIR, "views.jl"))
    Juango.project_include(joinpath(BASE_DIR, "urls.jl"))
    Juango.project_include(joinpath(BASE_DIR, "settings.jl"))
    Juango.on_reload!(() -> Base.include(@__MODULE__, joinpath(BASE_DIR, "settings.jl")))
    """,
    "models.jl" => raw"""
    # Your page types: each is a model under Page. After changing them:
    #     julia --project manage.jl makemigrations
    #     julia --project manage.jl migrate

    @model struct HomePage <: Page
        body = RichTextField(blank = true)
        Meta(template = "home/home_page.html")
    end
    JuangoCMS.content_panels(::Type{HomePage}) = [TitleFieldPanel(:title), FieldPanel(:body)]
    """,
    "admin.jl" => raw"""
    # The CMS's editor is at /admin/ (cms_admin_urls); Juango's own model admin at /django-admin/.
    """,
    "views.jl" => raw"""
    # The search page (Wagtail's project template's search view): the live pages matching ?query=, 10 a page.
    function search_view(req)
        q = get(req.GET, "query", "")
        results = isempty(q) ? Any[] : collect(search(live(objects(Page)), q))
        paginator = Paginator(results, 10)
        render(req, "search/search.html", Dict("search_query" => q, "search_results" => get_page(paginator, get(req.GET, "page", "1"))))
    end
    """,
    "urls.jl" => raw"""
    const urlpatterns = [
        path("django-admin/", admin_urls()),
        path("admin/", cms_admin_urls()),
        path("documents/", document_serve_urls(; prefix = "")),
        image_serve_urls()...,
        path("search/", search_view; name = "search"),
        cms_urls()...,                      # last: it serves every other path as a page
    ]
    """,
    "templates/base.html" => raw"""
    {% load static cms_tags %}<!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <title>{% block title %}{% if page.seo_title %}{{ page.seo_title }}{% else %}{{ page.title }}{% endif %}{% endblock %}{% block title_suffix %} - PROJECT_NAME{% endblock %}</title>
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <link rel="stylesheet" href="{% static 'style.css' %}">
    </head>
    <body class="{% block body_class %}{% endblock %}">
      {% block content %}{% endblock %}
    </body>
    </html>
    """,
    "templates/home/home_page.html" => raw"""
    {% extends "base.html" %}
    {% load cms_tags %}
    {% block body_class %}template-homepage{% endblock %}
    {% block content %}
      <h1>{{ page.title }}</h1>
      {{ page.body|richtext }}
      <p>Welcome to your new JuangoCMS site! Edit it at <a href="/admin/">/admin/</a> (create a user with
        <code>julia --project manage.jl createsuperuser</code>).</p>
    {% endblock %}
    """,
    "templates/search/search.html" => raw"""
    {% extends "base.html" %}
    {% load cms_tags %}
    {% block body_class %}template-searchresults{% endblock %}
    {% block title %}Search{% endblock %}
    {% block content %}
      <h1>Search</h1>
      <form action="{% url 'search' %}" method="get">
        <input type="text" name="query"{% if search_query %} value="{{ search_query }}"{% endif %}>
        <input type="submit" value="Search">
      </form>
      {% if search_results %}
        <ul>{% for result in search_results %}<li><h4><a href="{% pageurl result %}">{{ result.title }}</a></h4></li>{% endfor %}</ul>
        {% if search_results.has_previous %}<a href="{% url 'search' %}?query={{ search_query|urlencode }}&amp;page={{ search_results.previous_page_number }}">Previous</a>{% endif %}
        {% if search_results.has_next %}<a href="{% url 'search' %}?query={{ search_query|urlencode }}&amp;page={{ search_results.next_page_number }}">Next</a>{% endif %}
      {% elif search_query %}
        No results found
      {% endif %}
    {% endblock %}
    """,
    "templates/404.html" => raw"""
    {% extends "base.html" %}
    {% block title %}Page not found{% endblock %}
    {% block content %}<h1>Page not found</h1><h2>Sorry, this page could not be found.</h2>{% endblock %}
    """,
    "templates/500.html" => raw"""
    <!DOCTYPE html>
    <html lang="en"><head><meta charset="utf-8"><title>Internal server error</title></head>
    <body><h1>Internal server error</h1><h2>Sorry, there seems to be an error. Please try again soon.</h2></body></html>
    """,
)

"""
    start_cms_project(name; dir = pwd(), target = nothing, develop = nothing) -> path

Create a CMS project (Wagtail's `wagtail start`): Juango's `startproject` skeleton with the CMS's apps (pages,
search, redirects, embeds, forms), its URLs (the editor at `/admin/`, the image and document views, a search page and
the pages), a `HomePage` page type with its template, a search view and template, and 404 and 500 pages. `develop`
is as `startproject`'s: by default the new environment develops this Juango and JuangoCMS.
"""
function start_cms_project(name::AbstractString; dir = pwd(), target = nothing, develop = nothing)
    root = redirect_stdout(devnull) do
        Juango.startproject(name; dir, target, develop = false)
    end
    secret = Juango.random_string(40)
    rm(joinpath(root, "templates", "home.html"); force = true)       # (the skeleton's: the home page is a page now)
    for (rel, content) in CMS_PROJECT_FILES
        p = joinpath(root, rel)
        mkpath(dirname(p))
        write(p, replace(content, "PROJECT_NAME" => name, "SECRET_VALUE" => secret))
    end
    write(joinpath(root, "Project.toml"), "[deps]\nDates = \"ade2ca70-3891-5945-98fb-dc099432e06a\"\n" *
                                          "Juango = \"05cba04f-b8df-4159-83db-d292e8d0197f\"\nJuangoCMS = \"$(Base.PkgId(JuangoCMS).uuid)\"\n")
    if develop !== false
        script = "using Pkg; Pkg.develop([PackageSpec(path = raw\"$(pkgdir(Juango))\"), PackageSpec(path = raw\"$(pkgdir(JuangoCMS))\")])"
        try
            run(pipeline(`$(Base.julia_cmd()) --project=$root -e $script`; stdout = devnull, stderr = devnull))
        catch e
            @warn "Could not add Juango and JuangoCMS to the new project's environment. Run: julia --project=$root -e '$script'" exception = e
        end
    end
    println("""Created CMS project '$name' in $root

    Next steps:
      cd $root
      julia --project manage.jl makemigrations
      julia --project manage.jl migrate
      julia --project manage.jl createsuperuser
      julia --project manage.jl runserver
    """)
    root
end
