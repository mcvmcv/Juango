# Comparing two versions of an object (src/admin/compare.jl: Wagtail's wagtail.admin.compare) and the views comparing
# revisions (src/admin/history.jl), with Wagtail's own tests ported: wagtail/admin/tests/test_compare.py,
# wagtail/snippets/tests/test_compare_revisions_view.py and the comparing tests of
# wagtail/admin/tests/pages/test_revisions.py. Wagtail's test classes are the testsets, their test methods comments; a
# subclass's inherited tests are run again with its comparison. `functools.partial(compare.X, field)` is a closure
# `(a, b) -> X(field, a, b)`, and `comparison.val_a.all()` the comparison's `val_a` (already the objects). Left out, each
# noted where it would be: the tags of an unsaved object (TestTagsFieldComparison tags saved objects with a
# TaggableManager instead) and Wagtail's markup and static files.
# julia --project=test lib/JuangoCMS/test/cms_compare.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

# --- Wagtail's test models these tests need, that cms_setup.jl hasn't (wagtail/test/testapp/models.py) ------------------

module CmsCompareTests
using Juango, JuangoCMS
# (Wagtail's StreamPage: its image block an ImageChooserBlock, Wagtail's ExtendedImageChooserBlock's base)
@model struct CmpStreamPage <: Page
    body = StreamField([:text => CharBlock(), :rich_text => RichTextBlock(), :image => ImageChooserBlock(),
                        :product => StructBlock([:name => CharBlock(), :price => CharBlock()]), :raw_html => RawHTMLBlock(),
                        :books => StreamBlock([:title => CharBlock(), :author => CharBlock()]),
                        :title_list => ListBlock(CharBlock())])
    Meta(app_label = "cmstests", table = "cmstests_cmp_streampage")
end
# (Wagtail's EventPage's speakers, whose related_query_name ("speaker") isn't their accessor, and head counts, whose
# primary key isn't `id`)
@model struct CmpEventPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_cmp_eventpage")
end
@model struct CmpEventPageSpeaker <: Orderable
    page = ParentalKey(CmpEventPage; related_name = :speakers, related_query_name = :speaker, on_delete = :CASCADE)
    first_name = CharField(max_length = 255, blank = true, verbose_name = "Name")
    last_name = CharField(max_length = 255, blank = true, verbose_name = "Surname")
    Meta(app_label = "cmstests", table = "cmstests_cmp_eventpagespeaker")
end
@model struct CmpHeadCount
    custom_id = AutoField(primary_key = true)
    event_page = ParentalKey(CmpEventPage; on_delete = :CASCADE, related_name = :head_counts)
    head_count = IntegerField()
    Meta(app_label = "cmstests", table = "cmstests_cmp_headcount")
end
# (Wagtail's TaggedPage, its tags a TaggableManager: JuangoCMS has no ClusterTaggableManager)
@model struct CmpTaggedModel
    tags = TaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_cmp_taggedmodel")
end
# (Wagtail's SecretPage: a field only superusers see)
@model struct CmpSecretPage <: Page
    boring_data = TextField()
    secret_data = TextField()
    Meta(app_label = "cmstests", table = "cmstests_cmp_secretpage")
end
JuangoCMS.content_panels(::Type{CmpSecretPage}) =
    Panel[TitleFieldPanel(:title), FieldPanel(:boring_data), FieldPanel(:secret_data; permission = "superuser")]
# (Wagtail's FormClassAdditionalFieldPage: a panel of a field that isn't the model's, `code`, which its base_form_class adds)
@model struct CmpFormClassAdditionalFieldPage <: Page
    location = CharField(max_length = 255)
    body = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_cmp_formclassadditionalfieldpage")
end
JuangoCMS.content_panels(::Type{CmpFormClassAdditionalFieldPage}) =
    Panel[TitleFieldPanel(:title; classname = "title"), FieldPanel(:location), FieldPanel(:body), FieldPanel(:code)]
JuangoCMS.base_form_class(::Type{CmpFormClassAdditionalFieldPage}) = AdminFormClass(; name = "FormClassAdditionalFieldPageForm",
    extra_fields = [:code => CharField(max_length = 5, help_text = "Enter SMS authentication code")],
    clean = form -> isempty(something(get(form.cleaned_data, :code, ""), "")) && throw(ValidationError("Code is not valid")))
end # module CmsCompareTests
using .CmsCompareTests: CmpStreamPage, CmpEventPage, CmpEventPageSpeaker, CmpHeadCount, CmpTaggedModel, CmpSecretPage,
                        CmpFormClassAdditionalFieldPage

redirect_stdout(devnull) do
    ms = Any[CmpStreamPage, CmpEventPage, CmpEventPageSpeaker, CmpHeadCount, CmpTaggedModel, CmpSecretPage, CmpFormClassAdditionalFieldPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
append!(CMS_EXTRA_TYPES, Any[CmpStreamPage, CmpEventPage, CmpSecretPage, CmpFormClassAdditionalFieldPage])

"A comparison's HTML as a String (checking it's a SafeString)."
cmp_html(c) = (h = JuangoCMS.htmldiff(c); h isa SafeString ? h.s : error("htmldiff isn't a SafeString: $(typeof(h))"))
"A model's field by name (Wagtail's `_meta.get_field`), many-to-many ones included."
cmp_field(T, name) = JuangoCMS.comparison_field(T, name)
"A model's child relation by its accessor's name."
cmp_rel(T, name) = only(filter(r -> r.name === name, child_relations(T)))
"CmpStreamPage's body's stream block."
cmp_stream_block() = stream_block(cmp_field(CmpStreamPage, :body))
"A StreamFieldComparison of two CmpStreamPage bodies (`(type, value, id)` tuples)."
cmp_stream(ctor, a, b) = (f = cmp_field(CmpStreamPage, :body);
                          ctor(f, CmpStreamPage(; body = StreamValue(cmp_stream_block(), a)), CmpStreamPage(; body = StreamValue(cmp_stream_block(), b))))
"Comparisons of EventPageSpeaker's first and last names (Wagtail's partials of the field comparison)."
cmp_speaker_fcs(T = CT.EventPageSpeaker) = Any[(a, b) -> JuangoCMS.FieldComparison(cmp_field(T, :first_name), a, b),
                                                (a, b) -> JuangoCMS.FieldComparison(cmp_field(T, :last_name), a, b)]
"A test image (Wagtail's `image_model.objects.create(title=..., file=get_test_image_file())`)."
cmp_image(title) = create(Image; title = title,
                          file = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(640, 480, (255, 255, 255, 255)));
                                              content_type = "image/png"))
"A Wagtail TestCase without the page fixture: the cms app and its root collection."
cmp_block(f) = cms_block(; fixture = false) do
    Juango.add_root!(Collection; name = "Root")
    f()
end

# --- TestFieldComparison, TestTextFieldComparison, TestRichTextFieldComparison --------------------------------------------

"TestFieldComparison's tests, with a comparison class (its subclasses run them too, replacing some)."
function cmp_field_comparison_tests(ctor; has_changed = true, escapes = true)
    content = cmp_field(CT.SimplePage, :content)
    # test_hasnt_changed
    c = ctor(content, CT.SimplePage(; content = "Content"), CT.SimplePage(; content = "Content"))
    @test JuangoCMS.is_field(c)
    @test !JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Content"
    @test cmp_html(c) == "Content"
    @test JuangoCMS.htmldiff(c) isa SafeString
    @test !Juango.has_changed(c)
    if has_changed
        # test_has_changed
        c = ctor(content, CT.SimplePage(; content = "Original content"), CT.SimplePage(; content = "Modified content"))
        @test cmp_html(c) == """<span class="deletion">Original content</span><span class="addition">Modified content</span>"""
        @test Juango.has_changed(c)
    end
    if escapes
        # test_htmldiff_escapes_value
        c = ctor(content, CT.SimplePage(; content = "Original content"),
                 CT.SimplePage(; content = """<script type="text/javascript">doSomethingBad();</script>"""))
        @test cmp_html(c) == """<span class="deletion">Original content</span><span class="addition">&lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</span>"""
    end
end

@testset "TestFieldComparison" begin
    cmp_field_comparison_tests(JuangoCMS.FieldComparison)
end

@testset "TestTextFieldComparison" begin
    ctor = JuangoCMS.TextFieldComparison
    cmp_field_comparison_tests(ctor; has_changed = false)
    content = cmp_field(CT.SimplePage, :content)
    # test_has_changed (the HTML diff is of words instead of the whole value)
    c = ctor(content, CT.SimplePage(; content = "Original content"), CT.SimplePage(; content = "Modified content"))
    @test cmp_html(c) == """<span class="deletion">Original</span><span class="addition">Modified</span> content"""
    @test Juango.has_changed(c)
    # test_from_none_to_value_only_shows_addition
    c = ctor(content, CT.SimplePage(; content = nothing), CT.SimplePage(; content = "Added content"))
    @test cmp_html(c) == """<span class="addition">Added content</span>"""
    @test Juango.has_changed(c)
    # test_from_value_to_none_only_shows_deletion
    c = ctor(content, CT.SimplePage(; content = "Removed content"), CT.SimplePage(; content = nothing))
    @test cmp_html(c) == """<span class="deletion">Removed content</span>"""
    @test Juango.has_changed(c)
end

@testset "TestRichTextFieldComparison" begin
    ctor = JuangoCMS.RichTextFieldComparison
    cmp_field_comparison_tests(ctor; has_changed = false, escapes = false)
    content = cmp_field(CT.SimplePage, :content)
    # test_has_changed
    c = ctor(content, CT.SimplePage(; content = "Original content"), CT.SimplePage(; content = "Modified content"))
    @test cmp_html(c) == """<span class="deletion">Original</span><span class="addition">Modified</span> content"""
    @test Juango.has_changed(c)
    # test_has_changed_html (the HTML tags disregarded)
    c = ctor(content, CT.SimplePage(; content = "<b>Original</b> content"), CT.SimplePage(; content = "Modified <i>content</i>"))
    @test cmp_html(c) == """<span class="deletion">Original</span><span class="addition">Modified</span> content"""
    @test Juango.has_changed(c)
    # test_htmldiff_escapes_value (the tags stripped)
    c = ctor(content, CT.SimplePage(; content = "Original content"),
             CT.SimplePage(; content = """Do something good. <script type="text/javascript">doSomethingBad();</script>"""))
    @test cmp_html(c) == """<span class="deletion">Original content</span><span class="addition">Do something good.</span>"""
end

# --- TestStreamFieldComparison --------------------------------------------------------------------------------------------

@testset "TestStreamFieldComparison" begin
    ctor = JuangoCMS.StreamFieldComparison
    # test_hasnt_changed
    c = cmp_stream(ctor, [("text", "Content", "1")], [("text", "Content", "1")])
    @test JuangoCMS.is_field(c)
    @test !JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Body"
    @test cmp_html(c) == """<div class="comparison__child-object">Content</div>"""
    @test !Juango.has_changed(c)
    # test_has_changed
    c = cmp_stream(ctor, [("text", "Original content", "1")], [("text", "Modified content", "1")])
    @test cmp_html(c) == """<div class="comparison__child-object"><span class="deletion">Original</span><span class="addition">Modified</span> content</div>"""
    @test Juango.has_changed(c)
    # test_add_block
    c = cmp_stream(ctor, [("text", "Content", "1")], [("text", "Content", "1"), ("text", "New Content", "2")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Content</div>\n<div class=\"comparison__child-object addition\">New Content</div>"
    @test Juango.has_changed(c)
    # test_delete_block
    c = cmp_stream(ctor, [("text", "Content", "1"), ("text", "Content Foo", "2"), ("text", "Content Bar", "3")],
                   [("text", "Content", "1"), ("text", "Content Bar", "3")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Content</div>\n<div class=\"comparison__child-object deletion\">Content Foo</div>\n<div class=\"comparison__child-object\">Content Bar</div>"
    @test Juango.has_changed(c)
    # test_edit_block
    c = cmp_stream(ctor, [("text", "Content", "1"), ("text", "Content Foo", "2"), ("text", "Content Bar", "3")],
                   [("text", "Content", "1"), ("text", "Content Baz", "2"), ("text", "Content Bar", "3")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Content</div>\n<div class=\"comparison__child-object\">Content <span class=\"deletion\">Foo</span><span class=\"addition\">Baz</span></div>\n<div class=\"comparison__child-object\">Content Bar</div>"
    @test Juango.has_changed(c)
    # test_has_changed_richtext
    c = cmp_stream(ctor, [("rich_text", "<b>Original</b> content", "1")], [("rich_text", "Modified <i>content</i>", "1")])
    @test cmp_html(c) == """<div class="comparison__child-object"><span class="deletion">Original</span><span class="addition">Modified</span> content</div>"""
    @test Juango.has_changed(c)
    # test_htmldiff_escapes_value_on_change
    c = cmp_stream(ctor, [("text", "I <b>really</b> like original<i>ish</i> content", "1")],
                   [("text", """I <b>really</b> like evil code <script type="text/javascript">doSomethingBad();</script>""", "1")])
    @test cmp_html(c) == """<div class="comparison__child-object">I &lt;b&gt;really&lt;/b&gt; like <span class="deletion">original&lt;i&gt;ish&lt;/i&gt; content</span><span class="addition">evil code &lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</span></div>"""
    # test_htmldiff_escapes_value_on_addition
    c = cmp_stream(ctor, [("text", "Original <em>and unchanged</em> content", "1")],
                   [("text", "Original <em>and unchanged</em> content", "1"), ("text", """<script type="text/javascript">doSomethingBad();</script>""", "2")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Original &lt;em&gt;and unchanged&lt;/em&gt; content</div>\n<div class=\"comparison__child-object addition\">&lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</div>"
    # test_htmldiff_escapes_value_on_deletion
    c = cmp_stream(ctor, [("text", "Original <em>and unchanged</em> content", "1"), ("text", """<script type="text/javascript">doSomethingBad();</script>""", "2")],
                   [("text", "Original <em>and unchanged</em> content", "1")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Original &lt;em&gt;and unchanged&lt;/em&gt; content</div>\n<div class=\"comparison__child-object deletion\">&lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</div>"
    # test_htmldiff_richtext_strips_tags_on_change
    c = cmp_stream(ctor, [("rich_text", "I <b>really</b> like Wagtail &lt;3", "1")],
                   [("rich_text", """I <b>really</b> like evil code &gt;_&lt; <script type="text/javascript">doSomethingBad();</script>""", "1")])
    @test cmp_html(c) == """<div class="comparison__child-object">I really like <span class="deletion">Wagtail &lt;3</span><span class="addition">evil code &gt;_&lt;</span></div>"""
    # test_htmldiff_richtext_strips_tags_on_addition
    c = cmp_stream(ctor, [("rich_text", "Original <em>and unchanged</em> content", "1")],
                   [("rich_text", "Original <em>and unchanged</em> content", "1"),
                    ("rich_text", """I <b>really</b> like evil code &gt;_&lt; <script type="text/javascript">doSomethingBad();</script>""", "2")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Original and unchanged content</div>\n<div class=\"comparison__child-object addition\">I really like evil code &gt;_&lt;</div>"
    # test_htmldiff_richtext_strips_tags_on_deletion
    c = cmp_stream(ctor, [("rich_text", "Original <em>and unchanged</em> content", "1"),
                          ("rich_text", """I <b>really</b> like evil code &gt;_&lt; <script type="text/javascript">doSomethingBad();</script>""", "2")],
                   [("rich_text", "Original <em>and unchanged</em> content", "1")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Original and unchanged content</div>\n<div class=\"comparison__child-object deletion\">I really like evil code &gt;_&lt;</div>"
    # test_htmldiff_raw_html_escapes_value_on_change
    c = cmp_stream(ctor, [("raw_html", "Original<i>ish</i> content", "1")],
                   [("raw_html", """<script type="text/javascript">doSomethingBad();</script>""", "1")])
    @test cmp_html(c) == """<div class="comparison__child-object"><span class="deletion">Original&lt;i&gt;ish&lt;/i&gt; content</span><span class="addition">&lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</span></div>"""
    # test_htmldiff_raw_html_escapes_value_on_addition
    c = cmp_stream(ctor, [("raw_html", "Original <em>and unchanged</em> content", "1")],
                   [("raw_html", "Original <em>and unchanged</em> content", "1"), ("raw_html", """<script type="text/javascript">doSomethingBad();</script>""", "2")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Original &lt;em&gt;and unchanged&lt;/em&gt; content</div>\n<div class=\"comparison__child-object addition\">&lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</div>"
    # test_htmldiff_raw_html_escapes_value_on_deletion
    c = cmp_stream(ctor, [("raw_html", "Original <em>and unchanged</em> content", "1"), ("raw_html", """<script type="text/javascript">doSomethingBad();</script>""", "2")],
                   [("raw_html", "Original <em>and unchanged</em> content", "1")])
    @test cmp_html(c) == "<div class=\"comparison__child-object\">Original &lt;em&gt;and unchanged&lt;/em&gt; content</div>\n<div class=\"comparison__child-object deletion\">&lt;script type=&quot;text/javascript&quot;&gt;doSomethingBad();&lt;/script&gt;</div>"
    # test_compare_structblock
    c = cmp_stream(ctor, [("product", Dict("name" => "a packet of rolos", "price" => "75p"), "1")],
                   [("product", Dict("name" => "a packet of rolos", "price" => "85p"), "1")])
    @test assert_html_equal(cmp_html(c), """
        <div class="comparison__child-object"><dl>
            <dt>Name</dt>
            <dd>a packet of rolos</dd>
            <dt>Price</dt>
            <dd><span class="deletion">75p</span><span class="addition">85p</span></dd>
        </dl></div>
    """)
    @test Juango.has_changed(c)
    # test_compare_listblock
    block = child_block(cmp_stream_block(), "title_list")
    block_val = to_python(block, [Dict("type" => "item", "value" => "foo", "id" => "11111111-1111-1111-1111-111111111111"),
                                  Dict("type" => "item", "value" => "bar", "id" => "22222222-2222-2222-2222-222222222222")])
    block_val_2 = to_python(block, [Dict("type" => "item", "value" => "bard", "id" => "22222222-2222-2222-2222-222222222222"),
                                    Dict("type" => "item", "value" => "food", "id" => "11111111-1111-1111-1111-111111111111")])
    c = cmp_stream(ctor, [("title_list", block_val, "1")], [("title_list", block_val_2, "1")])
    @test assert_html_equal(cmp_html(c), """
        <div class="comparison__child-object">
            <div class="comparison__child-object">
                <span class="deletion">bar</span>
                <span class="addition">bard</span>
            </div>\n
            <div class="comparison__child-object">
                <span class="deletion">foo</span>
                <span class="addition">food</span>
            </div>
        </div>
    """)
    @test Juango.has_changed(c)
    # test_compare_listblock_old_format (items without ids, matched by position)
    no_diff = """
        <div class="comparison__child-object">
            <div class="comparison__child-object">foo</div>\n
            <div class="comparison__child-object">bar</div>
        </div>
    """
    edit_and_add_diff = """
        <div class="comparison__child-object">
            <div class="comparison__child-object">
                foo
            </div>\n
            <div class="comparison__child-object">
                <span class="deletion">bar</span>
                <span class="addition">bap</span>
            </div>\n
            <div class="comparison__child-object addition">baz</div>
        </div>
    """
    edit_and_add_diff_reversed = """
        <div class="comparison__child-object">
            <div class="comparison__child-object">
                <span class="deletion">foo</span>
                <span class="addition">fo</span>
            </div>\n
            <div class="comparison__child-object">bar</div>\n
            <div class="comparison__child-object deletion">baz</div>
        </div>
    """
    for (list_1, list_2, expected_diff) in ((["foo", "bar"], ["foo", "bar"], no_diff), (["foo", "bar"], ["foo", "bap", "baz"], edit_and_add_diff),
                                            (["foo", "bar", "baz"], ["fo", "bar"], edit_and_add_diff_reversed))
        c = cmp_stream(ctor, [("title_list", to_python(block, list_1), "1")], [("title_list", to_python(block, list_2), "1")])
        @test assert_html_equal(cmp_html(c), expected_diff)
        @test Juango.has_changed(c)
    end
    # test_compare_nested_streamblock_uses_comparison_class
    books = child_block(cmp_stream_block(), "books")
    c = cmp_stream(ctor, [("books", StreamValue(books, [("title", "The Old Man and the Sea", "10")]), "1")],
                   [("books", StreamValue(books, [("author", "Oscar Wilde", "11")]), "1")])
    @test assert_html_equal(cmp_html(c), """
        <div class="comparison__child-object">
            <div class="comparison__child-object addition">Oscar Wilde</div>\n
            <div class="comparison__child-object deletion">The Old Man and the Sea</div>
        </div>
    """)
    @test Juango.has_changed(c)
    # test_compare_imagechooserblock
    cmp_block() do
        test_image_1 = cmp_image("Test image 1")
        test_image_2 = cmp_image("Test image 2")
        c = cmp_stream(ctor, [("image", test_image_1, "1")], [("image", test_image_2, "1")])
        result = cmp_html(c)
        @test occursin("""<div class="preview-image deletion">""", result)
        @test occursin("""alt="Test image 1\"""", result)
        @test occursin("""<div class="preview-image addition">""", result)
        @test occursin("""alt="Test image 2\"""", result)
        @test Juango.has_changed(c)
    end
end

@testset "TestStreamBlockComparison" begin
    # test_streamblock_comparison_htmlvalue
    stream_block_ = child_block(cmp_stream_block(), "books")
    stream_value = StreamValue(stream_block_, [("title", "Test Title", "1"), ("author", "Test Author", "2")])
    c = JuangoCMS.StreamBlockComparison(stream_block_, true, true, stream_value, stream_value)
    result = JuangoCMS.htmlvalue(c, stream_value)
    @test result isa SafeString
    @test occursin("<dl>", result.s)
    @test occursin("</dl>", result.s)
    @test occursin("<dt>Title</dt>", result.s)
    @test occursin("<dt>Author</dt>", result.s)
    @test occursin("<dd>Test Title</dd>", result.s)
    @test occursin("<dd>Test Author</dd>", result.s)
end

# --- TestChoiceFieldComparison ----------------------------------------------------------------------------------------------

@testset "TestChoiceFieldComparison" begin
    ctor = JuangoCMS.ChoiceFieldComparison
    audience = cmp_field(CT.EventPage, :audience)
    # test_hasnt_changed
    c = ctor(audience, CT.EventPage(; audience = "public"), CT.EventPage(; audience = "public"))
    @test JuangoCMS.is_field(c)
    @test !JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Audience"
    @test cmp_html(c) == "Public"
    @test !Juango.has_changed(c)
    # test_has_changed
    c = ctor(audience, CT.EventPage(; audience = "public"), CT.EventPage(; audience = "private"))
    @test cmp_html(c) == """<span class="deletion">Public</span><span class="addition">Private</span>"""
    @test Juango.has_changed(c)
    # test_from_none_to_value_only_shows_addition
    c = ctor(audience, CT.EventPage(; audience = nothing), CT.EventPage(; audience = "private"))
    @test cmp_html(c) == """<span class="addition">Private</span>"""
    @test Juango.has_changed(c)
    # test_from_value_to_none_only_shows_deletion
    c = ctor(audience, CT.EventPage(; audience = "public"), CT.EventPage(; audience = nothing))
    @test cmp_html(c) == """<span class="deletion">Public</span>"""
    @test Juango.has_changed(c)
end

# --- TestTagsFieldComparison ------------------------------------------------------------------------------------------------

@testset "TestTagsFieldComparison" begin
    # (Wagtail tags unsaved TaggedPages with a ClusterTaggableManager; JuangoCMS has none, so these are saved objects
    # with a TaggableManager)
    cmp_block() do
        ctor = JuangoCMS.TagsFieldComparison
        tags = cmp_field(CmpTaggedModel, :tags)
        # test_hasnt_changed
        a = create(CmpTaggedModel)
        add_tags!(a, "wagtail"); add_tags!(a, "bird")
        b = create(CmpTaggedModel)
        add_tags!(b, "wagtail"); add_tags!(b, "bird")
        c = ctor(tags, a, b)
        @test JuangoCMS.is_field(c)
        @test !JuangoCMS.is_child_relation(c)
        @test JuangoCMS.field_label(c) == "Tags"
        @test cmp_html(c) == "wagtail, bird"
        @test !Juango.has_changed(c)
        # test_has_changed
        a = create(CmpTaggedModel)
        add_tags!(a, "wagtail"); add_tags!(a, "bird")
        b = create(CmpTaggedModel)
        add_tags!(b, "wagtail"); add_tags!(b, "motacilla")
        c = ctor(tags, a, b)
        @test cmp_html(c) == """wagtail, <span class="deletion">bird</span>, <span class="addition">motacilla</span>"""
        @test Juango.has_changed(c)
    end
end

# --- TestM2MFieldComparison -------------------------------------------------------------------------------------------------

@testset "TestM2MFieldComparison" begin
    cms_block() do
        ctor = JuangoCMS.M2MFieldComparison
        # setUp
        meetings_category = create(CT.EventCategory; name = "Meetings")
        parties_category = create(CT.EventCategory; name = "Parties")
        holidays_category = create(CT.EventCategory; name = "Holidays")
        categories = cmp_field(CT.EventPage, :categories)
        # test_hasnt_changed
        christmas_event = spage("/home/events/christmas/")
        saint_patrick_event = spage("/home/events/saint-patrick/")
        christmas_event.categories = [meetings_category, parties_category]
        saint_patrick_event.categories = [meetings_category, parties_category]
        c = ctor(categories, christmas_event, saint_patrick_event)
        @test JuangoCMS.is_field(c)
        @test !JuangoCMS.is_child_relation(c)
        @test JuangoCMS.field_label(c) == "Categories"
        @test !Juango.has_changed(c)
        @test cmp_html(c) == "Meetings, Parties"
        # test_has_changed
        christmas_event = spage("/home/events/christmas/")
        saint_patrick_event = spage("/home/events/saint-patrick/")
        christmas_event.categories = [meetings_category, parties_category]
        saint_patrick_event.categories = [meetings_category, holidays_category]
        c = ctor(categories, christmas_event, saint_patrick_event)
        @test Juango.has_changed(c)
        @test cmp_html(c) == """Meetings, <span class="deletion">Parties</span>, <span class="addition">Holidays</span>"""
    end
end

# --- TestForeignObjectComparison, TestForeignObjectComparisonWithCustomPK -----------------------------------------------------

@testset "TestForeignObjectComparison" begin
    cmp_block() do
        ctor = JuangoCMS.ForeignObjectComparison
        test_image_1 = cmp_image("Test image 1")
        test_image_2 = cmp_image("Test image 2")
        feed_image = cmp_field(CT.EventPage, :feed_image)
        # test_hasnt_changed
        c = ctor(feed_image, CT.EventPage(; feed_image = test_image_1), CT.EventPage(; feed_image = test_image_1))
        @test JuangoCMS.is_field(c)
        @test !JuangoCMS.is_child_relation(c)
        @test JuangoCMS.field_label(c) == "Feed image"
        @test cmp_html(c) == "Test image 1"
        @test !Juango.has_changed(c)
        # test_has_changed
        c = ctor(feed_image, CT.EventPage(; feed_image = test_image_1), CT.EventPage(; feed_image = test_image_2))
        @test cmp_html(c) == """<span class="deletion">Test image 1</span><span class="addition">Test image 2</span>"""
        @test Juango.has_changed(c)
    end
end

@testset "TestForeignObjectComparisonWithCustomPK" begin
    sn_block() do
        ctor = JuangoCMS.ForeignObjectComparison
        ad1 = create(ST.AdvertWithCustomPrimaryKey; advert_id = "ad1", text = "Advert 1")
        ad2 = create(ST.AdvertWithCustomPrimaryKey; advert_id = "ad2", text = "Advert 2")
        test_obj_1 = create(ST.SnippetChooserModelWithCustomPrimaryKey; advertwithcustomprimarykey = ad1)
        test_obj_2 = create(ST.SnippetChooserModelWithCustomPrimaryKey; advertwithcustomprimarykey = ad2)
        field = cmp_field(ST.SnippetChooserModelWithCustomPrimaryKey, :advertwithcustomprimarykey)
        # test_hasnt_changed
        c = ctor(field, test_obj_1, test_obj_1)
        @test JuangoCMS.is_field(c)
        @test !JuangoCMS.is_child_relation(c)
        @test JuangoCMS.field_label(c) == "Advertwithcustomprimarykey"
        @test cmp_html(c) == "Advert 1"
        @test !Juango.has_changed(c)
        # test_has_changed
        c = ctor(field, test_obj_1, test_obj_2)
        @test cmp_html(c) == """<span class="deletion">Advert 1</span><span class="addition">Advert 2</span>"""
        @test Juango.has_changed(c)
    end
end

# --- TestChildRelationComparison ----------------------------------------------------------------------------------------------

@testset "TestChildRelationComparison" begin
    ctor = JuangoCMS.ChildRelationComparison
    speaker = cmp_rel(CmpEventPage, :speakers)
    fcs = cmp_speaker_fcs(CmpEventPageSpeaker)
    # test_hasnt_changed (neither speaker has an id: they're matched by their fields)
    event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(event_page.speakers, CmpEventPageSpeaker(; first_name = "Father", last_name = "Christmas"))
    modified_event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(modified_event_page.speakers, CmpEventPageSpeaker(; first_name = "Father", last_name = "Christmas"))
    c = ctor(speaker, fcs, event_page, modified_event_page)
    @test !JuangoCMS.is_field(c)
    @test JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Speaker"
    @test !Juango.has_changed(c)
    map_forwards, map_backwards, added, deleted = JuangoCMS.get_mapping(c, c.val_a, c.val_b)
    @test map_forwards == Dict(0 => 0)
    @test map_backwards == Dict(0 => 0)
    @test added == []
    @test deleted == []

    # test_has_changed (Father Christmas renamed Santa Claus, and Father Ted added: Father Christmas is mapped to Father
    # Ted, the most alike, and Santa Claus is new)
    event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(event_page.speakers, CmpEventPageSpeaker(; first_name = "Father", last_name = "Christmas", sort_order = 0))
    modified_event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(modified_event_page.speakers, CmpEventPageSpeaker(; first_name = "Santa", last_name = "Claus", sort_order = 0))
    add!(modified_event_page.speakers, CmpEventPageSpeaker(; first_name = "Father", last_name = "Ted", sort_order = 1))
    c = ctor(speaker, fcs, event_page, modified_event_page)
    @test !JuangoCMS.is_field(c)
    @test JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Speaker"
    @test Juango.has_changed(c)
    map_forwards, map_backwards, added, deleted = JuangoCMS.get_mapping(c, c.val_a, c.val_b)
    @test map_forwards == Dict(0 => 1)              # Map Father Christmas to Father Ted
    @test map_backwards == Dict(1 => 0)             # Map Father Ted to Father Christmas
    @test added == [0]                              # Add Santa Claus
    @test deleted == []

    # test_has_changed_with_same_id (Father Christmas renamed Santa Claus, keeping the id: the same object)
    event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(event_page.speakers, CmpEventPageSpeaker(; id = 1, first_name = "Father", last_name = "Christmas", sort_order = 0))
    modified_event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(modified_event_page.speakers, CmpEventPageSpeaker(; id = 1, first_name = "Santa", last_name = "Claus", sort_order = 0))
    add!(modified_event_page.speakers, CmpEventPageSpeaker(; first_name = "Father", last_name = "Ted", sort_order = 1))
    c = ctor(speaker, fcs, event_page, modified_event_page)
    @test !JuangoCMS.is_field(c)
    @test JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Speaker"
    @test Juango.has_changed(c)
    map_forwards, map_backwards, added, deleted = JuangoCMS.get_mapping(c, c.val_a, c.val_b)
    @test map_forwards == Dict(0 => 0)              # Map Father Christmas to Santa Claus
    @test map_backwards == Dict(0 => 0)             # Map Santa Claus to Father Christmas
    @test added == [1]                              # Add Father Ted
    @test deleted == []

    # test_hasnt_changed_with_different_id (the same fields but different ids: separate objects)
    event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(event_page.speakers, CmpEventPageSpeaker(; id = 1, first_name = "Father", last_name = "Christmas"))
    modified_event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(modified_event_page.speakers, CmpEventPageSpeaker(; id = 2, first_name = "Father", last_name = "Christmas"))
    c = ctor(speaker, fcs, event_page, modified_event_page)
    @test !JuangoCMS.is_field(c)
    @test JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Speaker"
    @test Juango.has_changed(c)
    map_forwards, map_backwards, added, deleted = JuangoCMS.get_mapping(c, c.val_a, c.val_b)
    @test map_forwards == Dict()
    @test map_backwards == Dict()
    @test added == [0]                              # Add new Father Christmas
    @test deleted == [0]                            # Delete old Father Christmas

    # test_panel_label_as_field_label
    event_page = CmpEventPage(; title = "Event page", slug = "event")
    add!(event_page.speakers, CmpEventPageSpeaker(; first_name = "Father"))
    c = ctor(speaker, fcs[1:1], event_page, event_page; label = "Speakers")
    @test JuangoCMS.field_label(c) == "Speakers"
end

# --- TestChildObjectComparison ------------------------------------------------------------------------------------------------

@testset "TestChildObjectComparison" begin
    ctor = JuangoCMS.ChildObjectComparison
    fcs = cmp_speaker_fcs()
    # test_same_object
    c = ctor(CT.EventPageSpeaker, fcs, CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas"),
             CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas"))
    @test !JuangoCMS.is_addition(c)
    @test !JuangoCMS.is_deletion(c)
    @test !Juango.has_changed(c)
    @test JuangoCMS.get_position_change(c) == 0
    @test JuangoCMS.get_num_differences(c) == 0
    # test_different_object
    c = ctor(CT.EventPageSpeaker, fcs, CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas"),
             CT.EventPageSpeaker(; first_name = "Santa", last_name = "Claus"))
    @test !JuangoCMS.is_addition(c)
    @test !JuangoCMS.is_deletion(c)
    @test Juango.has_changed(c)
    @test JuangoCMS.get_position_change(c) == 0
    @test JuangoCMS.get_num_differences(c) == 2
    # test_moved_object
    c = ctor(CT.EventPageSpeaker, fcs, CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas", sort_order = 1),
             CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas", sort_order = 5))
    @test !JuangoCMS.is_addition(c)
    @test !JuangoCMS.is_deletion(c)
    @test !Juango.has_changed(c)
    @test JuangoCMS.get_position_change(c) == 4
    @test JuangoCMS.get_num_differences(c) == 0
    # test_addition
    c = ctor(CT.EventPageSpeaker, fcs, nothing, CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas"))
    @test JuangoCMS.is_addition(c)
    @test !JuangoCMS.is_deletion(c)
    @test !Juango.has_changed(c)
    @test JuangoCMS.get_position_change(c) === nothing
    @test JuangoCMS.get_num_differences(c) == 0
    # test_deletion
    c = ctor(CT.EventPageSpeaker, fcs, CT.EventPageSpeaker(; first_name = "Father", last_name = "Christmas"), nothing)
    @test !JuangoCMS.is_addition(c)
    @test JuangoCMS.is_deletion(c)
    @test !Juango.has_changed(c)
    @test JuangoCMS.get_position_change(c) === nothing
    @test JuangoCMS.get_num_differences(c) == 0
end

# --- TestChildRelationComparisonUsingPK -----------------------------------------------------------------------------------------

@testset "TestChildRelationComparisonUsingPK" begin
    ctor = JuangoCMS.ChildRelationComparison
    head_counts = cmp_rel(CmpEventPage, :head_counts)
    fcs = Any[(a, b) -> JuangoCMS.FieldComparison(cmp_field(CmpHeadCount, :head_count), a, b)]
    # test_has_changed_with_same_id (the head count changed, its primary key kept: the same object)
    event_page = CmpEventPage(; title = "Semi Finals", slug = "semi-finals-2018")
    add!(event_page.head_counts, CmpHeadCount(; custom_id = 1, head_count = 22))
    modified_event_page = CmpEventPage(; title = "Semi Finals", slug = "semi-finals-2018")
    add!(modified_event_page.head_counts, CmpHeadCount(; custom_id = 1, head_count = 23))
    add!(modified_event_page.head_counts, CmpHeadCount(; head_count = 25))
    c = ctor(head_counts, fcs, event_page, modified_event_page)
    @test !JuangoCMS.is_field(c)
    @test JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Head counts"
    @test Juango.has_changed(c)
    map_forwards, map_backwards, added, deleted = JuangoCMS.get_mapping(c, c.val_a, c.val_b)
    @test map_forwards == Dict(0 => 0)              # map head count 22 to 23
    @test map_backwards == Dict(0 => 0)             # map head count 23 to 22
    @test added == [1]                              # add second head count
    @test deleted == []

    # test_hasnt_changed_with_different_id (the same fields but different primary keys: separate objects)
    event_page = CmpEventPage(; title = "Finals", slug = "finals-event-abc")
    add!(event_page.head_counts, CmpHeadCount(; custom_id = 1, head_count = 220))
    modified_event_page = CmpEventPage(; title = "Finals", slug = "finals-event-abc")
    add!(modified_event_page.head_counts, CmpHeadCount(; custom_id = 2, head_count = 220))
    c = ctor(head_counts, fcs, event_page, modified_event_page)
    @test !JuangoCMS.is_field(c)
    @test JuangoCMS.is_child_relation(c)
    @test JuangoCMS.field_label(c) == "Head counts"
    @test Juango.has_changed(c)
    map_forwards, map_backwards, added, deleted = JuangoCMS.get_mapping(c, c.val_a, c.val_b)
    @test map_forwards == Dict()
    @test map_backwards == Dict()
    @test added == [0]                              # Add new head count
    @test deleted == [0]                            # Delete old head count
end

# --- wagtail/snippets/tests/test_compare_revisions_view.py -----------------------------------------------------------------------

"A time of Wagtail's tests (`make_aware(datetime(...))`)."
cmp_aware(t) = Juango.settings.USE_TZ ? Juango.make_aware(t) : t
"A revision's creation time set (Wagtail's `revision.created_at = ...; revision.save()`)."
cmp_created_at!(rev, t) = (rev.created_at = cmp_aware(t); save!(rev); rev)

@testset "TestCompareRevisions (snippets)" begin
    sn_block() do
        snippet = create(ST.RevisableModel; text = "Initial revision")
        initial_revision = cmp_created_at!(save_revision!(snippet), DateTime(2022, 5, 10))
        snippet.text = "First edit"
        save!(snippet)
        edit_revision = cmp_created_at!(save_revision!(snippet), DateTime(2022, 5, 11))
        snippet.text = "Final revision"
        save!(snippet)
        final_revision = cmp_created_at!(save_revision!(snippet), DateTime(2022, 5, 12))
        c, _ = sn_login()
        compare(a, b) = get(c, sn_url(ST.RevisableModel, "revisions_compare", snippet; revision_id_a = string(a), revision_id_b = string(b)))
        # test_compare_revisions
        r = compare(initial_revision.id, edit_revision.id)
        @test r.status == 200
        @test assert_contains(r, """<span class="deletion">Initial revision</span><span class="addition">First edit</span>"""; html = true)
        index_url = sn_url(ST.RevisableModel, "list")
        edit_url = sn_url(ST.RevisableModel, "edit", snippet)
        history_url = sn_url(ST.RevisableModel, "history", snippet)
        # (Wagtail's RevisableModel has a menu item of its viewset group's, so no "Snippets" item: JuangoCMS has no groups)
        @test [(b["url"], b["title"], get(b, "sublabel", nothing)) for b in r.context["breadcrumbs"]][end-3:end] == [
            (index_url, "Revisable models", nothing), (edit_url, string(snippet), nothing), (history_url, "History", nothing),
            ("", "Compare", string(snippet))]
        @test occursin("<a class=\"button button-small\" href=\"$edit_url\">Edit</a>", sn_html(r))
        # test_compare_revisions_earliest
        r = compare("earliest", edit_revision.id)
        @test r.status == 200
        @test assert_contains(r, """<span class="deletion">Initial revision</span><span class="addition">First edit</span>"""; html = true)
        # test_compare_revisions_latest
        r = compare(edit_revision.id, "latest")
        @test r.status == 200
        @test assert_contains(r, """<span class="deletion">First edit</span><span class="addition">Final revision</span>"""; html = true)
        # test_compare_revisions_live (the live version changed, bypassing revisions)
        snippet.text = "Live edited"
        save!(snippet; update_fields = [:text])
        r = compare(final_revision.id, "live")
        @test r.status == 200
        @test assert_contains(r, """<span class="deletion">Final revision</span><span class="addition">Live edited</span>"""; html = true)
    end
end

@testset "TestCompareRevisionsWithPerUserPanels (snippets)" begin
    sn_block() do
        snippet = create(ST.RevisableChildModel; text = "Foo bar", secret_text = "Secret text")
        old_revision = save_revision!(snippet)
        snippet.text = "Foo baz"
        snippet.secret_text = "Secret unseen note"
        new_revision = save_revision!(snippet)
        compare_url = sn_url(ST.RevisableChildModel, "revisions_compare", snippet; revision_id_a = string(old_revision.id),
                             revision_id_b = string(new_revision.id))
        # test_comparison_as_superuser
        c, _ = sn_login()
        r = get(c, compare_url)
        @test r.status == 200
        @test assert_contains(r, """Foo <span class="deletion">bar</span><span class="addition">baz</span>"""; html = true)
        @test assert_contains(r, """Secret <span class="deletion">text</span><span class="addition">unseen note</span>"""; html = true)
        # test_comparison_as_ordinary_user
        user = cms_user("cmstest-editor"; access_admin = true)
        Juango.add!(user.user_permissions, sn_perm(ST.RevisableChildModel, "change_revisablechildmodel"))
        c = Client()
        force_login!(c, reload_user(user))
        r = get(c, compare_url)
        @test r.status == 200
        @test assert_contains(r, """Foo <span class="deletion">bar</span><span class="addition">baz</span>"""; html = true)
        @test !occursin("unseen note", sn_html(r))
    end
end

# --- wagtail/admin/tests/pages/test_revisions.py: comparing a page's revisions -----------------------------------------------------

# (TestStreamRevisions.test_revert_revision: the StreamField's telepath media; JuangoCMS's editor has no telepath)

@testset "TestCompareRevisions (pages)" begin
    cms_block() do
        christmas_event = spage("/home/events/christmas/")
        christmas_event.title = "Last Christmas"
        christmas_event.date_from = Date(2013, 12, 25)
        christmas_event.body = "<p>Last Christmas I gave you my heart, but the very next day you gave it away</p>"
        last_christmas_revision = cmp_created_at!(save_revision!(christmas_event), DateTime(2013, 12, 25))
        christmas_event.title = "This Christmas"
        christmas_event.date_from = Date(2014, 12, 25)
        christmas_event.body = "<p>This year, to save me from tears, I'll give it to someone special</p>"
        this_christmas_revision = cmp_created_at!(save_revision!(christmas_event), DateTime(2014, 12, 25))
        c = Client()
        cms_login(c)
        compare(a, b; client = c, page = christmas_event) =
            get(client, reverse_url("cmsadmin:revisions_compare"; page_id = page.id, revision_id_a = string(a), revision_id_b = string(b)))
        body_diff = """<span class="deletion">Last Christmas I gave you my heart, but the very next day you gave it away</span><span class="addition">This year, to save me from tears, I&#39;ll give it to someone special</span>"""
        # test_compare_revisions
        r = compare(last_christmas_revision.id, this_christmas_revision.id)
        @test r.status == 200
        @test assert_contains(r, body_diff; html = true)
        history_url = reverse_url("cmsadmin:history"; page_id = christmas_event.id)
        crumbs = r.context["breadcrumbs"]
        @test [b["title"] for b in crumbs[1:end-2]] ==
              [JuangoCMS.admin_display_title(p) for p in ancestor_of(objects(Page), christmas_event; inclusive = true)]
        @test [(b["url"], b["title"], get(b, "sublabel", nothing)) for b in crumbs[end-1:end]] ==
              [(history_url, "History", nothing), ("", "Compare", "This Christmas")]
        edit_url = reverse_url("cmsadmin:edit"; page_id = christmas_event.id)
        @test occursin("<a class=\"button button-small\" href=\"$edit_url\">Edit</a>", text(r))
        # test_compare_revisions_earliest
        r = compare("earliest", this_christmas_revision.id)
        @test r.status == 200
        @test assert_contains(r, body_diff; html = true)
        # test_compare_revisions_latest
        r = compare(last_christmas_revision.id, "latest")
        @test r.status == 200
        @test assert_contains(r, body_diff; html = true)
        # test_compare_revisions_live (the live version changed, bypassing revisions)
        christmas_event.body = "<p>This year, to save me from tears, I'll just feed it to the dog</p>"
        save!(christmas_event; update_fields = [:body])
        r = compare(last_christmas_revision.id, "live")
        @test r.status == 200
        @test assert_contains(r, """<span class="deletion">Last Christmas I gave you my heart, but the very next day you gave it away</span><span class="addition">This year, to save me from tears, I&#39;ll just feed it to the dog</span>"""; html = true)
        # test_compare_revisions_requires_edit_permission_for_access (a user with permission for just the one page)
        reviewer = cms_user("cmstest-other")
        reviewers = create(Juango.Group; name = "cmstest Reviewers")
        Juango.add!(reviewers.permissions, get(objects(Juango.Permission); codename = "access_admin"))
        Juango.add!(reviewer.groups, reviewers)
        create(GroupPagePermission; group = reviewers, page = christmas_event,
               permission = get(objects(Juango.Permission); content_type = get_for_model(Page), codename = "change_page"))
        rc = Client()
        force_login!(rc, reload_user(reviewer))
        r = compare(last_christmas_revision.id, "live"; client = rc)
        @test r.status == 200
        inaccessible_event = spage("/home/events/someone-elses-event/")              # (an event the user can't edit)
        inaccessible_revision = save_revision!(inaccessible_event)
        r = compare(inaccessible_revision.id, "live"; client = rc, page = inaccessible_event)
        @test r.status == 302
        @test "Sorry, you do not have permission to access this area." in cms_messages(rc, r)
    end
end

@testset "TestCompareRevisionsWithPerUserEditHandlers (pages)" begin
    cms_block() do
        home = page_at("/home/")
        secret_page = add_child!(home, CmpSecretPage(; title = "Secret page", boring_data = "InnocentCorp is the leading supplier of door hinges",
                                                      secret_data = "for flying saucers"))
        old_revision = save_revision!(secret_page)
        secret_page.boring_data = "InnocentCorp is the leading supplier of rubber sprockets"
        secret_page.secret_data = "for fake moon landings"
        new_revision = save_revision!(secret_page)
        compare_url = reverse_url("cmsadmin:revisions_compare"; page_id = secret_page.id, revision_id_a = string(old_revision.id),
                                  revision_id_b = string(new_revision.id))
        # test_comparison_as_superuser
        c = Client()
        cms_login(c)
        r = get(c, compare_url)
        @test r.status == 200
        @test assert_contains(r, """InnocentCorp is the leading supplier of <span class="deletion">door hinges</span><span class="addition">rubber sprockets</span>"""; html = true)
        @test assert_contains(r, """for <span class="deletion">flying saucers</span><span class="addition">fake moon landings</span>"""; html = true)
        # test_comparison_as_ordinary_user
        c = Client()
        force_login!(c, cms_user("cmstest-editor"; groups = ["Site-wide editors"]))
        r = get(c, compare_url)
        @test r.status == 200
        @test assert_contains(r, """InnocentCorp is the leading supplier of <span class="deletion">door hinges</span><span class="addition">rubber sprockets</span>"""; html = true)
        @test !occursin("moon landings", text(r))
    end
end

@testset "TestCompareRevisionsWithNonModelField (pages)" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        test_page = add_child!(root_page, CmpFormClassAdditionalFieldPage(; title = "A Statement", slug = "a-statement",
                                                                         location = "Early Morning Cafe, Mainland, NZ", body = "<p>hello</p>"))
        test_page.title = "Statement"
        test_page.location = "Victory Monument, Bangkok"
        test_page.body = "<p>I would like very much to go into the forrest.</p>"
        test_page_revision = cmp_created_at!(save_revision!(test_page), DateTime(2017, 10, 15))
        test_page.title = "True Statement"
        test_page.location = "Victory Monument, Bangkok"
        test_page.body = "<p>I would like very much to go into the forest.</p>"
        test_page_revision_new = cmp_created_at!(save_revision!(test_page), DateTime(2017, 10, 16))
        c = Client()
        cms_login(c)
        # test_base_form_class_used (the field the form class adds is in the form)
        r = get(c, reverse_url("cmsadmin:add"; app = "cmstests", model = "cmpformclassadditionalfieldpage", parent_page_id = test_page.id))
        m = match(r"<input[^>]*name=\"code\"[^>]*>", text(r))
        @test m !== nothing && all(a -> occursin(a, m.match), ("type=\"text\"", "id=\"id_code\"", "maxlength=\"5\"", "required"))
        # test_compare_revisions (the field that isn't the model's isn't compared)
        r = get(c, reverse_url("cmsadmin:revisions_compare"; page_id = test_page.id, revision_id_a = string(test_page_revision.id),
                               revision_id_b = string(test_page_revision_new.id)))
        @test occursin("""<span class="deletion">forrest.</span><span class="addition">forest.</span>""", text(r))
        @test !occursin("Code:", text(r))
    end
end
