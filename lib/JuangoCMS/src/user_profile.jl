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

"""
The URL of a user's profile picture (Wagtail's `avatar_url`, without Gravatar): their profile's avatar, else nothing.
"""
function user_avatar_url(user)
    user === nothing && return nothing
    p = first(filter(objects(UserProfile); user_id = user.pk))
    (p === nothing || isempty(p.avatar)) ? nothing : p.avatar.url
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
