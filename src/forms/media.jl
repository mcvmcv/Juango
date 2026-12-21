# Form media, multi-value fields and template renderers ---------------------------------------------------
#
#     form = ContactForm(; media = Media(css = Dict("all" => ["css/forms.css"]), js = ["js/forms.js"]))
#     {{ form.media }}                     <link ...> and <script ...> tags (widget media included)
#
#     when = SplitDateTimeField()          two inputs (date, time), one DateTime
#     MultiValueField([CharField(), CharField()]; compress = vs -> join(vs, " "), decompress = s -> split(s))
#
#     configure!(FORM_RENDERER = TemplateFormRenderer())     # {{ form }} through juango/forms/div.html

"""
    Script(src; attrs...)    Script(src, Dict("data-x" => "1"))
    MediaStylesheet(href; media = "all", attrs...)

A Media entry with attributes of its own (Django's `django.forms.Script` and `Stylesheet`; `Stylesheet` here is the feeds' one):
`Media(js = [Script("app.js"; type = "module"), "other.js"])` renders `<script src="/static/app.js" type="module">`.
An attribute set to `true` renders bare (`async = true`), one set to `false` or `nothing` not at all. Attributes
given when rendering (`render_media(m; attrs = Dict("nonce" => n))`, `{% csp_nonce_attr form.media %}`) are added to
each entry's; one the entry has already is an error, as Django's (`Script has conflicting attributes: nonce`).
"""
abstract type MediaAsset end
struct Script <: MediaAsset
    path::String
    attributes::Vector{Pair{String,Any}}
end
struct MediaStylesheet <: MediaAsset
    path::String
    attributes::Vector{Pair{String,Any}}
end
asset_attr_pairs(attrs) = Pair{String,Any}[string(k) => v for (k, v) in (attrs isa AbstractDict ? sort!(collect(pairs(attrs)); by = p -> string(first(p))) : pairs(attrs))]
Script(src::AbstractString, attrs::AbstractDict) = Script(String(src), asset_attr_pairs(attrs))
Script(src::AbstractString; kw...) = Script(String(src), asset_attr_pairs(kw))
Script(; src, kw...) = Script(src; kw...)
# (rel="stylesheet" first, as Django's)
stylesheet_attrs(attrs) = vcat(Pair{String,Any}["rel" => "stylesheet"], filter(p -> p.first != "rel", asset_attr_pairs(attrs)))
MediaStylesheet(href::AbstractString, attrs::AbstractDict) = MediaStylesheet(String(href), stylesheet_attrs(attrs))
MediaStylesheet(href::AbstractString; kw...) = MediaStylesheet(String(href), stylesheet_attrs(kw))
MediaStylesheet(; href, kw...) = MediaStylesheet(href; kw...)
asset_tag_name(::Script) = "Script"
asset_tag_name(::MediaStylesheet) = "Stylesheet"      # (Django's name, in its error messages)
asset_attr_dict(a::MediaAsset) = Dict{String,Any}(a.attributes)
Base.:(==)(a::MediaAsset, b::MediaAsset) = typeof(a) === typeof(b) && a.path == b.path && asset_attr_dict(a) == asset_attr_dict(b)
Base.isequal(a::MediaAsset, b::MediaAsset) = a == b
Base.hash(a::MediaAsset, h::UInt) = hash(asset_attr_dict(a), hash(a.path, hash(typeof(a), h)))
Base.show(io::IO, a::MediaAsset) = print(io, asset_tag_name(a), "(", repr(a.path), ")")
Base.print(io::IO, a::MediaAsset) = print(io, render_asset(a))
display_string(a::MediaAsset) = render_asset(a)
__html__(a::MediaAsset) = render_asset(a)
"Render a Media entry, with `attrs` (a Dict, or `nothing`) added to its own attributes."
function render_asset(a::MediaAsset, attrs = nothing)
    own = asset_attr_dict(a)
    if attrs !== nothing && !isempty(attrs)
        clash = sort!([string(k) for k in keys(attrs) if haskey(own, string(k))])
        isempty(clash) || throw(ArgumentError(asset_tag_name(a) * " has conflicting attributes: " * join(clash, ", ")))
    end
    all = Dict{String,Any}(string(k) => (v isa Bool || v === nothing ? v : string(v)) for (k, v) in vcat(collect(something(attrs, Dict{String,Any}())), collect(own)))
    a isa Script ? "<script src=\"" * escape_html(media_url(a.path)) * "\"" * flatatt(all) * "></script>" :
                   "<link href=\"" * escape_html(media_url(a.path)) * "\"" * flatatt(all) * ">"
end

"""
    Media(; css = Dict("all" => [...]), js = [...])

CSS and JavaScript a form or widget needs. `+` combines them, and the tags are rendered in an order that keeps each
media's own (Django's `Media.merge`, a topological sort: `Media(js = ["a", "c"]) + Media(js = ["a", "b", "c"])` is
a, b, c), without duplicates, the CSS by medium in alphabetical order; two media that list the same files in opposite
orders get a warning ("Detected duplicate Media files in an opposite order", Django's MediaOrderConflictWarning) and
their files in the order first seen. `{{ form.media }}` renders the tags. Relative paths go through `{% static %}`.
An entry is a path, a [`Script`](@ref) or [`MediaStylesheet`](@ref) with attributes of its own, or a ready tag
(`mark_safe("<script defer src=...></script>")`, rendered as it is). `render_media(m; attrs)` adds attributes to
every tag but the ready ones (a CSP nonce: `{% csp_nonce_attr form.media %}`). `Juango.media_js(m)` and
`Juango.media_css(m)` are the merged entries (Django's `_js` and `_css`; `m.js` and `m.css` too, as media type =>
entry pairs, without the warning); `m.js_lists` and `m.css_lists` the lists that were added up.
"""
struct Media
    css::Vector{Pair{String,Any}}     # (merged: media type => a path, a MediaStylesheet or a SafeString, by medium)
    js::Vector{Any}                   # (merged: a path, a Script or a SafeString)
    css_lists::Vector{Vector{Pair{String,Any}}}     # (each media's, as Django's _css_lists)
    js_lists::Vector{Vector{Any}}                   # (each media's, as Django's _js_lists)
    # (a Script without attributes is its path, a MediaStylesheet with only its medium's attributes too: they're the same entry;
    # the CSS by medium, so the same Dict's media are the same list whatever their order)
    function Media(::Val{:lists}, css_lists::Vector{Vector{Pair{String,Any}}}, js_lists::Vector{Vector{Any}})
        # (merged here without the warning: it's given when the media are rendered, as Django's when _js is read)
        new(Pair{String,Any}[k => p for (k, ps) in merged_css(css_lists, false) for p in ps],
            media_merge(js_lists...; warn = false), css_lists, js_lists)
    end
end
Media(css::AbstractVector, js::AbstractVector) =
    Media(Val(:lists), [sort!(Pair{String,Any}[string(m) => media_css_entry(string(m), p) for (m, p) in css]; by = first, alg = Base.Sort.DEFAULT_STABLE)],
          [Any[media_js_entry(p) for p in js]])
media_js_entry(p::Script) = isempty(p.attributes) ? p.path : p
media_js_entry(p::Union{MediaStylesheet,SafeString}) = p
media_js_entry(p) = string(p)
media_css_entry(m, p::MediaStylesheet) = asset_attr_dict(p) == Dict{String,Any}("rel" => "stylesheet", "media" => m) ? p.path : p
media_css_entry(m, p::Union{Script,SafeString}) = p
media_css_entry(m, p) = string(p)
Media(; css = Dict{String,Vector{String}}(), js = String[]) =
    Media(Pair{String,Any}[string(m) => p for (m, ps) in pairs(css) for p in (ps isa Union{AbstractString,MediaAsset} ? [ps] : ps)],
          Any[p for p in (js isa Union{AbstractString,MediaAsset} ? [js] : js)])
# (as Django's: the lists of both, without the other's empty ones or the lists this one has already)
function Base.:+(a::Media, b::Media)
    css, js = copy(a.css_lists), copy(a.js_lists)
    for l in b.css_lists
        isempty(l) || l in a.css_lists || push!(css, l)
    end
    for l in b.js_lists
        isempty(l) || l in a.js_lists || push!(js, l)
    end
    Media(Val(:lists), css, js)
end
Base.isempty(m::Media) = all(isempty, m.css_lists) && all(isempty, m.js_lists)

"""
    Juango.media_merge(lists...) -> Vector

Lists merged keeping each one's order where they agree (Django's `Media.merge`: a topological sort, as Python's
graphlib orders it): `media_merge([1, 2], [3, 4]) == [1, 3, 2, 4]`. Lists with items in opposite orders give a
warning (Django's MediaOrderConflictWarning) and their items in the order first seen.
"""
function media_merge(lists...; label = repr, warn::Bool = true)
    nodes = Any[]
    index = Dict{Any,Int}()
    npred = Int[]
    succ = Vector{Int}[]
    node!(x) = get!(index, x) do
        push!(nodes, x); push!(npred, 0); push!(succ, Int[])
        length(nodes)
    end
    given = [l for l in lists if l !== nothing && !isempty(l)]
    for l in given
        head = first(l)
        node!(head)                                    # (the first items are included)
        for item in Iterators.drop(l, 1)
            if !isequal(head, item)                    # (no edge to itself)
                i = node!(item)
                h = node!(head)
                push!(succ[h], i)
                npred[i] += 1
            end
            head = item
        end
    end
    # (graphlib's static_order: the ready nodes a group at a time, each group's successors in the order they're freed)
    ready = [i for i in eachindex(nodes) if npred[i] == 0]
    out = Int[]
    while !isempty(ready)
        group = copy(ready)
        empty!(ready)
        append!(out, group)
        for n in group, s in succ[n]
            npred[s] -= 1
            npred[s] == 0 && push!(ready, s)
        end
    end
    length(out) == length(nodes) && return Any[nodes[i] for i in out]
    warn && @warn "Detected duplicate Media files in an opposite order: " *
          join(("[" * join((label(x) for x in l), ", ") * "]" for l in given), ", ") category = :MediaOrderConflictWarning
    unique(Any[x for l in given for x in l])
end
media_entry_label(kind) = x -> x isa MediaAsset ? sprint(show, x) : x isa SafeString ? repr(x.s) : string(kind, "(", repr(string(x)), ")")
"The media's JavaScript, merged (Django's `Media._js`)."
media_js(m::Media) = media_merge(m.js_lists...; label = media_entry_label("Script"))
"The media's CSS, merged for each medium, the media in alphabetical order (Django's `Media._css`, as it renders them)."
media_css(m::Media) = merged_css(m.css_lists, true)
function merged_css(css_lists, warn::Bool)
    kinds = sort!(unique([first(p) for l in css_lists for p in l]))
    Pair{String,Vector{Any}}[k => media_merge((Any[last(p) for p in l if first(p) == k] for l in css_lists)...;
                                              label = media_entry_label("Stylesheet"), warn) for k in kinds]
end
media_url(p) = occursin(r"^(/|https?://)", p) ? p : static_url(p)
"""
    render_media(m::Media; attrs = nothing)

The `<link>` and `<script>` tags of `m` (`{{ form.media }}`), each with `attrs` (a Dict) added: a CSP nonce, as
Django's `Media.render(attrs=...)`. A ready tag (a SafeString entry) is written as it is.
"""
function render_media(m::Media; attrs = nothing)
    tags = String[]
    for (kind, ps) in media_css(m), p in ps
        push!(tags, p isa SafeString ? p.s : p isa MediaAsset ? render_asset(p, attrs) :
                    render_asset(MediaStylesheet(p; media = kind), attrs))
    end
    for p in media_js(m)
        push!(tags, p isa SafeString ? p.s : p isa MediaAsset ? render_asset(p, attrs) : render_asset(Script(p, Pair{String,Any}[]), attrs))
    end
    SafeString(join(tags, "\n"))
end
display_string(m::Media) = render_media(m).s
Base.print(io::IO, m::Media) = print(io, render_media(m).s)      # (str(media), as Django's)
__html__(m::Media) = render_media(m).s
tattr(m::Media, ::Val{:css}) = render_media(Media(Pair{String,Any}[k => p for (k, ps) in media_css(m) for p in ps], Any[]))
tattr(m::Media, ::Val{:js}) = render_media(Media(Pair{String,Any}[], media_js(m)))

"The media of a widget value (define `widget_media` for widget types that need CSS or JavaScript)."
widget_media(::Any) = Media()

"""
A widget that renders itself (Django's `Widget`): `render(w, name, value; attrs)` gives its HTML.
The built-in ones are `TextInput`, `Select` and the others Django has; a custom widget subtypes this and
holds a built-in widget in its field `base`.
"""
abstract type AbstractWidget end
"`<input>` widgets (Django's `Input` and its subclasses)."
abstract type InputWidget <: AbstractWidget end
"Widgets with choices (Django's `ChoiceWidget`): `Select`, `SelectMultiple`, `RadioSelect`, `CheckboxSelectMultiple`, `NullBooleanSelect`."
abstract type ChoiceWidget <: AbstractWidget end

"""
    Widget(kind; attrs = Dict(), media = Media(), template_name = nothing, context = nothing, option_attrs = nothing)

A widget value for a field's `widget`: a kind (`:textarea`, `:password`, `:radio`, `:checkboxes` ...)
with extra HTML attributes and media.

- `option_attrs = (value, label) -> Dict(...)`: attributes for each option of a select, radio or
  checkbox list (`data-marker="12"`, so a script can show only some of them).
- `template_name = "widgets/tick_table.html"`: render the widget with a template of your own,
  wherever the field is rendered (`{{ field }}`, `as_field_group`, `as_p` ...). Its context has
  `widget` (`name`, `id`, `value`, `required`, `attrs`, and for choice fields `options`, each with
  `value`, `label`, `selected`, `id`, `index` and `attrs`), `field` (the bound field), and whatever
  `context = bf -> Dict(...)` adds.
"""
struct Widget
    kind::Union{Nothing,Symbol}
    attrs::Dict{String,String}
    media::Media
    template_name::Union{Nothing,String}
    context::Any                      # nothing, or bf -> Dict of extra template variables
    option_attrs::Any                 # nothing, or (value, label) -> Dict of attributes
end
Widget(kind = nothing; attrs = Dict{String,String}(), media = Media(), template_name = nothing, context = nothing, option_attrs = nothing) =
    Widget(kind === nothing ? nothing : Symbol(kind), Dict{String,String}(string(k) => string(v) for (k, v) in attrs), media,
           template_name === nothing ? nothing : String(template_name), context, option_attrs)
"Extra attributes of one option (from the widget's `option_attrs`), as HTML."
option_attrs_html(w, value, label) = w isa Widget && w.option_attrs !== nothing ?
    join([" $(escape_html(string(k)))=\"$(escape_html(string(v)))\"" for (k, v) in sort!(collect(w.option_attrs(value, label)); by = first)]) : ""
widget_media(w::Widget) = w.media
widget_kind(w) = w isa Widget ? w.kind : w isa MultiWidget ? :multi : w isa SelectDateWidget ? :selectdate : w isa AbstractWidget ? abstract_widget_kind(w) : w
"""
Attributes a template adds to the widgets it renders (`{% render_field %}`, `add_class`, `attr`, ...),
as `name => value` pairs; a name starting with `+` appends to the value (`+class`).
"""
const TEMPLATE_WIDGET_ATTRS = Base.ScopedValues.ScopedValue{Vector{Pair{String,String}}}(Pair{String,String}[])
"Attributes the widget itself renders, never set from a template (they'd be duplicated)."
const FIXED_WIDGET_ATTRS = ("name", "id", "type")
"A widget's attributes with the template's additions."
function merged_widget_attrs(w)
    d = Dict{String,String}()
    w isa Widget && for (k, v) in w.attrs
        d[string(k)] = string(v)
    end
    for (k, v) in TEMPLATE_WIDGET_ATTRS[]
        append = startswith(k, "+")
        k = append ? k[2:end] : k
        k in FIXED_WIDGET_ATTRS && continue
        d[k] = append && !isempty(get(d, k, "")) ? d[k] * " " * v : v
    end
    d
end
widget_attrs(w) = join([isempty(v) && k in BOOLEAN_HTML_ATTRS ? " $(escape_html(k))" : " $(escape_html(k))=\"$(escape_html(v))\""
                        for (k, v) in sort!(collect(merged_widget_attrs(w))) if !(k in ("id", "type"))])     # (id and type are the input's own)
const BOOLEAN_HTML_ATTRS = ("autofocus", "disabled", "readonly", "required", "multiple", "hidden", "novalidate", "checked", "selected")

"The media of a form: its own, then each field's widget's."
function form_media(f::Form)
    m = f.media
    for fld in f.fields
        m = m + widget_media(fld.widget)
        fld.kind === :multi && (m = m + reduce(+, (widget_media(s.widget) for s in fld.related.fields); init = Media()))
    end
    m
end

# --- multi-value fields -----------------------------------------------------------------------------------

"""
    MultiWidget(widgets; attrs = nothing, decompress = nothing, media = Media())
    MultiWidget(; media = Media(), hidden = false)

A widget made of several (Django's `MultiWidget`): each renders as `name_0`, `name_1`, ... (or
`name` plus the suffix of `"_x" => widget` pairs), and `decompress(value)` splits a value that isn't
already a list into the parts' values. Without widgets, a multi-value field's parts render side by
side (optionally with its own media); `hidden = true` as hidden inputs.
"""
mutable struct MultiWidget <: AbstractWidget
    media::Media
    hidden::Bool
    widgets::Vector{Any}
    widgets_names::Vector{String}
    attrs::Dict{String,Any}
    decompress::Any                       # nothing, or value -> vector of the parts' values
    template_name::String
    is_required::Bool
    is_localized::Bool
end
MultiWidget(; media = Media(), hidden::Bool = false) =
    MultiWidget(media, hidden, Any[], String[], Dict{String,Any}(), nothing, "django/forms/widgets/multiwidget.html", false, false)
function MultiWidget(widgets; attrs = nothing, decompress = nothing, media = Media(), hidden::Bool = false,
                     template_name = "django/forms/widgets/multiwidget.html")
    names, ws = if widgets isa AbstractDict || (widgets isa AbstractVector && !isempty(widgets) && all(x -> x isa Pair, widgets))
        String[isempty(string(k)) ? "" : "_" * string(k) for (k, _) in named_widgets(widgets)], Any[v for (_, v) in named_widgets(widgets)]
    else
        String["_$(i - 1)" for i in eachindex(collect(widgets))], Any[w for w in widgets]
    end
    ws = Any[w isa Type ? w() : w for w in ws]
    MultiWidget(media, hidden, ws, names, attrs === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(attrs)),
                decompress, String(template_name), false, false)
end
named_widgets(d::AbstractDict) = collect(d)
named_widgets(v::AbstractVector) = v

"""
    SplitDateTimeWidget(; attrs, date_format, time_format, date_attrs, time_attrs)

A date input and a time input (Django's): a `MultiWidget` of `DateInput` and `TimeInput` that splits a
datetime (in the current time zone) into its date and time.
"""
function SplitDateTimeWidget(attrs_ = nothing; attrs = attrs_, date_format = nothing, time_format = nothing, date_attrs = nothing,
                             time_attrs = nothing, media = Media(), hidden::Bool = false, template_name = "django/forms/widgets/splitdatetime.html")
    a = attrs
    w = MultiWidget(Any[DateInput(date_attrs === nothing ? a : date_attrs; format = date_format),
                        TimeInput(time_attrs === nothing ? a : time_attrs; format = time_format)];
                    decompress = split_datetime_parts, media, hidden, template_name)
    w
end
split_datetime_parts(v) = v === nothing || v == "" ? Any[nothing, nothing] :
    (dt = v isa TimeZones.ZonedDateTime ? make_naive(v) : DateTime(v); Any[Date(dt), Dates.Time(dt)])
"""
`SplitDateTimeField(widget = SplitHiddenDateTimeWidget())`: its date and time as hidden inputs (Django's widget).
"""
function SplitHiddenDateTimeWidget(attrs_ = nothing; attrs = attrs_, media = Media(), kw...)
    w = SplitDateTimeWidget(; attrs, media, hidden = true, template_name = "django/forms/widgets/splithiddendatetime.html", kw...)
    for s in w.widgets
        s.input_type = "hidden"
    end
    w
end

"""
    SelectDateWidget(; years = this year and the next 9, months = nothing, empty_label = "---")

A `DateField`'s widget of three selects, day, month and year, as Django's (submitted as
`name_day`, `name_month` and `name_year`). `months` replaces the month names (12 labels, or
`month => label` pairs). `empty_label` may be three labels: year, month, day.
"""
mutable struct SelectDateWidget <: AbstractWidget
    years::Vector{Int}
    months::Union{Nothing,Vector{String}}
    empty_label::String
    attrs::Dict{String,String}
    month_choices::Vector{Pair{Any,Any}}
    empty_labels::Vector{String}         # year, month, day
    is_required::Bool
    is_localized::Bool
    template_name::String
end
function SelectDateWidget(attrs = nothing; years = nothing, months = nothing, empty_label = nothing, kw...)
    attrs = something(get(kw, :attrs, nothing), attrs, Some(nothing))
    ys = years === nothing || isempty(years) ? (Dates.year(Dates.today()):Dates.year(Dates.today()) + 9) : years
    mc = months === nothing || isempty(months) ? Pair{Any,Any}[i => gettext(Dates.monthname(i)) for i in 1:12] :
         months isa AbstractDict ? Pair{Any,Any}[k => months[k] for k in sort!(collect(keys(months)))] :
         eltype(months) <: Pair ? Pair{Any,Any}[p for p in months] : Pair{Any,Any}[i => string(l) for (i, l) in enumerate(months)]
    labels = if empty_label isa Union{AbstractVector,Tuple}
        length(empty_label) == 3 || throw(ArgumentError("empty_label list/tuple must have 3 elements."))
        String[string(x) for x in empty_label]
    else
        fill(empty_label === nothing ? "---" : string(empty_label), 3)
    end
    SelectDateWidget(collect(Int, ys), months === nothing || isempty(months) ? nothing : String[string(p.second) for p in mc], labels[1],
                     attrs === nothing ? Dict{String,String}() : Dict{String,String}(string(k) => string(v) for (k, v) in pairs(attrs)),
                     mc, labels, false, false, "django/forms/widgets/select_date.html")
end

struct MultiSpec
    fields::Vector{Field}
    compress::Function
    decompress::Function
    require_all::Bool        # every part must be given (else a required part left empty is "incomplete")
    split_array::Bool        # a SplitArrayField: the parts are one list's items
    remove_trailing_nulls::Bool
end
MultiSpec(fields, compress, decompress, require_all) = MultiSpec(fields, compress, decompress, require_all, false, false)

"""
    MultiValueField(fields; compress, decompress, require_all_fields = true, kw...)

One value from several inputs (named `name_0`, `name_1`, ...): each part is cleaned by its
field, then `compress(values)` makes the value (it may throw `ArgumentError` with a message).
`decompress(value)` splits an initial value into the parts' values.

As Django's: with `require_all_fields` (the default) a part left empty makes a required field's
"This field is required." (and is `nothing` when the field isn't required); without it, only the
parts whose fields are required must be given, and each one left empty reports its field's
`error_messages["incomplete"]` ("Enter a complete value.").
"""
function MultiValueField(fields::AbstractVector; compress, decompress, widget = MultiWidget(), require_all_fields::Bool = true, kw...)
    f = Field(:multi; kw...)
    f.related = MultiSpec(Field[deepcopy(x) for x in fields], compress, decompress, require_all_fields)
    f.widget = widget
    f
end


"""
    SplitArrayField(base_field, size; remove_trailing_nulls = false, kw...)

A form field for a list of `size` items, each in an input of its own (`name_0`, `name_1`, ...) cleaned as `base_field`
cleans a value (contrib.postgres's `SplitArrayField`): `SplitArrayField(CharField(), 3)` reads `array_0`, `array_1` and
`array_2` into `["a", "b", "c"]`. A required one needs an item; an item's errors say which ("Item 3 in the array did
not validate: This field is required."). `remove_trailing_nulls = true` drops the empty items at the end, so the list
may be shorter (`[]` when none is given). Use it in place of a model ArrayField's form field: `ModelForm(T; extra_fields = [:tags =>
SplitArrayField(CharField(max_length = 20), 3)]`.
"""
function SplitArrayField(base::Field, size::Integer; remove_trailing_nulls::Bool = false, kw...)
    size >= 0 || throw(ArgumentError("SplitArrayField: size must be at least 0"))
    f = Field(:multi; kw...)
    f.related = MultiSpec(Field[deepcopy(base) for _ in 1:size], identity,
                          v -> v === nothing ? Any[] : collect(Any, v), false, true, remove_trailing_nulls)
    f.widget = MultiWidget()
    f
end
"Whether a form field is a SplitArrayField."
split_array_field(fld::Field) = fld.kind === :multi && fld.related isa MultiSpec && fld.related.split_array

"A SplitArrayField's items with the empty ones at the end dropped (with `remove_trailing_nulls`), and where they began."
function split_array_trim(spec::MultiSpec, vals)
    spec.remove_trailing_nulls || return vals, nothing
    idx = nothing
    for i in length(vals):-1:1
        x = vals[i]
        x === nothing || (x isa AbstractString && isempty(x)) || (x isa Union{AbstractVector,AbstractDict} && isempty(x)) || break
        idx = i
    end
    idx === nothing ? (vals, nothing) : (vals[1:idx-1], idx)
end

"Clean a SplitArrayField's items (Django's `SplitArrayField.clean`): `(list, nothing)` or `(nothing, messages)`."
function clean_split_array(fld::Field, raws)
    spec = fld.related
    raws === nothing && (raws = Any[])
    raws = collect(Any, raws)
    blank(r) = r === nothing || (r isa AbstractString && isempty(strip(r)))
    all(blank, raws) && !fld.blank && return nothing, [field_message(fld, "required", gettext("This field is required."))]
    vals, errs = Any[], Vector{Union{Nothing,Vector{String}}}()
    for i in 1:max(length(spec.fields), length(raws))
        r = i <= length(raws) ? raws[i] : nothing
        sub = spec.fields[min(i, length(spec.fields))]
        try
            push!(vals, clean(sub, r)); push!(errs, nothing)
        catch e
            e isa ValidationError || rethrow()
            pre = field_message(fld, "item_invalid", gettext("Item %(nth)s in the array did not validate:"), Dict("nth" => i))
            push!(errs, [pre * " " * m for m in reduce(vcat, collect(values(e.errors)); init = String[])])
            push!(vals, r)
        end
    end
    vals, cut = split_array_trim(spec, vals)
    cut === nothing || (errs = errs[1:cut-1])
    msgs = String[m for e in errs if e !== nothing for m in e]
    isempty(msgs) ? (vals, nothing) : (nothing, msgs)
end
"""
A date and a time input making one `DateTime` (aware in the current time zone with `USE_TZ`).
`error_messages` can replace "invalid_date" and "invalid_time", as Django's.
"""
function SplitDateTimeField(; error_messages = nothing, kw...)
    em = error_messages === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in error_messages)
    date_msgs = Dict{String,Any}("incomplete" => gettext("Enter a valid date."))
    time_msgs = Dict{String,Any}("incomplete" => gettext("Enter a valid time."))
    haskey(em, "invalid_date") && (date_msgs["invalid"] = em["invalid_date"])
    haskey(em, "invalid_time") && (time_msgs["invalid"] = em["invalid_time"])
    bad_time() = throw(ValidationError(gettext("Enter a valid time."); code = "invalid"))
    MultiValueField([DateField(error_messages = date_msgs),
                     Field(:char; max_length = 8, widget = Widget(:time),
                           validators = Any[t -> tryparse_time(t) !== nothing || bad_time()], error_messages = time_msgs)];
    compress = vs -> begin
        d, t = vs
        tm = tryparse_time(t)
        tm === nothing && throw(ArgumentError(gettext("Enter a valid time.")))
        dt = DateTime(d) + Dates.Hour(tm) + Dates.Minute(tm) + Dates.Second(tm)
        settings.USE_TZ || return dt
        z, err = form_make_aware(dt)
        err === nothing ? z : throw(ArgumentError(err))
    end,
    decompress = v -> v === nothing ? [nothing, nothing] :
        (dt = v isa TimeZones.ZonedDateTime ? make_naive(v) : DateTime(v); [Date(dt), Dates.format(dt, "HH:MM")]),
    require_all_fields = false, (error_messages === nothing ? (;) : (; error_messages))..., kw...)
end

multi_raw(f::Form, fld::Field) = f.data === nothing ? nothing : multi_parts(f.data, html_name(f, fld), fld)
# name_0, name_1, ...: a multiple choice part's list, a multi-value part's own name_1_0, name_1_1, ...
multi_parts(d, name, fld::Field) =
    Any[(sub = fld.related.fields[i]; n = name * "_$(i - 1)";
         sub.kind === :multi ? multi_parts(d, n, sub) : sub.kind in MULTI_KINDS ? raw_list(d, n) : get(d, n, nothing))
        for i in eachindex(fld.related.fields)]

"An empty part's value: what its field cleans nothing to (\"\" for text, as Django's)."
empty_part(sub::Field) = (r = to_julia(sub, nothing); r[2] === nothing ? r[1] : nothing)

"""
Clean a multi-value field's parts and compress them: `(value, error_or_nothing)`. As Django's
`MultiValueField`, every part's error is reported (the error is then a vector of messages), and a
required part left empty is "incomplete" (its field's `error_messages["incomplete"]`).
"""
function clean_multi(fld::Field, raws)
    spec = fld.related
    spec.split_array && return clean_split_array(fld, raws)
    raws === nothing && (raws = fill(nothing, length(spec.fields)))
    raws = Any[i <= length(raws) ? raws[i] : nothing for i in eachindex(spec.fields)]
    all(r -> r === nothing || isempty(strip(string(r))), raws) && return nothing, nothing
    vals, errs = Any[], String[]
    for (sub, r) in zip(spec.fields, raws)
        if r === nothing || (r isa AbstractString && isempty(strip(r))) || (r isa Union{AbstractVector,Tuple} && isempty(r))
            if spec.require_all
                fld.blank || return nothing, [field_message(fld, "required", gettext("This field is required."))]
                push!(vals, empty_part(sub))
            elseif !sub.blank
                m = field_message(sub, "incomplete", field_message(fld, "incomplete", gettext("Enter a complete value.")))
                m in errs || push!(errs, m)
            else
                push!(vals, empty_part(sub))
            end
            continue
        end
        v, err = to_julia(sub, r)
        if err !== nothing
            append!(errs, err isa AbstractVector ? err : [field_message(sub, "invalid", err)])
        else
            e = sub.kind in MULTI_KINDS ? validator_errors(sub, v) : validate_field(sub, v)
            isempty(e) ? push!(vals, v) : append!(errs, e)
        end
    end
    isempty(errs) || return nothing, (length(errs) == 1 ? errs[1] : unique(errs))
    try
        spec.compress(vals), nothing
    catch e
        e isa ArgumentError ? (nothing, e.msg) : rethrow()
    end
end

function multi_widget_html(bf::BoundField)
    f, fld = bf.form, bf.field
    spec = fld.related
    vals = f.data !== nothing ? multi_raw(f, fld) : spec.decompress(get(f.initial, fld.name, fld.default isa NoDefault ? nothing : fld.default))
    parts = String[]
    for (i, sub) in enumerate(spec.fields)
        name = html_name(f, fld) * "_$(i - 1)"
        t = fld.widget isa MultiWidget && fld.widget.hidden ? "hidden" : widget_kind(sub.widget) === :time ? "time" : input_type(sub)
        v = vals === nothing || i > length(vals) || vals[i] === nothing ? "" :
            " value=\"" * escape_html(vals[i] isa Date ? string(vals[i]) : display_string(vals[i])) * "\""
        # (a hidden input is never required; with require_all_fields = false, each part as its own field says, as Django's)
        req = fld.blank || !f.use_required_attribute || t == "hidden" || (!spec.require_all && sub.blank) ? "" : " required"
        id = html_id(f, fld)
        push!(parts, "<input type=\"$t\" name=\"$(escape_html(name))\"" * (isempty(id) ? "" : id_attr(id * "_$(i - 1)")) * "$req$v$(widget_attrs(sub.widget))>")
    end
    join(parts, " ")
end

# --- template form renderers -------------------------------------------------------------------------------

"""
    TemplateFormRenderer(; form_template = "juango/forms/div.html")

`FORM_RENDERER = TemplateFormRenderer()` renders `{{ form }}` with a template (context:
`form`, `fields`, `hidden_fields`, `errors`). Juango ships `juango/forms/div.html` and
`juango/forms/p.html`; use your own for your site's markup. Each field in the template has
`label_tag`, `errors_html`, `help_text` and renders its widget as `{{ field }}`.

It finds templates as `TemplatesSetting` does (a project's `django/forms/...` templates replace Juango's);
`TemplatesSetting(form_template_name = ...)` is Django's way, with Django's form context.
"""
Base.@kwdef struct TemplateFormRenderer <: FormRenderer
    form_template::String = "juango/forms/div.html"
end
form_template_name(r::TemplateFormRenderer) = r.form_template
formset_template_name(r::TemplateFormRenderer) = "django/forms/formsets/div.html"
field_template_name(r::TemplateFormRenderer) = "django/forms/field.html"

"Render a form with a template (default: the FORM_RENDERER's)."
function render_form(f::Form; template = nothing)
    r = get(settings, :FORM_RENDERER, nothing)
    tname = something(template, r isa TemplateFormRenderer ? r.form_template : "juango/forms/div.html")
    ctx = Dict{String,Any}("form" => f, "fields" => [bf for bf in f if widget_kind(bf.field.widget) !== :hidden],
                           "hidden_fields" => [bf for bf in f if widget_kind(bf.field.widget) === :hidden],
                           "errors" => non_field_errors(f))
    SafeString(render(get_template(tname), ctx))
end
