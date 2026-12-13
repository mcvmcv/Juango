# Wagtail's tests of locales and translatable models, ported: wagtail/tests/test_locale_model.py,
# test_translatablemixin.py, the content-language tests of test_utils.py (TestGetContentLanguages,
# TestGetSupportedContentLanguageVariant, ...WithI18nFalse, TestGetDummyRequest) and the locales admin
# (wagtail/locales/tests/test_admin_views.py).
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

# --- test_locale_model.py ----------------------------------------------------------------------------------------------

@testset "wagtail test_locale_model: TestLocaleModel" begin
    tr_block(; fixture = false) do
        foreach(l -> tr_locale(first(l)), Juango.settings.LANGUAGES)
        # test_default
        @test default_locale().language_code == "en"
        # test_default_doesnt_have_to_be_english
        override_settings(; LANGUAGE_CODE = "fr-ca") do
            @test default_locale().language_code == "fr"
        end
        # test_get_active_default, test_get_active_overridden
        @test active_locale().language_code == "en"
        Juango.with_language("fr") do
            @test active_locale().language_code == "fr"
        end
        # test_language_name
        for (code, expected) in (("en", "English"), ("fr", "French"), ("zh-hans", "Simplified Chinese"))
            @test Locale(; language_code = code).language_name == expected
        end
        # test_language_name_for_unrecognised_language
        @test_throws KeyError Locale(; language_code = "foo").language_name
        # test_language_name_local
        for (code, expected) in (("en", "English"), ("fr", "français"), ("zh-hans", "简体中文"))
            @test Locale(; language_code = code).language_name_local == expected
        end
        @test_throws KeyError Locale(; language_code = "foo").language_name_local
        # test_language_name_localized_reflects_active_language (the English half: Juango's catalogs don't translate
        # language names, so with the language itself active the name stays English)
        for code in ("fr", "zh-hans", "ca", "de")
            l = Locale(; language_code = code)
            Juango.with_language("en") do
                @test l.language_name_localized == l.language_name
            end
        end
        # test_language_name_localized_for_unconfigured_language (the zh-hans half: no Chinese catalog)
        @test Locale(; language_code = "zh-hans").language_name_localized == "Simplified Chinese"
        # test_language_name_localized_for_unrecognised_language
        @test_throws KeyError Locale(; language_code = "foo").language_name_localized
        # test_is_bidi
        for (code, expected) in (("en", false), ("ar", true), ("he", true), ("fr", false), ("foo", false))
            @test Locale(; language_code = code).is_bidi === expected
        end
        # test_is_default
        for (code, expected) in ((Juango.settings.LANGUAGE_CODE, true), ("zh-hans", false), ("foo", false))
            @test Locale(; language_code = code).is_default === expected
        end
        # test_is_active
        for (loc, active, expected) in ((Juango.settings.LANGUAGE_CODE, Juango.settings.LANGUAGE_CODE, true),
                                        (Juango.settings.LANGUAGE_CODE, "fr", false), ("zh-hans", Juango.settings.LANGUAGE_CODE, false),
                                        ("en", "en-gb", true), ("foo", Juango.settings.LANGUAGE_CODE, false))
            Juango.with_language(active) do
                @test Locale(; language_code = loc).is_active == expected
            end
        end
        # test_get_display_name, test_str_reflects_get_display
        for (code, expected) in (("en", "English"), ("zh-hans", "Simplified Chinese"), ("foo", "foo"))
            l = Locale(; language_code = code)
            @test locale_display_name(l) == expected && string(l) == locale_display_name(l)
        end
        # test_str_when_languages_uses_gettext
        override_settings(; LANGUAGES = [("en", gettext_lazy("English")), ("fr", gettext_lazy("French"))]) do
            @test string(Locale(; language_code = "en")) isa String
        end
    end
    # test_change_root_page_locale_on_locale_deletion (the fixture: Wagtail's migrations' root and home pages, and more)
    tr_block(; LANGUAGE_CODE = "fr") do
        foreach(l -> tr_locale(first(l)), Juango.settings.LANGUAGES)
        update!(filter(objects(Page); depth__gt = 1); locale_id = get(objects(Locale); language_code = "fr").id)
        @test get(objects(Page); depth = 1).locale.language_code == "en"
        delete!(get(objects(Locale); language_code = "en"))
        @test get(objects(Page); depth = 1).locale.language_code == "fr"
    end
end

# --- test_utils.py: content languages and dummy requests ----------------------------------------------------------

const TR_UTILS_LANGUAGES = [("en", "English"), ("de", "German"), ("de-at", "Austrian German"), ("pt-br", "Portuguese (Brazil)")]

@testset "wagtail test_utils: TestGetContentLanguages, TestGetSupportedContentLanguageVariant" begin
    override_settings(; USE_I18N = true, WAGTAIL_I18N_ENABLED = true, LANGUAGES = TR_UTILS_LANGUAGES,
                      WAGTAIL_CONTENT_LANGUAGES = TR_UTILS_LANGUAGES) do
        # test_get_content_languages
        @test get_content_languages() == Dict("de" => "German", "de-at" => "Austrian German", "en" => "English", "pt-br" => "Portuguese (Brazil)")
        # test_can_be_different_to_django_languages
        override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("de", "German")]) do
            @test get_content_languages() == Dict("de" => "German", "en" => "English")
        end
        # test_can_be_a_translation_proxy
        override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", gettext_lazy("English")), ("de", gettext_lazy("German"))]) do
            @test get_content_languages() == Dict("de" => "German", "en" => "English")
        end
        # test_must_be_subset_of_django_languages
        override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("de", "German"), ("zh", "Chinese")]) do
            e = try get_content_languages(); nothing catch err; err end
            @test e isa Juango.ImproperlyConfigured &&
                  e.msg == "The language zh is specified in WAGTAIL_CONTENT_LANGUAGES but not LANGUAGES. WAGTAIL_CONTENT_LANGUAGES must be a subset of LANGUAGES."
        end

        # test_get_supported_content_language_variant
        g = get_supported_content_language_variant
        @test g("en") == "en" && g("en-gb") == "en" && g("de") == "de" && g("de-at") == "de-at" && g("de-ch") == "de"
        @test g("pt-br") == "pt-br" && g("pt") == "pt-br" && g("pt-pt") == "pt-br"
        @test_throws KeyError g("pt"; strict = true)
        @test_throws KeyError g("pt-pt"; strict = true)
        @test_throws KeyError g("xyz")
        @test_throws KeyError g("xy-zz")
        # test_check_for_language_lang_code_max_length (the lengths: there's no lookup cache to count)
        @test g("de-" * "a"^(JuangoCMS.CMS_LANGUAGE_CODE_MAX_LENGTH - 4)) == "de"
        @test g("de-" * "a"^(JuangoCMS.CMS_LANGUAGE_CODE_MAX_LENGTH - 3)) == "de"
        @test_throws KeyError g("de-" * "a"^(JuangoCMS.CMS_LANGUAGE_CODE_MAX_LENGTH - 2))
        # test_uses_wagtail_content_languages
        override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("de", "German")]) do
            @test g("en") == "en" && g("en-gb") == "en" && g("de") == "de" && g("de-at") == "de" && g("de-ch") == "de"
            for c in ("pt-br", "pt", "pt-pt", "xyz", "xy-zz")
                @test_throws KeyError g(c)
            end
        end
    end
    # TestGetSupportedContentLanguageVariantWithI18nFalse
    override_settings(; USE_I18N = false, WAGTAIL_I18N_ENABLED = false, WAGTAIL_CONTENT_LANGUAGES = nothing, LANGUAGE_CODE = "en-us") do
        # test_lookup_language_with_i18n_false
        @test get_supported_content_language_variant("en-us") == "en"
        # test_language_code_not_in_languages
        override_settings(; LANGUAGE_CODE = "zz") do
            @test get_supported_content_language_variant("zz") == "zz"
            @test get_supported_content_language_variant("zz-gb") == "zz"
        end
    end
end

@testset "wagtail test_utils: TestGetDummyRequest" begin
    cms_block() do
        site = first(objects(JuangoCMS.Site))
        # test_standard_port
        site.hostname = "other.example.com"; site.port = 80; save!(site)
        @test Juango.get_host(get_dummy_request(; site = site)) == "other.example.com"
        # test_non_standard_port
        site.port = 8888; save!(site)
        @test Juango.get_host(get_dummy_request(; site = site)) == "other.example.com:8888"
        # test_server_name_for_wildcard_allowed_hosts
        override_settings(; ALLOWED_HOSTS = ["*", "testserver"]) do
            @test Juango.get_host(get_dummy_request()) == "example.com"
        end
    end
end

# --- test_translatablemixin.py -------------------------------------------------------------------------------------

"Wagtail's `make_test_instance`: an object of the model (TestModel by default), saved."
tr_make_instance(model = TR.TestModel; kw...) = create(model; kw...)

@testset "wagtail test_translatablemixin: TestTranslatableMixin" begin
    tr_block(; fixture = false, WAGTAIL_I18N_ENABLED = true) do
        foreach(l -> tr_locale(first(l)), Juango.settings.LANGUAGES)
        loc, another = get(objects(Locale); language_code = "en"), get(objects(Locale); language_code = "fr")
        main = tr_make_instance(; locale = loc, title = "Main Model")
        translated = tr_make_instance(; locale = another, translation_key = main.translation_key, title = "Translated Model")
        tr_make_instance(; title = "")          # (one that shouldn't show up anywhere)
        # test_get_translations_inclusive_false, test_get_translations_inclusive_true
        @test collect(get_translations(main)) == [translated]
        @test collect(get_translations(main; inclusive = true)) == [main, translated]
        # test_get_translation, test_get_translation_using_locale_id
        @test get_translation(main, loc) == main && get_translation(main, loc.id) == main
        # test_get_translation_or_none_return_translation
        @test get_translation_or_none(main, another) == translated
        # test_has_translation_when_exists, test_has_translation_when_exists_using_locale_id
        @test has_translation(main, loc) && has_translation(main, loc.id)
        # test_get_translation_or_none_return_none, test_has_translation_when_none_exists
        delete!(translated)
        @test get_translation_or_none(main, another) === nothing
        @test !has_translation(main, another)
        # test_copy_for_translation
        c = copy_for_translation(main, another)
        @test c != main && c.translation_key == main.translation_key && c.locale == another && c.title == "Main Model"
        # test_get_translation_model
        @test get_translation_model(typeof(main)) === TR.TestModel
        inherited = tr_make_instance(TR.InheritedTestModel; title = "")
        @test get_translation_model(typeof(inherited)) === TR.TestModel
        # test_copy_inherited_model_for_translation
        c = copy_for_translation(inherited, another)
        @test c != inherited && c.translation_key == inherited.translation_key && c.locale == another
        # test_copy_clusterable_model_for_translation
        instance = TR.ClusterableTestModel(; title = "A test clusterable model",
                                           children = [TR.ClusterableTestModelChild(; field = "A non-translatable child object")],
                                           translatable_children = [TR.ClusterableTestModelTranslatableChild(; field = "A translatable child object")])
        save!(instance)
        instance = get(objects(TR.ClusterableTestModel); id = instance.id)
        c = copy_for_translation(instance, another)
        ichild, cchild = get(instance.children), get(c.children)
        itchild, ctchild = get(instance.translatable_children), get(c.translatable_children)
        @test c != instance && c.translation_key == instance.translation_key && c.locale == another
        @test cchild !== ichild && cchild.id === nothing && cchild.field == "A non-translatable child object"
        @test ctchild !== itchild && ctchild.id === nothing && ctchild.field == "A translatable child object"
        @test ctchild.translation_key == itchild.translation_key && ctchild.locale == another
        @test itchild.locale == loc       # (it took its parent's locale when saved)
    end
end

@testset "wagtail test_translatablemixin: TestLocalized" begin
    tr_block(; fixture = false, WAGTAIL_I18N_ENABLED = true) do
        en, fr = get(objects(Locale)), create(Locale; language_code = "fr")
        en_instance = tr_make_instance(; locale = en, title = "Main Model")
        fr_instance = tr_make_instance(; locale = fr, translation_key = en_instance.translation_key, title = "Main Model")
        # test_localized_same_language
        @test nq(() -> @test en_instance.localized == en_instance) == 1
        # test_localized_different_language
        @test nq(() -> @test fr_instance.localized == en_instance) == 2
    end
end

@testset "wagtail test_translatablemixin: TestSystemChecks" begin
    m = Juango.modelmeta(TR.TestModel)
    previous = copy(m.unique_together)
    uc() = Juango.UniqueConstraint(; fields = [:translation_key, :locale], name = "unique_translation_key_locale_%(app_label)s_%(class)s")
    # test_unique_together_raises_no_error
    @test isempty(JuangoCMS.translatable_check_errors(TR.TestModel))
    # test_unique_constraint_raises_no_error
    try
        m.unique_together = Vector{Symbol}[]
        m.extra[:constraints] = Any[uc()]
        @test isempty(JuangoCMS.translatable_check_errors(TR.TestModel))
    finally
        m.unique_together = previous
        delete!(m.extra, :constraints)
    end
    # test_raises_error_if_both_unique_constraint_and_unique_together_are_missing
    errors = try
        m.unique_together = Vector{Symbol}[]
        JuangoCMS.translatable_check_errors(TR.TestModel)
    finally
        m.unique_together = previous
    end
    @test length(errors) == 1 && errors[1].level === :error && errors[1].id == "wagtailcore.E003"
    @test errors[1].msg == "i18n.TestModel is missing a UniqueConstraint for the fields: ('translation_key', 'locale')."
    @test errors[1].hint == "Add models.UniqueConstraint(fields=('translation_key', 'locale'), " *
                            "name='unique_translation_key_locale_i18n_testmodel') to TestModel.Meta.constraints."
    # test_error_with_both_unique_constraint_and_unique_together
    errors = try
        m.extra[:constraints] = Any[uc()]
        JuangoCMS.translatable_check_errors(TR.TestModel)
    finally
        delete!(m.extra, :constraints)
    end
    @test length(errors) == 1 && errors[1].level === :error && errors[1].id == "wagtailcore.E003"
    @test errors[1].msg == "i18n.TestModel should not have both UniqueConstraint and unique_together for: ('translation_key', 'locale')."
    @test errors[1].hint == "Remove unique_together in favor of UniqueConstraint."
end

# --- wagtail/locales/tests/test_admin_views.py -------------------------------------------------------------------------
# (Left out: test_export_csv and test_export_xlsx: the locales listing has no spreadsheet export; the breadcrumbs are
# checked in the view's context, not the rendered HTML.)

"The locales admin's block: Wagtail's initial pages (the root, the home page, the site), the locales app installed."
tr_locales_block(f; kw...) = tr_apps_block(; fixture = false, kw...) do
    tr_initial_pages()
    f()
end
tr_locales_url(view; kw...) = reverse_url("cmsadmin:locales_" * view; kw...)
tr_choices(r) = [(string(c[1]), string(c[2])) for c in r.context["form"][:language_code].field.choices]
"The messages the page shows, as (level tag, text) pairs (Django's get_messages(response.wsgi_request))."
tr_messages_of(r) = [(m[1], Juango.html_unescape(m[2])) for m in eachmatch(r"<li class=\"(\w+)\">(.*?)</li>"s, text(r))]

@testset "wagtail locales test_admin_views: TestLocaleIndexView" begin
    tr_locales_block() do
        c = Client(); cms_login(c)
        add_url = tr_locales_url("add")
        # test_simple
        r = get(c, tr_locales_url("index"))
        @test r.status == 200 && "cms/admin/locales/index.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Locales")]
        @test occursin(add_url, text(r))
        # test_index_view_doesnt_show_add_locale_button_if_all_locales_created
        override_settings(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English")]) do
            @test !occursin(add_url, text(get(c, tr_locales_url("index"))))
        end
        # test_index_view_shows_add_locale_button_with_stale_locales
        create(Locale; language_code = "de")
        @test occursin(add_url, text(get(c, tr_locales_url("index"))))
    end
end

@testset "wagtail locales test_admin_views: TestLocaleCreateView" begin
    tr_locales_block() do
        c = Client(); cms_login(c)
        english = get(objects(Locale))
        # test_default_language
        @test english.language_code == "en" && locale_display_name(english) == "English"
        # test_simple
        r = get(c, tr_locales_url("add"))
        @test r.status == 200 && "cms/admin/locales/create.html" in r.templates
        @test [d["title"] for d in r.context["breadcrumbs"]] == ["Locales", "New: Locale"]
        @test [d["url"] for d in r.context["breadcrumbs"]] == ["/admin/locales/", ""]
        @test tr_choices(r) == [("fr", "French")]
        # test_duplicate_not_allowed, test_language_code_must_be_in_settings
        for code in ("en", "ja")
            r = post(c, tr_locales_url("add"), Dict("language_code" => code))
            @test r.status == 200 && r.context["form"].errors[:language_code] == ["Select a valid choice. $code is not one of the available choices."]
        end
        # test_create
        r = post(c, tr_locales_url("add"), Dict("language_code" => "fr"))
        @test tr_redirects(r, tr_locales_url("index"))
        @test exists(filter(objects(Locale); language_code = "fr"))
    end
    tr_locales_block(; WAGTAIL_CONTENT_LANGUAGES = [("en", "English")]) do
        # test_create_view_no_access_if_all_locales_created
        c = Client(); cms_login(c)
        r = get(c, tr_locales_url("add"))
        @test r.status == 302 && cms_messages(c, r) == ["Sorry, you do not have permission to access this area."]
    end
    tr_locales_block() do
        # test_create_view_can_access_with_stale_locales
        create(Locale; language_code = "de")
        c = Client(); cms_login(c)
        r = get(c, tr_locales_url("add"))
        @test r.status == 200 && "cms/admin/locales/create.html" in r.templates
    end
end

@testset "wagtail locales test_admin_views: TestLocaleEditView" begin
    tr_locales_block() do
        c = Client(); user = cms_login(c)
        english = get(objects(Locale))
        edit(l) = tr_locales_url("edit"; locale_id = l.id)
        # test_simple
        r = get(c, edit(english))
        @test r.status == 200 && "cms/admin/locales/edit.html" in r.templates
        @test [(d["url"], d["title"]) for d in r.context["breadcrumbs"]] == [("/admin/locales/", "Locales"), ("", string(english))]
        @test tr_choices(r) == [("en", "English"), ("fr", "French")]        # (the current value, though it's in use)
        @test get_edit_url(AdminURLFinder(user), english) == "/admin/locales/edit/$(english.id)/"
        # test_invalid_language
        invalid = create(Locale; language_code = "foo")
        r = get(c, edit(invalid))
        @test r.status == 200 && "cms/admin/locales/edit.html" in r.templates
        @test tr_choices(r) == [("", "Select a new language"), ("fr", "French")]    # (Wagtail's None: an empty value here)
        delete!(invalid)
        # test_edit_language_code_must_be_in_settings
        r = post(c, edit(english), Dict("language_code" => "ja"))
        @test r.status == 200 && r.context["form"].errors[:language_code] == ["Select a valid choice. ja is not one of the available choices."]
        # test_edit
        r = post(c, edit(english), Dict("language_code" => "fr"))
        @test tr_redirects(r, tr_locales_url("index"))
        @test get(objects(Locale); id = english.id).language_code == "fr"
    end
    tr_locales_block() do
        # test_edit_duplicate_not_allowed
        c = Client(); cms_login(c)
        french = create(Locale; language_code = "fr")
        r = post(c, tr_locales_url("edit"; locale_id = french.id), Dict("language_code" => "en"))
        @test r.status == 200 && r.context["form"].errors[:language_code] == ["Select a valid choice. en is not one of the available choices."]
    end
end

@testset "wagtail locales test_admin_views: TestLocaleDeleteView" begin
    del(l) = tr_locales_url("delete"; locale_id = l.id)
    tr_locales_block() do
        c = Client(); cms_login(c)
        english = get(objects(Locale))
        # test_simple (the locales' own confirmation template; no breadcrumbs)
        r = get(c, del(english))
        @test r.status == 200 && "cms/admin/locales/confirm_delete.html" in r.templates
        @test isempty(something(get(r.context, "breadcrumbs", nothing), Any[]))
        # test_delete_locale
        french = create(Locale; language_code = "fr")
        r = post(c, del(french))
        @test tr_redirects(r, tr_locales_url("index")) && !exists(filter(objects(Locale); language_code = "fr"))
        # test_cannot_delete_locales_with_pages
        create(Locale; language_code = "fr")
        r = post(c, del(english))
        ms = tr_messages_of(r)[end:end]          # (after test_delete_locale's, which no page showed: a test of its own in Wagtail)
        @test r.status == 200 && !isempty(ms) && ms[1][1] == "error"
        @test !isempty(ms) && ms[1][2] == "This locale cannot be deleted because there are pages and/or other objects using it."
        @test exists(filter(objects(Locale); language_code = "en"))
    end
    langs = [("en", "English"), ("fr", "French"), ("de", "German"), ("pl", "Polish"), ("ja", "Japanese")]
    # (Wagtail's test settings have all of Django's LANGUAGES; these tests' have a few)
    tr_locales_block(; LANGUAGE_CODE = "de-at", LANGUAGES = langs, WAGTAIL_CONTENT_LANGUAGES = langs) do
        # test_can_delete_default_locale
        c = Client(); cms_login(c)
        english = get(objects(Locale))
        foreach(l -> create(Locale; language_code = l), ("fr", "de", "pl", "ja"))
        @test get(objects(Page); depth = 1).locale.language_code == "en"
        delete!(filter(objects(Page); depth__gt = 1))
        r = post(c, del(english))
        @test tr_redirects(r, tr_locales_url("index")) && !exists(filter(objects(Locale); language_code = "en"))
        @test get(objects(Page); depth = 1).locale.language_code == "de"
    end
    tr_locales_block(; LANGUAGE_CODE = "de-at", LANGUAGES = langs, WAGTAIL_CONTENT_LANGUAGES = langs) do
        # test_can_delete_default_locale_when_language_code_has_no_locale
        c = Client(); cms_login(c)
        english = get(objects(Locale))
        create(Locale; language_code = "fr")
        delete!(filter(objects(Page); depth__gt = 1))
        r = post(c, del(english))
        @test tr_redirects(r, tr_locales_url("index")) && !exists(filter(objects(Locale); language_code = "en"))
        @test get(objects(Page); depth = 1).locale.language_code == "fr"
    end
    tr_locales_block() do
        # test_cannot_delete_last_remaining_locale
        c = Client(); cms_login(c)
        english = get(objects(Locale))
        delete!(filter(objects(Page); depth__gt = 1))
        r = post(c, del(english))
        ms = tr_messages_of(r)
        @test r.status == 200 && !isempty(ms) && ms[1][1] == "error"
        @test !isempty(ms) && ms[1][2] == "This locale cannot be deleted because there are no other locales."
        @test exists(filter(objects(Locale); language_code = "en"))
    end
end

@testset "wagtail locales test_admin_views: TestAdminPermissions, the menu item" begin
    tr_locales_block() do
        # test_registered_permissions
        ct = get_for_model(Locale)
        codes = Set{String}()
        for f in get_hooks("register_permissions")
            union!(codes, String[p.codename for p in f() if p.content_type_id == ct.id])
        end
        @test codes == Set(["add_locale", "change_locale", "delete_locale"])
        # (the menu item: for those who may manage locales; and a user without the permissions is refused)
        req = cms_request("/admin/")
        req.user = cms_user("cmstest-admin"; superuser = true)
        @test JuangoCMS.locales_menu_item(req)["url"] == "/admin/locales/"
        req.user = cms_user("cmstest-other"; access_admin = true)
        @test JuangoCMS.locales_menu_item(req) === nothing
        c = Client(); force_login!(c, req.user)
        r = get(c, tr_locales_url("index"))
        @test r.status == 302 && cms_messages(c, r) == ["Sorry, you do not have permission to access this area."]
    end
end
