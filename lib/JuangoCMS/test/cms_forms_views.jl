# The forms' admin views (src/forms/admin.jl), with Wagtail's own tests ported: wagtail/contrib/forms/tests/test_views.py's
# TestFormResponsesPanel*, TestFormsIndex, TestFormsSubmissionsList and TestFormsSubmissionsExport (the rest of the file is
# in cms_forms_admin.jl). Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where
# it would be: TestFormsIndexWithLocalisationEnabled (JuangoCMS has no locales). BeautifulSoup lookups are regexes on the
# HTML; Wagtail's fixed page ids (2: the home page) are looked up by path (ids aren't reset between tests here).
# julia --project=test lib/JuangoCMS/test/cms_forms_views.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(FP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_forms_setup.jl"))


# --- the editor's submissions panel ---------------------------------------------------------------------------------

@testset "TestFormResponsesPanel" begin
    fp_block(; fixture = false) do
        fpage = fp_make_form_page()
        # (Wagtail binds the panel to an anonymous request and a page form: JuangoCMS's panel renders from the page)
        panel = FormSubmissionsPanel()
        # test_render_without_submissions
        @test !JuangoCMS.is_shown(panel, fpage)
        # test_render_with_submissions
        post(Client(), "/contact-us/", Dict("your_email" => "bob@example.com", "your_message" => "hello world",
                                            "your_choices" => ["foo", "bar", "baz"]))
        @test JuangoCMS.is_shown(panel, fpage)
        result = JuangoCMS.render_panel(panel, nothing; instance = fpage)
        url = fp_url("list_submissions"; page_id = fpage.id)
        @test occursin("<a href=\"$url\">1</a>", result)
    end
end

@testset "TestFormResponsesPanelWithNewPage" begin
    # test_render_without_submissions
    @test !JuangoCMS.is_shown(FormSubmissionsPanel(), CT.FormPage())
    @test JuangoCMS.render_panel(FormSubmissionsPanel(), nothing; instance = CT.FormPage()) == ""
end

@testset "TestFormResponsesPanelWithCustomSubmissionClass" begin
    fp_block(; fixture = false) do
        fpage = fp_make_form_page_with_custom_submission()
        test_user = fp_create_user("user-n1kola")
        panel = FormSubmissionsPanel()
        # test_render_without_submissions
        @test !JuangoCMS.is_shown(panel, fpage)
        # test_render_with_submissions
        fp_submission(CT.CustomFormPageSubmission; user = test_user, page_id = fpage.id,
                      form_data = Dict("your_email" => "email@domain.com", "your_message" => "hi joe",
                                       "your_choices" => Dict("foo" => "", "bar" => "", "baz" => "")),
                      submit_time = "2017-08-29T12:00:00.000Z")
        @test JuangoCMS.is_shown(panel, fpage)
        url = fp_url("list_submissions"; page_id = fpage.id)
        @test occursin("<a href=\"$url\">1</a>", JuangoCMS.render_panel(panel, nothing; instance = fpage))
    end
end

# --- TestFormsIndex -------------------------------------------------------------------------------------------------

const FP_INDEX_MODELS = Any[CT.FormPage, FP.FormPageWithRedirect, FP.FormPageWithCustomFormBuilder, CT.FormPageWithCustomSubmission,
                            FP.FormPageWithCustomSubmissionListView, FP.JadeFormPage, FP.FormPageDemo, FP.HeadlessForm]
fp_in(page, pages) = any(p -> p.id == page.id, pages)

@testset "TestFormsIndex" begin
    fp_block() do
        form_page = spage("/home/contact-us/")
        # (a revision, so latest_revision_created_at is set and the page is first in the default order)
        save_revision!(form_page)
        # make_form_pages: 100 form pages under 'contact-us', for the pagination
        for i in 0:99
            fp_add(form_page, FP_INDEX_MODELS[i % length(FP_INDEX_MODELS) + 1]; title = "Form $i", slug = "form-$i", live = true)
        end
        form_page = spage("/home/contact-us/")
        c, _ = fp_login(; username = "siteeditor")
        idx = fp_url("index")
        # test_forms_index
        r = get(c, idx)
        @test r.status == 200 && "cms/admin/forms/index.html" in r.templates
        # (JuangoCMS: the sidebar's menu item, Wagtail's FormsMenuItem, for those who may see some form's submissions)
        @test occursin("<a href=\"$idx\">Forms</a>", text(r))
        @test !occursin("<a href=\"$idx\">Forms</a>", text(get(fp_login(; username = "eventeditor")[1], fp_admin("home"))))
        # test_forms_index_pagination
        r = get(c, idx; data = Dict("p" => "2"))
        @test r.status == 200 && "cms/admin/forms/index.html" in r.templates
        @test r.context["page_obj"].number == 2
        # test_forms_index_pagination_invalid
        r = get(c, idx; data = Dict("p" => "Hello world!"))
        @test r.status == 200 && "cms/admin/forms/index.html" in r.templates
        @test r.context["page_obj"].number == 1
        # test_forms_index_pagination_out_of_range
        r = get(c, idx; data = Dict("p" => "99999"))
        @test r.status == 200 && "cms/admin/forms/index.html" in r.templates
        @test r.context["page_obj"].number == r.context["paginator"].num_pages
        # test_can_see_forms_with_permission
        r = get(c, idx)
        @test r.status == 200
        @test fp_in(form_page, r.context["form_pages"])
        @test length(r.context["form_pages"]) == 20
        # test_cant_see_forms_after_filter_form_submissions_for_user_hook
        construct_forms_for_user = (user, qs) -> user.is_superuser ? qs : Juango.none(qs)
        r = get(c, idx)
        @test fp_in(form_page, r.context["form_pages"]) && length(r.context["form_pages"]) == 20
        r = with_hook(() -> get(c, idx), "filter_form_submissions_for_user", construct_forms_for_user)
        @test !fp_in(form_page, r.context["form_pages"]) && length(r.context["form_pages"]) == 0
        # test_search
        r = get(c, idx; data = Dict("q" => "Form 10"))
        @test !fp_in(form_page, r.context["form_pages"])
        @test sort([p.title for p in r.context["form_pages"]]) == ["Form 10"]
        # test_filter_by_page_type
        content_type_ids = [get_for_model(FP.FormPageWithRedirect).id, get_for_model(FP.FormPageDemo).id]
        r = get(c, idx; data = Dict("content_type" => string.(content_type_ids)))
        html = text(r)
        inputs = [parse(Int, m[1]) for m in eachmatch(r"<input type=\"checkbox\" name=\"content_type\" value=\"(\d+)\"", html)]
        @test sort(inputs) == sort([get_for_model(T).id for T in FP_INDEX_MODELS])
        selected = [parse(Int, m[1]) for m in eachmatch(r"<input type=\"checkbox\" name=\"content_type\" value=\"(\d+)\" checked", html)]
        @test length(selected) == 2
        @test sort(selected) == sort(content_type_ids)
        @test !fp_in(form_page, r.context["form_pages"])
        @test Set(typeof(p) for p in r.context["form_pages"]) == Set([FP.FormPageWithRedirect, FP.FormPageDemo])
        # test_search_and_filter
        r = get(c, idx; data = Dict("q" => "Contact", "content_type" => string(get_for_model(CT.FormPage).id)))
        @test fp_in(form_page, r.context["form_pages"])
        # (the fixture's "Contact us one more time" is a FormPageWithCustomSubmission, not a FormPage)
        @test [p.title for p in r.context["form_pages"]] == ["Contact us"]
        # test_cannot_see_forms_without_permission
        c2, _ = fp_login(; username = "admin_only_user")
        @test fp_redirects(get(c2, idx), fp_admin("home"))
        c3, _ = fp_login(; username = "eventeditor")
        r = get(c3, idx)
        @test r.status == 200
        @test !fp_in(form_page, r.context["form_pages"])
        @test length(r.context["form_pages"]) == 0
    end
end

# TestFormsIndexWithLocalisationEnabled: left out (test_forms_index, test_forms_index_pagination,
# test_switcher_doesnt_show_with_i18n_disabled): JuangoCMS has no locales (WAGTAIL_I18N_ENABLED, copy_for_translation).

# --- TestFormsSubmissionsList ---------------------------------------------------------------------------------------

"TestFormsSubmissionsList's setUp: two form pages, three submissions (the new one saved first), a superuser logged in."
function fp_list_setup()
    form_page = fp_make_form_page()
    other_form_page = fp_make_form_page(; slug = "other-form-page")
    fp_submission(; page_id = form_page.id, submit_time = "2014-01-01T12:00:00.000Z",
                  form_data = Dict("your_email" => "new@example.com", "your_message" => "this is a fairly new message", "your_choices" => ["foo", "baz"]))
    fp_submission(; page_id = form_page.id, submit_time = "2013-01-01T12:00:00.000Z",
                  form_data = Dict("your_email" => "old@example.com", "your_message" => "this is a really old message"))
    fp_submission(; page_id = other_form_page.id, submit_time = "2012-01-01T12:00:00.000Z",
                  form_data = Dict("your_email" => "older@example.com", "your_message" => "this is a really really old message for a different form"))
    c, _ = fp_login()
    form_page, other_form_page, c
end
fp_make_list_submissions(page) = for _ in 1:100; create(FormSubmission; page_id = page.id, form_data = Dict("hello" => "world")); end

@testset "TestFormsSubmissionsList" begin
    fp_block(; fixture = false) do
        form_page, other_form_page, c = fp_list_setup()
        list_url = fp_url("list_submissions"; page_id = form_page.id)
        # test_export_urls_include_filters
        r = get(c, list_url; data = Dict("name" => "Alice"))
        for format in ("xlsx", "csv")
            expected_url = list_url * "?" * Juango.urlencode(["name" => "Alice", "export" => format])
            @test occursin("data-w-action-url-value=\"" * Juango.escape_html(expected_url) * "\"", text(r))
        end
        # test_list_submissions
        r = get(c, list_url)
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 2
        @test occursin("foo, baz", text(r))            # (list values within the submissions)
        # test_list_submissions_for_other_page
        r = get(c, fp_url("list_submissions"; page_id = other_form_page.id))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 1
        # test_list_submissions_with_non_form_page (a 404, not a 500)
        @test get(c, fp_url("list_submissions"; page_id = page_at("/home/").id)).status == 404
        # test_list_submissions_after_filter_form_submissions_for_user_hook
        r = get(c, list_url)
        @test r.status == 200 && length(r.context["data_rows"]) == 2
        r = with_hook(() -> get(c, list_url), "filter_form_submissions_for_user", fp_hook_none())
        @test fp_redirects(r, "/admin/")
        # test_list_submissions_filtering_date_from
        r = get(c, list_url; data = Dict("date_from" => "01/01/2014"))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 1
        # test_list_submissions_filtering_date_to
        r = get(c, list_url; data = Dict("date_to" => "12/31/2013"))
        @test r.status == 200 && length(r.context["data_rows"]) == 1
        # test_list_submissions_filtering_range
        params = ["date_from" => "12/31/2013", "date_to" => "01/02/2014"]
        r = get(c, list_url * "?" * Juango.urlencode(params))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 1
        @test fp_next_input(text(r), fp_url("delete_submissions"; page_id = form_page.id)) == list_url * "?" * Juango.urlencode(params)
        # test_list_submissions_filtering_results
        r = get(c, fp_url("list_submissions_results"; page_id = form_page.id) * "?" * Juango.urlencode(params))
        @test r.status == 200
        @test !("cms/admin/forms/submissions_index.html" in r.templates) && "cms/admin/forms/list_submissions.html" in r.templates
        @test length(r.context["data_rows"]) == 1
        # (the next URL is the index's, not the results', with the filter's parameters)
        @test fp_next_input(text(r), fp_url("delete_submissions"; page_id = form_page.id)) == list_url * "?" * Juango.urlencode(params)
        # test_list_submissions_default_order (the most recent first)
        r = get(c, list_url)
        @test "this is a fairly new message" in r.context["data_rows"][1]["fields"]
        # test_list_submissions_url_params_ordering_recent_first
        r = get(c, list_url; data = Dict("order_by" => "-submit_time"))
        @test "this is a fairly new message" in r.context["data_rows"][1]["fields"]
        # test_list_submissions_url_params_ordering_oldest_first
        r = get(c, list_url; data = Dict("order_by" => "submit_time"))
        @test "this is a really old message" in r.context["data_rows"][1]["fields"]
        fp_make_list_submissions(form_page)
        # test_list_submissions_pagination
        r = get(c, list_url; data = Dict("p" => "2"))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test r.context["page_obj"].number == 2
        # (the delete form's next input points back to the list, with the same page)
        @test fp_next_input(text(r), fp_url("delete_submissions"; page_id = form_page.id)) == "$list_url?p=2"
        # test_list_submissions_pagination_invalid
        r = get(c, list_url; data = Dict("p" => "Hello World!"))
        @test r.status == 200 && r.context["page_obj"].number == 1
        # test_list_submissions_pagination_out_of_range
        r = get(c, list_url; data = Dict("p" => "99999"))
        @test r.status == 200 && r.context["page_obj"].number == r.context["paginator"].num_pages
    end
end

# --- TestFormsSubmissionsExport -------------------------------------------------------------------------------------

"TestFormsSubmissionsExport's setUp: a form page, two submissions, a superuser logged in."
function fp_export_setup()
    form_page = fp_make_form_page()
    fp_create_submission(form_page, Dict("your_email" => "old@example.com", "your_message" => "this is a really old message",
                                         "your_choices" => ["foo", "baz"]), "2013-01-01T12:00:00")
    fp_create_submission(form_page, Dict("your_email" => "new@example.com", "your_message" => "this is a fairly new message"),
                         "2014-01-01T12:00:00")
    c, _ = fp_login()
    form_page, c
end
fp_export(c, page, params...) = post(c, fp_url("list_submissions"; page_id = page.id), Dict{String,Any}();
                                     query_params = Dict{String,Any}(params...))
const FP_HEADER = "Submission date,Your email,Your message,Your choices\r"
fp_old_line() = fp_csv_time("2013-01-01 12:00:00") * ",old@example.com,this is a really old message,\"foo, baz\"\r"
fp_new_line() = fp_csv_time("2014-01-01 12:00:00") * ",new@example.com,this is a fairly new message,\r"

@testset "TestFormsSubmissionsExport" begin
    fp_block(; fixture = false) do
        form_page, c = fp_export_setup()
        # test_list_submissions_csv_export
        r = fp_export(c, form_page, "export" => "csv")
        @test r.status == 200
        data_lines = fp_lines(r)
        @test data_lines[1] == FP_HEADER
        @test data_lines[2] == fp_old_line()
        @test data_lines[3] == fp_new_line()
        # test_list_submissions_xlsx_export
        r = fp_export(c, form_page, "export" => "xlsx")
        @test r.status == 200
        cells = Juango.read_xlsx(Vector{UInt8}(r.body))
        @test cells[1] == ["Submission date", "Your email", "Your message", "Your choices"]
        @test Juango.excel_date(cells[2][1]) == DateTime(2013, 1, 1, 12, 0)
        @test cells[2][2:end] == ["old@example.com", "this is a really old message", "foo, baz"]
        @test Juango.excel_date(cells[3][1]) == DateTime(2014, 1, 1, 12, 0)
        @test cells[3][2:end] == ["new@example.com", "this is a fairly new message", nothing]
        @test length(cells) == 3
        # test_list_submissions_csv_export_with_date_from_filtering
        r = fp_export(c, form_page, "export" => "csv", "date_from" => "01/01/2014")
        @test r.status == 200
        @test fp_lines(r)[1] == FP_HEADER && fp_lines(r)[2] == fp_new_line()
        # test_list_submissions_csv_export_with_date_to_filtering
        r = fp_export(c, form_page, "export" => "csv", "date_to" => "12/31/2013")
        @test r.status == 200
        @test fp_lines(r)[1] == FP_HEADER && fp_lines(r)[2] == fp_old_line()
        # test_list_submissions_csv_export_with_range_filtering
        r = fp_export(c, form_page, "export" => "csv", "date_from" => "12/31/2013", "date_to" => "01/02/2014")
        @test r.status == 200
        @test fp_lines(r)[1] == FP_HEADER && fp_lines(r)[2] == fp_new_line()
        # test_list_submissions_csv_export_after_filter_form_submissions_for_user_hook
        r = fp_export(c, form_page, "export" => "csv")
        @test r.status == 200
        @test fp_lines(r)[1:3] == [FP_HEADER, fp_old_line(), fp_new_line()]
        r = with_hook(() -> fp_export(c, form_page, "export" => "csv"), "filter_form_submissions_for_user", fp_hook_none())
        @test fp_redirects(r, "/admin/")
        # test_non_export_requires_get (a POST without export redirects to the list)
        r = fp_export(c, form_page, "date_from" => "01/01/2014")
        @test fp_redirects(r, fp_url("list_submissions"; page_id = form_page.id) * "?date_from=01%2F01%2F2014")
        # test_list_submissions_xlsx_export_formula_injection
        fp_create_submission(form_page, Dict("your_email" => "=cmd|' /C calc'!A0", "your_message" => "=cmd|' /C calc'!A0"), "2015-01-01T12:00:00")
        r = fp_export(c, form_page, "export" => "xlsx")
        @test r.status == 200
        rows = Juango.read_xlsx(Vector{UInt8}(r.body))
        @test rows[4][2] == "=cmd|' /C calc'!A0"
        # (a string, not a formula: the sheet has no <f> element)
        sheet = String(Juango.unzip_entries(Vector{UInt8}(r.body))["xl/worksheets/sheet1.xml"])
        @test !occursin("<f>", sheet)
    end
    fp_block(; fixture = false) do
        form_page, c = fp_export_setup()
        for i in 0:99
            fp_create_submission(form_page, Dict("your-email" => "new@example-$i.com", "your-message" => "I like things x $i"), "2014-01-01T12:00:00")
        end
        # test_list_submissions_csv_large_export (not paginated)
        r = fp_export(c, form_page, "export" => "csv")
        @test r.status == 200
        @test length(fp_lines(r)) == 104
        # test_export_requires_post (a GET ignores export: the list, paginated)
        r = get(c, fp_url("list_submissions"; page_id = form_page.id); query_params = Dict("export" => "csv"))
        @test r.status == 200
        @test Juango.getheader(r, "Content-Type") == "text/html; charset=utf-8"
        @test fp_count(r, "name=\"selected-submissions\"") == 20
    end
    fp_block(; fixture = false) do
        form_page, c = fp_export_setup()
        # test_list_submissions_csv_export_with_unicode_in_submission
        fp_submission(; page_id = form_page.id, form_data = Dict("your_email" => "unicode@example.com", "your_message" => "こんにちは、世界"),
                      submit_time = "2014-01-02T12:00:00.000Z")
        r = fp_export(c, form_page, "date_from" => "01/02/2014", "export" => "csv")
        @test r.status == 200
        @test occursin("こんにちは、世界", fp_lines(r)[2])
    end
    fp_block(; fixture = false) do
        form_page, c = fp_export_setup()
        # test_list_submissions_csv_export_with_unicode_in_field
        create(CT.FormField; page = form_page, sort_order = 2, label = "Выберите самую любимую IDE для разработке на Python",
               help_text = "Вы можете выбрать только один вариант", field_type = "radio", required = true, choices = "PyCharm,vim,nano")
        fp_submission(; page_id = form_page.id, submit_time = "2014-01-02T12:00:00.000Z",
                      form_data = Dict("your_email" => "unicode@example.com", "your_message" => "We don't need unicode here",
                                       "u0412u044bu0431u0435u0440u0438u0442u0435_u0441u0430u043cu0443u044e_u043bu044eu0431u0438u043cu0443u044e_ide_u0434u043bu044f_u0440u0430u0437u0440u0430u0431u043eu0442u043au0435_u043du0430_python" => "vim"))
        r = fp_export(c, form_page, "date_from" => "01/02/2014", "export" => "csv")
        @test r.status == 200
        @test occursin("Выберите самую любимую IDE для разработке на Python", fp_lines(r)[1])
        @test occursin("vim", fp_lines(r)[2])
    end
end
