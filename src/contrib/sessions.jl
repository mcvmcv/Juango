# Sessions --------------------------------------------------------------------------------------
#
# SESSION_ENGINE picks where session data lives (or a project's own engine: see SessionEngine below):
#   :db (default)      a row per session (sessions.SessionRecord)
#   :cache             the cache only (SESSION_CACHE_ALIAS, default "default"; fast, but sessions vanish with the cache)
#   :cached_db         the cache in front of the database
#   :file              a file per session in SESSION_FILE_PATH
#   :signed_cookies    the data itself, signed, in the cookie (no server storage; keep it small,
#                      and note a session can't be revoked before it expires)

"""
    AbstractBaseSession

The fields of a session row (Django's AbstractBaseSession): `session_key`, `session_data` and `expire_date`. A
project's own session model extends it; see `SessionEngine`.
"""
@abstract_model struct AbstractBaseSession
    session_key = CharField(max_length = 40, unique = true)
    session_data = TextField(blank = true)
    expire_date = DateTimeField(db_index = true)
end

@model struct SessionRecord <: AbstractBaseSession
    Meta(table = "juango_session", verbose_name = "session", app_label = "sessions")
end

"""
Per-visitor key/value storage, available as `req.session`. Values must be
JSON-serialisable. Behaves like a `Dict{String,Any}`.

`SessionMiddleware` gives each request a session that isn't loaded yet: the store is only
read when the view first uses its data or key (like Django's SessionStore), so requests
that never touch the session cost no query.
"""
mutable struct Session <: AbstractDict{String,Any}
    key::Union{Nothing,String}
    data::Dict{String,Any}
    modified::Bool
    flushed::Bool
    loaded::Bool
    pending::Union{Nothing,String}      # the cookie value to load from, until loaded
    stored::Bool                        # its key was loaded from the store (saving updates that row, never makes it again)
end
Session(key, data, modified, flushed) = Session(key, data, modified, flushed, true, nothing, key !== nothing)
Session() = Session(nothing, Dict{String,Any}(), false, false)

"A session for the cookie value `key`, loaded from the store on first use."
lazy_session(key) = key === nothing ? Session() : Session(nothing, Dict{String,Any}(), false, false, false, String(key), false)
"Whether the session has been read from its store (or never needed to be)."
session_loaded(s::Session) = getfield(s, :loaded)

function ensure_loaded!(s::Session)
    getfield(s, :loaded) && return s
    setfield!(s, :loaded, true)
    r = load_session(getfield(s, :pending))
    setfield!(s, :key, getfield(r, :key))
    setfield!(s, :data, getfield(r, :data))
    setfield!(s, :stored, getfield(r, :stored))
    setfield!(s, :pending, nothing)
    s
end
function Base.getproperty(s::Session, f::Symbol)
    (f === :data || f === :key) && ensure_loaded!(s)
    getfield(s, f)
end
function Base.setproperty!(s::Session, f::Symbol, v)
    (f === :data || f === :key) && ensure_loaded!(s)
    setfield!(s, f, convert(fieldtype(Session, f), v))
end

Base.getindex(s::Session, k::AbstractString) = s.data[k]
Base.get(s::Session, k::AbstractString, default) = get(s.data, k, default)
Base.get(f::Base.Callable, s::Session, k::AbstractString) = haskey(s, k) ? s.data[k] : f()
Base.get!(s::Session, k::AbstractString, default) = haskey(s, k) ? s.data[k] : (s[k] = default; default)
Base.get!(f::Base.Callable, s::Session, k::AbstractString) = haskey(s, k) ? s.data[k] : (v = f(); s[k] = v; v)
Base.haskey(s::Session, k::AbstractString) = haskey(s.data, k)
Base.setindex!(s::Session, v, k::AbstractString) = (s.data[k] = v; s.modified = true; s)
Base.delete!(s::Session, k::AbstractString) = (haskey(s.data, k) && (delete!(s.data, k); s.modified = true); s)
Base.pop!(s::Session, k::AbstractString, default) = haskey(s.data, k) ? (s.modified = true; pop!(s.data, k)) : default
Base.length(s::Session) = length(s.data)
Base.iterate(s::Session, st...) = iterate(s.data, st...)
Base.keys(s::Session) = keys(s.data)
Base.empty!(s::Session) = (empty!(s.data); s.modified = true; s)

# --- per-session expiry (Django's set_expiry), kept in the data as "_session_expiry" -----------------

"""
    set_expiry!(session, value)

When the session expires, as Django's `set_expiry`: a number of seconds (or a `Dates.Period`) of
inactivity, a date and time, `0` for when the browser closes, `nothing` for the default
(`SESSION_COOKIE_AGE`, or the browser closing with `SESSION_EXPIRE_AT_BROWSER_CLOSE`).
"""
function set_expiry!(s::Session, value)
    if value === nothing
        delete!(s, "_session_expiry")
    elseif value isa Dates.Period
        s["_session_expiry"] = round(Int, Dates.value(convert(Dates.Millisecond, value)) / 1000)
    elseif value isa Integer
        s["_session_expiry"] = Int(value)
    else                                           # a DateTime or ZonedDateTime: kept as ISO text
        s["_session_expiry"] = string(value isa Dates.DateTime && settings.USE_TZ ? make_aware(value) : value)
    end
    s
end
parse_expiry(v::Integer) = v
parse_expiry(v::AbstractString) = parse_expiry(String(v))
parse_expiry(v::String) = (z = tryparse(TimeZones.ZonedDateTime, v); z === nothing ? something(tryparse(DateTime, v), nothing) : z)
parse_expiry(v) = nothing

"""
Seconds until the session expires (Django's get_expiry_age). A session that ends when the browser closes
(`set_expiry!(s, 0)`) is kept in the store for `SESSION_COOKIE_AGE`, as Django's.
"""
function get_expiry_age(s::Session; modification = timezone_now())
    e = parse_expiry(get(s, "_session_expiry", nothing))
    (e === nothing || e == 0) && return session_cookie_age(session_engine())
    e isa Integer && return e
    m = e isa TimeZones.ZonedDateTime && !(modification isa TimeZones.ZonedDateTime) ? make_aware(modification) :
        !(e isa TimeZones.ZonedDateTime) && modification isa TimeZones.ZonedDateTime ? DateTime(modification) : modification
    round(Int, Dates.value(convert(Dates.Millisecond, e - m)) / 1000)
end
"When the session expires (Django's get_expiry_date)."
function get_expiry_date(s::Session; modification = timezone_now())
    e = parse_expiry(get(s, "_session_expiry", nothing))
    e === nothing || e isa Integer || return e
    modification + Second(e === nothing || e == 0 ? session_cookie_age(session_engine()) : e)
end
"Whether the session's cookie lasts only until the browser closes (Django's get_expire_at_browser_close)."
function get_expire_at_browser_close(s::Session)
    e = get(s, "_session_expiry", nothing)
    e === nothing ? get(settings, :SESSION_EXPIRE_AT_BROWSER_CLOSE, false) : e == 0
end

"Whether the session has no key and no data (Django's is_empty)."
is_empty(s::Session) = s.key === nothing && isempty(s.data)

"Django's test cookie: set it, then see on a later request whether the browser kept cookies."
set_test_cookie!(s::Session) = (s["testcookie"] = "worked"; s)
test_cookie_worked(s::Session) = get(s, "testcookie", nothing) == "worked"
delete_test_cookie!(s::Session) = delete!(s, "testcookie")

# --- serializers (SESSION_SERIALIZER) ----------------------------------------------------------------

"""
    SessionSerializer

How the `:db`, `:cached_db`, `:file` and `:signed_cookies` engines turn a session's data into text and back
(Django's SESSION_SERIALIZER). The default, `SESSION_SERIALIZER = :json`, is `JSONSessionSerializer()`. A
project's own is a subtype with two methods, and goes in the setting as an instance (or the type):

    struct TaggedJSON <: Juango.SessionSerializer end
    Juango.session_dumps(::TaggedJSON, data::AbstractDict) = ...      # -> a String
    Juango.session_loads(::TaggedJSON, text::AbstractString) = ...    # -> a Dict{String,Any}
    configure!(SESSION_SERIALIZER = TaggedJSON())

Text that `session_loads` can't read is an empty session, as Django's.
"""
abstract type SessionSerializer end
"The default session serializer: the data as JSON (Django's JSONSerializer)."
struct JSONSessionSerializer <: SessionSerializer end
session_dumps(::JSONSessionSerializer, data) = JSON.json(data)
session_loads(::JSONSessionSerializer, text::AbstractString) = (d = JSON.parse(text); d isa AbstractDict ? plainjson(d) : Dict{String,Any}())

"The serializer `SESSION_SERIALIZER` names."
function session_serializer()
    s = get(settings, :SESSION_SERIALIZER, :json)
    (s === nothing || s === :json || s == "json") && return JSONSessionSerializer()
    s isa SessionSerializer && return s
    s isa Type && s <: SessionSerializer && return s()
    throw(ImproperlyConfigured("SESSION_SERIALIZER must be :json or a Juango.SessionSerializer, not $(repr(s))"))
end
"Decode stored session text with SESSION_SERIALIZER: `nothing` when it can't be read."
session_decode(text::AbstractString) = try
    d = session_loads(session_serializer(), text)
    d isa AbstractDict ? plainjson(d) : nothing
catch
    nothing
end

# --- engines (SESSION_ENGINE) --------------------------------------------------------------------------

"""
    SessionEngine

Where sessions are stored (Django's SessionStore classes). `SESSION_ENGINE` is one of the built-in names
(`:db`, `:cache`, `:cached_db`, `:file`, `:signed_cookies`) or a project's own engine, an instance of a
subtype (or the type), which implements:

    Juango.session_load(e, key)                 # the data (a Dict{String,Any}), or nothing: no such session, or expired
    Juango.session_save!(e, s, must_create)     # store s.data under s.key until get_expiry_date(s); when !must_create and
                                                # the stored copy is gone, throw Juango.SessionInterrupted()
    Juango.session_delete!(e, key)
    Juango.session_exists(e, key)               # optional: session_load(e, key) !== nothing
    Juango.session_clear_expired!(e)            # optional, for `clearsessions`: how many were removed
    Juango.session_cookie_age(e)                # optional: the default expiry, SESSION_COOKIE_AGE

A database engine with its own model (Django's "extending database-backed session engines") is a subtype of
`DatabaseSessionEngine` with a model that extends `AbstractBaseSession`:

    @model struct CustomSession <: Juango.AbstractBaseSession
        account_id = IntegerField(null = true, db_index = true)
    end
    struct AccountSessions <: Juango.DatabaseSessionEngine end
    Juango.session_model(::AccountSessions) = CustomSession
    Juango.session_model_fields(::AccountSessions, data) =         # the other columns, from the data
        (account_id = (id = get(data, "_auth_user_id", nothing); id isa Integer ? id : tryparse(Int, string(id))),)
    configure!(SESSION_ENGINE = AccountSessions())

`Juango.session_uses_cache(::AccountSessions) = true` puts the cache in front of it, as `:cached_db`.
"""
abstract type SessionEngine end
"A session engine that keeps sessions in a model (`session_model`): `:db`, `:cached_db` and a project's own."
abstract type DatabaseSessionEngine <: SessionEngine end
"`SESSION_ENGINE = :db`: a row per session."
struct DbSessionEngine <: DatabaseSessionEngine end
"`SESSION_ENGINE = :cached_db`: the cache in front of the database."
struct CachedDbSessionEngine <: DatabaseSessionEngine end
"`SESSION_ENGINE = :cache`: the cache only (SESSION_CACHE_ALIAS)."
struct CacheSessionEngine <: SessionEngine end
"`SESSION_ENGINE = :file`: a file per session, in SESSION_FILE_PATH."
struct FileSessionEngine <: SessionEngine end
"`SESSION_ENGINE = :signed_cookies`: the data itself, signed, in the cookie."
struct SignedCookieSessionEngine <: SessionEngine end

const SESSION_ENGINE_NAMES = Dict{Symbol,Any}(:db => DbSessionEngine(), :cache => CacheSessionEngine(),
    :cached_db => CachedDbSessionEngine(), :file => FileSessionEngine(), :signed_cookies => SignedCookieSessionEngine())

"""
    session_engine() -> SessionEngine

The engine `SESSION_ENGINE` names.
"""
function session_engine(e = settings.SESSION_ENGINE)
    e isa SessionEngine && return e
    e isa Type && e <: SessionEngine && return e()
    (e isa Symbol || e isa AbstractString) && haskey(SESSION_ENGINE_NAMES, Symbol(e)) && return SESSION_ENGINE_NAMES[Symbol(e)]
    throw(ImproperlyConfigured("SESSION_ENGINE must be :db, :cache, :cached_db, :file, :signed_cookies or a Juango.SessionEngine, not $(repr(e))"))
end

session_exists(e::SessionEngine, key) = session_load(e, key) !== nothing
"How many expired sessions `clearsessions` removed; `nothing` (the default): the engine can't clear them."
session_clear_expired!(::SessionEngine) = nothing
"The default expiry of the engine's sessions, in seconds (Django's get_session_cookie_age)."
session_cookie_age(::SessionEngine) = settings.SESSION_COOKIE_AGE
"Whether `key` can be a session key at all; a shorter one is a new, empty session (as Django's)."
session_valid_key(::SessionEngine, key) = length(key) >= 8
"Whether the engine puts the cache (SESSION_CACHE_ALIAS) in front of its store."
session_uses_cache(::SessionEngine) = false
session_uses_cache(::CachedDbSessionEngine) = true

session_cache_key(k) = "juango.session:" * k
session_cache_name() = string(something(get(settings, :SESSION_CACHE_ALIAS, nothing), "default"))
# (the cache in front of a database: its failures are logged, not fatal, as Django's cached_db)
function session_cache_try(f, what)
    try
        f()
    catch e
        log!("juango.contrib.sessions", :error, "Error $what cache ($(session_cache_name()))"; exception = (e, catch_backtrace()))
        nothing
    end
end

# the database engines
"The model a database session engine stores sessions in (Django's get_model_class): `SessionRecord`."
session_model(::DatabaseSessionEngine) = SessionRecord
"""
The values of a custom session model's other fields, from the session's data (Django's create_model_instance):
a NamedTuple, empty by default. Called on every save.
"""
session_model_fields(::DatabaseSessionEngine, data) = NamedTuple()

function session_load(e::DatabaseSessionEngine, key)
    usecache = session_uses_cache(e)
    if usecache
        d = session_cache_try("reading from") do
            cache_get(session_cache_key(key); cache_name = session_cache_name())
        end
        d isa AbstractDict && return plainjson(d)
    end
    rec = first(filter(objects(session_model(e)); session_key = key, expire_date__gt = timezone_now()))
    rec === nothing && return nothing
    data = something(session_decode(rec.session_data), Dict{String,Any}())
    usecache && session_cache_try("saving to") do
        cache_set(session_cache_key(key), data; timeout = session_cookie_age(e), cache_name = session_cache_name())
    end
    data
end
function session_exists(e::DatabaseSessionEngine, key)
    session_uses_cache(e) && session_cache_try(() -> cache_has(session_cache_key(key); cache_name = session_cache_name()), "reading from") === true &&
        return true
    exists(filter(objects(session_model(e)); session_key = key))
end
function session_save!(e::DatabaseSessionEngine, s::Session, must_create::Bool)
    M = session_model(e)
    text = session_dumps(session_serializer(), s.data)
    extra = session_model_fields(e, s.data)
    if must_create
        create(M; session_key = s.key, session_data = text, expire_date = get_expiry_date(s), extra...)
    else
        n = update!(filter(objects(M); session_key = s.key); session_data = text, expire_date = get_expiry_date(s), extra...)
        # (MySQL counts the rows changed, not matched: 0 for an unchanged row, so whether it's there is asked)
        if n == 0 && !exists(filter(objects(M); session_key = s.key))
            session_uses_cache(e) && session_cache_try(() -> cache_delete(session_cache_key(s.key); cache_name = session_cache_name()), "deleting from")
            throw(SessionInterrupted())
        end
    end
    session_uses_cache(e) && session_cache_try("saving to") do
        cache_set(session_cache_key(s.key), s.data; timeout = get_expiry_age(s), cache_name = session_cache_name())
    end
    nothing
end
function session_delete!(e::DatabaseSessionEngine, key)
    session_uses_cache(e) && session_cache_try(() -> cache_delete(session_cache_key(key); cache_name = session_cache_name()), "deleting from")
    delete!(filter(objects(session_model(e)); session_key = key))
    nothing
end
session_clear_expired!(e::DatabaseSessionEngine) = delete!(filter(objects(session_model(e)); expire_date__lt = timezone_now()))

"A stored session row's data (Django's AbstractBaseSession.get_decoded), read with SESSION_SERIALIZER."
get_decoded(rec::AbstractBaseSession) = something(session_decode(rec.session_data), Dict{String,Any}())
Base.show(io::IO, rec::AbstractBaseSession) = print(io, rec.session_key)       # (Django's __str__: the key)

# the cache engine
function session_load(::CacheSessionEngine, key)
    d = cache_get(session_cache_key(key); cache_name = session_cache_name())
    d isa AbstractDict ? plainjson(d) : nothing
end
session_exists(::CacheSessionEngine, key) = cache_has(session_cache_key(key); cache_name = session_cache_name())
function session_save!(e::CacheSessionEngine, s::Session, must_create::Bool)
    must_create || session_exists(e, s.key) || throw(SessionInterrupted())
    cache_set(session_cache_key(s.key), s.data; timeout = get_expiry_age(s), cache_name = session_cache_name())
    nothing
end
session_delete!(::CacheSessionEngine, key) = (cache_delete(session_cache_key(key); cache_name = session_cache_name()); nothing)
session_clear_expired!(::CacheSessionEngine) = 0          # (the cache expires them itself)

# the file engine
const SESSION_SALT = "juango.sessions.signed_cookies"
"The directory of `:file` sessions (`SESSION_FILE_PATH`, default a `juango-sessions` folder in the temp directory)."
session_dir() = something(settings.SESSION_FILE_PATH, joinpath(tempdir(), "juango-sessions"))
"The file of a `:file` session; `nothing` for a key that isn't one Juango makes (no path tricks)."
session_file(key) = occursin(r"^[A-Za-z0-9]{20,64}$", key) ? joinpath(session_dir(), "juangosess" * key) : nothing

function session_load(::FileSessionEngine, key)
    f = session_file(key)
    (f === nothing || !isfile(f)) && return nothing
    d = try JSON.parse(read(f, String)) catch; nothing end
    (d isa AbstractDict && get(d, "expire", 0) > time()) || return nothing
    data = get(d, "data", nothing)
    # (the data: JSON in the file, or SESSION_SERIALIZER's text)
    data isa AbstractString ? something(session_decode(data), Dict{String,Any}()) :
        data isa AbstractDict ? plainjson(data) : Dict{String,Any}()
end
session_exists(::FileSessionEngine, key) = (f = session_file(key); f !== nothing && isfile(f))
function session_save!(e::FileSessionEngine, s::Session, must_create::Bool)
    must_create || session_exists(e, s.key) || throw(SessionInterrupted())
    dir = session_dir()
    mkpath(dir)
    f = session_file(s.key)
    ser = session_serializer()
    data = ser isa JSONSessionSerializer ? s.data : session_dumps(ser, s.data)
    tmp = f * ".tmp" * random_string(6)
    write(tmp, JSON.json(Dict("expire" => time() + get_expiry_age(s), "data" => data)))
    mv(tmp, f; force = true)                     # atomic: readers never see half a file
    nothing
end
function session_delete!(::FileSessionEngine, key)
    f = session_file(key)
    f === nothing || rm(f; force = true)
    nothing
end
function session_clear_expired!(::FileSessionEngine)
    dir = session_dir()
    isdir(dir) || return 0
    n = 0
    for name in readdir(dir)
        startswith(name, "juangosess") || continue
        f = joinpath(dir, name)
        d = try JSON.parse(read(f, String)) catch; nothing end
        if !(d isa AbstractDict) || get(d, "expire", 0) <= time()
            rm(f; force = true)
            n += 1
        end
    end
    n
end

# the signed-cookie engine: the cookie value is the data
session_valid_key(::SignedCookieSessionEngine, key) = true
function session_load(e::SignedCookieSessionEngine, key)
    data = try signing_loads(key; salt = SESSION_SALT, max_age = session_cookie_age(e)) catch; nothing end
    data isa AbstractString && !(session_serializer() isa JSONSessionSerializer) && (data = session_decode(data))
    data isa AbstractDict ? plainjson(data) : nothing
end
function session_save!(::SignedCookieSessionEngine, s::Session, must_create::Bool)
    ser = session_serializer()
    s.key = signing_dumps(ser isa JSONSessionSerializer ? s.data : session_dumps(ser, s.data); salt = SESSION_SALT)
    nothing
end
session_delete!(::SignedCookieSessionEngine, key) = nothing
session_clear_expired!(::SignedCookieSessionEngine) = 0

"""
Load a session from the store `SESSION_ENGINE` picks (see `SessionEngine`).
"""
function load_session(key::Union{Nothing,AbstractString})
    key === nothing && return Session()
    e = session_engine()
    session_valid_key(e, key) || return Session()
    d = session_load(e, String(key))
    d === nothing ? Session() : Session(String(key), d, false, false)
end

"""
Thrown when saving a session whose stored copy is gone: a concurrent request (a logout) deleted it before this one
finished. The middleware answers 400 and sets no cookie, as Django's SessionInterrupted (saving would undo the logout).
"""
struct SessionInterrupted <: Exception end
Base.showerror(io::IO, ::SessionInterrupted) = print(io, "SessionInterrupted: ", SESSION_INTERRUPTED_MESSAGE)
const SESSION_INTERRUPTED_MESSAGE = "The request's session was deleted before the request completed. The user may have logged out in a concurrent request, for example."

function save_session!(s::Session)
    e = session_engine()
    s.key === nothing && (s.key = random_string(32))
    # (a session loaded from the store updates its copy: never makes it again)
    session_save!(e, s, !getfield(s, :stored))
    setfield!(s, :stored, true)
    s.modified = false
    s
end

"Give the session a new key, keeping its data (prevents session fixation)."
function cycle_key!(s::Session)
    old = s.key
    old === nothing || drop_session(old)
    s.key = random_string(32)
    setfield!(s, :stored, false)
    s.modified = true
    s
end

"Delete the session data and key."
function flush!(s::Session)
    s.key === nothing || drop_session(s.key)
    empty!(s.data)
    s.key = nothing
    setfield!(s, :stored, false)
    s.modified = false
    s.flushed = true
    s
end

drop_session(key) = session_delete!(session_engine(), key)

"""
Remove expired sessions (the `clearsessions` command) and return how many: rows for `:db` and `:cached_db`
(and a project's database engines), files for `:file`. Cache and signed-cookie sessions expire by themselves (0).
An engine without `session_clear_expired!` is a `CommandError`, as Django's.
"""
function clear_expired_sessions!()
    e = session_engine()
    n = session_clear_expired!(e)
    n === nothing && throw(CommandError("Session engine '$(nameof(typeof(e)))' doesn't support clearing expired sessions."))
    n
end
