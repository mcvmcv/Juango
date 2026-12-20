# The editor's chooser widgets for model fields (Wagtail's wagtail.admin.widgets.chooser AdminPageChooser and
# wagtail.images.widgets AdminImageChooser; AdminDocumentChooser is in documents.jl, AdminSnippetChooser in snippets.jl):
# the chosen object's id in a hidden input, its title, and buttons to choose another (in the chooser) and to clear it.
# `chooser_js_options(widget, value)` is what Wagtail's widgets give their JavaScript (`modelNames`, `canChooseRoot`,
# `userPerms`, `modalUrl`, `parentId`); here the editor's script reads it from the chooser's data attributes.

"A page type given as itself or as \"app_label.ModelName\" (Wagtail's `resolve_model_string`)."
function resolve_page_model(m)
    m isa Type && return m
    s = string(m)
    a = split(s, '.')
    length(a) == 2 || throw(ImproperlyConfigured("Could not resolve $(repr(s)) into a model. Model names should be in the form app_label.model_name"))
    try
        Juango.get_model(s)
    catch e
        e isa ImproperlyConfigured || rethrow()
        throw(ImproperlyConfigured("Could not resolve $(repr(s)) into a model. Model names should be in the form app_label.model_name"))
    end
end

"""
    AdminPageChooser(; target_models = nothing, can_choose_root = false, user_perms = nothing, show_edit_link = true)

The editor's widget for a ForeignKey to a page (Wagtail's AdminPageChooser): `target_models` (page types, or their
\"app.Model\" names; one, or a list) are the types it offers, `can_choose_root` lets the root be chosen, `user_perms`
(\"copy_to\", \"move_to\", ...) limits the pages offered to those the user may do that to.
"""
struct AdminPageChooser <: Juango.AbstractWidget
    base::Juango.TextInput
    target_models::Vector{Any}
    can_choose_root::Bool
    user_perms::Union{Nothing,String}
    show_edit_link::Bool
end
function AdminPageChooser(; target_models = nothing, can_choose_root::Bool = false, user_perms = nothing, show_edit_link::Bool = true)
    ts = target_models === nothing ? Any[] : target_models isa Union{AbstractVector,Tuple,AbstractSet} ? collect(Any, target_models) : Any[target_models]
    ts = Any[resolve_page_model(t) for t in ts]
    isempty(ts) && push!(ts, Page)
    AdminPageChooser(Juango.TextInput(), ts, can_choose_root, user_perms === nothing ? nothing : string(user_perms), show_edit_link)
end
Juango.is_hidden(::AdminPageChooser) = false
"The page types' names, as Wagtail's `model_names`: [\"cmstests.simplepage\"]."
chooser_model_names(w::AdminPageChooser) = String[modelmeta(T).app * "." * lowercase(string(nameof(T))) for T in w.target_models]
"The chooser's button label (Wagtail's `choose_one_text`): \"Choose a page\", with the page type for one that isn't Page."
function choose_one_text(w::AdminPageChooser)
    t = gettext("Choose a page")
    length(w.target_models) == 1 && w.target_models[1] !== Page && (t *= " (" * uppercasefirst(string(modelmeta(w.target_models[1]).verbose_name)) * ")")
    t
end
"The page a widget's value is (a page, its id, or nothing), as its own type."
function chooser_page_of(value)
    value isa Model && return specific(value)
    (value === nothing || value == "") && return nothing
    i = tryparse(Int, string(value isa AbstractVector ? first(value) : value))
    p = i === nothing ? nothing : first(filter(objects(Page); id = i))
    p === nothing ? nothing : specific(p)
end
"What Wagtail's AdminPageChooser gives its JavaScript (`PageChooserAdapter.js_args` options), for a value."
function chooser_js_options(w::AdminPageChooser, value = nothing)
    d = Dict{String,Any}("modelNames" => chooser_model_names(w), "canChooseRoot" => w.can_choose_root, "userPerms" => w.user_perms,
                         "modalUrl" => admin_url("choose_page"))
    p = chooser_page_of(value)
    if p !== nothing
        par = get_parent(p)
        par === nothing || (d["parentId"] = par.id)
    end
    d
end
function Juango.render(w::AdminPageChooser, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    p = chooser_page_of(value)
    targets = w.target_models == Any[Page] ? nothing : join(chooser_model_names(w), ",")
    id = attrs === nothing ? nothing : get(attrs, "id", get(attrs, :id, nothing))
    html = chooser_html("page", name, p, p === nothing ? choose_one_text(w) : gettext("Choose another page"); target = targets)
    # (the title is the page's admin display title; the input's id the field's)
    p === nothing || (html = replace(html, "<span class=\"chooser-title\">" * hesc(string(p)) * "</span>" =>
                                     "<span class=\"chooser-title\">" * hesc(admin_display_title(p)) * "</span>"; count = 1))
    id === nothing || (html = replace(html, "id=\"" * hesc(name) * "\"" => "id=\"" * hesc(string(id)) * "\""; count = 1))
    opts = chooser_js_options(w, p)
    extra = " data-chooser-url=\"" * hesc(opts["modalUrl"]) * "\"" * (w.user_perms === nothing ? "" : " data-user-perms=\"" * hesc(w.user_perms) * "\"") *
            (haskey(opts, "parentId") ? " data-parent-id=\"$(opts["parentId"])\"" : "")
    html = replace(html, "<div class=\"chooser" => "<div class=\"page-chooser chooser"; count = 1)
    html = replace(html, "data-chooser=\"page\"" => "data-chooser=\"page\"" * extra; count = 1)
    edit = w.show_edit_link && p !== nothing ? " <a class=\"button button-small button-secondary chooser-edit\" href=\"" *
                                                  hesc(admin_url("edit"; page_id = p.id)) * "\">" * hesc(gettext("Edit this page")) * "</a>" : ""
    # (the label of the button for an empty chooser is there for the script, as Wagtail's chooser's markup)
    SafeString("<div class=\"page-chooser-widget\">" * html * edit * (w.can_choose_root ? "<span data-can-choose-root hidden></span>" : "") *
               "<span class=\"chooser-choose-one-text\" hidden>" * hesc(choose_one_text(w)) * "</span></div>")
end
"""
    chooser_instance(widget, value) -> page or nothing

The page a value names (a page or its id) when it's one of the widget's page types, as its own type (Wagtail's
`AdminPageChooser.get_instance`).
"""
function chooser_instance(w::AdminPageChooser, value)
    p = chooser_page_of(value)
    p === nothing && return nothing
    any(T -> T === Page || p isa T, w.target_models) ? p : nothing
end

"""
    AdminImageChooser()

The editor's widget for a ForeignKey to the image model (Wagtail's AdminImageChooser): the chosen image (its title and
a preview), a button to choose another in the image chooser, and one to clear it.
"""
struct AdminImageChooser <: Juango.AbstractWidget
    base::Juango.TextInput
end
AdminImageChooser() = AdminImageChooser(Juango.TextInput())
Juango.is_hidden(::AdminImageChooser) = false
function chooser_image_of(value)
    value isa Model && return value
    (value === nothing || value == "") && return nothing
    i = tryparse(Int, string(value isa AbstractVector ? first(value) : value))
    i === nothing ? nothing : first(filter(objects(get_image_model()); id = i))
end
"What Wagtail's AdminImageChooser gives its JavaScript (the image chooser's URL)."
chooser_js_options(w::AdminImageChooser, value = nothing) = Dict{String,Any}("modalUrl" => admin_url("image_chooser"))
function Juango.render(w::AdminImageChooser, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    img = chooser_image_of(value)
    html = chooser_html("image", name, img, img === nothing ? gettext("Choose an image") : gettext("Change image"))
    id = attrs === nothing ? nothing : get(attrs, "id", get(attrs, :id, nothing))
    id === nothing || (html = replace(html, "id=\"" * hesc(name) * "\"" => "id=\"" * hesc(string(id)) * "\""; count = 1))
    html = replace(html, "<div class=\"chooser" => "<div class=\"image-chooser chooser"; count = 1)
    html = replace(html, "data-chooser=\"image\"" => "data-chooser=\"image\" data-chooser-url=\"" * hesc(admin_url("image_chooser")) * "\""; count = 1)
    if img !== nothing
        p = preview_rendition(img, "max-165x165")
        html = replace(html, "<span class=\"chooser-title\">" => "<img class=\"chooser-preview\" src=\"" * hesc(p["url"]) * "\" width=\"" *
                       string(p["width"]) * "\" height=\"" * string(p["height"]) * "\" alt=\"\"><span class=\"chooser-title\">"; count = 1)
    end
    SafeString(html)
end

widget_icon(::AdminImageChooser) = "image"
widget_icon(::AdminPageChooser) = "doc-empty-inverse"

"""
    PageChooserPanel(field_name, page_type = nothing; can_choose_root = false, kw...) -> FieldPanel

A ForeignKey to a page in the page chooser (Wagtail's PageChooserPanel): `page_type` (a page type or its "app.Model"
name, or a list) limits the pages offered, else the ForeignKey's own page type does; `can_choose_root` lets the root be
chosen. The other keywords are FieldPanel's.
"""
function PageChooserPanel(field_name, page_type = nothing; can_choose_root::Bool = false, kw...)
    page_type === nothing && !can_choose_root && return FieldPanel(field_name; kw...)    # (the form builder's AdminPageChooser)
    FieldPanel(field_name; widget = AdminPageChooser(; target_models = page_type, can_choose_root = can_choose_root), kw...)
end

"""
    SlugInput(attrs = nothing; formatters = nothing, locale = nothing)

The editor's slug input (Wagtail's `wagtail.admin.widgets.SlugInput`): a `TextInput` with the w-slug controller, which
urlifies the value when it loses focus and takes the value a TitleFieldPanel syncs to it (`w-sync:apply`) urlified,
until it's been changed by hand (`w-sync:check` compares it with the title's). Unicode is kept unless
`WAGTAIL_ALLOW_UNICODE_SLUGS = false`. `formatters` are `(regex, replacement)` pairs applied first (a regex as a
JavaScript pattern string); `locale` (a language code, or a Locale) picks the transliteration.
"""
function SlugInput(attrs = nothing; formatters = nothing, locale = nothing)
    a = Dict{String,Any}("data-controller" => "w-slug",
                         "data-action" => "blur->w-slug#slugify w-sync:check->w-slug#compare w-sync:apply->w-slug#urlify:prevent",
                         "data-w-slug-allow-unicode-value" => get(settings, :WAGTAIL_ALLOW_UNICODE_SLUGS, true) !== false ? "true" : "false",
                         "data-w-slug-compare-as-param" => "urlify", "data-w-slug-trim-value" => "true")
    if formatters !== nothing && !isempty(formatters)
        fs = Any[]
        for item in formatters
            if item isa Union{Tuple,AbstractVector}
                re = item[1] isa Regex ? item[1].pattern : string(item[1])
                push!(fs, length(item) == 3 ? Any[Any[re, string(item[3])], something(item[2], "")] :
                          Any[re, length(item) > 1 ? something(item[2], "") : ""])
            else
                push!(fs, Any[item isa Regex ? item.pattern : string(item), ""])
            end
        end
        a["data-w-slug-formatters-value"] = Juango.JSON.json(fs)
    end
    if locale !== nothing
        code = hasproperty(locale, :language_code) ? string(locale.language_code) : string(locale)
        a["data-w-slug-locale-value"] = isempty(code) ? "und" : code
    end
    attrs === nothing || for (k, v) in pairs(attrs)
        a[string(k)] = v
    end
    Juango.TextInput(a)
end

# --- the date and time inputs and WAGTAIL_DATE_FORMAT / WAGTAIL_DATETIME_FORMAT / WAGTAIL_TIME_FORMAT --------------

const ADMIN_DATE_SETTINGS = Dict(:date => (:WAGTAIL_DATE_FORMAT, "%Y-%m-%d"), :datetime => (:WAGTAIL_DATETIME_FORMAT, "%Y-%m-%d %H:%M"),
                                 :time => (:WAGTAIL_TIME_FORMAT, "%H:%M"))
"The admin's format for a date, date/time or time: its `WAGTAIL_*_FORMAT` setting, else Wagtail's default."
admin_date_format(kind::Symbol) = (s = ADMIN_DATE_SETTINGS[kind]; string(something(get(settings, s[1], nothing), s[2])))
function admin_date_attrs(attrs)
    a = Dict{String,Any}("autocomplete" => "off")
    attrs === nothing || for (k, v) in attrs
        a[string(k)] = v
    end
    a
end
"""
    AdminDateInput(attrs = nothing; format = nothing)
    AdminDateTimeInput(attrs = nothing; format = nothing)
    AdminTimeInput(attrs = nothing; format = nothing)

Wagtail's admin date, date/time and time inputs: text inputs (`autocomplete="off"`) showing the value in `format`, by
default the `WAGTAIL_DATE_FORMAT`, `WAGTAIL_DATETIME_FORMAT` or `WAGTAIL_TIME_FORMAT` setting (`"%Y-%m-%d"`,
`"%Y-%m-%d %H:%M"`, `"%H:%M"`). Editor forms use them for date and time fields when that setting is given (and read
the format back as well as the language's input formats); without it, the browser's own date inputs.
"""
AdminDateInput(attrs = nothing; format = nothing) = Juango.DateInput(admin_date_attrs(attrs); format = something(format, admin_date_format(:date)))
"`AdminDateTimeInput(attrs = nothing; format = nothing)`: see `AdminDateInput`."
AdminDateTimeInput(attrs = nothing; format = nothing) =
    Juango.DateTimeInput(admin_date_attrs(attrs); format = something(format, admin_date_format(:datetime)))
"`AdminTimeInput(attrs = nothing; format = nothing)`: see `AdminDateInput`."
AdminTimeInput(attrs = nothing; format = nothing) =
    Juango.TimeInput(admin_date_attrs(attrs); format = something(format, admin_date_format(:time)))

"An editor form's date or time field: the admin's input in `WAGTAIL_*_FORMAT`, when that setting is given."
function admin_date_widget!(f)
    get(settings, ADMIN_DATE_SETTINGS[f.kind][1], nothing) === nothing && return f
    fmt = admin_date_format(f.kind)
    f.widget = f.kind === :date ? AdminDateInput() : f.kind === :datetime ? AdminDateTimeInput() : AdminTimeInput()
    if f.related === nothing || (f.related isa NamedTuple && haskey(f.related, :input_formats) && f.related.input_formats === nothing)
        loc = f.related isa NamedTuple ? get(f.related, :localize, false) : false
        f.related = (input_formats = unique!(vcat(Any[fmt], Any[x for x in Juango.input_formats(f.kind)])), localize = loc)
    end
    f
end
