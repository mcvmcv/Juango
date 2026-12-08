"""
    JuangoCMS

A Wagtail-style CMS for Juango: a tree of pages whose types are models, drafts and revisions, scheduled
publishing, sites and their URLs. Load it next to Juango:

    using Juango, JuangoCMS

add `"cms"` to `INSTALLED_APPS` (it needs "contenttypes" and "auth"), migrate, and end the URLconf with
`cms_urls()...`. Page types are multi-table children of `Page`:

    @model struct BlogPage <: Page
        body = TextField(blank = true)
        Meta(template = "blog/blog_page.html")
    end
"""
module JuangoCMS

using Juango
using Dates
using PrecompileTools: @setup_workload, @compile_workload
import Juango:
    all_fields, all_models, App, atomic, attname, base_objects, cache_delete, cache_get, cache_set, Concat, ContentType,
    create, DoesNotExist, exclude, exists, F, get_for_model, get_port, Http404, HttpResponse,
    HttpResponseNotAllowed, ImproperlyConfigured, instance_cache, Index, Model, model_class, modelmeta, move_node!,
    add_child!, delete_node!, get_children, get_descendants, MP_STEPLEN, mp_parent_path, MPNode, NoReverseMatch,
    objects, order_by, parent_accessor, Q, QuerySet, re_path, Request, reverse_url, save!, select_related, send,
    serialize_object, settings, Signal, slugify, Substr, TemplateResponse, timezone_now, update!, ValidationError,
    Value, values_list, full_clean, Lower, is_descendant_of

export Page, Revision, is_page_model, is_page, page_models, page_option, is_subpage_model, specific, specific_class,
    allowed_subpage_models, allowed_parent_page_models, creatable_subpage_models, is_creatable, can_exist_under,
    can_create_at, can_move_to, page_template, page_type_display_name, save_page!, clean_page, slug_is_available,
    move_page!, delete_page!, copy_page!, descendant_of, not_descendant_of, child_of, not_child_of, ancestor_of,
    not_ancestor_of, parent_of, not_parent_of, sibling_of, not_sibling_of, not_page, of_type, not_of_type, exact_type,
    not_exact_type, not_live, in_menu, not_in_menu, in_site, first_common_ancestor, descendant_of_q, child_of_q,
    ancestor_of_q, parent_of_q, sibling_of_q, page_q, type_q, exact_type_q, live_q, in_menu_q, root_page_of,
    default_site, find_site, site_root_url, is_site_root, page_url, page_full_url, page_url_parts, page_site,
    RouteResult, route, default_route, default_can_create_at, default_page_url_parts, relative_url, next_siblings, prev_siblings, route_for_request, find_page_for_request, get_context, default_context, serve, serve_view, cms_urls, page_revisions, revision_page,
    revision_object, is_latest_revision, previous_revision, next_revision, page_content, with_content_json,
    latest_revision_as_object, save_revision!, publish!, unpublish!, scheduled_revision, approved_schedule,
    status_string, publish_scheduled, lock_page!, unlock_page!, page_published, page_unpublished, page_slug_changed,
    page_moved, page_copied

include("pages.jl")
include("revisions.jl")

# --- the app ---------------------------------------------------------------------------------------------------------

function cms_ready()
    Juango.connect!(Juango.pre_save, page_pre_save; dispatch_uid = "cms_page_pre_save")
    Juango.connect!(Juango.post_save, page_post_save; dispatch_uid = "cms_page_post_save")
    clear_cache(sender; kw...) = clear_site_root_paths_cache!()
    Juango.connect!(Juango.post_save, clear_cache; sender = Site, dispatch_uid = "cms_site_saved")
    Juango.connect!(Juango.post_delete, clear_cache; sender = Site, dispatch_uid = "cms_site_deleted")
    Juango.register_command!("publish_scheduled"; help = "Publish and unpublish the pages scheduled to go live or expire",
                             arguments = [Juango.arg("--dryrun"; action = :store_true, help = "Show what would be done, without doing it")]) do opts
        publish_scheduled(; dryrun = opts.dryrun, io = Juango.cmd_stdout())
    end
    nothing
end

"JuangoCMS's app (Wagtail's wagtailcore): pages, sites and revisions, their migrations (../migrations) and templates."
const CMS_APP = App("cms"; name = "juangocms", verbose_name = "CMS", path = dirname(@__DIR__),
                    requires = ["contenttypes", "auth"], ready = cms_ready)

# --- template tags: {% load cms_tags %} (Wagtail's wagtailcore_tags) --------------------------------------------

request_of(ctx) = (r = ctx["request"]; r isa Request ? r : nothing)

# {% pageurl page %}: the page's URL from the current site; {% pageurl page fallback="name" %}
function pageurl_tag(ctx, page; fallback = nothing)
    page === nothing && fallback !== nothing && return reverse_url(fallback)
    page isa Model || throw(ArgumentError("pageurl tag expected a Page object, got $(repr(page))"))
    something(page_url(page, request_of(ctx)), "")
end
function fullpageurl_tag(ctx, page; fallback = nothing)
    page === nothing && fallback !== nothing && return reverse_url(fallback)
    something(page_full_url(page, request_of(ctx)), "")
end
# {% slugurl "about" %}: the URL of the page with this slug, on the current site first
function slugurl_tag(ctx, slug)
    req = request_of(ctx)
    site = req === nothing ? nothing : find_site(req)
    p = site === nothing ? nothing : first(filter(in_site(objects(Page), site); slug = slug))
    p === nothing && (p = first(filter(objects(Page); slug = slug)))
    p === nothing ? nothing : page_url(p, req)
end

function cms_tag_library()
    lib = Juango.TagLibrary("cms_tags")
    Juango.simple_tag!(pageurl_tag, lib, "pageurl"; takes_context = true)
    Juango.simple_tag!(fullpageurl_tag, lib, "fullpageurl"; takes_context = true)
    Juango.simple_tag!(slugurl_tag, lib, "slugurl"; takes_context = true)
    lib
end

include("precompile.jl")

function __init__()
    Juango.register_package!(@__MODULE__)
    cms_tag_library()
    nothing
end

end # module
