# Django's view tests, ported (#227): tests/view_tests (test_i18n's SetLanguageTests, test_csrf,
# test_defaults) and utils_tests/test_encoding's iri_to_uri.
# julia --project=test test/django_view_tests.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

dvt_cookie(r, name) = (c = findfirst(c -> startswith(c, name * "="), r.cookies);
                       c === nothing ? nothing : Dict{String,String}(lowercase(strip(first(split(p, '=')))) => (occursin('=', p) ? split(p, '='; limit = 2)[2] : "true")
                                                                    for p in split(r.cookies[c], "; ")))
dvt_raise(req) = error("boom")
dvt_bad(req) = throw(BadRequest("bad"))
dvt_denied(req) = throw(PermissionDenied("nope"))
dvt_form(req) = HttpResponse("ok")

@testset "django view_tests: SetLanguageTests" begin
    old_urls = Juango.settings.ROOT_URLCONF
    configure!(ROOT_URLCONF = [path("i18n/", i18n_urls())])
    try
        c = Client()
        @test reverse_url("set_language") == "/i18n/setlang/"                                   # test_setlang_reversal
        r = post(c, "/i18n/setlang/", Dict("language" => "de", "next" => "/"))                  # test_setlang
        @test r.status == 302 && getheader(r, "Location") == "/"
        ck = dvt_cookie(r, "juango_language")
        @test ck["juango_language"] == "de" && ck["path"] == "/" && !haskey(ck, "domain") && !haskey(ck, "secure") &&
              !haskey(ck, "httponly") && !haskey(ck, "samesite")
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de", "next" => "//unsafe/redirection/"))   # test_setlang_unsafe_next
        @test getheader(r, "Location") == "/" && dvt_cookie(r, "juango_language")["juango_language"] == "de"
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de"); headers = Dict("Referer" => "/i18n_referer/"))   # test_setlang_redirect_to_referer
        @test getheader(r, "Location") == "/i18n_referer/"
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de"); headers = Dict("Referer" => "http://evil.example/"))
        @test getheader(r, "Location") == "/"                                                   # (an unsafe Referer)
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de"))                          # test_setlang_default_redirect
        @test r.status == 302 && getheader(r, "Location") == "/"
        json = Dict("Accept" => "application/json")
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de", "next" => "/"); headers = json)   # ..._for_ajax_if_explicitly_requested
        @test r.status == 302 && getheader(r, "Location") == "/"
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de"); headers = merge(json, Dict("Referer" => "/i18n_referer/")))
        @test r.status == 204 && dvt_cookie(r, "juango_language")["juango_language"] == "de"     # test_setlang_doesnt_perform_a_redirect_to_referer_for_ajax
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de"); headers = json)          # ..._doesnt_perform_a_default_redirect_for_ajax
        @test r.status == 204
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de", "next" => "//unsafe/redirection/"); headers = json)   # test_setlang_unsafe_next_for_ajax
        @test r.status == 302 && getheader(r, "Location") == "/"
        r = get(Client(), "/i18n/setlang/?language=de&next=/somewhere/")                         # (a GET changes nothing)
        @test r.status == 302 && getheader(r, "Location") == "/somewhere/" && dvt_cookie(r, "juango_language") === nothing
        r = post(Client(), "/i18n/setlang/", Dict("language" => "xx", "next" => "/"))           # (an unknown language)
        @test r.status == 302 && dvt_cookie(r, "juango_language") === nothing
        r = post(Client(), "/i18n/setlang/", Dict("language" => "de"); headers = Dict("Referer" => "/te%C3%A9st/"))   # test_setlang_decodes_http_referer_url
        @test getheader(r, "Location") == "/te%C3%A9st/"
        override_settings(LANGUAGE_COOKIE_AGE = 3600 * 7 * 2, LANGUAGE_COOKIE_DOMAIN = ".example.com", LANGUAGE_COOKIE_PATH = "/test/",
                          LANGUAGE_COOKIE_SECURE = true, LANGUAGE_COOKIE_HTTPONLY = true, LANGUAGE_COOKIE_SAMESITE = "Strict") do   # test_setlang_cookie
            ck = dvt_cookie(post(Client(), "/i18n/setlang/", Dict("language" => "de", "next" => "/")), "juango_language")
            @test ck["max-age"] == string(3600 * 7 * 2) && ck["domain"] == ".example.com" && ck["path"] == "/test/" &&
                  haskey(ck, "secure") && haskey(ck, "httponly") && ck["samesite"] == "Strict"
        end
        # (Juango's LANGUAGE_COOKIE_AGE is a year, where Django's is a session cookie: a difference kept)
        @test dvt_cookie(post(Client(), "/i18n/setlang/", Dict("language" => "de", "next" => "/")), "juango_language")["max-age"] == string(365 * 24 * 3600)
        # accepts (Django's HttpRequest.accepts, which set_language uses)
        rf(h) = get(RequestFactory(; headers = h), "/")
        @test accepts(rf(Dict()), "text/html") && accepts(rf(Dict("Accept" => "*/*")), "text/html")
        @test accepts(rf(Dict("Accept" => "text/*")), "text/html") && !accepts(rf(Dict("Accept" => "application/json")), "text/html")
        @test accepts(rf(Dict("Accept" => "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8")), "application/json")
        @test !accepts(rf(Dict("Accept" => "text/html;q=0, application/json")), "text/html")
        # not translated: translated (non-prefix) URL patterns, the JavaScriptCatalog tests (in services.jl)
    finally
        configure!(ROOT_URLCONF = old_urls)
    end
end

@testset "django view_tests: test_csrf, test_defaults" begin
    old_urls = Juango.settings.ROOT_URLCONF
    configure!(ROOT_URLCONF = [path("form/", dvt_form), path("raises500/", dvt_raise), path("raises400/", dvt_bad),
                               path("raises403/", dvt_denied)])
    try
        override_settings(DEBUG = false) do
            r = post(Client(; enforce_csrf = true), "/form/", Dict("x" => "1"))                 # test_no_cookies
            @test r.status == 403 && occursin("CSRF verification failed. Request aborted.", text(r))
            @test occursin("You are seeing this message because this site requires a CSRF cookie when submitting forms.", text(r))
            @test occursin("More information is available with DEBUG=True.", text(r)) && !occursin("Reason given for failure", text(r))
            req = post(RequestFactory(), "/form/")
            r = Juango.csrf_failure_response(req, "Referer checking failed - no Referer.")      # test_no_referer
            @test r.status == 403 && occursin("this HTTPS site requires a “Referer header” to be sent by your web browser", text(r))
            @test occursin("If you have configured your browser to disable “Referer” headers", text(r))
            @test occursin("&lt;meta name=&quot;referrer&quot; content=&quot;no-referrer&quot;&gt;", text(r))   # (escaped, as Django's)
            write(joinpath(TPL, "403_csrf.html"), "Test template for CSRF failure: {{ reason }} {% if no_cookie %}no cookie{% endif %}")
            try
                r = post(Client(; enforce_csrf = true), "/form/", Dict("x" => "1"))             # test_custom_template
                @test r.status == 403 && text(r) == "Test template for CSRF failure: CSRF cookie not set. no cookie"
            finally
                rm(joinpath(TPL, "403_csrf.html"))
                Juango.clear_template_cache!()
            end
        end
        override_settings(DEBUG = true) do                                                       # (with DEBUG, the help)
            r = post(Client(; enforce_csrf = true), "/form/", Dict("x" => "1"))
            @test occursin("Reason given for failure:", text(r)) && occursin("CSRF cookie not set.", text(r)) &&
                  occursin("{% csrf_token %}", text(r))
        end
        # test_defaults: the error pages without templates of the project's own (setup.jl has a 404.html)
        override_settings(DEBUG = false) do
            r = get(Client(), "/nonexistent_url/")                                               # test_page_not_found (setup's 404.html)
            @test r.status == 404 && text(r) == "custom 404 for /nonexistent_url/"
            r = get(Client(), "/raises500/")                                                     # test_server_error
            @test r.status == 500 && occursin("Server Error (500)", text(r)) && startswith(getheader(r, "Content-Type"), "text/html")
            r = get(Client(), "/raises400/")                                                     # test_bad_request
            @test r.status == 400 && occursin("Bad Request (400)", text(r))
            r = get(Client(), "/raises403/")                                                     # test_permission_denied
            @test r.status == 403 && occursin("403 Forbidden", text(r))
            write(joinpath(TPL, "403.html"), "This is a test template for a 403 error ({{ exception }}).")
            write(joinpath(TPL, "400.html"), "This is a test template for a 400 error.")
            write(joinpath(TPL, "500.html"), "This is a test template for a 500 error.")
            try
                Juango.clear_template_cache!()
                @test text(get(Client(), "/raises403/")) == "This is a test template for a 403 error (nope)."   # test_custom_templates
                @test text(get(Client(), "/raises400/")) == "This is a test template for a 400 error."
                @test text(get(Client(), "/raises500/")) == "This is a test template for a 500 error."
            finally
                foreach(n -> rm(joinpath(TPL, n)), ("403.html", "400.html", "500.html"))
                Juango.clear_template_cache!()
            end
            write(joinpath(TPL, "404.html"), "{% csrf_token %}")                                 # test_csrf_token_in_404
            try
                Juango.clear_template_cache!()
                r = get(Client(), "/nonexistent_url/")
                @test r.status == 404 && occursin("csrfmiddlewaretoken", text(r))
            finally
                write(joinpath(TPL, "404.html"), """custom 404 for {{ request_path }}""")
                Juango.clear_template_cache!()
            end
        end
        # not translated: the DEBUG technical pages' details (test_debug: Python tracebacks; Juango's are in
        # views.jl), the translation of the CSRF page, a template engine other than Juango's
    finally
        configure!(ROOT_URLCONF = old_urls)
    end
end

@testset "django utils_tests: iri_to_uri" begin
    for (iri, uri) in [("red%09rosé#red", "red%09ros%C3%A9#red"), ("/blog/for/Jürgen Münster/", "/blog/for/J%C3%BCrgen%20M%C3%BCnster/"),
                       ("locations/?place=Président%20Hayes", "locations/?place=Pr%C3%A9sident%20Hayes"),
                       ("/admin/foo/bar/", "/admin/foo/bar/"), ("http://example.com/?q=a+b&x=1", "http://example.com/?q=a+b&x=1"),
                       ("/a\"b<c>d", "/a%22b%3Cc%3Ed")]                                          # test_iri_to_uri
        @test iri_to_uri(iri) == uri
    end
    @test getheader(HttpResponseRedirect("/café/"), "Location") == "/caf%C3%A9/"            # (redirects are ASCII)
    @test getheader(redirect("/祖/"), "Location") == "/%E7%A5%96/"
end

# tests/view_tests/tests/test_debug.py: ExceptionReporterFilterTests, CustomExceptionReporterFilterTests,
# NonHTMLResponseExceptionReporterFilter and the reporter-class tests (#514). Julia's backtraces have no local
# variables, so the frame-variable halves (cooked_eggs, sauce) don't apply: sensitive_variables passes the view through.
# (the values are put together, as Django's views do, so the source lines on the error page don't show them)
dvt_v(s) = join([s, "value"], "-")
const DVT_BREAKFAST = Dict("sausage-key" => dvt_v("sausage"), "baked-beans-key" => dvt_v("baked-beans"),
                           "hash-brown-key" => dvt_v("hash-brown"), "bacon-key" => dvt_v("bacon"))
const DVT_HIDDEN = join(["should", "not", "be", "displayed"], " ")
# (Django's views: send_log, then technical_500_response)
function dvt_report(req; kw...)
    try
        get(req.meta, :dvt_key_error, false) === true ? req.POST["bar"] : error("breakfast")
    catch e
        bt = catch_backtrace()
        log!("juango.request", :error, "Internal Server Error: $(req.path)"; exception = (e, bt), request = req)
        return technical_500_response(req, e, bt)
    end
end
const dvt_sensitive_view = sensitive_variables(sensitive_post_parameters(dvt_report, "bacon-key", "sausage-key"), "sauce")
const dvt_paranoid_view = sensitive_post_parameters(dvt_report)
const dvt_partially_sensitive_view = sensitive_variables("cooked_eggs", "sauce")(sensitive_post_parameters()(dvt_report))
dvt_multivalue_dict_key_error(req) = (req.meta[:dvt_key_error] = true; dvt_sensitive_view(req))
struct DvtUnsafeFilter <: ExceptionReporterFilter                       # UnsafeExceptionReporterFilter
    cleansed_substitute::String
    hidden_settings::Regex
end
DvtUnsafeFilter() = DvtUnsafeFilter("********************", r"SECRET"i)
Juango.get_post_parameters(::DvtUnsafeFilter, req) = req.POST
dvt_custom_filter_view(req) = (req.exception_reporter_filter = DvtUnsafeFilter(); dvt_paranoid_view(req))
struct DvtCustomReporter <: AbstractExceptionReporter                    # CustomExceptionReporter
    base::ExceptionReporter
end
DvtCustomReporter(req, e, bt; kw...) = DvtCustomReporter(ExceptionReporter(req, e, bt; kw...))
Juango.get_traceback_html(::DvtCustomReporter) = "custom traceback text"
Juango.get_traceback_text(::DvtCustomReporter) = "custom traceback text"
dvt_custom_reporter_class_view(req) = (req.exception_reporter_class = DvtCustomReporter; error("boom"))
const DVT_CUSTOM_FILTER = SafeExceptionReporterFilter(; cleansed_substitute = "XXXXXXXXXXXXXXXXXXXX", hidden_settings = r"PASS|DATABASE"i)

"The response's text and the 500 email's body and HTML, for one of the views above."
function dvt_reports(view; rf = RequestFactory())
    empty!(Juango.outbox)
    r = view(Juango.post(rf, "/some_url/", DVT_BREAKFAST))
    @test r.status == 500
    m = only(Juango.outbox)
    [text(r), m.body, first(m.alternatives)[1]]
end
function dvt_verify(view, mode; email = true, rf = RequestFactory())
    for t in (email ? dvt_reports(view; rf) : dvt_reports(view; rf)[1:1])
        @test all(k -> occursin(k, t), keys(DVT_BREAKFAST))                    # all POST parameters' names are shown
        if mode === :unsafe
            @test all(v -> occursin(v, t), values(DVT_BREAKFAST))
        elseif mode === :safe
            @test occursin(dvt_v("baked-beans"), t) && occursin(dvt_v("hash-brown"), t)
            @test !occursin(dvt_v("sausage"), t) && !occursin(dvt_v("bacon"), t)
        else                                                                    # :paranoid
            @test !any(v -> occursin(v, t), values(DVT_BREAKFAST))
        end
    end
end

@testset "django view_tests: ExceptionReporterFilterTests (#514)" begin
    mail = Dict("handlers" => Dict("mail" => Dict("class" => "mail_admins", "level" => "ERROR", "include_html" => true)),
                "loggers" => Dict("juango.request" => Dict("handlers" => ["mail"], "level" => "ERROR", "propagate" => false)))
    override_settings(LOGGING = mail, ADMINS = [("admin", "admin@example.com")], EMAIL_BACKEND = :locmem,
                      ROOT_URLCONF = [path("raises500/", dvt_raise), path("custom_reporter_class_view/", dvt_custom_reporter_class_view)],
                      MIDDLEWARE = Any[]) do
        for (view, safe) in [(dvt_report, :unsafe), (dvt_sensitive_view, :safe), (dvt_paranoid_view, :paranoid),   # test_non_sensitive_request,
                             (dvt_partially_sensitive_view, :paranoid), (dvt_multivalue_dict_key_error, :safe),     # test_sensitive_request, ...
                             (dvt_custom_filter_view, :unsafe)]                                                     # test_custom_exception_reporter_filter
            override_settings(DEBUG = true) do
                dvt_verify(view, :unsafe)                 # (with DEBUG on the filter isn't active: everything is shown)
            end
            override_settings(DEBUG = false) do
                dvt_verify(view, safe)
            end
            # NonHTMLResponseExceptionReporterFilter: the same in the plain-text page
            override_settings(DEBUG = false) do
                dvt_verify(view, safe; email = false, rf = RequestFactory(; headers = Dict("accept" => "application/json")))
            end
        end
        override_settings(DEBUG = true) do
            # test_non_html_response_encoding
            r = get(Client(), "/raises500/"; headers = Dict("Accept" => "application/json"))
            @test r.status == 500 && getheader(r, "Content-Type") == "text/plain; charset=utf-8" && occursin("boom", text(r))
            # test_callable_settings: a function setting isn't called
            override_settings(FOOBAR = () -> DVT_HIDDEN, DICT42 = Dict(42 => nothing)) do
                r = get(Client(), "/raises500/")
                @test r.status == 500 && !occursin(DVT_HIDDEN, text(r))
                @test occursin("DICT42", text(r))                                   # test_dict_setting_with_non_str_key
            end
            # test_sensitive_settings, test_settings_with_sensitive_keys
            for s in ["SECRET_KEY", "SECRET_KEY_FALLBACKS", "PASSWORD", "API_KEY", "SOME_TOKEN", "MY_AUTH"]
                override_settings(; Symbol(s) => DVT_HIDDEN, FOOBAR = Dict(s => DVT_HIDDEN, "recursive" => Dict(s => DVT_HIDDEN))) do
                    r = get(Client(), "/raises500/")
                    @test r.status == 500 && !occursin(DVT_HIDDEN, text(r))
                end
            end
            # test_exception_report_uses_meta_filtering
            secret = join(["super", "secret"], "_")
            for h in (Dict("secret-header" => secret), Dict("secret-header" => secret, "accept" => "application/json"))
                r = get(Client(), "/raises500/"; headers = h)
                @test !occursin(secret, text(r))
            end
            # test_cleanse_session_cookie_value
            override_settings(SESSION_COOKIE_NAME = "djangosession") do
                c = Client()
                c.cookies["djangosession"] = DVT_HIDDEN
                r = get(c, "/raises500/")
                @test r.status == 500 && !occursin(DVT_HIDDEN, text(r))
            end
            # test_exception_reporter_from_request, test_exception_reporter_from_settings
            r = get(Client(), "/custom_reporter_class_view/")
            @test r.status == 500 && text(r) == "custom traceback text"
            for cls in (DvtCustomReporter, "Main.DvtCustomReporter")
                override_settings(DEFAULT_EXCEPTION_REPORTER = cls) do
                    r = get(Client(), "/raises500/")
                    @test text(r) == "custom traceback text"
                end
            end
        end
        # logging_tests: test_custom_exception_reporter_is_used (AdminEmailHandler(reporter_class=...))
        empty!(Juango.outbox)
        override_settings(DEBUG = false, LOGGING = Dict("handlers" => Dict("mail" => Dict("class" => "mail_admins", "level" => "ERROR",
                                                                                          "reporter_class" => "Main.DvtCustomReporter")),
                                                        "loggers" => Dict("juango.request" => Dict("handlers" => ["mail"], "level" => "ERROR", "propagate" => false)))) do
            get(Client(), "/raises500/")
        end
        @test endswith(only(Juango.outbox).body, "Internal Server Error: /raises500/\n\ncustom traceback text")
        @test Juango.MailAdminsHandler().reporter_class === nothing                    # test_default_exception_reporter_class
    end

    f = SafeExceptionReporterFilter()
    @test f.cleansed_substitute == "********************"
    @test Juango.cleanse_setting(f, "TEST", "TEST") == "TEST"                                   # test_cleanse_setting_basic
    @test Juango.cleanse_setting(f, "PASSWORD", "super_secret") == f.cleansed_substitute
    @test Juango.cleanse_setting(f, "password", "super_secret") == f.cleansed_substitute      # test_cleanse_setting_ignore_case
    @test Juango.cleanse_setting(f, "SETTING_NAME", Dict("login" => "cooper", "password" => "secret")) ==   # ..._recurses_in_dictionary
          Dict("login" => "cooper", "password" => f.cleansed_substitute)
    @test Juango.cleanse_setting(f, "SETTING_NAME", Dict(("localhost", 8000) => Dict("login" => "cooper", "password" => "secret"))) ==
          Dict(("localhost", 8000) => Dict("login" => "cooper", "password" => f.cleansed_substitute))   # ..._with_non_string_key
    initial = [Dict("login" => "cooper", "password" => "secret",
                    "apps" => (Dict("name" => "app1", "api_key" => "a06b-c462cffae87a"), Dict("name" => "app2", "api_key" => "a9f4-f152e97ad808")),
                    "tokens" => ["98b37c57-ec62-4e39", "8690ef7d-8004-4916"]),
               Dict("SECRET_KEY" => "c4d77c62-6196-4f17-a06b-c462cffae87a")]
    cleansed = [Dict("login" => "cooper", "password" => f.cleansed_substitute,
                     "apps" => (Dict("name" => "app1", "api_key" => f.cleansed_substitute), Dict("name" => "app2", "api_key" => f.cleansed_substitute)),
                     "tokens" => f.cleansed_substitute),
                Dict("SECRET_KEY" => f.cleansed_substitute)]
    @test Juango.cleanse_setting(f, "SETTING_NAME", initial) == cleansed                     # test_cleanse_setting_recurses_in_list_tuples
    @test Juango.cleanse_setting(f, "SETTING_NAME", Tuple(initial)) == Tuple(cleansed)
    # test_request_meta_filtering
    headers = Dict("API_URL" => "super secret", "A_SIGNATURE_VALUE" => "super secret", "MY_KEY" => "super secret", "PASSWORD" => "super secret",
                   "SECRET_VALUE" => "super secret", "SOME_TOKEN" => "super secret", "THE_AUTH" => "super secret")
    req = get(RequestFactory(), "/"; headers = merge(headers, Dict("Cookie" => "a=b")))
    meta = Juango.get_safe_request_meta(f, req)
    @test all(h -> meta["HTTP_" * h] == f.cleansed_substitute, keys(headers))
    @test meta["HTTP_COOKIE"] == f.cleansed_substitute
    @test Juango.is_active(f, req) == !Juango.settings.DEBUG

    # CustomExceptionReporterFilterTests: DEFAULT_EXCEPTION_REPORTER_FILTER, a filter, its type or its name
    @test get_default_exception_reporter_filter() isa SafeExceptionReporterFilter
    override_settings(DEFAULT_EXCEPTION_REPORTER_FILTER = DVT_CUSTOM_FILTER) do
        rf = get_default_exception_reporter_filter()
        @test rf === DVT_CUSTOM_FILTER                                                         # test_setting_allows_custom_subclass
        @test Juango.cleanse_setting(rf, "password", "super_secret") == "XXXXXXXXXXXXXXXXXXXX"  # test_cleansed_substitute_override
        @test Juango.cleanse_setting(rf, "database_url", "super_secret") == "XXXXXXXXXXXXXXXXXXXX"   # test_hidden_settings_override
        @test Juango.cleanse_setting(rf, "API_KEY", "shown") == "shown"
    end
    for v in (DvtUnsafeFilter, "Main.DvtUnsafeFilter", "django.views.debug.SafeExceptionReporterFilter")
        override_settings(DEFAULT_EXCEPTION_REPORTER_FILTER = v) do
            @test get_default_exception_reporter_filter() isa (v isa String && startswith(v, "django") ? SafeExceptionReporterFilter : DvtUnsafeFilter)
        end
    end
end

@testset "DEBUG_PROPAGATE_EXCEPTIONS (#514)" begin
    override_settings(ROOT_URLCONF = [path("raises500/", dvt_raise)], MIDDLEWARE = Any[]) do
        @test (get(Client(), "/raises500/")).status == 500
        override_settings(DEBUG_PROPAGATE_EXCEPTIONS = true) do
            @test_throws ErrorException get(Client(), "/raises500/")
            @test get(Client(), "/nope/").status == 404                     # (only uncaught exceptions: a 404 is still a 404)
        end
    end
end
