# JuangoCMS's document library (src/documents/models.jl, src/admin/documents.jl), with Wagtail's own tests ported:
# wagtail/documents/tests test_models.py, test_views.py (serving), test_blocks.py, test_rich_text.py,
# test_permissions.py, test_document_field.py and test_form_overrides.py. Wagtail's test classes are the testsets,
# their test methods comments. Left out, each noted where it would be: test_search.py (Elasticsearch's), custom document models, django-sendfile's backends, the deprecated
# permission_policy import, form class overrides (WAGTAILDOCS_DOCUMENT_FORM_BASE: Juango's forms aren't classes),
# draftail and deconstruct. test_collection_privacy.py is in cms_privacy.jl.
# The admin's views and the chooser are in cms_documents_admin.jl.
# julia --project=test lib/JuangoCMS/test/cms_documents.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- helpers (all named doc_: test files share one process) ----------------------------------------------------------

"Django's ContentFile(bytes) saved as `name` (Wagtail's `document.file.save(name, ContentFile(...))`)."
doc_upload(name = "test.txt", bytes = "A boring example document"; content_type = "text/plain") =
    UploadedFile(name, Vector{UInt8}(bytes); content_type = content_type)
"Wagtail's TestCase without the page fixture: the cms app and its root collection (made by the migrations there)."
doc_block(f; kw...) = cms_block(; fixture = false, kw...) do
    Juango.add_root!(Collection; name = "Root")
    f()
end
doc_root() = get(objects(Collection); depth = 1)
doc_perm(code) = get(objects(Juango.Permission); content_type = get_for_model(Document), codename = code)
"A group (named \"cmstest ...\": cms_block deletes those) with these document permissions at `collection`."
function doc_group(name; perms = (), collection = doc_root())
    g = create(Juango.Group; name = "cmstest " * name)
    foreach(p -> create(GroupCollectionPermission; group = g, collection = collection, permission = doc_perm(p)), perms)
    g
end
doc_serve_url(d, filename = d.filename) = reverse_url("wagtaildocs_serve"; document_id = string(d.id), document_filename = filename)
doc_serve_get(d; headers = Dict{String,String}()) = get(Client(), doc_serve_url(d); headers = headers)
doc_header(r, k) = Juango.getheader(r, k)

@testset "JuangoCMS: documents (#410)" begin

@testset "test_models: TestDocumentQuerySet" begin
    # (on the default search backend: the fallback, as the cmssearch app isn't installed here)
    doc_block() do
        # test_search_method
        document = create(Document; title = "Test document")
        @test [d.id for d in search(objects(Document), "Test")] == [document.id]
        delete!(document)
        # test_operators
        aaa = create(Document; title = "AAA Test document")
        zzz = create(Document; title = "ZZZ Test document")
        @test [d.id for d in search(objects(Document), "aaa test"; operator = "and")] == [aaa.id]
        @test sort([d.title for d in search(objects(Document), "aaa test"; operator = "or")]) == [aaa.title, zzz.title]
        # test_custom_ordering
        @test [d.id for d in search(order_by(objects(Document), "title"), "Test"; order_by_relevance = false)] == [aaa.id, zzz.id]
        @test [d.id for d in search(order_by(objects(Document), "-title"), "Test"; order_by_relevance = false)] == [zzz.id, aaa.id]
    end
end

@testset "test_models: TestDocumentPermissions" begin
    doc_block() do
        user = Juango.create_user("cmstest-user", "user@email.com")
        owner = Juango.create_user("cmstest-owner", "owner@email.com")
        editor = Juango.create_user("cmstest-docs-editor", "editor@email.com")
        # (Wagtail's "Editors" group, as its migrations give it the document permissions at the root)
        Juango.add!(editor.groups, doc_group("Editors"; perms = ("add_document", "change_document", "choose_document")))
        administrator = Juango.create_superuser("cmstest-administrator", "administrator@email.com")
        Juango.add!(owner.groups, doc_group("Document adders"; perms = ("add_document",)))
        document = create(Document; title = "Test document", uploaded_by_user = owner)
        try
            # test_administrator_can_edit, test_editor_can_edit, test_owner_can_edit, test_user_cant_edit
            @test is_editable_by_user(document, reload_user(administrator))
            @test is_editable_by_user(document, reload_user(editor))
            @test is_editable_by_user(document, reload_user(owner))
            @test !is_editable_by_user(document, reload_user(user))
        finally
            delete!(filter(objects(Juango.User); username__startswith = "cmstest-"))
        end
    end
end

@testset "test_models: TestDocumentFilenameProperties" begin
    doc_block() do
        document = create(Document; title = "Test document", file = doc_upload("sample_name.doc"))
        pdf_document = create(Document; title = "Test document", file = doc_upload("sample_name.pdf"))
        extensionless_document = create(Document; title = "Test document", file = doc_upload("sample_name"))
        # test_filename
        @test document.filename == "sample_name.doc" && pdf_document.filename == "sample_name.pdf"
        @test extensionless_document.filename == "sample_name"
        # test_file_extension
        @test document.file_extension == "doc" && pdf_document.file_extension == "pdf" && extensionless_document.file_extension == ""
        # test_content_type
        @test document.content_type == "application/msword" && pdf_document.content_type == "application/pdf"
        @test extensionless_document.content_type == "application/octet-stream"
        # test_file_hash
        @test get_file_hash(document) == "7d8c4778b182e4f3bd442408c64a6e22a4b0ed85"
        @test get_file_hash(pdf_document) == "7d8c4778b182e4f3bd442408c64a6e22a4b0ed85"
        @test get_file_hash(extensionless_document) == "7d8c4778b182e4f3bd442408c64a6e22a4b0ed85"
        # test_content_disposition
        @test document.content_disposition == "attachment; filename=sample_name.doc; filename*=UTF-8''sample_name.doc"
        @test pdf_document.content_disposition == "inline"
        @test extensionless_document.content_disposition == "attachment; filename=sample_name; filename*=UTF-8''sample_name"
        # (the settings that change them: WAGTAILDOCS_CONTENT_TYPES and WAGTAILDOCS_INLINE_CONTENT_TYPES)
        override_settings(; WAGTAILDOCS_CONTENT_TYPES = Dict("doc" => "text/plain"), WAGTAILDOCS_INLINE_CONTENT_TYPES = ["text/plain"]) do
            @test document.content_type == "text/plain" && document.content_disposition == "inline"
            @test pdf_document.content_disposition == "attachment; filename=sample_name.pdf; filename*=UTF-8''sample_name.pdf"
        end
        foreach(delete!, (document, pdf_document, extensionless_document))
    end
end

@testset "test_models: TestFilesDeletedForDefaultModels" begin
    doc_block() do
        # test_document_file_deleted_oncommit
        local document, filename
        Juango.atomic() do
            document = create(get_document_model(); title = "Test Image", file = doc_upload("test.png", "not really a png"))
            filename = document.file.name
            @test Juango.exists(document.file.storage, filename)
            delete!(document)
            @test Juango.exists(document.file.storage, filename)
        end
        @test !Juango.exists(document.file.storage, filename)
    end
    # TestFilesDeletedForCustomModels: no custom document models
end

@testset "test_models: TestDocumentValidateExtensions" begin
    doc_block(; WAGTAILDOCS_EXTENSIONS = ["pdf"]) do
        document_invalid = create(Document; title = "Test document", file = "test.doc")
        document_valid = create(Document; title = "Test document", file = "test.pdf")
        # test_create_doc_invalid_extension
        errors = model_errors(document_invalid)
        @test errors[:file][1] == "File extension “doc” is not allowed. Allowed extensions are: pdf."
        # test_create_doc_valid_extension
        @test isempty(model_errors(document_valid))
    end
end

@testset "test_models: TestGetDocumentModel" begin
    doc_block() do
        # test_custom_get_document_model, test_get_document_model_at_import_time, test_custom_get_document_model_string:
        # no custom document models
        # test_standard_get_document_model, test_standard_get_document_model_string
        @test get_document_model() === Document
        @test get_document_model_string() == "cms.Document"
        override_settings(; WAGTAILDOCS_DOCUMENT_MODEL = Document) do
            @test get_document_model() === Document
        end
        # test_unknown_get_document_model
        override_settings(; WAGTAILDOCS_DOCUMENT_MODEL = "tests.UnknownModel") do
            @test_throws Juango.ImproperlyConfigured get_document_model()
            @test get_document_model_string() == "tests.UnknownModel"
        end
        # test_invalid_get_document_model
        override_settings(; WAGTAILDOCS_DOCUMENT_MODEL = "invalid-string") do
            @test_throws Juango.ImproperlyConfigured get_document_model()
        end
    end
end

# --- test_views.py: serving ------------------------------------------------------------------------------------------

@testset "test_views: TestServeView" begin
    doc_block(; WAGTAILDOCS_SERVE_METHOD = nothing) do
        document = create(Document; title = "Test document", file_hash = "123456", file = doc_upload("serve_view.doc"))
        pdf_document = create(Document; title = "Test document", file_hash = "123456", file = doc_upload("serve_view.pdf"))
        # test_response_code
        @test doc_serve_get(document).status == 200
        # test_content_disposition_header, test_inline_content_disposition_header
        @test doc_header(doc_serve_get(document), "Content-Disposition") == "attachment; filename=\"$(document.filename)\""
        @test doc_header(doc_serve_get(pdf_document), "Content-Disposition") == "inline; filename=\"$(pdf_document.filename)\""
        # test_content_security_policy
        @test doc_header(doc_serve_get(document), "Content-Security-Policy") == "default-src 'none'"
        override_settings(; WAGTAILDOCS_BLOCK_EMBEDDED_CONTENT = false) do
            @test doc_header(doc_serve_get(document), "Content-Security-Policy") === nothing
        end
        # test_no_sniff_content_type
        @test doc_header(doc_serve_get(document), "X-Content-Type-Options") == "nosniff"
        # test_no_content_encoding_header_for_uncompressed_file
        for d in (document, pdf_document)
            @test doc_header(doc_serve_get(d), "Content-Encoding") === nothing
        end
        # test_content_length_header, test_content_type_header
        @test doc_header(doc_serve_get(document), "Content-Length") == "25"
        @test doc_header(doc_serve_get(document), "Content-Type") == "application/msword"
        # test_is_streaming_response (the view's own response: the test client reads a stream of known length at once)
        req = get(RequestFactory(), doc_serve_url(document))
        resp = JuangoCMS.document_serve(req; document_id = string(document.id), document_filename = document.filename)
        @test Juango.is_streaming(resp)
        Juango.consume_stream!(resp)
        # test_content
        @test text(doc_serve_get(document)) == "A boring example document"
        # test_document_served_fired
        calls = Any[]
        handler(sender; kw...) = push!(calls, (sender, kw[:instance]))
        Juango.connect!(document_served, handler; dispatch_uid = "doc_test_served")
        try
            doc_serve_get(document)
            @test length(calls) == 1 && calls[1][1] === Document && calls[1][2] == document
        finally
            Juango.disconnect!(document_served; dispatch_uid = "doc_test_served")
        end
        # test_with_nonexistent_document, test_with_incorrect_filename
        @test get(Client(), reverse_url("wagtaildocs_serve"; document_id = "1000", document_filename = "blahblahblah")).status == 404
        @test get(Client(), doc_serve_url(document, "incorrectfilename")).status == 404
        # test_has_etag_header
        @test doc_header(doc_serve_get(document), "ETag") == "\"123456\""
        # test_respects_if_match_header
        @test doc_serve_get(document; headers = Dict("If-Match" => "\"123456\"")).status == 200
        @test doc_serve_get(document; headers = Dict("If-Match" => "\"654321\"")).status == 412
        # test_respects_if_none_match_header
        @test doc_serve_get(document; headers = Dict("If-None-Match" => "\"123456\"")).status == 304
        @test doc_serve_get(document; headers = Dict("If-None-Match" => "\"654321\"")).status == 200
        # test_ignores_if_match_header_with_incorrect_filename, test_ignores_if_none_match_header_with_incorrect_filename
        for h in ("If-Match", "If-None-Match"), v in ("\"123456\"", "\"654321\"")
            @test get(Client(), doc_serve_url(document, "incorrectfilename"); headers = Dict(h => v)).status == 404
        end
        # (a before_serve_document hook's response is served instead)
        with_hook("before_serve_document", (d, r) -> HttpResponse("hooked"; status = 403)) do
            r = doc_serve_get(document)
            @test r.status == 403 && text(r) == "hooked"
        end
        foreach(delete!, (document, pdf_document))
    end
    # test_non_local_filesystem_headers, test_non_local_filesystem_inline_headers (a storage without local paths; Wagtail
    # mocks a document whose file has neither a path nor a URL: here an in-memory storage, served by the view)
    doc_block(; WAGTAILDOCS_SERVE_METHOD = "serve_view", STORAGES = Dict("default" => Dict(:BACKEND => :memory))) do
        document = create(Document; title = "Test document", file_hash = "123456", file = doc_upload("serve_view.doc", "file-like object"^10))
        pdf_document = create(Document; title = "Test document", file_hash = "123456", file = doc_upload("serve_view.pdf", "file-like object"^10))
        r = doc_serve_get(document)
        @test r.status == 200
        @test doc_header(r, "Content-Disposition") == "attachment; filename=$(document.filename); filename*=UTF-8''$(document.filename)"
        @test doc_header(r, "Content-Security-Policy") == "default-src 'none'" && doc_header(r, "X-Content-Type-Options") == "nosniff"
        @test doc_header(r, "Content-Length") == "160" && text(r) == "file-like object"^10
        r = doc_serve_get(pdf_document)
        @test r.status == 200 && doc_header(r, "Content-Disposition") == "inline"
        @test doc_header(r, "Content-Security-Policy") == "default-src 'none'" && doc_header(r, "X-Content-Type-Options") == "nosniff"
        foreach(delete!, (document, pdf_document))
    end
end

@testset "test_views: TestServeViewWithRedirect" begin
    doc_block(; WAGTAILDOCS_SERVE_METHOD = "redirect") do
        document = create(Document; title = "Test document", file = doc_upload("serve_view_with_redirect.doc"))
        # test_document_url_should_point_to_serve_view
        @test document.url == doc_serve_url(document)
        # test_redirect
        r = doc_serve_get(document)
        @test r.status == 302 && doc_header(r, "Location") == document.file.url
        delete!(document)
    end
end

@testset "test_views: TestDirectDocumentUrls" begin
    doc_block(; WAGTAILDOCS_SERVE_METHOD = "direct") do
        document = create(Document; title = "Test document", file = doc_upload("direct_document_urls.doc"))
        # test_url_should_point_directly_to_file_storage_url
        @test document.url == document.file.url
        # test_redirect
        r = get(Client(), doc_serve_url(document))
        @test r.status == 302 && doc_header(r, "Location") == document.file.url
        delete!(document)
    end
end

@testset "test_views: TestServeWithExternalStorage" begin
    # (Wagtail's DummyExternalStorage, a storage with URLs but no local paths: Juango's in-memory storage)
    doc_block(; WAGTAILDOCS_SERVE_METHOD = nothing, STORAGES = Dict("default" => Dict(:BACKEND => :memory))) do
        document = create(Document; title = "Test document", file = doc_upload("serve_with_external_storage.doc"))
        # test_document_url_should_point_to_serve_view
        @test document.url == doc_serve_url(document)
        # test_redirect
        r = get(Client(), doc_serve_url(document))
        @test r.status == 302 && doc_header(r, "Location") == document.file.url
        delete!(document)
    end
end

# TestServeViewWithSendfile: django-sendfile's backends (xsendfile, mod_wsgi, nginx) aren't ported

@testset "test_views: TestServeWithUnicodeFilename" begin
    doc_block(; WAGTAILDOCS_SERVE_METHOD = nothing) do
        filename = "docsالكاتدرا"
        document = create(Document; title = "Test document", file = doc_upload(filename))
        @test document.filename == filename
        # test_response_code
        r = get(Client(), doc_serve_url(document, filename))
        @test r.status == 200
        delete!(document)
    end
    # test_non_local_filesystem_unicode_content_disposition_header (in an in-memory storage, as above)
    doc_block(; WAGTAILDOCS_SERVE_METHOD = "serve_view", STORAGES = Dict("default" => Dict(:BACKEND => :memory))) do
        document = create(Document; title = "Test document", file = doc_upload("TÈST.doc", "file-like object"^10))
        @test document.filename == "TÈST.doc"
        r = get(Client(), doc_serve_url(document, "TÈST.doc"))
        @test r.status == 200
        cd = doc_header(r, "Content-Disposition")
        @test isascii(cd) && all(c -> UInt32(c) < 256, cd)
        delete!(document)
    end
end

# --- test_blocks.py ----------------------------------------------------------------------------------------------------

@testset "test_blocks: TestDocumentChooserBlock" begin
    doc_block() do
        # test_deconstruct: blocks aren't deconstructed (no migrations of StreamFields); the options are kept
        block = DocumentChooserBlock(; required = false)
        @test block_option(block, :required) == false
        # test_extract_references
        document = create(get_document_model(); title = "Test document", file = doc_upload())
        block = DocumentChooserBlock()
        @test extract_references(block, document) == [(Document, string(document.id), "", "")]
        @test isempty(extract_references(block, nothing))
        # (the block's value: the document, from its id, together for several; render_basic is a link)
        @test to_python(block, document.id) == document && to_python(block, string(document.id)) == document
        @test to_python(block, nothing) === nothing && get_prep_value(block, document) == document.id
        @test bulk_to_python(block, [document.id, nothing, 999999]) == [document, nothing, nothing]
        @test string(render_basic(block, document)) == "<a href=\"$(document.url)\">Test document</a>"
        @test render_basic(block, nothing) == ""
        @test_throws ValidationError clean(block, nothing)
        @test clean(DocumentChooserBlock(; required = false), nothing) === nothing
        delete!(document)
    end
end

# --- test_rich_text.py -------------------------------------------------------------------------------------------------

"Wagtail's test.json documents: 1, test.pdf, and 2, another_test.pdf."
function doc_fixture_documents()
    create(Document; id = 1, title = "test document", created_at = DateTime(2014, 1, 1, 12), file = "documents/test.pdf")
    create(Document; id = 2, title = "another test document", created_at = DateTime(2020, 1, 1, 12), file = "documents/another_test.pdf")
end

@testset "test_rich_text: TestEditorHtmlDocumentLinkHandler, TestFrontendDocumentLinkHandler" begin
    cms_block() do
        doc_fixture_documents()
        # test_get_db_attributes
        tag = JuangoCMS.parse_html_tree("<a data-id=\"test-id\">foo</a>").children[1]
        @test JuangoCMS.document_link_db_attributes(tag) == Dict("id" => "test-id")
        # test_expand_db_attributes_for_editor
        @test JuangoCMS.document_link_editor_tag(Dict("id" => 1)) == "<a data-linktype=\"document\" data-id=\"1\" href=\"/documents/1/test.pdf\">"
        # test_expand_db_attributes_for_editor_preserves_id_of_nonexistent_document
        @test JuangoCMS.document_link_editor_tag(Dict("id" => 0)) == "<a data-linktype=\"document\" data-id=\"0\">"
        # test_expand_db_attributes_for_editor_with_missing_id
        @test JuangoCMS.document_link_editor_tag(Dict{String,Any}()) == "<a data-linktype=\"document\">"
        # test_expand_db_attributes_for_frontend
        @test document_link_handler([Dict("id" => "1")]) == ["<a href=\"/documents/1/test.pdf\">"]
        # test_expand_db_attributes_document_does_not_exist
        @test document_link_handler([Dict("id" => "0")]) == ["<a>"]
        # test_expand_db_attributes_with_missing_id
        @test document_link_handler([Dict{String,String}()]) == ["<a>"]
        # test_extract_references (RichTextField().extract_references: the reference index's rich text extraction)
        @test collect(extract_references_from_rich_text("<a linktype=\"document\" id=\"1\">Link to a document</a>")) ==
              [(get_document_model(), "1", "", "")]
        # (the stored link expanded, and converted to and from the editor's HTML)
        @test expand_db_html("<p><a linktype=\"document\" id=\"2\">Report</a></p>") == "<p><a href=\"/documents/2/another_test.pdf\">Report</a></p>"
        conv = EditorHTMLConverter(nothing)
        @test from_database_format(conv, "<p><a linktype=\"document\" id=\"1\">x</a></p>") ==
              "<p><a data-linktype=\"document\" data-id=\"1\" href=\"/documents/1/test.pdf\">x</a></p>"
        @test to_database_format(conv, "<p><a data-linktype=\"document\" data-id=\"1\" href=\"/documents/1/test.pdf\">x</a></p>") ==
              "<p><a id=\"1\" linktype=\"document\">x</a></p>"
    end
    # TestEntityFeatureChooserUrls: draftail isn't ported (the editor's document tool is tested in cms_documents_admin.jl)
end

# --- test_permissions.py -----------------------------------------------------------------------------------------------

@testset "test_permissions: TestDocumentPermissions" begin
    doc_block() do
        # test_permissions_direct_import_deprecated: nothing deprecated
        # test_get_from_registry
        p = document_permission_policy()
        @test p isa CollectionOwnershipPermissionPolicy && p.model === get_document_model()
        # test_get_from_registry_with_custom_model: no custom document models
    end
end

# --- test_document_field.py --------------------------------------------------------------------------------------------

"Wagtail's get_test_file: a PDF upload of `size_bytes` bytes."
doc_sized_upload(size_bytes = 1024, name = "test.pdf") = UploadedFile(name, fill(UInt8('x'), size_bytes); content_type = "application/pdf")

@testset "test_document_field: TestWagtailDocumentField" begin
    doc_block() do
        # test_default_no_size_limit, test_large_file_passes_when_no_limit, test_no_help_text_when_no_limit
        @test DocumentFileField().max_upload_size === nothing
        @test check_document_file_size(DocumentFileField(), doc_sized_upload(100 * 1024 * 1024)) === nothing
        @test DocumentFileField().help_text == ""
        override_settings(; WAGTAILDOCS_MAX_UPLOAD_SIZE = 1024 * 1024) do
            # test_file_within_limit_passes
            @test check_document_file_size(DocumentFileField(), doc_sized_upload(512 * 1024)) === nothing
            # test_file_exceeding_limit_raises_validation_error
            e = try check_document_file_size(DocumentFileField(), doc_sized_upload(2 * 1024 * 1024)); nothing catch err; err end
            @test e isa ValidationError && e.code == "file_too_large"
            # test_error_message_contains_file_size
            @test occursin(JuangoCMS.cms_filesizeformat(2 * 1024 * 1024), JuangoCMS.messages_of(e)[1])
            # test_help_text_shown_when_limit_set
            @test occursin(JuangoCMS.cms_filesizeformat(1024 * 1024), DocumentFileField().help_text)
        end
        # test_none_setting_disables_limit
        override_settings(; WAGTAILDOCS_MAX_UPLOAD_SIZE = nothing) do
            @test check_document_file_size(DocumentFileField(), doc_sized_upload(100 * 1024 * 1024)) === nothing
        end
        # test_help_text_shows_formats
        override_settings(; WAGTAILDOCS_EXTENSIONS = ["pdf", "txt"]) do
            @test DocumentFileField().help_text == "Supported formats: PDF, TXT."
        end
        # test_help_text_shows_formats_and_size
        override_settings(; WAGTAILDOCS_MAX_UPLOAD_SIZE = 1024 * 1024, WAGTAILDOCS_EXTENSIONS = ["pdf", "txt"]) do
            @test occursin("Supported formats: PDF, TXT.", DocumentFileField().help_text)
            @test occursin(JuangoCMS.cms_filesizeformat(1024 * 1024), DocumentFileField().help_text)
        end
        # test_to_python_regression_valid_upload
        override_settings(; WAGTAILDOCS_EXTENSIONS = ["pdf"]) do
            valid = doc_sized_upload(1024, "test.pdf")
            @test JuangoCMS.to_python(DocumentFileField(), valid) === valid
        end
    end
end

# --- test_form_overrides.py --------------------------------------------------------------------------------------------

@testset "test_form_overrides: TestDocumentFormOverride" begin
    doc_block() do
        # test_get_document_base_form, test_get_document_form: Juango's forms aren't classes, so there's no base form to
        # override (WAGTAILDOCS_DOCUMENT_FORM_BASE); the form is document_form's
        # test_get_document_form_with_explicit_fields, test_get_document_form_with_explicit_fields_generator (with a
        # second collection: with only the root, the form leaves the collection out, as Wagtail's form does when bound)
        add_child!(doc_root(); name = "Evil plans")
        @test Set(f.name for f in document_form(Document; fields = [:title]).fields) == Set([:title, :collection])
        @test Set(f.name for f in document_form(Document; fields = (f for f in [:title])).fields) == Set([:title, :collection])
        # test_get_document_form_widgets (the tags the editor's AdminTagWidget; the file a FileInput)
        form = document_form(Document)
        fs = Dict(f.name => f for f in form.fields)
        @test fs[:tags].kind === :tags && fs[:tags].widget isa AdminTagWidget
        @test fs[:file].widget isa Juango.FileInput
        # test_tags_widget_with_custom_tag_model: no custom document models
        # test_tags_longer_than_max_characters (Wagtail's ['…'] is Python's str() of the list it posts: one tag here)
        long_value = "longtag"^20
        form = document_form(Document; data = Dict("title" => "Test Document", "tags" => long_value, "collection" => string(doc_root().id)))
        @test !Juango.is_valid(form)
        @test haskey(form.errors, :tags)
        @test form.errors[:tags][1] == "Tag(s) $long_value are over 100 characters."
        # test_overridden_base_form, test_get_overridden_document_form, test_get_overridden_document_multi_form,
        # test_get_overridden_document_form_widgets: no form classes to override
    end
end

end # testset
