# Cross-origin requests (django-cors-headers, #112): after its tests (test_middleware.py: allowed origins and
# regexes, allow all, credentials, preflight, expose headers, max age, URL regex, Vary, private network,
# the check_request_enabled signal; test_checks.py).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django-cors-headers: CorsMiddleware (#112)" begin
    api(req) = HttpResponse("data")
    mw = vcat([CorsMiddleware], Juango.default_settings()[:MIDDLEWARE])
    base = (MIDDLEWARE = mw, ROOT_URLCONF = [path("api/data", api), path("page", api)])
    o(origin; kw...) = Dict("Origin" => origin, kw...)
    acao(r) = Juango.getheader(r, "Access-Control-Allow-Origin")
    override_settings(; base..., CORS_ALLOWED_ORIGINS = ["https://example.com", "http://localhost:3000"]) do
        c = Client()
        r = get(c, "/api/data"; headers = o("https://example.com"))
        @test r.status == 200 && acao(r) == "https://example.com" && Juango.has_vary_header(r, "origin")
        @test Juango.getheader(r, "Access-Control-Allow-Credentials") === nothing
        @test acao(get(c, "/api/data"; headers = o("http://localhost:3000"))) == "http://localhost:3000"
        @test acao(get(c, "/api/data"; headers = o("https://EXAMPLE.com:443"))) == "https://EXAMPLE.com:443"    # (the same origin)
        r = get(c, "/api/data"; headers = o("https://evil.example"))
        @test r.status == 200 && acao(r) === nothing && Juango.has_vary_header(r, "origin")
        @test acao(get(c, "/api/data"; headers = o("null"))) === nothing
        r = get(c, "/api/data")                                                          # (no Origin)
        @test acao(r) === nothing && Juango.has_vary_header(r, "origin")
        # the preflight: answered by the middleware
        r = Juango.Testing.request(c, "OPTIONS", "/api/data"; headers = o("https://example.com"; var"Access-Control-Request-Method" = "DELETE"))
        @test r.status == 200 && text(r) == "" && acao(r) == "https://example.com"
        @test Juango.getheader(r, "Access-Control-Allow-Methods") == "DELETE, GET, OPTIONS, PATCH, POST, PUT"
        @test Juango.getheader(r, "Access-Control-Allow-Headers") == "accept, authorization, content-type, user-agent, x-csrftoken, x-requested-with"
        @test Juango.getheader(r, "Access-Control-Max-Age") == "86400"
        r = Juango.Testing.request(c, "OPTIONS", "/api/data"; headers = o("https://evil.example"; var"Access-Control-Request-Method" = "GET"))
        @test r.status == 200 && acao(r) === nothing && Juango.getheader(r, "Access-Control-Allow-Methods") === nothing
        r = Juango.Testing.request(c, "OPTIONS", "/nowhere"; headers = o("https://example.com"; var"Access-Control-Request-Method" = "GET"))
        @test r.status == 200                                                            # (even for a URL that's a 404)
        # an OPTIONS that isn't a preflight goes to the view
        @test text(Juango.Testing.request(c, "OPTIONS", "/api/data"; headers = o("https://example.com"))) == "data"
    end
    # allow all; credentials; exposed headers; max age; methods and headers of one's own
    override_settings(; base..., CORS_ALLOW_ALL_ORIGINS = true) do
        @test acao(get(Client(), "/api/data"; headers = o("https://any.example"))) == "*"
        override_settings(CORS_ALLOW_CREDENTIALS = true, CORS_EXPOSE_HEADERS = ["X-Total", "X-Page"], CORS_PREFLIGHT_MAX_AGE = 0,
                          CORS_ALLOW_METHODS = ["GET"], CORS_ALLOW_HEADERS = ["x-custom"]) do
            r = get(Client(), "/api/data"; headers = o("https://any.example"))
            @test acao(r) == "https://any.example" && Juango.getheader(r, "Access-Control-Allow-Credentials") == "true"
            @test Juango.getheader(r, "Access-Control-Expose-Headers") == "X-Total, X-Page"
            r = Juango.Testing.request(Client(), "OPTIONS", "/api/data"; headers = o("https://any.example"; var"Access-Control-Request-Method" = "GET"))
            @test Juango.getheader(r, "Access-Control-Max-Age") === nothing && Juango.getheader(r, "Access-Control-Allow-Methods") == "GET"
            @test Juango.getheader(r, "Access-Control-Allow-Headers") == "x-custom"
        end
    end
    # regexes; the URL regex; "null" when listed
    override_settings(; base..., CORS_ALLOWED_ORIGIN_REGEXES = [r"^https://\w+\.example\.com$", "^http://127\\.0\\.0\\.1:\\d+\$"],
                      CORS_ALLOWED_ORIGINS = ["null"], CORS_URLS_REGEX = r"^/api/") do
        c = Client()
        @test acao(get(c, "/api/data"; headers = o("https://shop.example.com"))) == "https://shop.example.com"
        @test acao(get(c, "/api/data"; headers = o("http://127.0.0.1:8000"))) == "http://127.0.0.1:8000"
        @test acao(get(c, "/api/data"; headers = o("https://example.com.evil"))) === nothing
        @test acao(get(c, "/api/data"; headers = o("null"))) == "null"
        r = get(c, "/page"; headers = o("https://shop.example.com"))
        @test acao(r) === nothing && !Juango.has_vary_header(r, "origin")                # (not an /api/ URL)
    end
    # private network access
    override_settings(; base..., CORS_ALLOWED_ORIGINS = ["https://example.com"], CORS_ALLOW_PRIVATE_NETWORK = true) do
        r = Juango.Testing.request(Client(), "OPTIONS", "/api/data";
                                   headers = o("https://example.com"; var"Access-Control-Request-Method" = "GET", var"Access-Control-Request-Private-Network" = "true"))
        @test Juango.getheader(r, "Access-Control-Allow-Private-Network") == "true"
    end
    # the signal: origins allowed by a receiver (kept in the database, say)
    allow = (s; request = nothing, kw...) -> header(request, "origin") == "https://signal.example"
    connect!(check_request_enabled, allow; sender = :cors)
    try
        override_settings(; base...) do
            @test acao(get(Client(), "/api/data"; headers = o("https://signal.example"))) == "https://signal.example"
            @test acao(get(Client(), "/api/data"; headers = o("https://other.example"))) === nothing
        end
    finally
        disconnect!(check_request_enabled, allow; sender = :cors)
    end
    # the checks
    ids(; kw...) = override_settings(() -> [x[3] for x in Juango.cors_check_issues()]; MIDDLEWARE = mw, kw...)
    @test isempty(ids(CORS_ALLOWED_ORIGINS = ["https://example.com", "null"]))
    @test ids(CORS_ALLOWED_ORIGINS = ["example.com"]) == ["corsheaders.E013"]
    @test ids(CORS_ALLOWED_ORIGINS = ["https://example.com/path"]) == ["corsheaders.E014"]
    @test ids(CORS_ALLOW_CREDENTIALS = "yes") == ["corsheaders.E003"] && ids(CORS_PREFLIGHT_MAX_AGE = -1) == ["corsheaders.E004"]
    @test ids(CORS_ALLOW_METHODS = [1]) == ["corsheaders.E002"] && ids(CORS_URLS_REGEX = 3) == ["corsheaders.E009"]
    @test isempty(override_settings(() -> Juango.cors_check_issues(); CORS_ALLOWED_ORIGINS = ["bad"]))     # (without the middleware: no checks)
end
