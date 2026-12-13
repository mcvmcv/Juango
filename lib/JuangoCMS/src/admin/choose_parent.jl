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
    # (Wagtail's breadcrumbs start at the type's usage view, which JuangoCMS doesn't have)
    crumbs = Any[Dict{String,Any}("url" => "", "title" => gettext("Choose parent"), "sublabel" => sub)]
    render_admin(req, "pages/choose_parent.html", gettext("Choose parent"); form = form, breadcrumbs = crumbs, subtitle = sub, locale = locale,
                 action_url = req.path * (isempty(req.query_string) ? "" : "?" * req.query_string),
                 field_html = SafeString(string(Juango.widget_html(Juango.BoundField(form, form.fields[1])))),
                 errors = get(form.errors, :parent_page, String[]),
                 submit_button_label = fmt("Create a new %(model_name)s", (; model_name = string(modelmeta(T).verbose_name))))
end

cms_choose_parent_admin_urls(v) = Any[
    Juango.path("pages/create/<str:app>/<str:model>/", v(choose_parent_view); name = "choose_parent"),
]
