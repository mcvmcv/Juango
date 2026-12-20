# Custom admin views as viewsets (Wagtail's wagtail.admin.viewsets.base: ViewSet and ViewSetGroup, the
# register_admin_viewset hook) and a chooser for any model (wagtail.admin.viewsets.chooser.ChooserViewSet: the chooser
# modal's views, a form widget and a StreamField block).
#
#     calendar = AdminViewSet("calendar"; icon = "date", menu_label = "Calendar", add_to_admin_menu = true,
#                             urlpatterns = vs -> [Juango.path("", calendar_index; name = "index")])
#     register_admin_viewset!(calendar)               # /<admin>/calendar/, "cmsadmin:calendar:index"; a sidebar item
#
#     advert_chooser = ChooserViewSet(Advert; name = "advert_chooser", form_fields = [:url, :text])
#     register_hook!(() -> advert_chooser, "register_admin_viewset")
#     @model struct BlogPage <: Page
#         advert = ForeignKey(Advert; null = true, on_delete = :SET_NULL)   # the editor's widget: the chooser's
#         body = StreamField([:advert => ChooserBlock(advert_chooser)])
#     end

"""
A set of admin views registered together (Wagtail's `ViewSet`). `AdminViewSet` is one made with keywords; a viewset of
your own is a struct `<: BaseAdminViewSet` with a `name` field (and as it likes `url_prefix`, `url_namespace`, `icon`,
`menu_label`, `menu_name`, `menu_icon`, `menu_order`, `menu_url`, `menu_hook`, `add_to_admin_menu`, `add_to_settings_menu`
fields) and a method of `get_urlpatterns(vs)`. Its views are methods too, so a subtype changes one by adding a method
for itself (Wagtail's `inject_view_methods`).
"""
abstract type BaseAdminViewSet end

"""
    AdminViewSet(name; url_prefix = name, url_namespace = name, icon = "", urlpatterns = [], menu_label, menu_name,
                 menu_icon = icon, menu_order = 1000, menu_url, menu_hook, add_to_admin_menu = false,
                 add_to_settings_menu = false, on_register)

A viewset of views of your own (Wagtail's `ViewSet`): `urlpatterns` (a vector of `Juango.path`s, or a function of the
viewset returning them) are mounted under the editor's URLs at `url_prefix/`, named `"cmsadmin:<url_namespace>:<name>"`,
each view behind the editor's login (`cms_view`).
With `add_to_admin_menu` (or `add_to_settings_menu`) it has a menu item: `menu_label` (the name, title-cased), linking to
`menu_url` (its first view's URL), in `menu_hook`'s menu when given (another viewset group's submenu, say). `on_register`
is called with the viewset when it's registered.
"""
mutable struct AdminViewSet <: BaseAdminViewSet
    name::String
    url_prefix::String
    url_namespace::String
    icon::String
    urlpatterns::Any
    menu_label::String
    menu_name::String
    menu_icon::String
    menu_order::Int
    menu_url::Any
    menu_hook::Union{Nothing,String}
    add_to_admin_menu::Bool
    add_to_settings_menu::Bool
    on_register::Any
end
function AdminViewSet(name; url_prefix = nothing, url_namespace = nothing, icon = "", urlpatterns = Any[], menu_label = nothing,
                      menu_name = nothing, menu_icon = nothing, menu_order::Integer = 1000, menu_url = nothing, menu_hook = nothing,
                      add_to_admin_menu::Bool = false, add_to_settings_menu::Bool = false, on_register = nothing)
    n = string(name)
    isempty(n) && throw(ImproperlyConfigured("AdminViewSet must provide a `name` property"))
    label = menu_label === nothing ? titlecase(replace(n, r"[_-]+" => " ")) : string(menu_label)
    AdminViewSet(n, string(something(url_prefix, n)), string(something(url_namespace, n)), string(icon), urlpatterns, label,
                 menu_name === nothing ? menu_item_name(label) : string(menu_name), string(something(menu_icon, icon)),
                 Int(menu_order), menu_url, menu_hook === nothing ? nothing : string(menu_hook), add_to_admin_menu, add_to_settings_menu,
                 on_register)
end
Base.show(io::IO, vs::AdminViewSet) = print(io, "AdminViewSet(\"", vs.name, "\")")

# (a viewset's properties: a field of the struct, else the default; Wagtail's cached properties)
avs_get(vs, f::Symbol, default) = hasfield(typeof(vs), f) ? getfield(vs, f) : default
"A viewset's name (Wagtail's `name`): an `ImproperlyConfigured` error when it has none."
function viewset_name(vs::BaseAdminViewSet)
    n = avs_get(vs, :name, nothing)
    (n === nothing || isempty(string(n))) && throw(ImproperlyConfigured("ViewSet $(repr(vs)) must provide a `name` property"))
    string(n)
end
"Where a viewset's URLs go in the editor's (Wagtail's `url_prefix`): its name by default."
viewset_url_prefix(vs::BaseAdminViewSet) = (p = avs_get(vs, :url_prefix, nothing); p === nothing || isempty(string(p)) ? viewset_name(vs) : string(p))
"The namespace of a viewset's URL names, inside the editor's `cmsadmin` (Wagtail's `url_namespace`): its name by default."
viewset_url_namespace(vs::BaseAdminViewSet) = (p = avs_get(vs, :url_namespace, nothing); p === nothing || isempty(string(p)) ? viewset_name(vs) : string(p))
"A viewset's URL patterns (Wagtail's `get_urlpatterns`), relative to its prefix."
get_urlpatterns(vs::BaseAdminViewSet) = Any[]
get_urlpatterns(vs::AdminViewSet) = collect(Any, vs.urlpatterns isa Function ? vs.urlpatterns(vs) : vs.urlpatterns)
"A view's full URL name (Wagtail's `get_url_name`): `\"cmsadmin:<url_namespace>:<view>\"`."
viewset_url_name(vs::BaseAdminViewSet, view) = "cmsadmin:" * viewset_url_namespace(vs) * ":" * string(view)
viewset_url(vs::BaseAdminViewSet, view; kw...) = reverse_url(viewset_url_name(vs, view); kw...)

# --- menu items -------------------------------------------------------------------------------------------------------------

viewset_menu_label(vs::BaseAdminViewSet) = string(avs_get(vs, :menu_label, titlecase(replace(viewset_name(vs), r"[_-]+" => " "))))
viewset_menu_name(vs::BaseAdminViewSet) = string(avs_get(vs, :menu_name, menu_item_name(viewset_menu_label(vs))))
viewset_menu_icon(vs::BaseAdminViewSet) = (i = avs_get(vs, :menu_icon, ""); isempty(i) ? string(avs_get(vs, :icon, "")) : string(i))
viewset_menu_order(vs::BaseAdminViewSet) = Int(avs_get(vs, :menu_order, 1000))
"The URL a viewset's menu item links to (Wagtail's `menu_url`): its first named view's."
function viewset_menu_url(vs::BaseAdminViewSet)
    u = avs_get(vs, :menu_url, nothing)
    u === nothing || return u isa Function ? u() : string(u)
    i = findfirst(p -> p isa Juango.URLPattern && p.name !== nothing, get_urlpatterns(vs))
    i === nothing && throw(ImproperlyConfigured("ViewSet $(repr(vs)) has no named view for its menu item: give it a menu_url"))
    viewset_url(vs, get_urlpatterns(vs)[i].name)
end
"Whether the request's user sees a viewset's menu item (every editor, by default: Wagtail's `is_shown`)."
viewset_menu_is_shown(vs::BaseAdminViewSet, req) = true
"A viewset's menu item (Wagtail's `get_menu_item`)."
viewset_menu_item(vs::BaseAdminViewSet) =
    MenuItem(viewset_menu_label(vs), () -> viewset_menu_url(vs); name = viewset_menu_name(vs), icon_name = viewset_menu_icon(vs),
             order = viewset_menu_order(vs), is_shown = req -> viewset_menu_is_shown(vs, req))
"The hook a viewset's menu item goes to (Wagtail's `menu_hook`), or nothing for none."
function viewset_menu_hook(vs::BaseAdminViewSet)
    h = avs_get(vs, :menu_hook, nothing)
    h === nothing || return string(h)
    avs_get(vs, :add_to_settings_menu, false) === true && return "register_settings_menu_item"
    avs_get(vs, :add_to_admin_menu, false) === true && return "register_admin_menu_item"
    nothing
end

"""
    on_register!(vs)

What registering a viewset does besides adding its URLs (Wagtail's `on_register`): its menu item, and for a
ChooserViewSet its widget for foreign keys to its model. A method for a viewset type of your own can do more (call
`default_on_register!(vs)` for this).
"""
on_register!(vs::BaseAdminViewSet) = default_on_register!(vs)
function default_on_register!(vs::BaseAdminViewSet)
    h = viewset_menu_hook(vs)
    h === nothing || register_hook!(req -> viewset_menu_item(vs), h; order = viewset_menu_order(vs))
    f = avs_get(vs, :on_register, nothing)
    f === nothing || f(vs)
    nothing
end

# --- groups -------------------------------------------------------------------------------------------------------------------

"""
    ViewSetGroup(items; menu_label, menu_icon = "folder-open-inverse", menu_name, menu_order = 1000, submenu_hook,
                 add_to_admin_menu = true, add_to_settings_menu = false)

Viewsets under one menu item with a submenu (Wagtail's `ViewSetGroup`): each viewset of `items` (an `AdminViewSet`, a
viewset of your own, a ChooserViewSet, a ModelViewSet or a snippet's) is registered with its item in the submenu
(in their menu order, those of the same order in the order of `items`), followed by the items of the same order that
other code puts in `submenu_hook` (a viewset's `menu_hook`, or `register_hook!`). `menu_label` defaults to the first viewset's label.
"""
struct ViewSetGroup
    items::Vector{Any}
    menu_label::String
    menu_icon::String
    menu_name::String
    menu_order::Int
    submenu_hook::String
    add_to_admin_menu::Bool
    add_to_settings_menu::Bool
end
function ViewSetGroup(items; menu_label = nothing, menu_icon = "folder-open-inverse", menu_name = nothing, menu_order::Integer = 1000,
                      submenu_hook = nothing, add_to_admin_menu::Bool = true, add_to_settings_menu::Bool = false)
    its = collect(Any, items)
    isempty(its) && throw(ImproperlyConfigured("A ViewSetGroup needs at least one viewset"))
    label = menu_label !== nothing ? string(menu_label) : its[1] isa ModelViewSet ? its[1].menu_label : viewset_menu_label(its[1])
    name = menu_name === nothing ? menu_item_name(label) : string(menu_name)
    ViewSetGroup(its, label, string(menu_icon), name, Int(menu_order), string(something(submenu_hook, "register_viewset_group_" * name * "_items")),
                 add_to_admin_menu && !add_to_settings_menu, add_to_settings_menu)
end

# --- registering ----------------------------------------------------------------------------------------------------------------

"The registered viewsets of `BaseAdminViewSet` types (ModelViewSets are in `VIEWSETS`)."
const ADMIN_VIEWSETS = Any[]
"The viewsets and groups registered, so a hook's are registered once however many times the URLs are built."
const REGISTERED_ADMIN_VIEWSETS = IdDict{Any,Bool}()

"""
    register_admin_viewset!(x) -> x

Register a viewset (Wagtail's `register_admin_viewset` hook does this with what its functions return): an
`AdminViewSet` or other `BaseAdminViewSet` (its URLs under the editor's, then `on_register!`), a `ViewSetGroup`, a
`ModelViewSet` (`register_viewset!`), a snippet's viewset (`register_snippet`), a `ModelViewSetGroup`, or a vector of
these. The functions of the `register_admin_viewset` hook are called when `cms_admin_urls()` builds the URLs; each
result is registered once.
"""
function register_admin_viewset!(vs::BaseAdminViewSet; menu_hook = nothing, menu_order = nothing)
    haskey(REGISTERED_ADMIN_VIEWSETS, vs) && return vs
    REGISTERED_ADMIN_VIEWSETS[vs] = true
    pats = Any[Juango.wrap_view(p, cms_view) for p in get_urlpatterns(vs)]     # (the editor's views: its login and access)
    lock(Juango.REVERSE_LOCK) do
        push!(VIEWSET_PATTERNS, Juango.path(viewset_url_prefix(vs) * "/", Juango.include_urls(pats; namespace = viewset_url_namespace(vs))))
        push!(ADMIN_VIEWSETS, vs)
        empty!(Juango.REVERSE_CACHE)
        empty!(Juango.NAMESPACE_CACHE)
    end
    if menu_hook === nothing
        on_register!(vs)
    else
        # (in a group: its item in the group's submenu, and none of its own)
        register_hook!(req -> viewset_menu_item(vs), menu_hook; order = something(menu_order, viewset_menu_order(vs)))
        vs isa ChooserViewSet && chooser_on_register!(vs)
    end
    vs
end
function register_admin_viewset!(vs::ModelViewSet; menu_hook = nothing, menu_order = nothing)
    haskey(REGISTERED_ADMIN_VIEWSETS, vs) && return vs
    REGISTERED_ADMIN_VIEWSETS[vs] = true
    if menu_hook !== nothing
        vs.add_to_admin_menu = false
        vs.add_to_settings_menu = false
    end
    vs.templates == "snippets" ? register_snippet(vs) : register_viewset!(vs)
    menu_hook === nothing || register_hook!(ViewSetMenuItem(vs), menu_hook; order = something(menu_order, vs.menu_order))
    vs
end
function register_admin_viewset!(g::ModelViewSetGroup)
    haskey(REGISTERED_ADMIN_VIEWSETS, g) && return g
    REGISTERED_ADMIN_VIEWSETS[g] = true
    register_viewset_group!(g)
end
function register_admin_viewset!(g::ViewSetGroup)
    haskey(REGISTERED_ADMIN_VIEWSETS, g) && return g
    REGISTERED_ADMIN_VIEWSETS[g] = true
    for it in g.items
        # (the group's items before the hook's other items of the same menu order, as Wagtail's ViewSetGroup)
        register_admin_viewset!(it; menu_hook = g.submenu_hook, menu_order = it isa ModelViewSet ? it.menu_order : -1)
    end
    item = req -> SubmenuMenuItem(g.menu_label, Menu(g.submenu_hook); name = g.menu_name, icon_name = g.menu_icon, order = g.menu_order)
    g.add_to_settings_menu && register_hook!(item, "register_settings_menu_item"; order = g.menu_order)
    g.add_to_admin_menu && register_hook!(item, "register_admin_menu_item"; order = g.menu_order)
    g
end
register_admin_viewset!(xs::AbstractVector) = (foreach(register_admin_viewset!, xs); xs)
register_admin_viewset!(::Nothing) = nothing

"Register what the `register_admin_viewset` hook's functions return (`cms_admin_urls()` calls this)."
function register_hook_admin_viewsets!()
    for f in get_hooks("register_admin_viewset")
        register_admin_viewset!(applicable(f) ? f() : f(nothing))
    end
    nothing
end

# --- ChooserViewSet ---------------------------------------------------------------------------------------------------------------

"""
    ChooserViewSet(model; name, url_prefix = name, url_namespace = name, icon = "snippet", choose_one_text = "Choose",
                   choose_another_text = "Choose another", edit_item_text = "Edit", page_title = choose_one_text,
                   per_page = 10, ordering, get_object_list, search_fields, preserve_url_parameters = ["multiple"],
                   url_filter_parameters = [], register_widget = true, creation_form_class, form_fields,
                   exclude_form_fields, search_tab_label = "Search", create_action_label = "Create",
                   create_action_clicked_label, creation_tab_label, permission_policy)

A chooser modal for a model's objects (Wagtail's `ChooserViewSet`): its views are `choose` (the listing, a modal step),
`choose_results` (the listing's results, when searched or paged), `chosen` (`chosen/<pk>/`: the object chosen, as
`{"step": "chosen", "result": {"id", "title", "edit_url"}}`), `chosen_multiple` (`?id=...&id=...`, for
`?multiple=1`) and `create` (the "Create" tab's form). The objects are `get_object_list` (a function of the request,
or of nothing) or all of them, in `ordering` (else the model's, else by key), searched by `?q=` in `search_fields`, and
filtered by the request's `url_filter_parameters` (field lookups); `preserve_url_parameters` are kept on the modal's
links. The create form is `creation_form_class` (a function `(; data, files) -> form` whose `save!` makes the object),
else a model form of `form_fields` / `exclude_form_fields` (no "Create" tab without one of these), for users the model's
permission policy lets add.

`widget_class(vs)` is its form widget (`AdminChooserWidget`, also `chooser_widget(vs; linked_fields)`), the editor's
widget for foreign keys to the model when `register_widget`; `ChooserBlock(vs)` is a StreamField block choosing with it
(Wagtail's `get_block_class`).
"""
mutable struct ChooserViewSet <: BaseAdminViewSet
    model::Any
    name::String
    url_prefix::String
    url_namespace::String
    icon::String
    choose_one_text::String
    choose_another_text::String
    edit_item_text::String
    page_title::String
    per_page::Int
    ordering::Any
    get_object_list::Any
    search_fields::Vector{String}
    preserve_url_parameters::Vector{String}
    url_filter_parameters::Vector{String}
    register_widget::Bool
    creation_form_class::Any
    form_fields::Any
    exclude_form_fields::Any
    search_tab_label::String
    create_action_label::String
    create_action_clicked_label::Union{Nothing,String}
    creation_tab_label::Union{Nothing,String}
    permission_policy::Any
end
function ChooserViewSet(@nospecialize(model); name = nothing, url_prefix = nothing, url_namespace = nothing, icon = "snippet",
                        choose_one_text = gettext("Choose"), choose_another_text = gettext("Choose another"), edit_item_text = gettext("Edit"),
                        page_title = nothing, per_page::Integer = 10, ordering = nothing, get_object_list = nothing, search_fields = String[],
                        preserve_url_parameters = ["multiple"], url_filter_parameters = String[], register_widget::Bool = true,
                        creation_form_class = nothing, form_fields = nothing, exclude_form_fields = nothing, search_tab_label = gettext("Search"),
                        create_action_label = gettext("Create"), create_action_clicked_label = nothing, creation_tab_label = nothing,
                        permission_policy = nothing)
    T = model isa AbstractString ? Juango.get_model(model) : model
    n = name === nothing ? lowercase(string(nameof(T))) * "_chooser" : string(name)
    ChooserViewSet(T, n, string(something(url_prefix, n)), string(something(url_namespace, n)), string(icon), string(choose_one_text),
                   string(choose_another_text), string(edit_item_text), string(something(page_title, choose_one_text)), Int(per_page),
                   ordering, get_object_list, String[string(f) for f in search_fields], String[string(p) for p in preserve_url_parameters],
                   String[string(p) for p in url_filter_parameters], register_widget, creation_form_class, form_fields, exclude_form_fields,
                   string(search_tab_label), string(create_action_label),
                   create_action_clicked_label === nothing ? nothing : string(create_action_clicked_label),
                   creation_tab_label === nothing ? nothing : string(creation_tab_label), permission_policy)
end
Base.show(io::IO, vs::ChooserViewSet) = print(io, "ChooserViewSet(", nameof(vs.model), ", \"", vs.name, "\")")
viewset_menu_hook(::ChooserViewSet) = nothing

function on_register!(vs::ChooserViewSet)
    default_on_register!(vs)
    chooser_on_register!(vs)
end
"(Wagtail's ChooserViewSet.on_register: the widget for foreign keys to the model.)"
function chooser_on_register!(vs::ChooserViewSet)
    vs.register_widget && register_form_field_override(:fk; to = vs.model, override = Dict(:widget => widget_class(vs)))
    nothing
end

"The chooser's permission policy: its own, else the model's registered one (Wagtail's `policy_registry`)."
chooser_policy(vs::ChooserViewSet) = something(vs.permission_policy, permission_policy_for(vs.model))
chooser_can_create(vs::ChooserViewSet, req) = chooser_has_creation_form(vs) && user_has_permission(chooser_policy(vs), req.user, "add")
chooser_has_creation_form(vs::ChooserViewSet) = vs.creation_form_class !== nothing || vs.form_fields !== nothing || vs.exclude_form_fields !== nothing

"The request's preserved parameters as a query string (`?multiple=1&url=...`), or \"\"."
function chooser_preserved_query(vs::ChooserViewSet, req)
    ps = [(k, v) for k in vs.preserve_url_parameters for v in Juango.getlist(req.GET, k)]
    isempty(ps) ? "" : "?" * join([Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in ps], "&")
end
with_query(url, q) = isempty(q) ? url : url * (occursin('?', url) ? "&" * q[2:end] : q)

"The objects the chooser lists (Wagtail's `get_object_list`, its ordering, `url_filter_parameters` and search)."
function chooser_object_list(vs::ChooserViewSet, req)
    f = vs.get_object_list
    qs = f === nothing ? objects(vs.model) : applicable(f, req) ? f(req) : applicable(f) ? f() : f(vs, req)
    qs = if vs.ordering !== nothing
        order_by(qs, (vs.ordering isa AbstractVector || vs.ordering isa Tuple ? collect(vs.ordering) : [vs.ordering])...)
    else
        o = modelmeta(vs.model).ordering
        isempty(o) ? order_by(qs, "pk") : qs
    end
    filters = Pair{Symbol,Any}[Symbol(p) => req.GET[p] for p in vs.url_filter_parameters if haskey(req.GET, p)]
    isempty(filters) || (qs = filter(qs; filters...))
    q = strip(get(req.GET, "q", ""))
    if !isempty(q) && !isempty(vs.search_fields)
        cond = reduce(|, [Q(; Symbol(f, "__icontains") => q) for f in vs.search_fields])
        qs = filter(qs, cond)
    end
    qs
end

chooser_display_title(vs::ChooserViewSet, @nospecialize(obj)) = string(obj)
"What a chosen object's response carries (Wagtail's `get_chosen_response_data`): its key, title and edit URL."
chooser_response_data(vs::ChooserViewSet, req, @nospecialize(obj)) =
    Dict{String,Any}("id" => Juango.pk_string(obj), "title" => chooser_display_title(vs, obj),
                     "edit_url" => get_edit_url(AdminURLFinder(req.user), obj))
chooser_chosen_response(vs::ChooserViewSet, req, @nospecialize(obj)) =
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen", "result" => isempty(get(req.GET, "multiple", "")) ?
                                         chooser_response_data(vs, req, obj) : Any[chooser_response_data(vs, req, obj)]))

"The create tab's form (Wagtail's `get_creation_form`), or nothing."
function chooser_creation_form(vs::ChooserViewSet, req)
    data, files = req.method in ("POST", "PUT") ? (req.POST, req.FILES) : (nothing, nothing)
    vs.creation_form_class === nothing || return vs.creation_form_class(; data, files)
    chooser_has_creation_form(vs) || return nothing
    kw = vs.form_fields === nothing ? (; exclude = Symbol[Symbol(f) for f in something(vs.exclude_form_fields, Symbol[])]) :
                                      (; fields = Symbol[Symbol(f) for f in vs.form_fields])
    Juango.ModelForm(vs.model; data, files, kw...)
end
function chooser_creation_form_html(vs::ChooserViewSet, req, form)
    form === nothing && return ""
    render_fragment(req, "generic/chooser/model_creation_form.html",
                    Dict{String,Any}("creation_form" => form, "create_action_url" => with_query(viewset_url(vs, "create"), chooser_preserved_query(vs, req)),
                                     "create_action_label" => vs.create_action_label, "create_action_clicked_label" => vs.create_action_clicked_label))
end

function chooser_context(vs::ChooserViewSet, req)
    paginator = Juango.Paginator(chooser_object_list(vs, req), vs.per_page)
    p = tryparse(Int, get(req.GET, "p", "1"))
    (p === nothing || p < 1 || p > max(paginator.num_pages, 1)) && throw(Http404("Invalid page"))
    page_obj = Juango.page(paginator, p)
    keep = chooser_preserved_query(vs, req)
    results_url = with_query(viewset_url(vs, "choose_results"), keep)
    q = strip(get(req.GET, "q", ""))
    qwith(n) = with_query(results_url, "?" * join([Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in (("q", q), ("p", string(n))) if !isempty(v)], "&"))
    multiple = !isempty(get(req.GET, "multiple", ""))
    rows = Any[Dict{String,Any}("object" => o, "title" => chooser_display_title(vs, o), "pk" => Juango.pk_string(o),
                                "chosen_url" => with_query(viewset_url(vs, "chosen"; pk = Juango.Admin.admin_pk(o)), keep)) for o in page_obj.object_list]
    can_create = chooser_can_create(vs, req)
    Dict{String,Any}("results" => page_obj, "rows" => rows, "query_string" => q, "search_query" => q, "is_searching" => !isempty(q),
                     "is_searchable" => !isempty(vs.search_fields), "header_icon" => vs.icon, "icon" => vs.icon, "show_status" => false,
                     "snippet_type_name" => string(modelmeta(vs.model).verbose_name_plural), "title" => vs.page_title, "subtitle" => nothing,
                     "results_url" => results_url, "is_multiple_choice" => multiple,
                     "chosen_multiple_url" => multiple ? with_query(viewset_url(vs, "chosen_multiple"), keep) : nothing,
                     "search_tab_label" => vs.search_tab_label, "creation_tab_label" => something(vs.creation_tab_label, vs.create_action_label),
                     "can_create" => can_create, "add_url" => nothing, "locale_choices" => Any[], "locale" => "",
                     "prev_url" => page_obj.has_previous ? qwith(page_obj.number - 1) : nothing,
                     "next_page_url" => page_obj.has_next ? qwith(page_obj.number + 1) : nothing)
end

function chooser_choose_view(vs::ChooserViewSet, req::Request)
    ctx = chooser_context(vs, req)
    ctx["creation_form_html"] = ctx["can_create"] ? SafeString(chooser_creation_form_html(vs, req, chooser_creation_form(vs, req))) : ""
    modal_response(req, "generic/chooser/model_chooser.html", ctx; json_data = Dict{String,Any}("step" => "choose"))
end
chooser_choose_results_view(vs::ChooserViewSet, req::Request) =
    render_admin(req, "generic/chooser/model_chooser_results.html", ""; (Symbol(k) => v for (k, v) in chooser_context(vs, req))...)
function chooser_chosen_view(vs::ChooserViewSet, req::Request; pk)
    key = Juango.parse_pk(vs.model, Juango.Admin.admin_unquote(string(pk)))
    obj = key === nothing ? nothing : first(filter(objects(vs.model); pk = key))
    obj === nothing && throw(Http404("No $(modelmeta(vs.model).verbose_name) with key $pk"))
    chooser_chosen_response(vs, req, obj)
end
function chooser_chosen_multiple_view(vs::ChooserViewSet, req::Request)
    keys = Any[k for k in (Juango.parse_pk(vs.model, s) for s in Juango.getlist(req.GET, "id")) if k !== nothing]
    objs = isempty(keys) ? Any[] : collect(filter(objects(vs.model); pk__in = keys))
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen", "result" => Any[chooser_response_data(vs, req, o) for o in objs]))
end
function chooser_create_view(vs::ChooserViewSet, req::Request)
    chooser_can_create(vs, req) || throw(Juango.PermissionDenied())
    form = chooser_creation_form(vs, req)
    if req.method == "POST" && Juango.is_valid(form)
        obj = save!(form)
        return chooser_chosen_response(vs, req, obj)
    end
    Juango.JsonResponse(Dict{String,Any}("step" => "reshow_creation_form", "htmlFragment" => chooser_creation_form_html(vs, req, form)))
end

struct ChooserViewSetView
    f::Any
    vs::ChooserViewSet
end
(v::ChooserViewSetView)(req; kw...) = v.f(v.vs, req; kw...)
function get_urlpatterns(vs::ChooserViewSet)
    v(f) = ChooserViewSetView(f, vs)
    Any[Juango.path("", v(chooser_choose_view); name = "choose"),
        Juango.path("results/", v(chooser_choose_results_view); name = "choose_results"),
        Juango.path("chosen/<str:pk>/", v(chooser_chosen_view); name = "chosen"),
        Juango.path("chosen-multiple/", v(chooser_chosen_multiple_view); name = "chosen_multiple"),
        Juango.path("create/", v(chooser_create_view); name = "create")]
end

# --- the widget ---------------------------------------------------------------------------------------------------------------------

"""
    AdminChooserWidget(viewset; linked_fields = Dict())

A ChooserViewSet's form widget (Wagtail's `viewset.widget_class`, a BaseChooser): a hidden input of the chosen object's
key, its title, and buttons to choose one in the viewset's modal and to clear it. `linked_fields` maps URL parameters
of the modal to the CSS selectors of form fields whose values they take when it opens (`Dict("url" => "#id_cool_url")`:
for the viewset's `url_filter_parameters`).
"""
struct AdminChooserWidget <: Juango.AbstractWidget
    viewset::ChooserViewSet
    linked_fields::Dict{String,Any}
end
AdminChooserWidget(vs::ChooserViewSet; linked_fields = Dict{String,Any}()) =
    AdminChooserWidget(vs, Dict{String,Any}(string(k) => v for (k, v) in linked_fields))
"`widget_class(vs)`: the ChooserViewSet's widget as a constructor (`widget_class(vs)(; linked_fields)`), as Wagtail's."
widget_class(vs::ChooserViewSet) = (; linked_fields = Dict{String,Any}()) -> AdminChooserWidget(vs; linked_fields)
"`chooser_widget(vs; linked_fields)`: a ChooserViewSet's form widget."
chooser_widget(vs::ChooserViewSet; linked_fields = Dict{String,Any}()) = AdminChooserWidget(vs; linked_fields)
widget_icon(w::AdminChooserWidget) = w.viewset.icon
function chooser_object_of_value(@nospecialize(T), value)
    value isa Model && return value
    (value === nothing || value == "") && return nothing
    k = Juango.parse_pk(T, value isa AbstractString ? value : string(value))
    k === nothing ? nothing : first(filter(objects(T); pk = k))
end
"The chooser widget's HTML (Wagtail's BaseChooser `render_html` and its adapter's `modalUrl` and `linkedFields`)."
function admin_chooser_html(vs::ChooserViewSet, name, value; linked_fields = Dict{String,Any}(), id = name)
    obj = chooser_object_of_value(vs.model, value)
    edit_url = obj === nothing ? nothing : get_edit_url(AdminURLFinder(), obj)
    "<div class=\"chooser model-chooser" * (obj === nothing ? " blank" : "") * "\" data-chooser=\"model\" data-chooser-url=\"" *
        hesc(viewset_url(vs, "choose")) * "\" data-choose-label=\"" * hesc(vs.choose_one_text) * "\" data-change-label=\"" *
        hesc(vs.choose_another_text) * "\"" *
        (isempty(linked_fields) ? "" : " data-linked-fields=\"" * hesc(Juango.JSON.json(linked_fields)) * "\"") * ">" *
        "<svg class=\"icon icon-" * hesc(vs.icon) * " icon\" aria-hidden=\"true\"><use href=\"#icon-" * hesc(vs.icon) * "\"></use></svg>" *
        "<input type=\"hidden\" name=\"" * hesc(name) * "\" id=\"" * hesc(id) * "\" value=\"" * hesc(obj === nothing ? "" : Juango.pk_string(obj)) * "\">" *
        "<span class=\"chooser-title\">" * hesc(obj === nothing ? "" : chooser_display_title(vs, obj)) * "</span> " *
        "<button type=\"button\" class=\"button button-small chooser-choose\">" * hesc(obj === nothing ? vs.choose_one_text : vs.choose_another_text) * "</button> " *
        (edit_url === nothing ? "" : "<a class=\"button button-small button-secondary chooser-edit\" href=\"" * hesc(edit_url) * "\" target=\"_blank\" rel=\"noreferrer\">" * hesc(vs.edit_item_text) * "</a> ") *
        "<button type=\"button\" class=\"button button-small button-secondary chooser-clear\">" * hesc(gettext("Clear")) * "</button></div>"
end
function Juango.render(w::AdminChooserWidget, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    id = attrs !== nothing && haskey(attrs, "id") ? string(attrs["id"]) : name
    SafeString(admin_chooser_html(w.viewset, name, value; linked_fields = w.linked_fields, id))
end
Juango.value_from_datadict(w::AdminChooserWidget, data, files, name) = (v = get(data, name, nothing); v === nothing || v == "" ? nothing : v)

# --- the block ---------------------------------------------------------------------------------------------------------------------

"""
    ChooserBlock(viewset; required = true, kw...)

A StreamField block choosing an object of a ChooserViewSet's model with its chooser (Wagtail's
`viewset.get_block_class()`): stored as the object's key, its value the object (nothing when it's gone).
"""
struct ChooserBlock <: Block
    viewset::ChooserViewSet
    meta::BlockMeta
end
ChooserBlock(vs::ChooserViewSet; required = true, kw...) = ChooserBlock(vs, BlockMeta((; required, icon = vs.icon, kw...)))
"`get_block_class(vs)`: a ChooserViewSet's block as a constructor (`get_block_class(vs)(; required = false)`)."
get_block_class(vs::ChooserViewSet) = (; kw...) -> ChooserBlock(vs; kw...)
chooser_model(b::ChooserBlock) = b.viewset.model
function to_python(b::ChooserBlock, v)
    v isa Model && return v
    T = chooser_model(b)
    k = snippet_key(T, v)
    k === nothing ? nothing : first(filter(objects(T); pk = k))
end
function bulk_to_python(b::ChooserBlock, vs)
    T = chooser_model(b)
    ks = Any[snippet_key(T, v) for v in vs]
    wanted = unique!(Any[k for k in ks if k !== nothing])
    found = Dict{Any,Any}()
    isempty(wanted) || for s in filter(objects(T); pk__in = wanted)
        found[s.pk] = s
    end
    Any[k === nothing ? nothing : get(found, k, nothing) for k in ks]
end
get_prep_value(b::ChooserBlock, v) = v isa Model ? v.pk : v
normalize(b::ChooserBlock, v) = v isa Model || v === nothing ? v : to_python(b, v)
function Juango.clean(b::ChooserBlock, v)
    s = normalize(b, v)
    if s === nothing
        block_required(b) && !is_deferred_validation() && throw(ValidationError(gettext("This field is required."); code = "required"))
        return nothing
    end
    s
end
render_basic(b::ChooserBlock, v; context = nothing) = v === nothing ? "" : Juango.escape_html(string(v))
extract_references(b::ChooserBlock, v) = v === nothing ? Any[] : Any[(chooser_model(b), Juango.pk_string(v), "", "")]
get_api_representation(b::ChooserBlock, v; context = nothing) = v isa Model ? v.pk : v
value_from_datadict(b::ChooserBlock, data, files, prefix) = chooser_value_from_datadict(b, data, prefix)
Juango.render_form(b::ChooserBlock, value, prefix; errors = nothing) =
    "<div class=\"block-field block-chooser" * (errors === nothing ? "" : " error") * "\">" *
        admin_chooser_html(b.viewset, prefix, value isa Model ? value : nothing) * help_html(b) * errors_html(errors) * "</div>"
"`chooser_block_widget(block)`: a ChooserBlock's widget (Wagtail's `block.widget`)."
chooser_block_widget(b::ChooserBlock) = AdminChooserWidget(b.viewset)
