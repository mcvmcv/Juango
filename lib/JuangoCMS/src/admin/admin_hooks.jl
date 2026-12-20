# --- the admin's extension hooks (Wagtail's wagtail/admin hooks) ---------------------------------------------------------
#
# The page editor's action menu (`register_page_action_menu_item`, `construct_page_action_menu`), the dashboard's panels
# (`construct_homepage_panels`), the "Other searches" of the admin's searches (`register_admin_search_area`,
# `construct_search`, `{% search_other %}`), the account page's "More actions" (`register_account_menu_item`), the
# explorer's row buttons (`register_page_listing_buttons`, `register_page_listing_more_buttons`,
# `construct_page_listing_buttons`, `ButtonWithDropdownFromHook`), and HTML put in every admin page or every editor
# (`insert_global_admin_css`, `insert_global_admin_js`, `insert_editor_js`: `{% hook_output %}`).

# --- the page editor's action menu (Wagtail's wagtail.admin.action_menu.PageActionMenu) -----------------------------------

"""
The page editor's action menu (Wagtail's PageActionMenu), when `register_page_action_menu_item` or
`construct_page_action_menu` hooks are registered (else the footer's own buttons, which are the same built-in items): the
built-in items (Save draft 0, Publish 30, Cancel workflow 40, Restart workflow 50, Submit 60, the workflow task's
actions 100, "Page locked" 10000, each `ActionMenuItem` with the markup the footer has), each
`register_page_action_menu_item` hook's item (`() -> ActionMenuItem or nothing`), those shown in order, then the
`construct_page_action_menu` hooks (`(items, request, context)`, changing the list in place: the first item is the
default action). The context has `"view"` ("create", "edit" or "revisions_revert"), `"page"` (not for "create"),
`"parent_page"`, `"request"`, `"locked_for_user"` and `"user_page_permissions_tester"`. An item without an `is_shown`
is shown unless the page is locked for the user (Wagtail's default).
"""
function page_action_menu_context(req, @nospecialize(page), @nospecialize(parent), creating::Bool, kw)
    none = (; action_menu_on = false, action_menu = nothing, action_menu_js = String[], action_menu_css = String[])
    (isempty(get_hooks("register_page_action_menu_item")) && isempty(get_hooks("construct_page_action_menu"))) && return none
    g(k, d = nothing) = haskey(kw, k) ? kw[k] : d
    locked = g(:locked_for_user, false) === true
    revision = g(:revision) !== nothing
    view = creating ? "create" : revision ? "revisions_revert" : "edit"
    items = ActionMenuItem[]
    builtin(label, name, order, html) = push!(items, ActionMenuItem(label, name; order, html))
    if locked
        lk = g(:locked_by)
        builtin(gettext("Page locked"), "action-page-locked", 10000,
                "<span class=\"help\">This page is locked" * (lk === nothing ? "" : " by " * hesc(lk)) * ": it can't be saved.</span>")
    else
        builtin(gettext("Save draft"), "action-save-draft", 0, "<button type=\"submit\" class=\"button\" name=\"action-save\" value=\"save\">" *
                hesc(gettext(revision ? "Replace current draft" : "Save draft")) * "</button>")
        g(:can_publish, false) === true &&
            builtin(gettext("Publish"), "action-publish", 30, "<button type=\"submit\" class=\"button\" name=\"action-publish\" value=\"action-publish\"" *
                    (g(:publishing_will_cancel_workflow, false) === true ? " data-workflow-cancel-confirm" : "") * ">" *
                    hesc(gettext(revision ? "Publish this version" : "Publish")) * "</button>")
        if !revision
            for a in something(g(:workflow_actions), Any[])
                builtin(string(a["label"]), string(a["name"]), 100,
                        "<button type=\"submit\" class=\"button workflow-action\" name=\"action-workflow-action\" value=\"" * hesc(a["name"]) *
                        "\" data-workflow-action-name=\"" * hesc(a["name"]) * "\" data-workflow-task-state-id=\"" * hesc(a["task_state_id"]) *
                        "\" data-workflow-action-url=\"" * hesc(a["url"]) * "\" data-workflow-action-modal=\"" * (a["modal"] === true ? "true" : "") *
                        "\">" * hesc(a["label"]) * "</button>")
            end
            g(:can_submit_for_moderation, false) === true &&
                builtin(string(g(:submit_label, "")), "action-submit", 60, "<button type=\"submit\" name=\"action-submit\" value=\"" *
                        hesc(g(:submit_label, "")) * "\" class=\"button\">" * hesc(g(:submit_label, "")) * "</button>")
            g(:can_restart_workflow, false) === true &&
                builtin(gettext("Restart workflow "), "action-restart-workflow", 50,
                        "<button type=\"submit\" class=\"button button-secondary\" name=\"action-restart-workflow\" value=\"True\">Restart workflow</button>")
        end
    end
    g(:can_cancel_workflow, false) === true && !revision &&
        builtin(gettext("Cancel workflow "), "action-cancel-workflow", 40,
                "<button type=\"submit\" class=\"button button-secondary\" name=\"action-cancel-workflow\" value=\"True\">Cancel workflow</button>")
    for f in get_hooks("register_page_action_menu_item")
        it = f()
        it === nothing || push!(items, it)
    end
    ctx = Dict{String,Any}("view" => view, "parent_page" => parent, "request" => req, "locked_for_user" => locked,
                           "user_page_permissions_tester" => creating ? page_permissions(parent, req.user) : page_permissions(page, req.user))
    creating || (ctx["page"] = page)
    filter!(items) do it
        it.html !== nothing && return true                       # (a built-in: already as the user may)
        it.is_shown === nothing ? (view == "create" || !locked) : it.is_shown(ctx) === true
    end
    sort!(items; by = it -> it.order)
    for f in get_hooks("construct_page_action_menu")
        f(items, req, ctx)
    end
    html = join((action_menu_item_html(it, ctx) for it in items), "\n    ")
    (; action_menu_on = true, action_menu = SafeString(html),
     action_menu_js = String[Juango.static_url(j) for j in unique!(String[j for it in items for j in it.js])],
     action_menu_css = String[Juango.static_url(c) for c in unique!(String[c for it in items for c in it.css])])
end

# --- the dashboard's panels (Wagtail's HomeView.get_panels and construct_homepage_panels) ---------------------------------

"""
    HomepagePanel(name; order = 100, html = nothing, template = nothing, js = String[], css = String[])

A panel of the dashboard (Wagtail's homepage panel Components): its `html`, or a `template` included with the dashboard's
context (and `panel`, this panel); `order` places it (the built-in ones: "user_objects_in_workflow_moderation" 210,
"workflow_objects_to_moderate" 220, "recent_edits" 250, "locked_pages" 300); `js` and `css` are its media (static paths).
`construct_homepage_panels` hooks get `(request, panels)` and change the list in place.
"""
struct HomepagePanel
    name::String
    order::Int
    html::Any
    template::Any
    js::Vector{String}
    css::Vector{String}
end
HomepagePanel(name; order::Integer = 100, html = nothing, template = nothing, js = String[], css = String[]) =
    HomepagePanel(string(name), Int(order), html, template, String[string(x) for x in js], String[string(x) for x in css])

"The dashboard's panels for a request, in order (Wagtail's `HomeView.get_panels`, then sorted by `order`)."
function homepage_panels(req)
    panels = Any[HomepagePanel("workflow_objects_to_moderate"; order = 220, template = ADMIN_TEMPLATES * "home/workflow_objects_to_moderate.html"),
                 HomepagePanel("user_objects_in_workflow_moderation"; order = 210, template = ADMIN_TEMPLATES * "home/user_objects_in_workflow_moderation.html"),
                 HomepagePanel("recent_edits"; order = 250, template = ADMIN_TEMPLATES * "home/recent_edits.html"),
                 HomepagePanel("locked_pages"; order = 300, template = ADMIN_TEMPLATES * "home/locked_pages.html")]
    for f in get_hooks("construct_homepage_panels")
        f(req, panels)
    end
    sort!(HomepagePanel[p for p in panels]; by = p -> p.order)
end
"The dashboard's panels as the template takes them, and their media."
function homepage_panels_context(req)
    ps = homepage_panels(req)
    (; homepage_panels = Any[Dict{String,Any}("name" => p.name, "panel" => p, "template" => p.template,
                                              "html" => p.html === nothing ? nothing : SafeString(string(p.html))) for p in ps],
     homepage_panels_js = String[Juango.static_url(j) for j in unique!(String[j for p in ps for j in p.js])],
     homepage_panels_css = String[Juango.static_url(c) for c in unique!(String[c for p in ps for c in p.css])])
end

# --- the admin's search areas (Wagtail's wagtail.admin.search) ---------------------------------------------------------------

"""
    SearchArea(label, url; name = slugify(label), classname = "", icon_name = "", attrs = Dict(), order = 1000,
               is_shown = nothing, is_active = nothing, js = String[], css = String[])

An area of the admin's search (Wagtail's SearchArea), shown among the "Other searches" of a search's results
(`{% search_other %}`) as a link to `url` with the query (`?q=`). `is_shown` (`request -> Bool`) hides it from some
requests; `is_active` (`(request, current) -> Bool`) marks the current one (by default: `current` is its `name`, or
without one the request's path starts with its `url`). `register_admin_search_area` hooks give them (`() -> SearchArea`),
after the built-in ones (Pages 100, Images 200, Documents 400, Users 600, each for the users who may use them);
`construct_search` hooks (`(request, areas)`) change the list in place. Ordered by `order`, then `label`.
"""
struct SearchArea
    label::String
    url::Any
    name::String
    classname::String
    icon_name::String
    attrs::Dict{String,String}
    order::Int
    is_shown::Any
    is_active::Any
    js::Vector{String}
    css::Vector{String}
end
SearchArea(label, url; name = nothing, classname = "", icon_name = "", attrs = Dict{String,String}(), order::Integer = 1000,
           is_shown = nothing, is_active = nothing, js = String[], css = String[]) =
    SearchArea(string(label), url, name === nothing ? Juango.slugify(string(label)) : string(name), string(classname), string(icon_name),
               Dict{String,String}(string(k) => string(v) for (k, v) in attrs), Int(order), is_shown, is_active,
               String[string(x) for x in js], String[string(x) for x in css])
Base.isless(a::SearchArea, b::SearchArea) = isless((a.order, a.label), (b.order, b.label))
Base.:(==)(a::SearchArea, b::SearchArea) = (a.order, a.label) == (b.order, b.label)
search_area_url(a::SearchArea) = a.url isa Function ? string(a.url()) : string(a.url)
search_area_shown(a::SearchArea, req) = a.is_shown === nothing || a.is_shown(req) === true
search_area_active(a::SearchArea, req, current = nothing) =
    a.is_active !== nothing ? Juango.truthy(a.is_active(req, current)) :
    current === nothing ? startswith(req.path, search_area_url(a)) : a.name == string(current)

"The built-in search areas (Wagtail's PageSearchArea, ImagesSearchArea, DocsSearchArea and the users viewset's)."
builtin_search_areas() =
    SearchArea[SearchArea(gettext("Pages"), () -> admin_url("search"); name = "pages", icon_name = "folder-open-inverse", order = 100,
                          is_shown = r -> user_has_any_page_permission(r.user, ["add", "change", "publish", "bulk_delete", "lock", "unlock"])),
               SearchArea(gettext("Images"), () -> admin_url("images_index"); name = "images", icon_name = "image", order = 200,
                          is_shown = r -> user_has_any_permission(image_permission_policy(), r.user, ["add", "change", "delete"])),
               SearchArea(gettext("Documents"), () -> admin_url("documents_index"); name = "documents", icon_name = "doc-full-inverse", order = 400,
                          is_shown = r -> user_has_any_permission(document_permission_policy(), r.user, ["add", "change", "delete"])),
               SearchArea(gettext("Users"), () -> users_url("index"); name = "users", icon_name = "user", order = 600,
                          is_shown = r -> user_has_any_permission(user_permission_policy(), r.user, ["add", "change", "delete"]))]

"The search areas a request may use, in order, after the `construct_search` hooks (Wagtail's `Search.search_items_for_request`)."
function admin_search_areas(req)
    areas = SearchArea[builtin_search_areas()...]
    for f in get_hooks("register_admin_search_area")
        a = f()
        a === nothing || push!(areas, a)
    end
    sort!(areas)
    areas = SearchArea[a for a in areas if search_area_shown(a, req)]
    for f in get_hooks("construct_search")
        f(req, areas)
    end
    areas
end
"A search area's link (Wagtail's shared/search_area.html)."
function search_area_html(a::SearchArea, req, query, current = nothing)
    cls = a.classname * (search_area_active(a, req, current) ? " nolink" : "")
    "<li><a href=\"" * hesc(search_area_url(a)) * "?q=" * Juango.urlquote(string(query)) * "\" class=\"" * hesc(cls) * "\"" *
    html_attrs_text(a.attrs) * ">" * (isempty(a.icon_name) ? "" : string(icon_html(a.icon_name; classname = "filter-options__icon"))) *
    hesc(a.label) * "</a></li>"
end
"""
`{% search_other %}` / `{% search_other current="pages" %}` (Wagtail's, in `wagtailadmin_tags`): the "Other searches"
of the request's query (`?q=`), each search area the user may use.
"""
function search_other(ctx; current = nothing)
    req = request_of(ctx)
    req === nothing && return SafeString("")
    q = strip(string(get(req.GET, "q", "")))
    items = join(search_area_html(a, req, q, current) for a in admin_search_areas(req))
    SafeString("<nav class=\"listing-filter\" aria-labelledby=\"other-searches-title\"><h3 id=\"other-searches-title\" class=\"filter-title\">" *
               hesc(gettext("Other searches")) * "</h3><ul class=\"filter-options\">" * items * "</ul></nav>")
end

# --- HTML from hooks in every admin page (Wagtail's hook_output) -------------------------------------------------------------

"""
`{% hook_output "insert_global_admin_css" %}` (Wagtail's, in `wagtailadmin_tags`): what each of the hook's functions
returns (`() -> html`), one after the other. The admin's base template has `insert_global_admin_css` (in the head) and
`insert_global_admin_js` (at the end); the page, snippet and viewset editors (create, edit, copy) `insert_editor_js`.
"""
hook_output(name) = SafeString(join(string(something(f(), "")) for f in get_hooks(string(name))))

# --- the account page's "More actions" (Wagtail's register_account_menu_item) -------------------------------------------------

"The account page's \"More actions\": each `register_account_menu_item` hook's `(request) -> Dict(\"url\", \"label\", \"help_text\")` (or nothing)."
function account_menu_items(req)
    out = Any[]
    for f in get_hooks("register_account_menu_item")
        it = f(req)
        it === nothing && continue
        push!(out, Dict{String,Any}(string(k) => v for (k, v) in pairs(it)))
    end
    out
end

# --- the explorer's row buttons (Wagtail's register_page_listing_buttons) ----------------------------------------------------

"""
    ButtonWithDropdownFromHook(label; hook_name, page, user, next_url = nothing, attrs, icon_name, priority = 1000)

A row's menu of the buttons a hook of your own gives (Wagtail's ButtonWithDropdownFromHook): each `hook_name` hook's
`(page, user, next_url) -> buttons` (or `(page, user)`).
"""
ButtonWithDropdownFromHook(label; hook_name, page, user, next_url = nothing, attrs = Dict{String,String}(), icon_name = "",
                           priority::Integer = 1000) =
    ButtonWithDropdown(; label = string(label), buttons = page_hook_buttons(string(hook_name), page, user, next_url), attrs, priority, icon_name)

"Each of a hook's buttons for a page: `(page, user, next_url)`, or `(page, user)` for a function that takes two."
function page_hook_buttons(hook_name, @nospecialize(page), user, next_url)
    out = Any[]
    for h in get_hooks(hook_name)
        bs = applicable(h, page, user, next_url) ? h(page, user, next_url) : h(page, user)
        bs === nothing || append!(out, collect(Any, bs))
    end
    out
end

"""
A page's buttons in the explorer from the hooks (Wagtail's `page_listing_buttons` tag): each `register_page_listing_buttons`
hook's `(page, user, next_url) -> buttons` (`ListingButton`s, `ButtonWithDropdown`s ...) and a "More" menu of the
`register_page_listing_more_buttons` hooks' `Button`s, then the `construct_page_listing_buttons` hooks'
`(buttons, page, user, context)` changes, in place. The explorer's own links (Edit, View live, Add child page, Move, Copy,
Delete, Unpublish) stay in the row before them.
"""
function page_listing_buttons(req, @nospecialize(page); next_url = req.path)
    bs = page_hook_buttons("register_page_listing_buttons", page, req.user, next_url)
    more = page_hook_buttons("register_page_listing_more_buttons", page, req.user, next_url)
    isempty(more) || push!(bs, ButtonWithDropdown(; label = gettext("More"), buttons = more, priority = 50, icon_name = "dots-horizontal",
                                                   attrs = Dict("aria-label" => fmt("More options for '%(title)s'", (; title = admin_display_title(page))))))
    ctx = Dict{String,Any}("request" => req, "next_url" => next_url)
    for h in get_hooks("construct_page_listing_buttons")
        h(bs, page, req.user, ctx)
    end
    bs
end

# --- the admin's sign-in and password reset forms (WAGTAILADMIN_USER_LOGIN_FORM, ..._PASSWORD_RESET_FORM) -------------------

"The admin's sign-in form (Wagtail's `WAGTAILADMIN_USER_LOGIN_FORM`: a form type, `data -> form`), by default Juango's AuthenticationForm."
login_form_class() = get(settings, :WAGTAILADMIN_USER_LOGIN_FORM, Juango.AuthenticationForm)
"The admin's password reset form (Wagtail's `WAGTAILADMIN_USER_PASSWORD_RESET_FORM`), by default Juango's PasswordResetForm."
password_reset_form_class() = get(settings, :WAGTAILADMIN_USER_PASSWORD_RESET_FORM, Juango.PasswordResetForm)
