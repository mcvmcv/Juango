# The editor's tag field (Wagtail's wagtail.admin.widgets.tags AdminTagWidget, wagtail.admin.forms.tags TagField and
# wagtail.admin.views.tags.autocomplete): a text input the editor's tag script (Wagtail's `w-tag` controller, tagit-style)
# turns into tag "pills" with autocompletion from a JSON view of the tags whose names start with what's typed.
#
#     AdminTagField(; tag_model = TaggitTag, free_tagging = nothing)    # a form field: the tags' names, at most 100 characters
#     AdminTagWidget(; tag_model = TaggitTag, free_tagging = nothing)   # its widget
#     GET <admin>/tag-autocomplete/?term=foo                             # ["Food", "Football"] (10 at most)
#     GET <admin>/tag-autocomplete/<app_label>/<model_name>/?term=foo    # a tag model of your own's
#
# Every TaggableManager (and ClusterTaggableManager) in an editor form is an AdminTagField, as Wagtail's form field
# override of TaggableManager: in page and snippet forms, InlinePanel rows, and the image and document forms.
#
# A tag model of your own is taggit's (`@model struct RestaurantTag <: TagBase`, used by a TaggableManager's or
# ClusterTaggableManager's `through` model): its fields' widgets autocomplete it. `JuangoCMS.free_tagging(::Type{RestaurantTag})
# = false` (Wagtail's `free_tagging = False`) lets its fields take only the tags that exist.

"""
    is_tag_model(M) -> Bool

Whether a model is a tag model (taggit's `TagBase`: Juango's `TaggitTag`, or a model `<: TagBase`). The tag autocomplete
view serves only tag models.
"""
is_tag_model(@nospecialize(M)) = M isa Type && M <: Juango.TagBase
"""
    free_tagging(M) -> Bool

Whether tag fields of a tag model may make new tags (Wagtail's `free_tagging` on a tag model, true by default); false: a
field keeps only the tags that exist, and its widget autocompletes only.
"""
free_tagging(@nospecialize(M)) = true

"""
    AdminTagWidget(; tag_model = TaggitTag, free_tagging = nothing, attrs = nothing)

The editor's tag input (Wagtail's `AdminTagWidget`): a text input with Wagtail's `w-tag` controller attributes (the
autocomplete URL of the tag model, and the options `allowSpaces` from `WAGTAIL_TAG_SPACES_ALLOWED`, `tagLimit` from
`WAGTAIL_TAG_LIMIT` and `autocompleteOnly` when the tags aren't free) and a help text under it. `free_tagging = nothing`
defers to the tag model's `free_tagging`.
"""
struct AdminTagWidget <: Juango.AbstractWidget
    base::Juango.TextInput
    tag_model::Any
    free_tagging::Union{Nothing,Bool}
end
function AdminTagWidget(; tag_model = Juango.TaggitTag, free_tagging = nothing, attrs = nothing)
    a = Dict{String,Any}("data-controller" => "w-tag")
    attrs === nothing || merge!(a, Dict{String,Any}(string(k) => v for (k, v) in pairs(attrs)))
    AdminTagWidget(Juango.TextInput(attrs = a), tag_model, free_tagging)
end
Juango.is_hidden(::AdminTagWidget) = false
Juango.format_value(::AdminTagWidget, v) = v === nothing ? nothing : v isa AbstractString ? (isempty(v) ? nothing : v) : Juango.edit_string_for_tags(v)

"The autocomplete URL of a widget's tag model (Wagtail's `wagtailadmin_tag_autocomplete`, or the model's own)."
function tag_autocomplete_url(w::AdminTagWidget)
    M = w.tag_model
    M === Juango.TaggitTag && return admin_url("tag_autocomplete")
    admin_url("tag_model_autocomplete"; app_label = modelmeta(M).app, model_name = lowercase(string(nameof(M))))
end
"Whether a widget's tags are free (its own setting, else its tag model's)."
widget_free_tagging(w::AdminTagWidget) = w.free_tagging === nothing ? free_tagging(w.tag_model) === true : w.free_tagging
"The help text under the input (Wagtail's, after `WAGTAIL_TAG_SPACES_ALLOWED`)."
tag_widget_help_text() = get(settings, :WAGTAIL_TAG_SPACES_ALLOWED, true) === false ?
    gettext("Tags can only consist of a single word, no spaces allowed.") :
    gettext("Multi-word tags with spaces will automatically be enclosed in double quotes (\").")
"""
    tag_widget_options(widget) -> ODict

What the widget gives Wagtail's tag script (its `data-w-tag-options-value`): `allowSpaces`, `tagLimit`, `autocompleteOnly`.
"""
tag_widget_options(w::AdminTagWidget) =
    ODict{String,Any}("allowSpaces" => get(settings, :WAGTAIL_TAG_SPACES_ALLOWED, true) !== false,
                      "tagLimit" => get(settings, :WAGTAIL_TAG_LIMIT, nothing), "autocompleteOnly" => !widget_free_tagging(w))

"The widget's context (Wagtail's `AdminTagWidget.get_context`): the text input's, with its `w-tag` attributes and help text."
function Juango.get_context(w::AdminTagWidget, name, value, attrs = nothing)
    c = Juango.get_context(w.base, name, Juango.format_value(w, value), attrs)
    wd = c["widget"]
    wd["help_text"] = tag_widget_help_text()
    wd["attrs"]["data-w-tag-delay-value"] = 200
    wd["attrs"]["data-w-tag-url-value"] = tag_autocomplete_url(w)
    wd["attrs"]["data-w-tag-options-value"] = Juango.JSON.json(tag_widget_options(w))
    c
end
function Juango.render(w::AdminTagWidget, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    wd = Juango.get_context(w, name, value, attrs)["widget"]
    SafeString(Juango.render_widget_context(wd) * "<p class=\"help\">" * hesc(wd["help_text"]) * "</p>")
end

"""
    AdminTagField(; tag_model = TaggitTag, free_tagging = nothing, kw...)

The editor's tag form field (Wagtail's `wagtail.admin.forms.tags.TagField`): Juango's `TagField` with an `AdminTagWidget`,
refusing names longer than the tag model's `name` allows ("Tag(s) x are over 100 characters."), and keeping only the
tags that exist when the tags aren't free (`free_tagging`, else the tag model's). Other keywords are the field's.
"""
function AdminTagField(; tag_model = nothing, free_tagging = nothing, widget = nothing, kw...)
    M = something(tag_model, Juango.TaggitTag)
    w = widget === nothing ? AdminTagWidget(; tag_model = M, free_tagging = free_tagging) : widget
    admin_tag_field!(Juango.TagField(; widget = w, kw...); tag_model = M, free_tagging = free_tagging)
end
"""
Make a TagField the editor's (`AdminTagField`): its widget an `AdminTagWidget` (unless it has one of its own) and its checks.
The tag model: `tag_model`, else the one a TaggableManager's TagField was made for (its `form[:tag_model]`), else TaggitTag.
"""
function admin_tag_field!(f::Juango.Field; tag_model = nothing, free_tagging = nothing)
    tag_model === nothing && (tag_model = f.form === nothing ? Juango.TaggitTag : get(f.form, :tag_model, Juango.TaggitTag))
    (f.widget === nothing || f.widget isa Juango.TagWidget) && (f.widget = AdminTagWidget(; tag_model = tag_model, free_tagging = free_tagging))
    free = free_tagging === nothing ? JuangoCMS.free_tagging(tag_model) === true : free_tagging
    f.form === nothing && (f.form = Dict{Symbol,Any}())
    f.form[:clean_tags] = AdminTagClean(tag_model, free)
    f
end
struct AdminTagClean
    tag_model::Any
    free::Bool
end
"An AdminTagField's names (Wagtail's `TagField.clean`): `(names, nothing)`, or `(nothing, error)` for names too long."
function (c::AdminTagClean)(names)
    nf = Juango.findfield(modelmeta(c.tag_model), :name)
    max_ = nf === nothing || nf.max_length === nothing ? 100 : nf.max_length
    long = String[n for n in names if length(n) > max_]
    isempty(long) || return nothing, Juango.coded("invalid", gettext("Tag(s) %(value_too_long)s are over %(max_tag_length)d characters."),
                                                  Dict("value_too_long" => join(long, ", "), "max_tag_length" => max_))
    c.free && return names, nothing
    isempty(names) && return names, nothing
    sort!(String[string(n) for n in values_list(filter(objects(c.tag_model); name__in = collect(String, names)), :name; flat = true)]), nothing
end

# --- the autocomplete view ------------------------------------------------------------------------------------------------

const TAGS_AUTOCOMPLETE_LIMIT = 10

"""
The tags whose names start with `?term=` (case-insensitively), by name, 10 at most, as a JSON list (Wagtail's
`wagtailadmin_tag_autocomplete`); `app_label`/`model_name`: a tag model's (a 404 for a model that isn't one).
"""
function tag_autocomplete_view(req; app_label = nothing, model_name = nothing)
    M = Juango.TaggitTag
    if app_label !== nothing && model_name !== nothing
        # (the model by its label, as Wagtail's apps.get_model)
        M = try
            Juango.get_model(string(app_label, ".", model_name))
        catch e
            e isa Juango.ImproperlyConfigured || rethrow()
            throw(Http404("No model $app_label.$model_name"))
        end
        is_tag_model(M) || throw(Http404("$app_label.$model_name is not a tag model"))
    end
    term = get(req.GET, "term", "")
    names = isempty(term) ? String[] :
        String[string(n) for n in values_list(order_by(filter(objects(M); name__istartswith = term), "name")[1:TAGS_AUTOCOMPLETE_LIMIT], :name; flat = true)]
    Juango.JsonResponse(names)
end
cms_tag_admin_urls(v) = Any[
    Juango.path("tag-autocomplete/", v(tag_autocomplete_view); name = "tag_autocomplete"),
    Juango.path("tag-autocomplete/<str:app_label>/<str:model_name>/", v(tag_autocomplete_view); name = "tag_model_autocomplete"),
]
