# The forms' admin, continued (src/forms/admin.jl, and form pages in the page editor), with Wagtail's own tests ported:
# wagtail/contrib/forms/tests/test_views.py's TestCustomFormsSubmissionsExport, TestCustomFormsSubmissionsList,
# TestDeleteFormSubmission, TestDeleteCustomFormSubmission, TestFormsWithCustomSubmissionsList,
# TestFormsWithCustomFormBuilderSubmissionsList, TestDuplicateFormFieldLabels, TestPreview, TestFormPageCreate and
# TestFormPageEdit (the start of the file is in cms_forms_views.jl). Wagtail's test classes are the testsets, their test
# methods comments. Differences, each noted where it is: the preview error's text is JuangoCMS's; Wagtail's fixed ids
# (page 2, submission 1) are looked up (ids aren't reset between tests here).
# julia --project=test lib/JuangoCMS/test/cms_forms_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(FP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_forms_setup.jl"))

fp_list(page) = fp_url("list_submissions"; page_id = page.id)
fp_csv(c, page, params...) = post(c, fp_list(page), Dict{String,Any}(); query_params = Dict{String,Any}(params...))

# --- submissions of a page with its own submission class ------------------------------------------------------------

"TestCustomFormsSubmissionsExport's (and TestCustomFormsSubmissionsList's) setUp: two submissions by users who aren't editors."
function fp_custom_list_setup()
    form_page = fp_make_form_page_with_custom_submission()
    fp_submission(CT.CustomFormPageSubmission; user = fp_create_user("user-john"), page_id = form_page.id, submit_time = "2013-01-01T12:00:00.000Z",
                  form_data = Dict("your_email" => "old@example.com", "your_message" => "this is a really old message"))
    fp_submission(CT.CustomFormPageSubmission; user = fp_create_user("user-m1kola"), page_id = form_page.id, submit_time = "2014-01-01T12:00:00.000Z",
                  form_data = Dict("your_email" => "new@example.com", "your_message" => "this is a fairly new message"))
    c, _ = fp_login()
    form_page, c
end
const FP_CUSTOM_HEADER = "User email,Submission date,Your email,Your message,Your choices\r"
fp_john_line() = "user-john@example.com," * fp_csv_time("2013-01-01 12:00:00") * ",old@example.com,this is a really old message,\r"
fp_m1kola_line() = "user-m1kola@example.com," * fp_csv_time("2014-01-01 12:00:00") * ",new@example.com,this is a fairly new message,\r"

@testset "TestCustomFormsSubmissionsExport" begin
    fp_block(; fixture = false) do
        form_page, c = fp_custom_list_setup()
        # test_list_submissions_csv_export
        r = fp_csv(c, form_page, "export" => "csv")
        @test r.status == 200
        @test fp_lines(r)[1:3] == [FP_CUSTOM_HEADER, fp_john_line(), fp_m1kola_line()]
        # test_list_submissions_csv_export_with_date_from_filtering
        r = fp_csv(c, form_page, "export" => "csv", "date_from" => "01/01/2014")
        @test r.status == 200 && fp_lines(r)[1:2] == [FP_CUSTOM_HEADER, fp_m1kola_line()]
        # test_list_submissions_csv_export_with_date_to_filtering
        r = fp_csv(c, form_page, "export" => "csv", "date_to" => "12/31/2013")
        @test r.status == 200 && fp_lines(r)[1:2] == [FP_CUSTOM_HEADER, fp_john_line()]
        # test_list_submissions_csv_export_with_range_filtering
        r = fp_csv(c, form_page, "export" => "csv", "date_from" => "12/31/2013", "date_to" => "01/02/2014")
        @test r.status == 200 && fp_lines(r)[1:2] == [FP_CUSTOM_HEADER, fp_m1kola_line()]
        # test_list_submissions_csv_export_with_unicode_in_submission
        fp_submission(CT.CustomFormPageSubmission; user = fp_create_user("user-bob"), page_id = form_page.id, submit_time = "2014-01-02T12:00:00.000Z",
                      form_data = Dict("your_email" => "unicode@example.com", "your_message" => "こんにちは、世界"))
        r = fp_csv(c, form_page, "date_from" => "01/02/2014", "export" => "csv")
        @test r.status == 200 && occursin("こんにちは、世界", fp_lines(r)[2])
    end
    fp_block(; fixture = false) do
        form_page, c = fp_custom_list_setup()
        # test_list_submissions_csv_export_with_unicode_in_field
        create(CT.FormFieldWithCustomSubmission; page = form_page, sort_order = 2, label = "Выберите самую любимую IDE для разработке на Python",
               help_text = "Вы можете выбрать только один вариант", field_type = "radio", required = true, choices = "PyCharm,vim,nano")
        fp_submission(CT.CustomFormPageSubmission; user = fp_create_user("user-bob"), page_id = form_page.id, submit_time = "2014-01-02T12:00:00.000Z",
                      form_data = Dict("your-email" => "unicode@example.com", "your-message" => "We don't need unicode here",
                                       "u0412u044bu0431u0435u0440u0438u0442u0435_u0441u0430u043cu0443u044e_u043bu044eu0431u0438u043cu0443u044e_ide_u0434u043bu044f_u0440u0430u0437u0440u0430u0431u043eu0442u043au0435_u043du0430_python" => "vim"))
        r = fp_csv(c, form_page, "date_from" => "01/02/2014", "export" => "csv")
        @test r.status == 200
        @test occursin("Выберите самую любимую IDE для разработке на Python", fp_lines(r)[1])
        @test occursin("vim", fp_lines(r)[2])
    end
end

const FP_USEREMAIL_TH = "<th id=\"useremail\" class=\"\">User email</th>"

@testset "TestCustomFormsSubmissionsList" begin
    fp_block(; fixture = false) do
        form_page, c = fp_custom_list_setup()
        list_url = fp_list(form_page)
        # test_list_submissions
        r = get(c, list_url)
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 2
        # (the submission class's own field is in the listing)
        @test occursin(FP_USEREMAIL_TH, text(r))
        @test occursin("<td>user-m1kola@example.com</td>", text(r)) && occursin("<td>user-john@example.com</td>", text(r))
        # test_list_submissions_filtering_date_from
        r = get(c, list_url; data = Dict("date_from" => "01/01/2014"))
        @test r.status == 200 && length(r.context["data_rows"]) == 1
        @test occursin(FP_USEREMAIL_TH, text(r)) && occursin("<td>user-m1kola@example.com</td>", text(r))
        # test_list_submissions_filtering_date_to
        r = get(c, list_url; data = Dict("date_to" => "12/31/2013"))
        @test r.status == 200 && length(r.context["data_rows"]) == 1
        @test occursin(FP_USEREMAIL_TH, text(r)) && occursin("<td>user-john@example.com</td>", text(r))
        # test_list_submissions_filtering_range
        r = get(c, list_url; data = Dict("date_from" => "12/31/2013", "date_to" => "01/02/2014"))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates && length(r.context["data_rows"]) == 1
        @test occursin(FP_USEREMAIL_TH, text(r)) && occursin("<td>user-m1kola@example.com</td>", text(r))
        # make_list_submissions
        for i in 0:99
            create(CT.CustomFormPageSubmission; user = fp_create_user("generated-username-$i"), page_id = form_page.id,
                   form_data = Dict("your_email" => "generated-your-email-$i", "your_message" => "generated-your-message-$i"))
        end
        # test_list_submissions_pagination
        r = get(c, list_url; data = Dict("p" => "2"))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test r.context["page_obj"].number == 2
        @test occursin(FP_USEREMAIL_TH, text(r))
        @test fp_count(r, "generated-username-") == 20
        @test fp_next_input(text(r), fp_url("delete_submissions"; page_id = form_page.id)) == "$list_url?p=2"
        # test_list_submissions_pagination_invalid
        r = get(c, list_url; data = Dict("p" => "Hello World!"))
        @test r.status == 200 && r.context["page_obj"].number == 1
        # test_list_submissions_pagination_out_of_range
        r = get(c, list_url; data = Dict("p" => "99999"))
        @test r.status == 200 && r.context["page_obj"].number == r.context["paginator"].num_pages
    end
end

# --- deleting submissions -----------------------------------------------------------------------------------------

fp_delete_url(page, ids...) = fp_url("delete_submissions"; page_id = page.id) *
    (isempty(ids) ? "" : "?" * join(("selected-submissions=$i" for i in ids), "&"))

@testset "TestDeleteFormSubmission" begin
    fp_block() do
        c, _ = fp_login(; username = "siteeditor")
        form_page = spage("/home/contact-us/")
        other_form_page = fp_make_form_page(; slug = "other-form-page")
        delete_url = fp_url("delete_submissions"; page_id = form_page.id)
        list_url = fp_list(form_page)
        # test_delete_submission_show_confirmation
        r = get(c, fp_delete_url(form_page, fp_first().id))
        @test r.status == 200
        @test "cms/admin/forms/confirm_delete.html" in r.templates       # (a GET asks)
        @test count(objects(FormSubmission)) == 2                       # (and deletes nothing)
        @test fp_next_input(text(r), delete_url) == list_url
        # test_delete_submission_with_next_url
        submission_id = fp_first().id
        next_url = list_url * "?p=2"
        r = get(c, fp_delete_url(form_page, submission_id) * "&next=$next_url")
        @test r.status == 200
        @test fp_next_input(text(r), delete_url) == next_url
        r = post(c, delete_url, Dict("selected-submissions" => string(submission_id), "next" => next_url))
        @test fp_redirects(r, next_url)
        # test_delete_submission_for_other_page
        submission = fp_first()
        @test submission.page_id != other_form_page.id
        r = post(c, fp_delete_url(other_form_page, submission.id))
        @test count(objects(FormSubmission)) == 2                       # (still there)
        @test fp_redirects(r, fp_list(other_form_page))
        @test strip(cms_messages(c, r)[1]) == "0 submissions have been deleted."
        # test_delete_submission_bad_permissions
        c2, _ = fp_login(; username = "eventeditor")
        r = post(c2, fp_delete_url(form_page, fp_first().id))
        @test fp_redirects(r, "/admin/")
        @test count(objects(FormSubmission)) == 2
        # test_delete_submission_after_filter_form_submissions_for_user_hook
        r = with_hook(() -> post(c, fp_delete_url(form_page, fp_first().id)), "filter_form_submissions_for_user", fp_hook_none())
        @test fp_redirects(r, "/admin/")
        @test count(objects(FormSubmission)) == 2
        # (Wagtail deletes CustomFormPageSubmission.objects.first().id here: the same id as the first FormSubmission's)
        r = post(c, fp_delete_url(form_page, fp_first().id))
        @test count(objects(FormSubmission)) == 1
        @test fp_redirects(r, list_url)
    end
    fp_block() do
        c, _ = fp_login(; username = "siteeditor")
        form_page = spage("/home/contact-us/")
        # test_delete_submission_with_permissions
        r = post(c, fp_delete_url(form_page, fp_first().id))
        @test count(objects(FormSubmission)) == 1
        @test fp_redirects(r, fp_list(form_page))
        @test strip(cms_messages(c, r)[1]) == "One submission has been deleted."
    end
    fp_block() do
        c, _ = fp_login(; username = "siteeditor")
        form_page = spage("/home/contact-us/")
        # test_delete_multiple_submissions_with_permissions
        r = post(c, fp_delete_url(form_page, fp_first().id, fp_last().id))
        @test count(objects(FormSubmission)) == 0
        @test fp_redirects(r, fp_list(form_page))
    end
end

@testset "TestDeleteCustomFormSubmission" begin
    fp_block() do
        c, _ = fp_login(; username = "siteeditor")
        form_page = spage("/home/contact-us-one-more-time/")
        S = CT.CustomFormPageSubmission
        # test_delete_submission_show_confirmation
        r = get(c, fp_delete_url(form_page, fp_first(S).id))
        @test "cms/admin/forms/confirm_delete.html" in r.templates
        @test count(objects(S)) == 2
        # test_delete_submission_bad_permissions
        c2, _ = fp_login(; username = "eventeditor")
        r = post(c2, fp_delete_url(form_page, fp_first(S).id))
        @test fp_redirects(r, "/admin/")
        @test count(objects(S)) == 2
        # test_delete_submission_with_permissions
        r = post(c, fp_delete_url(form_page, fp_first(S).id))
        @test count(objects(S)) == 1
        @test fp_redirects(r, fp_list(form_page))
    end
    fp_block() do
        c, _ = fp_login(; username = "siteeditor")
        form_page = spage("/home/contact-us-one-more-time/")
        S = CT.CustomFormPageSubmission
        # test_delete_multiple_submissions_with_permissions
        r = post(c, fp_delete_url(form_page, fp_first(S).id, fp_last(S).id))
        @test count(objects(S)) == 0
        @test fp_redirects(r, fp_list(form_page))
    end
end

# --- custom submissions listings ------------------------------------------------------------------------------------

const FP_CHOICES = ["What is chocolate?", "Mediocre", "Much excitement", "Wet my pants excited!"]

@testset "TestFormsWithCustomSubmissionsList" begin
    fp_block(; fixture = false) do
        form_page = fp_add(fp_home(), FP.FormPageWithCustomSubmissionListView; title = "Willy Wonka Chocolate Ideas",
                           slug = "willy-wonka-chocolate-ideas", to_address = "willy@wonka.com", from_address = "info@wonka.com",
                           subject = "Chocolate Idea Submitted!")
        F = FP.FormFieldForCustomListViewPage
        create(F; page = form_page, sort_order = 1, label = "Your email", field_type = "email", required = true)
        create(F; page = form_page, sort_order = 2, label = "Chocolate", field_type = "singleline", required = true)
        create(F; page = form_page, sort_order = 3, label = "Ingredients", field_type = "multiline", required = true)
        create(F; page = form_page, sort_order = 4, label = "Your Excitement", field_type = "radio", required = true, choices = join(FP_CHOICES, ","))
        test_user_1 = fp_create_user("user-chocolate-maniac")
        test_user_2 = fp_create_user("user-chocolate-guy")
        fp_submission(CT.CustomFormPageSubmission; page_id = form_page.id, user = test_user_1, submit_time = "2017-10-01T12:00:00.000Z",
                      form_data = Dict("your_email" => "new@example.com", "chocolate" => "White Chocolate", "ingredients" => "White colouring",
                                       "your_excitement" => FP_CHOICES[3]))
        fp_submission(CT.CustomFormPageSubmission; page_id = form_page.id, user = test_user_2, submit_time = "2017-01-01T12:00:00.000Z",
                      form_data = Dict("your_email" => "old@example.com", "chocolate" => "Dark Chocolate", "ingredients" => "Charcoal",
                                       "your_excitement" => FP_CHOICES[1]))
        c, _ = fp_login()
        list_url = fp_list(form_page)
        # test_list_submissions
        r = get(c, list_url)
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 2
        @test occursin("Much excitement", text(r)) && occursin("White Chocolate", text(r)) && occursin("Dark Chocolate", text(r))
        # test_list_submissions_csv_export (the most recent first: its ordering_csv is reversed)
        r = fp_csv(c, form_page, "export" => "csv")
        @test r.status == 200
        @test occursin("filename=\"$(form_page.slug)-export", Juango.getheader(r, "Content-Disposition"))
        @test fp_lines(r)[1] == "User email,Submission date,Your email,Chocolate,Ingredients,Your Excitement\r"
        @test fp_lines(r)[2] == "user-chocolate-maniac@example.com," * fp_csv_time("2017-10-01 12:00:00") * ",new@example.com,White Chocolate,White colouring,Much excitement\r"
        @test fp_lines(r)[3] == "user-chocolate-guy@example.com," * fp_csv_time("2017-01-01 12:00:00") * ",old@example.com,Dark Chocolate,Charcoal,What is chocolate?\r"
        # test_list_submissions_ordering (its default order is overridden: oldest first)
        fp_submission(CT.CustomFormPageSubmission; page_id = form_page.id, user = fp_create_user("user-aaa-aaa"), submit_time = "2016-01-01T12:00:00.000Z",
                      form_data = Dict("your_email" => "new@example.com", "chocolate" => "Old chocolate idea", "ingredients" => "Sugar",
                                       "your_excitement" => FP_CHOICES[3]))
        r = get(c, list_url)
        @test "Old chocolate idea" in r.context["data_rows"][1]["fields"]
        # make_list_submissions (120)
        for i in 0:119
            create(CT.CustomFormPageSubmission; page_id = form_page.id, user = test_user_1,
                   form_data = Dict("your_email" => "foo-$i@bar.com", "chocolate" => "Chocolate No.$i", "your_excitement" => FP_CHOICES[4]))
        end
        # test_list_submissions_pagination (50 a page: 3 pages)
        r = get(c, list_url; data = Dict("p" => "2"))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test occursin("Page 2 of 3", text(r))
        @test fp_count(r, "Wet my pants excited!") == 50
        @test r.context["page_obj"].number == 2
        @test fp_next_input(text(r), fp_url("delete_submissions"; page_id = form_page.id)) == "$list_url?p=2"
    end
end

@testset "TestFormsWithCustomFormBuilderSubmissionsList" begin
    fp_block(; fixture = false) do
        form_page = fp_add(fp_home(), FP.FormPageWithCustomFormBuilder; title = "Support Request", slug = "support-request",
                           to_address = "it@jenkins.com", from_address = "support@jenkins.com", subject = "Support Request Submitted")
        create(FP.ExtendedFormField; page = form_page, sort_order = 1, label = "Name", field_type = "singleline", required = true)
        create(FP.ExtendedFormField; page = form_page, sort_order = 1, label = "Device IP Address", field_type = "ipaddress", required = true)
        for i in 0:19
            create(FormSubmission; page_id = form_page.id, form_data = Dict("name" => "John $i", "device_ip_address" => "192.0.2.$i"))
        end
        c, _ = fp_login()
        # test_list_submissions
        r = get(c, fp_list(form_page))
        @test r.status == 200 && "cms/admin/forms/submissions_index.html" in r.templates
        @test length(r.context["data_rows"]) == 20
        @test occursin("192.0.2.1", text(r)) && occursin("192.0.2.15", text(r))
    end
end

# --- the page editor: duplicate field names (Wagtail's issue 585) ---------------------------------------------------

fp_add_url(model, parent) = fp_admin("add"; app = "cmstests", model = model, parent_page_id = parent.id)
fp_edit_url(page) = fp_admin("edit"; page_id = page.id)
"Wagtail's `inline_formset(items; initial)` under `nested_form_data`: a formset's POST data, `prefix-n-field`."
function fp_formset(prefix, items; initial = 0)
    d = Dict{String,Any}("$prefix-TOTAL_FORMS" => string(length(items)), "$prefix-INITIAL_FORMS" => string(initial),
                         "$prefix-MIN_NUM_FORMS" => "0", "$prefix-MAX_NUM_FORMS" => "1000")
    for (i, it) in enumerate(items), (k, v) in it
        d["$prefix-$(i - 1)-$k"] = string(v)
    end
    d
end
fp_dup_msg(name) = Juango.escape_html("Field name '$name' conflicts with another field. Please change the label.")
"A form page with one field, \"Test field\" (Wagtail's `FormPage(title, form_fields = [FormField(...)])` added to the home page)."
function fp_page_with_test_field(; live = true)
    p = CT.FormPage(; title = "Form page!", slug = "form-page", live = live)
    p.form_fields = [CT.FormField(; label = "Test field", field_type = "singleline")]
    add_child!(page_at("/home/"), p)
end

@testset "TestDuplicateFormFieldLabels" begin
    fp_block() do
        c, _ = fp_login(; username = "superuser")
        root_page = page_at("/home/")
        rows(labels) = [Dict("id" => "", "label" => l, "field_type" => "singleline") for l in labels]
        # test_adding_duplicate_form_labels
        r = post(c, fp_add_url("formpage", root_page), merge(Dict("title" => "Form page!", "content" => "Some content", "slug" => "contact-us"),
                                                              fp_formset("form_fields", rows(["foo", "foo", "bar"]); initial = 3)))
        @test r.status == 200
        @test occursin(fp_dup_msg("foo"), text(r))
        # test_adding_duplicate_form_labels_as_cleaned_name
        r = post(c, fp_add_url("formpage", root_page), merge(Dict("title" => "Form page!", "content" => "Some content", "slug" => "contact-us"),
                                                              fp_formset("form_fields", rows(["LOW EARTH ORBIT", "low earth orbit", "bar"]); initial = 3)))
        @test r.status == 200
        @test occursin(fp_dup_msg("low_earth_orbit"), text(r))
        # test_adding_duplicate_form_labels_using_override_clean_name
        r = post(c, fp_add_url("formpagewithcustomformbuilder", root_page),
                 merge(Dict("title" => "Form page!", "content" => "Some content", "slug" => "contact-us"),
                       fp_formset("form_fields", rows(["duplicate 1", "duplicate 2", "bar"]); initial = 3)))
        @test r.status == 200
        @test occursin(fp_dup_msg("test duplicate"), text(r))
        # test_adding_duplicate_form_labels_with_custom_related_name (FormPageWithCustomSubmission's are `custom_form_fields`)
        r = post(c, fp_add_url("formpagewithcustomsubmission", root_page),
                 merge(Dict("title" => "Drink selection", "content" => "Some content", "slug" => "drink-selection"),
                       fp_formset("custom_form_fields", rows(["chocolate", "chocolate", "coffee"]); initial = 3)))
        @test r.status == 200
        @test occursin(fp_dup_msg("chocolate"), text(r))
    end
    fp_block() do
        c, _ = fp_login(; username = "superuser")
        # test_rename_existing_field_and_add_new_field_with_clashing_clean_name
        form_page = fp_page_with_test_field()
        r = post(c, fp_edit_url(form_page),
                 merge(Dict("title" => "Form page!", "slug" => "form-page", "action-publish" => "action-publish"),
                       fp_formset("form_fields", [Dict("id" => first(form_page.form_fields).id, "label" => "Other field", "field_type" => "singleline",
                                                       "ORDER" => "0", "DELETE" => ""),
                                                  Dict("id" => "", "label" => "Test field", "field_type" => "singleline", "ORDER" => "1", "DELETE" => "")];
                                  initial = 1)))
        @test r.status == 200
        @test occursin(fp_dup_msg("test_field"), text(r))
    end
    fp_block() do
        c, _ = fp_login(; username = "superuser")
        # test_validation_errors_are_added_to_all_duplicate_fields
        form_page = fp_page_with_test_field()
        items = [Dict("id" => first(form_page.form_fields).id, "label" => "Test field", "field_type" => "singleline")]
        append!(items, [Dict("id" => "", "label" => l, "field_type" => "singleline") for l in ["Test field", "Test field", "duplicate 2", "duplicate 2"]])
        r = post(c, fp_edit_url(form_page), merge(Dict("title" => "Form page!", "slug" => "form-page"), fp_formset("form_fields", items; initial = 1)))
        @test r.status == 200
        forms = r.context["form"].formsets["form_fields"].forms
        errs(i) = get(forms[i + 1].form.errors, :label, String[])
        @test !isempty(errs(0)) && errs(0)[1] == "The name 'test_field' is already assigned to this field and cannot be changed. Please enter a different label for the conflicting field."
        for i in (1, 2)
            @test !isempty(errs(i)) && errs(i)[1] == "Field name 'test_field' conflicts with another field. Please change the label."
        end
        for i in (3, 4)
            @test !isempty(errs(i)) && errs(i)[1] == "Field name 'duplicate_2' conflicts with another field. Please change the label."
        end
    end
    fp_block() do
        c, _ = fp_login(; username = "superuser")
        # test_deletion_of_duplicate_formset_form_field_allows_page_publish
        form_page = fp_page_with_test_field(; live = false)
        @test !form_page.live
        r = post(c, fp_edit_url(form_page),
                 merge(Dict("title" => "Form page!", "slug" => "form-page", "action-publish" => "action-publish"),
                       fp_formset("form_fields", [Dict("id" => first(form_page.form_fields).id, "label" => "Test field", "field_type" => "singleline"),
                                                  Dict("id" => "", "label" => "Test field", "field_type" => "singleline", "DELETE" => "on")];
                                  initial = 1)))
        @test r.status == 302               # (to the parent's listing)
        @test specific(get(objects(Page); id = form_page.id)).live
    end
end

# --- previews -------------------------------------------------------------------------------------------------------

const FP_PREVIEW_DATA = merge(Dict{String,Any}("title" => "Form page!", "content" => "Some content", "slug" => "contact-us"),
                              fp_formset("form_fields", [Dict("id" => "", "label" => "Field One", "field_type" => "singleline")]; initial = 1))

@testset "TestPreview" begin
    fp_block(; fixture = false) do
        c, _ = fp_login()
        homepage = fp_home()
        preview_url = fp_admin("preview_on_add"; app = "cmstests", model = "formpage", parent_page_id = homepage.id)
        # test_form_is_rendered
        r = post(c, preview_url, FP_PREVIEW_DATA)
        @test r.status == 200
        @test Juango.JSON.parse(text(r)) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, preview_url)
        @test occursin("<form action=\"/contact-us/\" method=\"post\">", text(r))
        @test occursin("<label for=\"id_field_one\">Field One</label>", text(r))
        inp = match(r"<input[^>]*name=\"field_one\"[^>]*>", text(r))
        @test inp !== nothing && fp_same_input(inp.match, "<input type=\"text\" name=\"field_one\" maxlength=\"255\" id=\"id_field_one\">")
        # test_preview_modes
        r = post(c, preview_url, FP_PREVIEW_DATA)
        @test r.status == 200 && Juango.JSON.parse(text(r)) == Dict("is_valid" => true, "is_available" => true)
        for (params, template) in [("", "tests/form_page.html"), ("?mode=form", "tests/form_page.html"), ("?mode=landing", "tests/form_page_landing.html")]
            r = get(c, preview_url * params)
            @test r.status == 200
            @test template in r.templates
        end
        # test_empty_field_type_does_not_crash_preview
        delete(c, preview_url)          # (a test of its own in Wagtail: no earlier preview data to show)
        r = post(c, preview_url, merge(FP_PREVIEW_DATA, Dict("form_fields-0-field_type" => "")))
        @test r.status == 200
        @test Juango.JSON.parse(text(r)) == Dict("is_valid" => false, "is_available" => false)
        r = get(c, preview_url)
        # (JuangoCMS's preview error says "Preview not available", where Wagtail's says "Preview cannot display due to validation errors.")
        @test r.status == 200 && "cms/admin/pages/preview_error.html" in r.templates
    end
end

# --- creating and editing form pages --------------------------------------------------------------------------------

@testset "TestFormPageCreate" begin
    fp_block(; fixture = false) do
        root_page = fp_home()
        c, _ = fp_login()
        # test_get_creation_form
        @test get(c, fp_add_url("formpage", root_page)).status == 200
        # test_post_creation_form
        r = post(c, fp_add_url("formpage", root_page),
                 merge(Dict("title" => "Form page!", "slug" => "contact-us"),
                       fp_formset("form_fields", [Dict("id" => "", "label" => "Field One", "field_type" => "singleline")]; initial = 1)))
        page = get(objects(Page); slug = "contact-us")
        @test fp_redirects(r, fp_edit_url(page))
        # test_form_page_creation_error_with_custom_clean_method (its form refuses a from address at example.com)
        r = post(c, fp_add_url("formpagewithcustomsubmission", root_page),
                 Dict("title" => "Drink selection", "slug" => "drink-selection", "from_address" => "bad@example.com"))
        @test r.status == 200
        @test occursin("The page could not be created due to validation errors", text(r))
        @test fp_count(r, "<li>Email cannot be from example.com</li>") == 1
    end
end

@testset "TestFormPageEdit" begin
    fp_block(; fixture = false) do
        form_page = fp_make_form_page()
        c, _ = fp_login()
        # test_get_edit_form
        @test get(c, fp_edit_url(form_page)).status == 200
        # test_post_edit_form
        r = post(c, fp_edit_url(form_page),
                 merge(Dict("title" => "Updated form page", "slug" => "contact-us"),
                       fp_formset("form_fields", [Dict("id" => "", "label" => "Field One", "field_type" => "singleline")]; initial = 1)))
        @test fp_redirects(r, fp_edit_url(form_page))
    end
end
