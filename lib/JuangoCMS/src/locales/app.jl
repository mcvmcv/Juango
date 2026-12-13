# The locales' app, "cmslocales" (Wagtail's wagtail.locales): the editor's locales admin and its menu item. (The Locale
# model is the cms app's.)

"The locales' permissions for the group editor (Wagtail's `register_locales_permissions`): add, change and delete."
locale_permissions() = filter(objects(Juango.Permission); content_type = get_for_model(Locale),
                              codename__in = ["add_locale", "change_locale", "delete_locale"])

function cms_locales_ready()
    any(f -> f === locales_menu_item, get_hooks("register_admin_menu_item")) || register_hook!(locales_menu_item, "register_admin_menu_item"; order = 603)
    any(f -> f === locale_permissions, get_hooks("register_permissions")) || register_hook!(locale_permissions, "register_permissions")
    nothing
end

"JuangoCMS's locales app (Wagtail's wagtail.locales): install it as \"cmslocales\" next to \"cms\"."
const CMS_LOCALES_APP = App("cmslocales"; name = "juangocms.locales", verbose_name = "Locales", path = @__DIR__,
                            requires = ["cms"], ready = cms_locales_ready)
