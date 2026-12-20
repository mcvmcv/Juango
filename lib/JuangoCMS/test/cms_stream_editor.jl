# The StreamField editor (#552): the block picker (groups, icons, descriptions, previews), inserting and duplicating
# blocks, collapsing them (with their summaries and `label_format`), a StructBlock's `form_layout` (BlockGroup, settings),
# `form_template` and `form_attrs`. Ported from wagtail/admin/tests/test_block_preview.py (TestStreamFieldBlockPreviewView)
# and wagtail/tests/test_blocks.py (TestBlockGroup, TestStructBlock's form layout and form template tests, TestStreamBlock's
# group tests). The telepath adapters' arguments are tested as the server-rendered forms that stand for them here; the
# script is tested in a browser (cms_browser.jl). Left out: a callable `default` (JuangoCMS's defaults aren't called) and
# Wagtail's "None" for a block with no preview value (nothing renders as "").
# julia --project=test lib/JuangoCMS/test/cms_stream_editor.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsStreamEditorTests
using Juango, JuangoCMS
"A block of its own (Wagtail's blocks.Block subclasses in the preview tests), with options."
struct SePlainBlock <: Block
    meta::BlockMeta
end
SePlainBlock(; kw...) = SePlainBlock(BlockMeta(kw))
"Its preview value from a method (PreviewValueViaMethod)."
struct SeValueMethodBlock <: Block
    meta::BlockMeta
end
JuangoCMS.block_preview_value(::SeValueMethodBlock) = "Hello, world!"
"Its preview template from a method (PreviewTemplateViaMethod)."
struct SeTemplateMethodBlock <: Block
    meta::BlockMeta
end
JuangoCMS.block_preview_template(::SeTemplateMethodBlock, value, ctx) = "tests/custom_block_preview.html"
"Its preview context from a method (CustomPreviewContextBlock): what it was given, kept for the test."
struct SeContextBlock <: Block
    meta::BlockMeta
end
const SE_SEEN = Ref{Any}(nothing)
function JuangoCMS.block_preview_context(b::SeContextBlock, value, ctx)
    SE_SEEN[] = (b, value, copy(ctx))
    merge(ctx, Dict{String,Any}("extra" => "Added by get_preview_context", "page_title" => "Custom title"))
end
"StaticImagePreviewBlock."
struct SeStaticImageBlock <: Block
    meta::BlockMeta
end
JuangoCMS.block_preview_context(::SeStaticImageBlock, value, ctx) =
    merge(ctx, Dict{String,Any}("image_path" => "block_previews/preview.jpg", "image_description" => "A preview of the block"))

const SE_LINK = StructBlock([:title => CharBlock(), :link => URLBlock(), :open_in_new_tab => BooleanBlock(required = false, default = false)];
                            form_layout = BlockGroup([:link, :title]; settings = [:open_in_new_tab]))
@model struct SeStreamPage <: Page
    body = StreamField([
        :heading => CharBlock(icon = "title", description = "A section heading", group = "Text"),
        :paragraph => RichTextBlock(icon = "pilcrow", group = "Text"),
        :link => SE_LINK,
        :person => StructBlock([:first_name => CharBlock(), :surname => CharBlock(),
                                :photo => ImageChooserBlock(required = false)];
                               label_format = "{surname}, {first_name}", form_attrs = Dict("data-controller" => "person-block"),
                               form_layout = BlockGroup([BlockGroup([:first_name, :surname]; heading = "Name", icon = "user",
                                                                    help_text = "As on the passport", classname = "collapsed",
                                                                    label_format = "{first_name}")],
                                                        settings = [:photo]), group = "People", icon = "user"),
        :quote => BlockQuoteBlock(group = "Text", preview_template = "tests/custom_block_preview.html", preview_value = "Hmm"),
        :tags => ListBlock(CharBlock(); collapsed = true),
    ]; blank = true, collapsed = false)
    Meta(app_label = "cmstests", table = "cmstests_sestreampage")
end
JuangoCMS.content_panels(::Type{SeStreamPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:body)]
end # module CmsStreamEditorTests
const SE = CmsStreamEditorTests

redirect_stdout(devnull) do
    ms = Any[SE.SeStreamPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

se_login() = (c = Client(); cms_login(c); c)
se_preview(c, b) = get(c, reverse_url("cmsadmin:block_preview"); data = Dict("id" => JuangoCMS.block_definition_id(b)))
se_text(html) = strip(replace(replace(html, r"<[^>]*>" => ""), r"\s+" => " "))
se_main(r) = (m = match(r"<main>(.*)</main>"s, text(r)); m === nothing ? nothing : m.captures[1])
se_count(s, sub) = length(findall(sub, s))
se_named(b, n) = JuangoCMS.set_block_name!(b, n)

@testset "wagtail test_block_preview: TestStreamFieldBlockPreviewView" begin
    cms_block() do
        c = se_login()
        # test_simple
        b = se_named(CharBlock(label = "Single-line text", description = "A single line of text", preview_value = "Hello, world!"), "single_line_text")
        r = se_preview(c, b)
        @test r.status == 200
        body = text(r)
        @test occursin("<html lang=\"en\" dir=\"ltr\">", body)
        @test occursin("<meta name=\"robots\" content=\"noindex\" />", body)
        @test occursin("<title>Preview for Single-line text (CharBlock)</title>", body)
        @test se_text(se_main(r)) == "Hello, world!"
        @test occursin("<div class=\"w-block-single_line_text block-single_line_text\">", se_main(r))
        # test_nonexisting_block
        @test get(c, reverse_url("cmsadmin:block_preview")).status == 404
        @test get(c, reverse_url("cmsadmin:block_preview"); data = Dict("id" => "nonexisting")).status == 404
        # test_minimal_permission (the editor's permission is enough), test_no_admin_permission (none: to the login)
        c2 = Client(); force_login!(c2, cms_user("cmstest-editor"; access_admin = true))
        @test se_preview(c2, CharBlock(preview_value = "Hello, world!")).status == 200
        c3 = Client(); force_login!(c3, cms_user("cmstest-other"))
        r = se_preview(c3, CharBlock())
        @test r.status == 302 && startswith(Juango.getheader(r, "Location"), reverse_url("cmsadmin:login"))
        # test_no_preview_value_no_default (nothing renders as "", not Wagtail's "None")
        r = se_preview(c, SE.SePlainBlock())
        @test r.status == 200 && se_text(se_main(r)) == ""
        # test_preview_value_falls_back_to_default
        @test se_text(se_main(se_preview(c, IntegerBlock(default = 42)))) == "42"
        # test_preview_template: by the option and by a method
        for b in (SE.SePlainBlock(; preview_template = "tests/custom_block_preview.html"), SE.SeTemplateMethodBlock(BlockMeta(())))
            r = se_preview(c, b)
            @test r.status == 200 && "tests/custom_block_preview.html" in r.templates
            @test Juango.getheader(r, "X-Frame-Options") == "SAMEORIGIN"     # (the picker frames it)
            @test occursin("<main><div class=\"my-preview-wrapper\">", replace(text(r), r">\s+<" => "><"))
            @test occursin("<link rel=\"stylesheet\" href=\"/static/css/custom.css\">", text(r))
            @test occursin("<script src=\"/static/js/custom.js\"></script>", text(r))
        end
        # test_preview_value: an option, a function, a method, rich text
        for b in (SE.SePlainBlock(; preview_value = "Hello, world!"), SE.SePlainBlock(; preview_value = () -> "Hello, world!"),
                  SE.SeValueMethodBlock(BlockMeta(())), RichTextBlock(preview_value = "<p>Hello, world!</p>"))
            @test se_text(se_main(se_preview(c, b))) == "Hello, world!"
        end
        # test_custom_preview_context
        b = SE.SeContextBlock(BlockMeta((; label = "Fancy block", preview_value = "With a custom context")))
        r = se_preview(c, b)
        @test r.status == 200 && se_text(se_main(r)) == "With a custom context"
        blk, value, ctx = SE.SE_SEEN[]
        @test blk === b && value == "With a custom context"
        @test ctx["request"] isa Juango.Request && ctx["block_def"] === b && ctx["block_class"] == "SeContextBlock"
        @test ctx["bound_block"] isa JuangoCMS.BoundBlock && ctx["page_title"] == "Preview for Fancy block (SeContextBlock)"
        @test r.context["extra"] == "Added by get_preview_context" && r.context["page_title"] == "Custom title" && r.context["block_def"] === b
        # test_static_image_preview
        r = se_preview(c, SE.SeStaticImageBlock(BlockMeta((; preview_template = "tests/static_block_preview.html"))))
        @test r.status == 200 && "tests/static_block_preview.html" in r.templates
        @test occursin(r"<img src=\"/static/block_previews/preview.jpg\" alt=\"A preview of the block\">", text(r))
    end
end

@testset "block previews in the picker: block_is_previewable, block_description" begin
    cms_block() do
        # (Wagtail's is_previewable: a preview template, or a preview value with the project's global preview template)
        @test !block_is_previewable(CharBlock())
        @test block_is_previewable(CharBlock(preview_template = "tests/custom_block_preview.html"))
        @test !block_is_previewable(CharBlock(preview_value = "Hi"))
        @test !block_is_previewable(CharBlock(preview_template = "x.html", is_previewable = false))
        @test block_is_previewable(CharBlock(is_previewable = true))
        override_settings(; TEMPLATE_DIRS = vcat(collect(Juango.settings.TEMPLATE_DIRS), [joinpath(@__DIR__, "templates_global")])) do
            @test block_is_previewable(CharBlock(preview_value = "Hi")) && block_is_previewable(IntegerBlock(default = 3))
            @test !block_is_previewable(CharBlock())
            # (the global template is the preview's)
            c = se_login()
            r = se_preview(c, se_named(CharBlock(preview_value = "Hi"), "hi"))
            @test "wagtailcore/shared/block_preview.html" in r.templates && occursin("/static/css/site.css", text(r))
        end
        # (Wagtail's get_description: the description, else a field block's help text)
        @test block_description(CharBlock(help_text = "Some help")) == "Some help"
        @test block_description(CharBlock(help_text = "Some help", description = "A description")) == "A description"
        @test block_description(StructBlock([:a => CharBlock()]; description = "A struct")) == "A struct"
        @test block_description(StructBlock([:a => CharBlock()]; help_text = "Not this")) == ""
    end
end

@testset "wagtail test_blocks: TestStreamBlock groups (the block picker)" begin
    # test_adapt_preserves_group_order_by_declaration_order
    b = StreamBlock([:content_1 => CharBlock(group = "content"), :media_1 => CharBlock(group = "media"),
                     :content_2 => CharBlock(group = "content"), :cards_1 => CharBlock(group = "cards"), :no_group => CharBlock()])
    @test [(g, first.(kids)) for (g, kids) in grouped_child_blocks(b)] ==
          [("content", ["content_1", "content_2"]), ("media", ["media_1"]), ("cards", ["cards_1"]), ("", ["no_group"])]
    # test_adapt_considers_group_attribute
    b = StreamBlock([:b1 => CharBlock(group = "group1"), :b2 => CharBlock(group = "group1"), :b3 => CharBlock(group = "group2"),
                     :b4 => CharBlock(group = "group2"), :ngb => CharBlock()])
    @test Set(first.(grouped_child_blocks(b))) == Set(["", "group1", "group2"])
    # the picker: a heading for each group, each type's icon, label and description; a preview for those that have one
    cms_block() do
        html = Juango.render_form(JuangoCMS.stream_block(SE.SeStreamPage, :body), nothing, "body")
        picker = match(r"<div class=\"block-picker\" data-block-picker hidden role=\"menu\">.*?</div></div>"s, html).match
        @test [m[1] for m in eachmatch(r"<h4 class=\"block-picker-group-heading\">([^<]*)</h4>", picker)] == ["Text", "People"]
        @test findfirst("data-type=\"heading\"", picker) < findfirst("data-type=\"paragraph\"", picker) < findfirst("data-type=\"quote\"", picker) <
              findfirst("data-type=\"link\"", picker) < findfirst("data-type=\"person\"", picker)
        @test occursin(r"data-type=\"heading\" data-description=\"A section heading\"><svg class=\"icon icon-title icon\"[^>]*><use href=\"#icon-title\"></use></svg><span class=\"block-picker-label\">Heading</span><span class=\"block-picker-description\">A section heading</span>", picker)
        @test occursin(r"data-type=\"link\"><svg class=\"icon icon-placeholder icon\"", picker)
        q = match(r"data-type=\"quote\" data-preview-url=\"([^\"]*)\"", picker)
        @test q !== nothing && startswith(q[1], reverse_url("cmsadmin:block_preview") * "?id=blockdef-")
        @test !occursin(r"data-type=\"heading\"[^>]*data-preview-url", picker)
        @test occursin("</div><div class=\"block-picker-preview\" data-block-picker-preview hidden></div></div>", html)
        # (the preview's id finds the quote block)
        c = se_login()
        r = get(c, replace(q[1], "&amp;" => "&"))
        @test r.status == 200 && occursin("my-preview-wrapper", text(r)) && occursin("Hmm", text(r))
    end
end

@testset "wagtail test_blocks: TestBlockGroup" begin
    # test_adapt (the group's options)
    g = BlockGroup(; children = [:title, :body], settings = [:theme], heading = "Content", classname = "custom-class", help_text = "Some help text",
                   icon = "folder", attrs = Dict("data-example" => "value"), label_format = "Title: {title}, Theme: {theme}")
    @test (g.children, g.settings, g.heading, JuangoCMS.block_group_clean_name(g), g.classname, g.help_text, g.icon, g.attrs, g.label_format) ==
          (Any["title", "body"], Any["theme"], "Content", "content", "custom-class", "Some help text", "folder", Dict{String,Any}("data-example" => "value"),
           "Title: {title}, Theme: {theme}")
    @test JuangoCMS.block_group_unique(g) == ([("title", "title"), ("body", "body")], [("theme", "theme")])
    # test_adapt_adjacent_block_groups_with_same_headings
    fl = BlockGroup([BlockGroup([:title, :body]; heading = "Some heading"), BlockGroup([:image]; heading = "Some heading"), :non_nested_block,
                     BlockGroup([:foo]), BlockGroup([:bar])]; settings = [BlockGroup([:theme]; heading = "Some heading")])
    ch, st = JuangoCMS.block_group_unique(fl)
    @test [n for (_, n) in ch] == ["some_heading", "some_heading1", "non_nested_block", "group", "group1"] && [n for (_, n) in st] == ["some_heading2"]
    @test ch[1][1] === fl.children[1] && (fl.heading, fl.icon, fl.attrs, fl.label_format) == ("Group", "placeholder", Dict{String,Any}(), nothing)
    @test JuangoCMS.block_group_names(fl) == ["title", "body", "image", "non_nested_block", "foo", "bar", "theme"]
end

@testset "wagtail test_blocks: TestStructBlock form_layout, form_template and form_attrs" begin
    cms_block() do
        # test_get_form_context_with_settings: the layout's order, the settings apart
        b = SE.SE_LINK
        @test JuangoCMS.child_names(b) == ["link", "title", "open_in_new_tab"]
        @test get_form_layout(b).children == ["link", "title"] && get_form_layout(b).settings == ["open_in_new_tab"]
        v = to_python(b, Dict("title" => "Django", "link" => "http://djangoproject.com", "open_in_new_tab" => true))
        html = Juango.render_form(b, v, "mylink")
        @test findfirst("name=\"mylink-link\"", html) < findfirst("name=\"mylink-title\"", html)
        @test occursin(r"<div class=\"block-settings\"><button type=\"button\" class=\"button button-small button-secondary block-settings-toggle\" data-block-settings-toggle aria-expanded=\"false\">.*?Settings</button><div class=\"block-settings-content\" data-block-settings hidden><div class=\"block-struct-field\" data-struct-child=\"open_in_new_tab\">"s, html)
        # (the form's data doesn't depend on the layout)
        data = Dict("mylink-title" => "Django", "mylink-link" => "http://djangoproject.com", "mylink-open_in_new_tab" => "on")
        @test JuangoCMS.value_from_datadict(b, data, nothing, "mylink") == v
        # (an error in the settings shows them)
        err = BlockValidationError(; block_errors = Dict("open_in_new_tab" => ValidationError("Bad")))
        @test occursin("data-block-settings-toggle aria-expanded=\"true\"", Juango.render_form(b, v, "mylink"; errors = err))
        # test_adapt_with_list_form_layout: a list of names is a BlockGroup
        b2 = StructBlock([:title => CharBlock(), :link => URLBlock()]; form_layout = [:link, :title])
        @test get_form_layout(b2) isa BlockGroup && get_form_layout(b2).children == ["link", "title"] && JuangoCMS.child_names(b2) == ["link", "title"]
        # (no layout: the children in order; names missing from a layout come after it)
        @test get_form_layout(StructBlock([:a => CharBlock(), :b => CharBlock()])).children == ["a", "b"]
        @test JuangoCMS.child_names(StructBlock([:a => CharBlock(), :b => CharBlock(), :c => CharBlock()]; form_layout = [:c])) == ["c", "a", "b"]
        # test_with_nested_blockgroups_in_form_layout: a nested group's section, collapsed, with its heading, icon and help
        person = child_block(stream_block(SE.SeStreamPage, :body), "person")
        html = Juango.render_form(person, to_python(person, Dict("first_name" => "Ada", "surname" => "Lovelace")), "p")
        @test occursin(r"<section class=\"block-group collapsed\" data-block-group=\"name\" data-label-format=\"\{first_name\}\"><div class=\"block-group-header\"><svg class=\"icon icon-user icon block-group-icon\"", html)
        @test occursin("<span class=\"block-group-heading\">Name</span>", html) && occursin("<p class=\"help\">As on the passport</p>", html)
        @test occursin("data-block-group-toggle aria-expanded=\"false\"", html)
        # (form_attrs on the struct's form, as Wagtail's)
        @test occursin("<div class=\"block-struct\" data-label-format=\"{surname}, {first_name}\" data-controller=\"person-block\">", html)
        @test occursin("<div class=\"block-field block-char\" data-x=\"1\">", Juango.render_form(CharBlock(form_attrs = Dict("data-x" => "1")), "a", "f"))
        @test occursin("<div class=\"block-list sequence\" data-prefix=\"l\" data-y>", Juango.render_form(ListBlock(CharBlock(); form_attrs = Dict("data-y" => true)), nothing, "l"))
        # (an error in a collapsed group opens it)
        html = Juango.render_form(person, nothing, "p"; errors = BlockValidationError(; block_errors = Dict("surname" => ValidationError("Required"))))
        @test occursin("<section class=\"block-group\" data-block-group=\"name\"", html)
        # test_adapt_with_form_template: the template, given the children's and settings' forms
        b3 = StructBlock([:title => CharBlock(), :link => URLBlock(), :open_in_new_tab => BooleanBlock(required = false)];
                         label = "Link", form_template = "tests/struct_block_form_template.html",
                         form_layout = BlockGroup([:title, :link]; settings = [:open_in_new_tab]))
        html = Juango.render_form(b3, nothing, "mylink")
        @test occursin("<div class=\"my-link-form\">", html) && occursin("<span class=\"my-prefix\">mylink</span>", html)
        @test findfirst("name=\"mylink-link\"", html) < findfirst("name=\"mylink-title\"", html)
        @test occursin(r"<div class=\"my-settings\"><div class=\"block-struct-field\" data-struct-child=\"open_in_new_tab\">", html)
        # test_check_form_template_with_nested_block_groups (wagtailcore.E007)
        bad = StructBlock([:title => CharBlock(), :link => URLBlock(), :open_in_new_tab => BooleanBlock(required = false)];
                          form_layout = BlockGroup([BlockGroup([:title, :link])]; settings = [:open_in_new_tab]),
                          form_template = "tests/struct_block_form_template.html")
        @test block_check_errors(bad) == ["StructBlock.Meta.form_layout cannot have nested BlockGroups when using a custom form_template."]
        @test isempty(block_check_errors(b3))
    end
end

@testset "the stream editor: insert, duplicate, collapse and summaries" begin
    cms_block() do
        sb = stream_block(SE.SeStreamPage, :body)
        v = normalize(sb, [("heading", "Hello"), ("person", Dict("first_name" => "Ada", "surname" => "Lovelace")),
                           ("tags", ["one", "two"]), ("paragraph", "<p>Some <b>bold</b> words</p>")])
        html = Juango.render_form(sb, v, "body")
        # (an insert button before the children and after each, and each child's duplicate and collapse buttons)
        @test se_count(html, "data-sequence-insert") > 1 + 4
        @test occursin(r"<div class=\"block-stream sequence\" data-prefix=\"body\"><input type=\"hidden\" name=\"body-count\" value=\"4\" data-count><button type=\"button\" class=\"sequence-insert\" data-sequence-insert", html)
        @test se_count(html, "class=\"button button-small sequence-duplicate\"") >= 4
        @test occursin("<div class=\"sequence-child\" data-index=\"0\">", html)
        # (summaries: a field's text, a struct's label_format, rich text without its tags, a list's first item)
        @test occursin("<span class=\"sequence-child-label\">Heading</span><span class=\"sequence-child-summary\" data-block-summary>Hello</span>", html)
        @test occursin("<span class=\"sequence-child-label\">Person</span><span class=\"sequence-child-summary\" data-block-summary>Lovelace, Ada</span>", html)
        @test occursin("<span class=\"sequence-child-summary\" data-block-summary>Some bold words</span>", html)
        @test occursin("<span class=\"sequence-child-label\">Tags</span><span class=\"sequence-child-summary\" data-block-summary>one</span>", html)
        @test block_summary(SE.SE_LINK, to_python(SE.SE_LINK, Dict("title" => "", "link" => "http://x.org"))) == "http://x.org"
        @test block_summary(StructBlock([:a => CharBlock()]; label_format = ""), Dict("a" => "x")) == ""
        # (the list's `collapsed`: its items start collapsed; the stream's don't)
        @test occursin(r"<div class=\"block-list sequence\" data-prefix=\"body-2-value\">.*?<div class=\"sequence-child collapsed\" data-index=\"0\">"s, html)
        @test !occursin("<div class=\"sequence-child collapsed\" data-index=\"0\"><input type=\"hidden\" name=\"body-0-type\"", html)
        @test occursin("data-sequence-toggle aria-expanded=\"true\"", html) && occursin("data-sequence-toggle aria-expanded=\"false\"", html)
        sb2 = StreamBlock([:a => CharBlock()]; collapsed = true)
        @test occursin("<div class=\"sequence-child collapsed\" data-index=\"0\">", Juango.render_form(sb2, normalize(sb2, [("a", "x")]), "s"))
        # (a child with an error isn't collapsed)
        e = BlockValidationError(; block_errors = Dict(1 => ValidationError("Bad")))
        @test occursin("<div class=\"sequence-child\" data-index=\"0\">", Juango.render_form(sb2, normalize(sb2, [("a", "x")]), "s"; errors = e))
        # (a stream's own "+ Add" opens its picker)
        @test occursin("<div class=\"sequence-add\"><button type=\"button\" class=\"button button-small sequence-picker-toggle\" data-block-picker-toggle aria-expanded=\"false\">+ Add</button><div class=\"block-picker\"", html)
        # the editor's page has them
        c = se_login()
        r = get(c, reverse_url("cmsadmin:add"; app = "cmstests", model = "sestreampage", parent_page_id = page_at("/home/").id))
        @test r.status == 200 && occursin("data-block-picker", text(r)) && occursin("sequenceDuplicate", text(r))
    end
end
