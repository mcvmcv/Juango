# --- internationalisation: locales and translations (Wagtail's wagtail.models.i18n, CopyForTranslationAction and
# CopyPageForTranslationAction, and wagtail.coreutils' content languages) -----------------------------------------------
#
#     configure!(WAGTAIL_I18N_ENABLED = true, LANGUAGES = [("en", "English"), ("fr", "French")],
#                WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")])
#     fr = create(Locale; language_code = "fr")
#     fr_home = copy_for_translation(home, fr)                 # a draft copy under the French tree (the root: a sibling)
#     fr_post = copy_for_translation(post, fr; copy_parents = true)     # the parents it needs, as aliases
#     get_translations(post); get_translation(post, fr); post.localized   # the active language's version
#
#     @model struct Advert <: TranslatableMixin              # a model of your own with translations
#         text = CharField(max_length = 255)
#     end
#     fr_advert = copy_for_translation(advert, fr); save!(fr_advert)   # (unsaved, as Wagtail's)
#
# Every page has a `locale` and a `translation_key` (a UUID shared by its translations). A model of your own gets them
# from `TranslatableMixin` (or, when it already has another supertype, by declaring the two fields and the
# unique_together itself: `is_translatable_model` looks for the fields). The rest of the CMS does what Wagtail's does with
# `WAGTAIL_I18N_ENABLED`: URLs in each tree's language (with `i18n_patterns`), `localized`, the editor's locale switcher.

# --- content languages (Wagtail's coreutils) ------------------------------------------------------------------------

"Django's LANGUAGE_CODE_MAX_LENGTH: longer codes are never looked up."
const CMS_LANGUAGE_CODE_MAX_LENGTH = 500

"Django's LANG_INFO fallbacks (the Chinese variants)."
const CMS_LANG_FALLBACKS = Dict("zh-cn" => ["zh-hans"], "zh-hk" => ["zh-hant"], "zh-mo" => ["zh-hant"], "zh-my" => ["zh-hans"],
                                "zh-sg" => ["zh-hans"], "zh-tw" => ["zh-hant"])

"`WAGTAIL_CONTENT_LANGUAGES` as `(code, name)` pairs, in order (by default the language of `LANGUAGE_CODE` alone)."
function content_language_list()
    languages = Dict{String,String}(string(first(l)) => string(last(l)) for l in settings.LANGUAGES)
    cl = get(settings, :WAGTAIL_CONTENT_LANGUAGES, nothing)
    out = Tuple{String,String}[]
    if cl === nothing
        code = lowercase(string(settings.LANGUAGE_CODE))
        v = Juango.supported_variant_or_nothing(code)
        v === nothing || (code = v)
        name = get(languages, code, nothing)
        if name === nothing
            code = String(split(code, '-')[1])
            name = get(languages, code, nothing)
            name === nothing && (name = string(settings.LANGUAGE_CODE); languages[code] = name)
        end
        push!(out, (code, name))
    else
        for l in cl
            push!(out, (string(first(l)), string(last(l))))
        end
    end
    for (code, _) in out
        haskey(languages, code) || throw(ImproperlyConfigured("The language $code is specified in WAGTAIL_CONTENT_LANGUAGES but not LANGUAGES. " *
                                                              "WAGTAIL_CONTENT_LANGUAGES must be a subset of LANGUAGES."))
    end
    out
end

"""
    get_content_languages() -> Dict

The content languages, code => name (Wagtail's): `WAGTAIL_CONTENT_LANGUAGES`, or the language of `LANGUAGE_CODE`. Each
must be in `LANGUAGES` (else `ImproperlyConfigured`).
"""
get_content_languages() = Dict{String,String}(content_language_list())

"""
    get_supported_content_language_variant(code; strict = false) -> String

The content language to use for a language code (Wagtail's, as Django's `get_supported_language_variant` but over the
content languages): the code, its fallback, its base language (`de-ch` -> `de`), or unless `strict` another variant of
the base (`pt` -> `pt-br`). Throws `KeyError` (Python's LookupError) if none.
"""
function get_supported_content_language_variant(code; strict::Bool = false)
    c = code === nothing ? "" : lowercase(string(code))
    (isempty(c) || length(c) > CMS_LANGUAGE_CODE_MAX_LENGTH) && throw(KeyError(code))
    possible = String[c]
    append!(possible, get(CMS_LANG_FALLBACKS, c, String[]))
    generic = String(split(c, '-')[1])
    push!(possible, generic)
    supported = content_language_list()
    for p in possible
        any(l -> first(l) == p, supported) && return p
    end
    if !strict
        for (s, _) in supported
            startswith(s, generic * "-") && return s
        end
    end
    throw(KeyError(code))
end
content_variant_or_nothing(code) = try get_supported_content_language_variant(code) catch e; e isa KeyError ? nothing : rethrow() end

"`i18n_enabled()`: `WAGTAIL_I18N_ENABLED`, which turns on the CMS's translations (false by default)."
i18n_enabled() = get(settings, :WAGTAIL_I18N_ENABLED, false) === true

"""
    get_dummy_request(; path = "/", site = nothing) -> Request

A GET request for `path` (Wagtail's `get_dummy_request`), from the site's host and port, else the first of
`ALLOWED_HOSTS` (`example.com` for `*`): to give `page_url` and the like a request when there's none.
"""
function get_dummy_request(; path = "/", site = nothing)
    host = if site !== nothing
        site.port == 80 ? site.hostname : "$(site.hostname):$(site.port)"
    else
        hs = collect(settings.ALLOWED_HOSTS)
        h = isempty(hs) ? "localhost" : string(hs[1])
        h == "*" ? "example.com" : h
    end
    Request("GET", string(path); headers = Dict("host" => host))
end

# --- locales (Wagtail's Locale) -------------------------------------------------------------------------------------

@model struct Locale
    language_code = CharField(max_length = 100, unique = true, verbose_name = "language code")
    Meta(table = "cms_locale", app_label = "cms", ordering = ["language_code"], verbose_name = "locale")
end
Base.show(io::IO, l::Locale) = print(io, locale_display_name(l))

"Sent before a locale is deleted, before its protected references are checked (Wagtail's `pre_validate_delete`): `instance`."
const pre_validate_delete = Signal("pre_validate_delete")

# (Wagtail's Locale.delete: pre_validate_delete first, so the root page can move to another locale)
function Base.delete!(l::Locale; db = nothing)
    atomic() do
        send(pre_validate_delete, Locale; instance = l)
        invoke(Base.delete!, Tuple{Model}, l; db = db)
    end
end

"`get_locale_for_language(code)`: the locale of a language code's content language (Wagtail's `Locale.objects.get_for_language`)."
get_locale_for_language(code) = get(objects(Locale); language_code = get_supported_content_language_variant(code))

"`default_locale()`: the locale of `LANGUAGE_CODE` (Wagtail's `Locale.get_default`); `DoesNotExist` or `KeyError` if there's none."
default_locale() = get_locale_for_language(settings.LANGUAGE_CODE)

"`active_locale()`: the locale of the active language, else the default one (Wagtail's `Locale.get_active`)."
function active_locale()
    try
        get_locale_for_language(Juango.get_language())
    catch e
        e isa Union{DoesNotExist,KeyError} || rethrow()
        default_locale()
    end
end

"`locale_display_name(locale)`: its content language's name, else its language's name, else its code (Wagtail's `get_display_name`)."
function locale_display_name(l::Locale)
    code = string(something(l.language_code, ""))
    cl = try get_content_languages() catch e; e isa ImproperlyConfigured || rethrow(); Dict{String,String}() end
    haskey(cl, code) && return cl[code]
    try
        return Juango.get_language_info(code).name
    catch e
        e isa KeyError || rethrow()
    end
    code
end
"`language_code_is_valid(locale)`: its code is a content language."
language_code_is_valid(l::Locale) = haskey(get_content_languages(), string(l.language_code))

"Whether the locale's language reads right to left (in `LANGUAGES_BIDI`)."
locale_is_bidi(l::Locale) = string(l.language_code) in get(settings, :LANGUAGES_BIDI, ["he", "ar", "ar-dz", "ckb", "fa", "ug", "ur"])
"Whether the locale is the default one (`LANGUAGE_CODE`'s content language)."
locale_is_default(l::Locale) = (v = content_variant_or_nothing(settings.LANGUAGE_CODE); v !== nothing && l.language_code == v)
"Whether the locale is the active language's (or, if that isn't a content language, the default)."
function locale_is_active(l::Locale)
    v = content_variant_or_nothing(Juango.get_language())
    v === nothing ? locale_is_default(l) : l.language_code == v
end

Juango.tattr(l::Locale, ::Val{:language_info}) = Juango.get_language_info(string(l.language_code))
Juango.tattr(l::Locale, ::Val{:language_name}) = Juango.get_language_info(string(l.language_code)).name
Juango.tattr(l::Locale, ::Val{:language_name_local}) = Juango.get_language_info(string(l.language_code)).name_local
Juango.tattr(l::Locale, ::Val{:language_name_localized}) = gettext(Juango.get_language_info(string(l.language_code)).name)
Juango.tattr(l::Locale, ::Val{:is_bidi}) = locale_is_bidi(l)
Juango.tattr(l::Locale, ::Val{:is_default}) = locale_is_default(l)
Juango.tattr(l::Locale, ::Val{:is_active}) = locale_is_active(l)
Juango.tattr(l::Locale, ::Val{:display_name}) = locale_display_name(l)

# --- translatable models (Wagtail's TranslatableMixin) --------------------------------------------------------------

"""
A model with translations (Wagtail's TranslatableMixin): `translation_key`, shared by an object and its translations,
and `locale`. A model that has another supertype declares the two fields (and the unique_together) itself.
"""
@abstract_model struct TranslatableMixin
    translation_key = Juango.UUIDField(default = uuid4, editable = false)
    locale = ForeignKey(Locale; on_delete = :PROTECT, related_name = Symbol("+"), editable = false, verbose_name = "locale")
    Meta(unique_together = [(:translation_key, :locale)])
end
"""
TranslatableMixin without the unique_together, its fields nullable (Wagtail's BootstrapTranslatableMixin): for a
model with rows already, until `bootstrap_translatable_model` has given them keys and a locale.
"""
@abstract_model struct BootstrapTranslatableMixin
    translation_key = Juango.UUIDField(null = true, editable = false)
    locale = ForeignKey(Locale; on_delete = :PROTECT, null = true, related_name = Symbol("+"), editable = false, verbose_name = "locale")
end

"`is_translatable_model(T)`: a model with translations: it (or a multi-table parent) has `translation_key` and a `locale` key to `Locale`."
function is_translatable_model(@nospecialize(T))
    T isa Type && T <: Model || return false
    any(f -> f.name === :locale && f.kind === :fk && Juango.related_model(f) === Locale, all_fields(T)) && any(f -> f.name === :translation_key, all_fields(T))
end
"`is_translatable(obj)`: an object of a translatable model."
is_translatable(@nospecialize(obj)) = obj isa Model && is_translatable_model(typeof(obj))

"""
`get_translation_model(T)`: the model whose table has the `locale` and `translation_key` (Wagtail's
`get_translation_model`): `T`, or the multi-table parent that has them (`Page` for page types).
"""
function get_translation_model(@nospecialize(T))
    for L in Juango.lineage(T)
        any(f -> f.name === :locale && f.model === L, modelmeta(L).fields) && return L
    end
    T
end

"""
    get_translatable_models(; include_subclasses = false) -> Vector

The translatable models (Wagtail's): those whose own table has the fields, or with `include_subclasses` their
multi-table children too.
"""
function get_translatable_models(; include_subclasses::Bool = false)
    ms = Any[T for T in all_models() if !modelmeta(T).proxy && is_translatable_model(T)]
    include_subclasses ? ms : Any[T for T in ms if get_translation_model(T) === T]
end

locale_id_of(x) = x isa Model ? x.pk : x

"""
    get_translations(obj; inclusive = false) -> QuerySet

The object's translations, of its own type (Wagtail's): the objects with its `translation_key`, itself too with
`inclusive`.
"""
function get_translations(@nospecialize(obj::Model); inclusive::Bool = false)
    qs = filter(objects(typeof(obj)); translation_key = obj.translation_key)
    inclusive ? qs : exclude(qs; id = obj.id)
end
"`get_translation(obj, locale)`: its translation in a locale (or a locale's id); `DoesNotExist` if there's none."
get_translation(@nospecialize(obj::Model), locale) = get(get_translations(obj; inclusive = true); locale_id = locale_id_of(locale))
"`get_translation_or_none(obj, locale)`: its translation in the locale, or nothing."
get_translation_or_none(@nospecialize(obj::Model), locale) = first(filter(get_translations(obj; inclusive = true); locale_id = locale_id_of(locale)))
"`has_translation(obj, locale)`: it has a translation in the locale (itself included)."
has_translation(@nospecialize(obj::Model), locale) = exists(filter(get_translations(obj; inclusive = true); locale_id = locale_id_of(locale)))

"""
    localized_draft(obj)

Its translation in the active language, drafts included, else itself (Wagtail's `localized_draft`): itself unless
`WAGTAIL_I18N_ENABLED`.
"""
function localized_draft(@nospecialize(obj::Model))
    i18n_enabled() || return obj
    loc = try
        active_locale()
    catch e
        e isa Union{DoesNotExist,KeyError} || rethrow()
        return obj
    end
    loc.id == obj.locale_id && return obj
    something(get_translation_or_none(obj, loc), obj)
end
"""
    localized(obj)

Its translation in the active language, else itself (Wagtail's `localized`): a translation that isn't live (a page or
a draft-state object) doesn't count.
"""
function localized(@nospecialize(obj::Model))
    l = localized_draft(obj)
    (is_page(obj) || is_draftstate_model(typeof(obj))) && l.live !== true && return obj
    l
end
Juango.tattr(::Type{T}, obj, ::Val{:localized}) where {T<:TranslatableMixin} = localized(obj)
Juango.tattr(::Type{T}, obj, ::Val{:localized_draft}) where {T<:TranslatableMixin} = localized_draft(obj)
Juango.tattr(::Type{Page}, page, ::Val{:localized}) = localized(page)
Juango.tattr(::Type{Page}, page, ::Val{:localized_draft}) = localized_draft(page)

"""
    get_default_locale(obj) -> Locale

The locale a new object takes when it has none (Wagtail's `get_default_locale`, called before its first save): a page
its parent's; an object with a ParentalKey to a translatable model its parent's; else the default locale. Give your
model a method to change it.
"""
function get_default_locale(@nospecialize(obj::Model))
    if is_page(obj)
        parent = page_parent(obj)
        parent === nothing || return get(objects(Locale); id = parent.locale_id)
        return default_locale()
    end
    for f in modelmeta(typeof(obj)).fields
        if is_parental_key(f) && is_translatable_model(Juango.related_model(f))
            pid = getproperty(obj, attname(f))
            pid === nothing && continue
            lid = first(values_list(filter(base_objects(Juango.related_model(f)); id = pid), :locale_id; flat = true))
            lid === nothing || return get(objects(Locale); id = lid)
        end
    end
    default_locale()
end

"Give a new translatable object its default locale (Wagtail's `set_locale_on_new_instance` and Page's `_set_core_field_defaults`)."
function set_default_locale!(@nospecialize(obj::Model))
    obj.locale_id === nothing && (obj.locale = get_default_locale(obj))
    obj
end

# (Wagtail's pre_save receiver; pages get theirs in set_core_field_defaults!, before they're validated)
function set_locale_on_new_instance(sender; instance, raw = false, kw...)
    raw === true && return
    is_translatable_model(sender) || return
    is_page_model(sender) && return
    set_default_locale!(instance)
    nothing
end

# (Wagtail's reassign_root_page_locale_on_delete: the root page's locale moves to the default, or any other, first)
function reassign_root_page_locale_on_delete(sender; instance, kw...)
    roots = filter(objects(Page); depth = 1, locale_id = instance.id)
    exists(roots) || return
    new = try
        d = default_locale()
        d.id == instance.id ? nothing : d
    catch e
        e isa Union{DoesNotExist,KeyError} || rethrow()
        nothing
    end
    new === nothing && (new = first(exclude(objects(Locale); id = instance.id)))
    update!(roots; locale_id = new === nothing ? nothing : new.id)
    nothing
end

"""
    bootstrap_translatable_model(T, locale)

Give the rows of a model that has just become translatable (a `BootstrapTranslatableMixin`) keys and the locale
(Wagtail's, for a data migration): every row without a `translation_key`.
"""
function bootstrap_translatable_model(@nospecialize(T), locale)
    for obj in collect(filter(objects(T); translation_key__isnull = true))
        obj.translation_key = uuid4()
        obj.locale = locale
        save!(obj; update_fields = [:translation_key, :locale])
    end
    nothing
end

"""
`translatable_check_errors(T)`: Wagtail's check of a translatable model (wagtailcore.E003): its table must make
`(translation_key, locale)` unique, with a unique_together or a UniqueConstraint, not both.
"""
function translatable_check_errors(@nospecialize(T))
    out = Juango.CheckMessage[]
    is_translatable_model(T) && get_translation_model(T) === T || return out
    m = modelmeta(T)
    any(L -> L <: BootstrapTranslatableMixin, Juango.lineage(T)) && return out
    fs = Set([:translation_key, :locale])
    has_constraint = any(c -> c isa Juango.UniqueConstraint && Set(c.fields) == fs, get(m.extra, :constraints, Any[]))
    has_ut = any(u -> Set(u) == fs, m.unique_together)
    label = "$(m.app).$(nameof(T))"
    if !(has_constraint || has_ut)
        push!(out, Juango.CheckMessage(:error, "$label is missing a UniqueConstraint for the fields: ('translation_key', 'locale').";
                                       id = "wagtailcore.E003",
                                       hint = "Add models.UniqueConstraint(fields=('translation_key', 'locale'), " *
                                              "name='unique_translation_key_locale_$(m.app)_$(lowercase(string(nameof(T))))') to $(nameof(T)).Meta.constraints."))
    end
    if has_constraint && has_ut
        push!(out, Juango.CheckMessage(:error, "$label should not have both UniqueConstraint and unique_together for: ('translation_key', 'locale').";
                                       id = "wagtailcore.E003", hint = "Remove unique_together in favor of UniqueConstraint."))
    end
    out
end
register_translatable_checks!() = Juango.register_check!(() -> reduce(vcat, (translatable_check_errors(T) for T in all_models() if Juango.in_checked_apps(T)); init = Juango.CheckMessage[]);
                                                         tags = [:models])

# --- copying for translation (Wagtail's CopyForTranslationAction and CopyPageForTranslationAction) ------------------

"Sent when an object or page has been copied for translation (Wagtail's `copy_for_translation_done`): `source_obj`, `target_obj`."
const copy_for_translation_done = Signal("copy_for_translation_done")

"Raised by `copy_for_translation` of a page whose parent isn't translated, without `copy_parents` (Wagtail's)."
struct ParentNotTranslatedError <: Exception
    msg::String
end
Base.showerror(io::IO, e::ParentNotTranslatedError) = print(io, "ParentNotTranslatedError: ", e.msg)

"""
    copy_for_translation(obj, locale; exclude_fields = nothing, user = nothing, skip_permission_checks = false)
    copy_for_translation(page, locale; copy_parents = false, alias = false, exclude_fields = nothing, user = nothing,
                         include_subtree = false, skip_permission_checks = false)

A copy of the object in another locale, with its `translation_key` (Wagtail's `copy_for_translation`).

An object's copy isn't saved: its fields but `Meta(exclude_fields_in_copy)` and `exclude_fields`, its child objects
(translatable ones take the locale too), the latest draft of a draft-state object.

A page's copy is a saved draft (its latest draft, if it isn't live), without revisions, under its parent's translation
(beside it, with `-<language code>` added to the slug, when the parent is the root); a parent that isn't translated
raises `ParentNotTranslatedError`, unless `copy_parents`, which makes them, as aliases. `alias` makes the copy an alias
of the page; `include_subtree` copies the pages below it too. With a `user`, they need the `submit_translation`
permission (cmssimpletranslation) and to be allowed to copy the page (and to edit the parents `copy_parents` makes),
else `PermissionDenied`.
"""
function copy_for_translation(@nospecialize(obj::Model), locale; exclude_fields = nothing, user = nothing,
                              skip_permission_checks::Bool = false, copy_parents::Bool = false, alias::Bool = false,
                              include_subtree::Bool = false)
    is_page(obj) && return copy_page_for_translation(obj, locale; copy_parents, alias, exclude_fields, user, include_subtree,
                                                     skip_permission_checks)
    if user !== nothing && !skip_permission_checks
        ok = Juango.has_perm(user, "cmssimpletranslation.submit_translation") &&
             user_has_permission_for_instance(ModelPermissionPolicy(typeof(obj)), user, "change", obj)
        ok || throw(Juango.PermissionDenied("You do not have permission to submit a translation for this object."))
    end
    translated = atomic() do
        src = is_draftstate_model(typeof(obj)) ? latest_revision_as_object(obj) : obj
        ex = Symbol[Symbol(x) for x in vcat(collect(Any, page_option(typeof(src), :exclude_fields_in_copy, Symbol[])), collect(Any, something(exclude_fields, Symbol[])))]
        t, child_map = copy_cluster(src; exclude_fields = ex)
        t.locale = locale isa Model ? locale : get(objects(Locale); id = locale)
        for (_, children) in child_map
            for c in (children isa AbstractVector ? children : Any[children])
                is_translatable(c) && (c.locale = t.locale)
            end
        end
        t
    end
    send(copy_for_translation_done, typeof(obj); source_obj = obj, target_obj = translated)
    translated
end

"""
    find_available_slug(parent, slug; ignore_page_id = nothing) -> String

The slug, or `slug-1`, `slug-2`, ... the first that no child of `parent` has (Wagtail's).
"""
function find_available_slug(@nospecialize(parent), requested::AbstractString; ignore_page_id = nothing)
    qs = filter(child_of(objects(Page), parent); slug__startswith = requested)
    ignore_page_id === nothing || (qs = exclude(qs; id = ignore_page_id))
    existing = Set{String}(values_list(qs, :slug; flat = true))
    slug, n = String(requested), 1
    while slug in existing
        slug = "$requested-$n"
        n += 1
    end
    slug
end

function copy_page_for_translation(@nospecialize(page::Model), locale; copy_parents::Bool = false, alias::Bool = false,
                                   exclude_fields = nothing, user = nothing, include_subtree::Bool = false,
                                   skip_permission_checks::Bool = false)
    page = specific(page)
    locale = locale isa Model ? locale : get(objects(Locale); id = locale)
    if user !== nothing && !skip_permission_checks
        if !(Juango.has_perm(user, "cmssimpletranslation.submit_translation") && can_copy(page_permissions(page, user); recursive = include_subtree))
            throw(Juango.PermissionDenied(include_subtree ? "You do not have permission to submit a translation for this page and its descendants." :
                                                            "You do not have permission to submit a translation for this page."))
        end
        if copy_parents
            for a in order_by(exclude(ancestor_of(objects(Page), page); depth = 1), "-depth")
                has_translation(a, locale) && break
                can_edit(page_permissions(specific(a), user)) ||
                    throw(Juango.PermissionDenied("You do not have permission to copy the parent pages for translation."))
            end
        end
    end
    translated = page_copy_for_translation!(page.live === true ? page : latest_revision_as_object(page), locale, copy_parents, alias, exclude_fields)
    send(copy_for_translation_done, typeof(page); source_obj = page, target_obj = translated)
    if include_subtree
        walk_translation_subtree!(page, locale, copy_parents, alias, exclude_fields)
    end
    translated
end

function walk_translation_subtree!(@nospecialize(current), locale, copy_parents, alias, exclude_fields)
    for child in specific(order_by(get_children(get(objects(Page); id = current.id)), "path"))
        t = page_copy_for_translation!(child.live === true ? child : latest_revision_as_object(child), locale, copy_parents, alias, exclude_fields)
        send(copy_for_translation_done, typeof(child); source_obj = child, target_obj = t)
        walk_translation_subtree!(child, locale, copy_parents, alias, exclude_fields)
    end
end

# (Wagtail's CopyPageForTranslationAction._copy_for_translation)
function page_copy_for_translation!(@nospecialize(page::Model), locale, copy_parents::Bool, alias::Bool, exclude_fields)
    atomic() do
        parent = specific(page_parent(page))
        slug = page.slug
        translated_parent = if parent.depth != 1
            t = get_translation_or_none(parent, locale)
            if t === nothing
                copy_parents || throw(ParentNotTranslatedError("Parent page '$(parent.title)' is not translated."))
                t = copy_page_for_translation(parent, locale; copy_parents = true, alias = true)
            end
            t
        else
            # (the root isn't translated: the new locale's tree starts beside this one)
            slug *= "-" * locale.language_code
            parent
        end
        slug = find_available_slug(translated_parent, slug)
        if alias
            create_alias!(page; parent = translated_parent, update_slug = slug, update_locale = locale, reset_translation_key = false,
                          skip_permission_checks = true)
        else
            set_child_locale = (src, copy_, rel, child) -> (is_translatable(child) && (child.locale = locale); nothing)
            copy_page!(page; to = translated_parent, update_attrs = Dict{Symbol,Any}(:locale => locale, :slug => slug),
                       copy_revisions = false, keep_live = false, reset_translation_key = false,
                       process_child_object = set_child_locale, exclude_fields = something(exclude_fields, Symbol[]),
                       log_action = "wagtail.copy_for_translation")
        end
    end
end

# --- pages and locales ---------------------------------------------------------------------------------------------

"Pages that are translations of `page` (Wagtail's PageQuerySet `translation_of`), itself too with `inclusive`."
translation_of_q(@nospecialize(page); inclusive::Bool = false) =
    (q = Q(translation_key = page.translation_key); inclusive ? q : q & ~Q(id = page.id))
translation_of(qs, @nospecialize(page); inclusive::Bool = false) = filter(pages_of(qs), translation_of_q(page; inclusive))
not_translation_of(qs, @nospecialize(page); inclusive::Bool = false) = exclude(pages_of(qs), translation_of_q(page; inclusive))

"""
    translated_pages_to_cascade(pages, action) -> Dict

The hook `construct_translated_pages_to_cascade_actions` (Wagtail's): for each page, the translations and aliases in
other trees that an action ("unpublish", "move" or "delete") on it takes with it, as each hook gives them.
"""
function translated_pages_to_cascade(pages, action)
    out = Dict{Any,Any}()
    for f in get_hooks("construct_translated_pages_to_cascade_actions")
        r = f(pages, action)
        r isa AbstractDict || continue
        for (k, v) in r
            append!(get!(out, k, Any[]), collect(v))
        end
    end
    out
end
