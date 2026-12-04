# Rate limiting views (django-ratelimit, #112): after django-ratelimit's tests (RateParsingTests, RatelimitTests:
# keys, methods, block, groups, callable rates and keys, is_ratelimited / get_usage, the IP masks,
# RATELIMIT_ENABLE, failing open or closed, the middleware's RATELIMIT_VIEW).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

struct RLTooMany <: Exception end

@testset "django-ratelimit: limiting views (#112)" begin
    rate = Juango.ratelimit_rate
    @test rate("100/s") == (100, 1) && rate("100/10s") == (100, 10) && rate("100/m") == (100, 60) && rate("400/10m") == (400, 600)
    @test rate("600/h") == (600, 3600) && rate("800/d") == (800, 86400) && rate("5/min") == (5, 60) && rate((3, 7)) == (3, 7)
    @test rate(nothing) == (nothing, nothing)
    @test_throws Juango.ImproperlyConfigured rate("five per minute")

    cache_clear()
    function rq(method = "GET", path = "/"; ip = "10.0.0.1", headers = Dict{String,String}(), user = AnonymousUser(), data = nothing)
        qs = data === nothing ? "" : join((k * "=" * v for (k, v) in data), "&")
        h = Dict{String,String}(headers)
        method == "POST" && (h["Content-Type"] = "application/x-www-form-urlencoded")
        r = Request(method, method == "POST" || isempty(qs) ? path : path * "?" * qs; remote_addr = ip, headers = h, body = method == "POST" ? qs : "")
        r.user = user
        r
    end
    ok(req; kw...) = HttpResponse("ok")

    # (rates per hour: a window may end mid-test, and one per minute would make that likely)
    # by IP: the sixth request in the hour is refused; another address isn't
    v = ratelimit(ok; key = "ip", rate = "5/h", group = "t.ip")
    @test all(_ -> text(v(rq())) == "ok", 1:5)
    @test_throws Ratelimited v(rq())
    @test text(v(rq(; ip = "10.0.0.2"))) == "ok"
    # block = false: the view runs and sees req.meta[:limited]
    seen = Ref{Any}(nothing)
    nb = ratelimit((req; kw...) -> (seen[] = get(req.meta, :limited, false); HttpResponse("ok")); key = "ip", rate = "1/h", group = "t.nb", block = false)
    nb(rq()); @test seen[] == false
    nb(rq()); @test seen[] == true
    # methods: only POSTs count; UNSAFE
    vp = ratelimit(ok; key = "ip", rate = "1/h", method = "POST", group = "t.post")
    @test text(vp(rq("GET"))) == "ok" && text(vp(rq("GET"))) == "ok" && text(vp(rq("POST"))) == "ok"
    @test_throws Ratelimited vp(rq("POST"))
    vu = ratelimit(ok; key = "ip", rate = "1/h", method = Juango.UNSAFE, group = "t.unsafe")
    vu(rq("PUT")); @test_throws Ratelimited vu(rq("DELETE"))
    @test text(vu(rq("GET"))) == "ok"
    # keys: a header, GET and POST parameters (no value: no limit), the user, a function
    vh = ratelimit(ok; key = "header:x-api-key", rate = "1/h", group = "t.hdr")
    vh(rq(; headers = Dict("X-Api-Key" => "a"))); @test_throws Ratelimited vh(rq(; headers = Dict("X-Api-Key" => "a")))
    @test text(vh(rq(; headers = Dict("X-Api-Key" => "b")))) == "ok" && text(vh(rq())) == "ok" && text(vh(rq())) == "ok"
    vg = ratelimit(ok; key = "get:q", rate = "1/h", group = "t.get")
    vg(rq(; data = Dict("q" => "x"))); @test_throws Ratelimited vg(rq(; data = Dict("q" => "x")))
    vpo = ratelimit(ok; key = "post:username", rate = "1/h", group = "t.postkey")
    vpo(rq("POST"; data = Dict("username" => "al"))); @test_throws Ratelimited vpo(rq("POST"; data = Dict("username" => "al")))
    @test text(vpo(rq("POST"; data = Dict("username" => "bo")))) == "ok"
    u1 = create_user("rl_al"; password = "x"); u2 = create_user("rl_bo"; password = "x")
    vus = ratelimit(ok; key = "user", rate = "1/h", group = "t.user")
    vus(rq(; user = u1)); @test_throws Ratelimited vus(rq(; user = u1))
    @test text(vus(rq(; user = u2))) == "ok" && text(vus(rq())) == "ok" && text(vus(rq())) == "ok"   # (anonymous: no key)
    vuo = ratelimit(ok; key = "user_or_ip", rate = "1/h", group = "t.uoi")
    vuo(rq(; user = u1, ip = "10.1.1.1")); @test text(vuo(rq(; ip = "10.1.1.1"))) == "ok"
    @test_throws Ratelimited vuo(rq(; ip = "10.1.1.1"))
    vf = ratelimit(ok; key = (g, r) -> r.path, rate = "1/h", group = "t.fn")
    vf(rq("GET", "/a/")); @test_throws Ratelimited vf(rq("GET", "/a/"))
    @test text(vf(rq("GET", "/b/"))) == "ok"
    @test_throws Juango.ImproperlyConfigured ratelimit(ok; key = "shoe_size", rate = "1/h", group = "t.bad")(rq())
    # callable rates: per user, or no limit at all
    vr = ratelimit(ok; key = "ip", rate = (g, r) -> is_authenticated(r.user) ? nothing : "1/h", group = "t.rate")
    vr(rq(; ip = "10.2.2.2")); @test_throws Ratelimited vr(rq(; ip = "10.2.2.2"))
    @test all(_ -> text(vr(rq(; ip = "10.2.2.2", user = u1))) == "ok", 1:3)
    @test text(ratelimit(ok; key = "ip", rate = nothing, group = "t.none")(rq())) == "ok"
    # groups share their counts; without one, each view has its own
    a = ratelimit(ok; key = "ip", rate = "1/h", group = "shared"); b = ratelimit((r; kw...) -> HttpResponse("b"); key = "ip", rate = "1/h", group = "shared")
    a(rq(; ip = "10.3.3.3")); @test_throws Ratelimited b(rq(; ip = "10.3.3.3"))
    a2 = ratelimit(ok; key = "ip", rate = "1/h"); b2 = ratelimit((r; kw...) -> HttpResponse("b"); key = "ip", rate = "1/h")
    a2(rq(; ip = "10.4.4.4")); @test text(b2(rq(; ip = "10.4.4.4"))) == "b"
    # is_ratelimited and get_usage
    r = rq(; ip = "10.5.5.5")
    @test !is_ratelimited(r; group = "g", key = "ip", rate = "2/h", increment = true)
    @test !is_ratelimited(r; group = "g", key = "ip", rate = "2/h", increment = true)
    @test !is_ratelimited(r; group = "g", key = "ip", rate = "2/h")                       # (not counted)
    @test is_ratelimited(r; group = "g", key = "ip", rate = "2/h", increment = true) && r.meta[:limited] == true
    u = get_usage(r; group = "g", key = "ip", rate = "2/h")
    @test u.count == 3 && u.limit == 2 && u.should_limit && 0 <= u.time_left <= 3600
    @test get_usage(r; group = "g", key = "ip", rate = "2/h", method = "POST") === nothing
    @test get_usage(r; group = "g", key = "ip", rate = nothing) === nothing
    @test_throws ArgumentError get_usage(r; key = "ip", rate = "1/h")
    @test Juango.rl_window("x", 1, 1000) == 1000
    w = Juango.rl_window("abc", 60, 1000)
    @test 1000 <= w < 1060 && Juango.rl_window("abc", 60, 1001) == w        # (the same window a second later)
    # IP masks: a whole IPv6 /64 counts as one client by default
    @test Juango.rl_ip(rq(; ip = "192.168.1.77")) == "192.168.1.77"
    @test Juango.rl_ip(rq(; ip = "2001:db8:1:2:aaaa::1")) == "2001:db8:1:2::/64"
    override_settings(RATELIMIT_IPV4_MASK = 24, RATELIMIT_IPV6_MASK = 128) do
        @test Juango.rl_ip(rq(; ip = "192.168.1.77")) == "192.168.1.0/24"
        @test Juango.rl_ip(rq(; ip = "2001:db8::1")) == "2001:db8::1"
    end
    v6 = ratelimit(ok; key = "ip", rate = "1/h", group = "t.v6")
    v6(rq(; ip = "2001:db8:9:9::1")); @test_throws Ratelimited v6(rq(; ip = "2001:db8:9:9::2"))
    override_settings(RATELIMIT_IP_META_KEY = "x-real-ip") do
        @test Juango.rl_ip(rq(; headers = Dict("X-Real-IP" => "1.2.3.4"))) == "1.2.3.4"
        @test_throws Juango.ImproperlyConfigured Juango.rl_ip(rq(; headers = Dict("X-Real-IP" => "not-an-ip")))
    end
    # (#383) of a list, the last entry: the one the nearest proxy added (those to its left are the client's to write)
    override_settings(RATELIMIT_IP_META_KEY = r -> header(r, "x-forwarded-for")) do
        @test Juango.rl_ip(rq(; headers = Dict("X-Forwarded-For" => "5.6.7.8, 10.0.0.1"))) == "10.0.0.1"
    end
    # NUM_PROXIES (client_ip): the n-th entry from the right; the socket's address without it or without the header
    @test Juango.rl_ip(rq(; ip = "10.0.0.9", headers = Dict("X-Forwarded-For" => "5.6.7.8"))) == "10.0.0.9"
    override_settings(NUM_PROXIES = 1) do
        @test Juango.rl_ip(rq(; ip = "10.0.0.9", headers = Dict("X-Forwarded-For" => "6.6.6.6, 5.6.7.8"))) == "5.6.7.8"
        @test Juango.rl_ip(rq(; ip = "10.0.0.9")) == "10.0.0.9"
    end
    override_settings(NUM_PROXIES = 2) do
        @test Juango.rl_ip(rq(; ip = "10.0.0.9", headers = Dict("X-Forwarded-For" => "6.6.6.6, 5.6.7.8, 10.0.0.2"))) == "5.6.7.8"
        @test Juango.rl_ip(rq(; ip = "10.0.0.9", headers = Dict("X-Forwarded-For" => "5.6.7.8"))) == "5.6.7.8"
    end
    # turned off; a cache that fails (closed by default, open with RATELIMIT_FAIL_OPEN)
    override_settings(RATELIMIT_ENABLE = false) do
        @test all(_ -> text(v(rq())) == "ok", 1:3)
    end
    override_settings(RATELIMIT_USE_CACHE = "no-such-cache") do
        @test_logs (:warn, r"the cache failed") match_mode = :any (@test_throws Ratelimited ratelimit(ok; key = "ip", rate = "5/h", group = "t.fail")(rq()))
        override_settings(RATELIMIT_FAIL_OPEN = true) do
            @test text(ratelimit(ok; key = "ip", rate = "5/h", group = "t.fail")(rq())) == "ok"
        end
    end
    # another exception
    override_settings(RATELIMIT_EXCEPTION_CLASS = RLTooMany) do
        @test_throws RLTooMany ratelimit(ok; key = "ip", rate = (0, 3600), group = "t.exc")(rq())   # (0: the first is refused; a settings change starts the cache afresh)
    end

    # through the handler: a 403, or RatelimitMiddleware's RATELIMIT_VIEW
    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE))
    try
        configure!(ROOT_URLCONF = [path("hit/", ratelimit(ok; key = "ip", rate = "2/h", group = "t.http")),
                                   path("never/", ratelimit(ok; key = "ip", rate = (0, 3600), group = "t.never"))])
        c = Client()
        @test get(c, "/hit/").status == 200 && get(c, "/hit/").status == 200 && get(c, "/hit/").status == 403
        configure!(MIDDLEWARE = vcat(Juango.default_settings()[:MIDDLEWARE], [RatelimitMiddleware]))
        override_settings(RATELIMIT_VIEW = (req, e) -> HttpResponse("slow down"; status = 429)) do
            r = get(c, "/never/")
            @test r.status == 429 && text(r) == "slow down"
        end
        @test_throws Juango.ImproperlyConfigured get(Client(; raise_request_exception = true), "/never/")
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE])
        cache_clear()
    end
end
