# Caching ----------------------------------------------------------------------------------------------
#
#     cache_set("greeting", "hi"; timeout = 60)        # seconds; nothing = forever, 0 = don't store
#     cache_get("greeting")                             # "hi" (or the default once expired)
#     get_or_set("stats", () -> expensive(); timeout = 300)
#     incr("hits")
#     const home = cache_page(home_view; timeout = 60)   # cache whole GET responses
#     {% cache 600 "sidebar" user.id %} ... {% endcache %}
#
#     configure!(CACHES = Dict("default" => Dict(:backend => :locmem, :max_entries => 1000),
#                              "shared"  => Dict(:backend => :redis, :location => "redis://localhost:6379/0")))
#
# Backends: :locmem (per process, LRU), :db (a table; run `manage.jl createcachetable`),
# :file (a directory, `:location`), :redis and :memcached (small built-in clients, for one server or
# several), :dummy (stores nothing), or a project's own CacheBackend type (see make_cache). :db and :redis store JSON
# (see "serializers" below); `:serializer => :serialization` stores any Julia value instead.

abstract type CacheBackend end

"Options shared by every backend: default timeout, key prefix, version, serializer, culling and key function."
struct CacheConfig
    timeout::Union{Nothing,Float64}
    key_prefix::String
    version::Int
    serializer::Symbol      # :json or :serialization, for the backends that store text (:db, :redis)
    cull_frequency::Int     # a full cache drops 1/cull_frequency of its entries (0: all of them), as Django's CULL_FREQUENCY
    key_function::Any       # nothing, or (key, key_prefix, version) -> the stored key (Django's KEY_FUNCTION)
end

mutable struct LocMemCache <: CacheBackend
    conf::CacheConfig
    store::Dict{String,Tuple{Any,Union{Nothing,Float64}}}     # key => (value, expires)
    stamps::Dict{String,Int}                                # key => last use (a counter), for LRU culling
    clock::Base.RefValue{Int}
    max_entries::Int
    lock::ReentrantLock
end
struct DummyCache <: CacheBackend
    conf::CacheConfig
end
struct DatabaseCache <: CacheBackend
    conf::CacheConfig
    table::String
    max_entries::Int
end

const CACHE_INSTANCES = Dict{String,CacheBackend}()
const CACHE_INSTANCES_LOCK = ReentrantLock()
"The stores of :locmem caches given a :location, shared by every cache with that location (kept across settings changes, as Django's)."
const LOCMEM_STORES = Dict{String,Any}()
push!(SETTINGS_CHANGED_HOOKS, () -> lock(() -> (foreach(close_cache, values(CACHE_INSTANCES)); empty!(CACHE_INSTANCES)), CACHE_INSTANCES_LOCK))
close_cache(::CacheBackend) = nothing

opt(d, k, default) = haskey(d, k) ? d[k] : haskey(d, string(k)) ? d[string(k)] : default

"""
    make_cache(options) -> CacheBackend

The cache a `CACHES` entry describes. `:backend` is one of the built-in names, or a project's own backend (Django's
BACKEND class): a subtype of `Juango.CacheBackend` with a `conf::Juango.CacheConfig` field (the options every cache
takes), made with `MyCache(conf, options)`, which implements

    Juango.raw_get(c, key) -> (found::Bool, value)
    Juango.raw_set(c, key, value, expires)       # expires: a Unix time, or nothing for never
    Juango.raw_delete(c, key) -> Bool            # whether it was there
    Juango.raw_clear(c)

and optionally `Juango.close_cache(c)` (called when the settings change) and `Juango.make_key(c, key, version)` (the
stored key; the default adds the prefix and version, and hashes what memcached couldn't take). It can wrap a built-in
one, made with `make_cache(Dict(:backend => :locmem))`.
"""
function make_cache(d)
    t = opt(d, :timeout, 300)
    ser = Symbol(opt(d, :serializer, :json))
    ser in (:json, :serialization) || throw(ImproperlyConfigured("unknown cache serializer $(repr(ser)); use :json or :serialization"))
    cf = Int(opt(d, :cull_frequency, 3))
    cf >= 0 || throw(ImproperlyConfigured("cache :cull_frequency must be 0 or more"))
    conf = CacheConfig(t === nothing ? nothing : Float64(t), string(opt(d, :key_prefix, "")), Int(opt(d, :version, 1)), ser,
                       cf, opt(d, :key_function, nothing))
    b = opt(d, :backend, :locmem)
    if b isa Type
        b <: CacheBackend || throw(ImproperlyConfigured("cache backend $b isn't a Juango.CacheBackend"))
        return b(conf, d)
    end
    b = Symbol(b)
    if b === :locmem
        # caches with the same :location share one store (Django's LOCATION); without one, each has its own
        loc = opt(d, :location, nothing)
        fresh() = (Dict{String,Tuple{Any,Union{Nothing,Float64}}}(), Dict{String,Int}(), Ref(0), ReentrantLock())
        st = loc === nothing ? fresh() : lock(() -> get!(fresh, LOCMEM_STORES, string(loc)), CACHE_INSTANCES_LOCK)
        return LocMemCache(conf, st[1], st[2], st[3], Int(opt(d, :max_entries, 300)), st[4])
    end
    b === :dummy && return DummyCache(conf)
    b === :db && return DatabaseCache(conf, string(opt(d, :location, "juango_cache")), Int(opt(d, :max_entries, 300)))
    b === :file && return FileBasedCache(conf, abspath(string(opt(d, :location, joinpath(tempdir(), "juango_cache")))),
                                         Int(opt(d, :max_entries, 300)), ReentrantLock())
    # (several servers: a vector, or a string of them separated by `,` or `;`, as Django's LOCATION)
    if b === :memcached
        servers = [parse_memcached_location(l) for l in cache_locations(opt(d, :location, "127.0.0.1:11211"))]
        isempty(servers) && throw(ImproperlyConfigured("no Memcached server in :location"))
        return MemcachedCache(conf, servers, Any[nothing for _ in servers], ReentrantLock())
    end
    if b === :redis
        options = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(something(opt(d, :options, nothing), Dict{Symbol,Any}())))
        servers = [parse_redis_url(l, options) for l in cache_locations(opt(d, :location, "redis://127.0.0.1:6379/0"))]
        isempty(servers) && throw(ImproperlyConfigured("no Redis server in :location"))
        return RedisCache(conf, servers, options, ReentrantLock())
    end
    throw(ImproperlyConfigured("unknown cache backend $(repr(b))"))
end

"""
    cache(name="default") -> CacheBackend

The cache configured under `name` in `settings.CACHES`.
"""
function cache(name::AbstractString = "default")
    lock(CACHE_INSTANCES_LOCK) do
        get!(CACHE_INSTANCES, string(name)) do
            conf = settings.CACHES
            haskey(conf, name) || throw(ImproperlyConfigured("no cache named '$name' in CACHES"))
            make_cache(conf[name])
        end
    end
end

function make_key(c::CacheBackend, key, version)
    k = string(key)
    v = something(version, c.conf.version)
    kf = c.conf.key_function
    kf === nothing || (k = string(kf(k, c.conf.key_prefix, v)))
    (length(k) > 250 || occursin(r"[\x00-\x20\x7f]", k)) && (k = "hashed:" * bytes2hex(sha256(k)))
    kf === nothing ? c.conf.key_prefix * ":" * string(v) * ":" * k : k
end
"How many of `n` entries a full cache drops: `n ÷ cull_frequency`, all of them for 0 (Django's culling)."
cull_count(c::CacheBackend, n) = c.conf.cull_frequency == 0 ? n : max(1, n ÷ c.conf.cull_frequency)
expiry(c::CacheBackend, timeout) = (t = timeout === :default ? c.conf.timeout : timeout; t === nothing ? nothing : time() + t)

# --- backend primitives: raw_get(c, k) -> (found, value); raw_set(c, k, v, expires); raw_delete(c, k); raw_clear(c) ---

touch!(c::LocMemCache, k) = (c.clock[] += 1; c.stamps[k] = c.clock[])
function raw_get(c::LocMemCache, k)
    lock(c.lock) do
        e = get(c.store, k, nothing)
        e === nothing && return (false, nothing)
        v, exp = e
        if exp !== nothing && exp <= time()
            delete!(c.store, k); delete!(c.stamps, k)
            return (false, nothing)
        end
        touch!(c, k)
        (true, deepcopy(v))
    end
end
function raw_set(c::LocMemCache, k, v, exp)
    lock(c.lock) do
        if !haskey(c.store, k) && length(c.store) >= c.max_entries
            # full: drop the least recently used third (cull_frequency) at once (Django culls the same way),
            # so the occasional sort is the only O(n) work
            n = cull_count(c, length(c.store))
            for (old, _) in partialsort!(collect(c.stamps), 1:n; by = last)
                delete!(c.store, old); delete!(c.stamps, old)
            end
        end
        c.store[k] = (deepcopy(v), exp)
        touch!(c, k)
        nothing
    end
end
raw_delete(c::LocMemCache, k) = lock(() -> (delete!(c.stamps, k); pop!(c.store, k, nothing) !== nothing), c.lock)
raw_clear(c::LocMemCache) = lock(() -> (empty!(c.store); empty!(c.stamps); nothing), c.lock)

raw_get(::DummyCache, k) = (false, nothing)
"`raw_get` before a write (add, touch, incr): from the server that takes the writes (Redis's leader, not a replica)."
raw_get_leader(c::CacheBackend, k) = raw_get(c, k)
raw_set(::DummyCache, k, v, exp) = nothing
raw_delete(::DummyCache, k) = false
raw_clear(::DummyCache) = nothing

# --- serializers for stored caches ---------------------------------------------------------------------
#
# The :db and :redis backends store values as text. By default that text is JSON with type tags,
# so values round-trip predictably and reading a cache entry never runs code:
#
#     nothing, Bool, Int64, Float64, String          as JSON
#     Vector, Dict, Tuple, NamedTuple, Pair, Set      recursively (element types kept when simple)
#     Symbol, Char, other integer and float types, BigInt, Rational, NaN/Inf
#     Date, DateTime, Time, ZonedDateTime, periods, UUID, Decimal, SafeString, Vector{UInt8}
#     model instances (their field values, as the database stores them, and annotations) and HttpResponse
#     a QuerySet: its results, as a Vector (as Django's pickle evaluates a queryset)
#
# Anything else is an error when it's stored. `:serializer => :serialization` in a cache's
# settings uses Julia's Serialization instead, which stores any value but, like Django's pickle,
# lets whoever can write to the cache store make the reader construct arbitrary objects (which
# can lead to running code), and breaks across Julia versions. An entry that can't be read is a
# miss, and is deleted.

struct CacheSerializationError <: Exception
    msg::String
end
Base.showerror(io::IO, e::CacheSerializationError) = print(io, "CacheSerializationError: ", e.msg)

const JT = "__jt"      # the tag key; a plain Dict that has this key is stored as a tagged dict

# element types that tagged vectors and dicts keep (anything else comes back as Any)
const CACHE_ELTYPES = Dict{String,Type}(string(T) => T for T in
    (Any, Int64, Float64, String, Bool, Symbol, Date, DateTime, Dates.Time, UUID, Nothing))
cache_eltype(T) = haskey(CACHE_ELTYPES, string(T)) && CACHE_ELTYPES[string(T)] === T ? string(T) : "Any"

const CACHE_PERIODS = Dict{String,Type}(string(nameof(T)) => T for T in (Dates.Year, Dates.Quarter, Dates.Month, Dates.Week, Dates.Day,
    Dates.Hour, Dates.Minute, Dates.Second, Dates.Millisecond, Dates.Microsecond, Dates.Nanosecond))

const CACHE_INT_TYPES = Dict{String,Type}(string(T) => T for T in
    (Int8, Int16, Int32, Int128, UInt8, UInt16, UInt32, UInt64, UInt128))

tagged(tag, v) = Dict{String,Any}(JT => tag, "v" => v)

cache_encode(::Union{Nothing,Missing}) = nothing
cache_encode(v::Bool) = v
cache_encode(v::Int64) = v
cache_encode(v::String) = v
cache_encode(v::AbstractString) = String(v)
cache_encode(v::Float64) = isfinite(v) ? v : tagged("float", string(v))
cache_encode(v::Union{Float16,Float32}) = tagged("float32", string(v))
cache_encode(v::BigInt) = tagged("bigint", string(v))
cache_encode(v::Integer) = haskey(CACHE_INT_TYPES, string(typeof(v))) ? Dict{String,Any}(JT => "int", "t" => string(typeof(v)), "v" => string(v)) :
    throw(CacheSerializationError("can't store a $(typeof(v)) in the cache"))
cache_encode(v::Rational) = Dict{String,Any}(JT => "rational", "n" => cache_encode(numerator(v)), "d" => cache_encode(denominator(v)))
cache_encode(v::Symbol) = tagged("sym", string(v))
cache_encode(v::Char) = tagged("char", string(v))
cache_encode(v::Date) = tagged("date", string(v))
cache_encode(v::DateTime) = tagged("datetime", string(v))
cache_encode(v::Dates.Time) = tagged("time", string(v))
const CACHE_UTC = TimeZones.TimeZone("UTC")
cache_encode(v::TimeZones.ZonedDateTime) =
    Dict{String,Any}(JT => "zdt", "v" => string(DateTime(TimeZones.astimezone(v, CACHE_UTC))), "tz" => string(TimeZones.timezone(v)))
cache_encode(v::UUID) = tagged("uuid", string(v))
cache_encode(v::Decimal) = tagged("decimal", string(v))
cache_encode(v::Dates.Period) = Dict{String,Any}(JT => "period", "t" => string(nameof(typeof(v))), "v" => Dates.value(v))
cache_encode(v::Dates.CompoundPeriod) = tagged("periods", Any[cache_encode(p) for p in v.periods])
cache_encode(v::SafeString) = tagged("safe", v.s)
cache_encode(v::Vector{UInt8}) = tagged("bytes", base64encode(v))
function cache_encode(v::AbstractVector)
    items = Any[cache_encode(x) for x in v]
    T = cache_eltype(eltype(v))
    T == "Any" ? items : Dict{String,Any}(JT => "vec", "t" => T, "v" => items)
end
cache_encode(v::Tuple) = tagged("tuple", Any[cache_encode(x) for x in v])
cache_encode(v::NamedTuple) = Dict{String,Any}(JT => "nt", "k" => String[string(k) for k in keys(v)], "v" => Any[cache_encode(x) for x in v])
cache_encode(v::Pair) = tagged("pair", Any[cache_encode(v.first), cache_encode(v.second)])
cache_encode(v::AbstractSet) = Dict{String,Any}(JT => "set", "t" => cache_eltype(eltype(v)), "v" => Any[cache_encode(x) for x in v])
function cache_encode(v::AbstractDict)
    K, V = keytype(v), valtype(v)
    if K <: AbstractString && V === Any && !haskey(v, JT)
        return Dict{String,Any}(string(k) => cache_encode(x) for (k, x) in v)
    end
    Dict{String,Any}(JT => "dict", "kt" => cache_eltype(K), "vt" => cache_eltype(V),
                     "v" => Any[Any[cache_encode(k), cache_encode(x)] for (k, x) in v])
end
function cache_encode(m::Model)
    T = typeof(m)
    data = (getfield(m, :_data)::Dict{Symbol,Any})
    fields = Dict{String,Any}()
    for f in all_fields(T)
        a = attname(f)
        haskey(data, a) || continue                       # deferred: loaded from the database on access
        v = data[a]
        # (bytes stay bytes: to_db would give PostgreSQL's hex text for them)
        fields[string(a)] = if v === nothing
            nothing
        elseif v isa Vector{UInt8}
            cache_encode(v)
        else
            cache_encode(to_db(f, v))
        end
    end
    out = Dict{String,Any}(JT => "model", "model" => model_label(T), "id" => cache_encode(data[:id]),
                           "fields" => fields, "db" => cache_encode(instance_db(m)))
    # annotations and extra values the row has (`annotate(qs; n = Count(:books))`), kept as Django's pickle keeps them
    names = Set(attname(f) for f in all_fields(T))
    extra = Dict{String,Any}(string(k) => cache_encode(v) for (k, v) in data if k !== :id && !(k in names))
    isempty(extra) || (out["extra"] = extra)
    # its fetch mode, as Django's pickle keeps _state.fetch_mode (not its peers)
    mode = get(getfield(m, :_cache)::Dict{Symbol,Any}, :__fetch_mode, nothing)
    mode === nothing || (out["fetch_mode"] = string(mode))
    out
end
# a QuerySet is stored as its results (Django's pickle evaluates it): it comes back as a Vector
cache_encode(@nospecialize(qs::QuerySet)) = cache_encode(collect(qs))
function cache_encode(r::HttpResponse)
    is_streaming(r) && throw(CacheSerializationError("can't store a streaming response in the cache"))
    Dict{String,Any}(JT => "response", "status" => r.status, "headers" => Any[Any[k, v] for (k, v) in r.headers],
                     "body" => base64encode(r.body), "cookies" => copy(r.cookies))
end
cache_encode(v) = throw(CacheSerializationError(
    "can't store a $(typeof(v)) in the cache with the JSON serializer: store plain data, or set :serializer => :serialization for this cache"))

typed_vector(t, items) = (T = get(CACHE_ELTYPES, t, Any); T === Any ? items : convert(Vector{T}, items))

cache_decode(v::Vector) = Any[cache_decode(x) for x in v]
cache_decode(v) = v
function cache_decode(d::AbstractDict)
    tag = get(d, JT, nothing)
    tag === nothing && return Dict{String,Any}(k => cache_decode(x) for (k, x) in d)
    v = get(d, "v", nothing)
    tag == "float" && return parse(Float64, v)
    tag == "float32" && return parse(Float32, v)
    tag == "bigint" && return parse(BigInt, v)
    tag == "int" && return parse(CACHE_INT_TYPES[d["t"]], v)
    tag == "rational" && return cache_decode(d["n"]) // cache_decode(d["d"])
    tag == "sym" && return Symbol(v)
    tag == "char" && return only(v)
    tag == "date" && return Date(v)
    tag == "datetime" && return DateTime(v)
    tag == "time" && return Dates.Time(v)
    tag == "zdt" && return TimeZones.astimezone(TimeZones.ZonedDateTime(DateTime(v), CACHE_UTC), tz_named(d["tz"]))
    tag == "uuid" && return UUID(v)
    tag == "decimal" && return parse(Decimal, v)
    tag == "period" && return CACHE_PERIODS[d["t"]](d["v"])
    tag == "periods" && return Dates.CompoundPeriod(Dates.Period[cache_decode(p) for p in v])
    tag == "safe" && return SafeString(v)
    tag == "bytes" && return base64decode(v)
    tag == "vec" && return typed_vector(d["t"], Any[cache_decode(x) for x in v])
    tag == "tuple" && return Tuple(cache_decode(x) for x in v)
    tag == "nt" && return NamedTuple{Tuple(Symbol.(d["k"]))}(Tuple(cache_decode(x) for x in v))
    tag == "pair" && return cache_decode(v[1]) => cache_decode(v[2])
    tag == "set" && return Set{get(CACHE_ELTYPES, d["t"], Any)}(cache_decode(x) for x in v)
    if tag == "dict"
        K, V = get(CACHE_ELTYPES, d["kt"], Any), get(CACHE_ELTYPES, d["vt"], Any)
        return Dict{K,V}(cache_decode(p[1]) => cache_decode(p[2]) for p in v)
    end
    if tag == "model"
        T = get_model(d["model"])
        data = Dict{Symbol,Any}(:id => cache_decode(d["id"]))
        for f in all_fields(T)
            a = string(attname(f))
            haskey(d["fields"], a) && (data[attname(f)] = from_db(f, cache_decode(d["fields"][a])))
        end
        for (k, v) in get(d, "extra", Dict{String,Any}())
            data[Symbol(k)] = cache_decode(v)
        end
        db = cache_decode(d["db"])
        c = Dict{Symbol,Any}()
        mode = get(d, "fetch_mode", nothing)
        mode isa AbstractString && (s = Symbol(mode); s in (FETCH_ONE, FETCH_PEERS, FETCH_RAISE)) && (c[:__fetch_mode] = s)
        return T(data, c, db)
    end
    if tag == "response"
        r = HttpResponse(base64decode(d["body"]); status = d["status"])
        r.headers = Pair{String,String}[String(h[1]) => String(h[2]) for h in d["headers"]]
        r.cookies = String[c for c in d["cookies"]]
        return r
    end
    throw(CacheSerializationError("unknown cache value tag $(repr(tag))"))
end

"Text for a stored cache entry: JSON with type tags, or base64 of Julia's Serialization."
function serialize_value(c, v)
    c.conf.serializer === :serialization || return JSON.json(cache_encode(v))
    io = IOBuffer(); Serialization.serialize(io, v); base64encode(take!(io))
end
deserialize_value(c, s) = c.conf.serializer === :serialization ? Serialization.deserialize(IOBuffer(base64decode(s))) :
    cache_decode(JSON.parse(s))

"Read a stored entry: `(true, value)`, or a miss (deleting the entry) when it can't be read."
function read_entry(c, k, s)
    try
        (true, deserialize_value(c, s))
    catch e
        e isa InterruptException && rethrow()
        @debug "unreadable cache entry; treated as a miss" key = k exception = e
        raw_delete(c, k)
        (false, nothing)
    end
end


function raw_get(c::DatabaseCache, k)
    rows = execute("SELECT \"value\", \"expires\" FROM \"$(c.table)\" WHERE \"cache_key\" = ?", [k])
    isempty(rows) && return (false, nothing)
    exp = rows[1][:expires]
    if exp !== nothing && Float64(exp) <= time()
        raw_delete(c, k)
        return (false, nothing)
    end
    read_entry(c, k, String(rows[1][:value]))
end
"A full database cache (max_entries) drops its expired rows, then a cull_frequency share by key order (Django's `_cull`)."
function cull_db!(c::DatabaseCache)
    t = "\"$(c.table)\""
    rowcount() = Int(only(execute("SELECT COUNT(*) AS n FROM $t"))[:n])
    rowcount() <= c.max_entries && return      # (more than max_entries, as Django's database cache)
    execute_changes("DELETE FROM $t WHERE \"expires\" IS NOT NULL AND \"expires\" <= ?", [time()])
    n = rowcount()
    n <= c.max_entries && return
    c.conf.cull_frequency == 0 && return (execute("DELETE FROM $t"); nothing)
    rows = execute("SELECT \"cache_key\" FROM $t ORDER BY \"cache_key\" LIMIT 1 OFFSET $(cull_count(c, n))")
    isempty(rows) || execute_changes("DELETE FROM $t WHERE \"cache_key\" < ?", [rows[1][:cache_key]])
    nothing
end
function raw_set(c::DatabaseCache, k, v, exp)
    val = serialize_value(c, v)
    atomic() do
        execute_changes("DELETE FROM \"$(c.table)\" WHERE \"cache_key\" = ?", [k]) == 0 && cull_db!(c)
        # (#352) another request may have set the key meanwhile: then this value replaces it, not a unique violation (a 500)
        try
            atomic(() -> execute("INSERT INTO \"$(c.table)\" (\"cache_key\", \"value\", \"expires\") VALUES (?, ?, ?)", [k, val, exp]))
        catch e
            e isa IntegrityError || rethrow()
            execute_changes("UPDATE \"$(c.table)\" SET \"value\" = ?, \"expires\" = ? WHERE \"cache_key\" = ?", [val, exp, k])
        end
    end
end
raw_delete(c::DatabaseCache, k) = execute_changes("DELETE FROM \"$(c.table)\" WHERE \"cache_key\" = ?", [k]) > 0
raw_clear(c::DatabaseCache) = execute("DELETE FROM \"$(c.table)\"")

"Create the database cache table (`manage.jl createcachetable`)."
function create_cache_table(name = "default")
    c = cache(name)
    c isa DatabaseCache || return nothing
    b = backend()
    t = Table(c.table, "juango", "CacheEntry",
              [Column("cache_key", :string; max_length = 255, unique = true), Column("value", :string), Column("expires", :float; null = true)])
    table_exists(b, c.table) || foreach(execute, first(create_table_sql(b, t; if_not_exists = true)))
    nothing
end

# Redis: just enough of the RESP protocol
resp_encode(args) = "*$(length(args))\r\n" * join(["\$$(ncodeunits(a))\r\n$a\r\n" for a in string.(args)])
function resp_read(io)
    l = readline(io)
    isempty(l) && throw(ErrorException("Redis connection closed"))
    t, rest = l[1], l[2:end]
    t == '+' && return rest
    t == '-' && throw(ErrorException("Redis error: $rest"))
    t == ':' && return parse(Int, rest)
    if t == '$'
        n = parse(Int, rest)
        n < 0 && return nothing
        s = String(read(io, n)); read(io, 2)
        return s
    end
    t == '*' && (n = parse(Int, rest); return n < 0 ? nothing : Any[resp_read(io) for _ in 1:n])
    throw(ErrorException("bad Redis reply: $l"))
end

"One Redis server of a cache: where it is, how to log in, and its connection."
mutable struct RedisServer
    host::String
    port::Int
    db::Int
    username::Union{Nothing,String}
    password::Union{Nothing,String}
    tls::Bool
    sock::Any
end
const REDIS_URL = r"^(rediss?)://(?:([^:@/]*)(?::([^@/]*))?@)?(\[[^\]/]+\]|[^:/@?\[]+)(?::(\d+))?(?:/(\d*))?$"
"""
A Redis server from its URL, as redis-py's `from_url`: `redis://[[username]:password@]host[:port][/db]`, and `rediss://`
for TLS. The user name and password may be %-encoded; `:options` (`db`, `username`, `password`) override the URL's.
"""
function parse_redis_url(url::AbstractString, options = Dict{Symbol,Any}())
    m = match(REDIS_URL, strip(url))
    m === nothing && throw(ImproperlyConfigured("bad Redis location $(repr(url)); use redis[s]://[[username]:password@]host[:port][/db]"))
    user = m[2] === nothing || isempty(m[2]) ? nothing : URIs.unescapeuri(m[2])
    pass = m[3] === nothing ? nothing : URIs.unescapeuri(m[3])
    host = startswith(m[4], "[") ? m[4][2:end-1] : m[4]
    db = m[6] === nothing || isempty(m[6]) ? 0 : parse(Int, m[6])
    o(k, d) = (v = opt(options, k, nothing); v === nothing ? d : v)
    pw = o(:password, pass)
    RedisServer(String(host), m[5] === nothing ? 6379 : parse(Int, m[5]), Int(o(:db, db)),
                (u = o(:username, user); u === nothing ? nothing : string(u)), pw === nothing ? nothing : string(pw),
                m[1] == "rediss", nothing)
end
"A cache's servers, as Django's: a vector, or a string of them separated by `,` or `;`."
cache_locations(loc) = loc isa AbstractVector ? String[string(strip(string(l))) for l in loc] :
                       String[string(strip(l)) for l in split(string(loc), r"[;,]") if !isempty(strip(l))]

mutable struct RedisCache <: CacheBackend
    conf::CacheConfig
    servers::Vector{RedisServer}       # the first takes the writes; reads go to one of the others (replicas), as Django's
    options::Dict{Symbol,Any}          # ssl_ca_certs, ssl_cert_reqs (:none), ssl_certfile, ssl_keyfile: redis-py's names
    lock::ReentrantLock
end
close_cache(c::RedisCache) = foreach(c.servers) do s
    s.sock === nothing || try close(s.sock) catch end
    s.sock = nothing
end
"The server for a command (Django's _get_connection_pool_index): the first for writes, one of the others for reads."
redis_server_index(c::RedisCache, write::Bool) = write || length(c.servers) == 1 ? 1 : rand(2:length(c.servers))

function redis_connect(c::RedisCache, s::RedisServer)
    s.tls || return Sockets.connect(s.host, s.port)
    tcp = TCP.connect((occursin(':', s.host) ? "[$(s.host)]" : s.host) * ":$(s.port)")
    try
        o(k) = (v = opt(c.options, k, nothing); v === nothing ? nothing : string(v))
        verify = lowercase(something(o(:ssl_cert_reqs), "required")) != "none"
        conn = TLS.client(tcp, TLS.Config(; server_name = s.host, verify_peer = verify, ca_file = o(:ssl_ca_certs),
                                          cert_file = o(:ssl_certfile), key_file = o(:ssl_keyfile)))
        TLS.handshake!(conn)
        conn
    catch
        close(tcp)
        rethrow()
    end
end
function redis(c::RedisCache, args...; write::Bool = true)
    lock(c.lock) do
        s = c.servers[redis_server_index(c, write)]
        # (#353) the connection is kept only once AUTH and SELECT worked (a failed SELECT would otherwise leave it on db 0), and
        # dropped when a command fails half-way (a reply left unread would answer the next command)
        if s.sock === nothing || !isopen(s.sock)
            sock = redis_connect(c, s)
            try
                # (AUTH user password: a Redis 6 ACL user)
                s.password === nothing || (Base.write(sock, resp_encode(s.username === nothing ? ["AUTH", s.password] : ["AUTH", s.username, s.password]));
                                           resp_read(sock))
                s.db == 0 || (Base.write(sock, resp_encode(["SELECT", s.db])); resp_read(sock))
            catch
                close(sock)
                rethrow()
            end
            s.sock = sock
        end
        try
            Base.write(s.sock, resp_encode(collect(args)))
            resp_read(s.sock)
        catch
            try close(s.sock) catch end
            s.sock = nothing
            rethrow()
        end
    end
end
function raw_get(c::RedisCache, k; write::Bool = false)
    v = redis(c, "GET", k; write = write)
    v === nothing ? (false, nothing) : read_entry(c, k, v)
end
raw_get_leader(c::RedisCache, k) = raw_get(c, k; write = true)
function raw_set(c::RedisCache, k, v, exp)
    s = serialize_value(c, v)
    exp === nothing ? redis(c, "SET", k, s) :
        redis(c, "SET", k, s, "PX", max(1, round(Int, (exp - time()) * 1000)))
    nothing
end
raw_delete(c::RedisCache, k) = redis(c, "DEL", k) > 0
raw_clear(c::RedisCache) = (redis(c, "FLUSHDB"); nothing)

# File-based cache: one file per key in a directory (Django's FileBasedCache)
mutable struct FileBasedCache <: CacheBackend
    conf::CacheConfig
    dir::String
    max_entries::Int
    lock::ReentrantLock
end
cache_file(c::FileBasedCache, k) = joinpath(c.dir, bytes2hex(sha256(k)) * ".jcache")
function raw_get(c::FileBasedCache, k)
    p = cache_file(c, k)
    text = lock(() -> isfile(p) ? read(p, String) : nothing, c.lock)
    text === nothing && return (false, nothing)
    head, _, body = partition_str(text, '\n')
    exp = isempty(head) ? nothing : tryparse(Float64, head)
    if exp !== nothing && exp <= time()
        raw_delete(c, k)
        return (false, nothing)
    end
    read_entry(c, k, body)
end
function raw_set(c::FileBasedCache, k, v, exp)
    s = serialize_value(c, v)
    lock(c.lock) do
        mkpath(c.dir)
        files = filter(endswith(".jcache"), readdir(c.dir))
        p = cache_file(c, k)
        if !isfile(p) && length(files) >= c.max_entries       # full: drop the oldest third (cull_frequency), as Django culls
            byage = sort(files; by = f -> mtime(joinpath(c.dir, f)))
            foreach(f -> rm(joinpath(c.dir, f); force = true), byage[1:cull_count(c, length(byage))])
        end
        tmp = p * "." * random_string(8) * ".tmp"
        write(tmp, (exp === nothing ? "" : string(exp)) * "\n" * s)
        mv(tmp, p; force = true)                               # readers never see half a file
    end
    nothing
end
raw_delete(c::FileBasedCache, k) = lock(() -> (p = cache_file(c, k); isfile(p) ? (rm(p); true) : false), c.lock)
raw_clear(c::FileBasedCache) = lock(c.lock) do
    isdir(c.dir) && foreach(f -> endswith(f, ".jcache") && rm(joinpath(c.dir, f); force = true), readdir(c.dir))
    nothing
end

# Memcached: just enough of the text protocol
mutable struct MemcachedCache <: CacheBackend
    conf::CacheConfig
    servers::Vector{Tuple{String,Int}}     # each key lives on one of them, picked by its hash
    socks::Vector{Any}
    lock::ReentrantLock
end
function parse_memcached_location(loc::AbstractString)
    m = match(r"^(?:memcached://)?(\[[^\]/]+\]|[^:/\[]+)(?::(\d+))?/?$", loc)
    m === nothing && throw(ImproperlyConfigured("bad Memcached location $(repr(loc)); use host:port"))
    (String(startswith(m[1], "[") ? m[1][2:end-1] : m[1]), m[2] === nothing ? 11211 : parse(Int, m[2]))
end
close_cache(c::MemcachedCache) = for i in eachindex(c.socks)
    c.socks[i] === nothing || try close(c.socks[i]) catch end
    c.socks[i] = nothing
end
"The server a key lives on: always the same one for a key, in every process."
memcached_server(c::MemcachedCache, k) =
    length(c.servers) == 1 ? 1 : 1 + Int(mod(ntoh(reinterpret(UInt32, sha1(k)[1:4])[1]), length(c.servers)))
function memcached(f, c::MemcachedCache, i::Integer = 1)
    lock(c.lock) do
        sock = c.socks[i]
        (sock === nothing || !isopen(sock)) && (sock = c.socks[i] = Sockets.connect(c.servers[i]...))
        try
            f(sock)
        catch
            try close(sock) catch end           # a broken connection is opened again next time
            c.socks[i] = nothing
            rethrow()
        end
    end
end
mc_line(io) = (l = readline(io); isempty(l) && !isopen(io) ? throw(ErrorException("memcached connection closed")) : l)
function raw_get(c::MemcachedCache, k)
    data = memcached(c, memcached_server(c, k)) do io
        write(io, "get $k\r\n")
        l = mc_line(io)
        l == "END" && return nothing
        startswith(l, "VALUE ") || throw(ErrorException("memcached: $l"))
        n = parse(Int, split(l)[4])
        d = String(read(io, n)); read(io, 2)
        mc_line(io) == "END" || throw(ErrorException("memcached: expected END"))
        d
    end
    data === nothing ? (false, nothing) : read_entry(c, k, data)
end
function raw_set(c::MemcachedCache, k, v, exp)
    s = serialize_value(c, v)
    ttl = exp === nothing ? 0 : max(1, round(Int, exp))       # an absolute Unix time (memcached reads big numbers so)
    memcached(c, memcached_server(c, k)) do io
        write(io, "set $k 0 $ttl $(ncodeunits(s))\r\n", s, "\r\n")
        r = mc_line(io)
        r == "STORED" || throw(ErrorException("memcached: $r"))
    end
    nothing
end
raw_delete(c::MemcachedCache, k) = memcached(io -> (write(io, "delete $k\r\n"); mc_line(io) == "DELETED"), c, memcached_server(c, k))
raw_clear(c::MemcachedCache) = (foreach(i -> memcached(io -> (write(io, "flush_all\r\n"); mc_line(io)), c, i), eachindex(c.servers)); nothing)

# --- the API --------------------------------------------------------------------------------------------------

"Get a cached value (or `default`)."
function cache_get(key, default = nothing; version = nothing, cache_name = "default")
    t0 = time()
    c = cache(cache_name)
    found, v = raw_get(c, make_key(c, key, version))
    r = found ? v : default
    current_debug_record() === nothing || record_cache_call!("get", key, found ? r : nothing, time() - t0, cache_name)
    r
end

"(the debug toolbar's cache panel) Record a cache call when a request is being recorded."
cache_traced(f, op, key, cache_name) = current_debug_record() === nothing ? f() :
    (t0 = time(); r = f(); record_cache_call!(op, key, r, time() - t0, cache_name); r)

"""
    cache_set(key, value; timeout=:default, version=nothing, cache_name="default")

Store a value. `timeout` is in seconds (`nothing` for ever, `0` to not store); `:default`
uses the cache's configured timeout.
"""
function cache_set(key, value; timeout = :default, version = nothing, cache_name = "default")
    current_debug_record() === nothing ||
        return cache_traced(() -> cache_set_(key, value, timeout, version, cache_name), "set", key, cache_name)
    cache_set_(key, value, timeout, version, cache_name)
end
function cache_set_(key, value, timeout, version, cache_name)
    c = cache(cache_name)
    timeout == 0 && return (raw_delete(c, make_key(c, key, version)); nothing)
    raw_set(c, make_key(c, key, version), value, expiry(c, timeout))
    nothing
end

"Store only if the key isn't cached yet; returns whether it stored."
function cache_add(key, value; timeout = :default, version = nothing, cache_name = "default")
    current_debug_record() === nothing ||
        return cache_traced(() -> cache_add_(key, value, timeout, version, cache_name), "add", key, cache_name)
    cache_add_(key, value, timeout, version, cache_name)
end
function cache_add_(key, value, timeout, version, cache_name)
    c = cache(cache_name)
    k = make_key(c, key, version)
    first(raw_get_leader(c, k)) && return false
    # (a zero timeout: added, and gone at once; not sent to a server, whose expiry is only to the second or millisecond)
    timeout == 0 || raw_set(c, k, value, expiry(c, timeout))
    true
end

"""
    cache_touch(key; timeout=:default, version=nothing, cache_name="default") -> Bool

Give a cached key a new timeout (Django's `touch`); returns whether the key was cached.
"""
function cache_touch(key; timeout = :default, version = nothing, cache_name = "default")
    c = cache(cache_name)
    k = make_key(c, key, version)
    if c isa LocMemCache
        return lock(c.lock) do
            first(raw_get(c, k)) || return false
            c.store[k] = (c.store[k][1], expiry(c, timeout))
            true
        end
    end
    found, v = raw_get_leader(c, k)
    found && (timeout == 0 ? raw_delete(c, k) : raw_set(c, k, v, expiry(c, timeout)))
    found
end

"Remove a key; returns whether it was cached."
cache_delete(key; version = nothing, cache_name = "default") =
    cache_traced(() -> (c = cache(cache_name); raw_delete(c, make_key(c, key, version))), "delete", key, cache_name)
"Whether a key is cached."
cache_has(key; version = nothing, cache_name = "default") =
    cache_traced(() -> (c = cache(cache_name); first(raw_get(c, make_key(c, key, version)))), "has_key", key, cache_name)
"Empty the whole cache."
cache_clear(; cache_name = "default") = cache_traced(() -> raw_clear(cache(cache_name)), "clear", "", cache_name)

"""
    get_or_set(key, f_or_value; timeout, version, cache_name)
    get_or_set(key; timeout, ...) do ... end

The cached value for `key`, computing and storing `f()` (or storing the value) on a miss.
"""
function get_or_set(key, f; timeout = :default, version = nothing, cache_name = "default")
    cache_traced(() -> get_or_set_(key, f, timeout, version, cache_name), "get_or_set", key, cache_name)
end
function get_or_set_(key, f, timeout, version, cache_name)
    c = cache(cache_name)
    k = make_key(c, key, version)
    found, v = raw_get(c, k)
    found && return v
    v = f isa Base.Callable ? f() : f
    timeout == 0 || raw_set(c, k, v, expiry(c, timeout))
    v
end

get_or_set(f::Base.Callable, key; kw...) = get_or_set(key, f; kw...)       # do-block form, like get!(f, d, k)

"Several values at once: a `Dict` of the keys that are cached."
cache_get_many(keys; version = nothing, cache_name = "default") =
    Dict(k => v for (k, v) in ((k, cache_get(k, NOTFOUND; version = version, cache_name = cache_name)) for k in keys) if v !== NOTFOUND)
"Set several values: `cache_set_many(Dict(\"a\" => 1, \"b\" => 2))`; returns the keys that couldn't be stored (none: Django's `[]`)."
cache_set_many(d; timeout = :default, version = nothing, cache_name = "default") =
    (foreach(((k, v),) -> cache_set(k, v; timeout = timeout, version = version, cache_name = cache_name), d); String[])
"Remove several keys (Django's `delete_many`)."
cache_delete_many(keys; version = nothing, cache_name = "default") =
    (foreach(k -> cache_delete(k; version = version, cache_name = cache_name), keys); nothing)

"""
    incr(key, delta=1) -> new value

Add to a cached number (it must exist). Atomic on :locmem; on the other caches, among this process's calls only
(Redis's values are stored serialized: a GET and a SET, not INCRBY).
"""
function incr(key, delta::Integer = 1; version = nothing, cache_name = "default")
    cache_traced(() -> incr_(key, delta, version, cache_name), "incr", key, cache_name)
end
function incr_(key, delta, version, cache_name)
    c = cache(cache_name)
    k = make_key(c, key, version)
    c isa RedisCache && first(raw_get_leader(c, k)) == false && throw(KeyError(key))
    lock(c isa LocMemCache ? c.lock : CACHE_INCR_LOCK) do
        found, v = raw_get_leader(c, k)
        found || throw(KeyError(key))
        nv = v + delta
        exp = c isa LocMemCache ? c.store[k][2] : expiry(c, :default)
        raw_set(c, k, nv, exp)
        nv
    end
end
const CACHE_INCR_LOCK = ReentrantLock()
decr(key, delta::Integer = 1; kw...) = incr(key, -delta; kw...)

"Bump a key's version, invalidating the old value: `incr_version(\"menu\")`; returns the new version."
function incr_version(key, delta::Integer = 1; version = nothing, cache_name = "default")
    c = cache(cache_name)
    v = something(version, c.conf.version)
    found, val = raw_get_leader(c, make_key(c, key, v))
    found || throw(KeyError(key))
    raw_set(c, make_key(c, key, v + delta), val, expiry(c, :default))
    raw_delete(c, make_key(c, key, v))
    v + delta
end
"Move a key to the version before (Django's `decr_version`); returns the new version."
decr_version(key, delta::Integer = 1; kw...) = incr_version(key, -delta; kw...)

# --- whole responses ---------------------------------------------------------------------------------------
#
# As Django's (#474): a page is stored under a key made of the URL, the values of the request headers its
# response's Vary names, and the language and time zone. learn_cache_key records, per URL, which headers those
# are; get_cache_key builds a request's key from that record before the view runs (none until a response
# taught it).

# (#345) a request with a session cookie or credentials may get a page of its own: it neither gets a cached page
# nor leaves one for everyone else
personal_request(req) = haskey(req.COOKIES, string(settings.SESSION_COOKIE_NAME)) || header(req, "authorization") !== nothing

"The language and time zone a request's page cache key ends with (Django's `_i18n_cache_key_suffix`)."
function i18n_cache_key_suffix(req, key::AbstractString)
    meta = getfield(req, :meta)
    settings.USE_I18N && (key *= "." * string(something(get(meta, :cache_language, nothing), get(meta, :LANGUAGE_CODE, nothing), get_language())))
    settings.USE_TZ && (key *= "." * string(TimeZones.name(get_current_timezone())))
    key
end
# a header list entry (Django's META name, HTTP_ACCEPT_ENCODING) as a request header
vary_header_value(req, h::AbstractString) = header(req, replace(h[6:end], '_' => '-'))
function generate_page_cache_key(req, method, headerlist, key_prefix)
    io = IOBuffer()
    for h in headerlist
        v = vary_header_value(req, h)
        # (an absent header isn't an empty one, RFC 9111 4.1: a marker no netstring can be)
        v === nothing ? write(io, "-,") : write(io, string(ncodeunits(v)), ":", v, ",")
    end
    url = md5_hex(Vector{UInt8}(codeunits(build_absolute_uri(req))))
    i18n_cache_key_suffix(req, "views.decorators.cache.cache_page.$key_prefix.$method.$url.$(md5_hex(take!(io)))")
end
generate_page_cache_header_key(req, key_prefix) =
    i18n_cache_key_suffix(req, "views.decorators.cache.cache_header.$key_prefix.$(md5_hex(Vector{UInt8}(codeunits(build_absolute_uri(req)))))")

"""
    get_cache_key(req; key_prefix = CACHE_MIDDLEWARE_KEY_PREFIX, method = "GET", cache_name = CACHE_MIDDLEWARE_ALIAS)

The page cache key of a request (Django's): its URL, the headers its URL's responses vary on, its language and
time zone. `nothing` until `learn_cache_key` has recorded the headers for the URL.
"""
function get_cache_key(req::Request; key_prefix = nothing, method = "GET", cache_name = nothing)
    prefix = string(something(key_prefix, settings.CACHE_MIDDLEWARE_KEY_PREFIX))
    headerlist = cache_get(generate_page_cache_header_key(req, prefix); cache_name = something(cache_name, settings.CACHE_MIDDLEWARE_ALIAS))
    headerlist === nothing ? nothing : generate_page_cache_key(req, method, headerlist, prefix)
end

"""
    learn_cache_key(req, resp; cache_timeout = CACHE_MIDDLEWARE_SECONDS, key_prefix, cache_name) -> key

Record which request headers the response varies on (its `Vary`), for its URL, and give the request's page cache
key (Django's). With `USE_I18N` the key has the language, so `Accept-Language` isn't one of them.
"""
function learn_cache_key(req::Request, resp; cache_timeout = nothing, key_prefix = nothing, cache_name = nothing)
    prefix = string(something(key_prefix, settings.CACHE_MIDDLEWARE_KEY_PREFIX))
    headerlist = String[]
    for h in split(something(getheader(resp, "Vary"), ""), ',')
        h = uppercase(replace(strip(h), '-' => '_'))
        isempty(h) || (h == "ACCEPT_LANGUAGE" && settings.USE_I18N) || push!(headerlist, "HTTP_" * h)
    end
    sort!(headerlist)
    cache_set(generate_page_cache_header_key(req, prefix), headerlist;
              timeout = something(cache_timeout, settings.CACHE_MIDDLEWARE_SECONDS), cache_name = something(cache_name, settings.CACHE_MIDDLEWARE_ALIAS))
    generate_page_cache_key(req, req.method, headerlist, prefix)
end

# a response that may be stored for everyone (not one that sets cookies or varies on them, #345; nor a private,
# no-cache or no-store one, nor Vary: *, as Django's)
cacheable(req, resp) = req.method in ("GET", "HEAD") && resp.status == 200 && isempty(resp.cookies) && !is_streaming(resp) &&
    !has_vary_header(resp, "Cookie") && !has_vary_header(resp, "*") &&
    !occursin(r"(^|[\s,])(no-store|no-cache|private)\b"i, something(getheader(resp, "Cache-Control"), ""))

# the page for a request from the cache, or nothing; marks the request for update_page_cache! on a miss
function fetch_page_cache(req, key_prefix, cache_name)
    meta = getfield(req, :meta)
    if !(req.method in ("GET", "HEAD")) || personal_request(req)
        meta[:cache_update_cache] = false
        return nothing
    end
    # (a site-wide cache in front of LocaleMiddleware keys on the language that middleware will choose: the one
    # the page will be in)
    settings.USE_I18N && !haskey(meta, :LANGUAGE_CODE) && any(m -> m === LocaleMiddleware, settings.MIDDLEWARE) &&
        (meta[:cache_language] = language_from_request(req))
    k = get_cache_key(req; key_prefix, method = "GET", cache_name)
    hit = k === nothing ? nothing : cache_get(k; cache_name)
    if hit === nothing && k !== nothing && req.method == "HEAD"
        hit = cache_get(get_cache_key(req; key_prefix, method = "HEAD", cache_name); cache_name)
    end
    meta[:cache_update_cache] = hit === nothing
    hit
end

# store a response fetch_page_cache missed, if it may be; `page_timeout` (cache_page's) wins over the response's
# max-age, which wins over `cache_timeout`
function update_page_cache!(req, resp, key_prefix, cache_name, cache_timeout, page_timeout = nothing)
    get(getfield(req, :meta), :cache_update_cache, false) === true || return resp
    cacheable(req, resp) || return resp
    t = page_timeout
    if t === nothing
        t = get_max_age(resp)
        t === nothing ? (t = cache_timeout) : t == 0 && return resp
    end
    patch_response_headers!(resp; cache_timeout = t)
    t > 0 && cache_set(learn_cache_key(req, resp; cache_timeout = t, key_prefix, cache_name), resp; timeout = t, cache_name)
    resp
end
# (a view reading request.htmx: HtmxMiddleware adds Vary: HX-Request after cache_page has stored the response)
pending_vary!(req, resp) = (get(getfield(req, :meta), :htmx_vary, false) === true && patch_vary!(resp, "HX-Request"); resp)

"""
    cache_page(view; timeout = nothing, key_prefix = "", cache_name = "default")

Cache a view's GET/HEAD 200 responses (Django's `cache_page`): by URL, the request headers the response varies on
(`Vary`), the language and the time zone. Responses that set cookies or vary on the cookie (session-dependent pages)
aren't cached, nor are requests with a session cookie or credentials. `timeout` (else the response's max-age, else
the cache's timeout) sets how long; the response gets `Expires` and `Cache-Control: max-age`.
"""
function cache_page(view; timeout = nothing, key_prefix = "", cache_name = "default")
    w = function (req; kw...)
        hit = fetch_page_cache(req, key_prefix, cache_name)
        hit === nothing || return hit
        resp = pending_vary!(req, to_response(view(req; kw...)))
        update_page_cache!(req, resp, key_prefix, cache_name, something(cache(cache_name).conf.timeout, 300), timeout)
    end
    propagate_flags!(w, view)
end

"""
Per-site cache middleware: caches every cacheable GET response for `CACHE_MIDDLEWARE_SECONDS` (or its max-age), in
the `CACHE_MIDDLEWARE_ALIAS` cache with `CACHE_MIDDLEWARE_KEY_PREFIX`, keyed as `cache_page`'s. Add it near the start
of `MIDDLEWARE`, or use Django's pair: `UpdateCacheMiddleware` first and `FetchFromCacheMiddleware` last.
"""
function CacheMiddleware(get_response)
    function (req::Request)
        prefix, alias = string(settings.CACHE_MIDDLEWARE_KEY_PREFIX), string(settings.CACHE_MIDDLEWARE_ALIAS)
        hit = fetch_page_cache(req, prefix, alias)
        hit === nothing || return hit
        update_page_cache!(req, get_response(req), prefix, alias, settings.CACHE_MIDDLEWARE_SECONDS)
    end
end
"The first of Django's two cache middlewares: stores the responses `FetchFromCacheMiddleware` didn't find. Put it first in `MIDDLEWARE`."
UpdateCacheMiddleware(get_response) = (req::Request) -> update_page_cache!(req, get_response(req), string(settings.CACHE_MIDDLEWARE_KEY_PREFIX),
                                                                         string(settings.CACHE_MIDDLEWARE_ALIAS), settings.CACHE_MIDDLEWARE_SECONDS)
"The second of Django's two cache middlewares: answers from the page cache. Put it last in `MIDDLEWARE`."
function FetchFromCacheMiddleware(get_response)
    function (req::Request)
        hit = fetch_page_cache(req, string(settings.CACHE_MIDDLEWARE_KEY_PREFIX), string(settings.CACHE_MIDDLEWARE_ALIAS))
        hit === nothing ? get_response(req) : hit
    end
end

# --- {% cache seconds "name" vary... %} ... {% endcache %} --------------------------------------------------

struct CacheNode <: Node
    timeout::Any
    name::String
    vary::Vector{Any}
    nodes::Vector{Node}
    alias::Any                      # using="alias": a filter expression, or nothing
end
child_nodelists(n::CacheNode) = (n.nodes,)
function tag_cache(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) >= 3 || tsyntax(p, "{% cache %} needs a timeout and a name: {% cache 600 \"sidebar\" %}")
    nodes = first(parse_nodes(p, ["endcache"]))
    # (#486) a last using="alias" picks the cache, as Django's; it isn't a vary-on value
    alias = nothing
    if length(bits) > 3 && startswith(bits[end], "using=")
        alias = parse_filter_expr(bits[end][7:end])
        bits = bits[1:end-1]
    end
    CacheNode(parse_filter_expr(bits[2]), strip(bits[3], ['"', '\'']), Any[parse_filter_expr(b) for b in bits[4:end]], nodes, alias)
end
"""
    make_template_fragment_key(name, vary_on = []) -> String

The cache key of a `{% cache ... name vary_on... %}` fragment, to delete it when its data changes
(Django's): `cache_delete(make_template_fragment_key("sidebar", [user.id]))`.
"""
make_template_fragment_key(name, vary_on = []) =
    "template.cache:" * string(name) * ":" * bytes2hex(sha256(join([string(v) for v in vary_on], ":")))

function render!(io::IO, n::CacheNode, ctx::Context)
    t = eval_fe(n.timeout, ctx)
    # (an unknown variable is string_if_invalid, not None, as Django's: not a timeout)
    t === nothing && !(n.timeout.base isa Literal && isempty(n.timeout.filters)) && (t = "")
    # (None: no expiry; otherwise a whole number of seconds, as Django's)
    timeout = t === nothing ? nothing : t isa Integer ? t : t isa Real && isfinite(t) ? floor(Int, t) : t isa AbstractString ? tryparse(Int, t) : missing
    (timeout === missing || (t !== nothing && timeout === nothing)) &&
        throw(TemplateSyntaxError("\"cache\" tag got a non-integer timeout value: $(repr(t))"))
    # the cache: using=, else "template_fragments" if configured, else "default" (Django's)
    cname = if n.alias === nothing
        haskey(settings.CACHES, "template_fragments") ? "template_fragments" : "default"
    else
        u = eval_fe(n.alias, ctx)
        u isa SafeString && (u = u.s)
        (u isa AbstractString && haskey(settings.CACHES, u)) ||
            throw(TemplateSyntaxError("Invalid cache name specified for cache tag: $(repr(u))"))
        String(u)
    end
    k = make_template_fragment_key(n.name, [eval_fe(v, ctx) for v in n.vary])
    hit = cache_get(k; cache_name = cname)
    hit === nothing || return write(io, hit)
    s = render_nodes(n.nodes, ctx)
    cache_set(k, s; timeout = timeout, cache_name = cname)
    write(io, s)
end
register_tag!("cache", tag_cache)
