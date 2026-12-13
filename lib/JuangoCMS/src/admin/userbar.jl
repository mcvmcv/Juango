# --- the userbar: the editor's links on the site's pages (Wagtail's {% wagtailuserbar %}) --------------------------------
#
#     {% load cms_tags %}             (or {% load wagtailuserbar %})
#     <body>{% wagtailuserbar %} ...  ({% wagtailuserbar "top-left" %}: its corner)
#
# For someone who may use the editor (`cms.access_admin`), a menu of links: to the editor, and on a page (the context's
# `page` or `self`) to the page in the explorer, to edit it and to add a child page, each shown only when they may do
# that. In a preview from the editor's form the edit link is left out (it would lose the form's changes), and in the
# preview panel the userbar is hidden. The hook `construct_wagtail_userbar` gets `(request, items, page)` and may change
# `items`: `UserbarItem`s (`render_userbar_item(item, request)` returning HTML, "" for nothing) or HTML strings.
# The last item is the content checker's "Checks" (content_checker.jl; the only one in the preview panel).

"A userbar item (Wagtail's userbar BaseItem): give your own type a `render_userbar_item(item, request)` method."
abstract type UserbarItem end
"The link to the editor's dashboard (Wagtail's AdminItem)."
struct UserbarAdminItem <: UserbarItem end
"The link to the page's parent in the explorer (Wagtail's ExplorePageItem)."
struct UserbarExplorePageItem <: UserbarItem
    page::Any
end
"The link to edit the page (Wagtail's EditPageItem)."
struct UserbarEditPageItem <: UserbarItem
    page::Any
end
"The link to add a child page (Wagtail's AddPageItem)."
struct UserbarAddPageItem <: UserbarItem
    page::Any
end

"""
The link to edit the object a snippet's preview shows (a revision's, a workflow task's): Wagtail's EditPageItem for an
object that isn't a page (Wagtail has none yet: its test_preview_workflow_show_edit_link_in_userbar is an expected failure).
"""
struct UserbarEditObjectItem <: UserbarItem
    object::Any
    url::String
end
"Mark a request as a preview of `obj` for the userbar (its edit link, when the user may edit it)."
function userbar_preview_object!(req, @nospecialize(obj))
    url = admin_edit_url(obj, req.user)
    url === nothing || (req.meta[:cms_preview_object] = UserbarEditObjectItem(obj, url))
    nothing
end

"The userbar's links' origin (Wagtail's): `//host` of the request, else `WAGTAILADMIN_BASE_URL`, else nothing (relative links)."
function userbar_origin(req)
    if req !== nothing
        h = try
            Juango.get_host(req)
        catch
            nothing
        end
        h === nothing || return "//" * h
    end
    b = get(settings, :WAGTAILADMIN_BASE_URL, nothing)
    b === nothing ? "" : rstrip(string(b), '/')
end
userbar_link(req, url, label) = "<li class=\"w-userbar__item\" role=\"presentation\"><a href=\"" * Juango.escape_html(userbar_origin(req) * url) *
                                "\" target=\"_parent\" role=\"menuitem\">" * Juango.escape_html(label) * "</a></li>"
"Whether the request is the editor's own preview of its form (Wagtail's `request.is_editing`), not a draft's or a revision's."
userbar_is_editing(req) = req !== nothing && get(req.meta, :cms_is_editing, false) === true
userbar_user(req) = req === nothing ? nothing : req.user

"`render_userbar_item(item, request)`: an item's HTML (an `<li>`), or \"\" when it isn't shown."
render_userbar_item(item::AbstractString, req) = string(item)
render_userbar_item(item::SafeString, req) = item.s
render_userbar_item(::UserbarAdminItem, req) = userbar_link(req, admin_url("home"), gettext("Go to JuangoCMS admin"))
function render_userbar_item(item::UserbarExplorePageItem, req)
    item.page.id === nothing && return ""
    parent = get_parent(item.page)
    parent === nothing && return ""
    t = page_permissions(specific(parent), userbar_user(req))
    (can_edit(t) || can_publish_subpage(t)) || return ""
    userbar_link(req, admin_url("explore"; parent_page_id = parent.id), gettext("Show in Explorer"))
end
function render_userbar_item(item::UserbarEditPageItem, req)
    item.page.id === nothing && return ""
    is_preview(req) && userbar_is_editing(req) && return ""       # (a preview of the editor's form)
    can_edit(page_permissions(item.page, userbar_user(req))) || return ""
    userbar_link(req, admin_url("edit"; page_id = item.page.id), gettext("Edit this page"))
end
function render_userbar_item(item::UserbarEditObjectItem, req)
    is_preview(req) && userbar_is_editing(req) && return ""
    userbar_link(req, item.url, fmt("Edit this %(model_name)s", (; model_name = string(modelmeta(typeof(item.object)).verbose_name))))
end
function render_userbar_item(item::UserbarAddPageItem, req)
    item.page.id === nothing && return ""
    can_add_subpage(page_permissions(specific(item.page), userbar_user(req))) || return ""
    userbar_link(req, admin_url("add_subpage"; parent_page_id = item.page.id), gettext("Add a child page"))
end

"""
    userbar_items(request, page) -> Vector{Any}

The userbar's items (Wagtail's Userbar): the editor's link, and for a saved page its explorer, edit and add links (a
revision's preview: the page's, without the add link), then the content checker (the preview panel: only that), then
`construct_wagtail_userbar`'s changes.
"""
function userbar_items(req, @nospecialize(page))
    items = Any[]
    rev_id = req === nothing ? nothing : get(req.meta, :cms_revision_id, nothing)
    if req !== nothing && get(req.meta, :cms_in_preview_panel, false) === true
        push!(items, ContentCheckerItem())                                         # (content_checker.jl)
    elseif page isa Model && is_page(page) && page.id !== nothing
        if rev_id !== nothing
            p = specific(get(objects(Page); id = page.id))
            append!(items, Any[UserbarAdminItem(), UserbarExplorePageItem(p), UserbarEditPageItem(p), ContentCheckerItem()])
        else
            append!(items, Any[UserbarAdminItem(), UserbarExplorePageItem(page), UserbarEditPageItem(page), UserbarAddPageItem(page), ContentCheckerItem()])
        end
    else
        edit = req === nothing ? nothing : get(req.meta, :cms_preview_object, nothing)        # (a snippet's preview)
        append!(items, edit === nothing ? Any[UserbarAdminItem(), ContentCheckerItem()] : Any[UserbarAdminItem(), edit, ContentCheckerItem()])
    end
    for f in get_hooks("construct_wagtail_userbar")
        f(req, items, page)
    end
    items
end

"The userbar's HTML (Wagtail's userbar/base.html, without its static files: the styles are inline)."
function render_userbar(req, @nospecialize(page); position = "bottom-right")
    items = String[s for s in (render_userbar_item(i, req) for i in userbar_items(req, page)) if !isempty(s)]
    hidden = req !== nothing && get(req.meta, :cms_in_preview_panel, false) === true
    io = IOBuffer()
    print(io, "<!-- JuangoCMS user bar embed code -->\n<template id=\"wagtail-userbar-template\">\n<aside", hidden ? " hidden" : "",
          " aria-labelledby=\"wagtail-userbar-trigger\">\n<div class=\"w-userbar w-userbar--", Juango.escape_html(string(position)),
          "\" data-wagtail-userbar data-wagtail-userbar-origin=\"", Juango.escape_html(userbar_origin(req)), "\" part=\"userbar\">\n",
          "<style>.w-userbar{position:fixed;z-index:9999;font:14px sans-serif}.w-userbar--bottom-right{bottom:1em;right:1em}",
          ".w-userbar--bottom-left{bottom:1em;left:1em}.w-userbar--top-right{top:1em;right:1em}.w-userbar--top-left{top:1em;left:1em}",
          ".w-userbar-items{list-style:none;margin:0 0 .5em;padding:.5em;background:#fff;border:1px solid #ccc}.w-userbar-items[hidden]{display:none}",
          ".w-userbar-items a{display:block;padding:.25em .5em}.w-userbar-trigger{border-radius:50%;width:3em;height:3em}</style>\n",
          "<div class=\"w-userbar-nav\">\n<ul aria-labelledby=\"wagtail-userbar-trigger\" class=\"w-userbar-items\" id=\"wagtail-userbar-items\" role=\"menu\" hidden>\n")
    for s in items
        print(io, s, "\n")
    end
    print(io, "</ul>\n<button aria-controls=\"wagtail-userbar-items\" aria-haspopup=\"true\" class=\"w-userbar-trigger\" id=\"wagtail-userbar-trigger\" ",
          "data-wagtail-userbar-trigger><span class=\"w-sr-only\">", Juango.escape_html(gettext("View JuangoCMS quick actions")), "</span></button>\n",
          "</div>\n</div>\n</aside>\n</template>\n<wagtail-userbar></wagtail-userbar>\n",
          # (the custom element: the template in a shadow root, the trigger opening and closing the menu)
          "<script>if(!customElements.get(\"wagtail-userbar\")){customElements.define(\"wagtail-userbar\",class extends HTMLElement{",
          "connectedCallback(){const t=document.getElementById(\"wagtail-userbar-template\");if(!t)return;",
          "const r=this.attachShadow({mode:\"open\"});r.appendChild(t.content.cloneNode(true));",
          "const b=r.querySelector(\"[data-wagtail-userbar-trigger]\"),u=r.querySelector(\"#wagtail-userbar-items\");",
          "if(b&&u)b.addEventListener(\"click\",()=>{u.hidden=!u.hidden;b.setAttribute(\"aria-expanded\",String(!u.hidden));});}});}</script>\n",
          "<!-- end JuangoCMS user bar embed code -->")
    String(take!(io))
end

"The page a template shows, for the userbar (Wagtail's `get_page_instance`): its context's `page`, else `self`."
function userbar_page(ctx)
    for name in ("page", "self")
        v = try
            ctx[name]
        catch
            nothing
        end
        v isa Model && is_page(v) && return v
    end
    nothing
end

"`{% wagtailuserbar %}` (`{% wagtailuserbar \"top-left\" %}`): the userbar, for someone who may use the editor; else nothing."
function wagtailuserbar_tag(ctx, position = "bottom-right")
    req = ctx isa Juango.Context && ctx.request isa Request ? ctx.request : try
        request_of(ctx)
    catch
        nothing
    end
    req === nothing && return ""
    u = req.user
    (u === nothing || !user_has_admin_access(u)) && return ""
    SafeString(render_userbar(req, userbar_page(ctx); position = position))
end

"The template library `wagtailuserbar` (the tag is in `cms_tags` too)."
function cms_userbar_tag_library()
    lib = Juango.TagLibrary("wagtailuserbar")
    Juango.simple_tag!(wagtailuserbar_tag, lib, "wagtailuserbar"; takes_context = true)
    lib
end
