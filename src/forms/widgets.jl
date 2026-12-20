# Widgets that render on their own (Django's widget classes, #233) ------------------------------------------
#
#     render(TextInput(attrs = Dict("class" => "fun")), "email", "a@b.c")
#         <input type="text" name="email" value="a@b.c" class="fun">
#     render(Select(choices = ["J" => "John", "P" => "Paul"]), "beatle", "J")
#     CharField(widget = EmailInput())                 a field renders with the widget
#
# A custom widget wraps a built-in one in a field named `base` and overrides the hooks it needs:
#
#     struct UpperInput <: Juango.AbstractWidget
#         base::TextInput
#     end
#     UpperInput() = UpperInput(TextInput())
#     Juango.format_value(::UpperInput, v) = v === nothing ? nothing : uppercase(string(v))
#
# The hooks, as Django's methods: `format_value(w, value)`, `get_context(w, name, value, attrs)`,
# `value_from_datadict(w, data, files, name)`, `value_omitted_from_data(w, data, files, name)`,
# `id_for_label(w, id)`, `use_required_attribute(w, initial)`, `decompress(w, value)` (MultiWidget),
# `is_hidden(w)` and `render(w, name, value; attrs)`.

const WidgetAttrs = Dict{String,Any}
widget_attrs_dict(a::Nothing) = WidgetAttrs()
widget_attrs_dict(a::AbstractVector) = WidgetAttrs(string(p.first) => p.second for p in a)
widget_attrs_dict(a) = WidgetAttrs(string(k) => v for (k, v) in pairs(a))

const WT = "django/forms/widgets/"

# Every built-in widget has the same fields; the rest (choices, format, render_value ...) is in `extra`,
# read and set as properties (w.choices, w.format).
for (T, S) in [(:Input, :InputWidget), (:TextInput, :InputWidget), (:NumberInput, :InputWidget), (:EmailInput, :InputWidget),
               (:URLInput, :InputWidget), (:ColorInput, :InputWidget), (:SearchInput, :InputWidget), (:TelInput, :InputWidget),
               (:PasswordInput, :InputWidget), (:HiddenInput, :InputWidget), (:MultipleHiddenInput, :InputWidget),
               (:FileInput, :InputWidget), (:ClearableFileInput, :InputWidget), (:DateInput, :InputWidget),
               (:DateTimeInput, :InputWidget), (:TimeInput, :InputWidget), (:CheckboxInput, :InputWidget), (:Textarea, :AbstractWidget),
               (:Select, :ChoiceWidget), (:SelectMultiple, :ChoiceWidget), (:NullBooleanSelect, :ChoiceWidget),
               (:RadioSelect, :ChoiceWidget), (:CheckboxSelectMultiple, :ChoiceWidget)]
    @eval begin
        mutable struct $T <: $S
            attrs::WidgetAttrs
            input_type::Union{Nothing,String}
            template_name::String
            is_required::Bool
            is_localized::Bool
            extra::Dict{Symbol,Any}
        end
        function Base.getproperty(w::$T, s::Symbol)
            hasfield($T, s) && return getfield(w, s)
            ex = getfield(w, :extra)
            haskey(ex, s) || throw(ArgumentError(string($(string(T)), " has no property ", s)))
            ex[s]
        end
        Base.setproperty!(w::$T, s::Symbol, v) = hasfield($T, s) ? setfield!(w, s, convert(fieldtype($T, s), v)) :
            (getfield(w, :extra)[s] = s === :choices ? widget_choices(v) : v)
        Base.propertynames(w::$T) = (fieldnames($T)..., keys(getfield(w, :extra))...)
        Base.copy(w::$T) = $T(copy(w.attrs), w.input_type, w.template_name, w.is_required, w.is_localized, copy(getfield(w, :extra)))
    end
end
const BuiltinWidget = Union{Input,TextInput,NumberInput,EmailInput,URLInput,ColorInput,SearchInput,TelInput,PasswordInput,HiddenInput,
                            MultipleHiddenInput,FileInput,ClearableFileInput,DateInput,DateTimeInput,TimeInput,CheckboxInput,Textarea,
                            Select,SelectMultiple,NullBooleanSelect,RadioSelect,CheckboxSelectMultiple}

"The built-in widget whose behavior a widget has: itself, or a custom widget's `base`'s."
builtin_widget(w::AbstractWidget) = builtin_widget(getproperty(w, :base))
builtin_widget(w::BuiltinWidget) = w

# An <input>: `type` in attrs replaces the input type (as Django's Input.__init__).
function input_widget(T, itype, tmpl, attrs; extra...)
    a = widget_attrs_dict(attrs)
    t = haskey(a, "type") ? pop!(a, "type") : itype
    T(a, t === nothing ? nothing : string(t), tmpl, false, false, Dict{Symbol,Any}(extra))
end

"""
    Input(attrs = nothing)

A bare `<input>` (Django's `Input`): its type comes from `attrs["type"]` (else "None"). The others
are `TextInput`, `NumberInput`, `EmailInput`, `URLInput`, `ColorInput`, `SearchInput`, `TelInput`,
`PasswordInput(; render_value = false)`, `HiddenInput`, `MultipleHiddenInput`, `FileInput`,
`ClearableFileInput`, `DateInput(; format)`, `DateTimeInput(; format)`, `TimeInput(; format)` and
`CheckboxInput(; check_test)`; each takes `attrs` positionally or as a keyword.
"""
Input(attrs = nothing; kw...) = input_widget(Input, nothing, WT * "input.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)))
for (T, t) in [(:TextInput, "text"), (:NumberInput, "number"), (:EmailInput, "email"), (:URLInput, "url"), (:ColorInput, "color"),
               (:SearchInput, "search"), (:TelInput, "tel"), (:HiddenInput, "hidden")]
    @eval $T(attrs = nothing; kw...) = input_widget($T, $t, $(WT * t * ".html"), something(get(kw, :attrs, nothing), attrs, Some(nothing)))
end
PasswordInput(attrs = nothing; render_value::Bool = false, kw...) =
    input_widget(PasswordInput, "password", WT * "password.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)); render_value)
MultipleHiddenInput(attrs = nothing; kw...) =
    input_widget(MultipleHiddenInput, "hidden", WT * "multiple_hidden.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)))
function file_widget(T, tmpl, attrs, allow_multiple_selected; extra...)
    a = widget_attrs_dict(attrs)
    !allow_multiple_selected && get(a, "multiple", false) !== false &&
        throw(ArgumentError("$(nameof(T)) doesn't support uploading multiple files."))
    allow_multiple_selected && !haskey(a, "multiple") && (a["multiple"] = true)
    input_widget(T, "file", tmpl, a; allow_multiple_selected, extra...)
end
"`FileInput(; allow_multiple_selected = false)`: a file input; it never shows a value. `multiple` needs `allow_multiple_selected`."
FileInput(attrs = nothing; allow_multiple_selected::Bool = false, kw...) =
    file_widget(FileInput, WT * "file.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)), allow_multiple_selected)
"""
`ClearableFileInput()`: a file input that shows the current file (\"Currently: <a href=url>name</a>\") and, for a field
that isn't required, a \"Clear\" checkbox named `name-clear`.
"""
ClearableFileInput(attrs = nothing; allow_multiple_selected::Bool = false, clear_checkbox_label = gettext("Clear"),
                   initial_text = gettext("Currently"), input_text = gettext("Change"), kw...) =
    file_widget(ClearableFileInput, WT * "clearable_file_input.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)),
                allow_multiple_selected; checked = false, clear_checkbox_label, initial_text, input_text)
for (T, k, t) in [(:DateInput, :date, "date"), (:DateTimeInput, :datetime, "datetime"), (:TimeInput, :time, "time")]
    @eval $T(attrs = nothing; format = nothing, kw...) =
        input_widget($T, "text", $(WT * t * ".html"), something(get(kw, :attrs, nothing), attrs, Some(nothing));
                     format = format === nothing || isempty(format) ? nothing : string(format), format_key = $(QuoteNode(k)))
end
"Django's `boolean_check`: checked unless the value is `false`, `nothing` or \"\"."
boolean_check(v) = !(v === false || v === nothing || v == "")
"`CheckboxInput(; check_test = v -> ...)`: checked when `check_test(value)` (by default, unless false, nothing or \"\")."
CheckboxInput(attrs = nothing; check_test = boolean_check, kw...) =
    input_widget(CheckboxInput, "checkbox", WT * "checkbox.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)); check_test)
"`Textarea(attrs)`: a `<textarea>`, 40 columns by 10 rows unless `attrs` says otherwise."
function Textarea(attrs = nothing; kw...)
    a = WidgetAttrs("cols" => "40", "rows" => "10")
    merge!(a, widget_attrs_dict(something(get(kw, :attrs, nothing), attrs, Some(nothing))))
    Textarea(a, "textarea", WT * "textarea.html", false, false, Dict{Symbol,Any}())
end

"A widget's choices: `value => label` pairs, a group's label paired with its own pairs (or a function giving them)."
widget_choices(cs::Function) = cs
widget_choices(::Nothing) = Any[]
widget_choices(cs::AbstractDict) = widget_choices(collect(cs))
widget_choices(cs::ChoiceSet) = widget_choices(cs.choices)
function widget_choices(cs)
    out = Any[]
    for c in cs
        c isa ChoiceGroup && (push!(out, c.label => widget_choices(c.choices)); continue)
        p = c isa AbstractVector && length(c) == 2 ? (c[1] => c[2]) : choice_pair(c)      # ([value, label], as Django's lists)
        l = p.second
        push!(out, l isa Union{AbstractVector,Tuple,AbstractDict} && !(l isa AbstractString) ? p.first => widget_choices(l) : p)
    end
    out
end
"The choices of a choice widget, a function's called now."
choice_list(w) = (cs = builtin_widget(w).choices; cs isa Function ? widget_choices(cs()) : cs)

function choice_widget(T, itype, tmpl, opt_tmpl, attrs, choices)
    T(widget_attrs_dict(attrs), itype, tmpl, false, false, Dict{Symbol,Any}(:choices => widget_choices(choices), :option_template_name => opt_tmpl))
end
"""
    Select(attrs = nothing; choices = [])

A `<select>` (Django's). Choices are `value => label` pairs (or tuples), with groups as
`"Group" => [value => label, ...]`. A field's choices fill a widget given without them. Also
`SelectMultiple`, `RadioSelect`, `CheckboxSelectMultiple` and `NullBooleanSelect`.
"""
Select(attrs = nothing; choices = Any[], kw...) =
    choice_widget(Select, "select", WT * "select.html", WT * "select_option.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)), choices)
SelectMultiple(attrs = nothing; choices = Any[], kw...) =
    choice_widget(SelectMultiple, "select", WT * "select.html", WT * "select_option.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)), choices)
RadioSelect(attrs = nothing; choices = Any[], kw...) =
    choice_widget(RadioSelect, "radio", WT * "radio.html", WT * "radio_option.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)), choices)
CheckboxSelectMultiple(attrs = nothing; choices = Any[], kw...) =
    choice_widget(CheckboxSelectMultiple, "checkbox", WT * "checkbox_select.html", WT * "checkbox_option.html",
                  something(get(kw, :attrs, nothing), attrs, Some(nothing)), choices)
"`NullBooleanSelect()`: Unknown, Yes and No (values \"unknown\", \"true\", \"false\"), read back as `nothing`, `true` and `false`."
NullBooleanSelect(attrs = nothing; kw...) =
    choice_widget(NullBooleanSelect, "select", WT * "select.html", WT * "select_option.html", something(get(kw, :attrs, nothing), attrs, Some(nothing)),
                  () -> ["unknown" => gettext("Unknown"), "true" => gettext("Yes"), "false" => gettext("No")])      # (translated when rendered)

# --- behavior ---------------------------------------------------------------------------------------------

allow_multiple_selected(w) = allow_multiple_selected(builtin_widget(w), w)
allow_multiple_selected(::Union{SelectMultiple,CheckboxSelectMultiple}, w) = true
allow_multiple_selected(b::Union{FileInput,ClearableFileInput}, w) = b.allow_multiple_selected
allow_multiple_selected(_, w) = false

"Whether a widget renders hidden (Django's `is_hidden`: a hidden input, or a MultiWidget of hidden widgets)."
is_hidden(w::AbstractWidget) = builtin_widget(w).input_type == "hidden"

"Whether the widget renders its fields in a `<fieldset>` with a `<legend>` (Django's `use_fieldset`)."
use_fieldset(w::AbstractWidget) = builtin_widget(w) isa Union{RadioSelect,CheckboxSelectMultiple}
needs_multipart_form(w::AbstractWidget) = builtin_widget(w) isa Union{FileInput,ClearableFileInput}

"Python's `str` of a value, as a widget's template shows it."
widget_str(v::Nothing) = "None"
widget_str(v::Dates.Time) = string(v)
widget_str(v) = display_string(v)

"""
    format_value(widget, value)

The value as the widget shows it (Django's `Widget.format_value`): `nothing` for `nothing` and \"\",
otherwise its text (localized for a localized widget). Choice widgets give the selected values as a list.
"""
format_value(w::AbstractWidget, v) = _format_value(builtin_widget(w), w, v)
function _format_value(b, w, v)
    (v === nothing || v == "" || v isa DatabaseDefault) && return nothing
    v isa SafeString && return v              # (a safe value stays safe: not escaped again)
    b.is_localized && return string(localize_input(v))
    widget_str(v)
end
_format_value(b::MultipleHiddenInput, w, v) = v === nothing ? Any[] : v
_format_value(b::FileInput, w, v) = nothing
_format_value(b::ClearableFileInput, w, v) = is_initial(w, v) ? v : nothing
_format_value(b::Union{DateInput,DateTimeInput,TimeInput}, w, v) =
    v === nothing ? nothing : string(localize_input(v, something(b.format, first(input_formats(b.format_key)))))
_format_value(b::CheckboxInput, w, v) = (v === true || v === false || v === nothing || v == "") ? nothing : widget_str(v)
function _format_value(b::ChoiceWidget, w, v)
    v === nothing && allow_multiple_selected(w) && return String[]
    vs = v isa Union{AbstractVector,Tuple} ? v : (v,)
    String[x === nothing ? "" : widget_str(x) for x in vs]
end
function _format_value(b::NullBooleanSelect, w, v)
    v === true || v == "true" || v == "2" ? "true" : v === false || v == "false" || v == "3" ? "false" : "unknown"
end

"A file value with a URL counts as the current file (Django's `ClearableFileInput.is_initial`)."
function is_initial(w, v)
    (v === nothing || v === false || v == "") && return false
    truthy(v) || return false
    hasproperty(v, :url) || return false
    try
        u = getproperty(v, :url)
        u !== nothing && u !== false && u != ""
    catch
        false
    end
end

"A widget's attributes with the extra ones (Django's `build_attrs`)."
build_attrs(base, extra = nothing) = (d = WidgetAttrs(base); extra === nothing || merge!(d, widget_attrs_dict(extra)); d)

"""
    get_context(widget, name, value, attrs) -> Dict

The context the widget renders (Django's `get_context`): `"widget" => Dict(name, value, attrs, ...)`.
"""
get_context(w::AbstractWidget, name, value, attrs = nothing) = _get_context(builtin_widget(w), w, name, value, attrs)
function base_context(b, w, name, value, attrs)
    Dict{String,Any}("widget" => Dict{String,Any}("name" => name, "is_hidden" => is_hidden(w), "required" => b.is_required,
        "value" => format_value(w, value), "attrs" => build_attrs(b.attrs, attrs), "template_name" => b.template_name))
end
_get_context(b, w, name, value, attrs) = base_context(b, w, name, value, attrs)
function _get_context(b::InputWidget, w, name, value, attrs)
    c = base_context(b, w, name, value, attrs)
    c["widget"]["type"] = b.input_type
    c
end
_get_context(b::PasswordInput, w, name, value, attrs) =
    invoke(_get_context, Tuple{InputWidget,Any,Any,Any,Any}, b, w, name, b.render_value ? value : nothing, attrs)
function _get_context(b::MultipleHiddenInput, w, name, value, attrs)
    c = invoke(_get_context, Tuple{InputWidget,Any,Any,Any,Any}, b, w, name, value, attrs)
    final = c["widget"]["attrs"]
    id = get(final, "id", nothing)
    subs = Any[]
    for (i, v) in enumerate(c["widget"]["value"])
        a = copy(final)
        id === nothing || id == "" || (a["id"] = string(id, "_", i - 1))
        h = HiddenInput()
        h.is_required = b.is_required
        push!(subs, get_context(h, name, v, a)["widget"])
    end
    c["widget"]["subwidgets"] = subs
    c
end
function _get_context(b::ClearableFileInput, w, name, value, attrs)
    c = invoke(_get_context, Tuple{InputWidget,Any,Any,Any,Any}, b, w, name, value, attrs)
    cname = clear_checkbox_name(w, name)
    merge!(c["widget"], Dict{String,Any}("checkbox_name" => cname, "checkbox_id" => clear_checkbox_id(w, cname),
        "is_initial" => is_initial(w, value), "input_text" => b.input_text, "initial_text" => b.initial_text,
        "clear_checkbox_label" => b.clear_checkbox_label))
    get!(c["widget"]["attrs"], "disabled", false)
    c["widget"]["attrs"]["checked"] = b.checked
    c
end
clear_checkbox_name(w, name) = name * "-clear"
clear_checkbox_id(w, name) = name * "_id"
function _get_context(b::CheckboxInput, w, name, value, attrs)
    b.check_test(value) && (attrs = merge(widget_attrs_dict(attrs), WidgetAttrs("checked" => true)))
    invoke(_get_context, Tuple{InputWidget,Any,Any,Any,Any}, b, w, name, value, attrs)
end
function _get_context(b::ChoiceWidget, w, name, value, attrs)
    c = base_context(b, w, name, value, attrs)
    c["widget"]["optgroups"] = optgroups(w, name, c["widget"]["value"], attrs)
    b isa Union{Select,SelectMultiple,NullBooleanSelect} && allow_multiple_selected(w) && (c["widget"]["attrs"]["multiple"] = true)
    c
end

"""
    optgroups(widget, name, value, attrs = nothing)

A choice widget's options in groups (Django's): `(group label or nothing, options, index)`, each option a
Dict of `name`, `value`, `label`, `selected`, `index`, `attrs`, `type`, `template_name` and `wrap_label`.
"""
function optgroups(w, name, value, attrs = nothing)
    b = builtin_widget(w)
    groups = Any[]
    has_selected = false
    multiple = allow_multiple_selected(w)
    for (index, (ov, ol)) in enumerate(choice_list(w))
        ov === nothing && (ov = "")
        sub = Any[]
        if ol isa AbstractVector
            gname, subindex, cs = ov, 0, ol
        else
            gname, subindex, cs = nothing, nothing, Any[ov => ol]
        end
        push!(groups, (gname, sub, index - 1))
        for (sv, sl) in cs
            svs = sv === nothing ? "" : widget_str(sv)
            # (a string value is searched, as Python's `in`: NullBooleanSelect's "true")
            selected = (!has_selected || multiple) && (value isa AbstractString ? occursin(svs, value) : svs in value)
            has_selected |= selected
            push!(sub, create_option(w, name, sv, sl, selected, index - 1, subindex, attrs))
            subindex === nothing || (subindex += 1)
        end
    end
    groups
end
"The options of a choice widget, one flat list (Django's `ChoiceWidget.options`)."
widget_options(w, name, value, attrs = nothing) = Any[o for g in optgroups(w, name, value, attrs) for o in g[2]]

function create_option(w, name, value, label, selected, index, subindex = nothing, attrs = nothing)
    b = builtin_widget(w)
    idx = subindex === nothing ? string(index) : string(index, "_", subindex)
    oa = b isa Union{Select,SelectMultiple,NullBooleanSelect} ? WidgetAttrs() : build_attrs(b.attrs, attrs)
    selected && (oa[b isa Union{Select,SelectMultiple,NullBooleanSelect} ? "selected" : "checked"] = true)
    haskey(oa, "id") && (oa["id"] = id_for_label(w, oa["id"], idx))
    Dict{String,Any}("name" => name, "value" => value, "label" => label, "selected" => selected, "index" => idx, "attrs" => oa,
                     "type" => b.input_type, "template_name" => b.option_template_name, "wrap_label" => true)
end

"""
    id_for_label(widget, id[, index])

The id a `<label>` points at (Django's): the id itself, a choice list's option's id with `_index`
(none for a radio list as a whole), a SelectDateWidget's first select's, \"\" for a MultiWidget.
"""
id_for_label(w::AbstractWidget, id, index...) = _id_for_label(builtin_widget(w), w, id, index...)
_id_for_label(b, w, id, index...) = id
function _id_for_label(b::ChoiceWidget, w, id, index = "0")
    add = !(b isa Union{Select,SelectMultiple,NullBooleanSelect})
    id !== nothing && id != "" && add ? string(id, "_", index) : id
end
_id_for_label(b::Union{RadioSelect,CheckboxSelectMultiple}, w, id) = ""
_id_for_label(b::Union{RadioSelect,CheckboxSelectMultiple}, w, id, index) =
    index === nothing ? "" : invoke(_id_for_label, Tuple{ChoiceWidget,Any,Any,Any}, b, w, id, index)

"""
    use_required_attribute(widget, initial) -> Bool

Whether the widget may have `required` (Django's): not a hidden one, a file input with a file
already, a checkbox list, or a select whose first option has a value.
"""
use_required_attribute(w::AbstractWidget, initial) = _use_required_attribute(builtin_widget(w), w, initial)
_use_required_attribute(b, w, initial) = !is_hidden(w)
_use_required_attribute(b::Union{FileInput,ClearableFileInput}, w, initial) = !is_hidden(w) && !truthy_initial(initial)
"""
    checkbox_checked(value) -> Bool

Whether a submitted checkbox value means checked, as Django's `CheckboxInput` with `BooleanField`: any value but
an empty one, `"false"` or `"0"` (a browser sends `"on"`, or the input's `value`). Used for boolean fields and
formsets' `DELETE`.
"""
checkbox_checked(v) = v === true || (v !== false && v !== nothing && !(lowercase(strip(string(v))) in ("", "false", "0")))
truthy_initial(x) = !(x === nothing || x === false || x == "" || (x isa FieldFile && isempty(x.name)))
_use_required_attribute(b::CheckboxSelectMultiple, w, initial) = false
function _use_required_attribute(b::Union{Select,SelectMultiple,NullBooleanSelect}, w, initial)
    u = !is_hidden(w)
    allow_multiple_selected(w) && return u
    cs = choice_list(w)
    u && !isempty(cs) && (cs[1].first === nothing || cs[1].first == "")
end

"Form data's value for `name` (the last one sent), or `nothing`."
data_get(d, name) = d === nothing ? nothing : (v = get(d, name, nothing); v isa AbstractVector && !(d isa QueryDict) ? (isempty(v) ? nothing : last(v)) : v)
"All of form data's values for `name`, or `nothing` without any."
data_getlist(d, name) = d === nothing || !haskey(d, name) ? (d isa QueryDict ? String[] : nothing) : raw_list(d, name)

"""
    value_from_datadict(widget, data, files, name)

The widget's value in submitted data (Django's): `data[name]`, a list for a multiple choice, the
file from `files`, `false` for an unticked checkbox, `[values...]` for a MultiWidget's parts.
"""
value_from_datadict(w::AbstractWidget, data, files, name) = _value_from_datadict(builtin_widget(w), w, data, files, name)
_value_from_datadict(b, w, data, files, name) = data_get(data, name)
_value_from_datadict(b::MultipleHiddenInput, w, data, files, name) = data_getlist(data, name)
_value_from_datadict(b::FileInput, w, data, files, name) = allow_multiple_selected(w) ? data_getlist(files, name) : data_get(files, name)
"The marker a ClearableFileInput gives for a new file with \"Clear\" ticked too (Django's `FILE_INPUT_CONTRADICTION`)."
struct FileInputContradiction end
const FILE_INPUT_CONTRADICTION = FileInputContradiction()
function _value_from_datadict(b::ClearableFileInput, w, data, files, name)
    upload = allow_multiple_selected(w) ? data_getlist(files, name) : data_get(files, name)
    cname = clear_checkbox_name(w, name)
    b.checked = data !== nothing && haskey(data, cname)
    if !b.is_required && value_from_datadict(CheckboxInput(), data, files, cname)
        return truthy_initial(upload) && !(upload isa AbstractVector && isempty(upload)) ? FILE_INPUT_CONTRADICTION : false
    end
    upload
end
function _value_from_datadict(b::CheckboxInput, w, data, files, name)
    (data === nothing || !haskey(data, name)) && return false
    v = data_get(data, name)
    v isa AbstractString && (lv = lowercase(v); lv == "true" ? (v = true) : lv == "false" && (v = false))
    v isa Bool ? v : !(v === nothing || v == "" || v == 0)
end
_value_from_datadict(b::ChoiceWidget, w, data, files, name) = allow_multiple_selected(w) ? data_getlist(data, name) : data_get(data, name)
function _value_from_datadict(b::NullBooleanSelect, w, data, files, name)
    v = data_get(data, name)
    v === true || v in ("True", "true", "2") ? true : v === false || v in ("False", "false", "3") ? false : nothing
end

"Whether submitted data leaves the widget's value out (Django's `value_omitted_from_data`)."
value_omitted_from_data(w::AbstractWidget, data, files, name) = _value_omitted_from_data(builtin_widget(w), w, data, files, name)
_value_omitted_from_data(b, w, data, files, name) = data === nothing || !haskey(data, name)
_value_omitted_from_data(b::FileInput, w, data, files, name) = files === nothing || !haskey(files, name)
_value_omitted_from_data(b::ClearableFileInput, w, data, files, name) =
    (files === nothing || !haskey(files, name)) && (data === nothing || !haskey(data, clear_checkbox_name(w, name)))
_value_omitted_from_data(b::Union{CheckboxInput,SelectMultiple,CheckboxSelectMultiple}, w, data, files, name) = false
# (Django's base Widget, Juango's field-steering Widget value, has the same two)
format_value(w::Widget, v) = (v === nothing || v == "" || v isa DatabaseDefault) ? nothing : widget_str(v)
value_omitted_from_data(w::Widget, data, files, name) = data === nothing || !haskey(data, name)

"""
    render(widget, name, value; attrs = nothing) -> SafeString

The widget's HTML (Django's `Widget.render`), from `get_context` through its template: Juango renders
Django's own widget templates itself; a widget whose `template_name` is another template renders with
that template (its context has `widget`). With `TemplatesSetting` (FORM_RENDERER, the form's, or `renderer`),
a project's template of the same name (`django/forms/widgets/text.html` ...) replaces Juango's (#509).
"""
render(w::AbstractWidget, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing) =
    with_form_renderer(() -> SafeString(render_widget_context(get_context(w, name, value, attrs)["widget"])), renderer)

"""
    subwidgets(widget, name, value, attrs = nothing)

A widget's parts as contexts (Django's `Widget.subwidgets`): a choice widget's options, a
MultiWidget's widgets, otherwise the widget itself.
"""
subwidgets(w::AbstractWidget, name, value, attrs = nothing) =
    builtin_widget(w) isa ChoiceWidget ? widget_options(w, name, format_value(w, value), attrs) : Any[get_context(w, name, value, attrs)["widget"]]

# --- the templates, rendered as Django's -------------------------------------------------------------------

const INPUT_TEMPLATES = Set(WT .* ["input", "text", "number", "email", "url", "color", "search", "tel", "password", "hidden", "date",
                                   "datetime", "time", "file", "checkbox"] .* ".html")
const MULTI_TEMPLATES = Set(WT .* ["multiwidget", "multiple_hidden", "select_date", "splitdatetime", "splithiddendatetime"] .* ".html")
const OPTION_LIST_TEMPLATES = Set(WT .* ["radio", "checkbox_select", "multiple_input"] .* ".html")
const OPTION_INPUT_TEMPLATES = Set(WT .* ["radio_option", "checkbox_option", "input_option"] .* ".html")

"Django's attrs.html: ` name=\"value\"` each, a bare name for `true`, nothing for `false`."
function widget_attrs_html(attrs)
    io = IOBuffer()
    for k in sort!(collect(keys(attrs)))
        v = attrs[k]
        v === false && continue
        print(io, " ", k)
        v === true || print(io, "=\"", widget_esc(v), "\"")
    end
    take_string!(io)
end
widget_esc(v) = v isa SafeString ? v.s : escape_html(widget_str(v))
widget_truthy(v) = !(v === nothing || v === false || v == "" || (v isa AbstractVector && isempty(v)) || v == 0)

function render_widget_context(w::AbstractDict)
    tn = w["template_name"]
    r = current_form_renderer()
    if !(r isa DjangoTemplates)        # (#509: a project's django/forms/widgets/... template, with TemplatesSetting)
        t = renderer_override(r, tn)
        t === nothing || return render_override(t, Dict{String,Any}("widget" => w))
    end
    if tn in INPUT_TEMPLATES
        v = get(w, "value", nothing)
        return "<input type=\"" * widget_esc(get(w, "type", nothing)) * "\" name=\"" * widget_esc(w["name"]) * "\"" *
               (v === nothing ? "" : " value=\"" * widget_esc(v) * "\"") * widget_attrs_html(w["attrs"]) * ">"
    elseif tn == WT * "textarea.html"
        v = get(w, "value", nothing)
        return "<textarea name=\"" * widget_esc(w["name"]) * "\"" * widget_attrs_html(w["attrs"]) * (w["is_hidden"] === true ? " hidden" : "") *
               ">\n" * (widget_truthy(v) ? widget_esc(v) : "") * "</textarea>"
    elseif tn == WT * "select.html"
        io = IOBuffer()
        print(io, "<select name=\"", widget_esc(w["name"]), "\"", widget_attrs_html(w["attrs"]), ">")
        for (gname, opts, _) in w["optgroups"]
            gname === nothing || print(io, "\n  <optgroup label=\"", widget_esc(gname), "\">")
            for o in opts
                print(io, "\n  ", render_widget_context(o))
            end
            gname === nothing || print(io, "\n  </optgroup>")
        end
        print(io, "\n</select>")
        return take_string!(io)
    elseif tn == WT * "select_option.html"
        return "<option value=\"" * widget_esc(w["value"]) * "\"" * widget_attrs_html(w["attrs"]) * ">" * widget_esc(w["label"]) * "</option>"
    elseif tn in OPTION_LIST_TEMPLATES
        io = IOBuffer()
        id = get(w["attrs"], "id", nothing)
        cls = get(w["attrs"], "class", nothing)
        print(io, "<div", widget_truthy(id) ? " id=\"" * widget_esc(id) * "\"" : "", widget_truthy(cls) ? " class=\"" * widget_esc(cls) * "\"" : "", ">")
        for (gname, opts, _) in w["optgroups"]
            widget_truthy(gname) && print(io, "\n  <div><label>", widget_esc(gname), "</label>")
            for o in opts
                print(io, "<div>\n    ", render_widget_context(o), "</div>")
            end
            widget_truthy(gname) && print(io, "\n  </div>")
        end
        print(io, "\n</div>")
        return take_string!(io)
    elseif tn in OPTION_INPUT_TEMPLATES
        wrap = w["wrap_label"] === true
        id = get(w["attrs"], "id", nothing)
        v = get(w, "value", nothing)
        input = "<input type=\"" * widget_esc(w["type"]) * "\" name=\"" * widget_esc(w["name"]) * "\"" *
                (v === nothing ? "" : " value=\"" * widget_esc(v) * "\"") * widget_attrs_html(w["attrs"]) * ">"
        return wrap ? "<label" * (widget_truthy(id) ? " for=\"" * widget_esc(id) * "\"" : "") * ">" * input * " " * widget_esc(w["label"]) * "</label>" : input
    elseif tn in MULTI_TEMPLATES
        s = join(render_widget_context(s) for s in w["subwidgets"])
        return replace(strip(s), r">\s+<" => "><")
    elseif tn == WT * "clearable_file_input.html"
        io = IOBuffer()
        a = w["attrs"]
        if w["is_initial"] === true
            v = w["value"]
            print(io, widget_esc(w["initial_text"]), ": <a href=\"", widget_esc(getproperty(v, :url)), "\">", widget_esc(v), "</a>")
            if w["required"] !== true
                print(io, "\n<input type=\"checkbox\" name=\"", widget_esc(w["checkbox_name"]), "\" id=\"", widget_esc(w["checkbox_id"]), "\"",
                      widget_truthy(get(a, "disabled", false)) ? " disabled" : "", widget_truthy(get(a, "checked", false)) ? " checked" : "", ">\n",
                      "<label for=\"", widget_esc(w["checkbox_id"]), "\">", widget_esc(w["clear_checkbox_label"]), "</label>")
            end
            print(io, "<br>\n", widget_esc(w["input_text"]), ":")
        end
        print(io, "\n<input type=\"", widget_esc(w["type"]), "\" name=\"", widget_esc(w["name"]), "\"", widget_attrs_html(a), ">")
        return take_string!(io)
    end
    render(get_template(tn), Dict{String,Any}("widget" => w))
end

# --- MultiWidget, SplitDateTimeWidget, SelectDateWidget ----------------------------------------------------

builtin_widget(w::Union{MultiWidget,SelectDateWidget}) = w
is_hidden(w::MultiWidget) = isempty(w.widgets) ? w.hidden : all(is_hidden, w.widgets)
is_hidden(w::SelectDateWidget) = false
use_fieldset(w::Union{MultiWidget,SelectDateWidget}) = true
needs_multipart_form(w::MultiWidget) = any(needs_multipart_form, w.widgets)
widget_media(w::MultiWidget) = reduce(+, (widget_media(s) for s in w.widgets); init = w.media)

"""
    decompress(widget, value)

A MultiWidget's parts' values from one value (Django's `MultiWidget.decompress`): the widget's
`decompress` function's.
"""
function decompress(w::AbstractWidget, value)
    b = builtin_widget(w)
    b isa MultiWidget && b.decompress !== nothing || error("Subclasses must implement this method.")
    collect(Any, b.decompress(value))
end

function _get_context(b::MultiWidget, w, name, value, attrs)
    c = base_context(b, w, name, value, attrs)
    b.is_localized && foreach(s -> (builtin_widget(s).is_localized = true), b.widgets)
    value isa Union{AbstractVector,Tuple} || (value = decompress(w, value))
    final = c["widget"]["attrs"]
    itype = haskey(final, "type") ? pop!(final, "type") : nothing
    id = get(final, "id", nothing)
    subs = Any[]
    for (i, (wn, s)) in enumerate(zip(b.widgets_names, b.widgets))
        itype === nothing || (builtin_widget(s).input_type = string(itype))
        sv = i <= length(value) ? value[i] : nothing
        a = widget_truthy(id) ? (x = copy(final); x["id"] = string(id, "_", i - 1); x) : final
        push!(subs, get_context(s, name * wn, sv, a)["widget"])
    end
    c["widget"]["subwidgets"] = subs
    c
end
_id_for_label(b::MultiWidget, w, id, index...) = ""
_value_from_datadict(b::MultiWidget, w, data, files, name) =
    Any[value_from_datadict(s, data, files, name * wn) for (wn, s) in zip(b.widgets_names, b.widgets)]
_value_omitted_from_data(b::MultiWidget, w, data, files, name) =
    all(value_omitted_from_data(s, data, files, name * wn) for (wn, s) in zip(b.widgets_names, b.widgets))
_format_value(b::MultiWidget, w, v) = (v === nothing || v == "") ? nothing : v

"The parts of the active language's DATE_FORMAT in order: \"year\", \"month\", \"day\" (Django's `_parse_date_fmt`)."
function parse_date_fmt()
    fmt = get_format("DATE_FORMAT", get_language())
    out = String[]
    escaped = false
    for ch in fmt
        if escaped
            escaped = false
        elseif ch == '\\'
            escaped = true
        elseif ch in "Yy"
            push!(out, "year")
        elseif ch in "bEFMmNn"
            push!(out, "month")
        elseif ch in "dj"
            push!(out, "day")
        end
    end
    out
end

function _format_value(b::SelectDateWidget, w, v)
    y = m = d = nothing
    if v isa Union{Date,DateTime}
        y, m, d = Dates.year(v), Dates.month(v), Dates.day(v)
    elseif v isa AbstractString
        mt = match(r"^(\d{4}|0)-(\d\d?)-(\d\d?)$", v)
        if mt !== nothing
            y, m, d = ((n = parse(Int, x); n == 0 ? "" : n) for x in mt.captures)
        else
            df = strftime_dateformat(first(input_formats(:date)))
            dt = df === nothing ? nothing : tryparse(Date, v, df)
            dt === nothing || ((y, m, d) = (Dates.year(dt), Dates.month(dt), Dates.day(dt)))
        end
    end
    Dict{String,Any}("year" => y, "month" => m, "day" => d)
end
function _get_context(b::SelectDateWidget, w, name, value, attrs)
    c = base_context(b, w, name, value, attrs)
    v = c["widget"]["value"]
    parts = Dict{String,Any}()
    for (part, cs, label) in (("year", Any[i => string(i) for i in b.years], b.empty_labels[1]),
                              ("month", Any[p for p in b.month_choices], b.empty_labels[2]),
                              ("day", Any[i => i for i in 1:31], b.empty_labels[3]))
        b.is_required || pushfirst!(cs, "" => label)
        pn = name * "_" * part
        parts[part] = get_context(Select(attrs; choices = cs), pn, v[part], merge(c["widget"]["attrs"], WidgetAttrs("id" => "id_" * pn)))["widget"]
    end
    c["widget"]["subwidgets"] = Any[parts[p] for p in parse_date_fmt()]
    c
end
function _id_for_label(b::SelectDateWidget, w, id, index...)
    order = parse_date_fmt()
    isempty(order) ? string(id, "_month") : string(id, "_", first(order))
end
function _value_from_datadict(b::SelectDateWidget, w, data, files, name)
    y, m, d = (data_get(data, name * "_" * p) for p in ("year", "month", "day"))
    y == m == d == "" && return nothing
    if y !== nothing && m !== nothing && d !== nothing
        yi, mi, di = tryparse(Int, string(y)), tryparse(Int, string(m)), tryparse(Int, string(d))
        dv = yi === nothing || mi === nothing || di === nothing ? nothing :
             (1 <= mi <= 12 && 1 <= yi <= 9999 && 1 <= di <= Dates.daysinmonth(yi, mi) ? Date(yi, mi, di) : nothing)
        dv === nothing && return string(something(widget_nonempty(y), 0), "-", something(widget_nonempty(m), 0), "-", something(widget_nonempty(d), 0))
        df = strftime_dateformat(first(input_formats(:date)))
        return df === nothing ? string(dv) : Dates.format(dv, df)
    end
    data_get(data, name)
end
widget_nonempty(x) = x === nothing || x == "" ? nothing : x
_value_omitted_from_data(b::SelectDateWidget, w, data, files, name) =
    data === nothing || !any(haskey(data, name * "_" * p) for p in ("year", "month", "day"))

# --- a field rendered with a widget value (CharField(widget = EmailInput())) -------------------------------

"Whether a field's widget renders itself: a built-in widget (TextInput ...) or a custom one, not the old SelectDateWidget path or a bare MultiWidget."
renders_itself(w) = w isa AbstractWidget && !(w isa SelectDateWidget) && !(w isa MultiWidget && isempty(w.widgets))

"The choices a field gives its widget (Django's ChoiceField sets them on its widget), or `nothing` to keep the widget's."
function field_widget_choices(fld::Field)
    k = fld.kind
    if k === :fk
        return Any["" => get_blank_choice_label(); Any[target_value(fld, o) => string(o) for o in choices_queryset(fld)]]
    elseif k === :m2m
        return Any[o.id => string(o) for o in choices_queryset(fld)]
    elseif k in (:modelchoice, :modelmultichoice)
        # (each value a ModelChoiceIteratorValue with its object, for the widget's create_option, as Django's)
        return Any[c[1] => c[2] for c in model_choices(fld)]
    end
    groups = choice_groups(fld)
    groups === nothing && return nothing
    cs = Any[]
    for (g, ps) in groups
        g === nothing ? append!(cs, ps) : push!(cs, g => Any[p for p in ps])
    end
    has_blank = any(c -> c.first == "" || c.first === nothing, cs)
    auto_blank_choice(fld) && !has_blank && pushfirst!(cs, "" => get_blank_choice_label())
    cs
end

"A value as a widget takes it: a related object as its key."
widget_value(fld::Field, v::Model) = fld.kind in (:modelchoice, :modelmultichoice) ? choice_key(fld.related, v) :
                                     fld.kind === :fk ? target_value(fld, v) : v.pk
widget_value(fld::Field, v::Union{AbstractVector,Tuple,AbstractSet}) = Any[widget_value(fld, x) for x in v]
widget_value(fld::Field, v::TimeZones.ZonedDateTime) = make_naive(v)
widget_value(fld::Field, v) = v

"The attributes a field gives its widget (Django's `Field.widget_attrs`): maxlength and minlength, a number input's limits."
function field_widget_attrs(fld::Field, w)
    a = WidgetAttrs()
    b = builtin_widget(w)
    if !is_hidden(w) && fld.max_length !== nothing && fld.kind in (:char, :email, :url, :slug, :text, :password)
        a["maxlength"] = string(fld.max_length)
    end
    for v in fld.validators
        v isa MinLengthValidator && !is_hidden(w) && (a["minlength"] = string(v.limit))
        if b isa NumberInput
            v isa MinValueValidator && (a["min"] = limit_attr(v.limit))
            v isa MaxValueValidator && (a["max"] = limit_attr(v.limit))
            v isa StepValueValidator && (a["step"] = limit_attr(v.limit))
        end
    end
    if b isa NumberInput && !haskey(a, "step")
        fld.kind === :float && (a["step"] = "any")
        fld.kind === :decimal && fld.decimal_places !== nothing && (a["step"] = decimal_step(fld.decimal_places))
    end
    b isa Union{FileInput,ClearableFileInput} && fld.kind === :image && !haskey(b.attrs, "accept") && (a["accept"] = "image/*")
    extension_kind(fld.kind) && (x = kind_widget_attrs(Val(fld.kind), fld, w)) !== nothing && merge!(a, x)
    a
end

"A field's widget for this rendering: a copy with the field's choices and whether it's required."
function bound_widget(fld::Field)
    w = deepcopy(fld.widget)
    b = builtin_widget(w)
    b.is_required = !fld.blank
    if b isa ChoiceWidget && !(b isa NullBooleanSelect)
        cs = field_widget_choices(fld)
        cs === nothing || (b.choices = cs)
    end
    w
end

"The HTML of a field whose widget renders itself, with the attributes the form adds (Django's `BoundField.as_widget`)."
function self_widget_html(bf::BoundField)
    f, fld = bf.form, bf.field
    w = bound_widget(fld)
    name = html_name(f, fld)
    initial = initial_for(f, fld)
    value = if f.data !== nothing && !form_option(fld, :disabled)
        value_from_datadict(w, f.data, f.files, name)
    else
        fld.kind === :tags ? initial : widget_value(fld, initial)      # (taggit's TagWidget shows the tags themselves)
    end
    b = builtin_widget(w)
    if fld.kind === :multi && b isa MultiWidget && !(value isa Union{AbstractVector,Tuple}) && b.decompress === nothing
        value = fld.related.decompress(value)
    end
    attrs = field_widget_attrs(fld, w)
    id = html_id(f, fld)
    isempty(id) || haskey(b.attrs, "id") || (attrs["id"] = id)
    !fld.blank && f.use_required_attribute && use_required_attribute(w, initial) && (attrs["required"] = true)
    form_option(fld, :disabled) && (attrs["disabled"] = true)
    haskey(f.errors, fld.name) && !is_hidden(w) && (attrs["aria-invalid"] = "true")
    ids = haskey(b.attrs, "aria-describedby") || use_fieldset(w) ? nothing : aria_describedby(bf)
    ids === nothing || isempty(ids) || (attrs["aria-describedby"] = ids)
    # (#372) the template's attributes too ({% render_field %}, add_class, attr, the form packs), as merged_widget_attrs adds them
    for (k, v) in TEMPLATE_WIDGET_ATTRS[]
        append = startswith(k, "+")
        k = append ? k[2:end] : k
        k in FIXED_WIDGET_ATTRS && continue
        old = string(get(attrs, k, get(b.attrs, k, "")))
        attrs[k] = append && !isempty(old) ? old * " " * v : v
    end
    render(w, name, value; attrs).s
end

"Django's name for a widget value's type (`BoundField.widget_type`): its type's name, lowercase, without \"widget\" or \"input\"."
widget_type_name(w::MultiWidget) = endswith(w.template_name, "splithiddendatetime.html") ? "splithiddendatetime" :
    endswith(w.template_name, "splitdatetime.html") ? "splitdatetime" : "multi"
widget_type_name(w) = replace(lowercase(string(nameof(typeof(w)))), r"(widget|input)$" => "")
"The old widget kind a widget value stands for (for the code that asks `widget_kind`)."
function abstract_widget_kind(w)
    is_hidden(w) && return :hidden
    b = builtin_widget(w)
    b isa Textarea ? :textarea : b isa PasswordInput ? :password : b isa RadioSelect ? :radio :
        b isa CheckboxSelectMultiple ? :checkboxes : b isa SelectMultiple ? :selectmultiple : :widget
end
