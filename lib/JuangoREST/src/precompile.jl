# Precompile workload --------------------------------------------------------------------------------------
# A typed API and a viewset answer requests on an in-memory database while JuangoREST precompiles, so an
# API's first requests don't compile the request handling, the serializers and the OpenAPI schema
# (about 11 s for the first route, list, create and openapi.json without it).

struct PrecompileIn; name::String; n::Int; tags::Vector{String}; note::Union{String,Nothing}; end
struct PrecompileOut; id::Int; name::String; ok::Bool; end

function rest_precompile_workload()
    api = API(title = "precompile", version = "1")
    Base.get(api, "/items/{id}"; response = PrecompileOut) do req, id::Int
        PrecompileOut(id, "item", true)
    end
    post(api, "/items"; status = 201, response = PrecompileOut) do req, body::PrecompileIn
        PrecompileOut(1, body.name, true)
    end
    search(req, q::String, limit::Union{Int,Nothing} = nothing) = paginate_api(collect(1:5), req)
    Base.get(search, api, "/search")
    groups = ModelViewSet(Juango.Group; serializer = ModelSerializer(Juango.Group; fields = [:id, :name]),
                          permissions = [AllowAny()], pagination = PageNumberPagination(page_size = 10))
    add_viewset!(api, "groups", groups)
    try
        Juango.configure!(DATABASE = ":memory:", ROOT_URLCONF = [path("api/", api_urls(api))], ALLOWED_HOSTS = ["testserver"],
                          SECRET_KEY = "precompile", PASSWORD_ITERATIONS = 1, DEBUG = false)
        # (the tables made directly: migrate evaluates migration files, which can't be while another package precompiles)
        Juango.sync_models!([T for T in Juango.all_models() if Juango.model_in_use(T)]; verbose = false)
        c = Juango.Client()
        # the typed API: path, query and body parameters, bad input, the schema and its docs
        get(c, "/api/items/3"); get(c, "/api/items/abc"); get(c, "/api/search?q=a&limit=2")
        Juango.request(c, "POST", "/api/items"; json = Dict("name" => "a", "n" => 1, "tags" => ["x"], "note" => nothing))
        Juango.request(c, "POST", "/api/items"; json = Dict("name" => "a"))
        get(c, "/api/openapi.json"); get(c, "/api/docs"); get(c, "/api/")
        # a viewset: list, create (JSON and a form, valid and not), retrieve, update, partial update, destroy, OPTIONS
        get(c, "/api/groups")
        Juango.request(c, "POST", "/api/groups"; json = Dict("name" => "editors"))
        post(c, "/api/groups", Dict("name" => "writers")); post(c, "/api/groups", Dict{String,Any}())
        get(c, "/api/groups/1"); get(c, "/api/groups/999"); get(c, "/api/groups?page=1")
        Juango.request(c, "PUT", "/api/groups/1"; json = Dict("name" => "eds"))
        Juango.request(c, "PATCH", "/api/groups/1"; json = Dict("name" => "e"))
        Juango.options(c, "/api/groups"); Juango.delete(c, "/api/groups/2")
        # a plain serializer: valid and not, shown
        S = Serializer(name = serializers.CharField(max_length = 10), n = serializers.IntegerField(min_value = 0),
                       when = serializers.DateTimeField(required = false))
        s = S(data = Dict("name" => "a", "n" => 1, "when" => "2026-01-01T10:00")); is_valid(s); s.data
        is_valid(S(data = Dict("name" => "", "n" => "x")))
    catch e
        @warn "JuangoREST precompile workload failed (please report this)" exception = (e, catch_backtrace())
    finally
        Juango.close_connection!()
        Juango.reset_settings!()
        empty!(API_ROOTS); empty!(API_META); empty!(VIEWSET_BASENAMES)
    end
    nothing
end

@setup_workload begin
    @compile_workload begin
        rest_precompile_workload()
    end
end
