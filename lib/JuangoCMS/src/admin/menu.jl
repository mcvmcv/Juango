# The sidebar's menus (Wagtail's wagtail.admin.menu): menu items registered at a hook, each shown to the users it's for
# (`is_shown`), in order, then changed by a construct hook. The editor's main menu is the `register_admin_menu_item`
# hook's items (and `construct_main_menu`'s changes); a hook function may give a `MenuItem` or a Dict (as before).
#
#     register_hook!(req -> MenuItem("Reports", "/admin/reports/"; icon_name = "site", order = 9000), "register_admin_menu_item")
#     register_hook!("construct_main_menu") do req, items
#         filter!(i -> i["name"] != "images", items)
#     end

"A menu's name for a label (Wagtail's `cautious_slugify(label)`): lowercase, words joined by hyphens."
menu_item_name(label) = strip(replace(lowercase(string(label)), r"[^a-z0-9]+" => "-"), '-')

"""
    MenuItem(label, url; name = menu_item_name(label), icon_name = "", classname = "", order = 1000, attrs = Dict(),
             is_shown = req -> true)

A link in a menu (Wagtail's MenuItem); `url` may be a function of no arguments (reversed when it's shown), and
`is_shown(req)` says whether the request's user sees it.
"""
struct MenuItem
    label::Any
    url::Any
    name::String
    icon_name::String
    classname::String
    order::Int
    attrs::Dict{String,Any}
    is_shown::Any
end
MenuItem(label, url; name = nothing, icon_name = "", classname = "", order = 1000, attrs = Dict{String,Any}(), is_shown = nothing) =
    MenuItem(label, url, name === nothing ? menu_item_name(label) : string(name), string(icon_name), string(classname), Int(order),
             Dict{String,Any}(string(k) => v for (k, v) in attrs), is_shown)
"A menu item only superusers see (Wagtail's AdminOnlyMenuItem)."
AdminOnlyMenuItem(label, url; kw...) = MenuItem(label, url; is_shown = req -> is_superuser(req.user), kw...)

"The attributes of a dismissible menu item (Wagtail's DismissibleMenuItemMixin): the w-dismissible controller, by its name."
dismissible_attrs(name, attrs) = merge(Dict{String,Any}(string(k) => v for (k, v) in attrs),
                                       Dict{String,Any}("data-controller" => "w-dismissible", "data-w-dismissible-dismissed-class" => "w-dismissible--dismissed",
                                                        "data-w-dismissible-id-value" => name))
"""
    DismissibleMenuItem(label, url; name, kw...)

A menu item the user dismisses once seen (Wagtail's DismissibleMenuItem): shown as dismissed
(`data-w-dismissible-dismissed-value="true"`) once their profile's `dismissibles` has its name (the sidebar's script
records it through `cmsadmin:dismissibles`).
"""
function DismissibleMenuItem(label, url; name = nothing, attrs = Dict{String,Any}(), kw...)
    n = name === nothing ? menu_item_name(label) : string(name)
    MenuItem(label, url; name = n, attrs = dismissible_attrs(n, attrs), kw...)
end

"""
    Menu(register_hook_name; construct_hook_name = nothing)

The items registered at a hook (Wagtail's Menu): each hook function gives a `MenuItem` (or a `SubmenuMenuItem`, or a
Dict, or nothing); `menu_items_for_request(menu, req)` are those the user sees, in order, after the construct hook's
`(req, items)` changes.
"""
struct Menu
    register_hook_name::String
    construct_hook_name::Union{Nothing,String}
end
Menu(register_hook_name; construct_hook_name = nothing) =
    Menu(string(register_hook_name), construct_hook_name === nothing ? nothing : string(construct_hook_name))

"A menu item with a menu of its own (Wagtail's SubmenuMenuItem): shown when its menu has items for the user."
struct SubmenuMenuItem
    label::Any
    menu::Menu
    name::String
    icon_name::String
    classname::String
    order::Int
    attrs::Dict{String,Any}
end
SubmenuMenuItem(label, menu::Menu; name = nothing, icon_name = "", classname = "", order = 1000, attrs = Dict{String,Any}()) =
    SubmenuMenuItem(label, menu, name === nothing ? menu_item_name(label) : string(name), string(icon_name), string(classname), Int(order),
                    Dict{String,Any}(string(k) => v for (k, v) in attrs))
"`DismissibleSubmenuMenuItem(label, menu; name, kw...)`: a submenu the user dismisses once seen (Wagtail's)."
function DismissibleSubmenuMenuItem(label, menu::Menu; name = nothing, attrs = Dict{String,Any}(), kw...)
    n = name === nothing ? menu_item_name(label) : string(name)
    SubmenuMenuItem(label, menu; name = n, attrs = dismissible_attrs(n, attrs), kw...)
end

menu_item_is_shown(m::MenuItem, req) = m.is_shown === nothing || m.is_shown(req) === true
# (an item's order: its own, else its hook's when that was given, else 1000)
menu_item_order(m::Union{MenuItem,SubmenuMenuItem}, hook_order) = m.order
menu_item_order(d::AbstractDict, hook_order) = haskey(d, "order") ? Int(d["order"]) : hook_order == 0 ? 1000 : hook_order
menu_item_order(_, hook_order) = hook_order == 0 ? 1000 : hook_order

"""
An item's attributes for the request's user (Wagtail's DismissibleMenuItemMixin.render_component): a dismissible item their
profile has dismissed gets `data-w-dismissible-dismissed-value="true"` (a user without a profile has dismissed nothing).
"""
function menu_attrs_for(attrs::Dict{String,Any}, name, req)
    get(attrs, "data-controller", nothing) == "w-dismissible" || return attrs
    u = req === nothing ? nothing : req.user
    p = (u === nothing || !Juango.is_authenticated(u)) ? nothing : first(filter(objects(UserProfile); user_id = u.pk))
    d = p === nothing ? nothing : p.dismissibles
    (d isa AbstractDict && get(d, name, false) === true) || return attrs
    merge(attrs, Dict{String,Any}("data-w-dismissible-dismissed-value" => "true"))
end
"The attributes as HTML (the sidebar's)."
menu_attrs_html(attrs) = SafeString(join(" " * hesc(k) * "=\"" * hesc(string(v)) * "\"" for (k, v) in sort!(collect(attrs); by = first)))

"A menu item as the sidebar shows it (Wagtail's `render_component`): a Dict with its label, url, name, icon, classname and attrs."
function render_menu_item(m::MenuItem, req)
    attrs = menu_attrs_for(m.attrs, m.name, req)
    Dict{String,Any}("label" => string(m.label), "url" => m.url isa Function ? m.url() : string(m.url), "name" => m.name,
                     "icon_name" => m.icon_name, "icon" => m.icon_name, "classname" => m.classname, "attrs" => attrs,
                     "attrs_html" => menu_attrs_html(attrs), "order" => m.order)
end
function render_menu_item(m::SubmenuMenuItem, req)
    children = menu_items_for_request(m.menu, req)
    isempty(children) && return nothing
    attrs = menu_attrs_for(m.attrs, m.name, req)
    Dict{String,Any}("label" => string(m.label), "name" => m.name, "icon_name" => m.icon_name, "icon" => m.icon_name,
                     "classname" => m.classname, "children" => children, "url" => get(children[1], "url", ""), "order" => m.order,
                     "attrs" => attrs, "attrs_html" => menu_attrs_html(attrs))
end
render_menu_item(d::AbstractDict, req) = d
render_menu_item(::Nothing, req) = nothing
function render_menu_item(m, req)
    # (anything else with a label and url, and perhaps is_shown: the settings' SettingMenuItems)
    hasproperty(m, :is_shown) || return Dict{String,Any}("label" => string(m.label), "url" => string(m.url))
    nothing
end

"""
    menu_items_for_request(menu, req) -> Vector of Dicts

The items of `menu` the request's user sees (Wagtail's `Menu.menu_items_for_request` and `render_component`): the hook
functions' items (called with the request, or with nothing for a function of no arguments), those whose `is_shown` is
true, in order, after the construct hook's changes.
"""
function menu_items_for_request(menu::Menu, req)
    raw = Tuple{Int,Any}[]
    for (hook_order, f) in get(HOOKS, menu.register_hook_name, Tuple{Int,Any}[])
        it = applicable(f, req) ? f(req) : f()
        it === nothing && continue
        (it isa MenuItem && !menu_item_is_shown(it, req)) && continue
        push!(raw, (menu_item_order(it, hook_order), it))
    end
    sort!(raw; by = first)                                # (stable: items of one order as registered)
    items = Any[]
    for (_, it) in raw
        d = render_menu_item(it, req)
        d === nothing || push!(items, d)
    end
    if menu.construct_hook_name !== nothing
        for f in get_hooks(menu.construct_hook_name)
            f(req, items)
        end
    end
    items
end

"The editor's main menu (Wagtail's `admin_menu`): the `register_admin_menu_item` hook's items, changed by `construct_main_menu`."
const ADMIN_MENU = Menu("register_admin_menu_item"; construct_hook_name = "construct_main_menu")

# The built-in items Wagtail's apps register (wagtail.admin, wagtail.images, wagtail.documents), each for the users with a
# permission it needs.
explorer_menu_item(req) = MenuItem(gettext("Pages"), () -> admin_url("explore_root"); name = "explorer", icon_name = "folder-open-inverse",
                                   order = 100, is_shown = r -> user_has_any_page_permission(r.user, ["add", "change", "publish", "lock", "unlock", "bulk_delete"]))
images_menu_item(req) = MenuItem(gettext("Images"), () -> admin_url("images_index"); name = "images", icon_name = "image", order = 300,
                                 is_shown = r -> user_has_any_permission(image_permission_policy(), r.user, ["add", "change", "delete"]))
documents_menu_item(req) = MenuItem(gettext("Documents"), () -> admin_url("documents_index"); name = "documents", icon_name = "doc-full-inverse",
                                    order = 400, is_shown = r -> user_has_any_permission(document_permission_policy(), r.user, ["add", "change", "delete"]))

"""
The sidebar's Settings menu (Wagtail's `settings_menu`): the `register_settings_menu_item` hooks' items (Collections,
Users, Groups, the settings' SettingMenuItems...), changed by `construct_settings_menu` hooks; shown when it has items.
"""
const SETTINGS_MENU = Menu("register_settings_menu_item"; construct_hook_name = "construct_settings_menu")
settings_menu_item(req) = SubmenuMenuItem(gettext("Settings"), SETTINGS_MENU; name = "settings", icon_name = "cogs", order = 10000)

"""
The sidebar's Reports menu (Wagtail's `reports_menu`, order 9000): the `register_reports_menu_item` hooks' items (the
workflow reports, the site history), changed by `construct_reports_menu` hooks; shown when it has items.
"""
const REPORTS_MENU = Menu("register_reports_menu_item"; construct_hook_name = "construct_reports_menu")
reports_menu_item(req) = SubmenuMenuItem(gettext("Reports"), REPORTS_MENU; name = "reports", icon_name = "site", order = 9000)
"The Reports menu's site history (Wagtail's SiteHistoryReportMenuItem): for users with pages to explore."
site_history_menu_item(req) = MenuItem(gettext("Site history"), () -> admin_url("site_history"); name = "site-history", icon_name = "history",
                                       order = 1000, is_shown = r -> exists(filter(objects(Page); depth = 1)) && explorable_root_page(r.user) !== nothing)

"""
The sidebar's Help menu (Wagtail's `help_menu`, a dismissible submenu, order 11000): the `register_help_menu_item` hooks'
items (the Editor Guide), changed by `construct_help_menu` hooks.
"""
const HELP_MENU = Menu("register_help_menu_item"; construct_hook_name = "construct_help_menu")
help_menu_item(req) = DismissibleSubmenuMenuItem(gettext("Help"), HELP_MENU; name = "help", icon_name = "help", order = 11000)
"""
The Help menu's Editor Guide (Wagtail's, a dismissible item opening in a new tab): Wagtail's guide for editors, which
JuangoCMS's editor follows.
"""
editor_guide_menu_item(req) = DismissibleMenuItem(gettext("Editor Guide"), "https://guide.wagtail.org/";
                                                  name = "editor-guide", icon_name = "help", order = 1100,
                                                  attrs = Dict("target" => "_blank", "rel" => "noreferrer"))

"Register the built-in menu items (once)."
function register_builtin_menu_items!()
    for (f, order) in ((explorer_menu_item, 100), (images_menu_item, 300), (documents_menu_item, 400), (reports_menu_item, 9000),
                       (settings_menu_item, 10000), (help_menu_item, 11000))
        any(g -> g === f, get_hooks("register_admin_menu_item")) || register_hook!(f, "register_admin_menu_item"; order = order)
    end
    for (f, order) in ((locked_pages_menu_item, 700), (workflows_report_menu_item, 800), (workflow_tasks_report_menu_item, 900),
                       (site_history_menu_item, 1000), (aging_pages_menu_item, 1100), (page_types_usage_menu_item, 1200),
                       (search_terms_report_menu_item, 1300))
        any(g -> g === f, get_hooks("register_reports_menu_item")) || register_hook!(f, "register_reports_menu_item"; order = order)
    end
    any(g -> g === editor_guide_menu_item, get_hooks("register_help_menu_item")) || register_hook!(editor_guide_menu_item, "register_help_menu_item"; order = 1100)
end

"""
The user's dismissibles (Wagtail's DismissiblesView, `cmsadmin:dismissibles`): a GET answers their profile's (`{}`
without one, which it doesn't make), a PATCH of a JSON object adds its keys (making the profile if needed).
"""
function dismissibles_view(req::Request)
    if req.method == "GET"
        p = first(filter(objects(UserProfile); user_id = req.user.pk))
        return Juango.JsonResponse(p === nothing || !(p.dismissibles isa AbstractDict) ? Dict{String,Any}() : p.dismissibles)
    end
    req.method == "PATCH" || return HttpResponseNotAllowed(["GET", "PATCH"])
    updates = try
        Juango.JSON.parse(String(copy(req.body)))
    catch
        nothing
    end
    updates isa AbstractDict || return Juango.HttpResponseBadRequest()
    p = get_user_profile(req.user)
    d = p.dismissibles isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in p.dismissibles) : Dict{String,Any}()
    merge!(d, Dict{String,Any}(string(k) => v for (k, v) in updates))
    p.dismissibles = d
    save!(p; update_fields = [:dismissibles])
    Juango.JsonResponse(d)
end
