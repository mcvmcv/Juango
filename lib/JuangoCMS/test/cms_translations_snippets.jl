# Wagtail's tests of translatable snippets and the locale filters of the generic listings, ported:
# wagtail/snippets/tests/test_list_view.py TestLocaleFeaturesOnList, test_create_view.py TestLocaleSelectorOnCreate,
# test_edit_view.py TestLocaleSelectorOnEdit, test_chooser_views.py's locale filter tests, test_delete_view.py
# test_delete_get_with_i18n_enabled, and wagtail/contrib/forms/tests/test_views.py TestFormsIndexWithLocalisationEnabled.
# BeautifulSoup lookups are regexes on the HTML.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(FP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_forms_setup.jl"))

"A block of Wagtail's snippet tests with its test settings (WAGTAIL_I18N_ENABLED, English and French)."
tr_sn_block(f; kw...) = sn_block(f; fixture = true, TR_SETTINGS..., WAGTAIL_I18N_ENABLED = true, kw...)
tr_ts_url(view; kw...) = sn_rev("wagtailsnippets_snippetstests_translatablesnippet:" * view; kw...)
"The values of a page's `<input name=\"locale\">`s."
tr_locale_inputs(h) = [m[1] for m in eachmatch(r"<input[^>]*name=\"locale\"[^>]*value=\"([^\"]*)\"", h)]
tr_count(h, s) = count(s, h)
tr_labels(h) = [strip(m[1]) for m in eachmatch(r"<td>\s*<span class=\"w-status w-status--label\">(.*?)</span>"s, h)]

# --- test_list_view.py: TestLocaleFeaturesOnList ------------------------------------------------------------------------------

@testset "wagtail snippets test_list_view: TestLocaleFeaturesOnList" begin
    langs = [("ar", "Arabic"), ("en", "English"), ("fr", "French")]
    tr_sn_block(; LANGUAGES = langs, WAGTAIL_CONTENT_LANGUAGES = langs) do
        # test_locale_selector
        fr = create(Locale; language_code = "fr")
        c, _ = sn_login()
        h = sn_html(get(c, tr_ts_url("list")))
        @test !("ar" in tr_locale_inputs(h)) && "fr" in tr_locale_inputs(h)       # (only languages with a locale)
        add_url = tr_ts_url("add") * "?locale=en"
        @test tr_count(h, "href=\"$add_url\"") == 2
        @test occursin("<p>There are no translatable snippets to display. Why not <a href=\"$add_url\">add one</a>?</p>", h)
        # test_locale_column
        create(TR.TranslatableSnippet; text = "English snippet")
        create(TR.TranslatableSnippet; text = "French snippet", locale = fr)
        @test sort(tr_labels(sn_html(get(c, tr_ts_url("list"))))) == ["English", "French"]
        # test_locale_column_not_present_with_i18n_disabled
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            @test isempty(tr_labels(sn_html(get(c, tr_ts_url("list")))))
        end
        # test_locale_column_not_present_for_non_translatable_snippet
        create(CT.Advert; text = "English text")
        @test isempty(tr_labels(sn_html(get(c, sn_rev("wagtailsnippets_tests_advert:list")))))
    end
    tr_sn_block() do
        # test_no_locale_filter_when_only_one_locale (no filters drilldown in JuangoCMS's listing: the filter form isn't shown)
        c, _ = sn_login()
        h = sn_html(get(c, tr_ts_url("list")))
        @test isempty(tr_locale_inputs(h)) && !occursin("locale-filter", h)
    end
    tr_sn_block(; WAGTAIL_I18N_ENABLED = false) do
        # test_locale_selector_not_present_when_i18n_disabled
        create(Locale; language_code = "fr")
        c, _ = sn_login()
        h = sn_html(get(c, tr_ts_url("list")))
        @test isempty(tr_locale_inputs(h))
        add_url = tr_ts_url("add")
        @test tr_count(h, "href=\"$add_url\"") == 2
        @test occursin("<p>There are no translatable snippets to display. Why not <a href=\"$add_url\">add one</a>?</p>", h)
    end
    tr_sn_block() do
        # test_locale_selector_not_present_on_non_translatable_snippet
        create(Locale; language_code = "fr")
        delete!(objects(CT.Advert))
        c, _ = sn_login()
        h = sn_html(get(c, sn_rev("wagtailsnippets_tests_advert:list")))
        @test isempty(tr_locale_inputs(h))
        add_url = sn_rev("wagtailsnippets_tests_advert:add")
        @test tr_count(h, "href=\"$add_url\"") == 2
        @test occursin("<p>There are no adverts to display. Why not <a href=\"$add_url\">add one</a>?</p>", h)
    end
end

# --- test_create_view.py: TestLocaleSelectorOnCreate; test_edit_view.py: TestLocaleSelectorOnEdit -------------------------

@testset "wagtail snippets: TestLocaleSelectorOnCreate, TestLocaleSelectorOnEdit" begin
    tr_sn_block() do
        fr = create(Locale; language_code = "fr")
        c, _ = sn_login()
        # (create) test_locale_selector
        h = sn_html(get(c, tr_ts_url("add")))
        @test occursin("Switch locales", h) && occursin("<a href=\"$(tr_ts_url("add"))?locale=fr\" lang=\"fr\">", h)
        # test_locale_selector_with_existing_locale
        h = sn_html(get(c, tr_ts_url("add") * "?locale=fr"))
        @test occursin("Switch locales", h) && occursin("<a href=\"$(tr_ts_url("add"))?locale=en\" lang=\"en\">", h)
        # (and the snippet is made in that locale)
        r = post(c, tr_ts_url("add") * "?locale=fr", Dict("text" => "Bonjour"))
        @test r.status == 302 && get(objects(TR.TranslatableSnippet); text = "Bonjour").locale_id == fr.id
        # test_locale_selector_not_present_when_i18n_disabled
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            h = sn_html(get(c, tr_ts_url("add")))
            @test !occursin("Switch locales", h) && !occursin("<a href=\"$(tr_ts_url("add"))?locale=fr\" lang=\"fr\">", h)
        end
        # test_locale_selector_not_present_on_non_translatable_snippet
        h = sn_html(get(c, sn_rev("wagtailsnippets_tests_advert:add")))
        @test !occursin("Switch locales", h) && !occursin("<a href=\"$(tr_ts_url("add"))?locale=fr\" lang=\"fr\">", h)

        # (edit) setUp
        snippet = create(TR.TranslatableSnippet; text = "This is a test")
        snippet_fr = copy_for_translation(snippet, fr)
        save!(snippet_fr)
        edit_url = sn_url(TR.TranslatableSnippet, "edit", snippet)
        # test_locale_selector
        h = sn_html(get(c, edit_url))
        @test occursin("Switch locales", h) && occursin("<h3 id=\"status-sidebar-english\"", h)
        @test occursin("href=\"$(sn_url(TR.TranslatableSnippet, "edit", snippet_fr))\"", h)
        # test_locale_selector_not_present_when_i18n_disabled
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            h = sn_html(get(c, edit_url))
            @test !occursin("Switch locales", h) && !occursin("<h3 id=\"status-sidebar-english\"", h)
        end
        # test_locale_selector_not_present_on_non_translatable_snippet
        h = sn_html(get(c, sn_url(CT.Advert, "edit", get(objects(CT.Advert); pk = 1))))
        @test !occursin("Switch locales", h) && !occursin("<h3 id=\"status-sidebar-english\"", h)
        # test_locale_selector_without_translation
        delete!(snippet_fr)
        h = sn_html(get(c, edit_url))
        @test !occursin("Switch locales", h) && occursin("<h3 id=\"status-sidebar-english\"", h) && occursin("No other translations", h)
    end
end

# --- test_chooser_views.py, test_delete_view.py -----------------------------------------------------------------------------

@testset "wagtail snippets: TestSnippetChoose locale filter, test_delete_get_with_i18n_enabled" begin
    tr_sn_block() do
        fr = create(Locale; language_code = "fr")
        create(TR.TranslatableSnippet; text = "English snippet")
        create(TR.TranslatableSnippet; text = "French snippet", locale = fr)
        c, _ = sn_login()
        choose = sn_rev("wagtailsnippetchoosers_snippetstests_translatablesnippet:choose")
        # test_simple (the Advert chooser has no locale filter)
        h = sn_json(get(c, sn_rev("wagtailsnippetchoosers_tests_advert:choose")))["html"]
        @test !occursin("data-chooser-modal-search-filter", h)
        # test_filter_by_locale
        r = get(c, choose)
        h = sn_json(r)["html"]
        @test occursin("data-chooser-modal-search-filter", h) && occursin("name=\"locale\"", h)
        @test [o.text for o in r.context["results"].object_list] == ["English snippet", "French snippet"]
        r = get(c, choose; data = Dict("locale" => "en"))
        @test [o.text for o in r.context["results"].object_list] == ["English snippet"]
        # test_locale_filter_requires_i18n_enabled
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            h = sn_json(get(c, choose))["html"]
            @test !occursin("data-chooser-modal-search-filter", h) && !occursin("name=\"locale\"", h)
        end
        # test_delete_get_with_i18n_enabled
        delete_url = sn_url(CT.Advert, "delete", get(objects(CT.Advert); pk = 1))
        r = get(c, delete_url)
        @test r.status == 200 && occursin("Yes, delete", sn_html(r)) && occursin(delete_url, sn_html(r))
    end
end

# --- wagtail/contrib/forms/tests/test_views.py: TestFormsIndexWithLocalisationEnabled -------------------------------------------

@testset "wagtail forms test_views: TestFormsIndexWithLocalisationEnabled" begin
    tr_setup_forms() = begin
        form_page = spage("/home/contact-us/")
        fr = create(Locale; language_code = "fr")
        fr_form_page = copy_for_translation(form_page, fr; copy_parents = true)
        (form_page, fr, fr_form_page)
    end
    # (Wagtail's make_form_pages: `num` live form pages under `parent`, in its locale)
    function tr_make_form_pages(parent, num)
        for i in 0:num-1
            suffix = "$i [$(locale_display_name(parent.locale))]"
            add_child!(parent, CT.FormPage(; title = "Form $suffix", slug = "form-$i-$(parent.locale_id)", live = true, locale_id = parent.locale_id))
        end
    end
    tr_forms_index() = JuangoCMS.forms_url("index")
    fp_block(; TR_SETTINGS..., WAGTAIL_I18N_ENABLED = true) do
        form_page, fr, fr_form_page = tr_setup_forms()
        idx = tr_forms_index()
        c = Client(); cms_login(c; username = "superuser")
        # test_forms_index
        r = get(c, idx)
        @test r.status == 200 && tr_locale_inputs(sn_html(r)) == ["", "en", "fr"]
        # test_forms_index_pagination (43 form pages: 2 in the fixture, 1 in setUp, 40 more)
        tr_make_form_pages(form_page, 20)
        tr_make_form_pages(get(objects(Page); id = fr_form_page.id), 20)
        r = get(c, idx; data = Dict("p" => "2"))
        @test r.status == 200 && "cms/admin/forms/index.html" in r.templates && r.context["page_obj"].number == 2
        r = get(c, idx; data = Dict("p" => "3"))          # (unfiltered: every locale's pages, so there is a page 3)
        @test r.status == 200 && r.context["page_obj"].number == 3 && length(r.context["page_obj"].object_list) == 3
        r = get(c, idx; data = Dict("p" => "4"))
        @test r.status == 200 && "cms/admin/forms/index.html" in r.templates
        @test r.context["page_obj"].number == r.context["paginator"].num_pages
        r = get(c, idx; data = Dict("p" => "2", "locale" => "fr"))
        @test r.status == 200 && r.context["page_obj"].number == 2
        # (JuangoCMS: the locale filter is a drilldown, its active filter a pill whose remove link reloads the results without it)
        h = sn_html(r)
        @test occursin("<div id=\"filters-drilldown\" class=\"w-drilldown\"", h)
        m = match(r"<span class=\"w-pill\" data-w-active-filter-id=\"id_locale\"><span class=\"w-pill__content\">(.*?)</span>.*?data-w-swap-src-value=\"([^\"]*)\""s, h)
        @test m !== nothing && m[1] == "Locale: French"
        @test startswith(m[2], JuangoCMS.forms_url("index_results")) && !occursin("locale=", m[2])
        @test !occursin("w-active-filters", sn_html(get(c, idx)))
    end
    fp_block(; TR_SETTINGS..., WAGTAIL_I18N_ENABLED = false) do
        # test_switcher_doesnt_show_with_i18n_disabled
        tr_setup_forms()
        idx = tr_forms_index()
        c = Client(); cms_login(c; username = "superuser")
        @test isempty(tr_locale_inputs(sn_html(get(c, idx))))
    end
end
