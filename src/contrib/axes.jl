# --- locking out repeated failed logins (django-axes) ---------------------------------------------------------
#
#     INSTALLED_APPS = [..., "juango.axes"]                                        # then migrate
#     AUTHENTICATION_BACKENDS = [AxesBackend(), ModelBackend()]                    # AxesBackend first
#     MIDDLEWARE = [..., AxesMiddleware]                                           # last
#
# Every failed login (`user_login_failed`) counts against what AXES_LOCKOUT_PARAMETERS name: the client's IP
# address by default, or the username, the user agent, or a combination (`[["username", "ip_address"]]`).
# At AXES_FAILURE_LIMIT failures (3) AxesBackend refuses further logins, even with the right password, and
# AxesMiddleware answers 429 (or AXES_LOCKOUT_TEMPLATE / AXES_LOCKOUT_URL / AXES_LOCKOUT_CALLABLE's response)
# until AXES_COOLOFF_TIME has passed (hours, a Dates.Period or a function of the request; `nothing`: until an
# admin resets it; AXES_LOCKOUT_TIERS for progressive lockouts). Attempts are AccessAttempt rows (or cache counters,
# AXES_HANDLER = "cache"), logins and logouts AccessLog rows and each failure an AccessFailureLog row, all in the
# admin. `axes_reset`, `axes_reset_ip`, `axes_reset_username`, `axes_reset_ip_username`, `axes_reset_logs`,
# `axes_reset_failure_logs` and `axes_list_attempts` are commands; `axes_reset(; ip, username)` and
# `axes_reset_request(req)` the functions.

const AXES_SETTINGS = [:AXES_ENABLED => true, :AXES_FAILURE_LIMIT => 3, :AXES_COOLOFF_TIME => nothing, :AXES_LOCKOUT_TIERS => nothing,
                       :AXES_LOCK_OUT_AT_FAILURE => true, :AXES_USE_ATTEMPT_EXPIRATION => false,
                       :AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT => true,
                       :AXES_LOCKOUT_PARAMETERS => Any["ip_address"], :AXES_RESET_ON_SUCCESS => false,
                       :AXES_LOCKOUT_TEMPLATE => nothing, :AXES_LOCKOUT_URL => nothing, :AXES_LOCKOUT_CALLABLE => nothing,
                       :AXES_HTTP_RESPONSE_CODE => 429, :AXES_ENABLE_RETRY_AFTER_HEADER => false, :AXES_ALLOWED_CORS_ORIGINS => "*",
                       :AXES_COOLOFF_MESSAGE => nothing, :AXES_PERMALOCK_MESSAGE => nothing,
                       :AXES_ONLY_ADMIN_SITE => false, :AXES_NEVER_LOCKOUT_GET => false, :AXES_ONLY_WHITELIST => false,
                       :AXES_NEVER_LOCKOUT_WHITELIST => false, :AXES_IP_WHITELIST => String[], :AXES_IP_BLACKLIST => String[],
                       :AXES_WHITELIST_CALLABLE => nothing, :AXES_CLIENT_IP_CALLABLE => nothing,
                       :AXES_USERNAME_FORM_FIELD => "username", :AXES_USERNAME_CALLABLE => nothing, :AXES_PASSWORD_FORM_FIELD => "password",
                       :AXES_ENABLE_ACCESS_FAILURE_LOG => false, :AXES_ACCESS_FAILURE_LOG_PER_USER_LIMIT => 1000,
                       :AXES_DISABLE_ACCESS_LOG => false, :AXES_ENABLE_ADMIN => true,
                       :AXES_HANDLER => "database", :AXES_CACHE => "default",
                       :AXES_SENSITIVE_PARAMETERS => ["username", "ip_address"]]

@model struct AccessAttempt
    user_agent = CharField(max_length = 255, db_index = true)
    ip_address = GenericIPAddressField(null = true, db_index = true, verbose_name = "IP Address")
    username = CharField(max_length = 255, null = true, db_index = true)
    http_accept = CharField(max_length = 1025, verbose_name = "HTTP Accept")
    path_info = CharField(max_length = 255, verbose_name = "Path")
    attempt_time = DateTimeField(auto_now_add = true)
    get_data = TextField(blank = true, verbose_name = "GET Data")
    post_data = TextField(blank = true, verbose_name = "POST Data")
    failures_since_start = PositiveIntegerField(verbose_name = "Failed Logins")
    Meta(table = "juango_axes_accessattempt", app_label = "axes", ordering = ["-attempt_time"],
         unique_together = [(:username, :ip_address, :user_agent)], verbose_name = "access attempt", verbose_name_plural = "access attempts")
end
@model struct AccessLog
    user_agent = CharField(max_length = 255, db_index = true)
    ip_address = GenericIPAddressField(null = true, db_index = true, verbose_name = "IP Address")
    username = CharField(max_length = 255, null = true, db_index = true)
    http_accept = CharField(max_length = 1025, verbose_name = "HTTP Accept")
    path_info = CharField(max_length = 255, verbose_name = "Path")
    attempt_time = DateTimeField(auto_now_add = true)
    logout_time = DateTimeField(null = true, blank = true)
    Meta(table = "juango_axes_accesslog", app_label = "axes", ordering = ["-attempt_time"],
         verbose_name = "access log", verbose_name_plural = "access logs")
end
@model struct AccessFailureLog
    user_agent = CharField(max_length = 255, db_index = true)
    ip_address = GenericIPAddressField(null = true, db_index = true, verbose_name = "IP Address")
    username = CharField(max_length = 255, null = true, db_index = true)
    http_accept = CharField(max_length = 1025, verbose_name = "HTTP Accept")
    path_info = CharField(max_length = 255, verbose_name = "Path")
    attempt_time = DateTimeField(auto_now_add = true)
    locked_out = BooleanField(default = false, verbose_name = "Access lock out")
    Meta(table = "juango_axes_accessfailurelog", app_label = "axes", ordering = ["-attempt_time"],
         verbose_name = "access failure", verbose_name_plural = "access failures")
end
Base.show(io::IO, a::AccessAttempt) = print(io, "Attempted Access: ", a.attempt_time)
Base.show(io::IO, a::AccessLog) = print(io, "Access Log for ", something(a.username, ""), " @ ", a.attempt_time)
@model struct AccessAttemptExpiration
    access_attempt = OneToOneField(AccessAttempt; primary_key = true, on_delete = :CASCADE, related_name = :expiration, verbose_name = "Access Attempt")
    expires_at = DateTimeField(verbose_name = "Expires At", help_text = "The time when access attempt expires and is no longer valid.")
    Meta(table = "juango_axes_accessattemptexpiration", app_label = "axes",
         verbose_name = "access attempt expiration", verbose_name_plural = "access attempt expirations")
end
Base.show(io::IO, a::AccessFailureLog) = print(io, "Failed access: user ", something(a.username, ""), " on ", a.attempt_time, " from ", something(a.ip_address, ""))

"""
    LockoutTier(failures, cooloff)
    LockoutTier(; failures, cooloff)

One step of AXES_LOCKOUT_TIERS (progressive lockouts): from `failures` failures on, a lockout lasts `cooloff`
(a Dates.Period, or a number of hours). `[LockoutTier(3, Minute(15)), LockoutTier(6, Hour(2)), LockoutTier(10, Day(1))]`:
3 failures lock a client out for 15 minutes, 6 for 2 hours, 10 or more for a day. The lowest tier is the failure limit.
"""
struct LockoutTier
    failures::Int
    cooloff::Dates.Period
end
LockoutTier(failures::Integer, cooloff::Real) = LockoutTier(failures, Millisecond(round(Int, cooloff * 3_600_000)))
LockoutTier(; failures, cooloff) = LockoutTier(failures, cooloff)

"`user_locked_out` (sender `:axes`, with `request`, `username` and `ip_address`): sent when a client is locked out."
const user_locked_out = Signal("user_locked_out")

"`AxesBackend()`: first in AUTHENTICATION_BACKENDS, it refuses every login from a locked-out client."
struct AxesBackend end

"`AxesMiddleware`: answers a request whose login was refused by AxesBackend with the lockout response."
AxesMiddleware(get_response) = function (req::Request)
    r = get_response(req)
    axes_active() && get(req.meta, :axes_locked_out, false) === true ? axes_lockout_response(req, get(req.meta, :axes_credentials, Dict{String,Any}()), r) : r
end

axes_active() = is_installed("axes") && get(settings, :AXES_ENABLED, true) === true
axes_setting(k) = get(settings, k, Dict(AXES_SETTINGS)[k])

# (what the request and the credentials say about the client)
function axes_ip(req)
    req === nothing && return nothing
    f = axes_setting(:AXES_CLIENT_IP_CALLABLE)
    f === nothing || return (ip = f(req); ip === nothing ? nothing : string(ip))
    client_ip(req)                                                   # (behind a proxy: NUM_PROXIES)
end
axes_user_agent(req) = req === nothing ? "<unknown>" : first(something(header(req, "user-agent", nothing), "<unknown>"), 255)
function axes_username(req, creds)
    f = axes_setting(:AXES_USERNAME_CALLABLE)
    u = if f !== nothing
        f(req, creds)
    elseif creds !== nothing && !isempty(creds)
        axes_username_from(creds)
    elseif req !== nothing
        axes_username_from(req.POST)
    else
        nothing
    end
    u isa AbstractString && length(u) > 255 ? first(u, 255) : u
end
"The username in credentials or form data: AXES_USERNAME_FORM_FIELD, else the user model's USERNAME_FIELD (axes's fallback)."
function axes_username_from(data)
    field = string(axes_setting(:AXES_USERNAME_FORM_FIELD))
    names = [field]
    uf = try string(username_field(get_user_model())) catch; field end
    uf == field || push!(names, uf)
    for n in names
        if data isa QueryDict
            haskey(data, n) && return string(data[n])
        else
            for k in (n, Symbol(n))
                haskey(data, k) && return (v = data[k]; v === nothing ? nothing : string(v))
            end
        end
    end
    nothing
end
axes_client(req, creds) = Dict{String,Any}("ip_address" => axes_ip(req), "username" => axes_username(req, creds),
                                           "user_agent" => axes_user_agent(req))

"AXES_LOCKOUT_PARAMETERS: the list, or what the function `(request, credentials) -> list` returns."
function axes_lockout_parameters(req, creds)
    p = axes_setting(:AXES_LOCKOUT_PARAMETERS)
    p isa Function && (p = p(req, creds))
    p isa Union{AbstractVector,Tuple} || throw(ImproperlyConfigured("AXES_LOCKOUT_PARAMETERS needs to be a function or a list"))
    p
end

"The filters AXES_LOCKOUT_PARAMETERS make for a client: one Dict of field => value for each parameter (or combination)."
function axes_filters(client, req = nothing, creds = nothing)
    out = Dict{Symbol,Any}[]
    for p in axes_lockout_parameters(req, creds)
        names = p isa AbstractString || p isa Symbol ? [string(p)] : [string(x) for x in p]
        all(n -> n in ("ip_address", "username", "user_agent"), names) ||
            throw(ImproperlyConfigured("AXES_LOCKOUT_PARAMETERS: unknown parameter in $(repr(p)) (ip_address, username or user_agent)"))
        push!(out, Dict{Symbol,Any}(Symbol(n) => client[n] for n in names))
    end
    out
end

axes_period(c) = c === nothing ? nothing : c isa Dates.Period ? c : c isa Real ? Millisecond(round(Int, c * 3_600_000)) :
    throw(ImproperlyConfigured("AXES_COOLOFF_TIME must be nothing, a number of hours, a Dates.Period or a function returning one"))
"AXES_COOLOFF_TIME alone (not the tiers) as a Period, or `nothing`."
function axes_base_cooloff(req = nothing)
    c = axes_setting(:AXES_COOLOFF_TIME)
    c isa Function && (c = c(req))
    axes_period(c)
end
axes_tiers() = (t = axes_setting(:AXES_LOCKOUT_TIERS); t === nothing || isempty(t) ? nothing : sort(collect(LockoutTier, t); by = x -> x.failures))
"The highest of AXES_LOCKOUT_TIERS that `failures` reach, or `nothing`."
function axes_lockout_tier(failures)
    tiers = axes_tiers()
    tiers === nothing && return nothing
    matched = nothing
    for t in tiers
        failures >= t.failures && (matched = t)
    end
    matched
end
"""
The cool-off period: with AXES_LOCKOUT_TIERS, the cool-off of the tier the request's failures reach; otherwise
AXES_COOLOFF_TIME as a Period (a number is hours), or `nothing` for none.
"""
function axes_cooloff(req = nothing)
    if axes_tiers() !== nothing && req isa Request
        n = get(req.meta, :axes_failures_since_start, nothing)
        t = n === nothing ? nothing : axes_lockout_tier(n)
        t === nothing || return t.cooloff
    end
    axes_base_cooloff(req)
end
"The cool-off as ISO 8601 (`PT30M`, `P1DT2H`), as axes's lockout context `cooloff_time`."
function axes_cooloff_iso8601(p::Dates.Period)
    secs = Dates.value(Millisecond(Dates.toms(p))) / 1000
    m, s = divrem(secs, 60); h, m = divrem(m, 60); d, h = divrem(h, 24)
    days = d != 0 ? string(round(Int, d), "D") : ""
    t = join(string(round(Int, v), des) for (v, des) in ((h, "H"), (m, "M"), (s, "S")) if v != 0)
    isempty(t) ? "P" * days : "P" * days * "T" * t
end
"The attempts still counting: those since the cool-off began (all of them without one), unexpired with AXES_USE_ATTEMPT_EXPIRATION."
function axes_recent(qs, req)
    c = axes_base_cooloff(req)
    c === nothing && return qs
    if axes_setting(:AXES_USE_ATTEMPT_EXPIRATION)
        live = values_list(filter(objects(AccessAttemptExpiration); expires_at__gt = now_aware()), :access_attempt_id; flat = true)
        return filter(qs; id__in = collect(live))
    end
    filter(qs; attempt_time__gte = now_aware() - c)
end
now_aware() = settings.USE_TZ ? now(UTC) : now()

"AXES_FAILURE_LIMIT (a number, or a function `(request, credentials) -> number`); with tiers, the lowest tier's failures."
function axes_failure_limit(req = nothing, creds = nothing)
    tiers = axes_tiers()
    tiers === nothing || return first(tiers).failures
    f = axes_setting(:AXES_FAILURE_LIMIT)
    f isa Function && (f = f(req, creds))
    f isa Integer || throw(ImproperlyConfigured("AXES_FAILURE_LIMIT needs to be a function or an integer"))
    Int(f)
end

# --- handlers: where the failures are kept (AXES_HANDLER) ---

"""
    AxesHandler

Where axes keeps failed attempts (AXES_HANDLER): `AxesDatabaseHandler()` (the default, `"database"`: AccessAttempt
rows), `AxesCacheHandler()` (`"cache"`: counters in the AXES_CACHE cache, nothing in the database) or
`AxesDummyHandler()` (`"dummy"`: records nothing, locks nobody out). For your own, subtype `AxesHandler` and
define `axes_get_failures(h, req, creds)`, `axes_record_failure!(h, req, creds, client)` (returning the failures
since start), and as needed `axes_record_login!(h, req, user, client)`, `axes_record_logout!(h, req, user)`,
`axes_reset_attempts(h; ip_address, username, ip_or_username)`, `axes_reset_logs(h; age_days)` and
`axes_reset_failure_logs(h; age_days)`.
"""
abstract type AxesHandler end
"`AxesDatabaseHandler()`: failed attempts as AccessAttempt rows, logins as AccessLog rows (the default AXES_HANDLER)."
struct AxesDatabaseHandler <: AxesHandler end
"`AxesCacheHandler()`: failed attempts as counters in the AXES_CACHE cache, which expire with the cool-off."
struct AxesCacheHandler <: AxesHandler end
"`AxesDummyHandler()`: records nothing and locks nobody out (axes's AxesDummyHandler)."
struct AxesDummyHandler <: AxesHandler end

"The configured AXES_HANDLER."
function axes_handler()
    h = axes_setting(:AXES_HANDLER)
    h isa AxesHandler && return h
    h isa Type && h <: AxesHandler && return h()
    s = string(h)
    s in ("database", "axes.handlers.database.AxesDatabaseHandler") && return AxesDatabaseHandler()
    s in ("cache", "axes.handlers.cache.AxesCacheHandler") && return AxesCacheHandler()
    s in ("dummy", "axes.handlers.dummy.AxesDummyHandler") && return AxesDummyHandler()
    throw(ImproperlyConfigured("AXES_HANDLER: unknown handler $(repr(h)) (\"database\", \"cache\", \"dummy\" or an AxesHandler)"))
end

axes_get_failures(::AxesHandler, req, creds) = 0
axes_record_failure!(::AxesHandler, req, creds, client) = 0
axes_record_login!(::AxesHandler, req, user, client) = nothing
axes_record_logout!(::AxesHandler, req, user) = nothing
axes_reset_attempts(::AxesHandler; ip_address = nothing, username = nothing, ip_or_username = false) = 0
axes_reset_logs(::AxesHandler; age_days = nothing) = 0
axes_reset_failure_logs(::AxesHandler; age_days = nothing) = 0

# the database handler

"Each lockout filter's (failures, last attempt time) among the attempts still counting."
function axes_db_counts(req, creds)
    out = Tuple{Int,Any}[]
    for f in axes_filters(axes_client(req, creds), req, creds)
        any(v -> v === nothing, values(f)) && continue
        rows = collect(values_list(filter(axes_recent(objects(AccessAttempt), req); f...), :failures_since_start, :attempt_time))
        n = sum(Int[Int(r[1]) for r in rows]; init = 0)
        push!(out, (n, isempty(rows) ? nothing : maximum(r[2] for r in rows)))
    end
    out
end

"""
The failures counted against a client: the most of any of its lockout filters. With tiers, a filter whose tier's
cool-off has passed since its last failure counts 0 here (it's no longer locked out); its next failure takes it on
to the next tier.
"""
function axes_get_failures(::AxesDatabaseHandler, req, creds)
    best = 0
    tiered = axes_tiers() !== nothing
    for (n, last) in axes_db_counts(req, creds)
        if tiered && last !== nothing
            t = axes_lockout_tier(n)
            t !== nothing && axes_time(last) + t.cooloff < now_aware() && (n = 0)
        end
        best = max(best, n)
    end
    best
end
axes_time(t) = settings.USE_TZ && t isa TimeZones.ZonedDateTime ? DateTime(t, UTC) : t isa TimeZones.ZonedDateTime ? DateTime(t) : t

"Forget attempts past the cool-off (or past their expiry, with AXES_USE_ATTEMPT_EXPIRATION), as axes does on each login signal."
function axes_clean_expired(req)
    c = axes_base_cooloff(req)
    c === nothing && return 0
    qs = if axes_setting(:AXES_USE_ATTEMPT_EXPIRATION)
        filter(objects(AccessAttempt); id__in = collect(values_list(filter(objects(AccessAttemptExpiration); expires_at__lte = now_aware()),
                                                                    :access_attempt_id; flat = true)))
    else
        filter(objects(AccessAttempt); attempt_time__lt = now_aware() - c)
    end
    n = count(qs)
    n > 0 && delete!(qs)
    n
end

function axes_record_failure!(::AxesDatabaseHandler, request, credentials, client)
    ua, ip, user = client["user_agent"], client["ip_address"], client["username"]
    accept, path = first(something(header(request, "accept", nothing), "<unknown>"), 1025), first(request.path, 255)
    if axes_lockout_parameters(request, credentials) == ["username"] && user === nothing
        log!("juango.axes", :warning, "AXES: Username is None and username is the only one lockout parameter, new record will NOT be created.")
    else
        a = first(filter(objects(AccessAttempt); username = user, ip_address = ip, user_agent = ua))
        if a === nothing
            # (a parallel first failure may have made the row: then this one counts on it)
            try
                a = atomic(() -> create(AccessAttempt; username = user, ip_address = ip, user_agent = ua, http_accept = accept, path_info = path,
                                        get_data = axes_query_text(request.GET), post_data = axes_query_text(request.POST), failures_since_start = 1))
            catch e
                e isa IntegrityError || rethrow()
                a = first(filter(objects(AccessAttempt); username = user, ip_address = ip, user_agent = ua))
                a === nothing && rethrow()
                axes_count_again!(a, request, accept, path)
            end
        else
            axes_count_again!(a, request, accept, path)
        end
        if axes_setting(:AXES_USE_ATTEMPT_EXPIRATION)
            c = axes_cooloff(request)
            c === nothing && throw(ImproperlyConfigured("AXES_USE_ATTEMPT_EXPIRATION needs AXES_COOLOFF_TIME"))
            exp = now_aware() + c
            e = first(filter(objects(AccessAttemptExpiration); access_attempt_id = a.id))
            e === nothing ? create(AccessAttemptExpiration; access_attempt = a, expires_at = exp) :
                update!(filter(objects(AccessAttemptExpiration); access_attempt_id = a.id); expires_at = max(exp, axes_time(e.expires_at)))
        end
    end
    maximum(first.(axes_db_counts(request, credentials)); init = 0)
end
function axes_count_again!(a, request, accept, path)
    # (the count in the database, + 1: parallel failures are each counted)
    update!(filter(objects(AccessAttempt); id = a.id); failures_since_start = F(:failures_since_start) + 1, attempt_time = now_aware(),
            http_accept = accept, path_info = path, get_data = a.get_data * "\n---------\n" * axes_query_text(request.GET),
            post_data = a.post_data * "\n---------\n" * axes_query_text(request.POST))
end

function axes_record_login!(::AxesDatabaseHandler, request, user, client)
    axes_setting(:AXES_DISABLE_ACCESS_LOG) ||
        create(AccessLog; username = client["username"], ip_address = client["ip_address"], user_agent = client["user_agent"],
               http_accept = first(something(header(request, "accept", nothing), "<unknown>"), 1025), path_info = first(request.path, 255))
    if axes_setting(:AXES_RESET_ON_SUCCESS)
        for f in axes_filters(client, request, nothing)
            any(v -> v === nothing, values(f)) || delete!(filter(objects(AccessAttempt); f...))
        end
    end
    nothing
end

function axes_record_logout!(::AxesDatabaseHandler, request, user)
    axes_setting(:AXES_DISABLE_ACCESS_LOG) && return nothing
    name = string(getproperty(user, Symbol(username_field(typeof(user)))))
    l = first(order_by(filter(objects(AccessLog); username = name, logout_time__isnull = true), "-attempt_time"))
    l === nothing || update!(filter(objects(AccessLog); id = l.id); logout_time = now_aware())
    nothing
end

function axes_reset_attempts(::AxesDatabaseHandler; ip_address = nothing, username = nothing, ip_or_username = false)
    require_app("axes", "axes_reset")
    qs = objects(AccessAttempt)
    if ip_or_username
        qs = filter(qs, Q(ip_address = ip_address === nothing ? nothing : string(ip_address)) | Q(username = username === nothing ? nothing : string(username)))
    else
        ip_address === nothing || (qs = filter(qs; ip_address = string(ip_address)))
        username === nothing || (qs = filter(qs; username = string(username)))
    end
    n = count(qs)
    delete!(qs)
    n
end

function axes_reset_logs(::AxesDatabaseHandler; age_days = nothing)
    qs = age_days === nothing ? objects(AccessLog) : filter(objects(AccessLog); attempt_time__lte = now_aware() - Day(age_days))
    n = count(qs); delete!(qs); n
end
function axes_reset_failure_logs(::AxesDatabaseHandler; age_days = nothing)
    qs = age_days === nothing ? objects(AccessFailureLog) : filter(objects(AccessFailureLog); attempt_time__lte = now_aware() - Day(age_days))
    n = count(qs); delete!(qs); n
end
"Keep a user's AccessFailureLog rows to AXES_ACCESS_FAILURE_LOG_PER_USER_LIMIT, removing the oldest."
function axes_remove_out_of_limit_failure_logs(; username, limit = axes_setting(:AXES_ACCESS_FAILURE_LOG_PER_USER_LIMIT))
    qs = order_by(filter(objects(AccessFailureLog); username = username), "attempt_time", "id")
    over = count(qs) - limit
    over > 0 || return 0
    ids = collect(values_list(qs[1:over], :id; flat = true))
    delete!(filter(objects(AccessFailureLog); id__in = ids))
    over
end

# the cache handler

"The cache keys of a client's lockout filters (axes's `axes-<sha256>`)."
axes_cache_keys(client, req = nothing, creds = nothing) =
    ["axes-" * bytes2hex(SHA.sha256(join(string(v) for v in (f[k] for k in axes_filter_order(f)) if v !== nothing && v != "")))
     for f in axes_filters(client, req, creds)]
axes_filter_order(f) = [k for k in (:username, :ip_address, :user_agent) if haskey(f, k)]
axes_cache_name() = string(axes_setting(:AXES_CACHE))
axes_cache_timeout(req) = (c = axes_cooloff(req); c === nothing ? nothing : max(1, round(Int, Dates.toms(c) / 1000)))

axes_get_failures(::AxesCacheHandler, req, creds) =
    maximum((Int(cache_get(k, 0; cache_name = axes_cache_name())) for k in axes_cache_keys(axes_client(req, creds), req, creds)); init = 0)

function axes_record_failure!(::AxesCacheHandler, req, creds, client)
    if axes_lockout_parameters(req, creds) == ["username"] && client["username"] === nothing
        return 0
    end
    name = axes_cache_name()
    keys = axes_cache_keys(client, req, creds)
    counts = Int[]
    for k in keys
        if cache_add(k, 1; timeout = axes_cache_timeout(req), cache_name = name)
            push!(counts, 1)
        else
            n = try
                incr(k, 1; cache_name = name)
            catch e
                e isa KeyError || rethrow()
                cache_add(k, 1; timeout = axes_cache_timeout(req), cache_name = name)
                1
            end
            push!(counts, n)
        end
    end
    n = maximum(counts; init = 0)
    # (the timeout from the count reached: with tiers, a higher tier's longer cool-off)
    req.meta[:axes_failures_since_start] = n
    t = axes_cache_timeout(req)
    foreach(k -> cache_touch(k; timeout = t, cache_name = name), keys)
    n
end

function axes_record_login!(::AxesCacheHandler, req, user, client)
    axes_setting(:AXES_RESET_ON_SUCCESS) && foreach(k -> cache_delete(k; cache_name = axes_cache_name()), axes_cache_keys(client, req, nothing))
    nothing
end

function axes_reset_attempts(::AxesCacheHandler; ip_address = nothing, username = nothing, ip_or_username = false)
    ip_address === nothing && username === nothing && throw(ArgumentError("AxesCacheHandler: can't clear all entries from the cache"))
    ip_or_username && throw(ArgumentError("AxesCacheHandler: ip_or_username isn't supported (the cache keys combine them)"))
    client = Dict{String,Any}("ip_address" => ip_address === nothing ? nothing : string(ip_address),
                              "username" => username === nothing ? nothing : string(username), "user_agent" => nothing)
    sum((cache_delete(k; cache_name = axes_cache_name()) ? 1 : 0 for k in axes_cache_keys(client)); init = 0)
end

# --- who may log in ---

axes_ip_in(ip, list) = ip !== nothing && list !== nothing && ip in list
axes_whitelisted(req) = axes_ip_in(axes_ip(req), axes_setting(:AXES_IP_WHITELIST))
axes_blacklisted(req) = (ip = axes_ip(req); axes_ip_in(ip, axes_setting(:AXES_IP_BLACKLIST)) ||
                         (axes_setting(:AXES_ONLY_WHITELIST) && !axes_ip_in(ip, axes_setting(:AXES_IP_WHITELIST))))
"Whether failures from this client never count: AXES_WHITELIST_CALLABLE, a whitelisted IP address (AXES_NEVER_LOCKOUT_WHITELIST or AXES_ONLY_WHITELIST), or a GET with AXES_NEVER_LOCKOUT_GET."
function axes_is_whitelisted(req, creds = nothing)
    f = axes_setting(:AXES_WHITELIST_CALLABLE)
    f !== nothing && f(req, creds) === true && return true
    (axes_setting(:AXES_NEVER_LOCKOUT_WHITELIST) || axes_setting(:AXES_ONLY_WHITELIST)) && axes_whitelisted(req) && return true
    axes_setting(:AXES_NEVER_LOCKOUT_GET) && req isa Request && req.method == "GET" && return true
    false
end
"With AXES_ONLY_ADMIN_SITE: whether the request is for the admin site (under `reverse_url(\"admin:index\")`)."
function axes_is_admin_request(req)
    req isa Request || return false
    url = try reverse_url("admin:index") catch e; e isa NoReverseMatch || rethrow(); nothing end
    url !== nothing && startswith(req.path, url)
end

"""
    axes_is_locked(req, credentials = Dict()) -> Bool

Whether this client may not log in now: blacklisted, or AXES_FAILURE_LIMIT failures within the cool-off (never
for a whitelisted client; with AXES_ONLY_ADMIN_SITE, only on the admin site).
"""
function axes_is_locked(req, creds = Dict{String,Any}())
    axes_active() || return false
    axes_setting(:AXES_ONLY_ADMIN_SITE) && !axes_is_admin_request(req) && return false
    axes_blacklisted(req) && return true
    axes_is_whitelisted(req, creds) && return false
    axes_setting(:AXES_LOCK_OUT_AT_FAILURE) || return false
    n = axes_get_failures(axes_handler(), req, creds)
    req isa Request && (req.meta[:axes_failures_since_start] = n)
    n >= axes_failure_limit(req, creds)
end
"The failures counted against a client now (the configured handler's count)."
axes_failures(req, creds) = axes_get_failures(axes_handler(), req, creds)

function backend_authenticate(::AxesBackend, req; kw...)
    (req isa Request && axes_active()) || return nothing
    creds = Dict{String,Any}(string(k) => v for (k, v) in kw)
    if axes_is_locked(req, creds)
        req.meta[:axes_locked_out] = true
        req.meta[:axes_credentials] = creds
        throw(PermissionDenied("Too many failed login attempts"))
    end
    nothing
end

"The request's query or form data as text for the attempt log: `password`, AXES_PASSWORD_FORM_FIELD and AXES_SENSITIVE_PARAMETERS (also with a form prefix, `prefix-password`) starred out; at most 1024 characters."
function axes_query_text(qd)
    hide = Set(string.(vcat(["password", "csrfmiddlewaretoken"], collect(axes_setting(:AXES_SENSITIVE_PARAMETERS)))))
    pf = axes_setting(:AXES_PASSWORD_FORM_FIELD)
    pf === nothing || push!(hide, string(pf))
    masked(k) = k in hide || any(h -> endswith(k, "-" * h), hide)
    s = join(["$k=$(masked(k) ? "********************" : v)" for (k, vs) in lists(qd) for v in vs], "\n")
    replace(first(s, 1024), '\0' => "0x00")
end

# --- the signal receivers: count failures, log logins and logouts ---

function axes_login_failed(sender; request = nothing, credentials = Dict{String,Any}(), kw...)
    (axes_active() && request isa Request) || return nothing
    h = axes_handler()
    h isa AxesDatabaseHandler && axes_clean_expired(request)
    client = axes_client(request, credentials)
    user, ip = client["username"], client["ip_address"]
    # (a refused login: counted again, restarting the cool-off, unless AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT is off)
    if get(request.meta, :axes_locked_out, false) === true && !axes_setting(:AXES_RESET_COOL_OFF_ON_FAILURE_DURING_LOCKOUT)
        request.meta[:axes_credentials] = credentials
        has_receivers(user_locked_out, :axes) && send(user_locked_out, :axes; request = request, username = user, ip_address = ip)
        return nothing
    end
    axes_is_whitelisted(request, credentials) && return nothing
    n = axes_record_failure!(h, request, credentials, client)
    request.meta[:axes_failures_since_start] = n
    locked = axes_setting(:AXES_LOCK_OUT_AT_FAILURE) && n >= axes_failure_limit(request, credentials)
    if locked
        request.meta[:axes_locked_out] = true
        request.meta[:axes_credentials] = credentials
        log!("juango.axes", :warning, "AXES: Locking out $(something(user, "?")) from $(something(ip, "?")) after $n failed logins")
        has_receivers(user_locked_out, :axes) && send(user_locked_out, :axes; request = request, username = user, ip_address = ip)
    end
    if axes_setting(:AXES_ENABLE_ACCESS_FAILURE_LOG) && h isa AxesDatabaseHandler
        create(AccessFailureLog; username = user, ip_address = ip, user_agent = client["user_agent"],
               http_accept = first(something(header(request, "accept", nothing), "<unknown>"), 1025), path_info = first(request.path, 255),
               locked_out = get(request.meta, :axes_locked_out, false) === true)
        user === nothing || axes_remove_out_of_limit_failure_logs(; username = user)
    end
    nothing
end

function axes_logged_in(sender; request = nothing, user = nothing, kw...)
    (axes_active() && request isa Request && user !== nothing) || return nothing
    h = axes_handler()
    h isa AxesDatabaseHandler && axes_clean_expired(request)
    name = string(getproperty(user, Symbol(username_field(typeof(user)))))
    client = Dict{String,Any}("ip_address" => axes_ip(request), "username" => name, "user_agent" => axes_user_agent(request))
    axes_record_login!(h, request, user, client)
    nothing
end

function axes_logged_out(sender; request = nothing, user = nothing, kw...)
    (axes_active() && user !== nothing) || return nothing
    axes_record_logout!(axes_handler(), request, user)
    nothing
end

# --- the lockout response ---

"The lockout message: AXES_COOLOFF_MESSAGE with a cool-off (or tiers), AXES_PERMALOCK_MESSAGE without."
function axes_lockout_message()
    if axes_setting(:AXES_COOLOFF_TIME) !== nothing || axes_tiers() !== nothing
        something(axes_setting(:AXES_COOLOFF_MESSAGE), gettext("Account locked: too many login attempts. Please try again later."))
    else
        something(axes_setting(:AXES_PERMALOCK_MESSAGE), gettext("Account locked: too many login attempts. Contact an admin to unlock your account."))
    end
end

"""
    axes_lockout_response(req, credentials, original_response = nothing)

The response to a locked-out client: AXES_LOCKOUT_CALLABLE's `(req, original_response, credentials)` (or
`(req, credentials)`), else JSON for an XMLHttpRequest or a JSON client (with CORS headers for
AXES_ALLOWED_CORS_ORIGINS), AXES_LOCKOUT_TEMPLATE rendered, a redirect to AXES_LOCKOUT_URL, or the lockout message,
with status AXES_HTTP_RESPONSE_CODE (and Retry-After with AXES_ENABLE_RETRY_AFTER_HEADER and a cool-off).
"""
function axes_lockout_response(req, creds, original = nothing)
    f = axes_setting(:AXES_LOCKOUT_CALLABLE)
    if f !== nothing
        return hasmethod(f, Tuple{Any,Any,Any}) ? f(req, original, creds) : f(req, creds)
    end
    status = Int(axes_setting(:AXES_HTTP_RESPONSE_CODE))
    ctx = Dict{String,Any}("failure_limit" => axes_failure_limit(req, creds),
                           "failure_count" => something(get(req.meta, :axes_failures_since_start, nothing), 0),
                           "username" => something(axes_username(req, creds), ""))
    c = axes_cooloff(req)
    if c !== nothing && !iszero(c)
        ctx["cooloff_time"] = axes_cooloff_iso8601(c)
        ctx["cooloff_timedelta"] = c
    end
    accept = something(header(req, "accept", nothing), "")
    r = if header(req, "x-requested-with", nothing) == "XMLHttpRequest" || occursin("application/json", accept)
        jctx = copy(ctx)
        haskey(jctx, "cooloff_timedelta") && (jctx["cooloff_timedelta"] = string(Dates.canonicalize(Dates.CompoundPeriod(c))))
        j = JsonResponse(jctx; status = status)
        setheader!(j, "Access-Control-Allow-Origin", string(axes_setting(:AXES_ALLOWED_CORS_ORIGINS)))
        setheader!(j, "Access-Control-Allow-Methods", "POST, OPTIONS")
        setheader!(j, "Access-Control-Allow-Headers", "Origin, Content-Type, Accept, Authorization, x-requested-with")
        j
    elseif (t = axes_setting(:AXES_LOCKOUT_TEMPLATE)) !== nothing
        x = render(req, string(t), ctx)
        x.status = status
        x
    elseif (url = axes_setting(:AXES_LOCKOUT_URL)) !== nothing
        HttpResponseRedirect(string(url) * "?" * urlencode(Dict("username" => ctx["username"])))
    else
        HttpResponse(axes_lockout_message(); status = status, content_type = "text/plain; charset=utf-8")
    end
    if axes_setting(:AXES_ENABLE_RETRY_AFTER_HEADER) && c !== nothing
        setheader!(r, "Retry-After", string(round(Int, Dates.toms(c) / 1000, RoundDown)))
    end
    r
end

# --- resetting ---

"""
    axes_reset(; ip = nothing, username = nothing, ip_or_username = false) -> number of attempts removed

Forget the failed attempts of an IP address, a username, both (either, with `ip_or_username`), or (with neither)
everyone's, as axes's `reset`, through the configured handler.
"""
axes_reset(; ip = nothing, username = nothing, ip_or_username = false) =
    axes_reset_attempts(axes_handler(); ip_address = ip, username = username, ip_or_username = ip_or_username)

"""
    axes_reset_request(req) -> number of attempts removed

Forget the attempts of the client making `req` (its IP address and its `?username=`), as far as
AXES_LOCKOUT_PARAMETERS use them (axes's `reset_request`). Nothing is reset when neither applies.
"""
function axes_reset_request(req)
    ip = axes_ip(req)
    username = get(req.GET, "username", nothing)
    ip_req = user_req = both = false
    for p in axes_lockout_parameters(req, nothing)
        names = p isa AbstractString || p isa Symbol ? [string(p)] : [string(x) for x in p]
        if "username" in names && "ip_address" in names
            both = ip_req = user_req = true
            break
        end
        "username" in names && (user_req = true)
        "ip_address" in names && (ip_req = true)
    end
    ip_req || (ip = nothing)
    user_req || (username = nothing)
    (ip === nothing || ip == "") && (username === nothing || username == "") && return 0
    axes_reset(; ip = ip, username = username, ip_or_username = !both && ip_req && user_req)
end

const AXES_APP = App("axes"; name = "juango.axes", verbose_name = "Axes", requires = ["auth"], settings = AXES_SETTINGS, ready = function ()
    connect!(user_login_failed, axes_login_failed; dispatch_uid = "juango.axes.login_failed")
    connect!(user_logged_in, axes_logged_in; dispatch_uid = "juango.axes.logged_in")
    connect!(user_logged_out, axes_logged_out; dispatch_uid = "juango.axes.logged_out")
    if is_installed("admin") && axes_setting(:AXES_ENABLE_ADMIN) === true
        Admin.is_registered(AccessAttempt) ||
            Admin.register!(AccessAttempt; list_display = [:attempt_time, :ip_address, :user_agent, :username, :path_info, :failures_since_start],
                            list_filter = [:attempt_time, :path_info], search_fields = [:ip_address, :username, :user_agent, :path_info],
                            date_hierarchy = :attempt_time, readonly_fields = [:user_agent, :ip_address, :username, :http_accept, :path_info,
                                                                               :attempt_time, :get_data, :post_data, :failures_since_start])
        Admin.is_registered(AccessLog) ||
            Admin.register!(AccessLog; list_display = [:attempt_time, :logout_time, :ip_address, :username, :user_agent, :path_info],
                            list_filter = [:attempt_time, :logout_time, :path_info], search_fields = [:ip_address, :user_agent, :username, :path_info],
                            date_hierarchy = :attempt_time)
        Admin.is_registered(AccessFailureLog) ||
            Admin.register!(AccessFailureLog; list_display = [:attempt_time, :ip_address, :username, :user_agent, :path_info, :locked_out],
                            list_filter = [:attempt_time, :locked_out, :path_info], search_fields = [:ip_address, :user_agent, :username, :path_info],
                            date_hierarchy = :attempt_time)
    end
    removed(n) = println(cmd_stdout(), n > 0 ? "$n attempts removed." : "No attempts found.")
    register_command!("axes_reset"; help = "Reset all access attempts and lockouts") do opts
        removed(axes_reset())
    end
    register_command!("axes_reset_ip"; help = "Reset all access attempts and lockouts for given IP addresses",
                      arguments = [arg("ip"; nargs = "+")]) do opts
        removed(sum(ip -> axes_reset(; ip = ip), opts.ip; init = 0))
    end
    register_command!("axes_reset_username"; help = "Reset all access attempts and lockouts for given usernames",
                      arguments = [arg("username"; nargs = "+")]) do opts
        removed(sum(u -> axes_reset(; username = u), opts.username; init = 0))
    end
    register_command!("axes_reset_ip_username"; help = "Reset all access attempts and lockouts for a given IP address and username",
                      arguments = [arg("ip"), arg("username")]) do opts
        removed(axes_reset(; ip = opts.ip, username = opts.username))
    end
    register_command!("axes_reset_logs"; help = "Reset access log records older than given days.",
                      arguments = [arg("--age"; type = Int, default = 30, help = "Maximum age for records to keep in days")]) do opts
        n = axes_reset_logs(axes_handler(); age_days = opts.age)
        println(cmd_stdout(), n > 0 ? "$n logs removed." : "No logs found.")
    end
    register_command!("axes_reset_failure_logs"; help = "Reset access failure log records older than given days.",
                      arguments = [arg("--age"; type = Int, default = 30, help = "Maximum age for records to keep in days")]) do opts
        n = axes_reset_failure_logs(axes_handler(); age_days = opts.age)
        println(cmd_stdout(), n > 0 ? "$n logs removed." : "No logs found.")
    end
    register_command!("axes_list_attempts"; help = "List access attempts") do opts
        for a in objects(AccessAttempt)
            println(cmd_stdout(), something(a.ip_address, ""), "\t", something(a.username, ""), "\t", a.failures_since_start)
        end
    end
end)
