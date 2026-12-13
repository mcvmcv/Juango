# Simple translation's app, "cmssimpletranslation" (Wagtail's wagtail.contrib.simple_translation): its permission's
# table and migration (simple_translation/migrations/), and its hooks.

const SIMPLE_TRANSLATION_HOOKS = ["register_page_listing_more_buttons" => simple_translation_page_listing_buttons,
                                  "register_page_header_buttons" => simple_translation_page_header_buttons,
                                  "register_snippet_listing_buttons" => simple_translation_snippet_buttons,
                                  "construct_translated_pages_to_cascade_actions" => simple_translation_cascade,
                                  "after_create_page" => simple_translation_after_create_page,
                                  "register_permissions" => submit_translation_permissions]

function cms_simple_translation_ready()
    for (name, f) in SIMPLE_TRANSLATION_HOOKS
        any(g -> g === f, get_hooks(name)) || register_hook!(f, name)
    end
    nothing
end

"JuangoCMS's simple translation app (Wagtail's wagtail.contrib.simple_translation): install it as \"cmssimpletranslation\" next to \"cms\"."
const CMS_SIMPLE_TRANSLATION_APP = App("cmssimpletranslation"; name = "juangocms.simple_translation", verbose_name = "Simple translation",
                                       path = @__DIR__, requires = ["cms"], ready = cms_simple_translation_ready,
                                       settings = Dict(:WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE => false))

"Run from JuangoCMS's `__init__`: the permission's table only counts while the app is installed."
function init_simple_translation!()
    push!(Juango.INSTALL_GATED_LABELS, "cmssimpletranslation")
    nothing
end
