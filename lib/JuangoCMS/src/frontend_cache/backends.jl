# The frontend cache's backends (Wagtail's wagtail.contrib.frontend_cache.backends): what purges URLs from a cache in
# front of the site. Each is made from its settings (a Dict with string keys, "BACKEND" taken out) and answers
# `purge(backend, url)` and `purge_batch(backend, urls)`; `invalidates_hostname(backend, host)` says whether its
# "HOSTNAMES" (every host by default) include a URL's host.
#
# Their requests go through `FRONTEND_CACHE_HTTP[]`, a function `(method, url, headers, body) -> (status, body)`
# (Juango's HTTP client by default): the tests swap it, as Wagtail's mock urlopen and requests.post.

"A frontend cache backend (Wagtail's BaseBackend): a type with a `hostnames` field, made from its settings Dict."
abstract type FrontendCacheBackend end

"Purge one URL (Wagtail's `purge`)."
function purge end
"Purge several URLs (Wagtail's `purge_batch`): one `purge` each unless the backend does better."
purge_batch(b::FrontendCacheBackend, urls) = (foreach(u -> purge(b, u), urls); nothing)

"Whether the backend purges URLs of this host (Wagtail's `invalidates_hostname`: Django's validate_host on its HOSTNAMES)."
invalidates_hostname(b::FrontendCacheBackend, hostname::AbstractString) =
    any(p -> p == "*" || Juango.is_same_domain(lowercase(hostname), p), b.hostnames)

"The logger the frontend cache logs to (Wagtail's)."
const FRONTEND_CACHE_LOGGER = "wagtail.frontendcache"

const FRONTEND_CACHE_USER_AGENT = "JuangoCMS-frontendcache/0.1"

"`(method, url, headers, body) -> (status, body)`: Juango's HTTP client, with no retries, redirects or status exceptions."
function default_frontend_cache_http(method, url, headers, body)
    r = Juango.HTTP.request(method, url, headers, body; status_exception = false, retry = false, redirect = false)
    (Int(r.status), String(copy(r.body)))
end
"The HTTP client the backends send their requests with: `(method, url, headers, body) -> (status, body)`."
const FRONTEND_CACHE_HTTP = Ref{Any}(default_frontend_cache_http)

"The settings Dict with string keys, a copy (the backends take their keys out of it, as Wagtail's `params.pop`)."
backend_params(params) = Dict{String,Any}(string(k) => v for (k, v) in pairs(params))
backend_hostnames(p::Dict{String,Any}) = String[string(h) for h in get(p, "HOSTNAMES", ["*"])]
function required_param!(p::Dict{String,Any}, key, msg)
    haskey(p, key) || throw(ImproperlyConfigured(msg))
    pop!(p, key)
end

"The host and port of a URL's netloc, without its user info: (\"example.com\", 8000) or (\"example.com\", nothing)."
function url_host_port(netloc::AbstractString)
    n = String(netloc)
    (i = findlast('@', n)) === nothing || (n = n[nextind(n, i):end])
    m = match(r"^\[([^\]]*)\](?::(\d+))?$", n)
    m === nothing || return (lowercase(m[1]), m[2] === nothing ? nothing : parse(Int, m[2]))
    m = match(r"^(.*?)(?::(\d*))?$", n)
    port = m[2] === nothing || isempty(m[2]) ? nothing : parse(Int, m[2])
    (lowercase(m[1]), port)
end
"A URL's path with its parameters, query and fragment, as Python's urlsplit keeps them: (path, query, fragment)."
function url_path_query_fragment(url::AbstractString)
    _, _, path, params, query, frag = split_url(url)
    (isempty(params) ? path : path * ";" * params, query, frag)
end
url_unsplit(scheme, netloc, path, query, fragment) =
    (isempty(scheme) ? "" : scheme * ":") * (isempty(netloc) ? "" : "//" * netloc) * path *
    (isempty(query) ? "" : "?" * query) * (isempty(fragment) ? "" : "#" * fragment)

# --- HTTPBackend: a PURGE request to a cache server (Varnish, Squid) -------------------------------------------------

"""
    HTTPBackend(params)

Sends a `PURGE` request for each URL to the cache at `"LOCATION"` (Wagtail's HTTPBackend, for Varnish): the URL's path
on the cache's host, with the URL's host in the Host header. A failure is logged, not raised.
"""
struct HTTPBackend <: FrontendCacheBackend
    hostnames::Vector{String}
    cache_scheme::String
    cache_netloc::String
end
function HTTPBackend(params::AbstractDict)
    p = backend_params(params)
    loc = string(required_param!(p, "LOCATION", "The setting 'WAGTAILFRONTENDCACHE' requires 'LOCATION' to be specified."))
    scheme, netloc = split_url(loc)
    HTTPBackend(backend_hostnames(p), scheme, netloc)
end
function purge(b::HTTPBackend, url::AbstractString)
    netloc = split_url(url)[2]
    host, port = url_host_port(netloc)
    port === nothing || (host *= ":" * string(port))
    path, query, frag = url_path_query_fragment(url)
    purge_url = url_unsplit(b.cache_scheme, b.cache_netloc, path, query, frag)
    try
        status, _ = FRONTEND_CACHE_HTTP[]("PURGE", purge_url, ["Host" => host, "User-Agent" => FRONTEND_CACHE_USER_AGENT], UInt8[])
        if status >= 400
            Juango.log!(FRONTEND_CACHE_LOGGER, :error,
                        "Couldn't purge '$url' from HTTP cache. HTTPError: $status $(Juango.reason_phrase(status))")
        end
    catch e
        e isa InterruptException && rethrow()
        Juango.log!(FRONTEND_CACHE_LOGGER, :error, "Couldn't purge '$url' from HTTP cache. URLError: $(error_reason(e))")
    end
    nothing
end
error_reason(e) = e isa ErrorException ? e.msg : sprint(showerror, e)

# --- CloudflareBackend: Cloudflare's purge_cache API -------------------------------------------------------------------

"""
    CloudflareBackend(params)

Purges URLs through Cloudflare's API (Wagtail's CloudflareBackend): `"ZONEID"`, and `"BEARER_TOKEN"`, or `"EMAIL"`
with `"API_KEY"` (or `"TOKEN"`); `"PURGE_BATCH_SIZE"` URLs a request (30).
"""
struct CloudflareBackend <: FrontendCacheBackend
    hostnames::Vector{String}
    cloudflare_email::Union{Nothing,String}
    cloudflare_api_key::Union{Nothing,String}
    cloudflare_token::Union{Nothing,String}
    cloudflare_zoneid::String
    purge_batch_size::Int
    cloudflare_purge_endpoint_url::String
end
const CLOUDFLARE_CHUNK_SIZE = 30
nothing_or_string(x) = x === nothing || x == "" ? nothing : string(x)
function CloudflareBackend(params::AbstractDict)
    p = backend_params(params)
    email = nothing_or_string(pop!(p, "EMAIL", nothing))
    api_key = nothing_or_string(pop!(p, "TOKEN", nothing))
    api_key === nothing && (api_key = nothing_or_string(pop!(p, "API_KEY", nothing)))
    token = nothing_or_string(pop!(p, "BEARER_TOKEN", nothing))
    zoneid = string(required_param!(p, "ZONEID", "The setting 'WAGTAILFRONTENDCACHE' requires 'ZONEID' to be specified."))
    batch_size = pop!(p, "PURGE_BATCH_SIZE", CLOUDFLARE_CHUNK_SIZE)
    if (email === nothing && api_key !== nothing) || (email !== nothing && api_key === nothing) ||
       (email === nothing && api_key === nothing && token === nothing)
        throw(ImproperlyConfigured("The setting 'WAGTAILFRONTENDCACHE' requires both 'EMAIL' and 'API_KEY', or 'BEARER_TOKEN' to be specified."))
    end
    (batch_size isa Integer && !(batch_size isa Bool) && batch_size >= 1) ||
        throw(ImproperlyConfigured("The setting 'WAGTAILFRONTENDCACHE' option 'PURGE_BATCH_SIZE' must be a positive integer."))
    CloudflareBackend(backend_hostnames(p), email, api_key, token, zoneid, Int(batch_size),
                      "https://api.cloudflare.com/client/v4/zones/$zoneid/purge_cache")
end
function cloudflare_purge_urls(b::CloudflareBackend, urls)
    headers = Pair{String,String}["Content-Type" => "application/json"]
    if b.cloudflare_token !== nothing
        push!(headers, "Authorization" => "Bearer " * b.cloudflare_token)
    else
        push!(headers, "X-Auth-Email" => b.cloudflare_email, "X-Auth-Key" => b.cloudflare_api_key)
    end
    status, body = try
        FRONTEND_CACHE_HTTP[]("POST", b.cloudflare_purge_endpoint_url, headers, Juango.JSON.json(Dict("files" => collect(String, urls))))
    catch e
        e isa InterruptException && rethrow()
        for url in urls
            Juango.log!(FRONTEND_CACHE_LOGGER, :error, "Couldn't purge '$url' from Cloudflare. $(error_reason(e))")
        end
        return nothing
    end
    response = try
        Juango.JSON.parse(body)
    catch
        nothing
    end
    if !(response isa AbstractDict)
        for url in urls
            Juango.log!(FRONTEND_CACHE_LOGGER, :error, status != 200 ? "Couldn't purge '$url' from Cloudflare. HTTPError: $status" :
                                                                       "Couldn't purge '$url' from Cloudflare. Unexpected JSON parse error.")
        end
        return nothing
    end
    if get(response, "success", true) === false
        msgs = join((string(get(err, "message", "")) for err in get(response, "errors", [])), ", ")
        for url in urls
            Juango.log!(FRONTEND_CACHE_LOGGER, :error, "Couldn't purge '$url' from Cloudflare. Cloudflare errors '$msgs'")
        end
    end
    nothing
end
"In chunks of `PURGE_BATCH_SIZE`, the most Cloudflare's purge_cache takes."
function purge_batch(b::CloudflareBackend, urls)
    us = collect(String, urls)
    for i in 1:b.purge_batch_size:length(us)
        cloudflare_purge_urls(b, us[i:min(end, i + b.purge_batch_size - 1)])
    end
    nothing
end
purge(b::CloudflareBackend, url::AbstractString) = cloudflare_purge_urls(b, [String(url)])

# --- CloudfrontBackend: an invalidation of Amazon CloudFront's (signed with AWS Signature Version 4, no SDK) ----------

"The credentials a CloudfrontBackend signs its requests with: from its settings (\"explicit\") or the environment (\"env\")."
struct AWSCredentials
    method::String
    access_key::Union{Nothing,String}
    secret_key::Union{Nothing,String}
    token::Union{Nothing,String}
end

"""
    CloudfrontBackend(params)

Purges URLs by making an invalidation of their paths (with their query strings) in the CloudFront distribution
`"DISTRIBUTION_ID"` (Wagtail's CloudfrontBackend), signed with `"AWS_ACCESS_KEY_ID"`, `"AWS_SECRET_ACCESS_KEY"` and
`"AWS_SESSION_TOKEN"`, else the `AWS_ACCESS_KEY_ID`, ... environment variables. Wagtail's goes through boto3; this one
sends CloudFront's REST request itself.
"""
struct CloudfrontBackend <: FrontendCacheBackend
    hostnames::Vector{String}
    cloudfront_distribution_id::String
    credentials::AWSCredentials
end
function CloudfrontBackend(params::AbstractDict)
    p = backend_params(params)
    key, secret, token = (nothing_or_string(get(p, k, nothing)) for k in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN"))
    creds = key !== nothing && secret !== nothing ? AWSCredentials("explicit", key, secret, token) :
            AWSCredentials("env", get(ENV, "AWS_ACCESS_KEY_ID", nothing), get(ENV, "AWS_SECRET_ACCESS_KEY", nothing), get(ENV, "AWS_SESSION_TOKEN", nothing))
    id = required_param!(p, "DISTRIBUTION_ID", "The setting 'WAGTAILFRONTENDCACHE' requires the object 'DISTRIBUTION_ID'.")
    CloudfrontBackend(backend_hostnames(p), string(id), creds)
end
function purge_batch(b::CloudfrontBackend, urls)
    paths = String[]
    for url in urls
        _, _, path, params, query, _ = split_url(url)
        isempty(params) || (path *= ";" * params)
        isempty(path) && (path = "/")
        isempty(query) || (path *= "?" * query)
        path in paths || push!(paths, path)
    end
    isempty(paths) || cloudfront_create_invalidation(b, b.cloudfront_distribution_id, paths)
    nothing
end
purge(b::CloudfrontBackend, url::AbstractString) = purge_batch(b, [url])

cloudfront_xml_escape(s) = replace(string(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")
"The XML body of CloudFront's CreateInvalidation."
cloudfront_invalidation_xml(paths, caller_reference) =
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><InvalidationBatch xmlns=\"http://cloudfront.amazonaws.com/doc/2020-05-31/\">" *
    "<Paths><Quantity>$(length(paths))</Quantity><Items>" * join("<Path>" * cloudfront_xml_escape(p) * "</Path>" for p in paths) *
    "</Items></Paths><CallerReference>$(cloudfront_xml_escape(caller_reference))</CallerReference></InvalidationBatch>"

"Make an invalidation of these paths (Wagtail's `_create_invalidation`); an error is logged for each path."
function cloudfront_create_invalidation(b::CloudfrontBackend, distribution_id::AbstractString, paths; time = now(Dates.UTC))
    host = "cloudfront.amazonaws.com"
    path = "/2020-05-31/distribution/$distribution_id/invalidation"
    body = cloudfront_invalidation_xml(paths, string(uuid4()))
    payload = Juango.s3_hex_sha256(Vector{UInt8}(codeunits(body)))
    c = b.credentials
    hs = Pair{String,String}["host" => host, "x-amz-date" => Juango.s3_amzdate(time), "x-amz-content-sha256" => payload,
                             "content-type" => "text/xml"]
    c.token === nothing || push!(hs, "x-amz-security-token" => c.token)
    sig, signed = Juango.sigv4_signature("POST", path, Pair{String,String}[], hs, payload; secret_key = something(c.secret_key, ""),
                                         region = "us-east-1", service = "cloudfront", time = time)
    date = Dates.format(time, dateformat"yyyymmdd")
    auth = "AWS4-HMAC-SHA256 Credential=$(something(c.access_key, ""))/$date/us-east-1/cloudfront/aws4_request, SignedHeaders=$signed, Signature=$sig"
    sendhs = Pair{String,String}[k => v for (k, v) in hs if k != "host"]
    push!(sendhs, "Authorization" => auth)
    status, resp = try
        FRONTEND_CACHE_HTTP[]("POST", "https://" * host * path, sendhs, body)
    catch e
        e isa InterruptException && rethrow()
        (0, "<Code>RequestError</Code><Message>$(error_reason(e))</Message>")
    end
    if !(200 <= status < 300)
        code = match(r"<Code>(.*?)</Code>"s, resp)
        msg = match(r"<Message>(.*?)</Message>"s, resp)
        for p in paths
            Juango.log!(FRONTEND_CACHE_LOGGER, :error,
                        "Couldn't purge path '$p' from CloudFront (DistributionId=$distribution_id). ClientError: " *
                        "$(code === nothing ? status : code[1]) $(msg === nothing ? "" : msg[1])")
        end
    end
    nothing
end

# --- Azure CDN and Front Door: their management API's purge (no SDK) -------------------------------------------------

"""
What an Azure backend sends its purge requests with (Wagtail's CdnManagementClient and FrontDoorManagementClient):
`credential` (a bearer token, or a function that returns one), `subscription_id` and the API's `base_url`.
"""
struct AzureManagementClient
    kind::Symbol                    # :cdn or :frontdoor
    credential::Any
    subscription_id::String
    base_url::String
end

"""
An Azure backend (Wagtail's AzureBaseBackend): `"RESOURCE_GROUP_NAME"`, `"CREDENTIALS"` (an access token, or a function
returning one; else the `AZURE_ACCESS_TOKEN` environment variable), `"SUBSCRIPTION_ID"` (else `AZURE_SUBSCRIPTION_ID`),
`"CUSTOM_HEADERS"`. Wagtail's go through Azure's SDK, which also finds the default credentials and subscription; these
send the management API's REST request themselves.
"""
abstract type AzureBaseBackend <: FrontendCacheBackend end

"""
    AzureCdnBackend(params)

Purges paths from an Azure CDN endpoint (Wagtail's AzureCdnBackend): `"CDN_PROFILE_NAME"`, `"CDN_ENDPOINT_NAME"`, and
`"CDN_SERVICE_URL"` for another management API.
"""
struct AzureCdnBackend <: AzureBaseBackend
    hostnames::Vector{String}
    credentials::Any
    subscription_id::Union{Nothing,String}
    resource_group_name::String
    custom_headers::Any
    cdn_profile_name::String
    cdn_endpoint_name::String
    cdn_service_url::Union{Nothing,String}
end
"""
    AzureFrontDoorBackend(params)

Purges paths from an Azure Front Door (Wagtail's AzureFrontDoorBackend): `"FRONT_DOOR_NAME"`, and
`"FRONT_DOOR_SERVICE_URL"` for another management API.
"""
struct AzureFrontDoorBackend <: AzureBaseBackend
    hostnames::Vector{String}
    credentials::Any
    subscription_id::Union{Nothing,String}
    resource_group_name::String
    custom_headers::Any
    front_door_name::String
    front_door_service_url::Union{Nothing,String}
end
function azure_base_params(p)
    creds = pop!(p, "CREDENTIALS", nothing)
    sub = nothing_or_string(pop!(p, "SUBSCRIPTION_ID", nothing))
    rg = string(required_param!(p, "RESOURCE_GROUP_NAME", "The setting 'WAGTAILFRONTENDCACHE' requires 'RESOURCE_GROUP_NAME' to be specified."))
    (creds, sub, rg, pop!(p, "CUSTOM_HEADERS", nothing))
end
function AzureCdnBackend(params::AbstractDict)
    p = backend_params(params)
    creds, sub, rg, headers = azure_base_params(p)
    (haskey(p, "CDN_PROFILE_NAME") && haskey(p, "CDN_ENDPOINT_NAME")) ||
        throw(ImproperlyConfigured("The setting 'WAGTAILFRONTENDCACHE' requires 'CDN_PROFILE_NAME' and 'CDN_ENDPOINT_NAME' to be specified."))
    AzureCdnBackend(backend_hostnames(p), creds, sub, rg, headers, string(pop!(p, "CDN_PROFILE_NAME")), string(pop!(p, "CDN_ENDPOINT_NAME")),
                    nothing_or_string(pop!(p, "CDN_SERVICE_URL", nothing)))
end
function AzureFrontDoorBackend(params::AbstractDict)
    p = backend_params(params)
    creds, sub, rg, headers = azure_base_params(p)
    name = required_param!(p, "FRONT_DOOR_NAME", "The setting 'WAGTAILFRONTENDCACHE' requires 'FRONT_DOOR_NAME' to be specified.")
    AzureFrontDoorBackend(backend_hostnames(p), creds, sub, rg, headers, string(name), nothing_or_string(pop!(p, "FRONT_DOOR_SERVICE_URL", nothing)))
end

"The credentials the backend was given, else the environment's `AZURE_ACCESS_TOKEN` (Wagtail's `_get_credentials`)."
azure_credentials(b::AzureBaseBackend) = b.credentials === nothing ? get(ENV, "AZURE_ACCESS_TOKEN", nothing) : b.credentials
"The subscription the backend was given, else the environment's `AZURE_SUBSCRIPTION_ID` (Wagtail's `_get_subscription_id`)."
azure_subscription_id(b::AzureBaseBackend) = b.subscription_id === nothing ? get(ENV, "AZURE_SUBSCRIPTION_ID", "") : b.subscription_id
"The client the backend purges with (Wagtail's `_get_client`)."
azure_client(b::AzureCdnBackend) = AzureManagementClient(:cdn, azure_credentials(b), azure_subscription_id(b), something(b.cdn_service_url, "https://management.azure.com"))
azure_client(b::AzureFrontDoorBackend) = AzureManagementClient(:frontdoor, azure_credentials(b), azure_subscription_id(b), something(b.front_door_service_url, "https://management.azure.com"))

"A URL's path with its query and fragment, without its scheme and host (Wagtail's `_get_path`)."
function azure_path(url::AbstractString)
    path, query, frag = url_path_query_fragment(url)
    url_unsplit("", "", path, query, frag)
end
purge_batch(b::AzureBaseBackend, urls) = azure_purge_content(b, String[azure_path(u) for u in urls])
purge(b::AzureBaseBackend, url::AbstractString) = purge_batch(b, [url])

function azure_purge_content(b::AzureBaseBackend, paths)
    client = azure_client(b)
    status, body = try
        azure_make_purge_call(b, client, paths)
    catch e
        e isa InterruptException && rethrow()
        (0, error_reason(e))
    end
    if !(200 <= status < 300)
        for p in paths
            Juango.log!(FRONTEND_CACHE_LOGGER, :error, "Couldn't purge '$p' from $(nameof(typeof(b))) cache. HttpResponseError: $status $body")
        end
    end
    nothing
end

azure_resource_path(b::AzureCdnBackend, sub) =
    "/subscriptions/$sub/resourceGroups/$(b.resource_group_name)/providers/Microsoft.Cdn/profiles/$(b.cdn_profile_name)/endpoints/$(b.cdn_endpoint_name)/purge?api-version=2024-02-01"
azure_resource_path(b::AzureFrontDoorBackend, sub) =
    "/subscriptions/$sub/resourceGroups/$(b.resource_group_name)/providers/Microsoft.Network/frontDoors/$(b.front_door_name)/purge?api-version=2019-05-01"

"The purge request (Wagtail's `_make_purge_call`): a POST of the paths to the endpoint's `purge`, with a bearer token."
function azure_make_purge_call(b::AzureBaseBackend, client::AzureManagementClient, paths)
    token = client.credential isa Function ? client.credential() : client.credential
    headers = Pair{String,String}["Content-Type" => "application/json"]
    token === nothing || push!(headers, "Authorization" => "Bearer " * string(token))
    if b.custom_headers !== nothing
        for (k, v) in pairs(b.custom_headers)
            push!(headers, string(k) => string(v))
        end
    end
    FRONTEND_CACHE_HTTP[]("POST", rstrip(client.base_url, '/') * azure_resource_path(b, client.subscription_id), headers,
                          Juango.JSON.json(Dict("contentPaths" => collect(String, paths))))
end
