# Django's form renderer tests, ported (#509): tests/forms_tests/tests/test_renderers.py, the RendererTests,
# OverrideTests and template parts of test_forms.py, and widget_tests/base.py's check of each widget through
# Django's templates (WidgetTest renders each widget with the template renderer; here Juango's copies of
# Django's templates, through the template engine, must give the HTML Juango renders in Julia).
# julia --project=test test/django_forms_renderers.jl   (see setup.jl)
#
# Left out: the Jinja2 renderer (Juango has one template language), BaseRenderer's NotImplementedError,
# bound_field_class, ErrorList subclasses (test_errorlist_override: Juango's forms have no error_class) and
# ErrorDict.render().
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
using Dates

rnd_html_eq(a, b) = try assert_html_equal(string(a), string(b)) catch e; e isa AssertionError ? (println("HTML differs:\n", a, "\n----\n", b); false) : rethrow() end

const RND_TPL = mktempdir()
mkpath(joinpath(RND_TPL, "forms_tests"))
for (n, src) in ["custom_field.html" => "{{ field.label_tag }}\n<p>Custom Field</p>\n{{ field }}\n",
                 "custom_widget.html" => "<input type=\"text\" name=\"custom\">\n",
                 "form_snippet.html" => "{% for field in form %}\n  <div class=\"fieldWrapper\">\n    {{ field.errors }}\n    {{ field.label_tag }} {{ field }}\n  </div>\n{% endfor %}\n",
                 "legend_test.html" => "{% for field in form %}\n  {% if field.widget_type == 'radioselect' %}\n    {{ field.legend_tag }}\n  {% else %}\n    {{ field.label_tag }}\n  {% endif %}\n{% endfor %}\n",
                 "label_only.html" => "{% if use_tag %}<{{ tag }} data-custom{% include 'django/forms/attrs.html' %}>[{{ label }}]</{{ tag }}>{% else %}[{{ label }}]{% endif %}",
                 "formset_snippet.html" => "<section>{{ formset.management_form }}{% for form in formset %}<article>{{ form.as_p }}</article>{% endfor %}</section>"]
    write(joinpath(RND_TPL, "forms_tests", n), src)
end
"Settings for these tests: their templates first."
rnd_settings(f; kw...) = override_settings(f; TEMPLATE_DIRS = [RND_TPL], kw...)

# (Juango's CharField has max_length = 255 by default; Django's none)
RndPerson(data = nothing; kw...) = Form(Pair{Symbol,Any}[:first_name => CharField(max_length = nothing)]; data, kw...)
RndFramework(data = nothing; kw...) = Form(Pair{Symbol,Any}[:name => CharField(),
                                                            :language => ChoiceField(["P" => "Python", "J" => "Java"]; widget = RadioSelect())]; data, kw...)

@testset "django forms_tests: test_renderers (DjangoTemplates, TemplatesSetting)" begin
    rnd_settings() do
        # SharedTests.test_installed_apps_template_found (here a TEMPLATE_DIRS template)
        for r in (Juango.DjangoTemplates(), Juango.TemplatesSetting())
            t = Juango.get_template(r, "forms_tests/custom_widget.html")
            @test t.origin == joinpath(RND_TPL, "forms_tests", "custom_widget.html")
            @test Juango.render(r, "forms_tests/custom_widget.html", Dict()) == "<input type=\"text\" name=\"custom\">"    # (stripped)
        end
        # Django's own templates come from Juango's copies
        t = Juango.get_template(Juango.DjangoTemplates(), "django/forms/widgets/text.html")
        @test endswith(t.origin, joinpath("templates", "django", "forms", "widgets", "text.html"))
    end
end

@testset "django forms_tests: test_forms RendererTests" begin
    # test_default (a form without its own renderer has FORM_RENDERER's when it renders: form_renderer(form))
    @test RndPerson().renderer === nothing && Juango.form_renderer(RndPerson()) == Juango.get_default_renderer() == Juango.DjangoTemplates()
    custom = Juango.DjangoTemplates(form_template_name = "forms_tests/form_snippet.html", field_template_name = "forms_tests/custom_field.html")
    # test_kwarg_instance, test_kwarg_class
    @test RndPerson(renderer = custom).renderer === custom
    @test RndPerson(renderer = Juango.TemplatesSetting).renderer isa Juango.TemplatesSetting
    # FORM_RENDERER: a renderer, a type, or Django's dotted name
    override_settings(FORM_RENDERER = "django.forms.renderers.TemplatesSetting") do
        @test Juango.get_default_renderer() isa Juango.TemplatesSetting && Juango.form_renderer(RndPerson()) isa Juango.TemplatesSetting
    end
    override_settings(FORM_RENDERER = Juango.TemplatesSetting) do
        @test Juango.get_default_renderer() isa Juango.TemplatesSetting
    end
    override_settings(FORM_RENDERER = custom) do
        @test Juango.get_default_renderer() === custom
    end
    # test_get_context_errors (the context's parts)
    f = RndFramework(Dict("name" => ""))
    ctx = Juango.get_context(f)
    @test ctx["form"] === f && length(ctx["fields"]) == 2 && isempty(ctx["hidden_fields"])
    bf, errs = ctx["fields"][1]
    @test bf.field.name === :name && collect(errs) == ["This field is required."]
    @test ctx["errors"] isa Juango.ErrorList && isempty(ctx["errors"])
end

@testset "django forms_tests: test_forms template_name, field templates, OverrideTests" begin
    rnd_settings() do
        # test_custom_field_template
        f = Form(Pair{Symbol,Any}[:first_name => CharField(max_length = nothing, template_name = "forms_tests/custom_field.html")])
        @test rnd_html_eq(render(f), "<div><label for=\"id_first_name\">First name:</label><p>Custom Field</p>" *
                                     "<input type=\"text\" name=\"first_name\" required id=\"id_first_name\"></div>")
        # test_custom_field_render_template
        f = RndPerson()
        @test rnd_html_eq(render(f[:first_name]; template_name = "forms_tests/custom_field.html"),
                          "<label for=\"id_first_name\">First name:</label><p>Custom Field</p>" *
                          "<input type=\"text\" name=\"first_name\" required id=\"id_first_name\">")
        custom = Juango.DjangoTemplates(form_template_name = "forms_tests/form_snippet.html", field_template_name = "forms_tests/custom_field.html")
        override_settings(FORM_RENDERER = custom) do
            # test_custom_renderer_template_name
            @test rnd_html_eq(render(Template("{{ form }}"), Dict("form" => RndPerson())),
                              "<div class=\"fieldWrapper\"><label for=\"id_first_name\">First name:</label>\n" *
                              "<input type=\"text\" name=\"first_name\" required id=\"id_first_name\"></div>")
            # test_custom_renderer_field_template_name
            @test rnd_html_eq(render(Template("{{ form.first_name.as_field_group }}"), Dict("form" => RndPerson())),
                              "<label for=\"id_first_name\">First name:</label>\n<p>Custom Field</p>\n" *
                              "<input type=\"text\" name=\"first_name\" required id=\"id_first_name\">")
        end
        # test_per_form_template_name
        @test rnd_html_eq(render(Template("{{ form }}"), Dict("form" => RndPerson(template_name = "forms_tests/form_snippet.html"))),
                          "<div class=\"fieldWrapper\"><label for=\"id_first_name\">First name:</label>\n" *
                          "<input type=\"text\" name=\"first_name\" required id=\"id_first_name\"></div>")
        @test render(Template("{{ form.template_name }}"), Dict("form" => RndPerson(template_name = "forms_tests/form_snippet.html"))) ==
              "forms_tests/form_snippet.html"
        @test render(Template("{{ form.template_name }}"), Dict("form" => RndPerson())) == "django/forms/div.html"
        # test_legend_tag
        f = RndFramework(template_name = "forms_tests/legend_test.html", required_css_class = "required")
        @test rnd_html_eq(string(render(Template("{{ form }}"), Dict("form" => f))),
                          "<label for=\"id_name\" class=\"required\">Name:</label><legend class=\"required\">Language:</legend>")
        # test_cyclic_context_boundfield_render (a template_name_label renders) and template_name_label's context
        f = RndPerson(template_name_label = "forms_tests/label_only.html")
        @test rnd_html_eq(Juango.label_tag(f[:first_name]), "<label data-custom for=\"id_first_name\">[First name:]</label>")
        @test occursin("<label data-custom for=\"id_first_name\">[First name:]</label>", string(as_div(f)))
        @test Juango.label_tag(RndPerson(auto_id = false, template_name_label = "forms_tests/label_only.html")[:first_name]) == "[First name:]"
        # template_name_p ... per form
        f = RndPerson(template_name_p = "forms_tests/form_snippet.html")
        @test occursin("fieldWrapper", string(as_p(f))) && !occursin("fieldWrapper", string(as_div(f)))
        # render(form; context) replaces the context
        @test strip(string(render(RndPerson(); template_name = "forms_tests/custom_widget.html", context = Dict()))) == "<input type=\"text\" name=\"custom\">"
    end
end

# A form with one of most kinds of field, bound with errors, to render with Juango's Julia code and with
# Django's templates (through the template engine): the same HTML.
RndAll(data = nothing; kw...) = Form(Pair{Symbol,Any}[
    :name => CharField(max_length = 10, help_text = "Your <b>name</b>"),
    :email => EmailField(required = false),
    :age => IntegerField(min_value = 0),
    :agree => BooleanField(),
    :bio => CharField(widget = :textarea, required = false),
    :color => ChoiceField(["r" => "Red", "g" => "Green"]),
    :lang => ChoiceField(["P" => "Python", "J" => "Java"]; widget = RadioSelect()),
    :tags => MultipleChoiceField(["a" => "A", "b" => "B"]; widget = CheckboxSelectMultiple(), required = false),
    :when => DateField(required = false),
    :secret => CharField(widget = :hidden, required = false),
    :token => CharField(widget = :hidden)]; data, kw...)

@testset "Django's form templates through the template engine give Juango's HTML (#509)" begin
    for f in (RndAll(), RndAll(Dict("name" => "far too long name", "age" => "-1", "lang" => "P", "tags" => ["a"]);
                               required_css_class = "req", error_css_class = "err"),
              RndAll(auto_id = false), RndPerson(), Form(Pair{Symbol,Any}[:h => CharField(widget = :hidden)]),
              Form(Pair{Symbol,Any}[:h => CharField(widget = :hidden)]; data = Dict{String,Any}()))
        is_valid(f)
        f.data === nothing || add_error!(f, nothing, "A form error.")
        ctx = () -> Juango.get_context(f)
        @test rnd_html_eq(render(f; context = ctx()), as_div(f))
        @test rnd_html_eq(render(f; template_name = "django/forms/p.html", context = ctx()), as_p(f))
        @test rnd_html_eq(render(f; template_name = "django/forms/ul.html", context = ctx()), as_ul(f))
        @test rnd_html_eq(render(f; template_name = "django/forms/table.html", context = ctx()), as_table(f))
        for bf in f
            Juango.is_hidden_field(bf.field) && continue
            @test rnd_html_eq(render(bf; context = Dict{String,Any}("field" => bf)), as_field_group(bf))
        end
    end
    RndFS = formset_factory(RndPerson; extra = 2)
    fs = RndFS()
    @test rnd_html_eq(render(fs; context = Juango.get_context(fs)), as_div(fs))
    for k in ("p", "ul", "table")
        @test rnd_html_eq(render(fs; template_name = "django/forms/formsets/$k.html", context = Juango.get_context(fs)),
                          getfield(Juango, Symbol("as_", k))(fs))
    end
    # an error list
    e = Juango.ErrorList(["one", "<two>"]; error_class = "nonfield")
    @test rnd_html_eq(Juango.render(Juango.DjangoTemplates(), "django/forms/errors/list/default.html",
                                    Dict("errors" => e, "error_class" => Juango.error_list_class(e))), Juango.__html__(e))
    e = Juango.ErrorList(["x"]; id = "id_name_error")
    @test Juango.render(Juango.DjangoTemplates(), "django/forms/errors/list/ul.html", Dict("errors" => e, "error_class" => "errorlist")) ==
          Juango.__html__(e) == "<ul class=\"errorlist\" id=\"id_name_error\"><li>x</li></ul>"
end

@testset "django forms_tests: test_forms test_help_text_html_safe, test_only_hidden_fields, checkboxes after their labels (#509)" begin
    # test_help_text_html_safe: help_text isn't escaped (Django's templates show it |safe)
    p = Form(Pair{Symbol,Any}[:username => CharField(max_length = 10, help_text = "e.g., user@example.com"),
                              :password => CharField(max_length = nothing, widget = :password, help_text = "Help text is <strong>escaped</strong>.")];
             auto_id = false)
    @test rnd_html_eq(as_ul(p), "<li>Username: <input type=\"text\" name=\"username\" maxlength=\"10\" required>" *
                                "<span class=\"helptext\">e.g., user@example.com</span></li>" *
                                "<li>Password: <input type=\"password\" name=\"password\" required>" *
                                "<span class=\"helptext\">Help text is <strong>escaped</strong>.</span></li>")
    @test rnd_html_eq(as_p(p), "<p>Username: <input type=\"text\" name=\"username\" maxlength=\"10\" required>" *
                               "<span class=\"helptext\">e.g., user@example.com</span></p>" *
                               "<p>Password: <input type=\"password\" name=\"password\" required>" *
                               "<span class=\"helptext\">Help text is <strong>escaped</strong>.</span></p>")
    @test rnd_html_eq(as_table(p), "<tr><th>Username:</th><td><input type=\"text\" name=\"username\" maxlength=\"10\" required><br>" *
                                   "<span class=\"helptext\">e.g., user@example.com</span></td></tr>" *
                                   "<tr><th>Password:</th><td><input type=\"password\" name=\"password\" required><br>" *
                                   "<span class=\"helptext\">Help text is <strong>escaped</strong>.</span></td></tr>")
    # test_only_hidden_fields
    f = Form(Pair{Symbol,Any}[:data => IntegerField(widget = HiddenInput())]; data = Dict{String,Any}())
    @test rnd_html_eq(as_p(f), "<ul class=\"errorlist nonfield\"><li>(Hidden field data) This field is required.</li></ul>\n<p> " *
                               "<input type=\"hidden\" name=\"data\" id=\"id_data\"></p>")
    @test rnd_html_eq(as_table(f), "<tr><td colspan=\"2\"><ul class=\"errorlist nonfield\"><li>(Hidden field data) This field is required.</li></ul>" *
                                   "<input type=\"hidden\" name=\"data\" id=\"id_data\"></td></tr>")
    # a checkbox's row has the label first, as every other (Django's p.html and ul.html)
    f = Form(Pair{Symbol,Any}[:agree => BooleanField()])
    @test string(as_p(f)) == "<p><label for=\"id_agree\">Agree:</label> <input type=\"checkbox\" name=\"agree\" id=\"id_agree\" required></p>"
    @test string(as_ul(f)) == "<li><label for=\"id_agree\">Agree:</label> <input type=\"checkbox\" name=\"agree\" id=\"id_agree\" required></li>"
end

@testset "django widget_tests: each widget through Django's templates (WidgetTest's template renderer)" begin
    W = Juango
    cases = Any[(W.TextInput(), "email", "test@example.com"), (W.TextInput(attrs = Dict("class" => "fun", "disabled" => true)), "x", "a\"b"),
                (W.NumberInput(), "n", 3), (W.EmailInput(), "e", nothing), (W.URLInput(), "u", "http://x"), (W.PasswordInput(), "p", "secret"),
                (W.HiddenInput(), "h", "v"), (W.MultipleHiddenInput(), "mh", ["a", "b"]), (W.DateInput(), "d", Date(2007, 9, 17)),
                (W.DateTimeInput(), "dt", DateTime(2007, 9, 17, 12, 51)), (W.TimeInput(), "t", Time(12, 51)), (W.CheckboxInput(), "c", true),
                (W.Textarea(), "msg", "value"), (W.Textarea(), "msg", nothing), (W.FileInput(), "f", nothing),
                (W.Select(choices = ["J" => "John", "P" => "Paul"]), "beatle", "J"),
                (W.Select(choices = ["" => "---", "Audio" => ["v" => "Vinyl", "c" => "CD"], "u" => "Unknown"]), "media", "c"),
                (W.SelectMultiple(choices = ["J" => "John", "P" => "Paul", "G" => "George"]), "beatles", ["J", "G"]),
                (W.NullBooleanSelect(), "nb", true), (W.RadioSelect(choices = ["J" => "John", "P" => "Paul"]), "beatle", "P"),
                (W.RadioSelect(choices = ["J" => "John", "P" => "Paul"], attrs = Dict("id" => "foo", "class" => "bar")), "beatle", "P"),
                (W.CheckboxSelectMultiple(choices = ["J" => "John", "P" => "Paul", "Group" => ["G" => "George", "R" => "Ringo"]]), "beatles", ["J", "R"]),
                (W.SplitDateTimeWidget(), "when", DateTime(2006, 1, 10, 7, 30)), (W.SplitHiddenDateTimeWidget(), "when", DateTime(2006, 1, 10, 7, 30)),
                (W.SelectDateWidget(years = 2007:2009), "mydate", Date(2008, 4, 1))]
    for (w, name, value) in cases
        ctx = W.get_context(w, name, value)["widget"]
        viatemplate = W.render(W.get_template(W.DjangoTemplates(), ctx["template_name"]), Dict{String,Any}("widget" => ctx))
        @test rnd_html_eq(viatemplate, W.render(w, name, value))
    end
end

@testset "TemplatesSetting: a project's django/forms/... templates replace Juango's (#509)" begin
    dir = mktempdir()
    mkpath(joinpath(dir, "django", "forms", "widgets")); mkpath(joinpath(dir, "django", "forms", "errors", "list"))
    write(joinpath(dir, "django", "forms", "widgets", "text.html"),
          "<input class=\"mine\" type=\"{{ widget.type }}\" name=\"{{ widget.name }}\"{% if widget.value != None %} value=\"{{ widget.value }}\"{% endif %}{% include \"django/forms/widgets/attrs.html\" %}>")
    write(joinpath(dir, "django", "forms", "widgets", "select_option.html"),
          "<option data-mine value=\"{{ widget.value|stringformat:'s' }}\"{% include \"django/forms/widgets/attrs.html\" %}>{{ widget.label }}</option>")
    write(joinpath(dir, "django", "forms", "label.html"), "{% if use_tag %}<{{ tag }} data-mine{% include 'django/forms/attrs.html' %}>{{ label }}</{{ tag }}>{% else %}{{ label }}{% endif %}")
    write(joinpath(dir, "django", "forms", "errors", "list", "ul.html"),
          "{% if errors %}<div class=\"{{ error_class }}\"{% if errors.field_id %} id=\"{{ errors.field_id }}_error\"{% endif %}>{% for e in errors %}<p>{{ e }}</p>{% endfor %}</div>{% endif %}")
    write(joinpath(dir, "django", "forms", "field.html"), "<span class=\"grp\">{{ field.label_tag }}{{ field.errors }}{{ field }}</span>")
    mkpath(joinpath(dir, "django", "forms", "formsets"))
    write(joinpath(dir, "django", "forms", "formsets", "div.html"), "<fieldset>{{ formset.management_form }}{% for form in formset %}{{ form }}{% endfor %}</fieldset>")
    sel = Form(Pair{Symbol,Any}[:c => ChoiceField(["r" => "Red"])])
    override_settings(TEMPLATE_DIRS = [dir]) do
        # DjangoTemplates (the default): Juango's own come first, as Django's
        plain = string(as_div(RndPerson(Dict("first_name" => ""))))
        @test !occursin("mine", plain) && !occursin("grp", plain) && occursin("<ul class=\"errorlist\"", plain)
        @test string(Juango.render(TextInput(), "q", "v")) == "<input type=\"text\" name=\"q\" value=\"v\">"
        override_settings(FORM_RENDERER = Juango.TemplatesSetting()) do
            f = RndPerson(Dict("first_name" => ""))
            out = string(as_div(f))
            # the field's widget (Juango's own CharField), its label, its errors and its group are the project's
            @test occursin("<input class=\"mine\" type=\"text\" name=\"first_name\"", out) && occursin("aria-invalid=\"true\"", out)
            @test occursin("<label data-mine for=\"id_first_name\">First name:</label>", out)
            @test occursin("<div class=\"errorlist\" id=\"id_first_name_error\"><p>This field is required.</p></div>", out)
            @test occursin("<div class=\"errorlist\" id=\"id_first_name_error\"><p>This field is required.</p></div><p><label data-mine", string(as_p(f)))
            f2 = RndPerson(Dict("first_name" => "x")); is_valid(f2); add_error!(f2, nothing, "Whole form.")
            @test startswith(string(as_p(f2)), "<div class=\"errorlist nonfield\"><p>Whole form.</p></div>")
            @test occursin("<div><span class=\"grp\">", out)
            # a widget value renders with the project's template too
            @test startswith(string(Juango.render(TextInput(), "q", "v")), "<input class=\"mine\" type=\"text\" name=\"q\" value=\"v\"")
            @test occursin("<option data-mine value=\"r\">Red</option>", string(as_p(sel)))
            # p and table layouts aren't replaced: Juango's, with the project's widgets
            @test occursin("<p><label data-mine", string(as_p(f)))
            # a formset's template
            fs = formset_factory(RndPerson; extra = 1)()
            @test startswith(string(render(fs)), "<fieldset><input type=\"hidden\" name=\"form-TOTAL_FORMS\"")
        end
        # a form's own renderer: its fields and widgets only
        f = RndPerson(renderer = Juango.TemplatesSetting())
        @test occursin("class=\"mine\"", string(as_div(f))) && occursin("class=\"mine\"", string(render(Template("{{ form }}"), Dict("form" => f))))
        @test !occursin("class=\"mine\"", string(as_div(RndPerson())))
        @test occursin("class=\"mine\"", string(Juango.render(TextInput(), "q", nothing; renderer = Juango.TemplatesSetting())))
        # a formset's renderer reaches its forms
        fs = formset_factory(RndPerson; extra = 1, renderer = Juango.TemplatesSetting())()
        @test occursin("class=\"mine\"", string(as_p(fs))) && fs.forms[1].renderer isa Juango.TemplatesSetting
    end
end

@testset "formsets: template_name, template_name_p ... (#509)" begin
    rnd_settings() do
        FS = formset_factory(RndPerson; extra = 1, template_name = "forms_tests/formset_snippet.html")
        out = string(render(Template("{{ fs }}"), Dict("fs" => FS())))
        @test startswith(out, "<section><input type=\"hidden\" name=\"form-TOTAL_FORMS\"") && occursin("<article><p><label for=\"id_form-0-first_name\">", out)
        @test string(as_div(FS())) == string(Juango.builtin_as_div(FS()))       # (as_div keeps its own)
        FS2 = formset_factory(RndPerson; extra = 1, template_name_p = "forms_tests/formset_snippet.html")
        @test startswith(string(as_p(FS2())), "<section>") && !startswith(string(render(FS2())), "<section>")
        @test render(Template("{{ fs.template_name }}"), Dict("fs" => FS2())) == "django/forms/formsets/div.html"
    end
end
