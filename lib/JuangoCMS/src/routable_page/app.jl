# The routable pages' app, "cmsroutablepage" (Wagtail's wagtail.contrib.routable_page): no tables of its own. Page
# types are routable through `routable_routes` (models.jl).

"JuangoCMS's routable pages app (Wagtail's wagtail.contrib.routable_page): install it as \"cmsroutablepage\" next to \"cms\"."
const CMS_ROUTABLE_PAGE_APP = App("cmsroutablepage"; name = "juangocms.routable_page", verbose_name = "Routable pages", path = @__DIR__,
                                  requires = ["cms"])

"Run from JuangoCMS's `__init__`: the check of routable page types' routes and the template tags."
function init_routable_page!()
    push!(Juango.INSTALL_GATED_LABELS, "cmsroutablepage")
    register_routable_page_checks!()
    cms_routablepage_tag_library()
    nothing
end
