# JuangoCMS's blocks, StreamField and rich text, with Wagtail's own tests ported (wagtail/tests/test_blocks.py,
# test_streamfield.py, test_rich_text.py). The admin's form tests (adapters, form state) wait for the editor.
# Wagtail's tests use image choosers in their streams; these use page choosers, which exercise the same chooser
# behaviour on the page fixture (ImageChooserBlock's own tests are in cms_images.jl).
# julia --project=test lib/JuangoCMS/test/cms_blocks.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsBlockTests
using Juango, JuangoCMS
const BODY_BLOCKS = [:text => CharBlock(), :rich_text => RichTextBlock(), :image => PageChooserBlock()]
@model struct JSONStreamModel
    body = StreamField(BODY_BLOCKS)
    Meta(app_label = "cmstests", table = "cmstests_jsonstreammodel")
end
@model struct JSONMinMaxCountStreamModel
    body = StreamField(BODY_BLOCKS; min_num = 2, max_num = 5)
    Meta(app_label = "cmstests", table = "cmstests_jsonminmaxcountstreammodel")
end
@model struct JSONBlockCountsStreamModel
    body = StreamField(BODY_BLOCKS; block_counts = Dict("text" => Dict("min_num" => 1), "rich_text" => Dict("max_num" => 1),
                                                         "image" => Dict("min_num" => 1, "max_num" => 1)))
    Meta(app_label = "cmstests", table = "cmstests_jsonblockcountsstreammodel")
end
const STREAM_PAGE_BLOCKS = [:text => CharBlock(), :rich_text => RichTextBlock(), :image => PageChooserBlock(),
                            :product => StructBlock([:name => CharBlock(), :price => CharBlock()]), :raw_html => RawHTMLBlock(),
                            :books => StreamBlock([:title => CharBlock(), :author => CharBlock()])]
@model struct StreamPage <: Page
    body = StreamField(STREAM_PAGE_BLOCKS)
    Meta(app_label = "cmstests", table = "cmstests_streampage")
end
@model struct ComplexDefaultStreamPage <: Page
    body = StreamField([:rich_text => RichTextBlock(), :books => StreamBlock([:title => CharBlock(), :author => CharBlock()])];
                       default = [("rich_text", "<p>My <i>lovely</i> books</p>"),
                                  ("books", [("title", "The Great Gatsby"), ("author", "F. Scott Fitzgerald")])])
    Meta(app_label = "cmstests", table = "cmstests_complexdefaultstreampage")
end
end # module CmsBlockTests
const BT = CmsBlockTests

redirect_stdout(devnull) do
    ms = Any[BT.JSONStreamModel, BT.JSONMinMaxCountStreamModel, BT.JSONBlockCountsStreamModel, BT.StreamPage, BT.ComplexDefaultStreamPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
tojson(x) = Juango.JSON.json(x)
"A block's rendering as a String (a template's SafeString, or render_basic's text)."
rstr(x) = x isa SafeString ? x.s : string(x)
render_tpl(name, ctx) = rstr(render_to_string(name, Dict{String,Any}(string(k) => v for (k, v) in ctx)))
"How many queries `f()` runs."
with_templates(f) = override_settings(f; TEMPLATE_DIRS = vcat(collect(Juango.settings.TEMPLATE_DIRS), [CMS_TEMPLATES]))

# --- test_blocks.py: field blocks -----------------------------------------------------------------------------------

@testset "wagtail test_blocks: field blocks" begin
    with_templates() do
        # TestFieldBlock
        b = CharBlock()
        @test rstr(render(b, "Hello world!")) == "Hello world!"                                   # test_charfield_render
        b = CharBlock(template = "tests/blocks/heading_block.html")
        @test rstr(render(b, "Hello world!")) == "<h1>Hello world!</h1>"                          # ..._with_template
        @test rstr(render(b, "Bonjour le monde!"; context = Dict("language" => "fr"))) == "<h1 lang=\"fr\">Bonjour le monde!</h1>"
        @test get_searchable_content(CharBlock(), "Hello world!") == ["Hello world!"]            # test_charfield_searchable_content
        @test get_searchable_content(CharBlock(search_index = false), "Hello world!") == String[]
        # test_charfield_with_validator
        validate_is_foo(v) = v == "foo" || throw(ValidationError("Value must be 'foo'"))
        b = CharBlock(validators = [validate_is_foo])
        @test_throws ValidationError clean(b, "bar")
        @test clean(b, "foo") == "foo"
        # test_choicefield_render
        b = ChoiceBlock([("choice-1", "Choice 1"), ("choice-2", "Choice 2")])
        @test rstr(render(b, "choice-2")) == "choice-2"
        # TestIntegerBlock
        @test clean(IntegerBlock(), "1") == 1 && rstr(render(IntegerBlock(), 5)) == "5"
        @test_throws "This field is required." clean(IntegerBlock(), "")
        @test_throws "Ensure this value is less than or equal to 20." clean(IntegerBlock(max_value = 20), 25)
        @test_throws "Ensure this value is greater than or equal to 20." clean(IntegerBlock(min_value = 20), 10)
        # TestEmailBlock
        @test clean(EmailBlock(), "example@email.com") == "example@email.com"
        @test_throws "This field is required." clean(EmailBlock(), "")
        @test_throws "Enter a valid email address." clean(EmailBlock(), "example.email.com")
        # TestBlockQuoteBlock
        @test rstr(render(BlockQuoteBlock(), "Now is the time...")) == "<blockquote>Now is the time...</blockquote>"
        @test rstr(render(BlockQuoteBlock(), "<b>evil</b>")) == "<blockquote>&lt;b&gt;evil&lt;/b&gt;</blockquote>"
        # TestFloatBlock
        @test clean(FloatBlock(), "1.63") === 1.63
        @test_throws "This field is required." clean(FloatBlock(), "")
        @test_throws "Ensure this value is less than or equal to 20." clean(FloatBlock(max_value = 20), "20.01")
        @test_throws "Ensure this value is greater than or equal to 20." clean(FloatBlock(min_value = 20), "19.99")
        # TestDecimalBlock
        d = DecimalBlock()
        @test clean(d, "1.63") isa Juango.Decimal && clean(d, "1.63") == Juango.to_decimal("1.63")
        @test to_python(d, "1.63") == Juango.to_decimal("1.63") && to_python(d, nothing) === nothing   # test_type_to_python(_decimal_none_value)
        @test_throws "Ensure this value is less than or equal to 20." clean(DecimalBlock(max_value = 20), "20.01")
        @test_throws "Ensure this value is greater than or equal to 20." clean(DecimalBlock(min_value = 20), "19.99")
        @test to_python(d, get_prep_value(d, Juango.to_decimal("1.63"))) isa Juango.Decimal       # test_round_trip_to_db_preserves_type
        # TestRegexBlock
        r = RegexBlock(r"^[0-9]{3}$")
        @test clean(r, "123") == "123"
        @test_throws "This field is required." clean(r, "")
        @test_throws "Enter a valid value." clean(r, "[/]")
        r2 = RegexBlock(r"^[0-9]{3}$"; error_messages = Dict("invalid" => "Not a valid library card number.", "required" => "Oops, you missed a bit."))
        @test_throws "Not a valid library card number." clean(r2, "[/]")
        @test_throws "Oops, you missed a bit." clean(r2, "")
        # TestBooleanBlock
        @test clean(BooleanBlock(required = false), false) === false && clean(BooleanBlock(), true) === true
        @test_throws "This field is required." clean(BooleanBlock(), false)
        # Date, time, datetime blocks: stored as ISO text
        @test clean(DateBlock(), "2014-09-16") == Date(2014, 9, 16) && get_prep_value(DateBlock(), Date(2014, 9, 16)) == "2014-09-16"
        @test to_python(DateBlock(), "2014-09-16") == Date(2014, 9, 16)
        @test to_python(TimeBlock(), "09:12:00") == Dates.Time(9, 12) && get_prep_value(TimeBlock(), Dates.Time(9, 12)) == "09:12:00"
        @test to_python(DateTimeBlock(), "2014-09-16T09:12:00") == DateTime(2014, 9, 16, 9, 12)
        @test get_prep_value(DateTimeBlock(), DateTime(2014, 9, 16, 9, 12)) == "2014-09-16T09:12:00"
        @test clean(URLBlock(), "http://www.example.com/") == "http://www.example.com/"
        @test_throws "Enter a valid URL." clean(URLBlock(), "not a url")
    end
end

@testset "wagtail test_blocks: ChoiceBlock, MultipleChoiceBlock, RichTextBlock, RawHTMLBlock, StaticBlock" begin
    with_templates() do
        # TestChoiceBlock
        b = ChoiceBlock([("tea", "Tea"), ("coffee", "Coffee")])
        @test clean(b, "coffee") == "coffee"                                                      # test_validate_required_choice_block
        @test_throws ValidationError clean(b, "whisky")
        @test_throws ValidationError clean(b, "")
        @test_throws ValidationError clean(b, nothing)
        # (#580) the errors keep the field's codes, as Wagtail's (Django's ValidationError.code)
        cerr(b, v) = try; clean(b, v); nothing; catch x; x; end
        @test cerr(b, "whisky").code == "invalid_choice" && cerr(b, "").code == "required"
        @test cerr(CharBlock(max_length = 3), "abcdef").code == "max_length" && cerr(CharBlock(max_length = 3), "abcdef").params["max"] == 3
        @test cerr(URLBlock(), "not a url").error_list[1].code == "invalid"
        b = ChoiceBlock([("tea", "Tea"), ("coffee", "Coffee")]; required = false)
        @test clean(b, "coffee") == "coffee" && clean(b, "") == "" && clean(b, nothing) == ""     # test_validate_non_required_choice_block
        @test_throws ValidationError clean(b, "whisky")
        @test get_default(ChoiceBlock([("tea", "Tea"), ("coffee", "Coffee")]; default = "tea")) == "tea"
        cb = ChoiceBlock(() -> [("tea", "Tea"), ("coffee", "Coffee")])                            # (callable choices)
        @test clean(cb, "tea") == "tea" && get_searchable_content(cb, "coffee") == ["Coffee"]
        @test get_searchable_content(ChoiceBlock([("choice-1", "Choice 1"), ("choice-2", "Choice 2")]), "choice-1") == ["Choice 1"]
        @test get_searchable_content(ChoiceBlock([("choice-1", "Choice 1")]; search_index = false), "choice-1") == String[]
        groups = [("Section 1", [("1-1", "Block 1"), ("1-2", "Block 2")]), ("Section 2", [("2-1", "Block 1"), ("2-2", "Block 2")])]
        @test get_searchable_content(ChoiceBlock(groups), "2-2") == ["Section 2", "Block 2"]       # test_optgroup_searchable_content
        @test get_searchable_content(ChoiceBlock([("choice-1", "Choice 1")]), "not-in-choices") == String[]   # test_invalid_searchable_content
        @test clean(ChoiceBlock(groups), "1-2") == "1-2"
        # TestMultipleChoiceBlock
        m = MultipleChoiceBlock([("tea", "Tea"), ("coffee", "Coffee")])
        @test clean(m, ["coffee"]) == ["coffee"]
        @test_throws ValidationError clean(m, ["whisky"])
        @test_throws ValidationError clean(m, [])
        @test clean(MultipleChoiceBlock([("tea", "Tea"), ("coffee", "Coffee")]; required = false), []) == []
        @test get_searchable_content(MultipleChoiceBlock([("choice-1", "Choice 1"), ("choice-2", "Choice 2")]), ["choice-1"]) == ["Choice 1"]
        @test get_searchable_content(MultipleChoiceBlock(groups), ["2-2"]) == ["Section 2", "Block 2"]
        # TestRichTextBlock
        @test get_default(RichTextBlock()) isa RichText && get_default(RichTextBlock()).source == ""   # test_get_default_with_fallback_value
        @test get_default(RichTextBlock(default = nothing)).source == ""
        @test get_default(RichTextBlock(default = "")).source == ""
        @test get_default(RichTextBlock(default = "<p>foo</p>")).source == "<p>foo</p>"
        @test get_default(RichTextBlock(default = RichText("<p>foo</p>"))).source == "<p>foo</p>"
        @test rstr(render(RichTextBlock(), RichText("<p>Lorem ipsum dolor sit amet</p>"))) == "<p>Lorem ipsum dolor sit amet</p>"
        @test_throws ValidationError clean(RichTextBlock(), RichText(""))                          # test_validate_required_richtext_block
        @test clean(RichTextBlock(required = false), RichText("")).source == ""
        rt = RichTextBlock(max_length = 20)                                                        # test_validate_max_length
        @test clean(rt, RichText("<p>short</p>")).source == "<p>short</p>"
        @test_throws ValidationError clean(rt, RichText("<p>this exceeds the 20 character limit</p>"))
        @test clean(rt, RichText("<p><a href=\"http://really-long-domain-name.example.com\">also</a> short</p>")) isa RichText
        @test get_searchable_content(RichTextBlock(), RichText("<p>Merry <a linktype=\"page\" id=\"4\">Christmas</a>! &amp; a happy new year</p>\n<p>Our Santa pet <b>Wagtail</b> has some cool stuff in store for you all!</p>")) ==
              ["Merry Christmas! & a happy new year \nOur Santa pet Wagtail has some cool stuff in store for you all!"]
        @test get_searchable_content(RichTextBlock(search_index = false), RichText("<p>x</p>")) == String[]
        @test get_searchable_content(RichTextBlock(), RichText("<p>mashed</p><p>po<i>ta</i>toes</p>")) == ["mashed potatoes"]
        @test normalize(RichTextBlock(), "<p>foo</p>") == RichText("<p>foo</p>") && normalize(RichTextBlock(), RichText("x")) == RichText("x")
        @test to_python(RichTextBlock(), "<p>x</p>") isa RichText && get_prep_value(RichTextBlock(), RichText("<p>x</p>")) == "<p>x</p>"
        # TestRawHTMLBlock
        h = RawHTMLBlock()
        @test get_default(h) isa SafeString && get_default(h).s == ""
        @test get_default(RawHTMLBlock(default = nothing)).s == "" && get_default(RawHTMLBlock(default = "<blink>BÖÖM</blink>")).s == "<blink>BÖÖM</blink>"
        @test get_prep_value(h, SafeString("<blink>BÖÖM</blink>")) == "<blink>BÖÖM</blink>"   # test_serialize
        @test to_python(h, "<blink>BÖÖM</blink>") == SafeString("<blink>BÖÖM</blink>")       # test_deserialize
        @test rstr(render(h, SafeString("<blink>BÖÖM</blink>"))) == "<blink>BÖÖM</blink>"
        @test clean(h, SafeString("<blink>BÖÖM</blink>")) == SafeString("<blink>BÖÖM</blink>")
        @test_throws ValidationError clean(h, SafeString(""))
        @test clean(RawHTMLBlock(required = false), SafeString("")) == SafeString("")
        # TestStaticBlock
        s = StaticBlock(template = "tests/blocks/heading_block.html", admin_text = "Latest posts - This block doesn't need to be configured.")
        @test get_default(s) === nothing && get_prep_value(s, "foo") === nothing && to_python(s, "foo") === nothing && normalize(s, "x") === nothing
        @test rstr(render(s, nothing)) == "<h1></h1>"
        @test rstr(render(StaticBlock(), nothing)) == ""
        @test block_option(s, :admin_text) == "Latest posts - This block doesn't need to be configured."
        # test_block_definition_registry / names and labels
        @test block_label(child_block(StructBlock([:first_name => CharBlock()]), :first_name)) == "First name"
        @test block_label(child_block(StructBlock([:first_name => CharBlock(label = "Given name")]), :first_name)) == "Given name"
    end
end

# --- test_blocks.py: StructBlock -----------------------------------------------------------------------------------

const LINK_BLOCK = StructBlock([:title => CharBlock(), :link => URLBlock()])
const SECTION_BLOCK = StructBlock([:title => CharBlock(), :body => RichTextBlock()]; template = "tests/blocks/section_block.html")

@testset "wagtail test_blocks: TestStructBlock" begin
    with_templates() do
        b = StructBlock([:title => CharBlock(), :link => URLBlock()])
        @test JuangoCMS.child_names(b) == ["title", "link"]                                                 # test_initialisation
        html = rstr(render(b, to_python(b, Dict("title" => "Wagtail site", "link" => "http://www.wagtail.org"))))   # test_render
        @test html == "<dl>\n    <dt>title</dt>\n    <dd>Wagtail site</dd>\n    <dt>link</dt>\n    <dd>http://www.wagtail.org</dd>\n</dl>"
        html = rstr(render(b, to_python(b, Dict("title" => "Wagtail site", "link" => "http://www.wagtail.org", "image" => 10))))
        @test occursin("<dt>title</dt>", html) && occursin("<dd>Wagtail site</dd>", html) && !occursin("<dt>image</dt>", html)  # test_render_unknown_field
        # (a child's text is escaped)
        @test occursin("<dd>&lt;i&gt;x&lt;/i&gt;</dd>", rstr(render(b, to_python(b, Dict("title" => "<i>x</i>", "link" => "")))))
        # test_get_api_representation_calls_same_method_on_fields_with_context
        @test get_api_representation(b, to_python(b, Dict("title" => "t", "link" => "l"))) == Dict("title" => "t", "link" => "l")
        # test_get_default
        d = get_default(StructBlock([:title => CharBlock(default = "Torchbox"), :link => URLBlock(default = "http://www.torchbox.com")]))
        @test d isa StructValue && d["title"] == "Torchbox" && d[:link] == "http://www.torchbox.com"
        d2 = get_default(StructBlock([:title => CharBlock(default = "Torchbox"), :link => URLBlock(default = "http://www.torchbox.com")];
                                     default = Dict("title" => "Wagtail")))
        @test d2["title"] == "Wagtail" && d2["link"] == "http://www.torchbox.com"
        # test_default_value_is_distinct_instance, test_bulk_to_python_returns_distinct_default_instances
        sb = StructBlock([:items => ListBlock(CharBlock())])
        a, a2 = get_default(sb), get_default(sb)
        push!(a["items"], "x")
        @test length(a2["items"]) == 1 && length(a["items"]) == 2
        bulk = bulk_to_python(sb, [Dict{String,Any}(), Dict{String,Any}()])
        push!(bulk[1]["items"], "y")
        @test length(bulk[2]["items"]) == 1
        # test_searchable_content
        @test get_searchable_content(b, to_python(b, Dict("title" => "Wagtail site", "link" => "http://www.wagtail.org"))) == ["Wagtail site"]
        @test get_searchable_content(StructBlock([:title => CharBlock()]; search_index = false), to_python(StructBlock([:title => CharBlock()]), Dict("title" => "x"))) == String[]
        # test_default_is_returned_as_structvalue, test_clean
        @test get_default(b) isa StructValue
        v = to_python(b, Dict("title" => "Wagtail site", "link" => "http://www.wagtail.org"))
        @test clean(b, v) isa StructValue && clean(b, v)["title"] == "Wagtail site"
        bad = to_python(b, Dict("title" => "Wagtail site", "link" => "not a url"))
        e = try; clean(b, bad); nothing; catch x; x; end
        @test e isa BlockValidationError && collect(keys(e.block_errors)) == ["link"]
        @test error_json(e) == Dict("blockErrors" => Dict("link" => Dict("messages" => ["Enter a valid URL."])))
        @test e.block_errors["link"].code == "invalid"                                        # (#580)
        # test_bound_blocks_are_available_on_template, test_render_structvalue
        sv = to_python(SECTION_BLOCK, Dict("title" => "Hello", "body" => "<i>italic</i> world"))
        @test rstr(render(SECTION_BLOCK, sv)) == "<h1>Hello</h1><i>italic</i> world"
        @test Juango.__html__(sv) == "<h1>Hello</h1><i>italic</i> world" && rstr(render_as_block(sv)) == "<h1>Hello</h1><i>italic</i> world"
        # test_render_block_with_extra_context, test_render_structvalue_with_extra_context
        @test rstr(render(SECTION_BLOCK, sv; context = Dict("language" => "fr"))) == "<h1 lang=\"fr\">Hello</h1><i>italic</i> world"
        @test rstr(render_as_block(sv; context = Dict("language" => "fr"))) == "<h1 lang=\"fr\">Hello</h1><i>italic</i> world"
        # test_copy_structvalue
        c = copy(sv); c["title"] = "Changed"
        @test sv["title"] == "Hello" && c["title"] == "Changed"
        # test_normalize_base_cases, test_recursive_normalize
        n = normalize(b, Dict("title" => "Wagtail", "link" => "x"))
        @test n isa StructValue && n["title"] == "Wagtail" && normalize(b, n) === n
        nested = StructBlock([:inner => StructBlock([:a => CharBlock()]), :rt => RichTextBlock()])
        nn = normalize(nested, Dict("inner" => Dict("a" => "b"), "rt" => "<p>x</p>"))
        @test nn["inner"] isa StructValue && nn["inner"]["a"] == "b" && nn["rt"] isa RichText
        # (stored and read back)
        @test get_prep_value(b, v) == Dict("title" => "Wagtail site", "link" => "http://www.wagtail.org")
    end
end

# --- test_blocks.py: TestStructBlockWithCustomStructValue (#583) ------------------------------------------------------

struct CustomStructValueTag end
struct LinkStructValueTag end
struct SectionStructValueTag end
joined_struct_value(v::StructValue{CustomStructValueTag}) = something(get(v, "title", ""), "") * something(get(v, "link", ""), "")
Juango.tattr(v::StructValue{SectionStructValueTag}, ::Val{:foo}) = "bar " * something(get(v, "title", ""), "")
Juango.tattr(v::StructValue{SectionStructValueTag}, ::Val{:title_with_suffix}) =
    isempty(something(get(v, "title", ""), "")) ? "EMPTY TITLE" : "SUFFIX " * v["title"]
"Wagtail's LinkBlock(StructBlock) with its Meta's value_class: a function that makes the block (a subclass adds children)."
link_struct_block(extra = Pair[]) = StructBlock(vcat(Pair[:title => CharBlock(), :page => PageChooserBlock(required = false),
                                                      :link => URLBlock(required = false)], extra); value_class = LinkStructValueTag)

@testset "wagtail test_blocks: TestStructBlockWithCustomStructValue" begin
    with_templates() do
        # test_initialisation
        b = StructBlock([:title => CharBlock(), :link => URLBlock()]; value_class = CustomStructValueTag)
        @test JuangoCMS.child_names(b) == ["title", "link"]
        bv = to_python(b, Dict("title" => "Birthday party", "link" => "https://myparty.co.uk"))
        @test bv isa StructValue{CustomStructValueTag} && joined_struct_value(bv) == "Birthday partyhttps://myparty.co.uk"
        @test get_default(b) isa StructValue{CustomStructValueTag}
        @test value_from_datadict(b, Dict("mylink-title" => "Torchbox", "mylink-link" => "http://www.torchbox.com"), Dict(), "mylink") isa
              StructValue{CustomStructValueTag}
        cv = clean(b, to_python(b, Dict("title" => "Torchbox", "link" => "http://www.torchbox.com/")))
        @test cv isa StructValue{CustomStructValueTag} && cv["title"] == "Torchbox"
        @test_throws BlockValidationError clean(b, to_python(b, Dict("title" => "Torchbox", "link" => "not a url")))
        @test_throws BlockValidationError clean_deferred(b, to_python(b, Dict("title" => "Torchbox", "link" => "not a url")))
        empty = to_python(b, Dict("title" => "", "link" => ""))
        @test_throws BlockValidationError clean(b, empty)
        cd = clean_deferred(b, empty)
        @test cd isa StructValue{CustomStructValueTag} && cd["title"] == "" && cd["link"] == ""
        # test_initialisation_from_subclass, test_initialisation_with_multiple_subclassses
        lb = link_struct_block()
        @test JuangoCMS.child_names(lb) == ["title", "page", "link"]
        @test to_python(lb, Dict("title" => "Website", "link" => "https://website.com")) isa StructValue{LinkStructValueTag}
        @test get_default(lb) isa StructValue{LinkStructValueTag}
        styled = link_struct_block([:classname => CharBlock()])
        @test JuangoCMS.child_names(styled) == ["title", "page", "link", "classname"]
        @test value_from_datadict(styled, Dict("queen-title" => "Torchbox", "queen-link" => "http://www.torchbox.com",
                                               "queen-classname" => "fullsize"), Dict(), "queen") isa StructValue{LinkStructValueTag}
        # test_value_property
        sb = StructBlock([:title => CharBlock(), :body => RichTextBlock()]; value_class = SectionStructValueTag)
        sv = to_python(sb, Dict("title" => "hello", "body" => "<b>world</b>"))
        @test Juango.tattr(sv, Val(:foo)) == "bar hello"
        @test rstr(Juango.render(Juango.Template("{{ v.foo }}"), Dict{String,Any}("v" => sv))) == "bar hello"
        # test_render_with_template
        tb = StructBlock([:title => CharBlock(required = false)]; value_class = SectionStructValueTag,
                         template = "tests/blocks/struct_block_custom_value.html")
        @test rstr(render(tb, to_python(tb, Dict("title" => "hello")))) == "<div>SUFFIX hello</div>\n"
        @test rstr(render(tb, to_python(tb, Dict{String,Any}()))) == "<div>EMPTY TITLE</div>\n"
        # test_normalize, test_normalize_incorrect_value_class
        nb = StructBlock([:text => TextBlock()]; value_class = CustomStructValueTag)
        @test normalize(nb, Dict("text" => "She sells sea shells")) isa StructValue{CustomStructValueTag}
        plain = StructValue{Nothing}(nb, ["text"], Dict{String,Any}("text" => "The quick brown fox"))
        @test normalize(nb, plain) isa StructValue{CustomStructValueTag} && normalize(nb, plain)["text"] == "The quick brown fox"
        # (a StructBlock without one has plain StructValues)
        @test to_python(StructBlock([:a => CharBlock()]), Dict("a" => "x")) isa StructValue{Nothing}
    end
end

# --- test_blocks.py: ListBlock -------------------------------------------------------------------------------------

@testset "wagtail test_blocks: TestListBlock" begin
    with_templates() do
        b = ListBlock(LINK_BLOCK)
        v = to_python(b, [Dict("title" => "Wagtail", "link" => "http://www.wagtail.org"), Dict("title" => "Django", "link" => "http://www.djangoproject.com")])
        html = rstr(render(b, v))
        @test startswith(html, "<ul>") && endswith(html, "</ul>")                                 # test_render_uses_ul
        @test occursin("<li><dl>", html) && count("<li>", html) == 2                              # test_render_uses_li
        @test occursin("<dd>Wagtail</dd>", html) && occursin("<dd>http://www.djangoproject.com</dd>", html)
        # test_render_calls_block_render_on_children, test_render_passes_context_to_children
        hb = ListBlock(CharBlock(template = "tests/blocks/heading_block.html"))
        @test rstr(render(hb, to_python(hb, ["Hello", "Goodbye"]); context = Dict("language" => "fr"))) ==
              "<ul><li><h1 lang=\"fr\">Hello</h1></li>\n<li><h1 lang=\"fr\">Goodbye</h1></li></ul>"
        @test get_api_representation(ListBlock(CharBlock()), to_python(ListBlock(CharBlock()), ["a", "b"])) == ["a", "b"]
        @test get_searchable_content(b, v) == ["Wagtail", "Django"]                               # test_searchable_content
        @test get_searchable_content(ListBlock(LINK_BLOCK; search_index = false), v) == String[]
        # test_can_specify_default, test_default_default, test_default_value_is_distinct_instance
        d = get_default(ListBlock(CharBlock(); default = ["peas", "carrots"]))
        @test collect(d) == ["peas", "carrots"]
        dd = get_default(ListBlock(CharBlock(default = "chocolate")))
        @test collect(dd) == ["chocolate"]
        lb = ListBlock(CharBlock(); default = ["chocolate"])
        x = get_default(lb); push!(x, "vanilla")
        @test collect(get_default(lb)) == ["chocolate"]
        # test_clean_preserves_block_ids
        cb = ListBlock(CharBlock())
        bv = to_python(cb, [Dict("type" => "item", "value" => "foo", "id" => "11111111-1111-1111-1111-111111111111"),
                           Dict("type" => "item", "value" => "bar", "id" => "22222222-2222-2222-2222-222222222222")])
        @test bound_blocks(clean(cb, bv))[1].id == "11111111-1111-1111-1111-111111111111"
        # test_min_num_validation_errors, test_max_num_validation_errors
        mb = ListBlock(CharBlock(); min_num = 2, max_num = 3)
        e = try; clean(mb, to_python(mb, ["foo"])); nothing; catch x; x; end
        @test e isa BlockValidationError && e.non_block_errors == ["The minimum number of items is 2"]
        @test error_json(e) == Dict("messages" => ["The minimum number of items is 2"])
        @test collect(clean(mb, to_python(mb, ["foo", "bar"]))) == ["foo", "bar"]
        e = try; clean(mb, to_python(mb, ["a", "b", "c", "d"])); nothing; catch x; x; end
        @test e.non_block_errors == ["The maximum number of items is 3"]
        e = try; clean(cb, to_python(cb, ["foo", ""])); nothing; catch x; x; end            # (an item's error, by position)
        @test e isa BlockValidationError && collect(keys(e.block_errors)) == [2]
        @test error_json(e) == Dict("blockErrors" => Dict(2 => Dict("messages" => ["This field is required."])))
        @test e.block_errors[2].code == "required"                                            # (#580)
        # test_unpack_old_database_format, test_bulk_unpack_old_database_format
        lv = to_python(cb, ["foo", "bar"])
        @test length(lv) == 2 && lv[1] == "foo" && length(bound_blocks(lv)) == 2 && bound_blocks(lv)[1].value == "foo"
        @test occursin(r"^[0-9a-f-]+$", bound_blocks(lv)[1].id)
        bl = bulk_to_python(cb, [["foo", "bar"], ["baz"]])
        @test collect(bl[1]) == ["foo", "bar"] && collect(bl[2]) == ["baz"]
        # test_unpack_new_database_format, test_bulk_unpack_new_database_format
        lv = to_python(cb, [Dict("type" => "item", "value" => "foo", "id" => "0000"), Dict("type" => "item", "value" => "bar", "id" => "0001")])
        @test lv[2] == "bar" && bound_blocks(lv)[2].id == "0001"
        @test get_prep_value(cb, lv) == [Dict("type" => "item", "value" => "foo", "id" => "0000"), Dict("type" => "item", "value" => "bar", "id" => "0001")]
        bl = bulk_to_python(cb, [[Dict("type" => "item", "value" => "foo", "id" => "0000")], [Dict("type" => "item", "value" => "baz", "id" => "0002")]])
        @test bound_blocks(bl[2])[1].id == "0002" && bl[1][1] == "foo"
        # test_assign_listblock_with_list (a plain vector normalized), test_normalize_base_case, test_normalize_empty
        n = normalize(cb, ["foo", "bar"])
        @test n isa ListValue && collect(n) == ["foo", "bar"] && normalize(cb, n) === n
        @test isempty(normalize(cb, []))
        rn = normalize(ListBlock(RichTextBlock()), ["<p>x</p>"])
        @test rn[1] isa RichText                                                                  # test_recursive_normalize
        # (a ListValue is changed in place and its new items get ids)
        lv = to_python(cb, ["a"]); push!(lv, "b"); insert!(lv, 1, "z"); lv[3] = "c"; deleteat!(lv, 2)
        @test collect(lv) == ["z", "c"] && all(c -> c.id !== nothing, bound_blocks(lv))
    end
end

# --- test_blocks.py: StreamBlock -----------------------------------------------------------------------------------

const ARTICLE_BLOCK = StreamBlock([:heading => CharBlock(), :paragraph => CharBlock()])

@testset "wagtail test_blocks: TestStreamBlock, TestNormalizeStreamBlock" begin
    with_templates() do
        @test JuangoCMS.child_names(ARTICLE_BLOCK) == ["heading", "paragraph"]                              # test_initialisation
        # test_required_raises_an_exception_if_empty, test_required_does_not_raise..., test_not_required..., test_required_by_default
        @test_throws BlockValidationError clean(StreamBlock([:paragraph => CharBlock()]; required = true), [])
        @test length(clean(StreamBlock([:paragraph => CharBlock()]; required = true), [("paragraph", "Hello")])) == 1
        @test isempty(clean(StreamBlock([:paragraph => CharBlock()]; required = false), []))
        @test JuangoCMS.block_required(StreamBlock([:paragraph => CharBlock()]))
        # test_render
        v = to_python(ARTICLE_BLOCK, [Dict("type" => "heading", "value" => "My title"), Dict("type" => "paragraph", "value" => "My first paragraph"),
                                      Dict("type" => "paragraph", "value" => "My second paragraph")])
        @test rstr(render(ARTICLE_BLOCK, v)) == "<div class=\"block-heading\">My title</div>\n<div class=\"block-paragraph\">My first paragraph</div>\n<div class=\"block-paragraph\">My second paragraph</div>"
        # test_render_unknown_type: a stored child of a type the block no longer has is left out
        v2 = to_python(ARTICLE_BLOCK, [Dict("type" => "foo", "value" => "Hello"), Dict("type" => "paragraph", "value" => "My first paragraph")])
        @test length(v2) == 1 && rstr(render(ARTICLE_BLOCK, v2)) == "<div class=\"block-paragraph\">My first paragraph</div>"
        # test_render_calls_block_render_on_children, test_render_passes_context_to_children
        hs = StreamBlock([:heading => CharBlock(template = "tests/blocks/heading_block.html"), :paragraph => CharBlock()])
        hv = to_python(hs, [Dict("type" => "heading", "value" => "Hello")])
        @test rstr(render(hs, hv)) == "<div class=\"block-heading\"><h1>Hello</h1></div>"
        @test rstr(render(hs, hv; context = Dict("language" => "fr"))) == "<div class=\"block-heading\"><h1 lang=\"fr\">Hello</h1></div>"
        # test_render_on_stream_child_uses_child_template, test_can_pass_context_to_stream_child_template
        @test Juango.__html__(hv[1]) == "<h1>Hello</h1>" && rstr(render_as_block(hv[1]; context = Dict("language" => "fr"))) == "<h1 lang=\"fr\">Hello</h1>"
        # test_get_api_representation_calls_same_method_on_children_with_context
        @test get_api_representation(ARTICLE_BLOCK, to_python(ARTICLE_BLOCK, [Dict("type" => "heading", "value" => "t", "id" => "1")])) ==
              [Dict("type" => "heading", "value" => "t", "id" => "1")]
        # test_validation_errors
        vb = StreamBlock([:email => EmailBlock(), :number => IntegerBlock()])
        e = try; clean(vb, [("email", "foo"), ("number", 3), ("email", "bar@example.com"), ("number", "nan")]); nothing; catch x; x; end
        @test e isa BlockValidationError && sort!(collect(keys(e.block_errors))) == [1, 4]
        @test JuangoCMS.error_messages(e.block_errors[1]) == ["Enter a valid email address."] && JuangoCMS.error_messages(e.block_errors[4]) == ["Enter a whole number."]
        @test error_json(e) == Dict("blockErrors" => Dict(1 => Dict("messages" => ["Enter a valid email address."]), 4 => Dict("messages" => ["Enter a whole number."])))
        # test_min_num_validation_errors, test_max_num_validation_errors
        mb = StreamBlock([:heading => CharBlock(), :paragraph => CharBlock()]; min_num = 1, max_num = 2)
        e = try; clean(mb, []); nothing; catch x; x; end
        @test e.non_block_errors == ["The minimum number of items is 1"]
        @test length(clean(mb, [("heading", "x")])) == 1
        e = try; clean(mb, [("heading", "a"), ("paragraph", "b"), ("paragraph", "c")]); nothing; catch x; x; end
        @test e.non_block_errors == ["The maximum number of items is 2"]
        # test_block_counts_min_validation_errors, test_block_counts_max_validation_errors
        cb = StreamBlock([:heading => CharBlock(), :paragraph => CharBlock()]; block_counts = Dict("heading" => Dict("min_num" => 1, "max_num" => 1)))
        e = try; clean(cb, [("paragraph", "x")]); nothing; catch x; x; end
        @test e.non_block_errors == ["Heading: The minimum number of items is 1"]
        e = try; clean(cb, [("heading", "a"), ("heading", "b")]); nothing; catch x; x; end
        @test e.non_block_errors == ["Heading: The maximum number of items is 1"]
        @test length(clean(cb, [("heading", "a"), ("paragraph", "b")])) == 2
        @test length(clean(StreamBlock([:heading => CharBlock()]; block_counts = Dict("heading" => Dict("min_num" => 1))), [("heading", "x")]; ignore_required_constraints = true)) == 1
        @test isempty(clean(StreamBlock([:heading => CharBlock()]; block_counts = Dict("heading" => Dict("min_num" => 1))), []; ignore_required_constraints = true))
        # test_searchable_content
        @test get_searchable_content(ARTICLE_BLOCK, v) == ["My title", "My first paragraph", "My second paragraph"]
        @test get_searchable_content(StreamBlock([:heading => CharBlock()]; search_index = false), [("heading", "x")]) == String[]
        # test_meta_default, test_constructor_default
        md = get_default(StreamBlock([:heading => CharBlock(), :paragraph => CharBlock()]; default = [("heading", "A default heading")]))
        @test md isa StreamValue && block_type(md[1]) == "heading" && md[1].value == "A default heading"
        # test_stream_value_equality
        @test to_python(ARTICLE_BLOCK, [("heading", "x", "1")]) == to_python(ARTICLE_BLOCK, [("heading", "x", "1")])
        @test to_python(ARTICLE_BLOCK, [("heading", "x", "1")]) != to_python(ARTICLE_BLOCK, [("heading", "y", "1")])
        @test to_python(ARTICLE_BLOCK, [("heading", "x")]) != to_python(ARTICLE_BLOCK, [("heading", "x"), ("heading", "x")])
        # test_get_prep_value_not_lazy, test_get_prep_value_is_lazy: ids kept, the missing ones made
        for lazy in (false, true)
            data = [Dict{String,Any}("type" => "heading", "value" => "this is my heading", "id" => "0000"),
                    Dict{String,Any}("type" => "paragraph", "value" => "<p>this is a paragraph</p>")]
            sv = lazy ? to_python(ARTICLE_BLOCK, data) : StreamValue(ARTICLE_BLOCK, [("heading", "this is my heading", "0000"), ("paragraph", "<p>this is a paragraph</p>")])
            prep = get_prep_value(ARTICLE_BLOCK, sv)
            @test prep[1] == Dict("type" => "heading", "value" => "this is my heading", "id" => "0000")
            @test prep[2]["type"] == "paragraph" && occursin(r"^[0-9a-f-]{36}$", prep[2]["id"])
            @test get_prep_value(ARTICLE_BLOCK, sv)[2]["id"] == prep[2]["id"]                     # (the id is kept)
        end
        # test_get_prep_value_nested_streamblocks_(not_)lazy
        nb = StreamBlock([:heading => CharBlock(), :sub => StreamBlock([:item => CharBlock()])])
        nv = to_python(nb, [Dict("type" => "sub", "value" => [Dict("type" => "item", "value" => "x", "id" => "inner")], "id" => "outer")])
        @test nv[1].value isa StreamValue && nv[1].value[1].value == "x"
        @test get_prep_value(nb, nv) == [Dict("type" => "sub", "value" => [Dict("type" => "item", "value" => "x", "id" => "inner")], "id" => "outer")]
        # test_modifications_to_stream_child_id_are_saved, test_modifications_to_stream_child_value_are_saved
        sv = to_python(ARTICLE_BLOCK, [Dict("type" => "heading", "value" => "hello", "id" => "0001")])
        sv[1].id = "0003"
        @test get_prep_value(ARTICLE_BLOCK, sv)[1]["id"] == "0003"
        sv[1].value = "bonjour"
        @test get_prep_value(ARTICLE_BLOCK, sv)[1]["value"] == "bonjour"
        # test_set_streamvalue_item, test_delete_streamvalue_item, test_insert_streamvalue_item, test_append_streamvalue_item
        sv = to_python(ARTICLE_BLOCK, [Dict("type" => "heading", "value" => "hello", "id" => "0001"), Dict("type" => "paragraph", "value" => "world", "id" => "0002")])
        sv[2] = ("heading", "goodbye", "0003")
        @test get_prep_value(ARTICLE_BLOCK, sv) == [Dict("type" => "heading", "value" => "hello", "id" => "0001"), Dict("type" => "heading", "value" => "goodbye", "id" => "0003")]
        deleteat!(sv, 1)
        @test get_prep_value(ARTICLE_BLOCK, sv) == [Dict("type" => "heading", "value" => "goodbye", "id" => "0003")]
        insert!(sv, 1, ("paragraph", "hello again", "0004"))
        @test get_prep_value(ARTICLE_BLOCK, sv)[1] == Dict("type" => "paragraph", "value" => "hello again", "id" => "0004")
        push!(sv, ("paragraph", "goodbye again", "0005"))
        @test get_prep_value(ARTICLE_BLOCK, sv)[3] == Dict("type" => "paragraph", "value" => "goodbye again", "id" => "0005")
        @test_throws ArgumentError push!(sv, ("nope", "x"))
        # test_streamvalue_raw_data
        st = to_python(ARTICLE_BLOCK, [Dict("type" => "heading", "value" => "hello", "id" => "0001"), Dict("type" => "paragraph", "value" => "world", "id" => "0002")])
        @test raw_data(st)[1] == Dict("type" => "heading", "value" => "hello", "id" => "0001")
        raw_data(st)[1]["value"] = "bonjour"
        @test raw_data(st)[1] == Dict("type" => "heading", "value" => "bonjour", "id" => "0001")
        @test get_prep_value(ARTICLE_BLOCK, st) == [Dict("type" => "heading", "value" => "bonjour", "id" => "0001"), Dict("type" => "paragraph", "value" => "world", "id" => "0002")]
        @test st[1].value == "bonjour"                     # (once converted, the child takes precedence over its raw data)
        raw_data(st)[1]["value"] = "guten tag"
        @test raw_data(st)[1]["value"] == "guten tag" && st[1].value == "bonjour"
        @test get_prep_value(ARTICLE_BLOCK, st)[1]["value"] == "bonjour"
        raw_data(st)[1] = Dict{String,Any}("type" => "heading", "value" => "konnichiwa", "id" => "0003")   # (replacing it outright does)
        @test get_prep_value(ARTICLE_BLOCK, st)[1] == Dict("type" => "heading", "value" => "konnichiwa", "id" => "0003") && st[1].value == "konnichiwa"
        # (raw data of a child added in Julia is its stored form)
        push!(st, ("paragraph", "added", "0009"))
        @test raw_data(st)[3] == Dict("type" => "paragraph", "value" => "added", "id" => "0009")
        # blocks_by_name, first_block_by_name
        bv = to_python(ARTICLE_BLOCK, [Dict("type" => "heading", "value" => "h1"), Dict("type" => "paragraph", "value" => "p"), Dict("type" => "heading", "value" => "h2")])
        @test [c.value for c in blocks_by_name(bv, "heading")] == ["h1", "h2"] && first_block_by_name(bv, "paragraph").value == "p"
        @test isempty(blocks_by_name(bv, "nope")) && first_block_by_name(bv, "nope") === nothing
        # test_block_names
        @test [block_name(c) for (_, c) in StreamBlock([:heading => CharBlock(), :paragraph => CharBlock()]).child_blocks] == ["heading", "paragraph"]
        # TestNormalizeStreamBlock
        @test isempty(normalize(ARTICLE_BLOCK, [])) && normalize(ARTICLE_BLOCK, []) isa StreamValue
        n = normalize(ARTICLE_BLOCK, [("heading", "Hello"), ("paragraph", "World")])
        @test n isa StreamValue && [block_type(c) for c in n] == ["heading", "paragraph"] && normalize(ARTICLE_BLOCK, n) === n
        rec = StreamBlock([:rt => RichTextBlock(), :inner => StreamBlock([:rt => RichTextBlock()])])
        rn = normalize(rec, [("rt", "<p>a</p>"), ("inner", [("rt", "<p>b</p>")])])
        @test rn[1].value isa RichText && rn[2].value isa StreamValue && rn[2].value[1].value isa RichText
        # (a StreamField's stored text that isn't JSON is kept as raw_text)
        rt = to_python(ARTICLE_BLOCK, "not json at all")
        @test isempty(rt) && rt.raw_text == "not json at all"
    end
end

# --- test_blocks.py: PageChooserBlock, include_block, system checks ------------------------------------------------

@testset "wagtail test_blocks: TestPageChooserBlock, TestStructBlockWithFixtures, TestStreamBlockWithFixtures" begin
    cms_block() do
        christmas = page_at("/home/events/christmas/")
        b = PageChooserBlock()
        @test get_prep_value(b, christmas) == christmas.id && get_prep_value(b, nothing) === nothing         # test_serialize
        @test to_python(b, christmas.id) == christmas && to_python(b, christmas.id) isa Page && to_python(b, nothing) === nothing
        @test to_python(PageChooserBlock(page_type = CT.EventPage), christmas.id) isa CT.EventPage     # (one page type: its instances)
        @test to_python(b, 999_999) === nothing                                                   # (a page that's gone)
        # test_clean
        @test clean(PageChooserBlock(required = true), christmas) == christmas
        @test_throws ValidationError clean(PageChooserBlock(required = true), nothing)
        @test clean(PageChooserBlock(required = false), nothing) === nothing
        @test clean(PageChooserBlock(page_type = CT.EventPage), christmas.id).id == christmas.id
        @test_throws ValidationError clean(PageChooserBlock(page_type = CT.SimplePage), christmas)
        # test_target_model_default, _string, _literal, _multiple_strings, _multiple_literals
        @test JuangoCMS.target_models(PageChooserBlock()) == [Page]
        @test JuangoCMS.target_models(PageChooserBlock(page_type = "cmstests.SimplePage")) == [CT.SimplePage]
        @test JuangoCMS.target_models(PageChooserBlock(page_type = CT.SimplePage)) == [CT.SimplePage]
        @test JuangoCMS.target_models(PageChooserBlock(page_type = ["cmstests.SimplePage", "cmstests.EventPage"])) == [CT.SimplePage, CT.EventPage]
        @test JuangoCMS.target_models(PageChooserBlock(page_type = [CT.SimplePage, CT.EventPage])) == [CT.SimplePage, CT.EventPage]
        # test_bulk_to_python (one query), test_bulk_to_python_distinct_instances
        about = page_at("/home/about-us/")
        bulk, n = Juango.count_queries(() -> bulk_to_python(b, [christmas.id, nothing, about.id, christmas.id]))
        @test bulk[1] == christmas && bulk[2] === nothing && bulk[3] == about && bulk[4] == bulk[1] && bulk[4] !== bulk[1] && n == 1
        # render_basic: a link to the page
        @test rstr(render(b, specific(christmas))) == "<a href=\"/events/christmas/\">Christmas</a>"
        # TestStructBlockWithFixtures / TestStreamBlockWithFixtures.test_bulk_to_python: one query for all the pages
        sb = StructBlock([:page => PageChooserBlock(), :text => CharBlock()])
        vals = bulk_to_python(sb, [Dict("page" => christmas.id, "text" => "a"), Dict("page" => about.id, "text" => "b")])
        @test vals[1]["page"] == christmas && vals[2]["page"] == about
        st = StreamBlock([:page => PageChooserBlock(), :text => CharBlock()])
        sv = to_python(st, [Dict("type" => "page", "value" => christmas.id), Dict("type" => "text", "value" => "x"), Dict("type" => "page", "value" => about.id)])
        q = nq(() -> sv[1])
        @test q >= 1 && nq(() -> (sv[3]; sv[2])) == 0 && sv[3].value == about    # (all the pages at once)
        lb = ListBlock(PageChooserBlock())
        lv = to_python(lb, [christmas.id, about.id])
        @test lv[1] == christmas && lv[2] == about                                                 # TestListBlockWithFixtures
        # (a template block with the page)
        with_templates() do
            lnk = PageChooserBlock(template = "tests/blocks/link_block.html")
            @test rstr(render(lnk, specific(christmas); context = Dict("extra" => "<b>!</b>"))) == "<a href=\"/events/christmas/\">Christmas</a> &lt;b&gt;!&lt;/b&gt;"
        end
    end
end

@testset "wagtail test_blocks: TestIncludeBlockTag, TestValidationErrorAsJsonData, TestSystemCheck" begin
    with_templates() do
        bb = BoundBlock(CharBlock(template = "tests/blocks/heading_block.html"), "bonjour")
        @test occursin("<body><h1 lang=\"fr\">bonjour</h1></body>", render_tpl("tests/blocks/include_block_test.html", Dict("test_block" => bb, "language" => "fr")))
        sv = to_python(SECTION_BLOCK, Dict("title" => "Bonjour", "body" => "monde <i>italique</i>"))
        @test occursin("<body><h1 lang=\"fr\">Bonjour</h1>monde <i>italique</i></body>", render_tpl("tests/blocks/include_block_test.html", Dict("test_block" => sv, "language" => "fr")))
        sb = StreamBlock([:heading => CharBlock(template = "tests/blocks/heading_block.html"), :paragraph => CharBlock()]; template = "tests/blocks/stream_with_language.html")
        stv = to_python(sb, [Dict("type" => "heading", "value" => "Bonjour")])
        @test occursin("<div class=\"heading\" lang=\"fr\"><h1 lang=\"fr\">Bonjour</h1></div>", render_tpl("tests/blocks/include_block_test.html", Dict("test_block" => stv, "language" => "fr")))
        @test occursin("<body>42</body>", render_tpl("tests/blocks/include_block_test.html", Dict("test_block" => 42)))
        @test occursin("<body><h1 lang=\"fr\">bonjour</h1></body>", render_tpl("tests/blocks/include_block_test_with_filter.html", Dict("test_block" => bb, "language" => "fr")))
        @test occursin("<body>999</body>", render_tpl("tests/blocks/include_block_test_with_filter.html", Dict("test_block" => nothing, "language" => "fr")))
        @test occursin("<body><h1 lang=\"fr\" class=\"important\">bonjour</h1></body>", render_tpl("tests/blocks/include_block_with_test.html", Dict("test_block" => bb, "language" => "fr")))
        @test occursin("<body><h1 class=\"important\">bonjour</h1></body>", render_tpl("tests/blocks/include_block_only_test.html", Dict("test_block" => bb, "language" => "fr")))
        evil = BoundBlock(CharBlock(), to_python(CharBlock(), "some <em>evil</em> HTML"))
        @test occursin("<body>some &lt;em&gt;evil&lt;/em&gt; HTML</body>", render_tpl("tests/blocks/include_block_test.html", Dict("test_block" => evil)))
        @test occursin("<body>some <em>evil</em> HTML</body>", render_tpl("tests/blocks/include_block_autoescape_off_test.html", Dict("test_block" => evil)))
        @test occursin("<body>some &lt;em&gt;evil&lt;/em&gt; HTML</body>", render_tpl("tests/blocks/include_block_test.html", Dict("test_block" => "some <em>evil</em> HTML")))
        @test occursin("<body>some <em>evil</em> HTML</body>", render_tpl("tests/blocks/include_block_autoescape_off_test.html", Dict("test_block" => "some <em>evil</em> HTML")))
        # (a StreamChild in a for loop, and {{ value.render_as_block }})
        t = Juango.Template("{% load cms_tags %}{% for b in v %}{{ b.block_type }}={% include_block b %};{% endfor %}")
        @test rstr(Juango.render(t, Dict{String,Any}("v" => stv, "language" => "de"))) == "heading=<h1 lang=\"de\">Bonjour</h1>;"
    end
    # TestValidationErrorAsJsonData
    @test error_json(ValidationError("This field is required.")) == Dict("messages" => ["This field is required."])
    @test error_json(ValidationError(["This field is required.", "It is also wrong."])) == Dict("messages" => ["This field is required.", "It is also wrong."])
    e = BlockValidationError(; block_errors = Dict("name" => ValidationError("This field is required.")), non_block_errors = ["Either email or telephone number must be specified."])
    @test error_json(e) == Dict("messages" => ["Either email or telephone number must be specified."], "blockErrors" => Dict("name" => Dict("messages" => ["This field is required."])))
    @test error_json(BlockValidationError(; non_block_errors = ["x"])) == Dict("messages" => ["x"])
    @test error_json(BlockValidationError(; block_errors = Dict(1 => ValidationError("y")))) == Dict("blockErrors" => Dict(1 => Dict("messages" => ["y"])))
    nested = BlockValidationError(; block_errors = Dict(2 => BlockValidationError(; block_errors = Dict("name" => ValidationError("z")))))
    @test error_json(nested) == Dict("blockErrors" => Dict(2 => Dict("blockErrors" => Dict("name" => Dict("messages" => ["z"])))))
    # TestSystemCheck: block names must be identifiers, checked through nested blocks
    @test block_check_errors(StreamBlock([Symbol("heading") => CharBlock(), Symbol("rich text") => RichTextBlock()])) == ["Block name \"rich text\" cannot contain spaces"]
    @test block_check_errors(StreamBlock([Symbol("") => CharBlock()])) == ["Block name cannot be empty"]
    @test block_check_errors(StreamBlock([Symbol("rich-text") => CharBlock()])) == ["Block name \"rich-text\" cannot contain dashes"]
    @test block_check_errors(StreamBlock([Symbol("99richtext") => CharBlock()])) == ["Block name \"99richtext\" cannot begin with a digit"]
    @test block_check_errors(StreamBlock([Symbol("rich+text") => CharBlock()])) == ["Block name \"rich+text\" cannot contain non-alphanumeric characters"]
    @test block_check_errors(StreamBlock([:a => ListBlock(StructBlock([Symbol("bad name") => CharBlock()]))])) == ["Block name \"bad name\" cannot contain spaces"]
    @test block_check_errors(StreamBlock([:a => StreamBlock([Symbol("bad name") => CharBlock()])])) == ["Block name \"bad name\" cannot contain spaces"]
    @test isempty(block_check_errors(StreamBlock([:heading => CharBlock(), :rich_text => RichTextBlock()])))
end

# --- test_streamfield.py --------------------------------------------------------------------------------------------

@testset "wagtail test_streamfield" begin
    cms_block() do
        target = page_at("/home/events/christmas/")       # (Wagtail's tests have an image here)
        M = BT.JSONStreamModel
        with_image = create(M; body = tojson([Dict("type" => "image", "value" => target.id), Dict("type" => "text", "value" => "foo")]))
        no_image = create(M; body = tojson([Dict("type" => "text", "value" => "foo")]))
        three = create(M; body = tojson([Dict("type" => "text", "value" => "foo"), Dict("type" => "image", "value" => target.id), Dict("type" => "text", "value" => "bar")]))
        # TestLazyStreamField.test_lazy_load: nothing fetched until a chooser's value is used
        local inst, body
        @test nq(() -> (inst = get(objects(M); id = with_image.id))) == 1
        @test nq(() -> (body = inst.body)) == 0
        @test nq(() -> body[1].value) >= 1
        @test nq(() -> (body[1].value == target && body[2].value == "foo")) == 0 && body[1].value == target
        # test_slice
        inst = get(objects(M); id = three.id)
        inst.body[2].value
        @test nq(() -> [c.value for c in inst.body[2:3]]) == 0 && [c.value for c in inst.body[2:3]] == [target, "bar"]
        @test [c.value for c in inst.body[1:2:3]] == ["foo", "bar"]
        # test_lazy_load_no_images, test_lazy_load_queryset
        inst = get(objects(M); id = no_image.id)
        @test nq(() -> inst.body[1].value) == 0 && inst.body[1].value == "foo"
        lookup = Dict(i.id => i for i in filter(objects(M); id__in = [with_image.id, no_image.id]))
        @test nq(() -> lookup[no_image.id].body[1]) == 0
        # test_lazy_load_queryset_bulk: all the chooser's values in one query
        about = page_at("/home/about-us/")
        wi = create(M; body = tojson([Dict("type" => "image", "value" => target.id), Dict("type" => "image", "value" => nothing),
                                    Dict("type" => "image", "value" => about.id), Dict("type" => "text", "value" => "foo")]))
        inst = get(objects(M); id = wi.id)
        inst.body[1]
        @test nq(() -> (inst.body[1].value.title == "Christmas" && inst.body[2].value === nothing && inst.body[3].value.title == "About us")) == 0
        # test_lazy_load_get_prep_value: saving what wasn't used writes it back as it was (no query for the chooser)
        inst = get(objects(M); id = with_image.id)
        @test nq(() -> save!(inst)) == 1
        @test get(objects(M); id = with_image.id).body.raw[1]["value"] == target.id
        # TestStreamValueAccess
        jb = create(M; body = tojson([Dict("type" => "text", "value" => "foo")]))
        jb.body = [("rich_text", RichText("<h2>hello world</h2>"))]                             # test_can_assign_as_list
        save!(jb)
        fb = get(objects(M); id = jb.id).body
        @test fb isa StreamValue && length(fb) == 1 && fb[1].value isa RichText && fb[1].value.source == "<h2>hello world</h2>"
        jb.body = [("rich_text", "<h2>hello world</h2>")]                                       # test_normalize_on_assign
        save!(jb)
        @test get(objects(M); id = jb.id).body[1].value == RichText("<h2>hello world</h2>")
        jb = create(M; body = tojson([Dict("type" => "text", "value" => "foo")]))
        push!(jb.body, ("text", "bar")); save!(jb)                                               # test_can_append
        fb = get(objects(M); id = jb.id).body
        @test length(fb) == 2 && block_type(fb[1]) == "text" && fb[1].value == "foo" && fb[2].value == "bar"
        push!(jb.body, ("rich_text", "<h2>hello world</h2>")); save!(jb)                          # test_normalize_on_append
        @test get(objects(M); id = jb.id).body[3].value == RichText("<h2>hello world</h2>")
        jb.body[1] = ("rich_text", "<h2>hello world</h2>"); save!(jb)                             # test_normalize_on_replace
        @test block_type(get(objects(M); id = jb.id).body[1]) == "rich_text"
        q = get(objects(M); id = jb.id); push!(q.body, ("text", "baz")); save!(q)                 # test_can_append_on_queried_instance
        @test get(objects(M); id = jb.id).body[end].value == "baz"
        # test_complex_assignment
        page = BT.StreamPage(; title = "Test page", body = [])
        page.body = [("rich_text", "<h2>hello world</h2>"), ("books", [("title", "Great Expectations"), ("author", "Charles Dickens")])]
        @test block_type(page.body[1]) == "rich_text" && page.body[1].value == RichText("<h2>hello world</h2>")
        @test block_type(page.body[2]) == "books" && page.body[2].value isa StreamValue && length(page.body[2].value) == 2
        @test block_type(page.body[2].value[1]) == "title" && page.body[2].value[1].value == "Great Expectations"
        @test page.body[2].value[2].value == "Charles Dickens"
        # (a page with a StreamField: saved, read back, its revision's content)
        add_child!(page_at("/home/"), page)
        sp = get(objects(BT.StreamPage); id = page.id)
        @test sp.body[2].value[2].value == "Charles Dickens"
        rev = save_revision!(sp)
        @test rev.content["body"][2]["value"][1]["value"] == "Great Expectations"
        sp.body[1] = ("text", "changed"); rev2 = save_revision!(sp)
        old = revision_object(rev)
        @test old.body isa StreamValue && old.body[1].value == RichText("<h2>hello world</h2>") && revision_object(rev2).body[1].value == "changed"
        # TestComplexDefault.test_default_value (a new value each time)
        cd = BT.ComplexDefaultStreamPage(; title = "Test page")
        @test block_type(cd.body[1]) == "rich_text" && cd.body[1].value == RichText("<p>My <i>lovely</i> books</p>")
        @test block_type(cd.body[2]) == "books" && cd.body[2].value isa StreamValue && cd.body[2].value[1].value == "The Great Gatsby"
        @test cd.body[2].value[2].value == "F. Scott Fitzgerald"
        push!(cd.body, ("rich_text", "x"))
        @test length(BT.ComplexDefaultStreamPage(; title = "Another").body) == 2
        # TestStreamFieldRendering, TestStreamFieldDjangoRendering
        inst = create(M; body = tojson([Dict("type" => "rich_text", "value" => "<p>Rich text</p>"), Dict("type" => "rich_text", "value" => "<p>Привет, Микола</p>"),
                                      Dict("type" => "image", "value" => target.id), Dict("type" => "text", "value" => "Hello, World!")]))
        inst = get(objects(M); id = inst.id)
        expected = join(["<div class=\"block-rich_text\"><p>Rich text</p></div>", "<div class=\"block-rich_text\"><p>Привет, Микола</p></div>",
                         "<div class=\"block-image\"><a href=\"/events/christmas/\">Christmas</a></div>", "<div class=\"block-text\">Hello, World!</div>"], "\n")
        @test Juango.__html__(inst.body) == expected
        @test rstr(Juango.render(Juango.Template("{{ instance.body }}"), Dict{String,Any}("instance" => inst))) == expected
        # TestRequiredStreamField: the field's blank decides, whatever the block said
        for blk in (StreamBlock([:paragraph => CharBlock()]; required = false), StreamBlock([:paragraph => CharBlock()]; required = true))
            f = StreamField(blk)
            @test JuangoCMS.block_required(stream_block(f)) && (try; clean(stream_block(f), []); false; catch e; e isa BlockValidationError; end)
            f = StreamField(blk; blank = true)
            @test !JuangoCMS.block_required(stream_block(f)) && isempty(clean(stream_block(f), []))
        end
        @test JuangoCMS.block_required(stream_block(StreamField([:paragraph => CharBlock()])))
        @test stream_block(BT.JSONStreamModel, :body) === BT.JSONStreamModel(; body = []).body.block && JuangoCMS.child_names(stream_block(BT.JSONStreamModel, :body)) == ["text", "rich_text", "image"]
        # TestStreamFieldCountValidation
        mm = create(BT.JSONMinMaxCountStreamModel; body = tojson([]))
        @test block_option(mm.body.block, :min_num) == 2 && block_option(mm.body.block, :max_num) == 5        # test_minmax_pass_to_block
        bc = create(BT.JSONBlockCountsStreamModel; body = tojson([]))
        counts = block_option(bc.body.block, :block_counts)
        @test counts["text"] == Dict("min_num" => 1) && counts["rich_text"] == Dict("max_num" => 1) && counts["image"] == Dict("min_num" => 1, "max_num" => 1)
        rich, img, txt = Dict("type" => "rich_text", "value" => "<p>Rich text</p>"), Dict("type" => "image", "value" => target.id), Dict("type" => "text", "value" => "Hello, World!")
        cleaned(T, body) = (i = get(objects(T); id = create(T; body = tojson(body)).id); clean(i.body.block, i.body))
        failure(T, body) = try; cleaned(T, body); nothing; catch e; error_json(e); end
        @test failure(BT.JSONMinMaxCountStreamModel, [rich]) == Dict("messages" => ["The minimum number of items is 2"])     # test_minimum_count
        @test length(cleaned(BT.JSONMinMaxCountStreamModel, [rich, txt])) == 2
        @test length(cleaned(BT.JSONMinMaxCountStreamModel, fill(rich, 5))) == 5                                          # test_maximum_count
        @test failure(BT.JSONMinMaxCountStreamModel, repeat([rich, txt], 3)) == Dict("messages" => ["The maximum number of items is 5"])
        errs = failure(BT.JSONBlockCountsStreamModel, [])["messages"]                                                      # test_block_counts_minimums
        @test "This field is required." in errs && "Text: The minimum number of items is 1" in errs && "Image: The minimum number of items is 1" in errs && length(errs) == 3
        @test failure(BT.JSONBlockCountsStreamModel, [txt]) == Dict("messages" => ["Image: The minimum number of items is 1"])
        @test length(cleaned(BT.JSONBlockCountsStreamModel, [txt, img])) == 2
        @test failure(BT.JSONBlockCountsStreamModel, [txt, img, rich, rich]) !== nothing                                   # test_block_counts_maximums
        @test failure(BT.JSONBlockCountsStreamModel, [txt, img, img]) == Dict("messages" => ["Image: The maximum number of items is 1"])
        @test length(cleaned(BT.JSONBlockCountsStreamModel, [txt, img, rich])) == 3
        # test_streamfield_count_argument_precedence: the field's options over the block's
        f = StreamField(StreamBlock([:heading => CharBlock()]; min_num = 1, max_num = 3); min_num = 2)
        @test block_option(stream_block(f), :min_num) == 2 && block_option(stream_block(f), :max_num) == 3
        # TestJSONStreamField: stored as JSON, what was created from JSON text equals what was created from values
        t1 = create(M; body = tojson([Dict("type" => "text", "value" => "foo")]))
        t2 = create(M; body = [("text", "foo")])
        @test get(objects(M); id = t1.id).body[1].value == get(objects(M); id = t2.id).body[1].value == "foo"
        @test Juango.serialize_object(get(objects(M); id = t1.id))["fields"]["body"][1]["value"] == "foo"
        # (dumpdata/loaddata: the stored form, read back)
        objs = Juango.deserialize(:json, Juango.serialize(:json, [get(objects(M); id = t1.id)]))
        @test objs[1].object.body isa StreamValue && objs[1].object.body[1].value == "foo"
    end
end

# --- test_rich_text.py --------------------------------------------------------------------------------------------

@testset "wagtail test_rich_text" begin
    cms_block() do
        # TestPageLinkHandler / TestExpandDbHtml
        @test expand_db_html("<a linktype=\"page\" id=\"$(page_at("/home/events/christmas/").id)\">foo</a>") == "<a href=\"/events/christmas/\">foo</a>"
        @test expand_db_html("<a linktype=\"page\" id=\"999999\">foo</a>") == "<a>foo</a>"            # test_expand_db_html_page_not_found
        @test expand_db_html("<a linktype=\"invalid\" id=\"1\">foo</a>") == "<a>foo</a>"              # (an unknown link type)
        @test expand_db_html("<a href=\"https://wagtail.org\">foo</a> <a href=\"mailto:a@b.c\">m</a> <a href=\"#x\">x</a> <a name=\"y\">y</a>") ==
              "<a href=\"https://wagtail.org\">foo</a> <a href=\"mailto:a@b.c\">m</a> <a href=\"#x\">x</a> <a name=\"y\">y</a>"
        @test expand_db_html("<p>x<embed embedtype=\"nope\" id=\"1\"/>y</p>") == "<p>xy</p>"          # (an unknown embed type: removed)
        # several links in one text: fetched together
        ids = [page_at(u).id for u in ("/home/events/christmas/", "/home/about-us/", "/home/events/")]
        html = join(["<a linktype=\"page\" id=\"$i\">$i</a>" for i in ids], " ")
        n = nq(() -> expand_db_html(html))
        @test expand_db_html(html) == "<a href=\"/events/christmas/\">$(ids[1])</a> <a href=\"/about-us/\">$(ids[2])</a> <a href=\"/events/\">$(ids[3])</a>"
        @test n == 4                                         # (the pages, then each of their 3 types: Wagtail's specific())
        # a handler of your own, given every tag's attributes at once
        register_embed_handler!("test", attrs -> ["<i>" * a["id"] * "</i>" for a in attrs])
        register_link_handler!("test", attrs -> ["<a href=\"/t/" * a["id"] * "\" data-alt=\"" * get(a, "alt", "") * "\">" for a in attrs])
        @test expand_db_html("<embed embedtype=\"test\" id=\"1\"/><embed embedtype=\"test\" id=\"2\"/>") == "<i>1</i><i>2</i>"
        @test expand_db_html("<a linktype=\"test\" id=\"7\" alt=\"&lt;b&gt;\">x</a>") == "<a href=\"/t/7\" data-alt=\"<b>\">x</a>"
        delete!(JuangoCMS.EMBED_HANDLERS, "test"); delete!(JuangoCMS.LINK_HANDLERS, "test")
        # TestRichTextValue
        rt = RichText("<p>To the <a linktype=\"page\" id=\"$(ids[3])\">events index</a>!</p>")
        @test Juango.__html__(rt) == "<p>To the <a href=\"/events/\">events index</a>!</p>" && !isempty(rt) && isempty(RichText(nothing))
        @test RichText("<p>x</p>") == RichText("<p>x</p>") && RichText("a") != RichText("b")
        # the richtext filter, RichTextField
        t = Juango.Template("{% load cms_tags %}{{ html|richtext }}|{{ rt }}|{{ nothing|richtext }}")
        @test rstr(Juango.render(t, Dict{String,Any}("html" => rt.source, "rt" => rt, "nothing" => nothing))) ==
              "<p>To the <a href=\"/events/\">events index</a>!</p>|<p>To the <a href=\"/events/\">events index</a>!</p>|"
        f = RichTextField(features = ["bold", "link"])
        @test f.kind === :text && JuangoCMS.RICHTEXT_FEATURES[f] == ["bold", "link"]
        @test text_for_indexing("<h2>Title</h2><p>One<br/>two &amp; three</p>") == "Title One two & three"
    end
end
