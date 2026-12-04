# Social login (django-allauth's socialaccount, #112): RS256 against an openssl signature, PKCE (Python's hashlib),
# the providers' user data; then whole logins against a small OpenID Connect provider and a small GitHub (a plain
# HTTP.jl server): the confirmation page, the redirect (state, PKCE, nonce), the code exchange, the ID token's
# signature, issuer, audience, expiry and nonce, userinfo, signup (automatic, or the form when the email is taken),
# logging in again, email authentication, connecting and disconnecting accounts, tokens, signals, SocialApp rows.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

# a 2048-bit RSA key made for this test (openssl genrsa), and openssl's RS256 signature of SA_OPENSSL_MSG
const SA_N = parse(BigInt, "" *
    "e4bd98e9c0face7d967ba2d657b6644c75be43aed29534ff7644cf6becf09c2a9808b087f0143c212f6c5a930bd7fc9a84a406f54aade07e" *
    "90c6ee0079cc33713a82ba4e7212c8c9631929811bea4678340ed995b66a758f1fdcb9a9ded5a084847a8e0e2b9404b4afab0353f0f4631a" *
    "67289f8e6c920f59e8d91299b510f6ebbf865c11ee516c24ae7acc49ac4937e44e9cbe7b715a5b584a4b883cdba171f1a1d92838234b2af7" *
    "38487cba5a025286ac3aabb95095f3833b17429fb33256fcc2f2706eaa3cb9884624f41060451f9365aca46d05744075fe483492775ceca8" *
    "6e3a11406755e60b7cab599a688115a5d9ed514e9ed09806ec74f1a670afec77"; base = 16)
const SA_D = parse(BigInt, "" *
    "660cba686b4ada0e08b18f240e8cd67190443ae1079d3ec04c4d05b73245e47e5246ea2f33aa6b6b28c3b02313712086f56f529563e47018" *
    "37523103b0532c8e331af8b09fcf069a666666f06d7a5747307e818f7c0b41f8813011fb19e9f80bb72910307d3bb3dfc2d1ca91cc19d40f" *
    "070006335df7c9f6845e3820b039e9d6ca708e3ea387019c8099063a2d5bdb11d580c081d6c5da49527eb2d127d90725abb1cf13dfc05ba7" *
    "3ed27c1337d8e04945a60c2c968f240fc74483d67bbe7ea8a3715d434adb3131f0ce1fe5abcce6abdd98d2ef34a788b2e1a678838fa2921d" *
    "ba393c7e4000b20bd3d1dca085b3f84376d126cb1a3b97050a7c798863c74839"; base = 16)
const SA_E = big(65537)
const SA_OPENSSL_MSG = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjMifQ"
const SA_OPENSSL_SIG = hex2bytes("" *
    "055202dbfd4b33cd0b24ddaff98548d33409dcd84485ecab94a94db9c5d1f936760ff1c5e7cfa6cc7878851154575aeeb34505ce31041ad6" *
    "68fc95a649ab06ba9fcad2180891cc9777968599c654c05c3520dd16c85c7ad09487627a0e54e942e0f7cabfa254dcda941d5718a466aa02" *
    "db2d35b0ff49f15fb5d048a648e8211d8f13ad1ef4ff7ea9d541e6ad3adc82f22e42d91794ba122732329e2fd4b0e44298e6cdeb0c5c721d" *
    "3ef26610abd2e291dda81a3cf1ba6f8a250310bfa21eac479c93902ff1edc628a4c84e2f151cc0d8f011eb22bcf445a50deb1b3caa94f0f5" *
    "b4b356f94e557c3c14388f1bba3f0bcfb22d7db8edf8f5362c105467ffe022b8")

function sa_sign(msg; d = SA_D)
    k = cld(ndigits(SA_N; base = 2), 8)
    em = vcat(UInt8[0x00, 0x01], fill(0xff, k - 3 - 19 - 32), UInt8[0x00], Juango.RS256_DIGESTINFO, Juango.SHA.sha256(Vector{UInt8}(codeunits(msg))))
    Juango.bigint_to_bytes(powermod(Juango.bytes_to_bigint(em), d, SA_N), k)
end
function sa_jwt(claims; kid = "k1", alg = "RS256", d = SA_D)
    h = Juango.urlsafe_base64_encode(Juango.JSON.json(Dict("alg" => alg, "kid" => kid, "typ" => "JWT")))
    p = Juango.urlsafe_base64_encode(Juango.JSON.json(claims))
    h * "." * p * "." * Juango.urlsafe_base64_encode(sa_sign(h * "." * p; d = d))
end

# --- a small OpenID Connect provider, and a small GitHub: a plain HTTP.jl server of their own (a provider is
# another site; Juango's SQLite connection is one, held by the request that calls the provider) ----------------
const SA_SRV = Ref("")
const SA_USERS = Dict{String,Dict{String,Any}}()           # sub => claims
const SA_CODES = Dict{String,Dict{String,Any}}()           # code => what the authorization request said
const SA_MODE = Dict{Symbol,Any}()                          # (:bad_sig, :bad_nonce, :expired, :bad_aud, :bad_iss)
const SA_TOKEN_LOG = Any[]
sa_json(x; status = 200) = Juango.HTTP.Response(status, ["Content-Type" => "application/json"], Vector{UInt8}(codeunits(Juango.JSON.json(x))))
function sa_provider(hreq)
    path = String(first(split(hreq.target, '?')))
    f = Dict(Juango.parse_querystring(String(copy(hreq.body))))
    auth = Juango.HTTP.header(hreq, "Authorization", "")
    startswith(path, "/fake/") && return sa_fake(hreq.method, path[7:end], f, auth)
    startswith(path, "/gh/") && return sa_fake_github(hreq.method, path[5:end], f, auth)
    sa_json(Dict("error" => "not found"); status = 404)
end
function sa_fake(method, rest, f, auth)
    base = SA_SRV[] * "/fake"
    if rest == ".well-known/openid-configuration"
        return sa_json(Dict("issuer" => base, "authorization_endpoint" => base * "/authorize", "token_endpoint" => base * "/token",
                            "userinfo_endpoint" => base * "/userinfo", "jwks_uri" => base * "/jwks"))
    elseif rest == "jwks"
        return sa_json(Dict("keys" => [Dict("kty" => "RSA", "kid" => "k1", "use" => "sig", "alg" => "RS256", "e" => "AQAB",
                                            "n" => Juango.urlsafe_base64_encode(Juango.bigint_to_bytes(SA_N, 256)))]))
    elseif rest == "token"
        method == "POST" || return sa_json(Dict("error" => "invalid_request"); status = 405)
        push!(SA_TOKEN_LOG, f)
        c = pop!(SA_CODES, get(f, "code", ""), nothing)
        c === nothing && return sa_json(Dict("error" => "invalid_grant"); status = 400)
        (get(f, "grant_type", "") == "authorization_code" && get(f, "client_id", "") == c["client_id"] && get(f, "client_secret", "") == "csecret" &&
         get(f, "redirect_uri", "") == c["redirect_uri"]) || return sa_json(Dict("error" => "invalid_client"); status = 401)
        Juango.pkce_challenge(get(f, "code_verifier", "")) == c["code_challenge"] || return sa_json(Dict("error" => "invalid_grant", "error_description" => "PKCE"); status = 400)
        sub = c["sub"]
        claims = Dict{String,Any}("iss" => get(SA_MODE, :bad_iss, false) ? "https://evil.example" : base, "sub" => sub,
                                  "aud" => get(SA_MODE, :bad_aud, false) ? "someone-else" : "cid",
                                  "exp" => round(Int, time()) + (get(SA_MODE, :expired, false) ? -3600 : 300), "iat" => round(Int, time()),
                                  "nonce" => get(SA_MODE, :bad_nonce, false) ? "wrong" : c["nonce"])
        merge!(claims, Dict(k => v for (k, v) in SA_USERS[sub] if k != "locale"))
        idt = sa_jwt(claims; d = get(SA_MODE, :bad_sig, false) ? SA_D - 2 : SA_D)
        return sa_json(Dict("access_token" => "at-" * sub, "token_type" => "Bearer", "expires_in" => 3600, "refresh_token" => "rt-" * sub, "id_token" => idt))
    elseif rest == "userinfo"
        startswith(auth, "Bearer at-") || return sa_json(Dict("error" => "invalid_token"); status = 401)
        sub = auth[length("Bearer at-")+1:end]
        return sa_json(merge(Dict{String,Any}("sub" => sub), SA_USERS[sub]))
    end
    sa_json(Dict("error" => "not found"); status = 404)
end
function sa_fake_github(method, rest, f, auth)
    if rest == "token"
        (get(f, "client_id", "") == "ghid" && get(f, "client_secret", "") == "ghsecret" && haskey(SA_CODES, get(f, "code", ""))) ||
            return sa_json(Dict("error" => "bad_verification_code"))      # (GitHub answers 200 with an error)
        delete!(SA_CODES, f["code"])
        return sa_json(Dict("access_token" => "gho_abc", "token_type" => "bearer", "scope" => "read:user,user:email"))
    elseif rest == "user"
        auth == "Bearer gho_abc" || return sa_json(Dict("message" => "Bad credentials"); status = 401)
        return sa_json(Dict("id" => 4242, "login" => "sa_octo", "name" => "Octo Cat", "email" => nothing))
    elseif rest == "user/emails"
        auth == "token gho_abc" || return sa_json(Dict("message" => "Bad credentials"); status = 401)
        return sa_json([Dict("email" => "octo-old@example.com", "verified" => false, "primary" => false),
                        Dict("email" => "sa_octo@example.com", "verified" => true, "primary" => true)])
    end
    sa_json(Dict("error" => "not found"); status = 404)
end

"The provider's side of the authorization page: the user (sub) says yes; the callback URL the browser goes to next."
function sa_authorize(location, sub)
    q = Dict(Juango.parse_querystring(split(location, '?'; limit = 2)[2]))
    code = Juango.random_string(16)
    SA_CODES[code] = Dict{String,Any}("client_id" => q["client_id"], "redirect_uri" => q["redirect_uri"], "sub" => sub,
                                      "code_challenge" => get(q, "code_challenge", ""), "nonce" => get(q, "nonce", ""))
    cb = replace(q["redirect_uri"], "http://testserver" => "")
    cb * "?code=" * code * "&state=" * q["state"]
end
"A whole login: POST to the login URL, the provider's yes, then the callback; the callback's response."
function sa_login(c, sub; url = "/accounts/oidc/fakeid/login/", data = Dict{String,String}())
    r = post(c, url, data)
    r.status == 302 || error("login start: $(r.status) $(text(r))")
    get(c, sa_authorize(Juango.getheader(r, "Location"), sub))
end
sa_who(c) = text(get(c, "/sa_whoami/"))

@testset "django-allauth: social login (#112)" begin
    # RS256: openssl's signature checks out; a changed message or signature doesn't
    @test Juango.rs256_verify(SA_N, SA_E, SA_OPENSSL_MSG, SA_OPENSSL_SIG)
    @test !Juango.rs256_verify(SA_N, SA_E, SA_OPENSSL_MSG * "x", SA_OPENSSL_SIG)
    bad = copy(SA_OPENSSL_SIG); bad[end] ⊻= 0x01
    @test !Juango.rs256_verify(SA_N, SA_E, SA_OPENSSL_MSG, bad) && !Juango.rs256_verify(SA_N, SA_E, SA_OPENSSL_MSG, SA_OPENSSL_SIG[2:end])
    # urlsafe_base64_decode, whatever the length's remainder (a JWT part is never padded)
    @test [String(Juango.urlsafe_base64_decode(Juango.urlsafe_base64_encode(x))) for x in ("a", "ab", "abc", "abcd", "{\"alg\":\"RS256\"}")] ==
          ["a", "ab", "abc", "abcd", "{\"alg\":\"RS256\"}"]
    @test sa_sign(SA_OPENSSL_MSG) == SA_OPENSSL_SIG                          # (our test signer is openssl's, byte for byte)
    # PKCE (S256): base64url(sha256(verifier)), as Python's hashlib and base64 compute it
    @test Juango.pkce_challenge("dBjftJeZ4CVP-mJ92K9qpvaWGTIG2tlwOlgsYN6oyIE") == "M16cZwyVWX7QbCoEHyzkmiAkAYDcC-dLDxbP9Hw90vs"
    # the providers' user data
    P = Juango.SOCIAL_PROVIDERS
    gh = Dict{String,Any}("id" => 1, "login" => "octo", "name" => "Octo Cat", "email" => "pub@example.com",
                          "emails" => [Dict("email" => "a@example.com", "verified" => true, "primary" => true), Dict("email" => "b@example.com", "verified" => false, "primary" => false)])
    @test P["github"].extract_uid(gh) == "1" && P["github"].extract_common_fields(gh)[:first_name] == "Octo" && P["github"].extract_common_fields(gh)[:last_name] == "Cat"
    @test P["github"].extract_email_addresses(gh) == [("a@example.com", true, true), ("b@example.com", false, false)]
    ms = Dict{String,Any}("id" => "abc", "userPrincipalName" => "kim@contoso.com", "mail" => nothing, "givenName" => "Kim", "surname" => "Lee", "displayName" => "Kim Lee")
    @test P["microsoft"].extract_uid(ms) == "abc" && P["microsoft"].extract_common_fields(ms)[:email] == "kim@contoso.com" &&
          P["microsoft"].extract_email_addresses(ms) == [("kim@contoso.com", false, true)]
    gl = Dict{String,Any}("id" => 7, "username" => "gl", "name" => "Git Lab", "email" => "gl@example.com", "confirmed_at" => "2020-01-01")
    @test P["gitlab"].extract_uid(gl) == "7" && P["gitlab"].extract_email_addresses(gl) == [("gl@example.com", true, true)]
    go = Dict{String,Any}("sub" => "123", "email" => "g@example.com", "email_verified" => true, "given_name" => "G", "family_name" => "H")
    @test P["google"].extract_uid(go) == "123" && P["google"].extract_email_addresses(go) == [("g@example.com", true, true)]
    @test P["google"].extract_email_addresses(Dict{String,Any}("sub" => "1", "email" => "x@example.com", "email_verified" => "false")) == [("x@example.com", false, true)]

    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :ROOT_URLCONF, :LOGIN_URL, :LOGIN_REDIRECT_URL, :SOCIALACCOUNT_PROVIDERS, :SOCIALACCOUNT_REQUESTS_TIMEOUT))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.socialaccount"]), LOGIN_URL = "/login/", LOGIN_REDIRECT_URL = "/sa_home/")
    try
        configure!(ROOT_URLCONF = [path("accounts/", socialaccount_urls()),
                                   path("sa_whoami/", req -> HttpResponse(is_authenticated(req.user) ? req.user.username : "anonymous"))])
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "socialaccount", dry_run = true, verbose = false))     # (the migration matches the models)
        srv = Juango.HTTP.serve!(sa_provider, "127.0.0.1", 0; listenany = true)
        try
            SA_SRV[] = "http://127.0.0.1:$(Juango.HTTP.port(srv))"
            # (the first requests compile the fake provider's side and the client's: no 5 s timeout for those)
            @test Juango.HTTP.get(SA_SRV[] * "/fake/jwks"; status_exception = false).status == 200
            configure!(SOCIALACCOUNT_REQUESTS_TIMEOUT = 120, SOCIALACCOUNT_PROVIDERS = Dict(
                "openid_connect" => Dict(:APPS => [Dict(:provider_id => "fakeid", :name => "Fake ID", :client_id => "cid", :secret => "csecret",
                                                        :settings => Dict(:server_url => SA_SRV[] * "/fake"))]),
                "github" => Dict(:APP => Dict(:client_id => "ghid", :secret => "ghsecret"), :AUTHORIZE_URL => SA_SRV[] * "/gh/authorize",
                                 :ACCESS_TOKEN_URL => SA_SRV[] * "/gh/token", :PROFILE_URL => SA_SRV[] * "/gh/user")))
            @test [a.key for a in social_apps()] |> sort == ["fakeid", "github"]
            @test provider_login_url("fakeid") == "/accounts/oidc/fakeid/login/" && provider_login_url("github"; process = "connect") == "/accounts/github/login/?process=connect"
            @test_throws ArgumentError provider_login_url("nope")
            @test get(Client(), "/accounts/nope/login/").status == 404

            SA_USERS["sub-alice"] = Dict{String,Any}("email" => "sa_alice@example.com", "email_verified" => true, "preferred_username" => "sa_alice",
                                                      "given_name" => "Alice", "family_name" => "Liddell", "name" => "Alice Liddell", "locale" => "en-GB")
            # a GET shows a page with a button (a POST starts the login: no logins forced by a link)
            c = Client()
            r = get(c, "/accounts/oidc/fakeid/login/?next=/after/")
            @test r.status == 200 && occursin("Sign in via Fake ID", text(r)) && occursin("value=\"/after/\"", text(r)) && occursin("method=\"post\"", text(r))
            # the redirect to the provider
            r = post(c, "/accounts/oidc/fakeid/login/", Dict("next" => "/after/"))
            loc = Juango.getheader(r, "Location")
            @test r.status == 302 && startswith(loc, SA_SRV[] * "/fake/authorize?")
            q = Dict(Juango.parse_querystring(split(loc, '?')[2]))
            @test q["response_type"] == "code" && q["client_id"] == "cid" && q["scope"] == "openid profile email" &&
                  q["redirect_uri"] == "http://testserver/accounts/oidc/fakeid/login/callback/" && q["code_challenge_method"] == "S256" &&
                  length(q["state"]) == 32 && length(q["nonce"]) == 32 && length(q["code_challenge"]) == 43
            # the provider says yes: a new user, signed up, logged in, sent to next
            r = get(c, sa_authorize(loc, "sub-alice"))
            @test r.status == 302 && Juango.getheader(r, "Location") == "/after/"
            @test sa_who(c) == "sa_alice"
            al = only(collect(filter(get_user_model(); username = "sa_alice")))
            @test al.email == "sa_alice@example.com" && al.first_name == "Alice" && al.last_name == "Liddell" && !Juango.has_usable_password(al)
            acct = only(collect(filter(SocialAccount; user = al)))
            @test acct.provider == "fakeid" && acct.uid == "sub-alice" && acct.extra_data["locale"] == "en-GB" && acct.extra_data["email"] == "sa_alice@example.com"
            tl = last(SA_TOKEN_LOG)
            @test length(tl["code_verifier"]) == 64 && tl["redirect_uri"] == q["redirect_uri"]
            @test !exists(objects(SocialToken))                                 # (SOCIALACCOUNT_STORE_TOKENS is false)
            # the state is used up: the same callback again fails
            r = get(c, "/accounts/oidc/fakeid/login/callback/?code=x&state=" * q["state"])
            @test r.status == 200 && occursin("Third-party login failure", text(r)) && occursin("state is missing", text(r))
            r = get(Client(), "/accounts/oidc/fakeid/login/callback/?code=x&state=forged")
            @test occursin("state is missing", text(r))
            # logging in again: the same user, the account's data updated
            SA_USERS["sub-alice"]["locale"] = "fr-FR"
            c2 = Client()
            r = sa_login(c2, "sub-alice")
            @test r.status == 302 && Juango.getheader(r, "Location") == "/sa_home/" && sa_who(c2) == "sa_alice"
            @test count(filter(get_user_model(); username__startswith = "sa_alice")) == 1 && refresh!(acct).extra_data["locale"] == "fr-FR"
            # an unsafe next is ignored
            r = sa_login(Client(), "sub-alice"; data = Dict("next" => "http://evil.example/"))
            @test Juango.getheader(r, "Location") == "/sa_home/"
            # the user said no; the provider's error
            r = post(Client(), "/accounts/oidc/fakeid/login/", Dict{String,String}())
            st = Dict(Juango.parse_querystring(split(Juango.getheader(r, "Location"), '?')[2]))["state"]
            c3 = Client(); post(c3, "/accounts/oidc/fakeid/login/", Dict{String,String}())
            r = get(c3, "/accounts/oidc/fakeid/login/callback/?error=access_denied&state=x")
            @test r.status == 200 && occursin("Login cancelled", text(r)) && occursin("/accounts/oidc/fakeid/login/", text(r))
            r = get(c3, "/accounts/oidc/fakeid/login/callback/?error=server_error&error_description=down")
            @test occursin("Third-party login failure", text(r)) && occursin("server_error down", text(r))
            # the ID token is checked: signature, nonce, expiry, audience, issuer
            for (mode, msg) in [(:bad_sig, "signature is wrong"), (:bad_nonce, "nonce is wrong"), (:expired, "has expired"),
                                (:bad_aud, "not for this client"), (:bad_iss, "issuer is")]
                SA_MODE[mode] = true
                r = Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do; sa_login(Client(), "sub-alice") end
                delete!(SA_MODE, mode)
                @test r.status == 200 && occursin(msg, text(r))
            end
            @test sa_who(Client()) == "anonymous"

            # the email is taken by a user with a password: the signup form (no email authentication by default)
            create_user("sa_bobby", "sa_bob@example.com", "pw")
            SA_USERS["sub-bob"] = Dict{String,Any}("email" => "sa_bob@example.com", "email_verified" => true, "preferred_username" => "sa_bobby", "name" => "Bob")
            c = Client()
            r = sa_login(c, "sub-bob")
            @test r.status == 302 && Juango.getheader(r, "Location") == "/accounts/social/signup/"
            r = get(c, "/accounts/social/signup/")
            @test r.status == 200 && occursin("use your Fake ID account", text(r)) && occursin("value=\"sa_bobby1\"", text(r))
            r = post(c, "/accounts/social/signup/", Dict("username" => "sa_bobby", "email" => "sa_bob@example.com"))
            @test r.status == 200 && occursin("A user with that username already exists.", text(r)) && occursin("already registered with this email", text(r))
            r = post(c, "/accounts/social/signup/", Dict("username" => "sa_bob2", "email" => "sa_bob2@example.com"))
            @test r.status == 302 && sa_who(c) == "sa_bob2"
            # (the provider's address, verified as it said, and the typed one, not verified)
            bob2 = get(User; username = "sa_bob2")
            @test Dict(e.email => e.verified for e in filter(EmailAddress; user = bob2)) ==
                  Dict("sa_bob@example.com" => true, "sa_bob2@example.com" => false)
            @test only(collect(filter(SocialAccount; uid = "sub-bob"))).user.username == "sa_bob2"
            @test get(c, "/accounts/social/signup/").status == 302                    # (nothing pending now)
            # email authentication: a verified email logs in its user (and with AUTO_CONNECT, connects the account)
            carol = create_user("sa_carol", "SA_Carol@example.com", "pw")
            SA_USERS["sub-carol"] = Dict{String,Any}("email" => "sa_carol@example.com", "email_verified" => true, "name" => "Carol")
            override_settings(SOCIALACCOUNT_EMAIL_AUTHENTICATION = true) do
                # (#384) only an address verified here: a local user's email field could have been typed by anyone
                c = Client()
                @test Juango.getheader(sa_login(c, "sub-carol"), "Location") == "/accounts/social/signup/" && sa_who(c) == "anonymous"
                verify_email!(carol, "sa_carol@example.com"; primary = true)
                c = Client()
                @test Juango.getheader(sa_login(c, "sub-carol"), "Location") == "/sa_home/" && sa_who(c) == "sa_carol"
                @test !exists(filter(SocialAccount; uid = "sub-carol"))
                override_settings(SOCIALACCOUNT_EMAIL_AUTHENTICATION_AUTO_CONNECT = true) do
                    sa_login(Client(), "sub-carol")
                    @test only(collect(filter(SocialAccount; uid = "sub-carol"))).user_id == carol.id
                end
                # (an unverified email doesn't count)
                SA_USERS["sub-mallory"] = Dict{String,Any}("email" => "sa_carol@example.com", "email_verified" => false)
                c = Client()
                @test Juango.getheader(sa_login(c, "sub-mallory"), "Location") == "/accounts/social/signup/" && sa_who(c) == "anonymous"
            end
            # (#379) a backend first in the list that can't load users (AxesBackend): the session names one that can
            override_settings(AUTHENTICATION_BACKENDS = Any[AxesBackend(), ModelBackend()]) do
                c = Client()
                sa_login(c, "sub-carol")
                @test sa_who(c) == "sa_carol"
            end
            # no automatic signup: the form, even when nothing clashes
            override_settings(SOCIALACCOUNT_AUTO_SIGNUP = false) do
                SA_USERS["sub-dan"] = Dict{String,Any}("email" => "sa_dan@example.com", "email_verified" => true, "preferred_username" => "sa_dan")
                @test Juango.getheader(sa_login(Client(), "sub-dan"), "Location") == "/accounts/social/signup/"
            end
            # an inactive user
            ina = create_user("sa_inactive", "sa_inactive@example.com", "pw"); ina.is_active = false; save!(ina)
            create(SocialAccount; user = ina, provider = "fakeid", uid = "sub-inactive")
            SA_USERS["sub-inactive"] = Dict{String,Any}("email" => "sa_inactive@example.com")
            c = Client()
            r = sa_login(c, "sub-inactive")
            @test r.status == 200 && occursin("This account is inactive.", text(r)) && sa_who(c) == "anonymous"

            # connecting: a logged-in user adds GitHub; the connections page; removing
            dave = create_user("sa_dave", "sa_dave@example.com", "pw")
            create_user("sa_octo", "someone@example.com", "pw")                        # (the username GitHub suggests is taken)
            c = Client(); force_login!(c, dave)
            r = get(c, "/accounts/social/connections/")
            @test r.status == 200 && occursin("no third-party accounts connected", text(r)) && occursin("GitHub", text(r)) && occursin("Fake ID", text(r))
            r = sa_login(c, nothing; url = "/accounts/github/login/", data = Dict("process" => "connect"))
            @test r.status == 302 && Juango.getheader(r, "Location") == "/accounts/social/connections/"
            gacct = only(collect(filter(SocialAccount; provider = "github")))
            @test gacct.user_id == dave.id && gacct.uid == "4242" && gacct.extra_data["login"] == "sa_octo" && length(gacct.extra_data["emails"]) == 2
            r = get(c, "/accounts/social/connections/")
            @test occursin("The third-party account has been connected.", text(r)) && occursin("sa_octo", text(r)) && occursin("value=\"$(gacct.id)\"", text(r))
            # the same GitHub account can't be connected to another user
            c4 = Client(); force_login!(c4, carol)
            sa_login(c4, nothing; url = "/accounts/github/login/", data = Dict("process" => "connect"))
            @test occursin("already connected to a different account", text(get(c4, "/accounts/social/connections/"))) &&
                  only(collect(filter(SocialAccount; provider = "github"))).user_id == dave.id
            # logging in with GitHub now logs in dave
            c5 = Client()
            @test Juango.getheader(sa_login(c5, nothing; url = "/accounts/github/login/"), "Location") == "/sa_home/" && sa_who(c5) == "sa_dave"
            # remove it
            r = post(c, "/accounts/social/connections/", Dict("account" => string(gacct.id)))
            @test r.status == 302 && !exists(filter(SocialAccount; provider = "github"))
            # a new GitHub user: the username taken, so another; the verified primary email from the list
            c6 = Client()
            sa_login(c6, nothing; url = "/accounts/github/login/")
            @test sa_who(c6) == "sa_octo1"
            oc = only(collect(filter(get_user_model(); username = "sa_octo1")))
            @test oc.email == "sa_octo@example.com" && oc.first_name == "Octo" && oc.last_name == "Cat"
            # the last way in of a user without a password can't be removed
            c7 = Client(); force_login!(c7, oc)
            oa = only(collect(filter(SocialAccount; user = oc)))
            r = post(c7, "/accounts/social/connections/", Dict("account" => string(oa.id)))
            @test r.status == 200 && exists(filter(SocialAccount; id = oa.id)) && occursin("Your account has no password set up.", text(r))
            # someone else's account isn't theirs to remove
            post(c, "/accounts/social/connections/", Dict("account" => string(oa.id)))
            @test exists(filter(SocialAccount; id = oa.id))
            # connecting needs a logged-in user
            r = sa_login(Client(), "sub-alice"; data = Dict("process" => "connect"))
            @test occursin("must be logged in", text(r))

            # tokens, with SOCIALACCOUNT_STORE_TOKENS; signals
            got = Any[]
            f1 = (s; sociallogin, kw...) -> push!(got, (:pre, sociallogin.uid))
            f2 = (s; sociallogin, kw...) -> push!(got, (:added, sociallogin.uid))
            f3 = (s; socialaccount, kw...) -> push!(got, (:removed, socialaccount.uid))
            connect!(pre_social_login, f1); connect!(social_account_added, f2); connect!(social_account_removed, f3)
            try
                override_settings(SOCIALACCOUNT_STORE_TOKENS = true) do
                    SA_USERS["sub-erin"] = Dict{String,Any}("email" => "sa_erin@example.com", "email_verified" => true, "preferred_username" => "sa_erin")
                    sa_login(Client(), "sub-erin")
                    t = only(collect(filter(SocialToken; account__uid = "sub-erin")))
                    @test t.token == "at-sub-erin" && t.token_secret == "rt-sub-erin" && t.app_id === nothing &&
                          t.expires_at !== nothing && t.expires_at > Juango.timezone_now() + Dates.Minute(50)
                    sa_login(Client(), "sub-erin")                                 # (updated, not added)
                    @test count(filter(SocialToken; account__uid = "sub-erin")) == 1
                end
            finally
                disconnect!(pre_social_login, f1); disconnect!(social_account_added, f2); disconnect!(social_account_removed, f3)
            end
            @test (:pre, "sub-erin") in got && (:added, "sub-erin") in got && count(==((:pre, "sub-erin")), got) == 2 && count(==((:added, "sub-erin")), got) == 1

            # SOCIALACCOUNT_LOGIN_ON_GET: a GET starts the login
            override_settings(SOCIALACCOUNT_LOGIN_ON_GET = true) do
                @test get(Client(), "/accounts/oidc/fakeid/login/").status == 302
            end
            # a SocialApp row (the admin's way): an OpenID Connect app with its own provider_id
            create(SocialApp; provider = "openid_connect", provider_id = "dbid", name = "DB ID", client_id = "cid", secret = "csecret",
                   settings = Dict("server_url" => SA_SRV[] * "/fake"))
            @test get_social_app("dbid").name == "DB ID" && get_social_app("dbid").app !== nothing && provider_login_url("dbid") == "/accounts/oidc/dbid/login/"
            SA_USERS["sub-fay"] = Dict{String,Any}("email" => "sa_fay@example.com", "email_verified" => true, "preferred_username" => "sa_fay")
            c = Client()
            @test Juango.getheader(sa_login(c, "sub-fay"; url = "/accounts/oidc/dbid/login/"), "Location") == "/sa_home/" && sa_who(c) == "sa_fay"
            @test only(collect(filter(SocialAccount; uid = "sub-fay"))).provider == "dbid"
        finally
            Juango.HTTP.forceclose(srv)
        end
        @test Admin.is_registered(SocialApp) && Admin.is_registered(SocialAccount) && Admin.is_registered(SocialToken)
        @test_throws Juango.ImproperlyConfigured override_settings(() -> social_apps(), SOCIALACCOUNT_PROVIDERS = Dict("nosuch" => Dict(:APP => Dict(:client_id => "x"))))
    finally
        for M in (SocialToken, SocialAccount, SocialApp)
            delete!(objects(M))
        end
        delete!(filter(get_user_model(); username__startswith = "sa_"))
        configure!(; (k => v for (k, v) in old)...)
    end
end
