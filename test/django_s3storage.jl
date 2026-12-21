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
const FAKE_S3_LOCK = ReentrantLock()
const FAKE_SSO_OIDC = Ref{Any}(500)                                          # (#594: SSO OIDC CreateToken's answer)
const FAKE_S3_INFLIGHT = [0, 0]                                           # (#590: parts being uploaded now, and the most at once)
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
    # (#594) SSO OIDC's CreateToken (a token refresh): the answer FAKE_SSO_OIDC holds, a Dict or an HTTP status
    if bucket == "token"
        push!(FAKE_CRED_LOG, (:oidc, req.method, Juango.JSON.parse(String(copy(req.body)))))
        a = FAKE_SSO_OIDC[]
        return a isa Integer ? HttpResponse("{}"; status = a) : JsonResponse(a)
    end
    # (#590) IAM Identity Center's GetRoleCredentials
    if bucket == "federation"
        push!(FAKE_CRED_LOG, (:sso, Juango.header(req, "x-amz-sso_bearer_token"), get(req.GET, "role_name", ""), get(req.GET, "account_id", "")))
        Juango.header(req, "x-amz-sso_bearer_token") == "sso-access-token" || return HttpResponse(""; status = 401)
        c = fake_role_creds()
        return JsonResponse(Dict("roleCredentials" => Dict("accessKeyId" => c["AccessKeyId"], "secretAccessKey" => c["SecretAccessKey"],
                                                           "sessionToken" => c["Token"], "expiration" => round(Int, (time() + 3600) * 1000))))
    end
    q = Pair{String,String}[string(k) => string(v) for (k, v) in pairs(req.GET)]
    host = Juango.header(req, "host")
    auth2 = something(Juango.header(req, "authorization"), "")
    if (sig2 = get(req.GET, "Signature", nothing)) !== nothing || startswith(auth2, "AWS ")
        # (#590) Signature Version 2: the Authorization header, or a pre-signed URL's AWSAccessKeyId/Expires/Signature
        res = Juango.s3_uriencode(req.path; path = true)
        if sig2 !== nothing
            q2 = [p for p in q if !(p.first in ("AWSAccessKeyId", "Expires", "Signature"))]
            want = Juango.sigv2_signature(req.method, res, q2, [p for p in q2 if startswith(p.first, "x-amz-")]; secret_key = FAKE_S3_KEYS[req.GET["AWSAccessKeyId"]], date = req.GET["Expires"])
            want == sig2 || return HttpResponse("<Error><Code>SignatureDoesNotMatch</Code></Error>"; status = 403)
            time() > parse(Int, req.GET["Expires"]) && return HttpResponse("<Error><Code>AccessDenied</Code></Error>"; status = 403)
        else
            ak, sg = split(auth2[5:end], ':'; limit = 2)
            haskey(FAKE_S3_KEYS, ak) || return HttpResponse("<Error><Code>InvalidAccessKeyId</Code></Error>"; status = 403)
            hs = [String(k) => String(v) for (k, v) in req.headers if startswith(k, "x-amz-") || k in ("content-type", "content-md5")]
            want = Juango.sigv2_signature(req.method, res, q, hs; secret_key = FAKE_S3_KEYS[ak], date = Juango.header(req, "date"))
            want == sg || return HttpResponse("<Error><Code>SignatureDoesNotMatch</Code></Error>"; status = 403)
        end
    elseif (sig = get(req.GET, "X-Amz-Signature", nothing)) !== nothing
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
        n = parse(Int, req.GET["partNumber"])
        # (#590: parts may come at once; how many at most is kept)
        lock(FAKE_S3_LOCK) do
            FAKE_S3_INFLIGHT[1] += 1
            FAKE_S3_INFLIGHT[2] = max(FAKE_S3_INFLIGHT[2], FAKE_S3_INFLIGHT[1])
        end
        sleep(0.2)
        lock(FAKE_S3_LOCK) do
            FAKE_S3_INFLIGHT[1] -= 1
            parts = FAKE_S3_UPLOADS[req.GET["uploadId"]]
            length(parts) < n && resize!(parts, n)
            parts[n] = copy(req.body)
        end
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
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", signature_version = "s3v5")     # (#590: "s3" is Signature Version 2 now)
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
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)   # (the parts are 5 MiB)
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

# --- #590: encrypted PEM keys, CloudFront custom policies, Signature Version 2, parallel multipart uploads and
# transfer config, credential_process and IAM Identity Center (SSO) profiles ----------------------------------------
# (the key above encrypted by `openssl pkcs8 -topk8 -v2 aes128 -v2prf hmacWithSHA1`, `openssl rsa -aes192 -traditional` and
#  Python cryptography's BestAvailableEncryption: PBES2, PBKDF2-HMAC-SHA256, AES-256-CBC)
const S3_KEY_P8_AES256 = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIIC5TBfBgkqhkiG9w0BBQ0wUjAxBgkqhkiG9w0BBQwwJAQQ8mVe+RMBAPw15Cfw
QdBk6gICCAAwDAYIKoZIhvcNAgkFADAdBglghkgBZQMEASoEEGINSskw7j4/fhs6
pSLh07AEggKAhm97VREcdoBqygCBTYI5J9TLlscgvVBCvhqAWuJfXQd86YQWM5bz
SJs3UhkmZYCpebW4OpX9AEX0tmTuwEw5xKRfHq5NjDq7N8ESqShELiHGdPWe+uBr
Dm9P2QU6R/tUB98ncA1M7NbswBBxCEhRDvobDvQn3ArMc8QRRO3wMBl4R3MbI2qE
kwj8GKoJN0CYfd8LjiMKYmD7Lh8BmOsZmAVZIo+Nqp4jm8fbXHapVg0x8M1mhfKl
yjNTJXITRjyLNqbLUdFefge93oe5imO2Rwwe0UCNXRkL/4Kac3Q4ldev+fz4BMV2
MI72SiSGkFC0eLE/pAdLv4fdJ2wht4EHRxjWyfhwhOgKZsNU3iHDRaRfwm7JkslH
rWNBmFNaq+Tf7YycDJtf8lPDXgRTNdx2IB8CBRRQXfbVBLC4jg+SCc2GYAt8QoBl
yZ4QieRQ+3ztoo07vbwh1Gq3FYvLWLTyV+BgV1eX3KjzTgepoKMO3dfrV7zmwfRf
ydGmIV9UNAD40jHLKyBss1ACBEUqLUL9hT7l53ohGM20vmjTqhpdaqRi2XuvTFXI
6cIoL/tEvM+iMccPp6g6X83PhMjcE9A9iWo++MBDn4YtlKoeNCxCvGR10gnAd1GL
b5AsA89p1w2QzPdhK5wI3+rEl1s7VDMHva23EC/i8vWkWtsRCZ7XaKYHKmh0HAuf
5SE4ES7QUK7Wl8zHm8Enamysb3DuTj77ue1ih2jNHdlWUDv6BiwZs8Rg5odmmuaO
Wmr9haP8NwpxdBoy8bGNZcvQTebQ7CiAsXBXmXnGZ3GgdIhHlcwjzIOcHDyOve6/
KZ/AoJ05+rxu3KiM1peCjU169aqPzEyi3g==
-----END ENCRYPTED PRIVATE KEY-----
"""
const S3_KEY_P8_AES128_SHA1 = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIIC1zBRBgkqhkiG9w0BBQ0wRDAjBgkqhkiG9w0BBQwwFgQQCaVlEoKFFnaa4RC+
2Dd7RAICA+gwHQYJYIZIAWUDBAECBBCdG17AVG7BpDpFTvHolEuABIICgPSSoXBJ
i4YRgme7+5/QYYrQ7Dzx07GcfEszD9dzexL5rzgzG+vlryaxz/Eo3zWutaHSxF/c
/W0Cw152cFoWXu8ERXmE2GrQXvyA3DCRdxaDCljFW8HwVHz0Bp2i9pEYZ+WDaBMA
2Fo01NUVdlhyLyYckM6EcY0Bthw1LKXCOS9IgkKVfvWitPYvHyckT3bRZ9zc9XXx
j8HPOEEe0+31gAHzZ2UJrquire/S98v1i0onqgcmku/iQpejByatluYFPNhe5gI/
g3HCCT3PVflSTKgGbdNpXzfyBmcs9vUo6RbfppTeAfwAIXXUYN1dE4WcrQTs5D7u
0DqnzNmGFvSCvzS9pInmOiwJv9iHByFQRHB+ilrfMEOSzHUgNkGi66dXIAv2d5/2
2yjGZmboUJd+XkO74Ao7mARHb+GOpwY7XwD/A67qUz8H5uXeIL0gyaMeKraGHzS3
bzt28k6xlPAD/tFyZdqFO+tjcgRAl6kLB/z8Sfd9mqADJCi+0JRD3VnwPMOigm/0
bBxEIsMY+hd6T9WOUHQdIkR6BYroy74jfoHK1sK07EjQ2kKl7GWmMPn5Vgsb2v5a
QlBhI5iKbHZWH6LdSjZkWEhdwXVQD6SfiJj2O5Cr1HajFf9L8ZfFZfVjTiXMNJtI
JGHPf4IVTZqjL/KT1inwIkhX1n58/w2CiEHCbVVr4axSE2xnr5zcXj+s/bcTp5wQ
Sb8GyHfELwrrx3nQ5PLa0i9eVIpvgnMu1QCA+mR/prKBH8rD5lySL7Zd5RqrqYxg
Kf6ZzY3L8j/O2d43EQyDrY62ri2xwUq7P76Mrn1pQB8X1nqnxYblZKA2Oo2P5UfN
MC2aa8Zsw4WnB0c=
-----END ENCRYPTED PRIVATE KEY-----
"""
const S3_KEY_TRAD_AES192 = """
-----BEGIN RSA PRIVATE KEY-----
Proc-Type: 4,ENCRYPTED
DEK-Info: AES-192-CBC,570485E86BB37C09D5E7C9B842A21199

A186+E0E+hSLnbdv4NJaEYeSIQzWB6uc0ArZfQpsm5ttWjRIQGGcaHB7kOjyib0Q
ieXUQoL4PLBVeWCWl3HsUooWWP42268yKy4u5y1JllTvoVbRVMRfQ5bvYxkb0UbW
JfZoNAjWJlR39pl3Fvyxm/VRXJNh0s84n3KLW+0Cl5kNsCc3VvGOWl3kYqGeB0CK
BuplTNYTsTR5JT64+vqgCiz1UNg17TpyJdEni20F3C9bZYhJRkoP0cK8AgqSNmKo
whfvzk0NbyKwmGaGDaISt8VqHG4q5C94alwH5IzuOYrD1Q9y9GR9iXKo0YoiVKXf
bxyFRzrZCIO8d1XfaN42Y1fxlJua1WROW+EyDG09sI7xidLDBZQnXJBZoxZcGI2f
SuK1Axj3qPjAfK4p6WrVaOSDiBSgXxZVSU3Vj5vG6xx5GZ3rcRB3kKEImf2uclbw
6rw83heHRnllzvlHl2Gsv53ksSEji+EagKWOF41reI1yqI4lEiWXISH/PxMjtrfK
viL4CZJR6nOfoKoqirz0pwYnYkBm7CoMB6sp+yzgAQSkty5wTH32ZMPpO27Sliru
b6l/vKXeb+iKf2rLK7uCCdOgy1mCU5W0B38kygzaW7Ki4KdeMFX59ZEJ8shCeoqD
jOiOUcG9bmX8oXDLuqoOmraC7+4jnX/9rddBwJbMiPIraHRZA3XGWwBgHVTq0djo
Icyjye7pW1shJZE8rLCmYF5dKAm44oFejhbwkt9j8+yL9MlSA2idJHIrPOVxVKuo
nWCG5BRSHAE++MgaTbx4Q5yBaI+KGixiiilhp6UDjRQFL2C76GUOChugZCIlBxf8
-----END RSA PRIVATE KEY-----
"""
@testset "django-storages: encrypted keys, CloudFront policies, SigV2, parallel multipart, credential_process, SSO (#590)" begin
    # --- PBKDF2 (RFC 6070's HMAC-SHA1 vector) ---
    @test bytes2hex(Juango.pbkdf2("password", "salt", 4096; dklen = 20, digest = "sha1")) ==
          "4b007901b765489abead49d926f721d065a429c1"
    # --- encrypted keys: the same key as the plain one, with the password; refused without it or with a wrong one ---
    k = Juango.rsa_private_key(S3_CF_KEY)
    @test Juango.rsa_private_key(S3_KEY_P8_AES256; password = "secret3") == k
    @test Juango.rsa_private_key(S3_KEY_P8_AES128_SHA1; password = "secret1") == k
    @test Juango.rsa_private_key(S3_KEY_TRAD_AES192; password = "secret2") == k
    @test_throws Juango.ImproperlyConfigured Juango.rsa_private_key(S3_KEY_P8_AES256)
    @test_throws Juango.ImproperlyConfigured Juango.rsa_private_key(S3_KEY_TRAD_AES192)
    err = try Juango.rsa_private_key(S3_KEY_P8_AES256; password = "wrong") catch e; e end
    @test err isa Juango.ImproperlyConfigured && occursin("password", sprint(showerror, err))
    cf = Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", custom_domain = "d111111abcdef8.cloudfront.net", location = "m",
                          cloudfront_key = S3_KEY_P8_AES256, cloudfront_key_password = "secret3", cloudfront_key_id = "K2JCJMDEHXQW5F")
    @test cf.cloudfront_key == k
    override_settings(AWS_STORAGE_BUCKET_NAME = "b", AWS_ACCESS_KEY_ID = "k", AWS_SECRET_ACCESS_KEY = "s", AWS_S3_CUSTOM_DOMAIN = "cdn.y",
                      AWS_CLOUDFRONT_KEY = S3_KEY_TRAD_AES192, AWS_CLOUDFRONT_KEY_PASSWORD = "secret2", AWS_CLOUDFRONT_KEY_ID = "KID") do
        @test Juango.S3Storage().cloudfront_key == k
    end
    # --- CloudFront custom policies (botocore's build_policy; the signature as Python cryptography makes it) ---
    pol = Juango.cloudfront_policy("https://d111111abcdef8.cloudfront.net/m/*"; expires = DateTime(2026, 1, 1), starts = DateTime(2025, 12, 31, 23),
                                   ip_address = "192.0.2.1")
    @test pol == "{\"Statement\":[{\"Resource\":\"https://d111111abcdef8.cloudfront.net/m/*\",\"Condition\":{\"DateLessThan\":{\"AWS:EpochTime\":1767225600}," *
                 "\"IpAddress\":{\"AWS:SourceIp\":\"192.0.2.1/32\"},\"DateGreaterThan\":{\"AWS:EpochTime\":1767222000}}}]}"
    want_sig = "zNWBQkKlsOh1FL8j9p5yBroQLztF897PzuldFo5gyBiThU-nyX01ds84JU3fBc-RfUaC1ucxBd2Ujpt0Ydf5~lL2zT8TOYu~EPxQtzC-tKkrsPmXiqgKVI32yconWcZ01RXPxfpED-vXEnfOrVmJ1TAgV3DPXpDvOWNl3tmke6o_"
    want_pol = "eyJTdGF0ZW1lbnQiOlt7IlJlc291cmNlIjoiaHR0cHM6Ly9kMTExMTExYWJjZGVmOC5jbG91ZGZyb250Lm5ldC9tLyoiLCJDb25kaXRpb24iOnsiRGF0ZUxlc3NUaGFuIjp7IkFXUzpFcG9jaFRpbWUiOjE3NjcyMjU2MDB9LCJJcEFkZHJlc3MiOnsiQVdTOlNvdXJjZUlwIjoiMTkyLjAuMi4xLzMyIn0sIkRhdGVHcmVhdGVyVGhhbiI6eyJBV1M6RXBvY2hUaW1lIjoxNzY3MjIyMDAwfX19XX0_"
    @test Juango.url(cf, "a.png"; expire = 3600, time = DateTime(2025, 12, 31, 23), starts = DateTime(2025, 12, 31, 23), ip_address = "192.0.2.1",
                     resource = "https://d111111abcdef8.cloudfront.net/m/*") ==
          "https://d111111abcdef8.cloudfront.net/m/a.png?Policy=$want_pol&Signature=$want_sig&Key-Pair-Id=K2JCJMDEHXQW5F"
    @test Juango.cloudfront_signed_url("https://x/a", k, "K"; policy = pol) == "https://x/a?Policy=$want_pol&Signature=$want_sig&Key-Pair-Id=K"
    @test occursin("?Expires=", Juango.url(cf, "a.png"))                       # (still canned without them)
    # --- Signature Version 2: AWS's examples (the S3 developer guide's "REST authentication" johnsmith requests) ---
    @test Juango.sigv2_signature("GET", "/johnsmith/photos/puppy.jpg", Pair{String,String}[], ["Host" => "johnsmith.s3.amazonaws.com"];
                                 secret_key = S3_SK, date = "Tue, 27 Mar 2007 19:36:42 +0000") == "bWq2s1WEIj+Ydj0vQ697zp+IXMU="
    @test Juango.sigv2_signature("PUT", "/johnsmith/photos/puppy.jpg", Pair{String,String}[], ["Content-Type" => "image/jpeg", "Content-Length" => "94328"];
                                 secret_key = S3_SK, date = "Tue, 27 Mar 2007 21:15:45 +0000") == "MyyxeRY7whkBe+bq8fHCL/2kKUg="
    @test Juango.sigv2_signature("GET", "/johnsmith/photos/puppy.jpg", Pair{String,String}[], Pair{String,String}[];
                                 secret_key = S3_SK, date = "1175139620") == "NpgCjnDzrM+WFzoENXmpNDUsSn8="
    v2 = Juango.S3Storage(; bucket_name = "johnsmith", access_key = S3_AK, secret_key = S3_SK, signature_version = "s3")
    @test v2.signature_version == "s3" &&
          Juango.presigned_url(v2, "GET", "photos/puppy.jpg"; expire = 1175139620 - 1175049620, time = Dates.unix2datetime(1175049620)) ==
          "https://johnsmith.s3.us-east-1.amazonaws.com/photos/puppy.jpg?AWSAccessKeyId=AKIAIOSFODNN7EXAMPLE&Expires=1175139620&Signature=NpgCjnDzrM%2BWFzoENXmpNDUsSn8%3D"
    # --- transfer config ---
    t = Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", transfer_config = Dict(:multipart_threshold => 6 * 1024 * 1024, :max_concurrency => 3))
    @test (t.multipart_threshold, t.multipart_chunksize, t.max_concurrency) == (6 * 1024 * 1024, 8 * 1024 * 1024, 3)
    @test Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", transfer_config = (use_threads = false,)).max_concurrency == 1
    @test Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", transfer_config = Dict(:max_concurrency => 3), max_concurrency = 5).max_concurrency == 5
    @test_throws Juango.ImproperlyConfigured Juango.S3Storage(; bucket_name = "b", access_key = "k", secret_key = "s", transfer_config = Dict(:nope => 1))
    override_settings(AWS_STORAGE_BUCKET_NAME = "b", AWS_ACCESS_KEY_ID = "k", AWS_SECRET_ACCESS_KEY = "s", AWS_S3_TRANSFER_CONFIG = Dict("max_concurrency" => 2)) do
        @test Juango.S3Storage().max_concurrency == 2
    end

    dir = mktempdir()
    clean = ["AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing, "AWS_SESSION_TOKEN" => nothing, "AWS_PROFILE" => nothing,
             "AWS_WEB_IDENTITY_TOKEN_FILE" => nothing, "AWS_ROLE_ARN" => nothing, "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI" => nothing,
             "AWS_CONTAINER_CREDENTIALS_FULL_URI" => nothing, "AWS_SHARED_CREDENTIALS_FILE" => joinpath(dir, "credentials"),
             "AWS_CONFIG_FILE" => joinpath(dir, "config"), "AWS_EC2_METADATA_DISABLED" => "true", "HOME" => dir]
    exp = Dates.format(Dates.now(Dates.UTC) + Dates.Hour(1), dateformat"yyyy-mm-dd\THH:MM:SS") * "Z"
    write(joinpath(dir, "credentials"), "[proc]\ncredential_process = printf '%s' '{\"Version\": 1, \"AccessKeyId\": \"ASIAROLE\", " *
                                        "\"SecretAccessKey\": \"rolesecret\", \"SessionToken\": \"roletoken\", \"Expiration\": \"$exp\"}'\n" *
                                        "[badproc]\ncredential_process = false\n")
    write(joinpath(dir, "config"), "[profile sso]\nsso_session = corp\nsso_account_id = 111122223333\nsso_role_name = Dev\n\n" *
                                   "[sso-session corp]\nsso_start_url = https://corp.awsapps.com/start\nsso_region = eu-west-1\n\n" *
                                   "[profile ssolegacy]\nsso_start_url = https://legacy.awsapps.com/start\nsso_region = us-east-1\n" *
                                   "sso_account_id = 444455556666\nsso_role_name = Ops\n")
    mkpath(joinpath(dir, ".aws", "sso", "cache"))
    tokexp = Dates.format(Dates.now(Dates.UTC) + Dates.Hour(8), dateformat"yyyy-mm-dd\THH:MM:SS") * "Z"
    write(joinpath(dir, ".aws", "sso", "cache", bytes2hex(Juango.SHA.sha1("corp")) * ".json"),
          "{\"accessToken\": \"sso-access-token\", \"expiresAt\": \"$tokexp\", \"region\": \"eu-west-1\"}")
    write(joinpath(dir, ".aws", "sso", "cache", bytes2hex(Juango.SHA.sha1("https://legacy.awsapps.com/start")) * ".json"),
          "{\"accessToken\": \"old-token\", \"expiresAt\": \"2020-01-01T00:00:00Z\"}")
    mk(; kw...) = Juango.S3Storage(; bucket_name = "media", access_key = nothing, secret_key = nothing, security_token = nothing, kw...)

    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE, :DATA_UPLOAD_MAX_MEMORY_SIZE, :DATA_UPLOAD_MAX_NUMBER_FIELDS))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_s3)], MIDDLEWARE = Any[], DATA_UPLOAD_MAX_MEMORY_SIZE = nothing, DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)
        with_live_server(static = false) do srv
            # --- Signature Version 2 against the small S3: save, read, list, delete, a pre-signed URL ---
            st = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url, signature_version = "s3",
                                  security_token = "tok2", default_acl = "private")
            empty!(FAKE_S3_LOG)
            @test Juango.save_file(st, "v2/a b.txt", "via v2") == "v2/a b.txt"
            @test !haskey(FAKE_S3_LOG[end][4], "x-amz-content-sha256") && FAKE_S3_LOG[end][4]["x-amz-security-token"] == "tok2"
            @test String(read(st, "v2/a b.txt")) == "via v2" && Juango.exists(st, "v2/a b.txt") && Juango.listdir(st, "v2") == (String[], ["a b.txt"])
            u = Juango.url(st, "v2/a b.txt")
            @test occursin("AWSAccessKeyId=", u) && occursin("x-amz-security-token=tok2", u)
            r = Juango.HTTP.get(u; status_exception = false)
            @test r.status == 200 && String(r.body) == "via v2"
            @test Juango.HTTP.get(replace(u, r"Signature=[^&]+" => "Signature=AAAA"); status_exception = false).status == 403
            wrong = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = "nope", endpoint_url = srv.url, signature_version = "s3")
            @test_throws ErrorException Juango.save_file(wrong, "v2/x.txt", "x")
            Juango.delete_file(st, "v2/a b.txt")
            @test !Juango.exists(st, "v2/a b.txt")
            # (a multipart upload signs its uploads/uploadId/partNumber subresources)
            mp = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url, signature_version = "s3",
                                  multipart_threshold = 5 * 1024 * 1024, multipart_chunksize = 5 * 1024 * 1024)
            big = rand(UInt8, 10 * 1024 * 1024 + 5)
            Juango.save_file(mp, "v2/big.bin", big)
            @test FAKE_S3["media/v2/big.bin"][1] == big
            # --- parallel parts: several at once by default, one at a time with use_threads = false ---
            big = rand(UInt8, 20 * 1024 * 1024 + 3)
            par = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url,
                                   transfer_config = Dict(:multipart_threshold => 5 * 1024 * 1024, :multipart_chunksize => 5 * 1024 * 1024, :max_concurrency => 4))
            FAKE_S3_INFLIGHT .= 0
            Juango.save_file(par, "par/big.bin", IOBuffer(big))
            @test FAKE_S3["media/par/big.bin"][1] == big && FAKE_S3_INFLIGHT[2] > 1 && FAKE_S3_INFLIGHT[2] <= 4
            seq = Juango.S3Storage(; bucket_name = "media", access_key = S3_AK, secret_key = S3_SK, endpoint_url = srv.url,
                                   transfer_config = Dict(:multipart_threshold => 5 * 1024 * 1024, :multipart_chunksize => 5 * 1024 * 1024, :use_threads => false))
            FAKE_S3_INFLIGHT .= 0
            Juango.save_file(seq, "par/seq.bin", big)
            @test FAKE_S3["media/par/seq.bin"][1] == big && FAKE_S3_INFLIGHT[2] == 1
            # (a part refused midway: the upload is aborted and the error is S3's)
            FAKE_S3_KEYS[S3_AK] = "changed-midway"
            try
                err = try Juango.save_file(par, "par/fail.bin", big) catch e; e end
                @test err isa ErrorException && occursin("403", err.msg)
            finally
                FAKE_S3_KEYS[S3_AK] = S3_SK
            end
            @test !haskey(FAKE_S3, "media/par/fail.bin") && isempty(FAKE_S3_UPLOADS)
            # --- credential_process and SSO profiles ---
            withenv(clean..., "AWS_ENDPOINT_URL_SSO" => srv.url) do
                pc = mk(session_profile = "proc", endpoint_url = srv.url)
                @test pc.creds.source === :process
                Juango.save_file(pc, "proc.txt", "p")
                @test pc.creds.access_key == "ASIAROLE" && pc.creds.token == "roletoken" && pc.creds.expires > Dates.now(Dates.UTC)
                @test FAKE_S3_LOG[end][4]["x-amz-security-token"] == "roletoken"
                @test_throws ErrorException Juango.save_file(mk(session_profile = "badproc", endpoint_url = srv.url), "x.txt", "x")
                empty!(FAKE_CRED_LOG)
                sc = mk(session_profile = "sso", endpoint_url = srv.url)
                @test sc.creds.source === :sso && isempty(FAKE_CRED_LOG)
                Juango.save_file(sc, "sso.txt", "s")
                @test FAKE_CRED_LOG == [(:sso, "sso-access-token", "Dev", "111122223333")]
                @test sc.creds.access_key == "ASIAROLE" && String(read(sc, "sso.txt")) == "s" && length(FAKE_CRED_LOG) == 1
                withenv("AWS_PROFILE" => "sso") do
                    @test mk().creds.source === :sso
                end
                err = try Juango.save_file(mk(session_profile = "ssolegacy", endpoint_url = srv.url), "x.txt", "x") catch e; e end
                @test err isa ErrorException && occursin("aws sso login", err.msg)
            end
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE], DATA_UPLOAD_MAX_MEMORY_SIZE = old[:DATA_UPLOAD_MAX_MEMORY_SIZE],
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = old[:DATA_UPLOAD_MAX_NUMBER_FIELDS])
        empty!(FAKE_S3)
    end
end

# --- #594: DES and Triple DES encrypted keys (the key above, by `openssl pkcs8 -topk8 -v2 des3 -v2prf hmacWithSHA256`,
# `-v1 PBE-SHA1-3DES` (PKCS#12's), `-v1 PBE-MD5-DES` (PBES1, with the legacy provider) and `openssl rsa -des3 -traditional`) ---
const S3_KEY_P8_DES3 = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIIC3DBWBgkqhkiG9w0BBQ0wSTAxBgkqhkiG9w0BBQwwJAQQVc108CnRYp/L3P8m
3GxJtAICCAAwDAYIKoZIhvcNAgkFADAUBggqhkiG9w0DBwQI45YhZwyGAZYEggKA
5RdtanEsc67XHuPhUDrN4TaT6i6Xpm+DMwc4DEtABSedes97Zeil/0ZZNlQMYC+d
Dm6aH5lUFLTvI79S8ZcOx9E+kha/xVvoru6ZhqBlxgW9xLIbv8qh9RGqHsy6izmQ
V7sZvWgC3f3hGZGR8YtYZeSbzguO8yB/oBDABK1203kcjtVBS6Nr7RUcJ2uF/tVE
ituTN9w1Zf9xccsZiA2XfnT86l/P0QIh0bK8a22oqiVfOzrJ5pOaaHE1tZSebVeX
lyuemdScNwkx9FPUPo4E9fm2yVddiPTFd2tCNB7v7IhqpDDmnDM1BLJfkzqawPlJ
xvXxwTmt7VgQLs0HVh7yyHGnk4VDF9JNo3I1mnJQR/etAOTwvr92MyuMS/Cg/oXv
UWbHu1ymwu1zHemmMGw8S10iOOdE3/VUW6E3s7OMXwSHvqckK1dm+UfD28VCs4Ld
I/kMaBj4zzRXpBEdfeDQbLyWOWMkH9h3BsulBR3o8cZwzJvYsSrAf6Xr4urr4mDh
XHPHwkvLlOdH6bUGfwEhdLZPXO4UW8VcmXe0HRUvgELky+h0YEX/L9eWsEBZImIZ
Aasxr0CjRzdZF2FtbGJotR/fm+2RvZhMEFZgkcdn9+7zrZ9KXxp2x04Nswhj0HCM
DBllm8//CFMFVAdwlO9VIYB/KJo82c7BLYu6hWJce3Pt1+gb7JjeWIcXMi1tUbDl
qjeEmXJB8r3YmEe4lvvckt8qbQnMNVmIcqiLBYM/qhyc2B0eKGKn2zGhS5SaloWp
cwtjcCpIJLX1lRXS5jKumffPvVhbMhTMp6pPO45WcSFGkOF3cxlIKiuatbHoVWzP
8A6RHp80P0F0Yl4aCKnY7Q==
-----END ENCRYPTED PRIVATE KEY-----
"""
const S3_KEY_P12_3DES = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIICojAcBgoqhkiG9w0BDAEDMA4ECI5wm9FkwtqoAgIIAASCAoDETFmTRUbKiOl1
fql/cSqOlTHvxnUeGwcqfIQ9MIPHAT/3Q3/MEHGrPvxA1dZfkQcqoz7XZz4XtTuX
0Tz2fRE9ysDgKk+AdmdH7qCfbIgCkAbVbky7hQl5iy6Mf1g+4Xpaih9siR+mJIty
K9//sXdLeXfPSMAVE20ASJQ0SkUxrCgYdZt+sIB3BJXxBWxHNrC3KfZABxELBs9X
vmFa8KadA1H0vtFPHDUK66op8fB+pdtoQKSJF6I1We0yXXxclPbi6I5URQpAwwzi
WwSWZrLAjtMI+Y+9oweXTMzcUV1pnACPPxxU2xBdo2oJn9+TIksbb/XDub6k3d1H
hR6HAJH/6CpBVdHXCM/dV/b9xFGbPdLZ7kez1Wmp217DBfoyWGKRzKndDPksWLWJ
evDPXOn2x6u47VYUMRjHuWUFz8zBF6M0GZfdYMYZvO6iknrj710a/8KjQTnI7IpS
elJ2T3yOOa5cxcKpb70o2uE2coTquvB0S6VDiO4Uzc5ezZ3/DXEvo6sP2chUGBCN
v+I8D4ZHVo79GcsylSR1esc2VCg7jsLC5QMXkGuyE6ULoewpZgJ/K8JxbWNf0FRf
IsaB8kql3KLAkuBZz78acYiE1sHu39ZMHeFQfQh5epc8A3e6fV++F1AoUoHfRNhC
lon863AiezTcCD4+KrtAklRnaaerZEkO4fGVuZSGHB/lQ+5L5GEgtJyMKXC0vyei
K2Z5073prcrYX2CVgiedehxUP7fIMvdJ44G85a+B3lXDXPfzR5rNeyxwKQS0f+uW
fMJROaJAIVH71h1MEkZaheop4W7mZOvJckCLRCCH/bB+uCIOIOfH6kpJJpop/hfY
h3tuxq19
-----END ENCRYPTED PRIVATE KEY-----
"""
const S3_KEY_PBES1_MD5_DES = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIICoTAbBgkqhkiG9w0BBQMwDgQIW0t7pmIvMJ4CAggABIICgKHN06QySjU05PZr
R3jwf51nH1+y5E6aISL+DGhmuM+ivOXCBi75HiHvNhQKd39n09n6FT4MYnHyWvhC
6YzXoKgKPV4zDbf2kIZAoP/uJNPUijki/EIUwSKhiJHU4R9DvihC8QCB1IQBBfAL
ta2Hn/Th6FHRtxJUR7EYwY4vNh3WaJ5Qj0X6/X+wn8Niw4momDTw8oR5bNJM+kZh
kyaZFisPPFdJepUkKAsvnrVkk0ds+6BgwJPVsNDjAgbQYuKMqXJvavCoKPGn340G
Lf/CJRZnkHjRY8YVk8UFOBgVm48Y/GHVxiezZH7AG4H/1tRMmL+arOQBDMClStgJ
OzK5AO1WhcrJ31kpNjflC9PEjXXrU+RdYGEHIvE3oelrSNbnEp3LDQSOg/tS5cfY
6PRIARyn8H+rlP7UjLOUvDp/px0usW3XBc2rFd1uKE87ZHGp2IHLA2wPCijs0H70
l2sj0QfcajsKFJ9fzqt2tCErCE83lizKFlfjUJjsoeETlurjvvjwLbror3J+btBn
tmLEaWCEtBbs55zU9Okw12/Fl40Qn4SpZOuaGbwjwjgpzHd0jK0z/H3DIm0MycBS
Nma0fIfifjn/2DCFuVkw7nLMq8/RD9dgQFUNy86V8A8bG0WgpTu7ISXzMoKbplUM
AeUs4wepzcit4LZbIGkHdoNIOOy6szP4wboMGW2J3kicECNMuUNdblEC20EKBjT5
vin61Bsmzs65THkJ8RfYnJoquM1cv2wJALbSU1DXWINps1s3q8cLANcKHip2cBkW
lLhTYBSLJIWpRxzzM4PFtIKjgWkfW+q0LUNmUsdeTDaAZxiGBSXoPiSNyK8aavQW
fIvPGcU=
-----END ENCRYPTED PRIVATE KEY-----
"""
const S3_KEY_TRAD_DES3 = """
-----BEGIN RSA PRIVATE KEY-----
Proc-Type: 4,ENCRYPTED
DEK-Info: DES-EDE3-CBC,DCC8D5161E8F92C9

kbF7SIU++l1MpF1WUYoHFzOjBEKfyOWN0uY+uFoRQiMnMmHcMn9QuMkA5f4bG/SB
kajES4ai4WAhqx87vic4i9dYb+qtn6hgSuuoPh6XGO4J0c60zaP2+gCyex/W/wZX
6sdPiWWRNISfn28kGz4nAhA+skfmVuU0n8h2Wr7XHc04YNVMe4dd29ElhSLEo3sT
Gti+63QuAEMc3nC8Sijl90vaZG7KoE7HoQZPlqdy17YB1R1RUjXz6p2ReevwV891
A6z0S4XTc/2KcOvp/C58cCjF8dKgXNWx+8P/DjOySbjZqitINze2oyudpK0m8sjs
0fKSn1n2Z9s+JhxffFvm/hFakcZg4DCTIf0zcfKtQUpSztDAR2aV+J64/s+38sH0
UUu5pUIMbxc7jCG6DCRClyPYo/UD2O8fTUeLfM4TRefDsqCyeoPSn1nkrtdsNewI
W8GqtusGcAe6+tx2fs6MPUczoj4Yr/zrsalw60ZVVUfSJIOO2kaubQRED+z1N+ZF
ffa5esnit+CQyn2O5aLuEuoWi9AawgogiLdlb7fsDgN/bym+QAhZede2lnPtFVKe
f+1Gu2zSl+0XQZxiu9oH19DsMinW9J1D3fRjPdEzGXk5yLl11iYmH89qQZtKtYDM
gAQBpczhugr3r+ERFq/uTuZgO7oES5jhRb1BpfvdYSqpeW7c1Eucx4yqv2UXjgMJ
0CIhKSGONMhgzse6/Nk7YJod1reHnSfa8Bj8q2w3y8vtv6T/NWkeBc/BGs/gPrGA
O3wETfynQrxliK7XccNCIjF87LpeQ7TGX3c8gEGIwUbZ0fjWQaOSDQ==
-----END RSA PRIVATE KEY-----
"""
@testset "django-storages: DES and Triple DES encrypted keys (#594)" begin
    k = Juango.rsa_private_key(S3_CF_KEY)
    @test Juango.rsa_private_key(S3_KEY_P8_DES3; password = "des3pw") == k
    @test Juango.rsa_private_key(S3_KEY_P12_3DES; password = "p12pw") == k
    @test Juango.rsa_private_key(S3_KEY_PBES1_MD5_DES; password = "md5des") == k
    @test Juango.rsa_private_key(S3_KEY_TRAD_DES3; password = "trad3") == k
    # (a wrong password: refused, also the one that happens to leave good padding behind)
    for (pem, pw) in ((S3_KEY_P8_DES3, "nope"), (S3_KEY_P12_3DES, "nope"), (S3_KEY_TRAD_DES3, "wrong"))
        err = try Juango.rsa_private_key(pem; password = pw) catch e; e end
        @test err isa Juango.ImproperlyConfigured && occursin("password", sprint(showerror, err))
    end
    @test_throws Juango.ImproperlyConfigured Juango.rsa_private_key(S3_KEY_TRAD_DES3)
end

# (#596: the same key, written by `openssl pkcs8 -topk8 -v2 des-cbc` and `openssl rsa -traditional -des` with the legacy provider)
const S3_KEY_P8_DES = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIIC2TBTBgkqhkiG9w0BBQ0wRjAxBgkqhkiG9w0BBQwwJAQQNcdiR0c6NsBvyHLC
PQJR3QICCAAwDAYIKoZIhvcNAgkFADARBgUrDgMCBwQIIrJhOaIuqr8EggKAlaIL
HMcjyhoo+oNXc5Y7+SoVA6qgx97pv5JpjQdD0QEOCQ+uF6S5Sr/cZu86nVIyS5bR
MLuPJDW/LzERxF/XGGudsc5F1MF0Ez49n1DDazd6Cbn4P9Rs2W42cvxWRTcp9/Nt
SP7/Faz6LEu13LhRxz+mneC84a1rU6nI/qwReg9YyxMxGyh5DGmW+1hbt60MvX9A
8uGqR9Y6xKC/+wQgMpJOVeNo8yW/Ap3lQvGUoJV15tSAJspKtd5ihvVIWHegS2mp
FOWzoXwjROFVoR8w/8GdXFufoEcUko3nj5MRjL1Brecut87/cI9HltU9gOKAzWCx
sKVGlFd8po9HR3qD9tO5eVn2TVD5gnuVlkhF6T5lrGfo66sSTfJ0VshFgrf7MjZM
Mri4kbyu44S5P+P7do63KFBeWZTkFnEUuk3OSBXaWhHsI5hR/DnFH833cP7MHF88
ePeW8yjXA3uxKyDYU0yy4QkZeotC1Zn1iVQeSijJ166vubP4NzmQDmKFq8OicEUJ
CAA1V6NnMQZqBDOQa1V4wLPBXy3LgFYT72qBKHZGscZHvECukTkhSRIVhMnhnqEd
hNdzZdMLg/v0NIi89E7L4NXWZL6mBxZHoF+aj4G2/r5npfeIVYMLJGgBganSkRX+
jHhCzOfjh3PnOE+vZgK/6RWxjNegBBhD/mPJ6pAqdc16I5n8WLTxWxgAGXMjtbDr
fKXJT2T2+JTtiAzxnqMtyDxq9wt6tQExFBBFzTaTVyXxRmj8QYQoYcVCsthfF0k1
/+JTDndFAkz+RPStkrxxB+7sz5f6c8EB/9w2kn5yFIxkHHele1BRpnK1xPs4zXWJ
NTvZUmOYCERn1p4H7A==
-----END ENCRYPTED PRIVATE KEY-----
"""
const S3_KEY_TRAD_DES = """
-----BEGIN RSA PRIVATE KEY-----
Proc-Type: 4,ENCRYPTED
DEK-Info: DES-CBC,A2998492CC470C8A

Rb3U9mousZ5AdXhiCr73aODsLlkq5X8f55po1XWkkCM7TWGPrnAopeZIWfQkrFkU
jBVNYym21TWl8C4ogcflULX+9RQoUFNsMI+AA63sIg1Fj7nFTCH2M5gwLKtkoLCa
8CTgG4Nb5lYQ+8BN0AN0y5BsQ9o8CWwLCBCIoh2U/MfRbMseaxjczMDuLCt4E31c
aOehAAnB2DI2KVg4jNoJss8o9Swop+GqazCGfv/XkRJ9FD46/s/Bd8AM/zzHcsJX
iRs5qsR4PDNXfN3mjr5MhQ0s1D9dfqkfZJdS+4hBAzQEKPfc6miPit5QOtGcMOSJ
X1PgKFVx/IqkEAV+3MSkXjATtSTpgcKopxZNoRRssioue/rVHlW+Ma62JnhMimbK
CDXwxSHSRmBJn+g73+eNxNqxStch+v5ZjQgh4visNmgBgbRnm35uDxElCpKYx7VO
vehx78JaJHP6zGzoRrsrK8096nTLaHdhwZaGsh3GR5QS8mEdyDXZ4K71ebwJn7+D
6CJz/MI4akYkZ2UOZjzLWg2thi6m5wfRRk3bvRBeDfVQq6xZecFQTMe54UL1KHdo
4LlAMh8HDMyl5FwwLMN4WyhkytqtWJIlI1Sm5JUfAd7IqDf8dSYDuz0vkhaGL38s
vXVJVW7DXFJqG7hYHGIP+6G7NyMxCVL22tluD25jlQQz7CC7qYc19UwldWbTKh1s
giapldvHxdVycMShQt9BxaGccdqhqV72ujcLNt784E5EySH1C/EMNeAQVGF76Wdh
RRmlIeMKrutcIA2fZ8uvKcdPgBpkN6PG5hxgC1TQUrXZOTJy4Cy8ig==
-----END RSA PRIVATE KEY-----
"""
@testset "django-storages: keys and signatures through OpenSSL (#596)" begin
    k = Juango.rsa_private_key(S3_CF_KEY)
    @test k isa Juango.CryptoKey && Juango.key_bits(k) == 1024 && Juango.key_is_private(k) && occursin("RSA, 1024 bits, private", repr(k))
    # (single DES, which OpenSSL_jll's default provider hasn't, in PBES2 and the traditional form too)
    @test Juango.rsa_private_key(S3_KEY_P8_DES; password = "desdes") == k
    @test Juango.rsa_private_key(S3_KEY_TRAD_DES; password = "tdes") == k
    for (pem, pw) in ((S3_KEY_P8_DES, "nope"), (S3_KEY_TRAD_DES, "nope"), (S3_KEY_PBES1_MD5_DES, "nope"))
        err = try Juango.rsa_private_key(pem; password = pw) catch e; e end
        @test err isa Juango.ImproperlyConfigured && occursin("password", sprint(showerror, err))
    end
    # (equal keys hash alike; signatures verify against the key, and not for another message)
    @test hash(Juango.rsa_private_key(S3_KEY_P8_AES256; password = "secret3")) == hash(k)
    sig = Juango.rsa_sha1_sign(k, "policy")
    @test Juango.pkey_verify(k, "SHA1", "policy", sig) && !Juango.pkey_verify(k, "SHA1", "policz", sig) && !Juango.pkey_verify(k, "SHA256", "policy", sig)
    # (the public half alone, from the modulus and exponent)
    pub = Juango.rsa_public_key(Juango.public_key_der(k)[end-132:end-5], UInt8[0x01, 0x00, 0x01])     # (the SPKI ends with n, then e = 65537)
    @test pub == k && !Juango.key_is_private(pub) && Juango.rs256_verify(pub, "m", Juango.rsa_sha256_sign(k, "m"))
    @test_throws Juango.ImproperlyConfigured Juango.rsa_private_key(S3_KEY_P8_DES)
    @test_throws Juango.ImproperlyConfigured Juango.rsa_private_key("-----BEGIN PRIVATE KEY-----
MAA=
-----END PRIVATE KEY-----
")
end

# --- #594: the IAM Identity Center (SSO) token refreshed as botocore's SSOTokenProvider (tests/unit/test_tokens.py's
# sso_provider_refresh_cases, against a small SSO OIDC), then an S3Storage whose cached token is about to expire ---
@testset "django-storages: SSO token refresh (#594)" begin
    reg = Dict("startUrl" => "https://d-123.awsapps.com/start", "region" => "us-west-2", "clientId" => "clientid",
               "clientSecret" => "YSBzZWNyZXQ=", "registrationExpiresAt" => "2022-12-25T13:30:00Z", "refreshToken" => "cachedrefreshtoken")
    newtok = Dict("tokenType" => "Bearer", "accessToken" => "newtoken", "expiresIn" => 28800, "refreshToken" => "newrefreshtoken")
    cases = [
        ("Valid token with all fields", merge(reg, Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-12-25T21:30:00Z")), nothing,
         ("cachedtoken", "2021-12-25T21:30:00Z"), nothing),
        ("Minimal valid cached token", Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-12-25T21:30:00Z"), nothing,
         ("cachedtoken", "2021-12-25T21:30:00Z"), nothing),
        ("Minimal expired cached token", Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-12-25T13:00:00Z"), nothing, :error, nothing),
        ("Token missing the expiresAt field", Dict("accessToken" => "cachedtoken"), nothing, :error, nothing),
        ("Token missing the accessToken field", Dict("expiresAt" => "2021-12-25T13:00:00Z"), nothing, :error, nothing),
        ("Expired token refresh with refresh token", merge(reg, Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-12-25T13:00:00Z")), newtok,
         ("newtoken", "2021-12-25T21:30:00Z"), merge(reg, Dict("accessToken" => "newtoken", "expiresAt" => "2021-12-25T21:30:00Z", "refreshToken" => "newrefreshtoken"))),
        ("Expired token refresh without new refresh token", merge(reg, Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-12-25T13:00:00Z")),
         delete!(copy(newtok), "refreshToken"), ("newtoken", "2021-12-25T21:30:00Z"),
         delete!(merge(reg, Dict("accessToken" => "newtoken", "expiresAt" => "2021-12-25T21:30:00Z")), "refreshToken")),
        ("Expired token and expired client registration", merge(reg, Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-10-25T13:00:00Z",
                                                                          "registrationExpiresAt" => "2021-11-25T13:30:00Z")), newtok, :error, nothing),
    ]
    dir = mktempdir()
    f = joinpath(dir, "d033e22ae348aeb5660fc2140aec35850c4da997.json")       # (the SHA-1 of the sso-session's name, "admin")
    @test f == joinpath(dir, bytes2hex(Juango.SHA.sha1("admin")) * ".json")
    now_ = DateTime(2021, 12, 25, 13, 30)
    old = Dict(k => get(settings, k, nothing) for k in (:ROOT_URLCONF, :MIDDLEWARE, :DATA_UPLOAD_MAX_MEMORY_SIZE, :DATA_UPLOAD_MAX_NUMBER_FIELDS))
    try
        configure!(ROOT_URLCONF = [path("<path:rest>", fake_s3)], MIDDLEWARE = Any[], DATA_UPLOAD_MAX_MEMORY_SIZE = nothing, DATA_UPLOAD_MAX_NUMBER_FIELDS = nothing)
        with_live_server(static = false) do srv
            withenv("AWS_ENDPOINT_URL_SSO_OIDC" => srv.url) do
                tok(; kw...) = Juango.s3_sso_token(dir, "admin"; start_url = "https://d-123.awsapps.com/start", region = "us-west-2", now = now_, kw...)
                for (doc, cached, answer, want, writeback) in cases
                    write(f, Juango.JSON.json(cached)); empty!(FAKE_CRED_LOG)
                    FAKE_SSO_OIDC[] = something(answer, 500)
                    if want === :error
                        @test_throws ErrorException tok()
                    else
                        t = tok()
                        @test (t["accessToken"], t["expiresAt"]) == want
                    end
                    if writeback !== nothing
                        @test FAKE_CRED_LOG == [(:oidc, "POST", Dict("grantType" => "refresh_token", "clientId" => "clientid",
                                                                     "clientSecret" => "YSBzZWNyZXQ=", "refreshToken" => "cachedrefreshtoken"))]
                        @test Juango.JSON.parse(read(f, String)) == writeback
                    elseif want !== :error
                        @test isempty(FAKE_CRED_LOG) && Juango.JSON.parse(read(f, String)) == cached    # (not refreshed: not within 15 minutes)
                    end
                end
                # (test_sso_token_provider_refresh_connection_error: a failed refresh keeps a token that's still valid; an
                #  expired one is an error. A legacy profile's token (refresh = false) isn't refreshed.)
                FAKE_SSO_OIDC[] = 503
                write(f, Juango.JSON.json(merge(reg, Dict("accessToken" => "cachedtoken", "expiresAt" => "2021-12-25T13:00:00Z"))))
                empty!(FAKE_CRED_LOG)
                @test tok(; now = DateTime(2021, 12, 25, 12, 50))["accessToken"] == "cachedtoken"
                @test_throws ErrorException tok()
                @test length(FAKE_CRED_LOG) == 2
                FAKE_SSO_OIDC[] = newtok; empty!(FAKE_CRED_LOG)
                @test_throws ErrorException tok(; refresh = false)
                @test isempty(FAKE_CRED_LOG)
            end
            # --- an S3Storage on an sso-session profile whose token expires in 5 minutes: refreshed, then exchanged ---
            home = mktempdir()
            write(joinpath(home, "config"), "[profile sso]\nsso_session = corp\nsso_account_id = 111122223333\nsso_role_name = Dev\n\n" *
                                            "[sso-session corp]\nsso_start_url = https://corp.awsapps.com/start\nsso_region = eu-west-1\n")
            mkpath(joinpath(home, ".aws", "sso", "cache"))
            cf = joinpath(home, ".aws", "sso", "cache", bytes2hex(Juango.SHA.sha1("corp")) * ".json")
            soon = Dates.format(Dates.now(Dates.UTC) + Dates.Minute(5), dateformat"yyyy-mm-dd\THH:MM:SS") * "Z"
            regexp = Dates.format(Dates.now(Dates.UTC) + Dates.Day(30), dateformat"yyyy-mm-dd\THH:MM:SS") * "Z"
            write(cf, Juango.JSON.json(Dict("accessToken" => "stale", "expiresAt" => soon, "clientId" => "cid", "clientSecret" => "cs",
                                            "registrationExpiresAt" => regexp, "refreshToken" => "rt")))
            FAKE_SSO_OIDC[] = Dict("accessToken" => "sso-access-token", "expiresIn" => 3600, "tokenType" => "Bearer"); empty!(FAKE_CRED_LOG)
            withenv("AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing, "AWS_SESSION_TOKEN" => nothing, "AWS_PROFILE" => nothing,
                    "AWS_CONFIG_FILE" => joinpath(home, "config"), "AWS_SHARED_CREDENTIALS_FILE" => joinpath(home, "credentials"), "HOME" => home,
                    "AWS_EC2_METADATA_DISABLED" => "true", "AWS_ENDPOINT_URL_SSO" => srv.url, "AWS_ENDPOINT_URL_SSO_OIDC" => srv.url) do
                sc = Juango.S3Storage(; bucket_name = "media", access_key = nothing, secret_key = nothing, security_token = nothing,
                                      session_profile = "sso", endpoint_url = srv.url)
                Juango.save_file(sc, "refreshed.txt", "r")
                @test [x[1] for x in FAKE_CRED_LOG] == [:oidc, :sso] && FAKE_CRED_LOG[1][3]["refreshToken"] == "rt"
                @test FAKE_CRED_LOG[2][2] == "sso-access-token" && String(read(sc, "refreshed.txt")) == "r"
                d = Juango.JSON.parse(read(cf, String))
                @test d["accessToken"] == "sso-access-token" && !haskey(d, "refreshToken")     # (none in the answer: dropped, as botocore)
                @test d["startUrl"] == "https://corp.awsapps.com/start" && d["region"] == "eu-west-1" && d["clientId"] == "cid"
            end
        end
    finally
        configure!(ROOT_URLCONF = old[:ROOT_URLCONF], MIDDLEWARE = old[:MIDDLEWARE], DATA_UPLOAD_MAX_MEMORY_SIZE = old[:DATA_UPLOAD_MAX_MEMORY_SIZE],
                   DATA_UPLOAD_MAX_NUMBER_FIELDS = old[:DATA_UPLOAD_MAX_NUMBER_FIELDS])
        empty!(FAKE_S3)
    end
end
