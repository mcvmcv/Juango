# Form pages (Wagtail's wagtail.contrib.forms models and utils): pages whose editors build a form out of fields (child
# objects of an `AbstractFormField` model), and the submissions people send with it.
#
#     @model struct FormField <: AbstractFormField
#         page = ParentalKey(:ContactPage; related_name = :form_fields, on_delete = :CASCADE)
#     end
#     @model struct ContactPage <: AbstractEmailForm          # a page type: a multi-table child of Page
#         intro = RichTextField(blank = true)
#         Meta(template = "contact/contact_page.html")        # the landing page: "contact/contact_page_landing.html"
#     end
#     JuangoCMS.content_panels(::Type{ContactPage}) = [TitleFieldPanel(:title), InlinePanel(:form_fields; label = "form field"),
#                                                      FieldPanel(:to_address), FieldPanel(:from_address), FieldPanel(:subject),
#                                                      FormSubmissionsPanel()]
#
# A form page's `serve` shows the form (`form` in its context) and, when it's sent and valid, saves a submission and shows
# its landing page (`form_submission` in the context). Each step is a function of the page type you can give your own
# method (Wagtail's FormMixin methods): `get_form_fields`, `get_data_fields`, `form_builder`, `get_form_class`,
# `get_form`, `get_submission_class`, `process_form_submission`, `render_landing_page`, `get_landing_page_template`.

# --- names ---------------------------------------------------------------------------------------------------------

"Python's `str.isalnum` or `_`, whitespace or `-`: what Django's slugify keeps (its `[^\\w\\s-]`)."
slug_char(c::Char) = isletter(c) || isnumeric(c) || c == '_' || isspace(c) || c == '-'

"""
    cautious_slugify(value) -> String

Django's `slugify`, but a letter that has no ASCII form (once accents are taken off) is kept as its code, `u0421`,
instead of dropped (Wagtail's `cautious_slugify`): `"Спорт!"` -> `"u0421u043fu043eu0440u0442"`.
"""
function cautious_slugify(value)
    s = Base.Unicode.normalize(string(value), :NFKD)
    io = IOBuffer()
    for c in s
        slug_char(c) || continue                     # (accents and punctuation go, as slugify's regex)
        if isascii(c)
            print(io, c)
        else                                         # (Python's "backslashreplace"; slugify drops the backslash)
            u = UInt32(c)
            print(io, u < 0x100 ? "x" * string(u; base = 16, pad = 2) : u < 0x10000 ? "u" * string(u; base = 16, pad = 4) :
                                  "U" * string(u; base = 16, pad = 8))
        end
    end
    slugify(String(take!(io)))
end

"""
    safe_snake_case(value) -> String

`cautious_slugify` with underscores for hyphens (Wagtail's `safe_snake_case`): safe as an HTML name, a template variable
and a JSON key. `"Your favourite Python IDEs"` -> `"your_favourite_python_ides"`.
"""
safe_snake_case(value) = replace(cautious_slugify(value), '-' => '_')

# --- the form fields ---------------------------------------------------------------------------------------------------

"The field types a form field can have (Wagtail's FORM_FIELD_CHOICES): value => label."
const FORM_FIELD_CHOICES = Pair{String,String}[
    "singleline" => "Single line text", "multiline" => "Multi-line text", "email" => "Email", "number" => "Number",
    "url" => "URL", "checkbox" => "Checkbox", "checkboxes" => "Checkboxes", "dropdown" => "Drop down",
    "multiselect" => "Multiple select", "radio" => "Radio buttons", "date" => "Date", "datetime" => "Date/time",
    "hidden" => "Hidden field"]

"""
    @abstract_model struct AbstractFormField <: Orderable

A field of a form page's form (Wagtail's AbstractFormField): its `label`, `field_type` (one of `FORM_FIELD_CHOICES`),
whether it's `required`, its `choices` and `default_value` (separated by new lines, or else commas) and `help_text`.
`clean_name` is the name its value is stored under: made from the label (`get_field_clean_name`) when the field is
first saved, and kept when the label changes, so earlier submissions still match. A concrete model adds the page:

    @model struct FormField <: AbstractFormField
        page = ParentalKey(:FormPage; related_name = :form_fields, on_delete = :CASCADE)
    end
"""
@abstract_model struct AbstractFormField <: Orderable
    clean_name = CharField(max_length = 255, blank = true, default = "", verbose_name = "name",
                           help_text = "Safe name of the form field, the label converted to ascii_snake_case")
    label = CharField(max_length = 255, verbose_name = "label", help_text = "The label of the form field")
    field_type = CharField(max_length = 16, choices = FORM_FIELD_CHOICES, verbose_name = "field type")
    required = BooleanField(default = true, verbose_name = "required")
    choices = TextField(blank = true, verbose_name = "choices",
                        help_text = "Comma or new line separated list of choices. Only applicable in checkboxes, radio and dropdown.")
    default_value = TextField(blank = true, verbose_name = "default value",
                              help_text = "Default value. Comma or new line separated values supported for checkboxes.")
    help_text = CharField(max_length = 255, blank = true, verbose_name = "help text")
end

"""
    get_field_clean_name(label) -> String
    get_field_clean_name(field::AbstractFormField) -> String

The name a form field's value goes by (Wagtail's): its label in `safe_snake_case`. Give your field model its own method
for other names (it's used for new fields, previews and the check for duplicate names).
"""
get_field_clean_name(label::AbstractString) = safe_snake_case(label)
get_field_clean_name(@nospecialize(field::AbstractFormField)) = get_field_clean_name(field.label)

"The model panels of a form field (Wagtail's AbstractFormField.panels): the field type is needed to save a draft too."
form_field_panels() = Panel[FieldPanel(:label), FieldPanel(:help_text), FieldPanel(:required),
                            FieldPanel(:field_type; classname = "formbuilder-type", required_on_save = true),
                            FieldPanel(:choices; classname = "formbuilder-choices"), FieldPanel(:default_value; classname = "formbuilder-default")]
model_panels(@nospecialize(T::Type{<:AbstractFormField})) = form_field_panels()

# (a field saved without a clean name gets one: Wagtail's AbstractFormField.save)
function form_field_pre_save(sender; instance = nothing, kw...)
    instance isa AbstractFormField || return nothing
    isempty(something(instance.clean_name, "")) && (instance.clean_name = get_field_clean_name(instance))
    nothing
end

# --- submissions -------------------------------------------------------------------------------------------------------

"""
    @abstract_model struct AbstractFormSubmission

A form's submission (Wagtail's AbstractFormSubmission): the `page`, the `form_data` (JSON: the form's cleaned values by
field name) and the `submit_time`. Make your own submission model from it (for a reference to the user who sent it, say)
and return it from your page type's `get_submission_class`.
"""
@abstract_model struct AbstractFormSubmission
    form_data = JSONField()
    page = ForeignKey(Page; on_delete = :CASCADE)
    submit_time = DateTimeField(auto_now_add = true, verbose_name = "submit time")
    Meta(verbose_name = "form submission", verbose_name_plural = "form submissions")
end

"""
    get_data(submission) -> Dict

The submission's values by name, with its `submit_time` (Wagtail's `get_data`); give your submission model its own method to
add values (`merge(default_get_data(s), Dict("useremail" => s.user.email))`). Templates have it as `submission.get_data`.
"""
get_data(@nospecialize(s::AbstractFormSubmission)) = default_get_data(s)
"What `get_data` gives by default: the form's data and the submit time."
function default_get_data(@nospecialize(s::AbstractFormSubmission))
    d = ODict{String,Any}()
    data = s.form_data
    data isa AbstractDict && for (k, v) in data
        d[string(k)] = v
    end
    d["submit_time"] = s.submit_time
    d
end
Juango.tattr(@nospecialize(s::AbstractFormSubmission), ::Val{:get_data}) = get_data(s)

"A form's submission (Wagtail's FormSubmission), in the \"cmsforms\" app."
@model struct FormSubmission <: AbstractFormSubmission
    Meta(table = "cmsforms_formsubmission", app_label = "cmsforms")
end
Base.show(io::IO, s::FormSubmission) = print(io, s.form_data)

"""
The form data as JSON keeps it (Django's DjangoJSONEncoder): decimals as text, dates and times in ISO 8601, lists as lists.
"""
form_json_value(v::Juango.Decimal) = string(v)
form_json_value(v::Union{Date,DateTime,Time,Juango.TimeZones.ZonedDateTime}) = string(v)
form_json_value(v::AbstractVector) = Any[form_json_value(x) for x in v]
form_json_value(v) = v
form_data_json(cleaned) = Dict{String,Any}(string(k) => form_json_value(v) for (k, v) in cleaned if k !== :__all__)

# --- form pages ----------------------------------------------------------------------------------------------------------

"""
    @abstract_model struct AbstractForm <: Page

A form page (Wagtail's AbstractForm, FormMixin's page): declare a page type `<: AbstractForm`, and a form field model
whose ParentalKey's `related_name` is `:form_fields` (else give the page type a `get_form_fields` method).
"""
@abstract_model struct AbstractForm <: Page
end

"Comma-separated email addresses, each valid (Wagtail's `validate_to_address`)."
function validate_to_address(value)
    for a in split(string(value), ',')
        err = Juango.validate_email(strip(a))     # (a validator gives its message, or nothing)
        err === nothing || return err
    end
    nothing
end

"""
    @abstract_model struct AbstractEmailForm <: AbstractForm

A form page that emails its submissions (Wagtail's AbstractEmailForm, with EmailFormMixin): `to_address` (addresses,
separated by commas: none, no email), `from_address` and `subject`.
"""
@abstract_model struct AbstractEmailForm <: AbstractForm
    to_address = CharField(max_length = 255, blank = true, verbose_name = "to address", validators = Any[validate_to_address],
                           help_text = "Optional - form submissions will be emailed to these addresses. Separate multiple addresses by comma.")
    from_address = EmailField(max_length = 255, blank = true, verbose_name = "from address")
    subject = CharField(max_length = 255, blank = true, verbose_name = "subject")
end

"Whether `T` is a form page type (Wagtail's `issubclass(model, FormMixin)`)."
is_form_page_model(@nospecialize(T)) = T isa Type && T <: AbstractForm

"""
    get_form_fields(page) -> vector of form fields

The page's form fields (Wagtail's `get_form_fields`): its `form_fields` relation, in order (the children in memory, for a
preview). Give your page type its own method when the relation has another name.
"""
get_form_fields(@nospecialize(page::AbstractForm)) = collect(getproperty(page, :form_fields))

"""
    get_data_fields(page) -> Vector{Tuple{String,String}}

The submissions' columns, `(name, label)` (Wagtail's `get_data_fields`): the submit time, then the form fields'.
"""
get_data_fields(@nospecialize(page::AbstractForm)) = default_get_data_fields(page)
"What `get_data_fields` gives by default."
default_get_data_fields(@nospecialize(page::AbstractForm)) =
    Tuple{String,String}[("submit_time", gettext("Submission date")); Tuple{String,String}[(f.clean_name, f.label) for f in get_form_fields(page)]]

"`form_builder(page)`: the form builder type the page makes its form with (Wagtail's `form_builder`): `FormBuilder`."
form_builder(@nospecialize(page::AbstractForm)) = FormBuilder

"`get_form_class(page)`: the class of the page's form, from its builder and form fields (Wagtail's `get_form_class`)."
get_form_class(@nospecialize(page::AbstractForm)) = get_form_class(form_builder(page)(collect(Any, get_form_fields(page))))

"`get_form_parameters(page)`: keyword arguments every form of the page is made with (Wagtail's; none by default)."
get_form_parameters(@nospecialize(page::AbstractForm)) = Dict{Symbol,Any}()

"""
    get_form(page, data = nothing; files = nothing, page = nothing, user = nothing, kw...) -> Form

The page's form (Wagtail's `get_form`), bound to `data` when it's given; `page` and `user` are kept with it
(`form_page(form)`, `form_user(form)`).
"""
function get_form(@nospecialize(fp::AbstractForm), data = nothing; kw...)
    params = get_form_parameters(fp)
    for (k, v) in kw
        params[k] = v
    end
    get_form_class(fp)(data; params...)
end

"""
    get_landing_page_template(page, req = nothing) -> String

The template of the landing page shown after a submission (Wagtail's): `Meta(landing_page_template = ...)`, else the
page's template with `_landing` before its extension ("tests/form_page.html" -> "tests/form_page_landing.html").
"""
function get_landing_page_template(@nospecialize(page::AbstractForm), req = nothing)
    t = page_option(typeof(page), :landing_page_template, nothing)
    t === nothing || return string(t)
    name, ext = splitext(page_template(page))
    name * "_landing" * ext
end

"`get_submission_class(page)`: the model of the page's submissions (Wagtail's): `FormSubmission` by default."
get_submission_class(@nospecialize(page::AbstractForm)) = FormSubmission

"`get_submissions(page)`: the page's submissions, a queryset (Wagtail's `get_submissions`)."
get_submissions(@nospecialize(page::AbstractForm)) = filter(objects(get_submission_class(page)); page_id = page.id)

"""
    process_form_submission(page, form) -> submission

Save a valid form's submission (Wagtail's `process_form_submission`), and for an `AbstractEmailForm` with a `to_address`,
email it (`send_form_mail`). Give your page type its own method for more (save the user, say); it must return the
submission.
"""
process_form_submission(@nospecialize(page::AbstractForm), form) = default_process_form_submission(page, form)
function process_form_submission(@nospecialize(page::AbstractEmailForm), form)
    s = default_process_form_submission(page, form)
    isempty(strip(something(page.to_address, ""))) || send_form_mail(page, form)
    s
end
"What FormMixin's `process_form_submission` does: create the submission with the form's cleaned data."
default_process_form_submission(@nospecialize(page::AbstractForm), form) =
    create(get_submission_class(page); form_data = form_data_json(form.cleaned_data), page_id = page.id)

"""
    render_landing_page(page, req, form_submission = nothing; kw...) -> response

The response after a valid submission (Wagtail's `render_landing_page`): the landing template with the page's context and
`form_submission`. Give your page type its own method to respond otherwise (a redirect, say).
"""
render_landing_page(@nospecialize(page::AbstractForm), req, form_submission = nothing; kw...) =
    default_render_landing_page(page, req, form_submission; kw...)
"What `render_landing_page` does by default."
function default_render_landing_page(@nospecialize(page::AbstractForm), req, form_submission = nothing; kw...)
    ctx = get_context(page, req)
    ctx["form_submission"] = form_submission
    TemplateResponse(req, get_landing_page_template(page, req), ctx)
end

"""
    form_serve(page, req, args...; kw...)

FormMixin's `serve`, a form page's by default: a POST with a valid form saves it (`process_form_submission`) and shows the
landing page; otherwise the page shows with its `form` (bound to the POST, with its errors).
"""
function form_serve(@nospecialize(page::AbstractForm), req, args...; kw...)
    if req.method == "POST"
        form = get_form(page, req.POST; files = req.FILES, page = page, user = req.user)
        if Juango.is_valid(form)
            s = process_form_submission(page, form)
            return render_landing_page(page, req, s, args...; kw...)
        end
    else
        form = get_form(page; page = page, user = req.user)
    end
    ctx = get_context(page, req)
    ctx["form"] = form
    TemplateResponse(req, page_template(page, req), ctx)
end
serve(@nospecialize(page::AbstractForm), req, args...; kw...) = form_serve(page, req, args...; kw...)

# (a form page's preview modes: `preview_modes` is mixins.jl's)
preview_modes(@nospecialize(page::AbstractForm)) = Tuple{String,String}[("form", gettext("Form")), ("landing", gettext("Landing page"))]

"A form page's preview (Wagtail's FormMixin.serve_preview): \"landing\" shows the landing page, any other mode the form."
function serve_preview(@nospecialize(page::AbstractForm), req, mode)
    req.meta[:cms_is_preview] = true
    mode == "landing" && return render_landing_page(page, req)
    serve(page, req)
end

# --- email ---------------------------------------------------------------------------------------------------------------

"""
    admin_send_mail(subject, message, recipient_list, from_email = nothing; html_message = nothing, kw...) -> Int

Wagtail's admin `send_mail`: from `from_email`, else `WAGTAILADMIN_NOTIFICATION_FROM_EMAIL`, else `DEFAULT_FROM_EMAIL`,
with an `Auto-Submitted: auto-generated` header. Returns the number of messages sent (0 with no recipients).
"""
function admin_send_mail(subject, message, recipient_list, from_email = nothing; html_message = nothing, cc = String[],
                         bcc = String[], reply_to = String[], fail_silently::Bool = false, connection = nothing)
    if from_email === nothing || isempty(from_email)
        from_email = something(get(settings, :WAGTAILADMIN_NOTIFICATION_FROM_EMAIL, nothing), get(settings, :DEFAULT_FROM_EMAIL, nothing),
                               "webmaster@localhost")
    end
    m = Juango.EmailMessage(subject, message; from_email = from_email, to = collect(String, recipient_list), cc = cc, bcc = bcc,
                            reply_to = reply_to, headers = Dict("Auto-Submitted" => "auto-generated"))
    html_message === nothing || Juango.attach_alternative!(m, html_message, "text/html")
    isempty(m.to) && isempty(m.cc) && isempty(m.bcc) && return 0
    Juango.send!(m; fail_silently = fail_silently, connection = connection)
end

"""
    send_form_mail(page, form)

Email a valid form's values to the page's `to_address` (EmailFormMixin's `send_mail`), from its `from_address`, with its
`subject`; the body is `render_email(page, form)`.
"""
send_form_mail(@nospecialize(page::AbstractEmailForm), form) =
    admin_send_mail(page.subject, render_email(page, form), [String(strip(a)) for a in split(page.to_address, ',')], page.from_address)

"""
    render_email(page, form) -> String

The email's body (EmailFormMixin's `render_email`): a line \"label: value\" for each field of the form, in order; lists
joined with commas, dates and times in the `SHORT_DATE_FORMAT` and `SHORT_DATETIME_FORMAT`.
"""
function render_email(@nospecialize(page::AbstractForm), form)
    lines = String[]
    cd = form.cleaned_data
    for fld in form.fields
        haskey(cd, fld.name) || continue
        v = cd[fld.name]
        v isa AbstractVector && (v = join(string.(v), ", "))
        if v isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
            v = Juango.format_date(v, Juango.get_format("SHORT_DATETIME_FORMAT", Juango.get_language()))
        elseif v isa Date
            v = Juango.format_date(v, Juango.get_format("SHORT_DATE_FORMAT", Juango.get_language()))
        end
        push!(lines, string(Juango.label(fld), ": ", v === nothing ? "None" : v))
    end
    join(lines, "\n")
end

# --- which forms a user sees (Wagtail's contrib.forms utils) ---------------------------------------------------------------

"`get_form_types()`: the content types of the form page types (Wagtail's `get_form_types`)."
get_form_types() = Any[get_for_model(T) for T in page_models() if is_form_page_model(T)]

"""
    get_forms_for_user(user) -> QuerySet of pages

The form pages whose submissions `user` may see (Wagtail's `get_forms_for_user`): those they may change, narrowed by the
`filter_form_submissions_for_user` hooks (`(user, queryset) -> queryset`).
"""
function get_forms_for_user(user)
    qs = pages_user_has_any_permission_for(user, ["change"])
    qs = filter(qs; content_type_id__in = Int[ct.id for ct in get_form_types()])
    for f in get_hooks("filter_form_submissions_for_user")
        qs = f(user, qs)
    end
    qs
end
