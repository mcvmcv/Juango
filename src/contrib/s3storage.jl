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
                     :AWS_STORAGE_BUCKET_NAME => nothing, :AWS_S3_REGION_NAME => nothing, :AWS_S3_ENDPOINT_URL => nothing,
                     :AWS_S3_ADDRESSING_STYLE => nothing, :AWS_LOCATION => "", :AWS_DEFAULT_ACL => nothing,
                     :AWS_QUERYSTRING_AUTH => true, :AWS_QUERYSTRING_EXPIRE => 3600, :AWS_S3_FILE_OVERWRITE => true,
                     :AWS_S3_CUSTOM_DOMAIN => nothing, :AWS_S3_URL_PROTOCOL => "https:", :AWS_S3_OBJECT_PARAMETERS => Dict{String,String}()]
declare_settings!(S3_SETTINGS...)
s3_setting(k) = get(settings, k, Dict(S3_SETTINGS)[k])

"""
    S3Storage(; bucket_name, access_key, secret_key, region_name, endpoint_url, location, ...)

Files in an S3 bucket (AWS, or anything that speaks its API: MinIO, Cloudflare R2, Backblaze B2, Wasabi), as
django-storages' S3Storage. Each option defaults to its AWS_* setting (then to the AWS_ACCESS_KEY_ID,
AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN and AWS_DEFAULT_REGION environment variables):
`bucket_name` (AWS_STORAGE_BUCKET_NAME), `access_key`, `secret_key`, `security_token`, `region_name`
(AWS_S3_REGION_NAME, "us-east-1"), `endpoint_url` (AWS_S3_ENDPOINT_URL; AWS's otherwise), `addressing_style`
(`:path`, or `:virtual` for bucket.host; path with an endpoint_url, else virtual), `location` (a prefix for every
name), `default_acl` (sent as x-amz-acl), `querystring_auth` and `querystring_expire` (pre-signed URLs),
`file_overwrite` (true, as django-storages: a name already taken is overwritten; false finds a free one),
`custom_domain` and `url_protocol`, and `object_parameters` (headers for each upload: "Cache-Control" => ...).
"""
struct S3Storage <: Storage
    bucket_name::String
    access_key::String
    secret_key::String
    security_token::Union{Nothing,String}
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
end
function S3Storage(; bucket_name = s3_setting(:AWS_STORAGE_BUCKET_NAME),
                   access_key = something(s3_setting(:AWS_ACCESS_KEY_ID), get(ENV, "AWS_ACCESS_KEY_ID", nothing), Some(nothing)),
                   secret_key = something(s3_setting(:AWS_SECRET_ACCESS_KEY), get(ENV, "AWS_SECRET_ACCESS_KEY", nothing), Some(nothing)),
                   security_token = something(s3_setting(:AWS_SESSION_TOKEN), get(ENV, "AWS_SESSION_TOKEN", nothing), Some(nothing)),
                   region_name = something(s3_setting(:AWS_S3_REGION_NAME), get(ENV, "AWS_DEFAULT_REGION", nothing), "us-east-1"),
                   endpoint_url = s3_setting(:AWS_S3_ENDPOINT_URL), addressing_style = s3_setting(:AWS_S3_ADDRESSING_STYLE),
                   location = s3_setting(:AWS_LOCATION), default_acl = s3_setting(:AWS_DEFAULT_ACL),
                   querystring_auth = s3_setting(:AWS_QUERYSTRING_AUTH), querystring_expire = s3_setting(:AWS_QUERYSTRING_EXPIRE),
                   file_overwrite = s3_setting(:AWS_S3_FILE_OVERWRITE), custom_domain = s3_setting(:AWS_S3_CUSTOM_DOMAIN),
                   url_protocol = s3_setting(:AWS_S3_URL_PROTOCOL), object_parameters = s3_setting(:AWS_S3_OBJECT_PARAMETERS))
    bucket_name === nothing && throw(ImproperlyConfigured("S3Storage needs a bucket_name (AWS_STORAGE_BUCKET_NAME)"))
    (access_key === nothing || secret_key === nothing) &&
        throw(ImproperlyConfigured("S3Storage needs credentials: access_key and secret_key (AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY)"))
    style = addressing_style === nothing ? (endpoint_url === nothing ? :virtual : :path) : Symbol(addressing_style)
    style in (:path, :virtual) || throw(ImproperlyConfigured("S3Storage: addressing_style is :path or :virtual"))
    S3Storage(string(bucket_name), string(access_key), string(secret_key), security_token === nothing ? nothing : string(security_token),
              string(region_name), endpoint_url === nothing ? nothing : rstrip(string(endpoint_url), '/'), style,
              strip(string(something(location, "")), '/'), default_acl === nothing ? nothing : string(default_acl), querystring_auth === true,
              Int(querystring_expire), file_overwrite === true, custom_domain === nothing ? nothing : string(custom_domain), string(url_protocol),
              Dict{String,String}(string(k) => string(v) for (k, v) in pairs(object_parameters)))
end
Base.show(io::IO, s::S3Storage) = print(io, "S3Storage(\"", s.bucket_name, "\")")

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
        base = "https://" * host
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
    payload = s3_hex_sha256(body)
    hs = Pair{String,String}["host" => host, "x-amz-date" => s3_amzdate(time), "x-amz-content-sha256" => payload]
    s.security_token === nothing || push!(hs, "x-amz-security-token" => s.security_token)
    append!(hs, headers)
    sig, signed = sigv4_signature(method, p, query, hs, payload; secret_key = s.secret_key, region = s.region_name, time = time)
    date = Dates.format(time, dateformat"yyyymmdd")
    auth = "AWS4-HMAC-SHA256 Credential=$(s.access_key)/$date/$(s.region_name)/s3/aws4_request, SignedHeaders=$signed, Signature=$sig"
    url = base * s3_uriencode(p; path = true) * (isempty(query) ? "" : "?" * s3_canonical_query(query))
    sendhs = Pair{String,String}[k => v for (k, v) in hs if k != "host"]
    push!(sendhs, "Authorization" => auth)
    HTTP.request(method, url, sendhs, body; status_exception = false, retry = false, redirect = false)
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
function save_file(s::S3Storage, name::AbstractString, data::AbstractVector{UInt8}; max_length = nothing)
    name = s3_name(name)
    isempty(name) && (name = "file")
    s.file_overwrite || (name = get_available_name(s, name; max_length = max_length))
    hs = Pair{String,String}["content-type" => get(MIME_TYPES, lowercase(splitext(name)[2]), "application/octet-stream")]
    s.default_acl === nothing || push!(hs, "x-amz-acl" => s.default_acl)
    for (k, v) in s.object_parameters
        push!(hs, lowercase(k) => v)
    end
    s3_check(s3_request(s, "PUT", s3_key(s, name); body = Vector{UInt8}(data), headers = hs), "upload of $(repr(name))")
    name
end
save_file(s::S3Storage, name::AbstractString, data::AbstractString; kw...) = save_file(s, name, Vector{UInt8}(codeunits(data)); kw...)
save_file(s::S3Storage, name::AbstractString, data::Union{UploadedFile,IO}; kw...) = save_file(s, name, stored_bytes(data); kw...)
function Base.read(s::S3Storage, name)
    r = s3_request(s, "GET", s3_key(s, name))
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    s3_check(r, "download of $(repr(name))").body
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
        return s.url_protocol * "//" * s.custom_domain * "/" * s3_uriencode(k; path = true)
    end
    host, p, base = s3_target(s, k)
    s.querystring_auth || return base * s3_uriencode(p; path = true)
    presigned_url(s, method, k; expire = expire, parameters = parameters, time = time)
end
"`presigned_url(s, method, key; expire, parameters, time)`: a URL anyone may use for `method` on the key until it expires (SigV4 query authentication)."
function presigned_url(s::S3Storage, method, key; expire = s.querystring_expire, parameters = Dict{String,String}(), time = now(Dates.UTC))
    host, p, base = s3_target(s, key)
    date = Dates.format(time, dateformat"yyyymmdd")
    q = Pair{String,String}["X-Amz-Algorithm" => "AWS4-HMAC-SHA256",
                            "X-Amz-Credential" => "$(s.access_key)/$date/$(s.region_name)/s3/aws4_request",
                            "X-Amz-Date" => s3_amzdate(time), "X-Amz-Expires" => string(expire), "X-Amz-SignedHeaders" => "host"]
    s.security_token === nothing || push!(q, "X-Amz-Security-Token" => s.security_token)
    for (k, v) in parameters
        push!(q, string(k) => string(v))
    end
    sig, _ = sigv4_signature(method, p, q, ["host" => host], "UNSIGNED-PAYLOAD"; secret_key = s.secret_key, region = s.region_name, time = time)
    base * s3_uriencode(p; path = true) * "?" * s3_canonical_query(q) * "&X-Amz-Signature=" * sig
end
