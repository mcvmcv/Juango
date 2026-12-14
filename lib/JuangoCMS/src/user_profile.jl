# Users' profiles (Wagtail's wagtail.users.models.UserProfile): their notification preferences (used by the workflow and
# comment emails: `notification_enabled`), the admin's language and time zone, theme, density, contrast and keyboard
# shortcuts, and the dismissibles (what they've dismissed in the admin). One per user, made when first wanted
# (`get_user_profile(user)`, Wagtail's `UserProfile.get_for_user`). The account page (admin/account.jl) edits it.

const PROFILE_THEME_CHOICES = ["system" => "System default", "light" => "Light", "dark" => "Dark"]
const PROFILE_CONTRAST_CHOICES = ["system" => "System default", "more_contrast" => "More contrast"]
const PROFILE_DENSITY_CHOICES = ["default" => "Default", "snug" => "Snug"]

"Where a profile picture goes (Wagtail's upload_avatar_to): `avatar_images/avatar_<uuid>_<name><ext>`."
function avatar_upload_to(obj, filename)
    base, ext = splitext(basename(filename))
    "avatar_images/avatar_" * string(uuid4()) * "_" * base * ext
end

"A user's admin preferences (Wagtail's UserProfile)."
@model struct UserProfile
    user = Juango.OneToOneField(:__user_model__; on_delete = :CASCADE, related_name = :cms_userprofile)
    submitted_notifications = BooleanField(default = true, verbose_name = "submitted notifications",
                                           help_text = "Receive notification when a page is submitted for moderation")
    approved_notifications = BooleanField(default = true, verbose_name = "approved notifications",
                                          help_text = "Receive notification when your page edit is approved")
    rejected_notifications = BooleanField(default = true, verbose_name = "rejected notifications",
                                          help_text = "Receive notification when your page edit is rejected")
    updated_comments_notifications = BooleanField(default = true, verbose_name = "updated comments notifications",
        help_text = "Receive notification when comments have been created, resolved, or deleted on a page that you have subscribed to receive comment notifications on")
    preferred_language = CharField(max_length = 10, default = "", blank = true, verbose_name = "preferred language",
                                   help_text = "Select language for the admin")
    current_time_zone = CharField(max_length = 40, default = "", blank = true, verbose_name = "current time zone",
                                  help_text = "Select your current time zone")
    dismissibles = JSONField(default = Dict, blank = true)
    theme = CharField(max_length = 40, default = "system", choices = PROFILE_THEME_CHOICES, verbose_name = "admin theme")
    contrast = CharField(max_length = 40, default = "system", choices = PROFILE_CONTRAST_CHOICES, verbose_name = "contrast")
    density = CharField(max_length = 40, default = "default", choices = PROFILE_DENSITY_CHOICES, verbose_name = "density")
    keyboard_shortcuts = BooleanField(default = true, verbose_name = "Keyboard shortcuts",
                                      help_text = "Enable custom keyboard shortcuts specific to Wagtail.")
    avatar = Juango.ImageField(verbose_name = "profile picture", upload_to = avatar_upload_to, blank = true)
    Meta(table = "cms_userprofile", app_label = "cms", verbose_name = "user profile", verbose_name_plural = "user profiles")
end
Base.show(io::IO, p::UserProfile) = print(io, p.user)

"`get_user_profile(user)`: the user's profile, made (with the defaults) if they have none (Wagtail's `UserProfile.get_for_user`)."
function get_user_profile(user)
    p = first(filter(objects(UserProfile); user_id = user.pk))
    p === nothing ? create(UserProfile; user_id = user.pk) : p
end

"The picture of a user without one (Wagtail's wagtailadmin/images/default-user-avatar.png), a static file of the CMS app."
const DEFAULT_AVATAR_STATIC = "juangocms/images/default-user-avatar.png"

"""
    user_avatar_url(user; size = 50, gravatar_only = false) -> String

The URL of a user's profile picture (Wagtail's `avatar_url`): the first URL of the `get_avatar_url` hooks (`(user, size) ->
url or nothing`), else their profile's avatar (unless `gravatar_only`), else their Gravatar (`get_gravatar_url`), else the
default picture (Wagtail's default-user-avatar.png, a static file of the CMS app).
"""
function user_avatar_url(user; size::Integer = 50, gravatar_only::Bool = false)
    for h in get_hooks("get_avatar_url")
        url = h(user, size)
        url === nothing || isempty(url) || return url
    end
    if user !== nothing && !gravatar_only
        p = first(filter(objects(UserProfile); user_id = user.pk))
        (p === nothing || isempty(p.avatar)) || return p.avatar.url
    end
    email = user !== nothing && hasproperty(user, :email) ? user.email : nothing
    something(get_gravatar_url(email; size = size), Juango.static_url(DEFAULT_AVATAR_STATIC))
end

"""
    get_gravatar_url(email; size = 50, default_params = ["d" => "mp"])

A Gravatar URL for an email (Wagtail's `get_gravatar_url`; only the URL: nothing is fetched): the provider
(WAGTAIL_GRAVATAR_PROVIDER_URL, `//www.gravatar.com/avatar` by default; `nothing` for none) with the email's MD5, the
`default_params` (overridden by the provider URL's own query parameters) and `s`, twice `size` (for retina screens). Nothing
without an email or a provider.
"""
function get_gravatar_url(email; size::Integer = 50, default_params = ["d" => "mp"])
    provider = get(Juango.settings, :WAGTAIL_GRAVATAR_PROVIDER_URL, "//www.gravatar.com/avatar")
    (email === nothing || isempty(email) || provider === nothing) && return nothing
    base, query = occursin('?', provider) ? split(provider, '?'; limit = 2) : (provider, "")
    params = Pair{String,Vector{String}}[string(k) => [string(v)] for (k, v) in default_params]
    qparams = Pair{String,Vector{String}}[]          # (the provider's: Python's parse_qs, which drops blank values)
    for part in split(query, '&'; keepempty = false)
        occursin('=', part) || continue
        k, v = (Juango.URIs.unescapeuri(replace(x, '+' => ' ')) for x in split(part, '='; limit = 2))
        isempty(v) && continue
        i = findfirst(p -> p.first == k, qparams)
        i === nothing ? push!(qparams, k => [v]) : push!(qparams[i].second, v)
    end
    for (k, vs) in qparams                          # (a dict's update: an existing key keeps its place)
        i = findfirst(p -> p.first == k, params)
        i === nothing ? push!(params, k => vs) : (params[i] = k => vs)
    end
    filter!(p -> p.first != "s", params)
    push!(params, "s" => [string(2 * Int(size))])
    hash = Juango.md5_hex(Vector{UInt8}(codeunits(lowercase(email))))
    q = join((Juango.URIs.escapeuri(k) * "=" * Juango.URIs.escapeuri(v) for (k, vs) in params for v in vs), "&")
    rstrip(base, '/') * "/" * hash * "?" * q
end

"""
The languages the admin offers (Wagtail's `get_available_admin_languages`): WAGTAILADMIN_PERMITTED_LANGUAGES, else
LANGUAGES (Wagtail's own list is the languages it's translated into).
"""
available_admin_languages() =
    Any[(string(c), string(n)) for (c, n) in something(get(Juango.settings, :WAGTAILADMIN_PERMITTED_LANGUAGES, nothing), Juango.settings.LANGUAGES)]
"The time zones users may choose (Wagtail's `get_available_admin_time_zones`): WAGTAIL_USER_TIME_ZONES, else all; none without USE_TZ."
function available_admin_time_zones()
    Juango.settings.USE_TZ || return String[]
    zs = get(Juango.settings, :WAGTAIL_USER_TIME_ZONES, nothing)
    zs === nothing ? sort!(String[string(z) for z in Juango.TimeZones.timezone_names()]) : String[string(z) for z in zs]
end

"The profile's admin language (Wagtail's `get_preferred_language`): its own, else the current one if the admin offers it, else LANGUAGE_CODE."
function preferred_language(p::UserProfile)
    isempty(p.preferred_language) || return p.preferred_language
    lang = Juango.get_language()
    any(l -> l[1] == lang, available_admin_languages()) ? lang : string(Juango.settings.LANGUAGE_CODE)
end
"The profile's time zone (Wagtail's `get_current_time_zone`): its own, else TIME_ZONE."
profile_time_zone(p::UserProfile) = isempty(p.current_time_zone) ? string(Juango.settings.TIME_ZONE) : p.current_time_zone
