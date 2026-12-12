# The forms' app, "cmsforms" (Wagtail's wagtail.contrib.forms): the submissions' table and migrations (forms/migrations/),
# and the editor's "Forms" menu item. Form page types and their field models live in your own app.

function cms_forms_ready()
    any(f -> f === forms_menu_item, get_hooks("register_admin_menu_item")) || register_hook!(forms_menu_item, "register_admin_menu_item")
    nothing
end

"JuangoCMS's forms app (Wagtail's wagtail.contrib.forms): install it as \"cmsforms\" next to \"cms\"."
const CMS_FORMS_APP = App("cmsforms"; name = "juangocms.forms", verbose_name = "Forms", path = @__DIR__,
                          requires = ["cms"], ready = cms_forms_ready)

"Run from JuangoCMS's `__init__`: the submissions' table only counts while the app is installed; form fields get their clean names when saved."
function init_forms!()
    push!(Juango.INSTALL_GATED_LABELS, "cmsforms")
    Juango.connect!(Juango.pre_save, form_field_pre_save; dispatch_uid = "cmsforms_form_field_pre_save")
    nothing
end
