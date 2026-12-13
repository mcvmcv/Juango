# Simple translation (Wagtail's wagtail.contrib.simple_translation): the editor's "Translate" action for pages and
# translatable snippets, which copies them into the locales chosen (`copy_for_translation`) for translators to edit;
# the "Translate" buttons; the cascade of deleting, moving and unpublishing to the translations in other trees and,
# with `WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE`, a new page's aliases in every other locale. A user needs the
# `cmssimpletranslation.submit_translation` permission, and to be allowed to edit the page or snippet.

const SUBMIT_TRANSLATION_PERMISSION = "cmssimpletranslation.submit_translation"
simple_translation_installed() = Juango.is_installed("cmssimpletranslation")
"The submit_translation permission (Wagtail's `register_submit_translation_permission`)."
submit_translation_permissions() =
    filter(objects(Juango.Permission); content_type__app_label = "cmssimpletranslation", codename = "submit_translation")
"The locales an object (a page or a translatable object) has no translation in, as a queryset."
untranslated_locales(@nospecialize(obj)) =
    exclude(objects(Locale); id__in = collect(values_list(get_translations(obj; inclusive = true), :locale_id; flat = true)))

# --- the form (Wagtail's SubmitTranslationForm) -------------------------------------------------------------------------

"The locales' checkboxes, those whose parent page isn't translated disabled (Wagtail's CheckboxSelectMultipleWithDisabledOptions)."
struct LocaleCheckboxes <: Juango.AbstractWidget
    base::Juango.CheckboxSelectMultiple
    choices::Vector{Tuple{Int,String}}
    disabled_values::Vector{Int}
end
function Juango.render(w::LocaleCheckboxes, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    selected = Set(string(v) for v in (value === nothing ? Any[] : value isa AbstractVector ? value : Any[value]))
    io = IOBuffer()
    for (id, label) in w.choices
        if id in w.disabled_values
            print(io, "<label class=\"disabled\"><input type=\"checkbox\" name=\"", hesc(name), "\" value=\"", id, "\" disabled> ", hesc(label), "</label>")
        else
            print(io, "<label><input type=\"checkbox\" name=\"", hesc(name), "\" value=\"", id, "\" data-action=\"w-bulk#toggle\" data-w-bulk-target=\"item\"",
                  string(id) in selected ? " checked" : "", "> ", hesc(label), "</label>")
        end
    end
    SafeString(String(take!(io)))
end

"The translate form (Wagtail's SubmitTranslationForm): `form`, and `show_submit` (false when every locale is disabled)."
struct SubmitTranslationForm
    form::Juango.Form
    show_submit::Bool
end

"""
    submit_translation_form(obj; data = nothing, user = nothing) -> SubmitTranslationForm

The locales to translate a page or translatable object into: those it has no translation in, a page's disabled where
its parent isn't translated; for a page with child pages the user may copy too, "Include subtree".
"""
function submit_translation_form(@nospecialize(instance); data = nothing, user = nothing)
    hide_subtree, show_submit, subtree_label = true, true, gettext("Include subtree")
    page = is_page(instance)
    if page
        n = count(get_descendants(instance))
        can_desc = n > 0 && (user === nothing || can_copy(page_permissions(instance, user); recursive = true))
        if can_desc
            hide_subtree = false
            subtree_label = fmt(n == 1 ? "Include subtree (%(descendant_count)s page)" : "Include subtree (%(descendant_count)s pages)",
                                (; descendant_count = n))
        end
    end
    untranslated = untranslated_locales(instance)
    ulist = collect(untranslated)
    hide_select_all = length(ulist) < 2
    disabled, help = Int[], ""
    if page
        parent = page_parent(instance)
        allowed = parent.depth == 1 ? collect(values_list(objects(Locale), :id; flat = true)) :
                                      collect(values_list(get_translations(parent; inclusive = true), :locale_id; flat = true))
        disabled = Int[i for i in values_list(exclude(objects(Locale); id__in = allowed), :id; flat = true)]
        if !isempty(disabled)
            url = admin_url("submit_page_translation"; page_id = parent.id)
            one = length(disabled) == 1
            help = SafeString(hesc(gettext(one ? "A locale is disabled because a parent page is not translated." :
                                                 "Some locales are disabled because some parent pages are not translated.")) *
                              "<br><a href=\"" * hesc(url) * "\">" *
                              hesc(gettext(one ? "Translate the parent page." : "Translate the parent pages.")) * "</a>")
        end
        hide_select_all = length(ulist) == 1 || length(ulist) - length(disabled) == 0
        length(ulist) == length(disabled) && (show_submit = false)
    end
    fields = Pair{Symbol,Any}[
        :select_all => Juango.BooleanField(; label = gettext("Select all"), required = false,
                                           widget = hide_select_all ? Juango.HiddenInput() :
                                                    Juango.CheckboxInput(Dict("data-action" => "w-bulk#toggleAll", "data-w-bulk-target" => "all"))),
        :locales => Juango.ModelMultipleChoiceField(untranslated; label = gettext("Locales"), help_text = help,
                                                    widget = LocaleCheckboxes(Juango.CheckboxSelectMultiple(), Tuple{Int,String}[(l.id, locale_display_name(l)) for l in ulist], disabled)),
        :include_subtree => Juango.BooleanField(; label = subtree_label, required = false, help_text = gettext("All child pages will be created."),
                                                widget = hide_subtree ? Juango.HiddenInput() : Juango.CheckboxInput()),
    ]
    SubmitTranslationForm(Juango.Form(fields; data = data, name = "SubmitTranslationForm"), show_submit)
end

# --- the views (Wagtail's SubmitPageTranslationView and SubmitSnippetTranslationView) -----------------------------------

function require_submit_translation(req)
    simple_translation_installed() || throw(Http404("The simple translation app isn't installed"))
    Juango.has_perm(req.user, SUBMIT_TRANSLATION_PERMISSION) || throw(Juango.PermissionDenied())
end

"The form's locales, named for the message: the one's name, or \"N locales\"."
translated_locales_name(locales) = length(locales) == 1 ? locale_display_name(locales[1]) :
    fmt("%(locales_count)s locales", (; locales_count = length(locales)))

function render_submit_translation(req, title, subtitle, f::SubmitTranslationForm)
    render_admin(req, "simple_translation/submit_translation.html", title; subtitle = subtitle, form = f,
                 form_html = SafeString(image_form_html(f.form)), show_submit = f.show_submit)
end

function submit_page_translation_view(req::Request; page_id)
    require_submit_translation(req)
    page = admin_page(page_id)
    page.depth == 1 && throw(Http404("The root page can't be translated"))
    can_edit(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    if req.method == "POST"
        f = submit_translation_form(page; data = req.POST, user = req.user)
        if Juango.is_valid(f.form)
            include_subtree = f.form.cleaned_data[:include_subtree] === true
            can_copy(page_permissions(page, req.user); recursive = include_subtree) || throw(Juango.PermissionDenied())
            locales = collect(f.form.cleaned_data[:locales])
            atomic() do
                for l in locales
                    copy_for_translation(page, l; include_subtree = include_subtree, user = req.user, skip_permission_checks = true)
                end
            end
            Juango.Messages.success!(req, fmt("The page '%(page_title)s' was successfully created in %(locales)s",
                                              (; page_title = admin_display_title(page), locales = translated_locales_name(locales)));
                                     fail_silently = true)
            length(locales) == 1 && return redirect_to(admin_url("edit"; page_id = get_translation(page, locales[1]).id))
            return redirect_to(admin_url("explore"; parent_page_id = get_parent(page).id))
        end
    else
        f = submit_translation_form(page; user = req.user)
    end
    render_submit_translation(req, gettext("Translate page"), admin_display_title(page), f)
end

"A snippet model by its app label and model name (Wagtail's `get_snippet_model_from_url_params`), or a 404."
function snippet_model_from_url(app_label, model_name)
    for T in snippet_models()
        modelmeta(T).app == app_label && lowercase(string(nameof(T))) == model_name && return T
    end
    throw(Http404("No snippet model $app_label.$model_name"))
end

function submit_snippet_translation_view(req::Request; app_label, model_name, pk)
    require_submit_translation(req)
    T = snippet_model_from_url(app_label, model_name)
    is_translatable_model(T) || throw(Http404("$app_label.$model_name isn't translatable"))
    vs = snippet_viewset(T)
    obj = viewset_object(vs, req, pk)
    is_draftstate_model(T) && (obj = latest_revision_as_object(obj))
    user_has_permission_for_instance(vs.permission_policy, req.user, "change", obj) || throw(Juango.PermissionDenied())
    name = string(modelmeta(T).verbose_name)
    if req.method == "POST"
        f = submit_translation_form(obj; data = req.POST, user = req.user)
        if Juango.is_valid(f.form)
            locales = collect(f.form.cleaned_data[:locales])
            atomic() do
                foreach(l -> save!(copy_for_translation(obj, l)), locales)
            end
            Juango.Messages.success!(req, fmt("Successfully created %(locales)s for %(model_name)s '%(object)s'",
                                              (; locales = translated_locales_name(locales), model_name = name, object = string(obj)));
                                     fail_silently = true)
            target = length(locales) == 1 ? get_translation(obj, locales[1]) : obj
            return redirect_to(viewset_url(vs, "edit", target))
        end
    else
        f = submit_translation_form(obj; user = req.user)
    end
    render_submit_translation(req, fmt("Translate %(model_name)s", (; model_name = name)), string(obj), f)
end

function cms_simple_translation_admin_urls(v)
    Any[
        Juango.path("translation/submit/page/<int:page_id>/", v(submit_page_translation_view); name = "submit_page_translation"),
        Juango.path("translation/submit/snippet/<str:app_label>/<str:model_name>/<str:pk>/", v(submit_snippet_translation_view);
                    name = "submit_snippet_translation"),
    ]
end

# --- the hooks (Wagtail's simple_translation wagtail_hooks and models) ---------------------------------------------------

"The explorer's \"Translate\" button of a page with a locale to translate it into (Wagtail's `page_listing_more_buttons`)."
function simple_translation_page_listing_buttons(@nospecialize(page), user)
    (simple_translation_installed() && Juango.has_perm(user, SUBMIT_TRANSLATION_PERMISSION) && page.depth > 1) || return Any[]
    exists(untranslated_locales(page)) || return Any[]
    Any[Button(gettext("Translate"), admin_url("submit_page_translation"; page_id = page.id); priority = 60, attrs = Dict("icon" => "globe"))]
end
"The edit page's \"Translate\" button (Wagtail's `page_header_buttons`)."
function simple_translation_page_header_buttons(@nospecialize(page), user)
    (simple_translation_installed() && page.depth > 1 && Juango.has_perm(user, SUBMIT_TRANSLATION_PERMISSION)) || return Any[]
    exists(untranslated_locales(page)) || return Any[]
    Any[Button(gettext("Translate"), admin_url("submit_page_translation"; page_id = page.id); priority = 80,
               attrs = Dict("icon" => "globe", "title" => gettext("Translate this page")))]
end
"A translatable snippet's \"Translate\" button in its listing's More menu (Wagtail's `register_snippet_listing_buttons`)."
function simple_translation_snippet_buttons(@nospecialize(snippet), user, next_url = nothing)
    T = typeof(snippet)
    (simple_translation_installed() && is_translatable_model(T) && Juango.has_perm(user, SUBMIT_TRANSLATION_PERMISSION)) || return Any[]
    exists(untranslated_locales(snippet)) || return Any[]
    Any[Button(gettext("Translate"), admin_url("submit_snippet_translation"; app_label = modelmeta(T).app,
                                               model_name = lowercase(string(nameof(T))), pk = Juango.Admin.admin_pk(snippet));
               priority = 100, attrs = Dict("icon" => "globe"))]
end

"""
The translations deleting, moving or unpublishing a page takes with it, with `WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE`
(Wagtail's `construct_translated_pages_to_cascade_actions`): to unpublish, those that aren't aliases; to move or
delete, all of them.
"""
function simple_translation_cascade(pages, action)
    (simple_translation_installed() && get(settings, :WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE, false) === true) || return nothing
    out = Dict{Any,Any}()
    for p in pages
        if action == "unpublish"
            out[p] = collect(filter(translation_of(objects(Page), p); alias_of__isnull = true))
        elseif action in ("move", "delete")
            out[p] = collect(translation_of(objects(Page), p))
        end
    end
    out
end

"""
A new page's aliases in every other locale, with `WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE` (Wagtail's `after_create_page`
receiver): the trees stay in step.
"""
function simple_translation_after_create_page(req, @nospecialize(page))
    (simple_translation_installed() && get(settings, :WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE, false) === true) || return nothing
    for l in exclude(objects(Locale); id = page.locale_id)
        has_translation(page, l) || copy_for_translation(page, l; copy_parents = true, alias = true)
    end
    nothing
end
