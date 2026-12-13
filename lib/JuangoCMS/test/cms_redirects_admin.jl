# The redirects' admin and importers (src/redirects/admin.jl, imports.jl), with Wagtail's own tests ported:
# wagtail/contrib/redirects/tests/test_redirects.py's TestRedirectsIndexView, TestRedirectsAddView,
# TestRedirectsEditView and TestRedirectsDeleteView, and test_import_admin_views.py, test_import_command.py,
# test_import_forms.py, test_import_utils.py and test_tmp_storages.py. Wagtail's test classes are the testsets, their
# test methods comments (what the frontend cache purges: cms_frontend_cache_setup.jl's MockBackend). Left out, each
# noted where it would be: exact query counts (Juango's session and user queries aren't Django's: the export is checked to make the same number
# of queries however many redirects it has) and breadcrumbs markup (the breadcrumbs are checked in
# the context).
# julia --project=test lib/JuangoCMS/test/cms_redirects_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(RD_SETUP_DONE) || include(joinpath(@__DIR__, "cms_redirects_setup.jl"))
@isdefined(FC_SETUP_DONE) || include(joinpath(@__DIR__, "cms_frontend_cache_setup.jl"))

"Wagtail's `self.login()`: a client with a superuser."
rd_login() = (c = Client(); u = cms_login(c); (c, u))
rd_html(r) = text(r)

# --- TestRedirectsIndexView (Wagtail's TestCase without a fixture) ---------------------------------------------------

@testset "TestRedirectsIndexView" begin
    rd_block(; fixture = false) do
        c, _ = rd_login()
        site = first(objects(RdSite))
        idx = rd_url("index")
        # test_simple
        r = get(c, idx)
        @test r.status == 200
        @test "cms/admin/redirects/index.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Redirects")]
        @test occursin("No redirects have been created", rd_html(r))
        # (JuangoCMS: the sidebar's menu item, Wagtail's RedirectsMenuItem)
        @test occursin("<a href=\"$idx\">Redirects</a>", rd_html(r))
        # test_search
        create(RdRedirect; old_path = "/aaargh", redirect_link = "http://torchbox.com/")
        create(RdRedirect; old_path = "/torchbox", redirect_link = "http://aaargh.com/")
        create(RdRedirect; old_path = "/unrelated", redirect_link = "http://unrelated.com/")
        r = get(c, idx; data = Dict("q" => "Aaargh"))
        @test length(r.context["redirects"]) == 2
        @test r.context["query_string"] == "Aaargh"
        # test_search_results
        r = get(c, rd_url("index_results"); data = Dict("q" => "Aaargh"))
        @test length(r.context["redirects"]) == 2
        @test r.context["query_string"] == "Aaargh"
        @test "cms/admin/redirects/index_results.html" in r.templates
        delete!(objects(RdRedirect))
        # test_pagination
        for p in ["0", "1", "-1", "9999", "Not a page"]
            @test get(c, idx; data = Dict("p" => p)).status == 200
        end
        # test_default_ordering
        for i in 0:9
            create(RdRedirect; old_path = "/redirect$i", redirect_link = "http://torchbox.com/")
        end
        create(RdRedirect; old_path = "/aaargh", redirect_link = "http://torchbox.com/")
        r = get(c, idx)
        @test r.status == 200
        @test r.context["redirects"][1].old_path == "/aaargh"
        delete!(objects(RdRedirect))
        # test_custom_orderings
        create(RdRedirect; old_path = "/test", redirect_link = "http://wagtail.org/")
        valid = ["old_path", "-old_path", "site__site_name", "-site__site_name", "is_permanent", "-is_permanent"]
        for ordering in valid
            r = get(c, idx; data = Dict("ordering" => ordering))
            @test r.status == 200
            links = [idx * "?ordering=" * o for o in valid if (!startswith(o, "-") && o != ordering) || o == "-" * ordering]
            for link in links
                @test occursin("href=\"$link\"", rd_html(r))
            end
            @test r.context["object_list"].order == Any[ordering]
        end
        delete!(objects(RdRedirect))
        # test_filtering_by_type
        temp = add_redirect("/from", "/to", false)
        perm = add_redirect("/cat", "/dog", true)
        r = get(c, idx; data = Dict("is_permanent" => "True"))
        @test occursin(perm.old_path, rd_html(r))
        @test !occursin(temp.old_path, rd_html(r))
        delete!(objects(RdRedirect))
        # test_filtering_by_site
        sr = add_redirect("/cat", "/dog")
        sr.site_id = site.id
        save!(sr)
        nosite = add_redirect("/from", "/to")
        r = get(c, idx; data = Dict("site" => string(site.id)))
        @test occursin(sr.old_path, rd_html(r))
        @test !occursin(nosite.old_path, rd_html(r))
        delete!(objects(RdRedirect))
        # test_csv_export (Wagtail counts 4 queries: Juango's session and user queries differ)
        add_redirect("/from", "/to", false)
        r = post(c, idx; query_params = Dict("export" => "csv"))
        @test r.status == 200
        lines = split(String(copy(r.body)), "\n")
        @test lines[1] == "From,To,Type,Site\r"
        entries = lines[2:end-1]
        @test length(entries) == 1
        @test entries[1] == "/from,/to,temporary,\r"
        delete!(objects(RdRedirect))
        # test_xlsx_export
        add_redirect("/from", "/to", true)
        r = post(c, idx; query_params = Dict("export" => "xlsx"))
        @test r.status == 200
        cells = Juango.read_xlsx(Vector{UInt8}(r.body))
        @test cells[1] == ["From", "To", "Type", "Site"]
        @test length(cells) == 2
        @test vcat(cells[2], fill(nothing, 4 - length(cells[2]))) == Any["/from", "/to", "permanent", nothing]
        delete!(objects(RdRedirect))
        # test_num_queries_in_export (the same number of queries for one redirect as for nine)
        page = get(objects(Page); url_path = "/home/")      # (Wagtail's id=2: ids aren't reset between tests here)
        add_redirect("/from0", "/to", false)
        one = nq(() -> post(c, idx; query_params = Dict("export" => "csv")))
        add_redirect("/from-site0", "/to", false; site = site)
        add_redirect("/to-page0", page, false)
        for i in 1:2
            add_redirect("/from$i", "/to", false)
            add_redirect("/from-site$i", "/to", false; site = site)
            add_redirect("/to-page$i", page, false)
        end
        r = post(c, idx; query_params = Dict("export" => "csv"))
        @test length(split(strip(String(copy(r.body))), "\n")) == 10
        @test nq(() -> post(c, idx; query_params = Dict("export" => "csv"))) == one
    end
end

# --- TestRedirectsAddView ----------------------------------------------------------------------------------------

const RD_PURGED = FcTests.PURGED_URLS

@testset "TestRedirectsAddView" begin
    rd_block(; WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS) do
        empty!(RD_PURGED)
        c, _ = rd_login()
        add = rd_url("add")
        # test_simple
        r = get(c, add)
        @test r.status == 200
        @test "cms/admin/redirects/add.html" in r.templates
        # test_add
        r = post(c, add, Dict("old_path" => "/test", "site" => "", "is_permanent" => "on", "redirect_link" => "http://www.test.com/"))
        @test rd_redirects(r, rd_url("index"))
        rs = collect(filter(objects(RdRedirect); old_path = "/test"))
        @test length(rs) == 1
        @test rs[1].redirect_link == "http://www.test.com/"
        @test rs[1].site_id === nothing
        @test first(get_logs_for_instance(rs[1])).action == "wagtail.create"
        @test RD_PURGED == Set(["http://localhost/test"])
        delete!(objects(RdRedirect)); empty!(RD_PURGED)
        # test_add_with_site
        localhost = get(objects(RdSite); hostname = "localhost")
        r = post(c, add, Dict("old_path" => "/test", "site" => string(localhost.id), "is_permanent" => "on", "redirect_link" => "http://www.test.com/"))
        @test rd_redirects(r, rd_url("index"))
        rs = collect(filter(objects(RdRedirect); old_path = "/test"))
        @test length(rs) == 1
        @test rs[1].redirect_link == "http://www.test.com/"
        @test rs[1].site_id == localhost.id
        @test RD_PURGED == Set(["http://localhost/test"])
        delete!(objects(RdRedirect)); empty!(RD_PURGED)
        # test_add_validation_error
        r = post(c, add, Dict("old_path" => "", "site" => "", "is_permanent" => "on", "redirect_link" => "http://www.test.com/"))
        @test r.status == 200
        @test isempty(RD_PURGED)
        # test_cannot_add_duplicate_with_no_site
        create(RdRedirect; old_path = "/test", site = nothing, redirect_link = "http://elsewhere.com/")
        r = post(c, add, Dict("old_path" => "/test", "site" => "", "is_permanent" => "on", "redirect_link" => "http://www.test.com/"))
        @test r.status == 200
        @test isempty(RD_PURGED)
        delete!(objects(RdRedirect))
        # test_cannot_add_duplicate_on_same_site
        create(RdRedirect; old_path = "/test", site = localhost, redirect_link = "http://elsewhere.com/")
        r = post(c, add, Dict("old_path" => "/test", "site" => string(localhost.id), "is_permanent" => "on", "redirect_link" => "http://www.test.com/"))
        @test r.status == 200
        @test isempty(RD_PURGED)
        # test_can_reuse_path_on_other_site
        other = create(RdSite; hostname = "other.example.com", port = 80, root_page = page_at("/home/contact-us/"))
        r = post(c, add, Dict("old_path" => "/test", "site" => string(other.id), "is_permanent" => "on", "redirect_link" => "http://www.test.com/"))
        @test rd_redirects(r, rd_url("index"))
        @test count(filter(objects(RdRedirect); redirect_link = "http://www.test.com/")) == 1
        @test RD_PURGED == JuangoCMS.redirect_old_links(get(objects(RdRedirect); redirect_link = "http://www.test.com/"))
        delete!(objects(RdRedirect)); empty!(RD_PURGED)
        # test_add_long_redirect
        long = "https://www.google.com/search?q=this+is+a+very+long+url+because+it+has+a+huge+search+term+appended+to+the+end+of+it+even+though+someone+should+really+not+be+doing+something+so+crazy+without+first+seeing+a+psychiatrist"
        r = post(c, add, Dict("old_path" => "/test", "site" => "", "is_permanent" => "on", "redirect_link" => long))
        @test rd_redirects(r, rd_url("index"))
        rs = collect(filter(objects(RdRedirect); old_path = "/test"))
        @test length(rs) == 1
        @test rs[1].redirect_link == long
        @test rs[1].site_id === nothing
        @test RD_PURGED == JuangoCMS.redirect_old_links(rs[1])
    end
end

# --- TestRedirectsEditView and TestRedirectsDeleteView (without a fixture) -----------------------------------------

@testset "TestRedirectsEditView" begin
    rd_block(; fixture = false, WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS) do
        redirect = create(RdRedirect; old_path = "/test", redirect_link = "http://www.test.com/")
        empty!(RD_PURGED)
        c, user = rd_login()
        edit = rd_url("edit"; redirect_id = redirect.id)
        # test_simple
        r = get(c, edit)
        @test r.status == 200
        @test get_edit_url(AdminURLFinder(user), redirect) == "/admin/redirects/$(redirect.id)/"
        @test "cms/admin/redirects/edit.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => rd_url("index"), "title" => "Redirects"), Dict("url" => "", "title" => "/test")]
        @test edit == "/admin/redirects/$(redirect.id)/"
        # test_nonexistent_redirect
        @test get(c, rd_url("edit"; redirect_id = 100000)).status == 404
        # test_edit
        r = post(c, edit, Dict("old_path" => "/test", "is_permanent" => "on", "site" => "", "redirect_link" => "http://www.test.com/ive-been-edited"))
        @test rd_redirects(r, rd_url("index"))
        rs = collect(filter(objects(RdRedirect); old_path = "/test"))
        @test length(rs) == 1
        @test rs[1].redirect_link == "http://www.test.com/ive-been-edited"
        @test rs[1].site_id === nothing
        @test RD_PURGED == Set(["http://localhost/test"])
        empty!(RD_PURGED)
        # test_edit_with_site
        localhost = get(objects(RdSite); hostname = "localhost")
        r = post(c, edit, Dict("old_path" => "/test", "is_permanent" => "on", "site" => string(localhost.id), "redirect_link" => "http://www.test.com/ive-been-edited"))
        @test rd_redirects(r, rd_url("index"))
        rs = collect(filter(objects(RdRedirect); old_path = "/test"))
        @test length(rs) == 1
        @test rs[1].site_id == localhost.id
        @test RD_PURGED == Set(["http://localhost/test"])
        empty!(RD_PURGED)
        # test_edit_validation_error
        r = post(c, edit, Dict("old_path" => "", "is_permanent" => "on", "site" => "", "redirect_link" => "http://www.test.com/ive-been-edited"))
        @test r.status == 200
        @test isempty(RD_PURGED)
        # test_edit_duplicate
        create(RdRedirect; old_path = "/othertest", site = nothing, redirect_link = "http://elsewhere.com/")
        r = post(c, edit, Dict("old_path" => "/othertest", "is_permanent" => "on", "site" => "", "redirect_link" => "http://www.test.com/ive-been-edited"))
        @test r.status == 200
        @test isempty(RD_PURGED)
        # test_get_with_no_permission
        rd_demote!(user, ["access_admin"])
        r = get(c, edit)
        @test rd_redirects(r, reverse_url("cmsadmin:home"))
        # test_get_with_edit_permission_only
        rd_demote!(reload_user(user), ["change_redirect"])
        r = get(c, edit)
        @test r.status == 200
        @test "cms/admin/redirects/edit.html" in r.templates
    end
end

@testset "TestRedirectsDeleteView" begin
    rd_block(; fixture = false, WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS) do
        redirect = create(RdRedirect; old_path = "/test", redirect_link = "http://www.test.com/")
        empty!(RD_PURGED)
        c, _ = rd_login()
        del = rd_url("delete"; redirect_id = redirect.id)
        # test_simple
        r = get(c, del)
        @test r.status == 200
        @test "cms/admin/redirects/confirm_delete.html" in r.templates
        # test_nonexistent_redirect
        @test get(c, rd_url("delete"; redirect_id = 100000)).status == 404
        # test_delete
        r = post(c, del)
        @test rd_redirects(r, rd_url("index"))
        @test count(filter(objects(RdRedirect); old_path = "/test")) == 0
        @test RD_PURGED == Set(["http://localhost/test"])
    end
end

# --- test_import_admin_views.py ------------------------------------------------------------------------------------

"Post the file to the import's first step."
rd_start_import(c, name; follow = false) = post(c, rd_url("start_import"), Dict("import_file" => rd_upload(name)); follow = follow)
"Post the second step: the first step's form's initial values (signed), and these."
rd_process_import(c, r; follow = false, kw...) =
    post(c, rd_url("process_import"), merge(Dict{String,Any}(string(k) => v for (k, v) in r.context["form"].initial),
                                            Dict{String,Any}(string(k) => v for (k, v) in kw)); follow = follow)

@testset "TestImportAdminViews" begin
    rd_block(; fixture = false) do
        c, _ = rd_login()
        # test_request_start_with_get_returns_initial_form
        r = get(c, rd_url("start_import"))
        @test r.templates[1] == "cms/admin/redirects/choose_import_file.html"
        # test_empty_import_file_returns_error
        r = post(c, rd_url("start_import"), Dict("import_file" => "", "input_format" => "0"))
        @test haskey(r.context["form"].errors, :import_file)
        # test_non_valid_format_returns_error
        r = rd_start_import(c, "example.yaml"; follow = true)
        @test occursin("File format of type &quot;yaml&quot; is not supported", rd_html(r))
        # test_valid_csv_triggers_confirm_view
        r = rd_start_import(c, "example.csv")
        @test r.templates[1] == "cms/admin/redirects/confirm_import.html"
        @test length(r.context["dataset"]) == 3
        # test_import_step
        @test rd_count() == 0
        r = rd_start_import(c, "example.csv")
        ir = rd_process_import(c, r; from_index = 0, to_index = 1, permanent = true)
        @test "cms/admin/redirects/import_summary.html" in ir.templates
        @test rd_count() == 2
        delete!(objects(RdRedirect))
        # test_import_step_with_tampered_data
        r = rd_start_import(c, "example.csv")
        tampered = merge(Dict{String,Any}(string(k) => v for (k, v) in r.context["form"].initial), Dict{String,Any}("import_file_name" => "/etc/passwd"))
        ir = post(c, rd_url("process_import"), merge(tampered, Dict{String,Any}("from_index" => 0, "to_index" => 1, "permanent" => true)))
        @test ir.status == 400
        @test rd_count() == 0
        # test_import_step_with_missing_filename_field
        r = rd_start_import(c, "example.csv")
        tampered = Dict{String,Any}(string(k) => v for (k, v) in r.context["form"].initial if k !== :import_file_name)
        ir = post(c, rd_url("process_import"), merge(tampered, Dict{String,Any}("from_index" => 0, "to_index" => 1, "permanent" => true)))
        @test ir.status == 400
        @test rd_count() == 0
        # test_import_step_with_offset_columns
        r = rd_start_import(c, "example_offset_columns.csv")
        ir = rd_process_import(c, r; from_index = 16, to_index = 17, permanent = true)
        @test "cms/admin/redirects/import_summary.html" in ir.templates
        @test rd_count() == 2
        delete!(objects(RdRedirect))
        # test_permanent_setting
        r = rd_start_import(c, "example.csv")
        ir = rd_process_import(c, r; from_index = 0, to_index = 1, permanent = false)
        @test "cms/admin/redirects/import_summary.html" in ir.templates
        @test first(order_by(objects(RdRedirect), "id")).is_permanent === false
        delete!(objects(RdRedirect))
        # test_site_setting
        default = first(objects(RdSite))
        new_site = create(RdSite; hostname = "hello.dev", root_page_id = default.root_page_id)
        r = rd_start_import(c, "example.csv")
        ir = rd_process_import(c, r; from_index = 0, to_index = 1, permanent = false, site = new_site.id)
        @test "cms/admin/redirects/import_summary.html" in ir.templates
        @test rd_count() == 2
        @test first(order_by(objects(RdRedirect), "id")).site_id == new_site.id
        delete!(objects(RdRedirect))
        # test_import_xlsx
        r = rd_start_import(c, "example.xlsx")
        @test "cms/admin/redirects/confirm_import.html" in r.templates
        ir = rd_process_import(c, r; follow = true, from_index = 0, to_index = 1, permanent = true)
        @test "cms/admin/redirects/index.html" in ir.templates
        @test rd_count() == 3
        delete!(objects(RdRedirect))
        # test_unicode_error_when_importing
        r = rd_start_import(c, "example_faulty.csv"; follow = true)
        @test occursin("Imported file has a wrong encoding:", rd_html(r))
        # test_not_valid_method_for_import_file
        @test get(c, rd_url("process_import")).status == 405
        # test_error_in_data_renders_confirm_view_on_import
        r = rd_start_import(c, "example.csv")
        ir = rd_process_import(c, r; from_index = 0, to_index = 1, permanent = true, site = 99)
        @test "cms/admin/redirects/confirm_import.html" in r.templates
        @test "cms/admin/redirects/confirm_import.html" in ir.templates
        # test_import_tsv
        @test rd_count() == 0
        r = rd_start_import(c, "example.tsv")
        @test "cms/admin/redirects/confirm_import.html" in r.templates
        ir = rd_process_import(c, r; from_index = 0, to_index = 1, permanent = true)
        @test "cms/admin/redirects/import_summary.html" in ir.templates
        @test rd_count() == 2
        delete!(objects(RdRedirect))
    end
    rd_block(; fixture = false, WAGTAIL_REDIRECTS_FILE_STORAGE = "cache") do
        c, _ = rd_login()
        # test_import_xlsx_with_cache_store_engine
        r = rd_start_import(c, "example.xlsx")
        @test "cms/admin/redirects/confirm_import.html" in r.templates
        ir = rd_process_import(c, r; follow = true, from_index = 0, to_index = 1, permanent = true)
        @test "cms/admin/redirects/index.html" in ir.templates
        @test rd_count() == 3
        delete!(objects(RdRedirect))
        # test_process_validation_works_when_using_plaintext_files_and_cache
        r = rd_start_import(c, "example.csv")
        @test "cms/admin/redirects/confirm_import.html" in r.templates
        ir = rd_process_import(c, r; permanent = true)
        @test "cms/admin/redirects/confirm_import.html" in ir.templates
    end
end

# --- test_import_command.py ------------------------------------------------------------------------------------------

"call_command(\"import_redirects\", ...), its output."
function rd_import_cmd(args...; stdin = "", kw...)
    out = IOBuffer()
    call_command("import_redirects", args...; stdout = out, stdin = stdin, kw...)
    String(take!(out))
end

@testset "TestImportCommand" begin
    rd_block(; fixture = false) do
        # test_empty_command_raises_errors
        @test_throws Juango.CommandError rd_import_cmd()
        # test_missing_file_raises_error
        e = try rd_import_cmd(; src = "random"); nothing catch err; err end
        @test e !== nothing && occursin("Missing file 'random'", sprint(showerror, e))
        # test_invalid_extension_raises_error
        e = try rd_import_cmd(; src = joinpath(RD_FILES, "example.yaml")); nothing catch err; err end
        @test e !== nothing && occursin("Invalid format 'yaml'", sprint(showerror, e))
        # test_empty_file_raises_error
        rd_with_file("") do path
            e = try rd_import_cmd(; src = path); nothing catch err; err end
            @test e !== nothing && occursin("File '$path' is empty", sprint(showerror, e))
        end
        # test_header_are_not_imported
        rd_with_file("from,to") do path
            rd_import_cmd(; src = path, format = "csv")
            @test rd_count() == 0
        end
        # test_format_gets_picked_up_from_file_extension
        rd_import_cmd(; src = joinpath(RD_FILES, "example.csv"))
        @test rd_count() == 2
        delete!(objects(RdRedirect))
        # test_binary_formats_are_supported
        rd_import_cmd(; src = joinpath(RD_FILES, "example.xlsx"))
        @test rd_count() == 3
        delete!(objects(RdRedirect))
        # test_redirect_gets_imported
        rd_with_file("from,to\n/alpha,http://omega.test/") do path
            rd_import_cmd(; src = path, format = "csv")
            @test rd_count() == 1
            r = first(objects(RdRedirect))
            @test r.old_path == "/alpha"
            @test r.redirect_link == "http://omega.test/"
            @test r.is_permanent === true
        end
        delete!(objects(RdRedirect))
        # test_trailing_slash_gets_stripped
        rd_with_file("from,to\n/alpha/,http://omega.test/") do path
            rd_import_cmd(; src = path, format = "csv")
            r = first(objects(RdRedirect))
            @test r.old_path == "/alpha"
            @test r.redirect_link == "http://omega.test/"
        end
        delete!(objects(RdRedirect))
        # test_site_id_does_not_exist (Juango's DoesNotExist says "Site.DoesNotExist: no object matches ...", not Django's
        # "Site matching query does not exist.")
        e = try rd_import_cmd(; src = "random", site = 5); nothing catch err; err end
        @test e isa Juango.DoesNotExist && e.model === RdSite
        # test_redirect_gets_added_to_site
        rd_with_file("from,to\n/alpha/,http://omega.test/") do path
            current = first(objects(RdSite))
            site = create(RdSite; hostname = "random.test", root_page_id = current.root_page_id)
            rd_import_cmd(; src = path, site = site.id, format = "csv")
            r = first(objects(RdRedirect))
            @test r.old_path == "/alpha"
            @test r.redirect_link == "http://omega.test/"
            @test r.site_id == site.id
        end
        delete!(objects(RdRedirect))
        # test_temporary_redirect
        rd_with_file("from,to\n/alpha/,http://omega.test/") do path
            rd_import_cmd(; src = path, permanent = false, format = "csv")
            r = first(objects(RdRedirect))
            @test r.old_path == "/alpha"
            @test r.redirect_link == "http://omega.test/"
            @test r.is_permanent === false
        end
        delete!(objects(RdRedirect))
        # test_duplicate_from_links_get_skipped
        rd_with_file("from,to\n/alpha/,http://omega.test/\n/alpha/,http://omega2.test/\n") do path
            rd_import_cmd(; src = path, permanent = false, format = "csv")
            @test rd_count() == 1
        end
        delete!(objects(RdRedirect))
        # test_non_absolute_to_links_get_skipped
        rd_with_file("from,to\n/alpha/,/omega.test/\n") do path
            out = rd_import_cmd(; src = path, permanent = false, format = "csv")
            @test rd_count() == 0
            @test occursin("Errors: 1", out)
        end
        # test_from_links_are_converted_to_relative
        rd_with_file("from,to\nhttp://alpha.test/alpha/,http://omega.test/\n") do path
            rd_import_cmd(; src = path, format = "csv")
            @test rd_count() == 1
            r = first(objects(RdRedirect))
            @test r.old_path == "/alpha"
            @test r.redirect_link == "http://omega.test/"
        end
        delete!(objects(RdRedirect))
        # test_column_index_are_used
        rd_with_file("priority,from,year,to\n5,/alpha,2020,http://omega.test/") do path
            rd_import_cmd("--src=$path", "--from=1", "--to=3", "--format=csv")
            @test rd_count() == 1
            r = first(objects(RdRedirect))
            @test r.old_path == "/alpha"
            @test r.redirect_link == "http://omega.test/"
            @test r.is_permanent === true
        end
        delete!(objects(RdRedirect))
        # test_nothing_gets_saved_on_dry_run
        rd_with_file("from,to\n/alpha,http://omega.test/") do path
            rd_import_cmd(; src = path, format = "csv", dry_run = true)
            @test rd_count() == 0
        end
        # test_successful_ask_imports_redirect (any answer starting with "y", in any case, is a yes)
        rd_with_file("from,to\n/alpha,http://omega.test/") do path
            for answer in ["Y", "yessica haircut"]
                rd_import_cmd(; src = path, format = "csv", ask = true, stdin = answer * "\n")
                @test rd_count() == 1
                delete!(objects(RdRedirect))
            end
        end
        # test_native_ask_imports_redirect (the default, N: an empty or unknown answer is a no)
        rd_with_file("from,to\n/alpha,http://omega.test/") do path
            for answer in ["N", "", "whatever"]
                out = rd_import_cmd(; src = path, format = "csv", ask = true, stdin = answer * "\n")
                @test count("1. Found /alpha -> http://omega.test/ Create? y/N: ", out) == 1
                @test rd_count() == 0
            end
        end
        # test_offset_parameter
        four = "from,to\n/one,http://one.test/\n/two,http://two.test/\n/three,http://three.test/\n/four,http://four.test/"
        rd_with_file(four) do path
            rd_import_cmd(; src = path, format = "csv", offset = 2)
            rs = collect(order_by(objects(RdRedirect), "id"))
            @test length(rs) == 2
            @test rs[1].old_path == "/three"
            @test rs[1].redirect_link == "http://three.test/"
            @test rs[1].is_permanent === true
            @test rs[2].old_path == "/four"
            @test rs[2].redirect_link == "http://four.test/"
        end
        delete!(objects(RdRedirect))
        # test_limit_parameter
        rd_with_file(four) do path
            rd_import_cmd(; src = path, format = "csv", limit = 1)
            rs = collect(objects(RdRedirect))
            @test length(rs) == 1
            @test rs[1].old_path == "/one"
            @test rs[1].redirect_link == "http://one.test/"
            @test rs[1].is_permanent === true
        end
    end
end

# --- test_import_forms.py, test_import_utils.py, test_tmp_storages.py ------------------------------------------------

@testset "TestImportForm" begin
    # test_file_input_generates_proper_accept
    form = JuangoCMS.redirect_import_form(["csv", "tsv"])
    @test occursin("accept=\".csv,.tsv\"", string(Juango.as_table(form)))
end

@testset "TestConfirmImportForm" begin
    rd_block(; fixture = false) do
        choices(form) = Juango.field_choices(form.fields[findfirst(f -> f.name === :from_index, form.fields)])
        # test_choices_get_appended_with_intro_label_if_multiple
        form = JuangoCMS.confirm_import_form(["From", "To"])
        @test first(choices(form)).first == ""
        @test first(choices(form)).second == "---"
        # test_choices_does_not_get_generated_label_if_single_choice
        form = JuangoCMS.confirm_import_form(["Hi"])
        @test first(choices(form)).first != ""
        @test first(choices(form)).second != "---"
    end
end

@testset "TestImportUtils" begin
    # test_writing_file_with_format
    content = read(joinpath(RD_FILES, "example.csv"))
    fmt = only(f for f in JuangoCMS.get_import_formats() if f isa JuangoCMS.CSVImportFormat)
    storage = JuangoCMS.write_to_file_storage(content, fmt)
    @test storage isa JuangoCMS.ImportTempFolderStorage
    @test read(JuangoCMS.storage_full_path(storage)) == content
    JuangoCMS.storage_remove!(storage)
    # test_that_cache_storage_are_returned
    override_settings(; WAGTAIL_REDIRECTS_FILE_STORAGE = "cache") do
        @test JuangoCMS.get_file_storage() === JuangoCMS.RedirectsCacheStorage
    end
    # test_that_temp_folder_storage_are_returned_as_default
    @test JuangoCMS.get_file_storage() === JuangoCMS.ImportTempFolderStorage
    # test_invalid_file_storage_raises_errors
    override_settings(; WAGTAIL_REDIRECTS_FILE_STORAGE = "INVALID") do
        e = try JuangoCMS.get_file_storage(); nothing catch err; err end
        @test e !== nothing && occursin("Invalid file storage, must be either 'tmp_file' or 'cache'", sprint(showerror, e))
    end
end

@testset "CacheStorageTests" begin
    # test_cache_storage_save_and_remove
    storage = JuangoCMS.ImportCacheStorage(; name = "testfile.txt")
    content = Vector{UInt8}("hello world")
    JuangoCMS.storage_save!(storage, content)
    key = JuangoCMS.cache_prefix(storage) * storage.name
    @test Juango.cache_get(key) == content
    JuangoCMS.storage_remove!(storage)
    @test Juango.cache_get(key) === nothing
end
