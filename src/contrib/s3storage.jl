# --- S3-compatible file storage (django-storages' S3Storage) ---------------------------------------------------------
#
#     configure!(STORAGES = Dict("default" => Dict(:BACKEND => S3Storage, :OPTIONS => Dict(:bucket_name => "media"))),
#                AWS_ACCESS_KEY_ID = ENV["AWS_ACCESS_KEY_ID"], AWS_SECRET_ACCESS_KEY = ENV["AWS_SECRET_ACCESS_KEY"],
#                AWS_S3_REGION_NAME = "eu-west-2")
#     # MinIO, Cloudflare R2, Backblaze, ...: AWS_S3_ENDPOINT_URL = "https://<account>.r2.cloudflarestorage.com"
#
# Files go to a bucket over S3's REST API, each request signed with AWS Signature Version 4; `url(s, name)` is a
# pre-signed GET URL that expires (AWS_QUERYSTRING_EXPIRE), or a plain one with AWS_QUERYSTRING_AUTH = false or a
# custom domain (a CDN). FileField, ImageField and `default_storage` work with it as with a FileSystemStorage.

const S3_SETTINGS = [:AWS_ACCESS_KEY_ID => nothing, :AWS_SECRET_ACCESS_KEY => nothing, :AWS_SESSION_TOKEN => nothing,
                     :AWS_S3_ACCESS_KEY_ID => nothing, :AWS_S3_SECRET_ACCESS_KEY => nothing, :AWS_S3_SESSION_PROFILE => nothing,
                     :AWS_STORAGE_BUCKET_NAME => nothing, :AWS_S3_REGION_NAME => nothing, :AWS_S3_ENDPOINT_URL => nothing,
                     :AWS_S3_ADDRESSING_STYLE => nothing, :AWS_LOCATION => "", :AWS_DEFAULT_ACL => nothing,
                     :AWS_QUERYSTRING_AUTH => true, :AWS_QUERYSTRING_EXPIRE => 3600, :AWS_S3_FILE_OVERWRITE => true,
                     :AWS_S3_CUSTOM_DOMAIN => nothing, :AWS_S3_URL_PROTOCOL => "https:", :AWS_S3_OBJECT_PARAMETERS => Dict{String,String}(),
                     :AWS_S3_USE_SSL => true, :AWS_S3_VERIFY => nothing, :AWS_S3_PROXIES => nothing, :AWS_S3_SIGNATURE_VERSION => nothing,
                     :AWS_IS_GZIPPED => false, :GZIP_CONTENT_TYPES => ["text/css", "text/javascript", "application/javascript",
                                                                     "application/x-javascript", "image/svg+xml"],
                     :AWS_CLOUDFRONT_KEY => nothing, :AWS_CLOUDFRONT_KEY_ID => nothing,
                     :AWS_S3_MULTIPART_THRESHOLD => 8 * 1024 * 1024, :AWS_S3_MULTIPART_CHUNKSIZE => 8 * 1024 * 1024,
                     :AWS_CLOUDFRONT_KEY_PASSWORD => nothing, :AWS_S3_TRANSFER_CONFIG => nothing]
declare_settings!(S3_SETTINGS...)
s3_setting(k) = get(settings, k, Dict(S3_SETTINGS)[k])

"""
S3 credentials and where they came from: given (the options, AWS_* settings or environment variables), a profile of
the shared credentials file, or (refreshed before they expire) a web identity token, the ECS container endpoint or
the EC2 instance metadata service.
"""
mutable struct S3Credentials
    access_key::String
    secret_key::String
    token::Union{Nothing,String}
    expires::Union{Nothing,DateTime}          # (UTC; nothing: they don't expire)
    source::Symbol                            # :static, :profile, :process, :sso, :web_identity, :container, :instance
    params::Dict{String,String}               # (:process: the command; :sso: the account, role, region and token cache key)
    const lock::ReentrantLock
end
S3Credentials(ak, sk, tok, exp, src, params = Dict{String,String}()) = S3Credentials(ak, sk, tok, exp, src, params, ReentrantLock())

"""
    S3Storage(; bucket_name, access_key, secret_key, region_name, endpoint_url, location, ...)

Files in an S3 bucket (AWS, or anything that speaks its API: MinIO, Cloudflare R2, Backblaze B2, Wasabi), as
django-storages' S3Storage. Each option defaults to its AWS_* setting: `bucket_name` (AWS_STORAGE_BUCKET_NAME),
`access_key`, `secret_key`, `security_token` (AWS_S3_ACCESS_KEY_ID or AWS_ACCESS_KEY_ID, ...), `session_profile`
(AWS_S3_SESSION_PROFILE), `region_name` (AWS_S3_REGION_NAME, "us-east-1"), `endpoint_url` (AWS_S3_ENDPOINT_URL;
AWS's otherwise), `addressing_style` (`:path`, or `:virtual` for bucket.host; path with an endpoint_url, else
virtual), `location` (a prefix for every name), `default_acl` (sent as x-amz-acl), `querystring_auth` and
`querystring_expire` (pre-signed URLs), `file_overwrite` (true, as django-storages: a name already taken is
overwritten; false finds a free one), `custom_domain` and `url_protocol`, `object_parameters` (headers for each
upload: "Cache-Control" => ...), `use_ssl` (false: http:// to AWS), `verify` (false: don't check the TLS
certificate), `proxies` (`Dict("https" => "http://proxy:3128")`), `signature_version` ("s3v4", or "s3" for the
legacy Signature Version 2 some S3-compatible services still need),
`gzip` and `gzip_content_types` (AWS_IS_GZIPPED, GZIP_CONTENT_TYPES: those uploads are gzipped, with
Content-Encoding: gzip), `cloudfront_key` and `cloudfront_key_id` (AWS_CLOUDFRONT_KEY, a PEM RSA private key, and
AWS_CLOUDFRONT_KEY_ID: URLs on the custom domain are CloudFront signed URLs; `url(s, name; starts, ip_address,
resource)` signs a custom policy; `cloudfront_key_password`, AWS_CLOUDFRONT_KEY_PASSWORD, decrypts an encrypted key),
`multipart_threshold` and `multipart_chunksize` (AWS_S3_MULTIPART_THRESHOLD / _CHUNKSIZE, 8 MiB: bigger uploads go
in parts, read a part at a time from a file or stream, so they can be larger than memory and than S3's 5 GB single
PUT), `max_concurrency` (10 parts uploaded at once; `use_threads = false`: one at a time) and `transfer_config`
(AWS_S3_TRANSFER_CONFIG: those four as a Dict, as boto3's TransferConfig).

Without credentials given, they're looked up as boto3 does: the AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and
AWS_SESSION_TOKEN environment variables, the profile (`session_profile`, AWS_PROFILE or "default") of the shared
credentials file (AWS_SHARED_CREDENTIALS_FILE, ~/.aws/credentials) or config file (AWS_CONFIG_FILE, ~/.aws/config):
its keys, its `credential_process` (a command printing them as JSON) or its IAM Identity Center (SSO) role
(`sso_account_id`, `sso_role_name` and `sso_session` or `sso_start_url`/`sso_region`: the token `aws sso login`
cached in ~/.aws/sso/cache is exchanged for the role's credentials), a web identity token (AWS_WEB_IDENTITY_TOKEN_FILE and AWS_ROLE_ARN, through STS), the ECS container endpoint
(AWS_CONTAINER_CREDENTIALS_RELATIVE_URI or _FULL_URI) and the EC2 instance metadata service (IMDSv2; not with
AWS_EC2_METADATA_DISABLED=true). Temporary credentials are refreshed before they expire.
"""
struct S3Storage <: Storage
    bucket_name::String
    creds::S3Credentials
    region_name::String
    endpoint_url::Union{Nothing,String}
    addressing_style::Symbol
    location::String
    default_acl::Union{Nothing,String}
    querystring_auth::Bool
    querystring_expire::Int
    file_overwrite::Bool
    custom_domain::Union{Nothing,String}
    url_protocol::String
    object_parameters::Dict{String,String}
    use_ssl::Bool
    verify::Bool
    proxies::Dict{String,String}
    gzip::Bool
    gzip_content_types::Vector{String}
    cloudfront_key::Union{Nothing,Tuple{BigInt,BigInt}}   # (n, d)
    cloudfront_key_id::Union{Nothing,String}
    multipart_threshold::Int
    multipart_chunksize::Int
    signature_version::String                 # ("s3v4", or "s3": Signature Version 2)
    max_concurrency::Int                      # (parts uploaded at once)
end
s3_nothing(x) = x === nothing || x == "" ? nothing : x
function S3Storage(; bucket_name = s3_setting(:AWS_STORAGE_BUCKET_NAME),
                   access_key = something(s3_setting(:AWS_S3_ACCESS_KEY_ID), s3_setting(:AWS_ACCESS_KEY_ID), Some(nothing)),
                   secret_key = something(s3_setting(:AWS_S3_SECRET_ACCESS_KEY), s3_setting(:AWS_SECRET_ACCESS_KEY), Some(nothing)),
                   security_token = s3_setting(:AWS_SESSION_TOKEN), session_profile = s3_setting(:AWS_S3_SESSION_PROFILE),
                   region_name = something(s3_setting(:AWS_S3_REGION_NAME), get(ENV, "AWS_DEFAULT_REGION", nothing), get(ENV, "AWS_REGION", nothing), "us-east-1"),
                   endpoint_url = s3_setting(:AWS_S3_ENDPOINT_URL), addressing_style = s3_setting(:AWS_S3_ADDRESSING_STYLE),
                   location = s3_setting(:AWS_LOCATION), default_acl = s3_setting(:AWS_DEFAULT_ACL),
                   querystring_auth = s3_setting(:AWS_QUERYSTRING_AUTH), querystring_expire = s3_setting(:AWS_QUERYSTRING_EXPIRE),
                   file_overwrite = s3_setting(:AWS_S3_FILE_OVERWRITE), custom_domain = s3_setting(:AWS_S3_CUSTOM_DOMAIN),
                   url_protocol = s3_setting(:AWS_S3_URL_PROTOCOL), object_parameters = s3_setting(:AWS_S3_OBJECT_PARAMETERS),
                   use_ssl = s3_setting(:AWS_S3_USE_SSL), verify = s3_setting(:AWS_S3_VERIFY), proxies = s3_setting(:AWS_S3_PROXIES),
                   signature_version = s3_setting(:AWS_S3_SIGNATURE_VERSION),
                   gzip = s3_setting(:AWS_IS_GZIPPED), gzip_content_types = s3_setting(:GZIP_CONTENT_TYPES),
                   cloudfront_key = s3_setting(:AWS_CLOUDFRONT_KEY), cloudfront_key_id = s3_setting(:AWS_CLOUDFRONT_KEY_ID),
                   multipart_threshold = nothing, multipart_chunksize = nothing,
                   cloudfront_key_password = s3_setting(:AWS_CLOUDFRONT_KEY_PASSWORD), transfer_config = s3_setting(:AWS_S3_TRANSFER_CONFIG),
                   max_concurrency = nothing, use_threads = nothing)
    # (boto3's TransferConfig: AWS_S3_TRANSFER_CONFIG / transfer_config, a Dict or NamedTuple of multipart_threshold,
    #  multipart_chunksize, max_concurrency (10) and use_threads (true; false: one part at a time); keywords win)
    tc = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(something(transfer_config, Dict{Symbol,Any}())))
    for k in keys(tc)
        k in (:multipart_threshold, :multipart_chunksize, :max_concurrency, :use_threads, :num_download_attempts, :max_io_queue, :io_chunksize) ||
            throw(ImproperlyConfigured("S3Storage: transfer_config has no option $k"))
    end
    multipart_threshold = something(multipart_threshold, get(tc, :multipart_threshold, nothing), s3_setting(:AWS_S3_MULTIPART_THRESHOLD))
    multipart_chunksize = something(multipart_chunksize, get(tc, :multipart_chunksize, nothing), s3_setting(:AWS_S3_MULTIPART_CHUNKSIZE))
    max_concurrency = something(max_concurrency, get(tc, :max_concurrency, nothing), 10)
    use_threads = something(use_threads, get(tc, :use_threads, nothing), true)
    Int(max_concurrency) >= 1 || throw(ImproperlyConfigured("S3Storage: max_concurrency must be at least 1"))
    bucket_name === nothing && throw(ImproperlyConfigured("S3Storage needs a bucket_name (AWS_STORAGE_BUCKET_NAME)"))
    creds = s3_find_credentials(s3_nothing(access_key), s3_nothing(secret_key), s3_nothing(security_token), s3_nothing(session_profile))
    creds === nothing && throw(ImproperlyConfigured("S3Storage needs credentials: access_key and secret_key (AWS_ACCESS_KEY_ID, " *
                                                    "AWS_SECRET_ACCESS_KEY), a profile, or a role (web identity, ECS, EC2)"))
    style = addressing_style === nothing ? (endpoint_url === nothing ? :virtual : :path) : Symbol(addressing_style)
    style in (:path, :virtual) || throw(ImproperlyConfigured("S3Storage: addressing_style is :path or :virtual"))
    signature_version in (nothing, "s3v4", "v4", "s3", "s3v2", "v2") ||
        throw(ImproperlyConfigured("S3Storage: signature_version $(repr(signature_version)) isn't supported (\"s3v4\", or \"s3\" for Signature Version 2)"))
    multipart_chunksize >= 5 * 1024 * 1024 || throw(ImproperlyConfigured("S3Storage: multipart_chunksize must be at least 5 MiB (S3's smallest part)"))
    (cloudfront_key === nothing) == (cloudfront_key_id === nothing) ||
        throw(ImproperlyConfigured("S3Storage: AWS_CLOUDFRONT_KEY and AWS_CLOUDFRONT_KEY_ID go together"))
    S3Storage(string(bucket_name), creds, string(region_name), endpoint_url === nothing ? nothing : rstrip(string(endpoint_url), '/'), style,
              strip(string(something(location, "")), '/'), default_acl === nothing ? nothing : string(default_acl), querystring_auth === true,
              Int(querystring_expire), file_overwrite === true, custom_domain === nothing ? nothing : string(custom_domain), string(url_protocol),
              Dict{String,String}(string(k) => string(v) for (k, v) in pairs(object_parameters)), use_ssl !== false, verify !== false,
              Dict{String,String}(string(k) => string(v) for (k, v) in pairs(something(proxies, Dict()))), gzip === true,
              String[string(t) for t in gzip_content_types], cloudfront_key === nothing ? nothing : rsa_private_key(cloudfront_key; password = cloudfront_key_password),
              cloudfront_key_id === nothing ? nothing : string(cloudfront_key_id), Int(multipart_threshold), Int(multipart_chunksize),
              signature_version in ("s3", "s3v2", "v2") ? "s3" : "s3v4", use_threads === false ? 1 : Int(max_concurrency))
end
Base.show(io::IO, s::S3Storage) = print(io, "S3Storage(\"", s.bucket_name, "\")")

# --- credentials: given, a profile, or a role (web identity, ECS, EC2), as boto3's chain ---------------------------

"A section of an INI file (the AWS credentials and config files), or nothing."
function s3_ini_section(file, section)
    isfile(file) || return nothing
    cur, out = nothing, nothing
    for line in eachline(file)
        l = strip(line)
        (isempty(l) || startswith(l, '#') || startswith(l, ';')) && continue
        m = match(r"^\[(.+)\]$", l)
        if m !== nothing
            cur = strip(m[1])
            cur == section && (out = Dict{String,String}())
            continue
        end
        if cur == section && out !== nothing
            kv = split(l, '='; limit = 2)
            length(kv) == 2 && (out[lowercase(strip(kv[1]))] = strip(kv[2]))
        end
    end
    out
end
function s3_profile_credentials(profile)
    home = homedir()
    cf = s3_ini_section(get(ENV, "AWS_SHARED_CREDENTIALS_FILE", joinpath(home, ".aws", "credentials")), profile)
    conffile = get(ENV, "AWS_CONFIG_FILE", joinpath(home, ".aws", "config"))
    cfg = s3_ini_section(conffile, profile == "default" ? "default" : "profile " * profile)
    for d in (cf, cfg)
        d !== nothing && haskey(d, "aws_access_key_id") && haskey(d, "aws_secret_access_key") &&
            return S3Credentials(d["aws_access_key_id"], d["aws_secret_access_key"], get(d, "aws_session_token", nothing), nothing, :profile)
    end
    # (#590) credential_process: a command that prints the credentials as JSON (fetched when first used, again when they expire)
    for d in (cf, cfg)
        d !== nothing && haskey(d, "credential_process") &&
            return S3Credentials("", "", nothing, DateTime(0), :process, Dict("command" => d["credential_process"]))
    end
    # (#590) IAM Identity Center (SSO): the token `aws sso login` cached, exchanged for the role's credentials
    if cfg !== nothing && haskey(cfg, "sso_account_id") && haskey(cfg, "sso_role_name")
        sess = haskey(cfg, "sso_session") ? s3_ini_section(conffile, "sso-session " * cfg["sso_session"]) : cfg
        sess === nothing && throw(ImproperlyConfigured("S3Storage: the profile $(repr(profile)) names an sso-session that isn't in $conffile"))
        region = get(sess, "sso_region", get(cfg, "sso_region", ""))
        isempty(region) && throw(ImproperlyConfigured("S3Storage: the profile $(repr(profile)) has no sso_region"))
        cache_key = haskey(cfg, "sso_session") ? cfg["sso_session"] : get(sess, "sso_start_url", "")
        return S3Credentials("", "", nothing, DateTime(0), :sso, Dict("account_id" => cfg["sso_account_id"], "role_name" => cfg["sso_role_name"],
                                                                      "region" => region, "cache_key" => cache_key,
                                                                      "start_url" => get(sess, "sso_start_url", ""),
                                                                      "refreshable" => haskey(cfg, "sso_session") ? "1" : ""))
    end
    nothing
end

"The credentials to sign with: given, the environment, a profile, else a role (fetched when first used)."
function s3_find_credentials(ak, sk, tok, profile)
    ak !== nothing && sk !== nothing && return S3Credentials(string(ak), string(sk), tok === nothing ? nothing : string(tok), nothing, :static)
    if profile === nothing
        eak, esk = get(ENV, "AWS_ACCESS_KEY_ID", ""), get(ENV, "AWS_SECRET_ACCESS_KEY", "")
        !isempty(eak) && !isempty(esk) && return S3Credentials(eak, esk, s3_nothing(get(ENV, "AWS_SESSION_TOKEN", nothing)), nothing, :static)
    end
    c = s3_profile_credentials(string(something(profile, s3_nothing(get(ENV, "AWS_PROFILE", nothing)), "default")))
    c === nothing || return c
    profile === nothing || throw(ImproperlyConfigured("S3Storage: no credentials for the profile $(repr(profile))"))
    src = !isempty(get(ENV, "AWS_WEB_IDENTITY_TOKEN_FILE", "")) && !isempty(get(ENV, "AWS_ROLE_ARN", "")) ? :web_identity :
          !isempty(get(ENV, "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI", "")) || !isempty(get(ENV, "AWS_CONTAINER_CREDENTIALS_FULL_URI", "")) ? :container :
          lowercase(get(ENV, "AWS_EC2_METADATA_DISABLED", "false")) != "true" ? :instance : nothing
    src === nothing ? nothing : S3Credentials("", "", nothing, DateTime(0), src)       # (expired: fetched on first use)
end

s3_iso_time(s) = DateTime(replace(string(s), r"(\.\d+)?(Z|[+-]00:?00)$" => ""), dateformat"yyyy-mm-dd\THH:MM:SS")
"""
    s3_sso_token(cache_dir, cache_key; start_url, region, refresh = true, now = now(UTC)) -> Dict

The IAM Identity Center (SSO) token `aws sso login` cached in `cache_dir` (~/.aws/sso/cache, the file named by the
SHA-1 of `cache_key`: the sso-session's name, or a legacy profile's start URL), as botocore's SSOTokenProvider: within
15 minutes of expiring, a token of an sso-session (`refresh`) with a refresh token and an unexpired client registration
is refreshed through SSO OIDC's CreateToken (grant_type refresh_token; AWS_ENDPOINT_URL_SSO_OIDC overrides
https://oidc.<region>.amazonaws.com) and written back. A token that has expired and can't be refreshed is an error.
"""
function s3_sso_token(cache_dir, cache_key; start_url = "", region = "", refresh::Bool = true, now::DateTime = Dates.now(Dates.UTC))
    f = joinpath(cache_dir, bytes2hex(SHA.sha1(cache_key)) * ".json")
    isfile(f) || throw(ErrorException("S3 credentials: no SSO token cached (run `aws sso login`)"))
    tokd = JSON.parse(read(f, String))
    (haskey(tokd, "accessToken") && haskey(tokd, "expiresAt")) ||
        throw(ErrorException("S3 credentials: the cached SSO token has no accessToken or expiresAt (run `aws sso login`)"))
    if refresh && s3_iso_time(tokd["expiresAt"]) - now < Dates.Minute(15) &&
       all(k -> haskey(tokd, k), ("refreshToken", "clientId", "clientSecret", "registrationExpiresAt")) &&
       s3_iso_time(tokd["registrationExpiresAt"]) > now
        ep = rstrip(get(ENV, "AWS_ENDPOINT_URL_SSO_OIDC", "https://oidc.$region.amazonaws.com"), '/')
        body = JSON.json(Dict("grantType" => "refresh_token", "clientId" => tokd["clientId"], "clientSecret" => tokd["clientSecret"],
                              "refreshToken" => tokd["refreshToken"]))
        r = try
            HTTP.request("POST", ep * "/token", ["Content-Type" => "application/json"], body; status_exception = false, retry = false,
                         connect_timeout = 5, request_timeout = 5)
        catch e
            e isa InterruptException && rethrow()
            nothing                                     # (the cached token may still do: botocore's warning, not an error)
        end
        if r !== nothing && r.status == 200
            d = JSON.parse(String(copy(r.body)))
            new = Dict{String,Any}("startUrl" => start_url, "region" => region, "accessToken" => string(d["accessToken"]),
                                   "expiresAt" => Dates.format(now + Dates.Second(round(Int, d["expiresIn"])), dateformat"yyyy-mm-dd\THH:MM:SS") * "Z",
                                   "clientId" => tokd["clientId"], "clientSecret" => tokd["clientSecret"],
                                   "registrationExpiresAt" => tokd["registrationExpiresAt"])
            haskey(d, "refreshToken") && (new["refreshToken"] = string(d["refreshToken"]))
            tokd = new
            write(f, JSON.json(tokd))
        end
    end
    s3_iso_time(tokd["expiresAt"]) <= now && throw(ErrorException("S3 credentials: the SSO token has expired (run `aws sso login`)"))
    tokd
end
function s3_fetch_role_credentials!(c::S3Credentials)
    t = 5
    if c.source === :process
        # (the credential_process protocol: {"Version": 1, "AccessKeyId", "SecretAccessKey", "SessionToken", "Expiration"})
        args = Base.shell_split(c.params["command"])
        out = try
            read(Cmd(String.(args)), String)
        catch e
            throw(ErrorException("S3 credentials: credential_process $(repr(c.params["command"])) failed: $(sprint(showerror, e))"))
        end
        d = JSON.parse(out)
        get(d, "Version", nothing) == 1 || throw(ErrorException("S3 credentials: credential_process gave Version $(repr(get(d, "Version", nothing))), not 1"))
        c.access_key, c.secret_key = string(d["AccessKeyId"]), string(d["SecretAccessKey"])
        c.token = s3_nothing(get(d, "SessionToken", nothing))
        c.expires = s3_nothing(get(d, "Expiration", nothing)) === nothing ? nothing : s3_iso_time(d["Expiration"])
        return c
    elseif c.source === :sso
        tokd = s3_sso_token(joinpath(homedir(), ".aws", "sso", "cache"), c.params["cache_key"]; start_url = c.params["start_url"],
                            region = c.params["region"], refresh = !isempty(get(c.params, "refreshable", "")))
        ep = rstrip(get(ENV, "AWS_ENDPOINT_URL_SSO", "https://portal.sso.$(c.params["region"]).amazonaws.com"), '/')
        r = HTTP.request("GET", ep * "/federation/credentials?" * s3_canonical_query(["role_name" => c.params["role_name"], "account_id" => c.params["account_id"]]),
                         ["x-amz-sso_bearer_token" => string(tokd["accessToken"])]; status_exception = false, retry = false, connect_timeout = t, request_timeout = t)
        r.status == 200 || throw(ErrorException("S3 credentials: SSO GetRoleCredentials answered HTTP $(r.status)"))
        rc = JSON.parse(String(copy(r.body)))["roleCredentials"]
        c.access_key, c.secret_key, c.token = string(rc["accessKeyId"]), string(rc["secretAccessKey"]), s3_nothing(get(rc, "sessionToken", nothing))
        c.expires = Dates.unix2datetime(rc["expiration"] / 1000)
        return c
    elseif c.source === :web_identity
        tok = strip(read(ENV["AWS_WEB_IDENTITY_TOKEN_FILE"], String))
        ep = rstrip(get(ENV, "AWS_ENDPOINT_URL_STS", "https://sts.amazonaws.com"), '/')
        q = ["Action" => "AssumeRoleWithWebIdentity", "Version" => "2011-06-15", "RoleArn" => ENV["AWS_ROLE_ARN"],
             "RoleSessionName" => get(ENV, "AWS_ROLE_SESSION_NAME", "juango-" * string(round(Int, time()))), "WebIdentityToken" => tok]
        r = HTTP.request("GET", ep * "/?" * s3_canonical_query(q); status_exception = false, retry = false, connect_timeout = t, request_timeout = t)
        body = String(copy(r.body))
        r.status == 200 || throw(ErrorException("S3 credentials: AssumeRoleWithWebIdentity failed: HTTP $(r.status)"))
        x(tag) = (m = match(Regex("<$tag>(.*?)</$tag>", "s"), body); m === nothing ? "" : xml_unescape(m[1]))
        c.access_key, c.secret_key, c.token, c.expires = x("AccessKeyId"), x("SecretAccessKey"), x("SessionToken"), s3_iso_time(x("Expiration"))
        return c
    end
    d = if c.source === :container
        rel = get(ENV, "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI", "")
        u = isempty(rel) ? ENV["AWS_CONTAINER_CREDENTIALS_FULL_URI"] : "http://169.254.170.2" * rel
        hs = Pair{String,String}[]
        tf = get(ENV, "AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE", "")
        at = isempty(tf) ? get(ENV, "AWS_CONTAINER_AUTHORIZATION_TOKEN", "") : strip(read(tf, String))
        isempty(at) || push!(hs, "Authorization" => at)
        r = HTTP.request("GET", u, hs; status_exception = false, retry = false, connect_timeout = t, request_timeout = t)
        r.status == 200 || throw(ErrorException("S3 credentials: the container endpoint answered HTTP $(r.status)"))
        JSON.parse(String(copy(r.body)))
    else                                                    # (IMDSv2: a session token, the role, its credentials)
        base = rstrip(get(ENV, "AWS_EC2_METADATA_SERVICE_ENDPOINT", "http://169.254.169.254"), '/')
        r = HTTP.request("PUT", base * "/latest/api/token", ["X-aws-ec2-metadata-token-ttl-seconds" => "21600"];
                         status_exception = false, retry = false, connect_timeout = 1, request_timeout = 2)
        r.status == 200 || throw(ErrorException("S3 credentials: no credentials found (the instance metadata service answered HTTP $(r.status))"))
        hs = ["X-aws-ec2-metadata-token" => String(copy(r.body))]
        r = HTTP.request("GET", base * "/latest/meta-data/iam/security-credentials/", hs; status_exception = false, retry = false, connect_timeout = 1, request_timeout = 2)
        r.status == 200 || throw(ErrorException("S3 credentials: the instance has no role (HTTP $(r.status))"))
        role = strip(first(split(String(copy(r.body)), '\n')))
        r = HTTP.request("GET", base * "/latest/meta-data/iam/security-credentials/" * role, hs; status_exception = false, retry = false, connect_timeout = 1, request_timeout = 2)
        r.status == 200 || throw(ErrorException("S3 credentials: the role's credentials answered HTTP $(r.status)"))
        JSON.parse(String(copy(r.body)))
    end
    c.access_key, c.secret_key = string(d["AccessKeyId"]), string(d["SecretAccessKey"])
    c.token = s3_nothing(get(d, "Token", nothing))
    c.expires = haskey(d, "Expiration") ? s3_iso_time(d["Expiration"]) : nothing
    c
end
"The credentials to sign a request with, fetched again when they expire within five minutes."
function s3_credentials(s::S3Storage)
    c = s.creds
    c.expires === nothing && return c
    lock(c.lock) do
        c.expires - now(Dates.UTC) < Dates.Minute(5) && s3_fetch_role_credentials!(c)
    end
    c
end

# --- CloudFront signed URLs (an RSA key in PEM, RSA-SHA1) -------------------------------------------------------------

"Read one DER element: (tag, the content's range, the next position)."
function der_read(b::Vector{UInt8}, i::Int)
    tag = b[i]
    l = Int(b[i+1]); i += 2
    if l >= 0x80
        n = l & 0x7f
        l = 0
        for _ in 1:n
            l = (l << 8) | Int(b[i]); i += 1
        end
    end
    tag, i:i+l-1, i + l
end
der_ints(b, r) = (out = BigInt[]; i = first(r); while i <= last(r); t, c, i = der_read(b, i); t == 0x02 && push!(out, bytes_to_bigint(b[c])); end; out)
"The elements of a DER SEQUENCE's content `r`: (tag, content range) pairs."
der_items(b, r) = (out = Tuple{UInt8,UnitRange{Int}}[]; i = first(r); while i <= last(r); t, c, i = der_read(b, i); push!(out, (t, c)); end; out)
"Whether `b` is one whole DER SEQUENCE (a decrypted key's check: a wrong password can still leave good padding)."
function der_is_sequence(b::AbstractVector{UInt8})
    length(b) >= 2 && b[1] == 0x30 || return false
    l, i = Int(b[2]), 3
    if l >= 0x80
        n = l & 0x7f
        (1 <= n <= 4 && length(b) >= 2 + n) || return false
        l = 0
        for _ in 1:n
            l = (l << 8) | Int(b[i]); i += 1
        end
    end
    i + l - 1 == length(b)
end
"A DER OBJECT IDENTIFIER's content as dotted text."
function der_oid(b::AbstractVector{UInt8})
    parts = Int[div(b[1], 40), b[1] % 40]
    v = 0
    for x in b[2:end]
        v = (v << 7) | (x & 0x7f)
        x & 0x80 == 0 && (push!(parts, v); v = 0)
    end
    join(parts, ".")
end

# --- AES-CBC decryption, PBKDF2 and encrypted PEM keys (#590) -------------------------------------------------------
# (enough to read a private key that `openssl` or `cryptography` wrote with a password: PKCS#8's PBES2 with PBKDF2 and
#  AES-128/192/256-CBC, and the traditional "Proc-Type: 4,ENCRYPTED" form with AES-*-CBC; DES and Triple DES below, #594)

const AES_SBOX, AES_INV_SBOX = let
    gmul(a, b) = (p = 0x00; for _ in 1:8; (b & 0x01) != 0 && (p ⊻= a); hi = a & 0x80; a <<= 1; hi != 0 && (a ⊻= 0x1b); b >>= 1; end; p)
    inv(a) = a == 0x00 ? 0x00 : (r = 0x01; for _ in 1:254; r = gmul(r, a); end; r)
    rotl(x, n) = (x << n) | (x >> (8 - n))
    s = UInt8[(i = inv(UInt8(x)); i ⊻ rotl(i, 1) ⊻ rotl(i, 2) ⊻ rotl(i, 3) ⊻ rotl(i, 4) ⊻ 0x63) for x in 0:255]
    is = zeros(UInt8, 256)
    for x in 0:255
        is[s[x+1]+1] = UInt8(x)
    end
    s, is
end
aes_xtime(a::UInt8) = (a << 1) ⊻ ((a & 0x80) != 0 ? 0x1b : 0x00)
aes_mul(a::UInt8, b::UInt8) = (p = 0x00; for _ in 1:8; (b & 0x01) != 0 && (p ⊻= a); a = aes_xtime(a); b >>= 1; end; p)
"The AES round keys (16 bytes a round) of a 16, 24 or 32 byte key."
function aes_expand_key(key::AbstractVector{UInt8})
    nk = length(key) ÷ 4
    nk in (4, 6, 8) && length(key) == 4nk || throw(ArgumentError("an AES key is 16, 24 or 32 bytes"))
    nr = nk + 6
    w = Vector{UInt8}(key)
    rcon = 0x01
    for i in nk:(4 * (nr + 1) - 1)
        t = w[4(i-1)+1:4i]
        if i % nk == 0
            t = UInt8[AES_SBOX[t[2]+1] ⊻ rcon, AES_SBOX[t[3]+1], AES_SBOX[t[4]+1], AES_SBOX[t[1]+1]]
            rcon = aes_xtime(rcon)
        elseif nk > 6 && i % nk == 4
            t = UInt8[AES_SBOX[x+1] for x in t]
        end
        append!(w, t .⊻ w[4(i-nk)+1:4(i-nk)+4])
    end
    w, nr
end
"Decrypt one 16-byte block with the round keys `w` (`nr` rounds)."
function aes_decrypt_block(w::Vector{UInt8}, nr::Int, blk::AbstractVector{UInt8})
    s = Vector{UInt8}(blk) .⊻ w[16nr+1:16nr+16]
    for rnd in nr-1:-1:0
        t = similar(s)                                  # (InvShiftRows and InvSubBytes; s[r + 4c] is row r, column c)
        for c in 0:3, r in 0:3
            t[r+4c+1] = AES_INV_SBOX[s[r+4*mod(c - r, 4)+1]+1]
        end
        s = t .⊻ w[16rnd+1:16rnd+16]
        rnd == 0 && break
        for c in 0:3                                    # (InvMixColumns)
            a = s[4c+1:4c+4]
            s[4c+1] = aes_mul(a[1], 0x0e) ⊻ aes_mul(a[2], 0x0b) ⊻ aes_mul(a[3], 0x0d) ⊻ aes_mul(a[4], 0x09)
            s[4c+2] = aes_mul(a[1], 0x09) ⊻ aes_mul(a[2], 0x0e) ⊻ aes_mul(a[3], 0x0b) ⊻ aes_mul(a[4], 0x0d)
            s[4c+3] = aes_mul(a[1], 0x0d) ⊻ aes_mul(a[2], 0x09) ⊻ aes_mul(a[3], 0x0e) ⊻ aes_mul(a[4], 0x0b)
            s[4c+4] = aes_mul(a[1], 0x0b) ⊻ aes_mul(a[2], 0x0d) ⊻ aes_mul(a[3], 0x09) ⊻ aes_mul(a[4], 0x0e)
        end
    end
    s
end
"AES-CBC decryption with PKCS#7 padding removed (an ArgumentError when the padding is wrong: usually a wrong password)."
function aes_cbc_decrypt(key::AbstractVector{UInt8}, iv::AbstractVector{UInt8}, data::AbstractVector{UInt8})
    (length(data) % 16 == 0 && !isempty(data)) || throw(ArgumentError("AES-CBC data isn't a whole number of blocks"))
    w, nr = aes_expand_key(key)
    out, prev = UInt8[], Vector{UInt8}(iv)
    for i in 1:16:length(data)
        blk = data[i:i+15]
        append!(out, aes_decrypt_block(w, nr, blk) .⊻ prev)
        prev = blk
    end
    p = Int(out[end])
    (1 <= p <= 16 && all(==(UInt8(p)), out[end-p+1:end])) || throw(ArgumentError("bad padding (a wrong password?)"))
    out[1:end-p]
end
# --- DES and Triple DES (DES-EDE3) CBC decryption, PBES1, PKCS#12's PBE (#594) ----------------------------------------
# (for keys encrypted the older ways: `openssl pkcs8 -v2 des3`, `-v1 PBE-SHA1-3DES`, `-v1 PBE-MD5-DES`, and
#  `openssl rsa -des3 -traditional`; FIPS 46-3's tables, bit 1 the most significant)
const DES_IP = UInt8[58,50,42,34,26,18,10,2,60,52,44,36,28,20,12,4,62,54,46,38,30,22,14,6,64,56,48,40,32,24,16,8,
                     57,49,41,33,25,17,9,1,59,51,43,35,27,19,11,3,61,53,45,37,29,21,13,5,63,55,47,39,31,23,15,7]
const DES_FP = UInt8[40,8,48,16,56,24,64,32,39,7,47,15,55,23,63,31,38,6,46,14,54,22,62,30,37,5,45,13,53,21,61,29,
                     36,4,44,12,52,20,60,28,35,3,43,11,51,19,59,27,34,2,42,10,50,18,58,26,33,1,41,9,49,17,57,25]
const DES_E = UInt8[32,1,2,3,4,5,4,5,6,7,8,9,8,9,10,11,12,13,12,13,14,15,16,17,16,17,18,19,20,21,20,21,22,23,24,25,
                    24,25,26,27,28,29,28,29,30,31,32,1]
const DES_P = UInt8[16,7,20,21,29,12,28,17,1,15,23,26,5,18,31,10,2,8,24,14,32,27,3,9,19,13,30,6,22,11,4,25]
const DES_PC1 = UInt8[57,49,41,33,25,17,9,1,58,50,42,34,26,18,10,2,59,51,43,35,27,19,11,3,60,52,44,36,
                      63,55,47,39,31,23,15,7,62,54,46,38,30,22,14,6,61,53,45,37,29,21,13,5,28,20,12,4]
const DES_PC2 = UInt8[14,17,11,24,1,5,3,28,15,6,21,10,23,19,12,4,26,8,16,7,27,20,13,2,
                      41,52,31,37,47,55,30,40,51,45,33,48,44,49,39,56,34,53,46,42,50,36,29,32]
const DES_SHIFTS = (1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1)
const DES_SBOX = UInt8[
    14 4 13 1 2 15 11 8 3 10 6 12 5 9 0 7; 0 15 7 4 14 2 13 1 10 6 12 11 9 5 3 8; 4 1 14 8 13 6 2 11 15 12 9 7 3 10 5 0; 15 12 8 2 4 9 1 7 5 11 3 14 10 0 6 13;
    15 1 8 14 6 11 3 4 9 7 2 13 12 0 5 10; 3 13 4 7 15 2 8 14 12 0 1 10 6 9 11 5; 0 14 7 11 10 4 13 1 5 8 12 6 9 3 2 15; 13 8 10 1 3 15 4 2 11 6 7 12 0 5 14 9;
    10 0 9 14 6 3 15 5 1 13 12 7 11 4 2 8; 13 7 0 9 3 4 6 10 2 8 5 14 12 11 15 1; 13 6 4 9 8 15 3 0 11 1 2 12 5 10 14 7; 1 10 13 0 6 9 8 7 4 15 14 3 11 5 2 12;
    7 13 14 3 0 6 9 10 1 2 8 5 11 12 4 15; 13 8 11 5 6 15 0 3 4 7 2 12 1 10 14 9; 10 6 9 0 12 11 7 13 15 1 3 14 5 2 8 4; 3 15 0 6 10 1 13 8 9 4 5 11 12 7 2 14;
    2 12 4 1 7 10 11 6 8 5 3 15 13 0 14 9; 14 11 2 12 4 7 13 1 5 0 15 10 3 9 8 6; 4 2 1 11 10 13 7 8 15 9 12 5 6 3 0 14; 11 8 12 7 1 14 2 13 6 15 0 9 10 4 5 3;
    12 1 10 15 9 2 6 8 0 13 3 4 14 7 5 11; 10 15 4 2 7 12 9 5 6 1 13 14 0 11 3 8; 9 14 15 5 2 8 12 3 7 0 4 10 1 13 11 6; 4 3 2 12 9 5 15 10 11 14 1 7 6 0 8 13;
    4 11 2 14 15 0 8 13 3 12 9 7 5 10 6 1; 13 0 11 7 4 9 1 10 14 3 5 12 2 15 8 6; 1 4 11 13 12 3 7 14 10 15 6 8 0 5 9 2; 6 11 13 8 1 4 10 7 9 5 0 15 14 2 3 12;
    13 2 8 4 6 15 11 1 10 9 3 14 5 0 12 7; 1 15 13 8 10 3 7 4 12 5 6 11 0 14 9 2; 7 11 4 1 9 12 14 2 0 6 10 13 15 3 5 8; 2 1 14 7 4 10 8 13 15 12 9 0 3 5 6 11]
"Permute the `nin`-bit value `x` by `tab` (bit 1 the most significant)."
function des_permute(x::UInt64, tab::Vector{UInt8}, nin::Int)
    out = UInt64(0)
    for p in tab
        out = (out << 1) | ((x >> (nin - p)) & 0x01)
    end
    out
end
"DES's 16 round keys (48 bits each) of an 8-byte key."
function des_subkeys(key::AbstractVector{UInt8})
    length(key) == 8 || throw(ArgumentError("a DES key is 8 bytes"))
    cd = des_permute(foldl((a, b) -> (a << 8) | b, UInt64.(key); init = UInt64(0)), DES_PC1, 64)
    c, d = cd >> 28, cd & 0x0fffffff
    ks = Vector{UInt64}(undef, 16)
    for (r, s) in enumerate(DES_SHIFTS)
        c = ((c << s) | (c >> (28 - s))) & 0x0fffffff
        d = ((d << s) | (d >> (28 - s))) & 0x0fffffff
        ks[r] = des_permute((c << 28) | d, DES_PC2, 56)
    end
    ks
end
"One DES block (a UInt64) through the round keys `ks` (in reverse order to decrypt)."
function des_block(ks::Vector{UInt64}, blk::UInt64, decrypt::Bool)
    lr = des_permute(blk, DES_IP, 64)
    l, r = lr >> 32, lr & 0xffffffff
    for i in 1:16
        e = des_permute(r, DES_E, 32) ⊻ ks[decrypt ? 17 - i : i]
        f = UInt64(0)
        for j in 0:7
            six = (e >> (42 - 6j)) & 0x3f
            row, col = ((six >> 4) & 0x02) | (six & 0x01), (six >> 1) & 0x0f
            f = (f << 4) | DES_SBOX[4j+row+1, col+1]
        end
        l, r = r, l ⊻ des_permute(f, DES_P, 32)
    end
    des_permute((r << 32) | l, DES_FP, 64)
end
"""
DES-CBC (an 8-byte key) or Triple DES EDE-CBC (a 24-byte key, or 16 for two-key) decryption, PKCS#7 padding removed
(an ArgumentError when the padding is wrong: usually a wrong password).
"""
function des_cbc_decrypt(key::AbstractVector{UInt8}, iv::AbstractVector{UInt8}, data::AbstractVector{UInt8})
    (length(data) % 8 == 0 && !isempty(data)) || throw(ArgumentError("DES-CBC data isn't a whole number of blocks"))
    length(key) in (8, 16, 24) || throw(ArgumentError("a DES key is 8 bytes, a Triple DES key 16 or 24"))
    k = length(key) == 16 ? vcat(key, key[1:8]) : key
    kss = [des_subkeys(k[i:i+7]) for i in 1:8:length(k)]
    word(b, i) = foldl((a, x) -> (a << 8) | x, UInt64.(b[i:i+7]); init = UInt64(0))
    out, prev = UInt8[], word(iv, 1)
    for i in 1:8:length(data)
        c = word(data, i)
        p = length(kss) == 1 ? des_block(kss[1], c, true) :
            des_block(kss[1], des_block(kss[2], des_block(kss[3], c, true), false), true)
        p ⊻= prev
        append!(out, UInt8[(p >> (56 - 8j)) & 0xff for j in 0:7])
        prev = c
    end
    p = Int(out[end])
    (1 <= p <= 8 && all(==(UInt8(p)), out[end-p+1:end])) || throw(ArgumentError("bad padding (a wrong password?)"))
    out[1:end-p]
end
"PKCS#5's PBKDF1 (PBES1): the digest of password and salt, rehashed `iters` times; the first 16 bytes."
function pbkdf1(pw::Vector{UInt8}, salt::AbstractVector{UInt8}, iters::Int, digest::AbstractString)
    h = digest == "md5" ? (x -> hex2bytes(md5_hex(x))) : (x -> SHA.sha1(x))
    d = h(vcat(pw, salt))
    for _ in 2:iters
        d = h(d)
    end
    d[1:16]
end
"PKCS#12's key derivation (RFC 7292 appendix B, SHA-1): `id` 1 for the key, 2 for the IV."
function pkcs12_kdf(password, salt::AbstractVector{UInt8}, iters::Int, id::Int, n::Int)
    pw = UInt8[]
    for c in transcode(UInt16, string(password))                  # (a BMPString, big-endian, with a NUL at the end)
        push!(pw, UInt8(c >> 8), UInt8(c & 0xff))
    end
    append!(pw, (0x00, 0x00))
    v, u = 64, 20
    ext(x) = isempty(x) ? UInt8[] : UInt8[x[mod1(i, length(x))] for i in 1:v*cld(length(x), v)]
    d, i = fill(UInt8(id), v), vcat(ext(salt), ext(pw))
    out = UInt8[]
    while true
        a = SHA.sha1(vcat(d, i))
        for _ in 2:iters
            a = SHA.sha1(a)
        end
        append!(out, a)
        length(out) >= n && return out[1:n]
        b = UInt8[a[mod1(k, u)] for k in 1:v]
        for j in 0:v:length(i)-1                                  # (I_j = (I_j + B + 1) mod 2^(8v))
            carry = 1
            for k in v:-1:1
                s = Int(i[j+k]) + Int(b[k]) + carry
                i[j+k] = UInt8(s & 0xff); carry = s >> 8
            end
        end
    end
end
# (PBES2's ciphers: the key length and the decryption)
const PBES2_CIPHERS = Dict("2.16.840.1.101.3.4.1.2" => (16, :aes), "2.16.840.1.101.3.4.1.22" => (24, :aes),
                           "2.16.840.1.101.3.4.1.42" => (32, :aes), "1.2.840.113549.3.7" => (24, :des), "1.3.14.3.2.7" => (8, :des))
# (the PRFs' digest names, for Juango's `pbkdf2`)
const PBES2_PRFS = Dict("1.2.840.113549.2.7" => "sha1", "1.2.840.113549.2.9" => "sha256",
                        "1.2.840.113549.2.10" => "sha384", "1.2.840.113549.2.11" => "sha512")
# (PBES1's schemes, with DES: the PBKDF1 digest; PKCS#12's, with Triple DES: the key length)
const PBES1_SCHEMES = Dict("1.2.840.113549.1.5.3" => "md5", "1.2.840.113549.1.5.10" => "sha1")
const PKCS12_PBE_SCHEMES = Dict("1.2.840.113549.1.12.1.3" => 24, "1.2.840.113549.1.12.1.4" => 16)
"""
Decrypt a PKCS#8 EncryptedPrivateKeyInfo to the PrivateKeyInfo's DER: PBES2 (PBKDF2 with AES-CBC, DES-EDE3-CBC or
DES-CBC), PBES1 (pbeWithMD5AndDES-CBC, pbeWithSHA1AndDES-CBC) or PKCS#12's pbeWithSHAAnd3-KeyTripleDES-CBC (and 2-Key).
"""
function pkcs8_decrypt(der::Vector{UInt8}, password, what)
    pw = Vector{UInt8}(codeunits(string(password)))
    _, c, _ = der_read(der, 1)
    alg, enc = der_items(der, c)
    algi = der_items(der, alg[2])
    scheme = der_oid(der[algi[1][2]])
    data = der[enc[2]]
    decrypted(f) = try
        out = f()
        der_is_sequence(out) || throw(ArgumentError("not a key (a wrong password?)"))
        out
    catch e
        e isa ArgumentError || rethrow()
        throw(ImproperlyConfigured("$what: the key couldn't be decrypted (a wrong password?)"))
    end
    if haskey(PBES1_SCHEMES, scheme) || haskey(PKCS12_PBE_SCHEMES, scheme)   # (PBEParameter: the salt, the iterations)
        ps = der_items(der, algi[2][2])
        salt, iters = der[ps[1][2]], Int(bytes_to_bigint(der[ps[2][2]]))
        if haskey(PBES1_SCHEMES, scheme)
            dk = pbkdf1(pw, salt, iters, PBES1_SCHEMES[scheme])
            return decrypted(() -> des_cbc_decrypt(dk[1:8], dk[9:16], data))
        end
        key = pkcs12_kdf(password, salt, iters, 1, PKCS12_PBE_SCHEMES[scheme])
        iv = pkcs12_kdf(password, salt, iters, 2, 8)
        return decrypted(() -> des_cbc_decrypt(key, iv, data))
    end
    scheme == "1.2.840.113549.1.5.13" ||
        throw(ImproperlyConfigured("$what: unsupported encryption $scheme (PBES2, PBES1 with DES or PKCS#12 with Triple DES)"))
    kdf, ciph = der_items(der, algi[2][2])
    kdfi = der_items(der, kdf[2])
    der_oid(der[kdfi[1][2]]) == "1.2.840.113549.1.5.12" || throw(ImproperlyConfigured("$what: only PBKDF2 is supported"))
    ps = der_items(der, kdfi[2][2])
    salt, iters = der[ps[1][2]], Int(bytes_to_bigint(der[ps[2][2]]))
    prf = "sha1"
    for (t, r) in ps[3:end]
        t == 0x30 || continue
        oid = der_oid(der[der_items(der, r)[1][2]])
        prf = get(() -> throw(ImproperlyConfigured("$what: unsupported PBKDF2 PRF $oid")), PBES2_PRFS, oid)
    end
    ci = der_items(der, ciph[2])
    coid = der_oid(der[ci[1][2]])
    klen, kind = get(() -> throw(ImproperlyConfigured("$what: unsupported cipher $coid (AES-CBC, DES-EDE3-CBC or DES-CBC)")),
                     PBES2_CIPHERS, coid)
    key = pbkdf2(pw, salt, iters; dklen = klen, digest = prf)
    decrypted(() -> (kind === :aes ? aes_cbc_decrypt : des_cbc_decrypt)(key, der[ci[2][2]], data))
end
"OpenSSL's EVP_BytesToKey with MD5 and one round (the traditional encrypted PEM's key)."
function evp_bytes_to_key(pw::Vector{UInt8}, salt::AbstractVector{UInt8}, n::Int)
    out, d = UInt8[], UInt8[]
    while length(out) < n
        d = hex2bytes(md5_hex(vcat(d, pw, salt)))
        append!(out, d)
    end
    out[1:n]
end
"""
    pem_private_key_der(pem; password = nothing, what = "the key") -> (kind, der)

A private key's DER from PEM text or bytes: `kind` is :pkcs1 (BEGIN RSA PRIVATE KEY), :sec1 (BEGIN EC PRIVATE KEY) or
:pkcs8 (BEGIN PRIVATE KEY). With a `password`, an encrypted key is decrypted: BEGIN ENCRYPTED PRIVATE KEY (PKCS#8,
PBES2 with PBKDF2 and AES-CBC, DES-EDE3-CBC or DES-CBC; PBES1 with DES; PKCS#12's Triple DES) or the traditional
Proc-Type: 4,ENCRYPTED with DEK-Info: AES-128/192/256-CBC, DES-EDE3-CBC or DES-CBC.
"""
function pem_private_key_der(pem; password = nothing, what = "the key")
    txt = pem isa AbstractVector{UInt8} ? String(copy(pem)) : string(pem)
    m = match(r"-----BEGIN ((?:RSA |EC |ENCRYPTED )?PRIVATE KEY)-----(.*?)-----END \1-----"s, txt)
    m === nothing && throw(ImproperlyConfigured("$what: not a private key in PEM"))
    label, body = m[1], m[2]
    if label == "ENCRYPTED PRIVATE KEY"
        password === nothing && throw(ImproperlyConfigured("$what: the key is encrypted: give its password"))
        return :pkcs8, pkcs8_decrypt(base64decode(replace(body, r"\s" => "")), password, what)
    end
    kind = label == "RSA PRIVATE KEY" ? :pkcs1 : label == "EC PRIVATE KEY" ? :sec1 : :pkcs8
    if occursin("Proc-Type:", body)
        dek = match(r"DEK-Info:\s*([A-Za-z0-9-]+)\s*,\s*([0-9A-Fa-f]+)", body)
        dek === nothing && throw(ImproperlyConfigured("$what: an encrypted key without DEK-Info"))
        password === nothing && throw(ImproperlyConfigured("$what: the key is encrypted: give its password"))
        klen = Dict("AES-128-CBC" => 16, "AES-192-CBC" => 24, "AES-256-CBC" => 32, "DES-EDE3-CBC" => 24, "DES-CBC" => 8)
        n = get(() -> throw(ImproperlyConfigured("$what: unsupported cipher $(dek[1]) (AES-CBC, DES-EDE3-CBC or DES-CBC)")),
                klen, uppercase(dek[1]))
        iv = hex2bytes(dek[2])
        b64 = join(l for l in split(body, '\n') if !occursin(':', l))
        key = evp_bytes_to_key(Vector{UInt8}(codeunits(string(password))), iv[1:8], n)
        der = try
            out = (startswith(uppercase(dek[1]), "DES") ? des_cbc_decrypt : aes_cbc_decrypt)(key, iv, base64decode(replace(b64, r"\s" => "")))
            der_is_sequence(out) || throw(ArgumentError("not a key (a wrong password?)"))
            out
        catch e
            e isa ArgumentError || rethrow()
            throw(ImproperlyConfigured("$what: the key couldn't be decrypted (a wrong password?)"))
        end
        return kind, der
    end
    kind, base64decode(replace(body, r"\s" => ""))
end
"""
    rsa_private_key(pem; password = nothing) -> (n, d)

An RSA private key's modulus and private exponent from PEM: PKCS#1 (BEGIN RSA PRIVATE KEY) or PKCS#8 (BEGIN PRIVATE
KEY), as text or bytes; encrypted ones (BEGIN ENCRYPTED PRIVATE KEY, or Proc-Type: 4,ENCRYPTED) with their `password`.
"""
function rsa_private_key(pem; password = nothing, what = "AWS_CLOUDFRONT_KEY")
    kind, der = pem_private_key_der(pem; password = password, what = what)
    kind === :sec1 && throw(ImproperlyConfigured("$what: not an RSA private key"))
    t, c, _ = der_read(der, 1)
    if kind === :pkcs8                        # (PKCS#8: version, the algorithm, then the PKCS#1 key in an OCTET STRING)
        i = first(c)
        _, _, i = der_read(der, i)
        _, _, i = der_read(der, i)
        _, oc, _ = der_read(der, i)
        der = der[oc]
        t, c, _ = der_read(der, 1)
    end
    ints = der_ints(der, c)
    length(ints) >= 4 || throw(ImproperlyConfigured("$what: not an RSA private key"))
    (ints[2], ints[4])
end
const RSA_SHA256_DIGESTINFO = hex2bytes("3031300d060960864801650304020105000420")
"An RSASSA-PKCS1-v1_5 SHA-256 signature (JWT's RS256; Google Cloud Storage's signed URLs)."
function rsa_sha256_sign(key::Tuple{BigInt,BigInt}, msg)
    n, d = key
    k = cld(ndigits(n; base = 2), 8)
    h = SHA.sha256(msg isa AbstractString ? Vector{UInt8}(codeunits(msg)) : Vector{UInt8}(msg))
    em = vcat(UInt8[0x00, 0x01], fill(0xff, k - 3 - length(RSA_SHA256_DIGESTINFO) - length(h)), UInt8[0x00], RSA_SHA256_DIGESTINFO, h)
    bigint_to_bytes(powermod(bytes_to_bigint(em), d, n), k)
end
const RSA_SHA1_DIGESTINFO = hex2bytes("3021300906052b0e03021a05000414")
"An RSASSA-PKCS1-v1_5 SHA-1 signature (CloudFront's)."
function rsa_sha1_sign(key::Tuple{BigInt,BigInt}, msg)
    n, d = key
    k = cld(ndigits(n; base = 2), 8)
    h = SHA.sha1(Vector{UInt8}(codeunits(msg)))
    em = vcat(UInt8[0x00, 0x01], fill(0xff, k - 3 - length(RSA_SHA1_DIGESTINFO) - length(h)), UInt8[0x00], RSA_SHA1_DIGESTINFO, h)
    bigint_to_bytes(powermod(bytes_to_bigint(em), d, n), k)
end
"""
    cloudfront_policy(resource; expires, starts = nothing, ip_address = nothing) -> String

A CloudFront custom policy (JSON, as botocore's `CloudFrontSigner.build_policy` writes it): `resource` (a URL, which
may hold `*` wildcards) until `expires`, and optionally not before `starts` (DateTimes, UTC) and only from
`ip_address` (an IPv4 address or CIDR range; a bare address gets /32).
"""
function cloudfront_policy(resource::AbstractString; expires::DateTime, starts::Union{Nothing,DateTime} = nothing, ip_address = nothing)
    epoch(t) = string(round(Int, Dates.datetime2unix(t)))
    cond = "\"DateLessThan\":{\"AWS:EpochTime\":" * epoch(expires) * "}"
    if ip_address !== nothing
        ip = string(ip_address)
        occursin('/', ip) || (ip *= "/32")
        cond *= ",\"IpAddress\":{\"AWS:SourceIp\":" * JSON.json(ip) * "}"
    end
    starts === nothing || (cond *= ",\"DateGreaterThan\":{\"AWS:EpochTime\":" * epoch(starts) * "}")
    "{\"Statement\":[{\"Resource\":" * JSON.json(string(resource)) * ",\"Condition\":{" * cond * "}}]}"
end
cloudfront_b64(b) = replace(base64encode(b), '+' => '-', '=' => '_', '/' => '~')
"""
    cloudfront_signed_url(url, key, key_id; expires, starts = nothing, ip_address = nothing, resource = nothing, policy = nothing) -> String

A CloudFront signed URL: `url` valid until `expires` (a DateTime, UTC), signed with the RSA key (n, d) of the key
pair or public key `key_id`. With just `expires` the policy is canned (`Expires=`); with `starts`, `ip_address` or a
`resource` other than the URL (a wildcard such as "https://d111.cloudfront.net/videos/*") it's a custom policy, sent
as `Policy=`, as is a `policy` given whole (JSON text, see `cloudfront_policy`).
"""
function cloudfront_signed_url(u::AbstractString, key, key_id; expires::Union{Nothing,DateTime} = nothing, starts = nothing,
                               ip_address = nothing, resource = nothing, policy = nothing)
    sep = occursin('?', u) ? "&" : "?"
    if policy === nothing && starts === nothing && ip_address === nothing && resource === nothing
        expires === nothing && throw(ArgumentError("cloudfront_signed_url needs `expires` or a `policy`"))
        exp = round(Int, Dates.datetime2unix(expires))
        canned = "{\"Statement\":[{\"Resource\":\"" * u * "\",\"Condition\":{\"DateLessThan\":{\"AWS:EpochTime\":" * string(exp) * "}}}]}"
        return u * sep * "Expires=" * string(exp) * "&Signature=" * cloudfront_b64(rsa_sha1_sign(key, canned)) * "&Key-Pair-Id=" * key_id
    end
    if policy === nothing
        expires === nothing && throw(ArgumentError("a CloudFront custom policy needs `expires`"))
        policy = cloudfront_policy(something(resource, u); expires = expires, starts = starts, ip_address = ip_address)
    end
    pol = string(policy)
    u * sep * "Policy=" * cloudfront_b64(codeunits(pol)) * "&Signature=" * cloudfront_b64(rsa_sha1_sign(key, pol)) * "&Key-Pair-Id=" * key_id
end

# --- AWS Signature Version 4 -----------------------------------------------------------------------------------------

const S3_UNRESERVED = Set(collect("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"))
"S3's URI encoding: every byte but the unreserved characters as %XX (and `/` kept in a path)."
function s3_uriencode(s::AbstractString; path::Bool = false)
    io = IOBuffer()
    for b in codeunits(s)
        c = Char(b)
        if b < 0x80 && (c in S3_UNRESERVED || (path && c == '/'))
            print(io, c)
        else
            print(io, '%', uppercase(string(b; base = 16, pad = 2)))
        end
    end
    take_string!(io)
end
s3_hex_sha256(data) = bytes2hex(SHA.sha256(data))
s3_amzdate(t::DateTime) = Dates.format(t, dateformat"yyyymmdd\THHMMSS\Z")

function s3_signing_key(secret, date, region, service)
    k = SHA.hmac_sha256(Vector{UInt8}(codeunits("AWS4" * secret)), Vector{UInt8}(codeunits(date)))
    k = SHA.hmac_sha256(k, Vector{UInt8}(codeunits(region)))
    k = SHA.hmac_sha256(k, Vector{UInt8}(codeunits(service)))
    SHA.hmac_sha256(k, Vector{UInt8}(codeunits("aws4_request")))
end
s3_canonical_query(q) = join((s3_uriencode(string(k)) * "=" * s3_uriencode(string(v)) for (k, v) in sort!([(string(k), string(v)) for (k, v) in q])), "&")

"""
    sigv4_signature(method, path, query, headers, payload_hash; secret_key, region, service = "s3", time) -> (signature, signed_headers)

The AWS Signature Version 4 of a request: `path` as sent (it's URI-encoded here), `query` pairs, `headers` (all of
them are signed; `host` must be there), `payload_hash` the hex SHA-256 of the body (or "UNSIGNED-PAYLOAD").
"""
function sigv4_signature(method, path, query, headers, payload_hash; secret_key, region, service = "s3", time::DateTime)
    hs = sort!([(lowercase(strip(string(k))), replace(strip(string(v)), r"\s+" => " ")) for (k, v) in headers])
    signed = join(first.(hs), ";")
    creq = join([uppercase(method), s3_uriencode(path; path = true), s3_canonical_query(query),
                 join((k * ":" * v * "\n" for (k, v) in hs)), signed, payload_hash], "\n")
    date = Dates.format(time, dateformat"yyyymmdd")
    scope = "$date/$region/$service/aws4_request"
    sts = join(["AWS4-HMAC-SHA256", s3_amzdate(time), scope, s3_hex_sha256(creq)], "\n")
    bytes2hex(SHA.hmac_sha256(s3_signing_key(secret_key, date, region, service), Vector{UInt8}(codeunits(sts)))), signed
end

# --- AWS Signature Version 2 (signature_version = "s3": older S3-compatible services, #590) ---------------------------

const S3_V2_SUBRESOURCES = Set(["acl", "cors", "delete", "lifecycle", "location", "logging", "notification", "partNumber", "policy",
                                "requestPayment", "restore", "tagging", "torrent", "uploadId", "uploads", "versionId", "versioning",
                                "versions", "website", "response-cache-control", "response-content-disposition", "response-content-encoding",
                                "response-content-language", "response-content-type", "response-expires"])
"""
    sigv2_signature(method, resource, query, headers; secret_key, date) -> String

The AWS Signature Version 2 (HMAC-SHA1, base64) of an S3 request: `resource` is "/bucket/key" (URI-encoded as
sent), `query` pairs (the subresources among them are signed), `headers` (Content-MD5, Content-Type and the x-amz-*
ones are signed), `date` the Date header (or, for a pre-signed URL, the Expires time as Unix seconds).
"""
function sigv2_signature(method, resource, query, headers; secret_key, date)
    hs = [(lowercase(strip(string(k))), strip(string(v))) for (k, v) in headers]
    hget(n) = (i = findfirst(h -> h[1] == n, hs); i === nothing ? "" : hs[i][2])
    amz = sort!([(k, v) for (k, v) in hs if startswith(k, "x-amz-")])
    sub = sort!([(string(k), string(v)) for (k, v) in query if string(k) in S3_V2_SUBRESOURCES])
    res = string(resource) * (isempty(sub) ? "" : "?" * join((isempty(v) ? k : k * "=" * v for (k, v) in sub), "&"))
    sts = uppercase(method) * "\n" * hget("content-md5") * "\n" * hget("content-type") * "\n" * string(date) * "\n" *
          join(k * ":" * v * "\n" for (k, v) in amz) * res
    base64encode(SHA.hmac_sha1(Vector{UInt8}(codeunits(secret_key)), Vector{UInt8}(codeunits(sts))))
end
s3_http_date(t::DateTime) = Dates.format(t, dateformat"e, dd u yyyy HH:MM:SS") * " GMT"
"The resource Signature Version 2 signs: the request's path, with /bucket before it for a virtual-hosted request (as botocore's HmacV1)."
s3_v2_resource(s::S3Storage, key) = (p = s3_uriencode(s3_target(s, key)[2]; path = true); s.addressing_style === :virtual ? "/" * s.bucket_name * p : p)

"The host, the request path for a key, and the URL base (scheme://host)."
function s3_target(s::S3Storage, key)
    if s.endpoint_url === nothing
        host = s.addressing_style === :virtual ? "$(s.bucket_name).s3.$(s.region_name).amazonaws.com" : "s3.$(s.region_name).amazonaws.com"
        base = (s.use_ssl ? "https://" : "http://") * host
    else
        u = URIs.URI(s.endpoint_url)
        hostport = u.host * (isempty(u.port) ? "" : ":" * u.port)
        host = s.addressing_style === :virtual ? s.bucket_name * "." * hostport : hostport
        base = u.scheme * "://" * host
    end
    p = s.addressing_style === :virtual ? "/" * key : "/" * s.bucket_name * (isempty(key) ? "" : "/" * key)
    host, p, base
end
# A name as a key: slashes normalised, no empty, "." or ".." parts; otherwise kept as given (django-storages'
# clean_name: a FileField has already made an upload's name valid, and keys may hold spaces).
s3_name(name) = join([p for p in split(replace(string(name), '\\' => '/'), '/') if !isempty(p) && p != "." && p != ".."], "/")
function s3_key(s::S3Storage, name)
    n, loc = s3_name(name), s3_name(s.location)
    isempty(loc) ? n : isempty(n) ? loc : loc * "/" * n
end

"Send a signed request to the bucket: a key (\"\" for the bucket itself), query pairs, a body and extra headers."
function s3_request(s::S3Storage, method, key; query = Pair{String,String}[], body = UInt8[], headers = Pair{String,String}[], time = now(Dates.UTC))
    host, p, base = s3_target(s, key)
    c = s3_credentials(s)
    if s.signature_version == "s3"
        hs = Pair{String,String}["host" => host, "date" => s3_http_date(time)]
        c.token === nothing || push!(hs, "x-amz-security-token" => c.token)
        append!(hs, headers)
        sig = sigv2_signature(method, s3_v2_resource(s, key), query, hs; secret_key = c.secret_key, date = s3_http_date(time))
        auth = "AWS $(c.access_key):$sig"
    else
        payload = s3_hex_sha256(body)
        hs = Pair{String,String}["host" => host, "x-amz-date" => s3_amzdate(time), "x-amz-content-sha256" => payload]
        c.token === nothing || push!(hs, "x-amz-security-token" => c.token)
        append!(hs, headers)
        sig, signed = sigv4_signature(method, p, query, hs, payload; secret_key = c.secret_key, region = s.region_name, time = time)
        date = Dates.format(time, dateformat"yyyymmdd")
        auth = "AWS4-HMAC-SHA256 Credential=$(c.access_key)/$date/$(s.region_name)/s3/aws4_request, SignedHeaders=$signed, Signature=$sig"
    end
    url = base * s3_uriencode(p; path = true) * (isempty(query) ? "" : "?" * s3_canonical_query(query))
    sendhs = Pair{String,String}[k => v for (k, v) in hs if k != "host"]
    push!(sendhs, "Authorization" => auth)
    px = get(s.proxies, startswith(url, "https") ? "https" : "http", nothing)
    kw = px === nothing ? (;) : (; proxy = px)
    HTTP.request(method, url, sendhs, body; status_exception = false, retry = false, redirect = false, decompress = false,
                 require_ssl_verification = s.verify, kw...)
end
s3_header(r, name) = (v = HTTP.header(r, name, ""); isempty(v) ? nothing : v)
function s3_check(r, what)
    200 <= r.status < 300 && return r
    m = match(r"<Message>(.*?)</Message>"s, String(copy(r.body)))
    code = match(r"<Code>(.*?)</Code>"s, String(copy(r.body)))
    throw(ErrorException("S3 $what failed: HTTP $(r.status)" * (code === nothing ? "" : " " * code[1]) * (m === nothing ? "" : ": " * m[1])))
end

# --- the Storage methods -------------------------------------------------------------------------------------------

allows_overwrite(s::S3Storage) = s.file_overwrite
"The upload's headers: its type (gzipped when AWS_IS_GZIPPED covers it), the ACL and the object parameters."
function s3_upload_headers(s::S3Storage, name, gz::Bool)
    ct = get(MIME_TYPES, lowercase(splitext(name)[2]), "application/octet-stream")
    hs = Pair{String,String}["content-type" => ct]
    gz && push!(hs, "content-encoding" => "gzip")
    s.default_acl === nothing || push!(hs, "x-amz-acl" => s.default_acl)
    for (k, v) in s.object_parameters
        push!(hs, lowercase(k) => v)
    end
    hs
end
s3_gzips(s::S3Storage, name) = s.gzip && first(split(get(MIME_TYPES, lowercase(splitext(name)[2]), "application/octet-stream"), ';')) in s.gzip_content_types
function s3_save_name(s::S3Storage, name, max_length)
    name = s3_name(name)
    isempty(name) && (name = "file")
    s.file_overwrite ? name : get_available_name(s, name; max_length = max_length)
end
function save_file(s::S3Storage, name::AbstractString, data::AbstractVector{UInt8}; max_length = nothing)
    name = s3_save_name(s, name, max_length)
    gz = s3_gzips(s, name)
    body = gz ? transcode(CodecZlib.GzipCompressor, Vector{UInt8}(data)) : Vector{UInt8}(data)
    if length(body) >= s.multipart_threshold
        s3_multipart_upload(s, name, IOBuffer(body), gz)
    else
        s3_check(s3_request(s, "PUT", s3_key(s, name); body = body, headers = s3_upload_headers(s, name, gz)), "upload of $(repr(name))")
    end
    name
end
save_file(s::S3Storage, name::AbstractString, data::AbstractString; kw...) = save_file(s, name, Vector{UInt8}(codeunits(data)); kw...)
"A file or a stream: read a part at a time, so a big one goes up in parts without being held in memory."
function save_file(s::S3Storage, name::AbstractString, data::Union{UploadedFile,IO}; max_length = nothing)
    name2 = s3_save_name(s, name, max_length)
    s3_gzips(s, name2) && return save_file(s, name2, stored_bytes(data); max_length = max_length)
    io = data isa UploadedFile ? (p = temporary_file_path(data); p === nothing ? IOBuffer(read(data)) : open(p)) : data
    try
        head = read(io, s.multipart_threshold)
        if length(head) < s.multipart_threshold
            s3_check(s3_request(s, "PUT", s3_key(s, name2); body = head, headers = s3_upload_headers(s, name2, false)), "upload of $(repr(name2))")
        else
            s3_multipart_upload(s, name2, io, false; first_bytes = head)
        end
    finally
        data isa UploadedFile && close(io)
    end
    name2
end

"""
Upload `io` in parts of `multipart_chunksize` (S3's CreateMultipartUpload, UploadPart, CompleteMultipartUpload; the
upload is aborted if a part fails).
"""
function s3_multipart_upload(s::S3Storage, name, io::IO, gz::Bool; first_bytes = UInt8[])
    key = s3_key(s, name)
    r = s3_check(s3_request(s, "POST", key; query = ["uploads" => ""], headers = s3_upload_headers(s, name, gz)), "upload of $(repr(name))")
    m = match(r"<UploadId>(.*?)</UploadId>"s, String(copy(r.body)))
    m === nothing && throw(ErrorException("S3 upload of $(repr(name)) failed: no UploadId"))
    uid = xml_unescape(m[1])
    etags = String[]
    pending = Vector{UInt8}(first_bytes)
    # (#590: up to max_concurrency parts go up at once, as boto3's TransferConfig; the stream is still read a part at a
    #  time, so at most max_concurrency parts are in memory)
    sem = Base.Semaphore(s.max_concurrency)
    failed = Ref{Any}(nothing)
    elock = ReentrantLock()
    try
        @sync while true
            while length(pending) < s.multipart_chunksize && !eof(io)
                append!(pending, read(io, s.multipart_chunksize - length(pending)))
            end
            isempty(pending) && !isempty(etags) && break
            failed[] === nothing || break
            n = length(etags) + 1
            part = length(pending) > s.multipart_chunksize ? pending[1:s.multipart_chunksize] : pending
            lock(() -> push!(etags, ""), elock)
            Base.acquire(sem)
            Threads.@spawn try
                pr = s3_check(s3_request(s, "PUT", key; query = ["partNumber" => string(n), "uploadId" => uid], body = part),
                              "upload of part $n of $(repr(name))")
                lock(() -> (etags[n] = something(s3_header(pr, "ETag"), "")), elock)
            catch e
                lock(() -> (failed[] === nothing && (failed[] = e)), elock)
            finally
                Base.release(sem)
            end
            pending = length(pending) > s.multipart_chunksize ? pending[s.multipart_chunksize+1:end] : UInt8[]
            isempty(pending) && eof(io) && break
        end
        failed[] === nothing || throw(failed[])
        xml = "<CompleteMultipartUpload>" * join("<Part><PartNumber>$i</PartNumber><ETag>$(escape_html(e))</ETag></Part>" for (i, e) in enumerate(etags)) *
              "</CompleteMultipartUpload>"
        cr = s3_check(s3_request(s, "POST", key; query = ["uploadId" => uid], body = Vector{UInt8}(codeunits(xml)),
                                 headers = ["content-type" => "application/xml"]), "upload of $(repr(name))")
        # (S3 may answer 200 with an error in the body)
        occursin("<Error>", String(copy(cr.body))) && s3_check(HTTP.Response(500, cr.body), "upload of $(repr(name))")
    catch
        try s3_request(s, "DELETE", key; query = ["uploadId" => uid]) catch end
        rethrow()
    end
    nothing
end
function Base.read(s::S3Storage, name)
    r = s3_request(s, "GET", s3_key(s, name))
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    b = s3_check(r, "download of $(repr(name))").body
    s3_header(r, "Content-Encoding") == "gzip" ? transcode(CodecZlib.GzipDecompressor, Vector{UInt8}(b)) : b
end
"Whether a file, or a \"directory\" (a prefix of stored names), is in the bucket."
function exists(s::S3Storage, name)
    k = s3_key(s, name)
    r = s3_request(s, "HEAD", k)
    r.status == 200 && return true
    r.status == 404 || s3_check(r, "lookup of $(repr(name))")
    l = s3_request(s, "GET", ""; query = ["list-type" => "2", "prefix" => k * "/", "max-keys" => "1"])
    s3_check(l, "listing")
    occursin("<Key>", String(copy(l.body)))
end
function s3_head(s::S3Storage, name)
    r = s3_request(s, "HEAD", s3_key(s, name))
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    s3_check(r, "lookup of $(repr(name))")
end
Base.size(s::S3Storage, name) = parse(Int, something(s3_header(s3_head(s, name), "Content-Length"), "0"))
function get_modified_time(s::S3Storage, name)
    lm = s3_header(s3_head(s, name), "Last-Modified")
    t = Dates.DateTime(replace(lm, r" GMT$" => ""), dateformat"e, d u y H:M:S")
    storage_time(Dates.datetime2unix(t))
end
get_created_time(s::S3Storage, name) = get_modified_time(s, name)       # (S3 keeps only the last write)
function delete_file(s::S3Storage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    r = s3_request(s, "DELETE", s3_key(s, name))
    r.status == 404 || s3_check(r, "delete of $(repr(name))")
    nothing
end
path(::S3Storage, name) = throw(ArgumentError("S3Storage files have no path on disk"))

"The subdirectories and files directly inside `dir`, as S3 lists them (ListObjectsV2, by `/`)."
function listdir(s::S3Storage, dir::AbstractString = "")
    d = s3_name(dir)
    prefix = s3_key(s, d)
    prefix = isempty(prefix) ? "" : prefix * "/"
    dirs, files = String[], String[]
    token = nothing
    while true
        q = ["list-type" => "2", "prefix" => prefix, "delimiter" => "/"]
        token === nothing || push!(q, "continuation-token" => token)
        body = String(copy(s3_check(s3_request(s, "GET", ""; query = q), "listing").body))
        for m in eachmatch(r"<Contents>.*?<Key>(.*?)</Key>.*?</Contents>"s, body)
            push!(files, xml_unescape(m[1])[ncodeunits(prefix)+1:end])
        end
        for m in eachmatch(r"<CommonPrefixes>\s*<Prefix>(.*?)</Prefix>"s, body)
            push!(dirs, rstrip(xml_unescape(m[1])[ncodeunits(prefix)+1:end], '/'))
        end
        t = match(r"<NextContinuationToken>(.*?)</NextContinuationToken>"s, body)
        (occursin("<IsTruncated>true</IsTruncated>", body) && t !== nothing) || break
        token = xml_unescape(t[1])
    end
    (sort!(dirs), sort!(filter!(!isempty, files)))
end

"""
    url(s::S3Storage, name; expire = s.querystring_expire, method = "GET", parameters = Dict())

The file's URL: pre-signed with querystring_auth (valid for `expire` seconds; `parameters` such as
"response-content-disposition" are signed in), else plain, on the custom domain when there is one.
"""
function url(s::S3Storage, name; expire = s.querystring_expire, method = "GET", parameters = Dict{String,String}(), time = now(Dates.UTC),
             starts = nothing, ip_address = nothing, resource = nothing)
    k = s3_key(s, name)
    if s.custom_domain !== nothing
        u = s.url_protocol * "//" * s.custom_domain * "/" * s3_uriencode(k; path = true)
        # (with a CloudFront key: a signed URL, valid for `expire` seconds)
        # (and a custom policy with `starts`, `ip_address` or a wildcard `resource`, #590)
        s.cloudfront_key !== nothing && s.querystring_auth &&
            return cloudfront_signed_url(u, s.cloudfront_key, s.cloudfront_key_id; expires = time + Dates.Second(expire), starts = starts,
                                         ip_address = ip_address, resource = resource)
        return u
    end
    host, p, base = s3_target(s, k)
    s.querystring_auth || return base * s3_uriencode(p; path = true)
    presigned_url(s, method, k; expire = expire, parameters = parameters, time = time)
end
"`presigned_url(s, method, key; expire, parameters, time)`: a URL anyone may use for `method` on the key until it expires (SigV4 query authentication)."
function presigned_url(s::S3Storage, method, key; expire = s.querystring_expire, parameters = Dict{String,String}(), time = now(Dates.UTC))
    host, p, base = s3_target(s, key)
    c = s3_credentials(s)
    if s.signature_version == "s3"                  # (Signature Version 2's query authentication)
        exp = string(round(Int, Dates.datetime2unix(time)) + Int(expire))
        q = Pair{String,String}[string(k) => string(v) for (k, v) in parameters]
        c.token === nothing || push!(q, "x-amz-security-token" => c.token)
        sig = sigv2_signature(method, s3_v2_resource(s, key), q, [k => v for (k, v) in q if startswith(lowercase(k), "x-amz-")];
                              secret_key = c.secret_key, date = exp)
        pushfirst!(q, "AWSAccessKeyId" => c.access_key, "Expires" => exp)
        push!(q, "Signature" => sig)
        return base * s3_uriencode(p; path = true) * "?" * join((s3_uriencode(k) * "=" * s3_uriencode(v) for (k, v) in q), "&")
    end
    date = Dates.format(time, dateformat"yyyymmdd")
    q = Pair{String,String}["X-Amz-Algorithm" => "AWS4-HMAC-SHA256",
                            "X-Amz-Credential" => "$(c.access_key)/$date/$(s.region_name)/s3/aws4_request",
                            "X-Amz-Date" => s3_amzdate(time), "X-Amz-Expires" => string(expire), "X-Amz-SignedHeaders" => "host"]
    c.token === nothing || push!(q, "X-Amz-Security-Token" => c.token)
    for (k, v) in parameters
        push!(q, string(k) => string(v))
    end
    sig, _ = sigv4_signature(method, p, q, ["host" => host], "UNSIGNED-PAYLOAD"; secret_key = c.secret_key, region = s.region_name, time = time)
    base * s3_uriencode(p; path = true) * "?" * s3_canonical_query(q) * "&X-Amz-Signature=" * sig
end
