# S3-compatible storage (django-storages' S3Storage, #112): AWS's Signature Version 4 examples (GET Object with
# a range, PUT Object, GET Bucket Lifecycle, list objects, a pre-signed URL), then the storage against a small S3
# served by with_live_server that checks every signature: save, read, exists, size, delete, listdir, urls,
# file_overwrite, location, ACL and object parameters, FileField.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

const S3_AK, S3_SK = "AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
const S3_T = Dates.DateTime(2013, 5, 24)
const S3_EMPTY = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

# --- a small S3: objects in a Dict, every request's signature checked ---------------------------------------------
const FAKE_S3 = Dict{String,Tuple{Vector{UInt8},Dict{String,String},DateTime}}()
const FAKE_S3_LOG = Any[]
const FAKE_S3_KEYS = Dict(S3_AK => S3_SK, "ASIAROLE" => "rolesecret")      # (#570: a role's temporary credentials too)
const FAKE_S3_UPLOADS = Dict{String,Vector{Vector{UInt8}}}()               # (#570: multipart uploads in progress)
const FAKE_CRED_LOG = Any[]
const FAKE_S3_UPLOAD_N = Ref(0)
fake_role_creds() = Dict("AccessKeyId" => "ASIAROLE", "SecretAccessKey" => "rolesecret", "Token" => "roletoken",
                         "Expiration" => Dates.format(Dates.now(Dates.UTC) + Dates.Hour(1), dateformat"yyyy-mm-dd\THH:MM:SS") * "Z")
function fake_s3(req; rest = "")
    bucket, key = occursin('/', rest) ? split(rest, '/'; limit = 2) : (rest, "")
    key = String(key)
    # (#570) the credential endpoints: ECS's, the EC2 metadata service's (IMDSv2) and STS's AssumeRoleWithWebIdentity
    if bucket == "ecs-creds"
        push!(FAKE_CRED_LOG, (:ecs, Juango.header(req, "authorization")))
        return JsonResponse(fake_role_creds())
    elseif bucket == "latest"
        if key == "api/token"
            req.method == "PUT" || return HttpResponse(""; status = 405)
            return HttpResponse("imds-token")
        end
        Juango.header(req, "x-aws-ec2-metadata-token") == "imds-token" || return HttpResponse(""; status = 401)
        push!(FAKE_CRED_LOG, (:imds, key))
        key == "meta-data/iam/security-credentials/" && return HttpResponse("my-role")
        key == "meta-data/iam/security-credentials/my-role" && return JsonResponse(fake_role_creds())
        return HttpResponse(""; status = 404)
    elseif bucket == "sts" || (bucket == "" && haskey(req.GET, "Action"))
        push!(FAKE_CRED_LOG, (:sts, get(req.GET, "RoleArn", ""), get(req.GET, "WebIdentityToken", "")))
        c = fake_role_creds()
        return HttpResponse("<AssumeRoleWithWebIdentityResponse><AssumeRoleWithWebIdentityResult><Credentials><AccessKeyId>$(c["AccessKeyId"])</AccessKeyId>" *
                            "<SecretAccessKey>$(c["SecretAccessKey"])</SecretAccessKey><SessionToken>$(c["Token"])</SessionToken>" *
                            "<Expiration>$(c["Expiration"])</Expiration></Credentials></AssumeRoleWithWebIdentityResult></AssumeRoleWithWebIdentityResponse>";
                            content_type = "text/xml")
    end
    q = Pair{String,String}[string(k) => string(v) for (k, v) in pairs(req.GET)]
    host = Juango.header(req, "host")
    if (sig = get(req.GET, "X-Amz-Signature", nothing)) !== nothing
        q2 = [p for p in q if p.first != "X-Amz-Signature"]
        t = DateTime(req.GET["X-Amz-Date"], dateformat"yyyymmdd\THHMMSS\Z")
        want, _ = Juango.sigv4_signature(req.method, req.path, q2, ["host" => host], "UNSIGNED-PAYLOAD"; secret_key = S3_SK, region = "us-east-1", time = t)
        want == sig || return HttpResponse("<Error><Code>SignatureDoesNotMatch</Code></Error>"; status = 403)
        Dates.now(Dates.UTC) > t + Dates.Second(parse(Int, req.GET["X-Amz-Expires"])) && return HttpResponse("<Error><Code>AccessDenied</Code><Message>Request has expired</Message></Error>"; status = 403)
    else
        auth = something(Juango.header(req, "authorization"), "")
        m = match(r"Credential=([^/]+)/(\d{8})/([^/]+)/s3/aws4_request, SignedHeaders=([^,]+), Signature=([0-9a-f]+)", auth)
        m === nothing && return HttpResponse("<Error><Code>AccessDenied</Code></Error>"; status = 403)
        haskey(FAKE_S3_KEYS, m[1]) || return HttpResponse("<Error><Code>InvalidAccessKeyId</Code></Error>"; status = 403)
        payload = Juango.header(req, "x-amz-content-sha256")
        payload == bytes2hex(Juango.SHA.sha256(req.body)) || return HttpResponse("<Error><Code>XAmzContentSHA256Mismatch</Code></Error>"; status = 400)
        hs = [h => Juango.header(req, h) for h in split(m[4], ';')]
        t = DateTime(Juango.header(req, "x-amz-date"), dateformat"yyyymmdd\THHMMSS\Z")
        want, _ = Juango.sigv4_signature(req.method, req.path, q, hs, payload; secret_key = FAKE_S3_KEYS[m[1]], region = m[3], time = t)
        want == m[5] || return HttpResponse("<Error><Code>SignatureDoesNotMatch</Code><Message>The request signature we calculated does not match</Message></Error>"; status = 403)
    end
    push!(FAKE_S3_LOG, (req.method, bucket, key, Dict(k => v for (k, v) in req.headers if startswith(k, "x-amz-") || k in ("content-type", "cache-control", "content-encoding"))))
    full = bucket * "/" * key
    # (#570) multipart uploads
    if req.method == "POST" && haskey(req.GET, "uploads")
        id = "up-" * string(FAKE_S3_UPLOAD_N[] += 1)
        FAKE_S3_UPLOADS[id] = Vector{UInt8}[]
        FAKE_S3[full * "#pending"] = (UInt8[], Dict(k => v for (k, v) in req.headers), Dates.now(Dates.UTC))
        return HttpResponse("<InitiateMultipartUploadResult><Bucket>$bucket</Bucket><Key>$key</Key><UploadId>$id</UploadId></InitiateMultipartUploadResult>")
    elseif req.method == "PUT" && haskey(req.GET, "uploadId")
        parts = FAKE_S3_UPLOADS[req.GET["uploadId"]]
        n = parse(Int, req.GET["partNumber"])
        length(parts) < n && resize!(parts, n)
        parts[n] = copy(req.body)
        r = HttpResponse("")
        Juango.setheader!(r, "ETag", "\"etag-$n\"")
        return r
    elseif req.method == "POST" && haskey(req.GET, "uploadId")
        parts = pop!(FAKE_S3_UPLOADS, req.GET["uploadId"])
        listed = [parse(Int, m[1]) for m in eachmatch(r"<PartNumber>(\d+)</PartNumber>", String(copy(req.body)))]
        listed == collect(1:length(parts)) || return HttpResponse("<Error><Code>InvalidPart</Code></Error>"; status = 400)
        all(i -> length(parts[i]) >= 5 * 1024 * 1024, 1:length(parts)-1) || return HttpResponse("<Error><Code>EntityTooSmall</Code></Error>"; status = 400)
        _, hdrs, _ = pop!(FAKE_S3, full * "#pending")
        FAKE_S3[full] = (reduce(vcat, parts), hdrs, Dates.now(Dates.UTC))
        return HttpResponse("<CompleteMultipartUploadResult><Key>$key</Key></CompleteMultipartUploadResult>")
    elseif req.method == "DELETE" && haskey(req.GET, "uploadId")
        delete!(FAKE_S3_UPLOADS, req.GET["uploadId"])
        delete!(FAKE_S3, full * "#pending")
        return HttpResponse(""; status = 204)
    end
    if isempty(key) && req.method == "GET"            # ListObjectsV2
        prefix, delim = get(req.GET, "prefix", ""), get(req.GET, "delimiter", "")
        maxk = parse(Int, get(req.GET, "max-keys", "1000"))
        keys_ = sort([k[length(bucket)+2:end] for k in keys(FAKE_S3) if startswith(k, bucket * "/") && startswith(k[length(bucket)+2:end], prefix)])
        contents, prefixes = String[], Set{String}()
        for k in keys_
            rest_ = k[length(prefix)+1:end]
            if !isempty(delim) && occursin(delim, rest_)
                push!(prefixes, prefix * split(rest_, delim)[1] * delim)
            else
                push!(contents, k)
            end
        end
        contents = contents[1:min(end, maxk)]
        xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult><Name>$bucket</Name><Prefix>$(Juango.escape_html(prefix))</Prefix><IsTruncated>false</IsTruncated>" *
              join("<Contents><Key>$(Juango.escape_html(k))</Key><Size>$(length(FAKE_S3[bucket * "/" * k][1]))</Size></Contents>" for k in contents) *
              join("<CommonPrefixes><Prefix>$(Juango.escape_html(p))</Prefix></CommonPrefixes>" for p in sort(collect(prefixes))) * "</ListBucketResult>"
        return HttpResponse(xml; content_type = "application/xml")
    end
    if req.method == "PUT"
        FAKE_S3[full] = (copy(req.body), Dict(k => v for (k, v) in req.headers), Dates.now(Dates.UTC))
        return HttpResponse("")
    elseif req.method in ("GET", "HEAD")
        haskey(FAKE_S3, full) || return HttpResponse("<Error><Code>NoSuchKey</Code></Error>"; status = 404)
        data, hdrs, t = FAKE_S3[full]
        r = HttpResponse(data; content_type = get(hdrs, "content-type", "binary/octet-stream"))     # (HEAD: the server drops the body)
        haskey(hdrs, "content-encoding") && Juango.setheader!(r, "Content-Encoding", hdrs["content-encoding"])
        Juango.setheader!(r, "Last-Modified", Dates.format(t, dateformat"e, dd u yyyy HH:MM:SS") * " GMT")
        Juango.setheader!(r, "Content-Length", string(length(data)))                             # (as S3 does on HEAD too)
        return r
    elseif req.method == "DELETE"
        delete!(FAKE_S3, full)
        return HttpResponse(""; status = 204)
    end
    HttpResponse(""; status = 405)
end

@testset "django-storages: S3Storage (#112)" begin
    # --- AWS's examples (Signature Version 4, "Signature calculations for the Authorization header") ---
    sig(m, p, q, h, ph) = Juango.sigv4_signature(m, p, q, h, ph; secret_key = S3_SK, region = "us-east-1", time = S3_T)
    s, signed = sig("GET", "/test.txt", Pair{String,String}[], ["Host" => "examplebucket.s3.amazonaws.com", "Range" => "bytes=0-9",
                    "x-amz-content-sha256" => S3_EMPTY, "x-amz-date" => "20130524T000000Z"], S3_EMPTY)
    @test s == "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41" && signed == "host;range;x-amz-content-sha256;x-amz-date"
    body = "Welcome to Amazon S3."
    ph = bytes2hex(Juango.SHA.sha256(body))
    @test ph == "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072"
    s, signed = sig("PUT", "/test\$file.text", Pair{String,String}[], ["Host" => "examplebucket.s3.amazonaws.com", "Date" => "Fri, 24 May 2013 00:00:00 GMT",
                    "x-amz-date" => "20130524T000000Z", "x-amz-storage-class" => "REDUCED_REDUNDANCY", "x-amz-content-sha256" => ph], ph)
    @test s == "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd" && signed == "date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class"
    s, _ = sig("GET", "/", ["lifecycle" => ""], ["Host" => "examplebucket.s3.amazonaws.com", "x-amz-date" => "20130524T000000Z", "x-amz-content-sha256" => S3_EMPTY], S3_EMPTY)
    @test s == "fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543"
    s, _ = sig("GET", "/", ["max-keys" => "2", "prefix" => "J"], ["Host" => "examplebucket.s3.amazonaws.com", "x-amz-date" => "20130524T000000Z", "x-amz-content-sha256" => S3_EMPTY], S3_EMPTY)
    @test s == "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"
    # a pre-signed URL (query string authentication)
    aws = Juango.S3Storage(; bucket_name = "examplebucket", access_key = S3_AK, secret_key = S3_SK, region_name = "us-east-1", addressing_style = :virtual)
    u = Juango.presigned_url(aws, "GET", "test.txt"; expire = 86400, time = S3_T)
    @test startswith(u, "https://examplebucket.s3.us-east-1.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&X-Amz-Signature=")
    s, _ = Juango.sigv4_signature("GET", "/test.txt", ["X-Amz-Algorithm" => "AWS4-HMAC-SHA256", "X-Amz-Credential" => "AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request",
                                  "X-Amz-Date" => "20130524T000000Z", "X-Amz-Expires" => "86400", "X-Amz-SignedHeaders" => "host"],
                                  ["host" => "examplebucket.s3.amazonaws.com"], "UNSIGNED-PAYLOAD"; secret_key = S3_SK, region = "us-east-1", time = S3_T)
    @test s == "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"
    @test Juango.s3_uriencode("a b/c~d+é"; path = true) == "a%20b/c~d%2B%C3%A9" && Juango.s3_uriencode("a/b") == "a%2Fb"

    # --- configuration ---
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = nothing, access_key = "a", secret_key = "b")
    # (no credentials anywhere: with the instance metadata service off, as #570's credential chain looks there last)
    withenv("AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing, "AWS_PROFILE" => nothing, "AWS_SHARED_CREDENTIALS_FILE" => "/nonexistent",
            "AWS_CONFIG_FILE" => "/nonexistent", "AWS_WEB_IDENTITY_TOKEN_FILE" => nothing, "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI" => nothing,
            "AWS_CONTAINER_CREDENTIALS_FULL_URI" => nothing, "AWS_EC2_METADATA_DISABLED" => "true") do
        @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = nothing, secret_key = nothing)
    end
    override_settings(AWS_STORAGE_BUCKET_NAME = "fromsettings", AWS_ACCESS_KEY_ID = "k", AWS_SECRET_ACCESS_KEY = "s", AWS_S3_REGION_NAME = "eu-west-2",
                      AWS_LOCATION = "/media/", AWS_QUERYSTRING_AUTH = false) do
        st = Juango.S3Storage()
        @test st.bucket_name == "fromsettings" && st.region_name == "eu-west-2" && st.location == "media" && st.addressing_style === :virtual
        @test Juango.url(st, "a b.txt") == "https://fromsettings.s3.eu-west-2.amazonaws.com/media/a%20b.txt"
    end
    cdn = Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", custom_domain = "cdn.example.com", location = "m")
    @test Juango.url(cdn, "x/y.png") == "https://cdn.example.com/m/x/y.png"
    @test Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", endpoint_url = "http://minio:9000/").addressing_style === :path

    # --- against the small S3 ---
    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_s3)], MIDDLEWARE = Any[])
        with_live_server(static = false) do srv
            st = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, region_name = "us-east-1", endpoint_url = srv.url)
            @test st.addressing_style === :path
            @test Juango.save_file(st, "docs/hello world.txt", Vector{UInt8}(codeunits("hello"))) == "docs/hello world.txt"
            @test haskey(FAKE_S3, "media/docs/hello world.txt") && FAKE_S3["media/docs/hello world.txt"][2]["content-type"] == "text/plain; charset=utf-8"
            @test String(read(st, "docs/hello world.txt")) == "hello"
            @test Juango.exists(st, "docs/hello world.txt") && Juango.exists(st, "docs") && !Juango.exists(st, "nope.txt") && !Juango.exists(st, "doc")
            @test size(st, "docs/hello world.txt") == 5
            @test Juango.get_modified_time(st, "docs/hello world.txt") isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
            @test_throws SystemError read(st, "missing.txt")
            # overwriting (django-storages' default) or not
            Juango.save_file(st, "docs/hello world.txt", Vector{UInt8}(codeunits("again")))
            @test String(read(st, "docs/hello world.txt")) == "again"
            st_keep = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url, file_overwrite = false)
            n = Juango.save_file(st_keep, "docs/hello world.txt", Vector{UInt8}(codeunits("third")))
            @test n != "docs/hello world.txt" && startswith(n, "docs/hello world_") && String(read(st, "docs/hello world.txt")) == "again"
            # listdir
            Juango.save_file(st, "docs/sub/deep.bin", UInt8[1, 2, 3])
            Juango.save_file(st, "top.css", "body{}")
            dirs, files = Juango.listdir(st, "docs")
            @test dirs == ["sub"] && files == sort(["hello world.txt", basename(n)])
            @test Juango.listdir(st) == (["docs"], ["top.css"])
            @test Juango.listdir(st, "empty") == (String[], String[])
            # urls: pre-signed (and they work), or plain
            u = Juango.url(st, "docs/hello world.txt")
            @test occursin("X-Amz-Signature=", u) && occursin("/media/docs/hello%20world.txt?", u)
            r = Juango.HTTP.get(u; status_exception = false)
            @test r.status == 200 && String(r.body) == "again"
            bad = replace(u, r"X-Amz-Signature=[0-9a-f]+" => "X-Amz-Signature=" * "0"^64)
            @test Juango.HTTP.get(bad; status_exception = false).status == 403
            old_u = Juango.url(st, "docs/hello world.txt"; expire = 60, time = Dates.now(Dates.UTC) - Dates.Hour(2))
            @test Juango.HTTP.get(old_u; status_exception = false).status == 403
            ud = Juango.url(st, "top.css"; parameters = Dict("response-content-disposition" => "attachment; filename=\"t.css\""))
            @test occursin("response-content-disposition=attachment%3B%20filename%3D%22t.css%22", ud) && Juango.HTTP.get(ud; status_exception = false).status == 200
            plain = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url, querystring_auth = false)
            @test Juango.url(plain, "top.css") == srv.url * "/media/top.css"
            # a wrong secret is refused
            wrong = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = "nope", endpoint_url = srv.url)
            @test_throws ErrorException Juango.save_file(wrong, "x.txt", UInt8[1])
            err = try Juango.save_file(wrong, "x.txt", UInt8[1]) catch e; e end
            @test occursin("403", err.msg) && occursin("SignatureDoesNotMatch", err.msg)
            # location, ACL, object parameters, a session token
            st2 = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url, location = "site/uploads",
                                   default_acl = "public-read", object_parameters = Dict("Cache-Control" => "max-age=86400"), security_token = "tok123")
            empty!(FAKE_S3_LOG)
            @test Juango.save_file(st2, "a.png", UInt8[0x89]) == "a.png"
            @test haskey(FAKE_S3, "media/site/uploads/a.png")
            _, _, _, h = only(FAKE_S3_LOG)
            @test h["x-amz-acl"] == "public-read" && h["cache-control"] == "max-age=86400" && h["x-amz-security-token"] == "tok123" && h["content-type"] == "image/png"
            @test occursin("X-Amz-Security-Token=tok123", Juango.url(st2, "a.png"))
            @test Juango.listdir(st2) == (String[], ["a.png"])
            # delete
            Juango.delete_file(st, "top.css")
            @test !Juango.exists(st, "top.css") && !haskey(FAKE_S3, "media/top.css")
            Juango.delete_file(st, "top.css")                                    # (already gone: fine)
            @test_throws ArgumentError Juango.delete_file(st, "")
            @test_throws ArgumentError Juango.path(st, "a.png")
            # STORAGES with :s3, and a FileField
            override_settings(STORAGES = Dict("default" => Dict(:BACKEND => :s3, :OPTIONS => Dict(:bucket_name => "media", :access_key => S3_AK,
                                                                                                   :secret_key => S3_SK, :endpoint_url => srv.url)))) do
                ds = Juango.default_storage()
                @test ds isa Juango.S3Storage && ds.bucket_name == "media"
                nm = Juango.save_file(ds, "via/default.txt", "x")
                @test String(read(ds, nm)) == "x"
            end
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE])
        empty!(FAKE_S3)
    end
end

# --- #570: multipart upload, the credential chain, CloudFront signed URLs, gzip and the other options ---------------
# (django-storages' tests/test_s3.py: test_storage_save_gzip, test_compress_content_len, test_storage_url_custom_domain_signed_urls,
#  test_storage_mtime..., and boto3's credential providers, against the small S3 above)
const S3_CF_KEY = """
-----BEGIN RSA PRIVATE KEY-----
MIICXAIBAAKBgQDPTXICb+tDQasBM3d2rRAX4ADnLE6rmurETBucQXfifX/f5TQ9
C4cqWv1VdQ0yOMmc+A/epCRTE+NrX3982SBTSFNT/PAXOP88vlYJ16C+/P6xW8l/
nEna4kuTKEN56nbgs4SdKl7b+E6XNkFTZCgWHM4WUlQfojntk/h3sMRbLQIDAQAB
AoGAfzIxxjUN0ZK1bmM55eOCgGO9qhqRmtHPQuq/9jxlZt9CWwqz5tDv+pkh4BGW
Kz6U1m+OrTlh4GfPns5V1zESl2wNByuNPwsSq1kvvbiDhmnM38s9xlI2zcO1SpOv
gvj06V3AlgU/l+WQMd5YP15JqBdO1fP3sKrvG/9GtmJD2YECQQD0v9ZGRftweZ8G
3+f7kWefKxCbRC5ffAhkdIbfJs+GuOPoEZJ+MwEDjaPivB0ShtEp1Zwy/BChBm3f
P/hkN6e1AkEA2NTw8GqiFXdkJCBmAJ6qUrp72jsAGyHOWakEo84dT3J+jC6KzQlR
Ql7c4Blu6VgX2Cmq3sEShxKAwqIARfCgmQJAQLoLPQJ9AL3pZLQKcel+cgW9mpJp
gS8YORjoIlPtRj/XZiRfjaiHeB0ZXnlJZwDoiBvJ92HaM/uzSvtsAXUGkQJAKIa8
NaMogiybaekoR2tgWDAEoAgw/+E0qSte86K9dbDnmBnG1YWtS2Nhkv0N7s0JP9yh
1Bpv9RDvQfF3bZsI2QJBANfWQHKqh+GTHw7Mg2E7ayaB90tKbfAF/TG3EdHB8Zp0
Ea2dEaSmcfXg5ShQDEMXj23/XCkOmN6EfyxJpvYpvNc=
-----END RSA PRIVATE KEY-----
"""
@testset "django-storages: multipart upload, credential chain, CloudFront signing and options (#570)" begin
    # --- CloudFront: a canned-policy signed URL, as `openssl dgst -sha1 -sign` makes it ---
    k = Juango.rsa_private_key(S3_CF_KEY)
    pol = "{\"Statement\":[{\"Resource\":\"https://d111111abcdef8.cloudfront.net/m/a.png\",\"Condition\":{\"DateLessThan\":{\"AWS:EpochTime\":1767225600}}}]}"
    want = "aebrneSbPBABzqvcLYqgqfOGH0ADSc-Xm83iUiYGD06chEmx7UnTaA0-bgc-WSEypCwiTK-1obJjsQa5qb-EhQ-Sf4FhXtocktuyY8qjO3GjbNEPYwJ4HMbjlYwj5-QKKYEdW-aC96yHoUp-XjhUlYKeJFVwF4MsVmSrVg4WBI8_"
    @test replace(Juango.base64encode(Juango.rsa_sha1_sign(k, pol)), '+' => '-', '=' => '_', '/' => '~') == want
    cf = Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", custom_domain = "d111111abcdef8.cloudfront.net", location = "m",
                          cloudfront_key = S3_CF_KEY, cloudfront_key_id = "K2JCJMDEHXQW5F")
    @test Juango.url(cf, "a.png"; expire = 3600, time = DateTime(2025, 12, 31, 23)) ==
          "https://d111111abcdef8.cloudfront.net/m/a.png?Expires=1767225600&Signature=$want&Key-Pair-Id=K2JCJMDEHXQW5F"
    # (a PKCS#8 key works the same; no signing without querystring_auth)
    der = Juango.base64decode(replace(match(r"KEY-----(.*)-----END"s, S3_CF_KEY)[1], r"\s" => ""))
    p8 = vcat(UInt8[0x30, 0x82], reinterpret(UInt8, [hton(UInt16(length(der) + 22))]), hex2bytes("020100300d06092a864886f70d0101010500"),
              UInt8[0x04, 0x82], reinterpret(UInt8, [hton(UInt16(length(der)))]), der)
    @test Juango.rsa_private_key("-----BEGIN PRIVATE KEY-----\n" * Juango.base64encode(p8) * "\n-----END PRIVATE KEY-----\n") == k
    cf2 = Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", custom_domain = "cdn.x", querystring_auth = false,
                           cloudfront_key = S3_CF_KEY, cloudfront_key_id = "K")
    @test Juango.url(cf2, "a.png") == "https://cdn.x/a.png"
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", cloudfront_key = S3_CF_KEY)
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", cloudfront_key = "nope", cloudfront_key_id = "K")
    override_settings(AWS_STORAGE_BUCKET_NAME = "b", AWS_ACCESS_KEY_ID = "k", AWS_SECRET_ACCESS_KEY = "s", AWS_S3_CUSTOM_DOMAIN = "cdn.y",
                      AWS_CLOUDFRONT_KEY = S3_CF_KEY, AWS_CLOUDFRONT_KEY_ID = "KID") do
        @test occursin("&Key-Pair-Id=KID", Juango.url(Juango.S3Storage(), "z.txt"))
    end
    # --- options ---
    @test startswith(Juango.url(Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", use_ssl = false, querystring_auth = false), "a"), "http://b.s3.")
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", signature_version = "s3")
    @test Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", signature_version = "s3v4") isa Juango.S3Storage
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", multipart_chunksize = 1024)
    @test Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", verify = false, proxies = Dict("https" => "http://p:3128")).proxies ==
          Dict("https" => "http://p:3128")

    # --- the credential chain (no AWS_* variables, no ~/.aws: files in a temporary folder) ---
    dir = mktempdir()
    credfile, conffile = joinpath(dir, "credentials"), joinpath(dir, "config")
    write(credfile, "[default]\naws_access_key_id = $S3_AK\naws_secret_access_key = $S3_SK\n\n[other]\naws_access_key_id = PROFKEY\n" *
                    "aws_secret_access_key = profsecret\naws_session_token = proftok\n")
    write(conffile, "[profile cfgonly]\naws_access_key_id = CFGKEY\naws_secret_access_key = cfgsecret\nregion = eu-west-1\n")
    clean = ["AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing, "AWS_SESSION_TOKEN" => nothing, "AWS_PROFILE" => nothing,
             "AWS_WEB_IDENTITY_TOKEN_FILE" => nothing, "AWS_ROLE_ARN" => nothing, "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI" => nothing,
             "AWS_CONTAINER_CREDENTIALS_FULL_URI" => nothing, "AWS_CONTAINER_AUTHORIZATION_TOKEN" => nothing,
             "AWS_SHARED_CREDENTIALS_FILE" => credfile, "AWS_CONFIG_FILE" => conffile, "AWS_EC2_METADATA_DISABLED" => "true"]
    mk(; kw...) = Juango.S3Storage(; bucket_name = "media", access_key = nothing, secret_key = nothing, security_token = nothing, kw...)
    withenv(clean...) do
        c = mk().creds
        @test c.access_key == S3_AK && c.source === :profile && c.token === nothing
        c = mk(session_profile = "other").creds
        @test (c.access_key, c.secret_key, c.token) == ("PROFKEY", "profsecret", "proftok")
        withenv("AWS_PROFILE" => "cfgonly") do
            @test mk().creds.access_key == "CFGKEY"
        end
        @test_throws Juango.ImproperlyConfigured mk(session_profile = "missing")
        withenv("AWS_ACCESS_KEY_ID" => "ENVKEY", "AWS_SECRET_ACCESS_KEY" => "envsecret", "AWS_SESSION_TOKEN" => "envtok") do
            c = mk().creds
            @test (c.access_key, c.token, c.source) == ("ENVKEY", "envtok", :static)
            @test mk(access_key = "given", secret_key = "x").creds.access_key == "given"
        end
        withenv("AWS_SHARED_CREDENTIALS_FILE" => joinpath(dir, "none"), "AWS_CONFIG_FILE" => joinpath(dir, "none")) do
            @test_throws Juango.ImproperlyConfigured mk()
        end
    end

    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE, :DATA_UPLOAD_MAX_MEMORY_SIZE, :DATA_UPLOAD_MAX_NUMBER_FIELDS))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_s3)], MIDDLEWARE = Any[], DATA_UPLOAD_MAX_MEMORY_SIZE = nothing,
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)   # (the parts are 5 MiB; Juango reads a body without a Content-Type as a form)
        with_live_server(static = false) do srv
            st = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url,
                                  multipart_threshold = 5 * 1024 * 1024, multipart_chunksize = 5 * 1024 * 1024, object_parameters = Dict("Cache-Control" => "no-cache"))
            # --- multipart: bytes, then a stream read a part at a time ---
            big = rand(UInt8, 11 * 1024 * 1024 + 17)
            empty!(FAKE_S3_LOG)
            @test Juango.save_file(st, "big/one.bin", big) == "big/one.bin"
            @test [(l[1], l[3]) for l in FAKE_S3_LOG] == [("POST", "big/one.bin"), ("PUT", "big/one.bin"), ("PUT", "big/one.bin"), ("PUT", "big/one.bin"), ("POST", "big/one.bin")]
            @test FAKE_S3["media/big/one.bin"][1] == big && FAKE_S3["media/big/one.bin"][2]["cache-control"] == "no-cache"
            @test read(st, "big/one.bin") == big && size(st, "big/one.bin") == length(big) && isempty(FAKE_S3_UPLOADS)
            empty!(FAKE_S3_LOG)
            Juango.save_file(st, "big/two.bin", IOBuffer(big))
            @test count(l -> l[1] == "PUT", FAKE_S3_LOG) == 3 && FAKE_S3["media/big/two.bin"][1] == big
            # (exactly one part's worth; and a small stream is a single PUT)
            Juango.save_file(st, "big/three.bin", IOBuffer(big[1:5*1024*1024]))
            @test FAKE_S3["media/big/three.bin"][1] == big[1:5*1024*1024]
            empty!(FAKE_S3_LOG)
            Juango.save_file(st, "small.txt", IOBuffer("tiny"))
            @test [l[1] for l in FAKE_S3_LOG] == ["PUT"] && String(read(st, "small.txt")) == "tiny"
            # (a refused upload leaves nothing behind)
            wrong = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url,
                                     multipart_threshold = 5 * 1024 * 1024, multipart_chunksize = 5 * 1024 * 1024)
            FAKE_S3_KEYS[S3_AK] = "changed-midway"
            try
                @test_throws ErrorException Juango.save_file(wrong, "big/fail.bin", big)
            finally
                FAKE_S3_KEYS[S3_AK] = S3_SK
            end
            @test !haskey(FAKE_S3, "media/big/fail.bin")
            # --- AWS_IS_GZIPPED: css is gzipped (Content-Encoding: gzip), a png isn't; reading unzips ---
            gz = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url, gzip = true)
            css = repeat("body { color: red; }\n", 200)
            empty!(FAKE_S3_LOG)
            Juango.save_file(gz, "s/site.css", css)
            @test FAKE_S3_LOG[end][4]["content-encoding"] == "gzip" && length(FAKE_S3["media/s/site.css"][1]) < length(css)
            @test String(transcode(Juango.CodecZlib.GzipDecompressor, FAKE_S3["media/s/site.css"][1])) == css
            @test String(read(gz, "s/site.css")) == css
            Juango.save_file(gz, "s/a.png", UInt8[1, 2, 3])
            @test !haskey(FAKE_S3_LOG[end][4], "content-encoding") && FAKE_S3["media/s/a.png"][1] == UInt8[1, 2, 3]
            Juango.save_file(gz, "s/b.js", IOBuffer("var a = 1;"))
            @test FAKE_S3_LOG[end][4]["content-encoding"] == "gzip" && String(read(gz, "s/b.js")) == "var a = 1;"
            # --- role credentials: ECS, the EC2 metadata service, a web identity; used for requests and pre-signed URLs ---
            tokfile = joinpath(dir, "webtoken")
            write(tokfile, "oidc-token-123\n")
            for (envs, src) in [(["AWS_CONTAINER_CREDENTIALS_FULL_URI" => srv.url * "/ecs-creds/v2", "AWS_CONTAINER_AUTHORIZATION_TOKEN" => "ecs-auth"], :container),
                                (["AWS_EC2_METADATA_DISABLED" => "false", "AWS_EC2_METADATA_SERVICE_ENDPOINT" => srv.url], :instance),
                                (["AWS_WEB_IDENTITY_TOKEN_FILE" => tokfile, "AWS_ROLE_ARN" => "arn:aws:iam::123:role/r", "AWS_ENDPOINT_URL_STS" => srv.url * "/sts"], :web_identity)]
                withenv(clean..., "AWS_SHARED_CREDENTIALS_FILE" => joinpath(dir, "none"), "AWS_CONFIG_FILE" => joinpath(dir, "none"), envs...) do
                    empty!(FAKE_CRED_LOG)
                    rs = mk(endpoint_url = srv.url)
                    @test rs.creds.source === src && isempty(FAKE_CRED_LOG)            # (fetched when first used)
                    empty!(FAKE_S3_LOG)
                    Juango.save_file(rs, "role/$src.txt", "via role")
                    @test FAKE_S3_LOG[end][4]["x-amz-security-token"] == "roletoken" && String(read(rs, "role/$src.txt")) == "via role"
                    @test rs.creds.access_key == "ASIAROLE" && rs.creds.expires > Dates.now(Dates.UTC)
                    n = length(FAKE_CRED_LOG)
                    @test n >= 1 && occursin("X-Amz-Security-Token=roletoken", Juango.url(rs, "role/$src.txt"))
                    @test length(FAKE_CRED_LOG) == n                                   # (not fetched again while valid)
                    src === :container && @test FAKE_CRED_LOG[1] == (:ecs, "ecs-auth")
                    src === :web_identity && @test FAKE_CRED_LOG[1] == (:sts, "arn:aws:iam::123:role/r", "oidc-token-123")
                    src === :instance && @test FAKE_CRED_LOG[end] == (:imds, "meta-data/iam/security-credentials/my-role")
                    rs.creds.expires = Dates.now(Dates.UTC) + Dates.Minute(1)         # (about to expire: fetched again)
                    Juango.exists(rs, "role/$src.txt")
                    @test length(FAKE_CRED_LOG) > n
                end
            end
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE], DATA_UPLOAD_MAX_MEMORY_SIZE = old[:DATA_UPLOAD_MAX_MEMORY_SIZE],
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = old[:DATA_UPLOAD_MAX_NUMBER_FIELDS])
        empty!(FAKE_S3)
    end
end
