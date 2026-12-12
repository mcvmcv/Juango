# What the forms' test files share (cms_forms.jl, cms_forms_views.jl, cms_forms_admin.jl): Wagtail's form test models
# (wagtail/test/testapp/models.py, its views.py's CustomSubmissionsListView, demosite's FormPage), the methods and panels
# of the fixture's form pages (cms_setup.jl's FormPage and FormPageWithCustomSubmission), the "cmsforms" app's table
# (after testing its migration), the form rows of Wagtail's test fixture, and the helpers of
# wagtail/contrib/forms/tests/utils.py (all named fp_: test files share one process). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- the fixture's form pages (Wagtail's FormPage and FormPageWithCustomSubmission) ----------------------------------

JuangoCMS.get_context(p::CT.FormPage, req, args...; kw...) = (ctx = default_context(p, req); ctx["greeting"] = "hello world"; ctx)
JuangoCMS.content_panels(::Type{CT.FormPage}) = Panel[
    TitleFieldPanel(:title; classname = "title"), InlinePanel(:form_fields; label = "form field"),
    MultiFieldPanel([FieldPanel(:to_address), FieldPanel(:from_address), FieldPanel(:subject)]; heading = "Email"),
    FormSubmissionsPanel()]

JuangoCMS.get_context(p::CT.FormPageWithCustomSubmission, req, args...; kw...) =
    (ctx = default_context(p, req); ctx["greeting"] = "hello world"; ctx)
JuangoCMS.get_form_fields(p::CT.FormPageWithCustomSubmission) = collect(p.custom_form_fields)
JuangoCMS.get_data_fields(p::CT.FormPageWithCustomSubmission) = vcat([("useremail", "User email")], default_get_data_fields(p))
JuangoCMS.get_submission_class(p::CT.FormPageWithCustomSubmission) = CT.CustomFormPageSubmission
function JuangoCMS.process_form_submission(p::CT.FormPageWithCustomSubmission, form)
    s = create(get_submission_class(p); form_data = JuangoCMS.form_data_json(form.cleaned_data), page_id = p.id, user = form_user(form))
    if !isempty(p.to_address)
        addresses = [String(strip(x)) for x in split(p.to_address, ',')]
        content = join([Juango.label(f) * ": " * string(something(get(form.data, string(f.name), nothing), "None")) for f in form.fields], "\n")
        admin_send_mail(p.subject, content, addresses, p.from_address)
    end
    s
end
function JuangoCMS.serve(p::CT.FormPageWithCustomSubmission, req, args...; kw...)
    if exists(filter(get_submissions(p); user_id = req.user.id))
        return Juango.TemplateResponse(req, JuangoCMS.page_template(p, req), get_context(p, req))
    end
    form_serve(p, req, args...; kw...)
end
# (Wagtail's base_form_class = FormPageWithCustomSubmissionForm: a from address at example.com is refused)
function JuangoCMS.page_form_clean(::Type{CT.FormPageWithCustomSubmission}, form)
    form_page_form_clean(CT.FormPageWithCustomSubmission, form)
    pf = JuangoCMS.plain_form(form)
    a = get(pf.cleaned_data, :from_address, nothing)
    a !== nothing && occursin("example.com", a) && Juango.add_error!(pf, nothing, "Email cannot be from example.com")
    nothing
end
JuangoCMS.content_panels(::Type{CT.FormPageWithCustomSubmission}) = Panel[
    TitleFieldPanel(:title; classname = "title"), FieldPanel(:intro), InlinePanel(:custom_form_fields; label = "form field"),
    FieldPanel(:thank_you_text),
    MultiFieldPanel([FieldPanel(:to_address), FieldPanel(:from_address), FieldPanel(:subject)]; heading = "Email")]
JuangoCMS.get_data(s::CT.CustomFormPageSubmission) = (d = default_get_data(s); d["useremail"] = s.user.email; d)

# --- the other test models ------------------------------------------------------------------------------------------

module FpTests
using Juango, JuangoCMS
import ..CT

# (a FormPage with a non-HTML template: Wagtail's JadeFormPage)
@model struct JadeFormPage <: AbstractEmailForm
    Meta(app_label = "cmstests", table = "cmstests_jadeformpage", template = "tests/form_page.jade")
end
@model struct JadeFormField <: AbstractFormField
    page = ParentalKey(JadeFormPage; related_name = :form_fields, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_jadeformfield")
end

# (a form page that redirects to another page)
@model struct FormPageWithRedirect <: AbstractEmailForm
    thank_you_redirect_page = ForeignKey(Page; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_formpagewithredirect", template = "tests/form_page_with_redirect.html")
end
@model struct RedirectFormField <: AbstractFormField
    page = ParentalKey(FormPageWithRedirect; related_name = :form_fields, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_redirectformfield")
end
JuangoCMS.get_context(p::FormPageWithRedirect, req, args...; kw...) = (ctx = default_context(p, req); ctx["greeting"] = "hello world"; ctx)
function JuangoCMS.render_landing_page(p::FormPageWithRedirect, req, form_submission = nothing; kw...)
    p.thank_you_redirect_page_id === nothing || return Juango.HttpResponseRedirect(p.thank_you_redirect_page.url)
    default_render_landing_page(p, req, form_submission; kw...)
end
JuangoCMS.content_panels(::Type{FormPageWithRedirect}) = Panel[
    TitleFieldPanel(:title; classname = "title"), FieldPanel(:thank_you_redirect_page), InlinePanel(:form_fields; label = "form field"),
    MultiFieldPanel([FieldPanel(:to_address), FieldPanel(:from_address), FieldPanel(:subject)]; heading = "Email")]

# (a form page with a custom submissions listing: Wagtail's CustomSubmissionsListView)
@model struct FormPageWithCustomSubmissionListView <: AbstractEmailForm
    intro = RichTextField(blank = true)
    thank_you_text = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_formpagewithcustomsubmissionlistview")
end
@model struct FormFieldForCustomListViewPage <: AbstractFormField
    page = ParentalKey(FormPageWithCustomSubmissionListView; related_name = :form_fields, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_formfieldforcustomlistviewpage")
end
JuangoCMS.get_submissions_list_view_class(p::FormPageWithCustomSubmissionListView) =
    SubmissionsListView(; paginate_by = 50, default_ordering = ["submit_time"], ordering_csv = ["-submit_time"])
JuangoCMS.get_submission_class(p::FormPageWithCustomSubmissionListView) = CT.CustomFormPageSubmission
JuangoCMS.get_data_fields(p::FormPageWithCustomSubmissionListView) = vcat([("useremail", "User email")], default_get_data_fields(p))

# (a custom form builder and a form field with extra field types and its own clean names)
const EXTENDED_CHOICES = vcat(FORM_FIELD_CHOICES, ["ipaddress" => "IP Address"])
@model struct FormPageWithCustomFormBuilder <: AbstractEmailForm
    Meta(app_label = "cmstests", table = "cmstests_formpagewithcustomformbuilder", template = "tests/form_page_with_custom_form_builder.html")
end
@model struct ExtendedFormField <: AbstractFormField
    page = ParentalKey(FormPageWithCustomFormBuilder; related_name = :form_fields, on_delete = :CASCADE)
    field_type = CharField(max_length = 16, choices = EXTENDED_CHOICES, verbose_name = "field type")
    Meta(app_label = "cmstests", table = "cmstests_extendedformfield")
end
function JuangoCMS.get_field_clean_name(f::ExtendedFormField)
    clean_name = get_field_clean_name(f.label)
    f.field_type == "number" && return "number_field--$clean_name"
    occursin("duplicate", f.label) && return "test duplicate"
    clean_name
end
struct CustomFormBuilder <: AbstractFormBuilder
    fields::Vector{Any}
end
JuangoCMS.create_field(b::CustomFormBuilder, ::Val{:singleline}, field, options) = (options[:max_length] = 120; Juango.CharField(; options...))
JuangoCMS.create_field(b::CustomFormBuilder, ::Val{:ipaddress}, field, options) = Juango.GenericIPAddressField(; options...)
JuangoCMS.form_builder(p::FormPageWithCustomFormBuilder) = CustomFormBuilder
JuangoCMS.content_panels(::Type{FormPageWithCustomFormBuilder}) = Panel[
    TitleFieldPanel(:title; classname = "title"), InlinePanel(:form_fields; label = "form field"),
    MultiFieldPanel([FieldPanel(:to_address), FieldPanel(:from_address), FieldPanel(:subject)]; heading = "Email")]

"Wagtail's FormBuilderWithCustomWidget: every built-in type with a text input of class \"custom\", made by the built-in builder."
struct FormBuilderWithCustomWidget <: AbstractFormBuilder
    fields::Vector{Any}
end
for t in (:singleline, :multiline, :email, :number, :url, :checkbox, :checkboxes, :dropdown, :multiselect, :radio, :date, :datetime, :hidden)
    @eval JuangoCMS.create_field(b::FormBuilderWithCustomWidget, v::Val{$(QuoteNode(t))}, field, options) =
        (options[:widget] = Juango.TextInput(Dict("class" => "custom")); create_field(FormBuilder(b.fields), v, field, options))
end

# (demosite's FormPage: a FormMixin page without email; Wagtail's HeadlessForm)
@model struct FormPageDemo <: AbstractForm
    Meta(app_label = "cmstests", table = "cmstests_formpagedemo")
end
@model struct DemoFormField <: AbstractFormField
    page = ParentalKey(FormPageDemo; related_name = :form_fields, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_demoformfield")
end
@model struct HeadlessForm <: AbstractForm
    Meta(app_label = "cmstests", table = "cmstests_headlessform")
end
end # module FpTests

const FP = FpTests
const FP_TYPES = Any[FP.JadeFormPage, FP.FormPageWithRedirect, FP.FormPageWithCustomSubmissionListView, FP.FormPageWithCustomFormBuilder,
                     FP.FormPageDemo, FP.HeadlessForm]
const FP_CHILD_MODELS = Any[FP.JadeFormField, FP.RedirectFormField, FP.FormFieldForCustomListViewPage, FP.ExtendedFormField, FP.DemoFormField]
append!(CMS_EXTRA_TYPES, FP_TYPES)

# --- the migration, then the table made from the model ------------------------------------------------------------

const FP_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmsforms"])

@testset "cmsforms migrations" begin
    override_settings(; INSTALLED_APPS = FP_APPS) do
        redirect_stdout(devnull) do
            call_command("migrate", "cmsforms")
        end
        @test Juango.table_exists(Juango.backend(), "cmsforms_formsubmission")
        redirect_stdout(devnull) do
            call_command("migrate", "cmsforms", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cmsforms_formsubmission")
    end
end

redirect_stdout(devnull) do
    ms = Any[FP_TYPES..., FP_CHILD_MODELS..., FormSubmission]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
override_settings(; INSTALLED_APPS = FP_APPS) do
    redirect_stdout(devnull) do
        call_command("migrate", "cmsforms", "--fake")
    end
    Juango.update_permissions!(Any[FormSubmission, FP_TYPES..., CT.FormPage, CT.FormPageWithCustomSubmission])
end

# --- helpers ------------------------------------------------------------------------------------------------------

"A time as Wagtail's tests give it (\"2013-01-01T12:00:00.000Z\"): naive, or aware in UTC when USE_TZ."
fp_time(s) = (dt = DateTime(replace(s, r"(\.000)?Z$" => "")); Juango.settings.USE_TZ === true ? Juango.make_aware(dt, Juango.UTC_TZ) : dt)
"A submission created, then given its submit time (Wagtail's `s = create(...); s.submit_time = ...; s.save()`)."
function fp_submission(T = FormSubmission; submit_time = nothing, kw...)
    s = create(T; kw...)
    if submit_time !== nothing
        s.submit_time = fp_time(submit_time)
        save!(s)
    end
    s
end
"The form rows of Wagtail's test.json: the fields of /contact-us/ and /contact-us-one-more-time/ and their submissions."
function fp_fixture_rows()
    p8, p17 = spage("/home/contact-us/"), spage("/home/contact-us-one-more-time/")
    for (T, p) in ((CT.FormField, p8), (CT.FormFieldWithCustomSubmission, p17))
        create(T; page = p, clean_name = "your_email", sort_order = 1, label = "Your email", field_type = "email", required = true)
        create(T; page = p, clean_name = "your_message", sort_order = 2, label = "Your message", field_type = "multiline", required = true)
        create(T; page = p, clean_name = "your_choices", sort_order = 3, label = "Your choices", field_type = "checkboxes",
               required = false, choices = "foo,bar,baz")
    end
    fp_submission(CT.CustomFormPageSubmission; form_data = Dict("your-email" => "old@example.com", "your-message" => "this is a really old message"),
                  user = fixture_user("eventeditor"), page_id = p17.id, submit_time = "2013-01-01T12:00:00.000Z")
    fp_submission(CT.CustomFormPageSubmission; form_data = Dict("your-email" => "new@example.com", "your-message" => "this is a fairly new message"),
                  user = fixture_user("siteeditor"), page_id = p17.id, submit_time = "2014-01-01T12:00:00.000Z")
    fp_submission(; form_data = Dict("your_email" => "old@example.com", "your_message" => "this is a really old message"),
                  page_id = p8.id, submit_time = "2013-01-01T12:00:00.000Z")
    fp_submission(; form_data = Dict("your_email" => "new@example.com", "your_message" => "this is a fairly new message"),
                  page_id = p8.id, submit_time = "2014-01-01T12:00:00.000Z")
    nothing
end
"What the cms migrations make (Wagtail's TestCase without a fixture): the root and home pages and the default site."
function fp_initial_pages()
    ct = get_for_model(Page)
    create(Page; title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id, path = "0001", depth = 1,
           numchild = 1, url_path = "/")
    home = create(Page; title = "Welcome to your new JuangoCMS site!", draft_title = "Welcome to your new JuangoCMS site!",
                  slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0, url_path = "/home/")
    create(JuangoCMS.Site; hostname = "localhost", root_page_id = home.id, is_default_site = true)
    nothing
end
"""
Wagtail's TestCase for the forms: the cms and forms apps installed, the fixture (with its form rows) or else the initial
pages, Django's test mail outbox emptied.
"""
function fp_block(f; fixture::Bool = true, kw...)
    cms_block(; fixture = fixture, kw...) do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmsforms"])) do
            fixture ? fp_fixture_rows() : fp_initial_pages()
            JuangoCMS.clear_site_root_paths_cache!()
            empty!(Juango.outbox)
            f()
        end
    end
end
fp_home() = spage("/home/")
"Wagtail's `home_page.add_child(instance = T(; kw...))` (saved, live)."
fp_add(parent, T; kw...) = add_child!(parent, T(; kw...))

# (wagtail/contrib/forms/tests/utils.py)
function fp_make_form_page(; kw...)
    kw = merge((title = "Contact us", slug = "contact-us", to_address = "to@email.com", from_address = "from@email.com", subject = "The subject"),
               NamedTuple(kw))
    fp = fp_add(fp_home(), CT.FormPage; kw...)
    create(CT.FormField; page = fp, sort_order = 1, label = "Your email", field_type = "email", required = true)
    create(CT.FormField; page = fp, sort_order = 2, label = "Your message", field_type = "multiline", required = true,
           help_text = "<em>please</em> be polite")
    create(CT.FormField; page = fp, sort_order = 3, label = "Your choices", field_type = "checkboxes", required = false, choices = "foo,bar,baz")
    fp
end
function fp_make_form_page_with_custom_submission(; kw...)
    kw = merge((title = "Contact us", intro = "<p>Boring intro text</p>", thank_you_text = "<p>Thank you for your patience!</p>",
                slug = "contact-us", to_address = "to@email.com", from_address = "from@email.com", subject = "The subject"), NamedTuple(kw))
    fp = fp_add(fp_home(), CT.FormPageWithCustomSubmission; kw...)
    create(CT.FormFieldWithCustomSubmission; page = fp, sort_order = 1, label = "Your email", field_type = "email", required = true)
    create(CT.FormFieldWithCustomSubmission; page = fp, sort_order = 2, label = "Your message", field_type = "multiline", required = true)
    create(CT.FormFieldWithCustomSubmission; page = fp, sort_order = 3, label = "Your choices", field_type = "checkboxes",
           required = false, choices = "foo,bar,baz")
    fp
end
function fp_make_form_page_with_redirect(; kw...)
    kw = merge((title = "Contact us", slug = "contact-us", to_address = "to@email.com", from_address = "from@email.com",
                subject = "The subject", thank_you_redirect_page = fp_home()), NamedTuple(kw))
    fp = fp_add(fp_home(), FP.FormPageWithRedirect; kw...)
    create(FP.RedirectFormField; page = fp, sort_order = 1, label = "Your email", field_type = "email", required = true)
    create(FP.RedirectFormField; page = fp, sort_order = 2, label = "Your message", field_type = "multiline", required = true)
    create(FP.RedirectFormField; page = fp, sort_order = 3, label = "Your choices", field_type = "checkboxes", required = false,
           choices = "foo,bar,baz")
    fp
end
function fp_make_types_test_form_page(; kw...)
    kw = merge((title = "Contact us", slug = "contact-us", to_address = "to@email.com", from_address = "from@email.com", subject = "The subject"),
               NamedTuple(kw))
    fp = fp_add(fp_home(), CT.FormPage; kw...)
    for (i, (label, t, choices)) in enumerate([("Single line text", "singleline", ""), ("Multiline", "multiline", ""), ("Email", "email", ""),
                                              ("Number", "number", ""), ("URL", "url", ""), ("Checkbox", "checkbox", ""),
                                              ("Checkboxes", "checkboxes", "foo,bar,baz"), ("Drop down", "dropdown", "spam,ham,eggs"),
                                              ("Multiple select", "multiselect", "qux,quux,quuz,corge"),
                                              ("Radio buttons", "radio", "wibble,wobble,wubble"), ("Date", "date", ""), ("Datetime", "datetime", "")])
        create(CT.FormField; page = fp, sort_order = i, label = label, field_type = t, required = false, choices = choices)
    end
    fp
end

"Wagtail's `self.login()` (a superuser), or one of the fixture's users."
fp_login(; username = nothing) = (c = Client(); u = cms_login(c; username = username); (c, u))
"Wagtail's `self.create_user(username, password)`: a user who isn't an editor (email <username>@example.com)."
function fp_create_user(username)          # (users outlive a test block: reused)
    qs = filter(objects(Juango.User); username = username)
    exists(qs) ? get(qs) : create(Juango.User; username = username, email = username * "@example.com", password = "!")
end
fp_url(name; kw...) = reverse_url("cmsadmin:forms_" * name; kw...)
fp_admin(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"Django's assertRedirects(..., fetch_redirect_response=False)."
fp_redirects(r, url; status = 302) = r.status == status && Juango.getheader(r, "Location") == url
"Django's assertContains(..., count = n): how many times `s` is in the response."
fp_count(r, s) = length(findall(s, text(r)))
"The CSV of a response, split at \\n (Wagtail's `response.getvalue().decode().split(\"\\n\")`)."
fp_lines(r) = split(text(r), "\n")
"The submissions' rows of the test database (Wagtail's FormSubmission.objects.first() is by id)."
fp_first(T = FormSubmission) = first(order_by(objects(T), "id"))
fp_last(T = FormSubmission) = last(order_by(objects(T), "id"))

"The value of the `next` input inside the form whose action starts with `action` (Wagtail's soup lookups)."
function fp_next_input(html, action)
    m = match(Regex("<form[^>]*action=\"" * replace(action, r"([?.+*()\[\]])" => s"\\\1") * "[^\"]*\"[^>]*>(.*?)</form>", "s"), html)
    m === nothing && return nothing
    n = match(r"<input[^>]*name=\"next\"[^>]*>", m[1])
    n === nothing && return nothing
    v = match(r"value=\"([^\"]*)\"", n.match)
    v === nothing ? nothing : Juango.html_unescape(v[1])
end
"Wagtail's `create_form_submission`: a submission at `submit_time` (UTC)."
fp_create_submission(page, form_data, submit_time) =
    fp_submission(; page_id = page.id, form_data = form_data, submit_time = submit_time * ".000Z")
"The CSV's expected time: with the offset when USE_TZ (Wagtail's `if settings.USE_TZ` branches)."
fp_csv_time(s) = Juango.settings.USE_TZ === true ? s * "+00:00" : s
fp_hook_none() = (user, qs) -> Juango.none(qs)

"Django's assertHTMLEqual for an input: the same attributes, in any order."
function fp_same_input(a, b)
    attrs(s) = Set(m.match for m in eachmatch(r"[a-z_-]+(=\"[^\"]*\")?", replace(s, r"^<input|/?>$" => "")))
    attrs(a) == attrs(b)
end

const FP_SETUP_DONE = true
