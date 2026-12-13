# Form pages and the form builder (src/forms/models.jl, builder.jl), with Wagtail's own tests ported:
# wagtail/contrib/forms/tests/test_forms.py and test_models.py, and wagtail/tests/test_utils.py's TestCautiousSlugify and
# TestSafeSnakeCase. Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where it
# would be: Python-specific renderings (a list's repr as an input's value), a German SHORT_DATETIME_FORMAT (Juango has none).
# julia --project=test lib/JuangoCMS/test/cms_forms.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(FP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_forms_setup.jl"))

"Wagtail's `form_class.base_fields[name]`."
fp_base(fc, name) = fc.base_fields[name]
"A field of a bound form, by name."
fp_field(form, name) = form.fields[findfirst(f -> f.name === Symbol(name), form.fields)]

# --- wagtail/tests/test_utils.py ------------------------------------------------------------------------------------

@testset "TestCautiousSlugify" begin
    # test_behaves_same_as_slugify_for_latin_chars
    for (original, expected) in [("", ""), ("???", ""), ("Hello world", "hello-world"), ("Hello_world", "hello_world"),
                                 ("Hellö wörld", "hello-world"), ("Hello   world", "hello-world"), ("   Hello world   ", "hello-world"),
                                 ("Hello, world!", "hello-world"), ("Hello*world", "helloworld"), ("Hello☃world", "helloworld")]
        @test Juango.slugify(original) == expected
        @test cautious_slugify(original) == expected
    end
    # test_escapes_non_latin_chars
    for (original, expected) in [("Straßenbahn", "straxdfenbahn"), ("Спорт!", "u0421u043fu043eu0440u0442"), ("〔山脈〕", "u5c71u8108")]
        @test cautious_slugify(original) == expected
    end
end

@testset "TestSafeSnakeCase" begin
    # test_strings_with_latin_chars
    for (original, expected) in [("", ""), ("???", ""), ("using-Hyphen", "using_hyphen"), ("en–⁠dash", "endash"), ("  em—dash ", "emdash"),
                                 ("horizontal―BAR", "horizontalbar"), ("Hello world", "hello_world"), ("Hello_world", "hello_world"),
                                 ("Hellö wörld", "hello_world"), ("Hello   world", "hello_world"), ("   Hello world   ", "hello_world"),
                                 ("Hello, world!", "hello_world"), ("Hello*world", "helloworld"),
                                 ("Screenshot_2020-05-29 Screenshot(1).png", "screenshot_2020_05_29_screenshot1png")]
        @test safe_snake_case(original) == expected
    end
    # test_strings_with__non_latin_chars
    for (original, expected) in [("Straßenbahn Straßenbahn", "straxdfenbahn_straxdfenbahn"), ("Сп орт!", "u0421u043f_u043eu0440u0442")]
        @test safe_snake_case(original) == expected
    end
end

# --- test_forms.py ------------------------------------------------------------------------------------------------

"TestFormBuilder's setUp: a form page with a field of each type."
function fp_builder_page()
    fp = fp_add(fp_home(), CT.FormPage; title = "Contact us", slug = "contact-us", to_address = "to@email.com",
                from_address = "from@email.com", subject = "The subject")
    for (so, label, t, kw) in [(1, "Your name", "singleline", (;)), (2, "Your message", "multiline", (;)), (2, "Your birthday", "date", (;)),
                               (2, "Your birthtime :)", "datetime", (;)), (1, "Your email", "email", (;)), (2, "Your homepage", "url", (;)),
                               (2, "Your favourite number", "number", (;)),
                               (2, "Your favourite text editors", "multiselect", (choices = "vim,nano,emacs",)),
                               (2, "Your favourite Python IDEs", "dropdown", (choices = "PyCharm,vim,nano",)),
                               (2, "Ὕour favourite Ρython ÏÐÈ", "radio", (help_text = "Choose one", choices = "PyCharm,vim,nano")),
                               (3, "Your choices", "checkboxes", (required = false, choices = "foo,bar,baz")),
                               (3, "I agree to the Terms of Use", "checkbox", (;)), (1, "A Hidden Field", "hidden", (required = false,))]
        create(CT.FormField; page = fp, sort_order = so, label = label, field_type = t, required = get(kw, :required, true),
               Base.structdiff(kw, NamedTuple{(:required,)})...)
    end
    fp
end

@testset "TestFormBuilder" begin
    fp_block(; fixture = false) do
        fp = fp_builder_page()
        fb = FormBuilder(collect(Any, get_form_fields(fp)))
        # test_fields
        fc = get_form_class(fb)
        names = collect(keys(fc.base_fields))
        for n in ["your_name", "your_message", "your_birthday", "your_birthtime", "your_email", "your_homepage", "your_favourite_number",
                  "your_favourite_text_editors", "your_favourite_python_ides", "u03a5our_favourite_u03a1ython_ixd0e", "your_choices",
                  "i_agree_to_the_terms_of_use", "a_hidden_field"]
            @test n in names
        end
        # (Django's field classes are Juango's field kinds)
        @test fp_base(fc, "your_name").kind === :char
        @test fp_base(fc, "your_message").kind === :char
        @test fp_base(fc, "your_birthday").kind === :date
        @test fp_base(fc, "your_birthtime").kind === :datetime
        @test fp_base(fc, "your_email").kind === :email
        @test fp_base(fc, "your_homepage").kind === :url
        @test fp_base(fc, "your_favourite_number").kind === :decimal
        @test fp_base(fc, "your_favourite_text_editors").kind === :multichoice
        @test fp_base(fc, "your_favourite_python_ides").kind === :typedchoice
        @test fp_base(fc, "u03a5our_favourite_u03a1ython_ixd0e").kind === :typedchoice
        @test fp_base(fc, "your_choices").kind === :multichoice
        @test fp_base(fc, "i_agree_to_the_terms_of_use").kind === :bool
        @test fp_base(fc, "a_hidden_field").kind === :char
        # Some fields have non-default widgets
        @test fp_base(fc, "your_message").widget isa Juango.Textarea
        @test fp_base(fc, "u03a5our_favourite_u03a1ython_ixd0e").widget isa Juango.RadioSelect
        @test fp_base(fc, "your_choices").widget isa Juango.CheckboxSelectMultiple
        @test fp_base(fc, "a_hidden_field").widget isa Juango.HiddenInput

        # test_unsaved_fields_in_form_builder_formfields
        u1 = CT.FormField(; page = fp, sort_order = 14, label = "Unsaved field 1", field_type = "singleline", required = true)
        u2 = CT.FormField(; page = fp, sort_order = 15, label = "Unsaved field 2", field_type = "singleline", required = true)
        Juango.add!(fp.form_fields, u1)
        Juango.add!(fp.form_fields, u2)
        ff = formfields(FormBuilder(collect(Any, get_form_fields(fp))))
        @test haskey(ff, get_field_clean_name(u1.label))
        @test haskey(ff, get_field_clean_name(u2.label))
    end
    # test_newline_value_separation_in_choices
    testdata = [("red\ngreen\nblue", ["red", "green", "blue"]), ("red\rgreen\rblue", ["red", "green", "blue"]),
                ("red\r\ngreen\r\nblue", ["red", "green", "blue"]), ("red\r\ngreen\nblue", ["red", "green", "blue"]),
                ("red\ngreen\nblue\n", ["red", "green", "blue"]), ("\nred\ngreen\nblue", ["red", "green", "blue"]),
                ("red,\ngreen \n blue", ["red", "green", "blue"]), ("red  ,\ngreen \n blue", ["red", "green", "blue"]),
                ("  red  \ngreen\nblue", ["red", "green", "blue"]), ("red\n,green\nblue", ["red", ",green", "blue"]),
                ("red\ngreen, blue\nyellow", ["red", "green, blue", "yellow"])]
    for t in ["multiselect", "dropdown", "checkboxes", "radio"], (choices, expected) in testdata
        f = formfields(FormBuilder(Any[CT.FormField(; field_type = t, choices = choices, label = "test")]))["test"]
        @test String[first(c) for c in f.choices] == expected
    end
    # test_newline_value_separation_in_default_value
    for (choices, default_value, expected) in [("a\nb\nc", "a", ["a"]), ("a\nb\nc", "a\nc", ["a", "c"]), ("a\rb\rc", "a\rc", ["a", "c"]),
                                               ("a\r\nb\r\nc", "a\r\nc", ["a", "c"]), ("a\nb\nc", "a\r\nc", ["a", "c"]),
                                               ("a\nb\rc", "a\r\nc", ["a", "c"]), ("a\nb\nc", "a\nd", ["a", "d"])]
        f = formfields(FormBuilder(Any[CT.FormField(; label = "test", field_type = "checkboxes", choices = choices, default_value = default_value)]))["test"]
        @test f.default == expected        # (a form field's initial value is its `default`)
    end
    # test_custom_widget
    fp_block(; fixture = false) do
        fp = fp_builder_page()
        # (Wagtail sets `form_page.form_builder` on the instance: here the builder makes the form class itself)
        form = get_form_class(FP.FormBuilderWithCustomWidget(collect(Any, get_form_fields(fp))))(; auto_id = false)
        for (name, expected) in [("your_name", "<input type=\"text\" name=\"your_name\" maxlength=\"255\" class=\"custom\">"),
                                 ("your_message", "<input type=\"text\" name=\"your_message\" class=\"custom\">"),
                                 ("your_birthday", "<input type=\"text\" name=\"your_birthday\" class=\"custom\">"),
                                 ("your_birthtime", "<input type=\"text\" name=\"your_birthtime\" class=\"custom\">"),
                                 ("your_email", "<input type=\"text\" name=\"your_email\" maxlength=\"320\" class=\"custom\">"),
                                 ("your_homepage", "<input type=\"text\" name=\"your_homepage\" class=\"custom\">"),
                                 ("your_favourite_number", "<input type=\"text\" name=\"your_favourite_number\" class=\"custom\">"),
                                 ("your_favourite_text_editors", "<input type=\"text\" name=\"your_favourite_text_editors\" class=\"custom\">"),
                                 ("your_favourite_python_ides", "<input type=\"text\" name=\"your_favourite_python_ides\" class=\"custom\">"),
                                 ("u03a5our_favourite_u03a1ython_ixd0e", "<input type=\"text\" name=\"u03a5our_favourite_u03a1ython_ixd0e\" class=\"custom\">"),
                                 # ("your_choices": Django renders the initial list [''] as its Python repr, "['']"; left out)
                                 ("i_agree_to_the_terms_of_use", "<input type=\"text\" name=\"i_agree_to_the_terms_of_use\" class=\"custom\">"),
                                 ("a_hidden_field", "<input type=\"text\" name=\"a_hidden_field\" class=\"custom\">")]
            fld = fp_field(form, name)
            fld.blank = true                   # makes testing easier
            html = string(Juango.widget_html(Juango.BoundField(form, fld)))
            @test fp_same_input(html, expected) || html
        end
    end
end

@testset "TestCustomFormBuilder" begin
    fp_block(; fixture = false) do
        fp = fp_add(fp_home(), FP.FormPageWithCustomFormBuilder; title = "IT Support Request", slug = "it-support-request",
                    to_address = "it@jenkins.com", from_address = "support@jenkins.com", subject = "Support Request Submitted")
        create(FP.ExtendedFormField; page = fp, sort_order = 1, label = "Name", field_type = "singleline", required = true)
        # test_using_custom_form_builder
        fc = get_form_class(fp)
        form = fc()
        @test fp_base(fc, "name").kind === :char
        @test fp_base(fc, "name").max_length == 120
        # test_adding_custom_field
        create(FP.ExtendedFormField; page = fp, sort_order = 1, label = "Device IP Address", field_type = "ipaddress", required = true)
        fc = get_form_class(fp)
        @test fp_base(fc, "device_ip_address").kind === :ipaddress
        # test_unsaved_fields_in_form_builder_formfields_with_clean_name_override
        Juango.add!(fp.form_fields, FP.ExtendedFormField(; page = fp, sort_order = 14, label = "Unsaved field 1", field_type = "number", required = true))
        Juango.add!(fp.form_fields, FP.ExtendedFormField(; page = fp, sort_order = 15, label = "duplicate (suffix removed)", field_type = "singleline",
                                                         required = true))
        fc = get_form_class(fp)
        @test haskey(fc.base_fields, "number_field--unsaved_field_1")
        @test haskey(fc.base_fields, "test duplicate")
    end
end

# --- test_models.py -----------------------------------------------------------------------------------------------

const FP_VALID = Dict("your_email" => "bob@example.com", "your_message" => "hello world", "your_choices" => ["foo", "bar", "baz"])

@testset "TestFormSubmission" begin
    fp_block(; fixture = false) do
        fp_make_form_page()
        c = Client()
        # test_get_form
        r = get(c, "/contact-us/")
        @test occursin("<label for=\"id_your_email\">Your email</label>", text(r)) || text(r)
        @test "tests/form_page.html" in r.templates && !("tests/form_page_landing.html" in r.templates)
        @test occursin("&lt;em&gt;please&lt;/em&gt; be polite", text(r))      # HTML in help text should be escaped
        @test occursin("<p>hello world</p>", text(r))
        # test_get_form_without_help_text_escaping
        override_settings(; WAGTAILFORMS_HELP_TEXT_ALLOW_HTML = true) do
            @test occursin("<em>please</em> be polite", text(get(c, "/contact-us/")))
        end
        # test_post_invalid_form
        r = post(c, "/contact-us/", Dict("your_email" => "bob", "your_message" => "hello world", "your_choices" => ""))
        @test occursin("Enter a valid email address.", text(r))
        @test "tests/form_page.html" in r.templates && !("tests/form_page_landing.html" in r.templates)
        # test_post_valid_form
        r = post(c, "/contact-us/", FP_VALID)
        @test occursin("Thank you for your feedback.", text(r))
        @test !("tests/form_page.html" in r.templates) && "tests/form_page_landing.html" in r.templates
        @test occursin("<p>hello world</p>", text(r))
        @test occursin("<li>your_email: bob@example.com</li>", text(r))
        @test length(Juango.outbox) == 1
        m = Juango.outbox[1]
        @test m.subject == "The subject" && occursin("Your message: hello world", m.body) && m.to == ["to@email.com"] && m.from_email == "from@email.com"
        fpage = page_at("/home/contact-us/")
        @test exists(filter(objects(FormSubmission); page_id = fpage.id, form_data__your_message = "hello world"))
    end
    fp_block(; fixture = false) do
        fp_make_form_page()
        c = Client()
        # test_label_escaping
        Juango.update!(filter(objects(CT.FormField); label = "Your message"); label = "Your <em>wonderful</em> message")
        @test occursin("<label for=\"id_your_message\">Your &lt;em&gt;wonderful&lt;/em&gt; message</label>", text(get(c, "/contact-us/")))
    end
    fp_block(; fixture = false) do
        fp_make_form_page()
        # test_post_unicode_characters
        post(Client(), "/contact-us/", merge(FP_VALID, Dict("your_message" => "こんにちは、世界")))
        @test length(Juango.outbox) == 1 && occursin("Your message: こんにちは、世界", Juango.outbox[1].body)
        @test get(objects(FormSubmission)).form_data["your_message"] == "こんにちは、世界"
    end
    fp_block(; fixture = false) do
        fpage = fp_make_form_page()
        # test_post_multiple_values
        r = post(Client(), "/contact-us/", FP_VALID)
        @test occursin("Thank you for your feedback.", text(r)) && "tests/form_page_landing.html" in r.templates
        s = collect(filter(objects(FormSubmission); page_id = fpage.id, form_data__your_message = "hello world"))
        @test s[1].form_data["your_choices"] == ["foo", "bar", "baz"]
        @test length(Juango.outbox) == 1 && all(x -> occursin(x, Juango.outbox[1].body), ["bar", "foo", "baz"])
    end
    fp_block(; fixture = false) do
        fp_make_form_page()
        # test_post_blank_checkbox
        r = post(Client(), "/contact-us/", Dict("your_email" => "bob@example.com", "your_message" => "hello world", "your_choices" => String[]))
        @test occursin("Thank you for your feedback.", text(r)) && "tests/form_page_landing.html" in r.templates
        @test length(Juango.outbox) == 1 && occursin("Your choices: ", Juango.outbox[1].body)
        # test_string_representation_form_submission
        @test count(objects(FormSubmission)) >= 1
        @test occursin("hello world", string(fp_first()))
        # test_invalid_from_address
        @test_throws ValidationError fp_make_form_page(; slug = "contact-us-2", from_address = "not an email")
    end
end

"Wagtail's TestFormWithCustomSubmission's setUp: the page, and a superuser logged in."
function fp_custom_setup(; kw...)
    fp = fp_make_form_page_with_custom_submission(; kw...)
    c, u = fp_login()
    fp, c, u
end

@testset "TestFormWithCustomSubmission" begin
    fp_block(; fixture = false) do
        fp, c, u = fp_custom_setup()
        # test_get_form
        r = get(c, "/contact-us/")
        @test occursin("<label for=\"id_your_email\">Your email</label>", text(r))
        @test "tests/form_page_with_custom_submission.html" in r.templates && !("tests/form_page_with_custom_submission_landing.html" in r.templates)
        @test !occursin("<div>You must log in first.</div>", text(r))
        @test occursin("<p>Boring intro text</p>", text(r))
        @test occursin("<p>hello world</p>", text(r))
        # test_get_form_with_anonymous_user
        r = get(Client(), "/contact-us/")
        @test !occursin("<label for=\"id_your_email\">Your email</label>", text(r))
        @test "tests/form_page_with_custom_submission.html" in r.templates
        @test occursin("<div>You must log in first.</div>", text(r)) && !occursin("<p>Boring intro text</p>", text(r))
        @test occursin("<p>hello world</p>", text(r))
        # test_post_invalid_form
        r = post(c, "/contact-us/", Dict("your_email" => "bob", "your_message" => "hello world", "your_choices" => ""))
        @test occursin("Enter a valid email address.", text(r))
        @test "tests/form_page_with_custom_submission.html" in r.templates && !("tests/form_page_with_custom_submission_landing.html" in r.templates)
        # test_post_valid_form
        r = post(c, "/contact-us/", FP_VALID)
        @test occursin("Thank you for your patience!", text(r))
        @test !("tests/form_page_with_custom_submission.html" in r.templates) && "tests/form_page_with_custom_submission_landing.html" in r.templates
        @test occursin("<p>hello world</p>", text(r))
        @test occursin("<p>User email: test@email.com</p>", text(r))
        @test length(Juango.outbox) == 1
        m = Juango.outbox[1]
        @test m.subject == "The subject" && occursin("Your message: hello world", m.body) && m.to == ["to@email.com"] && m.from_email == "from@email.com"
        @test exists(filter(objects(CT.CustomFormPageSubmission); page_id = fp.id, form_data__your_message = "hello world"))
    end
    fp_block(; fixture = false) do
        fp, c, u = fp_custom_setup()
        # test_post_form_twice
        r = post(c, "/contact-us/", FP_VALID)
        @test "tests/form_page_with_custom_submission_landing.html" in r.templates
        @test occursin("<p>Thank you for your patience!</p>", text(r)) && !occursin("<div>The form is already filled.</div>", text(r))
        qs = filter(objects(CT.CustomFormPageSubmission); user_id = u.id, page_id = fp.id)
        @test count(qs) == 1 && exists(filter(qs; form_data__your_message = "hello world"))
        r = post(c, "/contact-us/", FP_VALID)
        @test "tests/form_page_with_custom_submission.html" in r.templates && !("tests/form_page_with_custom_submission_landing.html" in r.templates)
        @test !occursin("<p>Thank you for your patience!</p>", text(r)) && occursin("<div>The form is already filled.</div>", text(r))
        @test !occursin("<div>You must log in first.</div>", text(r)) && !occursin("<p>Boring intro text</p>", text(r))
        @test count(qs) == 1 && get(qs).form_data["your_message"] == "hello world"
    end
    fp_block(; fixture = false) do
        fp, c, u = fp_custom_setup()
        # test_post_unicode_characters
        post(c, "/contact-us/", merge(FP_VALID, Dict("your_message" => "こんにちは、世界")))
        @test length(Juango.outbox) == 1 && occursin("Your message: こんにちは、世界", Juango.outbox[1].body)
        @test get(objects(CT.CustomFormPageSubmission)).form_data["your_message"] == "こんにちは、世界"
    end
    fp_block(; fixture = false) do
        fp, c, u = fp_custom_setup()
        # test_post_multiple_values
        r = post(c, "/contact-us/", FP_VALID)
        @test occursin("Thank you for your patience!", text(r)) && "tests/form_page_with_custom_submission_landing.html" in r.templates
        s = collect(filter(objects(CT.CustomFormPageSubmission); page_id = fp.id, form_data__your_message = "hello world"))
        @test s[1].form_data["your_choices"] == ["foo", "bar", "baz"]
    end
    fp_block(; fixture = false) do
        fp, c, u = fp_custom_setup()
        # test_post_blank_checkbox
        r = post(c, "/contact-us/", Dict("your_email" => "bob@example.com", "your_message" => "hello world", "your_choices" => String[]))
        @test occursin("Thank you for your patience!", text(r)) && "tests/form_page_with_custom_submission_landing.html" in r.templates
        @test length(Juango.outbox) == 1 && occursin("Your choices: None", Juango.outbox[1].body)
    end
end

@testset "TestFormSubmissionWithMultipleRecipients" begin
    fp_block(; fixture = false) do
        fpage = fp_make_form_page(; to_address = "to@email.com, another@email.com")
        # test_invalid_to_address
        @test_throws ValidationError fp_make_form_page(; slug = "contact-us-2", to_address = "not an email")
        @test_throws ValidationError fp_make_form_page(; slug = "contact-us-3", to_address = "to@email.com, not an email")
        # test_post_valid_form
        r = post(Client(), "/contact-us/", FP_VALID)
        @test occursin("Thank you for your feedback.", text(r)) && "tests/form_page_landing.html" in r.templates
        @test occursin("<p>hello world</p>", text(r))
        @test length(Juango.outbox) == 1
        m = Juango.outbox[1]
        @test m.subject == "The subject" && occursin("Your message: hello world", m.body) && m.from_email == "from@email.com"
        @test Set(m.to) == Set(["to@email.com", "another@email.com"])
        @test exists(filter(objects(FormSubmission); page_id = fpage.id, form_data__your_message = "hello world"))
    end
end

@testset "TestFormSubmissionWithMultipleRecipientsAndWithCustomSubmission" begin
    fp_block(; fixture = false) do
        fp, c, u = fp_custom_setup(; to_address = "to@email.com, another@email.com")
        # test_post_valid_form
        r = post(c, "/contact-us/", FP_VALID)
        @test occursin("Thank you for your patience!", text(r)) && "tests/form_page_with_custom_submission_landing.html" in r.templates
        @test occursin("<p>hello world</p>", text(r))
        @test length(Juango.outbox) == 1
        m = Juango.outbox[1]
        @test m.subject == "The subject" && occursin("Your message: hello world", m.body) && m.from_email == "from@email.com"
        @test Set(m.to) == Set(["to@email.com", "another@email.com"])
        @test exists(filter(objects(CT.CustomFormPageSubmission); page_id = fp.id, form_data__your_message = "hello world"))
    end
end

@testset "TestFormWithRedirect" begin
    fp_block(; fixture = false) do
        fpage = fp_make_form_page_with_redirect(; to_address = "to@email.com, another@email.com")
        # test_post_valid_form
        r = post(Client(), "/contact-us/", FP_VALID)
        @test fp_redirects(r, "/")
        @test length(Juango.outbox) == 1
        m = Juango.outbox[1]
        @test m.subject == "The subject" && occursin("Your message: hello world", m.body) && m.from_email == "from@email.com"
        @test Set(m.to) == Set(["to@email.com", "another@email.com"])
        @test exists(filter(objects(FormSubmission); page_id = fpage.id, form_data__your_message = "hello world"))
    end
end

@testset "TestFormPageWithCustomFormBuilder" begin
    fp_block(; fixture = false) do
        fp = fp_add(fp_home(), FP.FormPageWithCustomFormBuilder; title = "Support Request", slug = "support-request",
                    to_address = "it@jenkins.com", from_address = "support@jenkins.com", subject = "Support Request Submitted")
        create(FP.ExtendedFormField; page = fp, sort_order = 1, label = "Name", field_type = "singleline", required = true)
        create(FP.ExtendedFormField; page = fp, sort_order = 1, label = "Device IP Address", field_type = "ipaddress", required = true)
        c = Client()
        # test_get_form
        r = get(c, "/support-request/")
        @test "tests/form_page_with_custom_form_builder.html" in r.templates && !("tests/form_page_with_custom_form_builder_landing.html" in r.templates)
        @test occursin("<title>Support Request</title>", text(r))
        inp = match(r"<input[^>]*name=\"name\"[^>]*>", text(r))
        @test inp !== nothing && fp_same_input(inp.match, "<input type=\"text\" name=\"name\" required maxlength=\"120\" id=\"id_name\">")
        ip = match(r"<input[^>]*name=\"device_ip_address\"[^>]*>", text(r))
        @test ip !== nothing && occursin("type=\"text\"", ip.match) && occursin(" required", ip.match) && occursin("id=\"id_device_ip_address\"", ip.match)
        # test_post_invalid_form
        r = post(c, "/support-request/", Dict("name" => "very long name longer than 120 characters"^3, "device_ip_address" => "192.0.2.30"))
        @test occursin("Ensure this value has at most 120 characters (it has 123)", text(r))
        @test "tests/form_page_with_custom_form_builder.html" in r.templates && !("tests/form_page_with_custom_form_builder_landing.html" in r.templates)
        r = post(c, "/support-request/", Dict("name" => "Ron Johnson", "device_ip_address" => "3300.192.0.2.30"))
        @test occursin("Enter a valid IPv4 or IPv6 address.", text(r))
        @test "tests/form_page_with_custom_form_builder.html" in r.templates
        # test_post_valid_form
        r = post(c, "/support-request/", Dict("name" => "Ron Johnson", "device_ip_address" => "192.0.2.30"))
        @test occursin("Thank you for submitting a Support Request.", text(r))
        @test occursin("Ron Johnson", text(r)) && occursin("192.0.2.30", text(r))
        @test !("tests/form_page_with_custom_form_builder.html" in r.templates) && "tests/form_page_with_custom_form_builder_landing.html" in r.templates
    end
end

"The email's lines (Wagtail's `mail.outbox[i].body`)."
fp_body(i = length(Juango.outbox)) = Juango.outbox[i].body

@testset "TestCleanedDataEmails" begin
    fp_block(; fixture = false) do
        fp_make_types_test_form_page()
        c = Client()
        # test_empty_field_presence
        post(c, "/contact-us/", Dict{String,Any}())
        @test length(Juango.outbox) == 1
        for b in ["Single line text: ", "Multiline: ", "Email: ", "Number: ", "URL: ", "Checkbox: ", "Checkboxes: ", "Drop down: ",
                  "Multiple select: ", "Radio buttons: ", "Date: ", "Datetime: "]
            @test occursin(b, fp_body())
        end
        # test_email_field_order
        lines = split(fp_body(), "\n")
        for (i, b) in enumerate(["Single line text: ", "Multiline: ", "Email: ", "Number: ", "URL: ", "Checkbox: ", "Checkboxes: ",
                                 "Drop down: ", "Multiple select: ", "Radio buttons: ", "Date: ", "Datetime: "])
            @test startswith(lines[i], b)
        end
        empty!(Juango.outbox)
        # test_date_normalization
        override_settings(; SHORT_DATE_FORMAT = "m/d/Y") do
            post(c, "/contact-us/", Dict("date" => "12/31/17"))
            @test length(Juango.outbox) == 1 && occursin("Date: 12/31/2017", fp_body(1))
            post(c, "/contact-us/", Dict("date" => "12/31/1917"))
            @test length(Juango.outbox) == 2 && occursin("Date: 12/31/1917", fp_body(2))
        end
        empty!(Juango.outbox)
        # test_datetime_normalization
        override_settings(; SHORT_DATETIME_FORMAT = "m/d/Y P") do
            post(c, "/contact-us/", Dict("datetime" => "12/31/17 4:00:00"))
            @test length(Juango.outbox) == 1 && (occursin("Datetime: 12/31/2017 4 a.m.", fp_body(1)) || fp_body(1))
            post(c, "/contact-us/", Dict("datetime" => "12/31/1917 21:19"))
            @test length(Juango.outbox) == 2 && (occursin("Datetime: 12/31/1917 9:19 p.m.", fp_body(2)) || fp_body(2))
            post(c, "/contact-us/", Dict("datetime" => "1910-12-21 21:19:12"))
            @test length(Juango.outbox) == 3 && (occursin("Datetime: 12/21/1910 9:19 p.m.", fp_body(3)) || fp_body(3))
        end
        empty!(Juango.outbox)
        # test_date_localization
        override_settings(; USE_I18N = true, LANGUAGE_CODE = "de") do
            post(c, "/contact-us/", Dict("date" => "2017-12-31"))
            @test length(Juango.outbox) == 1 && (occursin("Date: 31.12.2017", fp_body(1)) || fp_body(1))
        end
        empty!(Juango.outbox)
        # test_datetime_localization (German's SHORT_DATETIME_FORMAT, #422)
        override_settings(; USE_I18N = true, LANGUAGE_CODE = "de") do
            post(c, "/contact-us/", Dict("datetime" => "1910-12-21 21:19:12"))
            @test length(Juango.outbox) == 1 && (occursin("Datetime: 21.12.1910 21:19", fp_body(1)) || fp_body(1))
        end
    end
end

@testset "TestIssue798" begin
    fp_block() do
        c, _ = fp_login(; username = "siteeditor")
        fpage = spage("/home/contact-us/")
        create(CT.FormField; page = fpage, label = "Your favourite number", field_type = "number")
        # test_post
        r = post(c, "/contact-us/", merge(FP_VALID, Dict("your_favourite_number" => "7.3")))
        @test "tests/form_page_landing.html" in r.templates
        @test exists(filter(objects(FormSubmission); page_id = fpage.id, form_data__your_message = "hello world"))
        @test exists(filter(objects(FormSubmission); page_id = fpage.id, form_data__your_favourite_number = "7.3"))
    end
end

@testset "TestNonHtmlExtension" begin
    # test_non_html_extension
    @test get_landing_page_template(FP.JadeFormPage(; title = "test")) == "tests/form_page_landing.jade"
end

@testset "TestFormFieldCleanNameCreation" begin
    fp_block() do
        fpage = spage("/home/contact-us-one-more-time/")
        # test_form_field_clean_name_creation
        f = create(CT.FormFieldWithCustomSubmission; page = fpage, label = "Telefón-nummer", field_type = "number")
        @test f.clean_name == "telefon_nummer"
        # test_form_field_clean_name_set_when_blank_on_save
        f = create(CT.FormFieldWithCustomSubmission; page = fpage, label = "", field_type = "number")
        @test f.clean_name == ""
        f.label = "Telefón-nummer"
        save!(f)
        @test f.clean_name == "telefon_nummer"
    end
end

@testset "TestFormFieldCleanNameCreationOverride" begin
    fp_block(; fixture = false) do
        fp = fp_add(fp_home(), FP.FormPageWithCustomFormBuilder; title = "Richiesta Gelato", slug = "ice-cream-request",
                    to_address = "scoops@pro-eis.co.it", from_address = "scoops@pro-eis.co.it", subject = "Gelato in arrivo")
        # test_form_field_clean_name_override
        f = create(FP.ExtendedFormField; page = fp, sort_order = 1, label = "quanti ge·là·to?", field_type = "number", required = true)
        @test f.clean_name == "number_field--quanti_gelato"
    end
end
