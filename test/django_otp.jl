# Two-factor authentication (django-otp, #112): after django-otp's tests (test_oath: the RFC 4226 / RFC 6238
# vectors; plugins/otp_totp, otp_hotp, otp_static, otp_email: verifying, drift, replays, throttling, challenges,
# config_url; tests for the forms, the login view, otp_required, the admin site and addstatictoken).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

# a device type of one's own (#569): a side channel (token, valid_until), throttling, a cooldown and timestamps
@model struct OtpSmsDevice
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE)
    name = CharField(max_length = 64)
    confirmed = BooleanField(default = true)
    number = CharField(max_length = 20)
    token = CharField(max_length = 16, null = true, blank = true)
    valid_until = DateTimeField(null = true, blank = true)
    throttling_failure_timestamp = DateTimeField(null = true, blank = true, default = nothing)
    throttling_failure_count = PositiveIntegerField(default = 0)
    last_generated_timestamp = DateTimeField(null = true, blank = true)
    created_at = DateTimeField(null = true, blank = true, auto_now_add = true)
    last_used_at = DateTimeField(null = true, blank = true)
    Meta(table = "otp_sms_device", app_label = "otpsms")
end
const OTP_SMS_SENT = Pair{String,String}[]
Juango.otp_cooldown_duration(::OtpSmsDevice) = 30
Juango.otp_throttle_factor(::OtpSmsDevice) = 2
function Juango.generate_challenge!(d::OtpSmsDevice)
    generate_is_allowed(d)[1] || return "wait"
    d.last_generated_timestamp = Juango.timezone_now()
    generate_token!(d; length = 4, valid_secs = 60)
    push!(OTP_SMS_SENT, d.number => d.token)
    "sent by SMS"
end
@model struct OtpPinDevice                    # (no mixins: a fixed PIN)
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE)
    name = CharField(max_length = 64)
    confirmed = BooleanField(default = true)
    pin = CharField(max_length = 8)
    Meta(table = "otp_pin_device", app_label = "otpsms")
end
Juango.otp_check!(d::OtpPinDevice, token) = strip(string(token)) == d.pin
redirect_stdout(devnull) do
    Juango.sync_models!([OtpSmsDevice, OtpPinDevice]); append!(PORT_MODELS, [OtpSmsDevice, OtpPinDevice])
end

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
        # (#588) the password right: the device select offers al's one device, and the password stays in its input
        @test occursin("<option value=\"$(persistent_id(d))\"", text(r)) && occursin("value=\"pw-al\"", text(r))
        # (#588) a token with no device chosen is refused: no guessing among the devices (django-otp #186)
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_token" => "000000"))
        @test r.status == 200 && occursin("Please select a device.", text(r))
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_device" => persistent_id(d), "otp_token" => "000000"))
        @test r.status == 200 && occursin("Invalid token. Please make sure you have entered it correctly.", text(r))
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "wrong", "otp_token" => "000000"))
        @test r.status == 200 && occursin("Please enter a correct username and password", text(r))
        d = reloaded(d); d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; d.last_t = -1; save!(d)
        r = post(c, "/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_device" => persistent_id(d), "otp_token" => Juango.format_token(tok()), "next" => "/secret/"))
        @test r.status == 302 && Juango.getheader(r, "Location") == "/secret/"
        @test text(get(c, "/secret/")) == "secret"
        # a chosen device, a device that isn't theirs, a challenge
        c2 = Client()
        # (a device that isn't the user's is no device, as django-otp's _chosen_device)
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_device" => persistent_id(d), "otp_token" => "123456"))
        @test occursin("Please select a device.", text(r)) && reloaded(d).throttling_failure_count == 0
        e.confirmed = true; e.last_generated_timestamp = nothing; save!(e); empty!(Juango.outbox)      # (no cooldown left from above, #569)
        # (#588) the challenge button: the chosen device sends a token; with none chosen, or one that can't, nothing is sent
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_challenge" => "1"))
        @test r.status == 200 && occursin("The selected OTP device is not interactive", text(r)) && isempty(Juango.outbox)
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_device" => persistent_id(s), "otp_challenge" => "1"))
        @test occursin("The selected OTP device is not interactive", text(r)) && isempty(Juango.outbox)
        # (bo's devices: an empty choice first, as there are several; the challenge button once the password is right)
        @test occursin("<option value=\"\"", text(r)) && occursin("<option value=\"$(persistent_id(e))\"", text(r)) &&
              occursin("name=\"otp_challenge\"", text(r))
        r = post(c2, "/login/", Dict("username" => "otp_bo", "password" => "pw-bo", "otp_device" => persistent_id(e), "otp_challenge" => "Get OTP Challenge"))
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
        # (#588) OTPTokenForm: otp_device a required choice of the user's devices (al's one device, chosen already)
        @test occursin("<option value=\"$(persistent_id(d))\"", text(r)) && occursin("name=\"otp_challenge\"", text(r))
        r = post(c3, "/login/", Dict("otp_token" => Juango.format_token(tok())))
        @test r.status == 200 && occursin("This field is required.", text(r))
        r = post(c3, "/login/", Dict("otp_device" => persistent_id(e), "otp_token" => Juango.format_token(tok())))
        @test r.status == 200 && occursin("Select a valid choice.", text(r))
        @test post(c3, "/login/", Dict("otp_device" => persistent_id(d), "otp_token" => "999999x")).status == 200
        d = reloaded(d); d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
        @test post(c3, "/login/", Dict("otp_device" => persistent_id(d), "otp_token" => Juango.format_token(tok()))).status == 302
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
            @test post(c5, "/login/", Dict("otp_device" => persistent_id(d), "otp_token" => Juango.format_token(tok()))).status == 302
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
        prev_perm, prev_form, prev_tpls = st.has_permission, st.login_form, copy(st.templates)
        try
            otp_admin!()
            ca = Client()
            # (#588) django-otp's LoginViewTestCase.test_admin_login_template: the device and the token once the password is right
            r = get(ca, "/admin/login/")
            @test occursin("Username:", text(r)) && occursin("Password:", text(r))
            @test !occursin("OTP Device:", text(r)) && !occursin("OTP Token:", text(r)) && !occursin("name=\"otp_challenge\"", text(r))
            r = post(ca, "/admin/login/", Dict("username" => "otp_al", "password" => "pw-al"))
            @test r.status == 200 && occursin("Please enter your OTP token.", text(r))
            @test occursin("Username:", text(r)) && occursin("Password:", text(r)) && occursin("OTP Device:", text(r)) && occursin("OTP Token:", text(r))
            @test occursin("name=\"otp_challenge\"", text(r)) && occursin("<option value=\"$(persistent_id(d))\"", text(r))
            @test get(ca, "/admin/").status == 302
            d = reloaded(d); d.last_t = -1; d.throttling_failure_count = 0; d.throttling_failure_timestamp = nothing; save!(d)
            r = post(ca, "/admin/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_token" => Juango.format_token(tok())))
            @test r.status == 200 && occursin("Please select a device.", text(r))
            r = post(ca, "/admin/login/", Dict("username" => "otp_al", "password" => "pw-al", "otp_device" => persistent_id(d),
                                               "otp_token" => Juango.format_token(tok()), "next" => "/admin/"))
            @test r.status == 302 && Juango.getheader(r, "Location") == "/admin/" && get(ca, "/admin/").status == 200
            # logged in without the token: no admin
            cb = Client()
            post(cb, "/plain/", Dict("username" => "otp_al", "password" => "pw-al"))
            @test get(cb, "/admin/").status == 302
            @test Admin.is_registered(TOTPDevice) && Admin.is_registered(StaticDevice) && Admin.is_registered(EmailDevice)
            r = get(ca, "/admin/otp/staticdevice/$(s.id)/change/")
            @test r.status == 200 && occursin(t, text(r)) && !occursin("fixed123", text(r))      # (the tokens left, inline)
        finally
            st.has_permission, st.login_form = prev_perm, prev_form; empty!(st.templates); merge!(st.templates, prev_tpls)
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

# #569: after django-otp's tests: test_models (custom Device subclasses: SideChannelDevice, ThrottlingMixin,
# CooldownMixin, TimestampMixin), plugins/otp_email/tests.py (cooldown, the HTML body, {token} in the subject),
# test_forms (otp_verification_failed), plugins/otp_totp/tests.py (config_url's image, the admin's config and
# qrcode views) and a QR encoder in Julia.
@testset "django-otp: device types, QR codes, email cooldown and HTML, verification_failed (#569)" begin
    # the QR encoder: RS codewords of thonky.com's "HELLO WORLD" 1-M example, capacities, format and version bits
    @test Juango.qr_rs_remainder([32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17], Juango.qr_rs_divisor(10)) ==
          [196, 35, 39, 119, 235, 215, 231, 226, 93, 23]
    @test [Juango.qr_data_codewords(1, e) for e in (:L, :M, :Q, :H)] == [19, 16, 13, 9]
    @test [Juango.qr_data_codewords(40, e) for e in (:L, :M, :Q, :H)] == [2956, 2334, 1666, 1276]
    @test Juango.qr_format_bits(:M, 0) == 0b101010000010010 && Juango.qr_format_bits(:L, 4) == 0b110011000101111
    @test Juango.qr_alignment_positions(7) == [6, 22, 38] && Juango.qr_alignment_positions(32) == [6, 34, 60, 86, 112, 138]
    @test Juango.qr_alignment_positions(40) == [6, 30, 58, 86, 114, 142, 170] && Juango.qr_alignment_positions(15) == [6, 26, 48, 70]
    m = qr_matrix("hi")
    @test size(m) == (21, 21) && all(m[1, 1:7]) && all(m[1:7, 1]) && !m[2, 2] && all(m[3:5, 3]) && m[14, 9]     # (finder, dark module)
    @test [m[7, x] for x in 9:13] == [true, false, true, false, true]                                               # (timing)
    @test size(qr_matrix("x"^14)) == (21, 21) && size(qr_matrix("x"^15)) == (25, 25) && size(qr_matrix("x"^17; ecl = :L)) == (21, 21)
    m7 = qr_matrix("y"^110)                                                                                         # (version 7: version bits)
    @test size(m7) == (45, 45) && sum(m7[i % 3 + 45 - 11 + 1, i ÷ 3 + 1] << i for i in 0:17) == 0x07c94
    @test_throws ArgumentError qr_matrix("z"^3000)
    @test qr_matrix("hi"; mask = 3) != qr_matrix("hi"; mask = 5)
    svg = qr_svg("hi"; scale = 2)
    @test startswith(svg, "<svg") && occursin("width=\"58\"", svg) && occursin("viewBox=\"0 0 29 29\"", svg)

    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :ROOT_URLCONF, :EMAIL_BACKEND, :OTP_EMAIL_COOLDOWN_DURATION,
                                                         :OTP_EMAIL_BODY_HTML_TEMPLATE, :OTP_EMAIL_BODY_HTML_TEMPLATE_PATH, :OTP_EMAIL_SUBJECT,
                                                         :OTP_TOTP_IMAGE, :OTP_HOTP_IMAGE, :OTP_TOTP_ISSUER))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.otp"]), EMAIL_BACKEND = :locmem)
    configure!(ROOT_URLCONF = [path("admin/", Admin.urls())])
    try
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "otp", dry_run = true, verbose = false))
        u = create_user("otp2_al"; password = "pw-al", email = "al@example.com")

        # a device type of one's own
        register_otp_device!(OtpSmsDevice); register_otp_device!(OtpPinDevice); register_otp_device!(OtpSmsDevice)
        @test count(==(OtpSmsDevice), Juango.OTP_DEVICE_MODELS) == 1
        @test_throws ArgumentError register_otp_device!(Juango.StaticToken)
        sms = create(OtpSmsDevice; user = u, name = "sms", number = "+1555")
        pin = create(OtpPinDevice; user = u, name = "pin", pin = "4321")
        @test sms.created_at !== nothing && sms.last_used_at === nothing
        @test [typeof(x) for x in devices_for_user(u)] == [OtpSmsDevice, OtpPinDevice]
        @test persistent_id(sms) == "otpsms.otpsmsdevice/$(sms.id)" && device_from_persistent_id(persistent_id(sms)).id == sms.id
        @test is_interactive(sms) && !is_interactive(pin) && is_interactive(create(EmailDevice; user = u, name = "m")) &&
              !is_interactive(create(TOTPDevice; user = u, name = "t"))
        @test generate_challenge!(sms) == "sent by SMS" && length(last(OTP_SMS_SENT)[2]) == 4
        @test generate_challenge!(sms) == "wait" && first(generate_is_allowed(sms)) == false &&
              last(generate_is_allowed(sms))[:reason] === :cooldown_duration_pending
        code = last(OTP_SMS_SENT)[2]
        wrong = code == "0000" ? "1111" : "0000"
        @test !verify_token!(sms, wrong) && sms.throttling_failure_count == 1
        @test !verify_token!(sms, code)                                  # (throttled: 2 s for the first failure, with factor 2)
        sms.throttling_failure_timestamp = Juango.timezone_now() - Dates.Second(3); save!(sms)
        @test verify_token!(sms, code) && sms.token === nothing && sms.throttling_failure_count == 0
        @test sms.last_used_at !== nothing && sms.last_generated_timestamp === nothing && generate_is_allowed(sms)[1]   # (a success ends the cooldown)
        @test !verify_token!(sms, code)
        @test verify_token!(pin, "4321") && !verify_token!(pin, "1") && verify_is_allowed(pin) == (true, nothing)
        @test match_token(u, "4321").id == pin.id
        delete!(objects(TOTPDevice)); delete!(objects(EmailDevice))

        # email: a cooldown between codes, the HTML body, {token} in the subject
        e = create(EmailDevice; user = u, name = "mail")
        empty!(Juango.outbox)
        configure!(OTP_EMAIL_BODY_HTML_TEMPLATE = "<p>{{ token }} {{ extra }}</p>", OTP_EMAIL_SUBJECT = "Your code {token}")
        @test generate_challenge!(e; extra_context = Dict("extra" => "hello")) == "sent by email"
        msg = only(Juango.outbox)
        @test msg.subject == "Your code " * e.token && only(msg.alternatives)[1] == "<p>$(e.token) hello</p>" && e.last_generated_timestamp !== nothing
        r = generate_challenge!(e)
        @test startswith(r, "Token generation cooldown period has not expired yet. Next generation allowed ") && length(Juango.outbox) == 1
        @test verify_token!(e, e.token) && e.last_used_at !== nothing && e.last_generated_timestamp === nothing
        configure!(OTP_EMAIL_BODY_HTML_TEMPLATE = nothing, OTP_EMAIL_BODY_HTML_TEMPLATE_PATH = "otp2_html.html", OTP_EMAIL_COOLDOWN_DURATION = 0)
        write(joinpath(TPL, "otp2_html.html"), "<b>{{ token }}</b>")
        generate_challenge!(e); generate_challenge!(e)                   # (no cooldown)
        @test length(Juango.outbox) == 3 && only(last(Juango.outbox).alternatives)[1] == "<b>$(e.token)</b>"

        # otp_verification_failed
        failed = Any[]
        rcv = (sender; user, kw...) -> push!(failed, (sender, user.username))
        connect!(otp_verification_failed, rcv)
        try
            f = OTPAuthenticationForm(Dict("username" => "otp2_al", "password" => "pw-al", "otp_device" => persistent_id(pin), "otp_token" => "9"))
            @test !is_valid(f) && failed == [(:OTPAuthenticationForm, "otp2_al")]
            f = OTPAuthenticationForm(Dict("username" => "otp2_al", "password" => "pw-al", "otp_device" => persistent_id(pin), "otp_token" => "4321"))
            @test is_valid(f) && length(failed) == 1
        finally
            disconnect!(otp_verification_failed, rcv)
        end

        # config_url: OTP_TOTP_IMAGE / OTP_HOTP_IMAGE
        t = create(TOTPDevice; user = u, name = "phone", key = "3132333435363738393031323334353637383930")
        configure!(OTP_TOTP_ISSUER = nothing, OTP_TOTP_IMAGE = "https://test.invalid/square.png")
        @test config_url(t) == "otpauth://totp/otp2_al?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA1&digits=6&period=30&image=https://test.invalid/square.png"
        h = create(HOTPDevice; user = u, name = "fob", key = "3132333435363738393031323334353637383930")
        configure!(OTP_HOTP_IMAGE = d -> "https://test.invalid/$(d.name).png")
        @test endswith(config_url(h), "&counter=0&image=https://test.invalid/fob.png")

        # QR codes: the admin's config and qrcode pages, linked from the device list
        @test startswith(otp_qrcode_svg(t), "<svg")
        root = create_superuser("otp2_root"; password = "pw-root")
        c = Client(); force_login!(c, Juango.get(User; id = root.id))
        r = get(c, "/admin/otp/totpdevice/")
        @test r.status == 200 && occursin("href=\"$(t.id)/config/\">qrcode</a>", text(r))
        r = get(c, "/admin/otp/totpdevice/$(t.id)/config/")
        @test r.status == 200 && occursin("<svg", text(r)) && occursin("otpauth://totp/", text(r)) && occursin("href=\"../qrcode/\"", text(r))
        r = get(c, "/admin/otp/totpdevice/$(t.id)/qrcode/")
        @test r.status == 200 && startswith(Juango.getheader(r, "Content-Type"), "image/svg+xml") && text(r) == otp_qrcode_svg(t)
        @test get(c, "/admin/otp/hotpdevice/$(h.id)/qrcode/").status == 200
        staff = create_user("otp2_staff"; password = "pw", is_staff = true)
        cs = Client(); force_login!(cs, Juango.get(User; id = staff.id))
        @test get(cs, "/admin/otp/totpdevice/$(t.id)/qrcode/").status == 403
        override_settings(OTP_ADMIN_HIDE_SENSITIVE_DATA = true) do
            @test get(c, "/admin/otp/totpdevice/$(t.id)/config/").status == 403
        end
    finally
        for M in (StaticToken, StaticDevice, TOTPDevice, HOTPDevice, EmailDevice, OtpSmsDevice, OtpPinDevice)
            delete!(objects(M))
        end
        configure!(; (k => v for (k, v) in old)...)
    end
end

# #588: after django-otp's tests.py: OTPAuthenticationFormDeviceRequiredTestCase (django-otp #186, #193),
# OTPVerificationFailedSignalTestCase (OTPTokenForm(user, data)), LoginViewTestCase (test_authenticate, test_verify)
# and the challenge button (OTPAuthenticationForm's otp_challenge: the chosen device only).
@testset "django-otp: the login form names the device; the challenge button (#588)" begin
    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :MIDDLEWARE, :ROOT_URLCONF, :LOGIN_URL, :EMAIL_BACKEND))
    home(req; kw...) = HttpResponse("<span id=\"username\">" * (is_authenticated(req.user) ? req.user.username : "") * "</span>")
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.otp"]),
               MIDDLEWARE = vcat(Juango.default_settings()[:MIDDLEWARE], [OTPMiddleware]), LOGIN_URL = "/login/", EMAIL_BACKEND = :locmem,
               ROOT_URLCONF = [path("login/", OTPLoginView(); name = "login"), path("", otp_required(home))])
    try
        migrate(verbose = false)
        alice = create_user("otp3_alice"; password = "password")
        static_device = create(StaticDevice; user = alice, name = "static", confirmed = true)
        create(StaticToken; device = static_device, token = "alice-static")
        totp_device = create(TOTPDevice; user = alice, name = "totp", confirmed = true)
        tok() = Juango.format_token(totp(hex2bytes(totp_device.key)))
        refreshed(x) = (refresh!(x); x)
        unthrottle!(x) = (x = refreshed(x); x.throttling_failure_count = 0; x.throttling_failure_timestamp = nothing; save!(x); x)

        # test_omitted_device_is_rejected: the form is shown again with the user's devices to choose from
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_token" => tok()))
        @test !is_valid(f) && f.errors[:__all__] == ["Please select a device."]
        ch = Juango.otp_field(f, :otp_device).widget.choices
        @test Set(first.(ch)) == Set(["", persistent_id(static_device), persistent_id(totp_device)]) &&
              Set(last.(ch[2:end])) == Set(["static", "totp"])
        # test_unselected_device_choice_is_rejected: an untouched select sends its first option, the empty one
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_token" => ""))
        @test !is_valid(f) && f.errors[:__all__] == ["Please enter your OTP token."]
        @test first(Juango.otp_field(f, :otp_device).widget.choices[1]) == ""
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_device" => "", "otp_token" => tok()))
        @test !is_valid(f) && f.errors[:__all__] == ["Please select a device."]
        # test_omitted_device_does_not_throttle_unrelated_devices
        @test refreshed(static_device).throttling_failure_count == 0
        # test_selected_device_still_verifies
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_device" => persistent_id(totp_device), "otp_token" => tok()))
        @test is_valid(f) && f.cleaned_data[:_otp_device].id == totp_device.id && Juango.get_user(f).id == alice.id
        # the password stays in its input while the token is still wanted (django-otp's _update_form)
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password"))
        @test !is_valid(f) && occursin("value=\"password\"", string(Juango.as_p(f)))
        @test !occursin("value=\"password\"", string(Juango.as_p(OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "nope")))))
        # one device: no empty choice
        bob = create_user("otp3_bob"; password = "password")
        bob_static = create(StaticDevice; user = bob, name = "only")
        create(StaticToken; device = bob_static, token = "bob")
        @test Juango.otp_device_choices(bob) == Any[persistent_id(bob_static) => "only"]

        # OTPVerificationFailedSignalTestCase: OTPTokenForm(user, data)
        received = Ref(false)
        rcv = (sender; kw...) -> (received[] = true)
        connect!(otp_verification_failed, rcv)
        try
            f = OTPTokenForm(alice, Dict("otp_device" => persistent_id(static_device), "otp_token" => "invalid"))
            @test !is_valid(f) && received[]
        finally
            disconnect!(otp_verification_failed, rcv)
        end
        static_device = unthrottle!(static_device)
        # OTPTokenForm: a choice of the user's own devices; another's isn't one
        f = OTPTokenForm(alice, Dict("otp_device" => persistent_id(bob_static), "otp_token" => "bob"))
        @test !is_valid(f) && haskey(f.errors, :otp_device)
        f = OTPTokenForm(alice, Dict("otp_device" => persistent_id(static_device), "otp_token" => "alice-static"))
        @test is_valid(f) && Juango.get_user(f).id == alice.id
        @test Juango.get_user(OTPTokenForm(alice)).id == alice.id
        create(StaticToken; device = static_device, token = "alice-static")

        # the challenge button: the chosen device only; an error from it is shown
        mail = create(EmailDevice; user = alice, name = "mail", email = "alice@example.com")
        empty!(Juango.outbox)
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_device" => persistent_id(totp_device), "otp_challenge" => "1"))
        @test !is_valid(f) && f.errors[:__all__] == ["The selected OTP device is not interactive"] && isempty(Juango.outbox)
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_device" => persistent_id(mail), "otp_challenge" => ""))
        @test !is_valid(f) && f.errors[:__all__] == ["Please enter your OTP token."] && isempty(Juango.outbox)     # (an empty value isn't the button)
        f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_device" => persistent_id(mail), "otp_challenge" => "1"))
        @test !is_valid(f) && f.errors[:__all__] == ["OTP Challenge: sent by email"] && length(Juango.outbox) == 1
        override_settings(EMAIL_BACKEND = msgs -> error("mail server down"), OTP_EMAIL_COOLDOWN_DURATION = 0) do
            f = OTPAuthenticationForm(Dict("username" => "otp3_alice", "password" => "password", "otp_device" => persistent_id(mail), "otp_challenge" => "1"))
            @test !is_valid(f) && only(f.errors[:__all__]) == "Error generating challenge: mail server down"
        end
        delete!(mail)

        # LoginViewTestCase.test_authenticate: username, password, device and token, then the page
        c = Client()
        r = post(c, "/login/", Dict("username" => "otp3_alice", "password" => "password", "otp_device" => persistent_id(static_device),
                                    "otp_token" => "alice-static", "next" => "/"))
        @test r.status == 302 && Juango.getheader(r, "Location") == "/"
        @test occursin("<span id=\"username\">otp3_alice</span>", text(get(c, "/")))
        # test_verify: logged in with the password already, the device and token
        create(StaticToken; device = static_device, token = "alice-static")
        c2 = Client()
        force_login!(c2, Juango.get(User; id = alice.id))
        @test get(c2, "/").status == 302
        r = post(c2, "/login/", Dict("otp_device" => persistent_id(static_device), "otp_token" => "alice-static", "next" => "/"))
        @test r.status == 302 && Juango.getheader(r, "Location") == "/"
        @test occursin("<span id=\"username\">otp3_alice</span>", text(get(c2, "/")))
        # a verified user gets the whole form again (django-otp's LoginView: anonymous or verified)
        @test occursin("name=\"password\"", text(get(c2, "/login/")))
    finally
        for M in (StaticToken, StaticDevice, TOTPDevice, HOTPDevice, EmailDevice)
            delete!(objects(M))
        end
        configure!(; (k => v for (k, v) in old)...)
    end
end
