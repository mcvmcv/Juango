# Django's widget tests, ported (#227, #233): tests/forms_tests/widget_tests, against Juango's widgets that
# render on their own: render(TextInput(), "email", value; attrs), format_value, value_from_datadict,
# value_omitted_from_data, use_required_attribute, id_for_label, optgroups and get_context.
# julia --project=test test/django_widgets.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment. Left out: the Jinja2 renderer (Juango has one template
# engine), lazy translation objects, and the localized-date tests of SelectDateWidget for languages
# whose DATE_FORMAT Juango doesn't carry.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
using Dates

const DW = Juango
wheq(a, b) = try assert_html_equal(a, b) catch e; e isa AssertionError ? false : rethrow() end
"Django's check_html: the widget's HTML compared with `html` as HTML (`strict`: as text)."
function ch(w, name, value, html; attrs = nothing, strict = false)
    out = DW.render(w, name, value; attrs).s
    ok = strict ? out == html : wheq(out, html)
    ok || println("check_html mismatch for ", typeof(w), ":\n", out, "\n---- expected:\n", html)
    ok
end
const BEATLES = ["J" => "John", "P" => "Paul", "G" => "George", "R" => "Ringo"]
struct FakeFieldFile
    url::String
end
FakeFieldFile() = FakeFieldFile("something")
Juango.display_string(f::FakeFieldFile) = f.url
struct StrangeFieldFile
    url::String
end
Juango.display_string(::StrangeFieldFile) = """something<div onclick="alert('oops')">.jpg"""

@testset "django widgets: Widget, Input, TextInput" begin
    # WidgetTests.test_format_value
    w = Juango.Widget()
    @test DW.format_value(w, nothing) === nothing
    @test DW.format_value(w, "") === nothing
    @test DW.format_value(w, Juango.DB_DEFAULT) === nothing
    @test DW.format_value(w, "español") == "español"
    @test DW.format_value(w, 42.5) == "42.5"
    # test_value_omitted_from_data
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === true
    @test DW.value_omitted_from_data(w, Dict("field" => "value"), Dict(), "field") === false
    # test_no_trailing_newline_in_attrs, test_attr_false_not_rendered
    @test ch(DW.Input(), "name", "value", """<input type="None" name="name" value="value">"""; strict = true)
    @test ch(DW.Input(), "name", "value", """<input type="None" name="name" value="value">"""; attrs = Dict("readonly" => false))
    # InputTests.test_attrs_with_type
    attrs = Dict("type" => "date")
    widget = DW.Input(attrs)
    @test ch(widget, "name", "value", """<input type="date" name="name" value="value">""")
    @test ch(DW.Input(attrs), "name", "value", """<input type="date" name="name" value="value">""")
    attrs["type"] = "number"          # (doesn't change the widget's type)
    @test ch(widget, "name", "value", """<input type="date" name="name" value="value">""")

    t = TextInput()
    # TextInputTest.test_render, test_render_none, test_render_value, test_render_boolean
    @test ch(t, "email", "", """<input type="text" name="email">""")
    @test ch(t, "email", nothing, """<input type="text" name="email">""")
    @test ch(t, "email", "test@example.com", """<input type="text" name="email" value="test@example.com">""")
    @test ch(t, "get_spam", false, """<input type="text" name="get_spam" value="False">""")
    @test ch(t, "get_spam", true, """<input type="text" name="get_spam" value="True">""")
    # test_render_quoted
    @test ch(t, "email", "some \"quoted\" & ampersanded value",
             """<input type="text" name="email" value="some &quot;quoted&quot; &amp; ampersanded value">""")
    # test_render_custom_attrs, test_render_unicode
    @test ch(t, "email", "test@example.com", """<input type="text" name="email" value="test@example.com" class="fun">"""; attrs = Dict("class" => "fun"))
    @test ch(t, "email", "ŠĐĆŽćžšđ", """<input type="text" name="email" value="ŠĐĆŽćžšđ" class="fun">"""; attrs = Dict("class" => "fun"))
    # test_constructor_attrs
    widget = TextInput(attrs = Dict("class" => "fun", "type" => "email"))
    @test ch(widget, "email", "", """<input type="email" class="fun" name="email">""")
    @test ch(widget, "email", "foo@example.com", """<input type="email" class="fun" value="foo@example.com" name="email">""")
    # test_attrs_precedence
    @test ch(TextInput(attrs = Dict("class" => "pretty")), "email", "", """<input type="text" class="special" name="email">""";
             attrs = Dict("class" => "special"))
    # test_attrs_safestring
    @test ch(TextInput(attrs = Dict("onBlur" => mark_safe("function('foo')"))), "email", "",
             """<input onBlur="function('foo')" type="text" name="email">""")
    # test_use_required_attribute
    @test DW.use_required_attribute(t, nothing) === true
    @test DW.use_required_attribute(t, "") === true
    @test DW.use_required_attribute(t, "resume.txt") === true
    # test_fieldset
    f = Form([:field => CharField(widget = TextInput())])
    @test DW.use_fieldset(t) === false
    @test wheq(as_div(f).s, """<div><label for="id_field">Field:</label><input type="text" name="field" required id="id_field" maxlength="255"></div>""")
end

@testset "django widgets: NumberInput, EmailInput, URLInput, ColorInput, SearchInput, TelInput, PasswordInput, HiddenInput" begin
    # NumberInputTests.test_attrs_not_localized
    @test ch(NumberInput(Dict("max" => 12345, "min" => 1234, "step" => 9999)), "name", "value",
             """<input type="number" name="name" value="value" max="12345" min="1234" step="9999">""")
    # EmailInput, URLInput, ColorInput, SearchInput, TelInput: test_render
    @test ch(EmailInput(), "email", "", """<input type="email" name="email">""")
    @test ch(URLInput(), "url", "", """<input type="url" name="url">""")
    @test ch(ColorInput(), "color", "", """<input type="color" name="color">""")
    @test ch(SearchInput(), "search", "", """<input type="search" name="search">""")
    @test ch(TelInput(), "telephone", "", """<input type="tel" name="telephone">""")
    # PasswordInputTest.test_render, test_render_ignore_value, test_render_value_true
    @test ch(PasswordInput(), "password", "", """<input type="password" name="password">""")
    @test ch(PasswordInput(), "password", "secret", """<input type="password" name="password">""")
    w = PasswordInput(render_value = true)
    @test ch(w, "password", "", """<input type="password" name="password">""")
    @test ch(w, "password", nothing, """<input type="password" name="password">""")
    @test ch(w, "password", "test@example.com", """<input type="password" name="password" value="test@example.com">""")
    # HiddenInputTest.test_render, test_use_required_attribute, test_fieldset
    @test ch(HiddenInput(), "email", "", """<input type="hidden" name="email">""")
    @test DW.use_required_attribute(HiddenInput(), nothing) === false
    @test DW.use_required_attribute(HiddenInput(), "") === false
    @test DW.use_required_attribute(HiddenInput(), "foo") === false
    @test DW.is_hidden(HiddenInput()) && !DW.is_hidden(TextInput())
    f = Form([:field => CharField(widget = HiddenInput())])
    @test wheq(as_div(f).s, """<input type="hidden" name="field" id="id_field">""")
end

@testset "django widgets: MultipleHiddenInput" begin
    w = MultipleHiddenInput()
    # test_render_single, test_render_multiple, test_render_attrs, test_render_attrs_multiple
    @test ch(w, "email", Any[], "")
    @test ch(w, "email", nothing, "")
    @test ch(w, "email", ["test@example.com"], """<input type="hidden" name="email" value="test@example.com">""")
    @test ch(w, "email", ["test@example.com", "foo@example.com"],
             """<input type="hidden" name="email" value="test@example.com"><input type="hidden" name="email" value="foo@example.com">""")
    @test ch(w, "email", ["test@example.com"], """<input type="hidden" name="email" value="test@example.com" class="fun">""";
             attrs = Dict("class" => "fun"))
    @test ch(w, "email", ["test@example.com", "foo@example.com"],
             """<input type="hidden" name="email" value="test@example.com" class="fun"><input type="hidden" name="email" value="foo@example.com" class="fun">""";
             attrs = Dict("class" => "fun"))
    # test_constructor_attrs, test_attrs_precedence
    @test ch(MultipleHiddenInput(attrs = Dict("class" => "fun")), "email", ["foo@example.com"],
             """<input type="hidden" class="fun" value="foo@example.com" name="email">""")
    @test ch(MultipleHiddenInput(attrs = Dict("class" => "pretty")), "email", ["foo@example.com"],
             """<input type="hidden" class="special" value="foo@example.com" name="email">"""; attrs = Dict("class" => "special"))
    # test_render_increment_id
    @test ch(w, "letters", ["a", "b", "c"],
             """<input type="hidden" name="letters" value="a" id="hideme_0"><input type="hidden" name="letters" value="b" id="hideme_1"><input type="hidden" name="letters" value="c" id="hideme_2">""";
             attrs = Dict("id" => "hideme"))
    # test_value_from_datadict (a QueryDict's every value)
    @test DW.value_from_datadict(w, Juango.QueryDict("letters=a&letters=b"), nothing, "letters") == ["a", "b"]
    @test DW.value_from_datadict(w, Dict("letters" => ["a"]), nothing, "letters") == ["a"]
end

@testset "django widgets: FileInput, ClearableFileInput" begin
    w = FileInput()
    # FileInputTest.test_render: a file input never shows a value
    @test ch(w, "email", "test@example.com", """<input type="file" name="email">""")
    @test ch(w, "email", "", """<input type="file" name="email">""")
    @test ch(w, "email", nothing, """<input type="file" name="email">""")
    # test_value_omitted_from_data
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === true
    @test DW.value_omitted_from_data(w, Dict(), Dict("field" => "value"), "field") === false
    # test_use_required_attribute
    @test DW.use_required_attribute(w, nothing) === true
    @test DW.use_required_attribute(w, "resume.txt") === false
    # test_multiple_error, test_value_from_datadict_multiple
    @test_throws ArgumentError FileInput(attrs = Dict("multiple" => true))
    mw = FileInput(allow_multiple_selected = true)
    @test ch(mw, "myfile", nothing, """<input type="file" name="myfile" multiple>""")
    @test DW.value_from_datadict(mw, Dict(), Dict("myfile" => ["a.txt", "b.txt"]), "myfile") == ["a.txt", "b.txt"]
    @test DW.value_from_datadict(w, Dict(), Dict("myfile" => "a.txt"), "myfile") == "a.txt"

    c = ClearableFileInput()
    # ClearableFileInputTest.test_clear_input_renders
    @test ch(c, "myfile", FakeFieldFile(), """Currently: <a href="something">something</a>
        <input type="checkbox" name="myfile-clear" id="myfile-clear_id">
        <label for="myfile-clear_id">Clear</label><br>
        Change: <input type="file" name="myfile">""")
    # test_html_escaped
    @test ch(ClearableFileInput(), "my<div>file", StrangeFieldFile("something?chapter=1&sect=2&copy=3&lang=en"), """
        Currently:
        <a href="something?chapter=1&amp;sect=2&amp;copy=3&amp;lang=en">something&lt;div onclick=&quot;alert(&#x27;oops&#x27;)&quot;&gt;.jpg</a>
        <input type="checkbox" name="my&lt;div&gt;file-clear" id="my&lt;div&gt;file-clear_id">
        <label for="my&lt;div&gt;file-clear_id">Clear</label><br>
        Change: <input type="file" name="my&lt;div&gt;file">""")
    # test_clear_input_renders_only_if_not_required
    r = ClearableFileInput()
    r.is_required = true
    @test ch(r, "myfile", FakeFieldFile(), """Currently: <a href="something">something</a> <br>
        Change: <input type="file" name="myfile">""")
    # test_clear_input_renders_only_if_initial
    @test ch(c, "myfile", nothing, """<input type="file" name="myfile">""")
    # test_render_disabled
    @test ch(c, "myfile", FakeFieldFile(), """Currently: <a href="something">something</a><input type="checkbox" name="myfile-clear"
        id="myfile-clear_id" disabled><label for="myfile-clear_id">Clear</label><br>Change: <input type="file" name="myfile" disabled>""";
        attrs = Dict("disabled" => true))
    # test_render_checked
    k = ClearableFileInput()
    k.checked = true
    @test ch(k, "myfile", FakeFieldFile(), """Currently: <a href="something">something</a><input type="checkbox" name="myfile-clear"
        id="myfile-clear_id" checked><label for="myfile-clear_id">Clear</label><br>Change: <input type="file" name="myfile" checked>""")
    # test_render_no_disabled
    @test DW.get_context(c, "myfile", FakeFieldFile())["widget"]["attrs"]["disabled"] === false
    # test_clear_input_checked_returns_false
    @test DW.value_from_datadict(ClearableFileInput(), Dict("myfile-clear" => "on"), Dict(), "myfile") === false
    @test k.checked === true          # (the widget remembers it was ticked)
    # test_clear_input_checked_returns_false_only_if_not_required
    r = ClearableFileInput()
    r.is_required = true
    @test DW.value_from_datadict(r, Dict("myfile-clear" => "on"), Dict("myfile" => "new.txt"), "myfile") == "new.txt"
    # a new file and "Clear" contradict each other
    @test DW.value_from_datadict(ClearableFileInput(), Dict("myfile-clear" => "on"), Dict("myfile" => "new.txt"), "myfile") === DW.FILE_INPUT_CONTRADICTION
    # test_value_omitted_from_data
    @test DW.value_omitted_from_data(c, Dict(), Dict(), "field") === true
    @test DW.value_omitted_from_data(c, Dict(), Dict("field" => "x"), "field") === false
    @test DW.value_omitted_from_data(c, Dict("field-clear" => "y"), Dict(), "field") === false
    # test_use_required_attribute
    @test DW.use_required_attribute(c, nothing) === true
    @test DW.use_required_attribute(c, "resume.txt") === false
    # test_format_value: only a file with a URL is shown
    @test DW.format_value(c, nothing) === nothing
    @test DW.format_value(c, "") === nothing
    @test DW.format_value(c, FakeFieldFile()) isa FakeFieldFile
end

@testset "django widgets: Textarea" begin
    w = Textarea()
    # TextareaTest.test_render, test_render_required, test_render_empty, test_render_none
    @test ch(w, "msg", "value", """<textarea rows="10" cols="40" name="msg">value</textarea>""")
    r = Textarea()
    r.is_required = true
    @test ch(r, "msg", "value", """<textarea rows="10" cols="40" name="msg">value</textarea>""")
    @test ch(w, "msg", "", """<textarea rows="10" cols="40" name="msg"></textarea>""")
    @test ch(w, "msg", nothing, """<textarea rows="10" cols="40" name="msg"></textarea>""")
    # test_escaping, test_mark_safe
    @test ch(w, "msg", "some \"quoted\" & ampersanded value",
             """<textarea rows="10" cols="40" name="msg">some &quot;quoted&quot; &amp; ampersanded value</textarea>""")
    @test ch(w, "msg", mark_safe("pre &quot;quoted&quot; value"), """<textarea rows="10" cols="40" name="msg">pre &quot;quoted&quot; value</textarea>""")
    # the constructor's rows and cols replace the defaults
    @test ch(Textarea(Dict("rows" => 3)), "msg", "", """<textarea rows="3" cols="40" name="msg"></textarea>""")
    # a hidden one (Django's textarea template: `hidden` when the widget is)
    h = Textarea()
    h.input_type = "hidden"
    @test occursin(" hidden>", DW.render(h, "msg", "").s)
end

@testset "django widgets: DateInput, DateTimeInput, TimeInput" begin
    # DateInputTest.test_render_none, test_render_value, test_format, test_string
    @test ch(DateInput(), "date", nothing, """<input type="text" name="date">""")
    d = Date(2007, 9, 17)
    @test ch(DateInput(), "date", d, """<input type="text" name="date" value="2007-09-17">""")
    @test ch(DateInput(), "date", "2007-09-17", """<input type="text" name="date" value="2007-09-17">""")
    @test ch(DateInput(format = "%d/%m/%Y"), "date", d, """<input type="text" name="date" value="17/09/2007">""")
    @test ch(DateInput(attrs = Dict("type" => "date"), format = "%Y-%m-%d"), "date", d, """<input type="date" name="date" value="2007-09-17">""")
    # DateTimeInputTest.test_render_none, test_render_value, test_render_formatted
    @test ch(DateTimeInput(), "date", nothing, """<input type="text" name="date">""")
    dt = DateTime(2007, 9, 17, 12, 51, 34)
    @test ch(DateTimeInput(), "date", dt, """<input type="text" name="date" value="2007-09-17 12:51:34">""")
    @test ch(DateTimeInput(), "date", DateTime(2007, 9, 17, 12, 51), """<input type="text" name="date" value="2007-09-17 12:51:00">""")
    @test ch(DateTimeInput(format = "%d/%m/%Y %H:%M"), "date", dt, """<input type="text" name="date" value="17/09/2007 12:51">""")
    # TimeInputTest.test_render_none, test_render_value, test_string, test_format
    @test ch(TimeInput(), "time", nothing, """<input type="text" name="time">""")
    @test ch(TimeInput(), "time", Time(12, 51, 34), """<input type="text" name="time" value="12:51:34">""")
    @test ch(TimeInput(), "time", Time(12, 51), """<input type="text" name="time" value="12:51:00">""")
    @test ch(TimeInput(), "time", "13:12:11", """<input type="text" name="time" value="13:12:11">""")
    @test ch(TimeInput(format = "%H:%M"), "time", Time(12, 51, 34), """<input type="text" name="time" value="12:51">""")
    # test_l10n (de-at): the language's first input format
    Juango.with_language("de") do
        @test ch(DateInput(), "date", Date(2007, 9, 17), """<input type="text" name="date" value="17.09.2007">""")
        @test ch(DateTimeInput(), "date", DateTime(2007, 9, 17, 12, 51, 34, 482), """<input type="text" name="date" value="17.09.2007 12:51:34">""")
        @test ch(TimeInput(), "time", Time(12, 51, 34, 482), """<input type="text" name="time" value="12:51:34">""")
    end
end

@testset "django widgets: CheckboxInput" begin
    w = CheckboxInput()
    # test_render_empty, test_render_none, test_render_false, test_render_true, test_render_value, test_render_int
    @test ch(w, "is_cool", "", """<input type="checkbox" name="is_cool">""")
    @test ch(w, "is_cool", nothing, """<input type="checkbox" name="is_cool">""")
    @test ch(w, "is_cool", false, """<input type="checkbox" name="is_cool">""")
    @test ch(w, "is_cool", true, """<input checked type="checkbox" name="is_cool">""")
    @test ch(w, "is_cool", "foo", """<input checked type="checkbox" name="is_cool" value="foo">""")
    @test ch(w, "is_cool", 0, """<input checked type="checkbox" name="is_cool" value="0">""")
    @test ch(w, "is_cool", 1, """<input checked type="checkbox" name="is_cool" value="1">""")
    # test_render_check_test
    g = CheckboxInput(check_test = v -> startswith(v, "hello"))
    @test ch(g, "greeting", "", """<input type="checkbox" name="greeting">""")
    @test ch(g, "greeting", "hello", """<input checked type="checkbox" name="greeting" value="hello">""")
    @test ch(g, "greeting", "hello there", """<input checked type="checkbox" name="greeting" value="hello there">""")
    @test ch(g, "greeting", "hello & goodbye", """<input checked type="checkbox" name="greeting" value="hello &amp; goodbye">""")
    # test_render_check_exception: check_test's errors aren't swallowed
    @test_throws MethodError DW.render(g, "greeting", true)
    # test_value_from_datadict, test_value_from_datadict_string_int
    @test DW.value_from_datadict(w, Dict(), Dict(), "testing") === false
    @test DW.value_from_datadict(w, Dict("testing" => "0"), Dict(), "testing") === true
    @test DW.value_from_datadict(w, Dict("testing" => "false"), Dict(), "testing") === false
    @test DW.value_from_datadict(w, Dict("testing" => "True"), Dict(), "testing") === true
    # test_value_omitted_from_data
    @test DW.value_omitted_from_data(w, Dict("field" => "value"), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === false
    # test_get_context_does_not_mutate_attrs
    attrs = Dict{String,Any}("checked" => false)
    DW.get_context(w, "name", true, attrs)
    @test attrs["checked"] === false
    # test_fieldset
    f = Form([:field => BooleanField(widget = CheckboxInput())])
    @test wheq(DW.self_widget_html(f[:field]), """<input id="id_field" name="field" required type="checkbox">""")
end

@testset "django widgets: ChoiceWidget, Select" begin
    sel = Select(choices = BEATLES)
    # SelectTest.test_render (a Dict's choices too)
    html = """<select name="beatle"><option value="J" selected>John</option><option value="P">Paul</option>
              <option value="G">George</option><option value="R">Ringo</option></select>"""
    @test ch(sel, "beatle", "J", html)
    @test ch(Select(choices = [("J", "John"), ("P", "Paul"), ("G", "George"), ("R", "Ringo")]), "beatle", "J", html)
    # test_render_none, test_render_label_value
    none = """<select name="beatle"><option value="J">John</option><option value="P">Paul</option>
              <option value="G">George</option><option value="R">Ringo</option></select>"""
    @test ch(sel, "beatle", nothing, none)
    @test ch(sel, "beatle", "John", none)
    # test_render_selected: only one option is selected
    @test ch(Select(choices = ["0" => "0", "1" => "1", "2" => "2", "3" => "3", "0" => "extra"]), "choices", "0",
             """<select name="choices"><option value="0" selected>0</option><option value="1">1</option><option value="2">2</option>
                <option value="3">3</option><option value="0">extra</option></select>""")
    # test_constructor_attrs: options don't inherit the select's attributes
    @test ch(Select(attrs = Dict("class" => "super", "id" => "super"), choices = [1 => 1, 2 => 2, 3 => 3]), "num", 2,
             """<select name="num" class="super" id="super"><option value="1">1</option><option value="2" selected>2</option>
                <option value="3">3</option></select>""")
    # test_compare_to_str
    num2 = """<select name="num"><option value="1">1</option><option value="2" selected>2</option><option value="3">3</option></select>"""
    @test ch(Select(choices = ["1" => "1", "2" => "2", "3" => "3"]), "num", 2, num2)
    @test ch(Select(choices = [1 => 1, 2 => 2, 3 => 3]), "num", "2", num2)
    @test ch(Select(choices = [1 => 1, 2 => 2, 3 => 3]), "num", 2, num2)
    # test_choices_constructor_generator: a function's choices, read each time
    gen = Select(choices = () -> [(i, i) for i in 0:4])
    @test ch(gen, "num", 2, """<select name="num"><option value="0">0</option><option value="1">1</option><option value="2" selected>2</option>
                                <option value="3">3</option><option value="4">4</option></select>""")
    @test ch(gen, "num", 3, """<select name="num"><option value="0">0</option><option value="1">1</option><option value="2">2</option>
                                <option value="3" selected>3</option><option value="4">4</option></select>""")
    # test_choices_escaping
    @test ch(Select(choices = ["bad" => "you & me", "good" => mark_safe("you &gt; me")]), "escape", nothing,
             """<select name="escape"><option value="bad">you &amp; me</option><option value="good">you &gt; me</option></select>""")
    # test_choices_unicode
    @test ch(Select(choices = ["ŠĐĆŽćžšđ" => "ŠĐabcĆŽćžšđ", "ćžšđ" => "abcćžšđ"]), "email", "ŠĐĆŽćžšđ",
             """<select name="email"><option value="ŠĐĆŽćžšđ" selected>ŠĐabcĆŽćžšđ</option><option value="ćžšđ">abcćžšđ</option></select>""")
    # test_choices_optgroup, test_choices_select_outer, test_choices_select_inner
    nested = [Select(choices = ["outer1" => "Outer 1", "Group \"1\"" => ["inner1" => "Inner 1", "inner2" => "Inner 2"]]),
              Select(choices = [("outer1", "Outer 1"), ("Group \"1\"", (("inner1", "Inner 1"), ("inner2", "Inner 2")))])]
    for w in nested
        @test ch(w, "nestchoice", nothing, """<select name="nestchoice"><option value="outer1">Outer 1</option>
            <optgroup label="Group &quot;1&quot;"><option value="inner1">Inner 1</option><option value="inner2">Inner 2</option></optgroup></select>""")
        @test ch(w, "nestchoice", "outer1", """<select name="nestchoice"><option value="outer1" selected>Outer 1</option>
            <optgroup label="Group &quot;1&quot;"><option value="inner1">Inner 1</option><option value="inner2">Inner 2</option></optgroup></select>""")
        @test ch(w, "nestchoice", "inner1", """<select name="nestchoice"><option value="outer1">Outer 1</option>
            <optgroup label="Group &quot;1&quot;"><option value="inner1" selected>Inner 1</option><option value="inner2">Inner 2</option></optgroup></select>""")
    end
    # test_doesnt_localize_option_value
    @test ch(Select(choices = [1 => "One", 1000 => "One thousand", 1000000 => "One million"]), "number", nothing,
             """<select name="number"><option value="1">One</option><option value="1000">One thousand</option>
                <option value="1000000">One million</option></select>""")
    @test ch(Select(choices = [Time(0, 0) => "midnight", Time(12, 0) => "noon"]), "time", nothing,
             """<select name="time"><option value="00:00:00">midnight</option><option value="12:00:00">noon</option></select>""")
    # test_optgroups
    groups = DW.optgroups(Select(choices = ["Audio" => ["vinyl" => "Vinyl", "cd" => "CD"], "Video" => ["vhs" => "VHS Tape", "dvd" => "DVD"],
                                            "unknown" => "Unknown"]), "name", ["vhs"], Dict("class" => "super"))
    audio, video, unknown = groups
    @test audio[1] == "Audio" && audio[3] == 0
    @test audio[2][1] == Dict{String,Any}("value" => "vinyl", "type" => "select", "attrs" => Dict{String,Any}(), "index" => "0_0", "label" => "Vinyl",
                                          "template_name" => "django/forms/widgets/select_option.html", "name" => "name", "selected" => false,
                                          "wrap_label" => true)
    @test video[1] == "Video" && video[3] == 1
    @test video[2][1]["attrs"] == Dict{String,Any}("selected" => true) && video[2][1]["selected"] === true && video[2][1]["index"] == "1_0"
    @test unknown[1] === nothing && unknown[3] == 2 && unknown[2][1]["index"] == "2" && unknown[2][1]["label"] == "Unknown"
    # test_doesnt_render_required_when_impossible_to_select_empty_field, ..._when_no_choices_are_available
    @test DW.use_required_attribute(Select(choices = ["J" => "John", "P" => "Paul"]), nothing) === false
    @test DW.use_required_attribute(Select(choices = Any[]), nothing) === false
    # ChoiceWidgetTest.test_renders_required_when_possible_to_select_empty_field_none/_list/_str
    @test DW.use_required_attribute(Select(choices = [nothing => "select please", "P" => "Paul"]), nothing) === true
    @test DW.use_required_attribute(Select(choices = [["", "select please"], ["P", "Paul"]]), nothing) === true
    @test DW.use_required_attribute(Select(choices = ["" => "select please", "P" => "Paul"]), nothing) === true
    # test_deepcopy
    w = Select(choices = BEATLES)
    c = deepcopy(w)
    @test c !== w && c.choices == w.choices && c.choices !== w.choices && c.attrs == w.attrs && c.attrs !== w.attrs
    # test_options
    opts = DW.widget_options(Select(choices = BEATLES), "name", ["J"], Dict("class" => "super"))
    @test length(opts) == 4
    @test opts[1]["name"] == "name" && opts[1]["value"] == "J" && opts[1]["label"] == "John" && opts[1]["index"] == "0" && opts[1]["selected"] === true
    @test opts[2]["value"] == "P" && opts[2]["index"] == "1" && opts[2]["selected"] === false
    # test_optgroups_integer_choices: the option's value keeps its type
    @test DW.optgroups(Select(choices = [[0, "choice text"]]), "name", ["vhs"])[1][2][1]["value"] === 0
    # test_render_as_subwidget
    @test ch(DW.MultiWidget([Select(choices = vcat(["" => "------"], BEATLES)), TextInput()]), "beatle", ["J", "Some text"],
             """<select name="beatle_0"><option value="">------</option><option value="J" selected>John</option><option value="P">Paul</option>
                <option value="G">George</option><option value="R">Ringo</option></select><input name="beatle_1" type="text" value="Some text">""")
    # test_fieldset: a choice field fills the widget's choices
    f = Form([:field => ChoiceField(BEATLES; widget = Select())])
    @test DW.use_fieldset(Select()) === false
    @test wheq(as_div(f).s, """<div><label for="id_field">Field:</label><select name="field" id="id_field"><option value="J">John</option>
        <option value="P">Paul</option><option value="G">George</option><option value="R">Ringo</option></select></div>""")
end

@testset "django widgets: SelectMultiple, NullBooleanSelect" begin
    w = SelectMultiple(choices = BEATLES)
    # SelectMultipleTest.test_format_value
    @test DW.format_value(w, nothing) == String[]
    @test DW.format_value(w, "") == [""]
    @test DW.format_value(w, [3, 0, 1]) == ["3", "0", "1"]
    # test_render_selected, test_render_multiple_selected, test_render_none, test_render_value_label
    @test ch(w, "beatles", ["J"], """<select multiple name="beatles"><option value="J" selected>John</option><option value="P">Paul</option>
                                       <option value="G">George</option><option value="R">Ringo</option></select>""")
    @test ch(w, "beatles", ["J", "P"], """<select multiple name="beatles"><option value="J" selected>John</option><option value="P" selected>Paul</option>
                                       <option value="G">George</option><option value="R">Ringo</option></select>""")
    @test ch(w, "beatles", nothing, """<select multiple name="beatles"><option value="J">John</option><option value="P">Paul</option>
                                       <option value="G">George</option><option value="R">Ringo</option></select>""")
    @test ch(w, "beatles", ["John"], """<select multiple name="beatles"><option value="J">John</option><option value="P">Paul</option>
                                       <option value="G">George</option><option value="R">Ringo</option></select>""")
    # test_multiple_options_same_value
    @test ch(SelectMultiple(choices = ["0" => "0", "1" => "1", "2" => "2", "3" => "3", "0" => "extra"]), "choices", ["0"],
             """<select multiple name="choices"><option value="0" selected>0</option><option value="1">1</option><option value="2">2</option>
                <option value="3">3</option><option value="0" selected>extra</option></select>""")
    # test_multiple_values_invalid
    @test ch(w, "beatles", ["J", "G", "foo"], """<select multiple name="beatles"><option value="J" selected>John</option><option value="P">Paul</option>
                                       <option value="G" selected>George</option><option value="R">Ringo</option></select>""")
    # test_compare_string
    @test ch(SelectMultiple(choices = [1 => 1, 2 => 2, 3 => 3]), "nums", [2],
             """<select multiple name="nums"><option value="1">1</option><option value="2" selected>2</option><option value="3">3</option></select>""")
    @test ch(SelectMultiple(choices = ["1" => "1", "2" => "2", "3" => "3"]), "nums", [2],
             """<select multiple name="nums"><option value="1">1</option><option value="2" selected>2</option><option value="3">3</option></select>""")
    # test_optgroup_select_multiple
    @test ch(SelectMultiple(choices = ["outer1" => "Outer 1", "Group \"1\"" => ["inner1" => "Inner 1", "inner2" => "Inner 2"]]), "nestchoice",
             ["outer1", "inner2"], """<select multiple name="nestchoice"><option value="outer1" selected>Outer 1</option>
             <optgroup label="Group &quot;1&quot;"><option value="inner1">Inner 1</option><option value="inner2" selected>Inner 2</option></optgroup></select>""")
    # test_value_omitted_from_data, test_value_from_datadict
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict("field" => "value"), Dict(), "field") === false
    @test DW.value_from_datadict(w, Juango.QueryDict("beatles=J&beatles=P"), nothing, "beatles") == ["J", "P"]
    # test_doesnt_render_required_when_no_choices_are_available: a multiple select may be required
    @test DW.use_required_attribute(SelectMultiple(choices = Any[]), nothing) === true

    nb = NullBooleanSelect()
    # NullBooleanSelectTest.test_render_true, test_render_false, test_render_none, test_render_value_unknown/true/false/1/2/3
    sel(v) = """<select name="is_cool"><option value="unknown"$(v == "unknown" ? " selected" : "")>Unknown</option>
                <option value="true"$(v == "true" ? " selected" : "")>Yes</option><option value="false"$(v == "false" ? " selected" : "")>No</option></select>"""
    @test ch(nb, "is_cool", true, sel("true"))
    @test ch(nb, "is_cool", false, sel("false"))
    @test ch(nb, "is_cool", nothing, sel("unknown"))
    @test ch(nb, "is_cool", "unknown", sel("unknown"))
    @test ch(nb, "is_cool", "true", sel("true"))
    @test ch(nb, "is_cool", "false", sel("false"))
    @test ch(nb, "is_cool", "2", sel("true"))
    @test ch(nb, "is_cool", "3", sel("false"))
    @test ch(nb, "is_cool", "1", sel("unknown"))
    # test_value_from_datadict
    for (v, r) in (("True", true), ("true", true), ("False", false), ("false", false), ("2", true), ("3", false), ("unknown", nothing), ("x", nothing))
        @test DW.value_from_datadict(nb, Dict("name" => v), Dict(), "name") === r
    end
    @test DW.value_from_datadict(nb, Dict(), Dict(), "name") === nothing
    # test_l10n: the options are translated when rendered
    Juango.with_language("de") do
        @test ch(nb, "id_bool", true, """<select name="id_bool"><option value="unknown">Unbekannt</option><option value="true" selected>Ja</option>
                                         <option value="false">Nein</option></select>""")
    end
end

@testset "django widgets: RadioSelect, CheckboxSelectMultiple" begin
    blank = vcat(["" => "- Select an option -"], BEATLES)
    # RadioSelectTest.test_render
    @test ch(RadioSelect(choices = blank), "beatle", "J", """<div>
        <div><label><input type="radio" name="beatle" value=""> - Select an option -</label></div>
        <div><label><input checked type="radio" name="beatle" value="J"> John</label></div>
        <div><label><input type="radio" name="beatle" value="P"> Paul</label></div>
        <div><label><input type="radio" name="beatle" value="G"> George</label></div>
        <div><label><input type="radio" name="beatle" value="R"> Ringo</label></div></div>""")
    # test_nested_choices
    nested = ["unknown" => "Unknown", "Audio" => ["vinyl" => "Vinyl", "cd" => "CD"], "Video" => ["vhs" => "VHS", "dvd" => "DVD"]]
    @test ch(RadioSelect(choices = nested), "nestchoice", "dvd", """<div id="media">
        <div><label for="media_0"><input type="radio" name="nestchoice" value="unknown" id="media_0"> Unknown</label></div>
        <div><label>Audio</label>
        <div><label for="media_1_0"><input type="radio" name="nestchoice" value="vinyl" id="media_1_0"> Vinyl</label></div>
        <div><label for="media_1_1"><input type="radio" name="nestchoice" value="cd" id="media_1_1"> CD</label></div></div>
        <div><label>Video</label>
        <div><label for="media_2_0"><input type="radio" name="nestchoice" value="vhs" id="media_2_0"> VHS</label></div>
        <div><label for="media_2_1"><input type="radio" name="nestchoice" value="dvd" id="media_2_1" checked> DVD</label></div></div></div>""";
        attrs = Dict("id" => "media"))
    # test_render_none
    @test ch(RadioSelect(choices = blank), "beatle", nothing, """<div>
        <div><label><input checked type="radio" name="beatle" value=""> - Select an option -</label></div>
        <div><label><input type="radio" name="beatle" value="J"> John</label></div>
        <div><label><input type="radio" name="beatle" value="P"> Paul</label></div>
        <div><label><input type="radio" name="beatle" value="G"> George</label></div>
        <div><label><input type="radio" name="beatle" value="R"> Ringo</label></div></div>""")
    # test_render_label_value
    @test ch(RadioSelect(choices = BEATLES), "beatle", "Ringo", """<div>
        <div><label><input type="radio" name="beatle" value="J"> John</label></div>
        <div><label><input type="radio" name="beatle" value="P"> Paul</label></div>
        <div><label><input type="radio" name="beatle" value="G"> George</label></div>
        <div><label><input type="radio" name="beatle" value="R"> Ringo</label></div></div>""")
    # test_constructor_attrs, test_render_attrs: the options inherit the widget's attributes (an id gets the index)
    @test ch(RadioSelect(attrs = Dict("id" => "foo"), choices = BEATLES), "beatle", "J", """<div id="foo">
        <div><label for="foo_0"><input checked type="radio" id="foo_0" value="J" name="beatle"> John</label></div>
        <div><label for="foo_1"><input type="radio" id="foo_1" value="P" name="beatle"> Paul</label></div>
        <div><label for="foo_2"><input type="radio" id="foo_2" value="G" name="beatle"> George</label></div>
        <div><label for="foo_3"><input type="radio" id="foo_3" value="R" name="beatle"> Ringo</label></div></div>""")
    @test ch(RadioSelect(choices = BEATLES), "beatle", "J", """<div id="bar" class="baz">
        <div><label for="bar_0"><input checked type="radio" id="bar_0" value="J" name="beatle" class="baz"> John</label></div>
        <div><label for="bar_1"><input type="radio" id="bar_1" value="P" name="beatle" class="baz"> Paul</label></div>
        <div><label for="bar_2"><input type="radio" id="bar_2" value="G" name="beatle" class="baz"> George</label></div>
        <div><label for="bar_3"><input type="radio" id="bar_3" value="R" name="beatle" class="baz"> Ringo</label></div></div>""";
        attrs = Dict("id" => "bar", "class" => "baz"))
    # test_doesnt_localize_input_value
    @test ch(RadioSelect(choices = [1 => "One", 1000 => "One thousand"]), "number", nothing, """<div>
        <div><label><input type="radio" name="number" value="1"> One</label></div>
        <div><label><input type="radio" name="number" value="1000"> One thousand</label></div></div>""")
    # test_render_as_subwidget
    @test ch(DW.MultiWidget([RadioSelect(choices = BEATLES), TextInput()]), "beatle", ["J", "Some text"], """<div>
        <div><label><input type="radio" name="beatle_0" value="J" checked> John</label></div>
        <div><label><input type="radio" name="beatle_0" value="P"> Paul</label></div>
        <div><label><input type="radio" name="beatle_0" value="G"> George</label></div>
        <div><label><input type="radio" name="beatle_0" value="R"> Ringo</label></div></div>
        <input name="beatle_1" type="text" value="Some text">""")
    # id_for_label: none for the list as a whole, an option's with its index
    @test DW.id_for_label(RadioSelect(), "id_beatle") == ""
    @test DW.id_for_label(RadioSelect(), "id_beatle", "1") == "id_beatle_1"
    @test DW.use_fieldset(RadioSelect()) === true
    # test_fieldset (a ChoiceField with a RadioSelect: a fieldset with a legend)
    f = Form([:field => ChoiceField(BEATLES; widget = RadioSelect())])
    @test wheq(DW.self_widget_html(f[:field]), """<div id="id_field">
        <div><label for="id_field_0"><input type="radio" name="field" value="J" required id="id_field_0"> John</label></div>
        <div><label for="id_field_1"><input type="radio" name="field" value="P" required id="id_field_1"> Paul</label></div>
        <div><label for="id_field_2"><input type="radio" name="field" value="G" required id="id_field_2"> George</label></div>
        <div><label for="id_field_3"><input type="radio" name="field" value="R" required id="id_field_3"> Ringo</label></div></div>""")
    @test Juango.uses_fieldset(f.fields[1])

    c = CheckboxSelectMultiple(choices = BEATLES)
    # CheckboxSelectMultipleTest.test_render_value, test_render_value_multiple, test_render_none
    @test ch(c, "beatles", ["J"], """<div>
        <div><label><input checked type="checkbox" name="beatles" value="J"> John</label></div>
        <div><label><input type="checkbox" name="beatles" value="P"> Paul</label></div>
        <div><label><input type="checkbox" name="beatles" value="G"> George</label></div>
        <div><label><input type="checkbox" name="beatles" value="R"> Ringo</label></div></div>""")
    @test ch(c, "beatles", ["J", "P"], """<div>
        <div><label><input checked type="checkbox" name="beatles" value="J"> John</label></div>
        <div><label><input checked type="checkbox" name="beatles" value="P"> Paul</label></div>
        <div><label><input type="checkbox" name="beatles" value="G"> George</label></div>
        <div><label><input type="checkbox" name="beatles" value="R"> Ringo</label></div></div>""")
    @test ch(c, "beatles", nothing, """<div>
        <div><label><input type="checkbox" name="beatles" value="J"> John</label></div>
        <div><label><input type="checkbox" name="beatles" value="P"> Paul</label></div>
        <div><label><input type="checkbox" name="beatles" value="G"> George</label></div>
        <div><label><input type="checkbox" name="beatles" value="R"> Ringo</label></div></div>""")
    # test_nested_choices
    @test ch(CheckboxSelectMultiple(choices = nested), "nestchoice", ("vinyl", "dvd"), """<div id="media">
        <div><label for="media_0"><input id="media_0" name="nestchoice" type="checkbox" value="unknown"> Unknown</label></div>
        <div><label>Audio</label>
        <div><label for="media_1_0"><input checked id="media_1_0" name="nestchoice" type="checkbox" value="vinyl"> Vinyl</label></div>
        <div><label for="media_1_1"><input id="media_1_1" name="nestchoice" type="checkbox" value="cd"> CD</label></div></div>
        <div><label>Video</label>
        <div><label for="media_2_0"><input id="media_2_0" name="nestchoice" type="checkbox" value="vhs"> VHS</label></div>
        <div><label for="media_2_1"><input checked id="media_2_1" name="nestchoice" type="checkbox" value="dvd"> DVD</label></div></div></div>""";
        attrs = Dict("id" => "media"))
    # test_separate_ids
    @test ch(CheckboxSelectMultiple(choices = ["a" => "A", "b" => "B", "c" => "C"]), "letters", ["a", "c"], """<div id="abc">
        <div><label for="abc_0"><input checked type="checkbox" name="letters" value="a" id="abc_0"> A</label></div>
        <div><label for="abc_1"><input type="checkbox" name="letters" value="b" id="abc_1"> B</label></div>
        <div><label for="abc_2"><input checked type="checkbox" name="letters" value="c" id="abc_2"> C</label></div></div>""";
        attrs = Dict("id" => "abc"))
    # test_use_required_attribute, test_value_omitted_from_data, test_label
    @test DW.use_required_attribute(c, nothing) === false
    @test DW.use_required_attribute(c, Any[]) === false
    @test DW.use_required_attribute(c, ["J", "P"]) === false
    @test DW.value_omitted_from_data(c, Dict(), Dict(), "items") === false
    @test DW.value_omitted_from_data(c, Dict("field" => "value"), Dict(), "field") === false
    @test DW.id_for_label(c, "") == ""
    @test DW.id_for_label(c, "id") == ""
    @test DW.id_for_label(c, "id", "0") == "id_0"
    @test DW.id_for_label(c, "id", nothing) == ""
    # (a required field's checkboxes aren't each required)
    f = Form([:field => MultipleChoiceField(BEATLES; widget = CheckboxSelectMultiple())])
    @test !occursin("required", DW.self_widget_html(f[:field]))
end

@testset "django widgets: MultiWidget, SplitDateTimeWidget, SplitHiddenDateTimeWidget" begin
    my(widgets; kw...) = DW.MultiWidget(widgets; decompress = v -> v === nothing || v == "" ? ["", ""] : split(v, "__"), kw...)
    # MultiWidgetTest.test_subwidgets_name
    @test ch(DW.MultiWidget(["" => TextInput(), "big" => TextInput(attrs = Dict("class" => "big")), "small" => TextInput(attrs = Dict("class" => "small"))]),
             "name", ["John", "George", "Paul"], """<input type="text" name="name" value="John"><input type="text" name="name_big" value="George" class="big">
             <input type="text" name="name_small" value="Paul" class="small">""")
    # test_text_inputs
    w = my([TextInput(attrs = Dict("class" => "big")), TextInput(attrs = Dict("class" => "small"))])
    two = """<input type="text" class="big" value="john" name="name_0"><input type="text" class="small" value="lennon" name="name_1">"""
    @test ch(w, "name", ["john", "lennon"], two)
    @test ch(w, "name", ("john", "lennon"), two)
    @test ch(w, "name", "john__lennon", two)
    @test ch(w, "name", "john__lennon", """<input id="foo_0" type="text" class="big" value="john" name="name_0">
             <input id="foo_1" type="text" class="small" value="lennon" name="name_1">"""; attrs = Dict("id" => "foo"))
    # test_constructor_attrs
    @test ch(my([TextInput(attrs = Dict("class" => "big")), TextInput(attrs = Dict("class" => "small"))]; attrs = Dict("id" => "bar")), "name",
             ["john", "lennon"], """<input id="bar_0" type="text" class="big" value="john" name="name_0">
             <input id="bar_1" type="text" class="small" value="lennon" name="name_1">""")
    # test_constructor_attrs_with_type
    @test ch(my([TextInput, TextInput()]; attrs = Dict("type" => "number")), "code", ["1", "2"],
             """<input type="number" value="1" name="code_0"><input type="number" value="2" name="code_1">""")
    @test ch(my([TextInput(Dict("type" => "number")), TextInput(Dict("type" => "number"))]; attrs = Dict("class" => "bar")), "code", ["1", "2"],
             """<input type="number" value="1" name="code_0" class="bar"><input type="number" value="2" name="code_1" class="bar">""")
    # test_value_omitted_from_data
    w = my([TextInput(), TextInput()])
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === true
    @test DW.value_omitted_from_data(w, Dict("field_0" => "x"), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict("field_1" => "y"), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict("field_0" => "x", "field_1" => "y"), Dict(), "field") === false
    # test_value_from_datadict_subwidgets_name
    w = DW.MultiWidget(["x" => TextInput(), "" => TextInput()])
    @test DW.value_from_datadict(w, Dict(), Dict(), "field") == [nothing, nothing]
    @test DW.value_from_datadict(w, Dict("field_x" => "y"), Dict(), "field") == ["y", nothing]
    @test DW.value_from_datadict(w, Dict("field" => "x"), Dict(), "field") == [nothing, "x"]
    @test DW.value_from_datadict(w, Dict("field_x" => "y", "field" => "x"), Dict(), "field") == ["y", "x"]
    # test_value_omitted_from_data_subwidgets_name
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === true
    @test DW.value_omitted_from_data(w, Dict("field" => "x"), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict("field_x" => "y"), Dict(), "field") === false
    # test_no_whitespace_between_widgets
    @test ch(my([TextInput, TextInput()]), "code", nothing, """<input type="text" name="code_0"><input type="text" name="code_1">"""; strict = true)
    # test_needs_multipart_true, test_needs_multipart_false
    @test DW.needs_multipart_form(DW.MultiWidget([TextInput(), FileInput()]))
    @test !DW.needs_multipart_form(DW.MultiWidget([TextInput(), TextInput()]))
    # test_nested_multiwidget
    nested = DW.MultiWidget([TextInput(), DW.MultiWidget([SelectMultiple(choices = BEATLES), SplitDateTimeWidget()];
                                                         decompress = v -> v)]; decompress = v -> v)
    @test ch(nested, "name", ["John", [["J", "P"], DateTime(2009, 1, 1, 12)]], """<input type="text" name="name_0" value="John">
        <select multiple name="name_1_0"><option value="J" selected>John</option><option value="P" selected>Paul</option>
        <option value="G">George</option><option value="R">Ringo</option></select>
        <input type="text" name="name_1_1_0" value="2009-01-01"><input type="text" name="name_1_1_1" value="12:00:00">""")
    # test_deepcopy
    d = DW.MultiWidget([RadioSelect(choices = ["a" => "A"]), TextInput]; decompress = identity)
    c = deepcopy(d)
    @test c.widgets[1].choices == d.widgets[1].choices && c.widgets[1].choices !== d.widgets[1].choices
    # id_for_label, is_hidden, use_fieldset; a MultiWidget without decompress can't split a value
    @test DW.id_for_label(w, "id_x") == ""
    @test DW.use_fieldset(w) === true && !DW.is_hidden(w) && DW.is_hidden(DW.MultiWidget([HiddenInput(), HiddenInput()]))
    @test_throws ErrorException DW.render(DW.MultiWidget([TextInput()]), "x", "a")

    s = SplitDateTimeWidget()
    # SplitDateTimeWidgetTest.test_render_empty, test_render_none, test_render_datetime
    @test ch(s, "date", "", """<input type="text" name="date_0"><input type="text" name="date_1">""")
    @test ch(s, "date", nothing, """<input type="text" name="date_0"><input type="text" name="date_1">""")
    @test ch(s, "date", DateTime(2006, 1, 10, 7, 30), """<input type="text" name="date_0" value="2006-01-10"><input type="text" name="date_1" value="07:30:00">""")
    # test_render_date_and_time
    @test ch(s, "date", [Date(2006, 1, 10), Time(7, 30)], """<input type="text" name="date_0" value="2006-01-10"><input type="text" name="date_1" value="07:30:00">""")
    # test_constructor_attrs, test_constructor_different_attrs
    @test ch(SplitDateTimeWidget(attrs = Dict("class" => "pretty")), "date", DateTime(2006, 1, 10, 7, 30),
             """<input type="text" class="pretty" value="2006-01-10" name="date_0"><input type="text" class="pretty" value="07:30:00" name="date_1">""")
    @test ch(SplitDateTimeWidget(date_format = "%d/%m/%Y", date_attrs = Dict("class" => "foo"), time_attrs = Dict("class" => "bar")), "date",
             DateTime(2006, 1, 10, 7, 30), """<input type="text" class="foo" value="10/01/2006" name="date_0">
             <input type="text" class="bar" value="07:30:00" name="date_1">""")
    # test_formatting
    @test ch(SplitDateTimeWidget(date_format = "%d/%m/%Y", time_format = "%H:%M"), "date", DateTime(2006, 1, 10, 7, 30),
             """<input type="text" name="date_0" value="10/01/2006"><input type="text" name="date_1" value="07:30">""")

    h = SplitHiddenDateTimeWidget()
    # SplitHiddenDateTimeWidgetTest.test_render_empty, test_render_value, test_constructor_different_attrs
    @test ch(h, "date", "", """<input type="hidden" name="date_0"><input type="hidden" name="date_1">""")
    @test ch(h, "date", DateTime(2007, 9, 17, 12, 51, 34),
             """<input type="hidden" name="date_0" value="2007-09-17"><input type="hidden" name="date_1" value="12:51:34">""")
    @test ch(SplitHiddenDateTimeWidget(date_format = "%d/%m/%Y", date_attrs = Dict("class" => "foo"), time_attrs = Dict("class" => "bar")), "date",
             DateTime(2006, 1, 10, 7, 30), """<input type="hidden" class="foo" value="10/01/2006" name="date_0">
             <input type="hidden" class="bar" value="07:30:00" name="date_1">""")
    @test DW.is_hidden(h)
end

@testset "django widgets: SelectDateWidget" begin
    w = SelectDateWidget(years = 2007:2016)
    months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    opts(xs, cur; blank = "---") = "<option value=\"\"$(cur == "" ? " selected" : "")>$blank</option>" *
        join("<option value=\"$v\"$(string(v) == string(cur) ? " selected" : "")>$l</option>" for (v, l) in xs)
    html(m, d, y; name = "mydate") = """<select name="$(name)_month" id="id_$(name)_month">$(opts([(i, months[i]) for i in 1:12], m))</select>
        <select name="$(name)_day" id="id_$(name)_day">$(opts([(i, i) for i in 1:31], d))</select>
        <select name="$(name)_year" id="id_$(name)_year">$(opts([(y, y) for y in 2007:2016], y))</select>"""
    # SelectDateWidgetTest.test_render_empty, test_render_none, test_render_string, test_render_datetime
    @test ch(w, "mydate", "", html("", "", ""))
    @test ch(w, "mydate", nothing, html("", "", ""))
    @test ch(w, "mydate", "2010-04-15", html(4, 15, 2010))
    @test ch(w, "mydate", Date(2010, 4, 15), html(4, 15, 2010))
    # test_render_invalid_date: February 31 shows as it is
    @test ch(w, "mydate", "2010-02-31", html(2, 31, 2010))
    # test_custom_months
    mw = SelectDateWidget(months = Dict(i => "Mon$i" for i in 1:12), years = 2013:2013)
    out = DW.render(mw, "mydate", "").s
    @test occursin("<option value=\"1\">Mon1</option>", out) && occursin("<option value=\"12\">Mon12</option>", out)
    # test_selectdate_required: no empty choices for a required widget
    r = SelectDateWidget(years = 2007:2008)
    r.is_required = true
    out = DW.render(r, "mydate", "").s
    @test !occursin("---", out)
    # test_selectdate_empty_label, test_selectdate_empty_label_tuple
    @test occursin("<option value=\"\" selected>empty_label</option>", DW.render(SelectDateWidget(years = 2014:2014, empty_label = "empty_label"), "d", "").s)
    t = DW.render(SelectDateWidget(years = 2014:2014, empty_label = ("empty_year", "empty_month", "empty_day")), "d", "").s
    @test occursin(">empty_year<", t) && occursin(">empty_month<", t) && occursin(">empty_day<", t)
    @test_throws ArgumentError SelectDateWidget(years = 2014:2014, empty_label = ("not enough", "values"))
    # test_value_from_datadict
    for (y, m, d, r) in (("2000", "12", "1", "2000-12-01"), ("", "12", "1", "0-12-1"), ("2000", "", "1", "2000-0-1"),
                         ("2000", "12", "", "2000-12-0"), ("", "", "", nothing), (nothing, "12", "1", nothing))
        data = Dict{String,Any}("field_month" => m, "field_day" => d)
        y === nothing || (data["field_year"] = y)
        @test DW.value_from_datadict(w, data, Dict(), "field") == r
    end
    # test_value_omitted_from_data
    @test DW.value_omitted_from_data(w, Dict(), Dict(), "field") === true
    @test DW.value_omitted_from_data(w, Dict("field_month" => "12"), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict("field_year" => "2000"), Dict(), "field") === false
    @test DW.value_omitted_from_data(w, Dict("field_day" => "1"), Dict(), "field") === false
    # test_format_value
    @test DW.format_value(w, "2000-12-0") == Dict("year" => 2000, "month" => 12, "day" => "")
    @test DW.format_value(w, "0-0-0") == Dict("year" => "", "month" => "", "day" => "")
    @test DW.format_value(w, "2000-12-25") == Dict("year" => 2000, "month" => 12, "day" => 25)
    @test DW.format_value(w, "bad") == Dict("year" => nothing, "month" => nothing, "day" => nothing)
    # id_for_label (English: the month first), use_fieldset
    @test DW.id_for_label(w, "id_field") == "id_field_month"
    @test DW.use_fieldset(w) === true
end

@testset "django widgets: a field with a widget value" begin
    # a custom widget: a built-in one's behavior with its own format_value
    struct DwUpperInput <: Juango.AbstractWidget
        base::TextInput
    end
    Juango.format_value(::DwUpperInput, v) = v === nothing ? nothing : uppercase(string(v))
    @test ch(DwUpperInput(TextInput()), "name", "abc", """<input type="text" name="name" value="ABC">""")
    # in a form: the field's attributes (id, required, maxlength), its initial value and its submitted data
    f = Form([:email => CharField(max_length = 20, widget = EmailInput(attrs = Dict("class" => "e")))]; initial = Dict(:email => "a@b.c"))
    @test wheq(DW.self_widget_html(f[:email]), """<input type="email" name="email" value="a@b.c" class="e" maxlength="20" required id="id_email">""")
    @test Juango.widget_type(f.fields[1]) == "email"
    g = Form([:email => CharField(widget = EmailInput())]; data = Dict("email" => "x@y.z"))
    @test is_valid(g) && g.cleaned_data[:email] == "x@y.z"
    # a hidden field among a form's hidden fields
    h = Form([:token => CharField(widget = HiddenInput(), required = false)])
    @test Juango.is_hidden_field(h.fields[1])
    # a CheckboxInput's false is "not ticked"
    b = Form([:ok => BooleanField(widget = CheckboxInput(), required = false)]; data = Dict{String,Any}())
    @test is_valid(b) && b.cleaned_data[:ok] === false
    # a NumberInput gets a decimal field's step and the validators' limits
    n = Form([:price => Field(:decimal; decimal_places = 2, max_digits = 5, widget = NumberInput(), validators = Any[Juango.MinValueValidator(0)])])
    out = DW.self_widget_html(n[:price])
    @test occursin("step=\"0.01\"", out) && occursin("min=\"0\"", out)
    # a SelectMultiple's submitted list
    m = Form([:b => MultipleChoiceField(BEATLES; widget = SelectMultiple())]; data = Juango.QueryDict("b=J&b=P"))
    @test is_valid(m) && m.cleaned_data[:b] == ["J", "P"]
    # a label points at the widget's id_for_label
    r = Form([:b => ChoiceField(BEATLES; widget = RadioSelect())])
    @test Juango.label_id(r[:b]) == ""
    # a MultiValueField with a MultiWidget of its own
    mv = Form([:pair => MultiValueField([CharField(), CharField()]; compress = vs -> join(vs, "-"), decompress = v -> split(v, "-"),
                               widget = DW.MultiWidget([TextInput(), TextInput()]))]; initial = Dict(:pair => "a-b"))
    @test wheq(DW.self_widget_html(mv[:pair]), """<input type="text" name="pair_0" value="a" required id="id_pair_0"><input type="text" name="pair_1" value="b" required id="id_pair_1">""")
end
