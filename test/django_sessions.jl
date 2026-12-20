# Django's sessions tests, ported (#227): tests/sessions_tests.
# julia --project=test test/django_sessions.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

djs_set(req; kw...) = (req.session["hello"] = "world"; HttpResponse("set"))
djs_flush(req; kw...) = (Juango.flush!(req.session); HttpResponse("flushed"))
djs_read(req; kw...) = HttpResponse(string(get(req.session, "hello", "-")))
djs_500(req; kw...) = (req.session["hello"] = "world"; HttpResponse("boom"; status = 500))
djs_gone(req; kw...) = (Juango.drop_session(req.session.key); req.session["hello"] = "again"; HttpResponse("ok"))   # (a logout meanwhile)
djs_expiry(req; kw...) = (set_expiry!(req.session, parse(Int, req.GET["s"])); req.session["x"] = 1; HttpResponse("ok"))

# (#507) sessions_tests/models.py: a session model with an account id column, and its engine (Django's CustomDatabaseSession)
@model struct DjsCustomSession <: Juango.AbstractBaseSession
    account_id = IntegerField(null = true, db_index = true)
    Meta(table = "djs_custom_session")
end
redirect_stdout(devnull) do
    Juango.sync_models!([DjsCustomSession]); push!(PORT_MODELS, DjsCustomSession)
end
struct DjsAccountSessions <: Juango.DatabaseSessionEngine end
Juango.session_model(::DjsAccountSessions) = DjsCustomSession
Juango.session_model_fields(::DjsAccountSessions, data) =
    (account_id = (id = get(data, "_auth_user_id", nothing); id isa Integer ? Int(id) : id === nothing ? nothing : tryparse(Int, string(id))),)
Juango.session_cookie_age(::DjsAccountSessions) = 60 * 60 * 24          # one day
# (a project's own engine: sessions in a Dict; sessions_tests/no_clear_expired.py: no clearing)
struct DjsDictSessions <: Juango.SessionEngine
    store::Dict{String,Dict{String,Any}}
end
Juango.session_load(e::DjsDictSessions, key) = (d = get(e.store, key, nothing); d === nothing ? nothing : copy(d))
function Juango.session_save!(e::DjsDictSessions, s::Juango.Session, must_create::Bool)
    must_create || haskey(e.store, s.key) || throw(Juango.SessionInterrupted())
    e.store[s.key] = copy(s.data)
    nothing
end
Juango.session_delete!(e::DjsDictSessions, key) = (delete!(e.store, key); nothing)
struct DjsBareSessions <: Juango.SessionEngine end          # (SessionBaseTests: nothing implemented)
# (SESSION_SERIALIZER: a project's own, base64 of JSON)
struct DjsB64Serializer <: Juango.SessionSerializer end
Juango.session_dumps(::DjsB64Serializer, data) = Juango.base64encode(Juango.JSON.json(data))
Juango.session_loads(::DjsB64Serializer, text::AbstractString) = Juango.JSON.parse(String(Juango.base64decode(text)))

@testset "django sessions: SessionTestsMixin" begin
    for engine in (:db, :cache, :cached_db, :file, :signed_cookies, DjsAccountSessions(), DjsDictSessions(Dict{String,Dict{String,Any}}()))
        old = Juango.settings.SESSION_ENGINE
        configure!(SESSION_ENGINE = engine)
        try
            # test_new_session, test_get_empty, test_store, test_pop, test_pop_default, test_setdefault, test_update,
            # test_has_key, test_values, test_keys, test_items, test_clear
            s = Juango.Session()
            @test !s.modified && isempty(s) && get(s, "cat", nothing) === nothing
            s["cat"] = "dog"
            @test s.modified && pop!(s, "cat", nothing) == "dog" && pop!(s, "some key", "does not exist") == "does not exist"
            @test get!(s, "foo", "bar") == "bar" && get!(s, "foo", "baz") == "bar"
            merge!(s, Dict("update key" => 1))
            @test s["update key"] == 1 && haskey(s, "foo") && !haskey(s, "nope")
            @test Set(keys(s)) == Set(["foo", "update key"])
            empty!(s)
            @test isempty(s) && s.modified
            # test_save, test_delete, test_flush, test_cycle, test_save_doesnt_clear_data
            s["a"] = "b"
            Juango.save_session!(s)
            key = s.key
            @test Juango.load_session(key)["a"] == "b"
            Juango.cycle_key!(s)
            Juango.save_session!(s)
            # (signed cookies: the key is the data, signed; it can't be revoked, so Django skips this, CookieSessionTests.test_cycle)
            @test (engine === :signed_cookies || s.key != key) && Juango.load_session(s.key)["a"] == "b"
            engine === :signed_cookies || @test !haskey(Juango.load_session(key), "a")        # (the old key is gone)
            Juango.flush!(s)
            @test s.key === nothing && isempty(s)
            # (#377) a session deleted while a request had it (a logout in another request) isn't made again when that
            # request saves, as Django's SessionInterrupted; a session that was never stored is
            if engine !== :signed_cookies
                s2 = Juango.Session(); s2["u"] = 1; Juango.save_session!(s2)
                loaded = Juango.load_session(s2.key)
                Juango.drop_session(s2.key)
                loaded["u"] = 2
                @test_throws Juango.SessionInterrupted Juango.save_session!(loaded)
                @test isempty(Juango.load_session(s2.key))
                again = Juango.load_session(s2.key); again["u"] = 3; Juango.save_session!(again)       # (a new key)
                @test again.key != s2.key && Juango.load_session(again.key)["u"] == 3
                same = Juango.load_session(again.key); Juango.save_session!(same)                       # (unchanged: saved again)
                @test Juango.load_session(again.key)["u"] == 3
            end
            # test_invalid_key, test_session_key_too_short_invalid, test_session_key_empty_string_invalid
            @test isempty(Juango.load_session("1234567")) && isempty(Juango.load_session("")) && isempty(Juango.load_session("0"^40))
            # test_default_expiry, test_custom_expiry_seconds, test_custom_expiry_timedelta, test_custom_expiry_datetime,
            # test_custom_expiry_reset, test_get_expire_at_browser_close
            s = Juango.Session()
            age = Juango.session_cookie_age(Juango.session_engine())      # (CustomDatabaseSessionTests: one day)
            @test get_expiry_age(s) == age && abs(Dates.value(get_expiry_date(s) - (Juango.timezone_now() + Second(age)))) < 2000
            # (so does a session with an idle expiration time of 0, but it'll expire at browser close)
            set_expiry!(s, 0)
            @test get_expiry_age(s) == age && abs(Dates.value(get_expiry_date(s) - (Juango.timezone_now() + Second(age)))) < 2000
            set_expiry!(s, 10)
            @test get_expiry_age(s) == 10
            set_expiry!(s, Dates.Second(10))
            @test get_expiry_age(s) == 10
            future = Juango.timezone_now() + Second(10)
            set_expiry!(s, future)
            @test 9 <= get_expiry_age(s) <= 10
            set_expiry!(s, nothing)
            @test get_expiry_age(s) == age
            @test !get_expire_at_browser_close(s)
            set_expiry!(s, 0); @test get_expire_at_browser_close(s)
            set_expiry!(s, 10); @test !get_expire_at_browser_close(s)
            set_expiry!(s, nothing)
            configure!(SESSION_EXPIRE_AT_BROWSER_CLOSE = true)
            @test get_expire_at_browser_close(s)
            set_expiry!(s, 10); @test !get_expire_at_browser_close(s)
            configure!(SESSION_EXPIRE_AT_BROWSER_CLOSE = false)
            # SessionBaseTests.test_test_cookie, test_is_empty
            s = Juango.Session()
            @test Juango.is_empty(s)
            set_test_cookie!(s); @test test_cookie_worked(s)
            delete_test_cookie!(s); @test !test_cookie_worked(s)
        finally
            configure!(SESSION_ENGINE = old, SESSION_EXPIRE_AT_BROWSER_CLOSE = false)
        end
    end
    # (a :db session saved with a custom expiry keeps it in its row)
    configure!(SESSION_ENGINE = :db)
    s = Juango.Session(); set_expiry!(s, 60); s["k"] = 1; Juango.save_session!(s)
    rec = get(Juango.SessionRecord; session_key = s.key)
    @test 55 <= round(Int, Dates.value(convert(Dates.Millisecond, rec.expire_date - Juango.timezone_now())) / 1000) <= 60
end

@testset "django sessions: SessionMiddlewareTests" begin
    old_urls = Juango.settings.ROOT_URLCONF
    configure!(ROOT_URLCONF = [path("set/", djs_set), path("flush/", djs_flush), path("read/", djs_read), path("boom/", djs_500),
                               path("expiry/", djs_expiry), path("gone/", djs_gone)])
    cookie(r) = (h = filter(x -> startswith(x, "sessionid="), r.cookies); isempty(h) ? nothing : h[1])
    try
        c = Client()
        r = get(c, "/set/")
        sc = cookie(r)
        # test_httponly_session_cookie, test_samesite_session_cookie, test_secure_session_cookie
        @test sc !== nothing && occursin("HttpOnly", sc) && occursin("SameSite=Lax", sc) && !occursin("Secure", sc) && occursin("Max-Age=", sc)
        configure!(SESSION_COOKIE_SECURE = true, SESSION_COOKIE_SAMESITE = "Strict", SESSION_COOKIE_HTTPONLY = false)
        sc = cookie(get(Client(), "/set/"))
        @test occursin("Secure", sc) && occursin("SameSite=Strict", sc) && !occursin("HttpOnly", sc)  # test_no_httponly_session_cookie
        configure!(SESSION_COOKIE_SECURE = false, SESSION_COOKIE_SAMESITE = "Lax", SESSION_COOKIE_HTTPONLY = true)
        # test_session_update_error_redirect: a session deleted before the request finished isn't saved again (400, no cookie)
        cg = Client(); get(cg, "/set/")
        r = get(cg, "/gone/")
        @test r.status == 400 && cookie(r) === nothing && text(get(cg, "/read/")) == "-"
        # test_session_save_on_500, test_session_save_on_5xx (a failed response doesn't save the session)
        @test cookie(get(Client(), "/boom/")) === nothing
        # test_session_delete_on_end, test_session_delete_on_end_with_custom_domain_and_path
        @test text(get(c, "/read/")) == "world"
        sc = cookie(get(c, "/flush/"))
        @test sc !== nothing && occursin("Max-Age=0", sc)
        c = Client(); get(c, "/set/")
        configure!(SESSION_COOKIE_DOMAIN = ".example.local", SESSION_COOKIE_PATH = "/example/")
        sc = cookie(get(c, "/flush/"))
        @test occursin("Domain=.example.local", sc) && occursin("Path=/example/", sc)
        configure!(SESSION_COOKIE_DOMAIN = nothing, SESSION_COOKIE_PATH = "/")
        # test_flush_empty_without_session_cookie_doesnt_set_cookie
        @test cookie(get(Client(), "/flush/")) === nothing
        # test_empty_session_saved (nothing stored: no cookie)
        @test cookie(get(Client(), "/read/")) === nothing
        # test_save_every_request_with_non_empty_session_renews_session_cookie
        c = Client(); get(c, "/set/")
        @test cookie(get(c, "/read/")) === nothing
        configure!(SESSION_SAVE_EVERY_REQUEST = true)
        @test cookie(get(c, "/read/")) !== nothing
        configure!(SESSION_SAVE_EVERY_REQUEST = false)
        # (set_expiry(0): a browser-session cookie, without Max-Age)
        sc = cookie(get(Client(), "/expiry/?s=0"))
        @test sc !== nothing && !occursin("Max-Age", sc)
        sc = cookie(get(Client(), "/expiry/?s=300"))
        @test occursin("Max-Age=300", sc)
        # not translated: the backend classes' internals (CustomDatabaseSession, the cache failure tests), logging
    finally
        configure!(ROOT_URLCONF = old_urls, SESSION_COOKIE_SECURE = false, SESSION_COOKIE_SAMESITE = "Lax", SESSION_COOKIE_HTTPONLY = true,
                   SESSION_COOKIE_DOMAIN = nothing, SESSION_COOKIE_PATH = "/", SESSION_SAVE_EVERY_REQUEST = false)
    end
end

@testset "django sessions: engines, SESSION_CACHE_ALIAS, SESSION_SERIALIZER, clearsessions (#507)" begin
    old_caches = Juango.settings.CACHES
    try
        # CustomDatabaseSessionTests.test_extra_session_field
        configure!(SESSION_ENGINE = DjsAccountSessions())
        s = Juango.Session(); s["_auth_user_id"] = 42; Juango.save_session!(s)
        rec = get(DjsCustomSession; session_key = s.key)
        @test rec.account_id == 42
        pop!(s, "_auth_user_id", nothing); Juango.save_session!(s)
        @test get(DjsCustomSession; session_key = s.key).account_id === nothing
        @test !exists(filter(Juango.SessionRecord; session_key = s.key))
        # CustomDatabaseSessionTests.test_default_expiry, test_custom_expiry_reset
        @test get_expiry_age(Juango.Session()) == 86400
        s2 = Juango.Session(); set_expiry!(s2, nothing); set_expiry!(s2, 10); set_expiry!(s2, nothing)
        @test get_expiry_age(s2) == 86400
        # DatabaseSessionTests.test_session_str, test_session_get_decoded
        s = Juango.Session(); s["x"] = 1; Juango.save_session!(s)
        rec = get(DjsCustomSession; session_key = s.key)
        @test string(rec) == s.key && Juango.get_decoded(rec) == Dict("x" => 1)
        # DatabaseSessionTests.test_clearsessions_command (the custom model, then the default one)
        for (engine, M) in ((DjsAccountSessions(), DjsCustomSession), (:db, Juango.SessionRecord))
            configure!(SESSION_ENGINE = engine)
            delete!(objects(M))
            a = Juango.Session(); a["foo"] = "bar"; set_expiry!(a, 3600); Juango.save_session!(a)
            b = Juango.Session(); b["foo"] = "bar"; set_expiry!(b, -3600); Juango.save_session!(b)
            @test count(objects(M)) == 2
            call_command("clearsessions")
            @test count(objects(M)) == 1 && exists(filter(objects(M); session_key = a.key))
        end
        # a project's own engine, through the middleware
        store = Dict{String,Dict{String,Any}}()
        configure!(SESSION_ENGINE = DjsDictSessions(store))
        old_urls = Juango.settings.ROOT_URLCONF
        configure!(ROOT_URLCONF = [path("set/", djs_set), path("read/", djs_read), path("flush/", djs_flush)])
        try
            c = Client()
            get(c, "/set/")
            @test length(store) == 1 && only(values(store))["hello"] == "world" && text(get(c, "/read/")) == "world"
            get(c, "/flush/")
            @test isempty(store) && text(get(c, "/read/")) == "-"
        finally
            configure!(ROOT_URLCONF = old_urls)
        end
        # ClearSessionsCommandTests.test_clearsessions_unsupported
        e = try call_command("clearsessions"); nothing catch err; err end
        @test e isa CommandError && e.msg == "Session engine 'DjsDictSessions' doesn't support clearing expired sessions."
        # SessionBaseTests.test_load, test_save, test_delete: an engine must provide them
        configure!(SESSION_ENGINE = DjsBareSessions)
        @test_throws MethodError Juango.load_session("k"^20)
        @test_throws MethodError Juango.save_session!(Juango.Session())
        @test_throws Juango.ImproperlyConfigured (configure!(SESSION_ENGINE = :nosuch); Juango.load_session("k"^20))
        # cache engines: clearsessions has nothing to do
        configure!(SESSION_ENGINE = :cache)
        @test Juango.clear_expired_sessions!() == 0

        # CacheSessionTests.test_default_cache, test_non_default_cache
        s = Juango.Session(); Juango.save_session!(s)
        @test cache_get(Juango.session_cache_key(s.key)) !== nothing
        configure!(CACHES = Dict("default" => Dict(:backend => :dummy), "sessions" => Dict(:backend => :locmem, :location => "session")),
                   SESSION_CACHE_ALIAS = "sessions")
        s = Juango.Session(); s["a"] = 1; Juango.save_session!(s)
        @test cache_get(Juango.session_cache_key(s.key)) === nothing
        @test cache_get(Juango.session_cache_key(s.key); cache_name = "sessions") == Dict("a" => 1)
        @test Juango.load_session(s.key)["a"] == 1
        # (cached_db too: the session's cache, and the row)
        configure!(SESSION_ENGINE = :cached_db)
        s = Juango.Session(); s["b"] = 2; Juango.save_session!(s)
        @test cache_get(Juango.session_cache_key(s.key); cache_name = "sessions") == Dict("b" => 2)
        @test exists(filter(Juango.SessionRecord; session_key = s.key))
        # CacheDBSessionTests.test_exists_searches_cache_first
        assert_num_queries(0) do
            @test Juango.session_exists(Juango.session_engine(), s.key)
        end
        # CacheDBSessionTests.test_non_default_cache: an alias that isn't in CACHES
        configure!(SESSION_CACHE_ALIAS = "nosuch", CACHES = old_caches, SESSION_ENGINE = :cache)
        @test_throws Juango.ImproperlyConfigured Juango.save_session!(Juango.Session())
        configure!(SESSION_CACHE_ALIAS = "default")

        # SESSION_SERIALIZER: a project's own, used by the database, file and signed-cookie engines
        configure!(SESSION_SERIALIZER = DjsB64Serializer())
        sdir = mktempdir()
        for engine in (:db, :file, :signed_cookies)
            configure!(SESSION_ENGINE = engine, SESSION_FILE_PATH = sdir)
            s = Juango.Session(); s["k"] = [1, 2]; Juango.save_session!(s)
            @test Juango.load_session(s.key)["k"] == [1, 2]
            if engine === :db
                raw = get(Juango.SessionRecord; session_key = s.key).session_data
                @test raw == Juango.base64encode("{\"k\":[1,2]}") && Juango.get_decoded(get(Juango.SessionRecord; session_key = s.key)) == Dict("k" => [1, 2])
            elseif engine === :file
                @test JSON.parse(read(joinpath(sdir, "juangosess" * s.key), String))["data"] isa String
            end
        end
        # SessionTestsMixin.test_decode_serializer_exception: data the serializer can't read is an empty session
        configure!(SESSION_ENGINE = :db)
        s = Juango.Session(); s["k"] = 1; Juango.save_session!(s)
        update!(filter(Juango.SessionRecord; session_key = s.key); session_data = "not base64 json")
        @test isempty(Juango.load_session(s.key))
        configure!(SESSION_SERIALIZER = :json)
        @test Juango.session_serializer() isa Juango.JSONSessionSerializer
        @test_throws Juango.ImproperlyConfigured (configure!(SESSION_SERIALIZER = :pickle); Juango.session_serializer())
        rm(sdir; recursive = true)
    finally
        configure!(SESSION_ENGINE = :db, CACHES = old_caches, SESSION_CACHE_ALIAS = "default", SESSION_SERIALIZER = :json,
                   SESSION_FILE_PATH = nothing)
    end
end
