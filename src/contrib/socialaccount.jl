# --- social login: OAuth2 and OpenID Connect providers (django-allauth's socialaccount) -------------------
#
#     INSTALLED_APPS = [..., "juango.socialaccount"]                # then migrate
#     SOCIALACCOUNT_PROVIDERS = Dict(
#         "google" => Dict(:APP => Dict(:client_id => "...", :secret => "...")),
#         "github" => Dict(:APP => Dict(:client_id => "...", :secret => "..."), :SCOPE => ["read:user", "user:email"]),
#         "openid_connect" => Dict(:APPS => [Dict(:provider_id => "keycloak", :name => "Keycloak", :client_id => "...",
#                                                 :secret => "...", :settings => Dict(:server_url => "https://id.example.com/realms/main"))]))
#     urlpatterns = [path("accounts/", socialaccount_urls()), ...]
#
# /accounts/google/login/ (a POST; a GET shows a page with the button, as allauth's SOCIALACCOUNT_LOGIN_ON_GET =
# false) sends the browser to the provider with a state (and PKCE, and an OpenID nonce) kept in the session.
# The provider sends it back to /accounts/google/login/callback/, which exchanges the code for a token, reads
# who the user is (the ID token, its signature checked against the provider's keys, and the userinfo or
# profile endpoint) and then logs in the user that SocialAccount(provider, uid) belongs to; or, for a new
# one, signs them up (SOCIALACCOUNT_AUTO_SIGNUP), or asks for a username and email first. ?process=connect,
# for a user already logged in, links the provider's account to theirs; /accounts/social/connections/ lists
# and removes links. Apps can also be SocialApp rows (the admin), as in allauth.

const SOCIALACCOUNT_SETTINGS = [:SOCIALACCOUNT_PROVIDERS => Dict{String,Any}(), :SOCIALACCOUNT_AUTO_SIGNUP => true,
                                :SOCIALACCOUNT_EMAIL_REQUIRED => false, :SOCIALACCOUNT_EMAIL_AUTHENTICATION => false,
                                :SOCIALACCOUNT_EMAIL_AUTHENTICATION_AUTO_CONNECT => false, :SOCIALACCOUNT_STORE_TOKENS => false,
                                :SOCIALACCOUNT_LOGIN_ON_GET => false, :SOCIALACCOUNT_REQUESTS_TIMEOUT => 5,
                                :SOCIALACCOUNT_STATE_TTL => 600, :SOCIALACCOUNT_ADAPTER => nothing,
                                :SOCIALACCOUNT_EMAIL_VERIFICATION => "optional", :SOCIALACCOUNT_FORMS => Dict{String,Any}(),
                                :SOCIALACCOUNT_ONLY => false, :SOCIALACCOUNT_QUERY_EMAIL => false,
                                :SOCIALACCOUNT_REAUTHENTICATION_REQUIRED => false, :SOCIALACCOUNT_REAUTHENTICATION_TIMEOUT => 300,
                                :SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX => "oidc", :SOCIALACCOUNT_STR => nothing]
sa_setting(k) = get(settings, k, Dict(SOCIALACCOUNT_SETTINGS)[k])

sa_empty_dict() = Dict{String,Any}()

@model struct SocialApp
    provider = CharField(max_length = 30, verbose_name = "provider")
    provider_id = CharField(max_length = 200, blank = true, default = "", verbose_name = "provider ID",
                            help_text = "For OpenID Connect apps: the id in their URLs (/accounts/oidc/<provider_id>/login/).")
    name = CharField(max_length = 40, verbose_name = "name")
    client_id = CharField(max_length = 191, verbose_name = "client id", help_text = "App ID, or consumer key")
    secret = CharField(max_length = 191, blank = true, default = "", verbose_name = "secret key",
                       help_text = "API secret, client secret, or consumer secret")
    key = CharField(max_length = 191, blank = true, default = "", verbose_name = "key", help_text = "Key")
    settings = JSONField(default = sa_empty_dict, blank = true)
    Meta(table = "juango_socialaccount_socialapp", app_label = "socialaccount", verbose_name = "social application",
         verbose_name_plural = "social applications")
end
Base.show(io::IO, a::SocialApp) = print(io, a.name)

@model struct SocialAccount
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE, related_name = :socialaccount_set)
    provider = CharField(max_length = 200, verbose_name = "provider")
    uid = CharField(max_length = 191, verbose_name = "uid")
    last_login = DateTimeField(auto_now = true, verbose_name = "last login")
    date_joined = DateTimeField(auto_now_add = true, verbose_name = "date joined")
    extra_data = JSONField(default = sa_empty_dict, verbose_name = "extra data")
    Meta(table = "juango_socialaccount_socialaccount", app_label = "socialaccount", unique_together = [(:provider, :uid)],
         verbose_name = "social account", verbose_name_plural = "social accounts")
end
# (SOCIALACCOUNT_STR: a function of the account; otherwise the provider's to_str: the email, username, ...)
Base.show(io::IO, a::SocialAccount) = print(io, sa_account_str(a))

@model struct SocialToken
    app = ForeignKey(SocialApp; null = true, blank = true, on_delete = :SET_NULL)
    account = ForeignKey(SocialAccount; on_delete = :CASCADE, related_name = :socialtoken_set)
    token = TextField(verbose_name = "token", help_text = "\"oauth_token\" (OAuth1) or access token (OAuth2)")
    token_secret = TextField(blank = true, default = "", verbose_name = "token secret",
                             help_text = "\"oauth_token_secret\" (OAuth1) or refresh token (OAuth2)")
    expires_at = DateTimeField(null = true, blank = true, default = nothing, verbose_name = "expires at")
    Meta(table = "juango_socialaccount_socialtoken", app_label = "socialaccount", unique_together = [(:app, :account)],
         verbose_name = "social application token", verbose_name_plural = "social application tokens")
end
Base.show(io::IO, t::SocialToken) = print(io, t.token)

"""
A user's email address, and whether it's verified (allauth's account.EmailAddress). A social signup or connect records
the provider's addresses, verified when the provider says so; SOCIALACCOUNT_EMAIL_AUTHENTICATION logs a social login
into the user with that address only when it's verified here (a local user's `email` field proves nothing: anyone can
type one). A project's own confirmation flow marks one with `verify_email!(user, email)`.
"""
@model struct EmailAddress
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE, related_name = :emailaddress_set)
    email = CharField(max_length = 254, verbose_name = "email address")
    verified = BooleanField(default = false, verbose_name = "verified")
    primary = BooleanField(default = false, verbose_name = "primary")
    Meta(table = "juango_socialaccount_emailaddress", app_label = "socialaccount", unique_together = [(:user, :email)],
         verbose_name = "email address", verbose_name_plural = "email addresses")
end
Base.show(io::IO, e::EmailAddress) = print(io, e.email)

"""
    verify_email!(user, email; primary = false) -> EmailAddress

Record `email` as the user's, verified (by the project's own flow: a link mailed to it, say): SOCIALACCOUNT_EMAIL_AUTHENTICATION
may then log a social login with that verified address into this user.
"""
function verify_email!(user, email::AbstractString; primary::Bool = false)
    e = first(filter(EmailAddress; user = user, email__iexact = email))
    e === nothing && return create(EmailAddress; user = user, email = String(email), verified = true, primary = primary)
    update!(filter(EmailAddress; id = e.id); verified = true, primary = primary || e.primary)
    refresh!(e)
end
# the provider's addresses, as the user's: verified when it says so (an address already there is marked verified, never unverified)
function sa_record_emails!(sl, u; primary = nothing)
    for (e, v, _) in sl.emails
        isempty(e) && continue
        old = first(filter(EmailAddress; user = u, email__iexact = e))
        if old === nothing
            create(EmailAddress; user = u, email = e, verified = v, primary = primary !== nothing && lowercase(e) == lowercase(primary))
        elseif v && !old.verified
            update!(filter(EmailAddress; id = old.id); verified = true)
        end
    end
end

# signals, as allauth's (sender: the user model; request, sociallogin)
const pre_social_login = Signal("pre_social_login")
const social_account_added = Signal("social_account_added")
const social_account_updated = Signal("social_account_updated")
const social_account_removed = Signal("social_account_removed")

# --- the adapter (SOCIALACCOUNT_ADAPTER) ---------------------------------------------------------------------

"""
    SocialAccountAdapter

How social logins behave, as allauth's SOCIALACCOUNT_ADAPTER: subtype `DefaultSocialAccountAdapter` (or this),
set `SOCIALACCOUNT_ADAPTER = MyAdapter()`, and define the methods to change: `is_open_for_signup(a, req, sl)`,
`is_auto_signup_allowed(a, req, sl)`, `new_user(a, req, sl)`, `populate_user(a, req, sl, data)`,
`save_user(a, req, sl; form = nothing)`, `adapter_pre_social_login(a, req, sl)` (allauth's `pre_social_login`), `validate_disconnect(a, account, accounts)`
(throw a ValidationError to refuse), `get_connect_redirect_url(a, req, account)`,
`on_authentication_error(a, req, app; error, exception, extra_context)` (return an HttpResponse to answer with
it), `is_email_verified(a, app, email)` and `can_authenticate_by_email(a, sl, email)`.
"""
abstract type SocialAccountAdapter end
"`DefaultSocialAccountAdapter()`: allauth's default behaviour (the adapter when SOCIALACCOUNT_ADAPTER is unset)."
struct DefaultSocialAccountAdapter <: SocialAccountAdapter end
"The configured SOCIALACCOUNT_ADAPTER."
function get_social_adapter()
    a = sa_setting(:SOCIALACCOUNT_ADAPTER)
    a === nothing && return DefaultSocialAccountAdapter()
    a isa SocialAccountAdapter && return a
    a isa Type && a <: SocialAccountAdapter && return a()
    throw(ImproperlyConfigured("SOCIALACCOUNT_ADAPTER must be a SocialAccountAdapter"))
end

# --- providers ----------------------------------------------------------------------------------------------

"""
    SocialProvider(id, name; authorize_url, access_token_url, profile_url, scope, pkce, oidc, oauth1, request_token_url, ...)

An OAuth2 or OpenID Connect provider, or with `oauth1 = true` an OAuth 1.0a one (`request_token_url` too; the profile
is fetched with an HMAC-SHA1 signed request). `extract_uid(data)`, `extract_common_fields(data)` (a Dict with :username,
:email, :first_name, :last_name, :name) and `extract_email_addresses(data)` (a vector of (email, verified,
primary)) read the provider's user data; `fetch_extra(provider, app, token, data)` may add to it (GitHub's
email list). Register your own with `register_provider!`.
"""
Base.@kwdef struct SocialProvider
    id::String
    name::String
    authorize_url::String = ""
    access_token_url::String = ""
    profile_url::String = ""
    scope::Vector{String} = String[]
    scope_delimiter::String = " "
    pkce::Bool = false
    oidc::Bool = false
    issuer::String = ""
    jwks_uri::String = ""
    token_auth::Symbol = :post            # (:post: client_secret in the body; :basic: HTTP Basic)
    profile_auth::Symbol = :bearer        # (:bearer: an Authorization header)
    extract_uid::Function = d -> string(d["sub"])
    extract_common_fields::Function = sa_oidc_common_fields
    extract_email_addresses::Function = sa_oidc_emails
    fetch_extra::Union{Nothing,Function} = nothing
    email_scope::Vector{String} = String[]  # (added to the scope with SOCIALACCOUNT_QUERY_EMAIL)
    to_str::Union{Nothing,Function} = nothing   # (an account's name: extra_data -> String, or nothing for the default)
    form_post::Bool = false                 # (the provider POSTs the callback: Apple's response_mode=form_post)
    oauth1::Bool = false                    # (#590: an OAuth 1.0a provider: request token, authorize, access token)
    request_token_url::String = ""
end
Base.show(io::IO, p::SocialProvider) = print(io, "SocialProvider(\"", p.id, "\")")

const SOCIAL_PROVIDERS = Dict{String,SocialProvider}()
"`register_provider!(p::SocialProvider)`: make `p.id` usable in SOCIALACCOUNT_PROVIDERS and the login URLs."
register_provider!(p::SocialProvider) = (SOCIAL_PROVIDERS[p.id] = p)

sa_str(d, k) = (v = get(d, k, nothing); v === nothing ? "" : string(v))
function sa_oidc_common_fields(d)
    Dict{Symbol,Any}(:username => sa_str(d, "preferred_username"), :email => sa_str(d, "email"),
                     :first_name => sa_str(d, "given_name"), :last_name => sa_str(d, "family_name"), :name => sa_str(d, "name"))
end
sa_truthy(v) = v === true || (v isa AbstractString && lowercase(v) == "true")
function sa_oidc_emails(d)
    e = sa_str(d, "email")
    isempty(e) ? Tuple{String,Bool,Bool}[] : [(e, sa_truthy(get(d, "email_verified", false)), true)]
end
function sa_split_name(name)
    parts = split(strip(name); limit = 2)
    (isempty(parts) ? "" : String(parts[1]), length(parts) > 1 ? String(parts[2]) : "")
end

register_provider!(SocialProvider(id = "openid_connect", name = "OpenID Connect", oidc = true, pkce = true,
                                  scope = ["openid", "profile", "email"]))
register_provider!(SocialProvider(id = "google", name = "Google", oidc = true, pkce = true,
    authorize_url = "https://accounts.google.com/o/oauth2/v2/auth", access_token_url = "https://oauth2.googleapis.com/token",
    profile_url = "https://openidconnect.googleapis.com/v1/userinfo", issuer = "https://accounts.google.com",
    jwks_uri = "https://www.googleapis.com/oauth2/v3/certs", scope = ["openid", "profile", "email"]))
register_provider!(SocialProvider(id = "github", name = "GitHub",
    authorize_url = "https://github.com/login/oauth/authorize", access_token_url = "https://github.com/login/oauth/access_token",
    profile_url = "https://api.github.com/user", scope = ["read:user", "user:email"],
    extract_uid = d -> string(d["id"]),
    extract_common_fields = function (d)
        first, last = sa_split_name(sa_str(d, "name"))
        Dict{Symbol,Any}(:username => sa_str(d, "login"), :email => sa_str(d, "email"), :first_name => first, :last_name => last,
                         :name => sa_str(d, "name"))
    end,
    extract_email_addresses = function (d)
        out = Tuple{String,Bool,Bool}[]
        for e in get(d, "emails", Any[])
            e isa AbstractDict && push!(out, (sa_str(e, "email"), sa_truthy(get(e, "verified", false)), sa_truthy(get(e, "primary", false))))
        end
        isempty(out) && !isempty(sa_str(d, "email")) && push!(out, (sa_str(d, "email"), false, true))
        out
    end,
    fetch_extra = function (p, app, token, d)
        # (the profile's email is only the public one: the list says which are verified, with user:email)
        r = sa_http("GET", replace(sa_endpoint(app, :profile_url), r"/user$" => "/user/emails");
                    headers = ["Authorization" => "token " * token, "Accept" => "application/json"])
        r.status == 200 && (d["emails"] = JSON.parse(String(copy(r.body))))
        d
    end))
register_provider!(SocialProvider(id = "microsoft", name = "Microsoft Graph", pkce = true,
    authorize_url = "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize",
    access_token_url = "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token",
    profile_url = "https://graph.microsoft.com/v1.0/me", scope = ["User.Read"],
    extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> Dict{Symbol,Any}(:username => sa_str(d, "userPrincipalName"),
                                                  :email => something(get(d, "mail", nothing), sa_str(d, "userPrincipalName")),
                                                  :first_name => sa_str(d, "givenName"), :last_name => sa_str(d, "surname"),
                                                  :name => sa_str(d, "displayName")),
    # (as allauth: Microsoft doesn't say an address is verified)
    extract_email_addresses = function (d)
        e = something(get(d, "mail", nothing), sa_str(d, "userPrincipalName"))
        isempty(e) || !occursin('@', e) ? Tuple{String,Bool,Bool}[] : [(string(e), false, true)]
    end))
register_provider!(SocialProvider(id = "gitlab", name = "GitLab", pkce = true,
    authorize_url = "https://gitlab.com/oauth/authorize", access_token_url = "https://gitlab.com/oauth/token",
    profile_url = "https://gitlab.com/api/v4/user", scope = ["read_user"],
    extract_uid = d -> string(d["id"]),
    extract_common_fields = function (d)
        first, last = sa_split_name(sa_str(d, "name"))
        Dict{Symbol,Any}(:username => sa_str(d, "username"), :email => sa_str(d, "email"), :first_name => first, :last_name => last,
                         :name => sa_str(d, "name"))
    end,
    extract_email_addresses = function (d)
        e = sa_str(d, "email")
        isempty(e) ? Tuple{String,Bool,Bool}[] : [(e, get(d, "confirmed_at", nothing) !== nothing, true)]
    end))

sa_email_list(e, verified) = isempty(e) ? Tuple{String,Bool,Bool}[] : [(String(e), verified, true)]
sa_common(; kw...) = Dict{Symbol,Any}(:username => "", :email => "", :first_name => "", :last_name => "", :name => "",
                                      (k => (v === nothing ? "" : string(v)) for (k, v) in kw)...)
# (a profile whose answer wraps the user: {"data": {...}} or {"data": [{...}]})
sa_unwrap_data(p, app, token, d) = (x = get(d, "data", nothing); x isa AbstractVector && !isempty(x) && (x = x[1]);
                                    x isa AbstractDict ? merge(d, Dict{String,Any}(x)) : d)

register_provider!(SocialProvider(id = "apple", name = "Apple", oidc = true, form_post = true,
    authorize_url = "https://appleid.apple.com/auth/authorize", access_token_url = "https://appleid.apple.com/auth/token",
    issuer = "https://appleid.apple.com", jwks_uri = "https://appleid.apple.com/auth/keys", scope = ["name", "email"],
    # (Apple has no userinfo endpoint: who the user is comes from the ID token, and the name from the first callback's `user`)
    extract_common_fields = function (d)
        n = get(d, "name", nothing)
        sa_common(; email = sa_str(d, "email"), first_name = n isa AbstractDict ? sa_str(n, "firstName") : "",
                  last_name = n isa AbstractDict ? sa_str(n, "lastName") : "")
    end,
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), sa_truthy(get(d, "email_verified", false)))))
register_provider!(SocialProvider(id = "facebook", name = "Facebook",
    authorize_url = "https://www.facebook.com/v19.0/dialog/oauth", access_token_url = "https://graph.facebook.com/v19.0/oauth/access_token",
    profile_url = "https://graph.facebook.com/v19.0/me?fields=id,email,name,first_name,last_name,short_name,picture",
    scope = ["email", "public_profile"], extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> sa_common(; email = sa_str(d, "email"), username = sa_str(d, "username"), first_name = sa_str(d, "first_name"),
                                          last_name = sa_str(d, "last_name"), name = sa_str(d, "name")),
    # (as allauth: Facebook's "verified" doesn't mean the address is)
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), false),
    to_str = d -> (u = sa_str(d, "username"); isempty(u) ? sa_str(d, "name") : u)))
register_provider!(SocialProvider(id = "discord", name = "Discord",
    authorize_url = "https://discord.com/api/oauth2/authorize", access_token_url = "https://discord.com/api/oauth2/token",
    profile_url = "https://discord.com/api/users/@me", scope = ["identify"], email_scope = ["email"],
    extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> sa_common(; email = sa_str(d, "email"), username = sa_str(d, "username"), name = sa_str(d, "username")),
    extract_email_addresses = d -> sa_truthy(get(d, "verified", false)) ? sa_email_list(sa_str(d, "email"), true) : Tuple{String,Bool,Bool}[],
    to_str = function (d)
        g = sa_str(d, "global_name")
        !isempty(g) && return g
        disc = sa_str(d, "discriminator")
        isempty(disc) || disc == "0" ? sa_str(d, "username") : sa_str(d, "username") * "#" * disc
    end))
register_provider!(SocialProvider(id = "slack", name = "Slack", oidc = true,
    authorize_url = "https://slack.com/openid/connect/authorize", access_token_url = "https://slack.com/api/openid.connect.token",
    profile_url = "https://slack.com/api/openid.connect.userInfo", issuer = "https://slack.com", jwks_uri = "https://slack.com/openid/connect/keys",
    scope = ["openid", "profile", "email"],
    extract_uid = function (d)
        t, u = sa_str(d, "https://slack.com/team_id"), sa_str(d, "https://slack.com/user_id")
        if isempty(t) || isempty(u)
            t, u = sa_str(get(d, "team", Dict()), "id"), sa_str(get(d, "user", Dict()), "id")
        end
        t * "_" * u
    end,
    extract_common_fields = d -> sa_common(; name = sa_str(d, "name"), email = sa_str(d, "email"), first_name = sa_str(d, "given_name"),
                                          last_name = sa_str(d, "family_name")),
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), sa_truthy(get(d, "email_verified", false)))))
register_provider!(SocialProvider(id = "linkedin", name = "LinkedIn", oidc = true,
    authorize_url = "https://www.linkedin.com/oauth/v2/authorization", access_token_url = "https://www.linkedin.com/oauth/v2/accessToken",
    profile_url = "https://api.linkedin.com/v2/userinfo", issuer = "https://www.linkedin.com/oauth",
    jwks_uri = "https://www.linkedin.com/oauth/openid/jwks", scope = ["openid", "profile", "email"]))
register_provider!(SocialProvider(id = "twitter_oauth2", name = "X", pkce = true, token_auth = :basic,
    authorize_url = "https://twitter.com/i/oauth2/authorize", access_token_url = "https://api.twitter.com/2/oauth2/token",
    profile_url = "https://api.twitter.com/2/users/me?user.fields=created_at,profile_image_url,verified", scope = ["users.read", "tweet.read"],
    extract_uid = d -> string(d["id"]), fetch_extra = sa_unwrap_data,
    extract_common_fields = d -> sa_common(; name = sa_str(d, "name"), username = sa_str(d, "username")),
    extract_email_addresses = d -> Tuple{String,Bool,Bool}[], to_str = d -> sa_str(d, "username")))
register_provider!(SocialProvider(id = "twitch", name = "Twitch", token_auth = :post,
    authorize_url = "https://id.twitch.tv/oauth2/authorize", access_token_url = "https://id.twitch.tv/oauth2/token",
    profile_url = "https://api.twitch.tv/helix/users", scope = ["user:read:email"], fetch_extra = sa_unwrap_data,
    extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> sa_common(; username = sa_str(d, "login"), name = sa_str(d, "display_name"), email = sa_str(d, "email")),
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), false), to_str = d -> sa_str(d, "login")))
register_provider!(SocialProvider(id = "reddit", name = "Reddit", token_auth = :basic,
    authorize_url = "https://www.reddit.com/api/v1/authorize", access_token_url = "https://www.reddit.com/api/v1/access_token",
    profile_url = "https://oauth.reddit.com/api/v1/me", scope = ["identity"], extract_uid = d -> string(d["name"]),
    extract_common_fields = d -> sa_common(; username = sa_str(d, "name")), extract_email_addresses = d -> Tuple{String,Bool,Bool}[],
    to_str = d -> sa_str(d, "name")))
register_provider!(SocialProvider(id = "spotify", name = "Spotify",
    authorize_url = "https://accounts.spotify.com/authorize", access_token_url = "https://accounts.spotify.com/api/token",
    profile_url = "https://api.spotify.com/v1/me", email_scope = ["user-read-email"], extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> sa_common(; name = sa_str(d, "display_name"), email = sa_str(d, "email")),
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), false)))
register_provider!(SocialProvider(id = "dropbox", name = "Dropbox", pkce = true,
    authorize_url = "https://www.dropbox.com/oauth2/authorize", access_token_url = "https://api.dropboxapi.com/oauth2/token",
    profile_url = "https://api.dropboxapi.com/2/users/get_current_account", extract_uid = d -> string(d["account_id"]),
    extract_common_fields = d -> sa_common(; name = sa_str(get(d, "name", Dict()), "display_name"), email = sa_str(d, "email")),
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), sa_truthy(get(d, "email_verified", false)))))
register_provider!(SocialProvider(id = "bitbucket_oauth2", name = "Bitbucket", token_auth = :basic,
    authorize_url = "https://bitbucket.org/site/oauth2/authorize", access_token_url = "https://bitbucket.org/site/oauth2/access_token",
    profile_url = "https://api.bitbucket.org/2.0/user", scope = ["account"], email_scope = ["email"], extract_uid = d -> string(d["account_id"]),
    extract_common_fields = d -> sa_common(; email = sa_str(d, "email"), username = sa_str(d, "username"), name = sa_str(d, "display_name")),
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), false)))
register_provider!(SocialProvider(id = "okta", name = "Okta", oidc = true, pkce = true,
    authorize_url = "{domain}/oauth2/v1/authorize", access_token_url = "{domain}/oauth2/v1/token", profile_url = "{domain}/oauth2/v1/userinfo",
    issuer = "{domain}", jwks_uri = "{domain}/oauth2/v1/keys", scope = ["openid", "profile", "email", "offline_access"],
    extract_common_fields = function (d)
        c = sa_common(; email = sa_str(d, "email"), last_name = sa_str(d, "family_name"), first_name = sa_str(d, "given_name"))
        pu = sa_str(d, "preferred_username")
        isempty(pu) || (c[:username] = first(split(pu, '@')))
        c
    end))
register_provider!(SocialProvider(id = "auth0", name = "Auth0", oidc = true, pkce = true,
    authorize_url = "{domain}/authorize", access_token_url = "{domain}/oauth/token", profile_url = "{domain}/userinfo",
    issuer = "{domain}/", jwks_uri = "{domain}/.well-known/jwks.json", scope = ["openid", "profile", "email"],
    extract_common_fields = d -> sa_common(; email = sa_str(d, "email"), username = sa_str(d, "username"), name = sa_str(d, "name"))))
# (#590) OAuth 1.0a providers, as allauth's: X/Twitter (its OAuth2 one is twitter_oauth2), Tumblr, OpenStreetMap, Discogs.
# For them `email_scope` is query parameters added to the profile URL with SOCIALACCOUNT_QUERY_EMAIL.
sa_oauth1_unwrap(path...) = (p, app, token, d) -> (x = d; for k in path; x = x[k]; end; Dict{String,Any}(x))
register_provider!(SocialProvider(id = "twitter", name = "X", oauth1 = true,
    request_token_url = "https://api.x.com/oauth/request_token", access_token_url = "https://api.x.com/oauth/access_token",
    authorize_url = "https://api.x.com/oauth/authenticate", profile_url = "https://api.x.com/1.1/account/verify_credentials.json",
    email_scope = ["include_email=true"], extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> sa_common(; username = sa_str(d, "screen_name"), name = sa_str(d, "name"), email = sa_str(d, "email")),
    extract_email_addresses = d -> sa_email_list(sa_str(d, "email"), false),
    to_str = d -> (n = sa_str(d, "screen_name"); isempty(n) ? nothing : n)))
register_provider!(SocialProvider(id = "tumblr", name = "Tumblr", oauth1 = true,
    request_token_url = "https://www.tumblr.com/oauth/request_token", access_token_url = "https://www.tumblr.com/oauth/access_token",
    authorize_url = "https://www.tumblr.com/oauth/authorize", profile_url = "https://api.tumblr.com/v2/user/info",
    fetch_extra = sa_oauth1_unwrap("response", "user"),
    extract_uid = d -> (bs = [b for b in get(d, "blogs", Any[]) if get(b, "primary", false) === true]; isempty(bs) ? "" : sa_str(bs[1], "uuid")),
    extract_common_fields = d -> sa_common(; first_name = sa_str(d, "name")), extract_email_addresses = d -> Tuple{String,Bool,Bool}[],
    to_str = d -> (n = sa_str(d, "name"); isempty(n) ? nothing : n)))
register_provider!(SocialProvider(id = "openstreetmap", name = "OpenStreetMap", oauth1 = true,
    request_token_url = "https://www.openstreetmap.org/oauth/request_token", access_token_url = "https://www.openstreetmap.org/oauth/access_token",
    authorize_url = "https://www.openstreetmap.org/oauth/authorize", profile_url = "https://api.openstreetmap.org/api/0.6/user/details.json",
    fetch_extra = sa_oauth1_unwrap("user"), extract_uid = d -> string(d["id"]),
    extract_common_fields = d -> sa_common(; username = sa_str(d, "display_name")), extract_email_addresses = d -> Tuple{String,Bool,Bool}[],
    to_str = d -> sa_str(d, "display_name")))
register_provider!(SocialProvider(id = "discogs", name = "discogs", oauth1 = true,
    request_token_url = "https://api.discogs.com/oauth/request_token", access_token_url = "https://api.discogs.com/oauth/access_token",
    authorize_url = "https://discogs.com/oauth/authorize", profile_url = "https://api.discogs.com/oauth/identity",
    extract_uid = d -> string(d["id"]), extract_common_fields = d -> sa_common(; username = sa_str(d, "username")),
    extract_email_addresses = d -> Tuple{String,Bool,Bool}[], to_str = d -> (n = sa_str(d, "username"); isempty(n) ? nothing : n)))

# --- apps: a provider with its client id and secret, from settings or a SocialApp row ------------------------

"A provider as configured: the id in the URLs, its client credentials and settings."
struct ResolvedApp
    provider::SocialProvider
    key::String                     # (the id in the URLs: the provider's, or an OpenID Connect app's provider_id)
    name::String
    client_id::String
    secret::String
    app_key::String                 # (#590: the app's `key`: Apple's team id, ...)
    settings::Dict{Symbol,Any}      # (the provider's SOCIALACCOUNT_PROVIDERS entry and the app's own settings)
    app::Union{Nothing,SocialApp}
end
Base.show(io::IO, a::ResolvedApp) = print(io, "<ResolvedApp: ", a.key, ">")

sa_symdict(d) = d === nothing ? Dict{Symbol,Any}() : Dict{Symbol,Any}(Symbol(k) => v for (k, v) in d)
sa_providers_setting() = sa_symdict(Dict(string(k) => v for (k, v) in sa_setting(:SOCIALACCOUNT_PROVIDERS)))

"""
    social_apps() -> Vector{ResolvedApp}

Every configured provider app: those in SOCIALACCOUNT_PROVIDERS (`:APP`, or `:APPS` for several, as allauth's),
then SocialApp rows not already there.
"""
function social_apps()
    require_app("socialaccount", "social_apps()")
    out = ResolvedApp[]
    for (pid, conf) in sa_providers_setting()
        p = get(SOCIAL_PROVIDERS, string(pid), nothing)
        p === nothing && throw(ImproperlyConfigured("SOCIALACCOUNT_PROVIDERS: no provider \"$pid\" (register it with register_provider!)"))
        c = sa_symdict(conf)
        apps = haskey(c, :APPS) ? collect(c[:APPS]) : haskey(c, :APP) ? [c[:APP]] : Any[]
        for a in apps
            a = sa_symdict(a)
            key = p.id == "openid_connect" ? string(get(a, :provider_id, "")) : p.id
            isempty(key) && throw(ImproperlyConfigured("SOCIALACCOUNT_PROVIDERS[\"openid_connect\"]: each app needs a provider_id"))
            st = merge(Dict{Symbol,Any}(k => v for (k, v) in c if !(k in (:APP, :APPS))), sa_symdict(get(a, :settings, nothing)))
            push!(out, ResolvedApp(p, key, string(get(a, :name, p.name)), string(a[:client_id]), string(get(a, :secret, "")),
                                   string(get(a, :key, "")), st, nothing))
        end
    end
    have = Set(a.key for a in out)
    for row in collect(objects(SocialApp))
        p = get(SOCIAL_PROVIDERS, row.provider, nothing)
        p === nothing && continue
        key = p.id == "openid_connect" ? row.provider_id : p.id
        (isempty(key) || key in have) && continue
        conf = sa_symdict(get(sa_setting(:SOCIALACCOUNT_PROVIDERS), p.id, nothing))
        st = merge(Dict{Symbol,Any}(k => v for (k, v) in conf if !(k in (:APP, :APPS))), sa_symdict(row.settings))
        push!(out, ResolvedApp(p, key, row.name, row.client_id, row.secret, row.key, st, row))
        push!(have, key)
    end
    out
end

"`get_social_app(key)`: the app whose URL id is `key` (\"google\", or an OpenID Connect provider_id); `nothing` if none."
function get_social_app(key::AbstractString)
    for a in social_apps()
        a.key == key && return a
    end
    nothing
end

# OpenID Connect discovery (cached for an hour)
const OIDC_DISCOVERY = Dict{String,Tuple{Float64,Dict{String,Any}}}()
const OIDC_LOCK = ReentrantLock()
function oidc_discovery(server_url::AbstractString)
    u = rstrip(server_url, '/')
    u = endswith(u, "/.well-known/openid-configuration") ? u : u * "/.well-known/openid-configuration"
    lock(OIDC_LOCK) do
        c = get(OIDC_DISCOVERY, u, nothing)
        c !== nothing && time() - c[1] < 3600 && return c[2]
        r = sa_http("GET", u; headers = ["Accept" => "application/json"])
        r.status == 200 || throw(SocialLoginError("OpenID Connect discovery failed: $u answered $(r.status)"))
        d = Dict{String,Any}(JSON.parse(String(copy(r.body))))
        OIDC_DISCOVERY[u] = (time(), d)
        d
    end
end

"An endpoint of the app: a setting (:AUTHORIZE_URL, ...), the OpenID discovery document, or the provider's own."
function sa_endpoint(a::ResolvedApp, which::Symbol)
    s = a.settings
    ov = get(s, Symbol(uppercase(string(which))), nothing)
    ov === nothing || return string(ov)
    if haskey(s, :server_url) && a.provider.oidc
        d = oidc_discovery(string(s[:server_url]))
        k = which === :authorize_url ? "authorization_endpoint" : which === :access_token_url ? "token_endpoint" :
            which === :profile_url ? "userinfo_endpoint" : which === :jwks_uri ? "jwks_uri" : which === :issuer ? "issuer" : ""
        return sa_str(d, k)
    end
    v = string(getfield(a.provider, which))
    # (Microsoft's tenant; Okta's and Auth0's domain: OKTA_BASE_URL / AUTH0_URL, or :DOMAIN)
    dom = string(something(get(s, :DOMAIN, nothing), get(s, :OKTA_BASE_URL, nothing), get(s, :AUTH0_URL, nothing), ""))
    dom = isempty(dom) || startswith(dom, "http") ? rstrip(dom, '/') : "https://" * rstrip(dom, '/')
    replace(v, "{tenant}" => string(get(s, :TENANT, get(s, :tenant, "common"))), "{domain}" => dom)
end

# --- HTTP, JWTs and RS256 -----------------------------------------------------------------------------------

"A social login that can't go on: the provider refused, or answered something unexpected."
struct SocialLoginError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SocialLoginError) = print(io, "SocialLoginError: ", e.msg)

function sa_http(method, url; headers = Pair{String,String}[], body = UInt8[])
    t = sa_setting(:SOCIALACCOUNT_REQUESTS_TIMEOUT)
    hs = vcat(Pair{String,String}["User-Agent" => "Juango"], Pair{String,String}[string(k) => string(v) for (k, v) in headers])
    try
        HTTP.request(method, url, hs, body; status_exception = false, retry = false, redirect = false,
                     connect_timeout = t, request_timeout = t)
    catch e
        e isa InterruptException && rethrow()
        throw(SocialLoginError("$(method) $(url) failed: $(sprint(showerror, e))"))
    end
end

sa_b64d(s) = urlsafe_base64_decode(s)
bytes_to_bigint(b) = isempty(b) ? big(0) : parse(BigInt, bytes2hex(b); base = 16)
bigint_to_bytes(n::BigInt, k::Integer) = hex2bytes(lpad(string(n; base = 16), 2k, '0'))
const RS256_DIGESTINFO = hex2bytes("3031300d060960864801650304020105000420")

"""
    rs256_verify(n, e, message, signature) -> Bool

Whether `signature` is `message`'s RSASSA-PKCS1-v1_5 SHA-256 signature (JWT's RS256) under the public key (n, e).
"""
function rs256_verify(n::BigInt, e::BigInt, message, signature::AbstractVector{UInt8})
    k = cld(ndigits(n; base = 2), 8)
    length(signature) == k || return false
    s = bytes_to_bigint(signature)
    s < n || return false
    em = bigint_to_bytes(powermod(s, e, n), k)
    expect = vcat(UInt8[0x00, 0x01], fill(0xff, k - 3 - length(RS256_DIGESTINFO) - 32), UInt8[0x00], RS256_DIGESTINFO,
                  SHA.sha256(Vector{UInt8}(codeunits(message))))
    consteq(em, expect)
end

# --- ECDSA on P-256 with SHA-256 (JWT's ES256: Apple's client secret, #590) ---------------------------------------------
# (deterministic signatures, RFC 6979, so no random source is needed and the RFC's test vectors check it)

"The curve P-256 (secp256r1): (p, a, b, n, G)."
function p256_curve()
    h(s) = parse(BigInt, s; base = 16)
    p = h("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff")
    (p = p, a = p - 3, b = h("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b"),
     n = h("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"),
     G = (h("6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"), h("4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5")))
end
"Add two points of a short Weierstrass curve (`nothing` is the point at infinity)."
function ec_add(c, P, Q)
    P === nothing && return Q
    Q === nothing && return P
    p = c.p
    if P[1] == Q[1]
        mod(P[2] + Q[2], p) == 0 && return nothing
        l = mod((3 * P[1]^2 + c.a) * invmod(2 * P[2], p), p)
    else
        l = mod((Q[2] - P[2]) * invmod(Q[1] - P[1], p), p)
    end
    x = mod(l^2 - P[1] - Q[1], p)
    (x, mod(l * (P[1] - x) - P[2], p))
end
function ec_mul(c, k::BigInt, P)
    R = nothing
    while k > 0
        isodd(k) && (R = ec_add(c, R, P))
        P = ec_add(c, P, P)
        k >>= 1
    end
    R
end
"""
    p256_sign(d, message; hash = SHA.sha256) -> Vector{UInt8}

The ECDSA signature of `message` with the P-256 private key `d`, as JWS wants it (r and s, 32 bytes each), with
RFC 6979's deterministic nonce.
"""
function p256_sign(d::BigInt, message)
    c = p256_curve()
    h1 = SHA.sha256(message isa AbstractString ? Vector{UInt8}(codeunits(message)) : Vector{UInt8}(message))
    e = bytes_to_bigint(h1)                                    # (qlen = hlen = 256 bits)
    x = bigint_to_bytes(d, 32)
    h1o = bigint_to_bytes(mod(e, c.n), 32)
    V, K = fill(0x01, 32), fill(0x00, 32)
    K = SHA.hmac_sha256(K, vcat(V, 0x00, x, h1o)); V = SHA.hmac_sha256(K, V)
    K = SHA.hmac_sha256(K, vcat(V, 0x01, x, h1o)); V = SHA.hmac_sha256(K, V)
    while true
        V = SHA.hmac_sha256(K, V)
        k = bytes_to_bigint(V)
        if 1 <= k < c.n
            R = ec_mul(c, k, c.G)
            r = mod(R[1], c.n)
            s = mod(invmod(k, c.n) * (e + r * d), c.n)
            r != 0 && s != 0 && return vcat(bigint_to_bytes(r, 32), bigint_to_bytes(s, 32))
        end
        K = SHA.hmac_sha256(K, vcat(V, 0x00)); V = SHA.hmac_sha256(K, V)
    end
end
"Whether `sig` (r ‖ s) is `message`'s ES256 signature under the P-256 public key (x, y)."
function p256_verify(Q::Tuple{BigInt,BigInt}, message, sig::AbstractVector{UInt8})
    c = p256_curve()
    length(sig) == 64 || return false
    r, s = bytes_to_bigint(sig[1:32]), bytes_to_bigint(sig[33:64])
    (0 < r < c.n && 0 < s < c.n) || return false
    e = bytes_to_bigint(SHA.sha256(message isa AbstractString ? Vector{UInt8}(codeunits(message)) : Vector{UInt8}(message)))
    w = invmod(s, c.n)
    X = ec_add(c, ec_mul(c, mod(e * w, c.n), c.G), ec_mul(c, mod(r * w, c.n), Q))
    X !== nothing && mod(X[1], c.n) == r
end
p256_public_key(d::BigInt) = (c = p256_curve(); ec_mul(c, d, c.G))
"""
    ec_private_key(pem; password = nothing) -> BigInt

A P-256 private key from PEM: PKCS#8 (BEGIN PRIVATE KEY, as Apple's .p8 files) or SEC1 (BEGIN EC PRIVATE KEY), or an
encrypted one with its `password`.
"""
function ec_private_key(pem; password = nothing, what = "the EC key")
    kind, der = pem_private_key_der(pem; password = password, what = what)
    kind === :pkcs1 && throw(ImproperlyConfigured("$what: an RSA key, not an EC one"))
    _, c, _ = der_read(der, 1)
    if kind === :pkcs8
        items = der_items(der, c)
        algs = der_items(der, items[2][2])
        der_oid(der[algs[1][2]]) == "1.2.840.10045.2.1" || throw(ImproperlyConfigured("$what: not an EC private key"))
        length(algs) >= 2 && der_oid(der[algs[2][2]]) != "1.2.840.10045.3.1.7" && throw(ImproperlyConfigured("$what: not a P-256 key"))
        der = der[items[3][2]]
        _, c, _ = der_read(der, 1)
    end
    items = der_items(der, c)                    # (ECPrivateKey: version 1, the key as an OCTET STRING, [0] the curve, [1] the public key)
    for (t, r) in items[3:end]
        if t == 0xa0
            _, oc, _ = der_read(der, first(r))
            der_oid(der[oc]) == "1.2.840.10045.3.1.7" || throw(ImproperlyConfigured("$what: not a P-256 key"))
        end
    end
    bytes_to_bigint(der[items[2][2]])
end
"A JWT signed with ES256 by a P-256 key."
es256_jwt(d::BigInt, header::AbstractDict, claims::AbstractDict) =
    (si = jwt_b64(JSON.json(header)) * "." * jwt_b64(JSON.json(claims)); si * "." * jwt_b64(p256_sign(d, si)))

"""
    apple_client_secret(app; now = time()) -> String

Sign in with Apple's client secret: a JWT (ES256, the `secret` as its key id) from the team (`key`) for the client
(the first of `client_id`'s comma-separated ids), signed with the app's `certificate_key` setting (the .p8 key's PEM),
valid for an hour, as allauth makes it.
"""
function apple_client_secret(a; now = time())
    isempty(a.app_key) && throw(ImproperlyConfigured("Apple 'key' missing"))
    pem = get(a.settings, :certificate_key, nothing)
    (pem === nothing || isempty(string(pem))) && throw(ImproperlyConfigured("Apple 'certificate_key' missing"))
    t = round(Int, now)
    es256_jwt(ec_private_key(string(pem); what = "Apple's certificate_key"), Dict("kid" => a.secret, "alg" => "ES256"),
              Dict("iss" => a.app_key, "aud" => "https://appleid.apple.com", "sub" => sa_client_id(a), "iat" => t, "exp" => t + 3600))
end
"The client id sent to the provider: Apple's may list several, comma-separated, of which the first is used."
sa_client_id(a) = a.provider.id == "apple" ? String(strip(first(split(a.client_id, ',')))) : a.client_id
"The client secret sent to the provider: Apple's is made from its key (`certificate_key`) for each request."
sa_client_secret(a) = a.provider.id == "apple" && get(a.settings, :certificate_key, nothing) !== nothing ? apple_client_secret(a) : a.secret

const JWKS_CACHE = Dict{String,Tuple{Float64,Vector{Any}}}()
function sa_jwks(uri; refresh = false)
    lock(OIDC_LOCK) do
        c = get(JWKS_CACHE, uri, nothing)
        !refresh && c !== nothing && time() - c[1] < 3600 && return c[2]
        r = sa_http("GET", uri; headers = ["Accept" => "application/json"])
        r.status == 200 || throw(SocialLoginError("fetching the provider's keys ($uri) failed: $(r.status)"))
        ks = collect(Any, get(JSON.parse(String(copy(r.body))), "keys", Any[]))
        JWKS_CACHE[uri] = (time(), ks)
        ks
    end
end

"""
    verify_id_token(token, app; nonce = nothing, time = time()) -> Dict

An OpenID Connect ID token's claims, once its RS256 signature (against the provider's JWKS), issuer, audience
(the client id), expiry and nonce check out; a `SocialLoginError` otherwise.
"""
function verify_id_token(token::AbstractString, a::ResolvedApp; nonce = nothing, now = time())
    parts = split(token, '.')
    length(parts) == 3 || throw(SocialLoginError("the ID token is not a JWT"))
    header = try JSON.parse(String(sa_b64d(parts[1]))) catch; throw(SocialLoginError("the ID token's header is not JSON")) end
    claims = try Dict{String,Any}(JSON.parse(String(sa_b64d(parts[2])))) catch; throw(SocialLoginError("the ID token's claims are not JSON")) end
    alg = sa_str(header, "alg")
    alg == "RS256" || throw(SocialLoginError("the ID token is signed with $(repr(alg)), not RS256"))
    uri = sa_endpoint(a, :jwks_uri)
    isempty(uri) && throw(SocialLoginError("no jwks_uri to check the ID token's signature with"))
    kid = get(header, "kid", nothing)
    pick(ks) = [k for k in ks if sa_str(k, "kty") == "RSA" && (kid === nothing || get(k, "kid", nothing) == kid)]
    keys_ = pick(sa_jwks(uri))
    isempty(keys_) && (keys_ = pick(sa_jwks(uri; refresh = true)))      # (the provider may have rotated its keys)
    isempty(keys_) && throw(SocialLoginError("no key $(repr(kid)) in the provider's JWKS"))
    sig = sa_b64d(parts[3])
    msg = parts[1] * "." * parts[2]
    any(k -> rs256_verify(bytes_to_bigint(sa_b64d(k["n"])), bytes_to_bigint(sa_b64d(k["e"])), msg, sig), keys_) ||
        throw(SocialLoginError("the ID token's signature is wrong"))
    iss = sa_endpoint(a, :issuer)
    # (Google's tokens say "accounts.google.com" or "https://accounts.google.com", as its documentation allows)
    isempty(iss) || replace(sa_str(claims, "iss"), r"^https://" => "") == replace(iss, r"^https://" => "") || throw(SocialLoginError("the ID token's issuer is $(repr(sa_str(claims, "iss"))), not $(repr(iss))"))
    aud = get(claims, "aud", nothing)
    ids = a.provider.id == "apple" ? [String(strip(i)) for i in split(a.client_id, ',')] : [a.client_id]   # (Apple's: any of its client ids)
    (aud in ids || (aud isa AbstractVector && any(in(ids), aud))) || throw(SocialLoginError("the ID token is not for this client"))
    exp = get(claims, "exp", nothing)
    (exp isa Real && exp + 60 >= now) || throw(SocialLoginError("the ID token has expired"))
    nonce === nothing || sa_str(claims, "nonce") == nonce || throw(SocialLoginError("the ID token's nonce is wrong"))
    claims
end

# --- the flow -----------------------------------------------------------------------------------------------

const SA_STATES = "socialaccount_states"
const SA_PENDING = "socialaccount_sociallogin"

sa_callback_url(req, a::ResolvedApp) = build_absolute_uri(req, a.provider.id == "openid_connect" ?
                                                          reverse_url("openid_connect_callback"; provider_id = a.key) :
                                                          reverse_url("socialaccount_callback"; provider = a.key))
pkce_challenge(verifier) = urlsafe_base64_encode(SHA.sha256(Vector{UInt8}(codeunits(verifier))))

"""
    social_login_redirect(req, app; process = "login", next = nothing, scope = nothing, auth_params = Dict()) -> HttpResponseRedirect

Start a login with `app` (a ResolvedApp, or its URL id): a redirect to the provider's authorization page, with the
state (and PKCE verifier and nonce) kept in the session for the callback.
"""
function social_login_redirect(req::Request, a::ResolvedApp; process = "login", next = nothing, scope = nothing,
                               auth_params = Dict{String,Any}())
    a.provider.oauth1 && return oauth1_login_redirect(req, a; process = process, next = next, auth_params = auth_params)
    state = random_string(32)
    st = Dict{String,Any}("provider" => a.key, "process" => string(process), "next" => next, "time" => time())
    q = Pair{String,String}["response_type" => "code", "client_id" => sa_client_id(a), "redirect_uri" => sa_callback_url(req, a)]
    sc = collect(String, something(scope, get(a.settings, :SCOPE, nothing), a.provider.scope))
    get(a.settings, :QUERY_EMAIL, sa_setting(:SOCIALACCOUNT_QUERY_EMAIL)) === true && union!(sc, a.provider.email_scope)
    isempty(sc) || push!(q, "scope" => join(sc, a.provider.scope_delimiter))
    a.provider.form_post && push!(q, "response_mode" => "form_post")
    push!(q, "state" => state)
    if get(a.settings, :OAUTH_PKCE_ENABLED, a.provider.pkce) === true
        v = random_string(64)
        st["verifier"] = v
        push!(q, "code_challenge" => pkce_challenge(v), "code_challenge_method" => "S256")
    end
    if a.provider.oidc
        st["nonce"] = random_string(32)
        push!(q, "nonce" => st["nonce"])
    end
    for (k, v) in merge(Dict{String,Any}(string(k) => v for (k, v) in get(a.settings, :AUTH_PARAMS, Dict())),
                        Dict{String,Any}(string(k) => v for (k, v) in auth_params))
        filter!(p -> p.first != k, q)
        push!(q, k => string(v))
    end
    sa_keep_state!(req, state, st)
    url = sa_endpoint(a, :authorize_url)
    HttpResponseRedirect(url * (occursin('?', url) ? "&" : "?") * urlencode_pairs(q))
end
social_login_redirect(req::Request, key::AbstractString; kw...) = social_login_redirect(req, sa_app_or_404(key); kw...)
"Keep a login's state in the session for its callback (a few at once: logins started in other tabs may still come back)."
function sa_keep_state!(req, state, st)
    states = Dict{String,Any}(get(req.session, SA_STATES, Dict{String,Any}()))
    ttl = sa_setting(:SOCIALACCOUNT_STATE_TTL)
    filter!(kv -> kv.second isa AbstractDict && time() - get(kv.second, "time", 0) < ttl, states)
    while length(states) >= 10
        delete!(states, first(sort(collect(states); by = kv -> kv.second["time"]))[1])
    end
    states[state] = st
    req.session[SA_STATES] = states
end

urlencode_pairs(q) = join((URIs.escapeuri(k) * "=" * URIs.escapeuri(v) for (k, v) in q), "&")

"Exchange the authorization code for tokens (a Dict: access_token, refresh_token, expires_in, id_token, ...)."
function sa_exchange_code(req, a::ResolvedApp, code, verifier)
    form = Pair{String,String}["grant_type" => "authorization_code", "code" => code, "redirect_uri" => sa_callback_url(req, a)]
    hs = Pair{String,String}["Accept" => "application/json", "Content-Type" => "application/x-www-form-urlencoded"]
    secret = sa_client_secret(a)          # (#590: Apple's, an ES256 JWT made from its key)
    if a.provider.token_auth === :basic
        push!(hs, "Authorization" => "Basic " * base64encode(URIs.escapeuri(sa_client_id(a)) * ":" * URIs.escapeuri(secret)))
    else
        push!(form, "client_id" => sa_client_id(a))
        isempty(secret) || push!(form, "client_secret" => secret)
    end
    verifier === nothing || push!(form, "code_verifier" => verifier)
    r = sa_http("POST", sa_endpoint(a, :access_token_url); headers = hs, body = Vector{UInt8}(codeunits(urlencode_pairs(form))))
    body = String(copy(r.body))
    d = try
        Dict{String,Any}(JSON.parse(body))
    catch
        Dict{String,Any}(k => v for (k, v) in parse_querystring(body))     # (an old-style form-encoded answer)
    end
    (r.status == 200 && haskey(d, "access_token")) ||
        throw(SocialLoginError("the provider refused the code: $(r.status) $(get(d, "error", "")) $(get(d, "error_description", ""))"))
    d
end
parse_querystring(s) = [urlunquote(first(kv)) => urlunquote(length(kv) > 1 ? kv[2] : "") for kv in
                        (split(p, '='; limit = 2) for p in split(s, '&') if !isempty(p))]

# --- OAuth 1.0a (RFC 5849, HMAC-SHA1), #590 ---------------------------------------------------------------------------

"RFC 5849's percent-encoding: every byte but A-Z a-z 0-9 - . _ ~ as %XX."
oauth1_escape(s) = s3_uriencode(string(s))
"""
    oauth1_signature(method, url, params; consumer_secret, token_secret = "") -> String

The HMAC-SHA1 signature (base64) of a request: `url` (its query, if any, is signed too), `params` the oauth_* and body
parameters (pairs).
"""
function oauth1_signature(method, url, params; consumer_secret, token_secret = "")
    u = URIs.URI(url)
    ps = Pair{String,String}[string(k) => string(v) for (k, v) in params]
    isempty(u.query) || append!(ps, parse_querystring(u.query))
    port = isempty(u.port) || (u.scheme == "http" && u.port == "80") || (u.scheme == "https" && u.port == "443") ? "" : ":" * u.port
    base_url = lowercase(u.scheme) * "://" * lowercase(u.host) * port * (isempty(u.path) ? "/" : u.path)
    norm = join((k * "=" * v for (k, v) in sort!([(oauth1_escape(k), oauth1_escape(v)) for (k, v) in ps])), "&")
    base = uppercase(method) * "&" * oauth1_escape(base_url) * "&" * oauth1_escape(norm)
    key = oauth1_escape(consumer_secret) * "&" * oauth1_escape(token_secret)
    base64encode(SHA.hmac_sha1(Vector{UInt8}(codeunits(key)), Vector{UInt8}(codeunits(base))))
end
"""
    oauth1_request(method, url, consumer_key, consumer_secret; token = nothing, token_secret = "", oauth = [], body = []) -> response

Send a request signed with OAuth 1.0a (an `Authorization: OAuth ...` header): `oauth` adds oauth_* parameters
(oauth_callback, oauth_verifier), `body` form parameters (signed too).
"""
function oauth1_request(method, url, consumer_key, consumer_secret; token = nothing, token_secret = "", oauth = Pair{String,String}[],
                        body = Pair{String,String}[], nonce = random_string(32), timestamp = round(Int, time()), headers = Pair{String,String}[])
    op = Pair{String,String}["oauth_consumer_key" => consumer_key, "oauth_nonce" => nonce, "oauth_signature_method" => "HMAC-SHA1",
                             "oauth_timestamp" => string(timestamp), "oauth_version" => "1.0"]
    token === nothing || push!(op, "oauth_token" => token)
    append!(op, oauth)
    sig = oauth1_signature(method, url, vcat(op, body); consumer_secret = consumer_secret, token_secret = token_secret)
    push!(op, "oauth_signature" => sig)
    auth = "OAuth " * join((oauth1_escape(k) * "=\"" * oauth1_escape(v) * "\"" for (k, v) in op), ", ")
    hs = vcat(Pair{String,String}["Authorization" => auth], headers)
    b = UInt8[]
    if !isempty(body)
        push!(hs, "Content-Type" => "application/x-www-form-urlencoded")
        b = Vector{UInt8}(codeunits(join((oauth1_escape(k) * "=" * oauth1_escape(v) for (k, v) in body), "&")))
    end
    sa_http(method, url; headers = hs, body = b)
end
function oauth1_token_answer(r, what)
    d = Dict{String,Any}(parse_querystring(String(copy(r.body))))
    (r.status == 200 && haskey(d, "oauth_token")) || throw(SocialLoginError("the provider refused the $what: $(r.status) $(String(copy(r.body)))"))
    d
end
"Start an OAuth 1.0a login: get a request token (with our callback URL) and send the browser to authorize it."
function oauth1_login_redirect(req::Request, a::ResolvedApp; process = "login", next = nothing, auth_params = Dict{String,Any}())
    r = try
        oauth1_request("POST", sa_endpoint(a, :request_token_url), a.client_id, a.secret; oauth = ["oauth_callback" => sa_callback_url(req, a)])
    catch e
        e isa SocialLoginError || rethrow()
        return sa_error(req, a, e.msg; exception = e)
    end
    d = try oauth1_token_answer(r, "request token") catch e; e isa SocialLoginError || rethrow(); return sa_error(req, a, e.msg; exception = e) end
    tok = string(d["oauth_token"])
    sa_keep_state!(req, "oauth1:" * tok, Dict{String,Any}("provider" => a.key, "process" => string(process), "next" => next, "time" => time(),
                                                         "token_secret" => string(get(d, "oauth_token_secret", ""))))
    q = Pair{String,String}["oauth_token" => tok]
    for (k, v) in merge(Dict{String,Any}(string(k) => v for (k, v) in get(a.settings, :AUTH_PARAMS, Dict())),
                        Dict{String,Any}(string(k) => v for (k, v) in auth_params))
        push!(q, k => string(v))
    end
    url = sa_endpoint(a, :authorize_url)
    HttpResponseRedirect(url * (occursin('?', url) ? "&" : "?") * urlencode_pairs(q))
end
"Finish an OAuth 1.0a login: the verifier for an access token, then the profile (a signed GET)."
function oauth1_callback(req::Request, a::ResolvedApp, params)
    tok = string(get(params, "oauth_token", ""))
    states = Dict{String,Any}(get(req.session, SA_STATES, Dict{String,Any}()))
    st = pop!(states, "oauth1:" * tok, nothing)
    req.session[SA_STATES] = states
    if haskey(params, "denied") || (isempty(tok) && !isempty(get(params, "error", "")))
        return render(req, "socialaccount/login_cancelled.html", Dict{String,Any}("provider" => a, "login_url" => provider_login_url(a.key)))
    end
    (st isa AbstractDict && st["provider"] == a.key && time() - st["time"] < sa_setting(:SOCIALACCOUNT_STATE_TTL)) ||
        return sa_error(req, a, "The login could not be checked (its request token is unknown or expired). Please try again.")
    try
        v = string(get(params, "oauth_verifier", ""))
        r = oauth1_request("POST", sa_endpoint(a, :access_token_url), a.client_id, a.secret; token = tok, token_secret = st["token_secret"],
                           oauth = isempty(v) ? Pair{String,String}[] : ["oauth_verifier" => v])
        at = oauth1_token_answer(r, "access token")
        t, ts = string(at["oauth_token"]), string(get(at, "oauth_token_secret", ""))
        url = sa_endpoint(a, :profile_url)
        get(a.settings, :QUERY_EMAIL, sa_setting(:SOCIALACCOUNT_QUERY_EMAIL)) === true && !isempty(a.provider.email_scope) &&
            (url *= (occursin('?', url) ? "&" : "?") * join(a.provider.email_scope, "&"))
        pr = oauth1_request("GET", url, a.client_id, a.secret; token = t, token_secret = ts, headers = ["Accept" => "application/json"])
        pr.status == 200 || throw(SocialLoginError("the provider's profile endpoint answered $(pr.status)"))
        data = Dict{String,Any}(JSON.parse(String(copy(pr.body))))
        a.provider.fetch_extra === nothing || (data = a.provider.fetch_extra(a.provider, a, t, data))
        uid = a.provider.extract_uid(data)
        isempty(uid) && throw(SocialLoginError("the provider gave no user id"))
        tokd = Dict{String,Any}("access_token" => t, "refresh_token" => ts)
        sl = SocialLogin(a, uid, data, a.provider.extract_common_fields(data), sa_extract_emails(a, data), tokd,
                         string(st["process"]), st["next"] === nothing ? nothing : string(st["next"]), nothing, nothing)
        complete_social_login(req, sl)
    catch e
        e isa SocialLoginError || rethrow()
        @warn "Social login with $(a.key) failed" exception = e
        sa_error(req, a, e.msg; exception = e)
    end
end

"What the provider says about the user: the ID token's claims and the profile (userinfo) endpoint's answer."
function sa_fetch_user(a::ResolvedApp, tok::Dict, nonce)
    d = Dict{String,Any}()
    if a.provider.oidc && haskey(tok, "id_token")
        merge!(d, verify_id_token(string(tok["id_token"]), a; nonce = nonce))
    end
    url = sa_endpoint(a, :profile_url)
    if !isempty(url) && (get(a.settings, :FETCH_USERINFO, true) !== false || isempty(d))
        r = sa_http("GET", url; headers = ["Authorization" => "Bearer " * string(tok["access_token"]), "Accept" => "application/json"])
        r.status == 200 || throw(SocialLoginError("the provider's profile endpoint answered $(r.status)"))
        info = Dict{String,Any}(JSON.parse(String(copy(r.body))))
        haskey(d, "sub") && haskey(info, "sub") && string(info["sub"]) != string(d["sub"]) &&
            throw(SocialLoginError("the userinfo is for another subject than the ID token"))
        merge!(d, info)
    end
    isempty(d) && throw(SocialLoginError("the provider said nothing about the user"))
    a.provider.fetch_extra === nothing ? d : a.provider.fetch_extra(a.provider, a, string(tok["access_token"]), d)
end

"""
A login in progress: the provider's account (`uid`, `extra_data`), what it says about the user (`common`,
`emails`), the token, and what the login is for (`process`, `next`). `pre_social_login` receivers get it.
"""
mutable struct SocialLogin
    app::ResolvedApp
    uid::String
    extra_data::Dict{String,Any}
    common::Dict{Symbol,Any}
    emails::Vector{Tuple{String,Bool,Bool}}
    token::Dict{String,Any}
    process::String
    next::Union{Nothing,String}
    account::Union{Nothing,SocialAccount}
    user::Any
end
Base.show(io::IO, s::SocialLogin) = print(io, "<SocialLogin: ", s.app.key, " ", s.uid, ">")

# the adapter's default methods

"Whether new users may sign up through a social login (false: the signup-closed page)."
is_open_for_signup(::SocialAccountAdapter, req, sl) = true
"Whether a new user is signed up without the signup form: SOCIALACCOUNT_AUTO_SIGNUP, an email that's free (and given, when required)."
function is_auto_signup_allowed(::SocialAccountAdapter, req, sl)
    sa_setting(:SOCIALACCOUNT_AUTO_SIGNUP) === true || return false
    email = sa_primary_email(sl)
    sa_email_taken(email) && return false
    !(sa_setting(:SOCIALACCOUNT_EMAIL_REQUIRED) === true && isempty(email))
end
"A new, unsaved user (the user model's)."
new_user(::SocialAccountAdapter, req, sl) = get_user_model()()
"Fill in a new user from what the provider says (`data`: its common fields): username, email, first and last name."
function populate_user(ad::SocialAccountAdapter, req, sl, data)
    u = sl.user === nothing ? new_user(ad, req, sl) : sl.user
    U = typeof(u)
    un = string(get(data, :username, ""))
    isempty(un) || setproperty!(u, Symbol(username_field(U)), un)
    em = string(get(data, :email, ""))
    isempty(em) || (u.email = em)
    fn, ln = string(get(data, :first_name, "")), string(get(data, :last_name, ""))
    if isempty(fn) && isempty(ln) && !isempty(string(get(data, :name, "")))
        fn, ln = sa_split_name(string(data[:name]))
    end
    u.first_name = first(fn, 150)
    u.last_name = first(ln, 150)
    u
end
"Save a new user (no usable password) and the social account; returns the user."
function save_user(ad::SocialAccountAdapter, req, sl; form = nothing)
    u = sl.user
    set_unusable_password!(u)
    save!(u)
    sa_save_account!(sl, u)
    u
end
"(allauth's adapter.pre_social_login) Called before the `pre_social_login` signal is sent: may change the login, or throw `ImmediateHttpResponse`."
adapter_pre_social_login(::SocialAccountAdapter, req, sl) = nothing
"Refuse (with a ValidationError) to remove `account` from the user's `accounts`: by default the last way to log in without a password."
function validate_disconnect(::SocialAccountAdapter, account, accounts)
    # (SOCIALACCOUNT_ONLY: the last account is the only way to log in, as allauth's "disconnect_last")
    sa_setting(:SOCIALACCOUNT_ONLY) === true && length(accounts) <= 1 &&
        throw(ValidationError("You cannot disconnect your last remaining third-party account."))
    u = account.user
    if !has_usable_password(u) && length(accounts) <= 1
        throw(ValidationError("Your account has no password set up."))
    end
    nothing
end
"Where to go after connecting an account."
get_connect_redirect_url(::SocialAccountAdapter, req, account) = reverse_url("socialaccount_connections")
"A social login failed: return an HttpResponse to answer with, or `nothing` for the error page."
on_authentication_error(::SocialAccountAdapter, req, app; error = nothing, exception = nothing, extra_context = nothing) = nothing
"Whether to take an address as verified though the provider doesn't say so."
is_email_verified(::SocialAccountAdapter, app, email) = false
"Whether a social login may log into the user with this verified address (EMAIL_AUTHENTICATION, the provider's or global)."
can_authenticate_by_email(::SocialAccountAdapter, sl, email) =
    get(sl.app.settings, :EMAIL_AUTHENTICATION, sa_setting(:SOCIALACCOUNT_EMAIL_AUTHENTICATION)) === true

"Throw it from an adapter method (or a `pre_social_login` receiver) to answer the request with `response` (allauth's ImmediateHttpResponse)."
struct ImmediateHttpResponse <: Exception
    response::HttpResponse
end

sa_verified_emails(sl::SocialLogin) = [e for (e, v, _) in sl.emails if v && !isempty(e)]
function sa_primary_email(sl::SocialLogin)
    for (e, v, p) in sl.emails
        p && !isempty(e) && return e
    end
    isempty(sl.emails) ? string(get(sl.common, :email, "")) : sl.emails[1][1]
end

sa_pending_dict(sl::SocialLogin) = Dict{String,Any}("provider" => sl.app.key, "uid" => sl.uid, "extra_data" => sl.extra_data,
                                                    "token" => sl.token, "process" => sl.process, "next" => sl.next, "time" => time())
function sa_from_pending(d)
    a = get_social_app(string(d["provider"]))
    a === nothing && return nothing
    data = Dict{String,Any}(d["extra_data"])
    SocialLogin(a, string(d["uid"]), data, a.provider.extract_common_fields(data), sa_extract_emails(a, data),
                Dict{String,Any}(d["token"]), string(d["process"]), d["next"] === nothing ? nothing : string(d["next"]), nothing, nothing)
end
"The provider's addresses, verified when it says so or the adapter's `is_email_verified` does (or the provider's VERIFIED_EMAIL setting)."
function sa_extract_emails(a::ResolvedApp, data)
    ad = get_social_adapter()
    trust = get(a.settings, :VERIFIED_EMAIL, false) === true
    [(e, v || trust || (!isempty(e) && is_email_verified(ad, a, e)), p) for (e, v, p) in a.provider.extract_email_addresses(data)]
end

function sa_store_token!(sl::SocialLogin, acct::SocialAccount)
    sa_setting(:SOCIALACCOUNT_STORE_TOKENS) === true || return nothing
    t = sl.token
    exp = get(t, "expires_in", nothing)
    exp = exp isa AbstractString ? tryparse(Int, exp) : exp
    expires = exp isa Real ? timezone_now() + Dates.Second(round(Int, exp)) : nothing
    app = sl.app.app
    row = first(app === nothing ? filter(SocialToken; account = acct, app__isnull = true) : filter(SocialToken; account = acct, app = app))
    row === nothing && (row = SocialToken(; account = acct, app = app, token = ""))
    row.token = string(t["access_token"])
    rt = get(t, "refresh_token", nothing)
    rt === nothing || (row.token_secret = string(rt))
    row.expires_at = expires
    save!(row)
end

"Log in `u` after a social login: the next page, the inactive-account page, or (SOCIALACCOUNT_EMAIL_VERIFICATION = \"mandatory\") the verification page."
function sa_login_user(req, sl::SocialLogin, u)
    user_is_active(u) || return render(req, "socialaccount/account_inactive.html", Dict{String,Any}("provider" => sl.app))
    if sa_setting(:SOCIALACCOUNT_EMAIL_VERIFICATION) == "mandatory" && !isempty(string(u.email)) &&
       !exists(filter(EmailAddress; user = u, email__iexact = string(u.email), verified = true))
        return sa_send_verification(req, sl, u)
    end
    login!(req, u; backend = user_loading_backend(u))
    sa_redirect_next(req, sl)
end

"Mail the user a link that verifies their address (and logs them in), and say so."
function sa_send_verification(req, sl, u)
    key = signing_dumps(Dict("u" => string(u.pk), "e" => string(u.email), "n" => something(sl.next, "")); salt = "juango.socialaccount.verify")
    url = build_absolute_uri(req, reverse_url("socialaccount_verify_email"; key = key))
    send_mail("Please Confirm Your Email Address",
              "Hello,\n\nTo confirm this is correct, go to $url\n", nothing, [string(u.email)]; fail_silently = true)
    render(req, "socialaccount/verification_sent.html", Dict{String,Any}("email" => string(u.email), "provider" => sl.app))
end

"`/accounts/social/confirm-email/<key>/`: the link in the verification email: the address is verified and the user logged in."
function social_verify_email_view(req::Request; key)
    d = try
        signing_loads(string(key); salt = "juango.socialaccount.verify", max_age = 3 * 86400)
    catch e
        e isa Union{BadSignature,SignatureExpired} || rethrow()
        return render(req, "socialaccount/authentication_error.html", Dict{String,Any}("error" => "This email confirmation link expired or is invalid."); status = 400)
    end
    U = get_user_model()
    u = first(filter(U; pk = d["u"]))
    (u === nothing || lowercase(string(u.email)) != lowercase(string(d["e"]))) &&
        return render(req, "socialaccount/authentication_error.html", Dict{String,Any}("error" => "This email confirmation link expired or is invalid."); status = 400)
    verify_email!(u, string(u.email); primary = true)
    user_is_active(u) || return render(req, "socialaccount/account_inactive.html", Dict{String,Any}())
    login!(req, u; backend = user_loading_backend(u))
    HttpResponseRedirect(isempty(d["n"]) ? resolve_login_url(settings.LOGIN_REDIRECT_URL) : string(d["n"]))
end
sa_redirect_next(req, sl) = HttpResponseRedirect(something(sl.next, resolve_login_url(settings.LOGIN_REDIRECT_URL)))

function sa_save_account!(sl::SocialLogin, u)
    acct = SocialAccount(; user = u, provider = sl.app.key, uid = sl.uid, extra_data = sl.extra_data)
    save!(acct)
    sa_record_emails!(sl, u; primary = u.email)
    sl.account = acct
    sa_store_token!(sl, acct)
    acct
end

"A free username from what the provider says (its username, the email's local part, the name), as allauth's."
function sa_unique_username(sl::SocialLogin)
    U = get_user_model()
    uf = username_field(U)
    ml = 150
    cands = String[string(get(sl.common, :username, "")), first(split(sa_primary_email(sl), '@')),
                   string(get(sl.common, :first_name, "")), string(get(sl.common, :name, "")), "user"]
    for c in cands
        b = replace(Base.Unicode.normalize(c; stripmark = true), r"[^\w.@+\-]" => "")
        isempty(b) && continue
        b = first(b, ml)
        for i in 0:999
            name = i == 0 ? b : first(b, ml - ndigits(i)) * string(i)
            exists(filter(U; Dict(Symbol(string(uf), "__iexact") => name)...)) || return name
        end
    end
    "user" * random_string(8)
end

sa_email_taken(email) = !isempty(email) && exists(filter(get_user_model(); email__iexact = email))

"Create the user (no usable password) and the account (the adapter's populate_user and save_user), then log in."
function sa_signup!(req, sl::SocialLogin; username, email, form = nothing)
    ad = get_social_adapter()
    sl.user = nothing
    data = merge(sl.common, Dict{Symbol,Any}(:username => username, :email => email))
    sl.user = populate_user(ad, req, sl, data)
    u = save_user(ad, req, sl; form = form)
    # (an address typed into the signup form that the provider didn't give: the user's, not verified)
    !isempty(email) && !exists(filter(EmailAddress; user = u, email__iexact = email)) &&
        create(EmailAddress; user = u, email = email, verified = false, primary = true)
    has_receivers(social_account_added, typeof(u)) && send(social_account_added, typeof(u); request = req, sociallogin = sl)
    sa_login_user(req, sl, u)
end

"""
    complete_social_login(req, sl::SocialLogin) -> HttpResponse

What a social login does once the provider has said who the user is: log in the account's user (updating its
data), connect the account (?process=connect), log in a user with the same verified email
(SOCIALACCOUNT_EMAIL_AUTHENTICATION), sign a new user up, or send them to the signup form.
"""
function complete_social_login(req::Request, sl::SocialLogin)
    try
        sa_complete(req, sl)
    catch e
        e isa ImmediateHttpResponse || rethrow()
        e.response
    end
end
function sa_complete(req::Request, sl::SocialLogin)
    acct = first(filter(SocialAccount; provider = sl.app.key, uid = sl.uid))
    sl.account = acct
    U = get_user_model()
    ad = get_social_adapter()
    if sl.process == "connect"
        is_authenticated(req.user) || return sa_error(req, sl.app, "You must be logged in to connect an account.")
        sa_needs_reauthentication(req) && return redirect_to_login(req, settings.LOGIN_URL)
        if acct !== nothing
            if acct.user_id != req.user.id
                message!(req, :error, "The third-party account is already connected to a different account."; fail_silently = true)
            else
                message!(req, :info, "The third-party account is already connected to your account."; fail_silently = true)
            end
            return HttpResponseRedirect(something(sl.next, reverse_url("socialaccount_connections")))
        end
        a2 = sa_save_account!(sl, req.user)
        has_receivers(social_account_added, U) && send(social_account_added, U; request = req, sociallogin = sl)
        message!(req, :success, "The third-party account has been connected."; fail_silently = true)
        return HttpResponseRedirect(something(sl.next, get_connect_redirect_url(ad, req, a2)))
    end
    adapter_pre_social_login(ad, req, sl)
    has_receivers(pre_social_login, U) && send(pre_social_login, U; request = req, sociallogin = sl)
    if acct !== nothing
        acct.extra_data = sl.extra_data
        save!(acct)                                   # (last_login: auto_now)
        sa_store_token!(sl, acct)
        has_receivers(social_account_updated, U) && send(social_account_updated, U; request = req, sociallogin = sl)
        return sa_login_user(req, sl, acct.user)
    end
    # a user with the same verified email
    for e in sa_verified_emails(sl)
        if can_authenticate_by_email(ad, sl, e)
            # (a user whose address is verified here: a local account's email field could be anyone's, #384)
            ea = first(filter(EmailAddress; email__iexact = e, verified = true))
            u = ea === nothing ? nothing : ea.user
            u === nothing && continue
            if get(sl.app.settings, :EMAIL_AUTHENTICATION_AUTO_CONNECT, sa_setting(:SOCIALACCOUNT_EMAIL_AUTHENTICATION_AUTO_CONNECT)) === true
                sa_save_account!(sl, u)
                has_receivers(social_account_added, U) && send(social_account_added, U; request = req, sociallogin = sl)
            end
            return sa_login_user(req, sl, u)
        end
    end
    is_open_for_signup(ad, req, sl) || return render(req, "socialaccount/signup_closed.html", Dict{String,Any}("provider" => sl.app))
    if is_auto_signup_allowed(ad, req, sl)
        return sa_signup!(req, sl; username = sa_unique_username(sl), email = sa_primary_email(sl))
    end
    req.session[SA_PENDING] = sa_pending_dict(sl)
    HttpResponseRedirect(reverse_url("socialaccount_signup"))
end

function sa_error(req, a, msg; status = 200, template = "socialaccount/authentication_error.html", error = "unknown", exception = nothing)
    ctx = Dict{String,Any}("provider" => a, "error" => msg)
    r = on_authentication_error(get_social_adapter(), req, a; error = error, exception = exception, extra_context = ctx)
    r isa HttpResponse && return r
    render(req, template, ctx; status = status)
end

# --- views --------------------------------------------------------------------------------------------------

sa_app_or_404(key) = (a = get_social_app(string(key)); a === nothing && throw(Http404("No social app \"$key\"")); a)

"`/accounts/<provider>/login/`: a POST starts the login (a GET too with SOCIALACCOUNT_LOGIN_ON_GET; otherwise it shows a page to confirm)."
function social_login_view(req::Request; provider = nothing, provider_id = nothing)
    a = sa_app_or_404(something(provider_id, provider))
    params = req.method == "POST" ? req.POST : req.GET
    process = get(params, "process", "login")
    process in ("login", "connect") || (process = "login")
    nxt = safe_next(req, nothing)
    if req.method == "GET" && sa_setting(:SOCIALACCOUNT_LOGIN_ON_GET) !== true
        return render(req, "socialaccount/login.html", Dict{String,Any}("provider" => a, "process" => process, "next" => something(nxt, "")))
    end
    req.method in ("GET", "POST") || return HttpResponseNotAllowed(["GET", "POST"])
    sc = get(params, "scope", "")
    ap = get(params, "auth_params", "")
    social_login_redirect(req, a; process = process, next = nxt, scope = isempty(sc) ? nothing : split(sc, r"[ ,]+"; keepempty = false),
                          auth_params = isempty(ap) ? Dict{String,Any}() : Dict{String,Any}(parse_querystring(ap)))
end

"`/accounts/<provider>/login/callback/`: the provider sends the browser back here with a code (or an error)."
function social_callback_view(req::Request; provider = nothing, provider_id = nothing)
    a = sa_app_or_404(something(provider_id, provider))
    params = req.method == "POST" ? req.POST : req.GET          # (a form_post provider, Apple, POSTs it)
    a.provider.oauth1 && return oauth1_callback(req, a, params)
    err = get(params, "error", "")
    state_key = get(params, "state", "")
    states = Dict{String,Any}(get(req.session, SA_STATES, Dict{String,Any}()))
    st = pop!(states, state_key, nothing)
    req.session[SA_STATES] = states
    if !isempty(err)
        err == "access_denied" && return render(req, "socialaccount/login_cancelled.html", Dict{String,Any}("provider" => a, "login_url" => provider_login_url(a.key)))
        return sa_error(req, a, string(err, " ", get(params, "error_description", "")); error = err)
    end
    (st isa AbstractDict && st["provider"] == a.key && time() - st["time"] < sa_setting(:SOCIALACCOUNT_STATE_TTL)) ||
        return sa_error(req, a, "The login could not be checked (its state is missing or expired). Please try again.")
    code = get(params, "code", "")
    isempty(code) && return sa_error(req, a, "The provider sent no authorization code.")
    try
        tok = sa_exchange_code(req, a, code, get(st, "verifier", nothing))
        data = sa_fetch_user(a, tok, get(st, "nonce", nothing))
        # (Apple sends the user's name only once, in the first callback's `user`)
        if haskey(params, "user") && !haskey(data, "name")
            ud = try JSON.parse(string(params["user"])) catch; nothing end
            ud isa AbstractDict && haskey(ud, "name") && (data["name"] = ud["name"])
        end
        uid = a.provider.extract_uid(data)
        isempty(uid) && throw(SocialLoginError("the provider gave no user id"))
        sl = SocialLogin(a, uid, data, a.provider.extract_common_fields(data), sa_extract_emails(a, data), tok,
                         string(st["process"]), st["next"] === nothing ? nothing : string(st["next"]), nothing, nothing)
        complete_social_login(req, sl)
    catch e
        e isa SocialLoginError || rethrow()
        @warn "Social login with $(a.key) failed" exception = e
        sa_error(req, a, e.msg; exception = e)
    end
end

"`/accounts/social/signup/`: a username (and email) for a new user whose social login couldn't sign them up by itself."
function social_signup_view(req::Request)
    d = get(req.session, SA_PENDING, nothing)
    sl = d isa AbstractDict && time() - get(d, "time", 0) < 3600 ? sa_from_pending(d) : nothing
    sl === nothing && return HttpResponseRedirect(resolve_login_url(settings.LOGIN_URL))
    U = get_user_model()
    uf = username_field(U)
    fields = Pair{Symbol,Any}[:username => CharField(max_length = 150, label = "Username"),
                              :email => EmailField(label = "Email", blank = sa_setting(:SOCIALACCOUNT_EMAIL_REQUIRED) !== true)]
    initial = Dict{Symbol,Any}(:username => sa_unique_username(sl), :email => sa_primary_email(sl))
    custom = get(sa_setting(:SOCIALACCOUNT_FORMS), "signup", get(sa_setting(:SOCIALACCOUNT_FORMS), :signup, nothing))
    # (SOCIALACCOUNT_FORMS["signup"]: a function (fields; data, initial, sociallogin) -> Form, with username and email among its fields)
    form = custom === nothing ? Form(fields; data = req.method == "POST" ? req.POST : nothing, initial = initial) :
                                custom(fields; data = req.method == "POST" ? req.POST : nothing, initial = initial, sociallogin = sl)
    if req.method == "POST" && is_valid(form)
        un, em = form.cleaned_data[:username], something(form.cleaned_data[:email], "")
        exists(filter(U; Dict(Symbol(string(uf) * "__iexact") => un)...)) && add_error!(form, :username, "A user with that username already exists.")
        sa_email_taken(em) && add_error!(form, :email, "A user is already registered with this email address.")
        if isempty(form.errors)
            delete!(req.session, SA_PENDING)
            return try
                sa_signup!(req, sl; username = un, email = em, form = form)
            catch e
                e isa ImmediateHttpResponse || rethrow()
                e.response
            end
        end
    end
    render(req, "socialaccount/signup.html", Dict{String,Any}("form" => form, "provider" => sl.app,
                                                               "account" => Dict("provider" => sl.app.name, "uid" => sl.uid)))
end

"`/accounts/social/connections/`: the user's linked accounts; a POST with `account` (its id) removes one."
function social_connections_view(req::Request)
    is_authenticated(req.user) || return redirect_to_login(req, settings.LOGIN_URL)
    U = typeof(req.user)
    if req.method == "POST"
        sa_needs_reauthentication(req) && return redirect_to_login(req, settings.LOGIN_URL)
        acct = first(filter(SocialAccount; id = tryparse(Int, get(req.POST, "account", "")), user_id = req.user.id))
        refused = acct === nothing ? nothing : try
            # (allauth's validate_disconnect: by default the last way to log in can't go)
            validate_disconnect(get_social_adapter(), acct, collect(filter(SocialAccount; user_id = req.user.id)))
            nothing
        catch e
            e isa ValidationError || rethrow()
            join(reduce(vcat, collect(values(e.errors)); init = String[]), " ")
        end
        if acct === nothing
            message!(req, :error, "No such account."; fail_silently = true)
        elseif refused !== nothing
            message!(req, :error, refused; fail_silently = true)
        else
            delete!(acct)
            has_receivers(social_account_removed, U) && send(social_account_removed, U; request = req, socialaccount = acct)
            message!(req, :info, "The third-party account has been disconnected."; fail_silently = true)
            return HttpResponseRedirect(req.path)
        end
    end
    accts = collect(order_by(filter(SocialAccount; user_id = req.user.id), "provider", "id"))
    apps = social_apps()
    render(req, "socialaccount/connections.html", Dict{String,Any}("accounts" => accts,
        "apps" => [Dict{String,Any}("key" => p.key, "name" => p.name, "connect_url" => provider_login_url(p.key)) for p in apps],
        "account_list" => [Dict{String,Any}("id" => x.id, "provider" => x.provider, "uid" => x.uid,
                                            "name" => something((p.name for p in apps if p.key == x.provider), Some(x.provider)),
                                            "display" => sa_account_display(x)) for x in accts]))
end
"""
With SOCIALACCOUNT_REAUTHENTICATION_REQUIRED: whether the user logged in too long ago (SOCIALACCOUNT_REAUTHENTICATION_TIMEOUT
seconds, 300) to connect or disconnect an account without logging in again.
"""
function sa_needs_reauthentication(req)
    sa_setting(:SOCIALACCOUNT_REAUTHENTICATION_REQUIRED) === true || return false
    ll = req.user.last_login
    ll === nothing && return true
    t = ll isa TimeZones.ZonedDateTime ? DateTime(ll, UTC) : ll
    now_ = settings.USE_TZ ? now(UTC) : now()
    (now_ - t) > Second(sa_setting(:SOCIALACCOUNT_REAUTHENTICATION_TIMEOUT))
end

"An account's name: SOCIALACCOUNT_STR(account), else the provider's to_str, else its email, username or uid."
function sa_account_str(x::SocialAccount)
    f = sa_setting(:SOCIALACCOUNT_STR)
    f === nothing || return string(f(x))
    sa_account_display(x)
end
function sa_account_display(x::SocialAccount)
    d = x.extra_data
    p = get(SOCIAL_PROVIDERS, x.provider, nothing)
    if p !== nothing && p.to_str !== nothing
        v = try p.to_str(d) catch; nothing end
        v isa AbstractString && !isempty(v) && return v
    end
    for k in ("email", "preferred_username", "login", "username", "userPrincipalName", "name")
        v = get(d, k, nothing)
        v isa AbstractString && !isempty(v) && return v
    end
    x.uid
end

"""
    provider_login_url(req, key; process = "login", next = nothing) -> String

The login URL of a provider (its URL id: \"google\", or an OpenID Connect app's provider_id), as allauth's
`{% provider_login_url %}`. Post a form to it (it shows a confirmation page on a GET).
"""
function provider_login_url(key::AbstractString; process = nothing, next = nothing)
    a = get_social_app(key)
    a === nothing && throw(ArgumentError("no social app \"$key\""))
    u = a.provider.id == "openid_connect" ? reverse_url("openid_connect_login"; provider_id = a.key) : reverse_url("socialaccount_login"; provider = a.key)
    q = Pair{String,String}[]
    process === nothing || push!(q, "process" => string(process))
    next === nothing || push!(q, "next" => string(next))
    isempty(q) ? u : u * "?" * urlencode_pairs(q)
end

"""
URL patterns for social login: `path("accounts/", socialaccount_urls())` gives `<provider>/login/`,
`<provider>/login/callback/`, `oidc/<provider_id>/login/` (SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX) and its callback,
`social/signup/`, `social/confirm-email/<key>/` and `social/connections/`.
"""
socialaccount_urls() = (require_app("socialaccount", "socialaccount_urls()"); include_urls([
    path(sa_setting(:SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX) * "/<str:provider_id>/login/", login_not_required(social_login_view); name = "openid_connect_login"),
    path(sa_setting(:SOCIALACCOUNT_OPENID_CONNECT_URL_PREFIX) * "/<str:provider_id>/login/callback/", login_not_required(csrf_exempt(social_callback_view));
         name = "openid_connect_callback"),
    path("social/signup/", login_not_required(social_signup_view); name = "socialaccount_signup"),
    path("social/confirm-email/<str:key>/", login_not_required(social_verify_email_view); name = "socialaccount_verify_email"),
    path("social/connections/", social_connections_view; name = "socialaccount_connections"),
    path("<str:provider>/login/", login_not_required(social_login_view); name = "socialaccount_login"),
    path("<str:provider>/login/callback/", login_not_required(csrf_exempt(social_callback_view)); name = "socialaccount_callback"),
]))

# --- {% load socialaccount %}: provider_login_url, get_providers, get_social_accounts ---------------------------

"`{% load socialaccount %}`: `{% provider_login_url \"google\" process=\"connect\" next=\"/x/\" %}`, `{% get_providers as socialaccount_providers %}` and `{% get_social_accounts user as accounts %}`, as allauth's."
const SOCIALACCOUNT_LIBRARY = TagLibrary("socialaccount")
function sa_tag_provider_login_url(ctx, key; process = nothing, next = nothing, kw...)
    # (allauth's: a `next` from the page's request when none is given; other arguments go into the query string)
    nxt = next
    if nxt === nothing && ctx.request !== nothing
        n = get(ctx.request.GET, "next", "")
        isempty(n) || (nxt = n)
    end
    u = provider_login_url(string(key); process = process, next = nxt)
    extra = [string(k) => string(v) for (k, v) in kw if v !== nothing]
    isempty(extra) ? u : u * (occursin('?', u) ? "&" : "?") * urlencode_pairs(extra)
end
simple_tag!(sa_tag_provider_login_url, SOCIALACCOUNT_LIBRARY, "provider_login_url"; takes_context = true)
simple_tag!(SOCIALACCOUNT_LIBRARY, "get_providers") do
    [Dict{String,Any}("id" => a.key, "name" => a.name, "provider" => a.provider.id, "login_url" => provider_login_url(a.key)) for a in social_apps()]
end
simple_tag!(SOCIALACCOUNT_LIBRARY, "get_social_accounts") do user
    out = Dict{String,Vector{SocialAccount}}()
    user === nothing || !is_authenticated(user) && return out
    for a in order_by(filter(SocialAccount; user_id = user.id), "provider", "id")
        push!(get!(() -> SocialAccount[], out, a.provider), a)
    end
    out
end

const SOCIALACCOUNT_APP = App("socialaccount"; name = "juango.socialaccount", verbose_name = "Social Accounts", requires = ["auth", "sessions"],
                              settings = SOCIALACCOUNT_SETTINGS, ready = function ()
    if is_installed("admin")
        Admin.is_registered(SocialApp) || Admin.register!(SocialApp; list_display = [:name, :provider, :provider_id],
                                                          search_fields = [:name, :provider, :client_id])
        Admin.is_registered(SocialAccount) || Admin.register!(SocialAccount; list_display = [:user, :uid, :provider],
                                                              list_filter = [:provider], search_fields = [:uid, :user__username],
                                                              raw_id_fields = [:user])
        Admin.is_registered(SocialToken) || Admin.register!(SocialToken; list_display = [:app, :account, :expires_at],
                                                            raw_id_fields = [:account])
    end
end)
