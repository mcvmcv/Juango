# Form renderers (Django's django.forms.renderers, #509) ---------------------------------------------------
#
#     configure!(FORM_RENDERER = Juango.TemplatesSetting())   # your templates may replace django/forms/... ones
#     render(form; template_name = "myform.html")              # one form with a template of its own
#     Form(fields; template_name_label = "mylabel.html")       # Django's Form.template_name_label
#
# Forms, formsets, fields, labels, error lists and widgets render with Django's templates (Juango ships them,
# in templates/django/forms/). Juango renders its own copies of those templates in Julia, which is faster and
# gives the same HTML; a template that isn't Juango's copy (another name, or a project's file of the same name
# found by TemplatesSetting) is rendered with the template engine.

@doc """
    FormRenderer

What renders forms with templates (Django's `BaseRenderer`): `DjangoTemplates` (the default),
`TemplatesSetting` and `TemplateFormRenderer`. A renderer has `form_template_name`,
`formset_template_name` and `field_template_name`, and `render(renderer, template_name, context)`
renders a template (stripped, as Django's). Your own: a subtype with those three fields; it finds
templates as `TemplatesSetting` does, or by its own `get_template(renderer, name)` method.
""" FormRenderer

"""
    DjangoTemplates(; form_template_name = "django/forms/div.html",
                      formset_template_name = "django/forms/formsets/div.html",
                      field_template_name = "django/forms/field.html")

The default form renderer (Django's): Django's built-in form and widget templates always come first, so a
project can't replace them (use `TemplatesSetting` for that); other template names are found as usual.
"""
Base.@kwdef struct DjangoTemplates <: FormRenderer
    form_template_name::String = "django/forms/div.html"
    formset_template_name::String = "django/forms/formsets/div.html"
    field_template_name::String = "django/forms/field.html"
end

"""
    TemplatesSetting(; form_template_name, formset_template_name, field_template_name)

A form renderer that finds templates as the rest of the project does (`TEMPLATES`, `TEMPLATE_DIRS`, the apps'
`templates/`, then Juango's own), as Django's: a project's `django/forms/widgets/text.html`,
`django/forms/div.html`, `django/forms/field.html`, `django/forms/label.html` or
`django/forms/errors/list/ul.html` replaces Juango's for every form.
"""
Base.@kwdef struct TemplatesSetting <: FormRenderer
    form_template_name::String = "django/forms/div.html"
    formset_template_name::String = "django/forms/formsets/div.html"
    field_template_name::String = "django/forms/field.html"
end

form_template_name(r) = r.form_template_name
formset_template_name(r) = r.formset_template_name
field_template_name(r) = r.field_template_name

const DEFAULT_FORM_RENDERER = DjangoTemplates()
"Django's built-in form templates' engine: Juango's own templates first, then the apps' (DjangoTemplates' engine)."
const DJANGO_FORMS_ENGINE = JuangoTemplates(dirs = [BUILTIN_TEMPLATE_DIR])
const BUILTIN_TEMPLATE_PREFIX = normpath(BUILTIN_TEMPLATE_DIR) * "/"

"""
    get_default_renderer() -> FormRenderer

The `FORM_RENDERER` setting's renderer (Django's `get_default_renderer`): a renderer, a renderer type, or
Django's dotted names (`"django.forms.renderers.TemplatesSetting"`); `DjangoTemplates()` when it isn't set.
"""
function get_default_renderer()
    r = get(settings, :FORM_RENDERER, nothing)
    r === nothing && return DEFAULT_FORM_RENDERER
    r isa Type && return r()
    if r isa AbstractString
        n = last(split(r, '.'))
        n == "DjangoTemplates" && return DjangoTemplates()
        n == "TemplatesSetting" && return TemplatesSetting()
        throw(ArgumentError("FORM_RENDERER: unknown renderer \"$r\""))
    end
    r
end

"The renderer the form being rendered uses (its own, else FORM_RENDERER's): what its widgets render with."
const FORM_RENDERER_IN_USE = Base.ScopedValues.ScopedValue{Any}(nothing)
current_form_renderer() = (r = FORM_RENDERER_IN_USE[]; r === nothing ? get_default_renderer() : r)
"Run `f` with renderer `r` for the widgets rendered inside (nothing: as they are)."
with_form_renderer(f, r) = r === nothing ? f() : Base.ScopedValues.with(f, FORM_RENDERER_IN_USE => r)

"A form's renderer: its own, else FORM_RENDERER's (Django's `form.renderer`)."
form_renderer(f::Form) = f.renderer === nothing ? get_default_renderer() : f.renderer

"""
    get_template(renderer, name)

The template a form renderer renders as `name` (Django's `renderer.get_template`).
"""
function get_template(r::DjangoTemplates, name::AbstractString)
    occursin('#', name) && return get_template(name)
    p = find_template(name, [BUILTIN_TEMPLATE_DIR]; throw_missing = false)
    # (Juango's own form templates through their engine, so their {% include %}s find Juango's too; other names as usual)
    p === nothing ? get_template(name) : EngineTemplate(DJANGO_FORMS_ENGINE, template_file(DJANGO_FORMS_ENGINE, name, p))
end
get_template(r::FormRenderer, name::AbstractString) = get_template(name)

"""
    render(renderer, template_name, context = Dict(); request = nothing) -> String

A template rendered by a form renderer, stripped of surrounding whitespace (Django's `renderer.render`).
"""
render(r::FormRenderer, template_name::AbstractString, context = Dict{String,Any}(); request = nothing) =
    String(strip(string(render(get_template(r, template_name), to_context_dict(context); request = request))))

"""
The project's template `name` that replaces Juango's copy of Django's (`nothing`: there's none, Juango renders
its copy in Julia): never with `DjangoTemplates`, whose built-in templates come first, as Django's.
"""
renderer_override(r::DjangoTemplates, name) = nothing
function renderer_override(r, name)
    t = try
        get_template(r, name)
    catch e
        e isa TemplateDoesNotExist || rethrow()
        return nothing            # (no engine has Juango's templates: Juango's copy, rendered in Julia)
    end
    tt = t isa EngineTemplate ? t.template : t
    tt isa Template && tt.origin !== nothing && startswith(tt.origin, BUILTIN_TEMPLATE_PREFIX) ? nothing : t
end
render_override(t, context) = String(strip(string(render(t, context))))

# --- forms ------------------------------------------------------------------------------------------------

const FORM_TEMPLATE_DEFAULTS = Dict(:div => "django/forms/div.html", :p => "django/forms/p.html",
                                    :table => "django/forms/table.html", :ul => "django/forms/ul.html")
const BUILTIN_FORM_LAYOUTS = Dict{String,Function}("django/forms/div.html" => builtin_as_div, "django/forms/p.html" => builtin_as_p,
                                                   "django/forms/table.html" => builtin_as_table, "django/forms/ul.html" => builtin_as_ul)

"""
    get_context(form) -> Dict

What a form's template gets (Django's `Form.get_context`): `form`, `fields` (each visible field with its
errors: `{% for field, errors in fields %}`), `hidden_fields` and `errors` (the non-field errors and the
hidden fields' errors).
"""
function get_context(f::Form)
    ensure_validated(f)
    top = form_error_list(f, :__all__; error_class = "nonfield")
    fields, hidden = Any[], BoundField[]
    for bf in f
        if is_hidden_field(bf.field)
            for e in get(f.errors, bf.field.name, String[])
                push!(top, interpolate(gettext("(Hidden field %(name)s) %(error)s"), Dict("name" => string(bf.field.name), "error" => e)))
            end
            push!(hidden, bf)
        else
            id = html_id(f, bf.field)
            push!(fields, (bf, form_error_list(f, bf.field.name; id = isempty(id) ? nothing : id * "_error")))
        end
    end
    Dict{String,Any}("form" => f, "fields" => fields, "hidden_fields" => hidden, "errors" => top)
end

"A form rendered with template `tn`: Juango's own layout for Django's templates, else through the renderer."
function render_form_template(f::Form, r, tn::AbstractString, context = nothing)
    with_form_renderer(f.renderer === nothing ? nothing : r) do
        fast = get(BUILTIN_FORM_LAYOUTS, tn, nothing)
        context === nothing && fast !== nothing && renderer_override(r, tn) === nothing && return fast(f)
        # (TemplateFormRenderer's templates have their own context)
        context === nothing && (startswith(tn, "juango/forms/") || (r isa TemplateFormRenderer && tn == r.form_template)) &&
            return render_form(f; template = tn)
        SafeString(render(r, tn, context === nothing ? get_context(f) : context))
    end
end
form_layout(f::Form, k::Symbol) = render_form_template(f, form_renderer(f), get(f.template_names, k, FORM_TEMPLATE_DEFAULTS[k]))

"""
    render(form; template_name = nothing, context = nothing, renderer = nothing) -> SafeString

The form as HTML (Django's `Form.render`, what `{{ form }}` shows): with `template_name` (default the
form's `template_name`, else the renderer's `form_template_name`), `context` in place of
`get_context(form)`, and `renderer` in place of the form's.
"""
function render(f::Form; template_name = nothing, context = nothing, renderer = nothing)
    r = renderer === nothing ? form_renderer(f) : renderer
    tn = template_name !== nothing ? string(template_name) : get(f.template_names, :template_name, form_template_name(r))
    renderer === nothing ? render_form_template(f, r, tn, context) : with_form_renderer(() -> render_form_template(f, r, tn, context), r)
end

# --- fields and labels ------------------------------------------------------------------------------------

"""
    render(bound_field; template_name = nothing, context = nothing, renderer = nothing) -> SafeString

The field's label, help text, errors and widget (Django's `BoundField.render`, `as_field_group`): with
`template_name`, else the field's `template_name`, else the renderer's `field_template_name`
(`django/forms/field.html`).
"""
function render(bf::BoundField; template_name = nothing, context = nothing, renderer = nothing)
    r = renderer === nothing ? form_renderer(bf.form) : renderer
    tn = template_name !== nothing ? string(template_name) : something(bf.field.template_name, field_template_name(r))
    with_form_renderer(bf.form.renderer === nothing && renderer === nothing ? nothing : r) do
        if context === nothing && tn == "django/forms/field.html" && renderer_override(r, tn) === nothing
            return SafeString(field_group_html(bf))
        end
        SafeString(render(r, tn, context === nothing ? Dict{String,Any}("field" => bf) : context))
    end
end

"""
A label through a template (Django's `label_tag` renders `form.template_name_label`): the form's own, or a
project's `django/forms/label.html` (TemplatesSetting); `nothing` when Juango's copy is the one.
"""
function label_template(f::Form)
    r = form_renderer(f)
    tn = get(f.template_names, :label, nothing)
    tn === nothing || return get_template(r, tn)
    renderer_override(r, "django/forms/label.html")
end

# --- error lists ------------------------------------------------------------------------------------------

"A project's error list template (TemplatesSetting): `django/forms/errors/list/default.html` or `ul.html`."
function error_list_template()
    r = current_form_renderer()
    r isa DjangoTemplates && return nothing
    something(renderer_override(r, "django/forms/errors/list/default.html"), Some(renderer_override(r, "django/forms/errors/list/ul.html")))
end
error_list_class(e::ErrorList) = e.error_class === nothing ? "errorlist" : "errorlist " * e.error_class

# --- formsets ---------------------------------------------------------------------------------------------

const FORMSET_TEMPLATE_DEFAULTS = Dict(:div => "django/forms/formsets/div.html", :p => "django/forms/formsets/p.html",
                                       :table => "django/forms/formsets/table.html", :ul => "django/forms/formsets/ul.html")
const BUILTIN_FORMSET_LAYOUTS = Dict{String,Function}("django/forms/formsets/div.html" => builtin_as_div,
                                                      "django/forms/formsets/p.html" => builtin_as_p,
                                                      "django/forms/formsets/table.html" => builtin_as_table,
                                                      "django/forms/formsets/ul.html" => builtin_as_ul)
"A formset's renderer: its own, else FORM_RENDERER's."
form_renderer(fs::FormSet) = fs.renderer === nothing ? get_default_renderer() : fs.renderer
"What a formset's template gets (Django's `BaseFormSet.get_context`): `formset`."
get_context(fs::FormSet) = Dict{String,Any}("formset" => fs)

function render_formset_template(fs::FormSet, r, tn::AbstractString, context = nothing)
    with_form_renderer(fs.renderer === nothing ? nothing : r) do
        fast = get(BUILTIN_FORMSET_LAYOUTS, tn, nothing)
        context === nothing && fast !== nothing && renderer_override(r, tn) === nothing && return fast(fs)
        SafeString(render(r, tn, context === nothing ? get_context(fs) : context))
    end
end
formset_layout(fs::FormSet, k::Symbol) = render_formset_template(fs, form_renderer(fs), get(fs.template_names, k, FORMSET_TEMPLATE_DEFAULTS[k]))

"""
    render(formset; template_name = nothing, context = nothing, renderer = nothing) -> SafeString

The formset as HTML (Django's `BaseFormSet.render`, what `{{ formset }}` shows): with `template_name` (default
the formset's, else the renderer's `formset_template_name`).
"""
function render(fs::FormSet; template_name = nothing, context = nothing, renderer = nothing)
    r = renderer === nothing ? form_renderer(fs) : renderer
    tn = template_name !== nothing ? string(template_name) : get(fs.template_names, :template_name, formset_template_name(r))
    renderer === nothing ? render_formset_template(fs, r, tn, context) : with_form_renderer(() -> render_formset_template(fs, r, tn, context), r)
end

# --- widgets ----------------------------------------------------------------------------------------------

"Django's widget for a field with one of Juango's widget kinds, by its `widget_type`: what a project's widget template gets."
const LEGACY_WIDGET_TYPES = Dict{String,Any}("text" => TextInput, "email" => EmailInput, "number" => NumberInput, "url" => URLInput,
    "password" => PasswordInput, "hidden" => HiddenInput, "textarea" => Textarea, "checkbox" => CheckboxInput, "select" => Select,
    "selectmultiple" => SelectMultiple, "radioselect" => RadioSelect, "checkboxselectmultiple" => CheckboxSelectMultiple,
    "date" => DateInput, "datetime" => DateTimeInput, "time" => TimeInput, "clearablefile" => ClearableFileInput,
    "search" => SearchInput, "tel" => TelInput, "color" => ColorInput)

"""
A field with one of Juango's widget kinds as Django's widget, when the renderer finds a project's template for
that widget (TemplatesSetting): `nothing` otherwise (the usual Julia rendering).
"""
function legacy_override_widget(fld::Field, r)
    r isa DjangoTemplates && return nothing
    fld.widget isa Widget || fld.widget isa Symbol || fld.widget === nothing || return nothing
    T = get(LEGACY_WIDGET_TYPES, widget_type(fld), nothing)
    T === nothing && return nothing
    attrs = fld.widget isa Widget ? copy(fld.widget.attrs) : Dict{String,Any}()
    w = T(attrs)
    b = builtin_widget(w)
    names = b isa ChoiceWidget ? [b.template_name, b.option_template_name] : [b.template_name]
    any(n -> renderer_override(r, n) !== nothing, names) || return nothing
    # (Juango's date, time and datetime inputs are the browser's own pickers)
    b isa Union{DateInput,DateTimeInput,TimeInput} && (b.input_type = input_type(fld))
    w
end
