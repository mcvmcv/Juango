# Snippets (Wagtail's wagtail.snippets): models that aren't pages, edited in the editor through a viewset of their own
# (viewsets.jl), chosen in StreamField blocks (`SnippetChooserBlock`) and in foreign keys (`AdminSnippetChooser`, which
# the editor's forms give a ForeignKey to a snippet model) with a chooser modal.
#
#     register_snippet(Advert)                                       # the snippets' index lists it
#     register_snippet(Banner; icon = "pick", list_display = ["text", "url"], search_fields = [:text], add_to_admin_menu = true)
#
# A snippet's URLs: `cmsadmin:wagtailsnippets_<app>_<model>:list` (also :add, :edit, :delete, :copy, :history, and
# with its mixins :unpublish, :lock, :unlock, :preview_on_add, :preview_on_edit, :revisions_revert, :revisions_view,
# :revisions_unschedule), its chooser's `cmsadmin:wagtailsnippetchoosers_<app>_<model>:choose` (:choose_results,
# :chosen), the index `cmsadmin:wagtailsnippets:index`, and bulk deletion at `cmsadmin:wagtail_bulk_action`.
# Hooks: before_/after_create_snippet (req, model) / (req, object), before_/after_edit_snippet (req, object),
# before_/after_delete_snippet (req, objects), register_snippet_listing_buttons (object, user, next_url) -> buttons,
# construct_snippet_listing_buttons (buttons, object, user) (changes them in place).

"The snippet models, by verbose name (Wagtail's SNIPPET_MODELS)."
const SNIPPET_MODELS = Any[]
"Each snippet model's viewset (Wagtail's `Model.snippet_viewset`)."
const SNIPPET_VIEWSETS = IdDict{Any,ModelViewSet}()

"`snippet_models()`: the registered snippet models, by verbose name (Wagtail's `get_snippet_models`)."
snippet_models() = SNIPPET_MODELS
"`is_snippet_model(T)`: a model registered as a snippet."
is_snippet_model(@nospecialize(T)) = T isa Type && haskey(SNIPPET_VIEWSETS, T)
"`snippet_viewset(T)`: a snippet model's viewset (a 404 for a model that isn't one)."
snippet_viewset(@nospecialize(T)) = (vs = get(SNIPPET_VIEWSETS, T, nothing); vs === nothing ? throw(Http404("$(T) is not a snippet model")) : vs)

"""
    SnippetViewSet(model; kw...) -> ModelViewSet

A snippet model's viewset (Wagtail's SnippetViewSet): `ModelViewSet`'s options, with the snippets' defaults: named
`wagtailsnippets_<app>_<model>` at `snippets/<app>/<model>/`, its chooser `wagtailsnippetchoosers_<app>_<model>` at
`snippets/choose/<app>/<model>/` (`chooser_name`, `chooser_url_prefix`, `chooser_per_page`), the "snippet" icon.
"""
function SnippetViewSet(@nospecialize(model); name = nothing, url_prefix = nothing, chooser_name = nothing, chooser_url_prefix = nothing,
                        icon = "snippet", chooser_per_page::Integer = 10, kw...)
    app, mn = modelmeta(model).app, lowercase(string(nameof(model)))
    ModelViewSet(model; name = something(name, "wagtailsnippets_$(app)_$(mn)"), url_prefix = something(url_prefix, "snippets/$app/$mn"),
                 chooser_name = something(chooser_name, "wagtailsnippetchoosers_$(app)_$(mn)"),
                 chooser_url_prefix = something(chooser_url_prefix, "snippets/choose/$app/$mn"), icon = icon,
                 chooser_per_page = chooser_per_page, templates = "snippets", hook_name = "snippet", kw...)
end

"""
    register_snippet(Model; viewset options...) -> Model
    register_snippet(viewset) -> viewset

Register a model as a snippet (Wagtail's `register_snippet`), with a `SnippetViewSet` of the options given, or a viewset
made already. A model is registered once (`ImproperlyConfigured` again).
"""
function register_snippet(@nospecialize(model::Type); kw...)
    register_snippet(SnippetViewSet(model; kw...))
    model
end
function register_snippet(vs::ModelViewSet)
    T = vs.model
    haskey(SNIPPET_VIEWSETS, T) && throw(ImproperlyConfigured("The $(nameof(T)) model is already registered as a snippet"))
    vs.templates = "snippets"
    vs.hook_name = "snippet"
    SNIPPET_VIEWSETS[T] = vs
    push!(SNIPPET_MODELS, T)
    sort!(SNIPPET_MODELS; by = M -> lowercase(string(modelmeta(M).verbose_name)))
    register_viewset!(vs)
end

"""
    create_snippet_permissions!(models = snippet_models())

The snippet models' extra permissions (Wagtail's `create_extra_permissions`): publish for a draft-state model, lock and
unlock for a lockable one ("Can publish advert"). Run after migrating (a `post_migrate` receiver).
"""
function create_snippet_permissions!(models = snippet_models())
    Juango.table_exists(Juango.backend(), modelmeta(Juango.Permission).table) || return nothing
    for T in models
        Juango.model_in_use(T) || continue
        m = modelmeta(T)
        actions = String[]
        is_draftstate_model(T) && push!(actions, "publish")
        is_lockable_model(T) && append!(actions, ["lock", "unlock"])
        isempty(actions) && continue
        ct = get_for_model(T)
        have = Set(values_list(filter(objects(Juango.Permission); content_type = ct), :codename; flat = true))
        for a in actions
            code = a * "_" * lowercase(m.name)
            code in have || create(Juango.Permission; content_type = ct, codename = code, name = "Can $a $(m.verbose_name)")
        end
    end
    nothing
end
snippet_permissions_post_migrate(label; kw...) = (label == "cms" && create_snippet_permissions!(); nothing)

# --- the snippets' index (Wagtail's snippets index view) and its menu item ------------------------------------------------

"The snippet models the index lists (Wagtail's `get_snippet_models_for_index_view`): those without a sidebar item of their own, or all with WAGTAILSNIPPETS_MENU_SHOW_ALL."
snippet_models_for_index_view() = get(settings, :WAGTAILSNIPPETS_MENU_SHOW_ALL, false) === true ? collect(Any, SNIPPET_MODELS) :
                                  Any[T for T in SNIPPET_MODELS if !menu_item_is_registered(SNIPPET_VIEWSETS[T])]
user_can_see_snippet(req, @nospecialize(T)) =
    user_has_any_permission(SNIPPET_VIEWSETS[T].permission_policy, req.user, ["add", "change", "delete", "view"])

function snippets_index_view(req::Request)
    models = Any[T for T in snippet_models_for_index_view() if user_can_see_snippet(req, T)]
    isempty(models) && throw(Juango.PermissionDenied())
    rows = Any[Dict{String,Any}("model" => T, "label" => uppercasefirst(string(modelmeta(T).verbose_name_plural)),
                                "url" => viewset_url(SNIPPET_VIEWSETS[T], "list"), "count" => count(viewset_queryset(SNIPPET_VIEWSETS[T], req)))
               for T in models]
    render_admin(req, "generic/listing.html", gettext("Snippets"); rows = rows, header_icon = "snippet",
                 breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => gettext("Snippets"))])
end

"The sidebar's Snippets item (Wagtail's SnippetsMenuItem, order 500): for those who may see a snippet model the index lists."
function snippets_menu_item(req)
    any(T -> user_can_see_snippet(req, T), snippet_models_for_index_view()) || return nothing
    Dict{String,Any}("label" => gettext("Snippets"), "url" => admin_url("wagtailsnippets:index"), "name" => "snippets", "icon_name" => "snippet")
end

# --- history (Wagtail's HistoryView, from the revisions: JuangoCMS has no log entries) --------------------------------------

function snippet_history_view(vs::ModelViewSet, req::Request; pk)
    obj = viewset_object(vs, req, pk)
    require_vs_permission(vs, req, "add", "change", "delete", "view")
    T = vs.model
    revs = is_revision_model(T) ? collect(order_by(object_revisions(obj), "-created_at", "-id")) : Any[]
    # (the revisions' users in one query)
    uids = unique(Any[r.user_id for r in revs if r.user_id !== nothing])
    users = isempty(uids) ? Dict{Any,Any}() : Dict{Any,Any}(u.id => u for u in filter(user_queryset(); id__in = uids))
    rows = Any[Dict{String,Any}("revision" => r, "created_at" => listing_value_text(r.created_at),
                                "user" => r.user_id === nothing ? "" : user_display_name(get(users, r.user_id, nothing)),
                                # (the status tags are a draft-state model's; the latest revision is edited, the others reviewed)
                                "is_live" => is_draftstate_model(T) && obj.live_revision_id == r.id,
                                "is_latest" => is_draftstate_model(T) && obj.latest_revision_id == r.id,
                                "edit_url" => obj.latest_revision_id == r.id && vs_can(vs, req, "change") ? viewset_url(vs, "edit", obj) : nothing,
                                "revert_url" => vs_can(vs, req, "change") ? viewset_url(vs, "revisions_revert", obj; revision_id = r.id) : nothing,
                                "preview_url" => previewable_model(T) && is_previewable(obj) ? viewset_url(vs, "revisions_view", obj; revision_id = r.id) : nothing)
               for r in revs]
    render_admin(req, "snippets/history.html", fmt("History: %(object)s", (; object = latest_str(obj))); object = obj, rows = rows,
                 model = T, header_icon = vs.icon, edit_url = viewset_url(vs, "edit", obj), breadcrumbs = viewset_breadcrumbs(vs, latest_str(obj)))
end

# --- bulk deletion (Wagtail's snippets DeleteBulkAction) ------------------------------------------------------------------

"""
`bulk/<app>/<model>/delete/?id=1&id=2`: delete several snippets (Wagtail's bulk delete action): a GET asks to confirm,
listing those the user may delete; a POST deletes them (the before_/after_delete_snippet hooks get them all).
"""
function snippet_bulk_action_view(req::Request; app_label, model_name, action)
    T = nothing
    for M in SNIPPET_MODELS
        modelmeta(M).app == app_label && lowercase(string(nameof(M))) == lowercase(model_name) && (T = M)
    end
    (T === nothing || action != "delete") && throw(Http404("No bulk action $action for $app_label.$model_name"))
    vs = SNIPPET_VIEWSETS[T]
    keys_ = Any[k for k in (Juango.parse_pk(T, s) for s in Juango.getlist(req.method == "POST" && haskey(req.POST, "id") ? req.POST : req.GET, "id")) if k !== nothing]
    objs = isempty(keys_) ? Any[] : collect(filter(viewset_queryset(vs, req); pk__in = keys_))
    can_delete = vs_can(vs, req, "delete")
    allowed = can_delete ? objs : Any[]
    denied = can_delete ? Any[] : objs
    nxt = something(next_url(req), viewset_url(vs, "list"))
    if req.method == "POST"
        can_delete || throw(Juango.PermissionDenied())
        r = run_vs_hook(vs, "before_delete", req, allowed)
        r === nothing || return r
        n = length(allowed)
        atomic() do
            foreach(Juango.delete!, allowed)
        end
        msg = n == 1 ? fmt("%(model_name)s '%(object)s' deleted.", (; model_name = viewset_title_name(vs), object = latest_str(allowed[1]))) :
                       fmt("%(count)s %(model_name)s deleted.", (; count = n, model_name = viewset_plural(vs)))
        n > 0 && Juango.Messages.success!(req, msg; fail_silently = true)
        r = run_vs_hook(vs, "after_delete", req, allowed)
        r === nothing || return r
        return redirect_to(nxt)
    end
    title = length(objs) == 1 ? fmt("Delete %(model_name)s - %(object)s", (; model_name = viewset_model_name(vs), object = latest_str(objs[1]))) :
                                fmt("Delete %(model_name)s", (; model_name = viewset_plural(vs)))
    render_admin(req, "snippets/bulk_actions/confirm_bulk_delete.html", title; header_icon = vs.icon,
                 model = T, items = Any[Dict("object" => o, "title" => latest_str(o), "edit_url" => viewset_url(vs, "edit", o)) for o in allowed],
                 items_with_no_access = Any[Dict("object" => o, "title" => latest_str(o)) for o in denied], model_name = viewset_model_name(vs),
                 model_name_plural = viewset_plural(vs), next = nxt, action_url = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
                 breadcrumbs = viewset_breadcrumbs(vs, gettext("Delete")))
end

# --- the chooser (Wagtail's SnippetChooserViewSet), as modal steps -----------------------------------------------------------

"The chooser's objects: searched (`q`), in the model's order, else by key."
function snippet_chooser_context(vs::ModelViewSet, req)
    T = vs.model
    qs, q = filter_viewset_queryset(vs, req, viewset_queryset(vs, req))
    o = modelmeta(T).ordering
    qs = order_by(qs, (isempty(o) ? ["pk"] : String[string(x) for x in o if x isa AbstractString])...)
    paginator = Juango.Paginator(qs, vs.chooser_per_page)
    page_obj = Juango.page(paginator, something(tryparse(Int, get(req.GET, "p", "1")), 1))
    draft = is_draftstate_model(T)
    rows = Any[Dict{String,Any}("object" => s, "title" => latest_str(s), "chosen_url" => chooser_url(vs, "chosen"; pk = Juango.Admin.admin_pk(s)),
                                "status" => draft ? SafeString(status_tag_html(s)) : nothing) for s in page_obj.object_list]
    filter_form = is_searchable(vs) ? search_form(vs, req) : Juango.Form(Pair{Symbol,Any}[]; data = req.GET, name = "FilterForm")
    Dict{String,Any}("results" => page_obj, "rows" => rows, "query_string" => q, "is_searching" => !isempty(q), "filter_form" => filter_form,
                     "is_searchable" => is_searchable(vs), "header_icon" => vs.icon, "icon" => vs.icon, "show_status" => draft,
                     "snippet_type_name" => viewset_model_name(vs), "title" => gettext("Choose"), "subtitle" => viewset_model_name(vs),
                     "add_url" => vs_can(vs, req, "add") ? viewset_url(vs, "add") : nothing,
                     "results_url" => chooser_url(vs, "choose_results"),
                     "prev_url" => page_obj.has_previous ? chooser_url(vs, "choose_results") * images_query_with(req, "p" => page_obj.number - 1) : nothing,
                     "next_page_url" => page_obj.has_next ? chooser_url(vs, "choose_results") * images_query_with(req, "p" => page_obj.number + 1) : nothing)
end
function snippet_choose_view(vs::ModelViewSet, req::Request)
    require_vs_permission(vs, req, "add", "change", "delete", "view", "choose")
    modal_response(req, "generic/chooser/chooser.html", snippet_chooser_context(vs, req); json_data = Dict{String,Any}("step" => "choose"))
end
function snippet_choose_results_view(vs::ModelViewSet, req::Request)
    require_vs_permission(vs, req, "add", "change", "delete", "view", "choose")
    render_admin(req, "snippets/chooser/results.html", ""; (Symbol(k) => v for (k, v) in snippet_chooser_context(vs, req))...)
end
"What a chosen snippet's response carries (Wagtail's SnippetChosenView): its key, its text and its edit URL."
snippet_chosen_data(vs::ModelViewSet, @nospecialize(obj)) =
    Dict{String,Any}("id" => Juango.pk_string(obj), "string" => latest_str(obj), "edit_url" => viewset_url(vs, "edit", obj))
function snippet_chosen_view(vs::ModelViewSet, req::Request; pk)
    obj = viewset_object(vs, req, pk)
    Juango.JsonResponse(Dict{String,Any}("step" => "chosen", "result" => snippet_chosen_data(vs, obj)))
end

function chooser_patterns(vs::ModelViewSet)
    v(f) = cms_view(ViewSetView(f, vs))
    Any[Juango.path("", v(snippet_choose_view); name = "choose"),
        Juango.path("results/", v(snippet_choose_results_view); name = "choose_results"),
        Juango.path("<str:pk>/", v(snippet_chosen_view); name = "chosen")]
end

# --- a ForeignKey to a snippet in the editor's forms (Wagtail's AdminSnippetChooser) ----------------------------------------

"""
    AdminSnippetChooser(Model)

The editor's widget for a ForeignKey to a snippet model (Wagtail's AdminSnippetChooser): the chosen snippet, a button
to choose one in the model's chooser ("Choose advert", "Choose another advert") and one to clear it.
"""
struct AdminSnippetChooser <: Juango.AbstractWidget
    model::Any
    base::Juango.TextInput
end
AdminSnippetChooser(@nospecialize(model)) = AdminSnippetChooser(model, Juango.TextInput())
function snippet_of_value(@nospecialize(T), value)
    value isa Model && return value
    (value === nothing || value == "") && return nothing
    k = Juango.parse_pk(T, value isa AbstractString ? value : string(value))
    k === nothing ? nothing : first(filter(objects(T); pk = k))
end
"The chooser's HTML for a snippet model's value (a snippet, its key, or nothing) as the input `name`."
function snippet_chooser_html(@nospecialize(T), name, value)
    obj = snippet_of_value(T, value)
    vn = string(modelmeta(T).verbose_name)
    choose = fmt("Choose %(object)s", (; object = vn))
    another = fmt("Choose another %(object)s", (; object = vn))
    url = is_snippet_model(T) ? chooser_url(SNIPPET_VIEWSETS[T], "choose") : ""
    "<div class=\"chooser snippet-chooser" * (obj === nothing ? " blank" : "") * "\" data-chooser=\"snippet\" data-chooser-url=\"" * hesc(url) * "\"" *
        " data-choose-label=\"" * hesc(choose) * "\" data-change-label=\"" * hesc(another) * "\">" *
        "<svg class=\"icon icon-snippet icon\" aria-hidden=\"true\"><use href=\"#icon-snippet\"></use></svg>" *
        "<input type=\"hidden\" name=\"" * hesc(name) * "\" id=\"" * hesc(name) * "\" value=\"" * hesc(obj === nothing ? "" : Juango.pk_string(obj)) * "\">" *
        "<span class=\"chooser-title\">" * hesc(obj === nothing ? "" : latest_str(obj)) * "</span> " *
        "<button type=\"button\" class=\"button button-small chooser-choose\">" * hesc(obj === nothing ? choose : another) * "</button> " *
        "<button type=\"button\" class=\"button button-small button-secondary chooser-clear\">" * hesc(gettext("Clear")) * "</button></div>"
end
Juango.render(w::AdminSnippetChooser, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing) =
    SafeString(snippet_chooser_html(w.model, name, value))

# --- SnippetChooserBlock (Wagtail's wagtail.snippets.blocks) --------------------------------------------------------------

"""
    SnippetChooserBlock(Model; required = true, kw...)

A snippet in a StreamField: stored as its key, the value is the snippet, or nothing when it's gone. `Model` may be a
model's label (`"cmstests.Advert"`). The editor's input is the snippet model's chooser (an `ImproperlyConfigured` error
for a model that isn't a snippet).
"""
struct SnippetChooserBlock <: Block
    target::Any
    meta::BlockMeta
end
SnippetChooserBlock(target; required = true, kw...) = SnippetChooserBlock(target, BlockMeta((; required, icon = "snippet", kw...)))
chooser_model(b::SnippetChooserBlock) = b.target isa AbstractString ? Juango.get_model(b.target) : b.target
snippet_key(@nospecialize(T), v) = v isa Model ? v.pk : v === nothing ? nothing : Juango.parse_pk(T, v isa AbstractString ? strip(v) : v)
function to_python(b::SnippetChooserBlock, v)
    v isa Model && return v
    T = chooser_model(b)
    k = snippet_key(T, v)
    k === nothing ? nothing : first(filter(objects(T); pk = k))
end
function bulk_to_python(b::SnippetChooserBlock, vs)
    T = chooser_model(b)
    ks = Any[snippet_key(T, v) for v in vs]
    wanted = unique!(Any[k for k in ks if k !== nothing])
    found = Dict{Any,Any}()
    isempty(wanted) || for s in filter(objects(T); pk__in = wanted)
        found[s.pk] = s
    end
    Any[k === nothing ? nothing : get(found, k, nothing) for k in ks]
end
get_prep_value(b::SnippetChooserBlock, v) = v isa Model ? v.pk : v
normalize(b::SnippetChooserBlock, v) = v isa Model || v === nothing ? v : to_python(b, v)
function Juango.clean(b::SnippetChooserBlock, v)
    s = normalize(b, v)
    if s === nothing
        block_required(b) && !is_deferred_validation() && throw(ValidationError(gettext("This field is required."); code = "required"))
        return nothing
    end
    s
end
render_basic(b::SnippetChooserBlock, v; context = nothing) = v === nothing ? "" : Juango.escape_html(string(v))
extract_references(b::SnippetChooserBlock, v) = v === nothing ? Any[] : Any[(chooser_model(b), Juango.pk_string(v), "", "")]
value_from_datadict(b::SnippetChooserBlock, data, files, prefix) = chooser_value_from_datadict(b, data, prefix)
Juango.render_form(b::SnippetChooserBlock, value, prefix; errors = nothing) =
    "<div class=\"block-field block-snippet" * (errors === nothing ? "" : " error") * "\">" *
        snippet_chooser_html(chooser_model(b), prefix, value isa Model ? value : nothing) * help_html(b) * errors_html(errors) * "</div>"
"`snippet_chooser_widget(block)`: a SnippetChooserBlock's widget (Wagtail's `block.widget`): the model's AdminSnippetChooser."
function snippet_chooser_widget(b::SnippetChooserBlock)
    T = chooser_model(b)
    is_snippet_model(T) || throw(ImproperlyConfigured("$(nameof(T)) is not registered as a snippet"))
    AdminSnippetChooser(T)
end

# --- the URLs ------------------------------------------------------------------------------------------------------------

function cms_snippet_admin_urls(v)
    Any[Juango.path("snippets/", Juango.include_urls(Any[Juango.path("", v(snippets_index_view); name = "index")]; namespace = "wagtailsnippets")),
        Juango.path("bulk/<str:app_label>/<str:model_name>/<str:action>/", v(snippet_bulk_action_view); name = "wagtail_bulk_action"),
        Juango.path("", Juango.Include(VIEWSET_PATTERNS, nothing, nothing))]       # (the viewsets', shared: not copied)
end
