# The REST API's app, "cmsapi" (Wagtail's wagtail.api.v2): no tables. The endpoints work without it (mount a router's
# URLs); installed with WAGTAILAPI_USE_FRONTENDCACHE, it purges an object's API detail URL from the frontend cache
# when a page is published or unpublished (deleted too) and when an image or document is changed or deleted
# (Wagtail's wagtail/api/v2/signal_handlers.py).

"The namespace of the router whose detail URLs are purged (Wagtail's `wagtailapi_v2`): WAGTAILAPI_URL_NAMESPACE."
api_url_namespace() = string(get(settings, :WAGTAILAPI_URL_NAMESPACE, "wagtailapi_v2"))

api_purge_detail_url(endpoint, id) =
    purge_url_from_cache(something(get_base_url(), "") * reverse_url(api_url_namespace() * ":" * endpoint * ":detail"; pk = id))

"Purge a page's API detail URL (Wagtail's `purge_page_from_cache` signal handler)."
function api_purge_page_from_cache(sender; instance = nothing, kw...)
    (instance === nothing || !is_page(instance)) && return nothing
    api_purge_detail_url("pages", instance.id)
end
"Purge an image's API detail URL when it's changed or deleted, not when it's made (Wagtail's `purge_image_from_cache`)."
function api_purge_image_from_cache(sender; instance = nothing, created::Bool = false, kw...)
    (created || instance === nothing || !(instance isa AbstractImage)) && return nothing
    api_purge_detail_url("images", instance.id)
end
"Purge a document's API detail URL when it's changed or deleted, not when it's made (Wagtail's `purge_document_from_cache`)."
function api_purge_document_from_cache(sender; instance = nothing, created::Bool = false, kw...)
    (created || instance === nothing || !(instance isa AbstractDocument)) && return nothing
    api_purge_detail_url("documents", instance.id)
end

"Connect the API's frontend cache purges (Wagtail's `register_signal_handlers`)."
function register_api_signal_handlers()
    Juango.connect!(page_published, api_purge_page_from_cache; dispatch_uid = "cmsapi_page_published")
    Juango.connect!(page_unpublished, api_purge_page_from_cache; dispatch_uid = "cmsapi_page_unpublished")
    Juango.connect!(Juango.post_save, api_purge_image_from_cache; sender = get_image_model(), dispatch_uid = "cmsapi_image_saved")
    Juango.connect!(Juango.post_delete, api_purge_image_from_cache; sender = get_image_model(), dispatch_uid = "cmsapi_image_deleted")
    Juango.connect!(Juango.post_save, api_purge_document_from_cache; sender = get_document_model(), dispatch_uid = "cmsapi_document_saved")
    Juango.connect!(Juango.post_delete, api_purge_document_from_cache; sender = get_document_model(), dispatch_uid = "cmsapi_document_deleted")
    nothing
end
"Disconnect them (Wagtail's `unregister_signal_handlers`)."
function unregister_api_signal_handlers()
    Juango.disconnect!(page_published; dispatch_uid = "cmsapi_page_published")
    Juango.disconnect!(page_unpublished; dispatch_uid = "cmsapi_page_unpublished")
    # (a receiver connected for one sender is disconnected with it)
    Juango.disconnect!(Juango.post_save; sender = get_image_model(), dispatch_uid = "cmsapi_image_saved")
    Juango.disconnect!(Juango.post_delete; sender = get_image_model(), dispatch_uid = "cmsapi_image_deleted")
    Juango.disconnect!(Juango.post_save; sender = get_document_model(), dispatch_uid = "cmsapi_document_saved")
    Juango.disconnect!(Juango.post_delete; sender = get_document_model(), dispatch_uid = "cmsapi_document_deleted")
    nothing
end

function cms_api_ready()
    resolve_rich_text_format(nothing) in keys(RICH_TEXT_FORMATS) ||
        throw(ImproperlyConfigured("WAGTAILAPI_RICH_TEXT_FORMAT must be one of " * join(("'$n'" for n in sort!(collect(keys(RICH_TEXT_FORMATS)))), ", ") *
                                   ", got '$(resolve_rich_text_format(nothing))'"))
    if get(settings, :WAGTAILAPI_USE_FRONTENDCACHE, false) === true
        Juango.is_installed("cmsfrontendcache") ||
            throw(ImproperlyConfigured("The setting 'WAGTAILAPI_USE_FRONTENDCACHE' is True but 'cmsfrontendcache' is not in INSTALLED_APPS."))
        register_api_signal_handlers()
    end
    nothing
end

"JuangoCMS's REST API app (Wagtail's wagtail.api.v2): install it as \"cmsapi\" next to \"cms\" for the frontend cache purges."
const CMS_API_APP = App("cmsapi"; name = "juangocms.api", verbose_name = "API", path = @__DIR__, requires = ["cms"], ready = cms_api_ready,
                        settings = Dict(:WAGTAILAPI_BASE_URL => nothing, :WAGTAILAPI_LIMIT_MAX => 20, :WAGTAILAPI_SEARCH_ENABLED => true,
                                        :WAGTAILAPI_USE_FRONTENDCACHE => false, :WAGTAILAPI_RICH_TEXT_FORMAT => "db_html"))

"Run from JuangoCMS's `__init__`."
init_api!() = (push!(Juango.INSTALL_GATED_LABELS, "cmsapi"); nothing)
