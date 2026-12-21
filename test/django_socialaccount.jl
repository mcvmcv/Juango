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
    em = vcat(UInt8[0x00, 0x01], fill(0xff, k - 3 - 19 - 32), UInt8[0x00], hex2bytes("3031300d060960864801650304020105000420"), Juango.SHA.sha256(Vector{UInt8}(codeunits(msg))))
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
    startswith(path, "/gen/") && return sa_fake_generic(hreq.method, path[6:end], f, auth)
    startswith(path, "/apple/") && return sa_fake_apple(hreq.method, path[8:end], f, auth)      # (#590)
    startswith(path, "/o1/") && return sa_fake_oauth1(hreq, path[5:end])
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

# (#571) a generic OAuth2 provider's side: the code for a token, then SA_GEN_PROFILE[] as the profile
const SA_GEN_PROFILE = Ref{Any}(nothing)
function sa_fake_generic(method, rest, f, auth)
    if rest == "token"
        haskey(SA_CODES, get(f, "code", "")) || return sa_json(Dict("error" => "invalid_grant"); status = 400)
        delete!(SA_CODES, f["code"])
        return sa_json(Dict("access_token" => "gen-token", "token_type" => "bearer", "expires_in" => 3600))
    elseif rest == "me"
        auth == "Bearer gen-token" || return sa_json(Dict("message" => "Bad credentials"); status = 401)
        return sa_json(SA_GEN_PROFILE[])
    end
    sa_json(Dict("error" => "not found"); status = 404)
end

const SA_ADAPTER_MODE = Dict{Symbol,Any}()
struct SaTestAdapter571 <: Juango.SocialAccountAdapter end
Juango.is_open_for_signup(::SaTestAdapter571, req, sl) = !get(SA_ADAPTER_MODE, :closed, false)
function Juango.populate_user(a::SaTestAdapter571, req, sl, data)
    u = invoke(Juango.populate_user, Tuple{Juango.SocialAccountAdapter,Any,Any,Any}, a, req, sl, data)
    u.first_name = "Populated"
    u
end
Juango.is_email_verified(::SaTestAdapter571, app, email) = endswith(email, "@trusted.example")
Juango.on_authentication_error(::SaTestAdapter571, req, app; error = nothing, kw...) =
    get(SA_ADAPTER_MODE, :custom_error, false) ? HttpResponse("custom error: " * string(error); status = 418) : nothing
Juango.get_connect_redirect_url(::SaTestAdapter571, req, account) = "/connected/" * account.provider * "/"
Juango.validate_disconnect(::SaTestAdapter571, account, accounts) =
    get(SA_ADAPTER_MODE, :no_disconnect, false) ? throw(Juango.ValidationError("Not today.")) : nothing

# (#571) after allauth's tests: the providers' mocked profiles (tests/apps/socialaccount/providers/*/tests.py, with
# get_expected_to_str), whole logins with a provider's endpoints faked, the adapter (tests/apps/socialaccount/test_adapter.py),
# the template tags (test_tags), SOCIALACCOUNT_EMAIL_VERIFICATION, QUERY_EMAIL, REAUTHENTICATION_REQUIRED,
# OPENID_CONNECT_URL_PREFIX, SOCIALACCOUNT_STR and FORMS
@testset "django-allauth: adapter, more providers, template tags, settings (#571)" begin
    P = Juango.SOCIAL_PROVIDERS
    # discord
    d = Dict{String,Any}("id" => "80351110224678912", "username" => "nelly", "discriminator" => "0", "global_name" => "Nelly",
                         "verified" => true, "email" => "nelly@example.com")
    @test P["discord"].extract_uid(d) == "80351110224678912" && P["discord"].to_str(d) == "Nelly" &&
          P["discord"].extract_email_addresses(d) == [("nelly@example.com", true, true)]
    @test P["discord"].to_str(Dict{String,Any}("username" => "Nelly", "discriminator" => "1337")) == "Nelly#1337"
    @test isempty(P["discord"].extract_email_addresses(merge(d, Dict{String,Any}("verified" => false))))
    # twitch ({"data": [...]}) and X ({"data": {...}})
    tw = P["twitch"].fetch_extra(P["twitch"], nothing, "", Dict{String,Any}("data" => [Dict("id" => "44322889", "login" => "dallas",
                                                                                         "display_name" => "dallas", "email" => "login@provider.com")]))
    @test P["twitch"].extract_uid(tw) == "44322889" && P["twitch"].to_str(tw) == "dallas" && P["twitch"].extract_common_fields(tw)[:email] == "login@provider.com"
    x = P["twitter_oauth2"].fetch_extra(P["twitter_oauth2"], nothing, "", Dict{String,Any}("data" => Dict("id" => "1301152652357595137",
                                                                                                 "username" => "realllkk520", "name" => "realllkk520")))
    @test P["twitter_oauth2"].extract_uid(x) == "1301152652357595137" && P["twitter_oauth2"].to_str(x) == "realllkk520"
    # facebook: its "verified" doesn't verify the address
    fb = Dict{String,Any}("id" => "630595557", "name" => "Raymond Penners", "first_name" => "Raymond", "last_name" => "Penners",
                          "email" => "raymond.penners@example.com", "username" => "raymond.penners", "verified" => true)
    @test P["facebook"].extract_email_addresses(fb) == [("raymond.penners@example.com", false, true)] && P["facebook"].to_str(fb) == "raymond.penners"
    # slack: team and user ids
    sl = Dict{String,Any}("https://slack.com/team_id" => "T12345", "https://slack.com/user_id" => "U0G9QF9C6", "email" => "krane@slack-corp.com",
                          "email_verified" => true, "name" => "krane")
    @test P["slack"].extract_uid(sl) == "T12345_U0G9QF9C6" && P["slack"].extract_email_addresses(sl) == [("krane@slack-corp.com", true, true)]
    @test P["slack"].extract_uid(Dict{String,Any}("team" => Dict("id" => "T1"), "user" => Dict("id" => "U1"))) == "T1_U1"
    # apple: the name from the first callback
    ap = Dict{String,Any}("sub" => "000313.c9720f41e9434e18987a.1218", "email" => "x@privaterelay.appleid.com", "email_verified" => "true",
                          "name" => Dict("firstName" => "A", "lastName" => "B"))
    c = P["apple"].extract_common_fields(ap)
    @test c[:first_name] == "A" && c[:last_name] == "B" && P["apple"].extract_email_addresses(ap) == [("x@privaterelay.appleid.com", true, true)]
    @test P["dropbox"].extract_uid(Dict{String,Any}("account_id" => "dbid:x", "name" => Dict("display_name" => "D"), "email" => "allauth@example.com")) == "dbid:x"
    @test P["spotify"].extract_common_fields(Dict{String,Any}("id" => "s", "display_name" => "S", "email" => "email@example.com"))[:email] == "email@example.com"
    @test P["okta"].extract_common_fields(Dict{String,Any}("email" => "o@example.com", "family_name" => "F", "given_name" => "G",
                                                           "preferred_username" => "okta@example.com"))[:username] == "okta"
    for id in ("apple", "facebook", "discord", "slack", "linkedin", "twitter_oauth2", "twitch", "reddit", "spotify", "dropbox", "bitbucket_oauth2", "okta", "auth0")
        @test haskey(P, id)
    end

    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :ROOT_URLCONF, :LOGIN_URL, :LOGIN_REDIRECT_URL, :SOCIALACCOUNT_PROVIDERS, :SOCIALACCOUNT_REQUESTS_TIMEOUT))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.socialaccount"]), LOGIN_URL = "/login/", LOGIN_REDIRECT_URL = "/sa_home/")
    try
        configure!(ROOT_URLCONF = [path("accounts/", socialaccount_urls()),
                                   path("sa_whoami/", req -> HttpResponse(is_authenticated(req.user) ? req.user.username : "anonymous"))])
        migrate(verbose = false)
        srv = Juango.HTTP.serve!(sa_provider, "127.0.0.1", 0; listenany = true)
        try
            SA_SRV[] = "http://127.0.0.1:$(Juango.HTTP.port(srv))"
            @test Juango.HTTP.get(SA_SRV[] * "/gen/nope"; status_exception = false).status == 404
            gen(p) = Dict(:APP => Dict(:client_id => "gid-" * p, :secret => "gsecret"), :AUTHORIZE_URL => SA_SRV[] * "/gen/authorize",
                          :ACCESS_TOKEN_URL => SA_SRV[] * "/gen/token", :PROFILE_URL => SA_SRV[] * "/gen/me")
            configure!(SOCIALACCOUNT_REQUESTS_TIMEOUT = 120, SOCIALACCOUNT_PROVIDERS = Dict("discord" => gen("discord"), "twitch" => gen("twitch"),
                "github" => Dict(:APP => Dict(:client_id => "ghid", :secret => "ghsecret"), :AUTHORIZE_URL => SA_SRV[] * "/gh/authorize",
                                 :ACCESS_TOKEN_URL => SA_SRV[] * "/gh/token", :PROFILE_URL => SA_SRV[] * "/gh/user"),
                "openid_connect" => Dict(:APPS => [Dict(:provider_id => "fakeid", :name => "Fake ID", :client_id => "cid", :secret => "csecret",
                                                        :settings => Dict(:server_url => SA_SRV[] * "/fake"))])))
            # a whole Discord login, its verified address; QUERY_EMAIL adds the provider's email scope
            SA_GEN_PROFILE[] = Dict("id" => "80351110224678912", "username" => "sa_nelly", "global_name" => "Nelly", "verified" => true,
                                    "email" => "sa_nelly@example.com")
            c = Client()
            r = override_settings(() -> post(c, "/accounts/discord/login/", Dict{String,String}()), SOCIALACCOUNT_QUERY_EMAIL = true)
            loc = Juango.getheader(r, "Location")
            q = Dict(Juango.parse_querystring(split(loc, '?')[2]))
            @test q["scope"] == "identify email"
            r = get(c, sa_authorize(loc, "x"))
            @test r.status == 302 && sa_who(c) == "sa_nelly"
            acct = only(collect(filter(SocialAccount; provider = "discord")))
            @test string(acct) == "Nelly"                                      # (the provider's to_str)
            @test exists(filter(EmailAddress; email = "sa_nelly@example.com", verified = true))
            override_settings(SOCIALACCOUNT_STR = a -> "acct " * a.uid) do
                @test string(acct) == "acct 80351110224678912"
            end
            # the template tags
            t(src, ctx = Dict{String,Any}()) = render(Template("{% load socialaccount %}" * src), ctx)
            @test t("{% provider_login_url \"github\" process=\"connect\" next=\"/x/\" %}") == "/accounts/github/login/?process=connect&amp;next=%2Fx%2F"
            @test t("{% provider_login_url \"fakeid\" %}") == "/accounts/oidc/fakeid/login/"
            @test t("{% get_providers as ps %}{% for p in ps %}{{ p.id }},{% endfor %}") |> x -> sort(split(x, ',', keepempty = false)) == ["discord", "fakeid", "github", "twitch"]
            u = get(get_user_model(); username = "sa_nelly")
            @test t("{% get_social_accounts u as accts %}{% for a in accts.discord %}{{ a.uid }}{% endfor %}", Dict{String,Any}("u" => u)) == "80351110224678912"

            # the adapter: closed signups, populate_user, is_email_verified, on_authentication_error, connect redirect, validate_disconnect
            configure!(SOCIALACCOUNT_ADAPTER = SaTestAdapter571())
            try
                @test Juango.get_social_adapter() isa SaTestAdapter571
                SA_GEN_PROFILE[] = Dict("id" => "t1", "login" => "sa_tw", "display_name" => "Tw Itch", "email" => "sa_tw@trusted.example")
                SA_ADAPTER_MODE[:closed] = true
                c = Client()
                r = get(c, sa_authorize(Juango.getheader(post(c, "/accounts/twitch/login/", Dict{String,String}()), "Location"), "x"))
                @test r.status == 200 && occursin("Sign Up Closed", text(r)) && sa_who(c) == "anonymous"
                SA_ADAPTER_MODE[:closed] = false
                c = Client()
                r = get(c, sa_authorize(Juango.getheader(post(c, "/accounts/twitch/login/", Dict{String,String}()), "Location"), "x"))
                @test r.status == 302 && sa_who(c) == "sa_tw"
                tw_u = get(get_user_model(); username = "sa_tw")
                @test tw_u.first_name == "Populated" && exists(filter(EmailAddress; user = tw_u, email = "sa_tw@trusted.example", verified = true))
                SA_ADAPTER_MODE[:custom_error] = true
                r = get(Client(), "/accounts/twitch/login/callback/?error=server_error&state=x")
                @test r.status == 418 && text(r) == "custom error: server_error"
                SA_ADAPTER_MODE[:custom_error] = false
                # connecting: the adapter's redirect
                SA_USERS["sub-571"] = Dict{String,Any}("email" => "sa_571@example.com", "email_verified" => true, "preferred_username" => "sa_571")
                r = sa_login(c, "sub-571"; url = "/accounts/oidc/fakeid/login/", data = Dict("process" => "connect"))
                @test r.status == 302 && Juango.getheader(r, "Location") == "/connected/fakeid/"
                # disconnecting: the adapter refuses
                SA_ADAPTER_MODE[:no_disconnect] = true
                a571 = only(collect(filter(SocialAccount; uid = "sub-571")))
                post(c, "/accounts/social/connections/", Dict("account" => string(a571.id)))
                @test exists(filter(SocialAccount; id = a571.id))
                SA_ADAPTER_MODE[:no_disconnect] = false
                # REAUTHENTICATION_REQUIRED: a login too long ago must log in again first
                update!(filter(get_user_model(); id = tw_u.id); last_login = Juango.timezone_now() - Dates.Hour(1))
                override_settings(SOCIALACCOUNT_REAUTHENTICATION_REQUIRED = true) do
                    r = post(c, "/accounts/social/connections/", Dict("account" => string(a571.id)))
                    @test r.status == 302 && startswith(Juango.getheader(r, "Location"), "/login/") && exists(filter(SocialAccount; id = a571.id))
                end
                r = post(c, "/accounts/social/connections/", Dict("account" => string(a571.id)))
                @test !exists(filter(SocialAccount; id = a571.id))
            finally
                configure!(SOCIALACCOUNT_ADAPTER = nothing)
                empty!(SA_ADAPTER_MODE)
            end

            # SOCIALACCOUNT_EMAIL_VERIFICATION = "mandatory": an unverified address isn't logged in until its link is followed
            override_settings(SOCIALACCOUNT_EMAIL_VERIFICATION = "mandatory") do
                SA_USERS["sub-mand"] = Dict{String,Any}("email" => "sa_mand@example.com", "email_verified" => false, "preferred_username" => "sa_mand")
                empty!(Juango.outbox)
                c = Client()
                r = sa_login(c, "sub-mand")
                @test r.status == 200 && occursin("Verify Your Email Address", text(r)) && sa_who(c) == "anonymous"
                m = only(Juango.outbox)
                link = match(r"http://testserver(\S+)", m.body)[1]
                r = get(c, link)
                @test r.status == 302 && sa_who(c) == "sa_mand"
                @test exists(filter(EmailAddress; email = "sa_mand@example.com", verified = true))
                @test get(Client(), "/accounts/social/confirm-email/forged/").status == 400
                # (verified now: the next login goes straight in)
                c = Client()
                @test sa_login(c, "sub-mand").status == 302 && sa_who(c) == "sa_mand"
            end

            # SOCIALACCOUNT_FORMS["signup"]: the project's form (with username and email)
            seen = Ref(false)
            myform(fields; data, initial, sociallogin) = (seen[] = true; Form(vcat(fields, [:agree => BooleanField(label = "Agree")]); data = data, initial = initial))
            override_settings(SOCIALACCOUNT_FORMS = Dict("signup" => myform), SOCIALACCOUNT_AUTO_SIGNUP = false) do
                SA_USERS["sub-form"] = Dict{String,Any}("email" => "sa_form@example.com", "email_verified" => true, "preferred_username" => "sa_form")
                c = Client()
                r = sa_login(c, "sub-form")
                @test r.status == 302 && Juango.getheader(r, "Location") == "/accounts/social/signup/"
                r = get(c, "/accounts/social/signup/")
                @test seen[] && occursin("agree", text(r))
                r = post(c, "/accounts/social/signup/", Dict("username" => "sa_form", "email" => "sa_form@example.com", "agree" => "on"))
                @test r.status == 302 && sa_who(c) == "sa_form"
            end
        finally
            Juango.HTTP.forceclose(srv)
        end
        # SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX
        override_settings(SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX = "openid",
                          SOCIALACCOUNT_PROVIDERS = Dict("openid_connect" => Dict(:APPS => [Dict(:provider_id => "pfx", :name => "P", :client_id => "c",
                                                                                                   :settings => Dict(:AUTHORIZE_URL => "http://x/a"))]))) do
            configure!(ROOT_URLCONF = [path("accounts/", socialaccount_urls())])
            @test provider_login_url("pfx") == "/accounts/openid/pfx/login/"
        end
    finally
        for M in (SocialToken, SocialAccount, SocialApp, EmailAddress)
            delete!(objects(M))
        end
        delete!(filter(get_user_model(); username__startswith = "sa_"))
        configure!(; (k => v for (k, v) in old)...)
    end
end

# --- #590: ES256 (RFC 6979's P-256/SHA-256 vectors), Sign in with Apple's client secret, OAuth 1.0a (Twitter's documented
# signature example; a whole login against a small OAuth1 provider), SOCIALACCOUNT_ONLY ---------------------------------
# (an Apple-style .p8 key made with Python cryptography, and its public point)
const SA_APPLE_P8 = """
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgmBaA2DqLFcQJO5rV
LiVtnJvanH8Sn7uZRQM1x8JuomqhRANCAARdTpCsY5oc4Tnw7SilZzm93oUz87xK
OX0bymzeRz66gcMcaWJXkY8FoD5NPYP93fkujezlDojZ0+Vt0wtLqBts
-----END PRIVATE KEY-----
"""
const SA_APPLE_SEC1 = """
-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIJgWgNg6ixXECTua1S4lbZyb2px/Ep+7mUUDNcfCbqJqoAoGCCqGSM49
AwEHoUQDQgAEXU6QrGOaHOE58O0opWc5vd6FM/O8Sjl9G8ps3kc+uoHDHGliV5GP
BaA+TT2D/d35Lo3s5Q6I2dPlbdMLS6gbbA==
-----END EC PRIVATE KEY-----
"""
const SA_APPLE_P8_ENC = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIH0MF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBDB0l6pj+CXpmvl/82Q
bdpnAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQay1jg1TpiH1KkBqI
vluoeASBkHT2NTVrbd4ZnHUJAuY+EWMTxIw4KvxV1mcYr8p95BV91kPU/LnU4ewo
xphhUoYEOPCaSgWP0WWZxYhk7+bOys9ThN7BEDQWovbLi0budY9btBDmOVLKLseG
ZOEjiz19jRRN57IqfkdcA6FmZa4vJhTdXbaRmKTtGq1shaSV30B5MMbkKvUx8EDE
0vaZeLjRDw==
-----END ENCRYPTED PRIVATE KEY-----
"""
const SA_APPLE_PUB = (parse(BigInt, "5d4e90ac639a1ce139f0ed28a56739bdde8533f3bc4a397d1bca6cde473eba81"; base = 16),
                      parse(BigInt, "c31c696257918f05a03e4d3d83fdddf92e8dece50e88d9d3e56dd30b4ba81b6c"; base = 16))
const SA_APPLE_LOG = Any[]
# Apple's token endpoint: the client secret must be an ES256 JWT from the team for the client, signed by the key above
function sa_fake_apple(method, rest, f, auth)
    rest == "token" || return sa_json(Dict("error" => "not found"); status = 404)
    cs = get(f, "client_secret", "")
    parts = split(cs, '.')
    length(parts) == 3 || return sa_json(Dict("error" => "invalid_client"); status = 400)
    h = Juango.JSON.parse(String(Juango.urlsafe_base64_decode(parts[1])))
    claims = Juango.JSON.parse(String(Juango.urlsafe_base64_decode(parts[2])))
    push!(SA_APPLE_LOG, (h, claims, f))
    ok = Juango.p256_verify(SA_APPLE_PUB, parts[1] * "." * parts[2], Juango.urlsafe_base64_decode(parts[3])) && h["alg"] == "ES256" &&
         h["kid"] == "KEYID123" && claims["iss"] == "TEAMID" && claims["sub"] == "com.example.web" && claims["aud"] == "https://appleid.apple.com" &&
         claims["exp"] > time() && get(f, "client_id", "") == "com.example.web"
    ok || return sa_json(Dict("error" => "invalid_client"); status = 400)
    c = pop!(SA_CODES, get(f, "code", ""), nothing)
    c === nothing && return sa_json(Dict("error" => "invalid_grant"); status = 400)
    idt = sa_jwt(Dict("iss" => "https://appleid.apple.com", "aud" => "com.example.web", "sub" => c["sub"], "exp" => round(Int, time()) + 300,
                      "iat" => round(Int, time()), "nonce" => c["nonce"], "email" => "sa_apple@privaterelay.appleid.com", "email_verified" => "true"))
    sa_json(Dict("access_token" => "apple-at", "token_type" => "Bearer", "expires_in" => 3600, "id_token" => idt))
end

# a small OAuth 1.0a provider (X/Twitter's endpoints): every request's HMAC-SHA1 signature checked
const SA_O1 = Dict{String,Any}()
const SA_O1_LOG = Any[]
function sa_o1_params(auth)
    startswith(auth, "OAuth ") || return nothing
    Dict(String(m[1]) => Juango.percent_decode(m[2]) for m in eachmatch(r"([a-z_]+)=\"([^\"]*)\"", auth))
end
function sa_fake_oauth1(hreq, rest)
    p = sa_o1_params(Juango.HTTP.header(hreq, "Authorization", ""))
    p === nothing && return Juango.HTTP.Response(401, "no OAuth header")
    url = SA_SRV[] * hreq.target
    tsec = rest == "request_token" ? "" : rest == "access_token" ? get(SA_O1, "rt_secret", "") : get(SA_O1, "at_secret", "")
    sig = pop!(p, "oauth_signature", "")
    push!(SA_O1_LOG, (rest, p))
    want = Juango.oauth1_signature(hreq.method, url, collect(p); consumer_secret = "o1secret", token_secret = tsec)
    (want == sig && p["oauth_consumer_key"] == "o1key" && p["oauth_signature_method"] == "HMAC-SHA1") ||
        return Juango.HTTP.Response(401, "bad signature")
    if rest == "request_token"
        SA_O1["callback"] = p["oauth_callback"]
        SA_O1["rt_secret"] = "rts-" * Juango.random_string(6)
        return Juango.HTTP.Response(200, "oauth_token=rt-1&oauth_token_secret=$(SA_O1["rt_secret"])&oauth_callback_confirmed=true")
    elseif rest == "access_token"
        (p["oauth_token"] == "rt-1" && get(p, "oauth_verifier", "") == "ver-1") || return Juango.HTTP.Response(401, "bad verifier")
        SA_O1["at_secret"] = "ats-1"
        return Juango.HTTP.Response(200, "oauth_token=at-1&oauth_token_secret=ats-1&user_id=12345&screen_name=sa_xuser")
    elseif startswith(rest, "verify_credentials")
        p["oauth_token"] == "at-1" || return Juango.HTTP.Response(401, "bad token")
        d = Dict("id" => 12345, "id_str" => "12345", "screen_name" => "sa_xuser", "name" => "X User")
        occursin("include_email=true", hreq.target) && (d["email"] = "sa_xuser@example.com")
        return sa_json(d)
    end
    Juango.HTTP.Response(404, "")
end

@testset "django-allauth: ES256 and Apple's client secret, OAuth 1.0a providers, SOCIALACCOUNT_ONLY (#590)" begin
    # --- ECDSA P-256 with SHA-256: RFC 6979 A.2.5's key, public key and deterministic signatures ---
    x = parse(BigInt, "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721"; base = 16)
    Q = Juango.p256_public_key(x)
    @test Q == (parse(BigInt, "60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6"; base = 16),
                parse(BigInt, "7903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299"; base = 16))
    @test bytes2hex(Juango.p256_sign(x, "sample")) == "efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716" *
                                                     "f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8"
    @test bytes2hex(Juango.p256_sign(x, "test")) == "f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367" *
                                                   "019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"
    @test Juango.p256_verify(Q, "sample", Juango.p256_sign(x, "sample")) && !Juango.p256_verify(Q, "samplf", Juango.p256_sign(x, "sample"))
    # (keys from PEM: PKCS#8, as Apple's .p8, and SEC1; not an RSA one)
    d = Juango.ec_private_key(SA_APPLE_P8)
    @test Juango.p256_public_key(d) == SA_APPLE_PUB && Juango.ec_private_key(SA_APPLE_SEC1) == d
    # (#596: through OpenSSL; a signature `openssl dgst -sha256 -sign` made, its DER as JWS's r ‖ s; an encrypted .p8)
    osig = hex2bytes("3044022035a6824eec7cad4852a6cd2d3342356f5e2326eceda5807212ce9976fc7251ac02203448f6d3dc10d92bca5f78f3ef4f507174df03fb81f23fcf03902ff0a5d6e9db")
    raw = Juango.ecdsa_der_to_raw(osig)
    @test length(raw) == 64 && Juango.ecdsa_raw_to_der(raw) == osig
    @test Juango.p256_verify(SA_APPLE_PUB, "hello.world", raw) && Juango.p256_verify(d, "hello.world", raw) && !Juango.p256_verify(d, "hello.world!", raw)
    @test Juango.ec_private_key(SA_APPLE_P8_ENC; password = "applepw") == d && d isa Juango.CryptoKey
    @test_throws Juango.ImproperlyConfigured Juango.ec_private_key(SA_APPLE_P8_ENC)
    @test !Juango.p256_verify(d, "hello.world", raw[1:63]) && !Juango.rs256_verify(d, "hello.world", raw)
    @test_throws Juango.ImproperlyConfigured Juango.ec_private_key("-----BEGIN RSA PRIVATE KEY-----\nMAA=\n-----END RSA PRIVATE KEY-----")
    # --- Apple's client secret, as allauth's AppleOAuth2Client.generate_client_secret makes it ---
    P = Juango.SOCIAL_PROVIDERS
    app = Juango.ResolvedApp(P["apple"], "apple", "Apple", "com.example.web,com.example.ios", "KEYID123", "TEAMID",
                             Dict{Symbol,Any}(:certificate_key => SA_APPLE_P8), nothing)
    cs = Juango.apple_client_secret(app; now = 1767225600)
    h, c, sg = split(cs, '.')
    @test Juango.JSON.parse(String(Juango.urlsafe_base64_decode(h))) == Dict("kid" => "KEYID123", "alg" => "ES256")
    @test Juango.JSON.parse(String(Juango.urlsafe_base64_decode(c))) == Dict("iss" => "TEAMID", "aud" => "https://appleid.apple.com",
                                                                            "sub" => "com.example.web", "iat" => 1767225600, "exp" => 1767229200)
    @test Juango.p256_verify(SA_APPLE_PUB, h * "." * c, Juango.urlsafe_base64_decode(sg))
    @test Juango.sa_client_id(app) == "com.example.web" && Juango.sa_client_secret(app) != "KEYID123"
    @test_throws Juango.ImproperlyConfigured Juango.apple_client_secret(Juango.ResolvedApp(P["apple"], "apple", "Apple", "c", "k", "", app.settings, nothing))
    @test_throws Juango.ImproperlyConfigured Juango.apple_client_secret(Juango.ResolvedApp(P["apple"], "apple", "Apple", "c", "k", "T", Dict{Symbol,Any}(), nothing))
    # --- OAuth 1.0a: X's documented example ("Creating a signature") ---
    @test Juango.oauth1_signature("POST", "https://api.twitter.com/1.1/statuses/update.json?include_entities=true",
              ["status" => "Hello Ladies + Gentlemen, a signed OAuth request!", "oauth_consumer_key" => "xvz1evFS4wEEPTGEFPHBog",
               "oauth_nonce" => "kYjzVBB8Y0ZFabxSWbWovY3uYSQ2pTgmZeNu2VS4cg", "oauth_signature_method" => "HMAC-SHA1",
               "oauth_timestamp" => "1318622958", "oauth_token" => "370773112-GmHxMAgYyLbNEtIKZeRNFsMKPR9EyMZeS9weJAEb", "oauth_version" => "1.0"];
              consumer_secret = "kAcSOqF21Fu85e7zjz7ZN2U4ZRhfV3WpwPAoE3Z7kBw", token_secret = "LswwdoUaIvS8ltyTt5jkRh4J50vUPVVHtR2YPi5kE") ==
          "hCtSmYh+iHYCEqBWrE7C7hYmtUk="
    for id in ("twitter", "tumblr", "openstreetmap", "discogs")
        @test P[id].oauth1 && !isempty(P[id].request_token_url)
    end
    tb = P["tumblr"].fetch_extra(P["tumblr"], nothing, "", Dict{String,Any}("response" => Dict("user" => Dict("name" => "derekg",
                                 "blogs" => [Dict("uuid" => "t:a", "primary" => false), Dict("uuid" => "t:b", "primary" => true)]))))
    @test P["tumblr"].extract_uid(tb) == "t:b" && P["tumblr"].extract_common_fields(tb)[:first_name] == "derekg" && P["tumblr"].to_str(tb) == "derekg"
    osm = P["openstreetmap"].fetch_extra(P["openstreetmap"], nothing, "", Dict{String,Any}("user" => Dict("id" => 1, "display_name" => "Steve")))
    @test P["openstreetmap"].extract_uid(osm) == "1" && P["openstreetmap"].extract_common_fields(osm)[:username] == "Steve"

    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :ROOT_URLCONF, :LOGIN_URL, :LOGIN_REDIRECT_URL, :SOCIALACCOUNT_PROVIDERS,
                                                         :SOCIALACCOUNT_REQUESTS_TIMEOUT, :SOCIALACCOUNT_STORE_TOKENS))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.socialaccount"]), LOGIN_URL = "/login/", LOGIN_REDIRECT_URL = "/sa_home/")
    try
        configure!(ROOT_URLCONF = [path("accounts/", socialaccount_urls()),
                                   path("sa_whoami/", req -> HttpResponse(is_authenticated(req.user) ? req.user.username : "anonymous"))])
        migrate(verbose = false)
        srv = Juango.HTTP.serve!(sa_provider, "127.0.0.1", 0; listenany = true)
        try
            SA_SRV[] = "http://127.0.0.1:$(Juango.HTTP.port(srv))"
            @test Juango.HTTP.get(SA_SRV[] * "/fake/jwks"; status_exception = false).status == 200
            configure!(SOCIALACCOUNT_REQUESTS_TIMEOUT = 120, SOCIALACCOUNT_STORE_TOKENS = true, SOCIALACCOUNT_PROVIDERS = Dict(
                "apple" => Dict(:APP => Dict(:client_id => "com.example.web,com.example.ios", :secret => "KEYID123", :key => "TEAMID",
                                             :settings => Dict(:certificate_key => SA_APPLE_P8)),
                                :AUTHORIZE_URL => SA_SRV[] * "/apple/authorize", :ACCESS_TOKEN_URL => SA_SRV[] * "/apple/token",
                                :JWKS_URI => SA_SRV[] * "/fake/jwks"),
                "twitter" => Dict(:APP => Dict(:client_id => "o1key", :secret => "o1secret"), :REQUEST_TOKEN_URL => SA_SRV[] * "/o1/request_token",
                                  :ACCESS_TOKEN_URL => SA_SRV[] * "/o1/access_token", :AUTHORIZE_URL => SA_SRV[] * "/o1/authenticate",
                                  :PROFILE_URL => SA_SRV[] * "/o1/verify_credentials.json", :AUTH_PARAMS => Dict("force_login" => "true"))))
            # --- a whole Sign in with Apple: the first client id in the redirect, a form_post callback, the ES256 secret ---
            c = Client()
            r = post(c, "/accounts/apple/login/", Dict{String,String}())
            loc = Juango.getheader(r, "Location")
            q = Dict(Juango.parse_querystring(split(loc, '?')[2]))
            @test r.status == 302 && q["client_id"] == "com.example.web" && q["response_mode"] == "form_post"
            cb = sa_authorize(loc, "000313.apple.sub")
            cbq = Dict(Juango.parse_querystring(split(cb, '?')[2]))
            r = post(c, split(cb, '?')[1], Dict("code" => cbq["code"], "state" => cbq["state"],
                                                "user" => "{\"name\": {\"firstName\": \"Ap\", \"lastName\": \"Ple\"}}"))
            @test r.status == 302 && sa_who(c) != "anonymous"
            hd, cl, f = last(SA_APPLE_LOG)
            @test hd["kid"] == "KEYID123" && cl["iss"] == "TEAMID" && f["client_id"] == "com.example.web"
            ua = only(collect(filter(SocialAccount; provider = "apple"))).user
            @test ua.email == "sa_apple@privaterelay.appleid.com" && ua.first_name == "Ap" && ua.last_name == "Ple"
            # --- a whole OAuth 1.0a login with X: request token, authorize (with AUTH_PARAMS), access token, profile ---
            empty!(SA_O1_LOG)
            c = Client()
            r = override_settings(() -> post(c, "/accounts/twitter/login/", Dict("next" => "/after-x/")), SOCIALACCOUNT_QUERY_EMAIL = true)
            loc = Juango.getheader(r, "Location")
            @test r.status == 302 && startswith(loc, SA_SRV[] * "/o1/authenticate?oauth_token=rt-1") && occursin("force_login=true", loc)
            @test SA_O1["callback"] == "http://testserver/accounts/twitter/login/callback/"
            r = override_settings(() -> get(c, "/accounts/twitter/login/callback/?oauth_token=rt-1&oauth_verifier=ver-1"), SOCIALACCOUNT_QUERY_EMAIL = true)
            @test r.status == 302 && Juango.getheader(r, "Location") == "/after-x/" && sa_who(c) == "sa_xuser"
            @test [l[1] for l in SA_O1_LOG] == ["request_token", "access_token", "verify_credentials.json"]
            xa = only(collect(filter(SocialAccount; provider = "twitter")))
            @test xa.uid == "12345" && string(xa) == "sa_xuser" && xa.extra_data["email"] == "sa_xuser@example.com" && xa.user.email == "sa_xuser@example.com"
            tok = only(collect(filter(SocialToken; account = xa)))
            @test tok.token == "at-1" && tok.token_secret == "ats-1"
            # (the request token is used up; a denied authorization is a cancelled login; a forged token fails)
            r = get(c, "/accounts/twitter/login/callback/?oauth_token=rt-1&oauth_verifier=ver-1")
            @test r.status == 200 && occursin("request token is unknown", text(r))
            r = get(Client(), "/accounts/twitter/login/callback/?denied=rt-9")
            @test r.status == 200 && occursin("Login cancelled", text(r))
            # (a refused request token: the error page)
            configure!(SOCIALACCOUNT_PROVIDERS = merge(settings.SOCIALACCOUNT_PROVIDERS,
                Dict("twitter" => Dict(:APP => Dict(:client_id => "o1key", :secret => "wrong"), :REQUEST_TOKEN_URL => SA_SRV[] * "/o1/request_token"))))
            r = post(Client(), "/accounts/twitter/login/", Dict{String,String}())
            @test r.status == 200 && occursin("Third-party login failure", text(r))
        finally
            Juango.HTTP.forceclose(srv)
        end
        # --- SOCIALACCOUNT_ONLY: auth_urls() keeps only login (no password posts) and logout; the last account stays ---
        override_settings(SOCIALACCOUNT_ONLY = true) do
            configure!(ROOT_URLCONF = [path("accounts/", Juango.auth_urls()), path("social/", socialaccount_urls())])
            @test get(Client(), "/accounts/login/").status == 200
            @test post(Client(), "/accounts/login/", Dict("username" => "sa_xuser", "password" => "x")).status == 403
            @test get(Client(), "/accounts/password_reset/").status == 404 && get(Client(), "/accounts/password_change/").status == 404
            xa = only(collect(filter(SocialAccount; provider = "twitter")))
            @test_throws Juango.ValidationError Juango.validate_disconnect(Juango.DefaultSocialAccountAdapter(), xa, [xa])
        end
        configure!(ROOT_URLCONF = [path("accounts/", Juango.auth_urls())])
        @test get(Client(), "/accounts/password_reset/").status == 200
    finally
        for M in (SocialToken, SocialAccount, SocialApp, EmailAddress)
            delete!(objects(M))
        end
        delete!(filter(get_user_model(); username__startswith = "sa_"))
        configure!(; (k => v for (k, v) in old)...)
    end
end
