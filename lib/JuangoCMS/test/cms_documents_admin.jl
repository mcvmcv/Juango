# The document library's admin (src/admin/documents.jl), with Wagtail's own tests ported: wagtail/documents/tests/
# test_admin_views.py (the listing, adding, editing and deleting documents, the multiple uploader, the chooser and its
# upload, and what limited permissions allow) and test_document_chooser.py, plus the editor's document choosers (a
# DocumentChooserBlock, a ForeignKey to a document, the rich text editor's document tool). Wagtail's test classes are the
# testsets, their test methods comments. Left out, each noted where it would be (as for images): bulk actions (in cms_bulk_actions.jl), custom
# document models, the UploadedFile flow of the multiple uploader, exact query counts and draftail.js.
# julia --project=test lib/JuangoCMS/test/cms_documents_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsDocumentTests
using Juango, JuangoCMS
@model struct DocLinkPage <: Page
    link_document = ForeignKey(Document; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    body = StreamField([:doc => DocumentChooserBlock(), :text => RichTextBlock()]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_doclinkpage")
end
JuangoCMS.content_panels(::Type{DocLinkPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:link_document), FieldPanel(:body)]
end # module CmsDocumentTests

redirect_stdout(devnull) do
    ms = Any[CmsDocumentTests.DocLinkPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

# --- helpers (all named doc_: test files share one process) -----------------------------------------------------------

"Wagtail's get_test_document_file: a text file, test.txt."
doc_test_file(name = "test.txt", bytes = "A boring example document") = UploadedFile(name, Vector{UInt8}(bytes); content_type = "text/plain")
doc_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
doc_json(r) = Juango.JSON.parse(text(r))
doc_field_errors(form, field) = String[string(e) for e in get(form.errors, Symbol(field), String[])]
"Django's assertRedirects (without fetching the target)."
doc_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url
"Wagtail's permission_denied: a redirect to the dashboard, with a message."
doc_denied(c, r) = doc_redirects(r, doc_url("home")) && "Sorry, you do not have permission to access this area." in cms_messages(c, r)
doc_root_collection() = get(objects(Collection); depth = 1)
doc_collection(name; parent = doc_root_collection()) = add_child!(parent; name = name)
"A model permission: `access_admin`, or one of the document's (`add_document`, `change_document`, `choose_document`, ...)."
doc_admin_perm(code) = code == "access_admin" ? get(objects(Juango.Permission); codename = "access_admin") :
                       get(objects(Juango.Permission); content_type = get_for_model(Document), codename = code)
"A group (named \"cmstest ...\": cms_block deletes those) with model permissions and document permissions at collections."
function doc_admin_group(name; perms = (), collection_perms = ())
    g = create(Juango.Group; name = "cmstest " * name)
    foreach(p -> Juango.add!(g.permissions, doc_admin_perm(p)), perms)
    foreach(((c, p),) -> create(GroupCollectionPermission; group = g, collection = c, permission = doc_admin_perm(p)), collection_perms)
    g
end
"Wagtail's create_user (\"doca-<name>\"), in these groups, with these model permissions."
function doc_admin_user(name; groups = (), perms = ())
    u = Juango.create_user("doca-" * name, name * "@example.com")
    foreach(g -> Juango.add!(u.groups, g), groups)
    foreach(p -> Juango.add!(u.user_permissions, doc_admin_perm(p)), perms)
    u
end
doc_admin_client(u) = (c = Client(); force_login!(c, u); c)
"Wagtail's `self.login()`: a client and its superuser."
doc_login() = (c = Client(); u = cms_login(c); (c, u))
"Wagtail's `self.user.is_superuser = False; self.user.user_permissions.add(access_admin)`."
function doc_demote!(u)
    u.is_superuser = false
    save!(u)
    Juango.add!(u.user_permissions, doc_admin_perm("access_admin"))
    u
end
"Wagtail's TestCase without a fixture: the cms app, its root collection, the root and home pages and the default site."
function doc_admin_block(f; kw...)
    cms_block(; fixture = false, kw...) do
        try
            Juango.add_root!(Collection; name = "Root")
            ct = get_for_model(Page)
            create(Page; title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id, path = "0001", depth = 1,
                   numchild = 1, url_path = "/")
            home = create(Page; title = "Welcome to your new JuangoCMS site!", draft_title = "Welcome to your new JuangoCMS site!",
                          slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0, url_path = "/home/")
            create(JuangoCMS.Site; hostname = "localhost", root_page_id = home.id, is_default_site = true)
            JuangoCMS.clear_site_root_paths_cache!()
            f()
        finally
            delete!(filter(objects(Juango.User); username__startswith = "doca-"))
        end
    end
end
"Wagtail's make_docs: 50 documents, \"Test 0\" to \"Test 49\"."
doc_make_docs() = for i in 0:49
    create(Document; title = "Test $i")
end
doc_index(c, params = Dict{String,Any}()) = get(c, doc_url("documents_index"); data = params)
"Django's urlencode({k: v}) of one value (everything but unreserved characters escaped)."
doc_urlencode(k, v) = k * "=" * join(c in "-._~" || ('a' <= c <= 'z') || ('A' <= c <= 'Z') || ('0' <= c <= '9') ? string(c) :
                                     join("%" * uppercase(string(b; base = 16, pad = 2)) for b in codeunits(string(c))) for c in v)
const DOC_COLLECTION_LABEL = "<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">"

# (BeautifulSoup's select, on JuangoCMS's HTML tree: tags, .classes, #ids, [attr] and [attr=value], and descendants)
doc_soup(html) = JuangoCMS.parse_html_tree(String(html))
doc_soup(r::Juango.HttpResponse) = doc_soup(text(r))
function doc_all_tags(n, out = Any[])
    for c in n.children
        c isa JuangoCMS.HTag || continue
        push!(out, c)
        doc_all_tags(c, out)
    end
    out
end
function doc_compound(s)
    m = match(r"^[A-Za-z][A-Za-z0-9-]*", s)
    tag = m === nothing ? nothing : lowercase(m.match)
    rest = m === nothing ? s : s[length(m.match)+1:end]
    classes, attrs = String[], Tuple{String,Union{Nothing,String}}[]
    for a in eachmatch(r"\.([\w-]+)|#([\w-]+)|\[([\w-]+)(?:=(?:\"([^\"]*)\"|'([^']*)'|([^\]]*)))?\]", rest)
        if a[1] !== nothing
            push!(classes, a[1])
        elseif a[2] !== nothing
            push!(attrs, ("id", a[2]))
        else
            v = a[4] !== nothing ? a[4] : a[5] !== nothing ? a[5] : a[6]
            push!(attrs, (a[3], v === nothing ? nothing : String(v)))
        end
    end
    (tag, classes, attrs)
end
function doc_tag_matches(t, (tag, classes, attrs))
    tag === nothing || t.name == tag || return false
    cls = split(something(JuangoCMS.attr(t, "class"), ""))
    all(c -> c in cls, classes) || return false
    all(((k, v),) -> JuangoCMS.has_attr(t, k) && (v === nothing || JuangoCMS.attr(t, k) == v), attrs)
end
"The tags under `n` that `sel` selects (in document order): compound selectors separated by spaces."
function doc_select(n, sel)
    n isa AbstractString && (n = doc_soup(n))
    cs = map(doc_compound, split(sel))
    filter(doc_all_tags(n)) do t
        doc_tag_matches(t, cs[end]) || return false
        i, p = length(cs) - 1, t.parent
        while i >= 1 && p !== nothing && p !== n
            doc_tag_matches(p, cs[i]) && (i -= 1)
            p = p.parent
        end
        i == 0
    end
end
doc_select_one(n, sel) = (ts = doc_select(n, sel); isempty(ts) ? nothing : ts[1])
doc_attr(t, k) = t === nothing ? nothing : JuangoCMS.attr(t, k)
doc_strings(n) = n isa JuangoCMS.HText ? String[n.text] : reduce(vcat, (doc_strings(c) for c in n.children); init = String[])
"BeautifulSoup's get_text(separator, strip=True)."
doc_text(n; sep = "") = join(filter(!isempty, map(strip, doc_strings(n))), sep)
doc_breadcrumbs(r) = [(b["url"], b["title"]) for b in r.context["breadcrumbs"]]

# --- test_admin_views.py: TestDocumentIndexView -------------------------------------------------------------------------

@testset "TestDocumentIndexView" begin
    doc_admin_block() do
        c, _ = doc_login()
        # test_simple
        create(Document; title = "Hello document")
        create(Document; title = "Bonjour document")
        r = doc_index(c)
        @test r.status == 200 && "cms/admin/documents/index.html" in r.templates
        @test occursin("Add a document", text(r)) && occursin("Hello document", text(r)) && occursin("Bonjour document", text(r))
        # (assertNumQueries: exact query counts aren't ported)
        # test_ordering
        for o in ["title", "created_at", "-created_at"]
            @test doc_index(c, Dict("ordering" => o)).status == 200
        end
        # test_search_form_rendered
        @test length(doc_select(text(doc_index(c)), "form[action=\"$(doc_url("documents_index_results"))\"][method=get][role=search]")) == 1
    end
    doc_admin_block() do
        c, _ = doc_login()
        doc_make_docs()
        # test_pagination
        r = doc_index(c, Dict("p" => 2))
        @test r.status == 200 && "cms/admin/documents/index.html" in r.templates && r.context["page_obj"].number == 2
        # test_pagination_invalid
        r = doc_index(c, Dict("p" => "Hello World!"))
        @test r.status == 200 && r.context["page_obj"].number == 1
        # test_pagination_out_of_range
        r = doc_index(c, Dict("p" => 99999))
        @test r.status == 200 && r.context["page_obj"].number == r.context["paginator"].num_pages
        # test_index_without_collections
        r = doc_index(c)
        @test !occursin("<th>Collection</th>", text(r)) && !occursin("<td>Root</td>", text(r))
        @test doc_select_one(doc_soup(r), "select[name=\"collection_id\"]") === nothing
    end
    doc_admin_block() do
        # test_index_with_collection
        c, _ = doc_login()
        doc_collection("Evil plans")
        doc_collection("Good plans")
        doc_make_docs()
        r = doc_index(c)
        @test occursin("<th>Collection</th>", text(r)) && occursin("<td>Root</td>", text(r))
        options = filter(o -> doc_attr(o, "value") != "", doc_select(doc_soup(doc_index(c)), "select[name=\"collection_id\"] option[value]"))
        @test [lstrip(doc_text(o), ['↳', ' ']) for o in options] == ["Root", "Evil plans", "Good plans"]
    end
    doc_admin_block() do
        # test_index_with_collection_filtered
        c, _ = doc_login()
        travel = doc_collection("Travel plans")
        create(Document; title = "Itinerary", collection = travel)
        doc_make_docs()
        r = doc_index(c, Dict("collection_id" => travel.id))
        @test occursin("<a href=\"$(doc_url("documents_add_multiple"))?collection_id=$(travel.id)\"", text(r))
        @test length(r.context["page_obj"]) == 1 && occursin("Itinerary", text(r)) && !occursin("Test 42", text(r))
        # (the bulk actions' "Select all": in cms_bulk_actions.jl)
    end
    doc_admin_block() do
        # test_collection_nesting
        c, _ = doc_login()
        doc_collection("Eviler plans"; parent = doc_collection("Evil plans"))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(doc_index(c)))
    end
    doc_admin_block() do
        # test_edit_document_link_contains_next_url
        c, _ = doc_login()
        evil = doc_collection("Evil plans")
        d = create(Document; title = "Test doc", collection = evil)
        r = doc_index(c, Dict("collection_id" => evil.id))
        @test r.status == 200
        params = doc_urlencode("next", doc_url("documents_index") * "?collection_id=$(evil.id)")
        @test occursin(doc_url("documents_edit"; document_id = d.id) * "?" * params, text(r))
    end
    doc_admin_block() do
        # test_tags
        c, _ = doc_login()
        two = create(Document; title = "Test document with two tags")
        Juango.add_tags!(two, "one", "two")
        r = doc_index(c)
        @test r.status == 200
        soup = doc_soup(r)
        @test isempty(doc_select(soup, "input[name=tag][checked]"))
        @test sort([doc_text(l) for l in doc_select(soup, "#id_tag label")]) == ["one", "two"]
    end
    doc_admin_block() do
        # test_tag_filtering
        c, _ = doc_login()
        create(Document; title = "Test document with no tags")
        one = create(Document; title = "Test document with one tag")
        Juango.add_tags!(one, "one")
        two = create(Document; title = "Test document with two tags")
        Juango.add_tags!(two, "one", "two")
        unrelated = create(Document; title = "Test document with a different tag")
        Juango.add_tags!(unrelated, "unrelated")
        @test doc_index(c).context["page_obj"].paginator.count == 4
        @test doc_index(c, Dict("tag" => "one")).context["page_obj"].paginator.count == 2
        @test doc_index(c, Dict("tag" => "two")).context["page_obj"].paginator.count == 1
        r = doc_index(c, Dict("tag" => ["one", "unrelated"]))
        @test r.context["page_obj"].paginator.count == 3
        soup = doc_soup(r)
        @test sort([doc_text(l) for l in doc_select(soup, "#id_tag label") if doc_select_one(l, "input[checked]") !== nothing]) == ["one", "unrelated"]
        @test sort([doc_text(f; sep = " ") for f in doc_select(soup, "[data-w-active-filter-id=\"id_tag\"]")]) == ["Tag: one", "Tag: unrelated"]
    end
    doc_admin_block() do
        # test_tag_filtering_preserves_other_params
        c, _ = doc_login()
        for i in 1:129
            d = create(Document; title = "Test document $i")
            isodd(i) && Juango.add_tags!(d, "even")
        end
        r = doc_index(c, Dict("tag" => "even", "p" => 2))
        @test r.status == 200
        @test occursin("?p=1&amp;tag=even", text(r)) || occursin("?tag=even&amp;p=1", text(r))
        @test occursin("?p=3&amp;tag=even", text(r)) || occursin("?tag=even&amp;p=3", text(r))
    end
    doc_admin_block() do
        # test_usage_count_column
        c, _ = doc_login()
        used = create(Document; title = "Used document")
        unused = create(Document; title = "Unused document")
        ri_capture(() -> create(CT.VariousOnDeleteModel; protected_document = used))
        soup = doc_soup(doc_index(c))
        link = doc_select_one(soup, "a[href=\"$(doc_url("documents_usage"; document_id = used.id))\"]")
        @test link !== nothing && doc_text(link) == "Used 1 time"
        link = doc_select_one(soup, "a[href=\"$(doc_url("documents_usage"; document_id = unused.id))\"]")
        @test link !== nothing && doc_text(link) == "Used 0 times"
    end
    doc_admin_block() do
        # test_order_by_usage_count (without its query count)
        c, _ = doc_login()
        doc1 = create(Document; title = "Used twice document")
        doc2 = create(Document; title = "Used once document")
        ri_capture() do
            create(CT.VariousOnDeleteModel; protected_document = doc1)
            create(CT.VariousOnDeleteModel; protected_document = doc1)
            create(CT.VariousOnDeleteModel; protected_document = doc2)
        end
        for (ordering, expected) in ["usage_count" => [doc2, doc1], "-usage_count" => [doc1, doc2]]
            r = doc_index(c, Dict("ordering" => ordering))
            @test r.status == 200 && (ordering, collect(r.context["page_obj"].object_list)) == (ordering, expected)
        end
        # test_filter_by_usage_count
        doc3 = create(Document; title = "Unused document")
        r = doc_index(c, Dict("usage_count_min" => "1"))
        @test r.status == 200 && Set(r.context["page_obj"].object_list) == Set([doc1, doc2])
        r = doc_index(c, Dict("usage_count_min" => "1", "usage_count_max" => "1"))
        @test r.status == 200 && collect(r.context["page_obj"].object_list) == [doc2]
        r = doc_index(c, Dict("usage_count_max" => "0"))
        @test r.status == 200 && collect(r.context["page_obj"].object_list) == [doc3]
    end
    # test_bulk_action_rendered: in cms_bulk_actions.jl
end

@testset "TestDocumentIndexViewSearch" begin
    doc_admin_block() do
        c, _ = doc_login()
        create(Document; title = "Hello document")
        create(Document; title = "Bonjour document")
        # test_search
        r = doc_index(c, Dict("q" => "Hello"))
        @test r.status == 200 && r.context["query_string"] == "Hello"
        @test occursin("Hello document", text(r)) && !occursin("Bonjour document", text(r))
        # test_search_partial
        r = doc_index(c, Dict("q" => "bonj"))
        @test r.status == 200 && r.context["query_string"] == "bonj"
        @test !occursin("Hello document", text(r)) && occursin("Bonjour document", text(r))
        # (autocompleted, as Wagtail's generic index views: a word's beginning, on every database)
        r = doc_index(c, Dict("q" => "docu"))
        @test occursin("Hello document", text(r)) && occursin("Bonjour document", text(r))
        # test_empty_q
        r = doc_index(c, Dict("q" => ""))
        @test r.status == 200 && !occursin("This field is required.", text(r))
        @test occursin("Hello document", text(r)) && occursin("Bonjour document", text(r))
    end
    doc_admin_block() do
        # test_pagination_q
        c, _ = doc_login()
        doc_make_docs()
        r = doc_index(c, Dict("q" => "Test"))
        @test r.status == 200 && "cms/admin/documents/index.html" in r.templates && occursin("There are 50 matches", text(r))
    end
    doc_admin_block() do
        # test_tag_filtering_with_search_term
        c, _ = doc_login()
        create(Document; title = "Test document with no tags")
        one = create(Document; title = "Test document with one tag")
        Juango.add_tags!(one, "one")
        two = create(Document; title = "Test document with two tags")
        Juango.add_tags!(two, "one", "two")
        @test doc_index(c, Dict("tag" => "one", "q" => "test")).context["page_obj"].paginator.count == 2
    end
    doc_admin_block() do
        # test_search_and_order_by_created_at
        c, _ = doc_login()
        doc1 = create(Document; title = "recent good Document")
        doc1.created_at = DateTime(2024, 1, 1)
        save!(doc1)
        doc2 = create(Document; title = "latest ok Document")
        doc2.created_at = DateTime(2025, 1, 1)
        save!(doc2)
        doc3 = create(Document; title = "oldest good document")
        doc3.created_at = DateTime(2023, 1, 1)
        save!(doc3)
        for (ordering, expected) in [("created_at", [doc3, doc1]), ("-created_at", [doc1, doc3])]
            r = doc_index(c, Dict("q" => "good", "ordering" => ordering))
            @test r.status == 200 && r.context["query_string"] == "good"
            @test collect(r.context["page_obj"].object_list) == expected
            @test r.context["ordering"] == ordering
        end
    end
    doc_admin_block() do
        # test_order_by_usage_count_disabled_when_searching
        c, _ = doc_login()
        doc1 = create(Document; title = "Used twice document")
        doc2 = create(Document; title = "Used once document")
        create(CT.VariousOnDeleteModel; protected_document = doc1)
        create(CT.VariousOnDeleteModel; protected_document = doc1)
        create(CT.VariousOnDeleteModel; protected_document = doc2)
        r = doc_index(c, Dict("q" => "used", "ordering" => "-usage_count"))
        @test r.status == 200 && collect(r.context["page_obj"].object_list) == [doc2, doc1]     # (by title)
        ths = doc_select(doc_soup(r), "table th")
        @test !isempty(ths) && doc_text(ths[end]) == "Usage" && doc_select_one(ths[end], "a") === nothing
    end
end

@testset "TestDocumentIndexResultsView" begin
    doc_admin_block() do
        # test_search
        c, _ = doc_login()
        d = create(Document; title = "A boring report")
        r = get(c, doc_url("documents_index_results"); data = Dict("q" => "boring"))
        params = doc_urlencode("next", "/admin/documents/?q=boring")
        @test r.status == 200 && occursin("/admin/documents/edit/$(d.id)/?$params", text(r))
        @test !occursin("<th>Collection</th>", text(r)) && !occursin("<td>Root</td>", text(r))
        # test_search_with_collection
        doc_collection("Evil plans")
        r = get(c, doc_url("documents_index_results"); data = Dict("q" => "boring"))
        @test r.status == 200 && occursin("/admin/documents/edit/$(d.id)/?$params", text(r))
        @test occursin("<th>Collection</th>", text(r)) && occursin("<td>Root</td>", text(r))
    end
end

# --- adding ----------------------------------------------------------------------------------------------------------

@testset "TestDocumentAddView" begin
    doc_admin_block() do
        c, _ = doc_login()
        # test_get
        r = get(c, doc_url("documents_add"))
        @test r.status == 200 && "cms/admin/documents/add.html" in r.templates
        @test !occursin(DOC_COLLECTION_LABEL, text(r))
        @test occursin("enctype=\"multipart/form-data\"", text(r))
        # (draftail.js: not ported)
        @test doc_breadcrumbs(r) == [(doc_url("documents_index"), "Documents"), ("", "New: Document")]
        form = doc_select_one(doc_soup(r), "main form")
        @test form !== nothing
        title_input = doc_select_one(form, "input[type=\"text\"][name=\"title\"]")
        @test title_input !== nothing && doc_attr(title_input, "id") == "id_title"
        file_input = doc_select_one(form, "input[type=\"file\"][name=\"file\"]")
        @test file_input !== nothing
        for (k, v) in ["data-controller" => "w-sync", "data-action" => "input->w-sync#apply", "data-w-sync-bubbles-param" => "true",
                       "data-w-sync-name-value" => "wagtail:documents-upload", "data-w-sync-normalize-value" => "true",
                       "data-w-sync-target-value" => "#id_title"]
            @test (k, doc_attr(file_input, k)) == (k, v)
        end
        # test_post
        r = post(c, doc_url("documents_add"), Dict("title" => "Test document", "file" => doc_test_file()))
        @test doc_redirects(r, doc_url("documents_index"))
        d = get(objects(Document); title = "Test document")
        @test d.collection_id == doc_root_collection().id
        @test d.file_size > 0 && !isempty(d.file_hash)
        # (the user uploaded it, and the message says so)
        @test d.uploaded_by_user_id !== nothing
        @test "Document 'Test document' added." in cms_messages(c, r)
    end
    doc_admin_block() do
        # test_get_with_collections
        c, _ = doc_login()
        evil = doc_collection("Evil plans")
        r = get(c, doc_url("documents_add"))
        @test r.status == 200 && "cms/admin/documents/add.html" in r.templates
        @test occursin(DOC_COLLECTION_LABEL, text(r)) && occursin("Evil plans", text(r))
        # test_post_with_collections
        r = post(c, doc_url("documents_add"), Dict("title" => "Test document", "file" => doc_test_file(), "collection" => string(evil.id)))
        @test doc_redirects(r, doc_url("documents_index"))
        @test get(objects(Document); title = "Test document").collection_id == evil.id
    end
    doc_admin_block() do
        # test_get_with_collection_nesting
        c, _ = doc_login()
        doc_collection("Eviler plans"; parent = doc_collection("Evil plans"))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(get(c, doc_url("documents_add"))))
    end
    # test_get_with_custom_document_model, test_unique_together_validation_error: no custom document models
    doc_admin_block(; WAGTAILDOCS_MAX_UPLOAD_SIZE = 1) do
        # test_add_too_large_file
        c, _ = doc_login()
        content = "Simple text document"
        r = post(c, doc_url("documents_add"), Dict("title" => "Test document", "file" => doc_test_file("test.txt", content)))
        @test r.status == 200 && "cms/admin/documents/add.html" in r.templates
        @test doc_field_errors(r.context["form"], :file) ==
              ["This file is too big ($(JuangoCMS.cms_filesizeformat(length(content)))). Maximum filesize $(JuangoCMS.cms_filesizeformat(1))."]
        @test "The document could not be created due to errors." in cms_messages(c, r)
    end
    doc_admin_block(; WAGTAILDOCS_EXTENSIONS = ["pdf"]) do
        # (WAGTAILDOCS_EXTENSIONS: the model's clean refuses other extensions, as the form's error)
        c, _ = doc_login()
        r = post(c, doc_url("documents_add"), Dict("title" => "Test document", "file" => doc_test_file()))
        @test r.status == 200
        @test doc_field_errors(r.context["form"], :file) == ["File extension “txt” is not allowed. Allowed extensions are: pdf."]
        @test occursin("Supported formats: PDF.", text(r))
    end
end

"Wagtail's TestDocumentAddViewWithLimitedCollectionPermissions.setUp: moriarty may add documents to Evil plans only."
function doc_moriarty()
    evil = doc_collection("Evil plans")
    g = doc_admin_group("Evil conspirators"; perms = ("access_admin",), collection_perms = ((evil, "add_document"),))
    u = doc_admin_user("moriarty"; groups = (g,))
    (; c = doc_admin_client(u), evil, user = u)
end

@testset "TestDocumentAddViewWithLimitedCollectionPermissions" begin
    doc_admin_block() do
        s = doc_moriarty()
        # test_get
        r = get(s.c, doc_url("documents_add"))
        @test r.status == 200 && "cms/admin/documents/add.html" in r.templates && !occursin(DOC_COLLECTION_LABEL, text(r))
        # test_post
        r = post(s.c, doc_url("documents_add"), Dict("title" => "Test document", "file" => doc_test_file()))
        @test doc_redirects(r, doc_url("documents_index"))
        @test get(objects(Document); title = "Test document").collection_id == s.evil.id
        # test_get_with_collection_nesting
        doc_collection("Eviler plans"; parent = s.evil)
        r = get(s.c, doc_url("documents_add"))
        @test r.status == 200 && occursin(DOC_COLLECTION_LABEL, text(r))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(r))
    end
end

# --- editing ---------------------------------------------------------------------------------------------------------

@testset "TestDocumentEditView" begin
    doc_admin_block() do
        c, user = doc_login()
        document = create(Document; title = "Test document", file = doc_test_file())
        edit = doc_url("documents_edit"; document_id = document.id)
        # test_simple
        r = get(c, edit)
        @test r.status == 200 && "cms/admin/documents/edit.html" in r.templates
        @test occursin("enctype=\"multipart/form-data\"", text(r))
        @test doc_breadcrumbs(r) == [(doc_url("documents_index"), "Documents"), ("", "Test document")]
        @test get_edit_url(AdminURLFinder(user), document) == "/admin/documents/edit/$(document.id)/"
        # test_post
        r = post(c, edit, Dict("title" => "Test document changed!", "file" => doc_test_file()))
        @test doc_redirects(r, doc_url("documents_index"))
        @test get(objects(Document); id = document.id).title == "Test document changed!"
        @test "Document 'Test document changed!' updated" in cms_messages(c, r)
        # test_usage_link
        r = get(c, edit)
        @test r.status == 200 && "cms/admin/documents/edit.html" in r.templates
        @test occursin(doc_url("documents_usage"; document_id = document.id), text(r)) && occursin("Used 0 times", text(r))
        # test_get_with_limited_permissions, test_post_with_limited_permissions
        doc_demote!(user)
        @test get(c, edit).status == 302
        @test post(c, edit, Dict("title" => "TestDoc", "file" => doc_test_file())).status == 302
    end
    doc_admin_block() do
        # test_simple_with_collection_nesting
        c, _ = doc_login()
        document = create(Document; title = "Test document", file = doc_test_file())
        doc_collection("Eviler plans"; parent = doc_collection("Evil plans"))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(get(c, doc_url("documents_edit"; document_id = document.id))))
    end
    doc_admin_block() do
        # test_next_url_is_present_in_edit_form, test_edit_with_next_url
        c, _ = doc_login()
        evil = doc_collection("Evil plans")
        d = create(Document; title = "Test doc", file = doc_test_file(), collection = evil)
        expected_next_url = doc_url("documents_index") * "?" * doc_urlencode("collection_id", string(evil.id))
        r = get(c, doc_url("documents_edit"; document_id = d.id); data = Dict("next" => expected_next_url))
        @test r.status == 200 && occursin("<input type=\"hidden\" value=\"$expected_next_url\" name=\"next\">", text(r))
        r = post(c, doc_url("documents_edit"; document_id = d.id), Dict("title" => "Edited", "collection" => string(evil.id), "next" => expected_next_url))
        @test doc_redirects(r, expected_next_url)
        @test get(objects(Document); id = d.id).title == "Edited"
    end
    doc_admin_block() do
        # test_with_missing_source_file
        c, _ = doc_login()
        document = create(Document; title = "Test missing source document", file = doc_test_file())
        Juango.delete_file(document.file.storage, document.file.name)
        r = get(c, doc_url("documents_edit"; document_id = document.id))
        @test r.status == 200 && "cms/admin/documents/edit.html" in r.templates
        @test occursin("File not found", text(r))
        @test "The file could not be found. Please change the source or delete the document." in cms_messages(c, r)
    end
    doc_admin_block() do
        # test_reupload_different_file_size_and_file_hash
        c, _ = doc_login()
        post(c, doc_url("documents_add"), Dict("title" => "My doc", "file" => doc_test_file("some_file.txt", "this is the content")))
        document = get(objects(Document); title = "My doc")
        old_size, old_hash = document.file_size, document.file_hash
        post(c, doc_url("documents_edit"; document_id = document.id), Dict("title" => document.title, "file" => doc_test_file(document.filename, "less content")))
        document = get(objects(Document); id = document.id)
        @test document.file_size != old_size && document.file_hash != old_hash
    end
    doc_admin_block() do
        # test_reupload_same_name
        c, _ = doc_login()
        document = create(Document; title = "Test document", file = doc_test_file())
        old_filename = document.file.name
        new_name = document.filename
        r = post(c, doc_url("documents_edit"; document_id = document.id), Dict("title" => document.title, "file" => doc_test_file(new_name, "An updated test content.")))
        @test doc_redirects(r, doc_url("documents_index"))
        document = get(objects(Document); id = document.id)
        @test old_filename == document.file.name && document.file.name == "documents/" * new_name
        @test String(read(document.file)) == "An updated test content."
        # test_reupload_different_name
        old_filename = document.file.name
        new_name = "test_reupload_different_name.txt"
        r = post(c, doc_url("documents_edit"; document_id = document.id), Dict("title" => document.title, "file" => doc_test_file(new_name, "An updated test content.")))
        @test doc_redirects(r, doc_url("documents_index"))
        document = get(objects(Document); id = document.id)
        @test !Juango.exists(document.file.storage, old_filename) && Juango.exists(document.file.storage, document.file.name)
        @test document.file.name == "documents/" * new_name
        @test String(read(document.file)) == "An updated test content."
    end
end

# TestDocumentEditViewWithCustomDocumentModel: no custom document models

# --- deleting --------------------------------------------------------------------------------------------------------

@testset "TestDocumentDeleteView" begin
    doc_admin_block() do
        c, user = doc_login()
        document = create(Document; title = "Test document")
        delete_url = doc_url("documents_delete"; document_id = document.id)
        # test_simple
        r = get(c, delete_url)
        @test r.status == 200 && "cms/admin/documents/confirm_delete.html" in r.templates
        @test !occursin("One or more references to this document prevent it from being deleted.", text(r))
        @test occursin("Yes, delete", text(r)) && occursin("No, don't delete", text(r))
        @test occursin("<form action=\"$delete_url\" method=\"POST\">", text(r))
        @test "cms/admin/shared/usage_summary.html" in r.templates
        # test_usage_link
        @test occursin(doc_url("documents_usage"; document_id = document.id), text(r))
        @test occursin("This document is referenced 0 times", text(r))
        # test_delete (the message isn't escaped in Juango's messages: Wagtail's admin messages are HTML)
        r = post(c, delete_url; follow = true)
        @test "cms/admin/documents/index.html" in r.templates
        @test !exists(filter(objects(Document); id = document.id))
        @test [strip(string(m)) for m in r.context["messages"]] == ["Document 'Test document' deleted."]
    end
    doc_admin_block() do
        # test_delete_with_limited_permissions
        c, user = doc_login()
        document = create(Document; title = "Test document")
        delete_url = doc_url("documents_delete"; document_id = document.id)
        doc_demote!(user)
        @test get(c, delete_url).status == 302 && post(c, delete_url).status == 302
        @test exists(filter(objects(Document); id = document.id))
    end
end

# --- uploading several -------------------------------------------------------------------------------------------------

const DOC_MULTI_EDIT_FORM = "cms/admin/documents/multiple/edit_form.html"

@testset "TestMultipleDocumentUploader" begin
    doc_admin_block() do
        c, _ = doc_login()
        doc = create(Document; title = "Test document", file = doc_test_file())
        # test_add
        r = get(c, doc_url("documents_add_multiple"))
        @test r.status == 200 && "cms/admin/documents/multiple/add.html" in r.templates
        @test doc_breadcrumbs(r) == [(doc_url("documents_index"), "Documents"), ("", "Add documents")]
        @test !occursin("id_adddocument_collection", text(r))
        # test_add_error_max_file_size_escaped
        value = "Too big. <br/><br/><a href='/admin/documents/add/'>Try this.</a>"
        escaped = render(Template("{{ v|escapejs }}"), Dict{String,Any}("v" => value))
        @test !occursin(value, text(r)) && !occursin(escaped, text(r))
        ctx = merge(Dict{String,Any}(string(k) => v for (k, v) in r.context), Dict{String,Any}("error_max_file_size" => SafeString(value)))
        req = get(RequestFactory(), doc_url("documents_add_multiple"))
        req.user = doc_root_collection() === nothing ? nothing : get(objects(Juango.User); username = "test@email.com")
        data = render_to_string("cms/admin/documents/multiple/add.html", ctx; request = req)
        @test !occursin(value, data) && occursin(escaped, data)
        # test_add_post
        r = post(c, doc_url("documents_add_multiple"), Dict("files[]" => doc_test_file("test.png", "Simple text document")))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json" && DOC_MULTI_EDIT_FORM in r.templates
        d = r.context["doc"]
        @test d.title == "test.png" && d.file_size > 0 && !isempty(d.file_hash)
        @test r.context["edit_action"] == "/admin/documents/multiple/$(d.id)/"
        @test r.context["delete_action"] == "/admin/documents/multiple/$(d.id)/delete/"
        @test get(objects(Document); title = "test.png").collection_id == doc_root_collection().id
        @test Set(f.name for f in r.context["form"].fields) == Set([:title, :tags])          # (admin_form_fields less file and collection)
        @test r.context["form"].initial[:title] == "test.png"
        j = doc_json(r)
        @test haskey(j, "doc_id") && haskey(j, "form") && haskey(j, "success") && j["doc_id"] == d.id && j["success"] === true
        @test !occursin("Collection", j["form"])
        # test_add_post_with_title
        r = post(c, doc_url("documents_add_multiple"), Dict("title" => "(TXT) test title", "files[]" => doc_test_file("test.txt", "Simple text document")))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json" && DOC_MULTI_EDIT_FORM in r.templates
        d = r.context["doc"]
        @test d.title == "(TXT) test title" && occursin(".txt", d.filename) && d.file_size > 0 && !isempty(d.file_hash)
        @test r.context["edit_action"] == "/admin/documents/multiple/$(d.id)/"
        @test r.context["delete_action"] == "/admin/documents/multiple/$(d.id)/delete/"
        @test get(objects(Document); title = "(TXT) test title").collection_id == doc_root_collection().id
        @test Set(f.name for f in r.context["form"].fields) == Set([:title, :tags]) && r.context["form"].initial[:title] == "(TXT) test title"
        j = doc_json(r)
        @test j["doc_id"] == d.id && j["success"] === true && !occursin("Collection", j["form"])
        # test_add_post_nofile
        @test post(c, doc_url("documents_add_multiple")).status == 400
        # test_edit_get
        @test get(c, doc_url("documents_edit_multiple"; doc_id = doc.id)).status == 405
        # test_edit_post
        r = post(c, doc_url("documents_edit_multiple"; doc_id = doc.id),
                 Dict("doc-$(doc.id)-title" => "New title!", "doc-$(doc.id)-tags" => "cromarty, finisterre"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        j = doc_json(r)
        @test haskey(j, "doc_id") && !haskey(j, "form") && j["doc_id"] == doc.id && j["success"] === true
        doc = get(objects(Document); id = doc.id)
        @test doc.title == "New title!" && "cromarty" in Juango.tag_names(doc)
        # test_edit_post_validation_error
        r = post(c, doc_url("documents_edit_multiple"; doc_id = doc.id), Dict("doc-$(doc.id)-title" => "", "doc-$(doc.id)-tags" => ""))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json" && DOC_MULTI_EDIT_FORM in r.templates
        @test doc_field_errors(r.context["form"], :title) == ["This field is required."]
        j = doc_json(r)
        @test haskey(j, "form") && j["doc_id"] == doc.id && j["success"] === false
        # test_delete_get
        @test get(c, doc_url("documents_delete_multiple"; doc_id = doc.id)).status == 405
        # test_delete_post
        r = post(c, doc_url("documents_delete_multiple"; doc_id = doc.id))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        @test !exists(filter(objects(Document); id = doc.id))
        j = doc_json(r)
        @test j["doc_id"] == doc.id && j["success"] === true
    end
    doc_admin_block() do
        c, _ = doc_login()
        evil = doc_collection("Evil plans")
        # test_add_with_collections
        r = get(c, doc_url("documents_add_multiple"))
        @test r.status == 200 && "cms/admin/documents/multiple/add.html" in r.templates
        @test occursin("id_adddocument_collection", text(r)) && occursin("Evil plans", text(r))
        # test_add_with_selected_collection
        r = get(c, doc_url("documents_add_multiple") * "?collection_id=$(evil.id)")
        @test r.status == 200 && occursin("<option value=\"$(evil.id)\" selected>", text(r))
        # test_add_post_with_collections
        r = post(c, doc_url("documents_add_multiple"), Dict("files[]" => doc_test_file("test.png", "Simple text document"), "collection" => string(evil.id)))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json" && DOC_MULTI_EDIT_FORM in r.templates
        d = r.context["doc"]
        @test d.title == "test.png" && d.file_size > 0 && !isempty(d.file_hash)
        @test get(objects(Document); title = "test.png").collection_id == evil.id
        @test Set(f.name for f in r.context["form"].fields) == Set([:title, :tags, :collection]) && r.context["form"].initial[:title] == "test.png"
        j = doc_json(r)
        @test j["doc_id"] == d.id && j["success"] === true && occursin("Collection", j["form"])
    end
    doc_admin_block(; WAGTAILDOCS_MAX_UPLOAD_SIZE = 1000) do
        # test_add_max_file_size_context_variables
        c, _ = doc_login()
        r = get(c, doc_url("documents_add_multiple"))
        @test r.context["max_filesize"] == 1000
        @test r.context["error_max_file_size"] == "This file is too big. Maximum filesize 1000 bytes."
    end
    # TestMultipleCustomDocumentUploader, TestMultipleCustomDocumentUploaderNoCollection,
    # TestMultipleCustomDocumentUploaderWithRequiredField: no custom document models, nor the UploadedFile flow
end

# --- the chooser -------------------------------------------------------------------------------------------------------

const DOC_CHOOSER = "cms/admin/documents/chooser/chooser.html"
const DOC_CHOOSER_RESULTS = "cms/admin/documents/chooser/results.html"
const DOC_CREATION_FORM = "cms/admin/documents/chooser/creation_form.html"

@testset "TestDocumentChooserView" begin
    doc_admin_block() do
        c, user = doc_login()
        # test_simple
        r = get(c, doc_url("document_chooser"))
        @test r.status == 200 && DOC_CHOOSER in r.templates
        j = doc_json(r)
        @test j["step"] == "choose"
        form = doc_select_one(doc_soup(j["html"]), "form[data-chooser-modal-creation-form]")
        @test form !== nothing
        title_input = doc_select_one(form, "input[type=\"text\"][name=\"document-chooser-upload-title\"]")
        @test title_input !== nothing && doc_attr(title_input, "id") == "id_document-chooser-upload-title"
        file_input = doc_select_one(form, "input[type=\"file\"][name=\"document-chooser-upload-file\"]")
        @test file_input !== nothing
        for (k, v) in ["data-controller" => "w-sync", "data-action" => "input->w-sync#apply", "data-w-sync-bubbles-param" => "true",
                       "data-w-sync-name-value" => "wagtail:documents-upload", "data-w-sync-normalize-value" => "true",
                       "data-w-sync-target-value" => "#id_document-chooser-upload-title"]
            @test (k, doc_attr(file_input, k)) == (k, v)
        end
        # test_search
        r = get(c, doc_url("document_chooser_results"); data = Dict("q" => "Hello"))
        @test r.status == 200 && r.context["search_query"] == "Hello"
        # test_construct_queryset_hook_browse
        shown = create(Document; title = "Test document shown", uploaded_by_user = user)
        create(Document; title = "Test document not shown")
        with_hook("construct_document_chooser_queryset", (docs, req) -> filter(docs; uploaded_by_user = user.id)) do
            r = get(c, doc_url("document_chooser"))
            @test length(r.context["results"]) == 1 && r.context["results"][1] == shown
            # TestDocumentChooserViewSearch: test_construct_queryset_hook_search
            r = get(c, doc_url("document_chooser_results"); data = Dict("q" => "Test"))
            @test length(r.context["results"]) == 1 && r.context["results"][1] == shown
        end
        # test_with_custom_document_model: no custom document models
    end
    doc_admin_block() do
        # test_simple_with_collection_nesting
        c, _ = doc_login()
        doc_collection("Eviler plans"; parent = doc_collection("Evil plans"))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", doc_json(get(c, doc_url("document_chooser")))["html"])
    end
    doc_admin_block() do
        c, _ = doc_login()
        doc_make_docs()
        # test_pagination
        r = get(c, doc_url("document_chooser_results"); data = Dict("p" => 2))
        @test r.status == 200 && DOC_CHOOSER_RESULTS in r.templates && r.context["results"].number == 2
        # test_pagination_invalid, test_pagination_out_of_range
        @test get(c, doc_url("document_chooser_results"); data = Dict("p" => "Hello World!")).status == 404
        @test get(c, doc_url("document_chooser_results"); data = Dict("p" => 99999)).status == 404
        # test_index_without_collections
        r = doc_index(c)
        @test !occursin("<th>Collection</th>", text(r)) && !occursin("<td>Root</td>", text(r))
        # test_index_with_collection
        doc_collection("Evil plans")
        r = doc_index(c)
        @test occursin("<th>Collection</th>", text(r)) && occursin("<td>Root</td>", text(r))
    end
end

@testset "TestDocumentChooserChosenView, TestDocumentChooserUploadView" begin
    doc_admin_block() do
        c, _ = doc_login()
        document = create(Document; title = "Test document")
        # TestDocumentChooserChosenView: test_simple
        r = get(c, doc_url("document_chosen"; document_id = document.id))
        @test r.status == 200 && doc_json(r)["step"] == "chosen"
        @test doc_json(r)["result"] == Dict("id" => string(document.id), "title" => "Test document",
                                            "edit_url" => doc_url("documents_edit"; document_id = document.id),
                                            "url" => document.url, "filename" => document.filename)
        # TestDocumentChooserUploadView: test_simple
        r = get(c, doc_url("document_chooser_upload"))
        @test r.status == 200 && DOC_CREATION_FORM in r.templates && doc_json(r)["step"] == "reshow_creation_form"
        # test_post
        r = post(c, doc_url("document_chooser_upload"), Dict("document-chooser-upload-title" => "Test document 2",
                                                            "document-chooser-upload-file" => doc_test_file()))
        @test doc_json(r)["step"] == "chosen"
        @test exists(filter(objects(Document); title = "Test document 2"))
        # (an invalid upload shows the form again, with its errors)
        r = post(c, doc_url("document_chooser_upload"), Dict("document-chooser-upload-title" => ""))
        @test r.status == 200 && DOC_CREATION_FORM in r.templates && doc_json(r)["step"] == "reshow_creation_form"
        @test occursin("This field is required.", doc_json(r)["htmlFragment"])
        # test_unique_together_validation: no custom document models
    end
end

@testset "TestDocumentChooserUploadViewWithLimitedPermissions" begin
    doc_admin_block() do
        s = doc_moriarty()
        # test_simple
        r = get(s.c, doc_url("document_chooser_upload"))
        @test r.status == 200 && DOC_CREATION_FORM in r.templates
        j = doc_json(r)
        @test j["step"] == "reshow_creation_form" && !occursin("id_collection", j["htmlFragment"])
        # test_chooser_view
        r = get(s.c, doc_url("document_chooser"))
        @test r.status == 200 && DOC_CHOOSER in r.templates
        j = doc_json(r)
        @test j["step"] == "choose" && !occursin("id_collection", j["html"])
        # test_post
        r = post(s.c, doc_url("document_chooser_upload"), Dict("document-chooser-upload-title" => "Test document",
                                                              "document-chooser-upload-file" => doc_test_file()))
        @test doc_json(r)["step"] == "chosen"
        @test get(objects(Document); title = "Test document").collection_id == s.evil.id
    end
end

@testset "TestDocumentDeleteView (protected references)" begin
    doc_admin_block() do
        c, user = doc_login()
        document = create(Document; title = "Test document")
        delete_url = doc_url("documents_delete"; document_id = document.id)
        ri_capture(() -> create(CT.VariousOnDeleteModel; protected_document = document))
        # test_delete_get_with_protected_reference
        r = get(c, delete_url)
        @test r.status == 200 && "cms/admin/shared/usage_summary.html" in r.templates
        @test occursin(doc_url("documents_usage"; document_id = document.id) * "?describe_on_delete=1", text(r))
        @test occursin("One or more references to this document prevent it from being deleted.", text(r))
        @test !occursin("Yes, delete", text(r)) && !occursin("No, don't delete", text(r))
        @test !occursin("<form action=\"$delete_url\" method=\"POST\">", text(r))
        # test_delete_post_with_protected_reference
        @test doc_redirects(post(c, delete_url), doc_url("home"))
        @test exists(filter(objects(Document); id = document.id))
    end
end

# (TestUsageCount and TestGetUsage use Wagtail's fixture, whose document 1 "test document" is made here)
"The fixture's Christmas event page with a related link to `doc` (saved in ri_capture, so the reference index has it)."
doc_link_christmas(doc) = ri_capture(() -> save!(CT.EventPageRelatedLink(; page = get(objects(CT.EventPage); title = "Christmas"),
                                                                         link_document = doc, title = "")))

@testset "TestUsageCount" begin
    cms_block() do
        c = Client(); cms_login(c)
        doc = create(Document; title = "test document")
        # test_unused_document_usage_count, test_usage_count_zero_appears
        @test count(get_grouped_references_to(doc)) == 0
        @test occursin("Used 0 times", text(get(c, doc_url("documents_edit"; document_id = doc.id))))
        # test_used_document_usage_count, test_usage_count_appears
        doc_link_christmas(doc)
        @test count(get_grouped_references_to(doc)) == 1
        @test occursin("Used 1 time", text(get(c, doc_url("documents_edit"; document_id = doc.id))))
    end
end

@testset "TestGetUsage" begin
    cms_block() do
        c = Client(); cms_login(c)
        doc = create(Document; title = "test document")
        usage_url = doc_url("documents_usage"; document_id = doc.id)
        # test_unused_document_get_usage
        @test isempty(collect(get_grouped_references_to(doc)))
        # test_usage_page_no_usage
        @test !occursin("<table class=\"listing\">", text(get(c, usage_url)))
        # test_used_document_get_usage
        doc_link_christmas(doc)
        usage = get_grouped_references_to(doc)
        @test usage[1] isa Tuple && usage[1][1] isa Page && usage[1][2] isa Vector && usage[1][2][1] isa ReferenceIndex
        # test_usage_page
        r = get(c, usage_url)
        @test occursin("Christmas", text(r)) && occursin("<table class=\"listing\">", text(r)) && occursin("<td>Event page</td>", text(r))
        @test doc_breadcrumbs(r) == [(doc_url("documents_index"), "Documents"), (doc_url("documents_edit"; document_id = doc.id), "test document"),
                                     ("", "Usage")]
        @test r.context["breadcrumbs"][end]["sublabel"] == "test document"
        @test occursin("<span class=\"w-breadcrumbs__sublabel\">test document</span>", text(r))
        # test_usage_page_with_only_change_permission
        root = get(objects(Collection); depth = 1)
        try
            changers = doc_admin_group("Document changers"; collection_perms = ((root, "change_document"),))
            r = get(doc_admin_client(doc_admin_user("changeonly"; groups = (changers,), perms = ("access_admin",))), usage_url)
            @test r.status == 200
            @test !occursin("Christmas", text(r)) && occursin("(Private page)", text(r)) && occursin("<td>Event page</td>", text(r))
            # test_usage_page_without_change_permission
            adders = doc_admin_group("Document adders"; collection_perms = ((root, "add_document"),))
            @test get(doc_admin_client(doc_admin_user("addonly"; groups = (adders,), perms = ("access_admin",))), usage_url).status == 302
        finally
            delete!(filter(objects(Juango.User); username__startswith = "doca-"))
        end
    end
end

@testset "TestEditOnlyPermissions" begin
    doc_admin_block() do
        root = doc_root_collection()
        evil = doc_collection("Evil plans")
        nice = doc_collection("Nice plans")
        document = create(Document; title = "Test document", file = doc_test_file(), collection = nice)
        changers = doc_admin_group("Document changers"; collection_perms = ((root, "change_document"),))
        c = doc_admin_client(doc_admin_user("changeonly"; groups = (changers,), perms = ("access_admin",)))
        edit = doc_url("documents_edit"; document_id = document.id)
        # test_get_index
        r = doc_index(c)
        @test r.status == 200 && "cms/admin/documents/index.html" in r.templates
        @test !occursin("Add a document", text(r)) && occursin("Test document", text(r))
        # test_search
        r = doc_index(c, Dict("q" => "Hello"))
        @test r.status == 200 && r.context["query_string"] == "Hello"
        # test_get_add, test_get_add_multiple
        @test doc_denied(c, get(c, doc_url("documents_add")))
        @test doc_denied(c, get(c, doc_url("documents_add_multiple")))
        # test_get_delete
        r = get(c, doc_url("documents_delete"; document_id = document.id))
        @test r.status == 200 && "cms/admin/documents/confirm_delete.html" in r.templates
        # test_get_edit
        r = get(c, edit)
        @test r.status == 200 && "cms/admin/documents/edit.html" in r.templates && !occursin(DOC_COLLECTION_LABEL, text(r))
        # test_post_edit
        r = post(c, edit, Dict("title" => "Test document changed!", "file" => ""))
        @test doc_redirects(r, doc_url("documents_index"))
        d = get(objects(Document); id = document.id)
        @test d.title == "Test document changed!" && d.collection_id == nice.id
        # (with add permission at another collection, the document may be moved there)
        create(GroupCollectionPermission; group = changers, collection = evil, permission = doc_admin_perm("add_document"))
        r = get(c, edit)
        @test r.status == 200 && occursin(DOC_COLLECTION_LABEL, text(r)) && occursin("Nice plans", text(r)) && occursin("Evil plans", text(r))
        post(c, edit, Dict("title" => "Test document changed!", "collection" => string(evil.id), "file" => ""))
        @test get(objects(Document); id = document.id).collection_id == evil.id
    end
end

# --- test_document_chooser.py --------------------------------------------------------------------------------------------

const DOC_NO_DOCS_TEXT = "You haven't uploaded any documents."
const DOC_NO_COLLECTION_DOCS_TEXT = "You haven't uploaded any documents in this collection."
const DOC_UPLOAD_ONE_TEXT = "upload one now"

"Wagtail's TestChooser.login_as_editor: may choose documents at the root (and nothing else)."
function doc_chooser_editor()
    g = doc_admin_group("The Editors"; perms = ("access_admin",), collection_perms = ((doc_root_collection(), "choose_document"),))
    doc_admin_client(doc_admin_user("editor"; groups = (g,)))
end
"Wagtail's TestChooser.login_as_baker: may choose documents in the Bakery, not the Office."
function doc_chooser_baker()
    bakery = doc_collection("Bakery")
    doc_collection("Office")
    g = doc_admin_group("Bakers"; perms = ("access_admin",), collection_perms = ((bakery, "choose_document"),))
    doc_admin_client(doc_admin_user("baker"; groups = (g,)))
end
doc_choose(c, params = Dict{String,Any}()) = get(c, doc_url("document_chooser"); data = params)
doc_choose_html(r) = doc_json(r)["html"]

@testset "test_document_chooser: TestChooser" begin
    doc_admin_block() do
        # test_chooser_docs_exist
        c = doc_chooser_editor()
        create(Document; title = "document.pdf")
        r = doc_choose(c)
        @test r.status == 200 && DOC_CHOOSER in r.templates
        h = doc_choose_html(r)
        @test occursin("document.pdf", h) && !occursin(DOC_NO_DOCS_TEXT, h) && !occursin(DOC_NO_COLLECTION_DOCS_TEXT, h) && !occursin(DOC_UPLOAD_ONE_TEXT, h)
    end
    doc_admin_block() do
        # test_chooser_only_docs_in_chooseable_collection_appear
        c = doc_chooser_baker()
        create(Document; title = "bun_recipe.pdf", collection = get(objects(Collection); name = "Bakery"))
        create(Document; title = "payroll.xlsx", collection = get(objects(Collection); name = "Office"))
        r = doc_choose(c)
        @test r.status == 200 && DOC_CHOOSER in r.templates
        @test occursin("bun_recipe.pdf", doc_choose_html(r)) && !occursin("payroll.xlsx", doc_choose_html(r))
    end
    doc_admin_block() do
        # test_chooser_collection_selector_appears_only_if_multiple_collections_are_choosable
        c = doc_chooser_baker()
        r = doc_choose(c)
        @test r.status == 200 && DOC_CHOOSER in r.templates && !occursin("Collection", doc_choose_html(r))
        create(GroupCollectionPermission; group = get(objects(Juango.Group); name = "cmstest Bakers"),
               collection = get(objects(Collection); name = "Office"), permission = doc_admin_perm("choose_document"))
        r = doc_choose(c)
        @test r.status == 200 && DOC_CHOOSER in r.templates && occursin("Collection", doc_choose_html(r))
    end
    doc_admin_block() do
        c, _ = doc_login()
        # test_chooser_no_docs_upload_allowed
        r = doc_choose(c)
        @test r.status == 200 && DOC_CHOOSER in r.templates
        @test occursin(DOC_NO_DOCS_TEXT, doc_choose_html(r)) && occursin(DOC_UPLOAD_ONE_TEXT, doc_choose_html(r))
        # test_results_no_docs_upload_allowed
        r = doc_choose(c, Dict("q" => ""))
        @test r.status == 200 && DOC_CHOOSER_RESULTS in r.templates
        @test occursin(DOC_NO_DOCS_TEXT, doc_choose_html(r)) && occursin(DOC_UPLOAD_ONE_TEXT, doc_choose_html(r))
        # test_results_no_collection_docs_upload_allowed
        empty_collection = doc_collection("Nothing to see here")
        create(Document; title = "document.pdf", collection = doc_root_collection())
        r = doc_choose(c, Dict("q" => "", "collection_id" => empty_collection.id))
        @test r.status == 200 && DOC_CHOOSER_RESULTS in r.templates
        @test occursin(DOC_NO_COLLECTION_DOCS_TEXT, doc_choose_html(r)) && occursin(DOC_UPLOAD_ONE_TEXT, doc_choose_html(r))
        # test_results_docs_exist
        r = doc_choose(c, Dict("q" => ""))
        h = doc_choose_html(r)
        @test r.status == 200 && DOC_CHOOSER_RESULTS in r.templates && occursin("document.pdf", h)
        @test !occursin(DOC_NO_DOCS_TEXT, h) && !occursin(DOC_NO_COLLECTION_DOCS_TEXT, h) && !occursin(DOC_UPLOAD_ONE_TEXT, h)
    end
    doc_admin_block() do
        c = doc_chooser_editor()
        # test_chooser_no_docs_upload_forbidden
        r = doc_choose(c)
        @test r.status == 200 && DOC_CHOOSER in r.templates
        @test occursin(DOC_NO_DOCS_TEXT, doc_choose_html(r)) && !occursin(DOC_UPLOAD_ONE_TEXT, doc_choose_html(r))
        # test_results_no_docs_upload_forbidden
        r = doc_choose(c, Dict("q" => ""))
        @test r.status == 200 && DOC_CHOOSER_RESULTS in r.templates
        @test occursin(DOC_NO_DOCS_TEXT, doc_choose_html(r)) && !occursin(DOC_UPLOAD_ONE_TEXT, doc_choose_html(r))
        # test_results_no_collection_docs_upload_forbidden
        empty_collection = doc_collection("Nothing to see here")
        create(Document; title = "Untitled", collection = doc_root_collection())
        r = doc_choose(c, Dict("q" => "", "collection_id" => empty_collection.id))
        @test r.status == 200 && DOC_CHOOSER_RESULTS in r.templates
        @test occursin(DOC_NO_COLLECTION_DOCS_TEXT, doc_choose_html(r)) && !occursin(DOC_UPLOAD_ONE_TEXT, doc_choose_html(r))
    end
end

"Wagtail's TestDocumentChooserChosenMixin.setUpTestData: a superuser, and a user who may choose in the Limited collection."
function doc_chosen_setup()
    superuser = cms_user("test@email.com"; superuser = true)
    limited = doc_collection("Limited collection")
    g = doc_admin_group("Limited access"; perms = ("access_admin",), collection_perms = ((limited, "choose_document"),))
    limited_user = doc_admin_user("limited_user"; groups = (g,))
    document = create(Document; title = "An private document")
    limited_document = create(Document; title = "Limited collection document", collection = limited)
    (; superuser, limited_user, document, limited_document)
end

@testset "test_document_chooser: TestDocumentChooserChosenView, TestDocumentChooserChosenMultipleView" begin
    doc_admin_block() do
        s = doc_chosen_setup()
        c = doc_admin_client(s.superuser)
        # test_simple
        r = get(c, doc_url("document_chosen"; document_id = s.document.id))
        @test r.status == 200 && doc_json(r)["step"] == "chosen" && doc_json(r)["result"]["title"] == s.document.title
        # test_with_multiple_flag
        r = get(c, doc_url("document_chosen"; document_id = s.document.id); data = Dict("multiple" => 1))
        j = doc_json(r)
        @test r.status == 200 && j["step"] == "chosen" && length(j["result"]) == 1 && j["result"][1]["title"] == s.document.title
        # TestDocumentChooserChosenMultipleView: test_get
        unchosen = create(Document; title = "Unchosen document")
        url = doc_url("document_chosen_multiple") * "?id=$(s.document.id)&id=$(s.limited_document.id)"
        j = doc_json(get(c, url))
        @test j["step"] == "chosen" && Set(x["title"] for x in j["result"]) == Set([s.document.title, s.limited_document.title])
        # test_get_with_limited_collection_access (both)
        lc = doc_admin_client(s.limited_user)
        @test doc_denied(lc, get(lc, doc_url("document_chosen"; document_id = s.document.id)))
        r = get(lc, doc_url("document_chosen"; document_id = s.limited_document.id))
        @test r.status == 200 && occursin(s.limited_document.title, text(r))
        r = get(lc, url)
        j = doc_json(r)
        @test r.status == 200 && j["step"] == "chosen" && length(j["result"]) == 1 && j["result"][1]["title"] == s.limited_document.title
    end
end

# --- the editor's document choosers: a block, a ForeignKey and the rich text editor's tool ------------------------------

@testset "the editor's document choosers" begin
    doc_admin_block() do
        c, _ = doc_login()
        home = get(objects(Page); depth = 2)
        d = create(Document; title = "Annual report", file = doc_test_file("report.pdf", "%PDF-1.4"))
        add = doc_url("add"; app = "cmstests", model = "doclinkpage", parent_page_id = home.id)
        r = get(c, add)
        @test r.status == 200
        # (the ForeignKey's chooser, the block's in its template, the rich text editor's "Document" tool, and the menu item)
        soup = doc_soup(r)
        fk = doc_select_one(soup, "div.chooser[data-chooser=document]")
        @test fk !== nothing && doc_select_one(fk, "input[type=hidden][name=link_document]") !== nothing
        @test occursin("data-chooser=\"document\"", text(r)) && occursin("Choose a document", text(r))
        @test occursin("data-command=\"documentlink\"", text(r))
        @test occursin(doc_url("document_chooser"), text(r))
        @test doc_select_one(soup, "nav a[href=\"$(doc_url("documents_index"))\"]") !== nothing
        data = Dict("title" => "Docs page", "slug" => "docs-page", "link_document" => string(d.id), "action-publish" => "Publish",
                    "body-count" => "2", "body-0-type" => "doc", "body-0-deleted" => "", "body-0-order" => "0", "body-0-value" => string(d.id),
                    "body-1-type" => "text", "body-1-deleted" => "", "body-1-order" => "1",
                    "body-1-value" => "<p>See <a data-linktype=\"document\" data-id=\"$(d.id)\" href=\"$(d.url)\">the report</a></p>")
        r = post(c, add, data)
        @test r.status == 302
        page = get(objects(CmsDocumentTests.DocLinkPage); slug = "docs-page")
        @test page.link_document_id == d.id
        @test page.body[1].value == d && page.body[2].value.source == "<p>See <a id=\"$(d.id)\" linktype=\"document\">the report</a></p>"
        # (shown on the site: the block's link and the rich text's)
        @test string(render_basic(DocumentChooserBlock(), page.body[1].value)) ==
              "<a href=\"/documents/$(d.id)/report.pdf\">Annual report</a>"
        @test string(page.body[2].value) == "<p>See <a href=\"/documents/$(d.id)/report.pdf\">the report</a></p>"
        # (the editor shows them back: the chosen document's title, and the editor's link)
        r = get(c, doc_url("edit"; page_id = page.id))
        @test r.status == 200 && occursin("Annual report", text(r))
        @test occursin("data-linktype=\"document\" data-id=\"$(d.id)\"", text(r))
        # (the document chooser widget on its own)
        @test occursin("value=\"$(d.id)\"", string(Juango.render(AdminDocumentChooser(), "doc", d.id)))
        @test occursin("chooser blank", string(Juango.render(AdminDocumentChooser(), "doc", nothing)))
    end
end

