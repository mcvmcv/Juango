# Login lockout (django-axes, #112): after axes's tests (test_login.py: lockout by IP, by username, by both,
# cool-off, reset on success, whitelists; test_handlers.py: AccessAttempt / AccessLog / AccessFailureLog rows;
# the lockout response with a template, a URL or a callable; the reset commands).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django-axes: locking out repeated failed logins (#112)" begin
    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :AUTHENTICATION_BACKENDS, :MIDDLEWARE, :ROOT_URLCONF))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.axes"]),
               AUTHENTICATION_BACKENDS = Any[AxesBackend(), ModelBackend()],
               MIDDLEWARE = vcat(Juango.default_settings()[:MIDDLEWARE], [AxesMiddleware]),
               ROOT_URLCONF = [path("login/", Juango.LoginView(); name = "login"), path("admin/", Admin.urls())],
               AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT = false)     # (refused logins don't count: the default's below, #562)
    try
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "axes", dry_run = true, verbose = false))     # (the migrations match the models, #469)
        # (#469) 0002 changes only the state (the columns' SQL is the same): back to 0001 and forwards again, rows kept
        a0 = create(AccessAttempt; user_agent = "ua", ip_address = "10.1.2.3", username = "axe_m", http_accept = "*/*", path_info = "/",
                    get_data = "", post_data = "a=1", failures_since_start = 1)
        @test Juango.sqlmigrate("axes", "0002_model_state") == ""
        migrate(app = "axes", target = "0001_initial", verbose = false)
        migrate(app = "axes", verbose = false)
        a1 = get(AccessAttempt; id = a0.id)
        @test a1.ip_address == "10.1.2.3" && a1.post_data == "a=1" && a1.get_data == ""
        delete!(a1)
        create_user("axe_al"; password = "right-pass-1")
        create_user("axe_bo"; password = "right-pass-2")
        login_post(c, user, pw; kw...) = post(c, "/login/", Dict("username" => user, "password" => pw); kw...)
        req_from(ip; ua = "agent") = Request("POST", "/login/"; remote_addr = ip, headers = Dict("User-Agent" => ua))
        # (#376) behind a proxy (NUM_PROXIES), the address it saw, not its own; without the setting, the socket's
        behind = Request("POST", "/login/"; remote_addr = "10.0.0.1", headers = Dict("X-Forwarded-For" => "6.6.6.6, 203.0.113.5"))
        @test Juango.axes_ip(behind) == "10.0.0.1"
        override_settings(NUM_PROXIES = 1) do
            @test Juango.axes_ip(behind) == "203.0.113.5"
        end

        # by IP address (the default): three failures, then even the right password is refused, with a 429
        c = Client()
        for _ in 1:2
            @test login_post(c, "axe_al", "wrong").status == 200          # (the form again)
        end
        @test count(objects(AccessAttempt)) == 1 && only(collect(objects(AccessAttempt))).failures_since_start == 2
        r = login_post(c, "axe_al", "wrong")
        @test r.status == 429 && occursin("Account locked: too many login attempts", text(r)) && occursin("Contact an admin", text(r))
        a = only(collect(objects(AccessAttempt)))
        @test a.failures_since_start == 3 && a.ip_address == "127.0.0.1" && a.username == "axe_al" && a.path_info == "/login/"
        @test occursin("password=********************", a.post_data) && !occursin("wrong", a.post_data)
        @test login_post(c, "axe_al", "right-pass-1").status == 429
        @test login_post(Client(), "axe_bo", "right-pass-2").status == 429                  # (the same IP address)
        @test only(collect(objects(AccessAttempt))).failures_since_start == 3              # (refusals don't count again)
        @test axes_is_locked(req_from("127.0.0.1")) && !axes_is_locked(req_from("10.0.0.9"))
        @test authenticate(req_from("10.0.0.9"); username = "axe_al", password = "right-pass-1") !== nothing   # (another address)
        @test authenticate(req_from("127.0.0.1"); username = "axe_al", password = "right-pass-1") === nothing
        # the admin's login too
        r = post(Client(), "/admin/login/", Dict("username" => "axe_al", "password" => "right-pass-1"))
        @test r.status == 429
        # JSON clients get JSON
        r = post(Client(), "/login/", Dict("username" => "axe_al", "password" => "x"); headers = Dict("Accept" => "application/json"))
        @test r.status == 429 && Juango.JSON.parse(text(r))["failure_limit"] == 3
        # resetting
        io = IOBuffer(); call_command("axes_list_attempts"; stdout = io)
        @test occursin("127.0.0.1\taxe_al\t3", String(take!(io)))
        @test axes_reset(; ip = "10.1.1.1") == 0 && axes_reset(; ip = "127.0.0.1") == 1
        @test login_post(Client(), "axe_al", "right-pass-1").status == 302
        al = only(collect(filter(AccessLog; username = "axe_al")))
        @test al.logout_time === nothing && al.ip_address == "127.0.0.1"

        # by username: other users from the same address aren't locked out
        override_settings(AXES_LOCKOUT_PARAMETERS = ["username"], AXES_FAILURE_LIMIT = 2) do
            for ip in ("10.0.0.1", "10.0.0.2")
                @test authenticate(req_from(ip); username = "axe_bo", password = "nope") === nothing
            end
            @test axes_is_locked(req_from("10.0.0.3"), Dict("username" => "axe_bo"))
            @test authenticate(req_from("10.0.0.3"); username = "axe_bo", password = "right-pass-2") === nothing
            @test authenticate(req_from("10.0.0.1"); username = "axe_al", password = "right-pass-1") !== nothing
            call_command("axes_reset_username", "axe_bo"; stdout = IOBuffer())
            @test authenticate(req_from("10.0.0.3"); username = "axe_bo", password = "right-pass-2") !== nothing
        end
        axes_reset()
        # by username and address together
        override_settings(AXES_LOCKOUT_PARAMETERS = [["username", "ip_address"]], AXES_FAILURE_LIMIT = 2) do
            for _ in 1:2
                authenticate(req_from("10.0.0.5"); username = "axe_bo", password = "nope")
            end
            @test authenticate(req_from("10.0.0.5"); username = "axe_bo", password = "right-pass-2") === nothing
            @test authenticate(req_from("10.0.0.6"); username = "axe_bo", password = "right-pass-2") !== nothing
            @test authenticate(req_from("10.0.0.5"); username = "axe_al", password = "right-pass-1") !== nothing
        end
        axes_reset()
        @test_throws Juango.ImproperlyConfigured override_settings(() -> axes_is_locked(req_from("1.2.3.4")), AXES_LOCKOUT_PARAMETERS = ["shoe_size"])

        # the cool-off: old failures stop counting
        override_settings(AXES_COOLOFF_TIME = Dates.Minute(30), AXES_FAILURE_LIMIT = 2) do
            for _ in 1:2
                authenticate(req_from("10.0.0.7"); username = "axe_al", password = "nope")
            end
            @test axes_is_locked(req_from("10.0.0.7"))
            update!(objects(AccessAttempt); attempt_time = Juango.now_aware() - Dates.Hour(1))
            @test !axes_is_locked(req_from("10.0.0.7"))
            @test authenticate(req_from("10.0.0.7"); username = "axe_al", password = "right-pass-1") !== nothing
            r = Juango.axes_lockout_response(req_from("10.0.0.7"), Dict{String,Any}())
            @test r.status == 429 && occursin("Please try again later", text(r))
        end
        @test Juango.axes_cooloff() === nothing
        override_settings(AXES_COOLOFF_TIME = 2) do; @test Juango.axes_cooloff() == Dates.Millisecond(7_200_000); end
        override_settings(AXES_COOLOFF_TIME = r -> Dates.Minute(5)) do; @test Juango.axes_cooloff() == Dates.Minute(5); end
        axes_reset()

        # reset on success; the failure log; the user_locked_out signal
        seen = Ref{Any}(nothing)
        rec = (s; username = nothing, ip_address = nothing, kw...) -> (seen[] = (username, ip_address))
        connect!(user_locked_out, rec)
        try
            override_settings(AXES_RESET_ON_SUCCESS = true, AXES_ENABLE_ACCESS_FAILURE_LOG = true, AXES_FAILURE_LIMIT = 3) do
                for _ in 1:2
                    authenticate(req_from("10.0.0.8"); username = "axe_al", password = "nope")
                end
                @test authenticate(req_from("10.0.0.8"); username = "axe_al", password = "right-pass-1") !== nothing   # (authenticate alone)
                @test count(objects(AccessAttempt)) == 1                       # (only a login resets: user_logged_in)
                @test login_post(Client(), "axe_al", "right-pass-1").status == 302
                @test count(filter(AccessAttempt; ip_address = "127.0.0.1")) == 0
                @test count(objects(AccessFailureLog)) == 2 && !any(l -> l.locked_out, objects(AccessFailureLog))
                c2 = Client()
                for _ in 1:3
                    login_post(c2, "axe_bo", "nope")
                end
                @test count(filter(AccessFailureLog; locked_out = true)) == 1 && seen[] == ("axe_bo", "127.0.0.1")
            end
        finally
            disconnect!(user_locked_out, rec)
        end
        axes_reset()

        # whitelists and blacklists
        override_settings(AXES_NEVER_LOCKOUT_WHITELIST = true, AXES_IP_WHITELIST = ["10.9.9.9"], AXES_IP_BLACKLIST = ["10.6.6.6"]) do
            for _ in 1:5
                authenticate(req_from("10.9.9.9"); username = "axe_al", password = "nope")
            end
            @test !axes_is_locked(req_from("10.9.9.9")) && count(objects(AccessAttempt)) == 0
            @test authenticate(req_from("10.6.6.6"); username = "axe_al", password = "right-pass-1") === nothing
        end

        # the lockout response: a template, a URL, a callable
        for _ in 1:3
            login_post(Client(), "axe_al", "nope")
        end
        mktempdir() do dir
            write(joinpath(dir, "locked.html"), "Locked {{ username }} after {{ failure_limit }}")
            override_settings(AXES_LOCKOUT_TEMPLATE = "locked.html", TEMPLATE_DIRS = [dir]) do
                r = login_post(Client(), "axe_al", "x")
                @test r.status == 429 && text(r) == "Locked axe_al after 3"
            end
        end
        override_settings(AXES_LOCKOUT_URL = "/locked/") do
            r = login_post(Client(), "axe_al", "x")
            @test r.status == 302 && Juango.getheader(r, "Location") == "/locked/?username=axe_al"
        end
        override_settings(AXES_LOCKOUT_CALLABLE = (req, creds) -> HttpResponse("custom"; status = 403)) do
            r = login_post(Client(), "axe_al", "x")
            @test r.status == 403 && text(r) == "custom"
        end
        # turned off
        override_settings(AXES_ENABLED = false) do
            @test login_post(Client(), "axe_al", "right-pass-1").status == 302
        end
        io = IOBuffer(); call_command("axes_reset"; stdout = io)
        @test occursin("1 attempts removed.", String(take!(io)))
        io = IOBuffer(); call_command("axes_reset_ip", "10.0.0.1", "10.0.0.2"; stdout = io)
        @test occursin("No attempts found.", String(take!(io)))

        # logging out stamps the access log
        c3 = Client()
        @test login_post(c3, "axe_bo", "right-pass-2").status == 302
        get(c3, "/admin/logout/"); post(c3, "/admin/logout/")
        @test first(order_by(filter(AccessLog; username = "axe_bo"), "-attempt_time")).logout_time !== nothing
        @test Admin.is_registered(AccessAttempt) && Admin.is_registered(AccessLog) && Admin.is_registered(AccessFailureLog)
    finally
        delete!(objects(AccessAttempt)); delete!(objects(AccessLog)); delete!(objects(AccessFailureLog))
        configure!(INSTALLED_APPS = old[:INSTALLED_APPS], AUTHENTICATION_BACKENDS = something(old[:AUTHENTICATION_BACKENDS], Any[ModelBackend()]),
                   MIDDLEWARE = old[:MIDDLEWARE], ROOT_URLCONF = old[:ROOT_URLCONF], AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT = true)
    end
end

# (#562) after axes's test_helpers.py (cool-off as ISO 8601, cache keys, callable settings, the lockout response),
# test_handlers.py (the cache and dummy handlers, whitelists, AXES_ONLY_ADMIN_SITE, attempt expiration, failure-log
# limit), test_management.py (axes_reset_ip_username, axes_reset_logs, axes_reset_failure_logs) and utils' reset_request
@testset "django-axes: tiers, response options, callable settings, handlers, commands (#562)" begin
    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :AUTHENTICATION_BACKENDS, :MIDDLEWARE, :ROOT_URLCONF))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.axes"]),
               AUTHENTICATION_BACKENDS = Any[AxesBackend(), ModelBackend()],
               MIDDLEWARE = vcat(Juango.default_settings()[:MIDDLEWARE], [AxesMiddleware]),
               ROOT_URLCONF = [path("login/", Juango.LoginView(); name = "login"), path("admin/", Admin.urls())])
    try
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "axes", dry_run = true, verbose = false))
        exists(filter(Juango.get_user_model(); username = "axt_al")) || create_user("axt_al"; password = "right-pass-1")
        login_post(c, user, pw; kw...) = post(c, "/login/", Dict("username" => user, "password" => pw); kw...)
        req_from(ip; ua = "agent", method = "POST", path = "/login/") = Request(method, path; remote_addr = ip, headers = Dict("User-Agent" => ua))
        fail!(ip; user = "axt_al", kw...) = authenticate(req_from(ip; kw...); username = user, password = "nope")

        # test_iso8601
        for (d, iso) in [Day(1) + Hour(25) + Minute(42) + Second(8) => "P2DT1H42M8S", Day(7) + Second(342) => "P7DT5M42S",
                         Hour(2) + Minute(42) => "PT2H42M", Hour(20) + Second(42) => "PT20H42S", Second(300) => "PT5M",
                         Second(9005) => "PT2H30M5S", Minute(9005) => "P6DT6H5M", Day(15) => "P15D"]
            @test Juango.axes_cooloff_iso8601(Millisecond(sum(Dates.toms, d isa Dates.CompoundPeriod ? d.periods : [d]))) == iso
        end
        # test_get_cache_keys: axes-<sha256 of the IP address>
        @test Juango.axes_cache_keys(Juango.axes_client(req_from("127.0.0.1"), Dict("username" => "u"))) ==
              ["axes-" * bytes2hex(Juango.SHA.sha256("127.0.0.1"))]

        # the refused login during a lockout counts and restarts the cool-off (AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT, default on)
        c = Client()
        for _ in 1:3; login_post(c, "axt_al", "wrong"); end
        @test only(collect(objects(AccessAttempt))).failures_since_start == 3
        @test login_post(c, "axt_al", "right-pass-1").status == 429
        @test only(collect(objects(AccessAttempt))).failures_since_start == 4
        axes_reset()

        # the lockout response: status, Retry-After, CORS for XMLHttpRequest, the context, the messages
        override_settings(AXES_HTTP_RESPONSE_CODE = 403, AXES_ENABLE_RETRY_AFTER_HEADER = true, AXES_COOLOFF_TIME = Dates.Minute(30),
                          AXES_COOLOFF_MESSAGE = "Wait a while") do
            for _ in 1:3; login_post(Client(), "axt_al", "wrong"); end
            r = login_post(Client(), "axt_al", "right-pass-1")
            @test r.status == 403 && text(r) == "Wait a while" && Juango.getheader(r, "Retry-After") == "1800"
            r = login_post(Client(), "axt_al", "x"; headers = Dict("X-Requested-With" => "XMLHttpRequest"))
            j = Juango.JSON.parse(text(r))
            @test r.status == 403 && j["cooloff_time"] == "PT30M" && j["failure_limit"] == 3 && j["failure_count"] >= 3 && j["username"] == "axt_al"
            @test Juango.getheader(r, "Access-Control-Allow-Origin") == "*" && Juango.getheader(r, "Access-Control-Allow-Methods") == "POST, OPTIONS"
            override_settings(AXES_ALLOWED_CORS_ORIGINS = "https://a.example") do
                r = login_post(Client(), "axt_al", "x"; headers = Dict("X-Requested-With" => "XMLHttpRequest"))
                @test Juango.getheader(r, "Access-Control-Allow-Origin") == "https://a.example"
            end
            mktempdir() do dir
                write(joinpath(dir, "locked562.html"), "{{ cooloff_time }} {{ failure_count }}/{{ failure_limit }}")
                # (the template wins over the URL, as axes's)
                override_settings(AXES_LOCKOUT_TEMPLATE = "locked562.html", AXES_LOCKOUT_URL = "/locked/", TEMPLATE_DIRS = [dir]) do
                    r = login_post(Client(), "axt_al", "x")
                    @test r.status == 403 && occursin(r"^PT30M \d+/3$", text(r))
                end
            end
            # the three-argument AXES_LOCKOUT_CALLABLE gets the original response
            override_settings(AXES_LOCKOUT_CALLABLE = (req, resp, creds) -> HttpResponse("orig $(resp.status)"; status = 403)) do
                @test text(login_post(Client(), "axt_al", "x")) == "orig 200"
            end
        end
        override_settings(AXES_PERMALOCK_MESSAGE = "Ask an admin") do
            @test text(login_post(Client(), "axt_al", "right-pass-1")) == "Ask an admin"
        end
        axes_reset()

        # callable settings: AXES_FAILURE_LIMIT, AXES_LOCKOUT_PARAMETERS, AXES_CLIENT_IP_CALLABLE, AXES_WHITELIST_CALLABLE
        override_settings(AXES_FAILURE_LIMIT = (req, creds) -> get(creds, "username", "") == "axt_al" ? 1 : 5) do
            fail!("10.1.0.1")
            @test axes_is_locked(req_from("10.1.0.1"), Dict("username" => "axt_al"))
            @test !axes_is_locked(req_from("10.1.0.1"), Dict("username" => "someone"))
        end
        axes_reset()
        override_settings(AXES_LOCKOUT_PARAMETERS = (req, creds) -> ["username"], AXES_FAILURE_LIMIT = 2) do
            fail!("10.1.0.2"); fail!("10.1.0.3")
            @test axes_is_locked(req_from("10.1.0.4"), Dict("username" => "axt_al"))
        end
        axes_reset()
        override_settings(AXES_CLIENT_IP_CALLABLE = req -> "192.0.2.77") do
            fail!("10.1.0.5")
            @test only(collect(objects(AccessAttempt))).ip_address == "192.0.2.77"
        end
        axes_reset()
        override_settings(AXES_WHITELIST_CALLABLE = (req, creds) -> get(creds, "username", nothing) == "axt_al", AXES_FAILURE_LIMIT = 1) do
            fail!("10.1.0.6"); fail!("10.1.0.6")
            @test count(objects(AccessAttempt)) == 0 && !axes_is_locked(req_from("10.1.0.6"), Dict("username" => "axt_al"))
        end
        # AXES_NEVER_LOCKOUT_GET, AXES_ONLY_WHITELIST, AXES_ONLY_ADMIN_SITE
        override_settings(AXES_NEVER_LOCKOUT_GET = true, AXES_FAILURE_LIMIT = 1) do
            fail!("10.1.0.7"; method = "GET")
            @test count(objects(AccessAttempt)) == 0
        end
        override_settings(AXES_ONLY_WHITELIST = true, AXES_IP_WHITELIST = ["10.1.0.8"]) do
            @test axes_is_locked(req_from("10.1.0.9")) && !axes_is_locked(req_from("10.1.0.8"))
        end
        override_settings(AXES_ONLY_ADMIN_SITE = true, AXES_FAILURE_LIMIT = 1) do
            fail!("10.1.1.1")
            @test !axes_is_locked(req_from("10.1.1.1")) && axes_is_locked(req_from("10.1.1.1"; path = "/admin/login/"))
        end
        axes_reset()
        # the username: AXES_USERNAME_FORM_FIELD, else the user model's USERNAME_FIELD; truncated to the column
        override_settings(AXES_USERNAME_FORM_FIELD = "login") do
            @test Juango.axes_username(nothing, Dict("login" => "a", "username" => "b")) == "a"
            @test Juango.axes_username(nothing, Dict("username" => "b")) == "b"
        end
        @test length(Juango.axes_username(nothing, Dict("username" => "x" ^ 300))) == 255
        # sensitive parameters: password, AXES_PASSWORD_FORM_FIELD, AXES_SENSITIVE_PARAMETERS (username by default), form prefixes
        qd = Juango.QueryDict("username=bob&password=p&f-password=q&secret=s&other=o")
        override_settings(AXES_PASSWORD_FORM_FIELD = "secret") do
            t = Juango.axes_query_text(qd)
            @test occursin("username=****", t) && occursin("f-password=****", t) && occursin("secret=****", t) && occursin("other=o", t)
            @test !occursin("bob", t)
        end

        # progressive lockouts: AXES_LOCKOUT_TIERS
        override_settings(AXES_LOCKOUT_TIERS = [LockoutTier(failures = 6, cooloff = Dates.Hour(2)), LockoutTier(3, Dates.Minute(15))]) do
            @test Juango.axes_failure_limit() == 3
            @test Juango.axes_lockout_tier(2) === nothing && Juango.axes_lockout_tier(4).cooloff == Dates.Minute(15) &&
                  Juango.axes_lockout_tier(9).cooloff == Dates.Hour(2)
            for _ in 1:3; fail!("10.2.0.1"); end
            r = req_from("10.2.0.1")
            @test axes_is_locked(r) && Juango.axes_cooloff(r) == Dates.Minute(15)
            update!(objects(AccessAttempt); attempt_time = Juango.now_aware() - Dates.Minute(20))     # (the first tier has passed)
            @test !axes_is_locked(req_from("10.2.0.1"))
            for _ in 1:3; fail!("10.2.0.1"); end                                                       # (on to the second tier)
            r = req_from("10.2.0.1")
            @test axes_is_locked(r) && Juango.axes_cooloff(r) == Dates.Hour(2)
            update!(objects(AccessAttempt); attempt_time = Juango.now_aware() - Dates.Minute(20))
            @test axes_is_locked(req_from("10.2.0.1"))
            @test text(Juango.axes_lockout_response(r, Dict{String,Any}())) == "Account locked: too many login attempts. Please try again later."
        end
        axes_reset()

        # attempt expiration: each attempt's expires_at; expired ones are cleaned up and stop counting
        override_settings(AXES_USE_ATTEMPT_EXPIRATION = true, AXES_COOLOFF_TIME = Dates.Minute(10), AXES_FAILURE_LIMIT = 2) do
            fail!("10.3.0.1"); fail!("10.3.0.1")
            a = only(collect(objects(AccessAttempt)))
            e = get(AccessAttemptExpiration; access_attempt_id = a.id)
            @test Juango.axes_time(e.expires_at) > Juango.now_aware() + Dates.Minute(9)
            @test axes_is_locked(req_from("10.3.0.1"))
            update!(objects(AccessAttemptExpiration); expires_at = Juango.now_aware() - Dates.Minute(1))
            @test !axes_is_locked(req_from("10.3.0.1"))
            fail!("10.3.0.2")                                                       # (cleans the expired attempt up)
            @test count(filter(AccessAttempt; ip_address = "10.3.0.1")) == 0 && count(objects(AccessAttemptExpiration)) == 1
        end
        axes_reset()

        # the cache handler (nothing in the database) and the dummy handler
        override_settings(AXES_HANDLER = "cache", AXES_COOLOFF_TIME = Dates.Minute(5), AXES_FAILURE_LIMIT = 2) do
            fail!("10.4.0.1"); fail!("10.4.0.1")
            @test count(objects(AccessAttempt)) == 0 && axes_is_locked(req_from("10.4.0.1")) && !axes_is_locked(req_from("10.4.0.2"))
            @test Juango.axes_handler() isa AxesCacheHandler
            @test axes_reset(; ip = "10.4.0.1") == 1 && !axes_is_locked(req_from("10.4.0.1"))
            @test_throws ArgumentError axes_reset()
        end
        override_settings(AXES_HANDLER = AxesDummyHandler(), AXES_FAILURE_LIMIT = 1) do
            fail!("10.4.0.3")
            @test count(objects(AccessAttempt)) == 0 && !axes_is_locked(req_from("10.4.0.3")) && axes_reset() == 0
        end
        @test_throws Juango.ImproperlyConfigured override_settings(Juango.axes_handler, AXES_HANDLER = "nonsense")

        # reset_request: the client's IP address and ?username=, as far as the lockout parameters use them
        fail!("10.5.0.1"); fail!("10.5.0.2")
        @test axes_reset_request(Request("GET", "/?username=axt_al"; remote_addr = "10.5.0.1")) == 1
        override_settings(AXES_LOCKOUT_PARAMETERS = ["username"]) do
            @test axes_reset_request(Request("GET", "/"; remote_addr = "10.5.0.2")) == 0          # (no username given)
            @test axes_reset_request(Request("GET", "/?username=axt_al"; remote_addr = "10.9.9.9")) == 1
        end
        @test axes_reset(; ip = "10.6.0.1", username = "axt_al", ip_or_username = true) == 0

        # the failure log keeps AXES_ACCESS_FAILURE_LOG_PER_USER_LIMIT rows per user
        override_settings(AXES_ENABLE_ACCESS_FAILURE_LOG = true, AXES_ACCESS_FAILURE_LOG_PER_USER_LIMIT = 2, AXES_FAILURE_LIMIT = 100) do
            for _ in 1:4; fail!("10.7.0.1"); end
            @test count(filter(AccessFailureLog; username = "axt_al")) == 2
        end
        # commands: axes_reset_ip_username, axes_reset_logs and axes_reset_failure_logs (--age in days)
        fail!("10.8.0.1")
        io = IOBuffer(); call_command("axes_reset_ip_username", "10.8.0.1", "axt_al"; stdout = io)
        @test occursin("1 attempts removed.", String(take!(io)))
        update!(objects(AccessFailureLog); attempt_time = Juango.now_aware() - Dates.Day(40))
        io = IOBuffer(); call_command("axes_reset_failure_logs"; stdout = io)
        @test occursin("2 logs removed.", String(take!(io)))
        create(AccessLog; username = "x", ip_address = "1.1.1.1", user_agent = "u", http_accept = "*/*", path_info = "/")
        io = IOBuffer(); call_command("axes_reset_logs", "--age", "1"; stdout = io)
        @test occursin("No logs found.", String(take!(io)))
        io = IOBuffer(); call_command("axes_reset_logs", "--age", "0"; stdout = io)
        @test occursin("logs removed.", String(take!(io)))
    finally
        delete!(objects(AccessAttempt)); delete!(objects(AccessLog)); delete!(objects(AccessFailureLog))
        configure!(INSTALLED_APPS = old[:INSTALLED_APPS], AUTHENTICATION_BACKENDS = something(old[:AUTHENTICATION_BACKENDS], Any[ModelBackend()]),
                   MIDDLEWARE = old[:MIDDLEWARE], ROOT_URLCONF = old[:ROOT_URLCONF])
    end
end
