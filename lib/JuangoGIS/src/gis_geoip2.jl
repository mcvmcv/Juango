# GIS: GeoIP2, where an IP address is, from a MaxMind DB file (Django's django.contrib.gis.geoip2) --------------
#
#     g = GeoIP2()                                  # settings.GEOIP_PATH: a directory (or a .mmdb file)
#     country(g, "2.125.160.216")                   # Dict: continent_code, continent_name, country_code, ...
#     city(g, "sky.uk")["city"]                     # a host name is resolved first
#     lat_lon(g, ip); lon_lat(g, ip); geos(g, ip)   # a Point in SRID 4326
#
# Django reads the databases through the geoip2/maxminddb packages; Juango reads the MaxMind DB format
# (https://maxmind.github.io/MaxMind-DB/) in plain Julia: GeoIP2 and GeoLite2 City and Country, and DB-IP Lite's.
# The file is read into memory once (Django's MODE_MEMORY; the cache modes are accepted and all do that).

"An error opening or querying a GeoIP2 database (Django's `GeoIP2Exception`)."
struct GeoIP2Exception <: Exception
    msg::String
end
Base.showerror(io::IO, e::GeoIP2Exception) = print(io, "GeoIP2Exception: ", e.msg)
"An address the database doesn't hold (geoip2's `AddressNotFoundError`)."
struct AddressNotFoundError <: Exception
    msg::String
end
Base.showerror(io::IO, e::AddressNotFoundError) = print(io, "AddressNotFoundError: ", e.msg)

# --- the MaxMind DB format ------------------------------------------------------------------------------

const MMDB_METADATA_MARKER = UInt8[0xab, 0xcd, 0xef, codeunits("MaxMind.com")...]

"A MaxMind DB file in memory: its search tree, data section and metadata."
struct MMDB
    data::Vector{UInt8}
    node_count::Int
    record_size::Int
    ip_version::Int
    tree_size::Int
    metadata::Dict{String,Any}
    ipv4_start::Int
end

"Decode the value at `pos` (1-based) of `buf`, whose pointers count from `base`; the value and the position after it."
function mmdb_decode(buf::Vector{UInt8}, pos::Int, base::Int)
    # (#402) a damaged or crafted file is a GeoIP2Exception: offsets past the end, pointers to pointers (the spec forbids
    # them: a cycle), nesting deeper than MMDB_MAX_DEPTH, or more than MMDB_MAX_VALUES values (pointers can repeat a big map)
    try
        mmdb_decode_(buf, pos, base, 0, Ref(MMDB_MAX_VALUES), false)
    catch e
        e isa BoundsError && throw(GeoIP2Exception("Invalid MaxMind DB data: an offset past the end of the file"))
        rethrow()
    end
end
const MMDB_MAX_DEPTH = 64
const MMDB_MAX_VALUES = 1_000_000
function mmdb_decode_(buf::Vector{UInt8}, pos::Int, base::Int, depth::Int, budget::Ref{Int}, from_pointer::Bool)
    depth > MMDB_MAX_DEPTH && throw(GeoIP2Exception("Invalid MaxMind DB data: nested more than $MMDB_MAX_DEPTH deep"))
    (budget[] -= 1) < 0 && throw(GeoIP2Exception("Invalid MaxMind DB data: more than $MMDB_MAX_VALUES values in one record"))
    ctrl = buf[pos]; pos += 1
    t = Int(ctrl >> 5)
    if t == 1                                                       # a pointer
        ss, v = Int((ctrl >> 3) & 0x03), Int(ctrl & 0x07)
        p = if ss == 0
            (v << 8) | buf[pos]
        elseif ss == 1
            ((v << 16) | (Int(buf[pos]) << 8) | buf[pos+1]) + 2048
        elseif ss == 2
            ((v << 24) | (Int(buf[pos]) << 16) | (Int(buf[pos+1]) << 8) | buf[pos+2]) + 526336
        else
            (Int(buf[pos]) << 24) | (Int(buf[pos+1]) << 16) | (Int(buf[pos+2]) << 8) | buf[pos+3]
        end
        from_pointer && throw(GeoIP2Exception("Invalid MaxMind DB data: a pointer to a pointer"))
        val, _ = mmdb_decode_(buf, base + p, base, depth + 1, budget, true)
        return val, pos + ss + 1
    end
    if t == 0                                                       # an extended type
        t = 7 + Int(buf[pos]); pos += 1
    end
    size = Int(ctrl & 0x1f)
    if size == 29
        size = 29 + buf[pos]; pos += 1
    elseif size == 30
        size = 285 + ((Int(buf[pos]) << 8) | buf[pos+1]); pos += 2
    elseif size == 31
        size = 65821 + ((Int(buf[pos]) << 16) | (Int(buf[pos+1]) << 8) | buf[pos+2]); pos += 3
    end
    uint(n) = (x = UInt128(0); for i in 0:n-1; x = (x << 8) | buf[pos+i]; end; x)
    # (a map's or array's entries take a byte each at least: no more of them than the bytes left)
    t in (7, 11) && size > length(buf) - pos + 1 && throw(GeoIP2Exception("Invalid MaxMind DB data: a size of $size past the end of the file"))
    if t == 2                                                       # utf-8 string
        return String(buf[pos:pos+size-1]), pos + size
    elseif t == 3                                                   # double
        return reinterpret(Float64, reverse(buf[pos:pos+7]))[1], pos + 8
    elseif t == 4                                                   # bytes
        return buf[pos:pos+size-1], pos + size
    elseif t in (5, 6, 9, 10)                                       # unsigned 16, 32, 64, 128
        x = uint(size)
        return (t == 10 && x > typemax(UInt64) ? x : t == 9 && x > typemax(Int) ? UInt64(x) : Int(x)), pos + size
    elseif t == 7                                                   # map
        d = Dict{String,Any}()
        for _ in 1:size
            k, pos = mmdb_decode_(buf, pos, base, depth + 1, budget, false)
            v, pos = mmdb_decode_(buf, pos, base, depth + 1, budget, false)
            d[k] = v
        end
        return d, pos
    elseif t == 8                                                   # int32
        x = UInt32(uint(size))
        return Int(size == 4 ? reinterpret(Int32, x) : x), pos + size
    elseif t == 11                                                  # array
        a = Any[]
        for _ in 1:size
            v, pos = mmdb_decode_(buf, pos, base, depth + 1, budget, false)
            push!(a, v)
        end
        return a, pos
    elseif t == 14                                                  # boolean
        return size != 0, pos
    elseif t == 15                                                  # float
        return Float64(reinterpret(Float32, reverse(buf[pos:pos+3]))[1]), pos + 4
    end
    throw(GeoIP2Exception("Invalid MaxMind DB data: type $t"))
end

function mmdb_record(db::MMDB, node::Int, bit::Int)
    b, rs = db.data, db.record_size
    off = node * rs ÷ 4 + 1                                         # (each node is 2 records of rs bits)
    if rs == 24
        o = off + 3bit
        (Int(b[o]) << 16) | (Int(b[o+1]) << 8) | b[o+2]
    elseif rs == 28
        bit == 0 ? ((Int(b[off+3] & 0xf0) << 20) | (Int(b[off]) << 16) | (Int(b[off+1]) << 8) | b[off+2]) :
                   ((Int(b[off+3] & 0x0f) << 24) | (Int(b[off+4]) << 16) | (Int(b[off+5]) << 8) | b[off+6])
    elseif rs == 32
        o = off + 4bit
        (Int(b[o]) << 24) | (Int(b[o+1]) << 16) | (Int(b[o+2]) << 8) | b[o+3]
    else
        throw(GeoIP2Exception("Unsupported MaxMind DB record size $rs"))
    end
end

function MMDB(path::AbstractString)
    data = read(path)
    m = findlast(MMDB_METADATA_MARKER, data)
    m === nothing && throw(GeoIP2Exception("Error opening database file ($path). Is this a valid MaxMind DB file?"))
    mstart = last(m) + 1
    meta, _ = mmdb_decode(data, mstart, mstart)
    meta isa Dict || throw(GeoIP2Exception("Invalid MaxMind DB metadata in $path"))
    nodes, rs, ipv = Int(meta["node_count"]), Int(meta["record_size"]), Int(meta["ip_version"])
    db = MMDB(data, nodes, rs, ipv, rs * 2 * nodes ÷ 8, meta, 0)
    start = 0
    if ipv == 6                                                     # IPv4 addresses are ::a.b.c.d, 96 zero bits in
        for _ in 1:96
            start >= nodes && break
            start = mmdb_record(db, start, 0)
        end
    end
    MMDB(data, nodes, rs, ipv, db.tree_size, meta, start)
end

"The record for an address (Sockets.IPv4 or IPv6), or nothing when the database doesn't hold it."
function mmdb_lookup(db::MMDB, ip::Union{Sockets.IPv4,Sockets.IPv6})
    if ip isa Sockets.IPv6 && db.ip_version == 4
        throw(ArgumentError("Error looking up $ip. You attempted to look up an IPv6 address in an IPv4-only database."))
    end
    bits, n = ip isa Sockets.IPv4 ? (UInt128(ip.host), 32) : (UInt128(ip.host), 128)
    node = ip isa Sockets.IPv4 ? db.ipv4_start : 0
    for i in n-1:-1:0
        node >= db.node_count && break
        node = mmdb_record(db, node, Int((bits >> i) & 1))
    end
    node == db.node_count && return nothing
    node > db.node_count || throw(GeoIP2Exception("Invalid MaxMind DB search tree"))
    dstart = db.tree_size + 16 + 1                                  # (the data section, after 16 zero bytes)
    val, _ = mmdb_decode(db.data, dstart + (node - db.node_count) - 16, dstart)
    val
end

# --- GeoIP2 -----------------------------------------------------------------------------------------

const GEOIP_DATABASE_TYPES = ("DBIP-City-Lite", "DBIP-Country-Lite", "GeoIP2-City", "GeoIP2-Country", "GeoLite2-City", "GeoLite2-Country")
const GEOIP_CACHE_OPTIONS = (0, 1, 2, 4, 8)
"How `GeoIP2` resolves a host name to an address (Django's `socket.gethostbyname`; tests swap it)."
const GEOIP_RESOLVER = Ref{Any}(host -> string(Sockets.getaddrinfo(host, Sockets.IPv4)))

"""
    GeoIP2(path = settings.GEOIP_PATH; cache = 0, country = settings.GEOIP_COUNTRY, city = settings.GEOIP_CITY)

A GeoIP2 database (Django's `GeoIP2`): `path` is a .mmdb file, or a directory holding `city` (default
"GeoLite2-City.mmdb") or else `country` ("GeoLite2-Country.mmdb"). `g.is_city`, `g.is_country`; then `country(g, ip)`,
`country_code`, `country_name`, `city(g, ip)`, `lat_lon`, `lon_lat` and `geos(g, ip)`, for an address (a string, or
`Sockets.IPv4`/`IPv6`) or a host name. `cache` is Django's mode (0 auto, 1 mmap_ext, 2 mmap, 4 file, 8 memory); Juango
reads the file into memory whichever is given.
"""
struct GeoIP2
    path::String
    reader::MMDB
    is_city::Bool
    is_country::Bool
end

function GeoIP2(path = nothing; cache = 0, country = nothing, city = nothing)
    cache in GEOIP_CACHE_OPTIONS && cache isa Integer || throw(GeoIP2Exception("Invalid GeoIP caching option: $cache"))
    path === nothing || path isa AbstractString || throw(ArgumentError("a GeoIP path is a string, not $(typeof(path))"))
    path = path === nothing || isempty(path) ? get(settings, :GEOIP_PATH, nothing) : path
    city = city === nothing || isempty(city) ? get(settings, :GEOIP_CITY, "GeoLite2-City.mmdb") : city
    country = country === nothing || isempty(country) ? get(settings, :GEOIP_COUNTRY, "GeoLite2-Country.mmdb") : country
    (path === nothing || isempty(string(path))) && throw(GeoIP2Exception("GeoIP path must be provided via parameter or the GEOIP_PATH setting."))
    path = string(path)
    i = findfirst(isfile, (path, joinpath(path, city), joinpath(path, country)))
    i === nothing && throw(GeoIP2Exception("Path must be a valid database or directory containing databases."))
    file = (path, joinpath(path, city), joinpath(path, country))[i]
    r = MMDB(file)
    t = string(get(r.metadata, "database_type", ""))
    t in GEOIP_DATABASE_TYPES || throw(GeoIP2Exception("Unable to handle database edition: $t"))
    GeoIP2(file, r, occursin("City", t), occursin("Country", t))
end
Base.show(io::IO, g::GeoIP2) = print(io, "<GeoIP2 [v", g.reader.metadata["binary_format_major_version"], ".",
                                     g.reader.metadata["binary_format_minor_version"], "] _path='", g.path, "'>")
"The database's metadata (database_type, languages, build_epoch, ...)."
geoip_metadata(g::GeoIP2) = g.reader.metadata

function geoip_query(g::GeoIP2, query; require_city::Bool = false)
    query isa Union{AbstractString,Sockets.IPv4,Sockets.IPv6} ||
        throw(ArgumentError("GeoIP query must be a string or instance of IPv4Address or IPv6Address, not type $(typeof(query))"))
    require_city && !g.is_city && throw(GeoIP2Exception("Invalid GeoIP city data file: $(g.path)"))
    ip = query isa AbstractString ? (try parse(Sockets.IPAddr, String(query)) catch; nothing end) : query
    ip === nothing && (ip = parse(Sockets.IPAddr, string(GEOIP_RESOLVER[](String(query)))))
    rec = mmdb_lookup(g.reader, ip)
    rec === nothing && throw(AddressNotFoundError("The address $query is not in the database."))
    rec
end
geoip_get(d, ks...) = (for k in ks; d isa AbstractDict || return nothing; d = get(d, k, nothing); end; d)
geoip_name(d, k) = geoip_get(d, k, "names", "en")

"Where an address is: continent and country (Django's `GeoIP2.country`), from a City or Country database."
function country(g::GeoIP2, query)
    r = geoip_query(g, query)
    Dict{String,Any}("continent_code" => geoip_get(r, "continent", "code"), "continent_name" => geoip_name(r, "continent"),
                     "country_code" => geoip_get(r, "country", "iso_code"), "country_name" => geoip_name(r, "country"),
                     "is_in_european_union" => something(geoip_get(r, "country", "is_in_european_union"), false))
end
country_code(g::GeoIP2, query) = country(g, query)["country_code"]
country_name(g::GeoIP2, query) = country(g, query)["country_name"]
"Where an address is, to the city (Django's `GeoIP2.city`; a City database): its location, postal code, region, time zone."
function city(g::GeoIP2, query)
    r = geoip_query(g, query; require_city = true)
    subs = geoip_get(r, "subdivisions")
    region = subs isa AbstractVector && !isempty(subs) ? subs[1] : nothing
    metro = geoip_get(r, "location", "metro_code")
    Dict{String,Any}("accuracy_radius" => geoip_get(r, "location", "accuracy_radius"), "city" => geoip_name(r, "city"),
                     "continent_code" => geoip_get(r, "continent", "code"), "continent_name" => geoip_name(r, "continent"),
                     "country_code" => geoip_get(r, "country", "iso_code"), "country_name" => geoip_name(r, "country"),
                     "is_in_european_union" => something(geoip_get(r, "country", "is_in_european_union"), false),
                     "latitude" => geoip_get(r, "location", "latitude"), "longitude" => geoip_get(r, "location", "longitude"),
                     "metro_code" => metro, "postal_code" => geoip_get(r, "postal", "code"),
                     "region_code" => geoip_get(region, "iso_code"), "region_name" => geoip_get(region, "names", "en"),
                     "time_zone" => geoip_get(r, "location", "time_zone"), "dma_code" => metro, "region" => geoip_get(region, "iso_code"))
end
lon_lat(g::GeoIP2, query) = (d = city(g, query); (d["longitude"], d["latitude"]))
lat_lon(g::GeoIP2, query) = (d = city(g, query); (d["latitude"], d["longitude"]))
"The address's location as a Point in SRID 4326 (Django's `GeoIP2.geos`)."
geos(g::GeoIP2, query) = (ll = lon_lat(g, query); Point(ll[1], ll[2]; srid = 4326))
