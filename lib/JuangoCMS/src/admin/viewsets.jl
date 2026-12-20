# The generic model admin (Wagtail's ModelViewSet and the generic views of wagtail.admin.views.generic): a listing
# (searched, filtered, ordered, paginated), adding, editing, copying, deleting and inspecting the objects of any model,
# in the editor, with the optional features of the model's mixins (mixins.jl): revisions, drafts and publishing
# (scheduled too), locking and previews. Snippets (snippets.jl) are such viewsets.
#
#     vs = JuangoCMS.ModelViewSet(Person; name = "people", icon = "user", add_to_admin_menu = true,
#                                 list_display = ["name", "email"], search_fields = [:name], form_fields = [:name, :email])
#     JuangoCMS.register_viewset!(vs)          # cmsadmin:people:index, :add, :edit, ...; a sidebar item
#
# Its URLs are the editor's (under `cms_admin_urls()`), added when the viewset is registered, named
# `"cmsadmin:<name>:<view>"` (`viewset_url(vs, "edit", obj)`). A user needs the model's permissions (its
# `permission_policy`, a ModelPermissionPolicy by default): add, change, delete, view, and with the mixins publish,
# lock and unlock. (`ModelViewSet` isn't exported: JuangoREST exports a ModelViewSet of its own.)

"The patterns of the registered viewsets, mounted by `cms_admin_urls()` (shared, so registering one later adds its URLs)."
const VIEWSET_PATTERNS = Any[]
"The registered viewsets."
const VIEWSETS = Any[]

"""
    ModelViewSet(model; name, url_prefix, icon, menu_label, menu_name, menu_icon, menu_order, add_to_admin_menu,
                 list_display, list_filter, search_fields, ordering, list_per_page, form_fields, exclude_form_fields,
                 panels, edit_handler, copy_view_enabled, inspect_view_enabled, inspect_view_fields,
                 inspect_view_fields_exclude, permission_policy, queryset, list_export, export_headings, export_filename,
                 export_requires_post, filterset_class, sort_order_field, form_class, <view>_template_name, template_prefix,
                 add_to_settings_menu)

The admin of a model (Wagtail's ModelViewSet). `list_display`: the listing's columns, field names (a related field as
`"author__name"`), `"__str__"` (the object, the default with an "Updated" column), or `label => obj -> value`; the first
links to the edit view. `list_filter`: fields to filter by (a value of each: `?field=value`), or a Dict of field =>
lookups (`?field__contains=...`). `search_fields`: fields searched (`icontains`) by `?q=`. `ordering`: the listing's
order (default: the model's, else `-pk`). The form: `edit_handler` (a Panel), else `panels`, else `form_fields`, else
every editable field but `exclude_form_fields` (the model's `model_panels` before those two). `queryset`: `req -> qs`,
the objects the views see. `permission_policy`: the model's registered one by default (`permission_policy_for`).

The rest (viewset_features.jl): `list_filter`'s filters are a FilterSet's (labelled as django-filter labels them),
`filterset_class` filters of your own (`name => Filter` pairs, or `(data, queryset, request) -> FilterSet`).
`list_export`: the columns of the listing's CSV and XLSX downloads (`?export=csv`; a POST for snippets, with
`export_requires_post`), headed by `export_headings` or the fields' names, named `export_filename` (the table's name by
default). `sort_order_field`: a field keeping a custom order (an `Orderable`'s by default; `nothing` for none): the
listing sorted by it lets users who may change (publish, for a draft-state model) the objects drag them, and new objects go
last. `form_class`: `(model; for_update, data, files, instance, deferred, handler) -> form`, the form of the create
(`for_update = false`) and edit views. `index_template_name`, `index_results_template_name`, `create_template_name`,
`edit_template_name`, `delete_template_name`, `inspect_template_name`, `history_template_name` and `template_prefix`:
the views' templates (`viewset_templates`). `add_to_settings_menu`: its item in the Settings menu.
"""
mutable struct ModelViewSet
    model::Any
    name::String
    url_prefix::String
    icon::String
    menu_label::String
    menu_name::String
    menu_icon::String
    menu_order::Int
    add_to_admin_menu::Bool
    list_display::Vector{Any}
    list_filter::Any
    search_fields::Any
    ordering::Any
    list_per_page::Int
    form_fields::Any
    exclude_form_fields::Any
    panels::Any
    edit_handler::Any
    copy_view_enabled::Bool
    inspect_view_enabled::Bool
    inspect_view_fields::Any
    inspect_view_fields_exclude::Vector{Symbol}
    permission_policy::Any
    queryset::Any
    templates::String            # "generic", or "snippets" (the snippet views' templates)
    hook_name::String            # "" or "snippet": the before_/after_create_snippet hooks and the listing buttons' hooks
    chooser_name::String
    chooser_url_prefix::String
    chooser_per_page::Int
    list_export::Vector{Any}     # the exported columns: field paths, `label => obj -> value`
    export_headings::Dict{String,String}
    export_filename::String
    export_requires_post::Union{Nothing,Bool}   # (nothing: snippets' exports need a POST, as Wagtail's snippets IndexView)
    filterset_class::Any         # nothing, `name => Filter` pairs, or `(data, queryset, request) -> FilterSet`
    sort_order_field::Union{Nothing,Symbol}
    form_class::Any              # nothing, or `(model; for_update, data, files, instance, deferred, handler) -> form`
    template_names::Dict{String,Any}    # a view's template (or names, the first found): "index", "index_results", "create", ...
    template_prefix::String
    add_to_settings_menu::Bool
end
function ModelViewSet(@nospecialize(model); name = nothing, url_prefix = nothing, icon = "", menu_label = nothing, menu_name = nothing,
                      menu_icon = nothing, menu_order::Integer = 0, add_to_admin_menu::Bool = false, list_display = nothing,
                      list_filter = Any[], search_fields = nothing, ordering = nothing, list_per_page::Integer = 20, form_fields = nothing,
                      exclude_form_fields = nothing, panels = nothing, edit_handler = nothing, copy_view_enabled::Bool = true,
                      inspect_view_enabled::Bool = false, inspect_view_fields = nothing, inspect_view_fields_exclude = Symbol[],
                      permission_policy = nothing, queryset = nothing, templates = "generic", hook_name = "", chooser_name = nothing,
                      chooser_url_prefix = nothing, chooser_per_page::Integer = 10, options...)
    m = modelmeta(model)
    # (the other options, viewset_features.jl's, as keywords of their own: `@nospecialize` takes 32 arguments at most)
    o = Dict{Symbol,Any}(options)
    known = (:list_export, :export_headings, :export_filename, :export_requires_post, :filterset_class, :sort_order_field, :form_class,
             :template_prefix, :add_to_settings_menu)
    tnames = Dict{String,Any}()
    for k in collect(keys(o))
        ks = string(k)
        if endswith(ks, "_template_name") && chopsuffix(ks, "_template_name") in ("index", "index_results", "create", "edit", "delete", "inspect", "history")
            tnames[chopsuffix(ks, "_template_name")] = o[k]
        elseif !(k in known)
            throw(ArgumentError("ModelViewSet: unknown option $k"))
        end
    end
    list_export = get(o, :list_export, Any[]); export_headings = get(o, :export_headings, Dict{String,String}())
    export_filename = get(o, :export_filename, nothing); sort_order_field = get(o, :sort_order_field, :auto)
    nm = name === nothing ? lowercase(string(nameof(model))) : string(name)
    ModelViewSet(model, nm, url_prefix === nothing ? nm : strip(string(url_prefix), '/'), string(icon),
                 menu_label === nothing ? uppercasefirst(string(m.verbose_name_plural)) : string(menu_label),
                 menu_name === nothing ? nm : string(menu_name), menu_icon === nothing ? string(icon) : string(menu_icon), Int(menu_order),
                 add_to_admin_menu, list_display === nothing ? Any["__str__", :_updated_at] : collect(Any, list_display),
                 list_filter, search_fields === nothing ? nothing : collect(Any, search_fields),
                 ordering === nothing ? nothing : String[string(o) for o in (ordering isa AbstractVector ? ordering : [ordering])],
                 Int(list_per_page), form_fields, exclude_form_fields, panels, edit_handler, copy_view_enabled, inspect_view_enabled,
                 inspect_view_fields, Symbol[Symbol(x) for x in inspect_view_fields_exclude],
                 permission_policy === nothing ? permission_policy_for(model) : permission_policy, queryset, string(templates),
                 string(hook_name), chooser_name === nothing ? nm * "_chooser" : string(chooser_name),
                 chooser_url_prefix === nothing ? nm * "/chooser" : strip(string(chooser_url_prefix), '/'), Int(chooser_per_page),
                 collect(Any, list_export), Dict{String,String}(string(k) => string(v) for (k, v) in export_headings),
                 export_filename === nothing ? string(m.table) : string(export_filename), get(o, :export_requires_post, nothing),
                 get(o, :filterset_class, nothing),
                 sort_order_field === :auto ? JuangoCMS.sort_order_field(model) : sort_order_field === nothing ? nothing : Symbol(sort_order_field),
                 get(o, :form_class, nothing), tnames, string(get(o, :template_prefix, "")), get(o, :add_to_settings_menu, false) === true)
end
Base.show(io::IO, vs::ModelViewSet) = print(io, "ModelViewSet(", nameof(vs.model), ", \"", vs.name, "\")")

"`viewset_url_name(vs, view)`: a view's URL name, for `reverse_url` (Wagtail's `get_url_name`): `\"cmsadmin:<name>:<view>\"`."
viewset_url_name(vs::ModelViewSet, view) = "cmsadmin:" * vs.name * ":" * string(view)
"`viewset_url(vs, view[, obj])`: a view's URL, for an object (its key quoted as the admin does) or a revision (`revision_id`)."
viewset_url(vs::ModelViewSet, view; kw...) = reverse_url(viewset_url_name(vs, view); kw...)
viewset_url(vs::ModelViewSet, view, @nospecialize(obj); kw...) = reverse_url(viewset_url_name(vs, view); pk = Juango.Admin.admin_pk(obj), kw...)
chooser_url(vs::ModelViewSet, view; kw...) = reverse_url("cmsadmin:" * vs.chooser_name * ":" * string(view); kw...)
index_view_name(vs::ModelViewSet) = vs.templates == "snippets" ? "list" : "index"

"""
    register_viewset!(vs) -> vs

Add a viewset's URLs to the editor's (and its chooser's, for a snippet), and its sidebar item with `add_to_admin_menu`.
"""
function register_viewset!(vs::ModelViewSet)
    lock(Juango.REVERSE_LOCK) do
        push!(VIEWSET_PATTERNS, Juango.path(vs.url_prefix * "/", Juango.include_urls(viewset_patterns(vs); namespace = vs.name)))
        vs.templates == "snippets" &&
            push!(VIEWSET_PATTERNS, Juango.path(vs.chooser_url_prefix * "/", Juango.include_urls(chooser_patterns(vs); namespace = vs.chooser_name)))
        push!(VIEWSETS, vs)
        empty!(Juango.REVERSE_CACHE)
        empty!(Juango.NAMESPACE_CACHE)
    end
    # (a policy of the viewset's own is the model's, as Wagtail's `register_permissions` registers it: viewset_features.jl)
    T = vs.model
    (fallback_permission_policy(T) === vs.permission_policy || haskey(POLICY_REGISTRY, T)) || register_permission_policy(T, vs.permission_policy)
    vs.add_to_admin_menu && register_hook!(ViewSetMenuItem(vs), "register_admin_menu_item"; order = vs.menu_order)
    vs.add_to_settings_menu && register_hook!(ViewSetMenuItem(vs), "register_settings_menu_item"; order = vs.menu_order)
    register_reference_index_model!(vs.model)         # (Wagtail's add_to_reference_index: reference_index.jl)
    vs
end

"A viewset's sidebar item (Wagtail's ModelViewSet menu item): for users with any of its model's permissions."
struct ViewSetMenuItem
    vs::ModelViewSet
end
function (m::ViewSetMenuItem)(req)
    vs = m.vs
    user_has_any_permission(vs.permission_policy, req.user, ["add", "change", "delete", "view"]) || return nothing
    Dict{String,Any}("label" => vs.menu_label, "url" => viewset_url(vs, index_view_name(vs)), "name" => vs.menu_name,
                     "icon_name" => vs.menu_icon)
end
"Whether a viewset has its own sidebar item."
menu_item_is_registered(vs::ModelViewSet) = vs.add_to_admin_menu

# --- helpers ------------------------------------------------------------------------------------------------------------

viewset_model_name(vs::ModelViewSet) = string(modelmeta(vs.model).verbose_name)
viewset_title_name(vs::ModelViewSet) = uppercasefirst(viewset_model_name(vs))
viewset_plural(vs::ModelViewSet) = string(modelmeta(vs.model).verbose_name_plural)
require_vs_permission(vs::ModelViewSet, req, actions...) =
    user_has_any_permission(vs.permission_policy, req.user, collect(actions)) || throw(Juango.PermissionDenied())
vs_can(vs::ModelViewSet, req, action) = user_has_permission(vs.permission_policy, req.user, action)

"The objects the views see (the `queryset` option, else all of them)."
viewset_queryset(vs::ModelViewSet, req) = vs.queryset === nothing ? objects(vs.model) : vs.queryset(req)

"An object by the key in its URL (quoted as the admin quotes it), or a 404."
function viewset_object(vs::ModelViewSet, req, pk)
    T = vs.model
    key = Juango.parse_pk(T, Juango.Admin.admin_unquote(string(pk)))
    o = key === nothing ? nothing : first(filter(viewset_queryset(vs, req); pk = key))
    o === nothing && throw(Http404("No $(viewset_model_name(vs)) with key $pk"))
    o
end

"Whether the request wants a JSON answer (Wagtail's autosave and its JSON responses: `Accept: application/json`)."
wants_json(req) = occursin("application/json", something(Juango.header(req, "Accept"), ""))
json_error(code, msg; status = 400) =
    Juango.JsonResponse(Dict{String,Any}("success" => false, "error_code" => code, "error_message" => msg); status = status)
is_json_response(r) = r isa HttpResponse && startswith(something(Juango.getheader(r, "Content-Type"), ""), "application/json")
"A hook's response for a view: kept for a page; for JSON, a JSON one, else (with `blocked`) an error that says the hook blocked it."
function hook_response(req, r, blocked_msg; json_blocked::Bool = true)
    r === nothing && return nothing
    wants_json(req) || return r
    is_json_response(r) && return r
    json_blocked ? json_error("blocked_by_hook", blocked_msg) : nothing
end
run_vs_hook(vs::ModelViewSet, which, args...) = isempty(vs.hook_name) ? nothing : run_hook(which * "_" * vs.hook_name, args...)

"The model's editable fields, as a default form has them (a natural key too, not an automatic one)."
function default_form_field_names(@nospecialize(T))
    names = Symbol[f.name for f in all_fields(T) if f.editable && !(f.primary_key && Juango.is_auto_field(f)) &&
                                                    !(f.kind === :o2o && f.name === parent_accessor(T)) && !(f.name === :id && f.primary_key)]
    # (a TaggableManager is a form field too, as Wagtail's extract_panel_definitions_from_model_class: its tags field)
    append!(names, Symbol[g.name for g in taggable_managers(T) if g.editable && !(g.name in names)])
end
"A panel definition on a model: a name stands for a FieldPanel, or an InlinePanel for a child relation."
function model_as_panel(@nospecialize(T), x)
    x isa Panel && return x
    s = Symbol(x)
    any(r -> r.name === s, child_relations(T)) ? InlinePanel(s) : FieldPanel(s)
end

"""
    model_edit_handler(T) -> Panel

A model's form layout when its viewset doesn't give one (Wagtail's `get_edit_handler` for a model): its `model_panels`,
else every editable field (and its child relations' InlinePanels).
"""
function model_edit_handler(@nospecialize(T))
    mp = model_panels(T)
    mp === nothing || return mp isa Panel ? mp : ObjectList(Panel[model_as_panel(T, x) for x in mp])
    ps = Panel[FieldPanel(n) for n in default_form_field_names(T)]
    append!(ps, Panel[FieldPanel(f.name) for f in child_m2m_relations(T) if f.editable])
    ObjectList(ps)
end

"A viewset's form layout (Wagtail's `get_edit_handler`): `edit_handler`, `panels`, the model's panels, `form_fields`, or the fields but `exclude_form_fields`."
function viewset_edit_handler(vs::ModelViewSet)
    T = vs.model
    vs.edit_handler === nothing || return vs.edit_handler
    vs.panels === nothing || return ObjectList(Panel[model_as_panel(T, x) for x in vs.panels])
    model_panels(T) === nothing || return model_edit_handler(T)
    vs.form_fields === nothing || return ObjectList(Panel[model_as_panel(T, x) for x in vs.form_fields])
    if vs.exclude_form_fields !== nothing
        ex = Set(Symbol.(vs.exclude_form_fields))
        return ObjectList(Panel[FieldPanel(n) for n in default_form_field_names(T) if !(n in ex)])
    end
    model_edit_handler(T)
end

"A viewset's form for an object (deferred: a draft's, its fields that allow it may be empty)."
function viewset_form(vs::ModelViewSet; data = nothing, files = nothing, instance = nothing, deferred::Bool = false)
    vs.form_class === nothing && return page_form(vs.model; data, files, instance, deferred, handler = viewset_edit_handler(vs))
    # (a form class of the viewset's: Wagtail's `get_form_class(for_update)`, for an object being edited or added)
    for_update = instance !== nothing && instance.pk !== nothing
    vs.form_class(vs.model; for_update, data, files, instance, deferred, handler = viewset_edit_handler(vs))
end

"Save a form's object (commit: the row too) with its many-to-many values and child objects."
function save_viewset_form!(form; commit::Bool = true)
    obj = save!(form; commit = false)
    if commit
        save!(obj)
        (form isa Juango.Form || form isa ClusterForm) && Juango.save_m2m!(form)
    end
    obj
end

# --- status, locks and listing values ---------------------------------------------------------------------------------

"A draft-state object's status (Wagtail's `status_string`): live, draft, live + draft, scheduled, expired ..."
function object_status_string(@nospecialize(obj))
    if obj.live !== true
        obj.expired === true && return gettext("expired")
        scheduled_revision(obj) === nothing || return gettext("scheduled")
        in_moderation(obj) && return gettext("in moderation")                    # (workflows.jl)
        return gettext("draft")
    end
    scheduled_revision(obj) === nothing || return gettext("live + scheduled")
    in_moderation(obj) && return gettext("live + in moderation")
    obj.has_unpublished_changes === true ? gettext("live + draft") : gettext("live")
end
status_tag_html(@nospecialize(obj)) =
    "<span class=\"w-status" * (obj.live === true ? " w-status--primary" : "") * "\">" * hesc(object_status_string(obj)) * "</span>"

"""
The lock on an object for a user, or nothing (Wagtail's `get_lock`): a lockable object locked (by someone else, or by
anyone with WAGTAILADMIN_GLOBAL_EDIT_LOCK), or a lockable draft-state object scheduled to go live, else its workflow's lock
(`workflow_lock`). A NamedTuple: `locked` (for this user), `message`, `kind` (:basic, :scheduled or :workflow).
"""
function object_lock(@nospecialize(obj), user)
    T = typeof(obj)
    uid = user === nothing ? nothing : getproperty(user, :id)
    # (only a LockableMixin's objects are locked, by a schedule too, or when it isn't locked by its workflow's task
    # (workflows.jl): as Wagtail's, an object without LockableMixin has no lock, even in a workflow)
    is_lockable_model(T) || return nothing
    if is_draftstate_model(T) && obj.pk !== nothing && (sr = scheduled_revision(obj)) !== nothing
        msg = uppercasefirst(fmt("%(model_name)s '%(title)s' is locked and has been scheduled to go live at %(datetime)s",
                                 (; model_name = string(modelmeta(T).verbose_name), title = sr.object_str,
                                  datetime = Juango.Dates.format(sr.approved_go_live_at, "yyyy-mm-dd HH:MM"))))
        return (; locked = true, message = msg, kind = :scheduled)
    end
    obj.locked === true || return obj.pk === nothing ? nothing : workflow_lock(obj, user)
    global_lock = get(settings, :WAGTAILADMIN_GLOBAL_EDIT_LOCK, false) === true
    title = latest_str(obj)
    stamp(t) = Juango.Dates.format(t isa Juango.TimeZones.ZonedDateTime ? Juango.TimeZones.DateTime(t, Juango.TimeZones.Local) : t, "d u Y H:MM")
    msg = if obj.locked_by_id == uid && uid !== nothing
        obj.locked_at === nothing ? "<b>'" * hesc(title) * "' is locked</b> by <b>you</b>." :
                                    "<b>'" * hesc(title) * "' was locked</b> by <b>you</b> on <b>" * hesc(stamp(obj.locked_at)) * "</b>."
    elseif obj.locked_by_id !== nothing && obj.locked_at !== nothing
        "<b>'" * hesc(title) * "' was locked</b> by <b>" * hesc(user_display_name(obj.locked_by)) * "</b> on <b>" * hesc(stamp(obj.locked_at)) * "</b>."
    else
        "<b>'" * hesc(title) * "' is locked</b>."
    end
    (; locked = global_lock || uid != obj.locked_by_id, message = msg, kind = :basic)
end
"A user as the editor names them (Wagtail's `get_user_display_name`): their full name, else their username."
user_display_name(u) = u === nothing ? "" : (n = strip(string(something(Juango.get_full_name(u), ""))); isempty(n) ? string(u.username) : n)
locked_for_user(@nospecialize(obj), user) = (l = object_lock(obj, user); l !== nothing && l.locked)
"Whether the user may unlock the object: the one who locked it, or with the unlock permission."
can_unlock_object(vs::ModelViewSet, req, @nospecialize(obj)) =
    obj.locked === true && (obj.locked_by_id == req.user.id || vs_can(vs, req, "unlock"))
can_lock_object(vs::ModelViewSet, req, @nospecialize(obj)) = obj.locked !== true && vs_can(vs, req, "lock")

"A listing column: its label, how it's ordered (`sort_key`, or nothing), and how its value is had."
struct ListColumn
    name::String
    label::String
    sort_key::Union{Nothing,String}
    accessor::Any                # a field path (String), :str, :updated, :status, or a function of the object
end
function list_column(vs::ModelViewSet, c)
    T = vs.model
    c isa ListColumn && return c
    c isa TableColumn && return table_column_list_column(c)
    if c isa Pair
        return ListColumn(string(c.first), string(c.first), nothing, c.second)
    elseif c === :_updated_at
        return ListColumn("_updated_at", gettext("Updated"), "_updated_at", :updated)
    elseif c === :_status
        return ListColumn("status", gettext("Status"), "live", :status)
    end
    s = string(c)
    s == "__str__" && return ListColumn(s, viewset_title_name(vs), nothing, :str)
    parts = split(s, "__")
    f = Juango.findfield(modelmeta(T), Symbol(parts[1]))
    label = if f === nothing
        uppercasefirst(replace(s, "_" => " "))
    elseif length(parts) == 1
        uppercasefirst(string(f.verbose_name))
    else
        R = f.kind in (:fk, :o2o) ? Juango.related_model(f) : nothing
        g = R === nothing ? nothing : Juango.findfield(modelmeta(R), Symbol(parts[end]))
        uppercasefirst(g === nothing ? replace(s, "_" => " ") : string(g.verbose_name))
    end
    ListColumn(s, label, f === nothing ? nothing : s, s)
end
"The listing's columns (Wagtail's IndexView `columns`): the viewset's `list_display`, and a status for a draft-state model."
function list_columns(vs::ModelViewSet)
    cols = ListColumn[list_column(vs, c) for c in vs.list_display]
    is_draftstate_model(vs.model) && push!(cols, list_column(vs, :_status))
    append!(cols, viewset_locale_column(vs))                 # (i18n.jl)
    cols
end
function field_path_value(@nospecialize(obj), path::AbstractString)
    v = obj
    for p in split(path, "__")
        v === nothing && return nothing
        v = getproperty(v, Symbol(p))
    end
    v
end
"A value as a listing shows it."
function listing_value_text(v)
    v === nothing && return ""
    v isa Bool && return v ? gettext("True") : gettext("False")
    v isa Juango.TimeZones.ZonedDateTime && return Juango.Dates.format(Juango.TimeZones.DateTime(v, Juango.TimeZones.Local), "yyyy-mm-dd HH:MM")
    v isa Juango.Dates.DateTime && return Juango.Dates.format(v, "yyyy-mm-dd HH:MM")
    string(v)
end
"A field's value as the listing shows it: its choice's label for a field with choices."
function column_value(vs::ModelViewSet, col::ListColumn, @nospecialize(obj))
    a = col.accessor
    a === :str && return latest_str(obj)
    if a === :updated
        # (a model without revisions: its latest log entry's time, annotated by the listing, as Wagtail's)
        is_revision_model(typeof(obj)) || return get(instance_cache(obj), :_cms_updated_at, nothing)
        r = obj.latest_revision
        return r === nothing ? nothing : r.created_at
    end
    a === :status && return object_status_string(obj)
    a isa AbstractString || return a(obj)
    f = Juango.findfield(modelmeta(typeof(obj)), Symbol(a))
    v = field_path_value(obj, a)
    if f !== nothing && f.choices isa AbstractVector && !isempty(f.choices)
        for (k, l) in f.choices
            string(k) == string(v) && return l
        end
    end
    v
end

# --- the listing (Wagtail's IndexView) -----------------------------------------------------------------------------------

"Search a viewset's objects by the request's `q` (its `search_fields`, else the search backend)."
function search_viewset_queryset(vs::ModelViewSet, req, qs)
    q = strip(get(req.GET, "q", ""))
    if !isempty(q) && vs.search_fields !== nothing && !isempty(vs.search_fields)
        cond = nothing
        for f in vs.search_fields
            c = Q(Dict(Symbol(string(f) * "__icontains") => q)...)
            cond = cond === nothing ? c : cond | c
        end
        qs = filter(qs, cond)
    elseif !isempty(q) && class_is_indexed(vs.model)
        qs = admin_listing_search(qs, q)   # (an indexed model without search_fields: the search backend's, as Wagtail's)
    end
    qs, String(q)
end
"""
An indexed model's listing searched (Wagtail's generic `search_queryset`): autocompleted, so a word's beginning finds
it; a model with no AutocompleteFields is searched for whole words, with a warning that says so.
"""
Base.@nospecializeinfer function admin_listing_search(@nospecialize(qs::QuerySet), q::AbstractString)
    T = Juango.model_of(qs)
    isempty(get_autocomplete_search_fields(T)) || return search_filter(qs, q; autocomplete = true)
    @warn "$T is defined as Indexable but does not specify any AutocompleteFields. Searches within the admin will only respond to complete words."
    search_filter(qs, q)
end
"Search and filter a viewset's objects by the request (`q`, the list filters)."
function filter_viewset_queryset(vs::ModelViewSet, req, qs)
    qs, q = search_viewset_queryset(vs, req, qs)
    fs = viewset_filterset(vs, req, qs)
    (fs === nothing ? qs : fs.qs), q
end
list_filter_lookups(vs::ModelViewSet) =
    vs.list_filter isa AbstractDict ? Pair{String,Vector{String}}[string(k) => String[string(x) for x in v] for (k, v) in vs.list_filter] :
                                      Pair{String,Vector{String}}[string(k) => ["exact"] for k in vs.list_filter]
is_searchable(vs::ModelViewSet) = (vs.search_fields !== nothing && !isempty(vs.search_fields)) || class_is_indexed(vs.model)
search_form(vs::ModelViewSet, req) =
    Juango.Form([:q => Juango.CharField(required = false, label = gettext("Search term"))]; data = req.GET, name = "SearchForm")

"""
A listing's order term: `_updated_at` is the latest revision's time (Wagtail's annotation), or for a model without
revisions its latest log entry's (`updated_at_annotated`), the objects without one first (last in descending order), as Wagtail's.
"""
function ordering_term(o::AbstractString; revisions::Bool = true)
    k = lstrip(o, '-')
    k == "_updated_at" || return o
    f = revisions ? F(:latest_revision__created_at) : F(:_updated_at)
    startswith(o, "-") ? Juango.Desc(f; nulls_last = true) : Juango.Asc(f; nulls_first = true)
end
"""
A queryset of a model without revisions with `_updated_at`: its objects' latest log entries' times (Wagtail's
`_annotate_queryset_updated_at`, a subquery on the log model's entries for the object).
"""
function updated_at_annotated(qs)
    T = Juango.model_of(qs)
    L = log_model_for_model(T)
    L === nothing && return qs
    sub = if L === PageLogEntry
        filter(objects(L); page_id = Juango.OuterRef(:pk))
    else
        filter(objects(L); content_type_id = get_for_model(T).id, object_id = Juango.Cast(Juango.OuterRef(:pk), Juango.CharField()))
    end
    annotate(qs; _updated_at = Juango.Subquery(values(order_by(sub, "-timestamp", "-id"), "timestamp")[1:1]))
end

"The listing's default order (Wagtail's `get_ordering`): the viewset's, the model's, else the newest first."
function default_ordering(vs::ModelViewSet)
    vs.ordering === nothing || return vs.ordering
    o = modelmeta(vs.model).ordering
    isempty(o) ? ["-pk"] : String[string(x) for x in o if x isa AbstractString]
end

"""
A listing button (Wagtail's Button, ListingButton and ButtonWithDropdown): `kind` :listing (in the row), :menu (in its
More menu) or :dropdown (a menu of `buttons`); `icon_name` an icon shown before the label ("" for none). `template_name`: a
template of its own (Wagtail's `BaseButton.template_name`), rendered with `button`, `request` and `context`'s variables.
"""
struct Button
    label::String
    url::String
    priority::Int
    attrs::Dict{String,String}
    classname::String
    kind::Symbol
    buttons::Vector{Any}
    icon_name::String
    template_name::String
    context::Dict{String,Any}
end
button_attrs(attrs) = Dict{String,String}(string(k) => string(v) for (k, v) in attrs)
button_context(c) = Dict{String,Any}(string(k) => v for (k, v) in c)
"""
`Button(label, url; priority, attrs, classname, icon_name, template_name, context)`: a button in a row's More menu (Wagtail's
Button); with `template_name`, its own template (Wagtail's custom button classes), e.g. a `<form>` posting to `url`.
"""
Button(label, url; priority::Integer = 1000, attrs = Dict{String,String}(), classname = "", icon_name = "", template_name = "", context = Dict{String,Any}()) =
    Button(string(label), string(url), Int(priority), button_attrs(attrs), string(classname), :menu, Any[], string(icon_name), string(template_name),
           button_context(context))
"""
`ListingButton(label, url; ...)`: a button shown in the row itself (Wagtail's ListingButton), with the classes
`button button-small button-secondary` after its own.
"""
ListingButton(label, url; priority::Integer = 1000, attrs = Dict{String,String}(), classname = "", icon_name = "", template_name = "", context = Dict{String,Any}()) =
    Button(string(label), string(url), Int(priority), button_attrs(attrs), strip(string(classname) * " button button-small button-secondary"), :listing,
           Any[], string(icon_name), string(template_name), button_context(context))
"`ButtonWithDropdown(; label, buttons, attrs, icon_name)`: a menu of buttons in the row (Wagtail's ButtonWithDropdown)."
ButtonWithDropdown(; label = "", buttons = Any[], attrs = Dict{String,String}(), priority::Integer = 1000, icon_name = "") =
    Button(string(label), "", Int(priority), button_attrs(attrs), "", :dropdown, collect(Any, buttons), string(icon_name), "", Dict{String,Any}())
"A button's icon (Wagtail's `{% icon name=button.icon_name %}`), or nothing."
button_icon_html(b::Button) = isempty(b.icon_name) ? "" :
    "<svg class=\"icon icon-" * hesc(b.icon_name) * "\" aria-hidden=\"true\"><use href=\"#icon-" * hesc(b.icon_name) * "\"></use></svg>"

html_attrs_text(d) = join((" " * hesc(k) * "=\"" * hesc(v) * "\"" for (k, v) in sort!(collect(d))))
"""
A button as HTML: its template's (`template_name`), else a link; in a dropdown (`in_dropdown`) without its classes, which
style a button standing on its own (as Wagtail's).
"""
function button_link_html(b::Button, req = nothing; in_dropdown::Bool = false)
    if !isempty(b.template_name)
        ctx = merge(Dict{String,Any}("button" => b, "request" => req, "base_attrs_string" => SafeString(html_attrs_text(b.attrs)),
                                     "icon_html" => SafeString(button_icon_html(b))), b.context)
        return string(req === nothing ? Juango.render_to_string(b.template_name, ctx) : Juango.render_to_string(b.template_name, ctx; request = req))
    end
    cls = in_dropdown ? "" : b.classname
    "<a href=\"" * hesc(b.url) * "\"" * (isempty(cls) ? "" : " class=\"" * hesc(cls) * "\"") * html_attrs_text(b.attrs) * ">" * button_icon_html(b) * hesc(b.label) * "</a>"
end
function dropdown_html(label, buttons, attrs, req = nothing)
    io = IOBuffer()
    print(io, "<div data-controller=\"w-dropdown\"", html_attrs_text(attrs), "><button type=\"button\" class=\"button button-small button-secondary\">",
          hesc(label), "</button><div class=\"w-dropdown__content\">")
    for b in sort(buttons; by = b -> b.priority)
        b.kind === :dropdown && continue          # (no menus in a menu)
        print(io, button_link_html(b, req; in_dropdown = true))
    end
    print(io, "</div></div>")
    String(take!(io))
end
"A row's buttons as HTML (Wagtail's shared/buttons.html): nothing at all without buttons."
function buttons_html(buttons, req = nothing)
    isempty(buttons) && return ""
    io = IOBuffer()
    print(io, "<ul class=\"actions\">")
    for b in sort(buttons; by = b -> b.priority)
        print(io, "<li>", b.kind === :dropdown ? dropdown_html(b.label, b.buttons, b.attrs, req) : button_link_html(b, req), "</li>")
    end
    print(io, "</ul>")
    String(take!(io))
end

"The buttons of a row's More menu (Wagtail's `get_list_more_buttons`): edit, copy, inspect, delete, as the user may."
function list_more_buttons(vs::ModelViewSet, req, @nospecialize(obj))
    bs = Any[]
    vs_can(vs, req, "change") && push!(bs, Button(gettext("Edit"), viewset_url(vs, "edit", obj); priority = 10))
    vs.copy_view_enabled && vs_can(vs, req, "add") && push!(bs, Button(gettext("Copy"), viewset_url(vs, "copy", obj); priority = 20))
    vs.inspect_view_enabled && push!(bs, Button(gettext("Inspect"), viewset_url(vs, "inspect", obj); priority = 20))
    vs_can(vs, req, "delete") && push!(bs, Button(gettext("Delete"), viewset_url(vs, "delete", obj); priority = 30))
    bs
end
"A row's buttons (Wagtail's `get_list_buttons`): the More menu's, then the register_<hook>_listing_buttons hooks', then construct_<hook>_listing_buttons."
function list_buttons(vs::ModelViewSet, req, @nospecialize(obj))
    more = list_more_buttons(vs, req, obj)
    top = Any[]
    if !isempty(vs.hook_name)
        for h in get_hooks("register_" * vs.hook_name * "_listing_buttons")
            for b in h(obj, req.user, req.path)
                b.kind === :menu ? push!(more, b) : push!(top, b)
            end
        end
        for h in get_hooks("construct_" * vs.hook_name * "_listing_buttons")
            h(more, obj, req.user)
        end
    end
    isempty(more) || push!(top, ButtonWithDropdown(; label = gettext("More"), buttons = more,
                                                   attrs = Dict("aria-label" => fmt("More options for '%(title)s'", (; title = string(obj))))))
    top
end

"The listing's rows: the object, its edit URL, its cells (the first the title) and its buttons."
function list_rows(vs::ModelViewSet, req, objs, cols)
    can_change = vs_can(vs, req, "change")
    Any[list_row(vs, req, o, cols, can_change) for o in objs]
end
function list_row(vs::ModelViewSet, req, @nospecialize(o), cols, can_change)
        cells = Any[]
        for (i, c) in enumerate(cols)
            v = column_value(vs, c, o)
            if c.accessor === :status
                push!(cells, SafeString(status_tag_html(o)))
            elseif i == 1
                t = listing_value_text(v)
                isempty(strip(t)) && (t = c.accessor === :str ? t : gettext("(blank)"))
                push!(cells, SafeString((can_change ? "<a href=\"" * hesc(viewset_url(vs, "edit", o)) * "\">" : "") *
                                        "<span id=\"snippet_" * hesc(Juango.Admin.admin_pk(o)) * "_title\">" * hesc(t) * "</span>" *
                                        (can_change ? "</a>" : "")))
            else
                push!(cells, v isa SafeString ? v : listing_value_text(v))
            end
        end
        Dict{String,Any}("object" => o, "pk" => Juango.Admin.admin_pk(o), "cells" => cells, "label" => latest_str(o),
                         "buttons" => SafeString(buttons_html(list_buttons(vs, req, o), req)))
end

viewset_template(vs::ModelViewSet, name) = (vs.templates == "snippets" ? "snippets/" : "generic/") * name

function viewset_index_view(vs::ModelViewSet, req::Request; results_only::Bool = false)
    require_vs_permission(vs, req, "add", "change", "delete", "view")
    # (an export is a GET, or for snippets a POST; another POST goes back to the listing, as Wagtail's IndexView)
    export_format = get(req.GET, "export", "")
    is_export = export_format in ("csv", "xlsx") && (req.method == "POST" || !export_requires_post(vs))
    req.method == "POST" && !is_export && return redirect_to(req.path * viewset_query_without(req, "export"))
    is_export && isempty(vs.list_export) && return viewset_export_response(vs, Any[], export_format)
    qs = viewset_queryset(vs, req)
    qs, q = search_viewset_queryset(vs, req, qs)
    fs = viewset_filterset(vs, req, qs)                  # (viewset_features.jl: the list filters)
    fs === nothing || (qs = fs.qs)
    is_filtering = fs !== nothing && !isempty(active_filters(vs, req, fs))
    qs = viewset_locale_filter(vs, req, qs; with_locale = true)    # (i18n.jl: with WAGTAIL_I18N_ENABLED, ?locale=)
    cols = list_columns(vs)
    ordering = get(req.GET, "ordering", "")
    sortable = Set(c.sort_key for c in cols if c.sort_key !== nothing)
    # (the custom order: only when not searching or filtering, as Wagtail's `get_valid_orderings`)
    sort_field = vs.sort_order_field === nothing ? nothing : string(vs.sort_order_field)
    by_sort_order = sort_field !== nothing && ordering == sort_field && isempty(q) && !is_filtering
    current = by_sort_order ? [sort_field] : lstrip(ordering, '-') in sortable ? [String(ordering)] : default_ordering(vs)
    revisions = is_revision_model(vs.model)
    has_updated = any(c -> c.accessor === :updated, cols)
    has_updated && !revisions && (qs = updated_at_annotated(qs))
    terms = Any[ordering_term(o; revisions = revisions) for o in current]
    # (revisions' times are milliseconds here, Django's microseconds: revisions saved in the same millisecond keep
    # the order they were made in, by key, as Wagtail's do by time)
    any(o -> lstrip(o, '-') == "_updated_at", current) && push!(terms, startswith(current[end], "-") ? "-pk" : "pk")
    qs = order_by(qs, terms...)
    is_export && return viewset_export_response(vs, collect(qs), export_format)
    reorder_url = viewset_reorder_url(vs, req)
    show_ordering_column = by_sort_order && reorder_url !== nothing
    # (sorted by the custom order: every object on one page, for dragging, as Wagtail's)
    paginator = Juango.Paginator(qs, show_ordering_column ? max(1, count(qs)) : vs.list_per_page)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    index = viewset_url(vs, index_view_name(vs))
    columns = Any[Dict{String,Any}("label" => c.label, "name" => c.name,
                                   "url" => c.sort_key === nothing ? nothing :
                                            index * images_query_with(req, "ordering" => (ordering == c.sort_key ? "-" * c.sort_key : c.sort_key), "p" => nothing),
                                   "sorted" => ordering == c.sort_key ? "asc" : ordering == "-" * something(c.sort_key, "") ? "desc" : nothing)
                  for c in cols]
    objs = collect(page_obj.object_list)
    if has_updated && !revisions
        for o in objs     # (the annotation, for the column)
            instance_cache(o)[:_cms_updated_at] = try getproperty(o, :_updated_at) catch; nothing end
        end
    end
    can_add = vs_can(vs, req, "add")
    results_url = viewset_url(vs, index_view_name(vs) * "_results")
    ctx = (; model = vs.model, viewset = vs, object_list = qs, page_obj = page_obj, paginator = paginator, columns = columns,
           rows = list_rows(vs, req, objs, cols), query_string = q, is_searching = !isempty(q), ordering = ordering,
           search_form = is_searchable(vs) ? search_form(vs, req) : nothing, is_searchable = is_searchable(vs),
           header_icon = vs.icon, icon = vs.icon, model_name = viewset_model_name(vs), verbose_name_plural = viewset_plural(vs),
           add_url = can_add ? viewset_url(vs, "add") * viewset_add_locale_query(vs, req) : nothing, add_label = fmt("Add %(model_name)s", (; model_name = viewset_model_name(vs))),
           results_url = results_url, filters = fs === nothing ? nothing : SafeString(filters_html(fs)), is_filtering = is_filtering,
           active_filters = fs === nothing ? Any[] : active_filters(vs, req, fs, results_url), items_count = paginator.count,
           bulk_actions = vs.templates == "snippets" && !show_ordering_column ? bulk_action_buttons(vs.model) : Any[],        # (bulk_actions.jl)
           bulk_actions_next = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string), bulk_actions_extra = Any[],
           prev_url = page_obj.has_previous ? viewset_url(vs, index_view_name(vs)) * images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? viewset_url(vs, index_view_name(vs)) * images_query_with(req, "p" => page_obj.number + 1) : nothing,
           breadcrumbs = viewset_breadcrumbs(vs), locale_choices = viewset_locale_choices(vs), locale = get(req.GET, "locale", ""),
           export_xlsx_url = isempty(vs.list_export) ? nothing : req.path * images_query_with(req, "export" => "xlsx"),
           export_csv_url = isempty(vs.list_export) ? nothing : req.path * images_query_with(req, "export" => "csv"),
           export_requires_post = export_requires_post(vs), show_ordering_column = show_ordering_column, reorder_url = reorder_url,
           reorder_toggle_url = reorder_url === nothing ? nothing : index * "?ordering=" * something(sort_field, ""),
           results_template = first_viewset_template(vs, "index_results"))
    title = uppercasefirst(viewset_plural(vs))
    results_only ? render_admin(req, viewset_templates(vs, "index_results"), title; ctx...) :
                   render_admin(req, viewset_templates(vs, "index"), title; ctx...)
end
viewset_index_results_view(vs::ModelViewSet, req::Request) = viewset_index_view(vs, req; results_only = true)

"The breadcrumbs of a viewset's pages: (for a snippet, the snippets' index), the listing, then `label`."
function viewset_breadcrumbs(vs::ModelViewSet, label = nothing)
    out = Any[]
    vs.templates == "snippets" && push!(out, Dict{String,Any}("url" => admin_url("wagtailsnippets:index"), "title" => gettext("Snippets")))
    push!(out, Dict{String,Any}("url" => label === nothing ? "" : viewset_url(vs, index_view_name(vs)), "title" => uppercasefirst(viewset_plural(vs))))
    label === nothing || push!(out, Dict{String,Any}("url" => "", "title" => label))
    out
end

# --- adding, editing, copying ---------------------------------------------------------------------------------------------

"A copy of an object for the copy view's form: its fields (not its key, nor its mixins' state)."
function copy_for_form(@nospecialize(obj))
    T = typeof(obj)
    o = first(copy_cluster(obj))                         # (the copy, and its child objects by the originals)
    if !Juango.natural_pk(T)
        o.pk = nothing
    end
    if is_draftstate_model(T)
        o.live = true; o.has_unpublished_changes = false; o.live_revision_id = nothing; o.first_published_at = nothing
        o.last_published_at = nothing; o.expired = false
    end
    is_revision_model(T) && (o.latest_revision_id = nothing)
    is_lockable_model(T) && (o.locked = false; o.locked_by_id = nothing; o.locked_at = nothing)
    o
end

"""
The JSON of a saved form (Wagtail's `json_success_response`): the key, the new values the page should take (a new child's
id: autosave.jl's `form_field_updates`), the revision; a new object's edit and hydrate URLs; an edited one's partials.
"""
function viewset_json_success(vs::ModelViewSet, req, @nospecialize(obj), form; revision = nothing, creating::Bool = false)
    d = Dict{String,Any}("success" => true, "pk" => obj.pk isa Juango.UUID ? string(obj.pk) : obj.pk, "field_updates" => form_field_updates(form))
    autosave_revision_json!(d, revision)
    if creating
        edit = viewset_url(vs, "edit", obj)
        d["url"] = edit
        d["hydrate_url"] = edit * "?_w_hydrate_create_view=1"
        return Juango.JsonResponse(d)
    end
    json_with_partials(d, render_viewset_partials(vs, req, obj))
end
cf_formsets_pairs(cf::ClusterForm) = collect(pairs(cf.formsets))

publishing_action(req) = !isempty(get(req.POST, "action-publish", ""))

"""
Save a new or edited object as the editor does (Wagtail's CreateAction/EditAction, with PublishRevisionAction): a
draft-state object that's live keeps its row until it's published (a draft is a revision), a new one isn't live; an
object with revisions gets one. Returns the object and the revision (or nothing).
"""
function save_viewset_object!(vs::ModelViewSet, req, form, live_obj; publish::Bool, previous_revision = nothing, overwrite_revision = nothing,
                              clean::Bool = publish || !is_draftstate_model(vs.model))
    T = vs.model
    draft = is_draftstate_model(T)
    obj = if draft && live_obj !== nothing && live_obj.live === true
        save_viewset_form!(form; commit = false)
    else
        o = save_viewset_form!(form; commit = false)
        draft && live_obj === nothing && (o.live = false)
        save!(o)
        (form isa Juango.Form || form isa ClusterForm) && Juango.save_m2m!(form)     # (a plain TaggableManager's tags too)
        o
    end
    rev = nothing
    changed = live_obj === nothing ? true : Juango.has_changed(form)
    is_revision_model(T) && (rev = save_revision!(obj; user = req.user, clean = clean, changed = changed,
                                                  previous_revision = previous_revision, overwrite_revision = overwrite_revision))
    # (Wagtail's CreateAction/EditAction: the entry, then the publication's own; a revert logs itself, as save_revision's)
    if previous_revision === nothing
        log_action(obj, live_obj === nothing ? "wagtail.create" : "wagtail.edit"; user = req.user, revision = rev, content_changed = changed)
    else
        log_revision_saved!(obj, rev, req.user, changed, true, previous_revision, nothing)
    end
    if rev !== nothing && publish && draft
        publish_object_revision!(rev; user = req.user, base = obj, previous_revision = previous_revision)
    end
    obj, rev
end

function viewset_form_context(vs::ModelViewSet, req, form, obj; creating::Bool, kw...)
    T = vs.model
    lock_ = creating ? nothing : object_lock(obj, req.user)
    live_obj = creating ? nothing : get(Dict{Symbol,Any}(kw), :live_object, obj)
    preview = previewable_model(T) && is_previewable(obj)
    latest = creating || !is_revision_model(T) ? nothing : latest_revision_of(something(live_obj, obj))     # (autosave.jl)
    ctx = (; model = T, viewset = vs, autosave_enabled = is_revision_model(T) && autosave_enabled(), autosave_interval = autosave_interval(),
     loaded_revision_id = latest === nothing ? nothing : latest.id, loaded_revision_created_at = revision_created_at_iso(latest), object = obj, form = form, panels = SafeString(render_panel(bound_panels(viewset_edit_handler(vs), req.user), form; instance = obj)),
     multipart = form_has_files(form), model_name = viewset_model_name(vs), header_icon = vs.icon, icon = vs.icon,
     draftstate_enabled = is_draftstate_model(T), revision_enabled = is_revision_model(T), locking_enabled = is_lockable_model(T),
     can_publish = is_draftstate_model(T) && vs_can(vs, req, "publish"), lock = lock_, locked_for_user = lock_ !== nothing && lock_.locked,
     lock_message = lock_ === nothing || lock_.message === nothing ? nothing : SafeString(lock_.message),
     (preview ? preview_panel_context(obj, creating ? viewset_url(vs, "preview_on_add") : viewset_url(vs, "preview_on_edit", obj)) :
                (; preview_enabled = false, preview_url = nothing, preview_modes = Any[]))...,                     # (previews.jl)
     locale_selector = viewset_locale_selector(vs, obj; creating = creating),          # (i18n.jl)
     action_url = creating ? viewset_url(vs, "add") * viewset_locale_query(vs, obj) : get(Dict{Symbol,Any}(kw), :revision, nothing) !== nothing ? req.path :   # (a revert posts to itself)
                  viewset_url(vs, "edit", obj), breadcrumbs = viewset_breadcrumbs(vs, creating ?
                  fmt("New: %(model_name)s", (; model_name = viewset_title_name(vs))) : latest_str(obj)),
     has_schedule = show_schedule_publishing_toggle(plain_form(form)),
     viewset_workflow_context(vs, req, obj, creating, lock_ !== nothing && lock_.locked)...,       # (workflows.jl)
     kw...)
    merge(ctx, snippet_action_menu_context(vs, req, obj, creating, ctx))      # (viewset_features.jl)
end

function viewset_create_view(vs::ModelViewSet, req::Request; copy_from = nothing)
    T = vs.model
    require_vs_permission(vs, req, "add")
    blocked = fmt("Request to create %(model_name)s was blocked by hook.", (; model_name = viewset_model_name(vs)))
    r = hook_response(req, run_vs_hook(vs, "before_create", req, T), blocked)
    r === nothing || return r
    instance = copy_from === nothing ? T() : copy_for_form(copy_from)
    viewset_i18n(vs) && copy_from === nothing && (instance.locale = viewset_locale(vs, req))     # (i18n.jl: ?locale=)
    title = fmt("New: %(model_name)s", (; model_name = viewset_title_name(vs)))
    if req.method == "POST"
        draft = is_draftstate_model(T)
        publish = draft && publishing_action(req) && vs_can(vs, req, "publish")
        wf = viewset_workflow_post(vs, req, nothing)          # (submitting it: workflows.jl; publishing comes first)
        publish && (wf = (; wf..., name = nothing))
        form = viewset_form(vs; data = req.POST, files = req.FILES, instance = instance, deferred = draft && !publish && wf.name === nothing)
        if page_form_valid(form)
            obj, rev = atomic(() -> save_viewset_object!(vs, req, form, nothing; publish = publish, clean = publish || !draft || wf.name !== nothing))
            obj = first(filter(objects(T); pk = obj.pk))
            set_max_order!(vs, obj)                          # (viewset_features.jl: the custom order's last place)
            if wf.name !== nothing
                viewset_workflow_action!(vs, req, obj, wf; creating = true)
                r = run_vs_hook(vs, "after_create", req, obj)
                r === nothing || return r
                return redirect_to(viewset_url(vs, index_view_name(vs)))
            end
            r = run_vs_hook(vs, "after_create", req, obj)
            if wants_json(req)
                is_json_response(r) && return r
                return viewset_json_success(vs, req, obj, form; revision = rev, creating = true)
            end
            r === nothing || return r
            name = (; model_name = viewset_title_name(vs), object = latest_str(obj))
            if publish
                if obj.go_live_at !== nothing && obj.go_live_at > timezone_now()
                    Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' created and scheduled for publishing.", name); fail_silently = true)
                else
                    Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' created and published.", name); fail_silently = true)
                end
            else
                Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' created.", name); fail_silently = true)
            end
            return redirect_to(draft && !publish ? viewset_url(vs, "edit", obj) : viewset_url(vs, index_view_name(vs)))
        end
        wants_json(req) && return json_error("validation_error", gettext("There are validation errors, click save to highlight them."))
        Juango.Messages.error!(req, fmt("The %(model_name)s could not be created due to errors.", (; model_name = viewset_model_name(vs))); fail_silently = true)
        return render_admin(req, viewset_templates(vs, "create"), title;
                            viewset_form_context(vs, req, form, instance; creating = true, has_unsaved_changes = true)...)
    end
    form = viewset_form(vs; instance = instance)
    render_admin(req, viewset_templates(vs, "create"), title; viewset_form_context(vs, req, form, instance; creating = true)...)
end

function viewset_copy_view(vs::ModelViewSet, req::Request; pk)
    vs.copy_view_enabled || throw(Http404("No copy view"))
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "add")
    require_vs_permission(vs, req, "change", "view")         # (the source object: to edit or to view)
    viewset_create_view(vs, req; copy_from = obj)
end

function viewset_edit_view(vs::ModelViewSet, req::Request; pk, revision = nothing)
    T = vs.model
    live_obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "change")
    blocked = fmt("Request to edit %(model_name)s was blocked by hook.", (; model_name = viewset_model_name(vs)))
    r = hook_response(req, run_vs_hook(vs, "before_edit", req, live_obj), blocked)
    r === nothing || return r
    obj = revision !== nothing ? revision_object(revision) : is_revision_model(T) ? latest_revision_as_object(live_obj) : live_obj
    title = fmt("Editing %(model_name)s: %(object)s", (; model_name = viewset_model_name(vs), object = latest_str(live_obj)))
    extras = viewset_edit_extras(vs, req, live_obj, revision)
    if req.method == "POST"
        draft = is_draftstate_model(T)
        # (an autosave that would replace a newer revision: autosave.jl)
        wants_json(req) && is_revision_model(T) && revision_out_of_date(req, latest_revision_of(live_obj)) && return outdated_revision_error()
        wf = viewset_workflow_post(vs, req, live_obj)          # (a workflow action: workflows.jl)
        if wf.name == "cancel_workflow" && (locked_for_user(live_obj, req.user) || !page_form_valid(viewset_form(vs; data = req.POST, files = req.FILES, instance = obj)))
            # (the submitter may cancel even when the object is locked for them, or the form invalid: Wagtail's form_invalid)
            viewset_workflow_action!(vs, req, live_obj, wf)
            form = viewset_form(vs; data = req.POST, files = req.FILES, instance = obj)
            page_form_valid(form)
            return render_admin(req, viewset_templates(vs, "edit"), title;
                                viewset_form_context(vs, req, form, obj; creating = false, has_unsaved_changes = true,
                                                     viewset_edit_extras(vs, req, live_obj, revision)...)...)
        end
        if wf.unavailable && wf.name === nothing && !locked_for_user(live_obj, req.user)
            msg = gettext("The workflow action could not be performed as the workflow state has changed.")
            wants_json(req) && return json_error("workflow_action_unavailable", msg)
            Juango.Messages.error!(req, msg; fail_silently = true)
            form = viewset_form(vs; data = req.POST, files = req.FILES, instance = obj)
            page_form_valid(form)
            return render_admin(req, viewset_templates(vs, "edit"), title;
                                viewset_form_context(vs, req, form, obj; creating = false, has_unsaved_changes = true, extras...)...)
        end
        if locked_for_user(live_obj, req.user)
            wants_json(req) && return json_error("locked", fmt("The %(model_name)s could not be saved as it is locked", (; model_name = viewset_model_name(vs))))
            Juango.Messages.error!(req, fmt("The %(model_name)s could not be saved as it is locked", (; model_name = viewset_model_name(vs))); fail_silently = true)
            form = viewset_form(vs; data = req.POST, files = req.FILES, instance = obj)
            page_form_valid(form)
            return render_admin(req, viewset_templates(vs, "edit"), title;
                                viewset_form_context(vs, req, form, obj; creating = false, has_unsaved_changes = true, extras...)...)
        end
        publish = draft && publishing_action(req) && vs_can(vs, req, "publish")
        publish && (wf = (; wf..., name = nothing))           # (publishing comes first: Wagtail's action order)
        form = viewset_form(vs; data = req.POST, files = req.FILES, instance = obj, deferred = draft && !publish && wf.name === nothing)
        if page_form_valid(form)
            # (overwriting the revision an earlier autosave made, if the form says so: autosave.jl)
            saved = try
                atomic() do
                    ow = is_revision_model(T) ? overwrite_revision_of(req, live_obj) : nothing
                    save_viewset_object!(vs, req, form, live_obj; publish = publish, previous_revision = revision, overwrite_revision = ow,
                                         clean = publish || !draft || wf.name !== nothing)
                end
            catch e
                e isa Juango.PermissionDenied || rethrow()
                wants_json(req) && return json_error("invalid_revision", e.msg)
                Juango.Messages.error!(req, e.msg; fail_silently = true)
                return render_admin(req, viewset_templates(vs, "edit"), title;
                                    viewset_form_context(vs, req, form, obj; creating = false, has_unsaved_changes = true, extras...)...)
            end
            saved, rev = saved
            fresh = first(filter(objects(T); pk = saved.pk))
            if wf.name !== nothing
                viewset_workflow_action!(vs, req, fresh, wf)
                r = run_vs_hook(vs, "after_edit", req, fresh)
                r === nothing || return r
                # (cancelling stays in the editor; the others go back to the listing: Wagtail's get_success_url)
                return redirect_to(wf.name == "cancel_workflow" ? viewset_url(vs, "edit", fresh) : viewset_url(vs, index_view_name(vs)))
            end
            r = run_vs_hook(vs, "after_edit", req, fresh)
            if wants_json(req)
                is_json_response(r) && return r
                return viewset_json_success(vs, req, fresh, form; revision = rev)
            end
            r === nothing || return r
            name = (; model_name = viewset_title_name(vs), object = latest_str(fresh))
            if publish
                if fresh.go_live_at !== nothing && fresh.go_live_at > timezone_now()
                    msg = fresh.live === true ? "%(model_name)s '%(object)s' is live and this version has been scheduled for publishing." :
                                               "%(model_name)s '%(object)s' has been scheduled for publishing."
                    Juango.Messages.success!(req, fmt(msg, name); fail_silently = true)
                else
                    Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' updated and published.", name); fail_silently = true)
                end
            else
                Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' updated.", name); fail_silently = true)
            end
            return redirect_to(draft && !publish ? viewset_url(vs, "edit", fresh) : viewset_url(vs, index_view_name(vs)))
        end
        wants_json(req) && return json_error("validation_error", gettext("There are validation errors, click save to highlight them."))
        Juango.Messages.error!(req, fmt("The %(model_name)s could not be saved due to errors.", (; model_name = viewset_model_name(vs))); fail_silently = true)
        return render_admin(req, viewset_templates(vs, "edit"), title;
                            viewset_form_context(vs, req, form, obj; creating = false, has_unsaved_changes = true, extras...)...)
    end
    revision === nothing && hydrating(req) && return render_viewset_partials(vs, req, live_obj)    # (a create view that autosaved: autosave.jl)
    form = viewset_form(vs; instance = obj)
    sessions = editing_sessions_module(req, live_obj; revision = is_revision_model(T) ? latest_revision_of(live_obj) : nothing)   # (editing_sessions.jl)
    render_admin(req, viewset_templates(vs, "edit"), title; viewset_form_context(vs, req, form, obj; creating = false, editing_sessions = sessions, extras...)...)
end

"What the edit view shows of an object besides its form: its status, schedule, lock, and the views it links to."
function viewset_edit_extras(vs::ModelViewSet, req, @nospecialize(live_obj), revision)
    T = vs.model
    draft = is_draftstate_model(T)
    sr = draft ? scheduled_revision(live_obj) : nothing
    (; live_object = live_obj, revision = revision, object_status = draft ? object_status_string(live_obj) : nothing,
     header_title_prefix = fmt("Editing %(model_name)s: ", (; model_name = viewset_model_name(vs))), header_subtitle = latest_str(live_obj),
     scheduled_revision = sr, delete_url = vs_can(vs, req, "delete") ? viewset_url(vs, "delete", live_obj) : nothing,
     unpublish_url = draft && revision === nothing && live_obj.live === true && vs_can(vs, req, "publish") ? viewset_url(vs, "unpublish", live_obj) : nothing,
     unschedule_url = sr !== nothing && vs_can(vs, req, "publish") ? viewset_url(vs, "revisions_unschedule", live_obj; revision_id = sr.id) : nothing,
     lock_url = is_lockable_model(T) && can_lock_object(vs, req, live_obj) ? viewset_url(vs, "lock", live_obj) : nothing,
     unlock_url = is_lockable_model(T) && can_unlock_object(vs, req, live_obj) ? viewset_url(vs, "unlock", live_obj) : nothing,
     # (the status panel's lock: Wagtail's lock `get_locked_by` and `get_description`, workflows.jl)
     (is_lockable_model(T) ? editor_lock_status(req, live_obj, can_lock_object(vs, req, live_obj)) :
                             (; lock_locked_by = nothing, lock_description = nothing))...,
     history_url = viewset_url(vs, "history", live_obj),
     inspect_url = vs.inspect_view_enabled ? viewset_url(vs, "inspect", live_obj) : nothing,
     copy_url = vs.copy_view_enabled && vs_can(vs, req, "add") ? viewset_url(vs, "copy", live_obj) : nothing)
end

# --- deleting, inspecting -------------------------------------------------------------------------------------------------

function viewset_delete_view(vs::ModelViewSet, req::Request; pk)
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "delete")
    r = run_vs_hook(vs, "before_delete", req, Any[obj])
    r === nothing || return r
    usage = usage_summary(obj, viewset_url(vs, "usage", obj))     # (usage.jl: a protected reference refuses the delete)
    if req.method == "POST"
        usage.is_protected && throw(Juango.PermissionDenied())
        name = (; model_name = viewset_title_name(vs), object = latest_str(obj))
        atomic() do
            log_action(obj, "wagtail.delete"; user = req.user, deleted = true)     # (before: while it exists)
            Juango.delete!(obj)
        end
        Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' deleted.", name); fail_silently = true)
        r = run_vs_hook(vs, "after_delete", req, Any[obj])
        r === nothing || return r
        return redirect_to(something(next_url(req), viewset_url(vs, index_view_name(vs))))
    end
    render_admin(req, viewset_templates(vs, "delete"; default = "generic/confirm_delete.html"), fmt("Delete %(model_name)s", (; model_name = viewset_model_name(vs)));
                 model = vs.model, object = obj, object_title = latest_str(obj), model_name = viewset_model_name(vs), header_icon = vs.icon,
                 action_url = viewset_url(vs, "delete", obj), next = next_url(req), cancel_url = viewset_url(vs, "edit", obj),
                 breadcrumbs = viewset_breadcrumbs(vs, latest_str(obj)), usage...)
end

"An object's usage (Wagtail's ModelViewSet usage view, the snippets' with the latest draft's title): for users who may change the model."
function viewset_usage_view(vs::ModelViewSet, req::Request; pk)
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "change")
    title = latest_str(obj)
    bs = viewset_breadcrumbs(vs, title)
    bs[end]["url"] = viewset_url(vs, "edit", obj)
    push!(bs, Dict{String,Any}("url" => "", "title" => gettext("Usage"), "sublabel" => title))
    render_usage_view(req, obj; usage_url = viewset_url(vs, "usage", obj), title = title, header_icon = vs.icon,
                      edit_url = viewset_url(vs, "edit", obj), breadcrumbs = bs)
end

"The inspect view's fields (Wagtail's `inspect_view_fields`): the viewset's, else every field but the key and the excluded ones."
function inspect_fields(vs::ModelViewSet)
    T = vs.model
    vs.inspect_view_fields === nothing || return Symbol[Symbol(f) for f in vs.inspect_view_fields]
    Symbol[f.name for f in all_fields(T) if !(f.primary_key && Juango.is_auto_field(f)) && !(f.name === :id && f.primary_key) &&
                                         !(f.name in vs.inspect_view_fields_exclude) && !(f.kind === :o2o && f.name === parent_accessor(T))]
end
function inspect_field_row(vs::ModelViewSet, @nospecialize(obj), n)
    f = Juango.findfield(modelmeta(vs.model), n)
    Dict{String,Any}("label" => f === nothing ? uppercasefirst(replace(string(n), "_" => " ")) : uppercasefirst(Juango.label(f)),
                     "value" => inspect_value(vs, obj, n))
end
"""
A value as the inspect view shows it (Wagtail's InspectView `get_field_display_value`): an image as its rendition, a
document as a link with its type and size, related objects (a manager, a queryset) joined, a method of the object called,
a choice's label, `None` for nothing.
"""
function inspect_value(vs::ModelViewSet, @nospecialize(obj), n)
    v = column_value(vs, list_column(vs, n), obj)
    v isa Function && (v = v(obj))
    v === nothing && return "None"
    if v isa AbstractImage
        return SafeString(img_tag(get_rendition_or_not_found(v, "max-400x400")))
    elseif v isa AbstractDocument
        size = try v.file.size catch; nothing end
        return SafeString("<a href=\"" * hesc(document_url(v)) * "\">" * hesc(string(v.title)) * "</a> <span class=\"meta\">" *
                          hesc(uppercase(document_file_extension(v))) * (size === nothing ? "" : ", " * string(size) * "\u00a0bytes") * "</span>")
    elseif v isa Juango.QuerySet || v isa AbstractVector
        return join((v2 isa Juango.Model ? latest_str(v2) : string(v2) for v2 in collect(v)), ", ")
    end
    listing_value_text(v)
end
function viewset_inspect_view(vs::ModelViewSet, req::Request; pk)
    vs.inspect_view_enabled || throw(Http404("No inspect view"))
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "add", "change", "delete", "view")
    T = vs.model
    fields = Any[inspect_field_row(vs, obj, n) for n in inspect_fields(vs)]
    render_admin(req, viewset_templates(vs, "inspect"; default = "generic/inspect.html"), latest_str(obj); model = T, object = obj, fields = fields, header_icon = vs.icon,
                 edit_url = vs_can(vs, req, "change") ? viewset_url(vs, "edit", obj) : nothing,
                 delete_url = vs_can(vs, req, "delete") ? viewset_url(vs, "delete", obj) : nothing,
                 breadcrumbs = viewset_breadcrumbs(vs, latest_str(obj)))
end

# --- drafts, revisions, locks, previews ----------------------------------------------------------------------------------

function viewset_unpublish_view(vs::ModelViewSet, req::Request; pk)
    obj = viewset_object(vs, req, pk)
    is_draftstate_model(vs.model) || throw(Http404("Not a draft-state model"))
    require_vs_permission(vs, req, "publish")
    if req.method == "POST"
        r = run_hook("before_unpublish", req, obj)         # (Wagtail's generic hooks, any model's)
        r === nothing || return r
        unpublish!(obj; user = req.user)
        r = run_hook("after_unpublish", req, obj)
        r === nothing || return r
        Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' unpublished.", (; model_name = viewset_title_name(vs), object = latest_str(obj)));
                                 fail_silently = true)
        return redirect_to(something(next_url(req), viewset_url(vs, index_view_name(vs))))
    end
    render_admin(req, "generic/confirm_unpublish.html", fmt("Unpublish %(model_name)s", (; model_name = viewset_model_name(vs)));
                 model = vs.model, object = obj, object_title = latest_str(obj), model_name = viewset_model_name(vs), header_icon = vs.icon,
                 action_url = viewset_url(vs, "unpublish", obj), next = next_url(req), breadcrumbs = viewset_breadcrumbs(vs, latest_str(obj)))
end

"A revision of an object, or a 404."
function object_revision(@nospecialize(obj), revision_id)
    i = tryparse(Int, string(revision_id))
    r = i === nothing ? nothing : first(filter(object_revisions(obj); id = i))
    r === nothing && throw(Http404("No revision $revision_id"))
    r
end

"The edit view with a revision's values (Wagtail's RevisionsRevertView): saving it makes a new revision of them."
function viewset_revisions_revert_view(vs::ModelViewSet, req::Request; pk, revision_id)
    is_revision_model(vs.model) || throw(Http404("Not a revision model"))
    obj = viewset_object(vs, req, pk)
    rev = object_revision(obj, revision_id)
    if req.method == "GET"
        vs_can(vs, req, "change") &&
            Juango.Messages.warning!(req, SafeString(fmt("You are viewing a previous version of this %(model_name)s from <b>%(created_at)s</b> by %(user)s",
                                              (; model_name = hesc(viewset_title_name(vs)), created_at = hesc(listing_value_text(rev.created_at)),
                                               user = rev.user_id === nothing ? "" : hesc(user_display_name(rev.user))))); fail_silently = true)
    end
    viewset_edit_view(vs, req; pk = pk, revision = rev)
end

"A revision's preview (Wagtail's RevisionsView): the object as it was, its preview template."
function viewset_revisions_view(vs::ModelViewSet, req::Request; pk, revision_id)
    (is_revision_model(vs.model) && previewable_model(vs.model)) || throw(Http404("No revision previews"))
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "change", "publish")
    o = revision_object(object_revision(obj, revision_id))
    userbar_preview_object!(req, obj)                     # (userbar.jl: the userbar's edit link)
    serve_object_preview(o, req, preview_mode_of(req, o))
end

"Cancel a revision's scheduled publication (Wagtail's RevisionsUnschedule)."
function viewset_revisions_unschedule_view(vs::ModelViewSet, req::Request; pk, revision_id)
    is_draftstate_model(vs.model) || throw(Http404("Not a draft-state model"))
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "publish")
    rev = object_revision(obj, revision_id)
    if req.method == "POST"
        rev.approved_go_live_at = nothing
        save!(rev; update_fields = [:approved_go_live_at])
        Juango.Messages.success!(req, fmt("Version %(revision_id)s of \"%(object)s\" unscheduled.",
                                          (; revision_id = rev.id, object = latest_str(obj))); fail_silently = true)
        return redirect_to(something(next_url(req), viewset_url(vs, "history", obj)))
    end
    render_admin(req, "generic/confirm_unschedule.html", fmt("Unschedule %(model_name)s", (; model_name = viewset_model_name(vs)));
                 object = obj, revision = rev, object_title = latest_str(obj), action_url = req.path, next = next_url(req),
                 breadcrumbs = viewset_breadcrumbs(vs, latest_str(obj)))
end

function viewset_lock_view(vs::ModelViewSet, req::Request; pk, unlock::Bool = false)
    is_lockable_model(vs.model) || throw(Http404("Not a lockable model"))
    obj = viewset_object(vs, req, pk)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    name = (; model_name = viewset_title_name(vs), object = latest_str(obj))
    # (locking a locked object, or unlocking an unlocked one, changes nothing: as Wagtail's)
    if unlock
        obj.locked === true && !can_unlock_object(vs, req, obj) && throw(Juango.PermissionDenied())
        if obj.locked === true
            unlock_page!(obj)
            log_action(obj, "wagtail.unlock"; user = req.user)
            Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' is now unlocked.", name); fail_silently = true)
        end
    else
        vs_can(vs, req, "lock") || throw(Juango.PermissionDenied())
        if obj.locked !== true
            lock_page!(obj, req.user)
            log_action(obj, "wagtail.lock"; user = req.user)
            Juango.Messages.success!(req, fmt("%(model_name)s '%(object)s' is now locked.", name); fail_silently = true)
        end
    end
    redirect_to(something(next_url(req), viewset_url(vs, "edit", obj)))
end
viewset_unlock_view(vs::ModelViewSet, req::Request; pk) = viewset_lock_view(vs, req; pk = pk, unlock = true)

"The preview mode a request asks for (`?mode=`), else the object's default."
preview_mode_of(req, @nospecialize(obj)) = (m = get(req.GET, "mode", nothing); m === nothing ? default_preview_mode(obj) : String(m))

"""
The editor's preview of an object (Wagtail's PreviewOnCreate/PreviewOnEdit): a POST keeps the form's data when it's
valid and answers `{is_valid, is_available}` (the last valid data stays available); a GET shows the object with that
data, with its preview template in `?mode=`, or a page saying it's not available.
"""
viewset_preview_view(vs::ModelViewSet, req::Request; pk = nothing) = preview_frame_sameorigin(req, viewset_preview_response(vs, req; pk))
function viewset_preview_response(vs::ModelViewSet, req::Request; pk = nothing)
    T = vs.model
    previewable_model(T) || throw(Http404("Not previewable"))
    live_obj = pk === nothing ? nothing : viewset_object(vs, req, pk)
    require_vs_permission(vs, req, pk === nothing ? "add" : "change")
    key = PreviewTarget(T, live_obj === nothing ? nothing : Juango.pk_string(live_obj))   # (form_state.jl)
    req.method == "DELETE" && return clear_preview_data(req, key)
    base() = live_obj === nothing ? T() : is_revision_model(T) ? latest_revision_as_object(live_obj) : live_obj
    if req.method == "POST"
        form = viewset_form(vs; data = req.POST, files = req.FILES, instance = base(), deferred = true)
        valid = page_form_valid(form)
        valid && store_preview_data!(req, key, post_pairs(req.POST))
        return Juango.JsonResponse(Dict("is_valid" => valid, "is_available" => preview_data(req, key) !== nothing))
    end
    data = preview_data(req, key)
    unavailable() = render(req, ADMIN_TEMPLATES * "generic/preview_error.html", admin_context(req, gettext("Preview not available")))
    data === nothing && return unavailable()
    form = viewset_form(vs; data = pairs_post(data), instance = base(), deferred = true)
    page_form_valid(form) || return unavailable()
    obj = save!(form; commit = false)
    serve_object_preview(obj, req, preview_mode_of(req, obj))
end

# --- the URLs ----------------------------------------------------------------------------------------------------------

"A viewset's view as an editor view: `f(vs, req; kw...)` (a struct, not a closure: one compiled method for every viewset)."
struct ViewSetView
    f::Any
    vs::ModelViewSet
end
(v::ViewSetView)(req; kw...) = v.f(v.vs, req; kw...)

"""
The path converter of a viewset's keys (Wagtail's `pk_path_converter`): `int` for an integer key, `uuid` for a UUID one,
else `str` (a key that doesn't match is a 404, and doesn't reverse).
"""
function viewset_pk_converter(vs::ModelViewSet)
    k = Juango.pk_kind(vs.model)
    k === :uuid && return "uuid"
    (Juango.is_auto_pk(k) || k in Juango.INT_KINDS) && return "int"
    "str"
end

function viewset_patterns(vs::ModelViewSet)
    v(f) = cms_view(ViewSetView(f, vs))
    snippet = vs.templates == "snippets"
    pk = "<" * viewset_pk_converter(vs) * ":pk>"
    ps = Any[
        Juango.path("", v(viewset_index_view); name = index_view_name(vs)),
        Juango.path("results/", v(viewset_index_results_view); name = index_view_name(vs) * "_results"),
        Juango.path(snippet ? "add/" : "new/", v(viewset_create_view); name = "add"),
        Juango.path("edit/$pk/", v(viewset_edit_view); name = "edit"),
        Juango.path("delete/$pk/", v(viewset_delete_view); name = "delete"),
        Juango.path("copy/$pk/", v(viewset_copy_view); name = "copy"),
        Juango.path("usage/$pk/", v(viewset_usage_view); name = "usage"),
    ]
    # (the inspect view only when it's enabled, the reorder view with a custom order, as Wagtail's)
    vs.inspect_view_enabled && push!(ps, Juango.path("inspect/$pk/", v(viewset_inspect_view); name = "inspect"))
    vs.sort_order_field === nothing || push!(ps, Juango.path("reorder/<str:pk>/", v(viewset_reorder_view); name = "reorder"))
    T = vs.model
    if previewable_model(T)
        push!(ps, Juango.path("preview/", v(viewset_preview_view); name = "preview_on_add"),
              Juango.path("preview/<str:pk>/", v(viewset_preview_view); name = "preview_on_edit"))
    end
    if is_revision_model(T)
        push!(ps, Juango.path("history/<str:pk>/revisions/<int:revision_id>/revert/", v(viewset_revisions_revert_view); name = "revisions_revert"),
              Juango.path("history/<str:pk>/revisions/<int:revision_id>/view/", v(viewset_revisions_view); name = "revisions_view"),
              Juango.re_path(raw"^history/(?P<pk>.+)/revisions/compare/(?P<revision_id_a>live|earliest|\d+)\.\.\.(?P<revision_id_b>live|latest|\d+)/$",
                             v(viewset_revisions_compare_view); name = "revisions_compare"))
    end
    if is_draftstate_model(T)
        push!(ps, Juango.path("unpublish/<str:pk>/", v(viewset_unpublish_view); name = "unpublish"),
              Juango.path("revisions/<str:pk>/unschedule/<int:revision_id>/", v(viewset_revisions_unschedule_view); name = "revisions_unschedule"))
    end
    if is_lockable_model(T)
        push!(ps, Juango.path("lock/<str:pk>/", v(viewset_lock_view); name = "lock"),
              Juango.path("unlock/<str:pk>/", v(viewset_unlock_view); name = "unlock"))
    end
    # (Wagtail's ModelViewSet and SnippetViewSet history views: history.jl)
    push!(ps, Juango.path("history/<str:pk>/", v(viewset_history_view); name = "history"),
          Juango.path("history-results/<str:pk>/", v(viewset_history_results_view); name = "history_results"))
    append!(ps, viewset_workflow_patterns(vs, v))       # (workflows.jl)
    ps
end
