# The frontend cache's app, "cmsfrontendcache" (Wagtail's wagtail.contrib.frontend_cache): no tables; installed, it
# purges a page's URLs when it's published, unpublished (deleted too), moved or its slug changes. The purge functions
# (utils.jl) work without it.

function cms_frontend_cache_ready()
    Juango.connect!(page_published, frontend_cache_page_published; dispatch_uid = "cmsfrontendcache_page_published")
    Juango.connect!(page_unpublished, frontend_cache_page_unpublished; dispatch_uid = "cmsfrontendcache_page_unpublished")
    Juango.connect!(page_slug_changed, frontend_cache_page_slug_changed; dispatch_uid = "cmsfrontendcache_page_slug_changed")
    Juango.connect!(page_moved, frontend_cache_page_moved; dispatch_uid = "cmsfrontendcache_page_moved")
    nothing
end

"JuangoCMS's frontend cache app (Wagtail's wagtail.contrib.frontend_cache): install it as \"cmsfrontendcache\" next to \"cms\"."
const CMS_FRONTEND_CACHE_APP = App("cmsfrontendcache"; name = "juangocms.frontend_cache", verbose_name = "Frontend cache", path = @__DIR__,
                                   requires = ["cms"], ready = cms_frontend_cache_ready,
                                   settings = Dict(:WAGTAILFRONTENDCACHE => nothing, :WAGTAILFRONTENDCACHE_LOCATION => nothing,
                                                   :WAGTAILFRONTENDCACHE_LANGUAGES => nothing))

"Run from JuangoCMS's `__init__`."
init_frontend_cache!() = (push!(Juango.INSTALL_GATED_LABELS, "cmsfrontendcache"); nothing)
