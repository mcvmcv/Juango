# Two-factor authentication (django-otp, #112): after django-otp's tests (test_oath: the RFC 4226 / RFC 6238
# vectors; plugins/otp_totp, otp_hotp, otp_static, otp_email: verifying, drift, replays, throttling, challenges,
# config_url; tests for the forms, the login view, otp_required, the admin site and addstatictoken).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django-otp: one-time passwords (#112)" begin
    # RFC 4226 appendix D and RFC 6238 appendix B
    key = Vector{UInt8}(codeunits("12345678901234567890"))
    @test [hotp(key, c) for c in 0:9] == [755224, 287082, 359152, 969429, 338314, 254676, 287922, 162583, 399871, 520489]
    @test hotp(bytes2hex(key), 1) == 287082
    @test [totp(key; t = t, digits = 8) for t in (59, 1111111109, 1111111111, 1234567890, 2000000000, 20000000000)] ==
          [94287082, 7081804, 14050471, 89005924, 69279037, 65353130]
    @test Juango.format_token(7081804, 8) == "07081804"
    @test Juango.b32encode(key) == "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    @test Juango.b32encode(UInt8[0xff]) == "74" && Juango.b32encode(UInt8[]) == ""

    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :MIDDLEWARE, :ROOT_URLCONF, :LOGIN_URL, :EMAIL_BACKEND))
    secret(req; kw...) = HttpResponse("secret")
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.otp"]),
               MIDDLEWARE = vcat(Juango.default_settings()[:MIDDLEWARE], [OTPMiddleware]), LOGIN_URL = "/login/", EMAIL_BACKEND = :locmem,
               ROOT_URLCONF = [path("login/", OTPLoginView(); name = "login"), path("secret/", otp_required(secret)),
                               path("maybe/", otp_required(secret; if_configured = true)),
                               path("plain/", Juango.LoginView()), path("admin/", Admin.urls())])
    try
        migrate(verbose = false)
        reloaded(x) = (refresh!(x); x)
        @test isempty(Juango.makemigrations(app = "otp", dry_run = true, verbose = false))     # (the migration matches the models)
        al = create_user("otp_al"; password = "pw-al", email = "al@example.com")
        bo = create_user("otp_bo"; password = "pw-bo", email = "bo@example.com")

        # TOTP: now, a step either side, but not twice, and not further away
        d = create(TOTPDevice; user = al, name = "phone")
        @test length(d.key) == 40 && d.step == 30 && d.digits == 6 && d.last_t == -1
        tok(off = 0) = totp(hex2bytes(d.key); t = time() + 30 * off)        # (d's key now: it changes below)
        t_now = tok()                                               # (one token: computed twice, a 30 s step can pass between)
        @test verify_token!(d, t_now)
        @test !verify_token!(d, t_now)                              # (a replay)
        d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
        t0 = time()
        @test verify_token!(d, Juango.format_token(tok(1)))         # (a string; the app's clock a step ahead)
        @test d.drift == 1
        d = reloaded(d)
        @test d.drift == 1 && d.last_t in (Juango.totp_t(t0; drift = 1), Juango.totp_t(time(); drift = 1))   # (a step may end meanwhile)
        d.last_t = -1; d.drift = 0; save!(d)
        @test !verify_token!(d, tok(3)) && !verify_token!(d, "abc")
        # throttling: a failure, then even the right token waits (1 s, then 2 s, ...)
        d = reloaded(d)
        @test d.throttling_failure_count == 1                        # (refused while throttled: not another failure)
        @test verify_is_allowed(d)[1] == false && verify_is_allowed(d)[2][:failure_count] == 1
        @test !verify_token!(d, tok())
        d.throttling_failure_timestamp = Juango.timezone_now() - Dates.Second(10); save!(d)
        @test verify_is_allowed(d)[1] && verify_token!(d, tok())
        @test reloaded(d).throttling_failure_count == 0
        override_settings(OTP_TOTP_THROTTLE_FACTOR = 0) do
            d.last_t = -1; save!(d)
            @test !verify_token!(d, "000000x") && verify_is_allowed(d)[1] && verify_token!(d, tok())
        end
        override_settings(OTP_TOTP_SYNC = false) do
            d2 = create(TOTPDevice; user = bo, name = "nosync")
            @test verify_token!(d2, totp(hex2bytes(d2.key); t = time() - 30)) && d2.drift == 0
            delete!(d2)
        end
        # 8 digits and another step
        d8 = create(TOTPDevice; user = bo, name = "eight", digits = 8, step = 60)
        @test verify_token!(d8, totp(hex2bytes(d8.key); step = 60, digits = 8))
        delete!(d8)
        # config_url
        d.key = bytes2hex(key); save!(d)
        @test config_url(d) == "otpauth://totp/otp_al?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA1&digits=6&period=30"
        override_settings(OTP_TOTP_ISSUER = "Acme: Labs") do
            @test config_url(d) == "otpauth://totp/Acme%20Labs%3Aotp_al?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA1&digits=6&period=30&issuer=Acme%20Labs"
        end
        override_settings(OTP_TOTP_ISSUER = dev -> "Site-" * dev.name) do
            @test endswith(config_url(d), "&issuer=Site-phone")
        end

        # HOTP: the next few counters
        h = create(HOTPDevice; user = bo, name = "fob", key = bytes2hex(key))
        @test verify_token!(h, 755224) && h.counter == 1
        @test !verify_token!(h, 755224)                             # (used)
        h.throttling_failure_count = 0; h.throttling_failure_timestamp = nothing; save!(h)
        @test verify_token!(h, 254676) && reloaded(h).counter == 6       # (counter 5: four skipped)
        @test !verify_token!(reloaded(h), hotp(key, 12))                  # (beyond the tolerance)
        @test occursin("otpauth://hotp/otp_bo?secret=", config_url(h)) && occursin("counter=6", config_url(h))

        # static tokens: each works once
        s = create(StaticDevice; user = bo, name = "backup")
        create(StaticToken; device = s, token = "abcd1234")
        @test verify_token!(s, "abcd1234") && !verify_token!(s, "abcd1234")
        t = add_static_token!(bo)
        @test length(t) == 8 && occursin(r"^[a-z2-7]{8}$", t) && count(filter(StaticToken; device = s)) == 1
        io = IOBuffer(); call_command("addstatictoken", "otp_bo", "-t", "fixed123"; stdout = io)
        @test strip(String(take!(io))) == "fixed123" && count(filter(StaticToken; device = s)) == 2
        @test_throws Juango.CommandError call_command("addstatictoken", "otp_no_such_user"; stdout = IOBuffer())

        # email: a challenge sends a code, valid once and for OTP_EMAIL_TOKEN_VALIDITY
        e = create(EmailDevice; user = bo, name = "mail")
        empty!(Juango.outbox)
        @test generate_challenge!(e) == "sent by email"
        m = only(Juango.outbox)
        @test m.to == ["bo@example.com"] && m.subject == "OTP token" && strip(m.body) == e.token && length(e.token) == 6
        @test verify_token!(e, strip(m.body)) && e.token === nothing && !verify_token!(e, strip(m.body))
        e.email = "other@example.com"; e.throttling_failure_count = 0; e.throttling_failure_timestamp = nothing; save!(e)
        override_settings(OTP_EMAIL_BODY_TEMPLATE = "Your code: {{ token }}", OTP_EMAIL_SUBJECT = "Code") do
            generate_challenge!(e)
        end
        m = last(Juango.outbox)
        @test m.to == ["other@example.com"] && m.subject == "Code" && m.body == "Your code: " * e.token
        e.valid_until = Juango.timezone_now() - Dates.Second(1); save!(e)
        @test !verify_token!(e, e.token)
        @test generate_challenge!(d) === nothing

        # a user's devices; persistent ids; match_token
        e.throttling_failure_count = 0; e.throttling_failure_timestamp = nothing; e.confirmed = false; save!(e)
        # (the static device is throttled for a second by the refused reuse above: on a fast machine that's still now)
        s = reloaded(s); s.throttling_failure_count = 0; s.throttling_failure_timestamp = nothing; save!(s)
        @test [typeof(x) for x in devices_for_user(bo)] == [HOTPDevice, StaticDevice]
        @test length(devices_for_user(bo; confirmed = nothing)) == 3 && length(devices_for_user(bo; confirmed = false)) == 1
        @test user_has_device(al) && !user_has_device(create_user("otp_cy"; password = "pw-cy")) && !user_has_device(AnonymousUser())
        @test persistent_id(s) == "otp.staticdevice/$(s.id)" && device_from_persistent_id(persistent_id(s)).id == s.id
        @test device_from_persistent_id(persistent_id(e)) !== nothing && device_from_persistent_id(persistent_id(e); for_verify = true) === nothing
        @test device_from_persistent_id("otp.nodevice/1") === nothing && device_from_persistent_id("junk") === nothing
        @test match_token(bo, "fixed123").id == s.id && match_token(bo, "fixed123") === nothing

        # logging in: username, password and token; then otp_required lets the request through
        c = Client()
        @test get(c, "/secret/").status == 302 && Juango.getheader(get(c, "/secret/"), "Location") == "/login/?next=/secret/"
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "pw-al"))
        @test r.status == 200 && occursin("Please enter your OTP token.", text(r))
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_token" => "000000"))
        @test r.status == 200 && occursin("Invalid token. Please make sure you have entered it correctly.", text(r))
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "wrong", "otp_token" => "000000"))
        @test r.status == 200 && occursin("Please enter a correct username and password", text(r))
        d = reloaded(d); d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; d.last_t = -1; save!(d)
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_token" => Juango.format_token(tok()), "next" => "/secret/"))
        @test r.status == 302 && Juango.getheader(r, "Location") == "/secret/"
        @test text(get(c, "/secret/")) == "secret"
        # a chosen device, a device that isn't theirs, a challenge
        c2 = Client()
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_device" => persistent_id(d), "otp_token" => "123456"))
        @test occursin("Invalid device. Please select a device.", text(r))
        e.confirmed = true; save!(e); empty!(Juango.outbox)
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_challenge" => "1"))
        @test r.status == 200 && occursin("OTP Challenge: sent by email", text(r)) && length(Juango.outbox) == 1
        code = strip(only(Juango.outbox).body)
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_device" => persistent_id(e), "otp_token" => code))
        @test r.status == 302 && text(get(c2, "/secret/")) == "secret"
        # throttled: the message says so
        e = reloaded(e); e.throttling_failure_count = 3; e.throttling_failure_timestamp = Juango.timezone_now(); save!(e)
        r = post(Client(), "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_device" => persistent_id(e), "otp_token" => "1"))
        @test occursin("Verification temporarily disabled because of 3 failed attempts, please try again soon.", text(r))
        # logged in with a password only: the token form, then verified
        c3 = Client()
        @test post(c3, "/plain/", Dict("username" => "otp_al", "password" => "pw-al")).status == 302
        @test get(c3, "/secret/").status == 302 && text(get(c3, "/maybe/")) != "secret"
        r = get(c3, "/login/")
        @test occursin("otp_token", text(r)) && !occursin("name=\"password\"", text(r))
        d = reloaded(d); d.last_t = -1; d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
        @test post(c3, "/login/", Dict("otp_token" => "999999x")).status == 200
        d = reloaded(d); d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
        @test post(c3, "/login/", Dict("otp_token" => Juango.format_token(tok()))).status == 302
        @test text(get(c3, "/secret/")) == "secret"
        # if_configured: a user without a device gets through
        c4 = Client()
        post(c4, "/plain/", Dict("username" => "otp_cy", "password" => "pw-cy"))
        @test text(get(c4, "/maybe/")) == "secret" && get(c4, "/secret/").status == 302
        # (#380) with two backends, the token step of a user already logged in keeps the session's backend (not a 500)
        override_settings(AUTHENTICATION_BACKENDS = Any[ModelBackend(), AllowAllUsersModelBackend()]) do
            c5 = Client()
            @test post(c5, "/plain/", Dict("username" => "otp_al", "password" => "pw-al")).status == 302
            d = reloaded(d); d.last_t = -1; d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
            @test post(c5, "/login/", Dict("otp_token" => Juango.format_token(tok()))).status == 302
            @test text(get(c5, "/secret/")) == "secret"
        end
        # logging out forgets the device; a device that's removed is forgotten too
        post(c, "/admin/logout/")
        @test get(c, "/secret/").status == 302
        delete!(objects(EmailDevice))
        @test get(c2, "/secret/").status == 302
        # the request: is_verified, otp_device, otp_login!
        req = Request("GET", "/"); req.user = AnonymousUser()
        @test !is_verified(req) && otp_device(req) === nothing

        # the admin site wants a second factor
        al.is_staff = true; al.is_superuser = true; save!(al)
        st = Admin.site
        prev_perm, prev_form = st.has_permission, st.login_form
        try
            otp_admin!()
            ca = Client()
            r = get(ca, "/admin/login/")
            @test occursin("name=\"otp_token\"", text(r)) && occursin("name=\"otp_device\"", text(r))
            r = post(ca, "/admin/login/", Dict("username" => "otp_al", "password" => "pw-al"))
            @test r.status == 200 && occursin("Please enter your OTP token.", text(r))
            @test get(ca, "/admin/").status == 302
            d = reloaded(d); d.last_t = -1; d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
            r = post(ca, "/admin/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_token" => Juango.format_token(tok())))
            @test r.status == 302 && get(ca, "/admin/").status == 200
            # logged in without the token: no admin
            cb = Client()
            post(cb, "/plain/", Dict("username" => "otp_al", "password" => "pw-al"))
            @test get(cb, "/admin/").status == 302
            @test Admin.is_registered(TOTPDevice) && Admin.is_registered(StaticDevice) && Admin.is_registered(EmailDevice)
            r = get(ca, "/admin/otp/staticdevice/$(s.id)/change/")
            @test r.status == 200 && occursin(t, text(r)) && !occursin("fixed123", text(r))      # (the tokens left, inline)
        finally
            st.has_permission, st.login_form = prev_perm, prev_form
        end
        # the plain admin still logs in with a password
        r = post(Client(), "/admin/login/", Dict("username" => "otp_al", "password" => "pw-al"))
        @test r.status == 302
        # OTPLoginView is sensitive_post_parameters() as Django's LoginView: a non-DEBUG error report leaves out the
        # password and the token (built: the report's source excerpts mustn't hold them)
        pw, token = join(["pw", "otp", "secret"], "-"), join(["98", "76", "54"])
        req = Juango.post(Juango.RequestFactory(), "/login/", Dict{String,Any}("username" => "otp_al", "password" => pw, "otp_token" => token))
        req.resolver_match.view(req)
        @test req.sensitive_post_parameters === :all
        override_settings(DEBUG = false) do
            report = Juango.get_traceback_text(Juango.ExceptionReporter(req, ErrorException("boom"), backtrace(); is_email = true))
            @test occursin("otp_token", report) && !occursin(pw, report) && !occursin(token, report)
        end
    finally
        for M in (StaticToken, StaticDevice, TOTPDevice, HOTPDevice, EmailDevice)
            delete!(objects(M))
        end
        configure!(INSTALLED_APPS = old[:INSTALLED_APPS], MIDDLEWARE = old[:MIDDLEWARE], ROOT_URLCONF = old[:ROOT_URLCONF], LOGIN_URL = old[:LOGIN_URL], EMAIL_BACKEND = old[:EMAIL_BACKEND])
    end
end
