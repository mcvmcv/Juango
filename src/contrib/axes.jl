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
# admin resets it). Attempts are AccessAttempt rows, logins and logouts AccessLog rows and each failure an
# AccessFailureLog row, all in the admin. `axes_reset`, `axes_reset_ip`, `axes_reset_username` and
# `axes_list_attempts` are commands; `axes_reset(; ip, username)` the function.

const AXES_SETTINGS = [:AXES_ENABLED => true, :AXES_FAILURE_LIMIT => 3, :AXES_COOLOFF_TIME => nothing,
                       :AXES_LOCKOUT_PARAMETERS => Any["ip_address"], :AXES_RESET_ON_SUCCESS => false,
                       :AXES_LOCKOUT_TEMPLATE => nothing, :AXES_LOCKOUT_URL => nothing, :AXES_LOCKOUT_CALLABLE => nothing,
                       :AXES_NEVER_LOCKOUT_WHITELIST => false, :AXES_IP_WHITELIST => String[], :AXES_IP_BLACKLIST => String[],
                       :AXES_USERNAME_FORM_FIELD => "username", :AXES_USERNAME_CALLABLE => nothing,
                       :AXES_ENABLE_ACCESS_FAILURE_LOG => false, :AXES_DISABLE_ACCESS_LOG => false,
                       :AXES_SENSITIVE_PARAMETERS => ["password"]]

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
Base.show(io::IO, a::AccessFailureLog) = print(io, "Failed access: user ", something(a.username, ""), " on ", a.attempt_time, " from ", something(a.ip_address, ""))

"`user_locked_out` (sender `:axes`, with `request`, `username` and `ip_address`): sent when a client is locked out."
const user_locked_out = Signal("user_locked_out")

"`AxesBackend()`: first in AUTHENTICATION_BACKENDS, it refuses every login from a locked-out client."
struct AxesBackend end

"`AxesMiddleware`: answers a request whose login was refused by AxesBackend with the lockout response."
AxesMiddleware(get_response) = function (req::Request)
    r = get_response(req)
    axes_active() && get(req.meta, :axes_locked_out, false) === true ? axes_lockout_response(req, get(req.meta, :axes_credentials, Dict{String,Any}())) : r
end

axes_active() = is_installed("axes") && get(settings, :AXES_ENABLED, true) === true
axes_setting(k) = get(settings, k, Dict(AXES_SETTINGS)[k])

# (what the request and the credentials say about the client)
axes_ip(req) = req === nothing ? nothing : client_ip(req)          # (behind a proxy: NUM_PROXIES)
axes_user_agent(req) = req === nothing ? "<unknown>" : first(something(header(req, "user-agent", nothing), "<unknown>"), 255)
function axes_username(req, creds)
    f = axes_setting(:AXES_USERNAME_CALLABLE)
    f === nothing || return f(req, creds)
    field = string(axes_setting(:AXES_USERNAME_FORM_FIELD))
    for k in (field, Symbol(field))
        haskey(creds, k) && return (v = creds[k]; v === nothing ? nothing : string(v))
    end
    req !== nothing && haskey(req.POST, field) ? string(req.POST[field]) : nothing
end
axes_client(req, creds) = Dict{String,Any}("ip_address" => axes_ip(req), "username" => axes_username(req, creds),
                                           "user_agent" => axes_user_agent(req))

"The filters AXES_LOCKOUT_PARAMETERS make for a client: one Dict of field => value for each parameter (or combination)."
function axes_filters(client)
    out = Dict{Symbol,Any}[]
    for p in axes_setting(:AXES_LOCKOUT_PARAMETERS)
        names = p isa AbstractString || p isa Symbol ? [string(p)] : [string(x) for x in p]
        all(n -> n in ("ip_address", "username", "user_agent"), names) ||
            throw(ImproperlyConfigured("AXES_LOCKOUT_PARAMETERS: unknown parameter in $(repr(p)) (ip_address, username or user_agent)"))
        push!(out, Dict{Symbol,Any}(Symbol(n) => client[n] for n in names))
    end
    out
end

"The cool-off period: AXES_COOLOFF_TIME as a Period (a number is hours), or `nothing` for none."
function axes_cooloff(req = nothing)
    c = axes_setting(:AXES_COOLOFF_TIME)
    c isa Function && (c = c(req))
    c === nothing ? nothing : c isa Dates.Period ? c : c isa Real ? Millisecond(round(Int, c * 3_600_000)) :
        throw(ImproperlyConfigured("AXES_COOLOFF_TIME must be nothing, a number of hours, a Dates.Period or a function returning one"))
end
"The attempts still counting: those since the cool-off began (all of them without one)."
function axes_recent(qs, req)
    c = axes_cooloff(req)
    c === nothing ? qs : filter(qs; attempt_time__gte = now_aware() - c)
end
now_aware() = settings.USE_TZ ? now(UTC) : now()

"The failures counted against a client: the most of any of its lockout filters."
function axes_failures(req, creds)
    client = axes_client(req, creds)
    best = 0
    for f in axes_filters(client)
        any(v -> v === nothing, values(f)) && continue
        n = sum(Int[Int(x) for x in values_list(filter(axes_recent(objects(AccessAttempt), req); f...), :failures_since_start; flat = true)]; init = 0)
        best = max(best, n)
    end
    best
end

axes_whitelisted(req) = (ip = axes_ip(req); ip !== nothing && ip in axes_setting(:AXES_IP_WHITELIST))
axes_blacklisted(req) = (ip = axes_ip(req); ip !== nothing && ip in axes_setting(:AXES_IP_BLACKLIST))

"""
    axes_is_locked(req, credentials = Dict()) -> Bool

Whether this client may not log in now: blacklisted, or AXES_FAILURE_LIMIT failures within the cool-off
(never for a whitelisted IP address when AXES_NEVER_LOCKOUT_WHITELIST).
"""
function axes_is_locked(req, creds = Dict{String,Any}())
    axes_active() || return false
    axes_blacklisted(req) && return true
    axes_setting(:AXES_NEVER_LOCKOUT_WHITELIST) && axes_whitelisted(req) && return false
    axes_failures(req, creds) >= axes_setting(:AXES_FAILURE_LIMIT)
end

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

"The request's query or form data as text for the attempt log, with AXES_SENSITIVE_PARAMETERS starred out."
function axes_query_text(qd)
    hide = Set(string.(axes_setting(:AXES_SENSITIVE_PARAMETERS)))
    push!(hide, "csrfmiddlewaretoken")
    join(["$k=$(k in hide ? "********************" : v)" for (k, vs) in lists(qd) for v in vs], "\n")
end

# --- the signal receivers: count failures, log logins and logouts ---

function axes_login_failed(sender; request = nothing, credentials = Dict{String,Any}(), kw...)
    (axes_active() && request isa Request) || return nothing
    get(request.meta, :axes_locked_out, false) === true && return nothing          # (a refused login isn't another failure)
    axes_setting(:AXES_NEVER_LOCKOUT_WHITELIST) && axes_whitelisted(request) && return nothing
    client = axes_client(request, credentials)
    ua, ip, user = client["user_agent"], client["ip_address"], client["username"]
    accept, path = first(something(header(request, "accept", nothing), "<unknown>"), 1025), first(request.path, 255)
    a = first(filter(objects(AccessAttempt); username = user, ip_address = ip, user_agent = ua))
    if a === nothing
        # (a parallel first failure may have made the row: then this one counts on it)
        try
            atomic(() -> create(AccessAttempt; username = user, ip_address = ip, user_agent = ua, http_accept = accept, path_info = path,
                                get_data = axes_query_text(request.GET), post_data = axes_query_text(request.POST), failures_since_start = 1))
        catch e
            e isa IntegrityError || rethrow()
            a = first(filter(objects(AccessAttempt); username = user, ip_address = ip, user_agent = ua))
            a === nothing && rethrow()
        end
    end
    if a !== nothing
        # (the count in the database, + 1: parallel failures are each counted)
        update!(filter(objects(AccessAttempt); id = a.id); failures_since_start = F(:failures_since_start) + 1, attempt_time = now_aware(),
                http_accept = accept, path_info = path, get_data = a.get_data * "\n---------\n" * axes_query_text(request.GET),
                post_data = a.post_data * "\n---------\n" * axes_query_text(request.POST))
    end
    locked = axes_failures(request, credentials) >= axes_setting(:AXES_FAILURE_LIMIT)
    axes_setting(:AXES_ENABLE_ACCESS_FAILURE_LOG) &&
        create(AccessFailureLog; username = user, ip_address = ip, user_agent = ua, http_accept = accept, path_info = path, locked_out = locked)
    if locked
        request.meta[:axes_locked_out] = true
        request.meta[:axes_credentials] = credentials
        log!("juango.axes", :warning, "AXES: Locking out $(something(user, "?")) from $(something(ip, "?")) after $(axes_setting(:AXES_FAILURE_LIMIT)) failed logins")
        has_receivers(user_locked_out, :axes) && send(user_locked_out, :axes; request = request, username = user, ip_address = ip)
    end
    nothing
end

function axes_logged_in(sender; request = nothing, user = nothing, kw...)
    (axes_active() && request isa Request && user !== nothing) || return nothing
    name = string(getproperty(user, Symbol(username_field(typeof(user)))))
    client = Dict{String,Any}("ip_address" => axes_ip(request), "username" => name, "user_agent" => axes_user_agent(request))
    axes_setting(:AXES_DISABLE_ACCESS_LOG) ||
        create(AccessLog; username = name, ip_address = client["ip_address"], user_agent = client["user_agent"],
               http_accept = first(something(header(request, "accept", nothing), "<unknown>"), 1025), path_info = first(request.path, 255))
    if axes_setting(:AXES_RESET_ON_SUCCESS)
        for f in axes_filters(client)
            any(v -> v === nothing, values(f)) || delete!(filter(objects(AccessAttempt); f...))
        end
    end
    nothing
end

function axes_logged_out(sender; request = nothing, user = nothing, kw...)
    (axes_active() && user !== nothing && !axes_setting(:AXES_DISABLE_ACCESS_LOG)) || return nothing
    name = string(getproperty(user, Symbol(username_field(typeof(user)))))
    l = first(order_by(filter(objects(AccessLog); username = name, logout_time__isnull = true), "-attempt_time"))
    l === nothing || update!(filter(objects(AccessLog); id = l.id); logout_time = now_aware())
    nothing
end

# --- the lockout response ---

function axes_lockout_response(req, creds)
    f = axes_setting(:AXES_LOCKOUT_CALLABLE)
    f === nothing || return f(req, creds)
    c = axes_cooloff(req)
    url = axes_setting(:AXES_LOCKOUT_URL)
    url === nothing || return HttpResponseRedirect(string(url) * "?" * urlencode(Dict("username" => something(axes_username(req, creds), ""))))
    t = axes_setting(:AXES_LOCKOUT_TEMPLATE)
    if t !== nothing
        ctx = Dict{String,Any}("failure_limit" => axes_setting(:AXES_FAILURE_LIMIT), "username" => something(axes_username(req, creds), ""),
                               "cooloff_time" => c === nothing ? nothing : string(Dates.canonicalize(Dates.CompoundPeriod(c))))
        r = render(req, string(t), ctx)
        r.status = 429
        return r
    end
    msg = c === nothing ? gettext("Account locked: too many login attempts. Contact an admin to unlock your account.") :
                          gettext("Account locked: too many login attempts. Please try again later.")
    accept = something(header(req, "accept", nothing), "")
    occursin("application/json", accept) || header(req, "x-requested-with", nothing) == "XMLHttpRequest" ?
        JsonResponse(Dict("failure_limit" => axes_setting(:AXES_FAILURE_LIMIT), "username" => something(axes_username(req, creds), "")); status = 429) :
        HttpResponse(msg; status = 429, content_type = "text/plain; charset=utf-8")
end

# --- resetting ---

"""
    axes_reset(; ip = nothing, username = nothing) -> number of attempts removed

Forget the failed attempts of an IP address, a username, both, or (with neither) everyone's, as axes's `reset`.
"""
function axes_reset(; ip = nothing, username = nothing)
    require_app("axes", "axes_reset")
    qs = objects(AccessAttempt)
    ip === nothing || (qs = filter(qs; ip_address = string(ip)))
    username === nothing || (qs = filter(qs; username = string(username)))
    n = count(qs)
    delete!(qs)
    n
end

const AXES_APP = App("axes"; name = "juango.axes", verbose_name = "Axes", requires = ["auth"], settings = AXES_SETTINGS, ready = function ()
    connect!(user_login_failed, axes_login_failed; dispatch_uid = "juango.axes.login_failed")
    connect!(user_logged_in, axes_logged_in; dispatch_uid = "juango.axes.logged_in")
    connect!(user_logged_out, axes_logged_out; dispatch_uid = "juango.axes.logged_out")
    if is_installed("admin")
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
    register_command!("axes_reset"; help = "Reset all access attempts and lockouts") do opts
        n = axes_reset()
        println(cmd_stdout(), n > 0 ? "$n attempts removed." : "No attempts found.")
    end
    register_command!("axes_reset_ip"; help = "Reset all access attempts and lockouts for given IP addresses",
                      arguments = [arg("ip"; nargs = "+")]) do opts
        n = sum(ip -> axes_reset(; ip = ip), opts.ip; init = 0)
        println(cmd_stdout(), n > 0 ? "$n attempts removed." : "No attempts found.")
    end
    register_command!("axes_reset_username"; help = "Reset all access attempts and lockouts for given usernames",
                      arguments = [arg("username"; nargs = "+")]) do opts
        n = sum(u -> axes_reset(; username = u), opts.username; init = 0)
        println(cmd_stdout(), n > 0 ? "$n attempts removed." : "No attempts found.")
    end
    register_command!("axes_list_attempts"; help = "List access attempts") do opts
        for a in objects(AccessAttempt)
            println(cmd_stdout(), something(a.ip_address, ""), "\t", something(a.username, ""), "\t", a.failures_since_start)
        end
    end
end)
