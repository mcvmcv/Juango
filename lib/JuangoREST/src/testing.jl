# DRF's test tools (rest_framework.test): APIClient and APIRequestFactory, which encode a request's data by a format
# (TEST_REQUEST_DEFAULT_FORMAT, TEST_REQUEST_RENDERER_CLASSES), and MultiPartRenderer (#579).
#
#     c = APIClient()
#     r = post(c, "/api/samples/", Dict("name" => "S1"); format = "json")
#     credentials!(c; HTTP_AUTHORIZATION = "Token " * key)

"""
    MultiPartRenderer()

DRF's MultiPartRenderer: data as `multipart/form-data` (with DRF's fixed boundary `BoUnDaRyStRiNg`), for the test
client's `format = "multipart"`. Values are text, `UploadedFile`s or lists of them; nested data is an error (use
`format = "json"`).
"""
Base.@kwdef struct MultiPartRenderer <: BaseRenderer
    media_type::String = "multipart/form-data; boundary=BoUnDaRyStRiNg"
    format::String = "multipart"
    charset::Union{Nothing,String} = "utf-8"
end
const MULTIPART_TEST_BOUNDARY = "BoUnDaRyStRiNg"
function render(r::MultiPartRenderer, data, accepted_media_type = nothing, ctx = Dict{Symbol,Any}())
    data isa Union{AbstractDict,NamedTuple} || throw(ArgumentError("MultiPartRenderer: the data must be a Dict, not $(typeof(data))"))
    io = IOBuffer()
    for (k, v) in pairs(data)
        v isa Union{AbstractDict,NamedTuple} && throw(ArgumentError(
            "Test data contained a dictionary value for key '$k', but multipart uploads do not support nested data. " *
            "You may want to consider using format='json' in this test case."))
        for x in (v isa Union{AbstractVector,Tuple} ? v : (v,))
            x === nothing && throw(ArgumentError("Cannot encode None for key '$k' as POST data. Did you mean to pass an empty string or omit the value?"))
            print(io, "--", MULTIPART_TEST_BOUNDARY, "\r\n")
            if x isa Juango.UploadedFile
                print(io, "Content-Disposition: form-data; name=\"", k, "\"; filename=\"", x.name, "\"\r\n")
                print(io, "Content-Type: ", x.content_type, "\r\n\r\n")
                write(io, x.data)
            else
                print(io, "Content-Disposition: form-data; name=\"", k, "\"\r\n\r\n", x)
            end
            print(io, "\r\n")
        end
    end
    print(io, "--", MULTIPART_TEST_BOUNDARY, "--\r\n")
    take!(io)
end

"""
The test renderers by format (DRF's APIRequestFactory.renderer_classes): the `TEST_REQUEST_RENDERER_CLASSES` setting's
(`MultiPartRenderer()` and `JSONRenderer()` by default).
"""
function test_request_renderers()
    d = Dict{String,Any}()
    for r in api_setting(:TEST_REQUEST_RENDERER_CLASSES)
        f = renderer_format(r)
        f === nothing || haskey(d, f) || (d[f] = r)
    end
    d
end

"""
A test request's data as `(body, content_type)` (DRF's `_encode_data`): `nothing` is no body; with a `content_type`, a
Dict or list for a JSON type is JSON and anything else is sent as it is; else the data is rendered by the renderer of
`format` (the `TEST_REQUEST_DEFAULT_FORMAT` setting, `"multipart"`, by default), whose media type (and charset) is the
Content-Type.
"""
function encode_test_data(data, format, content_type)
    data === nothing && return (UInt8[], content_type)
    format !== nothing && content_type !== nothing && throw(ArgumentError("You may not set both `format` and `content_type`."))
    if content_type !== nothing
        if occursin(r"^application/(.+\+)?json"i, content_type) && data isa Union{AbstractDict,AbstractVector,Tuple,NamedTuple}
            data = JSON.json(data)
        end
        return (data isa AbstractVector{UInt8} ? Vector{UInt8}(data) : Vector{UInt8}(codeunits(string(data))), string(content_type))
    end
    format = string(something(format, api_setting(:TEST_REQUEST_DEFAULT_FORMAT)))
    rs = test_request_renderers()
    haskey(rs, format) || throw(ArgumentError(
        "Invalid format '$format'. Available formats are $(join(["'$f'" for f in sort!(collect(keys(rs)))], ", ")). " *
        "Set TEST_REQUEST_RENDERER_CLASSES to enable extra request formats."))
    r = rs[format]
    ret = render(r, data)
    ct = renderer_media_type(r)
    cs = renderer_charset(r)
    cs === nothing || (ct *= "; charset=" * cs)
    (ret isa AbstractVector{UInt8} ? Vector{UInt8}(ret) : Vector{UInt8}(codeunits(string(ret))), ct)
end

"A header name as DRF's `credentials(HTTP_AUTHORIZATION = ...)` or `**extra` gives it: `authorization`."
function test_header_name(k)
    s = string(k)
    startswith(s, "HTTP_") && (s = replace(s[6:end], '_' => '-'))
    lowercase(s)
end
test_headers(hs) = Dict{String,String}(test_header_name(k) => string(v) for (k, v) in pairs(hs))

"""
    APIRequestFactory(; enforce_csrf_checks = false, host = "testserver", headers = Dict())

DRF's APIRequestFactory: requests to hand to a view, whose data is encoded by a format.

    rf = APIRequestFactory()
    req = post(rf, "/samples/", Dict("name" => "S1"); format = "json")     # or content_type = "application/json"
    req = get(rf, "/samples/", Dict("search" => "red"))
    force_authenticate!(req, user)                                         # DRF's force_authenticate(request, user)

`post`, `put`, `patch`, `delete` and `options` take `data`, `format` (`"multipart"` by default: the
`TEST_REQUEST_DEFAULT_FORMAT` setting; the formats are the `TEST_REQUEST_RENDERER_CLASSES` setting's renderers', multipart
and JSON by default), `content_type` (the data sent as it is, or as JSON for a JSON type) and `headers`.
"""
struct APIRequestFactory
    factory::Juango.RequestFactory
    enforce_csrf_checks::Bool
end
APIRequestFactory(; enforce_csrf_checks::Bool = false, host = "testserver", headers = Dict{String,String}()) =
    APIRequestFactory(Juango.RequestFactory(; host, headers), enforce_csrf_checks)

function api_test_request(rf::APIRequestFactory, method, path, data = nothing; format = nothing, content_type = nothing,
                          headers = Dict{String,String}(), kw...)
    req = if uppercase(method) in ("GET", "HEAD")
        # (the query from `data`, else the path's own, DRF's #1461)
        Juango.request(rf.factory, method, path; data = data === nothing || isempty(data) ? nothing : data, headers = test_headers(headers), kw...)
    else
        body, ct = encode_test_data(data, format, content_type)
        hs = test_headers(headers)
        ct === nothing || (hs["content-type"] = ct)
        Juango.request(rf.factory, method, path; body = body, headers = hs, kw...)
    end
    rf.enforce_csrf_checks && delete!(req.meta, :dont_enforce_csrf)
    req
end
Base.get(rf::APIRequestFactory, path::AbstractString, data = nothing; kw...) = api_test_request(rf, "GET", path, data; kw...)
Juango.head(rf::APIRequestFactory, path::AbstractString, data = nothing; kw...) = api_test_request(rf, "HEAD", path, data; kw...)
for (f, m) in ((:post, "POST"), (:put, "PUT"), (:patch, "PATCH"), (:delete, "DELETE"), (:options, "OPTIONS"))
    @eval Juango.$f(rf::APIRequestFactory, path::AbstractString, data = nothing; kw...) = api_test_request(rf, $m, path, data; kw...)
end
Juango.request(rf::APIRequestFactory, method::AbstractString, path::AbstractString; data = nothing, kw...) =
    api_test_request(rf, method, path, data; kw...)

"""
    force_authenticate!(req, user)

DRF's `force_authenticate(request, user)`: a request from a request factory that the API takes as `user`'s, without
authenticating it.
"""
Juango.force_authenticate!(req::Juango.Request, @nospecialize(user)) =
    (user === nothing ? delete!(req.meta, :force_auth) : (req.meta[:force_auth] = user); user)

"""
    APIClient(; enforce_csrf_checks = false, host = "testserver", headers = Dict(), raise_request_exception = false)

DRF's APIClient: Juango's test `Client` whose requests' data is encoded by a format, as `APIRequestFactory`'s.

    c = APIClient()
    r = post(c, "/api/samples/", Dict("name" => "S1"); format = "json")
    r = patch(c, "/api/samples/1/", Dict("name" => "S2"))                  # multipart, TEST_REQUEST_DEFAULT_FORMAT
    credentials!(c; HTTP_AUTHORIZATION = "Token " * key)                   # headers sent with every request
    force_authenticate!(c, user)                                           # the API takes every request as user's
    logout!(c)                                                             # forgets both, and logs the session out

`get(c, path, data = nothing; follow = false, headers)`; `post`, `put`, `patch`, `delete`, `options` take `data`, `format`,
`content_type`, `follow` and `headers`. `login!(c; username, password)` and `force_login!(c, user)` are the `Client`'s;
`c.client` is the `Client` (its `session`, `cookies`).
"""
mutable struct APIClient
    client::Juango.Client
    credentials::Dict{String,String}
end
APIClient(; enforce_csrf_checks::Bool = false, kw...) = APIClient(Juango.Client(; enforce_csrf = enforce_csrf_checks, kw...), Dict{String,String}())

"""
    credentials!(client; HTTP_AUTHORIZATION = "Token abc")     credentials!(client, "Authorization" => "Token abc")

DRF's `client.credentials(...)`: headers sent with every request from now on (replacing those given before; none
clears them).
"""
credentials!(c::APIClient, hs::Pair...; kw...) = (c.credentials = merge(test_headers(Dict(hs)), test_headers(kw)); c)

function api_test_request(c::APIClient, method, path, data = nothing; format = nothing, content_type = nothing,
                          headers = Dict{String,String}(), kw...)
    hs = merge(c.credentials, test_headers(headers))
    if uppercase(method) in ("GET", "HEAD")
        return Juango.request(c.client, method, path; data = data === nothing || isempty(data) ? nothing : data, headers = hs, kw...)
    end
    body, ct = encode_test_data(data, format, content_type)
    Juango.request(c.client, method, path; body = body, content_type = ct, headers = hs, kw...)
end
Base.get(c::APIClient, path::AbstractString, data = nothing; kw...) = api_test_request(c, "GET", path, data; kw...)
Juango.head(c::APIClient, path::AbstractString, data = nothing; kw...) = api_test_request(c, "HEAD", path, data; kw...)
for (f, m) in ((:post, "POST"), (:put, "PUT"), (:patch, "PATCH"), (:delete, "DELETE"), (:options, "OPTIONS"))
    @eval Juango.$f(c::APIClient, path::AbstractString, data = nothing; kw...) = api_test_request(c, $m, path, data; kw...)
end
Juango.request(c::APIClient, method::AbstractString, path::AbstractString; data = nothing, kw...) = api_test_request(c, method, path, data; kw...)

"DRF's `client.force_authenticate(user)`: every request is `user`'s; `nothing` stops it and logs the session out."
function Juango.force_authenticate!(c::APIClient, @nospecialize(user))
    Juango.force_authenticate!(c.client, user)
    user === nothing && Juango.logout!(c)
    user
end
Juango.force_login!(c::APIClient, u::Juango.AbstractUser; kw...) = Juango.force_login!(c.client, u; kw...)
Juango.login!(c::APIClient; kw...) = Juango.login!(c.client; kw...)
"DRF's `client.logout()`: forgets the credentials and `force_authenticate!`, and logs the session out."
function Juango.logout!(c::APIClient)
    empty!(c.credentials)
    c.client.forced_auth = nothing
    haskey(c.client.cookies, Juango.settings.SESSION_COOKIE_NAME) && Juango.logout!(c.client)
    nothing
end
