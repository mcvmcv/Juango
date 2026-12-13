# The search promotions' app, "cmssearchpromotions" (Wagtail's wagtailsearchpromotions): its tables and migrations
# (search_promotions/migrations/), the normalising of search terms as they're saved, the
# `searchpromotions_garbage_collect` command, the editor's menu items and the `get_search_promotions` template tag.

"""
    searchpromotions_garbage_collect(; io = stdout)

Delete the daily hits older than `WAGTAILSEARCH_HITS_MAX_AGE` days (7), then the search terms with no hits and no
promotions (Wagtail's `searchpromotions_garbage_collect` command).
"""
function searchpromotions_garbage_collect(; io::IO = stdout)
    println(io, "Cleaning daily hits records…")
    garbage_collect_query_hits!()
    println(io, "Done")
    println(io, "Cleaning query records…")
    garbage_collect_queries!()
    println(io, "Done")
    nothing
end

function cms_search_promotions_ready()
    Juango.connect!(Juango.pre_save, query_pre_save; sender = Query, dispatch_uid = "cmssearchpromotions_query_pre_save")
    Juango.register_command!(opts -> searchpromotions_garbage_collect(; io = Juango.cmd_stdout()), "searchpromotions_garbage_collect";
                             help = "Delete old daily hits, and search terms with no hits and no promotions")
    any(f -> f === search_promotions_menu_item, get_hooks("register_settings_menu_item")) ||
        register_hook!(search_promotions_menu_item, "register_settings_menu_item"; order = 900)
    register_admin_url_finder(SearchPromotion,
                              ModelAdminURLFinder(p -> searchpromotions_url("edit"; query_id = p.query_id); policy = search_promotion_permission_policy()))
    nothing
end

"JuangoCMS's search promotions app (Wagtail's wagtail.contrib.search_promotions): install it as \"cmssearchpromotions\" next to \"cms\"."
const CMS_SEARCH_PROMOTIONS_APP = App("cmssearchpromotions"; name = "juangocms.search_promotions", verbose_name = "Search promotions",
                                      path = @__DIR__, requires = ["cms"], ready = cms_search_promotions_ready,
                                      settings = Dict(:WAGTAILSEARCH_HITS_MAX_AGE => 7))

"{% load cms_search_promotions_tags %}: `{% get_search_promotions search_query as picks %}` (Wagtail's wagtailsearchpromotions_tags)."
function cms_search_promotions_tag_library()
    lib = Juango.TagLibrary("cms_search_promotions_tags")
    Juango.simple_tag!(get_search_promotions, lib, "get_search_promotions")
    lib
end

"Run from JuangoCMS's `__init__`."
function init_search_promotions!()
    push!(Juango.INSTALL_GATED_LABELS, "cmssearchpromotions")       # (no tables, no cascade from pages, until installed)
    cms_search_promotions_tag_library()
    nothing
end
