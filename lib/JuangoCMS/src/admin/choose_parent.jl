# Choosing where to create a page of a type (Wagtail's ChooseParentView and GenericChooseParentView, with its LocaleMixin
# and ParentChooserForm):
#
#     cmsadmin:choose_parent (app, model)     pages/create/<app>/<model>/[?locale=fr]
#
# The pages a page of the type may go under and the user may add to: when there's only one, straight to its create view;
# else a form with a page chooser, whose choice is checked (the user may add under it, the type may be created there).
# With WAGTAIL_I18N_ENABLED the parents are in one locale: `?locale=<language code>` (a 404 for an unknown one), else
# the default locale.

"""
    valid_parent_pages(T, user; locale = nothing) -> QuerySet

The pages a page of type `T` may be created under by `user` (Wagtail's `get_valid_parent_pages`): of `T`'s allowed parent
types, in `locale` (when given), and below a page the user has the add permission at (any, for a superuser).
"""
function valid_parent_pages(@nospecialize(T), user; locale = nothing)
    cts = Any[get_for_model(P).id for P in allowed_parent_page_models(T)]
    qs = filter(objects(Page); content_type_id__in = cts)
    locale === nothing || (qs = filter(qs; locale_id = locale.id))
    is_superuser(user) && return qs
    can_add = collect(values_list(pages_user_has_any_permission_for(user, ["add"]), :id; flat = true))
    filter(qs; id__in = can_add)
end

"The locale a view of page type `T` works in (Wagtail's LocaleMixin.get_locale): `?locale=`, else the default one; nothing without i18n."
function view_locale(req, @nospecialize(T))
    (i18n_enabled() && is_translatable_model(T)) || return nothing
    code = strip(get(req.GET, "locale", ""))
    isempty(code) && return default_locale()
    l = first(filter(objects(Locale); language_code = code))
    l === nothing && throw(Http404("No locale $code"))
    l
end

"The parent chooser's form (Wagtail's ParentChooserForm): `parent_page`, checked for the user's add permission and the type."
function parent_chooser_form(@nospecialize(T), user, data = nothing)
    Juango.Form(Pair{Symbol,Any}[
        :parent_page => Juango.ModelChoiceField(objects(Page); label = gettext("Parent page"),
                                                help_text = gettext("The new page will be a child of this given parent page."),
                                                widget = AdminPageChooser(; target_models = allowed_parent_page_models(T), can_choose_root = true,
                                                                          user_perms = "add_subpage"))];
        data = data, name = "ParentChooserForm", clean = function (f)
            p = get(f.cleaned_data, :parent_page, nothing)
            p === nothing && return
            parent = specific(p)
            title = admin_display_title(parent)
            if !can_add_subpage(page_permissions(parent, user))
                Juango.add_error!(f, :parent_page, fmt("You do not have permission to create a page under \"%(page_title)s\".", (; page_title = title)))
            elseif !can_create_at(T, parent)
                Juango.add_error!(f, :parent_page, fmt("You cannot create a page of type \"%(page_type)s\" under \"%(page_title)s\".",
                                                       (; page_type = verbose_type_name(T), page_title = title)))
            end
        end)
end

function choose_parent_view(req::Request; app, model)
    T = page_type_of(app, model)
    locale = view_locale(req, T)
    add_url(p) = admin_url("add"; app = app, model = model, parent_page_id = p)
    if req.method == "POST"
        form = parent_chooser_form(T, req.user, req.POST)
        Juango.is_valid(form) && return redirect_to(add_url(form.cleaned_data[:parent_page].id))
    else
        # (only one place it can go: there)
        ids = collect(values_list(order_by(valid_parent_pages(T, req.user; locale = locale), "path")[1:2], :id; flat = true))
        length(ids) == 1 && return redirect_to(add_url(ids[1]))
        form = parent_chooser_form(T, req.user)
    end
    sub = verbose_type_name(T)
    # (Wagtail's GenericChooseParentView's breadcrumbs: the type's usage view, then this)
    crumbs = Any[Dict{String,Any}("url" => type_use_url(app, model), "title" => uppercasefirst(string(modelmeta(T).verbose_name_plural))),
                 Dict{String,Any}("url" => "", "title" => gettext("Choose parent"), "sublabel" => sub)]
    render_admin(req, "pages/choose_parent.html", gettext("Choose parent"); form = form, breadcrumbs = crumbs, subtitle = sub, locale = locale,
                 action_url = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
                 field_html = SafeString(string(Juango.widget_html(Juango.BoundField(form, form.fields[1])))),
                 errors = get(form.errors, :parent_page, String[]),
                 submit_button_label = fmt("Create a new %(model_name)s", (; model_name = string(modelmeta(T).verbose_name))))
end

# --- the pages of a type (Wagtail's ContentTypeUseView, `wagtailadmin_pages:type_use`) -------------------------------------
#
#     cmsadmin:type_use (app, model)            pages/usage/<app>/<model>/
#     cmsadmin:type_use_results (app, model)    pages/usage/<app>/<model>/results/
#
# Every page of a type in the whole tree (those the user may explore, as the explorer's search), searched, filtered as the
# explorer is and ordered, with the explorer's row actions (their links come back here) and bulk actions, and an
# "Add <type>" button to the type's parent chooser.

type_use_url(app, model) = admin_url("type_use"; app = app, model = model)

function type_use_listing(req, app, model; results_only::Bool = false)
    T = page_type_of(app, model)
    user_has_any_page_permission(req.user, ["add", "change", "publish", "bulk_delete", "lock", "unlock"]) || throw(Juango.PermissionDenied())
    q = strip(get(req.GET, "q", ""))
    searching = !isempty(q)
    apply_filters, filter_form, active = explorer_filters(req)
    pages = filter(objects(Page); pk__in = collect(values_list(objects(T), :pk; flat = true)))      # (the type's subtypes' pages too)
    pages, locale_filter = explorer_locale_filter(req, pages)
    locale_filter === nothing || pushfirst!(active, merge(locale_filter, Dict{String,Any}("param" => "locale")))
    filtering = !isempty(active)
    if !is_superuser(req.user) && (!searching || get(settings, :WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS, true))
        pages = filter(pages; pk__in = collect(values_list(explorable_pages(req.user), :pk; flat = true)))
    end
    pages = apply_filters(pages)
    valid = String[o for o in EXPLORER_ORDERINGS if o != "ord" && !(o in ("content_type", "-content_type"))]
    default = searching && !haskey(req.GET, "ordering") ? nothing : "-latest_revision_created_at"
    ordering = get(req.GET, "ordering", default)
    ordering in valid || (ordering = default)
    ranked = nothing
    searching && ((pages, _, ranked) = page_filter_search(q, pages; ordered = ordering !== nothing))
    if ordering !== nothing
        pages = ordering in ("latest_revision_created_at", "-latest_revision_created_at") ?
                    order_by(pages, startswith(ordering, "-") ? Juango.Desc(:latest_revision_created_at; nulls_first = true) :
                                                                Juango.Asc(:latest_revision_created_at; nulls_first = true), "path") :
                    order_by(pages, ordering, "path")
    end
    paginator = Juango.Paginator(in_ranked_order(pages, ranked), 50)
    pg = Juango.get_page(paginator, get(req.GET, "p", "1"))
    index_url = type_use_url(app, model)
    rows = Any[]
    for p in pg
        row = page_row(req, specific(p))
        pa = p.depth > 1 ? get_parent(p) : nothing
        pa === nothing || (row["parent"] = Dict{String,Any}("title" => admin_display_title(specific(pa)), "url" => explore_url(pa)))
        push!(rows, row)
    end
    plural = uppercasefirst(string(modelmeta(T).verbose_name_plural))
    n = paginator.count
    ctx = (; type_use = true, is_root = true, page_obj = pg, pages = rows, object_list = Any[specific(p) for p in pg], ordering = ordering,
           q = q, query_string = q, is_searching = searching, is_filtering = filtering, active_filter = locale_filter, active_filters = active,
           filters = filter_form, index_url = index_url, results_url = admin_url("type_use_results"; app = app, model = model),
           result_count = n, result_range = n == 0 ? "0" : string(pg.start_index) * "-" * string(pg.end_index), show_type_ordering = false,
           listing_next = index_url, subtitle = verbose_type_name(T),
           add_url = admin_url("choose_parent"; app = app, model = model),
           add_label = fmt("Add %(model_name)s", (; model_name = string(modelmeta(T).verbose_name))),
           breadcrumbs = Any[Dict{String,Any}("url" => index_url, "title" => plural)],
           bulk_actions = bulk_action_buttons(Page), bulk_actions_next = index_url,
           bulk_actions_extra = searching ? Any[bulk_extra("q", q)] : Any[], sort_urls = sort_urls(req, ordering))
    results_only ? render_admin(req, "pages/index_results.html", gettext("Pages using"); ctx...) :
                   render_admin(req, "pages/type_use.html", gettext("Pages using"); ctx...)
end
"`pages/usage/<app>/<model>/` (Wagtail's ContentTypeUseView): the pages of a type."
type_use_view(req::Request; app, model) = type_use_listing(req, app, model)
"The type's pages alone (Wagtail's `type_use_results`, which the filters reload)."
type_use_results_view(req::Request; app, model) = type_use_listing(req, app, model; results_only = true)

cms_choose_parent_admin_urls(v) = Any[
    Juango.path("pages/create/<str:app>/<str:model>/", v(choose_parent_view); name = "choose_parent"),
    Juango.path("pages/usage/<str:app>/<str:model>/", v(type_use_view); name = "type_use"),
    Juango.path("pages/usage/<str:app>/<str:model>/results/", v(type_use_results_view); name = "type_use_results"),
]
