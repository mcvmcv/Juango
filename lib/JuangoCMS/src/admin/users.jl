# Users and groups in the editor (Wagtail's wagtail.users): listing, adding, editing and deleting users and groups, in the
# Settings menu. A group's page shows its model permissions (the `register_permissions` hooks' permissions, as a table
# by model, Wagtail's `format_permissions`) and its permission panels: the page permissions formset (GroupPagePermission
# per page), then each `register_group_permission_panel` hook's panel: collection-management permissions, image and
# document permissions per collection (GroupCollectionPermission), and a site setting's sites (GroupSitePermission).
# Their URLs are the editor's, in Wagtail's namespaces: `cmsadmin:wagtailusers_users:index`, `:add`, `:edit`, `:delete`
# and the same for `wagtailusers_groups`.
#
#     register_hook!("register_group_permission_panel") do
#         (; data = nothing, instance = nothing) -> MyPanel(...)   # panel_is_valid, panel_save!, panel_html methods
#     end

user_permission_policy() = ModelPermissionPolicy(Juango.get_user_model())
group_permission_policy() = ModelPermissionPolicy(Juango.Group)
users_url(view; kw...) = admin_url("wagtailusers_users:" * view; kw...)
groups_url(view; kw...) = admin_url("wagtailusers_groups:" * view; kw...)
require_policy_permission(p, req, actions...) =
    user_has_any_permission(p, req.user, collect(String, actions)) || throw(Juango.PermissionDenied())
"An object of a model by key (404 when there's none)."
function users_admin_object(@nospecialize(T), pk)
    k = pk isa Integer ? pk : tryparse(Int, string(pk))
    o = k === nothing ? nothing : first(filter(objects(T); id = k))
    o === nothing && throw(Http404("No $(nameof(T)) with id $pk"))
    o
end
"A form's submitted or initial values of a field, as text (a multiple choice's keys)."
function form_values(form, name)
    v = Juango.display_value(form[name])
    v === nothing && return String[]
    v isa AbstractVector ? String[string(x) for x in v] : String[string(v)]
end
"The query string of the request with some parameters changed (nothing: left out)."
function users_query_with(req, changes...)
    d = Dict{String,Any}(string(k) => v for (k, v) in pairs(req.GET))
    for (k, v) in changes
        v === nothing ? delete!(d, k) : (d[k] = string(v))
    end
    isempty(d) ? "" : "?" * join([Juango.urlquote(k) * "=" * Juango.urlquote(string(v)) for (k, v) in sort!(collect(d))], "&")
end

# --- the menu items and the hooks -------------------------------------------------------------------------------------

users_menu_item(req) = MenuItem(gettext("Users"), () -> users_url("index"); name = "users", icon_name = "user", order = 600,
                                is_shown = r -> user_has_any_permission(user_permission_policy(), r.user, ["add", "change", "delete"]))
groups_menu_item(req) = MenuItem(gettext("Groups"), () -> groups_url("index"); name = "groups", icon_name = "group", order = 601,
                                 is_shown = r -> user_has_any_permission(group_permission_policy(), r.user, ["add", "change", "delete"]))

"The permissions the editor's apps register for the group editor (Wagtail's `register_permissions` hooks)."
function cms_registered_permissions()
    P = objects(Juango.Permission)
    q = Q(codename = "access_admin", content_type = get_for_model(Page).id)
    for (T, codes) in ((Juango.get_user_model(), ("add", "change", "delete")), (Juango.Group, ("add", "change", "delete")),
                       (Workflow, ("add", "change", "delete")), (CMSTask, ("add", "change", "delete")))
        q = q | Q(content_type = get_for_model(T).id, codename__in = [c * "_" * model_name_of(T) for c in codes])
    end
    Juango.is_installed("cmsredirects") &&
        (q = q | Q(content_type = get_for_model(Redirect).id, codename__in = ["add_redirect", "change_redirect", "delete_redirect"]))
    # (a viewset's model, snippets included: all its permissions, as Wagtail's ModelViewSet registers them)
    for vs in VIEWSETS
        q = q | Q(content_type = get_for_model(vs.model).id)
    end
    filter(P, q)
end

"The permissions the group editor offers: the `register_permissions` hooks' (each a queryset of permissions)."
function registered_permissions()
    ids = Set{Int}()
    for f in get_hooks("register_permissions")
        qs = f()
        qs === nothing || union!(ids, Int[i for i in Juango.values_list(qs, :id; flat = true)])
    end
    order_by(filter(objects(Juango.Permission); id__in = collect(ids)), "content_type__app_label", "content_type__model", "codename")
end

"The group editor's permission panels after the page permissions (Wagtail's `register_group_permission_panel` hooks)."
function builtin_group_permission_panels()
    Any[collection_management_panel_class, image_permissions_panel_class, document_permissions_panel_class, site_settings_panel_classes]
end

"Register the users and groups admin's menu items, permissions and permission panels (once): from the cms app's `ready`."
function register_users_admin!()
    for (f, order) in ((users_menu_item, 600), (groups_menu_item, 601))
        any(g -> g === f, get_hooks("register_settings_menu_item")) || register_hook!(f, "register_settings_menu_item"; order = order)
    end
    any(g -> g === cms_registered_permissions, get_hooks("register_permissions")) || register_hook!(cms_registered_permissions, "register_permissions")
    for f in builtin_group_permission_panels()
        any(g -> g === f, get_hooks("register_group_permission_panel")) || register_hook!(f, "register_group_permission_panel")
    end
    nothing
end

# --- the permission panels ------------------------------------------------------------------------------------------------

"""
A panel of the group editor (Wagtail's permission panel formsets and forms): `panel_is_valid(p)`, `panel_save!(p, group)`
(after the group is saved), `panel_html(p)`, and `panel_non_form_errors(p)`.
"""
abstract type GroupPermissionPanel end
panel_non_form_errors(p::GroupPermissionPanel) = String[]

"The formset's management form, marked for the formset script (Wagtail's w-formset controller)."
formset_management_html(fs) =
    replace(string(Juango.management_form(fs)), "id=\"id_" * fs.prefix * "-TOTAL_FORMS\"" =>
            "id=\"id_" * fs.prefix * "-TOTAL_FORMS\" data-w-formset-target=\"totalFormsInput\"")
function formset_errors_html(fs)
    es = collect(Juango.non_form_errors(fs))
    isempty(es) ? "" : "<p class=\"error-message\">" * join("<span>" * hesc(e) * "</span>" for e in es) * "</p>"
end
"Wagtail's `w-formset` panel: a table of rows, an empty row template and an add button."
function formset_panel_html(fs, id, heading, head_cells, row_html, add_label)
    io = IOBuffer()
    print(io, "<section class=\"w-panel\" id=\"", hesc(id), "\" data-controller=\"w-formset\"><h2 class=\"w-panel__heading\">", hesc(heading), "</h2>")
    print(io, formset_management_html(fs), formset_errors_html(fs))
    print(io, "<table class=\"listing\"><thead><tr>", head_cells, "<th></th></tr></thead><tbody id=\"id_", hesc(fs.prefix),
          "-FORMS\" data-w-formset-target=\"forms\">")
    for f in fs.forms
        deleted = !isempty(form_values(f, :DELETE)) && form_values(f, :DELETE)[1] in ("on", "true", "1", "True")
        print(io, "<tr id=\"inline_child_", hesc(f.prefix), "\"", deleted ? " hidden data-w-formset-target=\"deleted\"" : " data-w-formset-target=\"child\"", ">",
              row_html(f), "</tr>")
    end
    ef = Juango.empty_form(fs)
    print(io, "</tbody></table><template id=\"id_", hesc(fs.prefix), "-EMPTY_FORM_TEMPLATE\" data-w-formset-target=\"template\">",
          "<tr id=\"inline_child_", hesc(ef.prefix), "\" data-w-formset-target=\"child\">", row_html(ef), "</tr></template>")
    print(io, "<p class=\"add\"><button class=\"button bicolor button--icon\" id=\"id_", hesc(fs.prefix),
          "-ADD\" value=\"Add\" type=\"button\" data-action=\"w-formset#add\">", hesc(add_label), "</button></p></section>")
    String(take!(io))
end
"A row's delete checkbox (hidden) and button."
function formset_delete_html(f)
    i = findfirst(x -> x.name === :DELETE, f.fields)
    i === nothing && return "<td></td>"
    name = Juango.html_name(f, f.fields[i])
    checked = !isempty(form_values(f, :DELETE)) && form_values(f, :DELETE)[1] in ("on", "true", "1", "True")
    "<td><input type=\"checkbox\" name=\"" * hesc(name) * "\" id=\"id_" * hesc(name) * "\" data-w-formset-target=\"deleteInput\" hidden" *
        (checked ? " checked" : "") * "><button type=\"button\" class=\"button button-small button-secondary no\" data-action=\"w-formset#delete\">" *
        hesc(gettext("Delete")) * "</button></td>"
end
"The checkboxes of a permissions field, one cell each (`cells`: (value, title) pairs)."
function permission_cells_html(f, cells)
    sel = Set(form_values(f, :permissions))
    name = Juango.html_name(f, f.fields[findfirst(x -> x.name === :permissions, f.fields)])
    join("<td><input type=\"checkbox\" name=\"" * hesc(name) * "\" value=\"" * hesc(v) * "\" title=\"" * hesc(t) * "\"" *
         (v in sel ? " checked" : "") * "></td>" for (v, t) in cells)
end
"A form's errors, as a list."
function form_row_errors_html(f)
    es = String[e for (k, vs) in f.errors for e in vs]
    isempty(es) ? "" : "<ul class=\"error-message\">" * join("<li>" * hesc(e) * "</li>" for e in es) * "</ul>"
end
"Whether a formset's form was left out: deleted, or a blank extra form."
formset_form_skipped(fs, f) = Juango.is_deleted(fs, f) || !haskey(f.cleaned_data, Symbol(keys_field(fs)))
keys_field(fs) = startswith(fs.prefix, "page_permissions") ? :page : :collection

"""
The page permissions formset (Wagtail's GroupPagePermissionFormSet): one form per page, its permissions as checkboxes
(their codenames: `add_page`, `change_page`, ...). Two forms for one page are refused.
"""
struct PagePermissionFormSet <: GroupPermissionPanel
    formset::Any
    instance::Any
end
page_permission_queryset() = order_by(filter(objects(Juango.Permission); content_type = get_for_model(Page).id,
                                             codename__in = [t * "_page" for t in PAGE_PERMISSION_TYPES]), "codename")
const PAGE_PERMISSION_LABELS = Dict("add" => ("Add", "Add/edit pages you own"), "change" => ("Edit", "Edit any page"),
                                    "publish" => ("Publish", "Publish any page"), "bulk_delete" => ("Bulk delete", "Delete pages with children"),
                                    "lock" => ("Lock", "Lock/unlock pages you've locked"), "unlock" => ("Unlock", "Unlock any page"))
function page_permissions_form(data = nothing; prefix = "", initial = Dict{Symbol,Any}(), kw...)
    Juango.Form(Pair{Symbol,Any}[
        :page => Juango.ModelChoiceField(objects(Page); label = gettext("Page"), widget = AdminPageChooser(; can_choose_root = true, show_edit_link = false)),
        :permissions => Juango.ModelMultipleChoiceField(page_permission_queryset(); to_field_name = :codename, required = false,
                                                        widget = Juango.CheckboxSelectMultiple())];
        data = data, prefix = prefix, initial = initial, name = "PagePermissionsForm", kw...)
end
function PagePermissionFormSet(; data = nothing, instance = nothing, prefix = "page_permissions")
    initial = Any[]
    if instance !== nothing && instance.id !== nothing
        by_page = Dict{Int,Vector{Any}}()
        order = Int[]
        for gp in order_by(select_related(filter(objects(GroupPagePermission); group_id = instance.id), :page, :permission), "page__path", "id")
            haskey(by_page, gp.page_id) || (push!(order, gp.page_id); by_page[gp.page_id] = Any[])
            push!(by_page[gp.page_id], gp)
        end
        for pid in order
            push!(initial, Dict{Symbol,Any}(:page => by_page[pid][1].page, :permissions => Any[gp.permission for gp in by_page[pid]]))
        end
    end
    F = Juango.formset_factory(page_permissions_form; extra = 0, can_delete = true, name = "GroupPagePermissionFormSet",
                               clean = fs -> duplicate_keys_check(fs, :page, gettext("You cannot have multiple permission records for the same page.")))
    PagePermissionFormSet(F(data; initial = initial, prefix = prefix), instance)
end
"A formset's check that no two of its forms name the same page or collection (Wagtail's formsets' `clean`)."
function duplicate_keys_check(fs, key, msg)
    any(f -> !isempty(f.errors), fs.forms) && return
    ks = [f.cleaned_data[key].id for f in fs.forms if !Juango.is_deleted(fs, f) && get(f.cleaned_data, key, nothing) !== nothing]
    length(unique(ks)) == length(ks) || Juango.add_error!(fs, msg)
    nothing
end
panel_is_valid(p::Union{PagePermissionFormSet}) = Juango.is_valid(p.formset)
panel_non_form_errors(p::PagePermissionFormSet) = collect(String, Juango.non_form_errors(p.formset))
"The (object, permission) pairs a formset's forms tick."
function formset_records(fs, key)
    out = Set{Tuple{Int,Int}}()
    for f in fs.forms
        Juango.is_deleted(fs, f) && continue
        o = get(f.cleaned_data, key, nothing)
        o === nothing && continue
        for p in something(get(f.cleaned_data, :permissions, nothing), Any[])
            push!(out, (o.id, p.id))
        end
    end
    out
end
function panel_save!(p::PagePermissionFormSet, group)
    want = formset_records(p.formset, :page)
    atomic() do
        for gp in filter(objects(GroupPagePermission); group_id = group.id)
            (gp.page_id, gp.permission_id) in want ? delete!(want, (gp.page_id, gp.permission_id)) : delete!(gp)
        end
        for (pid, permid) in want
            create(GroupPagePermission; group_id = group.id, page_id = pid, permission_id = permid)
        end
    end
end
function panel_html(p::PagePermissionFormSet)
    perms = collect(page_permission_queryset())
    labels(c) = get(PAGE_PERMISSION_LABELS, replace(c, "_page" => ""), (c, c))
    head = "<th>" * hesc(gettext("Page")) * "</th>" * join("<th title=\"" * hesc(gettext(labels(x.codename)[2])) * "\">" *
                                                         hesc(gettext(labels(x.codename)[1])) * "</th>" for x in perms)
    row(f) = "<td>" * string(Juango.widget_html(Juango.BoundField(f, f.fields[1]))) * form_row_errors_html(f) * "</td>" *
             permission_cells_html(f, [(x.codename, labels(x.codename)[2]) for x in perms]) * formset_delete_html(f)
    formset_panel_html(p.formset, "page-permissions-section", gettext("Page permissions"), head, row, gettext("Add a page permission"))
end

"""
Permissions given at collections for a model (Wagtail's `collection_member_permission_formset_factory` formsets): one form
per collection, its permissions as checkboxes (`permission_types`: (codename, short label, long label)).
"""
struct CollectionMemberPermissionFormSet <: GroupPermissionPanel
    formset::Any
    instance::Any
    model::Any
    permission_types::Vector{Tuple{String,String,String}}
    heading::String
    panel_id::String
    add_label::String
end
collection_member_permission_queryset(@nospecialize(model), types) =
    filter(objects(Juango.Permission); content_type = get_for_model(model).id, codename__in = [t[1] for t in types])
function collection_member_permissions_form(perms, types)
    function (data = nothing; prefix = "", initial = Dict{Symbol,Any}(), kw...)
        cs = collect(order_by(objects(Collection), "path"))
        Juango.Form(Pair{Symbol,Any}[
            :collection => Juango.ModelChoiceField(objects(Collection); label = gettext("Collection"), empty_label = nothing,
                                                   widget = SelectWithDisabledOptions(cs)),
            :permissions => Juango.ModelMultipleChoiceField(perms; required = false, widget = Juango.CheckboxSelectMultiple(),
                                                            label_from_instance = p -> something(findfirst_label(types, p.codename), string(p)))];
            data = data, prefix = prefix, initial = initial, name = "CollectionMemberPermissionsForm", kw...)
    end
end
findfirst_label(types, code) = (i = findfirst(t -> t[1] == code, types); i === nothing ? nothing : types[i][3])
function CollectionMemberPermissionFormSet(@nospecialize(model), types; data = nothing, instance = nothing, prefix = nothing,
                                           heading = "", panel_id = "", add_label = "")
    prefix = prefix === nothing ? model_name_of(model) * "_permissions" : prefix
    perms = collection_member_permission_queryset(model, types)
    initial = Any[]
    if instance !== nothing && instance.id !== nothing
        by_c = Dict{Int,Vector{Any}}()
        order = Int[]
        for gp in order_by(select_related(filter(objects(GroupCollectionPermission); group_id = instance.id, permission__in = Int[i for i in Juango.values_list(perms, :id; flat = true)]),
                                          :collection, :permission), "collection__path", "id")
            haskey(by_c, gp.collection_id) || (push!(order, gp.collection_id); by_c[gp.collection_id] = Any[])
            push!(by_c[gp.collection_id], gp)
        end
        for cid in order
            push!(initial, Dict{Symbol,Any}(:collection => by_c[cid][1].collection, :permissions => Any[gp.permission for gp in by_c[cid]]))
        end
    end
    F = Juango.formset_factory(collection_member_permissions_form(perms, types); extra = 0, can_delete = true,
                               name = "GroupCollectionMemberPermissionFormSet",
                               clean = fs -> duplicate_keys_check(fs, :collection, gettext("You cannot have multiple permission records for the same collection.")))
    CollectionMemberPermissionFormSet(F(data; initial = initial, prefix = prefix), instance, model,
                                      Tuple{String,String,String}[(String(a), String(b), String(c)) for (a, b, c) in types],
                                      heading, panel_id, add_label)
end
panel_is_valid(p::CollectionMemberPermissionFormSet) = Juango.is_valid(p.formset)
panel_non_form_errors(p::CollectionMemberPermissionFormSet) = collect(String, Juango.non_form_errors(p.formset))
function panel_save!(p::CollectionMemberPermissionFormSet, group)
    want = formset_records(p.formset, :collection)
    perm_ids = Int[i for i in Juango.values_list(collection_member_permission_queryset(p.model, p.permission_types), :id; flat = true)]
    atomic() do
        for gp in filter(objects(GroupCollectionPermission); group_id = group.id, permission__in = perm_ids)
            (gp.collection_id, gp.permission_id) in want ? delete!(want, (gp.collection_id, gp.permission_id)) : delete!(gp)
        end
        for (cid, permid) in want
            create(GroupCollectionPermission; group_id = group.id, collection_id = cid, permission_id = permid)
        end
    end
end
function panel_html(p::CollectionMemberPermissionFormSet)
    perms = Dict(x.codename => x for x in collection_member_permission_queryset(p.model, p.permission_types))
    types = [t for t in p.permission_types if haskey(perms, t[1])]
    head = "<th>" * hesc(gettext("Collection")) * "</th>" * join("<th title=\"" * hesc(gettext(t[3])) * "\">" * hesc(gettext(t[2])) * "</th>" for t in types)
    row(f) = "<td>" * string(Juango.widget_html(Juango.BoundField(f, f.fields[1]))) * form_row_errors_html(f) * "</td>" *
             permission_cells_html(f, [(string(perms[t[1]].id), gettext(t[3])) for t in types]) * formset_delete_html(f)
    formset_panel_html(p.formset, p.panel_id, p.heading, head, row, p.add_label)
end

"The collection-management permissions panel (Wagtail's GroupCollectionManagementPermissionFormSet)."
collection_management_panel_class() = (; data = nothing, instance = nothing) ->
    CollectionMemberPermissionFormSet(Collection, [("add_collection", "Add", "Add collections"), ("change_collection", "Edit", "Edit collections"),
                                                   ("delete_collection", "Delete", "Delete collections")];
                                      data, instance, heading = gettext("Collection permissions"),
                                      panel_id = "collection-management-permissions-section", add_label = gettext("Add a collection permission"))
"The image permissions panel (Wagtail's GroupImagePermissionFormSet)."
image_permissions_panel_class() = (; data = nothing, instance = nothing) ->
    CollectionMemberPermissionFormSet(get_image_model(), [("add_image", "Add", "Add/edit images you own"), ("change_image", "Edit", "Edit any image"),
                                                          ("choose_image", "Choose", "Select images in choosers")];
                                      data, instance, prefix = "image_permissions", heading = gettext("Image permissions"),
                                      panel_id = "image-permissions-section", add_label = gettext("Add an image permission"))
"The document permissions panel (Wagtail's GroupDocumentPermissionFormSet)."
document_permissions_panel_class() = (; data = nothing, instance = nothing) ->
    CollectionMemberPermissionFormSet(get_document_model(), [("add_document", "Add", "Add/edit documents you own"),
                                                             ("change_document", "Edit", "Edit any document"),
                                                             ("choose_document", "Choose", "Select documents in choosers")];
                                      data, instance, prefix = "document_permissions", heading = gettext("Document permissions"),
                                      panel_id = "document-permissions-section", add_label = gettext("Add a document permission"))

"""
A site setting's panel (Wagtail's SitePermissionForm): the sites on which the group may change the setting
(GroupSitePermission with the setting's `change_<model>` permission).
"""
struct SitePermissionPanel <: GroupPermissionPanel
    form::Any
    model::Any
    permission::Any
    instance::Any
end
function SitePermissionPanel(@nospecialize(T); data = nothing, instance = nothing)
    m = modelmeta(T)
    prefix = m.app * "_" * lowercase(string(nameof(T))) * "_site_permissions"
    perm = get(objects(Juango.Permission); content_type = get_for_model(T).id, codename = "change_" * model_name_of(T))
    initial = Dict{Symbol,Any}()
    if instance !== nothing && instance.id !== nothing
        initial[:sites] = Any[g.site for g in select_related(filter(objects(GroupSitePermission); group_id = instance.id, permission_id = perm.id), :site)]
    end
    form = Juango.Form(Pair{Symbol,Any}[:sites => Juango.ModelMultipleChoiceField(objects(Site); required = false, label = gettext("Sites"),
                                                                                  widget = Juango.CheckboxSelectMultiple())];
                       data = data, prefix = prefix, initial = initial, name = "SitePermissionForm")
    SitePermissionPanel(form, T, perm, instance)
end
panel_is_valid(p::SitePermissionPanel) = Juango.is_valid(p.form)
function panel_save!(p::SitePermissionPanel, group)
    want = Set(Int[s.id for s in something(get(p.form.cleaned_data, :sites, nothing), Any[])])
    atomic() do
        for g in filter(objects(GroupSitePermission); group_id = group.id, permission_id = p.permission.id)
            g.site_id in want ? delete!(want, g.site_id) : delete!(g)
        end
        for sid in want
            create(GroupSitePermission; group_id = group.id, site_id = sid, permission_id = p.permission.id)
        end
    end
end
function panel_html(p::SitePermissionPanel)
    m = modelmeta(p.model)
    heading = uppercasefirst(fmt("%(model)s permissions", (; model = string(m.verbose_name))))
    id = m.app * "-" * lowercase(string(nameof(p.model))) * "-permissions"
    "<section class=\"w-panel\" id=\"" * hesc(id) * "\"><h2 class=\"w-panel__heading\">" * hesc(heading) * "</h2>" *
        image_field_html(p.form, :sites) * "</section>"
end
"The panels of the site settings (one per registered site setting, while the settings app is installed)."
function site_settings_panel_classes()
    Juango.is_installed("cmssettings") || return Any[]
    Any[(; data = nothing, instance = nothing) -> SitePermissionPanel(T; data, instance) for T in SETTING_MODELS if is_site_setting(T)]
end

"The group editor's panels for a request (Wagtail's `permission_panel_forms`): the page permissions, then the hooks'."
function group_permission_panels(req, group)
    data = req.method == "POST" ? req.POST : nothing
    panels = Any[PagePermissionFormSet(; data, instance = group)]
    for f in get_hooks("register_group_permission_panel")
        cls = f()
        for c in (cls isa AbstractVector ? cls : Any[cls])
            push!(panels, c(; data, instance = group))
        end
    end
    panels
end

# --- the group form (Wagtail's GroupForm) and its permissions table (format_permissions) ---------------------------------

"""
    cms_group_form(; data = nothing, instance = nothing) -> Form

A group's name (unique: "A group with that name already exists.") and its model permissions, from those the
`register_permissions` hooks give.
"""
function cms_group_form(; data = nothing, instance = nothing)
    initial = Dict{Symbol,Any}()
    if instance !== nothing && instance.id !== nothing
        initial[:name] = instance.name
        initial[:permissions] = collect(instance.permissions)
    end
    Juango.Form(Pair{Symbol,Any}[
        :name => CharField(max_length = 150, label = gettext("Name"), widget = Juango.TextInput()),
        :permissions => Juango.ModelMultipleChoiceField(registered_permissions(); required = false, label = gettext("Permissions"),
                                                        widget = Juango.CheckboxSelectMultiple())];
        data = data, initial = initial, name = "CMSGroupForm", instance = instance, required_css_class = "required", clean = function (f)
            n = get(f.cleaned_data, :name, nothing)
            n === nothing && return
            others = filter(objects(Juango.Group); name = n)
            instance === nothing || instance.id === nothing || (others = exclude(others; id = instance.id))
            exists(others) && Juango.add_error!(f, :name, gettext("A group with that name already exists."))
        end)
end
"Save a group form: its name, and its permissions (keeping those the form doesn't offer, as Wagtail's)."
function save_group_form!(form, group)
    offered = Set(Int[i for i in Juango.values_list(registered_permissions(), :id; flat = true)])
    keep = group.id === nothing ? Any[] : Any[p for p in group.permissions if !(p.id in offered)]
    group.name = form.cleaned_data[:name]
    save!(group)
    Juango.set!(group.permissions, vcat(keep, collect(Any, something(get(form.cleaned_data, :permissions, nothing), Any[]))))
    group
end

"A permission's label without its model's name (Wagtail's `normalize_permission_label`): \"Can view\", \"Can bulk update\"."
function normalize_permission_label(p, @nospecialize(T))
    label = string(p.name)
    if T !== nothing
        for action in ("add", "change", "delete", "view")
            p.codename == action * "_" * model_name_of(T) && startswith(label, "Can $action") && return "Can " * replace(action, "_" => " ")
        end
        for name in (string(modelmeta(T).verbose_name), lowercase(join(split(replace(string(nameof(T)), r"([a-z])([A-Z])" => s"\1 \2")), " ")))
            endswith(lowercase(label), lowercase(name)) && return strip(label[1:end-length(name)])
        end
    end
    label
end

const PERMISSION_ORDER = Dict{String,Int}()
"""
    register_permission_order("app_label.model"; order)

Put a model's row in the group editor's permissions table before the others, by `order` (Wagtail's
`register_permission_order`); the models without one follow, by app label and model.
"""
register_permission_order(label::AbstractString; order::Integer) = (PERMISSION_ORDER[lowercase(String(label))] = Int(order); nothing)

"""
The group's permissions as Wagtail's `format_permissions` shows them: a row per model (its add, change and delete
checkboxes, and the others as custom permissions), and the other permissions (access to the editor).
"""
function format_permissions(form)
    fld = form.fields[findfirst(x -> x.name === :permissions, form.fields)]
    name = Juango.html_name(form, fld)
    sel = Set(form_values(form, :permissions))
    perms = collect(registered_permissions())
    cbox(p, group) = "<input type=\"checkbox\" name=\"" * hesc(name) * "\" value=\"$(p.id)\" id=\"id_permissions_$(p.id)\"" *
                     " data-action=\"w-bulk#toggle\" data-w-bulk-target=\"item\" data-w-bulk-group-param=\"" * group * "\"" *
                     (string(p.id) in sel ? " checked" : "") * ">"
    other = Any[]
    rows = Any[]
    by_ct = Dict{Int,Vector{Any}}()
    cts = Int[]
    # (the editor's own permissions, access_admin and those like it, are on Page's content type: Wagtail's Admin model's)
    admin_ct = get_for_model(Page).id
    for p in perms
        if p.content_type_id == admin_ct
            push!(other, Dict{String,Any}("perm" => p, "checkbox" => SafeString(cbox(p, "other")), "label" => string(p.name), "id" => "id_permissions_$(p.id)"))
            continue
        end
        haskey(by_ct, p.content_type_id) || (push!(cts, p.content_type_id); by_ct[p.content_type_id] = Any[])
        push!(by_ct[p.content_type_id], p)
    end
    custom_exists = false
    function ct_key(ct)
        c = by_ct[ct][1].content_type
        label = c.app_label * "." * c.model
        haskey(PERMISSION_ORDER, label) ? (0, PERMISSION_ORDER[label], c.app_label, c.model) : (1, 0, c.app_label, c.model)
    end
    sort!(cts; by = ct_key)
    for ct in cts
        ps = by_ct[ct]
        T = try model_class(ps[1].content_type) catch; nothing end
        row = Dict{String,Any}("object" => T === nothing ? string(ps[1].content_type.model) : string(modelmeta(T).verbose_name), "custom" => Any[])
        for p in ps
            action = split(p.codename, '_')[1]
            if action in ("add", "change", "delete") && p.codename == action * "_" * ps[1].content_type.model
                row[action] = Dict{String,Any}("perm" => p, "checkbox" => SafeString(cbox(p, action)))
            else
                custom_exists = true
                push!(row["custom"], Dict{String,Any}("perm" => p, "name" => normalize_permission_label(p, T), "checkbox" => SafeString(cbox(p, "custom"))))
            end
        end
        push!(rows, row)
    end
    (; object_perms = rows, other_perms = other, custom_exists)
end
"The permissions table's HTML (Wagtail's formatted_permissions.html)."
function format_permissions_html(fp)
    io = IOBuffer()
    if !isempty(fp.object_perms)
        print(io, "<section class=\"w-panel\" id=\"object-permissions-section\"><h2 class=\"w-panel__heading\">", hesc(gettext("Object permissions")),
              "</h2><table class=\"listing\" data-controller=\"w-bulk\"><thead><tr><th>", hesc(gettext("Name")), "</th><th>", hesc(gettext("Add")),
              "</th><th>", hesc(gettext("Change")), "</th><th>", hesc(gettext("Delete")), "</th>",
              fp.custom_exists ? "<th>" * hesc(gettext("Custom permissions")) * "</th>" : "", "</tr></thead><tbody>")
        for r in fp.object_perms
            print(io, "<tr><td class=\"title\">", hesc(uppercasefirst(r["object"])), "</td>")
            for a in ("add", "change", "delete")
                print(io, "<td>", haskey(r, a) ? string(r[a]["checkbox"]) : "", "</td>")
            end
            if fp.custom_exists
                print(io, "<td>")
                isempty(r["custom"]) || print(io, "<fieldset class=\"w-permissions-custom\"><legend class=\"w-sr-only\">",
                                              hesc(gettext("Custom permissions")), "</legend>",
                                              join("<label>" * string(c["checkbox"]) * " " * hesc(c["name"]) * "</label>" for c in r["custom"]), "</fieldset>")
                print(io, "</td>")
            end
            print(io, "</tr>")
        end
        print(io, "</tbody><tfoot><tr><th><input type=\"checkbox\" data-action=\"w-bulk#toggleAll\" data-w-bulk-target=\"all\" aria-label=\"",
              hesc(gettext("Select all")), "\"></th>", join("<td><input type=\"checkbox\" data-action=\"w-bulk#toggleAll\" data-w-bulk-target=\"all\" data-w-bulk-group-param=\"$a\"></td>" for a in ("add", "change", "delete")),
              fp.custom_exists ? "<td></td>" : "", "</tr></tfoot></table></section>")
    end
    if !isempty(fp.other_perms)
        print(io, "<section class=\"w-panel\" id=\"other-permissions-section\"><h2 class=\"w-panel__heading\">", hesc(gettext("Other permissions")), "</h2>")
        for o in fp.other_perms
            print(io, "<div class=\"w-field\">", string(o["checkbox"]), " <label for=\"", o["id"], "\">", hesc(o["label"]), "</label></div>")
        end
        print(io, "</section>")
    end
    String(take!(io))
end

# --- the group views (Wagtail's wagtail.users.views.groups) -----------------------------------------------------------------

groups_breadcrumbs(label = nothing) = label === nothing ? Any[Dict{String,Any}("url" => "", "title" => gettext("Groups"))] :
    Any[Dict{String,Any}("url" => groups_url("index"), "title" => gettext("Groups")), Dict{String,Any}("url" => "", "title" => label)]

"A search form's `q` (for the listings: `search_form[\"q\"]`)."
users_search_form(req) = Juango.Form(Pair{Symbol,Any}[:q => CharField(required = false, label = gettext("Search term"))];
                                     data = Dict{String,Any}("q" => get(req.GET, "q", "")), name = "SearchForm")

function groups_index_view(req::Request; results_only::Bool = false)
    p = group_permission_policy()
    require_policy_permission(p, req, "add", "change", "delete", "view")
    q = strip(get(req.GET, "q", ""))
    qs = objects(Juango.Group)
    isempty(q) || (qs = filter(qs; name__icontains = q))
    qs = order_by(qs, "name")
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    objs = collect(page_obj.object_list)
    rows = Any[Dict{String,Any}("pk" => g.id, "cells" => Any[SafeString("<a href=\"" * hesc(groups_url("edit"; pk = g.id)) * "\">" * hesc(g.name) * "</a>")])
               for g in objs]
    ctx = (; object_list = objs, groups = objs, page_obj, paginator, rows, columns = Any[Dict{String,Any}("label" => gettext("Name"))],
           search_form = users_search_form(req), query_string = q, is_searching = !isempty(q), verbose_name_plural = "groups",
           add_url = user_has_permission(p, req.user, "add") ? groups_url("add") : nothing, add_label = gettext("Add a group"),
           header_icon = "group", breadcrumbs = groups_breadcrumbs(),
           prev_url = page_obj.has_previous ? groups_url("index") * users_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? groups_url("index") * users_query_with(req, "p" => page_obj.number + 1) : nothing)
    results_only ? render_admin(req, "generic/index_results.html", gettext("Groups"); ctx...) :
                   render_admin(req, "users/groups/index.html", gettext("Groups"); ctx...)
end
groups_index_results_view(req::Request) = groups_index_view(req; results_only = true)

"The group page's context: its form, permissions table and panels."
group_page_context(form, panels) = (fp = format_permissions(form);
    (; form, permission_panels = panels, object_perms = fp.object_perms, other_perms = fp.other_perms,
       name_html = SafeString(image_field_html(form, :name)), permissions_html = SafeString(format_permissions_html(fp)),
       panels_html = SafeString(join(panel_html(x) for x in panels))))

"Save a group and its panels when they're all valid (Wagtail's PermissionPanelFormsMixin), else nothing."
function save_group_and_panels!(form, panels, group)
    ok = Juango.is_valid(form)
    for x in panels
        ok = panel_is_valid(x) & ok
    end
    ok || return nothing
    atomic() do
        save_group_form!(form, group)
        foreach(x -> panel_save!(x, group), panels)
    end
    group
end

function groups_add_view(req::Request)
    require_policy_permission(group_permission_policy(), req, "add")
    group = Juango.Group()
    form = cms_group_form(; data = req.method == "POST" ? req.POST : nothing)
    panels = group_permission_panels(req, group)
    if req.method == "POST"
        if save_group_and_panels!(form, panels, group) !== nothing
            log_action(group, "wagtail.create"; user = req.user)
            Juango.Messages.success!(req, fmt("Group '%(object)s' created.", (; object = group.name)); fail_silently = true)
            return redirect_to(groups_url("index"))
        end
        Juango.Messages.error!(req, gettext("The group could not be created due to errors."); fail_silently = true)
    end
    render_admin(req, "users/groups/create.html", gettext("Add group"); action_url = groups_url("add"), header_icon = "group",
                 breadcrumbs = groups_breadcrumbs(fmt("New: %(model_name)s", (; model_name = "Group"))), group_page_context(form, panels)...)
end

function groups_edit_view(req::Request; pk)
    p = group_permission_policy()
    require_policy_permission(p, req, "change")
    group = users_admin_object(Juango.Group, pk)
    form = cms_group_form(; data = req.method == "POST" ? req.POST : nothing, instance = group)
    panels = group_permission_panels(req, group)
    if req.method == "POST"
        if save_group_and_panels!(form, panels, group) !== nothing
            log_action(group, "wagtail.edit"; user = req.user)
            Juango.Messages.success!(req, fmt("Group '%(object)s' updated.", (; object = group.name)); fail_silently = true)
            return redirect_to(groups_url("index"))
        end
        Juango.Messages.error!(req, gettext("The group could not be saved due to errors."); fail_silently = true)
    end
    render_admin(req, "users/groups/edit.html", group.name; group, object = group, action_url = groups_url("edit"; pk = group.id),
                 header_icon = "group", users_url = users_url("index") * "?group=$(group.id)",
                 delete_url = user_has_permission(p, req.user, "delete") ? groups_url("delete"; pk = group.id) : nothing,
                 breadcrumbs = groups_breadcrumbs(group.name), group_page_context(form, panels)...)
end

function groups_delete_view(req::Request; pk)
    require_policy_permission(group_permission_policy(), req, "delete")
    group = users_admin_object(Juango.Group, pk)
    if req.method == "POST"
        name = group.name
        atomic() do
            log_action(group, "wagtail.delete"; user = req.user, deleted = true)
            delete!(group)
        end
        Juango.Messages.success!(req, fmt("Group '%(object)s' deleted.", (; object = name)); fail_silently = true)
        return redirect_to(groups_url("index"))
    end
    render_admin(req, "users/groups/confirm_delete.html", gettext("Delete group"); object = group, model_name = "group", header_icon = "group",
                 action_url = groups_url("delete"; pk = group.id), cancel_url = groups_url("edit"; pk = group.id))
end

# --- the user forms (Wagtail's UserCreationForm and UserEditForm) ------------------------------------------------------------

users_password_enabled() = get(settings, :WAGTAILUSERS_PASSWORD_ENABLED, true) !== false
users_password_required() = get(settings, :WAGTAILUSERS_PASSWORD_REQUIRED, true) !== false
const USERNAME_RX = r"^[\w.@+-]+$"

"""
    cms_user_form(; data = nothing, instance = nothing, editing_self = false) -> Form

The editor's user form (Wagtail's UserCreationForm, and UserEditForm for an `instance`): the username, email, first and
last names, password (twice; required for a new user unless `WAGTAILUSERS_PASSWORD_REQUIRED = false`, left out with
`WAGTAILUSERS_PASSWORD_ENABLED = false`), whether the user is an administrator (a superuser) and active (both left out
when users edit themselves), and their groups.
"""
function cms_user_form(; data = nothing, instance = nothing, editing_self::Bool = false)
    U = Juango.get_user_model()
    uf = Juango.username_field(U)
    creating = instance === nothing
    required_pw = creating && users_password_required()
    fields = Pair{Symbol,Any}[]
    uf === :username ? push!(fields, :username => CharField(max_length = 150, label = gettext("Username"),
                                                            help_text = gettext("Required. Letters, digits and @/./+/-/_ only."),
                                                            widget = Juango.TextInput())) :
                       push!(fields, uf => CharField(max_length = 254, label = uppercasefirst(string(uf))))
    uf === :email || push!(fields, :email => Juango.EmailField(label = gettext("Email")))
    push!(fields, :first_name => CharField(max_length = 150, label = gettext("First Name")),
                  :last_name => CharField(max_length = 150, label = gettext("Last Name")))
    if users_password_enabled()
        push!(fields, :password1 => CharField(label = gettext("Password"), required = required_pw, strip = false,
                                              help_text = required_pw ? Juango.password_validators_help_text_html() : gettext("Leave blank if not changing."),
                                              widget = Juango.PasswordInput(Dict("autocomplete" => "new-password"))),
                      :password2 => CharField(label = gettext("Password confirmation"), required = required_pw, strip = false,
                                              help_text = gettext("Enter the same password as above, for verification."),
                                              widget = Juango.PasswordInput(Dict("autocomplete" => "new-password"))))
    end
    if !editing_self
        creating || push!(fields, :is_active => Juango.BooleanField(label = gettext("Active"), required = false,
            help_text = gettext("Designates whether this user should be treated as active. Unselect this instead of deleting accounts.")))
        push!(fields, :is_superuser => Juango.BooleanField(label = gettext("Administrator"), required = false,
                                                           help_text = gettext("Administrators have full access to manage any object or setting.")))
    end
    push!(fields, :groups => Juango.ModelMultipleChoiceField(order_by(objects(Juango.Group), "name"); required = false, label = gettext("Groups"),
                                                             widget = Juango.CheckboxSelectMultiple()))
    initial = Dict{Symbol,Any}()
    if !creating
        for (k, _) in fields
            k in (:password1, :password2, :groups) && continue
            initial[k] = getproperty(instance, k)
        end
        initial[:groups] = collect(instance.groups)
    else
        initial[:is_active] = true
    end
    Juango.Form(fields; data = data, initial = initial, instance = instance, name = creating ? "CMSUserCreationForm" : "CMSUserEditForm",
                required_css_class = "required", clean = function (f)
        cd = f.cleaned_data
        u = get(cd, uf, nothing)
        if u !== nothing
            uf === :username && !occursin(USERNAME_RX, u) &&
                Juango.add_error!(f, uf, gettext("This value may contain only letters, numbers and @/./+/-/_ characters."))
            others = filter(objects(U), Q(; uf => u))
            creating || (others = exclude(others; id = instance.id))
            exists(others) && Juango.add_error!(f, uf, gettext("A user with that username already exists."))
        end
        haskey(cd, :password1) || return
        p1, p2 = something(get(cd, :password1, nothing), ""), something(get(cd, :password2, nothing), "")
        if p1 != p2
            Juango.add_error!(f, :password2, gettext("The two password fields didn't match."))
        elseif !isempty(p1)
            # (validated against the user as entered, as Wagtail's _post_clean: UserAttributeSimilarityValidator)
            tmp = creating ? U() : instance
            saved = Dict{Symbol,Any}()
            for k in (uf, :email, :first_name, :last_name)
                haskey(cd, k) || continue
                creating || (saved[k] = getproperty(tmp, k))
                setproperty!(tmp, k, cd[k])
            end
            msgs = Juango.validate_password(p1; user = tmp)
            for (k, v) in saved
                setproperty!(tmp, k, v)
            end
            foreach(m -> Juango.add_error!(f, :password2, m), msgs)
        end
    end)
end
"Save a user form: the fields, a new password when one was given, and the groups."
function save_user_form!(form, user)
    cd = form.cleaned_data
    for (k, v) in cd
        k in (:password1, :password2, :groups) && continue
        setproperty!(user, k, v)
    end
    pw = get(cd, :password1, nothing)
    if pw !== nothing && !isempty(pw)
        Juango.set_password!(user, pw)
    elseif user.id === nothing
        user.password = ""                 # (no password: none can log in with it, as Wagtail's)
    end
    save!(user)
    Juango.set!(user.groups, collect(Any, something(get(cd, :groups, nothing), Any[])))
    user
end

"Whether `current` may delete `user` (Wagtail's `user_can_delete_user`): with the permission, not themselves, and a superuser only by a superuser."
function user_can_delete_user(current, user)
    user_has_permission(user_permission_policy(), current, "delete") || return false
    current.id == user.id && return false
    is_superuser(user) && !is_superuser(current) && return false
    true
end

# --- the user views (Wagtail's wagtail.users.views.users) ------------------------------------------------------------------

users_breadcrumbs(label = nothing) = label === nothing ? Any[Dict{String,Any}("url" => "", "title" => gettext("Users"))] :
    Any[Dict{String,Any}("url" => users_url("index"), "title" => gettext("Users")), Dict{String,Any}("url" => "", "title" => label)]
const USER_ORDERINGS = ["name", "-name", "username", "-username", "is_superuser", "-is_superuser", "is_active", "-is_active", "last_login", "-last_login"]
user_display_name_of(u) = (n = strip(Juango.get_full_name(u)); isempty(n) ? Juango.get_username(u) : n)

"""
The users (Wagtail's users IndexView): searched by username, names and email (`q`), filtered by group (`group`), being an
administrator (`is_superuser`) and active (`is_active`), ordered by `ordering` (name, username, access level, status,
last login) and paginated.
"""
function users_index_view(req::Request; results_only::Bool = false)
    p = user_permission_policy()
    require_policy_permission(p, req, "add", "change", "delete", "view")
    U = Juango.get_user_model()
    qs = objects(U)
    q = strip(get(req.GET, "q", ""))
    if !isempty(q)
        cond = Q(username__icontains = q) | Q(first_name__icontains = q) | Q(last_name__icontains = q) | Q(email__icontains = q)
        qs = filter(qs, cond)
    end
    gids = Int[x for x in (tryparse(Int, string(g)) for g in Juango.getlist(req.GET, "group")) if x !== nothing]
    isempty(gids) || (qs = Juango.distinct(filter(qs; groups__in = gids)))
    for k in ("is_superuser", "is_active")
        v = get(req.GET, k, "")
        v in ("true", "True", "1") && (qs = filter(qs, Q(; Symbol(k) => true)))
        v in ("false", "False", "0") && (qs = filter(qs, Q(; Symbol(k) => false)))
    end
    # (the last login from and to a day, Wagtail's DateFromToRangeFilter)
    for (k, lk) in (("last_login_from", :last_login__date__gte), ("last_login_to", :last_login__date__lte))
        d = tryparse(Juango.Dates.Date, strip(get(req.GET, k, "")))
        d === nothing || (qs = filter(qs, Q(; lk => d)))
    end
    ordering = get(req.GET, "ordering", "")
    ordering in USER_ORDERINGS || (ordering = string(Juango.username_field(U)))
    order_fields = ordering == "name" ? ["last_name", "first_name"] : ordering == "-name" ? ["-last_name", "-first_name"] : [ordering]
    qs = order_by(qs, order_fields...)
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    objs = collect(page_obj.object_list)
    rows = Any[Dict{String,Any}("pk" => u.id, "cells" => Any[
        SafeString("<a href=\"" * hesc(users_url("edit"; pk = u.id)) * "\">" * hesc(user_display_name_of(u)) * "</a>"),
        Juango.get_username(u), is_superuser(u) ? gettext("Admin") : "", u.is_active ? gettext("Active") : gettext("Inactive"),
        u.last_login === nothing ? "" : string(u.last_login)]) for u in objs]
    columns = Any[Dict{String,Any}("label" => l, "url" => users_url("index") * users_query_with(req, "ordering" => (ordering == k ? "-" * k : k), "p" => nothing),
                                   "sorted" => ordering == k ? "asc" : ordering == "-" * k ? "desc" : nothing)
                  for (l, k) in ((gettext("Name"), "name"), (gettext("Username"), "username"), (gettext("Access level"), "is_superuser"),
                                 (gettext("Active"), "is_active"), (gettext("Last login"), "last_login"))]
    ctx = (; object_list = objs, users = objs, page_obj, paginator, rows, columns, ordering, order_fields, search_form = users_search_form(req),
           query_string = q, is_searching = !isempty(q), verbose_name_plural = "users", header_icon = "user",
           add_url = user_has_permission(p, req.user, "add") ? users_url("add") : nothing, add_label = gettext("Add a user"),
           breadcrumbs = users_breadcrumbs(),
           prev_url = page_obj.has_previous ? users_url("index") * users_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? users_url("index") * users_query_with(req, "p" => page_obj.number + 1) : nothing)
    results_only ? render_admin(req, "generic/index_results.html", gettext("Users"); ctx...) :
                   render_admin(req, "users/users/index.html", gettext("Users"); ctx...)
end
users_index_results_view(req::Request) = users_index_view(req; results_only = true)

"Add a user (Wagtail's users CreateView), with the `before_create_user` and `after_create_user` hooks."
function users_add_view(req::Request)
    require_policy_permission(user_permission_policy(), req, "add")
    r = run_hook("before_create_user", req)
    r === nothing || return r
    form = cms_user_form(; data = req.method == "POST" ? req.POST : nothing)
    if req.method == "POST"
        if Juango.is_valid(form)
            u = atomic(() -> save_user_form!(form, Juango.get_user_model()()))
            log_action(u, "wagtail.create"; user = req.user)
            Juango.Messages.success!(req, fmt("User '%(object)s' created.", (; object = string(u))); fail_silently = true)
            r = run_hook("after_create_user", req, u)
            r === nothing || return r
            return redirect_to(users_url("index"))
        end
        Juango.Messages.error!(req, gettext("The user could not be created due to errors."); fail_silently = true)
    end
    render_admin(req, "users/users/create.html", gettext("Add user"); form, action_url = users_url("add"), header_icon = "user",
                 panels = SafeString(image_form_html(form)), breadcrumbs = users_breadcrumbs(fmt("New: %(model_name)s", (; model_name = "User"))))
end

"Edit a user (Wagtail's users EditView): users editing themselves can't change their status or administrator rights."
function users_edit_view(req::Request; pk)
    require_policy_permission(user_permission_policy(), req, "change")
    u = users_admin_object(Juango.get_user_model(), pk)
    r = run_hook("before_edit_user", req, u)
    r === nothing || return r
    editing_self = req.user.id == u.id
    form = cms_user_form(; data = req.method == "POST" ? req.POST : nothing, instance = u, editing_self)
    if req.method == "POST"
        if Juango.is_valid(form)
            atomic(() -> save_user_form!(form, u))
            pw = get(form.cleaned_data, :password1, nothing)
            editing_self && pw !== nothing && !isempty(pw) && Juango.update_session_auth_hash!(req, u)
            log_action(u, "wagtail.edit"; user = req.user)
            Juango.Messages.success!(req, fmt("User '%(object)s' updated.", (; object = string(u))); fail_silently = true)
            r = run_hook("after_edit_user", req, u)
            r === nothing || return r
            return redirect_to(users_url("index"))
        end
        Juango.Messages.error!(req, gettext("The user could not be saved due to errors."); fail_silently = true)
    end
    render_admin(req, "users/users/edit.html", string(u); user_object = u, object = u, form, action_url = users_url("edit"; pk = u.id),
                 header_icon = "user", panels = SafeString(image_form_html(form)), can_delete = user_can_delete_user(req.user, u),
                 delete_url = user_can_delete_user(req.user, u) ? users_url("delete"; pk = u.id) : nothing,
                 breadcrumbs = users_breadcrumbs(user_display_name_of(u)))
end

"Delete a user (Wagtail's users DeleteView): not oneself, nor a superuser unless one is."
function users_delete_view(req::Request; pk)
    u = users_admin_object(Juango.get_user_model(), pk)
    user_can_delete_user(req.user, u) || throw(Juango.PermissionDenied())
    r = run_hook("before_delete_user", req, u)
    r === nothing || return r
    if req.method == "POST"
        name = string(u)
        atomic() do
            log_action(u, "wagtail.delete"; user = req.user, deleted = true)
            delete!(u)
        end
        Juango.Messages.success!(req, fmt("User '%(object)s' deleted.", (; object = name)); fail_silently = true)
        r = run_hook("after_delete_user", req, u)
        r === nothing || return r
        return redirect_to(users_url("index"))
    end
    render_admin(req, "users/users/confirm_delete.html", gettext("Delete user"); object = u, model_name = "user", header_icon = "user",
                 action_url = users_url("delete"; pk = u.id), cancel_url = users_url("edit"; pk = u.id))
end

function cms_users_admin_urls(v)
    Any[
        Juango.path("users/", Juango.include_urls(Any[
            Juango.path("", v(users_index_view); name = "index"),
            Juango.path("results/", v(users_index_results_view); name = "index_results"),
            Juango.path("new/", v(users_add_view); name = "add"),
            Juango.path("edit/<str:pk>/", v(users_edit_view); name = "edit"),
            Juango.path("delete/<str:pk>/", v(users_delete_view); name = "delete"),
        ]; namespace = "wagtailusers_users")),
        Juango.path("groups/", Juango.include_urls(Any[
            Juango.path("", v(groups_index_view); name = "index"),
            Juango.path("results/", v(groups_index_results_view); name = "index_results"),
            Juango.path("new/", v(groups_add_view); name = "add"),
            Juango.path("edit/<str:pk>/", v(groups_edit_view); name = "edit"),
            Juango.path("delete/<str:pk>/", v(groups_delete_view); name = "delete"),
        ]; namespace = "wagtailusers_groups")),
        cms_account_admin_urls(v)...,                  # (account.jl)
    ]
end
