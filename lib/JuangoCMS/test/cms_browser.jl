# The CMS editor's script in a browser (blocks added, moved, deleted, inserted, duplicated and collapsed with the block
# picker and its previews (#552), panels' client-side API, collapsing and MultipleChooserPanel (#559), rich text, nested streams, tabs, the image
# and document choosers, a snippet chooser, an InlinePanel's children added, moved, dragged and deleted) and the editing
# sessions' script (browser/sessions.mjs): headless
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
# (#559: a collapsed MultiFieldPanel and a MultipleChooserPanel of images)
@model struct BrowserPanelsPage <: Page
    intro = CharField(max_length = 255, blank = true)
    cost = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_browserpanelspage")
end
@model struct BrowserGalleryImage <: Orderable
    page = ParentalKey(BrowserPanelsPage; related_name = :gallery, on_delete = :CASCADE)
    image = ForeignKey(Image; on_delete = :CASCADE, related_name = "+")
    caption = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_browsergalleryimage")
end
JuangoCMS.content_panels(::Type{BrowserPanelsPage}) = Panel[TitleFieldPanel(:title), MultiFieldPanel([FieldPanel(:intro)]; heading = "More", classname = "collapsed"),
                                                           FieldPanel(:cost), MultipleChooserPanel(:gallery; chooser_field_name = :image, label = "image")]
# (#552: the stream editor)
@model struct BrowserBlocksPage <: Page
    body = StreamField([:heading => CharBlock(group = "Text", icon = "title"), :para => CharBlock(group = "Text"),
                        :person => StructBlock([:first_name => CharBlock(), :surname => CharBlock(), :email => EmailBlock(required = false)];
                                               label_format = "{surname}, {first_name}", form_layout = BlockGroup([:first_name, :surname]; settings = [:email])),
                        :quote => CharBlock(preview_template = "tests/custom_block_preview.html", preview_value = "Hmm", description = "A quote")]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_browserblockspage")
end
end # module CmsBrowserTests

redirect_stdout(devnull) do
    ms = Any[CmsBrowserTests.BrowserStreamPage, CmsBrowserTests.BrowserInlinePage, CmsBrowserTests.BrowserPanelsPage, CmsBrowserTests.BrowserBlocksPage]
    kids = Any[CmsBrowserTests.BrowserInlineItem, CmsBrowserTests.BrowserGalleryImage]
    Juango.sync_models!(Any[ms..., kids...]); append!(PORT_MODELS, Any[ms..., kids...])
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
            add_panels = reverse_url("cmsadmin:add"; app = "cmstests", model = "browserpanelspage", parent_page_id = home.id)
            add_blocks = reverse_url("cmsadmin:add"; app = "cmstests", model = "browserblockspage", parent_page_id = home.id)
            img2 = create(Image; title = "Browser puppy",
                          file = UploadedFile("puppy.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (20, 100, 50, 255))); content_type = "image/png"))
            out = read(`node --experimental-websocket $(joinpath(@__DIR__, "browser", "editor.mjs")) http://127.0.0.1:$port $(settings.SESSION_COOKIE_NAME) $key $add $add_inline $add_panels $add_blocks`, String)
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
            # then A dragged above B (the drag handle, #418) and saved again (the page isn't live: its rows too)
            @test get(r, "inline_dragged", false) === true && get(r, "inline_resaved", false) === true
            for items in (collect(ipage.items), collect(latest_revision_as_object(ipage).items))
                @test [i.caption for i in items] == ["A", "B"] && [i.sort_order for i in items] == [0, 1]
                @test items[2].body == "<p>Bee <b>body</b></p>"
            end
            # panels (#559): the client-side API, collapsing, the formset events and a MultipleChooserPanel
            @test get(r, "panels_api", false) === true && get(r, "panels_error", false) === true
            @test get(r, "panels_collapsed", false) === true && get(r, "panels_expanded", false) === true
            @test get(r, "formset_ready", false) === true && get(r, "formset_added", false) === true && get(r, "formset_removed", false) === true
            @test get(r, "multiple_chosen", false) === true && get(r, "panels_saved", false) === true
            ppage = get(objects(CmsBrowserTests.BrowserPanelsPage); title = "Panels page")
            prev = latest_revision_as_object(ppage)
            @test prev.intro == "Intro" && sort([g.image_id for g in prev.gallery]) == sort([img.id, img2.id])
            # the stream editor (#552): the picker, inserting, duplicating, collapsing, a struct's settings, a preview
            @test get(r, "picker_open", false) === true && get(r, "picker_closed", false) === true && get(r, "picker_at_insert", false) === true
            @test get(r, "inserted", false) === true && get(r, "duplicated", false) === true && get(r, "inserted_top", false) === true
            @test get(r, "settings_hidden", false) === true && get(r, "settings_shown", false) === true && get(r, "collapsed", false) === true
            haskey(r, "preview_debug") && @info "block preview in the browser" r["preview_debug"]
            @test get(r, "previewed", false) === true && get(r, "blocks_saved", false) === true
            bbody = latest_revision_as_object(get(objects(CmsBrowserTests.BrowserBlocksPage); title = "Blocks page")).body
            @test [(block_type(ch), ch.value isa AbstractDict ? ch.value["surname"] : ch.value) for ch in bbody] ==
                  [("heading", "Top"), ("heading", "A"), ("para", "B"), ("para", "B"), ("para", "C"), ("person", "Lovelace")]
            @test bbody[6].value["email"] == "ada@example.com" && length(unique([ch.id for ch in bbody])) == 6
        finally
            close(server)
        end
    end
end

@testset "editing sessions in a browser" begin
    # (the script after the editing sessions' form: it pings, shows the other sessions, says when there are unsaved
    # changes, and releases the session when the page is left; Wagtail's w-session controller)
    cms_block(; DEBUG = true, WAGTAIL_AUTOSAVE_INTERVAL = 0, WAGTAIL_EDITING_SESSION_PING_INTERVAL = 500) do
        c = Client()
        me = cms_login(c)
        key = getfield(c, :cookies)[settings.SESSION_COOKIE_NAME]
        advert = create(CT.Advert; text = "Session advert")
        other = cms_user("sx-es-other"; superuser = true)
        other.first_name = "Other"; other.last_name = "Editor"; save!(other)
        create(EditingSession; user_id = other.pk, content_type_id = get_for_model(CT.Advert).id, object_id = Juango.pk_string(advert),
               last_seen_at = timezone_now(), is_editing = true)
        port = let s = Juango.Sockets.listen(Juango.Sockets.localhost, 0)
            p = Int(Juango.Sockets.getsockname(s)[2]); close(s); p
        end
        server = runserver("127.0.0.1", port; block = false, quiet = true)
        try
            edit = sn_url(CT.Advert, "edit", advert)
            out = read(`node --experimental-websocket $(joinpath(@__DIR__, "browser", "sessions.mjs")) http://127.0.0.1:$port $(settings.SESSION_COOKIE_NAME) $key $edit "Other Editor"`, String)
            r = Juango.JSON.parse(strip(split(strip(out), '\n')[end]))
            (haskey(r, "error") || get(ENV, "SHOWBROWSER", "") != "") && @info "browser test" r
            @test get(r, "loaded", false) === true
            @test get(r, "other_shown", false) === true
            @test get(r, "repeated", false) === true
            @test get(r, "marked", false) === true && get(r, "pinged_on_change", false) === true
            @test isempty(get(r, "errors", ["(no results)"]))
            # (the user's session released; the other user's kept)
            ct = get_for_model(CT.Advert).id
            @test !exists(filter(objects(EditingSession); user_id = me.pk, content_type_id = ct))
            @test exists(filter(objects(EditingSession); user_id = other.pk, content_type_id = ct))
        finally
            close(server)
        end
    end
end

@testset "upload titles from file names in a browser (#481)" begin
    # (Wagtail's w-sync on the upload forms' file inputs: the title filled from the file's name, and the
    # wagtail:images-upload / wagtail:documents-upload events that may change it or stop it)
    cms_block(; DEBUG = true) do
        c = Client()
        cms_login(c)
        dir = mktempdir()
        png = joinpath(dir, "my-kitten_photo.png")
        write(png, JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (200, 100, 50, 255))))
        pdf = joinpath(dir, "annual.report.pdf")
        write(pdf, "%PDF-1.4")
        add_image, add_doc = reverse_url("cmsadmin:images_add"), reverse_url("cmsadmin:documents_add")
        title = "document.querySelector('#id_title').value"
        listen(js) = "(() => { document.addEventListener('wagtail:images-upload', function (event) { $js }); return true; })()"
        r = run_browser_steps(c, [
            Dict("name" => "loaded", "navigate" => add_image),
            Dict("name" => "chosen", "files" => [png], "selector" => "#id_file"),
            Dict("name" => "filled", "waitFor" => "$title === 'my-kitten_photo'"),
            # a listener changes the title, and sees the file's name and the title's maximum length
            Dict("name" => "loaded2", "navigate" => add_image),
            Dict("name" => "listening", "eval" => listen("window.seen = [event.detail.filename, event.detail.maxTitleLength, event.target.tagName]; " *
                                                         "event.detail.data.title = event.detail.data.title.replace(/[-_]/g, ' ').toUpperCase();")),
            Dict("name" => "chosen2", "files" => [png], "selector" => "#id_file"),
            Dict("name" => "changed", "waitFor" => "$title === 'MY KITTEN PHOTO'"),
            Dict("name" => "seen", "eval" => "window.seen"),
            # a title already typed stays
            Dict("name" => "loaded3", "navigate" => add_image),
            Dict("name" => "typed", "eval" => "(() => { document.querySelector('#id_title').value = 'Mine'; return true; })()"),
            Dict("name" => "chosen3", "files" => [png], "selector" => "#id_file"),
            Dict("name" => "waited", "waitFor" => "false", "ms" => 600),
            Dict("name" => "kept", "eval" => title),
            # a listener preventing the event: no title
            Dict("name" => "loaded4", "navigate" => add_image),
            Dict("name" => "preventing", "eval" => listen("window.prevented = true; event.preventDefault();")),
            Dict("name" => "chosen4", "files" => [png], "selector" => "#id_file"),
            Dict("name" => "prevented", "waitFor" => "window.prevented === true"),
            Dict("name" => "waited2", "waitFor" => "false", "ms" => 400),
            Dict("name" => "empty", "eval" => title),
            # documents: the same, with wagtail:documents-upload (only the last extension goes)
            Dict("name" => "loaded5", "navigate" => add_doc),
            Dict("name" => "doc_listening", "eval" => "(() => { document.addEventListener('wagtail:documents-upload', function (e) { window.doc_seen = e.detail.filename; }); return true; })()"),
            Dict("name" => "chosen5", "files" => [pdf], "selector" => "#id_file"),
            Dict("name" => "doc_filled", "waitFor" => "$title === 'annual.report'"),
            Dict("name" => "doc_seen", "eval" => "window.doc_seen"),
        ])
        @test get(r, "loaded", false) === true && get(r, "chosen", false) === true
        @test get(r, "filled", false) === true
        @test get(r, "changed", false) === true && get(r, "seen", nothing) == Any["my-kitten_photo.png", 255, "FORM"]
        @test get(r, "kept", "") == "Mine"
        @test get(r, "prevented", false) === true && get(r, "empty", nothing) == ""
        @test get(r, "doc_filled", false) === true && get(r, "doc_seen", "") == "annual.report.pdf"
        @test isempty(get(r, "errors", ["(no results)"]))
    end
end

@testset "multiple uploads in a browser (#576)" begin
    # (Wagtail's add-multiple.js: each chosen file uploaded in turn, titled from its name by way of the
    # wagtail:images-upload event, then its edit form shown, which saves and deletes it without leaving the page)
    cms_block(; DEBUG = true) do
        c = Client()
        cms_login(c)
        dir = mktempdir()
        a_bytes = JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (200, 100, 50, 255)))
        existing = create(Image; title = "Existing kitten", file = UploadedFile("existing.png", a_bytes; content_type = "image/png"))
        JuangoCMS.get_file_hash(existing)          # (so the same file uploaded again is a duplicate)
        before = Set(i.title for i in objects(Image))
        a, b, bad = joinpath(dir, "again.png"), joinpath(dir, "second_photo.png"), joinpath(dir, "notes.txt")
        write(a, a_bytes)
        write(b, JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(5, 2, (10, 20, 30, 255))))
        write(bad, "not an image")
        pdf = joinpath(dir, "annual.report.pdf")
        write(pdf, "%PDF-1.4")
        item(name) = "[...document.querySelectorAll('#upload-list > li')].find(li => li.querySelector('.left').textContent.includes('$name'))"
        r = run_browser_steps(c, [
            Dict("name" => "loaded", "navigate" => reverse_url("cmsadmin:images_add_multiple")),
            Dict("name" => "listening", "eval" => "(() => { window.seen = []; document.addEventListener('wagtail:images-upload', function (e) { " *
                                                  "window.seen.push(e.detail.filename); if (e.detail.filename === 'second_photo.png') e.detail.data.title = 'SECOND'; }); return true; })()"),
            Dict("name" => "chosen", "files" => [a, b, bad], "selector" => "#fileupload"),
            Dict("name" => "uploaded", "waitFor" => "document.querySelectorAll('#upload-list > li.upload-complete').length === 3 && " *
                                                    "document.querySelectorAll('#upload-list form').length === 2", "ms" => 15000),
            Dict("name" => "seen", "eval" => "window.seen"),
            Dict("name" => "states", "eval" => "['again.png', 'second_photo.png', 'notes.txt'].map(n => { const li = [...document.querySelectorAll('#upload-list > li')].find(l => l.querySelector('.left').textContent.includes(n)); " *
                                               "return ['upload-success', 'upload-duplicate', 'upload-failure'].filter(c => li.classList.contains(c)).join(); })"),
            Dict("name" => "bad_message", "eval" => "$(item("notes.txt")).querySelector('.error_messages').textContent"),
            Dict("name" => "second_title", "eval" => "$(item("second_photo")).querySelector('input[name\$=\"-title\"]').value"),
            # a duplicate: kept, its edit form shown
            Dict("name" => "kept", "eval" => "(() => { $(item("again.png")).querySelector('.confirm-upload').click(); " *
                                             "return $(item("again.png")).querySelector('input[name\$=\"-title\"]') !== null; })()"),
            # the second renamed and saved: it's taken off the list, with a message
            Dict("name" => "renamed", "eval" => "(() => { const f = $(item("second_photo")).querySelector('form'); " *
                                                "f.querySelector('input[name\$=\"-title\"]').value = 'Renamed'; f.requestSubmit(); return true; })()"),
            Dict("name" => "saved", "waitFor" => "document.querySelectorAll('#upload-list > li').length === 2 && " *
                                                 "(document.querySelector('ul.messages') || {}).textContent === 'Image updated.'"),
            # the duplicate deleted
            Dict("name" => "deleting", "eval" => "(() => { $(item("again.png")).querySelector('.delete').click(); return true; })()"),
            Dict("name" => "deleted", "waitFor" => "document.querySelectorAll('#upload-list > li').length === 1"),
            # documents: the same script, with wagtail:documents-upload
            Dict("name" => "doc_loaded", "navigate" => reverse_url("cmsadmin:documents_add_multiple")),
            Dict("name" => "doc_listening", "eval" => "(() => { document.addEventListener('wagtail:documents-upload', function (e) { window.doc_seen = e.detail.filename; }); return true; })()"),
            Dict("name" => "doc_chosen", "files" => [pdf], "selector" => "#fileupload"),
            Dict("name" => "doc_uploaded", "waitFor" => "document.querySelector('#upload-list > li.upload-success form') !== null", "ms" => 15000),
            Dict("name" => "doc_seen", "eval" => "window.doc_seen"),
        ])
        @test get(r, "loaded", false) === true && get(r, "chosen", false) === true
        @test get(r, "uploaded", false) === true
        @test get(r, "seen", nothing) == Any["again.png", "second_photo.png"]     # (not the file refused before uploading)
        @test get(r, "states", nothing) == Any["upload-duplicate", "upload-success", "upload-failure"]
        @test occursin("Not a supported image format", get(r, "bad_message", ""))
        @test get(r, "second_title", "") == "SECOND"
        @test get(r, "kept", false) === true && get(r, "saved", false) === true && get(r, "deleted", false) === true
        @test get(r, "doc_uploaded", false) === true && get(r, "doc_seen", "") == "annual.report.pdf"
        @test isempty(get(r, "errors", ["(no results)"]))
        @test setdiff(Set(i.title for i in objects(Image)), before) == Set(["Renamed"]) && "Existing kitten" in before
        @test [d.title for d in objects(Document)] == ["annual.report"]
    end
end

@testset "the admin's icon sprite in a browser (#480)" begin
    cms_block(; DEBUG = true) do
        c = Client()
        cms_login(c)
        home = reverse_url("cmsadmin:home")
        r = run_browser_steps(c, [
            Dict("name" => "loaded", "navigate" => home),
            Dict("name" => "sprite", "waitFor" => "document.querySelector('[data-sprite] symbol#icon-folder-open-inverse') !== null"),
            # an icon is drawn: its <use> finds the symbol, and it's 1em square
            Dict("name" => "drawn", "eval" => "(() => { const u = document.querySelector('#sidebar svg.icon'); const b = u.getBoundingClientRect(); " *
                                               "return b.width > 0 && b.width < 40 && u.querySelector('use').getAttribute('href') !== null; })()"),
            # the next page has it from the browser's store at once
            Dict("name" => "stored", "eval" => "localStorage.getItem('wagtail:spriteRevision') === $(Juango.JSON.json(JuangoCMS.icon_sprite_url()))"),
        ])
        @test get(r, "loaded", false) === true && get(r, "sprite", false) === true
        @test get(r, "drawn", false) === true && get(r, "stored", false) === true
        @test isempty(get(r, "errors", ["(no results)"]))
    end
end
