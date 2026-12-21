# Reading Word documents (#320): docx_to_html, as Python's mammoth. The documents are built here from their XML.
# julia --project=test test/docx.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

const DOCX_NS = """xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture\""""
docx_p(text; style = nothing, num = nothing, runs = nothing) =
    "<w:p>" * (style === nothing && num === nothing ? "" : "<w:pPr>" * (style === nothing ? "" : "<w:pStyle w:val=\"$style\"/>") *
               (num === nothing ? "" : "<w:numPr><w:ilvl w:val=\"$(num[2])\"/><w:numId w:val=\"$(num[1])\"/></w:numPr>") * "</w:pPr>") *
    something(runs, "<w:r><w:t xml:space=\"preserve\">$text</w:t></w:r>") * "</w:p>"
function make_docx(body; rels = "", media = Pair{String,Vector{UInt8}}[])
    doc = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<w:document $DOCX_NS><w:body>$body<w:sectPr/></w:body></w:document>"""
    styles = """<?xml version="1.0"?><w:styles $DOCX_NS>
      <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style>
      <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/></w:style>
      <w:style w:type="paragraph" w:styleId="Titre"><w:name w:val="Title"/></w:style>
      <w:style w:type="paragraph" w:styleId="CodeBlock"><w:name w:val="Code Block"/></w:style>
      <w:style w:type="paragraph" w:styleId="Fancy"><w:name w:val="Fancy"/></w:style></w:styles>"""
    numbering = """<?xml version="1.0"?><w:numbering $DOCX_NS>
      <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl><w:lvl w:ilvl="1"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
      <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
      <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num></w:numbering>"""
    relsxml = """<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">$rels</Relationships>"""
    Juango.zip_bytes(vcat(["[Content_Types].xml" => Vector{UInt8}(codeunits("<Types/>")),
                           "word/document.xml" => Vector{UInt8}(codeunits(doc)), "word/styles.xml" => Vector{UInt8}(codeunits(styles)),
                           "word/numbering.xml" => Vector{UInt8}(codeunits(numbering)),
                           "word/_rels/document.xml.rels" => Vector{UInt8}(codeunits(relsxml))], media); deflate = true)
end
h(body; kw...) = string(docx_to_html(make_docx(body); kw...).html)

@testset "docx_to_html (mammoth) (#320)" begin
    # paragraphs, headings by style name (the id doesn't matter), escaping, empty paragraphs dropped
    @test h(docx_p("Report"; style = "Titre") * docx_p("Intro"; style = "Heading1") * docx_p("a &lt; b &amp; c") * docx_p("")) ==
          "<h1>Report</h1><h1>Intro</h1><p>a &lt; b &amp; c</p>"
    @test h(docx_p("Sub"; style = "Heading2")) == "<h2>Sub</h2>"
    # runs: bold, italic, underline, strike, superscript; neighbouring runs merged; whitespace kept; tabs and breaks
    runs = """<w:r><w:rPr><w:b/></w:rPr><w:t>bold</w:t></w:r><w:r><w:rPr><w:b/><w:i/></w:rPr><w:t xml:space="preserve"> both</w:t></w:r>""" *
           """<w:r><w:t xml:space="preserve"> </w:t></w:r><w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t>u</w:t></w:r>""" *
           """<w:r><w:rPr><w:strike/></w:rPr><w:t>s</w:t></w:r><w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>2</w:t></w:r>""" *
           """<w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t>plain</w:t><w:br/><w:t>next</w:t><w:tab/><w:t>x</w:t></w:r>"""
    @test h(docx_p(""; runs = runs)) == "<p><strong>bold<em> both</em></strong> <u>u</u><s>s</s><sup>2</sup>plain<br>next\tx</p>"
    # deleted text is left out, inserted text kept
    @test h(docx_p(""; runs = """<w:ins><w:r><w:t>new</w:t></w:r></w:ins><w:del><w:r><w:delText>old</w:delText></w:r></w:del>""")) == "<p>new</p>"
    # lists: bullets and numbers, nested by level, two lists one after the other
    lists = docx_p("one"; num = (1, 0)) * docx_p("one.a"; num = (1, 1)) * docx_p("one.b"; num = (1, 1)) * docx_p("two"; num = (1, 0)) *
            docx_p("after") * docx_p("first"; num = (2, 0)) * docx_p("second"; num = (2, 0))
    @test h(lists) == "<ul><li>one<ol><li>one.a</li><li>one.b</li></ol></li><li>two</li></ul><p>after</p><ol><li>first</li><li>second</li></ol>"
    # links: external through the relationships, anchors, a javascript: link kept as text
    rels = """<Relationship Id="rId5" Type="hyperlink" Target="https://example.com/a?b=1&amp;c=2" TargetMode="External"/>""" *
           """<Relationship Id="rId6" Type="hyperlink" Target="javascript:alert(1)" TargetMode="External"/>""" *
           """<Relationship Id="rId7" Type="image" Target="media/image1.png"/>"""
    links = docx_p(""; runs = """<w:hyperlink r:id="rId5"><w:r><w:t>site</w:t></w:r></w:hyperlink> <w:hyperlink w:anchor="sec2"><w:r><w:t>below</w:t></w:r></w:hyperlink><w:hyperlink r:id="rId6"><w:r><w:t>bad</w:t></w:r></w:hyperlink>""")
    @test string(docx_to_html(make_docx(links; rels = rels)).html) ==
          "<p><a href=\"https://example.com/a?b=1&amp;c=2\">site</a><a href=\"#sec2\">below</a>bad</p>"
    # tables, with merged cells
    tc(t; span = 1, vm = nothing) = "<w:tc><w:tcPr>" * (span > 1 ? "<w:gridSpan w:val=\"$span\"/>" : "") *
                                    (vm === nothing ? "" : vm == "restart" ? "<w:vMerge w:val=\"restart\"/>" : "<w:vMerge/>") * "</w:tcPr>" *
                                    docx_p(t) * "</w:tc>"
    tbl = "<w:tbl><w:tr>" * tc("A"; vm = "restart") * tc("B") * tc("C") * "</w:tr><w:tr>" * tc(""; vm = "continue") * tc("wide"; span = 2) *
          "</w:tr></w:tbl>"
    @test h(tbl) == "<table><tr><td rowspan=\"2\"><p>A</p></td><td><p>B</p></td><td><p>C</p></td></tr><tr><td colspan=\"2\"><p>wide</p></td></tr></table>"
    # pictures: inside the HTML, through a function, or left out; with their alt text
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3]
    pic = docx_p(""; runs = """<w:r><w:drawing><wp:inline><wp:docPr id="1" name="Picture 1" descr="A plate"/><a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rId7"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>""")
    d = make_docx(pic; rels = rels, media = ["word/media/image1.png" => png])
    @test string(docx_to_html(d).html) == "<p><img src=\"data:image/png;base64,$(Juango.base64encode(png))\" alt=\"A plate\"></p>"
    saved = []
    @test string(docx_to_html(d; images = (b, ct, name) -> (push!(saved, (b, ct, name)); "/media/$name")).html) ==
          "<p><img src=\"/media/image1.png\" alt=\"A plate\"></p>"
    @test saved == [(png, "image/png", "image1.png")]
    @test string(docx_to_html(d; images = nothing).html) == ""
    # styles: unknown ones are paragraphs with a message; style_map maps by name, any case
    r = docx_to_html(make_docx(docx_p("x"; style = "Fancy") * docx_p("y"; style = "CodeBlock")))
    @test string(r.html) == "<p>x</p><p>y</p>"
    @test r.messages == ["an unrecognised paragraph style 'fancy' (shown as <p>)", "an unrecognised paragraph style 'code block' (shown as <p>)"]
    @test h(docx_p("y"; style = "CodeBlock"); style_map = Dict("Code Block" => "pre")) == "<pre>y</pre>"
    @test docx_to_html(make_docx(docx_p("y"))).html isa SafeString
    @test_throws ArgumentError docx_to_html(Juango.zip_bytes(["a.txt" => UInt8[0x61]]))
    @test_throws ArgumentError docx_to_html(UInt8[1, 2, 3])
end

# (#601) the zip through ZipArchives.jl, the XML through libxml2 (EzXML.jl)
@testset "docx: zip and XML through packages (#601)" begin
    z = Juango.zip_bytes(["a.txt" => zeros(UInt8, 1_000_000), "b.txt" => Vector{UInt8}("hi")]; deflate = true)
    @test length(z) < 10_000 && Juango.unzip_entries(z; want = ==("b.txt")) == Dict("b.txt" => Vector{UInt8}("hi"))
    @test_throws ArgumentError Juango.unzip_entries(z; max_size = 1000)              # (an entry inflating past the cap: #349)
    @test length(Juango.unzip_entries(z)["a.txt"]) == 1_000_000
    @test_throws ArgumentError Juango.unzip_entries(UInt8[1, 2, 3])
    # a document with a DTD is refused (entity expansion), and so is XML that isn't well-formed
    doctype = """<?xml version="1.0"?><!DOCTYPE w:document [<!ENTITY a "aaaaaaaaaa">]><w:document $DOCX_NS><w:body><w:p><w:r><w:t>&a;</w:t></w:r></w:p></w:body></w:document>"""
    @test_throws ArgumentError docx_to_html(Juango.zip_bytes(["word/document.xml" => Vector{UInt8}(codeunits(doctype))]))
    @test_throws ArgumentError docx_to_html(Juango.zip_bytes(["word/document.xml" => Vector{UInt8}("<w:document $DOCX_NS><w:body>")]))
    # a prefix other than w: for WordprocessingML still reads (names come from the namespaces)
    odd = replace("""<x:document $DOCX_NS><x:body><x:p><x:r><x:t>hi</x:t></x:r></x:p></x:body></x:document>""", "xmlns:w=" => "xmlns:x=")
    @test string(docx_to_html(Juango.zip_bytes(["word/document.xml" => Vector{UInt8}(codeunits(odd))])).html) == "<p>hi</p>"
end

# (#349) a character reference past Unicode's range is U+FFFD, not an error
@testset "xml character references out of range" begin
    @test Juango.xml_unescape("a&#99999999;b&#xD800;c&#65;") == "a�b�cA"
end
