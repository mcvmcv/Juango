# The redirects' app, "cmsredirects" (Wagtail's wagtailredirects): its table and migrations (redirects/migrations/),
# the receivers that add redirects when pages move, the `import_redirects` command and the editor's menu item.

function cms_redirects_ready()
    Juango.connect!(page_slug_changed, autocreate_redirects_on_slug_change; dispatch_uid = "cmsredirects_slug_changed")
    Juango.connect!(page_moved, autocreate_redirects_on_page_move; dispatch_uid = "cmsredirects_page_moved")
    register_import_redirects_command!()
    any(f -> f === redirects_menu_item, get_hooks("register_admin_menu_item")) || register_hook!(redirects_menu_item, "register_admin_menu_item")
    nothing
end

"JuangoCMS's redirects app (Wagtail's wagtail.contrib.redirects): install it as \"cmsredirects\" next to \"cms\"."
const CMS_REDIRECTS_APP = App("cmsredirects"; name = "juangocms.redirects", verbose_name = "Redirects", path = @__DIR__,
                              requires = ["cms"], ready = cms_redirects_ready,
                              settings = Dict(:WAGTAILREDIRECTS_AUTO_CREATE => true, :WAGTAIL_REDIRECTS_FILE_STORAGE => "tmp_file"))

"Run from JuangoCMS's `__init__`: RedirectMiddleware needs the app (the settings check says so)."
function init_redirects!()
    push!(Juango.INSTALL_GATED_LABELS, "cmsredirects")       # (no table, no cascade from pages, until installed)
    any(p -> p.first === RedirectMiddleware, Juango.MIDDLEWARE_APPS) || push!(Juango.MIDDLEWARE_APPS, RedirectMiddleware => "cmsredirects")
    nothing
end
