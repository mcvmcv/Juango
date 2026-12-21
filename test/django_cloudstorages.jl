# Azure Blob Storage and Google Cloud Storage (django-storages' AzureStorage and GoogleCloudStorage, #590), each against a
# small fake of its REST API served by with_live_server that checks every request's credentials: Azure's Shared Key
# signatures (recomputed here from the documented string to sign) and SAS URLs; Google's service-account JWT, its
# bearer tokens and V4 signed URLs (verified with the key's public half).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
import Sockets

# --- a small Azure Blob service ----------------------------------------------------------------------------------------
const AZF_ACCOUNT = "devstoreaccount1"
const AZF_KEY = "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw=="     # (Azurite's well-known key)
const AZF_BLOBS = Dict{String,Tuple{Vector{UInt8},Dict{String,String},DateTime}}()
const AZF_BLOCKS = Dict{String,Vector{UInt8}}()
const AZF_LOG = Any[]
const AZF_LOCK = ReentrantLock()
# (the string to sign, as the Azure docs and the Python SDK's SharedKeyCredentialPolicy write it)
function azf_expected_signature(req)
    h(n) = something(Juango.header(req, n), "")
    std = [h("content-encoding"), h("content-language"), h("content-length") == "0" ? "" : h("content-length"), h("content-md5"),
           h("content-type"), h("date"), h("if-modified-since"), h("if-match"), h("if-none-match"), h("if-unmodified-since"), h("range")]
    ms = sort([(lowercase(String(k)), strip(String(v))) for (k, v) in req.headers if startswith(lowercase(String(k)), "x-ms-")])
    qs = sort([(lowercase(string(k)), string(v)) for (k, v) in pairs(req.GET)])
    sts = req.method * "\n" * join(std .* "\n") * join(k * ":" * v * "\n" for (k, v) in ms) * "/" * AZF_ACCOUNT * Juango.s3_uriencode(req.path; path = true) *
          join("\n" * k * ":" * v for (k, v) in qs)
    Juango.base64encode(Juango.SHA.hmac_sha256(Juango.base64decode(AZF_KEY), Vector{UInt8}(codeunits(sts))))
end
# (#594: the user delegation key the fake hands out, and the requests for it)
const AZF_UDK = "M2VjcmV0LWRlbGVnYXRpb24ta2V5LTMyLWJ5dGVzIQ=="
const AZF_UDK_LOG = Any[]
function azf_sas_ok(req, container, blob)
    g(k) = get(req.GET, k, "")
    sts = join([g("sp"), g("st"), g("se"), "/blob/$AZF_ACCOUNT/$container/$blob", g("si"), g("sip"), g("spr"), g("sv"), g("sr"), "", "",
                g("rscc"), g("rscd"), g("rsce"), g("rscl"), g("rsct")], "\n")
    want = Juango.base64encode(Juango.SHA.hmac_sha256(Juango.base64decode(AZF_KEY), Vector{UInt8}(codeunits(sts))))
    if haskey(req.GET, "skoid")       # (#594: a user delegation SAS, Azure's documented string to sign for 2020-12-06 and later)
        g("sv") >= "2020-12-06" && g("sv") < "2025-07-05" || return false
        sts = join([g("sp"), g("st"), g("se"), "/blob/$AZF_ACCOUNT/$container/$blob", g("skoid"), g("sktid"), g("skt"), g("ske"), g("sks"), g("skv"),
                    g("saoid"), g("suoid"), g("scid"), g("sip"), g("spr"), g("sv"), g("sr"), "", g("ses"),
                    g("rscc"), g("rscd"), g("rsce"), g("rscl"), g("rsct")], "\n")
        want = Juango.base64encode(Juango.SHA.hmac_sha256(Juango.base64decode(AZF_UDK), Vector{UInt8}(codeunits(sts))))
    end
    want == g("sig") && DateTime(g("se"), dateformat"yyyy-mm-dd\THH:MM:SS\Z") > Dates.now(Dates.UTC) && occursin('r', g("sp"))
end
function azf_error(status, code)
    HttpResponse("<?xml version=\"1.0\" encoding=\"utf-8\"?><Error><Code>$code</Code><Message>$code\nRequestId:x</Message></Error>"; status = status,
                 content_type = "application/xml")
end
function fake_azure(req; rest = "")
    parts = split(rest, '/'; limit = 3)
    parts[1] == AZF_ACCOUNT || return azf_error(400, "InvalidUri")
    container = length(parts) >= 2 ? String(parts[2]) : ""
    blob = length(parts) >= 3 ? String(parts[3]) : ""
    if haskey(req.GET, "sig")                                     # (a SAS URL)
        (req.method == "GET" && azf_sas_ok(req, container, blob)) || return azf_error(403, "AuthenticationFailed")
    elseif get(req.GET, "sv", "") == "account-sas"                # (the storage's own sas_token)
        get(req.GET, "sig", get(req.GET, "ss", "")) == "b" || return azf_error(403, "AuthenticationFailed")
    else
        auth = something(Juango.header(req, "authorization"), "")
        if startswith(auth, "Bearer ")
            auth == "Bearer aad-token" || return azf_error(403, "InvalidAuthenticationInfo")
        else
            auth == "SharedKey $AZF_ACCOUNT:" * azf_expected_signature(req) || return azf_error(403, "AuthenticationFailed")
        end
        Juango.header(req, "x-ms-version") === nothing && return azf_error(400, "MissingRequiredHeader")
    end
    if req.method == "POST" && isempty(container) && get(req.GET, "comp", "") == "userdelegationkey"   # (#594: Get User Delegation Key)
        get(req.GET, "restype", "") == "service" && startswith(something(Juango.header(req, "authorization"), ""), "Bearer ") ||
            return azf_error(403, "AuthenticationFailed")
        b = String(copy(req.body))
        st, ex = match(r"<Start>(.*?)</Start>", b)[1], match(r"<Expiry>(.*?)</Expiry>", b)[1]
        push!(AZF_UDK_LOG, (st, ex))
        return HttpResponse("<?xml version=\"1.0\" encoding=\"utf-8\"?><UserDelegationKey><SignedOid>6d0d7f4a-1b2c-4d5e-8f90-123456789abc</SignedOid>" *
                            "<SignedTid>72f988bf-86f1-41af-91ab-2d7cd011db47</SignedTid><SignedStart>$st</SignedStart><SignedExpiry>$ex</SignedExpiry>" *
                            "<SignedService>b</SignedService><SignedVersion>2021-08-06</SignedVersion><Value>$AZF_UDK</Value></UserDelegationKey>";
                            content_type = "application/xml")
    end
    push!(AZF_LOG, (req.method, container, blob, Dict(String(k) => String(v) for (k, v) in req.headers if startswith(lowercase(String(k)), "x-ms-") ||
                                                    lowercase(String(k)) == "if-none-match"), Dict(string(k) => string(v) for (k, v) in pairs(req.GET))))
    key = container * "/" * blob
    lock(AZF_LOCK) do
        if isempty(blob) && req.method == "GET" && get(req.GET, "comp", "") == "list"
            prefix, delim = get(req.GET, "prefix", ""), get(req.GET, "delimiter", "")
            names = sort([k[length(container)+2:end] for k in keys(AZF_BLOBS) if startswith(k, container * "/") && startswith(k[length(container)+2:end], prefix)])
            blobs, prefixes = String[], Set{String}()
            for n in names
                r = n[length(prefix)+1:end]
                !isempty(delim) && occursin(delim, r) ? push!(prefixes, prefix * split(r, delim)[1] * delim) : push!(blobs, n)
            end
            # (two pages when there are more than 2 blobs: the marker is the next name)
            start = get(req.GET, "marker", "")
            blobs = filter(b -> isempty(start) || b >= start, blobs)
            nxt = length(blobs) > 2 ? blobs[3] : ""
            blobs = blobs[1:min(end, 2)]
            xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><EnumerationResults><Blobs>" *
                  join("<Blob><Name>$(Juango.escape_html(b))</Name><Properties><Content-Length>$(length(AZF_BLOBS[container * "/" * b][1]))</Content-Length></Properties></Blob>" for b in blobs) *
                  (isempty(start) ? join("<BlobPrefix><Name>$(Juango.escape_html(p))</Name></BlobPrefix>" for p in sort(collect(prefixes))) : "") *
                  "</Blobs><NextMarker>$(Juango.escape_html(nxt))</NextMarker></EnumerationResults>"
            return HttpResponse(xml; content_type = "application/xml")
        end
        if req.method == "PUT" && get(req.GET, "comp", "") == "block"
            AZF_BLOCKS[key * "#" * req.GET["blockid"]] = copy(req.body)
            return HttpResponse(""; status = 201)
        elseif req.method == "PUT" && get(req.GET, "comp", "") == "blocklist"
            ids = [m[1] for m in eachmatch(r"<Latest>(.*?)</Latest>", String(copy(req.body)))]
            all(id -> haskey(AZF_BLOCKS, key * "#" * id), ids) || return azf_error(400, "InvalidBlockList")
            AZF_BLOBS[key] = (reduce(vcat, [pop!(AZF_BLOCKS, key * "#" * id) for id in ids]),
                              Dict(String(k) => String(v) for (k, v) in req.headers), Dates.now(Dates.UTC))
            return HttpResponse(""; status = 201)
        elseif req.method == "PUT"
            Juango.header(req, "x-ms-blob-type") == "BlockBlob" || return azf_error(400, "MissingRequiredHeader")
            Juango.header(req, "if-none-match") == "*" && haskey(AZF_BLOBS, key) && return azf_error(409, "BlobAlreadyExists")
            AZF_BLOBS[key] = (copy(req.body), Dict(String(k) => String(v) for (k, v) in req.headers), Dates.now(Dates.UTC))
            return HttpResponse(""; status = 201)
        elseif req.method in ("GET", "HEAD")
            haskey(AZF_BLOBS, key) || return azf_error(404, "BlobNotFound")
            data, hs, t = AZF_BLOBS[key]
            r = HttpResponse(data; content_type = get(hs, "x-ms-blob-content-type", "application/octet-stream"))
            Juango.setheader!(r, "Last-Modified", Juango.s3_http_date(t))
            Juango.setheader!(r, "x-ms-creation-time", Juango.s3_http_date(t - Dates.Hour(1)))
            Juango.setheader!(r, "Content-Length", string(length(data)))
            haskey(req.GET, "rscd") && Juango.setheader!(r, "Content-Disposition", req.GET["rscd"])
            return r
        elseif req.method == "DELETE"
            haskey(AZF_BLOBS, key) || return azf_error(404, "BlobNotFound")
            delete!(AZF_BLOBS, key)
            return HttpResponse(""; status = 202)
        end
        azf_error(405, "UnsupportedHttpVerb")
    end
end

@testset "django-storages: AzureStorage (#590)" begin
    # --- configuration ---
    @test_throws Juango.ImproperlyConfigured Juango.AzureStorage(; account_name = "a", azure_container = nothing, account_key = AZF_KEY)
    @test_throws Juango.ImproperlyConfigured Juango.AzureStorage(; account_name = nothing, azure_container = "c", account_key = AZF_KEY)
    @test_throws Juango.ImproperlyConfigured Juango.AzureStorage(; account_name = "a", azure_container = "c", account_key = nothing)
    override_settings(AZURE_ACCOUNT_NAME = "myaccount", AZURE_ACCOUNT_KEY = AZF_KEY, AZURE_CONTAINER = "media", AZURE_LOCATION = "/site/",
                      AZURE_CUSTOM_DOMAIN = "cdn.example.com") do
        st = Juango.AzureStorage()
        @test st.endpoint == "https://myaccount.blob.core.windows.net" && st.location == "site" && !st.overwrite_files
        @test Juango.url(st, "a b.png") == "https://cdn.example.com/media/site/a%20b.png"
    end
    cs = Juango.AzureStorage(; connection_string = "DefaultEndpointsProtocol=https;AccountName=acc;AccountKey=$AZF_KEY;EndpointSuffix=core.chinacloudapi.cn",
                             azure_container = "c")
    @test cs.account_name == "acc" && cs.endpoint == "https://acc.blob.core.chinacloudapi.cn"
    @test Juango.AzureStorage(; account_name = "a", azure_container = "c", sas_token = "?sv=x&sig=y", azure_ssl = false).endpoint == "http://a.blob.core.windows.net"
    # (a SAS URL, as generate_blob_sas makes it: its fields in order, signed with the key)
    st = Juango.AzureStorage(; account_name = "myaccount", account_key = AZF_KEY, azure_container = "media", expiration_secs = 3600)
    u = Juango.url(st, "x/y.txt"; time = DateTime(2026, 1, 1))
    @test startswith(u, "https://myaccount.blob.core.windows.net/media/x/y.txt?se=2026-01-01T01%3A00%3A00Z&sp=r&sv=2021-08-06&sr=b&sig=")
    sts = "r\n\n2026-01-01T01:00:00Z\n/blob/myaccount/media/x/y.txt\n\n\n\n2021-08-06\nb\n\n\n\n\n\n\n"
    @test endswith(u, "sig=" * Juango.s3_uriencode(Juango.base64encode(Juango.SHA.hmac_sha256(Juango.base64decode(AZF_KEY), Vector{UInt8}(codeunits(sts))))))
    @test occursin("rscd=attachment", Juango.url(st, "x/y.txt"; parameters = Dict(:content_disposition => "attachment")))

    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE, :DATA_UPLOAD_MAX_MEMORY_SIZE, :DATA_UPLOAD_MAX_NUMBER_FIELDS))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_azure)], MIDDLEWARE = Any[], DATA_UPLOAD_MAX_MEMORY_SIZE = nothing, DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)
        with_live_server(static = false) do srv
            conn = "DefaultEndpointsProtocol=http;AccountName=$AZF_ACCOUNT;AccountKey=$AZF_KEY;BlobEndpoint=$(srv.url)/$AZF_ACCOUNT;"
            st = Juango.AzureStorage(; connection_string = conn, azure_container = "media", cache_control = "max-age=60",
                                     object_parameters = Dict("content_language" => "en"))
            @test Juango.save_file(st, "docs/hello world.txt", "hello") == "docs/hello world.txt"
            _, _, blob, hs, _ = AZF_LOG[end]
            @test blob == "docs/hello world.txt" && hs["x-ms-blob-content-type"] == "text/plain; charset=utf-8" &&
                  hs["x-ms-blob-cache-control"] == "max-age=60" && hs["x-ms-blob-content-language"] == "en" && hs["if-none-match"] == "*"
            @test String(read(st, "docs/hello world.txt")) == "hello" && size(st, "docs/hello world.txt") == 5
            @test Juango.exists(st, "docs/hello world.txt") && !Juango.exists(st, "nope.txt") && Juango.exists(st, "")
            @test Juango.get_modified_time(st, "docs/hello world.txt") isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
            @test Juango.get_created_time(st, "docs/hello world.txt") < Juango.get_modified_time(st, "docs/hello world.txt")
            @test_throws SystemError read(st, "missing.txt")
            # (overwrite_files = false, the default: a taken name gets another)
            n = Juango.save_file(st, "docs/hello world.txt", "again")
            @test n != "docs/hello world.txt" && startswith(n, "docs/hello world_") && String(read(st, "docs/hello world.txt")) == "hello"
            ow = Juango.AzureStorage(; connection_string = conn, azure_container = "media", overwrite_files = true)
            @test Juango.save_file(ow, "docs/hello world.txt", "over") == "docs/hello world.txt" && String(read(st, "docs/hello world.txt")) == "over"
            @test !haskey(AZF_LOG[end][4], "if-none-match")
            # listdir (two pages of blobs) and delete
            Juango.save_file(ow, "docs/sub/deep.bin", UInt8[1, 2])
            Juango.save_file(ow, "docs/z.css", "z")
            dirs, files = Juango.listdir(st, "docs")
            @test dirs == ["sub"] && files == sort(["hello world.txt", basename(n), "z.css"])
            @test Juango.listdir(st) == (["docs"], String[])
            Juango.delete_file(st, "docs/z.css")
            @test !Juango.exists(st, "docs/z.css")
            Juango.delete_file(st, "docs/z.css")
            @test_throws ArgumentError Juango.delete_file(st, "")
            # SAS URLs that the service accepts (or refuses when tampered with); plain without expiration_secs
            sas = Juango.AzureStorage(; connection_string = conn, azure_container = "media", expiration_secs = 600)
            u = Juango.url(sas, "docs/hello world.txt")
            @test startswith(u, srv.url * "/$AZF_ACCOUNT/media/docs/hello%20world.txt?se=")
            r = Juango.HTTP.get(u; status_exception = false)
            @test r.status == 200 && String(r.body) == "over"
            @test Juango.HTTP.get(replace(u, r"sp=r" => "sp=rw"); status_exception = false).status == 403
            r = Juango.HTTP.get(Juango.url(sas, "docs/hello world.txt"; parameters = Dict("content_disposition" => "attachment; filename=h.txt")); status_exception = false)
            @test r.status == 200 && Juango.HTTP.header(r, "Content-Disposition") == "attachment; filename=h.txt"
            @test Juango.url(st, "docs/a.txt") == srv.url * "/$AZF_ACCOUNT/media/docs/a.txt"
            # a location, blocks (uploaded upload_max_conn at a time), a wrong key, a token credential, a SAS token
            big = rand(UInt8, 300_005)
            bl = Juango.AzureStorage(; connection_string = conn, azure_container = "media", location = "site", max_single_put_size = 100_000,
                                     max_block_size = 64 * 1024, upload_max_conn = 3)
            empty!(AZF_LOG)
            @test Juango.save_file(bl, "big.bin", IOBuffer(big)) == "big.bin"
            @test count(l -> get(l[5], "comp", "") == "block", AZF_LOG) == 5 && get(AZF_LOG[end][5], "comp", "") == "blocklist"
            @test AZF_BLOBS["media/site/big.bin"][1] == big && read(bl, "big.bin") == big
            @test AZF_BLOBS["media/site/big.bin"][2]["x-ms-blob-content-type"] == "application/octet-stream"
            @test Juango.listdir(bl) == (String[], ["big.bin"])
            bad = Juango.AzureStorage(; connection_string = conn, azure_container = "media", account_key = Juango.base64encode(rand(UInt8, 64)))
            err = try Juango.save_file(bad, "x.txt", "x") catch e; e end
            @test err isa ErrorException && occursin("HTTP 403", err.msg)
            err = try Juango.save_file(Juango.AzureStorage(; connection_string = conn, azure_container = "media", overwrite_files = true,
                                                            account_key = Juango.base64encode(rand(UInt8, 64))), "x.txt", "x") catch e; e end
            @test err isa ErrorException && occursin("HTTP 403 AuthenticationFailed", err.msg)
            tc = Juango.AzureStorage(; account_name = AZF_ACCOUNT, azure_container = "media", token_credential = () -> "aad-token",
                                     connection_string = "BlobEndpoint=$(srv.url)/$AZF_ACCOUNT")
            @test Juango.save_file(tc, "tok.txt", "t") == "tok.txt" && String(read(tc, "tok.txt")) == "t"
            # (#594: test_url_expire_user_delegation_key: with a token_credential, url is a user delegation SAS URL; the
            #  key (7 days) is asked for once and kept, and again when a URL would outlive it)
            empty!(AZF_UDK_LOG)
            u1 = Juango.url(tc, "tok.txt"; expire = 100, time = Dates.now(Dates.UTC))
            @test occursin("skoid=6d0d7f4a-1b2c-4d5e-8f90-123456789abc", u1) && occursin("skv=2021-08-06", u1) && occursin("sv=2021-08-06", u1)
            @test String(Juango.HTTP.get(u1).body) == "t"
            Juango.url(tc, "tok.txt"; expire = 3600, mode = "w")
            @test length(AZF_UDK_LOG) == 1
            k1 = AZF_UDK_LOG[1]
            @test DateTime(k1[2], dateformat"yyyy-mm-dd\THH:MM:SS\Z") - DateTime(k1[1], dateformat"yyyy-mm-dd\THH:MM:SS\Z") == Dates.Day(7)
            Juango.url(tc, "tok.txt"; expire = 8 * 86400)
            @test length(AZF_UDK_LOG) == 2
            tampered = replace(u1, "sp=r" => "sp=rw")
            @test Juango.HTTP.get(tampered; status_exception = false).status == 403
            sv = Juango.AzureStorage(; account_name = AZF_ACCOUNT, azure_container = "media", sas_token = "?sv=account-sas&ss=b",
                                     connection_string = "BlobEndpoint=$(srv.url)/$AZF_ACCOUNT")
            @test String(read(sv, "tok.txt")) == "t" && endswith(Juango.url(sv, "tok.txt"), "/media/tok.txt?sv=account-sas&ss=b")
            # STORAGES with :azure
            override_settings(STORAGES = Dict("default" => Dict(:BACKEND => :azure, :OPTIONS => Dict(:connection_string => conn, :azure_container => "media")))) do
                ds = Juango.default_storage()
                @test ds isa Juango.AzureStorage && String(read(ds, Juango.save_file(ds, "via/default.txt", "d"))) == "d"
            end
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE], DATA_UPLOAD_MAX_MEMORY_SIZE = old[:DATA_UPLOAD_MAX_MEMORY_SIZE],
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = old[:DATA_UPLOAD_MAX_NUMBER_FIELDS])
        empty!(AZF_BLOBS)
    end
end

# --- a small Google Cloud Storage (JSON API), its OAuth token endpoint, IAM signBlob and the metadata server -----------
const GCSF_KEY = """
-----BEGIN PRIVATE KEY-----
MIICdwIBADANBgkqhkiG9w0BAQEFAASCAmEwggJdAgEAAoGBAOIhNHcqZXQe5S+K
ltSpIF4qLvMnqROV0vLuz8wEDKvBYbur7A1F4UTnQiq2uukW7ci0IkoZNL700/3+
RPujRU0jEE2YR2Ym5j7Dd7X2eYRgaBs1JugfJic7HPZoGPZuGSAhPLcxJsJlnCnp
DBwPKmgMqznySZhujILg4lQ7xH7vAgMBAAECgYA/v/S2k7E+Z2ddW8jh8zw4z9Ok
oU29Q8PQ0Rqr/YhE86PF8NX/d+/mKPwyZomTJO+sYXw5P5nrK8KIHKL9/i2O5eU+
f65x7NTVnP95uNy4E4VScsKkCSARyYHEdEfLIxvUCecIfvE7+f8m6Fxqo89jLT4x
J63rvk//TfGMYPIFgQJBAPKId2GFOEBX1AncP4EjHh831mcLi/gBafXYsM0awwtb
QInMQszdgibgiE550ApGk1rSMfO05AlW5fI0M2tHvd8CQQDur5HdPKR2AkXmCqjV
Wie74FI3ZV3fz/Ty+CYKjnm7p6kWJlIOsEw6JRbUqhZdwsHXknG3UcLpuuIvPIik
nUDxAkEAxl9gZd91Fwu/XyFKv/FdXeNp9na3UW62oGNQmTJefhdxPkRYDwDOx8W3
N5ji1MTNGef6+37lVc5B3k1cEU9ouQJBAOS122FREI37k5rgr/LwVo6SXnWybgde
L2r6GQmYiFEmUMFmqs5kZEZ676uL566kRjYYn1p3v/tTFhUJPi3ueSECQDtfZMmX
bpLZd3OSDEt/Rg+xa8uUuzi53sAipPjRn0kY715IuYA07jdYzVG+NBdQ290/53Eo
sQwUD2Xo97AeWds=
-----END PRIVATE KEY-----
"""
const GCSF_EMAIL = "juango@test-project.iam.gserviceaccount.com"
const GCSF_OBJS = Dict{String,Tuple{Vector{UInt8},Dict{String,Any},DateTime}}()
const GCSF_SESSIONS = Dict{String,Tuple{Vector{UInt8},Dict{String,Any},Union{Nothing,String}}}()
const GCSF_LOG = Any[]
gcsf_n() = Juango.rsa_private_key(GCSF_KEY)[1]
gcsf_json(d; status = 200) = (r = HttpResponse(Juango.JSON.json(d); status = status, content_type = "application/json"); r)
gcsf_err(status, msg) = gcsf_json(Dict("error" => Dict("code" => status, "message" => msg)); status = status)
function gcsf_meta(bucket, name)
    data, meta, t = GCSF_OBJS[bucket * "/" * name]
    merge(Dict{String,Any}("name" => name, "bucket" => bucket, "size" => string(length(data)), "updated" => Dates.format(t, dateformat"yyyy-mm-dd\THH:MM:SS.sss") * "Z",
                           "timeCreated" => Dates.format(t - Dates.Hour(1), dateformat"yyyy-mm-dd\THH:MM:SS.sss") * "Z"), meta)
end
function fake_gcs(req; rest = "")
    host = something(Juango.header(req, "host"), "")
    # the metadata server
    if startswith(rest, "computeMetadata/")
        Juango.header(req, "metadata-flavor") == "Google" || return HttpResponse(""; status = 403)
        push!(GCSF_LOG, (:metadata, rest))
        endswith(rest, "/token") && return gcsf_json(Dict("access_token" => "meta-token", "expires_in" => 3599, "token_type" => "Bearer"))
        endswith(rest, "/email") && return HttpResponse(GCSF_EMAIL)
        return HttpResponse(""; status = 404)
    end
    # the token endpoint: a service account's RS256 JWT, or a user's refresh token
    if rest == "gcs/token"
        f = Dict(Juango.parse_querystring(String(copy(req.body))))
        if get(f, "grant_type", "") == "refresh_token"
            push!(GCSF_LOG, (:refresh, f["refresh_token"]))
            return (f["refresh_token"], f["client_id"], f["client_secret"]) == ("rt", "cid", "csecret") ?
                   gcsf_json(Dict("access_token" => "user-token", "expires_in" => 3600)) : gcsf_err(400, "invalid_grant")
        end
        get(f, "grant_type", "") == "urn:ietf:params:oauth:grant-type:jwt-bearer" || return gcsf_err(400, "unsupported_grant_type")
        h, c, sg = split(f["assertion"], '.')
        Juango.rs256_verify(gcsf_n(), big(65537), h * "." * c, Juango.urlsafe_base64_decode(sg)) || return gcsf_err(400, "invalid_grant: bad signature")
        claims = Juango.JSON.parse(String(Juango.urlsafe_base64_decode(c)))
        push!(GCSF_LOG, (:jwt, claims))
        (claims["iss"] == GCSF_EMAIL && claims["aud"] == "http://$host/gcs/token" && claims["exp"] > time()) || return gcsf_err(400, "invalid_grant")
        return gcsf_json(Dict("access_token" => "sa-token", "expires_in" => 3600, "token_type" => "Bearer"))
    end
    # a V4 signed URL (on the bucket-bound hostname: the path is the object)
    if haskey(req.GET, "X-Goog-Signature")
        q = sort([(string(k), string(v)) for (k, v) in pairs(req.GET) if k != "X-Goog-Signature"])
        cq = join((Juango.s3_uriencode(k) * "=" * Juango.s3_uriencode(v) for (k, v) in q), "&")
        creq = join([req.method, Juango.s3_uriencode(req.path; path = true), cq, "host:" * host * "\n", "host", "UNSIGNED-PAYLOAD"], "\n")
        sts = join(["GOOG4-RSA-SHA256", req.GET["X-Goog-Date"], join(split(req.GET["X-Goog-Credential"], '/')[2:end], "/"),
                    bytes2hex(Juango.SHA.sha256(creq))], "\n")
        Juango.rs256_verify(gcsf_n(), big(65537), sts, hex2bytes(req.GET["X-Goog-Signature"])) || return HttpResponse("SignatureDoesNotMatch"; status = 403)
        t = DateTime(req.GET["X-Goog-Date"], dateformat"yyyymmdd\THHMMSS\Z")
        Dates.now(Dates.UTC) > t + Dates.Second(parse(Int, req.GET["X-Goog-Expires"])) && return HttpResponse("ExpiredToken"; status = 400)
        haskey(GCSF_OBJS, "media/" * rest) || return HttpResponse("NoSuchKey"; status = 404)
        r = HttpResponse(GCSF_OBJS["media/" * rest][1])
        haskey(req.GET, "response-content-disposition") && Juango.setheader!(r, "Content-Disposition", req.GET["response-content-disposition"])
        return r
    end
    auth = something(Juango.header(req, "authorization"), "")
    tok = startswith(auth, "Bearer ") ? auth[8:end] : ""
    tok in ("sa-token", "user-token", "meta-token") || return gcsf_err(401, "Invalid Credentials")
    push!(GCSF_LOG, (req.method, rest, tok, Dict(string(k) => string(v) for (k, v) in pairs(req.GET))))
    if (m = match(r"^gcs/iam/v1/projects/-/serviceAccounts/(.+):signBlob$", rest)) !== nothing
        payload = Juango.base64decode(Juango.JSON.parse(String(copy(req.body)))["payload"])
        return gcsf_json(Dict("keyId" => "k", "signedBlob" => Juango.base64encode(Juango.rsa_sha256_sign(Juango.rsa_private_key(GCSF_KEY), payload))))
    end
    if (m = match(r"^gcs/upload/storage/v1/b/([^/]+)/o$", rest)) !== nothing
        bucket = m[1]
        if get(req.GET, "uploadType", "") == "multipart"
            b = match(r"boundary=(\S+)", something(Juango.header(req, "content-type"), ""))[1]
            body = Vector{UInt8}(req.body)
            bb, crlf2 = Vector{UInt8}(codeunits("--" * b)), Vector{UInt8}(codeunits("\r\n\r\n"))
            r1 = findfirst(bb, body)
            h1 = findnext(crlf2, body, last(r1))
            r2 = findnext(bb, body, last(h1))
            h2 = findnext(crlf2, body, last(r2))
            r3 = findnext(bb, body, last(h2))
            meta = Juango.JSON.parse(String(body[last(h1)+1:first(r2)-3]))
            data = body[last(h2)+1:first(r3)-3]
            haskey(req.GET, "predefinedAcl") && (meta["acl"] = req.GET["predefinedAcl"])
            GCSF_OBJS[bucket * "/" * meta["name"]] = (data, Dict{String,Any}(k => v for (k, v) in meta if k != "name"), Dates.now(Dates.UTC))
            return gcsf_json(gcsf_meta(bucket, meta["name"]))
        elseif get(req.GET, "uploadType", "") == "resumable"
            id = "s" * string(length(GCSF_SESSIONS) + 1)
            GCSF_SESSIONS[id] = (UInt8[], merge(Dict{String,Any}("bucket" => bucket), Juango.JSON.parse(String(copy(req.body)))), get(req.GET, "predefinedAcl", nothing))
            r = HttpResponse("")
            Juango.setheader!(r, "Location", "http://$host/gcs/resumable/$id")
            return r
        end
    end
    if (m = match(r"^gcs/resumable/(.+)$", rest)) !== nothing && req.method == "PUT"
        data, meta, acl = GCSF_SESSIONS[m[1]]
        cr = match(r"bytes (?:(\d+)-(\d+)|\*)/(\d+|\*)", Juango.header(req, "content-range"))
        cr[1] === nothing || parse(Int, cr[1]) == length(data) || return gcsf_err(400, "bad range")
        append!(data, req.body)
        push!(GCSF_LOG, (:chunk, length(req.body), cr[3]))
        if cr[3] == "*"
            r = HttpResponse(""; status = 308)
            Juango.setheader!(r, "Range", "bytes=0-$(length(data) - 1)")
            return r
        end
        bucket, name = pop!(meta, "bucket"), pop!(meta, "name")
        acl === nothing || (meta["acl"] = acl)
        GCSF_OBJS[bucket * "/" * name] = (data, meta, Dates.now(Dates.UTC))
        return gcsf_json(gcsf_meta(bucket, name))
    end
    if (m = match(r"^gcs/storage/v1/b/([^/]+)/o$", rest)) !== nothing
        bucket = m[1]
        prefix, delim = get(req.GET, "prefix", ""), get(req.GET, "delimiter", "")
        names = sort([k[length(bucket)+2:end] for k in keys(GCSF_OBJS) if startswith(k, bucket * "/") && startswith(k[length(bucket)+2:end], prefix)])
        items, prefixes = String[], Set{String}()
        for n in names
            r = n[length(prefix)+1:end]
            !isempty(delim) && occursin(delim, r) ? push!(prefixes, prefix * split(r, delim)[1] * delim) : push!(items, n)
        end
        page = parse(Int, get(req.GET, "pageToken", "0"))
        out = Dict{String,Any}("items" => [gcsf_meta(bucket, n) for n in items[min(end + 1, 2page + 1):min(end, 2page + 2)]])
        page == 0 && (out["prefixes"] = sort(collect(prefixes)))
        length(items) > 2page + 2 && (out["nextPageToken"] = string(page + 1))
        return gcsf_json(out)
    end
    if (m = match(r"^gcs/storage/v1/b/([^/]+)/o/(.+)$", rest)) !== nothing
        bucket, name = m[1], m[2]
        haskey(GCSF_OBJS, bucket * "/" * name) || return gcsf_err(404, "No such object: $bucket/$name")
        if req.method == "DELETE"
            delete!(GCSF_OBJS, bucket * "/" * name)
            return HttpResponse(""; status = 204)
        end
        get(req.GET, "alt", "") == "media" || return gcsf_json(gcsf_meta(bucket, name))
        data, meta, _ = GCSF_OBJS[bucket * "/" * name]
        r = HttpResponse(data; content_type = get(meta, "contentType", "application/octet-stream"))
        get(meta, "contentEncoding", "") == "gzip" && Juango.setheader!(r, "Content-Encoding", "gzip")
        return r
    end
    gcsf_err(404, "Not Found: $rest")
end

@testset "django-storages: GoogleCloudStorage (#590)" begin
    key = Juango.rsa_private_key(GCSF_KEY)
    # (RSA-SHA256 as Python cryptography's PKCS1v15 signs it)
    @test bytes2hex(Juango.rsa_sha256_sign(key, "GOOG4-RSA-SHA256 test")) == "dba00ed7d119b3ba251578a8307fa7cebe3bac9b50f5508c7b775620ffe3bb6d3c6c8b2203d57492cfd3b3b0c674c741d05fb6b95bc98e32c05fed24452846fd9172ff3c1129dcb33641e9fcde6c49fb753737b0eb44acb37f618ba3ef482162723b25bcd5bfd3197d0d8dc0aa20900ed13314bedac6df65981e3759d81f3f0f"
    sa(tok_uri) = Dict("type" => "service_account", "project_id" => "test-project", "private_key_id" => "abc", "private_key" => GCSF_KEY,
                       "client_email" => GCSF_EMAIL, "token_uri" => tok_uri)
    # --- configuration and public URLs ---
    @test_throws Juango.ImproperlyConfigured Juango.GoogleCloudStorage(; bucket_name = nothing, credentials = sa("x"))
    @test_throws Juango.ImproperlyConfigured Juango.GoogleCloudStorage(; bucket_name = "b", credentials = sa("x"), expiration = 8 * 86400)
    @test_throws Juango.ImproperlyConfigured Juango.GoogleCloudStorage(; bucket_name = "b", credentials = sa("x"), blob_chunk_size = 1000)
    @test_throws Juango.ImproperlyConfigured Juango.GoogleCloudStorage(; bucket_name = "b", credentials = Dict("type" => "external_account"))
    dir = mktempdir()
    write(joinpath(dir, "sa.json"), Juango.JSON.json(sa("https://oauth2.googleapis.com/token")))
    override_settings(GS_BUCKET_NAME = "media", GS_CREDENTIALS = joinpath(dir, "sa.json"), GS_LOCATION = "m", GS_QUERYSTRING_AUTH = false,
                      GS_EXPIRATION = Dates.Hour(2)) do
        st = Juango.GoogleCloudStorage()
        @test st.creds.kind === :service_account && st.creds.client_email == GCSF_EMAIL && st.expiration == 7200
        @test Juango.url(st, "a b.png") == "https://storage.googleapis.com/media/m/a%20b.png"
    end
    pub = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = sa("x"), default_acl = "publicRead", custom_endpoint = "https://cdn.example.com")
    @test Juango.url(pub, "x/y.css") == "https://cdn.example.com/x/y.css"
    withenv("GOOGLE_APPLICATION_CREDENTIALS" => joinpath(dir, "sa.json")) do
        @test Juango.GoogleCloudStorage(; bucket_name = "b", credentials = nothing).creds.kind === :service_account
    end
    withenv("GOOGLE_APPLICATION_CREDENTIALS" => nothing, "CLOUDSDK_CONFIG" => joinpath(dir, "none")) do
        @test Juango.GoogleCloudStorage(; bucket_name = "b", credentials = nothing).creds.kind === :metadata
    end
    # (a signed URL's form, as the V4 signing docs give it)
    sg = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = sa("x"))
    u = Juango.url(sg, "dir/a b.txt"; time = DateTime(2026, 1, 1))
    @test startswith(u, "https://storage.googleapis.com/media/dir/a%20b.txt?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=" *
                        "juango%40test-project.iam.gserviceaccount.com%2F20260101%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20260101T000000Z" *
                        "&X-Goog-Expires=86400&X-Goog-SignedHeaders=host&X-Goog-Signature=")
    creq = "GET\n/media/dir/a%20b.txt\n" * split(split(u, '?')[2], "&X-Goog-Signature")[1] * "\nhost:storage.googleapis.com\n\nhost\nUNSIGNED-PAYLOAD"
    sts = "GOOG4-RSA-SHA256\n20260101T000000Z\n20260101/auto/storage/goog4_request\n" * bytes2hex(Juango.SHA.sha256(creq))
    @test Juango.rs256_verify(key[1], big(65537), sts, hex2bytes(split(u, "X-Goog-Signature=")[2]))

    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE, :DATA_UPLOAD_MAX_MEMORY_SIZE, :DATA_UPLOAD_MAX_NUMBER_FIELDS))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_gcs)], MIDDLEWARE = Any[], DATA_UPLOAD_MAX_MEMORY_SIZE = nothing, DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)
        with_live_server(static = false) do srv
            empty!(GCSF_LOG)
            st = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = sa(srv.url * "/gcs/token"), api_endpoint = srv.url * "/gcs",
                                           custom_endpoint = srv.url, object_parameters = Dict("cache_control" => "no-cache", "metadata" => Dict("k" => "v")))
            @test Juango.save_file(st, "docs/hello world.txt", "hello") == "docs/hello world.txt"
            @test GCSF_LOG[1][1] === :jwt && GCSF_LOG[1][2]["scope"] == "https://www.googleapis.com/auth/devstorage.read_write"
            @test GCSF_OBJS["media/docs/hello world.txt"][1] == Vector{UInt8}("hello")
            meta = GCSF_OBJS["media/docs/hello world.txt"][2]
            @test meta["contentType"] == "text/plain; charset=utf-8" && meta["cacheControl"] == "no-cache" && meta["metadata"] == Dict("k" => "v")
            @test String(read(st, "docs/hello world.txt")) == "hello" && size(st, "docs/hello world.txt") == 5
            @test Juango.exists(st, "docs/hello world.txt") && !Juango.exists(st, "nope.txt")
            @test Juango.get_created_time(st, "docs/hello world.txt") < Juango.get_modified_time(st, "docs/hello world.txt")
            @test count(l -> l[1] === :jwt, GCSF_LOG) == 1                  # (the token is kept while it's valid)
            @test_throws SystemError read(st, "missing.txt")
            # (file_overwrite, the default; or a free name)
            Juango.save_file(st, "docs/hello world.txt", "again")
            @test String(read(st, "docs/hello world.txt")) == "again"
            keep = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = sa(srv.url * "/gcs/token"), api_endpoint = srv.url * "/gcs", file_overwrite = false)
            n = Juango.save_file(keep, "docs/hello world.txt", "third")
            @test startswith(n, "docs/hello world_") && String(read(st, "docs/hello world.txt")) == "again"
            # listdir (two pages) and delete
            Juango.save_file(st, "docs/sub/deep.bin", UInt8[1, 2])
            Juango.save_file(st, "docs/z.css", "z")
            dirs, files = Juango.listdir(st, "docs")
            @test dirs == ["sub"] && files == sort(["hello world.txt", basename(n), "z.css"])
            @test Juango.listdir(st) == (["docs"], String[])
            Juango.delete_file(st, "docs/z.css")
            @test !Juango.exists(st, "docs/z.css")
            Juango.delete_file(st, "docs/z.css")
            # signed URLs the service accepts, with a response-content-disposition; a tampered one is refused
            u = Juango.url(st, "docs/hello world.txt"; parameters = Dict("response-content-disposition" => "attachment"))
            r = Juango.HTTP.get(u; status_exception = false)
            @test r.status == 200 && String(r.body) == "again" && Juango.HTTP.header(r, "Content-Disposition") == "attachment"
            @test Juango.HTTP.get(replace(u, "X-Goog-Expires=86400" => "X-Goog-Expires=86401"); status_exception = false).status == 403
            @test Juango.HTTP.get(Juango.url(st, "docs/hello world.txt"; parameters = Dict("expiration" => 1), time = Dates.now(Dates.UTC) - Dates.Minute(1));
                                  status_exception = false).status == 400
            # gzip, a predefined ACL, a location
            gz = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = sa(srv.url * "/gcs/token"), api_endpoint = srv.url * "/gcs",
                                           gzip = true, default_acl = "projectPrivate", location = "static")
            css = repeat("body { color: red; }\n", 100)
            Juango.save_file(gz, "site.css", css)
            o = GCSF_OBJS["media/static/site.css"]
            @test o[2]["contentEncoding"] == "gzip" && o[2]["acl"] == "projectPrivate" && length(o[1]) < length(css)
            @test String(read(gz, "site.css")) == css
            # a resumable upload in chunks (blob_chunk_size)
            big = rand(UInt8, 3 * 256 * 1024 + 11)
            ch = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = sa(srv.url * "/gcs/token"), api_endpoint = srv.url * "/gcs",
                                           blob_chunk_size = 256 * 1024)
            empty!(GCSF_LOG)
            Juango.save_file(ch, "big.bin", IOBuffer(big))
            @test GCSF_OBJS["media/big.bin"][1] == big && read(ch, "big.bin") == big
            @test [l[2:3] for l in GCSF_LOG if l[1] === :chunk] == [(262144, "*"), (262144, "*"), (262144, "*"), (11, string(length(big)))]
            # a user's refresh token; the metadata server, signing through IAM signBlob
            us = Juango.GoogleCloudStorage(; bucket_name = "media", api_endpoint = srv.url * "/gcs",
                                           credentials = Dict("type" => "authorized_user", "refresh_token" => "rt", "client_id" => "cid",
                                                              "client_secret" => "csecret", "token_uri" => srv.url * "/gcs/token"))
            @test String(read(us, "big.bin")) == String(copy(big))
            withenv("GOOGLE_APPLICATION_CREDENTIALS" => nothing, "CLOUDSDK_CONFIG" => joinpath(dir, "none"), "GCE_METADATA_HOST" => replace(srv.url, "http://" => "")) do
                md = Juango.GoogleCloudStorage(; bucket_name = "media", credentials = nothing, api_endpoint = srv.url * "/gcs", custom_endpoint = srv.url,
                                               iam_endpoint = srv.url * "/gcs/iam")
                empty!(GCSF_LOG)
                @test Juango.exists(md, "big.bin") && GCSF_LOG[1] == (:metadata, "computeMetadata/v1/instance/service-accounts/default/token")
                r = Juango.HTTP.get(Juango.url(md, "big.bin"); status_exception = false)
                @test r.status == 200 && r.body == big
                @test any(l -> l[1] == "POST" && endswith(l[2], ":signBlob"), GCSF_LOG)
            end
            # a refused token
            bad = Juango.GoogleCloudStorage(; bucket_name = "media", api_endpoint = srv.url * "/gcs",
                                            credentials = Dict("type" => "authorized_user", "refresh_token" => "nope", "client_id" => "cid",
                                                               "client_secret" => "csecret", "token_uri" => srv.url * "/gcs/token"))
            @test_throws ErrorException read(bad, "big.bin")
            # STORAGES with :gcloud
            override_settings(STORAGES = Dict("default" => Dict(:BACKEND => :gcloud, :OPTIONS => Dict(:bucket_name => "media", :api_endpoint => srv.url * "/gcs",
                                                                                                       :credentials => sa(srv.url * "/gcs/token"))))) do
                ds = Juango.default_storage()
                @test ds isa Juango.GoogleCloudStorage && String(read(ds, Juango.save_file(ds, "via/default.txt", "d"))) == "d"
            end
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE], DATA_UPLOAD_MAX_MEMORY_SIZE = old[:DATA_UPLOAD_MAX_MEMORY_SIZE],
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = old[:DATA_UPLOAD_MAX_NUMBER_FIELDS])
        empty!(GCSF_OBJS)
    end
end

# --- a small Dropbox (API v2: RPC and content endpoints, the token endpoint) -----------------------------------------
const DBXF_FILES = Dict{String,Vector{UInt8}}()                     # ("/root/a.txt" => bytes; folders are implied)
const DBXF_SESSIONS = Dict{String,Vector{UInt8}}()
const DBXF_LOG = Any[]
# (as Dropbox's 409s: error_summary "path/not_found/..", error {".tag": "path", "path": {".tag": "not_found"}})
dbxf_err(tag, sub = "not_found") = HttpResponse(Juango.JSON.json(Dict("error_summary" => (isempty(sub) ? tag : tag * "/" * sub) * "/..",
                                                                      "error" => isempty(sub) ? Dict(".tag" => tag) : Dict(".tag" => tag, tag => Dict(".tag" => sub))));
                                                status = 409, content_type = "application/json")
dbxf_meta(p) = Dict(".tag" => "file", "name" => basename(p), "path_display" => p, "size" => length(DBXF_FILES[p]),
                    "server_modified" => "2026-03-04T05:06:07Z", "id" => "id:" * p)
dbxf_isdir(p) = any(k -> startswith(k, p * "/"), keys(DBXF_FILES))
function fake_dropbox(req; rest = "")
    if rest == "oauth2/token"
        f = Dict(Juango.parse_querystring(String(copy(req.body))))
        push!(DBXF_LOG, (:token, f["refresh_token"]))
        (f["grant_type"], f["refresh_token"], f["client_id"], f["client_secret"]) == ("refresh_token", "rtok", "akey", "asecret") ||
            return HttpResponse("{\"error\": \"invalid_grant\"}"; status = 400)
        return JsonResponse(Dict("access_token" => "sl.short", "expires_in" => 14400, "token_type" => "bearer"))
    end
    Juango.header(req, "authorization") in ("Bearer long-token", "Bearer sl.short") || return HttpResponse("{\"error_summary\": \"invalid_access_token/\"}"; status = 401)
    content = startswith(rest, "content/")
    ep = replace(rest, r"^(content|api)/2/" => "")
    arg = content ? Juango.JSON.parse(Juango.header(req, "dropbox-api-arg")) : (isempty(req.body) ? nothing : Juango.JSON.parse(String(copy(req.body))))
    push!(DBXF_LOG, (ep, arg))
    p = arg isa AbstractDict ? get(arg, "path", "") : ""
    if ep == "files/upload"
        arg["mode"] == "add" && haskey(DBXF_FILES, p) && return dbxf_err("path", "conflict")
        DBXF_FILES[p] = copy(req.body)
        return JsonResponse(dbxf_meta(p))
    elseif ep == "files/upload_session/start"
        id = "sess" * string(length(DBXF_SESSIONS) + 1)
        DBXF_SESSIONS[id] = copy(req.body)
        return JsonResponse(Dict("session_id" => id))
    elseif ep in ("files/upload_session/append_v2", "files/upload_session/finish")
        buf = DBXF_SESSIONS[arg["cursor"]["session_id"]]
        arg["cursor"]["offset"] == length(buf) || return dbxf_err("incorrect_offset", "")
        append!(buf, req.body)
        ep == "files/upload_session/append_v2" && return JsonResponse(nothing)
        DBXF_FILES[arg["commit"]["path"]] = pop!(DBXF_SESSIONS, arg["cursor"]["session_id"])
        return JsonResponse(dbxf_meta(arg["commit"]["path"]))
    elseif ep == "files/download"
        haskey(DBXF_FILES, p) || return dbxf_err("path")
        return HttpResponse(DBXF_FILES[p]; content_type = "application/octet-stream")
    elseif ep == "files/get_metadata"
        haskey(DBXF_FILES, p) && return JsonResponse(dbxf_meta(p))
        dbxf_isdir(p) && return JsonResponse(Dict(".tag" => "folder", "name" => basename(p), "path_display" => p))
        return dbxf_err("path")
    elseif ep == "files/delete_v2"
        haskey(DBXF_FILES, p) || return dbxf_err("path_lookup")
        delete!(DBXF_FILES, p)
        return JsonResponse(Dict("metadata" => Dict("name" => basename(p))))
    elseif ep in ("files/list_folder", "files/list_folder/continue")
        if ep == "files/list_folder"
            (isempty(p) || dbxf_isdir(p)) || return dbxf_err("path")
            entries = Dict{String,Any}[]
            for k in sort(collect(keys(DBXF_FILES)))
                startswith(k, p * "/") || continue
                r = k[length(p)+2:end]
                if occursin('/', r)
                    f = split(r, '/')[1]
                    any(e -> e["name"] == f, entries) || push!(entries, Dict(".tag" => "folder", "name" => f))
                else
                    push!(entries, dbxf_meta(k))
                end
            end
            # (one entry a page: continued with the cursor)
            return JsonResponse(Dict("entries" => entries[1:min(1, end)], "has_more" => length(entries) > 1, "cursor" => Juango.JSON.json(entries[2:end])))
        end
        rest_ = Juango.JSON.parse(arg["cursor"])
        return JsonResponse(Dict("entries" => rest_[1:min(1, end)], "has_more" => length(rest_) > 1, "cursor" => Juango.JSON.json(rest_[2:end])))
    elseif ep == "files/get_temporary_link"
        haskey(DBXF_FILES, p) || return dbxf_err("path")
        return JsonResponse(Dict("metadata" => dbxf_meta(p), "link" => "https://dl.dropboxusercontent.com/apitl/1/" * basename(p)))
    end
    HttpResponse(""; status = 404)
end

@testset "django-storages: DropboxStorage (#590)" begin
    @test_throws Juango.ImproperlyConfigured Juango.DropboxStorage(; oauth2_access_token = nothing, app_key = "a")
    @test_throws Juango.ImproperlyConfigured Juango.DropboxStorage(; oauth2_access_token = "t", write_mode = "update")
    override_settings(DROPBOX_OAUTH2_TOKEN = "t", DROPBOX_ROOT_PATH = "/site/media/") do
        st = Juango.DropboxStorage()
        @test st.root_path == "/site/media" && Juango.dropbox_path(st, "a/b.txt") == "/site/media/a/b.txt" && !Juango.allows_overwrite(st)
    end
    @test Juango.dropbox_path(Juango.DropboxStorage(; oauth2_access_token = "t"), "") == ""
    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE, :DATA_UPLOAD_MAX_MEMORY_SIZE, :DATA_UPLOAD_MAX_NUMBER_FIELDS))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_dropbox)], MIDDLEWARE = Any[], DATA_UPLOAD_MAX_MEMORY_SIZE = nothing, DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)
        with_live_server(static = false) do srv
            mk(; kw...) = Juango.DropboxStorage(; api_url = srv.url * "/api", content_url = srv.url * "/content", token_url = srv.url * "/oauth2/token",
                                                root_path = "/media", kw...)
            st = mk(oauth2_access_token = "long-token")
            @test Juango.save_file(st, "docs/héllo.txt", "hello") == "docs/héllo.txt"
            @test DBXF_FILES["/media/docs/héllo.txt"] == Vector{UInt8}("hello") && DBXF_LOG[end][2]["mode"] == "add"
            @test String(read(st, "docs/héllo.txt")) == "hello" && size(st, "docs/héllo.txt") == 5
            @test Juango.exists(st, "docs/héllo.txt") && Juango.exists(st, "docs") && !Juango.exists(st, "nope.txt")
            @test Juango.get_modified_time(st, "docs/héllo.txt") isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
            @test_throws SystemError read(st, "missing.txt")
            n = Juango.save_file(st, "docs/héllo.txt", "again")                  # ("add": a free name)
            @test startswith(n, "docs/héllo_") && String(read(st, "docs/héllo.txt")) == "hello"
            ow = mk(oauth2_access_token = "long-token", write_mode = "overwrite")
            @test Juango.save_file(ow, "docs/héllo.txt", "over") == "docs/héllo.txt" && String(read(st, "docs/héllo.txt")) == "over"
            Juango.save_file(st, "docs/sub/deep.bin", UInt8[1])
            @test Juango.listdir(st, "docs") == (["sub"], sort(["héllo.txt", basename(n)]))
            @test Juango.listdir(st) == (["docs"], String[]) && Juango.listdir(st, "none") == (String[], String[])
            @test Juango.url(st, "docs/héllo.txt") == "https://dl.dropboxusercontent.com/apitl/1/héllo.txt" && Juango.url(st, "nope") === nothing
            Juango.delete_file(st, "docs/sub/deep.bin")
            @test !Juango.exists(st, "docs/sub/deep.bin")
            Juango.delete_file(st, "docs/sub/deep.bin")
            # an upload session above 4 MiB
            big = rand(UInt8, 9 * 1024 * 1024 + 1)
            empty!(DBXF_LOG)
            Juango.save_file(st, "big.bin", IOBuffer(big))
            @test DBXF_FILES["/media/big.bin"] == big && [l[1] for l in DBXF_LOG if startswith(string(l[1]), "files/upload")] ==
                  ["files/upload_session/start", "files/upload_session/append_v2", "files/upload_session/finish"]
            # a refresh token: a short-lived token, fetched once
            rf = mk(oauth2_access_token = nothing, app_key = "akey", app_secret = "asecret", oauth2_refresh_token = "rtok")
            empty!(DBXF_LOG)
            @test String(read(rf, "docs/héllo.txt")) == "over" && Juango.exists(rf, "big.bin")
            @test count(l -> l[1] === :token, DBXF_LOG) == 1
            @test_throws ErrorException read(mk(oauth2_access_token = nothing, app_key = "akey", app_secret = "asecret", oauth2_refresh_token = "bad"), "big.bin")
            @test_throws ErrorException read(mk(oauth2_access_token = "wrong"), "big.bin")
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE], DATA_UPLOAD_MAX_MEMORY_SIZE = old[:DATA_UPLOAD_MAX_MEMORY_SIZE],
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = old[:DATA_UPLOAD_MAX_NUMBER_FIELDS])
        empty!(DBXF_FILES)
    end
end

# --- a small FTP server (RFC 959, with SIZE and MDTM): files in a Dict, passive and active data connections -------------
# (#594: with `tls`, a TLS.Config, it takes AUTH TLS, PBSZ and PROT P (RFC 4217) too, and `tls_data` counts the data
#  connections that were TLS)
mutable struct FTPFakeServer
    files::Dict{String,Vector{UInt8}}
    dirs::Set{String}
    log::Vector{String}
    port::Int
    listener::Any
    tls::Any
    tls_data::Int
    tls_resumed::Int
end
function ftpf_norm(cwd, p)
    parts = String[]
    for x in split(startswith(p, "/") ? p : cwd * "/" * p, '/'; keepempty = false)
        x == "." && continue
        x == ".." ? (isempty(parts) || pop!(parts)) : push!(parts, x)
    end
    "/" * join(parts, "/")
end
function ftpf_session(srv::FTPFakeServer, sock)
    TCP, TLS = Juango.TCP, Juango.TLS
    send(l) = write(sock, l * "\r\n")
    send("220 fake FTP ready")
    cwd, user, authed, pasv, port_to, prot = "/", "", false, nothing, nothing, "C"
    function data(f)
        d = pasv !== nothing ? TCP.accept(pasv) : TCP.connect(port_to)
        send("150 opening data connection")
        if prot == "P"
            d = TLS.server(d, srv.tls); TLS.handshake!(d); srv.tls_data += 1
            TLS.connection_state(d).did_resume && (srv.tls_resumed += 1)
        end
        try f(d) finally close(d) end
        pasv === nothing || (close(pasv); pasv = nothing)
        send("226 done")
    end
    while isopen(sock)
        line = readline(sock)
        isempty(line) && eof(sock) && break
        line = String(Char.(codeunits(rstrip(line, '\r'))))         # (latin-1)
        cmd, arg = occursin(' ', line) ? split(line, ' '; limit = 2) : (line, "")
        cmd = uppercase(cmd)
        push!(srv.log, cmd == "PASS" ? "PASS ***" : line)
        if cmd == "AUTH" && srv.tls !== nothing && uppercase(arg) == "TLS"
            send("234 AUTH TLS ok")
            sock = TLS.server(sock, srv.tls); TLS.handshake!(sock)
        elseif cmd == "PBSZ" && sock isa TLS.Conn
            send("200 PBSZ=0")
        elseif cmd == "PROT" && sock isa TLS.Conn && arg in ("C", "P")
            prot = arg; send("200 protection level set")
        elseif cmd == "USER"
            user = arg; send("331 password please")
        elseif cmd == "PASS"
            authed = user == "juango" && arg == "s3cret"; send(authed ? "230 logged in" : "530 login incorrect")
        elseif !authed
            send("530 not logged in")
        elseif cmd == "QUIT"
            send("221 bye"); break
        elseif cmd == "TYPE"
            send("200 type set")
        elseif cmd == "PWD"
            send("257 \"$cwd\"")
        elseif cmd == "CWD"
            p = ftpf_norm(cwd, arg)
            p in srv.dirs ? (cwd = p; send("250 ok")) : send("550 no such directory")
        elseif cmd == "MKD"
            p = ftpf_norm(cwd, arg); push!(srv.dirs, p); send("257 \"$p\" created")
        elseif cmd == "PASV"
            pasv = TCP.listen(TCP.loopback_addr(0))
            pt = Int(TCP.addr(pasv).port)
            send("227 Entering Passive Mode (127,0,0,1,$(pt ÷ 256),$(pt % 256))")
        elseif cmd == "PORT"
            n = parse.(Int, split(arg, ','))
            port_to = "$(n[1]).$(n[2]).$(n[3]).$(n[4]):$(n[5] * 256 + n[6])"; send("200 PORT ok")
        elseif cmd == "STOR"
            p = ftpf_norm(cwd, arg)
            dirname(p) in srv.dirs || (send("553 no such directory"); continue)
            data(d -> (srv.files[p] = read(d)))
        elseif cmd == "RETR"
            p = ftpf_norm(cwd, arg)
            haskey(srv.files, p) || (send("550 no such file"); continue)
            data(d -> write(d, srv.files[p]))
        elseif cmd in ("NLST", "LIST")
            p = ftpf_norm(cwd, arg)
            p in srv.dirs || (send("550 no such directory"); continue)
            kids = sort(unique([split(k[length(p == "/" ? "" : p)+2:end], '/')[1] for k in union(keys(srv.files), srv.dirs)
                                if startswith(k, p == "/" ? "/" : p * "/") && k != p]))
            out = cmd == "NLST" ? join(kids .* "\r\n") :
                  join([(ftpf_norm(p, k) in srv.dirs ? "drwxr-xr-x 2 ftp ftp 4096 Jan 01 00:00 $k" :
                         "-rw-r--r-- 1 ftp ftp $(length(srv.files[ftpf_norm(p, k)])) Jan 01 00:00 $k") * "\r\n" for k in kids]) *
                  (p == "/srv" ? "lrwxrwxrwx 1 ftp ftp 4 Jan 01 00:00 link -> docs\r\n" : "")
            data(d -> write(d, UInt8[UInt8(c) for c in out]))
        elseif cmd == "SIZE"
            p = ftpf_norm(cwd, arg)
            haskey(srv.files, p) ? send("213 $(length(srv.files[p]))") : send("550 no such file")
        elseif cmd == "MDTM"
            p = ftpf_norm(cwd, arg)
            haskey(srv.files, p) ? send("213 20260304050607") : send("550 no such file")
        elseif cmd == "DELE"
            p = ftpf_norm(cwd, arg)
            haskey(srv.files, p) ? (delete!(srv.files, p); send("250 deleted")) : send("550 no such file")
        else
            send("502 not implemented")
        end
    end
    close(sock)
end
function ftpf_start(; tls = nothing)
    l = Juango.TCP.listen(Juango.TCP.loopback_addr(0))
    srv = FTPFakeServer(Dict{String,Vector{UInt8}}(), Set(["/", "/srv"]), String[], Int(Juango.TCP.addr(l).port), l, tls, 0, 0)
    @async while isopen(l)
        s = try Juango.TCP.accept(l) catch; break end
        @async try ftpf_session(srv, s) catch e; e isa Union{Base.IOError,EOFError} || @warn "fake FTP" exception = e end
    end
    srv
end

@testset "django-storages: FTPStorage (#590)" begin
    @test_throws Juango.ImproperlyConfigured Juango.FTPStorage(; location = nothing)
    @test_throws Juango.ImproperlyConfigured Juango.FTPStorage(; location = "ftp://nohost")
    @test_throws Juango.ImproperlyConfigured Juango.FTPStorage(; location = "sftp://u:p@h:22/")
    srv = ftpf_start()
    try
        for scheme in ("ftp", "aftp")
            empty!(srv.files); empty!(srv.log)
            st = Juango.FTPStorage(; location = "$scheme://juango:s3cret@127.0.0.1:$(srv.port)/srv", base_url = "https://files.example.com/media/")
            @test st.active == (scheme == "aftp")
            @test Juango.save_file(st, "docs/a/héllo.txt", "hello") == "docs/a/héllo.txt"
            @test srv.files["/srv/docs/a/héllo.txt"] == Vector{UInt8}("hello") && "/srv/docs/a" in srv.dirs
            @test any(==(scheme == "aftp" ? "PORT" : "PASV"), first.(split.(srv.log)))
            @test String(read(st, "docs/a/héllo.txt")) == "hello" && size(st, "docs/a/héllo.txt") == 5
            @test Juango.exists(st, "docs/a/héllo.txt") && !Juango.exists(st, "docs/a/nope.txt") && !Juango.exists(st, "none/x.txt")
            @test_throws SystemError read(st, "docs/a/missing.txt")
            @test_throws SystemError read(st, "nodir/missing.txt")
            @test Juango.get_modified_time(st, "docs/a/héllo.txt") isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
            n = Juango.save_file(st, "docs/a/héllo.txt", "again")              # (allow_overwrite = false: a free name)
            @test startswith(n, "docs/a/héllo_") && String(read(st, "docs/a/héllo.txt")) == "hello"
            Juango.save_file(st, "top.css", "body{}")
            @test Juango.listdir(st) == (["docs"], ["top.css"])
            @test Juango.listdir(st, "docs/a") == (String[], sort(["héllo.txt", basename(n)])) && Juango.listdir(st, "nodir") == (String[], String[])
            @test Juango.url(st, "docs/a/x y.txt") == "https://files.example.com/media/docs/a/x%20y.txt"
            Juango.delete_file(st, "top.css")
            @test !Juango.exists(st, "top.css")
            Juango.delete_file(st, "top.css")
            ow = Juango.FTPStorage(; location = "$scheme://juango:s3cret@127.0.0.1:$(srv.port)/srv", allow_overwrite = true)
            @test Juango.save_file(ow, "docs/a/héllo.txt", "over") == "docs/a/héllo.txt" && String(read(st, "docs/a/héllo.txt")) == "over"
        end
        bad = Juango.FTPStorage(; location = "ftp://juango:wrong@127.0.0.1:$(srv.port)/srv")
        err = try read(bad, "x") catch e; e end
        @test err isa ErrorException && occursin("login refused", err.msg)
        @test_throws ArgumentError Juango.save_file(Juango.FTPStorage(; location = "ftp://juango:s3cret@127.0.0.1:$(srv.port)/srv"), "€.txt", "x")
        u8 = Juango.FTPStorage(; location = "ftp://juango:s3cret@127.0.0.1:$(srv.port)/srv", encoding = "utf-8")
        @test Juango.save_file(u8, "€.txt", "x") == "€.txt" && haskey(srv.files, "/srv/" * String(Char.(Vector{UInt8}("€.txt"))))
        override_settings(STORAGES = Dict("default" => Dict(:BACKEND => :ftp, :OPTIONS => Dict(:location => "ftp://juango:s3cret@127.0.0.1:$(srv.port)/srv")))) do
            ds = Juango.default_storage()
            @test ds isa Juango.FTPStorage && String(read(ds, Juango.save_file(ds, "via/default.txt", "d"))) == "d"
        end
    finally
        close(srv.listener)
    end
end

@testset "django-storages: FTPS, FTP over TLS (#594)" begin
    # (django-storages' FTPTLSTest.test_decode_location: ftps is the secure flag)
    st = Juango.FTPStorage(; location = "ftps://foo:b@r@localhost:2121/")
    @test (st.user, st.passwd, st.host, st.port, st.path, st.active, st.secure) == ("foo", "b@r", "localhost", 2121, "/", false, true)
    @test !Juango.FTPStorage(; location = "ftp://foo:b@r@localhost:2121/").secure
    if Sys.which("openssl") !== nothing
        TLS = Juango.TLS
        dir = mktempdir()
        cert, key = joinpath(dir, "cert.pem"), joinpath(dir, "key.pem")
        run(pipeline(`openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=127.0.0.1
                      -addext subjectAltName=IP:127.0.0.1 -keyout $key -out $cert`; stderr = devnull))
        srv = ftpf_start(; tls = TLS.Config(; cert_file = cert, key_file = key))
        try
            # (test_start_connection_calls_prot_p: AUTH TLS before the login, then PBSZ 0 and PROT P; the data
            #  connections are TLS, passive and active)
            for scheme in ("ftps", "ftps-active")
                empty!(srv.files); empty!(srv.log); srv.tls_data = 0; srv.tls_resumed = 0
                st = Juango.FTPStorage(; location = "ftps://juango:s3cret@127.0.0.1:$(srv.port)/srv", tls_ca_file = cert)
                scheme == "ftps-active" && (st = Juango.FTPStorage(st.host, st.port, st.user, st.passwd, st.path, true, st.base_url, st.encoding,
                                                                   st.allow_overwrite, st.timeout, st.secure, st.tls_verify, st.tls_ca_file))
                @test Juango.save_file(st, "docs/secret.txt", "over TLS") == "docs/secret.txt"
                @test srv.files["/srv/docs/secret.txt"] == Vector{UInt8}("over TLS")
                cmds = first.(split.(srv.log))
                @test cmds[1:5] == ["AUTH", "USER", "PASS", "PBSZ", "PROT"] && srv.log[1] == "AUTH TLS" && srv.log[4:5] == ["PBSZ 0", "PROT P"]
                @test (scheme == "ftps-active" ? "PORT" : "PASV") in cmds
                @test String(read(st, "docs/secret.txt")) == "over TLS"
                @test Juango.listdir(st, "docs") == (String[], ["secret.txt"])
                @test srv.tls_data >= 3              # (after PROT P the server only takes TLS data connections: STOR, RETR, LIST)
                @test srv.tls_resumed == srv.tls_data # (each resumed the control connection's session)
            end
            # (the server's certificate is verified: an unknown one is refused before the login, unless tls_verify = false)
            empty!(srv.log)
            @test_throws Exception read(Juango.FTPStorage(; location = "ftps://juango:s3cret@127.0.0.1:$(srv.port)/srv"), "docs/secret.txt")
            @test !any(startswith("USER"), srv.log)
            st = Juango.FTPStorage(; location = "ftps://juango:s3cret@127.0.0.1:$(srv.port)/srv", tls_verify = false)
            @test String(read(st, "docs/secret.txt")) == "over TLS"
        finally
            close(srv.listener)
        end
        # (a server without TLS: AUTH TLS refused, nothing sent in the clear)
        plain = ftpf_start()
        try
            err = try read(Juango.FTPStorage(; location = "ftps://juango:s3cret@127.0.0.1:$(plain.port)/srv"), "x") catch e; e end
            @test err isa ErrorException && occursin("AUTH TLS", err.msg)
            @test plain.log == ["AUTH TLS"]
        finally
            close(plain.listener)
        end
    end
end

# --- #594: a user delegation SAS signed as the Azure SDK signs it (azure-storage-blob 12.31.1's generate_blob_sas with a
# UserDelegationKey, sv 2026-10-06; its string to sign has the 2025-07-05 delegated-user fields and 2026-04-06's srh/srq) ---
@testset "django-storages: Azure user delegation SAS (#594)" begin
    udk = Juango.AzureUserDelegationKey("6d0d7f4a-1b2c-4d5e-8f90-123456789abc", "72f988bf-86f1-41af-91ab-2d7cd011db47", "2026-12-22T00:00:00Z",
                                        "2026-12-29T00:00:00Z", "b", "2021-08-06", "M2VjcmV0LWRlbGVnYXRpb24ta2V5LTMyLWJ5dGVzIQ==")
    sig(q) = Juango.URIs.unescapeuri(match(r"(?:^|&)sig=([^&]*)", q)[1])
    q = Juango.azure_blob_sas("myaccount", nothing, "media", "dir/some blob.txt"; expiry = DateTime(2026, 12, 22, 12), version = "2026-10-06",
                              user_delegation_key = udk)
    @test sig(q) == "uDT/+fL4IL8X8MLICD3MeBEszZvNOfq8/eJt0NvHcZI="
    @test occursin("skoid=6d0d7f4a-1b2c-4d5e-8f90-123456789abc", q) && occursin("sks=b", q) && occursin("sr=b", q)
    q = Juango.azure_blob_sas("myaccount", nothing, "media", "dir/some blob.txt"; expiry = DateTime(2026, 12, 22, 12), version = "2026-10-06",
                              user_delegation_key = udk, start = DateTime(2026, 12, 22, 1), ip = "168.1.5.60-168.1.5.70", protocol = "https",
                              content_disposition = "attachment; filename=r.pdf", content_type = "application/pdf")
    @test sig(q) == "bKRSXnQsMGOiJJrvVXckzC5kg5XHTDG6ENaJhK/oyss="
    # (the documented string to sign for each older version)
    key = Juango.base64decode(udk.value)
    for (v, sts) in [("2021-08-06", "r\n\n2026-12-22T12:00:00Z\n/blob/a/c/b.txt\n$(udk.signed_oid)\n$(udk.signed_tid)\n2026-12-22T00:00:00Z\n" *
                                    "2026-12-29T00:00:00Z\nb\n2021-08-06\n\n\n\n\n\n2021-08-06\nb\n\n\n\n\n\n\n"),
                     ("2020-02-10", "r\n\n2026-12-22T12:00:00Z\n/blob/a/c/b.txt\n$(udk.signed_oid)\n$(udk.signed_tid)\n2026-12-22T00:00:00Z\n" *
                                    "2026-12-29T00:00:00Z\nb\n2021-08-06\n\n\n\n\n\n2020-02-10\nb\n\n\n\n\n\n"),
                     ("2019-12-12", "r\n\n2026-12-22T12:00:00Z\n/blob/a/c/b.txt\n$(udk.signed_oid)\n$(udk.signed_tid)\n2026-12-22T00:00:00Z\n" *
                                    "2026-12-29T00:00:00Z\nb\n2021-08-06\n\n\n\n\n\n2019-12-12\nb\n\n\n\n\n"),
                     ("2025-07-05", "r\n\n2026-12-22T12:00:00Z\n/blob/a/c/b.txt\n$(udk.signed_oid)\n$(udk.signed_tid)\n2026-12-22T00:00:00Z\n" *
                                    "2026-12-29T00:00:00Z\nb\n2021-08-06\n\n\n\n\n\n\n\n2025-07-05\nb\n\n\n\n\n\n\n")]
        q = Juango.azure_blob_sas("a", nothing, "c", "b.txt"; expiry = DateTime(2026, 12, 22, 12), version = v, user_delegation_key = udk)
        @test sig(q) == Juango.base64encode(Juango.SHA.hmac_sha256(key, Vector{UInt8}(codeunits(sts))))
    end
    @test_throws ArgumentError Juango.azure_blob_sas("a", nothing, "c", "b.txt"; expiry = DateTime(2026, 12, 22, 12))
end
