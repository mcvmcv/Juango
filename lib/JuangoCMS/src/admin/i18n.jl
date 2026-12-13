# The editor's translations (with WAGTAIL_I18N_ENABLED; Wagtail's LocaleComponent, the explorer's locale filter, and the
# cascades of the page views): the locale of the page being explored, edited or made, with links to its translations;
# the explorer's `?locale=` filter; the translations and aliases in other trees that deleting, moving or unpublishing a
# page takes with it (the hook `construct_translated_pages_to_cascade_actions`, which simple translation registers); the
# page listing's and the edit page's extra buttons (the hooks `register_page_listing_more_buttons` and
# `register_page_header_buttons`: `(page, user) -> buttons`).

"""
The locale selector's context (Wagtail's LocaleComponent): the locale's name, the id of its heading
(`status-sidebar-<name>`), and links to others (`(url, code, name)`).
"""
function locale_selector(@nospecialize(locale), links)
    locale === nothing && return nothing
    name = locale_display_name(locale)
    Dict{String,Any}("name" => name, "code" => string(locale.language_code), "id" => "status-sidebar-" * Juango.slugify(name),
                     "links" => Any[Dict{String,Any}("url" => u, "code" => string(l.language_code), "name" => locale_display_name(l))
                                    for (u, l) in links])
end

"The other translations of a page the user may do `can` on (`can_edit`, `can_add_subpage`, ...): (translation, its locale) pairs."
function translations_user_can(@nospecialize(page), user, can)
    out = Any[]
    for t in order_by(select_related(get_translations(get(objects(Page); id = page.id)), :locale), "locale__language_code")
        l = t.locale                                      # (the caller's link names it)
        can(page_permissions(specific(t), user)) && push!(out, (t, l))
    end
    out
end

"The explorer's locale selector: the explored page's locale and its translations the user may explore."
function explorer_locale_selector(req, @nospecialize(parent))
    (i18n_enabled() && parent.depth > 1) || return nothing
    root = explorable_root_page(req.user)
    links = root === nothing ? Any[] :
        Any[(explore_url(t), t.locale) for t in order_by(select_related(filter(get_translations(get(objects(Page); id = parent.id));
                                                                               path__startswith = root.path), :locale), "locale__language_code")]
    locale_selector(parent.locale, links)
end

"The explorer's `?locale=` filter (Wagtail's LocaleFilter): the pages of that locale, and the filter's pill."
function explorer_locale_filter(req, pages)
    i18n_enabled() || return pages, nothing
    code = strip(get(req.GET, "locale", ""))
    isempty(code) && return pages, nothing
    loc = first(filter(objects(Locale); language_code = code))
    pages = loc === nothing ? none(pages) : filter(pages; locale_id = loc.id)
    rest = Dict{String,String}(k => v for (k, v) in pairs(req.GET) if k != "locale" && k != "p")
    clear = "?" * query_string(rest)
    pages, Dict{String,Any}("label" => gettext("Locale") * ": " * (loc === nothing ? code : locale_display_name(loc)), "clear_url" => clear)
end

"The edit page's locale selector: the page's locale, and its translations the user may edit."
function edit_locale_selector(req, @nospecialize(page))
    i18n_enabled() || return nothing
    locale_selector(page.locale, Any[(admin_url("edit"; page_id = t.id), l) for (t, l) in translations_user_can(page, req.user, can_edit)])
end

"""
The create page's locale (Wagtail's CreateView): the parent's; under the root, with WAGTAIL_I18N_ENABLED, `?locale=`
(a 404 if there's no such locale). Its selector: under the root, the other locales; else the parent's translations
where the user may add the page.
"""
function create_locale(req, @nospecialize(parent))
    loc = get(objects(Locale); id = parent.locale_id)
    if i18n_enabled() && parent.depth == 1
        code = strip(something(get(req.GET, "locale", nothing), get(req.POST, "locale", nothing), ""))
        if !isempty(code)
            loc = first(filter(objects(Locale); language_code = code))
            loc === nothing && throw(Http404("No locale $code"))
        end
    end
    loc
end
function create_locale_selector(req, @nospecialize(parent), @nospecialize(T), locale)
    (i18n_enabled() && locale !== nothing) || return nothing
    app, model = modelmeta(T).app, lowercase(string(nameof(T)))
    links = if parent.depth == 1
        Any[(admin_url("add"; app = app, model = model, parent_page_id = parent.id) * "?locale=" * Juango.urlquote(string(l.language_code)), l)
            for l in exclude(objects(Locale); id = locale.id)]
    else
        Any[(admin_url("add"; app = app, model = model, parent_page_id = t.id), l) for (t, l) in translations_user_can(parent, req.user, can_add_subpage)]
    end
    locale_selector(locale, links)
end

"The pages in other trees an action on `page` takes with it (`construct_translated_pages_to_cascade_actions`, with WAGTAIL_I18N_ENABLED)."
function pages_to_cascade(@nospecialize(page), action)
    i18n_enabled() || return Any[]
    out = Any[]
    for (_, ps) in translated_pages_to_cascade(Any[page], action)
        for p in ps
            any(q -> q.id == p.id, out) || p.id == page.id || push!(out, specific(p))
        end
    end
    out
end

"Whether a page's parent is a translation of `parent` (or `parent` itself): its place mirrors the page's, so it follows it."
same_place(@nospecialize(p), parent_translation_ids) = (q = page_parent(p); q !== nothing && q.id in parent_translation_ids)

"The extra buttons of a page in the explorer (the hook `register_page_listing_more_buttons`: `(page, user) -> buttons`)."
page_listing_more_buttons(req, @nospecialize(page)) = Any[b for h in get_hooks("register_page_listing_more_buttons") for b in h(page, req.user)]
"The extra buttons of the edit page's header (the hook `register_page_header_buttons`: `(page, user) -> buttons`)."
page_header_buttons(req, @nospecialize(page)) = Any[b for h in get_hooks("register_page_header_buttons") for b in h(page, req.user)]

# --- snippets and other translatable models in the generic views -------------------------------------------------------

"Whether a viewset's model gets the locale features (Wagtail's LocaleMixin.i18n_enabled)."
viewset_i18n(vs) = i18n_enabled() && is_translatable_model(vs.model)

"""
The listing's locale filter (Wagtail's WagtailFilterSet locale filter): the content languages that have a locale, when
there are two or more; the selected one (`?locale=`), by default the active locale's.
"""
viewset_locale_choices(vs) = viewset_i18n(vs) ? locale_filter_choices() : Any[]
"A locale filter's choices (code, name): the content languages that have a locale."
function locale_filter_choices()
    have = Set(string(c) for c in values_list(objects(Locale), :language_code; flat = true))
    Any[Dict{String,Any}("code" => c, "name" => n) for (c, n) in content_language_list() if c in have]
end
"A queryset of translatable objects filtered by `?locale=` (none for an unknown code)."
function locale_filtered(req, qs)
    code = strip(get(req.GET, "locale", ""))
    isempty(code) && return qs
    lid = first(values_list(filter(objects(Locale); language_code = code), :id; flat = true))
    lid === nothing ? none(qs) : filter(qs; locale_id = lid)
end
function viewset_locale_filter(vs, req, qs; with_locale::Bool = false)
    viewset_i18n(vs) || return qs
    with_locale && (qs = select_related(qs, :locale))    # (for the listing's locale column)
    locale_filtered(req, qs)
end
"The listing's locale column (Wagtail's LocaleColumn): the object's locale, as a label."
viewset_locale_cell(@nospecialize(obj)) = SafeString("<span class=\"w-status w-status--label\">" * hesc(locale_display_name(obj.locale)) * "</span>")
"The listing's locale column, with translations (Wagtail's IndexView adds it when i18n is enabled)."
viewset_locale_column(vs) = viewset_i18n(vs) ? Any[ListColumn("locale", gettext("Locale"), nothing, viewset_locale_cell)] : Any[]
"The locale a new object of the viewset's model is made in: `?locale=`, else the active locale's (Wagtail's LocaleMixin.get_locale)."
function viewset_locale(vs, req)
    viewset_i18n(vs) || return nothing
    code = strip(get(req.GET, "locale", ""))
    if !isempty(code)
        l = first(filter(objects(Locale); language_code = code))
        l === nothing || return l
    end
    try active_locale() catch e; e isa Union{DoesNotExist,KeyError} || rethrow(); nothing end
end
"""
The locale selector of a translatable object's form: its locale, and its translations' edit views (creating: the add
view in the other locales).
"""
function viewset_locale_selector(vs, @nospecialize(obj); creating::Bool = false)
    (viewset_i18n(vs) && obj.locale_id !== nothing) || return nothing
    creating && return locale_selector(obj.locale, Any[(viewset_url(vs, "add") * "?locale=" * Juango.urlquote(string(l.language_code)), l)
                                                       for l in exclude(objects(Locale); id = obj.locale_id)])
    locale_selector(obj.locale, Any[(viewset_url(vs, "edit", t), t.locale)
                                    for t in order_by(select_related(get_translations(obj), :locale), "locale__language_code")])
end
"The add view's `?locale=` for a new object's locale (empty without translations)."
viewset_locale_query(vs, @nospecialize(obj)) =
    viewset_i18n(vs) && obj.locale_id !== nothing ? "?locale=" * Juango.urlquote(string(obj.locale.language_code)) : ""
"The listing's add button's `?locale=`: the filtered locale, else the active one's (Wagtail's IndexView.get_add_url)."
function viewset_add_locale_query(vs, req)
    l = viewset_locale(vs, req)
    l === nothing ? "" : "?locale=" * Juango.urlquote(string(l.language_code))
end

"The create page's extra context: the locale selector, and under the root the locale's hidden input."
create_locale_extras(req, @nospecialize(parent), @nospecialize(T), @nospecialize(page)) =
    (; locale_selector = create_locale_selector(req, parent, T, page.locale),
       locale_input = i18n_enabled() && parent.depth == 1 ? string(page.locale.language_code) : nothing)

"""
The delete page's count of the translations deleted with the page (aliases follow their pages: not counted) and of
their child pages, and its sentence (Wagtail's confirm_delete.html).
"""
function cascade_delete_context(@nospecialize(page), cascade, descendant_count)
    tc = count(p -> p.alias_of_id === nothing, cascade)
    tdc = sum((count(filter(get_descendants(p); alias_of__isnull = true)) for p in Any[page; cascade]); init = 0)
    msg = nothing
    if tc > 0
        lead = descendant_count > 0 ? "It will also delete" : "Deleting this page will also delete"
        children = tdc == 1 ? "translated child page" : "translated child pages"
        msg = tdc > 0 ? (tc == 1 ? "$lead 1 translation and its combined $tdc $children." :
                                   "$lead $tc translations and their combined $tdc $children.") :
              descendant_count > 0 ? (tc == 1 ? "$lead $tc translation." : "$lead $tc translations.") :
              (tc == 1 ? "$lead $tc translation of this page." : "$lead $tc translations of this page.")
    end
    (; translation_count = tc, translation_descendant_count = tdc, translation_message = msg)
end

"Delete the cascade's pages that were in the same place as the deleted page (under a translation of its parent)."
function delete_cascade!(@nospecialize(parent), cascade)
    isempty(cascade) && return
    ids = Set(values_list(get_translations(get(objects(Page); id = parent.id)), :id; flat = true))
    for p in cascade
        q = first(filter(objects(Page); id = p.id))
        (q !== nothing && same_place(q, ids)) && delete_page!(specific(q))
    end
end

"Move the cascade's pages that were in the same place as the moved page to the destination's translation in their locale, if there's one."
function move_cascade!(@nospecialize(old_parent), @nospecialize(dest), cascade)
    isempty(cascade) && return
    ids = Set(values_list(get_translations(get(objects(Page); id = old_parent.id)), :id; flat = true))
    for p in cascade
        q = specific(get(objects(Page); id = p.id))
        same_place(q, ids) || continue
        d = get_translation_or_none(get(objects(Page); id = dest.id), q.locale_id)
        d === nothing || move_page!(q, d, "last-child")
    end
end
