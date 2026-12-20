# Django's file_uploads tests, ported (#227): tests/file_uploads (FileUploadTests' parsing of multipart bodies,
# MultiPartParserTests): upload file names sanitized before the view sees them, RFC 2231 names, base64 parts,
# content type parameters, truncated and empty bodies.
# julia --project=test test/django_file_uploads.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

const DFU_BOUNDARY = "BoUnDaRyStRiNg"
const DFU_UNICODE_FILENAME = "test-0123456789_中文_Orléans.jpg"
const DFU_TRAVERSAL = ["/tmp/hax0rd.txt", "C:\\Windows\\hax0rd.txt", "C:/Windows/hax0rd.txt", "\\tmp\\hax0rd.txt", "/tmp\\hax0rd.txt",
                       "subdir/hax0rd.txt", "subdir\\hax0rd.txt", "sub/dir\\hax0rd.txt", "../../hax0rd.txt", "..\\..\\hax0rd.txt",
                       "../..\\hax0rd.txt", "..&#x2F;hax0rd.txt", "..&sol;hax0rd.txt"]
# the view: each file's name, or each field's value (Django's /echo/), and the files' content type parameters
dfu_echo(req) = Juango.JsonResponse(merge(Dict{String,Any}(k => req.POST[k] for k in keys(req.POST.data)),
                                          Dict{String,Any}(k => req.FILES[k].name for k in keys(req.FILES))))
dfu_extra(req) = Juango.JsonResponse(Dict{String,Any}(k => req.FILES[k].content_type_extra for k in keys(req.FILES)))
dfu_content(req) = Juango.JsonResponse(Dict{String,Any}(k => String(read(req.FILES[k])) for k in keys(req.FILES)))
dfu_getlist(req) = Juango.JsonResponse(Dict{String,Any}(k => [f.name for f in Juango.getlist(req.FILES, k)] for k in keys(req.FILES)))
const DFU_URLS = Any[path("echo/", dfu_echo), path("extra/", dfu_extra), path("content/", dfu_content), path("getlist/", dfu_getlist)]
"A multipart body of parts, each (disposition params, headers, content)."
function dfu_payload(parts; close = true)
    io = IOBuffer()
    for (disp, headers, content) in parts
        print(io, "--", DFU_BOUNDARY, "\r\n", "Content-Disposition: form-data; ", disp, "\r\n")
        for h in headers
            print(io, h, "\r\n")
        end
        print(io, "\r\n", content, "\r\n")
    end
    close && print(io, "--", DFU_BOUNDARY, "--\r\n")
    String(take!(io))
end
dfu_post(c, url, body) = Juango.JSON.parse(text(request(c, "POST", url; body = body, content_type = "multipart/form-data; boundary=$DFU_BOUNDARY")))
dfu_file(name, filename; ct = "application/octet-stream", content = "You got pwnd.") =
    ("name=\"$name\"; filename=\"$filename\"", ["Content-Type: $ct"], content)

@testset "django file_uploads" begin
    override_settings(ROOT_URLCONF = DFU_URLS, MIDDLEWARE = Any[]) do
        c = Client()
        # test_simple_upload, test_file_content: fields and files through the client
        r = Juango.JSON.parse(text(post(c, "/echo/", Dict("name" => "Ringo", "file_field" => UploadedFile("test.txt", "file contents")))))
        @test r == Dict("name" => "Ringo", "file_field" => "test.txt")
        r = Juango.JSON.parse(text(post(c, "/content/", Dict("f" => UploadedFile("a.txt", "no content")))))
        @test r == Dict("f" => "no content")
        # test_unicode_file_name, ..._rfc2231, test_unicode_name_rfc2231 (and with double quotes)
        @test dfu_post(c, "/echo/", dfu_payload([dfu_file("file_unicode", DFU_UNICODE_FILENAME)]))["file_unicode"] == DFU_UNICODE_FILENAME
        q = Juango.urlquote(DFU_UNICODE_FILENAME)
        for disp in ["name=\"file_unicode\"; filename*=UTF-8''$q", "name*=UTF-8''file_unicode; filename*=UTF-8''$q",
                     "name=\"file_unicode\"; filename*=\"UTF-8''$q\"", "name*=\"UTF-8''file_unicode\"; filename*=\"UTF-8''$q\""]
            @test dfu_post(c, "/echo/", dfu_payload([(disp, ["Content-Type: application/octet-stream"], "You got pwnd.")])) ==
                  Dict("file_unicode" => DFU_UNICODE_FILENAME)
        end
        # test_blank_filenames: empty before or after sanitizing: no file
        names = ["", "C:\\Windows\\", "/", "ends-with-slash/"]
        @test dfu_post(c, "/echo/", dfu_payload([dfu_file("file$(i-1)", n) for (i, n) in enumerate(names)])) == Dict()
        # test_non_printable_chars_in_file_names
        @test dfu_post(c, "/echo/", dfu_payload([dfu_file("file", "non-\x00printable\x00\n_chars.txt\x00")]))["file"] == "non-printable_chars.txt"
        # test_dangerous_file_names: sanitized before the view
        r = dfu_post(c, "/echo/", dfu_payload([dfu_file("file$(i-1)", n) for (i, n) in enumerate(DFU_TRAVERSAL)]))
        @test all(i -> r["file$(i-1)"] == "hax0rd.txt", eachindex(DFU_TRAVERSAL))
        # test_filename_overflow
        long = "f"^300
        cases = [("long_filename", "$long.txt", "$(long[1:251]).txt"), ("long_extension", "foo.$long", ".$(long[1:254])"),
                 ("no_extension", long, long[1:255]), ("no_filename", ".$long", ".$(long[1:254])"), ("long_everything", "$long.$long", ".$(long[1:254])")]
        r = dfu_post(c, "/echo/", dfu_payload([dfu_file(n, f; content = "Oops.") for (n, f, _) in cases]))
        @test all(x -> r[x[1]] == x[3] && length(r[x[1]]) < 256, cases)
        # test_filename_case_preservation
        @test dfu_post(c, "/echo/", dfu_payload([dfu_file("file_field", "MiXeD_cAsE.txt")]))["file_field"] == "MiXeD_cAsE.txt"
        # test_filename_traversal_upload: the name in FILES has no directory, whatever the HTML entities
        @test dfu_post(c, "/echo/", dfu_payload([dfu_file("my_file", "..&#x2F;test.txt")]))["my_file"] == "test.txt"
        # test_base64_upload, test_big_base64_upload, test_big_base64_newlines_upload, test_base64_invalid_upload
        for content in ["This data will be transmitted base64-encoded.", "Big data"^68000]
            enc = Juango.Base64.base64encode(content)
            for body in (enc, join([enc[i:min(i + 75, end)] for i in 1:76:length(enc)], "\r\n"))
                r = dfu_post(c, "/content/", dfu_payload([("name=\"file\"; filename=\"test.txt\"",
                                                           ["Content-Type: application/octet-stream", "Content-Transfer-Encoding: base64"], body)]))
                @test r["file"] == content
            end
        end
        r = request(c, "POST", "/content/"; content_type = "multipart/form-data; boundary=$DFU_BOUNDARY",
                    body = dfu_payload([("name=\"file\"; filename=\"test.txt\"", ["Content-Type: application/octet-stream",
                                                                                 "Content-Transfer-Encoding: base64"], "!!not base64!!")]))
        @test r.status == 400
        # test_content_type_extra
        r = Juango.JSON.parse(text(post(c, "/extra/", Dict("no_content_type" => UploadedFile("a.ctype_extra", "something"),
                                                           "simple_file" => UploadedFile("b.ctype_extra", "something";
                                                                                         content_type = "text/plain; test-key=test_value")))))
        @test r["no_content_type"] == Dict() && r["simple_file"] == Dict("test-key" => "test_value")
        # test_truncated_multipart_handled_gracefully, test_empty_multipart_handled_gracefully
        full = dfu_payload([dfu_file("file", "foo.txt"; content = "file contents")])
        @test dfu_post(c, "/echo/", full[1:end-10]) == Dict()
        @test dfu_post(c, "/echo/", "") == Dict()
        # test_fileupload_getlist
        r = Juango.JSON.parse(text(post(c, "/getlist/", Dict("file1" => [UploadedFile("a.txt", "a"), UploadedFile("b.txt", "b")],
                                                             "file2" => UploadedFile("c.txt", "c")))))
        @test r == Dict("file1" => ["a.txt", "b.txt"], "file2" => ["c.txt"])
        # MultiParserTests: test_invalid_content_type (no boundary: a 400), test_sanitize_file_name, test_sanitize_invalid_file_name
        @test request(c, "POST", "/echo/"; body = "x", content_type = "multipart/form-data").status == 400
        for (name, expected) in [("diLLmUTX", "diLLmUTX"), ("..", nothing), ("../x", "x"), ("x/../y", "y"), ("..&#x2F;z", "z"),
                                 ("non-\x00printable", "non-printable")]
            @test Juango.sanitize_file_name(name) == expected
        end
        for name in ["/tmp/", "c:\\tmp\\", "/tmp/.", "c:\\tmp\\.", "/tmp/..", "c:\\tmp\\..", ""]
            @test Juango.sanitize_file_name(name) === nothing
        end
    end
    # not translated: closing files at the request's end (Juango's are removed then), directory creation (the upload
    # handlers, stop/interrupt and large header fields are below, #505)
end

# --- #505: the streaming upload handler API, req.upload_handlers, spooled request bodies ------------------------------
# (tests/file_uploads: test_large_upload, test_custom_upload_handler, test_broken_custom_upload_handler,
# test_stop_upload_temporary_file_handler, test_upload_interrupted_temporary_file_handler, test_file_error_blocking,
# test_upload_large_header_fields, test_upload_header_fields_too_large; uploadhandler.py's handlers)

"QuotaUploadHandler: stops the upload (connection_reset) after 5 MB."
mutable struct DfuhQuota <: Juango.FileUploadHandler
    total::Int
end
DfuhQuota() = DfuhQuota(0)
function Juango.receive_data_chunk(h::DfuhQuota, data, start)
    h.total += length(data)
    h.total >= 5 * 2^20 && throw(Juango.StopUpload(; connection_reset = true))
    data
end
Juango.file_complete(::DfuhQuota, size) = nothing
"StopUploadTemporaryFileHandler: a TemporaryFileUploadHandler whose receive_data_chunk stops the upload."
mutable struct DfuhStopTemp <: Juango.FileUploadHandler
    inner::Juango.TemporaryFileUploadHandler
    path::Union{Nothing,String}
end
DfuhStopTemp() = DfuhStopTemp(Juango.TemporaryFileUploadHandler(), nothing)
Juango.new_file(h::DfuhStopTemp, a...) = (Juango.new_file(h.inner, a...); h.path = h.inner.path; nothing)
Juango.receive_data_chunk(::DfuhStopTemp, data, start) = throw(Juango.StopUpload())
Juango.file_complete(h::DfuhStopTemp, size) = Juango.file_complete(h.inner, size)
Juango.upload_interrupted(h::DfuhStopTemp) = Juango.upload_interrupted(h.inner)
Juango.discard_partial!(h::DfuhStopTemp) = Juango.discard_partial!(h.inner)
"A TemporaryFileUploadHandler that remembers its temporary file's path."
mutable struct DfuhRecordingTemp <: Juango.FileUploadHandler
    inner::Juango.TemporaryFileUploadHandler
    path::Union{Nothing,String}
end
DfuhRecordingTemp() = DfuhRecordingTemp(Juango.TemporaryFileUploadHandler(), nothing)
Juango.new_file(h::DfuhRecordingTemp, a...) = (Juango.new_file(h.inner, a...); h.path = h.inner.path; nothing)
Juango.receive_data_chunk(h::DfuhRecordingTemp, data, start) = Juango.receive_data_chunk(h.inner, data, start)
Juango.file_complete(h::DfuhRecordingTemp, size) = Juango.file_complete(h.inner, size)
Juango.upload_interrupted(h::DfuhRecordingTemp) = Juango.upload_interrupted(h.inner)
Juango.discard_partial!(h::DfuhRecordingTemp) = Juango.discard_partial!(h.inner)
struct DfuhCustomError <: Exception end
"ErroringUploadHandler."
struct DfuhErroring <: Juango.FileUploadHandler end
Juango.receive_data_chunk(::DfuhErroring, data, start) = throw(DfuhCustomError())
"A handler that parses the body itself (handle_raw_input)."
struct DfuhRaw <: Juango.FileUploadHandler end
Juango.handle_raw_input(::DfuhRaw, input, req, len, boundary, enc) =
    (Dict("raw" => string(len, " ", boundary, " ", length(read(input)))), Dict("f" => UploadedFile("raw.txt", "x")))
"A handler that skips .exe files, and one that counts the chunks it's given (with their starts)."
struct DfuhSkipExe <: Juango.FileUploadHandler end
Juango.new_file(::DfuhSkipExe, field, name, ct, len, cs, extra) = endswith(name, ".exe") ? throw(Juango.SkipFile()) : nothing
Juango.receive_data_chunk(::DfuhSkipExe, data, start) = data
Juango.file_complete(::DfuhSkipExe, size) = nothing
mutable struct DfuhCounting <: Juango.FileUploadHandler
    starts::Vector{Int}
    completed::Bool
end
DfuhCounting(req) = DfuhCounting(Int[], false)          # (a type in FILE_UPLOAD_HANDLERS: made with the request)
Juango.chunk_size(::DfuhCounting) = 1024
Juango.receive_data_chunk(h::DfuhCounting, data, start) = (push!(h.starts, start); data)
Juango.file_complete(::DfuhCounting, size) = nothing
Juango.upload_complete(h::DfuhCounting) = (h.completed = true; nothing)

dfuh_sha(b) = bytes2hex(Juango.SHA.sha1(b))
"/verify/: each file's sha1 matches the posted <name>_hash, and big ones are on disk."
function dfuh_verify(req)
    for k in keys(req.FILES)
        f = req.FILES[k]
        dfuh_sha(read(f)) == req.POST[k * "_hash"] || return HttpResponse("bad hash for $k"; status = 500)
    end
    Juango.JsonResponse(Dict(k => temporary_file_path(req.FILES[k]) !== nothing for k in keys(req.FILES)))
end
dfuh_quota(req) = (pushfirst!(req.upload_handlers, DfuhQuota()); dfu_echo(req))
function dfuh_quota_broken(req)
    r = dfu_echo(req)
    e1 = try insert!(req.upload_handlers, 1, DfuhQuota()); nothing catch err; err end
    e2 = try req.upload_handlers = Any[]; nothing catch err; err end
    HttpResponse(string(e1.msg, "|", e2.msg))
end
function dfuh_stop_temp(req)
    h = DfuhStopTemp()
    pushfirst!(req.upload_handlers, h)
    deleteat!(req.upload_handlers, 3)                     # (Django's pop(2): the memory handler stays, the temporary one goes)
    req.FILES
    Juango.JsonResponse(Dict("temp_path" => h.path, "files" => collect(keys(req.FILES))))
end
function dfuh_interrupted(req)
    h = DfuhRecordingTemp()
    req.upload_handlers = Any[h]
    req.FILES
    Juango.JsonResponse(Dict("temp_path" => h.path, "files" => collect(keys(req.FILES))))
end
function dfuh_errors(req)
    pushfirst!(req.upload_handlers, DfuhErroring())
    e = try req.FILES; nothing catch e; e end
    HttpResponse(string(typeof(e), "|", length(req.POST), "|", length(req.FILES)))   # (afterwards: empty, no second parse)
end
dfuh_raw(req) = (req.upload_handlers = Any[DfuhRaw()]; Juango.JsonResponse(Dict("raw" => req.POST["raw"], "f" => req.FILES["f"].name)))
dfuh_skip(req) = (pushfirst!(req.upload_handlers, DfuhSkipExe()); dfu_echo(req))
function dfuh_counting(req)
    req.FILES
    h = req.upload_handlers[1]
    Juango.JsonResponse(Dict("starts" => h.starts, "completed" => h.completed, "size" => req.FILES["f"].size))
end
"/stream/: the body read as a stream, 64 KiB at a time; whether the server spooled it to a file."
function dfuh_stream(req)
    n, h = 0, Juango.SHA.SHA1_CTX()
    while !eof(req)
        b = read(req, 65536)
        n += length(b); Juango.SHA.update!(h, b)
    end
    Juango.JsonResponse(Dict("n" => n, "sha" => bytes2hex(Juango.SHA.digest!(h)), "spooled" => haskey(req.meta, :body_file),
                             "in_memory" => length(getfield(req, :body))))
end
"/spooled/: a multipart request's files and whether its body was spooled (req.body refused when it's too big)."
function dfuh_spooled(req)
    f = req.FILES["f"]
    body = try length(req.body) catch e; string(typeof(e)) end
    Juango.JsonResponse(Dict("sha" => dfuh_sha(read(f)), "on_disk" => temporary_file_path(f) !== nothing, "name" => req.POST["name"],
                             "spooled" => haskey(req.meta, :body_file), "in_memory" => length(getfield(req, :body)), "body" => body))
end
const DFUH_URLS = Any[path("verify/", dfuh_verify), path("quota/", dfuh_quota), path("quota/broken/", dfuh_quota_broken),
                      path("temp_file/stop_upload/", dfuh_stop_temp), path("temp_file/upload_interrupted/", dfuh_interrupted),
                      path("upload_errors/", dfuh_errors), path("echo/", dfu_echo), path("content/", dfu_content), path("raw/", dfuh_raw),
                      path("skip/", dfuh_skip), path("counting/", dfuh_counting), path("stream/", dfuh_stream), path("spooled/", dfuh_spooled)]

@testset "django file_uploads: upload handlers and streaming (#505)" begin
    override_settings(ROOT_URLCONF = DFUH_URLS, MIDDLEWARE = Any[]) do
        c = Client()
        small, big = rand(UInt8, 2^21), rand(UInt8, 10 * 2^20)
        # test_large_upload: both files arrive whole; the request is over FILE_UPLOAD_MAX_MEMORY_SIZE, so they're on disk
        r = post(c, "/verify/", Dict("name" => "Ringo", "name_hash" => dfuh_sha(Vector{UInt8}("Ringo")),
                                     "file_field1" => UploadedFile("f1", small), "file_field1_hash" => dfuh_sha(small),
                                     "file_field2" => UploadedFile("f2", big), "file_field2_hash" => dfuh_sha(big)))
        @test r.status == 200 && Juango.JSON.parse(text(r)) == Dict("file_field1" => true, "file_field2" => true)
        r = post(c, "/verify/", Dict("f" => UploadedFile("f", b"small"), "f_hash" => dfuh_sha(b"small")))      # (a small request: in memory)
        @test Juango.JSON.parse(text(r)) == Dict("f" => false)
        # test_custom_upload_handler: a handler the view puts first; the big file is stopped by the quota
        @test haskey(Juango.JSON.parse(text(post(c, "/quota/", Dict("f" => UploadedFile("s.bin", small))))), "f")
        @test !haskey(Juango.JSON.parse(text(post(c, "/quota/", Dict("f" => UploadedFile("b.bin", big))))), "f")
        # test_broken_custom_upload_handler
        @test text(post(c, "/quota/broken/", Dict("f" => UploadedFile("s.bin", small)))) ==
              "You cannot alter upload handlers after the upload has been processed.|You cannot set the upload handlers after the upload has been processed."
        # test_stop_upload_temporary_file_handler: its temporary file is removed
        r = Juango.JSON.parse(text(post(c, "/temp_file/stop_upload/", Dict("file" => UploadedFile("a.txt", "a")))))
        @test r["temp_path"] isa String && !ispath(r["temp_path"]) && isempty(r["files"])
        # test_upload_interrupted_temporary_file_handler: a body that ends in the middle of the file
        full = dfu_payload([dfu_file("file", "foo.txt"; content = "file contents")])
        r = Juango.JSON.parse(text(request(c, "POST", "/temp_file/upload_interrupted/"; body = full[1:end-30],
                                           content_type = "multipart/form-data; boundary=$DFU_BOUNDARY")))
        @test r["temp_path"] isa String && !ispath(r["temp_path"]) && isempty(r["files"])
        r = Juango.JSON.parse(text(request(c, "POST", "/temp_file/upload_interrupted/"; body = full,
                                           content_type = "multipart/form-data; boundary=$DFU_BOUNDARY")))
        @test r["files"] == ["file"] && !ispath(r["temp_path"])                            # (complete: removed after the request)
        # test_file_error_blocking: a handler's error is raised once; POST and FILES are empty afterwards
        @test text(post(c, "/upload_errors/", Dict("name" => "Ringo", "file_field" => UploadedFile("x.txt", "data")))) == "DfuhCustomError|0|0"
        # test_upload_large_header_fields, test_upload_header_fields_too_large (Juango allows 64 KiB of part headers, not 1 KiB)
        for (n, status) in ((500, 200), (70_000, 400))
            body = "--$DFU_BOUNDARY\r\nContent-Disposition: form-data; name=\"my_file\"; filename=\"test.txt\"\r\nContent-Type: text/plain\r\n" *
                   "X-Long-Header: $("-"^n)\r\n\r\nfile contents\r\n--$DFU_BOUNDARY--\r\n"
            r = request(c, "POST", "/content/"; body = body, content_type = "multipart/form-data; boundary=$DFU_BOUNDARY")
            @test r.status == status
            status == 200 && @test Juango.JSON.parse(text(r)) == Dict("my_file" => "file contents")
        end
        # handle_raw_input: a handler that parses the body itself (given it from the start, and its length)
        r = Juango.JSON.parse(text(post(c, "/raw/", Dict("a" => "1", "up" => UploadedFile("u.txt", "data")))))
        @test r["f"] == "raw.txt" && occursin(r"^(\d+) \S+ \1$", r["raw"])
        # SkipFile: the file is left out, the rest kept
        r = Juango.JSON.parse(text(post(c, "/skip/", Dict("bad" => UploadedFile("v.exe", "MZ"), "good" => UploadedFile("ok.txt", "x"), "n" => "1"))))
        @test r == Dict("good" => "ok.txt", "n" => "1")
        # a handler type in FILE_UPLOAD_HANDLERS is made with the request; its chunk_size sets the parser's; upload_complete
        override_settings(FILE_UPLOAD_HANDLERS = Any[DfuhCounting, Juango.MemoryFileUploadHandler, Juango.TemporaryFileUploadHandler]) do
            r = Juango.JSON.parse(text(post(c, "/counting/", Dict("f" => UploadedFile("c.bin", rand(UInt8, 5000))))))
            @test r["size"] == 5000 && r["completed"] && r["starts"][1] == 0 && length(r["starts"]) >= 5 && all(diff(r["starts"]) .<= 1024)
        end
        # the parse is lazy: reading neither POST nor FILES doesn't parse (so the view can still change the handlers)
        req = Request("POST", "/"; headers = Dict("content-type" => "multipart/form-data; boundary=$DFU_BOUNDARY"), body = full)
        @test haskey(req.meta, :post_pending) && !haskey(req.meta, :FILES)
        @test req.upload_handlers isa Vector{Any} && length(req.upload_handlers) == 2
        @test req.FILES["file"].name == "foo.txt" && req.upload_handlers isa Juango.ProcessedUploadHandlers
        # reading the body as a stream (in memory here)
        req = Request("PUT", "/"; headers = Dict("content-type" => "text/plain"), body = "line one\nline two\n")
        @test readline(req) == "line one" && read(req, 4) == b"line" && collect(eachline(req)) == [" two"] && eof(req)
    end

    # through the server: a big body is spooled to a temporary file as it's read, never held in memory whole
    override_settings(ROOT_URLCONF = DFUH_URLS, MIDDLEWARE = Any[], FILE_UPLOAD_MAX_MEMORY_SIZE = 1_000_000) do
        with_live_server() do s
            data = rand(UInt8, 3_000_000)
            body = Vector{UInt8}("--$DFU_BOUNDARY\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nRingo\r\n" *
                                 "--$DFU_BOUNDARY\r\nContent-Disposition: form-data; name=\"f\"; filename=\"big.bin\"\r\n" *
                                 "Content-Type: application/octet-stream\r\n\r\n")
            append!(body, data); append!(body, Vector{UInt8}("\r\n--$DFU_BOUNDARY--\r\n"))
            r = Juango.HTTP.post(s.url * "/spooled/", ["Content-Type" => "multipart/form-data; boundary=$DFU_BOUNDARY"], body;
                                 status_exception = false)
            j = Juango.JSON.parse(String(r.body))
            @test r.status == 200 && j["sha"] == dfuh_sha(data) && j["on_disk"] && j["name"] == "Ringo"
            @test j["spooled"] && j["in_memory"] == 0
            @test endswith(j["body"], "BadRequest")                   # (req.body of a multipart body over DATA_UPLOAD_MAX_MEMORY_SIZE)
            # a small multipart body stays in memory
            r = Juango.HTTP.post(s.url * "/spooled/", ["Content-Type" => "multipart/form-data; boundary=$DFU_BOUNDARY"],
                                 dfu_payload([("name=\"name\"", String[], "R"), dfu_file("f", "s.txt"; content = "small")]); status_exception = false)
            j = Juango.JSON.parse(String(r.body))
            @test !j["spooled"] && !j["on_disk"] && j["body"] > 0
            # a big non-multipart body (no DATA_UPLOAD_MAX_MEMORY_SIZE) is read by the view as a stream
            override_settings(DATA_UPLOAD_MAX_MEMORY_SIZE = nothing) do
                r = Juango.HTTP.put(s.url * "/stream/", ["Content-Type" => "application/octet-stream"], data; status_exception = false)
                j = Juango.JSON.parse(String(r.body))
                @test r.status == 200 && j["n"] == length(data) && j["sha"] == dfuh_sha(data) && j["spooled"] && j["in_memory"] == 0
            end
            # the spooled files are gone when the request is done
            @test !any(startswith("jl_"), filter(f -> filesize(joinpath(tempdir(), f)) == length(body), readdir(tempdir())))
        end
    end
end
