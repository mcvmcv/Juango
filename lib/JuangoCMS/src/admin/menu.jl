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
end
SubmenuMenuItem(label, menu::Menu; name = nothing, icon_name = "", classname = "", order = 1000) =
    SubmenuMenuItem(label, menu, name === nothing ? menu_item_name(label) : string(name), string(icon_name), string(classname), Int(order))

menu_item_is_shown(m::MenuItem, req) = m.is_shown === nothing || m.is_shown(req) === true
# (an item's order: its own, else its hook's when that was given, else 1000)
menu_item_order(m::Union{MenuItem,SubmenuMenuItem}, hook_order) = m.order
menu_item_order(d::AbstractDict, hook_order) = haskey(d, "order") ? Int(d["order"]) : hook_order == 0 ? 1000 : hook_order
menu_item_order(_, hook_order) = hook_order == 0 ? 1000 : hook_order

"A menu item as the sidebar shows it (Wagtail's `render_component`): a Dict with its label, url, name, icon and classname."
render_menu_item(m::MenuItem, req) =
    Dict{String,Any}("label" => string(m.label), "url" => m.url isa Function ? m.url() : string(m.url), "name" => m.name,
                     "icon_name" => m.icon_name, "icon" => m.icon_name, "classname" => m.classname, "attrs" => m.attrs, "order" => m.order)
function render_menu_item(m::SubmenuMenuItem, req)
    children = menu_items_for_request(m.menu, req)
    isempty(children) && return nothing
    Dict{String,Any}("label" => string(m.label), "name" => m.name, "icon_name" => m.icon_name, "icon" => m.icon_name,
                     "classname" => m.classname, "children" => children, "url" => get(children[1], "url", ""), "order" => m.order)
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

"Register the built-in menu items (once)."
function register_builtin_menu_items!()
    for (f, order) in ((explorer_menu_item, 100), (images_menu_item, 300), (documents_menu_item, 400), (settings_menu_item, 10000))
        any(g -> g === f, get_hooks("register_admin_menu_item")) || register_hook!(f, "register_admin_menu_item"; order = order)
    end
end
