# The admin's icons (Wagtail's wagtail.admin.icons): an SVG sprite of `<symbol id="icon-<name>">`s, made from the SVG
# templates the `register_icons` hooks list, which admin pages load once (from `sprite/`, kept in the browser's local
# storage) and use as `<svg class="icon icon-<name>"><use href="#icon-<name>"></use></svg>` (the `{% icon %}` tag):
#
#     register_hook!("register_icons") do icons
#         vcat(icons, ["myapp/toucan.svg"])     # a template: <svg id="icon-toucan" xmlns="http://www.w3.org/2000/svg" viewBox="...">
#     end
#
# Juango's icons are Wagtail's (templates/cms/admin/icons/, BSD licence and Font Awesome credits in LICENSE.txt there).

"The icon templates of JuangoCMS's own (Wagtail's register_icons hook in wagtail.admin): every SVG in cms/admin/icons/."
const CMS_ICON_TEMPLATES = sort!([ADMIN_TEMPLATES * "icons/" * f for f in readdir(joinpath(@__DIR__, "..", "..", "templates", "cms", "admin", "icons"))
                                  if endswith(f, ".svg")])
register_default_icons(icons) = vcat(icons, CMS_ICON_TEMPLATES)

const ICON_COMMENT_RE = r"<!--.*?-->"s
"The sprites made so far, by the `register_icons` hooks they were made from (a hook added or taken away makes a new one)."
const ICON_SPRITES = Dict{Vector{UInt},String}()
const ICON_SPRITES_LOCK = ReentrantLock()

"""
    icon_templates() -> Vector{String}

The icon templates in the sprite: what the `register_icons` hooks give, each called with the list so far (sorted).
"""
function icon_templates()
    icons = String[]
    for f in get_hooks("register_icons")
        icons = String[string(i) for i in f(icons)]
    end
    sort!(icons)
end

"""
    icon_sprite() -> String

The admin's icon sprite (Wagtail's get_icons): each icon template rendered as a `<symbol>` (its comments left out), in a
hidden `<svg><defs>`. Made once for each set of `register_icons` hooks.
"""
function icon_sprite()
    key = UInt[objectid(f) for f in get_hooks("register_icons")]
    lock(ICON_SPRITES_LOCK) do
        get!(ICON_SPRITES, key) do
            io = IOBuffer()
            for t in icon_templates()
                s = string(Juango.render_to_string(t, Dict{String,Any}()))
                s = replace(replace(s, "xmlns=\"http://www.w3.org/2000/svg\"" => ""), "svg" => "symbol")
                print(io, strip(replace(s, ICON_COMMENT_RE => "")))
            end
            "<div hidden><svg><defs>" * String(take!(io)) * "</defs></svg></div>"
        end
    end
end
"The sprite's hash (8 hex digits), which its URL carries so that a changed sprite isn't read from the browser's store."
icon_sprite_hash() = bytes2hex(Juango.SHA.sha1(icon_sprite()))[1:8]
"The sprite's URL (Wagtail's `{% icon_sprite_url %}`): `sprite/?h=<hash>`."
icon_sprite_url() = admin_url("sprite") * "?h=" * icon_sprite_hash()
"The sprite (Wagtail's `sprite` view)."
sprite_view(req) = HttpResponse(icon_sprite(); content_type = "image/svg+xml; charset=utf-8")

"""
    icon_html(name; classname = "icon", title = nothing, wrapped = false)

An icon (Wagtail's `{% icon name="..." classname="..." title="..." wrapped=True %}`): `<svg class="icon icon-<name> <classname>">`
using the sprite's symbol, the `title` after it for screen readers, in an `icon-wrapper` span when `wrapped`.
"""
function icon_html(name = nothing; classname = nothing, title = nothing, wrapped = false)
    (name === nothing || isempty(string(name))) && throw(ArgumentError("You must supply an icon name"))
    n = hesc(string(name))
    cls = classname === nothing || isempty(string(classname)) ? "icon" : string(classname)
    s = "<svg class=\"icon icon-" * n * " " * hesc(cls) * "\" aria-hidden=\"true\"><use href=\"#icon-" * n * "\"></use></svg>"
    title === nothing || isempty(string(title)) || (s *= "<span class=\"w-sr-only\">" * hesc(string(title)) * "</span>")
    SafeString(Juango.truthy(wrapped) ? "<span class=\"icon-wrapper\">" * s * "</span>" : s)
end
icon_tag(; name = nothing, classname = nothing, title = nothing, wrapped = false) = icon_html(name; classname, title, wrapped)
icon_tag(name, classname = nothing, title = nothing, wrapped = false) = icon_html(name; classname, title, wrapped)

"The template library `wagtailadmin_tags`: `{% icon %}` and `{% icon_sprite_url %}`."
function cms_admin_tag_library()
    lib = Juango.TagLibrary("wagtailadmin_tags")
    Juango.simple_tag!(icon_tag, lib, "icon")
    Juango.simple_tag!(icon_sprite_url, lib, "icon_sprite_url")
    Juango.simple_tag!(hook_output, lib, "hook_output")                  # (admin_hooks.jl)
    Juango.simple_tag!(search_other, lib, "search_other"; takes_context = true)
    register_ui_component_tags!(lib)                                     # (tables.jl: fragment, classnames, dialog, dropdown, ...)
    lib
end
