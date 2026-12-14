# Rich text input (src/admin/editor_html.jl's DbHTMLConverter and src/api/serializers.jl's convert_rich_text_input), with
# Wagtail's tests ported: wagtail/admin/tests/test_rich_text_db_html.py (all of it), test_rich_text_markdown.py's
# test_empty_image_format_dropped_and_reported and test_empty_media_url_dropped_and_reported, and
# wagtail/api/tests/test_rich_text_format.py's input tests (TestParseInput, TestConvertInput and TestMarkdownFormats'
# input ones). Their test classes are the testsets, their methods the inner ones. Differences, each noted where it is:
# `clean(converter, html)` is Wagtail's `converter.clean(html)`; assertHTMLEqual is an exact comparison of Juango's output.
# julia --project=test lib/JuangoCMS/test/cms_richtext_input.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

"The features of test_rich_text_db_html.py's FEATURES (the defaults, in another order)."
const SX_DBHTML_FEATURES = ["hr", "link", "bold", "italic", "h2", "h3", "h4", "ol", "ul", "image", "embed", "document-link"]
sx_dbclean(html, features = SX_DBHTML_FEATURES) = clean(DbHTMLConverter(features), html)
sx_removal_tuple(r) = (r.tag, r.action, r.reason)

@testset "TestDbHTMLConverterRoundTrip" begin
    @testset "test_clean_html_is_byte_stable" begin
        html = "<p>Hello <strong>world</strong></p>"
        cleaned, removals = sx_dbclean(html)
        @test cleaned == html
        @test isempty(removals)
    end
    @testset "test_page_link_reference_preserved" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"page\" id=\"3\">about</a></p>")
        @test cleaned == "<p><a id=\"3\" linktype=\"page\">about</a></p>"
        @test isempty(removals)
    end
    @testset "test_document_link_reference_preserved" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"document\" id=\"5\">spec</a></p>")
        @test cleaned == "<p><a id=\"5\" linktype=\"document\">spec</a></p>"
        @test isempty(removals)
    end
    @testset "test_external_link_preserved" begin
        cleaned, removals = sx_dbclean("<p><a href=\"https://wagtail.org/\">Wagtail</a></p>")
        @test cleaned == "<p><a href=\"https://wagtail.org/\">Wagtail</a></p>"
        @test isempty(removals)
    end
    @testset "test_image_embed_preserved" begin
        cleaned, removals = sx_dbclean("<embed embedtype=\"image\" id=\"9\" alt=\"A test image\" format=\"left\"/>")
        @test cleaned == "<embed alt=\"A test image\" embedtype=\"image\" format=\"left\" id=\"9\"/>"
        @test isempty(removals)
    end
    @testset "test_media_embed_preserved" begin
        cleaned, removals = sx_dbclean("<embed embedtype=\"media\" url=\"https://vimeo.com/1\"/>")
        @test cleaned == "<embed embedtype=\"media\" url=\"https://vimeo.com/1\"/>"
        @test isempty(removals)
    end
    @testset "test_full_document_round_trip" begin
        html = "<h2>Title</h2><p>Text with <b>bold</b> and <i>italic</i></p><ol><li>one</li><li>two</li></ol><hr/>"
        cleaned, removals = sx_dbclean(html)
        @test cleaned == html
        @test isempty(removals)
    end
end

@testset "TestDbHTMLConverterStripping" begin
    @testset "test_out_of_feature_element_unwrapped_and_reported" begin
        cleaned, removals = sx_dbclean("<h1>Big title</h1><p>text</p>")
        @test cleaned == "Big title<p>text</p>"
        @test length(removals) == 1
        removal = removals[1]
        @test removal isa RichTextRemoval
        @test removal.tag == "h1"
        @test removal.action == "unwrapped"
        @test removal.reason == "feature_disabled"
        @test removal.detail == "<h1>Big title</h1>"
    end
    @testset "test_feature_subset_enforced" begin
        cleaned, removals = sx_dbclean("<p><b>bold</b> <i>italic</i></p>", ["bold"])
        @test cleaned == "<p><b>bold</b> italic</p>"
        @test [r.tag for r in removals] == ["i"]
    end
    @testset "test_unknown_linktype_unwrapped_and_reported" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"ftp\" id=\"3\">x</a></p>")
        @test cleaned == "<p>x</p>"
        @test sx_removal_tuple.(removals) == [("a", "unwrapped", "unknown_linktype")]
    end
    @testset "test_unknown_embedtype_removed_and_reported" begin
        cleaned, removals = sx_dbclean("<p>before</p><embed embedtype=\"video\" id=\"1\"/><p>after</p>")
        @test cleaned == "<p>before</p><p>after</p>"
        @test sx_removal_tuple.(removals) == [("embed", "removed", "unknown_embedtype")]
    end
    @testset "test_disabled_entity_feature_is_reported" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"page\" id=\"3\">about</a></p>", ["bold"])
        @test cleaned == "<p>about</p>"
        @test [(r.action, r.reason) for r in removals] == [("unwrapped", "unknown_linktype")]
    end
    @testset "test_link_missing_id_unwrapped_and_reported" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"page\">about</a></p>")
        @test cleaned == "<p>about</p>"
        @test [(r.action, r.reason) for r in removals] == [("unwrapped", "missing_attribute")]
    end
    @testset "test_image_embed_missing_id_removed_and_reported" begin
        cleaned, removals = sx_dbclean("<embed embedtype=\"image\" alt=\"x\" format=\"left\"/>")
        @test cleaned == ""
        @test [(r.action, r.reason) for r in removals] == [("removed", "missing_attribute")]
    end
    @testset "test_dangling_page_id_preserved" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"page\" id=\"9999\">gone</a></p>")
        @test cleaned == "<p><a id=\"9999\" linktype=\"page\">gone</a></p>"
        @test isempty(removals)
    end
    @testset "test_div_normalised_to_p_without_report" begin
        cleaned, removals = sx_dbclean("<div>text</div>")
        @test cleaned == "<p>text</p>"
        @test isempty(removals)
    end
end

@testset "TestDbHTMLConverterSecurity" begin
    @testset "test_script_tag_never_survives" begin
        cleaned, removals = sx_dbclean("<p>x</p><script>alert(1)</script>")
        @test !occursin("<script", cleaned)
        @test [r.tag for r in removals] == ["script"]
    end
    @testset "test_unwrapped_script_body_with_markup_is_escaped" begin
        cleaned, removals = sx_dbclean("<p>x</p><script>document.write('<img src=x onerror=alert(1)>')</script>")
        @test !occursin("<script", cleaned)
        @test !occursin("<img", cleaned)
        @test occursin("&lt;img src=x onerror=alert(1)&gt;", cleaned)
        @test [r.tag for r in removals] == ["script"]
    end
    @testset "test_event_handler_attributes_dropped" begin
        cleaned, removals = sx_dbclean("<p onclick=\"alert(1)\">x</p>")
        @test cleaned == "<p>x</p>"
        @test isempty(removals)
    end
    @testset "test_javascript_href_dropped" begin
        cleaned, removals = sx_dbclean("<p><a href=\"javascript:alert(1)\">x</a></p>")
        @test cleaned == "<p><a>x</a></p>"
    end
    @testset "test_obfuscated_javascript_href_dropped" begin
        cleaned, _ = sx_dbclean("<p><a href=\"jav\tascript:alert(1)\">x</a></p>")
        @test cleaned == "<p><a>x</a></p>"
    end
    @testset "test_entity_link_surplus_attributes_dropped" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"page\" id=\"3\" class=\"evil\" href=\"https://x.test/\">a</a></p>")
        @test cleaned == "<p><a id=\"3\" linktype=\"page\">a</a></p>"
        @test isempty(removals)
    end
    @testset "test_malformed_html_does_not_raise" begin
        cleaned, removals = sx_dbclean("<p>unclosed <b>bold")
        @test cleaned == "<p>unclosed <b>bold</b></p>"
    end
    @testset "test_disallowed_tag_inside_link" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"page\" id=\"2\">Nothing to <!-- x --><img src=\"x\" onerror=\"alert(document.domain)\"> see here</a></p>")
        @test cleaned == "<p><a id=\"2\" linktype=\"page\">Nothing to  see here</a></p>"
        @test [r.tag for r in removals] == ["img"]
    end
end

@testset "TestDbHTMLConverterDefaults" begin
    @testset "test_none_features_uses_registry_defaults" begin
        cleaned, removals = clean(DbHTMLConverter(nothing), "<p><b>x</b></p><h1>y</h1>")
        @test cleaned == "<p><b>x</b></p>y"
        @test [r.tag for r in removals] == ["h1"]
    end
end

@testset "TestDbHTMLConverterNestedContent" begin
    @testset "test_script_inside_unknown_linktype_link_is_stripped" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"evil\"><script>alert(1)</script></a></p>")
        @test cleaned == "<p>alert(1)</p>"
        @test sx_removal_tuple.(removals) == [("a", "unwrapped", "unknown_linktype"), ("script", "unwrapped", "feature_disabled")]
    end
    @testset "test_img_onerror_inside_unknown_linktype_link_is_stripped" begin
        cleaned, removals = sx_dbclean("<p><a linktype=\"evil\"><img src=x onerror=alert(1)></a></p>")
        @test cleaned == "<p></p>"
        @test !occursin("onerror", cleaned)
        @test [(r.tag, r.reason) for r in removals] == [("a", "unknown_linktype"), ("img", "feature_disabled")]
    end
    @testset "test_unknown_linktype_inside_feature_disabled_element" begin
        cleaned, removals = sx_dbclean("<h1><a linktype=\"evil\"><script>alert(1)</script></a></h1>")
        @test cleaned == "alert(1)"
        @test [(r.tag, r.reason) for r in removals] == [("h1", "feature_disabled"), ("a", "unknown_linktype"), ("script", "feature_disabled")]
    end
    @testset "test_embed_without_embedtype_unwrapped_and_reported" begin
        cleaned, removals = sx_dbclean("<p>x</p><embed/>")
        @test cleaned == "<p>x</p>"
        @test sx_removal_tuple.(removals) == [("embed", "unwrapped", "feature_disabled")]
    end
    @testset "test_repeated_clean_does_not_accumulate_removals" begin
        converter = DbHTMLConverter(SX_DBHTML_FEATURES)
        clean(converter, "<h1>first</h1>")
        cleaned, removals = clean(converter, "<h1>second</h1>")
        @test cleaned == "second"
        @test length(removals) == 1
        @test removals[1].detail == "<h1>second</h1>"
    end
end

@testset "TestMarkdownToDbHtml (the removal reports)" begin
    conv(md) = to_database_format(MarkdownConverter(), md)
    @testset "test_empty_image_format_dropped_and_reported" begin
        html = conv("![a](wagtail://image?id=42&format=)")
        @test !occursin("format=\"\"", html)
        cleaned, removals = clean(DbHTMLConverter(), html)
        @test !occursin("<embed", cleaned)
        @test any(r -> r.tag == "embed" && r.reason == "missing_attribute", removals)
    end
    @testset "test_empty_media_url_dropped_and_reported" begin
        html = conv("![a](wagtail://media?url=)")
        @test !occursin("url=\"\"", html)
        cleaned, removals = clean(DbHTMLConverter(), html)
        @test !occursin("<embed", cleaned)
        @test any(r -> r.tag == "embed" && r.reason == "missing_attribute", removals)
    end
end

@testset "TestParseInput" begin
    @testset "test_plain_string_is_db_html" begin
        @test parse_rich_text_input("<p>x</p>") == ("db_html", "<p>x</p>")
    end
    @testset "test_envelope" begin
        @test parse_rich_text_input(Dict("format" => "db_html", "content" => "<p>x</p>")) == ("db_html", "<p>x</p>")
    end
    @testset "test_envelope_format_defaults_to_db_html" begin
        @test parse_rich_text_input(Dict("content" => "<p>x</p>")) == ("db_html", "<p>x</p>")
    end
    @testset "test_unknown_format_raises" begin
        e = try parse_rich_text_input(Dict("format" => "markdown", "content" => "# Hi")); nothing catch err; err end
        @test e isa RichTextFormatError
        @test occursin("markdown", sprint(showerror, e)) && occursin("db_html", sprint(showerror, e))
    end
    @testset "test_missing_content_raises" begin
        @test_throws RichTextFormatError parse_rich_text_input(Dict("format" => "db_html"))
    end
    @testset "test_non_string_content_raises" begin
        @test_throws RichTextFormatError parse_rich_text_input(Dict("format" => "db_html", "content" => 42))
    end
    @testset "test_other_types_raise" begin
        @test_throws RichTextFormatError parse_rich_text_input(["<p>x</p>"])
    end
end

@testset "TestConvertInput" begin
    @testset "test_plain_string_is_sanitised" begin
        cleaned, removals = convert_rich_text_input("<p><b>x</b></p><script>alert(1)</script>"; features = ["bold"])
        @test cleaned == "<p><b>x</b></p>alert(1)"
        @test [r.tag for r in removals] == ["script"]
    end
    @testset "test_envelope_is_sanitised" begin
        cleaned, removals = convert_rich_text_input(Dict("format" => "db_html", "content" => "<h1>T</h1>"); features = ["bold"])
        @test cleaned == "T"
        @test length(removals) == 1
    end
    @testset "test_unknown_format_raises" begin
        @test_throws RichTextFormatError convert_rich_text_input(Dict("format" => "html", "content" => "<p>x</p>"))
    end
    @testset "test_features_none_uses_registry_defaults" begin
        cleaned, removals = convert_rich_text_input("<p><b>x</b></p>")
        @test cleaned == "<p><b>x</b></p>"
        @test isempty(removals)
    end
end

@testset "TestMarkdownFormats (input)" begin
    @testset "test_markdown_rejected_as_input" begin
        @test_throws RichTextFormatError parse_rich_text_input(Dict("format" => "markdown", "content" => "# hi"))
    end
    @testset "test_db_markdown_input_converted_and_sanitised" begin
        db_html, removals = convert_rich_text_input(Dict("format" => "db_markdown", "content" => "# Title\n\n<script>alert(1)</script>"))
        @test !occursin("<script", db_html)
        @test any(r -> r.tag == "h1" && r.reason == "feature_disabled", removals)
    end
    @testset "test_db_markdown_input_respects_field_features" begin
        db_html, removals = convert_rich_text_input(Dict("format" => "db_markdown", "content" => "[x](https://example.com/)"); features = ["bold"])
        @test !occursin("<a", db_html)
    end
    @testset "a bad reference is a RichTextFormatError with its line (Juango's)" begin
        e = try convert_rich_text_input(Dict("format" => "db_markdown", "content" => "x\n\n[x](wagtail://page?id=no)")); nothing catch err; err end
        @test e isa RichTextFormatError && startswith(sprint(showerror, e), "Invalid Markdown in rich text at line 3: ")
    end
end
