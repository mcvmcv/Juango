# TableBlock and TypedTableBlock (src/table_block/blocks.jl), with Wagtail's own tests ported
# (wagtail/contrib/table_block/tests.py and wagtail/contrib/typed_table_block/tests.py). Left out: the telepath adapters'
# arguments (TestTableBlockForm.test_adapt, TestTableBlock.test_adapt: JuangoCMS's editor is server-rendered HTML, tested
# here through its form instead), Handsontable's script include, BlockDefinitionLookup (no migrations of block
# definitions) and test_defer_restores_required_for_shared_column_block (deferred validation is a scoped value here, not
# a change to the blocks). Cell errors are keyed by position from 1, as a ListBlock's.
# julia --project=test lib/JuangoCMS/test/cms_table_blocks.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsTableBlockTests
using Juango, JuangoCMS
@model struct TableBlockStreamPage <: Page
    table = StreamField([:table => TableBlock()])
    Meta(app_label = "cmstests", table = "cmstests_tableblockstreampage")
end
JuangoCMS.content_panels(::Type{TableBlockStreamPage}) = [TitleFieldPanel(:title), FieldPanel(:table)]
@model struct TypedTableStreamPage <: Page
    body = StreamField([:table => TableBlock(), :typed_table => TypedTableBlock([:text => CharBlock(), :number => IntegerBlock()])]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_typedtablestreampage")
end
JuangoCMS.content_panels(::Type{TypedTableStreamPage}) = [TitleFieldPanel(:title), FieldPanel(:body)]
"Wagtail's CountryChoiceBlock: a ChoiceBlock with its own rendering and API representation."
struct CountryChoiceBlock <: Block
    inner::FieldBlock
    meta::BlockMeta
end
CountryChoiceBlock(; kw...) = (b = ChoiceBlock([("be", "Belgium"), ("fr", "France"), ("nl", "Netherlands")]; kw...); CountryChoiceBlock(b, b.meta))
JuangoCMS.render_basic(b::CountryChoiceBlock, v; context = nothing) = v === nothing ? v : uppercase(v)
JuangoCMS.get_api_representation(b::CountryChoiceBlock, v; context = nothing) = v === nothing || v == "" ? v : "." * v
Juango.clean(b::CountryChoiceBlock, v) = Juango.clean(b.inner, v)
JuangoCMS.value_from_datadict(b::CountryChoiceBlock, data, files, prefix) = JuangoCMS.value_from_datadict(b.inner, data, files, prefix)
Juango.render_form(b::CountryChoiceBlock, v, prefix; errors = nothing) = Juango.render_form(b.inner, v, prefix; errors = errors)
end # module CmsTableBlockTests
const TBT = CmsTableBlockTests

redirect_stdout(devnull) do
    ms = Any[TBT.TableBlockStreamPage, TBT.TypedTableStreamPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

tb_str(x) = x isa SafeString ? x.s : string(x)
tb_unescape(s) = replace(s, "&quot;" => "\"", "&#39;" => "'", "&#x27;" => "'", "&lt;" => "<", "&gt;" => ">", "&amp;" => "&")
tb_dict(ps...) = Dict{String,Any}(ps...)
tb_reload(p) = specific(get(objects(Page); id = p.id))
tb_with_templates(f) = override_settings(f; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms"]),
                                         TEMPLATE_DIRS = vcat(collect(Juango.settings.TEMPLATE_DIRS), [CMS_TEMPLATES]))
const TB_SHIPS = Any[Any["Ship", "Type", "Status"], Any["Galactica", "Battlestar", "Active"], Any["Valkyrie", "Battlestar", "Destroyed"],
                     Any["Cylon Basestar", "Basestar", "Active"], Any["Brenik", "Small Military Vessel", "Destroyed"]]
tb_ships() = tb_dict("first_row_is_table_header" => true, "first_col_is_header" => true, "data" => deepcopy(TB_SHIPS))

@testset "wagtail table_block: TestTableBlock" begin
    tb_with_templates() do
        b = TableBlock()
        empty3 = () -> Any[Any[nothing, nothing, nothing], Any[nothing, nothing, nothing]]
        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false, "data" => vcat(Any[Any["Test 1", "Test 2", "Test 3"]], empty3()))
        result = tb_str(render(b, v))                                                              # test_table_block_render
        @test assert_html_equal(result, """<table><tbody><tr><td>Test 1</td><td>Test 2</td><td>Test 3</td></tr>
            <tr><td></td><td></td><td></td></tr><tr><td></td><td></td><td></td></tr></tbody></table>""")
        @test occursin("Test 2", result)

        v = tb_dict("first_row_is_table_header" => true, "first_col_is_header" => false,               # test_table_block_alignment_render
                    "cell" => Any[tb_dict("row" => 0, "col" => 1, "className" => "htLeft"), tb_dict("row" => 1, "col" => 1, "className" => "htRight")],
                    "data" => vcat(Any[Any["Test 1", "Test 2", "Test 3"]], empty3()))
        @test assert_html_equal(tb_str(render(b, v)), """<table><thead><tr><th scope="col">Test 1</th><th scope="col" class="htLeft">Test 2</th><th scope="col">Test 3</th></tr></thead>
            <tbody><tr><td></td><td class="htRight"></td><td></td></tr><tr><td></td><td></td><td></td></tr></tbody></table>""")

        bad = "x\" onmouseover=\"alert(1337)\" data-pwn=\"1"                                          # test_table_block_classname_escaping
        v = tb_dict("first_row_is_table_header" => true, "first_col_is_header" => true,
                    "cell" => Any[tb_dict("row" => 0, "col" => 1, "className" => bad), tb_dict("row" => 1, "col" => 0, "className" => bad),
                                  tb_dict("row" => 1, "col" => 1, "className" => bad)],
                    "data" => Any[Any["Col 1", "Col 2", "Col 3"], Any["Row 1", "a", "b"], Any["Row 2", "c", "d"]])
        esc = "x&quot; onmouseover=&quot;alert(1337)&quot; data-pwn=&quot;1"
        @test assert_html_equal(tb_str(render(b, v)), """<table><thead><tr><th scope="col">Col 1</th><th scope="col" class="$esc">Col 2</th><th scope="col">Col 3</th></tr></thead>
            <tbody><tr><th scope="row" class="$esc">Row 1</th><td class="$esc">a</td><td>b</td></tr><tr><th scope="row">Row 2</th><td>c</td><td>d</td></tr></tbody></table>""")

        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false, "data" => vcat(Any[Any[nothing, nothing, nothing]], empty3()))
        @test assert_html_equal(tb_str(render(b, v)), """<table><tbody><tr><td></td><td></td><td></td></tr><tr><td></td><td></td><td></td></tr>
            <tr><td></td><td></td><td></td></tr></tbody></table>""")                                  # test_render_empty_table

        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false,
                    "data" => vcat(Any[Any["<p><strong>Test</strong></p>", nothing, nothing]], empty3()))
        @test assert_html_equal(tb_str(render(b, v)), """<table><tbody><tr><td>&lt;p&gt;&lt;strong&gt;Test&lt;/strong&gt;&lt;/p&gt;</td><td></td><td></td></tr>
            <tr><td></td><td></td><td></td></tr><tr><td></td><td></td><td></td></tr></tbody></table>""")   # test_do_not_render_html_by_default
        hb = TableBlock(table_options = Dict("renderer" => "html"))
        @test assert_html_equal(tb_str(render(hb, v)), """<table><tbody><tr><td><p><strong>Test</strong></p></td><td></td><td></td></tr>
            <tr><td></td><td></td><td></td></tr><tr><td></td><td></td><td></td></tr></tbody></table>""")   # test_does_render_html_if_allowed

        v = tb_dict("first_row_is_table_header" => true, "first_col_is_header" => false, "data" => vcat(Any[Any["Foo", "Bar", "Baz"]], empty3()))
        @test assert_html_equal(tb_str(render(b, v)), """<table><thead><tr><th scope="col">Foo</th><th scope="col">Bar</th><th scope="col">Baz</th></tr></thead>
            <tbody><tr><td></td><td></td><td></td></tr><tr><td></td><td></td><td></td></tr></tbody></table>""")   # test_row_headers
        rows = Any[Any["Foo", "Bar", "Baz"], Any["one", "two", "three"], Any["four", "five", "six"]]
        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => true, "data" => deepcopy(rows))
        @test assert_html_equal(tb_str(render(b, v)), """<table><tbody><tr><th scope="row">Foo</th><td>Bar</td><td>Baz</td></tr>
            <tr><th scope="row">one</th><td>two</td><td>three</td></tr><tr><th scope="row">four</th><td>five</td><td>six</td></tr></tbody></table>""")   # test_column_headers
        v = tb_dict("first_row_is_table_header" => true, "first_col_is_header" => true, "data" => deepcopy(rows))
        @test assert_html_equal(tb_str(render(b, v)), """<table><thead><tr><th scope="col">Foo</th><th scope="col">Bar</th><th scope="col">Baz</th></tr></thead>
            <tbody><tr><th scope="row">one</th><td>two</td><td>three</td></tr><tr><th scope="row">four</th><td>five</td><td>six</td></tr></tbody></table>""")   # test_row_and_column_headers
        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false, "data" => deepcopy(rows))
        @test assert_html_equal(tb_str(render(b, v)), """<table><tbody><tr><td>Foo</td><td>Bar</td><td>Baz</td></tr>
            <tr><td>one</td><td>two</td><td>three</td></tr><tr><td>four</td><td>five</td><td>six</td></tr></tbody></table>""")   # test_no_headers

        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false, "data" => Any[Any["Foo", 1, nothing], Any[3.5, "Bar", "Baz"]])
        j = value_for_form(b, v)                                                                     # test_value_for_and_from_form
        @test Juango.JSON.parse(j) == Juango.JSON.parse("""{"first_row_is_table_header": false, "first_col_is_header": false, "data": [["Foo", 1, null], [3.5, "Bar", "Baz"]]}""")
        @test value_from_form(b, j) == v

        @test is_html_renderer(TableBlock()) === false                                              # test_is_html_renderer
        @test is_html_renderer(TableBlock(table_options = Dict("renderer" => "html"))) === true

        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false,               # test_searchable_content
                    "data" => Any[Any["Test 1", "Test 2", "Test 3"], Any[nothing, "Bar", nothing], Any[nothing, "Foo", nothing]])
        @test get_searchable_content(b, v) == ["Test 1", "Test 2", "Test 3", "Bar", "Foo"]
        @test get_searchable_content(b, nothing) == String[]                                        # test_searchable_content_for_null_block

        cb = TableBlock(template = "tests/blocks/table_block_with_caption.html")                     # test_render_with_extra_context
        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false, "data" => vcat(Any[Any["Test 1", "Test 2", "Test 3"]], empty3()))
        result = tb_str(render(cb, v; context = Dict("caption" => "A fascinating table.")))
        @test occursin("Test 1", result) && occursin("<div>A fascinating table.</div>", result)

        v = tb_dict("table_caption" => "caption", "first_row_is_table_header" => false, "first_col_is_header" => false,   # test_table_block_caption_render
                    "data" => vcat(Any[Any["Test 1", "Test 2", "Test 3"]], empty3()))
        @test assert_html_equal(tb_str(render(b, v)), """<table><caption>caption</caption><tbody><tr><td>Test 1</td><td>Test 2</td><td>Test 3</td></tr>
            <tr><td></td><td></td><td></td></tr><tr><td></td><td></td><td></td></tr></tbody></table>""")

        @test tb_str(render(b, nothing)) == ""                                                      # test_empty_table_block_is_not_rendered

        v = tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false,               # test_merge_cells_render
                    "data" => Any[Any["one", nothing, "two"], Any["three", "four", "five"], Any["six", "seven", nothing]],
                    "cell" => Any[tb_dict("row" => 0, "col" => 1, "hidden" => true), tb_dict("row" => 2, "col" => 2, "hidden" => true)],
                    "mergeCells" => Any[tb_dict("row" => 0, "col" => 0, "rowspan" => 1, "colspan" => 2), tb_dict("row" => 1, "col" => 2, "rowspan" => 2, "colspan" => 1)])
        @test assert_html_equal(tb_str(render(b, v)), """<table><tbody><tr><td rowspan="1" colspan="2">one</td><td>two</td></tr>
            <tr><td>three</td><td>four</td><td rowspan="2" colspan="1">five</td></tr><tr><td>six</td><td>seven</td></tr></tbody></table>""")

        @test to_python(b, nothing) === nothing                                                      # test_empty_table_block_to_python
    end
end

@testset "wagtail table_block: TestTableBlockForm" begin
    tb_with_templates() do
        b = TableBlock()                                                                             # test_default_table_options
        defaults = merge(copy(DEFAULT_TABLE_OPTIONS), Dict{String,Any}("language" => Juango.get_language()))
        @test b.table_options == get_table_options()
        @test b.table_options == defaults
        for k in ("startRows", "colHeaders", "contextMenu", "editor", "stretchH")
            @test b.table_options[k] == DEFAULT_TABLE_OPTIONS[k]
        end

        @test haskey(TableBlock().table_options, "language")                                         # test_table_options_language
        Juango.with_language("fr-fr") do
            @test TableBlock().table_options["language"] == "fr-fr"
        end
        Juango.with_language("it") do
            @test TableBlock().table_options["language"] == "it"
            ja = TableBlock(table_options = Dict("language" => "ja")).table_options
            @test ja["language"] == "ja"
        end

        menu = DEFAULT_TABLE_OPTIONS["contextMenu"]                                                  # test_table_options_context_menu
        @test TableBlock().table_options["contextMenu"] == menu
        @test TableBlock(table_options = Dict("contextMenu" => true)).table_options["contextMenu"] == menu
        @test TableBlock(table_options = Dict("contextMenu" => false)).table_options["contextMenu"] === false
        @test TableBlock(table_options = Dict("contextMenu" => ["undo", "redo"])).table_options["contextMenu"] == ["undo", "redo"]
        @test TableBlock(table_options = Dict("contextMenu" => [])).table_options["contextMenu"] == []

        o = TableBlock(table_options = Dict("startRows" => 5, "startCols" => 2)).table_options        # test_table_options_others
        @test o["startRows"] == 5 && o["startCols"] == 2
        @test TableBlock(table_options = Dict("stretchH" => "none")).table_options["stretchH"] == "none"
        @test TableBlock(table_options = Dict("allowEmpty" => false)).table_options["allowEmpty"] === false

        value = tb_ships()                                                                           # test_clean
        @test clean(b, to_python(b, copy(value))) == merge(value, tb_dict("table_header_choice" => "both"))
        no_headers = copy(value); delete!(no_headers, "first_row_is_table_header"); delete!(no_headers, "first_col_is_header")
        @test clean(b, to_python(b, copy(no_headers))) ==
              merge(no_headers, tb_dict("first_row_is_table_header" => false, "first_col_is_header" => false, "table_header_choice" => "neither"))
        choice_based = merge(no_headers, tb_dict("table_header_choice" => "both"))
        @test clean(b, to_python(b, copy(choice_based))) == merge(value, tb_dict("table_header_choice" => "both"))
        @test_throws ValidationError clean(b, copy(no_headers))
        # (a first column header alone: the editor's choice is "column", as an older table's flag becomes)
        col = merge(copy(no_headers), tb_dict("first_col_is_header" => true))
        @test to_python(b, copy(col))["table_header_choice"] == "column"
        @test clean(b, to_python(b, copy(col)))["first_col_is_header"] === true

        @test clean_deferred(TableBlock(), copy(no_headers)) == no_headers                           # test_clean_deferred
        sc = get_searchable_content(b, value)                                                        # test_searchable_content
        @test "Galactica" in sc && "Brenik" in sc

        # the editor's form: the value as JSON in a hidden input named by the prefix, a cell per value, the header choice
        html = Juango.render_form(b, to_python(b, tb_ships()), "table-0-value")
        @test occursin("name=\"table-0-value\"", html) && occursin("data-table-block", html)
        @test occursin("<option value=\"both\" selected>", html)
        @test occursin(">Galactica</textarea>", html) && length(collect(eachmatch(r"data-table-cell", html))) == 15
        @test Juango.JSON.parse(tb_unescape(match(r"name=\"table-0-value\" id=\"table-0-value\" value=\"([^\"]*)\"", html).captures[1]))["data"][2][1] == "Galactica"
        empty = Juango.render_form(b, nothing, "t")                                                  # (startRows by startCols empty cells)
        @test length(collect(eachmatch(r"data-table-cell", empty))) == 9
        @test JuangoCMS.value_from_datadict(b, Dict("t" => Juango.JSON.json(tb_ships())), nothing, "t") == tb_ships()
        @test JuangoCMS.value_from_datadict(b, Dict("t" => ""), nothing, "t") === nothing
    end
end

@testset "wagtail table_block: renderer stripped; TestTableBlockPageEdit" begin
    cms_block() do
        root = get(objects(Page); id = 2)
        value = tb_dict("first_row_is_table_header" => true, "first_col_is_header" => true,
                        "data" => Any[Any["Ship", "Type", "Status"], Any["Galactica", "Battlestar", "Active"], Any["Valkyrie", "Battlestar", "Destroyed"]],
                        "cell" => Any[tb_dict("row" => 1, "col" => 0, "renderer" => "html", "className" => "htCenter", "hidden" => false)])
        # test_cell_renderer_rejected_in_direct_native_assignment: "renderer" isn't saved
        p = add_child!(root, TBT.TableBlockStreamPage(; title = "Ships", table = [("table", deepcopy(value))]))
        p = tb_reload(p)
        final = raw_data(p.table)[1]["value"]
        @test final["cell"][1]["className"] == "htCenter" && !haskey(final["cell"][1], "renderer")
        # test_cell_renderer_rejected_in_direct_json_assignment: saved as given, but not read back
        p = add_child!(root, TBT.TableBlockStreamPage(; title = "Ships", slug = "ships-2",
                                                      table = Juango.JSON.json([Dict("type" => "table", "value" => value)])))
        p = tb_reload(p)
        final = p.table[1].value
        @test final["cell"][1]["className"] == "htCenter" && !haskey(final["cell"][1], "renderer")

        # TestTableBlockPageEdit
        page = add_child!(root, TBT.TableBlockStreamPage(; title = "Ships", slug = "ships-3", table = Juango.JSON.json([Dict("type" => "table", "value" => tb_ships())])))
        c = Client(); cms_login(c)
        url = reverse_url("cmsadmin:edit"; page_id = page.id)
        r = get(c, url)                                                                              # test_page_edit_page_view
        @test r.status == 200
        body = text(r)
        @test occursin("data-table-block", body) && occursin(">Galactica</textarea>", body) && occursin(">Battlestar</textarea>", body)
        @test occursin("data-table-add-row", body)                                                   # (the editor's script is on the page)
        edited = """{"first_row_is_table_header": true, "first_col_is_header": true, "table_header_choice": "both",
                     "data": [["Ship", "Type", "Status"], ["Garibaldi", "Battlestar", "Active"], ["Valkyrie", "Battlestar", "Destroyed"],
                              ["Cylon Basestar", "Basestar", "Active"], ["Brenik", "Small Military Vessel", "Destroyed"]]}"""
        post_of(v) = Dict("title" => "Ships", "slug" => "ships-3", "table-count" => "1", "table-0-type" => "table", "table-0-deleted" => "",
                          "table-0-order" => "0", "table-0-value" => v, "action-publish" => "action-publish")
        r = post(c, url, post_of(edited))                                                            # test_page_edit_post
        @test r.status == 302
        @test tb_reload(page).table[1].value["data"][2][1] == "Garibaldi"
        xss = """{"first_row_is_table_header": true, "first_col_is_header": true, "table_header_choice": "both",
                  "data": [["Ship", "Type", "Status"], ["<img src=x onerror=\\"alert(document.domain)\\">", "Battlestar", "Active"], ["Valkyrie", "Battlestar", "Destroyed"]],
                  "cell": [{"row": 1, "col": 0, "renderer": "html", "className": "htCenter", "hidden": false}]}"""
        r = post(c, url, post_of(xss))                                                               # test_page_edit_post_rejects_cell_renderer
        @test r.status == 302
        cell = raw_data(tb_reload(page).table)[1]["value"]["cell"][1]
        @test cell["row"] == 1 && cell["col"] == 0 && cell["className"] == "htCenter" && cell["hidden"] == false && !haskey(cell, "renderer")
        # (a table without a header choice can't be published)
        r = post(c, url, post_of("""{"data": [["a"]]}"""))
        @test r.status == 200 && occursin("This field is required.", text(r))
    end
end

# --- typed_table_block/tests.py ---------------------------------------------------------------------------------------

const TB_FORM_DATA = Dict(
    "table-caption" => "Countries and their food", "table-column-count" => "2", "table-row-count" => "3",
    "table-column-0-type" => "country", "table-column-0-order" => "0", "table-column-0-deleted" => "", "table-column-0-heading" => "Country",
    "table-column-1-type" => "text", "table-column-1-order" => "1", "table-column-1-deleted" => "", "table-column-1-heading" => "Description",
    "table-row-0-order" => "1", "table-row-0-deleted" => "", "table-cell-0-0" => "fr", "table-cell-0-1" => "A large country with baguettes",
    "table-row-1-order" => "0", "table-row-1-deleted" => "", "table-cell-1-0" => "nl", "table-cell-1-1" => "A small country with stroopwafels",
    "table-row-2-order" => "2", "table-row-2-deleted" => "1", "table-cell-2-0" => "be", "table-cell-2-1" => "A small country with sprouts")
const TB_DB_DATA = Dict{String,Any}(
    "columns" => Any[Dict{String,Any}("type" => "country", "heading" => "Country"), Dict{String,Any}("type" => "text", "heading" => "Description")],
    "rows" => Any[Dict{String,Any}("values" => Any["nl", "A small country with stroopwafels"]),
                  Dict{String,Any}("values" => Any["fr", "A large country with baguettes"])],
    "caption" => "Countries and their food")
tb_typed() = TypedTableBlock([:text => CharBlock(), :country => TBT.CountryChoiceBlock()])
tb_row_values(t) = [[bb.value for bb in row] for row in typed_table_rows(t)]

@testset "wagtail typed_table_block: TestTableBlock" begin
    tb_with_templates() do
        b = tb_typed()
        t = JuangoCMS.value_from_datadict(b, TB_FORM_DATA, nothing, "table")                         # test_value_from_datadict
        @test t isa TypedTable && t.caption == "Countries and their food"
        @test length(t.columns) == 2 && t.columns[1]["heading"] == "Country" && t.columns[2]["heading"] == "Description"
        @test tb_row_values(t) == [["nl", "A small country with stroopwafels"], ["fr", "A large country with baguettes"]]

        fd = Dict("table-caption" => "Countries and their food", "table-column-count" => "4", "table-row-count" => "1",   # test_submission_with_column_deletion_and_insertion
                  "table-column-0-type" => "country", "table-column-0-order" => "0", "table-column-0-deleted" => "", "table-column-0-heading" => "Country",
                  "table-column-1-deleted" => "1",
                  "table-column-2-type" => "text", "table-column-2-order" => "2", "table-column-2-deleted" => "", "table-column-2-heading" => "Description",
                  "table-column-3-type" => "text", "table-column-3-order" => "1", "table-column-3-deleted" => "", "table-column-3-heading" => "Population",
                  "table-row-0-order" => "1", "table-row-0-deleted" => "", "table-cell-0-0" => "fr", "table-cell-0-3" => "68000000",
                  "table-cell-0-2" => "A large country with baguettes")
        t2 = JuangoCMS.value_from_datadict(b, fd, nothing, "table")
        @test [c["heading"] for c in t2.columns] == ["Country", "Population", "Description"]
        @test tb_row_values(t2) == [["fr", "68000000", "A large country with baguettes"]]

        n = normalize(b, TB_DB_DATA)                                                                 # test_normalize
        @test n isa TypedTable && n.caption == "Countries and their food" && [c["heading"] for c in n.columns] == ["Country", "Description"]
        @test tb_row_values(n) == [["nl", "A small country with stroopwafels"], ["fr", "A large country with baguettes"]]
        @test normalize(b, n) === n
        e = normalize(b, nothing)
        @test e isa TypedTable && isempty(e.columns) && isempty(e.row_data) && e.caption == ""

        p = to_python(b, TB_DB_DATA)                                                                 # test_to_python
        @test p isa TypedTable && tb_row_values(p) == tb_row_values(n)
        @test get_prep_value(b, t) == TB_DB_DATA                                                     # test_get_prep_value
        @test get_api_representation(b, p) == merge(copy(TB_DB_DATA), Dict{String,Any}("rows" => Any[   # test_get_api_representation
            Dict{String,Any}("values" => Any[".nl", "A small country with stroopwafels"]), Dict{String,Any}("values" => Any[".fr", "A large country with baguettes"])]))

        @test clean(b, t) isa TypedTable                                                             # test_clean
        bad = merge(copy(TB_FORM_DATA), Dict("table-cell-0-1" => ""))
        err = try clean(b, JuangoCMS.value_from_datadict(b, bad, nothing, "table")); nothing catch x; x end
        @test err isa TypedTableBlockValidationError
        @test haskey(err.cell_errors[2], 2)          # (table-cell-0-1 is the second row's second cell, after the reordering)

        blank = merge(copy(TB_FORM_DATA), Dict(k => "" for k in ("table-cell-0-0", "table-cell-0-1", "table-cell-1-0", "table-cell-1-1",
                                                                    "table-cell-2-0", "table-cell-2-1")))
        bt = JuangoCMS.value_from_datadict(b, blank, nothing, "table")                              # test_clean_deferred_propagates_to_child_blocks
        @test clean_deferred(b, bt) isa TypedTable
        err = try clean_deferred(b, JuangoCMS.value_from_datadict(b, merge(blank, Dict("table-cell-0-0" => "id")), nothing, "table")); nothing catch x; x end
        @test err isa TypedTableBlockValidationError
        @test startswith(only(JuangoCMS.error_messages(err.cell_errors[2][1])), "Select a valid choice.")
        @test err.cell_errors[2][1].code == "invalid_choice"                                         # (#580)
        err = try clean(b, bt); nothing catch x; x end
        @test err isa TypedTableBlockValidationError
        @test only(JuangoCMS.error_messages(err.cell_errors[2][1])) == "This field is required."
        @test err.cell_errors[2][1].code == "required"                                               # (#580)

        html = tb_str(render(b, t))                                                                  # test_render
        @test occursin("<caption>Countries and their food</caption>", html)
        @test occursin("<th scope=\"col\">Country</th>", html)
        @test occursin("<td>FR</td>", html)

        # test_validation_error_as_json (positions from 1 here, as a ListBlock's)
        e = TypedTableBlockValidationError(; cell_errors = Dict(2 => Dict(3 => BlockValidationError(; block_errors = Dict("first_name" => ValidationError("This field is required."))))),
                                           non_block_errors = ["The maximum number of rows is 1000."])
        @test error_json(e) == Dict{String,Any}("blockErrors" => Dict{Any,Any}(2 => Dict{Any,Any}(3 => Dict{String,Any}("blockErrors" => Dict{Any,Any}(
                                                    "first_name" => Dict{String,Any}("messages" => ["This field is required."]))))),
                                                "messages" => ["The maximum number of rows is 1000."])
        @test error_json(TypedTableBlockValidationError(; non_block_errors = [ValidationError("The maximum number of rows is 1000.")])) ==
              Dict{String,Any}("messages" => ["The maximum number of rows is 1000."])                # test_validation_error_without_cell_errors
        @test error_json(TypedTableBlockValidationError(; cell_errors = Dict(2 => Dict(3 => ValidationError("This field is required."))))) ==
              Dict{String,Any}("blockErrors" => Dict{Any,Any}(2 => Dict{Any,Any}(3 => Dict{String,Any}("messages" => ["This field is required."]))))   # test_validation_error_without_non_block_errors

        v = to_python(b, Dict("columns" => [Dict("heading" => "Fruit", "type" => "text"), Dict("heading" => "Quantity", "type" => "text")],   # test_get_searchable_content_includes_caption_headings_and_cells
                              "rows" => [Dict("values" => ["Apple", "5"]), Dict("values" => ["Banana", "10"])], "caption" => "This is a fruit table"))
        @test get_searchable_content(b, v) == ["This is a fruit table", "Fruit", "Quantity", "Apple", "5", "Banana", "10"]

        # the editor's form: the columns' hidden inputs and headings, a form per cell, a template per column type
        html = Juango.render_form(b, t, "table")
        @test occursin("name=\"table-column-count\" value=\"2\"", html) && occursin("name=\"table-row-count\" value=\"2\"", html)
        @test occursin("name=\"table-column-0-type\" value=\"country\"", html) && occursin("name=\"table-column-1-heading\" value=\"Description\"", html)
        @test occursin("name=\"table-cell-0-1\"", html) && occursin("A small country with stroopwafels", html)
        @test occursin("data-typed-table-cell=\"text\"", html) && occursin("data-typed-table-cell=\"country\"", html)
        # (what the form posts back is the same table)
        posted = Dict{String,String}("table-caption" => t.caption, "table-column-count" => "2", "table-row-count" => "2")
        for (i, c) in enumerate(t.columns)
            posted["table-column-$(i - 1)-type"] = JuangoCMS.block_name(c["block"]); posted["table-column-$(i - 1)-order"] = string(i - 1)
            posted["table-column-$(i - 1)-deleted"] = ""; posted["table-column-$(i - 1)-heading"] = c["heading"]
        end
        for (r, row) in enumerate(t.row_data)
            posted["table-row-$(r - 1)-order"] = string(r - 1); posted["table-row-$(r - 1)-deleted"] = ""
            for (ci, x) in enumerate(row["values"]); posted["table-cell-$(r - 1)-$(ci - 1)"] = x; end
        end
        @test get_prep_value(b, JuangoCMS.value_from_datadict(b, posted, nothing, "table")) == TB_DB_DATA
    end
end

@testset "wagtail typed_table_block: extract_references, the v3 API's conversion, saving" begin
    cms_block() do
        root = get(objects(Page); depth = 1)                                                     # test_extract_references
        p1 = add_child!(root, CmsTests.SimplePage(; title = "Test Page 1", slug = "test-page-1", content = "test"))
        p2 = add_child!(root, CmsTests.SimplePage(; title = "Test Page 2", slug = "test-page-2", content = "test"))
        b = TypedTableBlock([:rich_text => RichTextBlock(), :page => PageChooserBlock()])
        html = "<p>Some text <embed embedtype=\"image\" id=\"123\" format=\"left\" alt=\"Test image\" /> more text</p>"
        v = to_python(b, Dict("columns" => [Dict("type" => "rich_text", "heading" => "Description"), Dict("type" => "page", "heading" => "Link")],
                              "rows" => [Dict("values" => [html, p1.id]), Dict("values" => ["<p>Plain text</p>", p2.id])], "caption" => "Test table"))
        refs = extract_references(b, v)
        page_refs = [r for r in refs if r[1] === Page && startswith(r[3], "rows.item.values.1")]
        @test length(page_refs) == 2
        @test only([r for r in page_refs if startswith(r[4], "rows.0.")]) == (Page, string(p1.id), "rows.item.values.1", "rows.0.values.1")
        @test only([r for r in page_refs if startswith(r[4], "rows.1.")]) == (Page, string(p2.id), "rows.item.values.1", "rows.1.values.1")
        # (Wagtail's test looks for "rows.item.values.0." and checks only if it finds one: a rich text's references have no
        # path of their own, so here it's the cell's)
        image_refs = [r for r in refs if startswith(r[3], "rows.item.values.0")]
        @test length(image_refs) == 1 && image_refs[1][3:4] == ("rows.item.values.0", "rows.0.values.0") && image_refs[1][2] == "123"
        eb = TypedTableBlock([:rich_text => RichTextBlock()])                                       # test_extract_references_empty_table
        @test isempty(extract_references(eb, nothing))
        @test isempty(extract_references(eb, to_python(eb, Dict("columns" => [], "rows" => [], "caption" => ""))))

        # TestTypedTableBlockAPIv3.test_typed_table_rich_text_cell_is_converted (Wagtail's to_prep_block_value)
        sb = StreamBlock([:table => TypedTableBlock([:text => CharBlock(), :rich_text => RichTextBlock()])])
        item = only(JuangoCMS.sv3_prep_block_value(sb, [Dict("type" => "table", "value" => Dict(
            "columns" => [Dict("type" => "text", "heading" => "Oven"), Dict("type" => "rich_text", "heading" => "Notes")],
            "rows" => [Dict("values" => ["Fan", Dict("format" => "db_markdown", "content" => "Reduce **time**")])]))], "body", Any[]))
        text_cell, rich = only(item["value"]["rows"])["values"]
        @test text_cell == "Fan"
        @test occursin(r"^<p( data-block-key=\"\w+\")?>Reduce <b>time</b></p>$", rich)
        @test item["value"]["caption"] == ""
        # test_create_page_with_unknown_column_type_returns_422 (the conversion refuses it)
        @test_throws ValidationError JuangoCMS.sv3_prep_block_value(sb, [Dict("type" => "table", "value" => Dict(
            "columns" => [Dict("type" => "nope", "heading" => "Bad")], "rows" => [Dict("values" => ["x"])], "caption" => ""))], "body", Any[])

        # a page's typed table saved, read back and rendered; edited in the editor (test_create_page's and test_update_page's values)
        typed = Dict{String,Any}("columns" => Any[Dict{String,Any}("type" => "text", "heading" => "Name"), Dict{String,Any}("type" => "number", "heading" => "Amount")],
                                 "rows" => Any[Dict{String,Any}("values" => Any["Bread", 2]), Dict{String,Any}("values" => Any["Milk", 1])], "caption" => "Shopping")
        sp = add_child!(get(objects(Page); id = 2), TBT.TypedTableStreamPage(; title = "Stream page", body = [("typed_table", typed)]))
        sp = tb_reload(sp)
        tblock = JuangoCMS.child_block(stream_block(TBT.TypedTableStreamPage, :body), "typed_table")
        @test block_type(sp.body[1]) == "typed_table" && get_prep_value(tblock, sp.body[1].value) == typed
        @test occursin("<td>Bread</td>", tb_str(render(stream_block(TBT.TypedTableStreamPage, :body), sp.body)))
        c = Client(); cms_login(c)
        url = reverse_url("cmsadmin:edit"; page_id = sp.id)
        r = get(c, url)
        @test r.status == 200 && occursin("data-typed-table", text(r)) && occursin("value=\"Bread\"", text(r))
        d = Dict{String,String}("title" => "Stream page", "slug" => sp.slug, "body-count" => "1", "body-0-type" => "typed_table",
                                "body-0-deleted" => "", "body-0-order" => "0", "body-0-value-caption" => "Updated",
                                "body-0-value-column-count" => "3", "body-0-value-row-count" => "2",
                                "body-0-value-column-0-type" => "text", "body-0-value-column-0-order" => "1", "body-0-value-column-0-deleted" => "", "body-0-value-column-0-heading" => "Name",
                                "body-0-value-column-1-type" => "number", "body-0-value-column-1-order" => "0", "body-0-value-column-1-deleted" => "", "body-0-value-column-1-heading" => "Amount",
                                "body-0-value-column-2-type" => "text", "body-0-value-column-2-order" => "2", "body-0-value-column-2-deleted" => "", "body-0-value-column-2-heading" => "Notes",
                                "body-0-value-row-0-order" => "0", "body-0-value-row-0-deleted" => "",
                                "body-0-value-cell-0-0" => "Eggs", "body-0-value-cell-0-1" => "3", "body-0-value-cell-0-2" => "Free range",
                                "body-0-value-row-1-order" => "1", "body-0-value-row-1-deleted" => "",
                                "body-0-value-cell-1-0" => "Milk", "body-0-value-cell-1-1" => "1", "body-0-value-cell-1-2" => "",
                                "action-publish" => "action-publish")
        # (a required text cell left empty: the page isn't published, and the cell shows its error)
        r = post(c, url, d)
        @test r.status == 200 && occursin("This field is required.", text(r))
        d["body-0-value-cell-1-2"] = "Semi-skimmed"
        r = post(c, url, d)
        @test r.status == 302
        @test get_prep_value(tblock, tb_reload(sp).body[1].value) == Dict{String,Any}(
            "columns" => Any[Dict{String,Any}("type" => "number", "heading" => "Amount"), Dict{String,Any}("type" => "text", "heading" => "Name"),
                             Dict{String,Any}("type" => "text", "heading" => "Notes")],
            "rows" => Any[Dict{String,Any}("values" => Any[3, "Eggs", "Free range"]), Dict{String,Any}("values" => Any[1, "Milk", "Semi-skimmed"])],
            "caption" => "Updated")
        # (search: the typed table's words are the page's)
        @test "Eggs" in get_searchable_content(stream_block(TBT.TypedTableStreamPage, :body), tb_reload(sp).body)
    end
end
