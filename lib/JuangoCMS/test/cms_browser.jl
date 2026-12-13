# The CMS editor's script in a browser (blocks added, moved and deleted, rich text, nested streams, tabs, the image
# and document choosers, a snippet chooser): headless
# Chromium driven over the DevTools protocol by browser/editor.mjs. Opt-in (it needs chromium and node): JUANGO_BROWSER_TESTS=1.
# julia --project=test lib/JuangoCMS/test/cms_browser.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))      # (the Advert snippet)

module CmsBrowserTests
using Juango, JuangoCMS
@model struct BrowserStreamPage <: Page
    body = StreamField([:text => CharBlock(), :rich_text => RichTextBlock(),
                        :books => StreamBlock([:title => CharBlock(), :author => CharBlock()]),
                        :product => StructBlock([:name => CharBlock(), :price => CharBlock()]),
                        :photo => ImageChooserBlock(), :doc => DocumentChooserBlock(),
                        :advert => SnippetChooserBlock("cmstests.Advert")]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_browserstreampage")
end
@model struct BrowserInlinePage <: Page
    Meta(app_label = "cmstests", table = "cmstests_browserinlinepage")
end
@model struct BrowserInlineItem <: Orderable
    page = ParentalKey(BrowserInlinePage; related_name = :items, on_delete = :CASCADE)
    caption = CharField(max_length = 255)
    body = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_browserinlineitem")
end
JuangoCMS.content_panels(::Type{BrowserInlinePage}) = Panel[TitleFieldPanel(:title), InlinePanel(:items; label = "item", max_num = 3)]
end # module CmsBrowserTests

redirect_stdout(devnull) do
    ms = Any[CmsBrowserTests.BrowserStreamPage, CmsBrowserTests.BrowserInlinePage]
    Juango.sync_models!(Any[ms..., CmsBrowserTests.BrowserInlineItem]); append!(PORT_MODELS, Any[ms..., CmsBrowserTests.BrowserInlineItem])
    append!(CMS_EXTRA_TYPES, ms)
end

@testset "cms editor in a browser" begin
    # (autosave off: the checks below are of what the Save button saved, not of the edits after it)
    cms_block(; DEBUG = true, WAGTAIL_AUTOSAVE_INTERVAL = 0) do
        c = Client()
        cms_login(c)
        key = getfield(c, :cookies)[settings.SESSION_COOKIE_NAME]
        home = page_at("/home/")
        img = create(Image; title = "Browser kitten",
                     file = UploadedFile("kitten.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (200, 100, 50, 255))); content_type = "image/png"))
        doc = create(Document; title = "Browser report", file = UploadedFile("report.pdf", Vector{UInt8}("%PDF-1.4"); content_type = "application/pdf"))
        advert = create(CT.Advert; text = "Browser advert")
        port = let s = Juango.Sockets.listen(Juango.Sockets.localhost, 0)
            p = Int(Juango.Sockets.getsockname(s)[2]); close(s); p
        end
        server = runserver("127.0.0.1", port; block = false, quiet = true)
        try
            add = reverse_url("cmsadmin:add"; app = "cmstests", model = "browserstreampage", parent_page_id = home.id)
            add_inline = reverse_url("cmsadmin:add"; app = "cmstests", model = "browserinlinepage", parent_page_id = home.id)
            out = read(`node --experimental-websocket $(joinpath(@__DIR__, "browser", "editor.mjs")) http://127.0.0.1:$port $(settings.SESSION_COOKIE_NAME) $key $add $add_inline`, String)
            r = Juango.JSON.parse(strip(split(strip(out), '\n')[end]))
            (haskey(r, "error") || get(ENV, "SHOWBROWSER", "") != "") && @info "browser test" r
            @test get(r, "loaded", false) === true && get(r, "tabs", false) === true
            @test get(r, "added", false) === true && get(r, "moved", false) === true && get(r, "deleted", false) === true
            @test get(r, "richtext", false) === true
            @test get(r, "nested_prefix", false) === true && get(r, "nested_added", false) === true
            @test get(r, "saved", false) === true && get(r, "reshown", false) === true && get(r, "renumbered", false) === true
            @test get(r, "image_chosen", false) === true
            @test get(r, "richtext_image", false) === true
            @test get(r, "document_chosen", false) === true
            @test get(r, "richtext_document", false) === true
            @test get(r, "snippet_chosen", false) === true
            @test occursin("data-id=\"$(doc.id)\"", get(r, "richtext_value", ""))
            @test isempty(get(r, "errors", ["(no results)"]))
            page = specific(get(objects(Page); title = "Browser page"))
            @test get(r, "edit_path", "") == reverse_url("cmsadmin:edit"; page_id = page.id)
            body = latest_revision_as_object(page).body
            @test [block_type(ch) for ch in body] == ["text", "rich_text", "books", "product", "photo", "doc", "advert"]
            @test body[5].value isa Image && body[5].value.id == img.id
            @test body[6].value isa Document && body[6].value.id == doc.id
            @test body[7].value isa CT.Advert && body[7].value.id == advert.id
            @test body[1].value == "B" && body[2].value.source == "<p>Hi <b>there</b></p>"
            @test [block_type(ch) for ch in body[3].value] == ["title"] && body[3].value[1].value == "Dune"
            @test body[4].value["name"] == "Shoes" && body[4].value["price"] == "10"
            # an InlinePanel: three children added (B moved above A, C deleted), saved, shown again
            @test get(r, "inline_added", false) === true && get(r, "inline_richtext", false) === true
            @test get(r, "inline_moved", false) === true && get(r, "inline_deleted", false) === true && get(r, "inline_max", false) === true
            @test get(r, "inline_saved", false) === true && get(r, "inline_reshown", false) === true
            ipage = get(objects(CmsBrowserTests.BrowserInlinePage); title = "Inline page")
            items = collect(ipage.items)
            @test [i.caption for i in items] == ["B", "A"] && [i.sort_order for i in items] == [0, 1]
            @test items[1].body == "<p>Bee <b>body</b></p>"
        finally
            close(server)
        end
    end
end
