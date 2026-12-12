# The settings' app, "cmssettings" (Wagtail's wagtail.contrib.settings): the site permissions' table and migrations
# (settings/migrations/), and the editor's Settings menu.

function cms_settings_ready()
    any(f -> f === settings_menu, get_hooks("register_admin_menu_item")) || register_hook!(settings_menu, "register_admin_menu_item")
    nothing
end

"JuangoCMS's settings app (Wagtail's wagtail.contrib.settings): install it as \"cmssettings\" next to \"cms\"."
const CMS_SETTINGS_APP = App("cmssettings"; name = "juangocms.settings", verbose_name = "Settings", path = @__DIR__,
                             requires = ["cms"], ready = cms_settings_ready)

"Run from JuangoCMS's `__init__`: the site permissions' table only counts while the app is installed."
function init_settings!()
    push!(Juango.INSTALL_GATED_LABELS, "cmssettings")
    nothing
end
