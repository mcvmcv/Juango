# --- one-time passwords: two-factor authentication (django-otp) ---------------------------------------------
#
#     INSTALLED_APPS = [..., "juango.otp"]                       # then migrate
#     MIDDLEWARE = [..., AuthenticationMiddleware, OTPMiddleware, ...]
#     urlpatterns = [path("account/login/", OTPLoginView()), path("secret/", otp_required(secret_view)), ...]
#     otp_admin!()                                                # the admin wants a token too
#
# A user's devices make tokens: TOTPDevice (an authenticator app: RFC 6238, a code every 30 s), HOTPDevice
# (RFC 4226, a counter), StaticDevice (single-use backup codes, StaticToken rows) and EmailDevice (a code sent
# by email on request). A login with OTPAuthenticationForm (username, password and token) or, for a user
# already logged in, OTPTokenForm, records the device that verified it in the session; `is_verified(req)` is
# then true and `otp_required` lets the request through. Failed tokens slow a device down (django-otp's
# throttling: 1, 2, 4, ... seconds × the device type's OTP_*_THROTTLE_FACTOR).

const OTP_SETTINGS = [:OTP_LOGIN_URL => nothing, :OTP_ADMIN_HIDE_SENSITIVE_DATA => false,
                      :OTP_TOTP_ISSUER => nothing, :OTP_TOTP_SYNC => true, :OTP_TOTP_THROTTLE_FACTOR => 1,
                      :OTP_HOTP_ISSUER => nothing, :OTP_HOTP_THROTTLE_FACTOR => 1, :OTP_STATIC_THROTTLE_FACTOR => 1,
                      :OTP_EMAIL_THROTTLE_FACTOR => 1, :OTP_EMAIL_TOKEN_VALIDITY => 300, :OTP_EMAIL_SUBJECT => "OTP token",
                      :OTP_EMAIL_SENDER => nothing, :OTP_EMAIL_BODY_TEMPLATE => nothing,
                      :OTP_EMAIL_BODY_TEMPLATE_PATH => "otp/email/token.txt", :OTP_EMAIL_BODY_HTML_TEMPLATE => nothing,
                      :OTP_EMAIL_BODY_HTML_TEMPLATE_PATH => nothing, :OTP_EMAIL_COOLDOWN_DURATION => 60,
                      :OTP_TOTP_IMAGE => nothing, :OTP_HOTP_IMAGE => nothing]
otp_setting(k) = get(settings, k, Dict(OTP_SETTINGS)[k])

"`random_hex(n = 20)`: `n` random bytes as hex (a device's key)."
random_hex(n::Integer = 20) = bytes2hex(rand(SECURE_RNG, UInt8, n))
otp_default_key() = random_hex(20)

@model struct TOTPDevice
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE, help_text = "The user that this device belongs to.")
    name = CharField(max_length = 64, help_text = "The human-readable name of this device.")
    confirmed = BooleanField(default = true, help_text = "Is this device ready for use?")
    key = CharField(max_length = 80, default = otp_default_key, help_text = "A hex-encoded secret key of up to 40 bytes.")
    step = PositiveSmallIntegerField(default = 30, help_text = "The time step in seconds.")
    t0 = BigIntegerField(default = 0, help_text = "The Unix time at which to begin counting steps.")
    digits = PositiveSmallIntegerField(default = 6, choices = [6 => "6", 8 => "8"], help_text = "The number of digits to expect in a token.")
    tolerance = PositiveSmallIntegerField(default = 1, help_text = "The number of time steps in the past or future to allow.")
    drift = SmallIntegerField(default = 0, help_text = "The number of time steps the prover is known to deviate from our clock.")
    last_t = BigIntegerField(default = -1, help_text = "The t value of the latest verified token. The next token must be at a higher time step.")
    throttling_failure_timestamp = DateTimeField(null = true, blank = true, default = nothing,
                                                 help_text = "A timestamp of the last failed verification attempt. Null if last attempt succeeded.")
    throttling_failure_count = PositiveIntegerField(default = 0, help_text = "Number of successive failed attempts.")
    created_at = DateTimeField(null = true, blank = true, auto_now_add = true, help_text = "The date and time when this device was initially created in the system.")
    last_used_at = DateTimeField(null = true, blank = true, help_text = "The most recent date and time this device was used.")
    Meta(table = "juango_otp_totpdevice", app_label = "otp", verbose_name = "TOTP device", verbose_name_plural = "TOTP devices")
end
@model struct HOTPDevice
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE, help_text = "The user that this device belongs to.")
    name = CharField(max_length = 64, help_text = "The human-readable name of this device.")
    confirmed = BooleanField(default = true, help_text = "Is this device ready for use?")
    key = CharField(max_length = 80, default = otp_default_key, help_text = "A hex-encoded secret key of up to 40 bytes.")
    digits = PositiveSmallIntegerField(default = 6, choices = [6 => "6", 8 => "8"], help_text = "The number of digits to expect in a token.")
    tolerance = PositiveSmallIntegerField(default = 5, help_text = "The number of missed tokens to tolerate.")
    counter = BigIntegerField(default = 0, help_text = "The next counter value to expect.")
    throttling_failure_timestamp = DateTimeField(null = true, blank = true, default = nothing,
                                                 help_text = "A timestamp of the last failed verification attempt. Null if last attempt succeeded.")
    throttling_failure_count = PositiveIntegerField(default = 0, help_text = "Number of successive failed attempts.")
    created_at = DateTimeField(null = true, blank = true, auto_now_add = true, help_text = "The date and time when this device was initially created in the system.")
    last_used_at = DateTimeField(null = true, blank = true, help_text = "The most recent date and time this device was used.")
    Meta(table = "juango_otp_hotpdevice", app_label = "otp", verbose_name = "HOTP device", verbose_name_plural = "HOTP devices")
end
@model struct StaticDevice
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE, help_text = "The user that this device belongs to.")
    name = CharField(max_length = 64, help_text = "The human-readable name of this device.")
    confirmed = BooleanField(default = true, help_text = "Is this device ready for use?")
    throttling_failure_timestamp = DateTimeField(null = true, blank = true, default = nothing,
                                                 help_text = "A timestamp of the last failed verification attempt. Null if last attempt succeeded.")
    throttling_failure_count = PositiveIntegerField(default = 0, help_text = "Number of successive failed attempts.")
    created_at = DateTimeField(null = true, blank = true, auto_now_add = true, help_text = "The date and time when this device was initially created in the system.")
    last_used_at = DateTimeField(null = true, blank = true, help_text = "The most recent date and time this device was used.")
    Meta(table = "juango_otp_staticdevice", app_label = "otp", verbose_name = "static device", verbose_name_plural = "static devices")
end
@model struct StaticToken
    device = ForeignKey(StaticDevice; on_delete = :CASCADE, related_name = :token_set)
    token = CharField(max_length = 16, db_index = true)
    Meta(table = "juango_otp_statictoken", app_label = "otp", verbose_name = "static token", verbose_name_plural = "static tokens")
end
@model struct EmailDevice
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE, help_text = "The user that this device belongs to.")
    name = CharField(max_length = 64, help_text = "The human-readable name of this device.")
    confirmed = BooleanField(default = true, help_text = "Is this device ready for use?")
    email = EmailField(max_length = 254, null = true, blank = true, help_text = "Optional alternative email address to send tokens to")
    token = CharField(max_length = 16, null = true, blank = true)
    valid_until = DateTimeField(null = true, blank = true, help_text = "The timestamp of the moment of expiry of the saved token.")
    throttling_failure_timestamp = DateTimeField(null = true, blank = true, default = nothing,
                                                 help_text = "A timestamp of the last failed verification attempt. Null if last attempt succeeded.")
    throttling_failure_count = PositiveIntegerField(default = 0, help_text = "Number of successive failed attempts.")
    last_generated_timestamp = DateTimeField(null = true, blank = true, help_text = "The last time a token was generated for this device.")
    created_at = DateTimeField(null = true, blank = true, auto_now_add = true, help_text = "The date and time when this device was initially created in the system.")
    last_used_at = DateTimeField(null = true, blank = true, help_text = "The most recent date and time this device was used.")
    Meta(table = "juango_otp_emaildevice", app_label = "otp", verbose_name = "email device", verbose_name_plural = "email devices")
end
"Juango's own devices (any model registered with `register_otp_device!` is a device too)."
const OTPDevice = Union{TOTPDevice,HOTPDevice,StaticDevice,EmailDevice}
"The device types: Juango's four, then those of `register_otp_device!`."
const OTP_DEVICE_MODELS = Any[TOTPDevice, HOTPDevice, StaticDevice, EmailDevice]
Base.show(io::IO, d::OTPDevice) = print(io, d.name, " (", modelmeta(typeof(d)).verbose_name, ")")

"""
    register_otp_device!(MyDevice)

Make a model of your own a device type (django-otp's `Device` subclasses): it needs `user` (a foreign key to the
user model), `name` and `confirmed` fields, and a method `Juango.otp_check!(d::MyDevice, token) -> Bool` that
checks a token (changing the device as needed; `verify_token!` saves it). The mixins are fields:

- django-otp's ThrottlingMixin: `throttling_failure_timestamp` (a nullable DateTimeField) and
  `throttling_failure_count` (a PositiveIntegerField); `Juango.otp_throttle_factor(d::MyDevice)` (default 1).
- TimestampMixin: `created_at` (`auto_now_add`) and `last_used_at`, set when a token is verified.
- SideChannelDevice: `token` and `valid_until`; then `generate_token!(d)` makes a token, and the default
  `otp_check!` checks it (your `generate_challenge!(d::MyDevice)` sends it, e.g. by SMS).
- CooldownMixin: `last_generated_timestamp`, with `Juango.otp_cooldown_duration(d::MyDevice)` seconds (default
  0: off) between challenges; `generate_is_allowed(d)` says whether one may be sent now.

A device with a `generate_challenge!` method of its own is interactive (`is_interactive`).
"""
function register_otp_device!(@nospecialize(M::Type))
    meta = modelmeta(M)
    for f in (:user, :name, :confirmed)
        findfield(meta, f) === nothing && throw(ArgumentError("An OTP device needs a `$f` field ($(nameof(M)) has none)"))
    end
    any(x -> x === M, OTP_DEVICE_MODELS) || push!(OTP_DEVICE_MODELS, M)
    M
end
"(whether a device has a field: its mixins)"
otp_has(d, f::Symbol) = findfield(modelmeta(typeof(d)), f) !== nothing
Base.show(io::IO, t::StaticToken) = print(io, t.token)

# --- the algorithms: HOTP (RFC 4226) and TOTP (RFC 6238) --------------------------------------------------------

"""
    hotp(key, counter; digits = 6) -> Int

RFC 4226's HMAC-based one-time password: the token for `counter` (bytes or a hex key).
"""
function hotp(key::AbstractVector{UInt8}, counter::Integer; digits::Integer = 6)
    msg = reverse(reinterpret(UInt8, [UInt64(counter)]))           # (the counter as 8 big-endian bytes)
    h = SHA.hmac_sha1(Vector{UInt8}(key), collect(msg))
    o = (h[end] & 0x0f) + 1
    code = (UInt32(h[o] & 0x7f) << 24) | (UInt32(h[o+1]) << 16) | (UInt32(h[o+2]) << 8) | UInt32(h[o+3])
    Int(code % UInt32(10)^digits)
end
hotp(key::AbstractString, counter::Integer; kw...) = hotp(hex2bytes(key), counter; kw...)

"The TOTP time step for Unix time `t`: `(t - t0) ÷ step + drift`."
totp_t(t::Real; step = 30, t0 = 0, drift = 0) = Int(fld(floor(Int, t) - t0, step)) + drift

"""
    totp(key; t = time(), step = 30, t0 = 0, digits = 6, drift = 0) -> Int

RFC 6238's time-based one-time password: the token an authenticator app shows at Unix time `t`.
"""
totp(key; t::Real = time(), step::Integer = 30, t0::Integer = 0, digits::Integer = 6, drift::Integer = 0) =
    hotp(key, totp_t(t; step = step, t0 = t0, drift = drift); digits = digits)

"`format_token(n, digits)`: a token as it's shown, with its leading zeros."
format_token(n::Integer, digits::Integer = 6) = lpad(string(n), digits, '0')

const B32 = collect("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
"RFC 4648 base 32 (without padding), as authenticator apps take a key."
function b32encode(bytes::AbstractVector{UInt8})
    io = IOBuffer()
    buf, bits = UInt32(0), 0
    for b in bytes
        buf = (buf << 8) | b; bits += 8
        while bits >= 5
            bits -= 5
            print(io, B32[((buf >> bits) & 0x1f) + 1])
        end
        buf &= (UInt32(1) << bits) - 1
    end
    bits > 0 && print(io, B32[((buf << (5 - bits)) & 0x1f) + 1])
    take_string!(io)
end

# --- throttling (django-otp's ThrottlingMixin) ---------------------------------------------------------------

otp_throttle_factor(::TOTPDevice) = otp_setting(:OTP_TOTP_THROTTLE_FACTOR)
otp_throttle_factor(::HOTPDevice) = otp_setting(:OTP_HOTP_THROTTLE_FACTOR)
otp_throttle_factor(::StaticDevice) = otp_setting(:OTP_STATIC_THROTTLE_FACTOR)
otp_throttle_factor(::EmailDevice) = otp_setting(:OTP_EMAIL_THROTTLE_FACTOR)
otp_throttle_factor(d) = 1
otp_now() = timezone_now()

"""
    verify_is_allowed(device) -> (allowed::Bool, reason)

Whether the device may check a token now: after `n` failures in a row, not for `factor × 2^(n-1)` seconds
from the last one. `reason` is `nothing` or `Dict(:reason => :n_failed_attempts, :failure_count => n, :locked_until => t)`.
"""
function verify_is_allowed(d)
    otp_has(d, :throttling_failure_count) || return (true, nothing)
    n, ts, f = d.throttling_failure_count, d.throttling_failure_timestamp, otp_throttle_factor(d)
    (n > 0 && ts !== nothing && f > 0) || return (true, nothing)
    until = ts + Millisecond(round(Int, 1000 * f * 2.0^(n - 1)))
    otp_now() < until ? (false, Dict(:reason => :n_failed_attempts, :failure_count => n, :locked_until => until)) : (true, nothing)
end
function throttle_increment!(d)
    otp_has(d, :throttling_failure_count) || return d
    d.throttling_failure_timestamp = otp_now()
    d.throttling_failure_count += 1
    save!(d; update_fields = [:throttling_failure_timestamp, :throttling_failure_count])
end
function throttle_reset!(d; commit = true)
    otp_has(d, :throttling_failure_count) || return d
    d.throttling_failure_timestamp = nothing
    d.throttling_failure_count = 0
    commit && save!(d; update_fields = [:throttling_failure_timestamp, :throttling_failure_count])
end
otp_parse_token(token) = token isa Integer ? Int(token) : (s = strip(string(token)); occursin(r"^\d{1,10}$", s) ? parse(Int, s) : nothing)

# --- checking tokens -----------------------------------------------------------------------------------------

"""
    verify_token!(device, token) -> Bool

Check a token against a device, as django-otp's `verify_token`: a TOTP token from the tolerated steps around
now (and later than the last one used, so none works twice; the device's drift follows the app's clock with
OTP_TOTP_SYNC), the next few HOTP counters, one of a static device's tokens (used up), or the code an email
device sent (before it expires). A throttled device refuses every token; a failure makes it wait longer.
"""
function verify_token!(d, token)
    d.id === nothing && return verify_token_here!(d, token)
    # (as django-otp's, with the device's row locked and read again: parallel guesses are each counted, and a code
    # works once although two requests bring it)
    atomic() do
        collect(select_for_update(filter(base_objects(typeof(d)); id = d.id)))
        refresh!(d)
        verify_token_here!(d, token)
    end
end
function verify_token_here!(d, token)
    verify_is_allowed(d)[1] || return false
    ok = otp_check!(d, token)
    ok ? throttle_reset!(d; commit = false) : throttle_increment!(d)
    if ok
        otp_has(d, :last_used_at) && (d.last_used_at = otp_now())                       # (TimestampMixin)
        otp_has(d, :last_generated_timestamp) && (d.last_generated_timestamp = nothing)  # (CooldownMixin: a new code may be sent)
        save!(d)
    end
    ok
end

function otp_check!(d::TOTPDevice, token)
    n = otp_parse_token(token)
    n === nothing && return false
    key = hex2bytes(d.key)
    t = time()
    for off in -Int(d.tolerance):Int(d.tolerance)
        drift = Int(d.drift) + off
        st = totp_t(t; step = Int(d.step), t0 = Int(d.t0), drift = drift)
        st > d.last_t || continue
        if hotp(key, st; digits = Int(d.digits)) == n
            d.last_t = st
            otp_setting(:OTP_TOTP_SYNC) === true && (d.drift = drift)
            return true
        end
    end
    false
end
function otp_check!(d::HOTPDevice, token)
    n = otp_parse_token(token)
    n === nothing && return false
    key = hex2bytes(d.key)
    for c in d.counter:(d.counter + d.tolerance)
        if hotp(key, c; digits = Int(d.digits)) == n
            d.counter = c + 1
            return true
        end
    end
    false
end
function otp_check!(d::StaticDevice, token)
    t = strip(string(token))
    isempty(t) && return false
    row = first(filter(StaticToken; device = d, token = t))
    row === nothing && return false
    delete!(row)
    true
end
"A device type's token check (`verify_token!` calls it): side-channel devices (`token`, `valid_until`) check the code they sent; others refuse."
otp_check!(d, token) = otp_has(d, :token) && otp_has(d, :valid_until) ? side_channel_check!(d, token) : false
otp_check!(d::EmailDevice, token) = side_channel_check!(d, token)
"(django-otp's SideChannelDevice.verify_token: the code sent, before it expires; then it's used up)"
function side_channel_check!(d, token)
    t = strip(string(token))
    (d.token === nothing || isempty(t) || d.valid_until === nothing) && return false
    ok = consteq(t, string(d.token)) && otp_now() < d.valid_until
    ok && (d.token = nothing; d.valid_until = nothing)
    ok
end
"""
    generate_token!(device; length = 6, valid_secs = 300, commit = true)

django-otp's `SideChannelDevice.generate_token`: a random code of `length` digits in the device's `token`, valid
for `valid_secs` seconds (`valid_until`); saved unless `commit = false`.
"""
function generate_token!(d; length::Integer = 6, valid_secs::Real = 300, commit::Bool = true)
    d.token = format_token(rand(SECURE_RNG, 0:(10^length - 1)), length)
    d.valid_until = otp_now() + Millisecond(round(Int, 1000 * valid_secs))
    commit && save!(d)
    d
end

"The seconds between two challenges of a device with a cooldown (CooldownMixin's `get_cooldown_duration`; 0: none)."
otp_cooldown_duration(d) = 0
otp_cooldown_duration(::EmailDevice) = otp_setting(:OTP_EMAIL_COOLDOWN_DURATION)
"""
    generate_is_allowed(device) -> (allowed::Bool, reason)

Whether the device may send a token now (django-otp's): a device with a cooldown (`last_generated_timestamp`)
refuses until `otp_cooldown_duration` seconds after the last one; `reason` is then
`Dict(:reason => :cooldown_duration_pending, :next_generation_at => t)`.
"""
function generate_is_allowed(d)
    otp_has(d, :last_generated_timestamp) || return (true, nothing)
    ts, dur = d.last_generated_timestamp, otp_cooldown_duration(d)
    (ts === nothing || dur <= 0) && return (true, nothing)
    next = ts + Millisecond(round(Int, 1000 * dur))
    otp_now() > next ? (true, nothing) : (false, Dict(:reason => :cooldown_duration_pending, :next_generation_at => next))
end

"""
    generate_challenge!(device) -> message or nothing

Make the device send a token, for the devices that do (EmailDevice: a 6-digit code by email, valid for
OTP_EMAIL_TOKEN_VALIDITY seconds); the message says what happened. Others return `nothing`.
"""
generate_challenge!(d) = nothing
"""
EmailDevice's challenge (django-otp's): unless a code was sent less than OTP_EMAIL_COOLDOWN_DURATION seconds ago
(60; 0 for none), a new code by email: OTP_EMAIL_SUBJECT (`{token}` in it is the code), the body from
OTP_EMAIL_BODY_TEMPLATE (a template string) or OTP_EMAIL_BODY_TEMPLATE_PATH, and an HTML part from
OTP_EMAIL_BODY_HTML_TEMPLATE or OTP_EMAIL_BODY_HTML_TEMPLATE_PATH when set. `extra_context` adds to the
templates' context (`token`, `device`, `user`).
"""
function generate_challenge!(d::EmailDevice; extra_context = nothing)
    allowed, why = generate_is_allowed(d)
    if !allowed
        why !== nothing && why[:reason] === :cooldown_duration_pending &&
            return interpolate(gettext("Token generation cooldown period has not expired yet. Next generation allowed %(time)s."),
                               Dict("time" => naturaltime(why[:next_generation_at])))
        return gettext("Token generation is not allowed at this time")
    end
    d.last_generated_timestamp = otp_now()
    generate_token!(d; valid_secs = otp_setting(:OTP_EMAIL_TOKEN_VALIDITY))
    ctx = Dict{String,Any}("token" => d.token, "device" => d, "user" => d.user)
    extra_context === nothing || for (k, v) in pairs(extra_context); ctx[string(k)] = v; end
    tpl = otp_setting(:OTP_EMAIL_BODY_TEMPLATE)
    body = tpl === nothing ? render_to_string(otp_setting(:OTP_EMAIL_BODY_TEMPLATE_PATH), ctx) : render(Template(string(tpl)), ctx)
    htpl, hpath = otp_setting(:OTP_EMAIL_BODY_HTML_TEMPLATE), otp_setting(:OTP_EMAIL_BODY_HTML_TEMPLATE_PATH)
    html = htpl !== nothing ? render(Template(string(htpl)), ctx) : hpath !== nothing ? render_to_string(string(hpath), ctx) : nothing
    subject = replace(string(otp_setting(:OTP_EMAIL_SUBJECT)), "{token}" => d.token)
    send_mail(subject, body, otp_setting(:OTP_EMAIL_SENDER), [something(d.email, d.user.email)]; html_message = html)
    gettext("sent by email")
end
"Whether a device sends tokens (`generate_challenge!`) rather than showing them: one with a `generate_challenge!` method of its own."
is_interactive(d) = which(generate_challenge!, Tuple{typeof(d)}) !== which(generate_challenge!, Tuple{Any})

"""
    config_url(device) -> String

The `otpauth://` URL an authenticator app takes (usually as a QR code) for a TOTP or HOTP device: the key in
base 32, the digits, the period or counter, and OTP_TOTP_ISSUER (OTP_HOTP_ISSUER), a string or a function of
the device, as the label's prefix.
"""
function config_url(d::Union{TOTPDevice,HOTPDevice})
    totp = d isa TOTPDevice
    u = d.user
    label = string(get_username(u))
    iss = otp_setting(totp ? :OTP_TOTP_ISSUER : :OTP_HOTP_ISSUER)
    iss isa Function && (iss = iss(d))
    q = ["secret" => b32encode(hex2bytes(d.key)), "algorithm" => "SHA1", "digits" => string(d.digits)]
    push!(q, totp ? "period" => string(d.step) : "counter" => string(d.counter))
    if iss !== nothing
        iss = replace(string(iss), ":" => "")
        label = iss * ":" * label
        push!(q, "issuer" => iss)
    end
    img = otp_setting(totp ? :OTP_TOTP_IMAGE : :OTP_HOTP_IMAGE)
    img isa Function && (img = img(d))
    tail = img === nothing || isempty(string(img)) ? "" : "&image=" * replace(urlquote(string(img)), "%3A" => ":", "%2F" => "/")
    string("otpauth://", totp ? "totp" : "hotp", "/", urlquote(label), "?", join((k * "=" * urlquote(v) for (k, v) in q), "&"), tail)
end

# --- a user's devices ----------------------------------------------------------------------------------------

"`devices_for_user(user; confirmed = true)`: the user's devices of every kind (`confirmed = nothing`: confirmed or not)."
function devices_for_user(u; confirmed = true)
    (u === nothing || !is_authenticated(u)) && return Any[]
    out = Any[]
    for M in OTP_DEVICE_MODELS
        qs = filter(M; user = u)
        confirmed === nothing || (qs = filter(qs; confirmed = confirmed))
        append!(out, collect(order_by(qs, "id")))
    end
    out
end
"`user_has_device(user; confirmed = true)`: whether the user has any device."
user_has_device(u; confirmed = true) = (u !== nothing && is_authenticated(u)) &&
    any(M -> (qs = filter(M; user = u); exists(confirmed === nothing ? qs : filter(qs; confirmed = confirmed))), OTP_DEVICE_MODELS)

"""
    match_token(user, token) -> device or nothing

The first of the user's confirmed devices that accepts the token (django-otp's `match_token`).
"""
function match_token(u, token)
    for d in devices_for_user(u)
        verify_token!(d, token) && return d
    end
    nothing
end

"A device's persistent id, as django-otp's: `\"otp.totpdevice/1\"` (`\"<app label>.<model>/<id>\"`)."
persistent_id(d) = string(modelmeta(typeof(d)).app, ".", lowercase(string(nameof(typeof(d)))), "/", d.id)
"The device a persistent id names, or `nothing` (`for_verify`: only a confirmed one)."
function device_from_persistent_id(pid; for_verify = false)
    m = match(r"^(\w+)\.(\w+)/(\d+)$", string(pid))
    m === nothing && return nothing
    i = findfirst(M -> modelmeta(M).app == m.captures[1] && lowercase(string(nameof(M))) == m.captures[2], OTP_DEVICE_MODELS)
    i === nothing && return nothing
    qs = filter(OTP_DEVICE_MODELS[i]; id = parse(Int, m.captures[3]))
    for_verify && (qs = filter(qs; confirmed = true))
    first(qs)
end

# --- the request: logging in with a device ---------------------------------------------------------------------

const OTP_SESSION_KEY = "otp_device_id"

"""
    otp_login!(req, device)

Record that the request's user verified a token with `device`: in the session, so `is_verified(req)` holds
until they log out (django-otp's `login`).
"""
function otp_login!(req::Request, d)
    req.session isa Session || error("otp_login! requires SessionMiddleware")
    req.session[OTP_SESSION_KEY] = persistent_id(d)
    req.meta[:otp_device] = d
    d
end

"The device the request's user verified a token with in this session (the user's own, still confirmed), or `nothing`."
function otp_device(req::Request)
    haskey(req.meta, :otp_device) && return req.meta[:otp_device]
    d = nothing
    u = req.user
    if u !== nothing && is_authenticated(u) && req.session isa Session
        pid = get(req.session, OTP_SESSION_KEY, nothing)
        d = pid === nothing ? nothing : device_from_persistent_id(pid; for_verify = true)
        d !== nothing && d.user_id != u.id && (d = nothing)
    end
    req.meta[:otp_device] = d
end
"Whether the request's user logged in with a second factor (django-otp's `user.is_verified()`)."
is_verified(req::Request) = otp_device(req) !== nothing

"""
`OTPMiddleware`: after AuthenticationMiddleware, it looks up the device the session's user verified a token
with, for `otp_device(req)` and `is_verified(req)` (which also work without it, looking it up when first asked).
"""
OTPMiddleware(get_response) = function (req::Request)
    otp_device(req)
    get_response(req)
end

"""
    otp_required(view; login_url = OTP_LOGIN_URL, redirect_field_name = "next", if_configured = false)

Let a request through only when `is_verified(req)`; others go to the OTP login page (OTP_LOGIN_URL, else
LOGIN_URL). With `if_configured`, a logged-in user without any confirmed device gets through too.
"""
function otp_required(view; login_url = nothing, redirect_field_name = "next", if_configured = false)
    w = function (req; kw...)
        ok = is_verified(req) || (if_configured && is_authenticated(req.user) && !user_has_device(req.user))
        ok || return redirect_to_login(req, something(login_url, otp_setting(:OTP_LOGIN_URL), settings.LOGIN_URL); redirect_field_name = redirect_field_name)
        view(req; kw...)
    end
    propagate_flags!(w, view)
end

# --- the forms -----------------------------------------------------------------------------------------------

@form OTPAuthenticationForm begin
    username = CharField(max_length = 150)
    password = CharField(widget = :password, max_length = 4096, strip = false)
    # (the user's devices to choose from once the password is right: `otp_device_choices`, set by the form itself)
    otp_device = CharField(max_length = 64, blank = true, verbose_name = "OTP Device", widget = Select())
    otp_token = CharField(max_length = 16, blank = true, verbose_name = "OTP Token", widget = TextInput(Dict("autocomplete" => "off")))
end
@form OTPTokenForm begin
    otp_device = ChoiceField(choices = otp_request_device_choices, verbose_name = "OTP Device")
    otp_token = CharField(max_length = 16, blank = true, verbose_name = "OTP Token", widget = TextInput(Dict("autocomplete" => "off")))
end

"""
    OTPTokenForm(user, data = nothing; kw...)

The token form for a user already logged in with a password (django-otp's `OTPTokenForm(user, request, data)`):
`otp_device` is a choice of the user's devices (required), `otp_token` the token. Without a user
(`OTPTokenForm(data)`), the request's user is taken while it's validated (`with_auth_request`).
"""
function OTPTokenForm(u::AbstractBaseUser, data = nothing; kw...)
    f = OTPTokenForm(data; instance = u, kw...)
    otp_field(f, :otp_device).choices = () -> otp_device_choices(u)
    f
end

"""
    otp_device_choices(user)

The `otp_device` choices for a user: each confirmed device's persistent id and name, after an empty choice unless
there's exactly one device (django-otp's `device_choices`, so an untouched select picks no device of several).
"""
function otp_device_choices(u)
    cs = Any[persistent_id(d) => string(d.name) for d in devices_for_user(u)]
    length(cs) == 1 || pushfirst!(cs, "" => get_blank_choice_label())
    cs
end
"(`OTPTokenForm(data)`: the devices of the request's user while it's validated or rendered.)"
function otp_request_device_choices()
    req = AUTH_FORM_REQUEST[]
    u = req === nothing ? nothing : req.user
    u === nothing || !is_authenticated(u) ? Any[] : otp_device_choices(u)
end
otp_field(f::Form, name::Symbol) = f.fields[findfirst(x -> x.name === name, f.fields)]

"""
OTPAuthenticationForm checks the username and password as AuthenticationForm does, then the token against the
device chosen in `otp_device` (a persistent id; one of the user's confirmed devices), as django-otp's: a token
with no device chosen is refused ("Please select a device."), so a login never counts as a failure against the
user's other devices. A POST with `otp_challenge` (the "Get OTP Challenge" button) asks the chosen device to send
a token instead. While the token is still wanted, the form offers the user's devices (`otp_device` a select) and
keeps the password in its input. A valid form's LoginView logs the user in and records the device (`otp_login!`).
"""
function clean_form(f::Form, ::Val{:OTPAuthenticationForm})
    clean_form(f, Val(:AuthenticationForm))
    u = get(f.cleaned_data, :_user, nothing)
    u === nothing || otp_clean!(f, u)
end
"OTPTokenForm checks a token for the user it was made for (`OTPTokenForm(user, data)`), else the request's (`with_auth_request(() -> is_valid(form), req)`), as OTPAuthenticationForm does."
function clean_form(f::Form, ::Val{:OTPTokenForm})
    u = f.instance
    if !(u isa AbstractBaseUser)
        req = AUTH_FORM_REQUEST[]
        u = req === nothing ? nothing : req.user
    end
    (u === nothing || !is_authenticated(u)) && return add_error!(f, nothing, gettext("You must be logged in."))
    f.cleaned_data[:_user] = u
    otp_clean!(f, u)
end

function otp_clean!(f::Form, u)
    dev = otp_chosen_device(f, u)
    token = strip(string(something(get(f.cleaned_data, :otp_token, ""), "")))
    ok = false
    try
        if f.data !== nothing && !isempty(string(get(f.data, "otp_challenge", "")))
            otp_handle_challenge!(f, dev)
        elseif !isempty(token)
            ok = otp_verify!(f, u, token, dev)
        else
            otp_fail!(f, gettext("Please enter your OTP token."))
        end
    finally
        ok || otp_update_form!(f, u)
    end
    nothing
end
# (SECURITY, as django-otp's _chosen_device: the field isn't checked against the user's devices before they're
# known, so a device that isn't the user's own, confirmed, is no device)
function otp_chosen_device(f::Form, u)
    pid = strip(string(something(get(f.cleaned_data, :otp_device, ""), "")))
    isempty(pid) && return nothing
    d = device_from_persistent_id(pid; for_verify = true)
    d === nothing || d.user_id != u.id ? nothing : d
end
function otp_handle_challenge!(f::Form, dev)
    msg = try
        dev === nothing ? nothing : generate_challenge!(dev)
    catch e
        return otp_fail!(f, interpolate(gettext("Error generating challenge: %(error)s"), Dict("error" => sprint(showerror, e))))
    end
    otp_fail!(f, msg === nothing ? gettext("The selected OTP device is not interactive") :
                 interpolate(gettext("OTP Challenge: %(message)s"), Dict("message" => msg)))
end
function otp_verify!(f::Form, u, token, dev)
    # (no guessing among the user's devices: a failure would count against each device that didn't match, django-otp #186)
    dev === nothing && return (otp_fail!(f, gettext("Please select a device.")); false)
    allowed, why = verify_is_allowed(dev)
    allowed || return (otp_fail!(f, otp_throttled_message(why)); false)
    verify_token!(dev, token) || return (otp_token_failed!(f, u); false)
    f.cleaned_data[:_otp_device] = dev
    f.cleaned_data[:_after_login] = req -> otp_login!(req, dev)
    true
end
# (as django-otp's _update_form: the user's devices to choose from, and the password kept for the next submission)
function otp_update_form!(f::Form, u)
    for fld in f.fields
        if fld.name === :otp_device && fld.kind === :char
            fld.widget = Select(; choices = otp_device_choices(u))
        elseif fld.name === :password
            fld.widget = PasswordInput(; render_value = true)
        end
    end
end
"""
`otp_verification_failed`: a token didn't verify in an OTP form (sender: the form's name, `:OTPAuthenticationForm`
or `:OTPTokenForm`; `user`), as django-otp's signal: connect a receiver to log it or to alert someone.
"""
const otp_verification_failed = Signal("otp_verification_failed")
function otp_token_failed!(f::Form, u)
    has_receivers(otp_verification_failed, Symbol(f.name)) && send(otp_verification_failed, Symbol(f.name); user = u)
    otp_fail!(f, gettext("Invalid token. Please make sure you have entered it correctly."))
end
otp_fail!(f::Form, msg) = add_error!(f, nothing, msg)     # (the form is invalid; `get_user` still says who, for the admin's message)
function otp_throttled_message(why)
    why isa AbstractDict && get(why, :reason, nothing) === :n_failed_attempts &&
        return interpolate(ngettext("Verification temporarily disabled because of %(failure_count)d failed attempt, please try again soon.",
                                    "Verification temporarily disabled because of %(failure_count)d failed attempts, please try again soon.",
                                    why[:failure_count]), Dict("failure_count" => why[:failure_count]))
    why isa AbstractDict && haskey(why, :error_message) && return string(why[:error_message])
    gettext("Verification of the token is currently disabled")
end

"""
    OTPLoginView(; template = "registration/login.html", kw...)

django-otp's LoginView: OTPAuthenticationForm (username, password, device and token) for an anonymous user or one
already verified, and OTPTokenForm (device and token: `OTPTokenForm(req.user, data)`) for one logged in without a
second factor; either way the device is then recorded. Takes LoginView's keywords. The template shows the form; a
submit button named `otp_challenge` asks the chosen device for a token (the built-in templates have one once the
user is known: `form.get_user`).
"""
function OTPLoginView(; kw...)
    anon = LoginView(; form_class = OTPAuthenticationForm, kw...)
    function known(req; k...)
        u = req.user
        LoginView(; form_class = data -> u isa AbstractBaseUser ? OTPTokenForm(u, data) : OTPTokenForm(data), kw...)(req; k...)
    end
    # (Django's LoginView is sensitive_post_parameters(): the password and the token stay out of error reports)
    sensitive_post_parameters(login_not_required(name_view!((req::Request; k...) ->
        is_authenticated(req.user) && !is_verified(req) ? known(req; k...) : anon(req; k...), "OTPLoginView")))
end

"""
    otp_admin!(site = Admin.site)

Make an admin site want a second factor, as django-otp's OTPAdminSite: only verified staff get in, and its
login page (`otp/admin/login.html`, unless the site has a login template of its own) asks for the device and the
token once the password is right, with a "Get OTP Challenge" button (OTPAuthenticationForm).
"""
function otp_admin!(site = Admin.site)
    prev = site.has_permission
    site.has_permission = req -> (prev === nothing ? user_is_staff(req.user) : prev(req)) && is_verified(req)
    site.login_form = OTPAuthenticationForm
    haskey(site.templates, :login) || (site.templates[:login] = "otp/admin/login.html")
    site
end

"`add_static_token!(user; token = nothing, device_name = \"backup\")`: a backup token for the user (random unless given), on their static device of that name."
function add_static_token!(u; token = nothing, device_name = "backup")
    require_app("otp", "add_static_token!")
    d = first(get_or_create(StaticDevice; user = u, name = device_name))
    t = something(token, random_token())
    create(StaticToken; device = d, token = t)
    t
end
"`random_token(n = 8)`: a random static token: lower-case base 32, as django-otp's `StaticToken.random_token`."
random_token(n::Integer = 8) = lowercase(String(rand(SECURE_RNG, B32, n)))

# --- QR codes for the authenticator apps (django-otp's TOTP/HOTP admin config and qrcode pages) ---

"""
    otp_qrcode_svg(device; scale = 4) -> String

The QR code of a TOTP or HOTP device's `config_url`, as an SVG image (pure Julia: `qr_svg`), for an
authenticator app to scan: put it on your own setup page (`HttpResponse(otp_qrcode_svg(d); content_type =
"image/svg+xml")`, or inline). The admin's device list links to a page with it (unless OTP_ADMIN_HIDE_SENSITIVE_DATA).
"""
otp_qrcode_svg(d::Union{TOTPDevice,HOTPDevice}; scale::Integer = 4) = qr_svg(config_url(d); scale = scale)
function otp_admin_device(req, M, id)
    otp_setting(:OTP_ADMIN_HIDE_SENSITIVE_DATA) === true && throw(PermissionDenied())
    ma = Admin.get_model_admin(M)
    d = Admin.admin_object(ma, req, id)
    Admin.can_view(req, ma, d) || throw(PermissionDenied())
    d
end
function otp_admin_config_view(req, M, id)
    d = otp_admin_device(req, M, id)
    ctx = Admin.base_context(req, string(d))
    merge!(ctx, Dict{String,Any}("device" => d, "config_url" => config_url(d), "qrcode_svg" => SafeString(otp_qrcode_svg(d))))
    render(req, "otp/admin/config.html", ctx)
end
otp_admin_qrcode_view(req, M, id) = HttpResponse(otp_qrcode_svg(otp_admin_device(req, M, id)); content_type = "image/svg+xml")

const OTP_APP = App("otp"; name = "juango.otp", verbose_name = "OTP", requires = ["auth"], settings = OTP_SETTINGS, ready = function ()
    if is_installed("admin")
        hide = otp_setting(:OTP_ADMIN_HIDE_SENSITIVE_DATA) === true
        for M in (TOTPDevice, HOTPDevice)
            slug = lowercase(string(nameof(M)))
            qr = Admin.display(d -> SafeString("<a href=\"" * escape_html(Admin.admin_pk(d)) * "/config/\">qrcode</a>"); description = "QR Code")
            Admin.is_registered(M) || Admin.register!(M; list_display = hide ? Any[:user, :name, :created_at, :last_used_at, :confirmed] :
                                                                           Any[:user, :name, :created_at, :last_used_at, :confirmed, qr],
                                                      list_filter = [:created_at, :last_used_at, :confirmed],
                                                      search_fields = [:name, :user__username], exclude = hide ? [:key] : Symbol[],
                                                      urls = [path("<str:id>/config/", (req; id) -> otp_admin_config_view(req, M, id); name = "otp_$(slug)_config"),
                                                              path("<str:id>/qrcode/", (req; id) -> otp_admin_qrcode_view(req, M, id); name = "otp_$(slug)_qrcode")])
        end
        Admin.is_registered(StaticDevice) || Admin.register!(StaticDevice; list_display = [:user, :name, :confirmed],
                                                             search_fields = [:name, :user__username],
                                                             inlines = [Admin.TabularInline(StaticToken; extra = 0)])
        Admin.is_registered(EmailDevice) || Admin.register!(EmailDevice; list_display = [:user, :name, :confirmed],
                                                            search_fields = [:name, :user__username], exclude = [:token, :valid_until])
    end
    register_command!("addstatictoken"; help = "Adds a single static OTP token to the given user. The token will be added to an arbitrary static device attached to the user, creating one if necessary.",
                      arguments = [arg("username"), arg("-t", "--token"; help = "The token to add. If omitted, one will be randomly generated.")]) do opts
        U = get_user_model()
        u = first(filter(U; Dict(Symbol(username_field(U)) => opts.username)...))
        u === nothing && throw(CommandError("User \"$(opts.username)\" does not exist."))
        println(cmd_stdout(), add_static_token!(u; token = opts.token))
    end
end)
