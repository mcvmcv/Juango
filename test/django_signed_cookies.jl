# Django's signed_cookies_tests, ported (#227).
# julia --project=test test/django_signed_cookies.jl   (see setup.jl)
#
# Juango's cookie value is the base64 of the value (Django's is the value itself: "hello:..."), so it needs no
# quoting in the header; freeze_time is a cookie signed with an older timestamp here.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

dsc_value(resp, name) = only(split(split(c, ';')[1], '='; limit = 2)[2] for c in resp.cookies if startswith(c, "$name="))
dsc_req(pairs...) = Request("GET", "/"; headers = Dict("Cookie" => join(["$k=$v" for (k, v) in pairs], "; ")))
# a cookie as set_signed_cookie! makes it `age` seconds ago (or with another salt string): get_cookie_signer's
function dsc_signed(value, saltstr; age = 0)
    old = Juango.SIGNING_CLOCK[]
    Juango.SIGNING_CLOCK[] = () -> time() - age
    try
        sign(Juango.get_cookie_signer(; salt = saltstr), Juango.b64url(Vector{UInt8}(codeunits(value))))
    finally
        Juango.SIGNING_CLOCK[] = old
    end
end
# a cookie as Juango signed them before SIGNING_BACKEND (#518)
dsc_signed_old(value, saltstr; age = 0) =
    Juango.sign_value(Juango.b64url(Vector{UInt8}(codeunits(value))) * ":" * string(round(Int, time()) - age; base = 36); salt = saltstr)

@testset "django signed_cookies_tests" begin
    # test_can_set_and_read_signed_cookies
    resp = set_signed_cookie!(HttpResponse(), "c", "hello")
    @test any(startswith("c="), resp.cookies)
    @test get_signed_cookie(dsc_req("c" => dsc_value(resp, "c")), "c") == "hello"
    # test_can_use_salt
    resp = set_signed_cookie!(HttpResponse(), "a", "hello"; salt = "one")
    req = dsc_req("a" => dsc_value(resp, "a"))
    @test get_signed_cookie(req, "a"; salt = "one") == "hello"
    @test_throws Juango.BadSignature get_signed_cookie(req, "a"; salt = "two")
    # test_salt_namespace_is_unambiguous
    resp = set_signed_cookie!(HttpResponse(), "a", "hello"; salt = "bc")
    @test_throws Juango.BadSignature get_signed_cookie(dsc_req("ab" => dsc_value(resp, "a")), "ab"; salt = "c")
    # test_expired_legacy_cookie_raises_signature_expired
    override_settings(SIGNED_COOKIE_LEGACY_SALT_FALLBACK = true) do
        req = dsc_req("a" => dsc_signed("hello", Juango.signed_cookie_legacy_salt("a", "bc"); age = 11))
        @test_throws Juango.SignatureExpired get_signed_cookie(req, "a"; salt = "bc", max_age = 10)
        # test_legacy_salt_namespace_is_accepted: no protection with the fallback
        req = dsc_req("ab" => dsc_signed("hello", Juango.signed_cookie_legacy_salt("a", "bc")))
        @test get_signed_cookie(req, "ab"; salt = "c") == "hello"
        # test_expired_new_style_cookie_does_not_fallback_to_legacy_salt
        req = dsc_req("a" => dsc_signed("hello", Juango.signed_cookie_salt("a", "bc"); age = 11))
        @test_throws Juango.SignatureExpired get_signed_cookie(req, "a"; salt = "bc", max_age = 10)
    end
    # test_legacy_salt_namespace_not_accepted: SIGNED_COOKIE_LEGACY_SALT_FALLBACK is false by default, as Django's
    req = dsc_req("a" => dsc_signed("hello", Juango.signed_cookie_legacy_salt("a", "bc")))
    @test_throws Juango.BadSignature get_signed_cookie(req, "a"; salt = "bc")
    override_settings(SIGNED_COOKIE_LEGACY_SALT_FALLBACK = false) do
        @test_throws Juango.BadSignature get_signed_cookie(req, "a"; salt = "bc")
    end
    # test_detects_tampering / test_default_argument_suppresses_exceptions
    resp = set_signed_cookie!(HttpResponse(), "c", "hello")
    req = dsc_req("c" => dsc_value(resp, "c")[1:end-2] * "\$\$")
    @test_throws Juango.BadSignature get_signed_cookie(req, "c")
    @test get_signed_cookie(req, "c"; default = nothing) === nothing
    # test_max_age_argument (signed 11 seconds ago)
    # the clock is frozen while reading, as Django's freeze_time, so a slow machine can't age the cookie
    let old = Juango.SIGNING_CLOCK[], now = time()
        Juango.SIGNING_CLOCK[] = () -> now - 11
        req = dsc_req("c" => sign(Juango.get_cookie_signer(; salt = Juango.signed_cookie_salt("c", "")),
            Juango.b64url(Vector{UInt8}(codeunits("hello")))))
        Juango.SIGNING_CLOCK[] = () -> now
        try
            @test get_signed_cookie(req, "c") == "hello"
            @test get_signed_cookie(req, "c"; max_age = 12) == "hello"
            @test get_signed_cookie(req, "c"; max_age = Second(12)) == "hello"
            @test_throws Juango.SignatureExpired get_signed_cookie(req, "c"; max_age = 10)
            @test_throws Juango.SignatureExpired get_signed_cookie(req, "c"; max_age = Second(10))
        finally
            Juango.SIGNING_CLOCK[] = old
        end
    end
    # test_set_signed_cookie_max_age_argument
    resp = set_signed_cookie!(HttpResponse(), "c", "value"; max_age = 100)
    set_signed_cookie!(resp, "d", "value"; max_age = Hour(2))
    @test occursin("Max-Age=100", only(filter(startswith("c="), resp.cookies)))
    @test occursin("Max-Age=7200", only(filter(startswith("d="), resp.cookies)))
    # test_signed_cookies_with_binary_key
    for key in ("\xe7", UInt8[0xe7])
        override_settings(SECRET_KEY = key) do
            resp = set_signed_cookie!(HttpResponse(), "c", "hello")
            @test get_signed_cookie(dsc_req("c" => dsc_value(resp, "c")), "c") == "hello"
        end
    end
end

# (a SIGNING_BACKEND of the tests': the value reversed, then signed by a Signer)
struct DscReversingSigner
    signer::Juango.Signer
end
DscReversingSigner(; kw...) = DscReversingSigner(Juango.Signer(; kw...))
Base.sign(s::DscReversingSigner, value) = sign(s.signer, reverse(string(value)))
Juango.unsign(s::DscReversingSigner, signed::AbstractString) = reverse(Juango.unsign(s.signer, signed))

@testset "django signed_cookies_tests: SIGNING_BACKEND (#518)" begin
    # the default: a TimestampSigner keyed by the cookie key, with Django's salt
    s = Juango.get_cookie_signer()
    @test s isa Juango.TimestampSigner && s.salt == "juango.core.signing.get_cookie_signer"
    @test s.key == vcat(Vector{UInt8}(codeunits("juango.http.cookies")), Vector{UInt8}(codeunits(settings.SECRET_KEY)))
    override_settings(SECRET_KEY_FALLBACKS = ["old"]) do
        @test Juango.get_cookie_signer(; salt = "x").fallback_keys == [Vector{UInt8}(codeunits("juango.http.cookiesold"))]
    end
    resp = set_signed_cookie!(HttpResponse(), "c", "hello")
    v = dsc_value(resp, "c")
    @test Juango.unsign(Juango.get_cookie_signer(; salt = Juango.signed_cookie_salt("c", "")), v; max_age = 10) == Juango.b64url(Vector{UInt8}(codeunits("hello")))
    # a key rotated into SECRET_KEY_FALLBACKS still reads
    old_key = settings.SECRET_KEY
    override_settings(SECRET_KEY = "new-key", SECRET_KEY_FALLBACKS = [old_key]) do
        @test get_signed_cookie(dsc_req("c" => v), "c") == "hello"
    end
    # SIGNING_BACKEND = Signer: untimed
    override_settings(SIGNING_BACKEND = Juango.Signer) do
        @test Juango.get_cookie_signer() isa Juango.Signer
        resp = set_signed_cookie!(HttpResponse(), "c", "hello")
        v = dsc_value(resp, "c")
        @test count(':', v) == 1
        @test get_signed_cookie(dsc_req("c" => v), "c") == "hello"
        # max_age with an untimed backend: Django's TypeError (an ArgumentError), a default or not (#590)
        @test_throws ArgumentError get_signed_cookie(dsc_req("c" => v), "c"; max_age = 10)
        @test_throws ArgumentError get_signed_cookie(dsc_req("c" => v), "c"; max_age = 10, default = "d")
    end
    override_settings(SIGNING_BACKEND = DscReversingSigner) do
        resp = set_signed_cookie!(HttpResponse(), "c", "hello")
        @test_throws ArgumentError get_signed_cookie(dsc_req("c" => dsc_value(resp, "c")), "c"; max_age = 10)
    end
    override_settings(SIGNING_BACKEND = "Juango.Signer") do                       # (a dotted name)
        @test Juango.get_cookie_signer() isa Juango.Signer
    end
    override_settings(SIGNING_BACKEND = "Nowhere.Signer") do
        @test_throws Juango.ImproperlyConfigured Juango.get_cookie_signer()
    end
    override_settings(SIGNING_BACKEND = DscReversingSigner) do                    # (a backend of your own)
        resp = set_signed_cookie!(HttpResponse(), "c", "hello")
        v = dsc_value(resp, "c")
        @test startswith(v, reverse(Juango.b64url(Vector{UInt8}(codeunits("hello")))) * ":")
        @test get_signed_cookie(dsc_req("c" => v), "c") == "hello"
        @test_throws Juango.BadSignature get_signed_cookie(dsc_req("c" => v[1:end-2] * "\$\$"), "c")
    end
    # a cookie signed the way Juango signed them before SIGNING_BACKEND still reads (and expires)
    req = dsc_req("c" => dsc_signed_old("hello", Juango.signed_cookie_salt("c", ""); age = 11))
    @test get_signed_cookie(req, "c") == "hello"
    @test_throws Juango.SignatureExpired get_signed_cookie(req, "c"; max_age = 10)
end

