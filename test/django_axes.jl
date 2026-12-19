# Login lockout (django-axes, #112): after axes's tests (test_login.py: lockout by IP, by username, by both,
# cool-off, reset on success, whitelists; test_handlers.py: AccessAttempt / AccessLog / AccessFailureLog rows;
# the lockout response with a template, a URL or a callable; the reset commands).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django-axes: locking out repeated failed logins (#112)" begin
    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :AUTHENTICATION_BACKENDS, :MIDDLEWARE, :ROOT_URLCONF))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.axes"]),
               AUTHENTICATION_BACKENDS = Any[AxesBackend(), ModelBackend()],
               MIDDLEWARE = vcat(Juango.default_settings()[:MIDDLEWARE], [AxesMiddleware]),
               ROOT_URLCONF = [path("login/", Juango.LoginView(); name = "login"), path("admin/", Admin.urls())])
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
                   MIDDLEWARE = old[:MIDDLEWARE], ROOT_URLCONF = old[:ROOT_URLCONF])
    end
end
