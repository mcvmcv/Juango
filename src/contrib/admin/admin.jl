# Automatic admin ------------------------------------------------------------------------------
#
#     Admin.register!(Post; list_display=[:title, :author, :published], search_fields=[:title],
#                     list_filter=[:published, :author], date_hierarchy=:created,
#                     list_editable=[:published], prepopulated_fields=Dict(:slug => [:title]),
#                     inlines=[Admin.TabularInline(Comment; fields=[:name, :body])],
#                     actions=[Admin.action(make_published; description="Publish selected posts")])
#     urlpatterns = [path("admin/", Admin.urls()), ...]

module Admin

using ..Juango
import ..Juango: take_string!, Model, Field, Request, modelmeta, attname, label, findfield, related_model, format_date,
                 SafeString, escape_html, render, NOTFOUND, tattr, urlencode, QueryDict, User, AbstractUser, LoginView,
                 make_password, set_unusable_password!, reverse_relations, Paginator, page, Http404,
                 ProtectedError, RestrictedError, staff_member_required, message!, reverse_url, get_absolute_url, absolute_url, model_name,
                 HttpResponse, LogEntry, log_action!, ADDITION, CHANGE, DELETION, get_for_model, management_form
using Dates

# --- options -----------------------------------------------------------------------------------

"""
Where an action is offered (Django's `ActionLocation`): `Admin.ActionLocation.CHANGE_LIST` (the change list's
action bar) and `Admin.ActionLocation.CHANGE_FORM` (an object's change page).
"""
const ActionLocation = (CHANGE_LIST = :CHANGE_LIST, CHANGE_FORM = :CHANGE_FORM)

"""
    Admin.action(f; name = string(nameof(f)), description = nothing, description_plural = nothing,
                 permissions = nothing, location = Admin.ActionLocation.CHANGE_LIST, confirm = false)

An admin action (Django's `@admin.action`). `f(admin, req, queryset)` runs on the selected objects and may return
an `HttpResponse` (a file download, a redirect); otherwise the page is shown again.

* `description`: its label (default: the name with spaces, capitalized); `description_plural` the change list's
  label (default `description`), the change form using `description`. Both may hold `%(verbose_name)s` and
  `%(verbose_name_plural)s`.
* `permissions = [:change]`: offered only to users with one of them (`:view`, `:add`, `:change`, `:delete`, as the
  ModelAdmin's `has_<p>_permission`; another name `p` asks the ModelAdmin's `has_<p>_permission = req -> Bool`, else
  the model permission `<app>.<p>_<model>`). Without `permissions`, everyone who sees the page gets it, as Django's.
  (`permission = :change` is the same as `permissions = [:change]`.)
* `location`: `Admin.ActionLocation.CHANGE_LIST` (the default), `CHANGE_FORM` (an object's change page, on that
  object), or both in a list.
* `confirm = true`: the user confirms on an intermediate page first (Juango's own).
"""
struct AdminAction
    name::String
    func::Function
    description::String
    permissions::Union{Nothing,Vector{Symbol}}
    confirm::Bool
    plural_description::String
    locations::Vector{Symbol}
end
function action(f::Function; name = string(nameof(f)), description = nothing, description_plural = nothing, permissions = nothing,
                permission = nothing, confirm = false, location = ActionLocation.CHANGE_LIST)
    name = string(name)
    startswith(name, "#") && throw(ArgumentError("give anonymous action functions a name: Admin.action(f; name=\"...\")"))
    perms = permissions === nothing ? (permission === nothing ? nothing : [Symbol(permission)]) : Symbol[Symbol(p) for p in permissions]
    locs = Symbol[Symbol(uppercase(string(l))) for l in (location isa Union{Symbol,AbstractString} ? (location,) : location)]
    for l in locs
        l in values(ActionLocation) || throw(ArgumentError("Admin.action: unknown location '$l' (Admin.ActionLocation.CHANGE_LIST or CHANGE_FORM)"))
    end
    desc = description === nothing ? uppercasefirst(replace(name, '_' => ' ')) : string(description)
    AdminAction(name, f, desc, perms, confirm, description_plural === nothing ? desc : string(description_plural), locs)
end
"The action under another name (`AdminSite.add_action(f, name)`)."
renamed(a::AdminAction, name) = AdminAction(string(name), a.func, a.description, a.permissions, a.confirm, a.plural_description, a.locations)
to_action(a::AdminAction) = a
to_action(f::Function) = action(f)
"The built-in \"Delete selected\" action's function (defined with the change list's actions)."
function delete_selected end

"""
    TabularInline(Model; fields=nothing, extra=1, can_delete=true, fk=nothing, max_num=1000, ordering=[], ...)
    StackedInline(...)

Edit related objects on the parent's change page: a table row per object, or a stacked
form per object. `ordering` orders the inline's objects (else the model's Meta.ordering), as Django's.
Django's InlineModelAdmin options too:
- `exclude`, `readonly_fields` (shown as values, not inputs), and the hooks `get_exclude`,
  `get_readonly_fields = (req, obj) -> names`;
- `min_num`, and `get_extra`, `get_min_num`, `get_max_num = (req, obj) -> n`;
- `verbose_name`, `verbose_name_plural` (default: the model's; a `verbose_name` alone gets an "s");
- `show_change_link = true`: a link to each saved object's own change page, when the admin has its model;
- `classes = ["collapse"]`: CSS classes on the inline's group;
- `has_view_permission`, `has_add_permission`, `has_change_permission`,
  `has_delete_permission = (req, obj) -> Bool` (`obj` is the parent, or `nothing` on the add page);
  by default the model permissions. Without change permission the objects are shown read-only;
- `fieldsets = ["" => [:a, :b], "More" => [:c]]` (or the `get_fieldsets = (req, obj) -> ...` hook): the fields, and a
  stacked inline's groups;
- `form = (; data, instance, prefix, initial) -> form`: each row's form (as `modelformset_factory`'s), and
  `get_formset = (req, obj; options...) -> formset factory` (e.g. `inlineformset_factory(Parent, Model; options..., widgets)`);
- `raw_id_fields`, `autocomplete_fields`: foreign keys as an id box or a search box, as the change form's;
- `inlines = [TabularInline(Well)]` (a `StackedInline` only): inlines of each row's own children, shown inside the row,
  validated and saved with the rest, to any depth (as django-nested-admin; prefixes such as `plate_set-0-well_set-0-row`);
- `template = "myapp/inline.html"`: the inline group's own template (Django's InlineModelAdmin.template), in place
  of `admin/inline_group.html` (the context has `inline`, with `inline.forms`, `inline.management_form` ...).
"""
struct InlineAdmin
    model::Any
    fields::Union{Nothing,Vector{Symbol}}
    extra::Int
    can_delete::Bool
    fk::Union{Nothing,Symbol}
    max_num::Int
    style::Symbol
    ordering::Vector{Any}
    options::Dict{Symbol,Any}
end
"An admin ordering: field names as strings (\"-rank\"), expressions (`Desc(F(:rank))`) as they are."
admin_ordering_terms(xs) = Any[x isa Union{AbstractString,Symbol} ? string(x) : x for x in xs]
const INLINE_OPTIONS = (:media, :exclude, :readonly_fields, :get_exclude, :get_readonly_fields, :min_num, :get_extra, :get_min_num, :get_max_num,
                        :verbose_name, :verbose_name_plural, :show_change_link, :classes, :view_on_site,
                        :has_view_permission, :has_add_permission, :has_change_permission, :has_delete_permission, :generic,
                        :fieldsets, :get_fieldsets, :form, :get_formset, :raw_id_fields, :autocomplete_fields, :inlines, :template)
Base.@nospecializeinfer function TabularInline(@nospecialize(T); fields = nothing, extra = 1, can_delete = true, fk = nothing, max_num = 1000,
                                               ordering = (), style = :tabular, kw...)
    for k in keys(kw)
        k in INLINE_OPTIONS || throw(ArgumentError("TabularInline: unknown option '$k'"))
    end
    o = Dict{Symbol,Any}(kw)
    haskey(o, :exclude) && (o[:exclude] = Symbol.(collect(o[:exclude])))
    haskey(o, :readonly_fields) && (o[:readonly_fields] = Symbol.(collect(o[:readonly_fields])))
    for k in (:raw_id_fields, :autocomplete_fields)
        haskey(o, k) && (o[k] = Symbol.(collect(o[k])))
    end
    haskey(o, :fieldsets) && (o[:fieldsets] = fieldset_pairs(o[:fieldsets]))
    if haskey(o, :inlines)
        Symbol(style) === :stacked || throw(ArgumentError("TabularInline: nested inlines need a StackedInline (a table row can't hold them)"))
        o[:inlines] = collect(InlineAdmin, o[:inlines])
    end
    if fields !== nothing && !all(x -> x isa Union{Symbol,AbstractString}, fields)
        o[:field_lines] = field_lines(fields)     # (a stacked inline's `fields = [(:a, :b), :c]`: a and b on one line)
    end
    InlineAdmin(T, fields === nothing ? nothing : reduce(vcat, field_lines(fields); init = Symbol[]), extra, can_delete, fk === nothing ? nothing : Symbol(fk), max_num, Symbol(style),
                admin_ordering_terms(ordering), o)
end
StackedInline(T; kw...) = TabularInline(T; kw..., style = :stacked)
"""
    GenericTabularInline(Model; ct_field = :content_type, ct_fk_field = :object_id, options...)
    GenericStackedInline(...)

An inline of objects that point at the parent through a generic foreign key (Django's contenttypes admin):
`generic_inlineformset_factory`'s rows, with the inline's options.
"""
GenericTabularInline(T; ct_field = :content_type, ct_fk_field = :object_id, kw...) =
    TabularInline(T; kw..., generic = (Symbol(ct_field), Symbol(ct_fk_field)))
GenericStackedInline(T; kw...) = GenericTabularInline(T; kw..., style = :stacked)
inline_option(ia::InlineAdmin, k::Symbol, default = nothing) = get(ia.options, k, default)
"""
One fieldset of a change form (an entry of Django's `ModelAdmin.fieldsets`): its title (\"\": none), its lines of
fields (a line of several fields shows them side by side), its CSS classes (`"collapse"`, `"wide"`) and description.
"""
struct AdminFieldset
    name::String
    lines::Vector{Vector{Symbol}}
    classes::Vector{String}
    description::Union{Nothing,String}
end
"A fieldset's fields, line by line."
fieldset_fields(fs::AdminFieldset) = reduce(vcat, fs.lines; init = Symbol[])
"Field names as lines, as Django's `fields`: a name is a line of its own, a tuple or vector of names one line of them."
field_lines(xs) = Vector{Symbol}[x isa Union{Symbol,AbstractString} ? [Symbol(x)] : Symbol.(collect(x)) for x in xs]
"A fieldset's options as Django's dict (`fields`, `classes`, `description`), from a Dict or NamedTuple (Symbol or string keys)."
function fieldset_option(v, k::Symbol, default)
    v isa NamedTuple && return get(v, k, default)
    haskey(v, k) ? v[k] : haskey(v, string(k)) ? v[string(k)] : default
end
"""
Fieldsets as `AdminFieldset`s, from Django's forms: `title => [:a, (:b, :c)]` (a `nothing` title is \"\"; a tuple is
one line), or `title => (fields = [...], classes = ["collapse"], description = "...")` (a NamedTuple or Dict).
"""
function fieldset_pairs(xs)
    out = AdminFieldset[]
    for (i, (k, v)) in enumerate(xs)
        if v isa Union{NamedTuple,AbstractDict}
            fs = fieldset_option(v, :fields, nothing)
            fs === nothing && throw(ArgumentError("The value of 'fieldsets[$(i-1)][1]' must contain the key 'fields'."))
            cls = fieldset_option(v, :classes, String[])
            d = fieldset_option(v, :description, nothing)
            push!(out, AdminFieldset(string(something(k, "")), field_lines(fs),
                                     cls isa AbstractString ? String.(split(cls)) : String[string(c) for c in cls],
                                     d === nothing ? nothing : string(d)))
        else
            push!(out, AdminFieldset(string(something(k, "")), field_lines(v), String[], nothing))
        end
    end
    out
end
"The fields of fieldsets, each once (Django's flatten_fieldsets)."
flatten_fieldsets(fsets) = unique!(reduce(vcat, (fieldset_fields(x) for x in fsets); init = Symbol[]))
"The inline's fieldsets (Django's InlineModelAdmin.get_fieldsets): the `get_fieldsets` hook's, else `fieldsets`; empty: none."
Base.@nospecializeinfer inline_fieldsets(ia::InlineAdmin, req, @nospecialize(obj)) =
    (h = inline_option(ia, :get_fieldsets); h === nothing ? inline_option(ia, :fieldsets, AdminFieldset[]) : fieldset_pairs(h(req, obj)))
"The inline's fields: the fieldsets' when it has fieldsets (Django's get_formset, flatten_fieldsets), else `fields` (`nothing`: the model's)."
inline_base_fields(ia::InlineAdmin, fsets) = isempty(fsets) ? ia.fields : flatten_fieldsets(fsets)
"The inline's verbose names, as Django's: its own, else the model's (a `verbose_name` alone gets an \"s\")."
function inline_verbose_names(ia::InlineAdmin)
    m = modelmeta(ia.model)
    vn = inline_option(ia, :verbose_name)
    vnp = inline_option(ia, :verbose_name_plural)
    (something(vn, m.verbose_name), string(something(vnp, vn === nothing ? m.verbose_name_plural : string(vn, "s"))))
end
"""
The other model of an automatic many-to-many join model `M` seen from `P` (`Book` for Author's
`through(Author, :books)`), or `nothing` when `M` isn't one.
"""
Base.@nospecializeinfer function auto_through_target(@nospecialize(M), @nospecialize(P))
    (P === nothing || !(M <: Juango.AutoThrough)) && return nothing
    for r in Juango.m2m_relations(P)
        Juango.through_model(r[2]) === M && return r[3] ? related_model(r[2]) : r[2].model
    end
    nothing
end

"""
Whether the user may `action` the inline's objects (Django's InlineModelAdmin.has_<action>_permission(req, obj)):
the inline's hook, else the model permission. An automatic many-to-many join model has none of its own: as Django's,
adding, changing and deleting its rows takes change permission on the other model, viewing them view or change.
"""
Base.@nospecializeinfer function inline_can(req, ia::InlineAdmin, action::Symbol, @nospecialize(obj); parent = nothing)
    h = inline_option(ia, Symbol(:has_, action, :_permission))
    h !== nothing && return Bool(h(req, obj))
    target = auto_through_target(ia.model, parent)
    if target !== nothing
        return can_model(req, target, :change) || (action === :view && can_model(req, target, :view))
    end
    action === :view ? (can_model(req, ia.model, :view) || inline_can(req, ia, :change, obj)) : can_model(req, ia.model, action)
end
Base.@nospecializeinfer inline_readonly(ia::InlineAdmin, req, @nospecialize(obj)) =
    (h = inline_option(ia, :get_readonly_fields); h === nothing ? inline_option(ia, :readonly_fields, Symbol[]) : Symbol.(collect(h(req, obj))))
Base.@nospecializeinfer inline_exclude(ia::InlineAdmin, req, @nospecialize(obj)) =
    (h = inline_option(ia, :get_exclude); h === nothing ? inline_option(ia, :exclude, Symbol[]) : Symbol.(collect(h(req, obj))))
inline_num(ia::InlineAdmin, k::Symbol, default, req, obj) = (h = inline_option(ia, Symbol(:get_, k)); h === nothing ? default : Int(h(req, obj)))
"An inline's objects (Django's `InlineModelAdmin.get_queryset`): the model's, by the inline's ordering when it has one."
inline_queryset(ia::InlineAdmin, req = nothing) = isempty(ia.ordering) ? objects(ia.model) : order_by(objects(ia.model), ia.ordering...)

"""
Options for one model in the admin (see [`register!`](@ref)).
"""
mutable struct ModelAdmin
    model::Any
    slug::String
    list_display::Vector{Any}
    search_fields::Vector{Symbol}
    list_filter::Vector{Any}             # field names, :field => :empty / :related_only, or ListFilter(...)
    ordering::Vector{Any}                # field names ("-rank") and expressions (Desc(F(:rank)))
    fields::Union{Nothing,Vector{Symbol}}
    exclude::Vector{Symbol}
    list_per_page::Int
    password_fields::Vector{Symbol}
    queryset::Any                        # nothing, or req -> QuerySet (what the admin lists and edits)
    actions::Union{Nothing,Vector{Any}}  # AdminActions, functions and site action names; nothing: no actions at all
    inlines::Vector{InlineAdmin}
    readonly_fields::Vector{Symbol}
    fieldsets::Vector{AdminFieldset}
    prepopulated_fields::Dict{Symbol,Vector{Symbol}}
    raw_id_fields::Vector{Symbol}
    autocomplete_fields::Vector{Symbol}
    list_editable::Vector{Symbol}
    date_hierarchy::Union{Nothing,Symbol}
    save_as::Bool
    add_form::Any                        # nothing, or (data, files) -> Form for the add page
    has_view_permission::Any             # nothing, or (req, obj_or_nothing) -> Bool
    has_change_permission::Any
    has_add_permission::Any
    has_delete_permission::Any
    list_select_related::Any             # nothing (the foreign keys in list_display), true, false or field names
    show_full_result_count::Bool
    extra_urls::Vector{Any}              # path(...)s under the model's URL, wrapped in the admin's checks
    get_list_display::Any                # nothing, or req -> columns (Django's get_list_display)
    get_list_filter::Any
    get_search_fields::Any
    get_ordering::Any
    get_readonly_fields::Any             # nothing, or (req, obj) -> names
    get_fields::Any                      # nothing, or (req, obj) -> names
    options::Dict{Symbol,Any}            # the hooks and options below (save_model, list_display_links, ...)
    app::String                          # the model's app label: its URLs are <app>/<model>/
end
option(ma::ModelAdmin, k::Symbol, default = nothing) = get(ma.options, k, default)

"""
    Admin.display(f; description = nothing, boolean = false, ordering = nothing, empty_value = nothing)

A computed `list_display` column, as Django's `@admin.display`: `f(obj)` gives the value,
`description` the header, `boolean = true` shows it as a ✔/✘ icon, `ordering = "field"` (or
`"-field"`, or a lookup like `"author__name"`) makes the column sortable by that field, and
`empty_value` is shown for `nothing`.

    Admin.register!(Post; list_display = [:title, Admin.display(p -> count(p.comments); description = "Comments")])
"""
struct Display
    f::Function
    description::Union{Nothing,String}
    boolean::Bool
    ordering::Any                   # a field name ("-date"), or an expression (F(:date), Lower(:title)) or OrderBy, as Django's admin_order_field
    empty_value::Union{Nothing,String}
end
display(f::Function; description = nothing, boolean::Bool = false, ordering = nothing, empty_value = nothing) =
    Display(f, description === nothing ? nothing : string(description), boolean,
            ordering === nothing ? nothing : ordering isa Union{AbstractString,Symbol} ? string(ordering) : ordering,
            empty_value === nothing ? nothing : string(empty_value))

"""
    Admin.ListFilter(title, parameter; lookups, queryset)

A custom change-list filter (Django's `SimpleListFilter`): `lookups(req, admin)` returns the
choices as `value => label` pairs, and `queryset(req, qs, value)` filters by the chosen value
(a string from the URL parameter `parameter`; the last one when it's given more than once). `lookups` may return
`nothing`; a filter without lookups isn't shown or used (Django's `has_output`). `template` renders its sidebar
section (default `admin/filter.html`, given `title`, `choices` and `spec`).

    decade = Admin.ListFilter("decade born", "decade";
        lookups = (req, ma) -> ["80s" => "in the eighties", "90s" => "in the nineties"],
        queryset = (req, qs, v) -> v == "80s" ? filter(qs; birthday__year__range = (1980, 1989)) :
                                               filter(qs; birthday__year__range = (1990, 1999)))
    Admin.register!(Person; list_filter = [decade, :is_active, :email => :empty, :team => :related_only])
"""
struct ListFilter
    title::String
    parameter::String
    lookups::Function
    queryset::Function
    template::Any                        # nothing (admin/filter.html), or the sidebar section's template
end
ListFilter(title, parameter; lookups, queryset, template = nothing) = ListFilter(string(title), string(parameter), lookups, queryset, template)

"""
    Admin.AdminSite(name = "admin"; site_header, site_title, index_title, has_permission, urls = [])

An admin site: its own registry of models, titles, permission check and URL namespace. The
default one is `Admin.site`; make others for, say, a staff area with fewer models:

    staff = Admin.AdminSite("staff"; site_header = "Staff area", has_permission = req -> req.user.is_staff)
    Admin.register!(Order; site = staff)
    urlpatterns = [path("admin/", Admin.urls()), path("staff/", Admin.urls(staff))]

`urls` adds site-wide views (`path("stats/", stats_view; name = "stats")`), behind the same
login and permission checks, reversed as `"staff:stats"` (or `"admin:stats"` from its pages).
`index_template`, `app_index_template`, `login_template`, `logout_template`, `password_change_template`,
`password_change_done_template`: the site's own templates for those pages (Django's AdminSite attributes);
`login_form` the login page's form (`AuthenticationForm`), `password_change_form` the "Change password" page's
(`data -> form`, a form with `old_password`, `new_password1` and `new_password2`; `PasswordChangeForm`).

As Django's AdminSite attributes and methods (each can be set later too, `Admin.site.site_url = nothing`):
* `site_url = "/"`: the "View site" link (`nothing` hides it; "/" is the script prefix under one).
* `enable_nav_sidebar = true`: a sidebar of the site's apps and models on its pages (not the index or login).
* `empty_value_display = "-"`: what an empty value shows as, where a ModelAdmin doesn't say.
* `final_catch_all_view = true`: any other URL under the site sends a visitor to the login page and is a 404 for
  staff (after adding a missing slash, with `APPEND_SLASH`), so the site's URLs don't give away its models.
* `each_context = req -> Dict(...)`: more variables for every page of the site (Django's `each_context`;
  `Admin.each_context(req)` is the whole set).
* `get_app_list = (req, app_label) -> apps`: the apps and their models the index, an app's page and the sidebar
  list (`Admin.get_app_list(req, app_label)` is the default, to reorder or filter).
* `get_log_entries = req -> queryset`: the `LogEntry`s the index's recent actions come from (the user's own are shown).
* `index_view = req -> response`, `app_index_view = (req, app_label) -> ...`, `login_view`, `logout_view`,
  `password_change_view`, `password_change_done_view` (`req -> ...`) replace the site's pages, as overriding Django's
  AdminSite.index & co.; they may call `Admin.index(req; extra_context)`, `Admin.app_index(req; app, extra_context)`,
  `Admin.admin_login(req; extra_context)`, `Admin.admin_logout`, `Admin.admin_password_change` and
  `Admin.admin_password_change_done` (each with `extra_context`, a Dict added to the page's context):

      Admin.AdminSite("admin2"; index_view = req -> Admin.index(req; extra_context = Dict("foo" => "*bar*")))
"""
mutable struct AdminSite
    name::String
    registry::Dict{String,ModelAdmin}
    order::Vector{String}
    site_header::Union{Nothing,String}
    site_title::Union{Nothing,String}
    index_title::Union{Nothing,String}
    has_permission::Any                  # nothing (active staff users), or req -> Bool
    extra_urls::Vector{Any}
    templates::Dict{Symbol,Any}          # :index, :app_index, :login, :logout: the site's own templates (Django's index_template & co.)
    login_form::Any                      # the login page's form (nothing: AuthenticationForm; Django's AdminSite.login_form)
    site_url::Union{Nothing,String}      # the "View site" link (nothing: none)
    enable_nav_sidebar::Bool             # the navigation sidebar of the site's models on its pages
    empty_value_display::String          # what an empty value shows as, unless a ModelAdmin says otherwise
    final_catch_all_view::Bool           # any other URL under the site: the login page for visitors, a 404 for staff
    password_change_form::Any            # the "Change password" page's form (nothing: PasswordChangeForm)
    each_context::Any                    # nothing, or req -> Dict: more variables for every page of the site
    get_app_list::Any                    # nothing, or (req, app_label) -> the apps and models the index and sidebar list
    get_log_entries::Any                 # nothing, or req -> the LogEntry queryset of the index's recent actions
    actions::Vector{AdminAction}         # the site-wide actions every model gets (Django's AdminSite._actions), in order
    global_actions::Dict{String,AdminAction}   # every action added, the disabled ones too (Django's _global_actions)
    views::Dict{Symbol,Any}              # the site's own index, app_index, login, logout, password_change(_done) views
end
AdminSite(name::AbstractString = "admin"; site_header = nothing, site_title = nothing, index_title = nothing,
          has_permission = nothing, urls = Any[], registry = Dict{String,ModelAdmin}(), order = String[],
          index_template = nothing, app_index_template = nothing, login_template = nothing, logout_template = nothing,
          password_change_template = nothing, password_change_done_template = nothing, login_form = nothing,
          site_url = "/", enable_nav_sidebar::Bool = true, empty_value_display = "-", final_catch_all_view::Bool = true,
          password_change_form = nothing, each_context = nothing, get_app_list = nothing, get_log_entries = nothing,
          index_view = nothing, app_index_view = nothing, login_view = nothing, logout_view = nothing,
          password_change_view = nothing, password_change_done_view = nothing) =
    AdminSite(String(name), registry, order, site_header, site_title, index_title, has_permission, collect(Any, urls),
              Dict{Symbol,Any}(k => v for (k, v) in (:index => index_template, :app_index => app_index_template,
                                                    :login => login_template, :logout => logout_template,
                                                    :password_change => password_change_template,
                                                    :password_change_done => password_change_done_template) if v !== nothing),
              login_form, site_url === nothing ? nothing : String(site_url), enable_nav_sidebar, String(empty_value_display),
              final_catch_all_view, password_change_form, each_context, get_app_list, get_log_entries,
              AdminAction[default_delete_action()], Dict{String,AdminAction}("delete_selected" => default_delete_action()),
              Dict{Symbol,Any}(k => v for (k, v) in (:index => index_view, :app_index => app_index_view, :login => login_view,
                                                    :logout => logout_view, :password_change => password_change_view,
                                                    :password_change_done => password_change_done_view) if v !== nothing))
"The built-in \"Delete selected\" action, a site-wide one as Django's."
default_delete_action() = action(delete_selected; description = "Delete selected %(verbose_name_plural)s", permissions = [:delete])
Base.show(io::IO, st::AdminSite) = print(io, "AdminSite(name='", st.name, "')")
"The site's template for a page, else the admin's (a name or a list of names)."
site_template(st::AdminSite, which::Symbol, default) = get(st.templates, which, default)

"""
    Admin.add_action!(site, f; name = nothing)
    Admin.add_action!(f; name = nothing, site = Admin.site)

A site-wide action (Django's `AdminSite.add_action`): every model of the site offers it, after "Delete selected"
and before its own actions. `f` is a function `(admin, req, queryset) -> ...` or an `Admin.action(...)`; `name`
renames it (to disable it later, say). A ModelAdmin's own action of the same name replaces it.
"""
function add_action!(st::AdminSite, f; name = nothing)
    a = to_action(f)
    name === nothing || (a = renamed(a, name))
    filter!(x -> x.name != a.name, st.actions)
    push!(st.actions, a)
    st.global_actions[a.name] = a
    st
end
add_action!(f::Union{Function,AdminAction}; name = nothing, site::AdminSite = Admin.site) = add_action!(site, f; name)
"""
    Admin.disable_action!(site = Admin.site, name)

Take a site-wide action away from every model of the site (Django's `AdminSite.disable_action`), such as
`"delete_selected"`; one that isn't there is a `KeyError`. A ModelAdmin that names it in its `actions` still has it.
"""
function disable_action!(st::AdminSite, name::AbstractString)
    i = findfirst(x -> x.name == name, st.actions)
    i === nothing && throw(KeyError(name))
    deleteat!(st.actions, i)
    st
end
disable_action!(name::AbstractString) = disable_action!(Admin.site, name)
"A site-wide action by name, a disabled one too (Django's `AdminSite.get_action`); a `KeyError` when there's none."
get_action(st::AdminSite, name::AbstractString) = st.global_actions[name]

"""
What the admin lists and edits (Django's `ModelAdmin.get_queryset`): the `queryset` option's, else the model's,
ordered by the admin's ordering (`ordering`, or `get_ordering(req)`) when it has one.
"""
function admin_queryset(ma::ModelAdmin, req)
    qs = ma.queryset === nothing ? objects(ma.model) : ma.queryset(req)
    ords = ordering(ma, req)
    isempty(ords) ? qs : order_by(qs, ords...)
end

"""
The change list's paginator (Django's `ModelAdmin.get_paginator`): the ModelAdmin's `get_paginator = (req, qs,
per_page) -> paginator`, else its `paginator = (qs, per_page) -> paginator`, else a `Paginator`.
"""
function admin_paginator(ma::ModelAdmin, req, qs, per_page)
    g = option(ma, :get_paginator)
    g === nothing || return g(req, qs, per_page)
    P = option(ma, :paginator)
    P === nothing ? Paginator(qs, per_page) : P(qs, per_page)
end

"`radio_fields` layouts, as Django's `admin.HORIZONTAL` and `admin.VERTICAL`: `radio_fields = Dict(:status => Admin.HORIZONTAL)`."
const HORIZONTAL = 1
const VERTICAL = 2

const REGISTRY = Dict{String,ModelAdmin}()
const ORDER = String[]
"The default admin site (`Admin.urls()`); its registry is `REGISTRY`."
const site = AdminSite("admin"; registry = REGISTRY, order = ORDER)
"The site handling the current request (`Admin.site` outside one)."
const CURRENT_SITE = Base.ScopedValues.ScopedValue{AdminSite}(site)
current_site() = CURRENT_SITE[]

"""
    Admin.register!(Model; list_display=[:__str__], search_fields=[], list_filter=[], ordering=[],
                    fields=nothing, exclude=[], fieldsets=[], readonly_fields=[], list_per_page=25,
                    password_fields=[], queryset=nothing, actions=[], delete_action=true, inlines=[],
                    prepopulated_fields=Dict(), raw_id_fields=[], autocomplete_fields=[],
                    list_editable=[], date_hierarchy=nothing, save_as=false)

Expose a model in the admin.

* `list_display`: field names, `:__str__`, or `"Header" => obj -> value` pairs.
* `fieldsets`: `["Title" => [:a, :b], "Advanced" => [:c]]` groups the change form.
* `readonly_fields`: shown as values, not editable.
* `prepopulated_fields`: `Dict(:slug => [:title])` fills the slug while typing (when adding).
* `raw_id_fields` / `autocomplete_fields`: relations as an id box / a search box, for big tables
  (autocomplete needs the related model registered with `search_fields`; its searches go to `autocomplete_view`).
* `list_editable`: fields edited directly in the change list.
* `get_search_results = (req, queryset, term) -> (queryset, may_have_duplicates)`: a search of your own
  (Django's get_search_results); `Admin.search_results(Model, queryset, search_fields, term)` is the default one.
* `date_hierarchy`: a date field to drill down by year, month and day.
* `actions`: functions `(admin, req, queryset) -> ...`, `Admin.action(...)`s or the names of site-wide actions
  (`Admin.add_action!`); the site's actions come first, "Delete selected" among them (`delete_action=false` leaves it
  out, `actions = nothing` leaves out every action). `Admin.export_csv` is ready to add. `get_actions = (req, actions,
  location) -> actions` narrows them per request (Django's `get_actions`); `actions_on_top = true`,
  `actions_on_bottom = false` and `actions_selection_counter = true` place the action bar and its "0 of 25 selected"
  counter, with "Select all 120 ..." to act on every page of the list. `has_<name>_permission = req -> Bool` is the
  check of an action's custom permission `name`.
* `inlines`: `[TabularInline(Comment), StackedInline(Photo)]`.
* `save_as`: a "Save as new" button on the change form.
* `add_form = (data, files) -> form`: a different form for the add page (the user admin uses
  `UserCreationForm`); after adding, the change page opens.
* `password_fields`: rendered as password inputs and hashed on save (unchanged when blank).
* `queryset = req -> ...`: what the admin lists and edits (default `objects(Model)`).

Hooks (Django's ModelAdmin methods):
* `save_model = (req, obj, form, change) -> ...` saves the object (`save!(obj)` by default): set
  `obj.created_by = req.user` here. `save_related = (req, form, inlines, change) -> ...` saves the
  many-to-many fields and inlines after it. `delete_model = (req, obj) -> ...` and
  `delete_queryset = (req, qs) -> ...` delete (the latter for "Delete selected").
* `response_add` / `response_change = (req, obj) -> response`, `response_delete = (req, name) -> response`:
  where to go after saving or deleting.
* `get_form = (req, obj, data, files) -> form` builds the change form. `form_clean = form -> ...` is the change
  form's own `clean` (a form-wide check, as a Django ModelAdmin's `form` with a `clean` method), on the form it builds.
* `formfield_for_foreignkey`, `formfield_for_manytomany`, `formfield_for_choice_field =
  (req, field) -> field or nothing`: replace a field of the form, to narrow a select's queryset
  per request (`ModelChoiceField(filter(...))`). `formfield_for_dbfield = (req, field) -> field or nothing` is asked
  first, for every field (`req` may be `nothing`). `formfield_overrides = Dict(:text => Dict(:widget => ...))`
  changes every form field of a kind. `radio_fields = [:status]` shows choices as radio buttons.

Change list options:
* `list_display_links`: the columns that link to the change page (default the first; `[]` for
  none). Columns of model fields, and `Admin.display(...; ordering = ...)` ones, sort when their
  header is clicked (`?o=2.-1`); `sortable_by = [...]` limits which.
* `view_on_site = false` hides the change form's "View on site" link (shown for an object with
  `get_absolute_url`, through `admin/r/<content type>/<id>/`); a function `obj -> url` sets it.
* `empty_value_display = "-"`, `search_help_text`, `save_on_top = true` (save buttons above the
  form too).
* `list_max_show_all = 200`: a "Show all" link when the whole list is no longer than that.
* `filter_horizontal = [:tags]` / `filter_vertical`: a many-to-many field as two lists, available
  and chosen, with a filter box (Django's widget); a plain multiple select without JavaScript.
* `show_facets = :allow` (a "Show counts" link), `:always` or `:never`: each filter choice with the
  number of rows it would leave (Django 5's facets; one count query per choice).
* `preserve_filters = true`: after saving or deleting, back to the change list with the filters,
  search and sorting it had.
* `get_fieldsets`, `get_inlines`, `get_exclude`, `get_prepopulated_fields = (req, obj) -> ...`:
  those options per request and object.
* `password_change_page = true` (the user admin's): the password isn't an input on the change
  page but a summary with a link to its own page (`AdminPasswordChangeForm`).

Views and more hooks (Django's ModelAdmin methods):
* `changelist_view = (req, ma) -> response`, `add_view = (req, ma) -> ...`, `change_view`, `delete_view`,
  `history_view = (req, ma, object_id) -> ...` replace a page; they may call `Admin.changelist_view(req, ma;
  extra_context)` & co. (see [`changelist_view`](@ref)).
* `form = (; data, files, instance, initial, fields) -> form`: the change form (Django's `ModelAdmin.form`).
* `paginator = (qs, per_page) -> paginator`, `get_paginator = (req, qs, per_page) -> paginator`.
* `get_list_display_links = (req, list_display) -> columns`, `get_sortable_by = req -> names`,
  `get_list_select_related = req -> ...`, `get_autocomplete_fields = req -> names`.
* `get_inline_instances = (req, obj) -> inlines` (before `get_inlines`), `get_changeform_initial_data = req -> Dict`.
* `get_formsets_with_inlines = (req, obj) -> [(formset_class, inline), ...]` (`Admin.get_formsets_with_inlines(ma, req,
  obj)` is the default) and `get_formset_kwargs = (req, obj, inline, prefix) -> Dict` (`Admin.get_formset_kwargs`).
* `get_urls = ma -> urls`: the model's own URL patterns in place of its default ones (`Admin.get_urls(ma)`, Django's
  `ModelAdmin.get_urls`, named `<app>_<model>_changelist`, `_add`, `_change`, `_delete`, `_history`); a pattern
  with one of those names replaces that page's URL, and the admin's links to the page follow it.
* `get_changelist_form = req -> (; data, instance, prefix, initial) -> form`, `get_changelist_formset = req ->
  factory` (the `list_editable` rows).
* `has_module_permission = req -> Bool`: whether the model is listed on the index and the sidebar.
* `radio_fields = Dict(:status => Admin.HORIZONTAL)` (or `Admin.VERTICAL`) lays the radio buttons out in a row.
* `empty_value_display` defaults to the site's.

Templates (Django's "Custom template options"): each page looks for `admin/<app>/<model>/<page>.html`, then
`admin/<app>/<page>.html`, then the admin's own (`change_form.html`, `change_list.html`, `delete_confirmation.html`,
`delete_selected_confirmation.html`, `object_history.html`, `popup_response.html`, and the included
`submit_line.html`, `change_form_object_tools.html`, `change_list_object_tools.html`), so a project overrides one
model's page with `{% extends "admin/change_form.html" %}` and a block. `change_form_template`, `add_form_template`
(the add page; else the change form's lookup), `change_list_template`, `delete_confirmation_template`,
`delete_selected_confirmation_template`, `object_history_template` and `popup_response_template` name a template
(or a list of names) instead.
"""
function register!(T::Type; list_display = Any[:__str__], search_fields = Symbol[], list_filter = Symbol[],
                   ordering = String[], fields = nothing, exclude = Symbol[], list_per_page = 25,
                   password_fields = Symbol[], queryset = nothing, actions = Any[], delete_action = true,
                   inlines = InlineAdmin[], readonly_fields = Symbol[], fieldsets = AdminFieldset[],
                   prepopulated_fields = Dict{Symbol,Vector{Symbol}}(), raw_id_fields = Symbol[],
                   autocomplete_fields = Symbol[], list_editable = Symbol[], date_hierarchy = nothing, save_as = false,
                   add_form = nothing, site::AdminSite = Admin.site, has_view_permission = nothing, has_change_permission = nothing,
                   has_add_permission = nothing, has_delete_permission = nothing, list_select_related = nothing,
                   show_full_result_count = true, urls = Any[], get_list_display = nothing, get_list_filter = nothing,
                   get_search_fields = nothing, get_ordering = nothing, get_readonly_fields = nothing, get_fields = nothing,
                   save_model = nothing, save_related = nothing, delete_model = nothing, delete_queryset = nothing,
                   response_add = nothing, response_change = nothing, response_delete = nothing, get_form = nothing, form_clean = nothing,
                   formfield_for_foreignkey = nothing, formfield_for_manytomany = nothing, formfield_for_choice_field = nothing,
                   formfield_for_dbfield = nothing,
                   formfield_overrides = Dict{Symbol,Any}(), radio_fields = Symbol[], list_display_links = nothing,
                   sortable_by = nothing, empty_value_display = nothing, search_help_text = nothing, save_on_top = false,
                   get_fieldsets = nothing, get_inlines = nothing, get_exclude = nothing, get_prepopulated_fields = nothing,
                   list_max_show_all = 200, preserve_filters = true, password_change_page = false, show_facets = :allow,
                   filter_horizontal = Symbol[], filter_vertical = Symbol[], import_export = nothing, view_on_site = true, history_list_display = Symbol[], export_action::Bool = false,
                   lookup_allowed = nothing, get_search_results = nothing, delete_confirmation_max_display = nothing,
                   save_as_continue = true, response_post_save_add = nothing, response_post_save_change = nothing,
                   add_form_template = nothing, change_form_template = nothing, change_list_template = nothing,
                   delete_confirmation_template = nothing, delete_selected_confirmation_template = nothing,
                   object_history_template = nothing, popup_response_template = nothing,
                   changelist_view = nothing, add_view = nothing, change_view = nothing, delete_view = nothing, history_view = nothing,
                   form = nothing, paginator = nothing, get_paginator = nothing, get_list_display_links = nothing,
                   get_sortable_by = nothing, get_list_select_related = nothing, get_autocomplete_fields = nothing,
                   get_inline_instances = nothing, get_changelist_form = nothing, get_changelist_formset = nothing,
                   get_changeform_initial_data = nothing, has_module_permission = nothing, get_actions = nothing,
                   get_formsets_with_inlines = nothing, get_formset_kwargs = nothing, get_urls = nothing,
                   actions_on_top = true, actions_on_bottom = false, actions_selection_counter = true, media = nothing, kw...)
    modelmeta(T)  # validates T is a model
    slug = model_name(T)
    key = admin_key(T)
    # (the model's own actions; the site's, "Delete selected" first, come before them when the page asks, as Django's)
    acts = actions === nothing ? nothing : Any[a isa Union{AbstractString,Symbol} ? string(a) : to_action(a) for a in actions]
    export_action && import_export === nothing && throw(ArgumentError("Admin.register!: export_action needs import_export"))
    export_action && acts !== nothing && push!(acts, action(export_admin_action; description = "Export selected %(verbose_name_plural)s"))
    for k in keys(kw)
        occursin(r"^has_\w+_permission$", string(k)) ||
            throw(ArgumentError("Admin.register!: unknown option '$k' (a custom action permission's check is has_<name>_permission)"))
    end
    for f in list_editable
        Symbol(f) in Symbol.(collect(list_display)) || throw(ArgumentError("list_editable field '$f' must also be in list_display"))
    end
    site.registry[key] = ModelAdmin(T, slug, collect(Any, list_display), Symbol.(collect(search_fields)),
                                Any[x isa Union{AbstractString,Symbol} ? Symbol(x) : x for x in list_filter],
                                admin_ordering_terms(ordering), fields === nothing ? nothing : reduce(vcat, field_lines(fields); init = Symbol[]),
                                Symbol.(collect(exclude)), list_per_page, Symbol.(collect(password_fields)), queryset, acts,
                                collect(InlineAdmin, inlines), Symbol.(collect(readonly_fields)),
                                fieldset_pairs(fieldsets),
                                Dict{Symbol,Vector{Symbol}}(Symbol(k) => Symbol.(collect(v)) for (k, v) in prepopulated_fields),
                                Symbol.(collect(raw_id_fields)), Symbol.(collect(autocomplete_fields)), Symbol.(collect(list_editable)),
                                date_hierarchy === nothing ? nothing : Symbol(date_hierarchy), save_as, add_form,
                                has_view_permission, has_change_permission, has_add_permission, has_delete_permission,
                                list_select_related, show_full_result_count, collect(Any, urls), get_list_display,
                                get_list_filter, get_search_fields, get_ordering, get_readonly_fields, get_fields,
                                Dict{Symbol,Any}(:save_model => save_model, :save_related => save_related, :delete_model => delete_model,
                                                 :delete_queryset => delete_queryset, :response_add => response_add,
                                                 :response_change => response_change, :response_delete => response_delete,
                                                 :get_form => get_form, :form_clean => form_clean, :formfield_for_foreignkey => formfield_for_foreignkey,
                                                 :formfield_for_manytomany => formfield_for_manytomany,
                                                 :formfield_for_choice_field => formfield_for_choice_field,
                                                 :formfield_for_dbfield => formfield_for_dbfield,
                                                 :formfield_overrides => formfield_overrides,
                                                 :radio_fields => radio_fields isa AbstractDict ? Symbol[Symbol(k) for k in keys(radio_fields)] : Symbol.(collect(radio_fields)),
                                                 :radio_fields_layout => radio_fields isa AbstractDict ? Dict{Symbol,Int}(Symbol(k) => Int(v) for (k, v) in radio_fields) : Dict{Symbol,Int}(),
                                                 :list_display_links => list_display_links === nothing ? nothing : collect(Any, list_display_links),
                                                 :sortable_by => sortable_by === nothing ? nothing : Symbol.(collect(sortable_by)),
                                                 :empty_value_display => empty_value_display === nothing ? nothing : string(empty_value_display), :search_help_text => search_help_text,
                                                 :save_on_top => save_on_top, :get_fieldsets => get_fieldsets,
                                                 :media => media,
                                                 # (`fields = [(:a, :b), :c]`: a and b on one line, as Django's)
                                                 :field_lines => fields === nothing || all(x -> x isa Union{Symbol,AbstractString}, fields) ? nothing : field_lines(fields),
                                                 :get_inlines => get_inlines, :get_exclude => get_exclude,
                                                 :get_prepopulated_fields => get_prepopulated_fields,
                                                 :list_max_show_all => list_max_show_all, :preserve_filters => preserve_filters,
                                                 :password_change_page => password_change_page,
                                                 :show_facets => Symbol(show_facets),
                                                 :filter_horizontal => Symbol.(collect(filter_horizontal)),
                                                 :filter_vertical => Symbol.(collect(filter_vertical)),
                                                 :view_on_site => view_on_site,
                                                 :lookup_allowed => lookup_allowed, :get_search_results => get_search_results,
                                                 :delete_confirmation_max_display => delete_confirmation_max_display,
                                                 :save_as_continue => save_as_continue,
                                                 :response_post_save_add => response_post_save_add, :response_post_save_change => response_post_save_change,
                                                 :add_form_template => add_form_template, :change_form_template => change_form_template,
                                                 :change_list_template => change_list_template,
                                                 :delete_confirmation_template => delete_confirmation_template,
                                                 :delete_selected_confirmation_template => delete_selected_confirmation_template,
                                                 :object_history_template => object_history_template,
                                                 :popup_response_template => popup_response_template,
                                                 :changelist_view => changelist_view, :add_view => add_view, :change_view => change_view,
                                                 :delete_view => delete_view, :history_view => history_view, :form => form,
                                                 :paginator => paginator, :get_paginator => get_paginator,
                                                 :get_list_display_links => get_list_display_links, :get_sortable_by => get_sortable_by,
                                                 :get_list_select_related => get_list_select_related,
                                                 :get_autocomplete_fields => get_autocomplete_fields,
                                                 :get_inline_instances => get_inline_instances, :get_changelist_form => get_changelist_form,
                                                 :get_formsets_with_inlines => get_formsets_with_inlines,
                                                 :get_formset_kwargs => get_formset_kwargs, :get_urls => get_urls,
                                                 :get_changelist_formset => get_changelist_formset,
                                                 :get_changeform_initial_data => get_changeform_initial_data,
                                                 :has_module_permission => has_module_permission,
                                                 :admin_site => site, :delete_action => delete_action, :get_actions => get_actions,
                                                 :actions_on_top => actions_on_top, :actions_on_bottom => actions_on_bottom,
                                                 :actions_selection_counter => actions_selection_counter, :history_list_display => history_list_display,
                                                 :import_export => import_export === true ? Juango.ModelResource(T) : import_export isa AbstractVector ? collect(Any, import_export) : import_export), modelmeta(T).app)
    for (k, v) in kw          # (has_<name>_permission = req -> Bool, a custom action permission's check)
        site.registry[key].options[k] = v
    end
    filter!(!=(key), site.order)
    push!(site.order, key)
    any(x -> x === site, ALL_SITES) || push!(ALL_SITES, site)
    T
end
"A model's key in an admin registry: `\"app_label.model_name\"` (Django's label_lower)."
Base.@nospecializeinfer admin_key(@nospecialize(T::Type)) = modelmeta(T).app * "." * model_name(T)

"A model that isn't in an admin site (Django's NotRegistered)."
struct NotRegistered <: Exception
    msg::String
end
Base.showerror(io::IO, e::NotRegistered) = print(io, "NotRegistered: ", e.msg)

"Remove a model (or a list of them) from the admin (`site` defaults to `Admin.site`); one that isn't there is an error, as Django's."
Base.@nospecializeinfer function unregister!(@nospecialize(T::Type); site::AdminSite = Admin.site)
    key = admin_key(T)
    haskey(site.registry, key) || throw(NotRegistered("The model $(nameof(T)) is not registered"))
    delete!(site.registry, key)
    filter!(!=(key), site.order)
    nothing
end
unregister!(Ts::Union{AbstractVector,Tuple}; site::AdminSite = Admin.site) = foreach(T -> unregister!(T; site), Ts)
"Register several models with the same options (Django's site.register([A, B], ...))."
register!(Ts::Union{AbstractVector,Tuple}; kw...) = foreach(T -> register!(T; kw...), Ts)
is_registered(T::Type; site::AdminSite = Admin.site) = haskey(site.registry, admin_key(T))
"A model's ModelAdmin on a site (Django's get_model_admin); a model that isn't there is NotRegistered."
function get_model_admin(T::Type; site::AdminSite = Admin.site)
    ma = get(site.registry, admin_key(T), nothing)
    ma === nothing && throw(NotRegistered("The model $(nameof(T)) is not registered."))
    ma
end
"The `ModelAdmin` of a model on the current site (for custom admin views)."
model_admin(T::Type) = get_admin(modelmeta(T).app, model_name(T))

function register_builtin!()
    sync_user_admin!()
    is_registered(Juango.Group) || register!(Juango.Group; list_display = [:name], search_fields = [:name])
end

"""
    Admin.register_user_model!(T = get_user_model(); options...)

Register a user model with the options Juango's `User` has (password hashing, search,
filters). The admin does this for the AUTH_USER_MODEL by itself, and again when `configure!` changes
AUTH_USER_MODEL (so `auth.User` doesn't stay registered when a project's settings, loaded after its URLs,
name its own model, #242). Call it yourself to change the options.
"""
function register_user_model!(T = nothing; kw...)
    # (given a model, it's the project's own choice; without one, the AUTH_USER_MODEL's, followed as settings change)
    A = AUTO_USER_ADMIN[]
    T === nothing ? (T = Juango.get_user_model(); AUTO_USER_ADMIN[] = T) : (OWN_USER_ADMIN[] = T)
    is_registered(T) && isempty(kw) && return
    A !== nothing && A !== T && is_registered(A) && unregister!(A)
    T !== User && is_registered(User) && unregister!(User)
    register_user_admin!(T; kw...)
end
register_user_admin!(T; kw...) =
    register!(T; list_display = [:username, :email, :first_name, :last_name, :is_staff],
              search_fields = [:username, :first_name, :last_name, :email],
              list_filter = [:is_staff, :is_superuser, :is_active], password_fields = [:password], password_change_page = true,
              add_form = (data, files) -> Juango.UserCreationForm(data), kw...)

const AUTO_USER_ADMIN = Ref{Any}(nothing)      # the user model the admin registered by itself
const OWN_USER_ADMIN = Ref{Any}(nothing)       # the one a project registered with register_user_model!(T)
"""
The default site's user admin for the current AUTH_USER_MODEL (or the model the project registered itself):
registered if it isn't, and the one registered automatically before it (`auth.User`, before the settings
named another model) unregistered (#242).
"""
function sync_user_admin!()
    own = OWN_USER_ADMIN[]
    T = own !== nothing && is_registered(own) ? own : Juango.get_user_model()
    A = AUTO_USER_ADMIN[]
    A !== nothing && A !== T && is_registered(A) && unregister!(A)
    # (already registered, by an earlier sync or the precompile workload: it's still the automatic one, unless the project's)
    is_registered(T) && (T === own || (AUTO_USER_ADMIN[] = T); return)
    register_user_admin!(T)
    AUTO_USER_ADMIN[] = T
    nothing
end
# (configure!(AUTH_USER_MODEL = ...) after the admin's URLs were built: the admin follows it)
function user_admin_setting_hook()
    AUTO_USER_ADMIN[] === nothing && return
    try
        sync_user_admin!()
    catch e
        e isa Union{ArgumentError,KeyError,Juango.ImproperlyConfigured} || rethrow()     # (an app not loaded yet)
    end
end

get_admin(app, model) = (ma = get(current_site().registry, string(app, ".", model), nothing);
                         ma === nothing ? throw(Http404("No admin for model '$app.$model'")) : ma)

# options that can depend on the request (Django's get_list_display & co.)
list_display(ma::ModelAdmin, req) = ma.get_list_display === nothing ? ma.list_display : collect(Any, ma.get_list_display(req))
list_filter(ma::ModelAdmin, req) = ma.get_list_filter === nothing ? ma.list_filter :
    Any[x isa Union{AbstractString,Symbol} ? Symbol(x) : x for x in ma.get_list_filter(req)]
search_fields(ma::ModelAdmin, req) = ma.get_search_fields === nothing ? ma.search_fields : Symbol.(collect(ma.get_search_fields(req)))
ordering(ma::ModelAdmin, req) = ma.get_ordering === nothing ? ma.ordering : admin_ordering_terms(collect(ma.get_ordering(req)))
Base.@nospecializeinfer readonly_fields(ma::ModelAdmin, req, @nospecialize(obj)) = ma.get_readonly_fields === nothing ? ma.readonly_fields : Symbol.(collect(ma.get_readonly_fields(req, obj)))

opts(ma::ModelAdmin) = (m = modelmeta(ma.model);
    Dict{String,Any}("slug" => ma.slug, "model_name" => ma.slug, "verbose_name" => m.verbose_name, "verbose_name_plural" => m.verbose_name_plural,
                     "name" => m.name, "app_label" => ma.app, "app_name" => app_verbose_name(ma.app)))
"""
The templates a model's admin page looks for, as Django's: `admin/<app>/<model>/<name>`, then
`admin/<app>/<name>`, then `admin/<name>` (a project overrides one model's page, or one app's).
"""
admin_template_names(ma::ModelAdmin, name::AbstractString) = ["admin/$(ma.app)/$(ma.slug)/$name", "admin/$(ma.app)/$name", "admin/$name"]
"A page's template: the ModelAdmin's own option (`change_list_template` & co.), else the per-model and per-app lookup."
admin_page_template(ma::ModelAdmin, key::Symbol, name::AbstractString) = something(option(ma, key), admin_template_names(ma, name))

"What an empty value shows as: the ModelAdmin's `empty_value_display`, else its site's (Django's get_empty_value_display)."
admin_empty_value(ma::ModelAdmin) = something(option(ma, :empty_value_display), current_site().empty_value_display)

"An app's name as the admin shows it: its `App`'s verbose_name, else the label in title case."
app_verbose_name(label) = (a = get(Juango.APP_DEFS, label, nothing); a === nothing ? titlecase(replace(label, '_' => ' ')) : a.verbose_name)

# --- permissions: superusers may do everything; staff need the model's permissions ----------------

"""
Whether the user may `action` (:view, :change, :add, :delete) the model, or one object: the
ModelAdmin's `has_<action>_permission(req, obj)` when given, else the model permission.
"""
Base.@nospecializeinfer function can(req, ma::ModelAdmin, action, @nospecialize(obj = nothing))
    hook = action === :view ? ma.has_view_permission : action === :change ? ma.has_change_permission :
           action === :add ? ma.has_add_permission : action === :delete ? ma.has_delete_permission : nothing
    hook === nothing ? Juango.has_perm(req.user, Juango.perm_name(ma.model, action)) : Bool(hook(req, obj))
end
can_model(req, T::Type, action) = Juango.has_perm(req.user, Juango.perm_name(T, action))
Base.@nospecializeinfer can_view(req, ma, @nospecialize(obj = nothing)) = can(req, ma, :view, obj) || can(req, ma, :change, obj)
"Throw 403 unless the user may do one of `actions` on the model (or on `obj`)."
require_perm(req, ma, actions...; obj = nothing) = any(a -> can(req, ma, a, obj), actions) ||
    throw(Juango.PermissionDenied("You don't have permission to $(join(string.(actions), " or ")) $(modelmeta(ma.model).verbose_name_plural)."))
# (any permission on the model lists it, delete only too, as Django's has_module_permission and the index's perms)
# (a model of an app that isn't installed now, as a built-in app's whose ready hook registered it earlier in the
# process, isn't listed: its table may not exist, and Django's admin only has installed apps' registrations)
visible_models(req) = (st = current_site(); [s for s in st.order if Juango.model_in_use(st.registry[s].model) && listed_on_index(req, st.registry[s])])
# (a ModelAdmin's has_module_permission = req -> Bool can take a model off the index and the sidebar, as Django's)
listed_on_index(req, ma) = (h = option(ma, :has_module_permission); h === nothing || Bool(h(req))) &&
    (can_view(req, ma) || can(req, ma, :add) || can(req, ma, :delete))

"""
    Admin.get_app_list(req, app_label = nothing)

The apps and models the user may see in the current site, as Django's `AdminSite.get_app_list`: each app a Dict
with `"name"`, `"app_label"`, `"app_url"`, `"has_module_perms"` and `"models"`, each model one with `"name"` (the
verbose name plural), `"object_name"`, `"model"`, `"perms"` (`"add"`, `"change"`, `"delete"`, `"view"`),
`"admin_url"`, `"add_url"` and `"view_only"`; apps by name, and their models by name (as Django's). With
`app_label`, only that app's (an empty list when the user sees none of it). The site's `get_app_list` hook, when
it has one, answers instead.
"""
function get_app_list(req, app_label = nothing)
    st = current_site()
    st.get_app_list === nothing || return collect(Any, st.get_app_list(req, app_label))
    default_app_list(req, app_label)
end
function default_app_list(req, app_label = nothing)
    st = current_site()
    models = Dict{String,Any}[]
    for k in visible_models(req)
        ma = st.registry[k]
        (app_label === nothing || ma.app == app_label) || continue
        perms = Dict{String,Any}("add" => can(req, ma, :add), "change" => can(req, ma, :change), "delete" => can(req, ma, :delete),
                                 "view" => can_view(req, ma))
        meta = modelmeta(ma.model)
        push!(models, merge(opts(ma), Dict{String,Any}(
            "name" => uppercasefirst(meta.verbose_name_plural), "object_name" => string(nameof(ma.model)), "model" => ma.model,
            "perms" => perms, "can_add" => perms["add"], "can_view" => perms["view"], "can_change" => perms["change"],
            "admin_url" => perms["view"] ? reverse_url("admin:changelist"; app = ma.app, model = ma.slug) : nothing,
            "add_url" => perms["add"] ? reverse_url("admin:add"; app = ma.app, model = ma.slug) : nothing,
            "view_only" => !perms["change"])))
    end
    # grouped by app: apps by name, and in each app its models by name, as Django's
    labels = unique(m["app_label"] for m in models)
    Any[a for a in sort([Dict{String,Any}("app_label" => l, "name" => app_verbose_name(l), "app_url" => reverse_url("admin:app_list"; app = l),
                                          "has_module_perms" => true,
                                          "models" => sort([m for m in models if m["app_label"] == l]; by = m -> m["name"])) for l in labels];
                        by = a -> lowercase(a["name"]))]
end

"The `LogEntry`s the index's recent actions come from (Django's `AdminSite.get_log_entries`): the site's hook's, else all."
get_log_entries(req) = (st = current_site(); st.get_log_entries === nothing ? objects(LogEntry) : st.get_log_entries(req))

"""
    Admin.each_context(req)

The variables every page of the current admin site has (Django's `AdminSite.each_context`): `site_title`,
`site_header`, `site_url`, `has_permission`, `available_apps` (`get_app_list`), `is_popup`,
`is_nav_sidebar_enabled`, then whatever the site's `each_context` hook adds.
"""
function each_context(req)
    st = current_site()
    authed = Juango.is_authenticated(req.user) && Juango.user_is_active(req.user)
    has_perm = authed && site_access(st, req)
    # ("/" under a script prefix is the prefix, as Django's)
    sn = st.site_url == "/" ? Juango.script_name_setting() : ""
    ctx = Dict{String,Any}(
        "site_header" => something(st.site_header, settings.SITE_NAME * " administration"),
        "site_title" => something(st.site_title, settings.SITE_NAME * " site admin"),
        "site_url" => isempty(sn) ? st.site_url : sn * "/", "has_permission" => has_perm,
        "available_apps" => has_perm ? get_app_list(req) : Any[],
        "is_popup" => is_popup(req), "is_nav_sidebar_enabled" => st.enable_nav_sidebar,
        # (the user tools' "Change password" link, for a user who has a password, as Django's)
        "has_usable_password" => req.user isa Juango.AbstractBaseUser && Juango.has_usable_password(req.user))
    st.each_context === nothing || merge_extra!(ctx, st.each_context(req))
    ctx
end
"Merge a view's `extra_context` (a Dict or NamedTuple, or `nothing`) into a page's context."
merge_extra!(ctx, extra) = (extra === nothing || foreach(((k, v),) -> ctx[string(k)] = v, pairs(extra)); ctx)

base_context(req, title) = (ctx = each_context(req); ctx["title"] = title; ctx)

# --- views -------------------------------------------------------------------------------------

admin_url_for(e::LogEntry) = (e.content_type === nothing || e.object_id === nothing || e.action_flag == DELETION) ? nothing :
    (T = Juango.model_class(e.content_type); T === nothing || !is_registered(T; site = current_site()) ? nothing :
     reverse_url("admin:change"; app = modelmeta(T).app, model = model_name(T), id = admin_quote(e.object_id)))

function index(req::Request; app = nothing, extra_context = nothing)
    st = current_site()
    apps = get_app_list(req, app)
    app === nothing || !isempty(apps) || throw(Http404("No app '$app' in this admin"))
    title = app === nothing ? something(st.index_title, gettext("Site administration")) :
            replace(gettext("%(app)s administration"), "%(app)s" => app_verbose_name(app))
    ctx = base_context(req, title)
    # (each model's count of objects, on the index's own copy of the list)
    count_of(m) = (ma = m isa AbstractDict && haskey(m, "model") ? get(st.registry, admin_key(m["model"]), nothing) : nothing;
                   ma === nothing ? m : merge(m, Dict{String,Any}("count" => can_view(req, ma) ? count(admin_queryset(ma, req)) : nothing)))
    apps = Any[merge(a, Dict{String,Any}("models" => Any[count_of(m) for m in a["models"]])) for a in apps]
    ctx["app_list"] = apps
    ctx["model_list"] = Any[m for a in apps for m in a["models"]]
    ctx["app_label"] = app
    if app === nothing
        recent = req.user isa Juango.AbstractBaseUser ? collect(select_related(filter(get_log_entries(req); user = req.user), :content_type)[1:10]) : LogEntry[]
        ctx["recent_actions"] = [Dict{String,Any}("entry" => e, "url" => admin_url_for(e),
                                                  "type" => e.content_type === nothing ? "" : e.content_type.model) for e in recent]
    else
        ctx["recent_actions"] = Dict{String,Any}[]
    end
    merge_extra!(ctx, extra_context)
    render(req, app === nothing ? site_template(st, :index, "admin/index.html") :
                site_template(st, :app_index, ["admin/$app/app_index.html", "admin/app_index.html"]), ctx)
end
"An app's page in the admin (`/admin/<app_label>/`): its models."
app_index(req::Request; app, extra_context = nothing) = index(req; app = app, extra_context)

function admin_login(req::Request; extra_context = nothing)
    # (already logged in with access: on to where the login would go, as Django's)
    if req.method == "GET" && Juango.is_authenticated(req.user) && Juango.user_is_active(req.user) && site_access(current_site(), req)
        return Juango.HttpResponseRedirect(Juango.safe_next(req, reverse_url("admin:index")))
    end
    # (the site's title and header, as Django's AdminSite.login passes each_context, #235)
    st = current_site()
    LoginView(template = site_template(st, :login, "admin/login.html"), redirect_url = reverse_url("admin:index"), require_staff = true,
              form_class = something(st.login_form, Juango.AuthenticationForm),
              extra_context = r -> merge_extra!(base_context(r, gettext("Log in")), extra_context))(req)
end
"Whether the request's user may use this admin site."
site_access(st, req) = st.has_permission === nothing ? Juango.user_is_staff(req.user) : st.has_permission(req)

"""
The site's "Change password" page for the logged-in staff user (Django's `AdminSite.password_change`): the old
password and the new one twice, in the admin's look; then `password_change_done` (#295).
"""
function admin_password_change(req::Request; extra_context = nothing)
    req.meta[:sensitive_post_parameters] = :all      # (Django's sensitive_post_parameters(): every POST parameter)
    u = req.user
    # (the site's password_change_form, as Django's AdminSite.password_change_form: data -> form)
    pcf = current_site().password_change_form
    data = req.method == "POST" ? req.POST : nothing
    form = pcf === nothing ? Juango.PasswordChangeForm(data) : pcf(data)
    if req.method == "POST" && is_valid(form)
        Juango.check_password(u, form.cleaned_data[:old_password]) ||
            add_error!(form, :old_password, gettext("Your old password was entered incorrectly. Please enter it again."))
        if isempty(form.errors) && Juango.check_new_password!(form, u)
            Juango.set_password!(u, form.cleaned_data[:new_password1])
            save!(u)
            Juango.update_session_auth_hash!(req, u)
            return Juango.HttpResponseRedirect(reverse_url("admin:password_change_done"))
        end
    end
    ctx = merge!(base_context(req, gettext("Password change")), Dict{String,Any}("form" => form))
    merge_extra!(ctx, extra_context)
    Juango.add_never_cache_headers!(render(req, site_template(current_site(), :password_change, "admin/password_change_form.html"), ctx))
end
admin_password_change_done(req::Request; extra_context = nothing) =
    Juango.add_never_cache_headers!(render(req, site_template(current_site(), :password_change_done, "admin/password_change_done.html"),
                                           merge_extra!(base_context(req, gettext("Password change successful")), extra_context)))

function admin_logout(req::Request; extra_context = nothing)
    req.method == "POST" || return Juango.HttpResponseNotAllowed(["POST"])
    Juango.logout!(req)
    render(req, site_template(current_site(), :logout, "admin/logged_out.html"), merge_extra!(base_context(req, gettext("Logged out")), extra_context))
end
"A site page: the site's own view for it (`index_view = req -> ...`, AdminSite's), else the admin's."
function site_page(which::Symbol, default)
    function (req::Request; kw...)
        h = get(current_site().views, which, nothing)
        h === nothing && return default(req; kw...)
        Juango.to_response(which === :app_index ? h(req, kw[:app]) : h(req))
    end
end

function header_label(ma::ModelAdmin, col)
    col isa Pair && return string(col.first)
    col isa Display && return something(col.description, "")
    col === :__str__ && return uppercasefirst(modelmeta(ma.model).verbose_name)
    rf = related_column_field(ma.model, col)
    rf === nothing || return label(rf)                          # ("parent__name": the field's label, as Django's)
    f = findfield(modelmeta(ma.model), Symbol(col))
    f === nothing ? uppercasefirst(replace(string(col), '_' => ' ')) : label(f)
end

"""
The field at the end of a list_display column through relations (`:parent__name`, Django 5.1's
related-field columns), or nothing for other columns.
"""
Base.@nospecializeinfer function related_column_field(@nospecialize(T::Type), col)
    col isa Union{Symbol,AbstractString} || return nothing
    col isa Symbol && !has_dunder(col) && return nothing        # (asked for each cell: no string made for a plain name)
    parts = split(string(col), "__")
    length(parts) > 1 || return nothing
    M = T
    for (i, part) in enumerate(parts)
        f = findfield(modelmeta(M), Symbol(part))
        f === nothing && return nothing
        i == length(parts) && return f
        f.kind in (:fk, :o2o) || return nothing
        M = related_model(f)
    end
    nothing
end
# A change list's rows and cells, as the template reads them (row.id, row.cells, cell.value, cell.link ...). One object
# each: as NamedTuples of the values' types they were built through a Tuple, and copied out each time a field was read.
# (The SafeString fields are Any: one stored inline would be boxed again for each read.)
mutable struct ChangeListCell
    value::Any
    link::Bool
end
mutable struct ChangeListRow
    id::String
    cells::Vector{Any}
    hidden::Any
    nonfield::Any
    ncols::Int
    url::String
    popup_value::Any
end
# (kept boxed: read from a Vector{Any}, each row gets this one object; a constant SafeString was boxed anew for each)
const EMPTY_SAFE_BOX = Any[SafeString("")]
"Whether a name has `__` in it, read from the Symbol itself (a Symbol's text is never freed)."
function has_dunder(s::Symbol)
    p = Base.unsafe_convert(Ptr{UInt8}, s)
    prev = 0x00
    while (b = unsafe_load(p)) != 0x00
        b == UInt8('_') && prev == UInt8('_') && return true
        prev = b
        p += 1
    end
    false
end
"The value of a related-field column: through the relations, nothing where one is empty."
Base.@nospecializeinfer function related_column_value(@nospecialize(obj), col)
    v = obj
    for part in split(string(col), "__")
        v === nothing && return nothing
        v = getproperty(v, Symbol(part))
    end
    v
end

Base.@nospecializeinfer function raw_cell(ma::ModelAdmin, @nospecialize(obj), col)
    col isa Pair && return col.second(obj)
    col isa Display && return col.f(obj)
    col === :__str__ && return string(obj)
    rf = related_column_field(ma.model, col)
    if rf !== nothing
        v = related_column_value(obj, col)
        return rf.choices !== nothing && v !== nothing ? Juango.choice_label(Juango.field_choices(rf), v) : v
    end
    f = findfield(modelmeta(ma.model), Symbol(col))
    val = getproperty(obj, Symbol(col))
    f !== nothing && f.choices !== nothing && return Juango.choice_label(Juango.field_choices(f), val)
    val
end
Base.@nospecializeinfer function cell_value(ma::ModelAdmin, @nospecialize(obj), col)
    empty = col isa Display && col.empty_value !== nothing ? col.empty_value : admin_empty_value(ma)
    # a model field's value as Django's display_for_field (its choices, kind and decimal places)
    f = col isa Union{Symbol,AbstractString} && col !== :__str__ ?
        something(related_column_field(ma.model, col), findfield(modelmeta(ma.model), Symbol(col)), Some(nothing)) : nothing
    if f isa Field && f.kind ∉ (:fk, :m2m)
        v = related_column_field(ma.model, col) === nothing ? getproperty(obj, Symbol(col)) : related_column_value(obj, col)
        return display_for_field(v, f, empty)
    end
    v = raw_cell(ma, obj, col)
    display_for_value(v, empty; boolean = col isa Display && col.boolean)
end

"The ORDER BY a list_display column sorts by (`nothing`: not sortable): a field's name, or a display's `ordering`."
function column_ordering(ma::ModelAdmin, col, req = nothing)
    # (get_sortable_by = req -> names, as Django's)
    gsb = option(ma, :get_sortable_by)
    sb = gsb === nothing || req === nothing ? option(ma, :sortable_by) : Symbol.(collect(gsb(req)))
    name = col isa Symbol ? col : col isa Display ? nothing : col isa AbstractString ? Symbol(col) : nothing
    sb !== nothing && !(name in sb) && !(col isa Display && col.ordering isa AbstractString && Symbol(lstrip(col.ordering, '-')) in sb) && return nothing
    col isa Display && return col.ordering
    (name === nothing || name === :__str__) && return nothing
    related_column_field(ma.model, name) === nothing || return string(name)      # (sorted by the lookup)
    f = findfield(modelmeta(ma.model), name)
    f === nothing || f.kind in (:m2m, :gfk, :grel) ? nothing : string(attname(f))
end

"The change list's column headers: the label, and for sortable columns the link that sorts by it (or flips it)."
function column_headers(req::Request, ma::ModelAdmin, cols, spec)
    out = Any[]
    for (i, c) in enumerate(cols)
        if column_ordering(ma, c, req) === nothing
            push!(out, (label = header_label(ma, c), url = nothing, sorted = nothing, priority = 0))
            continue
        end
        k = findfirst(x -> x[1] == i, spec)
        # clicking a column sorts by it first; clicking the first sorted column flips it
        new = k === nothing ? vcat([(i, false)], spec) : k == 1 ? vcat([(i, !spec[1][2])], spec[2:end]) : vcat([spec[k]], deleteat!(copy(spec), k))
        push!(out, (label = header_label(ma, c), url = query_with(req, "o" => spec_string(new)),
                    sorted = k === nothing ? nothing : spec[k][2] ? "desc" : "asc", priority = k === nothing ? 0 : k))
    end
    out
end

"`?o=2.-1` (Django's format): the list_display columns to sort by, 1-based, `-` for descending."
function sort_spec(req::Request, ma::ModelAdmin, cols)
    raw = get(req.GET, "o", "")
    spec = Tuple{Int,Bool}[]
    for part in split(raw, '.'; keepempty = false)
        desc = startswith(part, "-")
        i = tryparse(Int, lstrip(part, '-'))
        (i === nothing || !(1 <= i <= length(cols)) || column_ordering(ma, cols[i], req) === nothing) && continue
        any(x -> x[1] == i, spec) || push!(spec, (i, desc))
    end
    spec
end
function spec_ordering(ma::ModelAdmin, cols, spec, req = nothing)
    out = Any[]
    for (i, desc) in spec
        o = column_ordering(ma, cols[i], req)
        if o isa AbstractString
            d = startswith(o, "-")
            push!(out, (desc != d ? "-" : "") * lstrip(o, '-'))
        elseif o isa Juango.OrderBy         # (reversed for a descending sort, as Django's reverse_ordering)
            push!(out, desc ? Juango.OrderBy(o.expr, !o.descending, o.nulls_first === nothing ? nothing : !o.nulls_first) : o)
        else                                # an expression: ascending, or descending
            push!(out, Juango.OrderBy(o, desc, nothing))
        end
    end
    out
end
spec_string(spec) = join([(d ? "-" : "") * string(i) for (i, d) in spec], ".")

format_value(::Nothing) = "-"
format_value(v::Bool) = SafeString(v ? "<span class=\"yes\" title=\"True\">✔</span>" : "<span class=\"no\" title=\"False\">✘</span>")
# dates and datetimes in DATE_FORMAT and DATETIME_FORMAT (the language's, else the settings'), an aware one in the
# current time zone: Django's formats.localize(template_localtime(value))
format_value(v::DateTime) = format_date(v, Juango.get_format("DATETIME_FORMAT"))
format_value(v::Date) = format_date(v, Juango.get_format("DATE_FORMAT"))
format_value(v::Juango.TimeZones.ZonedDateTime) = format_date(Juango.localtime(v), Juango.get_format("DATETIME_FORMAT"))
format_value(v::AbstractString) = isempty(v) ? "-" : v
format_value(v) = v

"A boolean as the admin shows it: ✔, ✘, or ? for unknown (Django's _boolean_icon)."
boolean_icon(v) = v === true ? format_value(true) : v === false ? format_value(false) :
                  SafeString("<span class=\"unknown\" title=\"None\">?</span>")
"JSON as Python's json.dumps writes it (`\", \"` and `\": \"` between items), as Django's admin shows a JSONField."
py_json(v::AbstractDict) = "{" * join((Juango.JSON.json(string(k)) * ": " * py_json(x) for (k, x) in v), ", ") * "}"
py_json(v::Union{AbstractVector,Tuple}) = "[" * join((py_json(x) for x in v), ", ") * "]"
py_json(v) = Juango.JSON.json(v)

"""
    display_for_value(value, empty_value_display; boolean = false)

How the admin shows a value that isn't a model field's (Django's `admin.utils.display_for_value`): `empty_value_display`
for nothing, `DB_DEFAULT` or blank text (text is shown stripped), a list joined with commas, numbers in the
language's format, booleans as True/False (or as icons with `boolean`).
"""
function display_for_value(@nospecialize(v), empty; boolean::Bool = false)
    boolean && return boolean_icon(v === Juango.DB_DEFAULT ? nothing : v)
    (v === nothing || v === Juango.DB_DEFAULT) && return empty
    v isa Union{AbstractVector,Tuple,AbstractDict} && isempty(v) && return empty          # (Django's EMPTY_VALUES)
    v isa SafeString && return v
    v isa Bool && return v ? "True" : "False"
    v isa Union{Date,DateTime,Juango.TimeZones.ZonedDateTime} && return format_value(v)
    v isa Real && return Juango.number_format(v)
    v isa Union{AbstractVector,Tuple} && return join((Juango.display_string(x) for x in v), ", ")
    v isa AbstractString && return (t = strip(v); isempty(t) ? empty : String(t))
    v
end

"""
    display_for_field(value, field, empty_value_display)

How the admin shows a model field's value (Django's `admin.utils.display_for_field`): a choice's label (a choice
for nothing too), a boolean's icon (? for unknown), a decimal with the field's decimal places, a URL as a link
when it's a safe one, JSON as JSON, else as `display_for_value`.
"""
function display_for_field(@nospecialize(v), f::Field, empty)
    if f.choices !== nothing
        for c in Juango.field_choices(f)
            isequal(c.first, v) && return string(c.second)
        end
        (v === nothing || v === Juango.DB_DEFAULT) && return empty
        return string(v)
    end
    f.kind === :bool && return boolean_icon(v === Juango.DB_DEFAULT ? nothing : v)
    (v === nothing || v === Juango.DB_DEFAULT || (v isa AbstractString && isempty(v))) && return empty
    (v isa Union{AbstractVector,AbstractDict} && isempty(v)) && return empty          # (Django's empty_values)
    f.kind === :json && return py_json(v)
    f.kind === :decimal && f.decimal_places !== nothing && return Juango.number_format(v; decimals = f.decimal_places)
    if f.kind === :url
        u = string(v)
        return occursin(r"^(https?|ftps?)://"i, u) ? SafeString("<a href=\"$(Juango.escape_html(u))\">$(Juango.escape_html(u))</a>") : u
    end
    display_for_value(v, empty)
end

function query_with(req::Request, changes::Pair...)
    q = copy(req.GET)
    delete!(q.data, "page")
    for (k, v) in changes
        v === nothing ? delete!(q.data, string(k)) : (q.data[string(k)] = [string(v)])
    end
    s = urlencode(q)
    isempty(s) ? "?" : "?" * s
end

"""
The change list's filters, as Django's `FieldListFilter`s, each a NamedTuple `(title, params, choices, apply,
has_output, template)`: the query parameters it reads, its choices (a label and the parameters it sets),
`apply(qs, values)` with the values of its parameters that the request has (a parameter given several times
filters by any of its values, as Django's), whether it's shown and used at all (Django's `has_output`), and the
template its sidebar section is rendered with. For a field (or a path through relations, `"author__name"`) by its
kind, with Django's parameter names:

* a boolean: `f__exact` = 1/0 (and `f__isnull` = True for a nullable one: "Unknown")
* choices: `f__exact`, one per choice (and `f__isnull` when a choice is `nothing`)
* a date or datetime: `f__gte` / `f__lt` for Today, Past 7 days, This month, This year (and
  `f__isnull` for No date / Has date when nullable)
* a foreign key, many-to-many or reverse relation: `f__id__exact`, one per related object in its
  admin's (or model's) order, and `f__isnull` = True for none; `:f => :related_only` lists only
  the objects in use; shown only with more than one choice
* any other field: `f`, one per value in use (and `f__isnull` = True for rows without one)
* `:f => :empty`: `f__isempty` = 1/0
* `:f => Admin.BooleanFieldListFilter` (or `ChoicesFieldListFilter`, `DateFieldListFilter`, `AllValuesFieldListFilter`,
  `RelatedFieldListFilter`, `RelatedOnlyFieldListFilter`, `EmptyFieldListFilter`): that filter whatever the field
* `:f => Admin.FieldListFilter(...)`: a filter of your own for the field
* an `Admin.ListFilter`: its own parameter
"""
function list_filters(req::Request, ma::ModelAdmin)
    out = Any[]
    for entry in list_filter(ma, req)
        if entry isa ListFilter
            push!(out, simple_list_filter(req, ma, entry))
            continue
        end
        name, how = entry isa Pair ? (string(entry.first), entry.second) : (string(entry), :field)
        r = filter_field(ma.model, name)
        r === nothing && continue
        fl = how isa FieldListFilter ? custom_field_list_filter(req, ma, name, r, how) : field_list_filter(req, ma, name, r..., Symbol(how))
        fl === nothing || push!(out, fl)
    end
    out
end

"A filter's values as lists (a Dict of single values, as a choice's parameters, too)."
filter_value_lists(vals) = Dict{String,Vector{String}}(String(k) => (v isa AbstractString ? [String(v)] : String[string(x) for x in v]) for (k, v) in vals)
"A filter's NamedTuple; `apply(qs, values)` takes the values as lists or single ones."
make_filter(title, params, choices, apply; has_output::Bool = true, template = "admin/filter.html") =
    (title = string(title), params = collect(String, params), choices = choices,
     apply = (qs, vals) -> apply(qs, filter_value_lists(vals)), has_output = has_output, template = template)

"An `Admin.ListFilter` (Django's SimpleListFilter): its lookups, its last value (as Django's `value()`), shown when it has lookups."
function simple_list_filter(req, ma::ModelAdmin, entry::ListFilter)
    lk = entry.lookups(req, ma)
    ch = Tuple{String,Dict{String,String}}[(string(l), Dict(entry.parameter => string(v))) for (v, l) in something(lk, ())]
    make_filter(entry.title, [entry.parameter], ch, (qs, vals) -> something(entry.queryset(req, qs, last(vals[entry.parameter])), qs);
                has_output = !isempty(ch), template = something(entry.template, "admin/filter.html"))
end

"""
One value of a query parameter as a `Q` (Django's prepare_lookup_value): `f__isnull` as a boolean, `f__in` split at
`separator` (each part a value of the model's own field `f`), a value of the model's own field converted to it; a value
that isn't one is a `BadFilterValue`.
"""
Base.@nospecializeinfer function lookup_q(@nospecialize(T::Type), k::AbstractString, v::AbstractString; separator::AbstractString = ",")
    parts = split(k, "__")
    f = findfield(modelmeta(T), Symbol(parts[1]))
    lk = String(parts[end])
    # (converted for the model's own field: f, or f__<lookup> for a lookup that compares values)
    own = f !== nothing && (length(parts) == 1 || (length(parts) == 2 && is_lookup_name(lk) &&
                                                   lk in ("exact", "gt", "gte", "lt", "lte", "ne", "in")))
    val = if lk == "isnull" && length(parts) > 1
        isnull_value(v)
    elseif lk == "in" && length(parts) > 1
        xs = split(v, separator)
        own ? (c = Any[filter_value(f, x) for x in xs]; any(isnothing, c) ? nothing : c) : String.(xs)
    else
        own ? filter_value(f, v) : v
    end
    val === nothing && throw(BadFilterValue(String(k)))
    Q(Symbol(k) => val)
end
"Several values of one parameter: any of them (Django's build_q_object_from_lookup_parameters)."
any_of(qs) = reduce(|, qs)

"""
    Admin.FieldListFilter(; expected_parameters = nothing, list_separator = ",", queryset = nothing, choices = nothing,
                          has_output = nothing, title = nothing, template = nothing, base = :field)

A list filter of your own for a field (Django's `FieldListFilter` subclass), given with the field:
`list_filter = [:name => Admin.FieldListFilter(expected_parameters = path -> [path * "__in"], list_separator = "|")]`.
It starts from the field's own filter (`base`: `:field`, or `Admin.BooleanFieldListFilter` & co.) and changes:

* `expected_parameters = path -> names`: the query parameters it takes; a parameter's values filter as lookups
  (`name__in=a|b` with the `list_separator`, `f__isnull=True`, several values: any of them), as Django's
  `FieldListFilter.queryset`; the base filter's choices that set other parameters are left out;
* `queryset = (req, qs, values) -> qs`: the filtering, with the request's values (a Dict of lists);
* `choices = (req, ma, path) -> [label => Dict(param => value), ...]`: the sidebar's choices after "All";
* `has_output = (req, ma) -> Bool` (or a Bool): whether it's shown and used; `title`, `template` (default
  `admin/filter.html`, which gets `title`, `choices` and `spec`).
"""
Base.@kwdef struct FieldListFilter
    expected_parameters::Any = nothing
    list_separator::String = ","
    queryset::Any = nothing
    choices::Any = nothing
    has_output::Any = nothing
    title::Any = nothing
    template::Any = nothing
    base::Symbol = :field
end

"An `Admin.FieldListFilter` for a field: its base filter with the parts it changes."
function custom_field_list_filter(req, ma::ModelAdmin, path::String, r, flf::FieldListFilter)
    fl = field_list_filter(req, ma, path, r..., flf.base)
    fl === nothing && return nothing
    params = flf.expected_parameters === nothing ? fl.params : collect(String, flf.expected_parameters(path))
    T = ma.model
    sep = flf.list_separator
    apply = flf.queryset !== nothing ? ((qs, vals) -> something(flf.queryset(req, qs, vals), qs)) :
            flf.expected_parameters === nothing ? ((qs, vals) -> fl.apply(qs, vals)) :
            ((qs, vals) -> begin
                for (k, vs) in vals
                    qs = filter(qs, any_of([lookup_q(T, k, v; separator = sep) for v in vs]))
                end
                qs
            end)
    choices = flf.choices !== nothing ?
        Tuple{String,Dict{String,String}}[(string(l), Dict{String,String}(string(k) => string(v) for (k, v) in ps)) for (l, ps) in flf.choices(req, ma, path)] :
        Tuple{String,Dict{String,String}}[c for c in fl.choices if all(in(params), keys(c[2]))]
    ho = flf.has_output === nothing ? (flf.expected_parameters === nothing ? fl.has_output : true) :
         flf.has_output isa Bool ? flf.has_output : Bool(flf.has_output(req, ma))
    make_filter(something(flf.title, fl.title), params, choices, apply; has_output = ho, template = something(flf.template, fl.template))
end

# Django's FieldListFilter classes, to give with a field: list_filter = [:is_staff => Admin.BooleanFieldListFilter]
"Django's `BooleanFieldListFilter`: Yes, No (and Unknown), `f__exact` = 1/0."
const BooleanFieldListFilter = :boolean
"Django's `ChoicesFieldListFilter`: one choice per field choice, `f__exact`."
const ChoicesFieldListFilter = :choices
"Django's `DateFieldListFilter`: Today, Past 7 days, This month, This year (`f__gte`, `f__lt`)."
const DateFieldListFilter = :date
"Django's `AllValuesFieldListFilter`: the values in use (a foreign key's too, as its key values), `f`."
const AllValuesFieldListFilter = :all_values
"Django's `RelatedFieldListFilter`: the related objects, `f__id__exact`."
const RelatedFieldListFilter = :related
"Django's `RelatedOnlyFieldListFilter`: the related objects in use."
const RelatedOnlyFieldListFilter = :related_only
"Django's `EmptyFieldListFilter`: Empty, Not empty, `f__isempty`."
const EmptyFieldListFilter = :empty

"""
The field a list filter path ends at: `(field, kind, related, nullable, title)`, where `kind` is
`:field` for a model field, `:m2m` for a many-to-many field and `:reverse` for a reverse relation
(`related` is the model at the other end of a relation), or nothing for an unknown path.
"""
Base.@nospecializeinfer function filter_field(@nospecialize(T::Type), path::String)
    M = T
    parts = split(path, "__")
    for (i, part) in enumerate(parts)
        last = i == length(parts)
        f = findfield(modelmeta(M), Symbol(part))
        if f !== nothing
            last && return (f, :field, f.kind in (:fk, :o2o) ? related_model(f) : nothing, f.null, label(f))
            f.kind in (:fk, :o2o) || return nothing
            M = related_model(f)
            continue
        end
        m = findfirst_m2m(modelmeta(M), Symbol(part))
        if m !== nothing
            last && return (m, :m2m, related_model(m), true, label(m))
            M = related_model(m)
            continue
        end
        # the reverse side of a many-to-many field (books_contributed)
        rm = findfirst(r -> !r[3] && string(Juango.reverse_query_name(r[2])) == part, Juango.m2m_relations(M))
        if rm !== nothing
            r = Juango.m2m_relations(M)[rm]
            last && return (r[2], :m2m, r[2].model, true, modelmeta(r[2].model).verbose_name_plural)
            M = r[2].model
            continue
        end
        rev = Juango.find_reverse(M, part)
        rev === nothing && return nothing
        last && return (rev[3], :reverse, rev[2], true, modelmeta(rev[2]).verbose_name)
        M = rev[2]
    end
    nothing
end

"A filter parameter's value as a value of the field (nothing when it isn't one)."
function filter_value(f, v::AbstractString)
    k = f.kind
    (k in Juango.INT_KINDS || k in (:fk, :o2o, :auto)) && return tryparse(Int, v)
    k === :float && return tryparse(Float64, v)
    k === :decimal && return (try Juango.Decimal(v) catch; nothing end)
    k === :bool && return v in ("1", "True", "true") ? true : v in ("0", "False", "false") ? false : nothing
    k === :date && return tryparse(Date, v)
    k === :datetime && return something(tryparse(DateTime, replace(v, ' ' => 'T')), (d = tryparse(Date, v); d === nothing ? nothing : DateTime(d)), Some(nothing))
    k === :uuid && return tryparse(Juango.UUIDs.UUID, v)
    String(v)
end
isnull_value(v) = v in ("True", "true", "1") ? true : v in ("False", "false", "0") ? false : nothing

"A date filter's bound as a value of a date or datetime field (midnight in the current time zone)."
function date_bound(f, d::Date)
    f.kind === :date && return d
    dt = DateTime(d)
    settings.USE_TZ ? Juango.TimeZones.ZonedDateTime(dt, Juango.get_current_timezone()) : dt
end

struct BadFilterValue <: Exception
    param::String
end

Base.@nospecializeinfer function field_list_filter(req, ma::ModelAdmin, path::String, @nospecialize(f), kind::Symbol, @nospecialize(rel), nullable::Bool, title, mode::Symbol)
    mode in (:field, :empty, :related, :related_only, :boolean, :choices, :date, :all_values) ||
        throw(ArgumentError("list_filter: unknown filter '$mode' for '$path' (a field, or Admin.BooleanFieldListFilter & co.)"))
    empty_label = admin_empty_value(ma)
    P(x) = path * "__" * x
    sym(k) = Symbol(k)
    choice(l, ps...) = (string(l), Dict{String,String}(string(k) => string(v) for (k, v) in ps))
    # (a parameter's values: any of them, each converted by conv; one that isn't a value is a BadFilterValue)
    anyof(key, lookup, vs, conv) = any_of([(x = conv(v); x === nothing ? throw(BadFilterValue(key)) : Q(sym(lookup) => x)) for v in vs])
    if mode === :empty                                  # Django's EmptyFieldListFilter
        key = P("isempty")
        text = kind === :field && (f.kind in Juango.STRING_KINDS || f.kind === :citext)
        empty_q = text ? Q(sym(P("isnull")) => true) | Q(sym(path) => "") : Q(sym(P("isnull")) => true)
        return make_filter(title, [key], [choice(gettext("Empty"), key => "1"), choice(gettext("Not empty"), key => "0")],
                           (qs, vals) -> (v = last(vals[key]); v == "1" ? filter(qs, empty_q) : v == "0" ? filter(qs, !empty_q) : throw(BadFilterValue(key))))
    end
    # (an isnull parameter: its last value, as Django's get_last_value_from_parameters)
    isnull_apply(qs, vals) = haskey(vals, P("isnull")) ?
        (b = isnull_value(last(vals[P("isnull")])); b === nothing ? throw(BadFilterValue(P("isnull"))) : filter(qs, Q(sym(P("isnull")) => b))) : qs
    mode === :related && rel === nothing && throw(ArgumentError("list_filter: '$path' isn't a relation, for RelatedFieldListFilter"))
    if rel !== nothing && mode in (:field, :related, :related_only)    # RelatedFieldListFilter / RelatedOnlyFieldListFilter
        # (a key to another field than the id filters on it: department__code__exact, as Django's target_field)
        tf = kind === :field && f.kind === :fk ? Juango.fk_to_field(f) : nothing
        key = tf === nothing ? P("id__exact") : P(string(tf) * "__exact")
        objs = if mode === :related_only
            ids = unique(x for x in values_list(admin_queryset(ma, req), sym(P("id")); flat = true) if x !== nothing)
            collect(filter(objects(rel); id__in = collect(Any, ids)))
        else
            # (a foreign key's limit_choices_to leaves out what it couldn't point at, as Django's get_choices)
            lc = kind === :field ? limit_choices_of(f) : nothing
            lc isa Function && (lc = lc())
            collect(lc === nothing ? objects(rel) : Juango.complex_filter(objects(rel), lc))
        end
        relma = get(current_site().registry, admin_key(rel), nothing)
        ords = relma !== nothing ? ordering(relma, req) : Any[]
        isempty(ords) || (objs = collect(order_by(filter(objects(rel); id__in = Any[o.id for o in objs]), ords...)))
        ch = Tuple{String,Dict{String,String}}[]         # (a loop: a comprehension's generator is compiled again for each model)
        for o in objs
            push!(ch, choice(string(o), key => (tf === nothing ? Juango.pk_string(o) : string(Juango.target_value(f, o)))))
        end
        nullable && push!(ch, choice(empty_label, P("isnull") => "True"))
        conv = tf === nothing ? (v -> Juango.parse_pk(rel, v)) : (v -> filter_value(Juango.getfield_meta(rel, tf), v))
        # (shown with more than one choice, as Django's has_output)
        return make_filter(title, [key, P("isnull")], ch,
                           (qs, vals) -> isnull_apply(haskey(vals, key) ? filter(qs, anyof(key, key, vals[key], conv)) : qs, vals);
                           has_output = length(ch) > 1)
    end
    if mode === :boolean || (mode === :field && f.kind === :bool)    # BooleanFieldListFilter
        key = P("exact")
        ch = f.choices !== nothing ? [choice(string(c.second), key => (c.first ? "1" : "0")) for c in Juango.field_choices(f) if c.first isa Bool] :
             [choice(gettext("Yes"), key => "1"), choice(gettext("No"), key => "0")]
        f.null && push!(ch, choice(gettext("Unknown"), P("isnull") => "True"))
        return make_filter(title, [key, P("isnull")], ch,
                           (qs, vals) -> isnull_apply(haskey(vals, key) ? filter(qs, anyof(key, path, vals[key], v -> filter_value(f, v))) : qs, vals))
    end
    if mode === :choices || (mode === :field && f.choices !== nothing)    # ChoicesFieldListFilter
        key = P("exact")
        ch = Tuple{String,Dict{String,String}}[]
        none = nothing
        for c in something(Juango.field_choices(f), ())
            c.first === nothing ? (none = string(c.second)) : push!(ch, choice(c.second, key => c.first))
        end
        none === nothing || push!(ch, choice(none, P("isnull") => "True"))
        return make_filter(title, [key, P("isnull")], ch,
                           (qs, vals) -> isnull_apply(haskey(vals, key) ? filter(qs, anyof(key, path, vals[key], v -> filter_value(f, v))) : qs, vals))
    end
    if mode === :date || (mode === :field && f.kind in (:date, :datetime))    # DateFieldListFilter
        gte, lt = P("gte"), P("lt")
        today = Juango.localdate()
        month1 = Date(year(today), month(today), 1)
        bound = string     # (the date; midnight in the current time zone)
        ch = [choice(gettext("Today"), gte => bound(today), lt => bound(today + Day(1))),
              choice(gettext("Past 7 days"), gte => bound(today - Day(7)), lt => bound(today + Day(1))),
              choice(gettext("This month"), gte => bound(month1), lt => bound(month1 + Month(1))),
              choice(gettext("This year"), gte => bound(Date(year(today), 1, 1)), lt => bound(Date(year(today) + 1, 1, 1)))]
        if f.null
            push!(ch, choice(gettext("No date"), P("isnull") => "True"), choice(gettext("Has date"), P("isnull") => "False"))
        end
        return make_filter(title, [gte, lt, P("isnull")], ch,
                           (qs, vals) -> begin
                               for k in (gte, lt)            # (the last value, as Django's date_params)
                                   haskey(vals, k) || continue
                                   d = tryparse(Date, first(last(vals[k]), 10))
                                   d === nothing && throw(BadFilterValue(k))
                                   qs = filter(qs, Q(sym(k) => date_bound(f, d)))
                               end
                               isnull_apply(qs, vals)
                           end)
    end
    # AllValuesFieldListFilter: the values in use
    vals_ = collect(values_list(order_by(distinct(values_list(admin_queryset(ma, req), sym(path))), path), sym(path); flat = true))
    has_null = any(isnothing, vals_)
    ch = [choice(string(v), path => string(v)) for v in unique(vals_) if v !== nothing]
    has_null && push!(ch, choice(empty_label, P("isnull") => "True"))
    vf = kind === :field ? f : nothing
    make_filter(title, [path, P("isnull")], ch,
                (qs, vals) -> isnull_apply(haskey(vals, path) ? filter(qs, anyof(path, path, vals[path], v -> vf === nothing ? String(v) : filter_value(vf, v))) : qs, vals))
end

"The values a request has for a filter's parameters: each parameter's non-empty values (a parameter may be given more than once)."
function filter_values(req::Request, fl)
    out = Dict{String,Vector{String}}()
    for p in fl.params
        vs = String[v for v in Juango.getlist(req.GET, p) if !isempty(v)]
        isempty(vs) || (out[p] = vs)
    end
    out
end
"Whether a choice (its parameters) is the request's (Django's `selected`): every value it sets is chosen, and nothing else of the filter is."
choice_selected(cur, ps) = !isempty(cur) && all(in(keys(ps)), keys(cur)) && all(((k, v),) -> haskey(cur, k) && v in cur[k], ps)

"""
The filter sidebar. With `base` (the searched queryset) and facets on, each choice shows how many
rows it would leave, counting the search and the other filters (Django 5's facets).
"""
filter_specs(req::Request, ma::ModelAdmin, filters = list_filters(req, ma); base = nothing, facets::Bool = false) =
    filter_sidebar(req, ma, filters, base, facets)

# (positional, so the searched queryset isn't specialized on: compiled once, not for each model)
Base.@nospecializeinfer function filter_sidebar(req::Request, ma::ModelAdmin, filters, @nospecialize(base), facets::Bool)
    specs = Any[]
    for fl in filters
        fl.has_output || continue                     # (Django's has_output: a filter with nothing to offer isn't shown)
        cur = filter_values(req, fl)
        others = nothing
        if facets && base !== nothing                 # the queryset with every other filter applied
            others = base
            for f2 in filters
                (f2 === fl || !f2.has_output) && continue
                v2 = filter_values(req, f2)
                isempty(v2) || (others = try f2.apply(others, v2) catch e; e isa BadFilterValue ? others : rethrow() end)
            end
        end
        clear = [p => nothing for p in fl.params]
        choices = Any[Dict{String,Any}("label" => others === nothing ? gettext("All") : string(gettext("All"), " (", count(others), ")"),
                                       "url" => query_with(req, clear...), "selected" => isempty(cur))]
        for (l, ps) in fl.choices
            n = others === nothing ? nothing : (try count(fl.apply(others, ps)) catch e; e isa BadFilterValue ? 0 : rethrow() end)
            push!(choices, Dict{String,Any}("label" => n === nothing ? l : string(l, " (", n, ")"),
                                            "url" => query_with(req, clear..., ps...), "selected" => choice_selected(cur, ps)))
        end
        for c in choices          # (Django's names too: display, query_string)
            c["display"] = c["label"]; c["query_string"] = c["url"]
        end
        push!(specs, Dict{String,Any}("title" => fl.title, "choices" => choices, "template" => fl.template))
    end
    specs
end

"""
One step of a lookup path from model `M`: `(is_relation, next_model, is_key, to_field, parent_link)`,
or `nothing` when `part` names no field or relation (a lookup such as `exact`, or a custom filter's parameter).
"""
Base.@nospecializeinfer function lookup_step(@nospecialize(M::Type), part::AbstractString)
    meta = modelmeta(M)
    if part in ("id", "pk") && !Juango.natural_pk(M)
        return (false, nothing, true, nothing, false)          # the automatic key (Django's auto_field)
    end
    f = part == "pk" ? Juango.pk_fields(M)[1] : findfield(meta, Symbol(part))
    if f !== nothing
        rel = f.kind in (:fk, :o2o)
        return (rel, rel ? related_model(f) : nothing, f.primary_key, rel ? f.to_field : nothing, false)
    end
    P = Juango.table_parent(M)
    P !== nothing && Symbol(part) === Juango.parent_accessor(M) && return (true, P, false, nothing, true)
    m = Juango.find_m2m_query(M, part)
    m !== nothing && return (true, m[3] ? related_model(m[2]) : m[2].model, false, nothing, false)
    r = Juango.find_reverse(M, part)
    r !== nothing && return (true, r[2], false, nothing, false)
    nothing
end

"Whether every name in `lookup` after a relation is a field, relation or lookup of the related model."
Base.@nospecializeinfer function lookup_path_ok(@nospecialize(T::Type), lookup::AbstractString)
    M = T
    for (i, p) in enumerate(split(lookup, "__"))
        st = lookup_step(M, p)
        st === nothing && return i == 1 || is_lookup_name(p)
        st[1] || return true
        M = st[2]
    end
    true
end

"""
    Admin.lookup_allowed(ma, lookup, value, req) -> Bool

Whether the change list may filter by the query parameter `lookup` (Django's
`ModelAdmin.lookup_allowed`): a lookup on the model's own fields, or through a single relation
to the related object's key (`?author__id__exact=1`, `?author__isnull=True`), always; one that
goes further through relations only when a list filter (or the date hierarchy) names that path,
so `list_filter = ["author__name"]` doesn't open `?author__password__startswith=`. Others are
refused with 400. Override it with `register!(...; lookup_allowed = (lookup, value, req) -> ...)`.
A lookup on one of the `password_fields` is always refused (the user admin's `password`, as Django's
`UserAdmin.lookup_allowed`: `?password__startswith=` would be an oracle for the hashes).
"""
Base.@nospecializeinfer function lookup_allowed(ma::ModelAdmin, lookup::AbstractString, @nospecialize(value), req)
    Symbol(first(split(lookup, "__"))) in ma.password_fields && return false
    h = option(ma, :lookup_allowed)
    h === nothing || return h(lookup, value, req) === true
    M = ma.model
    # a raw id widget's lookup popup filters by its foreign key's limit_choices_to (Django's related_fkey_lookups)
    any(p -> p == (lookup => string(value)), related_fkey_lookups(M)) && return true
    relation_parts = String[]
    prev = nothing
    part = ""
    for p in split(lookup, "__")
        part = String(p)
        st = lookup_step(M, part)
        st === nothing && break                                # a lookup, or a name that isn't a field
        is_rel, next, is_key, _, parent_link = st
        # (as Django's: the first name, then a relation or a field that isn't the related model's key, its to_field or a parent link)
        if prev === nothing || (prev[1] && !parent_link && !(is_key && !is_rel) && Symbol(part) !== prev[4] && (is_rel || !is_key))
            push!(relation_parts, part)
        end
        is_rel || break
        prev = st
        M = next
    end
    length(relation_parts) <= 1 && return true
    valid = Set{String}()
    ma.date_hierarchy === nothing || push!(valid, string(ma.date_hierarchy))
    for item in list_filter(ma, req)
        push!(valid, item isa ListFilter ? item.parameter : item isa Pair ? string(item.first) : string(item))
    end
    !isdisjoint(valid, (join(relation_parts, "__"), join(vcat(relation_parts, part), "__")))
end

"The `limit_choices_to` query parameters of the relations to `T` (Django's Options.related_fkey_lookups)."
Base.@nospecializeinfer function related_fkey_lookups(@nospecialize(T))
    out = Pair{String,String}[]
    for M in Juango.MODEL_LIST, f in vcat(Juango.all_fields(M), Juango.many_to_many(M))
        f.kind in (:fk, :m2m) && related_model(f) === T && (l = limit_choices_of(f)) !== nothing || continue
        append!(out, url_params_from_lookup_dict(l))
    end
    out
end

# Query parameters of the change list itself (Django's IGNORED_PARAMS and the date hierarchy's)
const CHANGELIST_PARAMS = Set(["q", "o", "page", "p", "all", "e", "_facets", "_popup", "_to_field", "_changelist_filters", "action",
                               "_selected_action", "select_across", "index"])

"""
Query parameters no filter used, applied as lookups (Django's ChangeList, which bookmarks
`?name__startswith=A`) when `lookup_allowed` allows them. Others are refused (400, Django's DisallowedModelAdminLookup); a value
that doesn't fit its field is a `BadFilterValue` (the page drops the filters, `?e=1`).
"""
Base.@nospecializeinfer function lookup_params(req::Request, ma::ModelAdmin, @nospecialize(qs), used::Set{String})
    T = ma.model
    dh = ma.date_hierarchy === nothing ? Set{String}() : Set(string(ma.date_hierarchy, "__", x) for x in ("year", "month", "day"))
    dups = false
    for k in collect(keys(req.GET.data))
        (k in used || k in CHANGELIST_PARAMS || k in dh || startswith(k, "_")) && continue
        v = req.GET[k]
        parts = split(k, "__")
        f = findfield(modelmeta(T), Symbol(parts[1]))
        if f === nothing && !(parts[1] in ("id", "pk"))       # not a field nor a relation: a bad lookup (?e=1)
            filter_field(T, String(parts[1])) === nothing && throw(BadFilterValue(k))
        end
        if !lookup_allowed(ma, k, v, req)          # (logged as Django's SuspiciousOperation DisallowedModelAdminLookup)
            Juango.log!("juango.security.DisallowedModelAdminLookup", :error, "Filtering by $k not allowed"; request = req)
            throw(Juango.BadRequest("Filtering by $k not allowed"))
        end
        lookup_path_ok(T, k) || throw(BadFilterValue(k))        # (a name past a relation that isn't a field there: ?e=1)
        # (a value converted for the model's own field; several values of a parameter: any of them, as Django's)
        qs = filter(qs, any_of([lookup_q(T, k, x) for x in Juango.getlist(req.GET, k)]))
        dups |= search_spawns_duplicates(T, k)
    end
    qs, dups
end

# --- date hierarchy ---------------------------------------------------------------------------------

const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

"Filter by the date_hierarchy GET parameters; return (queryset, drill-down context)."
Base.@nospecializeinfer function date_drilldown(req, ma::ModelAdmin, @nospecialize(qs))
    ma.date_hierarchy === nothing && return qs, nothing
    f = ma.date_hierarchy
    p(k) = (v = get(req.GET, "$(f)__$k", nothing); v === nothing ? nothing : tryparse(Int, v))
    y, m, d = p("year"), p("month"), p("day")
    y === nothing || (qs = filter(qs, Q(Symbol(f, "__year") => y)))
    m === nothing || (qs = filter(qs, Q(Symbol(f, "__month") => m)))
    d === nothing || (qs = filter(qs, Q(Symbol(f, "__day") => d)))
    dates = [Date(x isa Juango.TimeZones.ZonedDateTime ? Juango.localtime(x) : x) for x in values_list(qs, f; flat = true) if x !== nothing]
    key(k) = "$(f)__$k"
    # (with nothing chosen, it starts at the months of a single year or the days of a single month, as Django's)
    ly, lm = y, m
    if y === nothing && m === nothing && d === nothing && !isempty(dates)
        lo, hi = extrema(dates)
        if year(lo) == year(hi)
            ly = year(lo)
            month(lo) == month(hi) && (lm = month(lo))
        end
    end
    links, back = Any[], nothing
    if ly === nothing
        links = [Dict("label" => string(v), "url" => date_query(req, key("year") => v)) for v in sort(unique(year.(dates)))]
    elseif lm === nothing
        y === nothing || (back = Dict("label" => "‹ " * gettext("All dates"), "url" => date_query(req, key("year") => nothing)))
        links = [Dict("label" => "$(MONTHS[v]) $ly", "url" => date_query(req, key("year") => ly, key("month") => v))
                 for v in sort(unique(month.(dates)))]
    else
        m === nothing || (back = Dict("label" => "‹ $ly", "url" => date_query(req, key("month") => nothing, key("day") => nothing)))
        d === nothing && (links = [Dict("label" => "$(MONTHS[lm]) $v", "url" => date_query(req, key("year") => ly, key("month") => lm, key("day") => v))
                                   for v in sort(unique(day.(dates)))])
    end
    qs, Dict{String,Any}("links" => links, "back" => back)
end

"A query string for a date hierarchy link: the request's parameters with these changed, sorted (as Django's get_query_string)."
function date_query(req::Request, changes::Pair...)
    q = copy(req.GET)
    delete!(q.data, "page")
    for (k, v) in changes
        v === nothing ? delete!(q.data, string(k)) : (q.data[string(k)] = [string(v)])
    end
    parts = String[]
    for k in sort(collect(keys(q.data))), v in q.data[k]
        push!(parts, Juango.urlquote(k) * "=" * Juango.urlquote(v))
    end
    "?" * join(parts, "&")
end

# --- actions -------------------------------------------------------------------------------------

"Built-in action: delete the selected objects after a confirmation page."
Base.@nospecializeinfer function delete_selected(ma::ModelAdmin, req::Request, @nospecialize(qs))
    meta = modelmeta(ma.model)
    objs = collect(qs)
    if get(req.POST, "post", "") != "yes"
        ctx = base_context(req, gettext("Are you sure?"))
        merge!(ctx, Dict{String,Any}("opts" => opts(ma), "objects" => objs, "action" => "delete_selected",
                                     "ids" => [Juango.pk_string(o) for o in objs], "deleting" => true))
        return render(req, admin_page_template(ma, :delete_selected_confirmation_template, "delete_selected_confirmation.html"), ctx)
    end
    # each object, and what it cascades to, needs the delete permission (the per-object has_delete_permission too), as
    # Django's delete_selected refuses when get_deleted_objects' perms_needed isn't empty
    any(o -> !isempty(get_deleted_objects(req, o).perms_needed), objs) && throw(PermissionDenied())
    try
        Juango.atomic() do
            foreach(o -> log_action!(req.user, o, DELETION), objs)
            dq = option(ma, :delete_queryset)
            if dq === nothing
                foreach(delete!, objs)
            else
                dq(req, filter(objects(ma.model), Q(pk__in = [o.pk for o in objs])))
            end
        end
        n = length(objs)
        message!(req, :success, "Successfully deleted $n $(n == 1 ? meta.verbose_name : meta.verbose_name_plural).")
    catch e
        e isa Union{ProtectedError,RestrictedError} || rethrow()
        message!(req, :error, Juango.protected_message(e))
    end
    nothing
end

# (text that starts like a formula gets a leading ', so spreadsheets don't run it)
csv_cell(v) = v isa Number ? Juango.csv_field(v) :
    Juango.csv_field(replace(v isa SafeString ? v.s : v === nothing ? "" : string(v), r"<[^>]*>" => ""))

"""
    Admin.export_csv

An action that downloads the selected objects as CSV (the `list_display` columns):
`Admin.register!(Post; actions = [Admin.export_csv])`.
"""
const export_csv = action((ma, req, qs) -> begin
        cols = list_display(ma, req)
        lines = [join([csv_cell(header_label(ma, c)) for c in cols], ",")]
        for o in qs
            push!(lines, join([csv_cell(c === :__str__ ? string(o) : raw_cell(ma, o, c)) for c in cols], ","))
        end
        r = HttpResponse(join(lines, "\r\n") * "\r\n"; content_type = "text/csv; charset=utf-8")
        Juango.setheader!(r, "Content-Disposition", "attachment; filename=\"$(ma.slug).csv\"")
        r
    end; name = "export_csv", description = "Export selected as CSV", permissions = [:view])

"The site a ModelAdmin is registered on (the current site for one made otherwise)."
admin_site_of(ma::ModelAdmin) = something(option(ma, :admin_site), Some(current_site()))

"""
The ModelAdmin's actions for a location before the request's permissions are checked (Django's `_get_base_actions`):
the site's actions (unless the model's own have one of the same name; "Delete selected" unless `delete_action = false`),
then the model's own (a site action's name in `actions` brings it back, even when the site disabled it).
"""
function base_actions(ma::ModelAdmin, location::Symbol = ActionLocation.CHANGE_LIST)
    st = admin_site_of(ma)
    own = AdminAction[]
    for x in something(ma.actions, Any[])
        a = x isa AdminAction ? x : x isa AbstractString ? get(st.global_actions, x, nothing) : to_action(x)
        a === nothing || location in a.locations && push!(own, a)
    end
    names = Set(a.name for a in own)
    out = AdminAction[]
    for a in st.actions
        (a.name in names || !(location in a.locations)) && continue
        a.name == "delete_selected" && option(ma, :delete_action, true) === false && continue
        push!(out, a)
    end
    append!(out, own)
end

"""
Whether the user may run an action (Django's `_filter_actions_by_permissions`): it has no `permissions`, or the user
has one of them: `:view`, `:add`, `:change` and `:delete` as the ModelAdmin's permission checks (with no object),
another `p` by the ModelAdmin's `has_<p>_permission = req -> Bool`, else the model permission `<app>.<p>_<model>`.
"""
function action_allowed(ma::ModelAdmin, req, a::AdminAction)
    a.permissions === nothing && return true
    for p in a.permissions
        ok = p === :view ? can_view(req, ma) : p in (:add, :change, :delete) ? can(req, ma, p) :
             (h = option(ma, Symbol(:has_, p, :_permission)); h === nothing ? Juango.has_perm(req.user, Juango.perm_name(ma.model, p)) : Bool(h(req)))
        ok && return true
    end
    false
end

"""
    Admin.get_actions(ma, req; location = Admin.ActionLocation.CHANGE_LIST) -> Vector{AdminAction}

The actions the change list (or the change form, `location = CHANGE_FORM`) offers this request (Django's
`ModelAdmin.get_actions`): none in a popup or with `actions = nothing`; else the site's and the model's, those the
user may run, narrowed by the ModelAdmin's `get_actions = (req, actions, location) -> actions` hook.
"""
function get_actions(ma::ModelAdmin, req; location::Symbol = ActionLocation.CHANGE_LIST)
    (ma.actions === nothing || is_popup(req)) && return AdminAction[]
    acts = filter(a -> action_allowed(ma, req, a), base_actions(ma, location))
    h = option(ma, :get_actions)
    h === nothing && return acts
    r = h(req, acts, location)
    collect(AdminAction, r isa AbstractDict ? values(r) : r)
end

"An action's label where it's offered (Django's `_get_choice_description`): the plural one on the change list."
action_label(ma::ModelAdmin, a::AdminAction, location::Symbol) =
    (m = modelmeta(ma.model); interpolate(location === ActionLocation.CHANGE_LIST ? a.plural_description : a.description,
                                          Dict("verbose_name" => m.verbose_name, "verbose_name_plural" => m.verbose_name_plural)))
"The action bar's choices: `name` and `description`."
action_choices(ma::ModelAdmin, acts, location::Symbol) =
    [Dict{String,Any}("name" => a.name, "description" => action_label(ma, a, location)) for a in acts]

"""
Run the action a POST asks for (Django's `ModelAdmin.response_action`): the `action` of the action bar whose button
was pressed (`index`; the change form's is `CHANGE_FORM-action`), on the `_selected_action` objects of `qs`, or on all
of `qs` when "Select all" set `select_across` (on the change list only). Returns the action's response, a redirect
to the page after an action that returns none, or `nothing` (with a message) when no action or object was chosen.
"""
Base.@nospecializeinfer function response_action(req, ma::ModelAdmin, @nospecialize(qs); location::Symbol = ActionLocation.CHANGE_LIST)
    prefix = location === ActionLocation.CHANGE_LIST ? "" : string(location, "-")
    index = something(tryparse(Int, get(req.POST, "index", "0")), 0)
    names = Juango.getlist(req.POST, prefix * "action")
    name = 0 <= index < length(names) ? names[index+1] : nothing
    acts = get_actions(ma, req; location)
    i = name === nothing ? nothing : findfirst(a -> a.name == name, acts)
    i === nothing && (message!(req, :warning, gettext("No action selected.")); return nothing)
    a = acts[i]
    across = location === ActionLocation.CHANGE_LIST && any(v -> v in ("1", "True", "true", "on"), Juango.getlist(req.POST, prefix * "select_across"))
    selected = Juango.getlist(req.POST, "_selected_action")
    if isempty(selected) && !across
        message!(req, :warning, gettext("Items must be selected in order to perform actions on them. No items have been changed."))
        return nothing
    end
    if !across
        ids = Any[x for x in (Juango.parse_pk(ma.model, s) for s in selected) if x !== nothing]
        qs = filter(qs; pk__in = ids)
    end
    if a.confirm && get(req.POST, "post", "") != "yes"
        ctx = base_context(req, gettext("Are you sure?"))
        objs = collect(qs)
        merge!(ctx, Dict{String,Any}("opts" => opts(ma), "objects" => objs, "action" => a.name, "action_field" => prefix * "action",
                                     "description" => action_label(ma, a, location), "ids" => [Juango.pk_string(o) for o in objs],
                                     "deleting" => false))
        return render(req, admin_template_names(ma, "action_confirmation.html"), ctx)
    end
    r = a.func(ma, req, qs)
    r isa HttpResponse ? r : Juango.HttpResponseRedirect(req.path * (isempty(req.query_string) ? "" : "?" * req.query_string))
end

# --- change list -------------------------------------------------------------------------------------

# --- search (Django's ModelAdmin.get_search_results) ----------------------------------------------

"""
    search_results(T, qs, search_fields, term) -> (queryset, may_have_duplicates)

The admin's search, as Django's: the term is split into words (a quoted phrase is one), and each
word must match at least one of the search fields. A field is searched with `icontains`, or
`"^name"` with `istartswith`, `"=name"` with `iexact`, `"@name"` with `search`, and a field that
ends in a lookup (`"age__exact"`, `"author__name__startswith"`) with that lookup; an exact lookup
on a field that isn't text skips words that aren't a value of it ("abc" for a number). The
second value says whether the search crosses a many-to-many or reverse relation, which can
repeat rows (the caller makes the queryset distinct).
"""
Base.@nospecializeinfer function search_results(@nospecialize(T::Type), @nospecialize(qs), search_fields, term)
    (isempty(search_fields) || isempty(term)) && return qs, false
    lookups = [search_lookup(T, string(f)) for f in search_fields]
    terms = Q[]
    for bit in search_words(term)
        if length(bit) >= 2 && bit[1] in ('"', '\'') && bit[end] == bit[1]
            bit = replace(bit[2:end-1], "\\" * bit[1] => string(bit[1]), "\\\\" => "\\")
        end
        qs_bit = Q[]
        for (lk, vf) in lookups
            v = vf === nothing ? bit : search_value(vf, bit)
            v === nothing && continue                  # (not a value of that field)
            push!(qs_bit, Q(Symbol(lk) => v))
        end
        push!(terms, isempty(qs_bit) ? Q(id__in = Any[]) : reduce(|, qs_bit))
    end
    qs = isempty(terms) ? qs : filter(qs, reduce(&, terms))
    qs, any(((lk, _),) -> search_spawns_duplicates(T, lk), lookups)
end

"A search term's words, as Django's smart_split: a quoted phrase (with \\-escaped quotes) is one word, with what touches it."
const SMART_SPLIT_RE = r"""((?:[^\s'"]*(?:(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')[^\s'"]*)+)|\S+)"""
search_words(term) = String[m.match for m in eachmatch(SMART_SPLIT_RE, term)]

is_lookup_name(s) = Juango.is_lookup_name(s)

"A search field as a lookup, and the field a word must be a value of (exact lookups on non-text fields)."
Base.@nospecializeinfer function search_lookup(@nospecialize(T::Type), f::String)
    startswith(f, "^") && return f[2:end] * "__istartswith", nothing
    startswith(f, "=") && return f[2:end] * "__iexact", nothing
    startswith(f, "@") && return f[2:end] * "__search", nothing
    meta = modelmeta(T)
    prev = nothing
    for part in split(f, "__")
        fld = part in ("pk", "id") ? nothing : findfield(meta, Symbol(part))
        fld === nothing && (fld = findfirst_m2m(meta, Symbol(part)))
        part in ("pk", "id") && (fld = (kind = :auto, null = false, name = :id))     # the automatic key
        if fld === nothing
            if prev !== nothing && is_lookup_name(part)
                part == "exact" && !(prev.kind in Juango.STRING_KINDS || prev.kind === :citext) && return f, prev
                return f, nothing
            end
            break
        end
        prev = fld
        fld.kind in (:fk, :o2o, :m2m) && (meta = modelmeta(related_model(fld)))
    end
    f * "__icontains", nothing
end
findfirst_m2m(meta, name) = (i = findfirst(x -> x.name === name, meta.m2m); i === nothing ? nothing : meta.m2m[i])

"A search word as a value of a field, or nothing when it isn't one (strict booleans, as Django's)."
search_value(f, bit::AbstractString) = f.kind === :datetime ? bit : filter_value(f, bit)

"Whether a lookup path crosses a many-to-many or reverse relation (Django's lookup_spawns_duplicates)."
Base.@nospecializeinfer function search_spawns_duplicates(@nospecialize(T::Type), lookup::AbstractString)
    M = T
    for part in split(lookup, "__")
        part in ("pk", "id") && return false
        f = findfield(modelmeta(M), Symbol(part))
        if f === nothing
            # a many-to-many relation (either side) or a reverse foreign key can repeat rows
            any(r -> string(r[1]) == part || (!r[3] && string(Juango.reverse_query_name(r[2])) == part),
                Juango.m2m_relations(M)) && return true
            rev = Juango.find_reverse(M, part)
            rev === nothing && return false            # a lookup, or a custom filter's parameter
            rev[3].one_to_one || return true
            M = rev[2]
            continue
        end
        f.kind in (:fk, :o2o) || return false
        M = related_model(f)
    end
    false
end

"The change list's URL: the ModelAdmin's own `changelist_view` when it has one, else `changelist_view(req, ma)`."
function changelist(req::Request; app, model)
    ma = get_admin(app, model)
    h = option(ma, :changelist_view)
    h === nothing ? changelist_view(req, ma) : Juango.to_response(h(req, ma))
end

"""
    Admin.changelist_view(req, ma; extra_context = nothing)

A model's change list (Django's `ModelAdmin.changelist_view`); `extra_context` (a Dict) adds to the page's context.
A ModelAdmin's `changelist_view = (req, ma) -> ...` replaces the view, and may call this one:

    Admin.register!(Article; changelist_view = (req, ma) -> Admin.changelist_view(req, ma; extra_context = Dict("extra_var" => "Hello!")))

`add_view(req, ma; form_url, extra_context)`, `change_view(req, ma, object_id; form_url, extra_context)`,
`delete_view(req, ma, object_id; extra_context)` and `history_view(req, ma, object_id; extra_context)` are the
others (`object_id` as in the URL), with the options of the same names. A change form's `extra_context` may hide
its buttons: `"show_save"`, `"show_save_and_continue"`, `"show_save_and_add_another"`, `"show_delete"` => false.
"""
function changelist_view(req::Request, ma::ModelAdmin; extra_context = nothing)
    app, model = ma.app, ma.slug
    T = ma.model
    meta = modelmeta(T)
    require_perm(req, ma, :view, :change)
    popup = is_popup(req)
    to_field = check_to_field(ma, req)
    back = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string)
    qs = admin_queryset(ma, req)
    q = strip(get(req.GET, "q", ""))
    sfields = search_fields(ma, req)
    # (a pluggable search, Django's get_search_results: (req, queryset, term) -> (queryset, may_have_duplicates);
    # Admin.search_results(T, qs, search_fields, term) is the default)
    gsr = option(ma, :get_search_results)
    qs, dups = gsr === nothing ? search_results(T, qs, sfields, q) : gsr(req, qs, q)
    searched = qs
    filters = list_filters(req, ma)
    used = Set{String}()
    try
        for fl in filters
            vals = filter_values(req, fl)
            union!(used, fl.params)                   # (a filter not shown takes its parameters too, but doesn't filter, as Django's)
            (isempty(vals) || !fl.has_output) && continue
            qs = fl.apply(qs, vals)
            any(p -> search_spawns_duplicates(T, p), keys(vals)) && (dups = true)   # (across a many-to-many relation)
        end
        # other parameters are lookups, as Django's: on the model's own fields, or through a relation
        # a list filter names; anything else is refused
        qs, extra_dups = lookup_params(req, ma, qs, used)
        dups |= extra_dups
    catch e
        e isa BadFilterValue || rethrow()
        haskey(req.GET, "e") || return Juango.HttpResponseRedirect(req.path * "?e=1" * (popup ? "&_popup=1" : "") *
                                                                    (to_field === nothing ? "" : "&_to_field=" * Juango.urlquote(to_field)))
        qs = admin_queryset(ma, req)
    end
    haskey(req.GET, "e") && message!(req, :error, gettext("The filters in the address weren't valid, so they were left out."))
    dups && (qs = distinct(qs))
    qs, drill = date_drilldown(req, ma, qs)
    # As Django's ChangeList: the admin's ordering, else the model's Meta.ordering given explicitly (a queryset with
    # an aggregate annotate leaves Meta.ordering out), then the primary key, so pages are in a total order
    cols = list_display(ma, req)
    ords = Any[o for o in ordering(ma, req)]
    isempty(ords) && append!(ords, meta.ordering)
    # (and the admin queryset's own ordering, get_queryset's order_by, after them, as Django's)
    append!(ords, Any[o for o in qs.order if !(o in ords)])
    spec = sort_spec(req, ma, cols)                    # clicked column headers come first
    if !isempty(spec)
        chosen = spec_ordering(ma, cols, spec, req)
        names = [lstrip(c, '-') for c in chosen if c isa AbstractString]
        ords = vcat(Any[chosen...], Any[o for o in ords if !(o isa AbstractString && lstrip(o, '-') in names)])
    end
    if !Juango.is_composite(ma.model) && !any(o -> o isa AbstractString && lstrip(o, '-') in ("id", "pk"), ords)
        push!(ords, "-id")
    end
    qs = order_by(qs, ords...)
    # A POST of the action bar (its button's `index`) or of an action's confirmation page (the objects, no `index`), as
    # Django's changelist_view: the action runs on the chosen objects of this list, or on the whole list ("Select all")
    acts = get_actions(ma, req)
    if !isempty(acts) && req.method == "POST" && !haskey(req.POST, "_save") &&
       (haskey(req.POST, "index") || haskey(req.POST, "_selected_action"))
        if isempty(Juango.getlist(req.POST, "_selected_action"))
            message!(req, :warning, gettext("Items must be selected in order to perform actions on them. No items have been changed."))
        else
            r = response_action(req, ma, qs)
            r === nothing || return r
        end
        return Juango.HttpResponseRedirect(back)          # (so reloading doesn't post again)
    end
    # Load the objects behind foreign-key columns in the same query (no query per row): list_select_related
    sr = (h = option(ma, :get_list_select_related); h === nothing ? ma.list_select_related : h(req))    # (Django's get_list_select_related)
    fks = sr === false ? Symbol[] : sr === true ? Symbol[f.name for f in meta.fields if f.kind === :fk] :
          sr !== nothing ? Symbol.(collect(sr)) :
          Symbol[c for c in cols if c isa Symbol && (f = findfield(meta, c)) !== nothing && f.kind === :fk && f.name === c]
    isempty(fks) || (qs = Juango.select_related(qs, fks...))
    p = admin_paginator(ma, req, qs, ma.list_per_page)
    max_all = option(ma, :list_max_show_all, 200)
    show_all = haskey(req.GET, "all") && p.count <= max_all              # "Show all": one page
    show_all && (p = admin_paginator(ma, req, qs, max(p.count, 1)))
    # preserve_filters: the change page remembers this list's filters, search and sorting
    back_q = option(ma, :preserve_filters, true) && !isempty(req.query_string) ? "?_changelist_filters=" * Juango.urlquote(req.query_string) : ""
    pg = try
        page(p, get(req.GET, "page", "1"))
    catch
        page(p, 1)
    end
    objs = collect(pg)
    editable = !popup && !isempty(ma.list_editable) && can(req, ma, :change)     # (a popup picks a row: no editing, no actions)
    fs = nothing
    if editable
        # (Django's get_changelist_formset(req) -> a form set factory, and get_changelist_form(req) -> each row's form)
        gcfs, gcf = option(ma, :get_changelist_formset), option(ma, :get_changelist_form)
        FS = gcfs !== nothing ? gcfs(req) :
             modelformset_factory(T; fields = ma.list_editable, extra = 0, edit_only = true, form = gcf === nothing ? nothing : gcf(req))
        fs = FS(req.method == "POST" ? req.POST : nothing; queryset = objs)
        if req.method == "POST" && haskey(req.POST, "_save")
            if is_valid(fs)
                sm, sr = option(ma, :save_model), option(ma, :save_related)
                for (i, f) in enumerate(fs.forms)
                    ch = changed_fields(f)
                    isempty(ch) && continue
                    # (a row that isn't one of the listed objects would add one: refused, as Django's)
                    f.instance === nothing && throw(Juango.BadRequest("list_editable does not allow adding."))
                    can(req, ma, :change, f.instance) || continue        # (an object the user may not change, per object)
                    # (the admin's save_model and save_related hooks, as Django's changelist_view)
                    if sm === nothing && sr === nothing
                        save!(f)
                    else
                        o = save!(f; commit = false)
                        sm === nothing ? save!(o) : sm(req, o, f, true)
                        sr === nothing ? Juango.save_m2m!(f) : sr(req, f, Any[], true)
                    end
                    log_action!(req.user, f.instance, CHANGE, construct_change_message(f, (), false))
                end
                n = count(f -> !isempty(changed_fields(f)) && f.instance !== nothing && can(req, ma, :change, f.instance), fs.forms)
                message!(req, :success, "$n $(n == 1 ? meta.verbose_name : meta.verbose_name_plural) $(n == 1 ? "was" : "were") changed successfully.")
                return Juango.HttpResponseRedirect(back)
            end
            message!(req, :error, "Please correct the errors below.")
        end
    end
    forms = fs === nothing ? nothing : Juango.build_forms!(fs)
    links = (h = option(ma, :get_list_display_links); h === nothing ? option(ma, :list_display_links) :
             (l = h(req, cols); l === nothing ? nothing : collect(Any, l)))      # (Django's get_list_display_links(req, list_display))
    linked(i, c) = links === nothing ? i == 1 : any(l -> l == c || (c isa Symbol && string(l) == string(c)), links)
    rows = Any[]
    # (each object's form: by its instance, as a posted form set may have fewer rows than the page)
    form_of(o) = forms === nothing ? nothing :
        (j = findfirst(f -> f.instance !== nothing && Juango.pk_string(f.instance) == Juango.pk_string(o), forms); j === nothing ? nothing : forms[j])
    # each row's change link: reversed once, with each row's key put in its place (as reverse_url quotes it)
    url_head, url_tail = let u = reverse_url("admin:change"; app = ma.app, model = ma.slug, id = "JUANGOROWKEY"), r = findfirst("JUANGOROWKEY", u)
        u[1:prevind(u, first(r))], u[nextind(u, last(r)):end] * back_q
    end
    ncols = length(cols)::Int
    for (k, o) in enumerate(objs)
        cells = Any[]
        fo = form_of(o)
        for i in 1:ncols
            c = cols[i]
            if fo !== nothing && c isa Symbol && c in ma.list_editable && can(req, ma, :change, o)
                bf = fo[c]
                errs = get(fo.errors, c, String[])
                push!(cells, ChangeListCell(SafeString((isempty(errs) ? "" : Juango.errors_html(errs)) * Juango.widget_html(bf)), false))
            else
                push!(cells, ChangeListCell(cell_value(ma, o, c), linked(i, c)))
            end
        end
        hidden = fo === nothing ? "" : hidden_id_html(fo)
        pk = Juango.pk_string(o)
        # a NamedTuple, not a Dict: the template reads row.id, row.cells ..., and this is per row
        # (a row's errors that aren't a field's, unique_together: on a row of their own above it, as Django's)
        nonfield = fo === nothing ? "" : Juango.errors_html(get(fo.errors, :__all__, String[]); class = "nonfield")
        push!(rows, ChangeListRow(pk, cells, isempty(hidden) ? EMPTY_SAFE_BOX[1] : SafeString(hidden),
                                  isempty(nonfield) ? EMPTY_SAFE_BOX[1] : SafeString(nonfield), length(cells) + 1,
                                  string(url_head, Juango.quote_url_path(admin_quote(pk)), url_tail),
                                  popup ? popup_value(o, to_field) : nothing))
    end
    sf = option(ma, :show_facets, :allow)
    facets_on = sf === :always || (sf === :allow && haskey(req.GET, "_facets"))
    ctx = base_context(req, interpolate(can(req, ma, :change) ? gettext("Select %(model)s to change") : gettext("Select %(model)s to view"),
                                        Dict("model" => meta.verbose_name)))
    merge!(ctx, Dict{String,Any}(
        "opts" => opts(ma), "headers" => column_headers(req, ma, cols, spec), "rows" => rows,
        "search_help_text" => option(ma, :search_help_text),
        "page_obj" => pg, "paginator" => p, "q" => q, "has_search" => !isempty(sfields),
        "filters" => filter_specs(req, ma, filters; base = searched, facets = facets_on), "result_count" => p.count,
        "facets_toggle" => option(ma, :show_facets, :allow) === :allow && !isempty(filters) ?
            (facets_on ? (label = gettext("Hide counts"), url = query_with(req, "_facets" => nothing)) :
                         (label = gettext("Show counts"), url = query_with(req, "_facets" => "1"))) : nothing,
        "show_full_count" => ma.show_full_result_count, "total" => ma.show_full_result_count ? count(admin_queryset(ma, req)) : nothing,
        "can_add" => can(req, ma, :add), "can_delete" => can(req, ma, :delete),
        "can_import" => can_import(req, ma),
        "can_export" => can_export(req, ma),
        "actions" => action_choices(ma, acts, ActionLocation.CHANGE_LIST), "action_form" => isempty(acts) ? nothing : true,
        "actions_on_top" => option(ma, :actions_on_top, true) === true, "actions_on_bottom" => option(ma, :actions_on_bottom, false) === true,
        "actions_selection_counter" => option(ma, :actions_selection_counter, true) === true,
        "selection_note" => interpolate(gettext("0 of %(cnt)s selected"), Dict("cnt" => length(rows))),
        "selection_note_all" => interpolate(p.count == 1 ? gettext("%(total_count)s selected") : gettext("All %(total_count)s selected"),
                                            Dict("total_count" => p.count)),
        "select_all_label" => interpolate(gettext("Select all %(total_count)s %(module_name)s"),
                                          Dict("total_count" => p.count, "module_name" => p.count == 1 ? meta.verbose_name : meta.verbose_name_plural)),
        "actions_template" => admin_template_names(ma, "actions.html"),
        "to_field" => to_field, "add_query" => popup ? "?" * encode_params(vcat(["_popup" => "1"], to_field === nothing ? Pair{String,String}[] : ["_to_field" => to_field])) : "",
        "list_editable" => fs !== nothing, "management_form" => fs === nothing ? "" : management_form(fs),
        "date_hierarchy" => drill,
        "prev_url" => pg.has_previous ? query_with(req, "page" => pg.previous_page_number) : nothing,
        "next_url" => pg.has_next ? query_with(req, "page" => pg.next_page_number) : nothing,
        "show_all_url" => !show_all && p.num_pages > 1 && p.count <= max_all ? query_with(req, "all" => "") : nothing))
    ctx["change_list_object_tools_template"] = admin_template_names(ma, "change_list_object_tools.html")
    # (the admin's Media, and the list_editable forms' widgets', as Django's changelist_view)
    ctx["media"] = fs === nothing ? admin_media(ma) : admin_media(ma) + form_media_of(Juango.empty_form(fs))
    merge_extra!(ctx, extra_context)
    render(req, admin_page_template(ma, :change_list_template, "change_list.html"), ctx)
end

# --- change form ---------------------------------------------------------------------------------------

"The change form's fieldsets (Django's `get_fieldsets`): the `get_fieldsets` hook's, else `fieldsets` (empty: none declared)."
Base.@nospecializeinfer admin_fieldsets(ma::ModelAdmin, req = nothing, @nospecialize(obj = nothing)) =
    (h = option(ma, :get_fieldsets); h === nothing ? ma.fieldsets : fieldset_pairs(h(req, obj)))

"""
The change form's editable fields, as Django's `get_form`: the fieldsets' fields when there are
fieldsets (so a field they leave out isn't a hidden required one), else `get_fields`, `fields`
or the model's editable fields; without the excluded, read-only and password ones.
"""
Base.@nospecializeinfer function admin_fields(ma::ModelAdmin, req = nothing, @nospecialize(obj = nothing))
    fsets = admin_fieldsets(ma, req, obj)
    fs = !isempty(fsets) ? flatten_fieldsets(fsets) :
         ma.get_fields !== nothing ? reduce(vcat, field_lines(ma.get_fields(req, obj)); init = Symbol[]) : ma.fields !== nothing ? ma.fields :
         [f.name for f in vcat(Juango.all_fields(ma.model), modelmeta(ma.model).m2m) if f.editable]
    ro = req === nothing ? ma.readonly_fields : readonly_fields(ma, req, obj)
    ex = admin_exclude(ma, req, obj)
    [f for f in fs if !(f in ro) && !(f in ex) && !(f in ma.password_fields)]
end

"The lines of `fields` (or of the `get_fields` hook's names) when one has several fields (`[(:a, :b), :c]`), else `nothing`."
Base.@nospecializeinfer function admin_field_lines(ma::ModelAdmin, req = nothing, @nospecialize(obj = nothing))
    ma.get_fields === nothing && return option(ma, :field_lines)
    xs = collect(ma.get_fields(req, obj))
    all(x -> x isa Union{Symbol,AbstractString}, xs) ? nothing : field_lines(xs)
end

Base.@nospecializeinfer admin_exclude(ma::ModelAdmin, req, @nospecialize(obj)) =
    (h = option(ma, :get_exclude); h === nothing || req === nothing ? ma.exclude : Symbol.(collect(h(req, obj))))

"""
A read-only value as Django's AdminReadonlyField.contents: a related object linked to its change page when its model
is in the admin (a foreign key, a reverse one-to-one), many-to-many objects listed, a choice's label (a choice of
nothing too), else the value escaped with its line breaks as <br>.
"""
Base.@nospecializeinfer function readonly_value(@nospecialize(obj), f::Field)
    obj === nothing && return "-"
    v = getproperty(obj, f.name)
    f.kind === :m2m && return join(string.(collect(v)), ", ")
    if f.choices !== nothing
        ch = Juango.field_choices(f)
        i = findfirst(c -> isequal(c.first, v), ch)
        i === nothing || return string(ch[i].second)          # (a choice of nothing too: "No opinion")
        return v === nothing ? "-" : string(Juango.choice_label(ch, v))
    end
    readonly_display(v)
end
"A value read-only: a model object linked (if its model is in the admin), else escaped with <br> for line breaks."
function readonly_display(@nospecialize(v))
    v isa Model && return admin_link(v)
    s = format_value(v)
    s isa SafeString && return s
    SafeString(replace(escape_html(string(s)), r"\r\n|\r|\n" => "<br>"))
end
"An object linked to its change page when its model is registered here (Django's get_admin_url), else its name."
Base.@nospecializeinfer function admin_link(@nospecialize(o))
    ra = get(current_site().registry, admin_key(typeof(o)), nothing)
    ra === nothing && return escape_html(string(o))
    SafeString("<a href=\"" * escape_html(reverse_url("admin:change"; app = ra.app, model = ra.slug, id = admin_pk(o))) * "\">" *
               escape_html(string(o)) * "</a>")
end
Base.@nospecializeinfer readonly_row(ma, @nospecialize(obj), name) = (f = findfield(modelmeta(ma.model), name);
    f === nothing && (f = findfirst(x -> x.name === name, modelmeta(ma.model).m2m) |> i -> i === nothing ? nothing : modelmeta(ma.model).m2m[i]);
    Dict{String,Any}("readonly" => true, "label" => f === nothing ? uppercasefirst(replace(string(name), '_' => ' ')) : label(f),
                     "value" => f === nothing ? readonly_display(obj === nothing ? nothing : readonly_attr(obj, name)) : readonly_value(obj, f)))
"An attribute shown read-only: a reverse one-to-one with no object is nothing, not an error."
readonly_attr(@nospecialize(obj), name) = try getproperty(obj, name) catch e; e isa Juango.DoesNotExist ? nothing : rethrow() end

"""
The change form as groups (fieldsets, Django's helpers.Fieldset), each of lines (Fieldline) of rows, a row a bound field or
a read-only value: `name`, `classes`, `description`, `collapsible` (a "collapse" fieldset without errors, as Django's
is_collapsible), `lines` (each with its `rows`, and `multi` when it has several) and `rows` (all of them).
Without fieldsets, one group: `lines` (`fields = [(:a, :b), :c]`'s) for the form's fields, else one line each.
"""
Base.@nospecializeinfer function form_groups(ma::ModelAdmin, form, @nospecialize(obj), editable; locked = Symbol[], readonly = ma.readonly_fields,
                                             fieldsets = ma.fieldsets, lines = nothing)
    function row(name)
        r = if editable && any(f -> f.name === name, form.fields)
            Dict{String,Any}("readonly" => false, "field" => form[name], "hidden" => Juango.is_hidden_field(form[name].field))
        else
            readonly_row(ma, obj, name)
        end
        r["name"] = string(name)
        r
    end
    layout = if !isempty(fieldsets)
        fieldsets
    else
        flat = vcat(locked, [f.name for f in form.fields], readonly)
        ls = lines === nothing ? Vector{Symbol}[] : filter!(!isempty, [filter(in(flat), l) for l in lines])
        seen = reduce(vcat, ls; init = Symbol[])
        # (the declared lines; a field they don't name, a locked or read-only one, on a line of its own)
        [AdminFieldset("", vcat([[n] for n in locked if !(n in seen)], ls, [[n] for n in flat if !(n in seen) && !(n in locked)]),
                       String[], nothing)]
    end
    errs = form isa Juango.Form ? form.errors : Dict{Symbol,Any}()
    map(layout) do fs
        rls = [[row(n) for n in l] for l in fs.lines]
        Dict{String,Any}("name" => fs.name, "classes" => join(fs.classes, " "), "description" => fs.description,
                         "collapsible" => "collapse" in fs.classes && !any(n -> !isempty(get(errs, n, ())), fieldset_fields(fs)),
                         "lines" => [Dict{String,Any}("rows" => r, "multi" => length(r) > 1,
                                                      "names" => join(("field-" * x["name"] for x in r), " "),
                                                      "hidden" => all(x -> get(x, "hidden", false) === true, r)) for r in rls],
                         "rows" => reduce(vcat, rls; init = Any[]))
    end
end

Base.@nospecializeinfer function inline_formsets(ma::ModelAdmin, req, @nospecialize(obj), data; parent_editable::Bool = true,
                                                 save_as_new::Bool = false)
    out = Any[]
    prefixes = Dict{String,Int}()
    kwh = option(ma, :get_formset_kwargs)
    gfi = option(ma, :get_formsets_with_inlines)
    if gfi !== nothing          # (Django's get_formsets_with_inlines: the formset classes and their inlines, a project's own)
        for (FS, ia) in gfi(req, obj)
            e = build_inline(ma.model, ia, req, obj, data, prefixes; parent_editable, save_as_new, FS = FS, formset_kwargs = kwh)
            e === nothing || push!(out, e)
        end
        return out
    end
    for ia in admin_inline_instances(ma, req, obj)
        e = build_inline(ma.model, ia, req, obj, data, prefixes; parent_editable, save_as_new, formset_kwargs = kwh)
        e === nothing || push!(out, e)
    end
    out
end
"A ModelAdmin's inlines for a request and object: its `get_inline_instances`, else its `get_inlines`, else its `inlines`."
Base.@nospecializeinfer function admin_inline_instances(ma::ModelAdmin, req, @nospecialize(obj))
    h, hi = option(ma, :get_inlines), option(ma, :get_inline_instances)
    hi !== nothing ? collect(InlineAdmin, hi(req, obj)) : h === nothing ? ma.inlines : collect(InlineAdmin, h(req, obj))
end

"""
    Admin.get_formsets_with_inlines(ma, req, obj = nothing) -> [(formset_class, inline), ...]

Each inline the user may see on the object's page (`nothing` when adding) with its formset class, as Django's
`ModelAdmin.get_formsets_with_inlines`: the class is called as `FS(data; instance, prefix, queryset, form_kwargs)`.
A ModelAdmin's `get_formsets_with_inlines = (req, obj) -> pairs` option replaces it for the change form (to leave an
inline off the add page, say); it may call this one.
"""
Base.@nospecializeinfer function get_formsets_with_inlines(ma::ModelAdmin, req, @nospecialize(obj) = nothing)
    out = Tuple{Any,InlineAdmin}[]
    for ia in admin_inline_instances(ma, req, obj)
        FS = inline_formset_class(ma.model, ia, req, obj)
        FS === nothing || push!(out, (FS, ia))
    end
    out
end

"""
    Admin.get_formset_kwargs(req, obj, inline, prefix) -> Dict{Symbol,Any}

The keyword arguments an inline's formset is made with (Django's `ModelAdmin.get_formset_kwargs`): `instance`,
`prefix` and, for an inline with an `ordering`, `queryset`. A ModelAdmin's `get_formset_kwargs = (req, obj, inline,
prefix) -> Dict` option replaces it, e.g. to give the forms initial values:

    get_formset_kwargs = (req, obj, ia, prefix) ->
        merge(Admin.get_formset_kwargs(req, obj, ia, prefix), Dict(:form_kwargs => Dict(:initial => Dict(:name => "x"))))
"""
Base.@nospecializeinfer function get_formset_kwargs(req, @nospecialize(obj), ia::InlineAdmin, prefix)
    kw = Dict{Symbol,Any}(:instance => obj, :prefix => prefix)
    isempty(ia.ordering) || (kw[:queryset] = inline_queryset(ia, req))
    kw
end

"""
An inline's formset class for a parent object (`obj` of model `P`, `nothing` when adding), or `nothing` when the user
may neither view nor add its objects: its fields, form, extra, min/max_num and can_delete from the inline's options and
the user's permissions.
"""
Base.@nospecializeinfer function inline_formset_class(@nospecialize(P), ia::InlineAdmin, req, @nospecialize(obj); parent_editable::Bool = true)
    M = ia.model
    (inline_can(req, ia, :view, obj; parent = P) || inline_can(req, ia, :add, obj; parent = P)) || return nothing
    can_change = parent_editable && inline_can(req, ia, :change, obj; parent = P)
    can_add = parent_editable && inline_can(req, ia, :add, obj; parent = P)
    ro = inline_readonly(ia, req, obj)
    ex = inline_exclude(ia, req, obj)
    editable(f) = !(f in ro) && !(f in ex)
    base = inline_base_fields(ia, inline_fieldsets(ia, req, obj))
    fields = base === nothing ? nothing : filter(editable, base)
    gen = inline_option(ia, :generic)
    # (the inline's form, raw_id_fields and autocomplete_fields; get_formset = (req, obj; options...) -> formset, as Django's)
    callback = inline_formfield_callback(ia, req)
    factory(; kw...) = (h = inline_option(ia, :get_formset); h !== nothing ? h(req, obj; kw...) :
                        gen === nothing ? inlineformset_factory(P, M; fk = ia.fk, kw...) :
                        Juango.generic_inlineformset_factory(M; ct_field = gen[1], fk_field = gen[2], kw...))
    factory(; fields = fields, exclude = fields === nothing ? vcat(ex, ro) : Symbol[], form = inline_option(ia, :form),
              formfield_callback = callback,
              extra = can_add ? inline_num(ia, :extra, ia.extra, req, obj) : 0,
              min_num = can_add ? inline_num(ia, :min_num, inline_option(ia, :min_num, 0), req, obj) : 0,
              can_delete = can_change && ia.can_delete && inline_can(req, ia, :delete, obj; parent = P),
              # (without add permission no new objects, as Django's: max_num 0, and posted ones ignored)
              max_num = can_add ? inline_num(ia, :max_num, ia.max_num, req, obj) : 0, edit_only = !can_add)
end

"""
One inline of a parent object (`obj` of model `P`, `nothing` when adding): `(ia, formset, info)`, or `nothing` when
the user may neither view nor add its objects. `outer` is the row's prefix of a nested inline. `FS` is its formset
class when given (`get_formsets_with_inlines`), `formset_kwargs` the ModelAdmin's `get_formset_kwargs` hook.
"""
Base.@nospecializeinfer function build_inline(@nospecialize(P), ia::InlineAdmin, req, @nospecialize(obj), data, prefixes::Dict{String,Int};
                                              parent_editable::Bool = true, save_as_new::Bool = false, outer::AbstractString = "",
                                              @nospecialize(FS = nothing), @nospecialize(formset_kwargs = nothing))
    (inline_can(req, ia, :view, obj; parent = P) || inline_can(req, ia, :add, obj; parent = P)) || return nothing
    # (a parent the user may only view shows its inlines read-only too)
    can_change = parent_editable && inline_can(req, ia, :change, obj; parent = P)
    can_add = parent_editable && inline_can(req, ia, :add, obj; parent = P)
    ro = inline_readonly(ia, req, obj)
    ex = inline_exclude(ia, req, obj)
    fsets = inline_fieldsets(ia, req, obj)
    base = inline_base_fields(ia, fsets)
    gen = inline_option(ia, :generic)
    FS === nothing && (FS = inline_formset_class(P, ia, req, obj; parent_editable))
    FS === nothing && return nothing
    qs = inline_queryset(ia, req)
    # (two inlines with the same prefix, the same relation: the second is prefix-2, as Django's _create_formsets)
    p0 = FS(nothing; instance = nothing).prefix
    prefixes[p0] = get(prefixes, p0, 0) + 1
    pfx = prefixes[p0] == 1 ? p0 : "$p0-$(prefixes[p0])"
    isempty(outer) || (pfx = outer * "-" * pfx)                     # (a nested inline: under its row's prefix)
    if can_change
        kw = formset_kwargs === nothing ? get_formset_kwargs(req, obj, ia, pfx) : formset_kwargs(req, obj, ia, pfx)
        kw = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(kw))
        haskey(kw, :save_as_new) || (kw[:save_as_new] = save_as_new)
        fs = FS(data; kw...)
        return (ia, fs, (readonly = ro, existing = Any[], shown = Symbol[], can_change = true, can_add = can_add, fieldsets = fsets,
                         nested = nested_inlines(ia, req, fs, data; can_change, can_add, save_as_new)))
    else
        # (no change permission: the objects are shown as values, outside the formset, so a POST can't change
        # them; the formset has just the new ones the user may add, as Django's)
        fs = FS(data; instance = obj, queryset = Juango.none(qs), prefix = pfx)
        existing = obj === nothing ? Any[] : gen !== nothing ? collect(filter(qs, Q(gen[1] => Juango.get_for_model(typeof(obj))), Q(gen[2] => obj.pk))) :
                   collect(filter(qs, Q(attname(fs.fk) => Juango.target_value(fs.fk, obj))))
        return (ia, fs, (readonly = ro, existing = existing, shown = inline_shown_fields(ia, fs, ex; fields = base), can_change = false,
                         can_add = can_add, fieldsets = fsets, nested = nested_inlines(ia, req, fs, data; can_change, can_add, save_as_new)))
    end
end

"A nested inline's entries per row of the formset (its `inlines` option): each row's children, under the row's prefix."
function nested_inlines(ia::InlineAdmin, req, fs, data; can_change::Bool, can_add::Bool, save_as_new::Bool)
    subs = inline_option(ia, :inlines, InlineAdmin[])
    isempty(subs) && return nothing
    map(Juango.build_forms!(fs)) do f
        prefixes = Dict{String,Int}()
        # (a row the user may edit: a saved one with change permission, a new one with add permission)
        editable = f.instance === nothing || f.instance.pk === nothing ? can_add : can_change
        Any[e for e in (build_inline(ia.model, sub, req, f.instance, data, prefixes; parent_editable = editable, save_as_new, outer = f.prefix)
                        for sub in subs) if e !== nothing]
    end
end
nested_entries(info) = (n = get(info, :nested, nothing); n === nothing ? Vector{Any}[] : n)

"""
Validate an inline and its nested inlines (every error found). An extra row left blank but with something filled in
below it counts, so its own fields are checked.
"""
function inline_valid(entry)
    ia, fs, info = entry
    ok = is_valid(fs)
    nested = get(info, :nested, nothing)
    nested === nothing && return ok
    for (i, f) in enumerate(Juango.build_forms!(fs))
        kids = nested[i]
        (isempty(kids) || Juango.marked_delete(fs, f)) && continue
        if Juango.blank_extra(fs, f, i - 1)
            any(k -> Juango.has_changed(k[2]), kids) || continue
            f.validated = false
            f.empty_permitted = false
            ok = is_valid(f) & ok
        end
        for k in kids
            ok = inline_valid(k) & ok
        end
    end
    ok
end

"Save an inline's nested inlines, once its own rows are saved: each with its row as the parent."
function save_nested_inlines!(entry)
    ia, fs, info = entry
    nested = get(info, :nested, nothing)
    nested === nothing && return
    for (i, f) in enumerate(Juango.build_forms!(fs))
        kids = nested[i]
        (isempty(kids) || Juango.marked_delete(fs, f)) && continue        # (a deleted row's children go with it, by on_delete)
        o = f.instance
        if o === nothing || o.pk === nothing                              # a blank extra row with children filled in
            any(k -> Juango.has_changed(k[2]), kids) || continue
            o = save!(f; commit = false)
            fs.fk === nothing || setproperty!(o, fs.fk.name, fs.parent)
            fs.set_parent === nothing || fs.set_parent(o, fs.parent)
            save!(o)
            push!(fs.new_objects, o)
        end
        for k in kids
            k[2].parent = o
            save!(k[2])
            save_nested_inlines!(k)
        end
    end
end
"Every inline entry, nested ones included (for change messages and multipart forms)."
function all_inline_entries(inlines)
    out = Any[]
    for e in inlines
        push!(out, e)
        for kids in nested_entries(e[3])
            append!(out, all_inline_entries(kids))
        end
    end
    out
end

"The fields a view-only inline shows: its fieldsets' or `fields`, else the model's editable ones but the key to the parent."
Base.@nospecializeinfer function inline_shown_fields(ia::InlineAdmin, fs, ex; fields = ia.fields)
    fields !== nothing && return filter(!in(ex), fields)
    skip = fs.fk !== nothing ? (fs.fk.name,) : something(inline_option(ia, :generic), ())
    [f.name for f in Juango.all_fields(ia.model) if f.editable && !(f.name in skip) && !(f.name in ex)]
end

"""
The inline's form fields as a ModelForm's `formfield_callback`: `raw_id_fields` as an id box with its lookup link,
`autocomplete_fields` as a search box (as the change form's, Django's InlineModelAdmin.formfield_for_dbfield). `nothing`
when the inline has neither.
"""
function inline_formfield_callback(ia::InlineAdmin, req)
    raw = inline_option(ia, :raw_id_fields, Symbol[])
    auto = inline_option(ia, :autocomplete_fields, Symbol[])
    isempty(raw) && isempty(auto) && return nothing
    function (f)
        if f.kind in (:fk, :o2o, :m2m)
            if f.name in raw
                f.widget = :raw_id
                wrap_widget!(f, raw_id_links(req, f))
            elseif f.name in auto
                f.widget = :autocomplete
            end
        end
        f
    end
end

function inline_context(req, ia::InlineAdmin, fs, info = (readonly = Symbol[], existing = Any[], shown = Symbol[], can_change = true, can_add = true,
                                                          fieldsets = AdminFieldset[]))
    forms = Juango.build_forms!(fs)
    ef = Juango.empty_form(fs)
    names = [f.name for f in ef.fields if f.name !== :id]
    ro = info.readonly
    rofield(n) = (fld = findfield(modelmeta(ia.model), n); fld === nothing ? uppercasefirst(replace(string(n), '_' => ' ')) : label(fld))
    rovalue(o, n) = (fld = findfield(modelmeta(ia.model), n); fld === nothing ? readonly_display(o === nothing ? nothing : readonly_attr(o, n)) : readonly_value(o, fld))
    vn, vnp = inline_verbose_names(ia)
    sub = get(current_site().registry, admin_key(ia.model), nothing)
    link(o) = (inline_option(ia, :show_change_link, false) === true && sub !== nothing && o !== nothing && can_view(req, sub, o)) ?
              (try reverse_url("admin:change"; app = sub.app, model = sub.slug, id = admin_pk(o)) catch; nothing end) : nothing
    headers = Any[n === :DELETE ? "Delete?" : label(only(filter(f -> f.name === n, ef.fields))) for n in names if n !== :DELETE]
    append!(headers, [rofield(n) for n in ro])
    :DELETE in names && push!(headers, "Delete?")
    # (a stacked inline's fieldsets: each form's rows grouped under the fieldsets' names, read-only fields among them)
    # (`fields = [(:a, :b), :c]`: one fieldset of those lines)
    fsets = get(info, :fieldsets, AdminFieldset[])
    isempty(fsets) && (fl = inline_option(ia, :field_lines)) !== nothing && (fsets = [AdminFieldset("", fl, String[], nothing)])
    nested = nested_entries(info)
    irow(f, n) = n in ro ? Dict{String,Any}("name" => string(n), "readonly" => Dict("label" => rofield(n), "value" => rovalue(f.instance, n))) :
                           Dict{String,Any}("name" => string(n), "field" => f[n], "hidden" => Juango.is_hidden_field(f[n].field))
    function groups(f)
        isempty(fsets) && return nothing
        map(fsets) do g
            rls = filter!(!isempty, [[irow(f, n) for n in l if n in ro || n in names] for l in g.lines])
            Dict{String,Any}("name" => g.name, "classes" => join(g.classes, " "), "description" => g.description,
                             "collapsible" => "collapse" in g.classes && !any(n -> !isempty(get(f.errors, n, ())), fieldset_fields(g)),
                             "lines" => [Dict{String,Any}("rows" => r, "multi" => length(r) > 1,
                                                          "names" => join(("field-" * x["name"] for x in r), " "),
                                                      "hidden" => all(x -> get(x, "hidden", false) === true, r)) for r in rls],
                             "rows" => reduce(vcat, rls; init = Any[]))
        end
    end
    function row(f, i; empty::Bool = false)
        saved = f.instance !== nothing && f.instance.pk !== nothing
        Dict{String,Any}("form" => f, "hidden" => SafeString(hidden_id_html(f)), "empty" => empty, "has_original" => saved,
                         # (a nested inline's groups inside the row)
                         "inlines" => empty || i > length(nested) ? Any[] : [inline_context(req, k...) for k in nested[i]],
                         "title" => f.instance === nothing ? "" : string(f.instance),
                         "change_link" => empty ? nothing : link(f.instance),
                         # (a saved row's "View on site", the inline's view_on_site, as Django's)
                         "view_on_site" => !saved ? nothing : view_on_site_link(inline_option(ia, :view_on_site, true), f.instance),
                         "fields" => [f[n] for n in names if n !== :DELETE],
                         "fieldsets" => groups(f),
                         "readonly" => [Dict("label" => rofield(n), "value" => rovalue(f.instance, n)) for n in ro],
                         # (the empty form's row has no Delete box: the script gives an added row a "Remove" link there)
                         "has_delete" => :DELETE in names,
                         "delete" => :DELETE in names && !empty ? f[:DELETE] : nothing)
    end
    # (the inline's own template, Django's InlineModelAdmin.template; else the admin's)
    Dict{String,Any}("style" => string(ia.style), "verbose_name_plural" => vnp, "verbose_name" => vn,
                     "template" => something(inline_option(ia, :template), "admin/inline_group.html"),
                     "classes" => join(string.(inline_option(ia, :classes, String[])), " "),
                     # (a "collapse" inline folds away, unless it has errors: Django's InlineAdminFormSet.is_collapsible)
                     "collapsible" => "collapse" in string.(inline_option(ia, :classes, String[])) && isempty(fs.non_form_errors) &&
                                      all(f -> isempty(f.errors), forms),
                     "management_form" => management_form(fs), "non_form_errors" => fs.non_form_errors,
                     "headers" => headers,
                     "forms" => Any[row(f, i) for (i, f) in enumerate(forms)],
                     # (the row "Add another" copies, Django's empty form: none for an inline with nested inlines)
                     "empty" => (emp = info.can_add && isempty(inline_option(ia, :inlines, InlineAdmin[])) ? row(ef, 0; empty = true) : nothing),
                     "all_forms" => vcat(Any[row(f, i) for (i, f) in enumerate(forms)], emp === nothing ? Any[] : Any[emp]),
                     "prefix" => fs.prefix,
                     # (Django's inline_formset_data, for the inlines script)
                     "formset_data" => Juango.JSON.json(Dict("name" => "#" * fs.prefix,
                                                             "options" => Dict("prefix" => fs.prefix,
                                                                               "addText" => interpolate(gettext("Add another %(verbose_name)s"),
                                                                                                        Dict("verbose_name" => uppercasefirst(string(vn)))),
                                                                               "deleteText" => gettext("Remove")))),
                     "media" => form_media_of(ef) + inline_option(ia, :media, Juango.Media()),
                     "can_add" => info.can_add,
                     "existing_headers" => [rofield(n) for n in info.shown],
                     "existing" => [Dict{String,Any}("title" => string(o), "change_link" => link(o),
                                                     "readonly" => [Dict("label" => rofield(n), "value" => rovalue(o, n)) for n in info.shown])
                                    for o in info.existing])
end

"The ModelAdmin's own CSS and JavaScript (its `media = Media(...)`, Django's ModelAdmin.Media)."
admin_media(ma::ModelAdmin) = something(option(ma, :media), Juango.Media())
"A form's media with its widgets' (Django's `form.media`); a form of another kind has none."
form_media_of(f) = f isa Juango.Form ? Juango.form_media(f) : Juango.Media()
"A form set row's hidden id input (none for a model whose own primary key field is on the form: code, index)."
hidden_id_html(f) = any(x -> x.name === :id, f.fields) ? Juango.widget_html(f[:id]) : ""
"The labels of a form's fields `names` (a name not on the form as it is), as Django's _get_changed_field_labels_from_form."
changed_field_labels(form, names) = String[(i = findfirst(f -> f.name === n, form.fields); i === nothing ? string(n) : string(label(form.fields[i])))
                                           for n in names]
"Each saved inline row's changed fields' labels, by its formset and primary key (taken before the rows are saved)."
function inline_row_changes(inlines)
    out = Dict{Tuple{UInt,Any},Vector{String}}()
    for e in inlines, f in Juango.build_forms!(e[2])
        (f isa Juango.Form && f.instance !== nothing && f.instance.pk !== nothing) || continue
        out[(objectid(e[2]), f.instance.pk)] = changed_field_labels(f, changed_fields(f))
    end
    out
end
"""
    construct_change_message(form, inlines, add::Bool) -> Vector{Dict}

The change message of an admin save, as Django's (stored as JSON in the LogEntry, translated by `get_change_message`):
`{"added": {}}` when adding, else `{"changed": {"fields": [labels]}}` when fields changed; then each inline's added,
changed (with its fields) and deleted objects, by their model's verbose name. `inlines` are `(inline, formset)` pairs
(or entries that start with them); `row_changes` the rows' changed fields taken before saving (`inline_row_changes`).
"""
function construct_change_message(form, inlines, add::Bool; row_changes = nothing)
    msg = Dict{String,Any}[]
    ch = changed_fields(form)
    if add
        push!(msg, Dict{String,Any}("added" => Dict{String,Any}()))
    elseif !isempty(ch)
        push!(msg, Dict{String,Any}("changed" => Dict{String,Any}("fields" => changed_field_labels(form, ch))))
    end
    for e in inlines
        fs = e[2]
        rowforms = Juango.build_forms!(fs)
        vn(o) = string(modelmeta(typeof(o)).verbose_name)
        for o in fs.new_objects
            push!(msg, Dict{String,Any}("added" => Dict{String,Any}("name" => vn(o), "object" => string(o))))
        end
        for o in fs.changed_objects
            fields = row_changes === nothing ? nothing : get(row_changes, (objectid(fs), o.pk), nothing)
            if fields === nothing
                i = findfirst(f -> f.instance === o, rowforms)
                i === nothing && (i = findfirst(f -> f.instance !== nothing && isequal(f.instance.pk, o.pk), rowforms))
                fields = i === nothing ? String[] : changed_field_labels(rowforms[i], changed_fields(rowforms[i]))
            end
            push!(msg, Dict{String,Any}("changed" => Dict{String,Any}("name" => vn(o), "object" => string(o), "fields" => fields)))
        end
        for o in fs.deleted_objects
            push!(msg, Dict{String,Any}("deleted" => Dict{String,Any}("name" => vn(o), "object" => string(o))))
        end
    end
    msg
end

function configure_widgets!(ma::ModelAdmin, form, req = nothing)
    overrides = option(ma, :formfield_overrides, Dict{Symbol,Any}())
    radios = option(ma, :radio_fields, Symbol[])
    rdirs = option(ma, :radio_fields_layout, Dict{Symbol,Int}())
    # (Django's get_autocomplete_fields(req))
    auto = (h = option(ma, :get_autocomplete_fields); h === nothing || req === nothing ? ma.autocomplete_fields : Symbol.(collect(h(req))))
    dbhook = option(ma, :formfield_for_dbfield)
    for (i, f) in enumerate(form.fields)
        # formfield_for_dbfield = (req, field) -> field: every field of the form first (Django's; JuangoGIS's GISModelAdmin
        # gives geometry fields its map widget); a field it gives is a copy, keeping its name
        if dbhook !== nothing
            g = dbhook(req, f)
            if g !== nothing && g !== f
                g = deepcopy(g)
                g.name = f.name
                form.fields[i] = f = g
            end
        end
        # formfield_for_*: the admin's hook may replace the field (keeping its name)
        hook = f.kind === :fk ? option(ma, :formfield_for_foreignkey) : f.kind === :m2m ? option(ma, :formfield_for_manytomany) :
               f.choices !== nothing ? option(ma, :formfield_for_choice_field) : nothing
        replaced = false
        if hook !== nothing && req !== nothing
            g = hook(req, f)
            if g !== nothing && g !== f
                g = deepcopy(g)
                g.name = f.name
                form.fields[i] = f = g
                replaced = true
            end
        end
        # a related model's choices in its own admin's ordering, when it has one (Django's get_field_queryset);
        # a field the hook gave keeps its queryset
        if !replaced && f.kind in (:fk, :m2m) && (relma = get(current_site().registry, admin_key(Juango.related_model(f)), nothing)) !== nothing
            ords = ordering(relma, req)
            isempty(ords) || (form.fields[i] = f = (g = deepcopy(f); g.form = merge(something(g.form, Dict{Symbol,Any}()), Dict{Symbol,Any}(:choices_ordering => ords)); g))
        end
        ov = get(overrides, f.kind, Dict{Symbol,Any}())
        for (k, v) in ov
            setproperty!(f, Symbol(k), v)
        end
        # (a widget formfield_overrides gives wins over radio_fields, filter_*, raw_id_fields and autocomplete_fields, as Django's)
        if !any(k -> Symbol(k) === :widget, keys(ov))
            if f.name in radios
                # (radio_fields = Dict(:status => Admin.HORIZONTAL): the choices in a row, Django's "radiolist inline")
                f.widget = Juango.Widget(:radio; attrs = Dict("class" => get(rdirs, f.name, VERTICAL) == HORIZONTAL ? "radiolist inline" : "radiolist"))
                # (an empty choice "None" only when the field may be blank, as Django's formfield_for_choice_field; #436)
                if f.choices !== nothing
                    f.form = something(f.form, Dict{Symbol,Any}())
                    f.form[:include_blank] = f.blank
                    f.form[:blank_choice_label] = Juango.gettext("None")
                end
            end
            for (opt, dir) in ((:filter_horizontal, "horizontal"), (:filter_vertical, "vertical"))
                f.kind === :m2m && f.name in option(ma, opt, Symbol[]) &&
                    (f.widget = Juango.Widget(; attrs = Dict("data-filter-box" => dir, "data-filter-label" => string(label(f)))))
            end
            f.name in ma.raw_id_fields && (f.widget = :raw_id)
            f.name in auto && (f.widget = :autocomplete)
            f.kind === :fk && Juango.widget_kind(f.widget) === nothing && (w = big_fk_widget(f)) !== nothing && (f.widget = w)
        end
        # the raw id box's lookup link, or the add / change / delete links beside a relation's select
        if f.kind in (:fk, :m2m)
            if Juango.widget_kind(f.widget) === :raw_id
                wrap_widget!(f, raw_id_links(req, f))
            elseif (w = related_links(req, ma, f)) !== nothing
                wrap_widget!(f, w)
            end
        end
    end
    form
end

"""
A foreign key to a table with more than `ADMIN_FK_SELECT_LIMIT` rows (1000; `nothing` turns this
off) would render a select of every row: use the search box when the related model is in the
admin with `search_fields`, else an id box.
"""
function big_fk_widget(f)
    limit = get(settings, :ADMIN_FK_SELECT_LIMIT, 1000)
    limit === nothing && return nothing
    R = related_model(f)
    count(objects(R)[1:limit+1]) > limit || return nothing        # (a capped count: cheap on a big table)
    ra = get(current_site().registry, admin_key(R), nothing)
    ra !== nothing && !isempty(ra.search_fields) ? :autocomplete : :raw_id
end

# --- related-object links and popups (Django's RelatedFieldWidgetWrapper, raw id widgets' lookups) ------------

"A page opened as a popup from a related-object link (`_popup`, Django's IS_POPUP_VAR)."
is_popup(req) = req isa Request && (haskey(req.GET, "_popup") || (req.method == "POST" && haskey(req.POST, "_popup")))

"""
    url_params_from_lookup_dict(lookups) -> Vector{Pair{String,String}}

A foreign key's `limit_choices_to` as the change list's query parameters (Django's): a list as
comma-separated values, a boolean as 1 or 0, a function called. A `Q` gives none.
"""
function url_params_from_lookup_dict(lookups)
    lookups isa Function && (lookups = lookups())
    lookups isa AbstractDict || return Pair{String,String}[]
    out = Pair{String,String}[]
    for k in sort!(collect(keys(lookups)); by = string)
        v = lookups[k]
        v isa Function && (v = v())
        push!(out, string(k) => v isa Bool ? (v ? "1" : "0") :
                               v isa Union{AbstractVector,Tuple,AbstractSet} ? join(string.(collect(v)), ",") : string(v))
    end
    out
end
admin_pk_name(@nospecialize(T)) = Juango.natural_pk(T) ? Juango.pk_fields(T)[1].name : :id
limit_choices_of(f) = f.form === nothing ? nothing : get(f.form, :limit_choices_to, nothing)
"The field of the related model a relation points at (its `to_field`, else the primary key)."
related_to_field(f) = f.kind === :fk ? something(Juango.fk_to_field(f), admin_pk_name(related_model(f))) : admin_pk_name(related_model(f))
encode_params(ps) = join((Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in ps), "&")

"""
The admin's raw id box (Django's ForeignKeyRawIdWidget / ManyToManyRawIdWidget): a lookup link to the
related model's change list (opened as a popup to pick a row), and a foreign key's current object
linked to its change page. Without an admin for the related model, the plain box.
"""
struct RawIdLinks
    lookup::Union{String,Nothing}
    change::Union{String,Nothing}           # the change page's URL with __fk__ for the key
end
function (w::RawIdLinks)(bf, html)
    w.lookup === nothing && return html
    fld = bf.field
    m2m = fld.kind === :m2m
    R = related_model(fld)
    cls = m2m ? "vManyToManyRawIdAdminField" : "vForeignKeyRawIdAdminField" *
          ((g = Juango.findfield(modelmeta(R), related_to_field(fld))) !== nothing && g.kind === :uuid ? " vUUIDField" : "")
    io = IOBuffer()
    print(io, "<div>", Juango.raw_id_input(bf; class = cls), "<a href=\"", escape_html(w.lookup), "\" class=\"related-lookup\" id=\"lookup_",
          escape_html(Juango.html_id(bf.form, fld)), "\" title=\"", escape_html(gettext("Lookup")), "\"></a>")
    if !m2m && (cur = Juango.raw_id_current(bf)) !== nothing
        print(io, "&nbsp;<strong>", w.change === nothing ? escape_html(string(cur)) :
                  "<a href=\"" * escape_html(replace(w.change, "__fk__" => admin_pk(cur))) * "\">" * escape_html(string(cur)) * "</a>", "</strong>")
    end
    print(io, "</div>")
    take_string!(io)
end
function raw_id_links(req, f)
    R = related_model(f)
    ra = get(current_site().registry, admin_key(R), nothing)
    ra === nothing && return RawIdLinks(nothing, nothing)
    ps = url_params_from_lookup_dict(limit_choices_of(f))
    f.kind === :m2m || push!(ps, "_to_field" => string(related_to_field(f)))
    lookup = reverse_url("admin:changelist"; app = ra.app, model = ra.slug) * (isempty(ps) ? "" : "?" * encode_params(ps))
    change = req !== nothing && (can(req, ra, :change) || can(req, ra, :view)) ?
             reverse_url("admin:change"; app = ra.app, model = ra.slug, id = "__fk__") : nothing
    RawIdLinks(lookup, change)
end

"""
Links beside a relation's select to add, change, delete or view the related object in a popup
(Django's RelatedFieldWidgetWrapper), each when the user may, the related model has an admin, and
(change, delete, view) the select picks one object; delete not when deleting it would cascade here.
"""
struct RelatedLinks
    model_ref::String
    verbose_name::String
    params::String                         # _to_field=...&_popup=1
    source_model::String
    add::Union{String,Nothing}
    change::Union{String,Nothing}          # URLs with __fk__ for the selected key
    delete::Union{String,Nothing}
    view::Union{String,Nothing}
end
function (w::RelatedLinks)(bf, html)
    Juango.is_hidden_field(bf.field) && return html
    id = escape_html(Juango.html_id(bf.form, bf.field))
    io = IOBuffer()
    print(io, "<div class=\"related-widget-wrapper\" data-model-ref=\"", escape_html(w.model_ref), "\">", html)
    link(kind, url, title, glyph; template = true, popup = true) =
        print(io, "<a class=\"related-widget-wrapper-link ", kind, "-related\" id=\"", kind, "_", id, "\"",
              template ? " data-href-template=\"" : " href=\"", escape_html(url * "?" * w.params * (kind == "add" ? "&_source_model=" * w.source_model : "")), "\"",
              popup ? " data-popup=\"yes\"" : "", " title=\"", escape_html(title), "\"><span aria-hidden=\"true\">", glyph, "</span></a>")
    vn = w.verbose_name
    w.change === nothing || link("change", w.change, interpolate(gettext("Change selected %(model)s"), Dict("model" => vn)), "✎")
    w.add === nothing || link("add", w.add, interpolate(gettext("Add another %(model)s"), Dict("model" => vn)), "+"; template = false)
    w.delete === nothing || link("delete", w.delete, interpolate(gettext("Delete selected %(model)s"), Dict("model" => vn)), "✕")
    w.view === nothing || link("view", w.view, interpolate(gettext("View selected %(model)s"), Dict("model" => vn)), "👁"; popup = false)
    print(io, "</div>")
    take_string!(io)
end
Base.@nospecializeinfer function related_links(req, ma::ModelAdmin, f)
    R = related_model(f)
    ra = get(current_site().registry, admin_key(R), nothing)
    (ra === nothing || req === nothing) && return nothing
    wk = Juango.widget_kind(f.widget)
    single = f.kind !== :m2m && !(wk in (:radio, :checkboxes, :hidden)) && !(f.widget isa Juango.Widget && haskey(f.widget.attrs, "data-filter-box"))
    url(kind) = reverse_url("admin:" * kind; app = ra.app, model = ra.slug, id = "__fk__")
    cascade = f.kind !== :m2m && f.on_delete === :CASCADE
    rm = modelmeta(R)
    RelatedLinks(model_name(R), rm.verbose_name, "_to_field=" * Juango.urlquote(string(related_to_field(f))) * "&_popup=1",
                 lowercase(Juango.model_label(ma.model)),
                 can(req, ra, :add) ? reverse_url("admin:add"; app = ra.app, model = ra.slug) : nothing,
                 single && can(req, ra, :change) ? url("change") : nothing,
                 single && !cascade && can(req, ra, :delete) ? url("delete") : nothing,
                 single && !can(req, ra, :change) && can(req, ra, :view) ? url("change") : nothing)
end
wrap_widget!(f, w) = (f.form = merge(something(f.form, Dict{Symbol,Any}()), Dict{Symbol,Any}(:wrap_widget => w)); f)

"""
`_to_field` (a popup picking objects by a field other than the key) must be the primary key, or a
field a relation from a model in this admin points at (Django's to_field_allowed); else a 400.
"""
Base.@nospecializeinfer function check_to_field(ma::ModelAdmin, req)
    tf = req.method == "POST" && haskey(req.POST, "_to_field") ? req.POST["_to_field"] : get(req.GET, "_to_field", nothing)
    (tf === nothing || isempty(tf)) && return nothing
    if !to_field_allowed(ma, tf)                   # (logged as Django's DisallowedModelAdminToField)
        Juango.log!("juango.security.DisallowedModelAdminToField", :error, "The field $tf cannot be referenced."; request = req)
        throw(Juango.BadRequest("The field $tf cannot be referenced."))
    end
    tf
end
Base.@nospecializeinfer function to_field_allowed(ma::ModelAdmin, name::AbstractString)
    T = ma.model
    n = Symbol(name)
    (n === :pk || n === admin_pk_name(T)) && return true
    Juango.findfield(modelmeta(T), n) === nothing && return false
    st = current_site()
    registered = Set{Any}()
    for (_, a) in st.registry
        push!(registered, a.model)
        foreach(ia -> push!(registered, ia.model), a.inlines)
    end
    any(Juango.related_objects(T)) do r
        r.field.kind in (:fk, :o2o) && any(M -> M <: r.related_model || M === r.related_model, registered) && related_to_field(r.field) === n
    end
end
"The value a popup hands back for an object: its `_to_field` value, else its key."
popup_value(@nospecialize(o), tf) = tf === nothing ? Juango.pk_string(o) : string(getproperty(o, Symbol(tf)))
"""
What an add popup hands back (Django's response_add): the new object's value and name, and, when the form that opened
it (`_source_model`, "app.model") has a field named after this model's plural with grouped choices, the group the new
object is in (`optgroup`). An unknown source model is an error message for the next page.
"""
function popup_add_data(req, ma::ModelAdmin, @nospecialize(o), to_field)
    d = Dict{String,Any}("value" => popup_value(o, to_field), "obj" => string(o))
    src = get(req.POST, "_source_model", "")
    isempty(src) && return d
    S = try
        occursin('.', src) ? Juango.get_model(src) : nothing
    catch e
        e isa Juango.ImproperlyConfigured || rethrow()
        nothing
    end
    if S === nothing
        message!(req, :error, "The app \"$src\" could not be found.")
        return d
    end
    sma = get(current_site().registry, admin_key(S), nothing)
    sma === nothing && return d
    form = configure_widgets!(sma, Juango.ModelForm(S; fields = admin_fields(sma, req, nothing)), req)
    name = Symbol(modelmeta(ma.model).verbose_name_plural)
    i = findfirst(f -> f.name === name, form.fields)
    i === nothing && return d
    groups = form.fields[i].choices === nothing ? nothing : Juango.choice_groups(form.fields[i])
    groups === nothing && return d
    for (g, cs) in groups
        g === nothing && continue
        any(c -> string(c.second) == string(o), cs) && (d["optgroup"] = string(g); break)
    end
    d
end
"The page that closes a popup and hands its object back to the form that opened it (Django's popup_response.html)."
popup_response(req, data, ma = nothing) =
    render(req, ma === nothing ? "admin/popup_response.html" : admin_page_template(ma, :popup_response_template, "popup_response.html"),
           Dict{String,Any}("popup_response_data" => Juango.JSON.json(data)))

"The add form's initial values from the query string (Django's get_changeform_initial_data; many-to-many as 1,2,3)."
function changeform_initial(ma::ModelAdmin, req::Request)
    req.method == "GET" || return Dict{Symbol,Any}()
    h = option(ma, :get_changeform_initial_data)       # (Django's get_changeform_initial_data(req))
    h === nothing || return Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(h(req)))
    meta = modelmeta(ma.model)
    out = Dict{Symbol,Any}()
    for (k, vs) in req.GET.data
        isempty(vs) && continue
        m = findfirst_m2m(meta, Symbol(k))
        if m !== nothing
            out[Symbol(k)] = split(vs[end], ",")
        elseif findfield(meta, Symbol(k)) !== nothing
            out[Symbol(k)] = vs[end]
        end
    end
    out
end

Base.@nospecializeinfer function change_form(req::Request, ma::ModelAdmin, @nospecialize(obj); form_url = "", extra_context = nothing)
    T = ma.model
    meta = modelmeta(T)
    save_as_new = req.method == "POST" && ma.save_as && haskey(req.POST, "_saveasnew")
    save_as_new && (obj = nothing)
    adding = obj === nothing
    adding ? require_perm(req, ma, :add) : require_perm(req, ma, :view, :change; obj = obj)
    popup = is_popup(req)
    to_field = check_to_field(ma, req)
    old_value = !popup || adding ? nothing : popup_value(obj, to_field)
    # (the change form's actions, Django 6.1's ActionLocation.CHANGE_FORM: run on this object, before any save or
    # change permission check, as Django's changeform_view)
    cf_acts = adding || popup ? AdminAction[] : get_actions(ma, req; location = ActionLocation.CHANGE_FORM)
    if !isempty(cf_acts) && req.method == "POST" && haskey(req.POST, "CHANGE_FORM-action") &&
       !any(k -> haskey(req.POST, k), ("_save", "_continue", "_addanother", "_saveasnew"))
        sel = Juango.getlist(req.POST, "_selected_action")
        (length(sel) == 1 && sel[1] == Juango.pk_string(obj)) || throw(Juango.BadRequest("A change form's action runs on its own object."))
        r = response_action(req, ma, admin_queryset(ma, req); location = ActionLocation.CHANGE_FORM)
        return r === nothing ? Juango.HttpResponseRedirect(req.path * (isempty(req.query_string) ? "" : "?" * req.query_string)) : r
    end
    editable = adding || can(req, ma, :change, obj)
    req.method == "POST" && !editable && require_perm(req, ma, :change; obj = obj)
    ro = readonly_fields(ma, req, obj)
    data = req.method == "POST" ? req.POST : nothing
    custom_add = adding && ma.add_form !== nothing
    # (a composite key can't change; a natural key of one field is on the form like any other field, as Django's: saved
    # under another value, it makes a new row, #591)
    locked = adding || !Juango.is_composite(T) || Juango.natural_pk(T) ? Symbol[] : Symbol[f.name for f in Juango.pk_fields(T)]
    gf, mf = option(ma, :get_form), option(ma, :form)
    fnames = filter(!in(locked), admin_fields(ma, req, obj))
    finitial = adding ? changeform_initial(ma, req) : Dict{Symbol,Any}()
    form = configure_widgets!(ma, custom_add ? ma.add_form(data, req.FILES) :
                                  gf !== nothing ? gf(req, obj, data, req.FILES) :
                                  # (the ModelAdmin's form, as Django's ModelAdmin.form: a ModelForm of its own)
                                  mf !== nothing ? mf(; data = data, files = req.FILES, instance = obj, fields = fnames, initial = finitial) :
                                  Juango.ModelForm(T; data = data, files = req.FILES, instance = obj,
                                                   fields = fnames, clean = option(ma, :form_clean), initial = finitial), req)
    pfs = custom_add || (!adding && option(ma, :password_change_page, false)) ? Symbol[] : ma.password_fields
    # ("Save as new": the inlines' rows are copied to the new object, and validated, as Django's save_as_new form sets)
    inlines = custom_add ? Any[] : inline_formsets(ma, req, obj, data; parent_editable = editable, save_as_new)
    # (the form and every inline are validated, so all their errors show at once, as Django's all_valid)
    if req.method == "POST" && (fv = is_valid(form); ivs = [inline_valid(x) for x in inlines]; fv && all(ivs))
        # (each inline row's changed fields, before saving, for the change message: Django's formset.changed_objects)
        row_changes = inline_row_changes(all_inline_entries(inlines))
        o = Juango.atomic() do
            o = save!(form; commit = false)
            for pf in pfs
                raw = get(req.POST, string(pf), "")
                if !isempty(raw)
                    setproperty!(o, pf, make_password(raw))
                elseif adding
                    setproperty!(o, pf, "!" * Juango.random_string(40))
                end
            end
            sm = option(ma, :save_model)
            sm === nothing ? save!(o) : sm(req, o, form, !adding)          # save_model(req, obj, form, change)
            foreach(x -> x[2].parent = o, inlines)
            sr = option(ma, :save_related)
            if sr === nothing
                Juango.save_m2m!(form)
                foreach(x -> save!(x[2]), inlines)
            else
                sr(req, form, [x[2] for x in inlines], !adding)
            end
            foreach(save_nested_inlines!, inlines)
            o
        end
        log_action!(req.user, o, adding ? ADDITION : CHANGE, construct_change_message(form, all_inline_entries(inlines), adding; row_changes))
        resp_hook = option(ma, adding ? :response_add : :response_change)
        resp_hook === nothing || return Juango.to_response(resp_hook(req, o))
        # opened from a related-object link: close, handing the object back (Django's response_add / response_change)
        haskey(req.POST, "_popup") && return popup_response(req, adding ? popup_add_data(req, ma, o, to_field) :
                                                     Dict("action" => "change", "value" => old_value, "obj" => string(o),
                                                          "new_value" => popup_value(o, to_field)), ma)
        # (the object linked: to its change page after adding, if the user may change it; to this page after changing, as Django's)
        obj_url = reverse_url("admin:change"; app = ma.app, model = ma.slug, id = admin_pk(o))
        shown = escape_html(isempty(string(o)) ? "-" : string(o))
        objlink = adding && !can(req, ma, :change, o) ? shown :
                  "<a href=\"" * escape_html(adding ? obj_url : Juango.iri_to_uri(req.path)) * "\">" * shown * "</a>"
        msg(t; more = "") = SafeString(interpolate(gettext(t), Dict("model" => escape_html(meta.verbose_name), "object" => objlink)) *
                                       (isempty(more) ? "" : " " * escape_html(interpolate(gettext(more), Dict("model" => meta.verbose_name)))))
        added_or_changed = adding ? "The %(model)s “%(object)s” was added successfully." : "The %(model)s “%(object)s” was changed successfully."
        # (an add form of its own, the user admin's, goes on to the change page unless "Save and add another", as Django's UserAdmin)
        # ("Save as new" goes on to the new object unless save_as_continue = false or the user may not change it, as Django's)
        if haskey(req.POST, "_continue") || (save_as_new && option(ma, :save_as_continue, true) && can(req, ma, :change, o)) ||
           (custom_add && !haskey(req.POST, "_addanother"))
            message!(req, :success, msg(added_or_changed; more = !adding || can(req, ma, :change, o) ? "You may edit it again below." : ""))
            return Juango.HttpResponseRedirect(obj_url * kept_query(req))
        elseif haskey(req.POST, "_addanother")
            message!(req, :success, msg(added_or_changed; more = "You may add another %(model)s below."))
            return Juango.HttpResponseRedirect(reverse_url("admin:add"; app = ma.app, model = ma.slug) * kept_query(req))
        end
        message!(req, :success, msg(added_or_changed))
        # (where a plain "Save" goes, Django's response_post_save_add / response_post_save_change)
        pss = option(ma, adding ? :response_post_save_add : :response_post_save_change)
        pss === nothing || return Juango.to_response(pss(req, o))
        # (to the change list if the user may see it, else the index, as Django's)
        can_view(req, ma) || can(req, ma, :change) || return Juango.HttpResponseRedirect(reverse_url("admin:index"))
        return Juango.HttpResponseRedirect(changelist_url(ma, req))
    end
    auto_readonly = adding ? Any[] :
        [Dict{String,Any}("label" => label(f), "value" => format_value(getproperty(obj, attname(f))))
         for f in Juango.all_fields(T) if !f.editable && !(f.name in ro)]
    ctx = base_context(req, interpolate(adding ? gettext("Add %(model)s") : editable ? gettext("Change %(model)s") : gettext("View %(model)s"),
                                        Dict("model" => meta.verbose_name)))
    prepop = adding ? [Dict("target" => "id_" * string(k), "sources" => ["id_" * string(s) for s in v])
                       for (k, v) in (h = option(ma, :get_prepopulated_fields); h === nothing ? ma.prepopulated_fields : h(req, obj))] : Any[]
    merge!(ctx, Dict{String,Any}(
        "editable" => editable, "can_delete" => !adding && can(req, ma, :delete, obj), "can_add" => can(req, ma, :add),
        "opts" => opts(ma), "form" => form, "object" => obj, "object_display" => obj === nothing ? "" : object_display(obj), "adding" => adding, "readonly" => auto_readonly,
        "groups" => custom_add ? [(rs = [Dict{String,Any}("readonly" => false, "field" => form[f.name], "name" => string(f.name)) for f in form.fields];
                                   Dict{String,Any}("name" => "", "rows" => rs, "classes" => "", "description" => nothing, "collapsible" => false,
                                                    "lines" => [Dict{String,Any}("rows" => [r], "multi" => false, "names" => "field-" * r["name"]) for r in rs]))] :
                    form_groups(ma, form, obj, editable; locked = locked, readonly = ro,
                                fieldsets = admin_fieldsets(ma, req, obj), lines = admin_field_lines(ma, req, obj)),
        "inlines" => (ictx = [inline_context(req, ia, fs, info) for (ia, fs, info) in inlines]),
        # (the admin's Media, the form's and its widgets', each inline's: Django's media in the change form's context)
        "media" => reduce(+, (x["media"] for x in ictx); init = admin_media(ma) + form_media_of(form)),
        # (an inline's file field makes the whole form multipart, as Django's has_file_field)
        "has_file_field" => Juango.is_multipart(form) || any(x -> Juango.is_multipart(x[2]), all_inline_entries(inlines)),
        "prepopulated" => Juango.JSON.json(prepop), "save_as" => ma.save_as && !adding && can(req, ma, :add),
        "password_fields" => [Dict("name" => string(pf), "label" => uppercasefirst(string(pf))) for pf in pfs],
        "view_on_site" => adding ? nothing : view_on_site_url(ma, obj), "save_on_top" => option(ma, :save_on_top, false),
        "password_change" => adding || !option(ma, :password_change_page, false) ? nothing :
            Dict("summary" => Juango.password_summary(obj), "url" => reverse_url("admin:user_password_change"; app = ma.app, model = ma.slug, id = admin_pk(obj))),
        # (the history, delete and close links keep the change list's filters, as Django's add_preserved_filters)
        "history_url" => adding ? nothing : reverse_url("admin:history"; app = ma.app, model = ma.slug, id = admin_pk(obj)) * keep_filters(req),
        "delete_url" => adding ? nothing : reverse_url("admin:delete"; app = ma.app, model = ma.slug, id = admin_pk(obj)) * keep_filters(req),
        "close_url" => changelist_url(ma, req),
        "to_field" => to_field, "source_model" => popup ? get(req.GET, "_source_model", get(req.POST, "_source_model", nothing)) : nothing))
    # (a "Save as new" that failed: only "Save as new" again, as Django's submit row)
    save_as_new && (ctx["save_as_only"] = true; ctx["save_as"] = true)
    if popup        # (in a popup: Save only, as Django's submit row)
        ctx["can_delete"] = false; ctx["save_as"] = false; ctx["can_add"] = false
    end
    ctx["submit_line_template"] = admin_template_names(ma, "submit_line.html")
    ctx["form_url"] = form_url
    merge!(ctx, Dict{String,Any}("action_form" => isempty(cf_acts) ? nothing : true, "action_prefix" => "CHANGE_FORM-",
                                 "actions" => action_choices(ma, cf_acts, ActionLocation.CHANGE_FORM), "actions_selection_counter" => false,
                                 "change_form_actions_template" => admin_template_names(ma, "change_form_actions.html"),
                                 "action_object_pk" => adding ? nothing : Juango.pk_string(obj)))
    merge_extra!(ctx, extra_context)
    # (the submit row's buttons, each unless the context says false, as Django's submit_row)
    for k in ("show_save", "show_save_and_continue", "show_save_and_add_another", "show_delete")
        ctx[k] = get(ctx, k, true) !== false
    end
    ctx["change_form_object_tools_template"] = admin_template_names(ma, "change_form_object_tools.html")
    # (add_form_template when adding, change_form_template when changing, as Django's render_change_form)
    render(req, something(option(ma, adding ? :add_form_template : :change_form_template), admin_template_names(ma, "change_form.html")), ctx)
end

"The change list to go back to: with the filters it had (`_changelist_filters`, preserve_filters)."
function changelist_url(ma::ModelAdmin, req::Request)
    f = get(req.GET, "_changelist_filters", "")
    reverse_url("admin:changelist"; app = ma.app, model = ma.slug) * (option(ma, :preserve_filters, true) && !isempty(f) ? "?" * f : "")
end
"The request's query string (initial values, _popup, _to_field, _changelist_filters) for the next page, as Django's preserved_qsl."
kept_query(req::Request) = isempty(req.query_string) ? "" : "?" * req.query_string
"`?_changelist_filters=...` to carry on to the next admin page."
keep_filters(req::Request) = (f = get(req.GET, "_changelist_filters", ""); isempty(f) ? "" : "?_changelist_filters=" * Juango.urlquote(f))

"The user admin's \"Change password\" page (`password_change_page = true`): `AdminPasswordChangeForm`."
function password_change_view(req::Request; app, model, id)
    ma = get_admin(app, model)
    option(ma, :password_change_page, false) || throw(Http404("No password page for $(ma.slug)"))
    req.meta[:sensitive_post_parameters] = :all      # (Django's UserAdmin.user_change_password: sensitive_post_parameters())
    obj = admin_object(ma, req, id)
    require_perm(req, ma, :change; obj = obj)
    form = Juango.AdminPasswordChangeForm(req.method == "POST" ? req.POST : nothing)
    if req.method == "POST" && is_valid(form) && Juango.check_new_password!(form, obj)
        Juango.set_password!(obj, form.cleaned_data[:password1])
        save!(obj)
        log_action!(req.user, obj, CHANGE, [Dict("changed" => Dict("fields" => ["password"]))])
        obj.id == req.user.id && Juango.update_session_auth_hash!(req, obj)       # changing your own: stay logged in
        message!(req, :success, gettext("Password changed successfully."))
        return Juango.HttpResponseRedirect(reverse_url("admin:change"; app = ma.app, model = ma.slug, id = admin_pk(obj)))
    end
    ctx = base_context(req, interpolate(gettext("Change password: %(username)s"), Dict("username" => string(obj))))
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "form" => form, "object" => obj, "object_display" => object_display(obj)))
    render(req, "admin/change_password.html", ctx)
end

"The add page's URL: the ModelAdmin's own `add_view` when it has one, else `add_view(req, ma)`."
function add_view(req::Request; app, model)
    ma = get_admin(app, model)
    # (the user admin's add page: the passwords masked in error reports, as Django's UserAdmin.add_view)
    option(ma, :password_change_page, false) && (req.meta[:sensitive_post_parameters] = :all)
    h = option(ma, :add_view)
    h === nothing ? add_view(req, ma) : Juango.to_response(h(req, ma))
end
"A model's add page (Django's `ModelAdmin.add_view`); see [`changelist_view`](@ref)."
add_view(req::Request, ma::ModelAdmin; form_url = "", extra_context = nothing) = change_form(req, ma, nothing; form_url, extra_context)
"The object with this primary key (from the URL), or a 404."
function admin_object(ma::ModelAdmin, req, id)
    key = admin_unquote(id)
    pk = Juango.parse_pk(ma.model, key)
    o = pk === nothing ? nothing : first(filter(admin_queryset(ma, req); pk = pk))
    if o === nothing          # (back to the index with a message, as Django's; permission first)
        can_view(req, ma) || can(req, ma, :change) || can(req, ma, :delete) || throw(PermissionDenied())
        message!(req, :warning, interpolate(gettext("%(name)s with ID “%(key)s” doesn’t exist. Perhaps it was deleted?"),
                                            Dict("name" => modelmeta(ma.model).verbose_name, "key" => key)))
        throw(AdminRedirect(Juango.HttpResponseRedirect(reverse_url("admin:index"))))
    end
    o
end

"Thrown by a view to answer with a redirect (a missing object)."
struct AdminRedirect <: Exception
    response::Any
end

# Django's admin quote: a key in a URL with the characters that mean something there as _XX
const QUOTE_CHARS = Set(collect("\":/_#?;@&=+\$,[]<>%\n\\"))
hex2(c) = uppercase(string(UInt8(c); base = 16, pad = 2))
"A primary key as the admin writes it in URLs (Django's `admin.utils.quote`): `\"a/b\"` is `\"a_2Fb\"`."
admin_quote(s::AbstractString) = any(in(QUOTE_CHARS), s) ? join(c in QUOTE_CHARS ? "_" * hex2(c) : string(c) for c in s) : String(s)
const UNQUOTE_RE = Regex("_(" * join(sort([hex2(c) for c in QUOTE_CHARS]), "|") * ")")
"The primary key from an admin URL (Django's `unquote`)."
admin_unquote(s::AbstractString) = replace(s, UNQUOTE_RE => m -> string(Char(parse(UInt8, m[2:end]; base = 16))))
admin_pk(@nospecialize(o)) = admin_quote(Juango.pk_string(o))
"""
`{{ opts|admin_urlname:'change' }}`: the per-model URL name of an admin page (Django's admin_urlname filter),
`"admin:<app>_<model>_<action>"`, from the page's `opts` (or a model, or a model object).
"""
function admin_urlname(@nospecialize(opts), action)
    app, model = if opts isa AbstractDict
        string(opts["app_label"]), string(opts["model_name"])
    else
        T = opts isa Type ? opts : typeof(opts)
        modelmeta(T).app, model_name(T)
    end
    "admin:" * app * "_" * model * "_" * string(action)
end
"`{% load admin_urls %}`: the `admin_urlname` and `admin_urlquote` filters, as Django's admin_urls library."
const ADMIN_URLS_LIBRARY = Juango.TagLibrary("admin_urls")
Base.filter!(ADMIN_URLS_LIBRARY, "admin_urlname", (v, arg) -> admin_urlname(v, arg))
Base.filter!(ADMIN_URLS_LIBRARY, "admin_urlquote", (v, _) -> admin_quote(string(v)))
"An object as the admin names it: its string, or \"-\" when that's only whitespace (Django's display_for_value)."
object_display(@nospecialize(o)) = (t = strip(string(o)); isempty(t) ? "-" : String(t))
Juango.tattr(@nospecialize(m::Model), ::Val{:admin_pk}) = admin_pk(m)

"""
The change form's "View on site" link (Django's view_on_site): with `view_on_site = true` (the
default) the site's redirect to the object's `get_absolute_url` when it has one, with a function
what it returns for the object, with `false` none.
"""
Base.@nospecializeinfer view_on_site_url(ma::ModelAdmin, @nospecialize(obj)) = view_on_site_link(option(ma, :view_on_site, true), obj)
"An object's \"View on site\" URL for a view_on_site option (true: by get_absolute_url; false: none; a function of the object)."
Base.@nospecializeinfer function view_on_site_link(v, @nospecialize(obj))
    v === false && return nothing
    v isa Function && return v(obj)
    absolute_url(obj) === nothing && return nothing
    reverse_url("admin:view_on_site"; content_type_id = Juango.get_for_model(typeof(obj); for_concrete_model = false).id, object_id = admin_pk(obj))
end
"`admin/r/<content type>/<id>/`: to the object's `get_absolute_url`, on its site's domain (Django's contenttypes shortcut)."
view_on_site_view(req::Request; content_type_id, object_id) =
    Juango.contenttypes_shortcut(req; content_type_id, object_id = admin_unquote(string(object_id)))

"The old object URL (`.../<id>/`) goes to its change page, as Django's."
object_redirect(req::Request; app, model, id) =
    Juango.HttpResponseRedirect(reverse_url("admin:change"; app = app, model = model, id = id))

"The change page's URL: the ModelAdmin's own `change_view` when it has one, else `change_view(req, ma, id)`."
change_view(req::Request; app, model, id) = (ma = get_admin(app, model); h = option(ma, :change_view);
                                             h === nothing ? change_view(req, ma, id) : Juango.to_response(h(req, ma, id)))
"An object's change page (Django's `ModelAdmin.change_view`), `object_id` as in the URL; see [`changelist_view`](@ref)."
change_view(req::Request, ma::ModelAdmin, object_id; form_url = "", extra_context = nothing) =
    change_form(req, ma, admin_object(ma, req, string(object_id)); form_url, extra_context)

"The delete page's URL: the ModelAdmin's own `delete_view` when it has one, else `delete_view(req, ma, id)`."
delete_view(req::Request; app, model, id) = (ma = get_admin(app, model); h = option(ma, :delete_view);
                                             h === nothing ? delete_view(req, ma, id) : Juango.to_response(h(req, ma, id)))
"An object's delete confirmation (Django's `ModelAdmin.delete_view`); see [`changelist_view`](@ref)."
function delete_view(req::Request, ma::ModelAdmin, object_id; extra_context = nothing)
    id = string(object_id)
    meta = modelmeta(ma.model)
    obj = admin_object(ma, req, id)
    require_perm(req, ma, :delete; obj = obj)
    to_field = check_to_field(ma, req)
    if req.method == "POST" && isempty(get_deleted_objects(req, obj).protected)    # (protected: the page again, as Django's)
        isempty(get_deleted_objects(req, obj).perms_needed) || throw(PermissionDenied())
        name = string(obj)
        value = popup_value(obj, to_field)
        try
            Juango.atomic() do
                log_action!(req.user, obj, DELETION)
                dm = option(ma, :delete_model)
                dm === nothing ? delete!(obj) : dm(req, obj)
            end
            rd = option(ma, :response_delete)
            rd === nothing || return Juango.to_response(rd(req, name))
            haskey(req.POST, "_popup") && return popup_response(req, Dict("action" => "delete", "value" => value), ma)
            message!(req, :success, interpolate(gettext("The %(model)s “%(object)s” was deleted successfully."),
                                                Dict("model" => meta.verbose_name, "object" => name)))
            return Juango.HttpResponseRedirect(changelist_url(ma, req))
        catch e
            e isa Union{ProtectedError,RestrictedError} || rethrow()
            message!(req, :error, Juango.protected_message(e))
            return Juango.HttpResponseRedirect(reverse_url("admin:change"; app = ma.app, model = ma.slug, id = id))
        end
    end
    d = get_deleted_objects(req, obj; max_display = option(ma, :delete_confirmation_max_display))
    title = isempty(d.perms_needed) && isempty(d.protected) ? gettext("Are you sure?") :
            interpolate(gettext("Cannot delete %(name)s"), Dict("name" => meta.verbose_name))
    ctx = base_context(req, title)
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "object" => obj, "object_display" => object_display(obj), "deleted_objects" => d.html,
                                 "model_count" => d.model_count, "perms_lacking" => d.perms_needed, "protected" => d.protected,
                                 "protected_html" => d.protected_html,
                                 "change_url" => reverse_url("admin:change"; app = ma.app, model = ma.slug, id = id) * keep_filters(req),
                                 "show_objects" => (md = option(ma, :delete_confirmation_max_display); md === nothing || md > 0),
                                 "hide_protected" => option(ma, :delete_confirmation_max_display) == 0,
                                 "to_field" => to_field))
    merge_extra!(ctx, extra_context)
    render(req, admin_page_template(ma, :delete_confirmation_template, "delete_confirmation.html"), ctx)
end

"""
What deleting `obj` would delete, as Django's `get_deleted_objects`: `html`, the nested list of
the objects the cascade reaches ("Plot: <a>World Domination</a>" with what it takes along under
it, linked to their change pages where the admin has them), `model_count` (verbose name plural =>
count), `perms_needed` (the verbose names of registered models the user may not delete) and
`protected` (the objects behind `:PROTECT` keys, or `:RESTRICT` keys the deletion doesn't reach,
that block it).
"""
Base.@nospecializeinfer function get_deleted_objects(req, @nospecialize(obj); max_display = nothing)
    seen = Set{Tuple{Any,Any}}()
    counts = Dict{String,Int}()
    perms = Set{String}()
    protected = Any[]
    restricted = Any[]
    st = current_site()
    item(o) = begin
        T = typeof(o)
        m = modelmeta(T)
        ma = get(st.registry, admin_key(T), nothing)
        name = uppercasefirst(m.verbose_name)
        ma !== nothing && !can(req, ma, :delete, o) && push!(perms, m.verbose_name)
        link = ma === nothing ? nothing : (try reverse_url("admin:change"; app = ma.app, model = ma.slug, id = admin_pk(o)) catch; nothing end)
        link === nothing ? string(name, ": ", Juango.escape_html(object_display(o))) :
                           string(name, ": <a href=\"", link, "\">", Juango.escape_html(object_display(o)), "</a>")
    end
    function walk(o)
        T = Juango.concrete_model(typeof(o))
        push!(seen, (T, o.pk))
        m = modelmeta(T)
        counts[m.verbose_name_plural] = get(counts, m.verbose_name_plural, 0) + 1
        children = Any[]
        for (_, M, f) in Juango.deletion_referrers(T)
            f.on_delete in (:CASCADE, :PROTECT, :RESTRICT) || continue
            rel = collect(filter(Juango.base_objects(M), Juango.referrers_q(f, Any[o.pk])))
            for r in rel
                if f.on_delete === :PROTECT
                    any(x -> x === r || (typeof(x) === typeof(r) && x.pk == r.pk), protected) || push!(protected, r)
                elseif f.on_delete === :RESTRICT
                    push!(restricted, r)
                elseif !((Juango.concrete_model(typeof(r)), r.pk) in seen)
                    push!(children, walk(r))
                end
            end
        end
        for C in Juango.child_models(T)        # (multi-table children extend the row)
            for c in filter(Juango.base_objects(C); id__in = Any[o.pk])
                (C, c.pk) in seen || push!(children, walk(c))
            end
        end
        # (and a child's parent rows go with it, with what refers to them, as Django's collector)
        P = Juango.table_parent(T)
        if P !== nothing && !((P, o.pk) in seen)
            for p in filter(Juango.base_objects(P); id__in = Any[o.pk])
                push!(children, walk(p))
            end
        end
        (item(o), children)
    end
    tree = walk(obj)
    for r in restricted                       # (a restricted row the deletion doesn't reach blocks it)
        (Juango.concrete_model(typeof(r)), r.pk) in seen || any(x -> typeof(x) === typeof(r) && x.pk == r.pk, protected) || push!(protected, r)
    end
    (html = SafeString(truncated_list([tree], max_display)), model_count = sort(collect(counts); by = first), perms_needed = sort(collect(perms)),
     protected = [SafeString(item(p)) for p in protected],
     protected_html = SafeString(truncated_list([(item(p), Any[]) for p in protected], max_display)))
end

"""
A nested list of (item html, children) as <li>s, at most `max_items` of them counted in order (nothing: all), then
"…and N more objects.", as Django's truncated_unordered_list (delete_confirmation_max_display).
"""
function truncated_list(nodes, max_items)
    n = Ref(0)
    function fmt(ns)
        io = IOBuffer()
        for (html, children) in ns
            n[] += 1
            shown = max_items === nothing || n[] <= max_items
            sub = isempty(children) ? "" : "<ul>" * fmt(children) * "</ul>"
            shown && print(io, "<li>", html, sub, "</li>")
        end
        take_string!(io)
    end
    max_items !== nothing && max_items <= 0 && return ""
    out = fmt(nodes)
    if max_items !== nothing && n[] > max_items
        k = n[] - max_items
        out *= "<li>" * replace(Juango.ngettext("…and %(count)d more object.", "…and %(count)d more objects.", k), "%(count)d" => string(k)) * "</li>"
    end
    out
end

"The history page's URL: the ModelAdmin's own `history_view` when it has one, else `history_view(req, ma, id)`."
history_view(req::Request; app, model, id) = (ma = get_admin(app, model); h = option(ma, :history_view);
                                              h === nothing ? history_view(req, ma, id) : Juango.to_response(h(req, ma, id)))
"The history page's page parameter (Django's PAGE_VAR)."
const PAGE_VAR = "p"
"An object's history (Django's `ModelAdmin.history_view`); see [`changelist_view`](@ref)."
function history_view(req::Request, ma::ModelAdmin, object_id; extra_context = nothing)
    obj = admin_object(ma, req, string(object_id))
    require_perm(req, ma, :view, :change; obj = obj)
    Juango.has_history(Juango.concrete_model(ma.model)) && return admin_history_records_view(req, ma, obj; extra_context)
    qs = select_related(order_by(filter(LogEntry; content_type = get_for_model(ma.model; for_concrete_model = false), object_id = Juango.pk_string(obj)),
                                 "action_time", "id"), :user)
    # (100 entries a page, through the admin's paginator: Django's history_view, page ?p=N)
    p = admin_paginator(ma, req, qs, 100)
    pg = Juango.get_page(p, get(req.GET, PAGE_VAR, "1"))
    ctx = base_context(req, interpolate(gettext("Change history: %(object)s"), Dict("object" => obj)))
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "object" => obj, "object_display" => object_display(obj),
                                 "entries" => pg.object_list, "action_list" => pg, "page_var" => PAGE_VAR,
                                 "page_range" => Any[x isa Integer ? x : string(x) for x in Juango.get_elided_page_range(p, pg.number)],
                                 "pagination_required" => p.count > 100, "ellipsis" => string(Juango.PAGINATOR_ELLIPSIS),
                                 "entry_count" => p.count))
    merge_extra!(ctx, extra_context)
    render(req, admin_page_template(ma, :object_history_template, "object_history.html"), ctx)
end

# -- models with a history (contrib/history.jl): the records, and a revert (simple-history's SimpleHistoryAdmin) --

"The verbose names of the fields that changed from `prev` to `h`, for the admin's history page."
function history_changes_text(@nospecialize(h::Model), prev)
    prev === nothing && return ""
    T = Juango.history_source(typeof(h))
    fl(n) = (f = Juango.findfield(modelmeta(T), n); f === nothing ? (i = findfirst(g -> g.name === n, modelmeta(T).m2m);
                                                                      i === nothing ? string(n) : label(modelmeta(T).m2m[i])) : label(f))
    join([fl(n) for n in Juango.diff_against(h, prev).changed_fields], ", ")
end

"SIMPLE_HISTORY_REVERT_DISABLED: the history page offers no revert."
revert_disabled() = get(Juango.settings, :SIMPLE_HISTORY_REVERT_DISABLED, false) === true
"With SIMPLE_HISTORY_ENFORCE_HISTORY_MODEL_PERMISSIONS, whether the user has the historical model's `view`/`change` permission (else always)."
function history_perm_ok(req, H, action)
    get(Juango.settings, :SIMPLE_HISTORY_ENFORCE_HISTORY_MODEL_PERMISSIONS, false) === true || return true
    Juango.has_perm(req.user, Juango.perm_name(H, action)) || (action === :view && Juango.has_perm(req.user, Juango.perm_name(H, :change)))
end
enforce_history_perms(req, H, action) = history_perm_ok(req, H, action) || throw(PermissionDenied())
"A `history_list_display` column of a record: a field of the record (`:status`), or `\"Label\" => record -> value`."
function history_list_value(@nospecialize(h), c)
    c isa Pair && return c.second(h)
    n = Symbol(c)
    Juango.hasfield_meta(typeof(h), n) || return ""
    v = getproperty(h, n)
    v === nothing ? "" : v
end
history_list_header(T, c) = c isa Pair ? string(c.first) :
    (f = Juango.findfield(modelmeta(T), Symbol(c)); f === nothing ? uppercasefirst(replace(string(c), '_' => ' ')) : label(f))

"The admin's history page of an object whose model has a history: its records, newest first."
function admin_history_records_view(req::Request, ma, obj; extra_context = nothing)
    H = Juango.history_model(Juango.concrete_model(ma.model))
    enforce_history_perms(req, H, :view)
    qs = Juango.history(obj)
    Juango.hasfield_meta(H, :history_user) && (qs = select_related(qs, :history_user))
    recs = collect(qs)
    can_revert = !revert_disabled() && can(req, ma, :change, obj) && history_perm_ok(req, H, :change)
    labels = Dict(Juango.HISTORY_TYPES)
    extra = collect(Any, option(ma, :history_list_display, Symbol[]))
    columns = [history_list_header(H, c) for c in extra]
    rows = [Dict{String,Any}("record" => h, "type" => gettext(labels[h.history_type]), "user" => Juango.history_user_of(h),
                             "changes" => history_changes_text(h, i < length(recs) ? recs[i+1] : nothing),
                             "extra" => Any[history_list_value(h, c) for c in extra],
                             "revert_url" => can_revert && i > 1 ?
                                 reverse_url("admin:history_revert"; app = ma.app, model = ma.slug, id = admin_pk(obj), hid = string(h.history_id)) : nothing)
            for (i, h) in enumerate(recs)]
    ctx = base_context(req, interpolate(gettext("Change history: %(object)s"), Dict("object" => obj)))
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "object" => obj, "object_display" => object_display(obj), "rows" => rows,
                                 "history_list_display" => columns, "revert_disabled" => revert_disabled()))
    merge_extra!(ctx, extra_context)
    render(req, something(option(ma, :object_history_template), admin_template_names(ma, "object_simple_history.html")), ctx)
end

"""
The admin's page to revert an object to one of its records: the values it had then, and a button (POST) that
saves them (a new record, by the user, "Reverted from the admin.").
"""
function history_revert_view(req::Request; app, model, id, hid)
    ma = get_admin(app, model)
    obj = admin_object(ma, req, id)
    require_perm(req, ma, :change; obj = obj)
    H = Juango.history_model(Juango.concrete_model(ma.model))
    revert_disabled() && throw(PermissionDenied())
    enforce_history_perms(req, H, :change)
    k = try Juango.parse_pk(H, string(hid)) catch; nothing end
    h = k === nothing ? nothing : first(filter(Juango.history(obj); history_id = k))
    h === nothing && throw(Http404("No such record of this object"))
    change_url = reverse_url("admin:change"; app = ma.app, model = ma.slug, id = admin_pk(obj))
    if req.method == "POST"
        o = Juango.with_history_user(req.user) do
            Juango.revert!(h; reason = gettext("Reverted from the admin."))
        end
        log_action!(req.user, o, CHANGE, "Reverted to the version of " * string(h.history_date) * ".")
        message!(req, :success, interpolate(gettext("The %(model)s “%(object)s” was reverted successfully."),
                                            Dict("model" => opts(ma)["verbose_name"], "object" => object_display(o))))
        return HttpResponseRedirect(change_url)
    end
    old = Juango.history_instance(h)
    T = Juango.history_source(typeof(h))
    fields = [(label(f), getproperty(old, f.name)) for f in Juango.all_fields(T)
              if f.editable && !Juango.is_auto_field(f) && !(f.name in Juango.HISTORY_EXCLUDED[T])]
    ctx = base_context(req, interpolate(gettext("Revert %(object)s"), Dict("object" => obj)))
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "object" => obj, "object_display" => object_display(obj),
                                 "record" => h, "fields" => fields, "change_url" => change_url,
                                 "history_url" => reverse_url("admin:history"; app = ma.app, model = ma.slug, id = admin_pk(obj))))
    render(req, "admin/history_revert.html", ctx)
end

"""
The autocomplete widgets' JSON search (Django's AutocompleteJsonView): `?app_label=&model_name=&field_name=`
name the relation being filled (a foreign key or many-to-many field of any model), `term` the search, `page`
the page of 20. The related model's admin searches its queryset (its `get_search_results`, else its
`search_fields` as the change list's, `^`/`=`/`@` included), narrowed by the field's `limit_choices_to`;
each result is `{"id": <the field's to_field value>, "text": string(obj)}`, with
`"pagination": {"more": <another page>}`. A malformed request, a relation to a model not in this admin, a
`to_field` the admin doesn't allow, or a user without view or change permission on the related model is
refused (403); a related admin without search fields is a 404.
"""
function autocomplete_view(req::Request)
    term = get(req.GET, "term", "")
    app, mname, fname = get(req.GET, "app_label", nothing), get(req.GET, "model_name", nothing), get(req.GET, "field_name", nothing)
    (app === nothing || mname === nothing || fname === nothing) && throw(Juango.PermissionDenied())
    S = try
        Juango.get_model(app * "." * mname)
    catch e
        e isa Juango.ImproperlyConfigured || rethrow()
        throw(Juango.PermissionDenied())
    end
    smeta = modelmeta(S)
    sf = Juango.findfield(smeta, Symbol(fname))
    sf === nothing && (sf = findfirst_m2m(smeta, Symbol(fname)))
    (sf === nothing || !(sf.kind in (:fk, :o2o, :m2m))) && throw(Juango.PermissionDenied())
    R = related_model(sf)
    rma = get(current_site().registry, admin_key(R), nothing)
    rma === nothing && throw(Juango.PermissionDenied())
    isempty(search_fields(rma, req)) && throw(Http404("$(admin_label(rma)) must have search_fields for the autocomplete_view."))
    to_field = related_to_field(sf)
    to_field_allowed(rma, string(to_field)) || throw(Juango.PermissionDenied())
    can_view(req, rma) || throw(Juango.PermissionDenied())
    qs = admin_queryset(rma, req)
    l = limit_choices_of(sf)
    if l !== nothing
        l isa Function && (l = l())
        qs = l isa Q ? filter(qs, l) : filter(qs; (Symbol(k) => v for (k, v) in pairs(l))...)
    end
    gsr = option(rma, :get_search_results)
    qs, dups = gsr === nothing ? search_results(rma.model, qs, search_fields(rma, req), term) : gsr(req, qs, term)
    dups && (qs = distinct(qs))
    page = tryparse(Int, get(req.GET, "page", "1"))
    (page === nothing || page < 1) && throw(Http404("Invalid page."))
    per = AUTOCOMPLETE_PAGE_SIZE
    objs = collect(qs[(page - 1) * per + 1:page * per + 1])
    page > 1 && isempty(objs) && throw(Http404("Invalid page."))
    more = length(objs) > per
    more && pop!(objs)
    Dict("results" => [Dict("id" => popup_value(o, to_field), "text" => string(o)) for o in objs],
         "pagination" => Dict("more" => more))
end
"The results on a page of the autocomplete search (Django's AutocompleteJsonView.paginate_by)."
const AUTOCOMPLETE_PAGE_SIZE = 20

"""
A view of `site`: runs with the site as the current one (its registry, titles, and `admin:` URL
names resolving to its namespace) and, unless `public`, only for users the site admits.
"""
function site_view(st::AdminSite, view; public = false)
    # (the site's has_permission as it is at the request: otp_admin! may set it after the URLs were made)
    staff = staff_member_required(view)
    checked = public ? view :
        function (req; kw...)
            st.has_permission === nothing && return staff(req; kw...)
            (Juango.is_authenticated(req.user) && Juango.user_is_active(req.user) && st.has_permission(req)) ||
                return Juango.redirect_to_login(req, reverse_url("admin:login"))
            view(req; kw...)
        end
    # the admin checks logins itself, so LoginRequiredMiddleware leaves its views alone (as Django's)
    # admin pages aren't cached (Django's admin_view is never_cache)
    nc = Juango.never_cache(function (req; kw...)
        try
            checked(req; kw...)
        catch e
            e isa AdminRedirect || rethrow()
            e.response
        end
    end)
    Juango.login_not_required(function (req; kw...)
        Base.ScopedValues.with(CURRENT_SITE => st, Juango.CURRENT_APP => ("admin" => st.name)) do
            nc(req; kw...)
        end
    end)
end

# --- import and export (Admin.register!(T; import_export = true, a ModelResource or several)) ---

"The ModelAdmin's import/export resources (several: the pages offer a choice)."
function import_export_resources(ma)
    r = option(ma, :import_export)
    r === nothing && return Any[]
    r isa AbstractVector ? collect(Any, r) : Any[r]
end
function import_export_resource(ma, req = nothing)
    rs = import_export_resources(ma)
    isempty(rs) && throw(Http404("$(ma.slug) has no import or export"))
    req === nothing && return rs[1]
    k = something(tryparse(Int, string(get(req.method == "POST" ? req.POST : req.GET, "resource", "1"))), 1)
    1 <= k <= length(rs) || throw(Juango.BadRequest("no such resource"))
    rs[k]
end
resource_choices(rs) = [Dict{String,Any}("index" => i, "name" => Juango.resource_name(r)) for (i, r) in enumerate(rs)]

"""
Whether the user may import: with the IMPORT_EXPORT_IMPORT_PERMISSION_CODE setting (`"import"`), the permission
`<app>.<code>_<model>`; else the add and change permissions.
"""
function can_import(req, ma)
    isempty(import_export_resources(ma)) && return false
    code = get(Juango.settings, :IMPORT_EXPORT_IMPORT_PERMISSION_CODE, nothing)
    code === nothing ? can(req, ma, :add) && can(req, ma, :change) : Juango.has_perm(req.user, Juango.perm_name(ma.model, Symbol(code)))
end
"Whether the user may export: with IMPORT_EXPORT_EXPORT_PERMISSION_CODE, that permission; else the view permission."
function can_export(req, ma)
    isempty(import_export_resources(ma)) && return false
    code = get(Juango.settings, :IMPORT_EXPORT_EXPORT_PERMISSION_CODE, nothing)
    code === nothing ? can_view(req, ma) : Juango.has_perm(req.user, Juango.perm_name(ma.model, Symbol(code)))
end
ie_setting(k) = get(Juango.settings, k, false) === true

"""
Download the model's rows (`?format=csv|xlsx|...`, with `fields` the columns chosen, `resource` the resource and
`ids` the objects an export action chose), or a page to choose the format, the resource and the columns.
IMPORT_EXPORT_SKIP_ADMIN_EXPORT_UI downloads at once in the first format.
"""
function export_view(req::Request; app, model)
    ma = get_admin(app, model)
    isempty(import_export_resources(ma)) && throw(Http404("$(ma.slug) has no import or export"))
    can_export(req, ma) || throw(PermissionDenied())
    r = import_export_resource(ma, req)
    formats = Juango.export_formats()
    qs = admin_queryset(ma, req)
    ids = get(req.GET, "ids", nothing)
    ids === nothing || (qs = filter(qs; pk__in = [Juango.parse_pk(ma.model, strip(s)) for s in split(string(ids), ',') if !isempty(strip(s))]))
    fmt = get(req.GET, "format", nothing)
    fmt === nothing && ie_setting(:IMPORT_EXPORT_SKIP_ADMIN_EXPORT_UI) && (fmt = string(formats[1]))
    if fmt !== nothing
        Juango.format_symbol(fmt) in formats || throw(Juango.BadRequest("format is one of " * join(formats, ", ")))
        chosen = Juango.getlist(req.GET, "fields")
        fields = isempty(chosen) ? nothing : [n for n in r.fields if Juango.header_of(r, n) in chosen || string(n) in chosen]
        return Juango.export_download(r, qs; format = Juango.format_symbol(fmt), fields = fields)
    end
    m = modelmeta(ma.model)
    rs = import_export_resources(ma)
    ctx = base_context(req, interpolate(gettext("Export %(name)s"), Dict("name" => m.verbose_name_plural)))
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "formats" => string.(formats), "count" => count(qs),
                                 "resources" => length(rs) > 1 ? resource_choices(rs) : Any[],
                                 "resource_index" => findfirst(x -> x === r, rs), "ids" => ids,
                                 "fields" => [Dict{String,Any}("name" => string(n), "header" => Juango.header_of(r, n)) for n in r.fields]))
    render(req, "admin/export.html", ctx)
end

"""
The change list's "Export selected" action (django-import-export's ExportActionMixin, `Admin.register!(T;
export_action = true)`): the export page for the chosen objects, or with IMPORT_EXPORT_SKIP_ADMIN_ACTION_EXPORT_UI
their download in the first format.
"""
function export_admin_action(ma, req, qs)
    can_export(req, ma) || throw(PermissionDenied())
    if ie_setting(:IMPORT_EXPORT_SKIP_ADMIN_ACTION_EXPORT_UI)
        return Juango.export_download(import_export_resource(ma), qs; format = Juango.export_formats()[1])
    end
    ids = join([Juango.pk_string(o) for o in qs], ",")
    HttpResponseRedirect(reverse_url("admin:export"; app = ma.app, model = ma.slug) * "?ids=" * Juango.py_quote(ids, ","))
end

import_result_context(res) = Dict{String,Any}("errors" => res.errors, "ignored_columns" => res.ignored_columns,
                                               "totals" => Dict{String,Any}(string(k) => v for (k, v) in res.totals))
import_rows_context(res) = [Dict{String,Any}("number" => x.number, "kind" => string(x.kind), "object" => x.object_repr,
                                              "diff" => [Dict("field" => d[1], "old" => d[2] === nothing ? "" : string(d[2]),
                                                              "new" => d[3] === nothing ? "" : string(d[3])) for d in x.diff],
                                              "errors" => [Dict("field" => k, "messages" => v) for (k, v) in x.errors])
                            for x in res.rows]

"A LogEntry for each row an import kept (django-import-export's, unless IMPORT_EXPORT_SKIP_ADMIN_LOG)."
function log_import!(req, ma, res)
    ie_setting(:IMPORT_EXPORT_SKIP_ADMIN_LOG) && return
    ct = get_for_model(ma.model)
    u = req.user isa Juango.AbstractUser ? req.user : nothing
    for x in res.rows
        x.kind in (:new, :update, :delete) && x.object_id !== nothing || continue
        flag = x.kind === :new ? ADDITION : x.kind === :delete ? DELETION : CHANGE
        create(LogEntry; user = u, content_type = ct, object_id = string(x.object_id), object_repr = first(x.object_repr, 200),
               action_flag = flag, change_message = x.kind === :new ? "Added." : x.kind === :delete ? "Deleted." : "Changed through import.")
    end
end

function finish_import!(req, ma, res)
    log_import!(req, ma, res)
    t = res.totals
    message!(req, :success, interpolate(gettext("Import finished: %(new)d new, %(update)d updated, %(delete)d deleted, %(skip)d unchanged."),
                                        Dict("new" => get(t, :new, 0), "update" => get(t, :update, 0), "delete" => get(t, :delete, 0),
                                             "skip" => get(t, :skip, 0))))
    Juango.HttpResponseRedirect(changelist_url(ma, req))
end

"""
Upload a file (the formats IMPORT_EXPORT_IMPORT_FORMATS allows): a dry run shows what would change, row by row,
and the errors; confirming imports it (in one transaction). IMPORT_EXPORT_SKIP_ADMIN_CONFIRM imports at once.
Needs the add and change permissions (or IMPORT_EXPORT_IMPORT_PERMISSION_CODE's).
"""
function import_view(req::Request; app, model)
    ma = get_admin(app, model)
    isempty(import_export_resources(ma)) && throw(Http404("$(ma.slug) has no import or export"))
    can_import(req, ma) || throw(PermissionDenied())
    r = import_export_resource(ma, req)
    rs = import_export_resources(ma)
    formats = Juango.import_formats()
    m = modelmeta(ma.model)
    ctx = base_context(req, interpolate(gettext("Import %(name)s"), Dict("name" => m.verbose_name_plural)))
    merge!(ctx, Dict{String,Any}("opts" => opts(ma), "fields" => [Juango.header_of(r, n) for n in r.fields if !Juango.readonly_column(r, n)],
                                 "id_fields" => [Juango.header_of(r, n) for n in r.import_id_fields],
                                 "formats" => [uppercase(string(f)) for f in formats], "accept" => join(["." * string(f) for f in formats], ","),
                                 "resources" => length(rs) > 1 ? resource_choices(rs) : Any[], "resource_index" => findfirst(x -> x === r, rs)))
    if req.method == "POST"
        if haskey(req.POST, "confirm")
            token = string(req.POST["confirm"])
            info = occursin(r"^[0-9a-f]{32}$", token) ? get(req.session, "juango_import_" * token, nothing) : nothing
            info === nothing && throw(Juango.BadRequest("This import has expired; upload the file again."))
            path, fmt = string(info["path"]), Symbol(info["format"])
            res = Juango.import_data(r, read(path); format = fmt, dry_run = false)
            rm(path; force = true)
            delete!(req.session, "juango_import_" * token)
            Juango.has_errors(res) || return finish_import!(req, ma, res)
            ctx["result"] = import_result_context(res); ctx["rows"] = import_rows_context(res)
        else
            ups = Juango.getlist(req.FILES, "import_file")
            up = isempty(ups) ? nothing : first(ups)
            if up === nothing
                ctx["upload_error"] = gettext("Choose a file to import.")
            else
                fmt = Juango.format_of(up.name)
                if fmt === nothing || !(fmt in formats)
                    ctx["upload_error"] = interpolate(gettext("Upload a file of one of these formats: %(formats)s."),
                                                      Dict("formats" => join(ctx["formats"], ", ")))
                else
                    data = read(up)
                    skip_confirm = ie_setting(:IMPORT_EXPORT_SKIP_ADMIN_CONFIRM)
                    res = try
                        Juango.import_data(r, data; format = fmt, dry_run = !skip_confirm)
                    catch e
                        ctx["upload_error"] = gettext("The file couldn't be read: ") * sprint(showerror, e)
                        nothing
                    end
                    if res !== nothing
                        skip_confirm && !Juango.has_errors(res) && return finish_import!(req, ma, res)
                        ctx["result"] = import_result_context(res); ctx["rows"] = import_rows_context(res)
                        if !Juango.has_errors(res)
                            token = bytes2hex(rand(Juango.SECURE_RNG, UInt8, 16))
                            path = joinpath(tempdir(), "juango-import-" * token)
                            write(path, data)
                            req.session["juango_import_" * token] = Dict("path" => path, "format" => string(fmt))
                            ctx["token"] = token
                        end
                    end
                end
            end
        end
    end
    render(req, "admin/import.html", ctx)
end

"""
    Admin.urls(site = Admin.site)

URL patterns for an admin site, namespaced by its name: `path("admin/", Admin.urls())`.
A ModelAdmin's `urls = [path("<str:id>/publish/", publish; name = "post_publish")]` are added
under the model's URL (`admin/post/3/publish/`), and the site's own `urls` at its root; both
go through the site's login and permission checks.
"""
function urls(st::AdminSite = site)
    any(x -> x === st, CHECKED_SITES) || push!(CHECKED_SITES, st)
    Juango.require_app("admin", "Admin.urls()")
    st === site && sync_user_admin!()
    s(v) = site_view(st, v)
    wrap(p) = Juango.wrap_view(p, s)
    # (a ModelAdmin's get_urls: its patterns in place of the generic ones for the model; the pages it names are reversed to them)
    for k in collect(keys(URL_OVERRIDES))
        k[1] == st.name && delete!(URL_OVERRIDES, k)
    end
    custom = Any[]
    for ma in values(st.registry)
        gu = option(ma, :get_urls)
        own = gu === nothing ? Any[] : collect(Any, gu(ma))
        for p in own
            p isa Juango.URLPattern && p.name !== nothing || continue
            m = match(r"^(.+)_(changelist|add|change|delete|history)$", p.name)
            m !== nothing && m[1] == ma.app * "_" * ma.slug && (URL_OVERRIDES[(st.name, ma.app, ma.slug, String(m[2]))] = true)
        end
        pats = vcat(ma.extra_urls, own)
        isempty(pats) || push!(custom, path(ma.app * "/" * ma.slug * "/", include_urls([wrap(p) for p in pats])))
    end
    SITES[st.name] = st             # (Django's per-model URL names resolve through django_url_name)
    include_urls(vcat(Any[
        path("", s(site_page(:index, index)); name = "index"),
        path("login/", site_view(st, site_page(:login, admin_login); public = true); name = "login"),
        path("logout/", site_view(st, site_page(:logout, admin_logout); public = true); name = "logout"),
        path("password_change/", s(site_page(:password_change, admin_password_change)); name = "password_change"),
        path("password_change/done/", s(site_page(:password_change_done, admin_password_change_done)); name = "password_change_done"),
        path("autocomplete/", s(autocomplete_view); name = "autocomplete"),
        path("r/<path:content_type_id>/<path:object_id>/", s(view_on_site_view); name = "view_on_site")],     # (any ids, as Django's)
        Any[wrap(p) for p in st.extra_urls], custom, Any[
        path("<slug:app>/", s(site_page(:app_index, app_index)); name = "app_list"),
        path("<slug:app>/<slug:model>/", s(changelist); name = "changelist"),
        path("<slug:app>/<slug:model>/add/", s(add_view); name = "add"),
        path("<slug:app>/<slug:model>/import/", s(import_view); name = "import"),
        path("<slug:app>/<slug:model>/export/", s(export_view); name = "export"),
        path("<slug:app>/<slug:model>/<str:id>/change/", s(change_view); name = "change"),
        path("<slug:app>/<slug:model>/<str:id>/delete/", s(delete_view); name = "delete"),
        path("<slug:app>/<slug:model>/<str:id>/history/", s(history_view); name = "history"),
        path("<slug:app>/<slug:model>/<str:id>/history/<str:hid>/revert/", s(history_revert_view); name = "history_revert"),
        # (a user's password, set by another; admin:password_change is the site's own page for yours, as Django's)
        path("<slug:app>/<slug:model>/<str:id>/password/", s(password_change_view); name = "user_password_change"),
        path("<slug:app>/<slug:model>/<str:id>/", s(object_redirect)),
    ],
    # (last: any other URL, behind the site's login, as Django's final_catch_all_view)
    st.final_catch_all_view ? Any[path("<path:url>", Juango.no_append_slash(s(catch_all_view)))] : Any[]); namespace = st.name, app_name = "admin")
end

"""
Any other URL under an admin site (Django's `AdminSite.catch_all_view`, with `final_catch_all_view`): behind the
site's login like its pages, so a visitor is sent to log in whatever the URL; for staff a 404, or with
`APPEND_SLASH` a redirect to the URL with a slash when that is one of the site's.
"""
function catch_all_view(req::Request; url)
    if settings.APPEND_SLASH && !endswith(url, "/")
        m = Juango.resolve(req.path_info * "/", something(req.urlconf, Juango.current_urlconf()))
        if m !== nothing && !haskey(Juango.NO_APPEND_SLASH, m.view)
            return Juango.HttpResponsePermanentRedirect(Juango.redirect_path(req.path * "/") * (isempty(req.query_string) ? "" : "?" * req.query_string))
        end
    end
    throw(Http404("The requested admin page does not exist."))
end


"Admin sites by name, once their URLs are built."
const SITES = Dict{String,AdminSite}()

"""
    Admin.get_urls(ma) -> URL patterns

A model's admin URLs (Django's `ModelAdmin.get_urls`), relative to `<app>/<model>/` and named as Django's:
`<app>_<model>_changelist`, `_add`, `_history`, `_delete`, `_change`, and the object's own URL that redirects to its
change page. A ModelAdmin's `get_urls = ma -> urls` option gives the model's URLs instead; it may start from these,
to move a page:

    Admin.register!(Action; get_urls = ma -> vcat(Any[path("!add/", req -> Admin.add_view(req, ma); name = "project_action_add")],
                                                  filter(p -> p.name != "project_action_add", Admin.get_urls(ma))))
"""
function get_urls(ma::ModelAdmin)
    app, m = ma.app, ma.slug
    v(f) = (req; kw...) -> f(req; app = app, model = m, kw...)
    pre = app * "_" * m * "_"
    Any[path("", v(changelist); name = pre * "changelist"),
        path("add/", v(add_view); name = pre * "add"),
        path("<str:id>/history/", v(history_view); name = pre * "history"),
        path("<str:id>/delete/", v(delete_view); name = pre * "delete"),
        path("<str:id>/change/", v(change_view); name = pre * "change"),
        path("<str:id>/", v(object_redirect))]
end
"The pages a ModelAdmin's `get_urls` names, per site: `(site, app, model, page)`."
const URL_OVERRIDES = Dict{NTuple{4,String},Bool}()
"""
`reverse_url("admin:add"; app, model)` (and `changelist`, `change`, `delete`, `history`) for a model whose `get_urls`
names that page: its own pattern's name, `admin:<app>_<model>_add`, with the object's id as the argument.
"""
function admin_url_override(name, args, kw)
    isempty(URL_OVERRIDES) && return nothing
    i = findlast(':', name)
    i === nothing && return nothing
    page = name[nextind(name, i):end]
    page in ("changelist", "add", "change", "delete", "history") || return nothing
    a = findfirst(p -> p.first === :app, kw); mo = findfirst(p -> p.first === :model, kw)
    (a === nothing || mo === nothing) && return nothing
    ns = name[1:prevind(name, i)]
    cur = Juango.CURRENT_APP[]
    sitename = ns == "admin" ? (cur !== nothing && cur.first == "admin" ? cur.second : "admin") : ns
    app, model = string(kw[a].second), string(kw[mo].second)
    haskey(URL_OVERRIDES, (sitename, app, model, page)) || return nothing
    idk = findfirst(p -> p.first in (:id, :object_id), kw)
    (ns * ":" * app * "_" * model * "_" * page, idk === nothing ? Any[] : Any[kw[idk].second], Pair{Symbol,Any}[])
end
push!(Juango.REVERSE_REWRITES, admin_url_override)

"""
Django's per-model URL names (`admin:<app>_<model>_changelist`, `_add`, `_change`, `_delete`,
`_history`) as the generic ones with `app`, `model` and `id` (from `object_id` or the first
argument): a reverse fallback, so they work for models registered after the URLs were built.
"""
function django_url_name(name, args, kw)
    i = findlast(':', name)
    i === nothing && return nothing
    st = get(SITES, name[1:prevind(name, i)], nothing)
    st === nothing && return nothing
    m = match(r"^(.+)_(changelist|add|change|delete|history)$", name[nextind(name, i):end])
    m === nothing && return nothing
    for ma in values(st.registry)
        ma.app * "_" * ma.slug == m[1] || continue
        target = name[1:i] * m[2]
        m[2] in ("changelist", "add") && return (target, (), (app = ma.app, model = ma.slug))
        id = !isempty(args) ? args[1] : haskey(kw, :object_id) ? kw[:object_id] : haskey(kw, :id) ? kw[:id] : nothing
        id === nothing && return nothing
        return (target, (), (app = ma.app, model = ma.slug, id = string(id)))
    end
    nothing
end
push!(Juango.REVERSE_FALLBACKS, django_url_name)

# --- system checks (Django's admin.E0xx-E2xx) -------------------------------------------------------------------

"Admin sites whose URLs are mounted (`Admin.urls(site)`): the ones `manage.jl check` checks, as Django's all_sites."
const CHECKED_SITES = AdminSite[]
"Every admin site a model was registered on (a ModelAdmin's own site, for autocomplete_fields' check)."
const ALL_SITES = AdminSite[]

admin_field(T, name) = (i = findfirst(f -> f.name === Symbol(name), Juango.all_fields(T)); i !== nothing ? Juango.all_fields(T)[i] :
                       (j = findfirst(f -> f.name === Symbol(name), Juango.many_to_many(T)); j === nothing ? nothing : Juango.many_to_many(T)[j]))
admin_label(ma::ModelAdmin) = "<ModelAdmin $(admin_key(ma.model))>"
model_label(T) = modelmeta(T).app * "." * string(nameof(T))
missing_field(ma, option, field, T = ma.model) =
    "The value of '$option' refers to '$field', which is not a field of '$(model_label(T))'."
dups(xs) = !allunique(xs)
"The values `xs` has more than once, in the order they first appear (Django's Counter of them)."
duplicated(xs) = [x for x in unique(xs) if count(==(x), xs) > 1]
remove_dups_hint(xs) = "Remove duplicates of " * join(["'$x'" for x in xs], ", ") * "."
"Whether an instance of `T` answers `obj.n`: a field, a relation, a property, or a computed attribute (`Juango.tattr(::T, ::Val{:n})`)."
function model_attr(@nospecialize(T), n)
    s = Symbol(n)
    s in Juango.property_set(T) && return true
    which(Juango.tattr, Tuple{T,Val{s}}) !== which(Juango.tattr, Tuple{Model,Val})
end
"E035: the read-only names that aren't a field or an attribute of `T` (an admin's or an inline's)."
function readonly_errors!(err, names, T, who)
    for (i, n) in enumerate(names)
        admin_field(T, n) === nothing && related_column_field(T, n) === nothing && !model_attr(T, n) &&
            err("The value of 'readonly_fields[$(i-1)]' refers to '$n', which is not a callable, an attribute of '$who', or an attribute of '$(model_label(T))'.", "admin.E035")
    end
end

"""
    Admin.check_admin(ma) -> Vector{CheckMessage}

The problems in a ModelAdmin's options, with Django's ids and messages (admin.E002 ...): names that
aren't fields of the model, or the wrong kind of field for the option, duplicates, conflicting options.
`manage.jl check` runs it for every model of every mounted admin site.
"""
Base.@nospecializeinfer function check_admin(ma::ModelAdmin)
    T = ma.model
    out = Juango.CheckMessage[]
    err(msg, id; hint = nothing) = push!(out, Juango.CheckMessage(:error, admin_label(ma) * ": " * msg; id = id, hint = hint))
    # raw_id_fields (E002, E003)
    for (i, n) in enumerate(ma.raw_id_fields)
        f = admin_field(T, n)
        f === nothing ? err(missing_field(ma, "raw_id_fields[$(i-1)]", n), "admin.E002") :
        f.kind in (:fk, :o2o, :m2m) || err("The value of 'raw_id_fields[$(i-1)]' must be a foreign key or a many-to-many field.", "admin.E003")
    end
    # fields and fieldsets (E005, E006, E012, E013)
    ma.fields !== nothing && !isempty(ma.fieldsets) && err("Both 'fieldsets' and 'fields' are specified.", "admin.E005")
    ma.fields !== nothing && dups(ma.fields) &&
        err("The value of 'fields' contains duplicate field(s).", "admin.E006"; hint = remove_dups_hint(duplicated(ma.fields)))
    seen = Symbol[]
    for (i, fs) in enumerate(ma.fieldsets)
        names = fieldset_fields(fs)
        # (as Django's: the fields seen so far more than once, that this fieldset has)
        append!(seen, names)
        d = [n for n in duplicated(seen) if n in names]
        isempty(d) || err("There are duplicate field(s) in 'fieldsets[$(i-1)][1]'.", "admin.E012"; hint = remove_dups_hint(d))
    end
    m2m_through(n) = (f = findfirst_m2m(modelmeta(T), Symbol(n)); f !== nothing && f.through !== nothing && !(Juango.through_model(f) <: Juango.AutoThrough))
    for (label, names) in vcat(ma.fields === nothing ? Pair{String,Vector{Symbol}}[] : ["fields" => ma.fields],
                               ["fieldsets[$(i-1)][1][\"fields\"]" => fieldset_fields(fs) for (i, fs) in enumerate(ma.fieldsets)])
        for n in names
            m2m_through(n) && err("The value of '$label' cannot include the ManyToManyField '$n', because that field manually specifies a relationship model.", "admin.E013")
        end
    end
    dups(ma.exclude) && err("The value of 'exclude' contains duplicate field(s).", "admin.E015"; hint = remove_dups_hint(duplicated(ma.exclude)))
    # filter_horizontal / filter_vertical (E019, E020, E013)
    for opt in (:filter_vertical, :filter_horizontal), (i, n) in enumerate(option(ma, opt, Symbol[]))
        f = admin_field(T, n)
        f === nothing ? err(missing_field(ma, "$opt[$(i-1)]", n), "admin.E019") :
        f.kind === :m2m || err("The value of '$opt[$(i-1)]' must be a many-to-many field.", "admin.E020")
    end
    # radio_fields (E022, E023)
    for n in option(ma, :radio_fields, Symbol[])
        f = admin_field(T, n)
        f === nothing ? err(missing_field(ma, "radio_fields", n), "admin.E022") :
        (f.kind in (:fk, :o2o) || f.choices !== nothing) ||
            err("The value of 'radio_fields' refers to '$n', which is not an instance of ForeignKey, and does not have a 'choices' definition.", "admin.E023")
    end
    # prepopulated_fields (E027, E028, E030)
    for (k, vs) in ma.prepopulated_fields
        f = admin_field(T, k)
        if f === nothing
            err(missing_field(ma, "prepopulated_fields", k), "admin.E027")
        elseif f.kind in (:datetime, :fk, :o2o, :m2m)
            err("The value of 'prepopulated_fields' refers to '$k', which must not be a DateTimeField, a ForeignKey, a OneToOneField, or a ManyToManyField.", "admin.E028")
        end
        for (i, v) in enumerate(vs)
            admin_field(T, v) === nothing && err(missing_field(ma, "prepopulated_fields[\"$k\"][$(i-1)]", v), "admin.E030")
        end
    end
    # ordering (E032, E033)
    ords = [x for x in ma.ordering if x isa AbstractString]
    "?" in ords && length(ma.ordering) > 1 &&
        err("The value of 'ordering' has the random ordering marker '?', but contains other fields as well.", "admin.E032")
    for (i, o) in enumerate(ords)
        o == "?" && continue
        n = lstrip(o, '-')
        (n in ("pk", "id") || occursin("__", n) || admin_field(T, n) !== nothing) || err(missing_field(ma, "ordering[$(i-1)]", n), "admin.E033")
    end
    # autocomplete_fields (E037, E038, E039, E040)
    sites = vcat(CHECKED_SITES, [site], ALL_SITES)
    i = findfirst(x -> any(y -> y === ma, values(x.registry)), sites)
    st = i === nothing ? site : sites[i]
    for (i, n) in enumerate(ma.autocomplete_fields)
        f = admin_field(T, n)
        if f === nothing
            err(missing_field(ma, "autocomplete_fields[$(i-1)]", n), "admin.E037")
        elseif !(f.kind in (:fk, :o2o, :m2m))
            err("The value of 'autocomplete_fields[$(i-1)]' must be a foreign key or a many-to-many field.", "admin.E038")
        else
            R = related_model(f)
            rma = get(st.registry, admin_key(R), nothing)
            if rma === nothing
                err("An admin for model \"$(nameof(R))\" has to be registered to be referenced by $(admin_label(ma)).autocomplete_fields.", "admin.E039")
            elseif isempty(rma.search_fields) && rma.get_search_fields === nothing
                err("$(admin_label(rma)) must define \"search_fields\", because it's referenced by $(admin_label(ma)).autocomplete_fields.", "admin.E040")
            end
        end
    end
    # view_on_site (E025): a function or a boolean
    vos = option(ma, :view_on_site, true)
    vos isa Bool || vos isa Function ||
        err("The value of 'view_on_site' must be a callable or a boolean value.", "admin.E025")
    # delete_confirmation_max_display (E041)
    md = option(ma, :delete_confirmation_max_display)
    md === nothing || (md isa Integer && !(md isa Bool) && md >= 0) ||
        err("The value of 'delete_confirmation_max_display' must be a non-negative integer or None.", "admin.E041")
    # readonly_fields (E035)
    readonly_errors!(err, ma.readonly_fields, T, "ModelAdmin")
    # list_display (E108, E109), list_display_links (E111)
    for (i, c) in enumerate(ma.list_display)
        c isa Union{Symbol,AbstractString} || continue
        f = admin_field(T, c)
        f !== nothing && f.kind === :m2m &&
            err("The value of 'list_display[$(i-1)]' must not be a many-to-many field or a reverse foreign key.", "admin.E109")
        # (not with a `queryset` option: its annotations are names too, which only a query would show)
        f === nothing && Symbol(c) !== :__str__ && ma.queryset === nothing && related_column_field(T, c) === nothing && !model_attr(T, c) &&
            err("The value of 'list_display[$(i-1)]' refers to '$c', which is not a callable or attribute of 'ModelAdmin', or an attribute, method, or field on '$(model_label(T))'.", "admin.E108")
    end
    links = option(ma, :list_display_links)
    if links !== nothing
        names = [x isa Union{Symbol,AbstractString} ? Symbol(x) : x for x in ma.list_display]
        for (i, l) in enumerate(links)
            (l isa Union{Symbol,AbstractString} ? Symbol(l) : l) in names ||
                err("The value of 'list_display_links[$(i-1)]' refers to '$l', which is not defined in 'list_display'.", "admin.E111")
        end
    end
    # list_filter (E116)
    for (i, e) in enumerate(ma.list_filter)
        e isa ListFilter && continue
        name = string(e isa Pair ? e.first : e)
        filter_field(T, name) === nothing &&
            err("The value of 'list_filter[$(i-1)]' refers to '$name', which does not refer to a Field.", "admin.E116")
    end
    # list_editable (E121-E125)
    ld = [x isa Union{Symbol,AbstractString} ? Symbol(x) : nothing for x in ma.list_display]
    for (i, n) in enumerate(ma.list_editable)
        f = admin_field(T, n)
        label = "list_editable[$(i-1)]"
        if f === nothing && Symbol(n) === :id && !Juango.is_composite(T)      # (the automatic key: a field, not an editable one)
            err("The value of '$label' refers to 'id', which is not editable through the admin.", "admin.E125")
        elseif f === nothing
            err(missing_field(ma, label, n), "admin.E121")
        elseif !(n in ld)
            err("The value of '$label' refers to '$n', which is not contained in 'list_display'.", "admin.E122")
        elseif links !== nothing && n in [Symbol(x) for x in links if x isa Union{Symbol,AbstractString}]
            err("The value of '$label' cannot be in both 'list_editable' and 'list_display_links'.", "admin.E123")
        elseif links === nothing && !isempty(ld) && ld[1] === n
            err("The value of '$label' refers to the first field in 'list_display' ('$n'), which cannot be used unless 'list_display_links' is set.", "admin.E124")
        elseif !f.editable
            err("The value of '$label' refers to '$n', which is not editable through the admin.", "admin.E125")
        end
    end
    # date_hierarchy (E127, E128)
    if ma.date_hierarchy !== nothing
        f = admin_path_field(T, string(ma.date_hierarchy))
        f === nothing ? err("The value of 'date_hierarchy' refers to '$(ma.date_hierarchy)', which does not refer to a Field.", "admin.E127") :
        f.kind in (:date, :datetime) || err("The value of 'date_hierarchy' must be a DateField or DateTimeField.", "admin.E128")
    end
    # actions (E130)
    names = [a.name for a in base_actions(ma)]
    for n in unique(names)
        count(==(n), names) > 1 && err("__name__ attributes of actions defined in $(admin_label(ma)) must be unique. Name '$n' is not unique.", "admin.E130")
    end
    # inlines (E201, E202)
    for ia in ma.inlines
        iname = ia.style === :tabular ? "TabularInline" : "StackedInline"
        ilabel = "<$iname $(admin_key(ia.model))>"
        ierr(msg, id) = push!(out, Juango.CheckMessage(:error, ilabel * ": " * msg; id = id))
        readonly_errors!(ierr, inline_option(ia, :readonly_fields, Symbol[]), ia.model, iname)
        if (gen = inline_option(ia, :generic)) !== nothing            # (a generic inline: its content type field, as Django's GenericInlineModelAdminChecks)
            M = ia.model
            if isempty(Juango.generic_fks(M))
                ierr("'$(model_label(M))' has no GenericForeignKey.", "admin.E301"); continue
            elseif admin_field(M, gen[1]) === nothing
                ierr("'ct_field' references '$(gen[1])', which is not a field on '$(model_label(M))'.", "admin.E302"); continue
            elseif admin_field(M, gen[2]) === nothing
                ierr("'ct_fk_field' references '$(gen[2])', which is not a field on '$(model_label(M))'.", "admin.E303"); continue
            elseif !any(g -> Tuple(Symbol.(g.related)) == (Symbol(gen[1]), Symbol(gen[2])), Juango.generic_fks(M))
                ierr("'$(model_label(M))' has no GenericForeignKey using content type field '$(gen[1])' and object ID field '$(gen[2])'.", "admin.E304"); continue
            end
            try
                Juango.generic_inlineformset_factory(ia.model; ct_field = gen[1], fk_field = gen[2])
            catch e
                e isa ArgumentError || rethrow()
                push!(out, Juango.CheckMessage(:error, ilabel * ": " * e.msg; id = "admin.E304"))
            end
            continue
        end
        try
            Juango.inlineformset_factory(T, ia.model; fk = ia.fk, fields = ia.fields)      # (Django's messages for a missing or ambiguous key)
            fk = only(f for f in Juango.all_fields(ia.model) if f.kind === :fk && T in Juango.lineage(related_model(f)) &&
                                                               (ia.fk === nothing || f.name === ia.fk))
            fk.name in inline_option(ia, :exclude, Symbol[]) &&
                push!(out, Juango.CheckMessage(:error, ilabel * ": Cannot exclude the field '$(fk.name)', because it is the foreign key to the parent model '$(model_label(T))'."; id = "admin.E201"))
        catch e
            e isa ArgumentError || rethrow()
            push!(out, Juango.CheckMessage(:error, ilabel * ": " * e.msg; id = "admin.E202"))
        end
    end
    out
end

"The field a `field__path` through relations ends at, or `nothing`."
function admin_path_field(T, p::AbstractString)
    M, f = T, nothing
    for part in split(p, "__")
        M === nothing && return nothing
        f = admin_field(M, part)
        f === nothing && return nothing
        M = f.kind in (:fk, :o2o, :m2m) ? related_model(f) : nothing
    end
    f
end

"""
    Admin.check_dependencies() -> Vector{CheckMessage}

What the admin needs from the settings (Django's `admin.checks.check_dependencies`): the contenttypes, auth and
messages apps (admin.E401, E405, E406); Juango's template engine (E403), with `cp_auth` among its context processors
while `ModelBackend` authenticates (E402) and `cp_messages` (E404), as the admin's pages show `user` and `messages`;
`AuthenticationMiddleware` (E408), `SessionMiddleware` (E410) and, for the cookie message storages, `MessageMiddleware`
(E409). (Django's W411, `request` for the navigation sidebar: Juango's admin has no sidebar that needs it.)
"""
function check_dependencies()
    out = Juango.CheckMessage[]
    err(msg, id; hint = nothing) = push!(out, Juango.CheckMessage(:error, msg; id = id, hint = hint))
    for (app, id) in (("contenttypes", "admin.E401"), ("auth", "admin.E405"), ("messages", "admin.E406"))
        Juango.is_installed(app) || err("'juango.$app' must be in INSTALLED_APPS in order to use the admin application.", id)
    end
    i = findfirst(e -> e isa Juango.JuangoTemplates, Juango.template_engines())
    if i === nothing
        err("A 'Juango.JuangoTemplates' instance must be configured in TEMPLATES in order to use the admin application.", "admin.E403")
    else
        cps = something(Juango.template_engines()[i].context_processors, Juango.settings.CONTEXT_PROCESSORS)
        any(b -> b isa Juango.ModelBackend, get(Juango.settings, :AUTHENTICATION_BACKENDS, Any[Juango.ModelBackend()])) && !(Juango.cp_auth in cps) &&
            err("'cp_auth' must be enabled in the template engine's context processors (CONTEXT_PROCESSORS) if using the default auth backend in order to use the admin application.", "admin.E402")
        Juango.cp_messages in cps ||
            err("'cp_messages' must be enabled in the template engine's context processors (CONTEXT_PROCESSORS) in order to use the admin application.", "admin.E404")
    end
    mw = collect(Any, get(Juango.settings, :MIDDLEWARE, Any[]))
    Juango.AuthenticationMiddleware in mw ||
        err("'AuthenticationMiddleware' must be in MIDDLEWARE in order to use the admin application.", "admin.E408")
    Juango.storage_kind() === :session || Juango.MessageMiddleware in mw ||
        err("'MessageMiddleware' must be in MIDDLEWARE in order to use the admin application (MESSAGE_STORAGE = :$(Juango.storage_kind())).", "admin.E409")
    Juango.SessionMiddleware in mw ||
        err("'SessionMiddleware' must be in MIDDLEWARE in order to use the admin application.", "admin.E410";
            hint = "Insert 'SessionMiddleware' before 'AuthenticationMiddleware'.")
    out
end

"Every problem in the mounted admin sites' ModelAdmins (`manage.jl check`, tag `admin`)."
admin_check_issues() = reduce(vcat, (check_admin(ma) for st in unique(vcat([site], CHECKED_SITES)) for ma in values(st.registry)
                                       if Juango.in_checked_apps(ma.model));        # (check app_label: those apps' models' admins)
                              init = Juango.CheckMessage[])
Juango.register_check!(() -> Juango.is_installed("admin") ? vcat(check_dependencies(), admin_check_issues()) : Juango.CheckMessage[]; tags = [:admin])

push!(Juango.SETTINGS_CHANGED_HOOKS, user_admin_setting_hook)

end # module Admin
