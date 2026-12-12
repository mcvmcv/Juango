# The form builder (Wagtail's wagtail.contrib.forms.forms): a form page's fields (child objects of an AbstractFormField
# model) made into a Juango form. A builder makes each form field with `create_field(builder, Val(:field_type), field,
# options)`; a builder of your own adds field types, or makes the built-in ones otherwise:
#
#     struct MyFormBuilder <: AbstractFormBuilder
#         fields::Vector{Any}
#     end
#     JuangoCMS.create_field(b::MyFormBuilder, ::Val{:ipaddress}, field, options) = Juango.GenericIPAddressField(; options...)
#     JuangoCMS.create_field(b::MyFormBuilder, v::Val{:singleline}, field, options) =      # the built-in one, changed
#         (options[:max_length] = 120; Juango.CharField(; options...))
#     JuangoCMS.form_builder(::ContactPage) = MyFormBuilder

"""
A form builder (Wagtail's FormBuilder): a subtype has a field `fields` (the form fields, `Vector{Any}`) and is made with
them, `B(fields)`. `FormBuilder` is the built-in one.
"""
abstract type AbstractFormBuilder end

"Wagtail's FormBuilder: `FormBuilder(fields)`, `formfields(b)`, `get_form_class(b)`."
struct FormBuilder <: AbstractFormBuilder
    fields::Vector{Any}
end

"""
    split_by_newline_or_comma(value) -> Vector{String}

A form field's choices or default values as a list (Wagtail's `_split_by_newline_or_comma`): one per line when there's
more than one line, else separated by commas; each stripped (and of a trailing comma).
"""
function split_by_newline_or_comma(value)
    s = strip(string(something(value, "")))
    lines = split(s, r"\r\n|[\n\r\v\f\x1c\x1d\x1e\x{85}\x{2028}\x{2029}]")
    length(lines) > 1 && return String[strip(rstrip(strip(l), ',')) for l in lines]
    String[strip(x) for x in split(s, ',')]
end

"`get_formatted_field_choices(b, field)`: the field's choices, `value => label` pairs (Wagtail's)."
get_formatted_field_choices(b::AbstractFormBuilder, @nospecialize(field)) = Pair{String,String}[x => x for x in split_by_newline_or_comma(field.choices)]
"`get_formatted_field_initial(b, field)`: the field's default values, a list (Wagtail's, for checkboxes)."
get_formatted_field_initial(b::AbstractFormBuilder, @nospecialize(field)) = split_by_newline_or_comma(field.default_value)

"""
    get_field_options(b, field) -> Dict{Symbol,Any}

The options a form field is made with (Wagtail's `get_field_options`): `label`, `help_text` (escaped, unless
`WAGTAILFORMS_HELP_TEXT_ALLOW_HTML = true`), `required` and `initial` (the default value).
"""
function get_field_options(b::AbstractFormBuilder, @nospecialize(field))
    help = string(something(field.help_text, ""))
    Dict{Symbol,Any}(:label => string(field.label),
                     :help_text => SafeString(get(settings, :WAGTAILFORMS_HELP_TEXT_ALLOW_HTML, false) === true ? help : Juango.escape_html(help)),
                     :required => field.required === true, :initial => field.default_value)
end

"""
    create_field(builder, Val(field_type), field, options) -> Juango form field

The form field for a field of type `field_type` (Wagtail's `create_<type>_field` methods), made with `options`
(`get_field_options`). The built-in types are those of `FORM_FIELD_CHOICES`; another type needs a method of your
builder's (an `ArgumentError` names the ones there are).
"""
function create_field(b::AbstractFormBuilder, ::Val{T}, @nospecialize(field), options) where {T}
    types = sort!(unique!(String[string(m.sig.parameters[3].parameters[1]) for m in methods(create_field)
                                 if m.sig isa DataType && length(m.sig.parameters) >= 3 && m.sig.parameters[3] isa DataType &&
                                    m.sig.parameters[3] <: Val && !isempty(m.sig.parameters[3].parameters) &&
                                    m.sig.parameters[3].parameters[1] isa Symbol && b isa m.sig.parameters[2]]))
    throw(ArgumentError("Could not find function matching format create_<fieldname>_field for type: $T. " *
                        "Must be one of: " * join(("create_$(t)_field" for t in types), ", ")))
end
function create_field(b::AbstractFormBuilder, ::Val{:singleline}, @nospecialize(field), options)
    options[:max_length] = 255
    Juango.CharField(; options...)
end
create_field(b::AbstractFormBuilder, ::Val{:multiline}, @nospecialize(field), options) =
    (get!(options, :widget, Juango.Textarea()); Juango.CharField(; max_length = nothing, options...))
create_field(b::AbstractFormBuilder, ::Val{:date}, @nospecialize(field), options) = Juango.DateField(; options...)
create_field(b::AbstractFormBuilder, ::Val{:datetime}, @nospecialize(field), options) = Juango.DateTimeField(; options...)
# (Django's form EmailField takes 320 characters; its URLField has no limit)
create_field(b::AbstractFormBuilder, ::Val{:email}, @nospecialize(field), options) = Juango.EmailField(; max_length = 320, options...)
create_field(b::AbstractFormBuilder, ::Val{:url}, @nospecialize(field), options) = Juango.URLField(; max_length = nothing, options...)
create_field(b::AbstractFormBuilder, ::Val{:number}, @nospecialize(field), options) = Juango.DecimalField(; options...)
create_field(b::AbstractFormBuilder, ::Val{:dropdown}, @nospecialize(field), options) =
    Juango.ChoiceField(get_formatted_field_choices(b, field); options...)
create_field(b::AbstractFormBuilder, ::Val{:multiselect}, @nospecialize(field), options) =
    Juango.MultipleChoiceField(get_formatted_field_choices(b, field); options...)
create_field(b::AbstractFormBuilder, ::Val{:radio}, @nospecialize(field), options) =
    (get!(options, :widget, Juango.RadioSelect()); Juango.ChoiceField(get_formatted_field_choices(b, field); options...))
function create_field(b::AbstractFormBuilder, ::Val{:checkboxes}, @nospecialize(field), options)
    options[:initial] = get_formatted_field_initial(b, field)
    get!(options, :widget, Juango.CheckboxSelectMultiple())
    Juango.MultipleChoiceField(get_formatted_field_choices(b, field); options...)
end
create_field(b::AbstractFormBuilder, ::Val{:checkbox}, @nospecialize(field), options) = Juango.BooleanField(; options...)
create_field(b::AbstractFormBuilder, ::Val{:hidden}, @nospecialize(field), options) =
    (get!(options, :widget, Juango.HiddenInput()); Juango.CharField(; max_length = nothing, options...))

"""
    formfields(b) -> ODict{String,Field}

The form fields by name (Wagtail's `formfields`): a field not saved yet (a preview's) has no clean name, so its
`get_field_clean_name` is used.
"""
function formfields(b::AbstractFormBuilder)
    out = ODict{String,Juango.Field}()
    for field in b.fields
        options = get_field_options(b, field)
        f = create_field(b, Val(Symbol(field.field_type)), field, options)
        name = isempty(something(field.clean_name, "")) ? get_field_clean_name(field) : field.clean_name
        out[name] = f
    end
    out
end

"""
What `get_form_class` makes (Wagtail's `WagtailForm` class): `base_fields` (name => field, in order), and
`fc(data = nothing; files, page, user, initial, prefix, auto_id, ...)` makes the form (a Juango `Form` without colons
after its labels).
"""
struct FormPageFormClass
    base_fields::ODict{String,Juango.Field}
end
Base.show(io::IO, c::FormPageFormClass) = print(io, "<FormPageFormClass ", join(keys(c.base_fields), ", "), ">")
"`get_form_class(b)`: the builder's form class (Wagtail's `get_form_class`)."
get_form_class(b::AbstractFormBuilder) = FormPageFormClass(formfields(b))

function (c::FormPageFormClass)(data = nothing; files = nothing, page = nothing, user = nothing, initial = Dict{Symbol,Any}(),
                                label_suffix = "", kw...)
    form = Juango.Form(Pair{Symbol,Any}[Symbol(k) => f for (k, f) in c.base_fields]; data = data, files = files, initial = initial,
                       label_suffix = label_suffix, name = "WagtailForm", kw...)
    form.initial[:__cms_page__] = page
    form.initial[:__cms_user__] = user
    form
end
"The page a form page's form was made for (Wagtail's `form.page`)."
form_page(form) = get(form.initial, :__cms_page__, nothing)
"The user a form page's form was made for (Wagtail's `form.user`)."
form_user(form) = get(form.initial, :__cms_user__, nothing)
