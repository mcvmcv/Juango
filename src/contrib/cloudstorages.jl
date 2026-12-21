# --- Azure Blob Storage and Google Cloud Storage (django-storages' AzureStorage and GoogleCloudStorage, #590) ----------
#
#     configure!(STORAGES = Dict("default" => Dict(:BACKEND => :azure)),
#                AZURE_ACCOUNT_NAME = "myaccount", AZURE_ACCOUNT_KEY = ENV["AZURE_ACCOUNT_KEY"], AZURE_CONTAINER = "media")
#     configure!(STORAGES = Dict("default" => Dict(:BACKEND => :gcloud)),
#                GS_BUCKET_NAME = "media", GS_CREDENTIALS = "/etc/keys/service-account.json")
#
# Both talk to the services' REST APIs over HTTP.jl: Azure's requests are signed with the account key (Shared Key) or
# carry a SAS token or an OAuth token, and its URLs are SAS URLs; Google's carry an OAuth token got with a service
# account's RS256-signed JWT (or a user's refresh token, or the metadata server's), and its URLs are V4 signed URLs.

# --- Azure Blob Storage -------------------------------------------------------------------------------------------------

const AZURE_SETTINGS = [:AZURE_ACCOUNT_NAME => nothing, :AZURE_ACCOUNT_KEY => nothing, :AZURE_CONTAINER => nothing, :AZURE_SSL => true,
                        :AZURE_UPLOAD_MAX_CONN => 2, :AZURE_CONNECTION_TIMEOUT_SECS => 20, :AZURE_BLOB_MAX_MEMORY_SIZE => 2 * 1024 * 1024,
                        :AZURE_URL_EXPIRATION_SECS => nothing, :AZURE_OVERWRITE_FILES => false, :AZURE_LOCATION => "",
                        :AZURE_CACHE_CONTROL => nothing, :AZURE_SAS_TOKEN => nothing, :AZURE_ENDPOINT_SUFFIX => "core.windows.net",
                        :AZURE_CUSTOM_DOMAIN => nothing, :AZURE_CONNECTION_STRING => nothing, :AZURE_TOKEN_CREDENTIAL => nothing,
                        :AZURE_API_VERSION => nothing, :AZURE_OBJECT_PARAMETERS => Dict{String,String}(), :AZURE_CLIENT_OPTIONS => Dict{String,Any}()]
declare_settings!(AZURE_SETTINGS...)
azure_setting(k) = get(settings, k, Dict(AZURE_SETTINGS)[k])
const AZURE_VERSION = "2021-08-06"

"""
    AzureStorage(; account_name, account_key, azure_container, ...)

Files in an Azure Blob Storage container, as django-storages' AzureStorage. Each option defaults to its AZURE_*
setting: `account_name`, `account_key` (requests are signed with it: Shared Key), `azure_container`, `azure_ssl`,
`location` (a prefix for every name), `overwrite_files` (false: a taken name gets a free one), `expiration_secs`
(AZURE_URL_EXPIRATION_SECS: `url` gives SAS URLs valid that long; `nothing`, plain URLs), `custom_domain` (URLs on
it, a CDN), `sas_token` (instead of a key: sent with every request and in the URLs), `token_credential` (instead of a
key: a function returning an OAuth access token for https://storage.azure.com/), `connection_string`
(AccountName=...;AccountKey=...;BlobEndpoint=...: Azurite's or another endpoint too), `endpoint_suffix`,
`cache_control`, `object_parameters` (content_type, cache_control, content_disposition, content_encoding,
content_language for every upload), `upload_max_conn` (blocks uploaded at once), `timeout` (seconds) and
`api_version`. Blobs over `max_single_put_size` (64 MiB) go up in blocks of `max_block_size` (4 MiB).
With a `token_credential`, `url` gives user delegation SAS URLs, signed with a user delegation key the storage gets
(Get User Delegation Key, valid for 7 days) and keeps until a URL would outlive it, as django-storages.
"""
struct AzureStorage <: Storage
    account_name::String
    account_key::Union{Nothing,Vector{UInt8}}
    container::String
    endpoint::String                           # (scheme://host[/path], without the container)
    location::String
    overwrite_files::Bool
    expiration_secs::Union{Nothing,Int}
    custom_domain::Union{Nothing,String}
    sas_token::Union{Nothing,String}
    token_credential::Any                      # (nothing, or a function returning an access token)
    cache_control::Union{Nothing,String}
    object_parameters::Dict{String,String}
    upload_max_conn::Int
    timeout::Int
    api_version::String
    max_single_put_size::Int
    max_block_size::Int
    delegation_key::Base.RefValue{Any}         # (#594: with token_credential, the user delegation key and when it expires)
end
Base.show(io::IO, s::AzureStorage) = print(io, "AzureStorage(\"", s.account_name, "/", s.container, "\")")
"A connection string's parts (AccountName=...;AccountKey=...;...)."
azure_parse_connection_string(cs) = Dict{String,String}(String(strip(k)) => String(v) for (k, v) in
                                                         (split(p, '='; limit = 2) for p in split(string(cs), ';') if occursin('=', p)))
function AzureStorage(; account_name = azure_setting(:AZURE_ACCOUNT_NAME), account_key = azure_setting(:AZURE_ACCOUNT_KEY),
                      azure_container = azure_setting(:AZURE_CONTAINER), azure_ssl = azure_setting(:AZURE_SSL),
                      upload_max_conn = azure_setting(:AZURE_UPLOAD_MAX_CONN), timeout = azure_setting(:AZURE_CONNECTION_TIMEOUT_SECS),
                      max_memory_size = azure_setting(:AZURE_BLOB_MAX_MEMORY_SIZE), expiration_secs = azure_setting(:AZURE_URL_EXPIRATION_SECS),
                      overwrite_files = azure_setting(:AZURE_OVERWRITE_FILES), location = azure_setting(:AZURE_LOCATION),
                      cache_control = azure_setting(:AZURE_CACHE_CONTROL), sas_token = azure_setting(:AZURE_SAS_TOKEN),
                      endpoint_suffix = azure_setting(:AZURE_ENDPOINT_SUFFIX), custom_domain = azure_setting(:AZURE_CUSTOM_DOMAIN),
                      connection_string = azure_setting(:AZURE_CONNECTION_STRING), token_credential = azure_setting(:AZURE_TOKEN_CREDENTIAL),
                      api_version = azure_setting(:AZURE_API_VERSION), object_parameters = azure_setting(:AZURE_OBJECT_PARAMETERS),
                      client_options = azure_setting(:AZURE_CLIENT_OPTIONS), max_single_put_size = 64 * 1024 * 1024, max_block_size = 4 * 1024 * 1024)
    proto = azure_ssl === false ? "http" : "https"
    endpoint = nothing
    if connection_string !== nothing
        cs = azure_parse_connection_string(connection_string)
        account_name = something(account_name, get(cs, "AccountName", nothing), Some(nothing))
        account_key = something(account_key, get(cs, "AccountKey", nothing), Some(nothing))
        sas_token = something(sas_token, get(cs, "SharedAccessSignature", nothing), Some(nothing))
        proto = get(cs, "DefaultEndpointsProtocol", proto)
        endpoint_suffix = get(cs, "EndpointSuffix", endpoint_suffix)
        endpoint = get(cs, "BlobEndpoint", nothing)
    end
    account_name === nothing && throw(ImproperlyConfigured("AzureStorage needs an account_name (AZURE_ACCOUNT_NAME or AZURE_CONNECTION_STRING)"))
    azure_container === nothing && throw(ImproperlyConfigured("AzureStorage needs a container (AZURE_CONTAINER)"))
    account_key === nothing && sas_token === nothing && token_credential === nothing &&
        throw(ImproperlyConfigured("AzureStorage needs an account_key, a sas_token or a token_credential"))
    endpoint = rstrip(something(endpoint, "$proto://$account_name.blob.$endpoint_suffix"), '/')
    key = account_key === nothing ? nothing : base64decode(string(account_key))
    sas = sas_token === nothing ? nothing : lstrip(string(sas_token), '?')
    AzureStorage(string(account_name), key, string(azure_container), endpoint, strip(string(something(location, "")), '/'),
                 overwrite_files === true, expiration_secs === nothing ? nothing : Int(expiration_secs),
                 custom_domain === nothing ? nothing : string(custom_domain), sas, token_credential,
                 cache_control === nothing ? nothing : string(cache_control),
                 Dict{String,String}(string(k) => string(v) for (k, v) in pairs(something(object_parameters, Dict()))),
                 max(1, Int(upload_max_conn)), Int(timeout), string(something(api_version, AZURE_VERSION)), Int(max_single_put_size), Int(max_block_size),
                 Ref{Any}(nothing))
end

allows_overwrite(s::AzureStorage) = s.overwrite_files
function azure_name(s::AzureStorage, name)
    n = s3_name(name)
    loc = s3_name(s.location)
    isempty(loc) ? n : isempty(n) ? loc : loc * "/" * n
end
"The path of a blob (or, with \"\", of the container) as sent: /[account/]container/blob, encoded."
azure_path(s::AzureStorage, blob) = URIs.URI(s.endpoint).path * "/" * s.container * (isempty(blob) ? "" : "/" * s3_uriencode(blob; path = true))
azure_base(s::AzureStorage) = (u = URIs.URI(s.endpoint); u.scheme * "://" * u.host * (isempty(u.port) ? "" : ":" * u.port))

const AZURE_SIGNED_HEADERS = ["content-encoding", "content-language", "content-length", "content-md5", "content-type", "date",
                              "if-modified-since", "if-match", "if-none-match", "if-unmodified-since", "range"]
"""
    azure_shared_key_signature(method, path, query, headers; account_name, account_key) -> String

The Shared Key signature of a Blob service request (base64 of the HMAC-SHA256, with the decoded account key, of the
string to sign: the verb, the standard headers, the x-ms-* headers, /account/path and the query parameters).
"""
function azure_shared_key_signature(method, path, query, headers; account_name, account_key::Vector{UInt8})
    hs = Dict{String,String}(lowercase(strip(string(k))) => strip(string(v)) for (k, v) in headers)
    std = join((h == "content-length" && get(hs, h, "") == "0" ? "" : get(hs, h, "")) * "\n" for h in AZURE_SIGNED_HEADERS)
    ms = join(k * ":" * hs[k] * "\n" for k in sort!([k for k in keys(hs) if startswith(k, "x-ms-")]))
    qd = Dict{String,Vector{String}}()
    for (k, v) in query
        push!(get!(() -> String[], qd, lowercase(string(k))), string(v))
    end
    res = "/" * account_name * path * join("\n" * k * ":" * join(sort(qd[k]), ",") for k in sort!(collect(keys(qd))))
    sts = uppercase(method) * "\n" * std * ms * res
    base64encode(SHA.hmac_sha256(account_key, Vector{UInt8}(codeunits(sts))))
end
azure_query_string(q) = join((s3_uriencode(string(k)) * "=" * s3_uriencode(string(v)) for (k, v) in q), "&")

"Send a request to the container (`blob` \"\") or a blob, signed with the key, or with the SAS token or OAuth token."
function azure_request(s::AzureStorage, method, blob; query = Pair{String,String}[], body = UInt8[], headers = Pair{String,String}[],
                       time = now(Dates.UTC))
    p = azure_path(s, blob)
    hs = Pair{String,String}["x-ms-date" => s3_http_date(time), "x-ms-version" => s.api_version]
    append!(hs, headers)
    isempty(body) || push!(hs, "content-length" => string(length(body)))
    q = Pair{String,String}[string(k) => string(v) for (k, v) in query]
    if s.account_key !== nothing
        sig = azure_shared_key_signature(method, p, q, hs; account_name = s.account_name, account_key = s.account_key)
        push!(hs, "Authorization" => "SharedKey $(s.account_name):$sig")
    elseif s.token_credential !== nothing
        push!(hs, "Authorization" => azure_bearer(s))
    end
    qs = azure_query_string(q)
    s.account_key === nothing && s.sas_token !== nothing && (qs = isempty(qs) ? s.sas_token : qs * "&" * s.sas_token)
    url = azure_base(s) * p * (isempty(qs) ? "" : "?" * qs)
    HTTP.request(method, url, [k => v for (k, v) in hs if k != "content-length"], body; status_exception = false, retry = false, redirect = false,
                 decompress = false, connect_timeout = s.timeout, request_timeout = s.timeout)
end
"The Authorization header of a token_credential: \"Bearer <its access token>\"."
function azure_bearer(s::AzureStorage)
    tok = s.token_credential()
    "Bearer " * string(tok isa AbstractDict ? tok["access_token"] : hasproperty(tok, :token) ? tok.token : tok)
end
function azure_check(r, what)
    200 <= r.status < 300 && return r
    b = String(copy(r.body))
    code = match(r"<Code>(.*?)</Code>"s, b)
    m = match(r"<Message>(.*?)</Message>"s, b)
    throw(ErrorException("Azure $what failed: HTTP $(r.status)" * (code === nothing ? "" : " " * code[1]) *
                         (m === nothing ? "" : ": " * first(split(m[1], '\n')))))
end

const AZURE_CONTENT_HEADERS = Dict("content_type" => "x-ms-blob-content-type", "cache_control" => "x-ms-blob-cache-control",
                                   "content_disposition" => "x-ms-blob-content-disposition", "content_encoding" => "x-ms-blob-content-encoding",
                                   "content_language" => "x-ms-blob-content-language", "content_md5" => "x-ms-blob-content-md5")
"The upload's content settings: its guessed type, cache_control and the object parameters, as x-ms-blob-* headers."
function azure_content_headers(s::AzureStorage, name)
    ps = Dict{String,String}("content_type" => get(MIME_TYPES, lowercase(splitext(name)[2]), "application/octet-stream"))
    s.cache_control === nothing || (ps["cache_control"] = s.cache_control)
    merge!(ps, s.object_parameters)
    hs = Pair{String,String}[]
    for (k, v) in ps
        h = get(AZURE_CONTENT_HEADERS, k, nothing)
        h === nothing && throw(ImproperlyConfigured("AzureStorage: no content setting \"$k\" (AZURE_OBJECT_PARAMETERS)"))
        push!(hs, h => v)
    end
    hs
end
function azure_save_name(s::AzureStorage, name, max_length)
    name = s3_name(name)
    isempty(name) && throw(ArgumentError("File name must contain one or more printable characters"))
    s.overwrite_files ? get_available_overwrite_name(name, max_length) : get_available_name(s, name; max_length = max_length)
end
save_file(s::AzureStorage, name::AbstractString, data::AbstractString; kw...) = save_file(s, name, Vector{UInt8}(codeunits(data)); kw...)
save_file(s::AzureStorage, name::AbstractString, data::AbstractVector{UInt8}; kw...) = save_file(s, name, IOBuffer(Vector{UInt8}(data)); kw...)
"Upload a blob: one Put Blob, or, above max_single_put_size, Put Block (upload_max_conn at once) and Put Block List."
function save_file(s::AzureStorage, name::AbstractString, data::Union{UploadedFile,IO}; max_length = nothing)
    name2 = azure_save_name(s, name, max_length)
    blob = azure_name(s, name2)
    hs = azure_content_headers(s, name2)
    s.overwrite_files || push!(hs, "If-None-Match" => "*")
    io = data isa UploadedFile ? (p = temporary_file_path(data); p === nothing ? IOBuffer(read(data)) : open(p)) : data
    try
        head = read(io, s.max_single_put_size + 1)
        if length(head) <= s.max_single_put_size
            azure_check(azure_request(s, "PUT", blob; body = head, headers = vcat(["x-ms-blob-type" => "BlockBlob"], hs)), "upload of $(repr(name2))")
            return name2
        end
        ids = String[]
        sem = Base.Semaphore(s.upload_max_conn)
        failed = Ref{Any}(nothing)
        lk = ReentrantLock()
        pending = head
        @sync while !isempty(pending) || !eof(io)
            while length(pending) < s.max_block_size && !eof(io)
                append!(pending, read(io, s.max_block_size - length(pending)))
            end
            failed[] === nothing || break
            chunk = length(pending) > s.max_block_size ? pending[1:s.max_block_size] : pending
            pending = length(pending) > s.max_block_size ? pending[s.max_block_size+1:end] : UInt8[]
            id = base64encode(lpad(string(length(ids) + 1), 8, '0'))     # (every id the same length, as Azure requires)
            lock(() -> push!(ids, id), lk)
            Base.acquire(sem)
            Threads.@spawn try
                azure_check(azure_request(s, "PUT", blob; query = ["comp" => "block", "blockid" => id], body = chunk), "upload of a block of $(repr(name2))")
            catch e
                lock(() -> (failed[] === nothing && (failed[] = e)), lk)
            finally
                Base.release(sem)
            end
        end
        failed[] === nothing || throw(failed[])
        xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><BlockList>" * join("<Latest>$id</Latest>" for id in ids) * "</BlockList>"
        azure_check(azure_request(s, "PUT", blob; query = ["comp" => "blocklist"], body = Vector{UInt8}(codeunits(xml)), headers = hs),
                    "upload of $(repr(name2))")
    finally
        data isa UploadedFile && close(io)
    end
    name2
end
function Base.read(s::AzureStorage, name)
    r = azure_request(s, "GET", azure_name(s, name))
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    azure_check(r, "download of $(repr(name))").body
end
function exists(s::AzureStorage, name)
    isempty(s3_name(name)) && return true
    r = azure_request(s, "HEAD", azure_name(s, name))
    r.status == 200 && return true
    r.status == 404 || azure_check(r, "lookup of $(repr(name))")
    false
end
function azure_head(s::AzureStorage, name)
    r = azure_request(s, "HEAD", azure_name(s, name))
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    azure_check(r, "lookup of $(repr(name))")
end
Base.size(s::AzureStorage, name) = parse(Int, something(s3_header(azure_head(s, name), "Content-Length"), "0"))
azure_http_time(v) = storage_time(Dates.datetime2unix(Dates.DateTime(replace(v, r" GMT$" => ""), dateformat"e, d u y H:M:S")))
get_modified_time(s::AzureStorage, name) = azure_http_time(s3_header(azure_head(s, name), "Last-Modified"))
function get_created_time(s::AzureStorage, name)
    r = azure_head(s, name)
    azure_http_time(something(s3_header(r, "x-ms-creation-time"), s3_header(r, "Last-Modified")))
end
function delete_file(s::AzureStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    r = azure_request(s, "DELETE", azure_name(s, name))
    r.status == 404 || azure_check(r, "delete of $(repr(name))")
    nothing
end
path(::AzureStorage, name) = throw(ArgumentError("AzureStorage files have no path on disk"))
"The \"directories\" and blobs directly inside `dir` (List Blobs with a / delimiter)."
function listdir(s::AzureStorage, dir::AbstractString = "")
    prefix = azure_name(s, s3_name(dir))
    prefix = isempty(prefix) ? "" : prefix * "/"
    dirs, files = String[], String[]
    marker = nothing
    while true
        q = ["restype" => "container", "comp" => "list", "prefix" => prefix, "delimiter" => "/"]
        marker === nothing || push!(q, "marker" => marker)
        body = String(copy(azure_check(azure_request(s, "GET", ""; query = q), "listing").body))
        for m in eachmatch(r"<Blob>.*?<Name>(.*?)</Name>.*?</Blob>"s, body)
            push!(files, xml_unescape(m[1])[ncodeunits(prefix)+1:end])
        end
        for m in eachmatch(r"<BlobPrefix>\s*<Name>(.*?)</Name>"s, body)
            push!(dirs, rstrip(xml_unescape(m[1])[ncodeunits(prefix)+1:end], '/'))
        end
        t = match(r"<NextMarker>(.+?)</NextMarker>"s, body)
        t === nothing && break
        marker = xml_unescape(t[1])
    end
    (sort!(dirs), sort!(filter!(!isempty, files)))
end

const AZURE_SAS_CONTENT = ["cache_control" => "rscc", "content_disposition" => "rscd", "content_encoding" => "rsce",
                           "content_language" => "rscl", "content_type" => "rsct"]
azure_sas_time(t::DateTime) = Dates.format(t, dateformat"yyyy-mm-dd\THH:MM:SS\Z")
"""
A user delegation key (Get User Delegation Key's answer): its signed object and tenant IDs, start, expiry, service and
version, and the key itself (`value`, base64).
"""
struct AzureUserDelegationKey
    signed_oid::String
    signed_tid::String
    signed_start::String
    signed_expiry::String
    signed_service::String
    signed_version::String
    value::String
end
"""
    azure_user_delegation_key(s::AzureStorage; start, expiry) -> AzureUserDelegationKey

Get User Delegation Key: a key valid from `start` to `expiry` (at most 7 days), asked for with the storage's
token_credential (the key signs user delegation SAS URLs, as BlobServiceClient.get_user_delegation_key).
"""
function azure_user_delegation_key(s::AzureStorage; start::DateTime, expiry::DateTime)
    s.token_credential === nothing && throw(ImproperlyConfigured("AzureStorage: a user delegation key needs a token_credential"))
    body = Vector{UInt8}(codeunits("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<KeyInfo><Start>$(azure_sas_time(start))</Start>" *
                                   "<Expiry>$(azure_sas_time(expiry))</Expiry></KeyInfo>"))
    u = URIs.URI(s.endpoint)
    url = azure_base(s) * (isempty(u.path) ? "/" : rstrip(u.path, '/') * "/") * "?restype=service&comp=userdelegationkey"
    hs = ["x-ms-date" => s3_http_date(now(Dates.UTC)), "x-ms-version" => s.api_version, "Authorization" => azure_bearer(s),
          "Content-Type" => "application/xml"]
    r = azure_check(HTTP.request("POST", url, hs, body; status_exception = false, retry = false, redirect = false,
                                 connect_timeout = s.timeout, request_timeout = s.timeout), "Get User Delegation Key")
    b = String(copy(r.body))
    x(tag) = (m = match(Regex("<$tag>(.*?)</$tag>", "s"), b); m === nothing ? "" : xml_unescape(m[1]))
    AzureUserDelegationKey(x("SignedOid"), x("SignedTid"), x("SignedStart"), x("SignedExpiry"), x("SignedService"), x("SignedVersion"), x("Value"))
end
"The storage's user delegation key for a URL valid until `expiry`: kept, or a new one for 7 days (django-storages')."
function azure_delegation_key_for(s::AzureStorage, expiry::DateTime; time = now(Dates.UTC))
    k = s.delegation_key[]
    (k === nothing || expiry > k[2]) || return k[1]
    kexp = time + Dates.Day(7)
    key = azure_user_delegation_key(s; start = time, expiry = kexp)
    s.delegation_key[] = (key, kexp)
    key
end
"""
    azure_blob_sas(account_name, account_key, container, blob; permission = "r", expiry, start = nothing, ip = nothing,
                   protocol = nothing, version, user_delegation_key = nothing, cache_control, content_disposition, ...) -> String

A service SAS token for a blob (the query string, without `?`): `permission` (r, w, d, ...) until `expiry`, signed with
the account key; the content_* overrides are signed in and the blob is served with them. With a `user_delegation_key`
(an AzureUserDelegationKey; `account_key` may be `nothing`) it's a user delegation SAS, signed with that key, its
string to sign as Azure documents it for the `version` (sv) given.
"""
function azure_blob_sas(account_name, account_key::Union{Nothing,Vector{UInt8}}, container, blob; permission = "r", expiry::DateTime, start = nothing,
                        ip = nothing, protocol = nothing, version = AZURE_VERSION, user_delegation_key = nothing, kw...)
    kwd = Dict{String,String}(string(k) => string(v) for (k, v) in kw if v !== nothing)
    for k in keys(kwd)
        any(p -> p.first == k, AZURE_SAS_CONTENT) || throw(ArgumentError("azure_blob_sas: no parameter $k"))
    end
    st = start === nothing ? "" : azure_sas_time(start)
    se = azure_sas_time(expiry)
    canon = "/blob/" * account_name * "/" * container * "/" * blob
    content = [get(kwd, k, "") for (k, _) in AZURE_SAS_CONTENT]
    udk = user_delegation_key
    if udk === nothing
        account_key === nothing && throw(ArgumentError("azure_blob_sas: an account_key or a user_delegation_key"))
        fields = [permission, st, se, canon, "", something(ip, ""), something(protocol, ""), version, "b", "", "", content...]
        sig = base64encode(SHA.hmac_sha256(account_key, Vector{UInt8}(codeunits(join(fields, "\n")))))
    else
        # (the user delegation SAS's string to sign by version: the saoid/suoid/scid fields, the snapshot time from
        #  2020-02-10, the encryption scope from 2020-12-06, the delegated user's tenant and object IDs from 2025-07-05,
        #  the signed request headers and query parameters from 2026-04-06; all empty here)
        fields = String[permission, st, se, canon, udk.signed_oid, udk.signed_tid, udk.signed_start, udk.signed_expiry,
                        udk.signed_service, udk.signed_version, "", "", ""]
        version >= "2025-07-05" && append!(fields, ("", ""))
        append!(fields, (something(ip, ""), something(protocol, ""), version, "b"))
        version >= "2020-02-10" && push!(fields, "")
        version >= "2020-12-06" && push!(fields, "")
        version >= "2026-04-06" && append!(fields, ("", ""))
        append!(fields, content)
        sig = base64encode(SHA.hmac_sha256(base64decode(udk.value), Vector{UInt8}(codeunits(join(fields, "\n")))))
    end
    q = Pair{String,String}[]
    isempty(st) || push!(q, "st" => st)
    push!(q, "se" => se, "sp" => permission)
    protocol === nothing || push!(q, "spr" => string(protocol))
    ip === nothing || push!(q, "sip" => string(ip))
    push!(q, "sv" => version, "sr" => "b")
    for (k, qk) in AZURE_SAS_CONTENT
        haskey(kwd, k) && push!(q, qk => kwd[k])
    end
    udk === nothing || push!(q, "skoid" => udk.signed_oid, "sktid" => udk.signed_tid, "skt" => udk.signed_start, "ske" => udk.signed_expiry,
                             "sks" => udk.signed_service, "skv" => udk.signed_version)
    push!(q, "sig" => sig)
    azure_query_string(q)
end
"""
    url(s::AzureStorage, name; expire = s.expiration_secs, parameters = Dict(), mode = "r")

The blob's URL: with `expire` seconds (and an account key) a SAS URL allowing `mode` until then (`parameters`:
content_disposition, content_type, ... overrides, and start, ip, protocol); with a token_credential, a user delegation
SAS URL; else with the storage's sas_token, or plain.
"""
function url(s::AzureStorage, name; expire = s.expiration_secs, parameters = Dict{String,Any}(), mode = "r", time = now(Dates.UTC))
    blob = azure_name(s, name)
    u = (s.custom_domain === nothing ? azure_base(s) : (startswith(s.endpoint, "http:") ? "http://" : "https://") * s.custom_domain) * azure_path(s, blob)
    if expire !== nothing && (s.account_key !== nothing || s.token_credential !== nothing)
        ps = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(parameters))
        expiry = time + Dates.Second(expire)
        # (django-storages' get_user_delegation_key: a token_credential gives a user delegation key, which signs instead)
        udk = s.token_credential === nothing ? nothing : azure_delegation_key_for(s, expiry; time = time)
        return u * "?" * azure_blob_sas(s.account_name, s.account_key, s.container, blob; permission = mode,
                                        expiry = expiry, version = s.api_version, user_delegation_key = udk, ps...)
    end
    s.sas_token === nothing ? u : u * "?" * s.sas_token
end

# --- Google Cloud Storage ---------------------------------------------------------------------------------------------

const GCS_SETTINGS = [:GS_PROJECT_ID => nothing, :GS_CREDENTIALS => nothing, :GS_BUCKET_NAME => nothing, :GS_CUSTOM_ENDPOINT => nothing,
                      :GS_LOCATION => "", :GS_DEFAULT_ACL => nothing, :GS_QUERYSTRING_AUTH => true, :GS_EXPIRATION => 86400,
                      :GS_IS_GZIPPED => false, :GS_FILE_OVERWRITE => true, :GS_OBJECT_PARAMETERS => Dict{String,Any}(),
                      :GS_MAX_MEMORY_SIZE => 0, :GS_BLOB_CHUNK_SIZE => nothing, :GS_IAM_SIGN_BLOB => false, :GS_SA_EMAIL => nothing]
declare_settings!(GCS_SETTINGS...)
gcs_setting(k) = k === :GZIP_CONTENT_TYPES ? s3_setting(k) : get(settings, k, Dict(GCS_SETTINGS)[k])

"Google credentials: a service account (its key signs JWTs and URLs), a user's refresh token, or the metadata server's."
mutable struct GCSCredentials
    kind::Symbol                               # :service_account, :authorized_user, :metadata
    client_email::String
    key::Union{Nothing,Tuple{BigInt,BigInt}}   # (a service account's RSA key: n, d)
    token_uri::String
    refresh_token::String
    client_id::String
    client_secret::String
    token::String
    expires::DateTime
    const lock::ReentrantLock
end
GCSCredentials(kind; client_email = "", key = nothing, token_uri = "https://oauth2.googleapis.com/token", refresh_token = "", client_id = "",
               client_secret = "") = GCSCredentials(kind, client_email, key, token_uri, refresh_token, client_id, client_secret, "", DateTime(0), ReentrantLock())
Base.show(io::IO, c::GCSCredentials) = print(io, "GCSCredentials(:", c.kind, isempty(c.client_email) ? "" : ", \"" * c.client_email * "\"", ")")

"""
    gcs_credentials(source = nothing) -> GCSCredentials

Credentials from a service-account or authorized-user JSON key file (a path), its parsed Dict or its text; without one,
Google's Application Default Credentials: GOOGLE_APPLICATION_CREDENTIALS, gcloud's
~/.config/gcloud/application_default_credentials.json, else the metadata server (GCE_METADATA_HOST, on Google Cloud).
"""
function gcs_credentials(src = nothing)
    src isa GCSCredentials && return src
    if src === nothing
        f = get(ENV, "GOOGLE_APPLICATION_CREDENTIALS", "")
        isempty(f) && (f = joinpath(get(ENV, "CLOUDSDK_CONFIG", joinpath(homedir(), ".config", "gcloud")), "application_default_credentials.json"))
        isfile(f) || return GCSCredentials(:metadata)
        src = f
    end
    d = src isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in src) :
        JSON.parse(startswith(lstrip(string(src)), "{") ? string(src) : read(string(src), String))
    t = get(d, "type", "")
    if t == "service_account"
        return GCSCredentials(:service_account; client_email = string(d["client_email"]),
                              key = rsa_private_key(string(d["private_key"]); what = "GS_CREDENTIALS"),
                              token_uri = string(get(d, "token_uri", "https://oauth2.googleapis.com/token")))
    elseif t == "authorized_user"
        return GCSCredentials(:authorized_user; refresh_token = string(d["refresh_token"]), client_id = string(d["client_id"]),
                              client_secret = string(d["client_secret"]), token_uri = string(get(d, "token_uri", "https://oauth2.googleapis.com/token")))
    end
    throw(ImproperlyConfigured("GS_CREDENTIALS: credentials of type $(repr(t)) aren't supported (service_account or authorized_user)"))
end

jwt_b64(x) = urlsafe_base64_encode(x isa AbstractString ? Vector{UInt8}(codeunits(x)) : x)
"A JWT signed with RS256 by an RSA key (n, d)."
rs256_jwt(key, header::AbstractDict, claims::AbstractDict) =
    (si = jwt_b64(JSON.json(header)) * "." * jwt_b64(JSON.json(claims)); si * "." * jwt_b64(rsa_sha256_sign(key, si)))
const GCS_SCOPE = "https://www.googleapis.com/auth/devstorage.read_write"
"An OAuth access token for the credentials, fetched again a minute before it expires."
function gcs_access_token(c::GCSCredentials; timeout = 20)
    lock(c.lock) do
        now(Dates.UTC) < c.expires - Dates.Minute(1) && return c.token
        r = if c.kind === :service_account
            t = round(Int, time())
            jwt = rs256_jwt(c.key, Dict("alg" => "RS256", "typ" => "JWT"),
                            Dict("iss" => c.client_email, "scope" => GCS_SCOPE, "aud" => c.token_uri, "iat" => t, "exp" => t + 3600))
            HTTP.request("POST", c.token_uri, ["Content-Type" => "application/x-www-form-urlencoded"],
                         "grant_type=" * URIs.escapeuri("urn:ietf:params:oauth:grant-type:jwt-bearer") * "&assertion=" * jwt;
                         status_exception = false, retry = false, connect_timeout = timeout, request_timeout = timeout)
        elseif c.kind === :authorized_user
            HTTP.request("POST", c.token_uri, ["Content-Type" => "application/x-www-form-urlencoded"],
                         urlencode_pairs(["grant_type" => "refresh_token", "refresh_token" => c.refresh_token, "client_id" => c.client_id,
                                          "client_secret" => c.client_secret]);
                         status_exception = false, retry = false, connect_timeout = timeout, request_timeout = timeout)
        else
            host = get(ENV, "GCE_METADATA_HOST", "metadata.google.internal")
            HTTP.request("GET", (startswith(host, "http") ? host : "http://" * host) * "/computeMetadata/v1/instance/service-accounts/default/token",
                         ["Metadata-Flavor" => "Google"]; status_exception = false, retry = false, connect_timeout = 2, request_timeout = 5)
        end
        r.status == 200 || throw(ErrorException("Google credentials: the token endpoint answered HTTP $(r.status): $(String(copy(r.body)))"))
        d = JSON.parse(String(copy(r.body)))
        c.token = string(d["access_token"])
        c.expires = now(Dates.UTC) + Dates.Second(Int(get(d, "expires_in", 3600)))
        c.token
    end
end
"The metadata server's service account email (for IAM signBlob with metadata credentials)."
function gcs_metadata_email()
    host = get(ENV, "GCE_METADATA_HOST", "metadata.google.internal")
    r = HTTP.request("GET", (startswith(host, "http") ? host : "http://" * host) * "/computeMetadata/v1/instance/service-accounts/default/email",
                     ["Metadata-Flavor" => "Google"]; status_exception = false, retry = false, connect_timeout = 2, request_timeout = 5)
    r.status == 200 || throw(ErrorException("Google credentials: no service account email from the metadata server (HTTP $(r.status))"))
    strip(String(copy(r.body)))
end

"""
    GoogleCloudStorage(; bucket_name, credentials, project_id, location, ...)

Files in a Google Cloud Storage bucket, as django-storages' GoogleCloudStorage. Each option defaults to its GS_*
setting: `bucket_name`, `credentials` (GS_CREDENTIALS: a service-account JSON key file, its Dict, or
`gcs_credentials(...)`; else Application Default Credentials), `project_id`, `location` (a prefix for every name),
`default_acl` (a predefined ACL: "publicRead", "projectPrivate", ...), `querystring_auth` (URLs are V4 signed URLs;
false or a publicRead ACL: public URLs), `expiration` (seconds, or a Dates.Period: 1 day), `custom_endpoint` (URLs
on it: a bucket-bound hostname / CDN), `gzip` and `gzip_content_types`, `file_overwrite` (true), `object_parameters`
(cache_control, content_disposition, content_encoding, content_language, content_type, metadata, acl),
`blob_chunk_size` (uploads go in resumable chunks of that size, a multiple of 256 KiB; bigger than 8 MiB ones always
do), `iam_sign_blob` and `sa_email` (sign URLs with the IAM signBlob API: credentials without a key, such as the
metadata server's), and `api_endpoint` (STORAGE_EMULATOR_HOST, or https://storage.googleapis.com).
"""
struct GoogleCloudStorage <: Storage
    bucket_name::String
    creds::GCSCredentials
    project_id::Union{Nothing,String}
    custom_endpoint::Union{Nothing,String}
    location::String
    default_acl::Union{Nothing,String}
    querystring_auth::Bool
    expiration::Int
    gzip::Bool
    gzip_content_types::Vector{String}
    file_overwrite::Bool
    object_parameters::Dict{String,Any}
    blob_chunk_size::Union{Nothing,Int}
    iam_sign_blob::Bool
    sa_email::Union{Nothing,String}
    api_endpoint::String
    iam_endpoint::String
end
Base.show(io::IO, s::GoogleCloudStorage) = print(io, "GoogleCloudStorage(\"", s.bucket_name, "\")")
function GoogleCloudStorage(; bucket_name = gcs_setting(:GS_BUCKET_NAME), credentials = gcs_setting(:GS_CREDENTIALS),
                            project_id = gcs_setting(:GS_PROJECT_ID), custom_endpoint = gcs_setting(:GS_CUSTOM_ENDPOINT),
                            location = gcs_setting(:GS_LOCATION), default_acl = gcs_setting(:GS_DEFAULT_ACL),
                            querystring_auth = gcs_setting(:GS_QUERYSTRING_AUTH), expiration = gcs_setting(:GS_EXPIRATION),
                            gzip = gcs_setting(:GS_IS_GZIPPED), gzip_content_types = gcs_setting(:GZIP_CONTENT_TYPES),
                            file_overwrite = gcs_setting(:GS_FILE_OVERWRITE), object_parameters = gcs_setting(:GS_OBJECT_PARAMETERS),
                            max_memory_size = gcs_setting(:GS_MAX_MEMORY_SIZE), blob_chunk_size = gcs_setting(:GS_BLOB_CHUNK_SIZE),
                            iam_sign_blob = gcs_setting(:GS_IAM_SIGN_BLOB), sa_email = gcs_setting(:GS_SA_EMAIL),
                            api_endpoint = nothing, iam_endpoint = "https://iamcredentials.googleapis.com")
    bucket_name === nothing && throw(ImproperlyConfigured("GoogleCloudStorage needs a bucket_name (GS_BUCKET_NAME)"))
    exp = expiration isa Dates.Period ? round(Int, Dates.value(Dates.Millisecond(expiration)) / 1000) : Int(expiration)
    0 < exp <= 604800 || throw(ImproperlyConfigured("GoogleCloudStorage: expiration must be at most 7 days (604800 seconds)"))
    blob_chunk_size === nothing || blob_chunk_size % (256 * 1024) == 0 ||
        throw(ImproperlyConfigured("GoogleCloudStorage: blob_chunk_size must be a multiple of 256 KiB"))
    emu = get(ENV, "STORAGE_EMULATOR_HOST", "")
    api = something(api_endpoint, isempty(emu) ? "https://storage.googleapis.com" : (startswith(emu, "http") ? emu : "http://" * emu))
    GoogleCloudStorage(string(bucket_name), gcs_credentials(credentials), project_id === nothing ? nothing : string(project_id),
                       custom_endpoint === nothing ? nothing : rstrip(string(custom_endpoint), '/'), strip(string(something(location, "")), '/'),
                       default_acl === nothing ? nothing : string(default_acl), querystring_auth === true, exp, gzip === true,
                       String[string(t) for t in gzip_content_types], file_overwrite !== false,
                       Dict{String,Any}(string(k) => v for (k, v) in pairs(something(object_parameters, Dict()))),
                       blob_chunk_size === nothing ? nothing : Int(blob_chunk_size), iam_sign_blob === true,
                       sa_email === nothing ? nothing : string(sa_email), rstrip(string(api), '/'), rstrip(string(iam_endpoint), '/'))
end

allows_overwrite(s::GoogleCloudStorage) = s.file_overwrite
function gcs_name(s::GoogleCloudStorage, name)
    n, loc = s3_name(name), s3_name(s.location)
    isempty(loc) ? n : isempty(n) ? loc : loc * "/" * n
end
gcs_obj_url(s::GoogleCloudStorage, obj) = s.api_endpoint * "/storage/v1/b/" * s3_uriencode(s.bucket_name) * "/o/" * s3_uriencode(obj)
function gcs_request(s::GoogleCloudStorage, method, url; body = UInt8[], headers = Pair{String,String}[])
    hs = Pair{String,String}["Authorization" => "Bearer " * gcs_access_token(s.creds)]
    append!(hs, headers)
    HTTP.request(method, url, hs, body; status_exception = false, retry = false, redirect = false, decompress = false)
end
function gcs_check(r, what)
    200 <= r.status < 300 && return r
    msg = try
        string(JSON.parse(String(copy(r.body)))["error"]["message"])
    catch
        String(copy(r.body))
    end
    throw(ErrorException("Google Cloud Storage $what failed: HTTP $(r.status): $msg"))
end
const GCS_FIELDS = Dict("cache_control" => "cacheControl", "content_disposition" => "contentDisposition", "content_encoding" => "contentEncoding",
                        "content_language" => "contentLanguage", "content_type" => "contentType", "metadata" => "metadata",
                        "storage_class" => "storageClass", "custom_time" => "customTime")
"The object's resource (JSON) and the predefined ACL of an upload."
function gcs_upload_meta(s::GoogleCloudStorage, obj, name, gz)
    ps = copy(s.object_parameters)
    acl = pop!(ps, "acl", s.default_acl)
    meta = Dict{String,Any}("name" => obj, "contentType" => get(MIME_TYPES, lowercase(splitext(name)[2]), "application/octet-stream"))
    gz && (meta["contentEncoding"] = "gzip")
    for (k, v) in ps
        f = get(GCS_FIELDS, k, nothing)
        f === nothing && throw(ImproperlyConfigured("GoogleCloudStorage: no object parameter \"$k\" (GS_OBJECT_PARAMETERS)"))
        meta[f] = v
    end
    meta, acl
end
gcs_gzips(s::GoogleCloudStorage, name) = s.gzip && first(split(get(MIME_TYPES, lowercase(splitext(name)[2]), "application/octet-stream"), ';')) in s.gzip_content_types
function gcs_save_name(s::GoogleCloudStorage, name, max_length)
    name = s3_name(name)
    isempty(name) && (name = "file")
    s.file_overwrite ? get_available_overwrite_name(name, max_length) : get_available_name(s, name; max_length = max_length)
end
save_file(s::GoogleCloudStorage, name::AbstractString, data::AbstractString; kw...) = save_file(s, name, Vector{UInt8}(codeunits(data)); kw...)
save_file(s::GoogleCloudStorage, name::AbstractString, data::AbstractVector{UInt8}; kw...) = save_file(s, name, IOBuffer(Vector{UInt8}(data)); kw...)
const GCS_MULTIPART_MAX = 8 * 1024 * 1024
"Upload an object: a multipart upload (the resource and the bytes in one request), or a resumable one in chunks."
function save_file(s::GoogleCloudStorage, name::AbstractString, data::Union{UploadedFile,IO}; max_length = nothing)
    name2 = gcs_save_name(s, name, max_length)
    obj = gcs_name(s, name2)
    gz = gcs_gzips(s, name2)
    meta, acl = gcs_upload_meta(s, obj, name2, gz)
    q = acl === nothing ? "" : "&predefinedAcl=" * s3_uriencode(acl)
    io = data isa UploadedFile ? (p = temporary_file_path(data); p === nothing ? IOBuffer(read(data)) : open(p)) : data
    try
        gz && (io = IOBuffer(transcode(CodecZlib.GzipCompressor, read(io))))
        chunk = something(s.blob_chunk_size, 100 * 1024 * 1024)
        head = read(io, s.blob_chunk_size === nothing ? GCS_MULTIPART_MAX + 1 : 0)
        upload = s.api_endpoint * "/upload/storage/v1/b/" * s3_uriencode(s.bucket_name) * "/o"
        if s.blob_chunk_size === nothing && length(head) <= GCS_MULTIPART_MAX
            b = "juango-" * random_string(16)
            body = vcat(Vector{UInt8}(codeunits("--$b\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" * JSON.json(meta) *
                                                "\r\n--$b\r\nContent-Type: $(meta["contentType"])\r\n\r\n")), head, Vector{UInt8}(codeunits("\r\n--$b--\r\n")))
            gcs_check(gcs_request(s, "POST", upload * "?uploadType=multipart" * q; body = body,
                                  headers = ["Content-Type" => "multipart/related; boundary=$b"]), "upload of $(repr(name2))")
            return name2
        end
        r = gcs_check(gcs_request(s, "POST", upload * "?uploadType=resumable" * q; body = Vector{UInt8}(codeunits(JSON.json(meta))),
                                  headers = ["Content-Type" => "application/json; charset=UTF-8", "X-Upload-Content-Type" => string(meta["contentType"])]),
                      "upload of $(repr(name2))")
        session = s3_header(r, "Location")
        session === nothing && throw(ErrorException("Google Cloud Storage upload of $(repr(name2)) failed: no resumable session"))
        pos = 0
        pending = head
        while true
            while length(pending) < chunk && !eof(io)
                append!(pending, read(io, chunk - length(pending)))
            end
            part = length(pending) > chunk ? pending[1:chunk] : pending
            pending = length(pending) > chunk ? pending[chunk+1:end] : UInt8[]
            last_ = isempty(pending) && eof(io)
            total = last_ ? string(pos + length(part)) : "*"
            range = isempty(part) ? "bytes */$total" : "bytes $pos-$(pos + length(part) - 1)/$total"
            pr = gcs_request(s, "PUT", session; body = part, headers = ["Content-Range" => range])
            if last_
                gcs_check(pr, "upload of $(repr(name2))")
                break
            end
            pr.status == 308 || gcs_check(pr, "upload of $(repr(name2))")
            pos += length(part)
        end
    finally
        data isa UploadedFile && close(io)
    end
    name2
end
function Base.read(s::GoogleCloudStorage, name)
    r = gcs_request(s, "GET", gcs_obj_url(s, gcs_name(s, name)) * "?alt=media"; headers = ["Accept-Encoding" => "gzip"])
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    b = gcs_check(r, "download of $(repr(name))").body
    s3_header(r, "Content-Encoding") == "gzip" ? transcode(CodecZlib.GzipDecompressor, Vector{UInt8}(b)) : b
end
function gcs_meta(s::GoogleCloudStorage, name)
    r = gcs_request(s, "GET", gcs_obj_url(s, gcs_name(s, name)))
    r.status == 404 && throw(SystemError("no file '$name' in $(s)", 2))
    JSON.parse(String(copy(gcs_check(r, "lookup of $(repr(name))").body)))
end
function exists(s::GoogleCloudStorage, name)
    isempty(s3_name(name)) && return true
    r = gcs_request(s, "GET", gcs_obj_url(s, gcs_name(s, name)))
    r.status == 200 && return true
    r.status == 404 || gcs_check(r, "lookup of $(repr(name))")
    false
end
Base.size(s::GoogleCloudStorage, name) = parse(Int, string(gcs_meta(s, name)["size"]))
gcs_time(v) = storage_time(Dates.datetime2unix(DateTime(replace(string(v), r"(\.\d+)?Z$" => ""), dateformat"yyyy-mm-dd\THH:MM:SS")))
get_modified_time(s::GoogleCloudStorage, name) = gcs_time(gcs_meta(s, name)["updated"])
get_created_time(s::GoogleCloudStorage, name) = gcs_time(gcs_meta(s, name)["timeCreated"])
function delete_file(s::GoogleCloudStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    r = gcs_request(s, "DELETE", gcs_obj_url(s, gcs_name(s, name)))
    r.status == 404 || gcs_check(r, "delete of $(repr(name))")
    nothing
end
path(::GoogleCloudStorage, name) = throw(ArgumentError("GoogleCloudStorage files have no path on disk"))
"The \"directories\" and objects directly inside `dir` (objects.list with a / delimiter)."
function listdir(s::GoogleCloudStorage, dir::AbstractString = "")
    prefix = gcs_name(s, s3_name(dir))
    prefix = isempty(prefix) ? "" : prefix * "/"
    dirs, files = String[], String[]
    token = nothing
    while true
        q = ["prefix" => prefix, "delimiter" => "/"]
        token === nothing || push!(q, "pageToken" => token)
        u = s.api_endpoint * "/storage/v1/b/" * s3_uriencode(s.bucket_name) * "/o?" * azure_query_string(q)
        d = JSON.parse(String(copy(gcs_check(gcs_request(s, "GET", u), "listing").body)))
        for it in get(d, "items", Any[])
            push!(files, string(it["name"])[ncodeunits(prefix)+1:end])
        end
        for p in get(d, "prefixes", Any[])
            push!(dirs, rstrip(string(p)[ncodeunits(prefix)+1:end], '/'))
        end
        token = get(d, "nextPageToken", nothing)
        token === nothing && break
    end
    (sort!(dirs), sort!(filter!(!isempty, files)))
end

"Sign bytes for a V4 URL: with the service account's key, or with the IAM Credentials signBlob API."
function gcs_sign(s::GoogleCloudStorage, email, data::Vector{UInt8})
    (!s.iam_sign_blob && s.creds.key !== nothing) && return rsa_sha256_sign(s.creds.key, data)
    r = gcs_request(s, "POST", s.iam_endpoint * "/v1/projects/-/serviceAccounts/" * URIs.escapeuri(email) * ":signBlob";
                    body = Vector{UInt8}(codeunits(JSON.json(Dict("payload" => base64encode(data))))), headers = ["Content-Type" => "application/json"])
    base64decode(string(JSON.parse(String(copy(gcs_check(r, "signBlob").body)))["signedBlob"]))
end
"""
    gcs_signed_url(s, obj; method = "GET", expiration = s.expiration, query = [], time) -> String

A V4 signed URL (GOOG4-RSA-SHA256) for the object `obj` (a full object name), on storage.googleapis.com or the
custom endpoint (a bucket-bound hostname); `query` (response-content-disposition, ...) is signed in.
"""
function gcs_signed_url(s::GoogleCloudStorage, obj; method = "GET", expiration = s.expiration, query = Pair{String,String}[], time = now(Dates.UTC))
    email = something(s.sa_email, isempty(s.creds.client_email) ? (s.creds.kind === :metadata ? gcs_metadata_email() : nothing) : s.creds.client_email,
                      Some(nothing))
    email === nothing && throw(ImproperlyConfigured("GoogleCloudStorage: signing a URL needs a service account (GS_CREDENTIALS) or GS_SA_EMAIL"))
    base, p = if s.custom_endpoint === nothing
        "https://storage.googleapis.com", "/" * s.bucket_name * "/" * s3_uriencode(obj; path = true)
    else
        (startswith(s.custom_endpoint, "http") ? s.custom_endpoint : "https://" * s.custom_endpoint), "/" * s3_uriencode(obj; path = true)
    end
    host = URIs.URI(base).host * (isempty(URIs.URI(base).port) ? "" : ":" * URIs.URI(base).port)
    date = Dates.format(time, dateformat"yyyymmdd")
    scope = "$date/auto/storage/goog4_request"
    q = Pair{String,String}["X-Goog-Algorithm" => "GOOG4-RSA-SHA256", "X-Goog-Credential" => "$email/$scope",
                            "X-Goog-Date" => s3_amzdate(time), "X-Goog-Expires" => string(expiration), "X-Goog-SignedHeaders" => "host"]
    append!(q, [string(k) => string(v) for (k, v) in query])
    cq = s3_canonical_query(q)
    creq = join([uppercase(method), p, cq, "host:" * host * "\n", "host", "UNSIGNED-PAYLOAD"], "\n")
    sts = join(["GOOG4-RSA-SHA256", s3_amzdate(time), scope, s3_hex_sha256(creq)], "\n")
    sig = bytes2hex(gcs_sign(s, email, Vector{UInt8}(codeunits(sts))))
    base * p * "?" * cq * "&X-Goog-Signature=" * sig
end
"""
    url(s::GoogleCloudStorage, name; parameters = Dict())

The object's URL: a V4 signed URL valid for `expiration` (`parameters`: method, expiration, and query parameters such
as "response-content-disposition"), or a public one with querystring_auth = false or a publicRead ACL.
"""
function url(s::GoogleCloudStorage, name; parameters = Dict{String,Any}(), time = now(Dates.UTC))
    obj = gcs_name(s, name)
    acl = get(s.object_parameters, "acl", s.default_acl)
    if acl == "publicRead" || !s.querystring_auth
        return something(s.custom_endpoint, "https://storage.googleapis.com/" * s.bucket_name) * "/" * s3_uriencode(obj; path = true)
    end
    ps = Dict{String,Any}(string(k) => v for (k, v) in pairs(parameters))
    method = string(pop!(ps, "method", "GET"))
    exp = pop!(ps, "expiration", s.expiration)
    exp isa Dates.Period && (exp = round(Int, Dates.value(Dates.Millisecond(exp)) / 1000))
    gcs_signed_url(s, obj; method = method, expiration = Int(exp), query = [k => string(v) for (k, v) in ps], time = time)
end

# --- Dropbox ---------------------------------------------------------------------------------------------------------

const DROPBOX_SETTINGS = [:DROPBOX_ROOT_PATH => "/", :DROPBOX_OAUTH2_TOKEN => nothing, :DROPBOX_APP_KEY => nothing, :DROPBOX_APP_SECRET => nothing,
                          :DROPBOX_OAUTH2_REFRESH_TOKEN => nothing, :DROPBOX_TIMEOUT => 100, :DROPBOX_WRITE_MODE => "add"]
declare_settings!(DROPBOX_SETTINGS...)
dropbox_setting(k) = get(settings, k, Dict(DROPBOX_SETTINGS)[k])

"""
    DropboxStorage(; oauth2_access_token, root_path, write_mode, app_key, app_secret, oauth2_refresh_token, timeout)

Files in a Dropbox folder, as django-storages' DropboxStorage, over Dropbox's HTTP API v2. Each option defaults to its
DROPBOX_* setting: `oauth2_access_token` (DROPBOX_OAUTH2_TOKEN), or `app_key`, `app_secret` and
`oauth2_refresh_token` (short-lived tokens got and refreshed with them), `root_path` ("/": names are under it),
`write_mode` ("add": a taken name gets a free one; "overwrite" replaces it) and `timeout` (seconds). Files over 4 MiB
go up in an upload session; `url` is a temporary link (four hours), or `nothing` if Dropbox has none.
"""
mutable struct DropboxStorage <: Storage
    root_path::String
    token::Union{Nothing,String}
    token_expires::Float64
    app_key::Union{Nothing,String}
    app_secret::Union{Nothing,String}
    refresh_token::Union{Nothing,String}
    timeout::Int
    write_mode::String
    api_url::String
    content_url::String
    token_url::String
    const lock::ReentrantLock
end
Base.show(io::IO, s::DropboxStorage) = print(io, "DropboxStorage(\"", s.root_path, "\")")
const DROPBOX_CHUNK_SIZE = 4 * 1024 * 1024
function DropboxStorage(; oauth2_access_token = dropbox_setting(:DROPBOX_OAUTH2_TOKEN), root_path = dropbox_setting(:DROPBOX_ROOT_PATH),
                        app_key = dropbox_setting(:DROPBOX_APP_KEY), app_secret = dropbox_setting(:DROPBOX_APP_SECRET),
                        oauth2_refresh_token = dropbox_setting(:DROPBOX_OAUTH2_REFRESH_TOKEN), timeout = dropbox_setting(:DROPBOX_TIMEOUT),
                        write_mode = dropbox_setting(:DROPBOX_WRITE_MODE), location = nothing, api_url = "https://api.dropboxapi.com",
                        content_url = "https://content.dropboxapi.com", token_url = "https://api.dropbox.com/oauth2/token")
    location === nothing || (root_path = location)          # (the deprecated name)
    oauth2_access_token === nothing && (app_key === nothing || app_secret === nothing || oauth2_refresh_token === nothing) &&
        throw(ImproperlyConfigured("DropboxStorage needs DROPBOX_OAUTH2_TOKEN, or DROPBOX_APP_KEY, DROPBOX_APP_SECRET and DROPBOX_OAUTH2_REFRESH_TOKEN"))
    string(write_mode) in ("add", "overwrite") || throw(ImproperlyConfigured("DropboxStorage: write_mode is \"add\" or \"overwrite\""))
    DropboxStorage("/" * strip(string(something(root_path, "/")), '/'), oauth2_access_token === nothing ? nothing : string(oauth2_access_token),
                   oauth2_access_token === nothing ? 0.0 : Inf, app_key === nothing ? nothing : string(app_key),
                   app_secret === nothing ? nothing : string(app_secret), oauth2_refresh_token === nothing ? nothing : string(oauth2_refresh_token),
                   Int(timeout), string(write_mode), rstrip(api_url, '/'), rstrip(content_url, '/'), string(token_url), ReentrantLock())
end
allows_overwrite(s::DropboxStorage) = s.write_mode == "overwrite"
"A name's full Dropbox path, under root_path (\"\" for the root folder itself, as the API wants it)."
function dropbox_path(s::DropboxStorage, name)
    n = s3_name(name)
    p = s.root_path == "/" ? "/" * n : s.root_path * (isempty(n) ? "" : "/" * n)
    p == "/" ? "" : p
end
function dropbox_token(s::DropboxStorage)
    lock(s.lock) do
        s.token !== nothing && time() < s.token_expires - 60 && return s.token
        r = HTTP.request("POST", s.token_url, ["Content-Type" => "application/x-www-form-urlencoded"],
                         urlencode_pairs(["grant_type" => "refresh_token", "refresh_token" => s.refresh_token, "client_id" => s.app_key,
                                          "client_secret" => s.app_secret]); status_exception = false, retry = false, connect_timeout = s.timeout,
                         request_timeout = s.timeout)
        r.status == 200 || throw(ErrorException("Dropbox: refreshing the access token failed: HTTP $(r.status) $(String(copy(r.body)))"))
        d = JSON.parse(String(copy(r.body)))
        s.token, s.token_expires = string(d["access_token"]), time() + Int(get(d, "expires_in", 14400))
        s.token
    end
end
"""A Dropbox API call: an RPC (JSON in and out) or a content call (`arg` in Dropbox-API-Arg, bytes in the body)."""
function dropbox_call(s::DropboxStorage, endpoint, arg; content::Bool = false, body = nothing)
    hs = Pair{String,String}["Authorization" => "Bearer " * dropbox_token(s)]
    if content
        # (the argument header is ASCII: other characters as \uXXXX, as Dropbox asks)
        a = replace(JSON.json(arg), r"[^\x00-\x7f]" => c -> join(("\\u" * lpad(string(u; base = 16), 4, '0') for u in transcode(UInt16, string(c)))))
        push!(hs, "Dropbox-API-Arg" => a, "Content-Type" => "application/octet-stream")
        url, b = s.content_url * "/2/" * endpoint, something(body, UInt8[])
    else
        push!(hs, "Content-Type" => "application/json")
        url, b = s.api_url * "/2/" * endpoint, arg === nothing ? UInt8[] : Vector{UInt8}(codeunits(JSON.json(arg)))
    end
    HTTP.request("POST", url, hs, b; status_exception = false, retry = false, connect_timeout = s.timeout, request_timeout = s.timeout)
end
dropbox_not_found(r) = r.status == 409 && occursin("not_found", String(copy(r.body)))
function dropbox_check(r, what)
    200 <= r.status < 300 && return r
    msg = try string(JSON.parse(String(copy(r.body)))["error_summary"]) catch; String(copy(r.body)) end
    throw(ErrorException("Dropbox $what failed: HTTP $(r.status): $msg"))
end
function dropbox_metadata(s::DropboxStorage, name)
    r = dropbox_call(s, "files/get_metadata", Dict("path" => dropbox_path(s, name)))
    dropbox_not_found(r) && throw(SystemError("no file '$name' in $(s)", 2))
    JSON.parse(String(copy(dropbox_check(r, "lookup of $(repr(name))").body)))
end
save_file(s::DropboxStorage, name::AbstractString, data::AbstractString; kw...) = save_file(s, name, Vector{UInt8}(codeunits(data)); kw...)
save_file(s::DropboxStorage, name::AbstractString, data::AbstractVector{UInt8}; kw...) = save_file(s, name, IOBuffer(Vector{UInt8}(data)); kw...)
"Upload a file: files/upload, or above 4 MiB an upload session (start, append_v2, finish)."
function save_file(s::DropboxStorage, name::AbstractString, data::Union{UploadedFile,IO}; max_length = nothing)
    name2 = s3_name(name)
    isempty(name2) && (name2 = "file")
    name2 = s.write_mode == "overwrite" ? get_available_overwrite_name(name2, max_length) : get_available_name(s, name2; max_length = max_length)
    io = data isa UploadedFile ? (p = temporary_file_path(data); p === nothing ? IOBuffer(read(data)) : open(p)) : data
    commit = Dict("path" => dropbox_path(s, name2), "mode" => s.write_mode, "autorename" => false, "mute" => true)
    try
        head = read(io, DROPBOX_CHUNK_SIZE)
        if eof(io)
            dropbox_check(dropbox_call(s, "files/upload", commit; content = true, body = head), "upload of $(repr(name2))")
            return name2
        end
        r = dropbox_check(dropbox_call(s, "files/upload_session/start", Dict("close" => false); content = true, body = head), "upload of $(repr(name2))")
        sid = string(JSON.parse(String(copy(r.body)))["session_id"])
        off = length(head)
        while true
            chunk = read(io, DROPBOX_CHUNK_SIZE)
            if eof(io)
                dropbox_check(dropbox_call(s, "files/upload_session/finish", Dict("cursor" => Dict("session_id" => sid, "offset" => off), "commit" => commit);
                                           content = true, body = chunk), "upload of $(repr(name2))")
                break
            end
            dropbox_check(dropbox_call(s, "files/upload_session/append_v2", Dict("cursor" => Dict("session_id" => sid, "offset" => off), "close" => false);
                                       content = true, body = chunk), "upload of $(repr(name2))")
            off += length(chunk)
        end
    finally
        data isa UploadedFile && close(io)
    end
    name2
end
function Base.read(s::DropboxStorage, name)
    r = dropbox_call(s, "files/download", Dict("path" => dropbox_path(s, name)); content = true)
    dropbox_not_found(r) && throw(SystemError("no file '$name' in $(s)", 2))
    dropbox_check(r, "download of $(repr(name))").body
end
function exists(s::DropboxStorage, name)
    r = dropbox_call(s, "files/get_metadata", Dict("path" => dropbox_path(s, name)))
    dropbox_not_found(r) && return false
    dropbox_check(r, "lookup of $(repr(name))")
    true
end
Base.size(s::DropboxStorage, name) = Int(dropbox_metadata(s, name)["size"])
get_modified_time(s::DropboxStorage, name) = gcs_time(dropbox_metadata(s, name)["server_modified"])
function delete_file(s::DropboxStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    r = dropbox_call(s, "files/delete_v2", Dict("path" => dropbox_path(s, name)))
    dropbox_not_found(r) || dropbox_check(r, "delete of $(repr(name))")
    nothing
end
path(::DropboxStorage, name) = throw(ArgumentError("DropboxStorage files have no path on disk"))
"The folders and files in `dir` (files/list_folder and its continuations)."
function listdir(s::DropboxStorage, dir::AbstractString = "")
    dirs, files = String[], String[]
    r = dropbox_call(s, "files/list_folder", Dict("path" => dropbox_path(s, dir)))
    dropbox_not_found(r) && return (dirs, files)
    while true
        d = JSON.parse(String(copy(dropbox_check(r, "listing").body)))
        for e in d["entries"]
            push!(get(e, ".tag", "") == "folder" ? dirs : files, string(e["name"]))
        end
        get(d, "has_more", false) === true || break
        r = dropbox_call(s, "files/list_folder/continue", Dict("cursor" => d["cursor"]))
    end
    (sort!(dirs), sort!(files))
end
"A temporary link to the file (valid four hours), or `nothing` when Dropbox gives none, as django-storages."
function url(s::DropboxStorage, name)
    r = dropbox_call(s, "files/get_temporary_link", Dict("path" => dropbox_path(s, name)))
    200 <= r.status < 300 || return nothing
    string(JSON.parse(String(copy(r.body)))["link"])
end

# --- FTP ---------------------------------------------------------------------------------------------------------------

const FTP_SETTINGS = [:FTP_STORAGE_LOCATION => nothing, :FTP_STORAGE_ENCODING => "latin-1", :FTP_ALLOW_OVERWRITE => false]
declare_settings!(FTP_SETTINGS...)
ftp_setting(k) = get(settings, k, Dict(FTP_SETTINGS)[k])

"""
    FTPStorage(; location, base_url, encoding, allow_overwrite, tls_verify = true, tls_ca_file = nothing)

Files on an FTP server, as django-storages' FTPStorage: `location` (FTP_STORAGE_LOCATION,
"ftp://user:password@host:port/path"; "aftp://" for active mode; "ftps://" for explicit FTP over TLS), `base_url`
(MEDIA_URL: the files' URLs, served by something else), `encoding` (FTP_STORAGE_ENCODING, "latin-1": of the names on
the wire) and `allow_overwrite` (FTP_ALLOW_OVERWRITE, false). Each operation opens its own connection (binary mode,
passive unless active), so the storage can be used from several tasks at once. Missing directories are made on upload.

With "ftps://", as Python's ftplib.FTP_TLS: AUTH TLS before logging in, then PBSZ 0 and PROT P, so the data
connections are TLS too (passive mode; they resume the control connection's TLS session, which servers such as
vsftpd require). Unlike ftplib, the server's certificate is verified (against the system's roots, or `tls_ca_file`);
`tls_verify = false` skips that, as ftplib does.
"""
struct FTPStorage <: Storage
    host::String
    port::Int
    user::String
    passwd::String
    path::String
    active::Bool
    base_url::Union{Nothing,String}
    encoding::String
    allow_overwrite::Bool
    timeout::Float64
    secure::Bool
    tls_verify::Bool
    tls_ca_file::Union{Nothing,String}
end
Base.show(io::IO, s::FTPStorage) = print(io, "FTPStorage(\"", s.host, ":", s.port, "/", lstrip(s.path, '/'), "\")")
function FTPStorage(; location = ftp_setting(:FTP_STORAGE_LOCATION), base_url = nothing, encoding = ftp_setting(:FTP_STORAGE_ENCODING),
                    allow_overwrite = ftp_setting(:FTP_ALLOW_OVERWRITE), timeout = 30, tls_verify = true, tls_ca_file = nothing)
    location === nothing && throw(ImproperlyConfigured("You must set a location at instantiation or at settings.FTP_STORAGE_LOCATION."))
    m = match(r"^(?<scheme>.+)://(?<user>.+):(?<passwd>.+)@(?<host>.+):(?<port>\d+)/(?<path>.*)$", string(location))
    m === nothing && throw(ImproperlyConfigured("Improperly formatted location URL"))
    m[:scheme] in ("ftp", "aftp", "ftps") || throw(ImproperlyConfigured("Only ftp, aftp, ftps schemes supported"))
    lowercase(string(encoding)) in ("latin-1", "latin1", "iso-8859-1", "utf-8", "utf8") ||
        throw(ImproperlyConfigured("FTPStorage: encoding is latin-1 or utf-8"))
    FTPStorage(String(m[:host]), parse(Int, m[:port]), String(m[:user]), String(m[:passwd]), isempty(m[:path]) ? "/" : String(m[:path]), m[:scheme] == "aftp",
               base_url === nothing ? nothing : string(base_url), lowercase(string(encoding)), allow_overwrite === true, Float64(timeout),
               m[:scheme] == "ftps", tls_verify === true, tls_ca_file === nothing ? nothing : string(tls_ca_file))
end
allows_overwrite(s::FTPStorage) = s.allow_overwrite

"An FTP control connection: the socket (TLS after AUTH TLS), the TCP connection under it, and the TLS settings (FTPS)."
mutable struct FTPConnection
    sock::IO
    tcp::TCP.Conn
    storage::FTPStorage
    tls::Union{Nothing,TLS.Config}
end
"Text as the server's encoding: latin-1 (characters past U+00FF refused) or UTF-8."
function ftp_encode(s::FTPStorage, t::AbstractString)
    s.encoding in ("utf-8", "utf8") && return Vector{UInt8}(codeunits(t))
    all(c -> UInt32(c) <= 0xff, t) || throw(ArgumentError("FTPStorage: $(repr(t)) can't be sent as latin-1 (FTP_STORAGE_ENCODING)"))
    UInt8[UInt8(UInt32(c)) for c in t]
end
ftp_decode(s::FTPStorage, b::AbstractVector{UInt8}) = s.encoding in ("utf-8", "utf8") ? String(copy(b)) : String(Char.(b))
"Read a reply: (code, text), a multi-line one whole."
function ftp_reply(c::FTPConnection)
    line = ftp_decode(c.storage, codeunits(readline(c.sock)))
    length(line) >= 3 || throw(ErrorException("FTP: the connection closed (got $(repr(line)))"))
    code = line[1:3]
    lines = [line]
    if length(line) >= 4 && line[4] == '-'
        while true
            l = ftp_decode(c.storage, codeunits(readline(c.sock)))
            push!(lines, l)
            (startswith(l, code * " ") || (eof(c.sock) && isempty(l))) && break
        end
    end
    parse(Int, code), join(lines, "\n")
end
function ftp_cmd(c::FTPConnection, cmd::AbstractString)
    write(c.sock, vcat(ftp_encode(c.storage, cmd), UInt8['\r', '\n']))
    ftp_reply(c)
end
"A command that must succeed: the reply, or an error (a SystemError for 550, which is \"no such file\")."
function ftp_ok(c::FTPConnection, cmd, what = cmd)
    code, text = ftp_cmd(c, cmd)
    code < 400 && return code, text
    code == 550 && throw(SystemError("FTP $what: $text", 2))
    throw(ErrorException("FTP $what failed: $text"))
end
ftp_hostport(host, port) = (occursin(':', host) ? "[$host]" : host) * ":$port"
"A TLS client connection over `tcp`, handshaken (FTPS: the control connection after AUTH TLS, and each data connection)."
function ftp_tls(c::FTPConnection, tcp)
    conn = TLS.client(tcp, c.tls)
    try
        TLS.handshake!(conn)
    catch
        close(tcp)
        rethrow()
    end
    conn
end
"""
Connect, log in, binary mode, and change to the storage's path; then `f(connection)`, and QUIT. With FTPS: AUTH TLS
first (ftplib's FTP_TLS.login), then PBSZ 0 and PROT P after logging in (prot_p).
"""
function ftp_session(f, s::FTPStorage)
    tcp = TCP.connect(ftp_hostport(s.host, s.port))
    tls = !s.secure ? nothing :
          TLS.Config(; server_name = s.host, verify_peer = s.tls_verify, ca_file = s.tls_ca_file,
                     handshake_timeout_ns = round(Int64, s.timeout * 1e9))
    c = FTPConnection(tcp, tcp, s, tls)
    try
        code, text = ftp_reply(c)
        code == 220 || throw(ErrorException("FTP: the server greeted with $text"))
        if s.secure
            code, text = ftp_cmd(c, "AUTH TLS")
            code == 234 || throw(ErrorException("FTP: the server refused AUTH TLS: $text"))
            c.sock = ftp_tls(c, tcp)
        end
        code, text = ftp_cmd(c, "USER " * s.user)
        code == 331 && ((code, text) = ftp_cmd(c, "PASS " * s.passwd))
        code == 230 || throw(ErrorException("FTP: login refused: $text"))
        if s.secure
            ftp_ok(c, "PBSZ 0")
            ftp_ok(c, "PROT P")
        end
        ftp_ok(c, "TYPE I")
        s.path in ("", "/") || ftp_ok(c, "CWD " * s.path, "change to $(s.path)")
        r = f(c)
        try ftp_cmd(c, "QUIT") catch end
        r
    finally
        try close(c.sock) catch end
        c.sock === tcp || try close(tcp) catch end
    end
end
"Run a data command (`cmd`): `f(data_socket)` reads or writes; passive (PASV) or active (PORT) as configured."
function ftp_data(f, c::FTPConnection, cmd)
    s = c.storage
    started(code, text) = code in (125, 150) || (code == 550 ? throw(SystemError("FTP $cmd: $text", 2)) : throw(ErrorException("FTP $cmd failed: $text")))
    if s.active
        la = TCP.local_addr(c.tcp)
        la isa TCP.SocketAddrV4 || throw(ErrorException("FTP: active mode (PORT) needs IPv4"))
        srv = TCP.listen(TCP.SocketAddrV4(la.ip, 0))
        try
            port = Int(TCP.addr(srv).port)
            ftp_ok(c, "PORT " * join(Int.(la.ip), ",") * "," * string(port ÷ 256) * "," * string(port % 256))
            started(ftp_cmd(c, cmd)...)
            d = TCP.accept(srv)
            d = c.tls === nothing ? d : ftp_tls(c, d)
            try f(d) finally close(d) end
        finally
            close(srv)
        end
    else
        code, text = ftp_cmd(c, "PASV")
        code == 227 || throw(ErrorException("FTP PASV failed: $text"))
        m = match(r"(\d+),(\d+),(\d+),(\d+),(\d+),(\d+)", text)
        host = m[1] * "." * m[2] * "." * m[3] * "." * m[4]
        host == "0.0.0.0" && (host = s.host)
        d = TCP.connect(ftp_hostport(host, parse(Int, m[5]) * 256 + parse(Int, m[6])))
        try
            started(ftp_cmd(c, cmd)...)
            # (TLS on the data connection once the server has answered: it starts its side then, as ftplib's ntransfercmd)
            c.tls === nothing || (d = ftp_tls(c, d))
            f(d)
        finally
            close(d)
        end
    end
    code, text = ftp_reply(c)
    code in (226, 250) || throw(ErrorException("FTP $cmd failed: $text"))
    nothing
end
ftp_split(name) = (n = s3_name(name); i = findlast('/', n); i === nothing ? ("", n) : (n[1:i-1], n[i+1:end]))

save_file(s::FTPStorage, name::AbstractString, data::Union{UploadedFile,IO,AbstractString}; kw...) = save_file(s, name, stored_bytes(data); kw...)
"Upload a file (STOR), making its directories first (MKD)."
function save_file(s::FTPStorage, name::AbstractString, data::AbstractVector{UInt8}; max_length = nothing)
    name2 = s3_name(name)
    isempty(name2) && (name2 = "file")
    name2 = s.allow_overwrite ? get_available_overwrite_name(name2, max_length) : get_available_name(s, name2; max_length = max_length)
    dir, base = ftp_split(name2)
    ftp_session(s) do c
        for p in split(dir, '/'; keepempty = false)
            code, _ = ftp_cmd(c, "CWD " * p)
            if code >= 400
                ftp_ok(c, "MKD " * p, "making the directory $(repr(p))")
                ftp_ok(c, "CWD " * p)
            end
        end
        ftp_data(d -> write(d, data), c, "STOR " * base)
    end
    name2
end
function Base.read(s::FTPStorage, name)
    dir, base = ftp_split(name)
    ftp_session(s) do c
        isempty(dir) || ftp_ok(c, "CWD " * dir, "read of $(repr(name))")
        out = UInt8[]
        ftp_data(d -> append!(out, read(d)), c, "RETR " * base)
        out
    end
end
"Names in a directory (NLST), or none if it isn't there."
function ftp_nlst(c::FTPConnection, dir)
    out = UInt8[]
    try
        ftp_data(d -> append!(out, read(d)), c, isempty(dir) ? "NLST" : "NLST " * dir)
    catch e
        e isa SystemError && return String[]
        rethrow()
    end
    [basename(rstrip(l, '\r')) for l in split(ftp_decode(c.storage, out), '\n') if !isempty(strip(l))]
end
function exists(s::FTPStorage, name)
    dir, base = ftp_split(name)
    isempty(base) && return true
    ftp_session(c -> base in ftp_nlst(c, dir), s)
end
"The directories and files in `dir`, from a Unix-style LIST, as django-storages reads it (symbolic links left out)."
function listdir(s::FTPStorage, dir::AbstractString = "")
    d = s3_name(dir)
    out = UInt8[]
    try
        ftp_session(c -> ftp_data(x -> append!(out, read(x)), c, isempty(d) ? "LIST" : "LIST " * d), s)
    catch e
        e isa SystemError && return (String[], String[])
        rethrow()
    end
    dirs, files = String[], String[]
    for line in split(ftp_decode(s, out), '\n')
        w = split(strip(line))
        (length(w) < 6 || w[end-1] == "->") && continue
        w[1][1] == 'd' ? push!(dirs, w[end]) : w[1][1] == '-' ? push!(files, w[end]) : nothing
    end
    (sort!(dirs), sort!(files))
end
function Base.size(s::FTPStorage, name)
    n = s3_name(name)
    ftp_session(s) do c
        code, text = ftp_ok(c, "SIZE " * n, "size of $(repr(name))")
        parse(Int, split(text)[2])
    end
end
function get_modified_time(s::FTPStorage, name)
    n = s3_name(name)
    ftp_session(s) do c
        _, text = ftp_ok(c, "MDTM " * n, "modified time of $(repr(name))")
        storage_time(Dates.datetime2unix(DateTime(split(text)[2][1:14], dateformat"yyyymmddHHMMSS")))
    end
end
function delete_file(s::FTPStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    try
        ftp_session(c -> ftp_ok(c, "DELE " * s3_name(name), "delete of $(repr(name))"), s)
    catch e
        e isa SystemError || rethrow()                  # (550: already gone)
    end
    nothing
end
path(::FTPStorage, name) = throw(ArgumentError("FTPStorage files have no path on disk"))
function url(s::FTPStorage, name)
    base = something(s.base_url, get(settings, :MEDIA_URL, nothing), Some(nothing))
    base === nothing && throw(ArgumentError("This file is not accessible via a URL."))
    storage_url(string(base), name)
end
