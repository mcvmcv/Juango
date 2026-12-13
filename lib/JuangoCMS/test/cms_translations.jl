# Wagtail's tests of translated pages, ported: the locale parts of wagtail/tests/test_page_model.py
# (TestCopyForTranslation, TestDefaultLocale, TestLocalized, TestGetTranslatableModels, TestRoutingWithI18N),
# test_page_queryset.py (test_translation_of, test_not_translation_of) and tests.py
# (test_cache_clears_when_site_root_is_translated_as_alias).
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

# --- TestCopyForTranslation ------------------------------------------------------------------------------------------

@testset "wagtail test_page_model: TestCopyForTranslation" begin
    tr_setup() = (specific(page_at("/home/")), get(objects(CT.EventIndex); url_path = "/home/events/"),
                  get(objects(CT.EventPage); url_path = "/home/events/christmas/"), page_at("/"), create(Locale; language_code = "fr"))
    tr_block() do
        # test_copy_homepage
        en_home, _, _, _, fr = tr_setup()
        fr_home = copy_for_translation(en_home, fr)
        @test en_home.id != fr_home.id && fr_home.locale == fr && fr_home.translation_key == en_home.translation_key
        @test fr_home.slug == "home-fr"                           # (at the top level, the language code is added to the slug)
        @test fr_home.live == false && fr_home.has_unpublished_changes == true
        # (the log)
        log_entry = get(objects(PageLogEntry); action = "wagtail.copy_for_translation")
        @test log_entry.data["source_locale"]["language_code"] == "en"
        @test log_entry.data["page"]["locale"]["language_code"] == "fr"
        @test log_entry_message(log_entry) == "Copied for translation from $(JuangoCMS.admin_display_title(en_home)) (English)"
    end
    tr_block() do
        # test_copy_homepage_slug_exists
        en_home, _, _, root, fr = tr_setup()
        add_child!(root, CT.SimplePage(; title = "Old french homepage", slug = "home-fr", content = "Test content"))
        @test copy_for_translation(en_home, fr).slug == "home-fr-1"
    end
    tr_block() do
        # test_copy_childpage
        en_home, en_events, _, root, fr = tr_setup()
        fr_home = add_child!(root, Page(; title = "french homepage", slug = "home-fr", locale = fr, translation_key = en_home.translation_key))
        fr_events = copy_for_translation(en_events, fr)
        @test en_events.id != fr_events.id && fr_events.locale == fr && fr_events.translation_key == en_events.translation_key
        @test get_parent(fr_events) == fr_home                   # (under the French homepage)
        @test en_events.slug == fr_events.slug                   # (the same slug in another tree)
        log_entry = get(objects(PageLogEntry); action = "wagtail.copy_for_translation")
        @test log_entry.data["source_locale"]["language_code"] == "en"
        @test log_entry.data["page"]["locale"]["language_code"] == "fr"
        @test log_entry_message(log_entry) == "Copied for translation from Events (English)"
        # test_copy_childpage_without_parent
        @test_throws ParentNotTranslatedError copy_for_translation(en_events, create(Locale; language_code = "de"))
    end
    tr_block() do
        # test_copy_childpage_with_copy_parents
        en_home, en_events, _, _, fr = tr_setup()
        fr_events = copy_for_translation(en_events, fr; copy_parents = true)
        @test en_events.id != fr_events.id && fr_events.locale == fr && fr_events.translation_key == en_events.translation_key
        @test en_events.slug == fr_events.slug
        fr_home = get_parent(fr_events)                           # (the homepage was made too)
        @test en_home.id != fr_home.id && fr_home.locale == fr && fr_home.translation_key == en_home.translation_key
        @test fr_home.slug == "home-fr"
    end
    tr_block() do
        # test_copies_missing_parents_as_aliases
        _, en_events, christmas, _, fr = tr_setup()
        fr_christmas = copy_for_translation(christmas, fr; copy_parents = true)
        fr_events = get_parent(fr_christmas)
        @test fr_events.locale == fr && fr_events.translation_key == en_events.translation_key
        @test fr_events.alias_of_id == en_events.id
    end
    tr_block() do
        # test_copy_page_with_translatable_child_objects (EventPageSpeaker isn't translatable in JuangoCMS's test models:
        # the same with i18n's TestPage and its TestChildObject)
        en_home, _, _, root, fr = tr_setup()
        en_page = add_child!(en_home, TR.TestPage(; title = "Test page", slug = "test-page"))
        add!(en_page.test_childobjects, TR.TestChildObject(; field = "A test child object"))
        save!(en_page)
        en_child = get(get(objects(TR.TestPage); id = en_page.id).test_childobjects)
        add_child!(root, Page(; title = "french homepage", slug = "home-fr", locale = fr, translation_key = en_home.translation_key))
        fr_page = copy_for_translation(get(objects(TR.TestPage); id = en_page.id), fr)
        fr_child = get(get(objects(TR.TestPage); id = fr_page.id).test_childobjects)
        @test fr_child.locale == fr && fr_child.translation_key == en_child.translation_key
        @test collect(get_translations(fr_child)) == [en_child]
    end
    tr_block() do
        # (test_page_model.py TestCopyPage) test_copy_page_with_unique_uuids_in_orderables: a copy's translatable child
        # objects get translation keys of their own (EventPageSpeaker isn't translatable here: i18n's TestChildObject)
        en_home = page_at("/home/")
        page = add_child!(en_home, TR.TestPage(; title = "Test page", slug = "test-page"))
        add!(page.test_childobjects, TR.TestChildObject(; field = "Santa Claus"))
        save!(page)
        publish!(save_revision!(page))
        new_page = copy_page!(get(objects(TR.TestPage); id = page.id); update_attrs = Dict(:title => "Orderable Page", :slug => "translated-orderable-page"))
        publish!(save_revision!(new_page))
        @test get(get(objects(TR.TestPage); id = page.id).test_childobjects).translation_key !=
              get(get(objects(TR.TestPage); id = new_page.id).test_childobjects).translation_key
    end
end

# --- TestDefaultLocale, TestGetTranslatableModels -------------------------------------------------------------------

@testset "wagtail test_page_model: TestDefaultLocale, TestGetTranslatableModels" begin
    tr_block() do
        root = first(order_by(objects(Page), "path"))
        # test_default_locale
        p = add_child!(root, CT.SimplePage(; title = "Test1", slug = "test1", content = "test"))
        @test p.locale == root.locale
        # test_override_default_locale
        fr = create(Locale; language_code = "fr")
        fr_page = add_child!(root, CT.SimplePage(; title = "Test1", slug = "test1-fr", content = "test", locale = fr))
        @test fr_page.locale == fr
        # test_always_defaults_to_parent_locale
        p = add_child!(fr_page, CT.SimplePage(; title = "Test1", slug = "test1", content = "test"))
        @test p.locale == fr
    end
    # test_get_translatable_models (EventPageSpeaker isn't translatable in JuangoCMS's test models: i18n's TestChildObject)
    ms = get_translatable_models()
    @test !(CT.EventPage in ms) && Page in ms && TR.TestChildObject in ms
    @test !(JuangoCMS.Site in ms) && !(CT.Advert in ms)
    # test_get_translatable_models_include_subclasses
    ms = get_translatable_models(; include_subclasses = true)
    @test CT.EventPage in ms && Page in ms && TR.TestChildObject in ms
    @test !(JuangoCMS.Site in ms) && !(CT.Advert in ms)
end

# --- TestLocalized ---------------------------------------------------------------------------------------------------

@testset "wagtail test_page_model: TestLocalized" begin
    tr_localized_setup() = begin
        fr = create(Locale; language_code = "fr")
        event_page = page_at("/home/events/christmas/")
        fr_event_page = copy_for_translation(event_page, fr; copy_parents = true)
        fr_event_page.title = "Noël"
        save!(fr_event_page; update_fields = [:title])
        publish!(save_revision!(fr_event_page))
        (event_page, get(objects(CT.EventPage); id = fr_event_page.id))
    end
    tr_block(; WAGTAIL_I18N_ENABLED = true) do
        event_page, fr_event_page = tr_localized_setup()
        # test_localized_same_language
        @test event_page.localized == event_page && event_page.localized_draft == event_page
        # test_localized_different_language
        Juango.with_language("fr") do
            @test event_page.localized == page_at("/home-fr/events/christmas/") == get(objects(Page); id = fr_event_page.id)
            @test event_page.localized_draft == get(objects(Page); id = fr_event_page.id)
        end
        # test_localized_different_language_with_wagtail_i18n_enabled_false
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            Juango.with_language("fr") do
                @test event_page.localized == event_page && event_page.localized_draft == event_page
            end
        end
        # test_localized_with_non_content_active_locale (no Locale of the active language: the default's)
        Juango.with_language("de") do
            @test event_page.localized == event_page && fr_event_page.localized == specific(event_page)
            @test event_page.localized_draft == event_page && fr_event_page.localized_draft == specific(event_page)
        end
        # test_localized_different_language_unpublished
        unpublish!(fr_event_page)
        Juango.with_language("fr") do
            @test event_page.localized == event_page
            @test event_page.localized_draft == get(objects(Page); id = fr_event_page.id)
        end
    end
    tr_block(; WAGTAIL_I18N_ENABLED = true) do
        # test_localized_with_missing_default_locale (no Locale of LANGUAGE_CODE, as a site first built in Polish)
        event_page, fr_event_page = tr_localized_setup()
        en = get(objects(Locale); language_code = "en")
        en.language_code = "pl"
        save!(en)
        Juango.with_language("de") do
            @test event_page.localized == event_page && fr_event_page.localized == fr_event_page
            @test event_page.localized_draft == event_page && fr_event_page.localized_draft == fr_event_page
        end
    end
end

# --- test_page_queryset.py: translation_of, not_translation_of --------------------------------------------------------

@testset "wagtail test_page_queryset: translation_of, not_translation_of" begin
    tr_block() do
        en_home = page_at("/home/")
        fr = create(Locale; language_code = "fr")
        fr_home = add_child!(get(objects(Page); depth = 1),
                             Page(; title = "French homepage", slug = "home-fr", locale = fr, translation_key = en_home.translation_key))
        # test_translation_of
        @test nq(() -> @test collect(translation_of(objects(Page), en_home)) == [fr_home]) == 1
        @test nq(() -> @test collect(order_by(translation_of(objects(Page), en_home; inclusive = true), "id")) == [en_home, fr_home]) == 1
        # test_not_translation_of
        translations = Any[]
        @test nq(() -> (translations = collect(not_translation_of(objects(Page), en_home)))) == 1
        @test all(p -> (p == fr_home) != (p in translations), collect(objects(Page)))
        @test nq(() -> (translations = collect(not_translation_of(objects(Page), en_home; inclusive = true)))) == 1
        @test all(p -> (p in (en_home, fr_home)) != (p in translations), collect(objects(Page)))
    end
end

# --- tests.py: test_cache_clears_when_site_root_is_translated_as_alias -----------------------------------------------

@testset "wagtail tests: test_cache_clears_when_site_root_is_translated_as_alias" begin
    tr_block(; WAGTAIL_I18N_ENABLED = true) do
        homepage = page_at("/home/")
        homepage.url                                               # (the cache warmed up)
        translated = copy_for_translation(homepage, create(Locale; language_code = "fr"); alias = true)
        @test translated.url == "/"
    end
end

# --- TestRoutingWithI18N (wagtail.test.urls_multilang: the pages under i18n_patterns) -----------------------------

const TR_MULTILANG_URLCONF = Any[Juango.path("admin/", cms_admin_urls()), Juango.i18n_patterns(cms_urls()...)]
const TR_ROUTING_SETTINGS = (; ROOT_URLCONF = TR_MULTILANG_URLCONF, LANGUAGE_CODE = "en", WAGTAIL_I18N_ENABLED = true,
                             LANGUAGES = [("en", "English"), ("en-us", "English (United States)"), ("fr", "French")],
                             WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")])

"TestRoutingWithI18N's test_urls: the home and Christmas pages' URLs, with the language code expected in them."
function tr_test_urls(expected = "en")
    dsite = default_site()
    homepage, christmas = page_at("/home/"), page_at("/home/events/christmas/")
    @test homepage.full_url == "http://localhost/$expected/" && homepage.url == "/$expected/"
    @test relative_url(homepage, dsite) == "/$expected/" && page_site(homepage) == dsite
    @test page_url_parts(christmas) == (dsite.id, "http://localhost", "/$expected/events/christmas/")
    @test christmas.full_url == "http://localhost/$expected/events/christmas/" && christmas.url == "/$expected/events/christmas/"
    @test relative_url(christmas, dsite) == "/$expected/events/christmas/" && page_site(christmas) == dsite
end

@testset "wagtail test_page_model: TestRoutingWithI18N" begin
    tr_block(; TR_ROUTING_SETTINGS...) do
        tr_test_urls()                                                         # test_urls
        Juango.with_language(tr_test_urls, "fr")                               # test_urls_with_translation_activated
        # test_urls_with_region_specific_translation_activated (served under /en/ and /en-us/ both)
        Juango.with_language(() -> tr_test_urls("en-us"), "en-us")
        # test_urls_with_region_specific_translation_activated_thats_in_wagtail_content_languages
        override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("en-us", "English (United States)"), ("fr", "French")]) do
            Juango.with_language(tr_test_urls, "en-us")
        end
        Juango.with_language(tr_test_urls, "se")                               # test_urls_with_language_not_in_wagtail_content_languages
        # test_page_with_no_url
        root, dsite = page_at("/"), default_site()
        @test page_url_parts(root) === nothing && root.full_url === nothing && root.url === nothing
        @test relative_url(root, dsite) === nothing && page_site(root) === nothing
        # test_request_routing, test_request_serving (as TestRouting's)
        homepage = page_at("/home/")
        @test route(specific(homepage), cms_request("/events/christmas/"), ["events", "christmas"]).page ==
              get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        r = get(Client(), "/en/events/christmas/")
        @test r.status == 200 && occursin("<h1>Christmas</h1>", text(r))
        @test get(Client(), "/en/events/quinquagesima/").status == 404
    end
    tr_block(; TR_ROUTING_SETTINGS...) do
        # test_urls_with_different_language_tree
        dsite = default_site()
        homepage, christmas = page_at("/home/"), page_at("/home/events/christmas/")
        fr = create(Locale; language_code = "fr")
        fr_home = copy_for_translation(homepage, fr)
        fr_christmas = copy_for_translation(christmas, fr; copy_parents = true)
        fr_christmas.slug = "noel"
        save!(fr_christmas; update_fields = [:slug])
        @test page_url_parts(fr_home) == (dsite.id, "http://localhost", "/fr/")
        @test fr_home.full_url == "http://localhost/fr/" && fr_home.url == "/fr/"
        @test relative_url(fr_home, dsite) == "/fr/" && page_site(fr_home) == dsite
        @test page_url_parts(fr_christmas) == (dsite.id, "http://localhost", "/fr/events/noel/")
        @test fr_christmas.full_url == "http://localhost/fr/events/noel/" && fr_christmas.url == "/fr/events/noel/"
        @test relative_url(fr_christmas, dsite) == "/fr/events/noel/" && page_site(fr_christmas) == dsite
        # (served under its language's prefix, once published: LocaleMiddleware activates it)
        publish!(save_revision!(fr_home))
        mw = collect(Any, Juango.settings.MIDDLEWARE)
        insert!(mw, something(findfirst(==(Juango.SessionMiddleware), mw), 0) + 1, Juango.LocaleMiddleware)
        override_settings(; MIDDLEWARE = mw) do
            r = get(Client(), "/fr/")
            @test r.status == 200 && r.context["self"].id == fr_home.id
            r = get(Client(), "/en/")
            @test r.status == 200 && r.context["self"].id == homepage.id
        end
    end
    tr_block(; TR_ROUTING_SETTINGS..., ALLOWED_HOSTS = ["localhost", "testserver", "events.example.com", "second-events.example.com"]) do
        # test_urls_with_multiple_sites
        events_page = page_at("/home/events/")
        events_site = create(JuangoCMS.Site; hostname = "events.example.com", root_page = events_page)
        second = create(JuangoCMS.Site; hostname = "second-events.example.com", root_page = events_page)
        dsite = default_site()
        homepage, christmas = page_at("/home/"), page_at("/home/events/christmas/")
        @test page_url_parts(homepage) == (dsite.id, "http://localhost", "/en/")
        @test homepage.full_url == "http://localhost/en/" && homepage.url == "http://localhost/en/"
        @test relative_url(homepage, dsite) == "/en/" && relative_url(homepage, events_site) == "http://localhost/en/"
        @test page_site(homepage) == dsite
        @test page_url_parts(christmas) == (events_site.id, "http://events.example.com", "/en/christmas/")
        @test christmas.full_url == "http://events.example.com/en/christmas/" && christmas.url == "http://events.example.com/en/christmas/"
        @test relative_url(christmas, dsite) == "http://events.example.com/en/christmas/" && relative_url(christmas, events_site) == "/en/christmas/"
        @test page_site(christmas) == events_site
        @test page_url_parts(christmas, get_dummy_request(; site = events_site)) == (events_site.id, "http://events.example.com", "/en/christmas/")
        @test page_url_parts(christmas, get_dummy_request(; site = second)) == (second.id, "http://second-events.example.com", "/en/christmas/")
    end
    tr_block(; TR_ROUTING_SETTINGS..., ALLOWED_HOSTS = ["dummy"]) do
        # test_request_scope_site_root_paths_cache
        homepage = page_at("/home/")
        christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        # (without a request: the sites, and their roots' translations. Wagtail's test runs with a dummy cache, so each
        # page's first URL queries them again; JuangoCMS's cache keeps them: no query for the second page)
        JuangoCMS.clear_site_root_paths_cache!()
        @test nq(() -> @test page_url(homepage) == "/en/") == 2
        @test nq(() -> @test page_url(homepage) == "/en/") == 0
        @test nq(() -> @test page_url(christmas) == "/en/events/christmas/") == 0
    end
end

# --- wagtail/tests/test_signals.py: TestCopyForTranslationDoneSignal -----------------------------------------------------------
# (EventCategory isn't translatable in JuangoCMS's test models: i18n's TestModel)

@testset "wagtail test_signals: TestCopyForTranslationDoneSignal" begin
    tr_block() do
        root_page = default_site().root_page
        subpage = add_child!(root_page, CT.SimplePage(; title = "Subpage in english", slug = "subpage-in-english", content = "hello"))
        foreach(l -> tr_locale(first(l)), Juango.settings.LANGUAGES)
        en, fr = get(objects(Locale); language_code = "en"), get(objects(Locale); language_code = "fr")
        copy_for_translation(root_page, fr)
        calls = Ref(0)
        handler = (sender; kw...) -> (calls[] += 1; nothing)
        # test_signal_emitted_on_page_copy_for_translation_done
        Juango.connect!(copy_for_translation_done, handler)
        try
            copy_for_translation(get(objects(CT.SimplePage); id = subpage.id), fr)
        finally
            Juango.disconnect!(copy_for_translation_done, handler)
        end
        @test calls[] == 1
        # test_signal_emitted_on_translatable_model_copy_for_translation_done
        calls[] = 0
        obj = create(TR.TestModel; title = "Some category", locale = en)
        Juango.connect!(copy_for_translation_done, handler)
        try
            copy_for_translation(obj, fr)
        finally
            Juango.disconnect!(copy_for_translation_done, handler)
        end
        @test calls[] == 1
    end
end
