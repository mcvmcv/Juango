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
                     :AWS_S3_MULTIPART_THRESHOLD => 8 * 1024 * 1024, :AWS_S3_MULTIPART_CHUNKSIZE => 8 * 1024 * 1024]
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
    source::Symbol                            # :static, :profile, :web_identity, :container, :instance
    const lock::ReentrantLock
end
S3Credentials(ak, sk, tok, exp, src) = S3Credentials(ak, sk, tok, exp, src, ReentrantLock())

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
certificate), `proxies` (`Dict("https" => "http://proxy:3128")`), `signature_version` ("s3v4", the only one),
`gzip` and `gzip_content_types` (AWS_IS_GZIPPED, GZIP_CONTENT_TYPES: those uploads are gzipped, with
Content-Encoding: gzip), `cloudfront_key` and `cloudfront_key_id` (AWS_CLOUDFRONT_KEY, a PEM RSA private key, and
AWS_CLOUDFRONT_KEY_ID: URLs on the custom domain are CloudFront signed URLs), and `multipart_threshold` and
`multipart_chunksize` (AWS_S3_MULTIPART_THRESHOLD / _CHUNKSIZE, 8 MiB: bigger uploads go in parts, read a part at
a time from a file or stream, so they can be larger than memory and than S3's 5 GB single PUT).

Without credentials given, they're looked up as boto3 does: the AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and
AWS_SESSION_TOKEN environment variables, the profile (`session_profile`, AWS_PROFILE or "default") of the shared
credentials file (AWS_SHARED_CREDENTIALS_FILE, ~/.aws/credentials) or config file (AWS_CONFIG_FILE, ~/.aws/config),
a web identity token (AWS_WEB_IDENTITY_TOKEN_FILE and AWS_ROLE_ARN, through STS), the ECS container endpoint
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
                   multipart_threshold = s3_setting(:AWS_S3_MULTIPART_THRESHOLD), multipart_chunksize = s3_setting(:AWS_S3_MULTIPART_CHUNKSIZE))
    bucket_name === nothing && throw(ImproperlyConfigured("S3Storage needs a bucket_name (AWS_STORAGE_BUCKET_NAME)"))
    creds = s3_find_credentials(s3_nothing(access_key), s3_nothing(secret_key), s3_nothing(security_token), s3_nothing(session_profile))
    creds === nothing && throw(ImproperlyConfigured("S3Storage needs credentials: access_key and secret_key (AWS_ACCESS_KEY_ID, " *
                                                    "AWS_SECRET_ACCESS_KEY), a profile, or a role (web identity, ECS, EC2)"))
    style = addressing_style === nothing ? (endpoint_url === nothing ? :virtual : :path) : Symbol(addressing_style)
    style in (:path, :virtual) || throw(ImproperlyConfigured("S3Storage: addressing_style is :path or :virtual"))
    signature_version in (nothing, "s3v4", "v4") ||
        throw(ImproperlyConfigured("S3Storage: signature_version $(repr(signature_version)) isn't supported (only \"s3v4\")"))
    multipart_chunksize >= 5 * 1024 * 1024 || throw(ImproperlyConfigured("S3Storage: multipart_chunksize must be at least 5 MiB (S3's smallest part)"))
    (cloudfront_key === nothing) == (cloudfront_key_id === nothing) ||
        throw(ImproperlyConfigured("S3Storage: AWS_CLOUDFRONT_KEY and AWS_CLOUDFRONT_KEY_ID go together"))
    S3Storage(string(bucket_name), creds, string(region_name), endpoint_url === nothing ? nothing : rstrip(string(endpoint_url), '/'), style,
              strip(string(something(location, "")), '/'), default_acl === nothing ? nothing : string(default_acl), querystring_auth === true,
              Int(querystring_expire), file_overwrite === true, custom_domain === nothing ? nothing : string(custom_domain), string(url_protocol),
              Dict{String,String}(string(k) => string(v) for (k, v) in pairs(object_parameters)), use_ssl !== false, verify !== false,
              Dict{String,String}(string(k) => string(v) for (k, v) in pairs(something(proxies, Dict()))), gzip === true,
              String[string(t) for t in gzip_content_types], cloudfront_key === nothing ? nothing : rsa_private_key(cloudfront_key),
              cloudfront_key_id === nothing ? nothing : string(cloudfront_key_id), Int(multipart_threshold), Int(multipart_chunksize))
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
    cf = get(ENV, "AWS_SHARED_CREDENTIALS_FILE", joinpath(home, ".aws", "credentials"))
    d = s3_ini_section(cf, profile)
    if d === nothing || !haskey(d, "aws_access_key_id")
        d = s3_ini_section(get(ENV, "AWS_CONFIG_FILE", joinpath(home, ".aws", "config")), profile == "default" ? "default" : "profile " * profile)
    end
    (d === nothing || !haskey(d, "aws_access_key_id") || !haskey(d, "aws_secret_access_key")) && return nothing
    S3Credentials(d["aws_access_key_id"], d["aws_secret_access_key"], get(d, "aws_session_token", nothing), nothing, :profile)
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
function s3_fetch_role_credentials!(c::S3Credentials)
    t = 5
    if c.source === :web_identity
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
"An RSA private key's (n, d) from PEM: PKCS#1 (BEGIN RSA PRIVATE KEY) or PKCS#8 (BEGIN PRIVATE KEY), as text or bytes."
function rsa_private_key(pem)
    txt = pem isa AbstractVector{UInt8} ? String(copy(pem)) : string(pem)
    m = match(r"-----BEGIN (RSA )?PRIVATE KEY-----(.*?)-----END (RSA )?PRIVATE KEY-----"s, txt)
    m === nothing && throw(ImproperlyConfigured("AWS_CLOUDFRONT_KEY: not an unencrypted RSA private key in PEM"))
    der = base64decode(replace(m[2], r"\s" => ""))
    t, c, _ = der_read(der, 1)
    if m[1] === nothing                       # (PKCS#8: version, the algorithm, then the PKCS#1 key in an OCTET STRING)
        i = first(c)
        _, _, i = der_read(der, i)
        _, _, i = der_read(der, i)
        _, oc, _ = der_read(der, i)
        der = der[oc]
        t, c, _ = der_read(der, 1)
    end
    ints = der_ints(der, c)
    length(ints) >= 4 || throw(ImproperlyConfigured("AWS_CLOUDFRONT_KEY: not an RSA private key"))
    (ints[2], ints[4])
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
    cloudfront_signed_url(url, key, key_id; expires) -> String

A CloudFront signed URL with a canned policy: `url` valid until `expires` (a DateTime, UTC), signed with the RSA
key (n, d) of the key pair or public key `key_id`.
"""
function cloudfront_signed_url(u::AbstractString, key, key_id; expires::DateTime)
    exp = round(Int, Dates.datetime2unix(expires))
    policy = "{\"Statement\":[{\"Resource\":\"" * u * "\",\"Condition\":{\"DateLessThan\":{\"AWS:EpochTime\":" * string(exp) * "}}}]}"
    sig = replace(base64encode(rsa_sha1_sign(key, policy)), '+' => '-', '=' => '_', '/' => '~')
    u * (occursin('?', u) ? "&" : "?") * "Expires=" * string(exp) * "&Signature=" * sig * "&Key-Pair-Id=" * key_id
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
    payload = s3_hex_sha256(body)
    hs = Pair{String,String}["host" => host, "x-amz-date" => s3_amzdate(time), "x-amz-content-sha256" => payload]
    c.token === nothing || push!(hs, "x-amz-security-token" => c.token)
    append!(hs, headers)
    sig, signed = sigv4_signature(method, p, query, hs, payload; secret_key = c.secret_key, region = s.region_name, time = time)
    date = Dates.format(time, dateformat"yyyymmdd")
    auth = "AWS4-HMAC-SHA256 Credential=$(c.access_key)/$date/$(s.region_name)/s3/aws4_request, SignedHeaders=$signed, Signature=$sig"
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
    try
        while true
            while length(pending) < s.multipart_chunksize && !eof(io)
                append!(pending, read(io, s.multipart_chunksize - length(pending)))
            end
            isempty(pending) && !isempty(etags) && break
            n = length(etags) + 1
            part = length(pending) > s.multipart_chunksize ? pending[1:s.multipart_chunksize] : pending
            pr = s3_check(s3_request(s, "PUT", key; query = ["partNumber" => string(n), "uploadId" => uid], body = part),
                          "upload of part $n of $(repr(name))")
            push!(etags, something(s3_header(pr, "ETag"), ""))
            pending = length(pending) > s.multipart_chunksize ? pending[s.multipart_chunksize+1:end] : UInt8[]
            isempty(pending) && eof(io) && break
        end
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
function url(s::S3Storage, name; expire = s.querystring_expire, method = "GET", parameters = Dict{String,String}(), time = now(Dates.UTC))
    k = s3_key(s, name)
    if s.custom_domain !== nothing
        u = s.url_protocol * "//" * s.custom_domain * "/" * s3_uriencode(k; path = true)
        # (with a CloudFront key: a signed URL, valid for `expire` seconds)
        s.cloudfront_key !== nothing && s.querystring_auth && return cloudfront_signed_url(u, s.cloudfront_key, s.cloudfront_key_id; expires = time + Dates.Second(expire))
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
