# --- the dashboard's site summary (Wagtail's SiteSummaryPanel) ----------------------------------------------------------
#
# The dashboard starts with counts of what the user may work with: pages (below the explorer's root for them), images
# and documents, each linking to its listing. Each is a `SummaryItem` with an `order`; the hook
# `construct_homepage_summary_items` gets `(request, items)` and may add your own (a type with `render_summary_item(item)`,
# and maybe `is_shown(item)` and `summary_item_order(item)`) or take some away.

"An item of the dashboard's site summary (Wagtail's SummaryItem): `render_summary_item(item)` gives its `<li>`."
abstract type SummaryItem end
"Whether the item shows (Wagtail's `is_shown`): true unless a method says otherwise."
is_shown(::SummaryItem) = true
"Where the item goes: lower first (Wagtail's `order`; pages 100, images 200, documents 300)."
summary_item_order(::SummaryItem) = 100

"The pages the user may explore (Wagtail's PagesSummaryItem)."
struct PagesSummaryItem <: SummaryItem
    request::Any
end
"The images the user may use (Wagtail's ImagesSummaryItem)."
struct ImagesSummaryItem <: SummaryItem
    request::Any
end
"The documents the user may use (Wagtail's DocumentsSummaryItem)."
struct DocumentsSummaryItem <: SummaryItem
    request::Any
end
summary_item_order(::ImagesSummaryItem) = 200
summary_item_order(::DocumentsSummaryItem) = 300

"The user's site and its name (Wagtail's `get_site_for_user`): the site of their explorer root, else `WAGTAIL_SITE_NAME`."
function site_for_user(user)
    root = explorable_root_page(user)
    site = nothing
    if root !== nothing
        for s in order_by(objects(Site), "id")
            rp = get(objects(Page); id = s.root_page_id)
            startswith(root.path, rp.path) && (site = s; break)
        end
    end
    name = site === nothing ? nothing : (isempty(site.site_name) ? site.hostname : site.site_name)
    (; root_page = root, root_site = site, site_name = something(name, get(settings, :WAGTAIL_SITE_NAME, nothing), ""))
end

summary_li(url, n, one, many, site_name) =
    "<li><a href=\"" * Juango.escape_html(url) * "\">" * string(n) * " " * (n == 1 ? one : many) *
    " <span class=\"w-sr-only\">" * Juango.escape_html(fmt("created in %(site_name)s", (; site_name = string(site_name)))) * "</span></a></li>"

is_shown(item::PagesSummaryItem) =
    user_has_any_page_permission(item.request.user, ["add", "change", "publish", "bulk_delete", "lock", "unlock"])
function render_summary_item(item::PagesSummaryItem)
    s = site_for_user(item.request.user)
    root = s.root_page
    n = 0
    if root !== nothing
        n = count(filter(objects(Page); path__startswith = root.path))
        if root.depth == 1
            n -= 1                                      # (the root isn't a page)
            sites = collect(objects(Site))
            length(sites) == 1 && (root = get(objects(Page); id = only(sites).root_page_id))     # (the home page, #1883)
        end
    end
    root === nothing && return summary_li(admin_url("explore_root"), 0, gettext("Page"), gettext("Pages"), s.site_name)
    summary_li(admin_url("explore"; parent_page_id = root.id), n, gettext("Page"), gettext("Pages"), s.site_name)
end
is_shown(item::ImagesSummaryItem) = user_has_any_permission(image_permission_policy(), item.request.user, ["add", "change", "delete"])
render_summary_item(item::ImagesSummaryItem) =
    summary_li(admin_url("images_index"),
               count(instances_user_has_any_permission_for(image_permission_policy(), item.request.user, ["add", "change", "delete", "choose"])),
               gettext("Image"), gettext("Images"), site_for_user(item.request.user).site_name)
is_shown(item::DocumentsSummaryItem) = user_has_any_permission(document_permission_policy(), item.request.user, ["add", "change", "delete"])
render_summary_item(item::DocumentsSummaryItem) =
    summary_li(admin_url("documents_index"),
               count(instances_user_has_any_permission_for(document_permission_policy(), item.request.user, ["add", "change", "delete", "choose"])),
               gettext("Document"), gettext("Documents"), site_for_user(item.request.user).site_name)
render_summary_item(item::AbstractString) = string(item)
is_shown(::AbstractString) = true
summary_item_order(::AbstractString) = 1000

"""
    site_summary_items(request) -> Vector{Any}

The dashboard's summary items (Wagtail's SiteSummaryPanel): pages, images and documents, then the
`construct_homepage_summary_items` hooks' changes, those not shown left out, in their order.
"""
function site_summary_items(req)
    items = Any[PagesSummaryItem(req), ImagesSummaryItem(req), DocumentsSummaryItem(req)]
    for f in get_hooks("construct_homepage_summary_items")
        f(req, items)
    end
    sort!(filter!(is_shown, items); by = summary_item_order)        # (sort! is stable: equal orders keep theirs)
end
"The site summary's HTML for the dashboard (nothing to show: \"\")."
function render_site_summary(req)
    items = site_summary_items(req)
    isempty(items) && return SafeString("")
    SafeString("<section class=\"w-summary\" aria-labelledby=\"header-title\"><h2 class=\"w-sr-only\">" * gettext("Site summary") *
               "</h2><ul class=\"w-summary__list\">" * join(render_summary_item.(items)) * "</ul></section>")
end
